//! Other processes: finding them, and stopping those that belong to a session.

use std::collections::BTreeMap;
use std::fs::File;
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::time::{Duration, Instant};

use rustix::process::{
    Pid, Signal, kill_process, kill_process_group, test_kill_process, test_kill_process_group,
};

use crate::limits::is_over;
use crate::{Failure, Result};

const POLL: Duration = Duration::from_millis(50);

/// The command line of every process, by process ID. It leaves out those that only wait for their parent.
pub fn commands() -> Result<BTreeMap<u32, String>> {
    let output = Command::new("ps")
        .args(["-axww", "-o", "pid=,command="])
        .stderr(Stdio::null())
        .output()?;
    Ok(parse(&String::from_utf8_lossy(&output.stdout)))
}

fn parse(output: &str) -> BTreeMap<u32, String> {
    output
        .lines()
        .filter_map(|line| line.trim().split_once(char::is_whitespace))
        .filter(|(_, command)| !command.contains("<defunct>"))
        .filter_map(|(pid, command)| Some((pid.parse().ok()?, command.trim().into())))
        .collect()
}

/// Whether the command line runs the program at `path` or one inside it, such as the one in an app bundle.
pub fn runs_from(command: &str, path: &Path) -> bool {
    command
        .strip_prefix(&*path.to_string_lossy())
        .is_some_and(|rest| rest.is_empty() || rest.starts_with(['/', ' ']))
}

/// A cheap look for a process that was checked before.
pub fn exists(pid: u32) -> bool {
    process_id(pid).is_ok_and(|pid| test_kill_process(pid).is_ok())
}

fn started_from(path: &Path) -> Result<Vec<u32>> {
    Ok(commands()?
        .into_iter()
        .filter(|(_, command)| runs_from(command, path))
        .map(|(pid, _)| pid)
        .collect())
}

/// Stops every process whose program lies at `path`. Each signal gets `patience` to work.
pub fn stop_started_from(path: &Path, patience: Duration) -> Result<()> {
    check_stoppable(path)?;
    for signal in [Signal::TERM, Signal::KILL] {
        for pid in started_from(path)? {
            // It may have quit meanwhile.
            let _ = kill_process(process_id(pid)?, signal);
        }
        if within(patience, || Ok(started_from(path)?.is_empty()))? {
            return Ok(());
        }
    }
    Ok(())
}

/// Refuses a path that a wrong setting made too wide. With an empty one, every process of the user would match.
fn check_stoppable(path: &Path) -> Result<()> {
    if path.is_relative() || std::env::current_exe()?.starts_with(path) {
        return Err(Failure::Over(format!(
            "Won't stop every program in {path:?}. Check the paths in explorer.toml and driver.toml."
        )));
    }
    Ok(())
}

/// Starts the command in a process group of its own, so `stop_group` reaches what it starts.
pub fn spawn(command: &mut Command, output: File, log: File) -> Result<Child> {
    use std::os::unix::process::CommandExt;
    command
        .stdin(Stdio::null())
        .stdout(output)
        .stderr(log)
        .process_group(0)
        .spawn()
        .map_err(|error| {
            Failure::Over(format!(
                "Can't start {}: {error}",
                command.get_program().display()
            ))
        })
}

/// Waits for the child, but no longer than `patience`. Calls `meanwhile` as long as it waits.
pub fn wait(
    child: &mut Child,
    patience: Duration,
    meanwhile: &dyn Fn(),
) -> Result<Option<ExitStatus>> {
    let deadline = Instant::now() + patience;
    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(Some(status));
        }
        if is_over(deadline) {
            return Ok(None);
        }
        meanwhile();
        std::thread::sleep(POLL);
    }
}

/// Stops the child and everything in its process group.
pub fn stop_group(child: &mut Child, patience: Duration) -> Result<()> {
    let group = process_id(child.id())?;
    for signal in [Signal::TERM, Signal::KILL] {
        let _ = kill_process_group(group, signal);
        let gone = within(patience, || {
            // The group exists as long as nobody asked for the exit status of its first process.
            child.try_wait()?;
            Ok(test_kill_process_group(group).is_err())
        })?;
        if gone {
            return Ok(());
        }
    }
    Ok(())
}

/// Whether the condition comes true in time.
fn within(patience: Duration, mut condition: impl FnMut() -> Result<bool>) -> Result<bool> {
    let deadline = Instant::now() + patience;
    while !is_over(deadline) {
        if condition()? {
            return Ok(true);
        }
        std::thread::sleep(POLL);
    }
    Ok(false)
}

fn process_id(pid: u32) -> Result<Pid> {
    i32::try_from(pid)
        .ok()
        .and_then(Pid::from_raw)
        .ok_or_else(|| Failure::Failed(format!("{pid} is no process ID.")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::process::ExitStatusExt;

    const PATIENCE: Duration = Duration::from_millis(400);

    fn shell(script: &str) -> Child {
        let folder = tempfile::tempdir().unwrap();
        let file = || File::create(folder.path().join("log")).unwrap();
        spawn(Command::new("sh").args(["-c", script]), file(), file()).unwrap()
    }

    fn wait_for(file: &Path) {
        let exists = within(Duration::from_secs(10), || Ok(file.exists()));
        assert!(exists.unwrap(), "{file:?} is missing");
    }

    #[test]
    fn the_process_list_reads_ids_and_whole_command_lines() {
        let rows = parse(
            "    1 /sbin/launchd\n  502 /Apps/My App.app/run --now\n 7 [sh] <defunct>\nnonsense\n",
        );
        assert_eq!(
            rows,
            BTreeMap::from([
                (1, "/sbin/launchd".into()),
                (502, "/Apps/My App.app/run --now".into())
            ])
        );
    }

    #[test]
    fn only_programs_at_the_path_count_as_started_from_it() {
        let app = Path::new("/build/Notes.app");
        for (command, expected) in [
            ("/build/Notes.app/Contents/MacOS/Notes -test", true),
            ("/build/Notes.app", true),
            ("/build/Notes.app -test", true),
            ("/build/Notes.app2/Notes", false),
            ("/Applications/Notes.app/Contents/MacOS/Notes", false),
            ("vim /build/Notes.app/notes", false),
        ] {
            assert_eq!(runs_from(command, app), expected, "{command}");
        }
    }

    #[test]
    fn a_path_that_holds_more_than_one_app_is_never_stopped() {
        let own = std::env::current_exe().unwrap();
        for path in [
            Path::new(""),
            Path::new("build/Notes.app"),
            Path::new("/"),
            own.parent().unwrap(),
        ] {
            assert!(check_stoppable(path).is_err(), "{path:?}");
        }
        assert_eq!(check_stoppable(Path::new("/build/Notes.app")), Ok(()));
    }

    #[test]
    fn stopping_ends_a_process_that_ignores_the_first_signal() {
        let folder = tempfile::tempdir().unwrap();
        let program = folder.path().join("stubborn");
        std::os::unix::fs::symlink("/bin/sh", &program).unwrap();
        let ready = folder.path().join("ready");
        let log = || File::create(folder.path().join("log")).unwrap();
        let script = format!(
            "trap '' TERM; : > '{}'; for i in $(seq 200); do sleep 0.05; done",
            ready.display()
        );
        let mut child = spawn(Command::new(&program).args(["-c", &script]), log(), log()).unwrap();
        wait_for(&ready);
        // The process stays in the list until its parent, this test, asks for its status.
        let stopping = std::thread::spawn({
            let program = program.clone();
            move || stop_started_from(&program, PATIENCE)
        });
        assert_eq!(child.wait().unwrap().signal(), Some(9));
        stopping.join().unwrap().unwrap();
        assert_eq!(started_from(&program).unwrap(), Vec::<u32>::new());
    }

    #[test]
    fn stopping_a_group_leaves_time_to_react_to_the_first_signal() {
        let folder = tempfile::tempdir().unwrap();
        let ready = folder.path().join("ready");
        let mut child = shell(&format!(
            "trap 'sleep 0.2; exit 7' TERM; : > '{}'; for i in $(seq 200); do sleep 0.05; done",
            ready.display()
        ));
        wait_for(&ready);
        stop_group(&mut child, Duration::from_secs(10)).unwrap();
        let status = child.try_wait().unwrap().expect("a stopped child");
        assert_eq!(status.code(), Some(7));
    }

    #[test]
    fn stopping_a_group_ends_what_the_child_started() {
        let folder = tempfile::tempdir().unwrap();
        let pid = folder.path().join("pid");
        let mut child = shell(&format!(
            "sleep 60 & echo $! > '{0}.new'; mv '{0}.new' '{0}'; wait",
            pid.display()
        ));
        wait_for(&pid);
        let sleeper: u32 = std::fs::read_to_string(&pid)
            .unwrap()
            .trim()
            .parse()
            .unwrap();
        assert!(commands().unwrap().contains_key(&sleeper));
        stop_group(&mut child, PATIENCE).unwrap();
        assert!(child.try_wait().unwrap().is_some());
        assert!(!commands().unwrap().contains_key(&sleeper));
    }

    #[test]
    fn waiting_returns_the_status_or_gives_up() {
        let calls = std::cell::Cell::new(0);
        let status = wait(&mut shell("exit 3"), Duration::from_secs(20), &|| ()).unwrap();
        assert_eq!(status.and_then(|status| status.code()), Some(3));
        let mut slow = shell("sleep 60");
        assert_eq!(
            wait(&mut slow, PATIENCE, &|| calls.set(calls.get() + 1)).unwrap(),
            None
        );
        assert!(calls.get() > 1);
        stop_group(&mut slow, PATIENCE).unwrap();
    }
}
