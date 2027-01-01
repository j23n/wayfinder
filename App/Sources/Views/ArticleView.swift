import SwiftUI
// Its session isn't marked as Sendable, and `translationTask` gives it to the main actor. Each is used by one task only
@preconcurrency import Translation
import WayfinderKit

/// The start of a place's article from Wikipedia, on the place's page. Nothing without one.
struct About: View {
    @Environment(AppModel.self) private var model
    let place: Place
    @State private var article: Article?
    @State private var picture: UIImage?
    @State private var languages: [String] = []
    @State private var translated: String?
    @State private var translation: TranslationSession.Configuration?
    @State private var failed = false
    @State private var canTranslate = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let article {
                SectionTitle("About")
                HStack(alignment: .top, spacing: 14) {
                    Text(translated ?? article.lead).font(.subheadline).lineLimit(6).environment(\.locale, Locale(identifier: article.language)).frame(maxWidth: .infinity, alignment: .leading)
                    if let picture {
                        // The article has it in full, with its author
                        Button { model.read(place, translates: translated != nil) } label: {
                            Image(uiImage: picture).resizable().scaledToFill().frame(width: 104, height: 116).clipShape(.rect(cornerRadius: 12)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Picture of \(place.title)")
                    }
                }
                if canTranslate, translated == nil {
                    Button { failed = false; translation = .to(own, from: article.language, after: translation) } label: { Label("Translate to \(Language.name(own))", systemImage: "translate") }
                        .buttonStyle(BoxButton()).padding(.top, 10)
                    if failed { Text(Language.failed).font(.footnote).foregroundStyle(Theme.red).padding(.top, 8) }
                }
                HStack {
                    Button("Read more") { model.read(place, translates: translated != nil) }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.transit).frame(minHeight: 44).contentShape(.rect)
                    Spacer()
                    Text(translated != nil ? "From Wikipedia, translated" : article.language == own ? "From Wikipedia" : "From Wikipedia, in \(Language.name(article.language))").font(.footnote).foregroundStyle(Theme.muted)
                }
                .font(.subheadline)
            }
        }
        .task(id: place.id) {
            let search = model.articles, place = place, preferred = Locale.preferredLanguages
            let found = await Task.detached { () -> ([String], Article?, UIImage?) in
                let languages = search.languages(of: place, preferred: preferred)
                let article = languages.first.flatMap { search.article(of: place, in: $0) }
                return (languages, article, search.picture(of: place).flatMap { UIImage(data: $0.data)?.preparingForDisplay() })
            }.value
            (languages, article, picture) = found
            if let article { canTranslate = await Language.canTranslate(article.language, to: own) }
        }
        .translationTask(translation) { session in
            guard let lead = article?.lead else { return }
            do { translated = try await session.translate(lead).targetText } catch { failed = !(error is CancellationError) }
        }
    }

    private var own: String { Language.own }
}

/// A whole article. Names of places that a map on the device has are links to them.
struct ArticleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let place: Place
    @State private var article: Article?
    @State private var languages: [String] = []
    /// The entries in Wikidata that a map on the device has a place for.
    @State private var known: Set<String> = []
    @State private var picture: (image: UIImage, about: Picture)?
    /// The parts in the person's language.
    @State private var translated: [Article.Part]?
    @State private var translation: TranslationSession.Configuration?
    @State private var isTranslating = false
    @State private var failed = false
    @State private var canTranslate = false
    @State private var position = ScrollPosition(idType: Int.self)
    @State private var spot = Spot()

    private nonisolated static let scheme = "wayfinder-article"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 20)
            if let article {
                Line()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let picture { view(of: picture.image, about: picture.about).padding(.top, 14).id(-2) }
                        if isTranslating || translated != nil || failed { state(article).padding(.top, 14).id(-1) }
                        ForEach(Array((translated ?? article.parts).enumerated()), id: \.offset) { index, part in
                            view(of: part).onGeometryChange(for: Spot.Frame.self) { Spot.Frame(y: $0.frame(in: .scrollView).minY, inText: $0.frame(in: .named(Self.scheme)).minY, height: $0.size.height) } action: { moved(index, to: $0) }
                        }
                        credit(article).id(Int.max)
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                    .coordinateSpace(.named(Self.scheme))
                }
                .scrollPosition($position, anchor: .top)
                .id([place.id, article.language])  // Another article starts at its top
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == Self.scheme else { return .systemAction }
            keep()
            model.openLinked(url.lastPathComponent)
            return .handled
        })
        .task(id: place.id) { await load(model.reading[place.id]?.language) }
        .onDisappear { keep() }
        .translationTask(translation) { session in
            guard let article else { return }
            isTranslating = true
            defer { isTranslating = false }
            do {
                var parts = article.parts
                for answer in try await session.translations(from: Self.requests(for: parts)) {
                    if let i = answer.clientIdentifier.flatMap(Int.init), parts.indices.contains(i) { parts[i] = parts[i].translated(answer.targetText) }
                }
                translated = parts
            } catch { failed = !(error is CancellationError) }
        }
    }

    /// Outside the main actor, so that the session may take them.
    private nonisolated static func requests(for parts: [Article.Part]) -> sending [TranslationSession.Request] {
        parts.enumerated().map { TranslationSession.Request(sourceText: $0.element.text, clientIdentifier: String($0.offset)) }
    }

    private func load(_ language: String?) async {
        let search = model.articles, place = place, preferred = Locale.preferredLanguages
        let found = await Task.detached { () -> ([String], Article?, Set<String>, (UIImage, Picture)?) in
            let languages = search.languages(of: place, preferred: preferred)
            guard let first = language ?? languages.first, let article = search.article(of: place, in: first) else { return (languages, nil, [], nil) }
            let ids = Set(article.parts.flatMap(\.links).map(\.id))
            let picture = search.picture(of: place).flatMap { p in UIImage(data: p.data)?.preparingForDisplay().map { ($0, p) } }
            return (languages, article, ids.filter { search.place($0) != nil }, picture)
        }.value
        (languages, article, known) = (found.0, found.1, found.2)
        picture = found.3.map { (image: $0.0, about: $0.1) }
        translated = nil
        failed = false
        guard let article else { return }
        let before = model.reading[place.id]
        position = ScrollPosition(idType: Int.self)  // Its top edge would also move the text 20 points to the left
        (spot.part, spot.past, spot.wanted) = (nil, 0, nil)
        if let before, before.language == article.language, let part = before.part {
            spot.wanted = (part, before.past)
            position.scrollTo(id: part, anchor: .top)
        }
        canTranslate = await Language.canTranslate(article.language, to: Language.own)
        if before?.translates == true { translate() }
    }

    private func translate() {
        guard let article else { return }
        failed = false
        translation = .to(Language.own, from: article.language, after: translation)
    }

    /// Remembers where the person was, for when they come back from another place.
    private func keep() {
        guard let article else { return }
        model.reading[place.id] = .init(language: article.language, translates: translated != nil || isTranslating, part: spot.part, past: spot.past)
    }

    /// A part has a new place on the screen. The one at the top is where the person is.
    private func moved(_ part: Int, to frame: Spot.Frame) {
        if let wanted = spot.wanted {
            // The part is there now, so the line in it can be found
            guard wanted.part == part else { return }
            spot.wanted = nil
            (spot.part, spot.past) = wanted
            if wanted.past > 0 { position.scrollTo(y: frame.inText + wanted.past) }
        } else if frame.y <= 1, frame.y + frame.height > 1 {
            (spot.part, spot.past) = (part, max(0, -frame.y))
        } else if part == 0, frame.y > 1 {
            (spot.part, spot.past) = (nil, 0)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { model.back() } label: { Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold)) }.buttonStyle(RoundButton()).accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 1) {
                Text(article?.title ?? place.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                if let url = article?.url {
                    Button { openURL(url) } label: { HStack(spacing: 3) { Text("View on Wikipedia").lineLimit(1).minimumScaleFactor(0.8); Image(systemName: "arrow.up.right").imageScale(.small) } }
                        .buttonStyle(.plain).font(.footnote).foregroundStyle(Theme.transit)
                }
            }
            Spacer(minLength: 0)
            if let article, !article.contents.isEmpty {
                Menu {
                    ForEach(article.contents, id: \.index) { index, part in
                        // A menu can't indent the second line of a long name
                        Button((part.kind == .subheading ? "–  " : "") + (translated?[index].text ?? part.text)) { withAnimation { position.scrollTo(id: index, anchor: .top) } }
                    }
                } label: { Image(systemName: "list.bullet").font(.system(size: 14, weight: .semibold)) }
                    .menuOrder(.fixed)
                    .buttonStyle(RoundButton())
                    .accessibilityLabel("Contents")
            }
            if let article, languages.count > 1 || canTranslate { languageMenu(article) }
        }
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private func languageMenu(_ article: Article) -> some View {
        Menu {
            ForEach(languages, id: \.self) { language in
                Button { if language == article.language { translated = nil } else { model.reading[place.id] = nil; Task { await load(language) } } } label: {
                    if language == article.language, translated == nil { Label(Language.ownName(language), systemImage: "checkmark") } else { Text(Language.ownName(language)) }
                }
            }
            if canTranslate, translated == nil { Button("Translate to \(Language.name(Language.own))", systemImage: "translate") { translate() } }
        } label: {
            HStack(spacing: 4) {
                Text(translated == nil ? Language.ownName(article.language) : Language.ownName(Language.own))
                Image(systemName: "chevron.down").imageScale(.small)
            }
            .font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink).padding(.horizontal, 12).frame(height: 36).background(Theme.soft, in: .capsule)
        }
        .accessibilityLabel("Language")
    }

    private func view(of image: UIImage, about picture: Picture) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 420).clipShape(.rect(cornerRadius: 12)).accessibilityLabel("Picture of \(place.title)")
            Text(credit(picture)).font(.footnote).foregroundStyle(Theme.muted)
        }
    }

    /// Who made a picture, and links to its license and its page.
    private func credit(_ picture: Picture) -> AttributedString {
        func link(_ text: String, _ url: URL?) -> AttributedString {
            var out = AttributedString(text)
            if let url { (out.link, out.foregroundColor) = (url, Theme.transit) }
            return out
        }
        return AttributedString("Picture: \(picture.author), ") + link(picture.license, picture.licenseURL) + AttributedString(", from ") + link("Wikimedia Commons", picture.page)
    }

    @ViewBuilder private func state(_ article: Article) -> some View {
        HStack {
            if isTranslating { ProgressView(); Text("Translating…") } else if failed { Text(Language.failed) } else { Text("Translated from \(Language.name(article.language)) on this device") }
            Spacer(minLength: 0)
            if translated != nil { Button("Show original") { translated = nil }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.transit) }
        }
        .font(.footnote)
        .padding(12)
        .background(Theme.soft, in: .rect(cornerRadius: 10))
    }

    @ViewBuilder private func view(of part: Article.Part) -> some View {
        switch part.kind {
        case .heading: Text(part.text).font(.title3.bold()).padding(.top, 22).accessibilityAddTraits(.isHeader)
        case .subheading: Text(part.text).font(.headline).padding(.top, 14).accessibilityAddTraits(.isHeader)
        case .paragraph: Text(words(part)).padding(.top, 10).lineSpacing(3)
        case .item: HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").accessibilityHidden(true); Text(words(part)).lineSpacing(3) }.padding(.top, 6)
        }
    }

    private func words(_ part: Article.Part) -> AttributedString {
        var out = AttributedString(part.text)
        for link in part.links where known.contains(link.id) {
            guard let range = link.range(in: part.text), let place = Range(range, in: out), let url = URL(string: "\(Self.scheme):/\(link.id)") else { continue }
            out[place].link = url
            out[place].foregroundColor = Theme.transit
        }
        return out
    }

    private func credit(_ article: Article) -> some View {
        let day = (try? Date(article.date, strategy: .iso8601.year().month().day())).map { ", as of " + $0.formatted(.dateTime.year().month(.wide).day()) } ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            Line()
            Text("From the Wikipedia article “\(article.title)”, by its authors\(day). Shortened: no tables, notes or references.\(translated == nil ? "" : " Translated on this device.")").padding(.top, 8)
            if let url = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/") { Link("License: CC BY-SA 4.0", destination: url).foregroundStyle(Theme.transit) }
        }
        .font(.footnote)
        .foregroundStyle(Theme.muted)
        .padding(.top, 24)
    }
}

/// Where the person is in an article: the part at the top of the screen, and how far its start is above it. The views don't
/// watch it, as it changes all the time while the person scrolls.
@MainActor private final class Spot {
    struct Frame: Equatable, Sendable { var y, inText, height: CGFloat }

    /// Nil above the first part, where the picture is.
    var part: Int?
    var past: CGFloat = 0
    /// Where to go back to, until that part is there.
    var wanted: (part: Int, past: CGFloat)?
}

/// The languages of articles, and the system's translation between them. It asks the person before it downloads a language.
@MainActor private enum Language {
    /// The person's first language, such as "en".
    static var own: String { Locale.Language(identifier: Locale.preferredLanguages.first ?? "en").languageCode?.identifier ?? "en" }
    static let failed = "This couldn’t be translated."

    /// Its name in the app's language: "Italian".
    static func name(_ code: String) -> String { Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? code }
    /// Its name in itself: "Italiano".
    static func ownName(_ code: String) -> String { Locale(identifier: code).localizedString(forLanguageCode: code).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code }

    static func canTranslate(_ code: String, to own: String) async -> Bool {
        guard code != own else { return false }
        return await LanguageAvailability().status(from: Locale.Language(identifier: code), to: Locale.Language(identifier: own)) != .unsupported
    }
}

private extension TranslationSession.Configuration {
    /// The same languages again need a new version, or nothing happens.
    static func to(_ own: String, from code: String, after old: Self?) -> Self {
        var new = Self(source: Locale.Language(identifier: code), target: Locale.Language(identifier: own))
        if var old, old.source == new.source, old.target == new.target { old.invalidate(); new = old }
        return new
    }
}
