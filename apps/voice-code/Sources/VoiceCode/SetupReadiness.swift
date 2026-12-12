import AVFoundation
import ApplicationServices
import SwiftUI
import VoiceCore

@MainActor enum SetupReadiness {
  static func check(settings: Settings, mode: VoiceMode, destination: Destination) async throws
    -> [ReadinessItem]
  {
    try Task.checkCancellation()
    let whisperReady = FileReadiness.check(path: settings.whisper, requirement: .executable)
    let modelReady = FileReadiness.check(path: settings.model, requirement: .model)
    var items: [ReadinessItem] = [
      ReadinessItem(
        id: "whisper", title: "Whisper executable",
        status: whisperReady ? .ready : .attention,
        detail: whisperReady
          ? "The selected executable is readable and runnable."
          : "Choose the full path to whisper-cli, or install whisper.cpp with Homebrew."),
      ReadinessItem(
        id: "model", title: "Whisper model",
        status: modelReady ? .ready : .attention,
        detail: modelReady
          ? "The selected model file is readable and nonempty. Model loading is checked during transcription."
          : "Choose a readable, nonempty whisper.cpp .bin model file using its full path."),
    ]
    let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    items.append(
      ReadinessItem(
        id: "microphone", title: "Microphone permission",
        status: microphone == .authorized ? .ready : .attention,
        detail: microphone == .authorized
          ? "Microphone access is allowed. This check does not record audio."
          : microphone == .notDetermined
            ? "Not requested yet. Start a recording when you are ready to allow microphone access."
            : "Allow VoiceCode in System Settings > Privacy & Security > Microphone."))
    let accessibility = AXIsProcessTrusted()
    items.append(
      ReadinessItem(
        id: "accessibility", title: "Accessibility permission",
        status: accessibility ? .ready : (destination == .neovim ? .notRequired : .attention),
        detail: accessibility
          ? "Accessibility is allowed. Live paste still needs a test in your destination app."
          : destination == .neovim
            ? "Not required for direct Neovim insertion. Needed only for pasting into other apps."
            : "Use Enable Accessibility below, then allow VoiceCode in macOS System Settings."))
    items.append(
      try await OllamaReadiness.check(
        mode: mode, address: settings.ollama, model: settings.codingModel))
    try Task.checkCancellation()
    let need = ContextNeed(
      useContext: settings.useContext, neovimDestination: destination == .neovim)
    if need == .none {
      items.append(
        ReadinessItem(
          id: "neovim", title: "Neovim connection", status: .notRequired,
          detail:
            "Not requested. Enable editor context or choose the Neovim destination to check it."))
    } else if !FileReadiness.check(path: settings.nvim, requirement: .executable) {
      items.append(
        ReadinessItem(
          id: "neovim", title: "Neovim connection", status: .attention,
          detail: "Choose the full path to the Neovim executable. " + contextRequirement(need)))
    } else {
      do {
        _ = try await Neovim.capture(settings: settings)
        try Task.checkCancellation()
        items.append(
          ReadinessItem(
            id: "neovim", title: "Neovim connection", status: .ready,
            detail: "The configured session is reachable and can provide editor context."))
      } catch {
        if Task.isCancelled || error is CancellationError { throw CancellationError() }
        items.append(
          ReadinessItem(
            id: "neovim", title: "Neovim connection", status: .attention,
            detail: "Start the configured Neovim socket and open a code buffer. "
              + contextRequirement(need)))
      }
    }
    return items
  }

  private static func contextRequirement(_ need: ContextNeed) -> String {
    need == .required
      ? "This connection is required for the Neovim destination."
      : "Context is optional; focused-app dictation can continue without it."
  }
}

struct SetupReadinessView: View {
  let settings: Settings
  let mode: VoiceMode
  let destination: Destination
  @State private var items: [ReadinessItem] = []
  @State private var task: Task<Void, Never>?
  @State private var checking = false
  @State private var cancelled = false
  @State private var runID = UUID()

  private var configuration: [String] {
    [
      settings.whisper, settings.model, settings.ollama, settings.codingModel,
      settings.nvim, settings.socket, String(settings.useContext), mode.rawValue,
      destination.rawValue,
    ]
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Setup readiness").font(.headline)
        Spacer()
        if checking {
          ProgressView().controlSize(.small)
          Button("Cancel check") { task?.cancel() }
        } else {
          Button("Check setup", systemImage: "checkmark.circle") { check() }
            .accessibilityIdentifier("checkSetup")
        }
      }
      Text(
        "Checks current settings for \(mode.rawValue) and \(destination.rawValue). No permissions are requested and no audio is recorded."
      )
      .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if cancelled { Text("Setup check cancelled.").font(.callout).foregroundStyle(.secondary) }
      ForEach(items) { item in
        HStack(alignment: .top, spacing: 9) {
          Image(
            systemName: item.status == .ready
              ? "checkmark.circle.fill"
              : item.status == .attention ? "exclamationmark.circle" : "minus.circle"
          )
          .foregroundStyle(
            item.status == .ready
              ? Color.green : item.status == .attention ? Color.orange : Color.secondary)
          VStack(alignment: .leading, spacing: 3) {
            Text(item.title).font(.callout).bold()
            Text(item.detail).font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
    .onChange(of: configuration) { reset() }
    .onDisappear { reset() }
  }

  private func reset() {
    runID = UUID()
    task?.cancel()
    task = nil
    checking = false
    cancelled = false
    items = []
  }

  private func check() {
    reset()
    let thisRun = runID
    checking = true
    cancelled = false
    items = []
    task = Task {
      do {
        let result = try await SetupReadiness.check(
          settings: settings, mode: mode, destination: destination)
        try Task.checkCancellation()
        guard runID == thisRun else { return }
        items = result
      } catch {
        guard runID == thisRun else { return }
        cancelled = true
      }
      checking = false
      task = nil
    }
  }
}
