import AVFoundation

/// Speaks localized instructions during navigation (AVSpeechSynthesizer,
/// entirely on-device). Used by the route preview and, later, the
/// turn-by-turn session driver.
@MainActor
final class VoiceGuide {
    static let shared = VoiceGuide()

    private let synthesizer = AVSpeechSynthesizer()

    var isSpeaking: Bool { synthesizer.isSpeaking }

    func speak(_ text: String) {
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = 0.475   // AVSpeechUtteranceDefaultRate (0.5), slightly slower
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}
