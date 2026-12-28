import AppKit
import Testing
@testable import VideoEditorCore
@testable import VideoEditor

@MainActor
struct AutoTrimTests {
    private func model() -> VideoEditorModel {
        let model = VideoEditorModel(url: URL(fileURLWithPath: "/missing/clip.mp4"))
        model.edit = VideoEdit(duration: 10)
        model.edit.cuts = [VideoCut(start: 4, end: 5)]
        model.loading = false
        model.waveform = AudioWaveform(peaks: (0..<1000).map { (100..<900).contains($0) ? 1 : 0 }, interval: 0.01)
        model.changed()
        return model
    }

    @Test func previewSupportsDraggingAndCommitsAsOneUndoStep() throws {
        _ = NSApplication.shared
        let model = model()
        defer { model.close() }
        model.selectSegment(at: 3)
        let original = model.edit
        let lane = VideoTimelineView(model: model)
        lane.frame = NSRect(x: 0, y: 0, width: 1054, height: 84)
        func event(_ time: Double) throws -> NSEvent {
            let point = NSPoint(x: 38 + time * 100, y: 30)
            return try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: lane.convert(point, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        model.proposeAutoTrim()
        let preview = try #require(model.autoTrim)
        #expect(!model.canSave)
        for (marker, target) in [(preview.start, 1.5), (preview.end, 8.5)] {
            lane.mouseDown(with: try event(#require(marker)))
            lane.mouseDragged(with: try event(target))
            lane.mouseUp(with: try event(target))
        }
        #expect(model.autoTrim?.start == 1.5)
        #expect(model.autoTrim?.end == 8.5)
        #expect(model.edit == original)
        #expect(!model.canUndo)
        model.cancelAutoTrim()
        #expect(model.autoTrim == nil)
        #expect(model.edit == original)
        #expect(model.selectedSegment == 0..<4)
        #expect(model.canSave)
        #expect(!model.canUndo)
        model.proposeAutoTrim()
        model.adjustAutoTrim(start: true, to: 1.25)
        model.confirmAutoTrim()
        #expect(model.autoTrim == nil)
        #expect(model.edit.start == 1.25)
        #expect(model.edit.end == 9.08)
        #expect(model.edit.cuts == original.cuts)
        #expect(abs(model.outputDuration - 6.83) < 0.0001)
        #expect(model.canSave)
        model.undoEditorEdit()
        #expect(model.edit == original)
        #expect(model.selectedSegment == 0..<4)
        #expect(!model.canUndo)
    }

    @Test func trackChangesInvalidateStaleProposals() {
        let model = model()
        defer { model.close() }
        model.proposeAutoTrim()
        model.adjustAutoTrim(start: true, to: 4.4)
        model.adjustAutoTrim(start: false, to: 4.6)
        #expect(model.autoTrim?.end == 9.08)
        model.position = 2
        model.addCut()
        #expect(model.autoTrim == nil)
        model.proposeAutoTrim()
        model.undoEdit()
        #expect(model.autoTrim == nil)
        model.proposeAutoTrim()
        model.resetEdits()
        #expect(model.autoTrim == nil)
        model.edit.start = 1
        model.edit.end = 9
        model.proposeAutoTrim()
        #expect(model.nothingToTrim)
        #expect(model.autoTrim == nil)
    }
}
