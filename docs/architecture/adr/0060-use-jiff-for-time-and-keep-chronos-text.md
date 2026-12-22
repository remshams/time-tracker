# 0060: use jiff for time and keep chrono's text

## Status

Proposed

## Date

2026-12-22

## Context

The Rust crates used chrono for instants and dates and chrono-tz for IANA time zones. chrono has a history of slow releases and soundness issues: `localtime_r` read the environment without synchronization (RUSTSEC-2020-0159), and its API leaves time zone rules to a second crate. chrono-tz compiles a tz database into the binary, so zone rules only change with a crate update and are the same on every machine. Both crates also need care at daylight saving transitions: `LocalResult` reports a gap or a fold, and each caller picks an answer.

jiff has one type for an instant, `Timestamp`, civil types for local dates and times, and time zones in the same crate. It can bundle the tz database through the jiff-tzdb crate, and reports gaps and folds as `AmbiguousOffset`. One crate replaces two. By default jiff reads `/usr/share/zoneinfo` at runtime on Linux and macOS and bundles its copy only on Windows and wasm.

jiff's text and range differ from chrono's:

- jiff writes the fraction of a second with its last nonzero digit, `.1` where chrono wrote `.100`, and a year before 0 with six digits, `-000001` where chrono wrote `-0001`.
- jiff's parser accepts spellings chrono refused, such as `+02` offsets and `[UTC]` annotations, and refuses some chrono accepted, such as more than nine fraction digits.
- jiff supports years -9999 to 9999. chrono reached about year 262143.
- jiff names time zones regardless of letter case. chrono-tz needed the exact case.

Servers and clients of different versions read each other's timestamps, the bridge hands text to the macOS and Omarchy apps, and the CLI prints JSON that scripts read.

## Decision

- Use jiff 1.1.1 for all instants, dates and time zones. Remove chrono and chrono-tz.
- Compile the tz rules in, as chrono-tz did. The workspace turns off jiff's default features and enables `tzdb-bundle-always` without `tzdb-zoneinfo` and `tzdb-concatenated`, so jiff never reads the machine's tz files. `tz-system` is off too, so no crate can ask jiff for the system zone; the CLI and TUI read the zone name from `TZ` or `iana-time-zone` and look it up in the compiled-in rules. The domain stays free of I/O, and every machine uses the same rules. jiff-tzdb is an indirect dependency, which Dependabot doesn't update on its own: the rules change when a jiff release requires a newer jiff-tzdb, or when someone runs `cargo update -p jiff-tzdb`.
- Write and read timestamp text through `tracker_protocol::timestamp`. It writes chrono's form: `Z`, no fraction for a whole second, otherwise three, six or nine digits, and a signed four-digit year before year 0. Protocol fields use it through `serde(with = ...)`. The jiff `serde` feature stays off, so a timestamp can't reach JSON in jiff's own text.
- The reader accepts what chrono wrote and the RFC 3339 spellings other writers use, with at most nine fraction digits counted and a leap second read as the next minute's first second. It does not copy chrono's other spellings, which no client writes: whitespace around the numbers and the offset, one-digit time fields, a `UTC` suffix in any letter case, spaces or repeated separators in the offset, and U+2212 as the offset sign. The strict reader for the CLI options refuses U+2212 too, which chrono's `parse_from_rfc3339` accepted.
- Write and read dates through `tracker_domain::calendar`, which keeps chrono's `%Y-%m-%d` text and leniency.
- Look up time zones with `tracker_domain::calendar::time_zone`, which requires the exact IANA name, as chrono-tz did.
- Keep canonical timestamps and stored microseconds rounded toward the past ([ADR 0003](0003-canonical-timestamp-precision.md)). jiff's `as_microsecond` rounds toward zero, so the code divides nanoseconds with `div_euclid`.
- Keep the TUI's local minute text of [ADR 0006](0006-local-minute-tui-timestamps.md). A typed correction with a year outside -9999 to 9999 fails as outside the editable range.

## Consequences

The wire format, the stored microseconds and the text in the apps, the CLI and the TUI stay the same, so servers and clients of the earlier version work with this one in any upgrade order. One exception: an instant outside years -9999 to 9999, which only a server or database written by the chrono version can hold, fails the whole read that carries it. A client refuses the whole server response, such as the task list or a worklog page, and a local read fails the whole list with `CorruptData("timestamp")`, not only that row.

Instants before -9999-01-02T01:59:59Z or after 9999-12-30T22:00:00.999999999Z can't be represented. A stored microsecond count outside that range reads as corrupt data. A request or option with such a timestamp is refused as invalid. chrono could hold these instants, but no client can produce one in normal use.

A leap second such as `--at 2026-01-02T03:04:60Z` is now echoed as the next second, `2026-01-02T03:05:00Z`, instead of `03:04:60Z`. The stored microseconds are the same as before.

For a malformed timestamp, the error kind can differ from chrono's. The server answers with its fixed "Invalid query parameters" or "Invalid JSON request", so another kind shows only where a client reads the text: a decode error, `invalid server response: ...`, or the CLI's error for a malformed preview token. A timestamp that is accepted reads as the same instant as with chrono.

Every supported instant now has a local date in every time zone. Grouping worklogs into days no longer fails, and the TUI shows every worklog's local time and opens its correction. The day overview still fails when the last supported date has no next day in the zone.

The bundled rules are jiff-tzdb 1.0.0's tzdb 2026f instead of chrono-tz 0.10.4's 2025b. Newer rules change offsets in a few zones, such as Casablanca from September 2026, Havana and western Canada from November 2026, and Brazil in 1965. chrono-tz also had no daylight saving time after 2099; jiff continues the last rule. A tz update now waits for a jiff-tzdb release.

`tracker_protocol::timestamp` and `tracker_domain::calendar` are more code to keep than chrono's built-in formatting. Their tests pin the earlier text.

The TUI correction changes with the range. The chrono version saved a typed `+10000-01-02 03:04`, and called a year past chrono's own range, such as `+300000-01-01 00:00`, a format error ("Use YYYY-MM-DD HH:MM"). Both now say "Timestamp is outside editable range".

ADR 0006's "outside local range" marker for instants chrono couldn't place in a zone no longer exists, because every supported instant has a local time.
