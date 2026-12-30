#!/usr/bin/env bash
# Builds Valhalla graph tiles from an OSM extract, for on-device routing
# via the valhalla-mobile Swift package.
#
# Usage: build_tiles.sh <input.osm.pbf> <output_dir>
#
# Prerequisites, either:
#  - valhalla built from source with its tools on PATH
#    (valhalla_build_config, valhalla_build_tiles), or
#  - docker (e.g. colima on macOS); the script then runs the official
#    valhalla image. Override with VALHALLA_DOCKER_IMAGE.
set -euo pipefail

PBF="${1:?input pbf}"
OUT="${2:?output dir}"
PBF_ABS="$(cd "$(dirname "$PBF")" && pwd)/$(basename "$PBF")"
OUT_ABS="$(cd "$(dirname "$OUT")" 2>/dev/null && pwd)/$(basename "$OUT")" || OUT_ABS="$PWD/$(basename "$OUT")"
mkdir -p "$OUT"
OUT_ABS="$(cd "$OUT" && pwd)"

mkdir -p "$OUT"

if command -v valhalla_build_config >/dev/null && command -v valhalla_build_tiles >/dev/null; then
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
else
  IMAGE="${VALHALLA_DOCKER_IMAGE:-ghcr.io/valhalla/valhalla:latest}"
  echo "▶ valhalla not on PATH; using docker image $IMAGE"
  docker run --rm \
    -v "$PBF_ABS":/input.osm.pbf:ro \
    -v "$OUT_ABS":/out \
    --entrypoint bash \
    "$IMAGE" -ceu '
      valhalla_build_config \
        --mjolnir-tile-dir /out/tiles \
        --mjolnir-time-zone "" \
        --mjolnir-traffic-extract "" \
        --mjolnir-hierarchy "" \
        --mjolnir-shortcut "" \
        > /out/valhalla.json
      valhalla_build_tiles -c /out/valhalla.json /input.osm.pbf
    '
fi

# Tar the tile dir: the region pack ships routing.tar, consumed directly by
# valhalla-mobile's tileExtractTar. Entry names must be RELATIVE TO the tiles
# directory (e.g. 2/000/753/073.gph) — the same layout valhalla_build_extract
# produces — no "tiles/" prefix.
( cd "$OUT/tiles" && find . -type f -name '*.gph' | sed 's|^\./||' \
    | tar -cf "$OUT/routing.tar" -T - )

echo "✓ routing tiles → $OUT/routing.tar"
