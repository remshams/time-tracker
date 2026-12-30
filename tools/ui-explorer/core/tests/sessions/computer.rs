//! A computer with a home folder of its own, and what the tests do on it.

use std::fs::{File, TryLockError};
use std::os::unix::fs::symlink;
use std::path::PathBuf;
use std::process::{Child, Command, Output, Stdio};
use std::sync::{OnceLock, mpsc};
use std::time::{Duration, Instant};

use serde_json::Value;
use tempfile::TempDir;

/// The app's scripts. `prepare` leaves a file outside the session folder, as a real app leaves a server or settings.
const SCRIPT: &str = r#"
left="$HOME/left-by-$(basename "${UI_EXPLORER_FOLDER:-none}")"
command=$1; shift
case $command in
    build) echo built > "$HOME/built" ;;
    check) case "$*" in *--misspelt*) echo "unknown option --misspelt" >&2; exit 2 ;; esac ;;
    prepare)
        echo "$*" > "$left"
        case "$*" in *--fail*) echo "no data" >&2; exit 1 ;; *--hang*) sleep 60 ;; *--slow*) sleep 2.5 ;; esac
        echo '{"arguments": ["-test"], "environment": {"DATA": "1"}, "resize": {"hook": "h", "default": [9, 8]}}' ;;
    clean) if grep -qs unclean "$left"; then exit 1; fi; rm -f "$left" ;;
    data) if [ "$1" = missing ]; then echo "no such field"; exit 1; fi; echo "data: $*" ;;
esac
"#;

/// Prints what the test says about other copies, and the app itself if it runs before a session has launched it.
pub const COPIES: &str =
    r#"cat "$HOME/copies" 2>/dev/null; ps -axww -o command= | grep -Fx "$1"; true"#;

pub const MACHINE: &str = ".config/ui-explorer/machine.toml";

pub struct Computer {
    pub home: TempDir,
}

impl Computer {
    pub fn new(mode: &str) -> Self {
        let home = tempfile::tempdir().unwrap();
        let folder = home.path();
        for name in ["app", "driver", "programs"] {
            std::fs::create_dir(folder.join(name)).unwrap();
        }
        let fake = example("fake_driver");
        for name in ["app/Notes", "app/Notes-installed", "programs/fake"] {
            symlink(&fake, folder.join(name)).unwrap();
        }
        std::fs::write(folder.join("app/script"), SCRIPT).unwrap();
        std::fs::create_dir_all(folder.join(".config/ui-explorer")).unwrap();
        let script = |name: &str| format!("{name} = ['sh', 'script', '{name}']");
        let scripts = ["build", "check", "prepare", "clean"]
            .map(script)
            .join("\n");
        let settings = format!(
            "name = 'notes'\napp = 'Notes'\ndriver = '../driver'\n[scripts]\n{scripts}\n\
             [launch]\nmenus = [['Window', 'Notes']]\nwait_for = [{{ id = 'search' }}]\n\
             [keys]\nreceivers = [{{ id = 'panel' }}]\nglobal = 'ctrl+alt'\n\
             [commands.data]\nrun = ['sh', 'script', 'data']\nhelp = 'print the data'\n\
             [commands.log]\nrun = ['sh', 'script', 'data', 'log']\nhelp = 'print the log'\nafter_end = true\n\
             [replay_variables]\nFIRST = 'Shopping'\n"
        );
        std::fs::write(folder.join("app/explorer.toml"), settings).unwrap();
        let driver = format!(
            "build = ['true']\nrun = ['../programs/fake', '{mode}']\nprograms = '../programs'\n\
             copies = ['sh', 'copies']\nother_app = 'desktop'\n"
        );
        std::fs::write(folder.join("driver/copies"), COPIES).unwrap();
        std::fs::write(folder.join("driver/driver.toml"), driver).unwrap();
        let computer = Self { home };
        computer.limit_sessions(20);
        computer
    }

    /// A computer whose screen others use too.
    pub fn limit_sessions(&self, seconds: u32) {
        let settings = format!(
            "[screen]\nmax_session_seconds = {seconds}\nlock = '{}'\n",
            self.path("shared/screen.lock").display()
        );
        std::fs::write(self.path(MACHINE), settings).unwrap();
    }

    /// Replaces a part of the app's settings.
    pub fn change_settings(&self, old: &str, new: &str) {
        let path = self.path("app/explorer.toml");
        let settings = std::fs::read_to_string(&path).unwrap();
        assert!(settings.contains(old));
        std::fs::write(path, settings.replace(old, new)).unwrap();
    }

    pub fn command(&self, words: &[&str]) -> Command {
        let mut command = Command::new(example("short_limits"));
        command
            .args(words)
            .env("HOME", self.home.path())
            .env("UI_EXPLORER_SETTINGS", self.path("app/explorer.toml"))
            .env_remove("UI_EXPLORER_UNTIL")
            .env_remove("UI_EXPLORER_SESSION")
            .stdin(Stdio::null());
        command
    }

    pub fn run(&self, words: &[&str]) -> Ran {
        output(&mut self.command(words))
    }

    /// Runs a command that has to work, and returns what it printed.
    pub fn ok(&self, words: &[&str]) -> String {
        let ran = self.run(words);
        assert_eq!(ran.code, 0, "{words:?}: {ran:?}");
        ran.output
    }

    /// Starts a command and returns it with what it has said so far.
    pub fn begin(&self, words: &[&str]) -> (Child, impl Fn() -> String + use<>) {
        let path = self.path("errors");
        let errors = File::create(&path).unwrap();
        let child = self.command(words).stderr(errors).spawn().unwrap();
        (child, move || std::fs::read_to_string(&path).unwrap())
    }

    pub fn path(&self, name: &str) -> PathBuf {
        self.home.path().join(name)
    }

    pub fn session(&self, name: &str) -> PathBuf {
        self.path(".cache/ui-explorer/notes").join(name)
    }

    pub fn state(&self, name: &str) -> Value {
        serde_json::from_slice(&std::fs::read(self.session(name).join("state.json")).unwrap())
            .unwrap()
    }

    /// The commands that the driver got.
    pub fn sent(&self, name: &str) -> Vec<Value> {
        (1..)
            .map_while(|number| {
                std::fs::read(self.session(name).join(format!("command-{number}.json"))).ok()
            })
            .map(|text| serde_json::from_slice(&text).unwrap())
            .collect()
    }

    /// The processes that run a program of this computer.
    pub fn running(&self) -> Vec<(u32, String)> {
        let output = Command::new("ps")
            .args(["-axww", "-o", "pid=,command="])
            .output()
            .unwrap();
        String::from_utf8_lossy(&output.stdout)
            .lines()
            .filter_map(|line| line.trim().split_once(' '))
            .filter(|(_, command)| {
                command
                    .trim_start()
                    .starts_with(self.home.path().to_str().unwrap())
            })
            .map(|(pid, command)| (pid.parse().unwrap(), command.trim().into()))
            .collect()
    }

    pub fn screen_is_free(&self) -> bool {
        let file = File::open(self.path("shared/screen.lock")).unwrap();
        !matches!(file.try_lock(), Err(TryLockError::WouldBlock))
    }

    /// Nothing of a session is left but its folder.
    #[track_caller]
    pub fn assert_clean(&self, name: &str) {
        assert_eq!(self.running(), []);
        assert!(self.screen_is_free());
        assert!(!self.path(&format!("left-by-{name}")).exists());
        assert_eq!(self.state(name)["phase"], "ended");
    }

    #[track_caller]
    pub fn assert_reason(&self, name: &str, part: &str) {
        let reason = self.state(name)["reason"].as_str().unwrap().to_owned();
        assert!(reason.contains(part), "{reason}");
    }

    pub fn wait_until_ended(&self, name: &str) {
        wait_until(|| self.state(name)["phase"] == "ended");
    }
}

impl Drop for Computer {
    fn drop(&mut self) {
        if std::thread::panicking() {
            FAILED.get_or_init(Instant::now);
        }
        for (pid, _) in self.running() {
            let _ = Command::new("kill").args(["-9", &pid.to_string()]).status();
        }
    }
}

#[derive(Debug)]
pub struct Ran {
    pub code: i32,
    pub output: String,
    pub errors: String,
}

impl From<Output> for Ran {
    fn from(output: Output) -> Self {
        Self {
            code: output.status.code().unwrap(),
            output: String::from_utf8(output.stdout).unwrap().trim_end().into(),
            errors: String::from_utf8(output.stderr).unwrap().trim_end().into(),
        }
    }
}

/// Cargo builds the examples into a folder of the profile, somewhere above the tests.
pub fn example(name: &str) -> PathBuf {
    let test = std::env::current_exe().unwrap();
    let mut places = test
        .ancestors()
        .map(|folder| folder.join("examples").join(name));
    places
        .find(|place| place.exists())
        .expect("run the tests without a filter once, so that Cargo builds the examples")
}

/// How long one wait may take, and how long all tests may still wait after the first one failed.
const PATIENCE: Duration = Duration::from_secs(20);

/// When the first test failed.
static FAILED: OnceLock<Instant> = OnceLock::new();

/// When a wait that starts now has failed. A program that hangs can fail many tests, one after the other. Together they
/// must take less time than cargo-mutants allows, or it reports a timeout instead of a caught mutant.
pub fn deadline() -> Instant {
    FAILED.get().copied().unwrap_or_else(Instant::now) + PATIENCE
}

/// Runs the program to its end.
#[track_caller]
pub fn output(command: &mut Command) -> Ran {
    finish(
        command
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap(),
    )
}

/// Waits for the end of the program, and kills one that hangs.
#[track_caller]
pub fn finish(program: Child) -> Ran {
    let pid = program.id();
    let (sender, receiver) = mpsc::channel();
    std::thread::spawn(move || sender.send(program.wait_with_output()));
    match receiver.recv_timeout(deadline().saturating_duration_since(Instant::now())) {
        Ok(output) => output.unwrap().into(),
        Err(_) => {
            // It may have ended just now.
            let _ = Command::new("kill").args(["-9", &pid.to_string()]).status();
            panic!("the program hangs, or it took too long after another test failed");
        }
    }
}

#[track_caller]
pub fn wait_until(condition: impl Fn() -> bool) {
    let deadline = deadline();
    while !condition() {
        assert!(Instant::now() < deadline, "waited too long");
        std::thread::sleep(Duration::from_millis(20));
    }
}

pub fn kill(signal: &str, pid: &Value) {
    assert!(
        Command::new("kill")
            .args([signal, &pid.to_string()])
            .status()
            .unwrap()
            .success()
    );
}

pub fn write(computer: &Computer, name: &str, text: &str) -> String {
    let path = computer.path(name);
    std::fs::write(&path, text).unwrap();
    path.to_str().unwrap().into()
}
