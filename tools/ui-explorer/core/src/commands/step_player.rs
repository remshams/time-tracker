//! Runs the steps of `steps` and `replay` in a session.

use std::collections::BTreeMap;
use std::ffi::OsString;

use super::{Command, Control, Explorer, usage};
use crate::replay::Player;
use crate::session::Session;
use crate::shared_turn::SharedTurn;
use crate::{Failure, Result};

/// Runs steps as the command line would.
pub struct StepPlayer<'a> {
    pub explorer: &'a Explorer,
    pub session: Session,
    pub shared: Option<&'a SharedTurn>,
    pub video: bool,
}

impl Player for StepPlayer<'_> {
    fn names(&self) -> BTreeMap<String, String> {
        let mut names = self.explorer.settings.replay_variables.clone();
        names.insert(
            "SESSION_DIR".into(),
            self.session.folder.display().to_string(),
        );
        names
    }

    fn run(&self, words: &[String]) -> Result<String> {
        if words.iter().take(1).any(|word| word.starts_with('-')) {
            return Err(Failure::Usage(
                "A step begins with its command. All steps use the same session.".into(),
            ));
        }
        let line = self
            .explorer
            .parse(words.iter().map(OsString::from).collect())
            .map_err(|error| usage(&error))?;
        match line.command {
            Command::Start { options } => {
                self.explorer
                    .start(&self.session, options, self.shared, self.video)
            }
            Command::Steps { .. } | Command::Replay { .. } => Err(Failure::Usage(
                "`steps` and `replay` can't be a step themselves.".into(),
            )),
            command => {
                if needs_pause(self.video, &command) {
                    std::thread::sleep(self.explorer.limits.video_pause);
                }
                self.explorer.execute(&self.session, command)
            }
        }
    }

    fn taken(&self) -> bool {
        self.session.supervised().unwrap_or(false)
    }

    fn is_ending(&self) -> bool {
        self.session.end_requested().is_some()
    }

    fn cut_off(&self) -> bool {
        // Without the first check, the state could be an old one, because this session never began.
        self.shared
            .is_some_and(|shared| shared.ends_with(&self.session))
            && self.session.state().is_ok_and(|state| state.cut_off)
    }

    fn video(&self) -> Option<String> {
        self.video.then(|| {
            // The last state needs its time in the video too.
            std::thread::sleep(self.explorer.limits.video_pause);
            let saved = self.session.require_ready();
            match saved.and_then(|()| self.explorer.app(&self.session).finish_video()) {
                Ok(path) => format!("saved {path}"),
                Err(failure) => format!("no video: {}", failure.text()),
            }
        })
    }

    fn evidence(&self) -> Vec<String> {
        let picture = self.session.file("failure.png").display().to_string();
        let tree = self.session.file("failure.tree");
        let shot = self.run(&["shot".into(), picture]);
        let lines = self
            .run(&["tree".into(), "--all".into()])
            .and_then(|lines| {
                Ok(std::fs::write(&tree, lines + "\n").map(|()| tree.display().to_string())?)
            });
        [shot, lines]
            .into_iter()
            .map(|saved| match saved {
                Ok(path) => format!("saved {path}"),
                Err(failure) => format!("not saved: {}", failure.text()),
            })
            .collect()
    }
}

/// Somebody who watches a video can only follow the steps with a pause before each input.
fn needs_pause(video: bool, command: &Command) -> bool {
    let Command::Control(control) = command else {
        return false;
    };
    let only_looks = matches!(
        **control,
        Control::Tree { .. } | Control::Find { .. } | Control::Shot { .. } | Control::Clipboard
    );
    video && !only_looks
}

#[cfg(test)]
mod tests {
    use clap::Parser;

    use super::*;
    use crate::commands::Line;

    #[test]
    fn only_input_waits_and_only_for_a_video() {
        for (video, words, expected) in [
            (true, ["key", "a"], true),
            (true, ["find", "--id=a"], false),
            (true, ["shot", "a.png"], false),
            (true, ["requests", "all"], false),
            (false, ["key", "a"], false),
        ] {
            let line = Line::try_parse_from(["explore"].into_iter().chain(words));
            assert_eq!(needs_pause(video, &line.unwrap().command), expected);
        }
    }
}
