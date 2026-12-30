#!/usr/bin/env bash
#
# Wayfinder region bundle builder.
# Produces dist/<region>.wayfinderpack — a zip with manifest.json + layers.
#
# Usage:
#   scripts/build_region.sh [--tiles-only|--routing-only|--search-only|--transit-only] \
#       REGION_ID GEOFABRIK_PBF_URL WORK_DIR DIST_DIR MAX_ZOOM
#
# Prerequisites (run on your Mac or a build server, internet required):
#   brew install tilemaker                                    # vector tiles
#   valhalla built from source, or the valhalla docker image  # routing tiles
#   pip install osmium sentence-transformers                   # search index
#   mobsql (https://git.sr.ht/~mil/mobsql)                     # transit, optional
set -euo pipefail

MODE="all"
if [[ "${1:-}" == --* ]]; then
  MODE="${1#--}"; MODE="${MODE%-only}"; shift
fi

REGION="${1:?region id, e.g. berlin}"
PBF_URL="${2:?geofabrik pbf url}"
WORK="${3:?work dir}"
DIST="${4:?dist dir}"
ZOOMS="${5:-0-14}"

mkdir -p "$WORK" "$DIST"
PBF="$WORK/input.osm.pbf"

# 1) Fetch the OSM extract
if [[ ! -s "$PBF" ]]; then
  echo "▶ downloading $PBF_URL"
  curl -L --fail -o "$PBF" "$PBF_URL"
fi

# 1b) Optional bbox clip (city/town packs from a bigger Geofabrik extract):
#     BBOX="minLon,minLat,maxLon,maxLat" — also written into the manifest.
if [[ -n "${BBOX:-}" ]] && command -v osmium >/dev/null; then
  echo "▶ clipping to bbox $BBOX"
  osmium extract --overwrite --complete-ways -b "$BBOX" "$PBF" "$PBF.clipped"
  mv "$PBF.clipped" "$PBF"
fi

# 2) Vector tiles (OpenMapTiles schema, MBTiles)
if [[ "$MODE" == "all" || "$MODE" == "tiles" ]]; then
  echo "▶ tilemaker → $WORK/map.mbtiles (z$ZOOMS)"
  # tilemaker ships an OpenMapTiles-compatible config + process.lua in its repo.
  # If you cloned tilemaker: TILEMAKER_DIR=/path/to/tilemaker
  TILEMAKER_DIR="${TILEMAKER_DIR:?set TILEMAKER_DIR to your tilemaker checkout}"
  tilemaker --input "$PBF" \
           --output "$WORK/map.mbtiles" \
           --config "$TILEMAKER_DIR/config.json" \
           --process "$TILEMAKER_DIR/process.lua" \
           --store "$WORK/tilestore"
fi

# 3) Routing graph (Valhalla tiles)
if [[ "$MODE" == "all" || "$MODE" == "routing" ]]; then
  echo "▶ valhalla build_tiles → $WORK/routing/"
  bash "$(dirname "$0")/valhalla/build_tiles.sh" "$PBF" "$WORK/routing"
  # The manifest expects routing.tar at the work root.
  mv "$WORK/routing/routing.tar" "$WORK/routing.tar"
fi

# 4) Search index (FTS5 + embeddings)
if [[ "$MODE" == "all" || "$MODE" == "search" ]]; then
  echo "▶ search index → $WORK/search.sqlite"
  python3 "$(dirname "$0")/search/build_search_index.py" \
      --pbf "$PBF" --out "$WORK/search.sqlite" \
      ${EMBEDDINGS:+--embeddings}
fi

# 5) Transit (optional, metro regions with a GTFS feed)
if [[ "$MODE" == "all" || "$MODE" == "transit" ]]; then
  if [[ -n "${GTFS_FEED:-}" ]]; then
    echo "▶ mobsql → $WORK/transit.sqlite (feed $GTFS_FEED)"
    mobsql -f "$GTFS_FEED" -o "$WORK/transit.sqlite" || echo "  (transit skipped: mobsql failed)"
  else
    echo "▶ transit skipped (set GTFS_FEED=<mobility database id>)"
  fi
fi

# 6) Reviews snapshot placeholder (filled by the ATProto firehose indexer later)
if [[ "$MODE" == "all" ]]; then
  python3 - "$WORK/reviews.sqlite" <<'EOF'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE IF NOT EXISTS review (
  id TEXT PRIMARY KEY, osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL,
  rating INTEGER NOT NULL, text TEXT NOT NULL,
  author_did TEXT, author_handle TEXT,
  created_at TEXT NOT NULL, synced_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_review_place ON review(osm_type, osm_id);
""")
db.commit()
print("▶ reviews snapshot schema created")
EOF
fi

# 7) Manifest + pack
if [[ "$MODE" == "all" ]]; then
  echo "▶ packaging $DIST/$REGION.wayfinderpack"
  python3 - "$WORK" "$DIST" "$REGION" <<'EOF'
import hashlib, json, os, subprocess, sys, datetime
work, dist, region = sys.argv[1], sys.argv[2], sys.argv[3]

# Bounding box from the (optional) clip step; fall back to the whole world.
bbox = [float(x) for x in os.environ.get("BBOX", "-180,-90,180,90").split(",")]
bbox = bbox + [-180.0, -90.0, 180.0, 180.0][len(bbox):]

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

layers = {}
for key, fname in [("map", "map.mbtiles"), ("routing", "routing.tar"),
                  ("search", "search.sqlite"), ("transit", "transit.sqlite"),
                  ("reviews", "reviews.sqlite")]:
    path = os.path.join(work, fname)
    if os.path.exists(path):
        layers[key] = {"file": fname, "version": "1",
                       "sha256": sha256(path), "bytes": os.path.getsize(path)}

manifest = {
    "id": region, "name": region.title(), "schemaVersion": 1,
    "osmDataTimestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "boundingBox": bbox,
    "layers": layers,
}
with open(os.path.join(work, "manifest.json"), "w") as f:
    json.dump(manifest, f, indent=2)

out = os.path.join(dist, f"{region}.wayfinderpack")
# Zip only the manifest and the layers it references — not the whole work dir
# (which also holds the .osm.pbf extract, the untarred routing/ tiles and
# tilemaker's tilestore).
files = [os.path.join(work, "manifest.json")] + \
       [os.path.join(work, layer["file"]) for layer in layers.values()]
subprocess.run(["zip", "-q", "-j", out] + files, check=True)
print(f"✓ {out} ({os.path.getsize(out) / 1e6:.0f} MB)")
EOF
fi
