import AppKit
import SwiftUI
import Testing
@testable import VideoEditorCore
@testable import VideoEditor

@MainActor
struct TimelineViewportTests {
    private func model(duration: Double) -> VideoEditorModel {
        let model = VideoEditorModel(url: URL(fileURLWithPath: "/missing/video.mp4"))
        model.edit = VideoEdit(duration: duration)
        model.loading = false
        return model
    }

    private func scrollEvent(at point: NSPoint, x: Int32 = 0, y: Int32, modifiers: CGEventFlags = []) throws -> NSEvent {
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                     wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
        // CGEvent uses screen coordinates while NSEvent uses bottom-left coordinates.
        cg.flags = modifiers
        cg.location = .zero
        let initial = try #require(NSEvent(cgEvent: cg)).locationInWindow
        cg.location = CGPoint(x: point.x, y: initial.y - point.y)
        return try #require(NSEvent(cgEvent: cg))
    }

    private func waitForViewport(_ views: [VideoTimelineView], root: VideoEditorModel) async throws {
        let expected = String(format: "time %.2f–%.2f seconds", root.timelineStart,
                              root.timelineStart + root.timelineDuration / root.timelineZoom)
        func updated() -> Bool {
            views.allSatisfy { ($0.accessibilityValue() as? String)?.contains(expected) == true }
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !updated(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(updated())
    }

    @Test func zoomAndPanFromAnyRowRefreshEveryLaneAndPreserveTheTimeAnchor() async throws {
        let root = model(duration: 20)
        let shorter = model(duration: 5)
        shorter.parent = root
        root.additionalTracks = [shorter]
        defer { root.close() }
        let views = [root, shorter].map { model in
            let view = VideoTimelineView(model: model)
            view.frame = NSRect(x: 0, y: 0, width: 1000, height: 136)
            view.refreshViewport()
            return view
        }
        // Zoom over empty space beyond the short clip. The shared time under
        // the pointer must remain fixed instead of jumping to that clip's end.
        let pointer = NSPoint(x: 38 + 946 * 0.75, y: 60)
        for source in views {
            source.scrollWheel(with: try scrollEvent(at: pointer, y: -30))
            #expect(root.timelineZoom == 1)
            #expect(root.timelineStart == 0)
        }

        for source in views.reversed() {
            views.forEach { $0.needsDisplay = false }
            source.scrollWheel(with: try scrollEvent(at: pointer, y: -30, modifiers: .maskControl))
            let expectedZoom = source === views[1] ? exp(0.36) : exp(0.72)
            #expect(abs(root.timelineZoom - expectedZoom) < 0.0001)
            #expect(abs(root.timelineStart + 0.75 * 20 / root.timelineZoom - 15) < 0.0001)
            try await waitForViewport(views, root: root)
            let values = views.map { $0.accessibilityValue() as? String }
            #expect(values[0] == values[1])
        }
        views.forEach { $0.needsDisplay = false }
        let beforePan = root.timelineStart
        views[1].scrollWheel(with: try scrollEvent(at: pointer, x: 30, y: 0, modifiers: .maskShift))
        #expect(root.timelineStart < beforePan)
        try await waitForViewport(views, root: root)
        #expect(views[0].accessibilityValue() as? String == views[1].accessibilityValue() as? String)
        // The speed graph uses the same Control-scroll time zoom gesture.
        root.showSpeedCurve = true
        let zoomBeforeGraph = root.timelineZoom
        views[0].scrollWheel(with: try scrollEvent(at: NSPoint(x: pointer.x, y: 30), y: -20, modifiers: .maskControl))
        #expect(root.timelineZoom > zoomBeforeGraph)
        try await waitForViewport(views, root: root)
        #expect((views[0].accessibilityValue() as? String)?.contains("Speed 1×–10×") == true)
        let scroller = try #require(views[0].subviews.compactMap { $0 as? NSScroller }.first)
        #expect(scroller.isHidden)
        let hover = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: pointer, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        views[0].mouseEntered(with: hover)
        #expect(!scroller.isHidden)
        views[0].mouseExited(with: hover)
        #expect(scroller.isHidden)
        root.timelineZoom = 1
        root.timelineStart = 0
        views.forEach { $0.needsDisplay = false }
        try await waitForViewport(views, root: root)
        #expect((views[1].accessibilityValue() as? String)?.contains("time 0.00–20.00") == true)
    }

    @Test func videoTrimDetailsZoomIndependentlyAndStayCentered() throws {
        let root = model(duration: 10)
        defer { root.close() }
        root.showWaveform = false
        root.waveform = AudioWaveform(peaks: (0..<1000).map { (25..<975).contains($0) ? 1 : 0 }, interval: 0.01)
        let lane = VideoTimelineView(model: root)
        lane.frame = NSRect(x: 0, y: 0, width: 1054, height: 84 + VideoTimelineView.videoDetailHeight)
        #expect(lane.trimDetails.isEmpty)
        root.proposeAutoTrim()
        #expect(root.waveformVisible)
        let details = lane.trimDetails
        try #require(details.count == 2)
        #expect(details[0].frame.width == details[1].frame.width)
        #expect(details[0].frame.maxX < details[1].frame.minX)
        #expect(details[0].start < 0)
        #expect(details[1].start + 1 > root.edit.duration)
        for detail in details {
            let marker = try #require(detail.marker)
            #expect(abs(detail.start + 0.5 - marker) < 0.00001)
        }
        root.timelineZoom = 4
        root.timelineStart = 3
        let left = NSPoint(x: details[0].frame.minX + 20, y: details[0].frame.midY)
        let right = NSPoint(x: details[1].frame.maxX - 20, y: details[1].frame.midY)
        let proposal = root.autoTrim
        lane.scrollWheel(with: try scrollEvent(at: left, y: -30))
        let zoomed = lane.trimDetails[0]
        #expect(abs(zoomed.duration - exp(-0.36)) < 0.00001)
        #expect(lane.trimDetails[1].duration == 1)
        lane.scrollWheel(with: try scrollEvent(at: right, y: 60, modifiers: .maskControl))
        let widened = lane.trimDetails[1]
        #expect(abs(widened.duration - exp(0.72)) < 0.00001)
        #expect(widened.start + widened.duration > root.edit.duration)
        for point in [left, right] {
            lane.scrollWheel(with: try scrollEvent(at: point, x: -40, y: 2))
            lane.scrollWheel(with: try scrollEvent(at: point, y: -40, modifiers: .maskShift))
        }
        #expect(lane.trimDetails.map(\.duration) == [zoomed.duration, widened.duration])
        for detail in lane.trimDetails {
            #expect(abs(detail.start + detail.duration / 2 - detail.center) < 0.00001)
        }
        #expect(root.timelineZoom == 4)
        #expect(root.timelineStart == 3)
        #expect(root.autoTrim == proposal)
        #expect(!root.canUndo)
        root.adjustAutoTrim(start: true, to: 1.25)
        #expect(lane.trimDetails.first?.start == 1.25 - zoomed.duration / 2)
        #expect(lane.trimDetails.last?.start == widened.start)
        root.resetZoom()
        #expect(lane.trimDetails.map(\.duration) == [1, 1])
        #expect(lane.trimDetails.first?.center == 1.25)
        #expect(!root.canResetZoom)
        root.confirmAutoTrim()
        #expect(lane.trimDetails.isEmpty)
        #expect(!root.waveformVisible)
    }

    @Test func trimDetailZoomPadsBothEdgesAndResetsBetweenPreviews() throws {
        let root = model(duration: 10)
        defer { root.close() }
        root.waveform = AudioWaveform(peaks: (0..<1000).map { (200..<800).contains($0) ? 1 : 0 }, interval: 0.01)
        root.proposeAutoTrim()
        let lane = VideoTimelineView(model: root)
        lane.frame = NSRect(x: 0, y: 0, width: 1054, height: 84 + VideoTimelineView.videoDetailHeight)
        let details = lane.trimDetails
        try #require(details.count == 2)
        for detail in details {
            let point = NSPoint(x: detail.frame.midX, y: detail.frame.midY)
            for _ in 0..<4 { lane.scrollWheel(with: try scrollEvent(at: point, y: 100)) }
        }
        #expect(root.canResetZoom)
        #expect(lane.trimDetails.map(\.duration) == [20, 20])
        #expect(lane.trimDetails[0].start < 0)
        #expect(lane.trimDetails[1].start + 20 > root.edit.duration)
        let left = NSPoint(x: details[0].frame.midX, y: details[0].frame.midY)
        for _ in 0..<6 { lane.scrollWheel(with: try scrollEvent(at: left, y: -100)) }
        #expect(lane.trimDetails.map(\.duration) == [0.1, 20])
        #expect(lane.trimDetails.map(\.center) == details.map(\.center))
        root.cancelAutoTrim()
        #expect(!root.canResetZoom)
        root.proposeAutoTrim()
        #expect(lane.trimDetails.map(\.duration) == [1, 1])
    }

    @Test func trimConnectorsTrackSourceTimeAndClipAtViewportEdges() throws {
        let overview = NSRect(x: 38, y: 18, width: 800, height: 24)
        let start = AutoTrimDetail(frame: .zero, isStart: true, edge: 0, marker: 0.25)
        let end = AutoTrimDetail(frame: .zero, isStart: false, edge: 10, marker: 9.75)
        let left = try #require(start.sourceFrame(in: overview, visible: 0...10))
        let right = try #require(end.sourceFrame(in: overview, visible: 0...10))
        #expect(left.minX == overview.minX)
        #expect(left.width == 60)
        #expect(right.maxX == overview.maxX)
        #expect(right.width == 60)
        var wide = start
        wide.duration = 4
        let padded = try #require(wide.sourceFrame(in: overview, visible: 0...10))
        #expect(padded.minX == overview.minX)
        #expect(padded.width == 180)
        #expect(wide.start == -1.75)
        let zoomed = try #require(end.sourceFrame(in: overview, visible: 8...12))
        #expect(zoomed.midX == overview.minX + 350)
        #expect(zoomed.width == 200)
        #expect(start.sourceFrame(in: overview, visible: 8...12) == nil)
        #expect(start.sourceFrame(in: overview, visible: 0...0.5) == nil)
        let long = try #require(end.sourceFrame(in: overview, visible: 0...600))
        #expect(long.width == 20)
        #expect(overview.contains(long))
    }

    @Test func horizontalScrollPansZoomedTimelineWithoutShift() throws {
        let root = model(duration: 20)
        defer { root.close() }
        let view = VideoTimelineView(model: root)
        view.frame = NSRect(x: 0, y: 0, width: 1054, height: 136)
        let pointer = NSPoint(x: 500, y: 60)
        root.timelineZoom = 2
        root.timelineStart = 5

        // The visible ten seconds span 1,000 points. Ignore small vertical drift.
        view.scrollWheel(with: try scrollEvent(at: pointer, x: -100, y: 4))
        #expect(root.timelineStart == 6)
        view.scrollWheel(with: try scrollEvent(at: pointer, x: 4, y: -100))
        #expect(root.timelineStart == 6)
        view.scrollWheel(with: try scrollEvent(at: pointer, x: 800, y: 0))
        #expect(root.timelineStart == 0)
        view.scrollWheel(with: try scrollEvent(at: pointer, x: -1200, y: 0))
        #expect(root.timelineStart == 10)
        #expect(root.timelineZoom == 2)
    }

    @Test func trackListUsesOverlayScrollbarWhenRowsOverflow() async throws {
        let content = VStack(spacing: 0) {
            ForEach(0..<5) { _ in Color.clear.frame(height: 140) }
        }
        let view = TrackListScrollView { content }
        // Build through a hosting view to exercise the representable and layout.
        let host = NSHostingView(rootView: view)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 200)
        host.layoutSubtreeIfNeeded()
        func findScroll(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(findScroll).first
        }
        let scroll = try #require(findScroll(host))
        try await Task.sleep(for: .milliseconds(30))
        host.layoutSubtreeIfNeeded()
        scroll.layoutSubtreeIfNeeded()
        #expect(scroll.scrollerStyle == .overlay)
        #expect(scroll.hasVerticalScroller)
        #expect(scroll.documentView!.frame.height >= 700)
        #expect(scroll.documentView!.frame.width <= scroll.contentView.bounds.width + 1)

    }
    @Test func compactEditorHasResizablePreviewAndScrollsTracksWithoutZooming() async throws {
        _ = NSApplication.shared
        let root = model(duration: 20)
        let children = (0..<5).map { _ in model(duration: 20) }
        children.forEach { $0.parent = root }
        root.additionalTracks = children
        defer { root.close() }
        let host = NSHostingView(rootView: VideoEditorView(model: root, onFinish: {}))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 480),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        func descendants<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, of: type) }
        }
        let split = try #require(descendants(host, of: NSSplitView.self).first)
        #expect(!split.isVertical)
        let before = split.subviews[0].frame.height
        split.setPosition(130, ofDividerAt: 0)
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        #expect(split.subviews[0].frame.height < before)
        #expect(split.subviews[0].frame.height >= 100)
        #expect(split.frame.height <= 480)
        let scroll = try #require(descendants(host, of: NSScrollView.self).first { $0.hasVerticalScroller })
        let lane = try #require(descendants(scroll, of: VideoTimelineView.self).first)
        #expect(lane.frame.height == 84)
        #expect(scroll.contentView.bounds.height >= 180)
        let beforeScroll = scroll.contentView.bounds.origin.y
        let localPoint = lane.convert(NSPoint(x: 500, y: 60), to: nil)
        lane.scrollWheel(with: try scrollEvent(at: localPoint, y: -80))
        try await Task.sleep(for: .milliseconds(30))
        #expect(scroll.contentView.bounds.origin.y > beforeScroll)
        #expect(root.timelineZoom == 1)
        #expect(root.timelineStart == 0)

    }

}
