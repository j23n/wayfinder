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
import transit
import versions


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


def trips(path):
    with zipfile.ZipFile(path) as z:
        rows = csv.DictReader(io.TextIOWrapper(z.open("trips.txt"), "utf-8-sig"), skipinitialspace=True) if "trips.txt" in z.namelist() else []
        return {r["trip_id"] for r in rows}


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
            path, source, base = os.path.join(ready, f"{i}.zip"), feed["path"], None
            if feed.get("without"):
                # Another file has a newer version of some of its lines
                source, first = os.path.join(work, "without.zip"), datetime.date.fromisoformat(feed["day"])
                base = versions.without(feed["path"], source, {int(w): x for w, x in feed["without"].items()}, first, transit.Tables(feed["path"]).services(first),
                                        feed["has"])
                feed["expected"] = [e for e in feed["expected"] if base.get(e[5], 0) >> (datetime.date.fromisoformat(e[6]) - first).days & 1]
                if not base:
                    continue
            # transit.py has cut its files already, and a train that goes on behind the border would be lost
            inside = [] if "day" in feed else ["--complete-filtered-trips", "--bounding-box", f"{s},{w},{n},{e}"]
            run(os.environ.get("GTFSCLEAN", "gtfsclean"), source, "--fix-zip", "--check-null-coords", "--fix", "--delete-orphans", "--min-shapes", "--remove-red-shapes",
                "--drop-single-stop-trips", "--drop-too-fast-trips", *inside, "-o", path, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            left = trips(path)
            if "expected" in feed:
                # gtfsclean drops a trip whose stops and times don't fit together. release.py looks at how many those are
                all_ = trips(source)
                feed["dropped"] = [len(all_ - left), len(all_)]
                feed["expected"] = [e for e in feed["expected"] if e[5] in left]
            if not left:  # nigiri would stop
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
