import Foundation

/// Detaches a cancelled task from a callback API whose underlying operation cannot be cancelled.
/// Cancellation ends the wait without dismissing system dialogs or stopping an operation already started.
/// Late and duplicate callbacks are ignored.
public enum CancellableCallback {
  public static func wait<Value: Sendable>(
    start: @Sendable (@escaping @Sendable (Value) -> Void) -> Void
  ) async throws -> Value {
    try Task.checkCancellation()
    let waiter = CallbackWaiter<Value>()
    return try await withTaskCancellationHandler {
      let value = try await withCheckedThrowingContinuation { continuation in
        guard waiter.install(continuation) else { return }
        start { [weak waiter] value in waiter?.complete(value) }
      }
      try Task.checkCancellation()
      return value
    } onCancel: {
      waiter.cancel()
    }
  }
}

// The lock protects both continuation installation and its single terminal transition.
// Resuming outside the lock permits a synchronous or reentrant callback without deadlock.
private final class CallbackWaiter<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Value, any Error>?
  private var finished = false

  func install(_ continuation: CheckedContinuation<Value, any Error>) -> Bool {
    let installed = lock.withLock {
      guard !finished else { return false }
      self.continuation = continuation
      return true
    }
    if !installed { continuation.resume(throwing: CancellationError()) }
    return installed
  }

  func complete(_ value: Value) { finish(.success(value)) }

  func cancel() { finish(.failure(CancellationError())) }

  private func finish(_ result: Result<Value, any Error>) {
    let continuation = lock.withLock {
      guard !finished else { return nil as CheckedContinuation<Value, any Error>? }
      // Cancellation can arrive before install; install then resumes its continuation with cancellation.
      finished = true
      let continuation = self.continuation
      self.continuation = nil
      return continuation
    }
    continuation?.resume(with: result)
  }
}
