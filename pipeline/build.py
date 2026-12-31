#!/usr/bin/env python3
"""Builds one area's offline map, everything the app needs for it, into App/Maps/<area> or Maps/<area>.

    pipeline/build.py gordes                      downloads the OpenStreetMap extract first
    pipeline/build.py gordes --osm file.osm.pbf   uses one you have
    pipeline/build.py gordes --only map places    rebuilds some parts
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


def build_map(osm, area, out, work):
    kinds = os.path.join(work, "kinds.lua")
    kinds_lua(kinds)
    contours(area, work)
    # The config names the lines' files, which are in the work folder.
    config = os.path.join(work, "config.json")
    with open(f"{HERE}/tiles/config.json") as f, open(config, "w") as g:
        g.write(f.read().replace('"contours-', f'"{work}/contours-'))
    box = ",".join(map(str, area["bbox"]))
    if os.path.exists(out):
        os.remove(out)
    run(os.environ.get("TILEMAKER", "tilemaker"), "--input", osm, "--output", out, "--skip-integrity", "--bbox", box, "--config", config,
        "--process", f"{HERE}/tiles/process.lua", stdout=subprocess.DEVNULL, env={**os.environ, "WAYFINDER_KINDS": kinds})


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
    p.add_argument("--out", help="the folder for the map's folder: App/Maps for a map that comes with the app, else Maps")
    a = p.parse_args()
    inside = os.path.join(ROOT, "App/Maps")
    a.out = a.out or (inside if os.path.isdir(os.path.join(inside, a.area)) else os.path.join(ROOT, "Maps"))
    area = next(x for x in json.load(open(os.path.join(HERE, "areas.json"))) if x["id"] == a.area)
    work, out = os.path.join(a.work, a.area), os.path.join(a.out, a.area)
    os.makedirs(work, exist_ok=True)
    os.makedirs(out, exist_ok=True)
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
            name = "".join(c if c.isalnum() else "-" for c in f["name"]) + (".xml.gz" if f.get("format") == "netex" else ".zip")
            path_ = os.path.join(work, datetime.date.today().isoformat() + "-" + name)
            feeds.append(dict(f, path=fetch(newest(f["url"]), path_)))
        ends = timetable.build(feeds, area, path("timetable"), work, run)
    stamp = subprocess.run(["osmium", "fileinfo", "-g", "header.option.osmosis_replication_timestamp", src], capture_output=True, text=True).stdout.strip()
    date = (a.date or stamp or datetime.datetime.fromtimestamp(os.path.getmtime(src)).isoformat())[:10]
    old = {}
    manifest = os.path.join(out, "manifest.json")
    if os.path.exists(manifest):
        old = json.load(open(manifest))
    info = {"format": 3, "id": area["id"], "name": area["name"], "country": area["country"], "bbox": area["bbox"], "start": area["start"],
            "timezone": area["timezone"], "date": date if set(a.only) & {"map", "places", "directions"} else old.get("date", date),
            "sizes": {part: size(path(part)) for part in PARTS if os.path.exists(path(part))},
            "timetables": ends or old.get("timetables", [])}
    with open(manifest, "w") as f:
        json.dump(info, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(json.dumps(info["sizes"]))


if __name__ == "__main__":
    main()
