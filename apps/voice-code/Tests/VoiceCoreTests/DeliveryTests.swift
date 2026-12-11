import Foundation
import Testing

@testable import VoiceCore

private func field(
  _ bundle: String, role: String?, subrole: String? = nil, settable: Bool = true
) -> FocusedField {
  FocusedField(bundleIdentifier: bundle, role: role, subrole: subrole, isValueSettable: settable)
}

@Test func pastesIntoEditableChatField() {
  #expect(
    PasteEligibility.refusal(for: field("com.tinyspeck.slackmacgap", role: "AXTextArea")) == nil)
  #expect(PasteEligibility.refusal(for: field("com.apple.TextEdit", role: "AXTextField")) == nil)
}

@Test func refusesKnownTerminalsEvenWithEditableTextArea() {
  for bundle in ["com.apple.Terminal", "net.kovidgoyal.kitty", "dev.warp.Warp-Stable"] {
    #expect(PasteEligibility.refusal(for: field(bundle, role: "AXTextArea")) == .terminal)
  }
}

@Test func refusesUnknownOrNonEditableControls() {
  #expect(
    PasteEligibility.refusal(for: field("io.example.unlisted-term", role: nil))
      == .notEditableText)
  #expect(
    PasteEligibility.refusal(for: field("com.apple.finder", role: "AXButton")) == .notEditableText)
  #expect(
    PasteEligibility.refusal(for: field("com.apple.Safari", role: "AXTextArea", settable: false))
      == .notEditableText)
}

@Test func refusesSecureFields() {
  #expect(
    PasteEligibility.refusal(
      for: field("com.apple.Safari", role: "AXTextField", subrole: "AXSecureTextField"))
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
