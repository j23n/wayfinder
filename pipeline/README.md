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
| `manifest.json` | The name, the box, the date of the data, the sizes, and the day the timetable was built, `timetables_from`. `format` is 3 | `build.py` |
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

`world.py` makes the world around the maps, two files in `App/Resources/Style` that are in git. It only has to run again when it changes. It needs `pip install numpy scipy pillow contourpy shapely pyshp mapbox-vector-tile`.

- `world.json.gz` has the coasts, borders, rivers, lakes and names from [Natural Earth](https://www.naturalearthdata.com).
- `heights.mbtiles` has the land in steps of height, as shapes in vector tiles up to zoom 6, from [Terrain Tiles](https://registry.opendata.aws/terrain-tiles/). Settings, About has the credits that they ask for.

The app frames the area of each map and grays out the world around it. For that, a map's tiles have to end at the edge of its area, but tilemaker only leaves out whole tiles, and one of zoom 6 is as wide as a country. So `build.py` cuts them with `trim.py`. `pipeline/trim.py <a map's folder>` does it for a map that was built before.

## The world's towns

`towns.py` makes `towns.sqlite` in the Kit's resources, the index that search uses for places outside the maps. It has 139,000 cities and towns with their region, country and population, and their names in up to 13 languages. They come from [Overture Maps' divisions](https://docs.overturemaps.org/guides/divisions/), which are mostly OpenStreetMap's places. It needs `pip install duckdb`, and only has to run again for newer towns.

## Publishing

`make publish` puts every map in `TestMaps` and `Maps` where the app downloads them: the files of a release called [`maps`](https://github.com/j23n/wayfinder/releases/tag/maps) on GitHub. `pipeline/publish.py rome` does one. It needs [`gh`](https://cli.github.com), signed in. `--to <folder>` tries it without GitHub, and `--from <folder>` takes the maps from another folder. Only one run at a time publishes.

- `maps.json` is the list that the app reads. It has each map's manifest and its files, with their address, size and SHA-256.
- Every file is packed with gzip and named by its SHA-256. One that didn't change is neither uploaded nor downloaded again, so an update with only a new timetable is small.
- A map stays in the list in its older formats, for apps that can't read the new one. Files that the list no longer names are deleted after 30 days.
- The addresses in the list can lead anywhere, so the files can move to another host without a new version of the app. Only the list has to stay, or its address in `Downloads.swift` has to change.
- GitHub takes files up to 2 GB and suits a few areas. Whole countries need another host.

## Checks before publishing

`publish.py` first compares each map with the published one, and publishes nothing when `check.py` finds a problem. When a change is meant, such as smaller tiles, `--anyway` publishes it. `pipeline/check.py rome` only checks.

| What | A problem is |
| --- | --- |
| Size of the drawn map, the directions and the places | More than 5% smaller or 15% larger |
| Places | A kind with 10% fewer, or half for a rare kind |
| Drawn tiles | 2% fewer at a zoom |
| Squares of roads | Any that is gone, or that lost half its size |
| 60 trips between the largest towns, on foot, by bike and by car | More than 1 has no way any more, or more than 6 take 10% more or less time |
| The app's own code, with `packcheck` in the Kit | It can't open the map, or a town's name finds nothing |
| The day the timetable was built | Before that of the published one, which the weekly run may have built since |
| Public transport, on the next Tuesday and Sunday and in three weeks | 40% fewer departures of buses, trams, metros or trains at the main stops, or 10% of 60 trips have no connection any more or take much longer |

The limits on size come from 19,558 updates of [CoMaps'](https://www.comaps.app) maps: 60 of them shrank by more than 5% or grew by more than 15%. A part that didn't change isn't checked again. The roads need `pip install pyvalhalla`, and `packcheck` needs Swift. `PACKCHECK` may name one that is built.

## Reviews

`pipeline/reviews.py` collects everyone's reviews into one file, `reviews.json.gz`. `.github/workflows/reviews.yml` runs it once a day and puts the file into the release called `reviews`. The app gets the whole file, about 2 MB, so nobody learns which place a person looks at. A review that its author deleted is gone the next day.

**From cartes.app** come records of `app.cartes.comment` in their authors' AT Protocol accounts. No public index finds them by their place, so the script asks a relay which accounts have some, and then each account's server.

| Field | What is in it |
| --- | --- |
| `osmCode` | The place on OpenStreetMap: `n`, `w` or `r`, and its number |
| `text` | The review. There is no rating |
| `createdAt` | When it was written |
| `endpoint` | The author's server |
| `license` | `ODbL` |
| `embed` | Pictures, which are in the author's account too |

**From Mangrove** come the reviews of places in [the file that it publishes every night](https://api.mangrove.reviews/dump), in the [Mangrove review standard](https://open-reviews.net/standard/). The script takes each one with its last correction. It leaves out those that say a program wrote them, and those whose license doesn't allow this.

| Field | What is in it |
| --- | --- |
| `sub` | The place: its position, its name and how many meters the position can be off |
| `rating` | From 0 to 100, which is 1 to 5 stars |
| `opinion` | The review, up to 1000 characters |
| `images` | Pictures, nearly all on Mangrove's server |
| `metadata` | The author's name, and often the place's ID on OpenStreetMap |

`Reviews.swift` finds a place's reviews: those with its ID, and those with its name close by.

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

Their addresses are in `areas.json`. "Until" is from December 31, 2026. A build warns when a train, metro or tram line ends more than a week before the rest of its file. Rome's file of December 31, 2026, had no metro after that day.

A map lives longer than its timetables. After the first of them has ended, the app looks at the same weekday of the last week that has them all, and says so.

`make timetables`, or `pipeline/weekly.py`, keeps the published maps current:

1. It downloads each operator's file, and `feeds.py` compares it with the last good one. A file that can't be read, that ended or hasn't started, that lost a line on rails, or that has 30% fewer trips of a kind on the same days of the next four weeks is left out. The last good file stays.
2. For an area with a new file it takes the published map and builds only the timetable again. That needs no OpenStreetMap file.
3. The checks above run, and `publish.py` publishes the map.

`pipeline/weekly.py --install` runs it each Monday at 6 on a Mac, and `--remove` ends that. It uses the clone that it was installed from, with the tools that are on the `PATH` then, so pull there after a change to `areas.json` or the pipeline. A notification comes only when something needs a look, and `.build/weekly/report.txt` says what. After a look, `--anyway "ZOU! buses"` takes that operator's new file, and `--anyway rome` publishes that map. `--dry-run` does everything but publish. It never touches `Maps` or `TestMaps`.

What is missing: the local trains around Bologna that Trenitalia Tper runs, such as those to Porretta, Vignola and Portomaggiore. No open file has them. Cotral's regional buses around Rome and the Metromare train to Ostia are missing too. Buses that only come when called are left out too, when their file has no real times.

A new timetable needs two tools:

- `gtfsclean`: `go install github.com/public-transport/gtfsclean@latest`. `GTFSCLEAN` may name another one.
- `nigiri-import`, built from the commit in `Kit/Sources/CNigiri/VERSION`, because the app only opens what the same version wrote. Clang 18 can't compile three of its files, Clang 20 and Xcode's can: `cmake -G Ninja -S . -B build -DCMAKE_BUILD_TYPE=Release -DNO_BUILDCACHE=ON --compile-no-warning-as-error`, then `cmake --build build --target nigiri-import`. `NIGIRI_IMPORT` may name it.
