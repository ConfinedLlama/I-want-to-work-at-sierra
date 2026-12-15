import Darwin
import Foundation

public enum ShellFreeProcess {
  /// Returns only after the child exits and its temporary output is removed.
  /// Cancellation throws CancellationError after terminating and reaping the child.
  public static func run(executable: String, arguments: [String], timeout: TimeInterval = 120)
    async throws -> String
  {
    try Task.checkCancellation()
    guard timeout.isFinite, timeout > 0 else {
      throw VoiceError.message("The process timeout must be a positive, finite duration.")
    }
    // The detached worker keeps process launch, file I/O and termination waits off the caller's actor.
    // Explicit forwarding preserves cancellation across that detached-task boundary.
    let worker = Task.detached {
      try await execute(executable: executable, arguments: arguments, timeout: timeout)
    }
    return try await withTaskCancellationHandler {
      let output = try await worker.value
      try Task.checkCancellation()
      return output
    } onCancel: {
      worker.cancel()
    }
  }

  private static func execute(executable: String, arguments: [String], timeout: TimeInterval)
    async throws -> String
  {
    try Task.checkCancellation()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let output = directory.appendingPathComponent("stdout")
    let errors = directory.appendingPathComponent("stderr")
    // File-backed output avoids pipe deadlocks when a model emits large diagnostics.
    FileManager.default.createFile(
      atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600])
    FileManager.default.createFile(
      atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600])
    let outHandle = try FileHandle(forWritingTo: output)
    let errHandle = try FileHandle(forWritingTo: errors)
    defer {
      try? outHandle.close()
      try? errHandle.close()
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = outHandle
    process.standardError = errHandle
    try Task.checkCancellation()
    try process.run()
    defer { terminateAndReap(process) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
    while process.isRunning {
      try Task.checkCancellation()
      if ContinuousClock.now >= deadline {
        throw VoiceError.message(
          "The operation timed out. Check the model and connection, then retry.")
      }
      try await Task.sleep(for: .milliseconds(30))
    }
    try Task.checkCancellation()
    // Foundation already observed the exit. Waiting again can start a nested run loop
    // on a different Swift worker and hang even though the child was reaped.
    guard process.terminationStatus == 0 else {
      let detail = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
      throw VoiceError.message(
        "\(URL(fileURLWithPath: executable).lastPathComponent) failed: \(detail.suffix(1500))")
    }
    return try String(contentsOf: output, encoding: .utf8)
  }

  private static func terminateAndReap(_ process: Process) {
    if process.isRunning {
      process.terminate()
      let deadline = ContinuousClock.now.advanced(by: .milliseconds(250))
      // Cleanup must complete even when the task is cancelled, so it cannot use Task.sleep.
      // This bounded wait runs only on the detached worker, never on the UI actor.
      while process.isRunning && ContinuousClock.now < deadline { usleep(10_000) }
      if process.isRunning {
        kill(process.processIdentifier, SIGKILL)
        while process.isRunning { usleep(10_000) }
      }
    }
  }
}
