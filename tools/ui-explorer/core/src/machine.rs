//! `machine.toml`, which says how this computer shares its screen. The agents that use the tool don't decide this, because
//! they can't see who else waits for the screen. So its place is fixed, and no option or variable changes a value.

use std::fmt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::Deserialize;

use crate::settings::{expand_home, read, read_seconds};
use crate::{Failure, Result};

/// Without a file, the defaults fit a computer that shares its screen with nobody.
#[derive(Debug, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Machine {
    #[serde(skip)]
    path: PathBuf,
    #[serde(skip)]
    exists: bool,
    pub screen: Screen,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Screen {
    /// How long the tool stays off the screen between two sessions.
    #[serde(rename = "break_seconds", deserialize_with = "read_seconds")]
    pub pause: Duration,
    /// From taking the screen to asking the driver to quit.
    max_session_seconds: Option<Seconds>,
    /// A file that other programs lock with `flock` while they use the screen.
    pub lock: Option<PathBuf>,
}

#[derive(Debug, Deserialize)]
struct Seconds(#[serde(deserialize_with = "read_seconds")] Duration);

impl Machine {
    pub fn load(home: &Path) -> Result<Self> {
        let path = home.join(".config/ui-explorer/machine.toml");
        let exists = path.try_exists()?;
        let mut machine: Self = if exists {
            read(&path)?
        } else {
            Self::default()
        };
        let refuse = |why: &str| Failure::Over(format!("{}: {why}", path.display()));
        let screen = &mut machine.screen;
        if screen.max_session().is_some_and(|limit| limit.is_zero()) {
            return Err(refuse(
                "max_session_seconds must be more than 0. Leave it out for no limit.",
            ));
        }
        if let Some(lock) = &mut screen.lock {
            *lock = expand_home(lock);
            if lock.is_relative() {
                return Err(refuse("lock must be an absolute path or start with ~/."));
            }
        }
        Ok(Self {
            path,
            exists,
            ..machine
        })
    }
}

impl Screen {
    pub fn max_session(&self) -> Option<Duration> {
        self.max_session_seconds.as_ref().map(|seconds| seconds.0)
    }
}

/// What `start` prints, so somebody notices a missing file on a computer with a shared screen.
impl fmt::Display for Machine {
    fn fmt(&self, formatter: &mut fmt::Formatter) -> fmt::Result {
        let path = self.path.display();
        if self.exists {
            write!(formatter, "Limits from {path}: ")?;
        } else {
            write!(formatter, "Default limits, because {path} doesn't exist: ")?;
        }
        let screen = &self.screen;
        match screen.pause.as_secs_f64() {
            0.0 => write!(formatter, "no break between sessions, ")?,
            seconds => write!(formatter, "{seconds} s break between sessions, ")?,
        }
        match screen.max_session() {
            None => write!(formatter, "no session limit, ")?,
            Some(limit) => write!(formatter, "{} s per session, ", limit.as_secs_f64())?,
        }
        match &screen.lock {
            None => write!(formatter, "no lock shared with other programs."),
            Some(lock) => write!(formatter, "shared lock {}.", lock.display()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn load(text: &str) -> Result<Machine> {
        let home = tempfile::tempdir().unwrap();
        let folder = home.path().join(".config/ui-explorer");
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join("machine.toml"), text).unwrap();
        Machine::load(home.path())
    }

    #[test]
    fn each_setting_is_optional() {
        let machine = load("[screen]\nbreak_seconds = 15").unwrap();
        assert_eq!(machine.screen.pause, Duration::from_secs(15));
        assert_eq!(machine.screen.max_session(), None);
        assert_eq!(machine.screen.lock, None);
        let machine = load("[screen]\nmax_session_seconds = 480\nlock = '~/a.lock'").unwrap();
        assert_eq!(machine.screen.pause, Duration::ZERO);
        assert_eq!(machine.screen.max_session(), Some(Duration::from_secs(480)));
        assert_eq!(
            machine.screen.lock,
            Some(std::env::home_dir().unwrap().join("a.lock"))
        );
    }

    #[test]
    fn a_wrong_setting_is_refused_instead_of_replaced_by_a_default() {
        for text in [
            "break_seconds = 15",
            "[screen]\nbreak = 15",
            "[screen]\nbreak_seconds = -1",
            "[screen]\nbreak_seconds = inf",
            "[screen]\nmax_session_seconds = 0",
            "[screen]\nlock = 'screen.lock'",
        ] {
            let Err(Failure::Over(error)) = load(text) else {
                panic!("accepted {text}")
            };
            assert!(error.contains("machine.toml"), "{error}");
        }
    }
}
