import Foundation

struct InstalledWhisperModel: Identifiable, Equatable {
  let file: URL
  let source: String
  var id: String { file.path }
  var label: String { "\(file.lastPathComponent) (\(source))" }

  // A bounded header check rejects placeholders and unrelated .bin files.
  // Only Whisper itself can verify all the weights when a recording is transcribed.
  var isCandidate: Bool {
    let name = file.lastPathComponent
    guard name.hasPrefix("ggml-"), name.hasSuffix(".bin"),
      let info = try? file.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ]),
      info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? 0) >= 1_048_576,
      let handle = try? FileHandle(forReadingFrom: file)
    else { return false }
    defer { try? handle.close() }
    guard let header = try? handle.read(upToCount: 48), header.count == 48,
      header.starts(with: [0x6c, 0x6d, 0x67, 0x67])
    else { return false }
    // Whisper GGML stores n_mels after the magic and nine little-endian Int32 fields.
    return header[40..<44].elementsEqual([80, 0, 0, 0])
      || header[40..<44].elementsEqual([128, 0, 0, 0])
  }
}

extension LocalInstallation {
  private var support: URL { home.appendingPathComponent("Library/Application Support") }
  private var shared: String { "ru.starmel.OpenSuperWhisper/whisper-models" }

  var defaultModelPath: String {
    let models = whisperModels()
    // Preserve both documented defaults when available.
    let turbo = support.appendingPathComponent(shared + "/ggml-large-v3-turbo.bin")
    let base = support.appendingPathComponent("VoiceCode/ggml-base.en.bin")
    for preferred in [turbo, base] where models.contains(where: { $0.file.path == preferred.path })
    {
      return preferred.path
    }
    return models.first?.file.path ?? base.path
  }

  func whisperModels() -> [InstalledWhisperModel] {
    let roots = [("VoiceCode", "VoiceCode"), ("OpenSuperWhisper", shared)]
    return roots.flatMap { source, relative -> [InstalledWhisperModel] in
      let folder = support.appendingPathComponent(relative)
      let expected = support.resolvingSymlinksInPath().appendingPathComponent(relative)
      guard folder.resolvingSymlinksInPath().path == expected.path,
        let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
      else { return [] }
      return names.map {
        InstalledWhisperModel(
          file: folder.appendingPathComponent($0, isDirectory: false), source: source)
      }
      .filter(\.isCandidate)
      .sorted { $0.file.lastPathComponent < $1.file.lastPathComponent }
    }
  }
}

struct WhisperModelSearch {
  let installation: LocalInstallation
  private(set) var choices: [InstalledWhisperModel]?
  private(set) var unavailable = false

  init(installation: LocalInstallation = LocalInstallation()) {
    self.installation = installation
  }

  mutating func refresh() {
    choices = installation.whisperModels()
    unavailable = false
  }

  mutating func select(_ choice: InstalledWhisperModel, into path: inout String) {
    // Re-scan in case a file was moved or replaced while the menu was open.
    refresh()
    guard choices?.contains(choice) == true else {
      unavailable = true
      return
    }
    path = choice.file.path
  }
}
