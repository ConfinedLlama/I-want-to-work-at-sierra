import Foundation
import VoiceCore

/// Where Neovim will paste a reply, so the copy is checked as it will appear in the buffer.
struct PythonPlacement: Sendable, Equatable {
  private var indent = ""
  private var fragment: EditorContext?

  static let standalone = PythonPlacement()

  init() {}

  init(neovim context: EditorContext) {
    // A characterwise selection replaces part of a line, which cannot parse on its own.
    if context.mode == "v" {
      fragment = context
      return
    }
    guard context.mode == "i" || context.mode == "n" else { return }
    let lines = context.code.split(separator: "\n", omittingEmptySubsequences: false)
    let index = context.row - context.startLine
    guard lines.indices.contains(index), context.column >= 0 else { return }
    // Insert mode pastes at the cursor and Normal mode pastes after the cursor character.
    let width = context.column + (context.mode == "n" ? 1 : 0)
    let before = lines[index].utf8.prefix(width)
    guard before.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }) else { return }
    indent = String(decoding: before, as: UTF8.self)
  }

  /// The bytes to parse and the Neovim line their first line comes from.
  func source(for reply: String) throws -> (code: Data, firstLine: Int) {
    guard let fragment else { return (Data((indent + reply).utf8), 1) }
    var copy = Data(fragment.code.utf8)
    guard let start = fragment.selectionOffset, copy.indices.contains(start),
      !fragment.selection.isEmpty, copy[start...].starts(with: fragment.selection.utf8)
    else {
      throw VoiceError.message(
        "Cannot locate the selection in the Neovim excerpt. Select complete lines and retry. Nothing was inserted."
      )
    }
    copy.replaceSubrange(start..<(start + fragment.selection.utf8.count), with: reply.utf8)
    // Parse only the top-level statement around the edit, so excerpt edges cut mid-block stay out.
    let newline = UInt8(ascii: "\n")
    let lineStarts = [0] + copy.indices.filter { copy[$0] == newline }.map { $0 + 1 }
    func opensStatement(_ offset: Int) -> Bool {
      guard offset < copy.count, let first = copy[offset...].first,
        !" \t\r\n#)]}".utf8.contains(first)
      else { return false }
      let line = String(decoding: copy[offset...].prefix(9), as: UTF8.self)
      return line.range(of: #"^(?:elif|else|except|finally)\b"#, options: .regularExpression) == nil
    }
    let edited = start + reply.utf8.count
    let first = lineStarts.lastIndex { $0 <= start && opensStatement($0) } ?? 0
    let upper = lineStarts.first { $0 > max(start, edited - 1) && opensStatement($0) } ?? copy.count
    return (Data(copy[lineStarts[first]..<upper]), fragment.startLine + first)
  }

  var checksExcerpt: Bool { fragment != nil }
}

enum PythonSyntax {
  /// The checker reads the model response as UTF-8 data. No model text reaches the command line.
  /// Never rewrite the original reply or the editor buffer.
  private static let checker = #"""
    import ast, re, sys, textwrap

    with open(sys.argv[1], encoding="utf-8") as data:
        source = textwrap.dedent(data.read())
    # A continuation clause can be valid at its insertion point but needs a parent to parse.
    prefix = ""
    if re.match(r"(?:elif|else)\b", source.lstrip()):
        prefix = "if True: pass\n"
    elif re.match(r"(?:except|finally)\b", source.lstrip()):
        prefix = "try: pass\n"
    try:
        ast.parse(prefix + source)
    except SyntaxError as error:
        print(max(1, (error.lineno or 1) - prefix.count("\n")))
    except (ValueError, RecursionError):
        print("invalid")
    else:
        print("ok")
    """#

  private static func parse(_ file: URL) async throws -> String {
    // Isolated mode excludes the working directory, user packages and PYTHON* variables.
    // Skip site initialization too, so the check never runs installed startup hooks.
    try await ShellFreeProcess.run(
      executable: "/usr/bin/python3",
      arguments: ["-I", "-S", "-B", "-c", checker, file.path], timeout: 10)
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
    let (copy, firstLine) = try placement.source(for: code)
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let source = directory.appendingPathComponent("snippet")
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
