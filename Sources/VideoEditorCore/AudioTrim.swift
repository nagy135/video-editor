import Foundation

/// Proposed source-time boundaries. A missing boundary leaves that side alone.
public struct AudioTrim: Equatable, Sendable {
    public var start: Double?
    public var end: Double?
}

extension AudioWaveform {
    public func suggestedTrim(for edit: VideoEdit) -> AudioTrim? {
        let ranges = edit.retainedRanges
        guard let first = ranges.first, let last = ranges.last else { return nil }

        // Keep gaps in source time, but exclude deleted sound from both the
        // loudness reference and the search for sustained audio.
        var levels = [Float](repeating: 0, count: peaks.count)
        var retained: [Float] = []
        for range in ranges {
            let lower = max(0, Int(floor(range.lowerBound / interval)))
            let upper = min(peaks.count, Int(ceil(range.upperBound / interval)))
            guard lower < upper else { continue }
            levels[lower..<upper] = peaks[lower..<upper]
            retained.append(contentsOf: peaks[lower..<upper])
        }
        let window = max(3, Int(ceil(0.30 / interval)))
        guard levels.count >= window, retained.count >= window else { return nil }
        retained.sort()
        let reference = retained[retained.count * 9 / 10]
        guard reference > 0.00003 else { return nil }
        let active = reference * powf(10, -24 / 20)
        let quiet = reference * powf(10, -55 / 20)
        let attack = max(1, Int(ceil(0.10 / interval)))
        let gap = max(1, Int(ceil(0.05 / interval)))

        // Require an immediate attack as well as sustained energy. A click
        // followed by silence shouldn't qualify just because music starts later.
        func edge(fromEnd: Bool) -> Double? {
            func peak(_ i: Int) -> Float { levels[fromEnd ? levels.count - 1 - i : i] }
            for i in 0...(levels.count - window) where peak(i) >= active {
                var count = 0
                for j in i..<(i + attack) where peak(j) >= active { count += 1 }
                guard count * 5 >= attack * 4 else { continue }
                for j in (i + attack)..<(i + window) where peak(j) >= active { count += 1 }
                guard count * 5 >= window * 3 else { continue }

                // Recover the quieter attack or fade until 50 ms of quiet.
                var boundary = i
                var j = i
                while j > 0 && boundary - j < gap {
                    j -= 1
                    if peak(j) >= quiet { boundary = j }
                }
                return fromEnd ? Double(levels.count - boundary) * interval + 0.08
                               : Double(boundary) * interval - 0.01
            }
            return nil
        }

        guard let start = edge(fromEnd: false), let end = edge(fromEnd: true), start < end else { return nil }
        // Allow for floating-point rounding at exactly 10 ms after the safety margins.
        let minimumTrim = 0.01
        let trim = AudioTrim(start: start - first.lowerBound + 1e-9 >= minimumTrim ? start : nil,
                             end: last.upperBound - end + 1e-9 >= minimumTrim ? end : nil)
        return trim.start == nil && trim.end == nil ? nil : trim
    }
}
