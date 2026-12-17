import Foundation
import VoiceCore

/// Where Neovim will paste a reply, so the copy is checked as it will appear in the buffer.
struct PythonPlacement: Sendable, Equatable {
  private var indent = ""
  private var fragment: EditorContext?

  static let standalone = PythonPlacement()

  init() {}

  init(neovim context: EditorContext) {
    // A blank line may itself be inside a list or dictionary. Check the whole
    // edit even when the cursor has no neighboring text on that line.
    let cursor = context.mode == "i" || context.mode == "n"
    if context.mode == "v" || ((cursor || context.mode == "V") && context.filetype == "python") {
      fragment = context
    } else if cursor, let prefix = Self.linePrefix(context),
      prefix.allSatisfy({ $0 == " " || $0 == "\t" })
    {
      // A non-Python document may still be receiving an indented code block.
      indent = String(prefix)
    }
  }

  private static func linePrefix(_ context: EditorContext) -> Substring? {
    guard context.startLine > 0, context.row >= context.startLine else { return nil }
    let lines = context.excerptLines
    let index = context.row - context.startLine
    guard lines.indices.contains(index) else { return nil }
    let line = lines[index]
    guard context.column >= 0, context.column <= line.utf8.count else { return nil }
    let byte = line.utf8.index(line.startIndex, offsetBy: context.column)
    guard let cursor = String.Index(byte, within: line) else { return nil }
    // Neovim reports byte columns. Normal mode pastes after the entire
    // character under the cursor, while Insert mode pastes immediately before it.
    let start = context.mode == "n" && cursor != line.endIndex ? line.index(after: cursor) : cursor
    return line[..<start]
  }

  /// Keep the original and proposed text separate so the checker can identify
  /// incomplete excerpt edges without mistaking a new syntax error for one.
  func input(for reply: String) throws -> (data: Data, firstLine: Int) {
    guard let fragment else { return (Data((indent + reply).utf8), 1) }
    let copy = Data(fragment.code.utf8)
    let start: Int
    var selected = Data(fragment.selection.utf8)
    var replacement = reply
    if fragment.mode == "v" || fragment.mode == "V" {
      let linewise = fragment.mode == "V"
      // Rows share their separators with the excerpt. The bridge adds a
      // synthetic final LF to the selection, even on the last empty line.
      let missingSelection = VoiceError.message(
        "Cannot locate the selection in the Neovim excerpt. Select a smaller range and retry. Nothing was inserted."
      )
      if linewise {
        guard selected.last == 10 else { throw missingSelection }
        selected.removeLast()
        replacement = reply.replacingOccurrences(of: "\r\n", with: "\n")
          .replacingOccurrences(of: "\r", with: "\n")
        if replacement.last == "\n" { replacement.removeLast() }
      }
      guard let offset = fragment.selectionOffset, (0...copy.count).contains(offset),
        !fragment.selection.isEmpty, copy[offset...].starts(with: selected)
      else { throw missingSelection }
      if linewise {
        let end = offset + selected.count
        guard offset == 0 || copy[offset - 1] == 10, end == copy.count || copy[end] == 10 else {
          throw missingSelection
        }
      }
      start = offset
    } else if fragment.selection.isEmpty, let prefix = Self.linePrefix(fragment) {
      // A cursor insertion replaces zero bytes, including at the end of the excerpt.
      start = fragment.code.utf8.distance(from: fragment.code.startIndex, to: prefix.endIndex)
    } else {
      throw VoiceError.message(
        "Cannot locate the cursor in the Neovim excerpt. Move the cursor and retry. Nothing was inserted."
      )
    }
    let end = start + selected.count
    let data = try JSONSerialization.data(withJSONObject: [
      "before": String(decoding: copy[..<start], as: UTF8.self),
      "selected": String(decoding: selected, as: UTF8.self),
      "after": String(decoding: copy[end...], as: UTF8.self),
      "reply": replacement,
      "clipped": fragment.startLine > 1,
    ])
    return (data, fragment.startLine)
  }

  var checksExcerpt: Bool { fragment != nil }
}

enum PythonSyntax {
  private static func parse(_ file: URL) async throws -> String {
    let checker = try VoiceScript.python.url()
    // Isolated mode excludes the working directory, user packages and PYTHON* variables.
    // Skip site initialization too, so the check never runs installed startup hooks.
    return try await ShellFreeProcess.run(
      executable: "/usr/bin/python3",
      arguments: ["-I", "-S", "-B", checker.path, file.path], timeout: 10)
  }

  static func validate(
    _ code: String, placement: PythonPlacement = .standalone,
    using parser: @Sendable (URL) async throws -> String = parse
  ) async throws {
    try Task.checkCancellation()
    guard code.utf8.count <= 256 * 1024 else {
      throw VoiceError.message(
        "The Python reply is too large to check. Request a shorter block and retry. Nothing was inserted."
      )
    }
    let (copy, firstLine) = try placement.input(for: code)
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let source = directory.appendingPathComponent(placement.checksExcerpt ? "edit.json" : "snippet")
    guard
      files.createFile(
        atPath: source.path, contents: copy,
        attributes: [.posixPermissions: 0o600])
    else {
      throw VoiceError.message(
        "Cannot prepare the Python syntax check. Check your free disk space and retry. Nothing was inserted."
      )
    }

    let unavailable = VoiceError.message(
      "Cannot run the Python syntax check. Check the Xcode Command Line Tools installation and retry. Nothing was inserted."
    )
    let result: String
    do {
      result = try await parser(source).trimmingCharacters(in: .whitespacesAndNewlines)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try Task.checkCancellation()
      throw unavailable
    }
    try Task.checkCancellation()
    guard result != "ok" else { return }
    let location: String
    if let line = Int(result), line > 0 {
      location = " near line \(firstLine + line - 1)"
    } else if result == "invalid" {
      location = ""
    } else {
      throw unavailable
    }
    if placement.checksExcerpt {
      throw VoiceError.message(
        "Python syntax check failed in the Neovim excerpt\(location). The excerpt may be incomplete. Select complete lines and retry. Nothing was inserted."
      )
    }
    throw VoiceError.message(
      "Python syntax check failed\(location). Request a complete block compatible with /usr/bin/python3 and retry. Nothing was inserted."
    )
  }
}
