import AVKit
import SwiftUI
import VideoEditorCore

struct VideoCropPreview: View {
    @ObservedObject var model: VideoEditorModel
    @State private var aspect = CropAspect.free
    @State private var drag: CropDrag?
    @State private var selection: CGRect?
    @State private var zoom = CropPreviewZoom()

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let source = model.cropFrameSize
                let fullFrame = CGRect(origin: .zero, size: source)
                let visible = model.cropEditing ? zoom.visible.scaled(to: source)
                    : model.crop?.pixelRect(in: source) ?? fullFrame
                let fitted = source.width > 0 && source.height > 0
                    ? AVMakeRect(aspectRatio: visible.size, insideRect: CGRect(origin: .zero, size: geometry.size))
                    : .zero
                let viewport = CropPreviewViewport(visible: visible, size: fitted.size)
                // The overlay and minimap are drawn by the AppKit player view.
                // A SwiftUI layer above it would win AppKit's cursor updates
                // and reset the pointer to an arrow on every zoom step.
                CropPlayer(player: model.player, sourceSize: source, viewport: viewport,
                           cropEditing: model.cropEditing || drag != nil,
                           input: cropInput(viewport: viewport, source: source),
                           overlay: overlay(in: viewport, source: source),
                           minimap: model.cropEditing && zoom.scale > 1 ? zoom.visible : nil)
            }
            if model.cropEditing { controls }
        }
        .background(.black)
        .onChange(of: model.cropEditing) { _, _ in
            aspect = .free
            zoom = CropPreviewZoom()
            clearDrag()
        }
        .onChange(of: model.cropFrameSize) { _, _ in
            aspect = .free
            zoom = CropPreviewZoom()
            clearDrag()
        }
        .onChange(of: model.crop) { _, crop in
            guard let ratio = aspect.ratio else { return }
            let size = model.cropFrameSize
            let rect = crop?.rect ?? VideoCrop.fullFrame
            let actual = rect.width * size.width / (rect.height * size.height)
            if abs(actual - ratio) > 0.001 { aspect = .free }
        }
        .onChange(of: model.saving) { _, saving in
            if saving { clearDrag() }
        }
    }

    private var controls: some View {
        HStack(spacing: 9) {
            Image(systemName: "crop")
                .foregroundStyle(Color(red: 1, green: 0.83, blue: 0.37))
                .accessibilityLabel("Crop mode")
            Picker("Crop aspect ratio", selection: $aspect) {
                ForEach(CropAspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .onChange(of: aspect) { _, aspect in fitCrop(to: aspect) }
            Spacer(minLength: 0)
            if zoom.scale > 1 {
                Button("\(Int((zoom.scale * 100).rounded()))%") {
                    zoom = CropPreviewZoom()
                }
                .help("Fit the full frame in the preview")
                .accessibilityLabel("Reset preview zoom")
            }
            Text(dimensions)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            Button("Reset") {
                aspect = .free
                model.setCrop(nil)
            }
            .disabled(model.crop == nil)
            .help("Restore the full frame")
            Button("Done", action: model.toggleCropEditing)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
        }
        .font(.system(size: 11))
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial)
        .environment(\.colorScheme, .dark)
        .disabled(model.saving)
    }

    private var dimensions: String {
        let crop = selection.flatMap { VideoCrop(rect: $0) } ?? model.crop
        let size = crop?.pixelRect(in: model.cropFrameSize).size ?? model.cropFrameSize
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    private func fitCrop(to aspect: CropAspect) {
        guard let ratio = aspect.ratio else { return }
        let frame = model.cropFrameSize
        let rect = (model.crop?.rect ?? VideoCrop.fullFrame).scaled(to: frame)
        let width = min(rect.width, rect.height * ratio)
        let height = width / ratio
        let fitted = CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        model.setCrop(VideoCrop(rect: fitted.normalized(in: frame)))
    }

    private func overlay(in viewport: CropPreviewViewport, source: CGSize) -> CropOverlay? {
        guard model.cropEditing || drag != nil, viewport.isUsable else { return nil }
        let crop = drag == nil ? model.crop?.rect : selection
        let shown = crop.map { viewport.previewRect(for: $0.scaled(to: source)) }
        return CropOverlay(box: shown.flatMap { $0.isEmpty ? nil : $0 }, thirds: drag != nil)
    }

    private func cropInput(viewport: CropPreviewViewport, source: CGSize) -> CropPreviewInput? {
        guard model.canCrop, viewport.isUsable else { return nil }
        return CropPreviewInput(
            drag: { start, point, modifiers, ended in
                if drag == nil {
                    let crop = model.cropEditing ? model.crop?.rect.scaled(to: source) : nil
                    drag = CropDrag(start: viewport.sourcePoint(at: start), crop: crop,
                                    handleRadius: 9 / viewport.pointsPerPixel)
                }
                let position = viewport.sourcePoint(at: point)
                let frame = CGRect(origin: .zero, size: source)
                if let rect = drag?.rectangle(at: position, in: frame, ratio: aspect.ratio,
                                              lockRatio: modifiers.contains(.shift), fromCenter: modifiers.contains(.option)),
                   !rect.isEmpty {
                    let normalized = rect.normalized(in: source)
                    selection = normalized
                    if ended {
                        model.setCrop(VideoCrop(rect: normalized))
                        if !model.cropEditing { model.toggleCropEditing() }
                    }
                }
                if ended { clearDrag() }
            },
            cancelDrag: clearDrag,
            cursor: { point in
                if model.cropEditing, let crop = model.crop {
                    let shown = viewport.previewRect(for: crop.rect.scaled(to: source))
                    if let handle = CropHandle.near(point, in: shown) { return handle.cursor }
                    if shown.contains(point) { return .openHand }
                }
                return .crosshair
            },
            magnify: { amount, point in
                guard model.cropEditing else { return }
                zoom.magnify(by: amount, at: CGPoint(x: point.x / viewport.size.width, y: point.y / viewport.size.height))
            },
            pan: { dx, dy in
                guard model.cropEditing, zoom.scale > 1 else { return }
                zoom.pan(by: CGPoint(x: dx / viewport.size.width, y: dy / viewport.size.height))
            },
            canMagnify: model.cropEditing,
            canPan: model.cropEditing && zoom.scale > 1
        )
    }

    private func clearDrag() {
        drag = nil
        selection = nil
    }
}

private enum CropAspect: String, CaseIterable {
    case free = "Free"
    case horizontal = "16:9"
    case vertical = "9:16"
    case square = "1:1"
    case portrait = "4:5"

    var ratio: CGFloat? {
        switch self {
        case .free: nil
        case .horizontal: 16.0 / 9
        case .vertical: 9.0 / 16
        case .square: 1
        case .portrait: 4.0 / 5
        }
    }
}

private struct CropHandle {
    let x: CGFloat
    let y: CGFloat

    static let all: [Self] = [
        .init(x: -1, y: -1), .init(x: 0, y: -1), .init(x: 1, y: -1),
        .init(x: -1, y: 0),                     .init(x: 1, y: 0),
        .init(x: -1, y: 1),  .init(x: 0, y: 1),  .init(x: 1, y: 1),
    ]

    func position(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
    }

    static func near(_ point: CGPoint, in rect: CGRect, radius: CGFloat = 9) -> Self? {
        var nearest: Self?
        var bestDistance = radius
        for handle in all {
            let center = handle.position(in: rect)
            let distance = hypot(center.x - point.x, center.y - point.y)
            if distance <= bestDistance {
                nearest = handle
                bestDistance = distance
            }
        }
        return nearest
    }

    var cursor: NSCursor {
        if x == 0 { return .resizeUpDown }
        if y == 0 { return .resizeLeftRight }
        let corner: NSCursor.FrameResizePosition = switch (x < 0, y < 0) {
        case (true, true): .topLeft
        case (false, true): .topRight
        case (true, false): .bottomLeft
        case (false, false): .bottomRight
        }
        return .frameResize(position: corner, directions: .all)
    }
}

private struct CropDrag {
    private enum Action {
        case draw
        case move(CGRect)
        case resize(CGRect, CropHandle)
    }

    private let start: CGPoint
    private let action: Action

    init(start: CGPoint, crop: CGRect?, handleRadius: CGFloat) {
        self.start = start
        if let crop, let handle = CropHandle.near(start, in: crop, radius: handleRadius) {
            action = .resize(crop, handle)
        } else if let crop, crop.contains(start) {
            action = .move(crop)
        } else {
            action = .draw
        }
    }

    func rectangle(at point: CGPoint, in frame: CGRect, ratio: CGFloat?, lockRatio: Bool, fromCenter: Bool) -> CGRect {
        let dx = point.x - start.x
        let dy = point.y - start.y
        switch action {
        case .draw:
            return sized(anchor: start, x: dx < 0 ? -1 : 1, y: dy < 0 ? -1 : 1,
                         width: abs(dx), height: abs(dy), in: frame,
                         ratio: ratio ?? (lockRatio ? 1 : nil))
        case .move(let rect):
            return CGRect(
                x: min(max(frame.minX, rect.minX + dx), frame.maxX - rect.width),
                y: min(max(frame.minY, rect.minY + dy), frame.maxY - rect.height),
                width: rect.width, height: rect.height
            )
        case .resize(let rect, let handle):
            let anchor = fromCenter ? CGPoint(x: rect.midX, y: rect.midY)
                : CGPoint(x: rect.midX - handle.x * rect.width / 2, y: rect.midY - handle.y * rect.height / 2)
            let factor: CGFloat = fromCenter ? 2 : 1
            let width = rect.width + dx * handle.x * factor
            let height = rect.height + dy * handle.y * factor
            let fixedRatio = ratio ?? (lockRatio ? rect.width / rect.height : nil)
            return sized(anchor: anchor, x: fromCenter ? 0 : handle.x, y: fromCenter ? 0 : handle.y,
                         width: width, height: height, in: frame, ratio: fixedRatio, resizing: handle)
        }
    }

    private func sized(anchor: CGPoint, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat,
                       in frame: CGRect, ratio: CGFloat?, resizing handle: CropHandle? = nil) -> CGRect {
        func capacity(at anchor: CGFloat, toward direction: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
            if direction < 0 { return anchor - lower }
            if direction > 0 { return upper - anchor }
            return 2 * min(anchor - lower, upper - anchor)
        }
        let maxWidth = max(0, capacity(at: anchor.x, toward: x, lower: frame.minX, upper: frame.maxX))
        let maxHeight = max(0, capacity(at: anchor.y, toward: y, lower: frame.minY, upper: frame.maxY))
        let minimum: CGFloat = handle == nil ? 0 : 2
        var w = min(maxWidth, max(minimum, width))
        var h = min(maxHeight, max(minimum, height))
        if let ratio {
            let proposed: CGFloat
            if let handle {
                if handle.x == 0 { proposed = height * ratio }
                else if handle.y == 0 { proposed = width }
                else { proposed = (width + height * ratio) / 2 }
            } else {
                proposed = max(w, h * ratio)
            }
            w = min(maxWidth, maxHeight * ratio, max(minimum, minimum * ratio, proposed))
            h = w / ratio
        }
        return CGRect(x: anchor.x - (1 - x) * w / 2, y: anchor.y - (1 - y) * h / 2, width: w, height: h)
    }
}

private extension CGRect {
    func scaled(to size: CGSize) -> CGRect {
        CGRect(x: minX * size.width, y: minY * size.height, width: width * size.width, height: height * size.height)
    }

    func normalized(in size: CGSize) -> CGRect {
        scaled(to: CGSize(width: 1 / size.width, height: 1 / size.height))
    }
}

struct CropPreviewZoom {
    private(set) var scale: CGFloat = 1
    private var origin = CGPoint.zero

    var visible: CGRect {
        CGRect(origin: origin, size: CGSize(width: 1 / scale, height: 1 / scale))
    }

    mutating func magnify(by amount: CGFloat, at anchor: CGPoint) {
        let next = min(16, max(1, scale * (1 + amount)))
        let change = 1 / scale - 1 / next
        scale = next
        setOrigin(CGPoint(x: origin.x + anchor.x * change, y: origin.y + anchor.y * change))
    }

    mutating func pan(by delta: CGPoint) {
        setOrigin(CGPoint(x: origin.x - delta.x / scale, y: origin.y - delta.y / scale))
    }

    private mutating func setOrigin(_ point: CGPoint) {
        let limit = 1 - 1 / scale
        origin = CGPoint(x: min(limit, max(0, point.x)), y: min(limit, max(0, point.y)))
    }
}

/// Shared conversion between the fitted preview and the full source's pixels.
struct CropPreviewViewport: Equatable {
    let visible: CGRect
    let size: CGSize

    var isUsable: Bool { visible.width > 0 && visible.height > 0 && size.width > 0 && size.height > 0 }
    var pointsPerPixel: CGFloat { size.width / visible.width }

    func sourcePoint(at point: CGPoint) -> CGPoint {
        CGPoint(x: visible.minX + min(size.width, max(0, point.x)) / pointsPerPixel,
                y: visible.minY + min(size.height, max(0, point.y)) / pointsPerPixel)
    }

    func previewRect(for pixels: CGRect) -> CGRect {
        CGRect(x: (pixels.minX - visible.minX) * pointsPerPixel, y: (pixels.minY - visible.minY) * pointsPerPixel,
               width: pixels.width * pointsPerPixel, height: pixels.height * pointsPerPixel)
    }
}

enum CropPreviewScroll {
    /// Classifies a crop-preview scroll event as pan or zoom.
    ///
    /// Trackpad (and other touch-surface) scrolls arrive as a phased gesture,
    /// optionally preceded by `.mayBegin`, then followed by momentum events.
    /// A classic mouse wheel never carries a gesture or momentum phase. The
    /// precursor can be skipped by a fast swipe or delivered to another view,
    /// so every phased or momentum event pans, without requiring `.mayBegin`.
    /// Command-scroll always zooms, which also gives touch mice a zoom gesture.
    static func shouldPan(phase: NSEvent.Phase, momentum: NSEvent.Phase, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        if modifiers.contains(.command) { return false }
        return !phase.isEmpty || !momentum.isEmpty
    }
}

private struct CropPreviewInput {
    let drag: (CGPoint, CGPoint, NSEvent.ModifierFlags, Bool) -> Void
    let cancelDrag: () -> Void
    let cursor: (CGPoint) -> NSCursor
    let magnify: (CGFloat, CGPoint) -> Void
    let pan: (CGFloat, CGFloat) -> Void
    let canMagnify: Bool
    let canPan: Bool
}

private struct CropPlayer: NSViewRepresentable {
    let player: AVPlayer
    let sourceSize: CGSize
    let viewport: CropPreviewViewport
    let cropEditing: Bool
    let input: CropPreviewInput?
    let overlay: CropOverlay?
    let minimap: CGRect?

    func makeNSView(context: Context) -> CropPlayerView {
        CropPlayerView(player: player)
    }

    func updateNSView(_ view: CropPlayerView, context: Context) {
        view.update(sourceSize: sourceSize, viewport: viewport, cropEditing: cropEditing, input: input)
        view.overlayView.update(overlay: overlay)
        view.updateMinimap(visible: minimap, player: player)
    }
}

/// The crop box, in top-left preview points, or nil to outline the whole frame.
struct CropOverlay: Equatable {
    var box: CGRect?
    var thirds: Bool
}

private final class CropPlayerView: NSView, NSGestureRecognizerDelegate {
    private let clipView = CropClipView()
    private let playerView = AVPlayerView()
    let overlayView = CropOverlayView()
    private let minimap = CropMinimapView()
    /// The cursor shown for the whole of a drag, independent of hover hits.
    private var heldCursor: NSCursor?
    private var sourceSize = CGSize.zero
    private var viewport = CropPreviewViewport(visible: .zero, size: .zero)
    private var input: CropPreviewInput?
    private lazy var cropDrag = NSPanGestureRecognizer(target: self, action: #selector(dragChanged))
    private lazy var viewportPan = NSPanGestureRecognizer(target: self, action: #selector(panChanged))
    private lazy var pinch = NSMagnificationGestureRecognizer(target: self, action: #selector(pinchChanged))
    private var pinchScale: CGFloat = 1

    override var isFlipped: Bool { true }

    init(player: AVPlayer) {
        super.init(frame: .zero)
        clipView.wantsLayer = true
        clipView.layer?.masksToBounds = true
        addSubview(clipView)
        playerView.controlsStyle = .none
        playerView.videoGravity = .resizeAspect
        playerView.player = player
        clipView.addSubview(playerView)
        // Frontmost in the clip view, so AppKit asks it, rather than the player
        // or the hosting view, for the cursor after every relayout.
        overlayView.frame = clipView.bounds
        overlayView.autoresizingMask = [.width, .height]
        overlayView.cursor = { [weak self] in self?.hoverCursor() }
        clipView.cursor = overlayView.cursor
        clipView.addSubview(overlayView)
        minimap.isHidden = true
        addSubview(minimap)
        clipView.addGestureRecognizer(cropDrag)
        viewportPan.buttonMask = 0x2
        clipView.addGestureRecognizer(viewportPan)
        clipView.addGestureRecognizer(pinch)
        cropDrag.delegate = self
        pinch.delegate = self
        cropDrag.isEnabled = false
        viewportPan.isEnabled = false
        pinch.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(sourceSize: CGSize, viewport: CropPreviewViewport, cropEditing: Bool, input: CropPreviewInput?) {
        playerView.allowsVideoFrameAnalysis = !cropEditing
        self.input = input
        clipView.input = input
        let canDrag = input != nil
        if cropDrag.isEnabled != canDrag { cropDrag.isEnabled = canDrag }
        let canMagnify = input?.canMagnify == true
        if pinch.isEnabled != canMagnify { pinch.isEnabled = canMagnify }
        let canPan = input?.canPan == true
        if viewportPan.isEnabled != canPan { viewportPan.isEnabled = canPan }
        if input == nil { heldCursor = nil }
        guard self.sourceSize != sourceSize || self.viewport != viewport else {
            // The crop or mode may have changed under a still pointer.
            refreshCursor()
            return
        }
        self.sourceSize = sourceSize
        self.viewport = viewport
        needsLayout = true
    }

    func updateMinimap(visible: CGRect?, player: AVPlayer) {
        let hidden = visible == nil || !viewport.isUsable
        if minimap.isHidden != hidden {
            minimap.isHidden = hidden
            needsLayout = true
        }
        minimap.update(player: hidden ? nil : player, visible: hidden ? nil : visible)
    }

    var minimapFrame: CGRect? { minimap.isHidden ? nil : minimap.frame }
    var minimapViewport: CGRect? { minimap.isHidden ? nil : minimap.visible }

    // The minimap can sit over the video when space is short. Keep AppKit's
    // cursor updates there on the crop cursor instead of the hosting arrow.
    override func cursorUpdate(with event: NSEvent) {
        if let cursor = hoverCursor() { cursor.set() } else { super.cursorUpdate(with: event) }
    }

    /// The cursor for the pointer's current position, or nil outside the preview.
    private func hoverCursor() -> NSCursor? {
        guard let input, let window else { return nil }
        if let heldCursor { return heldCursor }
        let point = clipView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard clipView.bounds.contains(point) else { return nil }
        return input.cursor(clipView.topLeftPoint(point))
    }

    /// Zoom, pan and crop edits move content under a still pointer without any
    /// mouse event, so re-apply the hover cursor after each of them.
    private func refreshCursor() {
        guard let cursor = hoverCursor(), let window, window.isKeyWindow, NSApp.isActive,
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
        else { return }
        if NSCursor.current != cursor { cursor.set() }
    }

    private func hold(_ cursor: NSCursor?) {
        heldCursor = cursor
        if let cursor { cursor.set() } else { refreshCursor() }
    }

    override func layout() {
        super.layout()
        guard viewport.isUsable else {
            clipView.frame = bounds
            playerView.frame = clipView.bounds
            return
        }
        let pixels = viewport.visible
        let scale = viewport.pointsPerPixel
        clipView.frame = CGRect(x: bounds.midX - viewport.size.width / 2, y: bounds.midY - viewport.size.height / 2,
                                width: viewport.size.width, height: viewport.size.height)
        // The clipped subview uses AppKit's bottom-left coordinates.
        playerView.frame = CGRect(x: -pixels.minX * scale, y: (pixels.maxY - sourceSize.height) * scale,
                                  width: sourceSize.width * scale, height: sourceSize.height * scale)
        if !minimap.isHidden {
            minimap.frame = CropMinimapLayout.frame(in: bounds, video: clipView.frame, sourceSize: sourceSize)
        }
        refreshCursor()
    }

    @objc private func dragChanged(_ gesture: NSPanGestureRecognizer) {
        guard let input else { return }
        switch gesture.state {
        case .began, .changed, .ended:
            let point = clipView.topLeftPoint(gesture.location(in: clipView))
            let delta = gesture.translation(in: self)
            let start = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
            if gesture.state == .began {
                // Keep the grab cursor for the whole drag, as the box moves under it.
                let cursor = input.cursor(start)
                hold(cursor == .openHand ? .closedHand : cursor)
            }
            input.drag(start, point, NSApp.currentEvent?.modifierFlags ?? [], gesture.state == .ended)
            if gesture.state == .ended { hold(nil) }
        case .cancelled, .failed:
            input.cancelDrag()
            hold(nil)
        default:
            break
        }
    }

    @objc private func pinchChanged(_ gesture: NSMagnificationGestureRecognizer) {
        guard let input else { return }
        switch gesture.state {
        case .began, .changed, .ended:
            if gesture.state == .began { pinchScale = 1 }
            let scale = max(0.01, 1 + gesture.magnification)
            let point = clipView.topLeftPoint(gesture.location(in: clipView))
            input.magnify(scale / pinchScale - 1, point)
            pinchScale = scale
        default:
            break
        }
    }

    @objc private func panChanged(_ gesture: NSPanGestureRecognizer) {
        guard let input else { return }
        switch gesture.state {
        case .began, .changed, .ended:
            if gesture.state == .began { hold(.closedHand) }
            let delta = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            input.pan(delta.x, delta.y)
            if gesture.state == .ended { hold(nil) }
        case .cancelled, .failed:
            hold(nil)
        default:
            break
        }
    }

    func gestureRecognizer(_ gesture: NSGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool {
        (gesture === cropDrag && other === pinch) || (gesture === pinch && other === cropDrag)
    }
}

private final class CropClipView: NSView {
    var input: CropPreviewInput?
    var cursor: () -> NSCursor? = { nil }

    override func cursorUpdate(with event: NSEvent) {
        if let cursor = cursor() { cursor.set() } else { super.cursorUpdate(with: event) }
    }

    func topLeftPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: bounds.height - point.y)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard input?.canMagnify == true else { return super.hitTest(point) }
        // The player handles wheel events itself. Route crop-mode input to the
        // viewport so a wheel or trackpad scroll controls the view, not time.
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard let input, input.canMagnify else { super.scrollWheel(with: event); return }
        if CropPreviewScroll.shouldPan(phase: event.phase, momentum: event.momentumPhase, modifiers: event.modifierFlags) {
            input.pan(event.scrollingDeltaX, event.scrollingDeltaY)
        } else if event.scrollingDeltaY != 0 {
            let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.012 : 0.12
            let step = max(-0.5, min(0.5, event.scrollingDeltaY * sensitivity))
            let point = topLeftPoint(convert(event.locationInWindow, from: nil))
            input.magnify(exp(step) - 1, point)
        }
    }
}

/// Draws the crop box and minimap and owns the preview's cursor. It takes no
/// clicks, but as the frontmost view AppKit routes cursor updates through it,
/// so it re-applies the crop cursor, not the arrow, whenever AppKit re-evaluates.
final class CropOverlayView: NSView {
    var cursor: () -> NSCursor? = { nil }
    private var overlay: CropOverlay?
    private static let accent = NSColor(red: 1, green: 0.83, blue: 0.37, alpha: 1)

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // inVisibleRect follows every relayout, so the area is never rebuilt
        // and never emits synthetic exit and enter events.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .cursorUpdate, .mouseMoved],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(overlay: CropOverlay?) {
        guard self.overlay != overlay else { return }
        self.overlay = overlay
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func cursorUpdate(with event: NSEvent) {
        if let cursor = cursor() { cursor.set() } else { super.cursorUpdate(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        if let cursor = cursor(), NSCursor.current != cursor { cursor.set() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let overlay else { return }
        guard let box = overlay.box else {
            Self.accent.setStroke()
            let frame = NSBezierPath(rect: bounds.insetBy(dx: 0.75, dy: 0.75))
            frame.lineWidth = 1.5
            frame.stroke()
            return
        }
        let shade = NSBezierPath(rect: bounds)
        shade.append(NSBezierPath(rect: box))
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.58).setFill()
        shade.fill()
        Self.accent.setStroke()
        let outline = NSBezierPath(rect: box)
        outline.lineWidth = 1.5
        outline.stroke()
        if overlay.thirds {
            let thirds = NSBezierPath()
            for fraction in [1.0 / 3, 2.0 / 3] {
                let x = box.minX + box.width * fraction
                let y = box.minY + box.height * fraction
                thirds.move(to: CGPoint(x: x, y: box.minY))
                thirds.line(to: CGPoint(x: x, y: box.maxY))
                thirds.move(to: CGPoint(x: box.minX, y: y))
                thirds.line(to: CGPoint(x: box.maxX, y: y))
            }
            thirds.lineWidth = 0.75
            NSColor.white.withAlphaComponent(0.55).setStroke()
            thirds.stroke()
        }
        Self.accent.setFill()
        for handle in CropHandle.all {
            let point = handle.position(in: box)
            let grip = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
            NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

enum CropMinimapLayout {
    /// Places the minimap in the black space beside the video, preferring the
    /// right side, then below it, and only overlaps the video's bottom-right
    /// corner when the preview leaves no room around it.
    static func frame(in bounds: CGRect, video: CGRect, sourceSize: CGSize) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return .zero }
        let aspect = sourceSize.width / sourceSize.height
        let inset: CGFloat = 10, smallest: CGFloat = 72, largest: CGFloat = 160
        func sized(width: CGFloat, height: CGFloat) -> CGSize {
            let w = max(0, min(largest, width, height * aspect))
            return CGSize(width: w, height: w / aspect)
        }
        let right = bounds.maxX - video.maxX - 2 * inset
        let side = sized(width: right, height: min(bounds.height * 0.4, bounds.height - 2 * inset))
        if side.width >= smallest {
            return CGRect(x: bounds.maxX - inset - side.width, y: bounds.maxY - inset - side.height,
                          width: side.width, height: side.height).integral
        }
        let below = sized(width: bounds.width * 0.3, height: bounds.maxY - video.maxY - 2 * inset)
        if below.width >= smallest {
            return CGRect(x: bounds.maxX - inset - below.width, y: bounds.maxY - inset - below.height,
                          width: below.width, height: below.height).integral
        }
        let over = sized(width: max(smallest, video.width * 0.2), height: video.height * 0.3)
        return CGRect(x: video.maxX - inset - over.width, y: video.maxY - inset - over.height,
                      width: over.width, height: over.height).integral
    }
}

/// The full source frame with the zoomed preview's region outlined. The
/// thumbnail is a second layer on the same player, so it costs no frame
/// extraction and always shows the frame the main preview shows.
private final class CropMinimapView: NSView {
    private let video = NSView()
    private let frameView = CropMinimapFrame()
    private let videoLayer = AVPlayerLayer()
    private(set) var visible: CGRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        layer?.borderWidth = 1
        videoLayer.videoGravity = .resizeAspect
        video.layer = videoLayer
        video.wantsLayer = true
        video.frame = bounds
        video.autoresizingMask = [.width, .height]
        addSubview(video)
        frameView.frame = bounds
        frameView.autoresizingMask = [.width, .height]
        addSubview(frameView)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(player: AVPlayer?, visible: CGRect?) {
        // Detach while hidden, so the minimap costs nothing when not zoomed.
        if videoLayer.player !== player { videoLayer.player = player }
        self.visible = visible
        if frameView.visible != visible {
            frameView.visible = visible
            frameView.needsDisplay = true
        }
    }
}

private final class CropMinimapFrame: NSView {
    var visible: CGRect?
    private static let accent = NSColor(red: 1, green: 0.83, blue: 0.37, alpha: 1)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let visible else { return }
        let region = CGRect(x: visible.minX * bounds.width, y: visible.minY * bounds.height,
                            width: visible.width * bounds.width, height: visible.height * bounds.height)
            .intersection(bounds).insetBy(dx: 0.75, dy: 0.75)
        let shade = NSBezierPath(rect: bounds)
        shade.append(NSBezierPath(rect: region))
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.5).setFill()
        shade.fill()
        let outline = NSBezierPath(rect: region)
        outline.lineWidth = 1.5
        Self.accent.setStroke()
        outline.stroke()
    }
}
