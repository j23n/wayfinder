#!/usr/bin/env python3
"""The regions of the world that have a map of their own, in regions.geojson.

    pipeline/regions.py <folder> <file>    works the borders out again from CoMaps' data/borders, and an OpenStreetMap file
                                           with the boundaries of all `provinces`

Each region is one or more of CoMaps' (https://codeberg.org/comaps/comaps/src/branch/main/data/borders), which come
from OpenStreetMap. To add one, add a feature with an `id`, a `name`, the `country`, the `timezone` and the names of the
`borders`, and run this. It fills in the shape and `start`, the largest town. Neighbors share their borders, so that no
place is between two maps.

A map should be about 100 MB to download. A larger region is split into parts, which have its name as their `region`, and
the app lists them together. divide.py proposes the parts. Where CoMaps has no smaller borders, `provinces` names a part's provinces by their codes in
ISO 3166-2, or Germany's districts as DE- and their official number. The osmium tool makes the file from a country's:
`osmium tags-filter italy.osm.pbf r/admin_level=6 -o <file>`, and `osmium merge` joins those of more countries.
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


def save(features):
    with open(FILE, "w") as out:
        lines = ",\n".join(json.dumps(f, ensure_ascii=False, separators=(",", ":")) for f in features)
        out.write('{"type":"FeatureCollection","features":[\n' + lines + "\n]}\n")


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


def code_of(tags):
    """A province's or a district's code, or None."""
    return tags.get("ISO3166-2") or ("DE-" + tags["de:amtlicher_gemeindeschluessel"] if "de:amtlicher_gemeindeschluessel" in tags else None)


def provinces(path, codes):
    """The shapes of some provinces in an OpenStreetMap file, by their codes."""
    import osmium
    from shapely import wkb
    found, geometry = {}, osmium.geom.WKBFactory()
    for o in osmium.FileProcessor(path).with_areas().with_filter(osmium.filter.EntityFilter(osmium.osm.AREA)):
        code = code_of(o.tags)
        if code in codes:
            found[code] = wkb.loads(geometry.create_multipolygon(o), hex=True)
    if codes - set(found):
        sys.exit(f"{path} has no {', '.join(sorted(codes - set(found)))}")
    return found


def parts(whole, pieces):
    """A region's shape cut into parts. What is in none of them, such as the sea, goes to the closest one."""
    from shapely import STRtree, coverage_union_all, get_coordinates, get_parts, points, unary_union, voronoi_polygons
    from shapely.geometry import MultiPoint
    pieces = [p.intersection(whole) for p in pieces]
    # Around each point on the parts' edges is the area that is closest to it
    near = {(round(x, 5), round(y, 5)): i for i, p in enumerate(pieces) for x, y in get_coordinates(p.simplify(0.01).segmentize(0.02))}
    places, mine = points(list(near)), list(near.values())
    cells = get_parts(voronoi_polygons(MultiPoint(places), extend_to=whole.buffer(1)))
    closest = [[] for _ in pieces]
    for cell, place in zip(*STRtree(places).query(cells, "contains")):
        closest[mine[place]].append(cells[cell])
    rest = whole.difference(unary_union(pieces))
    return [unary_union([p, coverage_union_all(some).intersection(rest)]) for p, some in zip(pieces, closest)]


def fitted(borders):
    """The same shapes with the same points where two touch. Where two overlap, the first one has it."""
    import numpy as np
    from shapely import STRtree, coverage_union_all, get_parts, polygonize, unary_union
    faces = get_parts(polygonize(get_parts(unary_union([b.boundary for b in borders], grid_size=1e-6))))
    owner = np.full(len(faces), len(borders))
    inside = [f.representative_point() for f in faces]
    at, which = STRtree(borders).query(inside, "within")
    np.minimum.at(owner, at, which)
    return [coverage_union_all(faces[owner == i]) for i in range(len(borders))]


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
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    features = json.load(open(FILE))["features"]
    borders = [unary_union([read(os.path.join(sys.argv[1], b + ".poly")) for b in f["properties"]["borders"]]) for f in features]
    codes = provinces(sys.argv[2], {c for f in features for c in f["properties"].get("provinces", [])})
    for whole in {tuple(f["properties"]["borders"]) for f in features if "provinces" in f["properties"]}:
        same = [i for i, f in enumerate(features) if tuple(f["properties"]["borders"]) == whole]
        pieces = parts(borders[same[0]], [unary_union([codes[c] for c in features[i]["properties"]["provinces"]]) for i in same])
        for i, piece in zip(same, pieces):
            borders[i] = piece
    for f, g in zip(features, coverage_simplify(fitted(borders), STEP)):
        # Four decimals are 10 m
        g = make_valid(set_precision(g, 0.0001))
        g = MultiPolygon([p for p in get_parts(g) if p.geom_type == "Polygon" and p.area > 1e-6])
        f["properties"]["start"] = largest_town(g)
        rounded = lambda c: [rounded(x) for x in c] if isinstance(c[0], (tuple, list)) else [round(v, 4) for v in c]
        f["geometry"] = {"type": "MultiPolygon", "coordinates": rounded(mapping(g)["coordinates"])}
    save(features)
    print(f"{len(features)} regions, {os.path.getsize(FILE) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
