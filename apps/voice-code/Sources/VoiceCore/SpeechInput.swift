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
    var initialLevel: Float = 0
    var firstSound: AVAudioFramePosition?
    while file.framePosition < file.length {
      try Task.checkCancellation()
      let start = file.framePosition
      try file.read(into: buffer)
      let frames = Int(buffer.frameLength)
      guard frames > 0 else { break }
      // Some files encode silence at a fixed nonzero level. Preserve even a
      // one-bit change, including one exactly between windows.
      let window = UnsafeBufferPointer(start: samples, count: frames)
      if start == 0 { initialLevel = samples[0] }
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

  // Whisper can invent words in a silent final segment. Look backwards only
  // through the constant suffix, keeping quiet sounds and all internal pauses.
  private static func recognitionDuration(_ file: AVAudioFile, offset: Int) throws -> Int? {
    let second: AVAudioFramePosition = 16_000
    guard file.length > second,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(second)),
      let samples = buffer.floatChannelData?[0]
    else { return nil }
    var end = file.length
    var finalLevel: Float = 0
    while end > 0 {
      try Task.checkCancellation()
      let start = max(0, end - second)
      let count = AVAudioFrameCount(end - start)
      file.framePosition = start
      try file.read(into: buffer, frameCount: count)
      guard buffer.frameLength == count else { return nil }
      let chunk = UnsafeBufferPointer(start: samples, count: Int(count))
      if end == file.length { finalLevel = chunk[chunk.count - 1] }
      if let index = chunk.lastIndex(where: { $0 != finalLevel }) {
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
