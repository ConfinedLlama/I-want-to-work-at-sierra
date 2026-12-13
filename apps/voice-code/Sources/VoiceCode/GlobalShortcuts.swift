import Carbon
import Foundation
import VoiceCore

enum ShortcutKey: UInt32, CaseIterable {
  case record = 1
  case mode
}

enum ShortcutPreset: String, CaseIterable {
  case controlOption, controlCommand, controlOptionShift

  var modifiers: UInt32 {
    switch self {
    case .controlOption: UInt32(controlKey | optionKey)
    case .controlCommand: UInt32(controlKey | cmdKey)
    case .controlOptionShift: UInt32(controlKey | optionKey | shiftKey)
    }
  }

  var label: String {
    switch self {
    case .controlOption: "Control + Option"
    case .controlCommand: "Control + Command"
    case .controlOptionShift: "Control + Option + Shift"
    }
  }

  var symbols: String {
    switch self {
    case .controlOption: "⌃ ⌥"
    case .controlCommand: "⌃ ⌘"
    case .controlOptionShift: "⌃ ⌥ ⇧"
    }
  }

  func identifier(_ key: ShortcutKey) -> UInt32 { modifiers | key.rawValue }

  static func saved(in defaults: UserDefaults = .standard) -> Self {
    Self(rawValue: defaults.string(forKey: "shortcutPreset") ?? "") ?? .controlOption
  }
}

@MainActor struct ShortcutBindings<Token> {
  private(set) var active: ShortcutPreset?
  private var tokens: [Token] = []

  // Reserve both combinations before releasing the old pair. A conflict must be reversible.
  mutating func replace(
    with preset: ShortcutPreset, register: (ShortcutKey, UInt32) -> Token?, release: (Token) -> Void
  ) throws {
    guard active != preset else { return }
    var next: [Token] = []
    for key in ShortcutKey.allCases {
      guard let token = register(key, preset.identifier(key)) else {
        for token in next { release(token) }
        let name = key == .record ? "Space" : "P"
        throw VoiceError.message(
          "\(preset.label) + \(name) is unavailable. Choose another shortcut pair in Setup.")
      }
      next.append(token)
    }
    for token in tokens { release(token) }
    tokens = next
    active = preset
  }

  func key(for identifier: UInt32) -> ShortcutKey? {
    guard let active else { return nil }
    return ShortcutKey.allCases.first { active.identifier($0) == identifier }
  }
}

struct ShortcutConflict {
  let preset: ShortcutPreset
  let message: String
}

@MainActor protocol ShortcutInstalling {
  func install(
    _ preset: ShortcutPreset, trigger: @escaping (ShortcutKey, Bool, TimeInterval) -> Void
  ) throws
}

@MainActor final class GlobalShortcuts: ShortcutInstalling {
  static let shared = GlobalShortcuts()
  private init() {}

  private var handler: EventHandlerRef?
  private var bindings = ShortcutBindings<EventHotKeyRef>()
  private var trigger: ((ShortcutKey, Bool, TimeInterval) -> Void)?

  func install(
    _ preset: ShortcutPreset, trigger: @escaping (ShortcutKey, Bool, TimeInterval) -> Void
  ) throws {
    if handler == nil { try installHandler() }
    try bindings.replace(
      with: preset,
      register: { key, id in
        var ref: EventHotKeyRef?
        let code = key == .record ? kVK_Space : kVK_ANSI_P
        let status = RegisterEventHotKey(
          UInt32(code), preset.modifiers, EventHotKeyID(signature: 0x564F_4943, id: id),
          GetApplicationEventTarget(), 0, &ref)
        return status == noErr ? ref : nil
      },
      release: { UnregisterEventHotKey($0) })
    self.trigger = trigger
  }

  private func installHandler() throws {
    var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
    }
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, _ in
        guard let event else { return OSStatus(eventNotHandledErr) }
        var identifier = EventHotKeyID()
        let result = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
          MemoryLayout<EventHotKeyID>.size, nil, &identifier)
        guard result == noErr, identifier.signature == 0x564F_4943
        else { return OSStatus(eventNotHandledErr) }
        let down = GetEventKind(event) == kEventHotKeyPressed
        let time = GetEventTime(event)
        // Application-target keyboard events arrive on the main event loop in timestamp order.
        let id = identifier.id
        MainActor.assumeIsolated {
          let shortcuts = GlobalShortcuts.shared
          if let key = shortcuts.bindings.key(for: id) { shortcuts.trigger?(key, down, time) }
        }
        return noErr
      }, 2, &events, nil, &handler)
    guard status == noErr else { throw VoiceError.message("Could not install keyboard shortcuts.") }
  }
}
