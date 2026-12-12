import Foundation

public enum DeliveryIntent: Sendable { case preview, insert }

public struct PipelineOutput: Sendable {
  public let text: String
  public let clarification: String?
}

/// The same boundary is used by microphone, audio import, and typed previews.
@MainActor public enum PipelineCoordinator {
  public static func run(
    transcript: String, mode: VoiceMode, intent: DeliveryIntent,
    generate: (String) async throws -> CodeReply,
    deliver: (String) async throws -> Void
  ) async throws -> PipelineOutput {
    try Task.checkCancellation()
    let text: String
    switch mode {
    case .dictation: text = transcript
    case .python:
      let reply = try await generate(transcript)
      try Task.checkCancellation()
      if !reply.clarification.isEmpty {
        return PipelineOutput(text: "", clarification: reply.clarification)
      }
      text = reply.code
    }
    try Task.checkCancellation()
    if intent == .insert { try await deliver(text) }
    return PipelineOutput(text: text, clarification: nil)
  }
}
