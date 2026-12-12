import AppKit
import AVFoundation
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

    @Test func waveformReplacesPreviewAndSupportsDirectEdits() async throws {
        _ = NSApplication.shared
        let model = VideoEditorModel(url: input)
        defer { model.close() }
        await model.load()
        #expect(model.error == nil)
        #expect(model.audioOnlySession)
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
        model.playFromStart()
        try await waitUntil { model.position > 2.1 && model.player.rate > 0 }
        #expect(model.player.currentTime().seconds < model.position - 1)
        model.pause()
        model.edit.points = [SpeedPoint(time: 0, speed: 2)]
        model.setOutputVolume(0.5)
        let output = try await model.exportVideo()
        #expect(output.lastPathComponent == "song-edited.m4a")
        let asset = AVURLAsset(url: output)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(abs(try await asset.load(.duration).seconds - 2) < 0.06)
        let waveform = try await AudioWaveform.load(url: output)
        #expect((waveform?.peaks.max() ?? 0) > 0.5)
        model.resetEdits()
        model.edit.points = [SpeedPoint(time: 1, speed: 1), SpeedPoint(time: 3, speed: 3), SpeedPoint(time: 5, speed: 1)]
        model.changed()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(await model.copyExport(to: pasteboard))
        let files = try #require(pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])
        let ramp = try #require(files.first)
        #expect(ramp.lastPathComponent == "song-edited-2.m4a")
        #expect(abs(try await AVURLAsset(url: ramp).load(.duration).seconds - model.outputDuration) < 0.06)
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
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("mix-\(UUID()).m4a")
        defer { try? FileManager.default.removeItem(at: output) }
        try await VideoEditorMedia.export(tracks: model.mediaTracks, to: output) { _ in }
        #expect(abs(try await AVURLAsset(url: output).load(.duration).seconds - 5) < 0.06)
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
