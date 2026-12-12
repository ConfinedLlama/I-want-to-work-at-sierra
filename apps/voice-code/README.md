# VoiceCode

A native macOS voice typing app with a Python coding mode and optional Neovim context.
Use it in chats, documents, and editors with a global shortcut.
Speech stays on your Mac through whisper.cpp; Python generation uses a local Ollama model.
This is an independent implementation inspired by [OpenSuperWhisper](https://github.com/Starmel/OpenSuperWhisper), not a fork.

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
4. Press **Control + Option + Space**, speak, then press it again to finish.
5. Allow microphone access on the first recording.

**Control + Option + P** switches modes while idle.
Recordings stop automatically after two minutes.
The floating recording indicator has a discard button.
During preparation, transcription, or Python generation, use **Cancel** in the window, menu bar, or floating indicator to stop the operation.
**Escape** cancels while the VoiceCode window is focused.
Cancellation waits for a running command to exit and removes its temporary output before returning to Ready.
It is unavailable once insertion has started.
Cancelling a first recording stops VoiceCode waiting for permission, but a macOS permission dialog may still need to be dismissed separately.
The first recording may take longer while macOS requests permission and Whisper loads its weights.
This version uses tap-to-start/tap-to-stop; it does not implement a hold-to-record gesture.

Dictation inserts the transcript without asking an LLM to rewrite it.
Python mode turns an instruction such as "create a function that returns the even numbers from a list" into Python code.
If the model asks a clarification, it appears in VoiceCode and nothing is inserted.
Whitespace around a clarification is ignored, while generated Python indentation is preserved.
Use **Try an instruction** or **Import audio** to preview output without pasting it into another app.

VoiceCode sends the standard paste shortcut; it does not press Return to send a chat message.
The previous clipboard is restored after paste unless another app changes it in the meantime.
If you switch applications or focused accessibility elements while generation runs, the result remains available to copy instead.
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
- Up to 201 lines around the cursor, capped at 24 KB.
- Up to 200 nearby identifier tokens and 30 loaded file names.

Whisper receives nearby identifiers as a transcription hint.
The coding model receives the code and selection to resolve phrases such as "increment user count" to `user_count`.
This is bounded context from one connected Neovim session, not whole-repository knowledge or access to every application's files.
Other open file names are included as metadata; their contents are not read.
Syntax and semantic correctness still depend on the coding model.

Neovim insertion supports Normal, Insert, characterwise Visual, and linewise Visual modes through `nvim_paste`.
The bridge refuses insertion if the buffer, window, revision, cursor, mode, or selection has changed since recording began.
Visual selection capture requires Neovim's `getregion` function; older versions can still use Normal and Insert modes.
It inserts literal text, keeps normal undo behavior, and never saves or executes the generated code.
No changes to `init.lua` or plugin installation are necessary.

## Implementation and checks

```bash
bash scripts/check.sh
```

This runs Swift formatting checks, Swift tests, headless Neovim integration tests, and a signed local application build.
The build installs the app in `~/Applications/VoiceCode.app` by default, outside potentially synced Desktop folders that can invalidate bundle signatures.
Pass a destination path as the first argument to `build-app.sh` to override it.
The app is ad-hoc signed for local use; it is not a notarized public release.
Rebuilding can require granting macOS permissions again.

`VoiceCore` owns prompt construction, structured output validation, local endpoint checks, and bounded subprocess execution.
The app owns recording, keyboard shortcuts, UI, local model calls, accessibility paste, and the Neovim bridge.
Subprocesses receive argument arrays without a shell.
Audio and intermediate files live in private temporary directories and are removed after the operation.
The current transcript and result stay in memory until replaced or the app exits; there is no saved history.
Crashes or forced termination can leave temporary files until macOS clears them.

The existing outbound pipeline is separate and still uses `pnpm check` from the repository root.

References: [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [Ollama structured outputs](https://docs.ollama.com/capabilities/structured-outputs), and [Neovim remote control](https://neovim.io/doc/user/remote.html).
