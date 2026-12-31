// What the copied part of nigiri refers to and Wayfinder never calls: live times, cancelling a search and time zones
// (times come out as seconds since 1970). They stand in for libraries that the app would otherwise need.
#include <cmath>
#include <numbers>

#include "ctx/cancel.h"
#include "date/tz.h"
#include "geo/latlng.h"

#include "nigiri/loader/gtfs/noon_offsets.h"
#include "nigiri/loader/gtfs/route.h"

namespace ctx {
void throw_if_cancelled() {}
}  // namespace ctx

namespace date {
time_zone const* locate_zone(std::string_view) { return nullptr; }
sys_info time_zone::get_info_impl(sys_seconds) const { return {}; }
}  // namespace date

namespace nigiri::loader::gtfs {
clasz to_clasz(std::uint16_t) { return clasz::kOther; }
duration_t get_noon_offset(date::local_days, date::time_zone const*) { return duration_t{0}; }
}  // namespace nigiri::loader::gtfs

// The geo library's own needs Boost.Geometry for this one function.
namespace geo {
double distance(latlng const& a, latlng const& b) {
  constexpr auto const kRadians = std::numbers::pi / 180.0;
  auto const y = std::sin((b.lat_ - a.lat_) * kRadians / 2.0), x = std::sin((b.lng_ - a.lng_) * kRadians / 2.0);
  return 2.0 * 6371000.8 * std::asin(std::min(1.0, std::sqrt(y * y + std::cos(a.lat_ * kRadians) * std::cos(b.lat_ * kRadians) * x * x)));
}
}  // namespace geo
