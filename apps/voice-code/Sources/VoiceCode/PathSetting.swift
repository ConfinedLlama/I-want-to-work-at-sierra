import AppKit
import SwiftUI
import VoiceCore

struct WhisperModelSetting: View {
  @Binding var value: String
  @State private var search = WhisperModelSearch()

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      PathSetting(title: "Whisper model (.bin)", value: $value)
      HStack {
        Button("Find models", systemImage: "magnifyingglass") { search.refresh() }
          .accessibilityLabel("Find installed Whisper models")
          .help("Check the VoiceCode and OpenSuperWhisper model folders")
        if let choices = search.choices, !choices.isEmpty {
          Menu("Choose model (\(choices.count))") {
            ForEach(choices) { choice in
              Button(choice.label) { search.select(choice, into: &value) }
            }
          }
          .fixedSize()
          .accessibilityLabel("Choose from \(choices.count) installed Whisper models")
          Text("Use Save settings to keep your choice.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if search.unavailable {
        Text("That model is no longer available. Choose another or use Browse.")
          .font(.callout).foregroundStyle(.orange)
      } else if search.choices?.isEmpty == true {
        Text(
          "No Whisper models found in VoiceCode or OpenSuperWhisper. Use Browse to choose a file."
        )
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

struct PathSetting: View {
  let title: String
  @Binding var value: String

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      HStack {
        TextField(title, text: $value).textFieldStyle(.roundedBorder)
        Button("Browse…", systemImage: "folder") { browse() }
          .accessibilityLabel("Browse for \(title)")
          .help("Choose a file for \(title.lowercased())")
      }
    }
  }

  private func browse() {
    let panel = NSOpenPanel()
    panel.title = "Choose \(title)"
    panel.prompt = "Choose"
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    let current = ConfiguredPath.resolve(value)
    if current.hasPrefix("/") {
      let url = URL(fileURLWithPath: current)
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: current, isDirectory: &isDirectory),
        isDirectory.boolValue
      {
        panel.directoryURL = url
      } else {
        panel.directoryURL = url.deletingLastPathComponent()
      }
    }
    panel.begin { response in
      guard response == .OK, let url = panel.url, url.isFileURL else { return }
      value = url.path
    }
  }
}
