//! A driver without a screen, for the tests in `tests/sessions.rs`. Its app is this same program at another path.
//!
//! The first argument says how it misbehaves, the second is the session folder.

use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, SystemTime};

use serde_json::{Value, json};

const POLL: Duration = Duration::from_millis(5);

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    match arguments.as_slice() {
        [mode, folder] => Driver {
            mode: mode.clone(),
            folder: folder.into(),
            app: None,
            text: String::new(),
        }
        .run(),
        // The app does nothing, but it doesn't outlive the tests by much.
        _ => std::thread::sleep(Duration::from_secs(60)),
    }
}

struct Driver {
    mode: String,
    folder: PathBuf,
    app: Option<Child>,
    /// What the text field shows.
    text: String,
}

impl Driver {
    fn run(mut self) {
        let settings = read(&self.folder.join("driver.json")).expect("driver.json");
        let deadline = settings["deadline"].as_f64().expect("a deadline");
        let supervisor = settings["supervisor"].as_u64().expect("a supervisor");
        for number in 1.. {
            let command = loop {
                let over =
                    self.folder.join("end").exists() || now() >= deadline || !runs(supervisor);
                if over && self.mode != "deaf" {
                    self.quit_app();
                    return;
                }
                if let Some(command) = read(&self.folder.join(format!("command-{number}.json"))) {
                    break command;
                }
                std::thread::sleep(POLL);
            };
            let answer = self.answer(&command, settings["app"].as_str().expect("an app"));
            let file = self.folder.join(format!("answer-{number}.json"));
            std::fs::write(file.with_extension("tmp"), answer.to_string()).expect("an answer");
            std::fs::rename(file.with_extension("tmp"), file).expect("an answer");
        }
    }

    fn answer(&mut self, command: &Value, app: &str) -> Value {
        match (
            self.mode.as_str(),
            command["action"].as_str().expect("an action"),
        ) {
            ("unsafe", "launch") => json!({"fatal": "the installed app would get the input"}),
            (mode, "launch") => {
                let program = if mode == "wrong" {
                    format!("{app}-installed")
                } else {
                    app.into()
                };
                let child = Command::new(program)
                    .stdin(Stdio::null())
                    .spawn()
                    .expect("the app");
                let pid = child.id();
                self.app = Some(child);
                json!({"result": {"pid": pid}})
            }
            ("crash", "click") => std::process::exit(9),
            ("hang" | "deaf", "click") => loop {
                std::thread::sleep(POLL);
            },
            (_, "click") if command["x"] == 0.0 => json!({"error": "nothing there"}),
            (_, "terminate") => {
                self.quit_app();
                json!({"result": {}})
            }
            (_, "type") => {
                self.text += command["text"].as_str().expect("text");
                json!({"result": {"front": true}})
            }
            (_, "front") => json!({"result": {"front": command["other"] == false}}),
            (_, "clipboard") => json!({"result": {"text": "copied"}}),
            (_, "screenshot") => {
                std::fs::write(command["path"].as_str().expect("a path"), "picture")
                    .expect("a picture");
                json!({"result": {}})
            }
            (_, "tree") => {
                json!({"result": {"role": "Window", "title": "Notes", "frame": [0, 0, 100, 100], "children": [
                {"role": "TextField", "id": "search", "value": self.text, "frame": [10, 10, 20, 20]},
                {"role": "Button", "id": "hidden", "frame": [10, 200, 20, 20]}]}})
            }
            _ => json!({"result": {"front": true}}),
        }
    }

    fn quit_app(&mut self) {
        if let Some(mut app) = self.app.take() {
            app.kill().expect("the app quits");
            app.wait().expect("the app has quit");
        }
    }
}

fn read(path: &Path) -> Option<Value> {
    serde_json::from_slice(&std::fs::read(path).ok()?).ok()
}

fn runs(pid: u64) -> bool {
    let status = Command::new("kill")
        .args(["-0", &pid.to_string()])
        .stderr(Stdio::null())
        .status();
    status.is_ok_and(|status| status.success())
}

fn now() -> f64 {
    SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .expect("a clock after 1970")
        .as_secs_f64()
}
