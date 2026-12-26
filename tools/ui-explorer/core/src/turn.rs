//! One session's turn on the screen, which every project on this computer shares.

use std::fs::{File, OpenOptions, TryLockError};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use jiff::{ToSpan, ZonedDateTime};

use crate::machine::Machine;
use crate::{Failure, Limits, Result};

/// No session starts that could still hold the screen after this time, such as 04:00.
const UNTIL_VARIABLE: &str = "UI_EXPLORER_UNTIL";

/// What the session limit and the end time leave to a session. None is no limit.
#[derive(Debug, PartialEq, Eq)]
pub struct Time {
    /// How long it may still wait for the screen.
    pub to_wait: Option<Duration>,
    /// How long it may last if it gets the screen now, without the cleanup.
    pub to_run: Option<Duration>,
}

impl Time {
    /// An error when it is too late for a session.
    pub fn left(machine: &Machine, limits: &Limits) -> Result<Self> {
        let longest = machine.screen.max_session;
        let until = std::env::var(UNTIL_VARIABLE).ok();
        Self::before(&ZonedDateTime::now(), until.as_deref(), longest, limits)
    }

    fn before(
        now: &ZonedDateTime,
        until: Option<&str>,
        longest: Option<Duration>,
        limits: &Limits,
    ) -> Result<Self> {
        let needed = longest.unwrap_or_default() + limits.cleanup;
        let to_wait = time_until(now, until, needed)?;
        Ok(Self {
            to_wait,
            // A session without a limit still has to end in time.
            to_run: longest.or(to_wait),
        })
    }
}

/// The time until the end time minus what a session needs. None when there is no end time.
fn time_until(
    now: &ZonedDateTime,
    until: Option<&str>,
    needed: Duration,
) -> Result<Option<Duration>> {
    let Some(text) = until.filter(|text| !text.is_empty()) else {
        return Ok(None);
    };
    let clock = jiff::civil::Time::strptime("%H:%M", text).map_err(|_| {
        Failure::Usage(format!(
            "{UNTIL_VARIABLE} must be a time such as 04:00, not {text:?}."
        ))
    })?;
    let seconds =
        |moment: &ZonedDateTime| moment.timestamp().as_second() - now.timestamp().as_second();
    let mut moments = Vec::new();
    for days in -1..=1 {
        let day = now.date().checked_add(days.days()).map_err(out_of_range)?;
        moments.push(seconds(
            &day.to_datetime(clock)
                .to_zoned_datetime(now.time_zone().clone())
                .map_err(out_of_range)?,
        ));
    }
    // The nearest one, so at 04:10 it is over and at 23:00 it is ahead.
    let end = moments
        .into_iter()
        .min_by_key(|seconds| seconds.abs())
        .unwrap_or_default();
    let left = u64::try_from(end)
        .map(Duration::from_secs)
        .unwrap_or_default()
        .saturating_sub(needed);
    if left.is_zero() {
        return Err(Failure::Over(format!(
            "No session starts now, because it could keep the screen after {text} ({UNTIL_VARIABLE})."
        )));
    }
    Ok(Some(left))
}

fn out_of_range(error: jiff::Error) -> Failure {
    Failure::Failed(error.to_string())
}

/// Where every checkout keeps the sessions of its apps.
pub fn tool_folder(home: &Path) -> PathBuf {
    home.join(".cache/ui-explorer")
}

/// How sessions of every checkout and app share the screen.
pub struct Places {
    /// Holds a folder for each app, with its sessions.
    pub apps: PathBuf,
    /// Sessions of this tool queue here first.
    queue: PathBuf,
    /// Its modification time is the last sign of a session on the screen.
    held: PathBuf,
    /// Other programs on this computer lock this file with `flock`.
    screen: Option<PathBuf>,
    /// How long the tool stays off the screen between two sessions.
    pause: Duration,
}

impl Places {
    pub fn new(home: &Path, machine: &Machine) -> Self {
        let folder = tool_folder(home);
        Self {
            queue: folder.join("queue.lock"),
            held: folder.join("last-held"),
            screen: machine.screen.lock.clone(),
            pause: machine.screen.pause,
            apps: folder,
        }
    }
}

/// What a waiting session tells and asks its surroundings.
pub trait Waiting {
    fn report(&self, text: &str);
    /// Why the session should stop waiting, if it should.
    fn stop(&self) -> Option<String>;
}

/// The screen is taken until this value goes away.
#[derive(Debug)]
pub struct Turn {
    /// In the order in which the session took them.
    locks: Vec<File>,
    held: PathBuf,
}

impl Turn {
    /// Sessions of this tool queue behind each other first, and leave the screen to other jobs between two of them.
    pub fn take(
        places: &Places,
        poll: Duration,
        patience: Duration,
        owner: &str,
        waiting: &dyn Waiting,
    ) -> Result<Self> {
        let deadline = Instant::now() + patience;
        let mut locks = vec![lock(
            &places.queue,
            owner,
            "waiting for another exploratory session",
            deadline,
            poll.min(Duration::from_secs(1)),
            waiting,
        )?];
        let pause = pause(&places.held, SystemTime::now(), places.pause);
        if !pause.is_zero() {
            waiting.report(&format!(
                "leaving the screen to others for {} seconds",
                pause.as_secs_f64().ceil()
            ));
            sleep(pause, waiting)?;
        }
        if let Some(screen) = &places.screen {
            let reason = "waiting for the screen";
            locks.push(lock(screen, owner, reason, deadline, poll, waiting)?);
        }
        let turn = Self {
            locks,
            held: places.held.clone(),
        };
        turn.still_held();
        Ok(turn)
    }

    /// Notes that the session still has the screen, so the pause counts from here even after somebody killed it.
    pub fn still_held(&self) {
        // A missing note only shortens the pause, which is no reason to end a session.
        let _ = open(&self.held).and_then(|file| file.set_modified(SystemTime::now()));
    }
}

impl Drop for Turn {
    fn drop(&mut self) {
        self.still_held();
        for file in self.locks.iter().rev() {
            let _ = file.set_len(0);
            // Closing the file would leave the lock to a child process that is just starting and has a copy of it.
            let _ = file.unlock();
        }
    }
}

fn open(path: &Path) -> std::io::Result<File> {
    OpenOptions::new()
        .read(true)
        .append(true)
        .create(true)
        .open(path)
}

/// Locks the file and writes the owner into it. Reports `reason` only when somebody else has the lock.
fn lock(
    path: &Path,
    owner: &str,
    reason: &str,
    deadline: Instant,
    poll: Duration,
    waiting: &dyn Waiting,
) -> Result<File> {
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder)?;
    }
    let mut file = open(path)?;
    let mut reported = false;
    loop {
        match file.try_lock() {
            Ok(()) => {
                file.set_len(0)?;
                writeln!(file, "{owner}, process {}", std::process::id())?;
                return Ok(file);
            }
            Err(TryLockError::Error(error)) => return Err(error.into()),
            Err(TryLockError::WouldBlock) => {}
        }
        if !reported {
            waiting.report(reason);
            reported = true;
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            let mut owner = String::new();
            file.seek(SeekFrom::Start(0))?;
            file.read_to_string(&mut owner)?;
            return Err(Failure::Over(
                format!("The screen is still taken. {}", owner.trim())
                    .trim()
                    .into(),
            ));
        }
        sleep(poll.min(left), waiting)?;
    }
}

/// What is left of the break after the last session.
fn pause(held: &Path, now: SystemTime, whole: Duration) -> Duration {
    let Ok(last) = held.metadata().and_then(|metadata| metadata.modified()) else {
        return Duration::ZERO;
    };
    // A clock that was set back must not make the pause longer.
    whole.saturating_sub(now.duration_since(last).unwrap_or_default())
}

fn sleep(duration: Duration, waiting: &dyn Waiting) -> Result<()> {
    let deadline = Instant::now() + duration;
    loop {
        if let Some(reason) = waiting.stop() {
            return Err(Failure::Over(reason));
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Ok(());
        }
        std::thread::sleep(left.min(Duration::from_millis(100)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::{Cell, RefCell};

    #[derive(Default)]
    struct Fake {
        reports: RefCell<Vec<String>>,
        stop: Option<String>,
        /// Another program that asks for this lock whenever the session waits.
        rival: Option<File>,
        rival_had_a_turn: Cell<bool>,
    }

    impl Waiting for Fake {
        fn report(&self, text: &str) {
            self.reports.borrow_mut().push(text.into());
        }

        fn stop(&self) -> Option<String> {
            if let Some(rival) = &self.rival
                && rival.try_lock().is_ok()
            {
                self.rival_had_a_turn.set(true);
                rival.unlock().unwrap();
            }
            self.stop.clone()
        }
    }

    const POLL: Duration = Duration::from_millis(20);

    /// A computer whose screen others use too.
    fn shared(home: &Path, pause: Duration) -> Places {
        Places {
            screen: Some(home.join("shared/screen.lock")),
            pause,
            ..Places::new(home, &Machine::default())
        }
    }

    fn take_from(places: &Places, patience: u64) -> Result<Turn> {
        let patience = Duration::from_millis(patience);
        Turn::take(places, POLL, patience, "notes", &Fake::default())
    }

    fn take(home: &Path, patience: u64) -> Result<Turn> {
        take_from(&shared(home, Duration::from_millis(300)), patience)
    }

    fn before(now: &ZonedDateTime, until: Option<&str>, longest: Option<u64>) -> Result<Time> {
        Time::before(now, until, longest.map(Duration::from_secs), &Limits::FIXED)
    }

    fn seconds(now: &str, until: &str) -> Option<u64> {
        let now: ZonedDateTime = now.parse().unwrap();
        before(&now, Some(until), Some(480))
            .ok()
            .map(|left| left.to_wait.unwrap().as_secs())
    }

    #[test]
    fn the_evening_before_has_time_and_the_morning_after_has_none() {
        assert_eq!(
            seconds("2026-12-23T23:00[Europe/Berlin]", "04:00"),
            Some(5 * 3600 - 540)
        );
        assert_eq!(seconds("2026-12-24T04:10[Europe/Berlin]", "04:00"), None);
        assert_eq!(seconds("2026-12-24T00:10[Europe/Berlin]", "23:50"), None);
    }

    #[test]
    fn a_session_that_could_keep_the_screen_past_the_end_does_not_start() {
        assert_eq!(
            seconds("2026-12-24T03:50:59[Europe/Berlin]", "04:00"),
            Some(1)
        );
        assert_eq!(seconds("2026-12-24T03:51[Europe/Berlin]", "04:00"), None);
    }

    #[test]
    fn a_night_in_which_the_clock_changes_counts_the_real_hours() {
        assert_eq!(
            seconds("2026-10-24T23:00[Europe/Berlin]", "04:00"),
            Some(6 * 3600 - 540)
        );
    }

    #[test]
    fn without_a_session_limit_a_session_may_last_until_its_cleanup() {
        let left = |now: &str| before(&now.parse().unwrap(), Some("04:00"), None);
        let rest = Some(Duration::from_secs(480));
        assert_eq!(
            left("2026-12-24T03:51[Europe/Berlin]"),
            Ok(Time {
                to_wait: rest,
                to_run: rest
            })
        );
        assert!(left("2026-12-24T03:59[Europe/Berlin]").is_err());
    }

    #[test]
    fn without_an_end_time_only_the_session_limit_counts() {
        for until in [None, Some("")] {
            for longest in [None, Some(480)] {
                assert_eq!(
                    before(&ZonedDateTime::now(), until, longest),
                    Ok(Time {
                        to_wait: None,
                        to_run: longest.map(Duration::from_secs)
                    })
                );
            }
        }
    }

    #[test]
    fn text_that_is_no_time_is_refused() {
        let result = before(&ZonedDateTime::now(), Some("four"), None);
        assert!(matches!(result, Err(Failure::Usage(_))));
    }

    #[test]
    fn a_turn_locks_the_file_of_the_other_projects_and_says_who_has_it() {
        let home = tempfile::tempdir().unwrap();
        let screen = home.path().join("shared/screen.lock");
        let turn = take(home.path(), 0).unwrap();
        let other = open(&screen).unwrap();
        assert!(matches!(other.try_lock(), Err(TryLockError::WouldBlock)));
        assert_eq!(
            std::fs::read_to_string(&screen).unwrap(),
            format!("notes, process {}\n", std::process::id())
        );
        drop(turn);
        other.try_lock().unwrap();
        assert_eq!(std::fs::read_to_string(&screen).unwrap(), "");
    }

    #[test]
    fn a_screen_that_stays_taken_ends_the_wait_and_names_its_owner() {
        let home = tempfile::tempdir().unwrap();
        let places = shared(home.path(), Duration::ZERO);
        let screen = places.screen.as_ref().unwrap();
        std::fs::create_dir_all(screen.parent().unwrap()).unwrap();
        std::fs::write(screen, "other tests\n").unwrap();
        let other = open(screen).unwrap();
        other.lock().unwrap();
        let began = Instant::now();
        let Err(Failure::Over(text)) = take(home.path(), 100) else {
            panic!("took a taken screen")
        };
        assert!(
            text.contains("still taken") && text.contains("other tests"),
            "{text}"
        );
        assert!(began.elapsed() >= Duration::from_millis(100));
        // It never had the screen, so the next session needs no pause.
        assert!(!places.held.exists());
        assert_eq!(std::fs::read_to_string(screen).unwrap(), "other tests\n");
    }

    #[test]
    fn a_session_says_what_it_waits_for_only_when_it_waits() {
        let home = tempfile::tempdir().unwrap();
        let places = shared(home.path(), Duration::from_millis(300));
        let fake = Fake::default();
        let take = |patience| {
            let patience = Duration::from_millis(patience);
            Turn::take(&places, POLL, patience, "notes", &fake)
        };
        drop(take(0).unwrap());
        assert!(fake.reports.borrow().is_empty());
        std::fs::remove_file(&places.held).unwrap();
        let other = open(places.screen.as_ref().unwrap()).unwrap();
        other.lock().unwrap();
        assert!(take(100).is_err());
        assert_eq!(*fake.reports.borrow(), ["waiting for the screen"]);
    }

    #[test]
    fn a_second_session_does_not_start_while_one_has_its_turn() {
        let home = tempfile::tempdir().unwrap();
        let first = take(home.path(), 0).unwrap();
        let Err(Failure::Over(text)) = take(home.path(), 50) else {
            panic!("took a taken screen")
        };
        assert!(text.contains("notes, process"), "{text}");
        drop(first);
    }

    #[test]
    fn on_a_computer_with_default_limits_sessions_take_turns_without_a_break() {
        let home = tempfile::tempdir().unwrap();
        let places = Places::new(home.path(), &Machine::default());
        let first = take_from(&places, 0).unwrap();
        assert!(take_from(&places, 50).is_err());
        drop(first);
        let fake = Fake::default();
        Turn::take(&places, POLL, Duration::ZERO, "notes", &fake).unwrap();
        assert!(fake.reports.borrow().is_empty());
    }

    #[test]
    fn others_get_the_screen_in_the_break_before_the_next_session() {
        let home = tempfile::tempdir().unwrap();
        drop(take(home.path(), 0).unwrap());
        let began = Instant::now();
        let fake = Fake {
            rival: Some(open(&home.path().join("shared/screen.lock")).unwrap()),
            ..Fake::default()
        };
        let turn = Turn::take(
            &shared(home.path(), Duration::from_millis(300)),
            POLL,
            Duration::ZERO,
            "notes",
            &fake,
        )
        .unwrap();
        assert!(began.elapsed() >= Duration::from_millis(250));
        assert!(fake.reports.borrow()[0].starts_with("leaving the screen to others"));
        assert!(fake.rival_had_a_turn.get());
        drop(turn);
    }

    #[test]
    fn the_pause_counts_from_the_last_sign_of_a_session() {
        let folder = tempfile::tempdir().unwrap();
        let held = folder.path().join("held");
        let gap = Duration::from_secs(60);
        let now = SystemTime::now();
        assert_eq!(pause(&held, now, gap), Duration::ZERO);
        let left = |last: SystemTime| {
            open(&held).unwrap().set_modified(last).unwrap();
            pause(&held, now, gap).as_secs_f64().round()
        };
        assert_eq!(left(now - Duration::from_secs(45)), 15.0);
        assert_eq!(left(now - Duration::from_secs(61)), 0.0);
        assert_eq!(left(now + Duration::from_secs(3600)), 60.0);
    }

    #[test]
    fn a_session_that_nobody_wants_any_more_stops_waiting() {
        let home = tempfile::tempdir().unwrap();
        let first = take(home.path(), 0).unwrap();
        let fake = Fake {
            stop: Some("you ended it".into()),
            ..Fake::default()
        };
        let result = Turn::take(
            &shared(home.path(), Duration::from_millis(300)),
            POLL,
            Duration::from_secs(5),
            "notes",
            &fake,
        );
        assert_eq!(result.unwrap_err(), Failure::Over("you ended it".into()));
        assert_eq!(
            *fake.reports.borrow(),
            ["waiting for another exploratory session"]
        );
        drop(first);
    }
}
