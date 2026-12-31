"""Makes the timetable of one area, a folder that the app's nigiri opens.

nigiri (https://github.com/motis-project/nigiri) reads the operators' files, GTFS and NeTEx, and writes tt.bin and the
lines' ways in shapes/. Before that, gtfsclean (https://github.com/public-transport/gtfsclean) mends the GTFS files and
keeps the trips that call in the area. It drops the ones that no vehicle could make, which is how some operators write
buses that only come when called. A NeTEx file goes in whole.

nigiri has no list of when each file ends, so the last days come from here. The app says them.
"""
import csv
import datetime
import gzip
import io
import os
import shutil
import subprocess
import zipfile
from xml.etree.ElementTree import iterparse


def last_day(path):
    """The last day that a timetable is published for."""
    if path.endswith(".xml"):
        for _, e in iterparse(path):
            if e.tag.endswith("}ToDate"):
                return e.text[:10]  # The first one is that of the whole file
    z, found = zipfile.ZipFile(path), []
    for name, column in (("calendar.txt", "end_date"), ("calendar_dates.txt", "date")):
        if name in z.namelist():
            rows = csv.DictReader(io.TextIOWrapper(z.open(name), "utf-8-sig"))
            found += [r[column] for r in rows if r.get("exception_type", "1") == "1"]
    return datetime.datetime.strptime(max(found), "%Y%m%d").date().isoformat()


def early_ends(path, last):
    """The lines on rails whose trips end more than a week before the file does. An operator may not have published them yet."""
    z = zipfile.ZipFile(path)
    rows = lambda name: csv.DictReader(io.TextIOWrapper(z.open(name), "utf-8-sig")) if name in z.namelist() else []
    day = lambda text: datetime.datetime.strptime(text, "%Y%m%d").date()
    ends = {r["service_id"]: day(r["end_date"]) for r in rows("calendar.txt")}
    for r in rows("calendar_dates.txt"):
        if r["exception_type"] == "1":
            ends[r["service_id"]] = max(day(r["date"]), ends.get(r["service_id"], datetime.date.min))
    lines, found = {r["route_id"]: r["route_short_name"] or r["route_long_name"] for r in rows("routes.txt") if r["route_type"] in ("0", "1", "2")}, {}
    for t in rows("trips.txt"):
        if t["route_id"] in lines and t["service_id"] in ends:
            line = lines[t["route_id"]]
            found[line] = max(ends[t["service_id"]], found.get(line, datetime.date.min))
    limit = datetime.date.fromisoformat(last) - datetime.timedelta(days=7)
    return {line: end.isoformat() for line, end in sorted(found.items()) if end < limit}


def build(feeds, area, out, work, run):
    w, s, e, n = area["bbox"]
    ready = os.path.join(work, "timetables")
    shutil.rmtree(ready, ignore_errors=True)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(ready)
    os.makedirs(out)
    ends = []
    for i, feed in enumerate(feeds):
        if feed["path"].endswith(".gz"):
            os.makedirs(os.path.join(ready, str(i)))
            path = os.path.join(ready, str(i), "netex.xml")
            with gzip.open(feed["path"]) as a, open(path, "wb") as b:
                shutil.copyfileobj(a, b)
        else:
            path = os.path.join(ready, f"{i}.zip")
            run(os.environ.get("GTFSCLEAN", "gtfsclean"), feed["path"], "--fix-zip", "--check-null-coords", "--fix", "--delete-orphans", "--min-shapes", "--remove-red-shapes",
                "--drop-single-stop-trips", "--drop-too-fast-trips", "--complete-filtered-trips", "--bounding-box", f"{s},{w},{n},{e}", "-o", path, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        ends.append({"name": feed["name"], "last": last_day(path)})
        print(f"  {feed['name']}: until {ends[-1]['last']}", flush=True)
        for line, end in early_ends(path, ends[-1]["last"]).items() if path.endswith(".zip") else []:
            print(f"  WARNING: {line} only until {end}. Look for a newer file before you publish the map.", flush=True)
    today = datetime.date.today()
    days = (datetime.date.fromisoformat(max(x["last"] for x in ends)) - today).days + 2
    with open(os.path.join(work, "nigiri.log"), "w") as log:
        run(os.environ.get("NIGIRI_IMPORT", "nigiri-import"), "-r", "-i", ready, "-o", os.path.join(out, "tt.bin"), "--shapes", os.path.join(out, "shapes"),
            "-s", today.isoformat(), "-n", days, "-t", area["timezone"], stdout=log, stderr=log)
    return ends
