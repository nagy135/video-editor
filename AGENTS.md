# Finishing work

- For implementation requests, verify, commit, push, and install the app on this Mac unless the user directs otherwise. Finish with a clean worktree and report anything that prevents it.
- If the user asks for options, suggest multiple approaches and wait for a decision before editing.

# Installing updates

- After making changes in this repository, finish any relevant verification, then run `./scripts/install.sh` before ending the turn. Building the app in `dist/` alone is not sufficient; install the update into `/Applications/Video Editor.app`.
- Installation is part of completing the task and does not require a separate user request or confirmation. Skip installation only when the user explicitly asks you to.
- If Video Editor is running, agents are authorized to close it themselves to install an update, without asking again. This includes confirming quit/discard prompts and discarding unsaved editor state when necessary; original video files must remain untouched. Prefer a normal app quit. If the app does not exit, terminate only its verified process, following the process-matching rules above. Then run `./scripts/install.sh` and verify success.
- Report any installation failure and do not claim that the update is installed unless installation succeeds.
- Confirm successful installation in the final response.
