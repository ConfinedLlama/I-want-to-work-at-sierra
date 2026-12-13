import Foundation
import Network
import Testing

@testable import VoiceCore

@Test func setupChecksFileTypesAndExecutablePermission() throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appendingPathComponent("model.bin")
  #expect(!FileReadiness.check(path: file.path, requirement: .model))
  #expect(!FileReadiness.check(path: directory.path, requirement: .model))
  #expect(!FileReadiness.check(path: "relative.bin", requirement: .model))
  try Data().write(to: file)
  #expect(!FileReadiness.check(path: file.path, requirement: .model))
  try Data("model".utf8).write(to: file)
  #expect(FileReadiness.check(path: file.path, requirement: .model))
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  #expect(!FileReadiness.check(path: file.path, requirement: .executable))
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
  #expect(FileReadiness.check(path: file.path, requirement: .executable))
  let link = directory.appendingPathComponent("linked-cli")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
  #expect(FileReadiness.check(path: link.path, requirement: .executable))
}

@Test func dictationSetupDoesNotContactOllama() async throws {
  let fixture = try await ReadinessHTTPFixture.start(body: "unexpected request")
  defer { fixture.stop() }
  let item = try await OllamaReadiness.check(
    mode: .dictation, address: fixture.address, model: "")
  #expect(item.status == .notRequired)
  #expect(fixture.requests.isEmpty)
}

@Test func pythonSetupChecksInstalledModelUsingMetadataOnly() async throws {
  let fixture = try await ReadinessHTTPFixture.start(
    body: #"{"models":[{"name":"qwen2.5-coder:7b"}]}"#)
  defer { fixture.stop() }
  let item = try await OllamaReadiness.check(
    mode: .python, address: fixture.address, model: "qwen2.5-coder:7b")
  #expect(item.status == .ready)
  #expect(fixture.requests.count == 1)
  #expect(fixture.requests.first?.hasPrefix("GET /api/tags HTTP/1.1\r\n") == true)
  #expect(fixture.requests.first?.hasSuffix("\r\n\r\n") == true)
}

@Test func pythonSetupRecognizesDefaultModelTag() async throws {
  let fixture = try await ReadinessHTTPFixture.start(
    body: #"{"models":[{"model":"coder:latest"}]}"#)
  defer { fixture.stop() }
  let item = try await OllamaReadiness.check(
    mode: .python, address: fixture.address, model: "coder")
  #expect(item.status == .ready)
}

@Test func pythonSetupRejectsRemoteAddressBeforeMakingRequest() async throws {
  let fixture = try await ReadinessHTTPFixture.start(body: "unexpected request")
  defer { fixture.stop() }
  for address in ["https://example.com", fixture.address + "/api/chat", "http://secret@localhost"] {
    let item = try await OllamaReadiness.check(mode: .python, address: address, model: "coder")
    #expect(item.status == .attention)
    #expect(item.detail.contains("local Ollama address"))
    #expect(!item.detail.contains("secret"))
  }
  #expect(fixture.requests.isEmpty)
}

@Test func pythonSetupReportsMissingModelAndConfiguration() async throws {
  let fixture = try await ReadinessHTTPFixture.start(body: #"{"models":[]}"#)
  defer { fixture.stop() }
  let missing = try await OllamaReadiness.check(
    mode: .python, address: fixture.address, model: "coder")
  #expect(missing.status == .attention)
  #expect(missing.detail.contains("ollama pull"))
  let empty = try await OllamaReadiness.check(
    mode: .python, address: fixture.address, model: "  \n")
  #expect(empty.status == .attention)
  #expect(empty.detail.contains("Enter the name"))
  #expect(fixture.requests.count == 1)
}

@Test func pythonSetupDoesNotExposeServerErrors() async throws {
  for status in [200, 500] {
    let fixture = try await ReadinessHTTPFixture.start(
      body: "secret diagnostic content", status: status)
    defer { fixture.stop() }
    let item = try await OllamaReadiness.check(
      mode: .python, address: fixture.address, model: "coder")
    #expect(item.status == .attention)
    #expect(!item.detail.contains("secret"))
  }
}

@Test func pythonSetupDoesNotFollowRedirects() async throws {
  let destination = try await ReadinessHTTPFixture.start(body: #"{"models":[{"name":"coder"}]}"#)
  defer { destination.stop() }
  let fixture = try await ReadinessHTTPFixture.start(
    body: "", status: 302, headers: ["Location": destination.address + "/api/tags"])
  defer { fixture.stop() }
  let item = try await OllamaReadiness.check(
    mode: .python, address: fixture.address, model: "coder")
  #expect(item.status == .attention)
  #expect(destination.requests.isEmpty)
}

@Test func pythonSetupBoundsResponseWithAndWithoutContentLength() async throws {
  for includeLength in [true, false] {
    let fixture = try await ReadinessHTTPFixture.start(
      body: String(repeating: "x", count: 512 * 1024 + 1), includeLength: includeLength)
    defer { fixture.stop() }
    let item = try await OllamaReadiness.check(
      mode: .python, address: fixture.address, model: "coder")
    #expect(item.status == .attention)
    #expect(item.detail.contains("too much"))
  }
}

@Test func pythonSetupDeadlineAndCancellationReleaseWaitingRequest() async throws {
  let fixture = try await ReadinessHTTPFixture.start(body: #"{"models":[]}"#, delay: 10)
  defer { fixture.stop() }
  let start = ContinuousClock.now
  let item = try await OllamaReadiness.check(
    mode: .python, address: fixture.address, model: "coder", timeout: 0.2)
  #expect(item.status == .attention)
  #expect(item.detail.contains("Cannot reach Ollama"))
  #expect(start.duration(to: .now) < .seconds(3))
  let cancelled = Task {
    try await OllamaReadiness.check(mode: .python, address: fixture.address, model: "coder")
  }
  try await Task.sleep(for: .milliseconds(50))
  let cancelTime = ContinuousClock.now
  cancelled.cancel()
  await #expect(throws: CancellationError.self) { try await cancelled.value }
  #expect(cancelTime.duration(to: .now) < .seconds(2))
}

/// A real HTTP server restricted to loopback, with no dependence on installed model services.
final class ReadinessHTTPFixture: @unchecked Sendable {
  private let listener: NWListener
  private let queue = DispatchQueue(label: "voicecode.readiness.fixture")
  private let lock = NSLock()
  private let responses: [Data]
  private let delay: TimeInterval
  private var capturedRequests: [String] = []
  private var connections: [NWConnection] = []

  var address: String { "http://127.0.0.1:\(listener.port!.rawValue)" }
  var requests: [String] { lock.withLock { capturedRequests } }

  private init(
    body: String, status: Int, headers: [String: String], includeLength: Bool, delay: TimeInterval,
    nextBodies: [String]
  )
    throws
  {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    self.delay = delay
    responses = ([body] + nextBodies).map { content in
      var head =
        "HTTP/1.1 \(status) Test\r\nConnection: close\r\nContent-Type: application/json\r\n"
      if includeLength { head += "Content-Length: \(content.utf8.count)\r\n" }
      for (key, value) in headers { head += "\(key): \(value)\r\n" }
      return Data((head + "\r\n" + content).utf8)
    }
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else {
        connection.cancel()
        return
      }
      self.lock.withLock { self.connections.append(connection) }
      connection.start(queue: self.queue)
      self.receive(connection, collected: Data())
    }
  }

  static func start(
    body: String, status: Int = 200, headers: [String: String] = [:], includeLength: Bool = true,
    delay: TimeInterval = 0, nextBodies: [String] = []
  ) async throws -> ReadinessHTTPFixture {
    let fixture = try ReadinessHTTPFixture(
      body: body, status: status, headers: headers, includeLength: includeLength, delay: delay,
      nextBodies: nextBodies)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      fixture.listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          fixture.listener.stateUpdateHandler = nil
          continuation.resume()
        case .failed(let error):
          fixture.listener.stateUpdateHandler = nil
          continuation.resume(throwing: error)
        default: break
        }
      }
      fixture.listener.start(queue: fixture.queue)
    }
    return fixture
  }

  private func receive(_ connection: NWConnection, collected: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
      [weak self] data, _, done, error in
      guard let self else {
        connection.cancel()
        return
      }
      var request = collected
      if let data { request.append(data) }
      if let boundary = request.range(of: Data("\r\n\r\n".utf8)),
        let head = String(data: request[..<boundary.lowerBound], encoding: .utf8),
        request.count - boundary.upperBound >= Self.contentLength(head),
        let text = String(data: request, encoding: .utf8)
      {
        let response = self.lock.withLock {
          let index = min(self.capturedRequests.count, self.responses.count - 1)
          self.capturedRequests.append(text)
          return self.responses[index]
        }
        self.queue.asyncAfter(deadline: .now() + self.delay) {
          connection.send(
            content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
      } else if error == nil && !done && request.count < 512 * 1024 {
        self.receive(connection, collected: request)
      } else {
        connection.cancel()
      }
    }
  }

  private static func contentLength(_ head: String) -> Int {
    let line = head.components(separatedBy: "\r\n").first {
      $0.lowercased().hasPrefix("content-length:")
    }
    return line.flatMap {
      Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
    } ?? 0
  }

  func stop() {
    listener.cancel()
    lock.withLock {
      for connection in connections { connection.cancel() }
    }
  }
}
