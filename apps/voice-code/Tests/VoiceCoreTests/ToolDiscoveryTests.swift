import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@MainActor struct LocalSetupFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let suite = "VoiceCodeTest." + UUID().uuidString
  let defaults: UserDefaults
  let installation: LocalInstallation

  init() throws {
    defaults = try #require(UserDefaults(suiteName: suite))
    installation = LocalInstallation(
      home: root.appendingPathComponent("Test User"),
      appleSilicon: root.appendingPathComponent("opt/homebrew/bin"),
      intel: root.appendingPathComponent("usr/local/bin"))
  }

  func cleanup() {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }

  func load() -> Settings { Settings.load(defaults: defaults, installation: installation) }
}

@MainActor @Test func firstLaunchFindsWorkingToolsAcrossHomebrewLocations() async throws {
  let fixture = try LocalSetupFixture()
  defer { fixture.cleanup() }
  let silicon = fixture.installation.appleSilicon
  let intel = fixture.installation.intel
  let files = FileManager.default
  try files.createDirectory(at: silicon, withIntermediateDirectories: true)
  try files.createDirectory(at: intel, withIntermediateDirectories: true)
  let whisper = intel.appendingPathComponent("whisper-cli")
  let neovim = silicon.appendingPathComponent("nvim")
  for path in [whisper, neovim] {
    try files.createSymbolicLink(atPath: path.path, withDestinationPath: "/usr/bin/printf")
  }
  try Data("not runnable".utf8).write(to: silicon.appendingPathComponent("whisper-cli"))
  try files.createDirectory(
    at: intel.appendingPathComponent("nvim"), withIntermediateDirectories: false)
  let settings = fixture.load()
  #expect(settings.whisperPath == whisper.path)
  #expect(settings.neovimPath == neovim.path)
  for executable in [settings.whisperPath, settings.neovimPath] {
    let output = try await ShellFreeProcess.run(executable: executable, arguments: ["%s", "found"])
    #expect(output == "found")
  }
  #expect(fixture.defaults.object(forKey: "whisper") == nil)
  #expect(fixture.defaults.object(forKey: "nvim") == nil)
}

@MainActor @Test func installedExecutablesPreferNativeHomebrewAndPreserveExplicitSettings() throws {
  let fixture = try LocalSetupFixture()
  defer { fixture.cleanup() }
  let native: URL
  #if arch(arm64)
    native = fixture.installation.appleSilicon
  #else
    native = fixture.installation.intel
  #endif
  #expect(fixture.load().whisperPath == native.appendingPathComponent("whisper-cli").path)
  for folder in [fixture.installation.appleSilicon, fixture.installation.intel] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: folder.appendingPathComponent("nvim").path, withDestinationPath: "/usr/bin/printf")
  }
  #expect(fixture.load().neovimPath == native.appendingPathComponent("nvim").path)
  fixture.defaults.set("~/tools/custom nvim", forKey: "nvim")
  fixture.defaults.set("", forKey: "whisper")
  let settings = fixture.load()
  #expect(settings.nvim == "~/tools/custom nvim")
  #expect(settings.whisper.isEmpty)
}
