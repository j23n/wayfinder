import Foundation

/// An article from Wikipedia about a place, in one language. pipeline/articles.py shortens it and puts it into the map.
public struct Article: Hashable, Sendable {
    /// Its entry in Wikidata, such as "Q99309". The same in all languages.
    public var id: String
    /// Such as "it".
    public var language: String
    public var title: String
    public var url: URL?
    /// The day that Wikipedia had this version, such as 2026-12-01.
    public var date: String
    /// Its first paragraph.
    public var lead: String
    public var parts: [Part]

    public struct Part: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case heading, subheading, paragraph, item }
        public var kind: Kind
        public var text: String
        public var links: [Link] = []

        public init(kind: Kind, text: String, links: [Link] = []) { (self.kind, self.text, self.links) = (kind, text, links) }

        /// The same part in another language. A link stays when its words are still there, as many names are.
        public func translated(_ new: String) -> Part {
            var out = Part(kind: kind, text: new), from = new.startIndex
            for link in links {
                guard let old = link.range(in: text), let found = new.range(of: text[old], range: from ..< new.endIndex) else { continue }
                let all = new.unicodeScalars
                out.links.append(Link(start: all.distance(from: all.startIndex, to: found.lowerBound), count: all.distance(from: found.lowerBound, to: found.upperBound), id: link.id))
                from = found.upperBound
            }
            return out
        }
    }

    /// Some words that name another place with an article.
    public struct Link: Hashable, Sendable {
        /// The place in the text, counted in Unicode scalars.
        public var start: Int
        public var count: Int
        /// Its entry in Wikidata.
        public var id: String

        public init(start: Int, count: Int, id: String) { (self.start, self.count, self.id) = (start, count, id) }

        /// Nil when the text doesn't have them.
        public func range(in text: String) -> Range<String.Index>? {
            let all = text.unicodeScalars
            guard start >= 0, count > 0, let a = all.index(all.startIndex, offsetBy: start, limitedBy: all.endIndex),
                  let b = all.index(a, offsetBy: count, limitedBy: all.endIndex) else { return nil }
            return a ..< b
        }
    }

    /// The headings with their index in `parts`. Only a long article needs a table of contents.
    public var contents: [(index: Int, part: Part)] {
        let all = parts.enumerated().filter { $0.element.kind == .heading || $0.element.kind == .subheading }.map { (index: $0.offset, part: $0.element) }
        return all.count >= 3 && parts.reduce(0, { $0 + $1.text.utf8.count }) > 3000 ? all : []
    }
}

/// A picture of a place, from Wikimedia Commons. Only a map's most popular places have one.
public struct Picture: Hashable, Sendable {
    /// WebP, 800 pixels at most.
    public var data: Data
    public var author: String
    /// Such as "CC BY-SA 4.0".
    public var license: String
    public var licenseURL: URL?
    /// Its page on Wikimedia Commons.
    public var page: URL?
}

/// One map's articles.sqlite.
public final class ArticleIndex: Sendable {
    private let db: Database

    public init(file: URL, isKnown: Bool = false) throws {
        db = try Database(readOnly: file)
        if !isKnown { _ = try db.rows("SELECT wikidata FROM article LIMIT 1") { $0.text(0) } }
    }

    /// The languages that a place's article is in.
    public func languages(of id: String) -> [String] {
        (try? db.rows("SELECT lang FROM article WHERE wikidata=? ORDER BY lang", [.text(id)]) { $0.text(0) }) ?? []
    }

    /// The entry in Wikidata of a place that only names its page, such as "it:Pantheon (Roma)".
    func id(ofPage page: String) -> String? {
        (try? db.rows("SELECT wikidata FROM page WHERE name=?", [.text(page)]) { $0.text(0) })?.first
    }

    /// Nil in maps from before there were pictures, too.
    public func picture(_ id: String) -> Picture? {
        try? db.rows("SELECT data,author,license,license_url,page FROM picture WHERE wikidata=?", [.text(id)]) { r in
            Picture(data: Data(r.bytes(0)), author: r.text(1), license: r.text(2), licenseURL: URL(string: r.text(3)), page: URL(string: r.text(4)))
        }.first
    }

    public func article(_ id: String, in language: String) -> Article? {
        try? db.rows("SELECT title,url,date,lead,body FROM article WHERE wikidata=? AND lang=?", [.text(id), .text(language)]) { r in
            let body = Data(r.bytes(4)).unpacked().flatMap { try? JSONDecoder().decode([Stored].self, from: $0) } ?? []
            return Article(id: id, language: language, title: r.text(0), url: URL(string: r.text(1)), date: r.text(2), lead: r.text(3), parts: body.map(\.part))
        }.first
    }

    /// How the file has a part: h is a heading, s a heading below it, p a paragraph and i an item of a list. l has the links.
    private struct Stored: Decodable {
        var h: String?, s: String?, p: String?, i: String?
        var l: [Link]?

        struct Link: Decodable {
            var link: Article.Link
            init(from decoder: Decoder) throws {
                var values = try decoder.unkeyedContainer()
                link = Article.Link(start: try values.decode(Int.self), count: try values.decode(Int.self), id: try values.decode(String.self))
            }
        }

        var part: Article.Part {
            let links = l?.map(\.link) ?? []
            if let h { return Article.Part(kind: .heading, text: h) }
            if let s { return Article.Part(kind: .subheading, text: s) }
            if let i { return Article.Part(kind: .item, text: i, links: links) }
            return Article.Part(kind: .paragraph, text: p ?? "", links: links)
        }
    }
}

/// The articles in all maps on the device.
public struct ArticleSearch: Sendable {
    private let packs: [Pack]

    public init(_ packs: [Pack]) { self.packs = packs }

    /// A place's entry in Wikidata.
    private func id(of place: Place) -> String? {
        if let id = place.tags["wikidata"]?.split(separator: ";").first { return id.trimmingCharacters(in: .whitespaces) }
        guard let page = place.tags["wikipedia"] else { return nil }
        return packs.lazy.compactMap { $0.articles?.id(ofPage: page) }.first
    }

    /// The languages that a place's article is in, best first: the person's own, then the ones where the place is, then English.
    ///
    /// - Parameter preferred: the person's languages, such as "de-CH".
    public func languages(of place: Place, preferred: [String]) -> [String] {
        guard let id = id(of: place) else { return [] }
        let all = Set(packs.flatMap { $0.articles?.languages(of: id) ?? [] })
        let own = preferred.map { String($0.prefix { $0 != "-" && $0 != "_" }) }
        // The first language counts as the person's own. A person who also reads another one gets that before a translation
        var out: [String] = []
        for l in own + all.sorted().filter({ $0 != "en" }) + ["en"] where all.contains(l) && !out.contains(l) { out.append(l) }
        return out
    }

    public func article(of place: Place, in language: String) -> Article? {
        guard let id = id(of: place) else { return nil }
        return packs.lazy.compactMap { $0.articles?.article(id, in: language) }.first
    }

    public func picture(of place: Place) -> Picture? {
        guard let id = id(of: place) else { return nil }
        return packs.lazy.compactMap { $0.articles?.picture(id) }.first
    }

    /// The place that an entry in Wikidata is about, if a map on the device has it with an article. Without one, the entry may
    /// be about the person that a street is named after.
    public func place(_ id: String) -> Place? {
        packs.lazy.compactMap { $0.articles?.languages(of: id).isEmpty == false ? $0.places.place(article: id) : nil }.first
    }
}
