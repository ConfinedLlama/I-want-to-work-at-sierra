import Foundation
import VoiceCore

enum VoiceScript: String, CaseIterable {
  case neovim = "neovim.lua"
  case python = "check_python.py"

  func url(in main: Bundle = .main) throws -> URL {
    // Some SwiftPM accessors look beside the app's Contents directory, then
    // fall back to the build machine. Only command-line builds need them.
    let bundle = main.bundleURL.pathExtension.lowercased() == "app" ? main : Bundle.module
    guard let url = bundle.url(forResource: rawValue, withExtension: nil),
      FileManager.default.isReadableFile(atPath: url.path)
    else {
      throw VoiceError.message("Missing \(rawValue). Rebuild or reinstall VoiceCode and retry.")
    }
    return url
  }
}
