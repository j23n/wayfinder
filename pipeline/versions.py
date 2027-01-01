"""Finds networks that two files have in different versions, so that a map shows each line once.

Rome's buses are in the city's own file and in Italy's catalog, with other names and slightly other times. nigiri joins
trips only when all their stops and times are the same, and would show both. So for each network, which is one operator's buses, trams
and so on, the best file gives the trips: the one whose timetable is still good, then the one from Transitous. In the
others, `choose` finds the ways that the best one also goes, as often, on each day of a week. Two operators can share a
line, and each file names another one. So a line of the same name that goes the same way as often is there twice too.
`without` takes those trips out on such days, but not when the best file has next to none. So a line that only one file
has stays, and so do a metro on the weekends or Milan's buses on Wednesdays, when the best file lacks them.
"""
import csv
import datetime
import io
import itertools
import math
import re
import zipfile

import numpy as np

USUAL = 0.25  # Of the trips on the same weekday in the test week. With fewer, a file has a gap on that date
NEAR = 120  # Meters between the same stop in two files
STATION = 600  # The same for a station
OFTEN = 0.5  # Of a network's own departures that the other file needs between two stops
LESS = 0.25  # The same when this network ends first. Bologna's Christmas file has each trip several times
TRAIN = 0.9  # OFTEN for an operator's trains, buses that have no line names to compare, and a line that two operators share. OFTEN itself is enough when they end first
SAME = 0.7  # Of a network's departures that the other file has too, if it's the same network
WAY = 0.8  # And of a trip's
HALF = 0.4  # Of a train's, at the same minutes, if the rest is served too. South Tyrol's file has other times there
HOPS = 3  # From one station to the next that two operators' trains need at the same minutes, to be one train
NAMES = 0.5  # Of its lines that the other file has too. A small operator's bus may only use the same stops as the city's


def tidy(line):
    """230 for 230_OP1, 0230 and "230 A"."""
    return re.split(r"[_ /-]", line.strip().upper())[0].lstrip("0")


def save(path, ways, hops, lines):
    """`ways` has each way's network and trips on each day of the week, and `lines` its line. `hops` has a way, a stop, the next one and the minute
    that a train leaves at."""
    np.savez(path, ways=np.array(ways, np.int32).reshape(-1, 8), hops=np.array(hops, np.float32).reshape(-1, 6), lines=np.array([tidy(x) for x in lines], str))


class Hops:
    """How often a file goes from one stop to the next on each day of the week."""

    def __init__(self, at, counts, k):
        from scipy.spatial import cKDTree
        at, which = np.unique(at, axis=0, return_inverse=True)
        self.k, self.counts = k, np.zeros((len(at) + 1, 7))
        np.add.at(self.counts, which.reshape(-1), counts)
        self.tree = cKDTree(at * k) if len(at) else None

    def near(self, at):
        if not self.tree or not len(at):
            return np.zeros((len(at), 7))
        _, found = self.tree.query(at * self.k, k=8, p=np.inf, distance_upper_bound=NEAR)
        return self.counts[found].sum(axis=1)


def choose(files, say=print):
    """`files` are dictionaries with feed, networks, week and versions, the path of what `save` wrote. `week` is how many days
    ahead its Monday is. Returns for each feed the ways to leave out, with the weekdays and the network that has them, and
    for each such network the dates that it has as many trips as usual on. Both are bits."""
    todo, lat, known_lines = [], None, {"": -1, "BUS": -1}
    for f in files:
        data = np.load(f["versions"])
        ways, hops = data["ways"], data["hops"]
        if not len(hops):
            continue
        lat = float(hops[:, 1].mean()) if lat is None else lat
        way = hops[:, 0].astype(int)
        line = np.array([known_lines.setdefault(x, len(known_lines)) for x in data["lines"].tolist()], float)
        for i, n in enumerate(f["networks"]):
            mine = ways[way, 0] == i
            if mine.any():
                todo.append({**n, "feed": f["feed"], "week": f["week"], "way": way[mine], "at": hops[mine, 1:5].astype(float), "timed": hops[mine, 1:].astype(float), "lined": np.column_stack([hops[mine, 1:5], line[way[mine]]]).astype(float), "counts": ways[way[mine], 1:].astype(float)})
    meters = np.array([111200, 111200 * math.cos(math.radians(lat or 0))] * 2)
    # Italy's catalog calls Rome's metro a bus. So a metro that is called one comes before anything called a bus
    todo.sort(key=lambda n: (n["mode"] == "bus", -(n["good"] // 7), "_nap-" in n["feed"], -n["counts"].sum()))
    there, out, dates = {}, {}, {}
    for n in todo:
        k = meters * NEAR / STATION if n["mode"] == "train" else meters
        whole = Hops(n["at"], n["counts"], k).near(n["at"])
        apart = np.append(k, 1e6)  # Another line is never near
        alone = Hops(n["lined"], n["counts"], apart).near(n["lined"])
        for feed, modes in there.items():
            # Italy's catalog calls Venice's trams buses too, so buses are compared with all that the other file has.
            # But not with its trains, which go the same way as the buses that replace them
            mode = n["mode"] if n["mode"] != "bus" else "any"
            if feed == n["feed"] or mode not in modes or not n["counts"].any():
                continue
            other = modes[mode]
            theirs = Hops(other["at"], other["counts"], k)
            older = other["good"] // 7 > n["good"] // 7
            lines = {tidy(x) for x in n["lines"]} - {"", "BUS"}
            known = n["mode"] != "train" and len(lines & other["lines"]) >= NAMES * max(1, len(lines))
            alike = any(x.startswith(n["name"].upper()) or n["name"].upper().startswith(x) for x in other["names"] if x)  # Trenitalia's buses have no line names
            often = (LESS if older else OFTEN) if known or not alike else OFTEN if older else TRAIN
            near = theirs.near(n["at"])
            has = (near >= often * whole) & (whole > 0)
            timed = half = np.zeros_like(has)
            if n["mode"] == "train":  # The very same train. Italo's go the same way as Trenitalia's, about as often
                timed = (Hops(other["timed"], other["counts"], np.append(k, 100)).near(n["timed"]) > 0) & (n["counts"] > 0)  # Or a minute later
                has = has | timed if alike else timed
                half = has | (near >= OFTEN * whole) & (whole > 0)
            total = n["counts"].sum(axis=0)
            same = np.divide((n["counts"] * has).sum(axis=0), total, out=np.zeros(7), where=total > 0)
            # The file with more lines can be either one
            mine, full = Hops(n["at"], n["counts"], k).near(other["at"]), theirs.near(other["at"])
            back = np.divide((other["counts"] * (mine >= OFTEN * full)).sum(axis=0), other["counts"].sum(axis=0), out=np.zeros(7), where=other["counts"].any(axis=0))
            is_other = False
            if n["mode"] != "train" and not known and not alike:
                # Without the names, most of the other's network has to be in this one too
                all_ = other["counts"].sum(axis=1)
                is_other = (all_ * mine.any(axis=1)).sum() < SAME * all_.sum()
            # The Osnabrück to Ibbenbüren bus is SWO's in one file and RVM's in the other
            lined = np.zeros_like(has)
            if n["mode"] != "train":
                lined = (Hops(other["lined"], other["counts"], apart).near(n["lined"]) >= (OFTEN if alike or known else TRAIN) * alone) & (alone > 0) & (n["lined"][:, 4:] >= 0)
            gone = np.zeros(7)
            for d in range(7):
                # Italo goes where Trenitalia does, but not the other way around. The trains around Naples have two names
                network = not is_other and (max if alike or n["mode"] != "train" else min)(same[d], back[d]) >= SAME
                runs = n["counts"][:, d] > 0
                size = np.bincount(n["way"], runs)
                share = lambda x: np.bincount(n["way"], x[:, d] & runs) / np.maximum(size, 1)
                # From Rome's main station to the next, an Italo leaves a minute after a regional train
                enough = np.bincount(n["way"], timed[:, d] & runs) >= (1 if alike else HOPS)
                ways = np.flatnonzero((network & (share(has) >= WAY) | (share(lined) >= WAY) | enough & (share(timed) >= HALF) & (share(half) >= WAY)) & (size > 0))
                left_out = np.isin(n["way"], ways)
                gone[d] = n["counts"][left_out, d].sum()
                n["counts"][left_out, d] = 0
                for w in ways:
                    days = out.setdefault(n["feed"], {}).setdefault(int(w), [0, f"{feed} {mode}"])
                    days[0] |= 1 << d
            if gone.any():
                say(f"{n['feed']}: {gone.sum() / total.sum():.0%} of the departures by {n['mode']} of {n['name']} are left out, because {feed} has these lines too")
        for mode in (n["mode"], "any") if n["mode"] != "train" else ("train",):
            old = there.setdefault(n["feed"], {}).get(mode)
            new = {"good": n["good"], "at": n["at"], "timed": n["timed"], "lined": n["lined"], "counts": n["counts"], "names": {n["name"].upper()}, "lines": {tidy(x) for x in n["lines"]},
                   "days": [sum(x) for x in itertools.zip_longest(old["days"] if old else [], n["days"], fillvalue=0)]}
            if old:
                new.update(good=min(old["good"], n["good"]), at=np.concatenate([old["at"], n["at"]]), timed=np.concatenate([old["timed"], n["timed"]]), lined=np.concatenate([old["lined"], n["lined"]]), counts=np.concatenate([old["counts"], n["counts"]]), names=old["names"] | new["names"], lines=old["lines"] | new["lines"])
            there[n["feed"]][mode] = new
            usual = [new["days"][n["week"] + i] if n["week"] + i < len(new["days"]) else 0 for i in range(7)]
            dates[f"{n['feed']} {mode}"] = sum(1 << i for i, x in enumerate(new["days"]) if x and x >= USUAL * usual[(i - n["week"]) % 7])
    return out, dates


def without(path, target, ways, first, on, has):
    """Writes the file again without these ways on these days. `on` has the days of each service from `first` on, and
    `has` those of each network that has them instead. Returns the days of each trip that is left."""
    masks, left = {}, {}
    for days, network in {tuple(x) for x in ways.values()}:
        masks[days, network] = sum(1 << i for i in range(has[network].bit_length()) if has[network] >> i & 1 and days >> (first.weekday() + i) % 7 & 1)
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
