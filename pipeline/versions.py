"""Finds networks that two files have in different versions, so that a map shows each line once.

Rome's buses are in the city's own file and in Italy's catalog, with other names and slightly other times. nigiri joins
trips only when all their stops and times are the same, and would show both. So for each network, which is one operator's buses, trams
and so on, the best file gives the trips: the one whose timetable is still good, then the one from Transitous. In the
others, `choose` finds the ways that the best one also goes, as often, on each day of a week.
`without` takes those trips out on such days, but not when the best file has next to none. So a line that only one file
has stays, and so do a metro on the weekends or Milan's buses on Wednesdays, when the best file lacks them.

Two operators can share a line, and each file names another one. So of what is left, two trips of one line are the same
when they leave at most of their stops in the same minutes, whatever their operators are called. Trains with the
same number are one at whatever line: the Austrian file says ICE 29, and the German one ICE 91 and 000029.
"""
import csv
import datetime
import io
import itertools
import math
import re
import zipfile

import numpy as np

LONG = 512  # Days that a file may have. That's as many as nigiri has room for
USUAL = 0.25  # Of the trips on the same weekday in the test week. With fewer, a file has a gap on that date
NEAR = 120  # Meters between the same stop in two files
STATION = 600  # The same for a station
OFTEN = 0.5  # Of a network's own departures that the other file needs between two stops
LESS = 0.25  # The same when this network ends first. Bologna's Christmas file has each trip several times
TRAIN = 0.9  # OFTEN for an operator's trains and buses that have no line names to compare. OFTEN itself is enough when they end first
SAME = 0.7  # Of a network's departures that the other file has too, if it's the same network
WAY = 0.8  # And of a trip's
HALF = 0.4  # Of a train's, at the same minutes, if the rest is served too. South Tyrol's file has other times there
HOPS = 3  # From one station to the next that trains in two files need at the same minutes, to be one train
SPOT = 150  # Meters between the same stop of one trip
TRIP = 0.5  # Of the shorter trip's stops, for one of the same line in another file. Real ones have nearly all or none
LONGER = 1.2  # Times as many stops, for the trip from the file that is less good
NAMES = 0.5  # Of its lines that the other file has too. A small operator's bus may only use the same stops as the city's


def tidy(line):
    """230 for 230_OP1, 0230 and "230 A"."""
    return re.split(r"[_ /-]", line.strip().upper())[0].lstrip("0")


def save(path, ways, lines, dates, hops, numbers=None):
    """`ways` has each way's number, its network, its group and its trips on each day of the week, `lines` its line, and
    `dates` a bit for each day from today on. The ways of one group differ only in their times. `hops` has a way's place in that list, a stop, the next one and the minute
    of leaving. `numbers` has those of each way's trains."""
    np.savez(path, ways=np.array(ways, np.int32).reshape(-1, 10), lines=np.array([tidy(x) for x in lines], str),
             dates=np.frombuffer(b"".join(x.to_bytes(LONG // 8, "little") for x in dates), np.uint8).reshape(-1, LONG // 8), hops=np.array(hops, np.float32).reshape(-1, 6),
             numbers=np.array([" ".join(map(str, sorted(x))) for x in numbers or [()] * len(ways)], str))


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
    ahead its Monday is. Returns for each feed the ways to leave out, with the weekdays, the network that has them and single
    dates, and for each such network the dates that it has as many trips as usual on. All are bits."""
    todo, lat, every, names = [], None, [], {"": -1, "BUS": -1}
    for f in files:
        data = np.load(f["versions"])
        ways, hops = data["ways"], data["hops"]
        if not len(hops):
            continue
        lat = float(hops[:, 1].mean()) if lat is None else lat
        groups, one, group = np.unique(ways[:, 2], return_index=True, return_inverse=True)
        line = np.array([names.setdefault(x, len(names)) for x in data["lines"].tolist()])
        every.append({"feed": f["feed"], "ids": ways[:, 0], "group": group, "line": line, "numbers": [set(x.split()) for x in data["numbers"].tolist()], "network": ways[:, 1], "modes": [n["mode"] for n in f["networks"]],
                      "day": datetime.date.fromisoformat(f["day"]), "dates": [int.from_bytes(x.tobytes(), "little") for x in data["dates"]], "hops": hops,
                      "rank": [(-(f["networks"][i]["good"] // 7), "_nap-" in f["feed"], -len(ways)) for i in ways[:, 1]]})
        # One way stands for its whole group
        ways = np.column_stack([ways[one, 1], np.stack([np.bincount(group, ways[:, 3 + d], len(groups)) for d in range(7)], axis=1)])
        hops = hops[np.isin(hops[:, 0], one)]
        way = np.searchsorted(one[order := np.argsort(one)], hops[:, 0].astype(int))
        way = order[way]
        for i, n in enumerate(f["networks"]):
            mine = ways[way, 0] == i
            if mine.any():
                todo.append({**n, "feed": f["feed"], "week": f["week"], "way": way[mine], "at": hops[mine, 1:5].astype(float), "timed": hops[mine, 1:].astype(float), "counts": ways[way[mine], 1:].astype(float)})
    meters = np.array([111200, 111200 * math.cos(math.radians(lat or 0))] * 2)
    # Italy's catalog calls Rome's metro a bus. So a metro that is called one comes before anything called a bus
    todo.sort(key=lambda n: (n["mode"] == "bus", -(n["good"] // 7), "_nap-" in n["feed"], -n["counts"].sum()))
    there, out, dates = {}, {}, {}
    for n in todo:
        k = meters * NEAR / STATION if n["mode"] == "train" else meters
        whole = Hops(n["at"], n["counts"], k).near(n["at"])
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
            if n["mode"] != "train" and not known and not alike:
                # Without the names, most of the other's network has to be in this one too
                all_ = other["counts"].sum(axis=1)
                if (all_ * mine.any(axis=1)).sum() < SAME * all_.sum():
                    continue
            gone = np.zeros(7)
            for d in range(7):
                # Italo goes where Trenitalia does, but not the other way around. The trains around Naples have two names
                network = (max if alike or n["mode"] != "train" else min)(same[d], back[d]) >= SAME
                runs = n["counts"][:, d] > 0
                size = np.bincount(n["way"], runs)
                share = lambda x: np.bincount(n["way"], x[:, d] & runs) / np.maximum(size, 1)
                # From Rome's main station to the next, an Italo leaves a minute after a regional train
                enough = np.bincount(n["way"], timed[:, d] & runs) >= (1 if alike else HOPS)
                ways = np.flatnonzero((network & (share(has) >= WAY) | enough & (share(timed) >= HALF) & (share(half) >= WAY)) & (size > 0))
                left_out = np.isin(n["way"], ways)
                gone[d] = n["counts"][left_out, d].sum()
                n["counts"][left_out, d] = 0
                for w in ways:
                    days = out.setdefault(n["feed"], {}).setdefault(int(w), [0, f"{feed} {mode}", 0])
                    days[0] |= 1 << d
            if gone.any():
                say(f"{n['feed']}: {gone.sum() / total.sum():.0%} of the departures by {n['mode']} of {n['name']} are left out, because {feed} has these lines too")
        for mode in (n["mode"], "any") if n["mode"] != "train" else ("train",):
            old = there.setdefault(n["feed"], {}).get(mode)
            new = {"good": n["good"], "at": n["at"], "timed": n["timed"], "counts": n["counts"], "names": {n["name"].upper()}, "lines": {tidy(x) for x in n["lines"]},
                   "days": [sum(x) for x in itertools.zip_longest(old["days"] if old else [], n["days"], fillvalue=0)]}
            if old:
                new.update(good=min(old["good"], n["good"]), at=np.concatenate([old["at"], n["at"]]), timed=np.concatenate([old["timed"], n["timed"]]), counts=np.concatenate([old["counts"], n["counts"]]), names=old["names"] | new["names"], lines=old["lines"] | new["lines"])
            there[n["feed"]][mode] = new
            usual = [new["days"][n["week"] + i] if n["week"] + i < len(new["days"]) else 0 for i in range(7)]
            dates[f"{n['feed']} {mode}"] = sum(1 << i for i, x in enumerate(new["days"]) if x and x >= USUAL * usual[(i - n["week"]) % 7])
    # From groups to their ways
    for f in every:
        of = out.get(f["feed"], {})
        out[f["feed"]] = {int(w): list(of[g]) for w, g in zip(f["ids"], f["group"].tolist()) if g in of}
    for a, b in itertools.combinations(every, 2):
        found = same_trips(a, b, out, dates, meters[:2] / SPOT), same_trips(a, b, out, dates, meters[:2] / STATION, numbers=True)
        for f, other, n in zip((a, b), (b, a), map(sum, zip(*found))):
            if n:
                say(f"{f['feed']}: {n} trips in the next week are left out, because {other['feed']} has the same ones")
    return {feed: ways for feed, ways in out.items() if ways}, dates


def same_trips(a, b, out, has, meters, numbers=False):
    """Adds the trips of one line that both files still have to what `choose` leaves out, on the dates that both have them.
    `meters` has those of a degree, as a part of SPOT or STATION. With `numbers`, it's those of trains that count, and not the line.
    Returns how many trips each file loses in the next week."""
    from scipy.spatial import cKDTree
    both, begin, sides = np.intersect1d(a["line"], b["line"]), min(a["day"], b["day"]), []
    for f in (a, b):
        rail = np.array([mode == "train" for mode in f["modes"]] + [False])[f["network"]]
        fits = rail & np.array([bool(x) for x in f["numbers"]], bool) if numbers else np.isin(f["line"], both) & (f["line"] >= 0)
        gone = [out[f["feed"]].get(w) for w in f["ids"].tolist()]
        masks = {tuple(x): dates_of(x, f["day"], has) for x in gone if x}
        left = [(days & ~masks[tuple(x)] if x else days) << (f["day"] - begin).days for days, x in zip(f["dates"], gone)]
        way = f["hops"][:, 0].astype(int)
        use = fits & np.array([x > 0 for x in left], bool)
        hops = f["hops"][use[way] & (f["hops"][:, 5] >= 0)].astype(float)
        way = hops[:, 0].astype(int)
        sides.append((left, way, hops, np.bincount(way, minlength=len(use)), rail))
    (left, way, hops, long, rail), (left_b, way_b, hops_b, long_b, rail_b) = sides
    if not len(way) or not len(way_b):
        return 0, 0
    # Near is less than 1 in each direction. Another line is never near, and a minute more or less is
    spot = lambda f, way, hops: cKDTree(np.column_stack([hops[:, 1:3] * meters, hops[:, 5] / 1.01, f["line"][way] * (0 if numbers else 1e6)]))
    pairs = spot(a, way, hops).sparse_distance_matrix(spot(b, way_b, hops_b), 1, p=np.inf, output_type="ndarray")
    i, j = pairs["i"], pairs["j"]
    # One stop alone is no proof: the bus in the other direction may leave there too. But a train's number is
    onward = (np.abs(hops[i, 3:5] - hops_b[j, 3:5]) * meters <= 1).all(axis=1)
    ok = onward | (np.minimum(long[way[i]], long_b[way_b[j]]) > 2)
    if numbers:
        ok = np.array([bool(a["numbers"][v] & b["numbers"][w]) for v, w in zip(way[i], way_b[j])], bool)
    else:
        # Two railways can number one train differently. But a minute later, another number is another train
        later = (hops[i, 5] != hops_b[j, 5]) & rail[way[i]] & rail_b[way_b[j]]
        ok &= ~(later & np.array([bool(a["numbers"][v] and b["numbers"][w]) and not a["numbers"][v] & b["numbers"][w] for v, w in zip(way[i], way_b[j])], bool))
    i, j = i[ok], j[ok]
    key = way[i].astype(np.int64) * len(left_b) + way_b[j]
    met = lambda x: np.unique(np.unique(np.column_stack([key, x]), axis=0)[:, 0], return_counts=True)
    (twins, n), (_, m) = met(i), met(j)
    x, y = twins // len(left_b), twins % len(left_b)
    share = np.minimum(n, m) / np.minimum(long[x], long_b[y])
    # Trains follow each other closely
    if not numbers:
        share[(np.minimum(n, m) < HOPS) & (share < 1) & (rail[x] | rail_b[y])] = 0
    count = [0, 0]
    for t in np.argsort(-share, kind="stable"):
        if share[t] < TRIP:
            break
        v, w = int(x[t]), int(y[t])
        days = left[v] & left_b[w]
        if not days:
            continue
        better = a["rank"][v] <= b["rank"][w]
        keeps_a = int(long[v] * LONGER >= long_b[w] if better else long[v] > LONGER * long_b[w])
        loser, rest, one = (b, left_b, w) if keeps_a else (a, left, v)
        rest[one] &= ~days
        days >>= (loser["day"] - begin).days
        count[keeps_a] += bin(days & 127).count("1")
        out[loser["feed"]].setdefault(int(loser["ids"][one]), [0, "", 0])[2] |= days
    return tuple(count)


def dates_of(gone, first, has):
    """The dates from `first` on that `choose` leaves a way out on."""
    days, network, dates = gone
    has = has.get(network, 0)
    return dates | sum(1 << i for i in range(has.bit_length()) if has >> i & 1 and days >> (first.weekday() + i) % 7 & 1)


def without(path, target, ways, first, on, has):
    """Writes the file again without these ways on these days. `on` has the days of each service from `first` on, and
    `has` those of each network that has them instead. Returns the days of each trip that is left."""
    masks, left = {x: dates_of(x, first, has) for x in {tuple(x) for x in ways.values()}}, {}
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
