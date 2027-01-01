"""Writes places.sqlite: everything a person can search for in one area.

Nodes, ways and areas all count, so a park or a museum drawn as an outline is found too. The kinds come
from the app's own kinds.json, so the app and the map never disagree about what a place is. native/places.cpp reads the
OpenStreetMap file and looks at what is around each place.
"""
import json
import math
import os
import sqlite3
import subprocess
import sys
import tempfile
import unicodedata

from shapely import to_wkb

import native

HERE = os.path.dirname(os.path.abspath(__file__))
KINDS = json.load(open(os.path.join(HERE, "../Kit/Sources/WayfinderKit/Resources/kinds.json")))
RULES = {rule: k for k in reversed(KINDS) for rule in k["match"]}
RULE_KEYS = sorted({r.split("=")[0] for r in RULES})
# What native/places.cpp looks at. Most areas are plain houses, so one with only `building` isn't read unless that's a kind
AREA_KEYS = sorted({"natural", "waterway", "leisure", "landuse", "boundary", "addr:housenumber", *RULE_KEYS} - {"building"})
RELATION_KEYS = ["natural", "leisure", "amenity", "shop", "tourism", "historic", "boundary", "landuse", "building", "waterway", "sport",
                 "craft", "office", "healthcare", "railway", "aeroway", "water", "public_transport", "man_made"]
ORDER = {k["id"]: i for i, k in enumerate(KINDS)}

# What the app shows on a place's page or filters by. Nothing else is kept.
KEPT = [
    "cuisine", "outdoor_seating", "internet_access", "wheelchair", "diet:vegan", "diet:vegetarian",
    "dog", "organic", "takeaway", "delivery", "capacity", "fee", "access", "operator", "brand",
    "denomination", "religion", "stars", "ele", "heritage", "charge", "covered", "toilets", "air_conditioning",
    "service:bicycle:repair", "service:bicycle:pump", "service:bicycle:rental", "wikipedia", "wikidata",
    "description", "email", "level", "reservation", "smoking", "changing_table", "drinking_water",
]
SETTLEMENTS = {"city": 0, "town": 1, "village": 2, "suburb": 3, "quarter": 4, "neighbourhood": 5, "hamlet": 5, "locality": 7, "square": 4}

NEAR_WATER, IN_PARK, QUIET, HAS_VIEW = 1, 2, 4, 8  # As in native/places.cpp


def plain(s):
    return "".join(c for c in unicodedata.normalize("NFD", s.lower()) if not unicodedata.combining(c))


def kind_of(tags):
    if tags.get("disused") == "yes" or tags.get("abandoned") == "yes":
        return None
    best = None
    for key in RULE_KEYS:
        value = tags.get(key)
        if not value:
            continue
        for v in value.split(";"):
            k = RULES.get(f"{key}={v.strip()}")
            if k and (best is None or ORDER[k["id"]] < ORDER[best["id"]]):
                best = k
    if best and best["id"] == "bike_repair" and tags.get("shop") == "bicycle" and tags.get("service:bicycle:repair") == "no":
        return best
    return best


# A place that people only look for by its kind doesn't need a name. The rest does.
NAMELESS_OK = {"toilets", "water_point", "atm", "bike_parking", "car_parking", "charging", "picnic", "playground",
               "viewpoint", "post_box", "recycling", "bike_hire", "taxi", "swimming", "laundry", "fuel", "bakery",
               "pharmacy", "market", "luggage", "spring", "climbing", "bike_repair"}


def read(osm_path, scale, border):
    """The rows that native/places.cpp finds in an OpenStreetMap file."""
    settings = [" ".join(f"{v:.17g}" for v in scale)]
    if border:
        settings.append("border " + to_wkb(border, hex=True))
    settings += [f"rule {r}" for r in RULES] + [f"area {k}" for k in AREA_KEYS] + [f"relation {k}" for k in RELATION_KEYS]
    with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
        f.write("\n".join(settings) + "\n")
        f.flush()
        return subprocess.run([native.tool("places"), osm_path, f.name], check=True, stdout=subprocess.PIPE).stdout.decode().split("\x1e")[:-1]


def build(osm_path, area, out_path):
    w, s, e, n = area["bbox"]
    lat0 = (s + n) / 2
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110574

    places, streets, numbers, towns = [], {}, [], []
    for row in read(osm_path, (w, s, e, n, kx, ky), area.get("border")):
        what, *x = row.split("\x1f")
        if what == "P":
            osm, size, lon, lat, flags, city, *t = x
            tags = dict(zip(t[::2], t[1::2]))
            k = kind_of(tags)
            name = tags.get("name", "") or tags.get("brand", "")
            if not name and (k["id"] not in NAMELESS_OK or k["id"] == "swimming"):  # Garden pools
                continue
            if k["id"] in ("car_parking", "swimming") and tags.get("access") in ("private", "no", "customers", "residents"):
                continue
            places.append({"osm": osm, "kind": k, "name": name, "tags": tags, "lat": float(lat), "lon": float(lon), "size": float(size), "flags": int(flags), "city": city})
        elif what == "N":
            street, number, given, lon, lat, _, city = x
            numbers.append((street, number, round(float(lat), 5), round(float(lon), 5), given or city))
        elif what == "S":
            name, length, hw, lon, lat, _, city = x
            streets.setdefault(name, []).append((float(length), float(lon), float(lat), hw, city))
        else:
            osm, lon, lat, _, city, *t = x
            towns.append({"osm": osm, "tags": dict(zip(t[::2], t[1::2])), "lat": float(lat), "lon": float(lon), "city": city})
    print(f"  read: {len(places)} places, {len(numbers)} addresses, {len(streets)} street names", flush=True)

    # The same place is often both a node and an outline. Keep the one that says more.
    seen, unique = {}, []
    for p in sorted(places, key=lambda p: (-len(p["tags"]), p["osm"])):
        key = (plain(p["name"]), p["kind"]["id"])
        if p["name"] and any(abs(q["lat"] - p["lat"]) * ky < 120 and abs(q["lon"] - p["lon"]) * kx < 120 for q in seen.get(key, [])):
            continue
        seen.setdefault(key, []).append(p)
        unique.append(p)

    if os.path.exists(out_path):
        os.remove(out_path)
    db = sqlite3.connect(out_path)
    db.executescript("""
        PRAGMA page_size=4096;
        CREATE TABLE place(id INTEGER PRIMARY KEY, osm TEXT, name TEXT, kind TEXT, lat REAL, lon REAL, street TEXT, city TEXT,
                           hours TEXT, phone TEXT, website TEXT, tags TEXT, flags INTEGER, weight REAL);
        CREATE VIRTUAL TABLE place_fts USING fts5(name, other, street, content='', tokenize="unicode61 remove_diacritics 2", prefix='2 3');
        CREATE TABLE number(street INTEGER, number TEXT, lat REAL, lon REAL);
    """)
    pid = 0

    def insert(osm, name, other, kind, lat, lon, street, city, hours="", phone="", website="", tags=None, flags=0, weight=0.0):
        nonlocal pid
        pid += 1
        db.execute("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                   (pid, osm, name, kind, round(lat, 6), round(lon, 6), street, city, hours, phone, website,
                    json.dumps(tags, ensure_ascii=False, separators=(",", ":")) if tags else "", flags, round(weight, 2)))
        db.execute("INSERT INTO place_fts(rowid,name,other,street) VALUES(?,?,?,?)", (pid, name, other, f"{street} {city}".strip()))
        return pid

    counts = {}
    for p in sorted(unique, key=lambda p: (p["kind"]["id"], p["lat"])):
        t, k = p["tags"], p["kind"]
        flags = p["flags"] & ~NEAR_WATER if k["id"] in ("water", "spring") else p["flags"]
        street = " ".join(x for x in ([t.get("addr:street"), t.get("addr:housenumber")] if area["country"] == "Italy" else [t.get("addr:housenumber"), t.get("addr:street")]) if x) if t.get("addr:street") else ""
        weight = 10 - k["rank"] + (3 if t.get("wikipedia") or t.get("wikidata") else 0) + min(2, len(t) / 10) + min(3, math.log10(p["size"] + 1) / 2)
        other = " ".join(dict.fromkeys(v for kk, v in t.items() if kk in ("alt_name", "official_name", "old_name", "short_name", "brand", "operator") or kk.startswith("name:")))
        insert(p["osm"], p["name"], other[:300], k["id"], p["lat"], p["lon"], street, t.get("addr:city") or p["city"],
               t.get("opening_hours", ""), t.get("contact:phone") or t.get("phone") or "", t.get("contact:website") or t.get("website") or "",
               {x: t[x] for x in KEPT if x in t}, flags, weight)
        counts[k["id"]] = counts.get(k["id"], 0) + 1

    for t in towns:
        rank = SETTLEMENTS[t["tags"]["place"]]
        other = " ".join(v for kk, v in t["tags"].items() if kk.startswith("name:") or kk == "alt_name")
        city = "" if rank < 3 else t["city"]
        insert(t["osm"], t["tags"]["name"], other[:300], "place:" + t["tags"]["place"], t["lat"], t["lon"], "", city, weight=16 - 2 * rank)

    # One row for each street in each town, at the middle of its longest piece.
    street_ids = {}
    for name, pieces in streets.items():
        by_city = {}
        for length, lon, lat, hw, city in pieces:
            by_city.setdefault(city, []).append((length, lon, lat, hw))
        for city, ps in by_city.items():
            _, lon, lat, hw = max(ps)
            street_ids[(plain(name), city)] = (insert("", name, "", "street", lat, lon, "", city, weight=1), lat, lon)
    kept = 0
    by_name = {}
    for (nm, city), v in street_ids.items():
        by_name.setdefault(nm, []).append(v)
    for street, number, lat, lon, city in sorted(set(numbers)):
        options = by_name.get(plain(street))
        if not options:
            sid = insert("", street, "", "street", lat, lon, "", city, weight=1)
            by_name[plain(street)] = [(sid, lat, lon)]
        else:
            sid = min(options, key=lambda o: (o[1] - lat) ** 2 + (o[2] - lon) ** 2)[0]
        for one in number.replace(",", ";").split(";"):
            db.execute("INSERT INTO number VALUES(?,?,?,?)", (sid, one.strip().lower(), lat, lon))
            kept += 1
    db.executescript("""
        CREATE INDEX place_kind ON place(kind);
        CREATE INDEX place_osm ON place(osm) WHERE osm<>'';
        CREATE INDEX number_street ON number(street, number);
        INSERT INTO place_fts(place_fts) VALUES('optimize');
    """)
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"  places.sqlite: {sum(counts.values())} places of {len(counts)} kinds, {len(towns)} towns and districts, "
          f"{len(street_ids)} streets, {kept} addresses, {os.path.getsize(out_path) / 1e6:.1f} MB")
    return counts


if __name__ == "__main__":
    area = next(a for a in json.load(open(os.path.join(HERE, "areas.json"))) if a["id"] == sys.argv[1])
    build(sys.argv[2], area, sys.argv[3])
