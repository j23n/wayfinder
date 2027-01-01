#!/usr/bin/env python3
"""Gets the Wikipedia articles about places, and puts each map's into its articles.sqlite.

    pipeline/articles.py italy.osm.pbf --country Italy   gets the articles about everything in an OpenStreetMap file
    pipeline/build.py rome --only articles               gets those of one map, and builds its file

The articles come from Wikimedia Enterprise (https://enterprise.wikimedia.com), as structured contents: sections,
paragraphs and lists instead of a page's code. A free account is enough. Its name and password are in the Mac's
Keychain: `security add-generic-password -s wikimedia-enterprise -a <name> -w` asks for the password.

articles.sqlite in ~/wayfinder-data (data.py) keeps every article that a map has asked for. After 30 days it's fetched
again. A few articles come one by one, of which the account has 50,000 a month. For more, `refresh` reads a snapshot of the whole Wikipedia in that
language as it downloads it, and keeps only the wanted ones. It never stores the snapshot, which has up to 40 GB.

A map has the text of its places' articles, without tables, notes, references and pictures.
"""
import argparse
import base64
import collections
import concurrent.futures
import contextlib
import datetime
import gzip
import http.client
import io
import json
import os
import re
import sqlite3
import subprocess
import sys
import tarfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

import data

HERE = os.path.dirname(os.path.abspath(__file__))
OLD = 30  # Days after which an article is fetched again
MANY = 10_000  # Entries in Wikidata. Up to that, their articles come one by one. About one in four has one
SERVICE = "wikimedia-enterprise"  # In the Keychain
API = "https://api.enterprise.wikimedia.com/v2/"
LOGIN = "https://auth.enterprise.wikimedia.com/v1/login"
WIKIDATA = "https://www.wikidata.org/w/api.php"
AGENT = "OfflineMapBuilder/1.0 (https://github.com/j23n/wayfinder) Python-urllib"  # Wikimedia asks robots for a contact
# The languages of each country's Wikipedias. Every map has English too, for everybody else
LANGUAGES = {"Austria": ["de"], "France": ["fr"], "Germany": ["de"], "Italy": ["it"], "Switzerland": ["de", "fr", "it"]}
# Sections that only list other pages, or books. Those with web links or book numbers `is_sources` finds in any language
SKIP = {name.lower() for name in (
    "References", "Notes", "Notes and references", "References and notes", "Footnotes", "Citations", "Sources", "Works cited", "Bibliography", "Further reading", "External links", "See also", "Gallery", "Links", "References and sources", "Sources and references", "Reference books", "Selected literature",
    "Note", "Bibliografia", "Voci correlate", "Altri progetti", "Collegamenti esterni", "Riferimenti", "Fonti", "Annotazioni", "Esplicative", "Bibliografiche", "Galleria d'immagini", "Galleria fotografica",
    "Notes et références", "Références", "Voir aussi", "Annexes", "Bibliographie", "Articles connexes", "Liens externes", "Lien externe", "Pour approfondir", "Galerie", "Galerie de photos",
    "Publication originale", "Liens internes", "Références externes", "Source, notes et références", "Sources, notes et références", "Sources et références", "Notes, sources et références",
    "Einzelnachweise", "Weblinks", "Literatur", "Siehe auch", "Anmerkungen", "Quellen", "Fußnoten", "Belege", "Bilder", "Galerie", "Bildergalerie",
    "Referencias", "Véase también", "Enlaces externos", "Notas", "Bibliografía", "Referências", "Ver também", "Ligações externas", "Zie ook", "Externe links", "Referenties", "Bronnen")}


# Wikimedia

class Failed(Exception):
    """Wikimedia said no, in a way that trying again won't change."""

    def __init__(self, status, text):
        super().__init__(text)
        self.status = status


class Account:
    """A signed-in Wikimedia Enterprise account. Nothing here prints or stores the password."""

    def __init__(self, open_url=urllib.request.urlopen):
        self.open, self.token, self.until, self.lock = open_url, None, 0, threading.Lock()

    @staticmethod
    def secret():
        """The account's name and password, or None when the Keychain has none."""
        try:
            found = subprocess.run(["security", "find-generic-password", "-s", SERVICE, "-g"], capture_output=True, text=True, check=True)
        except (OSError, subprocess.CalledProcessError):
            return None

        def read(start, text):
            """`security` gives a value as "text", or as 0x and hexadecimal digits when it has more than plain letters."""
            m = re.search(rf'^\s*{start}(?:0x([0-9A-F]+)\b.*|"(.*)")$', text, re.M)
            # A name or a password that was pasted can bring spaces or a new line
            return (bytes.fromhex(m[1]).decode(errors="replace") if m[1] else m[2]).strip() if m else ""

        name, password = read('"acct"<blob>=', found.stdout), read("password: ", found.stderr)
        return (name.lower(), password) if name and password else None

    def bearer(self):
        with self.lock:
            if time.time() > self.until:
                found = self.secret()
                if not found:
                    raise Failed(401, f"the Keychain has no account called {SERVICE}, or doesn't give it")
                if re.fullmatch(r"eyJ[\w-]+\.[\w-]+\.[\w-]+", found[1]):
                    # An access token from Wikimedia's page instead of the password. It works too, for a day
                    part = found[1].split(".")[1]
                    self.until = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))).get("exp", 0) - 60
                    if time.time() > self.until:
                        raise Failed(401, "the Keychain has an access token, which is only good for a day and has expired. Save the account's password instead")
                    self.token = found[1]
                    return self.token
                why = ""
                body = json.dumps(dict(zip(("username", "password"), found))).encode()
                try:
                    with self.open(urllib.request.Request(LOGIN, body, {"Content-Type": "application/json", "User-Agent": AGENT}), timeout=60) as r:
                        self.token = json.load(r)["access_token"]
                except urllib.error.HTTPError as e:
                    with contextlib.suppress(ValueError, AttributeError, OSError):
                        why = str(json.loads(e.read()).get("message") or "")[:200]
                    hint = ". The name in the Keychain is an email address, and it takes the username" if "@" in found[0] else ""
                    raise Failed(e.code, f"Wikimedia Enterprise doesn't take the account: {e.code} {why.replace(found[1], '…')}".rstrip() + hint) from None
                self.until = time.time() + 20 * 3600  # It's good for a day
            return self.token

    def ask(self, path, body=None):
        """The answer in JSON."""
        for wait in (2, 10, 60, None):
            headers = {"Authorization": "Bearer " + self.bearer(), "User-Agent": AGENT, "Accept-Encoding": "gzip", "Content-Type": "application/json"}
            try:
                with self.open(urllib.request.Request(API + path, json.dumps(body).encode() if body is not None else None, headers), timeout=120) as r:
                    data = r.read()
                    return json.loads(gzip.decompress(data) if data[:2] == b"\x1f\x8b" else data)
            except urllib.error.HTTPError as e:
                if e.code not in (429, 500, 502, 503, 504) or wait is None:
                    raise Failed(e.code, f"Wikimedia Enterprise answers {e.code} to {path.split('/')[0]}") from None
            except (urllib.error.URLError, OSError, http.client.HTTPException) as e:
                if wait is None:
                    raise Failed(0, f"Wikimedia Enterprise can't be reached: {type(e).__name__}") from None
            time.sleep(wait)

    def one(self, lang, title):
        """One article, or None when Wikipedia has none with this name."""
        try:
            found = self.ask("structured-contents/" + urllib.parse.quote(title.replace(" ", "_"), safe=""), {"filters": [{"field": "is_part_of.identifier", "value": lang + "wiki"}]})
        except Failed as e:
            if e.status == 404:
                return None
            raise
        return found[0] if found else None

    def snapshot(self, lang):
        return Download(self, f"snapshots/structured-contents/{lang}wiki_namespace_0/download")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


class Download(io.RawIOBase):
    """Reads a file from start to end, and goes on where it was when the connection breaks."""

    def __init__(self, account, path):
        self.account, self.path, self.at, self.size, self.tag, self.answer = account, path, 0, None, None, None

    def address(self):
        """A signed one, good for a minute. The account's token isn't for that server."""
        headers = {"Authorization": "Bearer " + self.account.bearer(), "User-Agent": AGENT}
        try:
            urllib.request.build_opener(NoRedirect).open(urllib.request.Request(API + self.path, headers=headers), timeout=120).close()
        except urllib.error.HTTPError as e:
            if e.code in (301, 302, 303, 307, 308):
                return e.headers["Location"]
            if e.code in (401, 403, 404, 429):
                raise Failed(e.code, f"Wikimedia Enterprise answers {e.code} to a snapshot") from None
            raise
        raise Failed(0, "Wikimedia Enterprise gave no address for a snapshot")

    def connect(self):
        r = urllib.request.urlopen(urllib.request.Request(self.address(), headers={"Range": f"bytes={self.at}-", "User-Agent": AGENT}), timeout=120)
        tag, whole = r.headers.get("ETag"), r.headers.get("Content-Range", "").rpartition("/")[2]
        if self.at and (r.status != 206 or tag != self.tag):
            raise Failed(0, "the snapshot changed while it was being read. Run it again")
        self.tag, self.size, self.answer = tag, int(whole) if whole.isdigit() else int(r.headers["Content-Length"]) + self.at, r

    def readable(self):
        return True

    def readinto(self, into):
        for wait in (1, 5, 30, 120, 300, None):
            try:
                if self.size is not None and self.at >= self.size:
                    return 0
                if not self.answer:
                    self.connect()
                n = self.answer.readinto(into)
                if n:
                    self.at += n
                    return n
                self.answer = None  # It ended too soon
            except (OSError, http.client.HTTPException) as e:
                self.answer = None
                if wait is None:
                    raise Failed(0, f"the snapshot's download broke off: {type(e).__name__}") from None
            time.sleep(wait or 0)
        raise Failed(0, "the snapshot's download broke off")


ENTRY = re.compile(rb'"main_entity":\s*\{[^{}]*?"identifier":\s*"(Q\d+)"')


def read_all(file, ids):
    """The articles about these entries in a snapshot, a .tar.gz with one article in JSON on each line."""
    seen = known = 0
    with tarfile.open(fileobj=io.BufferedReader(file, 1 << 20), mode="r|gz") as t:
        for part in t:
            if part.isfile():
                for line in t.extractfile(part):
                    entry = ENTRY.search(line)  # A lot faster than reading all of the line
                    seen, known = seen + 1, known + bool(entry)
                    if entry and entry[1].decode() in ids:
                        yield entry[1].decode(), json.loads(line)
                    if seen == 10_000 and not known:
                        break
    if seen and not known:
        raise Failed(0, "the snapshot's articles name no entry in Wikidata, so its format changed")


waited = collections.Counter()  # Seconds, by who made us wait


def pause(wait, error=None, who="Wikidata"):
    """Waits as long as the server that refused says, or else `wait` seconds."""
    said = error.headers.get("Retry-After", "") if isinstance(error, urllib.error.HTTPError) and error.headers else ""
    wait = int(said) + 1 if said.isdigit() else wait
    print(f"  {datetime.datetime.now():%H:%M:%S} waiting {wait} seconds for {who}{f', which asked for {said}' if said else ''}: {error or 'too busy'}", flush=True)
    waited[who] += wait
    time.sleep(wait)


def wikidata(params, open_url=urllib.request.urlopen):
    url = WIKIDATA + "?" + urllib.parse.urlencode({"action": "wbgetentities", "props": "sitelinks", "format": "json", **params})
    for wait in (2, 10, 60, 120, 300, None):  # It refuses some when several maps ask at once
        error = None
        try:
            with open_url(urllib.request.Request(url, headers={"User-Agent": AGENT}), timeout=60) as r:
                answer = json.load(r)
            if "error" not in answer:
                return answer["entities"]
            if answer["error"].get("code") == "no-such-entity":  # One that is gone spoils all, and is named
                rest = [x for x in params.get("ids", "").split("|") if x != answer["error"].get("id")]
                return wikidata({**params, "ids": "|".join(rest)}, open_url) if rest and len(rest) < len(params["ids"].split("|")) else {}
        except (OSError, http.client.HTTPException) as e:
            if wait is None:
                raise Failed(0, f"Wikidata can't be reached: {type(e).__name__}") from None
            error = e
        if wait is None:
            raise Failed(0, "Wikidata is too busy")
        pause(wait, error)


def titles_of(ids, langs, ask=wikidata):
    """The names of the entries' articles in each language: {"it": {"Q99309": "Pantheon (Roma)"}}. An entry that was joined
    with another one is under its old ID."""
    out = {lang: {} for lang in langs}
    ids = sorted(ids)
    pieces = [ids[i:i + 50] for i in range(0, len(ids), 50)]
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        for piece, found in zip(pieces, pool.map(lambda p: ask({"ids": "|".join(p), "sitefilter": "|".join(l + "wiki" for l in langs)}), pieces)):
            for key, entry in found.items():
                old = entry.get("redirects", {}).get("from", key)
                for lang in langs:
                    link = entry.get("sitelinks", {}).get(lang + "wiki")
                    if link and old in piece:
                        out[lang][old] = link["title"]
    return out


def wikipedia(lang, titles, open_url=urllib.request.urlopen):
    """The entries in Wikidata of up to 50 pages, also of those that were renamed. Not of a page that lists what a name means."""
    body = urllib.parse.urlencode({"action": "query", "prop": "pageprops", "ppprop": "wikibase_item|disambiguation", "redirects": 1, "format": "json", "formatversion": 2, "titles": "|".join(titles)}).encode()
    for wait in (2, 10, 60, 120, 300, None):
        error = None
        try:
            with open_url(urllib.request.Request(f"https://{lang}.wikipedia.org/w/api.php", body, {"User-Agent": AGENT}), timeout=60) as r:
                answer = json.load(r).get("query")
            if answer:
                break
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504):
                return {}  # There is no Wikipedia in this language
            if wait is None:
                raise Failed(e.code, f"Wikipedia answers {e.code}") from None
            error = e
        except ValueError:
            return {}
        except (OSError, http.client.HTTPException) as e:
            if wait is None:
                raise Failed(0, f"Wikipedia can't be reached: {type(e).__name__}") from None
        if wait is None:
            raise Failed(0, "Wikipedia is too busy")
        pause(wait, error)
    entries = {p["title"]: p["pageprops"]["wikibase_item"] for p in answer.get("pages", []) if "wikibase_item" in p.get("pageprops", {}) and "disambiguation" not in p["pageprops"]}
    # A page that leads to a section of another one is about something smaller
    moved = {x["from"]: x["to"] if "tofragment" not in x else None for x in [*answer.get("normalized", []), *answer.get("redirects", [])]}
    out = {}
    for title in titles:
        at = title
        for _ in range(3):  # Its spelling, then a redirect
            at = moved.get(at, at)
        if at in entries:
            out[title] = entries[at]
    return out


def ids_of(pages, save=lambda found, asked: None, find=wikipedia):
    """The entries of pages such as "it:Pantheon (Roma)". `save` gets each answer and what was asked for, so that a run that
    stops keeps them."""
    out, by_lang = {}, {}
    for page in sorted(pages):
        lang, _, title = page.partition(":")
        if re.fullmatch(r"[a-z]{2,}(?:-[a-z]+)*", lang) and title.strip() and not re.search(r"^//|[#|<>\[\]{}]", title):
            by_lang.setdefault(lang, []).append((page, title.replace("_", " ").strip()))
    for lang, some in by_lang.items():
        for i in range(0, len(some), 50):
            entries = find(lang, [title for _, title in some[i:i + 50]])
            found = {page: entries[title] for page, title in some[i:i + 50] if title in entries}
            save(found, [page for page, _ in some[i:i + 50]])
            out |= found
            if find is wikipedia:
                time.sleep(1)  # It refuses more
    return out


# The text

def target(url, lang):
    """The name of the article that a link goes to."""
    found = re.match(rf"(?:https?:)?//{lang}(?:\.m)?\.wikipedia\.org/wiki/([^?#]+)", url or "") or re.match(r"(?:\./|/wiki/)([^?#]+)", url or "")
    return urllib.parse.unquote(found[1]).replace("_", " ") if found else None


IPA = "ɐɑɒæɓʙβɔɕɖɗðəɘɚɛɜɞɟɡɢɠɣɤɥɦɧħɨɪɫɬɭɮʟɱɯɰŋɲɳɴɵøɸœɶɹɺɻɽɾʀʁʂʃʈʉʊʋʌʍʎʏʐʑʒʔʕθχˈˌːˑ̩̯̃"
# "French pronunciation: [aviɲɔ̃]", "locally [aviˈɲun]", "Italian: [boˈloɲɲa]". Roman inscriptions have square brackets too
SOUND = re.compile(rf"(?:(?:[A-Z][\w-]+ )?(?:local(?:ly)? )?(?:pronunciation|pronounced|IPA):? ?\[[^\]]*\]|(?:[A-Z][a-zé]+: ?|locally )?\[[^\]]*[{IPA}][^\]]*\])(?: ⓘ)?")
COORDINATES = re.compile(r"(?:Coordinates:?|[\d\s°′″'\".,;:/()NSEWO\ufeff−–-])+")


STUCK = re.compile(r"((?:[a-zà-ÿ]{2}|[)\]\d»”\"])[.!?])(?=[A-ZÀ-Ý][a-zà-ÿ]{2})")


def tidy(text, lang=""):
    """Without the marks of notes, and what a left out sound or a script leaves behind. Wikimedia puts a space around small
    letters and before a link."""
    text = re.sub(r"\[(?:\d+|[a-z]|N \d+|note \d+|A \d+|Anm\. \d+)\]", "", text or "")
    text = re.sub(r"\s+", " ", text)
    if lang == "fr":
        text = re.sub(r"(\d|\b[IVXL]+) (er|re|e|ère|nd|nde)\b", r"\1\2", text)  # 158 e brigade
        text = re.sub(r" \((?:en|de|it|es|nl|pt|ru|la|pl|cs|ca|sv|ja|zh|ar|he|oc|eu)\)", "", text)  # The link goes to another Wikipedia
    if lang in ("fr", "it"):
        text = re.sub(r"\b([cdjlmnst]|\w*qu|\w*ll|\w*un|quest|sant|aujourd)(['’]) (?=\w)", r"\1\2", text, flags=re.I)  # l' astronome, but un po' di
    text = re.sub(r"(\d (?:k|c|m|d|h)?m) ([23])\b", lambda m: m[1] + "²³"[int(m[2]) - 2], text)
    text = STUCK.sub(r"\1 ", text)  # opere d'arte.Sul lato
    text = re.sub(r"(?<![.,])(?:,,|,\.|\.\.)(?![.,])", lambda m: m[0][1], text)  # etc..
    text = SOUND.sub("", text)
    # Swiss towns have how people there say their names, and the sounds are missing: Biel [ ], Bieler Dialekt: [ ]
    text = re.sub(r"(?:(?<=\()|[,;])[^,;:()\[\]]{1,40}:\s*\[[\s,;]*\]", "", text)
    text = re.sub(r"\s*\[[\s,;]*\]", "", text)
    text = re.sub(r"\((?:pronounced|\s*[;,:]\s*)+", "(", text)
    text = re.sub(r"(?:\s*[;,:])+\s*\)", ")", text)
    text = re.sub(r"(?:\s*;)+(?=\s*;)", "", text)
    text = re.sub(r"\s*\(\s*\)", "", text)
    return re.sub(r" ([,.)])(?=\s|$)" if lang == "fr" else r" ([,.;:)])(?=\s|$)", r"\1", text).strip()


BOOK = re.compile(r"\b(?:ISBN|ISSN|OCLC|DOI|JSTOR)\b|https?://|\bdoi:", re.I)


# Articles about mountains have their books and hiking maps together, as "Literatur und Karten" or "Sources and maps"
BOOKS = re.compile(r"literature|(literatur[ae]?|quellen|sources|karten?|maps?) ?(und|and|&|/) ?(literatur[ae]?|quellen|sources|karten?|maps?)", re.I)
ELSEWHERE = re.compile(r"(?:https?:)?//(?![\w.-]+\.(?:wikipedia|wikidata|wikimedia|wiktionary)\.org/)")


def is_list(section):
    """Whether a section has no paragraphs. English articles about German places have their books under "Literature", which is
    about a town's writers elsewhere."""
    return all(x.get("type") != "paragraph" and is_list(x) for x in section.get("has_parts") or [] if x.get("type") != "list_item")


def is_sources(section):
    """Whether a section mostly lists web pages and books, whatever its heading and its language. A text about a museum that
    also has a link to its page isn't one: a source is a book's number, or a link that is a good part of the line."""
    found = [0, 0, 0]  # Lines, lines with a source, and paragraphs without one

    def look(node):
        kind, text = node.get("type"), (node.get("value") or "").strip()
        if kind in ("paragraph", "list_item", "definition") and text:
            shown = [x.get("text") or "" for x in node.get("links") or [] if ELSEWHERE.match(x.get("url") or "")]
            numbered = any(not m[0].startswith("http") for m in BOOK.finditer(text))
            source = numbered or re.match(r"\S*\s*https?://", text) is not None or bool(shown) and sum(map(len, shown)) >= 0.3 * len(text)
            found[0] += 1
            found[1] += source
            found[2] += kind == "paragraph" and not source
        for x in node.get("has_parts") or []:
            look(x)

    look(section)
    return found[1] > 0.5 * found[0] and not found[2]


def words(node, lang):
    """A paragraph's text and its links: where each starts, its length and the article's name."""
    text, links, at = tidy(node.get("value"), lang), [], 0
    for link in node.get("links") or []:
        name, shown = target(link.get("url"), lang), tidy(link.get("text"), lang)
        start = text.find(shown, at) if name and shown else -1
        if start >= 0:
            links.append([start, len(shown), name])
            at = start + len(shown)
    return text, links


def text_of(article, lang):
    """The article's parts, as ArticleIndex reads them: h is a heading, s one below it, p a paragraph and i an item of a list."""
    out = []

    def add(kind, node):
        text, links = words(node, lang)
        if text and "{\\displaystyle" not in text and not COORDINATES.fullmatch(text):  # A formula's code
            out.append({kind: text, **({"l": links} if links else {})})

    def walk(node, depth):
        kind, inside = node.get("type"), node.get("has_parts") or []
        if kind == "section":
            name = tidy(node.get("name"), lang)
            if name.lower() in SKIP or BOOKS.fullmatch(name) and is_list(node) or name.lower() != "abstract" and is_sources(node):
                return
            if name and name.lower() != "abstract":
                out.append({"h" if depth == 0 else "s": name})
            for x in inside:
                walk(x, depth + 1)
        elif kind == "paragraph":
            add("p", node)
        elif kind in ("list_item", "definition", "definition_term"):
            add("i", node)
            for x in inside:
                walk(x, depth)
        elif kind in ("list", "ordered_list", "definition_list"):
            for x in inside:
                walk(x, depth)
        # The rest are tables, galleries and pictures

    for section in article.get("sections") or []:
        walk(section, 0)
    while lang == "fr" and out and re.match(r"Portail (?:de |du |des |d['’]|sur )", out[-1].get("p", out[-1].get("i", ""))):
        out.pop()  # Links at the end of the page
    # Some Italian ones start with a poem or a quote, and a page that only lists meanings starts with "may refer to:"
    while out and re.search(r":$|^\(.*\)$", out[0].get("p", "")) or out and "i" in out[0]:
        out.pop(0)
    # Who said a quote, which Wikimedia leaves out
    out = [x for i, x in enumerate(out) if not (i and ("h" in out[i - 1] or "s" in out[i - 1]) and re.fullmatch(r"\([^()]*\)[.;]?", x.get("p", "")))]
    # A heading with nothing below it had a table or a gallery
    kept, below = [], None  # below: what the next part is
    for part in reversed(out):
        if "h" in part and below in (None, "h") or "s" in part and below in (None, "h", "s"):
            continue
        kept.append(part)
        below = next(k for k in ("h", "s", "p", "i") if k in part)
    return kept[::-1]


def lead_of(article, parts, lang):
    """The start of the article for the place's page: its first paragraph, and the next one after a very short one."""
    out = ""
    for part in parts:
        if "p" not in part or len(out) >= 200:
            break
        out = f"{out} {part['p']}".strip()
    out = out or tidy(article.get("abstract"), lang)
    return "" if out.endswith(":") else out


# What looks wrong in a text, in any language. check.py counts them, so that nobody has to read the articles after an update
SIGNS = {
    "code": re.compile(r"\{\\|\\[a-z]{3,}|\[\[|\]\]|\{\{|</?\w+>|&[a-z]+;|\|\s*\w+\s*="),
    "an address or a book's number": BOOK,
    "empty brackets": re.compile(r"[(\[]\s*[,;:)\]]|[,;:]\s*\)"),
    "a note's mark": re.compile(r"\[\d{1,3}\]"),
    "sentences stuck together": STUCK,
    "a space before a comma": re.compile(r"\w [,.](?=\s|$)"),
    "signs of a sound": re.compile(rf"\[[^\]]*[{IPA}][^\]]*\]"),
}


def signs(lead, parts):
    """The names of the signs in an article."""
    texts = [lead, *(text for part in parts for key, text in part.items() if key != "l")]
    found = {name for name, sign in SIGNS.items() if any(sign.search(t) for t in texts)}
    if len(lead) < 20 or lead.endswith((":", ",", ";")) or lead[:1] in ",;:.)]" or not any(key in part for part in parts for key in ("p", "i")):
        found.add("an odd first line")
    return found


def doubts(path):
    """How many articles a map has in each language, and the names of those with each sign: {"it": (458, {"code": ["Sole"]})}"""
    out = {}
    db = sqlite3.connect(f"file:{urllib.parse.quote(path)}?mode=ro", uri=True)
    with contextlib.closing(db):
        for lang, title, lead, body in db.execute("SELECT lang, title, lead, body FROM article ORDER BY wikidata"):
            count, found = out.get(lang, (0, {}))
            for sign in signs(lead, json.loads(gzip.decompress(body))):
                found.setdefault(sign, []).append(title)
            out[lang] = (count + 1, found)
    return out


# The store

class Store:
    """Every article that a map has asked for, as Wikimedia sent its text. So a change to `text_of` needs no new download."""

    def __init__(self, path=None):
        path = path or data.at("articles.sqlite")
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        self.db = sqlite3.connect(path, timeout=600)  # Several maps may be built at once
        self.db.executescript("""PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS article(lang TEXT, wikidata TEXT, title TEXT, url TEXT, date TEXT, content BLOB, PRIMARY KEY(lang, wikidata)) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS article_title ON article(lang, title);
            -- When an article was last asked for, also when there is none
            CREATE TABLE IF NOT EXISTS checked(lang TEXT, wikidata TEXT, day TEXT, PRIMARY KEY(lang, wikidata)) WITHOUT ROWID;
            -- What Wikidata said, so that a run that stopped needn't ask again. Without a title there is no article
            CREATE TABLE IF NOT EXISTS title(lang TEXT, wikidata TEXT, title TEXT, day TEXT, PRIMARY KEY(lang, wikidata)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS page(name TEXT PRIMARY KEY, wikidata TEXT) WITHOUT ROWID;
            -- When a page without an entry was last asked for
            CREATE TABLE IF NOT EXISTS no_page(name TEXT PRIMARY KEY, day TEXT) WITHOUT ROWID;""")

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.db.close()

    def missing(self, ids, lang, today):
        oldest = (today - datetime.timedelta(days=OLD)).isoformat()
        fresh = {x for x, in self.db.execute("SELECT wikidata FROM checked WHERE lang=? AND day>?", (lang, oldest))}
        return {x for x in ids if x not in fresh}

    def pages(self, pages, today=None, find=wikipedia):
        """The entries of pages, as far as they have one. Without a connection, those that are there."""
        today = today or datetime.date.today()

        def save(found, asked):
            self.db.executemany("INSERT OR REPLACE INTO page VALUES(?,?)", found.items())
            self.db.executemany("INSERT OR REPLACE INTO no_page VALUES(?,?)", [(name, today.isoformat()) for name in asked if name not in found])
            self.db.commit()

        since = (today - datetime.timedelta(days=OLD)).isoformat()
        known = {name for name, in self.db.execute("SELECT name FROM page UNION SELECT name FROM no_page WHERE day>?", (since,))}
        try:
            ids_of(pages - known, save, find)
        except Failed as e:
            print(f"  LOOK: some articles are missing. {e}", flush=True)
        return {name: id for name, id in self.db.execute("SELECT name, wikidata FROM page") if name in pages}

    def titles(self, ids, langs, today, say, ask):
        """The names of the entries' articles in each language."""
        since, out = (today - datetime.timedelta(days=7)).isoformat(), {}
        for lang in langs:
            out[lang] = {id: title for id, title in self.db.execute("SELECT wikidata, title FROM title WHERE lang=? AND day>?", (lang, since)) if id in ids}
        new = sorted(id for id in ids if any(id not in known for known in out.values()))
        if new:
            say(f"looking up in Wikidata which of {len(new):,} places have an article. This takes a few minutes")
        for i in range(0, len(new), 1000):
            piece = new[i:i + 1000]
            for lang, found in titles_of(piece, langs, ask).items():
                out[lang].update({id: found.get(id) for id in piece})
                self.db.executemany("INSERT OR REPLACE INTO title VALUES(?,?,?,?)", [(lang, id, found.get(id), today.isoformat()) for id in piece])
            self.db.commit()
            if len(new) > 1000:
                say(f"  {min(i + 1000, len(new)):,} of {len(new):,}")
        return {lang: {id: title for id, title in known.items() if title} for lang, known in out.items()}

    def put(self, id, lang, article):
        content = gzip.compress(json.dumps({"abstract": article.get("abstract"), "sections": article.get("sections"), "image": article.get("image")}, ensure_ascii=False, separators=(",", ":")).encode(), 6, mtime=0)
        self.db.execute("INSERT OR REPLACE INTO article VALUES(?,?,?,?,?,?)", (lang, id, article["name"], article["url"], (article.get("date_modified") or "")[:10], content))

    def has(self, ids, langs):
        """Those of the entries that have an article in one of the languages."""
        return {id for lang in langs for id in ids if self.db.execute("SELECT 1 FROM article WHERE lang=? AND wikidata=?", (lang, id)).fetchone()}

    def check(self, ids, got, lang, today):
        """Notes that these were asked for, and forgets the articles that are gone."""
        self.db.executemany("DELETE FROM article WHERE lang=? AND wikidata=?", [(lang, x) for x in ids if x not in got])
        self.db.executemany("INSERT OR REPLACE INTO checked VALUES(?,?,?)", [(lang, x, today.isoformat()) for x in ids])
        self.db.commit()


def refresh(store, ids, langs, today=None, account=None, say=print, ask=wikidata):
    """Gets the articles that the store lacks or that are old."""
    today, account = today or datetime.date.today(), account or Account()
    todo = {lang: store.missing(ids, lang, today) for lang in langs}
    some = {lang: wanted for lang, wanted in todo.items() if wanted and len(wanted) <= MANY}
    if some:
        titles = store.titles(set().union(*some.values()), list(some), today, say, ask)
    for lang, wanted in some.items():
        by_title = {}
        for id in wanted & set(titles[lang]):
            by_title.setdefault(titles[lang][id], []).append(id)
        say(f"{len(by_title):,} articles from Wikipedia in {lang}")
        got = set()
        # Ten a second are allowed
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            for title, article in zip(by_title, pool.map(lambda t: account.one(lang, t), by_title)):
                for id in by_title[title] if article else ():
                    store.put(id, lang, article)
                    got.add(id)
                store.db.commit()  # Another map may wait for the store
        store.check(wanted, got, lang, today)
        say(f"  {len(got):,} came")
    for lang, wanted in todo.items():
        if len(wanted) > MANY:
            say(f"articles about {len(wanted):,} entries, out of all of Wikipedia in {lang}")
            best = {}
            for id, article in read_all(account.snapshot(lang), wanted):
                version = (article.get("version") or {}).get("identifier") or 0
                if version >= best.get(id, 0):  # A snapshot can have an article twice
                    best[id] = version
                    store.put(id, lang, article)
                    store.db.commit()
            store.check(wanted, set(best), lang, today)
            say(f"  {len(best):,} came")


# A map's file

def named_in(osm):
    """Every entry in Wikidata that an OpenStreetMap file names, and the pages on Wikipedia of what names no entry. Some
    aren't about a place on the map."""
    run = subprocess.Popen(["osmium", "tags-filter", "-R", osm, "nwr/wikidata", "nwr/wikipedia", "-f", "opl", "--no-progress"], stdout=subprocess.PIPE, text=True)
    ids, pages = set(), set()
    for line in run.stdout:
        if m := re.search(r"[T,]wikidata=(Q\d+)", line):
            ids.add(m[1])
        elif m := re.search(r"[T,]wikipedia=([^\s,]+)", line):
            pages.add(re.sub(r"%([0-9a-f]+)%", lambda x: chr(int(x[1], 16)), m[1]))  # How this format writes a space
    if run.wait():
        raise RuntimeError("osmium can't read " + osm)
    return ids, pages


def wanted(places):
    """The entries in Wikidata of a map's places, and the pages of those that name no entry."""
    db = sqlite3.connect(places)
    try:
        ids, pages = set(), set()
        for text, in db.execute("SELECT tags FROM place WHERE tags LIKE '%\"wikidata\"%' OR tags LIKE '%\"wikipedia\"%'"):
            tags = json.loads(text)
            id = tags.get("wikidata", "").split(";")[0].strip()
            if re.fullmatch(r"Q\d+", id):
                ids.add(id)
            elif tags.get("wikipedia"):
                pages.add(tags["wikipedia"])
        return ids, pages
    finally:
        db.close()


def write(store, ids, pages, langs, out, pictures={}):
    """`pages` has the entries of pages, and `pictures` what pictures.py got. The file says which ones they are, because their places don't."""
    if os.path.exists(out):
        os.remove(out)
    named = {}

    def id_of(lang, title):
        """A link counts when its article is about a place in some map."""
        if (lang, title) not in named:
            row = store.db.execute("SELECT wikidata FROM article WHERE lang=? AND title=?", (lang, title)).fetchone()
            named[lang, title] = row[0] if row else None
        return named[lang, title]

    db, count = sqlite3.connect(out), 0
    with contextlib.closing(db):
        db.executescript("""PRAGMA page_size=4096;
            CREATE TABLE article(wikidata TEXT, lang TEXT, title TEXT, url TEXT, date TEXT, lead TEXT, body BLOB, PRIMARY KEY(wikidata, lang)) WITHOUT ROWID;
            CREATE TABLE page(name TEXT PRIMARY KEY, wikidata TEXT) WITHOUT ROWID;
            CREATE TABLE picture(wikidata TEXT PRIMARY KEY, data BLOB, author TEXT, license TEXT, license_url TEXT, page TEXT);""")
        for id in sorted(ids | set(pages.values())):
            for lang in langs:
                row = store.db.execute("SELECT title, url, date, content FROM article WHERE lang=? AND wikidata=?", (lang, id)).fetchone()
                if not row:
                    continue
                article = json.loads(gzip.decompress(row[3]))
                parts = text_of(article, lang)
                lead = lead_of(article, parts, lang)
                if not lead:
                    continue
                for part in parts:
                    links = [[start, n, id_of(lang, title)] for start, n, title in part.pop("l", [])]
                    links = [x for x in links if x[2] and x[2] != id]
                    if links:
                        part["l"] = links
                body = gzip.compress(json.dumps(parts, ensure_ascii=False, separators=(",", ":")).encode(), 9, mtime=0)
                db.execute("INSERT INTO article VALUES(?,?,?,?,?,?,?)", (id, lang, *row[:3], lead, body))
                count += 1
        db.executemany("INSERT INTO page VALUES(?,?)", sorted(pages.items()))
        # Only with an article, as they are on its page
        db.executemany("INSERT INTO picture SELECT ?,?,?,?,?,? WHERE EXISTS(SELECT 1 FROM article WHERE wikidata=?)", [(id, *row, id) for id, row in sorted(pictures.items())])
        db.commit()
        db.execute("VACUUM")
    return count


def languages(country):
    return list(dict.fromkeys([*LANGUAGES.get(country, []), "en"]))


def build(places, country, out, path=None, today=None, account=None, ask=wikidata, fetches=True, pictures=None, find=wikipedia):
    """Without an account, or with `fetches` off, a map gets what the store has."""
    ids, pages = wanted(places)
    langs = languages(country)
    if not pictures:
        from pictures import get as pictures
    with Store(path) as store:
        known = store.pages(pages, today, find)
        try:
            if fetches:
                refresh(store, ids | set(known.values()), langs, today, account, lambda text: print("  " + text, flush=True), ask)
        except Failed as e:
            print(f"  LOOK: some articles are missing or old. {e}", flush=True)
        found, wrong = pictures(places, store.has(ids | set(known.values()), langs))
        count = write(store, ids - wrong, known, langs, out, found)
    if not count:
        os.remove(out)
    print(f"  articles: {count:,} about {len(ids) + len(pages):,} places, in {', '.join(langs)}, and {len(found):,} pictures", flush=True)
    return count


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("osm", nargs="+", help="OpenStreetMap files of one country")
    p.add_argument("--country", required=True, help="such as Italy, for the languages")
    a = p.parse_args()
    account = Account()
    try:
        account.bearer()
    except Failed as e:
        sys.exit(f"It can't sign in: {e}.")
    print("Signed in.", flush=True)
    ids, pages = (set().union(*x) for x in zip(*map(named_in, a.osm)))
    try:
        with Store() as store:
            refresh(store, ids | set(store.pages(pages).values()), languages(a.country), account=account)
            print(f"The store has {store.db.execute('SELECT count(*) FROM article').fetchone()[0]:,} articles.")
    except Failed as e:
        sys.exit(f"It stopped: {e}. What came so far stays.")


if __name__ == "__main__":
    main()
