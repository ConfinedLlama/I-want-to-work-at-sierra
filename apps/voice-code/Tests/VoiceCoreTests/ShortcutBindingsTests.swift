import Foundation
import Testing

@testable import VoiceCode

@MainActor @Test func shortcutConflictRetainsBothWorkingActions() throws {
  var registrations = ShortcutBindings<UInt32>()
  var live = Set<UInt32>()
  func register(_ key: ShortcutKey, _ id: UInt32) -> UInt32? {
    live.insert(id).inserted ? id : nil
  }
  func release(_ id: UInt32) { live.remove(id) }
  try registrations.replace(with: .controlOption, register: register, release: release)
  let first = live
  #expect(first.count == 2)
  #expect(Set(first.compactMap { registrations.key(for: $0) }) == [.mode, .record])
  var refused = false
  do {
    try registrations.replace(
      with: .controlCommand,
      register: { key, id in
        key == .mode ? nil : register(key, id)
      }, release: release)
  } catch {
    refused = true
    #expect(error.localizedDescription.contains("Control + Command + P"))
  }
  #expect(refused)
  #expect(live == first)
  #expect(registrations.active == .controlOption)
  try registrations.replace(with: .controlCommand, register: register, release: release)
  #expect(live.count == 2)
  #expect(live.isDisjoint(with: first))
  #expect(first.allSatisfy { registrations.key(for: $0) == nil })
  #expect(Set(live.compactMap { registrations.key(for: $0) }) == [.mode, .record])
}

@MainActor @Test func savedShortcutFallsBackToWorkingDefaultForOldPreferences() throws {
  let suite = "VoiceCodeTest." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  #expect(ShortcutPreset.saved(in: defaults) == .controlOption)
  defaults.set("obsolete", forKey: "shortcutPreset")
  #expect(ShortcutPreset.saved(in: defaults) == .controlOption)
  defaults.set(ShortcutPreset.controlOptionShift.rawValue, forKey: "shortcutPreset")
  #expect(ShortcutPreset.saved(in: defaults) == .controlOptionShift)
}
