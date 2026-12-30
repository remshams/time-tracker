//! The command line.

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Duration;

use clap::{Args, CommandFactory, FromArgMatches, Parser, Subcommand, ValueEnum};
use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde::Serialize;
use serde_json::{Value, json};

use crate::app::{self, App};
use crate::elements::{Aim, Wanted};
use crate::files::expand_home;
use crate::keys::{Key, modifiers};
use crate::machine::Machine;
use crate::session::{Options, Phase, SESSION_VARIABLE, SUPERVISE, Session, State, now};
use crate::settings::Settings;
use crate::shared_turn::SharedTurn;
use crate::turn::{Places, Time, tool_folder};
use crate::{Failure, Limits, Result, processes, replay, supervisor};

mod step_player;

use step_player::StepPlayer;

const SETTINGS_VARIABLE: &str = "UI_EXPLORER_SETTINGS";
/// Below this many seconds, each command says how much time is left.
const LITTLE_TIME: f64 = 90.0;
const POLL: Duration = Duration::from_millis(100);
/// What `find --field` can print of an `Element`.
const FIELDS: [&str; 8] = [
    "role",
    "id",
    "label",
    "title",
    "value",
    "placeholder",
    "flags",
    "frame",
];

/// Drive a real app step by step, for exploratory testing.
///
/// `start` waits for the screen, launches the app with its own data and keeps it running between commands. It prints how
/// long the session may last on this computer.
#[derive(Debug, Parser)]
#[command(name = "explore", disable_help_subcommand = true)]
struct Line {
    /// Session name
    #[arg(long, env = SESSION_VARIABLE, default_value = "default")]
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
    /// --wait SECONDS ends the wait for the screen and for another copy of the app to quit, by default after 3600.
    /// --idle SECONDS ends the session when no command came for so long, by default 150. Run this in the background if
    /// your shell has a time limit, because it can wait long.
    ///
    /// With the variable UI_EXPLORER_UNTIL=04:00, the screen is free at 04:00, and no session starts that could last
    /// longer.
    Start {
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        options: Vec<String>,
    },
    /// Quit the app and free the screen; the session folder stays
    End,
    /// Print the session's phase and the seconds left
    Status,
    #[command(flatten)]
    Control(Box<Control>),
    /// Run several steps, one after the other, until one fails
    #[command(long_about = replay::STEPS_HELP)]
    Steps {
        #[arg(required = true, value_name = "STEP")]
        steps: Vec<String>,
    },
    /// Run steps from files, each file in a session of its own
    #[command(long_about = replay::HELP)]
    Replay {
        #[arg(required = true)]
        files: Vec<PathBuf>,
        /// Leave each session running after its file, until its time is over
        #[arg(long)]
        keep: bool,
        /// Record a video of the app for each file
        #[arg(long, conflicts_with = "keep")]
        video: bool,
    },
    /// The folder is the session's. It only tells the process apart from those of other sessions.
    #[command(name = SUPERVISE, hide = true)]
    Supervise { folder: PathBuf },
    /// A command of the app
    #[command(external_subcommand)]
    OfApp(Vec<String>),
}

/// What needs a running app.
#[derive(Debug, Subcommand)]
enum Control {
    /// Print the windows, sheets, menus and status items
    Tree {
        /// Include closed menus and nameless containers
        #[arg(long)]
        all: bool,
        /// Only lines containing this plain text, in upper or lower case. It is no pattern: a|b looks for "a|b"
        #[arg(long, allow_hyphen_values = true, conflicts_with = "json")]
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
        /// Print one field
        #[arg(long, value_parser = FIELDS)]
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
    ///
    /// A tooltip appears after about 1.5 seconds. `find --role HelpTag` waits for it, and only `shot` shows its text.
    Hover {
        #[command(flatten)]
        target: Target,
    },
    /// Drag from an element or a point to another one, for example `drag --name Milk --to-id basket`
    ///
    /// Both ends must lie in the app's own windows or menus. The driver refuses the desktop too, because a drag there
    /// would move the user's files or leave new ones.
    Drag {
        #[command(flatten)]
        target: Target,
        #[command(flatten)]
        destination: Destination,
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
    /// Save a PNG of the app's windows, menus, tooltips and status items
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
}

#[derive(Debug, Args)]
struct Query {
    #[command(flatten)]
    wanted: Wanted,
    /// Which match, from 0. `find` takes the first one without this, the mouse commands need it if several match
    #[arg(long)]
    nth: Option<usize>,
    /// Seconds to wait for the element. One that can't take the click yet gets 2 seconds at most
    #[arg(long, default_value_t = 10.0)]
    timeout: f64,
}

#[derive(Debug, Args)]
struct Target {
    #[command(flatten)]
    query: Query,
    /// A point on the screen instead of an element, without looking what is there
    #[arg(long, value_name = "X,Y", allow_hyphen_values = true)]
    at: Option<String>,
}

/// Where a drag ends.
#[derive(Debug, Args)]
#[group(required = true, multiple = true)]
struct Destination {
    /// Like --role, for the element to drop on
    #[arg(long)]
    to_role: Option<String>,
    #[arg(long)]
    to_id: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    to_name: Option<String>,
    #[arg(long, allow_hyphen_values = true)]
    to_contains: Option<String>,
    #[arg(long)]
    to_nth: Option<usize>,
    /// A point on the screen to drop at instead of an element
    #[arg(long, value_name = "X,Y", allow_hyphen_values = true)]
    to_at: Option<String>,
}

impl Destination {
    fn target(self, timeout: f64) -> Target {
        Target {
            query: Query {
                wanted: Wanted {
                    role: self.to_role,
                    id: self.to_id,
                    name: self.to_name.into_iter().collect(),
                    contains: self.to_contains,
                    ..Wanted::default()
                },
                nth: self.to_nth,
                timeout,
            },
            at: self.to_at,
        }
    }
}

#[derive(Clone, Copy, Debug, Serialize, ValueEnum)]
#[serde(rename_all = "lowercase")]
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
        let line = explorer
            .parse(std::env::args_os().skip(1).collect())
            .map_err(|error| {
                if error.use_stderr() {
                    return usage(&error);
                }
                // `--help` isn't a failure.
                error.exit()
            })?;
        let session = Session::new(&explorer.sessions, &line.session)?;
        let output = explorer.execute(&session, line.command)?;
        if let Some(left) = seconds_left(&session).filter(|left| (0.0..LITTLE_TIME).contains(left))
        {
            eprintln!("{left:.0} seconds left in this session");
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

fn usage(error: &clap::Error) -> Failure {
    Failure::Usage(error.render().to_string().trim_end().into())
}

fn seconds_left(session: &Session) -> Option<f64> {
    let state = session
        .state()
        .ok()
        .filter(|state| state.phase == Phase::Ready)?;
    Some((state.ends_at? - now()).max(0.0))
}

struct Explorer {
    settings: Settings,
    /// The folder of the app's sessions.
    sessions: PathBuf,
    home: PathBuf,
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
        Ok(Self {
            sessions: tool_folder(&home).join(&settings.name),
            settings,
            home,
            limits,
        })
    }

    fn parse(&self, words: Vec<OsString>) -> std::result::Result<Line, clap::Error> {
        let of_app: Vec<_> = self
            .settings
            .commands
            .iter()
            .map(|(name, command)| format!("  {name:<10} {}", command.help))
            .collect();
        Line::command()
            .after_help(format!(
                "Commands of this app:\n{}\n\nExit codes: 1 the command failed and the session goes on, 2 it is wrong, 3 no session runs.",
                of_app.join("\n")
            ))
            .try_get_matches_from(std::iter::once("explore".into()).chain(words))
            .and_then(|matches| Line::from_arg_matches(&matches))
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
            Command::Start { options } => self.start(session, options, None, false),
            Command::End => self.end(session),
            Command::Status => status(session),
            Command::Steps { steps } => {
                let player = StepPlayer {
                    explorer: self,
                    session: session.clone(),
                    shared: None,
                    video: false,
                };
                replay::run_steps(&steps, &player)
            }
            Command::Replay { files, keep, video } => {
                let turn = SharedTurn::default();
                // A session that stays open can't pass the screen on.
                let shared = (!keep).then_some(&turn);
                let result = replay::run(&files, keep, &|name| {
                    Ok(StepPlayer {
                        explorer: self,
                        session: Session::new(&self.sessions, &format!("replay-{name}"))?,
                        shared,
                        video,
                    })
                });
                turn.close();
                result
            }
            Command::Supervise { .. } => {
                let machine = Machine::load(&self.home)?;
                let places = Places::new(&self.home, &machine);
                supervisor::supervise(session, &places, &machine, &self.limits)?;
                Ok(String::new())
            }
            Command::OfApp(words) => app.run_command(&words),
            Command::Control(command) => {
                session.require_ready()?;
                control(&app, *command)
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

    /// With a shared turn, the session goes on in it if it can, and leaves it to the next one.
    fn start(
        &self,
        session: &Session,
        options: Vec<String>,
        shared: Option<&SharedTurn>,
        video: bool,
    ) -> Result<String> {
        let mut options = start_options(options, &self.settings.path)?;
        options.shares_turn = shared.is_some();
        options.video = video;
        options.waits_for_copies = !shared.is_some_and(SharedTurn::gave_up_on_a_copy);
        // Only here and in the supervisor, so a mistake in the file never keeps `end` from working.
        let machine = Machine::load(&self.home)?;
        Time::left(&machine, &self.limits)?;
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
        if let Some(shared) = shared.filter(|shared| shared.ends_with(session)) {
            // Its supervisor waits for the next session in the folder that goes away here.
            shared.close();
        }
        if session.folder.exists() {
            // Servers and other leftovers of a session whose supervisor somebody killed.
            supervisor::clean(session, &self.settings, &self.limits)?;
            session.move_away()?;
        }
        std::fs::create_dir_all(&session.folder)?;
        session.write("options.json", &options)?;
        session.save(&State::default())?;
        let began = std::time::Instant::now();
        let supervisor = match shared {
            Some(shared) => shared.join(session)?,
            None => supervisor::spawn(session)?,
        };
        let state = wait_until_ready(session, supervisor)?;
        let app = self.app(session);
        app.launch()?;
        // The system may give the window the size that it had in the last session.
        app.resize(None)?;
        let dialog = app.system_dialog()?.map_or(String::new(), |owner| {
            format!(
                "A system dialog of {owner} is in front of the app. Until it is gone, the app gets no keys, and no clicks \
                 under the dialog. Don't answer it. If you are an agent, tell the user.\n"
            )
        });
        Ok(format!(
            "{dialog}ready after {:.0} s, {} of them waiting. The session ends {}after {} s without a command. \
             Folder: {}\n{}",
            began.elapsed().as_secs_f64(),
            state.waited,
            state.ends_at.map_or(String::new(), |ends_at| format!(
                "at {} at the latest, or ",
                clock(ends_at)
            )),
            options.idle,
            session.folder.display(),
            machine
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
                session.request_end("somebody killed the supervisor")?;
                // The next session on the screen stops the app if the driver didn't, so the phase stays.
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

/// Reports what the session waits for, until its app can start.
fn wait_until_ready(session: &Session, supervisor: u32) -> Result<State> {
    let mut reported = String::new();
    let state = loop {
        // Before the state, so a supervisor that wrote its last one isn't taken for a crashed one.
        let gone = !processes::exists(supervisor);
        let state = session.state()?;
        if matches!(state.phase, Phase::Ready | Phase::Ended) {
            break state;
        }
        if gone {
            return Err(Failure::Over(format!(
                "The supervisor failed. See supervisor.log in {} or in the folder of the first session of its turn.",
                session.folder.display()
            )));
        }
        if is_news(&state.reason, &mut reported) {
            eprintln!("{} {}", clock(now()), state.reason);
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
    Ok(state)
}

/// Whether `start` should print this reason: it isn't empty and differs from the last one printed. Remembers it, so the
/// next call with the same reason returns false.
fn is_news(reason: &str, reported: &mut String) -> bool {
    if reason.is_empty() || reason == reported {
        return false;
    }
    *reported = reason.into();
    true
}

/// Takes out the options of the tool and leaves those of the app.
fn start_options(words: Vec<String>, settings: &Path) -> Result<Options> {
    let mut options = Options {
        settings: settings.into(),
        wait: 3600.0,
        idle: 150.0,
        shares_turn: false,
        waits_for_copies: true,
        video: false,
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

fn control(app: &App, command: Control) -> Result<String> {
    match command {
        Control::Tree { all, grep, json } => tree(app, all, grep.as_deref(), json),
        Control::Find {
            query, gone: true, ..
        } => {
            app.wait_until_gone(&query.wanted, query.timeout)?;
            Ok("gone".into())
        }
        Control::Find { query, field, .. } => {
            let (screen, position) =
                app.wait_for(&query.wanted, query.nth.unwrap_or(0), query.timeout)?;
            let element = screen.element(position);
            let Some(field) = field else {
                return Ok(element.to_string());
            };
            Ok(match &serde_json::to_value(element)?[field] {
                Value::String(text) => text.clone(),
                value => value.to_string(),
            })
        }
        Control::Click {
            target,
            button,
            double,
            hold,
        } => {
            let modifiers = modifiers(&hold)?;
            let (x, y) = target_point(app, &target, Aim::Click)?;
            let count = if double { 2 } else { 1 };
            let fields =
                json!({"x": x, "y": y, "button": button, "count": count, "modifiers": modifiers});
            Ok(format!(
                "clicked {x:.0},{y:.0}, {}",
                in_front(&app.drive("click", fields)?)
            ))
        }
        Control::Hover { target } => {
            let (x, y) = target_point(app, &target, Aim::Point)?;
            Ok(in_front(&app.drive("hover", json!({"x": x, "y": y}))?))
        }
        Control::Drag {
            target,
            destination,
        } => {
            target_point(app, &target, Aim::Click)?;
            let destination = destination.target(target.query.timeout);
            let to = target_point(app, &destination, Aim::Point).map_err(|failure| {
                failure.under("The destination, whose options begin with --to-, doesn't work:")
            })?;
            // The source can move while the destination appears, for example in a list that still loads.
            let (x, y) = target_point(app, &target, Aim::Click)?;
            let result = app.drive("drag", json!({"x": x, "y": y, "to": to}))?;
            Ok(format!(
                "dragged {x:.0},{y:.0} to {:.0},{:.0}, {}",
                to.0,
                to.1,
                in_front(&result)
            ))
        }
        Control::Scroll { target, dx, dy } => {
            let (x, y) = target_point(app, &target, Aim::Point)?;
            Ok(in_front(&app.drive(
                "scroll",
                json!({"x": x, "y": y, "dx": dx, "dy": dy}),
            )?))
        }
        Control::Key { keys } => {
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
        Control::Type { text } => Ok(in_front(&app.type_text(&text)?)),
        Control::Shot { path } => {
            let path = std::path::absolute(expand_home(&path))?;
            app.drive("screenshot", json!({"path": path}))?;
            Ok(path.display().to_string())
        }
        Control::Resize { size } => {
            let size = pair(&size, 'x').ok_or_else(|| {
                Failure::Usage(format!("Write the size as 900x600, not {size:?}."))
            })?;
            match app.resize(Some(size))? {
                Some(result) => Ok(in_front(&result)),
                None => Err(Failure::Blocked(
                    "This app has no hook for a resize.".into(),
                )),
            }
        }
        Control::Front { app: name } => {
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
        Control::Clipboard => {
            let copied = app.drive("clipboard", Value::Null)?;
            let text = copied["text"].as_str().map(Into::into);
            text.ok_or_else(|| Failure::Failed("Nothing was copied in this session.".into()))
        }
        Control::App { action } => {
            if action != AppAction::Start {
                app.drive("terminate", Value::Null)?;
            }
            if action != AppAction::Stop {
                app.launch()?;
            }
            Ok(format!("{action:?}").to_lowercase())
        }
    }
}

fn tree(app: &App, all: bool, grep: Option<&str>, json: bool) -> Result<String> {
    let screen = app.screen()?;
    if !json {
        let lines = screen.lines(all, grep);
        return Ok(match grep {
            Some(text) if lines.is_empty() => {
                format!("No line contains \"{text}\". --grep takes plain text, not a pattern.")
            }
            _ => lines.join("\n"),
        });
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
fn target_point(app: &App, target: &Target, aim: Aim) -> Result<(f64, f64)> {
    if let Some(text) = &target.at {
        return pair(text, ',')
            .ok_or_else(|| Failure::Usage(format!("--at needs x,y, not {text:?}.")));
    }
    let query = &target.query;
    app.wait_for_target(&query.wanted, query.nth, query.timeout, aim)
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
    use crate::elements::{Node, Screen};

    fn options(words: &[&str]) -> Result<Options> {
        start_options(
            words.iter().map(ToString::to_string).collect(),
            Path::new("/explorer.toml"),
        )
    }

    #[test]
    fn find_offers_exactly_the_fields_of_an_element() {
        let screen = Screen::new(Node::default());
        let element = serde_json::to_value(screen.element(0)).unwrap();
        let mut offered = FIELDS;
        offered.sort_unstable();
        let fields = element.as_object().unwrap().keys();
        assert!(fields.eq(offered.iter()), "{element}");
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
    fn a_reason_is_news_once() {
        let mut reported = String::new();
        let reasons = ["", "the queue", "the queue", "", "the screen", "the screen"];
        assert_eq!(
            reasons.map(|reason| is_news(reason, &mut reported)),
            [false, true, false, false, true, false]
        );
    }

    #[test]
    fn a_pair_needs_two_numbers() {
        assert_eq!(pair("900x600", 'x'), Some((900.0, 600.0)));
        assert_eq!(pair("-3.5, 7", ','), Some((-3.5, 7.0)));
        for text in ["900", "x600", "axb", "1xinf"] {
            assert_eq!(pair(text, 'x'), None, "{text}");
        }
    }
}
