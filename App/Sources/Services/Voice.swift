import AVFoundation

/// Says the directions out loud, over music that gets quieter while it speaks.
@MainActor
final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var english: AVSpeechSynthesisVoice?
    /// What to say once the voice is there. Only the last text still matters by then.
    private var waiting: String?
    var isOn = true { didSet { if !isOn { stop() } } }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String) {
        guard isOn, !text.isEmpty else { return }
        waiting = text
        Task {
            if english == nil { english = await Self.findEnglish() }
            if let text = waiting { waiting = nil; speak(text) }
        }
    }

    /// Away from the screen's thread: the system can take long to answer.
    private nonisolated static func findEnglish() async -> sending AVSpeechSynthesisVoice? { AVSpeechSynthesisVoice(language: "en-US") }

    private func speak(_ text: String) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        let line = AVSpeechUtterance(string: text)
        line.voice = english
        synthesizer.speak(line)
    }

    func stop() {
        waiting = nil
        synthesizer.stopSpeaking(at: .immediate)
        quiet()
    }

    private func quiet() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if !self.synthesizer.isSpeaking { self.quiet() } }
    }
}
