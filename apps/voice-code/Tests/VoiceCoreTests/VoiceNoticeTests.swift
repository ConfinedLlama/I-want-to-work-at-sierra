import Foundation
import Testing

@testable import VoiceCode

@MainActor private func finishNoticeOperation(_ model: AppModel) async throws {
  let deadline = ContinuousClock.now + .seconds(8)
  while model.busy, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(!model.busy)
}

@MainActor @Test func noticesDistinguishFailureClarificationAndReadyWithoutReadingTheDraft()
  async throws
{
  var notices: [VoiceNotice] = []
  let model = AppModel(captureTarget: { nil }, announce: { notices.append($0) })
  model.settings.useContext = false
  model.mode = .python
  model.input = "Create a private_report function"
  model.settings.ollama = "invalid"
  model.tryInstruction()
  try await finishNoticeOperation(model)
  #expect(notices == [.edit])
  model.input = "Rename it"
  model.tryInstruction()
  try await finishNoticeOperation(model)
  #expect(notices == [.edit, .clarify])
  model.mode = .dictation
  model.input = "private_report"
  model.tryInstruction()
  try await finishNoticeOperation(model)
  #expect(notices == [.edit, .clarify, .preview])
  #expect(notices.allSatisfy { !$0.rawValue.contains("private_report") })
}

@MainActor private final class SilentDevice: RecordingDevice {
  var isRecording: Bool { running }
  let reachedLimit = false
  var level: Float { 0 }
  var running = false
  var failStop = false
  func start(limit: TimeInterval) async throws { running = true }
  func stop() throws -> URL {
    if failStop { throw CocoaError(.fileWriteUnknown) }
    running = false
    return URL(fileURLWithPath: "/unavailable.wav")
  }
  func cleanup() { running = false }
}

@MainActor @Test func recordingDefersSpokenFeedbackUntilTheDeviceIsOff() async throws {
  let device = SilentDevice()
  var notices: [VoiceNotice] = []
  let model = AppModel(
    captureTarget: { nil }, recorder: device,
    announce: {
      #expect(!device.running)
      notices.append($0)
    }, presentOverlay: { _ in })
  model.settings.useContext = false
  model.settings.whisper = ""
  for (finish, failStop) in [(false, false), (true, false), (true, true)] {
    device.failStop = failStop
    notices = []
    model.toggle(deliver: false)
    let deadline = ContinuousClock.now + .seconds(3)
    while model.phase == .preparingRecording, ContinuousClock.now < deadline { await Task.yield() }
    try #require(model.phase == .recording)
    #expect(notices.isEmpty)
    #expect(model.targetName == "Preview only")
    #expect(model.recordingTime == "0:00")
    model.seconds = 111
    #expect(model.recordingTime == "1:51")
    if finish { model.toggle() } else { model.cancelOperation() }
    try await finishNoticeOperation(model)
    if failStop {
      #expect(notices == [.failed])
    } else {
      #expect(notices == (finish ? [.transcribing, .failed] : [.cancelled]))
    }
  }
}
