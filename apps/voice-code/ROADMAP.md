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

## Next priorities

1. Verify physical keyboard shortcuts, live microphone capture, and actual cross-app paste after the user grants macOS permissions.
   Synthetic shortcut attempts did not demonstrate activation, so this remains unverified.
   Add reliable integration coverage for the recording and delivery state transitions.
2. Improve first-run setup with executable/model detection, clear readiness checks, and guided Neovim session connection.
3. Add cancellation during transcription and generation with deterministic child-process cleanup.
4. Add configurable shortcuts and hold-to-record behavior while retaining tap-to-toggle.
5. Reject silent recordings and measure speech accuracy on a small, explicit coding vocabulary corpus.
6. Keep the Whisper model warm and measure end-to-end latency before and after the change.
7. Strengthen focused-field tracking and clipboard restoration across representative chat apps and editors.
8. Select among multiple Neovim sessions and show exactly which session supplies context and receives insertion.
9. Improve scope-aware identifier resolution using editor symbols or syntax trees, with explicit context limits.
10. Validate Python syntax without executing generated code and provide an actionable recovery path for invalid output.
11. Support follow-up answers to clarification questions while retaining the original instruction and context snapshot.
12. Add accessible status announcements, keyboard navigation checks, and recoverable permission/device errors.

## Evidence and boundaries

On December 11, 2026, imported speech was transcribed and converted into an even-number filtering function through the actual app.
The live Neovim context test resolved "increment user count by one" to `user_count += 1` with two different count variables in the buffer.
Nine Swift tests and eleven headless Neovim checks passed, and the existing outbound suite passed all 328 tests.
The application bundle was built and its local signature verified in `~/Applications/VoiceCode.app`.
The complete physical-shortcut-to-microphone-to-chat workflow has not been verified.
Neovim context covers one explicitly connected session and a bounded excerpt, not the whole repository or arbitrary applications' files.

Read the current code and rerun relevant checks before relying on these dated results.
