import AVFoundation
import Foundation
import Testing

@testable import VoiceCode

@MainActor private final class NoRecorder: RecordingDevice {
  let isRecording = false
  let reachedLimit = false
  var level: Float { 0 }
  func start(limit: TimeInterval) async throws {
    Issue.record("Import started a microphone operation")
    throw CancellationError()
  }
  func stop() throws -> URL { throw CancellationError() }
  func cleanup() {}
}

@MainActor private func importModel() -> AppModel {
  let model = AppModel(
    captureTarget: {
      Issue.record("An import must not read a focused selection")
      return nil
    }, recorder: NoRecorder(), presentOverlay: { _ in })
  model.settings.useContext = false
  return model
}

@MainActor private func waitForImport(_ model: AppModel) async throws {
  let deadline = ContinuousClock.now + .seconds(10)
  while model.busy && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  try #require(!model.busy)
}

@MainActor @Test func pickerCancellationKeepsThePreviousResultAndRejectsShortcuts() async throws {
  let model = importModel()
  model.input = "Keep this message"
  model.tryInstruction()
  try await waitForImport(model)
  let message = model.message
  var finish: (@MainActor (URL?) -> Void)?
  model.importAudio { finish = $0 }
  #expect(model.phase == .choosingAudio)
  #expect(!model.canCancel)
  model.shortcut(.mode, down: true, time: 1)
  model.shortcut(.mode, down: false, time: 1.1)
  model.shortcut(.record, down: true, time: 2)
  model.shortcut(.record, down: false, time: 3)
  model.importAudio { _ in Issue.record("A second picker opened during a selection") }
  try #require(model.phase == .choosingAudio)
  finish?(nil)
  #expect(model.phase == .ready)
  #expect(model.mode == .dictation)
  #expect(model.message == message)
  #expect(model.result == model.input)
}

@MainActor @Test func unreadableImportReturnsToReadyWithRecoveryGuidance() async throws {
  let model = importModel()
  model.input = "A previous result"
  model.tryInstruction()
  try await waitForImport(model)
  let missing = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".wav")
  model.importAudio { $0(missing) }
  try await waitForImport(model)
  #expect(model.isError)
  #expect(model.message.contains("WAV"))
  #expect(!model.message.contains(missing.path))
  #expect(model.result == "A previous result")
  #expect(model.transcript == "A previous result")
}

private func createAudio(at url: URL) throws {
  let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
  let file = try AVAudioFile(forWriting: url, settings: format.settings)
  let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410))
  buffer.frameLength = buffer.frameCapacity
  let samples = try #require(buffer.floatChannelData?[0])
  for index in 0..<4410 { samples[index] = 0.1 * sin(Float(index) * 0.1) }
  try file.write(from: buffer)
}

@MainActor @Test func cancellingDuringTranscriptionCleansConvertedAudioAndAllowsAnotherImport()
  async throws
{
  let files = FileManager.default
  let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try files.createDirectory(
    at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? files.removeItem(at: dir) }
  let source = dir.appendingPathComponent("my café sample.wav")
  try createAudio(at: source)
  let original = try Data(contentsOf: source)
  let model = importModel()
  let executable = dir.appendingPathComponent("test whisper")
  let receipt = dir.appendingPathComponent("input-path")
  // A stand-in CLI sees only afconvert's output. The first invocation stays alive until cancelled.
  try """
  #!/bin/sh
  set -eu
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -of) shift; output=$1 ;;
      -f) shift; input=$1 ;;
      -m) shift; receipt=$1 ;;
    esac
    shift
  done
  printf '%s' "$input" > "$receipt"
  if [ ! -f "$receipt.ready" ]; then exec /bin/sleep 15; fi
  printf 'Recovered preview' > "$output.txt"
  """.write(to: executable, atomically: true, encoding: .utf8)
  try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
  try Data().write(to: receipt)
  model.settings.whisper = executable.path
  model.settings.model = receipt.path
  model.input = "Keep through cancellation"
  model.tryInstruction()
  try await waitForImport(model)
  model.importAudio { $0(source) }
  defer { model.cancelOperation() }
  let deadline = ContinuousClock.now + .seconds(10)
  var input = ""
  while input.isEmpty && model.busy && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
    input = try String(contentsOf: receipt, encoding: .utf8)
  }
  try #require(!input.isEmpty)
  let converted = URL(fileURLWithPath: input)
  #expect(converted != source)
  #expect(try AVAudioFile(forReading: converted).processingFormat.sampleRate == 16000)
  model.cancelOperation()
  try await waitForImport(model)
  #expect(!model.isError)
  #expect(model.result == "Keep through cancellation")
  #expect(!files.fileExists(atPath: converted.deletingLastPathComponent().path))
  try Data().write(to: receipt.appendingPathExtension("ready"))
  model.importAudio { $0(source) }
  try await waitForImport(model)
  #expect(model.result == "Recovered preview")
  #expect(model.transcript == "Recovered preview")
  #expect(model.targetName == "Preview only")
  #expect(try Data(contentsOf: source) == original)
  let last = try String(contentsOf: receipt, encoding: .utf8)
  #expect(!files.fileExists(atPath: URL(fileURLWithPath: last).deletingLastPathComponent().path))
}
