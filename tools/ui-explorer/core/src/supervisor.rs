//! The process that owns a turn on the screen. It waits for the screen, runs one session or several after each other, and
//! stops the app, the driver and what the app's scripts started after each of them.

use std::fs::File;
use std::os::unix::process::parent_id;
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde_json::json;

use crate::limits::is_over;
use crate::machine::Machine;
use crate::session::{
    KILLED, LAUNCHED, Options, Phase, Prepared, SESSION_VARIABLE, SUPERVISE, Session, State, now,
};
use crate::settings::{Driver, FOLDER_VARIABLE, Settings};
use crate::turn::{News, Places, Time, Turn, Waiting};
use crate::{Failure, Limits, Result, processes};

const POLL: Duration = Duration::from_millis(50);
const DRIVER_DELAY: f64 = 5.0;
/// How long the driver's script may look for other copies of the app.
const LOOK: Duration = Duration::from_secs(10);
const ASK_FIRST: &str =
    "If you are an agent, ask the user before you quit a copy that you didn't start";

/// The screen, as long as this process has it.
struct Stage {
    turn: Turn,
    since: Instant,
    /// How long the turn may last, and its end in seconds since 1970. None is no limit.
    limit: Option<(Duration, f64)>,
    /// An earlier session had the screen in this turn.
    shared: bool,
}

impl Stage {
    fn is_over(&self) -> bool {
        self.limit.is_some_and(|(length, ends_at)| {
            time_is_up(self.since.elapsed(), length, now(), ends_at)
        })
    }
}

/// Runs one session.
struct Supervisor<'a> {
    session: &'a Session,
    settings: Settings,
    driver: Driver,
    options: Options,
    machine: &'a Machine,
    limits: &'a Limits,
    /// A signal asked this process to stop.
    signalled: &'a AtomicBool,
    /// The `start` or `replay` command. The session makes no sense when somebody stops
    /// `start` before the app runs, or `replay` at any time.
    starter: u32,
}

/// Starts the background process that runs the session, and returns its process ID.
pub fn spawn(session: &Session) -> Result<u32> {
    let log = session.log("supervisor.log")?;
    let mut supervisor = Command::new(std::env::current_exe()?)
        .arg(SUPERVISE)
        .arg(&session.folder)
        .env(SESSION_VARIABLE, &session.name)
        .stdin(Stdio::null())
        .stdout(log.try_clone()?)
        .stderr(log)
        .spawn()?;
    let pid = supervisor.id();
    // Without this, a supervisor that is gone would look as if it still ran.
    std::thread::spawn(move || supervisor.wait());
    Ok(pid)
}

/// Runs the session in this process, and then those that share its turn.
pub fn supervise(
    first: &Session,
    places: &Places,
    machine: &Machine,
    limits: &Limits,
) -> Result<()> {
    // The session outlives the shell that started it.
    let _ = rustix::process::setsid();
    let starter = parent_id();
    let signalled = Arc::new(AtomicBool::new(false));
    for signal in [
        signal_hook::consts::SIGTERM,
        signal_hook::consts::SIGINT,
        signal_hook::consts::SIGHUP,
    ] {
        signal_hook::flag::register(signal, Arc::clone(&signalled))?;
    }
    let mut stage = None;
    let mut session = first.clone();
    loop {
        let mut state = State {
            supervisor: std::process::id(),
            ..State::default()
        };
        session.save(&state)?;
        let result = Supervisor::new(&session, machine, limits, &signalled, starter)
            .and_then(|supervisor| supervisor.run(places, &mut stage, &mut state));
        state.reason = match result {
            Ok(reason) => reason,
            Err(failure) => failure.text().into(),
        };
        state.phase = Phase::Ended;
        if !session.options().is_ok_and(|options| options.shares_turn) {
            // Before the state, so the screen is free when `end` returns.
            stage = None;
        }
        session.save(&state)?;
        let Some(stage) = &mut stage else {
            return Ok(());
        };
        let stop = || signalled.load(Ordering::Relaxed) || parent_id() != starter;
        match next_session(&session, stage, limits.handover, &stop)? {
            Some(next) => {
                session = next;
                stage.shared = true;
            }
            None => return Ok(()),
        }
    }
}

/// Keeps the screen until the next session of the turn comes. None when nobody needs the screen any more or the turn is
/// over.
fn next_session(
    session: &Session,
    stage: &Stage,
    patience: Duration,
    stop: &dyn Fn() -> bool,
) -> Result<Option<Session>> {
    let deadline = Instant::now() + patience;
    let own = std::process::id();
    while !session.passed_on(own) && !is_over(deadline) && !stage.is_over() && !stop() {
        stage.turn.still_held();
        std::thread::sleep(POLL);
    }
    // A session that came at the last moment relies on this process. Its own checks end it if the time is over.
    let next = session.pass_on(own, "")?;
    Ok((!next.is_empty()).then(|| session.sibling(&next)))
}

impl<'a> Supervisor<'a> {
    fn new(
        session: &'a Session,
        machine: &'a Machine,
        limits: &'a Limits,
        signalled: &'a AtomicBool,
        starter: u32,
    ) -> Result<Self> {
        let options = session.options()?;
        let settings = Settings::load(&options.settings)?;
        Ok(Self {
            session,
            driver: settings.driver()?,
            settings,
            options,
            machine,
            limits,
            signalled,
            starter,
        })
    }

    /// Returns why the session is over. Takes the screen unless an earlier session of the turn did.
    fn run(&self, places: &Places, stage: &mut Option<Stage>, state: &mut State) -> Result<String> {
        let asked = Instant::now();
        let stage = self.take_stage(places, stage, state)?;
        let started = Instant::now();
        state.phase = Phase::Starting;
        state.waited = asked.elapsed().as_secs_f64().round();
        state.ends_at = stage.limit.map(|(_, ends_at)| ends_at);
        self.session.save(state)?;
        let reason = self.hold(stage, state);
        state.held = (started.elapsed().as_secs_f64() * 10.0).round() / 10.0;
        reason
    }

    /// Takes the screen, or keeps that of an earlier session, once no other copy of the app runs.
    fn take_stage<'s>(
        &self,
        places: &Places,
        stage: &'s mut Option<Stage>,
        state: &mut State,
    ) -> Result<&'s mut Stage> {
        let mut patience = Duration::try_from_secs_f64(self.options.wait).unwrap_or_default();
        if let Some(left) = Time::left(self.machine, self.limits)?.to_wait {
            patience = patience.min(left);
        }
        let deadline = Instant::now() + patience;
        let mut news = News::new(self);
        loop {
            let taken = match stage.take() {
                Some(taken) => taken,
                None => self.take_screen(places, deadline, &mut news)?,
            };
            // Before the look for copies, because it stops those that a killed session left behind.
            self.sweep(places);
            let Some(copies) = self.other_copies()? else {
                return Ok(stage.insert(taken));
            };
            // The other copy may belong to a job that needs the screen before it can quit.
            drop(taken);
            self.wait_until_alone(copies, deadline, &mut news, state)?;
        }
    }

    /// Waits without the screen until every other copy of the app has quit.
    fn wait_until_alone(
        &self,
        mut copies: String,
        deadline: Instant,
        news: &mut News,
        state: &mut State,
    ) -> Result<()> {
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() || !self.options.waits_for_copies {
                state.other_copy = true;
                return Err(Failure::Over(format!(
                    "another copy of the app runs and would react to the same global shortcuts: {copies}. Quit it first. \
                     {ASK_FIRST}"
                )));
            }
            let cause =
                format!("It would react to the same global shortcuts: {copies}. {ASK_FIRST}");
            news.tell("waiting for another copy of the app to quit", &cause);
            news.sleep(self.limits.lock_poll.min(left))?;
            match self.other_copies() {
                Ok(Some(running)) => copies = running,
                Ok(None) => return Ok(()),
                // One look can fail on a busy computer, which is no reason to give up a long wait.
                Err(_) => {}
            }
        }
    }

    /// The other running copies of an app with global shortcuts, which reach every copy.
    fn other_copies(&self) -> Result<Option<String>> {
        if self.settings.keys.global.is_empty() {
            return Ok(None);
        }
        let mut script = self.driver.command(&self.driver.copies)?;
        script.arg(&self.settings.app);
        let list = self.session.file("copies");
        let log = self.session.log("driver.log")?;
        let mut child = processes::spawn(&mut script, File::create(&list)?, log)?;
        let status = processes::wait(&mut child, LOOK, &|| ())?;
        if status.is_none() {
            processes::stop_group(&mut child, self.limits.signal)?;
        }
        if !status.is_some_and(|status| status.success()) {
            return Err(Failure::Over(format!(
                "the driver can't tell whether another copy of the app runs, see {}",
                self.session.file("driver.log").display()
            )));
        }
        let copies = std::fs::read_to_string(list)?;
        let copies = copies.lines().collect::<Vec<_>>().join("; ");
        Ok((!copies.is_empty()).then_some(copies))
    }

    fn take_screen(&self, places: &Places, deadline: Instant, news: &mut News) -> Result<Stage> {
        let owner = format!(
            "Exploratory session {:?} of {}{}",
            self.session.name,
            self.settings.path.display(),
            if self.options.shares_turn {
                " and the replays after it"
            } else {
                ""
            }
        );
        let turn = Turn::take(places, self.limits.lock_poll, deadline, &owner, news)?;
        // The wait can end late, for example when the computer slept.
        let length = Time::left(self.machine, self.limits)?.to_run;
        Ok(Stage {
            turn,
            since: Instant::now(),
            limit: length.map(|length| (length, now() + length.as_secs_f64())),
            shared: false,
        })
    }

    /// Runs the app until the session is over. Nothing of it runs any more afterwards.
    fn hold(&self, stage: &Stage, state: &mut State) -> Result<String> {
        let mut children = Children::default();
        let reason = self
            .serve(stage, state, &mut children)
            .unwrap_or_else(|failure| failure.text().into());
        // The driver quits the app when it sees this.
        let asked = self.session.request_end(&reason);
        self.clean_up(&stage.turn, &mut children)?;
        asked?;
        // What a command or the driver found out says more than what the supervisor saw of it.
        Ok(self.session.end_requested().unwrap_or(reason))
    }

    /// Starts the driver and the app's preparation. The caller stops them, also when only one of them started.
    fn start_children(&self, ends_at: Option<f64>, children: &mut Children) -> Result<()> {
        // The driver's own deadline matters only when this process can't stop it, so it comes a little later.
        let deadline = ends_at.map(|ends_at| ends_at + DRIVER_DELAY);
        self.session.write(
            "driver.json",
            &json!({"app": self.settings.app, "deadline": deadline, "supervisor": std::process::id()}),
        )?;
        let mut run = self.driver.command(&self.driver.run)?;
        run.arg(&self.session.folder);
        let log = self.session.log("driver.log")?;
        children.driver = Some(processes::spawn(&mut run, log.try_clone()?, log)?);
        let mut prepare = self.settings.script(&self.settings.scripts.prepare)?;
        prepare
            .args(&self.options.app_options)
            .env(FOLDER_VARIABLE, &self.session.folder);
        let (output, log) = (
            self.session.log("prepared.json")?,
            self.session.log("scripts.log")?,
        );
        children.preparation = Some(processes::spawn(&mut prepare, output, log)?);
        Ok(())
    }

    /// Watches the session until something ends it.
    fn serve(&self, stage: &Stage, state: &mut State, children: &mut Children) -> Result<String> {
        self.start_children(state.ends_at, children)?;
        // Cleaning up after older sessions can take long, and it comes before this.
        let preparing = Instant::now();
        loop {
            stage.turn.still_held();
            if let Some(reason) = self.stop() {
                return Ok(reason);
            }
            if stage.is_over() {
                state.cut_off = stage.shared;
                return Ok(format!(
                    "its turn on the screen is over after {:.0} seconds",
                    stage.since.elapsed().as_secs_f64()
                ));
            }
            if let Some(driver) = &mut children.driver
                && driver.try_wait()?.is_some()
            {
                return Ok(format!(
                    "the driver ended by itself, see {}",
                    self.session.file("driver.log").display()
                ));
            }
            if let Some(preparation) = &mut children.preparation {
                if let Some(status) = preparation.try_wait()? {
                    if !status.success() {
                        return Ok(self.failed_preparation());
                    }
                    // Its process ID can belong to somebody else from now on.
                    children.preparation = None;
                    self.session
                        .read::<Prepared>("prepared.json")
                        .map_err(|error| {
                            Failure::Over(format!(
                                "the app's prepare script printed no settings: {}",
                                error.text()
                            ))
                        })?;
                    self.session.touch()?;
                    state.phase = Phase::Ready;
                    self.session.save(state)?;
                } else if preparing.elapsed() >= self.settings.launch.prepare {
                    return Ok(self.failed_preparation());
                }
            } else if self.session.idle().as_secs_f64() >= self.options.idle {
                return Ok(format!("no command came for {} seconds", self.options.idle));
            }
            std::thread::sleep(POLL);
        }
    }

    fn failed_preparation(&self) -> String {
        format!(
            "the app's prepare script failed, see {}",
            self.session.file("scripts.log").display()
        )
    }

    fn clean_up(&self, turn: &Turn, children: &mut Children) -> Result<()> {
        if let Some(driver) = &mut children.driver {
            processes::wait(driver, self.limits.grace, &|| turn.still_held())?;
        }
        for child in [&mut children.driver, &mut children.preparation]
            .into_iter()
            .flatten()
        {
            processes::stop_group(child, self.limits.signal)?;
        }
        remove_leftovers(self.session, &self.settings, &self.driver, self.limits)
    }

    /// Cleans up after sessions whose supervisor somebody killed. Only the session that has the screen may do this,
    /// because it stops the apps of the others.
    fn sweep(&self, places: &Places) {
        // The sessions of every app, because all of them take turns.
        let apps = std::fs::read_dir(&places.apps)
            .into_iter()
            .flatten()
            .flatten();
        for session in apps.flat_map(|app| Session::all(&app.path())) {
            if let Err(failure) = sweep(&session, self.limits) {
                eprintln!(
                    "Can't clean up session {}: {}",
                    session.name,
                    failure.text()
                );
            }
        }
    }
}

impl Waiting for Supervisor<'_> {
    fn report(&self, text: &str) {
        let state = State {
            supervisor: std::process::id(),
            reason: text.into(),
            ..State::default()
        };
        if let Err(failure) = self.session.save(&state) {
            eprintln!("{}", failure.text());
        }
    }

    fn stop(&self) -> Option<String> {
        let signalled = self
            .signalled
            .load(Ordering::Relaxed)
            .then(|| "the supervisor got a signal".into());
        let abandoned = || {
            let launched = self.session.file(LAUNCHED).exists();
            ((self.options.shares_turn || !launched) && parent_id() != self.starter)
                .then(|| "the command that started it was stopped".into())
        };
        self.session
            .end_requested()
            .or(signalled)
            .or_else(abandoned)
    }
}

/// One of the two clocks can stand still while the computer sleeps, and somebody can set the other one.
fn time_is_up(elapsed: Duration, hold: Duration, now: f64, ends_at: f64) -> bool {
    elapsed >= hold || now >= ends_at
}

#[derive(Default)]
struct Children {
    driver: Option<Child>,
    preparation: Option<Child>,
}

fn sweep(session: &Session, limits: &Limits) -> Result<()> {
    let Ok(mut state) = session.state() else {
        return Ok(());
    };
    if !state.phase.has_screen() || session.supervised()? {
        return Ok(());
    }
    let settings = Settings::load(&session.options()?.settings)?;
    remove_leftovers(session, &settings, &settings.driver()?, limits)?;
    if session.name.contains(KILLED) {
        return Ok(std::fs::remove_dir_all(&session.folder)?);
    }
    state.phase = Phase::Ended;
    state.reason = "somebody killed the supervisor".into();
    session.save(&state)
}

fn remove_leftovers(
    session: &Session,
    settings: &Settings,
    driver: &Driver,
    limits: &Limits,
) -> Result<()> {
    // Each step runs even when the one before failed.
    // The driver goes first, so it never sends input without the app.
    let programs = processes::stop_started_from(&driver.programs(), limits.signal);
    let app = processes::stop_started_from(&settings.app, limits.signal);
    clean(session, settings, limits).and(app).and(programs)
}

/// Lets the app's script stop its servers and delete what it left outside the session folder.
pub fn clean(session: &Session, settings: &Settings, limits: &Limits) -> Result<()> {
    let mut script = settings.script(&settings.scripts.clean)?;
    script.env(FOLDER_VARIABLE, &session.folder);
    let log = session.log("scripts.log")?;
    let mut child = processes::spawn(&mut script, log.try_clone()?, log)?;
    let status = processes::wait(&mut child, limits.clean, &|| ())?;
    if status.is_none() {
        processes::stop_group(&mut child, limits.signal)?;
    }
    match status {
        Some(status) if status.success() => Ok(()),
        _ => Err(Failure::Failed(format!(
            "The app's clean script failed, see {}",
            session.file("scripts.log").display()
        ))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_session_is_over_when_either_clock_says_so() {
        let hold = Duration::from_secs(480);
        let early = Duration::from_secs(479);
        assert!(!time_is_up(early, hold, 999.0, 1000.0));
        assert!(time_is_up(hold, hold, 999.0, 1000.0));
        assert!(time_is_up(early, hold, 1000.0, 1000.0));
    }
}
