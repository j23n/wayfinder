"""Gets a picture of each map's most popular places from Wikimedia Commons, for articles.py to put into articles.sqlite.

- How popular a place is comes from QRank (https://qrank.toolforge.org, in the public domain): how often people read about
  it, in all languages. It's one file for the whole world, so nobody learns which places are in a map.
- The most read tenth of a map's sights and the most read tenth of its towns get one. People read about embassies, hospitals
  and stations too, but nobody looks for their picture.
- The picture is the one that Wikidata names. Only free licenses that allow changes count, and the app names the author.
- Wikidata also says which entries aren't about the place that names them, and those get no article either.

In ~/wayfinder-data (data.py), pictures.sqlite keeps the pictures and what Wikidata said, and qrank.csv.gz the ranks. All
are fetched again after a while.

    pipeline/pictures.py rome/places.sqlite milan/places.sqlite   gets those of maps ahead: first the pictures of them all
"""
import argparse
import collections
import contextlib
import datetime
import fcntl
import functools
import gzip
import html
import http.client
import io
import json
import math
import os
import re
import sqlite3
import time
import urllib.error
import urllib.parse
import urllib.request

import articles
import data
from articles import AGENT, Failed
from data import ROOT

SOURCE = "https://qrank.toolforge.org/download/qrank.csv.gz"
COMMONS = "https://commons.wikimedia.org/w/api.php"
OLD = 30  # Days after which the ranks are fetched again
AGAIN = 180  # The same for an entry and its picture
PACE = 0.5  # Seconds from one request to Commons to the next. Robots that name a contact may ask 200 times a minute, and others 10 times
PART = 0.1  # Of the sights, and of the towns
LEAST_SIGHTS, LEAST_TOWNS = 50, 20  # In a map, as far as it has them
SIZE = 800  # Pixels at most, on the longer side
THUMB, LESS_WIDE = 960, 500  # Commons makes pictures in a few widths, and this is the next one. And the one for files that aren't as wide
QUALITY = 60
LONGEST = 120  # Letters in an author's name
GROUPS = {"sight", "nature", "culture"}  # Of kinds.json
MORE = {"cemetery", "place:square", "place:locality", "place:island", "place:islet"}
LESS = {"library", "nightclub", "playground", "picnic", "swimming"}
TOWNS = {"place:city", "place:town", "place:village", "place:hamlet", "place:isolated_dwelling", "place:borough", "place:suburb", "place:quarter", "place:neighbourhood"}
NO_TOWNS = {"street", "memorial", "town_hall", "building"}  # Via Arona sometimes has the entry of the town of Arona
OFFICES = {"building", "landmark"}  # What often is a company's office
SHORT = 12  # Properties of an entry in Wikidata
FREE = re.compile(r"cc0|cc[ -]by(?:[ -]sa)?[ -]\d|public domain|pd\b|no restrictions|attribution$", re.I)

DOUBTFUL = {"Stadio \"Gino Cannarsa\" dall'alto.jpg"}  # Looks like a satellite map, whatever its page says about the license


# What is popular

def ranks(path=None, today=None):
    """The path of the ranks, which are new enough."""
    path = path or data.at("qrank.csv.gz")
    today = today or datetime.date.today()
    if not os.path.exists(path) or (today - datetime.date.fromtimestamp(os.path.getmtime(path))).days > OLD:
        print("  downloading QRank", flush=True)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        part = f"{path}.{os.getpid()}.part"  # Several maps may be built at once
        try:
            with urllib.request.urlopen(urllib.request.Request(SOURCE, headers={"User-Agent": AGENT}), timeout=300) as a, open(part, "wb") as b:
                for piece in iter(lambda: a.read(1 << 20), b""):
                    b.write(piece)
            os.replace(part, path)
        except OSError as e:
            if not os.path.exists(path):
                raise
            print(f"  LOOK: QRank can't be reached, so the old file is used. {e}", flush=True)
    return path


def read_ranks(ids, path):
    """How often people read about each entry in Wikidata. The file has lines such as Q99309,2298387."""
    out = {}
    with gzip.open(path, "rt") as lines:
        for line in lines:
            id, _, views = line.partition(",")
            if id in ids:
                out[id] = int(views)
    return out


def places_of(path):
    """The kind of the place that each entry is about."""
    db = sqlite3.connect(path)
    with contextlib.closing(db):
        return {id: kind for id, kind in db.execute("SELECT a.wikidata, p.kind FROM article a JOIN place p ON p.id=a.place") if re.fullmatch(r"Q\d+", id)}


@functools.cache
def groups():
    with open(os.path.join(ROOT, "Kit/Sources/WayfinderKit/Resources/kinds.json")) as f:
        return {k["id"]: k["group"] for k in json.load(f)}


def group_of(kind):
    return groups().get(kind)


def is_sight(kind):
    return kind in MORE or group_of(kind) in GROUPS and kind not in LESS


def popular(kinds, views):
    """The entries that get a picture, most read first."""
    order = sorted((id for id in kinds if views.get(id)), key=lambda id: (-views[id], id))
    sights = [id for id in order if is_sight(kinds[id])]
    towns = [id for id in order if kinds[id] in TOWNS]
    best = {id for some, least in ((sights, LEAST_SIGHTS), (towns, LEAST_TOWNS)) for id in some[:max(least, math.ceil(PART * len(some)))]}
    return [id for id in order if id in best]


# Wikidata

def is_about(kind, claims):
    """Whether an entry is about a place of this kind. Rue Molière has the writer's entry, and a clothes shop its company's.
    `claims` has the properties that Wikidata knows of it, and what it is, such as P31=Q5 for a person."""
    if kind in NO_TOWNS and "P1082" in claims:  # Population
        return False
    if {"P569", "P225", "P31=Q5", "P31=Q4167410"} & claims:  # Born, a species, a person, a page that lists what a name means
        return False
    if "P625" in claims:  # Coordinates
        return True
    there = {"P131", "P276"} & claims  # Region, location
    if (kind in OFFICES or group_of(kind) in {"shop", "food", "service", "transport"}) and not there and {"P452", "P1454", "P159"} & claims:  # Industry, legal form, head office
        return False
    if kind == "memorial" and "P576" in claims:  # Something that ended, and has a memorial
        return False
    if there or "P17" in claims:  # Country
        return True
    # Nobody has filled in much about a small theater yet. But the sun's entry is long, and has no country
    return "P279" not in claims and len(claims) < SHORT  # Kind of something, such as water towers in general


def picture_of(claims):
    """The name of its file in Commons."""
    found = [c for c in claims.get("P18", []) if c.get("rank") != "deprecated" and c["mainsnak"].get("datavalue")]
    return max(found, key=lambda c: c.get("rank") == "preferred")["mainsnak"]["datavalue"]["value"] if found else ""  # The first of the best


@contextlib.contextmanager
def store(path=None):
    """What the computer keeps."""
    path = path or data.at("pictures.sqlite")
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with contextlib.closing(sqlite3.connect(path, timeout=600)) as db:
        db.executescript("""CREATE TABLE IF NOT EXISTS entry(wikidata TEXT PRIMARY KEY, day TEXT, claims TEXT, file TEXT);
            CREATE TABLE IF NOT EXISTS picture(wikidata TEXT PRIMARY KEY, day TEXT, file TEXT, data BLOB, author TEXT, license TEXT, license_url TEXT, page TEXT);""")
        yield db


@contextlib.contextmanager
def turn(path):
    """Waits until no other map asks. Wikimedia makes everyone wait when several do."""
    with open(path + ".lock", "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


def look_up(db, ids, today, ask=articles.wikidata):
    """Gets what Wikidata knows about these entries, if it isn't there or is old."""
    since = (today - datetime.timedelta(days=AGAIN)).isoformat()
    new = sorted(set(ids) - {id for id, in db.execute("SELECT wikidata FROM entry WHERE day>?", (since,))})
    for i in range(0, len(new), 50):
        for key, entry in ask({"ids": "|".join(new[i:i + 50]), "props": "claims"}).items():
            claims = entry.get("claims") or {}
            kinds = ["P31=" + c["mainsnak"]["datavalue"]["value"]["id"] for c in claims.get("P31", []) if c["mainsnak"].get("datavalue")]
            db.execute("INSERT OR REPLACE INTO entry VALUES(?,?,?,?)", (entry.get("redirects", {}).get("from", key), today.isoformat(), " ".join([*claims, *kinds]), picture_of(claims)))
        db.commit()


# Wikimedia Commons

last = 0  # When Commons was asked
got = collections.Counter()  # Its answers, by what was asked for


def load(url, timeout=120):
    global last
    what = "details" if url.startswith(COMMONS) else "small version" if "/thumb/" in url else "original"
    for wait in (15, 60, 120, 300, 600, None):
        error = None
        time.sleep(max(0, last + PACE - time.time()))
        last = time.time()
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": AGENT}), timeout=timeout) as r:
                data = r.read()
                got[what] += 1
                return data
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            if e.code not in (429, 500, 502, 503, 504) or wait is None:
                raise Failed(e.code, f"Wikimedia Commons answers {e.code}") from None
            error = e
        except (OSError, http.client.HTTPException) as e:
            if wait is None:
                raise Failed(0, f"Wikimedia Commons can't be reached: {type(e).__name__}") from None
        articles.pause(wait, error, f"Commons ({what}, after {', '.join(f'{n} {x}' for x, n in got.items()) or 'nothing'})")


def plain(text):
    """A text without HTML."""
    text = re.sub(r"<(\w+)[^>]*display: ?none[^>]*>.*?</\1>", " ", text or "", flags=re.S)  # Commons says "Unknown author" twice, once hidden
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]*>", " ", text))).strip()


def author_of(about):
    """Who made a file, as its page in Commons says it. Empty when nobody is named."""
    author = plain(about.get("Attribution")) or plain(about.get("Artist"))
    author = re.sub(r"^No machine-readable author provided\. (.*?)(?:~\w+)? assumed.*", r"\1", author)
    if re.match(r"(?:unknown|anonymous)\b", author, re.I):
        return ""
    author = re.sub(r" ?\( ?talk ?\)(?: \d\d:\d\d,.*)?", "", author)  # A signature
    if len(author) > LONGEST:  # "This photo was taken by … Feel free to use it, but", with a link to who it was
        links = re.findall(r"<a\b[^>]*[/=:](?:User|Creator|Utente|Benutzer|Utilisateur|Usuario):[^>]*>(.*?)</a>", about.get("Artist") or "", re.S)
        author = next((x for x in map(plain, links) if x), author)
    return author if len(author) <= LONGEST else author[:LONGEST - 1].rstrip() + "…"


def details(files, get=load, width=THUMB):
    """Each file's small version, page, author, license and the day when it last changed. Without a free license, a file is left out."""
    out = {}
    files = sorted(files)
    for i in range(0, len(files), 50):
        params = {"action": "query", "format": "json", "formatversion": 2, "prop": "imageinfo", "iiprop": "url|timestamp|extmetadata", "iiurlwidth": width,
                  "iiextmetadatafilter": "Artist|Attribution|LicenseShortName|LicenseUrl", "titles": "|".join("File:" + f for f in files[i:i + 50])}
        names, pages, more = {}, [], {}
        while more is not None:  # An answer can come in several parts
            answer = json.loads(get(COMMONS + "?" + urllib.parse.urlencode({**params, **more})) or "{}")
            if "query" not in answer:
                raise Failed(0, "Wikimedia Commons answers something else")
            names |= {x["to"]: x["from"] for x in answer["query"].get("normalized", [])}
            pages += answer["query"]["pages"]
            more = answer.get("continue")
        for page in pages:
            info = (page.get("imageinfo") or [{}])[0]
            about = {k: v.get("value") for k, v in info.get("extmetadata", {}).items()}
            license = plain(about.get("LicenseShortName"))
            author, name = author_of(about), page["title"][5:].replace("_", " ")
            # These licenses ask for the author's name. An SVG or a GIF is a map, a drawing or a logo
            if info.get("thumburl") and FREE.match(license) and (author or not re.match(r"cc[ -]by|attribution", license, re.I)) \
                    and not name.lower().endswith((".svg", ".gif")) and name not in DOUBTFUL:
                url = about.get("LicenseUrl") or ""
                out[names.get(page["title"], page["title"])[5:].replace("_", " ")] = {
                    "url": info["thumburl"], "page": info["descriptionurl"], "author": author or "unknown author",
                    "license": license, "license_url": "https:" + url if url.startswith("//") else url, "day": info.get("timestamp", "9")[:10]}
    # A file that isn't as wide has no such version, and Commons names the file itself. It soon refuses to send many of those
    if narrow := [f for f, info in out.items() if "/thumb/" not in info["url"]] if width == THUMB else []:
        out |= details(narrow, get, LESS_WIDE)
    return out


def small(data):
    """The picture as the map has it, upright and in WebP. Empty when it can't be read."""
    from PIL import Image, ImageOps, UnidentifiedImageError
    try:
        p = Image.open(io.BytesIO(data))
    except UnidentifiedImageError:
        return b""
    with p:
        p = ImageOps.exif_transpose(p).convert("RGB")
        p.thumbnail((SIZE, SIZE), Image.LANCZOS)
        out = io.BytesIO()
        p.save(out, "WEBP", quality=QUALITY, method=6)
        return out.getvalue()


def fetch(db, files, today, load=load):
    """Gets the pictures of these entries that aren't there. Of an old one, it gets the author and license again, and the picture
    only when it changed."""
    since = (today - datetime.timedelta(days=AGAIN)).isoformat()
    there = {(id, file): (day, has) for id, file, day, has in db.execute("SELECT wikidata, file, day, length(data)>0 FROM picture")}
    new = {id: file for id, file in files.items() if there.get((id, file), ("",))[0] <= since}
    known = details(set(new.values()), load) if new else {}
    for id, file in new.items():
        info = known.get(file.replace("_", " "))
        day, has = there.get((id, file), ("", False))
        if info and has and info["day"] < day:
            data = db.execute("SELECT data FROM picture WHERE wikidata=?", (id,)).fetchone()[0]
        else:
            data = small(load(info["url"]) or b"") if info else b""
        # One without a free license is there too, so that it isn't asked for again
        row = (data, info["author"], info["license"], info["license_url"], info["page"]) if data else (b"", "", "", "", "")
        db.execute("INSERT OR REPLACE INTO picture VALUES(?,?,?,?,?,?,?,?)", (id, today.isoformat(), file, *row))
        db.commit()


def known(db, kinds):
    """What Wikidata said about these entries, and the file of each one's picture."""
    return {id: (set(claims.split()), file) for id, claims, file in db.execute("SELECT wikidata, claims, file FROM entry") if id in kinds}


def not_about(db, kinds):
    """The entries that aren't about their place."""
    return {id for id, (claims, _) in known(db, kinds).items() if claims and not is_about(kinds[id], claims)}


def get(places, path=None, today=None, ask=articles.wikidata, load=load, views=None, fetches=True, has=None, rest=True):
    """What a map gets: its pictures, {"Q99309": (data, author, license, license_url, page)}, and the entries that aren't about
    their place. Without a connection, or with `fetches` off, what is there. `has` are the entries with an article. Nobody is
    asked about others, because the app shows both on an article's page. Without `rest`, only what the pictures need is asked for."""
    path, today = path or data.at("pictures.sqlite"), today or datetime.date.today()
    kinds, pictures, best = places_of(places), {}, []
    has = kinds.keys() if has is None else has & kinds.keys()

    def the_best():
        wrong = not_about(db, kinds)
        return popular({id: kind for id, kind in kinds.items() if id not in wrong}, views)

    with store(path) as db:
        try:
            if views is None:
                views = read_ranks(kinds.keys(), ranks(today=today))
            best = the_best()
            if fetches:
                with turn(path):
                    # Wikidata takes longest, so it's first asked about the most read places only. An entry that isn't about its
                    # place makes room for the next one
                    asked = set()
                    while new := [id for id in best if id in has and id not in asked]:
                        asked.update(new)
                        look_up(db, new, today, ask)
                        best = the_best()
                    files = known(db, kinds)
                    fetch(db, {id: files[id][1] for id in best if id in has and id in files and files[id][1]}, today, load)
                    if rest:
                        look_up(db, has - asked, today, ask)
        except (OSError, EOFError, ValueError, Failed) as e:
            print(f"  LOOK: some pictures are missing or old. {e}", flush=True)
        wrong = not_about(db, kinds)
        for id in best:
            row = db.execute("SELECT data, author, license, license_url, page FROM picture WHERE wikidata=?", (id,)).fetchone()
            if row and row[0]:
                pictures[id] = row
    return pictures, wrong


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("places", nargs="+", help="the maps' places.sqlite")
    a = p.parse_args()
    with articles.Store() as store:
        has = {id for id, in store.db.execute("SELECT DISTINCT wikidata FROM article")}
    views = read_ranks(set().union(*map(places_of, a.places)), ranks())  # Once, because it takes seconds
    for rest in (False, True):
        for i, path in enumerate(a.places, 1):
            began, waited = time.time(), articles.waited.total()
            found, _ = get(path, views=views, has=has, rest=rest)
            print(f"{i} of {len(a.places)}: {len(found):,} pictures in {path}{', and all entries looked up' if rest else ''}, after {(time.time() - began) / 60:.0f} minutes, "
                  f"{(articles.waited.total() - waited) / 60:.0f} of them waiting", flush=True)


if __name__ == "__main__":
    main()
