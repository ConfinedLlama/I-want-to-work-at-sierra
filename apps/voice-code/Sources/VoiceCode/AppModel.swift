import AVFoundation
import AppKit
import Carbon
import SwiftUI
import VoiceCore

enum Phase: String {
  case ready = "Ready"
  case choosingAudio = "Choosing audio"
  case preparing = "Preparing"
  case preparingRecording = "Starting microphone"
  case recording = "Listening"
  case transcribing = "Transcribing"
  case generating = "Writing Python"
  case delivering = "Inserting"
  case cancelling = "Cancelling"
}
enum Destination: String, CaseIterable {
  case focusedApp = "Focused app"
  case neovim = "Neovim"

  func contextNeed(_ settings: Settings) -> ContextNeed {
    ContextNeed(useContext: settings.useContext, neovimDestination: self == .neovim)
  }
}

// Speak only fixed status messages, never source text, app or file names, or a transcript.
enum VoiceNotice: String {
  case transcribing = "Transcribing."
  case preview = "Preview ready to copy."
  case clarify = "Python needs a detail. Answer in VoiceCode."
  case edit = "Python generation failed. Revise your request in VoiceCode."
  case inserted = "Inserted into Neovim."
  case pasteSent = "Paste shortcut sent."
  case copyInstead = "Could not insert. Copy the result from VoiceCode."
  case cancelled = "Cancelled."
  case failed = "Check VoiceCode for an error."
}

@MainActor final class AppModel: ObservableObject {
  @Published var mode: VoiceMode = .dictation
  @Published var destination: Destination = .focusedApp {
    didSet {
      if oldValue != destination {
        if previewTarget != nil && !busy && !isError {
          message = "Destination changed. The previous result is available to copy."
        }
        previewTarget = nil
        clearUnusedConnectionError()
      }
    }
  }
  @Published var phase: Phase = .ready
  @Published var settings = Settings.load() {
    didSet {
      if oldValue.useContext != settings.useContext { clearUnusedConnectionError() }
      guard oldValue.socket != settings.socket || oldValue.nvim != settings.nvim else { return }
      previewTarget = nil
      context = nil
      contextNotice = nil
      if !busy {
        isError = false
        message = "Neovim settings changed. Check the connection to see the active file."
      }
    }
  }
  @Published var transcript = ""
  @Published private(set) var result = ""
  @Published private(set) var previewTarget: EditorContext?
  @Published var message = "Tap the recording shortcut in a text field, or hold it while you speak."
  @Published private(set) var shortcutPreset: ShortcutPreset
  @Published private(set) var shortcutConflict: ShortcutConflict?
  @Published private(set) var shortcutsAvailable = false
  @Published var isError = false {
    didSet { connectionFailed = false }
  }
  private(set) var connectionFailed = false
  @Published var context: EditorContext?
  @Published var contextNotice: String?
  @Published private(set) var checkedSockets: [String] = []
  @Published var input = ""
  @Published var revision: String?
  @Published private(set) var pendingQuestion: PythonQuestion?
  @Published var answer = ""
  @Published var seconds = 0
  @Published var level: Float = 0
  @Published var targetName = ""
  private let recorder: any RecordingDevice
  private let announce: @MainActor (VoiceNotice) -> Void
  private let presentOverlay: @MainActor (AppModel) -> Void
  static let recordingLimit = 120
  private let recordingClock: @MainActor () -> ContinuousClock.Instant
  private let shortcutClock: @MainActor () -> TimeInterval
  private var listeningSince: TimeInterval = 0
  private var meter: Task<Void, Never>?
  private var pressedKeys: Set<ShortcutKey> = []
  private var holdStartedAt: TimeInterval?
  private var target: PasteTarget?
  private var capturedSettings: Settings?
  private var capturedMode: VoiceMode = .dictation
  private var capturedDestination: Destination = .focusedApp
  private enum RecordingPurpose { case insert, preview, answer }
  private var recordingPurpose: RecordingPurpose = .preview
  var recordingLabel: String {
    recordingPurpose == .answer ? "Answer" : capturedMode.rawValue
  }
  private var overlay: NSPanel?
  private var operation: Task<Void, Never>?
  private let captureTarget: @MainActor () -> PasteTarget?
  private let shortcutInstaller: any ShortcutInstalling
  private let shortcutDefaults: UserDefaults
  init(
    captureTarget: @escaping @MainActor () -> PasteTarget? = PasteTarget.capture,
    recorder: any RecordingDevice = Recorder(),
    recordingClock: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
    shortcutClock: @escaping @MainActor () -> TimeInterval = { GetCurrentEventTime() },
    shortcutInstaller: any ShortcutInstalling = GlobalShortcuts.shared,
    shortcutDefaults: UserDefaults = .standard,
    announce: @escaping @MainActor (VoiceNotice) -> Void = { _ in },
    presentOverlay: @escaping @MainActor (AppModel) -> Void = { $0.showOverlay() }
  ) {
    self.announce = announce
    self.shortcutInstaller = shortcutInstaller
    self.shortcutDefaults = shortcutDefaults
    shortcutPreset = ShortcutPreset.saved(in: shortcutDefaults)
    self.recorder = recorder
    self.recordingClock = recordingClock
    self.shortcutClock = shortcutClock
    self.presentOverlay = presentOverlay
    self.captureTarget = captureTarget
  }
  var busy: Bool { phase != .ready }
  var statusTitle: String {
    if busy { return phase.rawValue }
    if isError { return connectionFailed ? "Check Neovim" : "Needs attention" }
    return pendingQuestion == nil ? phase.rawValue : "Answer needed"
  }

  private func clearUnusedConnectionError() {
    guard !busy, connectionFailed, destination.contextNeed(settings) == .none else { return }
    isError = false
    message = "Ready for focused apps without Neovim context."
  }
  var recordingTime: String {
    String(format: "%d:%02d", seconds / 60, seconds % 60)
  }
  var canCancel: Bool {
    busy && phase != .choosingAudio && phase != .delivering && phase != .cancelling
  }

  func installShortcuts(_ choice: ShortcutPreset? = nil) {
    guard !busy else { return }
    // Keep the picker on the working pair while retrying the last rejected pair.
    let preset = choice ?? shortcutConflict?.preset ?? shortcutPreset
    do {
      try shortcutInstaller.install(preset) { [weak self] key, down, time in
        self?.shortcut(key, down: down, time: time)
      }
      if preset != shortcutPreset {
        pressedKeys.removeAll()
        holdStartedAt = nil
        shortcutPreset = preset
        shortcutDefaults.set(preset.rawValue, forKey: "shortcutPreset")
      }
      shortcutsAvailable = true
      shortcutConflict = nil
    } catch {
      shortcutConflict = ShortcutConflict(preset: preset, message: error.localizedDescription)
    }
  }

  func shortcut(_ key: ShortcutKey, down: Bool, time: TimeInterval) {
    if !down {
      guard pressedKeys.remove(key) != nil, key == .record else { return }
      let start = holdStartedAt
      holdStartedAt = nil
      guard let start, time >= start + 0.3 else { return }
      if phase == .recording || phase == .preparingRecording { toggleFromShortcut(at: time) }
      return
    }
    guard pressedKeys.insert(key).inserted else { return }
    switch key {
    case .mode:
      if !busy { mode = mode == .dictation ? .python : .dictation }
    case .record:
      let starting = !busy
      toggleFromShortcut(at: time)
      if starting { holdStartedAt = time }
    }
  }

  private func toggleFromShortcut(at time: TimeInterval) {
    // Microphone startup can block dispatch of a release or second tap.
    // Compare Carbon timestamps so a queued stop cannot submit a late clip.
    if phase == .recording && time < listeningSince {
      cancelOperation()
    } else {
      toggle()
    }
  }

  func toggle(deliver: Bool = true) {
    // Only the shortcut that began this recording can finish it on release.
    holdStartedAt = nil
    if phase == .recording {
      finishRecording()
      return
    }
    if phase == .preparingRecording {
      cancelOperation()
      return
    }
    startRecording(deliver ? .insert : .preview)
  }

  var canRecordAnswer: Bool {
    !busy && pendingQuestion != nil
      && answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func recordAnswer() {
    guard canRecordAnswer else { return }
    holdStartedAt = nil
    startRecording(.answer)
  }

  private func startRecording(_ purpose: RecordingPurpose) {
    guard !busy else { return }
    recordingPurpose = purpose
    target = purpose == .insert && destination == .focusedApp ? captureTarget() : nil
    if purpose == .answer {
      targetName = "Python answer · Preview only"
    } else if purpose == .insert && destination == .neovim {
      targetName = "Connected Neovim"
    } else {
      targetName = target?.app.localizedName ?? "Preview only"
    }
    capturedSettings = settings
    capturedMode = mode
    capturedDestination = destination
    if purpose != .answer {
      context = nil
      contextNotice = nil
    }
    phase = .preparingRecording
    isError = false
    message =
      purpose == .answer
      ? "Preparing to record your answer..." : "Preparing microphone and context..."
    let currentSettings = settings
    operation = Task { [self] in
      do {
        try target?.validateSelection(for: capturedMode)
        if purpose != .answer {
          try await loadContext(settings: currentSettings, destination: capturedDestination)
        }
        if purpose == .insert, capturedDestination == .neovim, let context {
          let file =
            context.file.isEmpty
            ? "Unnamed buffer" : URL(fileURLWithPath: context.file).lastPathComponent
          targetName = "Neovim · \(file) · Line \(context.row)"
        }
        try await recorder.start(limit: TimeInterval(Self.recordingLimit))
        try Task.checkCancellation()
        listeningSince = shortcutClock()
        phase = .recording
        seconds = 0
        level = 0
        let started = recordingClock()
        if purpose == .answer {
          message = "Listening for your answer. Finish recording to update the preview."
        } else {
          message =
            contextNotice == nil
            ? "Listening. Release a hold or tap the shortcut again to finish."
            : "Listening without Neovim context. Release a hold or tap again to finish."
        }
        presentOverlay(self)
        meter = Task { [weak self] in
          while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard !Task.isCancelled, let self, self.phase == .recording else { return }
            self.updateMeter(since: started)
            if self.phase != .recording { return }
          }
        }
        operation = nil
      } catch {
        target = nil
        recorder.cleanup()
        operation = nil
        fail(error)
      }
    }
  }

  private func updateMeter(since started: ContinuousClock.Instant) {
    level = recorder.level
    let elapsed = Int(started.duration(to: recordingClock()).components.seconds)
    seconds = min(Self.recordingLimit, max(0, elapsed))
    if seconds == Self.recordingLimit || !recorder.isRecording {
      // The meter is finishing itself. Cancelling this task would misreport
      // a device failure as a user cancellation.
      meter = nil
      finishRecording()
    }
  }

  func cancelOperation() {
    guard canCancel else { return }
    if phase == .recording {
      meter?.cancel()
      meter = nil
      target = nil
      recorder.cleanup()
      phase = .ready
      overlay?.orderOut(nil)
      message = "Recording discarded."
      announce(.cancelled)
      return
    }
    phase = .cancelling
    message = "Cancelling and cleaning up..."
    operation?.cancel()
  }

  private func finishRecording() {
    meter?.cancel()
    meter = nil
    guard let settings = capturedSettings else { return }
    do {
      guard recorder.isRecording || recorder.reachedLimit else {
        throw VoiceError.message(
          "The microphone stopped unexpectedly. Check your input device and record again. Nothing was inserted."
        )
      }
      let audio = try recorder.stop()
      phase = .transcribing
      // A spoken cue before the recorder stops can be transcribed as part of the request.
      announce(.transcribing)
      message = "Transcribing locally with Whisper..."
      operation = Task {
        defer {
          target = nil
          recorder.cleanup()
          operation = nil
          phase = .ready
          overlay?.orderOut(nil)
        }
        do {
          let hints = recordingPurpose == .answer ? pendingQuestion?.context : context
          let text = try await Models.transcribe(audio: audio, settings: settings, context: hints)
          try Task.checkCancellation()
          if recordingPurpose == .answer {
            answer = text
            if let original = pendingQuestion, let reply = checkedAnswer() {
              try await updatePreview(original, with: reply)
            }
            return
          }
          beginRequest(text)
          try await generateAndDeliver(settings: settings, deliver: recordingPurpose == .insert)
        } catch { fail(error) }
      }
    } catch {
      target = nil
      recorder.cleanup()
      fail(error)
    }
  }

  // An interrupted recording or failed import has no replacement for the user's draft.
  private func beginRequest(_ text: String) {
    clearQuestion()
    previewTarget = nil
    transcript = text
    result = ""
  }

  func tryInstruction() {
    previewInstruction(input, mode: mode)
  }

  func retryPythonPreview() {
    guard let revision else { return }
    previewInstruction(revision, mode: .python, retry: true)
  }

  private func previewInstruction(_ input: String, mode: VoiceMode, retry: Bool = false) {
    guard !busy, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    beginRequest(input)
    capturedMode = mode
    capturedDestination = destination
    target = nil
    targetName = "Preview only"
    context = nil
    contextNotice = nil
    phase = .preparing
    isError = false
    let currentSettings = settings
    operation = Task {
      defer {
        operation = nil
        phase = .ready
      }
      do {
        try await loadContext(settings: currentSettings, destination: capturedDestination)
        try await generateAndDeliver(settings: currentSettings, deliver: false)
      } catch {
        if retry { revision = input }
        fail(error)
      }
    }
  }

  func importAudio(
    choose: @MainActor (@escaping @MainActor (URL?) -> Void) -> Void = AppModel.chooseAudio
  ) {
    guard !busy else { return }
    // The picker owns cancellation. Keep global shortcuts idle until the choice is final.
    phase = .choosingAudio
    choose { [weak self] source in
      guard let self, self.phase == .choosingAudio else { return }
      guard let source, source.isFileURL else {
        self.phase = .ready
        return
      }
      self.previewAudio(source)
    }
  }

  private static func chooseAudio(completion: @escaping @MainActor (URL?) -> Void) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio]
    panel.title = "Choose audio for a preview"
    panel.prompt = "Preview"
    panel.begin { response in completion(response == .OK ? panel.url : nil) }
  }

  private func previewAudio(_ source: URL) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    capturedMode = mode
    capturedDestination = destination
    target = nil
    targetName = "Preview only"
    context = nil
    contextNotice = nil
    isError = false
    phase = .transcribing
    announce(.transcribing)
    message = "Transcribing imported audio locally with Whisper..."
    let currentSettings = settings
    operation = Task {
      defer {
        try? FileManager.default.removeItem(at: folder)
        operation = nil
        phase = .ready
      }
      do {
        try FileManager.default.createDirectory(
          at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let wav = folder.appendingPathComponent("input.wav")
        do {
          _ = try await ShellFreeProcess.run(
            executable: "/usr/bin/afconvert",
            arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", source.path, wav.path])
        } catch {
          try Task.checkCancellation()
          throw VoiceError.message(
            "Could not convert the selected audio. Choose a readable recording or export it as WAV and try again."
          )
        }
        try await loadContext(settings: currentSettings, destination: capturedDestination)
        let text = try await Models.transcribe(
          audio: wav, settings: currentSettings, context: context)
        try Task.checkCancellation()
        beginRequest(text)
        try await generateAndDeliver(settings: currentSettings, deliver: false)
      } catch { fail(error) }
    }
  }

  private func loadContext(settings: Settings, destination: Destination) async throws {
    let outcome = try await ContextLoader.load(destination.contextNeed(settings)) {
      try await Neovim.capture(settings: settings)
    }
    context = outcome.context
    contextNotice = outcome.notice
  }

  private func generateAndDeliver(settings: Settings, deliver: Bool) async throws {
    let snapshotMode = capturedMode
    let snapshotDestination = capturedDestination
    let snapshotContext = context
    let snapshotTarget = target
    let placement: PythonPlacement =
      snapshotDestination == .neovim
      ? snapshotContext.map(PythonPlacement.init(neovim:)) ?? .standalone : .standalone
    let output = try await PipelineCoordinator.run(
      transcript: transcript, mode: snapshotMode, intent: deliver ? .insert : .preview,
      generate: { instruction in
        self.phase = .generating
        self.message = "Turning your instruction into Python..."
        do {
          return try await Models.code(
            instruction: instruction, settings: settings, context: snapshotContext,
            selectedText: snapshotTarget?.selectedText ?? "", placement: placement)
        } catch {
          // Keep only the instruction for manual recovery. A retry takes fresh context
          // and has no authority to write to the original app or Neovim session.
          if !Task.isCancelled && !(error is CancellationError) { self.revision = instruction }
          throw error
        }
      },
      deliver: { text in
        self.result = text
        self.phase = .delivering
        if snapshotDestination == .neovim, let snapshotContext {
          try await self.insertInNeovim(text, context: snapshotContext, settings: settings)
        } else if let snapshotTarget {
          if let refusal = snapshotTarget.refusal { throw VoiceError.message(refusal.rawValue) }
          try await snapshotTarget.paste(text, mode: snapshotMode)
          self.message =
            "Paste sent to \(snapshotTarget.app.localizedName ?? "your app"). Result is also available here."
          self.announce(.pasteSent)
        } else {
          self.message = "Result ready. Use the shortcut from another app to paste there."
          self.announce(.preview)
        }
      })
    result = output.text
    if let clarification = output.clarification {
      pendingQuestion = PythonQuestion(
        instruction: transcript, settings: settings, context: snapshotContext,
        selectedText: snapshotTarget?.selectedText ?? "", question: clarification,
        placement: placement, destination: snapshotDestination)
      message = "Answer the question in VoiceCode to preview your Python."
      announce(.clarify)
    } else if !deliver {
      finishPreview(context: snapshotContext, requested: settings, destination: snapshotDestination)
    }
  }

  private func finishPreview(
    context: EditorContext?, requested: Settings, destination original: Destination
  ) {
    // Focused-app previews may also include Neovim hints. Only an explicit
    // Neovim destination has been checked against that buffer for insertion.
    if original == .neovim, destination == .neovim, requested.socketPath == settings.socketPath,
      requested.neovimPath == settings.neovimPath, let context, context.sessionID != nil,
      ["n", "i", "v", "V"].contains(context.mode)
    {
      previewTarget = context
    }
    message =
      previewTarget == nil
      ? "Ready to copy. Preview does not insert text."
      : "Ready to copy or insert into Neovim. Review the result below."
    announce(.preview)
  }

  private func insertInNeovim(_ text: String, context: EditorContext, settings: Settings)
    async throws
  {
    try await Neovim.insert(text, context: context, settings: settings)
    message = "Inserted into Neovim. Undo with u."
    announce(.inserted)
  }

  func insertPreview() {
    guard !busy, destination == .neovim, let previewTarget, !result.isEmpty else { return }
    // Consume the original snapshot before dispatch. A repeated click or a
    // timeout must never retarget a fresh capture or insert the same text twice.
    self.previewTarget = nil
    phase = .delivering
    isError = false
    message = "Checking the original Neovim target..."
    operation = Task { [settings, result] in
      defer {
        operation = nil
        phase = .ready
      }
      do {
        try await insertInNeovim(result, context: previewTarget, settings: settings)
      } catch { fail(error) }
    }
  }

  private func clearQuestion() {
    revision = nil
    pendingQuestion = nil
    answer = ""
  }

  func dismissQuestion() {
    guard !busy else { return }
    clearQuestion()
    message = "Question dismissed. Nothing was inserted."
    isError = false
  }

  private func checkedAnswer() -> String? {
    let reply = answer.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !reply.isEmpty else { return nil }
    guard reply.utf8.count <= 2048 else {
      message = "Shorten your answer to 2,048 bytes or fewer."
      isError = true
      return nil
    }
    return reply
  }

  func answerQuestion() {
    guard !busy, let original = pendingQuestion, let reply = checkedAnswer() else { return }
    phase = .generating
    operation = Task {
      defer {
        operation = nil
        phase = .ready
      }
      do { try await updatePreview(original, with: reply) } catch { fail(error) }
    }
  }

  private func updatePreview(_ original: PythonQuestion, with reply: String) async throws {
    try Task.checkCancellation()
    phase = .generating
    message = "Updating the Python preview..."
    isError = false
    // An answer only builds a preview. Insertion requires a separate action.
    var next = original
    let output = try await next.respond(reply)
    try Task.checkCancellation()
    // The pending question keeps its original snapshot. A later connection
    // check may already be showing a different session in the workspace.
    transcript = original.instruction
    targetName = "Preview only"
    clearQuestion()
    if output.clarification.isEmpty {
      result = output.code
      finishPreview(
        context: original.context, requested: original.settings, destination: original.destination)
    } else if next.history.count < 3 {
      pendingQuestion = next
      message = "One more detail is needed."
      announce(.clarify)
    } else {
      message = "The model still needs more detail. Try a new instruction with the exact names."
      isError = true
      announce(.failed)
    }
  }

  func copyResult() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(result, forType: .string)
    message = "Copied to clipboard."
    isError = false
  }

  func requestAccessibility() {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
  }

  func switchSession(to socket: String) {
    guard !busy, checkedSockets.contains(socket) else { return }
    settings.socket = socket
    checkContext()
  }

  func checkContext() {
    guard !busy else { return }
    let requested = settings
    context = nil
    contextNotice = nil
    isError = false
    message = "Checking the Neovim connection..."
    phase = .preparing
    operation = Task {
      defer {
        operation = nil
        phase = .ready
      }
      do {
        let snapshot = try await Neovim.capture(settings: requested)
        try Task.checkCancellation()
        guard settings.socket == requested.socket && settings.nvim == requested.nvim else {
          throw VoiceError.message("Neovim settings changed. Check the connection again.")
        }
        context = snapshot
        // Only remember explicitly checked addresses for this app launch.
        // A path can be reused by a new process, so never cache its buffer.
        let socket = requested.socketPath
        checkedSockets = [socket] + checkedSockets.filter { $0 != socket }.prefix(7)
        message = "Connected to \(snapshot.file.isEmpty ? "an unnamed buffer" : snapshot.file)."
        isError = false
      } catch {
        context = nil
        fail(error)
      }
    }
  }

  private func fail(_ error: Error) {
    let cancelled = error is CancellationError || Task.isCancelled
    message = cancelled ? "Cancelled. Nothing was inserted." : error.localizedDescription
    isError = !cancelled
    connectionFailed = !cancelled && error is NeovimConnectionFailure
    if cancelled {
      announce(.cancelled)
    } else if phase == .delivering && !result.isEmpty {
      announce(.copyInstead)
    } else if revision != nil && phase == .generating {
      announce(.edit)
    } else {
      announce(.failed)
    }
    phase = .ready
    overlay?.orderOut(nil)
  }

  private func showOverlay() {
    if overlay == nil {
      let panel = NSPanel(
        contentRect: NSRect(origin: .zero, size: RecordingOverlay.size),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.level = .floating
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = true
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      panel.contentView = NSHostingView(rootView: RecordingOverlay(model: self))
      overlay = panel
    }
    if let screen = NSScreen.main {
      overlay?.setFrameOrigin(
        NSPoint(
          x: screen.visibleFrame.midX - RecordingOverlay.size.width / 2,
          y: screen.visibleFrame.minY + 36))
    }
    overlay?.orderFrontRegardless()
  }
}
