#!/usr/bin/env python3
"""Reads what is in an operator's file, and says whether a new file is good enough to replace the last one.

    pipeline/feeds.py new.zip               what is in it
    pipeline/feeds.py new.zip old.zip       and what is wrong with it, compared with the old one

It counts the trips of each day, apart for buses, trams and so on. A file can be fine as a whole and still lack the
metro from tomorrow on, so one number for all of it isn't enough.
"""
import collections
import csv
import datetime
import gzip
import io
import sys
import zipfile
from xml.etree.ElementTree import iterparse

DAY = datetime.timedelta(days=1)
WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
RAILS = {"tram", "metro", "train"}
AHEAD = 28  # Days to compare. Operators change their timetables, and the far future is often unfinished
FEWER = 0.7  # Of the trips on the same days in the last file. Less is a problem


def mode(route_type):
    """GTFS has ten numbers for the kinds of lines, and a longer list in hundreds."""
    n = int(route_type or 3)
    small = {0: "tram", 1: "metro", 2: "train", 3: "bus", 4: "ferry", 5: "tram", 6: "cable car", 7: "funicular", 11: "bus", 12: "metro"}
    large = {1: "train", 2: "bus", 4: "metro", 5: "metro", 6: "metro", 7: "bus", 8: "bus", 9: "tram", 10: "ferry", 12: "ferry", 13: "cable car", 14: "funicular"}
    return small.get(n) or large.get(n // 100, "other")


class Feed:
    """The trips in a file: `days` has their number for each mode and day, `lines` the last day of each line on rails."""

    def __init__(self, path):
        self.days = collections.defaultdict(collections.Counter)
        self.lines = {}
        self.gtfs(path) if zipfile.is_zipfile(path) else self.netex(path)
        with_trips = [d for days in self.days.values() for d, n in days.items() if n > 0]
        if not with_trips:
            raise ValueError("it has no trips")
        self.first, self.last = min(with_trips), max(with_trips)

    def gtfs(self, path):
        z = zipfile.ZipFile(path)
        there = set(z.namelist())
        for name in ("stops.txt", "stop_times.txt"):
            if name not in there or z.getinfo(name).file_size < 100:
                raise ValueError(f"it has no {name}")

        def rows(name):
            return csv.DictReader(io.TextIOWrapper(z.open(name), "utf-8-sig"), skipinitialspace=True) if name in there else []

        def day(text):
            return datetime.date(int(text[:4]), int(text[4:6]), int(text[6:8]))

        on = collections.defaultdict(set)  # The days of each service
        for r in rows("calendar.txt"):
            d, end, week = day(r["start_date"]), day(r["end_date"]), [r[w] == "1" for w in WEEKDAYS]
            end = min(end, d + 1500 * DAY)  # Some files end in 2099
            while d <= end:
                if week[d.weekday()]:
                    on[r["service_id"]].add(d)
                d += DAY
        for r in rows("calendar_dates.txt"):
            (on[r["service_id"]].add if r["exception_type"] == "1" else on[r["service_id"]].discard)(day(r["date"]))
        routes = {r["route_id"]: (mode(r["route_type"]), r.get("route_short_name") or r.get("route_long_name") or r["route_id"]) for r in rows("routes.txt")}
        trips = collections.Counter((t["route_id"], t["service_id"]) for t in rows("trips.txt"))
        for (route, service), n in trips.items():
            if route not in routes or not on.get(service):
                continue
            kind, line = routes[route]
            for d in on[service]:
                self.days[kind][d] += n
            if kind in RAILS:
                self.lines[line] = max(max(on[service]), self.lines.get(line, datetime.date.min))

    def netex(self, path):
        """Trenitalia's kind of NeTEx: each journey has day types, and each of those a period with one bit for a day."""
        periods, types, journeys, runs = {}, collections.defaultdict(list), [], 0
        with (gzip.open if path.endswith(".gz") else open)(path, "rb") as f:
            for _, e in iterparse(f):
                tag = e.tag.rpartition("}")[2]
                find = lambda name: next((x for x in e.iter() if x.tag.rpartition("}")[2] == name), None)
                if tag == "UicOperatingPeriod":
                    start = datetime.date.fromisoformat(find("FromDate").text[:10])
                    periods[e.get("id")] = [start + i * DAY for i, bit in enumerate(find("ValidDayBits").text) if bit == "1"]
                elif tag == "DayTypeAssignment":
                    period = find("OperatingPeriodRef")
                    period = find("UicOperatingPeriodRef") if period is None else period
                    types[find("DayTypeRef").get("ref")].append(period.get("ref"))
                elif tag == "ServiceJourney":
                    kind = find("TransportMode")
                    journeys.append((kind.text if kind is not None else "other", [x.get("ref") for x in e.iter() if x.tag.endswith("}DayTypeRef")]))
                else:
                    continue
                e.clear()
        for kind, refs in journeys:
            kind = {"rail": "train", "coach": "bus"}.get(kind, kind)
            for d in {d for t in refs for p in types[t] for d in periods.get(p, [])}:
                self.days[kind][d] += 1

    def trips(self, kind, first, count):
        return sum(self.days[kind][first + i * DAY] for i in range(count)) if kind in self.days else 0

    def usual(self, kind):
        """The trips of this mode on a usual weekday."""
        n = sorted(c for d, c in self.days[kind].items() if d.weekday() < 5 and c > 0)
        return n[len(n) // 2] if n else 0

    def early(self):
        """The lines on rails whose trips end more than a week before the file does."""
        return {line: end for line, end in sorted(self.lines.items()) if end < self.last - 7 * DAY}

    def __str__(self):
        return f"{self.first} to {self.last}, on a usual weekday " + ", ".join(f"{self.usual(k):,} {k}" for k in sorted(self.days))


def compare(new, old, today):
    """What speaks against replacing the old file with the new one, and what is only worth a look. `old` may be None."""
    problems, notes = [], []
    if new.last < today:
        return [f"it ended on {new.last}"], []
    if new.first > today + DAY:
        return [f"it only starts on {new.first}"], []
    if new.last < today + 14 * DAY:
        notes.append(f"it ends on {new.last}")
    for line, end in new.early().items():
        if end > today + 21 * DAY:
            continue  # A line that stops for the summer, or one that will get its next trips in time
        before = old.lines.get(line) if old else None
        text = f"{line} runs only until {end}"
        if before and before > max(end, today):
            problems.append(f"{text}, and until {before} in the last file")
        else:
            notes.append(text)
    if not old:
        return problems, notes
    gone = [line for line, end in old.lines.items() if end > today and line not in new.lines]
    if gone:
        problems.append(f"it lacks {', '.join(sorted(gone))}")
    for kind in sorted(old.days):
        # The same days in both files, so that a holiday counts for both
        days = min(AHEAD, (min(new.last, old.last) - today).days + 1)
        if days >= 7:
            a, b, what = old.trips(kind, today, days), new.trips(kind, today, days), f"trips in the next {days} days"
        else:
            a, b, what = old.usual(kind), new.usual(kind), "trips on a usual weekday"
        if a >= 10 and b < FEWER * a:
            problems.append(f"{kind}: {b:,} {what}, and {a:,} in the last file")
        elif a >= 10 and b > a / FEWER:
            notes.append(f"{kind}: {b:,} {what}, and {a:,} in the last file")
    return problems, notes


if __name__ == "__main__":
    feeds = [Feed(p) for p in sys.argv[1:3]]
    for f in feeds:
        print(f)
    problems, notes = compare(feeds[0], feeds[1] if len(feeds) > 1 else None, datetime.date.today())
    for p in problems:
        print("PROBLEM:", p)
    for n in notes:
        print("note:", n)
    sys.exit(bool(problems))
