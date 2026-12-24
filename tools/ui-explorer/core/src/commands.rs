//! The command line.

use std::collections::BTreeMap;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::{Command as Process, ExitCode, Stdio};
use std::time::Duration;

use clap::{Args, CommandFactory, FromArgMatches, Parser, Subcommand, ValueEnum};
use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde_json::{Value, json};

use crate::app::{self, App};
use crate::elements::Wanted;
use crate::keys::{Key, modifiers};
use crate::replay::Player;
use crate::session::{Options, Phase, Prepared, SUPERVISE, Session, State, now};
use crate::settings::Settings;
use crate::turn::{Places, UNTIL_VARIABLE, time_to_start};
use crate::{Failure, Limits, Result, replay, supervisor};

const SETTINGS_VARIABLE: &str = "UI_EXPLORER_SETTINGS";
const HOME_VARIABLE: &str = "UI_EXPLORER_HOME";
/// Below this many seconds, each command says how much time is left.
const LITTLE_TIME: f64 = 90.0;
const POLL: Duration = Duration::from_millis(100);

/// Drive a real app step by step, for exploratory testing.
///
/// `start` waits for the screen, launches the app with its own data and keeps it running between commands. A session
/// ends by itself after eight minutes at most, because other jobs wait for the same screen.
#[derive(Debug, Parser)]
#[command(name = "explore", disable_help_subcommand = true)]
struct Line {
    /// Session name
    #[arg(long, env = "UI_EXPLORER_SESSION", default_value = "default")]
    session: String,
    #[command(subcommand)]
    command: Command,
}

#[derive(Debug, Subcommand)]
enum Command {
    /// Build the driver and the app; needs no screen
    Build,
    /// Wait for the screen and start the app with new data. Takes --wait and --idle; the app gets the other options
    ///
    /// --wait SECONDS ends the wait for the screen, by default after 3600. --idle SECONDS ends the session when no
    /// command came for so long, by default 150.
    Start {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        options: Vec<String>,
    },
    /// Quit the app and free the screen; the session folder stays
    End,
    /// Print the session's phase and the seconds left
    Status,
    /// Print the windows, sheets, menus and status items
    Tree {
        /// Include closed menus and nameless containers
        #[arg(long)]
        all: bool,
        /// Only lines containing this text
        #[arg(long, allow_hyphen_values = true)]
        grep: Option<String>,
        /// One JSON object per element
        #[arg(long)]
        json: bool,
    },
    /// Wait for an element and print it
    Find {
        #[command(flatten)]
        query: Query,
        /// Wait until no element matches
        #[arg(long)]
        gone: bool,
        /// Print one field: role, id, label, title, value, placeholder, flags or frame
        #[arg(long)]
        field: Option<String>,
    },
    /// Click an element or a point
    Click {
        #[command(flatten)]
        target: Target,
        #[arg(long, value_enum, default_value = "left")]
        button: Button,
        #[arg(long)]
        double: bool,
        /// Modifiers to hold, for example cmd or cmd+shift
        #[arg(long, default_value = "")]
        hold: String,
    },
    /// Move the pointer to an element or a point
    Hover {
        #[command(flatten)]
        target: Target,
    },
    /// Scroll with the pointer over an element or a point
    Scroll {
        #[command(flatten)]
        target: Target,
        #[arg(long, default_value_t = 0.0, allow_hyphen_values = true)]
        dx: f64,
        /// Negative shows what is further down
        #[arg(long, default_value_t = 0.0, allow_hyphen_values = true)]
        dy: f64,
    },
    /// Press keys: a return escape tab space backspace delete up down left right home end pageup pagedown cmd+shift+n
    Key {
        #[arg(required = true)]
        keys: Vec<String>,
    },
    /// Type text; write `type -- -1` for text that starts with a dash
    Type { text: String },
    /// Save a PNG of the app's windows, menus and status items
    Shot { path: PathBuf },
    /// Resize the app's window, for example 900x600
    Resize { size: String },
    /// Bring the app or the other app of the driver forward; keys then go to it
    Front { app: String },
    /// Print what the app copied in this session
    Clipboard,
    /// Quit or launch the app; its data stays
    App {
        #[arg(value_enum)]
        action: AppAction,
    },
    /// Run steps from files, each file in a session of its own
    #[command(long_about = replay::HELP)]
    Replay {
        #[arg(required = true)]
        files: Vec<PathBuf>,
        /// Leave each session running after its file, until its time is over
        #[arg(long)]
        keep: bool,
    },
    #[command(name = SUPERVISE, hide = true)]
    Supervise { folder: PathBuf },
    /// A command of the app
    #[command(external_subcommand)]
    OfApp(Vec<String>),
}

#[derive(Debug, Args)]
struct Query {
    #[command(flatten)]
    wanted: Wanted,
    /// Which match, from 0
    #[arg(long, default_value_t = 0)]
    nth: usize,
    /// Seconds to wait
    #[arg(long, default_value_t = 10.0)]
    timeout: f64,
}

#[derive(Debug, Args)]
struct Target {
    #[command(flatten)]
    query: Query,
    /// A point on the screen instead of an element
    #[arg(long, value_name = "X,Y", allow_hyphen_values = true)]
    at: Option<String>,
}

#[derive(Clone, Copy, Debug, ValueEnum)]
enum Button {
    Left,
    Right,
}

#[derive(Clone, Copy, Debug, PartialEq, ValueEnum)]
enum AppAction {
    Stop,
    Start,
    Restart,
}

/// Runs the program with the arguments of this process.
pub fn main(limits: Limits) -> ExitCode {
    let result = Explorer::from_environment(limits).and_then(|explorer| {
        let line = explorer.parse(std::env::args_os().skip(1).collect())?;
        let session = Session::new(&explorer.sessions, &line.session)?;
        let output = explorer.execute(&session, line.command)?;
        if let Some(left) = seconds_left(&session).filter(|left| *left < LITTLE_TIME) {
            eprintln!(
                "{left:.0} of {} seconds left in this session",
                explorer.limits.hold.as_secs()
            );
        }
        Ok(output)
    });
    match result {
        Ok(output) => {
            if !output.is_empty() {
                println!("{output}");
            }
            ExitCode::SUCCESS
        }
        Err(failure) => {
            eprintln!("{}", failure.text());
            ExitCode::from(failure.code())
        }
    }
}

fn seconds_left(session: &Session) -> Option<f64> {
    let state = session
        .state()
        .ok()
        .filter(|state| state.phase == Phase::Ready)?;
    Some((state.ends_at - now()).max(0.0))
}

struct Explorer {
    settings: Settings,
    /// The folder of the app's sessions.
    sessions: PathBuf,
    places: Places,
    limits: Limits,
}

impl Explorer {
    fn from_environment(limits: Limits) -> Result<Self> {
        let home = std::env::home_dir()
            .ok_or_else(|| Failure::Over("This user has no home folder.".into()))?;
        let settings = std::env::var_os(SETTINGS_VARIABLE).ok_or_else(|| {
            Failure::Usage(format!(
                "Set {SETTINGS_VARIABLE} to the app's explorer.toml. See the README."
            ))
        })?;
        let settings = Settings::load(Path::new(&settings))?;
        let folder = std::env::var_os(HOME_VARIABLE)
            .map_or_else(|| home.join(".cache/ui-explorer"), PathBuf::from);
        Ok(Self {
            sessions: std::path::absolute(folder)?.join(&settings.name),
            settings,
            places: Places::new(&home),
            limits,
        })
    }

    fn parse(&self, words: Vec<OsString>) -> Result<Line> {
        let of_app: Vec<_> = self
            .settings
            .commands
            .iter()
            .map(|(name, command)| format!("  {name:<10} {}", command.help))
            .collect();
        let parsed = Line::command()
            .after_help(format!(
                "Commands of this app:\n{}\n\nExit codes: 1 the command failed, 2 it is wrong, 3 no session runs.",
                of_app.join("\n")
            ))
            .try_get_matches_from(std::iter::once("explore".into()).chain(words))
            .and_then(|matches| Line::from_arg_matches(&matches));
        parsed.map_err(|error| {
            if error.use_stderr() {
                return Failure::Usage(error.render().to_string().trim_end().into());
            }
            // `--help` isn't a failure.
            error.exit()
        })
    }

    /// Plays the steps of a replay file in a session of its own.
    fn player(&self, stem: &str) -> Result<ReplaySession<'_>> {
        Ok(ReplaySession {
            explorer: self,
            session: Session::new(&self.sessions, &format!("replay-{stem}"))?,
        })
    }

    /// Runs one command as the command line would, for a step of a replay.
    fn run(&self, session: &Session, words: &[String]) -> Result<String> {
        let line = self.parse(words.iter().map(OsString::from).collect())?;
        self.execute(session, line.command)
    }

    fn app<'a>(&'a self, session: &'a Session) -> App<'a> {
        App {
            settings: &self.settings,
            session,
            limits: &self.limits,
        }
    }

    fn execute(&self, session: &Session, command: Command) -> Result<String> {
        let app = self.app(session);
        match command {
            Command::Build => self.build(),
            Command::Start { options } => self.start(session, options),
            Command::End => self.end(session),
            Command::Status => status(session),
            Command::Replay { files, keep } => replay::run(&files, keep, &|stem| self.player(stem)),
            Command::Supervise { folder } => {
                let name = folder
                    .file_name()
                    .and_then(|name| name.to_str())
                    .unwrap_or_default();
                let session = Session::new(folder.parent().unwrap_or(&folder), name)?;
                supervisor::supervise(&session, &self.places, &self.limits)?;
                Ok(String::new())
            }
            Command::OfApp(words) => app.run_command(&words),
            command => {
                session.require_ready()?;
                control(&app, command)
            }
        }
    }

    fn build(&self) -> Result<String> {
        let driver = self.settings.driver()?;
        let commands = [
            driver.command(&driver.build)?,
            self.settings.script(&self.settings.scripts.build)?,
        ];
        for mut command in commands {
            let status = command.status().map_err(|error| {
                Failure::Failed(format!(
                    "Can't start {}: {error}",
                    command.get_program().display()
                ))
            })?;
            if !status.success() {
                return Err(Failure::Failed(format!(
                    "{} failed: {status}",
                    command.get_program().display()
                )));
            }
        }
        Ok("built the driver and the app".into())
    }

    fn start(&self, session: &Session, options: Vec<String>) -> Result<String> {
        let options = start_options(options, &self.settings.path)?;
        time_to_start(
            &jiff::ZonedDateTime::now(),
            std::env::var(UNTIL_VARIABLE).ok().as_deref(),
            &self.limits,
        )?;
        let mut check = self.settings.script(&self.settings.scripts.check)?;
        check.args(&options.app_options);
        app::output(check)?;
        self.settings.driver()?;
        if session.supervised()? {
            return Err(Failure::Failed(format!(
                "Session {:?} still runs. Run `end` first.",
                session.name
            )));
        }
        if session.folder.exists() {
            // Servers and other leftovers of a session whose supervisor somebody killed.
            supervisor::clean(session, &self.settings, &self.limits)?;
            std::fs::remove_dir_all(&session.folder)?;
        }
        std::fs::create_dir_all(&session.folder)?;
        session.write("options.json", &options)?;
        session.save(&State::default())?;
        let log = session.log("supervisor.log")?;
        let mut supervisor = Process::new(std::env::current_exe()?)
            .arg(SUPERVISE)
            .arg(&session.folder)
            .stdin(Stdio::null())
            .stdout(log.try_clone()?)
            .stderr(log)
            .spawn()?;
        let began = std::time::Instant::now();
        let mut reported = String::new();
        let state = loop {
            // Before the state, so a supervisor that wrote its last one isn't taken for a crashed one.
            let gone = supervisor.try_wait()?.is_some();
            let state = session.state()?;
            if matches!(state.phase, Phase::Ready | Phase::Ended) {
                break state;
            }
            if gone {
                let log = session.file("supervisor.log");
                return Err(Failure::Over(format!(
                    "The supervisor failed, see {}",
                    log.display()
                )));
            }
            if state.reason != reported && !state.reason.is_empty() {
                eprintln!("{} {}", clock(now()), state.reason);
                reported = state.reason;
            }
            std::thread::sleep(POLL);
        };
        if state.phase == Phase::Ended {
            return Err(Failure::Over(format!(
                "The session didn't start: {}. Logs: {}",
                state.reason,
                session.folder.display()
            )));
        }
        self.app(session).launch()?;
        Ok(format!(
            "ready after {:.0} s, {} of them waiting for the screen. The session ends at {} at the latest, or after {} s \
             without a command. Folder: {}",
            began.elapsed().as_secs_f64(),
            state.waited,
            clock(state.ends_at),
            options.idle,
            session.folder.display()
        ))
    }

    fn end(&self, session: &Session) -> Result<String> {
        let mut state = session.state()?;
        if session.supervised()? {
            session.request_end("you ended it")?;
            while session.supervised()? {
                std::thread::sleep(POLL);
            }
            state = session.state()?;
        } else {
            // A killed supervisor can't clean up. The driver notices by itself and quits the app.
            supervisor::clean(session, &self.settings, &self.limits)?;
            if state.phase != Phase::Ended {
                // The next session on the screen looks for leftovers, so the phase stays.
                state.reason = "somebody killed the supervisor".into();
            }
        }
        Ok(format!(
            "ended: {}. It held the screen for {} s. Folder: {}",
            state.reason,
            state.held,
            session.folder.display()
        ))
    }
}

struct ReplaySession<'a> {
    explorer: &'a Explorer,
    session: Session,
}

impl Player for ReplaySession<'_> {
    fn names(&self) -> BTreeMap<String, String> {
        let mut names = self.explorer.settings.replay_variables.clone();
        names.insert(
            "SESSION_DIR".into(),
            self.session.folder.display().to_string(),
        );
        names
    }

    fn run(&self, words: &[String]) -> Result<String> {
        self.explorer.run(&self.session, words)
    }

    fn taken(&self) -> bool {
        self.session.supervised().unwrap_or(false)
    }

    fn evidence(&self) -> Vec<String> {
        let picture = self.session.file("failure.png").display().to_string();
        let tree = self.session.file("failure.tree");
        let shot = self.run(&["shot".into(), picture]);
        let lines = self
            .run(&["tree".into(), "--all".into()])
            .and_then(|lines| {
                Ok(std::fs::write(&tree, lines + "\n").map(|()| tree.display().to_string())?)
            });
        [shot, lines]
            .into_iter()
            .map(|saved| match saved {
                Ok(path) => format!("saved {path}"),
                Err(failure) => format!("not saved: {}", failure.text()),
            })
            .collect()
    }
}

/// Takes out the options of the tool and leaves those of the app.
fn start_options(words: Vec<String>, settings: &Path) -> Result<Options> {
    let mut options = Options {
        settings: settings.into(),
        wait: 3600.0,
        idle: 150.0,
        app_options: Vec::new(),
    };
    let mut words = words.into_iter();
    while let Some(word) = words.next() {
        let (name, value) = match word.split_once('=') {
            Some((name, value)) => (name, Some(value.to_owned())),
            None => (word.as_str(), None),
        };
        let place = match name {
            "--wait" => &mut options.wait,
            "--idle" => &mut options.idle,
            _ => {
                options.app_options.push(word);
                continue;
            }
        };
        let value = value.or_else(|| words.next()).unwrap_or_default();
        *place = value
            .parse()
            .ok()
            .filter(|seconds| (0.0..=86_400.0).contains(seconds))
            .ok_or_else(|| {
                Failure::Usage(format!("{name} needs a number of seconds, not {value:?}."))
            })?;
    }
    Ok(options)
}

fn status(session: &Session) -> Result<String> {
    let mut report = serde_json::to_value(session.state()?)?;
    report["supervised"] = session.supervised()?.into();
    report["folder"] = session.folder.display().to_string().into();
    if let Some(left) = seconds_left(session) {
        report["seconds_left"] = left.round().into();
    }
    Ok(serde_json::to_string_pretty(&report)?)
}

/// The commands that need a running app.
fn control(app: &App, command: Command) -> Result<String> {
    match command {
        Command::Tree { all, grep, json } => tree(app, all, grep.as_deref(), json),
        Command::Find {
            query, gone: true, ..
        } => {
            app.wait_until_gone(&query.wanted, query.timeout)?;
            Ok("gone".into())
        }
        Command::Find { query, field, .. } => {
            let (screen, position) = app.wait_for(&query.wanted, query.nth, query.timeout)?;
            let element = screen.element(position);
            let Some(field) = field else {
                return Ok(element.to_string());
            };
            match serde_json::to_value(element)?.get(&field) {
                None => Err(Failure::Failed(format!("No field {field:?} in {element}"))),
                Some(Value::String(text)) => Ok(text.clone()),
                Some(value) => Ok(value.to_string()),
            }
        }
        Command::Click {
            target,
            button,
            double,
            hold,
        } => {
            let (x, y) = target_point(app, &target)?;
            let button = if matches!(button, Button::Right) {
                "right"
            } else {
                "left"
            };
            let count = if double { 2 } else { 1 };
            let fields = json!({"x": x, "y": y, "button": button, "count": count, "modifiers": modifiers(&hold)?});
            Ok(format!(
                "clicked {x:.0},{y:.0}, {}",
                in_front(&app.drive("click", fields)?)
            ))
        }
        Command::Hover { target } => {
            let (x, y) = target_point(app, &target)?;
            Ok(in_front(&app.drive("hover", json!({"x": x, "y": y}))?))
        }
        Command::Scroll { target, dx, dy } => {
            let (x, y) = target_point(app, &target)?;
            Ok(in_front(&app.drive(
                "scroll",
                json!({"x": x, "y": y, "dx": dx, "dy": dy}),
            )?))
        }
        Command::Key { keys } => {
            let keys = keys
                .iter()
                .map(|key| Key::parse(key))
                .collect::<Result<Vec<_>>>()?;
            let mut result = Value::Null;
            for key in keys {
                result = app.press(&key)?;
            }
            Ok(in_front(&result))
        }
        Command::Type { text } => Ok(in_front(&app.type_text(&text)?)),
        Command::Shot { path } => {
            let path = std::path::absolute(expand_home(&path))?;
            app.drive("screenshot", json!({"path": path}))?;
            Ok(path.display().to_string())
        }
        Command::Resize { size } => {
            let size = pair(&size, 'x').ok_or_else(|| {
                Failure::Failed(format!("Write the size as 900x600, not {size:?}."))
            })?;
            let prepared: Prepared = app.session.read("prepared.json")?;
            let resize = prepared
                .resize
                .ok_or_else(|| Failure::Failed("This app has no hook for a resize.".into()))?;
            let fields = json!({"size": size, "hook": resize.hook, "default": resize.default});
            Ok(in_front(&app.drive("resize", fields)?))
        }
        Command::Front { app: name } => {
            let other = app.settings.driver()?.other_app;
            if name != app.settings.name && name != other {
                let known = format!(
                    "Write `front {}` or `front {other}`, not {name:?}.",
                    app.settings.name
                );
                return Err(Failure::Usage(known));
            }
            Ok(in_front(
                &app.drive("front", json!({"other": name == other}))?,
            ))
        }
        Command::Clipboard => Ok(app.drive("clipboard", Value::Null)?["text"]
            .as_str()
            .unwrap_or_default()
            .into()),
        Command::App { action } => {
            if action != AppAction::Start {
                app.drive("terminate", Value::Null)?;
            }
            if action != AppAction::Stop {
                app.launch()?;
            }
            Ok(format!("{action:?}").to_lowercase())
        }
        // `execute` runs these.
        Command::Build
        | Command::Start { .. }
        | Command::End
        | Command::Status
        | Command::Replay { .. }
        | Command::Supervise { .. }
        | Command::OfApp(_) => Ok(String::new()),
    }
}

fn tree(app: &App, all: bool, grep: Option<&str>, json: bool) -> Result<String> {
    let screen = app.screen()?;
    if !json {
        return Ok(screen.lines(all, grep).join("\n"));
    }
    let mut lines = Vec::new();
    for element in screen
        .elements()
        .filter(|element| all || element.frame.is_some())
    {
        let mut fields = serde_json::to_value(element)?;
        fields["depth"] = element.depth().into();
        lines.push(fields.to_string());
    }
    Ok(lines.join("\n"))
}

/// The point a mouse command goes to: the given one, or the center of the element.
fn target_point(app: &App, target: &Target) -> Result<(f64, f64)> {
    if let Some(text) = &target.at {
        return pair(text, ',')
            .ok_or_else(|| Failure::Failed(format!("--at needs x,y, not {text:?}.")));
    }
    let (screen, position) =
        app.wait_for(&target.query.wanted, target.query.nth, target.query.timeout)?;
    let element = screen.element(position);
    if let Some(problem) = screen.click_problem(position) {
        return Err(Failure::Failed(format!(
            "Can't reach {element}: {problem}."
        )));
    }
    element
        .frame
        .map(|frame| frame.center())
        .ok_or_else(|| Failure::Failed(format!("{element} isn't shown.")))
}

fn pair(text: &str, separator: char) -> Option<(f64, f64)> {
    let (first, second) = text.split_once(separator)?;
    let number = |text: &str| {
        text.trim()
            .parse()
            .ok()
            .filter(|number: &f64| number.is_finite())
    };
    Some((number(first)?, number(second)?))
}

fn in_front(result: &Value) -> String {
    if result["front"] == true {
        "app in front"
    } else {
        "app in the background"
    }
    .into()
}

/// A replay's steps don't go through a shell, which would replace the tilde.
fn expand_home(path: &Path) -> PathBuf {
    match (path.strip_prefix("~"), std::env::home_dir()) {
        (Ok(rest), Some(home)) => home.join(rest),
        _ => path.into(),
    }
}

fn clock(seconds: f64) -> String {
    Timestamp::from_millisecond((seconds * 1000.0) as i64)
        .map(|moment| {
            moment
                .to_zoned_datetime(TimeZone::system())
                .strftime("%H:%M:%S")
                .to_string()
        })
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn options(words: &[&str]) -> Result<Options> {
        start_options(
            words.iter().map(ToString::to_string).collect(),
            Path::new("/explorer.toml"),
        )
    }

    #[test]
    fn the_command_line_has_no_contradictions() {
        Line::command().debug_assert();
    }

    #[test]
    fn start_keeps_its_own_options_and_hands_the_others_to_the_app() {
        let options = options(&["--data", "many", "--idle", "20", "--dark", "--wait=5"]).unwrap();
        assert_eq!((options.wait, options.idle), (5.0, 20.0));
        assert_eq!(options.app_options, ["--data", "many", "--dark"]);
    }

    #[test]
    fn start_refuses_a_time_that_is_no_number_of_seconds() {
        for words in [
            &["--wait"][..],
            &["--wait", "soon"],
            &["--idle=-1"],
            &["--idle", "NaN"],
        ] {
            assert!(
                matches!(options(words), Err(Failure::Usage(_))),
                "{words:?}"
            );
        }
    }

    #[test]
    fn a_pair_needs_two_numbers() {
        assert_eq!(pair("900x600", 'x'), Some((900.0, 600.0)));
        assert_eq!(pair("-3.5, 7", ','), Some((-3.5, 7.0)));
        for text in ["900", "x600", "axb", "1xinf"] {
            assert_eq!(pair(text, 'x'), None, "{text}");
        }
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
}
