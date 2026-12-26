//! `machine.toml`, which says how this computer shares its screen. The agents that use the tool don't decide this, because
//! they can't see who else waits for the screen. So its place is fixed, and no option or variable changes a value.

use std::fmt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::de::Error;
use serde::{Deserialize, Deserializer};

use crate::Result;
use crate::files::{expand_home, read, read_seconds};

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
    #[serde(rename = "max_session_seconds", deserialize_with = "read_limit")]
    pub max_session: Option<Duration>,
    /// A file that other programs lock with `flock` while they use the screen.
    #[serde(deserialize_with = "read_lock")]
    pub lock: Option<PathBuf>,
}

fn read_limit<'de, D: Deserializer<'de>>(
    source: D,
) -> std::result::Result<Option<Duration>, D::Error> {
    let limit = read_seconds(source)?;
    if limit.is_zero() {
        return Err(D::Error::custom(
            "max_session_seconds must be more than 0. Leave it out for no limit",
        ));
    }
    Ok(Some(limit))
}

fn read_lock<'de, D: Deserializer<'de>>(
    source: D,
) -> std::result::Result<Option<PathBuf>, D::Error> {
    let lock = expand_home(&PathBuf::deserialize(source)?);
    if lock.is_relative() {
        return Err(D::Error::custom(
            "lock must be an absolute path or start with ~/",
        ));
    }
    Ok(Some(lock))
}

impl Machine {
    pub fn load(home: &Path) -> Result<Self> {
        let path = home.join(".config/ui-explorer/machine.toml");
        let exists = path.try_exists()?;
        let machine = if exists {
            read(&path)?
        } else {
            Self::default()
        };
        Ok(Self {
            path,
            exists,
            ..machine
        })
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
        match screen.max_session {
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
    use crate::Failure;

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
        assert_eq!(machine.screen.max_session, None);
        assert_eq!(machine.screen.lock, None);
        let machine = load("[screen]\nmax_session_seconds = 480\nlock = '~/a.lock'").unwrap();
        assert_eq!(machine.screen.pause, Duration::ZERO);
        assert_eq!(machine.screen.max_session, Some(Duration::from_secs(480)));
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
