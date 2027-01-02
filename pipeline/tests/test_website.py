"""What website.py writes about the published maps, with small made-up ones. `make test-pipeline` runs them."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import website

PAGE = f"<p>Before</p>{website.START}old{website.END}<p>After</p>"


def encode(line):
    """A ring of [lon, lat] as the published list has it."""
    text, last = "", (0, 0)
    for lon, lat in line:
        here = round(lat * 1e6), round(lon * 1e6)
        for a, b in zip(here, last):
            value = (a - b) << 1 if a >= b else ~((a - b) << 1)
            while value >= 32:
                text += chr((32 | value & 31) + 63)
                value >>= 5
            text += chr(value + 63)
        last = here
    return text


def square(w, s, size=1):
    return [(w, s), (w + size, s), (w + size, s + size), (w, s + size)]


def published(id, country, w, s, format=4, border=True):
    info = {"id": id, "name": id.title(), "country": country, "format": format, "bbox": [w, s, w + 1, s + 1], "start": {"lon": w + 0.5, "lat": s + 0.5}}
    return {"info": {**info, **({"border": [[encode(square(w, s))]]} if border else {})}, "files": [{"download": 100_000_000}]}


def region(country, w, s):
    return {"properties": {"country": country, "start": {"lon": w + 0.5, "lat": s + 0.5}}, "geometry": {"coordinates": [[square(w, s)]]}}


class Website(unittest.TestCase):
    def test_polylines(self):
        self.assertEqual(website.decode(encode([(-3.25, 48.5), (7.000001, -2)])), [(-3.25, 48.5), (7.000001, -2)])

    def test_old_maps_are_left_out(self):
        maps = website.read({"maps": [published("rome", "Italy", 12, 41, 3, False), published("lazio", "Italy", 12, 41), published("lazio", "Italy", 12, 41, 3), published("gordes", "France", 5, 43, 3, False)]})
        self.assertEqual([(m["id"], m["format"]) for m in maps], [("lazio", 4), ("gordes", 3)])

    def test_the_list(self):
        maps = website.read({"maps": [published("north", "Italy", 11, 45), published("south", "Italy", 12, 41), published("lyon", "France", 5, 45), published("nice", "France", 7, 43)]})
        regions = [region("Italy", 11, 45), region("Italy", 12, 41), region("France", 5, 45), region("France", 2, 48), region("Austria", 13, 47)]
        page = website.write(PAGE, maps, ["Austria", "Italy"], regions)
        self.assertTrue(page.startswith("<p>Before</p>") and page.endswith("<p>After</p>"))
        self.assertNotIn("old", page)
        self.assertIn("<h3>Italy</h3><p>The whole country, in 2 maps.", page)
        self.assertIn("<h3>France</h3><p>Parts of the country, in 2 maps.", page)
        self.assertIn("<h3>Austria</h3><p>Main roads and trains", page)
        self.assertEqual(website.write(page, maps, ["Austria", "Italy"], regions), page)

    def test_what_is_outside_of_the_picture(self):
        self.assertEqual(website.path([square(100, 10)]), "")
        self.assertTrue(website.path([square(10, 45)]).startswith("M"))


if __name__ == "__main__":
    unittest.main()
