#pragma once
#include <string>
// Stands in for the header that protobuf makes. Wayfinder has no live times.
namespace transit_realtime {
struct TripDescriptor {
  bool has_trip_id() const { return false; }
  bool has_route_id() const { return false; }
  bool has_direction_id() const { return false; }
  bool has_start_date() const { return false; }
  bool has_start_time() const { return false; }
  std::string const& trip_id() const { return none_; }
  std::string const& route_id() const { return none_; }
  std::string const& start_date() const { return none_; }
  std::string const& start_time() const { return none_; }
  std::string DebugString() const { return none_; }
  unsigned direction_id() const { return 0; }
  std::string none_;
};
}  // namespace transit_realtime
