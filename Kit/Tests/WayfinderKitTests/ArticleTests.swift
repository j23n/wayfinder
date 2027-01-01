import Foundation
import Testing
@testable import WayfinderKit

@Suite struct ArticleTests {
    private func shown(_ part: Article.Part) -> [String] { part.links.compactMap { $0.range(in: part.text).map { String(part.text[$0]) } } }

    @Test func countsLinksAsPythonDoes() {
        // Python counts scalars. Swift's characters would be one less for the flag and for the é in two pieces
        let part = Article.Part(kind: .paragraph, text: "🇮🇹 Cafe\u{301} near the Pantheon.", links: [.init(start: 18, count: 8, id: "Q99309")])
        #expect(shown(part) == ["Pantheon"])
        #expect(Article.Link(start: 20, count: 80, id: "Q1").range(in: part.text) == nil)
        #expect(Article.Link(start: -1, count: 2, id: "Q1").range(in: part.text) == nil)
    }

    @Test func aTranslationKeepsTheLinksWhoseNamesStay() {
        let text = "Le terme sono vicine al Pantheon e al Tevere, dietro il Pantheon."
        let part = Article.Part(kind: .paragraph, text: text, links: [.init(start: 24, count: 8, id: "Q1"), .init(start: 38, count: 6, id: "Q2"), .init(start: 56, count: 8, id: "Q3")])
        #expect(shown(part) == ["Pantheon", "Tevere", "Pantheon"])
        let new = part.translated("The baths are near the Pantheon and the Tiber, behind the Pantheon.")
        #expect(shown(new) == ["Pantheon", "Pantheon"])
        #expect(new.links.map(\.id) == ["Q1", "Q3"])
    }

    @Test func onlyALongArticleHasContents() {
        let short = ["History", "Buildings", "Today"].flatMap { [Article.Part(kind: .heading, text: $0), Article.Part(kind: .paragraph, text: "Old.")] }
        var article = Article(id: "Q1", language: "en", title: "Gordes", url: nil, date: "2026-12-01", lead: "A village.", parts: short)
        #expect(article.contents.isEmpty)
        article.parts[1].text = String(repeating: "It is old. ", count: 400)
        #expect(article.contents.map(\.index) == [0, 2, 4])
    }

    @Test func readsTheArticlesOfAMap() throws {
        let maps = ArticleSearch([try Packs.gordes.get(), try Packs.bologna.get()])
        let tower = try #require(maps.place("Q16511590"))
        #expect(tower.name == "Asinelli" && maps.languages(of: tower, preferred: ["en-US"]) == ["it"])
        // The person's language, then the country's, then English
        let church = try #require(maps.place("Q810103"))
        #expect(maps.languages(of: church, preferred: ["en-US"]) == ["en", "it"])
        #expect(maps.languages(of: church, preferred: ["de-CH", "it-CH"]) == ["it", "en"])
        #expect(maps.languages(of: church, preferred: ["de-CH"]) == ["it", "en"])
        let article = try #require(maps.article(of: tower, in: "it"))
        #expect(article.title == "Torre degli Asinelli" && article.url?.host() == "it.wikipedia.org" && article.date > "2020")
        #expect(article.lead.contains("Bologna") && article.parts.first?.text.hasPrefix(article.lead.prefix(40)) == true)
        #expect(!article.contents.isEmpty)
        // Its neighbor is a link, and a place on the map
        let link = try #require(article.parts.flatMap { p in p.links.map { (p, $0) } }.first { $0.1.id == "Q5875446" })
        #expect(shown(link.0).contains { $0.contains("Garisenda") })
        #expect(maps.place(link.1.id)?.name == "Garisenda")
        // In another map
        let palace = try #require(maps.place("Q143463"))
        #expect(maps.languages(of: palace, preferred: ["en"]) == ["en", "fr"])
        #expect(maps.languages(of: Place.point(tower.coordinate), preferred: ["en"]).isEmpty)
    }

    @Test func hasPicturesOfTheBestKnownPlaces() throws {
        let maps = ArticleSearch([try Packs.gordes.get(), try Packs.bologna.get()])
        for id in ["Q810103", "Q143463"] {
            let place = try #require(maps.place(id))
            let picture = try #require(maps.picture(of: place))
            #expect(picture.data.prefix(4) == Data("RIFF".utf8) && picture.data.dropFirst(8).prefix(4) == Data("WEBP".utf8))
            #expect(!picture.author.isEmpty && !picture.license.isEmpty && picture.page?.host() == "commons.wikimedia.org")
        }
        // Le Soleil is a landmark that names the sun's entry, and Rue Molière the writer's
        #expect(maps.place("Q525") == nil && maps.place("Q687") == nil)
        #expect(maps.picture(of: Place.point(Coordinate(lat: 44, lon: 5))) == nil)
    }

    @Test(arguments: [("christian", "Church"), ("muslim", "Mosque"), ("shinto", "Shrine"), ("hindu", "Temple"), ("unitarian", "Place of worship")])
    func namesAPlaceOfWorship(_ religion: String, _ label: String) {
        let place = Place(id: "n1", name: "", kind: "church", coordinate: Coordinate(lat: 0, lon: 0), tags: ["religion": religion])
        #expect(place.kindLabel == (religion == "christian" ? place.kind.label : label))
    }
}
