//! What the settings files of the app, the driver and the computer have in common.

use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::de::{DeserializeOwned, Error};
use serde::{Deserialize, Deserializer};

use crate::{Failure, Result};

pub fn read<T: DeserializeOwned>(path: &Path) -> Result<T> {
    let text = std::fs::read_to_string(path)
        .map_err(|error| Failure::Over(format!("Can't read {}: {error}", path.display())))?;
    toml::from_str(&text).map_err(|error| Failure::Over(format!("{}: {error}", path.display())))
}

/// At most a day, so nobody gets an overflow from adding it to the time.
pub fn read_seconds<'de, D: Deserializer<'de>>(
    source: D,
) -> std::result::Result<Duration, D::Error> {
    let seconds = f64::deserialize(source)?;
    if (0.0..=86_400.0).contains(&seconds) {
        return Ok(Duration::from_secs_f64(seconds));
    }
    Err(D::Error::custom(format!(
        "{seconds} is no number of seconds from 0 to 86400"
    )))
}

/// Replaces a leading tilde, which no shell did in a settings file or a replay.
pub fn expand_home(path: &Path) -> PathBuf {
    match (path.strip_prefix("~"), std::env::home_dir()) {
        (Ok(rest), Some(home)) => home.join(rest),
        _ => path.into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_leading_tilde_means_the_home_folder() {
        let home = std::env::home_dir().unwrap();
        assert_eq!(expand_home(Path::new("~/a.png")), home.join("a.png"));
        assert_eq!(
            expand_home(Path::new("/x/~/a.png")),
            Path::new("/x/~/a.png")
        );
    }
}
