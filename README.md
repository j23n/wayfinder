# Wayfinder — Offline-First OSM Maps App for iOS (Starter Bundle)

A starter kit for building the app described in [`docs/TECHNICAL_PLAN.md`](docs/TECHNICAL_PLAN.md):
OSM maps, offline walk / bike / car / public-transit navigation, bookmarks, semantic search,
and place reviews (ATProto / Bluesky pattern).

## What's in here

```
wayfinder-starter/
├── project.yml              XcodeGen spec → generates Wayfinder.xcodeproj
├── Makefile                 one-command region bundle build
├── App/Sources/             SwiftUI app source (compiles with stubs marked TODO(integration))
│   ├── Models/              Place, Bookmark, Review, RegionManifest
│   ├── Regions/            region store + resumable downloader
│   ├── Map/                 MapLibre wrapper + local tile server (MBTiles/PMTiles → loopback HTTP)
│   ├── Search/              hybrid search: FTS5 keyword + embedding vectors + RRF fusion
│   ├── Routing/             Router protocol + Valhalla on-device integration point
│   ├── Transit/             offline GTFS routing stub (Mobroute plan documented)
│   ├── Bookmarks/           GRDB store + KML/GeoJSON export + CloudKit sync stub
│   └── Reviews/             local cache + offline outbox + ATProto client + lexicon
├── scripts/
│   ├── build_region.sh      orchestrates the full region pipeline (run on your Mac/server)
│   ├── valhalla/            valhalla config + graph tile build
│   └── search/              build_search_index.py (FTS5 + optional embeddings)
├── style/wayfinder-light.json   MapLibre style for OpenMapTiles-schema tiles
├── schemas/                 region manifest JSON schema + draft ATProto review lexicon
└── docs/                    TECHNICAL_PLAN.md + DATA_PIPELINE.md
```

## Quickstart (app)

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
2. Generate the project: `xcodegen generate`
3. Open `Wayfinder.xcodeproj`, resolve packages (MapLibre, GRDB, valhalla-mobile), run on a device.

The app compiles and runs with stubbed routing/search data. Integration points are marked
`// TODO(integration)` with pointers to the exact upstream docs. The two real integration
tasks are:

- **Routing**: wire `ValhallaRouter` to the `valhalla-mobile` Swift package (route action against
  on-device tiles). See `App/Sources/Routing/ValhallaRouter.swift`.
- **Tiles**: the local tile server serves MBTiles today; swap in the protomaps PMTiles Swift
  reader for single-file regions. See `App/Sources/Map/TileServer.swift`.

## Quickstart (region data)

Run on your Mac or a build server (needs internet):

```bash
brew install tilemaker
# valhalla: build from source or use the valhalla-mobile docker image
pip install osmium sentence-transformers   # for the search index

make region REGION=berlin        # produces dist/berlin.wayfinderpack
```

Then drop the `.wayfinderpack` onto the simulator / Files app, or serve it over the network
for the in-app downloader. Full details: [`docs/DATA_PIPELINE.md`](docs/DATA_PIPELINE.md).

## Feature status in this starter

| Feature | State |
|---|---|
| OSM map rendering, offline | Working path: MapLibre + loopback tile server + bundled style |
| Region downloads | Downloader with resume + SHA-256 verification; UI stub |
| Keyword search | Working against `search.sqlite` (FTS5, trigram, typo-tolerant) |
| Semantic search | Fusion ranker implemented; needs embeddings in the index (builder supports it) |
| Walk/bike/car routing | Protocol + UI ready; valhalla-mobile wiring is the marked TODO |
| Transit routing | Stub; Mobroute-via-gomobile plan documented in-file |
| Bookmarks | Working store + KML/GeoJSON export; CloudKit sync stubbed |
| Reviews | Local cache + outbox working; ATProto client skeleton + draft lexicon included |

## Reviews: ATProto note

The draft lexicon in `schemas/review.lexicon.json` uses a placeholder NSID (`app.wayfinder.*`).
Before shipping, **coordinate with cartes.app** (the French open-source OSM map that has run
ATProto place reviews since October 2025): aligning with their review record type means your
iOS app displays their existing review corpus on day one, and your users' reviews are readable
by every other app in the ATmosphere. Their code lives on Codeberg (`cartes/web`).

## Licensing

- Your app code: choose your own (Apache-2.0 suggested).
- Map data: OpenStreetMap, ODbL 1.0 — attribution "© OpenStreetMap contributors" required.
- tilemaker is AGPL-3.0 — it only runs in your **build pipeline**, which is fine for a
  distributed app, but do not vendor its code into the app.
- Valhalla: LGPL-2.1. MapLibre: BSD-2. GRDB: MIT. Check each dependency's terms before release.
