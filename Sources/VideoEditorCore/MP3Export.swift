import AVFoundation
import lame

// AVFoundation does not mark these types Sendable. Only immutable copies cross
// from the editor to the encoder. Each export creates its own reader and codec.
struct MP3Export: @unchecked Sendable {
    static let bitrate = 192
    private let sampleRate = 44_100
    private let composition: AVComposition
    private let mix: AVAudioMix?

    init(_ composition: AVComposition, mix: AVAudioMix?) {
        self.composition = composition.copy() as! AVComposition
        self.mix = mix?.copy() as? AVAudioMix
    }

    func write(to destination: URL, progress: @MainActor @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderAudioMixOutput(audioTracks: composition.tracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = mix
        output.audioTimePitchAlgorithm = .varispeed
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CocoaError(.fileReadUnknown) }
        reader.add(output)

        guard let encoder = lame_init() else { throw CocoaError(.fileWriteUnknown) }
        defer { lame_close(encoder) }
        lame_set_debugf(encoder, nil)
        lame_set_write_id3tag_automatic(encoder, 0)
        guard lame_set_num_channels(encoder, 2) == 0,
              lame_set_in_samplerate(encoder, Int32(sampleRate)) == 0,
              lame_set_brate(encoder, Int32(Self.bitrate)) == 0,
              lame_init_params(encoder) >= 0 else { throw CocoaError(.fileWriteUnknown) }

        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        defer { reader.cancelReading() }
        try Data().write(to: destination, options: .withoutOverwriting)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: destination) } }
        let file = try FileHandle(forWritingTo: destination)
        defer { if !finished { try? file.close() } }

        var samples = [Float]()
        var bytes = [UInt8](repeating: 0, count: 8192)
        func write(_ count: Int32) throws {
            guard count >= 0 else { throw CocoaError(.fileWriteUnknown) }
            if count > 0 { try file.write(contentsOf: Data(bytes.prefix(Int(count)))) }
        }
        let totalFrames = composition.duration.seconds * Double(sampleRate)
        var encodedFrames = 0
        var lastPercent = -1
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frames = CMSampleBufferGetNumSamples(buffer)
            guard frames > 0 else { continue }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { throw CocoaError(.fileReadCorruptFile) }
            if samples.count < 2 * frames { samples = [Float](repeating: 0, count: 2 * frames) }
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 2 * frames * MemoryLayout<Float>.size,
                                           destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { throw CocoaError(.fileReadCorruptFile) }
            // LAME's worst-case output bound is 1.25 bytes per input frame plus 7200.
            let capacity = frames * 5 / 4 + 7201
            if bytes.count < capacity { bytes = [UInt8](repeating: 0, count: capacity) }
            try write(lame_encode_buffer_interleaved_ieee_float(encoder, samples, Int32(frames), &bytes, Int32(bytes.count)))
            encodedFrames += frames
            if totalFrames.isFinite, totalFrames > 0 {
                let fraction = min(1, Double(encodedFrames) / totalFrames)
                // Avoid a main-actor hop for every PCM buffer.
                let percent = Int(fraction * 100)
                if percent > lastPercent {
                    lastPercent = percent
                    await progress(fraction)
                }
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        try write(lame_encode_flush(encoder, &bytes, Int32(bytes.count)))

        // Replace the reserved first frame with the final duration, delay and padding metadata.
        let tagSize = lame_get_lametag_frame(encoder, &bytes, bytes.count)
        guard tagSize > 0, tagSize <= bytes.count else { throw CocoaError(.fileWriteUnknown) }
        try file.seek(toOffset: 0)
        try write(Int32(tagSize))
        try file.close()
        finished = true
    }
}

// Short, independently retimed MP3 slices can lose their decoder history and
// render as silence. Decode once per source for those edits, before cutting.
struct AudioExportSources {
    private var decoded: [URL: URL] = [:]

    mutating func prepare(_ track: VideoTrack) async throws -> URL {
        let url = track.url
        guard track.edit.effectiveAudioVolume > 0, !track.edit.retainedRanges.isEmpty,
              track.edit.points.count > 1 || !track.edit.cuts.isEmpty else { return url }
        if let source = decoded[url] { return source }
        let asset = AVURLAsset(url: url)
        guard try await asset.loadTracks(withMediaType: .video).isEmpty,
              let audio = try await asset.loadTracks(withMediaType: .audio).first,
              let format = try await audio.load(.formatDescriptions).first,
              CMFormatDescriptionGetMediaSubType(format) == kAudioFormatMPEGLayer3 else { return url }

        let target = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID()).caf")
        decoded[url] = target
        let input = try AVAudioFile(forReading: url)
        var settings = input.processingFormat.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let output = try AVAudioFile(forWriting: target, settings: settings)
        defer { output.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 32_768) else {
            throw CocoaError(.fileReadUnknown)
        }
        let length = input.length
        while input.framePosition < length {
            try Task.checkCancellation()
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
        }
        return target
    }

    func cleanUp() {
        for url in decoded.values { try? FileManager.default.removeItem(at: url) }
    }
}
