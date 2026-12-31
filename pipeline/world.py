#!/usr/bin/env python3
"""Makes the world around the detailed maps, in App/Resources/Style.

    pipeline/world.py                 both files
    pipeline/world.py --only shapes   world.json.gz: coasts, borders, rivers, lakes and names, from Natural Earth
    pipeline/world.py --only heights  heights.mbtiles: pictures of the land in steps of height, from Terrain Tiles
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
import urllib.error
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from multiprocessing import Pool

import numpy as np
import shapefile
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

# The app never zooms out further than 3, where it takes the tiles of zoom 5 for a sharp picture. Tilted, it may take coarser ones.
ZOOMS = range(4, 7)
# The heights in meters where the next color starts.
STEPS = [200, 500, 1000, 2000, 3000, 4500]
COLORS = ["#e6ebd8", "#dde4c3", "#ece0b8", "#e2cb9b", "#d0ad82", "#b98f72", "#f3ece4"]
SIZE = 256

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
            sea = box(x, y, x + 20, y + 15).difference(solid)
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
            except urllib.error.URLError:
                if attempt == 3:
                    raise
        part = f"{file}.{os.getpid()}-{x}-{y}"
        with open(part, "wb") as f:
            f.write(data)
        os.replace(part, file)
    a = np.asarray(Image.open(file).convert("RGB")).astype("float32")
    return np.maximum(a[..., 0] * 256 + a[..., 1] + a[..., 2] / 256 - 32768, 0)


def color(text):
    return np.array([int(text[i:i + 2], 16) for i in (1, 3, 5)], "float32")


def table():
    """The only colors a tile may have: each step's own, two of its shadow, and one between each two steps."""
    c = [color(c) for c in COLORS]
    shadows = [a * (1 - s) for a in c[:-1] for s in (0.05, 0.11)]
    return np.array([*c, *shadows, *[(a + b) / 2 for a, b in zip(c, c[1:])]]).round()


def picture(z, x, y):
    """A tile's land in steps of height, like sheets of paper on each other. Each casts a small shadow to the southeast."""
    around = np.block([[heights(z, x + i, y + j) for i in (-1, 0, 1)] for j in (-1, 0, 1)])
    smooth = gaussian_filter(around, 1.6)
    slope = np.hypot(*np.gradient(smooth)) + 1e-3
    inside = (slice(SIZE, 2 * SIZE),) * 2
    shifted = (slice(SIZE - 3, 2 * SIZE - 3),) * 2
    out = np.broadcast_to(color(COLORS[0]), (SIZE, SIZE, 3)).copy()
    for step, c in zip(STEPS, COLORS[1:]):
        on = np.clip((smooth - step) / slope + 0.5, 0, 1)[inside][..., None]
        shadow = gaussian_filter((smooth > step).astype("float32"), 1)[shifted][..., None]
        out *= 1 - 0.13 * shadow * (1 - on)
        out = out * (1 - on) + color(c) * on
    # The nearest color of the table. A step then has the same color in every tile, and the tiles' edges don't show.
    colors = table()
    nearest = ((out[:, :, None] - colors[None, None]) ** 2).sum(3).argmin(2)
    return Image.fromarray(colors.astype("uint8")[nearest])


def tile(at):
    z, x, y = at
    out = io.BytesIO()
    picture(z, x, y).save(out, "WEBP", lossless=True, quality=100, method=6)
    return z, x, 2 ** z - 1 - y, out.getvalue()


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
    near = {(z, (x + i) % 2 ** z, min(max(y + j, 0), 2 ** z - 1)) for z, x, y in wanted for i in (-1, 0, 1) for j in (-1, 0, 1)}
    with ThreadPoolExecutor(32) as pool:
        for _ in pool.map(lambda t: heights(*t) is None, near):
            pass
    if os.path.exists(path):
        os.remove(path)
    db = sqlite3.connect(path)
    db.execute("CREATE TABLE metadata (name text, value text, UNIQUE (name))")
    db.execute("CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob)")
    db.execute("CREATE UNIQUE INDEX tile_index ON tiles (zoom_level, tile_column, tile_row)")
    db.executemany("INSERT INTO metadata VALUES (?, ?)", [("name", "Heights"), ("format", "webp"), ("minzoom", str(ZOOMS[0])), ("maxzoom", str(ZOOMS[-1]))])
    with Pool() as pool:
        db.executemany("INSERT INTO tiles VALUES (?, ?, ?, ?)", pool.imap(tile, wanted, 16))
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(len(wanted), "tiles", os.path.getsize(path))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--only", choices=["shapes", "heights"])
    only = p.parse_args().only
    if only != "heights":
        shapes()
    if only != "shapes":
        steps()
