//! The program with shorter limits, for the tests in `tests/sessions`. The real one takes no other limits.

use std::process::ExitCode;
use std::time::Duration;

use ui_explorer::Limits;

fn main() -> ExitCode {
    let time = |name: &str, default: u64| {
        let value = std::env::var(name).map_or(default, |value| value.parse().expect("a time"));
        Duration::from_millis(value)
    };
    ui_explorer::main(Limits {
        cleanup: Duration::from_secs(60),
        grace: Duration::from_secs(3),
        signal: Duration::from_millis(500),
        clean: Duration::from_secs(10),
        answer: time("TEST_ANSWER", 10_000),
        handover: time("TEST_HANDOVER", 2_000),
        lock_poll: Duration::from_millis(20),
        video_pause: Duration::from_millis(20),
    })
}
