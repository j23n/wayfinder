#!/usr/bin/env python3
"""Puts maps where the app downloads them: releases on GitHub, one for each country and "maps" with the list.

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
import concurrent.futures
import fcntl
import gzip
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import unicodedata
from urllib.parse import quote

import check

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FOLDERS = [os.path.join(ROOT, "TestMaps"), os.path.join(ROOT, "Maps")]
REPO, TAG, LIST = "j23n/wayfinder", "maps", "maps.json"
NEW = "new-" + LIST
LIMIT = 2 * 1024**3  # GitHub's, for one file
AT_ONCE = 4  # Files of a map that are packed or uploaded
FULL = 990  # Files in a release. GitHub takes 1,000, and some may be on their way
NOTES = "Offline maps that Wayfinder downloads. The app finds them itself.\n\nMap data © OpenStreetMap contributors, under the ODbL. The timetables come from their operators, many of them by way of Transitous, which lists where each is from and its license: https://transitous.org/sources/. Those of Rome are from Roma Mobilità under CC BY-SA, and so is the timetable made from them. The articles are from Wikipedia, by their authors, shortened, under CC BY-SA 4.0. Each names its page. Their pictures are from Wikimedia Commons, made smaller. Each names its author, its license and its page."


WAITS = (5, 30, 120, 300)  # Seconds until the next try, when GitHub is down for a moment


class Down(RuntimeError):
    """GitHub doesn't answer, which says nothing about what was asked."""


def gh(*args, waits=None):
    """`waits` is empty for what must not be asked twice."""
    for wait in (*(WAITS if waits is None else waits), None):
        try:
            r = subprocess.run(["gh", "api", *args], capture_output=True, text=True)
        except FileNotFoundError:
            raise RuntimeError("the command gh isn't there. Get it with brew install gh, then run gh auth login.") from None
        why = (r.stderr or r.stdout).strip()
        if not r.returncode:
            try:
                return json.loads(r.stdout) if r.stdout.strip() else None
            except ValueError:
                why = "a broken answer: " + r.stdout.strip()[:200]
        # A refusal has its number, or is about signing in. All else is the connection or a broken answer, in many wordings
        is_down = not re.search(r"HTTP 4\d\d|gh auth", why)
        if not is_down or wait is None:
            raise (Down if is_down else RuntimeError)(why)
        time.sleep(wait)


class GitHub:
    """One release. Each country has its own, and another one when that is full, because GitHub takes up to 1,000 files in one."""

    def __init__(self, tag=TAG, release=None):
        self.tag, self.others, self.next, self.turn = tag, {}, None, threading.Lock()
        self.release = release or self.find(tag)
        if not self.release:
            # Not the latest release: that is for versions of the app
            self.release = gh(f"repos/{REPO}/releases", "-f", f"tag_name={tag}", "-f", f"name=Offline maps{'' if tag == TAG else ': ' + tag[len(TAG) + 1:]}", "-f", f"body={NOTES}", "-f", "make_latest=false")
        self.files = self.there()
        # An upload that broke off stays, and is in the way of the next one
        for name in [n for n, a in self.files.items() if a["state"] != "uploaded"]:
            self.delete(name)
        if tag != TAG and (more := self.find(self.after())):
            self.next = GitHub(self.after(), more)

    @staticmethod
    def find(tag):
        try:
            return gh(f"repos/{REPO}/releases/tags/{tag}")
        except RuntimeError as e:
            if "404" not in str(e):
                raise

    def after(self):
        """The name of the release that takes the files when this one is full: maps-italy, maps-italy-2, maps-italy-3."""
        start, _, number = self.tag.rpartition("-")
        return f"{start}-{int(number) + 1}" if number.isdigit() else self.tag + "-2"

    def there(self):
        """The files that GitHub has."""
        files, page = {}, 1
        while True:
            some = gh(f"repos/{REPO}/releases/{self.release['id']}/assets?per_page=100&page={page}")
            files.update({a["name"]: a for a in some})
            if len(some) < 100:
                return files
            page += 1

    def of(self, country):
        """The release with a country's files."""
        tag = TAG + "-" + re.sub(r"[^a-z]+", "-", unicodedata.normalize("NFD", country.lower()).encode("ascii", "ignore").decode()).strip("-")
        if tag not in self.others:
            self.others[tag] = GitHub(tag)
        return self.others[tag]

    def has(self, name):
        return name in self.files or bool(self.next and self.next.has(name))

    def url(self, name):
        """Only right once the file is there, because that settles which release has it."""
        if name not in self.files and self.next and self.next.has(name):
            return self.next.url(name)
        return f"https://github.com/{REPO}/releases/download/{self.tag}/{name}"

    def put(self, path, name):
        with self.turn:  # Several files come at once, and only one of them makes the next release
            full = self.tag != TAG and len(self.files) >= FULL
            if full and not self.next:
                self.next = GitHub(self.after())
        if full:
            return self.next.put(path, name)
        for wait in (*WAITS, None):
            try:
                self.files[name] = gh("-X", "POST", "-H", "Content-Type: application/octet-stream", "--input", path,
                                      f"https://uploads.github.com/repos/{REPO}/releases/{self.release['id']}/assets?name={quote(name)}", waits=())
                return
            except Down:
                if wait is None:
                    raise
            time.sleep(wait)
            # It may have come all the same, or only a part, which is in the way of the next one
            found = self.there().get(name)
            if found:
                self.files[name] = found
                if found["state"] == "uploaded" and found["size"] == os.path.getsize(path):
                    return
                self.delete(name)

    def delete(self, name):
        try:
            gh("-X", "DELETE", f"repos/{REPO}/releases/assets/{self.files[name]['id']}")
        except RuntimeError as e:
            if "404" not in str(e):  # It went at the first try
                raise
        del self.files[name]

    def rename_list(self):
        id = self.files[NEW]["id"]
        try:
            self.files[LIST] = gh("-X", "PATCH", f"repos/{REPO}/releases/assets/{id}", "-f", f"name={LIST}")
        except RuntimeError:
            found = self.there().get(LIST)
            if not found or found["id"] != id:  # Otherwise it went at the first try
                raise
            self.files[LIST] = found
        del self.files[NEW]

    def read_list(self):
        if LIST not in self.files and NEW in self.files:
            self.rename_list()  # A run stopped right before that. Without it, all other maps would be gone from the list
        if LIST not in self.files:
            if any(name.endswith(".gz") for name in self.files) or self.has_maps():
                raise RuntimeError(f"GitHub has maps, but not {LIST}, which names them. Put an older one there first")
            return {"maps": []}
        return gh("-H", "Accept: application/octet-stream", f"repos/{REPO}/releases/assets/{self.files[LIST]['id']}")

    def has_maps(self):
        """Whether a country's release is there."""
        return any(r["tag_name"].startswith(TAG + "-") for r in gh(f"repos/{REPO}/releases?per_page=100"))

    def write_list(self, path):
        # Up under another name first, so that the list is only gone for a moment
        if NEW in self.files:
            self.delete(NEW)
        self.put(path, NEW)
        if LIST in self.files:
            self.delete(LIST)
        self.rename_list()

    def clean(self, used):
        for other in (*self.others.values(), *([self.next] if self.next else [])):
            other.clean(used)
        try:
            for name in [n for n in self.files if n.endswith(".gz") and n not in used]:
                self.delete(name)
        except RuntimeError as e:  # GitHub only takes so many requests in a minute. The list is up, and the next run goes on
            print(f"Old files stay in {self.tag} for now: {e}")


class Folder:
    def __init__(self, path):
        self.path = os.path.abspath(path)
        os.makedirs(self.path, exist_ok=True)

    def of(self, country):
        return self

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
    """The same content always gives the same file, so that it keeps its name. A folder becomes one tar file."""
    with open(target, "wb") as raw, gzip.GzipFile("", "wb", 9, raw, mtime=0) as b:
        if os.path.isdir(source):
            with tarfile.open(fileobj=b, mode="w|", format=tarfile.USTAR_FORMAT) as t:
                for path in sorted(os.path.join(d, f) for d, _, fs in os.walk(source) for f in fs if not f.startswith(".")):
                    info = tarfile.TarInfo(os.path.relpath(path, source).replace(os.sep, "/"))
                    info.size = os.path.getsize(path)
                    with open(path, "rb") as f:
                        t.addfile(info, f)
        else:
            with open(source, "rb") as a:
                shutil.copyfileobj(a, b, 1 << 20)
    sha = hashlib.sha256()
    with open(target, "rb") as f:
        for piece in iter(lambda: f.read(1 << 20), b""):
            sha.update(piece)
    return sha.hexdigest()


LOCK = os.path.join(tempfile.gettempdir(), "wayfinder-publish.lock")


def lock(path=None, waits=False):
    """Two runs at once would lose one's entry in the list. Another clone of the repository counts too."""
    f = open(path or LOCK, "w")
    try:
        fcntl.flock(f, fcntl.LOCK_EX | (0 if waits else fcntl.LOCK_NB))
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


def named(lists):
    """The names of all files that are in use."""
    return {f["sha256"] + ".gz" for maps in lists.values() for m in maps for f in m["files"]}


def publish(folders, place, say=print):
    """Puts maps and countries' networks up, and then the list, and returns it. A folder may lack files of the published map
    that didn't change."""
    lists = {"maps": [], "networks": [], **place.read_list()}
    with tempfile.TemporaryDirectory() as work, concurrent.futures.ThreadPoolExecutor(AT_ONCE) as pool:
        for at in folders:
            info = json.load(open(os.path.join(at, "manifest.json")))
            kind = "networks" if "regions" in info else "maps"
            maps = lists[kind]
            # The list has the country's maps already, but for those of regions without one
            beyond = [r for r in info.pop("regions", []) if r["id"] not in {m["info"]["id"] for m in lists["maps"]}]
            info |= {"regions": beyond} if beyond else {}
            # Apps that can't read this format keep the last map in an older one
            same = lambda m: (m["info"]["id"], m["info"]["format"]) == (info["id"], info["format"])
            files, new, store = {f["path"]: f for m in maps if same(m) for f in m["files"]}, 0, place.of(info["country"])
            names = sorted(n for n in os.listdir(at) if not n.startswith("."))
            wanted = {"manifest.json"} | {check.FILES[part] for part in info["sizes"]}
            packed = {name: os.path.join(work, name + ".gz") for name in names}
            puts = {}
            for name, sha in zip(names, pool.map(lambda name: pack(os.path.join(at, name), packed[name]), names)):
                path, size = os.path.join(at, name), os.path.getsize(packed[name])
                if size >= LIMIT:
                    raise RuntimeError(f"{path} is too big for GitHub, which takes files up to 2 GB. Make the area smaller.")
                if not store.has(sha + ".gz") and sha not in puts:
                    puts[sha] = packed[name]
                    new += size
                files[name] = {"path": name, "url": "", "download": size, "sha256": sha} | ({"isFolder": True} if os.path.isdir(path) else {})
            list(pool.map(lambda sha: store.put(puts[sha], sha + ".gz"), puts))
            for name in names:
                files[name]["url"] = store.url(files[name]["sha256"] + ".gz")
            for path in packed.values():
                os.remove(path)
            files = {name: f for name, f in files.items() if name in wanted}
            if len(files) != len(wanted):
                raise RuntimeError(f"{info['id']} has no {', '.join(sorted(wanted - set(files)))}")
            lists[kind] = [m for m in maps if not same(m)] + [{"info": info, "files": [files[name] for name in sorted(files)]}]
            say(f"{info['name']}: {sum(f['download'] for f in files.values()) / 1e6:.0f} MB to download, {new / 1e6:.0f} MB of it new")
        path = os.path.join(work, LIST)
        with open(path, "w") as f:
            json.dump({kind: sorted(maps, key=lambda m: (m["info"]["id"], m["info"]["format"])) for kind, maps in lists.items()}, f, ensure_ascii=False, separators=(",", ":"))
        place.write_list(path)
    place.clean(named(lists))
    return lists


def retire(ids, place):
    """Takes maps off the list, such as one that was split, and deletes their files."""
    lists = {"maps": [], "networks": [], **place.read_list()}
    for country in {m["info"]["country"] for m in lists["maps"] if m["info"]["id"] in ids}:
        place.of(country)  # To clean it
    lists["maps"] = [m for m in lists["maps"] if m["info"]["id"] not in ids]
    with tempfile.TemporaryDirectory() as work:
        path = os.path.join(work, LIST)
        with open(path, "w") as f:
            json.dump(lists, f, ensure_ascii=False, separators=(",", ":"))
        place.write_list(path)
    place.clean(named(lists))
    return lists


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
    publish([found[x] for x in a.areas or found], place)
    shutil.rmtree(os.path.join(ROOT, ".build/published"), ignore_errors=True)  # The maps from before, which check.py got
    print("Published", place.url(LIST))


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as e:
        sys.exit(f"It stopped: {e}")
