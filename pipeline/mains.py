"""Finds the main sights, stations and neighborhoods of a map, which are on it before all others when someone zooms out.

How much people read about a place says how well known it is (QRank, see pictures.py). On each zoom level the best known
places come first, and a place is only there when no better known one is close to it. So a city shows a few of its many
sights, and the country around it shows its castle. Sights, stations with airports, and neighborhoods are each compared with
their own sort, because people read less about a station than about a sight, and everyone who travels needs it.
"""
import collections
import contextlib
import json
import math
import os
import sqlite3

import pictures

ZOOMS = (10, 11, 12)  # From 13 on, the app goes by the kinds of places
TRAVEL = {"station", "airport"}
NAMES = {"place:suburb": 4, "place:quarter": 5, "place:neighbourhood": 6, "place:square": 7}  # In the layer "place", with the ranks of process.lua. The app draws no sign for them
ELSEWHERE = {"water", "river", "canal", "coast", "peak"}  # Other layers have their names
SORTS = [  # About how many points on the screen are between two of each sort, and how often people read about one that is there from each zoom, at least
    (110, {10: 30_000, 11: 10_000, 12: 4_000}, lambda kind: kind in TRAVEL),
    (64, {10: 15_000, 11: 5_000, 12: 3_000}, lambda kind: pictures.is_sight(kind) and kind not in ELSEWHERE and (kind in NAMES or not kind.startswith("place:"))),
    (110, {11: 15_000, 12: 5_000}, lambda kind: kind in NAMES and not pictures.is_sight(kind)),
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


def is_main(kind, claims):
    """Whether an entry with these claims (see pictures.py) can be a main place. People also read about organizations, which
    aren't sights, like a brewery or a broadcaster at their offices. Those mostly have no coordinates of their own."""
    if kind in TRAVEL:
        return METRO not in claims or bool(STATIONS & claims)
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
            own, signs = (degrees(p, zoom, lat) for p in (max(SIGNS, points / math.sqrt(1 + math.log10(views[id] / least))), SIGNS))
            wide, sign = math.cos(math.radians(lat)), kind not in NAMES
            rows, columns = (range(math.floor((at - d) / CELL), math.floor((at + d) / CELL) + 1) for at, d in ((lat, own), (lon, own / wide)))
            near = (near for row in rows for column in columns for near in there[row, column])
            if all(math.hypot(lat - y, (lon - x) * wide) > (own if sort == sort_of[id] else signs if sign and signed else -1) for y, x, sort, signed in near):
                out[id] = zoom
                there[math.floor(lat / CELL), math.floor(lon / CELL)].append((lat, lon, sort_of[id], sign))
    return out


def find(path, metro=(), views=None, store=None):
    """The main places of a map, from its places.sqlite: the ID in OpenStreetMap, name, kind, latitude and longitude of each,
    `from` which zoom it's there, and how well `known` it is, ten times the logarithm of how often people read about it.
    The stations in `metro` have no trains, and are never main ones."""
    with contextlib.closing(sqlite3.connect(path)) as db:
        places = {id: row for id, *row in db.execute("SELECT a.wikidata, p.osm, p.name, p.kind, p.lat, p.lon FROM article a JOIN place p ON p.id=a.place WHERE p.osm<>'' AND p.name<>''")}
    if views is None:
        views = pictures.read_ranks(places.keys(), pictures.ranks())
    with pictures.store(store or pictures.STORE) as db:
        kinds = {id: p[2] for id, p in places.items()}
        claims = {id: known for id, (known, _) in pictures.known(db, kinds).items()}
        wrong = pictures.not_about(db, kinds) | {id for id, kind in kinds.items() if (not is_main(kind, claims[id]) if id in claims else kind in pictures.OFFICES)}
    chosen = choose({id: p[2:] for id, p in places.items() if id not in wrong and p[0] not in metro}, views)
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
    """For process.lua, which leaves these places to the files."""
    return "MAIN={" + ",".join(f'["{osm}"]=true' for osm in sorted(m["osm"] for m in mains)) + "}\n"
