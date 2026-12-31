# The offline maps

`pipeline/build.py <area>` makes one area's map from OpenStreetMap and the area's timetables. The areas are in `areas.json`.

```sh
pip install osmium shapely pyshp pyvalhalla
pipeline/build.py gordes                       # downloads the OpenStreetMap extract first
pipeline/build.py gordes --osm file.osm.pbf    # uses one you have
pipeline/build.py gordes --only timetable      # builds one part again
```

It needs [tilemaker](https://github.com/systemed/tilemaker) 3, [osmium-tool](https://osmcode.org/osmium-tool/) and [GDAL](https://gdal.org) (`gdal-bin`) on the `PATH`. `TILEMAKER` may name another tilemaker. An area takes a few minutes. The result goes into `App/Maps/<area>`, which is in git.

## What is in a map

| File | What it is | Made by |
| --- | --- | --- |
| `manifest.json` | The name, the box, the date of the data and the sizes. `format` is 3 | `build.py` |
| `map.mbtiles` | Vector tiles for the drawn map, zoom 6 to 14 | tilemaker, with `tiles/` |
| `places.sqlite` | Places, streets and house numbers, with a full-text index | `places.py` |
| `routing.tar` | Valhalla's tiles for walking, cycling and driving, with heights | Valhalla |
| `timetable/` | nigiri's timetable `tt.bin`, and the lines' ways in `shapes/` | gtfsclean and nigiri, with `timetable.py` |

## Hiking

The hiking layer uses two of the tiles' layers. An older app ignores them, and the app shows less with a map that lacks them.

- `hike` comes from OpenStreetMap: `route`, a marked hiking route with its `name` and its `rank` from 1 (crosses countries) to 4 (local), `path`, how `hard` a path is from 1 to 6 by the Swiss Alpine Club's scale, and `pass`.
- `contour` has a line for every 20 m of height, `ele`. GDAL draws them from the [Terrain Tiles](https://registry.opendata.aws/terrain-tiles/) that the directions take their heights from.

## The world around the maps

`world.py` makes the plain world around the maps from Natural Earth. It only has to run again when that changes.

## The world's towns

`towns.py` makes `towns.sqlite` in the Kit's resources, the index that search uses for places outside the maps. It has 139,000 cities and towns with their region, country and population, and their names in up to 13 languages. They come from [Overture Maps' divisions](https://docs.overturemaps.org/guides/divisions/), which are mostly OpenStreetMap's places. It needs `pip install duckdb`, and only has to run again for newer towns.

## Timetables

[nigiri](https://github.com/motis-project/nigiri), the engine of MOTIS and Transitous, reads the operators' files and searches in them on the phone. It reads GTFS and NeTEx. Before that, [gtfsclean](https://github.com/public-transport/gtfsclean) mends the GTFS files and keeps the trips that call in the area. It keeps them whole, so a journey can go beyond the map.

| Area | Operators | Until |
| --- | --- | --- |
| Gordes | ZOU! trains | June 27, 2027 |
| | ZOU! buses | June 27, 2027 |
| | Orizo, Grand Avignon | February 7, 2027 |
| Bologna | TPER | June 5, 2027 |
| | Marconi Express | December 31, 2027 |
| | Trenitalia, all of Italy | June 12, 2027 |

Their addresses are in `areas.json`. A map lives longer than its timetables. After the first of them has ended, the app looks at the same weekday of the last week that has them all, and says so.

What is missing: the local trains around Bologna that Trenitalia Tper runs, such as those to Porretta, Vignola and Portomaggiore. No open file has them. Buses that only come when called are left out too, when their file has no real times.

A new timetable needs two tools:

- `gtfsclean`: `go install github.com/public-transport/gtfsclean@latest`. `GTFSCLEAN` may name another one.
- `nigiri-import`, built from the commit in `Kit/Sources/CNigiri/VERSION`, because the app only opens what the same version wrote. Clang 18 can't compile three of its files, Clang 20 can: `cmake -G Ninja -S . -B build -DCMAKE_BUILD_TYPE=Release --compile-no-warning-as-error`, then `cmake --build build --target nigiri-import`. `NIGIRI_IMPORT` may name it.
