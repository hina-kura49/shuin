//! Deadlines: a local date, with or without a time.
//!
//! Stored in todos.json as text in local time, `2026-12-20` or `2026-12-20T15:00`, so the file stays
//! readable and a deadline means the same wall-clock time after moving between time zones.

use jiff::civil::{Date, DateTime, Time, Weekday};
use jiff::{Timestamp, ToSpan, tz::TimeZone};
use serde::{Deserialize, Deserializer, Serialize, Serializer};

/// A date-only deadline is announced at this hour on the day.
pub const DATE_ONLY_NOTIFY_HOUR: i8 = 9;
/// Deadlines within this many days (after today) count as "soon".
pub const SOON_DAYS: i32 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Due {
    pub date: Date,
    pub time: Option<Time>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum DueState {
    Overdue,
    Today,
    Soon,
    Later,
}

/// The parts of "now" that deadlines are compared with.
#[derive(Debug, Clone, Copy)]
pub struct Now {
    pub date: Date,
    pub time: Time,
}

impl Now {
    pub fn local() -> Now {
        Now::at(TimeZone::system().to_datetime(Timestamp::now()))
    }

    pub fn at(dt: DateTime) -> Now {
        Now {
            date: dt.date(),
            time: dt.time(),
        }
    }

    fn datetime(&self) -> DateTime {
        self.date.to_datetime(self.time)
    }
}

impl Due {
    /// The moment it is overdue: the time itself, or the end of the day.
    fn deadline(&self) -> DateTime {
        match self.time {
            Some(t) => self.date.to_datetime(t),
            None => self
                .date
                .tomorrow()
                .map(|d| d.to_datetime(Time::midnight()))
                .unwrap_or(DateTime::MAX),
        }
    }

    /// When to send the reminder.
    pub fn notify_at(&self) -> DateTime {
        match self.time {
            Some(t) => self.date.to_datetime(t),
            None => self
                .date
                .to_datetime(Time::constant(DATE_ONLY_NOTIFY_HOUR, 0, 0, 0)),
        }
    }

    pub fn state(&self, now: Now) -> DueState {
        if now.datetime() >= self.deadline() {
            DueState::Overdue
        } else if self.date == now.date {
            DueState::Today
        } else if self.date <= now.date.saturating_add(SOON_DAYS.days()) {
            DueState::Soon
        } else {
            DueState::Later
        }
    }

    pub fn key(&self) -> String {
        match self.time {
            Some(t) => format!("{}T{}", self.date, t.strftime("%H:%M")),
            None => self.date.to_string(),
        }
    }

    pub fn parse_key(s: &str) -> Option<Due> {
        match s.split_once('T') {
            Some((d, t)) => Some(Due {
                date: d.parse().ok()?,
                time: Some(parse_time(t)?),
            }),
            None => Some(Due {
                date: s.parse().ok()?,
                time: None,
            }),
        }
    }

    /// "2026-12-20 15:00" for the command line.
    pub fn display(&self) -> String {
        self.key().replace('T', " ")
    }
}

impl Serialize for Due {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&self.key())
    }
}

impl<'de> Deserialize<'de> for Due {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Due, D::Error> {
        let s = String::deserialize(d)?;
        Due::parse_key(&s).ok_or_else(|| serde::de::Error::custom(format!("bad due date '{s}'")))
    }
}

/// Read a deadline typed by a person or by Claude Code. `Ok(None)` means "no deadline".
///
/// Dates: `today` `tomorrow` `+3d` `+2w` `2026-12-20` `12/20` `12-20` `fri` `friday`,
/// and in Japanese `今日` `明日` `明後日` `12月20日` `金` `金曜` `金曜日`. A month/day that has passed is
/// next year's; a weekday is the next one, today included.
/// Times: `15:00` `9:30` `15時` `15時30分`. A time alone means today, or tomorrow if it has passed.
/// How a to-do repeats. Finishing it makes the next one, due at the next time.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Repeat {
    Daily,
    /// Monday to Friday.
    Weekdays,
    Weekly,
    Monthly,
    /// Every N days.
    Days(u16),
}

impl Repeat {
    /// daily / weekdays / weekly / monthly / every 3 days, and 毎日・平日・毎週・毎月・3日ごと (also +3d).
    pub fn parse(input: &str) -> Result<Option<Repeat>, String> {
        let s = input.trim().to_lowercase().replace(' ', "");
        let r = match s.as_str() {
            "" | "none" | "no" | "off" | "なし" => return Ok(None),
            "daily" | "everyday" | "毎日" => Repeat::Daily,
            "weekdays" | "weekday" | "平日" | "平日毎日" => Repeat::Weekdays,
            "weekly" | "everyweek" | "毎週" => Repeat::Weekly,
            "monthly" | "everymonth" | "毎月" => Repeat::Monthly,
            _ => {
                let n = s
                    .strip_prefix("every:")
                    .or_else(|| s.strip_prefix("every").and_then(|r| r.strip_suffix("days")))
                    .or_else(|| s.strip_prefix("every").and_then(|r| r.strip_suffix('d')))
                    .or_else(|| s.strip_prefix('+').and_then(|r| r.strip_suffix('d')))
                    .or_else(|| s.strip_suffix("日ごと"))
                    .or_else(|| s.strip_suffix("日おき"))
                    .and_then(|n| n.parse::<u16>().ok())
                    .filter(|n| *n >= 1)
                    .ok_or_else(|| {
                        format!("'{input}' is not a repeat (daily, weekdays, weekly, monthly, every 3 days)")
                    })?;
                if n == 1 {
                    Repeat::Daily
                } else {
                    Repeat::Days(n)
                }
            }
        };
        Ok(Some(r))
    }

    /// As saved: daily, weekdays, weekly, monthly, every:3.
    pub fn key(&self) -> String {
        match self {
            Repeat::Daily => "daily".into(),
            Repeat::Weekdays => "weekdays".into(),
            Repeat::Weekly => "weekly".into(),
            Repeat::Monthly => "monthly".into(),
            Repeat::Days(n) => format!("every:{n}"),
        }
    }

    fn step(&self, d: Date) -> Date {
        let next = match self {
            Repeat::Daily => d.checked_add(1.day()),
            Repeat::Weekdays => {
                let mut n = d.checked_add(1.day());
                while let Ok(x) = n {
                    if !matches!(x.weekday(), Weekday::Saturday | Weekday::Sunday) {
                        break;
                    }
                    n = x.checked_add(1.day());
                }
                n
            }
            Repeat::Weekly => d.checked_add(1.week()),
            Repeat::Monthly => d.checked_add(1.month()),
            Repeat::Days(n) => d.checked_add((*n as i64).days()),
        };
        next.unwrap_or(d)
    }

    /// The deadline of the next one: one step after `from` (the deadline, or the day it was finished
    /// when there was none), and never before today. The time of day is kept.
    pub fn next(&self, from: Option<Due>, today: Date) -> Due {
        let base = from.map(|d| d.date).unwrap_or(today);
        let mut d = self.step(base);
        let mut guard = 0;
        while d < today && guard < 10_000 {
            d = self.step(d);
            guard += 1;
        }
        Due {
            date: d,
            time: from.and_then(|f| f.time),
        }
    }
}

pub fn parse(input: &str, now: Now) -> Result<Option<Due>, String> {
    let s = input.trim().to_lowercase();
    if matches!(s.as_str(), "" | "none" | "no" | "clear" | "なし" | "無し") {
        return Ok(None);
    }
    let bad = || {
        format!(
            "could not read the deadline '{}' (try 2026-12-20 15:00, 12/20, tomorrow, fri, +3d)",
            input.trim()
        )
    };
    let mut date = None;
    let mut time = None;
    for word in s.split_whitespace() {
        if let Some(t) = parse_time(word) {
            if time.replace(t).is_some() {
                return Err(bad());
            }
        } else if let Some((d, t)) = split_glued(word) {
            // "明日15時", "12/20 15:00" typed without a space
            let d = parse_date(d, now.date).ok_or_else(bad)?;
            let t = parse_time(t).ok_or_else(bad)?;
            if date.replace(d).is_some() || time.replace(t).is_some() {
                return Err(bad());
            }
        } else {
            let d = parse_date(word, now.date).ok_or_else(bad)?;
            if date.replace(d).is_some() {
                return Err(bad());
            }
        }
    }
    let date = match (date, time) {
        (Some(d), _) => d,
        (None, Some(t)) if t > now.time => now.date,
        (None, Some(_)) => now.date.tomorrow().map_err(|_| bad())?,
        (None, None) => return Err(bad()),
    };
    Ok(Some(Due { date, time }))
}

/// Split "明日15時" into ("明日", "15時"): the first place where a time starts.
fn split_glued(word: &str) -> Option<(&str, &str)> {
    word.char_indices()
        .skip(1)
        .map(|(i, _)| (&word[..i], &word[i..]))
        .find(|(d, t)| {
            parse_time(t).is_some() && !d.is_empty() && !d.ends_with(|c: char| c.is_ascii_digit())
        })
}

fn parse_time(s: &str) -> Option<Time> {
    let (h, m) = if let Some((h, m)) = s.split_once(':') {
        (h, m)
    } else if let Some(rest) = s.strip_suffix('分') {
        rest.split_once('時')?
    } else {
        (s.strip_suffix('時')?, "0")
    };
    let (h, m): (i8, i8) = (num(h)?, num(m)?);
    Time::new(h, m, 0, 0).ok()
}

fn num<T: std::str::FromStr>(s: &str) -> Option<T> {
    if s.is_empty() || !s.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    s.parse().ok()
}

fn parse_date(s: &str, today: Date) -> Option<Date> {
    match s {
        "today" | "今日" | "きょう" => return Some(today),
        "tomorrow" | "tmr" | "明日" | "あした" | "あす" => return today.tomorrow().ok(),
        "明後日" | "あさって" => return today.checked_add(2.days()).ok(),
        _ => {}
    }
    if let Some(n) = s.strip_prefix('+') {
        let (n, unit) = n.split_at(n.len().checked_sub(1)?);
        let n: i32 = num(n)?;
        return match unit {
            "d" | "日" => today.checked_add(n.days()).ok(),
            "w" => today.checked_add(n.weeks()).ok(),
            _ => None,
        };
    }
    if let Some(w) = weekday(s) {
        return today
            .nth_weekday(1, w)
            .ok()
            .map(|d| if today.weekday() == w { today } else { d });
    }
    let parts: Vec<&str> = s.split(['/', '-']).collect();
    if let [y, m, d] = parts[..] {
        return Date::new(num(y)?, num(m)?, num(d)?).ok();
    }
    let md = s.strip_suffix('日').and_then(|r| r.split_once('月'));
    let (m, d) = md
        .or_else(|| s.split_once('/'))
        .or_else(|| s.split_once('-'))?;
    let (m, d): (i8, i8) = (num(m)?, num(d)?);
    let this_year = Date::new(today.year(), m, d).ok()?;
    if this_year >= today {
        Some(this_year)
    } else {
        Date::new(today.year() + 1, m, d).ok()
    }
}

fn weekday(s: &str) -> Option<Weekday> {
    let s = s.trim_end_matches("曜日").trim_end_matches('曜');
    Some(match s {
        "mon" | "monday" | "月" => Weekday::Monday,
        "tue" | "tues" | "tuesday" | "火" => Weekday::Tuesday,
        "wed" | "wednesday" | "水" => Weekday::Wednesday,
        "thu" | "thur" | "thurs" | "thursday" | "木" => Weekday::Thursday,
        "fri" | "friday" | "金" => Weekday::Friday,
        "sat" | "saturday" | "土" => Weekday::Saturday,
        "sun" | "sunday" | "日" => Weekday::Sunday,
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use jiff::civil::date;

    #[test]
    fn repeats() {
        assert_eq!(Repeat::parse("毎週").unwrap(), Some(Repeat::Weekly));
        assert_eq!(
            Repeat::parse("every 3 days").unwrap(),
            Some(Repeat::Days(3))
        );
        assert_eq!(Repeat::parse("3日ごと").unwrap(), Some(Repeat::Days(3)));
        assert_eq!(Repeat::parse("every:1").unwrap(), Some(Repeat::Daily));
        assert_eq!(Repeat::parse("なし").unwrap(), None);
        assert!(Repeat::parse("sometimes").is_err());
        assert_eq!(Repeat::Days(3).key(), "every:3");
        let today = date(2026, 12, 14); // Monday
        let fri = Due {
            date: date(2026, 12, 18),
            time: Some(Time::new(15, 0, 0, 0).unwrap()),
        };
        let n = Repeat::Weekdays.next(Some(fri), today);
        assert_eq!(
            (n.date, n.time),
            (date(2026, 12, 21), fri.time),
            "Friday → Monday, time kept"
        );
        assert_eq!(
            Repeat::Weekly.next(None, today).date,
            date(2026, 12, 21),
            "no deadline: from today"
        );
        assert_eq!(
            Repeat::Monthly
                .next(
                    Some(Due {
                        date: date(2027, 1, 31),
                        time: None
                    }),
                    today
                )
                .date,
            date(2027, 2, 28)
        );
        let old = Due {
            date: date(2026, 12, 1),
            time: None,
        };
        assert_eq!(
            Repeat::Daily.next(Some(old), today).date,
            today,
            "never in the past"
        );
    }

    // Monday 2026-12-14, 10:30
    fn now() -> Now {
        Now::at(date(2026, 12, 14).at(10, 30, 0, 0))
    }

    fn p(s: &str) -> String {
        parse(s, now())
            .unwrap()
            .map(|d| d.key())
            .unwrap_or_else(|| "none".into())
    }

    #[test]
    fn words_and_offsets() {
        assert_eq!(p("today"), "2026-12-14");
        assert_eq!(p("明日"), "2026-12-15");
        assert_eq!(p("あさって"), "2026-12-16");
        assert_eq!(p("+3d"), "2026-12-17");
        assert_eq!(p("+2w"), "2026-12-28");
        assert_eq!(p("なし"), "none");
    }

    #[test]
    fn dates() {
        assert_eq!(p("2026-12-20"), "2026-12-20");
        assert_eq!(p("2027/1/5"), "2027-01-05");
        assert_eq!(p("12/20"), "2026-12-20");
        assert_eq!(p("1/5"), "2027-01-05"); // passed this year
        assert_eq!(p("12月20日"), "2026-12-20");
        assert_eq!(p("12/14"), "2026-12-14"); // today is not "passed"
    }

    #[test]
    fn weekdays_include_today() {
        assert_eq!(p("mon"), "2026-12-14");
        assert_eq!(p("fri"), "2026-12-18");
        assert_eq!(p("金曜"), "2026-12-18");
        assert_eq!(p("日曜日"), "2026-12-20");
    }

    #[test]
    fn times() {
        assert_eq!(p("12/20 15:00"), "2026-12-20T15:00");
        assert_eq!(p("明日 9時"), "2026-12-15T09:00");
        assert_eq!(p("明日15時30分"), "2026-12-15T15:30");
        assert_eq!(p("15:00"), "2026-12-14T15:00");
        assert_eq!(p("9:00"), "2026-12-15T09:00"); // passed today
    }

    #[test]
    fn rejects_nonsense() {
        for s in [
            "someday",
            "13/40",
            "25:00",
            "明日 明日",
            "15:00 16:00",
            "+3x",
        ] {
            assert!(parse(s, now()).is_err(), "{s}");
        }
    }

    #[test]
    fn states() {
        let st = |s: &str| parse(s, now()).unwrap().unwrap().state(now());
        assert_eq!(st("10:00 today"), DueState::Overdue);
        assert_eq!(st("today"), DueState::Today);
        assert_eq!(st("today 18:00"), DueState::Today);
        assert_eq!(st("+3d"), DueState::Soon);
        assert_eq!(st("+4d"), DueState::Later);
        let yesterday = Due {
            date: date(2026, 12, 13),
            time: None,
        };
        assert_eq!(yesterday.state(now()), DueState::Overdue);
    }

    #[test]
    fn key_round_trip_and_notify_time() {
        let d = Due::parse_key("2026-12-20T15:00").unwrap();
        assert_eq!(d.key(), "2026-12-20T15:00");
        assert_eq!(d.display(), "2026-12-20 15:00");
        let day = Due::parse_key("2026-12-20").unwrap();
        assert_eq!(day.notify_at(), date(2026, 12, 20).at(9, 0, 0, 0));
        assert!(Due::parse_key("2026-13-01").is_none());
    }
}
