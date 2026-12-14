import Foundation
import Testing

@testable import VoiceCode

@MainActor private func awaitPreview(_ model: AppModel) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while model.busy, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(!model.busy)
}

@MainActor @Test func correctedRequestUsesCurrentSettingsWithoutChangingAnotherDraft() async throws
{
  let broken = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"total = )\",\"clarification\":\"\"}"}}"#)
  defer { broken.stop() }
  let ready = try await ReadinessHTTPFixture.start(
    body: #"{"message":{"content":"{\"code\":\"amount = 0\",\"clarification\":\"\"}"}}"#)
  defer { ready.stop() }
  let model = AppModel(captureTarget: {
    Issue.record("A revision must not recapture the active field")
    return nil
  })
  model.settings.useContext = false
  model.settings.ollama = broken.address
  model.mode = .python
  model.input = "initialize total"
  model.tryInstruction()
  try await awaitPreview(model)
  #expect(model.isError)
  #expect(model.revision == "initialize total")
  #expect(model.result.isEmpty)
  model.input = "unrelated draft"
  model.revision = "initialize amount"
  model.mode = .dictation
  model.settings.ollama = ready.address
  model.retryPythonPreview()
  try await awaitPreview(model)
  #expect(broken.requests.count == 1)
  #expect(ready.requests.count == 1)
  #expect(ready.requests.first?.contains("initialize amount") == true)
  #expect(model.mode == .dictation)
  #expect(model.input == "unrelated draft")
  #expect(model.targetName == "Preview only")
  #expect(model.revision == nil)
  #expect(model.result == "amount = 0")
  #expect(!model.isError)
}

@MainActor @Test func cancelledRetryRestoresDraftAndNewRequestDiscardsIt() async throws {
  let model = AppModel(captureTarget: { nil })
  model.settings.useContext = false
  model.settings.ollama = "invalid"
  model.mode = .python
  model.input = "create a counter"
  model.tryInstruction()
  try await awaitPreview(model)
  #expect(model.revision == model.input)
  model.revision = " \n"
  model.retryPythonPreview()
  #expect(!model.busy)
  model.revision = "use a named counter"
  model.retryPythonPreview()
  model.cancelOperation()
  try await awaitPreview(model)
  #expect(!model.isError)
  #expect(model.revision == "use a named counter")
  model.mode = .dictation
  model.input = "new preview"
  model.tryInstruction()
  try await awaitPreview(model)
  #expect(model.revision == nil)
  #expect(model.result == "new preview")
}
