"""Finds the operators' files for the regions, and cuts from each the trips that call there.

The files come from Transitous (https://transitous.org), whose volunteers keep a list of open timetables all over the
world, look for new ones and mend them. https://transitous.org/sources/ has where each comes from and its license.
In Italy, netex.py adds what is only in the state's own catalog.

- `refresh` downloads what changed. A file that lost many of its trips is left out, and the last good one stays.
- `split` makes one GTFS file for each region that a file has stops in. Trips stay whole, so a journey can go beyond a
  map. Lines keep one point where the road bends by 3 m, because operators record far more than anyone can see.
  A file that ends soon, or did a few days ago, goes on with the trips of its last usual weeks. So does the metro, or
  one operator's buses, when only they end.
- `choose` takes the files for a region. An operator's trips are often in its own file, in the region's and in the
  country's. A file whose departures are nearly all in the ones before it is left out. That has to be so on a
  each day of a week, and for the metro, the trams and so on alone. versions.py finds the lines that
  the others still have twice.
- `lacking` tells how many of a region's stops have no timetable on a day, and `worst` whether that is so many that the
  region needs another source.
"""
import collections
import concurrent.futures
import csv
import datetime
import http.client
import io
import json
import math
import os
import random
import re
import shutil
import threading
import time
import urllib.parse
import urllib.request
import zipfile
from zoneinfo import ZoneInfo

import netex
import versions

SOURCE = "https://api.transitous.org/gtfs/"
RULES = 2  # Goes up by one when a change here, in versions.py, changes.py or network.py gives other trips from the same files. Every timetable is then made again
AHEAD = 400  # Days to keep. nigiri has room for 512
SOON = 28  # Days to look at, to tell whether a file is alive
FEWER = 0.6  # Of the trips on the same days in the last file. Less is a problem
BEND = 0.00003  # Degrees, about 3 m
PAST = 28  # Days before today where a file's usual weeks may be
ENDED = 14  # Days since a file's last day. Its operator is probably only late with the next one
REPEAT = 60  # Days that a file has to last. One that ends before gets its last weeks again until then
DOUBLE = 0.95  # Of a file's departures that are in others too. Of what is left, versions.py finds the lines that are there twice
SECOND = "_nap-"  # In the names of files that aren't from Transitous
LACKING = 0.2  # Of a region's stops. With more than that without a timetable on a day, it needs another source
FEW = 0.1  # Of a map's trips. Who has fewer doesn't decide until when its timetable is good
APART = 1_000_000  # More seconds than any day has, so that no departure is like one on another day
MODES = {0: 1, 1: 2, 7: 3, 2: 4, 4: 5}
NAMES = ["bus", "tram", "metro", "funicular", "train", "ferry"]  # Of these numbers. A bus is also anything else
LIKE = 25  # Departures of each file, region, kind and day for which the map has to have a similar one
NOWHERE = 900  # Seconds from one stop to the next at the same point that show that neither is there
STAY = 1800  # Seconds that a train may wait before it goes on as another trip
JOIN = 1200  # And when only its number says that it's the same train
SAMPLE = 100  # Departures of each file and region that the finished timetable has to have
REPLACES = re.compile(r"(SEV|EV)\b|SEV ?\d|(S|RB|RE|IRE|MEX|FEX|IC|ICE) ?\d")  # How lines of buses are called that run for a train
WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
DAY = datetime.timedelta(days=1)


# Downloads

def get(url, tries=4):
    for i in range(tries):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "gtfs-download"}), timeout=120)
        except OSError as e:
            if i == tries - 1 or getattr(e, "code", 500) < 500:
                raise
            time.sleep(5 * 3 ** i)


def listed(countries):
    """The files that Transitous uses now for these countries, such as "it", and what tells one version from the next."""
    config = get(SOURCE + "data/config.yml").read().decode()
    used = set(re.findall(r"^      path: (\S+\.gtfs\.zip)$", config, re.M))
    page = get(SOURCE).read().decode("utf-8", "replace")
    out = {}
    for link, version in re.findall(r'<a href="([^"]+\.gtfs\.zip)">[^<]*</a>\s+(\S+ \S+\s+\d+)', page):
        name = urllib.parse.unquote(link)
        if name in used and name.split("_")[0].split("-")[0] in countries and "/" not in name:
            out[name[:-len(".gtfs.zip")]] = (SOURCE + link, " ".join(version.split()))
    if not out:
        raise RuntimeError("Transitous has no list of files, or it looks different now")
    return out


def refresh(folder, countries, today, say, anyway=()):
    """Brings the files in a folder up to date. Returns the good ones, by name, with their version."""
    os.makedirs(folder, exist_ok=True)
    good, last = {}, {}
    for f in os.listdir(folder):
        if f.endswith(".json"):
            with open(os.path.join(folder, f)) as x:
                last[f[:-5]] = None, json.load(x)["seen"]
    mine = {name: x for name, x in last.items() if SECOND not in name and name.split("_")[0].split("-")[0] in countries}
    try:
        there = listed(countries)
    except Exception as e:
        if {name.split("_")[0].split("-")[0] for name in mine} != set(countries):
            raise
        say(f"Transitous can't be read, so its last files stay. {type(e).__name__}: {e}", look=True)
        there = mine
    if "it" in countries:
        try:
            there.update(netex.listed(get, today))
        except Exception as e:
            say(f"Italy's catalog can't be read, so its last files stay. {type(e).__name__}: {e}", look=True)
            there.update({name: x for name, x in last.items() if name.startswith("it_nap-")})
    reading = threading.Lock()

    def one(item):
        name, (url, version) = item
        path, note = os.path.join(folder, name + ".zip"), os.path.join(folder, name + ".json")
        had = json.load(open(note)) if os.path.exists(note) else None
        if had and had["version"] and not os.path.exists(path):
            had = None
        if not had or had["seen"] != version:
            new, kept = path + ".new", had["version"] if had else None
            try:
                with get(url) as a, open(new, "wb") as b:
                    shutil.copyfileobj(a, b, 1 << 20)
                    size = a.headers.get("Content-Length")
                    if size and b.tell() != int(size):
                        raise OSError(f"it has only {b.tell():,} of {int(size):,} bytes")
            except (OSError, http.client.HTTPException) as e:
                say(f"{name}: the download failed{', so the last good file stays' if kept else ''}. {e}", look=bool(kept))
                return name, path, kept
            seen = version
            with reading:
                try:
                    if name.startswith("it_nap-"):
                        netex.to_gtfs(new, new + ".zip")
                        os.replace(new + ".zip", new)
                    n = busy(new, today)
                    before = busy(path, today) if kept else 0
                    if n < FEWER * before and name not in anyway:
                        say(f"{name}: the new file is left out, because it has {n:,} trips in the next {SOON} days, and the last one {before:,}", look=True)
                    else:
                        os.replace(new, path)
                        kept = version
                except Exception as e:
                    # Closing a broken file fails too, and hides why
                    why = str(e.__context__ or e)
                    say(f"{name}: the new file can't be used{', so the last good one stays' if kept else ''}. {why}", look=bool(kept))
                    if why != "it has no trips":
                        seen = None  # The next run tries again
            for x in (new, new + ".zip"):
                if os.path.exists(x):
                    os.remove(x)
            had = {"seen": seen, "version": kept}
            with open(note, "w") as f:
                json.dump(had, f)
        return name, path, had["version"]

    # Several downloads at once, because Italy's server takes its time for each. But some files take gigabytes to read
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        for name, path, version in pool.map(one, sorted(there.items())):
            if version:
                good[name] = (path, version)
    return good


# Reading GTFS

MANY = 25  # More trams or metros than this, and no bus, is a mistake in the file. Only the largest networks have so many, and buses too


def german_types(head, rows, companies):
    """The rows of routes.txt with the types that they should have. Germany's file has most of Nuremberg's buses as trams and Bochum's
    as metros, but their operators there are called "Bus Nürnberg" and "BOGESTRA Bus". A metro's sign always has a U, so Bochum's 302
    is a tram. A tram that nobody else calls one would be a second line in the map, next to the same bus from another file."""
    at = {h: i for i, h in enumerate(head)}
    for r in rows:
        kind = at["route_type"]
        if r[kind].strip() in ("0", "1"):
            who = companies.get(r[at["agency_id"]] if "agency_id" in at else "", "").strip()
            sign = (r[at["route_short_name"]] if "route_short_name" in at else "").strip()
            if who.startswith("Bus ") or who.endswith(" Bus"):
                r[kind] = "3"
            elif who.startswith("U-Bahn "):
                r[kind] = "1"
            elif re.fullmatch(r"E?\d+E?", sign):
                r[kind] = "0"
        yield r


class Tables:
    def __init__(self, path):
        self.zip, self.is_german = zipfile.ZipFile(path), os.path.basename(path).startswith("de_")
        # Some have everything in a folder
        self.names = {os.path.basename(n): n for n in self.zip.namelist() if not n.startswith("__MACOSX")}

    def open(self, name):
        return io.TextIOWrapper(self.zip.open(self.names[name]), "utf-8-sig", errors="replace", newline="")

    def rows(self, name):
        """The header, and the rows as lists that are as long as it."""
        if name not in self.names:
            return [], iter(())
        rows = csv.reader(self.open(name), skipinitialspace=True)
        head = [h.strip() for h in next(rows, [])]
        size = len(head)
        rows = (r if len(r) == size else (r + [""] * size)[:size] for r in rows if r)
        if name == "routes.txt" and "route_type" in head and self.is_german:
            rows = german_types(head, rows, {r.get("agency_id", ""): r.get("agency_name", "") for r in self.dicts("agency.txt")})
        return head, rows

    def dicts(self, name):
        head, rows = self.rows(name)
        return (dict(zip(head, r)) for r in rows)

    def services(self, first):
        """The days of each service from `first` on, as a number with one bit for a day."""
        on, every = collections.defaultdict(int), [sum(1 << i for i in range(AHEAD) if (first + i * DAY).weekday() == d) for d in range(7)]
        at = lambda text: (datetime.date(int(text[:4]), int(text[4:6]), int(text[6:8])) - first).days
        for r in self.dicts("calendar.txt"):
            a, b = max(at(r["start_date"]), 0), min(at(r["end_date"]) + 1, AHEAD)
            if a < b:
                on[r["service_id"]] |= sum(every[i] for i, w in enumerate(WEEKDAYS) if r[w] == "1") & ((1 << b) - (1 << a))
        for r in self.dicts("calendar_dates.txt"):
            d = at(r["date"])
            if 0 <= d < AHEAD:
                on[r["service_id"]] = on[r["service_id"]] | 1 << d if r["exception_type"] == "1" else on[r["service_id"]] & ~(1 << d)
        return on


def busy(path, today):
    """How many trips a file has in the next days."""
    t = Tables(path)
    soon, on = (1 << SOON) - 1, t.services(today)
    head, rows = t.rows("trips.txt")
    at = head.index("service_id")
    count = collections.Counter(r[at] for r in rows)
    n = sum(ones(on.get(s, 0) & soon) * n for s, n in count.items())
    for name in ("stops.txt", "stop_times.txt", "routes.txt"):
        if name not in t.names:
            raise ValueError(f"it has no {name}")
    return n


def ones(bits):
    return bin(bits).count("1")


def seconds(text):
    h, m, s = text.split(":")
    return int(h) * 3600 + int(m) * 60 + int(s)


# One file for each region

def called(name):
    """A line's name. Catania's metro is NULL in its file, La Spezia's buses are None, and the catalog has numbers such as 8158_#1."""
    return re.sub(r"^(NULL|None)$|_#\d+$", "", name or "")


def with_kind(line, route_type, feed):
    """Germany's file calls the ICE 25 only 25, and says with its type that it's an ICE. Rome's calls the metro's line A MEA."""
    if route_type in ("1", "400", "401", "402"):
        return re.sub(r"^ME(?=[A-Z]\d?$)", "", line)
    return f"{'ICE' if route_type == '101' else 'IC'} {line}" if feed.startswith("de_") and route_type in ("101", "102") and line.isdigit() else line


# What some write before a line's number, which isn't on its sign: Mannheim's tram 5 is "RNV 5", and Palermo's tram 1 is "TRAM1"
WORDS = re.compile(r"^(RNV|Linea|Lin\.|Tram|Route)\s*(?=\d)", re.IGNORECASE)


def line_of(short, long, agency):
    """A line's name from its row. Germany's file calls the trains of some small companies only DRF, such as WESTbahn's and the
    European Sleeper's. Their company's name says more."""
    return agency if short == "DRF" and agency else re.sub(WORDS, "", called(short)) or called(long)


def same_train(blocks, numbers, edges, on, stations):
    """The blocks of trains that go on as another trip with the same number, though the file doesn't say that they do, and all
    trips that go on in that way. Austria's
    joins Munich to Bologna from Kufstein on, but not its first trip, and nobody can change there in two minutes. And Budapest
    to Munich is in two blocks, one on either side of the border. nigiri joins the trips of a block where one begins at the very
    stop that another ended at, on the days that both run."""
    station = lambda stop: stations.get(stop) or stop
    # In some small railways' timetables, a train keeps its number when it goes back
    back = lambda trip, other: station(edges[trip][0][1]) == station(edges[other][1][1])
    begin = collections.defaultdict(list)
    for trip, (first, _) in edges.items():
        for key in ("number", numbers.get(trip)), ("block", blocks.get(trip)):
            if key[1]:
                begin[key, first[1]].append(trip)
    after, before = collections.defaultdict(set), collections.defaultdict(set)
    for trip, (_, end) in edges.items():
        for key in ("number", numbers.get(trip)), ("block", blocks.get(trip)):
            for other in begin.get((key, end[1]), ()):
                if other != trip and 0 <= edges[other][0][2] - end[2] <= JOIN and on[trip] & on[other]:
                    after[trip].add(other)
                    before[other].add(trip)
    # Every trip's block, and a block's trips
    block = {trip: blocks.get(trip) or f"number {numbers.get(trip)} of {trip}" for trip in edges}
    trips, out = collections.defaultdict(set), {}
    for trip, x in block.items():
        trips[x].add(trip)

    def strangers(a, b):
        """Whether nigiri would join other trips too if the two blocks were one."""
        return any(edges[x][1][1] == edges[y][0][1] and edges[y][0][2] > edges[x][0][2] and on[x] & on[y] and not (numbers.get(x) == numbers.get(y) and y in after[x])
                   for one, two in ((a, b), (b, a)) for x in trips[one] for y in trips[two])

    for trip in sorted(after, key=lambda x: (edges[x][0][2], x)):
        for other in sorted(after[trip]):
            if not numbers.get(trip) or numbers.get(trip) != numbers.get(other) or block[trip] == block[other]:
                continue
            days = on[trip] & on[other]
            # With two trains to choose from on one day, nobody knows which one it is
            unsure = any(days & on[x] for x in (after[trip] | before[other]) - {trip, other})
            if unsure or back(trip, other) or strangers(block[trip], block[other]):
                continue
            keep, gone = sorted((block[trip], block[other]), key=lambda x: (x.startswith("number "), x != block[trip]))
            trips[keep] |= trips.pop(gone)
            for x in trips[keep]:
                block[x] = out[x] = keep
    on_as = lambda trip, other: numbers.get(trip) and numbers.get(trip) == numbers.get(other) and block[trip] == block[other] and not back(trip, other)
    return {trip: x for trip, x in out.items() if x != blocks.get(trip)}, {trip for trip, others in after.items() if any(on_as(trip, x) for x in others)}


def going_on(blocks, edges, on, calls, stations):
    """The regions of the trips that are one train with a trip that calls there. Austria's file has Munich to Bologna as three
    trips, and the last one begins at the Brenner, behind the border. `edges` has each trip's first and last call."""
    station = lambda stop: stations.get(stop) or stop
    by = collections.defaultdict(list)
    for trip, (first, _) in edges.items():
        by[blocks[trip], station(first[1])].append(trip)
    near = collections.defaultdict(set)
    for trip, (_, end) in edges.items():
        for after in by[blocks[trip], station(end[1])]:
            if after != trip and 0 <= edges[after][0][2] - end[2] <= STAY and on[trip] & on[after]:
                near[trip].add(after)
                near[after].add(trip)
    out, open_ = {}, [(trip, calls[trip]) for trip in near if calls.get(trip)]
    while open_:
        trip, bits = open_.pop()
        for other in near[trip]:
            has = out.get(other, calls.get(other, 0))
            if bits & ~has:
                out[other] = has | bits
                open_.append((other, out[other]))
    return out


def station_of(stations):
    """What gives the station of a stop, a platform or an entrance. `stations` has what each is part of."""
    def whole(stop):
        for _ in range(4):  # An area of a platform of a station, and no more than that in a file with a circle
            if not stations.get(stop):
                break
            stop = stations[stop]
        return stop
    return whole


def cut_stops(t, work, needs):
    """Writes the stops of each region's trips, with all of their stations, and the ways between them. Without this, each of
    Germany's 68 regions has all of its 500,000 stops. `needs` gives a stop's regions, as bits."""
    for table, ends in (("stops.txt", ("stop_id",)), ("transfers.txt", ("from_stop_id", "to_stop_id")), ("pathways.txt", ("from_stop_id", "to_stop_id"))):
        if table not in t.names:
            continue
        head, rows = t.rows(table)
        ends = [head.index(x) for x in ends if x in head]
        files = {k: open(os.path.join(f, table), "w", newline="", encoding="utf-8") for k, f in work.items()}
        try:
            writers = {k: csv.writer(f, lineterminator="\n") for k, f in files.items()}
            for w in writers.values():
                w.writerow(head)
            for r in rows:
                bits = -1
                for i in ends:
                    if r[i]:  # Some changes are between two trips, without a stop
                        bits &= needs(r[i])
                if bits:
                    for k, w in writers.items():
                        if bits >> k & 1:
                            w.writerow(r)
        finally:
            for f in files.values():
                f.close()


def split(path, name, regions, out, today, only=None, bend=BEND):
    """Writes out/<region>/<name>.zip and, beside it, what `choose` needs. Returns the regions that got one. `only` leaves
    out everything but a kind, such as "train". `bend` is how far, in degrees, a line's way may be off."""
    import numpy as np
    import shapely
    from array import array
    t = Tables(path)
    # A Monday to Sunday that aren't between the years on December 31. School buses stop on such days
    week = [-today.weekday() % 7 + 14 + i for i in range(7)]

    # Where the stops are
    head, rows = t.rows("stops.txt")
    i, lat, lon, up, named = (head.index(x) if x in head else None for x in ("stop_id", "stop_lat", "stop_lon", "parent_station", "stop_name"))
    spots, parents, names, stations = {}, {}, {}, {}
    for r in rows:
        names[r[i]] = r[named] if named is not None else ""
        stations[r[i]] = r[up] if up is not None else ""
        try:
            spots[r[i]] = (float(r[lat]), float(r[lon]))
        except ValueError:
            parents[r[i]] = r[up] if up is not None else ""
    spots.update({s: spots[p] for s, p in parents.items() if p in spots})
    ids = list(spots)
    if not ids:
        return []
    at = np.array([spots[s] for s in ids])
    home = {}
    for k, region in enumerate(regions):
        w, s, e, n = region["bbox"]
        near = np.where((at[:, 1] >= w) & (at[:, 1] <= e) & (at[:, 0] >= s) & (at[:, 0] <= n))[0]
        if len(near):
            shapely.prepare(region["border"])
            for j in near[shapely.contains_xy(region["border"], at[near, 1], at[near, 0])]:
                home.setdefault(ids[j], k)
    if not home:
        return []

    # Which trips call where
    companies = {r.get("agency_id", ""): r.get("agency_name", "") for r in t.dicts("agency.txt")}
    named_line = lambda r: line_of(r.get("route_short_name"), r.get("route_long_name"), companies.get(r.get("agency_id", "")))
    kinds = {r["route_id"]: NAMES[MODES.get(basic(int(r.get("route_type") or 3)), 0)] + (f" of {companies.get(r.get('agency_id', ''), '?')}" if len(companies) > 1 else "") for r in t.dicts("routes.txt")}
    lines = collections.defaultdict(set)
    for r in t.dicts("routes.txt"):
        lines[kinds[r["route_id"]]].add(named_line(r))
    for kind, signs in lines.items():
        who = kind.partition(" of ")[2]
        if kind.startswith(("tram", "metro")) and len(signs) > MANY and not lines.get("bus" + kind.removeprefix("tram").removeprefix("metro")):
            print(f"  WARNING: {name} calls all {len(signs)} lines of {who or 'its operator'} a {kind.partition(' of ')[0]}. If most are buses, mend it as german_types does.", flush=True)
    trip_head, rows = t.rows("trips.txt")
    b, c = (trip_head.index(x) for x in ("route_id", "service_id"))
    counts = collections.defaultdict(collections.Counter)
    for r in rows:
        counts[kinds.get(r[b])][r[c]] += 1
    on, ends, repeated, apart = prolong_kinds(t.services(today - PAST * DAY), counts, lines, today)
    service = lambda r: f"{kinds[r[b]]}:{r[c]}" if kinds.get(r[b]) in apart else r[c]
    modes = {r["route_id"]: MODES.get(basic(int(r.get("route_type") or 3)), 0) for r in t.dicts("routes.txt")}
    routes = {r["route_id"]: (r.get("agency_id", ""), named_line(r)) for r in t.dicts("routes.txt")
              if public(int(r.get("route_type") or 3)) and only in (None, NAMES[modes[r["route_id"]]])}
    if not routes:
        return []
    trip_head, rows = t.rows("trips.txt")
    a, b, c = (trip_head.index(x) for x in ("trip_id", "route_id", "service_id"))
    block = trip_head.index("block_id") if "block_id" in trip_head else None
    number, sign = (trip_head.index(x) if x in trip_head else None for x in ("trip_short_name", "trip_headsign"))
    trips, blocks, trains = {}, {}, {}  # And the trains that go on as another trip, and the numbers of all trains
    for r in rows:
        if on.get(service(r)) and r[b] in routes:
            trips[r[a]] = r[b], service(r)
            if block is not None and NAMES[modes[r[b]]] == "train":
                if r[block]:
                    blocks[r[a]] = r[block]
                if number is not None and re.search(r"\d", r[number]):
                    trains[r[a]] = r[number]
    often = collections.Counter(trains.values())
    trains = {trip: x for trip, x in trains.items() if often[x] > 1}
    repeats = {r["trip_id"] for r in t.dicts("frequencies.txt")}
    time_head, rows = t.rows("stop_times.txt")
    a, b = time_head.index("trip_id"), time_head.index("stop_id")
    calls, times, go, order, edges = collections.defaultdict(int), {}, time_head.index("departure_time"), time_head.index("stop_sequence"), {}
    # An operator who doesn't know where some stops are puts them all in the middle of the country. In Sicily's file, coaches
    # take an hour from Catania to Ragusa without moving
    at_point = collections.defaultdict(set)
    for s, spot in spots.items():
        at_point[spot].add(names[s])
    crowded, odd, before = {s for s, spot in spots.items() if len(at_point[spot]) > 2}, collections.defaultdict(set), None
    for r in rows:
        if r[a] in trips:
            if r[b] in crowded:
                if before and before[a] == r[a] and spots[before[b]] == spots[r[b]] and names[before[b]] != names[r[b]] and before[go] and r[go] and seconds(r[go]) - seconds(before[go]) >= NOWHERE:
                    odd[spots[r[b]]].add(frozenset((names[before[b]], names[r[b]])))
                before = r
            else:
                before = None
            times[r[a]] = hash((times.get(r[a]), r[b], r[go]))
            k = home.get(r[b])
            if k is not None:
                calls[r[a]] |= 1 << k
            if r[go] and (r[a] in blocks or r[a] in trains):
                first, end = edges.get(r[a]) or (None, None)
                at = int(r[order]), r[b], seconds(r[go])
                edges[r[a]] = min(first or at, at), max(end or at, at)
    nowhere = {point for point, pairs in odd.items() if len(pairs) > 2}
    lost = {s for s in crowded if spots[s] in nowhere}
    if lost:
        home = {s: k for s, k in home.items() if s not in lost}
        calls.clear()
        for r in t.rows("stop_times.txt")[1]:
            if r[a] in trips and r[b] in home:
                calls[r[a]] |= 1 << home[r[b]]
        print(f"  {name}: {len(lost)} stops are left out, because nobody knows where they are, such as {', '.join(sorted({names[s] for s in lost})[:3])}", flush=True)
    days = {x: on[trips[x][1]] for x in edges}
    joined, further = same_train(blocks, trains, edges, days, stations)
    blocks |= joined
    # A sign with a trip's own last stop says too little when the train goes on. Without one, nigiri has the whole train's.
    # A block can also be a train that turns around, as another number, and then the sign is right
    signless = {x: {names[edges[x][1][1]], names.get(stations.get(edges[x][1][1]))} for x in further}
    for trip, bits in going_on(blocks, {x: e for x, e in edges.items() if x in blocks}, days, calls, stations).items():
        calls[trip] = bits
    # Some have the same trip two or three times on a day, and the app would show each
    there, days_of, double = collections.defaultdict(int), {}, False
    for trip, h in times.items():
        route, s = trips[trip]
        if trip in calls and trip not in repeats:
            key = (*routes[route], modes[route], h)
            days = on[s] & ~there[key]
            there[key] |= on[s]
            if not days:
                del calls[trip]
            elif days != on[s]:
                new = f"{s}~{len(days_of)}" if (s, days) not in days_of else days_of[s, days]
                days_of[s, days], ends[new], on[new], trips[trip] = new, ends[s], days, (route, new)
            double = double or days != on[s]
    del times, there
    used = 0
    for bits in calls.values():
        used |= bits
    used = [k for k in range(len(regions)) if used >> k & 1]
    if not used:
        return []

    work = {}
    for k in used:
        folder = os.path.join(out, regions[k]["id"], name + ".new")
        shutil.rmtree(folder, ignore_errors=True)
        os.makedirs(folder)
        work[k] = folder
    try:
        files = {k: open(os.path.join(f, "stop_times.txt"), "w", newline="", encoding="utf-8") for k, f in work.items()}
        writers = {k: csv.writer(f, lineterminator="\n") for k, f in files.items()}
        for w in writers.values():
            w.writerow(time_head)
        # And the departures on those days, with the next stop, and some of any day that the timetable has to have
        go, pick, order = (time_head.index(x) if x in time_head else None for x in ("departure_time", "pickup_type", "stop_sequence"))
        tests, samples, seen, dice, last = {k: array("d") for k in used}, {k: [] for k in used}, collections.Counter(), random.Random(7), None
        soon, likes = (1 << 14) - 2, collections.defaultdict(list)
        # A way is a network, its line, its stops and their times. Ways with the same network and stops are in one group,
        # trains only when they have the same times too
        ways, way_of, groups, patterns, now = {}, {}, {}, {}, [None, [], []]
        whole = station_of(stations)
        called_at = collections.defaultdict(int)  # The regions whose trips call at a station

        def end_trip():
            trip, stops, minutes = now
            if trip and trip not in repeats:
                route = trips[trip][0]
                who, mode, times = routes[route][0], modes[route], array("h", minutes).tobytes()
                stops = patterns.setdefault(tuple(stops), (len(patterns), stops))
                group = groups.setdefault((who, mode, stops[0], times if NAMES[mode] == "train" else None), len(groups))
                way_of[trip] = ways.setdefault((who, mode, routes[route][1], group, stops[0], times), (len(ways), stops[1]))[0]

        for r in t.rows("stop_times.txt")[1]:
            bits = calls.get(r[a])
            if not bits or r[b] in lost:
                continue
            if r[a] != now[0]:
                end_trip()
                now = [r[a], [], []]
            if r[b] in spots:
                now[1].append(r[b])
                now[2].append(seconds(r[go]) // 60 if r[go] else -1)
            called_at[whole(r[b])] |= bits
            for k in used if ones(bits) > 1 else (bits.bit_length() - 1,):
                if bits >> k & 1:
                    writers[k].writerow(r)
            if last and last[a] == r[a] and last[go] and r[go] and r[b] in spots:
                k = home.get(last[b])
                if k is not None and (pick is None or last[pick] in ("", "0")) and int(last[order]) < int(r[order]) and r[a] not in repeats:
                    days = on[trips[r[a]][1]]
                    for i, test in enumerate(week):
                        if days >> test & 1:
                            tests[k].extend((*spots[last[b]], i * APART + seconds(last[go]), *spots[r[b]], i * APART + seconds(r[go]), modes[trips[r[a]][0]]))
                    # Some departures by each kind on each day of a week, to see that the map has the like
                    for test in week:
                        if days >> test & 1:
                            key = k, modes[trips[r[a]][0]], test
                            seen[key] += 1
                            j = len(likes[key]) if len(likes[key]) < LIKE else dice.randrange(seen[key])
                            if j < LIKE:
                                likes[key][j:j + 1] = [(*spots[last[b]], last[go])]
                    if days & soon:
                        seen[k] += 1
                        j = len(samples[k]) if len(samples[k]) < SAMPLE else dice.randrange(seen[k])
                        if j < SAMPLE:
                            samples[k][j:j + 1] = [(r[a], last[b], last[go])]
            last = r
        end_trip()
        for f in files.values():
            f.close()

        # The other tables
        cut_stops(t, work, lambda stop: called_at.get(whole(stop), 0))
        others = ["agency.txt", "levels.txt", "frequencies.txt", "feed_info.txt"]
        if not repeated and not apart and not double:
            others += ["calendar.txt", "calendar_dates.txt"]
        shape = trip_head.index("shape_id") if "shape_id" in trip_head else None
        a, b, c = (trip_head.index(x) for x in ("trip_id", "route_id", "service_id"))
        numbers, shapes, services, lines = {}, {}, {k: collections.Counter() for k in used}, {k: collections.Counter() for k in used}
        files = {k: open(os.path.join(f, "trips.txt"), "w", newline="", encoding="utf-8") for k, f in work.items()}
        writers = {k: csv.writer(f, lineterminator="\n") for k, f in files.items()}
        for w in writers.values():
            w.writerow([*trip_head, "way"])
        rides, runs = {k: collections.defaultdict(lambda: [0] * 7) for k in used}, collections.defaultdict(int)  # And a way's dates
        networks = {k: collections.defaultdict(lambda: (set(), collections.Counter())) for k in used}  # Their lines and services
        for r in t.rows("trips.txt")[1]:
            if r[a] not in calls:
                continue
            r[c] = trips[r[a]][1]
            if r[a] in blocks:
                r[block] = blocks[r[a]]
                if sign is not None and r[sign] in signless.get(r[a], ()):
                    r[sign] = ""
            way = way_of.get(r[a])
            if way is not None:
                runs[way] |= on[r[c]]
                if number is not None and (found := re.findall(r"\d+", r[number])):
                    numbers.setdefault(way, set()).add(int(found[-1]))
            for k in used:
                if calls.get(r[a], 0) >> k & 1:
                    writers[k].writerow([*r, "" if way is None else way])
                    services[k][r[c]] += 1
                    if way is not None:
                        for i, day in enumerate(week):
                            rides[k][way][i] += on[r[c]] >> day & 1
                        its = networks[k][routes[r[b]][0], modes[r[b]]]
                        its[0].add(routes[r[b]][1])
                        its[1][r[c]] += 1
                    lines[k][r[b]] += ones(on[r[c]] & ((1 << SOON) - 1))
                    if shape is not None and r[shape]:
                        shapes[r[shape]] = shapes.get(r[shape], 0) | 1 << k
        for f in files.values():
            f.close()
        write_shapes(t, shapes, work, bend)
        agencies = {r.get("agency_id", ""): r for r in t.dicts("agency.txt")}
        zone = next((r["agency_timezone"] for r in agencies.values() if r.get("agency_timezone")), regions[used[0]]["timezone"])
        every = list(ways.items())
        for k in used:
            if repeated or apart or double:
                with open(os.path.join(work[k], "calendar_dates.txt"), "w", encoding="utf-8", newline="") as y:
                    w = csv.writer(y, lineterminator="\n")
                    w.writerow(["service_id", "date", "exception_type"])
                    w.writerows((x, f"{today + i * DAY:%Y%m%d}", 1) for x in services[k] for i in range(on[x].bit_length()) if on[x] >> i & 1)
            with open(os.path.join(work[k], "routes.txt"), "w", encoding="utf-8", newline="") as y:
                head, rows = t.rows("routes.txt")
                kind, agency = head.index("route_type"), head.index("agency_id") if "agency_id" in head else None
                write = lambda h, x, r: with_kind(line_of(x, None, companies.get(r[agency]) if agency is not None else None), r[kind], name) if h == "route_short_name" else called(x) if h.endswith("_name") else x
                csv.writer(y, lineterminator="\n").writerows([head, *([write(h, x, r) for h, x in zip(head, r)] for r in rows)])
            for other in others:
                if other in t.names:
                    with t.zip.open(t.names[other]) as x, open(os.path.join(work[k], other), "wb") as y:
                        shutil.copyfileobj(x, y, 1 << 20)
            target = os.path.join(out, regions[k]["id"], name)
            with zipfile.ZipFile(target + ".zip.new", "w", zipfile.ZIP_DEFLATED, compresslevel=1) as z:
                for x in sorted(os.listdir(work[k])):
                    z.write(os.path.join(work[k], x), x)
            shutil.rmtree(work[k])  # Each region has all of a country's stops, which is gigabytes for Germany's
            by = collections.Counter()
            for route, n in lines[k].items():
                by[agencies.get(routes[route][0], next(iter(agencies.values()), {})).get("agency_name", name).split("\t")[0].strip()] += n
            # The app says that the times are those of earlier weeks, and that for the whole map. So a small operator's end doesn't count, but a metro's does
            late = {s: n for s, n in services[k].items() if s.startswith(tuple(f"{x}:" for x in apart))}
            count = lambda some: sum(per_day(some, on)[:SOON])
            skipped = set(late) if count(late) < FEW * count(services[k]) and not any(s.startswith("metro") for s in late) else set()
            again = repeated or (today + REPEAT * DAY if late and not skipped else None)
            info = {"feed": name, "agencies": [x for x, n in by.most_common() if n], "trips": sum(by.values()), "last": min([last_day(services[k], on, today), *(ends[x] for x in services[k] if x not in skipped)]).isoformat(),
                    "repeated": again.isoformat() if again else None, "ended": {x: f"{day}" for x, day in apart.items() if any(s.startswith(x + ":") for s in services[k])},
                    "expected": expected(samples[k], trips, routes, on, spots, names, zone, today)}
            its = list(networks[k])
            info["day"] = today.isoformat()
            info["like"] = [[lat, lon, noon(today + day * DAY, zone) - 43200 + seconds(at), mode] for (of, mode, day), some in likes.items() if of == k for lat, lon, at in some]
            info["networks"] = [{"name": agencies.get(who, {}).get("agency_name", name), "mode": NAMES[mode], "lines": sorted(networks[k][who, mode][0]),
                                 "good": (min(last_day(networks[k][who, mode][1], on, today), *(ends[s] for s in networks[k][who, mode][1]), today + SOON * DAY) - today).days} for who, mode in its]
            for i, key in enumerate(its):
                # How many trips there are on each day. A file can lack a single one
                info["networks"][i]["days"] = [sum(n for s, n in networks[k][key][1].items() if on[s] >> d & 1) for d in range(max(on[s] for s in networks[k][key][1]).bit_length())]
            info["week"] = week[0]
            table, their_lines, their_numbers, dates, rows, place = [], [], [], [], array("f"), {key: i for i, key in enumerate(its)}
            for way, days in rides[k].items():
                (who, mode, line, group, _, times), (_, stops) = every[way]
                for x, y, at in zip(stops, stops[1:], array("h", times)):
                    if home.get(x) == k:
                        rows.extend((len(table), *spots[x], *spots[y], at))
                table.append([way, place[who, mode], group, *days])
                dates.append(runs[way])
                their_lines.append(line)
                their_numbers.append(numbers.get(way, ()))
            versions.save(target + ".ways.npz", table, their_lines, dates, rows, their_numbers)
            np.save(target + ".npy.new", np.array(tests[k], dtype=np.float64).reshape(-1, 7), allow_pickle=False)
            os.replace(target + ".npy.new.npy", target + ".npy")
            os.replace(target + ".zip.new", target + ".zip")
            with open(target + ".json", "w") as f:
                json.dump(info, f, ensure_ascii=False)
    finally:
        for folder in work.values():
            shutil.rmtree(folder, ignore_errors=True)
    return [regions[k]["id"] for k in used]


def write_shapes(t, shapes, work, bend=BEND):
    """Writes each way once, and makes the trips whose way is another's twin use that one."""
    import numpy as np
    import shapely
    from array import array
    head, rows = t.rows("shapes.txt")
    if not head or not shapes:
        return
    a, lat, lon, order, along = (head.index(x) if x in head else None for x in ("shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence", "shape_dist_traveled"))
    points = {}
    for r in rows:
        if r[a] in shapes:
            points.setdefault(r[a], array("d")).extend((float(r[order]), float(r[lon]), float(r[lat]), float(r[along] or "nan") if along is not None else 0))
    files = {k: open(os.path.join(f, "shapes.txt"), "w", encoding="utf-8", newline="") for k, f in work.items()}
    writers = {k: csv.writer(f, lineterminator="\n") for k, f in files.items()}
    for w in writers.values():
        w.writerow(["shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence", "shape_dist_traveled"][:5 if along is not None else 4])
    first, twins = {}, {}
    for name, flat in points.items():
        p = np.array(flat).reshape(-1, 4)
        p = p[np.argsort(p[:, 0], kind="stable")]
        if len(p) > 2:
            p = shapely.get_coordinates(shapely.simplify(shapely.linestrings(p[:, 1:]), bend, preserve_topology=False), include_z=True)
        else:
            p = p[:, 1:]
        twin = first.setdefault((shapes[name], p.round(6).tobytes()), name)
        if twin != name:
            twins[name] = twin
            continue
        lines = [[name, f"{y:.6f}", f"{x:.6f}", i] + ([("" if d != d else f"{d:.10g}")] if along is not None else []) for i, (x, y, d) in enumerate(p.tolist())]
        for k, w in writers.items():
            if shapes[name] >> k & 1:
                w.writerows(lines)
    for f in files.values():
        f.close()
    for f in work.values() if twins else ():
        path = os.path.join(f, "trips.txt")
        with open(path, encoding="utf-8", newline="") as old, open(path + ".new", "w", encoding="utf-8", newline="") as new:
            rows, w = csv.reader(old), csv.writer(new, lineterminator="\n")
            head = next(rows)
            at = head.index("shape_id")
            w.writerow(head)
            for row in rows:
                row[at] = twins.get(row[at], row[at])
                w.writerow(row)
        os.replace(path + ".new", path)


def per_day(services, on):
    """How many trips there are on each day, with the number of trips of each service."""
    days = [0] * AHEAD
    for s, n in services.items():
        bits = on.get(s, 0)
        while bits:
            low = bits & -bits
            days[low.bit_length() - 1] += n
            bits ^= low
    return days


def last_day(services, on, first):
    """The last day with at least a third of the trips of a usual day. Many files have a few trips for years."""
    days = per_day(services, on)
    some = sorted(n for n in days[:PAST + SOON] if n) or sorted(n for n in days if n)
    return first + max((i for i, n in enumerate(days) if some and n >= some[len(some) // 2] / 3), default=-1) * DAY


def prolong(on, services, today):
    """The days of each service from today on, the file's last day, and the day until which its last weeks are repeated.

    `on` begins PAST days before today. The last is None for a file that goes on for long enough, or that ended too long ago.
    """
    first, end = today - PAST * DAY, PAST + REPEAT
    last = last_day(services, on, first)
    if not today - ENDED * DAY <= last < today + REPEAT * DAY:
        return {s: bits >> PAST for s, bits in on.items()}, last, None
    # For each day of the week the last one that isn't a holiday
    days, final, usual = per_day(services, on), (last - first).days, {}
    for d in range(7):
        same = [i for i in range(final, max(final - PAST, -1), -1) if i % 7 == d]
        usual[d] = next((i for i in same if days[i] >= 2 / 3 * max(days[j] for j in same)), None)
    out = {}
    for s, bits in on.items():
        bits &= (1 << final + 1) - 1
        out[s] = (bits | sum(1 << i for i in range(final + 1, end + 1) if usual[i % 7] is not None and bits >> usual[i % 7] & 1)) >> PAST
    return out, last, today + REPEAT * DAY


def public(route_type):
    """Whether a type of the longer list belongs on a map: not planes, and not people who offer a seat in their own car."""
    return not (1100 <= route_type < 1200 or 1550 <= route_type < 1600)


def basic(route_type):
    """A type of the longer list as one of the short one."""
    return {1: 2, 4: 1, 9: 0, 10: 4, 12: 4, 14: 7}.get(route_type // 100, 3) if route_type >= 100 else route_type


def prolong_kinds(on, counts, lines, today):
    """Like `prolong`, but also for the metro or the buses of one operator that end while the rest of their file goes on.

    `counts` has the trips of each service by kind, such as "metro of Atac", and `lines` the names of its lines. The last
    result has the kinds that end, with their last day. Their services are named "metro of Atac:…", because others can be
    on the same ones.
    """
    first, rest, apart = today - PAST * DAY, collections.Counter(), {}
    whole = last_day(sum(counts.values(), collections.Counter()), on, first)
    lasts = {k: last_day(services, on, first) for k, services in counts.items()}
    plain = lambda k: re.sub(r"\W", "", k).lower()
    for k, services in counts.items():
        last = lasts[k]
        # A few trips on the night after the last day are normal. More after that is a timetable with fewer trips
        over = not any(per_day(services, on)[(last - first).days + 8:])
        late = k and over and last < whole and today - ENDED * DAY <= last < today + REPEAT * DAY
        # "Jacobs Reisedienst" ends, and "Jacobs-Reisedienst" has its lines from then on
        renamed = late and any(x and plain(x) == plain(k) and day > last for x, day in lasts.items())
        if late and not renamed and not for_a_while(k, last, on, counts, lines, first):
            apart[k] = last
        else:
            rest += services
    out, until, repeated = prolong(on, rest, today)
    ends = dict.fromkeys(rest, until)
    for k in apart:
        days, _, _ = prolong({s: on.get(s, 0) for s in counts[k]}, counts[k], today)
        out.update({f"{k}:{s}": bits for s, bits in days.items()})
        ends.update(dict.fromkeys((f"{k}:{s}" for s in counts[k]), apart[k]))
    return out, ends, repeated, apart


def for_a_while(kind, last, on, counts, lines, first):
    """Whether these buses only replace trains or trams for a while. Then their end is no late timetable. Germany's file
    names them after the railway, and their lines after the trains'."""
    if re.search(r"\bSEV\b|ersatz", kind, re.I):  # Schienenersatzverkehr
        return True
    if not kind.startswith("bus"):
        return False
    rails = [x + kind[len("bus"):] for x in ("train", "tram")]
    trains, names = rails[0], [x for x in lines.get(kind, ()) if x]
    of_rails = {x for rail in rails for x in lines.get(rail, ())}
    if sum(x in of_rails or bool(REPLACES.match(x)) for x in names) > len(names) / 2:
        return True
    # A city whose operator has a few trains too keeps its buses
    return trains in counts and last_day(counts[trains], on, first) > last and max(per_day(counts[trains], on)) > max(per_day(counts[kind], on))


def noon(day, zone):
    return int(datetime.datetime(day.year, day.month, day.day, 12, tzinfo=ZoneInfo(zone)).timestamp())


def expected(samples, trips, routes, on, spots, names, zone, today):
    """Departures as latitude, longitude, Unix time, line, stop, trip and the day of its timetable."""
    out, dice = [], random.Random(7)
    for trip, stop, at in samples:
        route, service = trips[trip]
        day = today + dice.choice([i for i in range(1, 14) if on[service] >> i & 1]) * DAY
        out.append([*spots[stop], noon(day, zone) - 43200 + seconds(at), routes[route][1], names[stop], trip, day.isoformat()])
    return out


# The files for one region

def measured(departures, lat):
    """In meters, with a minute as 150 of them. Two departures are the same when they are no more apart, at this stop and
    at the next."""
    k = 111200 * math.cos(math.radians(lat))
    return departures[:, :6] * [111200, k, 2.5, 111200, k, 2.5]


def like(folder):
    """What `split` picked from every file, also from those that aren't used: a mistake in choosing them shows here."""
    out = []
    for f in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        if f.endswith(".json"):
            with open(os.path.join(folder, f)) as x:
                info = json.load(x)
            if (info["repeated"] or info["last"]) > datetime.date.today().isoformat():
                # After its last day, it only repeats its last weeks, and a newer file may have other times
                end = datetime.datetime.fromisoformat(info["last"]).replace(tzinfo=datetime.timezone.utc).timestamp() + 86400
                out += [[*e, info["feed"]] for e in info["like"] if e[2] < end]
    return out


def lacking(folder, spots, second=True):
    """The part of these stops, from check.stops, that no line calls at, on each day from Monday to Sunday. Without `second`, with Transitous's files alone."""
    import numpy as np
    from scipy.spatial import cKDTree
    files = [np.load(os.path.join(folder, info["feed"] + ".npy")) for info in alive(folder, second=second) if info["trips"]]
    calls = np.concatenate([np.zeros((0, 7)), *files])
    at = np.array(spots, dtype=float)
    scale = [111200, 111200 * math.cos(math.radians(at[0, 0]))]
    out = []
    for day in range(7):
        there = calls[calls[:, 2] // APART == day]
        there = np.unique(np.concatenate([there[:, 0:2], there[:, 3:5]]), axis=0)
        out.append(float((cKDTree(there * scale).query(at[:, :2] * scale)[0] > at[:, 2]).mean()) if len(there) else 1.0)
    return out


def worst(parts):
    """The day with the most stops without a timetable, and their part. None when the timetables are enough.
    Sunday doesn't count, because many buses don't run then."""
    day = max(range(6), key=lambda d: parts[d])
    return (day, parts[day]) if parts[day] > LACKING else None


def alive(folder, say=lambda text: None, second=True):
    """What `split` wrote about each file that hasn't ended. `second` takes those that aren't from Transitous too."""
    for f in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        if f.endswith(".json") and (second or SECOND not in f):
            with open(os.path.join(folder, f)) as a:
                info = json.load(a)
            if (info["repeated"] or info["last"]) <= datetime.date.today().isoformat():
                say(f"{info['feed']} is left out: it ends on {info['last']}")
            else:
                yield info


def choose(folder, say=print):
    """The files for a region, the one with the most departures first, as timetable.py wants them."""
    import numpy as np
    from scipy.spatial import cKDTree
    found = []
    for info in alive(folder, say):
        if info["trips"]:
            for kind, last in info["ended"].items():
                say(f"{info['feed']}: the {kind} ends on {last}, before the rest. Its last weeks are repeated")
            found.append((info, np.load(os.path.join(folder, info["feed"] + ".npy"))))
    # Of the same file from Transitous and from Italy's catalog, the first has its mistakes mended
    found.sort(key=lambda x: (-len(x[1]), SECOND in x[0]["feed"], -x[0]["trips"], x[0]["feed"]))
    out, there, lat, dice = [], [], 0, np.random.default_rng(7)
    for info, test in found:
        if len(test) >= 20 and there:
            # A file can be the only one with the metro on Sundays, though its buses are in another
            days = (test[:, 2] // APART).astype(int)
            groups = [test[days == day] for day in range(7)] + [test[(days == day) & (test[:, 6] == mode)] for day in range(7) for mode in MODES.values()]
            some = [g[dice.permutation(len(g))[:3000]] for g in [test, *groups] if len(g) >= 20]
            these = measured(np.concatenate(some), lat)
            # A metro has to be a metro there too. Italy's catalog has Turin's trams as buses
            kinds = np.concatenate(some)[:, 6]
            there_too = np.zeros(len(these), bool)
            for every, by_kind in there:
                there_too |= np.isfinite(every.query(these, p=np.inf, distance_upper_bound=150)[0]) & (kinds == 0)
                there_too |= np.isfinite(by_kind.query(np.column_stack([these, kinds * APART]), p=np.inf, distance_upper_bound=150)[0])
            share = min(x.mean() for x in np.split(there_too, np.cumsum([len(g) for g in some])[:-1]))
            if share >= DOUBLE:
                say(f"{info['feed']} is left out: {share:.0%} of its departures are in other files")
                continue
        if len(test):
            lat = lat if there else test[:, 0].mean()
            at = measured(test, lat)
            there.append((cKDTree(at), cKDTree(np.column_stack([at, test[:, 6] * APART]))))
        out.append((info, len(test)))
    ways, has = versions.choose([{"feed": i["feed"], "day": i["day"], "week": i["week"], "networks": i["networks"], "versions": os.path.join(folder, i["feed"] + ".ways.npz")} for i, _ in out], say)
    # A night train can be in five files, and one of them may say that nobody can get on. So each departure counts once
    seen = set()
    for info, _ in out:
        once = lambda e: (round(e[0], 2), round(e[1], 2), e[2] % 86400)
        info["expected"] = [e for e in info["expected"] if once(e) not in seen and not seen.add(once(e))]
    total, before, taken = sum(n for _, n in out), 0, {}
    feeds = []
    for info, n in out:
        # The app looks a week back once a file has ended, and that for all of them. So only what makes up most trips counts
        minor = before > 0 and before >= (1 - FEW) * total
        before += n
        who = info["agencies"] or [info["feed"]]
        name = ", ".join(who[:3]) if len(who) < 4 else f"{who[0]}, {who[1]} and {len(who) - 2} more"
        taken[name] = taken.get(name, 0) + 1
        feeds.append({"name": name if taken[name] == 1 else f"{name} ({taken[name]})", "path": os.path.join(folder, info["feed"] + ".zip"),
                      "last": info["last"], "repeated": info["repeated"], "isMinor": minor, "expected": info["expected"], "departures": n,
                      "without": ways.get(info["feed"], {}), "has": has, "day": info["day"]})
    return feeds
