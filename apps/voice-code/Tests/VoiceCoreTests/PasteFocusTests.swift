import AppKit
import Testing

@testable import VoiceCore

private let editable = FocusedField(
  bundleIdentifier: "app.example.chat", subrole: nil, accessibilityTrusted: true)
private let password = FocusedField(
  bundleIdentifier: "app.example.chat", subrole: "AXSecureTextField", accessibilityTrusted: true)

private struct Snapshot {
  let focus: PasteFocus<Int>
  let selection: PasteSelection

  func validate(_ current: Self) throws {
    try focus.validate(current.focus, captured: selection) { _ in current.selection }
  }
}

private func snapshot(
  field: FocusedField = editable, window: Int? = 4, element: Int? = 7,
  text: String? = "total", range: NSRange? = NSRange(location: 11, length: 5)
) -> Snapshot {
  let focus = PasteFocus(field: field, window: window, element: element)
  return Snapshot(
    focus: focus, selection: focus.selection { _ in PasteSelection(text: text, range: range) })
}

@Test func refusedTargetsNeverReadTheSelectedText() {
  let terminal = FocusedField(
    bundleIdentifier: "com.apple.Terminal", subrole: nil, accessibilityTrusted: true)
  let untrusted = FocusedField(
    bundleIdentifier: "app.example.chat", subrole: nil, accessibilityTrusted: false)
  for field in [password, terminal, untrusted] {
    let focus = PasteFocus(field: field, window: 4, element: 7)
    let selection = focus.selection { _ in
      Issue.record("A refused field was asked for selected text")
      return PasteSelection(text: "sensitive selection", range: nil)
    }
    #expect(focus.refusal != nil)
    #expect(selection.text.isEmpty)
  }
}

@Test @MainActor func changedFocusBlocksDeliveryBeforeClipboardMutation() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try #require(board.setString("user copy", forType: .string))
  let start = board.changeCount
  let original = snapshot()
  let changes: [(String, Snapshot)] = [
    ("another window", snapshot(window: 5)),
    ("another field", snapshot(element: 8)),
    ("field disappeared", snapshot(element: nil)),
    ("lost selection", snapshot(text: nil, range: nil)),
    ("same selection at a different offset", snapshot(range: NSRange(location: 22, length: 5))),
    ("different selection of equal length", snapshot(text: "count")),
    ("field became secure", snapshot(field: password)),
  ]
  for (change, current) in changes {
    do {
      try await PasteboardDelivery.paste(
        "draft", on: board, validate: { try original.validate(current) },
        send: { Issue.record("Shortcut dispatched for \(change)") })
      Issue.record("Expected a delivery error for \(change)")
    } catch let error as VoiceError {
      #expect(error.localizedDescription.lowercased().contains("copy"))
    }
    #expect(board.changeCount == start)
    #expect(board.string(forType: .string) == "user copy")
  }
}

@Test func sameFieldCaretMovementRefusesInsertion() {
  let before = snapshot(text: "", range: NSRange(location: 0, length: 0))
  let after = snapshot(text: "", range: NSRange(location: 12, length: 0))
  #expect(throws: VoiceError.self) { try before.validate(after) }
}

@Test func limitedSelectionContextStillDetectsChangesBeyondThePrefix() {
  let prefix = String(repeating: "x", count: 8_000)
  let before = snapshot(text: prefix + "a", range: nil)
  #expect(before.selection.text == prefix)
  #expect(throws: VoiceError.self) {
    try before.validate(snapshot(text: prefix + "b", range: nil))
  }
}

@Test func stableSelectionsAndAppsWithoutFieldMetadataCanStillPaste() throws {
  try snapshot().validate(snapshot())
  let sparse = snapshot(window: nil, element: nil, text: nil, range: nil)
  try sparse.validate(snapshot(window: nil, element: nil, text: nil, range: nil))
  let noRange = snapshot(range: nil)
  try noRange.validate(snapshot(range: nil))
  #expect(noRange.selection.text == "total")
}

@Test func changedOrNewlySecureFieldsAreNeverAskedForSelectedText() {
  let original = snapshot()
  for current in [snapshot(element: 80), snapshot(field: password), snapshot(window: 5)] {
    #expect(throws: VoiceError.self) {
      try original.focus.validate(current.focus, captured: original.selection) { _ in
        Issue.record("Revalidation read a different or forbidden destination")
        return PasteSelection(text: "private", range: nil)
      }
    }
  }
}
