#!/usr/bin/env python3
"""The regions of the world that have a map of their own, in regions.geojson.

    pipeline/regions.py <folder> <file>                       works out the borders of regions that are new
    pipeline/regions.py <folder> <file> Germany east-tyrol    and of these regions, or all of these countries
    pipeline/regions.py <folder> <file> --all                 of every region

<folder> is CoMaps' data/borders, and <file> an OpenStreetMap file with the boundaries of the `provinces`. All other
regions keep their borders exactly, because a map whose border moved has to be built again, and its neighbors too.

Each region is one or more of CoMaps' (https://codeberg.org/comaps/comaps/src/branch/main/data/borders), which come
from OpenStreetMap. To add one, add a feature with an `id`, a `name`, the `country`, the `timezone` and the names of the
`borders`, and run this. It fills in the shape and `start`, the largest town. Neighbors share their borders, so that no
place is between two maps.

A map should be about 100 MB to download. A larger region is split into parts, which have its name as their `region`, and
the app lists them together. divide.py proposes the parts. Where CoMaps has no smaller borders, `provinces` names a part's provinces by their codes in
ISO 3166-2, or the districts of Germany, Austria and Switzerland as DE-, AT- or CH- and their official number. Each part
has to be in one piece on land, or trips within it have no way. The osmium tool makes the file from a country's:
`osmium tags-filter italy.osm.pbf r/admin_level=6 -o <file>`, and `osmium merge` joins those of more countries. States and
cantons are at admin_level=4, and Liechtenstein at 2.

CoMaps' borders aren't always the countries'. `takes` names the provinces that a region gets whole, such as Zurich's canton,
because CoMaps has its north in Germany, whose file has no roads there.
"""
import json
import os
import sqlite3
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = os.path.join(HERE, "regions.geojson")
TOWNS = os.path.join(os.path.dirname(HERE), "Kit/Sources/WayfinderKit/Resources/towns.sqlite")
STEP = 0.003  # How much a border may move, in degrees: about 300 m
ROUND = 0.0001  # Borders have four decimals, which are 10 m
TINY = 1e-9  # Square degrees: about 10 m²
DISTRICTS = (("DE-", "de:amtlicher_gemeindeschluessel"), ("AT-", "ref:at:gkz"), ("CH-", "ref:CH:bezirksnum"), ("CH-", "swisstopo:BEZIRKSNUM"))
SLIVER = 1e-5  # Square degrees: about 8 hectares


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
    for key in ("ISO3166-2", "ISO3166-1"):  # Liechtenstein is a part like a canton
        if key in tags:
            return tags[key]
    return next((country + tags[key] for country, key in DISTRICTS if key in tags), None)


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


def beside(shape, others):
    """Which of the others has the longest border with a shape, or None when it touches none."""
    from shapely import dwithin, intersection, length
    around = shape.buffer(ROUND * 1.5)
    found = max(((length(intersection(around, o.boundary)), i) for i, o in others.items() if dwithin(o, shape, ROUND * 1.5)), default=(0, None))
    return found[1] if found[0] > 0 else None


def steady(borders, kept, land):
    """The new shapes, fitted to those that stay as they are. `borders` has all by their number, `kept` the numbers of those
    that stay, and `land` is what all of them cover. What is between a new shape and one that stays goes to the new one."""
    from shapely import dwithin, get_parts, prepare, unary_union
    old = {i: borders[i] for i in kept}
    new = {i: b for i, b in enumerate(borders) if i not in kept}
    if not old or not new:
        return borders
    fixed = unary_union(list(old.values()))
    new = {i: b.difference(fixed) for i, b in new.items()}
    prepare(fixed)
    for gap in get_parts(land.difference(unary_union([fixed, *new.values()]))):
        # At a coast, a gap only comes from the simpler shape
        if gap.geom_type == "Polygon" and gap.area > TINY and dwithin(fixed, gap, ROUND) and (i := beside(gap, new)) is not None:
            new[i] = new[i].union(gap)
    return [old[i] if i in old else new[i] for i in range(len(borders))]


def whole(borders, kept=()):
    """Small pieces that a border cut off go to the shape around them. An island stays with its region."""
    from shapely import get_parts, unary_union
    out = dict(enumerate(borders))
    for i in range(len(borders)):
        if i in kept:
            continue
        pieces = sorted(get_parts(out[i]), key=lambda p: -p.area)
        for p in pieces[1:]:
            if p.area < SLIVER and (j := beside(p, {k: b for k, b in out.items() if k != i and k not in kept})) is not None:
                out[i], out[j] = out[i].difference(p), unary_union([out[j], p])
    return [out[i] for i in range(len(borders))]


def largest_town(border):
    from shapely import contains_xy, prepare
    prepare(border)
    w, s, e, n = border.bounds
    db = sqlite3.connect(TOWNS)
    for name, lat, lon in db.execute("SELECT name, lat / 1e4, lon / 1e4 FROM town WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ? ORDER BY id", (s * 1e4, n * 1e4, w * 1e4, e * 1e4)):
        if contains_xy(border, lon, lat):
            return {"name": name, "lat": lat, "lon": lon}


def chosen(features, names):
    """The numbers of the features to work out: the regions and countries that are named, and those without a shape of their
    own. The parts that divide.py makes have the same one."""
    unknown = set(names) - {f["properties"][k] for f in features for k in ("id", "country")} - {"--all"}
    if unknown:
        sys.exit(f"regions.geojson has no {', '.join(sorted(unknown))}")
    shapes = [json.dumps(f.get("geometry")) for f in features]
    return {i for i, f in enumerate(features) if "--all" in names or not f.get("geometry") or shapes.count(shapes[i]) > 1 or {f["properties"]["id"], f["properties"]["country"]} & set(names)}


def main():
    from shapely import STRtree, coverage_simplify, get_parts, make_valid, set_precision
    from shapely.geometry import MultiPolygon, mapping, shape
    from shapely.ops import unary_union
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    features = json.load(open(FILE))["features"]
    new = chosen(features, sys.argv[3:])
    if not new:
        sys.exit("Every region has its border. Name those to work out again, or take --all")
    # Each region's shape in CoMaps. Regions that share one are its parts
    from_comaps = [unary_union([read(os.path.join(sys.argv[1], b + ".poly")) for b in f["properties"]["borders"]]) for f in features]
    groups = {}
    for i, f in enumerate(features):
        groups.setdefault(tuple(f["properties"]["borders"]), []).append(i)
    takes = {i: features[i]["properties"]["takes"] for i in new if "takes" in features[i]["properties"]}
    codes = provinces(sys.argv[2], {c for i in new for k in groups[tuple(features[i]["properties"]["borders"])] for c in features[k]["properties"].get("provinces", [])} | {c for some in takes.values() for c in some})
    for i, some in takes.items():
        taken = unary_union([codes[c] for c in some])
        from_comaps = [b.union(taken) if k == i else b.difference(taken) if b.intersects(taken) else b for k, b in enumerate(from_comaps)]
    borders = list(from_comaps)
    for same in groups.values():
        if set(same) & new and "provinces" in features[same[0]]["properties"]:
            for i, piece in zip(same, parts(borders[same[0]], [unary_union([codes[c] for c in features[i]["properties"]["provinces"]]) for i in same])):
                borders[i] = piece
        elif not set(same) & new and len(same) > 1:  # Parts that stay all have the whole region's shape in CoMaps
            for i in same:
                borders[i] = shape(features[i]["geometry"])
    # Only the new ones' surroundings matter
    near = sorted(new | {int(i) for i in STRtree(from_comaps).query([from_comaps[k] for k in new], "dwithin", distance=2 * STEP)[1]})
    land = unary_union([from_comaps[i] for i in near])
    kept = {at for at, i in enumerate(near) if i not in new}
    fitting = [b for b in coverage_simplify(fitted([borders[i] for i in near]), STEP)]
    for at in kept:
        fitting[at] = shape(features[near[at]]["geometry"])
    for at, g in enumerate(whole(steady(fitting, kept, land), kept)):
        if at in kept:
            continue
        f = features[near[at]]
        g = make_valid(set_precision(g, ROUND))
        g = MultiPolygon([p for p in get_parts(g) if p.geom_type == "Polygon" and p.area > 1e-6])
        f["properties"]["start"] = largest_town(g)
        rounded = lambda c: [rounded(x) for x in c] if isinstance(c[0], (tuple, list)) else [round(v, 4) for v in c]
        f["geometry"] = {"type": "MultiPolygon", "coordinates": rounded(mapping(g)["coordinates"])}
    save(features)
    print(f"{len(new)} of {len(features)} regions worked out, {os.path.getsize(FILE) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
