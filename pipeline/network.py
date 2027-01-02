"""A country's network: its main roads and all its trains in one small download, for long trips through regions whose maps
aren't on the device. Streets, buses and places are only in those maps. release.py makes it once a country's maps are done.

It's a folder like a map's, with `manifest.json`, `routing.tar` and `timetable/`. The manifest's `regions` are those of the
country's maps, with their borders and crossings, so the app can plan a drive through them without the list of maps.
"""
import json
import os
import re
import shutil
import tempfile

import build
import changes
import check
import crossings
import regions
import transit

BEND = 0.0003  # Degrees that a train's way may be off, about 30 m
PORT = 0.02  # Degrees around a car ferry's port with all roads, about 2 km
LOST = 0.25  # Of the drives between its regions' largest towns. More without a way is a problem. Islands have some


def area(country, every):
    """A country as an area, like those in regions.geojson."""
    from shapely import unary_union
    here = [r for r in every if r["country"] == country]
    border = unary_union([r["border"].buffer(0) for r in here])
    return {"id": "network-" + re.sub("[^a-z]+", "-", country.lower()), "name": country, "country": country, "border": border, "bbox": [round(v, 4) for v in border.bounds],
            "start": here[0]["start"], "timezone": here[0]["timezone"]}


def split(path, name, areas, countries, out, today):
    """Cuts up one of the operators' files for the regions, and its trains for the countries. Returns the IDs of those that got a part."""
    with tempfile.TemporaryDirectory() as folder:
        path = changes.apart(path, folder, today)
        parts = transit.split(path, name, areas, out, today)
        if countries:
            parts += transit.split(path, name, countries, out, today, only="train", bend=BEND)
        return parts


def main_roads(osm, out):
    """What is in `crossings.MAIN` out of a whole OpenStreetMap file, and every road around a car ferry's ports. Hardly any is on a main road."""
    import osmium
    from shapely import unary_union
    from shapely.geometry import Point, mapping
    kinds = ",".join(k + end for k in crossings.ROADS if k in crossings.MAIN and k != "ferry" for end in ("", "_link"))
    main, ports = out + ".main.osm.pbf", []
    build.run("osmium", "tags-filter", osm, "w/highway=" + kinds, "w/route=ferry", "-o", main, "--overwrite", "--no-progress")
    for w in osmium.FileProcessor(main, osmium.osm.NODE | osmium.osm.WAY).with_locations().with_filter(osmium.filter.EntityFilter(osmium.osm.WAY)).with_filter(osmium.filter.KeyFilter("route")):
        if (w.tags.get("motor_vehicle") or w.tags.get("motorcar") or "no") != "no":  # Most others are for people on foot
            ports += [(n.lon, n.lat) for n in (w.nodes[0], w.nodes[-1]) if n.location.valid()]
    if not ports:
        return os.replace(main, out)
    shape, near, roads = out + ".geojson", out + ".near.osm.pbf", out + ".ports.osm.pbf"
    with open(shape, "w") as f:
        json.dump({"type": "Feature", "properties": {}, "geometry": mapping(unary_union([Point(p).buffer(PORT, 4) for p in ports]))}, f)
    build.run("osmium", "extract", "-s", "complete_ways", "-p", shape, osm, "-o", near, "--overwrite", "--no-progress")
    every = ",".join(k + end for k in crossings.ROADS[:crossings.ROADS.index("service") + 1] for end in ("", "_link"))
    build.run("osmium", "tags-filter", near, "w/highway=" + every, "-o", roads, "--overwrite", "--no-progress")
    build.run("osmium", "merge", main, roads, "-o", out + ".new.osm.pbf", "--overwrite", "--no-progress")
    os.replace(out + ".new.osm.pbf", out)
    for path in (main, shape, near, roads):
        os.remove(path)


def make(country, osm, feeds, maps, out, old, work, cores, today):
    """Builds it from files with main roads, the trains that transit.py chose and the manifests of the country's maps. A region
    without a map is only what `build.about` says. Without `osm`, the roads stay those of `old`, the published one."""
    import timetable
    os.makedirs(work, exist_ok=True)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    path = lambda part: os.path.join(out, check.FILES[part])
    if osm:
        cuts = [os.path.join(work, f"{i}.osm.pbf") for i in range(len(osm))]
        for source, cut in zip(osm, cuts):
            build.cut(source, {cut: country})
        roads = os.path.join(work, "roads.osm.pbf")
        build.run("osmium", "merge", *cuts, "-o", roads, "--overwrite", "--no-progress")
        build.build_directions(roads, country, path("directions"), work, cores, hills=False)
        every = regions.load()
        points = lambda m: crossings.find(roads, next(r for r in every if r["id"] == m["id"]), every)
    else:
        shutil.copy(os.path.join(old, check.FILES["directions"]), path("directions"))
        before = {m["id"]: m for m in json.load(open(os.path.join(old, "manifest.json")))["regions"]}
        points = lambda m: before[m["id"]]["crossings"]["points"]
    ends = timetable.build(feeds, country, path("timetable"), work, build.run) if feeds else []
    # The app only needs to know where the maps are and where their main roads go on. How long it takes is worked out again,
    # because a map has small roads too, and a way that needs one isn't here
    maps = [{**m, "crossings": crossings.summary(m["crossings"]["points"] if m.get("crossings") else points(m), path("directions"))} for m in maps]
    info = {"format": build.FORMAT, **{k: country[k] for k in ("id", "name", "country", "bbox", "start", "timezone")}, "date": max(m.get("date", today.isoformat()) for m in maps),
            "sizes": {part: build.size(path(part)) for part in ("directions", "timetable") if os.path.exists(path(part))},
            "timetables": ends, "timetables_from": today.isoformat(), "regions": [{"date": today.isoformat(), **m, "sizes": {}, "timetables": []} for m in maps]}
    with open(os.path.join(out, "manifest.json"), "w") as f:
        json.dump(info, f, ensure_ascii=False, separators=(",", ":"))


def problems(new, old):
    """What must be looked at before it's published. `old` is the published one, or None."""
    info, found = json.load(open(os.path.join(new, "manifest.json"))), []
    roads = lambda folder: os.path.join(folder, check.FILES["directions"])
    towns = [(r["start"]["name"], r["start"]["lat"], r["start"]["lon"]) for r in info["regions"]]
    trips = check.pairs(towns)
    if trips:
        lost = [f"{a[0]} to {b[0]}" for (a, b), minutes in zip(trips, check.drive(roads(new), trips)["auto"]) if minutes is None]
        if len(lost) > LOST * len(trips):
            found.append(f"{len(lost)} of {len(trips)} test trips have no way for a car, such as {lost[0]}")
    if "timetable" not in info["sizes"]:
        found.append("it has no trains")
    if old:
        a, b = os.path.getsize(roads(old)), os.path.getsize(roads(new))
        if not check.SHRINK <= b / a <= check.GROW:
            found.append(f"its roads are {b / 1e6:.1f} MB, and {a / 1e6:.1f} MB before")
        found += check.compare_squares(roads(new), roads(old))
    return found
