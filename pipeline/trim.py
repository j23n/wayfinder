#!/usr/bin/env python3
"""Cuts a drawn map's tiles at the edge of its area. tilemaker only leaves out whole tiles, and one of zoom 6 is as wide as a country.
native/cut.cpp does the work.

    pipeline/trim.py TestMaps/gordes     trims a finished map again, and corrects its manifest
"""
import json
import math
import os
import subprocess
import sys
import tempfile

import numpy as np
from shapely import get_parts, transform
from shapely.geometry import box

import native


def on_earth(border):
    """A border in Mercator's measure of the whole world, from 0 to 1 and down from the north."""
    return transform(border, lambda a: np.column_stack(((a[:, 0] + 180) / 360, (1 - np.arcsinh(np.tan(np.radians(a[:, 1]))) / math.pi) / 2)))


def trim(path, bbox, border=None):
    rings = [r for p in get_parts(on_earth(border or box(*bbox))) for r in (p.exterior, *p.interiors)]
    with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
        f.write("\n".join("".join(f"{x:.15f} {y:.15f}\n" for x, y in r.coords[:-1]) for r in rings))
        f.flush()
        subprocess.run([native.tool("cut"), path, f.name], check=True)


if __name__ == "__main__":
    for folder in sys.argv[1:]:
        manifest, tiles = os.path.join(folder, "manifest.json"), os.path.join(folder, "map.mbtiles")
        info = json.load(open(manifest))
        trim(tiles, info["bbox"])
        info["sizes"]["map"] = os.path.getsize(tiles)
        with open(manifest, "w") as f:
            json.dump(info, f, ensure_ascii=False, indent=2)
            f.write("\n")
