import Foundation
import Testing

@testable import VoiceCode

// Header from ggml-large-v3-turbo.bin. The fixture uses sparse padding instead of weights.
private let modelHeader = Data([
  0x6c, 0x6d, 0x67, 0x67, 0x9a, 0xca, 0x00, 0x00, 0xdc, 0x05, 0x00, 0x00,
  0x00, 0x05, 0x00, 0x00, 0x14, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x00,
  0xc0, 0x01, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x14, 0x00, 0x00, 0x00,
  0x04, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
])

extension LocalSetupFixture {
  fileprivate var models: URL {
    installation.home.appendingPathComponent("Library/Application Support/VoiceCode")
  }

  fileprivate var shared: URL {
    installation.home.appendingPathComponent(
      "Library/Application Support/ru.starmel.OpenSuperWhisper/whisper-models")
  }

  @discardableResult fileprivate func makeModel(_ file: URL, melBins: UInt8 = 128) throws -> URL {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    var header = modelHeader
    header[40] = melBins
    try header.write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.truncate(atOffset: 64 * 1024 * 1024)
    return file
  }
}

@MainActor @Test func firstLaunchSkipsInvalidDefaultForAnotherInstalledWhisperModel() throws {
  let fixture = try LocalSetupFixture()
  defer { fixture.cleanup() }
  let broken = fixture.shared.appendingPathComponent("ggml-large-v3-turbo.bin")
  try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
  let small = try fixture.makeModel(fixture.models.appendingPathComponent("ggml-small.en.bin"))
  #expect(fixture.load().modelPath == small.path)
  #expect(fixture.defaults.object(forKey: "model") == nil)
}

@MainActor @Test func installedModelDefaultsRetainTheDocumentedOrderAndExplicitSettings() throws {
  let fixture = try LocalSetupFixture()
  defer { fixture.cleanup() }
  let base = fixture.models.appendingPathComponent("ggml-base.en.bin")
  #expect(fixture.load().modelPath == base.path)
  try fixture.makeModel(fixture.models.appendingPathComponent("ggml-a.bin"))
  try fixture.makeModel(base)
  #expect(fixture.load().modelPath == base.path)
  let turbo = try fixture.makeModel(
    fixture.shared.appendingPathComponent("ggml-large-v3-turbo.bin"))
  #expect(fixture.load().modelPath == turbo.path)
  fixture.defaults.set("~/models/my custom model.bin", forKey: "model")
  #expect(fixture.load().model == "~/models/my custom model.bin")
}

@MainActor @Test func modelSearchSkipsPlaceholdersOtherFormatsAndIndirectFiles() throws {
  let fixture = try LocalSetupFixture()
  defer { fixture.cleanup() }
  let folder = fixture.models
  let other = fixture.root.appendingPathComponent("Other app")
  let files = FileManager.default
  let valid = try fixture.makeModel(folder.appendingPathComponent("ggml-base.bin"), melBins: 80)
  try fixture.makeModel(folder.appendingPathComponent("ggml-other-format.bin"), melBins: 0)
  let outside = try fixture.makeModel(other.appendingPathComponent("ggml-small.bin"))
  try fixture.makeModel(folder.appendingPathComponent("subdir/ggml-small.bin"))
  try fixture.makeModel(folder.appendingPathComponent("ggml-base.bin.partial"))
  try fixture.makeModel(folder.appendingPathComponent("different.bin"))
  try modelHeader.write(to: folder.appendingPathComponent("ggml-truncated.bin"))
  let invalid = try fixture.makeModel(folder.appendingPathComponent("ggml-wrong.bin"))
  let handle = try FileHandle(forWritingTo: invalid)
  try handle.write(contentsOf: Data("html".utf8))
  try handle.close()
  try files.createSymbolicLink(
    at: folder.appendingPathComponent("ggml-link.bin"), withDestinationURL: outside)
  try files.createDirectory(
    at: fixture.shared.deletingLastPathComponent(), withIntermediateDirectories: true)
  try files.createSymbolicLink(at: fixture.shared, withDestinationURL: other)
  #expect(fixture.installation.whisperModels().map(\.file.path) == [valid.path])
}

@MainActor @Test func modelSearchLeavesSavedChoiceAloneAndRechecksSelections() throws {
  let fixture = try LocalSetupFixture()
  defer { fixture.cleanup() }
  var search = WhisperModelSearch(installation: fixture.installation)
  fixture.defaults.set("~/other.bin", forKey: "model")
  var settings = fixture.load()
  search.refresh()
  #expect(search.choices == [])
  let local = try fixture.makeModel(fixture.models.appendingPathComponent("ggml-base.bin"))
  let shared = try fixture.makeModel(fixture.shared.appendingPathComponent("ggml-base.bin"))
  try fixture.makeModel(fixture.models.appendingPathComponent("ggml-tiny.en.bin"))
  search.refresh()
  #expect(settings.model == "~/other.bin")
  let choices = try #require(search.choices)
  try #require(
    choices.map(\.label) == [
      "ggml-base.bin (VoiceCode)", "ggml-tiny.en.bin (VoiceCode)",
      "ggml-base.bin (OpenSuperWhisper)",
    ])
  try FileManager.default.removeItem(at: local)
  search.select(choices[0], into: &settings.model)
  #expect(search.unavailable)
  #expect(settings.model == "~/other.bin")
  search.select(choices[2], into: &settings.model)
  #expect(!search.unavailable)
  #expect(settings.model == shared.path)
  #expect(fixture.load().model == "~/other.bin")
}
