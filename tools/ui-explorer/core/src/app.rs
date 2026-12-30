//! The app under test: starting it, checking that input can only reach this copy of it, and running its own commands.

use std::io::Write;
use std::process::{Command, Stdio};
use std::thread::sleep;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::elements::{Aim, Screen, Wanted};
use crate::keys::Key;
use crate::limits::is_over;
use crate::session::{LAUNCHED, Prepared, Session, VIDEO};
use crate::settings::{FOLDER_VARIABLE, Settings};
use crate::{Failure, Limits, Result, processes};

/// How long an element may stay covered, out of sight or disabled, for example under a dialog that is just closing.
const FREE: f64 = 2.0;
/// How many elements an error lists.
const LISTED: usize = 20;
const POLL: Duration = Duration::from_millis(100);

pub struct App<'a> {
    pub settings: &'a Settings,
    pub session: &'a Session,
    pub limits: &'a Limits,
}

impl App<'_> {
    /// Launches the app and waits until it is ready. The driver sends no input before this returned the right process.
    pub fn launch(&self) -> Result<()> {
        let prepared: Prepared = self.session.read("prepared.json")?;
        let launched = self.drive(
            "launch",
            json!({
                "arguments": prepared.arguments,
                "environment": prepared.environment,
                "alone": !self.settings.keys.global.is_empty(),
                "video": self.session.options()?.video.then(|| self.session.file(VIDEO)),
            }),
        )?;
        self.check_process(&launched)?;
        self.drive("front", json!({"other": false}))?;
        for items in &self.settings.launch.menus {
            self.drive("menu", json!({"items": items}))?;
        }
        for wanted in &self.settings.launch.wait_for {
            self.wait_for(wanted, 0, self.settings.launch.ready.as_secs_f64())
                .map_err(|failure| match failure {
                    Failure::Failed(text) => Failure::Failed(format!(
                        "The app launched but isn't ready. Look at `tree`. {text}"
                    )),
                    other => other,
                })?;
        }
        Ok(())
    }

    /// Ends the recording since the last launch and returns its file.
    pub fn finish_video(&self) -> Result<String> {
        let video = self.session.file(VIDEO);
        self.drive("video", json!({"video": video}))?;
        Ok(video.display().to_string())
    }

    /// Sets the size of the app's window, or its default size. None when the app has no hook for it.
    pub fn resize(&self, size: Option<(f64, f64)>) -> Result<Option<Value>> {
        let prepared: Prepared = self.session.read("prepared.json")?;
        let Some(resize) = prepared.resize else {
            return Ok(None);
        };
        let size = size.unwrap_or(resize.default);
        let fields = json!({"size": size, "hook": resize.hook, "default": resize.default});
        self.drive("resize", fields).map(Some)
    }

    /// The driver checks this too. A second look costs little, and a click in the wrong copy could change real data.
    fn check_process(&self, launched: &Value) -> Result<()> {
        let pid = launched["pid"]
            .as_u64()
            .and_then(|pid| u32::try_from(pid).ok())
            .unwrap_or_default();
        let command = processes::commands()?.remove(&pid).unwrap_or_default();
        if processes::runs_from(&command, &self.settings.app) {
            return Ok(writeln!(self.session.log(LAUNCHED)?, "{pid}")?);
        }
        Err(self.session.abort(&format!(
            "the driver would control {command:?}, process {pid}, instead of {}",
            self.settings.app.display()
        )))
    }

    pub fn drive(&self, action: &str, fields: Value) -> Result<Value> {
        self.session.drive(action, fields, self.limits)
    }

    pub fn screen(&self) -> Result<Screen> {
        let root = self.drive("tree", json!({}))?;
        Ok(Screen::new(serde_json::from_value(root)?))
    }

    /// Reading the elements can fail while the app is busy changing them, so this tries again until the deadline.
    fn screen_by(&self, deadline: Instant) -> Result<Screen> {
        loop {
            match self.screen() {
                Err(Failure::Blocked(_)) if !is_over(deadline) => sleep(POLL),
                result => return result,
            }
        }
    }

    /// Waits for the `nth` element that fits. Returns the screen and the element's position on it.
    pub fn wait_for(&self, wanted: &Wanted, nth: usize, seconds: f64) -> Result<(Screen, usize)> {
        let deadline = deadline(seconds);
        loop {
            let screen = self.screen_by(deadline)?;
            let found = screen.matching(wanted);
            if let Some(&position) = found.get(nth) {
                return Ok((screen, position));
            }
            if is_over(deadline) {
                return Err(missing(seconds, found.len()));
            }
            sleep(POLL);
        }
    }

    /// Waits for the element and until it can take the input. Returns the point to aim at. Without `nth`, only one
    /// element may fit, because a click on the wrong one would go unnoticed.
    pub fn wait_for_target(
        &self,
        wanted: &Wanted,
        nth: Option<usize>,
        seconds: f64,
        aim: Aim,
    ) -> Result<(f64, f64)> {
        let deadline_to_exist = deadline(seconds);
        let mut deadline_to_be_free = None;
        loop {
            let screen = self.screen_by(deadline_to_exist)?;
            let found = screen.matching(wanted);
            if nth.is_none() && found.len() > 1 {
                // Not `Failed`, because this says nothing about the app.
                return Err(Failure::Blocked(several(&screen, &found)));
            }
            if let Some(&position) = found.get(nth.unwrap_or(0)) {
                let problem = match screen.target_point(position, aim) {
                    Ok(point) => return Ok(point),
                    Err(problem) => problem,
                };
                let until = deadline_to_be_free.get_or_insert_with(|| deadline(FREE.min(seconds)));
                if is_over(*until) {
                    return Err(Failure::Failed(format!(
                        "Can't reach {}: {problem}.",
                        screen.element(position)
                    )));
                }
            } else {
                if is_over(deadline_to_exist) {
                    return Err(missing(seconds, found.len()));
                }
                deadline_to_be_free = None;
            }
            sleep(POLL);
        }
    }

    pub fn wait_until_gone(&self, wanted: &Wanted, seconds: f64) -> Result<()> {
        let deadline = deadline(seconds);
        loop {
            let screen = self.screen_by(deadline)?;
            let Some(&position) = screen.matching(wanted).first() else {
                return Ok(());
            };
            if is_over(deadline) {
                return Err(Failure::Failed(format!(
                    "Still there after {seconds} seconds: {}",
                    screen.element(position)
                )));
            }
            sleep(POLL);
        }
    }

    /// Presses a key, unless another app would get it.
    pub fn press(&self, key: &Key) -> Result<Value> {
        let global = &self.settings.keys.global;
        let is_global = !global.is_empty() && key.holds(global);
        let background = is_global || self.takes_background_keys()?;
        let mut fields = serde_json::to_value(key)?;
        fields["background"] = background.into();
        fields["alone"] = is_global.into();
        self.drive("key", fields)
    }

    /// Types text, unless another app would get it. Over another app, each character needs a new look, because the panel
    /// that takes them can close in between.
    pub fn type_text(&self, text: &str) -> Result<Value> {
        if !self.takes_background_keys()? {
            return self.drive("type", json!({"text": text, "background": false}));
        }
        let mut result = Value::Null;
        for character in text.chars() {
            let background = self.takes_background_keys()?;
            result = self.drive("type", json!({"text": character, "background": background}))?;
        }
        Ok(result)
    }

    /// The program whose system dialog is in front of the app, if there is one.
    pub fn system_dialog(&self) -> Result<Option<String>> {
        let status = self.drive("status", Value::Null)?;
        Ok(status["dialog"].as_str().map(Into::into))
    }

    /// Whether plain keys may go out while another app is in front. An error when that app would get them: Return in a
    /// file manager renames a file. The driver looks again right before the input, because another app can come forward
    /// at any time.
    fn takes_background_keys(&self) -> Result<bool> {
        if self.drive("status", Value::Null)?["front"] == true {
            return Ok(false);
        }
        if self.screen()?.shows_one_of(&self.settings.keys.receivers) {
            return Ok(true);
        }
        Err(Failure::Blocked(format!(
            "Another app is in front and would get the keys. Use `front {}` first.",
            self.settings.name
        )))
    }

    /// Runs one of the commands that only this app has, and returns what it printed.
    pub fn run_command(&self, words: &[String]) -> Result<String> {
        let name = words.first().map_or("", String::as_str);
        let Some(command) = self.settings.commands.get(name) else {
            let known: Vec<_> = self.settings.commands.keys().map(String::as_str).collect();
            return Err(Failure::Usage(format!(
                "Unknown command {name:?}. Besides the commands in --help, this app has: {}",
                known.join(", ")
            )));
        };
        if !command.after_end {
            self.session.require_ready()?;
        } else if !self.session.folder.exists() {
            return Err(Failure::Over(format!(
                "No session {:?}. Run `start` first.",
                self.session.name
            )));
        }
        let mut script = self.settings.script(&command.run)?;
        script
            .args(&words[1..])
            .env(FOLDER_VARIABLE, &self.session.folder);
        output(script)
    }
}

/// Runs a script and returns what it printed. Its exit codes mean the same as those of this program.
pub fn output(mut script: Command) -> Result<String> {
    let output = script.stdin(Stdio::null()).output().map_err(|error| {
        Failure::Over(format!(
            "Can't start {}: {error}",
            script.get_program().display()
        ))
    })?;
    let text = String::from_utf8_lossy(&output.stdout)
        .trim_end()
        .to_owned();
    let errors = String::from_utf8_lossy(&output.stderr)
        .trim_end()
        .to_owned();
    if output.status.success() {
        if !errors.is_empty() {
            eprintln!("{errors}");
        }
        return Ok(text);
    }
    let text = format!("{text}\n{errors}").trim().to_owned();
    Err(match output.status.code() {
        Some(2) => Failure::Usage(text),
        Some(3) => Failure::Over(text),
        _ => Failure::Failed(text),
    })
}

fn missing(seconds: f64, matches: usize) -> Failure {
    Failure::Failed(format!(
        "No such element after {seconds} seconds; {matches} match."
    ))
}

/// Lists the elements with the numbers that `--nth` takes.
fn several(screen: &Screen, found: &[usize]) -> String {
    let mut lines = vec![format!(
        "{} elements match. Describe one more closely, or choose one with --nth:",
        found.len()
    )];
    let elements = found.iter().map(|&position| screen.element(position));
    lines.extend(
        elements
            .take(LISTED)
            .enumerate()
            .map(|(nth, element)| format!("  --nth {nth}: {element}")),
    );
    if found.len() > LISTED {
        lines.push(format!("  and {} more", found.len() - LISTED));
    }
    lines.join("\n")
}

fn deadline(seconds: f64) -> Instant {
    Instant::now() + Duration::try_from_secs_f64(seconds).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::elements::Node;

    fn run(script: &str) -> Result<String> {
        let mut command = Command::new("sh");
        command.args(["-c", script]);
        output(command)
    }

    #[test]
    fn a_long_list_of_matches_is_cut_off() {
        let list = |count: usize| {
            let screen = Screen::new(Node {
                children: (0..count).map(|_| Node::default()).collect(),
                ..Node::default()
            });
            let found: Vec<_> = (1..=count).collect();
            several(&screen, &found)
        };
        let whole = list(20);
        assert_eq!(whole.lines().count(), 21);
        assert!(whole.lines().last().unwrap().contains("--nth 19: "));
        let cut = list(23);
        assert!(cut.starts_with("23 elements match"), "{cut}");
        assert_eq!(cut.lines().count(), 22);
        assert_eq!(cut.lines().last(), Some("  and 3 more"));
    }

    #[test]
    fn a_script_passes_on_its_output_and_the_meaning_of_its_exit_code() {
        assert_eq!(run("printf ' a\nb\n'"), Ok(" a\nb".into()));
        assert_eq!(
            run("echo out; echo why >&2; exit 1"),
            Err(Failure::Failed("out\nwhy".into()))
        );
        assert_eq!(
            run("echo why >&2; exit 2"),
            Err(Failure::Usage("why".into()))
        );
        assert_eq!(
            run("echo why >&2; exit 3"),
            Err(Failure::Over("why".into()))
        );
        assert_eq!(
            run("echo why >&2; exit 7"),
            Err(Failure::Failed("why".into()))
        );
        assert!(matches!(
            output(Command::new("/nowhere/app")),
            Err(Failure::Over(_))
        ));
    }
}
