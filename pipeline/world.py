#!/usr/bin/env python3
"""Writes App/Resources/Style/world.json, the plain world around the detailed maps, from Natural Earth (public domain)."""
import io
import json
import os
import urllib.request
import zipfile

import shapefile
from shapely.geometry import mapping, shape

BASE = "https://naturalearth.s3.amazonaws.com/"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../App/Resources/Style/world.json")


def read(path):
    z = zipfile.ZipFile(io.BytesIO(urllib.request.urlopen(BASE + path + ".zip").read()))
    n = path.split("/")[-1]
    r = shapefile.Reader(shp=io.BytesIO(z.read(n + ".shp")), dbf=io.BytesIO(z.read(n + ".dbf")), encoding="utf-8")
    return [(shape(s.shape.__geo_interface__), {k.lower(): v for k, v in s.record.as_dict().items()}) for s in r.iterShapeRecords()]


def short(c):
    return [short(x) for x in c] if isinstance(c[0], (list, tuple)) else [round(c[0], 2), round(c[1], 2)]


def feature(g, **p):
    m = mapping(g)
    return {"type": "Feature", "properties": p, "geometry": {"type": m["type"], "coordinates": short(m["coordinates"])}}


out = [feature(g.simplify(0.03), t="land") for g, _ in read("50m_physical/ne_50m_land")]
out += [feature(g.simplify(0.03), t="border") for g, _ in read("50m_cultural/ne_50m_admin_0_boundary_lines_land")]
for g, p in read("50m_cultural/ne_50m_admin_0_countries"):
    x, y = p.get("label_x"), p.get("label_y")
    if x is not None and p["labelrank"] <= 6:
        out.append({"type": "Feature", "properties": {"t": "country", "name": p["name_en"], "rank": p["labelrank"]}, "geometry": {"type": "Point", "coordinates": [round(x, 2), round(y, 2)]}})
for g, p in read("50m_cultural/ne_50m_populated_places_simple"):
    out.append({"type": "Feature", "properties": {"t": "city", "name": p["name"], "rank": p["scalerank"]}, "geometry": {"type": "Point", "coordinates": [round(g.x, 2), round(g.y, 2)]}})
with open(OUT, "w") as f:
    json.dump({"type": "FeatureCollection", "features": out}, f, ensure_ascii=False, separators=(",", ":"))
print(len(out), os.path.getsize(OUT))
