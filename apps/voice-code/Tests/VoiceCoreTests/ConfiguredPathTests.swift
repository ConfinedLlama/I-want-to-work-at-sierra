import Foundation
import Testing

@testable import VoiceCore

@Test func setupAcceptsTildeModelPath() throws {
  let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    ".voicecode-path-test-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = folder.appendingPathComponent("model with spaces.bin")
  try Data("fixture".utf8).write(to: model)
  let configured = "~/" + folder.lastPathComponent + "/model with spaces.bin"
  #expect(FileReadiness.check(path: model.path, requirement: .model))
  #expect(FileReadiness.check(path: configured, requirement: .model))
}

@Test func configuredTildeExecutableCanRunWithoutShellExpansion() async throws {
  let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    ".voicecode-path-test-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let executable = folder.appendingPathComponent("tool with spaces")
  try FileManager.default.createSymbolicLink(
    atPath: executable.path, withDestinationPath: "/usr/bin/printf")
  let configured = "~/" + folder.lastPathComponent + "/tool with spaces"
  let output = try await ShellFreeProcess.run(
    executable: ConfiguredPath.resolve(configured), arguments: ["%s", "fixture"])
  #expect(output == "fixture")
}

@Test func configuredTildeSocketConnectsToRealNeovim() async throws {
  let executable = try #require(
    ["/opt/homebrew/bin/nvim", "/usr/local/bin/nvim"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }, "Install Neovim to run integration checks")
  let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    ".vc-" + UUID().uuidString.prefix(8))
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let socket = folder.appendingPathComponent("editor socket")
  let server = Process()
  server.executableURL = URL(fileURLWithPath: executable)
  server.arguments = ["--headless", "-u", "NONE", "--listen", socket.path]
  server.standardInput = Pipe()
  server.standardOutput = FileHandle.nullDevice
  server.standardError = FileHandle.nullDevice
  try server.run()
  defer {
    server.terminate()
    server.waitUntilExit()
  }
  let deadline = ContinuousClock.now + .seconds(3)
  while !FileManager.default.fileExists(atPath: socket.path) && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(FileManager.default.fileExists(atPath: socket.path))
  let configured = "~/" + folder.lastPathComponent + "/editor socket"
  let response = try await ShellFreeProcess.run(
    executable: executable,
    arguments: ["--server", ConfiguredPath.resolve(configured), "--remote-expr", "1 + 1"],
    timeout: 3)
  #expect(response.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
}

@Test func configuredPathsExpandOnlyCurrentHomeShorthand() {
  let home = URL(fileURLWithPath: "/Users/Example User")
  #expect(ConfiguredPath.resolve("~", home: home) == home.path)
  #expect(ConfiguredPath.resolve("~/", home: home) == home.path)
  #expect(
    ConfiguredPath.resolve("~/Library/Application Support/model.bin", home: home)
      == "/Users/Example User/Library/Application Support/model.bin")
  for literal in [
    "/tmp/space and 🐍.bin", "relative/path", "~other/model", "$HOME/model", "${HOME}/model",
    "$(whoami)/model", "`whoami`/model", "~/model*.bin", "'~/quoted.bin'", " ~/leading-space.bin",
  ] {
    let expected = literal.hasPrefix("~/") ? home.path + String(literal.dropFirst()) : literal
    #expect(ConfiguredPath.resolve(literal, home: home) == expected)
  }
}

@Test func resolvedPathArgumentsRemainLiteral() async throws {
  let home = URL(fileURLWithPath: "/Users/Example User")
  let literal = "~/$(touch should-not-run)/$HOME/`whoami` 'quotes' *.bin"
  let resolved = ConfiguredPath.resolve(literal, home: home)
  let output = try await ShellFreeProcess.run(
    executable: "/usr/bin/printf", arguments: ["%s", resolved])
  #expect(output == "/Users/Example User/$(touch should-not-run)/$HOME/`whoami` 'quotes' *.bin")
}
