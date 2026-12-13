import Foundation

public enum ConfiguredPath {
  /// Expands only the current user's home shorthand, without interpreting shell syntax.
  public static func resolve(
    _ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser
  ) -> String {
    if path == "~" { return home.path }
    guard path.hasPrefix("~/") else { return path }
    return home.appendingPathComponent(String(path.dropFirst(2))).path
  }
}
