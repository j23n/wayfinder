"""Tests of pipeline/articles.py: what a map keeps of Wikipedia's articles, and which ones it asks for."""
import base64
import datetime
import gzip
import io
import json
import os
import sqlite3
import sys
import tarfile
import tempfile
import time
import unittest
import urllib.error
import urllib.parse

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import articles
import check

TODAY = datetime.date(2027, 1, 1)
SITE = "https://en.wikipedia.org/wiki/"


def paragraph(text, *links):
    # The mark of a note is a link without a text
    return {"type": "paragraph", "value": text, "links": [{"url": SITE + "This#cite_note-1"}, *({"url": SITE + to, "text": words} for words, to in links)]}


def section(name, *parts):
    return {"type": "section", "name": name, "has_parts": list(parts)}


def article(name, *sections, version=1, id="Q0"):
    return {"name": name, "main_entity": {"identifier": id, "url": "https://www.wikidata.org/entity/" + id}, "url": SITE + name.replace(" ", "_"), "date_modified": "2026-12-01T10:00:00Z", "version": {"identifier": version}, "sections": list(sections)}


BATHS = article(
    "Baths of Agrippa",
    section("Abstract", paragraph("The Baths of Agrippa[1] stood near the Pantheon ( ; Latin: Thermae).", ("Pantheon", "Pantheon,_Rome"), ("Latin", "Latin")) | {"citations": [{"identifier": "cite_note-1", "text": "[1]"}]}),
    section("History", paragraph("Agrippa built them. The Pantheon is north of them.", ("Agrippa", "Marcus_Agrippa"), ("Pantheon", "Pantheon,_Rome#Dome")),
            section("Later", {"type": "list", "has_parts": [{"type": "list_item", "value": "Restored in 80", "links": []}, {"type": "list_item", "value": "Lost by 1000"}]}),
            section("Pictures", {"type": "gallery", "has_parts": [{"type": "image"}]})),
    section("Visitors by year", {"type": "table"}),
    section("References", {"type": "list", "has_parts": [{"type": "list_item", "value": "A book"}]}), id="Q1")
PANTHEON = article("Pantheon, Rome", section("Abstract", paragraph("The Pantheon is a temple." + " It is old." * 20)), id="Q2")
SITELINKS = {"Q1": {"enwiki": "Baths of Agrippa", "itwiki": "Terme di Agrippa"}, "Q2": {"enwiki": "Pantheon, Rome"}, "Q3": {}}


def ask(params):
    """Stands in for Wikidata."""
    return {id: {"sitelinks": {site: {"title": t} for site, t in SITELINKS[id].items() if site in params["sitefilter"].split("|")}} for id in params["ids"].split("|")}


def find(lang, titles):
    """Stands in for Wikipedia."""
    return {t: id for t in titles for id, links in SITELINKS.items() if links.get(lang + "wiki") == t}


class Account:
    """Stands in for Wikimedia."""

    def __init__(self, *found):
        self.found, self.asked = found, []

    def one(self, lang, title):
        self.asked.append((lang, title))
        return next((a for a in self.found if lang == "en" and a["name"] == title), None)

    def snapshot(self, lang):
        self.asked.append(lang)
        packed, data = io.BytesIO(), "\n".join(json.dumps(a, separators=(",", ":")) for a in self.found).encode()
        with tarfile.open(fileobj=packed, mode="w:gz") as t:
            info = tarfile.TarInfo("enwiki_0.ndjson")
            info.size = len(data)
            t.addfile(info, io.BytesIO(data))
        packed.seek(0)
        return packed


class Articles(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.at = lambda name: os.path.join(folder.name, name)
        db = sqlite3.connect(self.at("places.sqlite"))
        db.execute("CREATE TABLE place(tags TEXT)")
        db.executemany("INSERT INTO place VALUES(?)", [(json.dumps(t, separators=(",", ":")),) for t in ({"wikidata": "Q1;Q9"}, {"wikipedia": "en:Pantheon, Rome"}, {"wikidata": "Q3"}, {"cuisine": "pizza"})])
        db.commit()
        db.close()

    pictures, wrong = {}, set()

    def build(self, account, today=TODAY):
        count = articles.build(self.at("places.sqlite"), "Italy", self.at("articles.sqlite"), self.at("store.sqlite"), today, account, ask, pictures=lambda *_: (self.pictures, self.wrong), find=find)
        db = sqlite3.connect(self.at("articles.sqlite"))
        self.addCleanup(db.close)
        return count, db

    def test_text(self):
        parts = articles.text_of(BATHS, "en")
        self.assertEqual(parts, [
            {"p": "The Baths of Agrippa stood near the Pantheon (Latin: Thermae).", "l": [[36, 8, "Pantheon, Rome"], [46, 5, "Latin"]]},
            {"h": "History"},
            {"p": "Agrippa built them. The Pantheon is north of them.", "l": [[0, 7, "Marcus Agrippa"], [24, 8, "Pantheon, Rome"]]},
            {"s": "Later"}, {"i": "Restored in 80"}, {"i": "Lost by 1000"}])
        self.assertEqual(articles.lead_of(BATHS, parts, "en"), parts[0]["p"])

    def test_tidies(self):
        for lang, before, after in (
            ("fr", "Découvert par l' astronome (en) à l' observatoire au XII e siècle, 158 e brigade.", "Découvert par l'astronome à l'observatoire au XIIe siècle, 158e brigade."),
            ("fr", "Il a 10 et 20 m 2, jusqu' à 3.", "Il a 10 et 20 m², jusqu'à 3."),
            ("it", "Dell' Asinelli, un po' di 10 e 20 anni all' ombra.", "Dell'Asinelli, un po' di 10 e 20 anni all'ombra."),
            ("it", "È ricca di opere d'arte.Sul lato c'è la S.p.A. Rossi.", "È ricca di opere d'arte. Sul lato c'è la S.p.A. Rossi."),
            ("en", "Cairanne (French pronunciation: [ kɛʁan ]; Provençal: Cairana) is a town.", "Cairanne (Provençal: Cairana) is a town."),
            ("en", "Bologna ( , , Italian: [boˈloɲɲa] ; Emilian: Bulåggna [buˈlʌɲːa]; Latin: Bononia) is a city.", "Bologna (Emilian: Bulåggna; Latin: Bononia) is a city."),
            ("en", "Gordes (French pronunciation: [ɡɔʁd]) is old. It reads M AGRIPPA [L F COS].", "Gordes is old. It reads M AGRIPPA [L F COS]."),
            ("fr", "Ouvert en 2022.Elle est grande (CIGS).Nel ... etc.. S.p.A.", "Ouvert en 2022. Elle est grande (CIGS). Nel ... etc. S.p.A."),
            ("de", "Biel (Biel [ ], Bieler Dialekt: [ ]; französisch Bienne [ ]) ist eine Stadt.", "Biel (Biel; französisch Bienne) ist eine Stadt."),
            ("de", "Thun (berndeutsch: [ ], [ ]) ist eine Stadt [sic].", "Thun ist eine Stadt [sic]."),
            ("en", "The Bolognesi' towers (pronounced ), 5 e.", "The Bolognesi' towers, 5 e.")):
            self.assertEqual(articles.tidy(before, lang), after)
        page = article("Gordes", section("Abstract", paragraph("Un village."), paragraph("44°29′37″N 11°20′56″E"), paragraph("Portail de Vaucluse"), paragraph("Portail des communes")))
        self.assertEqual(articles.text_of(page, "fr"), [{"p": "Un village."}])

    def test_leaves_out_sources_in_any_language(self):
        item = lambda text, url=None: {"type": "list_item", "value": text, "links": [{"url": url, "text": text}] if url else []}
        listed = lambda name, *items: section(name, {"type": "list", "has_parts": list(items)})
        page = article("Gordes", section("Abstract", paragraph("A village.")),
                       listed("Ligações", item("Official page", "https://example.org/"), item("Tourism", "http://example.org/b")),
                       listed("Książki", item("A. Author, A book, ISBN 978-2-07-028669-0")),
                       listed("Hamlets", item("Les Imberts", SITE + "Les_Imberts"), item("Fontanille")),
                       section("Today", paragraph("It has a page.", ), paragraph("It is old."), {"type": "paragraph", "value": "See this.", "links": [{"url": "https://example.org", "text": "this"}]}))
        # Real text with one link to a page elsewhere
        page["sections"].append(section("Museum", {"type": "paragraph", "value": "The museum celebrates a painter of the village, and opened in 1987.", "links": [{"url": "https://example.org/en", "text": "museum"}]}))
        self.assertEqual([p["h"] for p in articles.text_of(page, "pl") if "h" in p], ["Hamlets", "Today", "Museum"])
        # A list of books, or a text about the town's writers
        books, writers = listed("Literature", item("A. Author, A book, 1950"), item("B. Author, Another, 1951")), section("Literature", paragraph("A poet was born here."))
        self.assertEqual([p["h"] for p in articles.text_of(article("Gordes", section("Abstract", paragraph("A village.")), books, writers), "en") if "h" in p], ["Literature"])
        for heading in ("Literature and maps", "Sources and maps", "Literatur und Karte", "Literatur & Karten", "Karten und Literatur", "Literature / maps"):
            maps = listed(heading, item("A. Author, Alpine Club Guide, ISBN 3-7633-1268-4"), item("Alpine Club map, sheet 3/3"), item("Hiking map, sheet 24"))
            self.assertEqual([p["p"] for p in articles.text_of(article("Olperer", section("Abstract", paragraph("A peak.")), maps), "en") if "h" not in p], ["A peak."], heading)

    def test_starts_after_a_poem(self):
        verse = {"type": "list", "has_parts": [{"type": "list_item", "value": "Surge nel chiaro inverno"}]}
        page = article("San Petronio", section("Abstract", paragraph("Carducci le dedicò la poesia:"), verse, paragraph("È una chiesa.")))
        self.assertEqual(articles.text_of(page, "it"), [{"p": "È una chiesa."}])
        page["sections"] += [section("Facade", paragraph("(Cesare Marchi, Grandi peccatori)"), paragraph("It has no marble.")), section("Quotes", paragraph("(Dante)"))]
        self.assertEqual(articles.text_of(page, "it")[1:], [{"h": "Facade"}, {"p": "It has no marble."}])
        meanings = article("MIM", section("Abstract", paragraph("MIM may refer to:"), verse)) | {"abstract": "MIM may refer to:"}
        self.assertEqual(articles.lead_of(meanings, articles.text_of(meanings, "en"), "en"), "")

    def test_builds_a_map(self):
        account = Account(BATHS, PANTHEON)
        count, db = self.build(account)
        self.assertEqual(count, 2)
        self.assertEqual(sorted(account.asked), [("en", "Baths of Agrippa"), ("en", "Pantheon, Rome"), ("it", "Terme di Agrippa")])
        self.assertEqual(db.execute("SELECT * FROM page").fetchall(), [("en:Pantheon, Rome", "Q2")])
        title, url, date, body = db.execute("SELECT title, url, date, body FROM article WHERE wikidata='Q1' AND lang='en'").fetchone()
        self.assertEqual((title, url, date), ("Baths of Agrippa", SITE + "Baths_of_Agrippa", "2026-12-01"))
        # Links only go to articles that some map has
        self.assertEqual([p["l"] for p in json.loads(gzip.decompress(body)) if "l" in p], [[[36, 8, "Q2"]], [[24, 8, "Q2"]]])

    def test_adds_pictures_and_leaves_out_wrong_entries(self):
        self.pictures = {"Q2": (b"webp", "Ada", "CC0", "", "https://commons.example/a"), "Q3": (b"webp", "Ada", "CC0", "", "")}
        self.wrong = {"Q1"}
        _, db = self.build(Account(BATHS, PANTHEON))
        self.assertEqual({x for x, in db.execute("SELECT wikidata FROM article")}, {"Q2"})
        self.assertEqual(db.execute("SELECT wikidata, data, author FROM picture").fetchall(), [("Q2", b"webp", "Ada")])  # Q3 has no article

    def test_a_map_that_gets_its_pictures_is_not_held_back(self):
        self.build(Account(BATHS, PANTHEON))
        before = check.without_pictures(self.at("articles.sqlite"))
        self.assertEqual(before, os.path.getsize(self.at("articles.sqlite")))
        self.pictures = {"Q2": (b"w" * 1_000_000, "Ada", "CC0", "", "https://commons.example/a")}
        self.build(Account(BATHS, PANTHEON))
        self.assertGreater(os.path.getsize(self.at("articles.sqlite")), 1_000_000)
        self.assertLess(abs(check.without_pictures(self.at("articles.sqlite")) - before), 20_000)

    def test_asks_again_after_a_month(self):
        self.build(Account(BATHS, PANTHEON))
        for days, asked in ((20, 0), (31, 3)):
            account = Account(BATHS, PANTHEON)
            self.build(account, TODAY + datetime.timedelta(days=days))
            self.assertEqual(len(account.asked), asked)

    def test_takes_many_out_of_a_snapshot(self):
        self.addCleanup(setattr, articles, "MANY", articles.MANY)
        articles.MANY = 1
        account = Account(PANTHEON, article("Another"), BATHS, article("Baths of Agrippa", section("Abstract", paragraph("Old.")), version=0, id="Q1"))
        count, db = self.build(account)
        self.assertEqual(account.asked, ["it", "en"])
        self.assertTrue(db.execute("SELECT lead FROM article WHERE wikidata='Q1' AND lang='en'").fetchone()[0].startswith("The Baths"))

    def test_notices_a_new_format(self):
        with self.assertRaises(articles.Failed):
            list(articles.read_all(Account({"name": "Pantheon"}).snapshot("en"), {"Q2"}))

    def test_without_an_account_it_takes_what_is_there(self):
        self.build(Account(BATHS, PANTHEON))

        class Closed(Account):
            def one(self, *_):
                raise articles.Failed(401, "no account")

        self.assertEqual(self.build(Closed(), TODAY + datetime.timedelta(days=60))[0], 2)
        later = Account(BATHS, PANTHEON)
        articles.build(self.at("places.sqlite"), "Italy", self.at("articles.sqlite"), self.at("store.sqlite"), TODAY + datetime.timedelta(days=60), later, ask, fetches=False, pictures=lambda *_: ({}, set()), find=find)
        self.assertEqual(later.asked, [])

    def test_leaves_out_an_entry_that_is_gone(self):
        def answer(request, timeout):
            ids = urllib.parse.parse_qs(urllib.parse.urlsplit(request.full_url).query)["ids"][0].split("|")
            return io.BytesIO(json.dumps({"error": {"code": "no-such-entity", "id": "Q8"}} if "Q8" in ids else {"entities": {x: {} for x in ids}}).encode())

        self.assertEqual(articles.wikidata({"ids": "Q7|Q8|Q9"}, answer), {"Q7": {}, "Q9": {}})
        self.assertEqual(articles.wikidata({"ids": "Q8"}, answer), {})

    def test_looks_up_pages(self):
        def answer(request, timeout):
            self.assertTrue(request.full_url.startswith("https://it.wikipedia.org/"))
            return io.BytesIO(json.dumps({"query": {
                "normalized": [{"from": "pantheon", "to": "Pantheon"}],
                "redirects": [{"from": "Pantheon", "to": "Pantheon (Roma)"}, {"from": "Cupola", "to": "Pantheon (Roma)", "tofragment": "Cupola"}],
                "pages": [{"title": "Pantheon (Roma)", "pageprops": {"wikibase_item": "Q99309"}}, {"title": "Roma (disambigua)", "pageprops": {"wikibase_item": "Q1", "disambiguation": ""}}, {"title": "Nowhere", "missing": True}]}}).encode())

        self.assertEqual(articles.wikipedia("it", ["pantheon", "Cupola", "Roma (disambigua)", "Nowhere"], answer), {"pantheon": "Q99309"})

    def test_keeps_the_pages_that_it_found_before_it_was_refused(self):
        asked = []

        def once(lang, titles):
            asked.append((lang, len(titles)))
            if len(asked) > 1:
                raise articles.Failed(429, "too many requests")
            return {t: "Q1" for t in titles}

        names = {f"it:Town {i:02}" for i in range(70)} | {"it:Town#History", "Italian:Town", "https://it.wikipedia.org/wiki/Town"}
        with articles.Store(self.at("store.sqlite")) as store:
            self.assertEqual(len(store.pages(names, TODAY, once)), 50)
            asked.clear()
            self.assertEqual(len(store.pages(names, TODAY, once)), 70)
        self.assertEqual(asked, [("it", 20)])

    def test_asks_for_a_page_without_an_entry_once_a_month(self):
        asked = []
        with articles.Store(self.at("store.sqlite")) as store:
            for days in (0, 20, 31):
                store.pages({"it:Nowhere"}, TODAY + datetime.timedelta(days=days), lambda *_: asked.append(days) or {})
        self.assertEqual(asked, [0, 31])

    def test_waits_as_long_as_the_server_says(self):
        answers = [urllib.error.HTTPError("", 429, "", {"Retry-After": "0"}, None), io.BytesIO(b'{"entities": {"Q7": {}}}')]

        def answer(*_, **__):
            if isinstance(x := answers.pop(0), Exception):
                raise x
            return x

        start = time.time()
        self.assertEqual(articles.wikidata({"ids": "Q7"}, answer), {"Q7": {}})
        self.assertLess(time.time() - start, 1.9)  # Not the two seconds of its own

    def test_reads_the_keychain(self):
        self.addCleanup(setattr, articles.subprocess, "run", articles.subprocess.run)
        for name, password, found in (('"Jane"', '"a"b\\c"', ("jane", 'a"b\\c')), ('0x4A616E650A  "Jane\\012"', '0x70C3A40A  "p\\303\\244\\012"', ("jane", "pä"))):
            articles.subprocess.run = lambda *a, **b: type("Done", (), {"stdout": f'attributes:\n    "acct"<blob>={name}\n    "svce"<blob>="x"\n', "stderr": f"password: {password}\n"})
            self.assertEqual(articles.Account.secret(), found)

    def test_takes_an_access_token_for_a_day(self):
        for left, fine in ((3600, True), (-5, False)):
            token = "eyJhbGci." + base64.urlsafe_b64encode(json.dumps({"exp": time.time() + left}).encode()).decode().rstrip("=") + ".c2ln"
            account = articles.Account()
            account.secret = lambda: ("jane", token)
            if fine:
                self.assertEqual(account.bearer(), token)
            else:
                self.assertRaises(articles.Failed, account.bearer)

    def test_says_why_it_cant_sign_in(self):
        def closed(request, timeout):
            raise urllib.error.HTTPError(request.full_url, 400, "", {}, io.BytesIO(b'{"message": "no such user, hush"}'))

        account = articles.Account(closed)
        account.secret = lambda: ("jane@example.org", "hush")
        with self.assertRaises(articles.Failed) as e:
            account.bearer()
        self.assertIn("400 no such user, …. The name in the Keychain is an email address", str(e.exception))

    def test_reads_an_entry_that_was_joined_with_another(self):
        self.assertEqual(articles.titles_of({"Q5"}, ["it"], lambda _: {"Q6": {"redirects": {"from": "Q5", "to": "Q6"}, "sitelinks": {"itwiki": {"title": "Pantheon"}}}}), {"it": {"Q5": "Pantheon"}})


if __name__ == "__main__":
    unittest.main()
