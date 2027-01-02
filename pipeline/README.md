# The offline maps

`make release` builds, checks and publishes the maps of all regions. [Releasing every region](#releasing-every-region) says how.

`pipeline/build.py <area>` makes one area's map from OpenStreetMap and the area's timetables. The areas are in `areas.json`, for the tests and Rome, and in `regions.geojson`.

```sh
pip install osmium shapely pyshp pyvalhalla pillow
brew install cmake libosmium geos              # on Linux: apt install cmake libosmium2-dev libgeos-dev libexpat1-dev
pipeline/build.py gordes                       # downloads the OpenStreetMap extract first
pipeline/build.py gordes --osm file.osm.pbf    # uses one you have
pipeline/build.py gordes --only timetable      # builds one part again
pipeline/build.py gordes --only articles       # needs a sign-in, see "The articles"
```

It needs [tilemaker](https://github.com/systemed/tilemaker) 3, [osmium-tool](https://osmcode.org/osmium-tool/) and [GDAL](https://gdal.org) (`gdal-bin`) on the `PATH`. `TILEMAKER` may name another tilemaker. An area takes a few minutes. At its end, a build deletes what it worked with in `.build/maps/<area>`. `--keep` leaves it there. The operators' files always stay, because older ones can't be downloaded again. A map that the tests use goes into `TestMaps/<area>`, which is in git. Any other goes into `Maps/<area>`, which isn't.

## The raw downloads

What the maps are made from stays in `~/wayfinder-data`, outside of the clones, so that all of them share it and it survives when one is deleted. `WAYFINDER_DATA` may name another folder. Nothing deletes it, and `data.py` has the code for it.

| In the folder | What it is | Downloaded again |
| --- | --- | --- |
| `osm/` | OpenStreetMap's files, one for each country or area, such as `europe-italy.osm.pbf` | After 30 days. The old one stays until the new one is whole |
| `heights/` | The heights, a file for each degree | Never |
| `articles.sqlite` | Wikipedia's articles as they came | After 30 days, each on its own |
| `pictures.sqlite` | The pictures of places, and what Wikidata says about them | After 180 days, each on its own |
| `qrank.csv.gz` | How often people read about a place | After 30 days |
| `comaps/` | CoMaps' borders, for `regions.py`. They are put there by hand | Never |
| `divisions-regions/` | The districts and provinces cut out of OpenStreetMap's files, for `regions.py`. They are put there by hand | Never |
| `world/`, `divisions/` | What `world.py` and `towns.py` read | Never |

An older clone may still have some of it in `.build`. Then the pipeline stops and says what to move. Another file from OpenStreetMap, such as one from a faster server, can take the place of one in `osm/`, with the same name.

## What is in a map

| File | What it is | Made by |
| --- | --- | --- |
| `manifest.json` | The name, the box, the date of the data, the sizes, and the day the timetable was built, `timetables_from`. `format` is 4. A region has its `border` too | `build.py` |
| `map.mbtiles` | Vector tiles for the drawn map, zoom 6 to 14 | tilemaker, with `tiles/`, and `trim.py` |
| `places.sqlite` | Places, streets and house numbers, with a full-text index | `places.py` |
| `trails.sqlite` | Hiking, cycling and mountain bike routes, with a full-text index | `trails.py` |
| `railways.sqlite` | Metro, tram, local train and boat lines, and their stations | `railways.py` |
| `routing.tar` | Valhalla's tiles for walking, cycling and driving, with heights | Valhalla |
| `timetable/` | nigiri's timetable `tt.bin`, and the lines' ways in `shapes/` | gtfsclean and nigiri, with `timetable.py` |
| `articles.sqlite` | The Wikipedia articles about its places, and pictures of the best known ones | `articles.py`, `pictures.py` |

The `border` has the region's shape: for each polygon its outer line and then its holes, each in the format of [Google's polylines](https://developers.google.com/maps/documentation/utilities/polylinealgorithm) with six decimals. The app frames it, and only takes a map for places inside it.

`crossings` is where roads go on in another region's map, so that the app can lead from one map into the next. `crossings.py` finds these points on the border. The table `crossing` in `places.sqlite` has all of them, from motorways to paths. The manifest has only the main roads', as `points`: the region behind the border, the road's place in the list in `crossings.py`, which way cars go there (0 both, 1 out, 2 in), the latitude and the longitude. Its `minutes` say how long a car takes from each of these points to each other one, as one byte each, row by row, in Base64. Up to 200 it's minutes, each one above it is 10 minutes more, and 255 is no way. The list of all maps has the manifests, so the app can plan a long drive and name the maps that are missing. Older apps and maps do without.

A timetable in `timetables` with `isMinor` has few of the area's trips. The app goes a week back once the first of the others has ended. One with `repeated` ended on its `last` day, or soon after the build, and the map repeats its last weeks until the `repeated` day. The app says that such times are from earlier weeks.

Format 4 brought both, and a timetable that is downloaded as one file.

## What is there when someone zooms out

Below zoom 13, a map has its main sights, stations, airports and neighborhoods, and no other places. On zoom 13, when the others come, more of the well-known ones are there before them. `mains.py` picks them by how often people read about them ([QRank](https://qrank.toolforge.org)), from `places.sqlite`, so a build makes that one first. A place needs a number of readers for each zoom, and no better known one of its sort may be close to it. Stations that only a metro has don't count. Nor do organizations, which many people read about, such as a brewery or a broadcaster at their offices. What Wikidata says tells them apart.

In the layers `poi` and `place`, `from` is the zoom from which the app shows a place, and `known` is ten times the logarithm of how often people read about it. The app draws the best known first. Of the stations, all are in the tiles from zoom 10 on, because the public transport layer shows them. Those that are not main ones have only `from`, which is 13, where they are among the main sights, so that these leave them room.

Older apps ignore both and show what there is. With an older map, the app shows all stations from zoom 10 on, and the sights from 13.

## The public transport lines

`railways.py` makes the metro, tram, local train and boat lines from OpenStreetMap's routes, both for the drawn map and for `railways.sqlite`. Buses aren't among them: there are too many to tell them apart on a map, and the app takes a bus line's way and stops from the timetable.

- All ways of a line, there, back and to each branch, become one line with one color. Trains that only pass through, such as Intercitys and night trains, are left out, and so is a line without stops or without a sign.
- Lines that share a track share its points, and lie next to each other. In the tiles' layer `railway`, `slot` says how many lines' widths a stretch is to the right of the track, in the direction of its points. A stretch where a line changes its slot is many short ones. The app multiplies the slot by the width of a line, so the lines touch at every zoom.
- Regional trains, which go from town to town, have the mode `regional` in `railway`, one gray and the slot 0. Around Munich there are 30 of them on the same tracks. They are drawn below the others, as one thin line. Night trams and museum lines are left out.
- The layer `badge` has the places for the lines' signs, with the zoom `from` which there is room for each. Lines on one track take turns.
- A station is all stops that have one name and are close. The layer `station` has a mark for each track of it, with the slots from `low` to `high` that it covers and the compass direction of the track, `turn`. Lines of the mode `link` join the marks of one station.
- A place that such a mark stands for has the attribute `dot` in the layer `poi`, so that the app doesn't draw it twice.
- The layer `transit` still has the metro's, the trams' and the trains' tracks, for apps from before these layers.
- A boat line with a sign, such as Venice's 4.1, is drawn like a tram. Many have no stops in OpenStreetMap, and then they're the piers where one of the line's ways ends. Where OpenStreetMap has no color, the operator's file may have one. A pier is a station of its own, also in front of one for trains.
- Every ferry, also a long one without a sign, is in the layer `transit` with the mode `ferry`: each `route=ferry` way once, with the signs of its lines in `refs`. The app draws them as thin dashes. A way whose lines are in `railway` has the attribute `line`, and the layer of public transport leaves its dashes out.

In `railways.sqlite`, the table `line` has a row for each line, with its sign `ref`, `mode`, `color` and its JSON. That has the same, the `name` where the sign leaves something out, such as "Roma Viterbo (Urbana)", and `line` with the tracks as polylines, and `ways`, the stops of each branch. A stop is the number of its station, and the latitude and longitude of the line there. The table `station` has the name, the point and the `lines` of each station, and its place's ID in OpenStreetMap as `id`. The table `place` has the IDs of all places that a station stands for, such as a tram stop's two platforms.

## What gets a page

`kinds.json` sorts OpenStreetMap's places into kinds, with rules in two lists.

- `match` is for places that anybody may look for, such as cafés. All of them are in the map.
- `notable` is for what is only worth a page when it's known: buildings, bridges, dams, city walls, rivers, islands, valleys, protected areas. They are in the map when they have a name and an article on Wikipedia or an entry in Wikidata. `historic=*` takes every value that no other rule names, so the kinds work all over the world. An office's article is about the company, so it doesn't count.

Districts and squares can be points or outlines, and are in the map either way. A river, a wall or a bridge is many ways, and becomes one place, close to the area's largest town. A street has its article in each town that it goes through. The `article` table says which place an entry in Wikidata is about.

## The articles

A place whose tags name an entry in Wikidata or a page on Wikipedia gets the article, in the country's own languages and in English. `articles.py` has the list of languages. The app translates on the device.

The articles come from [Wikimedia Enterprise](https://enterprise.wikimedia.com), as sections, paragraphs and lists. A free account is enough. Save its name and password once in the Mac's Keychain, where the pipeline finds them. The command asks for the password.

```sh
security add-generic-password -s wikimedia-enterprise -a <name> -w
```

- `articles.sqlite` in [the raw downloads](#the-raw-downloads) keeps the articles as they came, and asks again after 30 days. Without an account, a map gets what is there.
- A place that only names its page is looked up on Wikipedia first, 50 pages at a time.
- Up to 10,000 entries are looked up in Wikidata, and the articles of those that have one come one by one. A free account has 50,000 a month. For more entries, as in a whole country, they come out of a snapshot of the whole Wikipedia in that language. It's read while it downloads and never stored. A free account can do that 30 times a month.
- A release fetches the articles of a whole country before its first map, so that they can link to each other. `pipeline/articles.py italy.osm.pbf --country Italy` does it ahead. `make release` needs the sign-in for it, unless `pipeline/release.py --stored-articles` takes what was fetched ahead.
- The text leaves out tables, pictures, notes, and sections that only list sources.
- The rules for the text are in `tidy` and `text_of`. They hold for every article, and none is for a single one. After a change to them, `build.py <area> --only articles --stored-articles` builds the file again from what was fetched.

In `articles.sqlite`, the table `article` has a row for each entry in Wikidata and language: `title`, `url`, `date`, `lead`, which is the start for the place's page, and `body`, JSON in gzip. The body is a list of parts: `h` is a heading, `s` one below it, `p` a paragraph and `i` an item of a list. `l` has the links to other articles in the maps, each with its start and length in Unicode code points and the entry in Wikidata. The table `page` has the entries of places that only name a page.

The articles are under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). The app names the article, its date and its license, says that it's shortened, and links to it.

### The pictures

`pictures.py` adds pictures of the map's best known places, 800 pixels at most, in WebP. They need no account.

- The most read 10% of the sights get one, and the most read 10% of the towns, but at least 50 sights and 20 towns in a map. Hospitals, offices, stations and the like don't. [QRank](https://qrank.toolforge.org) says how often people read about a place, in all languages. It's in the public domain.
- The picture is the one that the place's entry in Wikidata names, from [Wikimedia Commons](https://commons.wikimedia.org). One without a free license that allows changes is left out, and so are SVG and GIF files, which are drawings. So is one whose license asks for the author's name when nobody is named.
- Some entries aren't about the place that names them, such as the writer's for a Rue Molière, a company's for its shop or a town's for its town hall. Wikidata says so: `is_about` has the rules. Those places get no article either.
- Nobody is asked about a place without an article, because the app shows the picture on the article's page.
- When several maps ask Wikidata at once, it makes them wait for hours. So a release asks about a whole country before its first map, and only one map at a time gets its pictures. A country's first ones still take hours. `pipeline/pictures.py <places.sqlite>...` gets them ahead, for any number of maps: first the pictures of them all, for which it asks only about the most read places, and then the other entries. It says how long Wikimedia made it wait. `--stored-pictures` builds its maps without waiting for them, and `release.py --articles` adds them later. That only uploads the articles' file of each map, and the app only downloads that one.
- `pictures.sqlite` in [the raw downloads](#the-raw-downloads) keeps the pictures and what Wikidata says. It asks again after 180 days, and gets only the pictures that have changed since. `qrank.csv.gz` keeps the ranks for 30 days.

In `articles.sqlite`, the table `picture` has a row for each entry in Wikidata: `data`, `author`, `license`, `license_url` and `page`, its page on Wikimedia Commons. The app names the author and the license next to the picture.

## The tools in C++

`native/` has the two steps that were too slow in Python. The pipeline builds them into `.build/native` by itself, on their first use and after a change. That downloads [Clipper2](https://github.com/AngusJohnson/Clipper2), and [protozero](https://github.com/mapbox/protozero) where it isn't installed.

- `places.cpp` reads OpenStreetMap for `places.py`, with [libosmium](https://osmcode.org/libosmium/) and [GEOS](https://libgeos.org). It takes what may be a place, a street, an address or a town, and looks at what is around it. What counts as a place, and what goes into the file, is in `places.py` and `kinds.json`.
- `cut.cpp` cuts the drawn map's tiles at the area's border for `trim.py`, with Clipper2.

## Releasing every region

`make release`, or `pipeline/release.py`, does all of it with one command. It can stop at any time, and the next run carries on. Its builds and their tools end with it, also when it's killed: `together.py` sees to that.

```sh
pipeline/release.py                          # every region
pipeline/release.py molise corsica Austria   # some regions, or all of a country's
pipeline/release.py --dry-run                # does everything but publish
pipeline/release.py --timetables             # never builds a new map
pipeline/release.py --articles Germany       # only the articles and pictures that are there now, for published maps
pipeline/release.py --cores 6                # leaves the other cores alone
pipeline/release.py --keep                   # leaves the working files there, to build the same maps again sooner
pipeline/release.py --to /tmp/web            # publishes into a folder, to try it out
```

1. **Maps.** A region without a published map, or with one that is older than 30 days, is built from its country's file at [Geofabrik](https://download.geofabrik.de). So is one whose published map has no trails or no metro, tram and train lines yet, or doesn't say where roads cross its border.
2. **Timetables.** `transit.py` gets the operators' files that changed from [Transitous](https://transitous.org), and cuts out each region's trips. A region with other files than last time gets a new timetable, without a new map. Trains cross borders, so a run takes the files of every country with maps, also when it only releases one region.
3. **Checks.** Each result is compared with the published map, as [below](#checks-before-publishing). One with a problem is held back, and the others go on. `--anyway molise` publishes it after a look.
4. **Publishing.** Each good map goes up right away, and is then deleted here.
5. **Countries' networks.** Once all maps of a country are published, `network.py` makes its main roads and trains, as [below](#a-countrys-network). It only looks at countries that the run has all regions of.

It works in `.build/release`, and needs about 40 GB there. At its end it deletes what it worked with, but never [the raw downloads](#the-raw-downloads), which are elsewhere. These stay too:

- `feeds/`, the operators' last good files, and `state.json`, which says what was published.
- `maps/`, with maps that were held back or that a dry run built. The next run brings their articles, pictures and timetables up to date, and builds nothing else of them again. `split/`, the operators' files for each region, stays with them, so that the next run publishes them sooner.
- After a run that failed or was stopped, also the regions' OpenStreetMap files that the next run needs to carry on.

`report.txt` says what happened and `logs/` has each build's output. It uses every core, or as many as `--cores` says, and builds as many maps at once, as long as there are 5 GB of memory for each. A map waits for the others when less than 5 GB of the disk would stay free. Besides what `build.py` needs, it takes `pip install numpy scipy`.

### The regions

`regions.geojson` has Italy, Germany, France, Austria and Switzerland in 216 maps. The aim is about 100 MB to download for each. A state or region of more than 150 MB is split into parts, mostly provinces, districts or a few of them, and the parts have its name as their `region`, so that the app lists them together. Neighbors share their borders, so no place is in two maps or in none. `divide.py` proposes the parts of a region whose map is too large, with about as many places in each and a short border between them. `regions.py` makes the shapes from the borders of [CoMaps](https://codeberg.org/comaps/comaps), which come from OpenStreetMap, and from OpenStreetMap's provinces where CoMaps has nothing smaller, and says how to add a region. It only works out the regions that are new or named, and leaves the borders of all others exactly as they are, because each map whose border moves has to be built again.

### A country's network

A long trip goes through regions whose maps the person may not have. So each country has one more download, with its motorways, trunk and primary roads, its ferries and all its trains. Italy's is about 37 MB. With it, a long drive needs only the maps where it starts and ends, and a train may change anywhere in between.

It's a folder like a map's, with `routing.tar`, `timetable/` and a `manifest.json`. The manifest's `regions` are the manifests of the country's maps, without their sizes and timetables, so that the app can plan a drive without the list of maps. Small roads are only there around the ports of car ferries. The roads have no heights, because only cars use them. Lines on the map may be about 30 m off, which is fine for a train.

A country can have one before it has maps, for trips through it: `release.py --networks Austria` makes it, and finds where the regions' roads meet by itself. In `maps.json` it has the `regions` that have no map, so the app can offer it for a trip that leads through them.

The roads are made again with a country's maps, and the trains whenever an operator has a new file. It's held back when more than a quarter of the test drives between its regions' largest towns have no way, when there are no trains, or when the roads changed in size as a map's may not.

### The operators' files

Transitous has a list of open timetables all over the world, and its volunteers keep it current. Its [sources](https://transitous.org/sources/) say where each file is from and its license.

- A file that lost more than 40% of its trips in the next four weeks, or can't be read, is left out. The last good one stays.
- A file that ends within 60 days, or did in the last 14, repeats its last usual weeks until then. Many operators send the next one late, above all at the end of a year. The report names them.
- When only one operator's buses, trams, metro and so on end in a file, as Rome's metro did at the end of 2026, they repeat theirs. Buses that only replace trains or trams for a while end as their file says. The app says that times are from earlier weeks.
- Trips are kept whole, so a journey can go beyond the map.
- A few files list stops in the wrong order or have a stop in the wrong place. `netex.py` mends the order where the times tell it. gtfsclean drops the trips that are still too fast.
- After a change that gives other trips from the same files, in `transit.py`, `versions.py`, `changes.py` or `network.py`, raise `RULES` in `transit.py` by one. The next run, also one with `--timetables`, then cuts the files again and makes every timetable anew. After a change to `netex.py`, delete the files with `_nap-` in their names in `feeds/` too, because they are converted when they are downloaded.
- Italo's file has trips with a change as one train, such as 8953/8905, next to both trains. `changes.py` takes them apart, so that each train is on a stop's board once and the app says where to change.
- An operator's trips are often in its own file, the region's and the country's. A file is left out when at least 95% of its departures are in the larger ones: the same minute, at most 150 m away, and the same at the next stop. That has to be so on each day of a week, and for its metro, trams, funiculars, trains and ferries alone. nigiri joins the other doubles, if their times are the same.
- Two files can have different versions of one network, such as Rome's own file and the one in Italy's catalog. `versions.py` compares where and how often they go on each day of a week. The trips come from the file that is good for longer, then from Transitous's. Trains of two operators are only the same when they leave at the same minutes. Lines, weekdays and single dates that only the other one has stay.
- The lines on the map keep a point where they bend by 3 m. Operators record up to five times as many.
- Two operators can share a line, and each file names another one, as with R15 from Osnabrück to Ibbenbüren. A line of the same name that goes the same way as often is shown once.
- Two operators can share a line, and each file names another one, as with R15 from Osnabrück to Ibbenbüren. So two trips of a line with the same name are shown once when they leave at half of the shorter one's stops in the same minutes. Real doubles have nearly all of them, and others none.
- Planes are left out, also people who offer a seat in their own car (types 1550 to 1599), and files that are wrong as a whole. `UNUSED` in `netex.py` names them.

Not every operator has an open file. The report says for each region how many of OpenStreetMap's stops have no timetable, and in which towns most don't.

Transitous comes first. A region needs another source when more than 20% of its stops have no timetable on some day from Monday to Saturday. The report names these regions at its end. In Italy, Transitous alone is enough in only 6 of 20 regions, so the build also reads the state's catalog. It takes from it only what Transitous doesn't have, in every region: South Tyrol has enough stops with Transitous alone, but would lose buses from Brescia on weekends.

## Hiking

The hiking layer uses two of the tiles' layers. An older app ignores them, and the app shows less with a map that lacks them.

- `hike` comes from OpenStreetMap: `route`, a marked hiking route with its `name` and its `rank` from 1 (crosses countries) to 4 (local), `path`, how `hard` a path is from 1 to 6 by the Swiss Alpine Club's scale, and `pass`.
- `contour` has a line for every 20 m of height above the sea, `ele`. GDAL draws them from the [Terrain Tiles](https://registry.opendata.aws/terrain-tiles/) that the directions take their heights from.

## Trails

`trails.sqlite` has the marked routes of OpenStreetMap, the ones that [Waymarked Trails](https://waymarkedtrails.org) shows too: relations of the type `route` for `hiking`, `foot`, `bicycle` and `mtb`. A map without the file still opens, and the app then finds no trails in it.

The table `trail` has a row for each: its `id`, `r` and the relation's number, `name`, `kind` (`hiking`, `biking` or `mtb`), `rank` from 1 (crosses countries) to 4 (local), or 5 for a path between two signposts, its box, and `data`, which is JSON:

| Field | What is in it |
| --- | --- |
| `line` | The parts of its line, each in the format of Google's polylines with six decimals. A trail with a gap has several |
| `heights`, `ascent`, `descent` | Up to 120 heights along it, and the meters up and down |
| `ways`, `surface` | How many meters are on which kind of way and surface, such as `path`, `track` or `road` |
| `hard` | The hardest path on it, from 1 to 6 by the Swiss Alpine Club's scale |
| `ref`, `from`, `to`, `marks`, `runBy`, `website`, `about`, `checked` | What OpenStreetMap says about it. `marks` puts `osmc:symbol` into words |
| `stages` | The routes that it consists of, with their IDs, names and lengths, when they are 3 km or longer on average |
| `isCut` | Part of it is outside the OpenStreetMap file |

- The length, the ascent and the descent are measured, because few routes have them as tags, and many of those are wrong. The heights come from the same Terrain Tiles as the directions'. They are evened out over 250 m, and only a way up or down of more than 5 m counts.
- The members of a route are often out of order, so `trails.py` joins them by their ends, over gaps of up to 30 m. Where that leaves gaps, such as in a route with another street for each direction, it looks for one line from end to end, over gaps of up to 100 m. That line has to pass within 60 m of nine tenths of the route.
- Some regions have a route without a name for each path between two signposts. Those have the rank 5: the app shows one when the person taps it or searches for its name, but not among the trails around them.
- Detours, shortcuts and ways to a trail (`role`) are left out. So are routes that are only planned, and pieces shorter than 300 m.

In the drawn map, `cycle` has the `ref` or name of a cycling route, and the class `mtb` for a mountain bike route.

## The coast

The `ground` layer is the area's land and sea (`sea` is 1), from the coast in OpenStreetMap. It covers the coast of the plain world below it, which is kilometers off.

## The world around the maps

`world.py` makes the world around the maps, three files in `App/Resources/Style` that are in git. It only has to run again when it changes. It needs `pip install numpy scipy pillow contourpy rasterio shapely pyshp mapbox-vector-tile`.

- `world.json.gz` has the coasts, rivers, lakes and names, from [Natural Earth](https://www.naturalearthdata.com).
- `world-names.json.gz` has its names of towns, peaks and lakes. Detailed maps have those too, so the app marks the ones inside its maps, and the style leaves them out.
- `world.mbtiles` has the rest, as shapes in vector tiles up to zoom 6. Settings, About has the credits that the first two sources ask for:
  - land and sea in steps of height (`heights`, `depth`), from [Terrain Tiles](https://registry.opendata.aws/terrain-tiles/)
  - forests, deserts and ice (`forest`, `sand`, `ice`), from [ESA WorldCover](https://esa-worldcover.org) 2021
  - roads and borders (`road`, `border`), from Natural Earth. A disputed border has a `kind` of its own, and the style draws it dashed.

The app frames the area of each map and grays out the world around it. For that, a map's tiles have to end at the edge of its area, but tilemaker only leaves out whole tiles, and one of zoom 6 is as wide as a country. So `build.py` cuts them with `trim.py`, which uses `native/cut.cpp`. `pipeline/trim.py <a map's folder>` does it for a map that was built before.

## The world's towns

`towns.py` makes `towns.sqlite` in the Kit's resources, the index that search uses for places outside the maps. It has 139,000 cities and towns with their region, country and population, and their names in up to 13 languages. They come from [Overture Maps' divisions](https://docs.overturemaps.org/guides/divisions/), which are mostly OpenStreetMap's places. It needs `pip install duckdb`, and only has to run again for newer towns.

## The types of new places

`placetypes.py` makes `types.json` in the Kit's resources: the 350 types of places that someone can choose from when they add one to OpenStreetMap, each with its tags, the words that find it and what the app asks about it. They are the presets of OpenStreetMap's own editor, from its [tagging schema](https://github.com/openstreetmap/id-tagging-schema) (ISC License), but only those that `kinds.json` sorts into a kind. Run it again after a change to `kinds.json`, or with a newer `VERSION` in the script.

## Publishing

`make publish` puts every map in `TestMaps` and `Maps` where the app downloads them: the files of releases on GitHub. Each country has one, such as `maps-italy`, because GitHub takes up to 1,000 files in one. When that is full, the next files go into `maps-italy-2`. The release called [`maps`](https://github.com/j23n/wayfinder/releases/tag/maps) has the list. `pipeline/publish.py rome` does one. It needs [`gh`](https://cli.github.com), signed in. `--to <folder>` tries it without GitHub, and `--from <folder>` takes the maps from another folder. Only one run at a time publishes.

- `maps.json` is the list that the app reads. It has each map's manifest and its files, with their address, size and SHA-256. Its `networks` has the same for the countries' networks, but without the `regions` that have a map. Older apps don't read it.
- Every file is packed with gzip and named by its SHA-256. The timetable's folder is one tar file, which the list marks with `isFolder`. One that didn't change is neither uploaded nor downloaded again, so an update with only a new timetable is small.
- A map stays in the list in its older formats, for apps that can't read the new one. When a new map is up, the files that it replaces are deleted right away. An app that is still downloading one says so and gets the new list. The person starts the download again, and it keeps the parts that still fit.
- The app takes each file in parts of 16 MB, and after a break only asks for the missing ones.
- The addresses in the list can lead anywhere, so the files can move to another host without a new version of the app. It has to give out parts of files (`Range`). Only the list has to stay, or its address in `Downloads.swift` has to change.
- GitHub takes files up to 2 GB, and has no limit on their sum.

## The website

`website.py` writes the list of maps on [the website](https://j23n.github.io/wayfinder/) and their picture, from the published list. Run it after a release brought new maps, and commit `docs/`. A country with only a network shows as main roads and trains. Once there are maps outside of the picture, widen its `VIEW`.

## Checks before publishing

`publish.py` first compares each map with the published one, and publishes nothing when `check.py` finds a problem. When a change is meant, such as smaller tiles, `--anyway` publishes it. `pipeline/check.py rome` only checks.

| What | A problem is |
| --- | --- |
| Size of the drawn map without its contour lines, the directions and the places | More than 5% smaller or 15% larger |
| Size of the contour lines | Less than 4% of it is left |
| Places | A kind with 10% fewer, or half for a rare kind |
| Metro, tram, train and boat lines | No file, or 20% fewer of a kind |
| Trails | No file, or a kind with 10% fewer, or half for a rare kind |
| Drawn tiles | 2% fewer at a zoom |
| Squares of roads | Any that is gone, or that lost half its size |
| 60 trips between the largest towns, on foot, by bike and by car | More than 1 has no way any more, or more than 6 take 10% more or less time |
| The app's own code, with `packcheck` in the Kit | It can't open the map, or a town's name finds nothing |
| Articles | 10% fewer in a language, 20% fewer pictures, or more than 3% of them with the same sign of a broken text, such as code, empty brackets or an odd first line. `SIGNS` in `articles.py` has them all. Fewer are only named in the report, so nobody has to read the articles after an update |
| The day the timetable was built | Before that of the published one, which the weekly run may have built since |
| Departures picked from the operators' files, for a region | More than 5% aren't in the timetable |
| Trips whose stops and times don't fit together, for a region | More than 2%. The build drops them, and the report names each file that lost more than 10% |
| Departures picked from every file of a region, also those left out | More than 15% of the trams, metros, buses and so on of one weekday have none like them within half an hour, or only as another kind. For trains it's 30% and 5 minutes. For a single file, more than 70% |
| Departures at 50 stops | More than 5% are there twice |
| OpenStreetMap's stops | 3 more in 100 have no timetable, or most of a town's lost theirs |
| Metro and tram lines on the map | More than 2, and more than 10%, have no times in the next week any more. The report names all without times |
| Signs of the timetable's metros and trams, at 400 stops | More than 10, and more than half, aren't a metro or a tram on the map. Then a file calls its buses trams |
| Trips of a map that is new | More than a quarter have no way |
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

`make timetables`, or `pipeline/weekly.py`, keeps the published maps of `areas.json` current. `release.py` does it for the regions.

1. It downloads each operator's file, and `feeds.py` compares it with the last good one. A file that can't be read, that ended or hasn't started, that lost a line on rails, or that has 30% fewer trips of a kind on the same days of the next four weeks is left out. The last good file stays.
2. For an area with a new file it takes the published map and builds only the timetable again. That needs no OpenStreetMap file.
3. The checks above run, and `publish.py` publishes the map.

`pipeline/weekly.py --install` runs it each Monday at 6 on a Mac, and `--remove` ends that. It uses the clone that it was installed from, with the tools that are on the `PATH` then, so pull there after a change to `areas.json` or the pipeline. A notification comes only when something needs a look, and `.build/weekly/report.txt` says what. After a look, `--anyway "ZOU! buses"` takes that operator's new file, and `--anyway rome` publishes that map. `--dry-run` does everything but publish. It never touches `Maps` or `TestMaps`. At its end it keeps only the last good files and the maps that it didn't publish.

What is missing: the local trains around Bologna that Trenitalia Tper runs, such as those to Porretta, Vignola and Portomaggiore. No open file has them. Cotral's regional buses around Rome and the Metromare train to Ostia are missing too. Buses that only come when called are left out too, when their file has no real times.

A new timetable needs two tools:

- `gtfsclean`: `go install github.com/public-transport/gtfsclean@latest`. `GTFSCLEAN` may name another one.
- `nigiri-import`, built from the commit in `Kit/Sources/CNigiri/VERSION`, because the app only opens what the same version wrote. Clang 18 can't compile three of its files, Clang 20 and Xcode's can: `cmake -G Ninja -S . -B build -DCMAKE_BUILD_TYPE=Release -DNO_BUILDCACHE=ON --compile-no-warning-as-error`, then `cmake --build build --target nigiri-import`. `NIGIRI_IMPORT` may name it.
