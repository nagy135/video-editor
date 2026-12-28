import AppKit

/// A source window centered on the cut, even beyond the recording edges.
@MainActor
struct AutoTrimDetail {
    let frame: NSRect
    let isStart: Bool
    let edge: Double
    let marker: Double?
    var center: Double { marker ?? edge }
    var duration = 1.0
    var start: Double { center - duration / 2 }
    private var proposed: Bool { center != edge }
    private var removalWidth: CGFloat { min(frame.width / 2, abs(center - edge) * frame.width / duration) }
    private var accent: NSColor {
        proposed ? NSColor(srgbRed: 1, green: 0.46, blue: 0.44, alpha: 1) : .secondaryLabelColor
    }

    /// Keep a visible outline on long recordings. Don't point at unrelated
    /// footage if the user has panned past the cut or zoomed in closer.
    func sourceFrame(in overview: NSRect, visible: ClosedRange<Double>) -> NSRect? {
        let span = visible.upperBound - visible.lowerBound
        guard visible.contains(center), span > duration else { return nil }
        let scale = overview.width / span
        let x = overview.minX + (center - visible.lowerBound) * scale
        let halfWidth = max(10, duration * scale / 2)
        let left = max(overview.minX, x - halfWidth)
        let right = min(overview.maxX, x + halfWidth)
        return NSRect(x: left, y: overview.minY, width: right - left, height: overview.height)
    }

    func drawConnector(from source: NSRect) {
        let outline = source.insetBy(dx: -2, dy: -2)
        let link = NSBezierPath()
        link.move(to: NSPoint(x: frame.minX + 5, y: frame.minY))
        link.line(to: NSPoint(x: outline.minX + 2, y: outline.maxY))
        link.line(to: NSPoint(x: outline.maxX - 2, y: outline.maxY))
        link.line(to: NSPoint(x: frame.maxX - 5, y: frame.minY))
        NSColor.secondaryLabelColor.withAlphaComponent(0.13).setFill()
        link.fill()
        NSColor.secondaryLabelColor.setStroke()
        link.stroke()
        NSColor.labelColor.withAlphaComponent(0.85).setStroke()
        NSBezierPath(roundedRect: outline, xRadius: 4, yRadius: 4).stroke()
    }

    static func drawDivider(at x: CGFloat, from top: CGFloat, to bottom: CGFloat) {
        let middle = (top + bottom) / 2
        let lines = NSBezierPath()
        lines.move(to: NSPoint(x: x, y: top))
        lines.line(to: NSPoint(x: x, y: middle - 10))
        lines.move(to: NSPoint(x: x, y: middle + 10))
        lines.line(to: NSPoint(x: x, y: bottom))
        for dx in [-2.0, 2.0] {
            lines.move(to: NSPoint(x: x + dx - 2, y: middle + 5))
            lines.line(to: NSPoint(x: x + dx + 2, y: middle - 5))
        }
        NSColor.secondaryLabelColor.setStroke()
        lines.stroke()
    }

    func draw(waveform: (NSRect) -> Void) {
        let border = NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        border.addClip()
        NSColor.controlBackgroundColor.setFill()
        border.fill()
        if proposed { drawRemoval() }
        // Keep the flag and legend clear of peaks even in a short video lane.
        let plot = frame.insetBy(dx: 0, dy: 23)
        if plot.height > 0 { waveform(plot) }
        accent.setFill()
        NSRect(x: frame.midX - 1, y: frame.minY, width: 2, height: frame.height).fill()
        drawFlag()
        if proposed {
            drawLegend(remove: true)
            drawLegend(remove: false)
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.secondaryLabelColor.setStroke()
        border.stroke()
    }

    private func drawRemoval() {
        let width = removalWidth
        let area = NSRect(x: isStart ? frame.midX - width : frame.midX, y: frame.minY,
                          width: width, height: frame.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: area).addClip()
        NSColor.systemRed.withAlphaComponent(0.18).setFill()
        area.fill()
        let hatch = NSBezierPath()
        for x in stride(from: area.minX - area.height, to: area.maxX, by: 9) {
            hatch.move(to: NSPoint(x: x, y: area.maxY))
            hatch.line(to: NSPoint(x: x + area.height, y: area.minY))
        }
        NSColor.systemRed.withAlphaComponent(0.23).setStroke()
        hatch.stroke()
    }

    private func drawFlag() {
        let title = isStart ? "Start" : "End"
        let label = title + "  " + VideoEditorView.time(center) + (proposed ? "" : "  ·  unchanged")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: proposed ? NSColor.black : NSColor.textBackgroundColor
        ]
        let size = label.size(withAttributes: attributes)
        let flag = NSRect(x: frame.midX - size.width / 2 - 10, y: frame.minY - 5, width: size.width + 20, height: 27)
        accent.setFill()
        NSBezierPath(roundedRect: flag, xRadius: 5, yRadius: 5).fill()
        let tip = NSBezierPath()
        tip.move(to: NSPoint(x: frame.midX - 5, y: flag.maxY))
        tip.line(to: NSPoint(x: frame.midX, y: flag.maxY + 5))
        tip.line(to: NSPoint(x: frame.midX + 5, y: flag.maxY))
        tip.fill()
        label.draw(at: NSPoint(x: flag.minX + 10, y: frame.minY + 11 - size.height / 2), withAttributes: attributes)
    }

    private func drawLegend(remove: Bool) {
        let text = remove ? "✕  Remove" : "✓  Keep"
        let color = remove ? NSColor.systemRed : NSColor.systemTeal
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: color.blended(withFraction: 0.45, of: .labelColor) ?? color
        ]
        let size = text.size(withAttributes: attributes)
        // Follow the striped portion instead of labeling empty padding as removed.
        let offset = remove ? max(removalWidth / 2, size.width / 2 + 6) : frame.width / 4
        let x = frame.midX + (isStart == remove ? -offset : offset)
        text.draw(at: NSPoint(x: x - size.width / 2, y: frame.maxY - size.height - 6), withAttributes: attributes)
    }
}
