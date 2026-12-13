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

If you already have OpenSuperWhisper's `ggml-large-v3-turbo.bin` in its standard Application Support directory, VoiceCode detects it.
Otherwise download a smaller English Whisper model:

```bash
mkdir -p "$HOME/Library/Application Support/VoiceCode"
curl --fail --location --output "$HOME/Library/Application Support/VoiceCode/ggml-base.en.bin" \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin
```

On Intel Macs, set the Whisper and Neovim executable paths to `/usr/local/bin/whisper-cli` and `/usr/local/bin/nvim` in Setup.
On Apple Silicon, the defaults use `/opt/homebrew/bin`.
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
Releasing a longer hold before the microphone is ready cancels that recording.

**Control + Option + P** switches between Dictation and Python while idle.
Under **Setup > Keyboard shortcuts**, you can replace Control + Option with Control + Command or Control + Option + Shift.
The keys stay the same, Space for recording and P for changing modes.
Changes take effect immediately, and a conflict keeps the previous working pair active.
After resolving the conflict, use **Retry** to try the pair named on the button again.

Recordings stop automatically after two minutes.
The floating recording indicator has a discard button.
During preparation, transcription, or Python generation, use **Cancel** in the window, menu bar, or floating indicator to stop the operation.
**Escape** cancels while the VoiceCode window is focused.
Cancellation waits for a running command to exit and removes its temporary output before returning to Ready.
It is unavailable once insertion has started.
Cancelling a first recording stops VoiceCode waiting for permission, but a macOS permission dialog may still need to be dismissed separately.
The first recording may take longer while macOS requests permission and Whisper loads its weights.
VoiceCode checks for a signal before sending recordings or imported audio to Whisper.
This catches silence and brief isolated clicks, but background noise can still produce words and very quiet speech may be missed.

Dictation inserts the transcript without asking an LLM to rewrite it.
Python mode turns an instruction such as "create a function that returns the even numbers from a list" into Python code.
Use **Record preview**, **Try an instruction**, or **Import audio** to preview output without pasting it into another app.
Previews and direct Neovim edits skip the focused app's selection entirely.

### Answer a Python question

If `user_count` and `order_count` are both in the Python hints, try saying “increment the count by two” with no text selected.
When there is no exact `count` name, VoiceCode asks which one you meant before contacting the model.
This local check covers short English increment, decrement, increase and decrease commands with a single ambiguous name.
More complex instructions rely on the model, which may still guess.

When a question appears, type an answer such as `order_count` in **Workspace** and choose **Update preview**.
The reply uses the original instruction, selection, Neovim snapshot and local model settings.
Check **Latest result** and use **Copy** to place the code yourself.
Follow-ups never insert into the old target.
You can answer up to three times, with up to 2,048 UTF-8 bytes per answer.
Cancellation and errors keep your answer for another attempt.
**Dismiss** or a new request clears the pending question.

### Focused-app paste

VoiceCode sends the standard paste shortcut without pressing Return or sending a chat message.
For Python requests, up to 8,000 characters of eligible selected text can go to the local coding model.
VoiceCode checks the app, window, field, caret range and selected text when macOS exposes them.
If the target changes or clipboard formats cannot be preserved, use **Copy** in VoiceCode.
The temporary paste is local to this Mac.
VoiceCode restores the prior clipboard after a paste or an interrupted attempt unless another app has changed it in the meantime.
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
Python hints prioritize the cursor and nearby scopes, using indentation and token checks to skip comments, strings and sibling function locals where possible.
Whisper gets a spoken hint such as “user count” for `user_count`.
VoiceCode considers the first 60 names, skips names longer than 64 bytes and limits the complete spoken prompt to 384 bytes.
The coding model receives the code and selection to resolve phrases such as "increment user count" to `user_count`.
It also gets the exact identifiers.
The heuristic can miss bindings outside the excerpt or in complex syntax.
Only the connected Neovim session supplies file context.
Other open file names are included as metadata and their contents are not read.
Syntax and semantic correctness still depend on the coding model.

Neovim insertion supports Normal, Insert, characterwise Visual, and linewise Visual modes through `nvim_paste`.
The bridge refuses insertion if the file name, language, buffer, window, revision, cursor, mode, or selection has changed since recording began.
Visual selection capture requires Neovim's `getregion` function; older versions can still use Normal and Insert modes.
It inserts literal text, keeps normal undo behavior, and never saves or executes the generated code.
No changes to `init.lua` or plugin installation are necessary.

## Implementation and checks

```bash
bash scripts/check.sh
```

This runs Swift formatting checks, Swift tests, headless Neovim integration tests, and a signed build in a temporary directory.
Running `bash scripts/build-app.sh` separately installs the app in `~/Applications/VoiceCode.app` by default, outside potentially synced Desktop folders that can invalidate bundle signatures.
Pass a destination path as the first argument to `build-app.sh` to override it.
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
