import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@Test func structuredRepliesRejectConflictingQuestionFields() throws {
  let ambiguous = #"{"code":"x = 3","clarification":"","question":"Which name?"}"#
  #expect(throws: VoiceError.self) { try CodeReply.parse(Data(ambiguous.utf8)) }
  let previous = #"{"code":"","clarification":"Which name?"}"#
  #expect(try CodeReply.parse(Data(previous.utf8)).clarification == "Which name?")
}

@MainActor @Test func generationUsesConsistentRequestAndResponseFields() async throws {
  let fixture = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"\",\"question\":\"Which total?\"}"}}"#)
  defer { fixture.stop() }
  var settings = Settings.load()
  settings.ollama = fixture.address
  for _ in 0..<2 {
    let reply = try await Models.code(
      instruction: "update the total", settings: settings, context: nil, selectedText: "")
    #expect(reply.clarification == "Which total?")
  }
  let bodies = fixture.requests.compactMap { $0.components(separatedBy: "\r\n\r\n").last }
  try #require(bodies.count == 2)
  #expect(bodies[0] == bodies[1])
  struct Schema: Decodable {
    struct Format: Decodable {
      let required: [String]
      let properties: [String: [String: String]]
    }
    let format: Format
  }
  let schema = try JSONDecoder().decode(Schema.self, from: Data(bodies[0].utf8))
  #expect(schema.format.required == ["code", "question"])
  #expect(schema.format.properties == ["code": ["type": "string"], "question": ["type": "string"]])
}

@Test func changingOnlyNeovimSessionKeepsTheSameCodingInput() throws {
  var editor = EditorContext(
    file: "totals.py", filetype: "python", buffer: 1, window: 1001, changedtick: 3, row: 2,
    column: 0, mode: "n", startLine: 1, code: "total = 0\n", selection: "", identifiers: ["total"],
    openFiles: ["totals.py"])
  func prompt(_ editor: EditorContext) throws -> String {
    try CodingPrompt.user(instruction: "increment total", context: editor, selectedText: "")
  }
  editor.sessionID = "session-1"
  let first = try prompt(editor)
  editor.sessionID = "session-2"
  #expect(try prompt(editor) == first)
  // Check the JSON boundary seen by the model, separately from the insertion guard.
  struct Payload: Decodable { let editorContext: EditorContext }
  let sent = try JSONDecoder().decode(Payload.self, from: Data(first.utf8)).editorContext
  #expect(sent.sessionID == nil)
  #expect(sent.file == "totals.py")
  #expect(sent.code == "total = 0\n")
  #expect(sent.identifiers == ["total"])
  #expect(editor.sessionID == "session-2")
  #expect(
    try JSONDecoder().decode(EditorContext.self, from: JSONEncoder().encode(editor)).sessionID
      == "session-2")
}
