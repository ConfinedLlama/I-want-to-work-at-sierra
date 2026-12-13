import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@Test(arguments: [307, 308])
func generationDoesNotForwardSourceToRedirectedServices(status: Int) async throws {
  let destination = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"x = 1\",\"clarification\":\"\"}"}}"#)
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
    body: #"{"message":{"content":"{\"code\":\"count += 1\",\"clarification\":\"\"}"}}"#)
  defer { fixture.stop() }
  var settings = await Settings.load()
  settings.ollama = fixture.address
  let reply = try await Models.code(
    instruction: "increment count", settings: settings, context: nil, selectedText: "count = 3")
  #expect(reply.code == "count += 1")
  #expect(fixture.requests.first?.hasPrefix("POST /api/chat ") == true)
}
