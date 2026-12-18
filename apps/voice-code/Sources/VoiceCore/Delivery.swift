import CryptoKit
import Foundation

public struct FocusedField: Sendable, Equatable {
  public let bundleIdentifier: String?
  public let subrole: String?
  public let accessibilityTrusted: Bool

  public init(bundleIdentifier: String?, subrole: String?, accessibilityTrusted: Bool) {
    self.bundleIdentifier = bundleIdentifier
    self.subrole = subrole
    self.accessibilityTrusted = accessibilityTrusted
  }
}

public enum PasteRefusal: String, Sendable, Equatable {
  case accessibilityDisabled =
    "Enable Accessibility for VoiceCode to paste into other apps. Your result is ready to copy."
  case terminal =
    "For a terminal, choose the Neovim destination. The result is ready to copy."
  case secureField = "VoiceCode does not paste into password fields. The result is ready to copy."
}

public enum PasteEligibility {
  public static let terminalBundles: Set<String> = [
    "com.apple.Terminal", "com.googlecode.iterm2", "com.github.wez.wezterm",
    "com.mitchellh.ghostty", "org.alacritty", "net.kovidgoyal.kitty", "dev.warp.Warp-Stable",
    "dev.warp.Warp", "dev.warp.Warp-Preview", "co.zeit.hyper", "org.tabby",
    "com.raphaelamorim.rio",
  ]

  // Many chat apps expose little or no accessibility metadata, so only positively identified
  // hazards are refused. Without trust the subrole is unreadable, so trust is checked first.
  public static func refusal(for field: FocusedField) -> PasteRefusal? {
    guard field.accessibilityTrusted else { return .accessibilityDisabled }
    if let bundle = field.bundleIdentifier, terminalBundles.contains(bundle) { return .terminal }
    if field.subrole == "AXSecureTextField" { return .secureField }
    return nil
  }
}

public enum ContextNeed: Sendable, Equatable {
  case none
  case optional
  case required

  public init(useContext: Bool, neovimDestination: Bool) {
    self = neovimDestination ? .required : (useContext ? .optional : .none)
  }
}

public struct ContextOutcome: Sendable {
  public let context: EditorContext?
  public let notice: String?
}

public enum ContextLoader {
  public static func load(
    _ need: ContextNeed, capture: @Sendable () async throws -> EditorContext
  ) async throws -> ContextOutcome {
    try Task.checkCancellation()
    switch need {
    case .none:
      return ContextOutcome(context: nil, notice: nil)
    case .required:
      let context = try await capture()
      try Task.checkCancellation()
      return ContextOutcome(context: context, notice: nil)
    case .optional:
      do {
        let context = try await capture()
        try Task.checkCancellation()
        return ContextOutcome(context: context, notice: nil)
      } catch {
        try Task.checkCancellation()
        if error is CancellationError { throw error }
        return ContextOutcome(
          context: nil,
          notice:
            "Neovim context unavailable, continuing without it. \(error.localizedDescription)")
      }
    }
  }
}

public struct PasteSelection: Equatable {
  public let text: String
  private let truncated: Bool
  private let range: NSRange?
  private let digest: SHA256.Digest?

  public init(text: String?, range: NSRange?) {
    // Keep model context bounded, but detect edits anywhere in a longer selection.
    let original = text ?? ""
    let prefix = original.prefix(8_000)
    self.text = String(prefix)
    truncated = prefix.endIndex != original.endIndex
    self.range = range
    // A zero-length AX range confirms an empty selection even when the
    // field alternates between nil and "". Keep comparing the caret itself.
    let emptyCaret = original.isEmpty && range?.length == 0 && range?.location != NSNotFound
    digest = emptyCaret ? nil : text.map { SHA256.hash(data: Data($0.utf8)) }
  }

  public func validate(for mode: VoiceMode) throws {
    // A paste replaces the entire selection. Python needs all of its text,
    // while literal dictation does not use the previous text at all.
    guard mode == .python else { return }
    if truncated {
      throw VoiceError.message(
        "Shorten the selection to 8,000 characters or fewer and record again. Nothing was inserted."
      )
    }
    // AX reports UTF-16 offsets, including both units of a surrogate pair.
    // Some chat apps provide no range at all.
    if let range, range.length != text.utf16.count {
      throw VoiceError.message(
        "VoiceCode cannot read the full selection. Select a shorter passage or clear the selection and record again."
      )
    }
  }
}

public struct PasteFocus<Identity: Equatable> {
  public let refusal: PasteRefusal?
  private let window: Identity?
  private let element: Identity?

  public init(field: FocusedField, window: Identity?, element: Identity?) {
    refusal = PasteEligibility.refusal(for: field)
    self.window = window
    self.element = element
  }

  public func selection(read: (Identity) -> PasteSelection) -> PasteSelection {
    guard refusal == nil, let element else { return PasteSelection(text: nil, range: nil) }
    return read(element)
  }

  public func validate(
    _ current: Self, captured: PasteSelection, mode: VoiceMode, read: (Identity) -> PasteSelection
  ) throws {
    if let refusal = refusal ?? current.refusal { throw VoiceError.message(refusal.rawValue) }
    guard window == current.window, element == current.element else {
      throw VoiceError.message(
        "The focused window or field changed. Copy the result from VoiceCode.")
    }
    guard captured == current.selection(read: read) else {
      throw VoiceError.message("The cursor or selection changed. Copy the result from VoiceCode.")
    }
    try captured.validate(for: mode)
  }
}
