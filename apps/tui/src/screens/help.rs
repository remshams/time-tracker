//! The key list that `?` opens over every screen.
//!
//! Each screen's keymap lists the keys that work in its current mode. Keys in one entry are separated by spaces.

use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::text::Line;

use crate::command::Command;
use crate::components::dialogs;

/// The keys of one entry and what they do.
pub(crate) type KeyHelp = (&'static str, &'static str);

pub(crate) const HINT: &str = "? keys";
pub(crate) const FOOTER: &str = "?/esc close · ctrl+c quit";
const TITLE: &str = " Keys that work here ";
const WIDTH: u16 = 56;

pub(crate) const ROWS: [KeyHelp; 3] = [
    ("j k ↓ ↑", "Next or previous row"),
    ("gg G", "First or last row"),
    ("ctrl+d ctrl+u", "Page down or up"),
];
pub(crate) const TABS: KeyHelp = ("tab ⇧tab", "Next or previous tab");
const QUIT_ANYWHERE: KeyHelp = ("ctrl+c", "Quit. A running timer keeps running.");

pub(crate) fn opens(key: KeyEvent) -> bool {
    key.code == KeyCode::Char('?') && key.modifiers - KeyModifiers::SHIFT == KeyModifiers::NONE
}

/// Maps a key while the list is open.
pub(crate) fn map(key: KeyEvent) -> Option<Command> {
    if key.kind != KeyEventKind::Press {
        return None;
    }
    if super::is_ctrl_c(key) {
        return Some(Command::Quit);
    }
    let closes = opens(key)
        || (key.modifiers == KeyModifiers::NONE
            && matches!(key.code, KeyCode::Esc | KeyCode::Char('q')));
    closes.then_some(Command::ToggleHelp)
}

pub(crate) fn render(frame: &mut Frame, area: Rect, mut keys: Vec<KeyHelp>) {
    keys.push(QUIT_ANYWHERE);
    let lines: Vec<_> = keys
        .iter()
        .map(|(keys, action)| Line::from(format!("{keys:<15}{action}")))
        .collect();
    let height = lines.len() as u16 + 2;
    dialogs::render_lines(frame, area, WIDTH, height, TITLE, lines);
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;

    use super::*;
    use crate::screens::{TaskListCommand, map_key};
    use crate::test_support::app_with;
    use crate::test_support::keymap::{ctrl, key, valid_input_states};
    use crate::test_support::render::{draw, draw_at, row, rows};

    /// Every key that a keymap could use, with its name in the list.
    fn candidates() -> Vec<(String, KeyEvent)> {
        let mut candidates = Vec::new();
        for character in ' '..='~' {
            let name = match character {
                ' ' => "space".to_owned(),
                // One press arms the prefix. The list names the whole sequence.
                'g' => "gg".to_owned(),
                _ => character.to_string(),
            };
            let modifier = if character.is_ascii_uppercase() {
                KeyModifiers::SHIFT
            } else {
                KeyModifiers::NONE
            };
            candidates.push((name, KeyEvent::new(KeyCode::Char(character), modifier)));
            if character.is_ascii_lowercase() {
                candidates.push((format!("ctrl+{character}"), ctrl(character)));
            }
        }
        for (name, code) in [
            ("enter", KeyCode::Enter),
            ("esc", KeyCode::Esc),
            ("tab", KeyCode::Tab),
            ("⇧tab", KeyCode::BackTab),
            ("backspace", KeyCode::Backspace),
            ("delete", KeyCode::Delete),
            ("↑", KeyCode::Up),
            ("↓", KeyCode::Down),
            ("←", KeyCode::Left),
            ("→", KeyCode::Right),
            ("home", KeyCode::Home),
            ("end", KeyCode::End),
            ("pgup", KeyCode::PageUp),
            ("pgdn", KeyCode::PageDown),
        ] {
            candidates.push((name.to_owned(), key(code)));
        }
        for (name, code) in [("⇧←", KeyCode::Left), ("⇧→", KeyCode::Right)] {
            candidates.push((name.to_owned(), KeyEvent::new(code, KeyModifiers::SHIFT)));
        }
        candidates
    }

    #[test]
    fn the_list_names_exactly_the_keys_that_work() {
        for state in valid_input_states() {
            let input = state.input();
            // Where ? is text, the list can't open.
            if map_key(input, key(KeyCode::Char('?'))) != Some(Command::ToggleHelp) {
                assert_eq!(input.help(), [], "state was {state:?}");
                continue;
            }
            let working: BTreeSet<_> = candidates()
                .into_iter()
                .filter(|(_, key)| {
                    map_key(input, *key)
                        .is_some_and(|command| !format!("{command:?}").contains("(Insert("))
                })
                .map(|(name, _)| name)
                .filter(|name| name != "?" && name != "ctrl+c")
                .collect();
            let listed: BTreeSet<_> = input
                .help()
                .iter()
                .flat_map(|(keys, _)| keys.split(' ').map(str::to_owned))
                .collect();
            assert_eq!(listed, working, "state was {state:?}");
        }
    }

    #[test]
    fn the_open_list_takes_every_key_from_the_screen() {
        let mut app = app_with(&["alpha"]);
        let question_mark = KeyEvent::new(KeyCode::Char('?'), KeyModifiers::SHIFT);
        assert_eq!(app.command_for(question_mark), Some(Command::ToggleHelp));
        app.handle(Command::ToggleHelp);
        for closing in [question_mark, key(KeyCode::Esc), key(KeyCode::Char('q'))] {
            assert_eq!(app.command_for(closing), Some(Command::ToggleHelp));
        }
        assert_eq!(app.command_for(ctrl('c')), Some(Command::Quit));
        for ignored in [key(KeyCode::Char('d')), key(KeyCode::Enter), ctrl('q')] {
            assert_eq!(app.command_for(ignored), None);
        }
        let release =
            KeyEvent::new_with_kind(KeyCode::Esc, KeyModifiers::NONE, KeyEventKind::Release);
        assert_eq!(app.command_for(release), None);

        app.handle(Command::ToggleHelp);
        assert!(matches!(
            app.command_for(key(KeyCode::Enter)),
            Some(Command::TaskList(TaskListCommand::OpenHistory))
        ));
    }

    #[test]
    fn the_whole_list_fits_the_smallest_tested_terminal() {
        let mut app = app_with(&["alpha"]);
        for command in [
            TaskListCommand::OpenSearch,
            TaskListCommand::InsertSearch('a'),
            TaskListCommand::CommitSearch,
        ] {
            app.handle(Command::TaskList(command));
        }
        app.handle(Command::ToggleHelp);
        let rows = rows(&draw_at(&app, 60, 20));
        for (keys, action) in app.app_view().help() {
            assert!(
                rows.iter()
                    .any(|row| row.contains(keys) && row.contains(action)),
                "{keys:?} is missing: {rows:#?}"
            );
        }
        assert!(rows.iter().any(|row| row.contains(QUIT_ANYWHERE.1)));
        assert_eq!(rows[19].trim_end(), FOOTER);
    }

    #[test]
    fn the_list_is_as_tall_as_its_keys_and_never_covers_the_footer() {
        let mut app = app_with(&["alpha"]);
        app.handle(Command::ToggleHelp);
        let tall = rows(&draw_at(&app, 80, 50));
        let last = tall
            .iter()
            .position(|row| row.contains(QUIT_ANYWHERE.1))
            .unwrap();
        assert!(tall[last + 1].contains('└'), "{tall:#?}");

        // A terminal too short for the list still says how to close it.
        assert_eq!(row(&draw_at(&app, 60, 12), 11).trim_end(), FOOTER);
    }

    #[test]
    fn the_hint_stands_beside_a_message_but_not_where_a_question_mark_is_text() {
        let mut app = app_with(&["alpha"]);
        assert!(row(&draw(&app), 22).trim_end().ends_with(HINT));
        app.handle(Command::TaskList(TaskListCommand::CycleOrdering));
        let status = row(&draw(&app), 22);
        assert!(status.starts_with("Sorted by"), "{status:?}");
        assert!(status.trim_end().ends_with(HINT), "{status:?}");
        app.handle(Command::TaskList(TaskListCommand::OpenAdd));
        assert!(!row(&draw(&app), 22).contains(HINT));
    }
}
