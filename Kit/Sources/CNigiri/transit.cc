#include "transit.h"

#include <algorithm>
#include <cstdio>
#include <map>
#include <memory>
#include <set>
#include <span>
#include <vector>

#include "cista/io.h"
#include "cista/serialization.h"

#include "geo/latlng.h"

#include "nigiri/routing/get_fastest_direct.h"
#include "nigiri/routing/one_to_all.h"
#include "nigiri/routing/raptor/raptor_state.h"
#include "nigiri/routing/raptor_search.h"
#include "nigiri/rt/frun.h"
#include "nigiri/shapes_storage.h"
#include "nigiri/timetable.h"

namespace n = nigiri;
namespace r = nigiri::routing;

struct wt_timetable {
  cista::wrapped<n::timetable> tt_;
  std::unique_ptr<n::shapes_storage> shapes_;
};

struct wt_result {
  std::vector<wt_journey> journeys_;
  std::vector<wt_leg> legs_;
  std::vector<wt_call> calls_;
  std::vector<wt_point> points_;
  std::vector<wt_departure> departures_;
  std::vector<wt_way> ways_;
};

namespace {

wt_text text(std::string_view const s) { return {s.data(), static_cast<std::int32_t>(s.size())}; }

std::int64_t seconds(n::unixtime_t const t) {
  return std::chrono::duration_cast<std::chrono::seconds>(t.time_since_epoch()).count();
}

n::unixtime_t minute(std::int64_t const s) {
  return n::unixtime_t{std::chrono::duration_cast<n::i32_minutes>(std::chrono::seconds{s})};
}

std::int32_t color(n::route_color const c) {
  auto const v = to_idx(c.color_);
  return (v >> 24U) == 0U ? -1 : static_cast<std::int32_t>(v & 0xFFFFFFU);
}

// Where a vehicle goes: what its sign says, or its last stop when the operator doesn't say, as with Trenitalia's trains.
wt_text headsign(n::rt::frun const& run, n::rt::run_stop const& at) {
  auto const sign = at.direction(n::lang_t{}, n::event_type::kDep);
  return text(sign.empty() ? run[static_cast<n::stop_idx_t>(run.size() - 1U)].name(n::lang_t{}) : sign);
}

n::location_idx_t loc(std::uint32_t const i) { return n::location_idx_t{i}; }

wt_line line(n::timetable const& tt, n::trip_idx_t const trip) { return {to_idx(tt.trip_id_src_[trip]), to_idx(tt.trip_route_id_[trip])}; }

// The ways of a line that lead through one of the stops, or all of them without any. Those that it takes most often come first,
// and at most `limit` of them.
void add_ways(wt_timetable const* t, wt_line const id, std::span<std::uint32_t const> const stops, std::size_t const limit, wt_result& out) {
  auto const& tt = *t->tt_;
  // A vehicle can go on as another line, so each has only this line's part of the stops
  struct way {
    int runs_{0};
    n::transport trip_{};
    n::interval<n::stop_idx_t> range_{};
  };
  auto ways = std::map<std::vector<std::uint32_t>, way>{};
  for (auto const trip : tt.route_ids_.at(n::source_idx_t{id.source}).route_id_trips_[n::route_id_idx_t{id.line}]) {
    for (auto const& [transport, range] : tt.trip_transport_ranges_[trip]) {
      auto const& days = tt.bitfields_[tt.transport_traffic_days_[transport]];
      if (days.none()) {
        continue;
      }
      auto called = std::vector<std::uint32_t>{};
      for (auto const i : range) {
        called.push_back(to_idx(n::stop{tt.route_location_seq_[tt.transport_route_[transport]][i]}.location_idx()));
      }
      auto& w = ways[called];
      if (w.runs_ == 0) {
        auto day = 0U;
        while (!days.test(day)) {
          ++day;
        }
        w.trip_ = {transport, n::day_idx_t{day}};
        w.range_ = range;
      }
      w.runs_ += static_cast<int>(days.count());
    }
  }
  auto sorted = std::vector<way>{};
  for (auto const& [_, w] : ways) {
    sorted.push_back(w);
  }
  std::stable_sort(sorted.begin(), sorted.end(), [](way const& a, way const& b) { return a.runs_ > b.runs_; });
  auto count = std::size_t{0};
  for (auto const& w : sorted) {
    auto const run = n::rt::frun::from_t(tt, nullptr, w.trip_);
    auto const is_there = [&](n::stop_idx_t const i) { return std::find(stops.begin(), stops.end(), to_idx(run[i].get_location_idx())) != stops.end(); };
    if (w.range_.size() < 2U || (!stops.empty() && std::none_of(w.range_.begin(), w.range_.end(), is_there))) {
      continue;
    }
    auto const on = run[w.range_.from_];
    auto x = wt_way{text(on.route_short_name(n::event_type::kDep, n::lang_t{})), text(on.route_long_name(n::event_type::kDep, n::lang_t{})),
                    static_cast<std::int32_t>(on.get_clasz(n::event_type::kDep)), color(on.get_route_color(n::event_type::kDep)), id, w.runs_,
                    static_cast<std::int32_t>(out.calls_.size()), static_cast<std::int32_t>(w.range_.size()), static_cast<std::int32_t>(out.points_.size()), 0};
    for (auto const i : w.range_) {
      auto const p = run[i].pos();
      out.calls_.push_back({text(run[i].name(n::lang_t{})), p.lat(), p.lng(), 0, 0});
    }
    run.for_each_shape_point(t->shapes_.get(), w.range_, [&](geo::latlng const& p) { out.points_.push_back({p.lat(), p.lng()}); });
    x.points = static_cast<std::int32_t>(out.points_.size()) - x.first_point;
    out.ways_.push_back(x);
    if (++count == limit) {
      break;
    }
  }
}

// What nigiri found, as the plain lists that Swift reads.
std::unique_ptr<wt_result> result(wt_timetable const* t, n::pareto_set<r::journey> const& journeys) {
  auto const& tt = *t->tt_;
  auto out = std::make_unique<wt_result>();
  for (auto const& j : journeys) {
    if (j.error_) {
      continue;
    }
    auto journey = wt_journey{seconds(j.departure_time()), seconds(j.arrival_time()), 0, static_cast<std::int32_t>(out->legs_.size()), 0};
    for (auto const& leg : j.legs_) {
      auto x = wt_leg{};
      auto const place = [&](n::location_idx_t const l) { return tt.locations_.coordinates_[l]; };
      x.from = to_idx(leg.from_);
      x.to = to_idx(leg.to_);
      x.leave = seconds(leg.dep_time_);
      x.arrive = seconds(leg.arr_time_);
      auto const a = place(leg.from_), b = place(leg.to_);
      x.from_lat = a.lat(), x.from_lon = a.lng(), x.to_lat = b.lat(), x.to_lon = b.lng();
      x.to_name = text(tt.get_default_name(leg.to_));
      x.color = -1;
      x.first_call = static_cast<std::int32_t>(out->calls_.size());
      x.first_point = static_cast<std::int32_t>(out->points_.size());
      if (auto const ride = leg.get_run(); ride.has_value()) {
        auto const run = n::rt::frun{tt, nullptr, ride->r_};
        auto const on = run[ride->stop_range_.from_];
        x.is_ride = true;
        x.line = text(on.route_short_name(n::event_type::kDep, n::lang_t{}));
        x.line_name = text(on.route_long_name(n::event_type::kDep, n::lang_t{}));
        x.headsign = headsign(run, on);
        x.kind = static_cast<std::int32_t>(on.get_clasz(n::event_type::kDep));
        x.color = color(on.get_route_color(n::event_type::kDep));
        for (auto const i : ride->stop_range_) {
          auto const s = run[i];
          auto const p = s.pos();
          auto const first = i == ride->stop_range_.from_, last = i + 1 == ride->stop_range_.to_;
          out->calls_.push_back({text(s.name(n::lang_t{})), p.lat(), p.lng(), seconds(s.time(first ? n::event_type::kDep : n::event_type::kArr)),
                                 seconds(s.time(last ? n::event_type::kArr : n::event_type::kDep))});
        }
        run.for_each_shape_point(t->shapes_.get(), ride->stop_range_, [&](geo::latlng const& p) { out->points_.push_back({p.lat(), p.lng()}); });
        ++journey.rides;
      }
      x.calls = static_cast<std::int32_t>(out->calls_.size()) - x.first_call;
      x.points = static_cast<std::int32_t>(out->points_.size()) - x.first_point;
      out->legs_.push_back(x);
      ++journey.legs;
    }
    out->journeys_.push_back(journey);
  }
  return out;
}

// Maps the file instead of reading it, so that only the parts that a search needs take memory, and the system can drop them again.
// cista writes to some of the pages, and keeps those to itself. It doesn't compare the file's checksum, which would read all of
// it: a download was already checked, and its size is checked each time.
cista::wrapped<n::timetable> open(std::filesystem::path const& file) {
  auto mapped = cista::mmap{file.string().c_str(), cista::mmap::protection::COPY_ON_WRITE};
  // Without WITH_INTEGRITY, but with the room that it takes in the file
  constexpr auto const mode = cista::mode::WITH_STATIC_VERSION | cista::mode::SKIP_INTEGRITY | cista::mode::UNCHECKED;
  auto const tt = cista::deserialize<n::timetable, mode>(mapped);
  return {cista::memory_holder{cista::buf{std::move(mapped)}}, tt};
}

}  // namespace

extern "C" {

wt_timetable* wt_open(char const* folder, char* problem, std::int32_t const size) {
  try {
    auto const p = std::filesystem::path{folder};
    auto t = std::make_unique<wt_timetable>(wt_timetable{open(p / "tt.bin"), nullptr});
    if (std::filesystem::exists(p / "shapes")) {
      t->shapes_ = std::make_unique<n::shapes_storage>(p / "shapes", cista::mmap::protection::READ);
    }
    return t.release();
  } catch (std::exception const& e) {
    std::snprintf(problem, static_cast<std::size_t>(size), "%s", e.what());
    return nullptr;
  }
}

void wt_close(wt_timetable* t) { delete t; }

std::int32_t wt_stops_near(wt_timetable const* t, double const lat, double const lon, double const meters, wt_place* out, std::int32_t const limit) {
  auto const& l = t->tt_->locations_;
  auto const at = geo::latlng{lat, lon};
  auto found = std::vector<std::pair<double, n::location_idx_t>>{};
  l.rtree_.search(geo::box{at, meters}.min_.lnglat_float(), geo::box{at, meters}.max_.lnglat_float(),
                  [&](auto, auto, n::location_idx_t const i) {
                    if (!l.is_virt(i) && !t->tt_->location_routes_[i].empty()) {
                      if (auto const d = geo::distance(at, l.coordinates_[i]); d <= meters) {
                        found.emplace_back(d, i);
                      }
                    }
                    return true;
                  });
  std::sort(found.begin(), found.end());
  auto const count = std::min(static_cast<std::size_t>(limit), found.size());
  for (auto i = 0U; i != count; ++i) {
    auto const s = found[i].second;
    out[i] = {to_idx(s), text(t->tt_->get_default_name(s)), l.coordinates_[s].lat(), l.coordinates_[s].lng()};
  }
  return static_cast<std::int32_t>(count);
}

std::int32_t wt_walks_to(wt_timetable const* t, std::uint32_t const stop, wt_walk* out, std::int32_t const limit) {
  auto count = std::int32_t{0};
  auto const add = [&](n::location_idx_t const l, std::int32_t const minutes) {
    if (count < limit) {
      out[count++] = {to_idx(l), minutes};
    }
  };
  add(loc(stop), 0);
  for (auto const& f : t->tt_->locations_.footpaths_in_[n::kDefaultProfile][loc(stop)]) {
    if (f.target() != loc(stop) && !t->tt_->location_routes_[f.target()].empty()) {
      add(f.target(), static_cast<std::int32_t>(f.duration().count()));
    }
  }
  return count;
}

wt_result* wt_search(wt_timetable const* t, wt_walk const* starts, std::int32_t const starts_count, wt_walk const* ends, std::int32_t const ends_count,
                     std::int64_t const from, std::int64_t const to, std::int64_t const latest, std::int32_t const wanted,
                     std::int32_t const on_foot, std::int32_t const change) {
  try {
    auto const& tt = *t->tt_;
    auto q = r::query{};
    q.start_time_ = n::interval<n::unixtime_t>{minute(from), minute(to)};
    q.start_match_mode_ = q.dest_match_mode_ = r::location_match_mode::kIntermodal;
    for (auto const& w : std::span{starts, static_cast<std::size_t>(starts_count)}) {
      q.start_.add({loc(w.stop), n::duration_t{w.minutes}, 0U});
    }
    for (auto const& w : std::span{ends, static_cast<std::size_t>(ends_count)}) {
      q.destination_.add({loc(w.stop), n::duration_t{w.minutes}, 0U});
    }
    q.max_interval_ = n::interval<n::unixtime_t>{minute(from), minute(latest)};
    // Without a limit, nigiri takes the shortest walk by a stop that is close to both places
    q.fastest_direct_ = on_foot > 0 ? n::duration_t{on_foot} : r::kUnreachableDirect;
    q.min_connection_count_ = static_cast<unsigned>(wanted);
    q.extend_interval_later_ = true;
    if (change > 0) {
      q.transfer_time_settings_.default_ = false;
      q.transfer_time_settings_.additional_time_ = n::duration_t{change};
    }

    auto search = r::search_state{};
    auto raptor = r::raptor_state{};
    auto const found = r::raptor_search(tt, nullptr, search, raptor, std::move(q), n::direction::kForward);

    return result(t, *found.journeys_).release();
  } catch (std::exception const&) {
    return nullptr;
  }
}

wt_result* wt_search_back(wt_timetable const* t, wt_walk const* starts, std::int32_t const starts_count, wt_walk const* ends, std::int32_t const ends_count,
                          std::int64_t const by, std::int32_t const minutes) {
  try {
    // It starts at the end, and goes back in time
    auto q = r::query{};
    q.start_time_ = minute(by);
    q.start_match_mode_ = q.dest_match_mode_ = r::location_match_mode::kIntermodal;
    for (auto const& w : std::span{ends, static_cast<std::size_t>(ends_count)}) {
      q.start_.add({loc(w.stop), n::duration_t{w.minutes}, 0U});
    }
    for (auto const& w : std::span{starts, static_cast<std::size_t>(starts_count)}) {
      q.destination_.add({loc(w.stop), n::duration_t{w.minutes}, 0U});
    }
    q.max_travel_time_ = n::duration_t{minutes};
    q.fastest_direct_ = r::kUnreachableDirect;
    auto search = r::search_state{};
    auto raptor = r::raptor_state{};
    auto const found = r::raptor_search(*t->tt_, nullptr, search, raptor, std::move(q), n::direction::kBackward);
    return result(t, *found.journeys_).release();
  } catch (std::exception const&) {
    return nullptr;
  }
}

wt_result* wt_search_over(wt_timetable const* const* timetables, std::int64_t const* times, std::int32_t const count, wt_walk const* starts,
                          std::int32_t const starts_count, wt_walk const* ends, std::int32_t const ends_count, double const meters, std::int32_t const change,
                          std::int32_t const hours) {
  // A stop that someone can get to, and after how many minutes another line can leave there
  struct spot {
    geo::latlng pos_;
    std::int32_t minutes_;
  };

  try {
    auto const most = hours * 60;
    auto spots = std::vector<spot>{};
    for (auto const& w : std::span{starts, static_cast<std::size_t>(starts_count)}) {
      spots.push_back({timetables[0]->tt_->locations_.coordinates_[loc(w.stop)], w.minutes});
    }
    // From the spots to the stops of a timetable at the same places
    auto const query = [&](std::int32_t const i) {
      auto const& tt = *timetables[i]->tt_;
      auto q = r::query{};
      q.start_time_ = minute(times[i]);
      q.start_match_mode_ = q.dest_match_mode_ = r::location_match_mode::kIntermodal;
      for (auto const& s : spots) {
        auto const area = geo::box{s.pos_, meters};
        tt.locations_.rtree_.search(area.min_.lnglat_float(), area.max_.lnglat_float(), [&](auto, auto, n::location_idx_t const l) {
          if (!tt.locations_.is_virt(l) && !tt.location_routes_[l].empty() && geo::distance(s.pos_, tt.locations_.coordinates_[l]) <= meters) {
            q.start_.add({l, n::duration_t{s.minutes_}, 0U});
          }
          return true;
        });
      }
      return q;
    };

    for (auto i = 0; i + 1 < count; ++i) {
      auto const& tt = *timetables[i]->tt_;
      auto q = query(i);
      if (q.start_.empty()) {
        continue;
      }
      q.max_travel_time_ = n::duration_t{most};
      auto const reached = r::one_to_all<n::direction::kForward>(tt, nullptr, q);
      for (auto l = n::location_idx_t{0U}; l != tt.n_locations(); ++l) {
        if (tt.locations_.is_virt(l) || tt.location_routes_[l].empty()) {
          continue;
        }
        auto const fastest = r::get_fastest_one_to_all_offsets(tt, reached, n::direction::kForward, l, minute(times[i]), r::kMaxTransfers);
        // The spots that the last timetable led to are in the list already
        if (fastest.k_ != 0U && fastest.duration_ < most) {
          spots.push_back({tt.locations_.coordinates_[l], fastest.duration_ + change});
        }
      }
    }

    auto q = query(count - 1);
    if (q.start_.empty()) {
      return nullptr;
    }
    for (auto const& w : std::span{ends, static_cast<std::size_t>(ends_count)}) {
      q.destination_.add({loc(w.stop), n::duration_t{w.minutes}, 0U});
    }
    q.max_travel_time_ = n::duration_t{most * 2};
    q.fastest_direct_ = r::kUnreachableDirect;
    auto const* last = timetables[count - 1];
    auto search = r::search_state{};
    auto raptor = r::raptor_state{};
    auto const found = r::raptor_search(*last->tt_, nullptr, search, raptor, std::move(q), n::direction::kForward);
    return result(last, *found.journeys_).release();
  } catch (std::exception const&) {
    return nullptr;
  }
}

wt_result* wt_departures(wt_timetable const* t, std::uint32_t const* stops, std::int32_t const stops_count, std::int64_t const from, std::int64_t const to,
                         std::int32_t const limit) {
  try {
    auto const& tt = *t->tt_;
    auto out = std::make_unique<wt_result>();
    auto const first = tt.day_idx_mam(minute(from)).first, last = tt.day_idx_mam(minute(to)).first;
    for (auto const stop : std::span{stops, static_cast<std::size_t>(stops_count)}) {
      n::for_each_route_at_stop(tt, loc(stop), [&](n::location_idx_t const here, n::route_idx_t const route) {
        auto const seq = tt.route_location_seq_[route];
        for (auto i = 0U; i + 1U < seq.size(); ++i) {
          auto const s = n::stop{seq[i]};
          if (s.location_idx() != here || !s.in_allowed()) {
            continue;
          }
          for (auto const tr : tt.route_transport_ranges_[route]) {
            auto const& days = tt.bitfields_[tt.transport_traffic_days_[tr]];
            auto const mam = tt.event_mam(route, tr, static_cast<n::stop_idx_t>(i), n::event_type::kDep);
            for (auto d = static_cast<int>(to_idx(first)) - mam.days(); d <= static_cast<int>(to_idx(last)) - mam.days(); ++d) {
              if (d < 0 || !days.test(static_cast<std::size_t>(d))) {
                continue;
              }
              auto const trip = n::transport{tr, n::day_idx_t{d}};
              auto const at = seconds(tt.event_time(trip, static_cast<n::stop_idx_t>(i), n::event_type::kDep));
              if (at < from || at >= to) {
                continue;
              }
              auto const run = n::rt::frun::from_t(tt, nullptr, trip);
              auto const x = run[static_cast<n::stop_idx_t>(i)];
              auto const start = run[n::stop_idx_t{0U}].pos();
              out->departures_.push_back({text(x.route_short_name(n::event_type::kDep, n::lang_t{})), text(x.route_long_name(n::event_type::kDep, n::lang_t{})),
                                          headsign(run, x), static_cast<std::int32_t>(x.get_clasz(n::event_type::kDep)),
                                          color(x.get_route_color(n::event_type::kDep)), at, line(tt, x.get_trip_idx(n::event_type::kDep)),
                                          start.lat(), start.lng()});
            }
          }
        }
      });
    }
    std::sort(out->departures_.begin(), out->departures_.end(), [](auto const& a, auto const& b) { return a.time < b.time; });
    if (out->departures_.size() > static_cast<std::size_t>(limit)) {
      out->departures_.resize(static_cast<std::size_t>(limit));
    }
    return out.release();
  } catch (std::exception const&) {
    return nullptr;
  }
}

wt_result* wt_ways_of(wt_timetable const* t, wt_line const line) {
  try {
    auto out = std::make_unique<wt_result>();
    add_ways(t, line, {}, 40U, *out);
    return out.release();
  } catch (std::exception const&) {
    return nullptr;
  }
}

wt_result* wt_ways_at(wt_timetable const* t, std::uint32_t const* stops, std::int32_t const stops_count) {
  try {
    auto const& tt = *t->tt_;
    auto const here = std::span{stops, static_cast<std::size_t>(stops_count)};
    auto lines = std::set<std::pair<std::uint32_t, std::uint32_t>>{};
    for (auto const stop : here) {
      for (auto const route : tt.location_routes_[loc(stop)]) {
        for (auto const tr : tt.route_transport_ranges_[route]) {
          for (auto const section : tt.transport_to_trip_section_[tr]) {
            for (auto const trip : tt.merged_trips_[section]) {
              auto const x = line(tt, trip);
              lines.emplace(x.source, x.line);
            }
          }
        }
      }
    }
    auto out = std::make_unique<wt_result>();
    for (auto const& [source, id] : lines) {
      add_ways(t, {source, id}, here, 1U, *out);
    }
    return out.release();
  } catch (std::exception const&) {
    return nullptr;
  }
}

std::int32_t wt_journeys(wt_result const* r, wt_journey const** out) {
  *out = r->journeys_.data();
  return static_cast<std::int32_t>(r->journeys_.size());
}
wt_leg const* wt_legs(wt_result const* r) { return r->legs_.data(); }
wt_call const* wt_calls(wt_result const* r) { return r->calls_.data(); }
wt_point const* wt_points(wt_result const* r) { return r->points_.data(); }
std::int32_t wt_departure_list(wt_result const* r, wt_departure const** out) {
  *out = r->departures_.data();
  return static_cast<std::int32_t>(r->departures_.size());
}
std::int32_t wt_way_list(wt_result const* r, wt_way const** out) {
  *out = r->ways_.data();
  return static_cast<std::int32_t>(r->ways_.size());
}
void wt_free(wt_result* r) { delete r; }
}
