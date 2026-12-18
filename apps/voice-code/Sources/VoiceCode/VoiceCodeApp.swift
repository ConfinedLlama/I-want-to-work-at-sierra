import Accessibility
import AppKit
import SwiftUI
import VoiceCore

@main struct VoiceCodeApp: App {
  @StateObject private var model = VoiceCodeApp.makeModel()

  // Swift 6.1 crashes lowering the nested callback inside StateObject's autoclosure.
  @MainActor private static func makeModel() -> AppModel {
    AppModel(announce: { notice in
      AccessibilityNotification.Announcement(notice.rawValue).post()
    })
  }

  var body: some Scene {
    WindowGroup("VoiceCode", id: "main") {
      Dashboard(model: model)
        .frame(minWidth: 720, minHeight: 650)
        .onAppear {
          if !started {
            model.installShortcuts()
            started = true
          }
        }
    }
    .defaultSize(width: 820, height: 760)
    MenuBarExtra("VoiceCode", systemImage: model.phase == .recording ? "mic.fill" : "waveform") {
      MenuContents(model: model)
    }
  }
  @State private var started = false
}

struct MenuContents: View {
  @ObservedObject var model: AppModel
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    Text("\(model.mode.rawValue) · \(model.statusTitle)")
    Button(model.phase == .recording ? "Finish recording" : "Record") { model.toggle() }
      .disabled(model.busy && model.phase != .recording)
    if model.canRecordAnswer {
      Button("Record answer") { model.recordAnswer() }
    }
    if model.canCancel {
      Button("Cancel") { model.cancelOperation() }
    }
    Picker("Mode", selection: $model.mode) {
      ForEach(VoiceMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
    }.disabled(model.busy)
    Divider()
    Button("Open VoiceCode") {
      openWindow(id: "main")
      NSApp.activate(ignoringOtherApps: true)
    }
    Button("Quit") { NSApp.terminate(nil) }
  }
}

extension EditorContext {
  var snapshotSummary: String {
    let names = identifiers.count == 1 ? "1 identifier" : "\(identifiers.count) identifiers"
    let files = openFiles.count == 1 ? "1 open file" : "\(openFiles.count) open files"
    return "Last capture · Line \(row) · \(names) · \(files)"
  }
}

struct Dashboard: View {
  @ObservedObject var model: AppModel
  @State private var tab = 0
  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(spacing: 14) {
        Image(systemName: "waveform").font(.system(size: 28, weight: .semibold))
          .foregroundStyle(.white).frame(width: 54, height: 54)
          .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 16))
        VStack(alignment: .leading, spacing: 3) {
          Text("VoiceCode").font(.system(size: 28, weight: .bold, design: .rounded))
          Text("Speak naturally. Write anywhere.").foregroundStyle(.secondary)
        }
        Spacer()
        if model.canCancel {
          Button("Cancel", systemImage: "xmark.circle") { model.cancelOperation() }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("cancelOperation")
        }
        Label("On-device", systemImage: "lock.shield").font(.callout).foregroundStyle(.secondary)
      }
      Picker("Page", selection: $tab) {
        Text("Workspace").tag(0)
        Text("Setup").tag(1)
      }.pickerStyle(.segmented).labelsHidden()
      ScrollView {
        if tab == 0 { workspace } else { setup }
      }
    }
    .padding(28)
    .background(Color(nsColor: .windowBackgroundColor))
    .tint(.indigo)
  }

  private var workspace: some View {
    VStack(alignment: .leading, spacing: 18) {
      card {
        HStack {
          let showError = model.isError && !model.busy
          Label(
            model.statusTitle,
            systemImage: showError
              ? "exclamationmark.triangle.fill"
              : model.phase == .recording ? "mic.fill" : "circle.fill"
          )
          .font(.headline).foregroundStyle(showError || model.phase == .recording ? .red : .indigo)
          Spacer()
          if model.shortcutsAvailable {
            Text("Tap or hold  \(model.shortcutPreset.symbols) Space").font(.callout)
              .foregroundStyle(.secondary)
              .accessibilityLabel("Tap or hold \(model.shortcutPreset.label) Space to record")
          } else {
            Label("Check shortcuts in Setup", systemImage: "keyboard").foregroundStyle(.orange)
          }
        }
        Text(model.message).foregroundStyle(model.isError ? Color.red : Color.secondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("statusMessage")
        HStack {
          Picker("Mode", selection: $model.mode) {
            ForEach(VoiceMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented).frame(maxWidth: 260, alignment: .leading).disabled(model.busy)
          Spacer()
          Button(
            model.phase == .recording
              ? "Finish recording"
              : model.pendingQuestion == nil ? "Record preview" : "Record new preview",
            systemImage: model.phase == .recording ? "stop.fill" : "mic"
          ) { model.toggle(deliver: false) }
          .buttonStyle(.borderedProminent).disabled(model.busy && model.phase != .recording)
        }
        Text(
          model.mode == .dictation
            ? "Whisper transcribes your words. Use the shortcut in a chat, document, or text field to insert them."
            : "Describe a Python script or an edit to the selected code."
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let draft = Binding($model.revision) {
        card {
          Label("Retry your Python request", systemImage: "arrow.clockwise").font(.headline)
          TextField("Edit the instruction", text: draft, axis: .vertical)
            .lineLimit(2...4).textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("pythonRevision")
          HStack {
            Button("Retry preview", systemImage: "sparkles") { model.retryPythonPreview() }
              .buttonStyle(.borderedProminent)
              .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Dismiss") { model.revision = nil }
          }
          Text(
            "Uses your current settings and refreshes any Neovim context. The previous app selection stays out of this preview."
          )
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(model.busy)
      }
      if let pending = model.pendingQuestion {
        card {
          Label("Clarify your Python request", systemImage: "questionmark.bubble").font(.headline)
          Text(pending.instruction).lineLimit(2).foregroundStyle(.secondary)
            .textSelection(.enabled)
          if let snapshot = pending.context {
            Label(
              "\(snapshot.file.isEmpty ? "Unnamed buffer" : snapshot.file) · Line \(snapshot.row)",
              systemImage: "doc.text"
            )
            .font(.system(.caption, design: .monospaced))
            .lineLimit(1).truncationMode(.middle).help(snapshot.file)
          }
          Text(pending.question).textSelection(.enabled).fixedSize(
            horizontal: false, vertical: true)
          TextField("Your answer", text: $model.answer)
            .textFieldStyle(.roundedBorder).accessibilityIdentifier("clarificationAnswer")
            .onSubmit { model.answerQuestion() }
          HStack {
            Button("Update preview", systemImage: "sparkles") { model.answerQuestion() }
              .buttonStyle(.borderedProminent)
              .disabled(model.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Record answer", systemImage: "mic") { model.recordAnswer() }
              .disabled(!model.canRecordAnswer)
              .accessibilityIdentifier("recordAnswer")
              .help("Clear the answer field to record a new answer and update the preview.")
            Button("Dismiss") { model.dismissQuestion() }
          }
          Text(
            "Type an answer or record one and choose Finish recording. Review the preview before inserting or copying it."
          )
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(model.busy)
      }
      card {
        HStack {
          Text("Destination & context").font(.headline)
          Spacer()
          Picker("Destination", selection: $model.destination) {
            ForEach(Destination.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }.labelsHidden().frame(width: 155)
        }
        let need = model.destination.contextNeed(model.settings)
        if need == .required {
          Label("VoiceCode reads the active buffer in this session.", systemImage: "text.cursor")
            .font(.callout)
        } else {
          Toggle("Include connected Neovim context", isOn: $model.settings.useContext)
            .onChange(of: model.settings.useContext) { model.settings.saveContextPreference() }
        }
        if need != .none || !model.checkedSockets.isEmpty {
          HStack(spacing: 12) {
            Label(
              model.settings.socketPath.isEmpty
                ? "No socket configured" : model.settings.socketPath,
              systemImage: "link"
            )
            .font(.system(.caption, design: .monospaced))
            .lineLimit(1).truncationMode(.middle).help(model.settings.socketPath)
            .accessibilityLabel("Configured Neovim socket \(model.settings.socketPath)")
            Spacer()
            if !model.checkedSockets.isEmpty {
              Menu("Switch session") {
                ForEach(model.checkedSockets, id: \.self) { socket in
                  Button {
                    model.switchSession(to: socket)
                  } label: {
                    if socket == model.settings.socketPath {
                      Label(socket, systemImage: "checkmark")
                    } else {
                      Text(verbatim: socket)
                    }
                  }
                }
              }
              .fixedSize()
              .accessibilityIdentifier("switchNeovimSession")
            }
          }
        }
        if need == .none {
          Text("Editor context is off for focused apps.")
            .font(.callout).foregroundStyle(.secondary)
        } else if model.connectionFailed {
          Button("Retry connection", systemImage: "arrow.clockwise") { model.checkContext() }
        } else if let context = model.context {
          Label(context.file.isEmpty ? "Unnamed buffer" : context.file, systemImage: "doc.text")
            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
          Text(context.snapshotSummary)
            .font(.caption).foregroundStyle(.secondary)
        } else {
          Text("Context is captured when recording starts. Connect a Neovim socket in Setup.")
            .font(.callout).foregroundStyle(.secondary)
        }
        if need != .none, let notice = model.contextNotice {
          Label(notice, systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if model.destination == .neovim {
          Text(
            "VoiceCode checks the buffer and cursor again before inserting text."
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      }.disabled(model.busy)
      card {
        Text("Try an instruction").font(.headline)
        TextField(
          "Create a function that returns the even numbers from a list", text: $model.input,
          axis: .vertical
        )
        .textFieldStyle(.roundedBorder).lineLimit(2...4).accessibilityIdentifier("instructionInput")
        .disabled(model.busy)
        HStack {
          Button("Generate preview", systemImage: "sparkles") { model.tryInstruction() }
            .disabled(
              model.busy || model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Button("Import audio", systemImage: "waveform.badge.plus") { model.importAudio() }
            .disabled(model.busy)
          Spacer()
          if model.shortcutsAvailable {
            Text("\(model.shortcutPreset.symbols) P switches mode").font(.caption)
              .foregroundStyle(.secondary)
              .accessibilityLabel("\(model.shortcutPreset.label) P switches mode")
          }
        }
      }
      card {
        HStack {
          Text("Latest result").font(.headline)
          Spacer()
          if model.previewTarget != nil {
            Button("Insert into Neovim", systemImage: "text.insert") { model.insertPreview() }
              .buttonStyle(.borderedProminent)
              .accessibilityIdentifier("insertPreview")
              .disabled(model.busy)
          }
          Button("Copy", systemImage: "doc.on.doc") { model.copyResult() }.disabled(
            model.busy || model.result.isEmpty)
        }
        if let target = model.previewTarget {
          let action = target.mode == "v" || target.mode == "V" ? "Replace selection" : "Insert"
          let file = target.file.isEmpty ? "Unnamed buffer" : target.file
          Label("\(action) · \(file) · Line \(target.row)", systemImage: "doc.text")
            .font(.system(.caption, design: .monospaced))
            .lineLimit(1).truncationMode(.middle).help(file)
        }
        if !model.transcript.isEmpty, model.transcript != model.result {
          Text("You said: \(model.transcript)").font(.callout).foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
        Text(
          model.result.isEmpty ? "Your transcript or Python code will appear here." : model.result
        )
        .font(.system(.body, design: .monospaced))
        .foregroundStyle(model.result.isEmpty ? .secondary : .primary)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading).textSelection(.enabled)
        .accessibilityIdentifier("latestResult")
      }
    }.padding(2)
  }

  private var setup: some View {
    VStack(alignment: .leading, spacing: 18) {
      card {
        SetupReadinessView(
          settings: model.settings, mode: model.mode, destination: model.destination)
      }
      card {
        Text("Keyboard shortcuts").font(.headline)
        Picker(
          "Record and switch mode",
          selection: Binding(
            get: { model.shortcutPreset },
            set: { model.installShortcuts($0) }
          )
        ) {
          ForEach(ShortcutPreset.allCases, id: \.self) { preset in
            Text(preset.label).tag(preset)
          }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("shortcutPreset")
        Text(
          "Add Space to record or P to change modes. Tap Space with the modifiers to toggle recording, or hold for at least 0.3 seconds and release to finish. Changes apply immediately."
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let conflict = model.shortcutConflict {
          Label(conflict.message, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
          Button("Retry \(conflict.preset.label)") { model.installShortcuts() }
        }
      }
      card {
        Text("1. Allow microphone & paste").font(.headline)
        Text(
          "Microphone access is requested on your first recording. Accessibility lets VoiceCode paste into your focused app. It never presses Return or sends a chat message."
        )
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Button("Enable Accessibility") { model.requestAccessibility() }
      }
      card {
        Text("2. Local models").font(.headline)
        PathSetting(title: "Whisper executable", value: $model.settings.whisper)
        WhisperModelSetting(value: $model.settings.model)
        setting("Ollama address", value: $model.settings.ollama)
        setting("Coding model", value: $model.settings.codingModel)
        Text(
          "Choose files with Browse or enter a path. Paths may start with ~/. Ollama is only needed for Python mode."
        )
        .font(.callout).foregroundStyle(.secondary)
      }
      card {
        Text("3. Neovim (optional)").font(.headline)
        PathSetting(title: "Neovim executable", value: $model.settings.nvim)
        setting("Neovim socket", value: $model.settings.socket)
        Text(
          "In Neovim, run :call serverstart(expand('~/.cache/nvim/voicecode.sock')) after creating ~/.cache/nvim. The connected session supplies its active file, nearby code, selection, cursor, and identifiers."
        )
        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(
          horizontal: false, vertical: true)
        Button("Check connection") { model.checkContext() }.disabled(model.busy)
        Text(
          "Checked sockets appear in Workspace until you quit. Save settings to keep the current socket for the next launch."
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Button("Save settings") {
        model.settings.save()
        model.message = "Settings saved."
        model.isError = false
      }
      .buttonStyle(.borderedProminent)
      Text(model.message).foregroundStyle(model.isError ? .red : .secondary).textSelection(.enabled)
    }.disabled(model.busy).padding(2)
  }

  private func setting(_ name: String, value: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(name).font(.caption).foregroundStyle(.secondary)
      TextField(name, text: value).textFieldStyle(.roundedBorder)
    }
  }

  private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12, content: content)
      .padding(18).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.07)))
  }
}

struct RecordingOverlay: View {
  static let size = CGSize(width: 340, height: 94)
  @ObservedObject var model: AppModel
  var body: some View {
    HStack(spacing: 14) {
      Image(systemName: "waveform").font(.title2).foregroundStyle(.indigo)
        .symbolEffect(.variableColor, isActive: model.phase == .recording)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("\(model.phase.rawValue) · \(model.recordingLabel)").font(.headline)
          Spacer(minLength: 4)
          if model.phase == .recording {
            Text(model.recordingTime).monospacedDigit()
              .foregroundStyle(
                model.seconds >= AppModel.recordingLimit - 10 ? Color.orange : .primary
              )
              .accessibilityLabel("\(model.seconds) seconds recorded")
          }
        }
        Text(model.targetName).font(.caption).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle)
        if model.phase == .recording {
          ProgressView(value: model.level).tint(.indigo).accessibilityLabel("Microphone level")
        }
      }
      if model.canCancel {
        Button(action: model.cancelOperation) { Image(systemName: "xmark.circle.fill") }
          .buttonStyle(.plain)
          .help(model.phase == .recording ? "Discard recording" : "Cancel operation")
          .accessibilityLabel(model.phase == .recording ? "Discard recording" : "Cancel operation")
      } else {
        ProgressView().controlSize(.small)
      }
    }.padding(18).frame(width: Self.size.width, height: Self.size.height)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
  }
}
