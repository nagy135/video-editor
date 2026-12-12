import AppKit
import AVFoundation
import Testing
import VideoEditorCore
@testable import VideoEditor

@Suite(.enabled(if: ProcessInfo.processInfo.environment["VIDEO_EDITOR_TEST_FIXTURE"] != nil))
@MainActor
struct MultiTrackTests {
    @Test func repeatedImportKeepsIndependentEditsAndExportsBothTracks() async throws {
        let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEO_EDITOR_TEST_FIXTURE"]!)
        let model = VideoEditorModel(url: url)
        defer { model.close() }
        await model.load()
        await model.addTrack(url: url)
        #expect(model.tracks.count == 2)
        let second = try #require(model.additionalTracks.first)
        let overlapping = try await VideoEditorMedia.timeline(tracks: model.mediaTracks)
        let instruction = try #require(overlapping.videoComposition?.instructions.first as? AVVideoCompositionInstruction)
        #expect(instruction.layerInstructions.count == 2)
        #expect(instruction.layerInstructions.first?.trackID == overlapping.composition.tracks(withMediaType: .video).last?.trackID)
        #expect(overlapping.composition.tracks(withMediaType: .audio).isEmpty)
        model.edit.end = 2
        second.edit.start = 3
        second.edit.end = 5
        second.edit.audioMuted = false
        second.edit.audioVolume = 0.4
        second.changed()
        #expect(model.edit.start == 0)
        #expect(model.edit.audioMuted)
        #expect(abs(model.outputDuration - 5) < 0.01)
        #expect(model.overlaps.isEmpty)
        let media = try await VideoEditorMedia.timeline(tracks: model.mediaTracks)
        #expect(media.composition.tracks(withMediaType: .video).count == 2)
        #expect(abs(media.composition.duration.seconds - 5) < 0.01)
        #expect(media.videoComposition?.instructions.count == 3)
        let gap = media.videoComposition?.instructions[1] as? AVVideoCompositionInstruction
        #expect(gap?.layerInstructions.isEmpty == true)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("multitrack-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await VideoEditorMedia.export(tracks: model.mediaTracks, to: destination) { _ in }
        let asset = AVURLAsset(url: destination)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 5) < 0.1)
        // Scrubbing and playback must use the mixed composition, including its gap.
        model.seek(3.5)
        let deadline = ContinuousClock.now + .seconds(8)
        while model.player.currentItem?.videoComposition == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.player.currentItem?.videoComposition != nil)
        #expect(model.position == 3.5)
        #expect(second.position == 3.5)
        await model.addTrack(url: url, empty: true)
        let empty = try #require(model.additionalTracks.last)
        #expect(empty.edit.retainedRanges.isEmpty)
        empty.beginEdit()
        empty.restoreSegment(from: 1, to: 2)
        empty.endEdit()
        #expect(empty.edit.retainedRanges == [1..<2])
        #expect(model.overlaps == [1..<2])
        empty.undoEdit()
        #expect(empty.edit.retainedRanges.isEmpty)
    }
}
