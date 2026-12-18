import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@MainActor private final class RecorderProbe: RecordingDevice {
  var isRecording = true
  var reachedLimit = false
  var level: Float { 0 }
  var starts = 0
  var finishes = 0
  var cleanups = 0

  var limits: [TimeInterval] = []
  func start(limit: TimeInterval) async throws {
    starts += 1
    limits.append(limit)
  }
  func cleanup() { cleanups += 1 }
  func stop() throws -> URL {
    finishes += 1
    // Reach the real stop boundary without opening a device or invoking a model.
    throw VoiceError.message("Test recording stopped")
  }

  var now = ContinuousClock.now
  var eventTime: TimeInterval = 0
  func model() -> AppModel {
    let model = AppModel(
      captureTarget: { nil }, recorder: self, recordingClock: { self.now },
      shortcutClock: { self.eventTime }, presentOverlay: { _ in }
    )
    model.settings.useContext = false
    return model
  }
}

@MainActor @Test func anAbortedRecordingKeepsTheLastPreviewAndUnansweredQuestion() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.input = "Keep this draft"
  model.tryInstruction()
  try await waitForPhase(.ready, on: model)
  model.shortcut(.record, down: true, time: 0)
  model.shortcut(.record, down: false, time: 0.5)
  try await waitForPhase(.ready, on: model)
  #expect(model.result == "Keep this draft")
  #expect(model.transcript == "Keep this draft")

  model.mode = .python
  model.input = "Rename it"
  model.tryInstruction()
  try await waitForPhase(.ready, on: model)
  let question = try #require(model.pendingQuestion?.question)
  model.answer = "the user count"
  model.toggle(deliver: false)
  try await waitForPhase(.recording, on: model)
  model.cancelOperation()
  #expect(model.pendingQuestion?.question == question)
  #expect(model.answer == "the user count")
  #expect(model.transcript == "Rename it")
}

@MainActor @Test func interruptedInputStopsListeningAndCanImmediatelyRestart() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.record, down: true, time: 1)
  try await waitForPhase(.recording, on: model)
  recorder.isRecording = false
  try await waitForPhase(.ready, on: model)
  #expect(model.isError)
  #expect(model.message.contains("microphone"))
  #expect(recorder.finishes == 0)
  #expect(recorder.cleanups == 1)
  #expect(model.result.isEmpty)
  model.shortcut(.record, down: false, time: 2)
  recorder.isRecording = true
  model.toggle(deliver: false)
  try await waitForPhase(.recording, on: model)
  #expect(!model.isError)
  #expect(recorder.starts == 2)
  model.cancelOperation()
}

@MainActor @Test func interruptedInputCannotSendAPartialClipOnKeyRelease() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.record, down: true, time: 1)
  try await waitForPhase(.recording, on: model)
  recorder.isRecording = false
  model.shortcut(.record, down: false, time: 2)
  #expect(model.phase == .ready)
  #expect(recorder.finishes == 0)
  #expect(recorder.cleanups == 1)
  #expect(model.message.contains("microphone"))
}

@MainActor @Test func deviceDeadlineBeforeTheFinalTickStillFinishesAudio() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.toggle(deliver: false)
  try await waitForPhase(.recording, on: model)
  recorder.now += .seconds(119) + .milliseconds(975)
  recorder.reachedLimit = Recorder.isComplete(frames: 1_919_600, rate: 16_000, limit: 120)
  recorder.isRecording = false
  try await waitForPhase(.ready, on: model)
  #expect(recorder.finishes == 1)
  #expect(recorder.cleanups == 1)
  #expect(!Recorder.isComplete(frames: 16_000, rate: 16_000, limit: 120))
  #expect(!Recorder.isComplete(frames: 0, rate: 0, limit: 120))
}

@MainActor @Test func delayedMeterUsesElapsedTimeAndStopsAtTheDeviceLimit() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.toggle(deliver: false)
  try await waitForPhase(.recording, on: model)
  #expect(recorder.limits == [120])
  recorder.now += .seconds(119) + .milliseconds(995)
  let deadline = ContinuousClock.now + .seconds(3)
  while model.seconds == 0, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(model.seconds == 119)
  #expect(model.phase == .recording)
  recorder.now += .seconds(9)
  try await waitForPhase(.ready, on: model)
  #expect(model.seconds == 120)
  #expect(model.isError)
  #expect(model.message == "Test recording stopped")
  #expect(recorder.finishes == 1)
  #expect(recorder.cleanups == 1)
}

@MainActor @Test func immediatelyRestartingDoesNotInheritAnOldDeadline() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.toggle(deliver: false)
  try await waitForPhase(.recording, on: model)
  recorder.now += .seconds(119)
  model.cancelOperation()
  model.toggle(deliver: false)
  try await waitForPhase(.recording, on: model)
  recorder.now += .seconds(2)
  let deadline = ContinuousClock.now + .seconds(3)
  while model.seconds == 0, ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(model.seconds == 2)
  #expect(model.phase == .recording)
  #expect(recorder.finishes == 0)
  model.cancelOperation()
}

@MainActor private func waitForPhase(_ phase: Phase, on model: AppModel) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(3))
  while model.phase != phase, ContinuousClock.now < deadline { await Task.yield() }
  try #require(model.phase == phase)
}

@MainActor @Test func shortTapRecordsUntilSecondPressEvenWithKeyRepeat() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.record, down: true, time: 10)
  model.shortcut(.record, down: false, time: 10.299)
  try await waitForPhase(.recording, on: model)
  #expect(recorder.starts == 1)
  #expect(recorder.finishes == 0)
  model.shortcut(.record, down: true, time: 12)
  model.shortcut(.record, down: true, time: 12.5)
  model.shortcut(.record, down: false, time: 13)
  #expect(recorder.finishes == 1)
  #expect(recorder.cleanups == 1)
  #expect(model.phase == .ready)
}

@MainActor @Test func holdFinishesOnceOnRelease() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.record, down: true, time: 2)
  try await waitForPhase(.recording, on: model)
  model.shortcut(.record, down: true, time: 2.25)
  model.shortcut(.mode, down: true, time: 2.26)
  model.shortcut(.mode, down: false, time: 2.27)
  #expect(model.mode == .dictation)
  #expect(recorder.finishes == 0)
  model.shortcut(.record, down: false, time: 2.3)
  model.shortcut(.record, down: false, time: 3)
  #expect(recorder.finishes == 1)
  #expect(model.phase == .ready)
}

@MainActor @Test func releaseBeforePreparationCancelsInsteadOfStartingLate() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.record, down: true, time: 0)
  model.shortcut(.record, down: false, time: 1)
  try await waitForPhase(.ready, on: model)
  #expect(recorder.starts == 0)
  #expect(recorder.finishes == 0)
  #expect(recorder.cleanups == 1)
  #expect(!model.isError)
}

@MainActor @Test func staleReleaseCannotStopANewMenuRecording() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.record, down: true, time: 6)
  try await waitForPhase(.recording, on: model)
  model.cancelOperation()
  model.toggle(deliver: false)
  try await waitForPhase(.recording, on: model)
  model.shortcut(.record, down: false, time: 8)
  #expect(model.phase == .recording)
  #expect(recorder.starts == 2)
  #expect(recorder.finishes == 0)
  model.cancelOperation()
}

@MainActor @Test func modeShortcutChangesOncePerPressAndIgnoresBusyPreview() async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.mode, down: true, time: 1)
  model.shortcut(.mode, down: true, time: 2)
  model.shortcut(.mode, down: false, time: 3)
  #expect(model.mode == .python)
  model.mode = .dictation
  model.input = "a preview"
  model.tryInstruction()
  model.shortcut(.record, down: true, time: 4)
  model.shortcut(.record, down: false, time: 5)
  try await waitForPhase(.ready, on: model)
  #expect(model.result == "a preview")
  #expect(recorder.starts == 0)
}

@MainActor @Test(arguments: [true, false])
func shortcutFinishQueuedDuringStartupDiscardsTheClip(held: Bool) async throws {
  let recorder = RecorderProbe()
  let model = recorder.model()
  model.shortcut(.record, down: true, time: 10)
  if !held { model.shortcut(.record, down: false, time: 10.1) }
  recorder.eventTime = 10.5
  try await waitForPhase(.recording, on: model)
  // The event loop was busy starting the microphone. The release or
  // second tap occurred before Listening, despite reaching us after it.
  model.shortcut(.record, down: !held, time: 10.4)
  if !held { model.shortcut(.record, down: false, time: 10.6) }
  #expect(model.phase == .ready)
  #expect(!model.isError)
  #expect(recorder.finishes == 0)
  #expect(recorder.cleanups == 1)

  recorder.eventTime = 11.2
  model.shortcut(.record, down: true, time: 11)
  try await waitForPhase(.recording, on: model)
  model.shortcut(.record, down: false, time: 11.5)
  #expect(recorder.finishes == 1)
}
