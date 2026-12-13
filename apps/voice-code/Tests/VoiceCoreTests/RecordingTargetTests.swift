import Foundation
import Testing

@testable import VoiceCode

@MainActor @Test func onlyFocusedInsertionReadsTheFrontmostSelection() async throws {
  for (destination, deliver, expectedReads) in [
    (Destination.neovim, true, 0), (.neovim, false, 0), (.focusedApp, false, 0),
    (.focusedApp, true, 1),
  ] {
    var reads = 0
    let model = AppModel(captureTarget: {
      reads += 1
      return nil
    })
    model.destination = destination
    model.mode = .python
    model.toggle(deliver: deliver)
    // Cancel in the same main-actor turn, before preparation can reach a device or socket.
    model.cancelOperation()
    #expect(reads == expectedReads)
    if !deliver { #expect(model.targetName == "Preview only") }
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while model.busy, ContinuousClock.now < deadline { await Task.yield() }
    #expect(model.phase == .ready)
    #expect(model.result.isEmpty)
  }
}
