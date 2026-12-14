import Foundation
import VoiceCore

struct LocalInstallation: Sendable {
  var home = FileManager.default.homeDirectoryForCurrentUser
  var appleSilicon = URL(fileURLWithPath: "/opt/homebrew/bin")
  var intel = URL(fileURLWithPath: "/usr/local/bin")

  func executable(_ name: String) -> String {
    // GUI launches may have no Homebrew PATH. Use only its two standard bin directories.
    #if arch(arm64)
      let (native, alternate) = (appleSilicon, intel)
    #else
      let (native, alternate) = (intel, appleSilicon)
    #endif
    let preferred = native.appendingPathComponent(name).path
    if FileReadiness.check(path: preferred, requirement: .executable) { return preferred }
    let fallback = alternate.appendingPathComponent(name).path
    return FileReadiness.check(path: fallback, requirement: .executable) ? fallback : preferred
  }
}
