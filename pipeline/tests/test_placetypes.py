import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import placetypes

KINDS = [{"id": "bakery", "label": "Bakery", "words": ["panificio"], "match": ["shop=bakery"]}, 
         {"id": "station", "label": "Station", "words": [], "match": ["railway=station"]},
         {"id": "bench", "label": "Place to sit", "words": ["chair"], "match": ["amenity=bench", "leisure=picnic_table", "amenity=lounger"]}]


class PlaceTypes(unittest.TestCase):
    def test_what_the_app_gets(self):
        """Only points that have a kind, and that a person can add by looking at them."""
        def preset(tags, **more):
            return {"tags": tags, "geometry": ["point"], **more}
        presets = {
            "shop/bakery": preset({"shop": "bakery"}, fields=["name", "opening_hours"]),
            "amenity/bench": preset({"amenity": "bench"}, fields=["material"]),
            "railway/station": preset({"railway": "station"}, fields=["name"]),
            "building/house": preset({"building": "house"}, fields=["name"]),
            "shop": preset({"shop": "*"}, fields=["name"]),
        }
        texts = {"shop/bakery": {"name": "Bakery", "terms": ["bread", "rolls"]}, "amenity/bench": {"name": "Bench"}, "railway/station": {"name": "Station"}, "building/house": {"name": "House"}, "shop": {"name": "Shop"}}
        found = {t["id"]: t for t in placetypes.types(presets, texts, KINDS)}
        self.assertEqual(set(found), {"shop/bakery", "amenity/bench"})
        self.assertEqual((found["shop/bakery"]["kind"], found["shop/bakery"]["tags"]), ("bakery", {"shop": "bakery"}))
        self.assertEqual((found["shop/bakery"]["words"], found["amenity/bench"]["words"]), (["bread", "rolls", "panificio"], []))
        self.assertIn("name", found["shop/bakery"]["asks"])
        self.assertNotIn("name", found["amenity/bench"]["asks"])

    def test_labels(self):
        self.assertEqual(placetypes.sentence("E-Waste Container"), "E-waste container")
        self.assertEqual(placetypes.sentence("ATM"), "ATM")

    def test_the_file_is_up_to_date_with_the_kinds(self):
        def load(name):
            with open(os.path.join(placetypes.RESOURCES, name), encoding="utf-8") as f:
                return json.load(f)
        self.assertLessEqual({t["kind"] for t in load("types.json")}, {k["id"] for k in load("kinds.json")})


if __name__ == "__main__":
    unittest.main()
