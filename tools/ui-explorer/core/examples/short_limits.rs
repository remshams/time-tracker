//! The program with shorter limits, for the tests in `tests/sessions.rs`. The real one takes no other limits.

use std::process::ExitCode;
use std::time::Duration;

use ui_explorer::Limits;

fn main() -> ExitCode {
    let answer =
        std::env::var("TEST_ANSWER").map_or(10_000, |value| value.parse().expect("milliseconds"));
    ui_explorer::main(Limits {
        cleanup: Duration::from_secs(60),
        grace: Duration::from_secs(3),
        signal: Duration::from_millis(500),
        clean: Duration::from_secs(10),
        answer: Duration::from_millis(answer),
        handover: Duration::from_secs(2),
        lock_poll: Duration::from_millis(20),
    })
}
