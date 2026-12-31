#!/usr/bin/env python3
"""Cuts a drawn map's tiles at the edge of its area. tilemaker only leaves out whole tiles, and one of zoom 6 is as wide as a country.

    pipeline/trim.py TestMaps/gordes     trims a finished map again, and corrects its manifest
"""
import gzip
import json
import math
import os
import sqlite3
import sys

import mapbox_vector_tile
import numpy as np
from mapbox_vector_tile.encoder import on_invalid_geometry_make_valid
from shapely import clip_by_rect, make_valid, prepare, transform, union_all
from shapely.geometry import box, shape

# What a tile holds beyond its own edge, at most, as a part of its size
BUFFER = 0.05


def frame(z, x, y, bbox):
    """The area in a tile's own measure, from 0 to 1 and up from the south."""
    n = 2 ** z
    across = lambda lon: (lon + 180) / 360 * n - x
    up = lambda lat: 1 - ((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n - y)
    w, s, e, n_ = bbox
    return box(across(w), up(s), across(e), up(n_))


def on_earth(border):
    """A border in Mercator's measure of the whole world, from 0 to 1 and up from the south."""
    return transform(border, lambda a: np.column_stack(((a[:, 0] + 180) / 360, (1 + np.arcsinh(np.tan(np.radians(a[:, 1]))) / math.pi) / 2)))


def piece(z, x, y, world):
    """The part of a border around a tile, in the tile's own measure."""
    n = 2 ** z
    south = n - 1 - y
    part = clip_by_rect(world, (x - BUFFER) / n, (south - BUFFER) / n, (x + 1 + BUFFER) / n, (south + 1 + BUFFER) / n)
    return transform(part, lambda a: a * n - [x, south])


def cut(data, area):
    layers = []
    for name, layer in mapbox_vector_tile.decode(data).items():
        size, features = layer["extent"], []
        inside = transform(area, lambda a: np.round(a * size))
        if not inside.is_valid:
            # Repairing it can leave lines and points beside the areas
            inside = make_valid(inside)
            inside = union_all([p for p in getattr(inside, "geoms", [inside]) if p.geom_type in ("Polygon", "MultiPolygon")])
        for f in layer["features"]:
            g = shape(f["geometry"])
            kind = g.geom_type.replace("Multi", "")
            if not inside.contains(g):
                g = (g if g.is_valid else make_valid(g)).intersection(inside)
            # A cut can leave a point of a line, or a line of a polygon
            for part in getattr(g, "geoms", [g]) if g.geom_type == "GeometryCollection" else [g]:
                if not part.is_empty and part.geom_type.replace("Multi", "") == kind:
                    features.append({"geometry": part, "properties": f["properties"]})
        if features:
            layers.append(mapbox_vector_tile.encode([{"name": name, "features": features}], default_options={"extents": size, "on_invalid_geometry": on_invalid_geometry_make_valid}))
    return b"".join(layers)


def trim(path, bbox, border=None):
    db = sqlite3.connect(path)
    changed, world = 0, on_earth(border) if border else None
    if border:
        prepare(world)
    for z, x, row in db.execute("SELECT zoom_level, tile_column, tile_row FROM tiles").fetchall():
        if border:
            n = 2 ** z
            if world.contains(box((x - BUFFER) / n, (row - BUFFER) / n, (x + 1 + BUFFER) / n, (row + 1 + BUFFER) / n)):
                continue
            area = piece(z, x, n - 1 - row, world)
        else:
            area = frame(z, x, 2 ** z - 1 - row, bbox)
            if area.contains(box(-BUFFER, -BUFFER, 1 + BUFFER, 1 + BUFFER)):
                continue
        at = (z, x, row)
        data = db.execute("SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?", at).fetchone()[0]
        out = b"" if area.is_empty else cut(gzip.decompress(data) if data[:2] == b"\x1f\x8b" else data, area)
        if out:
            db.execute("UPDATE tiles SET tile_data=? WHERE zoom_level=? AND tile_column=? AND tile_row=?", (gzip.compress(out, mtime=0), *at))
        else:
            db.execute("DELETE FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=?", at)
        changed += 1
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"  trimmed {changed} tiles", flush=True)


if __name__ == "__main__":
    for folder in sys.argv[1:]:
        manifest, tiles = os.path.join(folder, "manifest.json"), os.path.join(folder, "map.mbtiles")
        info = json.load(open(manifest))
        trim(tiles, info["bbox"])
        info["sizes"]["map"] = os.path.getsize(tiles)
        with open(manifest, "w") as f:
            json.dump(info, f, ensure_ascii=False, indent=2)
            f.write("\n")
