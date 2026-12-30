//! How long the parts of a session may take. The program always runs with `Limits::FIXED`, and only the tests pass
//! shorter ones. `machine.toml` says how long a session may last, and `explorer.toml` how long the app may take.

use std::time::{Duration, Instant};

#[derive(Clone, Debug)]
pub struct Limits {
    /// From asking the driver to quit to letting go of the screen, whatever hangs.
    pub cleanup: Duration,
    /// How long the driver gets to quit the app and itself before the supervisor kills both.
    pub grace: Duration,
    /// How long a process gets to react to each signal.
    pub signal: Duration,
    /// How long the app's script gets to delete what the session left behind.
    pub clean: Duration,
    /// How long the driver may take for one command.
    pub answer: Duration,
    /// How long the supervisor keeps the screen between two sessions of one turn until the next one comes.
    pub handover: Duration,
    /// How often a waiting session looks whether the screen is free.
    pub lock_poll: Duration,
    /// How long a video shows each state before the next input changes it.
    pub video_pause: Duration,
}

impl Limits {
    pub const FIXED: Self = Self {
        cleanup: Duration::from_secs(60),
        grace: Duration::from_secs(30),
        signal: Duration::from_millis(1500),
        clean: Duration::from_secs(10),
        answer: Duration::from_secs(90),
        handover: Duration::from_secs(10),
        lock_poll: Duration::from_secs(5),
        video_pause: Duration::from_millis(700),
    };
}

/// Whether nothing is left of the time until then. A comparison would have an edge that no test can reach.
pub fn is_over(deadline: Instant) -> bool {
    deadline.saturating_duration_since(Instant::now()).is_zero()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_session_lets_go_of_the_screen_in_time_even_when_nothing_reacts() {
        let limits = Limits::FIXED;
        // The driver, the preparation, the app, the driver's other programs and the clean script get two signals each.
        assert!(limits.grace + limits.clean + 5 * 2 * limits.signal <= limits.cleanup);
    }
}
