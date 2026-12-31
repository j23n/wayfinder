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

    @Test(arguments: [("christian", "Church"), ("muslim", "Mosque"), ("shinto", "Shrine"), ("hindu", "Temple"), ("unitarian", "Place of worship")])
    func namesAPlaceOfWorship(_ religion: String, _ label: String) {
        let place = Place(id: "n1", name: "", kind: "church", coordinate: Coordinate(lat: 0, lon: 0), tags: ["religion": religion])
        #expect(place.kindLabel == (religion == "christian" ? place.kind.label : label))
    }
}
