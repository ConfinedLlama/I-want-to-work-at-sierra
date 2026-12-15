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
