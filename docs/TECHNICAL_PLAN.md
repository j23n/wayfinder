
# Wayfinder (working title) — Offline-First OSM Maps App for iOS

**Goal:** a privacy-first, fully offline iOS maps app powered by OpenStreetMap, with walk / bike / car / public-transit navigation, bookmarks, semantic search, and place reviews.

---

## 1. Feature checklist → what the ecosystem offers today

| Your requirement | Verdict | Best available building block |
|---|---|---|
| OSM maps, offline | ✅ Solved | MapLibre GL Native (iOS) + PMTiles vector tiles generated with tilemaker |
| Walk / bike / car navigation, offline | ✅ Solved | Valhalla embedded on-device via `valhalla-mobile` (SwiftPM static library) |
| Public transit navigation, offline | ⚠️ Feasible, hardest part | Mobroute (Go, CSA algorithm on GTFS SQLite) — needs iOS bridging, or a Swift reimplementation |
| Bookmarks / favorites | ✅ Trivial (local) | Local store + iCloud sync; KML/GeoJSON import/export for interop |
| Semantic search | ⚠️ Novel, no off-the-shelf | Hybrid: SQLite FTS5 + libpostal + precomputed embedding vectors searched on-device |
| Reviews | ✅ Feasible, no own backend needed | ATProto review records (the cartes.app pattern): reviews live in each user's Bluesky/Eurosky account, keyed to OSM objects |
| Elevation / terrain | ✅ Solved | Valhalla `height` action + Terrarium hillshade PMTiles |
| Voice guidance | ✅ Solved | AVSpeechSynthesizer + Valhalla's localized instruction strings |

---

## 2. Ecosystem survey — the open-source map stack

### 2.1 Inspiration: full offline apps that already exist

- **Organic Maps** (iOS/Android, C++ core) — the closest existing product to this vision: worldwide offline OSM maps, offline routing for car/bike/walk, bookmarks, built-in OSM editor, zero tracking. Its architecture (custom `Drape` renderer with Metal/Vulkan, own routing engine, own search, `.mwm` map format) is excellent prior art but tightly coupled to its codebase; we borrow ideas, not code. https://github.com/organicmaps/organicmaps
- **OsmAnd** — the other heavyweight: `.obf` binary format (multi-zoom tiles + routing graph + POI index in one file), custom Highway-Hierarchy routing. Shows that one bundled file per region is the right UX for offline. https://osmand.net
- **Cartograph Maps** — proves native BRouter offline routing on iOS is shippable. https://www.cartograph.eu
- **Transito / Mobroute** — proves on-device GTFS transit routing (CSA over SQLite) works on mobile. https://mr.lrdu.org/transito/
- **BRouter** — gold standard for bike routing quality (elevation-aware, many profiles); now has its own iOS app and offline data files. https://brouter.de

### 2.2 Map rendering

- **MapLibre GL Native (iOS)** — Metal-backed vector tile renderer, C++ core with Swift/ObjC API, MapLibre style spec (layers, sprites, glyphs), offline region packs + ambient cache. The pragmatic choice: battle-tested, styleable, and can sideload PMTiles/MBTiles as a custom source so *everything* can come from local files. https://maplibre.org/maplibre-native/
- **Drape (Organic Maps)** — beautiful and fully offline, but embedded in the Organic Maps codebase; not packaged as a reusable library.
- **Tile generation: tilemaker** — builds OpenMapTiles-schema vector tiles directly from `.osm.pbf` (no PostGIS needed) into MBTiles or **PMTiles**. PMTiles is ideal for offline distribution: one file, HTTP-range-style random access, no server. https://github.com/systemed/tilemaker
- **Styles:** start from OpenMapTiles-compatible styles (e.g. OMT base style, Protomaps-derived themes), forked into light/dark/outdoor variants. Glyphs (font PBFs) and sprites bundled per region.

### 2.3 Routing (walk / bike / car)

- **Valhalla** — the key discovery. `Rallista/valhalla-mobile` builds Valhalla 3.9.x as a **static iOS library via Swift Package Manager**, exposing `route` (turn-by-turn), `trace_route` / `trace_attributes` (map matching), `height` (elevation sampling) and `sources_to_targets` (matrix) — all running **entirely against pre-parsed tiles on the device**. It has auto/bicycle/pedestrian costing models with dozens of options (surface penalties, hill avoidance for bikes, etc.). https://github.com/Rallista/valhalla-mobile
- **BRouter** — optional second engine for premium bike routing (SRTM/LiDAR elevation model, `brouter` routing data files downloadable per region); C++/Java core, embeddable.
- **GraphHopper / OSRM** — excellent but JVM/server-oriented; not embeddable on iOS. Skip.
- **OsmAnd HH routing** — in-app engine, not a library. Skip.

**Recommendation:** Valhalla via `valhalla-mobile` as the single engine for walk/bike/car. It keeps one tile pipeline, one API, and its `height` action gives elevation profiles for free.

### 2.4 Public transit (the hard one)

- **Mobroute** (Go library, used by Transito) — downloads GTFS feeds (1,500+ available via MobilityData), ETLs them into SQLite via Mobsql, then runs the **CSA (Connection Scan Algorithm)** on-device. Routing works fully offline after the initial GTFS download. Go compiles to iOS via `gomobile`, so this can be wrapped as an iOS framework — it's the fastest path to real offline transit routing. https://git.sr.ht/~mil/mobroute
- **Alternative:** reimplement CSA + RAPTOR in Swift over the same SQLite schema. More work, but removes the Go toolchain from the build and gives full control (e.g. mixing walking legs from Valhalla with transit legs in one itinerary).
- **Data:** GTFS static feeds from the MobilityData catalog, bundled per metro as compressed SQLite. Real-time (GTFS-RT) is explicitly out of scope for v1 — offline-first.

**Recommendation:** v1 embeds Mobroute via gomobile; v2 evaluates a native Swift CSA/RAPTOR for mixed-mode itineraries (walk → transit → walk with Valhalla walking legs).

### 2.5 Search: keyword + semantic

There is no production-grade on-device OSM geocoder library for iOS today. Photon and Nominatim (the two standard OSM geocoders) are JVM/Postgres server software — too heavy for a phone. The Organic Maps approach (build a compact search index offline, ship it with the map) is the proven pattern. We replicate it with portable parts:

1. **Build-time index** (runs on a server/CI, not the phone): extract POIs + addresses from the OSM extract into a **SQLite** database with:
   - **FTS5** full-text table (name, category, address), with unicode normalization + typo tolerance via trigram tokenizer;
   - **libpostal** (C library, statistical NLP address parser, embeds fine on iOS) used at build time to normalize addresses, and optionally on-device for parsing user queries; https://github.com/openvenues/libpostal
   - **precomputed embeddings**: at build time, run a small multilingual sentence-embedding model (e.g. a distilled multilingual MiniLM) over "name + category + key tags" for every POI, store the vectors (float16, ~100–300 KB per 10k POIs) in the SQLite file.
2. **On-device query time**: hybrid retrieval —
   - FTS5 + category synonym tables for exact/typo matches ("café near me");
   - **semantic vector search**: embed the *query* on-device. Two options: Apple's **NaturalLanguage** `NLEmbedding`/`NLContextualEmbedding` (multilingual, on-device, free) or a quantized Core ML MiniLM. Then cosine similarity over the region's vectors (brute force is fine up to ~100k POIs; add HNSW or use `sqlite-vec` for bigger regions).
   - Reciprocal-rank fusion of both lists + distance/visibility boost = final ranking.
3. **Reverse geocoding** comes from the same SQLite (nearest POI + address interpolation from OSM addr data).

This delivers true semantic search ("quiet place to work with good coffee", "steep MTB trail", "dog-friendly bakery") fully offline — a genuine differentiator no offline map app has today.

### 2.6 Reviews

- **OSM cannot host reviews**: the ODbL/ODC community guidelines keep the database factual; star ratings and opinions are out of scope.
- **OpenPlaceReviews** — the main earlier open review project for OSM places, **discontinued in June 2023**. https://github.com/OpenPlaceReviews
- **Mangrove Reviews (Open Reviews Association)** — an open, signed review standard (MaReSt: reviews as signed JWTs, Apache-2.0 server, full open-data sync). Solid, but suffers the cold-start problem: a new review corpus growing from zero. https://open-reviews.net/standard/

**The ATProto option (recommended):** since October 2025, the French open-source OSM map **cartes.app** runs a production review system on **Bluesky's AT Protocol** (v2 live, source on Codeberg). The design is exactly what this app needs:

- A review is a **record written into the user's own ATProto account** (their PDS at Bluesky, Eurosky, or any federated provider), attached to an OSM object instead of a timeline post. Users sign in with an existing Bluesky/Eurosky account — no new account to create, and the ~40M-user Bluesky base solves the cold-start problem that killed OpenPlaceReviews and stalls Mangrove.
- **Users own their data**: records are portable across PDS providers, and any other app can read and display the same reviews (cartes.app explicitly wants Comaps/Mappy to reuse them). ATProto lexicons exist precisely so multiple apps share one record type — aligning with cartes.app's review lexicon means our iOS app inherits their existing review corpus on day one.
- **No backend of ours**: posting goes to the user's PDS via ATProto OAuth; reading is either per-place queries or a small firehose/Jetstream indexer keyed by OSM type/id (a cheap hobby-scale service, or reuse cartes.app's index if they expose one).
- **Moderation**: ATProto's Ozone tooling exists for label-based moderation; public-by-default data means anyone can run competing moderation views.
- **Bonus, Dec 2026**: ATProto **Spaces** (private per-user storage, beta) can hold private data like the user's bookmark list, syncable across apps — a candidate replacement for CloudKit bookmark sync later.
- Prior art #2: the **Cheeseburger Database** (cheeseburger.world) indexes burger reviews posted to Bluesky — same pattern, proving the firehose-indexing approach works.

**Offline-first client behavior (either backend):**
- reviews render from the local SQLite cache bundled per region / fetched when online;
- new reviews are written locally to an outbox table and synced when connectivity returns;
- conflict-free by design (reviews are append-only, ratings are aggregates);
- with no account or no connectivity, reviews are read-only.

This is the only feature that touches the network, and it does so without us operating a review database at all.

### 2.7 Bookmarks / favorites

- Local-first: `Bookmark` entities (osm ref or coordinate, name, tags, folders) in SQLite/SwiftData, with **iCloud CloudKit sync** (free, no server of ours).
- Import/export: KML and GeoJSON (interop with Organic Maps, OsmAnd, Google Earth).

---

## 3. Recommended architecture

```mermaid
flowchart TD
  subgraph BuildPipeline["Build-time pipeline (CI server)"]
    PBF["Geofabrik .osm.pbf extract"] --> TM["tilemaker"]
    PBF --> VH["valhalla build-tiles"]
    PBF --> SI["Search index builder (FTS5 + libpostal + embeddings)"]
    TM --> PMT["PMTiles vector tiles + style + glyphs"]
    GTFS["MobilityData GTFS feeds"] --> MOB["Mobsql ETL → transit SQLite"]
    PMT --> BUNDLE["Region bundle (.wayfinderpack)"]
    VH --> BUNDLE
    SI --> BUNDLE
    MOB --> BUNDLE
  end
  BUNDLE --> CDN["Distribution (signed, resumable downloads)"]
  CDN --> APP
  subgraph APP["iOS app (SwiftUI)"]
    UI["SwiftUI UI + design system"]
    ML["MapLibre GL Native (Metal)"]
    RV["Valhalla (valhalla-mobile, in-process)"]
    TR["Mobroute (gomobile)"]
    SE["Search service (FTS5 + vector cosine)"]
    DB["GRDB / SQLite: bookmarks, outbox, reviews cache"]
    SYNC["Review sync client (outbox)"]
    TTS["AVSpeechSynthesizer"]
  end
  UI --> ML
  UI --> RV
  UI --> TR
  UI --> SE
  UI --> DB
  SYNC --> DB
  SYNC --> ATP["ATProto / Bluesky PDS (review records, cartes.app lexicon) + place index"]
```

### Region bundle format

One signed `.zip`-like container per region (country/state/metro):

| Layer | Contents | Typical size (France-scale) |
|---|---|---|
| `map.pmtiles` | vector tiles z0–z14 | 4–8 GB (country), 100–600 MB (metro) |
| `style/` | light/dark/outdoor style JSON + sprites + glyphs | ~5 MB |
| `routing.valhalla.tar` | Valhalla graph tiles | ~1–2 GB (country) |
| `search.sqlite` | FTS5 + embeddings + addresses | 50–300 MB |
| `transit.sqlite` | GTFS-derived (metro regions only) | 10–150 MB |
| `reviews.sqlite` | cached reviews snapshot | 5–20 MB |
| `manifest.json` | versions, checksums, license attribution | <1 KB |

Metro-scale bundles (the default download unit, like Organic Maps) land around **300 MB–1.5 GB**, stored in app container + user-visible "Manage downloads" screen.

### Key iOS decisions

- **UI:** SwiftUI, iOS 17+; map screen hosts `MLMapView` via UIViewRepresentable.
- **Storage:** GRDB (SQLite) for everything structured; region bundles unpacked to the app container.
- **Navigation session:** foreground service + `BGTaskScheduler` refresh; location via `CLLocationManager` with SIMD-smoothed camera; Valhalla `trace_attributes` for off-route detection and re-routing entirely offline.
- **Voice:** AVSpeechSynthesizer reading Valhalla's `Instruction` strings (Valhalla ships localized phrase tables).
- **Licensing/attribution:** OSM data is ODbL → "© OpenStreetMap contributors" required on map and in about; app code Apache-2.0 possible; review content CC-BY.
- **Privacy posture:** no analytics by default, no account required except for posting reviews (via an existing Bluesky/Eurosky ATProto account); all search/transit/routing runs on-device.

---

## 4. Gaps, risks & mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Transit coverage is only as good as local GTFS feeds | Some cities have no/poor feeds | Show per-metro coverage in the download UI (Mobroute already tracks feed quality); position transit as "where data exists" |
| gomobile bridge for Mobroute on iOS is the least-proven link | Build/runtime friction | Prototype in week 1; fallback is a Swift CSA over the same SQLite schema |
| Vector tile build infra for whole countries is heavy | CI cost, long builds | Start with metro bundles; tilemaker is single-binary and parallelizes well; OSM extracts from Geofabrik |
| Semantic search quality depends on embedding model | Mismatched results | Ship with FTS as the always-on baseline; embeddings only re-rank/augment; evaluate with a small labeled query set per region |
| Reviews cold start (empty database) | Feature feels dead | Adopt/align with the cartes.app ATProto review lexicon: inherit their corpus and interop; users post via existing Bluesky/Eurosky accounts; OSM-derived "facts" cards (hours, cuisine, wheelchair) complement opinions |
| App size / App Store limits | Download friction | On-demand region downloads (never bundle maps in the IPA), App Store 4 GB per region cap respected |
| Valhalla tile freshness | Stale routing | Region manifest carries data timestamp; "update region" flow re-downloads only changed layers |

---

## 5. Roadmap

**Phase 0 — Spike (2 weeks)**
- Build one metro bundle end-to-end (tilemaker + valhalla tiles + FTS index) for, say, Berlin or Paris.
- Run `valhalla-mobile` in a test app: route + turn-by-turn + height on device.
- gomobile prototype of Mobroute on iOS.

**Phase 1 — MVP (3–4 months)**
- MapLibre rendering with a custom light/dark style, region download manager.
- Offline walk/bike/car navigation with voice.
- Keyword search (FTS5) + bookmarks with iCloud sync.
- Place pages with OSM facts (hours, cuisine, wheelchair, website).

**Phase 2 — Differentiators (3 months)**
- Semantic search (embeddings + fusion ranking).
- Offline transit routing (Mobroute), metro bundles.
- Reviews via ATProto (Bluesky/Eurosky login, cartes.app lexicon), offline cache + outbox sync.
- Outdoor style + hillshade, GPX import/export.

**Phase 3 — Polish**
- BRouter as optional bike engine, OSM editing (like Organic Maps), CarPlay, widgets, watch companion.

---

## 6. Component shortlist (the "package it" answer)

| Concern | Component | License |
|---|---|---|
| Rendering | MapLibre GL Native iOS | BSD-2 |
| Vector tiles | tilemaker → PMTiles | tilemaker AGPL-3.0 (server-side only, fine) / pmtiles BSD |
| Routing + elevation | Valhalla via valhalla-mobile | LGPL-2.1 (Valhalla) |
| Bike routing (opt.) | BRouter | MIT |
| Transit | Mobroute / Mobsql | MIT |
| Address parsing | libpostal | Apache-2.0 |
| On-device DB | GRDB + SQLite FTS5 | MIT |
| Vector search | sqlite-vec or brute-force cosine | MIT |
| On-device embeddings | Apple NaturalLanguage / Core ML MiniLM | — |
| Reviews | ATProto custom lexicon (cartes.app pattern) + Jetstream/firehose index | open, source on Codeberg |
| Bookmarks sync | CloudKit | — |
| Voice | AVSpeechSynthesizer | — |
| Map data | OpenStreetMap (Geofabrik extracts) | ODbL |

**Bottom line:** every feature on your list can be packaged into one app, with offline transit being the one that needs real engineering (a Go bridge) and reviews now needing none at all: the ATProto pattern (proven by cartes.app) gives you a decentralized review system with user-owned data, interop, and no backend of yours to operate.