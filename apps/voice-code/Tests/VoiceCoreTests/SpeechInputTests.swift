import AVFoundation
import Foundation
import Testing

@testable import VoiceCode
@testable import VoiceCore

@Test func whisperHintsUseSpokenWordsInEditorPriorityOrder() throws {
  let identifiers = ["_user_count", "request__timeout", "__user_count__", "JSON", "café_total"]
  let prompt = try #require(SpeechInput.whisperPrompt(identifiers: identifiers))
  #expect(prompt == "user count, request timeout, JSON, café total.")
  #expect(SpeechInput.whisperPrompt(identifiers: ["_", "___"]) == nil)
}

@Test func whisperHintsBoundBytesWithoutCuttingIdentifiers() throws {
  let oversized = String(repeating: "x", count: 10000)
  let values = (0..<200).map { "café_receipt_\($0)" }
  let prompt = try #require(SpeechInput.whisperPrompt(identifiers: [oversized] + values))
  #expect(prompt.utf8.count <= 384)
  #expect(prompt.hasSuffix("."))
  let phrases = String(prompt.dropLast()).components(separatedBy: ", ")
  #expect(phrases.first == "café receipt 0")
  #expect(phrases == phrases.indices.map { "café receipt \($0)" })
  let small = try #require(SpeechInput.whisperPrompt(identifiers: (0..<200).map { "n\($0)" }))
  #expect(small.components(separatedBy: ", ").count == 60)
}

// Recorder and the import converter both produce 16-bit, 16 kHz mono PCM.
func recording(_ samples: [Int16]) throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString + ".wav")
  let format = try #require(
    AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false)
  )
  let file = try AVAudioFile(
    forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: false)
  if !samples.isEmpty {
    let buffer = try #require(
      AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
    buffer.frameLength = buffer.frameCapacity
    let channel = try #require(buffer.int16ChannelData?[0])
    channel.update(from: samples, count: samples.count)
    try file.write(from: buffer)
  }
  return url
}

private enum SilentFixture: CaseIterable {
  case empty, digitalSilence, nearSilence, offset, click, boundaryClick

  var samples: [Int16] {
    switch self {
    case .empty: []
    case .digitalSilence: Array(repeating: 0, count: 32000)
    case .nearSilence: (0..<32000).map { $0.isMultiple(of: 2) ? 2 : -2 }
    case .offset: Array(repeating: 200, count: 32000)
    case .click: Array(repeating: 0, count: 16000) + [32000] + Array(repeating: 0, count: 15999)
    case .boundaryClick:
      // A bipolar impulse lands on both sides of the one-second boundary.
      Array(repeating: 0, count: 15999) + [32000, -32000] + Array(repeating: 0, count: 15999)
    }
  }
}

@Test(arguments: SilentFixture.allCases)
private func silentInputDoesNotLaunchWhisper(_ fixture: SilentFixture) async throws {
  let url = try recording(fixture.samples)
  defer { try? FileManager.default.removeItem(at: url) }
  do {
    _ = try await SpeechInput.transcribe(audio: url) { _, _ in
      Issue.record("Silent audio must be rejected before running Whisper")
      return "Thank you."
    }
    Issue.record("A hallucinated transcript must not escape")
  } catch let error as VoiceError {
    #expect(error.localizedDescription.contains("No speech detected"))
  }
}

@Test func quietSignalAfterLongPausePreservesRealWords() async throws {
  // Peak level about -50 dBFS. Long leading silence must not dilute the active part.
  let signal: [Int16] = (0..<2400).map { Int16(100 * sin(Double($0) * 0.1)) }
  let url = try recording(Array(repeating: 0, count: 160015) + signal)
  defer { try? FileManager.default.removeItem(at: url) }
  let text = try await SpeechInput.transcribe(audio: url) { _, _ in "  Thank you.\n" }
  #expect(text == "Thank you.")
}

@Test(arguments: ["", "  \n", " [BLANK_AUDIO]\n"])
func whisperCanStillReportNoSpeechForAudibleInput(_ transcript: String) async throws {
  let url = try recording((0..<16000).map { $0.isMultiple(of: 2) ? 1000 : -1000 })
  defer { try? FileManager.default.removeItem(at: url) }
  await #expect(throws: VoiceError.self) {
    try await SpeechInput.transcribe(audio: url) { _, _ in transcript }
  }
}

@Test func cancelledSpeechInputNeverOpensAudioOrRunsWhisper() async {
  let work = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await SpeechInput.transcribe(audio: URL(filePath: "/missing.wav")) { _, _ in
      Issue.record("A cancelled input must not run Whisper")
      return "late transcript"
    }
  }
  await #expect(throws: CancellationError.self) { try await work.value }
}

private func whisperRange(_ samples: [Int16]) async throws -> String {
  let files = FileManager.default
  let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try files.createDirectory(
    at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? files.removeItem(at: directory) }
  let executable = directory.appendingPathComponent("stand-in whisper")
  // Echo the CLI offset and optional duration. No model or microphone is needed.
  try """
  #!/bin/sh
  set -eu
  offset=0
  duration=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -ot) shift; offset=$1 ;;
      -d) shift; duration=",$1" ;;
      -of) shift; output=$1 ;;
    esac
    shift
  done
  printf '%s%s' "$offset" "$duration" > "$output.txt"
  """.write(to: executable, atomically: true, encoding: .utf8)
  try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
  let settings = Settings(
    whisper: executable.path, model: executable.path, ollama: "", codingModel: "",
    nvim: "", socket: "", useContext: false)
  let url = try recording(samples)
  defer { try? files.removeItem(at: url) }
  return try await Models.transcribe(audio: url, settings: settings, context: nil)
}

@Test func whisperSkipsOnlyConstantSamplesBeforeTheFirstSound() async throws {
  let signal: [Int16] = (0..<2400).map { Int16(100 * sin(Double($0) * 0.1)) }
  func start(_ lead: [Int16]) async throws -> String {
    try await whisperRange(lead + signal)
  }
  // A thirty-second pause should leave one second of pre-roll.
  var leading = Array(repeating: Int16(0), count: 30 * 16000)
  #expect(try await start(leading) == "29000")
  // An exact DC offset is still silence, even if every sample is nonzero.
  #expect(try await start(Array(repeating: 1, count: 30 * 16000)) == "29000")
  #expect(try await start(Array(repeating: -150, count: 31 * 16000)) == "30000")
  // A one-bit change exactly at a window boundary could be a quiet onset.
  let stepped =
    Array(repeating: Int16(200), count: 2 * 16000)
    + Array(repeating: Int16(201), count: 2 * 16000)
  #expect(try await start(stepped) == "1000")
  // Even a single low-amplitude sample must stop trimming, independent of
  // whether it would qualify as speech on its own.
  leading[500] = 1
  #expect(try await start(leading) == "0")
  #expect(try await start(Array(repeating: 0, count: 8000)) == "0")
}

@Test func whisperOmitsSilentTailsWithoutCuttingQuietEndingsOrPauses() async throws {
  let signal: [Int16] = (0..<1600).map { $0.isMultiple(of: 2) ? 100 : -100 }
  let silence = Array(repeating: Int16(0), count: 30 * 16000)
  let offset = Array(repeating: Int16(-200), count: 30 * 16000)
  // The CLI duration starts at the requested offset. Keep the 100 ms signal
  // and one second on each available side.
  #expect(try await whisperRange(signal + silence) == "0,1100")
  #expect(try await whisperRange(silence + signal + offset) == "29000,2100")
  #expect(try await whisperRange(signal + silence.prefix(8000)) == "0")
  // A single quiet sample after a long pause must extend the duration.
  // Round up to the next 10 ms so even the end of a partial window survives.
  let quietEnding = signal + silence + [1]
  #expect(try await whisperRange(quietEnding + silence) == "0,31110")
  #expect(try await whisperRange(quietEnding) == "0")
}

// Repeat a fixed, balanced sequence so the tests have reproducible low-level
// broadband padding on both sides of a known signal.
private func noise(_ peak: Int16) -> [Int16] {
  let block: [Int16] = [1, 1, 1, 1, 1, -1, -1, 1, -1, 1, -1, -1, 1, -1, -1, -1]
  return Array(repeating: block.map { $0 * peak }, count: 3_000).flatMap { $0 }
}

@Test(arguments: [Int16(1), 16, 48])
func faintNoiseCannotStartWhisperOrExtendTheRecording(peak: Int16) async throws {
  let padding = noise(peak)
  await #expect(throws: VoiceError.self) { try await whisperRange(padding) }
  // A quiet 250 Hz wave has less peak amplitude than some of the noise.
  let word = (0..<1600).map { Int16(30 * sin(Double($0) * .pi / 32)) }
  #expect(try await whisperRange(padding + word + padding) == "2000,2100")
  // Never remove a pause between words.
  let pair = word + padding + word
  #expect(try await whisperRange(padding + pair + padding) == "2000,5200")
}

@Test func quietTonesDoNotLookLikeRandomPadding() async throws {
  // A 4 kHz tone changes sign about as often as noise but repeats regularly.
  let tone = Array(repeating: [24, 24, -24, -24] as [Int16], count: 400).flatMap { $0 }
  let padding = noise(16)
  #expect(try await whisperRange(padding + tone + padding) == "2000,2100")
}

@Test func noiseBeyondDigitalSilenceDoesNotSetItsReferenceLevel() async throws {
  let padding = noise(48)
  let silence = Array(repeating: Int16(0), count: 3 * 16000)
  let word = (0..<1600).map { Int16(30 * sin(Double($0) * .pi / 32)) }
  #expect(try await whisperRange(padding + silence + word + silence + padding) == "5000,2100")
  // Preserve a one-bit change in the constant segment, even after random padding.
  var onset = silence
  onset[16000] = 1
  #expect(try await whisperRange(padding + onset + word) == "3000")
  #expect(try await whisperRange(word + onset + padding) == "0,2110")
}
