// Cuts a drawn map's tiles at a border: cut map.mbtiles border.txt
//
// border.txt has the border's rings, a point on each line and an empty line between two rings. The points are in Mercator's
// measure of the whole world, from 0 to 1 and down from the north. A tile keeps a little beyond its own edge.
#include "clipper2/clipper.h"
#include <protozero/pbf_reader.hpp>
#include <protozero/pbf_writer.hpp>
#include <sqlite3.h>
#include <zlib.h>
#include <array>
#include <cmath>
#include <fstream>
#include <functional>
#include <iostream>
#include <sstream>
using namespace std; using namespace Clipper2Lib;
static const double BUFFER = 0.05;  // What a tile holds beyond its own edge, at most, as a part of its size
static string unzip(const string& d) {
    if (d.size() < 2 || (unsigned char)d[0] != 0x1f || (unsigned char)d[1] != 0x8b) return d;
    z_stream z{}; inflateInit2(&z, 31); z.next_in = (Bytef*)d.data(); z.avail_in = d.size(); string out; char b[65536]; int r;
    do { z.next_out = (Bytef*)b; z.avail_out = sizeof b; r = inflate(&z, Z_NO_FLUSH); out.append(b, sizeof b - z.avail_out); } while (r == Z_OK);
    inflateEnd(&z); if (r != Z_STREAM_END) throw runtime_error("a tile can't be read"); return out;
}
static string zip(const string& d) {
    z_stream z{}; deflateInit2(&z, 9, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY); string out(deflateBound(&z, d.size()) + 32, 0);
    z.next_in = (Bytef*)d.data(); z.avail_in = d.size(); z.next_out = (Bytef*)out.data(); z.avail_out = out.size(); deflate(&z, Z_FINISH); out.resize(z.total_out); deflateEnd(&z); return out;
}
static void copy(protozero::pbf_reader& from, protozero::pbf_writer& to) {
    auto tag = from.tag();
    if (from.wire_type() == protozero::pbf_wire_type::varint) to.add_uint64(tag, from.get_uint64()); else to.add_bytes(tag, from.get_view());
}
struct Pen {  // Writes a feature's geometry
    vector<uint32_t> out; int64_t x = 0, y = 0;
    void go(const Point64& p) { out.push_back(protozero::encode_zigzag32(p.x - x)); out.push_back(protozero::encode_zigzag32(p.y - y)); x = p.x; y = p.y; }
    void line(const Path64& p, bool ring) {
        out.push_back(1 | 1 << 3); go(p[0]); out.push_back(2 | (p.size() - 1) << 3);
        for (size_t i = 1; i < p.size(); i++) go(p[i]);
        if (ring) out.push_back(7 | 1 << 3);
    }
    void ring(Path64 p, bool hole) { if (p.size() < 3) return; if ((Area(p) > 0) == hole) reverse(p.begin(), p.end()); line(p, true); }
};
// Each outer ring and then its holes. An area in a hole is one of its own
static void polygons(const PolyTree64& t, Pen& pen) {
    for (auto& outer : t) {
        pen.ring(outer->Polygon(), false);
        for (auto& hole : *outer) pen.ring(hole->Polygon(), true);
        for (auto& hole : *outer) polygons(*hole, pen);
    }
}
// The rings or lines of a feature
static Paths64 read(protozero::iterator_range<protozero::pbf_reader::const_uint32_iterator> g) {
    Paths64 out; int64_t x = 0, y = 0;
    for (auto i = g.begin(); i != g.end();) {
        uint32_t c = *i++, n = c >> 3; c &= 7;
        if (c == 7) continue;
        while (n--) { x += protozero::decode_zigzag32(*i++); y += protozero::decode_zigzag32(*i++); if (c == 1) out.emplace_back(); out.back().emplace_back(x, y); }
    }
    return out;
}
static bool within(const Paths64& area, const Point64& p) { bool in = false; for (auto& r : area) { auto w = PointInPolygon(p, r); if (w == PointInPolygonResult::IsOn) return true; if (w == PointInPolygonResult::IsInside) in = !in; } return in; }
static bool crosses(const Paths64& area, const Rect64& b) {  // Whether an edge of the area may touch the box
    for (auto& r : area) for (size_t i = 0, j = r.size() - 1; i < r.size(); j = i++) {
        if (max(r[i].x, r[j].x) < b.left || min(r[i].x, r[j].x) > b.right || max(r[i].y, r[j].y) < b.top || min(r[i].y, r[j].y) > b.bottom) continue;
        auto side = [&](int64_t x, int64_t y) { double s = double(r[j].x - r[i].x) * (y - r[i].y) - double(r[j].y - r[i].y) * (x - r[i].x); return (s > 0) - (s < 0); };
        int s = side(b.left, b.top) + side(b.right, b.top) + side(b.left, b.bottom) + side(b.right, b.bottom);
        if (abs(s) < 4) return true;
    }
    return false;
}
static string cut(const string& data, const function<Paths64(int)>& area_for) {
    string out; protozero::pbf_writer tile{out}; protozero::pbf_reader t{data};
    while (t.next(3)) {
        auto view = t.get_view(); int extent = 4096;
        { protozero::pbf_reader l{view}; while (l.next(5)) extent = l.get_uint32(); }
        Paths64 area = area_for(extent); string layer; bool any = false;
        protozero::pbf_writer w{layer}; protozero::pbf_reader l{view};
        while (l.next()) {
            if (l.tag() != 2) { // Everything but features stays as it is
                copy(l, w);
                continue;
            }
            auto fv = l.get_view(); int type = 0; Paths64 g;
            { protozero::pbf_reader f{fv}; while (f.next()) { if (f.tag() == 3) type = f.get_enum(); else if (f.tag() == 4) g = read(f.get_packed_uint32()); else f.skip(); } }
            if (g.empty()) continue;
            Rect64 b = GetBounds(g);
            if (!crosses(area, b)) { if (within(area, {(b.left + b.right) / 2, (b.top + b.bottom) / 2})) { w.add_bytes(2, fv); any = true; } continue; }
            Pen pen;
            if (type == 1) {
                Path64 in; for (auto& p : g) for (auto& q : p) if (within(area, q)) in.push_back(q);
                if (!in.empty()) { pen.out.push_back(1 | in.size() << 3); for (auto& p : in) pen.go(p); }
            } else {
                Clipper64 c; PolyTree64 tree; Paths64 lines;
                c.AddClip(area);
                if (type == 2) c.AddOpenSubject(g); else c.AddSubject(g);
                c.Execute(ClipType::Intersection, FillRule::EvenOdd, tree, lines);
                polygons(tree, pen);
                for (auto& p : lines) if (p.size() > 1) pen.line(p, false);
            }
            if (pen.out.empty()) continue;
            string feature; protozero::pbf_writer fw{feature}; protozero::pbf_reader f{fv};
            while (f.next()) { if (f.tag() == 4) { fw.add_packed_uint32(4, pen.out.begin(), pen.out.end()); f.skip(); } else copy(f, fw); }
            w.add_bytes(2, feature); any = true;
        }
        if (any) tile.add_bytes(3, layer);
    }
    return out;
}
int main(int count, char** a) {
    if (count != 3) { cerr << "cut map.mbtiles border.txt" << endl; return 2; }
    PathsD border(1); { ifstream in(a[2]); string line; while (getline(in, line)) { if (line.empty()) { border.emplace_back(); continue; } istringstream s(line); double x, y; s >> x >> y; border.back().emplace_back(x, y); } if (border.back().empty()) border.pop_back(); }
    sqlite3* db;
    if (border.empty() || sqlite3_open_v2(a[1], &db, SQLITE_OPEN_READWRITE, 0) || sqlite3_exec(db, "BEGIN", 0, 0, 0)) { cerr << "the map or its border can't be read" << endl; return 1; }
    sqlite3_stmt *all, *get, *put, *del;
    sqlite3_prepare_v2(db, "SELECT zoom_level, tile_column, tile_row FROM tiles", -1, &all, 0);
    sqlite3_prepare_v2(db, "SELECT tile_data FROM tiles WHERE zoom_level=?1 AND tile_column=?2 AND tile_row=?3", -1, &get, 0);
    sqlite3_prepare_v2(db, "UPDATE tiles SET tile_data=?4 WHERE zoom_level=?1 AND tile_column=?2 AND tile_row=?3", -1, &put, 0);
    sqlite3_prepare_v2(db, "DELETE FROM tiles WHERE zoom_level=?1 AND tile_column=?2 AND tile_row=?3", -1, &del, 0);
    vector<array<int, 3>> tiles; while (sqlite3_step(all) == SQLITE_ROW) tiles.push_back({sqlite3_column_int(all, 0), sqlite3_column_int(all, 1), sqlite3_column_int(all, 2)});
    int changed = 0;
    for (auto [z, x, row] : tiles) {
        double n = pow(2, z); int y = n - 1 - row;
        auto area_for = [&, x = x](int extent) {
            Paths64 p; for (auto& r : border) { Path64 q; q.reserve(r.size()); for (auto& v : r) q.emplace_back(int64_t(llround((v.x * n - x) * extent)), int64_t(llround((v.y * n - y) * extent))); q = TrimCollinear(q); if (!q.empty()) p.push_back(q); }
            int64_t b = llround(extent * BUFFER); return RectClip(Rect64(-b, -b, extent + b, extent + b), p);
        };
        Paths64 whole = area_for(4096); double side = 4096 + 2 * llround(4096 * BUFFER);
        if (whole.size() == 1 && abs(Area(whole[0])) == side * side) continue;  // The tile is inside
        auto bind = [z = z, x = x, row = row](sqlite3_stmt* s) { sqlite3_reset(s); sqlite3_bind_int(s, 1, z); sqlite3_bind_int(s, 2, x); sqlite3_bind_int(s, 3, row); };
        bind(get); sqlite3_step(get); string out;
        if (!whole.empty()) out = cut(unzip(string((const char*)sqlite3_column_blob(get, 0), sqlite3_column_bytes(get, 0))), area_for);
        sqlite3_reset(get);
        if (out.empty()) { bind(del); sqlite3_step(del); } else { out = zip(out); bind(put); sqlite3_bind_blob(put, 4, out.data(), out.size(), SQLITE_TRANSIENT); if (sqlite3_step(put) != SQLITE_DONE) { cerr << sqlite3_errmsg(db) << endl; return 1; } }
        changed++;
    }
    for (auto* s : {all, get, put, del}) sqlite3_finalize(s);
    if (sqlite3_exec(db, "COMMIT", 0, 0, 0) || sqlite3_exec(db, "VACUUM", 0, 0, 0)) { cerr << sqlite3_errmsg(db) << endl; return 1; }
    cout << "  trimmed " << changed << " tiles" << endl;
}
