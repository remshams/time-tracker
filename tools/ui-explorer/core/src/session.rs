//! A session's folder: its state, and the messages between the commands, the supervisor and the driver.

use std::fs::{File, OpenOptions};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::limits::is_over;
use crate::{Failure, Limits, Result, processes};

/// Names the session, for the commands and for its supervisor.
pub const SESSION_VARIABLE: &str = "UI_EXPLORER_SESSION";
/// The hidden command that runs a session in the background.
pub const SUPERVISE: &str = "_supervise";
/// The file with the process ID of each launch, one per line.
pub const LAUNCHED: &str = "launched";
/// Part of the folder names that wait for the next session to clean up after them.
pub const KILLED: &str = ".killed-";
/// The video of a recorded session.
pub const VIDEO: &str = "video.mp4";
const POLL: Duration = Duration::from_millis(5);

#[derive(Clone, Copy, Debug, Default, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Phase {
    #[default]
    Waiting,
    /// It has the screen.
    Starting,
    Ready,
    Ended,
}

impl Phase {
    pub fn has_screen(self) -> bool {
        matches!(self, Self::Starting | Self::Ready)
    }
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(default)]
pub struct State {
    pub phase: Phase,
    pub reason: String,
    pub supervisor: u32,
    /// Seconds until it got the screen.
    pub waited: f64,
    /// Seconds since 1970. None when only a missing command or `end` ends the session.
    pub ends_at: Option<f64>,
    /// Seconds for which it had the screen.
    pub held: f64,
    /// The time was over because earlier sessions of the turn had used it up.
    pub cut_off: bool,
    /// It gave up because another copy of the app didn't quit.
    pub other_copy: bool,
}

#[derive(Debug, Deserialize, Serialize)]
pub struct Options {
    /// The `explorer.toml` of the app.
    pub settings: PathBuf,
    /// Seconds to wait for the screen.
    pub wait: f64,
    /// Seconds without a command after which the session ends.
    pub idle: f64,
    /// After the session, the supervisor keeps the screen for the one that `pass_on` names.
    pub shares_turn: bool,
    /// Whether it waits until another copy of the app quits, instead of giving up at once.
    pub waits_for_copies: bool,
    /// Records the app in the session's folder.
    pub video: bool,
    /// What `start` hands to the app's scripts.
    pub app_options: Vec<String>,
}

/// What the app's `prepare` script prints.
#[derive(Debug, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Prepared {
    pub arguments: Vec<String>,
    pub environment: std::collections::BTreeMap<String, String>,
    pub resize: Option<Resize>,
}

/// How the driver resizes the app's window, for apps with a test hook for it.
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Resize {
    /// Only the driver knows what this means.
    pub hook: Value,
    /// The width and height that the driver sets before it quits the app.
    pub default: (f64, f64),
}

#[derive(Deserialize)]
#[serde(rename_all = "lowercase")]
enum Answer {
    Result(Value),
    /// The command failed and the driver goes on.
    Error(String),
    /// The driver stopped, because going on isn't safe.
    Fatal(String),
}

#[derive(Clone, Debug)]
pub struct Session {
    pub name: String,
    pub folder: PathBuf,
}

impl Session {
    pub fn new(sessions: &Path, name: &str) -> Result<Self> {
        let allowed = |character: char| character.is_alphanumeric() || "-_.".contains(character);
        if name.is_empty() || name.starts_with('.') || !name.chars().all(allowed) {
            return Err(Failure::Usage(format!(
                "A session name has only letters, digits, dashes, dots and underscores, not {name:?}."
            )));
        }
        Ok(Self {
            name: name.into(),
            folder: sessions.join(name),
        })
    }

    /// Every session of the app, running or not.
    pub fn all(sessions: &Path) -> Vec<Self> {
        let entries = std::fs::read_dir(sessions).into_iter().flatten().flatten();
        entries
            .filter_map(|entry| Self::new(sessions, entry.file_name().to_str()?).ok())
            .collect()
    }

    pub fn file(&self, name: &str) -> PathBuf {
        self.folder.join(name)
    }

    pub fn read<T: DeserializeOwned>(&self, name: &str) -> Result<T> {
        Ok(serde_json::from_slice(&std::fs::read(self.file(name))?)?)
    }

    /// Replaces a JSON file in one step, so no reader sees half of it.
    pub fn write(&self, name: &str, value: &impl Serialize) -> Result<()> {
        let temporary = self.file(&format!("{name}.{}.tmp", std::process::id()));
        std::fs::write(&temporary, serde_json::to_vec_pretty(value)?)?;
        Ok(std::fs::rename(temporary, self.file(name))?)
    }

    pub fn state(&self) -> Result<State> {
        self.read("state.json")
            .map_err(|_| Failure::Over(format!("No session {:?}. Run `start` first.", self.name)))
    }

    pub fn save(&self, state: &State) -> Result<()> {
        self.write("state.json", state)
    }

    pub fn options(&self) -> Result<Options> {
        self.read("options.json")
    }

    /// Frees the folder for a new session of the same name. If somebody killed the old session's supervisor, its app may
    /// still run, and the next session on the screen needs the old state to find it.
    pub fn move_away(&self) -> Result<()> {
        let state = self.state().unwrap_or_default();
        if state.phase.has_screen() {
            let killed = format!("{}{KILLED}{}", self.name, state.supervisor);
            std::fs::rename(&self.folder, self.folder.with_file_name(killed))?;
        } else {
            std::fs::remove_dir_all(&self.folder)?;
        }
        Ok(())
    }

    /// Another session of the same app.
    pub fn sibling(&self, name: &str) -> Self {
        Self {
            name: name.into(),
            folder: self.folder.with_file_name(name),
        }
    }

    /// Whether a supervisor still runs this session. Its process ID alone could belong to another process by now, and it
    /// can already run the next session of the same turn. The command line names the first session of the turn.
    pub fn supervised(&self) -> Result<bool> {
        let Ok(state) = self.state() else {
            return Ok(false);
        };
        if state.phase == Phase::Ended {
            return Ok(false);
        }
        let command = processes::commands()?
            .remove(&state.supervisor)
            .unwrap_or_default();
        let sessions = self.folder.with_file_name("");
        Ok(command.contains(&format!("{SUPERVISE} {}", sessions.display())))
    }

    pub fn require_ready(&self) -> Result<()> {
        let state = self.state()?;
        if state.phase != Phase::Ready {
            let phase = format!("{:?}", state.phase).to_lowercase();
            return Err(Failure::Over(format!(
                "Session {:?} is not running: {phase}, {}",
                self.name, state.reason
            )));
        }
        if !self.supervised()? {
            return Err(self.lost());
        }
        self.touch()
    }

    fn lost(&self) -> Failure {
        Failure::Over(format!(
            "The supervisor of session {:?} is gone. Run `end`, then `start` again.",
            self.name
        ))
    }

    /// Notes that somebody still uses the session.
    pub fn touch(&self) -> Result<()> {
        Ok(self.log("activity")?.set_modified(SystemTime::now())?)
    }

    pub fn idle(&self) -> Duration {
        let touched = self
            .file("activity")
            .metadata()
            .and_then(|metadata| metadata.modified());
        touched
            .ok()
            .and_then(|touched| touched.elapsed().ok())
            .unwrap_or_default()
    }

    /// Asks the supervisor and the driver to end the session. The first reason counts.
    pub fn request_end(&self, reason: &str) -> Result<()> {
        self.write_once("end", reason).map(drop)
    }

    /// Names the session that this supervisor runs next in the same turn, or nobody with an empty name. The first call
    /// counts, and all of them return its name. So the supervisor can't give up waiting while a session relies on it.
    pub fn pass_on(&self, supervisor: u32, next: &str) -> Result<String> {
        self.write_once(&next_file(supervisor), next)
    }

    pub fn passed_on(&self, supervisor: u32) -> bool {
        self.file(&next_file(supervisor)).exists()
    }

    /// Creates a file that nobody replaces, and returns the text of whoever came first. It appears complete.
    fn write_once(&self, name: &str, text: &str) -> Result<String> {
        let temporary = self.file(&format!("{name}.{}.tmp", std::process::id()));
        std::fs::write(&temporary, text)?;
        let linked = std::fs::hard_link(&temporary, self.file(name));
        std::fs::remove_file(&temporary)?;
        match std::fs::read_to_string(self.file(name)) {
            Ok(first) => Ok(first),
            Err(error) => Err(linked.err().unwrap_or(error).into()),
        }
    }

    pub fn end_requested(&self) -> Option<String> {
        std::fs::read_to_string(self.file("end")).ok()
    }

    // --- The driver

    /// Sends one command to the driver and returns its result.
    pub fn drive(&self, action: &str, mut fields: Value, limits: &Limits) -> Result<Value> {
        let lock = File::create(self.file("commands.lock"))?;
        lock.lock()?;
        self.touch()?;
        let number = 1
            + (1..)
                .take_while(|number| self.file(&format!("command-{number}.json")).exists())
                .count();
        fields["action"] = action.into();
        let name = format!("answer-{number}.json");
        // A driver whose supervisor somebody killed may have written into this folder before it was stopped.
        let _ = std::fs::remove_file(self.file(&name));
        self.write(&format!("command-{number}.json"), &fields)?;
        let answer = self.answer(action, &name, limits)?;
        self.touch()?;
        match answer {
            Answer::Error(error) => Err(Failure::Blocked(error)),
            Answer::Fatal(reason) => Err(self.abort(&reason)),
            Answer::Result(result) => Ok(result),
        }
    }

    fn answer(&self, action: &str, name: &str, limits: &Limits) -> Result<Answer> {
        let deadline = Instant::now() + limits.answer;
        while !self.file(name).exists() {
            let state = self.state()?;
            if state.phase == Phase::Ended {
                return Err(Failure::Over(format!(
                    "The session ended before {action} finished: {}",
                    state.reason
                )));
            }
            if !processes::exists(state.supervisor) {
                return Err(self.lost());
            }
            if is_over(deadline) {
                return Err(self.abort(&format!(
                    "the driver didn't finish {action} in {} seconds",
                    limits.answer.as_secs_f64()
                )));
            }
            std::thread::sleep(POLL);
        }
        self.read(name)
    }

    /// Ends the session, because going on makes no sense or isn't safe.
    pub fn abort(&self, reason: &str) -> Failure {
        match self.request_end(reason) {
            Ok(()) => Failure::Over(format!("The session ends: {reason}")),
            Err(error) => Failure::Over(format!(
                "The session can't go on: {reason}. {}",
                error.text()
            )),
        }
    }

    /// A log file in the session's folder, for the output of a process.
    pub fn log(&self, name: &str) -> Result<File> {
        Ok(OpenOptions::new()
            .append(true)
            .create(true)
            .open(self.file(name))?)
    }
}

/// Another replay of the same name can already use the folder, so the file belongs to one supervisor.
fn next_file(supervisor: u32) -> String {
    format!("next-{supervisor}")
}

/// Seconds since 1970.
pub fn now() -> f64 {
    SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_name_that_could_leave_the_sessions_folder_is_refused() {
        let sessions = Path::new("/sessions");
        for name in ["", "..", ".hidden", "a/b", "two words"] {
            assert!(
                matches!(Session::new(sessions, name), Err(Failure::Usage(_))),
                "{name}"
            );
        }
        assert_eq!(
            Session::new(sessions, "c1_a-b.c").unwrap().folder,
            Path::new("/sessions/c1_a-b.c")
        );
    }

    #[test]
    fn only_a_session_that_had_the_screen_leaves_its_folder_to_the_next_one() {
        for (phase, left) in [
            (Phase::Waiting, vec![]),
            (Phase::Starting, vec!["a.killed-7"]),
            (Phase::Ready, vec!["a.killed-7"]),
            (Phase::Ended, vec![]),
        ] {
            let sessions = tempfile::tempdir().unwrap();
            let session = Session::new(sessions.path(), "a").unwrap();
            std::fs::create_dir(&session.folder).unwrap();
            let state = State {
                phase,
                supervisor: 7,
                ..State::default()
            };
            session.save(&state).unwrap();
            session.move_away().unwrap();
            let names: Vec<_> = Session::all(sessions.path())
                .into_iter()
                .map(|session| session.name)
                .collect();
            assert_eq!(names, left, "{phase:?}");
        }
    }

    #[test]
    fn the_first_reason_for_the_end_counts() {
        let folder = tempfile::tempdir().unwrap();
        let session = Session {
            name: "a".into(),
            folder: folder.path().into(),
        };
        assert_eq!(session.end_requested(), None);
        session.request_end("the wrong app").unwrap();
        session.request_end("you ended it").unwrap();
        assert_eq!(session.end_requested().as_deref(), Some("the wrong app"));
        assert_eq!(std::fs::read_dir(folder.path()).unwrap().count(), 1);
    }

    #[test]
    fn a_command_restarts_the_idle_time() {
        let folder = tempfile::tempdir().unwrap();
        let session = Session {
            name: "a".into(),
            folder: folder.path().into(),
        };
        session.touch().unwrap();
        let hour = Duration::from_secs(3600);
        File::options()
            .append(true)
            .open(session.file("activity"))
            .unwrap()
            .set_modified(SystemTime::now() - hour)
            .unwrap();
        assert!(session.idle() >= hour);
        session.touch().unwrap();
        assert!(session.idle() < hour);
    }
}
