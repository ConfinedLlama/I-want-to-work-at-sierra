import AppKit
import Testing

@testable import VoiceCore

private struct ShortcutUnavailable: Error {}
private let richType = NSPasteboard.PasteboardType("app.voicecode.fixture")

@MainActor private func writeOriginal(to board: NSPasteboard) throws {
  let first = NSPasteboardItem()
  try #require(first.setString("First 🎙", forType: .string))
  try #require(first.setData(Data([0x00, 0xff, 0x11]), forType: richType))
  let second = NSPasteboardItem()
  try #require(second.setString("Second", forType: .string))
  try #require(board.writeObjects([first, second]))
}

@MainActor private func checkOriginal(on board: NSPasteboard) throws {
  let items = try #require(board.pasteboardItems)
  try #require(items.count == 2)
  #expect(items[0].string(forType: .string) == "First 🎙")
  #expect(items[0].data(forType: richType) == Data([0x00, 0xff, 0x11]))
  #expect(items[1].string(forType: .string) == "Second")
}

@Test @MainActor func failedShortcutRestoresAllPasteboardItemsAndFormats() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try writeOriginal(to: board)

  do {
    try await PasteboardDelivery.paste("generated", on: board) {
      #expect(board.string(forType: .string) == "generated")
      throw ShortcutUnavailable()
    }
    Issue.record("A failed shortcut must not report success")
  } catch is ShortcutUnavailable {}
  try checkOriginal(on: board)
}

@Test @MainActor func cancelledPasteWaitRestoresTheOriginalClipboard() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try writeOriginal(to: board)
  let task = Task {
    try await PasteboardDelivery.paste("draft", on: board) {
      #expect(board.string(forType: .string) == "draft")
      withUnsafeCurrentTask { $0?.cancel() }
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
  try checkOriginal(on: board)
}

@Test @MainActor func aNewCopyWinsEvenWhenItHasTheSameText() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try writeOriginal(to: board)
  try await PasteboardDelivery.paste("draft", on: board) {
    board.clearContents()
    try #require(board.setString("draft", forType: .string))
    try #require(board.setData(Data([7]), forType: richType))
  }
  #expect(board.string(forType: .string) == "draft")
  #expect(board.data(forType: richType) == Data([7]))
}

@Test @MainActor func clipboardReturnsToEmptyAfterSuccessfulPaste() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  var sent = false
  try await PasteboardDelivery.paste("draft", on: board) {
    #expect(board.string(forType: .string) == "draft")
    sent = true
  }
  #expect(sent)
  #expect(board.pasteboardItems?.isEmpty == true)
}

private final class UnavailableFormat: NSObject, NSPasteboardItemDataProvider {
  func pasteboard(
    _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
    provideDataForType type: NSPasteboard.PasteboardType
  ) {
    // A pasteboard owner can offer deferred data and then fail to produce it.
  }
}

@Test @MainActor func incompleteClipboardSnapshotLeavesOriginalOwnerAndFormatsUntouched()
  async throws
{
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let item = NSPasteboardItem()
  let provider = UnavailableFormat()
  try #require(item.setString("keep", forType: .string))
  try #require(item.setDataProvider(provider, forTypes: [richType]))
  try #require(board.writeObjects([item]))
  let start = board.changeCount
  do {
    try await PasteboardDelivery.paste("draft", on: board) {
      Issue.record("A partial snapshot must not permit a paste")
    }
    Issue.record("An unreadable clipboard format must surface a recovery message")
  } catch let error as VoiceError {
    #expect(error.localizedDescription.contains("clipboard"))
  }
  #expect(board.changeCount == start)
  #expect(board.string(forType: .string) == "keep")
  #expect(board.pasteboardItems?.first?.types.contains(richType) == true)
}

@Test @MainActor func aNewCopyDuringPreparationStopsTheShortcut() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try writeOriginal(to: board)
  do {
    try await PasteboardDelivery.paste(
      "draft", on: board,
      validate: {
        board.clearContents()
        try #require(board.setString("more recent copy", forType: .string))
      },
      send: { Issue.record("The pasteboard changed before delivery") })
    Issue.record("A changed pasteboard must prevent delivery")
  } catch let error as VoiceError {
    #expect(error.localizedDescription.contains("clipboard"))
  }
  #expect(board.string(forType: .string) == "more recent copy")
}

@Test @MainActor func successfulPasteRestoresEveryClipboardFormatInOrder() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try writeOriginal(to: board)
  var sent = false
  try await PasteboardDelivery.paste("draft", on: board) {
    #expect(board.string(forType: .string) == "draft")
    sent = true
  }
  #expect(sent)
  try checkOriginal(on: board)
}

@Test @MainActor func inPlaceTextEditDuringPasteSurvivesRestoration() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try writeOriginal(to: board)
  try await PasteboardDelivery.paste("draft", on: board) {
    try #require(board.setString("new text", forType: .string))
  }
  #expect(board.string(forType: .string) == "new text")
}

@Test @MainActor func addedFormatSurvivesAnInterruptedPasteWithoutAnOwnershipChange() async throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try writeOriginal(to: board)
  do {
    try await PasteboardDelivery.paste("draft", on: board) {
      try #require(board.setData(Data([42]), forType: richType))
      throw ShortcutUnavailable()
    }
    Issue.record("Expected the shortcut failure")
  } catch is ShortcutUnavailable {}
  #expect(board.string(forType: .string) == "draft")
  #expect(board.data(forType: richType) == Data([42]))
}

@Test @MainActor func aClipboardEditDuringValidationBlocksDeliveryEvenWithTheSameOwner()
  async throws
{
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  try #require(board.setString("original", forType: .string))
  do {
    try await PasteboardDelivery.paste(
      "draft", on: board,
      validate: {
        try #require(board.setString("new text", forType: .string))
      },
      send: { Issue.record("Clipboard changed during validation") })
    Issue.record("Expected a changed-clipboard error")
  } catch let error as VoiceError {
    #expect(error.localizedDescription.contains("clipboard"))
  }
  #expect(board.string(forType: .string) == "new text")
}
