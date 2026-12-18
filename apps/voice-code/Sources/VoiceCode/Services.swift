import AVFoundation
import AppKit
import ApplicationServices
import VoiceCore

struct Settings: Sendable {
  var whisper: String
  var model: String
  var ollama: String
  var codingModel: String
  var nvim: String
  var socket: String
  var useContext: Bool

  var whisperPath: String { ConfiguredPath.resolve(whisper) }
  var modelPath: String { ConfiguredPath.resolve(model) }
  var neovimPath: String { ConfiguredPath.resolve(nvim) }
  var socketPath: String { ConfiguredPath.resolve(socket) }

  @MainActor static func load(
    defaults: UserDefaults = .standard, installation: LocalInstallation = LocalInstallation()
  ) -> Settings {
    let home = installation.home.path
    return Settings(
      whisper: defaults.string(forKey: "whisper") ?? installation.executable("whisper-cli"),
      model: defaults.string(forKey: "model") ?? installation.defaultModelPath,
      ollama: defaults.string(forKey: "ollama") ?? "http://127.0.0.1:11434",
      codingModel: defaults.string(forKey: "codingModel") ?? "qwen2.5-coder:7b",
      nvim: defaults.string(forKey: "nvim") ?? installation.executable("nvim"),
      socket: defaults.string(forKey: "socket") ?? home + "/.cache/nvim/voicecode.sock",
      useContext: defaults.bool(forKey: "useContext")
    )
  }

  @MainActor func save() {
    let defaults = UserDefaults.standard
    for (key, value) in [
      ("whisper", whisper), ("model", model), ("ollama", ollama), ("codingModel", codingModel),
      ("nvim", nvim), ("socket", socket),
    ] {
      defaults.set(value, forKey: key)
    }
    saveContextPreference(in: defaults)
  }

  @MainActor func saveContextPreference(in defaults: UserDefaults = .standard) {
    defaults.set(useContext, forKey: "useContext")
  }
}

enum Models {
  static func transcribe(audio: URL, settings: Settings, context: EditorContext?) async throws
    -> String
  {
    guard FileManager.default.isExecutableFile(atPath: settings.whisperPath) else {
      throw VoiceError.message(
        "Whisper is missing. Install with brew install whisper.cpp, then set its executable path in Settings."
      )
    }
    guard FileManager.default.fileExists(atPath: settings.modelPath) else {
      throw VoiceError.message(
        "Choose a whisper.cpp .bin model in Settings. See the setup guide for the download command."
      )
    }
    return try await SpeechInput.transcribe(audio: audio) { offset, duration in
      let output = audio.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).path
      defer { try? FileManager.default.removeItem(atPath: output + ".txt") }
      var args = [
        "-m", settings.modelPath, "-f", audio.path, "-otxt", "-of", output, "-np", "-l", "auto",
      ]
      if offset > 0 { args += ["-ot", String(offset)] }
      if let duration { args += ["-d", String(duration)] }
      if let context, let prompt = SpeechInput.whisperPrompt(identifiers: context.identifiers) {
        args += ["--prompt", prompt]
      }
      _ = try await ShellFreeProcess.run(
        executable: settings.whisperPath, arguments: args, timeout: 180)
      return try String(contentsOfFile: output + ".txt", encoding: .utf8)
    }
  }

  static func code(
    instruction: String, settings: Settings, context: EditorContext?, selectedText: String,
    clarifications: [ClarificationTurn] = [], placement: PythonPlacement = .standalone
  ) async throws -> CodeReply {
    try Task.checkCancellation()
    if clarifications.isEmpty,
      let question = CodeReply.variableQuestion(
        instruction: instruction, context: context, selectedText: selectedText)
    {
      return question
    }
    if clarifications.count <= 1,
      let update = CodeReply.counterUpdate(
        instruction: instruction, context: context, selectedText: selectedText,
        clarification: clarifications.first)
    {
      try await PythonSyntax.validate(update.code, placement: placement)
      return update
    }
    var request = URLRequest(url: try LocalEndpoint.chatURL(settings.ollama))
    request.httpMethod = "POST"
    request.timeoutInterval = 180
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let user = try CodingPrompt.user(
      instruction: instruction, context: context, selectedText: selectedText,
      clarifications: clarifications)
    // Keep the structured response code-first. With a question-first schema the
    // local model often asks for examples instead of writing a requested function.
    request.httpBody = try JSONSerialization.data(
      withJSONObject: [
        "model": settings.codingModel,
        "stream": false,
        "messages": [
          ["role": "system", "content": CodingPrompt.system], ["role": "user", "content": user],
        ],
        "format": [
          "type": "object",
          "properties": ["code": ["type": "string"], "question": ["type": "string"]],
          "required": ["code", "question"], "additionalProperties": false,
        ],
        "options": ["temperature": 0, "num_ctx": 16384],
      ], options: [.sortedKeys])
    let session = LocalEndpoint.session(timeout: 190)
    defer { session.invalidateAndCancel() }
    let (data, response): (Data, URLResponse)
    do { (data, response) = try await session.data(for: request) } catch {
      try Task.checkCancellation()
      throw VoiceError.message(
        "Cannot reach the local coding model. Run ollama serve, then ollama pull \(settings.codingModel). \(error.localizedDescription)"
      )
    }
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw VoiceError.message(
        "Ollama could not generate code. Check the local address and that \(settings.codingModel) is installed."
      )
    }
    struct Response: Decodable {
      struct Message: Decodable { let content: String }
      let message: Message
      let done: Bool?
      let doneReason: String?
    }
    let reply: CodeReply
    do {
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      let responseBody = try decoder.decode(Response.self, from: data)
      // A complete JSON value can still be the first part of a longer answer.
      // Older local servers sometimes omit both completion fields.
      guard responseBody.done != false,
        responseBody.doneReason == nil || responseBody.doneReason == "stop"
      else {
        throw VoiceError.message(
          "Ollama stopped before completing the reply. Request a shorter block and retry. Nothing was inserted."
        )
      }
      reply = try CodeReply.parse(Data(responseBody.message.content.utf8))
    } catch is DecodingError {
      throw VoiceError.message(
        "Ollama returned an unreadable reply. Check the coding model and retry. Nothing was inserted."
      )
    }
    if !reply.code.isEmpty {
      try await PythonSyntax.validate(reply.code, placement: placement)
    }
    return reply
  }
}

struct NeovimConnectionFailure: LocalizedError {
  var errorDescription: String? {
    "Cannot reach the selected Neovim session. Restart it, switch sessions, or check the socket in Setup."
  }
}

enum Neovim {
  private static func evaluate(_ lua: String, settings: Settings) async throws -> String {
    let expression = LuaExpression.vim(lua)
    do {
      return try await ShellFreeProcess.run(
        executable: settings.neovimPath,
        arguments: ["--server", settings.socketPath, "--remote-expr", expression], timeout: 5)
    } catch VoiceError.message(let detail) where detail.contains("E247:") {
      throw NeovimConnectionFailure()
    }
  }

  static func capture(settings: Settings) async throws -> EditorContext {
    let bridge = try VoiceScript.neovim.url()
    let lua = "dofile(\(LuaExpression.string(bridge.path))).capture()"
    let result = try await evaluate(lua, settings: settings)
    return try JSONDecoder().decode(EditorContext.self, from: Data(result.utf8))
  }

  static func insert(_ text: String, context: EditorContext, settings: Settings) async throws {
    let bridge = try VoiceScript.neovim.url()
    struct Payload: Encodable {
      let text: String
      let context: EditorContext
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("paste.json")
    try JSONEncoder().encode(Payload(text: text, context: context)).write(
      to: file, options: .atomic)
    // A successful process exit only confirms that the RPC completed.
    // A timeout or failed exit can follow a queued or partial write.
    // Never advise retrying a write whose outcome is unknown.
    let result: String?
    do {
      result = try await evaluate(
        "dofile(\(LuaExpression.string(bridge.path))).apply(\(LuaExpression.string(file.path)))",
        settings: settings)
    } catch let error as NeovimConnectionFailure {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      result = nil
    }
    switch result.flatMap({ try? JSONDecoder().decode(String.self, from: Data($0.utf8)) }) {
    case "inserted": return
    case "stale":
      throw VoiceError.message(
        "Neovim changed. Nothing was inserted. Copy the result or generate a new preview.")
    case "readOnly":
      throw VoiceError.message("The Neovim buffer is read-only. Copy the result instead.")
    case "unsupportedMode":
      throw VoiceError.message("Switch to Normal, Insert or Visual mode and try again.")
    case "virtualSelection":
      throw VoiceError.message(
        "Neovim cannot replace a selection past the end of a line. Copy the result instead.")
    case "refused":
      throw VoiceError.message("Neovim refused the paste. Check the buffer before trying again.")
    default:
      throw VoiceError.message(
        "Insertion was not confirmed. Check the Neovim buffer before retrying.")
    }
  }
}

@MainActor protocol RecordingDevice {
  var isRecording: Bool { get }
  var reachedLimit: Bool { get }
  var level: Float { get }
  func start(limit: TimeInterval) async throws
  func stop() throws -> URL
  func cleanup()
}

@MainActor final class Recorder: RecordingDevice {
  private var limit: TimeInterval = 0
  var isRecording: Bool { recorder?.isRecording == true }
  var reachedLimit: Bool {
    // A device deadline can fire before the next UI tick. Check the recorded
    // duration so an interruption during a stalled UI cannot pass as a timeout.
    guard let recorder, let file = try? AVAudioFile(forReading: recorder.url) else { return false }
    return Self.isComplete(frames: file.length, rate: file.fileFormat.sampleRate, limit: limit)
  }

  static func isComplete(frames: AVAudioFramePosition, rate: Double, limit: TimeInterval) -> Bool {
    // Allow one meter interval for hardware buffer rounding at the deadline.
    rate > 0 && limit > 0 && frames > 0 && Double(frames) / rate >= limit - 0.1
  }

  private var recorder: AVAudioRecorder?
  private var folder: URL?
  var level: Float {
    recorder?.updateMeters()
    return max(0, min(1, ((recorder?.averagePower(forChannel: 0) ?? -60) + 60) / 60))
  }

  func start(limit: TimeInterval) async throws {
    try Task.checkCancellation()
    let allowed: Bool = try await CancellableCallback.wait { callback in
      AVCaptureDevice.requestAccess(for: .audio, completionHandler: callback)
    }
    try Task.checkCancellation()
    guard allowed else {
      throw VoiceError.message(
        "Enable VoiceCode in System Settings > Privacy & Security > Microphone, then try again.")
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "voicecode-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    folder = directory
    let audio = directory.appendingPathComponent("recording.wav")
    let recorder = try AVAudioRecorder(
      url: audio,
      settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000.0,
        AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
      ])
    recorder.isMeteringEnabled = true
    // Stop at the audio device even if a modal or stalled UI delays the meter.
    guard recorder.record(forDuration: limit) else {
      throw VoiceError.message("The microphone could not start recording.")
    }
    self.recorder = recorder
    self.limit = limit
  }

  func stop() throws -> URL {
    guard let recorder else { throw VoiceError.message("No recording is active.") }
    recorder.stop()
    self.recorder = nil
    return recorder.url
  }

  func cleanup() {
    recorder?.stop()
    recorder = nil
    if let folder { try? FileManager.default.removeItem(at: folder) }
    folder = nil
  }
}

@MainActor struct PasteTarget {
  let app: NSRunningApplication
  private let focus: PasteFocus<AXUIElement>
  private let selection: PasteSelection
  var selectedText: String { selection.text }
  var refusal: PasteRefusal? { focus.refusal }

  func validateSelection(for mode: VoiceMode) throws {
    try selection.validate(for: mode)
  }

  static func capture() -> PasteTarget? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return nil }
    let focus = currentFocus(in: app)
    return PasteTarget(app: app, focus: focus, selection: focus.selection(read: readSelection))
  }

  private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
      return nil
    }
    return value
  }

  private static func focusedElement(_ name: String, in application: AXUIElement) -> AXUIElement? {
    guard let value = attribute(name, of: application),
      CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  private static func currentFocus(in app: NSRunningApplication) -> PasteFocus<AXUIElement> {
    let trusted = AXIsProcessTrusted()
    func field(_ subrole: String?) -> FocusedField {
      FocusedField(
        bundleIdentifier: app.bundleIdentifier, subrole: subrole, accessibilityTrusted: trusted)
    }
    guard PasteEligibility.refusal(for: field(nil)) == nil else {
      return PasteFocus(field: field(nil), window: nil, element: nil)
    }
    let application = AXUIElementCreateApplication(app.processIdentifier)
    let element = focusedElement(kAXFocusedUIElementAttribute, in: application)
    let window = focusedElement(kAXFocusedWindowAttribute, in: application)
    let subrole = element.flatMap { attribute(kAXSubroleAttribute, of: $0) as? String }
    return PasteFocus(field: field(subrole), window: window, element: element)
  }

  private static func readSelection(_ element: AXUIElement) -> PasteSelection {
    let text = attribute(kAXSelectedTextAttribute, of: element) as? String
    var range: NSRange?
    var bounds = CFRange()
    if let value = attribute(kAXSelectedTextRangeAttribute, of: element),
      CFGetTypeID(value) == AXValueGetTypeID(),
      AXValueGetValue(value as! AXValue, .cfRange, &bounds),
      bounds.location >= 0, bounds.length >= 0
    {
      range = NSRange(location: bounds.location, length: bounds.length)
    }
    return PasteSelection(text: text, range: range)
  }

  private func validateApplication() throws {
    guard !app.isTerminated,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    else {
      throw VoiceError.message("Focus changed. Copy the result from VoiceCode.")
    }
  }

  func paste(_ text: String, mode: VoiceMode) async throws {
    func validateFocus() throws {
      try validateApplication()
      try focus.validate(
        Self.currentFocus(in: app), captured: selection, mode: mode, read: Self.readSelection)
    }
    guard AXIsProcessTrusted() else {
      throw VoiceError.message(PasteRefusal.accessibilityDisabled.rawValue)
    }
    try validateFocus()
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
    else {
      throw VoiceError.message("Could not send the paste shortcut. Use Copy result.")
    }
    down.flags = .maskCommand
    up.flags = .maskCommand
    try await PasteboardDelivery.paste(text, on: .general, validate: validateFocus) {
      // Accessibility queries can block while the user switches applications.
      try validateApplication()
      down.post(tap: .cghidEventTap)
      up.post(tap: .cghidEventTap)
    }
  }
}
