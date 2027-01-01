# The watch app

The watch finds places and ways with the person's iPhone, and then follows a way alone. It guides on foot, by bike, by car and by public transport.

| | On the watch | On the iPhone |
| --- | --- | --- |
| Search | Takes the words, shows the results | Searches its maps |
| Saved and last places | Keeps a copy of up to 20, and the last 5 that it led to | Sends them each time they change |
| Ways | Sends its position, shows the answers | Works them out, also when the app isn't open |
| Public transport | Shows up to six trips, and minutes until each leaves | Finds the next ones in its timetables |
| Guidance and taps | Alone, with its own position | Isn't needed |
| A new route, once the person has left the old one | Asks for one, and points back to the old one until it has it | Works it out |

## One guidance

The watch app compiles the Kit's files for a trip and its guidance (`project.yml` lists them), not the Kit itself: nigiri and opening hours have no build for the watch. So those files can't use either. What both say to each other is in `Wrist.swift`, where its tests run on Linux too.

Messages between the two go through Apple's WatchConnectivity, only between a person's own devices. One message can have 65 KB, so a long trip goes over in pieces.

## Taps

`Guide.cue` says when there is a turn, a stop to get on or off at, or the end of the way. `Taps.swift` has both ways to tell the person:

- **With the screen on,** a turn to the left, a turn to the right, the next stop being the one to get off at, anything else, the arrival and a lost route each have their own tap.
- **With the wrist down,** the system lets an app tap only in a workout. Wayfinder isn't one and doesn't ask for Health, so each prompt is a notification with the watch's usual tap. Each one takes the place of the last, and a Focus doesn't hold them back, because they are Time Sensitive.

The app keeps its position with the wrist down because of the background mode for locations. It asks for notifications once, before the first trip.

## Below the ground

No position comes in a tunnel. Then the watch goes on by the timetable, and by how late the person was at the last position, like the iPhone. The system may also stop the app while no position comes. So the watch always has the prompts to get off this train and the ones right after it planned as notifications, 15 seconds after their time, and takes each back once the app has tapped. When a train gets later in the tunnel, the prompt comes too early.

After a missed train, the watch shows the times to expect with the next one (`Guide.coming`).

Off the route by public transport, the watch taps after 20 seconds, but doesn't look for a new trip on its own, because the person has to choose it.

## Trying it

`-tour` starts a debug build without an iPhone, with the screen that `WAYFINDER_SCREEN` names (`Tour.swift`). Taps can only be felt on a real watch.
