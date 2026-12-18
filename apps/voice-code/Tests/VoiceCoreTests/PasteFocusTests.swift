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

  func validate(_ current: Self, mode: VoiceMode = .dictation) throws {
    try focus.validate(current.focus, captured: selection, mode: mode) { _ in current.selection }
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
      try original.focus.validate(current.focus, captured: original.selection, mode: .python) { _ in
        Issue.record("Revalidation read a different or forbidden destination")
        return PasteSelection(text: "private", range: nil)
      }
    }
  }
}

@Test @MainActor func fieldBecomingSecureDuringClipboardPreparationStopsDelivery() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try #require(board.setString("user copy", forType: .string))
  let original = snapshot()
  let secure = snapshot(field: password)
  do {
    try await PasteboardDelivery.paste(
      "draft", on: board,
      validate: {
        // The app stays frontmost but the same field becomes secure during the write.
        let prepared = board.string(forType: .string) == "draft"
        try original.validate(prepared ? secure : original)
      },
      send: { Issue.record("Dispatched a shortcut to a password field") })
    Issue.record("A late secure field must block the paste")
  } catch let error as VoiceError {
    #expect(error.localizedDescription == PasteRefusal.secureField.rawValue)
  }
  #expect(board.string(forType: .string) == "user copy")
}

@Test @MainActor func aNewCopyDuringTheFinalFocusCheckIsNeverDispatched() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try #require(board.setString("user copy", forType: .string))
  do {
    try await PasteboardDelivery.paste(
      "draft", on: board,
      validate: {
        if board.string(forType: .string) == "draft" {
          board.clearContents()
          try #require(board.setString("unrelated", forType: .string))
        }
      },
      send: { Issue.record("Dispatched a shortcut after clipboard ownership changed") })
    Issue.record("Expected a changed-clipboard error")
  } catch let error as VoiceError {
    #expect(error.localizedDescription.contains("clipboard"))
  }
  #expect(board.string(forType: .string) == "unrelated")
}

@Test @MainActor func incompletePythonSelectionsCannotReplaceTheEntireRange() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try #require(board.setString("keep this copy", forType: .string))
  let start = board.changeCount
  let range = NSRange(location: 8, length: 30)
  let cases: [(Snapshot, String)] = [
    (snapshot(text: String(repeating: "x", count: 8_001), range: nil), "8,000"),
    (snapshot(text: nil, range: range), "selection"),
    (snapshot(text: "", range: range), "selection"),
    (snapshot(text: "partial", range: range), "selection"),
  ]
  for (field, guidance) in cases {
    #expect(throws: VoiceError.self) { try field.selection.validate(for: .python) }
    try field.validate(field, mode: .dictation)
    do {
      try await PasteboardDelivery.paste(
        "new_total = 0", on: board,
        validate: { try field.validate(field, mode: .python) },
        send: { Issue.record("Dispatched an edit over an incomplete selection") })
      Issue.record("A stable field can still have an unreadable selection")
    } catch let error as VoiceError {
      #expect(error.localizedDescription.contains(guidance))
    }
    #expect(board.changeCount == start)
    #expect(board.string(forType: .string) == "keep this copy")
  }
}

@Test func completeUnicodeAndSparseSelectionsAllowPythonEdits() throws {
  // The final emoji is one of 8,000 characters and occupies two AX units.
  let text = String(repeating: "a", count: 7_999) + "🐍"
  let exact = snapshot(text: text, range: NSRange(location: 12, length: 8_001))
  #expect(exact.selection.text == text)
  for field in [
    exact,
    snapshot(text: text, range: nil),
    snapshot(text: nil, range: NSRange(location: 11, length: 0)),
    snapshot(window: nil, element: nil, text: nil, range: nil),
  ] {
    try field.selection.validate(for: .python)
    try field.validate(field, mode: .python)
  }
}

@Test @MainActor func unchangedCaretCanReportEitherMissingOrEmptySelectedText() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try #require(board.setString("prior copy", forType: .string))
  let caret = NSRange(location: 4, length: 0)
  let captured = snapshot(text: nil, range: caret)
  let empty = snapshot(text: "", range: caret)
  var sent = false
  try await PasteboardDelivery.paste(
    "draft", on: board,
    validate: {
      // The field reports no selected text until the clipboard is ready.
      let prepared = board.string(forType: .string) == "draft"
      try captured.validate(prepared ? empty : captured)
    },
    send: { sent = true })
  #expect(sent)
  #expect(board.string(forType: .string) == "prior copy")
  try empty.validate(captured, mode: .python)
}

@Test func missingSelectedTextDoesNotConcealAChangeToTheSelection() {
  let caret = snapshot(text: nil, range: NSRange(location: 4, length: 0))
  #expect(throws: VoiceError.self) {
    try caret.validate(snapshot(text: "", range: NSRange(location: 5, length: 0)))
  }
  #expect(throws: VoiceError.self) {
    try caret.validate(snapshot(text: "x", range: NSRange(location: 4, length: 0)))
  }
  // Without a range there is no evidence that the selection is empty.
  #expect(throws: VoiceError.self) {
    try snapshot(text: "", range: nil).validate(snapshot(text: nil, range: nil))
  }
  for range in [NSRange(location: 4, length: 1), NSRange(location: NSNotFound, length: 0)] {
    #expect(throws: VoiceError.self) {
      try snapshot(text: "", range: range).validate(snapshot(text: nil, range: range))
    }
  }
}
