import Foundation

public enum ReadinessStatus: Sendable, Equatable {
  case ready
  case attention
  case notRequired
}

public struct ReadinessItem: Identifiable, Sendable, Equatable {
  public let id: String
  public let title: String
  public let status: ReadinessStatus
  public let detail: String

  public init(id: String, title: String, status: ReadinessStatus, detail: String) {
    self.id = id
    self.title = title
    self.status = status
    self.detail = detail
  }
}

public enum FileRequirement: Sendable {
  case executable
  case model
}

public enum FileReadiness {
  public static func check(path: String, requirement: FileRequirement) -> Bool {
    let path = ConfiguredPath.resolve(path)
    guard path.hasPrefix("/") else { return false }
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true, FileManager.default.isReadableFile(atPath: url.path)
    else { return false }
    switch requirement {
    case .executable:
      return FileManager.default.isExecutableFile(atPath: url.path)
    case .model:
      return (values.fileSize ?? 0) > 0
    }
  }
}

public enum OllamaReadiness {
  /// Checks installed model metadata only. Never loads a model or sends source code.
  public static func check(
    mode: VoiceMode, address: String, model: String, timeout: TimeInterval = 5
  ) async throws
    -> ReadinessItem
  {
    try Task.checkCancellation()
    let title = "Python coding model"
    guard mode == .python else {
      return ReadinessItem(
        id: "ollama", title: title, status: .notRequired,
        detail: "Not needed in Dictation mode. Switch to Python to check Ollama and its model.")
    }
    func attention(_ detail: String) -> ReadinessItem {
      ReadinessItem(id: "ollama", title: title, status: .attention, detail: detail)
    }
    guard let chatURL = try? LocalEndpoint.chatURL(address) else {
      return attention("Use a local Ollama address, for example http://127.0.0.1:11434.")
    }
    guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return attention("Enter the name of an installed coding model.")
    }
    // Keep diagnostics bounded even if a caller supplies an invalid or excessive deadline.
    let timeout = timeout.isFinite && timeout > 0 ? min(timeout, 10) : 5
    var request = URLRequest(
      url: chatURL.deletingLastPathComponent().appendingPathComponent("tags"))
    request.httpMethod = "GET"
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let session = LocalEndpoint.session(timeout: timeout)
    defer { session.invalidateAndCancel() }
    do {
      let (bytes, response) = try await session.bytes(for: request)
      guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
        return attention(
          "Ollama did not return model information. Check its local address and server.")
      }
      // Streaming avoids retaining an unbounded response from a misconfigured local service.
      let limit = 512 * 1024
      if response.expectedContentLength > limit {
        return attention("Ollama returned too much model information. Check the local server.")
      }
      var data = Data()
      for try await byte in bytes {
        try Task.checkCancellation()
        guard data.count < limit else {
          return attention("Ollama returned too much model information. Check the local server.")
        }
        data.append(byte)
      }
      struct Tags: Decodable {
        struct Model: Decodable {
          let name: String?
          let model: String?
        }
        let models: [Model]
      }
      guard let tags = try? JSONDecoder().decode(Tags.self, from: data) else {
        return attention("The local service did not return valid Ollama model information.")
      }
      let names = Set([model, model.contains(":") ? model : model + ":latest"])
      let available = tags.models.contains {
        ($0.name.map(names.contains) ?? false) || ($0.model.map(names.contains) ?? false)
      }
      return available
        ? ReadinessItem(
          id: "ollama", title: title, status: .ready,
          detail: "Ollama is reachable and the selected model is installed.")
        : attention(
          "The selected coding model is not installed. Install it with ollama pull, or choose an installed model."
        )
    } catch {
      if Task.isCancelled || error is CancellationError { throw CancellationError() }
      return attention(
        "Cannot reach Ollama. Start it with ollama serve and check the local address.")
    }
  }
}

extension LocalEndpoint {
  public static func session(timeout: TimeInterval) -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    return URLSession(
      configuration: configuration, delegate: NoModelRedirects(), delegateQueue: nil)
  }
}

private final class NoModelRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    // A 307/308 could otherwise replay the entire editor context to a different service.
    completionHandler(nil)
  }
}
