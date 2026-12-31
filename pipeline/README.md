# The offline maps

`pipeline/build.py <area>` makes one area's map from OpenStreetMap and the area's timetables. The areas are in `areas.json`.

```sh
pip install osmium shapely pyshp pyvalhalla
pipeline/build.py gordes                       # downloads the OpenStreetMap extract first
pipeline/build.py gordes --osm file.osm.pbf    # uses one you have
pipeline/build.py gordes --only timetable      # builds one part again
```

It needs [tilemaker](https://github.com/systemed/tilemaker) 3 and [osmium-tool](https://osmcode.org/osmium-tool/) on the `PATH`. `TILEMAKER` may name another tilemaker. An area takes a few minutes. The result goes into `App/Maps/<area>`, which is in git.

## What is in a map

| File | What it is | Made by |
| --- | --- | --- |
| `manifest.json` | The name, the box, the date of the data and the sizes. `format` is 2 | `build.py` |
| `map.mbtiles` | Vector tiles for the drawn map, zoom 6 to 14 | tilemaker, with `tiles/` |
| `places.sqlite` | Places, streets and house numbers, with a full-text index | `places.py` |
| `routing.tar` | Valhalla's tiles for walking, cycling and driving, with heights | Valhalla |
| `transit.sqlite` | Stops, lines and trips, cut to the area | `timetable.py` |

`world.py` makes the plain world around the maps from Natural Earth. It only has to run again when that changes.

## Timetables

They are GTFS files from the [Mobility Database](https://mobilitydatabase.org). A published timetable ends some day, and a map lives longer. So each service has the dates that it runs on, and the weekdays that it ran on in a normal week. The app uses the second after the last date, and says so.

| Area | Operators | Until |
| --- | --- | --- |
| Gordes | SNCF TER | April 22, 2025 |
| | Orizo, Grand Avignon | August 24, 2025 |
| Bologna | TPER | June 6, 2026 |
| | Marconi Express | December 31, 2026 |

Newer ones are at transport.data.gouv.fr and solweb.tper.it: put their address into `areas.json`. The regional buses around Gordes (ZOU!) and the trains around Bologna aren't in these files.
