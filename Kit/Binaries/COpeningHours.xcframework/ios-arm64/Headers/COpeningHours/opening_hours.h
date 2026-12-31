// OpenStreetMap's opening_hours, read by opening-hours-rs (https://github.com/remi-dupre/opening-hours-rs).
#pragma once
#include <stdint.h>

typedef struct oh_hours oh_hours;

/// The hours of a place, or NULL when the text can't be read. The place tells its country's holidays, sunrise and sunset.
oh_hours *_Nullable oh_open(char const *_Nonnull text, double lat, double lon);

/// The times that a day opens for, as pairs of minutes after its midnight, in order. The last can end after the next midnight.
/// `utc_offset` is in seconds. Gives how many pairs there are, at most `limit`.
int32_t oh_day(oh_hours const *_Nonnull hours, int32_t year, uint32_t month, uint32_t day, int32_t utc_offset, int32_t *_Nonnull out, int32_t limit);

void oh_close(oh_hours *_Nonnull hours);
