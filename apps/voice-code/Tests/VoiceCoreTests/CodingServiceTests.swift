import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@Test(arguments: [307, 308])
func generationDoesNotForwardSourceToRedirectedServices(status: Int) async throws {
  let destination = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"x = 1\",\"question\":\"\"}"}}"#)
  defer { destination.stop() }
  let fixture = try await ReadinessHTTPFixture.start(
    body: "private server details", status: status,
    headers: ["Location": destination.address + "/api/chat"])
  defer { fixture.stop() }
  var settings = await Settings.load()
  settings.ollama = fixture.address
  do {
    _ = try await Models.code(
      instruction: "increment count", settings: settings, context: nil, selectedText: "count = 3")
    Issue.record("Generation must reject a redirected response")
  } catch {
    #expect(error.localizedDescription.contains("Ollama"))
    #expect(!error.localizedDescription.contains("private server details"))
  }
  #expect(fixture.requests.count == 1)
  #expect(fixture.requests.first?.contains("count = 3") == true)
  #expect(destination.requests.isEmpty)
}

@Test func generationAcceptsDirectLocalResponse() async throws {
  let fixture = try await ReadinessHTTPFixture.start(
    body:
      #"{"done":true,"done_reason":"stop","message":{"content":"{\"code\":\"count += 1\",\"question\":\"\"}"}}"#
  )
  defer { fixture.stop() }
  var settings = await Settings.load()
  settings.ollama = fixture.address
  let reply = try await Models.code(
    instruction: "increment count", settings: settings, context: nil, selectedText: "count = 3")
  #expect(reply.code == "count += 1")
  #expect(fixture.requests.first?.hasPrefix("POST /api/chat ") == true)
}

@MainActor
@Test(arguments: [
  #"{"done":true,"message":{"content":"invalid"}}"#,
  "invalid",
  #"{"done":false,"message":{"content":"{\"code\":\"total = 0\",\"question\":\"\"}"}}"#,
  #"{"done":true,"done_reason":"length","message":{"content":"{\"code\":\"total = 0\",\"question\":\"\"}"}}"#,
  #"{"done":true,"done_reason":"length","message":{"content":"{\"code\":\"total ="}}"#,
])
func unfinishedGenerationCannotBeDeliveredEvenWhenItParses(body: String) async throws {
  let fixture = try await ReadinessHTTPFixture.start(body: body)
  defer { fixture.stop() }
  var settings = Settings.load()
  settings.ollama = fixture.address
  let instruction = "initialize total and print it"
  do {
    _ = try await PipelineCoordinator.run(
      transcript: instruction, mode: .python, intent: .insert,
      generate: {
        try await Models.code(
          instruction: $0, settings: settings, context: nil, selectedText: "")
      }, deliver: { _ in Issue.record("An explicitly unfinished reply reached insertion") })
    Issue.record("Incomplete Python should be rejected")
  } catch {
    #expect(error.localizedDescription.contains("retry"))
  }
  let model = AppModel(captureTarget: { nil })
  model.settings = settings
  model.settings.useContext = false
  model.mode = .python
  model.input = instruction
  model.tryInstruction()
  let deadline = ContinuousClock.now + .seconds(8)
  while model.busy && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(!model.busy)
  #expect(model.result.isEmpty)
  #expect(model.isError && model.revision == instruction)
  #expect(model.message.contains("Ollama"))
}
