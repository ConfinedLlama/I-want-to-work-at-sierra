import AVFoundation
import Foundation

public enum SpeechInput {
  static func spokenName(_ identifier: String) -> String {
    // Split both userCount and HTTPRequest, leaving initialisms together.
    identifier.replacingOccurrences(
      of: #"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])"#,
      with: " ", options: .regularExpression
    ).split(separator: "_").joined(separator: " ")
  }

  /// Whisper imitates the formatting of its prompt. Keep the original identifiers
  /// in EditorContext for Python, but give the speech model their spoken forms.
  public static func whisperPrompt(identifiers: [String]) -> String? {
    var prompt = ""
    var seen: Set<String> = []
    for name in identifiers.prefix(60) {
      guard name.utf8.count <= 64 else { continue }
      let words = spokenName(name)
      guard !words.isEmpty, seen.insert(words.lowercased()).inserted else { continue }
      let separator = prompt.isEmpty ? "" : ", "
      // Leave room for the period, dropping whole terms in editor priority order.
      guard prompt.utf8.count + separator.utf8.count + words.utf8.count < 384 else { break }
      prompt += separator + words
    }
    return prompt.isEmpty ? nil : prompt + "."
  }

  private static let noSpeech = VoiceError.message(
    "No speech detected. Try speaking closer to the microphone or choose audio with speech.")

  /// Both microphone and imported audio reach this boundary as 16 kHz mono WAV.
  public static func transcribe(
    audio: URL,
    recognize: (_ offsetMilliseconds: Int, _ durationMilliseconds: Int?) async throws -> String
  ) async throws -> String {
    try Task.checkCancellation()
    guard let range = try recognitionRange(audio) else { throw noSpeech }
    try Task.checkCancellation()
    let text = try await recognize(range.offset, range.duration).trimmingCharacters(
      in: .whitespacesAndNewlines)
    try Task.checkCancellation()
    guard !text.isEmpty, text != "[BLANK_AUDIO]" else { throw noSpeech }
    return text
  }

  private static func recognitionRange(_ url: URL) throws -> (offset: Int, duration: Int?)? {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let format = file.processingFormat
    guard format.sampleRate == 16000, format.channelCount == 1,
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160),
      let samples = buffer.floatChannelData?[0]
    else {
      throw VoiceError.message("Could not prepare the audio. Record again or try another file.")
    }

    // A click lasting up to 10 ms can straddle two 10 ms windows. Requiring three
    // consecutive windows above about -72 dBFS rules it out even across a boundary.
    let threshold = 8.0 / 32768
    var activeWindows = 0
    var initialLevel: Float?
    var firstSound: AVAudioFramePosition?
    while file.framePosition < file.length {
      try Task.checkCancellation()
      let start = file.framePosition
      try file.read(into: buffer)
      let frames = Int(buffer.frameLength)
      guard frames > 0 else { break }
      let window = UnsafeBufferPointer(start: samples, count: frames)
      if faintNoise(window) {
        activeWindows = 0
        continue
      }
      // Only retained windows can establish a reference for constant silence.
      // Otherwise a random first sample makes all following zeros look active.
      if initialLevel == nil { initialLevel = samples[0] }
      // Compare against the initial level to retain quiet onsets, including
      // a one-bit step exactly between two windows.
      if firstSound == nil, window.contains(where: { $0 != initialLevel }) {
        firstSound = start
      }
      var sum = 0.0
      var squares = 0.0
      for sample in window {
        let value = Double(sample)
        sum += value
        squares += value * value
      }
      let mean = sum / Double(frames)
      let active = squares / Double(frames) - mean * mean > threshold * threshold
      activeWindows = active ? activeWindows + 1 : 0
      if activeWindows == 3, let firstSound {
        // At 16 kHz each millisecond holds 16 frames. Keep one second of pre-roll.
        let offset = max(0, Int(firstSound / 16) - 1_000)
        return (offset, try recognitionDuration(file, offset: offset))
      }
    }
    return nil
  }

  // Low-level random padding can make Whisper invent words. Only treat a
  // full 10 ms window as noise when every sample is below about -54 dBFS.
  // Independent signs differ about half the time. Check several spacings
  // so a quiet, periodic tone with frequent zero crossings is preserved.
  private static func faintNoise(_ samples: UnsafeBufferPointer<Float>) -> Bool {
    guard samples.count == 160, samples.allSatisfy({ abs($0) <= 64.0 / 32768 }) else {
      return false
    }
    for lag in 1...3 {
      var changes = 0
      for i in lag..<samples.count where (samples[i] < 0) != (samples[i - lag] < 0) {
        changes += 1
      }
      guard changes > samples.count / 4, changes < 3 * samples.count / 4 else { return false }
    }
    return true
  }

  // Only search back through the suffix. Keep all pauses between words.
  private static func recognitionDuration(_ file: AVAudioFile, offset: Int) throws -> Int? {
    let second: AVAudioFramePosition = 16_000
    guard file.length > second,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(second)),
      let samples = buffer.floatChannelData?[0]
    else { return nil }
    var end = file.length
    var finalLevel: Float?
    while end > 0 {
      try Task.checkCancellation()
      let start = max(0, end - second)
      let count = AVAudioFrameCount(end - start)
      file.framePosition = start
      try file.read(into: buffer, frameCount: count)
      guard buffer.frameLength == count else { return nil }
      let chunk = UnsafeBufferPointer(start: samples, count: Int(count))
      for upper in stride(from: chunk.count, to: 0, by: -160) {
        let window = chunk[max(0, upper - 160)..<upper]
        if faintNoise(UnsafeBufferPointer(rebasing: window)) { continue }
        if finalLevel == nil { finalLevel = chunk[upper - 1] }
        guard let index = window.lastIndex(where: { $0 != finalLevel }) else { continue }
        // Keep one second after the last change. Whisper uses 10 ms steps
        // and measures duration relative to the start offset.
        let padded = start + AVAudioFramePosition(index + 1) + second
        let endMilliseconds = Int((padded + 159) / 160) * 10
        return endMilliseconds * 16 < file.length ? endMilliseconds - offset : nil
      }
      end = start
    }
    return nil
  }
}
