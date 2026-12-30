# Region Data Pipeline

How a `.wayfinderpack` is built, from a raw OSM extract to a bundle the app installs.

```
Geofabrik .osm.pbf ──┬── tilemaker ──────────────► map.mbtiles      (vector tiles, OMT schema)
                    ├── valhalla_build_tiles ───► routing.tar       (routing graph tiles)
                    ├── build_search_index.py ──► search.sqlite     (FTS5 + embeddings)
                    ├── mobsql (optional) ──────► transit.sqlite    (GTFS → SQLite)
                    └── firehose indexer ───────► reviews.sqlite    (ATProto review cache)
                                     manifest.json + zip ──► <region>.wayfinderpack
```

## 0. Prerequisites

```bash
brew install tilemaker xcodegen zip
pip install osmium sentence-transformers numpy

# Valhalla (routing tile builder) — build from source once:
#   https://github.com/valhalla/valhalla — needs cmake, protobuf, spatialite, etc.
# or use the docker image: docker run -v $PWD:/data ghcr.io/valhalla/valhalla:latest

# mobsql (transit, optional): https://git.sr.ht/~mil/mobsql
```

## 1. Build a region

```bash
make region REGION=berlin \
     GEOFABRIK=https://download.geofabrik.de/europe/germany/berlin-latest.osm.pbf
# → dist/berlin.wayfinderpack
```

What happens (see `scripts/build_region.sh`):

1. **Fetch** the `.osm.pbf` extract from Geofabrik.
2. **Vector tiles**: `tilemaker` with its bundled OpenMapTiles `config.json` + `process.lua`
   → `map.mbtiles`, zooms 0–14. Set `TILEMAKER_DIR` to your tilemaker checkout.
3. **Routing**: `valhalla_build_tiles` → graph tiles tarred as `routing.tar`. One graph
   serves auto, bicycle and pedestrian costing.
4. **Search**: `build_search_index.py` → `search.sqlite`:
   - `place` table (all named POIs, coordinates, category, address, semantic hints),
   - `place_fts` (FTS5, trigram tokenizer → typo tolerance in any language),
   - `embedding` (float16 vectors). **The app's query embedder must use the same
     model**: run `swift scripts/search/embed_places.swift --db search.sqlite
     --language <lang>` on a Mac — it embeds with the same NaturalLanguage
     `NLContextualEmbedding` (mean-pooled, L2-normalized) the app uses at query
     time. The Python `--embeddings` flag uses MiniLM instead: a different
     embedding space that will not match on-device queries.
5. **Transit** (optional): `GTFS_FEED=<id> make transit` runs mobsql against a
   MobilityData feed → `transit.sqlite`.
6. **Reviews snapshot**: schema-only placeholder; your firehose/Jetstream indexer
   fills it with ATProto review records (see below).
7. **Manifest + zip**: SHA-256 per layer → `manifest.json` → `<region>.wayfinderpack`.

## 2. Getting the pack onto a device

- Development: AirDrop / Files app → the Settings screen's import (the app registers
  `.wayfinderpack`), or `xcrun simctl push` for the simulator... actually for the
  simulator: drag the file into it, then Files → share → Wayfinder.
- Production: host the packs behind any static file host / CDN; `RegionDownloader`
  fetches with resume + checksum verification. Ship a `regions.json` index
  (id, name, URL, sha256, bytes) — the same manifest format.

## 3. Reviews data flow (ATProto)

```
user writes review ──► local outbox (reviews.sqlite) ──► when online ──► com.atproto.repo.createRecord
                                                                          on the user's PDS
app region snapshot ◄── place index service (Jetstream/firehose listener, keyed by OSM id)
```

- Align your record type with cartes.app's review lexicon before shipping
  (`schemas/review.lexicon.json` has the draft; coordinate via https://codeberg.org/cartes/web).
- The indexer is the only server-side piece: a small daemon subscribing to the
  firehose, filtering your (shared) review collection, writing `reviews.sqlite`
  snapshots per region. cartes.app may already expose an index you can consume.

## 4. Sizing expectations (metro region, Berlin-scale)

| Layer | Size |
|---|---|
| map.mbtiles (z0–14) | 250–600 MB |
| routing.tar | 150–400 MB |
| search.sqlite (no embeddings) | 15–40 MB |
| search.sqlite (+ embeddings) | +25–80 MB |
| transit.sqlite | 10–80 MB |

Country-scale builds work the same way but need a real server (tilemaker and
valhalla parallelize well; expect hours for France/Germany at z14).

## 5. Update strategy

- Every layer is versioned in the manifest; re-run the pipeline with a fresh
  Geofabrik extract and publish a new pack.
- The app compares `osmDataTimestamp` and layer versions to offer "update region".
- For incremental updates later: PMTiles supports HTTP-range patching per tile;
  Valhalla tiles regenerate wholesale (they're small enough).
