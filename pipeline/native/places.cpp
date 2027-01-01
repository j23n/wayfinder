// Reads what places.py needs from an OpenStreetMap file: places file.osm.pbf settings.txt > rows
//
// The settings are the area's box and the meters of a degree each way, on one line, and then one of these on each line:
//   border <the area's shape as WKB in hex>
//   rule <key>=<value>      what makes something a place, from kinds.json
//   notable <key>=<value>   the same for something with a name and an article on Wikipedia or an entry in Wikidata. The value
//                           can be *
//   town <value>            what makes a `place` a town
//   area <key>              an area without any of these isn't read, so that plain houses are left out
//   relation <key>          the same for areas that are drawn as relations
//
// A row ends with 0x1E and its fields are separated by 0x1F, which OpenStreetMap's text can't have:
//   P  ID, square meters, longitude, latitude, flags, town, then each tag's key and value
//   N  street, house number, given town, longitude, latitude, 0, town
//   S  street, meters, kind of road, longitude, latitude, 0, town, then its wikidata, wikipedia and bridge
//   T  ID, longitude, latitude, 0, town, then the tags of a town, a district or a square
//   L  ID, meters, longitude, latitude, 0, town, then the tags of a notable line, such as a river's or a bridge's
// The flags are those in places.py.
#include <osmium/area/assembler.hpp>
#include <osmium/area/multipolygon_manager.hpp>
#include <osmium/geom/wkb.hpp>
#include <osmium/handler/node_locations_for_ways.hpp>
#include <osmium/index/map/sparse_mem_array.hpp>
#include <osmium/io/pbf_input.hpp>
#include <osmium/io/xml_input.hpp>
#include <osmium/tags/matcher.hpp>
#include <osmium/visitor.hpp>
#include <geos_c.h>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
using namespace std;
static double W, S, E, N, KX, KY;
static GEOSContextHandle_t G;
template <class T> static T* must(T* x) { if (!x) throw runtime_error("GEOS can't work with a shape"); return x; }
static const GEOSPreparedGeometry* border = nullptr;
typedef unordered_map<string, unordered_set<string>> Rules;  // key -> values
static Rules rules, notable;
static unordered_set<string> town_values;

static bool inside(double lon, double lat) { return W <= lon && lon <= E && S <= lat && lat <= N && (!border || GEOSPreparedContainsXY_r(G, border, lon, lat) == 1); }
static const char* tag(const osmium::TagList& t, const char* k) { const char* v = t.get_value_by_key(k); return v ? v : ""; }
static bool is(const char* v, initializer_list<const char*> of) { for (auto x : of) if (!strcmp(v, x)) return true; return false; }
static bool fits(const osmium::TagList& t, const Rules& rules) {
    for (const auto& x : t) {
        auto r = rules.find(x.key());
        if (r == rules.end()) continue;
        string v = x.value();
        if (r->second.count("*") && v != "no") return true;
        for (size_t a = 0; a <= v.size();) {
            size_t b = v.find(';', a); if (b == string::npos) b = v.size();
            size_t i = a, j = b; while (i < j && isspace((unsigned char)v[i])) i++; while (j > i && isspace((unsigned char)v[j - 1])) j--;
            if (r->second.count(v.substr(i, j - i))) return true;
            a = b + 1;
        }
    }
    return false;
}
static bool has_article(const osmium::TagList& t) { return *tag(t, "wikidata") || *tag(t, "wikipedia"); }
static bool is_notable(const osmium::TagList& t) { return *tag(t, "name") && has_article(t) && fits(t, notable); }
static bool kind(const osmium::TagList& t) {
    if (!strcmp(tag(t, "disused"), "yes") || !strcmp(tag(t, "abandoned"), "yes")) return false;
    return fits(t, rules) || is_notable(t);
}
static bool town(const osmium::TagList& t) { return *tag(t, "name") && town_values.count(tag(t, "place")); }

struct Shapes {  // Finds shapes near a point
    vector<GEOSGeometry*> all; vector<const GEOSPreparedGeometry*> ready; GEOSSTRtree* tree = nullptr;
    void build() { tree = GEOSSTRtree_create_r(G, 10); ready.assign(all.size(), nullptr); for (size_t i = 0; i < all.size(); i++) GEOSSTRtree_insert_r(G, tree, must(all[i]), (void*)(i + 1)); }
    template <class F> void near(double x, double y, double d, F f) {
        GEOSGeometry* box = GEOSGeom_createRectangle_r(G, x - d, y - d, x + d, y + d);
        function<void(size_t)> g = f;
        GEOSSTRtree_query_r(G, tree, box, [](void* item, void* u) { (*(function<void(size_t)>*)u)((size_t)item - 1); }, &g);
        GEOSGeom_destroy_r(G, box);
    }
    const GEOSPreparedGeometry* prep(size_t i) { if (!ready[i]) ready[i] = must(GEOSPrepare_r(G, all[i])); return ready[i]; }
    bool any(GEOSGeometry* p, double x, double y, double d) {
        bool found = false;
        near(x, y, d, [&](size_t i) { if (!found) found = (d > 0 ? GEOSPreparedDistanceWithin_r(G, prep(i), p, d) : GEOSPreparedIntersects_r(G, prep(i), p)) == 1; });
        return found;
    }
};
static Shapes water, parks, loud, views, communes;
static vector<string> commune_names;
struct Town { string name; double lon, lat; }; static vector<Town> big;
struct Row { char type; string head, tail; double lon, lat; };
static vector<Row> rows;

static string num(double v) { char b[32]; snprintf(b, sizeof b, "%.17g", v); return b; }
static string field(const char* k, const char* v) { return string("\x1f") + k + '\x1f' + v; }
static string all(const osmium::TagList& t) { string s; for (const auto& x : t) { s += '\x1f'; s += x.key(); s += '\x1f'; s += x.value(); } return s; }
static void add(const string& osm, const osmium::TagList& t, double lon, double lat, double size, bool is_kind) {
    bool number = *tag(t, "addr:housenumber") && *tag(t, "addr:street");
    if ((!number && !is_kind) || !inside(lon, lat)) return;
    if (number) rows.push_back({'N', string(tag(t, "addr:street")) + '\x1f' + tag(t, "addr:housenumber") + '\x1f' + tag(t, "addr:city"), "", lon, lat});
    if (is_kind) rows.push_back({'P', osm + '\x1f' + num(size), all(t), lon, lat});
}
static GEOSGeometry* moved(const GEOSGeometry* g) {
    return GEOSGeom_transformXY_r(G, g, [](double* x, double* y, void*) { *x = (*x - W) * KX; *y = (*y - S) * KY; return 1; }, nullptr);
}

// A river's article is often only on the relation that holds all of it
struct Rivers : osmium::handler::Handler {
    unordered_map<osmium::object_id_type, string> articles;  // way -> tags
    void relation(const osmium::Relation& o) {
        const auto& t = o.tags();
        if (strcmp(tag(t, "type"), "waterway") || !has_article(t)) return;
        string s; for (auto k : {"wikidata", "wikipedia"}) if (*tag(t, k)) s += field(k, tag(t, k));
        for (const auto& m : o.members()) if (m.type() == osmium::item_type::way) articles.emplace(m.ref(), s);
    }
};
static Rivers rivers;

struct Main : osmium::handler::Handler {
    void node(const osmium::Node& o) {
        const auto& t = o.tags(); if (t.empty()) return;
        double lon = o.location().lon(), lat = o.location().lat();
        string id = "n" + to_string(o.id());
        add(id, t, lon, lat, 0, kind(t));
        if (!strcmp(tag(t, "tourism"), "viewpoint")) views.all.push_back(GEOSGeom_createPointFromXY_r(G, (lon - W) * KX, (lat - S) * KY));
        const char* p = tag(t, "place");
        if (town(t) && inside(lon, lat)) {
            rows.push_back({'T', id, all(t), lon, lat});
            if (is(p, {"city", "town", "village"})) big.push_back({tag(t, "name"), lon, lat});
        }
    }
    void way(const osmium::Way& o) {
        const auto& t = o.tags();
        const char *hw = tag(t, "highway"), *ww = tag(t, "waterway"), *name = tag(t, "name");
        bool river = is(ww, {"river", "canal"}) && !is(tag(t, "tunnel"), {"yes", "culvert"});
        bool noisy = is(hw, {"motorway", "trunk", "primary", "secondary", "motorway_link", "trunk_link", "primary_link"});
        bool street = *hw && *name && !is(hw, {"proposed", "construction", "platform"});
        // What is drawn as an outline is in Areas. A railway's bridges have the whole line's article
        auto whole = *ww && !has_article(t) ? rivers.articles.find(o.id()) : rivers.articles.end();
        bool known = !o.is_closed() && *name && !t.has_key("railway") && fits(t, notable) && (has_article(t) || whole != rivers.articles.end());
        if (!river && !noisy && !street && !known) return;
        vector<osmium::Location> p; for (const auto& n : o.nodes()) if (n.location().valid()) p.push_back(n.location());
        if (p.size() < 2) return;
        auto line = [&] {
            auto* c = GEOSCoordSeq_create_r(G, p.size(), 2);
            for (size_t i = 0; i < p.size(); i++) GEOSCoordSeq_setXY_r(G, c, i, (p[i].lon() - W) * KX, (p[i].lat() - S) * KY);
            return GEOSGeom_createLineString_r(G, c);
        };
        if (river) water.all.push_back(line());
        if (noisy) loud.all.push_back(line());
        auto mid = p[p.size() / 2];
        if ((street || known) && inside(mid.lon(), mid.lat())) {
            auto* g = line(); double length; GEOSLength_r(G, g, &length); GEOSGeom_destroy_r(G, g);
            string article; for (auto k : {"wikidata", "wikipedia", "bridge"}) if (*tag(t, k)) article += field(k, tag(t, k));
            if (street) rows.push_back({'S', string(name) + '\x1f' + num(length) + '\x1f' + hw, article, mid.lon(), mid.lat()});
            if (known) rows.push_back({'L', "w" + to_string(o.id()) + '\x1f' + num(length), all(t) + (whole != rivers.articles.end() ? whole->second : ""), mid.lon(), mid.lat()});
        }
    }
};
struct Areas : osmium::handler::Handler {
    osmium::geom::WKBFactory<> factory; GEOSWKBReader* reader = GEOSWKBReader_create_r(G);
    vector<string> relation_keys;
    void area(const osmium::Area& o) {
        const auto& t = o.tags();
        if (!o.from_way()) { bool ok = false; for (auto& k : relation_keys) ok = ok || t.has_key(k.c_str()); if (!ok) return; }
        const char *nat = tag(t, "natural"), *leis = tag(t, "leisure"), *land = tag(t, "landuse");
        bool wet = is(nat, {"water", "beach"}) || !strcmp(tag(t, "waterway"), "riverbank");
        bool green = is(leis, {"park", "garden", "nature_reserve"}) || is(land, {"forest", "recreation_ground", "village_green"}) || !strcmp(nat, "wood");
        bool admin = !strcmp(tag(t, "boundary"), "administrative") && !strcmp(tag(t, "admin_level"), "8");
        bool is_kind = kind(t), is_town = town(t), wanted = is_kind || is_town || t.has_key("addr:housenumber");
        if (!wet && !green && !admin && !wanted) return;
        string wkb; try { wkb = factory.create_multipolygon(o); } catch (const osmium::geometry_error&) { return; }
        auto* g = GEOSWKBReader_read_r(G, reader, (const unsigned char*)wkb.data(), wkb.size());
        if (!g || GEOSisEmpty_r(G, g)) return;
        auto* m = must(moved(g)); double size; GEOSArea_r(G, m, &size);
        if (wet && size > 400) water.all.push_back(GEOSTopologyPreserveSimplify_r(G, m, 3));
        if (green && size > 1500) parks.all.push_back(GEOSTopologyPreserveSimplify_r(G, m, 3));
        if (admin) { communes.all.push_back(GEOSGeom_clone_r(G, m)); commune_names.push_back(tag(t, "name")); }
        if (wanted && !(!strcmp(nat, "water") && !*tag(t, "name"))) {
            auto* c = must(GEOSPointOnSurface_r(G, g)); double x, y; GEOSGeomGetX_r(G, c, &x); GEOSGeomGetY_r(G, c, &y); GEOSGeom_destroy_r(G, c);
            string id = (o.from_way() ? "w" : "r") + to_string(o.orig_id());
            add(id, t, x, y, size, is_kind);
            if (is_town && inside(x, y)) rows.push_back({'T', id, all(t), x, y});
        }
        GEOSGeom_destroy_r(G, m); GEOSGeom_destroy_r(G, g);
    }
};

int main(int count, char** argv) try {
    if (count != 3) { cerr << "places file.osm.pbf settings.txt" << endl; return 2; }
    G = GEOS_init_r();
    ifstream in(argv[2]);
    if (!(in >> W >> S >> E >> N >> KX >> KY)) throw runtime_error("the settings can't be read");
    osmium::TagsFilter filter{false}; Areas areas; string what, line;
    getline(in, line);
    while (getline(in, line)) {
        size_t a = line.find(' '); what = line.substr(0, a); string rest = line.substr(a + 1);
        if (what == "border") { auto* r = GEOSWKBReader_create_r(G); border = must(GEOSPrepare_r(G, must(GEOSWKBReader_readHEX_r(G, r, (const unsigned char*)rest.data(), rest.size())))); }
        else if (what == "rule" || what == "notable") { size_t b = rest.find('='); (what == "rule" ? rules : notable)[rest.substr(0, b)].insert(rest.substr(b + 1)); }
        else if (what == "town") town_values.insert(rest);
        else if (what == "area") filter.add_rule(true, rest);
        else if (what == "relation") areas.relation_keys.push_back(rest);
    }
    for (auto& v : rules["building"]) filter.add_rule(true, "building", v);
    filter.add_rule(true, osmium::TagMatcher{"building", osmium::StringMatcher::substring{";"}});
    osmium::io::File file{argv[1]};
    osmium::area::MultipolygonManager<osmium::area::Assembler> manager{osmium::area::AssemblerConfig{}, filter};
    osmium::relations::read_relations(file, manager);
    { osmium::io::Reader reader{file, osmium::osm_entity_bits::relation, osmium::io::read_meta::no}; osmium::apply(reader, rivers); reader.close(); }
    osmium::index::map::SparseMemArray<osmium::unsigned_object_id_type, osmium::Location> index;
    osmium::handler::NodeLocationsForWays<decltype(index)> locations{index}; locations.ignore_errors();
    osmium::io::Reader reader{file, osmium::io::read_meta::no};
    Main main;
    osmium::apply(reader, locations, main, manager.handler([&](osmium::memory::Buffer&& b) { osmium::apply(b, areas); }));
    reader.close();
    for (auto* s : {&water, &parks, &loud, &views, &communes}) s->build();
    ios::sync_with_stdio(false);
    for (auto& r : rows) {
        double x = (r.lon - W) * KX, y = (r.lat - S) * KY;
        auto* p = GEOSGeom_createPointFromXY_r(G, x, y);
        int flags = r.type != 'P' ? 0 : water.any(p, x, y, 70) | parks.any(p, x, y, 0) << 1 | !loud.any(p, x, y, 120) << 2 | views.any(p, x, y, 150) << 3;
        size_t first = communes.all.size();
        communes.near(x, y, 0, [&](size_t i) { if (i < first && GEOSPreparedContains_r(G, communes.prep(i), p) == 1) first = i; });
        string city;
        if (first < communes.all.size()) city = commune_names[first];
        else { double best = 1e99; for (auto& t : big) { double a = t.lat - r.lat, b = (t.lon - r.lon) * 0.72, d = a * a + b * b; if (d < best) best = d, city = t.name; } }
        GEOSGeom_destroy_r(G, p);
        cout << r.type << '\x1f' << r.head << '\x1f' << num(r.lon) << '\x1f' << num(r.lat) << '\x1f' << flags << '\x1f' << city << r.tail << '\x1e';
    }
    cout.flush();
    return cout ? 0 : 1;
} catch (const exception& e) {
    cerr << e.what() << endl;
    return 1;
}
