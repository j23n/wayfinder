"""Takes apart the trips with a change that an operator's file has as one, such as Italo's 8953/8905: take 8953 to Bologna, and
8905 from there. The app would show 8953 three times at each station before Bologna, and call the trip direct.

Other operators write 553/554 for one train that gets another number on its way. That train isn't in the file a second time. So
only trips that have a departure in common with another one of these numbers, on the same day, are taken apart.
"""
import collections
import csv
import io
import os
import shutil
import zipfile

import transit

SAME = 600  # Seconds between two times of one train at a stop


def apart(path, folder, today):
    """The path, or that of a copy in `folder` without such trips, where each of their trains is there once."""
    t = transit.Tables(path)
    head, rows = t.rows("trips.txt")
    if "trip_short_name" not in head:
        return path
    a, s, name, block = (head.index(x) if x in head else None for x in ("trip_id", "service_id", "trip_short_name", "block_id"))
    sign = head.index("trip_headsign") if "trip_headsign" in head else None
    numbers = lambda r: [n.strip() for n in r[name].split("/")]
    trips = {r[a]: r for r in rows if r[name]}
    double = {x for x, r in trips.items() if len(numbers(r)) == 2 and all(numbers(r))}
    if not double:
        return path
    of = {n for x in double for n in numbers(trips[x])}
    trips = {x: r for x, r in trips.items() if x in double or r[name] in of}
    first = today - transit.PAST * transit.DAY
    on = t.services(first)

    # Their calls, as the stop, the seconds of the arrival and of the departure, and the row
    time_head, rows = t.rows("stop_times.txt")
    b, order, come, go, stop = (time_head.index(x) for x in ("trip_id", "stop_sequence", "arrival_time", "departure_time", "stop_id"))
    calls = collections.defaultdict(list)
    for r in rows:
        if r[b] in trips and (r[come] or r[go]):
            calls[r[b]].append((r[stop], transit.seconds(r[come] or r[go]), transit.seconds(r[go] or r[come]), r))
    for all_ in calls.values():
        all_.sort(key=lambda c: int(c[3][order]))
    days = {x: on.get(trips[x][s], 0) for x in calls}
    by = collections.defaultdict(list)
    for x in calls:
        for n in numbers(trips[x]):
            by[n].append(x)
    leaves = {x: {(c[0], c[2]) for c in all_[:-1]} for x, all_ in calls.items()}
    comes = {x: {(c[0], c[1]) for c in all_[1:]} for x, all_ in calls.items()}
    changes = {x for x in double if len(calls.get(x, ())) > 2 and any(y != x and days[x] & days[y] and leaves[x] & leaves[y] for n in numbers(trips[x]) for y in by[n])}
    if not changes:
        return path

    def change(x):
        """The two trains' calls. One ends and the other begins where other trips know their times, and where it waits the longest."""
        before, after = numbers(trips[x])
        known = lambda n, other, what: set().union(*(what[y] for y in by[n] if other not in numbers(trips[y]) and days[x] & days[y]))
        until, since, all_ = known(before, after, comes), known(after, before, leaves), calls[x]
        starts = {stop for stop, _ in since}
        fits = lambda i: sum((c[0], c[1]) in until for c in all_[1:i + 1]) + sum((c[0], c[2]) in since for c in all_[i + 1:-1]) + (all_[i][0] in starts)
        i = max(range(1, len(all_) - 1), key=lambda i: (fits(i), all_[i][2] - all_[i][1]))
        # Some have no wait there, but the time of the train that ends. Then the other one's own trips have the right one
        at, came, left, row = all_[i]
        own = [second for stop, second in since if stop == at and second >= came]
        return all_[:i + 1], [(at, came, min(own) if own and (at, left) not in since else left, row), *all_[i + 1:]]

    # Every train's runs, as its number, the trip and its calls. The longest first, because the others may be a part of it. The
    # file also has single trains twice, once for only a part of their way
    parts = [(n, x, some) for x in calls for n, some in (zip(numbers(trips[x]), change(x)) if x in changes else ((n, calls[x]) for n in numbers(trips[x])[:1]))]
    parts.sort(key=lambda p: (-len(p[2]), p[1] in changes, p[0], p[1]))
    whole, new, names = collections.defaultdict(list), [], {r["stop_id"]: r.get("stop_name", "") for r in t.dicts("stops.txt")}
    for number, x, some in parts:
        left = days[x]
        for at, its in whole[number]:
            # It may wait for some minutes only in one of them
            if left & its and some[-1][0] in at and all(abs(at.get(c[0], -SAME - 1) - c[2]) <= SAME for c in some[:-1]):
                left &= ~its
        if left:
            whole[number].append(({c[0]: c[2] for c in some}, left))
        if x in changes or left != days[x]:
            changes.add(x)
            if left:
                new.append((number, x, some, left))

    target = os.path.join(folder, os.path.basename(path))
    os.makedirs(folder, exist_ok=True)
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as out:
        def write(name, rows):
            with out.open(name, "w") as f:
                text = io.TextIOWrapper(f, "utf-8", newline="")
                csv.writer(text, lineterminator="\n").writerows(rows)
                text.flush()
        for n, inside in t.names.items():
            if n not in ("trips.txt", "stop_times.txt", "calendar_dates.txt"):
                with t.zip.open(inside) as x, out.open(n, "w") as y:
                    shutil.copyfileobj(x, y, 1 << 20)

        def all_trips():
            yield head
            yield from (r for r in t.rows("trips.txt")[1] if r[a] not in changes)
            for i, (number, x, some, _) in enumerate(new):
                r = list(trips[x])
                r[a], r[s], r[name] = f"{x}~{i}", f"~{i}", number
                if block is not None:
                    r[block] = ""
                if sign is not None:
                    r[sign] = names.get(some[-1][0], r[sign]) if some[-1] != calls[x][-1] else r[sign]
                yield r

        def all_times():
            yield time_head
            yield from (r for r in t.rows("stop_times.txt")[1] if r[b] not in changes)
            for i, (_, _, some, _) in enumerate(new):
                for c in some:
                    r = list(c[3])
                    r[b], r[go] = f"{r[b]}~{i}", f"{c[2] // 3600:02}:{c[2] // 60 % 60:02}:{c[2] % 60:02}"
                    yield r

        def all_dates():
            yield ["service_id", "date", "exception_type"]
            yield from ([r["service_id"], r["date"], r["exception_type"]] for r in t.dicts("calendar_dates.txt"))
            for i, (*_, left) in enumerate(new):
                yield from ([f"~{i}", f"{first + d * transit.DAY:%Y%m%d}", "1"] for d in range(left.bit_length()) if left >> d & 1)

        write("trips.txt", all_trips())
        write("stop_times.txt", all_times())
        write("calendar_dates.txt", all_dates())
    return target
