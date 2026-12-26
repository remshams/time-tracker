//! One session's turn on the screen, which every project on this computer shares.

use std::fs::{File, OpenOptions, TryLockError};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use jiff::civil::Time;
use jiff::{ToSpan, ZonedDateTime};

use crate::{Failure, Limits, Result};

/// No session starts that could still hold the screen after this time, such as 04:00.
pub const UNTIL_VARIABLE: &str = "UI_EXPLORER_UNTIL";

/// How long a session may still wait for the screen and let go of it before the end time. None is no limit.
pub fn time_to_start(
    now: &ZonedDateTime,
    until: Option<&str>,
    limits: &Limits,
) -> Result<Option<Duration>> {
    let Some(text) = until.filter(|text| !text.is_empty()) else {
        return Ok(None);
    };
    let clock = Time::strptime("%H:%M", text).map_err(|_| {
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
        .saturating_sub(limits.release);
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

/// The files that sessions of every checkout and app share.
pub struct Places {
    /// The UI tests of every project on this computer lock this file with `flock`.
    screen: PathBuf,
    /// Sessions of this tool queue here first.
    queue: PathBuf,
    /// Its modification time is the last sign of a session on the screen.
    held: PathBuf,
}

impl Places {
    pub fn new(home: &Path) -> Self {
        let folder = home.join("Library/Caches/agent-screen");
        Self {
            screen: folder.join("screen.lock"),
            queue: folder.join("ui-explorer-queue.lock"),
            held: folder.join("ui-explorer-last-held"),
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
    screen: File,
    held: PathBuf,
    queue: File,
}

impl Turn {
    /// Sessions of this tool queue behind each other first, and leave the screen to other jobs for a minute between two
    /// of them.
    pub fn take(
        places: &Places,
        limits: &Limits,
        patience: Duration,
        owner: &str,
        waiting: &dyn Waiting,
    ) -> Result<Self> {
        let deadline = Instant::now() + patience;
        if let Some(folder) = places.queue.parent() {
            std::fs::create_dir_all(folder)?;
        }
        let queue = lock(
            &places.queue,
            "waiting for another exploratory session",
            deadline,
            limits.lock_poll.min(Duration::from_secs(1)),
            waiting,
        )?;
        let pause = pause(&places.held, SystemTime::now(), limits.gap);
        if !pause.is_zero() {
            waiting.report(&format!(
                "leaving the screen to others for {} seconds",
                pause.as_secs_f64().ceil()
            ));
            sleep(pause, waiting)?;
        }
        let mut screen = lock(
            &places.screen,
            "waiting for the screen",
            deadline,
            limits.lock_poll,
            waiting,
        )?;
        screen.set_len(0)?;
        writeln!(screen, "{owner}, process {}", std::process::id())?;
        let turn = Self {
            screen,
            held: places.held.clone(),
            queue,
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
        let _ = self.screen.set_len(0);
        // Closing the files would leave the locks to a child process that is just starting and has copies of them.
        let _ = self.screen.unlock();
        let _ = self.queue.unlock();
    }
}

fn open(path: &Path) -> std::io::Result<File> {
    OpenOptions::new()
        .read(true)
        .append(true)
        .create(true)
        .open(path)
}

/// Reports `reason` only when somebody else has the lock.
fn lock(
    path: &Path,
    reason: &str,
    deadline: Instant,
    poll: Duration,
    waiting: &dyn Waiting,
) -> Result<File> {
    let mut file = open(path)?;
    let mut reported = false;
    loop {
        match file.try_lock() {
            Ok(()) => return Ok(file),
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

/// What is left of the minute after the last session.
fn pause(held: &Path, now: SystemTime, gap: Duration) -> Duration {
    let Ok(last) = held.metadata().and_then(|metadata| metadata.modified()) else {
        return Duration::ZERO;
    };
    // A clock that was set back must not make the pause longer.
    gap.saturating_sub(now.duration_since(last).unwrap_or_default())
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
    use std::cell::RefCell;

    #[derive(Default)]
    struct Fake {
        reports: RefCell<Vec<String>>,
        stop: Option<String>,
    }

    impl Waiting for Fake {
        fn report(&self, text: &str) {
            self.reports.borrow_mut().push(text.into());
        }

        fn stop(&self) -> Option<String> {
            self.stop.clone()
        }
    }

    fn limits() -> Limits {
        Limits {
            gap: Duration::from_millis(300),
            lock_poll: Duration::from_millis(20),
            ..Limits::FIXED
        }
    }

    fn take(home: &Path, patience: u64) -> Result<Turn> {
        Turn::take(
            &Places::new(home),
            &limits(),
            Duration::from_millis(patience),
            "notes",
            &Fake::default(),
        )
    }

    fn seconds(now: &str, until: &str) -> Option<u64> {
        let now: ZonedDateTime = now.parse().unwrap();
        time_to_start(&now, Some(until), &Limits::FIXED)
            .ok()
            .map(|left| left.unwrap().as_secs())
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
    fn without_an_end_time_a_session_may_always_start() {
        assert_eq!(
            time_to_start(&ZonedDateTime::now(), None, &Limits::FIXED),
            Ok(None)
        );
        assert_eq!(
            time_to_start(&ZonedDateTime::now(), Some(""), &Limits::FIXED),
            Ok(None)
        );
    }

    #[test]
    fn text_that_is_no_time_is_refused() {
        assert!(matches!(
            time_to_start(&ZonedDateTime::now(), Some("four"), &Limits::FIXED),
            Err(Failure::Usage(_))
        ));
    }

    #[test]
    fn a_turn_locks_the_file_of_the_other_projects_and_says_who_has_it() {
        let home = tempfile::tempdir().unwrap();
        let screen = home.path().join("Library/Caches/agent-screen/screen.lock");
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
        let places = Places::new(home.path());
        std::fs::create_dir_all(places.screen.parent().unwrap()).unwrap();
        std::fs::write(&places.screen, "other tests\n").unwrap();
        let other = open(&places.screen).unwrap();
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
        assert_eq!(
            std::fs::read_to_string(&places.screen).unwrap(),
            "other tests\n"
        );
    }

    #[test]
    fn a_session_says_what_it_waits_for_only_when_it_waits() {
        let home = tempfile::tempdir().unwrap();
        let places = Places::new(home.path());
        let fake = Fake::default();
        let take = |patience| {
            let patience = Duration::from_millis(patience);
            Turn::take(&places, &limits(), patience, "notes", &fake)
        };
        drop(take(0).unwrap());
        assert!(fake.reports.borrow().is_empty());
        std::fs::remove_file(&places.held).unwrap();
        let other = open(&places.screen).unwrap();
        other.lock().unwrap();
        assert!(take(100).is_err());
        assert_eq!(*fake.reports.borrow(), ["waiting for the screen"]);
    }

    #[test]
    fn a_second_session_does_not_start_while_one_has_its_turn() {
        let home = tempfile::tempdir().unwrap();
        let first = take(home.path(), 0).unwrap();
        assert!(matches!(take(home.path(), 50), Err(Failure::Over(_))));
        drop(first);
    }

    #[test]
    fn the_next_session_pauses_before_it_takes_the_screen() {
        let home = tempfile::tempdir().unwrap();
        drop(take(home.path(), 0).unwrap());
        let began = Instant::now();
        let fake = Fake::default();
        let turn = Turn::take(
            &Places::new(home.path()),
            &limits(),
            Duration::ZERO,
            "notes",
            &fake,
        )
        .unwrap();
        assert!(began.elapsed() >= Duration::from_millis(250));
        assert!(fake.reports.borrow()[0].starts_with("leaving the screen to others"));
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
            &Places::new(home.path()),
            &limits(),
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
