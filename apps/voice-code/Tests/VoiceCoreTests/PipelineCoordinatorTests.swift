import Foundation
import Testing

@testable import VoiceCore

@MainActor @Test func dictationPreservesWordsAndDoesNotCallCodingModel() async throws {
  var delivered: [String] = []
  let result = try await PipelineCoordinator.run(
    transcript: "Hello, user_count!", mode: .dictation, intent: .insert,
    generate: { _ in
      Issue.record("Dictation must not invoke a model")
      throw CancellationError()
    },
    deliver: { delivered.append($0) })
  #expect(result.text == "Hello, user_count!")
  #expect(delivered == ["Hello, user_count!"])
}

@MainActor @Test func pythonPreviewGeneratesButCannotInsert() async throws {
  var instructions: [String] = []
  let result = try await PipelineCoordinator.run(
    transcript: "increment user count", mode: .python, intent: .preview,
    generate: { instruction in
      instructions.append(instruction)
      return try CodeReply.parse(Data(#"{"code":"user_count += 1","clarification":""}"#.utf8))
    }, deliver: { _ in Issue.record("A preview must never deliver") })
  #expect(instructions == ["increment user count"])
  #expect(result.text == "user_count += 1")
}

@MainActor @Test func clarificationNeverReplacesSelectedText() async throws {
  let result = try await PipelineCoordinator.run(
    transcript: "increment that count", mode: .python, intent: .insert,
    generate: { _ in
      try CodeReply.parse(Data(#"{"code":"","clarification":"Which count?"}"#.utf8))
    }, deliver: { _ in Issue.record("Clarifications must not be inserted") })
  #expect(result.text.isEmpty)
  #expect(result.clarification == "Which count?")
}

@MainActor @Test func failedGenerationDoesNotDeliver() async {
  await #expect(throws: VoiceError.self) {
    try await PipelineCoordinator.run(
      transcript: "create a function", mode: .python, intent: .insert,
      generate: { _ in throw VoiceError.message("Offline") },
      deliver: { _ in Issue.record("Failed generation must not deliver") })
  }
}

@MainActor @Test func cancelledGenerationCannotDeliverLateOutput() async {
  let work = Task { @MainActor in
    try await PipelineCoordinator.run(
      transcript: "increment count", mode: .python, intent: .insert,
      generate: { _ in
        withUnsafeCurrentTask { $0?.cancel() }
        return try CodeReply.parse(Data(#"{"code":"count += 1","clarification":""}"#.utf8))
      }, deliver: { _ in Issue.record("Cancelled output must not deliver") })
  }
  await #expect(throws: CancellationError.self) { try await work.value }
}

@MainActor @Test func whitespaceClarificationCannotSuppressGeneratedCode() async throws {
  var delivered: [String] = []
  let output = try await PipelineCoordinator.run(
    transcript: "increment count", mode: .python, intent: .insert,
    generate: { _ in
      try CodeReply.parse(Data(#"{"code":"count += 1\n","clarification":" \n\t "}"#.utf8))
    }, deliver: { delivered.append($0) })
  #expect(output.clarification == nil)
  #expect(delivered == ["count += 1\n"])
}
