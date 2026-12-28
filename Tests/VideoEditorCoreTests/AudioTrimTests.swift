import Testing
@testable import VideoEditorCore

struct AudioTrimTests {
    @Test func acceptsTenMillisecondsOnEitherSideAfterSafetyMargins() throws {
        let peaks: [Float] = (0..<200).map { (5..<191).contains($0) ? 1 : 0 }
        let waveform = AudioWaveform(peaks: peaks, interval: 0.01)
        var edit = VideoEdit(duration: 2)
        let trim = try #require(waveform.suggestedTrim(for: edit))
        #expect(trim.start == 0.04)
        let end = try #require(trim.end)
        #expect(abs(end - 1.99) < 1e-9)

        edit.start = 0.03
        #expect(waveform.suggestedTrim(for: edit)?.start == 0.04)
        edit.start = 0.031
        edit.end = 1.999
        #expect(waveform.suggestedTrim(for: edit) == nil)
    }

    @Test(arguments: [Float(1), 0.02])
    func rejectsIsolatedNoiseAndRecoversQuietAttackAndFade(volume: Float) throws {
        var peaks = [Float](repeating: 0, count: 500)
        for i in 12..<18 { peaks[i] = 1; peaks[500 - i] = 1 }
        for i in 53..<67 { peaks[i] = volume * 0.0002 }
        for i in 67..<400 { peaks[i] = volume * 0.01 }
        for i in 68..<370 { peaks[i] = volume }
        let waveform = AudioWaveform(peaks: peaks, interval: 0.01)
        let trim = try #require(waveform.suggestedTrim(for: VideoEdit(duration: 5)))
        let start = try #require(trim.start)
        let end = try #require(trim.end)
        #expect(abs(start - 0.66) < 0.00001)
        #expect(abs(end - 4.08) < 0.00001)
    }

    @Test func leavesSilentShortAndAlreadyTightClipsAlone() {
        for peaks in [[Float](repeating: 0, count: 200), [Float](repeating: 1, count: 200),
                      [Float](repeating: 1, count: 20), (0..<200).map { $0 % 20 < 4 ? Float(1) : 0 }] {
            let waveform = AudioWaveform(peaks: peaks, interval: 0.01)
            #expect(waveform.suggestedTrim(for: VideoEdit(duration: Double(peaks.count) * 0.01)) == nil)
        }
    }

    @Test func respectsExistingCutsAndTrimsOnlyTheLooseSide() throws {
        var edit = VideoEdit(duration: 10)
        edit.start = 1
        edit.end = 9
        edit.cuts = [VideoCut(start: 1.5, end: 3)]
        let peaks: [Float] = (0..<500).map { (75..<150).contains($0) || $0 >= 200 ? 1 : 0 }
        let waveform = AudioWaveform(peaks: peaks, interval: 0.02)
        let trim = try #require(waveform.suggestedTrim(for: edit))
        #expect(trim.start == 3.99)
        #expect(trim.end == nil)
        edit.start = 3.99
        #expect(waveform.suggestedTrim(for: edit) == nil)
        edit.start = 0
        edit.cuts = []
        let reversed = AudioWaveform(peaks: peaks.reversed(), interval: 0.02)
        let tail = try #require(reversed.suggestedTrim(for: edit))
        #expect(tail.start == nil)
        #expect(tail.end == 8.58)
    }
}
