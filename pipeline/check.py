#!/usr/bin/env python3
"""Compares a new map with the one that is published, and says what looks broken.

    pipeline/check.py rome                         Maps/rome or TestMaps/rome with the published one
    pipeline/check.py rome --new a --old b         any two folders of maps

It ends with an error when something must be looked at before the map is published. OpenStreetMap changes little from
one build to the next: of 19,558 updates of CoMaps' maps, 60 shrank by more than 5% or grew by more than 15%.

- The parts, their sizes, the places of each kind, the drawn tiles and the squares of the roads.
- 60 trips between the area's towns, on foot, by bike and by car. Needs `pip install pyvalhalla`.
- The main roads at the border, which a neighbor that was built in the same run must have too: `borders`, for release.py.
- In the app's own code, `packcheck` in the Kit: whether it opens the map, trips by public transport, departures and searches,
  the stops in OpenStreetMap that nothing leaves from, and departures picked from the operators' files.

What didn't change isn't checked again. So a map with only a new timetable needs no Valhalla.
"""
import argparse
import collections
import concurrent.futures
import datetime
import filecmp
import gzip
import hashlib
import json
import math
import multiprocessing
import os
import random
import re
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import urllib.parse
import urllib.request
from zoneinfo import ZoneInfo

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIST = "https://github.com/j23n/wayfinder/releases/download/maps/maps.json"
FILES = {"map": "map.mbtiles", "directions": "routing.tar", "places": "places.sqlite", "trails": "trails.sqlite", "railways": "railways.sqlite", "timetable": "timetable", "articles": "articles.sqlite"}
NAMES = {"map": "the drawn map", "directions": "the directions", "places": "the places", "trails": "the trails", "railways": "the metro, tram, train and boat lines", "timetable": "the timetable", "articles": "the articles"}
SHRINK, GROW = 0.95, 1.15
CONTOUR = 0.04  # Of the bytes of its contour lines that a map has to keep. Thinner ones took 40% off, and the lines under the sea are gone: a flat coast such as East Frisia's keeps 8%
TRIPS = 60
ODD = 0.03  # Of a map's articles in one language, with the same sign of a broken text. Usually it's less than 1%
TWICE = 0.05  # Of the departures at some stops. Two buses to one place can really leave in the same minute
ONCE = 50  # Stops to look for doubles at
SIGNS = 400  # Stops to collect the signs of trams and metros at
SAME_PLACE = 100  # Meters between a road's points on a border in two maps
UNLIKE_ONE = 0.7  # Of what one file has by one kind on one weekday
UNLIKE_TRAINS = 0.3  # Of the trains in all files together. Five files have Trenitalia's, and some are a few weeks old
UNLIKE = 0.15  # The same for all files together. Two versions of a timetable differ a little


# The published map

def list_of(source=LIST, kind="maps"):
    """The published maps, or "networks". None are when there is no list yet."""
    try:
        with urllib.request.urlopen(source) as r:
            return json.load(r).get(kind, [])
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
    except urllib.error.URLError as e:
        if not isinstance(e.reason, FileNotFoundError):
            raise
    return []


def published(area, folder, cache, source=LIST, only=None, kind="maps"):
    """Downloads the published map of an area into a folder. Files that the cache has aren't downloaded again.
    None when the area has no map yet. `only` names the files to get, when not all are needed."""
    found = [m for m in list_of(source, kind) if m["info"]["id"] == area]
    if not found:
        return None
    os.makedirs(cache, exist_ok=True)
    shutil.rmtree(folder, ignore_errors=True)
    for f in max(found, key=lambda m: m["info"]["format"])["files"]:
        packed, path = os.path.join(cache, f["sha256"] + ".gz"), os.path.normpath(os.path.join(folder, f["path"]))
        if only and f["path"] not in only:
            continue
        if not path.startswith(os.path.normpath(folder) + os.sep):
            raise ValueError(f"the list of maps names {f['path']}")
        if not os.path.exists(packed):
            sha = hashlib.sha256()
            with urllib.request.urlopen(f["url"]) as a, open(packed + ".part", "wb") as b:
                for piece in iter(lambda: a.read(1 << 20), b""):
                    sha.update(piece)
                    b.write(piece)
            if sha.hexdigest() != f["sha256"]:
                raise ValueError(f"{f['path']} didn't arrive whole")
            os.rename(packed + ".part", packed)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if f.get("isFolder"):
            with tarfile.open(packed) as t:
                for m in t:
                    target = os.path.normpath(os.path.join(path, m.name))
                    if not m.isfile() or not target.startswith(path + os.sep):
                        raise ValueError(f"{f['path']} of the published map has {m.name}")
                    os.makedirs(os.path.dirname(target), exist_ok=True)
                    with open(target, "wb") as b:
                        shutil.copyfileobj(t.extractfile(m), b, 1 << 20)
            continue
        with gzip.open(packed) as a, open(path, "wb") as b:
            shutil.copyfileobj(a, b, 1 << 20)
    return folder


# The parts

def same(a, b):
    """Whether two files or folders have the same content."""
    if os.path.isfile(a) or os.path.isfile(b):
        return os.path.isfile(a) and os.path.isfile(b) and filecmp.cmp(a, b, shallow=False)
    names = [sorted(os.path.relpath(os.path.join(d, f), x) for d, _, fs in os.walk(x) for f in fs) for x in (a, b)]
    return names[0] == names[1] and all(filecmp.cmp(os.path.join(a, n), os.path.join(b, n), shallow=False) for n in names[0])


def rows(path, query, values=()):
    db = sqlite3.connect(f"file:{urllib.parse.quote(path)}?mode=ro", uri=True)
    try:
        return db.execute(query, values).fetchall()
    finally:
        db.close()


def compare_places(new, old):
    query = "SELECT kind, count(*) FROM place GROUP BY kind"
    a, b, found = dict(rows(old, query)), dict(rows(new, query)), []
    # A place that has a kind now which the published map doesn't know isn't lost
    were = dict(rows(old, "SELECT osm, kind FROM place WHERE osm != ''"))
    moved = collections.Counter(were.get(osm) for osm, kind in rows(new, "SELECT osm, kind FROM place WHERE osm != ''") if kind not in a)
    for kind, n in sorted(a.items()):
        m = b.get(kind, 0) + moved[kind]
        if (n >= 50 and m < 0.9 * n) or (n >= 10 and m < 0.5 * n):
            found.append(f"{m:,} places of the kind {kind}, and {n:,} before")
    return found


def without_pictures(path):
    """The size of the articles' file without its pictures. They come later than the articles, and then take the most room."""
    has = rows(path, "SELECT 1 FROM sqlite_master WHERE name='picture'")
    return os.path.getsize(path) - (int(rows(path, "SELECT total(length(data)) FROM picture")[0][0]) if has else 0)


def not_about(places):
    """The entries that pictures.py takes the articles away from, because they aren't about the place that names them."""
    import data
    import pictures
    path = data.at("pictures.sqlite")
    if not os.path.exists(places) or not os.path.exists(path):
        return set()
    with pictures.store(path) as db:
        return pictures.not_about(db, pictures.places_of(places))


def compare_articles(new, old):
    def count(path, without=()):
        return collections.Counter(lang for lang, id in rows(path, "SELECT lang, wikidata FROM article") if id not in without)

    a, b = count(old), count(new)
    fewer = lambda: [lang for lang, n in sorted(a.items()) if n >= 10 and b[lang] < 0.9 * n]
    if fewer():  # A person whom a street is named after isn't missed
        a = count(old, not_about(os.path.join(os.path.dirname(new), FILES["places"])))
    found = [f"{b[lang]:,} articles in {lang}, and {a[lang]:,} before" for lang in fewer()]
    # Older maps have no pictures
    a, b = (rows(f, "SELECT count(*) FROM picture")[0][0] if rows(f, "SELECT 1 FROM sqlite_master WHERE name='picture'") else 0 for f in (old, new))
    return found + ([f"{b:,} pictures, and {a:,} before"] if a >= 10 and b < 0.8 * a else [])


def read_articles(new):
    """Whether many articles look broken. That is how a change in Wikimedia's format or a new language shows."""
    import articles
    problems, notes = [], []
    for lang, (count, found) in articles.doubts(new).items():
        for sign, titles in sorted(found.items()):
            text = f"{len(titles):,} of {count:,} articles in {lang} have {sign}, such as {', '.join(titles[:3])}"
            (problems if len(titles) > max(3, ODD * count) else notes).append(text)
    return problems, notes


def compare_trails(new, old):
    query = "SELECT kind, count(*) FROM trail GROUP BY kind"
    a, b = dict(rows(old, query)), dict(rows(new, query))
    return [f"{b.get(kind, 0):,} trails of the kind {kind}, and {n:,} before" for kind, n in sorted(a.items())
            if (n >= 50 and b.get(kind, 0) < 0.9 * n) or (n >= 10 and b.get(kind, 0) < 0.5 * n)]


def compare_railways(new, old):
    query = "SELECT mode, count(*) FROM line GROUP BY mode"
    a, b = dict(rows(old, query)), dict(rows(new, query))
    return [f"{b.get(mode, 0)} {mode} lines, and {n} before" for mode, n in sorted(a.items()) if b.get(mode, 0) < 0.8 * n]


def fields(data):
    """The fields of a message in a vector tile, as their numbers and values. Only those with a length have a value."""
    def number(i):
        value = shift = 0
        while True:
            value, shift, i = value | (data[i] & 127) << shift, shift + 7, i + 1
            if data[i - 1] < 128:
                return value, i
    i = 0
    while i < len(data):
        key, i = number(i)
        if key & 7 == 2:
            size, i = number(i)
            yield key >> 3, data[i:i + size]
            i += size
        else:
            _, i = number(i) if key & 7 == 0 else (0, i + (4 if key & 7 == 5 else 8))


def drawn(path):
    """The bytes of a drawn map's contour lines, and of all the rest. Lines are drawn from heights and not from OpenStreetMap, so
    thinner ones are no loss, and they would hide that something else is."""
    lines = rest = 0
    for data, in rows(path, "SELECT tile_data FROM tiles"):
        data = gzip.decompress(data) if data[:2] == b"\x1f\x8b" else data
        for layer in (value for n, value in fields(data) if n == 3):
            if next(value for n, value in fields(layer) if n == 1) == b"contour":
                lines += len(layer)
            else:
                rest += len(layer)
    return lines, rest


def compare_tiles(new, old):
    query, found = "SELECT zoom_level, count(*) FROM tiles GROUP BY zoom_level", []
    a, b = dict(rows(old, query)), dict(rows(new, query))
    for zoom, n in sorted(a.items()):
        if b.get(zoom, 0) < 0.98 * n:
            found.append(f"{b.get(zoom, 0):,} drawn tiles at zoom {zoom}, and {n:,} before")
    (lines, rest), (lines_before, rest_before) = drawn(new), drawn(old)
    if rest_before and not SHRINK <= rest / rest_before <= GROW:
        found.append(f"{rest / 1e6:.1f} MB in the drawn map besides the contour lines, and {rest_before / 1e6:.1f} MB before")
    if lines < CONTOUR * lines_before:
        found.append(f"{lines / 1e6:.1f} MB of contour lines, and {lines_before / 1e6:.1f} MB before")
    return found


def compare_squares(new, old):
    """Trips miss the loss of a remote square of roads, so all of them are compared."""
    def squares(path):
        with tarfile.open(path) as t:
            return {m.name: m.size for m in t if m.isfile()}
    a, b = squares(old), squares(new)
    lost = [n for n in a if n not in b]
    small = [n for n, size in a.items() if n in b and size > 100_000 and b[n] < size / 2]
    return ([f"{len(lost)} of {len(a)} squares of roads are gone, such as {lost[0]}"] if lost else []) + \
        ([f"{len(small)} squares of roads lost more than half, such as {small[0]}"] if small else [])


# Trips

def towns(folder, count=40):
    """The middle of the area's largest towns and villages, away from the edge."""
    w, s, e, n = json.load(open(os.path.join(folder, "manifest.json")))["bbox"]
    return rows(os.path.join(folder, "places.sqlite"), f"""SELECT name, lat, lon FROM place
        WHERE kind IN ('place:city', 'place:town', 'place:village', 'place:suburb', 'place:hamlet')
        AND lat BETWEEN {s + 0.02} AND {n - 0.02} AND lon BETWEEN {w + 0.02} AND {e - 0.02} ORDER BY weight DESC, id LIMIT {count}""")


def pairs(places, count=TRIPS):
    return [random.Random(i).sample(places, 2) for i in range(count)] if len(places) > 1 else []


def drive(tar, trips):
    """The minutes of each trip, on foot, by bike and by car. None where there is no way."""
    # Valhalla mixes up two maps that one process opens at the same time, so each gets a process of its own
    with concurrent.futures.ProcessPoolExecutor(1, multiprocessing.get_context("spawn")) as pool:
        return pool.submit(driven, tar, trips).result()


def driven(tar, trips):
    import valhalla
    from valhalla.config import get_config
    config = get_config(tile_extract=tar, tile_dir=os.path.dirname(tar), verbose=False)
    config["mjolnir"].pop("tile_dir", None)
    config["mjolnir"].pop("traffic_extract", None)
    config["mjolnir"]["logging"] = {"type": ""}
    config["loki"]["use_connectivity"] = False
    actor, found = valhalla.Actor(config), {}
    for way in ("pedestrian", "bicycle", "auto"):
        found[way] = []
        for (_, a, b), (_, c, d) in trips:
            found[way].append(None)
            # Like the app, which drives to another street where a car can't reach the closest one
            for more in ({}, {"radius": 100}, {"radius": 200}) if way == "auto" else ({},):
                try:
                    r = actor.route({"locations": [{"lat": a, "lon": b, **more}, {"lat": c, "lon": d, **more}], "costing": way})
                    found[way][-1] = (r if isinstance(r, dict) else json.loads(r))["trip"]["summary"]["time"] / 60
                    break
                except RuntimeError:
                    pass
    return found


def compare_roads(new, old, trips):
    a, b, found = drive(old, trips), drive(new, trips), []
    for way, name in (("pedestrian", "on foot"), ("bicycle", "by bike"), ("auto", "by car")):
        both = list(zip(a[way], b[way]))
        lost = sum(x is not None and y is None for x, y in both)
        other = sum(x is not None and y is not None and abs(y / x - 1) > 0.1 for x, y in both)
        if lost > 1 or other > len(both) / 10:
            found.append(f"of {len(both)} test trips {name}, {lost} have no way any more and {other} take a different time")
    return found


# The app's own code

def packcheck():
    """Builds the Kit's packcheck, or takes the one that PACKCHECK names."""
    if os.environ.get("PACKCHECK"):
        return os.environ["PACKCHECK"]
    build = ["swift", "build", "-c", "release", "--package-path", os.path.join(ROOT, "Kit"), "--product", "packcheck"]
    subprocess.run(build, check=True, stdout=subprocess.DEVNULL)
    return os.path.join(subprocess.run(build + ["--show-bin-path"], check=True, capture_output=True, text=True).stdout.strip(), "packcheck")


def ask(tool, folder, questions):
    r = subprocess.run([tool, folder], input=json.dumps(questions), capture_output=True, text=True)
    if r.returncode:
        raise ValueError((r.stderr.strip() or f"packcheck ended with {r.returncode}").splitlines()[-1])
    return json.loads(r.stdout)


def times(zone, today):
    """The mornings of the next Tuesday and Sunday, and of a Tuesday in three weeks."""
    at = lambda day, hour: datetime.datetime(day.year, day.month, day.day, hour, tzinfo=ZoneInfo(zone)).timestamp()
    day = lambda weekday, after: after + datetime.timedelta(days=(weekday - after.weekday()) % 7 or 7)
    tuesday = day(1, today)
    return [at(tuesday, 8), at(day(6, today), 10), at(tuesday + datetime.timedelta(days=21), 8)]


def stops(folder):
    """Every stop in OpenStreetMap, with the meters to look for a departure around it."""
    return [(a, b, 400 if kind == "station" else 150) for kind, a, b in
            rows(os.path.join(folder, "places.sqlite"), "SELECT kind, lat, lon FROM place WHERE kind IN ('bus_stop', 'station') ORDER BY id")]


def unserved(all_stops, served, folder):
    """The part of the stops that nothing leaves from, and the towns where that's half of them."""
    found = []
    for name, lat, lon in rows(os.path.join(folder, "places.sqlite"), "SELECT name, lat, lon FROM place WHERE kind IN ('place:city', 'place:town') ORDER BY weight DESC, id"):
        k = math.cos(math.radians(lat))
        near = [ok for (a, b, _), ok in zip(all_stops, served) if abs(a - lat) < 0.02 and abs(b - lon) * k < 0.02]
        if len(near) >= 8 and sum(near) <= len(near) / 2:
            found.append(name)
    return 1 - sum(served) / max(1, len(served)), found


def unlike(like, found, zone):
    """The kinds of transport that are missing on some weekday, or have another name, though an operator's file has them.
    It takes less of all files together to be a problem than of a single one, which may be a small or an old one."""
    count = collections.defaultdict(lambda: [0, 0, None])
    for (lat, lon, time, mode, feed), ok in zip(like, found):
        for whose in ("", feed):
            c = count[whose, mode, datetime.datetime.fromtimestamp(time, zone).strftime("%A")]
            c[0] += 1
            if not ok:
                c[1] += 1
                c[2] = c[2] or f"at {lat:.4f}, {lon:.4f} ({feed})"
    names = ["buses", "trams", "metros", "funiculars", "trains", "ferries"]
    return [f"public transport: of {n} departures of {names[mode]} on a {day} in {whose or 'all files'}, {lost} have none like them in the map, such as {where}"
            for (whose, mode, day), (n, lost, where) in count.items() if n >= 10 and lost > (UNLIKE_ONE if whose else UNLIKE_TRAINS if mode == 4 else UNLIKE) * n]


def signed(folder, *modes):
    """The IDs of the map's lines with a sign, and the signs. The file is empty for a map without lines that only gets a new timetable."""
    path = os.path.join(folder, FILES["railways"])
    return rows(path, f"SELECT id, ref FROM line WHERE mode IN ({', '.join('?' * len(modes))}) AND ref != '' ORDER BY id", modes) if os.path.exists(path) and os.path.getsize(path) else []


def unknown(signs, known):
    """Those signs of the timetable's trams and metros that no line of the map has. Naples' metro 1 is L1 in its timetable."""
    plain = lambda sign: re.sub(r"[\s.-]", "", sign).lower()
    known = {plain(x) for x in known}
    return [x for x in signs if plain(x) not in known and re.sub(r"^[a-z](?=\d+$)", "", plain(x)) not in known]


def compare_app(new, old, tool, today, expected=(), like=()):
    """Asks the old and the new map the same. `expected` has departures from the operators' files, as transit.py picks them,
    and `like` some of every file, also of those that the map leaves out."""
    info = json.load(open(os.path.join(new, "manifest.json")))
    places = towns(old or new)
    stations = rows(os.path.join(old or new, "places.sqlite"), "SELECT lat, lon FROM place WHERE kind = 'station' ORDER BY weight DESC, id LIMIT 25")
    questions = {"times": times(info["timezone"], today), "trips": [[a, b, c, d] for (_, a, b), (_, c, d) in pairs(places)],
                 "stops": [list(x) for x in stations] + [[a, b] for _, a, b in places[:15]], "searches": [name for name, _, _ in places[:10]]}
    if info["timetables"]:
        morning = questions["times"][0]
        # After the last day of its first file, the app shows the times of earlier weeks
        end = lambda feeds: [x.get("repeated") or x["last"] for x in feeds]
        ends = end(x for x in info["timetables"] if not x.get("isMinor")) or end(info["timetables"])
        zone = ZoneInfo(info["timezone"])
        expected = [e for e in expected if datetime.datetime.fromtimestamp(e[2], zone).date().isoformat() <= min(ends)]
        questions.update(served=stops(new), hours=[morning - 2 * 3600, morning + 4 * 3600, morning + 8 * 3600], expected=[e[:3] for e in expected])
        like = [e for e in like if datetime.datetime.fromtimestamp(e[2], zone).date().isoformat() <= min(ends)]
        rails, at = signed(new, "subway", "tram"), rows(os.path.join(new, FILES["places"]), "SELECT lat, lon FROM place WHERE kind IN ('bus_stop', 'station') ORDER BY id")
        questions.update(rails=[id for id, _ in rails], signs=[list(x) for x in at[::max(1, math.ceil(len(at) / SIGNS))]])
        questions.update(like=[e[:4] for e in like], once=[e[:2] for e in like[::max(1, len(like) // ONCE)]])
    try:
        b = ask(tool, new, questions)
    except ValueError as e:
        return [str(e)], []
    problems, notes = [], []
    if not all(b["searches"]):
        problems.append(f"a search for {places[b['searches'].index(False)][0]} finds nothing")
    days = ["next Tuesday", "next Sunday", "a Tuesday in three weeks"]
    if info["timetables"] and not any(any(d.values()) for d in b["departures"]):
        problems.append("public transport: the main stops have no departures")
    if b.get("like"):
        problems += unlike(like, b["like"], ZoneInfo(info["timezone"]))
    if b.get("twice", 0) > max(5, TWICE * b["departed"]):
        problems.append(f"public transport: {b['twice']} of {b['departed']} departures at some stops are there twice, such as {b['again'][0]}")
    if b["expected"] and sum(b["expected"]) < 0.95 * len(expected):
        lost = [e for e, ok in zip(expected, b["expected"]) if not ok]
        problems.append(f"public transport: {len(lost)} of {len(expected)} departures from the operators' files are missing, such as {lost[0][3]} from {lost[0][4]} at {datetime.datetime.fromtimestamp(lost[0][2], ZoneInfo(info['timezone'])):%Y-%m-%d %H:%M}")
    elif b["expected"]:
        notes.append(f"{sum(b['expected'])} of {len(expected)} departures from the operators' files are in the timetable")
    if b["served"]:
        part, where = unserved(questions["served"], b["served"], new)
        notes.append(f"{part:.0%} of the stops in OpenStreetMap have no timetable" + (f", and most of those in {', '.join(where[:12])}{f' and {len(where) - 12} more towns' if len(where) > 12 else ''}" if where else ""))
    untimed = []
    if b.get("rails"):
        untimed = [sign for (_, sign), ok in zip(rails, b["rails"]) if not ok]
        if untimed:
            notes.append(f"{len(untimed)} of {len(rails)} metro and tram lines have no times next week: {', '.join(untimed[:12])}")
    if b.get("signs"):
        # Stuttgart's U1 is light rail in OpenStreetMap, which the map draws as a train
        odd = unknown(b["signs"], [sign for _, sign in rails + signed(new, "train")])
        if len(odd) > max(10, len(b["signs"]) / 2):
            problems.append(f"public transport: the map knows no metro or tram called {', '.join(odd[:5])} and {len(odd) - 5} more of the timetable's {len(b['signs'])}. They may be buses")
    try:
        a = ask(tool, old, questions) if old else None
    except ValueError as e:
        notes.append(f"the published map can't be compared in the app's code: {e}")
        a = None
    if not a or not a["departures"]:
        return problems, notes
    if not b["departures"]:
        return problems + ["public transport: the timetable is gone"], notes
    if b["served"] and a["served"]:
        before, there = unserved(questions["served"], a["served"], new)
        lost = [t for t in where if t not in there]
        if part > before + 0.03 or lost:
            problems.append(f"public transport: {part:.0%} of the stops have no timetable, and {before:.0%} before" + (f". Most in {', '.join(lost[:5])} lost theirs" if lost else ""))
    if a.get("rails"):
        lost = [sign for (_, sign), had, ok in zip(rails, a["rails"], b["rails"]) if had and not ok]
        if len(lost) > max(2, 0.1 * sum(a["rails"])):
            problems.append(f"public transport: {len(lost)} of {sum(a['rails'])} metro and tram lines have no times next week any more, such as {', '.join(lost[:5])}")
    n = len(questions["trips"])
    for i, day in enumerate(days):
        for mode, count in sorted(a["departures"][i].items()):
            if count >= 5 and b["departures"][i].get(mode, 0) < 0.6 * count:
                problems.append(f"public transport: {b['departures'][i].get(mode, 0)} departures by {mode} on {day}, and {count} before")
        both = list(zip(a["trips"][i * n:(i + 1) * n], b["trips"][i * n:(i + 1) * n]))
        lost, had = sum(x is not None and y is None for x, y in both), sum(x is not None for x, _ in both)
        slow = sum(x is not None and y is not None and y > 1.5 * x + 15 for x, y in both)
        if lost + slow > max(2, had / 10):
            problems.append(f"public transport: of {had} test trips on {day}, {lost} have no connection any more and {slow} take much longer")
    return problems, notes


# All of it

def first_roads(new):
    """Without an older map to compare with, most trips need a way. The few without one are worth knowing."""
    problems, notes, trips = [], [], pairs(towns(new))
    if not trips:
        return problems, notes
    for way, minutes in drive(os.path.join(new, FILES["directions"]), trips).items():
        lost = [f"{a[0]} to {b[0]}" for (a, b), m in zip(trips, minutes) if m is None]
        if lost:  # Islands have some
            (problems if len(lost) > 0.25 * len(trips) else notes).append(f"{len(lost)} of {len(trips)} test trips have no way for a {way}, such as {', '.join(lost[:3])}")
    return problems, notes


def borders(info, others):
    """The main roads that only one of two neighbors has at their border, so that long drives end there. `info` is a map's
    manifest, and `others` has those of other maps by their ID, all from the same days."""
    import crossings
    main, found = {crossings.ROADS.index(r) for r in crossings.MAIN - {"ferry"}}, []  # Two maps may cut a ferry's way apart at sea
    points = lambda a, b: [p for p in (a.get("crossings") or {}).get("points", []) if p[0] == b["id"] and p[1] in main]
    apart = lambda p, q: math.hypot(p[3] - q[3], (p[4] - q[4]) * math.cos(math.radians(p[3]))) * 111_200
    for id, other in others.items():
        if id == info["id"]:
            continue
        mine, theirs = points(info, other), points(other, info)
        for a, b, here, there in ((mine, theirs, info, other), (theirs, mine, other, info)):
            lost = [p for p in a if not any(apart(p, q) < SAME_PLACE for q in b)]
            if lost:
                found.append(f"{len(lost)} main road{'s' if len(lost) > 1 else ''} from {here['name']} into {there['name']} {'are' if len(lost) > 1 else 'is'} only in {here['name']}'s map, such as the {crossings.ROADS[lost[0][1]]} at {lost[0][3]:.5f}, {lost[0][4]:.5f}")
    return found


def check(new, old, tool=None, today=None, expected=(), like=()):
    """What must be looked at before the new map is published, and what is only worth knowing. `old` may be None."""
    today = today or datetime.date.today()
    problems, notes = [], []
    info = json.load(open(os.path.join(new, "manifest.json")))
    before = json.load(open(os.path.join(old, "manifest.json"))) if old else None
    path = lambda folder, part: os.path.join(folder, FILES[part])
    # Older maps have no trails, no railways and no articles
    has = {"timetable": lambda i: i["timetables"], "trails": lambda i: "trails" in i["sizes"], "railways": lambda i: "railways" in i["sizes"], "articles": lambda i: "articles" in i["sizes"]}
    parts = [p for p in FILES if p not in has or has[p](info) or (before and has[p](before))]
    missing = [p for p in parts if not os.path.exists(path(new, p))]
    if missing:
        return [f"{NAMES[p]}: missing" for p in missing], []
    for t in info["timetables"]:
        left = (datetime.date.fromisoformat(t["last"]) - today).days
        if left < 14:
            notes.append(f"{t['name']}'s timetable {'ended' if left < 0 else 'ends'} on {t['last']}")
    ages = [x.get("timetables_from", "") if x else "" for x in (info, before)]
    if ages[0] < ages[1]:
        problems.append(f"its timetable is from {ages[0] or 'before'}, and the published one from {ages[1]}. Build it again with --only timetable")
    if before and before["bbox"] != info["bbox"]:
        notes.append("the area's box changed, so its size and places aren't compared")
        old_parts = []
    else:
        old_parts = [p for p in parts if before and os.path.exists(path(old, p)) and not same(path(new, p), path(old, p))]
    if "articles" in parts and not (old and os.path.exists(path(old, "articles")) and same(path(new, "articles"), path(old, "articles"))):
        found = read_articles(path(new, "articles"))
        problems += found[0]
        notes += found[1]
    elif "directions" in info["sizes"] and "articles" not in info["sizes"]:
        notes.append("it has no articles")
    if not before and "directions" in info["sizes"]:
        found = first_roads(new)
        problems += found[0]
        notes += found[1]
    for p in old_parts:
        if p == "timetable":
            continue  # It gets smaller each day until the operators publish more
        a, b = (without_pictures(path(f, p)) if p == "articles" else os.path.getsize(path(f, p)) for f in (old, new))
        # A few lines take so little room that one more is a large part of it. And compare_tiles looks at the drawn map without its contour lines
        if p not in ("map", "railways") and not SHRINK <= b / a <= GROW:
            problems.append(f"{NAMES[p]}: {b / 1e6:.1f} MB, and {a / 1e6:.1f} MB before")
        try:
            problems += {"map": compare_tiles, "directions": compare_squares, "places": compare_places, "trails": compare_trails, "railways": compare_railways, "articles": compare_articles}[p](path(new, p), path(old, p))
            if p == "directions":
                problems += compare_roads(path(new, p), path(old, p), pairs(towns(old)))
        except (sqlite3.Error, tarfile.TarError) as e:
            problems.append(f"{NAMES[p]} can't be read: {e}")
    if old_parts or not before or before["bbox"] != info["bbox"]:
        more = compare_app(new, old, tool or packcheck(), today, expected, like)
        problems += more[0]
        notes += more[1]
    return problems, notes


def check_articles(new, old):
    """The same for a map with only new articles and pictures. Each folder has the manifest and the articles, if any."""
    path, before = os.path.join(new, FILES["articles"]), os.path.join(old, FILES["articles"])
    if not os.path.exists(path):
        return [f"{NAMES['articles']}: missing"], []
    problems, notes = read_articles(path)
    if os.path.exists(before):
        a, b = without_pictures(before), without_pictures(path)
        if not SHRINK <= b / a <= GROW:
            problems.append(f"{NAMES['articles']}: {b / 1e6:.1f} MB, and {a / 1e6:.1f} MB before")
        problems += compare_articles(path, before)
    return problems, notes


def report(name, problems, notes):
    print(f"{name}: " + ("fine" if not problems else f"{len(problems)} problem{'s' if len(problems) > 1 else ''}"), flush=True)
    for p in problems:
        print("  PROBLEM:", p, flush=True)
    for n in notes:
        print("  note:", n, flush=True)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("area")
    p.add_argument("--new", metavar="FOLDER", help="the new map, when it isn't in Maps or TestMaps")
    p.add_argument("--old", metavar="FOLDER", help="the map to compare with, when it isn't the published one")
    p.add_argument("--cache", default=os.path.join(ROOT, ".build/published"))
    a = p.parse_args()
    new = a.new or next((f for f in (os.path.join(ROOT, x, a.area) for x in ("Maps", "TestMaps")) if os.path.exists(os.path.join(f, "manifest.json"))), None)
    if not new:
        sys.exit(f"There is no map of {a.area}. Build it with pipeline/build.py first.")
    with tempfile.TemporaryDirectory() as work:
        old = a.old or published(a.area, os.path.join(work, a.area), a.cache)
        if not old:
            print("There is no published map of it yet, so there is nothing to compare with.")
        problems, notes = check(new, old)
    report(a.area, problems, notes)
    sys.exit(bool(problems))


if __name__ == "__main__":
    main()
