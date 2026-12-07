import AVFoundation

@MainActor
public enum VideoEditorMedia {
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
        public let videoComposition: AVMutableVideoComposition
        public let audioMix: AVMutableAudioMix
    }

    /// Each retained segment stays at its timeline position; later rows appear
    /// above earlier rows when footage overlaps, while their audio is mixed.
    public static func timeline(tracks: [VideoTrack]) async throws -> TimelineMedia {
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
                        let size = try await source.load(.naturalSize)
                        let transform = try await source.load(.preferredTransform)
                        let bounds = CGRect(origin: .zero, size: size).applying(transform)
                        if !foundVideo {
                            renderSize = CGSize(width: abs(bounds.width), height: abs(bounds.height))
                            foundVideo = true
                        }
                        let scale = min(renderSize.width / max(1, abs(bounds.width)), renderSize.height / max(1, abs(bounds.height)))
                        let fitted = transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                            .concatenating(CGAffineTransform(translationX: (renderSize.width - abs(bounds.width) * scale) / 2,
                                                           y: (renderSize.height - abs(bounds.height) * scale) / 2))
                        layers.append((target, CMTimeRange(start: insertion, duration: clip.duration), fitted))
                    } else if source.mediaType == .audio {
                        let parameters = AVMutableAudioMixInputParameters(track: target)
                        parameters.setVolume(edit.effectiveAudioVolume, at: .zero)
                        audioParameters.append(parameters)
                    }
                }
            }
        }
        guard foundVideo else { throw CocoaError(.fileReadCorruptFile) }
        let video = AVMutableVideoComposition()
        video.renderSize = renderSize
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
                layer.setTransform(transform, at: instruction.timeRange.start)
                return layer
            }
            return instruction
        }
        let audio = AVMutableAudioMix()
        audio.inputParameters = audioParameters
        return TimelineMedia(composition: composition, videoComposition: video, audioMix: audio)
    }

    public static func export(tracks: [VideoTrack], to destination: URL,
                              sessionReady: (AVAssetExportSession) -> Void) async throws {
        let media = try await timeline(tracks: tracks)
        guard let session = AVAssetExportSession(asset: media.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.videoComposition = media.videoComposition
        session.audioMix = media.audioMix
        session.audioTimePitchAlgorithm = .varispeed
        sessionReady(session)
        try Task.checkCancellation()
        try await session.export(to: destination, as: .mp4)
    }

    public static func export(url: URL, edit: VideoEdit, to destination: URL,
                       sessionReady: (AVAssetExportSession) -> Void) async throws {
        let composition = try await composition(url: url, edit: edit, includeAudio: edit.effectiveAudioVolume > 0)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard let track = composition.tracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let bounds = CGRect(origin: .zero, size: size).applying(transform)
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: abs(bounds.width), height: abs(bounds.height))
        // Retimed tracks can imply hundreds of frames per second. Render to a
        // fixed cadence so ramps remain encodable even at the 10× limit.
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
        instruction.layerInstructions = [layer]
        videoComposition.instructions = [instruction]
        session.videoComposition = videoComposition
        session.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: edit.outputDuration, preferredTimescale: 60000))
        if edit.effectiveAudioVolume > 0, edit.effectiveAudioVolume < 1 {
            let mix = AVMutableAudioMix()
            mix.inputParameters = composition.tracks(withMediaType: .audio).map { track in
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(edit.effectiveAudioVolume, at: .zero)
                return parameters
            }
            session.audioMix = mix
        }
        session.audioTimePitchAlgorithm = .varispeed
        sessionReady(session)
        try Task.checkCancellation()
        try await session.export(to: destination, as: .mp4)
    }
}
