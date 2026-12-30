//! A driver without a screen, for the tests in `tests/sessions`. Its app is this same program at another path.
//!
//! The first argument says how it misbehaves, the second is the session folder.

use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, SystemTime};

use serde_json::{Value, json};

const POLL: Duration = Duration::from_millis(5);
/// The look at the elements that no longer finds the closing dialog. The first one belongs to the launch.
const CLOSED: u32 = 5;

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    match arguments.as_slice() {
        [mode, folder] => Driver {
            mode: mode.clone(),
            folder: folder.into(),
            app: None,
            text: String::new(),
            front: true,
            busy: 0,
            looks: 0,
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
    /// Whether the app is in front.
    front: bool,
    /// How many times it can't read the elements.
    busy: u32,
    /// How many times it read the elements.
    looks: u32,
}

impl Driver {
    fn run(mut self) {
        let settings = read(&self.folder.join("driver.json")).expect("driver.json");
        let deadline = settings["deadline"].as_f64().unwrap_or(f64::INFINITY);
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
            ("copy", "launch") if command["alone"] == true => {
                json!({"fatal": "another copy of the app runs"})
            }
            // The copy starts after the session.
            ("late copy", "key") if command["alone"] == true => {
                json!({"error": "another copy of the app would get this key too"})
            }
            (mode, "launch") => {
                let program = if mode == "wrong" {
                    format!("{app}-installed")
                } else {
                    app.into()
                };
                let child = Command::new(program)
                    .stdin(Stdio::null())
                    // The system starts real apps, so they don't belong to the driver's group.
                    .process_group(0)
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
            // This click crashes the app.
            (_, "click") if command["x"] == 13.0 => {
                self.quit_app();
                json!({"error": "the app isn't running"})
            }
            ("dialog", "status") => json!({"result": {"front": true, "dialog": "Installer"}}),
            // A failed click that leaves another app in front.
            (_, "click") if command["x"] == 0.0 => {
                self.front = false;
                json!({"error": "nothing there"})
            }
            (_, "key" | "type") if !self.front && command["background"] != true => {
                json!({"error": "another app would get this"})
            }
            (_, "terminate") => {
                self.quit_app();
                json!({"result": {}})
            }
            (_, "type") => {
                self.text += command["text"].as_str().expect("text");
                json!({"result": {"front": self.front}})
            }
            (_, "front") => {
                self.front = command["other"] == false;
                json!({"result": {"front": self.front}})
            }
            // The app's global shortcut brings it forward.
            (_, "key") if command["background"] == true => {
                self.front = true;
                json!({"result": {"front": true}})
            }
            (_, "clipboard") if self.text.is_empty() => json!({"result": {}}),
            (_, "clipboard") => json!({"result": {"text": self.text}}),
            (_, "screenshot") => {
                std::fs::write(command["path"].as_str().expect("a path"), "picture")
                    .expect("a picture");
                json!({"result": {}})
            }
            ("no video", "video") => json!({"error": "macOS refused"}),
            // The recording takes longer than the rest of the turn.
            (_, "video") if self.folder.ends_with("replay-slow-video") => {
                while !self.folder.join("end").exists() {
                    std::thread::sleep(POLL);
                }
                json!({"error": "the session ended"})
            }
            (_, "video") => {
                std::fs::write(command["video"].as_str().expect("a path"), "video")
                    .expect("a video");
                json!({"result": {}})
            }
            // Leaves the app busy.
            (_, "scroll") => {
                self.busy = command["dy"].as_f64().map_or(0, |times| times as u32);
                json!({"result": {"front": self.front}})
            }
            (_, "tree") if self.busy > 0 => {
                self.busy -= 1;
                json!({"error": "the app is busy"})
            }
            ("obstacles", "tree") => {
                self.looks += 1;
                let mut elements = vec![
                    json!({"role": "TextField", "id": "search", "frame": [0, 0, 10, 10]}),
                    json!({"role": "Button", "id": "save", "disabled": true, "frame": [20, 0, 10, 10]}),
                    json!({"role": "Button", "id": "first", "label": "Delete", "frame": [40, 0, 10, 10]}),
                    json!({"role": "Button", "id": "second", "label": "Delete", "frame": [60, 0, 10, 10]}),
                    json!({"role": "Button", "id": "covered", "frame": [0, 20, 10, 10]}),
                    json!({"role": "Popover", "id": "help", "frame": [0, 20, 10, 10]}),
                    json!({"role": "Button", "id": "free soon", "frame": [0, 40, 10, 10]}),
                ];
                // The closing dialog pushes this one down.
                let y = if self.looks < CLOSED { 0 } else { 60 };
                elements.push(json!({"role": "Button", "id": "pushed", "frame": [80, y, 10, 10]}));
                if self.looks < CLOSED {
                    elements
                        .push(json!({"role": "Dialog", "id": "closing", "frame": [0, 40, 10, 10]}));
                }
                json!({"result": {"role": "Window", "frame": [0, 0, 100, 100], "children": elements}})
            }
            (mode, "tree") => {
                let panel = if mode == "panel" && self.text.len() < 2 {
                    "panel"
                } else {
                    ""
                };
                json!({"result": {"role": "Window", "title": "Notes", "id": panel, "frame": [0, 0, 100, 100], "children": [
                {"role": "TextField", "id": "search", "value": self.text, "frame": [10, 10, 20, 20]},
                {"role": "Button", "id": "hidden", "frame": [10, 200, 20, 20]}]}})
            }
            _ => json!({"result": {"front": self.front}}),
        }
    }

    fn quit_app(&mut self) {
        // Another copy of the app belongs to somebody else.
        if self.mode == "wrong" {
            return;
        }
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
