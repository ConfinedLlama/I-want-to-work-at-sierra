import Foundation

extension CodeReply {
  /// Resolve a narrow arithmetic edit only when both the instruction and the
  /// adjacent Python assignments identify the same single counter.
  public static func counterUpdate(
    instruction: String, context: EditorContext?, selectedText: String
  ) -> CodeReply? {
    guard let context, context.filetype == "python", context.selection.isEmpty,
      selectedText.isEmpty, context.mode == "n" || context.mode == "i", context.column == 0
    else { return nil }
    let command = instruction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let update =
      #/^(?:please +)?(increment|decrement|increase|decrease) +(?:the +)?([a-z][a-z0-9_]*(?: +[a-z0-9_]+)*)[.!?]?$/#
    guard command.utf8.count <= 256, let match = command.wholeMatch(of: update) else { return nil }
    let verb = match.1
    var words = match.2.split(separator: " ")
    let amount: Int
    if let by = words.firstIndex(of: "by") {
      let numbers = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
      ]
      guard by > 0, by + 2 == words.count, let last = words.last,
        let value = numbers.firstIndex(of: String(last)) ?? Int(last)
      else { return nil }
      words.removeLast(2)
      amount = value
    } else {
      guard verb == "increment" || verb == "decrement" else { return nil }
      amount = 1
    }
    let name = words.joined(separator: "_")
    let matches = context.identifiers.filter { $0.lowercased() == name }
    guard matches.count == 1, let exact = matches.first,
      exact.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]*/#) != nil
    else { return nil }

    let lines = context.code.split(separator: "\n", omittingEmptySubsequences: false)
    let cursor = context.row - context.startLine
    guard lines.indices.contains(cursor), lines[cursor].isEmpty else { return nil }
    // Stop at the first non-assignment. Never bridge a function, selection or
    // expression boundary, or assume a nearby identifier is a numeric binding.
    for line in lines[..<cursor].reversed() {
      guard
        let binding = line.wholeMatch(of: #/([A-Za-z][A-Za-z0-9_]*)[ \t]*=[ \t]*-?[0-9]+[ \t]*/#)
      else { break }
      if binding.1 == exact {
        let op = verb == "increment" || verb == "increase" ? "+=" : "-="
        return CodeReply(code: "\(exact) \(op) \(amount)", clarification: "")
      }
    }
    return nil
  }

  /// Catch narrow, ambiguous update commands before a model can guess and insert an edit.
  /// Leave explicit names, selections and more complex instructions to normal generation.
  public static func variableQuestion(
    instruction: String, context: EditorContext?, selectedText: String
  ) -> CodeReply? {
    guard let context, context.filetype == "python",
      context.selection.isEmpty, selectedText.isEmpty
    else { return nil }

    let command = instruction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let update =
      #/^(?:please\s+)?(?:increment|decrement|increase|decrease)\s+(?:the\s+)?([\p{L}][\p{L}\p{N}_]*)(?:\s+by\s+[\p{L}\p{N}_]+)?[.!?]?$/#
    guard let match = command.wholeMatch(of: update) else { return nil }
    let noun = String(match.1)
    var candidates: [String] = []
    for identifier in context.identifiers {
      let name = identifier.lowercased()
      if name == noun { return nil }
      if name.hasSuffix("_" + noun) { candidates.append(identifier) }
    }
    guard candidates.count >= 2 else { return nil }
    let examples = candidates.prefix(4).joined(separator: ", ")
    let choices = candidates.count > 4 ? examples + ", or another name" : examples
    return CodeReply(code: "", clarification: "Which \(noun) do you mean? \(choices)")
  }
}
