"""Writes trails.sqlite: the marked hiking trails and bike routes of one area, each with its line and what it's like.

OpenStreetMap has a trail as a relation of ways. Few say how long they are or how much they go up and down, and some are wrong,
so both are measured here: from the line, and from the heights that the directions use.

Each row has the trail as JSON, as the app's Trail.swift reads and saves it. A field keeps its meaning forever.
"""
import functools
import gzip
import heapq
import json
import math
import os
import re
import sqlite3
import unicodedata

import numpy as np

KINDS = {"hiking": "hiking", "foot": "hiking", "bicycle": "biking", "mtb": "mtb"}
RANKS = {"iwn": 1, "nwn": 2, "rwn": 3, "lwn": 4, "icn": 1, "ncn": 2, "rcn": 3, "lcn": 4}
SAC = {"strolling": 1, "hiking": 1, "mountain_hiking": 2, "demanding_mountain_hiking": 3, "alpine_hiking": 4,
       "demanding_alpine_hiking": 5, "difficult_alpine_hiking": 6}
MAIN = {"", "main", "forward", "route", "outward"}  # Not the ways back, around or to it
PAVED = {"paved", "asphalt", "concrete", "paving_stones", "sett", "cobblestone", "concrete:plates", "concrete:lanes", "metal", "wood", "bricks", "unhewn_cobblestone", "chipseal"}
COLORS = {"black", "blue", "brown", "gray", "green", "orange", "purple", "red", "white", "yellow"}


def meters(a, b):
    """Between two points of longitude and latitude."""
    x = math.radians(b[0] - a[0]) * math.cos(math.radians((a[1] + b[1]) / 2))
    return 6371000 * math.hypot(x, math.radians(b[1] - a[1]))


def length(line):
    return sum(meters(a, b) for a, b in zip(line, line[1:]))


def join(pieces, gap=30):
    """Puts lines together that follow each other, or turned around. What is left apart has a gap wider than `gap` meters."""
    parts = []
    for i, piece in enumerate(pieces):
        piece = list(piece)
        if not parts:
            # The first one leads to where the second starts
            if len(pieces) > 1 and piece[0] != piece[-1]:
                ends = (pieces[1][0], pieces[1][-1])
                if min(meters(piece[0], e) for e in ends) < min(meters(piece[-1], e) for e in ends):
                    piece.reverse()
            parts.append(piece)
            continue
        end = parts[-1][-1]
        if meters(end, piece[-1]) < meters(end, piece[0]):
            piece.reverse()
        if meters(end, piece[0]) <= gap:
            parts[-1] += piece[1:] if piece[0] == end else piece
        else:
            parts.append(piece)
    # Members are often out of order, so look for parts that belong together
    joined = True
    while joined and 1 < len(parts) <= 150:
        joined = False
        for i in range(len(parts)):
            for j in range(i + 1, len(parts)):
                a, b = parts[i], parts[j]
                if a[0] == a[-1] or b[0] == b[-1]:
                    continue
                options = [(meters(a[-1], b[0]), a, b), (meters(a[-1], b[-1]), a, b[::-1]), (meters(b[-1], a[0]), b, a), (meters(b[0], a[0]), b[::-1], a)]
                off, first, last = min(options, key=lambda o: o[0])
                if off <= gap:
                    parts[i] = first + (last[1:] if first[-1] == last[0] else last)
                    del parts[j]
                    joined = True
                    break
            if joined:
                break
    return parts


def whole(parts, gap=100):
    """One line from end to end through parts that don't follow each other, such as those of a route with another street
    for each direction. None when more than a tenth of them is farther than 60 m from that line."""
    from shapely import STRtree
    from shapely.geometry import LineString, Point
    kx, ky = 111195 * math.cos(math.radians(parts[0][0][1])), 111195

    def flat(p):
        return p[0] * kx, p[1] * ky

    roads, group = {}, {}

    def link(a, b):
        roads.setdefault(a, {})[b] = roads.setdefault(b, {})[a] = meters(a, b)

    def spread(start, name):
        todo = [start]
        while todo:
            p = todo.pop()
            if group.get(p) != name:
                group[p] = name
                todo += roads[p]

    for part in parts:
        for a, b in zip(part, part[1:]):
            if a != b:
                link(a, b)
    for p in roads:
        if p not in group:
            spread(p, p)
    # Where an end almost touches another part
    points = list(roads)
    tree, close = STRtree([Point(flat(p)) for p in points]), set()
    for p in {end for part in parts for end in (part[0], part[-1])}:
        close |= {(meters(p, points[i]), p, points[i]) for i in tree.query(Point(flat(p)).buffer(gap))}
    for off, p, q in sorted(close):
        if off <= gap and group[p] != group[q]:
            spread(q, group[p])
            link(p, q)

    # The two loose ends that are farthest apart
    ends, best = [p for p in roads if len(roads[p]) == 1], (0, None, None)
    for start in ends[:40]:
        far, back, todo = {start: 0}, {}, [(0, start)]
        while todo:
            long, p = heapq.heappop(todo)
            if long > far[p]:
                continue
            for q, off in roads[p].items():
                if long + off < far.get(q, math.inf):
                    far[q], back[q] = long + off, p
                    heapq.heappush(todo, (long + off, q))
        end = max((p for p in ends if p in far), key=far.get)
        if far[end] > best[0]:
            best = far[end], end, back
    long, p, back = best
    if not long:
        return None
    line = [p]
    while p in back:
        p = back[p]
        line.append(p)
    first = parts[0][0]
    if meters(first, line[-1]) < meters(first, line[0]):
        line.reverse()
    near, lines = LineString([flat(p) for p in line]).buffer(60), [LineString([flat(p) for p in part]) for part in parts]
    return line if sum(l.difference(near).length for l in lines) <= 0.1 * sum(l.length for l in lines) else None


def rounds(ways):
    """The lines of ways, with only the part of a roundabout that leads to the next way."""
    out = []
    for i, line in enumerate(ways):
        if len(ways) > 1 and len(line) > 3 and line[0] == line[-1]:
            ring = line[:-1]
            before = next((p for p in (out[-1][-1], out[-1][0]) if p in ring), None) if out else None
            after = next((p for p in (ways[i + 1][0], ways[i + 1][-1]) if p in ring), None) if i + 1 < len(ways) else None
            if before and after and before != after:
                a, b = ring.index(before), ring.index(after)
                one = ring[a:b + 1] if a < b else ring[a:] + ring[:b + 1]
                other = (ring[b:a + 1] if b < a else ring[b:] + ring[:a + 1])[::-1]
                line = min(one, other, key=length)
        out.append(line)
    return out


def simple(line, off=3):
    """Without the points that are less than `off` meters from the line between the others."""
    from shapely.geometry import LineString
    kx, ky = 111195 * math.cos(math.radians(line[0][1])), 111195
    return [(x / kx, y / ky) for x, y in LineString([(x * kx, y * ky) for x, y in line]).simplify(off, preserve_topology=False).coords]


# Heights. Trail.swift measures those of a GPX file in the same way.

def climb(heights):
    """Evens out heights, because those of the map jump, and gives the meters up and down. Only what goes on for 5 m counts."""
    even = np.convolve(np.pad(heights, 2, "edge"), np.ones(5) / 5, "valid")
    start, up, down = even[0], 0.0, 0.0
    for h in even:
        if h - start > 5:
            up, start = up + h - start, h
        elif start - h > 5:
            down, start = down + start - h, h
    return even, round(up), round(down)


class Heights:
    """Heights from files of one degree each. `fetch` gives the file of a degree of latitude and longitude, or None."""

    def __init__(self, fetch):
        @functools.lru_cache(8)
        def tile(lat, lon):
            path = fetch(lat, lon)
            if not path:
                return None
            with gzip.open(path) as f:
                data = np.frombuffer(f.read(), ">i2")
            side = math.isqrt(len(data))
            return data.reshape(side, side)
        self.tile = tile

    def at(self, xs, ys):
        out = np.full(len(xs), np.nan)
        cells = np.floor(np.array([ys, xs])).astype(int)
        for lat, lon in {tuple(c) for c in cells.T}:
            data = self.tile(int(lat), int(lon))
            if data is None:
                continue
            here = (cells[0] == lat) & (cells[1] == lon)
            last = data.shape[0] - 1
            y, x = (1 - (ys[here] - lat)) * last, (xs[here] - lon) * last
            i, j = np.minimum(y.astype(int), last - 1), np.minimum(x.astype(int), last - 1)
            v, u = y - i, x - j
            four = np.array([data[i, j], data[i, j + 1], data[i + 1, j], data[i + 1, j + 1]], float)
            four[four < -1000] = np.nan  # Nobody measured it there
            out[here] = four[0] * (1 - u) * (1 - v) + four[1] * u * (1 - v) + four[2] * (1 - u) * v + four[3] * u * v
        return out

    def along(self, parts):
        """The heights at even distances along a line, or None when too many are missing."""
        points, at = [], [0.0]
        for part in parts:
            for k, p in enumerate(part):
                if points:
                    at.append(at[-1] + (meters(points[-1], p) if k else 0))
                points.append(p)
        whole = at[-1]
        if whole <= 0:
            return None
        steps = max(1, round(whole / max(5, min(50, whole / 40))))
        where = np.linspace(0, whole, steps + 1)
        xs, ys = np.interp(where, at, [p[0] for p in points]), np.interp(where, at, [p[1] for p in points])
        found = self.at(xs, ys)
        known = ~np.isnan(found)
        return np.interp(where, where[known], found[known]) if known.mean() > 0.95 else None


# What the tags say

def way_class(tags):
    highway = tags.get("highway", "")
    hard = 6 if highway == "via_ferrata" else SAC.get(tags.get("sac_scale"), 0)
    if hard >= 4:
        return "alpine", hard
    if hard >= 2:
        return "mountain", hard
    if highway == "track":
        return "track", hard
    if highway == "cycleway" or tags.get("bicycle_road") == "yes" or highway in ("path", "footway", "pedestrian") and tags.get("bicycle") == "designated":
        return "cycleway", hard
    if highway in ("path", "footway", "bridleway", "steps", "pedestrian", "corridor"):
        return "path", hard
    if highway in ("residential", "living_street", "service"):
        return "quiet", hard
    return "road", hard


def surface(tags):
    s = tags.get("surface", "")
    return "" if not s else "paved" if s in PAVED else "unpaved"


def marks(tags):
    """The sign's look in words, from "red:red:white_bar:509:black": "White bar on red"."""
    parts = tags.get("osmc:symbol", "").split(":")
    if len(parts) < 2:
        return None
    ground = parts[1].split("_")[0]
    front = next((p for p in parts[2:4] if re.fullmatch(r"[a-z]+(_[a-z]+)*", p) and (p.split("_")[0] in COLORS) and "_" in p), None)
    if ground not in COLORS:
        ground = None
    if not front:
        return ground.capitalize() if ground else None
    words = {"lower": "lower half", "right": "right half", "backslash": "stripe", "slash": "stripe"}
    color, shape = front.split("_", 1)
    shape = words.get(shape, shape.replace("_", " "))
    return f"{color} {shape}".capitalize() + (f" on {ground}" if ground and ground != color else "")


def text(tags, *keys, most=1000):
    for k in keys:
        v = " ".join(tags.get(k, "").split())
        if v:
            return v if len(v) <= most else v[:most].rsplit(" ", 1)[0] + "…"
    return None


def polyline(line):
    """Google's encoded polyline with six decimals."""
    out, last = [], (0, 0)
    for x, y in line:
        at = (round(y * 1e6), round(x * 1e6))
        for v in (at[0] - last[0], at[1] - last[1]):
            v = ~(v << 1) if v < 0 else v << 1
            while v >= 0x20:
                out.append(chr((0x20 | v & 0x1F) + 63))
                v >>= 5
            out.append(chr(v + 63))
        last = at
    return "".join(out)


def read(osm):
    """The routes of a file, by ID with their tags and members, and the ways that they use, with their lines and tags."""
    import osmium
    relations, ways = {}, {}
    routes = osmium.FileProcessor(osm, osmium.osm.RELATION).with_filter(osmium.filter.TagFilter(("type", "route"), ("type", "superroute")))
    for r in routes:
        if r.tags.get("route") in KINDS and r.tags.get("state") != "proposed" and r.tags.get("proposed", "no") == "no":
            relations[r.id] = (dict(r.tags), [(m.type, m.ref) for m in r.members if m.role in MAIN and m.type in "wr"])
    wanted = {ref for _, members in relations.values() for kind, ref in members if kind == "w"}
    if wanted:
        for w in osmium.FileProcessor(osm, osmium.osm.NODE | osmium.osm.WAY).with_locations("sparse_mem_array") \
                .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY)).with_filter(osmium.filter.IdFilter(wanted)):
            line = [(round(n.location.lon, 7), round(n.location.lat, 7)) for n in w.nodes if n.location.valid()]
            if len(line) > 1:
                ways[w.id] = (line, dict(w.tags))
    return relations, ways


class Trails:
    def __init__(self, relations, ways, inside=None):
        """`inside` is the map's area, prepared."""
        self.relations, self.ways, self.inside = relations, ways, inside

    @functools.lru_cache(None)
    def line(self, id, depth=0):
        """The parts of a trail's line, and whether some of it isn't in the file."""
        from shapely.geometry import LineString
        pieces, ways, is_cut = [], [], False
        for kind, ref in self.relations[id][1]:
            if kind == "w":
                if ref in self.ways:
                    ways.append(self.ways[ref][0])
                else:
                    is_cut = True
            elif ref in self.relations and depth < 3:
                pieces += rounds(ways)
                ways = []
                parts, cut = self.line(ref, depth + 1)
                pieces += parts
                is_cut |= cut
            else:
                is_cut = True
        parts = [p for p in join(pieces + rounds(ways)) if length(p) > 1]
        one = whole(parts) if len(parts) > 1 else None
        # It may leave out a short part, but not the only one on this map
        if one and self.inside and not self.inside.intersects(LineString(one)):
            one = None
        return [one] if one else parts, is_cut

    @functools.lru_cache(None)
    def on(self, id, depth=0):
        """The ways of a trail and of its stages."""
        out = []
        for kind, ref in self.relations[id][1]:
            if kind == "w" and ref in self.ways:
                out.append(ref)
            elif kind == "r" and ref in self.relations and depth < 3:
                out += self.on(ref, depth + 1)
        return out

    def trail(self, id, heights):
        """A trail as the app reads it, or None without a line."""
        tags = self.relations[id][0]
        parts, is_cut = self.line(id)
        if sum(map(length, parts)) < 300:
            return None
        name, start, end = text(tags, "name", most=200), text(tags, "from", most=100), text(tags, "to", most=100)
        name, ref = name or (f"{start} – {end}" if start and end else ""), text(tags, "ref", most=200)
        rank = RANKS.get(tags.get("network", "").split(":")[0], 4)
        # Around Avignon and elsewhere, each path between two signposts is a route of its own
        if not name and (not ref or len(ref) > 12):
            name, rank = ref or "", 5
        out = {"id": f"r{id}", "name": name, "ref": ref if ref and len(ref) <= 12 else None, "kind": KINDS[tags["route"]]}
        out["line"] = [polyline(simple(p)) for p in parts]
        found = heights.along(parts)
        if found is not None:
            even, up, down = climb(found)
            few = even if len(even) <= 120 else even[np.linspace(0, len(even) - 1, 120).round().astype(int)]
            out |= {"heights": [round(float(h)) for h in few], "ascent": up, "descent": down}
        out |= {"rank": rank, "from": start, "to": end, "marks": marks(tags), "runBy": text(tags, "operator", most=200),
                "website": text(tags, "website", "contact:website", "url", most=500), "about": text(tags, "description:en", "description"), "isCut": is_cut or None}
        dates = [d for d in (tags.get(k, "") for k in ("check_date", "survey:date", "survey_date")) if re.fullmatch(r"\d{4}-\d\d(-\d\d)?", d)]
        out["checked"] = max(dates, default=None)
        kinds, grounds, hardest = {}, {}, 0
        for w in self.on(id):
            line, t = self.ways[w]
            long = length(line)
            kind, hard = way_class(t)
            kinds[kind] = kinds.get(kind, 0) + long
            hardest = max(hardest, hard)
            if surface(t):
                grounds[surface(t)] = grounds.get(surface(t), 0) + long
        out |= {"hard": hardest or None, "ways": {k: round(v) for k, v in kinds.items()}, "surface": {k: round(v) for k, v in grounds.items()} or None}
        stages = []
        for kind, ref in self.relations[id][1]:
            if kind == "r" and ref in self.relations:
                long = sum(length(p) for p in self.line(ref)[0])
                t = self.relations[ref][0]
                if long >= 300:
                    ends = [text(t, k, most=100) for k in ("from", "to")]
                    stages.append({"id": f"r{ref}", "name": " – ".join(ends) if all(ends) else text(t, "name", "ref", most=200) or "", "meters": round(long)})
        # Some trails have a route for each piece between two signposts, and nobody calls those stages
        if len(stages) > 1 and sum(s["meters"] for s in stages) >= 3000 * len(stages):
            out["stages"] = stages
        return {k: v for k, v in out.items() if v is not None}


def build(osm, area, out_path, fetch):
    """`fetch` gives the file with the heights of a degree of latitude and longitude."""
    from shapely.geometry import MultiLineString, box
    from shapely.prepared import prep
    inside = prep(area.get("border") or box(*area["bbox"]))
    trails, heights = Trails(*read(osm), inside), Heights(fetch)
    if os.path.exists(out_path):
        os.remove(out_path)
    db = sqlite3.connect(out_path)
    db.executescript("""
        PRAGMA page_size=4096;
        CREATE TABLE trail(n INTEGER PRIMARY KEY, id TEXT, name TEXT, kind TEXT, rank INTEGER, west REAL, south REAL, east REAL, north REAL, data TEXT);
        CREATE VIRTUAL TABLE trail_fts USING fts5(name, other, content='', tokenize="unicode61 remove_diacritics 2", prefix='2 3');
    """)
    made, count = {}, {}
    for id in sorted(trails.relations):
        parts = trails.line(id)[0]
        if parts and inside.intersects(MultiLineString(parts)):
            made[id] = trails.trail(id, heights)
    for id, t in made.items():
        if not t:
            continue
        for s in t.get("stages", []):
            stage = made.get(int(s["id"][1:]))
            if stage and "ascent" in stage:
                s["ascent"] = stage["ascent"]
        points = [p for part in trails.line(id)[0] for p in part]
        xs, ys = [p[0] for p in points], [p[1] for p in points]
        n = db.execute("INSERT INTO trail(id,name,kind,rank,west,south,east,north,data) VALUES(?,?,?,?,?,?,?,?,?)",
                       (t["id"], t["name"], t["kind"], t["rank"], min(xs), min(ys), max(xs), max(ys), json.dumps(t, ensure_ascii=False, separators=(",", ":")))).lastrowid
        tags = trails.relations[id][0]
        other = " ".join(dict.fromkeys(v for k, v in tags.items() if k in ("ref", "from", "to", "alt_name", "short_name", "official_name") or k.startswith("name:")))
        db.execute("INSERT INTO trail_fts(rowid,name,other) VALUES(?,?,?)", (n, unicodedata.normalize("NFC", t["name"]), other[:500]))
        count[t["kind"]] = count.get(t["kind"], 0) + 1
    db.executescript("""
        CREATE INDEX trail_id ON trail(id);
        INSERT INTO trail_fts(trail_fts) VALUES('optimize');
    """)
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"  trails.sqlite: {count or 'no trails'}, {os.path.getsize(out_path) / 1e6:.1f} MB", flush=True)
    return count
