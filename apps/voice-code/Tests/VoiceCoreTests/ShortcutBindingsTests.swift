import Foundation
import Testing

@testable import VoiceCode

@MainActor private final class TestShortcutInstaller: ShortcutInstalling {
  var unavailable: ShortcutPreset?
  var attempts: [ShortcutPreset] = []
  var bindings = ShortcutBindings<UInt32>()

  func install(
    _ preset: ShortcutPreset, trigger: @escaping (ShortcutKey, Bool, TimeInterval) -> Void
  ) throws {
    attempts.append(preset)
    let blocked = preset == unavailable
    try bindings.replace(
      with: preset, register: { key, id in key == .mode && blocked ? nil : id },
      release: { _ in })
  }
}

@MainActor @Test func retryTargetsTheRejectedPairUntilBothHotkeysAreAvailable() throws {
  let suite = "VoiceCodeTest." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let installer = TestShortcutInstaller()
  let model = AppModel(shortcutInstaller: installer, shortcutDefaults: defaults)
  model.installShortcuts()
  installer.unavailable = .controlCommand
  model.installShortcuts(.controlCommand)
  model.installShortcuts()
  #expect(installer.attempts == [.controlOption, .controlCommand, .controlCommand])
  #expect(model.shortcutConflict?.preset == .controlCommand)
  #expect(model.shortcutsAvailable)
  #expect(model.shortcutPreset == .controlOption)
  #expect(installer.bindings.active == .controlOption)
  #expect(ShortcutPreset.saved(in: defaults) == .controlOption)

  installer.unavailable = nil
  model.installShortcuts()
  #expect(model.shortcutConflict == nil)
  #expect(model.shortcutPreset == .controlCommand)
  #expect(installer.bindings.active == .controlCommand)
  #expect(ShortcutPreset.saved(in: defaults) == .controlCommand)
}

@MainActor @Test func explicitShortcutChoiceSupersedesAnInitialConflict() throws {
  let suite = "VoiceCodeTest." + UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let installer = TestShortcutInstaller()
  installer.unavailable = .controlOption
  let model = AppModel(shortcutInstaller: installer, shortcutDefaults: defaults)
  model.installShortcuts()
  #expect(!model.shortcutsAvailable)
  #expect(model.shortcutConflict?.preset == .controlOption)
  model.installShortcuts(.controlOptionShift)
  #expect(model.shortcutsAvailable)
  #expect(model.shortcutConflict == nil)
  #expect(ShortcutPreset.saved(in: defaults) == .controlOptionShift)
}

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
