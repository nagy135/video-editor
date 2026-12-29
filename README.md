# Video Editor

A native macOS editor for video and audio files with multiple tracks, for trimming the start/end of a clip and creating smooth playback-speed curves from **1× to 10×**. Includes a player, immediate scrubbing, live edited duration, an audio waveform for finding speech, and an instant estimated output size. Original files are preserved.

Requires macOS 15+ and Xcode 16+ / Swift 6+. Uses AppKit, SwiftUI, and AVFoundation. Swift Package Manager builds [LAME](https://github.com/Phisto/swift-lame/tree/3.100.0) into the app for MP3 encoding. No separate encoder installation is needed.

## Install

```sh
git clone git@github.com:nagy135/video-editor.git
cd video-editor
./scripts/install.sh
```

This builds and installs `/Applications/Video Editor.app` with its own filmstrip-and-speed-curve icon. It does not launch the app. Close the editor before updating. Local builds are ad-hoc signed by default; set `SIGNING_IDENTITY` to use an existing certificate. Downloaded builds may need Developer ID signing and notarization for distribution; building locally is supported.

## Open a video or audio file

```sh
"/Applications/Video Editor.app/Contents/MacOS/VideoEditor" "/path/to/video.mp4"
"/Applications/Video Editor.app/Contents/MacOS/VideoEditor" "/path/to/song.mp3"
```

A bare path is the normal command-line interface. `--edit-video /path/to/video.mp4` also works. Multiple paths open multiple windows. Launching the app from Applications or running it without arguments opens a start window: drop a video or audio file anywhere in it, click **Open File…** (or the background) for the Finder picker, or click **Paste** / press ⌘V. Paste accepts media files copied in Finder, local file paths (including spaces and `~`), and `file://` URLs. The app also appears in Finder’s **Open With** menu for videos and audio files. Closing an editor leaves the app running. Returning to the app restores the open file picker or an editor window, and otherwise shows the start window. Use ⌘O to open another clip and ⌘W to close a window. Press Q to show “Press Q again to discard and quit”; press Q again to quit or Esc to cancel. A quick QQ quits directly without flashing the prompt. ⌘Q also quits.

Other apps can locate bundle identifier `com.nagy135.video-editor` with `NSWorkspace` and launch it using `NSWorkspace.OpenConfiguration.arguments = [video.path]`. Use `createsNewApplicationInstance = true` to pass new command-line arguments even when an editor is already open. [Mac Screen Recorder](https://github.com/nagy135/mac-screen-recorder) uses this interface for its ⌘⌥⇧T shortcut.

## Audio-only editing

Open an MP3, M4A, WAV, or another audio file supported by AVFoundation. The waveform fills the timeline and sound starts on. The video preview, filmstrip, crop controls, and waveform toggle are hidden.

Drag the waveform edges to trim or click inside to move the playhead. Press **C** to split, then drag the handles apart or select a piece and press **D** to delete it. Press **U** to undo and **Space** to play. Zoom, speed curves, volume, and multiple tracks work as in video edits.

Save, Finder export, and clipboard export always create **MP3 files at 192 kbps** for audio-only edits, regardless of the input format. Original files are preserved. If every audio track is muted, unmute one to export. Pasting a video adds a video track and brings back the preview and crop controls. Edits with video segments export as MP4.

## Editing

- Paste (⌘V) while an editor is active to add another video or audio file as a new track, including another copy of the same file. **Add Track** at the bottom creates an empty track using the selected row's source file. Drag across empty timeline space to create a segment there; drag backward or forward, and press U to undo. Each row has independent cuts, speed, audio volume, and undo history. Click a row or segment to target the editing toolbar.
- Zooming or panning the main timeline updates every track together, including rows with shorter clips. Drag the divider below the video to resize the preview and make room for tracks. Track-list scrollbars fade when idle; horizontal timeline scrollbars appear on hover when zoomed. In a multi-track edit, removed footage leaves gaps in the shared timeline; overlapping footage is marked red on both rows. Later rows appear above earlier rows during overlaps, and unmuted audio is mixed. Empty timeline regions render black. A single-track edit continues to close gaps during playback and export.

- Click **Auto Trim** beside **Speed** to find sustained audio at either end of a track. Lines connect the main waveform to the **Start** and **End** close-ups. Each shows one second centered on the boundary, independent of timeline zoom. Red stripes mark the audio to remove, and **Keep** marks the side that stays. Drag the red markers on the main timeline to fine-tune the times and the close-ups follow. When you’re ready, choose **Confirm** to apply both trims or **Cancel** to keep the current edit. Playback still includes the red areas until you confirm. Press **U** to undo both trims together.
- Drag either filmstrip handle to trim. Drag inside the filmstrip to scrub the preview.
- Drag directly on the preview to draw a crop for the entire edited video, including all tracks. You can also click **Crop** or press **R** to open the crop controls. Move the box by dragging inside it, resize it with the handles, or drag starting outside the box to replace it. On a trackpad, pinch to zoom and scroll with two fingers to pan. With a mouse, use the wheel to zoom, right-drag to pan, and left-drag to crop. Command-scroll zooms from any device. While zoomed, a minimap beside the video shows which part of the frame you are viewing. Click the zoom percentage to fit the full frame again. The aspect menu locks the shape, Shift holds the current aspect while resizing, and Option resizes from the center. Scrub or play to check the framing, then click **Done** to see the cropped output. **Reset** restores the full frame, and **U** undoes crop changes.
- Click **Add Cut** at the bottom left or press **C** to split the blue filmstrip at the playhead. A new split removes no footage and focuses only the segment to its right. Drag its left handle left to shorten the preceding piece, or its right handle right to shorten the following piece. Only visible segment boundaries have handles; restoring a boundary into a gap cannot reveal old split seams inside that gap. The gap shows footage that playback and export skip; drag handles back toward the split to restore it. Gaps cannot be moved. Hover or click a gap to reveal one join button: it restores the removed footage and joins the surrounding segments. This action is undoable with U. Only the focused segment has a green outline and green boundary handles; click another segment to move focus, then press **D** or **X** (or click the trash button) to delete that segment. Click the undo icon or press **U** to undo the latest edit. Within a track, splits, deletions, handle drags, speed changes, and resets share one chronological undo history; a drag counts as one step.
- Click the graph to add speed points, then drag them to shape a smooth curve. The first and last points hold their speed out to the clip edges. Add 1× points around a faster section to return to normal playback. Select a point and use the trash icon to remove it.
- Control-scroll or pinch over the main timeline to zoom the shared timeline around the pointer. The selected speed is shown to three decimal places.
- When zoomed in, slide two fingers left or right over any timeline row to pan all tracks together. Scroll vertically to move through the track list. Shift-scroll also pans, and Control-scroll zooms even over the speed graph. The reset-zoom icon restores the timeline, speed curve and Auto Trim close-ups without changing edits. The reset-edits icon clears trimming, speed points, and cuts.
- Click the centered play/pause icon or press Space to preview continuously across splits and trimmed gaps. The smaller button to its left starts playback from the first remaining frame. Playback stops at the end of the whole edit. Preview uses a continuous composition with gaps already removed, so crossing a cut does not issue a seek. The time readout shows source position / edited duration. The right readout shows an approximate file size immediately, then the exact size after export.
- If Video Size Limiter is installed in an Applications folder when Video Editor starts, its app icon appears next to the other export buttons for video edits. Click it to save an `-edited.mp4` beside the original, open that copy in Video Size Limiter, and close the editor window. Choose the size and format there before compressing.
- Use the bottom-right **folder** button to export beside the original, reveal the file in Finder, and close the editor. The **clipboard** button copies the exported file for pasting into other apps and closes the editor. Both create a lasting `-edited.mp4` or `-edited.mp3` file beside the original, adding a number if that name is taken.
- Each row’s **1×–10× speed curve** starts folded; use its **Speed** button to show or hide it. Use the **Audio** chevron beside the track name to fold or unfold that row’s teal audio waveform. The waveform appears above its filmstrip and shows louder sections and pauses. Click or drag it to scrub; it stays aligned with the video when zooming or panning. Removed sections are dimmed. Clips without audio show “No audio”.
- Video tracks start muted, with only a small speaker icon to the left of the audio track. Click to unmute, then hover over the icon to reveal a volume slider over the waveform. Moving away hides the slider without reserving timeline space. Click the icon again to mute; unmuting restores the previous level. Changes apply to playback and to saved/exported videos. Multi-track audio changes pause playback so the updated mix is used on the next play. Fully muted video exports contain no audio track. Volume changes share the U undo history.
- Click **Save…** or press ⌘S to choose a new save location and keep editing. Save renders the current edit to MP4 or MP3 and protects the original recording from being overwritten. Closing an edit without exporting or saving keeps the original file and discards the edit.

During export, the editor dims and shows the percentage reported by the video exporter. For MP3, the percentage tracks encoded audio frames against the edited duration. Preparation and final file handling show a spinner without a percentage. Reusing an existing render skips the encoding step.

Video exports render at 30 fps. Audio follows speed, including pitch changes. Smoothstep interpolation joins speed points without overshoot; duration and export share the same 100 ms source slices with constant-rate coalescing. Video is rendered only when saving or exporting, so size estimation never blocks these actions. Zoom only changes the view.

## Develop and verify

```sh
swift test
./scripts/build.sh
"dist/Video Editor.app/Contents/MacOS/VideoEditor" --help
./scripts/test-video-editor.sh
```

The last command requires ffmpeg only to generate test fixtures. It tests MP3 waveform editing, playback, MP3 export from MP3 and M4A sources, and mixing audio with video. It also exercises video with audio, silent video, and delayed audio, each at 1×, constant 10×, a smooth speed ramp, and a ramp with overlapping cuts. Checks cover duration, decodable frames, track counts, and preservation of source bytes. Playback tests additionally check continuous cut joins without player time jumps, restart, and paused scrubbing. Quit-shortcut tests cover confirmation, cancellation, and quick QQ. The video tests use `VIDEO_EDITOR_TEST_FIXTURE` for a six-second 640×360 fixture. Audio editing tests also use `AUDIO_EDITOR_TEST_FIXTURE` for a six-second clip with silence from 2 to 3 seconds. The script sets both variables.

GitHub Actions tests and builds the app on macOS, then uploads a zipped app artifact. The package has a UI executable (`VideoEditor`) and a media/model library (`VideoEditorCore`).
