#!/usr/bin/env python3
"""Writes the list of the maps on the website, docs/index.html, and their picture, docs/site/maps.svg, from what is published.

    pipeline/website.py             gets the published list
    pipeline/website.py maps.json   takes a file

Run it after a release brought new maps, and commit the result. It needs only Python.
"""
import gzip
import html
import json
import math
import os
import sys
import urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
PAGE = os.path.join(ROOT, "docs/index.html")
PICTURE = os.path.join(ROOT, "docs/site/maps.svg")
LIST = "https://github.com/j23n/wayfinder/releases/download/maps/maps.json"
START, END = "<!-- maps: pipeline/website.py writes this -->", "<!-- /maps -->"
VIEW = -5.6, 35.9, 19.2, 55.3  # West, south, east and north of the picture, in degrees. Widen it once there are maps outside of it
WIDTH = 620
DETAIL = 0.6  # How much a line may move in the picture
SMALL = 1.5  # Islands and lakes smaller than this aren't in it
# The website's colors, and those of style.css for the list
LAND, SEA, FULL, MAIN = "#f1f0eb", "#9cc6d4", "#b3126b", "#dd9dc0"


def decode(text):
    """A polyline with six decimals, as [lon, lat]."""
    line, at, here = [], 0, [0, 0]
    while at < len(text):
        for axis in 0, 1:
            shift = value = 0
            while True:
                byte = ord(text[at]) - 63
                at += 1
                value |= (byte & 31) << shift
                shift += 5
                if byte < 32:
                    break
            here[axis] += ~(value >> 1) if value & 1 else value >> 1
        line.append((here[1] / 1e6, here[0] / 1e6))
    return line


def rings(info):
    """The outer edges of a map. One without a border is the whole box."""
    if info.get("border"):
        return [decode(polygon[0]) for polygon in info["border"]]
    w, s, e, n = info["bbox"]
    return [[(w, s), (e, s), (e, n), (w, n)]]


def inside(ring, x, y):
    found = False
    for (x1, y1), (x2, y2) in zip(ring, ring[1:] + ring[:1]):
        if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1) + x1:
            found = not found
    return found


def covered(maps, lon, lat):
    return any(inside(ring, lon, lat) for m in maps for ring in m["rings"])


def read(listed):
    """The published maps with their edges, without old ones that a newer map replaced."""
    latest = {m["info"]["id"]: m for m in sorted(listed["maps"], key=lambda m: m["info"]["format"])}
    maps = [{**m["info"], "rings": rings(m["info"]), "download": sum(f["download"] for f in m["files"])} for m in latest.values()]
    newest = [m for m in maps if m.get("border")]
    return newest + [m for m in maps if not m.get("border") and not covered(newest, m["start"]["lon"], m["start"]["lat"])]


# The picture

def mercator(lat):
    return math.degrees(math.asinh(math.tan(math.radians(lat))))


SCALE = WIDTH / (VIEW[2] - VIEW[0])
TOP = mercator(VIEW[3])
HEIGHT = round((TOP - mercator(VIEW[1])) * SCALE)


def project(ring):
    return [((lon - VIEW[0]) * SCALE, (TOP - mercator(max(-85, min(85, lat)))) * SCALE) for lon, lat in ring]


def clip(ring):
    """The part of a ring in the picture, and a little around it."""
    for axis, limit, sign in (0, -4, 1), (0, WIDTH + 4, -1), (1, -4, 1), (1, HEIGHT + 4, -1):
        kept = []
        for a, b in zip(ring[-1:] + ring[:-1], ring):
            a_in, b_in = (a[axis] - limit) * sign >= 0, (b[axis] - limit) * sign >= 0
            if a_in != b_in:
                t = (limit - a[axis]) / (b[axis] - a[axis])
                kept.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
            if b_in:
                kept.append(b)
        ring = kept
        if not ring:
            break
    return ring


def simple(line):
    """Douglas and Peucker's: leaves out points that change nothing that anyone sees."""
    keep, parts = {0, len(line) - 1}, [(0, len(line) - 1)]
    while parts:
        a, b = parts.pop()
        (x1, y1), (x2, y2) = line[a], line[b]
        length = math.hypot(x2 - x1, y2 - y1)
        far, at = DETAIL, None
        for i in range(a + 1, b):
            x, y = line[i]
            d = abs((x2 - x1) * (y1 - y) - (x1 - x) * (y2 - y1)) / length if length else math.hypot(x - x1, y - y1)
            if d > far:
                far, at = d, i
        if at:
            keep.add(at)
            parts += (a, at), (at, b)
    return [line[i] for i in sorted(keep)]


def path(found):
    """An SVG path of rings in degrees."""
    d = ""
    for ring in found:
        ring = clip(project(ring))
        if len(ring) < 3 or max(max(p[i] for p in ring) - min(p[i] for p in ring) for i in (0, 1)) < SMALL:
            continue
        ring = simple(ring + ring[:1])[:-1]
        if len(ring) > 2:
            d += "M" + "L".join(f"{x:.1f} {y:.1f}" for x, y in ring) + "Z"
    return d


def picture(maps, networks, regions, world):
    """The land, the countries with main roads and trains, the maps, and the sea on top, so that the coast is the same everywhere."""
    sea = [ring for f in world if f["properties"]["t"] == "sea" for ring in f["geometry"]["coordinates"]]
    main = [polygon[0] for f in regions if f["properties"]["country"] in networks for polygon in f["geometry"]["coordinates"]]
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {HEIGHT}" width="{WIDTH}" height="{HEIGHT}">
<path fill="{LAND}" d="M0 0H{WIDTH}V{HEIGHT}H0Z"/>
<path fill="{MAIN}" stroke="{MAIN}" stroke-width=".8" d="{path(main)}"/>
<path fill="{FULL}" stroke="#fff" stroke-width=".7" stroke-linejoin="round" d="{path(ring for m in maps for ring in m['rings'])}"/>
<path fill="{SEA}" d="{path(sea)}"/>
</svg>
"""


# The list

def megabytes(size):
    return round(size / 1e7) * 10


def words(maps, networks, regions):
    names = sorted({m["country"] for m in maps} | set(networks))
    whole = {c for c in names if all(covered(maps, f["properties"]["start"]["lon"], f["properties"]["start"]["lat"]) for f in regions if f["properties"]["country"] == c)}
    rows = []
    for country in sorted(names, key=lambda c: (c not in whole, c not in {m["country"] for m in maps}, c)):
        mine = [m for m in maps if m["country"] == country]
        if not mine:
            rows.append(f"""<li class="main"><h3>{html.escape(country)}</h3><p>Main roads and trains, for long trips.</p></li>""")
            continue
        if len(mine) == 1:
            rows.append(f"""<li><h3>{html.escape(country)}</h3><p>{html.escape(mine[0]["name"])}.</p></li>""")
            continue
        # Without the state in front, as in "Bavaria: Lower Bavaria"
        names_of = "".join(f"<li>{html.escape(n)}</li>" for n in sorted(m["name"].split(": ")[-1] for m in mine))
        rows.append(f"""<li><h3>{html.escape(country)}</h3><p>{'The whole country' if country in whole else 'Parts of the country'}, in {len(mine)} maps.</p><details><summary>See all {len(mine)}</summary><ul>{names_of}</ul></details></li>""")
    sizes = sorted(m["download"] for m in maps)
    size = f"Most maps are {megabytes(sizes[len(sizes) // 10])} to {megabytes(sizes[len(sizes) * 9 // 10])} MB to download, with timetables, trails and articles."
    return "\n          ".join(rows), size, names


def write(page, maps, networks, regions):
    rows, size, names = words(maps, networks, regions)
    text = f"""{START}
      <img loading="lazy" src="site/maps.svg" width="{WIDTH}" height="{HEIGHT}" alt="A map of Europe with the areas that have a map, in {html.escape(', '.join(names))}">
      <div>
        <ul class="countries">
          {rows}
        </ul>
        <p class="small">{size}</p>
      </div>
      {END}"""
    before, rest = page.split(START)
    return before + text + rest.split(END)[1]


def main():
    listed = json.load(open(sys.argv[1]) if len(sys.argv) > 1 else urllib.request.urlopen(LIST))
    regions = json.load(open(os.path.join(ROOT, "pipeline/regions.geojson")))["features"]
    world = json.load(gzip.open(os.path.join(ROOT, "App/Resources/Style/world.json.gz")))["features"]
    page = open(PAGE, encoding="utf-8").read()
    maps, networks = read(listed), sorted(n["info"]["country"] for n in listed.get("networks", []))
    open(PAGE, "w", encoding="utf-8").write(write(page, maps, networks, regions))
    open(PICTURE, "w", encoding="utf-8").write(picture(maps, networks, regions, world))
    print(f"The website has {len(maps)} maps, and the main roads and trains of {len(networks)} countries")


if __name__ == "__main__":
    main()
