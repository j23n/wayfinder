"""Tests of pipeline/pictures.py: which places get a picture, and which pictures a map may have."""
import contextlib
import datetime
import io
import json
import os
import sqlite3
import sys
import tempfile
import unittest
import urllib.parse
from importlib.util import find_spec

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import articles
import check
import pictures

TODAY = datetime.date(2027, 1, 1)
HERE = {"P625": [{}]}


def claims(file=None, **more):
    return {**({"P18": [{"rank": "normal", "mainsnak": {"datavalue": {"value": file}}}]} if file else {}), **more}


class Commons:
    """Stands in for Wikidata and Wikimedia Commons."""

    def __init__(self, entries, licenses):
        self.entries, self.licenses, self.asked, self.loaded, self.changed = entries, licenses, [], [], "2020-05-01"

    def ask(self, params):
        ids = params["ids"].split("|")
        self.asked += ids
        return {id: {"claims": self.entries[id]} for id in ids if id in self.entries}

    def load(self, url):
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(url).query)
        if "titles" not in query:
            self.loaded.append(url)
            return picture()
        pages = [{"title": t, "imageinfo": [{"thumburl": "https://upload.example/" + t[5:], "descriptionurl": "https://commons.example/" + t, "timestamp": self.changed + "T10:00:00Z",
                  "extmetadata": {"Artist": {"value": '<a href="//x">Ada &amp; Bo</a>'}, "LicenseShortName": {"value": self.licenses[t[5:]]}, "LicenseUrl": {"value": "//cc.example/by"}}}]}
                 for t in query["titles"][0].split("|")]
        return json.dumps({"query": {"pages": pages}}).encode()


def picture(size=(1200, 600)):
    from PIL import Image
    out = io.BytesIO()
    Image.new("RGB", size, "red").save(out, "PNG")
    return out.getvalue()


class PicturesTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.at = lambda name: os.path.join(folder.name, name)

    def places(self, **kinds):
        db = sqlite3.connect(self.at("places.sqlite"))
        with contextlib.closing(db):
            db.executescript("CREATE TABLE place(id INTEGER PRIMARY KEY, kind TEXT); CREATE TABLE article(wikidata TEXT, place INTEGER)")
            for i, (id, kind) in enumerate(kinds.items()):
                db.execute("INSERT INTO place VALUES(?,?)", (i, kind))
                db.execute("INSERT INTO article VALUES(?,?)", (id, i))
            db.commit()
        return self.at("places.sqlite")

    def test_an_entry_has_to_be_about_its_place(self):
        about = lambda kind, *claims: pictures.is_about(kind, set(claims))
        self.assertTrue(about("ruins", "P625"))
        self.assertTrue(about("street", "P17"))  # A ring road without coordinates
        self.assertFalse(about("street", "P27", "P569"))  # The writer it's named after
        self.assertFalse(about("landmark", "P2067", *(f"P{i}" for i in range(1000, 1030))))  # The sun
        self.assertTrue(about("theatre", "P31", "P856"))  # A small theater whose entry says little
        self.assertFalse(about("building", "P31", "P279"))  # Water towers in general
        self.assertTrue(about("embassy", "P17", "P159"))
        self.assertTrue(about("landmark", "P17", "P131", "P159"))  # A laboratory
        self.assertFalse(about("river", "P31", "P31=Q4167410"))  # "Barrule may refer to"
        self.assertFalse(about("memorial", "P17", "P131", "P576"))  # A gang
        self.assertFalse(about("street", "P625", "P17", "P1082"))  # The town it's named after
        self.assertTrue(about("place:town", "P625", "P1082"))
        self.assertFalse(about("clothes", "P17", "P159"))  # The company
        self.assertTrue(about("museum", "P17", "P1454"))

    def test_towns_dont_push_out_sights(self):
        kinds = {f"Q{i}": "ruins" if i < 1000 else "place:village" if i < 2000 else "hospital" for i in range(1, 3000)}
        best = pictures.popular(kinds, {id: int(id[1:]) for id in kinds})
        self.assertEqual(sum(kinds[id] == "ruins" for id in best), 100)
        self.assertEqual(sum(kinds[id] == "place:village" for id in best), 100)
        self.assertEqual(len(best), 200)
        self.assertEqual(best[0], "Q1999")
        # A small map gets more than a tenth
        few = {id: kinds[id] for id in list(kinds)[:80]}
        self.assertEqual(len(pictures.popular(few, {id: 5 for id in few})), 50)
        few = {id: kinds[id] for id in list(kinds)[980:1080]}  # 19 sights and 81 villages
        self.assertEqual(len(pictures.popular(few, {id: 5 for id in few})), 19 + 20)

    def test_reads_plain_authors(self):
        self.assertEqual(pictures.plain('<bdi>Unknown author</bdi><span style="display: none;">Unknown author</span>'), "Unknown author")

    def test_finds_the_author_in_a_long_text(self):
        name = lambda artist: pictures.author_of({"Artist": artist})
        long = "<a href=\"//x/wiki/File:A.jpg\">This Photo</a> was taken by <a href=\"//x/wiki/User:Ada\" title=\"User:Ada\">Ada Lovelace</a>. Feel free to use my photos, but please mention me as the author and send me a message."
        self.assertEqual(name(long), "Ada Lovelace")
        self.assertEqual(name("No machine-readable author provided. Ada~commonswiki assumed (based on copyright claims)."), "Ada")
        self.assertEqual(name("<a>Ada</a> and <a>Bo</a>"), "Ada and Bo")
        self.assertEqual(name("<bdi>Unknown author</bdi>"), "")
        self.assertEqual(name("Ada Lovelace <a>Ada</a> ( <a>talk</a> ) 11:07, 3 May 2008 (UTC)"), "Ada Lovelace Ada")
        self.assertEqual(name("A 3D model by <a href='//x/wiki/User:Bo'>Bo</a>"), "A 3D model by Bo")
        self.assertEqual(len(name("Long " * 50)), 120)

    def test_leaves_out_what_needs_a_name_and_has_none(self):
        def answer(license):
            page = {"title": "File:A.jpg", "imageinfo": [{"thumburl": "x", "descriptionurl": "y", "extmetadata": {"LicenseShortName": {"value": license}}}]}
            return json.dumps({"query": {"pages": [page]}}).encode()

        self.assertEqual(pictures.details({"A.jpg"}, lambda _: answer("CC BY-SA 3.0")), {})
        self.assertEqual(pictures.details({"A.jpg"}, lambda _: answer("Public domain"))["A.jpg"]["author"], "unknown author")

    def test_takes_the_next_smaller_version_of_a_narrow_file(self):
        widths, asked = {"Wide.jpg": 4000, "Narrow.jpg": 700, "Tiny.jpg": 300}, []

        def answer(url):
            query = urllib.parse.parse_qs(urllib.parse.urlsplit(url).query)
            width, names = int(query["iiurlwidth"][0]), [t[5:] for t in query["titles"][0].split("|")]
            asked.append((width, names))
            at = lambda n: f"https://upload.example/thumb/{n}/{width}px-{n}" if widths[n] > width else f"https://upload.example/{n}"
            return json.dumps({"query": {"pages": [{"title": "File:" + n, "imageinfo": [{"thumburl": at(n), "descriptionurl": "y", "extmetadata": {"LicenseShortName": {"value": "CC0"}}}]} for n in names]}}).encode()

        found = {n: x["url"].split("example/")[1] for n, x in pictures.details(widths, answer).items()}
        self.assertEqual(found, {"Wide.jpg": "thumb/Wide.jpg/960px-Wide.jpg", "Narrow.jpg": "thumb/Narrow.jpg/500px-Narrow.jpg", "Tiny.jpg": "Tiny.jpg"})
        self.assertEqual(asked, [(960, ["Narrow.jpg", "Tiny.jpg", "Wide.jpg"]), (500, ["Narrow.jpg", "Tiny.jpg"])])

    def test_takes_free_licenses_only(self):
        for name in ("CC BY-SA 4.0", "CC BY 2.0", "CC-BY-SA-3.0", "CC0", "Public domain", "CC BY-SA 3.0 de"):
            self.assertTrue(pictures.FREE.match(name), name)
        for name in ("CC BY-NC-SA 4.0", "CC BY-ND 2.0", "Fair use", "GFDL", ""):
            self.assertFalse(pictures.FREE.match(name), name)

    @unittest.skipUnless(find_spec("PIL"), "needs pillow")
    def test_gets_the_pictures_of_a_map(self):
        places = self.places(Q1="ruins", Q2="street", Q3="museum", Q4="church", Q5="park")
        commons = Commons({"Q1": claims("Old walls.jpg", **HERE), "Q2": claims("Writer.jpg", P569=[{}]), "Q3": claims("Hall.jpg", **HERE), "Q4": claims(**HERE)},
                          {"Old walls.jpg": "CC BY-SA 4.0", "Hall.jpg": "CC BY-NC 4.0"})
        get = lambda today=TODAY, ask=commons.ask: pictures.get(places, self.at("store.sqlite"), today, ask, commons.load, {"Q1": 9, "Q2": 99, "Q3": 8, "Q4": 7, "Q5": 6})
        # Nobody is asked when only what's there is wanted
        self.assertEqual(pictures.get(places, self.at("store.sqlite"), TODAY, commons.ask, commons.load, {"Q1": 9}, fetches=False), ({}, set()))
        self.assertEqual((commons.asked, commons.loaded), ([], []))
        found, wrong = get()
        self.assertEqual((set(found), wrong), ({"Q1"}, {"Q2"}))
        data, *credit = found["Q1"]
        self.assertEqual(credit, ["Ada & Bo", "CC BY-SA 4.0", "https://cc.example/by", "https://commons.example/File:Old walls.jpg"])
        from PIL import Image
        with Image.open(io.BytesIO(data)) as p:
            self.assertEqual((p.format, p.size), ("WEBP", (800, 400)))
        # They stay for half a year. Only an entry that wasn't there is asked for again
        commons.asked.clear(), commons.loaded.clear()
        self.assertEqual(get(TODAY + datetime.timedelta(days=100)), (found, wrong))
        self.assertEqual((commons.asked, commons.loaded), (["Q5"], []))

        # After that, the picture itself only comes again when it changed
        for days, changed, loaded in ((200, "2020-05-01", 0), (400, "2027-08-01", 1)):
            commons.changed = changed
            commons.loaded.clear()
            self.assertEqual(get(TODAY + datetime.timedelta(days=days)), (found, wrong))
            self.assertEqual(len(commons.loaded), loaded)

        def closed(_):
            raise articles.Failed(0, "no connection")

        self.assertEqual(get(TODAY + datetime.timedelta(days=700), closed), (found, wrong))

    @unittest.skipUnless(find_spec("PIL"), "needs pillow")
    def test_asks_first_about_the_places_that_get_a_picture(self):
        towns = {f"Q{n}": "village" for n in range(1, 31)}
        places = self.places(**{id: "place:" + kind for id, kind in towns.items()})
        # Q1 isn't a village, so that the 21st gets a picture too
        commons = Commons({id: claims(f"{id}.jpg", **(HERE if id != "Q1" else {"P569": [{}]})) for id in towns}, {f"{id}.jpg": "CC0" for id in towns})
        views, has = {id: 100 - int(id[1:]) for id in towns}, set(towns) - {"Q3", "Q30"}
        get = lambda rest: pictures.get(places, self.at("store.sqlite"), TODAY, commons.ask, commons.load, views, has=has, rest=rest)
        found, wrong = get(False)
        # And nobody is asked about one without an article
        self.assertEqual((set(found), wrong, set(commons.asked)), ({f"Q{n}" for n in range(2, 22) if n != 3}, {"Q1"}, {f"Q{n}" for n in range(1, 22) if n != 3}))
        commons.asked.clear(), commons.loaded.clear()
        self.assertEqual(get(True), (found, wrong))
        self.assertEqual((set(commons.asked), commons.loaded), ({f"Q{n}" for n in range(22, 30)}, []))

    def test_misses_no_article_about_who_a_street_is_named_after(self):
        self.places(**{f"Q{n}": "street" if n < 8 else "church" for n in range(20)})
        os.mkdir(self.at("old"))
        for folder, ids in (("old", range(20)), ("", range(8, 20))):
            with contextlib.closing(sqlite3.connect(os.path.join(self.at(folder), "articles.sqlite"))) as db:
                db.execute("CREATE TABLE article(wikidata, lang)")
                db.executemany("INSERT INTO article VALUES(?,'it')", [(f"Q{n}",) for n in ids])
                db.commit()
        self.addCleanup(setattr, pictures, "STORE", pictures.STORE)
        found = []
        for people in (8, 2):
            store = pictures.STORE = self.at(f"{people}.sqlite")
            with pictures.store(store) as db:
                db.executemany("INSERT INTO entry VALUES(?,'2027-01-01',?,'')", [(f"Q{n}", "P31=Q5" if n < people else "P625") for n in range(20)])
                db.commit()
            found.append(check.compare_articles(self.at("articles.sqlite"), self.at("old/articles.sqlite")))
        self.assertEqual(found, [[], ["12 articles in it, and 18 before"]])

    def test_reads_the_ranks(self):
        import gzip
        with gzip.open(self.at("qrank.csv.gz"), "wt") as f:
            f.write("Entity,QRank\nQ12,300\nQ1,20\n")
        self.assertEqual(pictures.read_ranks({"Q1", "Q2"}, self.at("qrank.csv.gz")), {"Q1": 20})


if __name__ == "__main__":
    unittest.main()
