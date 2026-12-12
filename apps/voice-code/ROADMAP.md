# VoiceCode iteration roadmap

Build small, independently useful changes across the voice coding workflow.
Target 8-30 meaningful commits per daily run without splitting changes merely to increase the count.
Reproduce defects through the real interface before fixing them and keep regression coverage with the fix.

## Working baseline

- [x] Native macOS workspace, setup screen, and menu bar control.
- [x] Local whisper.cpp transcription with an existing Whisper model.
- [x] Python generation through a local Ollama model with structured output.
- [x] Optional Neovim active-buffer, cursor, selection, and identifier context.
- [x] Literal Neovim insertion with stale-buffer checks.
- [x] Focused-app paste implementation, clipboard restoration, and focus guards.
- [x] Preview instructions and import audio without inserting text.
- [x] Swift tests, live Neovim bridge checks, local signing, and macOS CI configuration.
- [x] Read-only setup diagnostics for model files, permissions, Ollama, and optional or required Neovim context.
- [x] Native file selection and home shorthand paths for local executables, models, and sockets.
- [x] Cancellation during preparation, transcription, and generation, with child-process termination and cleanup.
- [x] Exact Unicode visual selections and stale-anchor rejection in Neovim.
- [x] Shared preview and insertion pipeline with cancellation and clarification regression coverage.

## Next priorities

1. Verify physical keyboard shortcuts, live microphone capture, and actual cross-app paste after the user grants macOS permissions.
   Synthetic shortcut attempts did not demonstrate activation, so this remains unverified.
   Extend deterministic pipeline coverage to actual recording and cross-app delivery transitions.
2. Improve executable/model discovery across installations and guide Neovim session connection beyond the existing readiness checks and file pickers.
3. Add configurable shortcuts and hold-to-record behavior while retaining tap-to-toggle.
4. Reject silent recordings and measure speech accuracy on a small, explicit coding vocabulary corpus.
5. Keep the Whisper model warm and measure end-to-end latency before and after the change.
6. Strengthen focused-field tracking and clipboard restoration across representative chat apps and editors.
7. Select among multiple Neovim sessions and show exactly which session supplies context and receives insertion.
8. Improve scope-aware identifier resolution using editor symbols or syntax trees, with explicit context limits.
9. Validate Python syntax without executing generated code and provide an actionable recovery path for invalid output.
10. Support follow-up answers to clarification questions while retaining the original instruction and context snapshot.
11. Add accessible status announcements, keyboard navigation checks, and recoverable permission/device errors.

## Evidence and boundaries

On December 11, 2026, imported speech was transcribed and converted into an even-number filtering function through the actual app.
The live Neovim context test resolved "increment user count by one" to `user_count += 1` with two different count variables in the buffer.
Nine Swift tests and eleven headless Neovim checks passed, and the existing outbound suite passed all 328 tests.
The application bundle was built and its local signature verified in `~/Applications/VoiceCode.app`.
The complete physical-shortcut-to-microphone-to-chat workflow has not been verified.
Neovim context covers one explicitly connected session and a bounded excerpt, not the whole repository or arbitrary applications' files.

On December 12, 2026, actual local Ollama generation was cancelled through the native window and returned to Ready without producing output.
A subsequent preview succeeded, and the read-only Setup check reported installed models and the outstanding microphone and Accessibility permissions without prompting for them.
Behavioral regressions reproduce swallowed context cancellation, whitespace-only clarifications hiding code, subprocesses continuing after cancellation, stale visual-selection anchors, and home shorthand socket failures.
The callback bridge is tested with delayed and racing callbacks; the real microphone permission dialog was not exercised.
Child-process cancellation controls the direct command process, not arbitrary subprocess trees.
The complete physical recording and cross-app paste workflow remains the first verification priority.

Read the current code and rerun relevant checks before relying on these dated results.
