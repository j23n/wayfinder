#!/usr/bin/env python3
"""Italy's official timetables, which many operators publish nowhere else, as GTFS.

    pipeline/netex.py in.xml.gz out.zip

Italy's National Access Point (https://www.cciss.it/nap) has the files that each region collects from its operators,
in Italy's kind of NeTEx. From GTFS on, transit.py treats them like all others.
"""
import csv
import datetime
import gzip
import io
import json
import math
import re
import sys
import tempfile
import zipfile
from xml.etree.ElementTree import iterparse

CATALOG = "https://www.cciss.it/nap/mmtis/public/catalog/Dataset"
ASSET = "https://www.cciss.it/nap/mmtis/public/api/v1/download/blob/Asset/{}/checkedResource"
TYPES = {"tram": 0, "metro": 1, "rail": 2, "bus": 3, "coach": 3, "trolleyBus": 3, "water": 4, "ferry": 4, "cableway": 6, "funicular": 7}
# The flights of Turin and Alghero, which the files call buses. And Naples' buses, because the file has two timetables on
# the same day, and more buses on a Sunday than on a Tuesday. Transitous has a good one
UNUSED = ["VOLI", "SOGEAAL", "ANM-GOM"]
NEAR = 100  # Meters from a stop to the line that goes there
MOST = 366  # Days since an operator last sent its file. An older one may still claim to be valid


def listed(get, today):
    """The address and the version of each operator's file, by its name."""
    def page(url):
        text = get(url).read().decode()
        found = re.search(r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>', text, re.S)
        return json.loads(found[1])["props"]["pageProps"]

    sets, start = {}, 0
    while True:
        found = page(f"{CATALOG}?offset={start}").get("searchResults", [])
        if not {x["objectId"] for x in found} - set(sets):
            break
        sets.update({x["objectId"]: x["name"] for x in found})
        start += len(found)
    out = {}
    for number, name in sets.items():
        if "NeTEx Livello 1" not in name:
            continue
        for asset in page(f"{CATALOG}/{number}")["entityData"].get("children", []):
            blob = next((a["value"] for a in asset["attributes"] if a["name"] == "checkedResource" and a.get("value")), None)
            if blob and (today - datetime.date.fromisoformat(blob["uploadDate"][:10])).days <= MOST:
                who = re.sub(r" - Profilo NeTEx| livello 1", "", asset["name"])
                who = re.sub(r"[^A-Za-z0-9]+", "-", who).strip("-")
                if not any(x in who for x in UNUSED):
                    out["it_nap-" + who] = (ASSET.format(asset["objectId"]), blob["blobId"])
    return out


def dates_of(first, last, bits, title):
    """Each bit is a day from the first on. But Bologna's files have a week from Monday to Sunday, and the dates only in the
    title: "Calendario dal 2027-01-07 al 2027-06-05"."""
    if not first:
        return set()
    day, start = datetime.timedelta(days=1), datetime.date.fromisoformat(first)
    end = datetime.date.fromisoformat(last) if last else start
    if len(bits) != 7 or (end - start).days < 7:
        return {start + i * day for i, bit in enumerate(bits) if bit == "1"}
    found = re.search(r"dal (\d{4}-\d\d-\d\d) al (\d{4}-\d\d-\d\d)", title)
    if found:
        start, end = (datetime.date.fromisoformat(x) for x in found.groups())
    return {start + i * day for i in range((end - start).days + 1) if bits[(start + i * day).weekday()] == "1"}


def to_gtfs(source, target):
    """Reads the parts that a timetable needs: a journey has times at the points of a pattern, and each point is a stop."""
    text = lambda e, name: next((x.text.strip() for x in e if x.tag.rpartition("}")[2] == name and x.text), "")
    ref = lambda e, name: next((x.get("ref") for x in e.iter() if x.tag.rpartition("}")[2] == name), "")
    operators, lines, stops, patterns, points, links, periods, types, titles, calendars, trips = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, 0
    with open(source, "rb") as f:
        packed = f.read(2) == b"\x1f\x8b"
    with (gzip.open if packed else open)(source, "rb") as f, tempfile.TemporaryFile("w+", encoding="utf-8") as later, zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as z:
        # The times are too many to keep
        times, journeys = io.TextIOWrapper(z.open("stop_times.txt", "w", force_zip64=True), "utf-8", newline=""), []
        write = csv.writer(times, lineterminator="\n")
        write.writerow(["trip_id", "arrival_time", "departure_time", "stop_id", "stop_sequence", "pickup_type", "drop_off_type"])
        above = []
        for event, e in iterparse(f, ("start", "end")):
            if event == "start":
                above.append(e)
                continue
            above.pop()
            tag, id_ = e.tag.rpartition("}")[2], e.get("id")
            if tag == "Operator":
                operators[id_] = text(e, "Name") or text(e, "ShortName")
            elif tag == "Line":
                lines[id_] = (text(e, "PublicCode") or text(e, "ShortName"), text(e, "Name"), text(e, "TransportMode"), ref(e, "OperatorRef"))
            elif tag == "ScheduledStopPoint":
                at = {x.tag.rpartition("}")[2]: x.text for x in e.iter()}
                if at.get("Latitude") and at.get("Longitude"):
                    stops[id_] = (text(e, "Name") or text(e, "ShortName"), float(at["Latitude"]), float(at["Longitude"]))
            elif tag == "ServiceLink":
                row = next((x.text for x in e.iter() if x.tag.endswith("}posList") and x.text), "").split()
                links[id_] = [(float(a), float(b)) for a, b in zip(row[::2], row[1::2])]
            elif tag == "ServiceJourneyPattern":
                order = []
                for p in e.iter():
                    if p.tag.endswith("}StopPointInJourneyPattern"):
                        points[p.get("id")] = (ref(p, "ScheduledStopPointRef"), text(p, "ForBoarding") != "false", text(p, "ForAlighting") != "false", int(p.get("order") or 0))
                        order.append((int(p.get("order") or 0), ref(p, "ScheduledStopPointRef"), ref(p, "OnwardServiceLinkRef")))
                patterns[id_] = (ref(e, "LineRef"), sorted(order))
            elif tag == "UicOperatingPeriod":
                periods[id_] = (text(e, "FromDate")[:10], text(e, "ToDate")[:10], text(e, "ValidDayBits"))
            elif tag == "DayType":
                titles[id_] = text(e, "Name")
                continue  # A calendar around it still needs it
            elif tag == "DayTypeAssignment":
                types.setdefault(ref(e, "DayTypeRef"), []).append(ref(e, "OperatingPeriodRef") or ref(e, "UicOperatingPeriodRef"))
            elif tag == "ServiceCalendar":
                calendars[id_.rpartition(":")[2]] = [x.get("id") for x in e.iter() if x.tag.endswith("}DayType")]
            elif tag == "ServiceJourney":
                row = [(ref(x, "StopPointInJourneyPatternRef"), text(x, "ArrivalTime"), text(x, "DepartureTime")) for x in e.iter() if x.tag.endswith("}TimetabledPassingTime")]
                journeys.append((id_, ref(e, "ServiceJourneyPatternRef"), tuple(sorted({x.get("ref") for x in e.iter() if x.tag.endswith("}DayTypeRef")})), text(e, "TransportMode"), ref(e, "OperatorRef")))
                if points:
                    trips += write_times(write, id_, row, points, stops)
                else:
                    later.write(json.dumps([id_, row]) + "\n")
            elif tag not in ("PublicationDelivery", "dataObjects", "CompositeFrame", "frames"):
                continue
            e.clear()
            if above:
                above[-1].remove(e)  # Even empty ones are too many to keep
        later.seek(0)
        for line in later:
            trips += write_times(write, *json.loads(line), points, stops)
        times.close()
        if not trips:
            raise ValueError("it has no trips")

        def table(name, head, rows):
            with io.TextIOWrapper(z.open(name + ".txt", "w", force_zip64=True), "utf-8", newline="") as out:
                csv.writer(out, lineterminator="\n").writerows([head, *rows])

        table("agency", ["agency_id", "agency_name", "agency_url", "agency_timezone"], [[k, v, "https://www.cciss.it/nap", "Europe/Rome"] for k, v in (operators or {"": "?"}).items()])
        table("stops", ["stop_id", "stop_name", "stop_lat", "stop_lon"], [[k, *v] for k, v in stops.items()])
        used, services, rows = {}, {}, []
        for id_, pattern, days, mode, operator in journeys:
            line = patterns.get(pattern, ("",))[0]
            used.setdefault(line, (mode, operator))
            rows.append([line, services.setdefault(days, f"s{len(services)}"), id_, pattern])
        table("trips", ["route_id", "service_id", "trip_id", "shape_id"], rows)
        routes = []
        for line, (mode, operator) in used.items():
            short, long, kind, who = lines.get(line, ("", "", "", ""))
            who = who or operator
            who = who if who in operators else next(iter(operators), "")
            # Naples' Line 2 is a train in Trenitalia's own file
            kind = "rail" if operators.get(who) == "TRENITALIA" and (kind or mode) == "metro" else kind or mode
            routes.append([line, who, short, long, TYPES.get(kind, 3)])
        table("routes", ["route_id", "agency_id", "route_short_name", "route_long_name", "route_type"], routes)
        dates = []
        for days, service in services.items():
            on = set()
            # In Marche a journey names its calendar where its days should be
            days = [x for d in days for x in ([d] if d in types else calendars.get(d.rpartition(":")[2], []))]
            for day, period in {(d, p) for d in days for p in types.get(d, [])}:
                on |= dates_of(*periods.get(period, ("", "", "")), titles.get(day, ""))
            dates += [[service, f"{d:%Y%m%d}", 1] for d in sorted(on)]
        table("calendar_dates", ["service_id", "date", "exception_type"], dates)
        with io.TextIOWrapper(z.open("shapes.txt", "w", force_zip64=True), "utf-8", newline="") as out:
            write, ready = csv.writer(out, lineterminator="\n"), {}
            write.writerow(["shape_id", "shape_pt_lat", "shape_pt_lon", "shape_pt_sequence"])
            for id_, (_, order) in patterns.items():
                line = []
                for (_, stop, link), (_, to, _) in zip(order, order[1:]):
                    if not links.get(link) or stop not in stops or to not in stops:
                        line = []
                        break
                    if link not in ready:
                        ready[link] = between(links[link], stops[stop][1:], stops[to][1:])
                    line += ready[link][1 if line else 0:]
                write.writerows([id_, *p, i] for i, p in enumerate(line))


def between(line, a, b):
    """The part of a line from one stop to the next. Some have the whole route there, and some the longitude first."""
    apart = lambda p, q: math.hypot(p[0] - q[0], (p[1] - q[1]) * math.cos(math.radians(a[0]))) * 111200
    if apart(line[0][::-1], a) < apart(line[0], a):
        line = [p[::-1] for p in line]
    if apart(line[0], a) < NEAR and apart(line[-1], b) < NEAR:
        return line
    best, start = None, None
    for i, p in enumerate(line):
        if apart(p, a) < NEAR:
            start = i
        if start is not None and i > start and apart(p, b) < NEAR and (not best or i - start < best[1] - best[0]):
            best = start, i
    return line[best[0]:best[1] + 1] if best else [a, b]


def write_times(write, trip, row, points, stops):
    """The times of one trip. After midnight they go on from 24."""
    out, last, days, nowhere = [], 0, 0, ("", True, True, 0)

    def takes(row):
        clocks = [int(h) * 60 + int(m) for h, m in ((x[1] or x[2])[:5].split(":") for x in row if x[1] or x[2])]
        return sum((b - a) % 1440 for a, b in zip(clocks, clocks[1:]))

    # Some files list the 10th stop before the 2nd, and a few others number them wrongly. The right order is quicker
    row = min(row, sorted(row, key=lambda x: points.get(x[0], nowhere)[3]), key=takes)
    if takes(row) >= 1440:
        # The clock goes back. If the stops have the wrong order, that of their times is a shorter way. If not, a time is wrong
        def way(row):
            at = [stops[s][1:] for s in (points.get(x[0], nowhere)[0] for x in row) if s in stops]
            return sum(math.hypot(a[0] - b[0], (a[1] - b[1]) * math.cos(math.radians(a[0]))) for a, b in zip(at, at[1:]))

        row = min(row, sorted(row, key=lambda x: x[1] or x[2]), key=way)
    for i, (point, arrive, leave) in enumerate(row):
        stop, on, off, _ = points.get(point, nowhere)
        if stop not in stops or not (arrive or leave):
            continue
        two = []
        for clock in (arrive or leave, leave or arrive):
            h, m, s = (int(x) for x in clock[:8].split(":"))
            now = h * 3600 + m * 60 + s + days * 86400
            if now < last - 43200:
                now, days = now + 86400, days + 1
            last = max(now, last)
            two.append(f"{last // 3600:02}:{last // 60 % 60:02}:{last % 60:02}")
        out.append([trip, *two, stop, i, 0 if on else 1, 0 if off else 1])
    if len(out) < 2:
        return 0
    write.writerows(out)
    return 1


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    to_gtfs(*sys.argv[1:])
