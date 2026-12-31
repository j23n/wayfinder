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

import feeds as reader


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


def has_trips(path):
    with zipfile.ZipFile(path) as z:
        return "trips.txt" in z.namelist() and z.read("trips.txt").strip().count(b"\n") > 0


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
            if not has_trips(path):  # nigiri would stop
                print(f"  WARNING: {feed['name']} has no trips left once it's clean", flush=True)
                os.remove(path)
                continue
        ends.append({"name": feed["name"], "last": feed.get("last") or last_day(path)} | {k: feed[k] for k in ("repeated", "isMinor") if feed.get(k)})
        print(f"  {feed['name']}: until {ends[-1]['last']}", flush=True)
        for line, end in reader.Feed(path).early().items() if path.endswith(".zip") and "last" not in feed else []:
            print(f"  WARNING: {line} only until {end}. Look for a newer file before you publish the map.", flush=True)
    if not ends:
        shutil.rmtree(out)
        return []
    today = datetime.date.today()
    # Some files run for years, and nigiri has room for 512 days.
    days = min((datetime.date.fromisoformat(max(x.get("repeated") or x["last"] for x in ends)) - today).days + 2, 400)
    with open(os.path.join(work, "nigiri.log"), "w") as log:
        run(os.environ.get("NIGIRI_IMPORT", "nigiri-import"), "-r", "-i", ready, "-o", os.path.join(out, "tt.bin"), "--shapes", os.path.join(out, "shapes"),
            "-s", today.isoformat(), "-n", days, "-t", area["timezone"], stdout=log, stderr=log)
    return ends
