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

  @MainActor static func load() -> Settings {
    let defaults = UserDefaults.standard
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let existingModel =
      home
      + "/Library/Application Support/ru.starmel.OpenSuperWhisper/whisper-models/ggml-large-v3-turbo.bin"
    let fallback = home + "/Library/Application Support/VoiceCode/ggml-base.en.bin"
    return Settings(
      whisper: defaults.string(forKey: "whisper") ?? "/opt/homebrew/bin/whisper-cli",
      model: defaults.string(forKey: "model")
        ?? (FileManager.default.fileExists(atPath: existingModel) ? existingModel : fallback),
      ollama: defaults.string(forKey: "ollama") ?? "http://127.0.0.1:11434",
      codingModel: defaults.string(forKey: "codingModel") ?? "qwen2.5-coder:7b",
      nvim: defaults.string(forKey: "nvim") ?? "/opt/homebrew/bin/nvim",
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
    let output = audio.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output + ".txt") }
    var args = [
      "-m", settings.modelPath, "-f", audio.path, "-otxt", "-of", output, "-np", "-l", "auto",
    ]
    if let context, !context.identifiers.isEmpty {
      args += ["--prompt", context.identifiers.prefix(60).joined(separator: ", ")]
    }
    _ = try await ShellFreeProcess.run(
      executable: settings.whisperPath, arguments: args, timeout: 180)
    let transcript = try String(contentsOfFile: output + ".txt", encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !transcript.isEmpty, transcript != "[BLANK_AUDIO]" else {
      throw VoiceError.message("No speech detected. Try again closer to the microphone.")
    }
    return transcript
  }

  static func code(
    instruction: String, settings: Settings, context: EditorContext?, selectedText: String
  ) async throws -> CodeReply {
    var request = URLRequest(url: try LocalEndpoint.chatURL(settings.ollama))
    request.httpMethod = "POST"
    request.timeoutInterval = 180
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let user = try CodingPrompt.user(
      instruction: instruction, context: context, selectedText: selectedText)
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "model": settings.codingModel,
      "stream": false,
      "messages": [
        ["role": "system", "content": CodingPrompt.system], ["role": "user", "content": user],
      ],
      "format": [
        "type": "object",
        "properties": ["code": ["type": "string"], "clarification": ["type": "string"]],
        "required": ["code", "clarification"], "additionalProperties": false,
      ],
      "options": ["temperature": 0, "num_ctx": 16384],
    ])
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
    }
    let responseBody = try JSONDecoder().decode(Response.self, from: data)
    return try CodeReply.parse(Data(responseBody.message.content.utf8))
  }
}

enum Neovim {
  static var bridge: URL { Bundle.module.url(forResource: "neovim", withExtension: "lua")! }

  private static func evaluate(_ lua: String, settings: Settings) async throws -> String {
    let expression = LuaExpression.vim(lua)
    return try await ShellFreeProcess.run(
      executable: settings.neovimPath,
      arguments: ["--server", settings.socketPath, "--remote-expr", expression], timeout: 5)
  }

  static func capture(settings: Settings) async throws -> EditorContext {
    let lua = "dofile(\(LuaExpression.string(bridge.path))).capture()"
    let result = try await evaluate(lua, settings: settings)
    return try JSONDecoder().decode(EditorContext.self, from: Data(result.utf8))
  }

  static func insert(_ text: String, context: EditorContext, settings: Settings) async throws {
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
    _ = try await evaluate(
      "dofile(\(LuaExpression.string(bridge.path))).apply(\(LuaExpression.string(file.path)))",
      settings: settings)
  }
}

@MainActor protocol RecordingDevice {
  var level: Float { get }
  func start() async throws
  func stop() throws -> URL
  func cleanup()
}

@MainActor final class Recorder: RecordingDevice {
  private var recorder: AVAudioRecorder?
  private var folder: URL?
  var level: Float {
    recorder?.updateMeters()
    return max(0, min(1, ((recorder?.averagePower(forChannel: 0) ?? -60) + 60) / 60))
  }

  func start() async throws {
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
    guard recorder.record() else {
      throw VoiceError.message("The microphone could not start recording.")
    }
    self.recorder = recorder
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
  let element: AXUIElement?
  let selectedText: String
  let refusal: PasteRefusal?

  static func capture() -> PasteTarget? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return nil }
    let application = AXUIElementCreateApplication(app.processIdentifier)
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value)
    let element: AXUIElement? = value.flatMap {
      CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil
    }
    var selected: CFTypeRef?
    if let element {
      AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selected)
    }
    return PasteTarget(
      app: app, element: element, selectedText: String((selected as? String ?? "").prefix(8000)),
      refusal: PasteEligibility.refusal(for: field(of: element, in: app)))
  }

  private static func field(of element: AXUIElement?, in app: NSRunningApplication)
    -> FocusedField
  {
    var subrole: CFTypeRef?
    if let element {
      AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
    }
    return FocusedField(
      bundleIdentifier: app.bundleIdentifier, subrole: subrole as? String,
      accessibilityTrusted: AXIsProcessTrusted())
  }

  func validateFocus() throws {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
      throw VoiceError.message(
        "Focus changed. Your result is ready in VoiceCode; copy it when you are ready.")
    }
    if let element {
      var current: CFTypeRef?
      AXUIElementCopyAttributeValue(
        AXUIElementCreateApplication(app.processIdentifier),
        kAXFocusedUIElementAttribute as CFString, &current)
      guard let current, CFEqual(element, current) else {
        throw VoiceError.message("The focused text field changed. Copy the result from VoiceCode.")
      }
    }
  }

  func paste(_ text: String) async throws {
    guard AXIsProcessTrusted() else {
      throw VoiceError.message(PasteRefusal.accessibilityDisabled.rawValue)
    }
    try validateFocus()
    let board = NSPasteboard.general
    let saved =
      board.pasteboardItems?.map { item in
        item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
      } ?? []
    board.clearContents()
    board.setString(text, forType: .string)
    let change = board.changeCount
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
    else {
      throw VoiceError.message("Could not send the paste shortcut. Use Copy result.")
    }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    try await Task.sleep(for: .milliseconds(1200))
    if board.changeCount == change {
      board.clearContents()
      let items = saved.map { entries in
        let item = NSPasteboardItem()
        for (type, data) in entries { item.setData(data, forType: type) }
        return item
      }
      board.writeObjects(items)
    }
  }
}
