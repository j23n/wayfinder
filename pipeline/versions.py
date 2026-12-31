"""Finds networks that two files have in different versions, so that a map shows each line once.

Rome's buses are in the city's own file and in Italy's catalog, with other names and slightly other times. nigiri joins
trips only when all their stops and times are the same, and would show both. So for each network, which is one operator's buses, trams
and so on, the best file gives the trips: the one whose timetable is still good, then the one from Transitous. In the
others, `choose` finds the ways that the best one also goes, as often, on a Tuesday, Friday, Saturday and Sunday.
`without` takes those trips out on such days. A line that only one file has stays, and so does a metro on the weekends
when the best file has none.
"""
import csv
import datetime
import io
import math
import re
import zipfile

import numpy as np

DAYS = [[0, 1, 2, 3], [4], [5], [6]]  # The weekdays that the four days stand for
NEAR = 120  # Meters between the same stop in two files
OFTEN = 0.5  # Of a network's own departures that the other file needs between two stops
LESS = 0.25  # The same when this network ends first. Bologna's Christmas file has each trip several times
TRAIN = 0.9  # OFTEN for trains, which have no line names to compare. OFTEN itself is enough when they end first
SAME = 0.7  # Of a network's departures that the other file has too, if it's the same network
WAY = 0.8  # And of a trip's
NAMES = 0.5  # Of its lines that the other file has too. A small operator's bus may only use the same stops as the city's


def tidy(line):
    """230 for 230_OP1, 0230 and "230 A"."""
    return re.split(r"[_ /-]", line.strip().upper())[0].lstrip("0")


def save(path, ways, hops):
    """`ways` has each way's network and trips on the four days. `hops` has a way, a stop and the next one."""
    np.savez(path, ways=np.array(ways, np.int32).reshape(-1, 5), hops=np.array(hops, np.float32).reshape(-1, 5))


class Hops:
    """How often a file goes from one stop to the next on each of the four days."""

    def __init__(self, at, counts, k):
        from scipy.spatial import cKDTree
        at, which = np.unique(at, axis=0, return_inverse=True)
        self.k, self.counts = k, np.zeros((len(at) + 1, 4))
        np.add.at(self.counts, which.reshape(-1), counts)
        self.tree = cKDTree(at * k) if len(at) else None

    def near(self, at):
        if not self.tree or not len(at):
            return np.zeros((len(at), 4))
        _, found = self.tree.query(at * self.k, k=8, p=np.inf, distance_upper_bound=NEAR)
        return self.counts[found].sum(axis=1)


def choose(files, say=print):
    """`files` are dictionaries with feed, networks and versions, the path of what `save` wrote. Returns for each feed the
    ways to leave out, with the days and the feed that has them."""
    todo, lat = [], None
    for f in files:
        data = np.load(f["versions"])
        ways, hops = data["ways"], data["hops"]
        if not len(hops):
            continue
        lat = float(hops[:, 1].mean()) if lat is None else lat
        way = hops[:, 0].astype(int)
        for i, n in enumerate(f["networks"]):
            mine = ways[way, 0] == i
            if mine.any():
                todo.append({**n, "feed": f["feed"], "way": way[mine], "at": hops[mine, 1:].astype(float), "counts": ways[way[mine], 1:].astype(float)})
    k = np.array([111200, 111200 * math.cos(math.radians(lat or 0))] * 2)
    # Italy's catalog calls Rome's metro a bus. So a metro that is called one comes before anything called a bus
    todo.sort(key=lambda n: (n["mode"] == "bus", -(n["good"] // 7), "_nap-" in n["feed"], -n["counts"].sum()))
    there, out = {}, {}
    for n in todo:
        whole = Hops(n["at"], n["counts"], k).near(n["at"])
        for (feed, mode), other in there.items():
            if feed == n["feed"] or mode != n["mode"] != "bus" or not n["counts"].any():
                continue
            theirs = Hops(other["at"], other["counts"], k)
            older = other["good"] // 7 > n["good"] // 7
            often = (OFTEN if older else TRAIN) if n["mode"] == "train" else LESS if older else OFTEN
            has = (theirs.near(n["at"]) >= often * whole) & (whole > 0)
            total = n["counts"].sum(axis=0)
            same = np.divide((n["counts"] * has).sum(axis=0), total, out=np.zeros(4), where=total > 0)
            # The file with more lines can be either one
            mine, full = Hops(n["at"], n["counts"], k).near(other["at"]), theirs.near(other["at"])
            back = np.divide((other["counts"] * (mine >= OFTEN * full)).sum(axis=0), other["counts"].sum(axis=0), out=np.zeros(4), where=other["counts"].any(axis=0))
            lines = {tidy(x) for x in n["lines"]} - {"", "BUS"}
            if n["mode"] != "train" and (not lines or len(lines & other["lines"]) < NAMES * len(lines)):
                # Without the names, most of the other's network has to be in this one too
                all_ = other["counts"].sum(axis=1)
                if (all_ * mine.any(axis=1)).sum() < SAME * all_.sum():
                    continue
            gone = np.zeros(4)
            for d in range(4):
                if max(same[d], back[d]) < SAME:
                    continue
                runs = n["counts"][:, d] > 0
                size = np.bincount(n["way"], runs)
                share = np.bincount(n["way"], has[:, d] & runs) / np.maximum(size, 1)
                ways = np.flatnonzero((share >= WAY) & (size > 0))
                left_out = np.isin(n["way"], ways)
                gone[d] = n["counts"][left_out, d].sum()
                n["counts"][left_out, d] = 0
                for w in ways:
                    days = out.setdefault(n["feed"], {}).setdefault(int(w), [0, feed])
                    days[0] |= 1 << d
            if gone.any():
                say(f"{n['feed']}: {gone.sum() / total.sum():.0%} of the departures by {n['mode']} of {n['name']} are left out, because {feed} has these lines too")
        key = n["feed"], n["mode"]
        old = there.get(key)
        there[key] = {"good": n["good"], "at": np.concatenate([old["at"], n["at"]]) if old else n["at"], "counts": np.concatenate([old["counts"], n["counts"]]) if old else n["counts"],
                      "lines": (old["lines"] if old else set()) | {tidy(x) for x in n["lines"]}}
    return out


def without(path, target, ways, first, on, until):
    """Writes the file again without these ways on these days. `on` has the days of each service from `first` on, and
    `until` the last day of each file that has them instead. Returns the days of each trip that is left."""
    masks, left = {}, {}
    for way, (days, feed) in ways.items():
        week = {d for i, some in enumerate(DAYS) if days >> i & 1 for d in some}
        if (days, feed) not in masks:
            masks[days, feed] = sum(1 << i for i in range((until[feed] - first).days + 1) if (first + datetime.timedelta(days=i)).weekday() in week)
    new, used = {}, {}
    with zipfile.ZipFile(path) as z, zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as out:
        for name in z.namelist():
            if name in ("calendar.txt", "calendar_dates.txt"):
                continue
            if name != "trips.txt":
                with z.open(name) as a, out.open(name, "w", force_zip64=True) as b:
                    while part := a.read(1 << 20):
                        b.write(part)
                continue
            with io.TextIOWrapper(z.open(name), "utf-8", newline="") as a, io.TextIOWrapper(out.open(name, "w", force_zip64=True), "utf-8", newline="") as b:
                rows, write = csv.reader(a), csv.writer(b, lineterminator="\n")
                head = next(rows)
                write.writerow(head)
                t, s, w = (head.index(x) for x in ("trip_id", "service_id", "way"))
                for r in rows:
                    gone = ways.get(int(r[w])) if r[w] else None
                    if gone:
                        key = r[s], tuple(gone)
                        if key not in new:
                            new[key] = f"{r[s]}~{len(new)}"
                            used[new[key]] = on.get(r[s], 0) & ~masks[tuple(gone)]
                        r[s] = new[key]
                    elif r[s] not in used:
                        used[r[s]] = on.get(r[s], 0)
                    if used[r[s]]:
                        left[r[t]] = used[r[s]]
                        write.writerow(r)
        with io.TextIOWrapper(out.open("calendar_dates.txt", "w", force_zip64=True), "utf-8", newline="") as b:
            write = csv.writer(b, lineterminator="\n")
            write.writerow(["service_id", "date", "exception_type"])
            for service, bits in used.items():
                write.writerows([service, f"{first + datetime.timedelta(days=i):%Y%m%d}", 1] for i in range(bits.bit_length()) if bits >> i & 1)
    return left
