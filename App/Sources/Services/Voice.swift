import AVFoundation

/// Says the directions out loud, over music that gets quieter while it speaks.
@MainActor
final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    var isOn = true { didSet { if !isOn { stop() } } }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String) {
        guard isOn, !text.isEmpty else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        let line = AVSpeechUtterance(string: text)
        line.voice = AVSpeechSynthesisVoice(language: "en-US")
        synthesizer.speak(line)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        quiet()
    }

    private func quiet() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if !self.synthesizer.isSpeaking { self.quiet() } }
    }
}
