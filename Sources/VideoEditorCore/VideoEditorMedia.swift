import AVFoundation

@MainActor
public enum VideoEditorMedia {
    public static let mp3Bitrate = MP3Export.bitrate

    private struct FrameGeometry {
        let bounds: CGRect
        let uprightTransform: CGAffineTransform

        @MainActor init(track: AVAssetTrack) async throws {
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            bounds = CGRect(origin: .zero, size: size).applying(transform)
            uprightTransform = transform.concatenating(
                CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
            )
        }
    }

    public static func frameSize(of asset: AVAsset) async throws -> CGSize {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return .zero }
        return try await FrameGeometry(track: track).bounds.size
    }

    public static func composition(url: URL, edit: VideoEdit, includeAudio: Bool = true) async throws -> AVMutableComposition {
        let asset = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = includeAudio ? try await asset.loadTracks(withMediaType: .audio) : []
        let tracks = videoTracks + audioTracks
        let segments = edit.segments
        for source in tracks {
            try Task.checkCancellation()
            guard let target = composition.addMutableTrack(withMediaType: source.mediaType,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            if source.mediaType == .video { target.preferredTransform = try await source.load(.preferredTransform) }
            let available = try await source.load(.timeRange)
            var cursor = CMTime.zero
            for (index, segment) in segments.enumerated() {
                if index % 100 == 0 {
                    try Task.checkCancellation()
                    await Task.yield()
                }
                let range = CMTimeRange(start: CMTime(seconds: segment.start, preferredTimescale: 60000),
                                        duration: CMTime(seconds: segment.duration, preferredTimescale: 60000))
                let output = CMTime(seconds: segment.outputDuration, preferredTimescale: 60000)
                // ScreenCaptureKit audio can start late or end before the video.
                // Fill those gaps rather than failing or shifting audio in time.
                let intersection = CMTimeRangeGetIntersection(range, otherRange: available)
                if intersection == range {
                    try target.insertTimeRange(range, of: source, at: cursor)
                } else {
                    target.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: range.duration))
                    if intersection.isValid && intersection.duration > .zero {
                        let insertion = cursor + intersection.start - range.start
                        target.removeTimeRange(CMTimeRange(start: insertion, duration: intersection.duration))
                        try target.insertTimeRange(intersection, of: source, at: insertion)
                    }
                }
                target.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: output)
                cursor = cursor + output
            }
        }
        return composition
    }

    public struct TimelineMedia {
        public let composition: AVMutableComposition
        public let videoComposition: AVMutableVideoComposition?
        public let audioMix: AVMutableAudioMix
    }

    /// Each retained segment stays at its timeline position; later rows appear
    /// above earlier rows when footage overlaps, while their audio is mixed.
    public static func timeline(tracks: [VideoTrack], crop: VideoCrop? = nil) async throws -> TimelineMedia {
        let composition = AVMutableComposition()
        var layers: [(AVMutableCompositionTrack, CMTimeRange, CGAffineTransform)] = []
        var audioParameters: [AVAudioMixInputParameters] = []
        var renderSize = CGSize(width: 640, height: 360)
        var foundVideo = false
        for track in tracks {
            for range in track.edit.retainedRanges {
                try Task.checkCancellation()
                var edit = track.edit
                edit.start = range.lowerBound
                edit.end = range.upperBound
                edit.cuts = []
                let clip = try await self.composition(url: track.url, edit: edit, includeAudio: edit.effectiveAudioVolume > 0)
                let insertion = CMTime(seconds: range.lowerBound, preferredTimescale: 60000)
                let clipRange = CMTimeRange(start: .zero, duration: clip.duration)
                for source in clip.tracks {
                    guard let target = composition.addMutableTrack(withMediaType: source.mediaType,
                        preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                    try target.insertTimeRange(clipRange, of: source, at: insertion)
                    if source.mediaType == .video {
                        let geometry = try await FrameGeometry(track: source)
                        let size = geometry.bounds.size
                        if !foundVideo {
                            renderSize = size
                            foundVideo = true
                        }
                        let scale = min(renderSize.width / max(1, size.width), renderSize.height / max(1, size.height))
                        let fitted = geometry.uprightTransform
                            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                            .concatenating(CGAffineTransform(translationX: (renderSize.width - size.width * scale) / 2,
                                                           y: (renderSize.height - size.height * scale) / 2))
                        layers.append((target, CMTimeRange(start: insertion, duration: clip.duration), fitted))
                    } else if source.mediaType == .audio {
                        let parameters = AVMutableAudioMixInputParameters(track: target)
                        parameters.setVolume(edit.effectiveAudioVolume, at: .zero)
                        audioParameters.append(parameters)
                    }
                }
            }
        }
        let audio = AVMutableAudioMix()
        audio.inputParameters = audioParameters
        guard foundVideo else {
            guard !audioParameters.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            return TimelineMedia(composition: composition, videoComposition: nil, audioMix: audio)
        }
        let frame = crop?.pixelRect(in: renderSize) ?? CGRect(origin: .zero, size: renderSize)
        let offset = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
        let video = AVMutableVideoComposition()
        video.renderSize = frame.size
        video.frameDuration = CMTime(value: 1, timescale: 30)
        let boundaries = Set(([0.0, composition.duration.seconds] + layers.flatMap { [$0.1.start.seconds, $0.1.end.seconds] })).sorted()
        video.instructions = zip(boundaries, boundaries.dropFirst()).compactMap { start, end in
            guard end > start else { return nil }
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60000),
                                                duration: CMTime(seconds: end - start, preferredTimescale: 60000))
            instruction.backgroundColor = CGColor(gray: 0, alpha: 1)
            instruction.layerInstructions = layers.reversed().filter {
                $0.1.start.seconds < end - 0.000001 && $0.1.end.seconds > start + 0.000001
            }.map { track, _, transform in
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                layer.setTransform(transform.concatenating(offset), at: instruction.timeRange.start)
                return layer
            }
            return instruction
        }
        return TimelineMedia(composition: composition, videoComposition: video, audioMix: audio)
    }

    public static func export(tracks: [VideoTrack], crop: VideoCrop? = nil, to destination: URL,
                              sessionReady: (AVAssetExportSession) -> Void = { _ in },
                              progress: @escaping @MainActor @Sendable (Double) -> Void = { _ in }) async throws {
        var sources = AudioExportSources()
        defer { sources.cleanUp() }
        var prepared = tracks
        for index in tracks.indices {
            prepared[index].url = try await sources.prepare(tracks[index])
        }
        let media = try await timeline(tracks: prepared, crop: crop)
        guard let video = media.videoComposition else {
            return try await MP3Export(media.composition, mix: media.audioMix).write(to: destination, progress: progress)
        }
        guard let session = AVAssetExportSession(asset: media.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.videoComposition = video
        session.audioMix = media.audioMix
        try await writeVideo(session, to: destination, sessionReady: sessionReady, progress: progress)
    }

    public static func export(url: URL, edit: VideoEdit, crop: VideoCrop? = nil, to destination: URL,
                              sessionReady: (AVAssetExportSession) -> Void = { _ in },
                              progress: @escaping @MainActor @Sendable (Double) -> Void = { _ in }) async throws {
        var sources = AudioExportSources()
        defer { sources.cleanUp() }
        let source = try await sources.prepare(VideoTrack(url: url, edit: edit))
        let composition = try await composition(url: source, edit: edit, includeAudio: edit.effectiveAudioVolume > 0)
        guard !composition.tracks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var audioMix: AVAudioMix?
        if edit.effectiveAudioVolume > 0, edit.effectiveAudioVolume < 1 {
            let mix = AVMutableAudioMix()
            mix.inputParameters = composition.tracks(withMediaType: .audio).map { track in
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(edit.effectiveAudioVolume, at: .zero)
                return parameters
            }
            audioMix = mix
        }
        guard let track = composition.tracks(withMediaType: .video).first else {
            return try await MP3Export(composition, mix: audioMix).write(to: destination, progress: progress)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.videoComposition = try await videoComposition(track: track, duration: composition.duration, crop: crop)
        session.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: edit.outputDuration, preferredTimescale: 60000))
        if let audioMix { session.audioMix = audioMix }
        try await writeVideo(session, to: destination, sessionReady: sessionReady, progress: progress)
    }

    private static func writeVideo(_ session: AVAssetExportSession, to destination: URL,
                                   sessionReady: (AVAssetExportSession) -> Void,
                                   progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        session.audioTimePitchAlgorithm = .varispeed
        sessionReady(session)
        try Task.checkCancellation()
        let states = session.states(updateInterval: 0.1)
        let monitor = Task {
            for await state in states {
                guard !Task.isCancelled else { return }
                if case .exporting(let value) = state, !value.isIndeterminate {
                    progress(value.fractionCompleted)
                }
            }
        }
        defer { monitor.cancel() }
        try await session.export(to: destination, as: .mp4)
    }

    private static func videoComposition(track: AVAssetTrack, duration: CMTime,
                                         crop: VideoCrop?) async throws -> AVMutableVideoComposition {
        let geometry = try await FrameGeometry(track: track)
        let frame = crop?.pixelRect(in: geometry.bounds.size) ?? CGRect(origin: .zero, size: geometry.bounds.size)
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = frame.size
        // Retimed tracks can imply hundreds of frames per second. Render to a
        // fixed cadence so ramps remain encodable even at the 10× limit.
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let offset = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
        layer.setTransform(geometry.uprightTransform.concatenating(offset), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]
        videoComposition.instructions = [instruction]
        return videoComposition
    }
}
