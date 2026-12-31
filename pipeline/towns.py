#!/usr/bin/env python3
"""Writes towns.sqlite, the index of the world's towns that comes with the app, from Overture Maps' divisions.

    pipeline/towns.py                          downloads the newest divisions first, about 600 MB
    pipeline/towns.py --divisions file.parquet uses ones you have

Overture (https://docs.overturemaps.org/guides/divisions/) puts OpenStreetMap's places together with their region, country,
population and names in other languages. Villages stay out, because the index is ten times as large with them.
"""
import argparse
import os
import re
import sqlite3
import urllib.request

import duckdb

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUCKET = "https://overturemaps-us-west-2.s3.amazonaws.com/"
# The languages that a town can be searched in, besides its own.
LANGUAGES = ["en", "de", "fr", "es", "it", "pt", "nl", "pl", "ja", "zh", "ar", "ru"]
LATIN = re.compile(r"[A-Za-z\u00c0-\u024f\u1e00-\u1eff]")


def fetch(folder):
    """The newest release. Overture only keeps the last two."""
    listing = lambda prefix: urllib.request.urlopen(f"{BUCKET}?list-type=2&delimiter=/&prefix={prefix}").read().decode()
    release = max(re.findall(r"<Prefix>(release/\d[^<]*/)</Prefix>", listing("release/")))
    keys = re.findall(r"<Key>([^<]*\.parquet)</Key>", listing(f"{release}theme=divisions/type=division/"))
    os.makedirs(folder, exist_ok=True)
    paths = []
    for i, key in enumerate(keys):
        path = os.path.join(folder, f"{release.split('/')[1]}-{i}.parquet")
        if not os.path.exists(path):
            print("downloading", key, flush=True)
            urllib.request.urlretrieve(BUCKET + key, path + ".part")
            os.rename(path + ".part", path)
        paths.append(path)
    return paths


def osm(records):
    """OpenStreetMap's object, the town's node before its outline, because the maps have the node too."""
    ids = [r.split("@")[0] for r in records]
    return next((i for i in ids if i[0] == "n"), ids[0] if ids else "")


def build(divisions, out):
    db = duckdb.connect()
    db.execute(f"CREATE VIEW division AS SELECT * FROM read_parquet({divisions!r})")
    regions = {code: name for code, name in db.execute(
        "SELECT region, coalesce(names.common['en'], names.primary) FROM division WHERE subtype='region' AND region IS NOT NULL").fetchall()}
    rows = db.execute("""
        SELECT names.primary, names.common, country, region, class, coalesce(population, 0), (bbox.xmin + bbox.xmax) / 2, (bbox.ymin + bbox.ymax) / 2,
               [s.record_id for s in sources if s.dataset = 'OpenStreetMap']
        FROM division
        WHERE subtype = 'locality' AND names.primary IS NOT NULL AND (class IN ('city', 'town') OR population >= 5000)
        ORDER BY 6 DESC, 1, 7""").fetchall()
    if os.path.exists(out):
        os.remove(out)
    index = sqlite3.connect(out)
    index.executescript("""
        PRAGMA journal_mode = OFF;
        CREATE TABLE area(id INTEGER PRIMARY KEY, region TEXT, country TEXT);
        CREATE TABLE town(id INTEGER PRIMARY KEY, osm TEXT, name TEXT, others TEXT, area INTEGER, kind TEXT, population INTEGER, lat INTEGER, lon INTEGER);
        CREATE VIRTUAL TABLE town_fts USING fts5(names, content='', detail=none, columnsize=0, tokenize="unicode61 remove_diacritics 2");
    """)
    # Numbered by population, so that the first rows of an answer are the largest towns.
    areas = {}
    for id, (name, common, country, region, kind, people, lon, lat, records) in enumerate(rows, 1):
        known = dict(common or {})
        names = list(dict.fromkeys([name] + [known[l] for l in LANGUAGES if l in known]))
        # The app's texts are in English, so a name in another script gives way to the English one.
        if not LATIN.search(name) and known.get("en"):
            names.remove(known["en"])
            names.insert(0, known["en"])
        area = areas.setdefault((regions.get(region, ""), country or ""), len(areas) + 1)
        index.execute("INSERT INTO town VALUES(?,?,?,?,?,?,?,?,?)",
                      (id, osm(records or []), names[0], "\n".join(names[1:]), area, kind if kind in ("city", "village") else "town", people, round(lat * 10000), round(lon * 10000)))
        index.execute("INSERT INTO town_fts(rowid, names) VALUES(?,?)", (id, " ".join(names)))
    index.executemany("INSERT INTO area VALUES(?,?,?)", [(id, *a) for a, id in areas.items()])
    index.execute("INSERT INTO town_fts(town_fts) VALUES('optimize')")
    index.commit()
    index.execute("VACUUM")
    index.close()
    print(f"{len(rows)} towns, {os.path.getsize(out) / 1e6:.1f} MB")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--divisions", nargs="+")
    p.add_argument("--out", default=os.path.join(ROOT, "Kit/Sources/WayfinderKit/Resources/towns.sqlite"))
    a = p.parse_args()
    build(a.divisions or fetch(os.path.join(ROOT, ".build/divisions")), a.out)
