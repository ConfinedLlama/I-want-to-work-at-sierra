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
