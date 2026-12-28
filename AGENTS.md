# Finishing work

- For implementation requests, verify, commit, push, and install the app on this Mac unless the user directs otherwise. Finish with a clean worktree and report anything that prevents it.
- If the user asks for options, suggest multiple approaches and wait for a decision before editing.

# Installing updates

- After making changes in this repository, finish any relevant verification, then run `./scripts/install.sh` before ending the turn. Building the app in `dist/` alone is not sufficient; install the update into `/Applications/Video Editor.app`.
- Installation is part of completing the task and does not require a separate user request or confirmation. Skip installation only when the user explicitly asks you to.
- If Video Editor is running, agents are authorized to close it themselves to install an update, without asking again. This includes confirming quit/discard prompts and discarding unsaved editor state when necessary; original video files must remain untouched. Prefer a normal app quit. If the app does not exit, terminate only its verified process, following the process-matching rules above. Then run `./scripts/install.sh` and verify success.
- Report any installation failure and do not claim that the update is installed unless installation succeeds.
- Confirm successful installation in the final response.

## Local release procedure

The runtime is the desktop app on the Sensory Mac (`Viktor-Mac`). Work locally as `Viktor` in `/Users/Viktor/Code/video-editor` on `main`. Both fetch and push use `git@github.com:nagy135/video-editor.git` directly through `origin`. No SSH hop, Git relay, or service restart is needed.

1. Check `git status -sb`, `git remote -v`, and `git ls-remote origin refs/heads/main`. Run `./scripts/test-video-editor.sh` for media changes. It uses ffmpeg to generate fixtures and runs the Swift tests.
2. After committing the intended changes, run `git push origin main` and `git pull --ff-only origin main` in this same checkout. Confirm `git rev-parse HEAD` matches the published SHA from `git ls-remote origin refs/heads/main`.
3. Quit Video Editor as described above, then run `./scripts/install.sh`. It builds the release, signs and installs the bundle, and refreshes Launch Services.
4. Verify the signature, compare the installed executable with the build, and check that the installed command prints usage. All three commands must succeed.

```sh
codesign --verify --strict "/Applications/Video Editor.app"
cmp "dist/Video Editor.app/Contents/MacOS/VideoEditor" "/Applications/Video Editor.app/Contents/MacOS/VideoEditor"
"/Applications/Video Editor.app/Contents/MacOS/VideoEditor" --help
```
