"""The raw downloads that maps are made from, such as OpenStreetMap's files and Wikipedia's articles. They are in one folder
outside of the clones, ~/wayfinder-data, so that all clones share them and none takes them along when it's deleted.
WAYFINDER_DATA may name another folder. Nothing in the pipeline deletes them: a newer file only takes an old one's place
once it's whole."""
import fcntl
import os
import time
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OLD = 30  # Days after which a file from OpenStreetMap is downloaded again
ABOUT = """Don't delete this folder. It has the raw downloads for Wayfinder's maps, which all clones of the repository share.
They take hours to download again, and some of them only the owner can. pipeline/data.py in the repository says more.
"""


def at(name):
    """The place of a file or folder of raw downloads."""
    folder = os.path.abspath(os.path.expanduser(os.environ.get("WAYFINDER_DATA") or "~/wayfinder-data"))
    path, before = os.path.join(folder, name), os.path.join(ROOT, ".build", name)
    if os.path.exists(before) and not os.path.exists(path):
        raise RuntimeError(f"{before} belongs into {folder} now. Move it there once nothing uses it, a database with its -wal and -shm files")
    os.makedirs(folder, exist_ok=True)
    note = os.path.join(folder, "README.txt")
    if not os.path.exists(note):
        with open(note, "w") as f:
            f.write(ABOUT)
    return path


def fetch(url, path, days=None, say=lambda text: print(text, flush=True)):
    """Downloads a file, unless it's there and not older than `days`."""
    fresh = lambda: os.path.exists(path) and (days is None or time.time() - os.path.getmtime(path) < days * 86400)
    if not fresh():
        os.makedirs(os.path.dirname(path), exist_ok=True)
        part = path + ".part"
        with open(part, "ab") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)  # Another run may be downloading it
            if not fresh():
                say(f"  downloading {url}")
                urllib.request.urlretrieve(url, part)
                os.replace(part, path)
    return path


def openstreetmap(url, **more):
    """One of Geofabrik's files, such as europe-italy.osm.pbf."""
    name = url.split("://")[1].split("/", 1)[1].replace("-latest.osm.pbf", ".osm.pbf").replace("/", "-")
    return fetch(url, os.path.join(at("osm"), name), OLD, **more)
