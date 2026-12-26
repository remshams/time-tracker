//! The process that owns a session. It waits for the screen, holds it while the app runs, and stops the app, the driver
//! and what the app's scripts started before it lets go.

use std::os::unix::process::parent_id;
use std::path::Path;
use std::process::Child;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use jiff::ZonedDateTime;
use serde_json::json;

use crate::machine::Machine;
use crate::session::{KILLED, LAUNCHED, Options, Phase, Prepared, Session, State, now};
use crate::settings::{Driver, FOLDER_VARIABLE, Settings};
use crate::turn::{Places, Turn, UNTIL_VARIABLE, Waiting, time_to_start};
use crate::{Failure, Limits, Result, processes};

const POLL: Duration = Duration::from_millis(50);
const DRIVER_DELAY: f64 = 5.0;

struct Supervisor<'a> {
    session: &'a Session,
    settings: Settings,
    driver: Driver,
    options: Options,
    machine: &'a Machine,
    limits: &'a Limits,
    /// A signal asked this process to stop.
    signalled: Arc<AtomicBool>,
    /// The `start` command. The session makes no sense when somebody stops it before the app runs.
    starter: u32,
}

/// Runs the whole session in this process.
pub fn supervise(
    session: &Session,
    places: &Places,
    machine: &Machine,
    limits: &Limits,
) -> Result<()> {
    // The session outlives the shell that started it.
    let _ = rustix::process::setsid();
    let mut state = State {
        supervisor: std::process::id(),
        ..State::default()
    };
    session.save(&state)?;
    let result = Supervisor::new(session, machine, limits)
        .and_then(|supervisor| supervisor.run(places, &mut state));
    state.reason = match result {
        Ok(reason) => reason,
        Err(failure) => failure.text().into(),
    };
    state.phase = Phase::Ended;
    session.save(&state)
}

impl<'a> Supervisor<'a> {
    fn new(session: &'a Session, machine: &'a Machine, limits: &'a Limits) -> Result<Self> {
        let signalled = Arc::new(AtomicBool::new(false));
        for signal in [
            signal_hook::consts::SIGTERM,
            signal_hook::consts::SIGINT,
            signal_hook::consts::SIGHUP,
        ] {
            signal_hook::flag::register(signal, Arc::clone(&signalled))?;
        }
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
            starter: parent_id(),
        })
    }

    /// Returns why the session is over.
    fn run(&self, places: &Places, state: &mut State) -> Result<String> {
        let asked = Instant::now();
        let until = std::env::var(UNTIL_VARIABLE).ok();
        let mut patience = Duration::try_from_secs_f64(self.options.wait).unwrap_or_default();
        let time_to_start = || {
            time_to_start(
                &ZonedDateTime::now(),
                until.as_deref(),
                self.machine,
                self.limits,
            )
        };
        if let Some(left) = time_to_start()? {
            patience = patience.min(left);
        }
        let owner = format!(
            "Exploratory session {:?} of {}",
            self.session.name,
            self.settings.path.display()
        );
        let turn = Turn::take(places, self.limits.lock_poll, patience, &owner, self)?;
        let started = Instant::now();
        // The wait can end late, for example when the computer slept.
        let left = time_to_start()?;
        // Without a limit, the session can't outlast the end time either.
        let hold = self.machine.screen.max_session().or(left);
        state.phase = Phase::Starting;
        state.reason.clear();
        state.waited = asked.elapsed().as_secs_f64().round();
        state.ends_at = hold.map(|hold| now() + hold.as_secs_f64());
        self.session.save(state)?;
        self.sweep();
        let reason = self.hold(&turn, started, hold, state);
        state.held = (started.elapsed().as_secs_f64() * 10.0).round() / 10.0;
        reason
    }

    /// Runs the app until the session is over. Nothing of it runs any more afterwards.
    fn hold(
        &self,
        turn: &Turn,
        started: Instant,
        hold: Option<Duration>,
        state: &mut State,
    ) -> Result<String> {
        let mut children = Children::default();
        let reason = self
            .serve(turn, started, hold, state, &mut children)
            .unwrap_or_else(|failure| failure.text().into());
        // The driver quits the app when it sees this.
        let asked = self.session.request_end(&reason);
        self.clean_up(turn, &mut children)?;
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
    fn serve(
        &self,
        turn: &Turn,
        started: Instant,
        hold: Option<Duration>,
        state: &mut State,
        children: &mut Children,
    ) -> Result<String> {
        self.start_children(state.ends_at, children)?;
        loop {
            turn.still_held();
            if let Some(reason) = self.stop() {
                return Ok(reason);
            }
            if let (Some(hold), Some(ends_at)) = (hold, state.ends_at)
                && time_is_up(started.elapsed(), hold, now(), ends_at)
            {
                return Ok(format!(
                    "it held the screen for {} seconds",
                    hold.as_secs_f64()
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
                } else if started.elapsed() >= self.settings.launch.prepare {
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
    fn sweep(&self) {
        let sessions = self.session.folder.parent().unwrap_or(Path::new("/"));
        for session in Session::all(sessions) {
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
            (!launched && parent_id() != self.starter)
                .then(|| "`start` was stopped before the app ran".into())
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
