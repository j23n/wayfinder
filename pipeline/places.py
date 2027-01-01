"""Writes places.sqlite: everything a person can search for in one area.

Nodes, ways and areas all count, so a park or a museum drawn as an outline is found too. The kinds come
from the app's own kinds.json, so the app and the map never disagree about what a place is.
"""
import json
import math
import os
import sqlite3
import sys
import unicodedata

import numpy as np
import osmium
from osmium.filter import EntityFilter, KeyFilter
from osmium.osm import ALL, AREA, NODE, WAY
from shapely import STRtree, buffer, from_wkb, points
from shapely.geometry import LineString, Point

HERE = os.path.dirname(os.path.abspath(__file__))
KINDS = json.load(open(os.path.join(HERE, "../Kit/Sources/WayfinderKit/Resources/kinds.json")))
RULES = {rule: k for k in reversed(KINDS) for rule in k["match"]}
RULE_KEYS = sorted({r.split("=")[0] for r in RULES})
# An area without any of these isn't read, and with only `building` only if that's a kind. Most areas are plain houses
AREA_KEYS = sorted({"natural", "waterway", "leisure", "landuse", "boundary", "addr:housenumber", *RULE_KEYS} - {"building"})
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
LOUD = {"motorway", "trunk", "primary", "secondary", "motorway_link", "trunk_link", "primary_link"}

NEAR_WATER, IN_PARK, QUIET, HAS_VIEW = 1, 2, 4, 8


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


def build(osm_path, area, out_path):
    w, s, e, n = area["bbox"]
    lat0 = (s + n) / 2
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110574

    def xy(lon, lat):
        return ((lon - w) * kx, (lat - s) * ky)

    border = area.get("border")
    if border:
        from shapely import contains_xy, prepare
        prepare(border)
    inside = lambda lon, lat: w <= lon <= e and s <= lat <= n and (not border or contains_xy(border, lon, lat))
    places, streets, numbers, water, parks, loud, views, towns, communes = [], {}, [], [], [], [], [], [], []
    factory = osmium.geom.WKBFactory()

    def geometry(o):
        return from_wkb(factory.create_multipolygon(o))

    def project(g):
        from shapely import transform
        return transform(g, lambda a: [[(x - w) * kx, (y - s) * ky] for x, y in a])

    def add(osm, tags, lon, lat, size=0.0):
        if tags.get("addr:housenumber") and tags.get("addr:street") and inside(lon, lat):
            numbers.append((tags["addr:street"], tags["addr:housenumber"], lat, lon, tags.get("addr:city", "")))
        k = kind_of(tags)
        if not k or not inside(lon, lat):
            return
        name = tags.get("name", "") or tags.get("brand", "")
        if not name and k["id"] not in NAMELESS_OK:
            return
        if k["id"] in ("car_parking", "swimming") and tags.get("access") in ("private", "no", "customers", "residents"):
            return
        if k["id"] == "swimming" and not name:
            return  # garden pools
        places.append({"osm": osm, "kind": k, "name": name, "tags": tags, "lat": lat, "lon": lon, "size": size})

    fp = osmium.FileProcessor(osm_path).with_locations("sparse_mem_array").with_areas(
        osmium.filter.KeyFilter("natural", "leisure", "amenity", "shop", "tourism", "historic", "boundary", "landuse",
                                "building", "waterway", "sport", "craft", "office", "healthcare", "railway", "aeroway", "water", "public_transport", "man_made"))
    # osmium leaves out what isn't needed much faster than Python can look at it
    for wanted, of in ((EntityFilter(NODE | WAY | AREA), ALL), (KeyFilter("place", "addr:housenumber", *RULE_KEYS), NODE),
                       (KeyFilter("highway", "waterway"), WAY), (KeyFilter("building", *AREA_KEYS), AREA)):
        fp.with_filter(wanted.enable_for(of))
    for o in fp:
        if o.is_node():
            tags = dict(o.tags)
            lon, lat = o.location.lon, o.location.lat
            add(f"n{o.id}", tags, lon, lat)
            if tags.get("tourism") == "viewpoint":
                views.append(Point(xy(lon, lat)))
            if tags.get("place") in SETTLEMENTS and tags.get("name") and inside(lon, lat):
                towns.append({"osm": f"n{o.id}", "tags": tags, "lat": lat, "lon": lon})
        elif o.is_way():
            if "name" not in o.tags and o.tags.get("highway") not in LOUD and o.tags.get("waterway") not in ("river", "canal"):
                continue
            tags = dict(o.tags)
            pts = [(p.lon, p.lat) for p in o.nodes if p.location.valid()]
            if len(pts) < 2:
                continue
            hw = tags.get("highway")
            if tags.get("waterway") in ("river", "canal") and tags.get("tunnel") not in ("yes", "culvert"):
                water.append(LineString([xy(*p) for p in pts]))
            if hw in LOUD:
                loud.append(LineString([xy(*p) for p in pts]))
            if hw and tags.get("name") and hw not in ("proposed", "construction", "platform"):
                mid = pts[len(pts) // 2]
                if inside(*mid):
                    line = LineString([xy(*p) for p in pts])
                    streets.setdefault(tags["name"], []).append((line.length, mid[0], mid[1], hw))
        elif o.is_area():
            if not any(k in o.tags for k in AREA_KEYS) and not kind_of({"building": o.tags["building"]}):
                continue
            tags = dict(o.tags)
            osm = f"{'w' if o.from_way() else 'r'}{o.orig_id()}"
            wet = tags.get("natural") in ("water", "beach") or tags.get("waterway") == "riverbank"
            green = tags.get("leisure") in ("park", "garden", "nature_reserve") or tags.get("landuse") in ("forest", "recreation_ground", "village_green") or tags.get("natural") == "wood"
            admin = tags.get("boundary") == "administrative" and tags.get("admin_level") == "8"
            wanted = kind_of(tags) or "addr:housenumber" in tags
            if not (wet or green or admin or wanted):
                continue
            try:
                g = geometry(o)
            except Exception:
                continue
            if g.is_empty:
                continue
            m = project(g)
            if wet and m.area > 400:
                water.append(m.simplify(3))
            if green and m.area > 1500:
                parks.append(m.simplify(3))
            if admin:
                communes.append((tags.get("name", ""), m))
            if wanted:
                c = g.representative_point()
                if tags.get("natural") == "water" and (not tags.get("name") or m.area < 5000):
                    continue
                add(osm, tags, c.x, c.y, m.area)

    print(f"  read: {len(places)} places, {len(numbers)} addresses, {len(streets)} street names", flush=True)
    wt, pt, lt, vt = STRtree(water or [Point(-1e7, 0)]), STRtree(parks or [Point(-1e7, 0)]), STRtree(loud or [Point(-1e7, 0)]), STRtree(views or [Point(-1e7, 0)])
    ct = STRtree([m for _, m in communes])
    big = [t for t in towns if t["tags"]["place"] in ("city", "town", "village")]
    big_lat, big_lon = np.array([t["lat"] for t in big]), np.array([t["lon"] for t in big])

    def positions(where):
        """Points in meters, from pairs of a longitude and a latitude."""
        return points((np.array(where, float).reshape(-1, 2) - [w, s]) * [kx, ky])

    def cities_of(where):
        """The commune that each pair of a longitude and a latitude is in, or else the next town."""
        first = np.full(len(where), len(communes))
        which, commune = ct.query(positions(where), predicate="within")
        np.minimum.at(first, which, commune)
        out = []
        for (lon, lat), i in zip(where, first):
            if i < len(communes):
                out.append(communes[i][0])
            else:
                out.append(big[np.argmin((big_lat - lat) ** 2 + ((big_lon - lon) * 0.72) ** 2)]["tags"]["name"] if big else "")
        return out

    def close(tree, shapes):
        """Whether each shape touches one in the tree."""
        found = np.zeros(len(shapes), bool)
        found[tree.query(shapes, predicate="intersects")[0]] = True
        return found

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
    unique.sort(key=lambda p: (p["kind"]["id"], p["lat"]))
    where = [(p["lon"], p["lat"]) for p in unique]
    at = positions(where)
    around = lambda meters: buffer(at, meters, quad_segs=16)
    for p, city, by_water, in_park, by_road, by_view in zip(unique, cities_of(where), close(wt, around(70)), close(pt, at), close(lt, around(120)), close(vt, around(150))):
        t, k = p["tags"], p["kind"]
        flags = 0
        if k["id"] not in ("water", "spring") and by_water:
            flags |= NEAR_WATER
        if in_park:
            flags |= IN_PARK
        if not by_road:
            flags |= QUIET
        if by_view:
            flags |= HAS_VIEW
        street = " ".join(x for x in ([t.get("addr:street"), t.get("addr:housenumber")] if area["country"] == "Italy" else [t.get("addr:housenumber"), t.get("addr:street")]) if x) if t.get("addr:street") else ""
        weight = 10 - k["rank"] + (3 if t.get("wikipedia") or t.get("wikidata") else 0) + min(2, len(t) / 10) + min(3, math.log10(p["size"] + 1) / 2)
        other = " ".join(dict.fromkeys(v for kk, v in t.items() if kk in ("alt_name", "official_name", "old_name", "short_name", "brand", "operator") or kk.startswith("name:")))
        insert(p["osm"], p["name"], other[:300], k["id"], p["lat"], p["lon"], street, t.get("addr:city") or city,
               t.get("opening_hours", ""), t.get("contact:phone") or t.get("phone") or "", t.get("contact:website") or t.get("website") or "",
               {x: t[x] for x in KEPT if x in t}, flags, weight)
        counts[k["id"]] = counts.get(k["id"], 0) + 1

    for t in towns:
        rank = SETTLEMENTS[t["tags"]["place"]]
        other = " ".join(v for kk, v in t["tags"].items() if kk.startswith("name:") or kk == "alt_name")
        city = "" if rank < 3 else cities_of([(t["lon"], t["lat"])])[0]
        insert(t["osm"], t["tags"]["name"], other[:300], "place:" + t["tags"]["place"], t["lat"], t["lon"], "", city, weight=16 - 2 * rank)

    # One row for each street in each town, at the middle of its longest piece.
    street_ids = {}
    cities = iter(cities_of([(lon, lat) for pieces in streets.values() for _, lon, lat, _ in pieces]))
    for name, pieces in streets.items():
        by_city = {}
        for length, lon, lat, hw in pieces:
            by_city.setdefault(next(cities), []).append((length, lon, lat, hw))
        for city, ps in by_city.items():
            _, lon, lat, hw = max(ps)
            street_ids[(plain(name), city)] = (insert("", name, "", "street", lat, lon, "", city, weight=1), lat, lon)
    kept = 0
    by_name = {}
    for (nm, city), v in street_ids.items():
        by_name.setdefault(nm, []).append(v)
    for street, number, lat, lon, city in {(a, b, round(c, 5), round(d, 5), f) for a, b, c, d, f in numbers}:
        options = by_name.get(plain(street))
        if not options:
            sid = insert("", street, "", "street", lat, lon, "", city or cities_of([(lon, lat)])[0], weight=1)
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
