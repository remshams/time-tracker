//! Whole sessions of the real program against a driver without a screen: what a user gets, and what is left afterwards
//! when a part crashes, hangs or controls the wrong app.

use std::fs::{File, TryLockError};
use std::os::unix::fs::symlink;
use std::path::PathBuf;
use std::process::{Child, Command, Output, Stdio};
use std::sync::{OnceLock, mpsc};
use std::time::{Duration, Instant};

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde_json::{Value, json};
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
const COPIES: &str =
    r#"cat "$HOME/copies" 2>/dev/null; ps -axww -o command= | grep -Fx "$1"; true"#;

const MACHINE: &str = ".config/ui-explorer/machine.toml";

struct Computer {
    home: TempDir,
}

impl Computer {
    fn new(mode: &str) -> Self {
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
    fn limit_sessions(&self, seconds: u32) {
        let settings = format!(
            "[screen]\nmax_session_seconds = {seconds}\nlock = '{}'\n",
            self.path("shared/screen.lock").display()
        );
        std::fs::write(self.path(MACHINE), settings).unwrap();
    }

    /// Replaces a part of the app's settings.
    fn change_settings(&self, old: &str, new: &str) {
        let path = self.path("app/explorer.toml");
        let settings = std::fs::read_to_string(&path).unwrap();
        assert!(settings.contains(old));
        std::fs::write(path, settings.replace(old, new)).unwrap();
    }

    fn command(&self, words: &[&str]) -> Command {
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

    fn run(&self, words: &[&str]) -> Ran {
        output(&mut self.command(words))
    }

    /// Runs a command that has to work, and returns what it printed.
    fn ok(&self, words: &[&str]) -> String {
        let ran = self.run(words);
        assert_eq!(ran.code, 0, "{words:?}: {ran:?}");
        ran.output
    }

    fn path(&self, name: &str) -> PathBuf {
        self.home.path().join(name)
    }

    fn session(&self, name: &str) -> PathBuf {
        self.path(".cache/ui-explorer/notes").join(name)
    }

    fn state(&self, name: &str) -> Value {
        serde_json::from_slice(&std::fs::read(self.session(name).join("state.json")).unwrap())
            .unwrap()
    }

    /// The commands that the driver got.
    fn sent(&self, name: &str) -> Vec<Value> {
        (1..)
            .map_while(|number| {
                std::fs::read(self.session(name).join(format!("command-{number}.json"))).ok()
            })
            .map(|text| serde_json::from_slice(&text).unwrap())
            .collect()
    }

    /// The processes that run a program of this computer.
    fn running(&self) -> Vec<(u32, String)> {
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

    fn screen_is_free(&self) -> bool {
        let file = File::open(self.path("shared/screen.lock")).unwrap();
        !matches!(file.try_lock(), Err(TryLockError::WouldBlock))
    }

    /// Nothing of a session is left but its folder.
    #[track_caller]
    fn assert_clean(&self, name: &str) {
        assert_eq!(self.running(), []);
        assert!(self.screen_is_free());
        assert!(!self.path(&format!("left-by-{name}")).exists());
        assert_eq!(self.state(name)["phase"], "ended");
    }

    #[track_caller]
    fn assert_reason(&self, name: &str, part: &str) {
        let reason = self.state(name)["reason"].as_str().unwrap().to_owned();
        assert!(reason.contains(part), "{reason}");
    }

    fn wait_until_ended(&self, name: &str) {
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
struct Ran {
    code: i32,
    output: String,
    errors: String,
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
fn example(name: &str) -> PathBuf {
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
fn deadline() -> Instant {
    FAILED.get().copied().unwrap_or_else(Instant::now) + PATIENCE
}

/// Runs the program to its end.
#[track_caller]
fn output(command: &mut Command) -> Ran {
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
fn finish(program: Child) -> Ran {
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
fn wait_until(condition: impl Fn() -> bool) {
    let deadline = deadline();
    while !condition() {
        assert!(Instant::now() < deadline, "waited too long");
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn kill(signal: &str, pid: &Value) {
    assert!(
        Command::new("kill")
            .args([signal, &pid.to_string()])
            .status()
            .unwrap()
            .success()
    );
}

#[test]
fn a_session_runs_commands_until_its_end_and_leaves_nothing_behind() {
    let computer = Computer::new("good");
    let ready = computer.ok(&["start", "--data", "many", "--idle", "60"]);
    assert!(
        ready.contains("ready after") && ready.contains("60 s without a command"),
        "{ready}"
    );
    assert_eq!(
        std::fs::read_to_string(computer.path("left-by-default")).unwrap(),
        "--data many\n"
    );
    assert!(!computer.screen_is_free());
    // The driver and the app. The supervisor is the program itself, which lies elsewhere.
    assert_eq!(computer.running().len(), 2, "{:?}", computer.running());

    assert_eq!(computer.ok(&["type", "code rev"]), "app in front");
    assert_eq!(
        computer.ok(&["find", "--id", "search", "--field", "value"]),
        "code rev"
    );
    assert_eq!(
        computer.ok(&["find", "--id", "search", "--field", "frame"]),
        "[10.0,10.0,20.0,20.0]"
    );
    assert_eq!(computer.ok(&["find", "--id", "nothing", "--gone"]), "gone");
    assert_eq!(
        computer.ok(&["tree", "--grep", "search"]),
        "  TextField #search value=\"code rev\" @10,10 20x20"
    );
    assert_eq!(
        computer.ok(&["tree", "--grep", r"search\|field"]),
        "No line contains \"search\\|field\". --grep takes plain text, not a pattern."
    );
    assert_eq!(computer.ok(&["tree", "--json"]).lines().count(), 3);
    assert_eq!(
        computer.ok(&["click", "--id", "search", "--double", "--hold", "cmd"]),
        "clicked 20,20, app in front"
    );
    assert_eq!(
        computer.ok(&["click", "--at", "5,6", "--button", "right"]),
        "clicked 5,6, app in front"
    );
    computer.ok(&["scroll", "--id", "search", "--dy", "-30"]);
    computer.ok(&["hover", "--at", "1,2"]);
    computer.ok(&["resize", "70x50"]);
    assert_eq!(computer.ok(&["clipboard"]), "code rev");
    assert_eq!(computer.ok(&["data", "--field", "x"]), "data: --field x");
    let picture = computer.path("a.png");
    assert_eq!(
        computer.ok(&["shot", picture.to_str().unwrap()]),
        picture.to_str().unwrap()
    );
    assert!(picture.exists());
    let status: Value = serde_json::from_str(&computer.ok(&["status"])).unwrap();
    assert_eq!(
        (&status["phase"], &status["supervised"]),
        (&"ready".into(), &true.into())
    );
    assert!((10..=20).contains(&(status["seconds_left"].as_f64().unwrap() as u32)));

    let end = computer.ok(&["end"]);
    assert!(
        end.starts_with("ended: you ended it. It held the screen for "),
        "{end}"
    );
    computer.assert_clean("default");
    let sent = computer.sent("default");
    let actions: Vec<_> = sent
        .iter()
        .map(|command| command["action"].as_str().unwrap())
        .collect();
    assert_eq!(actions[..4], ["launch", "front", "menu", "tree"]);
    assert_eq!(sent[0]["environment"]["DATA"], "1");
    let of = |action: &str| -> Vec<_> {
        sent.iter()
            .filter(|command| command["action"] == action)
            .collect()
    };
    let clicks = of("click");
    assert_eq!(
        (&clicks[0]["count"], &clicks[0]["modifiers"]),
        (&2.into(), &json!(["cmd"]))
    );
    assert_eq!(
        (&clicks[1]["x"], &clicks[1]["count"], &clicks[1]["button"]),
        (&5.0.into(), &1.into(), &"right".into())
    );
    assert_eq!(of("scroll")[0]["dy"], -30.0);
    // Every session starts with the same size.
    let resizes = of("resize");
    assert_eq!(resizes[0]["size"], json!([9.0, 8.0]));
    assert_eq!(
        (&resizes[1]["size"], &resizes[1]["hook"]),
        (&json!([70.0, 50.0]), &"h".into())
    );

    assert_eq!(computer.run(&["tree"]).code, 3);
    assert_eq!(computer.run(&["data"]).code, 3);
    assert_eq!(computer.ok(&["log"]), "data: log");
}

#[test]
fn a_failed_command_leaves_the_session_running() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    for (words, code, part) in [
        (
            &["find", "--id", "nothing", "--timeout", "0.1"][..],
            1,
            "No such element",
        ),
        (
            &["find", "--id", "search", "--gone", "--timeout", "0.1"],
            1,
            "Still there",
        ),
        (
            &["find", "--id", "search", "--nth", "1", "--timeout", "0"],
            1,
            "1 match",
        ),
        (
            &["find", "--id", "nothing", "--field", "color"],
            2,
            "possible values: role, id,",
        ),
        (&["click", "--at", "0,1"], 1, "nothing there"),
        (&["click", "--at", "here"], 2, "--at needs"),
        (
            &["click", "--id", "hidden", "--timeout", "0"],
            1,
            "Can't reach",
        ),
        (&["front", "notes"], 0, ""),
        (&["key", "a", "hyper+a"], 2, "Unknown modifier"),
        (&["resize", "big"], 2, "900x600"),
        (&["data", "missing"], 1, "no such field"),
        (&["clipboard"], 1, "Nothing was copied"),
        (&["front", "mail"], 2, "front desktop"),
        (&["fnid"], 2, "Unknown command"),
        (&["click", "--colour"], 2, "--colour"),
        (&["start"], 1, "still runs"),
    ] {
        let ran = computer.run(words);
        assert_eq!(ran.code, code, "{words:?}: {ran:?}");
        assert!(ran.errors.contains(part), "{words:?}: {ran:?}");
    }
    assert!(
        !computer
            .sent("default")
            .iter()
            .any(|command| command["action"] == "key")
    );
    assert_eq!(
        computer.ok(&["click", "--id", "search"]),
        "clicked 20,20, app in front"
    );
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_click_waits_until_its_element_is_free_and_says_why_it_cannot() {
    let computer = Computer::new("obstacles");
    computer.ok(&["start"]);
    let sent = |action: &str| {
        computer
            .sent("default")
            .iter()
            .filter(|command| command["action"] == action)
            .count()
    };
    // The dialog is there until the fifth look, and the launch took one.
    assert_eq!(
        computer.ok(&["click", "--id", "free soon"]),
        "clicked 5,45, app in front"
    );
    assert_eq!(sent("tree"), 5);

    for (id, reason) in [
        ("covered", "Popover #help @0,20 10x10 covers it"),
        ("save", "it is disabled"),
    ] {
        let began = Instant::now();
        let ran = computer.run(&["click", "--id", id]);
        let waited = began.elapsed().as_secs_f64();
        assert_eq!(ran.code, 1, "{ran:?}");
        assert!(ran.errors.contains(reason), "{ran:?}");
        assert!((2.0..6.0).contains(&waited), "{id}: {waited}");
    }
    for command in ["click", "hover", "scroll"] {
        let ran = computer.run(&[command, "--name", "Delete"]);
        assert_eq!(ran.code, 1, "{command}: {ran:?}");
        assert_eq!(
            ran.errors,
            "2 elements match. Describe one more closely, or choose one with --nth:\n  \
             --nth 0: Button \"Delete\" #first @40,0 10x10\n  \
             --nth 1: Button \"Delete\" #second @60,0 10x10"
        );
    }
    assert_eq!((sent("click"), sent("hover"), sent("scroll")), (1, 0, 0));

    computer.ok(&["find", "--name", "Delete"]);
    for (words, output) in [
        (
            &["click", "--name", "Delete", "--nth", "0"][..],
            "clicked 45,5, app in front",
        ),
        (
            &["click", "--name", "Delete", "--nth", "1"],
            "clicked 65,5, app in front",
        ),
        (&["click", "--at", "25,5"], "clicked 25,5, app in front"),
        (&["hover", "--id", "save"], "app in front"),
        (&["scroll", "--id", "save"], "app in front"),
    ] {
        assert_eq!(computer.ok(words), output);
    }
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn plain_keys_never_go_to_another_app_but_global_shortcuts_do() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    assert_eq!(computer.ok(&["front", "desktop"]), "app in the background");
    for words in [["key", "return"], ["type", "text"]] {
        let ran = computer.run(&words);
        assert_eq!(ran.code, 1);
        assert!(ran.errors.contains("front notes"), "{ran:?}");
    }
    assert!(!computer.sent("default").iter().any(|command| {
        let action = &command["action"];
        action == "key" || action == "type"
    }));
    assert_eq!(computer.ok(&["key", "ctrl+alt+shift+n"]), "app in front");
    computer.ok(&["key", "return"]);
    // A failed command can also leave another app in front.
    assert_eq!(computer.run(&["click", "--at", "0,1"]).code, 1);
    let ran = computer.run(&["key", "return"]);
    assert!(ran.errors.contains("front notes"), "{ran:?}");
    computer.ok(&["end"]);
    let sent = computer.sent("default");
    let background: Vec<_> = sent
        .iter()
        .filter(|command| command["action"] == "key")
        .map(|command| command["background"] == true)
        .collect();
    assert_eq!(background, [true, false]);
}

#[test]
fn a_restarted_app_is_ready_again_and_a_stopped_one_is_gone() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    let app = |computer: &Computer| {
        computer
            .running()
            .into_iter()
            .filter(|(_, command)| command.contains("app/Notes"))
            .collect::<Vec<_>>()
    };
    let first = app(&computer);
    assert_eq!(computer.ok(&["app", "restart"]), "restart");
    let second = app(&computer);
    assert_eq!((first.len(), second.len()), (1, 1));
    assert_ne!(first, second);
    assert_eq!(computer.ok(&["app", "stop"]), "stop");
    assert_eq!(app(&computer), []);
    assert_eq!(computer.ok(&["app", "start"]), "start");
    assert_eq!(app(&computer).len(), 1);
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_crashed_driver_ends_the_session_and_its_app() {
    let computer = Computer::new("crash");
    computer.ok(&["start"]);
    let ran = computer.run(&["click", "--id", "search"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("the driver ended by itself"), "{ran:?}");
    computer.assert_clean("default");
}

#[test]
fn a_driver_that_hangs_and_ignores_the_end_is_stopped() {
    for mode in ["hang", "deaf"] {
        let computer = Computer::new(mode);
        computer.ok(&["start"]);
        let mut click = computer.command(&["click", "--id", "search"]);
        let ran = output(click.env("TEST_ANSWER", "300"));
        assert_eq!(ran.code, 3);
        assert!(
            ran.errors
                .contains("the driver didn't finish click in 0.3 seconds"),
            "{ran:?}"
        );
        computer.wait_until_ended("default");
        computer.assert_clean("default");
        computer.assert_reason("default", "didn't finish click");
    }
}

#[test]
fn a_session_gives_the_screen_back_when_its_time_is_over() {
    let computer = Computer::new("good");
    computer.limit_sessions(3);
    let began = Instant::now();
    computer.ok(&["start"]);
    computer.wait_until_ended("default");
    let whole = began.elapsed().as_secs_f64();
    computer.assert_clean("default");
    computer.assert_reason("default", "its turn on the screen is over after 3 seconds");
    let state = computer.state("default");
    let held = state["held"].as_f64().unwrap();
    // Rounding can add a little.
    assert!((3.0..whole + 0.1).contains(&held), "{held} of {whole}");
    // The driver's own deadline comes a little later.
    let driver = std::fs::read(computer.session("default").join("driver.json")).unwrap();
    let driver: Value = serde_json::from_slice(&driver).unwrap();
    let later = driver["deadline"].as_f64().unwrap() - state["ends_at"].as_f64().unwrap();
    assert!((4.9..5.1).contains(&later), "{later}");
    let ran = computer.run(&["tree"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("turn on the screen is over"), "{ran:?}");
}

#[test]
fn a_command_warns_only_when_little_time_is_left() {
    let computer = Computer::new("good");
    computer.limit_sessions(200);
    let start = computer.run(&["start"]);
    let ends_at = computer.state("default")["ends_at"].as_f64().unwrap();
    let clock = Timestamp::from_second(ends_at as i64)
        .unwrap()
        .to_zoned_datetime(TimeZone::system())
        .strftime("%H:%M:%S")
        .to_string();
    assert!(
        start.output.contains(&format!("ends at {clock} at")),
        "{start:?}"
    );
    assert!(!start.errors.contains("seconds left"), "{start:?}");
    assert!(start.output.contains("\nLimits from "), "{start:?}");
    assert!(start.output.contains(", 200 s per turn, "), "{start:?}");
    assert_eq!(computer.run(&["tree"]).errors, "");
    computer.ok(&["end"]);
    computer.limit_sessions(20);
    computer.ok(&["start"]);
    let ran = computer.run(&["tree"]);
    assert!(ran.errors.contains("seconds left"), "{ran:?}");
    computer.ok(&["end"]);
}

#[test]
fn without_settings_for_the_computer_a_session_has_no_limit() {
    let computer = Computer::new("good");
    std::fs::remove_file(computer.path(MACHINE)).unwrap();
    let start = computer.ok(&["start"]);
    assert!(start.contains("The session ends after 150 s"), "{start}");
    assert!(start.contains("machine.toml doesn't exist"), "{start}");
    assert_eq!(computer.run(&["tree"]).errors, "");
    assert_eq!(computer.state("default")["ends_at"], Value::Null);
    let driver = std::fs::read(computer.session("default").join("driver.json")).unwrap();
    let driver: Value = serde_json::from_slice(&driver).unwrap();
    assert_eq!(driver["deadline"], Value::Null);
    computer.ok(&["end"]);
    // Nothing of another project was touched.
    assert!(!computer.path("shared").exists());
}

#[test]
fn a_session_without_a_limit_still_ends_before_the_end_time() {
    let computer = Computer::new("good");
    std::fs::remove_file(computer.path(MACHINE)).unwrap();
    let until = Timestamp::now().as_second() / 60 * 60 + 2 * 3600;
    let clock = Timestamp::from_second(until)
        .unwrap()
        .to_zoned_datetime(TimeZone::system())
        .strftime("%H:%M")
        .to_string();
    let mut start = computer.command(&["start"]);
    let ran = output(start.env("UI_EXPLORER_UNTIL", clock));
    assert_eq!(ran.code, 0, "{ran:?}");
    let ends_at = computer.state("default")["ends_at"].as_f64().unwrap();
    // The cleanup needs a minute.
    assert!(
        (58.0..=61.0).contains(&(until as f64 - ends_at)),
        "{ends_at}"
    );
    computer.ok(&["end"]);
}

#[test]
fn a_mistake_in_the_settings_of_the_computer_stops_a_start_but_not_the_end() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    std::fs::write(computer.path(MACHINE), "[screen]\nbreaks = 1\n").unwrap();
    computer.ok(&["end"]);
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("machine.toml"), "{ran:?}");
}

#[test]
fn an_app_with_global_shortcuts_does_not_start_beside_another_copy() {
    let computer = Computer::new("copy");
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.errors.contains("another copy of the app runs"),
        "{ran:?}"
    );
    computer.wait_until_ended("default");
    computer.assert_clean("default");
    computer.change_settings("global = 'ctrl+alt'", "");
    computer.ok(&["start"]);
    computer.ok(&["end"]);
}

#[test]
fn a_copy_that_starts_later_never_gets_a_global_shortcut() {
    let computer = Computer::new("late copy");
    computer.ok(&["start"]);
    let ran = computer.run(&["key", "ctrl+alt+shift+n"]);
    assert_eq!(ran.code, 1);
    assert!(ran.errors.contains("another copy"), "{ran:?}");
    // Only the shortcuts reach every copy.
    computer.ok(&["key", "a"]);
    computer.ok(&["end"]);
}

#[test]
fn a_session_waits_without_the_screen_until_another_copy_quits() {
    let computer = Computer::new("good");
    std::fs::write(computer.path("copies"), "process 7, /old/Notes\n").unwrap();
    let errors = computer.path("errors");
    let waiting = computer
        .command(&["start"])
        .stderr(File::create(&errors).unwrap())
        .spawn()
        .unwrap();
    let errors = || std::fs::read_to_string(&errors).unwrap();
    wait_until(|| errors().contains("shortcuts: process 7, /old/Notes."));
    assert!(computer.screen_is_free());
    // A look that fails doesn't end the wait.
    std::fs::write(computer.path("driver/copies"), "exit 1").unwrap();
    std::thread::sleep(Duration::from_millis(200));
    std::fs::write(computer.path("driver/copies"), COPIES).unwrap();
    std::fs::write(computer.path("copies"), "process 8, /new/Notes\n").unwrap();
    wait_until(|| errors().contains("shortcuts: process 8, /new/Notes."));
    std::fs::remove_file(computer.path("copies")).unwrap();
    assert_eq!(finish(waiting).code, 0);
    // It says each thing once.
    assert_eq!(errors().matches("waiting for").count(), 2, "{}", errors());
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_copy_that_never_quits_holds_up_only_the_first_replay() {
    let computer = Computer::new("good");
    std::fs::write(computer.path("copies"), "process 7, /old/Notes\n").unwrap();
    let first = write(&computer, "a.replay", "start --wait 0.5\n");
    let second = write(&computer, "b.replay", "start\n");
    let third = write(&computer, "c.replay", "start\n");
    let ran = computer.run(&["replay", &first, &second, &third]);
    assert_eq!(ran.code, 3);
    let reason = "another copy of the app runs and would react to the same global shortcuts: process 7, /old/Notes. Quit";
    assert_eq!(ran.output.matches(reason).count(), 3, "{ran:?}");
    assert_eq!(computer.sent("replay-a").len(), 0);
}

#[test]
fn a_copy_that_starts_between_two_replays_makes_the_next_one_wait_without_the_screen() {
    let computer = Computer::new("good");
    let copies = computer.path("copies");
    // The picture is what the list of copies says from now on.
    let first = format!("start\nshot {}\n", copies.display());
    let first = write(&computer, "a.replay", &first);
    let second = write(&computer, "b.replay", "start\n");
    let errors = computer.path("errors");
    let replay = computer
        .command(&["replay", &first, &second])
        .stderr(File::create(&errors).unwrap())
        .spawn()
        .unwrap();
    wait_until(|| {
        std::fs::read_to_string(&errors)
            .unwrap()
            .contains("shortcuts: picture.")
    });
    assert!(computer.screen_is_free());
    std::fs::remove_file(copies).unwrap();
    assert_eq!(finish(replay).code, 0);
}

#[test]
fn a_driver_that_can_not_look_for_copies_ends_the_session() {
    let computer = Computer::new("good");
    std::fs::write(computer.path("driver/copies"), "exit 1").unwrap();
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("can't tell whether"), "{ran:?}");
    computer.assert_clean("default");
}

#[test]
fn start_names_a_system_dialog_in_front_of_the_app() {
    let computer = Computer::new("dialog");
    let ready = computer.ok(&["start"]);
    assert!(ready.starts_with("A system dialog of Installer is in front"));
    assert!(ready.contains("\nready after"), "{ready}");
    computer.ok(&["end"]);
}

#[test]
fn slow_test_data_does_not_count_as_a_session_that_nobody_uses() {
    let computer = Computer::new("good");
    computer.ok(&["start", "--slow", "--idle", "1.5"]);
    computer.ok(&["end"]);
    computer.assert_reason("default", "you ended it");
}

#[test]
fn reading_the_elements_is_tried_again_until_the_time_is_over() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    computer.ok(&["scroll", "--at", "1,1", "--dy", "2"]);
    computer.ok(&["find", "--id", "search"]);
    computer.ok(&["scroll", "--at", "1,1", "--dy", "2"]);
    computer.ok(&["find", "--id", "nothing", "--gone"]);
    computer.ok(&["scroll", "--at", "1,1", "--dy", "9999"]);
    let ran = computer.run(&["find", "--id", "search", "--timeout", "0.3"]);
    assert_eq!(ran.code, 1);
    assert!(ran.errors.contains("the app is busy"), "{ran:?}");
    computer.ok(&["end"]);
}

#[test]
fn a_failed_clean_script_is_reported() {
    let computer = Computer::new("good");
    computer.ok(&["start", "--unclean"]);
    computer.ok(&["end"]);
    computer.assert_reason("default", "clean script failed");
    assert!(computer.screen_is_free());
}

#[test]
fn a_session_ends_when_nobody_uses_it() {
    let computer = Computer::new("good");
    computer.ok(&["start", "--idle", "1.5"]);
    computer.wait_until_ended("default");
    computer.assert_clean("default");
    computer.assert_reason("default", "no command came for 1.5 seconds");
}

#[test]
fn a_process_from_another_path_gets_no_input_and_keeps_running() {
    let computer = Computer::new("wrong");
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.errors.contains("Notes-installed") && ran.errors.contains("instead of"),
        "{ran:?}"
    );
    computer.wait_until_ended("default");
    let sent = computer.sent("default");
    assert_eq!(sent.len(), 1);
    assert_eq!(sent[0]["action"], "launch");
    computer.assert_reason("default", "Notes-installed");
    assert!(computer.screen_is_free());
    let running = computer.running();
    assert!(
        matches!(running.as_slice(), [(_, command)] if command.contains("Notes-installed")),
        "{running:?}"
    );
}

#[test]
fn a_driver_that_refuses_to_go_on_ends_the_session() {
    let computer = Computer::new("unsafe");
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.errors.contains("the installed app would get the input"),
        "{ran:?}"
    );
    computer.wait_until_ended("default");
    assert_eq!(computer.sent("default").len(), 1);
    computer.assert_clean("default");
}

#[test]
fn a_supervisor_that_gets_a_signal_cleans_up() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    kill("-TERM", &computer.state("default")["supervisor"]);
    computer.wait_until_ended("default");
    computer.assert_clean("default");
    computer.assert_reason("default", "signal");
}

#[test]
fn a_killed_supervisor_frees_the_screen_and_the_next_session_cleans_up_after_it() {
    let computer = Computer::new("deaf");
    computer.ok(&["--session", "first", "start"]);
    kill("-KILL", &computer.state("first")["supervisor"]);
    wait_until(|| computer.screen_is_free());
    let ran = computer.run(&["--session", "first", "tree"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("is gone"), "{ran:?}");
    assert!(computer.path("left-by-first").exists());
    let old = computer.running();
    assert_eq!(old.len(), 2);

    computer.ok(&["--session", "second", "start"]);
    assert!(!computer.path("left-by-first").exists());
    assert!(
        computer
            .running()
            .iter()
            .all(|process| !old.contains(process))
    );
    assert_eq!(computer.state("first")["phase"], "ended");
    computer.ok(&["--session", "second", "end"]);
    computer.assert_clean("second");
}

#[test]
fn a_session_of_another_app_also_stops_what_a_killed_supervisor_left() {
    let computer = Computer::new("deaf");
    computer.ok(&["start"]);
    kill("-KILL", &computer.state("default")["supervisor"]);
    computer.change_settings("name = 'notes'", "name = 'mail'");
    computer.ok(&["start"]);
    assert_eq!(computer.state("default")["phase"], "ended");
    computer.ok(&["end"]);
}

#[test]
fn a_new_session_of_the_same_name_also_stops_what_a_killed_supervisor_left() {
    let computer = Computer::new("deaf");
    computer.ok(&["start"]);
    kill("-KILL", &computer.state("default")["supervisor"]);
    wait_until(|| computer.screen_is_free());
    let old = computer.running();
    assert_eq!(old.len(), 2);
    computer.ok(&["end"]);
    // The hanging driver of the old session can still write here.
    computer.ok(&["start"]);
    let new = computer.running();
    assert_eq!(new.len(), 2, "{new:?}");
    assert!(new.iter().all(|process| !old.contains(process)));
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_session_ends_when_somebody_stops_its_start() {
    let computer = Computer::new("good");
    let mut start = computer
        .command(&["start", "--hang"])
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    wait_until(|| computer.path("left-by-default").exists());
    start.kill().unwrap();
    start.wait().unwrap();
    computer.wait_until_ended("default");
    computer.assert_reason("default", "the command that started it was stopped");
    computer.assert_clean("default");
}

#[test]
fn over_another_app_text_goes_out_one_character_at_a_time() {
    let computer = Computer::new("panel");
    computer.ok(&["start"]);
    computer.ok(&["front", "desktop"]);
    // The app closes its panel after two characters.
    let ran = computer.run(&["type", "abcd"]);
    assert_eq!(ran.code, 1);
    assert!(ran.errors.contains("would get the keys"), "{ran:?}");
    let sent = computer.sent("default");
    let typed: Vec<_> = sent
        .iter()
        .filter(|command| command["action"] == "type")
        .map(|command| command["text"].as_str().unwrap())
        .collect();
    assert_eq!(typed, ["a", "b"]);
    computer.ok(&["end"]);
}

#[test]
fn end_removes_the_data_of_a_session_whose_supervisor_was_killed() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    kill("-KILL", &computer.state("default")["supervisor"]);
    // The driver notices by itself.
    wait_until(|| computer.running().is_empty());
    let end = computer.ok(&["end"]);
    assert!(end.contains("somebody killed the supervisor"), "{end}");
    assert!(!computer.path("left-by-default").exists());
    computer.ok(&["start"]);
    computer.ok(&["end"]);
    computer.assert_clean("default");
    // The next session on the screen needed the killed one's folder and deleted it.
    let folders = || {
        std::fs::read_dir(computer.path(".cache/ui-explorer/notes"))
            .unwrap()
            .count()
    };
    assert_eq!(folders(), 1);
    computer.ok(&["start"]);
    computer.ok(&["end"]);
    assert_eq!(folders(), 1);
}

#[test]
fn a_wrong_option_stops_the_start_before_it_waits_for_the_screen() {
    let computer = Computer::new("good");
    let ran = computer.run(&["start", "--misspelt"]);
    assert_eq!(
        (ran.code, ran.errors.as_str()),
        (2, "unknown option --misspelt")
    );
    assert!(!computer.session("default").exists());
    let ran = computer.run(&["tree"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("Run `start` first"), "{ran:?}");
}

#[test]
fn no_session_starts_too_close_to_the_end_time() {
    let computer = Computer::new("good");
    let now: Ran = Command::new("date").arg("+%H:%M").output().unwrap().into();
    let mut start = computer.command(&["start"]);
    let ran = output(start.env("UI_EXPLORER_UNTIL", &now.output));
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("UI_EXPLORER_UNTIL"), "{ran:?}");
    assert!(!computer.session("default").exists());
}

#[test]
fn data_that_can_not_be_created_ends_the_session() {
    let computer = Computer::new("good");
    computer.change_settings("[launch]", "[launch]\nprepare_seconds = 1.5");
    for option in ["--fail", "--hang"] {
        let ran = computer.run(&["start", option]);
        assert_eq!(ran.code, 3);
        assert!(ran.errors.contains("prepare script failed"), "{ran:?}");
        computer.assert_clean("default");
    }
}

#[test]
fn a_session_that_waits_for_the_screen_can_be_ended() {
    let computer = Computer::new("good");
    computer.ok(&["--session", "first", "start"]);
    // A file, because the test reads the first line while `start` still waits.
    let errors = computer.path("errors");
    let waiting = computer
        .command(&["--session", "second", "start", "--wait", "15"])
        .stderr(File::create(&errors).unwrap())
        .spawn()
        .unwrap();
    let errors = || std::fs::read_to_string(&errors).unwrap();
    wait_until(|| {
        errors().contains("waiting for another exploratory session. Exploratory session \"first\"")
    });
    let end = computer.ok(&["--session", "second", "end"]);
    assert!(end.contains("It held the screen for 0"), "{end}");
    let ran = finish(waiting);
    assert_eq!(ran.code, 3);
    let errors = errors();
    assert!(errors.contains("you ended it"), "{errors}");
    // It says each thing once.
    assert!(
        errors
            .lines()
            .skip(1)
            .all(|line| line.starts_with("The session didn't start")),
        "{errors}"
    );
    assert_eq!(computer.sent("second").len(), 0);
    computer.ok(&["--session", "first", "tree"]);
    computer.ok(&["--session", "first", "end"]);
}

fn write(computer: &Computer, name: &str, text: &str) -> String {
    let path = computer.path(name);
    std::fs::write(&path, text).unwrap();
    path.to_str().unwrap().into()
}

#[test]
fn replays_tell_a_confirmed_bug_from_a_broken_file() {
    let computer = Computer::new("good");
    let steps =
        "start --data many\nlet DATA = data $FIRST\nequal $DATA \"data: Shopping\"\ntype support\n";
    let good = write(
        &computer,
        "good.replay",
        &format!("{steps}expect --id search --value support\n"),
    );
    let bug = write(
        &computer,
        "bug.replay",
        &format!("{steps}proves expect --id search --value x --timeout 0\n"),
    );
    let broken =
        format!("{steps}expect --id missing --timeout 0\nproves expect --id search --value x\n");
    let broken = write(&computer, "broken.replay", &broken);

    let ran = computer.run(&["replay", &good]);
    assert_eq!(
        (ran.code, ran.output.as_str()),
        (
            0,
            format!("PASS {good}\n1 passed, 0 failed, 0 broken").as_str()
        )
    );
    let ran = computer.run(&["replay", &bug]);
    assert_eq!(ran.code, 1);
    assert!(
        ran.output.starts_with(&format!("BUG CONFIRMED {bug}:5:")),
        "{ran:?}"
    );
    let ran = computer.run(&["replay", &broken, &good]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.output.contains("BROKEN") && ran.output.contains("PASS"),
        "{ran:?}"
    );
    assert_eq!(ran.errors, "1 passed, 0 failed, 1 broken");

    let folder = computer.session("replay-bug");
    assert_eq!(
        std::fs::read_to_string(folder.join("failure.png")).unwrap(),
        "picture"
    );
    assert!(
        std::fs::read_to_string(folder.join("failure.tree"))
            .unwrap()
            .contains("value=\"support\"")
    );
    assert!(
        !computer
            .session("replay-good")
            .join("failure.tree")
            .exists()
    );
    for name in ["replay-good", "replay-bug", "replay-broken"] {
        computer.assert_clean(name);
    }
}

/// Milliseconds that a supervisor would wait for the next file, longer than any test does.
const LONG: &str = "60000";

/// The process that ran each session. Files that shared a turn have the same one.
fn supervisors<const COUNT: usize>(computer: &Computer, names: [&str; COUNT]) -> [Value; COUNT] {
    names.map(|name| computer.state(name)["supervisor"].clone())
}

#[test]
fn several_replays_share_one_turn_but_neither_the_app_nor_its_data() {
    let computer = Computer::new("good");
    let machine = std::fs::read_to_string(computer.path(MACHINE)).unwrap();
    std::fs::write(
        computer.path(MACHINE),
        format!("{machine}break_seconds = 3\n"),
    )
    .unwrap();
    std::fs::create_dir(computer.path("other")).unwrap();
    let text = |data: &str| {
        format!(
            "start --data {data}\nexpect --id search --value \"\"\ntype {data}\nproves expect --id search --value x --timeout 0\n"
        )
    };
    let first = write(&computer, "a.replay", &text("one"));
    let same_name = write(&computer, "other/a.replay", &text("two"));
    let last = write(&computer, "b.replay", &text("three"));
    let began = Instant::now();
    let mut replay = computer.command(&["replay", &first, &same_name, &last]);
    let ran = output(replay.env("TEST_HANDOVER", LONG));
    // Nobody waits for the next file longer than it takes to come.
    assert!(began.elapsed() < Duration::from_secs(30));
    assert_eq!(
        (ran.code, ran.errors.as_str()),
        (1, "0 passed, 3 failed, 0 broken")
    );
    let names = ["replay-a", "replay-a-2", "replay-b"];
    let [one, two, three] = supervisors(&computer, names);
    assert!(one == two && two == three, "{one} {two} {three}");
    for (name, data) in names.into_iter().zip(["one", "two", "three"]) {
        computer.assert_clean(name);
        let tree = std::fs::read_to_string(computer.session(name).join("failure.tree")).unwrap();
        assert!(tree.contains(&format!("value=\"{data}\"")), "{tree}");
    }
    let launched =
        names.map(|name| std::fs::read(computer.session(name).join("launched")).unwrap());
    assert!(launched[0] != launched[1] && launched[1] != launched[2]);
    // The break comes after the turn.
    let ran = computer.run(&["replay", &last]);
    assert!(
        ran.errors.contains("leaving the screen to others"),
        "{ran:?}"
    );
}

#[test]
fn a_crash_in_one_replay_does_not_change_the_next_one() {
    let good = "start\ntype support\nexpect --id search --value support\n";
    // First the app crashes, then the driver.
    for (mode, click) in [("good", "click --at 13,1"), ("crash", "click --id search")] {
        let computer = Computer::new(mode);
        let crash = write(
            &computer,
            "crash.replay",
            &format!("start\nproves {click}\n"),
        );
        let good = write(&computer, "good.replay", good);
        let ran = computer.run(&["replay", &crash, &good]);
        assert_eq!(ran.code, 3);
        assert!(ran.output.contains(&format!("PASS {good}")), "{ran:?}");
        assert_eq!(ran.errors, "1 passed, 0 failed, 1 broken");
        let [one, two] = supervisors(&computer, ["replay-crash", "replay-good"]);
        assert_eq!(one, two);
        computer.assert_clean("replay-good");
    }
}

#[test]
fn a_replay_that_the_end_of_the_turn_cuts_off_runs_again_in_the_next_one() {
    let computer = Computer::new("good");
    computer.limit_sessions(5);
    let slow = "start\nexpect-fail find --id nothing --timeout 3\n";
    let files = ["a.replay", "b.replay"].map(|name| write(&computer, name, slow));
    let ran = computer.run(&["replay", &files[0], &files[1]]);
    assert_eq!(ran.code, 0, "{ran:?}");
    assert!(
        ran.output.ends_with("2 passed, 0 failed, 0 broken"),
        "{ran:?}"
    );
    assert!(
        ran.errors.contains(&format!("{} starts again", files[1])),
        "{ran:?}"
    );
    let [one, two] = supervisors(&computer, ["replay-a", "replay-b"]);
    assert_ne!(one, two);
    // Alone in its turn, a file that takes too long is broken.
    computer.limit_sessions(2);
    let ran = computer.run(&["replay", &files[0]]);
    assert_eq!(ran.code, 3);
    assert!(!ran.errors.contains("starts again"), "{ran:?}");
}

#[test]
fn a_file_can_start_a_second_session_of_its_own() {
    let computer = Computer::new("good");
    let twice = write(
        &computer,
        "twice.replay",
        "start\ntype a\nend\nstart\nexpect --id search --value \"\"\n",
    );
    let next = write(&computer, "next.replay", "start\n");
    let ran = computer.run(&["replay", &twice, &next]);
    assert_eq!(ran.code, 0, "{ran:?}");
    computer.assert_clean("replay-twice");
    computer.assert_clean("replay-next");
}

#[test]
fn a_replay_that_hangs_between_two_files_does_not_keep_the_screen() {
    let computer = Computer::new("good");
    let long = write(
        &computer,
        "long.replay",
        "start\nfind --id nothing --timeout 15\n",
    );
    let good = write(&computer, "good.replay", "start\n");
    let replay = computer
        .command(&["replay", &long, &good])
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    wait_until(|| computer.sent("replay-long").len() > 6);
    let pid = replay.id().into();
    kill("-STOP", &pid);
    computer.ok(&["--session", "replay-long", "end"]);
    wait_until(|| computer.screen_is_free());
    kill("-CONT", &pid);
    let ran = finish(replay);
    // The next file starts a turn of its own.
    assert!(ran.output.contains(&format!("PASS {good}")), "{ran:?}");
    computer.assert_clean("replay-good");
}

#[test]
fn a_replay_that_somebody_stops_ends_its_session() {
    let computer = Computer::new("good");
    let long = write(
        &computer,
        "long.replay",
        "start\nfind --id nothing --timeout 15\n",
    );
    let mut replay = computer
        .command(&["replay", &long])
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    wait_until(|| computer.sent("replay-long").len() > 6);
    replay.kill().unwrap();
    replay.wait().unwrap();
    computer.wait_until_ended("replay-long");
    computer.assert_reason("replay-long", "the command that started it was stopped");
    wait_until(|| computer.screen_is_free());
    computer.assert_clean("replay-long");
}

/// A file whose check takes a while, which keeps `replay` between this file and the one before.
fn slow_to_come(computer: &Computer) -> String {
    let path = computer.path("app/script");
    let script = std::fs::read_to_string(&path).unwrap();
    let slow = script.replace(
        "esac ;;\n    prepare)",
        "*--late*) sleep 1.5 ;; esac ;;\n    prepare)",
    );
    assert_ne!(script, slow);
    std::fs::write(path, slow).unwrap();
    write(computer, "late.replay", "start --late\n")
}

#[test]
fn a_replay_that_somebody_stops_between_two_files_frees_the_screen_at_once() {
    let computer = Computer::new("good");
    computer.limit_sessions(120);
    let late = slow_to_come(&computer);
    let first = write(&computer, "first.replay", "start\n");
    let mut replay = computer
        .command(&["replay", &first, &late])
        .env("TEST_HANDOVER", LONG)
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    wait_until(|| {
        computer.session("replay-first").join("state.json").exists()
            && computer.state("replay-first")["phase"] == "ended"
    });
    replay.kill().unwrap();
    replay.wait().unwrap();
    wait_until(|| computer.screen_is_free());
    computer.assert_clean("replay-first");
}

#[test]
fn two_replay_commands_with_the_same_file_do_not_mix_their_turns() {
    let computer = Computer::new("good");
    let late = slow_to_come(&computer);
    let same = write(&computer, "same.replay", "start\n");
    let other = write(&computer, "other.replay", "start\n");
    let first = computer
        .command(&["replay", &same, &late])
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    wait_until(|| {
        computer.session("replay-same").join("state.json").exists()
            && computer.state("replay-same")["phase"] == "ended"
    });
    let second = computer.run(&["replay", &same, &other]);
    let first = finish(first);
    assert_eq!((first.code, second.code), (0, 0), "{first:?} {second:?}");
    let [one, two, three] = supervisors(&computer, ["replay-late", "replay-same", "replay-other"]);
    assert!(one != two && two == three, "{one} {two} {three}");
}

#[test]
fn keep_leaves_the_session_of_a_replay_open() {
    let computer = Computer::new("good");
    let file = write(&computer, "open.replay", "start\n");
    computer.ok(&["replay", "--keep", &file]);
    computer.ok(&["--session", "replay-open", "tree"]);
    computer.ok(&["--session", "replay-open", "end"]);
    computer.assert_clean("replay-open");
}

#[test]
fn one_command_runs_several_steps_until_one_fails() {
    let computer = Computer::new("good");
    let output = computer.ok(&[
        "steps",
        "start",
        "click --id search",
        "type 'code rev'",
        "let TEXT = find --id search --field value",
        "equal $TEXT 'code rev'",
        "expect --id search --value 'code rev' --field id",
    ]);
    assert!(
        output.ends_with("\nclicked 20,20, app in front\napp in front\nsearch"),
        "{output}"
    );
    let ran = computer.run(&["steps", "key a", "expect --id nothing --timeout 0", "key b"]);
    assert_eq!((ran.code, ran.output.as_str()), (1, "app in front"));
    assert!(
        ran.errors
            .starts_with("Step 2 failed: expect --id nothing --timeout 0\nNo such element"),
        "{ran:?}"
    );
    for step in ["steps 'key b'", "let A = --session other key b"] {
        let ran = computer.run(&["steps", step]);
        assert_eq!(ran.code, 2, "{ran:?}");
    }
    let keys = computer.sent("default");
    assert_eq!(
        keys.iter()
            .filter(|command| command["action"] == "key")
            .count(),
        1
    );
    computer.ok(&["end"]);
}

#[test]
fn a_supervisor_that_somebody_kills_during_a_replay_breaks_the_file() {
    let computer = Computer::new("good");
    let file = write(
        &computer,
        "long.replay",
        "start\nproves find --id nothing --timeout 15\n",
    );
    let good = write(&computer, "good.replay", "start\n");
    let replay = computer
        .command(&["replay", &file, &good])
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    wait_until(|| computer.session("replay-long").join("launched").exists());
    let began = Instant::now();
    kill("-KILL", &computer.state("replay-long")["supervisor"]);
    // The driver quits the app although the replay, the parent of the supervisor, still runs.
    wait_until(|| computer.running().is_empty());
    let ran = finish(replay);
    assert_eq!(ran.code, 3);
    assert!(ran.output.contains("BROKEN"), "{ran:?}");
    // The next file has a supervisor of its own.
    assert!(ran.output.contains(&format!("PASS {good}")), "{ran:?}");
    assert!(began.elapsed() < Duration::from_secs(8));
}

#[test]
fn a_misspelt_or_ambiguous_step_can_not_confirm_a_bug() {
    let computer = Computer::new("obstacles");
    for step in [
        "key cmdd+n",
        "click --id save --hold comand",
        "click --name Delete",
    ] {
        let file = write(
            &computer,
            "unclear.replay",
            &format!("start\nproves {step}\n"),
        );
        let ran = computer.run(&["replay", &file]);
        assert_eq!(ran.code, 3, "{step}");
        assert!(ran.output.contains("BROKEN"), "{step}: {ran:?}");
    }
}

#[test]
fn a_replay_with_help_in_it_is_broken_and_ends_its_session() {
    let computer = Computer::new("good");
    let file = write(&computer, "help.replay", "start\nfind --help\n");
    let ran = computer.run(&["replay", &file]);
    assert_eq!(ran.code, 3);
    assert!(ran.output.starts_with("BROKEN"), "{ran:?}");
    computer.assert_clean("replay-help");
}

#[test]
fn a_replay_leaves_a_running_session_of_the_same_name_alone() {
    let computer = Computer::new("good");
    computer.ok(&["--session", "replay-good", "start"]);
    let file = write(&computer, "good.replay", "start\n");
    let ran = computer.run(&["replay", &file]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.output.contains("another replay with this name runs"),
        "{ran:?}"
    );
    computer.ok(&["--session", "replay-good", "tree"]);
    computer.ok(&["--session", "replay-good", "end"]);
}

#[test]
fn build_builds_the_driver_and_the_app() {
    let computer = Computer::new("good");
    assert_eq!(computer.ok(&["build"]), "built the driver and the app");
    assert!(computer.path("built").exists());
    std::fs::write(
        computer.path("driver/driver.toml"),
        "build = ['false']\nrun = []\nprograms = '.'\ncopies = []\nother_app = 'desktop'\n",
    )
    .unwrap();
    assert_eq!(computer.run(&["build"]).code, 1);
}

#[test]
fn the_help_names_the_commands_of_the_app() {
    // The real program, with the real limits.
    let computer = Computer::new("good");
    let help = output(
        Command::new(env!("CARGO_BIN_EXE_ui-explorer"))
            .arg("--help")
            .env("HOME", computer.home.path())
            .env("UI_EXPLORER_SETTINGS", computer.path("app/explorer.toml")),
    );
    let help = help.output;
    assert!(help.contains("data       print the data"), "{help}");
    assert!(help.contains("Exit codes"), "{help}");
}
