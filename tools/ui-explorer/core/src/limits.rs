//! How long a session may take. Other jobs give up after waiting ten minutes for the screen, so the program always
//! runs with `Limits::FIXED`, and no option or variable changes it. Only the tests pass shorter ones.

use std::time::{Duration, Instant};

#[derive(Clone, Debug)]
pub struct Limits {
    /// From taking the screen to asking the driver to quit.
    pub hold: Duration,
    /// From taking the screen to letting go of it, cleanup included.
    pub release: Duration,
    /// How long the driver gets to quit the app and itself before the supervisor kills both.
    pub grace: Duration,
    /// How long a process gets to react to each signal.
    pub signal: Duration,
    /// How long the app's script gets to delete what the session left behind.
    pub clean: Duration,
    /// How long the app's script gets to create the session's data.
    pub prepare: Duration,
    /// How long the tool stays off the screen between two sessions.
    pub gap: Duration,
    /// How long the driver may take for one command.
    pub answer: Duration,
    /// How often a waiting session looks whether the screen is free.
    pub lock_poll: Duration,
}

impl Limits {
    pub const FIXED: Self = Self {
        hold: Duration::from_secs(480),
        release: Duration::from_secs(540),
        grace: Duration::from_secs(30),
        signal: Duration::from_millis(1500),
        clean: Duration::from_secs(10),
        prepare: Duration::from_secs(60),
        gap: Duration::from_secs(60),
        answer: Duration::from_secs(90),
        lock_poll: Duration::from_secs(5),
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
        let cleanup = limits.grace + limits.clean + 5 * 2 * limits.signal;
        assert!(limits.hold + cleanup <= limits.release);
        assert_eq!(
            (
                limits.hold.as_secs(),
                limits.release.as_secs(),
                limits.gap.as_secs()
            ),
            (480, 540, 60)
        );
    }
}
