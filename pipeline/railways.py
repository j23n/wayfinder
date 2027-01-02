"""Makes the metro, tram, local train and boat lines of one area: railways.sqlite, which the app opens a line's page from, and two
layers of the drawn map.

OpenStreetMap has a line as one relation for each of its ways, such as Battistini to Anagnina and back. Lines that share a track
lie next to each other on the map, as on a city's own plan. So every line follows the middle of its tracks, and each stretch has its
`slot`: how many lines' widths it is to the right of the middle, which the app turns into points at every zoom.

LOOM (https://github.com/ad-freiburg/loom) draws such plans from timetables. But those lack many lines' colors and ways, so this reads
OpenStreetMap, where both directions and every branch have tracks of their own that have to become one line first.

Each row has the line as JSON, as the app's RailwayIndex.swift reads it. A field keeps its meaning forever.
"""
import json
import math
import os
import re
import sqlite3
import unicodedata
from collections import defaultdict

import numpy as np

from trails import join, length, meters, polyline, text

# As the app calls them, and nigiri's timetables too
MODES = {"subway": "subway", "monorail": "subway", "light_rail": "train", "train": "train", "tram": "tram", "funicular": "funicular", "ferry": "ferry"}
ORDER = ["subway", "train", "tram", "funicular", "ferry"]
COLORS = {"subway": "2B55A3", "train": "5C6670", "tram": "C2410C", "funicular": "7A3FC4", "ferry": "1F6F9F"}
NAMED = {"red": "E3000F", "green": "2E8B3D", "blue": "1C63B7", "yellow": "F2C500", "orange": "F68B1F", "brown": "8B5A2B", "purple": "7A3FC4", "violet": "7A3FC4",
         "pink": "D880B4", "gray": "808080", "grey": "808080", "lightblue": "7EB9E6", "turquoise": "00A9A5", "black": "222222"}
# Trains that hardly anybody takes within a region. They would cover its own
FAR = {"long_distance", "high_speed", "night", "international", "national", "car", "car_shuttle", "tourism"}
# Many of them don't say so, but their names do
FAR_NAMES = re.compile(r"frecci(a|e)|inter ?city|euro ?(city|night|star)|night ?(jet|train)|high.speed|italo treno|ouigo|thalys|\bTGV\b|(?-i:^(ICE|IC|ICN|EC|ECE|EN|NJ|AVE)\b)", re.I)
# Regional trains go from town to town. Munich has 30 of them on a few tracks, so they are one quiet line on the map
REGIONAL = re.compile(r"(RB|RE|IRE|MEX|REX|REG|RV|TER)\b|(RB|RE|IRE|MEX|REX|RV)\s?\d")
LOCAL = {"commuter", "urban", "suburban", "light_rail", "s-bahn"}
QUIET = "7D8A95"
TRACKS = {"rail", "subway", "light_rail", "tram", "narrow_gauge", "monorail", "funicular"}
STATION = {"station", "halt", "tram_stop"}
PLATFORM = re.compile(r"[\s,]*\b(gleise?|gl\.|bahnsteige?|bstg\.?|binari[oi]|platforms?|voies?|quai)\s*\d[\w\s/–-]*$|\s*[\"“]\w{1,2}[\"”]$", re.I)
WORDS = {"station", "bahnhof", "bf", "hbf", "hauptbahnhof", "gare", "stazione", "staz", "ne", "fs", "s", "u"}

STEP = 12  # Meters between two points of a line
REACH = {"rail": 34, "tram": 26, "ferry": 40}  # Tracks that are closer are drawn as one
PIER = 40  # Meters from a pier to the way of a boat that stops there
SHARED = 20  # Points. Lines that only cross don't share a track
TURN = 15  # Points in which a line moves from one slot to the next
WIDEST = 8  # Lines. More of them overlap
PARTS = 8  # The steps of a slot
BADGES = [(4000, 9), (1600, 11), (800, 12), (400, 13), (200, 14)]  # Meters between the lines' signs, and the zoom from which they are there


def color(tags, mode):
    c = tags.get("colour", "").strip().lower()
    c = NAMED.get(c, c.lstrip("#").upper())
    if re.fullmatch("[0-9A-F]{3}", c):
        c = "".join(2 * x for x in c)
    if not re.fullmatch("[0-9A-F]{6}", c):
        return None
    r, g, b = (int(c[i:i + 2], 16) for i in (0, 2, 4))
    return c if 0.3 * r + 0.59 * g + 0.11 * b <= 225 else None  # White on white


def boats(paths):
    """The colors of the boats in some operators' files, by the lines' signs. OpenStreetMap lacks many of them. Where two files
    give one sign two colors, nobody knows which is which."""
    import transit
    found = defaultdict(set)
    for path in paths:
        if path.endswith(".zip"):
            for r in transit.Tables(path).dicts("routes.txt"):
                if transit.basic(int(r.get("route_type") or 3)) == 4:
                    found[(r.get("route_short_name") or "").strip()].add(color({"colour": r.get("route_color") or ""}, ""))
    return {sign: next(iter(colors)) for sign, colors in found.items() if sign and len(colors) == 1 and colors.isdisjoint({None, "000000"})}


def short(tags):
    """What is on a line's sign, such as U2."""
    return re.sub(r"\s*\(.*?\)", "", text(tags, "ref", most=40) or text(tags, "name", most=40) or "").split(":")[0].strip()


def full(tags):
    """Its name where the sign leaves something out, such as Roma Viterbo (Urbana)."""
    name = (text(tags, "ref", most=40) or "").strip()
    return name if "(" in name else None


def is_regional(tags):
    """Whether a line's trains go from town to town. Their sign says so, or nobody gave them a color or called them local. An R 4
    is regional around Milan and local in Barcelona, where it's called so."""
    if not any(t["route"] == "train" for t in tags):
        return False
    sign, is_local = short(tags[0]), any(LOCAL & set(t.get("service", "").split(";")) for t in tags)
    if REGIONAL.match(sign) or is_local or re.match(r"R\s?\d", sign):
        return bool(REGIONAL.match(sign)) or not is_local
    return not (any(color(t, "") for t in tags) or re.match(r"S\s?\d", sign))


def is_line(tags):
    mode, name = MODES.get(tags.get("route")), short(tags)
    return bool(mode and name) and tags.get("state", "") in ("", "permanent") and tags.get("by_night") != "only" and not re.search(r"museums?\b", tags.get("description", ""), re.I) \
        and not any(k in tags for k in ("proposed", "construction", "disused", "abandoned")) \
        and not (mode == "ferry" and not tags.get("ref")) \
        and not (mode == "train" and (not tags.get("ref") or FAR & set(tags.get("service", "").split(";")) or re.search(r"\d{4}", name)
                                     or any(FAR_NAMES.search(tags.get(k, "")) for k in ("ref", "name", "network"))))  # Four digits are one train's number. And a ferry across the sea has no number


def read(osm):
    """The lines' relations, by ID with their tags and members, the ways with their points, the stops with their names and
    points, the stations by their IDs, the names of cities, the piers by their IDs, and
    the IDs of the stations where no trains stop, only a metro."""
    import osmium
    relations = {}
    for r in osmium.FileProcessor(osm, osmium.osm.RELATION).with_filter(osmium.filter.TagFilter(("type", "route"))):
        if is_line(r.tags):
            relations[r.id] = dict(r.tags), [(m.type, m.ref, m.role) for m in r.members]
    wanted = {kind: {ref for _, members in relations.values() for k, ref, _ in members if k == kind} for kind in "nw"}
    ways, stops, stations, cities, piers, metro = {}, {}, {}, set(), {}, set()
    if not relations:
        return relations, ways, stops, stations, cities, piers, metro
    for o in osmium.FileProcessor(osm, osmium.osm.NODE | osmium.osm.WAY).with_locations("sparse_mem_array"):
        is_way, t = o.is_way(), o.tags
        is_station, is_pier = t.get("railway") in STATION, t.get("amenity") == "ferry_terminal" and "name" in t
        if not is_station and not is_pier and o.id not in wanted["w" if is_way else "n"]:
            if not is_way and t.get("place") in ("city", "town"):
                cities.add(plain(t.get("name", "")))
            continue
        line = [(round(n.location.lon, 7), round(n.location.lat, 7)) for n in o.nodes if n.location.valid()] if is_way else [(o.location.lon, o.location.lat)]
        if not line:
            continue
        middle = (sum(p[0] for p in line) / len(line), sum(p[1] for p in line) / len(line))
        if (is_station or is_pier) and t.get("name"):
            id = ("w" if is_way else "n") + str(o.id)
            (stations if is_station else piers)[id] = t["name"], middle
            if is_station and (t.get("station") == "subway" or t.get("subway") == "yes") and t.get("train") != "yes" and t.get("light_rail") != "yes":
                metro.add(id)
        stops["w" if is_way else "n", o.id] = t.get("name"), middle
        if is_way and len(line) > 1 and (t.get("railway") in TRACKS or t.get("route") == "ferry"):
            ways[o.id] = line
    return relations, ways, stops, stations, cities, piers, metro


# Names

def plain(name):
    """A name without accents, signs and what is in brackets."""
    name = "".join(c for c in unicodedata.normalize("NFD", re.sub(r"\(.*?\)", " ", name).lower()) if not unicodedata.combining(c))
    return " ".join(re.sub(r"\W", " ", name).split())


def core(name, cities):
    """The part of a station's name that tells it from others: "Roma Termini" and "Termini (MA-MB-FS)" are one."""
    words = plain(name).split()
    return " ".join(w for w in words if w not in WORDS and w not in cities) or ("hauptbahnhof" if {"hbf", "hauptbahnhof"} & set(words) else " ".join(words))


# Lines from relations

def track(id, relations, ways):
    """The parts of a relation's line."""
    members = [ways[ref] for kind, ref, role in relations[id][1] if kind == "w" and ref in ways and not role.startswith(("platform", "stop"))]
    return [p for p in join(members, gap=60) if length(p) > 100]


def calls(id, relations, stops):
    """The names and points of a relation's stops, in order. Those on the track are better than the platforms'. Many of a boat's piers
    have no role."""
    tags, members = relations[id][:2]
    found = [(role, stops[kind, ref]) for kind, ref, role in members if (kind, ref) in stops and (kind == "n" or role.startswith(("platform", "stop"))) and stops[kind, ref][0]]
    on = [s for role, s in found if role.startswith("stop") or tags["route"] == "ferry" and not role.startswith("platform")]
    out = on if len(on) >= 2 else [s for _, s in found]
    return [s for i, s in enumerate(out) if i == 0 or s[0] != out[i - 1][0]]


def together(relations, tracks):
    """The relations of each line: those with the same sign and color that touch. Two cities can have a tram 1 each."""
    from shapely import STRtree
    from shapely.geometry import MultiLineString
    named = defaultdict(list)
    for id, parts in tracks.items():
        tags = relations[id][0]
        named[MODES[tags["route"]], short(tags)].append((id, MultiLineString(parts), color(tags, "")))
    out = []
    for same in named.values():
        group = list(range(len(same)))

        def top(i):
            while group[i] != i:
                i = group[i]
            return i
        tree = STRtree([s[1] for s in same])
        for i, (_, line, mine) in enumerate(same):
            for j in tree.query(line.buffer(0.003)):
                if j > i and (not mine or not same[j][2] or mine == same[j][2]) and line.distance(same[j][1]) < 0.003:
                    group[top(j)] = top(i)
        lines = defaultdict(list)
        for i, s in enumerate(same):
            lines[top(i)].append(s[0])
        out += lines.values()
    return out


# The plan: lines that share a track share its points

class Plan:
    """The points of all lines that were drawn so far, each with the direction of its track and the number of the line's part that
    first went there."""

    def __init__(self, reach):
        self.points, self.along, self.part, self.cells, self.reach = [], [], [], defaultdict(list), reach

    def add(self, point, along, part):
        self.points.append(point)
        self.along.append(along)
        self.part.append(part)
        return len(self.points) - 1

    def show(self, i):
        x, y = self.points[i]
        self.cells[int(x // 50), int(y // 50)].append(i)

    def near(self, point, along):
        """The closest point of a track that goes the same way or back."""
        best, off = None, self.reach ** 2
        x, y = point
        for a in range(int(x // 50) - 1, int(x // 50) + 2):
            for b in range(int(y // 50) - 1, int(y // 50) + 2):
                for i in self.cells.get((a, b), ()):
                    px, py = self.points[i]
                    d = (px - x) ** 2 + (py - y) ** 2
                    if d < off and abs(along[0] * self.along[i][0] + along[1] * self.along[i][1]) > 0.9:
                        best, off = i, d
        return best

    def draw(self, line, part):
        """Takes a line along the tracks that are there, and adds the others. Gives the numbers of its points."""
        tangents = np.gradient(line, axis=0)
        tangents /= np.maximum(np.hypot(*tangents.T), 1e-9)[:, None]
        on = [self.near(p, t) for p, t in zip(line.tolist(), tangents.tolist())]
        i = 0
        while i < len(on):
            j = i
            while j < len(on) and (on[j] is None) == (on[i] is None):
                j += 1
            if on[i] is not None and j - i < SHARED:
                on[i:j] = [None] * (j - i)
            i = j
        path, new = [], []
        for p, t, k in zip(line.tolist(), tangents.tolist(), on):
            if k is None:
                k = self.add(p, t, part)
                new.append(k)
            elif path and path[-1] != k and self.part[path[-1]] == self.part[k] and 1 < abs(path[-1] - k) < 15:
                step = 1 if k > path[-1] else -1
                path += range(path[-1] + step, k, step)
            if not path or path[-1] != k:
                path.append(k)
        for k in new:
            self.show(k)
        return path


def even(line):
    """A line with a point every few meters."""
    steps = np.hypot(*np.diff(line, axis=0).T)
    line, at = line[np.r_[True, steps > 0]], np.r_[0, np.cumsum(steps[steps > 0])]
    where = np.linspace(0, at[-1], max(2, int(at[-1] / STEP) + 1))
    return np.c_[np.interp(where, at, line[:, 0]), np.interp(where, at, line[:, 1])]


def smooth(values, over):
    """Each value with its neighbors' mean."""
    values = np.asarray(values, float)
    if len(values) < 3:
        return values
    over = min(over, len(values) - (1 - len(values) % 2))
    wide = np.pad(values, ((over // 2, over // 2), (0, 0)), mode="edge")
    return np.c_[tuple(np.convolve(wide[:, i], np.ones(over) / over, "valid") for i in range(values.shape[1]))]


def turned(plan, paths):
    """The direction of each part of the plan, 1 or -1, so that lines that go from one part to the next don't change sides."""
    both = defaultdict(int)
    for path in paths:
        for a, b in zip(path, path[1:]):
            if plan.part[a] != plan.part[b]:
                (ax, ay), (bx, by) = plan.points[a], plan.points[b]
                way = [np.sign(plan.along[i][0] * (bx - ax) + plan.along[i][1] * (by - ay)) for i in (a, b)]
                both[min(plan.part[a], plan.part[b]), max(plan.part[a], plan.part[b])] += way[0] * way[1]
    above = {}  # Each part's other part, and whether it is turned against it

    def top(p):
        sign = 1
        while p in above:
            p, s = above[p]
            sign *= s
        return p, sign
    for (a, b), votes in sorted(both.items(), key=lambda e: -abs(e[1])):
        (ta, sa), (tb, sb) = top(a), top(b)
        if ta != tb and votes:
            above[ta] = tb, sa * sb * (1 if votes > 0 else -1)
    return defaultdict(lambda: 1, {p: top(p)[1] for p in set(plan.part)})


class Map:
    """All lines of an area, as they are on the map."""

    def __init__(self, osm_data, colors={}):
        """`colors` has the colors of the boats that OpenStreetMap gives none."""
        self.relations, ways, self.stops, self.places, self.cities, self.piers, self.metro = osm_data
        self.name_stops()
        tracks = {id: parts for id in self.relations if (parts := track(id, self.relations, ways))}
        points = [p for parts in tracks.values() for part in parts for p in part]
        lat = sum(p[1] for p in points) / len(points) if points else 0
        self.scale = np.array([111195 * math.cos(math.radians(lat)), 111195])
        self.calls = {id: self.in_order(calls(id, self.relations, self.stops), parts) for id, parts in tracks.items()}
        for id in tracks:
            if self.relations[id][0]["route"] == "ferry" and len(self.calls[id]) < 2:
                self.calls[id] = self.at_piers(tracks[id], {p for kind, ref, _ in self.relations[id][1] if kind == "w" and ref in ways for p in (ways[ref][0], ways[ref][-1])})
        self.lines = []
        for ids in together(self.relations, tracks):
            if not any(len(self.calls[i]) > 1 for i in ids):
                continue  # Nobody can take it
            ids = sorted(ids, key=lambda i: (-sum(map(length, tracks[i])), i))
            tags = [self.relations[i][0] for i in ids]
            mode = MODES[tags[0]["route"]]
            self.lines.append({"id": f"r{min(ids)}", "ids": ids, "ref": short(tags[0]), "name": full(tags[0]), "mode": mode, "is_quiet": is_regional(tags), "network": (text(tags[0], "network", "operator", most=80) or "").split(";")[0].strip() or None,
                               "color": next(filter(None, (color(t, mode) for t in tags)), mode == "ferry" and colors.get(short(tags[0])) or COLORS[mode]), "tracks": [tracks[i] for i in ids]})
        digits = lambda ref: [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", ref)]
        self.lines.sort(key=lambda l: (ORDER.index(l["mode"]), l["is_quiet"], digits(l["ref"]), l["id"]))
        self.draw()
        # The ways of the boats that are lines now. The map has the others' only as ways
        self.boats = {ref for l in self.lines if l["mode"] == "ferry" for id in l["ids"] for kind, ref, _ in self.relations[id][1] if kind == "w"}
        self.find_stations()

    def name_stops(self):
        """Gives the stops without a name the one of their station, and takes the platform out of the others."""
        cells = defaultdict(list)
        for name, (x, y) in self.places.values():
            cells[int(x * 100), int(y * 100)].append((name, (x, y)))
        for key, (name, (x, y)) in self.stops.items():
            if name:
                self.stops[key] = PLATFORM.sub("", name) or name, (x, y)
            else:
                near = [(meters(p, (x, y)), n) for a in (-1, 0, 1) for b in (-1, 0, 1) for n, p in cells[int(x * 100) + a, int(y * 100) + b]]
                self.stops[key] = min(near)[1] if near and min(near)[0] < 300 else None, (x, y)

    def in_order(self, stops, parts):
        """A few relations list their stops in no order. Then they come as the track passes them."""
        from shapely.geometry import LineString, Point
        long = sum(map(length, parts))
        if len(stops) < 3 or len(parts) > 1 or length([p for _, p in stops]) < 1.2 * long:
            return stops
        track = LineString(self.flat(parts[0]))
        return sorted(stops, key=lambda s: track.project(Point(self.flat(s[1]))))

    def at_piers(self, parts, ends):
        """The stops of a boat whose relation has none. A way between two piers ends at both, and one that only passes a pier doesn't."""
        out = []
        for p in (p for part in parts for p in part if p in ends):
            off, name, at = min(((meters(p, at), name, at) for name, at in self.piers.values()), default=(PIER, None, None))
            if off < PIER and (not out or out[-1][1] != at):
                out.append((PLATFORM.sub("", name) or name, at))
        return out

    def flat(self, points):
        return np.asarray(points, float) * self.scale

    def round(self, points):
        return [(round(float(x), 6), round(float(y), 6)) for x, y in np.asarray(points) / self.scale]

    def draw(self):
        from shapely.geometry import LineString, MultiLineString
        self.plans, part = {name: Plan(reach) for name, reach in REACH.items()}, 0
        for line in self.lines:
            plan, line["paths"], done = self.plans[self.plan_of(line)], [], None
            for parts in line.pop("tracks"):
                fresh = []
                for p in map(self.flat, parts):
                    if done is None:
                        fresh.append(p)
                        continue
                    # The way back and the other branches only add what isn't drawn yet, and a little to join it
                    whole = LineString(p)
                    for piece in getattr(whole.difference(done), "geoms", [whole.difference(done)]):
                        if piece.length < 200:
                            continue
                        ends = sorted(whole.project(piece.interpolate(x, normalized=True)) for x in (0, 1))
                        ends = max(0, ends[0] - 250), min(whole.length, ends[1] + 250)
                        fresh.append(np.array([whole.interpolate(x).coords[0] for x in np.arange(ends[0], ends[1], STEP)]))
                for p in fresh:
                    if len(p) > 1 and len(p := even(p)) > 4:
                        part += 1
                        line["paths"].append(plan.draw(p, part))
                if line["paths"]:
                    done = MultiLineString([[plan.points[i] for i in path] for path in line["paths"] if len(path) > 1]).buffer(60)
        self.lines = [line for line in self.lines if line["paths"]]
        # Who goes where, in the same order everywhere
        self.users = {name: defaultdict(list) for name in self.plans}
        for n, line in enumerate(self.lines):
            for i in {i for path in line["paths"] for i in path}:
                self.users[self.plan_of(line)][i].append(n)
        self.loud = {name: {i: [n for n in users if not self.lines[n]["is_quiet"]] for i, users in points.items()} for name, points in self.users.items()}
        self.turns = {name: turned(plan, [p for l in self.lines if self.plan_of(l) == name for p in l["paths"]]) for name, plan in self.plans.items()}
        for n, line in enumerate(self.lines):
            plan, line["drawn"] = self.plans[self.plan_of(line)], []
            for path in line["paths"]:
                if len(path) < 3:
                    continue
                middle = smooth([plan.points[i] for i in path], 5)
                steps = np.gradient(middle, axis=0)
                slots = [[self.slot(n, i) * (1 if np.dot(steps[k], self.along(line, i)) >= 0 else -1)] for k, i in enumerate(path)]
                line["drawn"].append((middle, smooth(slots, TURN)[:, 0]))

    @staticmethod
    def plan_of(line):
        return line["mode"] if line["mode"] in REACH else "rail"

    def along(self, line, i):
        name = self.plan_of(line)
        return np.array(self.plans[name].along[i]) * self.turns[name][self.plans[name].part[i]]

    def slot(self, n, i):
        """A line's place among those at a point, from the middle to the right of the track's direction. The regional trains are
        all in the middle, below the others."""
        if self.lines[n]["is_quiet"]:
            return 0
        users = self.loud[self.plan_of(self.lines[n])][i]
        return (users.index(n) - (len(users) - 1) / 2) * min(1, WIDEST / len(users))

    def features(self):
        """The lines for the drawn map. Each feature has one slot, so where a line changes its slot it is many short ones."""
        from shapely.geometry import LineString
        for line in self.lines:
            for middle, slots in line["drawn"]:
                steps = np.round(slots * PARTS).astype(int)
                start = 0
                for i in range(1, len(steps) + 1):
                    if i == len(steps) or steps[i] != steps[start]:
                        points = middle[start:i + 1]
                        if len(points) > 1:
                            yield self.round(LineString(points).simplify(1).coords), {"id": line["id"], "ref": line["ref"][:16], "mode": "regional" if line["is_quiet"] else line["mode"],
                                                                                     "color": "#" + (QUIET if line["is_quiet"] else line["color"]), "slot": float(steps[start]) / PARTS}
                        start = i

    def badges(self):
        """Where the lines' signs are, with the zoom from which there is room for each. Lines that share a track take turns."""
        near = defaultdict(list)
        for s in self.stations:
            for x, y in (p["at"] for p in s["parts"]):
                near[int(x // 1000), int(y // 1000)].append((x, y))
        for name, plan in self.plans.items():
            for meters_apart, zoom in BADGES:
                every = meters_apart // STEP
                for i in range(every // 2, len(plan.points), every):
                    x, y = plan.points[i]
                    users = self.loud[name].get(i) or self.users[name].get(i)
                    close = (p for a in (-1, 0, 1) for b in (-1, 0, 1) for p in near[int(x // 1000) + a, int(y // 1000) + b])
                    if not users or any(math.dist(p, (x, y)) < min(900, meters_apart * 0.2) for p in close):
                        continue
                    line = self.lines[users[i // every % len(users)]]
                    yield self.round([(x, y)])[0], {"ref": line["ref"][:16], "mode": line["mode"], "color": "#" + (QUIET if line["is_quiet"] else line["color"]), "from": max(zoom, 11) if line["is_quiet"] else zoom, "id": line["id"]}

    # Stations

    def find_stations(self):
        """Puts the stops of all lines together that are one station, and says where on each line it is."""
        spots = {}  # (name, point) by line
        for n, line in enumerate(self.lines):
            line["ways"] = []
            for id in line["ids"]:
                way = []
                for name, point in self.calls[id]:
                    at = self.on(n, self.flat(point))
                    if at is not None:
                        way.append(spots.setdefault((n, name, at), len(spots)))
                line["ways"].append(way)
        spots = [{"line": n, "name": name, "i": i, "core": core(name, self.cities), "at": self.plans[self.plan_of(self.lines[n])].points[i], "plan": self.plan_of(self.lines[n])}
                 for n, name, i in spots]
        group = list(range(len(spots)))

        def top(i):
            while group[i] != i:
                i = group[i]
            return i
        cells = defaultdict(list)
        for i, a in enumerate(spots):
            x, y = (int(v // 450) for v in a["at"])
            for j in (j for dx in (-1, 0, 1) for dy in (-1, 0, 1) for j in cells[x + dx, y + dy]):
                b = spots[j]
                if (a["plan"] == "ferry") != (b["plan"] == "ferry"):
                    continue  # A pier is a place of its own, also in front of a station
                off, trams = math.dist(a["at"], b["at"]), (a["plan"] != "rail") + (b["plan"] != "rail")
                if off < (130 if trams == 2 else 450) and a["core"] == b["core"] or off < (130, 0, 60)[trams]:
                    group[top(i)] = top(j)
            cells[x, y].append(i)
        whole, self.stations, number = defaultdict(list), [], {}
        for i, s in enumerate(spots):
            whole[top(i)].append(s)
            s["n"] = i
        places, piers = defaultdict(list), defaultdict(list)
        for known, found in ((places, self.places), (piers, self.piers)):
            for id, (name, point) in found.items():
                x, y = self.flat(point)
                known[int(x // 500), int(y // 500)].append((id, name, core(name, self.cities), (x, y)))
        for spots in whole.values():
            spots.sort(key=lambda s: (ORDER.index(self.lines[s["line"]]["mode"]), s["line"]))
            (x, y), known = spots[0]["at"], piers if spots[0]["plan"] == "ferry" else places
            names = {s["core"] for s in spots}
            close = [(c not in names, math.dist(p, (x, y)), id, name) for dx in (-1, 0, 1) for dy in (-1, 0, 1) for id, name, c, p in known[int(x // 500) + dx, int(y // 500) + dy]]
            close = [c for c in sorted(close) if c[1] < (150 if c[0] else 500)]
            for s in spots:
                number[s["n"]] = len(self.stations)
            # A city's main station is "Hauptbahnhof" for its metro, but a train to there needs the city
            name = next((s["name"] for s in spots if s["core"] == "hauptbahnhof" and self.cities & set(plain(s["name"]).split())), spots[0]["name"])
            self.stations.append({"id": close[0][2] if close else None, "ids": [id for differs, off, id, _ in close if not differs or off < 60], "name": re.sub(r"\s*\([^)]*\)$", "", name), "at": (x, y), "parts": self.parts(spots),
                                  "lines": list(dict.fromkeys(self.lines[s["line"]]["id"] for s in spots)), "mode": self.lines[spots[0]["line"]]["mode"],
                                  "where": {s["line"]: s["at"] for s in reversed(spots)}})
        for n, line in enumerate(self.lines):
            line["ways"] = self.ways([[number[s] for s in way] for way in line["ways"]])

    def on(self, n, point):
        """The line's point that is closest to a stop, or None when the stop isn't at the line."""
        line = self.lines[n]
        if "all" not in line:
            line["all"] = np.array(sorted({i for path in line["paths"] for i in path}))
            line["at"] = np.array([self.plans[self.plan_of(line)].points[i] for i in line["all"]])
        off = np.hypot(*(line["at"] - point).T)
        k = int(off.argmin())
        return int(line["all"][k]) if off[k] < (600 if line["mode"] == "train" else 250) else None  # A station's point can be far from the end of its platforms

    def parts(self, spots):
        """A station has a mark on each bundle of lines: its middle, the slots it covers, and how it is turned."""
        out = []
        for s in spots:
            line = self.lines[s["line"]]
            along, slot = self.along(line, s["i"]), self.slot(s["line"], s["i"])
            part = next((p for p in out if p["plan"] == self.plan_of(line) and math.dist(p["at"], s["at"]) < 70 and abs(np.dot(p["along"], along)) > 0.8
                         and s["line"] in self.users[p["plan"]][p["i"]]), None)
            if part:
                if line["is_quiet"]:
                    continue  # It's below the others
                slot = self.slot(s["line"], part["i"])
                part["low"], part["high"] = min(part["low"], slot), max(part["high"], slot)
            elif not any(math.dist(p["at"], s["at"]) < 25 for p in out):
                out.append({"plan": self.plan_of(line), "i": s["i"], "at": s["at"], "along": along, "low": slot, "high": slot, "mode": line["mode"]})
        return out

    @staticmethod
    def ways(ways):
        """The stations of each branch of a line, the longest one first. They all start at the same end, and the way back has the
        same stations, so it isn't one."""
        out = []
        for stops in sorted(ways, key=lambda w: -len(set(w))):
            stops = [s for i, s in enumerate(stops) if i == 0 or s != stops[i - 1]]
            if len(stops) < 2:
                continue
            if out and stops[-1] in out[0] and stops[0] not in out[0]:
                stops.reverse()
            # In a city, the stops of the two directions can have different names
            if not any((new := len(set(stops) - set(other)) / len(set(stops))) <= 0.1 or new < 0.4 and {stops[0], stops[-1]} <= set(other) for other in out):
                out.append(stops)
        return out[:6]

    def drawn(self):
        """The IDs of all places that the marks on the map stand for."""
        return sorted({id for s in self.stations for id in s["ids"]})

    def marks(self):
        """The stations for the drawn map: a point for each part, and the lines that join them."""
        for s in self.stations:
            for k, p in enumerate(s["parts"]):
                about = {"mode": p["mode"], "low": round(p["low"] * 2) / 2, "high": round(p["high"] * 2) / 2, "turn": round(math.degrees(math.atan2(p["along"][0], p["along"][1])) / 3) * 3,
                         "lines": len(s["lines"]), **({"osm": s["id"]} if s["id"] else {})}
                if k == 0:
                    about["name"] = s["name"]
                yield self.round([p["at"]])[0], about

    def links(self):
        for s in self.stations:
            rest, done = s["parts"][1:], s["parts"][:1]
            while rest:
                a, b = min(((a, b) for a in done for b in rest), key=lambda e: math.dist(e[0]["at"], e[1]["at"]))
                rest.remove(b)
                done.append(b)
                if math.dist(a["at"], b["at"]) > 30:
                    yield self.round([a["at"], b["at"]]), {"mode": "link", "slot": 0.0}


def write_layers(map, folder):
    """The files that tiles/config.json names, for tilemaker. Trams come later than the others when someone zooms in."""
    def save(name, geometries):
        with open(os.path.join(folder, name), "w") as f:
            json.dump({"type": "FeatureCollection", "features": [{"type": "Feature", "properties": about, "geometry": {"type": kind, "coordinates": at}} for kind, at, about in geometries]},
                      f, ensure_ascii=False, separators=(",", ":"))
    lines, marks = list(map.features()) + list(map.links()), list(map.marks())
    badges = list(map.badges())
    is_late = lambda about: about["mode"] in ("tram", "link")
    save("railways.geojson", [("LineString", at, a) for at, a in lines if not is_late(a)])
    save("railways-late.geojson", [("LineString", at, a) for at, a in lines if is_late(a)])
    save("badges.geojson", [("Point", at, a) for at, a in badges if a["from"] < 12 and not is_late(a)])
    save("badges-late.geojson", [("Point", at, a) for at, a in badges if a["from"] >= 12 or is_late(a)])
    save("stations.geojson", [("Point", at, a) for at, a in marks if not is_late(a)])
    save("stations-late.geojson", [("Point", at, a) for at, a in marks if is_late(a)])


def build(map, area, out_path):
    from shapely.geometry import LineString, MultiLineString, box
    from shapely.prepared import prep
    inside = prep(area.get("border") or box(*area["bbox"]))
    if os.path.exists(out_path):
        os.remove(out_path)
    db = sqlite3.connect(out_path)
    db.executescript("""
        PRAGMA page_size=4096;
        CREATE TABLE line(id TEXT PRIMARY KEY, ref TEXT, mode TEXT, color TEXT, west REAL, south REAL, east REAL, north REAL, data TEXT) WITHOUT ROWID;
        CREATE TABLE station(n INTEGER PRIMARY KEY, id TEXT, name TEXT, lat REAL, lon REAL, lines TEXT);
        CREATE TABLE place(id TEXT, n INTEGER, PRIMARY KEY(id, n)) WITHOUT ROWID;
    """)
    used, count = set(), defaultdict(int)
    for n, line in enumerate(map.lines):
        parts = [map.round(LineString(middle).simplify(2).coords) for middle, _ in line["drawn"]]
        if not inside.intersects(MultiLineString(parts)):
            continue
        ways = []
        for stops in line["ways"]:
            used |= set(stops)
            # The station's place on this line, which can be far from its middle
            at = [map.round([map.stations[s]["where"].get(n, map.stations[s]["at"])])[0] for s in stops]
            ways.append([[s, round(y, 5), round(x, 5)] for s, (x, y) in zip(stops, at)])
        data = {"id": line["id"], "ref": line["ref"], "mode": line["mode"], "color": line["color"], "network": line["network"], "name": line["name"], "line": [polyline(p) for p in parts], "ways": ways}
        xs, ys = [p[0] for part in parts for p in part], [p[1] for part in parts for p in part]
        db.execute("INSERT INTO line VALUES(?,?,?,?,?,?,?,?,?)", (line["id"], line["ref"], line["mode"], line["color"], min(xs), min(ys), max(xs), max(ys),
                                                             json.dumps({k: v for k, v in data.items() if v is not None}, ensure_ascii=False, separators=(",", ":"))))
        count[line["mode"]] += 1
    for n in sorted(used):
        s = map.stations[n]
        x, y = map.round([s["at"]])[0]
        db.execute("INSERT INTO station VALUES(?,?,?,?,?,?)", (n, s["id"], s["name"], y, x, json.dumps(s["lines"])))
        db.executemany("INSERT INTO place VALUES(?,?)", [(id, n) for id in sorted({*s["ids"], *filter(None, [s["id"]])})])
    db.commit()
    db.execute("VACUUM")
    db.close()
    print(f"  railways.sqlite: {dict(count) or 'no lines'}, {len(used)} stations, {os.path.getsize(out_path) / 1e6:.1f} MB", flush=True)
