import Foundation
import AVFoundation

/// Calm German-only TTS voice engine (`de-DE`) with audio ducking and duplicate protection.
final class VoiceGuidance {
    private let synthesizer = AVSpeechSynthesizer()
    private var lastText: String = ""
    private var lastTime: TimeInterval = 0
    var isEnabled: Bool = true

    init() {
        configureAudioSession()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
    }

    func speak(_ text: String, flush: Bool = false) {
        guard isEnabled else { return }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        if !flush && cleaned == lastText && (now - lastTime) < 3.5 {
            return
        }
        lastText = cleaned
        lastTime = now

        if flush && synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = AVSpeechSynthesisVoice(language: "de-DE")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.98
        utterance.pitchMultiplier = 1.0
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        lastText = ""
        lastTime = 0
    }
}
