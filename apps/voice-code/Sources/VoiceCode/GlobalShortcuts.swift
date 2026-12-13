import Carbon
import Foundation
import VoiceCore

enum ShortcutKey: UInt32, CaseIterable {
  case record = 1
  case mode
}

@MainActor final class GlobalShortcuts {
  static let shared = GlobalShortcuts()
  private init() {}

  private var handler: EventHandlerRef?
  private var keys: [EventHotKeyRef] = []
  private var trigger: ((ShortcutKey, Bool, TimeInterval) -> Void)?

  func install(trigger: @escaping (ShortcutKey, Bool, TimeInterval) -> Void) throws {
    self.trigger = trigger
    guard handler == nil else { return }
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
        guard result == noErr, identifier.signature == 0x564F_4943,
          let key = ShortcutKey(rawValue: identifier.id)
        else { return OSStatus(eventNotHandledErr) }
        let down = GetEventKind(event) == kEventHotKeyPressed
        let time = GetEventTime(event)
        // Application-target keyboard events arrive on the main event loop in timestamp order.
        MainActor.assumeIsolated { GlobalShortcuts.shared.trigger?(key, down, time) }
        return noErr
      }, 2, &events, nil, &handler)
    guard status == noErr else { throw VoiceError.message("Could not install keyboard shortcuts.") }
    for key in ShortcutKey.allCases {
      var ref: EventHotKeyRef?
      let code = key == .record ? kVK_Space : kVK_ANSI_P
      let result = RegisterEventHotKey(
        UInt32(code), UInt32(controlKey | optionKey),
        EventHotKeyID(signature: 0x564F_4943, id: key.rawValue),
        GetApplicationEventTarget(), 0, &ref)
      guard result == noErr, let ref else {
        for key in keys { UnregisterEventHotKey(key) }
        keys = []
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        throw VoiceError.message(
          "Control + Option shortcut is in use. Quit the conflicting app and reopen VoiceCode.")
      }
      keys.append(ref)
    }
  }
}
