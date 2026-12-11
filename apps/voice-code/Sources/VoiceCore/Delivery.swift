import Foundation

public struct FocusedField: Sendable, Equatable {
  public let bundleIdentifier: String?
  public let role: String?
  public let subrole: String?
  public let isValueSettable: Bool

  public init(bundleIdentifier: String?, role: String?, subrole: String?, isValueSettable: Bool) {
    self.bundleIdentifier = bundleIdentifier
    self.role = role
    self.subrole = subrole
    self.isValueSettable = isValueSettable
  }
}

public enum PasteRefusal: String, Sendable, Equatable {
  case terminal =
    "For a terminal, choose the Neovim destination. The result is ready to copy."
  case secureField = "VoiceCode does not paste into password fields. The result is ready to copy."
  case notEditableText =
    "The focused control is not an editable text field VoiceCode can verify. The result is ready to copy."
}

public enum PasteEligibility {
  // Terminals expose their scrollback as a text area, so the role check alone cannot rule them out.
  public static let terminalBundles: Set<String> = [
    "com.apple.Terminal", "com.googlecode.iterm2", "com.github.wez.wezterm",
    "com.mitchellh.ghostty", "org.alacritty", "net.kovidgoyal.kitty", "dev.warp.Warp-Stable",
    "dev.warp.Warp", "dev.warp.Warp-Preview", "co.zeit.hyper", "org.tabby",
    "com.raphaelamorim.rio",
  ]
  static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

  // Unknown controls fail closed so an unlisted terminal or canvas never receives a synthetic paste.
  public static func refusal(for field: FocusedField) -> PasteRefusal? {
    if let bundle = field.bundleIdentifier, terminalBundles.contains(bundle) { return .terminal }
    if field.subrole == "AXSecureTextField" { return .secureField }
    guard let role = field.role, textRoles.contains(role), field.isValueSettable else {
      return .notEditableText
    }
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
    switch need {
    case .none:
      return ContextOutcome(context: nil, notice: nil)
    case .required:
      return ContextOutcome(context: try await capture(), notice: nil)
    case .optional:
      do {
        return ContextOutcome(context: try await capture(), notice: nil)
      } catch {
        return ContextOutcome(
          context: nil,
          notice:
            "Neovim context unavailable, continuing without it. \(error.localizedDescription)")
      }
    }
  }
}
