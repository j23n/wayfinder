#!/usr/bin/env python3
"""The roads that cross a region's border into another region, for trips that go on in the next map.

The app finds a way to one of these points in one map, and goes on from there in the next. Each map has the roads for
about 3 km past its border, so a point on the border is on the same road in both, also when they are from different days.

- `find` lists the points, from the roads in OpenStreetMap that were cut for the region.
- `minutes` has Valhalla work out how long a car takes from each main road that comes in to each that goes out. So the
  app can plan a long drive through maps without searching in each, and name those that aren't downloaded.

All points are in `places.sqlite`, and the main roads' also in the manifest, so the list of all maps has those.
"""
import base64
import concurrent.futures
import json
import math
import multiprocessing
import os

# The most important first. The app knows them by their place here
ROADS = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service", "track", "cycleway", "path", "ferry"]
SAME = {"motorway_link": "motorway", "trunk_link": "trunk", "primary_link": "primary", "secondary_link": "secondary", "tertiary_link": "tertiary", "road": "unclassified",
        "footway": "path", "pedestrian": "path", "bridleway": "path", "steps": "path"}
MAIN = 3  # The first ones, where long drives go
BOTH, OUT, IN = 0, 1, 2  # Which way a car may cross


def road(tags):
    """A way's place in ROADS and which way a car goes along it: 0 for both, 1 as it's drawn, -1 the other way. None when nobody can use it."""
    kind = tags.get("highway")
    kind = SAME.get(kind, kind) if kind else "ferry" if tags.get("route") == "ferry" else None
    if kind not in ROADS or tags.get("access") in ("no", "private") and not any(tags.get(k) in ("yes", "designated", "permissive") for k in ("foot", "bicycle", "motor_vehicle", "vehicle")):
        return None
    way = tags.get("oneway")
    return ROADS.index(kind), -1 if way == "-1" else 1 if way in ("yes", "1", "true") or kind == "motorway" and way != "no" else 0


def find(osm, area, every):
    """The points, as the region's ID behind the border, the road's place in ROADS, which way cars go, the latitude and the longitude."""
    import numpy as np
    import osmium
    import shapely
    border = area.get("border")
    if border is None:
        return []
    others = [r for r in every if r["id"] != area["id"] and r.get("border") is not None and r["border"].distance(border) < 0.001]
    roads, sizes, points = [], [], []
    for w in osmium.FileProcessor(osm, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(osmium.filter.EntityFilter(osmium.osm.WAY)).with_filter(osmium.filter.KeyFilter("highway", "route")):
        found = road(w.tags)
        if found:
            at = [(n.lon, n.lat) for n in w.nodes if n.location.valid()]
            roads.append(found)
            sizes.append(len(at))
            points.extend(at)
    if not points:
        return []
    points, ends = np.array(points), np.cumsum(sizes)
    # The region that each point of a road is in: 0 is this one, and -1 none
    where = np.full(len(points), -1)
    for i, r in enumerate([area, *others]):
        shapely.prepare(r["border"])
        where[shapely.contains_xy(r["border"], points[:, 0], points[:, 1])] = i
    edge, out = border.boundary, []
    shapely.prepare(edge)
    start = np.concatenate([[0], ends[:-1]])
    mixed = np.add.reduceat(where != 0, start) * (np.add.reduceat(where == 0, start) > 0)
    for i in np.flatnonzero(mixed):
        kind, way = roads[i]
        here, line = where[start[i]:ends[i]], points[start[i]:ends[i]]
        known = np.flatnonzero(here >= 0)
        for a, b in zip(known, known[1:]):
            if (here[a] == 0) == (here[b] == 0):
                continue
            goes_out = here[a] == 0
            meets = shapely.intersection(shapely.LineString(line[a:b + 1]), edge)
            meets = shapely.get_coordinates(meets)
            if len(meets):
                lon, lat = meets[0 if goes_out else -1]
                out.append((others[(here[b] if goes_out else here[a]) - 1]["id"], kind, BOTH if way == 0 else OUT if (way == 1) == goes_out else IN, round(float(lat), 6), round(float(lon), 6)))
    return sorted(set(out))


def main(points, apart=500):
    """The main roads' points, for the manifest. Where a road goes back and forth across the border, one of its points is enough."""
    found = []
    for p in points:
        if p[1] < MAIN and not any(q[:3] == p[:3] and abs(q[3] - p[3]) * 111_200 < apart and math.hypot((q[3] - p[3]) * 111_200, (q[4] - p[4]) * 111_200 * math.cos(math.radians(p[3]))) < apart for q in found):
            found.append(p)
    return found


def minutes(tar, points):
    """How many minutes a car takes from each of the points to each other one, as one byte each, row by row. 255 is no way."""
    if not points:
        return b""
    # Valhalla mixes up two maps that one process opens at the same time, so each gets a process of its own
    with concurrent.futures.ProcessPoolExecutor(1, multiprocessing.get_context("spawn")) as pool:
        return pool.submit(driven, tar, points).result()


def driven(tar, points):
    import valhalla
    from valhalla.config import get_config
    config = get_config(tile_extract=tar, tile_dir=os.path.dirname(tar), verbose=False)
    for part in ("tile_dir", "traffic_extract"):
        config["mjolnir"].pop(part, None)
    config["mjolnir"]["logging"] = {"type": ""}
    config["loki"]["use_connectivity"] = False
    config["service_limits"]["auto"].update(max_matrix_distance=5_000_000, max_matrix_location_pairs=1_000_000)
    actor = valhalla.Actor(config)
    come, go = ([i for i, p in enumerate(points) if p[2] != way] for way in (OUT, IN))
    out = bytearray([255]) * len(points) ** 2
    at = lambda rows: [{"lat": points[i][3], "lon": points[i][4]} for i in rows]
    # A point that has no road near it in the map makes Valhalla refuse the whole question, and then each goes alone
    def ask(sources, targets):
        if not sources or not targets:
            return
        try:
            answer = actor.matrix({"sources": at(sources), "targets": at(targets), "costing": "auto", "verbose": False})
        except RuntimeError:
            if len(sources) > 1:
                half = len(sources) // 2
                ask(sources[:half], targets), ask(sources[half:], targets)
            elif len(targets) > 1:
                half = len(targets) // 2
                ask(sources, targets[:half]), ask(sources, targets[half:])
            return
        answer = answer if isinstance(answer, dict) else json.loads(answer)
        for i, row in zip(sources, answer["sources_to_targets"]["durations"]):
            for j, seconds in zip(targets, row):
                if seconds is not None:
                    out[i * len(points) + j] = min(254, round(seconds / 60))
    ask(come, go)
    return bytes(out)


def save(points, places):
    """Writes the points into the map's file of places, where the app reads those of the maps that it has."""
    import sqlite3
    db = sqlite3.connect(places)
    with db:
        db.execute("DROP TABLE IF EXISTS crossing")
        db.execute("CREATE TABLE crossing(region TEXT NOT NULL, road INTEGER NOT NULL, way INTEGER NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL)")
        db.executemany("INSERT INTO crossing VALUES(?,?,?,?,?)", points)
    db.close()


def summary(points, tar):
    """The part of the manifest: the main roads' points, and the minutes between them."""
    points = main(points)
    return {"points": points, "minutes": base64.b64encode(minutes(tar, points)).decode()}
