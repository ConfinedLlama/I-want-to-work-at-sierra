import Foundation
import Testing

@testable import VoiceCore

private func field(_ bundle: String, subrole: String? = nil, trusted: Bool = true)
  -> FocusedField
{
  FocusedField(bundleIdentifier: bundle, subrole: subrole, accessibilityTrusted: trusted)
}

@Test func pastesIntoEditableChatField() {
  #expect(PasteEligibility.refusal(for: field("com.apple.TextEdit", subrole: nil)) == nil)
}

@Test func pastesIntoChatAppsWithIncompleteAccessibilityMetadata() {
  #expect(PasteEligibility.refusal(for: field("com.tinyspeck.slackmacgap")) == nil)
  #expect(PasteEligibility.refusal(for: field("com.hnc.Discord", subrole: "AXUnknown")) == nil)
}

@Test func missingAccessibilityTrustAsksForPermission() {
  #expect(
    PasteEligibility.refusal(for: field("com.tinyspeck.slackmacgap", trusted: false))
      == .accessibilityDisabled)
  #expect(
    PasteEligibility.refusal(for: field("com.apple.Terminal", trusted: false))
      == .accessibilityDisabled)
}

@Test func refusesKnownTerminals() {
  for bundle in ["com.apple.Terminal", "net.kovidgoyal.kitty", "dev.warp.Warp-Stable"] {
    #expect(PasteEligibility.refusal(for: field(bundle)) == .terminal)
  }
}

@Test func refusesSecureFields() {
  #expect(
    PasteEligibility.refusal(for: field("com.apple.Safari", subrole: "AXSecureTextField"))
      == .secureField)
}

private struct SocketMissing: LocalizedError {
  var errorDescription: String? { "nvim failed: connection refused" }
}

private let sample = EditorContext(
  file: "a.py", filetype: "python", buffer: 1, window: 1000, changedtick: 1, row: 1, column: 0,
  mode: "n", startLine: 1, code: "x = 1", selection: "", identifiers: ["x"], openFiles: ["a.py"])

@Test func neovimDestinationRequiresContext() {
  #expect(ContextNeed(useContext: false, neovimDestination: true) == .required)
  #expect(ContextNeed(useContext: true, neovimDestination: false) == .optional)
  #expect(ContextNeed(useContext: false, neovimDestination: false) == .none)
}

@Test func requiredContextFailureBlocks() async {
  await #expect(throws: SocketMissing.self) {
    try await ContextLoader.load(.required) { throw SocketMissing() }
  }
}

@Test func optionalContextFailureContinuesWithoutContext() async throws {
  let outcome = try await ContextLoader.load(.optional) { throw SocketMissing() }
  #expect(outcome.context == nil)
  #expect(outcome.notice?.contains("connection refused") == true)
}

@Test func availableContextIsUsedWithoutNotice() async throws {
  let outcome = try await ContextLoader.load(.optional) { sample }
  #expect(outcome.context == sample)
  #expect(outcome.notice == nil)
}

@Test func unrequestedContextIsNeverCaptured() async throws {
  let outcome = try await ContextLoader.load(.none) {
    Issue.record("capture must not run")
    return sample
  }
  #expect(outcome.context == nil && outcome.notice == nil)
}

@Test func optionalContextCancellationStopsInsteadOfDegrading() async {
  await #expect(throws: CancellationError.self) {
    try await ContextLoader.load(.optional) { throw CancellationError() }
  }
}

@Test func cancelledContextCannotContinueToMicrophonePreparation() async {
  let task = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await ContextLoader.load(.none) {
      Issue.record("Cancelled operations must not capture context")
      return sample
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func contextArrivingAfterCancellationCannotContinue() async {
  let task = Task {
    try await ContextLoader.load(.optional) {
      withUnsafeCurrentTask { $0?.cancel() }
      return sample
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
