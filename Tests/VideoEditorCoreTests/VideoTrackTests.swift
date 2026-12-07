import Foundation
import Testing
@testable import VideoEditorCore

struct VideoTrackTests {
    @Test func restoringAnEmptyTrackAndTrimmedEdgesPreservesOtherGaps() {
        var edit = VideoEdit(duration: 12)
        edit.cuts = [VideoCut(start: 0, end: 12)]
        edit.restoreSegment(from: 8, to: 5)
        #expect(edit.retainedRanges == [5..<8])
        edit.restoreSegment(from: 1, to: 3)
        #expect(edit.retainedRanges == [1..<3, 5..<8])
        edit.start = 2
        edit.end = 7
        edit.restoreSegment(from: 9, to: 10)
        #expect(edit.retainedRanges == [2..<3, 5..<7, 9..<10])
        edit.restoreSegment(from: -3, to: 1)
        #expect(edit.retainedRanges == [0..<1, 2..<3, 5..<7, 9..<10])
    }

    @Test func overlapsMarkBothTracksAndExcludeGapsAndTouchingEdges() {
        var a = VideoEdit(duration: 12)
        a.cuts = [VideoCut(start: 4, end: 8)]
        var b = VideoEdit(duration: 12)
        b.start = 3
        b.end = 9
        let url = URL(fileURLWithPath: "/clip.mp4")
        let tracks = [VideoTrack(url: url, edit: a), VideoTrack(url: url, edit: b)]
        #expect(VideoTrack.overlaps(for: 0, in: tracks) == [3..<4, 8..<9])
        #expect(VideoTrack.overlaps(for: 1, in: tracks) == [3..<4, 8..<9])
        b.start = 4
        b.end = 8
        #expect(VideoTrack.overlaps(for: 0, in: [tracks[0], VideoTrack(url: url, edit: b)]).isEmpty)
    }
}
