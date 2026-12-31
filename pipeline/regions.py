#!/usr/bin/env python3
"""The regions of the world that have a map of their own, in regions.geojson.

    pipeline/regions.py <folder>    works the borders out again from CoMaps' data/borders

Each region is one or more of CoMaps' (https://codeberg.org/comaps/comaps/src/branch/main/data/borders), which come
from OpenStreetMap. To add one, add a feature with an `id`, a `name`, the `country`, the `timezone` and the names of the
`borders`, and run this. It fills in the shape and `start`, the largest town. Neighbors share their borders, so that no
place is between two maps.
"""
import json
import os
import sqlite3
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = os.path.join(HERE, "regions.geojson")
TOWNS = os.path.join(os.path.dirname(HERE), "Kit/Sources/WayfinderKit/Resources/towns.sqlite")
STEP = 0.003  # How much a border may move, in degrees: about 300 m


def load():
    """Every region as an area that build.py can build, like those in areas.json, with its `border`."""
    from shapely.geometry import shape
    out = []
    for f in json.load(open(FILE))["features"]:
        border = shape(f["geometry"])
        out.append({**f["properties"], "border": border, "bbox": [round(v, 4) for v in border.bounds]})
    return out


def read(path):
    """One of CoMaps' borders: rings of points, and those whose name starts with ! are holes."""
    from shapely.geometry import Polygon
    from shapely.ops import unary_union
    land, holes, ring = [], [], None
    for line in open(path).read().splitlines()[1:]:
        words = line.split()
        if ring is None:
            if words and words[0] != "END":
                ring, kind = [], holes if words[0].startswith("!") else land
        elif words and words[0] == "END":
            kind.append(Polygon(ring).buffer(0))
            ring = None
        elif words:
            ring.append((float(words[0]), float(words[1])))
    return unary_union(land).difference(unary_union(holes))


def largest_town(border):
    from shapely import contains_xy, prepare
    prepare(border)
    w, s, e, n = border.bounds
    db = sqlite3.connect(TOWNS)
    for name, lat, lon in db.execute("SELECT name, lat / 1e4, lon / 1e4 FROM town WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ? ORDER BY id", (s * 1e4, n * 1e4, w * 1e4, e * 1e4)):
        if contains_xy(border, lon, lat):
            return {"name": name, "lat": lat, "lon": lon}


def main():
    from shapely import coverage_simplify, get_parts, make_valid, set_precision
    from shapely.geometry import MultiPolygon, mapping
    from shapely.ops import unary_union
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    features = json.load(open(FILE))["features"]
    borders = [unary_union([read(os.path.join(sys.argv[1], b + ".poly")) for b in f["properties"]["borders"]]) for f in features]
    for f, g in zip(features, coverage_simplify(borders, STEP)):
        # Four decimals are 10 m
        g = make_valid(set_precision(g, 0.0001))
        g = MultiPolygon([p for p in get_parts(g) if p.geom_type == "Polygon" and p.area > 1e-6])
        f["properties"]["start"] = largest_town(g)
        rounded = lambda c: [rounded(x) for x in c] if isinstance(c[0], (tuple, list)) else [round(v, 4) for v in c]
        f["geometry"] = {"type": "MultiPolygon", "coordinates": rounded(mapping(g)["coordinates"])}
    with open(FILE, "w") as out:
        lines = ",\n".join(json.dumps(f, ensure_ascii=False, separators=(",", ":")) for f in features)
        out.write('{"type":"FeatureCollection","features":[\n' + lines + "\n]}\n")
    print(f"{len(features)} regions, {os.path.getsize(FILE) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
