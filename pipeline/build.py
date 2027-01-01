#!/usr/bin/env python3
"""Builds one area's offline map, everything the app needs for it, into TestMaps/<area> or Maps/<area>.

    pipeline/build.py gordes                      downloads the OpenStreetMap extract first
    pipeline/build.py gordes --osm file.osm.pbf   uses one you have
    pipeline/build.py gordes --only map places    rebuilds some parts
    pipeline/build.py gordes --only timetable     needs no OpenStreetMap file
    pipeline/build.py gordes --only articles      nor does this
    pipeline/build.py gordes --keep               leaves the working files there, so that the next build downloads less

It works in .build/maps/<area>. At the end only the operators' files stay there, because older ones can't be downloaded
again. All areas share .build/maps/heights, so that stays too.

The areas are in areas.json and regions.geojson. release.py builds the regions, and finds their timetables.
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
FORMAT = 4  # Pack.swift has the newest that the app can read
PARTS = ["map", "directions", "places", "trails", "railways", "timetable", "articles"]
FILES = {"map": "map.mbtiles", "directions": "routing.tar", "places": "places.sqlite", "trails": "trails.sqlite", "railways": "railways.sqlite", "timetable": "timetable", "articles": "articles.sqlite"}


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
        part = f"{path}.{os.getpid()}.part"  # Several areas may be built at once
        urllib.request.urlretrieve(url, part)
        os.rename(part, path)
    return path


def feed_file(feed):
    """What an operator's file is called on this computer."""
    return "".join(c if c.isalnum() else "-" for c in feed["name"]) + (".xml.gz" if feed.get("format") == "netex" else ".zip")


def areas():
    """Everything that has a map."""
    import regions
    return json.load(open(os.path.join(HERE, "areas.json"))) + regions.load()


def lines(border):
    """A border as the manifest has it: for each polygon its outer line and then its holes, in the format of Google's
    polylines with six decimals."""
    def line(points):
        out, last = [], (0, 0)
        for x, y in points:
            at = (round(y * 1e6), round(x * 1e6))
            for v in (at[0] - last[0], at[1] - last[1]):
                v = ~(v << 1) if v < 0 else v << 1
                while v >= 0x20:
                    out.append(chr((0x20 | v & 0x1F) + 63))
                    v >>= 5
                out.append(chr(v + 63))
            last = at
        return "".join(out)
    return [[line(p.exterior.coords)] + [line(r.coords) for r in p.interiors] for p in border.geoms]


def about(area):
    """What a manifest says about an area itself."""
    return {"format": FORMAT, "id": area["id"], "name": area["name"], "country": area["country"], **({"region": area["region"]} if area.get("region") else {}), "bbox": area["bbox"],
            **({"border": lines(area["border"])} if area.get("border") else {}), "start": area["start"], "timezone": area["timezone"]}


def cut(src, wanted, margin=0.01):
    """Cuts areas out of an OpenStreetMap file. `wanted` has the area for each new file. Directions and outlines need a
    little more than the area itself."""
    from shapely.geometry import box, mapping
    with tempfile.TemporaryDirectory() as work:
        extracts = []
        for i, (out, area) in enumerate(wanted.items()):
            shape = os.path.join(work, f"{i}.geojson")
            border = area["border"].buffer(margin).simplify(margin / 10) if area.get("border") else box(*area["bbox"]).buffer(margin, join_style="mitre")
            with open(shape, "w") as f:
                json.dump({"type": "Feature", "properties": {}, "geometry": mapping(border)}, f)
            extracts.append({"output": os.path.basename(out) + ".part.osm.pbf", "directory": os.path.dirname(os.path.abspath(out)), "polygon": {"file_name": shape, "file_type": "geojson"}})
        config = os.path.join(work, "config.json")
        with open(config, "w") as f:
            json.dump({"extracts": [{"output": os.path.join(e.pop("directory"), e.pop("output")), **e} for e in extracts]}, f)
        run("osmium", "extract", "-s", "smart", "-S", "types=any", "-c", config, src, "--overwrite", "--no-progress")
        for out in wanted:
            os.replace(out + ".part.osm.pbf", out)


def kinds_lua(path):
    kinds = json.load(open(os.path.join(ROOT, "Kit/Sources/WayfinderKit/Resources/kinds.json")))
    from places import NAMELESS_OK
    # A river, a canal and a coast have their names on the map already
    skip = {"bench", "water", "river", "canal", "coast"}
    tables = {"match": ({}, []), "notable": ({}, [])}  # The keys of each, in order, and the rules
    for i, k in enumerate(kinds):
        if k["id"] in skip:
            continue
        for field, (keys, lines) in tables.items():
            for rule in k.get(field, []):
                keys[rule.split("=")[0]] = True
                lines.append(f'["{rule}"]={{id="{k["id"]}",group="{k["group"]}",rank={k["rank"]},order={i},nameless={"true" if k["id"] in NAMELESS_OK else "false"}}}')
    with open(path, "w") as f:
        for name, (keys, lines) in zip(("KIND", "NOTABLE"), tables.values()):
            f.write(f"{name}_KEYS={{" + ",".join(f'"{k}"' for k in keys) + f"}}\n{name}_RULES={{" + ",\n".join(lines) + "}\n")


def height(lat, lon, work):
    """The file with the heights of one degree. All areas share the folder."""
    row = f"{'N' if lat >= 0 else 'S'}{abs(lat):02d}"
    name = f"{row}/{row}{'E' if lon >= 0 else 'W'}{abs(lon):03d}.hgt.gz"
    path = os.path.join(os.path.dirname(work), "heights", name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    return fetch(f"https://elevation-tiles-prod.s3.amazonaws.com/skadi/{name}", path)


def heights(area, work):
    """The heights around an area, as files of one degree each."""
    w, s, e, n = area["bbox"]
    m = 0.1
    files = []
    for lat in range(math.floor(s - m), math.floor(n + m) + 1):
        for lon in range(math.floor(w - m), math.floor(e + m) + 1):
            files.append(height(lat, lon, work))
    return os.path.join(os.path.dirname(work), "heights"), files


def contours(area, work):
    """Lines of the same height, every 100 m and every 20 m in between. Smoothed a little, or trees and houses make them ragged.
    The heights go on under the sea, which needs no lines. Points that are less than 3 m off a straight line go, before the lines
    are cut into tiles, or they wouldn't meet at the edges."""
    _, files = heights(area, work)
    w, s, e, n = area["bbox"]
    box = [w - 0.02, s - 0.02, e + 0.02, n + 0.02]
    at = lambda name: os.path.join(work, name)
    run("gdalwarp", "-q", "-overwrite", "-te", *box, "-tr", 1 / 1800, 1 / 1800, "-r", "average", "-ot", "Float32", *("/vsigzip/" + f for f in files), at("coarse.tif"))
    run("gdalwarp", "-q", "-overwrite", "-tr", 1 / 3600, 1 / 3600, "-r", "cubicspline", at("coarse.tif"), at("smooth.tif"))
    run("gdal_contour", "-q", "-a", "ele", "-i", 20, at("smooth.tif"), at("contours.shp"))
    for name, rule in (("contours-100", "="), ("contours-20", "<>")):
        run("ogr2ogr", "-q", "-overwrite", "-simplify", 0.00003, "-dialect", "sqlite", "-sql", f"SELECT geometry, CAST(ele AS INTEGER) AS ele FROM contours WHERE ele > 0 AND CAST(ele AS INTEGER) % 100 {rule} 0",
            at(name + ".shp"), at("contours.shp"))
    for name in ("coarse.tif", "smooth.tif", "contours.shp", "contours.shx", "contours.dbf", "contours.prj"):  # Up to 2 GB
        if os.path.exists(at(name)):
            os.remove(at(name))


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


def main_places(path, metro, fetches):
    """What mains.py finds in a map's places.sqlite. `metro` are the stations without trains. Without what it finds, the app shows all stations and no sights when someone zooms out."""
    import articles
    import mains
    try:
        if os.path.exists(path):
            return mains.find(path, metro, ask=articles.wikidata if fetches else None)
        error = "It has no places.sqlite yet"
    except (OSError, EOFError, ValueError) as e:
        error = e
    print(f"  LOOK: the map doesn't know its main sights, stations and neighborhoods. {error}", flush=True)
    return None


def build_map(osm, area, out, work, cores, lines, known):
    """`lines` are the area's railways, and `known` its main places."""
    import mains
    import railways
    kinds = os.path.join(work, "kinds.lua")
    kinds_lua(kinds)
    with open(kinds, "a") as f:
        f.write("DOTS={" + ",".join(f'["{id}"]=true' for id in lines.drawn()) + "}\n")
        f.write("BOATS={" + ",".join(f'["{id}"]=true' for id in sorted(lines.boats)) + "}\n")
        if known is not None:
            f.write(mains.lua(known))
    mains.write_layers(known or [], work, lines.drawn())
    railways.write_layers(lines, work)
    contours(area, work)
    ground(osm, area, work)
    # The config names these files, which are in the work folder.
    config = os.path.join(work, "config.json")
    with open(f"{HERE}/tiles/config.json") as f, open(config, "w") as g:
        g.write(f.read().replace('"contours-', f'"{work}/contours-').replace('"ground.', f'"{work}/ground.')
                .replace('"source": "railways', f'"source": "{work}/railways').replace('"source": "stations', f'"source": "{work}/stations').replace('"source": "badges', f'"source": "{work}/badges').replace('"source": "mains', f'"source": "{work}/mains'))
    box = ",".join(map(str, area["bbox"]))
    if os.path.exists(out):
        os.remove(out)
    run(os.environ.get("TILEMAKER", "tilemaker"), "--input", osm, "--output", out, "--skip-integrity", "--threads", cores, "--bbox", box, "--config", config,
        "--process", f"{HERE}/tiles/process.lua", stdout=subprocess.DEVNULL, env={**os.environ, "WAYFINDER_KINDS": kinds})
    import trim
    trim.trim(out, area["bbox"], area.get("border"))


def build_directions(osm, area, out, work, cores, hills=True):
    """Without `hills`, the time on foot and by bike doesn't count them, and no heights are needed."""
    tiles = os.path.join(work, "valhalla")
    shutil.rmtree(tiles, ignore_errors=True)
    os.makedirs(tiles)
    config = json.loads(subprocess.run(["valhalla_build_config", "--mjolnir-tile-dir", tiles, "--mjolnir-concurrency", str(cores),
                                        *(["--additional-data-elevation", heights(area, work)[0]] if hills else [])], check=True, capture_output=True, text=True).stdout)
    config["mjolnir"].pop("tile_extract", None)
    config["mjolnir"].pop("traffic_extract", None)
    if not hills:
        config["additional_data"].pop("elevation", None)
    path = os.path.join(work, "valhalla.json")
    json.dump(config, open(path, "w"))
    with open(os.path.join(work, "valhalla.log"), "w") as log:
        run("valhalla_build_tiles", "-c", path, osm, stdout=log, stderr=log)
    if os.path.exists(out):
        os.remove(out)
    names = sorted(os.path.relpath(os.path.join(d, f), tiles) for d, _, fs in os.walk(tiles) for f in fs if f.endswith(".gph"))
    run("tar", "-cf", out, "-C", tiles, *names)
    shutil.rmtree(tiles)


def tidy(work, keeps):
    """Deletes what a build worked with, but for the files in `keeps`."""
    for name in os.listdir(work):
        path = os.path.join(work, name)
        if os.path.isdir(path):
            shutil.rmtree(path)
        elif not keeps(name):
            os.remove(path)
    if not os.listdir(work):
        os.rmdir(work)


def given_feeds(given, area):
    """The operators' files that --feeds names, as a list in JSON or as a folder. None are when they are to be downloaded."""
    if not given:
        return []
    if os.path.isfile(given):
        with open(given) as f:
            return json.load(f)
    return [dict(f, path=os.path.join(given, feed_file(f))) for f in area.get("timetables", [])]


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("area")
    p.add_argument("--osm", help="an OpenStreetMap file to take instead of downloading one")
    p.add_argument("--is-cut", action="store_true", help="the OpenStreetMap file has only the area already")
    p.add_argument("--date", help="the day the OpenStreetMap file is from, when it doesn't say")
    p.add_argument("--only", nargs="+", choices=PARTS, default=PARTS)
    p.add_argument("--work", default=os.path.join(ROOT, ".build/maps"))
    p.add_argument("--out", help="the folder for the map's folder: TestMaps for a map that the tests use, else Maps")
    p.add_argument("--feeds", help="a folder with the operators' files, to take instead of downloading them, or a list in JSON of a region's")
    p.add_argument("--stored-pictures", action="store_true", help="takes the pictures that were fetched before, and asks nobody for more")
    p.add_argument("--stored-articles", action="store_true", help="takes the articles that were fetched before, and doesn't sign in for more")
    p.add_argument("--keep", action="store_true", help="leaves the working files there, such as the OpenStreetMap file, so that the next build downloads less")
    p.add_argument("--cores", type=int, default=os.cpu_count(), help="how many cores tilemaker and Valhalla may use. The other steps use one")
    a = p.parse_args()
    tests = os.path.join(ROOT, "TestMaps")
    a.out = a.out or (tests if os.path.isdir(os.path.join(tests, a.area)) else os.path.join(ROOT, "Maps"))
    area = next(x for x in areas() if x["id"] == a.area)
    work, out = os.path.join(a.work, a.area), os.path.join(a.out, a.area)
    os.makedirs(work, exist_ok=True)
    os.makedirs(out, exist_ok=True)
    from_osm = bool(set(a.only) - {"timetable", "articles"})
    if from_osm:
        src = osm = a.osm or fetch(area["osm"], os.path.join(work, "source.osm.pbf"))
        if not a.is_cut:
            osm = os.path.join(work, "area.osm.pbf")
            if not os.path.exists(osm) or os.path.getmtime(osm) < os.path.getmtime(src):
                cut(src, {osm: area})
    path = lambda part: os.path.join(out, FILES[part])
    if "places" in a.only:
        import places
        places.build(osm, area, path("places"))
    if {"map", "railways"} & set(a.only):
        import railways
        lines = railways.Map(railways.read(osm), railways.boats([f["path"] for f in given_feeds(a.feeds, area) if os.path.exists(f["path"])]))
        if "railways" in a.only:
            railways.build(lines, area, path("railways"))
        if "map" in a.only:
            build_map(osm, area, path("map"), work, a.cores, lines, main_places(path("places"), lines.metro, not a.stored_pictures))
    if "directions" in a.only:
        build_directions(osm, area, path("directions"), work, a.cores)
    crossed = None
    if area.get("border") and from_osm and all(os.path.exists(path(part)) for part in ("places", "directions")):
        import crossings
        points = crossings.find(osm, area, areas())
        crossings.save(points, path("places"))
        crossed = crossings.summary(points, path("directions"))
    if "trails" in a.only:
        import trails
        trails.build(osm, area, path("trails"), lambda lat, lon: height(lat, lon, work))
    if "articles" in a.only:
        import articles
        import pictures
        articles.build(path("places"), area["country"], path("articles"), fetches=not a.stored_articles, pictures=lambda places, has: pictures.get(places, has=has, fetches=not a.stored_pictures))
    ends = None
    if "timetable" in a.only:
        import timetable
        feeds = given_feeds(a.feeds, area)
        if not a.feeds:
            feeds = [dict(f, path=fetch(newest(f["url"]), os.path.join(work, datetime.date.today().isoformat() + "-" + feed_file(f)))) for f in area.get("timetables", [])]
        ends = timetable.build(feeds, area, path("timetable"), work, run) if feeds else []
        if a.feeds and os.path.isfile(a.feeds):
            with open(a.feeds, "w") as f:
                json.dump(feeds, f, ensure_ascii=False)
    old = {}
    manifest = os.path.join(out, "manifest.json")
    if os.path.exists(manifest):
        old = json.load(open(manifest))
    date = old.get("date", datetime.date.today().isoformat())
    if from_osm:
        stamp = subprocess.run(["osmium", "fileinfo", "-g", "header.option.osmosis_replication_timestamp", src], capture_output=True, text=True).stdout.strip()
        date = (a.date or stamp or datetime.datetime.fromtimestamp(os.path.getmtime(src)).isoformat())[:10]
    info = {**about(area), "date": date,
            "sizes": {part: size(path(part)) for part in PARTS if os.path.exists(path(part))},
            "timetables": old.get("timetables", []) if ends is None else ends, "timetables_from": old.get("timetables_from", "") if ends is None else datetime.date.today().isoformat()}
    crossed = crossed or old.get("crossings")
    if crossed:
        info["crossings"] = crossed
    with open(manifest, "w") as f:
        json.dump(info, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print(json.dumps(info["sizes"]))
    if not a.keep:
        operators = tuple("-" + feed_file(f) for f in area.get("timetables", []))
        tidy(work, lambda name: bool(operators) and name.endswith(operators))


if __name__ == "__main__":
    main()
