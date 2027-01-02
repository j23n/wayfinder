#!/usr/bin/env python3
"""Makes the world around the detailed maps, in App/Resources/Style.

    pipeline/world.py                 all files
    pipeline/world.py --only shapes   world.json.gz and world-names.json.gz: coasts, rivers, lakes and names, from Natural Earth
    pipeline/world.py --only tiles    world.mbtiles: land and sea in steps of height, from Terrain Tiles, forests,
                                      sand and ice, from ESA WorldCover, and roads and borders, from Natural Earth
"""
import argparse
import collections
import functools
import gzip
import io
import json
import math
import os
import re
import sqlite3
import unicodedata
import urllib.parse
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from multiprocessing import Pool

import contourpy
import mapbox_vector_tile
import numpy as np
import rasterio
import shapefile
import shapely
from PIL import Image
from scipy.ndimage import gaussian_filter, map_coordinates
from shapely import STRtree
from shapely.geometry import box, mapping, shape
from shapely.ops import unary_union

import data

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
STYLE = os.path.join(ROOT, "App/Resources/Style")
WORK = data.at("world")
NATURAL_EARTH = "https://naturalearth.s3.amazonaws.com/"
TERRAIN = "https://elevation-tiles-prod.s3.amazonaws.com/terrarium/"
LAND_COVER = "https://esa-worldcover.s3.eu-central-1.amazonaws.com/"

# The app never zooms out further than 3. Tilted, it may take coarser tiles.
ZOOMS = range(2, 7)
# The heights in meters where the next step starts. The style has their colors.
STEPS = [200, 500, 1000, 2000, 3000, 4500]
DEPTHS = [200, 2000, 4000]
# Kinds of land: WorldCover's numbers for it, how much to smooth it, how far its line may move, and how small its smallest piece is.
# The coarser, the smaller the file.
LAND = {"forest": ([10, 95], 2.6, 1.1, 45), "sand": ([60], 3, 1.2, 60), "ice": ([70], 1.5, 0.9, 10)}
# The last zoom with sand and the sea's depth. The app enlarges it, which is fine for shapes this large.
SAND, DEPTH = 5, 4
# The roads of a zoom, by Natural Earth's rank
ROADS = {4: 3, 5: 5, 6: 7}
# A tile's width in points of height, and how much more it reads and keeps on each side
SIZE, READ, KEEP = 512, 48, 24

# A detailed map has these names too. The app marks the ones inside its maps, so they have a file of their own.
DETAILED = {"city", "peak", "lake-name"}
SEAS = {"ocean", "sea", "gulf", "bay", "strait", "channel"}
# Where Natural Earth's English name is wrong or means something else
NAMES = {
    "APPENNINI": "Apennines", "AHAGGAR MTS.": "Ahaggar Mountains", "CORD. CENTRAL": "Cordillera Central", "Campos Sertão": "Campos Sertão", "CRYSTAL MOUNTAINS": "Crystal Mountains",
    "NULLARBOR PLAIN": "Nullarbor Plain", "COLUMBIA MTS.": "Columbia Mountains", "SOUTHERN ALPS": "Southern Alps", "PAMIRS": "Pamir Mountains", "Serra da Mantiqueira": "Serra da Mantiqueira",
    "KOLYMA RANGE": "Kolyma Mountains", "Tannu-Ola Ra.": "Tannu-Ola Mountains",
}
# Names of lakes that are wrong, cut short or out of date in Natural Earth. What it calls Lago di Como is Lake Maggiore.
LAKES = {"Lago di Como": "Lake Maggiore", "Lago Buenos Aires": "Lake General Carrera", "Kiev Reservoir": "Kyiv Reservoir", "Lake Disappointment": "Kumpupintil Lake", "Lake Il'Men'": "Lake Ilmen",
         "Lac la Martre": "Lac la Martre", "Lac la Ronge": "Lac la Ronge", "Lac Seul": "Lac Seul", "Lac des Mille Lacs": "Lac des Mille Lacs", "Danjiangkou Shuiku": "Danjiangkou Reservoir",
         "Ozero Chërnoye": "Lake Chernoye", "Presa Nezahualcyotl": "Nezahualcóyotl Reservoir"}
# The words that show that a name is whole
WATER = re.compile(r"\b(lakes?|r[ée]servoir|dam|sea|bay|channel|river|lagoon|lough|lagoa|tso)\b", re.I)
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


def lake(p):
    """Its English name, which Natural Earth only has without the word "Lake"."""
    name, english = p["name"], p["name_en"] or p["name"]
    if name in LAKES:
        return LAKES[name]
    for whole in (name, english):
        if WATER.search(whole):
            return whole
    return english if english == name else "Lake " + english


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
    lakes = [(g, p) for g, p in read("10m_physical/ne_10m_lakes") if g.area > 0.004]
    out += [feature(g.simplify(0.02), t="lake") for g, _ in lakes]
    out += [feature(g.representative_point(), t="lake-name", name=lake(p), rank=p["scalerank"]) for g, p in lakes if p["name"] and g.area > 0.02 and p["scalerank"] <= 8]
    for g, p in read("10m_physical/ne_10m_rivers_lake_centerlines"):
        if g.length > 0.05 and p["scalerank"] <= 8:
            name = p["name_en"] or p["name"]
            out.append(feature(g.simplify(0.02), t="river", rank=p["scalerank"], **({"name": name} if name and g.length > 0.5 else {})))
    # The lower ones are islands' highest points, and a few have a wrong height.
    out += [feature(g, t="peak", name=p["name_en"] or p["name"], ele=round(p["elevation"]), rank=p["scalerank"])
            for g, p in read("10m_physical/ne_10m_geography_regions_elevation_points") if p["name"] and p["featurecla"] == "mountain" and p["elevation"] >= 300]
    for g, p in read("50m_cultural/ne_50m_admin_0_countries"):
        x, y = p.get("label_x"), p.get("label_y")
        # Natural Earth has this disputed glacier among the countries.
        if x is not None and p["labelrank"] <= 6 and p["name_en"] != "Siachen Glacier":
            out.append({"type": "Feature", "properties": {"t": "country", "name": p["name_en"], "rank": p["labelrank"]}, "geometry": {"type": "Point", "coordinates": [round(x, 2), round(y, 2)]}})
    out += [feature(g, t="city", name=town(p), rank=p["scalerank"]) for g, p in read("10m_cultural/ne_10m_populated_places")]
    out += [named(g, p, t="sea-name") for g, p in read("50m_physical/ne_50m_geography_marine_polys") if p["featurecla"] in SEAS and p["scalerank"] <= 5]
    out += [named(g, p, t="region-name") for g, p in read("50m_physical/ne_50m_geography_regions_polys") if p["featurecla"] in REGIONS and p["scalerank"] <= 5]
    for name, isIn in (("world.json.gz", False), ("world-names.json.gz", True)):
        path, some = os.path.join(STYLE, name), [f for f in out if (f["properties"]["t"] in DETAILED) == isIn]
        with open(path, "wb") as f:
            f.write(gzip.compress(json.dumps({"type": "FeatureCollection", "features": some}, ensure_ascii=False, separators=(",", ":")).encode(), mtime=0))
        print(dict(collections.Counter(f["properties"]["t"] for f in some)), os.path.getsize(path))


# Tiles


def heights(z, x, y):
    """A tile's heights in meters. Those of the sea are below 0."""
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
    return a[..., 0] * 256 + a[..., 1] + a[..., 2] / 256 - 32768


def around(z, x, y):
    """The heights of a tile and around it. The next zoom has 512 points for a tile, one for each point on the screen."""
    return np.block([[heights(z + 1, 2 * x + i, 2 * y + j) for i in range(-1, 3)] for j in range(-1, 3)])


def trimmed(a):
    return a[256 - READ:256 + SIZE + READ, 256 - READ:256 + SIZE + READ]


# How much of each kind of land there is, from 84° north to 60° south, in cells of 1/96 of a degree
CELLS, NORTH, SOUTH = 96, 84, -60
FULL = 240


def cover_file(level):
    return os.path.join(WORK, f"cover{level}.npy")


def land_cover():
    """Reads WorldCover's smallest pictures, which have all that a map of the world needs, and halves them for each lower zoom."""
    if os.path.exists(cover_file(ZOOMS[-1] - ZOOMS[0])):
        return
    names, after = [], ""
    while after is not None:
        page = urllib.request.urlopen(f"{LAND_COVER}?list-type=2&prefix=v200/2021/map/{after}", timeout=60).read().decode()
        names += re.findall(r"<Key>([^<]+_Map\.tif)</Key>", page)
        token = re.search(r"<NextContinuationToken>([^<]+)<", page)
        after = "&continuation-token=" + urllib.parse.quote(token[1], safe="") if token else None
    side = 3 * CELLS
    all = np.zeros((len(LAND), (NORTH - SOUTH) * CELLS, 360 * CELLS), "uint8")

    def one(name):
        ns, lat, ew, lon = re.search(r"_([NS])(\d+)([EW])(\d+)_Map", name).groups()
        top, left = NORTH - 3 - int(lat) * (1 if ns == "N" else -1), 180 + int(lon) * (1 if ew == "E" else -1)
        if top * CELLS >= all.shape[1]:
            return
        with rasterio.open("/vsicurl/" + LAND_COVER + name) as file:
            kinds = file.read(1, out_shape=(2 * side, 2 * side))
        for i, (numbers, *_) in enumerate(LAND.values()):
            part = np.isin(kinds, numbers).reshape(side, 2, side, 2).sum((1, 3)) * (FULL // 4)
            all[i, top * CELLS:top * CELLS + side, left * CELLS:left * CELLS + side] = part

    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN="EMPTY_DIR", GDAL_HTTP_MAX_RETRY=4, GDAL_HTTP_RETRY_DELAY=1), ThreadPoolExecutor(32) as pool:
        for _ in pool.map(one, names):
            pass
    for level in range(ZOOMS[-1] - ZOOMS[0] + 1):
        if level:
            h, w = all.shape[1] // 2, all.shape[2] // 2
            all = np.stack([a.reshape(h, 2, w, 2).mean((1, 3), dtype="float32") for a in all]).round().astype("uint8")
        # The last one comes last, so all are there when it is
        np.save(cover_file(level), all)


def cover(kind, z, x, y):
    """How much of a kind of land there is at a tile's points."""
    all = np.load(cover_file(ZOOMS[-1] - z), mmap_mode="r")[list(LAND).index(kind)]
    h, w = all.shape
    at = (np.arange(-READ, SIZE + READ) + 0.5) / SIZE
    lat = np.degrees(np.arctan(np.sinh(math.pi * (1 - 2 * (y + at) / 2 ** z))))
    row, column = (NORTH - lat) / (NORTH - SOUTH) * h - 0.5, (x + at) / 2 ** z * w - 0.5
    top, left = math.floor(row[0]) - 1, math.floor(column[0]) - 1
    rows, columns = np.arange(top, math.ceil(row[-1]) + 2), np.arange(left, math.ceil(column[-1]) + 2) % w
    part = np.zeros((len(rows), len(columns)), "float32")
    known = (rows >= 0) & (rows < h)
    if known.any():
        part[known] = all[rows[known][0]:rows[known][-1] + 1][:, columns]
    if kind == "ice":
        # WorldCover has no Antarctica, which is ice.
        part[rows >= h] = FULL
    return map_coordinates(part, np.meshgrid(row - top, column - left, indexing="ij"), order=1)


def rings(points, starts, least):
    """An outline and its holes, without those too small to see. How small depends on the shape alone, so tiles agree about it."""
    all = [points[a:b] for a, b in zip(starts, starts[1:])]
    big = [r for r in all if abs(np.dot(r[:-1, 0], r[1:, 1]) - np.dot(r[1:, 0], r[:-1, 1])) / 2 >= least]
    return big if len(big) and big[0] is all[0] else []


def above(smooth, steps, tolerance=0.85, least=10):
    """Where the values are above each step, one shape on the other. Two neighbors draw the same line where they meet, because both read further than their edge."""
    place = np.arange(len(smooth)) - READ + 0.5
    lines = contourpy.contour_generator(place, place, smooth, fill_type="OuterOffset")
    features = []
    for i, step in enumerate(steps):
        found = [r for r in (rings(*f, least) for f in zip(*lines.filled(step, np.inf))) if r]
        if not found:
            continue
        # Takes out points that matter little to the points next to them, so it does the same in both of two neighbors.
        simple = shapely.coverage_simplify(np.array([shapely.Polygon(r[0], r[1:]) for r in found]), tolerance)
        parts = shapely.get_parts(shapely.intersection(shapely.make_valid(simple), box(-KEEP, -KEEP, SIZE + KEEP, SIZE + KEEP)))
        parts = [g for g in parts if g.geom_type == "Polygon" and g.area > 1]
        if parts:
            features.append({"geometry": shapely.MultiPolygon(parts), "properties": {"step": i + 1}})
    return features


def flat(points):
    """Longitude and latitude on the map's square, from 0 to 1."""
    lat = np.radians(np.clip(points[:, 1], -85, 85))
    return np.stack([points[:, 0] / 360 + 0.5, (1 - np.arcsinh(np.tan(lat)) / math.pi) / 2], 1)


@functools.cache
def lines(name):
    """Natural Earth's roads or borders on the map's square, with the kind of each and the first zoom that has it."""
    out = []
    if name == "road":
        for g, p in read("10m_cultural/ne_10m_roads"):
            is_large = p["expressway"] == 1 or p["type"] in ("Major Highway", "Beltway")
            zoom = next((z for z, rank in ROADS.items() if p["scalerank"] <= rank and (is_large or z == 6)), None)
            if zoom and p["type"] not in ("Ferry Route", "Ferry, seasonal", "Track"):
                out.append((g, "large" if is_large else "small", zoom))
    else:
        for g, p in read("10m_cultural/ne_10m_admin_0_boundary_lines_land"):
            out.append((g, "border" if p["featurecla"].startswith("International") else "disputed", 2))
    shapes = shapely.transform(np.array([g for g, *_ in out]), flat)
    return shapes, [o[1:] for o in out], STRtree(shapes)


def drawn(name, z, x, y):
    """A tile's roads or borders."""
    shapes, about, tree = lines(name)
    n, more = 2 ** z, KEEP / SIZE
    edge, kinds = box((x - more) / n, (y - more) / n, (x + 1 + more) / n, (y + 1 + more) / n), collections.defaultdict(list)
    for i in sorted(tree.query(edge)):
        kind, zoom = about[i]
        if zoom <= z:
            kinds[kind].append(shapely.intersection(shapes[i], edge))
    features = []
    for kind, found in sorted(kinds.items()):
        line = shapely.transform(shapely.line_merge(shapely.union_all(found)), lambda p: (p * n - [x, y]) * SIZE)
        parts = [g for g in shapely.get_parts(shapely.simplify(line, 0.7)) if g.geom_type == "LineString" and g.length > 1.5]
        if parts:
            features.append({"geometry": shapely.MultiLineString(parts), "properties": {"kind": kind}})
    return features


def tile(at):
    z, x, y, has_land = at
    layers, ground = {}, around(z, x, y) if has_land or z <= DEPTH else None
    if has_land:
        # The app also enlarges the tiles of the last zoom, so they get the smoothest lines.
        layers["heights"] = above(trimmed(gaussian_filter(np.maximum(ground, 0), 1.8 if z == ZOOMS[-1] else 1.2)), STEPS)
        for kind, (_, smooth, tolerance, least) in LAND.items():
            if kind != "sand" or z <= SAND:
                layers[kind] = above(gaussian_filter(cover(kind, z, x, y), smooth), [FULL / 2], tolerance, least)
        layers["border"] = drawn("border", z, x, y)
        if z >= min(ROADS):
            layers["road"] = drawn("road", z, x, y)
    if z <= DEPTH:
        layers["depth"] = above(-trimmed(gaussian_filter(ground, 2.5)), DEPTHS, least=30)
    full = [{"name": name, "features": features} for name, features in layers.items() if features]
    if not full:
        return None
    data = mapbox_vector_tile.encode(full, default_options={"quantize_bounds": (0, 0, SIZE, SIZE), "extents": 2048, "y_coord_down": True})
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


def tiles():
    path = os.path.join(STYLE, "world.mbtiles")
    dry = {(z, x, y) for z in ZOOMS if z <= DEPTH for x in range(2 ** z) for y in range(2 ** z)}
    wanted = [(*t, True) for t in with_land()]
    wanted += [(*t, False) for t in sorted(dry - {t[:3] for t in wanted})]
    land_cover()
    # Before the other processes start, so that each has them
    lines("road"), lines("border")
    # Reading is slow and drawing is not, so read first, many at once.
    near = {(z + 1, (2 * x + i) % 2 ** (z + 1), min(max(2 * y + j, 0), 2 ** (z + 1) - 1)) for z, x, y, _ in wanted for i in range(-1, 3) for j in range(-1, 3)}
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
    db.executemany("INSERT INTO metadata VALUES (?, ?)", [("name", "World"), ("format", "pbf"), ("minzoom", str(ZOOMS[0])), ("maxzoom", str(ZOOMS[-1]))])
    with Pool() as pool:
        db.executemany("INSERT INTO tiles VALUES (?, ?, ?, ?)", filter(None, pool.imap(tile, wanted, 16)))
    db.commit()
    db.execute("VACUUM")
    print(db.execute("SELECT count(*) FROM tiles").fetchone()[0], "tiles", os.path.getsize(path))
    db.close()


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--only", choices=["shapes", "tiles"])
    only = p.parse_args().only
    if only != "tiles":
        shapes()
    if only != "shapes":
        tiles()
