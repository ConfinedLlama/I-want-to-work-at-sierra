import AVFoundation
import Foundation

public enum SpeechInput {
  /// Whisper imitates the formatting of its prompt. Keep the original identifiers
  /// in EditorContext for Python, but give the speech model their spoken forms.
  public static func whisperPrompt(identifiers: [String]) -> String? {
    var prompt = ""
    var seen: Set<String> = []
    for name in identifiers.prefix(60) {
      guard name.utf8.count <= 64 else { continue }
      let words = name.split(separator: "_").joined(separator: " ")
      guard !words.isEmpty, seen.insert(words).inserted else { continue }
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
  public static func transcribe(audio: URL, recognize: () async throws -> String) async throws
    -> String
  {
    try await transcribe(audio: audio) { _ in try await recognize() }
  }

  public static func transcribe(
    audio: URL, recognize: (_ offsetMilliseconds: Int) async throws -> String
  ) async throws -> String {
    try Task.checkCancellation()
    guard let offset = try recognitionOffset(audio) else { throw noSpeech }
    try Task.checkCancellation()
    let text = try await recognize(offset).trimmingCharacters(in: .whitespacesAndNewlines)
    try Task.checkCancellation()
    guard !text.isEmpty, text != "[BLANK_AUDIO]" else { throw noSpeech }
    return text
  }

  private static func recognitionOffset(_ url: URL) throws -> Int? {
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
    var firstSound: AVAudioFramePosition?
    while file.framePosition < file.length {
      try Task.checkCancellation()
      try file.read(into: buffer)
      let frames = Int(buffer.frameLength)
      guard frames > 0 else { break }
      var sum = 0.0
      var squares = 0.0
      for sample in UnsafeBufferPointer(start: samples, count: frames) {
        let value = Double(sample)
        sum += value
        squares += value * value
      }
      // A silent first Whisper segment can invent words. Trim only complete
      // zero-valued windows, preserving even a quiet onset below the speech threshold.
      if firstSound == nil, squares > 0 {
        firstSound = file.framePosition - AVAudioFramePosition(frames)
      }
      let mean = sum / Double(frames)
      let active = squares / Double(frames) - mean * mean > threshold * threshold
      activeWindows = active ? activeWindows + 1 : 0
      if activeWindows == 3, let firstSound {
        // At 16 kHz each millisecond holds 16 frames. Keep one second of pre-roll.
        return max(0, Int(firstSound / 16) - 1_000)
      }
    }
    return nil
  }
}
