#!/usr/bin/env python3
"""Builds one area's offline map, everything the app needs for it, into TestMaps/<area> or Maps/<area>.

    pipeline/build.py gordes                      downloads the OpenStreetMap extract first
    pipeline/build.py gordes --osm file.osm.pbf   uses one you have
    pipeline/build.py gordes --only map places    rebuilds some parts
    pipeline/build.py gordes --only timetable     needs no OpenStreetMap file
"""
import argparse
import datetime
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
PARTS = ["map", "directions", "places", "timetable"]
FILES = {"map": "map.mbtiles", "directions": "routing.tar", "places": "places.sqlite", "timetable": "timetable"}


def run(*cmd, **kw):
    print("  $", " ".join(str(c) for c in cmd)[:160], flush=True)
    subprocess.run([str(c) for c in cmd], check=True, **kw)


def size(path):
    """The bytes of a file, or of all files in a folder."""
    if os.path.isfile(path):
        return os.path.getsize(path)
    return sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(path) for f in fs)


def newest(url):
    """An address with <version> in it gets the newest one that TPER's list has for the file."""
    if "<version>" not in url:
        return url
    name = re.search(r"filename=(\w+)", url)[1]
    page = urllib.request.urlopen("https://solweb.tper.it/web/tools/open-data/open-data.aspx").read().decode("utf-8", "replace")
    return url.replace("<version>", max(re.findall(rf"filename={name}&amp;version=(\d+)", page)))


def fetch(url, path):
    if not os.path.exists(path):
        print("  downloading", url, flush=True)
        urllib.request.urlretrieve(url, path + ".part")
        os.rename(path + ".part", path)
    return path


def feed_file(feed):
    """What an operator's file is called on this computer."""
    return "".join(c if c.isalnum() else "-" for c in feed["name"]) + (".xml.gz" if feed.get("format") == "netex" else ".zip")


def cut(src, area, work, margin, name):
    w, s, e, n = area["bbox"]
    out = os.path.join(work, name)
    if not os.path.exists(out) or os.path.getmtime(out) < os.path.getmtime(src):
        box = f"{w - margin},{s - margin},{e + margin},{n + margin}"
        run("osmium", "extract", "-s", "smart", "-S", "types=any", "-b", box, src, "-o", out, "--overwrite", "--no-progress")
    return out


def kinds_lua(path):
    kinds = json.load(open(os.path.join(ROOT, "Kit/Sources/WayfinderKit/Resources/kinds.json")))
    from places import NAMELESS_OK
    skip = {"bench", "water"}
    lines, keys = [], []
    for i, k in enumerate(kinds):
        if k["id"] in skip:
            continue
        for rule in k["match"]:
            key = rule.split("=")[0]
            keys.append(key) if key not in keys else None
            lines.append(f'["{rule}"]={{id="{k["id"]}",group="{k["group"]}",rank={k["rank"]},order={i},nameless={"true" if k["id"] in NAMELESS_OK else "false"}}}')
    with open(path, "w") as f:
        f.write("KIND_KEYS={" + ",".join(f'"{k}"' for k in keys) + "}\nKIND_RULES={" + ",\n".join(lines) + "}\n")


def heights(area, work):
    """The heights around an area, as files of one degree each."""
    folder = os.path.join(work, "heights")
    w, s, e, n = area["bbox"]
    m = 0.1
    files = []
    for lat in range(math.floor(s - m), math.floor(n + m) + 1):
        for lon in range(math.floor(w - m), math.floor(e + m) + 1):
            row = f"{'N' if lat >= 0 else 'S'}{abs(lat):02d}"
            name = f"{row}/{row}{'E' if lon >= 0 else 'W'}{abs(lon):03d}.hgt.gz"
            os.makedirs(os.path.join(folder, row), exist_ok=True)
            files.append(fetch(f"https://elevation-tiles-prod.s3.amazonaws.com/skadi/{name}", os.path.join(folder, name)))
    return folder, files


def contours(area, work):
    """Lines of the same height, every 100 m and every 20 m in between. Smoothed a little, or trees and houses make them ragged."""
    _, files = heights(area, work)
    w, s, e, n = area["bbox"]
    box = [w - 0.02, s - 0.02, e + 0.02, n + 0.02]
    at = lambda name: os.path.join(work, name)
    run("gdalwarp", "-q", "-overwrite", "-te", *box, "-tr", 1 / 1800, 1 / 1800, "-r", "average", "-ot", "Float32", *("/vsigzip/" + f for f in files), at("coarse.tif"))
    run("gdalwarp", "-q", "-overwrite", "-tr", 1 / 3600, 1 / 3600, "-r", "cubicspline", at("coarse.tif"), at("smooth.tif"))
    run("gdal_contour", "-q", "-a", "ele", "-i", 20, at("smooth.tif"), at("contours.shp"))
    for name, rule in (("contours-100", "="), ("contours-20", "<>")):
        run("ogr2ogr", "-q", "-overwrite", "-dialect", "sqlite", "-sql", f"SELECT geometry, CAST(ele AS INTEGER) AS ele FROM contours WHERE CAST(ele AS INTEGER) % 100 {rule} 0",
            at(name + ".shp"), at("contours.shp"))


def ground(osm, area, work):
    """Land and sea in the area's box, from the coast in OpenStreetMap: land is on the left of each line. The world
    around the maps has a coast too, but it's kilometers off. The usual files with all the world's land are 800 MB."""
    import osmium
    import shapefile
    from shapely.geometry import LineString, Point, box
    from shapely.ops import polygonize, unary_union
    w, s, e, n = area["bbox"]
    frame = box(w - 0.02, s - 0.02, e + 0.02, n + 0.02)
    coast = []
    for way in osmium.FileProcessor(osm).with_locations().with_filter(osmium.filter.KeyFilter("natural")):
        if way.is_way() and way.tags["natural"] == "coastline":
            points = [(x.location.lon, x.location.lat) for x in way.nodes if x.location.valid()]
            if len(points) > 1:
                coast.append(LineString(points))
    votes = []
    lines = unary_union(coast + [frame.exterior])
    faces = [f for f in polygonize(lines) if frame.contains(f.representative_point())]
    for f in faces:
        land, sea, near = 0, 0, f.buffer(1e-7)
        for line in coast:
            if not line.intersects(near):
                continue
            c = list(line.coords)
            for (x1, y1), (x2, y2) in zip(c, c[1:]):
                size = math.hypot(x2 - x1, y2 - y1)
                if size < 1e-6:
                    continue
                mx, my, dx, dy = (x1 + x2) / 2, (y1 + y2) / 2, -(y2 - y1) / size * 1e-6, (x2 - x1) / size * 1e-6
                if f.contains(Point(mx + dx, my + dy)):
                    land += 1
                elif f.contains(Point(mx - dx, my - dy)):
                    sea += 1
        votes.append((f, "sea" if sea > land else "land"))
    for end in ("shp", "shx", "dbf"):  # The writer adds to files that are there
        if os.path.exists(os.path.join(work, "ground." + end)):
            os.remove(os.path.join(work, "ground." + end))
    with shapefile.Writer(os.path.join(work, "ground.shp"), shapeType=shapefile.POLYGON) as out:
        out.field("sea", "N", 1)  # tilemaker loses text
        for f, kind in votes:
            # A shapefile's outer rings go clockwise
            out.poly([list(f.exterior.coords)[::-1 if f.exterior.is_ccw else 1]] + [list(r.coords)[::1 if r.is_ccw else -1] for r in f.interiors])
            out.record(int(kind == "sea"))
    print(f"  ground: {sum(k == 'land' for _, k in votes)} pieces of land, {sum(k == 'sea' for _, k in votes)} of sea", flush=True)


def build_map(osm, area, out, work):
    kinds = os.path.join(work, "kinds.lua")
    kinds_lua(kinds)
    contours(area, work)
    ground(osm, area, work)
    # The config names these files, which are in the work folder.
    config = os.path.join(work, "config.json")
    with open(f"{HERE}/tiles/config.json") as f, open(config, "w") as g:
        g.write(f.read().replace('"contours-', f'"{work}/contours-').replace('"ground.', f'"{work}/ground.'))
    box = ",".join(map(str, area["bbox"]))
    if os.path.exists(out):
        os.remove(out)
    run(os.environ.get("TILEMAKER", "tilemaker"), "--input", osm, "--output", out, "--skip-integrity", "--bbox", box, "--config", config,
        "--process", f"{HERE}/tiles/process.lua", stdout=subprocess.DEVNULL, env={**os.environ, "WAYFINDER_KINDS": kinds})
    import trim
    trim.trim(out, area["bbox"])


def build_directions(osm, area, out, work):
    tiles = os.path.join(work, "valhalla")
    shutil.rmtree(tiles, ignore_errors=True)
    os.makedirs(tiles)
    config = json.loads(subprocess.run(["valhalla_build_config", "--mjolnir-tile-dir", tiles, "--additional-data-elevation", heights(area, work)[0],
                                        "--mjolnir-concurrency", str(os.cpu_count())], check=True, capture_output=True, text=True).stdout)
    config["mjolnir"].pop("tile_extract", None)
    config["mjolnir"].pop("traffic_extract", None)
    path = os.path.join(work, "valhalla.json")
    json.dump(config, open(path, "w"))
    with open(os.path.join(work, "valhalla.log"), "w") as log:
        run("valhalla_build_tiles", "-c", path, osm, stdout=log, stderr=log)
    if os.path.exists(out):
        os.remove(out)
    names = sorted(os.path.relpath(os.path.join(d, f), tiles) for d, _, fs in os.walk(tiles) for f in fs if f.endswith(".gph"))
    run("tar", "-cf", out, "-C", tiles, *names)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("area")
    p.add_argument("--osm")
    p.add_argument("--date", help="the day the OpenStreetMap file is from, when it doesn't say")
    p.add_argument("--only", nargs="+", choices=PARTS, default=PARTS)
    p.add_argument("--work", default=os.path.join(ROOT, ".build/maps"))
    p.add_argument("--out", help="the folder for the map's folder: TestMaps for a map that the tests use, else Maps")
    p.add_argument("--feeds", help="a folder with the operators' files, to take instead of downloading them")
    a = p.parse_args()
    tests = os.path.join(ROOT, "TestMaps")
    a.out = a.out or (tests if os.path.isdir(os.path.join(tests, a.area)) else os.path.join(ROOT, "Maps"))
    area = next(x for x in json.load(open(os.path.join(HERE, "areas.json"))) if x["id"] == a.area)
    work, out = os.path.join(a.work, a.area), os.path.join(a.out, a.area)
    os.makedirs(work, exist_ok=True)
    os.makedirs(out, exist_ok=True)
    from_osm = set(a.only) != {"timetable"}
    if from_osm:
        src = a.osm or fetch(area["osm"], os.path.join(work, "source.osm.pbf"))
        # Directions and outlines need a little more than the area itself.
        osm = cut(src, area, work, 0.03, "area.osm.pbf")
    path = lambda part: os.path.join(out, FILES[part])
    if "map" in a.only:
        build_map(osm, area, path("map"), work)
    if "directions" in a.only:
        build_directions(osm, area, path("directions"), work)
    if "places" in a.only:
        import places
        places.build(osm, area, path("places"))
    ends = None
    if "timetable" in a.only:
        import timetable
        feeds = []
        for f in area["timetables"]:
            if a.feeds:
                feeds.append(dict(f, path=os.path.join(a.feeds, feed_file(f))))
            else:
                feeds.append(dict(f, path=fetch(newest(f["url"]), os.path.join(work, datetime.date.today().isoformat() + "-" + feed_file(f)))))
        ends = timetable.build(feeds, area, path("timetable"), work, run)
    old = {}
    manifest = os.path.join(out, "manifest.json")
    if os.path.exists(manifest):
        old = json.load(open(manifest))
    date = old.get("date", datetime.date.today().isoformat())
    if from_osm:
        stamp = subprocess.run(["osmium", "fileinfo", "-g", "header.option.osmosis_replication_timestamp", src], capture_output=True, text=True).stdout.strip()
        date = (a.date or stamp or datetime.datetime.fromtimestamp(os.path.getmtime(src)).isoformat())[:10]
    info = {"format": 3, "id": area["id"], "name": area["name"], "country": area["country"], "bbox": area["bbox"], "start": area["start"],
            "timezone": area["timezone"], "date": date,
            "sizes": {part: size(path(part)) for part in PARTS if os.path.exists(path(part))},
            "timetables": ends or old.get("timetables", []), "timetables_from": datetime.date.today().isoformat() if ends else old.get("timetables_from", "")}
    with open(manifest, "w") as f:
        json.dump(info, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(json.dumps(info["sizes"]))


if __name__ == "__main__":
    main()
