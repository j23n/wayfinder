#!/usr/bin/env python3
"""Writes types.json, what someone can choose from when they add a place to OpenStreetMap.

    pipeline/placetypes.py                 downloads the version of the presets below first
    pipeline/placetypes.py --presets <dir> uses an unpacked package

The names, the words to search for and the tags are the presets of OpenStreetMap's own editor, iD
(https://github.com/openstreetmap/id-tagging-schema, ISC License). Only those that kinds.json sorts into a kind count,
because Wayfinder's maps have no others.
"""
import argparse
import io
import json
import os
import re
import tarfile
import urllib.request

VERSION = "7.4.0"
PACKAGE = f"https://registry.npmjs.org/@openstreetmap/id-tagging-schema/-/id-tagging-schema-{VERSION}.tgz"
RESOURCES = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Kit/Sources/WayfinderKit/Resources")

# What the app asks about a place. NewPlace.swift has the same keys.
ASKS = ["name", "opening_hours", "phone", "website", "outdoor_seating", "internet_access", "wheelchair"]
# These need more than a point and a few facts to be right, or are so large that they are on the map already.
LEFT_OUT = {"station", "bus_stop", "ferry_stop", "airport", "national_park", "water", "island", "cemetery"}
# Where the editor's name is about how something is drawn, or isn't what people call it.
LABELS = {
    "amenity/cafe": "Café", "amenity/cafe/bubble_tea": "Bubble tea café", "amenity/toilets": "Toilets", "amenity/hospital": "Hospital",
    "amenity/pharmacy": "Pharmacy", "amenity/post_box": "Mailbox", "education/college": "College", "education/kindergarten": "Kindergarten",
    "education/school": "School", "education/university": "University",
    "amenity/place_of_worship/christian/jehovahs_witness": "Kingdom Hall of Jehovah's Witnesses",
}
# Words inside a name that keep their capital.
NAMES = {"Friends", "Jehovah's", "Luz", "Mundo", "Witnesses"}


def presets(folder=None):
    """The presets, and their names and words in US English."""
    wanted = ["dist/presets.json", "dist/translations/en.json"]
    if folder:
        files = [json.load(open(os.path.join(folder, f), encoding="utf-8")) for f in wanted]
    else:
        with tarfile.open(fileobj=io.BytesIO(urllib.request.urlopen(PACKAGE).read())) as tar:
            files = [json.load(tar.extractfile("package/" + f)) for f in wanted]
    return files[0], files[1]["en"]["presets"]["presets"]


def sentence(name):
    """'Ice Cream Shop' as the app writes it: 'Ice cream shop'."""
    return name[0] + re.sub(r"[^ -]+", lambda w: w[0] if w[0] in NAMES or re.search("[A-Z]{2}", w[0]) else w[0].lower(), name)[1:]


def types(presets, texts, kinds):
    rules = {rule: k for k in reversed(kinds) for rule in k["match"]}
    out = []
    for id, p in presets.items():
        text = texts.get(id, {})
        # Some are only for old data or for one country
        if "point" not in p["geometry"] or p.get("searchable") is False or "locationSet" in p or "name" not in text:
            continue
        tags = {**p["tags"], **p.get("addTags", {})}
        found = [rules[r] for r in (f"{k}={v}" for k, v in tags.items()) if r in rules]
        if "*" in tags.values() or not found or any(k["id"] in LEFT_OUT for k in found):
            continue
        kind = min(found, key=kinds.index)
        fields, more = p.get("fields", []), p.get("moreFields", [])
        asks = [a for a in ASKS if a in fields or a != "name" and a in more]
        words = [*text.get("aliases", []), *text.get("terms", [])]
        label = LABELS.get(id) or sentence(text["name"])
        # Besides the editor's English words, the kind's, which are in other languages too. Not for one of many in a kind:
        # a florist is a "shop", and that one's words are also about toys
        is_plain = list(p["tags"].items()) == [tuple(kind["match"][0].split("="))] and len(kind["match"]) <= 2
        if is_plain or label.lower() == kind["label"].lower():
            words += kind["words"]
        words = list(dict.fromkeys(w.lower() for w in [text["name"], *words]))
        out.append({"id": id, "label": label, "kind": kind["id"], "tags": tags, "asks": asks, "words": [w for w in words if w != label.lower()]})
    return sorted(out, key=lambda t: t["id"])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--presets", help="an unpacked package, instead of a download")
    found = types(*presets(parser.parse_args().presets), json.load(open(os.path.join(RESOURCES, "kinds.json"), encoding="utf-8")))
    with open(os.path.join(RESOURCES, "types.json"), "w", encoding="utf-8") as f:
        f.write("[\n" + ",\n".join("  " + json.dumps(t, ensure_ascii=False) for t in found) + "\n]\n")
    print(f"types.json: {len(found)} types of {len({t['kind'] for t in found})} kinds")


if __name__ == "__main__":
    main()
