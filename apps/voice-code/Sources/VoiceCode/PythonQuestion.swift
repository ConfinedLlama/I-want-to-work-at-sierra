import VoiceCore

/// Retain only the data used in the request, never an old accessibility element or paste target.
struct PythonQuestion: Sendable {
  let instruction: String
  let settings: Settings
  let context: EditorContext?
  let selectedText: String
  var question: String
  var placement: PythonPlacement = .standalone
  var destination: Destination = .focusedApp
  var history: [ClarificationTurn] = []

  mutating func respond(_ answer: String) async throws -> CodeReply {
    history.append(ClarificationTurn(question: question, answer: answer))
    let output = try await Models.code(
      instruction: instruction, settings: settings, context: context, selectedText: selectedText,
      clarifications: history, placement: placement)
    question = output.clarification
    return output
  }
}
