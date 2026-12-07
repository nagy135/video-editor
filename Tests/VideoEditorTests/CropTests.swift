import AppKit
import AVFoundation
import Testing
import VideoEditorCore
@testable import VideoEditor

struct CropPreviewZoomTests {
    @Test func wheelScrollZoomsAndTrackpadScrollPansThroughMomentum() {
        let sequence: [(phase: NSEvent.Phase, momentum: NSEvent.Phase, pans: Bool)] = [
            // A classic wheel carries no gesture or momentum phase.
            ([], [], false),
            // A trackpad gesture with its precursor, then momentum.
            (.mayBegin, [], true),
            (.began, [], true),
            (.changed, [], true),
            (.ended, [], true),
            ([], .began, true),
            ([], .changed, true),
            ([], .ended, true),
            // A fast swipe skips mayBegin, or it reached another view.
            (.began, [], true),
            (.changed, [], true),
            (.ended, [], true),
            // Momentum whose gesture began elsewhere still pans.
            ([], .changed, true),
            ([], [], false),
        ]
        for event in sequence {
            #expect(CropPreviewScroll.shouldPan(phase: event.phase, momentum: event.momentum) == event.pans)
        }
    }

    @Test func commandScrollZoomsFromAnyDevice() {
        #expect(!CropPreviewScroll.shouldPan(phase: .changed, momentum: [], modifiers: .command))
        #expect(!CropPreviewScroll.shouldPan(phase: [], momentum: .changed, modifiers: .command))
        #expect(!CropPreviewScroll.shouldPan(phase: [], momentum: [], modifiers: .command))
        #expect(CropPreviewScroll.shouldPan(phase: .changed, momentum: [], modifiers: .option))
    }

    @Test func minimapUsesTheBlackSpaceBesideTheVideo() {
        let source = CGSize(width: 1920, height: 1080)
        // Wide preview: letterbox space on the right.
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 400)
        let video = CGRect(x: 144, y: 0, width: 711, height: 400)
        let side = CropMinimapLayout.frame(in: bounds, video: video, sourceSize: source)
        #expect(side.minX >= video.maxX)
        #expect(side.maxX <= bounds.maxX)
        #expect(side.maxY <= bounds.maxY && side.maxY > bounds.maxY - 20)
        #expect(side.width >= 72)
        #expect(abs(side.width / side.height - source.width / source.height) < 0.05)

        // Tall preview: letterbox space below.
        let tall = CGRect(x: 0, y: 0, width: 600, height: 700)
        let tallVideo = CGRect(x: 0, y: 181, width: 600, height: 338)
        let below = CropMinimapLayout.frame(in: tall, video: tallVideo, sourceSize: source)
        #expect(below.minY >= tallVideo.maxY)
        #expect(below.maxX <= tall.maxX)

        // No room around the video: overlap its bottom-right corner.
        let tight = CGRect(x: 0, y: 0, width: 640, height: 360)
        let over = CropMinimapLayout.frame(in: tight, video: tight, sourceSize: source)
        #expect(tight.contains(over))
        #expect(over.maxX > tight.maxX - 20 && over.maxY > tight.maxY - 20)
    }

    @Test func zoomKeepsTheSourcePointUnderThePointerAndOnlyChangesThePreview() throws {
        let source = CGSize(width: 1920, height: 1080)
        let view = CGSize(width: 640, height: 360)
        let point = CGPoint(x: 480, y: 120)
        let base = CropPreviewViewport(visible: CGRect(origin: .zero, size: source), size: view)
        let anchor = base.sourcePoint(at: point)
        let crop = try #require(VideoCrop(rect: CGRect(x: 0.6, y: 0.25, width: 0.2, height: 0.25)))
        let pixels = crop.pixelRect(in: source)

        var zoom = CropPreviewZoom()
        zoom.magnify(by: 3, at: CGPoint(x: point.x / view.width, y: point.y / view.height))
        let region = zoom.visible
        let visible = CGRect(x: region.minX * source.width, y: region.minY * source.height,
                             width: region.width * source.width, height: region.height * source.height)
        let zoomed = CropPreviewViewport(visible: visible, size: view)
        #expect(zoom.scale == 4)
        #expect(abs(zoomed.sourcePoint(at: point).x - anchor.x) < 0.001)
        #expect(abs(zoomed.sourcePoint(at: point).y - anchor.y) < 0.001)
        #expect(abs(zoomed.previewRect(for: pixels).width - 4 * base.previewRect(for: pixels).width) < 0.001)
        let screen = zoomed.previewRect(for: pixels)
        #expect(abs(zoomed.sourcePoint(at: screen.origin).x - pixels.minX) < 0.001)
        #expect(abs(zoomed.sourcePoint(at: screen.origin).y - pixels.minY) < 0.001)
    }

    @Test func previewPanStaysInsideSourceAndZoomOutRestoresFullFrame() {
        var zoom = CropPreviewZoom()
        zoom.magnify(by: 1, at: CGPoint(x: 0.5, y: 0.5))
        zoom.pan(by: CGPoint(x: -3, y: 3))
        #expect(zoom.visible == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        zoom.magnify(by: -0.5, at: CGPoint(x: 0.8, y: 0.25))
        #expect(zoom.visible == VideoCrop.fullFrame)
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["VIDEO_EDITOR_TEST_FIXTURE"] != nil))
@MainActor
struct CropTests {
    @Test func cropMatchesSourcePixelsOnSingleAndMultiTrackExports() async throws {
        let fixture = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEO_EDITOR_TEST_FIXTURE"]!)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.mp4")
        try FileManager.default.copyItem(at: fixture, to: source)

        let model = VideoEditorModel(url: source)
        defer { model.close() }
        await model.load()
        model.edit.start = 1
        model.edit.end = 4
        model.edit.audioMuted = false
        model.changed()
        let uncropped = try await model.exportVideo()
        let crop = try #require(VideoCrop(rect: CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.4)))
        let pixels = crop.pixelRect(in: model.cropFrameSize)
        let originalImage = try await frame(of: uncropped, at: 0.5)
        let expected = try #require(originalImage.cropping(to: pixels))

        model.setCrop(crop)
        #expect(model.renderedURL == nil)
        let cropped = try await model.exportVideo()
        try await check(cropped, matches: expected, at: 0.5, duration: 3)
        let originalAudio = try await AVURLAsset(url: uncropped).loadTracks(withMediaType: .audio).count
        #expect(try await AVURLAsset(url: cropped).loadTracks(withMediaType: .audio).count == originalAudio)

        await model.addTrack(url: source)
        #expect(model.crop == crop)
        let composite = try await model.exportVideo()
        try await check(composite, matches: expected, at: 1.5, duration: 6)

        let track = model.activeTrack
        track.toggleOutputMute()
        model.undoEditorEdit()
        #expect(track.edit.audioMuted)
        #expect(model.crop == crop)
        model.undoEditorEdit()
        #expect(model.crop == nil)
        #expect(model.renderedURL == nil)
        #expect(model.edit.start == 1)
        #expect(model.edit.end == 4)
    }

    private func frame(of url: URL, at time: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }

    private func check(_ url: URL, matches expected: CGImage, at time: Double, duration: Double) async throws {
        let actual = try await frame(of: url, at: time)
        #expect(actual.width == expected.width)
        #expect(actual.height == expected.height)
        let actualDuration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(actualDuration - duration) < 0.06)

        // Comparing a downsample tolerates encoder noise while catching shifted
        // picture content or a crop applied on the wrong side of the frame.
        let actualPixels = try pixels(in: actual)
        let expectedPixels = try pixels(in: expected)
        let meanError = zip(actualPixels, expectedPixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            / actualPixels.count
        #expect(meanError < 12)
    }

    private func pixels(in image: CGImage) throws -> [UInt8] {
        let side = 16
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                             bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let data = try #require(context.data)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<(side * side * 4)).filter { $0 % 4 != 3 }.map { bytes[$0] }
    }
}
