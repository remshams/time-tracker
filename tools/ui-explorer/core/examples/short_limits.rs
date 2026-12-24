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
        release: Duration::from_secs(180),
        grace: Duration::from_secs(3),
        signal: Duration::from_millis(500),
        clean: Duration::from_secs(10),
        prepare: milliseconds("PREPARE", 20_000),
        gap: Duration::ZERO,
        answer: milliseconds("ANSWER", 20_000),
        lock_poll: Duration::from_millis(20),
    })
}
