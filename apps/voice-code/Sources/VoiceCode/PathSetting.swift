import AppKit
import SwiftUI
import VoiceCore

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
