//! The timezone that decides local calendar days for reports and notes.

use chrono_tz::Tz;

pub(crate) fn default_timezone() -> Tz {
    select_timezone(
        std::env::var("TZ").ok().as_deref(),
        iana_time_zone::get_timezone().ok().as_deref(),
    )
}

pub(crate) fn select_timezone(environment: Option<&str>, system: Option<&str>) -> Tz {
    environment
        .and_then(parse_timezone)
        .or_else(|| system.and_then(parse_timezone))
        .unwrap_or(chrono_tz::UTC)
}

fn parse_timezone(value: &str) -> Option<Tz> {
    let value = value.strip_prefix(':').unwrap_or(value);
    let value = [
        "/usr/share/zoneinfo/",
        "../usr/share/zoneinfo/",
        "/usr/share/lib/zoneinfo/",
        "/etc/zoneinfo/",
        "../etc/zoneinfo/",
        "/var/db/timezone/zoneinfo/",
        "zoneinfo/",
    ]
    .iter()
    .find_map(|prefix| value.strip_prefix(prefix))
    .unwrap_or(value);
    let value = value
        .strip_prefix("posix/")
        .or_else(|| value.strip_prefix("right/"))
        .unwrap_or(value);
    value.parse().ok()
}
