@.apple-ci/claude/j23n.md
@.apple-ci/claude/apps.md
@.apple-ci/claude/synckit.md

# Wayfinder

Offline maps and directions for iPhone and iPad. The README says what it does and what is where.

## What differs from the shared rules

- **Build and test on the owner's Mac VM,** not with GitHub's Mac CI, which is very slow. Don't add the `ci:mac` label.
- **Not used here:** FeedbackKit, and Claude's workflows on GitHub.
- **`.build` has more than builds.** Before you delete a clone or its `.build`, keep what can't be made again: `release/feeds`, `release/state.json`, `release/maps` and `weekly/good`. `make clean` leaves them there.
- **Never delete the raw downloads.** They are in `~/wayfinder-data`, outside of the clones, which all share them: the files from OpenStreetMap, the heights, the places' pictures, and Wikipedia's articles, whose download only the owner can start. No cleanup covers them, and no script deletes them. In an older clone some of them may still be in `.build`: move them before you delete it. A new kind of raw download goes there too, through `pipeline/data.py`.
- **A map run deletes its working files when it ends.** When you try something out and need them again, use `--keep`, and run it without `--keep` or delete them once you're done.
- There is no Mac target, because Valhalla has no build for the Mac. The iPad app runs on a Mac with Apple silicon.
- Light mode only, for now.

## Dependencies

MapLibre, ValhallaMobile, nigiri, opening-hours-rs, SyncKit and the Automerge that SyncKit uses. Nothing else. Each has its license under Settings, About. The Kit has only nigiri and opening-hours-rs, and uses the system's SQLite and zlib.

- SyncKit comes before WayfinderKit in `project.yml`, because the Kit links the system's SQLite and SyncKit needs SQLCipher's.
- nigiri, the search in timetables, is a copy in `Kit/Sources/CNigiri/nigiri`, because it has no Swift package. Never edit the copy. `update.sh` next to it takes a newer one, and then the maps' `format` goes up by one, because an app only opens timetables that the same version wrote, and every map is built and published again.
- opening-hours-rs is a Rust library, which Xcode can't build. `Kit/OpeningHours` has its C functions, and `build.sh` there makes the libraries in `Kit/Binaries`, which are in git. Run it after a change to that folder, and commit both together.
- Look for an established tool before writing something that maps everywhere need, and say why when none fits.
- Guidance (`Guide.swift`) is our own on purpose. Ferrostar 0.61 did worse on 360 simulated trips with inexact positions: it only goes on step by step, so after a gap in the positions it stayed behind for the rest of about 4 in 10 trips. It also has no public transport.
- Pins follow the other apps: SyncKit's commit moves in all of them together.

## Rules

- **Nothing about where a person is or what they search for leaves the device.** Only reviews, OpenStreetMap fixes and new places, sync and map downloads use a connection, and each only after the person signed in, turned it on or asked for it, except for two lists. Opening a place's page gets the list of everyone's reviews, at most once a day and always all of them, so nobody learns which place it was. A review's pictures load only when the person taps “Show pictures”, because their server sees which ones someone opens. The app gets the list of maps when the person opens the page with the maps, and by itself, at most once a day, when a map is missing: for the area that they zoomed in to, a place, a trail or a trip. It's always the whole list, and the device finds the map in it. Only the person starts a download: the host sees which map it is, and the page with the maps says so.
- **The Kit has the logic and the App the screens.** What can be tested on Linux goes into the Kit.
- **The watch app compiles some of the Kit's files,** the ones that `project.yml` lists. They can't use nigiri, SQLite or opening hours. `docs/watch.md` says what runs on the watch and what on the iPhone.
- `Kit/Sources/WayfinderKit/Resources/kinds.json` is the one list of kinds of places. The pipeline, the search and the icons all use it. After a change, build the maps again (`make maps`).
- `Kit/Sources/WayfinderKit/Resources/towns.sqlite` has the world's towns. `pipeline/towns.py` makes it, so never edit it by hand.
- `Kit/Sources/WayfinderKit/Resources/types.json` has the types of places that someone can add to OpenStreetMap. `pipeline/placetypes.py` makes it from the presets of OpenStreetMap's editor and `kinds.json`, so never edit it by hand, and run it again after a change to the kinds.
- `pipeline/regions.geojson` has the regions that have a map. `pipeline/regions.py` makes their shapes, so never edit those by hand. `make release` builds, checks and publishes them all. Only the owner runs it, or an agent that the owner asked.
- The map's format is in `pipeline/README.md`. A change that older apps can't read needs the next number for `format` in `manifest.json` and in `Pack.swift`.
- Reviews are in two formats that other people's apps read and write too: cartes.app's `app.cartes.comment` records (`Review.swift`) and Mangrove's signed tokens (`Mangrove.swift`). Never add a field to them or invent a format of our own. `pipeline/reviews.py` collects them all, because nothing else finds a place's reviews without telling a server which place it is.
- A Mangrove account is only a key. Whoever loses it can't delete their reviews any more, so it's in iCloud Keychain and can be saved as a file. Tests never post to Mangrove's real server.
- `docs/client-metadata.json` is what AT Protocol servers read when someone signs in. Its address and redirect are in `ATProto.swift` too.
- Only `SyncDocuments.swift` touches Automerge documents. `docs/sync.md` says what is in them.
- Every text is written for the person who uses the app: short, plain and in US English.
