#!/usr/bin/env python3
"""Keeps the timetables of the published maps current. Meant to run each week.

    pipeline/weekly.py                      every area
    pipeline/weekly.py rome                 only this one
    pipeline/weekly.py --dry-run            does everything but publish
    pipeline/weekly.py --anyway "ZOU! buses"   takes a new file, or an area's map, in spite of its problems
    pipeline/weekly.py --install            runs it each Monday at 6 on this Mac. --remove ends that

1. It downloads each operator's file. feeds.py compares it with the last good one. A broken file is left out, and the
   last good one stays.
2. For an area with a new file it takes the published map and builds only its timetable again.
3. check.py compares the result with the published map. Without a problem, publish.py publishes it, and the new files
   become the last good ones.

It works in .build/weekly and leaves Maps and TestMaps alone. At its end only the last good files and the maps that
weren't published stay there. report.txt says what happened. On a Mac, a
notification comes only when something needs a look.
"""
import argparse
import datetime
import json
import os
import plistlib
import shutil
import subprocess
import sys
import traceback
import urllib.request

import check
import feeds
from build import ROOT, feed_file, newest

HERE = os.path.dirname(os.path.abspath(__file__))
LABEL = "com.j23n.wayfinder.timetables"
AGENT = os.path.expanduser(f"~/Library/LaunchAgents/{LABEL}.plist")


class Run:
    def __init__(self, work, dry, anyway, to=None, today=None):
        self.work, self.dry, self.anyway, self.to = work, dry, anyway, to
        self.today = today or datetime.date.today()
        self.good, self.new, self.maps = (os.path.join(work, x) for x in ("good", "new", "maps"))
        self.lines, self.look = [], False
        for folder in (self.good, self.new, self.maps):
            os.makedirs(folder, exist_ok=True)

    def say(self, text, look=False):
        self.lines.append(("LOOK: " if look else "") + text)
        self.look = self.look or look
        print(self.lines[-1], flush=True)

    def fetch(self, feed):
        """Downloads one operator's file. True when it's new and good."""
        name, new, good = feed["name"], os.path.join(self.new, feed_file(feed)), os.path.join(self.good, feed_file(feed))
        if os.path.exists(new):
            os.remove(new)
        try:
            with urllib.request.urlopen(newest(feed["url"]), timeout=120) as a, open(new + ".part", "wb") as b:
                shutil.copyfileobj(a, b, 1 << 20)
            os.rename(new + ".part", new)
        except Exception as e:
            self.say(f"{name}: the download failed, so the last good file stays. {e}", look=True)
            return False
        before = None
        if os.path.exists(good):
            if check.same(new, good):
                self.say(f"{name}: no change")
                os.remove(new)
                return False
            before = feeds.Feed(good)
        try:
            now = feeds.Feed(new)
            problems, notes = feeds.compare(now, before, self.today)
        except Exception as e:
            now, problems, notes = None, [f"it can't be read: {e}"], []
        for n in notes:
            self.say(f"{name}: {n}", look=True)
        if problems and not (now and name in self.anyway):
            self.say(f"{name}: the new file is left out, because {'; '.join(problems)}", look=True)
            os.remove(new)
            return False
        self.say(f"{name}: a new file, {now}")
        return True

    def area(self, area):
        """Builds, checks and publishes one area's map with the files there are. True when it went well."""
        name, chosen = area["id"], os.path.join(self.work, "chosen")
        shutil.rmtree(chosen, ignore_errors=True)
        os.makedirs(chosen)
        for f in area["timetables"]:
            path = next((p for p in (os.path.join(x, feed_file(f)) for x in (self.new, self.good)) if os.path.exists(p)), None)
            if not path:
                self.say(f"{name}: not built, because {f['name']} has no good file yet", look=True)
                return False
            shutil.copyfile(path, os.path.join(chosen, feed_file(f)))
        source = "file://" + os.path.join(os.path.abspath(self.to), "maps.json") if self.to else check.LIST
        new, old = os.path.join(self.maps, name), os.path.join(self.work, "published", name)
        if not check.published(name, old, os.path.join(self.work, "files"), source):
            self.say(f"{name}: not built, because it has no published map yet")
            return False
        shutil.rmtree(new, ignore_errors=True)
        shutil.copytree(old, new)
        run(os.path.join(HERE, "build.py"), name, "--only", "timetable", "--out", self.maps, "--feeds", chosen, "--work", os.path.join(self.work, "build"))
        info, before = (json.load(open(os.path.join(x, "manifest.json"))) for x in (new, old))
        # Format 4 only differs from 3 in how it's published
        if info["bbox"] != before["bbox"] or before["format"] < 3:
            self.say(f"{name}: not published, because its box or format changed. Build the whole map again.", look=True)
            return False
        problems, notes = check.check(new, old, today=self.today)
        for n in notes:
            self.say(f"{name}: {n}", look=True)
        for p in problems:
            self.say(f"{name}: {p}", look=True)
        if problems and name not in self.anyway:
            self.say(f"{name}: not published. The new map is in {new}", look=True)
            return False
        if self.dry:
            self.say(f"{name}: good, and not published because of --dry-run")
            return False
        # The check has just run
        run(os.path.join(HERE, "publish.py"), name, "--from", self.maps, "--anyway", *(["--to", self.to] if self.to else []))
        shutil.rmtree(new)
        self.say(f"{name}: published")
        return True

    def all(self, areas):
        files = {}
        for a in areas:
            for f in a["timetables"]:
                if files.setdefault(feed_file(f), f)["url"] != f["url"]:
                    raise ValueError(f"areas.json has two addresses for {f['name']}")
        changed, failed = {name for name, f in files.items() if self.fetch(f)}, set()
        for a in areas:
            names = {feed_file(f) for f in a["timetables"]}
            if not names & changed:
                continue
            try:
                fine = self.area(a)
            except Exception as e:
                traceback.print_exc()
                self.say(f"{a['id']}: it failed. {e}", look=True)
                fine = False
            if not fine:
                failed |= names
        # A file that several areas use is good once it's good in all of them
        for name in changed - failed:
            os.replace(os.path.join(self.new, name), os.path.join(self.good, name))

    def tidy(self):
        """Deletes what the run worked with. The next one gets the published maps again."""
        for name in ("chosen", "published", "files", "build"):
            shutil.rmtree(os.path.join(self.work, name), ignore_errors=True)


def run(script, *args):
    subprocess.run([sys.executable, script, *args], check=True)


def notify(text):
    if sys.platform == "darwin":
        subprocess.run(["osascript", "-e", "on run argv", "-e", 'display notification (item 1 of argv) with title "Wayfinder’s timetables"', "-e", "end run", text])


def install(work):
    """macOS runs it when the Mac wakes up, if it slept on Monday at 6."""
    for name, tool in (("GTFSCLEAN", "gtfsclean"), ("NIGIRI_IMPORT", "nigiri-import")):
        if not shutil.which(os.environ.get(name, tool)):
            sys.exit(f"{tool} isn't there. pipeline/README.md says how to get it.")
    keep = {k: os.environ[k] for k in ("PATH", "GTFSCLEAN", "NIGIRI_IMPORT", "PACKCHECK") if k in os.environ}
    log = os.path.join(work, "log.txt")
    os.makedirs(os.path.dirname(AGENT), exist_ok=True)
    os.makedirs(work, exist_ok=True)
    remove()
    # The Mac's own Python says that it's inside Xcode, and an update of Xcode moves that
    python = "/usr/bin/python3" if "/Xcode" in sys.executable or "/CommandLineTools/" in sys.executable else sys.executable
    with open(AGENT, "wb") as f:
        plistlib.dump({"Label": LABEL, "ProgramArguments": [python, os.path.abspath(__file__)], "EnvironmentVariables": keep, "WorkingDirectory": ROOT,
                       "StartCalendarInterval": {"Weekday": 1, "Hour": 6, "Minute": 0}, "StandardOutPath": log, "StandardErrorPath": log}, f)
    subprocess.run(["launchctl", "bootstrap", f"gui/{os.getuid()}", AGENT], check=True)
    print(f"It runs each Monday at 6. What it did is in {work}/report.txt")


def remove():
    if os.path.exists(AGENT):
        subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{LABEL}"], capture_output=True)
        os.remove(AGENT)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("areas", nargs="*")
    p.add_argument("--dry-run", action="store_true")
    p.add_argument("--anyway", nargs="+", default=[], metavar="NAME", help="operators or areas to take in spite of their problems")
    p.add_argument("--to", metavar="FOLDER", help="a folder that publish.py published into, instead of GitHub")
    p.add_argument("--work", default=os.path.join(ROOT, ".build/weekly"))
    p.add_argument("--install", action="store_true")
    p.add_argument("--remove", action="store_true")
    a = p.parse_args()
    if a.install or a.remove:
        return install(a.work) if a.install else remove()
    areas = json.load(open(os.path.join(HERE, "areas.json")))
    unknown = set(a.areas) - {x["id"] for x in areas}
    if unknown:
        sys.exit(f"areas.json has no {', '.join(sorted(unknown))}")
    r = Run(a.work, a.dry_run, a.anyway, a.to)
    r.say(f"{datetime.datetime.now():%Y-%m-%d %H:%M}")
    try:
        r.all([x for x in areas if not a.areas or x["id"] in a.areas])
    except Exception as e:
        traceback.print_exc()
        r.say(f"it stopped: {e}", look=True)
    r.tidy()
    with open(os.path.join(a.work, "report.txt"), "w") as f:
        f.write("\n".join(r.lines) + "\n")
    if r.look:
        notify("Something needs a look. See report.txt in .build/weekly.")
    sys.exit(r.look)


if __name__ == "__main__":
    main()
