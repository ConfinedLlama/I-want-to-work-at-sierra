import AVFoundation
import AppKit
import Carbon
import SwiftUI
import VoiceCore

enum Phase: String {
  case ready = "Ready"
  case preparing = "Preparing"
  case recording = "Listening"
  case transcribing = "Transcribing"
  case generating = "Writing Python"
  case delivering = "Inserting"
  case cancelling = "Cancelling"
}
enum Destination: String, CaseIterable {
  case focusedApp = "Focused app"
  case neovim = "Neovim"
}

@MainActor final class AppModel: ObservableObject {
  @Published var mode: VoiceMode = .dictation
  @Published var destination: Destination = .focusedApp
  @Published var phase: Phase = .ready
  @Published var settings = Settings.load()
  @Published var transcript = ""
  @Published var result = ""
  @Published var message = "Press Control + Option + Space in any text field."
  @Published var isError = false
  @Published var context: EditorContext?
  @Published var contextNotice: String?
  @Published var input = ""
  @Published var seconds = 0
  @Published var level: Float = 0
  @Published var targetName = ""
  private let recorder = Recorder()
  private var timer: Timer?
  private var hotKeys: [EventHotKeyRef] = []
  private var handler: EventHandlerRef?
  private var target: PasteTarget?
  private var capturedSettings: Settings?
  private var capturedMode: VoiceMode = .dictation
  private var capturedDestination: Destination = .focusedApp
  private var stopAfterPrepare = false
  private var shouldDeliver = true
  private var overlay: NSPanel?
  private var operation: Task<Void, Never>?
  private let captureTarget: @MainActor () -> PasteTarget?
  init(captureTarget: @escaping @MainActor () -> PasteTarget? = PasteTarget.capture) {
    self.captureTarget = captureTarget
  }
  var busy: Bool { phase != .ready }
  var canCancel: Bool { busy && phase != .delivering && phase != .cancelling }

  func installShortcuts() {
    let pointer = Unmanaged.passUnretained(self).toOpaque()
    var event = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, pointer in
        guard let pointer, let event else { return noErr }
        var identifier = EventHotKeyID()
        GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &identifier)
        let id = identifier.id
        let model = Unmanaged<AppModel>.fromOpaque(pointer).takeUnretainedValue()
        Task { @MainActor in
          if id == 1 { model.toggle() }
          if id == 2, !model.busy { model.mode = model.mode == .dictation ? .python : .dictation }
        }
        return noErr
      }, 1, &event, pointer, &handler)
    guard status == noErr else {
      fail(VoiceError.message("Could not register keyboard shortcuts."))
      return
    }
    for (id, key) in [(UInt32(1), UInt32(kVK_Space)), (UInt32(2), UInt32(kVK_ANSI_P))] {
      var ref: EventHotKeyRef?
      let result = RegisterEventHotKey(
        key, UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x564F_4943, id: id),
        GetApplicationEventTarget(), 0, &ref)
      if result == noErr, let ref {
        hotKeys.append(ref)
      } else {
        fail(
          VoiceError.message(
            "Control + Option shortcut is already in use. Quit the conflicting app and reopen VoiceCode."
          ))
      }
    }
  }

  func toggle(deliver: Bool = true) {
    if phase == .recording {
      finishRecording()
      return
    }
    if phase == .preparing {
      stopAfterPrepare = true
      return
    }
    guard !busy else { return }
    target = deliver && destination == .focusedApp ? captureTarget() : nil
    if deliver && destination == .neovim {
      targetName = "Connected Neovim"
    } else {
      targetName = target?.app.localizedName ?? "Preview only"
    }
    capturedSettings = settings
    capturedMode = mode
    capturedDestination = destination
    shouldDeliver = deliver
    stopAfterPrepare = false
    context = nil
    contextNotice = nil
    transcript = ""
    result = ""
    phase = .preparing
    isError = false
    message = "Preparing microphone and context..."
    let currentSettings = settings
    operation = Task { [self] in
      do {
        try await loadContext(settings: currentSettings, destination: capturedDestination)
        try await recorder.start()
        phase = .recording
        seconds = 0
        ticks = 0
        message =
          contextNotice == nil
          ? "Listening. Press the shortcut again to finish."
          : "Listening without Neovim context. Press the shortcut again to finish."
        showOverlay()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
          Task { @MainActor in self?.tick() }
        }
        operation = nil
        if stopAfterPrepare { finishRecording() }
      } catch {
        target = nil
        recorder.cleanup()
        operation = nil
        fail(error)
      }
    }
  }

  private var ticks = 0
  private func tick() {
    guard phase == .recording else { return }
    ticks += 1
    level = recorder.level
    if ticks % 10 == 0 { seconds += 1 }
    if seconds >= 120 { finishRecording() }
  }

  func cancelOperation() {
    guard canCancel else { return }
    if phase == .recording {
      timer?.invalidate()
      target = nil
      recorder.cleanup()
      phase = .ready
      overlay?.orderOut(nil)
      message = "Recording discarded."
      return
    }
    phase = .cancelling
    message = "Cancelling and cleaning up..."
    operation?.cancel()
  }

  private func finishRecording() {
    timer?.invalidate()
    guard let settings = capturedSettings else { return }
    do {
      let audio = try recorder.stop()
      phase = .transcribing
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
          transcript = try await Models.transcribe(
            audio: audio, settings: settings, context: context)
          try await generateAndDeliver(settings: settings, deliver: shouldDeliver)
        } catch { fail(error) }
      }
    } catch {
      target = nil
      fail(error)
      recorder.cleanup()
    }
  }

  func tryInstruction() {
    guard !busy, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    capturedMode = mode
    capturedDestination = destination
    target = nil
    targetName = "Preview only"
    transcript = input
    result = ""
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
      } catch { fail(error) }
    }
  }

  func importAudio() {
    guard !busy else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio]
    guard panel.runModal() == .OK, let source = panel.url else { return }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    capturedMode = mode
    capturedDestination = destination
    target = nil
    targetName = "Preview only"
    result = ""
    transcript = ""
    context = nil
    contextNotice = nil
    isError = false
    phase = .transcribing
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
        _ = try await ShellFreeProcess.run(
          executable: "/usr/bin/afconvert",
          arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", source.path, wav.path])
        try await loadContext(settings: currentSettings, destination: capturedDestination)
        transcript = try await Models.transcribe(
          audio: wav, settings: currentSettings, context: context)
        try await generateAndDeliver(settings: currentSettings, deliver: false)
      } catch { fail(error) }
    }
  }

  private func loadContext(settings: Settings, destination: Destination) async throws {
    let outcome = try await ContextLoader.load(
      ContextNeed(useContext: settings.useContext, neovimDestination: destination == .neovim)
    ) { try await Neovim.capture(settings: settings) }
    context = outcome.context
    contextNotice = outcome.notice
  }

  private func generateAndDeliver(settings: Settings, deliver: Bool) async throws {
    let snapshotMode = capturedMode
    let snapshotDestination = capturedDestination
    let snapshotContext = context
    let snapshotTarget = target
    let output = try await PipelineCoordinator.run(
      transcript: transcript, mode: snapshotMode, intent: deliver ? .insert : .preview,
      generate: { instruction in
        self.phase = .generating
        self.message = "Turning your instruction into Python..."
        return try await Models.code(
          instruction: instruction, settings: settings, context: snapshotContext,
          selectedText: snapshotTarget?.selectedText ?? "")
      },
      deliver: { text in
        self.result = text
        self.phase = .delivering
        if snapshotDestination == .neovim, let snapshotContext {
          try await Neovim.insert(text, context: snapshotContext, settings: settings)
          self.message = "Inserted into Neovim. Undo with u."
        } else if let snapshotTarget {
          if let refusal = snapshotTarget.refusal { throw VoiceError.message(refusal.rawValue) }
          try await snapshotTarget.paste(text)
          self.message =
            "Paste sent to \(snapshotTarget.app.localizedName ?? "your app"). Result is also available here."
        } else {
          self.message = "Result ready. Use the shortcut from another app to paste there."
        }
      })
    result = output.text
    if let clarification = output.clarification {
      message = clarification
    } else if !deliver {
      message = "Ready to copy. Preview does not insert text."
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

  func checkContext() {
    guard !busy else { return }
    phase = .preparing
    operation = Task {
      defer {
        operation = nil
        phase = .ready
      }
      do {
        let snapshot = try await Neovim.capture(settings: settings)
        try Task.checkCancellation()
        context = snapshot
        contextNotice = nil
        message =
          "Connected to \(context?.file.isEmpty == false ? context!.file : "an unnamed buffer")."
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
    phase = .ready
    overlay?.orderOut(nil)
  }

  private func showOverlay() {
    if overlay == nil {
      let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 80),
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
        NSPoint(x: screen.visibleFrame.midX - 150, y: screen.visibleFrame.minY + 36))
    }
    overlay?.orderFrontRegardless()
  }
}
