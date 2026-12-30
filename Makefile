# Wayfinder region build pipeline.
# Run on your Mac or a build server with internet access.

REGION ?= berlin
GEOFABRIK ?= https://download.geofabrik.de/europe/germany/berlin-latest.osm.pbf
WORK ?= build/$(REGION)
DIST ?= dist
ZOOMS ?= 0-14

.PHONY: region clean fetch tiles routing search transit

region: fetch tiles routing search
	@bash scripts/build_region.sh "$(REGION)" "$(GEOFABRIK)" "$(WORK)" "$(DIST)" "$(ZOOMS)"

fetch:
	@mkdir -p "$(WORK)"
	@test -s "$(WORK)/input.osm.pbf" || curl -L -o "$(WORK)/input.osm.pbf" "$(GEOFABRIK)"

tiles: fetch
	@bash scripts/build_region.sh --tiles-only "$(REGION)" "$(GEOFABRIK)" "$(WORK)" "$(DIST)" "$(ZOOMS)"

routing: fetch
	@bash scripts/build_region.sh --routing-only "$(REGION)" "$(GEOFABRIK)" "$(WORK)" "$(DIST)" "$(ZOOMS)"

search: fetch
	@bash scripts/build_region.sh --search-only "$(REGION)" "$(GEOFABRIK)" "$(WORK)" "$(DIST)" "$(ZOOMS)"

transit:
	@bash scripts/build_region.sh --transit-only "$(REGION)" "$(GEOFABRIK)" "$(WORK)" "$(DIST)" "$(ZOOMS)"

clean:
	rm -rf build dist
