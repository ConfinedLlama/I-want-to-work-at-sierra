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
- [x] Tap or hold to record, three shortcut presets and rollback if either shortcut conflicts.
- [x] Silence filtering, spoken identifier hints and a repeatable offline Whisper evaluation.
- [x] Focused-field and clipboard checks across failed, interrupted and successful paste attempts.
- [x] Cursor-centered Unicode excerpts, nearby Python name ranking and protection against renamed or retyped buffers.
- [x] Preview-only answers to Python questions using the original context, with a local check for ambiguous counter updates.
- [x] Device-enforced recording deadline and elapsed-time display with the active destination.
- [x] Installed model chooser, Homebrew tool discovery and cancellable import through the app model.
- [x] Neovim process identity checks and improved class versus method scope hints.
- [x] Syntax checks without executing generated Python, plus editable preview retries.
- [x] Explicit local integer updates, consistent model input and clarification for missing edit targets.
- [x] Fixed accessibility announcements after recording without reading dictated text aloud.
- [x] Check indentation at the Neovim cursor and validate characterwise replacements in a copy of the captured code.
- [x] Detect unexpected stops during recording and discard partial clips before transcription.
- [x] Suppress clicks across audio windows and skip long zero-valued prefixes in Whisper.
- [x] Recheck paste targets and detect clipboard changes made without an ownership change.
- [x] Switch between explicitly checked Neovim sockets and refresh the selected file.
- [x] Keep Python identifiers intact across custom word settings, continuations and split speech segments.
- [x] Preserve the original syntax placement for preview-only answers to Python questions.
- [x] Load the packaged Neovim and Python scripts independently of SwiftPM's build layout.
- [x] Preserve drafts through interrupted recording or failed transcription and support spoken answers to Python questions.
- [x] Resolve a clarified adjacent counter locally and account for aliases and comprehension scope in Python hints.
- [x] Trim constant samples at either end of a recording while preserving internal pauses.
- [x] Validate Python at the actual Normal and Insert mode cursor, including edits inside long functions.
- [x] Refuse partial focused selections and unfinished model replies before Python insertion.
- [x] Replace full Visual rows and validate the edit in context, including a header above a clipped body.
- [x] Filter unpacked comprehension targets and lambda arguments in nearby Python hints.
- [x] Match spoken acronyms and mixed-case names, ask about overlapping names and accept an answer by position.
- [x] Let the user insert a reviewed preview once into the original Neovim target after checking for changes.
- [x] Trim faint random padding, including recordings with alternating noise and digital silence.
- [x] Cancel delayed shortcut stops from startup and tolerate missing text for an unchanged empty caret.

## Next priorities

1. Verify physical keyboard shortcuts, live microphone capture, and actual cross-app paste after the user grants macOS permissions.
   Synthetic shortcut attempts did not demonstrate activation, so this remains unverified.
   Check both recording gestures and the three modifier pairs in a disposable text field.
2. Check native picker completion, keyboard navigation, VoiceOver output and a physical input disconnect.
3. Measure end-to-end latency and evaluate keeping Whisper warm against memory use and cancellation cost.
4. Broaden recognition tests to real speakers, quiet speech, room noise and different languages with consent.
5. Verify switching sessions during interactive use with two open projects, including identical file names and a restarted editor.
6. Evaluate editor symbols or syntax trees for Python bindings that the indentation heuristic misses.
7. Check excerpts with several missing levels of indentation, selections across excerpt boundaries and different destination interpreter versions.
8. Test longer Python requests and follow-ups for unwarranted guesses or unnecessary questions.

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

On December 13, 2026, whisper.cpp 1.9.6 with large-v3-turbo produced words from silence before the signal check.
The new check rejected five silent, near-silent, constant or click inputs before launching Whisper.
With eight synthetic Samantha clips at 175 words per minute, raw identifier hints produced underscores in seven transcripts.
Spoken hints reduced that to zero and retained all eight target terms.
The no-hint baseline had a median CLI time of 1,004 ms on the test Mac.
These measurements cover one synthetic voice and one model.

In a disposable Neovim session, Qwen 2.5 Coder 7B guessed `user_count` for “increment the count by two” with two counters in scope.
After adding the ambiguity check, answering with either name returned the matching preview and left the buffer unchanged.
Local checks passed with 95 Swift tests, 124 headless Neovim checks and 328 TypeScript tests.
The shortcut, recorder and focus tests use simulated events or devices, and the clipboard tests use private pasteboards.
Offscreen renders covered the clarification and shortcut controls.
These checks leave live microphone, physical shortcut and cross-app paste behavior unverified.

On December 14, 2026, a replacement Neovim process accepted an old edit on a reused socket before the session guard was added.
Two real headless processes now verify rejection followed by a successful fresh edit.
Disposable Neovim buffers also verified exact dictionary replacements, line 150 diagnostics and a method edit following a multiline string.
A proposed assignment inside a list was rejected and left the buffer unchanged.
A combined Swift run also exposed a command that waited indefinitely after the parser had exited.
The process wrapper now uses the observed exit status without waiting again.

An app-model test cancelled an actual Whisper import after conversion, verified temporary audio removal and successfully reimported the same synthetic recording.
In a separate run with a disposable Neovim session, “increment the user count by two” produced the preview `user_count += 2` in 1.29 seconds from import.
This single measurement includes conversion, context capture, transcription and local syntax validation.
It excludes microphone capture, model-based Python generation and paste.
In two runs of four new function or script requests with and without Neovim context, Qwen 2.5 Coder 7B returned parseable code in all 16 cases.
Some responses included extra examples.
No generated code was run.

Offscreen renders covered the recording overlay, retry card and model picker controls.
The audio chooser completion was simulated and microphone, physical hotkeys, audible VoiceOver feedback and cross-app paste remain unverified.

On December 15, 2026, a click spanning two analysis windows and 30 seconds of leading digital silence each prompted an unwanted “Thank you” from local Whisper.
In synthetic import tests after the change, the click was rejected and the spoken instruction after silence was preserved.
A command split by a pause produced the preview `user_count += 2` using local Whisper and an isolated Neovim buffer without contacting Ollama.
The buffer was unchanged.

Two headless Neovim sessions verified switching, refreshing the file and refusing a closed socket.
An answer to a clarification accepted an indented two-line replacement in a disposable function.
Private pasteboards reproduced clipboard changes without an ownership change.
Simulated input loss reproduced a recording that stayed in Listening and a premature shortcut release that could submit partial audio.
The hardware, native picker, VoiceOver and cross-app checks above still need hands-on verification.

The macOS job with Swift 6.1.2 crashed compiling the original inline accessibility callback.
Moving model creation to a factory let the job start all Swift tests.
The first group of Python processes then exceeded several test deadlines on that runner.
Checking the parser on valid and malformed inputs before the suite did not resolve the timeouts on a second runner.
In a local instrumented run, 18 of 56 Python invocations overlapped at peak.
Running Swift tests one at a time reduced that peak to one and kept all 56 invocations.
The check script now uses this schedule while preserving explicit concurrency inside tests and all cancellation and timeout deadlines.
On the next macOS runner all 143 Swift tests and 154 Neovim checks passed, exposing a separate failure when packaging the flat SwiftPM bundle.
A disposable app containing the native SwiftPM resource accessor read the build directory even though the app included the scripts.
Packaged builds now read both scripts directly from the app and report a missing file without trying the build directory.

On December 16, 2026, “increment the count by two” and a separate “user count” answer produced the preview `user_count += 2` with Ollama unavailable.
This used synthetic speech, real local Whisper and a disposable Neovim process.
The original buffer stayed unchanged.
Seven of nine synthetic imports with different leading and trailing silence had extra words before trimming.
All nine returned only the intended request afterward.
Another clip kept both commands across an eight-second pause.

A disposable dictionary rejected an assignment and accepted a key-value pair at the same cursor.
A partial function excerpt reported an invalid list edit on line 132 instead of the first captured line, 32.
In a longer class, the checker ignored a truncated sibling method and still rejected an assignment inside a list in the active method.
When filling an empty loop body or expression, a reply could hide its own indentation error by shortening the section checked.
Eight disposable Neovim cases covered the following return statement in short files and clipped excerpts, including characterwise replacements and repairs to a missing block header.
Another twelve covered missing handlers and insertions before `except`, `finally`, `else` and `elif`.
The checker uses logical lines to keep complete statements on both sides of the cursor.
Replacing a characterwise selection made with `v$` could join the next line to the reply.
The bridge now verifies and replaces the captured byte range, including reversed, exclusive and multibyte selections.
With both CRLF and LF line endings, a dictionary edit on line 3 was checked against line 4 until the cursor lookup began counting individual LF characters.
Private pasteboards and simulated focus covered oversized and unreadable selections.
Local HTTP fixtures verified that replies marked incomplete cannot reach insertion.
These checks used simulated recording devices and picker completion.
Hardware, native UI and cross-app checks still need hands-on verification.

On December 17 and 18, 2026, disposable Neovim sessions exposed linewise replacements that joined the next line or left an extra row at the end of a file.
Tests now check both boundaries and validate replacements in dictionaries with duplicate entries and multibyte text.
A header change above a truncated function body must still leave the body inside a valid block.

On December 18, local Whisper decoded synthetic “increment the API request count by two” as an update to `apiRequestCount`.
With `web_request_count` also present, “decrease the request count by three” prompted for a choice.
Both a spoken name and “the second one” produced `apiRequestCount -= 3` without Ollama.
The preview left the buffer untouched until the explicit insertion action.
Moving the cursor before insertion blocked the write.
Offscreen rendering covered the file and line label and insertion button.

Whisper added words to 16 synthetic speech clips with faint random padding and to three more with mixed noise and digital silence.
The revised trimming removed the extra words in these cases.
Quiet speech can still be missed even when it reaches the decoder.
Shortcut timing and empty-caret checks used simulated events and private pasteboards.
Physical input, VoiceOver and cross-app paste still need hands-on checks.

Read the current code and rerun relevant checks before relying on these dated results.
