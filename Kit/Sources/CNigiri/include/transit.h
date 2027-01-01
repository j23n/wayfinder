#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// Wayfinder's small C interface to nigiri, for Swift. Times are seconds since 1970, UTC.

/// Text that belongs to the timetable or to a result. It has no zero at its end.
typedef struct { const char* _Nullable bytes; int32_t count; } wt_text;

typedef struct { uint32_t stop; int32_t minutes; } wt_walk;
typedef struct { uint32_t stop; wt_text name; double lat, lon; } wt_place;
typedef struct { wt_text name; double lat, lon; int64_t arrive, leave; } wt_call;
typedef struct { double lat, lon; } wt_point;

typedef struct {
  bool is_ride;
  uint32_t from, to;
  int64_t leave, arrive;
  double from_lat, from_lon, to_lat, to_lon;
  wt_text to_name;
  wt_text line, line_name, headsign;
  /// nigiri's class of vehicle
  int32_t kind;
  /// 0xRRGGBB, or -1
  int32_t color;
  int32_t first_call, calls, first_point, points;
} wt_leg;

typedef struct { int64_t leave, arrive; int32_t rides, first_leg, legs; } wt_journey;
/// A line in the operator's file that it is from. Only this timetable knows the numbers.
typedef struct { uint32_t source, line; } wt_line;
/// `from_lat` and `from_lon` are where the trip begins.
typedef struct { wt_text line, line_name, headsign; int32_t kind, color; int64_t time; wt_line id; double from_lat, from_lon; } wt_departure;
/// The stops that a line calls at on its way to one of its ends, without times, and how often it goes there in the whole timetable.
typedef struct { wt_text line, line_name; int32_t kind, color; wt_line id; int32_t runs, first_call, calls, first_point, points; } wt_way;

typedef struct wt_timetable wt_timetable;
typedef struct wt_result wt_result;

wt_timetable* _Nullable wt_open(const char* _Nonnull folder, char* _Nonnull problem, int32_t size);
void wt_close(wt_timetable* _Nonnull);

/// Stops with at least one line, the closest first.
int32_t wt_stops_near(const wt_timetable* _Nonnull, double lat, double lon, double meters, wt_place* _Nonnull out, int32_t limit);

/// The stops from which the timetable lets someone walk to a stop, with the minutes it takes. The stop itself comes first.
int32_t wt_walks_to(const wt_timetable* _Nonnull, uint32_t stop, wt_walk* _Nonnull out, int32_t limit);

/// The best journeys that leave between two times: none of them leaves later, arrives earlier and changes less often than another.
/// Looks past `to`, up to `latest`, until there are as many as wanted.
/// - Parameter on_foot: minutes for walking the whole way. A journey that is no faster isn't in the result. With 0, there is no such limit.
/// - Parameter change: minutes that each change takes more than the timetable says.
wt_result* _Nullable wt_search(const wt_timetable* _Nonnull, const wt_walk* _Nonnull starts, int32_t starts_count, const wt_walk* _Nonnull ends, int32_t ends_count,
                               int64_t from, int64_t to, int64_t latest, int32_t wanted, int32_t on_foot, int32_t change);

/// The journeys that leave last and arrive by a time, after at most some minutes.
wt_result* _Nullable wt_search_back(const wt_timetable* _Nonnull, const wt_walk* _Nonnull starts, int32_t starts_count, const wt_walk* _Nonnull ends,
                                    int32_t ends_count, int64_t by, int32_t minutes);

/// The journeys in the last of several maps' timetables that arrive first, for someone who leaves at a time and gets to its stops
/// with those before it. Stops of two timetables within `meters` of each other are the same, and changing there takes `change` minutes.
/// Each journey in the result starts with a walk to its first stop that takes as long as getting there does.
/// - Parameters:
///   - times: when they leave, for each timetable. They may be some weeks apart, when one has ended.
///   - starts: stops of the first timetable. `ends` has some of the last one.
///   - hours: how long getting to the stop may take. The whole journey may take twice as long.
wt_result* _Nullable wt_search_over(const wt_timetable* _Nonnull const* _Nonnull timetables, const int64_t* _Nonnull times, int32_t count, const wt_walk* _Nonnull starts,
                                    int32_t starts_count, const wt_walk* _Nonnull ends, int32_t ends_count, double meters, int32_t change, int32_t hours);
wt_result* _Nullable wt_departures(const wt_timetable* _Nonnull, const uint32_t* _Nonnull stops, int32_t stops_count, int64_t from, int64_t to, int32_t limit);

/// The ways of a line, the one that it takes most often first.
wt_result* _Nullable wt_ways_of(const wt_timetable* _Nonnull, wt_line line);

/// The way that each of the lines at some stops takes through them most often.
wt_result* _Nullable wt_ways_at(const wt_timetable* _Nonnull, const uint32_t* _Nonnull stops, int32_t stops_count);

int32_t wt_journeys(const wt_result* _Nonnull, const wt_journey* _Nullable * _Nonnull);
const wt_leg* _Nullable wt_legs(const wt_result* _Nonnull);
const wt_call* _Nullable wt_calls(const wt_result* _Nonnull);
const wt_point* _Nullable wt_points(const wt_result* _Nonnull);
int32_t wt_departure_list(const wt_result* _Nonnull, const wt_departure* _Nullable * _Nonnull);
int32_t wt_way_list(const wt_result* _Nonnull, const wt_way* _Nullable * _Nonnull);
void wt_free(wt_result* _Nonnull);

#ifdef __cplusplus
}
#endif
