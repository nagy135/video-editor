#!/bin/bash
# ffmpeg is a test-fixture generator only; the app uses AVFoundation and LAME.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture_directory="$(mktemp -d)"
trap 'rm -rf "$fixture_directory"' EXIT
ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i testsrc2=size=640x360:rate=30 \
    -f lavfi -i sine=frequency=440:sample_rate=48000 \
    -t 6 -c:v libx264 -pix_fmt yuv420p -c:a aac "$fixture_directory/audio.mp4"
ffmpeg -hide_banner -loglevel error -y -i "$fixture_directory/audio.mp4" \
    -an -c:v copy "$fixture_directory/silent.mp4"
ffmpeg -hide_banner -loglevel error -y -i "$fixture_directory/audio.mp4" \
    -itsoffset 0.7 -i "$fixture_directory/audio.mp4" \
    -map 0:v -map 1:a -c copy "$fixture_directory/delayed-audio.mp4"
ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i sine=frequency=440:sample_rate=44100 \
    -t 6 -af "volume=0:enable='between(t,2,3)'" -c:a libmp3lame -q:a 3 "$fixture_directory/song.mp3"
AUDIO_EDITOR_TEST_FIXTURE="$fixture_directory/song.mp3" \
    VIDEO_EDITOR_TEST_FIXTURE="$fixture_directory/audio.mp4" swift test --no-parallel --filter AudioEditingTests
ffmpeg -hide_banner -loglevel error -y -i "$fixture_directory/song.mp3" \
    -ac 2 -ar 48000 -c:a aac "$fixture_directory/song.m4a"
AUDIO_EDITOR_TEST_FIXTURE="$fixture_directory/song.m4a" \
    swift test --no-parallel --filter playbackSkipsCutsAndExportContainsOnlyEditedAudio
for fixture in audio silent delayed-audio; do
    VIDEO_EDITOR_TEST_FIXTURE="$fixture_directory/$fixture.mp4" swift test --no-parallel
done
