#!/usr/bin/env python3
"""Builds, checks and publishes the maps of all regions, those in regions.geojson. One command does all of it.

    pipeline/release.py                          every region
    pipeline/release.py molise corsica Austria   some regions, or all of a country's
    pipeline/release.py --dry-run                does everything but publish. The next run publishes without building again
    pipeline/release.py --timetables             never builds a new map
    pipeline/release.py --articles Germany       only the articles and pictures that are there now, for published maps
    pipeline/release.py --maps                   builds every map again, however new it is
    pipeline/release.py --networks Austria       only a country's main roads and trains, also when its maps aren't published
    pipeline/release.py --stored-articles        takes the articles that articles.py got before, and doesn't sign in for more
    pipeline/release.py --stored-pictures        takes the pictures that are there, and asks nobody for more. A country's first ones take hours
    pipeline/release.py --cores 6                leaves the other cores alone. Without it, it uses all of them
    pipeline/release.py --keep                   leaves the working files there, to build the same maps again sooner
    pipeline/release.py --anyway molise          publishes a map, or takes an operator's file, in spite of its problems

1. It looks at what is published. A map that is missing or older than 30 days is built again from OpenStreetMap.
   Geofabrik (https://download.geofabrik.de) has the files, one for each country. articles.py gets the Wikipedia articles.
2. transit.py gets the operators' files from Transitous and cuts them up. A region with other files than last time gets
   a new timetable. For that, its map isn't built again.
3. check.py compares each result with the published map. One with a problem is held back, and the others go on.
4. publish.py puts each good one up right away, and the app can download it.
5. Once all maps of a country are there, network.py makes its main roads and trains for long trips.

It can stop at any time: the next run carries on where it was. It works in .build/release, and report.txt there says
what happened. It needs about 40 GB there, because a map is deleted once it's published. At its end, only what the
next run needs stays: maps that aren't published, and the operators' last good files in feeds. The files from
OpenStreetMap, the heights and the articles are in ~/wayfinder-data, which all runs share and none deletes (data.py).
"""
import argparse
import concurrent.futures
import contextlib
import datetime
import hashlib
import json
import os
import shutil
import signal
import sqlite3
import sys
import threading
import time
import traceback
from concurrent.futures.process import BrokenProcessPool

import articles
import build
import check
import crossings
import data
import divide
import native
import network
import pictures
import publish
import regions
import together
import transit
from build import HERE, ROOT

FERRY = crossings.ROADS.index("ferry")  # Crosses the sea between two regions, often far from the other one
NEAR = 0.004  # Degrees that a road's place at the border may be from the region behind it, about 400 m
OLD = 30  # Days after which a map is built again
DROPPED = 0.02  # Of a region's trips. When more of them make no sense, something is wrong
MEMORY = 5_000_000_000  # For each map that is built at once. tilemaker takes the most
LARGE = 150_000_000  # Bytes to download. A larger map is split
UNLIKELY = 0.8, 1.25  # How a timetable's size may change before the summary names it
DISK = 4_000_000_000  # The same for its disk space, for the map and its working files, which go once it's built. Lombardy took 3.7 GB
SPARE = 5_000_000_000  # Bytes of the disk to leave free
FRESH = 3  # Days that the cut timetables stay good for, so that a run can carry on
EXTRACTS = "https://download.geofabrik.de/{}-latest.osm.pbf"
CODES = {"Austria": "at", "France": "fr", "Germany": "de", "Italy": "it", "Switzerland": "ch"}  # What Transitous calls them


def at_once(cores, memory):
    """How many maps to build at the same time. Most of a build runs on one core."""
    return max(1, min(cores, memory // MEMORY))


class Run:
    def __init__(self, work, dry=False, anyway=(), to=None, cores=1, memory=MEMORY, today=None, stored_articles=False, stored_pictures=False, keep=False, networks=False):
        self.work, self.dry, self.anyway, self.jobs = os.path.abspath(work), dry, set(anyway), at_once(cores, memory)
        self.cores, self.each = cores, cores
        self.stored_articles, self.stored_pictures, self.keep, self.networks = stored_articles, stored_pictures, keep, networks
        self.room, self.taken = threading.Condition(), set()  # The maps that are being built
        self.today = today or datetime.date.today()
        self.place = publish.Folder(to) if to else None
        self.source = self.place.url(publish.LIST) if to else check.LIST
        self.lines, self.look, self.lock, self.publishing, self.tool = [], False, threading.Lock(), threading.Lock(), None
        self.poor, self.alone = {}, {}  # Regions with too few timetables, and whether Transitous alone would do in those with a second source
        self.listed = []  # The maps that were online when it began
        self.lists = None  # What this run published last
        self.grown = {}  # The size of each timetable before and now
        self.borders = {}  # The manifests of the maps that this run built
        self.files, self.day = {}, self.today  # The operators' files, and the day that they were cut up for
        self.counts = {"published": [], "good": [], "held back": [], "failed": []}
        for folder in ("cut", "feeds", "split", "maps", "main", "old", "logs"):
            os.makedirs(self.at(folder), exist_ok=True)
        self.state = self.read("state.json", {})

    def at(self, *names):
        return os.path.join(self.work, *names)

    def read(self, name, other):
        return json.load(open(self.at(name))) if os.path.exists(self.at(name)) else other

    def write(self, name, value):
        with open(self.at(name) + ".new", "w") as f:
            json.dump(value, f, ensure_ascii=False)
        os.replace(self.at(name) + ".new", self.at(name))

    def say(self, text, look=False):
        with self.lock:
            self.lines.append(("LOOK: " if look else "") + text)
            self.look = self.look or look
            print(f"{datetime.datetime.now():%H:%M} {self.lines[-1]}", flush=True)
            with open(self.at("report.txt"), "w") as f:
                f.write("\n".join(self.lines) + "\n")

    # The operators' files

    def timetables(self, chosen):
        """Every region's files, by its ID."""
        # Trains cross borders. So a map gets the files of all countries with maps, no matter which others are built with it
        codes = {CODES[c] for c in {m["info"]["country"] for m in self.listed if m["info"]["format"] == build.FORMAT} | {r["country"] for r in chosen} if c in CODES}
        done = self.read("split/split.json", {})
        last = datetime.date.fromisoformat(done["day"]) if done else None
        borders = hashlib.sha256(open(regions.FILE, "rb").read() + f"rules {transit.RULES}".encode()).hexdigest()
        if not last or not 0 <= (self.today - last).days < FRESH or done["regions"] != borders or not {r["id"] for r in chosen} <= set(done.get("cut", [])):
            shutil.rmtree(self.at("split"))
            os.makedirs(self.at("split"))
            # Which regions the files were cut up for, and which of them each file has a part for
            done = {"day": self.today.isoformat(), "regions": borders, "cut": sorted(r["id"] for r in chosen), "files": {}, "parts": {}}
        self.day = day = datetime.date.fromisoformat(done["day"])
        self.files = files = transit.refresh(self.at("feeds"), codes, self.today, self.say, self.anyway)
        known = {r["id"]: r for r in [*regions.load(), *chosen]}
        every = [known[i] for i in done["cut"]]
        countries = [network.area(c, list(known.values())) for c in sorted({r["country"] for r in every})]
        ends = (".json", ".npy", ".ways.npz")  # Without .zip, because that one is deleted once a map is good, and `cut_again` brings it back
        holes = {name for name, ids in done["parts"].items() if not all(os.path.exists(self.at("split", r, name + end)) for r in ids for end in ends)}
        new = {name: x for name, x in files.items() if done["files"].get(name) != x[1] or name in holes}
        self.say(f"{len(files)} files of operators, {len(new)} to cut up")
        if holes & set(new):
            self.say(f"{', '.join(sorted(holes & set(new)))}: some parts were missing, so it's cut up again")

        def forget(name):
            done["files"].pop(name, None)
            done["parts"].pop(name, None)
            for r in every + countries:
                for end in (*ends, ".zip"):
                    self.drop("split", r["id"], name + end)

        for name in [*new, *(set(done["files"]) - set(files))]:
            forget(name)
        self.write("split/split.json", done)
        with together.workers(min(self.jobs + 1, self.cores)) as pool:
            # The largest first, so that none is left for the end
            waits = {pool.submit(network.split, path, name, every, countries, self.at("split"), day): name for name, (path, _) in sorted(new.items(), key=lambda x: -os.path.getsize(x[1][0]))}
            for wait in concurrent.futures.as_completed(waits):
                name = waits[wait]
                try:
                    parts = wait.result()
                except BrokenProcessPool:
                    raise  # Something ended a worker, and then all the others fail too
                except Exception as e:
                    self.say(f"{name}: it can't be cut up. {type(e).__name__}: {e}", look=True)
                    forget(name)  # The next run tries again
                    continue
                done["files"][name], done["parts"][name] = new[name][1], parts
                self.write("split/split.json", done)  # Gone with the folder
        out, here = {}, {r["country"] for r in chosen}
        for r in chosen + [c for c in countries if c["name"] in here]:
            found = transit.choose(self.at("split", r["id"]), lambda text, r=r: self.log(r, text))
            for f in found:
                f["version"] = done["files"].get(os.path.basename(f["path"])[:-4])
            out[r["id"]] = found
        return out

    def cut_again(self, r, feeds):
        """A region's part of the operators' files is deleted once its map is good, because all of them take much room. A map that's
        built again needs them again."""
        for f in feeds:
            name = os.path.basename(f["path"])[:-4]
            if name in self.files and not os.path.exists(f["path"]):
                network.split(self.files[name][0], name, [r], [], self.at("split"), self.day)

    def size_of_timetable(self, title, new, old):
        """Says it, and keeps it for the summary. It's no problem for check.py, because operators publish more or less at any time."""
        a, b = (json.load(open(os.path.join(f, "manifest.json")))["sizes"].get("timetable", 0) if f else 0 for f in (old, new))
        self.grown[title] = a, b
        self.say(f"{title}: the timetable has {b / 1e6:.1f} MB" + (f", and {a / 1e6:.1f} MB before" if a else ""))

    def log(self, r, text):
        with open(self.at("logs", r["id"] + ".txt"), "a") as f:
            f.write(text + "\n")

    @staticmethod
    def print_of(feeds):
        """What tells one set of files from another, and from the same files when other trips are chosen."""
        return hashlib.sha256(json.dumps([transit.RULES, sorted([os.path.basename(f["path"]), f["version"]] for f in feeds)]).encode()).hexdigest()

    # OpenStreetMap

    def extract(self, name):
        return data.openstreetmap(EXTRACTS.format(name), say=lambda _: self.say(f"downloading OpenStreetMap's {name}"))

    def cut(self, wanted):
        """Cuts regions of one country out of its file."""
        wanted = [r for r in wanted if not os.path.exists(self.at("cut", r["id"] + ".osm.pbf"))]
        several = max(1, memory() // 5_000_000_000)
        names = sorted({x for r in wanted for x in r["extracts"]})
        piece = lambda r, x: self.at("cut", f"{r['id']}.{x.replace('/', '-')}.osm.pbf")
        for x in names:
            here = [r for r in wanted if x in r["extracts"] and not os.path.exists(piece(r, x))]
            for i in range(0, len(here), several):
                some = here[i:i + several]
                self.say(f"cutting {', '.join(r['name'] for r in some)} out of {x}")
                build.cut(self.extract(x), {piece(r, x): r for r in some})
        for r in wanted:
            pieces, out = [piece(r, x) for x in r["extracts"]], self.at("cut", r["id"] + ".osm.pbf")
            if len(pieces) > 1:
                build.run("osmium", "merge", *pieces, "-o", out + ".new.osm.pbf", "--overwrite", "--no-progress")
                os.replace(out + ".new.osm.pbf", out)
                for p in pieces:
                    os.remove(p)
            else:
                os.replace(pieces[0], out)
        for x in names:
            network.main_roads(self.extract(x), self.main(x))

    def main(self, x):
        """Where the main roads of a country's file are kept for its network."""
        return self.at("main", x.replace("/", "-") + ".osm.pbf")

    def read_up(self, country, wanted):
        """Gets the articles about a country's places. Before the first map, so that they can link to each other. And what
        Wikidata says about the places, for their pictures: it makes several maps that ask at once wait for hours."""
        wanted = [r for r in wanted if os.path.exists(self.at("cut", r["id"] + ".osm.pbf"))]
        if not wanted:
            return
        try:
            pictures.ranks(today=self.today)  # Once, and not for each map
        except (OSError, ValueError) as e:
            self.say(f"{country}: there may be no pictures, and no main sights on the map. {e}", look=True)
        if self.stored_articles and self.stored_pictures:
            return
        try:
            ids, pages = (set().union(*x) for x in zip(*(articles.named_in(self.at("cut", r["id"] + ".osm.pbf")) for r in wanted)))
            with articles.Store() as store:
                ids |= set(store.pages(pages, self.today).values())
                if not self.stored_articles:
                    articles.refresh(store, ids, articles.languages(country), self.today, say=self.say)
        except Exception as e:
            return self.say(f"{country}: some articles are missing or old. {e}", look=True)
        if not self.stored_pictures:
            try:
                with articles.Store() as store:
                    ids = store.has(ids, articles.languages(country))
                self.say(f"{country}: asking Wikidata about {len(ids):,} places with an article")
                with pictures.store() as db:
                    pictures.look_up(db, ids, self.today)
            except Exception as e:
                self.say(f"{country}: some pictures are missing or old. {e}", look=True)

    def sources(self, r, spots):
        """Whether a region needs another source of timetables, and whether it would without the second one that it has."""
        folder, notes = self.at("split", r["id"]), []
        if spots and os.path.isdir(folder):
            found = transit.worst(transit.lacking(folder, spots))
            if found:
                day, part = found
                self.poor[r["name"]] = f"{r['name']} ({part:.0%})"
                notes.append(f"on a {transit.WEEKDAYS[day].title()}, {part:.0%} of the stops have no timetable. It needs another source")
            if any(transit.SECOND in f for f in os.listdir(folder)):
                found = transit.worst(transit.lacking(folder, spots, second=False))
                self.alone[r["name"]] = not found
                notes.append("Transitous alone would do" if not found else f"with Transitous alone, {found[1]:.0%} of the stops would have no timetable on a {transit.WEEKDAYS[found[0]].title()}")
        return notes

    @contextlib.contextmanager
    def space(self, r):
        """Waits until the disk has room for a region's map besides those that are being built. With none of them, it goes ahead."""
        with self.room:
            full = lambda: self.taken and free(self.work) < (len(self.taken) + 1) * DISK + SPARE
            if full():
                self.say(f"{r['name']}: waits for room on the disk, which has {free(self.work) / 1e9:.0f} GB free")
            while full():
                self.room.wait(60)  # Others may free some too
            self.taken.add(r["id"])
        try:
            yield
        finally:
            with self.room:
                self.taken.remove(r["id"])
                self.room.notify_all()

    # One region

    def region(self, r, whole, feeds):
        """Builds, checks and publishes one region's map, or only its timetable."""
        name, new, old, cache = r["id"], self.at("maps", r["id"]), self.at("old", r["id"], "map"), self.at("old", r["id"], "files")
        ready = self.at("maps", name + ".json")
        goal = {"whole": whole, "timetable": self.print_of(feeds)}
        there = check.published(name, old, cache, self.source, only=None if whole else ("manifest.json", "places.sqlite", "railways.sqlite", "timetable"))
        done = json.load(open(ready)) if os.path.exists(ready) else None
        # A map that waits to be published may only need newer timetables. And it gets the articles and pictures that came since
        again = whole and done and done["whole"]
        if done != goal or again:
            began = time.time()
            if done:
                os.remove(ready)
            if not again:
                shutil.rmtree(new, ignore_errors=True)
            if done != goal:
                self.cut_again(r, feeds)
                self.write(f"maps/{name}.feeds.json", feeds)
            args = [os.path.join(HERE, "build.py"), name, "--out", self.at("maps"), "--work", self.at("build"), "--feeds", self.at("maps", name + ".feeds.json"), "--cores", str(self.each)]
            # The country's are there by now, or there was a reason
            args.append("--stored-articles")
            if self.stored_pictures:
                args.append("--stored-pictures")
            if again:
                args += ["--only", "articles", *["timetable"] * (done != goal)]
            elif whole:
                args += ["--osm", self.at("cut", name + ".osm.pbf"), "--is-cut"]
            else:
                shutil.copytree(old, new, ignore=shutil.ignore_patterns("timetable"))
                args += ["--only", "timetable"]
            with open(self.at("logs", name + ".txt"), "a") as log:
                if together.run([sys.executable, *args], stdout=log, stderr=log).returncode:
                    if os.path.exists(self.at("build", name, "valhalla.log")):
                        shutil.copyfile(self.at("build", name, "valhalla.log"), self.at("logs", name + ".valhalla.txt"))
                    raise RuntimeError(f"building failed. {self.at('logs', name + '.txt')} says why")
            shutil.rmtree(self.at("build", name), ignore_errors=True)
            with open(ready, "w") as f:
                json.dump(goal, f)
            if not self.keep:
                self.drop("cut", name + ".osm.pbf")
            self.say(f"{r['name']}: {'brought up to date' if again else 'built'} in {(time.time() - began) / 60:.0f} minutes, with {len(feeds)} files of operators")
        if not whole:
            for folder in (new, old):
                self.stub(folder)
        feeds = self.read(f"maps/{name}.feeds.json", feeds)  # With what the build found
        soon = time.time() + 86400
        expected = [e for f in feeds[:20] for e in f["expected"][:max(5, 300 // len(feeds))] if e[2] > soon]
        self.size_of_timetable(r["name"], new, there)
        problems, notes = check.check(new, there, self.tool, self.today, expected, transit.like(self.at("split", name)))
        if whole:
            info = self.read(f"maps/{name}/manifest.json", None)
            # Maps from other days may differ, because a road was built, and those that this run builds again had other neighbors.
            # A region that is gone stays on the list until all others of its country are there
            others = {m["info"]["id"]: m["info"] for m in (self.lists["maps"] if self.lists else self.listed) if m["info"]["date"] == info["date"] and m["info"]["id"] in self.known - self.again}
            with self.lock:  # The later one of two neighbors finds the other one here
                self.borders[name] = info
                others |= self.borders
            problems += check.borders(info, others)
        dropped = [(f["name"], *f["dropped"]) for f in feeds if f.get("dropped")]
        lost, every = sum(n for _, n, _ in dropped), sum(n for _, _, n in dropped)
        if lost > DROPPED * every:
            problems.append(f"public transport: {lost:,} of {every:,} trips are dropped, because their stops and times don't fit together")
        notes += [f"{who}: {n:,} of {all_:,} trips are dropped, because their stops and times don't fit together" for who, n, all_ in dropped if n > 0.1 * all_]
        if not self.keep:
            self.drop("old", name)
        size = sum(self.read(f"maps/{name}/manifest.json", {"sizes": {}})["sizes"].values()) * divide.ZIPPED
        if whole and size > LARGE:
            notes.append(f"it's about {size / 1e6:.0f} MB to download, which is a lot. divide.py can split it")
        for n in notes + self.sources(r, check.stops(new)):
            self.say(f"{r['name']}: {n}")
        for p in problems:
            self.say(f"{r['name']}: {p}", look=True)
        if problems and name not in self.anyway:
            self.counts["held back"].append(r["name"])
            return self.say(f"{r['name']}: held back. The new map is in {new}. If it's meant to be like this, run again with --anyway {name}", look=True)
        if not self.keep:
            for f in feeds:  # Gigabytes, for a whole country
                self.drop("split", name, os.path.basename(f["path"]))
        if self.dry:
            self.counts["good"].append(r["name"])
            return self.say(f"{r['name']}: good, and not published because of --dry-run")
        if not whole:
            self.unstub(new, old)
        with self.publishing, publish.lock(waits=True):
            place = self.place or publish.GitHub()
            self.lists = publish.publish([new], place, self.say)
        with self.lock:
            self.state[name] = {"timetable": goal["timetable"], "feeds": sorted(os.path.basename(f["path"])[:-4] for f in feeds)}
            self.write("state.json", self.state)
        self.counts["published"].append(r["name"])
        for path in (new, self.at("old", name)):
            shutil.rmtree(path, ignore_errors=True)
        for path in (ready, self.at("maps", name + ".feeds.json"), self.at("cut", name + ".osm.pbf")):
            if os.path.exists(path):
                os.remove(path)

    def articles(self, r):
        """Builds, checks and publishes only the articles and pictures of a published map. An update of the map in the app
        then only downloads that file."""
        name, new, old = r["id"], self.at("maps", r["id"]), self.at("old", r["id"], "map")
        check.published(name, old, self.at("old", name, "files"), self.source, only=("manifest.json", "places.sqlite", "articles.sqlite"))
        if os.path.exists(self.at("maps", name + ".json")):
            os.remove(self.at("maps", name + ".json"))  # Of a whole map that wasn't published
        shutil.rmtree(new, ignore_errors=True)
        shutil.copytree(old, new)
        args = [os.path.join(HERE, "build.py"), name, "--out", self.at("maps"), "--work", self.at("build"), "--only", "articles", "--stored-articles"]
        with open(self.at("logs", name + ".txt"), "a") as log:
            if together.run([sys.executable, *args, *["--stored-pictures"] * self.stored_pictures], stdout=log, stderr=log).returncode:
                raise RuntimeError(f"building failed. {self.at('logs', name + '.txt')} says why")
        path, before = (os.path.join(f, "articles.sqlite") for f in (new, old))
        unchanged = os.path.exists(path) == os.path.exists(before) and (not os.path.exists(path) or check.same(path, before))
        problems, notes = ([], []) if unchanged else check.check_articles(new, old)
        for n in notes:
            self.say(f"{r['name']}: {n}")
        for p in problems:
            self.say(f"{r['name']}: {p}", look=True)
        if problems and name not in self.anyway:
            self.counts["held back"].append(r["name"])
            return self.say(f"{r['name']}: held back. Its new articles are in {new}. If they're meant to be like this, run again with --anyway {name}", look=True)
        if unchanged or self.dry:
            self.counts["good"].append(r["name"])
            self.say(f"{r['name']}: {'the same articles and pictures as before' if unchanged else 'good, and not published because of --dry-run'}")
        else:
            # What the published list has of the other files stays
            info = next(m["info"] for m in self.listed if m["info"]["id"] == name and m["info"]["format"] == build.FORMAT)
            self.write(f"maps/{name}/manifest.json", {**info, "sizes": {**info["sizes"], "articles": os.path.getsize(path)}})
            os.remove(os.path.join(new, "places.sqlite"))
            with self.publishing, publish.lock(waits=True):
                self.lists = publish.publish([new], self.place or publish.GitHub(), self.say)
            self.counts["published"].append(r["name"])
        for folder in (new, self.at("old", name)):
            shutil.rmtree(folder, ignore_errors=True)

    @staticmethod
    def stub(folder):
        """A map with only a new timetable is checked without its other files, which didn't change. An empty drawn map
        lets the app's code open it, and check.py wants to see every file."""
        path = os.path.join(folder, "manifest.json")
        info = json.load(open(path))
        info["sizes"] = {k: v for k, v in info["sizes"].items() if k in ("places", "railways", "timetable")}
        with open(path, "w") as f:
            json.dump(info, f)
        if not os.path.exists(os.path.join(folder, "map.mbtiles")):
            db = sqlite3.connect(os.path.join(folder, "map.mbtiles"))
            db.execute("CREATE TABLE tiles(zoom_level, tile_column, tile_row, tile_data)")
            db.commit()
            db.close()
        for name in ("routing.tar", "trails.sqlite", "railways.sqlite"):
            open(os.path.join(folder, name), "a").close()

    def unstub(self, new, old):
        """Leaves only what changed, and the manifest of the whole map."""
        path = os.path.join(new, "manifest.json")
        info, before = json.load(open(path)), next(m["info"] for m in self.listed if m["info"]["id"] == os.path.basename(new))
        info["sizes"] = {**{k: v for k, v in before["sizes"].items() if k != "timetable"}, **{k: v for k, v in info["sizes"].items() if k == "timetable"}}
        with open(path, "w") as f:
            json.dump(info, f, ensure_ascii=False, indent=2)
        for name in ("map.mbtiles", "places.sqlite", "routing.tar", "trails.sqlite", "railways.sqlite"):
            os.remove(os.path.join(new, name))

    # A country's network

    def network(self, here, feeds, only_timetables=False):
        """Builds, checks and publishes a country's main roads and trains, once all its maps are there. With `--networks`, also without them."""
        country = network.area(here[0]["country"], here)
        name, title = country["id"], f"{country['name']}'s network"
        new, ready = self.at("maps", name), self.at("maps", name + ".json")
        # GitHub still hands out the old list for a while after a new one is there
        now = lambda kind: self.lists[kind] if self.lists else check.list_of(self.source, kind)
        maps = {m["info"]["id"]: m["info"] for m in now("maps") if m["info"]["format"] == build.FORMAT}
        maps.update({r["id"]: self.read(f"maps/{r['id']}/manifest.json", None) for r in here if self.dry and self.is_built(r)})
        missing = [r["name"] for r in here if "crossings" not in maps.get(r["id"], {})]
        listed = any(m["info"]["id"] == name for m in now("networks"))
        if missing and not (self.networks or listed):
            return self.say(f"{title}: waits for the maps of {', '.join(missing[:5])}{f' and {len(missing) - 5} more' if len(missing) > 5 else ''}")
        maps, trains = [maps.get(r["id"]) or build.about(r) for r in here], feeds.get(name, [])
        extracts = sorted({x for r in here for x in r["extracts"]})
        fresh = lambda x: os.path.exists(self.main(x)) and time.time() - os.path.getmtime(self.main(x)) < OLD * 86400
        goal = {"timetable": self.print_of(trains), "maps": hashlib.sha256(json.dumps([[m["id"], m["bbox"], m.get("crossings")] for m in maps]).encode()).hexdigest()}
        whole = all(map(fresh, extracts)) or not listed
        old = lambda: check.published(name, self.at("old", name, "map"), self.at("old", name, "files"), self.source, kind="networks") if listed else None
        if self.read(f"maps/{name}.json", None) != goal:
            if not whole and self.state.get(name) == goal or not listed and only_timetables:
                return
            began = time.time()
            roads = None
            if whole:
                for x in extracts:
                    if not fresh(x):
                        network.main_roads(self.extract(x), self.main(x))
                roads = [self.main(x) for x in extracts]
            network.make(country, roads, trains, maps, new, old(), self.at("build", name), self.cores, self.today)
            shutil.rmtree(self.at("build", name), ignore_errors=True)
            self.write(f"maps/{name}.json", goal)
            self.say(f"{title}: built in {(time.time() - began) / 60:.0f} minutes")
        before = old()
        self.size_of_timetable(title, new, before)
        problems = network.problems(new, before)
        for p in problems:
            self.say(f"{title}: {p}", look=True)
        if problems and name not in self.anyway:
            self.counts["held back"].append(title)
            return self.say(f"{title}: held back. It's in {new}. If it's meant to be like this, run again with --anyway {name}", look=True)
        if self.dry:
            self.counts["good"].append(title)
            return self.say(f"{title}: good, and not published because of --dry-run")
        with self.publishing, publish.lock(waits=True):
            self.lists = publish.publish([new], self.place or publish.GitHub(), self.say)
        self.state[name] = goal
        self.write("state.json", self.state)
        self.counts["published"].append(title)
        for path in (new, self.at("old", name)):
            shutil.rmtree(path, ignore_errors=True)
        for path in (ready, *map(self.main, extracts)):
            if os.path.exists(path):
                os.remove(path)

    # All of them

    def all_articles(self, chosen):
        """New articles and pictures for the published maps."""
        self.listed = check.list_of(self.source)
        there = {m["info"]["id"] for m in self.listed if m["info"]["format"] == build.FORMAT}

        def one(r):
            try:
                self.articles(r)
            except Exception as e:
                traceback.print_exc()
                self.counts["failed"].append(r["name"])
                self.say(f"{r['name']}: it failed. {e}", look=True)

        with concurrent.futures.ThreadPoolExecutor(self.jobs) as pool:
            list(pool.map(one, [r for r in chosen if r["id"] in there]))

    def all(self, chosen, maps=False, only_timetables=False):
        """`maps` builds every map again, and `only_timetables` none."""
        import shapely
        self.listed = check.list_of(self.source)
        best = {}
        for m in self.listed:
            if m["info"]["format"] == build.FORMAT:
                best[m["info"]["id"]] = m["info"]
        oldest = (self.today - datetime.timedelta(days=OLD)).isoformat()
        borders = {r["id"]: r["border"] for r in [*regions.load(), *chosen]}
        self.known = set(borders)

        def fits(info, r):
            """Whether a map still has its region's border, and its roads lead into the regions that are behind it now. One may
            be several by now, have another ID, or have given that part of the border to another."""
            return "crossings" in info and info.get("border") == build.lines(r["border"]) and all(
                p[0] in borders and (p[1] == FERRY or borders[p[0]].dwithin(shapely.Point(p[4], p[3]), NEAR)) for p in info["crossings"]["points"])

        def is_old(r):
            info = best.get(r["id"])
            return info is None or maps or info["date"] < oldest or not {"trails", "railways"} <= set(info["sizes"]) or not fits(info, r)

        for r in chosen:  # Also those that wait to be published
            if self.is_built(r) and not fits(self.read(f"maps/{r['id']}/manifest.json", {}), r):
                self.drop("maps", r["id"] + ".json")
        whole = [] if only_timetables or self.networks else [r for r in chosen if is_old(r)]
        feeds = self.timetables(chosen)
        without = [r["name"] for r in chosen if not feeds[r["id"]] and "timetable" in best.get(r["id"], {}).get("sizes", {})]
        if without:
            self.say(f"These have a timetable online, and no file of an operator now: {', '.join(without)}", look=True)
        rest = [r for r in chosen if not self.networks and r not in whole and r["id"] in best and feeds[r["id"]] and self.state.get(r["id"], {}).get("timetable") != self.print_of(feeds[r["id"]])]
        same = len(chosen) - len(whole) - len(rest)
        self.say(f"{len(whole)} maps to build, {len(rest)} timetables to build, {same} regions without a change")
        if whole or rest:
            self.maps(whole, rest, feeds)
        every = regions.load()
        for country in sorted({r["country"] for r in chosen}):
            here = [r for r in every if r["country"] == country]
            if {r["id"] for r in here} <= {r["id"] for r in chosen}:
                try:
                    self.retire(country, here)
                    self.network(here, feeds, only_timetables)
                except Exception as e:
                    traceback.print_exc()
                    self.counts["failed"].append(f"{country}'s network")
                    self.say(f"{country}'s network: it failed. {e}", look=True)

    def retire(self, country, here):
        """Takes maps of regions that are gone off the list, such as one that was split, once all others of the country are there."""
        there = {m["info"]["id"] for m in (self.lists["maps"] if self.lists else self.listed) if m["info"]["country"] == country and m["info"]["format"] == build.FORMAT}
        ids = {r["id"] for r in here}
        if not there - ids or not ids <= there or self.dry:
            return
        with self.publishing, publish.lock(waits=True):
            self.lists = publish.retire(there - ids, self.place or publish.GitHub())
        self.say(f"{country}: {', '.join(sorted(there - ids))} went off the list, because regions.geojson doesn't have it any more")

    def maps(self, whole, rest, feeds):
        # What tilemaker and Valhalla may use for one map, while the other maps take a core each
        self.each = self.cores - min(self.jobs, max(1, len(whole))) + 1
        self.again = {r["id"] for r in whole}
        self.tool = check.packcheck()

        def one(r, is_whole):
            try:
                with self.space(r) if is_whole else contextlib.nullcontext():
                    self.region(r, is_whole, feeds[r["id"]])
            except Exception as e:
                traceback.print_exc()
                self.counts["failed"].append(r["name"])
                self.say(f"{r['name']}: it failed. {e}", look=True)

        with concurrent.futures.ThreadPoolExecutor(self.jobs) as pool:
            list(pool.map(lambda r: one(r, False), rest))
            for country in sorted({r["country"] for r in whole}):
                here = [r for r in whole if r["country"] == country]
                self.cut([r for r in here if not self.is_built(r)])
                self.read_up(country, [r for r in here if not self.is_built(r)])
                # The largest first, so that none is left for the end
                size = lambda r: os.path.getsize(self.at("cut", r["id"] + ".osm.pbf")) if os.path.exists(self.at("cut", r["id"] + ".osm.pbf")) else 0
                list(pool.map(lambda r: one(r, True), sorted(here, key=size, reverse=True)))

    def is_built(self, r):
        ready = self.at("maps", r["id"] + ".json")
        return os.path.exists(ready) and json.load(open(ready))["whole"]

    def drop(self, *names):
        """Deletes a file or a folder, if it's there."""
        path = self.at(*names)
        if os.path.isdir(path):
            shutil.rmtree(path)
        elif os.path.exists(path):
            os.remove(path)

    def tidy(self, stopped=False):
        """Deletes the working files at the end of a run, but for those that the next one needs to carry on."""
        if self.keep:
            return
        self.drop("build")
        to_build = stopped or self.counts["failed"] or os.listdir(self.at("cut"))
        to_publish = any(f.endswith(".json") for f in os.listdir(self.at("maps")))
        if not to_build:
            self.drop("old")
        if not to_build and not to_publish:
            self.drop("split")

    def end(self):
        odd = [f"{title} ({b / 1e6:.1f} MB, and {a / 1e6:.1f} MB before)" for title, (a, b) in sorted(self.grown.items()) if a and not UNLIKELY[0] <= b / a <= UNLIKELY[1]]
        if odd:
            self.say(f"The size of these timetables changed a lot: {', '.join(odd)}")
        if self.poor:
            self.say(f"These need another source of timetables, because too many stops have none: {', '.join(x for _, x in sorted(self.poor.items()))}")
        if self.alone:
            self.say(f"Without the second source, {len(self.alone) - sum(self.alone.values())} of {len(self.alone)} regions would need one")
        self.say("; ".join(f"{len(names)} {what}" + (f" ({', '.join(sorted(names))})" if what != "published" else "") for what, names in self.counts.items() if names) or "nothing to do")


def memory():
    """This computer's, in bytes."""
    return os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")


def free(folder):
    """The bytes left on its disk."""
    return shutil.disk_usage(folder).free


def missing():
    """What this computer lacks."""
    from importlib.util import find_spec
    tools = {"cmake": "cmake", "osmium": "osmium", "tilemaker": os.environ.get("TILEMAKER", "tilemaker"), "gdalwarp": "gdalwarp", "ogr2ogr": "ogr2ogr", "valhalla_build_tiles": "valhalla_build_tiles",
             "gtfsclean": os.environ.get("GTFSCLEAN", "gtfsclean"), "nigiri-import": os.environ.get("NIGIRI_IMPORT", "nigiri-import")}
    if not os.environ.get("PACKCHECK"):
        tools["swift"] = "swift"
    return [name for name, tool in tools.items() if not shutil.which(tool)] + \
        ["Python's " + m for m in ("numpy", "scipy", "shapely", "osmium", "shapefile", "valhalla", "PIL") if not find_spec(m)]


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("regions", nargs="*", metavar="REGION", help="IDs from regions.geojson, or countries")
    p.add_argument("--dry-run", action="store_true")
    kind = p.add_mutually_exclusive_group()
    kind.add_argument("--timetables", action="store_true", help="only new timetables")
    kind.add_argument("--articles", action="store_true", help="only the articles and pictures of the published maps")
    kind.add_argument("--maps", action="store_true", help="build every map again")
    kind.add_argument("--networks", action="store_true", help="only countries' main roads and trains, also of those whose maps aren't published")
    p.add_argument("--anyway", nargs="+", default=[], metavar="NAME", help="regions, networks or operators' files to take in spite of their problems")
    p.add_argument("--stored-pictures", action="store_true", help="takes the pictures that are there, and asks nobody for more")
    p.add_argument("--stored-articles", action="store_true", help="takes the articles that articles.py got before, and doesn't sign in for more")
    p.add_argument("--keep", action="store_true", help="leaves the working files of maps that aren't published, to build them again sooner")
    p.add_argument("--to", metavar="FOLDER", help="a folder to publish into instead of GitHub")
    p.add_argument("--cores", type=int, default=os.cpu_count(), help=f"how many cores to use. It builds as many maps at once, as long as there are {MEMORY // 10 ** 9} GB of memory for each")
    p.add_argument("--work", default=os.path.join(ROOT, ".build/release"))
    a = p.parse_args()
    every = regions.load()
    chosen = [r for r in every if not a.regions or r["id"] in a.regions or r["country"] in a.regions]
    unknown = set(a.regions) - {r["id"] for r in every} - {r["country"] for r in every}
    if unknown:
        sys.exit(f"regions.geojson has no {', '.join(sorted(unknown))}")
    if a.cores < 1:
        sys.exit("It needs a core.")
    if missing():
        sys.exit(f"These aren't here: {', '.join(missing())}. pipeline/README.md says how to get them.")
    if not a.timetables:
        try:
            # Now, and not after an hour
            native.tool("places")
            for name in ("articles.sqlite", "pictures.sqlite", "qrank.csv.gz"):
                data.at(name)
        except RuntimeError as e:
            sys.exit(str(e))
    os.environ["OSMIUM_POOL_THREADS"] = str(a.cores)  # osmium takes all it finds
    run = Run(a.work, a.dry_run, a.anyway, a.to, a.cores, memory(), stored_articles=a.stored_articles, stored_pictures=a.stored_pictures, keep=a.keep, networks=a.networks)
    held = publish.lock(run.at("lock"))  # Until the program ends
    signal.signal(signal.SIGINT, signal.SIG_DFL)  # Python would wait for all builds first. They end with it: see together.py
    run.drop("tmp")  # A run that was stopped leaves its temporary files, which can be gigabytes
    os.makedirs(run.at("tmp"))
    os.environ["TMPDIR"] = os.path.abspath(run.at("tmp"))
    run.say(f"{run.today}: {len(chosen)} regions, up to {run.jobs} at once on {a.cores} cores")
    stopped = False
    try:
        if a.articles:
            run.all_articles(chosen)
        else:
            run.all(chosen, a.maps, a.timetables)
    except Exception as e:
        stopped = True
        traceback.print_exc()
        run.say(f"it stopped: {e}. Run it again to carry on.", look=True)
    if not stopped or any(run.counts.values()):
        run.end()
    run.tidy(stopped)
    run.drop("tmp")
    sys.exit(run.look)


if __name__ == "__main__":
    main()
