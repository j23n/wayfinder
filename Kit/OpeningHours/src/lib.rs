//! Opening hours for the Kit: opening-hours-rs behind three C functions (Kit/Sources/COpeningHours/include/opening_hours.h).
//!
//! The library loses the hours after midnight when the next day has a rule of its own: with "Fr 18:00-02:00; Sa 18:00-03:00" it is
//! closed on Saturday at 1:00. So this asks it twice for each day, for the hours before midnight and for those after.

use std::ffi::{CStr, c_char};

use chrono::{FixedOffset, NaiveDate};
use opening_hours::localization::{Coordinates, Country, TzLocation};
use opening_hours::{Context, OpeningHours, RuleKind};
use opening_hours_syntax::extended_time::ExtendedTime;
use opening_hours_syntax::rules::time::{Time, TimeEvent, TimeSelector, TimeSpan};
use opening_hours_syntax::rules::{OpeningHoursExpression, RuleOperator};

const DAY: i32 = 24 * 60;

pub struct Hours {
    before: OpeningHours,
    after: Option<OpeningHours>,
    coordinates: Option<Coordinates>,
}

impl Hours {
    pub fn new(text: &str, lat: f64, lon: f64) -> Option<Self> {
        let all: OpeningHours = tidy(text).parse().ok()?;
        let (before, after) = split(&without_notes(&all.get_expression(), text)?);
        let coordinates = Coordinates::try_from((lat, lon)).ok();
        let mut context = Context::default();
        if let Some(country) = coordinates.and_then(Country::try_from_coords) {
            context = context.with_holidays(country.holidays());
        }
        let ready = |e: OpeningHoursExpression| Some(e.to_string().parse::<OpeningHours>().ok()?.with_context(context.clone()));
        Some(Self { before: ready(before)?, after: match after { Some(e) => Some(ready(e)?), None => None }, coordinates })
    }

    /// The times that a day opens for, in minutes after its midnight. The last can end after the next one.
    pub fn day(&self, date: NaiveDate, offset: FixedOffset) -> Vec<(i32, i32)> {
        let mut out = self.open(&self.before, date, offset, 0);
        if let Some(after) = &self.after {
            out.extend(self.open(after, date, offset, DAY));
        }
        out.sort_unstable();
        let mut joined: Vec<(i32, i32)> = vec![];
        for (a, b) in out {
            match joined.last_mut() {
                Some(last) if a <= last.1 => last.1 = last.1.max(b),
                _ => joined.push((a, b)),
            }
        }
        joined
    }

    fn open(&self, hours: &OpeningHours, date: NaiveDate, offset: FixedOffset, shift: i32) -> Vec<(i32, i32)> {
        let schedule = match self.coordinates {
            // Sunrise and sunset depend on the place
            Some(c) => {
                let context = hours.get_context().clone().with_locale(TzLocation::new(offset).with_coords(c));
                hours.clone().with_context(context).schedule_at(date)
            }
            None => hours.schedule_at(date),
        };
        schedule
            .into_iter()
            .filter(|r| r.kind == RuleKind::Open)
            .map(|r| (i32::from(r.range.start.mins_from_midnight()) + shift, i32::from(r.range.end.mins_from_midnight()) + shift))
            .filter(|(a, b)| a < b)
            .collect()
    }
}

/// The minute of a day that a time is around, to tell whether a span goes over midnight.
fn around(t: &Time) -> i32 {
    match t {
        Time::Fixed(t) => i32::from(t.mins_from_midnight()),
        Time::Variable(v) => {
            i32::from(v.offset)
                + match v.event {
                    TimeEvent::Dawn => 390,
                    TimeEvent::Sunrise => 420,
                    TimeEvent::Sunset => 1140,
                    TimeEvent::Dusk => 1170,
                }
        }
    }
}

/// The library takes a rule with only a comment, such as `Sa "by appointment"`, as open all day. But nobody knows when it's open.
/// So that day doesn't count as open. When there are no other hours, there is nothing to know, and this is None.
fn without_notes(all: &OpeningHoursExpression, text: &str) -> Option<OpeningHoursExpression> {
    let mut out = all.clone();
    // The same rule to the library, but this one does say when
    if !text.contains("24/7") && !text.contains("00:00-24:00") {
        for rule in &mut out.rules {
            if rule.kind == RuleKind::Open && !rule.comment.is_empty() && rule.time_selector == TimeSelector::default() {
                rule.kind = RuleKind::Unknown;
            }
        }
    }
    let has = |kind| out.rules.iter().any(|r| r.kind == kind);
    if has(RuleKind::Unknown) && !has(RuleKind::Open) { None } else { Some(out) }
}

/// The hours before midnight, and those after it if there are any, as hours of the next day that are named after the day before.
fn split(all: &OpeningHoursExpression) -> (OpeningHoursExpression, Option<OpeningHoursExpression>) {
    let (mut before, mut after) = (all.clone(), OpeningHoursExpression { rules: vec![] });
    let mut goes_over = false;
    for rule in &mut before.rules {
        let mut late = rule.clone();
        late.time_selector.spans.clear();
        for span in &mut rule.time_selector.spans {
            let (from, mut to) = (around(&span.range.start), around(&span.range.end));
            if to <= from {
                to += DAY;
            }
            if to <= DAY || from >= DAY {
                continue;
            }
            let end = match span.range.end {
                Time::Fixed(t) if i32::from(t.mins_from_midnight()) > DAY => t.add_hours(-24).map(Time::Fixed),
                t => Some(t),
            };
            if let Some(end) = end {
                late.time_selector.spans.push(TimeSpan { range: Time::Fixed(ExtendedTime::MIDNIGHT_00)..end, open_end: false, repeats: None });
            }
            span.range.end = Time::Fixed(ExtendedTime::MIDNIGHT_24);
        }
        if !late.time_selector.spans.is_empty() && rule.kind != RuleKind::Closed {
            goes_over = true;
            after.rules.push(late);
        } else if rule.operator == RuleOperator::Normal {
            // It takes the place of the rules before it, also after midnight
            late.kind = RuleKind::Closed;
            late.time_selector = TimeSelector::default();
            after.rules.push(late);
        }
    }
    (before, goes_over.then_some(after))
}

/// Mends what mappers often write and the library doesn't read as they mean it: "Mo, Tu 9:00-12:00", "Mo-Fr 9:00-18:00,Sa 9:00-12:00",
/// "Mo-Fr9:00-12:00" and two spaces. Text in quotes stays as it is.
fn tidy(text: &str) -> String {
    const DAYS: [&str; 9] = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su", "PH", "SH"];
    let starts_with_day = |s: &str| DAYS.iter().any(|d| s.strip_prefix(d).is_some_and(|r| !r.starts_with(char::is_alphabetic)));
    let ends_with_day = |s: &str| DAYS.iter().any(|d| s.strip_suffix(d).is_some_and(|r| !r.ends_with(char::is_alphabetic)));
    let (mut out, mut quoted) = (String::new(), false);
    for (i, c) in text.char_indices() {
        if c == '"' {
            quoted = !quoted;
        }
        if !quoted {
            let rest = &text[i..];
            if c == ' ' && (out.ends_with(' ') || out.ends_with(',') && ends_with_day(&out[..out.len() - 1]) && starts_with_day(rest.trim_start())) {
                continue;
            }
            if c.is_ascii_digit() && ends_with_day(&out) || out.ends_with(',') && out[..out.len() - 1].ends_with(|c: char| c.is_ascii_digit()) && starts_with_day(rest) {
                out.push(' ');
            }
        }
        out.push(c);
    }
    out
}

/// # Safety
/// `text` is a C string in UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oh_open(text: *const c_char, lat: f64, lon: f64) -> *mut Hours {
    let text = unsafe { CStr::from_ptr(text) };
    text.to_str().ok().and_then(|t| Hours::new(t, lat, lon)).map_or(std::ptr::null_mut(), |h| Box::into_raw(Box::new(h)))
}

/// # Safety
/// `hours` is from `oh_open`, and `out` has room for `limit` pairs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oh_day(hours: *const Hours, year: i32, month: u32, day: u32, utc_offset: i32, out: *mut i32, limit: i32) -> i32 {
    let (Some(date), Some(offset)) = (NaiveDate::from_ymd_opt(year, month, day), FixedOffset::east_opt(utc_offset)) else { return 0 };
    let spans = unsafe { &*hours }.day(date, offset);
    let count = spans.len().min(limit.max(0) as usize);
    for (i, (from, to)) in spans.into_iter().take(count).enumerate() {
        unsafe {
            *out.add(2 * i) = from;
            *out.add(2 * i + 1) = to;
        }
    }
    count as i32
}

/// # Safety
/// `hours` is from `oh_open`, and isn't used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oh_close(hours: *mut Hours) {
    drop(unsafe { Box::from_raw(hours) });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day(text: &str, d: &str) -> Vec<(i32, i32)> {
        Hours::new(text, 44.4938, 11.3429).expect(text).day(d.parse().unwrap(), FixedOffset::east_opt(3600).unwrap())
    }

    #[test]
    fn keeps_hours_after_midnight_with_their_day() {
        let bar = "Mo-Th,Su 18:00-01:00; Fr 18:00-02:00; Sa 18:00-03:00";
        assert_eq!(day(bar, "2027-01-15"), [(1080, 1560)]);
        assert_eq!(day(bar, "2027-01-16"), [(1080, 1620)]);
        assert_eq!(day(bar, "2027-01-17"), [(1080, 1500)]);
        // Friday's own rule also takes the place of what comes after its midnight
        assert_eq!(day("Mo-Su 18:00-02:00; Fr 18:00-22:00", "2027-01-15"), [(1080, 1320)]);
        assert_eq!(day("18:00-02:00; We off", "2027-01-13"), []);
        assert_eq!(day("24/7", "2027-01-13"), [(0, 1440)]);
    }

    #[test]
    fn knows_holidays_and_the_sun() {
        assert_eq!(day("Mo-Fr 09:00-18:00; PH off", "2027-01-06"), []); // Epiphany
        assert_eq!(day("Mo-Fr 09:00-18:00; PH off", "2027-01-07"), [(540, 1080)]);
        let sun = day("sunrise-sunset", "2027-01-13");
        assert!(sun.len() == 1 && (460..480).contains(&sun[0].0) && (1000..1030).contains(&sun[0].1), "{sun:?}");
        let night = day("sunset-sunrise", "2027-01-13");
        assert!(night.len() == 1 && night[0].0 > 1000 && night[0].1 > 1440 + 450, "{night:?}");
    }

    #[test]
    fn a_comment_says_no_times() {
        for text in ["\"variabile\"", "Su \"reservation required\"", "Fr-We open \"midi et soir\"", "\"by appointment\"; PH off"] {
            assert!(Hours::new(text, 44.0, 11.0).is_none(), "{text}");
        }
        // The other days stay as they are. January 15 is a Friday
        let weekend = "Mo-Fr 09:00-18:00; Sa \"by appointment\"";
        assert_eq!(day(weekend, "2027-01-15"), [(540, 1080)]);
        assert_eq!(day(weekend, "2027-01-16"), []);
        assert_eq!(day("Fr 18:00-02:00; Sa \"by appointment\"", "2027-01-15"), [(1080, 1560)]);
        assert_eq!(day("Mo-Fr 08:45-18:00 || \"orario estivo\"", "2027-01-15"), [(525, 1080)]);
        assert_eq!(day("Mo-Fr 08:45-18:00 || \"orario estivo\"", "2027-01-16"), []);
        // These have times, and only say more about them
        assert_eq!(day("Mo-Fr 14:30-15:30 \"on appointment\"", "2027-01-15"), [(870, 930)]);
        assert_eq!(day("24/7 \"ring the bell\"", "2027-01-15"), [(0, 1440)]);
    }

    #[test]
    fn reads_what_mappers_write() {
        assert_eq!(day("Mo, We 09:00-12:00,Sa 10:00-12:00", "2027-01-11"), [(540, 720)]);
        assert_eq!(day("Mo, We 09:00-12:00,Sa 10:00-12:00", "2027-01-16"), [(600, 720)]);
        assert_eq!(day("Mo-Tu  09:00-12:00; We-Su09:00-13:00", "2027-01-13"), [(540, 780)]);
        assert!(Hours::new("by appointment, call us", 44.0, 11.0).is_none());
    }
}
