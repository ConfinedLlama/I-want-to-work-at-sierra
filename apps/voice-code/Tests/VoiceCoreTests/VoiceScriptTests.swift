import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@Test(arguments: VoiceScript.allCases)
func installedScriptsNeverFallBackToTheBuildDirectory(missing: VoiceScript) throws {
  let files = FileManager.default
  let app = files.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
  let contents = app.appendingPathComponent("Contents")
  let resources = contents.appendingPathComponent("Resources")
  try files.createDirectory(at: resources, withIntermediateDirectories: true)
  defer { try? files.removeItem(at: app) }
  let info = try PropertyListSerialization.data(
    fromPropertyList: ["CFBundlePackageType": "APPL", "CFBundleIdentifier": "test.\(UUID())"],
    format: .xml, options: 0)
  try info.write(to: contents.appendingPathComponent("Info.plist"))

  // Leave one script available only to SwiftPM, as on a developer's Mac.
  let installed: VoiceScript = missing == .python ? .neovim : .python
  let packaged = resources.appendingPathComponent(installed.rawValue)
  try Data("packaged".utf8).write(to: packaged)
  let bundle = try #require(Bundle(url: app))
  let resolved = try installed.url(in: bundle)
  #expect(try Data(contentsOf: resolved) == Data("packaged".utf8))
  #expect(try missing.url().lastPathComponent == missing.rawValue)
  #expect(throws: VoiceError.self) { try missing.url(in: bundle) }
}
