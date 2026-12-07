import Foundation

/// A source on the shared timeline. Removed footage leaves empty timeline space.
public struct VideoTrack: Sendable {
    public var url: URL
    public var edit: VideoEdit

    public init(url: URL, edit: VideoEdit) {
        self.url = url
        self.edit = edit
    }

    public var placedRanges: [Range<Double>] {
        edit.retainedRanges.map { range in
            var clip = edit
            clip.start = range.lowerBound
            clip.end = range.upperBound
            clip.cuts = []
            return range.lowerBound..<(range.lowerBound + clip.outputDuration)
        }
    }

    public static func overlaps(for index: Int, in tracks: [VideoTrack]) -> [Range<Double>] {
        guard tracks.indices.contains(index) else { return [] }
        return tracks[index].edit.retainedRanges.flatMap { range in
            tracks.enumerated().filter { $0.offset != index }.flatMap { _, track in
                track.edit.retainedRanges.compactMap { other in
                    let start = max(range.lowerBound, other.lowerBound)
                    let end = min(range.upperBound, other.upperBound)
                    return end > start ? start..<end : nil
                }
            }
        }
    }
}

extension VideoEdit {
    /// Paint footage back into a gap without changing any footage outside it.
    public mutating func restoreSegment(from a: Double, to b: Double) {
        let lower = max(0, min(duration, min(a, b)))
        let upper = max(0, min(duration, max(a, b)))
        guard upper - lower >= 0.05 else { return }
        if lower < start { cuts.append(VideoCut(start: upper, end: start)); start = lower }
        if upper > end { cuts.append(VideoCut(start: end, end: lower)); end = upper }
        cuts = cuts.flatMap { cut -> [VideoCut] in
            guard cut.end > lower, cut.start < upper else { return [cut] }
            var pieces: [VideoCut] = []
            if cut.start < lower { pieces.append(VideoCut(start: cut.start, end: lower)) }
            if cut.end > upper { pieces.append(VideoCut(start: upper, end: cut.end)) }
            return pieces
        }.filter { $0.end >= $0.start }
    }
}
