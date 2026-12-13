import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

private func counters(
  _ names: [String] = ["order_count", "user_count"], selection: String = "",
  language: String = "python"
) -> EditorContext {
  EditorContext(
    file: "report.py", filetype: language, buffer: 1, window: 2, changedtick: 3, row: 3,
    column: 0, mode: selection.isEmpty ? "n" : "v", startLine: 1,
    code: "user_count = 9\norder_count = 3\n", selection: selection, identifiers: names,
    openFiles: ["report.py"])
}

@MainActor @Test func ambiguousUpdateAsksBeforeCallingTheModelOrDelivering() async throws {
  let server = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"order_count += 2\",\"clarification\":\"\"}"}}"#)
  defer { server.stop() }
  var settings = Settings.load()
  settings.ollama = server.address
  let instruction = "Increment the count by two."
  let output = try await PipelineCoordinator.run(
    transcript: instruction, mode: .python, intent: .insert,
    generate: { text in
      try await Models.code(
        instruction: text, settings: settings, context: counters(), selectedText: "")
    }, deliver: { _ in Issue.record("An ambiguous edit must not be inserted") })
  #expect(server.requests.isEmpty)
  #expect(output.text.isEmpty)
  let question = try #require(output.clarification)
  #expect(question.contains("user_count"))
  #expect(question.contains("order_count"))
  var pending = PythonQuestion(
    instruction: instruction, settings: settings, context: counters(), selectedText: "",
    question: question)
  let reply = try await pending.respond("order_count")
  #expect(server.requests.count == 1)
  #expect(reply.code == "order_count += 2")
}

@Test func ambiguousUpdateRequiresMultipleSuffixMatchesAndNoExplicitTarget() {
  func needsAnswer(_ text: String, _ context: EditorContext = counters(), selected: String = "")
    -> Bool
  {
    CodeReply.variableQuestion(instruction: text, context: context, selectedText: selected) != nil
  }
  #expect(needsAnswer("Please decrease the count by 1!"))
  #expect(needsAnswer("decrement count"))
  #expect(needsAnswer("Increase the price", counters(["item_price", "base_price"])))
  #expect(!needsAnswer("increment user count"))
  #expect(!needsAnswer("increment user_count"))
  #expect(!needsAnswer("increment count", counters(["user_count", "discount"])))
  #expect(!needsAnswer("increment count", counters(["user_count", "retry_count", "count"])))
  #expect(!needsAnswer("increment count", counters(selection: "user_count")))
  #expect(!needsAnswer("increment count", selected: "order_count"))
  #expect(!needsAnswer("increment count", counters(language: "lua")))
  #expect(!needsAnswer("create a function to increment count"))
  #expect(!needsAnswer("increment count in the user object"))
}
