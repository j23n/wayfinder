# Sync

Saved places, trails and lists stay the same on all of a person's devices once they turn on Sync in the settings. [SyncKit](https://github.com/j23n/synckit) does the sync and all of the encryption: its [FORMAT.md](https://github.com/j23n/synckit/blob/main/docs/FORMAT.md) says what is in the store and who can learn what. This page says what Wayfinder puts into it.

Maps, settings, accounts and searches don't sync, and neither does which lists the map hides. Reviews are in the person's AT Protocol account, not here.

## Two copies

The app's own file, `saved.json`, has everything that the screens show. SyncKit's folder has the mergeable documents. `SyncStore` passes changes between them:

1. The person saves a place. It's in `saved.json` at once.
2. `exchange()` compares that with `handed.json`, which has what SyncKit had the last time, and writes the differences into SyncKit's documents. That works offline, and before sync is on.
3. It reads all documents, and writes them to `saved.json`, with what the person changed meanwhile on top.
4. It notes them in `handed.json`.

A stop after any step only hands over the same differences again. `handed.json` is next to SyncKit's folder, so when that one is deleted, everything is handed over anew. Neither is in the device's backups, but `saved.json` is.

While a device that just joined fetches the library, nothing is exchanged. What the person saves then waits in `saved.json`.

## Entities

| Entity | Name | Holds |
| --- | --- | --- |
| `place` | The place's ID, such as `place:n123` for an OpenStreetMap node | `place`: the place as JSON, as the map had it. `list`: the ID of its list. `added`: seconds since 1970. `name`: the person's own name for it, if they gave it one, and empty once they took it away |
| `trail` | The trail's ID: `trail:r123` for an OpenStreetMap relation, or `trail:g` and a hash of its line for one from a GPX file | `trail`: the whole trail as JSON, with its line and heights. `list`, `added` and `name`: as for a place |
| `list` | A random UUID, or `want-to-go` for the list that every device starts with | `id`, `name`, `added`. `color`: the name of its pins' color, such as `teal`, if one was chosen |

A place's and a trail's ID are natural keys, so two devices that save the same place, or open the same GPX file, have one. SyncKit allows only a few characters in a name: the others are written as `_` and their bytes in hexadecimal. All keys are at the root of the document, so no container needs a `Genesis`.

`name` of a place, `color` and `trail` came later. A version of the app without them leaves them as they are, and shows none of them.

## Conflicts

- Different fields of the same place both count. For the same field, every device shows the same one of the two.
- A place that one device removed and another moved to a list comes back, and SyncKit's page asks about it.
- A list that was deleted stays deleted. Places that another device put into it meanwhile show in the first list.
- When two devices each delete a different one of the last two lists, "Want to go" is back.
- A device on which nobody saved anything doesn't write its empty "Want to go" list.
