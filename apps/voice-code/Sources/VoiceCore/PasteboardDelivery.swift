import AppKit

@MainActor public enum PasteboardDelivery {
  /// Validate the destination before changing the pasteboard and again before dispatch.
  public static func paste(
    _ text: String, on board: NSPasteboard, validate: () throws -> Void = {},
    send: () throws -> Void
  ) async throws {
    try Task.checkCancellation()
    // Keep an independent copy, since AppKit can invalidate an item written to the pasteboard.
    let draft = NSPasteboardItem()
    guard draft.setString(text, forType: .string) else {
      throw VoiceError.message("Cannot prepare the clipboard. Copy the result from VoiceCode.")
    }
    let original = board.changeCount
    let saved = try snapshot(board)
    // A deferred data provider can run for some time while taking the snapshot.
    try validate()
    try Task.checkCancellation()
    guard matches(board, items: saved, count: original) else {
      throw VoiceError.message("The clipboard changed. Copy the result from VoiceCode.")
    }
    // Temporary dictation should not travel to other devices via Universal Clipboard.
    let ownership = board.prepareForNewContents(with: .currentHostOnly)

    let wroteDraft = board.changeCount == ownership && board.setString(text, forType: .string)

    func restore() throws {
      // Never replace a newer copy, even if it has the same text as our draft.
      guard matches(board, items: wroteDraft ? [draft] : [], count: ownership) else { return }
      let restored = board.clearContents()
      if !saved.isEmpty, board.changeCount == restored, !board.writeObjects(saved) {
        throw VoiceError.message("VoiceCode could not restore the previous clipboard.")
      }
    }

    do {
      guard wroteDraft else {
        throw VoiceError.message("Cannot prepare the clipboard. Copy the result from VoiceCode.")
      }
      // Focus can move within one app while AppKit prepares the pasteboard.
      // Conversely, another copy can arrive while Accessibility checks focus.
      try validate()
      try Task.checkCancellation()
      guard matches(board, items: [draft], count: ownership) else {
        throw VoiceError.message("The clipboard changed. Copy the result from VoiceCode.")
      }
      try send()
      try await Task.sleep(for: .milliseconds(1200))
    } catch {
      try restore()
      throw error
    }
    try restore()
  }

  // AppKit can replace bytes or add formats in place without changing owners.
  // Check ownership on both sides of the reads in case a provider takes time.
  private static func matches(
    _ board: NSPasteboard, items: [NSPasteboardItem], count: Int
  ) -> Bool {
    guard board.changeCount == count, let current = board.pasteboardItems,
      current.count == items.count
    else { return false }
    for (actual, saved) in zip(current, items) {
      guard actual.types == saved.types else { return false }
      for type in saved.types {
        guard let data = actual.data(forType: type), data == saved.data(forType: type) else {
          return false
        }
      }
    }
    return board.changeCount == count
  }

  private static func snapshot(_ board: NSPasteboard) throws -> [NSPasteboardItem] {
    let unavailable = VoiceError.message(
      "VoiceCode cannot preserve every clipboard format. Nothing was pasted. Use Copy result.")
    if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny { throw unavailable }
    guard let items = board.pasteboardItems else { throw unavailable }
    return try items.map { item in
      // AppKit invalidates source items when ownership changes, so copy all bytes first.
      let copy = NSPasteboardItem()
      let types = item.types
      guard !types.isEmpty else { throw unavailable }
      for type in types {
        guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
          throw unavailable
        }
      }
      return copy
    }
  }
}
