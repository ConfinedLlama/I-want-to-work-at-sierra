import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

private let firstQuestion =
  #"{"message":{"content":"{\"code\":\"\",\"question\":\"Which count?\"}"}}"#
private let secondQuestion =
  #"{"message":{"content":"{\"code\":\"\",\"question\":\"By how much?\"}"}}"#
private let completed =
  #"{"message":{"content":"{\"code\":\"user_count += 2\",\"question\":\"\"}"}}"#

private struct SentInstruction: Decodable {
  let instruction: String
  let editorContext: EditorContext?
  let selectedText: String
  let clarifications: [ClarificationTurn]?

  static func last(in server: ReadinessHTTPFixture) throws -> SentInstruction {
    struct Request: Decodable {
      let model: String
      let messages: [[String: String]]
    }
    let raw = try #require(server.requests.last)
    let body = try #require(raw.components(separatedBy: "\r\n\r\n").last)
    let request = try JSONDecoder().decode(Request.self, from: Data(body.utf8))
    #expect(request.model == "fixture")
    let message = try #require(request.messages.last)
    #expect(message["role"] == "user")
    let user = try #require(message["content"])
    return try JSONDecoder().decode(Self.self, from: Data(user.utf8))
  }
}

@MainActor private func waitForPreview(_ model: AppModel) async throws {
  let deadline = ContinuousClock.now + .seconds(5)
  while model.busy && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(!model.busy)
}

@MainActor private func askForCount(_ server: ReadinessHTTPFixture) async throws -> AppModel {
  let model = AppModel(captureTarget: {
    Issue.record("A preview tried to capture the focused selection.")
    return nil
  })
  model.mode = .python
  model.settings.useContext = false
  model.settings.ollama = server.address
  model.settings.codingModel = "fixture"
  model.input = "increment count"
  model.tryInstruction()
  try await waitForPreview(model)
  try #require(model.pendingQuestion?.question == "Which count?")
  #expect(model.result.isEmpty)
  #expect(try SentInstruction.last(in: server).clarifications == nil)
  return model
}

@MainActor @Test func followUpAnswersUseOriginalInstructionModelAndPreviewOnly() async throws {
  let server = try await ReadinessHTTPFixture.start(
    body: firstQuestion, nextBodies: [secondQuestion, completed])
  defer { server.stop() }
  let model = try await askForCount(server)
  model.input = "a different task"
  model.mode = .dictation
  model.destination = .neovim
  model.settings.ollama = "invalid"
  model.settings.codingModel = "changed"
  model.answer = "   user_count\n"
  model.answerQuestion()
  model.answerQuestion()
  try await waitForPreview(model)
  #expect(model.pendingQuestion?.question == "By how much?")
  #expect(model.answer.isEmpty)
  model.answer = "two"
  model.answerQuestion()
  try await waitForPreview(model)
  #expect(server.requests.count == 3)
  let sent = try SentInstruction.last(in: server)
  #expect(sent.instruction == "increment count")
  #expect(
    sent.clarifications == [
      ClarificationTurn(question: "Which count?", answer: "user_count"),
      ClarificationTurn(question: "By how much?", answer: "two"),
    ])
  #expect(model.result == "user_count += 2")
  #expect(model.pendingQuestion == nil)
  #expect(model.answer.isEmpty)
  #expect(model.message.contains("Ready to copy"))
}

@MainActor @Test func followUpTransmitsTheOriginalSelectionAndIdentifierSnapshot() async throws {
  let server = try await ReadinessHTTPFixture.start(body: completed)
  defer { server.stop() }
  var settings = Settings.load()
  settings.ollama = server.address
  settings.codingModel = "fixture"
  let context = EditorContext(
    file: "report.py", filetype: "python", buffer: 1, window: 2, changedtick: 3, row: 1,
    column: 0, mode: "v", startLine: 1, code: "user_count = 0", selection: "user_count",
    identifiers: ["user_count", "order_count"], openFiles: ["report.py"])
  var pending = PythonQuestion(
    instruction: "increment count by two", settings: settings, context: context,
    selectedText: "Selected in target", question: "Which count?")
  let output = try await pending.respond("user_count")
  #expect(output.code == "user_count += 2")
  let sent = try SentInstruction.last(in: server)
  #expect(sent.editorContext == context)
  #expect(sent.selectedText == "Selected in target")
}

@MainActor @Test func answersCheckIndentationOnlyForTheOriginalNeovimDestination() async throws {
  let code = #"{"message":{"content":"{\"code\":\"x = 1\\n    y = 2\",\"question\":\"\"}"}}"#
  let server = try await ReadinessHTTPFixture.start(body: code, nextBodies: [code])
  defer { server.stop() }
  var settings = Settings.load()
  settings.ollama = server.address
  let context = EditorContext(
    file: "report.py", filetype: "python", buffer: 1, window: 2, changedtick: 3, row: 2,
    column: 4, mode: "i", startLine: 1, code: "def f():\n    ", selection: "",
    identifiers: ["f"], openFiles: [])
  var question = PythonQuestion(
    instruction: "set two variables", settings: settings, context: context, selectedText: "",
    question: "Which names?")
  var editor = question
  editor.placement = PythonPlacement(neovim: context)
  let reply = try await editor.respond("x and y")
  #expect(reply.code == "x = 1\n    y = 2")
  // A chat can use the same editor hints without inheriting the editor's indentation.
  await #expect(throws: VoiceError.self) {
    _ = try await question.respond("x and y")
  }
}

@MainActor @Test func cancelledOrFailedAnswersCanBeRetriedWithoutDuplicatingHistory() async throws {
  let server = try await ReadinessHTTPFixture.start(
    body: firstQuestion, nextBodies: ["invalid", completed])
  defer { server.stop() }
  let model = try await askForCount(server)
  model.answer = "user_count by two"
  model.answerQuestion()
  model.cancelOperation()
  try await waitForPreview(model)
  #expect(!model.isError)
  #expect(server.requests.count == 1)
  #expect(model.answer == "user_count by two")
  model.answerQuestion()
  try await waitForPreview(model)
  #expect(model.isError)
  #expect(model.result.isEmpty)
  #expect(model.answer == "user_count by two")
  #expect(model.pendingQuestion?.history.isEmpty == true)
  model.answerQuestion()
  try await waitForPreview(model)
  #expect(!model.isError)
  #expect(model.result == "user_count += 2")
  #expect(try SentInstruction.last(in: server).clarifications?.count == 1)
}

@MainActor @Test func repeatedQuestionsStopAfterThreeAnswers() async throws {
  let server = try await ReadinessHTTPFixture.start(body: firstQuestion)
  defer { server.stop() }
  let model = try await askForCount(server)
  for _ in 1...4 {
    model.answer = "user_count"
    model.answerQuestion()
    try await waitForPreview(model)
  }
  #expect(server.requests.count == 4)
  #expect(model.pendingQuestion == nil)
  #expect(model.isError)
  #expect(model.result.isEmpty)
}

@MainActor @Test func invalidAnswersAndDismissalDoNotSendData() async throws {
  let server = try await ReadinessHTTPFixture.start(body: firstQuestion)
  defer { server.stop() }
  let model = try await askForCount(server)
  model.answer = " \n"
  model.answerQuestion()
  #expect(!model.busy)
  model.answer = String(repeating: "é", count: 1025)
  model.answerQuestion()
  #expect(!model.busy)
  #expect(model.isError)
  model.dismissQuestion()
  #expect(model.answer.isEmpty)
  #expect(model.pendingQuestion == nil)
  #expect(server.requests.count == 1)
}

@MainActor @Test func newPreviewDiscardsThePreviousQuestionAndAnswer() async throws {
  let server = try await ReadinessHTTPFixture.start(body: firstQuestion)
  defer { server.stop() }
  let model = try await askForCount(server)
  model.answer = "unfinished answer"
  model.mode = .dictation
  model.input = "new message"
  model.tryInstruction()
  try await waitForPreview(model)
  #expect(model.answer.isEmpty)
  #expect(model.pendingQuestion == nil)
  #expect(model.result == "new message")
  #expect(server.requests.count == 1)
}
