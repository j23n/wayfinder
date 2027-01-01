#!/usr/bin/env python3
"""Proposes how to split a region whose map is too large, and writes the parts into regions.geojson.

    pipeline/divide.py <region> <file> <map>    <file> is an OpenStreetMap file with the boundaries of the country's
                                                provinces or districts, as regions.py wants it, and <map> the region's
                                                map, as release.py leaves it in .build/release/maps
    --parts 3                                   without it, as many as make each about 100 MB to download

Each part is a few whole provinces or districts next to each other, with about as many places on the map as the others and
a short border between them. Its name is that of its two largest towns. Read the proposal, give a part a better name where
it has one, such as Allgäu, and run regions.py, which works the shapes out.
"""
import argparse
import json
import os
import random
import re
import sqlite3
import sys
import unicodedata

import regions

AIM = 100_000_000  # Bytes to download
ZIPPED = 0.52  # A download's part of a map's size
TRIES = 60  # From different starts


def slug(name):
    plain = unicodedata.normalize("NFD", name.lower()).encode("ascii", "ignore").decode()
    return re.sub("[^a-z]+", "-", plain.replace("'", "")).strip("-")


def split(weights, shared, n):
    """Pieces with weights in `n` connected groups, as the group of each. `shared` has how long the border of two neighbors is,
    as {(0, 1): 0.3}."""
    near = {i: {} for i in range(len(weights))}
    for (a, b), length in shared.items():
        near[a][b] = near[b][a] = length
    every, even = sum(shared.values()) or 1, sum(weights) / n

    def holds(group):
        """Whether it's in one piece."""
        group, seen, open_ = set(group), set(), [next(iter(group))]
        while open_:
            i = open_.pop()
            if i not in seen:
                seen.add(i)
                open_ += [k for k in near[i] if k in group]
        return seen == group

    def cost(of):
        sums = [0] * n
        for i, g in enumerate(of):
            sums[g] += weights[i]
        return sum((s / even - 1) ** 2 for s in sums) + sum(length for (a, b), length in shared.items() if of[a] != of[b]) / every

    dice, best = random.Random(7), None
    for _ in range(TRIES):
        of = [None] * len(weights)
        for g, i in enumerate(dice.sample(range(len(weights)), n)):
            of[i] = g
        # The lightest group takes a neighbor, until all are taken
        while None in of:
            sums = {g: sum(w for w, x in zip(weights, of) if x == g) for g in range(n)}
            for g in sorted(sums, key=sums.get):
                free = [k for i, x in enumerate(of) if x == g for k in near[i] if of[k] is None]
                if free:
                    of[dice.choice(sorted(free))] = g
                    break
            else:  # An island
                of[of.index(None)] = min(sums, key=sums.get)
        now = cost(of)
        while True:
            moves = []
            for i, g in enumerate(of):
                rest = [k for k, x in enumerate(of) if x == g and k != i]
                if rest and holds(rest):
                    for other in {of[k] for k in near[i]} - {g}:
                        moves.append((cost(of[:i] + [other] + of[i + 1:]), i, other))
            if not moves or min(moves)[0] >= now - 1e-9:
                break
            now, i, other = min(moves)
            of[i] = other
        if best is None or now < best[0]:
            best = now, of
    return best[1]


def districts(path, border):
    """The codes and the shapes of the smallest boundaries in a file that are mostly in a region."""
    import osmium
    from shapely import wkb
    found, geometry = [], osmium.geom.WKBFactory()
    for o in osmium.FileProcessor(path).with_areas().with_filter(osmium.filter.EntityFilter(osmium.osm.AREA)):
        code = regions.code_of(o.tags)
        if code:
            shape = wkb.loads(geometry.create_multipolygon(o), hex=True)
            if shape.intersects(border) and shape.intersection(border).area > 0.5 * shape.area:
                found.append((code, shape))
    return sorted(found, key=lambda x: x[0])


def largest_towns(border, n=2):
    from shapely import contains_xy, prepare
    prepare(border)
    w, s, e, north = border.bounds
    db, out = sqlite3.connect(regions.TOWNS), []
    for name, lat, lon in db.execute("SELECT name, lat / 1e4, lon / 1e4 FROM town WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ? AND kind IN ('city', 'town') ORDER BY population DESC, id",
                                     (s * 1e4, north * 1e4, w * 1e4, e * 1e4)):
        if contains_xy(border, lon, lat):
            out.append(name)
            if len(out) == n:
                break
    return out


def divide(feature, pieces, places, n):
    """The features of a region's parts. They have the region's shape until regions.py runs."""
    import numpy as np
    from shapely import contains_xy, prepare, unary_union
    weights = []
    for _, shape in pieces:
        prepare(shape)
        weights.append(int(np.count_nonzero(contains_xy(shape, places[:, 1], places[:, 0]))) + 1)
    shared = {}
    for a in range(len(pieces)):
        for b in range(a + 1, len(pieces)):
            length = pieces[a][1].buffer(0.001).intersection(pieces[b][1].boundary).length
            if length > 0.005:  # About 500 m, and not only a corner
                shared[a, b] = length
    of, out, old = split(weights, shared, n), [], feature["properties"]
    for g in range(n):
        mine = [i for i, x in enumerate(of) if x == g]
        name = " and ".join(largest_towns(unary_union([pieces[i][1] for i in mine]))) or f"Part {g + 1}"
        # Parts of a part are in the same list as the others of their region
        new = {**old, "id": f"{slug(old.get('region') or old['name'])}-{slug(name)}", "name": name, "region": old.get("region") or old["name"], "provinces": [pieces[i][0] for i in mine]}
        out.append((sum(weights[i] for i in mine) / sum(weights), {"type": "Feature", "properties": new, "geometry": feature["geometry"]}))
    return [f for _, f in sorted(out, key=lambda x: -x[0])], sorted((share for share, _ in out), reverse=True)


def main():
    import numpy as np
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("region")
    p.add_argument("file")
    p.add_argument("map")
    p.add_argument("--parts", type=int)
    a = p.parse_args()
    with open(regions.FILE) as f:
        every = json.load(f)["features"]
    at = next((i for i, f in enumerate(every) if f["properties"]["id"] == a.region), None)
    if at is None:
        sys.exit(f"regions.geojson has no {a.region}")
    if "provinces" in every[at]["properties"]:
        sys.exit(f"{a.region} is a part already. Its provinces would have to be divided by hand")
    region = next(r for r in regions.load() if r["id"] == a.region)
    with open(os.path.join(a.map, "manifest.json")) as f:
        size = sum(json.load(f)["sizes"].values()) * ZIPPED
    pieces = districts(a.file, region["border"])
    n = a.parts or max(2, round(size / AIM))
    if len(pieces) < n:
        sys.exit(f"{a.file} has only {len(pieces)} provinces in {a.region}")
    db = sqlite3.connect(os.path.join(a.map, "places.sqlite"))
    parts, shares = divide(every[at], pieces, np.array(db.execute("SELECT lat, lon FROM place").fetchall(), dtype=float), n)
    db.close()
    taken = {f["properties"]["id"] for i, f in enumerate(every) if i != at}
    if taken & {f["properties"]["id"] for f in parts}:
        sys.exit(f"There is another region with the ID {', '.join(taken & {f['properties']['id'] for f in parts})}")
    regions.save(every[:at] + parts + every[at + 1:])
    print(f"{region['name']} is about {size / 1e6:.0f} MB to download. In regions.geojson it's now:")
    for f, share in zip(parts, shares):
        print(f"- {f['properties']['name']}: {len(f['properties']['provinces'])} provinces, about {share * size / 1e6:.0f} MB")
    print("Now run regions.py for their shapes. All other regions keep theirs.")


if __name__ == "__main__":
    main()
