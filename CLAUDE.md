@.apple-ci/claude/j23n.md
@.apple-ci/claude/apps.md
@.apple-ci/claude/synckit.md

# Wayfinder

Offline maps and directions for iPhone and iPad. The README says what it does and what is where.

## What differs from the shared rules

- **Build and test on the owner's Mac VM,** not with GitHub's Mac CI, which is very slow. Don't add the `ci:mac` label.
- **Not used here:** FeedbackKit, and Claude's workflows on GitHub.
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

- **Nothing about where a person is or what they search for leaves the device.** Only reviews, OpenStreetMap fixes, sync and map downloads use a connection, and each only after the person signed in, turned it on or asked for it. Reading reviews asks a public index about the one place that is open. The app gets the list of maps when the person opens the page with the maps or taps “Look for a map” at a place without one, and never picks one from where they are: the host sees which map they download, and both say so.
- **The Kit has the logic and the App the screens.** What can be tested on Linux goes into the Kit.
- `Kit/Sources/WayfinderKit/Resources/kinds.json` is the one list of kinds of places. The pipeline, the search and the icons all use it. After a change, build the maps again (`make maps`).
- `Kit/Sources/WayfinderKit/Resources/towns.sqlite` has the world's towns. `pipeline/towns.py` makes it, so never edit it by hand.
- The map's format is in `pipeline/README.md`. A change that older apps can't read needs the next number for `format` in `manifest.json` and in `Pack.swift`.
- `lexicons/com.j23n.wayfinder.review.json` is public, and other apps may read it. Only add optional fields.
- `docs/client-metadata.json` is what AT Protocol servers read when someone signs in. Its address and redirect are in `ATProto.swift` too.
- Only `SyncDocuments.swift` touches Automerge documents. `docs/sync.md` says what is in them.
- Every text is written for the person who uses the app: short, plain and in US English.
