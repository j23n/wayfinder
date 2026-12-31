#!/usr/bin/env python3
"""Makes the world around the detailed maps, in App/Resources/Style.

    pipeline/world.py                 both files
    pipeline/world.py --only shapes   world.json.gz: coasts, borders, rivers, lakes and names, from Natural Earth
    pipeline/world.py --only heights  heights.mbtiles: the land in steps of height, from Terrain Tiles
"""
import argparse
import collections
import gzip
import io
import json
import math
import os
import re
import sqlite3
import unicodedata
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from multiprocessing import Pool

import contourpy
import mapbox_vector_tile
import numpy as np
import shapefile
import shapely
from PIL import Image
from scipy.ndimage import gaussian_filter
from shapely import STRtree
from shapely.geometry import box, mapping, shape
from shapely.ops import unary_union

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
STYLE = os.path.join(ROOT, "App/Resources/Style")
WORK = os.path.join(ROOT, ".build/world")
NATURAL_EARTH = "https://naturalearth.s3.amazonaws.com/"
TERRAIN = "https://elevation-tiles-prod.s3.amazonaws.com/terrarium/"

# The app never zooms out further than 3. Tilted, it may take coarser tiles.
ZOOMS = range(2, 7)
# The heights in meters where the next step starts. The style has their colors.
STEPS = [200, 500, 1000, 2000, 3000, 4500]
# A tile's width in points of height, and how much more it reads and keeps on each side
SIZE, READ, KEEP = 512, 48, 24

SEAS = {"ocean", "sea", "gulf", "bay", "strait", "channel"}
# Where Natural Earth's English name is wrong or means something else
NAMES = {
    "APPENNINI": "Apennines", "AHAGGAR MTS.": "Ahaggar Mountains", "CORD. CENTRAL": "Cordillera Central", "Campos Sertão": "Campos Sertão", "CRYSTAL MOUNTAINS": "Crystal Mountains",
    "NULLARBOR PLAIN": "Nullarbor Plain", "COLUMBIA MTS.": "Columbia Mountains", "SOUTHERN ALPS": "Southern Alps", "PAMIRS": "Pamir Mountains", "Serra da Mantiqueira": "Serra da Mantiqueira",
    "KOLYMA RANGE": "Kolyma Mountains", "Tannu-Ola Ra.": "Tannu-Ola Mountains",
}
REGIONS = {"Range/mtn", "Desert", "Plateau", "Basin", "Plain", "Lowland", "Tundra"}


def read(path):
    """The shapes of one of Natural Earth's files, each with what is known about it."""
    file = os.path.join(WORK, path.split("/")[-1] + ".zip")
    if not os.path.exists(file):
        os.makedirs(WORK, exist_ok=True)
        urllib.request.urlretrieve(NATURAL_EARTH + path + ".zip", file + ".part")
        os.rename(file + ".part", file)
    z, n = zipfile.ZipFile(file), path.split("/")[-1]
    r = shapefile.Reader(shp=io.BytesIO(z.read(n + ".shp")), dbf=io.BytesIO(z.read(n + ".dbf")), encoding="utf-8")
    return [(shape(s.shape.__geo_interface__), {k.lower(): v for k, v in s.record.as_dict().items()}) for s in r.iterShapeRecords()]


def land():
    return [g.buffer(0) for g, _ in read("10m_physical/ne_10m_land")]


# Shapes


def short(c):
    return [short(x) for x in c] if isinstance(c[0], (list, tuple)) else [round(c[0], 2), round(c[1], 2)]


def feature(g, **p):
    m = mapping(g)
    return {"type": "Feature", "properties": p, "geometry": {"type": m["type"], "coordinates": short(m["coordinates"])}}


def named(g, p, **more):
    name = NAMES.get(p["name"]) or p.get("name_en") or p["name"]
    return feature(g.representative_point(), name=name.title() if name.isupper() else name, rank=p["scalerank"], **more)


def town(p):
    """Its English name, unless that is the name of the region around it, or has a mark in it that isn't a letter."""
    name = p["name_en"] or p["name"]
    odd = any(unicodedata.category(c) == "So" for c in name) or re.search(r"[(/]|governorate|province|district|county|municipality", name, re.I)
    return p["name"] if odd else name


def shapes():
    out = []
    # In pieces, because MapLibre only draws a shape's first 500 holes, and the sea has more islands.
    solid = unary_union(land()).simplify(0.015)
    for x in range(-180, 180, 20):
        for y in range(-90, 90, 15):
            # Rounded here, because rounding single numbers leaves spikes without a width, which the map draws as thin lines.
            sea = shapely.set_precision(box(x, y, x + 20, y + 15).difference(solid), 0.01)
            out += [feature(g, t="sea") for g in getattr(sea, "geoms", [sea]) if g.geom_type == "Polygon" and not g.is_empty]
    out += [feature(g.simplify(0.03), t="border") for g, _ in read("50m_cultural/ne_50m_admin_0_boundary_lines_land")]
    out += [feature(g.simplify(0.02), t="lake") for g, _ in read("10m_physical/ne_10m_lakes") if g.area > 0.004]
    out += [feature(g.simplify(0.02), t="river", rank=p["scalerank"]) for g, p in read("10m_physical/ne_10m_rivers_lake_centerlines") if g.length > 0.05 and p["scalerank"] <= 8]
    for g, p in read("50m_cultural/ne_50m_admin_0_countries"):
        x, y = p.get("label_x"), p.get("label_y")
        if x is not None and p["labelrank"] <= 6:
            out.append({"type": "Feature", "properties": {"t": "country", "name": p["name_en"], "rank": p["labelrank"]}, "geometry": {"type": "Point", "coordinates": [round(x, 2), round(y, 2)]}})
    out += [feature(g, t="city", name=town(p), rank=p["scalerank"]) for g, p in read("10m_cultural/ne_10m_populated_places")]
    out += [named(g, p, t="sea-name") for g, p in read("50m_physical/ne_50m_geography_marine_polys") if p["featurecla"] in SEAS and p["scalerank"] <= 5]
    out += [named(g, p, t="region-name") for g, p in read("50m_physical/ne_50m_geography_regions_polys") if p["featurecla"] in REGIONS and p["scalerank"] <= 5]
    path = os.path.join(STYLE, "world.json.gz")
    with open(path, "wb") as f:
        f.write(gzip.compress(json.dumps({"type": "FeatureCollection", "features": out}, ensure_ascii=False, separators=(",", ":")).encode(), mtime=0))
    print(dict(collections.Counter(f["properties"]["t"] for f in out)), os.path.getsize(path))


# Heights


def heights(z, x, y):
    """A tile's heights in meters. The sea is 0."""
    n = 2 ** z
    x, y = x % n, min(max(y, 0), n - 1)
    file = os.path.join(WORK, "terrain", f"{z}-{x}-{y}.png")
    if not os.path.exists(file):
        os.makedirs(os.path.dirname(file), exist_ok=True)
        for attempt in range(4):
            try:
                data = urllib.request.urlopen(f"{TERRAIN}{z}/{x}/{y}.png", timeout=30).read()
                break
            except OSError:
                if attempt == 3:
                    raise
        part = f"{file}.{os.getpid()}-{x}-{y}"
        with open(part, "wb") as f:
            f.write(data)
        os.replace(part, file)
    a = np.asarray(Image.open(file).convert("RGB")).astype("float32")
    return np.maximum(a[..., 0] * 256 + a[..., 1] + a[..., 2] / 256 - 32768, 0)


def rings(points, starts):
    """An outline and its holes, without those too small to see. How small depends on the shape alone, so tiles agree about it."""
    all = [points[a:b] for a, b in zip(starts, starts[1:])]
    big = [r for r in all if abs(np.dot(r[:-1, 0], r[1:, 1]) - np.dot(r[1:, 0], r[:-1, 1])) / 2 >= 10]
    return big if len(big) and big[0] is all[0] else []


def tile(at):
    """A tile's land above each step, one shape on the other. Two neighbors draw the same line where they meet, because both read further than their edge."""
    z, x, y = at
    # The next zoom has 512 points of height for a tile, one for each point on the screen.
    around = np.block([[heights(z + 1, 2 * x + i, 2 * y + j) for i in range(-1, 3)] for j in range(-1, 3)])
    # The app also enlarges the tiles of the last zoom, so they get the smoothest lines.
    smooth = gaussian_filter(around, 1.8 if z == ZOOMS[-1] else 1.2)[256 - READ:256 + SIZE + READ, 256 - READ:256 + SIZE + READ]
    place = np.arange(len(smooth)) - READ + 0.5
    lines = contourpy.contour_generator(place, place, smooth, fill_type="OuterOffset")
    edge = box(-KEEP, -KEEP, SIZE + KEEP, SIZE + KEEP)
    features = []
    for i, step in enumerate(STEPS):
        found = [r for r in map(rings, *lines.filled(step, np.inf)) if r]
        if not found:
            continue
        # Takes out points that matter little to the points next to them, so it does the same in both of two neighbors.
        simple = shapely.coverage_simplify(np.array([shapely.Polygon(r[0], r[1:]) for r in found]), 0.85)
        parts = shapely.get_parts(shapely.intersection(shapely.make_valid(simple), edge))
        parts = [g for g in parts if g.geom_type == "Polygon" and g.area > 1]
        if parts:
            features.append({"geometry": shapely.MultiPolygon(parts), "properties": {"step": i + 1}})
    if not features:
        return None
    data = mapbox_vector_tile.encode([{"name": "heights", "features": features}], default_options={"quantize_bounds": (0, 0, SIZE, SIZE), "extents": 2048, "y_coord_down": True})
    return z, x, 2 ** z - 1 - y, gzip.compress(data, 9, mtime=0)


def with_land():
    """The tiles that have land."""
    pieces = [p for g in land() for p in getattr(g, "geoms", [g])]
    tree = STRtree(pieces)
    for z in ZOOMS:
        n = 2 ** z
        lat = lambda v: math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * v / n))))
        for x in range(n):
            for y in range(n):
                if len(tree.query(box(x / n * 360 - 180, lat(y + 1), (x + 1) / n * 360 - 180, lat(y)).buffer(0.1), predicate="intersects")):
                    yield z, x, y


def steps():
    path = os.path.join(STYLE, "heights.mbtiles")
    wanted = list(with_land())
    # Reading is slow and drawing is not, so read first, many at once.
    near = {(z + 1, (2 * x + i) % 2 ** (z + 1), min(max(2 * y + j, 0), 2 ** (z + 1) - 1)) for z, x, y in wanted for i in range(-1, 3) for j in range(-1, 3)}
    with ThreadPoolExecutor(32) as pool:
        for _ in pool.map(lambda t: heights(*t) is None, near):
            pass
    if os.path.exists(path):
        os.remove(path)
    db = sqlite3.connect(path)
    # Small pages waste less behind each tile.
    db.execute("PRAGMA page_size = 512")
    db.execute("CREATE TABLE metadata (name text, value text, UNIQUE (name))")
    db.execute("CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob)")
    db.execute("CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row)")
    db.executemany("INSERT INTO metadata VALUES (?, ?)", [("name", "Heights"), ("format", "pbf"), ("minzoom", str(ZOOMS[0])), ("maxzoom", str(ZOOMS[-1]))])
    with Pool() as pool:
        db.executemany("INSERT INTO tiles VALUES (?, ?, ?, ?)", filter(None, pool.imap(tile, wanted, 16)))
    db.commit()
    db.execute("VACUUM")
    print(db.execute("SELECT count(*) FROM tiles").fetchone()[0], "tiles", os.path.getsize(path))
    db.close()


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--only", choices=["shapes", "heights"])
    only = p.parse_args().only
    if only != "heights":
        shapes()
    if only != "shapes":
        steps()
