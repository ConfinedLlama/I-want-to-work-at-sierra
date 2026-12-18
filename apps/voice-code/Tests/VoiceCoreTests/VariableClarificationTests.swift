import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

private func counters(
  _ names: [String] = ["order_count", "user_count"], selection: String = "",
  language: String = "python", excerpt: String = "user_count = 9\norder_count = 3\n"
) -> EditorContext {
  EditorContext(
    file: "report.py", filetype: language, buffer: 1, window: 2, changedtick: 3, row: 3,
    column: 0, mode: selection.isEmpty ? "n" : "v", startLine: 1,
    code: excerpt, selection: selection, identifiers: names,
    openFiles: ["report.py"])
}

@MainActor @Test func exactSpokenCounterUpdateCannotBeOverriddenByAnUnnecessaryQuestion()
  async throws
{
  let server = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"\",\"question\":\"Which count?\"}"}}"#)
  defer { server.stop() }
  var settings = Settings.load()
  settings.ollama = server.address
  for (instruction, expected) in [
    ("Increment the user count by 2.", "user_count += 2"),
    ("Increment the user count\nby 2", "user_count += 2"),
    ("Please\tdecrease the order\r\ncount by 3.", "order_count -= 3"),
    ("Please decrease order count by three!", "order_count -= 3"),
    ("Decrement USER_COUNT", "user_count -= 1"),
    ("increase the order count by 012", "order_count += 12"),
  ] {
    let output = try await Models.code(
      instruction: instruction, settings: settings, context: counters(), selectedText: "")
    #expect(output.code == expected)
    #expect(output.clarification.isEmpty)
  }
  #expect(server.requests.isEmpty)
}

@Test func uncertainCounterRequestsStillNeedTheModelOrAQuestion() {
  func answer(
    _ command: String = "increment user count", _ context: EditorContext = counters(),
    selected: String = ""
  ) -> CodeReply? {
    CodeReply.counterUpdate(instruction: command, context: context, selectedText: selected)
  }
  #expect(answer("increment count") == nil)
  #expect(answer("increment user count by twenty three") == nil)
  #expect(answer("increment user count by -2") == nil)
  #expect(answer("increase user count") == nil)
  #expect(answer("increment user count if positive") == nil)
  #expect(answer("increment user count\nprint the result") == nil)
  #expect(answer("increment user count\nby 2\ndecrement order count by 1") == nil)
  #expect(answer("increment user count" + String(repeating: "\n", count: 256)) == nil)
  #expect(answer("increment user count", counters(["USER_COUNT", "user_count"])) == nil)
  #expect(answer("increment user count", counters(language: "lua")) == nil)
  #expect(answer("increment user count", counters(selection: "user_count")) == nil)
  #expect(answer(selected: "user_count") == nil)
  for excerpt in [
    "user_count = 9\ndef run():\n", "user_count = 9\norder_count = 3\nx",
    "user_count = '9'\norder_count = 3\n", "user_count = 0\nuser_count = payload\n",
    "if True:\n    user_count = 1\n",
  ] {
    #expect(answer("increment user count", counters(excerpt: excerpt)) == nil)
  }
}

@Test func vagueEditsWithoutASelectionOrCursorTargetAskInsteadOfGuessing() {
  let unnamed = CodeReply.variableQuestion(
    instruction: "Increment the count.", context: nil, selectedText: "")
  #expect(unnamed?.clarification.isEmpty == false)
  #expect(
    CodeReply.variableQuestion(
      instruction: "Increment the user_count.", context: nil, selectedText: "") == nil)
  for request in ["Fix this.", "Increment that variable by 3.", "Rename it!"] {
    for context in [nil, counters()] {
      let reply = CodeReply.variableQuestion(
        instruction: request, context: context, selectedText: "")
      #expect(reply?.code.isEmpty == true)
      #expect(reply?.clarification.isEmpty == false)
    }
    for context in [counters(selection: "order_count"), counters(excerpt: "x = 1\ny = 2\nx")] {
      #expect(
        CodeReply.variableQuestion(instruction: request, context: context, selectedText: "") == nil)
    }
    #expect(
      CodeReply.variableQuestion(instruction: request, context: nil, selectedText: "target") == nil)
  }
}

@MainActor @Test func ambiguousUpdateAsksBeforeCallingTheModelOrDelivering() async throws {
  let server = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"order_count += 2\",\"question\":\"\"}"}}"#)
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
  #expect(server.requests.isEmpty)
  #expect(reply.code == "order_count += 2")
}

@Test func clarificationMustOnlySupplyTheMissingCounterName() throws {
  let context = counters()
  let request = "Decrement the count by 4."
  let prompt = try #require(
    CodeReply.variableQuestion(instruction: request, context: context, selectedText: ""))
  func resolve(_ answer: String, question: String? = nil) -> String? {
    CodeReply.counterUpdate(
      instruction: request, context: context, selectedText: "",
      clarification: ClarificationTurn(question: question ?? prompt.clarification, answer: answer)
    )?.code
  }
  #expect(resolve("The user\ncount.") == "user_count -= 4")
  #expect(resolve("order_count") == "order_count -= 4")
  #expect(resolve("First!") == "order_count -= 4")
  #expect(resolve("The SECOND\none.") == "user_count -= 4")
  #expect(resolve("the third one") == nil)
  #expect(resolve("second one by 7") == nil)
  #expect(resolve("second", question: "What amount?") == nil)
  #expect(resolve("order_count", question: "What amount?") == nil)
  for answer in ["count", "order count by 7", "user", "other count", "order_count; pass"] {
    #expect(resolve(answer) == nil)
  }
}

@Test func ordinalRepliesOnlySelectVisibleUnambiguousChoices() throws {
  func answer(_ text: String, in context: EditorContext, noun: String = "count") throws -> String? {
    let request = "Increment the \(noun)."
    let question = try #require(
      CodeReply.variableQuestion(instruction: request, context: context, selectedText: ""))
    return CodeReply.counterUpdate(
      instruction: request, context: context, selectedText: "",
      clarification: ClarificationTurn(question: question.clarification, answer: text)
    )?.code
  }
  let many = counters(["a_count", "b_count", "c_count", "user_count", "order_count"])
  #expect(try answer("Fourth one.", in: many) == "user_count += 1")
  #expect(try answer("the fifth one", in: many) == nil)
  #expect(try answer("order count", in: many) == "order_count += 1")
  let literal = counters(
    ["second_one", "other_one"], excerpt: "second_one = 1\nother_one = 2\n")
  #expect(try answer("the second one", in: literal, noun: "one") == nil)
  #expect(try answer("second_one", in: literal, noun: "one") == "second_one += 1")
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

@Test func carriageReturnsDoNotShiftTheSpokenCounterTarget() {
  let onBlank = counters(excerpt: "order_count = 3\r\nuser_count = 9\n")
  let update = CodeReply.counterUpdate(
    instruction: "increment user count", context: onBlank, selectedText: "")
  #expect(update?.code == "user_count += 1")
  #expect(
    CodeReply.counterUpdate(
      instruction: "increment order count", context: onBlank, selectedText: "")?.code
      == "order_count += 1")
  let onName = counters(excerpt: "# counts\r\norder_count = 3\nuser_count = 9\n")
  #expect(
    CodeReply.variableQuestion(
      instruction: "rename it", context: onName, selectedText: "") == nil)
}

@Test func sharedSpokenSpellingsNeverPickOneCounterSilently() throws {
  let context = counters(
    ["userCount", "user_count", "discount"], excerpt: "userCount = 1\nuser_count = 2\n")
  let instruction = "Increment the user count."
  let question = try #require(
    CodeReply.variableQuestion(instruction: instruction, context: context, selectedText: ""))
  #expect(question.clarification.contains("userCount, user_count"))
  #expect(
    CodeReply.counterUpdate(instruction: instruction, context: context, selectedText: "") == nil)
  let answer = ClarificationTurn(question: question.clarification, answer: "user_count")
  let result = CodeReply.counterUpdate(
    instruction: instruction, context: context, selectedText: "", clarification: answer)
  #expect(result?.code == "user_count += 1")
  #expect(
    SpeechInput.whisperPrompt(identifiers: ["HTTPRequestCount", "http_request_count", "webID"])
      == "HTTP Request Count, web ID.")
}
