//! A turn on the screen, which every project on this computer shares.

use std::fs::{File, OpenOptions, TryLockError};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime};

use jiff::{ToSpan, ZonedDateTime};

use crate::machine::Machine;
use crate::{Failure, Limits, Result};

/// No session starts that could still hold the screen after this time, such as 04:00.
const UNTIL_VARIABLE: &str = "UI_EXPLORER_UNTIL";
/// How many bytes of a lock file a message repeats.
const LONGEST_OWNER: u64 = 500;

/// What the time limit and the end time leave to a turn. None is no limit.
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
    /// How long the tool stays off the screen between two turns.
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

    /// The session that is first in the queue, and who has the screen while that one waits for it too.
    fn ahead(&self) -> String {
        let first = owner_of(&self.queue);
        let on_screen = self.screen.as_deref().map(owner_of).unwrap_or_default();
        if on_screen.is_empty() || on_screen == first {
            return first;
        }
        format!("{first}. The lock of the screen names: {on_screen}")
            .trim_start_matches(['.', ' '])
            .into()
    }
}

/// Who wrote their name into the lock file, in one line. Other programs write it too, so it can hold anything. Empty
/// when it names nobody.
fn owner_of(path: &Path) -> String {
    let mut text = Vec::new();
    // Without a name, the session waits all the same.
    let _ = File::open(path).and_then(|file| file.take(LONGEST_OWNER).read_to_end(&mut text));
    String::from_utf8_lossy(&text)
        .replace(char::is_control, " ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// What a waiting session tells and asks its surroundings.
pub trait Waiting {
    fn report(&self, text: &str);
    /// Why the session should stop waiting, if it should.
    fn stop(&self) -> Option<String>;
}

/// What a session says while it waits: at the start, when the cause changes, and once in a while how long it has waited.
pub struct News<'a> {
    waiting: &'a dyn Waiting,
    /// How long it stays silent while nothing changes.
    silence: Duration,
    began: Instant,
    last: Option<Told>,
}

struct Told {
    reason: String,
    cause: String,
    at: Instant,
}

impl<'a> News<'a> {
    pub fn new(waiting: &'a dyn Waiting, silence: Duration) -> Self {
        Self {
            waiting,
            silence,
            began: Instant::now(),
            last: None,
        }
    }

    /// The cause is empty when nobody knows it. That alone is no news, because a lock file is empty for a moment
    /// whenever its owner changes.
    pub fn tell(&mut self, reason: &str, cause: &str) {
        let is_old = self.last.as_ref().is_some_and(|last| {
            last.reason == reason
                && (cause.is_empty() || last.cause == cause)
                && last.at.elapsed() < self.silence
        });
        if is_old {
            return;
        }
        let so_far = match self.began.elapsed().as_secs() / 60 {
            0 => String::new(),
            1 => ", 1 minute so far".into(),
            minutes => format!(", {minutes} minutes so far"),
        };
        let text = format!("{reason}{so_far}. {cause}");
        self.waiting.report(text.trim_end_matches([' ', '.']));
        self.last = Some(Told {
            reason: reason.into(),
            cause: cause.into(),
            at: Instant::now(),
        });
    }

    /// An error when the session should stop waiting.
    pub fn sleep(&self, duration: Duration) -> Result<()> {
        sleep(duration, self.waiting)
    }
}

/// The screen is taken until this value goes away.
#[derive(Debug)]
pub struct Turn {
    /// In the order in which the session took them.
    locks: Vec<File>,
    held: PathBuf,
}

impl Turn {
    /// Sessions of this tool queue behind each other first, and leave the screen to other jobs between two turns.
    pub fn take(
        places: &Places,
        poll: Duration,
        deadline: Instant,
        owner: &str,
        news: &mut News,
    ) -> Result<Self> {
        let mut locks = vec![lock(
            &places.queue,
            owner,
            "waiting for another exploratory session",
            &|| places.ahead(),
            deadline,
            poll.min(Duration::from_secs(1)),
            news,
        )?];
        let pause = pause(&places.held, SystemTime::now(), places.pause);
        if !pause.is_zero() {
            news.waiting.report(&format!(
                "leaving the screen to others for {} seconds",
                pause.as_secs_f64().ceil()
            ));
            news.sleep(pause)?;
        }
        if let Some(screen) = &places.screen {
            let reason = "waiting for the screen";
            let taken_by = || owner_of(screen);
            locks.push(lock(
                screen, owner, reason, &taken_by, deadline, poll, news,
            )?);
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

/// Locks the file and writes the owner into it. Tells `reason` and who has the lock only when somebody else has it.
fn lock(
    path: &Path,
    owner: &str,
    reason: &str,
    taken_by: &dyn Fn() -> String,
    deadline: Instant,
    poll: Duration,
    news: &mut News,
) -> Result<File> {
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder)?;
    }
    let mut file = open(path)?;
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
        let taken_by = taken_by();
        news.tell(reason, &taken_by);
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(Failure::Over(
                format!("The screen is still taken. {taken_by}")
                    .trim()
                    .into(),
            ));
        }
        news.sleep(poll.min(left))?;
    }
}

/// What is left of the break after the last turn.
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
        take_telling(places, patience, &Fake::default())
    }

    fn take_telling(places: &Places, patience: u64, fake: &Fake) -> Result<Turn> {
        let deadline = Instant::now() + Duration::from_millis(patience);
        let mut news = News::new(fake, Duration::from_secs(300));
        Turn::take(places, POLL, deadline, "notes", &mut news)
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
        let take = |patience| take_telling(&places, patience, &fake);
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
        take_telling(&places, 0, &fake).unwrap();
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
        let places = shared(home.path(), Duration::from_millis(300));
        let turn = take_telling(&places, 0, &fake).unwrap();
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
        let places = shared(home.path(), Duration::from_millis(300));
        let result = take_telling(&places, 5000, &fake);
        assert_eq!(result.unwrap_err(), Failure::Over("you ended it".into()));
        let own = std::process::id();
        // The first session has the screen too, so its name appears only once.
        assert_eq!(
            *fake.reports.borrow(),
            [format!(
                "waiting for another exploratory session. notes, process {own}"
            )]
        );
        drop(first);
    }

    #[test]
    fn a_session_in_the_queue_also_names_who_has_the_screen() {
        let home = tempfile::tempdir().unwrap();
        let places = shared(home.path(), Duration::ZERO);
        std::fs::create_dir_all(home.path().join("shared")).unwrap();
        std::fs::create_dir_all(&places.apps).unwrap();
        std::fs::write(&places.queue, "first\n").unwrap();
        std::fs::write(places.screen.as_ref().unwrap(), "other tests\n").unwrap();
        assert_eq!(
            places.ahead(),
            "first. The lock of the screen names: other tests"
        );
        std::fs::write(&places.queue, "").unwrap();
        assert_eq!(places.ahead(), "The lock of the screen names: other tests");
    }

    #[test]
    fn a_lock_file_can_hold_anything() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("lock");
        assert_eq!(owner_of(&path), "");
        for (content, owner) in [
            (&b""[..], ""),
            (b"\0\0\n \n", ""),
            (b" one\n\ttwo\x1b[2J\n", "one two [2J"),
            (b"caf\xe9", "caf\u{fffd}"),
        ] {
            std::fs::write(&path, content).unwrap();
            assert_eq!(owner_of(&path), owner, "{content:?}");
        }
        std::fs::write(&path, "x".repeat(100_000)).unwrap();
        assert_eq!(owner_of(&path).len(), 500);
    }

    #[test]
    fn a_long_wait_tells_a_new_cause_at_once_and_the_time_once_in_a_while() {
        let fake = Fake::default();
        let mut news = News::new(&fake, Duration::from_secs(300));
        let told = |news: &mut News, cause: &str| {
            news.tell("waiting", cause);
            std::mem::take(&mut *fake.reports.borrow_mut())
        };
        assert_eq!(told(&mut news, "A"), ["waiting. A"]);
        assert!(told(&mut news, "A").is_empty());
        assert!(told(&mut news, "").is_empty());
        assert_eq!(told(&mut news, "B"), ["waiting. B"]);
        let minute = Duration::from_secs(60);
        news.began -= minute;
        assert_eq!(told(&mut news, "C"), ["waiting, 1 minute so far. C"]);
        news.began -= 4 * minute;
        news.last.as_mut().unwrap().at -= 4 * minute;
        assert!(told(&mut news, "C").is_empty());
        news.last.as_mut().unwrap().at -= minute;
        assert_eq!(told(&mut news, "C"), ["waiting, 5 minutes so far. C"]);
        assert!(told(&mut news, "C").is_empty());
        news.last.as_mut().unwrap().at -= 5 * minute;
        assert_eq!(told(&mut news, ""), ["waiting, 5 minutes so far"]);
    }
}
