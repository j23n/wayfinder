#!/usr/bin/env python3
"""Collects everyone's reviews of places into one file, which the app downloads.

    pipeline/reviews.py reviews.json                   everyone's reviews, from their accounts
    pipeline/reviews.py reviews.json --old before.json   keeps what is in before.json for accounts that don't answer

Reviews are records in their authors' AT Protocol accounts, in the format of cartes.app, app.cartes.comment. They name
their place by its ID on OpenStreetMap, and no public index finds them by it. So this asks a relay which accounts have
reviews, and then each account's server for them. With all reviews in one file, the app never has to tell anyone which
place a person looks at. A review that its author deleted is gone from the next file.

.github/workflows/reviews.yml runs it once a day. It needs only Python.
"""
import argparse
import collections
import concurrent.futures
import datetime
import json
import re
import sys
import urllib.error
import urllib.request
from urllib.parse import urlencode, urlsplit

COLLECTION = "app.cartes.comment"
RELAY = "https://bsky.network"
# Finds an account's server, and its handle if both sides agree on it
RESOLVER = "https://slingshot.microcosm.blue"
LONGEST = 3000  # A review's text, as in Review.swift
PAGES = 20  # Of 100 reviews each, for one account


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


def review(uri, handle, record):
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
    return {"id": uri, "handle": handle, "place": place, "text": text.strip()[:LONGEST], "date": date}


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
        found = review(one.get("uri", ""), handle, one.get("value"))
        # Some were sent several times
        if found and found["id"].startswith(f"at://{did}/{COLLECTION}/") and (found["place"], found["text"]) not in seen:
            seen.add((found["place"], found["text"]))
            out.append(found)
    return out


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
    old = []
    if args.old:
        with open(args.old, encoding="utf-8") as file:
            old = json.load(file)["reviews"]
    reviews = collect(old)
    with open(args.file, "w", encoding="utf-8") as file:
        json.dump({"format": 1, "license": "ODbL 1.0", "reviews": reviews}, file, ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    main()
