import Foundation

/// Match a spoken phrase against whole identifier words, preserving the
/// editor spelling and priority order for questions and generated code.
private struct CounterMatches {
  static let positions = ["first", "second", "third", "fourth"]

  let exact: [String]
  let choices: [String]

  var displayed: ArraySlice<String> { choices.prefix(Self.positions.count) }

  func resolveAnswer(_ phrase: String) -> [String] {
    let named = CounterMatches(phrase, in: choices).exact
    let ordinal = phrase.hasSuffix(" one") ? String(phrase.dropLast(4)) : phrase
    guard let index = Self.positions.firstIndex(of: ordinal), displayed.indices.contains(index)
    else { return named }
    // A literal name such as second_one can sound like a different choice.
    let choice = displayed[index]
    return named.isEmpty || named == [choice] ? [choice] : []
  }

  init(_ phrase: String, in identifiers: [String]) {
    var full: [String] = []
    var endings: [String] = []
    for identifier in identifiers {
      let spelling = identifier.lowercased()
      let spoken = SpeechInput.spokenName(identifier).lowercased()
      if spelling == phrase || (!phrase.contains("_") && spoken == phrase) {
        full.append(identifier)
      } else if spoken.hasSuffix(" " + phrase) || spelling.hasSuffix("_" + phrase) {
        endings.append(identifier)
      }
    }
    exact = full
    choices = full.isEmpty ? endings : full
  }
}

extension CodeReply {
  /// Resolve a narrow arithmetic edit only when both the instruction and the
  /// adjacent Python assignments identify the same single counter.
  public static func counterUpdate(
    instruction: String, context: EditorContext?, selectedText: String,
    clarification: ClarificationTurn? = nil
  ) -> CodeReply? {
    guard let context, context.filetype == "python", context.selection.isEmpty,
      selectedText.isEmpty, context.mode == "n" || context.mode == "i", context.column == 0
    else { return nil }
    guard instruction.utf8.count <= 256 else { return nil }
    // Whisper may split one spoken instruction across timestamp segments.
    // Normalize just this local match, leaving the transcript and dictation intact.
    let command = instruction.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      .lowercased()
    let update =
      #/^(?:please +)?(increment|decrement|increase|decrease) +(?:the +)?([a-z][a-z0-9_]*(?: +[a-z0-9_]+)*)[.!?]?$/#
    guard let match = command.wholeMatch(of: update) else { return nil }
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
    let names = CounterMatches(words.joined(separator: " "), in: context.identifiers)
    var matches = names.exact
    if let clarification {
      // Only answer the local name question. A model's follow-up may be
      // about something else, and an answer can also revise the instruction.
      guard names.choices.count >= 2, clarification.answer.utf8.count <= 256,
        variableQuestion(instruction: instruction, context: context, selectedText: selectedText)?
          .clarification == clarification.question
      else { return nil }
      let spoken = clarification.answer.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        .lowercased()
      guard
        let match = spoken.wholeMatch(of: #/^(?:the )?([a-z][a-z0-9_]*(?: [a-z0-9_]+)*)[.!?]?$/#)
      else { return nil }
      matches = names.resolveAnswer(String(match.1))
    }
    guard matches.count == 1, let exact = matches.first,
      exact.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_]*/#) != nil
    else { return nil }

    let lines = context.excerptLines
    let cursor = context.row - context.startLine
    guard lines.indices.contains(cursor), lines[cursor].isEmpty else { return nil }
    // Stop at the first non-assignment. Never bridge a function, selection or
    // expression boundary, or assume a nearby identifier is a numeric binding.
    for line in lines[..<cursor].reversed() {
      // The CR in a Unix buffer can share a grapheme with the excluded LF.
      let statement = line.last == "\r" ? line.dropLast() : line
      guard
        let binding = statement.wholeMatch(
          of: #/([A-Za-z][A-Za-z0-9_]*)[ \t]*=[ \t]*-?[0-9]+[ \t]*/#)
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
    guard selectedText.isEmpty, context?.selection.isEmpty != false else { return nil }
    let command = instruction.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let reference =
      #/^(?:please\s+)?(?:fix|rename|increment|decrement|increase|decrease)\s+(?:it|(?:this|that)(?:\s+variable)?|the\s+variable)(?:\s+by\s+[\p{L}\p{N}_]+)?[.!?]?$/#
    if command.wholeMatch(of: reference) != nil {
      let line = context.flatMap { snapshot -> Substring? in
        let lines = snapshot.excerptLines
        let index = snapshot.row - snapshot.startLine
        return lines.indices.contains(index) ? lines[index] : nil
      }
      if line?.contains(where: { !$0.isWhitespace }) != true {
        return CodeReply(
          code: "", clarification: "Which name or piece of code should I change, and how?")
      }
    }
    guard command.utf8.count <= 256 else { return nil }
    let update =
      #/^(?:please\s+)?(?:increment|decrement|increase|decrease)\s+(the\s+)?([\p{L}][\p{L}\p{N}_]*(?:\s+[\p{L}\p{N}_]+)*?)(?:\s+by\s+[\p{L}\p{N}_]+)?[.!?]?$/#
    guard let match = command.wholeMatch(of: update) else { return nil }
    let noun = match.2.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    if context == nil, match.1 != nil, !noun.contains("_"), !noun.contains(" ") {
      return CodeReply(code: "", clarification: "Which variable name should I use for the \(noun)?")
    }
    guard let context, context.filetype == "python" else { return nil }
    let candidates = CounterMatches(noun, in: context.identifiers)
    guard candidates.choices.count >= 2 else { return nil }
    let examples = candidates.displayed.joined(separator: ", ")
    let choices =
      candidates.choices.count > candidates.displayed.count
      ? examples + ", or another name" : examples
    return CodeReply(code: "", clarification: "Which \(noun) do you mean? \(choices)")
  }
}
