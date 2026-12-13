import Foundation
import Testing

@testable import VoiceCore

private final class CallbackSource<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var callback: (@Sendable (Value) -> Void)?
  private var finished = false

  var started: Bool { lock.withLock { callback != nil } }

  func start(_ callback: @escaping @Sendable (Value) -> Void) {
    lock.withLock { self.callback = callback }
  }

  func send(_ value: Value) {
    let callback = lock.withLock { self.callback }
    callback?(value)
  }

  func markFinished() { lock.withLock { finished = true } }

  func waitUntilStarted() async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !started, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(1))
    }
    #expect(started)
  }

  func finishesPromptly() async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !lock.withLock({ finished }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(1))
    }
    return lock.withLock { finished }
  }
}

@Test func callbackCancellationBeforeEntryDoesNotStartOperation() async {
  let source = CallbackSource<Bool>()
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await CancellableCallback.wait(start: source.start)
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(!source.started)
}

@Test func callbackCanCompleteSynchronouslyAndIgnoreDuplicates() async throws {
  let value: Int = try await CancellableCallback.wait { callback in
    callback(42)
    callback(99)
  }
  #expect(value == 42)
}

@Test func callbackRegistrationCanCancelSynchronously() async {
  let task = Task {
    try await CancellableCallback.wait { callback in
      withUnsafeCurrentTask { $0?.cancel() }
      callback(true)
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func callbackCancellationDoesNotWaitForSystemResponse() async throws {
  let source = CallbackSource<Bool>()
  let task = Task {
    defer { source.markFinished() }
    return try await CancellableCallback.wait(start: source.start)
  }
  try await source.waitUntilStarted()
  task.cancel()
  let finished = try await source.finishesPromptly()
  // Release even a broken bridge so a regression fails instead of hanging the test suite.
  source.send(true)
  #expect(finished)
  await #expect(throws: CancellationError.self) { try await task.value }
  source.send(false)
  source.send(true)
}

@Test func callbackCompletionAndCancellationRaceResumesOnlyOnce() async throws {
  for _ in 0..<100 {
    let source = CallbackSource<Int>()
    let task = Task { try await CancellableCallback.wait(start: source.start) }
    try await source.waitUntilStarted()
    await withTaskGroup(of: Void.self) { group in
      group.addTask { source.send(42) }
      group.addTask { task.cancel() }
      group.addTask { source.send(42) }
    }
    do {
      #expect(try await task.value == 42)
    } catch is CancellationError {
      // Either completion or cancellation may win this race.
    }
  }
}

private final class CallbackPayload: Sendable {}

private func sendTemporaryPayload(_ source: CallbackSource<CallbackPayload>) -> () -> Bool {
  let value = CallbackPayload()
  source.send(value)
  return { [weak value] in value == nil }
}

@Test func lateCallbackDoesNotRetainItsPayloadAfterCancellation() async throws {
  let source = CallbackSource<CallbackPayload>()
  let task = Task { try await CancellableCallback.wait(start: source.start) }
  try await source.waitUntilStarted()
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
  let payloadReleased = sendTemporaryPayload(source)
  #expect(payloadReleased())
}
