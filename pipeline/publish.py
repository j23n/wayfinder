#!/usr/bin/env python3
"""Puts maps where the app downloads them: a release called "maps" on GitHub.

    pipeline/publish.py                 every map in TestMaps and Maps
    pipeline/publish.py bologna         only this one
    pipeline/publish.py --to /tmp/web   into a folder instead, to try it out
    pipeline/publish.py --from /tmp/new maps in another folder

check.py compares each map with the published one first. When it finds a problem, nothing is published. Look at it, and
publish with --anyway when it's meant to be that way.

It needs GitHub's command line tool, gh, signed in to an account that may write to the repository. Each file goes up
once, packed with gzip and named by its SHA-256, so an update only uploads and downloads what changed. The list of
maps, maps.json, goes last. Until then the app sees the old one.
"""
import argparse
import datetime
import fcntl
import gzip
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import quote

import check

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FOLDERS = [os.path.join(ROOT, "TestMaps"), os.path.join(ROOT, "Maps")]
REPO, TAG, LIST = "j23n/wayfinder", "maps", "maps.json"
LIMIT = 2 * 1024**3  # GitHub's, for one file
KEEP = datetime.timedelta(days=30)  # What the list no longer names, for downloads that are on their way
NOTES = "The offline maps that Wayfinder downloads. The app finds them itself.\n\nMap data © OpenStreetMap contributors, under the ODbL. Timetables come from their operators: ZOU! and Orizo (Licence Ouverte 2.0), TPER and Marconi Express (CC BY 3.0 IT), Roma Mobilità (CC BY-SA, and so is the timetable made from it) and Trenitalia (Italy's National Access Point)."


def gh(*args):
    try:
        r = subprocess.run(["gh", "api", *args], capture_output=True, text=True)
    except FileNotFoundError:
        raise RuntimeError("the command gh isn't there. Get it with brew install gh, then run gh auth login.") from None
    if r.returncode:
        raise RuntimeError((r.stderr or r.stdout).strip())
    return json.loads(r.stdout) if r.stdout.strip() else None


class GitHub:
    def __init__(self):
        try:
            self.release = gh(f"repos/{REPO}/releases/tags/{TAG}")
        except RuntimeError as e:
            if "404" not in str(e):
                raise
            # Not the latest release: that is for versions of the app
            self.release = gh(f"repos/{REPO}/releases", "-f", f"tag_name={TAG}", "-f", "name=Offline maps", "-f", f"body={NOTES}", "-f", "make_latest=false")
        self.files, page = {}, 1
        while True:
            some = gh(f"repos/{REPO}/releases/{self.release['id']}/assets?per_page=100&page={page}")
            self.files.update({a["name"]: a for a in some})
            if len(some) < 100:
                break
            page += 1
        # An upload that broke off stays, and is in the way of the next one
        for name in [n for n, a in self.files.items() if a["state"] != "uploaded"]:
            self.delete(name)

    def has(self, name):
        return name in self.files

    def url(self, name):
        return f"https://github.com/{REPO}/releases/download/{TAG}/{name}"

    def put(self, path, name):
        self.files[name] = gh("-X", "POST", "-H", "Content-Type: application/octet-stream", "--input", path,
                              f"https://uploads.github.com/repos/{REPO}/releases/{self.release['id']}/assets?name={quote(name)}")

    def delete(self, name):
        gh("-X", "DELETE", f"repos/{REPO}/releases/assets/{self.files.pop(name)['id']}")

    def read_list(self):
        if LIST not in self.files:
            return {"maps": []}
        return gh("-H", "Accept: application/octet-stream", f"repos/{REPO}/releases/assets/{self.files[LIST]['id']}")

    def write_list(self, path):
        # Up under another name first, so that the list is only gone for a moment
        new = "new-" + LIST
        if new in self.files:
            self.delete(new)
        self.put(path, new)
        if LIST in self.files:
            self.delete(LIST)
        self.files[LIST] = gh("-X", "PATCH", f"repos/{REPO}/releases/assets/{self.files.pop(new)['id']}", "-f", f"name={LIST}")

    def clean(self, used):
        now = datetime.datetime.now(datetime.timezone.utc)
        for name, a in list(self.files.items()):
            if name.endswith(".gz") and name not in used and now - datetime.datetime.fromisoformat(a["created_at"].replace("Z", "+00:00")) > KEEP:
                self.delete(name)


class Folder:
    def __init__(self, path):
        self.path = os.path.abspath(path)
        os.makedirs(self.path, exist_ok=True)

    def has(self, name):
        return os.path.exists(os.path.join(self.path, name))

    def url(self, name):
        return "file://" + quote(os.path.join(self.path, name))

    def put(self, path, name):
        shutil.copyfile(path, os.path.join(self.path, name))

    def read_list(self):
        return json.load(open(os.path.join(self.path, LIST))) if self.has(LIST) else {"maps": []}

    def write_list(self, path):
        self.put(path, LIST)

    def clean(self, used):
        pass


def pack(source, target):
    """The same content always gives the same file, so that it keeps its name."""
    with open(source, "rb") as a, open(target, "wb") as raw, gzip.GzipFile("", "wb", 9, raw, mtime=0) as b:
        shutil.copyfileobj(a, b, 1 << 20)
    sha = hashlib.sha256()
    with open(target, "rb") as f:
        for piece in iter(lambda: f.read(1 << 20), b""):
            sha.update(piece)
    return sha.hexdigest()


def lock():
    """Two runs at once would lose one's entry in the list. Another clone of the repository counts too."""
    f = open(os.path.join(tempfile.gettempdir(), "wayfinder-publish.lock"), "w")
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("Another run is publishing maps. Try again when it's done.")
    return f


def checked(areas, found, source):
    """Whether every map is as good as the published one."""
    good = True
    with tempfile.TemporaryDirectory() as work:
        for area in areas:
            old = check.published(area, os.path.join(work, area), os.path.join(ROOT, ".build/published"), source)
            problems, notes = check.check(found[area], old)
            check.report(area, problems, notes)
            good = good and not problems
    return good


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("areas", nargs="*")
    p.add_argument("--to", metavar="FOLDER", help="a folder to publish into instead of GitHub")
    p.add_argument("--from", dest="source", metavar="FOLDER", help="the folder with the maps, instead of TestMaps and Maps")
    p.add_argument("--anyway", action="store_true", help="publish also when check.py would find a problem")
    a = p.parse_args()
    found = {}
    for folder in [a.source] if a.source else FOLDERS:
        for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
            if os.path.exists(os.path.join(folder, name, "manifest.json")):
                found[name] = os.path.join(folder, name)
    missing = [x for x in a.areas if x not in found]
    if missing or not found:
        sys.exit(f"There is no map of {', '.join(missing) or 'anything'}. Build it with pipeline/build.py first.")
    held = lock()  # Until the program ends
    if not a.anyway and not checked(a.areas or found, found, "file://" + quote(os.path.join(os.path.abspath(a.to), LIST)) if a.to else check.LIST):
        sys.exit("Nothing is published. When these changes are meant, run it again with --anyway.")
    place = Folder(a.to) if a.to else GitHub()
    maps = place.read_list()["maps"]
    with tempfile.TemporaryDirectory() as work:
        packed = os.path.join(work, "file.gz")
        for area in a.areas or found:
            info = json.load(open(os.path.join(found[area], "manifest.json")))
            files, new = [], 0
            for folder, _, names in sorted(os.walk(found[area])):
                for name in sorted(n for n in names if not n.startswith(".")):
                    path = os.path.join(folder, name)
                    sha = pack(path, packed)
                    size = os.path.getsize(packed)
                    if size >= LIMIT:
                        sys.exit(f"{path} is too big for GitHub, which takes files up to 2 GB. Make the area smaller.")
                    if not place.has(sha + ".gz"):
                        place.put(packed, sha + ".gz")
                        new += size
                    files.append({"path": os.path.relpath(path, found[area]).replace(os.sep, "/"), "url": place.url(sha + ".gz"), "download": size, "sha256": sha})
            # Apps that can't read this format keep the last map in an older one
            maps = [m for m in maps if (m["info"]["id"], m["info"]["format"]) != (info["id"], info["format"])] + [{"info": info, "files": files}]
            print(f"{info['name']}: {sum(f['download'] for f in files) / 1e6:.0f} MB to download, {new / 1e6:.0f} MB of it new", flush=True)
        path = os.path.join(work, LIST)
        with open(path, "w") as f:
            json.dump({"maps": sorted(maps, key=lambda m: (m["info"]["id"], m["info"]["format"]))}, f, ensure_ascii=False, indent=1)
        place.write_list(path)
    place.clean({f["sha256"] + ".gz" for m in maps for f in m["files"]})
    print("Published", place.url(LIST))


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as e:
        sys.exit(f"GitHub said no: {e}")
