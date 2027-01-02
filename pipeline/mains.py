"""Finds the main sights, stations and neighborhoods of a map, which are on it before all others when someone zooms out.

How much people read about a place says how well known it is (QRank, see pictures.py). On each zoom level the best known
places come first, and a place is only there when no better known one is close to it. So a city shows a few of its many
sights, and the country around it shows its castle. Sights, stations with airports, and neighborhoods are each compared with
their own sort, because people read less about a station than about a sight, and everyone who travels needs it.
"""
import collections
import contextlib
import datetime
import json
import math
import os
import sqlite3

import articles
import data
import pictures

ZOOMS = (10, 11, 12, 13)  # On 13, the app also has the others, by their kinds
TRAVEL = {"station", "airport"}
NAMES = {"place:suburb": 4, "place:quarter": 5, "place:neighbourhood": 6, "place:square": 7}  # In the layer "place", with the ranks of process.lua. The app draws no sign for them
ELSEWHERE = {"water", "river", "canal", "coast", "peak"}  # Other layers have their names
SORTS = [  # About how many points on the screen are between two of each sort, half of that on zoom 13, and how often people read about one that is there from each zoom, at least
    (110, {10: 30_000, 11: 10_000, 12: 4_000}, lambda kind: kind in TRAVEL),
    (64, {10: 15_000, 11: 5_000, 12: 3_000, 13: 10_000}, lambda kind: pictures.is_sight(kind) and kind not in ELSEWHERE and not kind.startswith("place:")),
    (110, {12: 10_000, 13: 5_000}, lambda kind: kind == "place:square"),
    (110, {11: 15_000, 12: 5_000}, lambda kind: kind in NAMES and kind != "place:square"),
]
CELL = 0.1  # Degrees
SIGNS = 24  # Points between any two that have a sign, so that the signs fit next to each other
STATION = 3  # How much more a station counts next to a sight. One that is there from the first zoom on comes before all sights, or Munich's would be hidden by the Oktoberfest
OFFICE = 1 / 3  # And a building without a better kind, which is often an institute
STATIONS, METRO = {"P31=Q55488", "P31=Q55485", "P31=Q55490", "P31=Q55491", "P31=Q18543139"}, "P31=Q928830"  # In Wikidata: of railways, in different forms, and of a metro
PRISONS = {"P31=Q40357", "P31=Q594128"}


def degrees(points, zoom, lat):
    """How far points on the screen are on the ground, from north to south."""
    return points * 360 * math.cos(math.radians(lat)) / (512 * 2 ** zoom)


def is_main(kind, claims, is_metro=False):
    """Whether an entry with these claims (see pictures.py) can be a main place. `is_metro` is a station without trains in
    OpenStreetMap, where the tag for trains is sometimes missing. People also read about organizations, which
    aren't sights, like a brewery or a broadcaster at their offices. Those mostly have no coordinates of their own."""
    if kind in TRAVEL:
        return bool(STATIONS & claims) or METRO not in claims and not is_metro
    if kind in NAMES:
        return True
    return "P625" in claims and "P1082" not in claims and not PRISONS & claims and not (kind in pictures.OFFICES and {"P159", "P452", "P1454"} & claims)


def choose(places, views):
    """From which zoom each place is on the map. `places` has the kind, latitude and longitude of each entry in Wikidata."""
    out, there = {}, collections.defaultdict(list)
    views = {id: views[id] * (OFFICE if kind in pictures.OFFICES else 1) for id, (kind, *_) in places.items() if views.get(id)}
    sort_of = {id: sort for id, (kind, *_) in places.items() if id in views for sort, (*_, belongs) in enumerate(SORTS) if belongs(kind)}
    first = lambda id: places[id][0] in TRAVEL and views[id] >= SORTS[sort_of[id]][1][ZOOMS[0]]
    order = sorted(sort_of, key=lambda id: (not first(id), -views[id] * (STATION if places[id][0] in TRAVEL else 1), id))
    for zoom in ZOOMS:
        for id in order:
            (kind, lat, lon), (points, levels, _) = places[id], SORTS[sort_of[id]]
            least = levels.get(zoom, math.inf)
            if id in out or views[id] < least:
                continue
            # Two well known ones may be closer, like the Pantheon and the Colosseum
            own, signs = (degrees(p, zoom, lat) for p in (max(SIGNS, points / (2 if zoom == ZOOMS[-1] else 1) / math.sqrt(1 + math.log10(views[id] / least))), SIGNS))
            wide, sign = math.cos(math.radians(lat)), kind not in NAMES
            rows, columns = (range(math.floor((at - d) / CELL), math.floor((at + d) / CELL) + 1) for at, d in ((lat, own), (lon, own / wide)))
            near = (near for row in rows for column in columns for near in there[row, column])
            if all(math.hypot(lat - y, (lon - x) * wide) > (own if sort == sort_of[id] else signs if sign and signed else -1) for y, x, sort, signed in near):
                out[id] = zoom
                there[math.floor(lat / CELL), math.floor(lon / CELL)].append((lat, lon, sort_of[id], sign))
    return out


def find(path, metro=(), views=None, store=None, ask=None):
    """The main places of a map, from its places.sqlite: the ID in OpenStreetMap, name, kind, latitude and longitude of each,
    `from` which zoom it's there, and how well `known` it is, ten times the logarithm of how often people read about it.
    The stations in `metro` have no trains. With `ask`, Wikidata is asked about those that nobody asked it about yet."""
    with contextlib.closing(sqlite3.connect(path)) as db:
        # As in process.lua
        closed = {id for id, tags in db.execute("SELECT a.wikidata, p.tags FROM article a JOIN place p ON p.id=a.place WHERE p.tags LIKE '%\"access\"%'") if json.loads(tags).get("access") in ("private", "no")}
        places = {id: row for id, *row in db.execute("SELECT a.wikidata, p.osm, p.name, p.kind, p.lat, p.lon FROM article a JOIN place p ON p.id=a.place WHERE p.osm<>'' AND p.name<>''")
                  if id not in closed}
    if views is None:
        views = pictures.read_ranks(places.keys(), pictures.ranks())
    store = store or data.at("pictures.sqlite")
    with pictures.store(store) as db:
        kinds = {id: p[2] for id, p in places.items()}
        if ask:
            least = min(n for _, levels, _ in SORTS for n in levels.values())
            new = {id for id, kind in kinds.items() if views.get(id, 0) >= least and any(belongs(kind) for *_, belongs in SORTS)} - pictures.known(db, kinds).keys()
            try:
                if new:
                    with pictures.turn(store):
                        pictures.look_up(db, new, datetime.date.today(), ask)
            except (OSError, ValueError, articles.Failed) as e:
                print(f"  LOOK: some main places may be organizations. {e}", flush=True)
        claims = {id: known for id, (known, _) in pictures.known(db, kinds).items()}
        wrong = pictures.not_about(db, kinds) | {id for id, kind in kinds.items() if (not is_main(kind, claims[id], places[id][0] in metro) if id in claims else kind in pictures.OFFICES or places[id][0] in metro)}
    chosen = choose({id: p[2:] for id, p in places.items() if id not in wrong}, views)
    return [dict(zip(("osm", "name", "kind", "lat", "lon"), places[id])) | {"from": zoom, "known": round(10 * math.log10(views[id]))} for id, zoom in chosen.items()]


def write_layers(mains, folder, drawn=()):
    """Writes them for tilemaker. config.json names the files. `drawn` are the stations that the layer "station" has."""
    with open(os.path.join(pictures.ROOT, "Kit/Sources/WayfinderKit/Resources/kinds.json")) as f:
        kinds = {k["id"]: k for k in json.load(f)}
    drawn, files = set(drawn), {(layer, zoom): [] for layer in ("poi", "place") for zoom in ZOOMS}
    for m in mains:
        if m["kind"] in NAMES:
            says = {"class": m["kind"].removeprefix("place:"), "rank": NAMES[m["kind"]], "people": 0}
        else:
            # As in process.lua, a place with an entry in Wikidata is one rank better
            says = {"kind": m["kind"], "group": kinds[m["kind"]]["group"], "rank": kinds[m["kind"]]["rank"] - 1, "osm": m["osm"], **({"dot": "1"} if m["osm"] in drawn else {})}
        # The public transport layer shows all stations from the first zoom on
        files["place" if m["kind"] in NAMES else "poi", ZOOMS[0] if m["kind"] in TRAVEL else m["from"]].append(
            {"type": "Feature", "properties": {**says, "name": m["name"], "from": m["from"], "known": m["known"]}, "geometry": {"type": "Point", "coordinates": [m["lon"], m["lat"]]}})
    for (layer, zoom), features in files.items():
        with open(os.path.join(folder, f"mains-{layer}-{zoom}.geojson"), "w") as f:
            json.dump({"type": "FeatureCollection", "features": features}, f, ensure_ascii=False)


def lua(mains):
    """For process.lua, which leaves these to the files. A hamlet that is also a sight keeps its name."""
    ids = lambda is_name: ",".join(f'["{osm}"]=true' for osm in sorted(m["osm"] for m in mains if (m["kind"] in NAMES) == is_name))
    return f"MAIN={{{ids(False)}}}\nMAIN_NAMES={{{ids(True)}}}\n"
