# VoiceCode

A native macOS voice typing app with a Python coding mode and optional Neovim context.
Use it in chats, documents, and editors with a global shortcut.
Speech stays on your Mac through whisper.cpp.
Python generation uses a local Ollama model and refuses redirects to other endpoints.
This is an independent implementation inspired by [OpenSuperWhisper](https://github.com/Starmel/OpenSuperWhisper).

## Run

Requirements: macOS 14+, Xcode command-line tools with Swift 6, Homebrew, and Neovim only if you want editor context.

From this directory:

```bash
brew install whisper.cpp ollama
ollama serve
```

In another terminal, install the coding model and build:

```bash
ollama pull qwen2.5-coder:7b
bash scripts/build-app.sh
open "$HOME/Applications/VoiceCode.app"
```

The coding model is several GB and requires sufficient memory to run alongside Whisper.
You can choose another installed local coding model in Setup.
Dictation does not require Ollama.

In **Setup > Local models**, click **Find models**, then **Choose model** and **Save settings**.
VoiceCode checks these two folders for local `ggml-*.bin` candidates.

- `~/Library/Application Support/VoiceCode`
- `~/Library/Application Support/ru.starmel.OpenSuperWhisper/whisper-models`

Discovery checks the file type, size and a small part of the model header.
Transcribe a recording to verify that Whisper can load the weights.
With no saved model, the default preference is OpenSuperWhisper's `ggml-large-v3-turbo.bin`, then VoiceCode's `ggml-base.en.bin`, then another detected candidate.
Use **Browse** for other locations or file names.

If needed, download the smaller English model with these commands.

```bash
mkdir -p "$HOME/Library/Application Support/VoiceCode"
curl --fail --location --output "$HOME/Library/Application Support/VoiceCode/ggml-base.en.bin" \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin
```

On first launch, VoiceCode looks for each executable in both `/opt/homebrew/bin` and `/usr/local/bin`, preferring the native Homebrew location.
Explicitly saved paths take precedence.
The executable and Whisper model fields have **Browse** buttons for selecting files without typing their paths.
All local path fields, including the Neovim socket, accept `~/` for your home directory and preserve spaces.
Do not add shell quotes or variables such as `$HOME`; paths are passed directly without a shell.

Use **Setup > Check setup** to check the current executable and model paths, microphone and Accessibility permission status, and any requested Neovim connection.
In Python mode, it also checks the local Ollama server and whether the selected coding model is installed.
Dictation never requires or contacts Ollama during this check.
The check is read-only: it does not request permissions, record audio, install models, or start servers.
It checks file accessibility and installed model metadata; transcription, generation, shortcuts, and paste still need a live test.

## Use anywhere

1. Open VoiceCode and use **Setup > Enable Accessibility** to grant paste access in macOS System Settings.
2. Choose **Dictation** or **Python**, with **Focused app** as the destination.
3. Click a text field in a chat, document, or editor.
4. Tap **Control + Option + Space** and allow microphone access on the first recording.
5. Wait for **Listening**, speak, then tap the shortcut again to finish.

You can also hold the shortcut while you speak and release it to finish.
A press shorter than 0.3 seconds counts as a tap.
Releasing a longer hold or tapping again before the microphone is ready cancels that recording, even if macOS delivers the event late.

**Control + Option + P** switches between Dictation and Python while idle.
Under **Setup > Keyboard shortcuts**, you can replace Control + Option with Control + Command or Control + Option + Shift.
The keys stay the same, Space for recording and P for changing modes.
Changes take effect immediately, and a conflict keeps the previous working pair active.
After resolving the conflict, use **Retry** to try the pair named on the button again.

The audio recorder stops after two minutes even if the window takes longer to refresh.
If the input stops early, VoiceCode discards the partial clip and asks you to check the microphone before trying again.
The app treats a device stop within the final 100 milliseconds of recorded audio as a normal cutoff.
The floating indicator shows the elapsed time, input level, destination and a discard button.
For direct Neovim edits it also shows the file name and line.
VoiceCode posts brief accessibility announcements for transcription, completion, cancellation and errors.
It waits for recording to stop before announcing transcription and omits file names and dictated text from these announcements.
During preparation, transcription, or Python generation, use **Cancel** in the window, menu bar, or floating indicator to stop the operation.
**Escape** cancels while the VoiceCode window is focused.
Cancellation waits for a running command to exit and removes its temporary output before returning to Ready.
It is unavailable once insertion has started.
Cancelling a first recording stops VoiceCode waiting for permission, but a macOS permission dialog may still need to be dismissed separately.
The first recording may take longer while macOS requests permission and Whisper loads its weights.
VoiceCode checks for a signal before sending recordings or imported audio to Whisper.
This catches silence and brief isolated clicks, but background noise can still produce words and very quiet speech may be missed.
VoiceCode trims long stretches of constant samples and very faint random noise at the edges of recordings.
It keeps about a second of padding on each side and leaves pauses between words intact.
Very quiet sounds that resemble noise can still be trimmed.

Dictation inserts the transcript without asking an LLM to rewrite it.
Python mode turns an instruction such as "create a function that returns the even numbers from a list" into Python code.
Use **Record preview**, **Try an instruction**, or **Import audio** to preview output without pasting it into another app.
Previews and direct Neovim edits skip the focused app's selection entirely.
With **Neovim** as the destination, check the file, line and text in **Latest result**, then choose **Insert into Neovim** to apply the preview once.
The button shows up only for a supported Neovim target and disappears when you change the destination, executable or socket.
If you move the cursor or edit the buffer first, VoiceCode refuses the insert and keeps the result available for **Copy**.
Generate a fresh preview to insert at a different location.
If Neovim does not confirm the insert, for example after a timeout, VoiceCode reports the outcome as unknown and never retries on its own, so check the buffer before inserting again.
During audio selection, VoiceCode ignores the recording and mode shortcuts.
The previous transcript, result and any draft answer stay available if you cancel the recording or chooser, or if conversion or transcription fails.
A successful new transcription replaces them.
Cancelling an import stops processing and removes its temporary audio while leaving the original file intact.

### Check and retry Python

VoiceCode checks generated Python before showing a preview or attempting insertion.
It parses a private temporary copy with the isolated `/usr/bin/python3` interpreter supplied by the Xcode Command Line Tools.
The check never executes the snippet.
The parser accepts indented blocks and some continuation clauses by adjusting only the copy.
In Python buffers, VoiceCode checks a copy of the edited Neovim excerpt at the insertion point.
Normal mode puts the reply after the cursor character and Insert mode puts it before the cursor.
For a characterwise Visual selection, the check replaces just the selected bytes.
For a linewise selection made with **Shift+V**, it replaces the selected rows and checks the surrounding code.
For example, between the braces of an empty dictionary, `'answer': 42` is a valid entry but `x = 2` is not.
If both the original and edited excerpts fail to parse, Python's tokenizer locates the surrounding statements in the original excerpt for a more focused check.
The focused check can set aside an unfinished expression, decorator or empty block header at the end of the captured text.
It keeps complete lines below the edit, including the bodies of exception handlers and conditional branches.
For example, replacing a missing `try` header with `if ready:` would leave an existing `except` without its `try` and block insertion.
An excerpt that starts or ends in the middle of a block can still prevent validation of a valid edit.
When the excerpt begins partway through a function, the checker can supply a temporary enclosing block for the indented code.
For cursor insertions in other file types, the check only adds any indentation before the cursor and reports a line within the reply.
Excerpt checks report the proposed Neovim line number.
Focused-app replies are checked as standalone snippets and report a line within the reply.
If a Python selection falls outside the excerpt, shorten the selection and retry.
The check uses the installed interpreter's grammar and cannot guarantee that the edit is correct in the entire file.
Replies larger than 256 KiB, unavailable checks and syntax errors block insertion.
VoiceCode also blocks replies that Ollama marks as unfinished, even if the partial Python parses.

If the first attempt fails after transcription, edit the instruction in **Retry your Python request** and choose **Retry preview**.
VoiceCode uses the current model settings and refreshes any requested Neovim context.
It keeps your separate typed draft and discards the old focused selection.
The retry produces a preview that you can review and copy.

### Answer a Python question

If `user_count` and `order_count` are both in the Python hints, try saying “increment the count by two” with no text selected.
When there is no exact `count` name, VoiceCode asks which one you meant before contacting the model.
This local check covers short English increment, decrement, increase and decrease commands with a single ambiguous name.
When the cursor is on an empty line after simple top-level integer assignments, try “increment the user count by two.”
If the spoken name uniquely matches the adjacent `user_count` binding, VoiceCode can prepare `user_count += 2` locally without waiting for Ollama.
“Increment the API request count by two” can produce `apiRequestCount += 2`.
If both `apiRequestCount` and `web_request_count` are in scope, saying just “request count” in that command leads to a question.
You also get a question when two names sound identical, such as `userCount` and `user_count`.
The local rule accepts whole-number digits and English numbers from zero to ten.
Pauses that split a single command across transcript lines still work.
VoiceCode checks Python syntax and the destination before insertion.
Dictation preserves the original line breaks.
Short references like “rename it” without a selection or code on the cursor line prompt for a target.
More complex instructions rely on the model, which may still guess.

When a question appears, answer in either of these ways.

- Choose **Record answer** in Workspace or the menu bar, say “order count”, then choose **Finish recording** or tap the recording shortcut.
  This updates the preview automatically.
  Clear any draft answer before recording a replacement.
- Type `order_count` and choose **Update preview**.

Starting a fresh recording with the shortcut or **Record new preview** starts a new request.
Use **Record answer** to continue the existing one.
For a local counter question, you can also say “the second one” to pick the second name shown.
The first answer can resolve without Ollama when it identifies one name or one of the first four displayed positions and the same integer assignment rules apply.
If generation fails after a spoken answer, edit the transcript in the answer field and choose **Update preview** again.
The reply uses the original instruction, selection, Neovim snapshot and local model settings.
Answer transcription uses the currently selected Whisper executable and model with the original identifier hints.
Answers never insert automatically.
Review **Latest result** and choose **Copy** or, for the original Neovim destination, **Insert into Neovim**.
For a Neovim request, answers keep the original cursor and selection for syntax checks even if you switch sessions.
You can answer up to three times, with up to 2,048 UTF-8 bytes per answer.
Cancellation and errors keep your answer for another attempt.
**Dismiss** clears the pending question, as does a new typed request or a successful new transcription.

### Focused-app paste

VoiceCode sends the standard paste shortcut without pressing Return or sending a chat message.
For Python requests, up to 8,000 characters of eligible selected text can go to the local coding model.
If a larger selection is detected or the text does not match the reported selection length, VoiceCode stops before recording.
Shorten or clear the selection and try again.
Literal dictation can still replace a long selection.
VoiceCode checks the app, window, field, caret range and selected text when macOS exposes them.
If the target changes or clipboard formats cannot be preserved, use **Copy** in VoiceCode.
The temporary paste is local to this Mac.
VoiceCode restores the prior clipboard after a paste or an interrupted attempt unless another app has changed it in the meantime.
It rechecks the destination after preparing the temporary clipboard and compares clipboard formats and bytes before restoring them.
Applications that block synthetic paste or do not expose text-field accessibility may require **Copy** and a manual paste.
Focus guards cannot detect every cursor move within the same text field.
VoiceCode refuses to paste into password fields and a list of known terminal apps, and the result stays available to copy.
Other apps receive the paste even when they expose little accessibility metadata, so chat apps keep working.
Terminal detection is not comprehensive: unlisted terminals and terminal panes inside editors cannot be recognized, so take care before dictating code there.
Remote desktops are not supported targets.

## Neovim context and insertion

Create the socket directory:

```bash
mkdir -p "$HOME/.cache/nvim"
```

In your existing Neovim session:

```vim
:call serverstart(expand('~/.cache/nvim/voicecode.sock'))
```

Or launch a new session with:

```bash
nvim --listen "$HOME/.cache/nvim/voicecode.sock" example.py
```

Then click **Check connection** in VoiceCode's Setup tab.
The Workspace shows the configured socket and the most recent captured file and line when context is enabled.
For a second editor, use a different socket such as `~/.cache/nvim/work.sock` and check that address in Setup too.
Choose **Workspace > Switch session** to reconnect and refresh the buffer.
The menu lists up to eight sockets you explicitly checked during this launch.
VoiceCode does not search for running editors.
If the chosen socket has closed, select another session or restart the intended editor and click **Retry connection**.
VoiceCode never redirects an edit to a different socket on failure.
Use **Save settings** to keep the current socket after quitting.
Enable **Include connected Neovim context** to use that session while dictating in another app, including a chat.
If the session is unreachable, Focused app dictation and previews continue without context and show a warning.
To write directly into Neovim, choose **Neovim** as the destination.
That destination always requires context, stops if Neovim is unreachable, and inserts into the explicitly connected session, even if another app is focused.
Terminal windows are not automatically pasted into because multiline generated code could otherwise become shell commands.

The context contains:

- The active buffer's file path and language.
- Cursor position, editor mode, exact selected text and endpoints, and buffer revision.
- The cursor line and up to 100 complete lines on either side, within 24,000 UTF-8 bytes.
- Up to 200 nearby identifiers of at most 128 bytes each and 30 loaded file names.

If the cursor line or the selection alone exceeds 24,000 bytes, move to a shorter line or reduce the selection.
Python hints prioritize the cursor and nearby scopes, using indentation and token checks to skip comments, strings, sibling function locals and unrelated class members where possible.
They favor the bound names in aliased imports and filter out local names such as unpacked comprehension targets and lambda parameters outside their expression.
Python names retain underscores regardless of Neovim's word-motion settings.
Whisper gets a spoken hint such as “user count” for `user_count`.
VoiceCode considers the first 60 names, skips names longer than 64 bytes and limits the complete spoken prompt to 384 bytes.
The coding model receives the code and selection to resolve phrases such as "increment user count" to `user_count`.
It also gets the exact identifiers.
The heuristic can miss bindings outside the excerpt or in complex syntax.
Only the connected Neovim session supplies file context.
Other open file names are included as metadata and their contents are not read.
VoiceCode checks only the syntax of each reply, so semantic correctness still depends on the coding model.

Neovim insertion uses `nvim_paste` in Normal and Insert modes.
Linewise Visual mode uses `nvim_buf_set_lines` to keep the next line separate and avoid adding a blank row at the end of the file.
Characterwise Visual mode replaces the exact bytes captured by `getregion` using `nvim_buf_set_text`.
For example, selecting through the end of a line with `v$` leaves the next line intact.
For selections in virtual space, move the endpoints onto real characters and retry.
The bridge refuses insertion if the Neovim session, file name, language, buffer, window, revision, cursor, mode, or selection has changed since recording began.
The session identifier stays in the insertion guard and is omitted from model requests.
Visual selection capture requires Neovim's `getregion` function.
Older versions can still use Normal and Insert modes.
It inserts literal text, keeps normal undo behavior, and never saves or executes the generated code.
No changes to `init.lua` or plugin installation are necessary.

## Implementation and checks

```bash
bash scripts/check.sh
```

This runs Swift formatting checks, a system Python syntax-checker preflight on valid and malformed snippets, Swift tests, headless Neovim integration tests, and a signed build in a temporary directory.
The script runs Swift tests one at a time so unrelated Python launches cannot compete with timed subprocess checks.
The tests for concurrent commands and cancellation still run overlapping tasks.
Running `bash scripts/build-app.sh` separately installs the app in `~/Applications/VoiceCode.app` by default, outside potentially synced Desktop folders that can invalidate bundle signatures.
Pass a destination path as the first argument to `build-app.sh` to override it.
The build copies `neovim.lua` and `check_python.py` directly into the app's `Contents/Resources` folder and verifies them before signing.
If VoiceCode reports a missing script, rebuild the app from this checkout.
The app is ad-hoc signed for local use; it is not a notarized public release.
Rebuilding can require granting macOS permissions again.

`VoiceCore` owns prompt construction, structured output validation, local endpoint checks, and bounded subprocess execution.
The app owns recording, keyboard shortcuts, UI, local model calls, accessibility paste, and the Neovim bridge.
Subprocesses receive argument arrays without a shell.
Audio and intermediate files live in private temporary directories and are removed after the operation.
VoiceCode keeps the current transcript, result and any pending clarification in memory without saving a history.
Crashes or forced termination can leave temporary files until macOS clears them.

The existing outbound pipeline is separate and still uses `pnpm check` from the repository root.

### Measure local recognition

To compare hints offline, use an installed model and the same voice for each run.

```bash
model="$HOME/Library/Application Support/VoiceCode/ggml-base.en.bin"
python3 scripts/evaluate-whisper.py --model "$model"
python3 scripts/evaluate-whisper.py --model "$model" --prompt "user count, order count, file path, timeout, parse json, even numbers."
```

The script uses macOS speech synthesis to create eight fixed English clips in temporary directories.
It reports target terms, normalized word errors, underscores in transcripts and median Whisper CLI time.
The timer excludes synthesis, audio conversion, editor capture, Python generation and paste.
These clips cannot predict performance with a live microphone or other speakers.

References: [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [Ollama structured outputs](https://docs.ollama.com/capabilities/structured-outputs), and [Neovim remote control](https://neovim.io/doc/user/remote.html).
