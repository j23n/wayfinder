#!/usr/bin/env python3
"""Collects everyone's reviews of places into one file, which the app downloads.

    pipeline/reviews.py reviews.json.gz                        everyone's reviews
    pipeline/reviews.py reviews.json.gz --old before.json.gz   keeps what is in before.json.gz where nobody answers

They come from two places. Those of cartes.app are records in their authors' AT Protocol accounts, app.cartes.comment,
which name their place by its ID on OpenStreetMap. No public index finds them by it, so this asks a relay which accounts
have reviews, and then each account's server for them. Those of Mangrove (mangrove.reviews) come from the file that it
publishes every night. With all reviews in one file, the app never has to tell anyone which place a person looks at. A
review that its author deleted is gone from the next file.

.github/workflows/reviews.yml runs it once a day. It needs only Python.
"""
import argparse
import collections
import concurrent.futures
import datetime
import gzip
import json
import re
import sys
import urllib.error
import urllib.request
from urllib.parse import unquote, urlencode, urlsplit

COLLECTION = "app.cartes.comment"
RELAY = "https://bsky.network"
# Finds an account's server, and its handle if both sides agree on it
RESOLVER = "https://slingshot.microcosm.blue"
LONGEST = 3000  # A review's text, as in Review.swift
PAGES = 20  # Of 100 reviews each, for one account

MANGROVE = "https://api.mangrove.reviews/dump"
PICTURES = "https://files.mangrove.reviews/"
# Mangrove's own is CC BY 4.0, unless a review says otherwise
LICENSES = {"CC-BY-SA-4.0": "CC BY-SA 4.0", "CC-BY-SA-3.0": "CC BY-SA 3.0"}
ID = 12  # Characters of a review's signature, which are enough to tell them apart


class Gone(Exception):
    """The account isn't there any more, or doesn't want to be seen."""


def get(base, method, **items):
    request = urllib.request.Request(f"{base}/xrpc/{method}?{urlencode(items)}", headers={"Accept": "application/json", "User-Agent": "wayfinder-reviews"})
    for is_last in (False, True):
        try:
            with urllib.request.urlopen(request, timeout=20) as answer:
                return json.loads(answer.read(20_000_000))
        except urllib.error.HTTPError as error:
            if error.code in (400, 404, 410):
                raise Gone from error
            if is_last:
                raise
        except (OSError, ValueError):
            if is_last:
                raise


def pages(base, method, key, limit, most, **items):
    cursor = None
    for _ in range(most):
        page = get(base, method, limit=limit, **items, **({"cursor": cursor} if cursor else {}))
        yield from page.get(key) or []
        cursor = page.get("cursor")
        if not cursor:
            return


def pictures(uri, server, record):
    """Where a record's pictures are. They are in the author's account too."""
    images = (record.get("embed") or {}).get("images") or []
    found = [((image.get("image") or {}).get("ref") or {}).get("$link") for image in images]
    did = uri.split("/")[2]
    return [f"{server}/xrpc/com.atproto.sync.getBlob?{urlencode({'did': did, 'cid': cid})}" for cid in found if isinstance(cid, str) and cid.isalnum()][:10]


def review(uri, handle, server, record):
    """A review as the app reads it. Anyone could have written the record, so None if it isn't one."""
    if not isinstance(record, dict) or record.get("$type") != COLLECTION:
        return None
    place, text, date = (record.get(key) for key in ("osmCode", "text", "createdAt"))
    if not all(isinstance(value, str) for value in (place, text, date)) or not re.fullmatch(r"[nwr][0-9]{1,15}", place) or not text.strip():
        return None
    try:
        when = datetime.datetime.fromisoformat(date.replace("Z", "+00:00"))
        when = when if when.tzinfo else when.replace(tzinfo=datetime.timezone.utc)
        date = min(when, datetime.datetime.now(datetime.timezone.utc)).astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    except (ValueError, OverflowError):
        return None
    try:
        images = pictures(uri, server, record)
    except (AttributeError, TypeError):
        images = []
    return {"id": uri, "handle": handle, "place": place, "text": text.strip()[:LONGEST], "date": date, **({"pictures": images} if images else {})}


def account(did):
    """One account's reviews, newest first."""
    who = get(RESOLVER, "blue.microcosm.identity.resolveMiniDoc", identifier=did)
    server = who["pds"].rstrip("/")
    if urlsplit(server).scheme != "https":
        raise Gone
    handle = who.get("handle") or ""
    handle = did if handle in ("", "handle.invalid") else handle
    out, seen = [], set()
    for one in pages(server, "com.atproto.repo.listRecords", "records", 100, PAGES, repo=did, collection=COLLECTION):
        found = review(one.get("uri", ""), handle, server, one.get("value"))
        # Some were sent several times
        if found and found["id"].startswith(f"at://{did}/{COLLECTION}/") and (found["place"], found["text"]) not in seen:
            seen.add((found["place"], found["text"]))
            out.append(found)
    return out


def mangrove_review(first, last):
    """A review of Mangrove as the app reads it, from what was signed at first and the last correction of it. Anyone could
    have written it, so None if it isn't one of a place, or if a program wrote it."""
    sub, now = first["payload"]["sub"], last["payload"]
    about = now.get("metadata") or {}
    place = re.fullmatch(r"geo:(-?[0-9.]+),(-?[0-9.]+)\?q=([^&]*)(?:&u=([0-9.]+))?", sub)
    if not place or str(about.get("is_generated")).lower() == "true":
        return None
    out = {"id": first["signature"][:ID], "at": [round(float(place[1]), 5), round(float(place[2]), 5)], "name": unquote(place[3]).strip(), "within": round(float(place[4] or 30))}
    osm = re.match(r"(node|way|relation)/([0-9]{1,15})\b", str(about.get("osm_id")))
    if osm:
        out["place"] = osm[1][0] + osm[2]
    if isinstance(now.get("rating"), int):
        out["stars"] = 1 + round(max(0, min(100, now["rating"])) / 25)
    if str(now.get("opinion") or "").strip():
        out["text"] = now["opinion"].strip()[:LONGEST]
    if not out["name"] or not {"stars", "text"} & out.keys():
        return None
    if str(about.get("nickname") or "").strip():
        out["handle"] = str(about["nickname"]).strip()[:60]
    images = [image["src"][len(PICTURES):] for image in now.get("images") or [] if str(image.get("src")).startswith(PICTURES)]
    if images:
        out["pictures"] = [one for one in images if re.fullmatch(r"[\w-]{43}", one)]
    license = now.get("license") or about.get("license")
    if license in LICENSES:
        out["license"] = LICENSES[license]
    elif license not in (None, "CC-BY-4.0"):
        return None
    out["date"] = datetime.datetime.fromtimestamp(first["payload"]["iat"], datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return out


def mangrove():
    """Everyone's reviews of places on Mangrove."""
    request = urllib.request.Request(MANGROVE, headers={"Accept": "application/json", "User-Agent": "wayfinder-reviews"})
    with urllib.request.urlopen(request, timeout=120) as answer:
        every = json.load(answer)["reviews"]
    places, last, before = {}, {}, {}
    for one in sorted(every, key=lambda one: one["payload"]["iat"]):
        action, sub = one["payload"].get("action"), one["payload"].get("sub", "")
        if not action and sub.startswith("geo:"):
            places[one["signature"]] = last[one["signature"]] = one
        elif action in ("edit", "delete") and sub.startswith("urn:maresi:"):
            # A correction can be of an earlier correction
            first = before.get(sub[11:], sub[11:])
            before[one["signature"]] = first
            if first in places and places[first]["kid"] == one["kid"]:
                last[first] = one if action == "edit" else None
    out = []
    for signature, one in places.items():
        try:
            found = last[signature] and mangrove_review(one, last[signature])
        except (AttributeError, KeyError, TypeError, ValueError, OverflowError):
            found = None
        if found:
            out.append(found)
    return sorted(out, key=lambda one: (one["date"], one["id"]), reverse=True)


def collect(old):
    before = collections.defaultdict(list)
    for one in old:
        before[one["id"].split("/")[2]].append(one)
    dids = [one["did"] for one in pages(RELAY, "com.atproto.sync.listReposByCollection", "repos", 1000, 100, collection=COLLECTION)]
    out, silent = [], []
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        for did, job in [(did, pool.submit(account, did)) for did in dids]:
            try:
                out += job.result()
            except Gone:
                pass
            except Exception as error:  # Whatever a server sends, the other accounts go on
                print(f"{did}: {type(error).__name__}", file=sys.stderr)
                silent.append(did)
                out += before[did]
    print(f"{len(out)} reviews from {len(dids)} accounts, {len(silent)} of which didn't answer")
    if not dids or len(silent) * 2 > len(dids):
        sys.exit("Too few accounts answered, so nothing was written.")
    return sorted(out, key=lambda one: (one["date"], one["id"]), reverse=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("file")
    parser.add_argument("--old")
    args = parser.parse_args()
    old = {}
    if args.old:
        with gzip.open(args.old, "rt", encoding="utf-8") as file:
            old = json.load(file)
    reviews = collect(old.get("reviews", []))
    try:
        others = mangrove()
    except (OSError, ValueError, KeyError) as error:
        print(f"Mangrove: {type(error).__name__}", file=sys.stderr)
        others = []
    before = old.get("mangrove", [])
    if len(others) * 2 < len(before):
        others = before
    if not others:
        sys.exit("Mangrove has no reviews, so nothing was written.")
    print(f"{len(others)} reviews from Mangrove, {sum('pictures' in one for one in others)} with pictures")
    text = json.dumps({"format": 2, "license": "ODbL 1.0, and CC BY 4.0 for Mangrove's", "reviews": reviews, "mangrove": others}, ensure_ascii=False, separators=(",", ":"))
    with open(args.file, "wb") as file:
        # Without the time, so the same reviews make the same file
        file.write(gzip.compress(text.encode(), 9, mtime=0))


if __name__ == "__main__":
    main()
