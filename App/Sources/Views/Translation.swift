import NaturalLanguage
import OSLog
import SwiftUI
// Its session isn't marked as Sendable, and `translationTask` gives it to the main actor. Each is used by one task only
@preconcurrency import Translation

/// The languages of articles and reviews, and the system's translation between them. It asks the person before it downloads a language.
@MainActor enum Language {
    /// The person's first language, such as "en".
    static var own: String { Locale.Language(identifier: Locale.preferredLanguages.first ?? "en").languageCode?.identifier ?? "en" }

    /// Its name in the app's language: "Italian".
    static func name(_ code: String) -> String { Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? code }
    /// Its name in itself: "Italiano".
    static func ownName(_ code: String) -> String { Locale(identifier: code).localizedString(forLanguageCode: code).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code }

    static func status(_ code: String, to own: String) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: Locale.Language(identifier: code), to: Locale.Language(identifier: own))
    }

    static func canTranslate(_ code: String, to own: String) async -> Bool {
        guard code != own else { return false }
        return await status(code, to: own) != .unsupported
    }

    /// The language that a text is in, such as "it". Nil when it's too short or too mixed to tell.
    nonisolated static func of(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.key != .undetermined, best.value >= 0.6 else { return nil }
        return best.key.rawValue
    }

    /// The language of a text that the person can't read, going by the languages in the system's settings. Otherwise nil.
    /// - Parameter preferred: the person's languages, such as "de-CH".
    nonisolated static func foreign(_ text: String, preferred: [String]) -> String? {
        func code(_ id: String) -> String? { Locale.Language(identifier: id).languageCode?.identifier }
        guard let language = of(text), !preferred.contains(where: { code($0) == code(language) }) else { return nil }
        return language
    }
}

/// Translates texts into the person's language on the device, and says at every moment what it's doing.
@MainActor @Observable final class Translator {
    enum State: Equatable {
        case idle, starting
        /// The system asks the person to download the languages, and shows its own progress.
        case waiting
        case translating(done: Int, of: Int)
        case failed(String)
    }

    private(set) var state = State.idle
    /// What is translated so far, by its place in the texts.
    private(set) var texts: [Int: String] = [:]
    /// Only for a download. The system's view for it needs one of ours.
    private(set) var download: TranslationSession.Configuration?
    /// How often the system was asked for a download.
    private(set) var asked = 0
    private var wanted: (texts: [String], language: String)?
    private var task: Task<Void, Never>?

    var isBusy: Bool {
        switch state {
        case .starting, .waiting, .translating: true
        case .idle, .failed: false
        }
    }

    /// What to show while it's busy.
    var progress: String? {
        switch state {
        case .idle, .failed: nil
        case .starting: "Translating…"
        case .waiting: "Waiting for the languages…"
        case .translating(let done, let all): all > 1 ? "Translating… \(done) of \(all)" : "Translating…"
        }
    }

    /// The system may never answer, so the person can ask it again.
    var isWaiting: Bool { state == .waiting }

    func clear() {
        task?.cancel()
        (task, wanted, state, texts) = (nil, nil, .idle, [:])
    }

    func translate(_ all: [String], from language: String) {
        clear()
        (wanted, state) = ((all, language), .starting)
        task = Task {
            switch await Language.status(language, to: Language.own) {
            case .installed: await run()
            case .supported:
                guard !Task.isCancelled else { return }
                state = .waiting
                download = TranslationSession.Configuration(source: Locale.Language(identifier: language), target: Locale.Language(identifier: Language.own))
                asked += 1
            default: state = .failed("This device can’t translate from \(Language.name(language)) to \(Language.name(Language.own)).")
            }
        }
    }

    /// After the system asked about the download. The person may have said no, or it goes on in the background.
    func downloaded(_ error: (any Error)?) {
        guard state == .waiting, let language = wanted?.language else { return }
        if let error { Self.log.error("Download of a language: \(error)") }
        task = Task {
            if await Language.status(language, to: Language.own) == .installed { await run() } else if !Task.isCancelled {
                state = .failed("Translating needs \(Language.name(language)) and \(Language.name(Language.own)) on this device. Try again when they’re downloaded. You find them in the Settings app under Apps, Translate, Downloaded Languages.")
            }
        }
    }

    private func run() async {
        guard let wanted, !Task.isCancelled else { return }
        // An empty text would stop all of them
        let some = wanted.texts.enumerated().filter { $0.element.contains { $0.isLetter } }
        state = .translating(done: 0, of: some.count)
        let session = TranslationSession(installedSource: Locale.Language(identifier: wanted.language), target: Locale.Language(identifier: Language.own))
        do {
            for try await answer in session.translate(batch: some.map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }) {
                guard !Task.isCancelled else { return }
                if let i = answer.clientIdentifier.flatMap(Int.init) { texts[i] = answer.targetText }
                state = .translating(done: texts.count, of: some.count)
            }
            if !Task.isCancelled { state = texts.isEmpty ? .failed(Self.failed) : .idle }
        } catch {
            guard !Task.isCancelled else { return }
            Self.log.error("Translation: \(error)")
            state = .failed(Self.failed)
        }
    }

    private static let failed = "This couldn’t be translated. Please try again. If it keeps failing, check that Apple’s Translate app is installed. Translating can fail without it."
    private static let log = Logger(subsystem: "com.j23n.wayfinder", category: "translation")
}

/// What a translation is doing, or why it stopped. Nothing when there is nothing to say.
struct TranslationNote: View {
    let translator: Translator

    var body: some View {
        if let progress = translator.progress {
            HStack { ProgressView(); Text(progress).monospacedDigit() }.font(.footnote).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
        } else if case .failed(let why) = translator.state {
            Text(why).font(.footnote).foregroundStyle(Theme.red).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    /// Lets the system ask for the languages that a translation lacks.
    func translates(with translator: Translator) -> some View {
        // The system's window opens only once for a view, so each request gets a new one
        background { if let download = translator.download { LanguageRequest(download: download, translator: translator).id(translator.asked) } }
    }
}

private struct LanguageRequest: View {
    let download: TranslationSession.Configuration
    let translator: Translator
    @State private var started: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .task { started = download }
            .translationTask(started) { session in
                var failure: (any Error)?
                do { try await session.prepareTranslation() } catch { failure = error }
                // Cancelled when the person asked again. The new request has its own answer
                if !Task.isCancelled { translator.downloaded(failure) }
            }
    }
}
