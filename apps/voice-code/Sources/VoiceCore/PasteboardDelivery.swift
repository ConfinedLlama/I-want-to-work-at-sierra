import AppKit

@MainActor public enum PasteboardDelivery {
  /// Only hold the pasteboard while the destination consumes the shortcut.
  public static func paste(
    _ text: String, on board: NSPasteboard, validate: () throws -> Void = {},
    send: () throws -> Void
  ) async throws {
    try Task.checkCancellation()
    let original = board.changeCount
    let saved = try snapshot(board)
    // A deferred data provider can run for some time while taking the snapshot.
    try validate()
    try Task.checkCancellation()
    guard board.changeCount == original else {
      throw VoiceError.message("The clipboard changed. Copy the result from VoiceCode.")
    }
    // Temporary dictation should not travel to other devices via Universal Clipboard.
    let ownership = board.prepareForNewContents(with: .currentHostOnly)

    func restore() throws {
      // Never replace a newer copy, even if it has the same text as our draft.
      guard board.changeCount == ownership else { return }
      let restored = board.clearContents()
      if !saved.isEmpty, board.changeCount == restored, !board.writeObjects(saved) {
        throw VoiceError.message("VoiceCode could not restore the previous clipboard.")
      }
    }

    do {
      guard board.changeCount == ownership, board.setString(text, forType: .string),
        board.changeCount == ownership
      else {
        throw VoiceError.message("Cannot prepare the clipboard. Copy the result from VoiceCode.")
      }
      try send()
      try await Task.sleep(for: .milliseconds(1200))
    } catch {
      try restore()
      throw error
    }
    try restore()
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
