import AppKit
import AVKit
import SwiftUI
import Combine
import UniformTypeIdentifiers
import VideoEditorCore

@MainActor
final class VideoEditor: NSWindowController, NSWindowDelegate {
    let model: VideoEditorModel
    private let onClose: () -> Void
    private var loadTask: Task<Void, Never>?

    init(url: URL, sizeLimiter: VideoSizeLimiter?, onClose: @escaping () -> Void) {
        model = VideoEditorModel(url: url)
        self.onClose = onClose
        // The extension only hints at initial window size. The asset's tracks decide the editor mode.
        let audioFile = UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: audioFile ? 420 : 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Video Editor — \(url.lastPathComponent)"
        window.minSize = NSSize(width: 760, height: audioFile ? 280 : 420)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.contentView = NSHostingView(rootView: VideoEditorView(model: model, sizeLimiter: sizeLimiter, onFinish: { [weak self] in
            self?.close()
        }))
        window.delegate = self
        window.center()
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        loadTask = Task { await model.load() }
    }

    func addMedia(_ urls: [URL]) {
        Task { [weak self] in
            guard let self else { return }
            await loadTask?.value
            for url in urls { await model.addTrack(url: url) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func prepareForTermination() { model.close() }
    func windowWillClose(_ notification: Notification) { model.close(); onClose() }
}

@MainActor
final class VideoEditorModel: ObservableObject {
    let id = UUID()
    let url: URL
    weak var parent: VideoEditorModel?
    @Published var additionalTracks: [VideoEditorModel] = []
    @Published var activeTrackID: UUID?
    @Published var showWaveform = true
    private var trackSubscriptions: [AnyCancellable] = []
    @Published var timelineZoom = 1.0
    @Published var timelineStart = 0.0
    private var timelinePrepared = false
    @Published private(set) var isAudioOnly = false
    var audioOnlySession: Bool { tracks.allSatisfy(\.isAudioOnly) }
    var audioOnlyOutput: Bool { outputTracks.allSatisfy(\.isAudioOnly) }
    private var outputExtension: String { audioOnlyOutput ? "mp3" : "mp4" }
    private var outputTracks: [VideoEditorModel] {
        tracks.filter { (!$0.isAudioOnly || $0.edit.effectiveAudioVolume > 0) && !$0.edit.retainedRanges.isEmpty }
    }
    private var videoFrameSize = CGSize.zero
    @Published private(set) var cropFrameSize = CGSize.zero
    @Published private(set) var crop: VideoCrop?
    @Published private(set) var cropEditing = false
    private var editSequence = 0
    private var cropUndoHistory: [(sequence: Int, crop: VideoCrop?)] = []
    var session: VideoEditorModel { parent ?? self }
    var tracks: [VideoEditorModel] { [self] + additionalTracks }
    var activeTrack: VideoEditorModel { tracks.first { $0.id == activeTrackID } ?? self }
    var timelineDuration: Double { session.tracks.map { $0.edit.duration }.max() ?? edit.duration }
    var mediaTracks: [VideoTrack] { tracks.map { VideoTrack(url: $0.url, edit: $0.edit) } }
    var overlaps: [Range<Double>] {
        let all = session.tracks
        return VideoTrack.overlaps(for: all.firstIndex { $0 === self } ?? 0, in: session.mediaTracks)
    }

    func activate() { session.activeTrackID = id }

    func addTrack(url: URL, empty: Bool = false) async {
        guard !closed, !saving, !loading else { return }
        pause()
        let track = VideoEditorModel(url: url)
        await track.load()
        guard !closed, !saving else { track.close(); return }
        guard !track.loading, track.error == nil else { error = track.error; track.close(); return }
        if empty { track.edit.cuts = [VideoCut(start: 0, end: track.edit.duration)] }
        let addingFirstVideo = audioOnlySession && !track.isAudioOnly
        track.parent = self
        additionalTracks.append(track)
        trackSubscriptions.append(track.objectWillChange.sink { [weak self] in self?.objectWillChange.send() })
        activeTrackID = track.id
        changed()
        if addingFirstVideo { seek(position) }
    }

    func addEmptyTrack() {
        let source = activeTrack.url
        Task { await addTrack(url: source, empty: true) }
    }

    func restoreSegment(from start: Double, to end: Double) {
        edit.restoreSegment(from: start, to: end)
        selectSegment(at: (start + end) / 2)
    }

    private func prepareTimeline(at time: Double, play: Bool) {
        playbackTask?.cancel()
        let tracks = mediaTracks
        playbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let media = try await VideoEditorMedia.timeline(tracks: tracks)
                try Task.checkCancellation()
                guard !closed else { return }
                let item = AVPlayerItem(asset: media.composition)
                item.videoComposition = media.videoComposition
                item.audioMix = media.audioMix
                installPlayerItem(item, edit: nil)
                timelinePrepared = true
                playing = play
                player.volume = 1
                pendingSeek = time
                chaseSeek()
            } catch {
                guard !Task.isCancelled, !closed else { return }
                pause()
                self.error = "Could not prepare timeline: \(error.localizedDescription)"
            }
        }
    }
    let player = AVPlayer()
    @Published var edit = VideoEdit(duration: 0) {
        didSet {
            if edit.start != oldValue.start || edit.end != oldValue.end || edit.cuts != oldValue.cuts {
                cancelAutoTrim()
            }
        }
    }
    @Published private(set) var autoTrim: AudioTrim?
    @Published private(set) var nothingToTrim = false
    var showingTrimDetails: Bool { autoTrim != nil || nothingToTrim }
    var waveformVisible: Bool { showWaveform || showingTrimDetails }
    @Published var position = 0.0
    @Published var playing = false
    @Published var selected: UUID?
    @Published var selectedCut: UUID?
    @Published var selectedSegment: Range<Double>?
    private struct EditSnapshot {
        let edit: VideoEdit
        let point: UUID?
        let cut: UUID?
        let segment: Range<Double>?
        let position: Double
    }
    @Published private var undoHistory: [(sequence: Int, snapshot: EditSnapshot)] = []
    @Published private var pendingEdit: EditSnapshot?
    @Published var zoomResetToken = 0
    @Published var viewportZoomed = false
    @Published var trimDetailSpans = (start: 1.0, end: 1.0)
    @Published var sizeText = "Loading…"
    @Published var error: String?
    @Published var loading = true
    enum SavePhase: Equatable {
        case idle, choosingDestination, preparing, encoding(Int), finalizing

        func advancing(to fraction: Double) -> Self {
            guard fraction.isFinite, fraction >= 0 else { return self }
            let next: Self = fraction >= 1 ? .finalizing : .encoding(Int(fraction * 100))
            switch self {
            case .preparing: return next
            case .encoding(let previous):
                if case .encoding(let percent) = next, percent <= previous { return self }
                return next
            default: return self
            }
        }
    }

    @Published private(set) var savePhase: SavePhase = .idle
    var saving: Bool { savePhase != .idle }
    var exporting: Bool { saving && savePhase != .choosingDestination }
    @Published var renderedURL: URL?
    @Published var thumbnails: [NSImage] = []
    @Published var showSpeedCurve = false
    @Published var waveform: AudioWaveform?
    @Published var waveformStatus = "Loading audio…"
    private var waveformTask: Task<Void, Never>?
    private var waveformDecodeTask: Task<AudioWaveform?, Error>?
    private var playbackTask: Task<Void, Never>?
    private var sourceItem: AVPlayerItem?
    private var playbackEdit: VideoEdit?
    private var preparedEdit: VideoEdit?
    private var preparedComposition: AVMutableComposition?
    private var itemGeneration = 0
    private var exportTask: Task<Void, Error>?
    private var observer: Any?
    private var endObserver: NSObjectProtocol?
    private var seeking = false
    private var pendingSeek: Double?
    private var closed = false
    private(set) var outputDuration = 0.0

    init(url: URL) { self.url = url }

    func load() async {
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let size = try await VideoEditorMedia.frameSize(of: asset)
            if size == .zero, try await asset.loadTracks(withMediaType: .audio).isEmpty {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard !closed else { return }
            isAudioOnly = size == .zero
            videoFrameSize = size
            edit = VideoEdit(duration: duration, audioMuted: !isAudioOnly)
            let item = AVPlayerItem(asset: asset)
            sourceItem = item
            installPlayerItem(item, edit: nil)
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
                Task { @MainActor in self?.tick(time.seconds) }
            }
            loading = false
            changed()
            let decode = Task.detached(priority: .utility) { try await AudioWaveform.load(url: self.url) }
            waveformDecodeTask = decode
            waveformTask = Task { [weak self] in
                do {
                    let waveform = try await decode.value
                    guard let self, !self.closed else { return }
                    self.waveform = waveform
                    self.waveformStatus = waveform == nil ? "No audio" : "Audio"
                } catch {
                    guard let self, !self.closed else { return }
                    self.waveformStatus = "Audio waveform unavailable"
                }
            }
            guard !isAudioOnly else { return }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 180, height: 100)
            for index in 0..<12 {
                guard !closed else { return }
                if let result = try? await generator.image(at: CMTime(seconds: duration * Double(index) / 12, preferredTimescale: 600)) {
                    thumbnails.append(NSImage(cgImage: result.image, size: .zero))
                }
            }
        } catch { self.error = error.localizedDescription; loading = false }
    }

    private func installPlayerItem(_ item: AVPlayerItem, edit: VideoEdit?) {
        itemGeneration += 1
        let version = itemGeneration
        seeking = false
        pendingSeek = nil
        playbackEdit = edit
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        item.audioTimePitchAlgorithm = .varispeed
        player.replaceCurrentItem(with: item)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.playing, !self.closed, self.itemGeneration == version else { return }
                self.finishPlayback()
            }
        }
    }

    private func finishPlayback() {
        if !additionalTracks.isEmpty {
            pause()
            position = outputDuration
            additionalTracks.forEach { $0.position = outputDuration }
            return
        }
        let end = playbackEdit?.retainedRanges.last?.upperBound ?? edit.end
        pause()
        position = end
    }

    private func tick(_ time: Double) {
        if !additionalTracks.isEmpty, playing, !seeking {
            position = time
            additionalTracks.forEach { $0.position = time }
            return
        }
        guard playing, !seeking, pendingSeek == nil, let playbackEdit else { return }
        position = playbackEdit.sourceTime(atPlaybackTime: time)
        // The composition plays through joins itself. No seek, item replacement,
        // or rate restart is performed when the source playhead crosses a cut.
        let rate = Float(edit.speed(at: position))
        if player.rate != rate { player.rate = rate }
    }

    func togglePlayback() {
        if playing { pause() }
        else { startPlayback(at: position) }
    }

    func playFromStart() {
        if !additionalTracks.isEmpty { startPlayback(at: 0); return }
        guard let first = edit.retainedRanges.first else { return }
        startPlayback(at: first.lowerBound)
    }

    private func startPlayback(at sourceTime: Double) {
        if !additionalTracks.isEmpty {
            guard canExport else { return }
            pause()
            position = sourceTime >= outputDuration ? 0 : sourceTime
            playing = true
            prepareTimeline(at: position, play: true)
            return
        }
        guard !loading, !saving, let first = edit.retainedRanges.first else { return }
        pause()
        playing = true
        let target = edit.nextPlayableTime(at: sourceTime) ?? first.lowerBound
        var snapshot = edit
        snapshot.points = [] // Speed is applied live; only trim/cuts belong in the composition.
        playbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                let composition: AVMutableComposition
                if preparedEdit == snapshot, let cached = preparedComposition {
                    composition = cached
                } else {
                    composition = try await VideoEditorMedia.composition(url: url, edit: snapshot)
                }
                try Task.checkCancellation()
                guard playing, !closed else { return }
                preparedEdit = snapshot
                preparedComposition = composition
                installPlayerItem(AVPlayerItem(asset: composition), edit: snapshot)
                seek(target)
            } catch {
                guard !Task.isCancelled, !closed else { return }
                pause()
                self.error = "Could not prepare playback: \(error.localizedDescription)"
            }
        }
    }

    private func resumePlayback() {
        if playing, !closed, !additionalTracks.isEmpty { player.playImmediately(atRate: 1); return }
        guard playing, !closed, playbackEdit != nil else { return }
        player.playImmediately(atRate: Float(edit.speed(at: position)))
    }

    func pause() {
        playing = false
        player.pause()
        playbackTask?.cancel()
        playbackTask = nil
    }

    /// Chase the newest drag position, never queue stale seeks behind the mouse.
    func seek(_ time: Double) {
        if let parent { activate(); parent.seek(time); return }
        if !additionalTracks.isEmpty {
            position = min(timelineDuration, max(0, time))
            additionalTracks.forEach { $0.position = position }
            guard !outputTracks.isEmpty else { return }
            if !timelinePrepared { prepareTimeline(at: position, play: playing) }
            else { pendingSeek = position; chaseSeek() }
            return
        }
        // Scrubbing must still show source frames inside removed ranges.
        if !playing, playbackEdit != nil, let sourceItem {
            installPlayerItem(sourceItem, edit: nil)
        }
        position = min(edit.end, max(edit.start, time))
        pendingSeek = position
        chaseSeek()
    }

    private func chaseSeek() {
        guard !seeking, let target = pendingSeek else { return }
        seeking = true
        pendingSeek = nil
        let version = itemGeneration
        let itemTime = playbackEdit?.playbackTime(atSourceTime: target) ?? target
        let targetTime = CMTime(value: Int64(ceil(itemTime * 60000)), timescale: 60000)
        player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.closed, self.itemGeneration == version else { return }
                self.seeking = false
                if self.pendingSeek != nil { self.chaseSeek() }
                else { self.resumePlayback() }
            }
        }
    }

    func updateDuration() {
        if let parent { parent.updateDuration(); return }
        invalidateExport()
        sizeText = "Updating estimate…"
        if additionalTracks.isEmpty {
            outputDuration = edit.outputDuration
        } else {
            outputDuration = outputTracks.flatMap { VideoTrack(url: $0.url, edit: $0.edit).placedRanges }
                .map(\.upperBound).max() ?? 0
        }
        objectWillChange.send()
    }

    private func invalidateExport() {
        exportTask?.cancel()
        exportTask = nil
        if let renderedURL { try? FileManager.default.removeItem(at: renderedURL) }
        renderedURL = nil
    }

    func changed(pausePlayback: Bool = true) {
        if let parent { parent.changed(); return }
        timelinePrepared = false
        // A reset or toolbar edit may arrive while a preview is being prepared.
        // Cancel it so an obsolete composition cannot start after the edit.
        if pausePlayback { pause() }
        player.volume = additionalTracks.isEmpty ? edit.effectiveAudioVolume : 1
        cropFrameSize = tracks.first {
            $0.videoFrameSize != .zero && !$0.edit.retainedRanges.isEmpty
        }?.videoFrameSize ?? videoFrameSize
        updateDuration()
        if additionalTracks.isEmpty, position < edit.start || position > edit.end { seek(min(edit.end, max(edit.start, position))) }
        error = nil
        updateSizeEstimate()
        if (cropEditing || crop != nil), !additionalTracks.isEmpty, canExport { seek(position) }
    }

    private func updateSizeEstimate() {
        guard tracks.contains(where: { !$0.edit.retainedRanges.isEmpty }) else {
            sizeText = "No segments remaining"
            return
        }
        guard !outputTracks.isEmpty else {
            sizeText = "Unmute a track to export"
            return
        }
        if audioOnlyOutput {
            let bytes = outputDuration * Double(VideoEditorMedia.mp3Bitrate) * 1000 / 8
            sizeText = "MP3 ≈ " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            return
        }
        // A size estimate must not encode the entire video or gate export actions.
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let bytes = attributes[.size] as? NSNumber, edit.duration > 0 {
            let estimate = Double(bytes.int64Value) * outputDuration / edit.duration
            let cropped = crop?.pixelRect(in: cropFrameSize).size ?? cropFrameSize
            let frameArea = cropFrameSize.width * cropFrameSize.height
            let fraction = frameArea > 0 ? cropped.width * cropped.height / frameArea : 1
            sizeText = "≈ " + ByteCountFormatter.string(fromByteCount: Int64(estimate * fraction), countStyle: .file)
        } else {
            sizeText = "Size available after export"
        }
    }

    var canExport: Bool { !closed && !loading && !saving && !outputTracks.isEmpty }
    private var hasPendingAutoTrim: Bool { tracks.contains { $0.autoTrim != nil } }
    var canSave: Bool { canExport && !hasPendingAutoTrim }
    var canCrop: Bool { !closed && !loading && !saving && cropFrameSize.width >= 2 && cropFrameSize.height >= 2 }

    func toggleCropEditing() {
        guard cropEditing || canCrop else { return }
        cropEditing.toggle()
        if cropEditing, !additionalTracks.isEmpty, !timelinePrepared, canExport { seek(position) }
    }

    func setCrop(_ newCrop: VideoCrop?) {
        guard canCrop, crop != newCrop else { return }
        editSequence += 1
        cropUndoHistory.append((editSequence, crop))
        applyCrop(newCrop)
    }

    private func applyCrop(_ newCrop: VideoCrop?) {
        crop = newCrop
        invalidateExport()
        updateSizeEstimate()
    }

    var canUndoEditorEdit: Bool {
        activeTrack.canUndo || (!closed && !loading && !saving && !cropUndoHistory.isEmpty)
    }

    func undoEditorEdit() {
        guard canUndoEditorEdit else { return }
        let trackSequence = activeTrack.canUndo ? activeTrack.undoHistory.last?.sequence ?? 0 : 0
        if let entry = cropUndoHistory.last, entry.sequence > trackSequence {
            cropUndoHistory.removeLast()
            applyCrop(entry.crop)
        } else {
            activeTrack.undoEdit()
        }
    }

    private func reportProgress(_ fraction: Double) {
        guard !closed, !Task.isCancelled else { return }
        let next = savePhase.advancing(to: fraction)
        if next != savePhase { savePhase = next }
    }

    private func prepareExport() async throws -> URL {
        if let renderedURL {
            savePhase = .finalizing
            return renderedURL
        }
        guard !closed, !loading, !outputTracks.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("video-editor-\(UUID().uuidString).\(outputExtension)")
        do {
            let task = Task {
                if additionalTracks.isEmpty {
                    try await VideoEditorMedia.export(url: url, edit: edit, crop: crop, to: target, progress: reportProgress)
                } else {
                    try await VideoEditorMedia.export(tracks: mediaTracks, crop: crop, to: target, progress: reportProgress)
                }
            }
            exportTask = task
            try await task.value
            guard !closed else { throw CancellationError() }
            savePhase = .finalizing
            let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
            let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            sizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            renderedURL = target
            exportTask = nil
            return target
        } catch {
            exportTask = nil
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    private func snapshot() -> EditSnapshot {
        EditSnapshot(edit: edit, point: selected, cut: selectedCut, segment: selectedSegment, position: position)
    }

    // One snapshot per gesture, regardless of the number of mouse-drag updates.
    func beginEdit() {
        guard !closed, !loading, !session.saving, pendingEdit == nil else { return }
        pendingEdit = snapshot()
    }

    func endEdit(pausePlayback: Bool = true) {
        guard let before = pendingEdit else { return }
        pendingEdit = nil
        guard before.edit != edit else { return }
        session.editSequence += 1
        undoHistory.append((session.editSequence, before))
        if let selectedSegment, !edit.retainedRanges.contains(selectedSegment) { self.selectedSegment = nil }
        changed(pausePlayback: pausePlayback)
    }

    var canUndo: Bool { !closed && !loading && !session.saving && pendingEdit == nil && !undoHistory.isEmpty }
    var canDeleteSegment: Bool {
        !closed && !loading && !session.saving && pendingEdit == nil
            && selectedSegment.map { edit.retainedRanges.contains($0) } == true
    }

    func selectSegment(at time: Double) {
        selectedSegment = edit.retainedRanges.first { $0.contains(time) }
        selected = nil
        selectedCut = nil
    }

    func setOutputVolume(_ volume: Double, continuous: Bool = false) {
        guard !closed, !loading, !session.saving, volume.isFinite else { return }
        if !continuous { beginEdit() }
        edit.audioVolume = Float(min(1, max(0, volume)))
        edit.audioMuted = false
        player.volume = edit.effectiveAudioVolume
        if !continuous { endEdit(pausePlayback: false) }
    }

    func toggleOutputMute() {
        guard !closed, !loading, !session.saving else { return }
        beginEdit()
        if edit.audioMuted || edit.audioVolume == 0 {
            edit.audioMuted = false
            if edit.audioVolume == 0 { edit.audioVolume = 1 }
        } else {
            edit.audioMuted = true
        }
        player.volume = edit.effectiveAudioVolume
        endEdit(pausePlayback: false)
    }

    func deleteSelectedSegment() {
        guard canDeleteSegment, let range = selectedSegment else { return }
        beginEdit()
        edit.cuts.append(VideoCut(start: range.lowerBound, end: range.upperBound))
        selectedSegment = nil
        selectedCut = nil
        selected = nil
        endEdit()
    }

    private func gapCuts(containing id: UUID) -> [VideoCut] {
        guard let cut = edit.cuts.first(where: { $0.id == id }) else { return [] }
        var lower = cut.start
        var upper = cut.end
        var group = [cut]
        while true {
            let connected = edit.cuts.filter { $0.start <= upper && $0.end >= lower }
            let nextLower = connected.map(\.start).min() ?? lower
            let nextUpper = connected.map(\.end).max() ?? upper
            group = connected
            if lower == nextLower, upper == nextUpper { return group }
            lower = nextLower
            upper = nextUpper
        }
    }

    /// Merge the exclusions behind a visible boundary before resizing it.
    /// Old split seams inside a deleted segment must never become editable islands.
    func prepareCutHandle(_ id: UUID, left: Bool) {
        let group = gapCuts(containing: id)
        guard let original = group.first(where: { $0.id == id }),
              let lower = group.map(\.start).min(), let upper = group.map(\.end).max() else { return }
        if group.count > 1 {
            let ids = Set(group.map(\.id))
            var merged = VideoCut(id: id, start: lower, end: upper)
            merged.split = min(upper, max(lower, original.split))
            edit.cuts.removeAll { ids.contains($0.id) }
            edit.cuts.append(merged)
        }
        focusCutSegment(id, left: left)
    }

    func focusCutSegment(_ id: UUID, left: Bool) {
        guard let cut = edit.cuts.first(where: { $0.id == id }) else { return }
        selectedSegment = edit.retainedRanges.first { left ? $0.upperBound == cut.start : $0.lowerBound == cut.end }
        selected = nil
        selectedCut = nil
    }

    func gapRange(containing id: UUID) -> Range<Double>? {
        let cuts = gapCuts(containing: id)
        guard let lower = cuts.map(\.start).min(), let upper = cuts.map(\.end).max() else { return nil }
        return lower..<upper
    }

    func joinGap(_ id: UUID) {
        guard !closed, !loading, !session.saving, pendingEdit == nil,
              let range = gapRange(containing: id) else { return }
        let ids = Set(gapCuts(containing: id).map(\.id))
        beginEdit()
        edit.cuts.removeAll { ids.contains($0.id) }
        selectSegment(at: (range.lowerBound + range.upperBound) / 2)
        endEdit()
    }

    func undoEdit() {
        guard canUndo, let before = undoHistory.popLast()?.snapshot else { return }
        edit = before.edit
        selected = before.point
        selectedCut = before.cut
        selectedSegment = before.segment
        position = before.position
        changed()
        seek(position)
    }

    var canResetZoom: Bool { viewportZoomed || tracks.contains { $0.trimDetailSpans != (1, 1) } }

    func resetZoom() {
        timelineZoom = 1
        timelineStart = 0
        for track in tracks {
            track.viewportZoomed = false
            track.trimDetailSpans = (1, 1)
            track.zoomResetToken += 1
        }
    }

    func proposeAutoTrim() {
        guard !closed, !loading, !session.saving, pendingEdit == nil, let waveform else { return }
        activate()
        autoTrim = waveform.suggestedTrim(for: edit)
        nothingToTrim = autoTrim == nil
    }

    func cancelAutoTrim() {
        if trimDetailSpans != (1, 1) { trimDetailSpans = (1, 1) }
        if autoTrim != nil { autoTrim = nil }
        if nothingToTrim { nothingToTrim = false }
    }

    func adjustAutoTrim(start: Bool, to time: Double) {
        guard var trim = autoTrim, !session.saving else { return }
        let ranges = edit.retainedRanges
        guard let first = ranges.first, let last = ranges.last else { return }
        if start, trim.start != nil {
            trim.start = max(first.lowerBound, min(time, (trim.end ?? last.upperBound) - 0.05))
        } else if !start, trim.end != nil {
            trim.end = min(last.upperBound, max(time, (trim.start ?? first.lowerBound) + 0.05))
        }
        // Never allow both markers to enclose only an existing gap.
        let kept = (trim.start ?? first.lowerBound)..<(trim.end ?? last.upperBound)
        guard ranges.contains(where: { $0.overlaps(kept) }) else { return }
        autoTrim = trim
    }

    func confirmAutoTrim() {
        guard !closed, !loading, !session.saving, pendingEdit == nil, let trim = autoTrim else { return }
        activate()
        beginEdit()
        cancelAutoTrim()
        if let start = trim.start { edit.start = start }
        if let end = trim.end { edit.end = end }
        endEdit()
    }

    func resetEdits() {
        guard !closed, !loading, !session.saving else { return }
        cancelAutoTrim()
        beginEdit()
        edit = VideoEdit(duration: edit.duration, audioMuted: !isAudioOnly)
        selected = nil
        selectedCut = nil
        selectedSegment = nil
        endEdit()
    }

    func addCut() {
        guard !loading, !saving, edit.end > edit.start else { return }
        pause()
        let split = min(edit.end, max(edit.start, position))
        guard edit.retainedRanges.contains(where: { split > $0.lowerBound && split < $0.upperBound }) else { return }
        if let existing = edit.cuts.first(where: { abs($0.split - split) < 0.001 }) {
            selectedCut = existing.id
            selected = nil
            return
        }
        beginEdit()
        let cut = VideoCut(start: split, end: split)
        edit.cuts.append(cut)
        selectSegment(at: split)
        endEdit()
    }

    func removePoint() {
        guard !loading, !saving else { return }
        beginEdit()
        edit.points.removeAll { $0.id == selected }
        selected = nil
        endEdit()
    }

    /// Keep quick exports beside the original; closing the editor deletes its render cache.
    func exportVideo() async throws -> URL {
        guard !closed, !saving else { throw CocoaError(.fileReadNoSuchFile) }
        savePhase = .preparing
        defer { savePhase = .idle }
        return try await writeQuickExport()
    }

    private func writeQuickExport() async throws -> URL {
        let renderedURL = try await prepareExport()
        let destination = try await Self.copyExport(renderedURL, beside: url)
        // Closing during the copy must not trigger a late clipboard or app handoff.
        guard !closed else { throw CancellationError() }
        return destination
    }

    // Keep the finalizing spinner responsive even on slow destination volumes.
    private nonisolated static func copyExport(_ renderedURL: URL, beside url: URL) async throws -> URL {
        let directory = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent + "-edited"
        var suffix = 1
        while true {
            let filename = suffix == 1 ? name : "\(name)-\(suffix)"
            let destination = directory.appendingPathComponent(filename).appendingPathExtension(renderedURL.pathExtension)
            do {
                try FileManager.default.copyItem(at: renderedURL, to: destination)
                return destination
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                suffix += 1
            }
        }
    }

    func revealExport() async -> Bool {
        pause()
        do {
            let destination = try await exportVideo()
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            return true
        } catch {
            self.error = "Could not export the edit: \(error.localizedDescription)"
            return false
        }
    }

    func exportToSizeLimiter(open: (URL) async throws -> Void) async -> Bool {
        guard canSave, !audioOnlyOutput else { return false }
        pause()
        savePhase = .preparing
        defer { savePhase = .idle }
        let destination: URL
        do {
            destination = try await writeQuickExport()
        } catch {
            self.error = "Could not export the edit: \(error.localizedDescription)"
            return false
        }

        do {
            try await open(destination)
            return !closed
        } catch {
            self.error = "Saved \(destination.lastPathComponent) beside the original, but could not open Video Size Limiter: \(error.localizedDescription)"
            return false
        }
    }

    func copyExport(to pasteboard: NSPasteboard = .general) async -> Bool {
        pause()
        do {
            let destination = try await exportVideo()
            pasteboard.clearContents()
            guard pasteboard.writeObjects([destination as NSURL]) else {
                try? FileManager.default.removeItem(at: destination)
                self.error = "Could not copy the exported file to the clipboard."
                return false
            }
            return true
        } catch {
            self.error = "Could not export the edit: \(error.localizedDescription)"
            return false
        }
    }

    private nonisolated static func saveRender(_ renderedURL: URL, to destination: URL) async throws {
        // Atomic replacement after NSSavePanel confirms any overwrite.
        let data = try Data(contentsOf: renderedURL, options: .mappedIfSafe)
        try data.write(to: destination, options: .atomic)
    }

    func save() {
        guard canSave else { return }
        pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [audioOnlyOutput ? .mp3 : .mpeg4Movie]
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + "-edited.\(outputExtension)"
        panel.canCreateDirectories = true
        savePhase = .choosingDestination
        panel.begin { [weak self] response in
            guard let self else { return }
            guard response == .OK, let destination = panel.url else { self.savePhase = .idle; return }
            guard !self.tracks.contains(where: { destination.standardizedFileURL == $0.url.standardizedFileURL }) else {
                self.error = "Choose a different name to keep your original recordings."
                self.savePhase = .idle
                return
            }
            self.savePhase = .preparing
            Task { @MainActor in
                defer { self.savePhase = .idle }
                do {
                    let renderedURL = try await self.prepareExport()
                    try await Self.saveRender(renderedURL, to: destination)
                } catch { self.error = "Could not save the edit: \(error.localizedDescription)" }
            }
        }
    }

    func close() {
        closed = true
        additionalTracks.forEach { $0.close() }
        trackSubscriptions.removeAll()
        waveformDecodeTask?.cancel()
        waveformTask?.cancel()
        pause()
        exportTask?.cancel()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        itemGeneration += 1
        player.replaceCurrentItem(with: nil)
        sourceItem = nil
        preparedComposition = nil
        if let renderedURL { try? FileManager.default.removeItem(at: renderedURL) }
    }
}

private struct EditorTimeline: NSViewRepresentable, Animatable {
    @ObservedObject var model: VideoEditorModel
    nonisolated var curveExpansion: Double
    nonisolated var animatableData: Double {
        get { curveExpansion }
        set { curveExpansion = newValue }
    }
    func makeNSView(context: Context) -> VideoTimelineView { VideoTimelineView(model: model) }
    func updateNSView(_ view: VideoTimelineView, context: Context) {
        view.setCurveExpansion(curveExpansion)
        view.refreshViewport()
    }
}

private struct EditorClickCursor: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    hovering = true
                    (enabled ? NSCursor.pointingHand : NSCursor.arrow).set()
                case .ended:
                    hovering = false
                    NSCursor.arrow.set()
                }
            }
            .onChange(of: enabled) { _, enabled in
                if hovering { (enabled ? NSCursor.pointingHand : NSCursor.arrow).set() }
            }
            .onDisappear { if hovering { NSCursor.arrow.set() } }
    }
}

struct VideoEditorView: View {
    @ObservedObject var model: VideoEditorModel
    var sizeLimiter: VideoSizeLimiter?
    let onFinish: () -> Void
    var body: some View {
        Group {
            if model.loading {
                ProgressView("Loading recording…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.audioOnlySession {
                editingControls
            } else {
                VSplitView {
                    VideoCropPreview(model: model)
                        .frame(minHeight: 100, idealHeight: 280, maxHeight: .infinity)
                    editingControls
                }
            }
        }
        .onExitCommand { if model.cropEditing && !model.saving { model.toggleCropEditing() } }
        .disabled(model.saving)
        .allowsHitTesting(!model.saving)
        .accessibilityHidden(model.exporting)
        .overlay {
            if model.exporting {
                ZStack {
                    Color.black.opacity(0.55).ignoresSafeArea()
                    ExportIndicator(phase: model.savePhase)
                }
            }
        }
    }

    private func trackList(rowHeight: CGFloat) -> some View {
        TrackListScrollView {
            VStack(spacing: 4) {
                ForEach(Array(model.tracks.enumerated()), id: \.element.id) { index, track in
                    TrackTimelineRow(track: track, session: model, index: index,
                                     active: model.activeTrack === track, rowHeight: rowHeight)
                }
            }
        }
    }

    private var editingControls: some View {
        Group {
            VStack(spacing: 4) {
                ZStack {
                    HStack(spacing: 6) {
                        Text("\(Self.time(model.position)) / \(Self.time(model.outputDuration))")
                            .monospacedDigit()
                        Spacer()
                        Text(model.sizeText).monospacedDigit()
                    }
                    HStack(spacing: 10) {
                        Button(action: model.playFromStart) {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel("Play from start")
                        .modifier(EditorClickCursor())
                        .disabled(!model.canExport)
                        Button(action: model.togglePlayback) {
                            Image(systemName: model.playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .offset(x: model.playing ? 0 : 2)
                                .frame(width: 38, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(model.playing ? "Pause" : "Play")
                        .keyboardShortcut(.space, modifiers: [])
                        .modifier(EditorClickCursor())
                        .disabled(!model.playing && !model.canExport)
                        Color.clear.frame(width: 26, height: 26)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                Group {
                    if model.audioOnlySession {
                        GeometryReader { space in
                            trackList(rowHeight: space.size.height / CGFloat(model.tracks.count))
                        }
                    } else {
                        trackList(rowHeight: 0)
                    }
                }
                .frame(minHeight: 90, maxHeight: .infinity)
                if let error = model.error {
                    HStack {
                        Text(error).foregroundStyle(.red).textSelection(.enabled)

                    }
                }
                HStack(spacing: 6) {
                    Button(action: model.addEmptyTrack) {
                        Label("Add Track", systemImage: "plus")
                    }
                    .disabled(model.loading || model.saving)
                    Button(action: model.activeTrack.addCut) {
                        Label("Add Cut", systemImage: "scissors")
                    }
                    .keyboardShortcut("c", modifiers: [])
                    .modifier(EditorClickCursor())
                    .disabled(model.loading || model.saving)
                    Button(action: model.undoEditorEdit) {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .keyboardShortcut("u", modifiers: [])
                    .accessibilityLabel("Undo edit")
                    .modifier(EditorClickCursor())
                    .disabled(!model.canUndoEditorEdit)
                    Button(action: model.activeTrack.deleteSelectedSegment) {
                        Image(systemName: "trash")
                    }
                    .keyboardShortcut("d", modifiers: [])
                    .accessibilityLabel("Delete selected segment")
                    .modifier(EditorClickCursor())
                    .disabled(!model.activeTrack.canDeleteSegment)
                    if let point = model.activeTrack.edit.points.first(where: { $0.id == model.activeTrack.selected }) {
                        Text(String(format: "%.3f×", point.speed)).monospacedDigit()
                        Button(action: model.activeTrack.removePoint) {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Remove speed point")
                        .disabled(model.saving)
                        .modifier(EditorClickCursor())
                    }
                    if !model.audioOnlySession {
                        Button(action: model.toggleCropEditing) {
                            Label(model.cropEditing ? "Cropping" : "Crop", systemImage: model.crop == nil ? "crop" : "crop.rotate")
                        }
                        .keyboardShortcut("r", modifiers: [])
                        .foregroundStyle(model.cropEditing ? Color.accentColor : Color.primary)
                        .modifier(EditorClickCursor())
                        .disabled(!model.canCrop && !model.cropEditing)
                    }
                    Spacer()
                    Button(action: model.resetZoom) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityLabel("Reset zoom")
                    .modifier(EditorClickCursor())
                    .disabled(!model.canResetZoom)
                    Button(action: model.activeTrack.resetEdits) {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .accessibilityLabel("Reset edits")
                    .modifier(EditorClickCursor())
                    .disabled(model.loading || model.saving)
                    Button("Save…", action: model.save)
                        .keyboardShortcut("s", modifiers: .command)
                        .modifier(EditorClickCursor())
                        .disabled(!model.canSave)
                    Button {
                        Task { if await model.revealExport() { onFinish() } }
                    } label: {
                        Image(systemName: "folder").frame(width: 15, height: 15)
                    }
                    .accessibilityLabel("Show export in Finder and close")
                    .modifier(EditorClickCursor())
                    .disabled(!model.canSave)
                    if let sizeLimiter, !model.audioOnlyOutput {
                        Button {
                            Task { if await model.exportToSizeLimiter(open: sizeLimiter.open) { onFinish() } }
                        } label: {
                            Image(nsImage: sizeLimiter.icon)
                                .renderingMode(.original)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 15, height: 15)
                        }
                        .accessibilityLabel("Export to Video Size Limiter and close")
                        .modifier(EditorClickCursor())
                        .disabled(!model.canSave)
                    }
                    Button {
                        Task { if await model.copyExport() { onFinish() } }
                    } label: {
                        Image(systemName: "doc.on.clipboard").frame(width: 15, height: 15)
                    }
                    .accessibilityLabel("Copy exported file and close")
                    .buttonStyle(.borderedProminent)
                    .modifier(EditorClickCursor())
                    .disabled(!model.canSave)
                }
            }.padding(6).background(.background)
                .controlSize(.small)
                .font(.system(size: 11))
                .frame(minHeight: 160, idealHeight: 320, maxHeight: .infinity)
        }
    }

    static func time(_ seconds: Double) -> String {
        let value = max(0, seconds.isFinite ? seconds : 0)
        return String(format: "%02d:%05.2f", Int(value) / 60, value.truncatingRemainder(dividingBy: 60))
    }
}

/// Overlay scrollers leave more room for tracks and fade when scrolling stops.
struct TrackListScrollView<Content: View>: NSViewRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        let document = NSHostingView(rootView: content)
        document.sizingOptions = [.intrinsicContentSize]
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? NSHostingView<Content>)?.rootView = content
    }
}

private struct TrackTimelineRow: View {
    @ObservedObject var track: VideoEditorModel
    @ObservedObject var session: VideoEditorModel
    let index: Int
    let active: Bool
    let rowHeight: CGFloat

    private var timelineHeight: CGFloat {
        let curve: CGFloat = track.showSpeedCurve ? 100 : 0
        if track.isAudioOnly {
            // Reserve room for the row header, padding and space between rows.
            return max((track.showingTrimDetails ? 184 : 108) + curve, rowHeight - 32)
        }
        let details = track.showingTrimDetails ? VideoTimelineView.videoDetailHeight : 0
        return (track.waveformVisible ? 84 : 60) + curve + details
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                if !track.isAudioOnly {
                    Button {
                        track.activate()
                        track.showWaveform.toggle()
                    } label: {
                        Label("Audio", systemImage: track.waveformVisible ? "chevron.down" : "chevron.right")
                    }
                    .disabled(track.showingTrimDetails)
                }
                Text("\(index + 1) · \(track.url.lastPathComponent)").lineLimit(1).truncationMode(.middle)
                Spacer()
                if let trim = track.autoTrim {
                    Text("\(VideoEditorView.time(trim.start ?? track.edit.start)) – \(VideoEditorView.time(trim.end ?? track.edit.end))")
                        .monospacedDigit()
                        .fixedSize()
                    Button(action: track.confirmAutoTrim) {
                        Label("Confirm", systemImage: "checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                } else if track.nothingToTrim {
                    Text("Nothing to trim").foregroundStyle(.secondary)
                }
                // Keep Cancel under the pointer when the confirmation button appears.
                Button {
                    if track.showingTrimDetails { track.cancelAutoTrim() }
                    else { track.proposeAutoTrim() }
                } label: {
                    Label(track.showingTrimDetails ? "Cancel" : "Auto Trim",
                          systemImage: track.showingTrimDetails ? "xmark" : "scissors")
                        .frame(width: 64)
                }
                .disabled(track.waveform == nil || track.edit.retainedRanges.isEmpty)
                Button {
                    track.activate()
                    track.showSpeedCurve.toggle()
                } label: {
                    Label("Speed", systemImage: "speedometer")
                }
            }
            .font(.system(size: 10))
            .controlSize(.mini)
            EditorTimeline(model: track, curveExpansion: track.showSpeedCurve ? 1 : 0)
                .frame(height: timelineHeight)
        }
        .padding(3)
        .background(active ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2)))
        .onTapGesture { track.activate() }
        .disabled(session.saving)
    }
}
