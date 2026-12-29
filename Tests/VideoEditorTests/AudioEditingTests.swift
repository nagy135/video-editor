import AppKit
import AVFoundation
import Combine
import SwiftUI
import Testing
import VideoEditorCore
@testable import VideoEditor

@Suite(.enabled(if: ProcessInfo.processInfo.environment["AUDIO_EDITOR_TEST_FIXTURE"] != nil))
@MainActor
struct AudioEditingTests {
    private var input: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["AUDIO_EDITOR_TEST_FIXTURE"]!) }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !predicate(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(predicate())
    }

    private func verifyMP3(_ url: URL, duration: Double) async throws {
        let asset = AVURLAsset(url: url)
        #expect(url.pathExtension == "mp3")
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try #require(tracks.count == 1)
        let format = try #require(try await tracks[0].load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kAudioFormatMPEGLayer3)
        // AVFoundation includes the MP3 header frame and encoder padding in its duration.
        let seconds = try await asset.load(.duration).seconds
        #expect(abs(seconds - duration) < 0.08)
    }

    @Test func waveformReplacesPreviewAndSupportsDirectEdits() async throws {
        _ = NSApplication.shared
        let model = VideoEditorModel(url: input)
        defer { model.close() }
        await model.load()
        #expect(model.error == nil)
        #expect(model.audioOnlySession)
        let sent = await model.exportToSizeLimiter { _ in Issue.record("Sent audio to the video limiter") }
        #expect(!sent)
        #expect(model.player.volume == 1)
        #expect(model.thumbnails.isEmpty)
        #expect(!model.canCrop)
        model.toggleCropEditing()
        #expect(!model.cropEditing)
        try await waitUntil { model.waveform != nil }
        // The fixture is silent from 2 to 3 seconds. Check the source waveform before any cuts.
        let waveform = try #require(model.waveform)
        try #require(waveform.peaks.count > 400)
        #expect(waveform.peaks[100] > 0.5)
        #expect(waveform.peaks[220..<280].allSatisfy { $0 < 0.001 })
        #expect(waveform.peaks[400] > 0.5)

        let host = NSHostingView(rootView: VideoEditorView(model: model, onFinish: {}))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }
        #expect(find(NSSplitView.self, in: host) == nil)
        let lane = try #require(find(VideoTimelineView.self, in: host))
        #expect(lane.bounds.height > 300)
        // The fixture only has an internal pause. Inspect both unchanged
        // edges without adding an edit or changing the available row height.
        model.proposeAutoTrim()
        let details = lane.trimDetails
        try #require(details.count == 2)
        #expect(details.first?.center == 0)
        #expect(details.last?.center == model.edit.duration)
        #expect(details.allSatisfy { $0.marker == nil && lane.bounds.contains($0.frame) })
        model.cancelAutoTrim()
        #expect(lane.trimDetails.isEmpty)
        let bar = try #require(lane.subviews.compactMap { $0 as? NSScroller }.first)
        func event(_ fraction: CGFloat, offset: CGFloat = 0) throws -> NSEvent {
            let p = NSPoint(x: bar.frame.minX + bar.frame.width * fraction + offset, y: lane.bounds.midY)
            return try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: lane.convert(p, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        lane.mouseDown(with: try event(0.5))
        lane.mouseUp(with: try event(0.5))
        let duration = model.edit.duration
        #expect(abs(model.position - duration / 2) < 0.01)
        model.addCut()
        lane.mouseDown(with: try event(0.5, offset: 5))
        lane.mouseDragged(with: try event(0.75, offset: 5))
        lane.mouseUp(with: try event(0.75, offset: 5))
        #expect(abs(model.outputDuration - duration * 0.75) < 0.01)
        #expect(model.selectedSegment == model.edit.retainedRanges.last)
        model.deleteSelectedSegment()
        #expect(abs(model.outputDuration - duration / 2) < 0.01)
        model.undoEdit()
        #expect(abs(model.outputDuration - duration * 0.75) < 0.01)
        model.toggleOutputMute()
        #expect(!model.canExport)
        model.resetEdits()
        #expect(model.canExport)
        #expect(model.player.volume == 1)
    }

    @Test func playbackSkipsCutsAndExportContainsOnlyEditedAudio() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("song").appendingPathExtension(input.pathExtension)
        try FileManager.default.copyItem(at: input, to: source)
        let model = VideoEditorModel(url: source)
        defer { model.close() }
        await model.load()
        model.edit.start = 0.5
        model.edit.end = 5.5
        model.edit.cuts = [VideoCut(start: 1, end: 2)]
        model.changed()
        #expect(model.sizeText.hasPrefix("MP3 ≈ "))
        model.playFromStart()
        try await waitUntil { model.position > 2.1 && model.player.rate > 0 }
        #expect(model.player.currentTime().seconds < model.position - 1)
        model.pause()
        model.edit.points = [SpeedPoint(time: 0, speed: 2)]
        model.setOutputVolume(0.5)
        var percentages: [Int] = []
        let observation = model.$savePhase.sink { phase in
            if case .encoding(let percent) = phase { percentages.append(percent) }
        }
        let output = try await model.exportVideo()
        observation.cancel()
        #expect(percentages == Set(percentages).sorted())
        #expect(percentages.contains { (1..<50).contains($0) })
        #expect(percentages.contains { (90..<100).contains($0) })
        #expect(model.savePhase == .idle)
        #expect(output.lastPathComponent == "song-edited.mp3")
        try await verifyMP3(output, duration: 2)
        let waveform = try #require(try await AudioWaveform.load(url: output))
        try #require(waveform.peaks.count > 150)
        #expect(waveform.peaks[12] > 0.5)
        #expect(waveform.peaks[50] < 0.01)
        #expect(waveform.peaks[150] > 0.5)
        model.resetEdits()
        model.edit.points = [SpeedPoint(time: 1, speed: 1), SpeedPoint(time: 3, speed: 3), SpeedPoint(time: 5, speed: 1)]
        model.changed()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(await model.copyExport(to: pasteboard))
        let files = try #require(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        let ramp = try #require(files.first)
        #expect(ramp.lastPathComponent == "song-edited-2.mp3")
        try await verifyMP3(ramp, duration: model.outputDuration)
        let rampWaveform = try #require(try await AudioWaveform.load(url: ramp))
        try #require(rampWaveform.peaks.count > 300)
        // Short slices of compressed MP3 must retain sound on both sides of the pause.
        #expect(rampWaveform.peaks[140] > 0.5)
        #expect(rampWaveform.peaks[195] < 0.01)
        #expect(rampWaveform.peaks[280] > 0.5)
        #expect(try Data(contentsOf: input) == Data(contentsOf: source))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VIDEO_EDITOR_TEST_FIXTURE"] != nil))
    func audioTracksMixAndAddingVideoEnablesPreviewAndMP4() async throws {
        let video = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VIDEO_EDITOR_TEST_FIXTURE"]))
        let model = VideoEditorModel(url: input)
        defer { model.close() }
        await model.load()
        await model.addTrack(url: input)
        let second = try #require(model.additionalTracks.first)
        model.edit.end = 2
        second.edit.start = 3
        second.edit.end = 5
        second.changed()
        #expect(model.audioOnlySession)
        let mix = try await VideoEditorMedia.timeline(tracks: model.mediaTracks)
        #expect(mix.videoComposition == nil)
        #expect(mix.audioMix.inputParameters.count == 2)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("mix-\(UUID()).mp3")
        defer { try? FileManager.default.removeItem(at: output) }
        var fractions: [Double] = []
        try await VideoEditorMedia.export(tracks: model.mediaTracks, to: output, progress: { fractions.append($0) })
        #expect(fractions.contains { $0 > 0 && $0 < 1 })
        #expect(fractions.last ?? 0 > 0.98)
        try await verifyMP3(output, duration: 5)
        let waveform = try #require(try await AudioWaveform.load(url: output))
        try #require(waveform.peaks.count > 400)
        #expect(waveform.peaks[100] > 0.5)
        #expect(waveform.peaks[250] < 0.01)
        #expect(waveform.peaks[400] > 0.5)
        await model.addTrack(url: video)
        #expect(!model.audioOnlySession)
        #expect(!model.audioOnlyOutput)
        #expect(model.canCrop)
        try await waitUntil { model.player.currentItem?.videoComposition != nil }
        let mixed = try await model.exportVideo()
        defer { try? FileManager.default.removeItem(at: mixed) }
        #expect(mixed.pathExtension == "mp4")
        let asset = AVURLAsset(url: mixed)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }
}
