import Darwin
import Foundation
import Testing

@testable import VoiceCore

@Test func quickCommandsReturnTheirOwnOutputAcrossWorkerResumptions() async throws {
  // Repeated short children can exit between an asynchronous poll and its resumption.
  // Each output is unique so a lost handoff or a crossed descriptor fails this check.
  let values = try await withThrowingTaskGroup(of: [String].self) { group in
    for worker in 0..<4 {
      group.addTask {
        var results: [String] = []
        for sequence in 0..<6 {
          let value = "\(worker)-\(sequence)"
          results.append(
            try await ShellFreeProcess.run(
              executable: "/usr/bin/printf", arguments: ["%s", value], timeout: 5))
        }
        return results
      }
    }
    var all: [String] = []
    for try await batch in group { all += batch }
    return all
  }
  #expect(
    values.sorted()
      == (0..<4).flatMap { worker in
        (0..<6).map { "\(worker)-\($0)" }
      })
}

private struct ProcessReceipt: Decodable {
  let pid: Int32
  let output: String
  let ignoresTermination: Bool
}

private struct ProcessFixture {
  let directory: URL
  let receiptURL: URL

  init() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    receiptURL = directory.appendingPathComponent("receipt.json")
  }

  func cleanup() { try? FileManager.default.removeItem(at: directory) }

  // A real child reports its PID and the path behind stdout before it blocks.
  // F_GETPATH is Darwin's public fcntl operation for resolving an open descriptor.
  var arguments: [String] {
    [
      "-I", "-S", "-B", "-c",
      """
      import fcntl, json, os, signal, sys, time
      mode = sys.argv[2]
      if mode in ('ignore-term', 'timeout'):
          signal.signal(signal.SIGTERM, signal.SIG_IGN)
      output = fcntl.fcntl(1, 50, bytes(1024)).split(bytes([0]), 1)[0].decode()
      with open(sys.argv[1], 'w') as receipt:
          json.dump({'pid': os.getpid(), 'output': output,
                     'ignoresTermination': signal.getsignal(signal.SIGTERM) == signal.SIG_IGN}, receipt)
      if mode == 'timeout':
          # A broken parent timeout still fails within a bounded interval.
          signal.alarm(8)
          signal.pause()
          sys.exit(9)
      if mode == 'failure':
          sys.stderr.write('fixture failure')
          sys.exit(7)
      if mode == 'large-output':
          sys.stdout.write('x' * 262144)
          sys.stderr.write('y' * 262144)
      else:
          time.sleep(2)
      """, receiptURL.path,
    ]
  }

  func receipt() async throws -> ProcessReceipt {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while ContinuousClock.now < deadline {
      if let data = try? Data(contentsOf: receiptURL),
        let result = try? JSONDecoder().decode(ProcessReceipt.self, from: data)
      {
        return result
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw VoiceError.message("The test child never became ready")
  }
}

@Test(arguments: ["sleep", "ignore-term"])
func cancellationReapsChildAndRemovesOutput(mode: String) async throws {
  let fixture = try ProcessFixture()
  defer { fixture.cleanup() }
  let task = Task {
    try await ShellFreeProcess.run(
      executable: "/usr/bin/python3", arguments: fixture.arguments + [mode], timeout: 5)
  }
  let receipt = try await fixture.receipt()
  let start = ContinuousClock.now
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(start.duration(to: .now) < .seconds(1))
  #expect(kill(receipt.pid, 0) == -1 && errno == ESRCH)
  #expect(!FileManager.default.fileExists(atPath: receipt.output))
  #expect(
    !FileManager.default.fileExists(
      atPath: URL(fileURLWithPath: receipt.output).deletingLastPathComponent().path))
}

@Test func cancellationBeforeEntryDoesNotLaunchChild() async throws {
  let fixture = try ProcessFixture()
  defer { fixture.cleanup() }
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await ShellFreeProcess.run(
      executable: "/usr/bin/python3", arguments: fixture.arguments + ["sleep"], timeout: 5)
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(!FileManager.default.fileExists(atPath: fixture.receiptURL.path))
}

@Test(arguments: [0, -1, Double.infinity, Double.nan])
func invalidTimeoutDoesNotLaunchChild(timeout: TimeInterval) async throws {
  let fixture = try ProcessFixture()
  defer { fixture.cleanup() }
  await #expect(throws: VoiceError.self) {
    try await ShellFreeProcess.run(
      executable: "/usr/bin/python3", arguments: fixture.arguments + ["sleep"], timeout: timeout)
  }
  #expect(!FileManager.default.fileExists(atPath: fixture.receiptURL.path))
}

@Test func timeoutReapsTermResistantChild() async throws {
  let fixture = try ProcessFixture()
  defer { fixture.cleanup() }
  let task = Task {
    // Include interpreter startup in the launch deadline.
    // The fixture waits for a signal instead of exiting naturally near this deadline.
    try await ShellFreeProcess.run(
      executable: "/usr/bin/python3",
      arguments: fixture.arguments + ["timeout"],
      timeout: 3)
  }
  defer { task.cancel() }
  let receipt = try await fixture.receipt()
  #expect(receipt.ignoresTermination)
  do {
    _ = try await task.value
    Issue.record("The blocked child must time out instead of succeeding")
  } catch let error as VoiceError {
    #expect(
      error.localizedDescription
        == "The operation timed out. Check the model and connection, then retry.")
  }
  #expect(kill(receipt.pid, 0) == -1 && errno == ESRCH)
  #expect(!FileManager.default.fileExists(atPath: receipt.output))
  #expect(
    !FileManager.default.fileExists(
      atPath: URL(fileURLWithPath: receipt.output).deletingLastPathComponent().path))
}

@Test func largeOutputDoesNotDeadlockAndFailureKeepsDiagnostics() async throws {
  let large = try ProcessFixture()
  defer { large.cleanup() }
  let output = try await ShellFreeProcess.run(
    executable: "/usr/bin/python3", arguments: large.arguments + ["large-output"], timeout: 5)
  #expect(output == String(repeating: "x", count: 262144))
  let receipt = try await large.receipt()
  #expect(!FileManager.default.fileExists(atPath: receipt.output))

  let failure = try ProcessFixture()
  defer { failure.cleanup() }
  do {
    _ = try await ShellFreeProcess.run(
      executable: "/usr/bin/python3", arguments: failure.arguments + ["failure"], timeout: 5)
    Issue.record("A nonzero exit must fail")
  } catch let error as VoiceError {
    #expect(error.localizedDescription.contains("fixture failure"))
  }
  let failed = try await failure.receipt()
  #expect(!FileManager.default.fileExists(atPath: failed.output))
}
