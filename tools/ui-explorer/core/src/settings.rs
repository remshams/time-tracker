//! `explorer.toml`, which connects an app, and `driver.toml`, which describes a driver.

use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

use serde::de::{DeserializeOwned, Error};
use serde::{Deserialize, Deserializer};

use crate::elements::Wanted;
use crate::keys::{Key, Modifier, modifiers};
use crate::{Failure, Result};

/// Names the session folder to the app's scripts and the driver.
pub const FOLDER_VARIABLE: &str = "UI_EXPLORER_FOLDER";

/// The part of the tool that belongs to one app. Relative paths start at the folder of `explorer.toml`, and scripts run
/// there.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Settings {
    #[serde(skip)]
    pub path: PathBuf,
    /// What `front` and the session folders call the app.
    pub name: String,
    /// What the driver starts. Programs outside this path never get any input.
    pub app: PathBuf,
    /// The folder of the driver's `driver.toml`.
    driver: PathBuf,
    pub scripts: Scripts,
    #[serde(default)]
    pub launch: Launch,
    #[serde(default)]
    pub keys: Keys,
    /// Commands that only this app has.
    #[serde(default)]
    pub commands: BTreeMap<String, AppCommand>,
    /// What a replay can use as `$NAME`.
    #[serde(default)]
    pub replay_variables: BTreeMap<String, String>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Scripts {
    pub build: Vec<String>,
    /// Gets the options of `start` before the session waits for the screen. A failure stops the start.
    pub check: Vec<String>,
    /// Gets the same options once the session has the screen. Creates the data and prints a `Prepared`.
    pub prepare: Vec<String>,
    /// Removes what `prepare` and the app's commands left outside the session folder. May run more than once.
    pub clean: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Launch {
    /// The app never runs beside another copy of it, because its global shortcuts reach every copy.
    pub only_copy: bool,
    /// Menus to choose after each launch, such as `["Window", "Main window"]`.
    pub menus: Vec<Vec<String>>,
    /// The app is ready when it shows each of these.
    pub wait_for: Vec<Wanted>,
    /// How long the app may take until then.
    #[serde(rename = "ready_seconds", deserialize_with = "read_seconds")]
    pub ready: Duration,
    /// How long the `prepare` script may take.
    #[serde(rename = "prepare_seconds", deserialize_with = "read_seconds")]
    pub prepare: Duration,
}

impl Default for Launch {
    fn default() -> Self {
        Self {
            only_copy: false,
            menus: Vec::new(),
            wait_for: Vec::new(),
            ready: Duration::from_secs(15),
            prepare: Duration::from_secs(60),
        }
    }
}

#[derive(Debug, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Keys {
    /// While another app is in front, plain keys reach the app only when it shows one of these.
    pub receivers: Vec<Wanted>,
    /// Keys with these modifiers are global shortcuts, which work over another app. Empty when the app has none.
    #[serde(deserialize_with = "read_modifiers")]
    pub global: Vec<Modifier>,
    /// Keys that somebody else on this computer listens to.
    #[serde(deserialize_with = "read_keys")]
    pub refused: Vec<Key>,
}

fn read_modifiers<'de, D: Deserializer<'de>>(
    source: D,
) -> std::result::Result<Vec<Modifier>, D::Error> {
    modifiers(&String::deserialize(source)?).map_err(|failure| D::Error::custom(failure.text()))
}

fn read_keys<'de, D: Deserializer<'de>>(source: D) -> std::result::Result<Vec<Key>, D::Error> {
    let keys = Vec::<String>::deserialize(source)?;
    let keys: Result<_> = keys.iter().map(|key| Key::parse(key)).collect();
    keys.map_err(|failure| D::Error::custom(failure.text()))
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

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AppCommand {
    pub run: Vec<String>,
    pub help: String,
    /// The command also works without a running session.
    #[serde(default)]
    pub after_end: bool,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Driver {
    #[serde(skip)]
    folder: PathBuf,
    pub build: Vec<String>,
    /// Gets the session folder as its argument and runs until the session is over.
    pub run: Vec<String>,
    /// Programs in this folder belong to the driver, and none of them may outlive a session.
    programs: PathBuf,
    /// What `front` calls the app that can cover the tested one.
    pub other_app: String,
}

impl Settings {
    pub fn load(path: &Path) -> Result<Self> {
        let path = std::path::absolute(path)?;
        let mut settings: Self = read(&path)?;
        let folder = folder(&path);
        settings.app = tidy(&folder.join(&settings.app));
        settings.driver = tidy(&folder.join(&settings.driver));
        settings.path = path;
        Ok(settings)
    }

    pub fn driver(&self) -> Result<Driver> {
        let mut driver: Driver = read(&self.driver.join("driver.toml"))?;
        driver.folder = self.driver.clone();
        Ok(driver)
    }

    /// One of the app's scripts, ready to start.
    pub fn script(&self, words: &[String]) -> Result<Command> {
        command(words, folder(&self.path))
    }
}

impl Driver {
    pub fn command(&self, words: &[String]) -> Result<Command> {
        command(words, &self.folder)
    }

    pub fn programs(&self) -> PathBuf {
        tidy(&self.folder.join(&self.programs))
    }
}

fn folder(path: &Path) -> &Path {
    path.parent().unwrap_or(Path::new("/"))
}

pub fn read<T: DeserializeOwned>(path: &Path) -> Result<T> {
    let text = std::fs::read_to_string(path)
        .map_err(|error| Failure::Over(format!("Can't read {}: {error}", path.display())))?;
    toml::from_str(&text).map_err(|error| Failure::Over(format!("{}: {error}", path.display())))
}

/// Replaces a leading tilde, which no shell did in a settings file or a replay.
pub fn expand_home(path: &Path) -> PathBuf {
    match (path.strip_prefix("~"), std::env::home_dir()) {
        (Ok(rest), Some(home)) => home.join(rest),
        _ => path.into(),
    }
}

/// The path without `..`, as the process list shows it. Its folders may not exist yet, and links stay links.
fn tidy(path: &Path) -> PathBuf {
    let mut tidy = PathBuf::new();
    for part in path.components() {
        if part.as_os_str() == OsStr::new("..") {
            tidy.pop();
        } else {
            tidy.push(part);
        }
    }
    tidy
}

/// A program with a slash in its name lies in `folder`, any other one comes from the PATH.
fn command(words: &[String], folder: &Path) -> Result<Command> {
    let (program, arguments) = words
        .split_first()
        .ok_or_else(|| Failure::Over("A script needs at least one word.".into()))?;
    let program = if program.contains('/') {
        tidy(&folder.join(program))
    } else {
        program.into()
    };
    let mut command = Command::new(program);
    command.args(arguments).current_dir(folder);
    Ok(command)
}

#[cfg(test)]
mod tests {
    use super::*;

    const EXAMPLE: &str = r#"
        name = "notes"
        app = "../build/Notes.app"
        driver = "../driver"
        [scripts]
        build = ["./app", "build"]
        check = ["app", "check"]
        prepare = ["app", "prepare"]
        clean = ["app", "clean"]
        [launch]
        menus = [["Window", "Notes"]]
        wait_for = [{ id = "status", name = ["Ready", "Offline"] }]
        [keys]
        receivers = [{ id_prefix = "panel." }]
        global = "ctrl+alt"
        refused = ["ctrl+alt+n"]
        [commands.data]
        run = ["app", "data"]
        help = "print the data"
        [replay_variables]
        FIRST = "Shopping"
    "#;

    fn load(text: &str) -> Result<Settings> {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("explorer.toml");
        std::fs::write(&path, text).unwrap();
        let settings = Settings::load(&path)?;
        assert_eq!(settings.path, path);
        assert_eq!(
            settings.app,
            folder.path().parent().unwrap().join("build/Notes.app")
        );
        assert_eq!(
            settings.driver,
            folder.path().parent().unwrap().join("driver")
        );
        assert_eq!(
            settings.script(&settings.scripts.build)?.get_program(),
            folder.path().join("app").as_os_str()
        );
        assert_eq!(
            settings.script(&settings.scripts.clean)?.get_program(),
            "app"
        );
        Ok(settings)
    }

    #[test]
    fn paths_and_scripts_start_at_the_folder_of_the_file() {
        let settings = load(EXAMPLE).unwrap();
        assert_eq!(settings.launch.wait_for[0].name, ["Ready", "Offline"]);
        assert_eq!(
            settings.keys.receivers[0].id_prefix.as_deref(),
            Some("panel.")
        );
        assert_eq!(settings.keys.global, [Modifier::Ctrl, Modifier::Alt]);
        assert_eq!(settings.keys.refused, [Key::parse("ctrl+alt+n").unwrap()]);
        assert!(!settings.commands["data"].after_end);
    }

    #[test]
    fn a_misspelt_setting_and_an_unknown_modifier_are_refused_with_the_name_of_the_file() {
        let Err(Failure::Over(text)) = load(&EXAMPLE.replace("menus", "menu")) else {
            panic!("accepted")
        };
        assert!(
            text.contains("explorer.toml") && text.contains("menu"),
            "{text}"
        );
        assert!(load(&EXAMPLE.replace("\"ctrl+alt\"", "\"hyper\"")).is_err());
        assert!(load(&EXAMPLE.replace("ctrl+alt+n", "hyper+n")).is_err());
    }

    #[test]
    fn a_slow_app_can_get_more_time() {
        let settings = load(EXAMPLE).unwrap();
        let times = |launch: &Launch| (launch.ready.as_secs(), launch.prepare.as_secs());
        assert_eq!(times(&settings.launch), (15, 60));
        let slow = "[launch]\nready_seconds = 40\nprepare_seconds = 300";
        let settings = load(&EXAMPLE.replace("[launch]", slow)).unwrap();
        assert_eq!(times(&settings.launch), (40, 300));
        assert!(load(&EXAMPLE.replace("[launch]", "[launch]\nready_seconds = -1")).is_err());
    }

    #[test]
    fn only_a_leading_tilde_means_the_home_folder() {
        let home = std::env::home_dir().unwrap();
        assert_eq!(expand_home(Path::new("~/a.png")), home.join("a.png"));
        assert_eq!(
            expand_home(Path::new("/x/~/a.png")),
            Path::new("/x/~/a.png")
        );
    }

    #[test]
    fn a_missing_file_and_an_empty_script_are_refused() {
        assert!(matches!(
            Settings::load(Path::new("/nowhere/explorer.toml")),
            Err(Failure::Over(_))
        ));
        assert!(command(&[], Path::new("/")).is_err());
    }

    #[test]
    fn a_driver_names_its_programs_from_its_own_folder() {
        let folder = tempfile::tempdir().unwrap();
        std::fs::create_dir(folder.path().join("driver")).unwrap();
        std::fs::create_dir(folder.path().join("app")).unwrap();
        std::fs::write(
            folder.path().join("driver/driver.toml"),
            "build = ['./build']\nrun = ['./run']\nprograms = '.build'\nother_app = 'desktop'",
        )
        .unwrap();
        std::fs::write(folder.path().join("app/explorer.toml"), EXAMPLE).unwrap();
        let driver = Settings::load(&folder.path().join("app/explorer.toml"))
            .unwrap()
            .driver()
            .unwrap();
        assert_eq!(driver.programs(), folder.path().join("driver/.build"));
        let run = driver.command(&driver.run).unwrap();
        assert_eq!(
            run.get_program(),
            folder.path().join("driver/run").as_os_str()
        );
        assert_eq!(
            run.get_current_dir(),
            Some(folder.path().join("driver").as_path())
        );
    }
}
