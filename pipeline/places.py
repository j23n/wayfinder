"""Writes places.sqlite: everything a person can search for in one area.

Nodes, ways and areas all count, so a park or a museum drawn as an outline is found too. The kinds come
from the app's own kinds.json, so the app and the map never disagree about what a place is. native/places.cpp reads the
OpenStreetMap file and looks at what is around each place.
"""
import json
import math
import os
import re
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
# What only counts for something with a name and an article on Wikipedia or an entry in Wikidata. `historic=*` is any value,
# for what no other rule names
NOTABLE = {rule: k for k in reversed(KINDS) for rule in k.get("notable", [])}
NOTABLE_KEYS = list(dict.fromkeys(rule.split("=")[0] for k in KINDS for rule in k.get("notable", [])))
# What native/places.cpp looks at. Most areas are plain houses, so one with only `building` isn't read unless that's a kind
AREA_KEYS = sorted({"natural", "waterway", "leisure", "landuse", "boundary", "addr:housenumber", "place", "wikidata", "wikipedia", *RULE_KEYS} - {"building"})
RELATION_KEYS = sorted({"natural", "leisure", "amenity", "shop", "tourism", "historic", "boundary", "landuse", "building", "waterway", "sport",
                 "craft", "office", "healthcare", "railway", "aeroway", "water", "public_transport", "man_made", *NOTABLE_KEYS})
ORDER = {k["id"]: i for i, k in enumerate(KINDS)}

# What the app shows on a place's page or filters by. Nothing else is kept.
KEPT = [
    "cuisine", "outdoor_seating", "internet_access", "wheelchair", "diet:vegan", "diet:vegetarian",
    "dog", "organic", "takeaway", "delivery", "capacity", "fee", "access", "operator", "brand",
    "denomination", "religion", "stars", "ele", "heritage", "charge", "covered", "toilets", "air_conditioning",
    "service:bicycle:repair", "service:bicycle:pump", "service:bicycle:rental", "wikipedia", "wikidata",
    "description", "email", "level", "reservation", "smoking", "changing_table", "drinking_water",
]
SETTLEMENTS = {"city": 0, "town": 1, "village": 2, "borough": 3, "suburb": 3, "quarter": 4, "neighbourhood": 5, "hamlet": 5, "locality": 7, "square": 4}

NEAR_WATER, IN_PARK, QUIET, HAS_VIEW = 1, 2, 4, 8  # As in native/places.cpp


def plain(s):
    return "".join(c for c in unicodedata.normalize("NFD", s.lower()) if not unicodedata.combining(c))


def article_of(tags):
    """What names a place's article: its entry in Wikidata, or else its page on Wikipedia."""
    return tags.get("wikidata", "").split(";")[0].strip() or tags.get("wikipedia", "")


def is_bridge(tags):
    return tags.get("bridge", "no") != "no"


def same_articles(places):
    """Gives a place with only a page on Wikipedia the entry in Wikidata that another place with that page has."""
    entries = {t["wikipedia"].lower(): t["wikidata"] for t in places if t.get("wikipedia") and t.get("wikidata")}
    for t in places:
        if t.get("wikipedia", "").lower() in entries:
            t.setdefault("wikidata", entries[t["wikipedia"].lower()])


def article_tags(tags):
    return {k: tags[k] for k in ("wikipedia", "wikidata") if k in tags}


def notable_kind(tags):
    """The kind of something that is only a place because of its article."""
    # The article of an office or a shop is about the company, not about the house. A palace with an office is still a palace
    if not tags.get("name") or not article_of(tags) or (tags.get("office") or tags.get("shop")) and not (tags.get("historic") or tags.get("tourism")):
        return None
    found = [(k, tags[k]) for k in NOTABLE_KEYS if tags.get(k, "no") != "no"]
    for rules in ({f"{k}={v.strip()}" for k, values in found for v in values.split(";")}, {f"{k}=*" for k, _ in found}):
        kinds = [NOTABLE[r] for r in rules if r in NOTABLE]
        if kinds:
            return min(kinds, key=lambda k: ORDER[k["id"]])
    return None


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
               "viewpoint", "post_box", "recycling", "bike_hire", "taxi", "water_taxi", "swimming", "laundry", "fuel", "bakery",
               "pharmacy", "market", "luggage", "spring", "climbing", "bike_repair"}


def read(osm_path, scale, border):
    """The rows that native/places.cpp finds in an OpenStreetMap file."""
    settings = [" ".join(f"{v:.17g}" for v in scale)]
    if border:
        settings.append("border " + to_wkb(border, hex=True))
    settings += [f"rule {r}" for r in RULES] + [f"notable {r}" for r in NOTABLE] + [f"town {t}" for t in SETTLEMENTS] + [f"area {k}" for k in AREA_KEYS] + [f"relation {k}" for k in RELATION_KEYS]
    with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
        f.write("\n".join(settings) + "\n")
        f.flush()
        return subprocess.run([native.tool("places"), osm_path, f.name], check=True, stdout=subprocess.PIPE).stdout.decode().split("\x1e")[:-1]


def one_of_each_town(towns, kx, ky):
    """A district or a square can be a point, an outline or both. The point is where its name belongs, and either can have the article."""
    found, seen = [], {}
    for t in sorted(towns, key=lambda t: (t["osm"][0] != "n", not article_of(t["tags"]), t["osm"])):
        tags, near = t["tags"], 500 if t["tags"]["place"] == "square" else 5000
        same = next((o for o in seen.get(plain(tags["name"]), []) if (o["tags"]["place"] == "square") == (tags["place"] == "square")
                     and math.hypot((o["lat"] - t["lat"]) * ky, (o["lon"] - t["lon"]) * kx) < near and (t["osm"][0] != "n" or o["tags"]["place"] == "square")), None)
        if same:
            if not article_of(same["tags"]):
                same["tags"].update(article_tags(tags))
            continue
        seen.setdefault(plain(tags["name"]), []).append(t)
        found.append(t)
    return found


def only_notable(places, towns, notable, lines, streets, kx, ky):
    """One place for each article that no other place in the area has."""
    # A bus stop called after a sight isn't the sight
    known = {article_of(p["tags"]) for p in places if p["kind"]["id"] != "bus_stop"} | {article_of(t["tags"]) for t in towns}
    best = {}
    for p in sorted(notable, key=lambda p: (-p["size"], p["osm"])):
        best.setdefault(article_of(p["tags"]), p)
    # A long line is many ways. Its place is the one closest to the area's largest town
    center = min(towns, key=lambda t: (SETTLEMENTS[t["tags"]["place"]], -float(re.sub(r"\D", "", t["tags"].get("population", "")) or 0), t["osm"]), default=None)
    by_article = {}
    for w in lines:
        by_article.setdefault(article_of(w["tags"]), []).append(w)
    for article, ways in by_article.items():
        # A road's bridges often have the road's article
        if article in best or article in streets:
            continue
        w = min(ways, key=lambda w: (math.hypot((w["lat"] - center["lat"]) * ky, (w["lon"] - center["lon"]) * kx) if center else 0, w["osm"]))
        k = notable_kind(w["tags"])
        if k:
            best[article] = {**w, "kind": k}
    return [p for article, p in best.items() if article not in known]


def without_doubles(places, kx, ky):
    """The same place is often both a node and an outline. Keeps the one that says more."""
    seen, unique = {}, []
    for p in sorted(places, key=lambda p: (-len(p["tags"]), p["osm"])):
        key = (plain(p["name"]), p["kind"]["id"])
        if p["name"] and any(abs(q["lat"] - p["lat"]) * ky < 120 and abs(q["lon"] - p["lon"]) * kx < 120 for q in seen.get(key, [])):
            continue
        seen.setdefault(key, []).append(p)
        unique.append(p)
    return unique


def at_terminals(airports, terminals, kx, ky):
    """Moves each airport to its largest terminal. Its own middle is on a runway, and the way there would end at the back of the field."""
    def off(a, t):
        return math.hypot((a["lat"] - t["lat"]) * ky, (a["lon"] - t["lon"]) * kx)
    for a in airports:
        reach = max(1000, 1.2 * math.sqrt(a["size"]))
        own = [t for t in terminals if off(a, t) < reach and min(airports, key=lambda b: (off(b, t) / max(500, math.sqrt(b["size"])), b["osm"])) is a]
        if own:
            main = max(own, key=lambda t: (t["size"], t["osm"]))
            a["lat"], a["lon"] = main["lat"], main["lon"]


def build(osm_path, area, out_path):
    w, s, e, n = area["bbox"]
    lat0 = (s + n) / 2
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110574

    places, streets, numbers, towns, notable = [], {}, [], [], []
    lines, terminals = [], []
    for row in read(osm_path, (w, s, e, n, kx, ky), area.get("border")):
        what, *x = row.split("\x1f")
        if what == "P":
            osm, size, lon, lat, flags, city, *t = x
            tags = dict(zip(t[::2], t[1::2]))
            k = kind_of(tags)
            name = tags.get("name", "") or tags.get("brand", "")
            place = {"osm": osm, "kind": k, "name": name, "tags": tags, "lat": float(lat), "lon": float(lon), "size": float(size), "flags": int(flags), "city": city}
            if not k:
                k = place["kind"] = notable_kind(tags)
                if k:
                    notable.append(place)
                continue
            if tags.get("aeroway") == "terminal":
                terminals.append({**place})
            if k["id"] == "water" and place["size"] < 5000 and not article_of(tags):
                continue
            if not name and (k["id"] not in NAMELESS_OK or k["id"] == "swimming"):  # Garden pools
                continue
            if k["id"] in ("car_parking", "swimming") and tags.get("access") in ("private", "no", "customers", "residents"):
                continue
            places.append(place)
        elif what == "N":
            street, number, given, lon, lat, _, city = x
            numbers.append((street, number, round(float(lat), 5), round(float(lon), 5), given or city))
        elif what == "S":
            name, length, hw, lon, lat, _, city, *t = x
            streets.setdefault(name, []).append((float(length), float(lon), float(lat), hw, city, dict(zip(t[::2], t[1::2]))))
        elif what == "L":
            osm, length, lon, lat, _, city, *t = x
            tags = dict(zip(t[::2], t[1::2]))
            lines.append({"osm": osm, "name": tags["name"], "tags": tags, "lat": float(lat), "lon": float(lon), "length": float(length), "size": 0, "flags": 0, "city": city})
        else:
            osm, lon, lat, _, city, *t = x
            towns.append({"osm": osm, "tags": dict(zip(t[::2], t[1::2])), "lat": float(lat), "lon": float(lon), "city": city})
    print(f"  read: {len(places)} places, {len(numbers)} addresses, {len(streets)} street names", flush=True)

    same_articles([p["tags"] for p in places + notable + lines + towns] + [t for ps in streets.values() for *_, t in ps])

    unique = without_doubles(places, kx, ky)
    # Only now, or an airport that is there twice would be in two places. And a terminal can have its airport's name
    at_terminals([p for p in unique if p["tags"].get("aeroway") == "aerodrome"], terminals, kx, ky)
    unique = without_doubles(unique, kx, ky)

    # A square that is also a sight is there once
    sights = {p["osm"] for p in unique}
    towns = one_of_each_town([t for t in towns if t["tags"]["place"] != "square" or t["osm"] not in sights], kx, ky)
    unique += only_notable(unique, towns, notable, lines, {article_of(t) for ps in streets.values() for *_, t in ps if not is_bridge(t)}, kx, ky)

    if os.path.exists(out_path):
        os.remove(out_path)
    db = sqlite3.connect(out_path)
    db.executescript("""
        PRAGMA page_size=4096;
        CREATE TABLE place(id INTEGER PRIMARY KEY, osm TEXT, name TEXT, kind TEXT, lat REAL, lon REAL, street TEXT, city TEXT,
                           hours TEXT, phone TEXT, website TEXT, tags TEXT, flags INTEGER, weight REAL);
        CREATE VIRTUAL TABLE place_fts USING fts5(name, other, street, content='', tokenize="unicode61 remove_diacritics 2", prefix='2 3');
        CREATE TABLE number(street INTEGER, number TEXT, lat REAL, lon REAL);
        -- The place that Wikidata's entry is about, for the links in articles
        CREATE TABLE article(wikidata TEXT PRIMARY KEY, place INTEGER) WITHOUT ROWID;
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
        insert(t["osm"], t["tags"]["name"], other[:300], "place:" + t["tags"]["place"], t["lat"], t["lon"], "", city, tags=article_tags(t["tags"]), weight=16 - 2 * rank)

    # One row for each street in each town, at the middle of its longest piece.
    street_ids = {}
    for name, pieces in streets.items():
        by_city = {}
        for length, lon, lat, hw, city, tags in pieces:
            by_city.setdefault(city, []).append((length, lon, lat, hw, tags))
        for city, ps in by_city.items():
            _, lon, lat, *_ = max(ps, key=lambda p: p[:4])
            known = max((p for p in ps if article_of(p[4]) and not is_bridge(p[4])), key=lambda p: p[:4], default=None)
            street_ids[(plain(name), city)] = (insert("", name, "", "street", lat, lon, "", city, tags=article_tags(known[4]) if known else None, weight=1), lat, lon)
    best = {}
    for id, kind, weight, tags in db.execute("SELECT id, kind, weight, tags FROM place WHERE tags LIKE '%\"wikidata\"%'"):
        best.setdefault(article_of(json.loads(tags)), []).append((kind in ("bus_stop", "street"), -weight, id))
    db.executemany("INSERT INTO article VALUES(?,?)", ((a, min(ps)[2]) for a, ps in best.items()))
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
        CREATE INDEX place_kind ON place(kind, lat, lon);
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
