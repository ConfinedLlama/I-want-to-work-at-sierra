import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@MainActor private func withEditor<T>(
  settings: Settings, file: URL, perform: @MainActor () async throws -> T
) async throws -> T {
  // The receipt ensures the server is listening and the same file has finished loading.
  let receipt = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
  let process = Process()
  process.executableURL = URL(fileURLWithPath: settings.neovimPath)
  process.arguments = [
    "--headless", "-u", "NONE", "-i", "NONE", "-n", "--listen", settings.socketPath, file.path,
    "+set filetype=python", "+call writefile(['ready'], '\(receipt.path)')",
  ]
  process.standardInput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try process.run()
  defer {
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
  }
  let deadline = ContinuousClock.now + .seconds(8)
  while !FileManager.default.fileExists(atPath: receipt.path) {
    try #require(process.isRunning && ContinuousClock.now < deadline, "Neovim failed to start")
    try await Task.sleep(for: .milliseconds(20))
  }
  return try await perform()
}

@MainActor @Test func replacingNeovimAtTheSameSocketCannotReceiveAPendingEdit() async throws {
  // Keep the Unix socket path under the macOS path limit.
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }

  let file = folder.appendingPathComponent("report.py")
  try "\ncount = 4\n".write(to: file, atomically: true, encoding: .utf8)
  let executable = try #require(
    ["/opt/homebrew/bin/nvim", "/usr/local/bin/nvim"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    })
  let settings = Settings(
    whisper: "", model: "", ollama: "", codingModel: "", nvim: executable,
    socket: folder.appendingPathComponent("voice.sock").path, useContext: true)
  let previous = try await withEditor(settings: settings, file: file) {
    try await Neovim.capture(settings: settings)
  }
  try await withEditor(settings: settings, file: file) {
    let current = try await Neovim.capture(settings: settings)
    #expect(current.file == previous.file)
    #expect(current.buffer == previous.buffer && current.window == previous.window)
    #expect(current.changedtick == previous.changedtick)
    #expect(current.code == previous.code)
    #expect(current.sessionID != nil && current.sessionID != previous.sessionID)
    do {
      try await Neovim.insert("stale", context: previous, settings: settings)
      Issue.record("An edit reached a replacement Neovim session")
    } catch {
      #expect(error.localizedDescription.contains("Neovim changed"))
    }
    let unchanged = try await Neovim.capture(settings: settings)
    try #require(unchanged == current)
    try await Neovim.insert("# fresh", context: current, settings: settings)
    let updated = try await Neovim.capture(settings: settings)
    #expect(updated.code == "# fresh\ncount = 4")
  }
}

@MainActor private func waitForConnection(_ model: AppModel) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while model.busy && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(!model.busy)
}

@MainActor @Test func editedConnectionCannotAdvertiseThePreviousBuffer() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("previous.py")
  try "previous = 4\n".write(to: file, atomically: true, encoding: .utf8)
  let model = AppModel(captureTarget: { nil })
  model.settings.nvim = LocalInstallation().executable("nvim")
  model.settings.socket = folder.appendingPathComponent("first.sock").path
  try await withEditor(settings: model.settings, file: file) {
    model.checkContext()
    try await waitForConnection(model)
    try #require(model.context?.file.hasSuffix("previous.py") == true)
    model.settings.codingModel = "another-model"
    #expect(model.context != nil)
    let old = model.settings.socket
    model.settings.socket = folder.appendingPathComponent("other.sock").path
    #expect(model.context == nil)
    #expect(!model.message.contains("previous.py"))
    model.settings.socket = old
    model.checkContext()
    model.settings.nvim = ""
    try await waitForConnection(model)
    #expect(model.context == nil)
    #expect(model.isError)
  }
}

@MainActor @Test func switchingCheckedSessionsReadsFreshFilesAndNeverFallsBack() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = AppModel(captureTarget: { nil })
  model.settings.nvim = LocalInstallation().executable("nvim")
  model.destination = .neovim
  let first = folder.appendingPathComponent("first.sock").path
  let second = folder.appendingPathComponent("second.sock").path
  let a = folder.appendingPathComponent("a.py")
  let b = folder.appendingPathComponent("b.py")
  try "first_count = 1\n".write(to: a, atomically: true, encoding: .utf8)
  try "second_count = 2\n".write(to: b, atomically: true, encoding: .utf8)
  model.settings.socket = first
  let firstSettings = model.settings
  try await withEditor(settings: firstSettings, file: a) {
    model.checkContext()
    try await waitForConnection(model)
    let original = try #require(model.context)
    #expect(original.snapshotSummary == "Last capture · Line 1 · 1 identifier · 1 open file")
    model.settings.socket = second
    try await withEditor(settings: model.settings, file: b) {
      model.checkContext()
      model.switchSession(to: first)
      try await waitForConnection(model)
      #expect(model.context?.file.hasSuffix("b.py") == true)
      #expect(model.checkedSockets == [second, first])
      try await Neovim.insert("# changed", context: original, settings: firstSettings)
      model.switchSession(to: first)
      try await waitForConnection(model)
      #expect(model.context?.file.hasSuffix("a.py") == true)
      #expect(model.context?.code.contains("changed") == true)
      #expect(model.checkedSockets == [first, second])
      model.switchSession(to: "unknown")
      #expect(model.settings.socket == first)
    }
    model.switchSession(to: second)
    try await waitForConnection(model)
    #expect(model.isError)
    #expect(model.statusTitle == "Check Neovim")
    #expect(!model.message.contains("E247"))
    #expect(model.message.contains("session"))
    #expect(model.settings.socket == second)
    #expect(model.context == nil)
    model.settings.useContext = false
    #expect(model.isError)
    model.destination = .focusedApp
    #expect(!model.isError)
    #expect(model.statusTitle == "Ready")
    #expect(!model.message.contains("E247"))
    model.destination = .neovim
    model.checkContext()
    try await waitForConnection(model)
    #expect(model.connectionFailed)
    model.settings.useContext = true
    model.destination = .focusedApp
    #expect(model.isError)
    model.settings.useContext = false
    #expect(!model.isError)
    model.switchSession(to: first)
    try await waitForConnection(model)
    #expect(model.context?.file.hasSuffix("a.py") == true)
  }
}

@MainActor @Test func enablingHintsDoesNotPersistATemporarySession() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set("original.sock", forKey: "socket")
  var settings = Settings.load(defaults: defaults)
  settings.socket = "temporary.sock"
  settings.useContext = true
  settings.saveContextPreference(in: defaults)
  let restored = Settings.load(defaults: defaults)
  #expect(restored.useContext)
  #expect(restored.socket == "original.sock")
  #expect(Destination.focusedApp.contextNeed(restored) == .optional)
  settings.useContext = false
  #expect(Destination.neovim.contextNeed(settings) == .required)
  #expect(Destination.focusedApp.contextNeed(settings) == .none)
}

@MainActor @Test func clarifyingAnAdjacentCounterNeedsNoOllamaAndNeverInserts() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("totals.py")
  let model = AppModel(captureTarget: {
    Issue.record("Accessed a focused app")
    return nil
  })
  model.settings.nvim = LocalInstallation().executable("nvim")
  model.settings.ollama = "invalid"
  model.settings.socket = folder.appendingPathComponent("counter.sock").path
  model.destination = .neovim
  model.mode = .python
  try "user_count = 4\norder_count = 3\n\n".write(to: file, atomically: true, encoding: .utf8)
  try await withEditor(settings: model.settings, file: file) {
    _ = try await ShellFreeProcess.run(
      executable: model.settings.neovimPath,
      arguments: ["--server", model.settings.socket, "--remote-expr", "execute('normal! G0')"],
      timeout: 5)
    let original = try await Neovim.capture(settings: model.settings)
    model.input = "Please decrease the count by three."
    model.tryInstruction()
    try await waitForConnection(model)
    try #require(model.pendingQuestion?.question.contains("user_count") == true)
    model.answer = "User count."
    model.answerQuestion()
    try await waitForConnection(model)
    #expect(model.result == "user_count -= 3")
    #expect(model.pendingQuestion == nil)
    #expect(try await Neovim.capture(settings: model.settings) == original)
    #expect(model.previewTarget == original)
  }
}

@MainActor @Test func reviewedPreviewInsertsOnceAndNeverFollowsAMovedCursor() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("review.py")
  try "\n\n".write(to: file, atomically: true, encoding: .utf8)
  let model = AppModel(captureTarget: {
    Issue.record("A preview must never capture a paste target")
    return nil
  })
  model.settings.nvim = LocalInstallation().executable("nvim")
  model.settings.socket = folder.appendingPathComponent("review.sock").path
  model.settings.useContext = true
  model.input = "# reviewed"
  try await withEditor(settings: model.settings, file: file) {
    let original = try await Neovim.capture(settings: model.settings)
    model.tryInstruction()
    try await waitForConnection(model)
    #expect(model.context == original)
    #expect(model.previewTarget == nil)
    model.destination = .neovim
    model.insertPreview()
    #expect(!model.busy)
    model.tryInstruction()
    try await waitForConnection(model)
    try #require(model.previewTarget == original)
    model.destination = .focusedApp
    model.destination = .neovim
    #expect(model.previewTarget == nil)
    model.tryInstruction()
    try await waitForConnection(model)
    try #require(model.previewTarget == original)
    let socket = model.settings.socket
    model.settings.socket = ""
    model.settings.socket = socket
    #expect(model.previewTarget == nil)
    model.tryInstruction()
    try await waitForConnection(model)
    try #require(model.previewTarget == original)
    _ = try await ShellFreeProcess.run(
      executable: model.settings.neovimPath,
      arguments: ["--server", socket, "--remote-expr", "execute('normal! G0')"], timeout: 5)
    let moved = try await Neovim.capture(settings: model.settings)
    try #require(moved.row != original.row)
    model.insertPreview()
    try await waitForConnection(model)
    #expect(model.isError)
    #expect(
      model.message
        == "Neovim changed. Nothing was inserted. Copy the result or generate a new preview.")
    #expect(model.result == "# reviewed")
    #expect(model.previewTarget == nil)
    #expect(try await Neovim.capture(settings: model.settings) == moved)

    var noResponse = model.settings
    noResponse.nvim = "/usr/bin/true"
    do {
      try await Neovim.insert("# no response", context: moved, settings: noResponse)
      Issue.record("An empty response cannot confirm insertion")
    } catch {
      #expect(error.localizedDescription.contains("Insertion was not confirmed"))
    }
    var failedExit = model.settings
    failedExit.nvim = "/usr/bin/false"
    do {
      try await Neovim.insert("# failed exit", context: moved, settings: failedExit)
      Issue.record("A failed RPC exit cannot confirm insertion")
    } catch {
      #expect(
        error.localizedDescription
          == "Insertion was not confirmed. Check the Neovim buffer before retrying.")
    }

    _ = try await ShellFreeProcess.run(
      executable: model.settings.neovimPath,
      arguments: ["--server", socket, "--remote-expr", "execute('setlocal readonly')"], timeout: 5)
    do {
      try await Neovim.insert("# read only", context: moved, settings: model.settings)
      Issue.record("A read-only buffer must reject the edit")
    } catch {
      #expect(
        error.localizedDescription == "The Neovim buffer is read-only. Copy the result instead.")
    }
    _ = try await ShellFreeProcess.run(
      executable: model.settings.neovimPath,
      arguments: ["--server", socket, "--remote-expr", "execute('setlocal noreadonly')"], timeout: 5
    )
    #expect(try await Neovim.capture(settings: model.settings) == moved)

    model.tryInstruction()
    try await waitForConnection(model)
    try #require(model.previewTarget == moved)
    model.insertPreview()
    model.insertPreview()
    try await waitForConnection(model)
    #expect(!model.isError)
    #expect(model.previewTarget == nil)
    model.insertPreview()
    #expect(!model.busy)
    #expect(try await Neovim.capture(settings: model.settings).code == "\n# reviewed")
  }
}

@MainActor @Test func inlinePythonChecksProtectTheActualNeovimBuffer() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("mapping.py")
  try "{}\n".write(to: file, atomically: true, encoding: .utf8)
  let server = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"x = 2\",\"question\":\"\"}"}}"#,
    nextBodies: [#"{"message":{"content":"{\"code\":\"'answer': 42\",\"question\":\"\"}"}}"#])
  defer { server.stop() }
  let settings = Settings(
    whisper: "", model: "", ollama: server.address, codingModel: "fixture",
    nvim: LocalInstallation().executable("nvim"),
    socket: folder.appendingPathComponent("voice.sock").path, useContext: true)

  try await withEditor(settings: settings, file: file) {
    let context = try await Neovim.capture(settings: settings)
    try #require(context.mode == "n" && context.column == 0 && context.code == "{}")
    func insertEntry() async throws {
      _ = try await PipelineCoordinator.run(
        transcript: "add the answer", mode: .python, intent: .insert,
        generate: {
          try await Models.code(
            instruction: $0, settings: settings, context: context, selectedText: "",
            placement: PythonPlacement(neovim: context))
        },
        deliver: { try await Neovim.insert($0, context: context, settings: settings) })
    }

    // A standalone assignment would produce the invalid expression {x = 2}.
    do {
      try await insertEntry()
      Issue.record("An assignment was inserted into a dictionary")
    } catch {
      #expect(error.localizedDescription.contains("Neovim excerpt near line 1"))
    }
    let unchanged = try await Neovim.capture(settings: settings)
    try #require(unchanged == context)
    try await insertEntry()
    let updated = try await Neovim.capture(settings: settings)
    #expect(updated.code == "{'answer': 42}")
  }
}

@MainActor @Test func mixedLineEndingsKeepTheNeovimBytePosition() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("mixed.py")
  try "# start\ncount = 1\r\n{}\n\n".write(to: file, atomically: true, encoding: .utf8)
  let settings = Settings(
    whisper: "", model: "", ollama: "", codingModel: "",
    nvim: LocalInstallation().executable("nvim"),
    socket: folder.appendingPathComponent("mixed.sock").path, useContext: true)

  try await withEditor(settings: settings, file: file) {
    _ = try await ShellFreeProcess.run(
      executable: settings.neovimPath,
      arguments: ["--server", settings.socketPath, "--remote-expr", "execute('normal! 3G0')"],
      timeout: 5)
    let captured = try await Neovim.capture(settings: settings)
    try #require(captured.row == 3 && captured.column == 0)
    try #require(captured.code == "# start\ncount = 1\r\n{}\n")
    let placement = PythonPlacement(neovim: captured)
    // A CR left in line 2 must not shift the syntax check to the blank fourth line.
    await #expect(throws: VoiceError.self) {
      try await PythonSyntax.validate("x = 2", placement: placement)
    }
    try await PythonSyntax.validate("'key': 2", placement: placement)
    try await Neovim.insert("'key': 2", context: captured, settings: settings)
    let current = try await Neovim.capture(settings: settings)
    #expect(current.code == "# start\ncount = 1\r\n{'key': 2}\n")
  }
}

@MainActor @Test func linewisePythonChecksKeepTheSurroundingExpression() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("counts.py")
  try "data = {\n    '猫': 0,\n    '猫': 0,\n}\n".write(to: file, atomically: true, encoding: .utf8)
  let server = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"x = 3\",\"question\":\"\"}"}}"#,
    nextBodies: [#"{"message":{"content":"{\"code\":\"    'dogs': 3,\",\"question\":\"\"}"}}"#])
  defer { server.stop() }
  let settings = Settings(
    whisper: "", model: "", ollama: server.address, codingModel: "fixture",
    nvim: LocalInstallation().executable("nvim"),
    socket: folder.appendingPathComponent("lines.sock").path, useContext: true)

  try await withEditor(settings: settings, file: file) {
    _ = try await ShellFreeProcess.run(
      executable: settings.neovimPath,
      arguments: ["--server", settings.socketPath, "--remote-expr", "execute('normal! 3G0V')"],
      timeout: 5)
    let context = try await Neovim.capture(settings: settings)
    try #require(context.mode == "V" && context.selection == "    '猫': 0,\n")
    func insertEntry() async throws {
      _ = try await PipelineCoordinator.run(
        transcript: "replace this entry", mode: .python, intent: .insert,
        generate: {
          try await Models.code(
            instruction: $0, settings: settings, context: context, selectedText: "",
            placement: PythonPlacement(neovim: context))
        },
        deliver: { try await Neovim.insert($0, context: context, settings: settings) })
    }
    do {
      try await insertEntry()
      Issue.record("A linewise assignment was inserted inside the dictionary")
    } catch {
      #expect(error.localizedDescription.contains("Neovim excerpt near line 3"))
    }
    try #require(try await Neovim.capture(settings: settings) == context)
    try await insertEntry()
    let updated = try await Neovim.capture(settings: settings)
    #expect(updated.code == "data = {\n    '猫': 0,\n    'dogs': 3,\n}")
  }
}

@MainActor @Test func spokenNamesKeepPythonSpellingAndAskAboutSharedEndings() async throws {
  let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("totals.py")
  let model = AppModel(captureTarget: { nil })
  model.settings.nvim = LocalInstallation().executable("nvim")
  model.settings.ollama = "invalid"
  model.settings.socket = folder.appendingPathComponent("names.sock").path
  model.destination = .neovim
  model.mode = .python
  try "apiRequestCount = 4\nweb_request_count = 3\n\n".write(
    to: file, atomically: true, encoding: .utf8)
  try await withEditor(settings: model.settings, file: file) {
    _ = try await ShellFreeProcess.run(
      executable: model.settings.neovimPath,
      arguments: ["--server", model.settings.socket, "--remote-expr", "execute('normal! G0')"],
      timeout: 5)
    let original = try await Neovim.capture(settings: model.settings)
    model.input = "Increment the API request count by two."
    model.tryInstruction()
    try await waitForConnection(model)
    #expect(model.result == "apiRequestCount += 2")
    model.input = "Decrease the request count by three."
    model.tryInstruction()
    try await waitForConnection(model)
    let question = try #require(model.pendingQuestion?.question)
    #expect(question.contains("apiRequestCount") && question.contains("web_request_count"))
    model.answer = "API request count."
    model.answerQuestion()
    try await waitForConnection(model)
    #expect(model.result == "apiRequestCount -= 3")
    #expect(try await Neovim.capture(settings: model.settings) == original)
  }
}
