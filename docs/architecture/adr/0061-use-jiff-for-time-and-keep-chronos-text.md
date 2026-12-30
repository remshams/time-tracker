# 0061: use jiff for time and keep chrono's text

## Context

The Rust crates used chrono and chrono-tz. chrono had soundness problems and slow releases, time zones came from a second crate, and every caller had to handle clock changes itself. jiff has instants, local times and time zones in one crate and reports gaps and repeated times. Its text differs from chrono's, though, and scripts, both apps and stored notes depend on that text.

## Decision

- All instants, dates and time zones use jiff.
- The time zone rules are compiled in, and jiff never reads the machine's files. So the domain does no I/O, and every machine uses the same rules. They change only when a jiff release or `cargo update -p jiff-tzdb` brings new ones.
- `tracker_protocol::timestamp` reads and writes every timestamp text, and `tracker_domain::calendar` every date, in chrono's form. jiff's `serde` feature stays off, so its own text can't reach JSON.
- Instants are cut to whole microseconds, toward the past, before any rule sees them. SQLite stores microseconds, so a value is the same before and after a restart. jiff rounds toward zero, so the code divides nanoseconds with `div_euclid`.
- Years outside -9999 to 9999 don't exist. Such a stored value counts as corrupt data.

## Rejected alternatives

- **jiff's own text.** It drops trailing zeros and writes negative years differently, which changes the output that scripts read.
- **The machine's time zone files.** Two machines could then disagree about a day.
