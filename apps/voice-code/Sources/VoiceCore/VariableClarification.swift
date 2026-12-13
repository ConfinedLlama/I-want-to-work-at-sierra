import Foundation

extension CodeReply {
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
