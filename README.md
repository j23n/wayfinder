# Wayfinder

Offline maps and directions for iPhone and iPad, made from [OpenStreetMap](https://www.openstreetmap.org).

- **Directions on foot, by bike, by car and by public transport,** from any place to any other with stops on the way, worked out on the device, with spoken guidance. A trip can go through several maps, and the app names the ones that are missing. By public transport, you can leave now or at a later time, and always see what leaves next, also when that's tomorrow. Each way shows its lines, where to get on and off, how many stops are in between and where to walk. On the way, notifications tell you when to get on and off while your iPhone is in your pocket.
- **On Apple Watch:** find a place, choose how to go, and feel each turn and each stop on your wrist. Your iPhone finds the way, and then the watch guides you alone, with a small map of its own. A trip that starts on the iPhone shows there too.
- **Search by what you mean,** such as "quiet café with a terrace", in all places of the map.
- **139,000 cities and towns worldwide** in search, also where you have no map yet. A place without a map offers the one to download, and so does the map where you move it.
- **Trails:** hiking, cycling and mountain bike routes with their length, ascent, descent and what is on the way. Tap one on the map or search for "hikes", and follow it with a way back when you leave it. A GPX file that you share with Wayfinder becomes a trail too.
- **Links from other apps:** Wayfinder opens the places and directions that iOS gives the default navigation app, which you can choose in the EU under Settings, *Apps*, *Default Apps*.
- **Wikipedia articles** about the map's places, whole and without a connection, in the country's languages and in English. The best known places have a picture. Names of other places open their pages, and the device translates what you can't read.
- **Map layers** for hiking, cycling, public transport, parking, and toilets and water. Public transport has every metro, tram, local train and boat line in its own color, each with a page of its stops, and the buses of a stop.
- **Saved places and trails** in lists, each with its own pin color, under names of your own. They stay the same on all your devices once you turn on sync, and each device can hide single lists on the map.
- **Reviews** that belong to their authors, with stars and pictures from [Mangrove](https://mangrove.reviews) and texts from [cartes.app](https://cartes.app). You can post to both: a Mangrove account is only a key that the app makes, and cartes.app's reviews go into your own [AT Protocol](https://atproto.com) account, such as the one you use for Bluesky. The device translates reviews in languages that you don't read.
- **Fixes for OpenStreetMap,** from a place's page, and missing places that you add.

The app starts with a map of the world and asks you to download the maps you need, such as Bologna, Rome, or Gordes and the Luberon. Settings, *Maps* has them by country, to download, update and delete. Large regions have several maps, such as Milan and Brescia in Lombardy. For long trips, each country has its main roads and trains as one small download, so that only the two ends need their maps. Everything but that, reviews, fixes and sync works without a connection.

## Getting the app

On a Mac with Xcode 26 or later, its iOS and watchOS platforms (Xcode’s settings, *Components*) and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
git pull
xcodegen
open Wayfinder.xcodeproj
```

Choose your iPhone and press Run. The first time on a Mac, set your team once with `export J23N_TEAM=<team id>` in `~/.zshenv` ([apple-ci](https://github.com/j23n/apple-ci), "Signing"). On a Mac with Apple silicon, the iPad app runs as it is: choose *My Mac (Designed for iPad)*.

## What it doesn't do yet

- Dark mode.
- Move the places on OpenStreetMap.

The timetables are the newest ones that the area's operators had where the pipeline looks. After a timetable's last day, the app shows the times of its last week and says so.

## How it is built

| Folder | What is in it |
| --- | --- |
| `App` | The screens, the drawn map ([MapLibre](https://maplibre.org)) and the directions engine ([Valhalla](https://github.com/valhalla/valhalla)) |
| `Watch` | The watch app ([docs/watch.md](docs/watch.md)) |
| `Widgets` | The trip on the lock screen and in the watch's Smart Stack |
| `TestMaps` | Two maps that the tests use. They aren't in the app |
| `Kit` | Everything else: search, timetables, guidance, opening hours, saved places. It has no Apple-only frameworks |
| `pipeline` | Makes a map from OpenStreetMap and timetables, and publishes it for download. Also collects everyone's reviews once a day ([pipeline/README.md](pipeline/README.md)) |
| `profile` | Runs the app in the iOS Simulator by itself and measures how fast it is and what it needs |
| `docs` | [The app's website](https://j23n.github.io/wayfinder/), which GitHub Pages shows from `main` and signing in for reviews needs, [how sync works](docs/sync.md) and [how the watch app works](docs/watch.md) |

`make test` tests the Kit on a Mac or on Linux. `make test-app` tests the app in the iOS Simulator and takes pictures of it.

Map data © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), under the ODbL. Articles from [Wikipedia](https://www.wikipedia.org) by their authors, shortened, under CC BY-SA 4.0. Their pictures from [Wikimedia Commons](https://commons.wikimedia.org), each with its author and license.
