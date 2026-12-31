# The offline maps

`pipeline/build.py <area>` makes one area's map from OpenStreetMap and the area's timetables. The areas are in `areas.json`.

```sh
pip install osmium shapely pyshp pyvalhalla mapbox-vector-tile
pipeline/build.py gordes                       # downloads the OpenStreetMap extract first
pipeline/build.py gordes --osm file.osm.pbf    # uses one you have
pipeline/build.py gordes --only timetable      # builds one part again
```

It needs [tilemaker](https://github.com/systemed/tilemaker) 3, [osmium-tool](https://osmcode.org/osmium-tool/) and [GDAL](https://gdal.org) (`gdal-bin`) on the `PATH`. `TILEMAKER` may name another tilemaker. An area takes a few minutes. A map that the tests use goes into `TestMaps/<area>`, which is in git. Any other goes into `Maps/<area>`, which isn't.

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

## The coast

The `ground` layer is the area's land and sea (`sea` is 1), from the coast in OpenStreetMap. It covers the coast of the plain world below it, which is kilometers off.

## The world around the maps

`world.py` makes the world around the maps, two files in `App/Resources/Style` that are in git. It only has to run again when it changes. It needs `pip install numpy scipy pillow shapely pyshp`.

- `world.json.gz` has the coasts, borders, rivers, lakes and names from [Natural Earth](https://www.naturalearthdata.com).
- `heights.mbtiles` has pictures of the land in steps of height, up to zoom 6, from [Terrain Tiles](https://registry.opendata.aws/terrain-tiles/). Settings, About has the credits that they ask for.

The app frames the area of each map and grays out the world around it. For that, a map's tiles have to end at the edge of its area, but tilemaker only leaves out whole tiles, and one of zoom 6 is as wide as a country. So `build.py` cuts them with `trim.py`. `pipeline/trim.py <a map's folder>` does it for a map that was built before.

## The world's towns

`towns.py` makes `towns.sqlite` in the Kit's resources, the index that search uses for places outside the maps. It has 139,000 cities and towns with their region, country and population, and their names in up to 13 languages. They come from [Overture Maps' divisions](https://docs.overturemaps.org/guides/divisions/), which are mostly OpenStreetMap's places. It needs `pip install duckdb`, and only has to run again for newer towns.

## Publishing

`make publish` puts every map in `TestMaps` and `Maps` where the app downloads them: the files of a release called [`maps`](https://github.com/j23n/wayfinder/releases/tag/maps) on GitHub. `pipeline/publish.py rome` does one. It needs [`gh`](https://cli.github.com), signed in. `--to <folder>` tries it without GitHub.

- `maps.json` is the list that the app reads. It has each map's manifest and its files, with their address, size and SHA-256.
- Every file is packed with gzip and named by its SHA-256. One that didn't change is neither uploaded nor downloaded again, so an update with only a new timetable is small.
- A map stays in the list in its older formats, for apps that can't read the new one. Files that the list no longer names are deleted after 30 days.
- The addresses in the list can lead anywhere, so the files can move to another host without a new version of the app. Only the list has to stay, or its address in `Downloads.swift` has to change.
- GitHub takes files up to 2 GB and suits a few areas. Whole countries need another host.

## Reviews

`pipeline/reviews.py` collects everyone's reviews into one file. They are records of cartes.app's format, `app.cartes.comment`, in their authors' AT Protocol accounts:

| Field | What is in it |
| --- | --- |
| `osmCode` | The place on OpenStreetMap: `n`, `w` or `r`, and its number |
| `text` | The review. There is no rating |
| `createdAt` | When it was written |
| `endpoint` | The author's server |
| `license` | `ODbL` |
| `embed` | Photos, which Wayfinder doesn't show yet |

No public index finds these records by their place, so the script asks a relay which accounts have some, and then each account's server. `.github/workflows/reviews.yml` runs it once a day and puts `reviews.json` into the release called `reviews`. The app gets the whole file, so nobody learns which place a person looks at. A review that its author deleted is gone the next day.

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
| Rome | Roma Mobilità: Atac and four smaller operators | February 3, 2027 |
| | Trenitalia, all of Italy | June 12, 2027 |

Their addresses are in `areas.json`. A build warns when a train, metro or tram line ends more than a week before the rest of its file. Rome's file of December 31, 2026, had no metro after that day.

A map lives longer than its timetables. After the first of them has ended, the app looks at the same weekday of the last week that has them all, and says so.

What is missing: the local trains around Bologna that Trenitalia Tper runs, such as those to Porretta, Vignola and Portomaggiore. No open file has them. Cotral's regional buses around Rome and the Metromare train to Ostia are missing too. Buses that only come when called are left out too, when their file has no real times.

A new timetable needs two tools:

- `gtfsclean`: `go install github.com/public-transport/gtfsclean@latest`. `GTFSCLEAN` may name another one.
- `nigiri-import`, built from the commit in `Kit/Sources/CNigiri/VERSION`, because the app only opens what the same version wrote. Clang 18 can't compile three of its files, Clang 20 can: `cmake -G Ninja -S . -B build -DCMAKE_BUILD_TYPE=Release --compile-no-warning-as-error`, then `cmake --build build --target nigiri-import`. `NIGIRI_IMPORT` may name it.
