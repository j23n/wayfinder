#!/usr/bin/env bash
# Builds Valhalla graph tiles from an OSM extract, for on-device routing
# via the valhalla-mobile Swift package.
#
# Usage: build_tiles.sh <input.osm.pbf> <output_dir>
#
# Prerequisites: valhalla built from source (https://github.com/valhalla/valhalla)
# with its tools on PATH (valhalla_build_config, valhalla_build_tiles, valhalla_build_extract).
set -euo pipefail

PBF="${1:?input pbf}"
OUT="${2:?output dir}"
HERE="$(cd "$(dirname "$0")" && pwd)"

mkdir -p "$OUT"

# Minimal mjolnir config; the app only needs the graph tiles.
valhalla_build_config \
  --mjolnir-tile-dir "$OUT/tiles" \
  --mjolnir-time-zone "" \
  --mjolnir-traffic-extract "" \
  --mjolnir-hierarchy "" \
  --mjolnir-shortcut "" \
  > "$OUT/valhalla.json"

# Build routing tiles (auto + pedestrian + bicycle costing all live in the same graph).
valhalla_build_tiles -c "$OUT/valhalla.json" "$PBF"

# Tar the tile dir: the region pack ships routing.tar, consumed directly by
# valhalla-mobile's tileExtractTar. Entry names must be RELATIVE TO the tiles
# directory (e.g. 2/000/753/073.gph) — the same layout valhalla_build_extract
# produces — no "tiles/" prefix.
( cd "$OUT/tiles" && find . -type f -name '*.gph' | sed 's|^\./||' \
    | tar -cf "$OUT/routing.tar" -T - )

echo "✓ routing tiles → $OUT/routing.tar"
