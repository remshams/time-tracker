//! The program with shorter limits, for the tests in `tests/sessions.rs`. The real one takes no other limits.

use std::process::ExitCode;
use std::time::Duration;

use ui_explorer::Limits;

fn main() -> ExitCode {
    let milliseconds = |name: &str, default: u64| {
        let value = std::env::var(format!("TEST_{name}")).ok();
        Duration::from_millis(value.map_or(default, |value| value.parse().expect("milliseconds")))
    };
    ui_explorer::main(Limits {
        hold: milliseconds("HOLD", 120_000),
        release: milliseconds("RELEASE", 180_000),
        grace: milliseconds("GRACE", 3_000),
        signal: Duration::from_millis(500),
        clean: Duration::from_secs(10),
        prepare: milliseconds("PREPARE", 20_000),
        gap: milliseconds("GAP", 0),
        answer: milliseconds("ANSWER", 20_000),
        lock_poll: Duration::from_millis(20),
    })
}
