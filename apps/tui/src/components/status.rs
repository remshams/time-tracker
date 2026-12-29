use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::text::{Line, Span};
use ratatui::widgets::Paragraph;

use crate::app::Status;
use crate::styles;

/// Renders the current status message, and the hint at the right edge when both fit.
pub(crate) fn render(
    frame: &mut Frame,
    area: Rect,
    status: &Status,
    busy_label: Option<&str>,
    hint: Option<&str>,
) {
    let message = match status {
        Status::Empty => Line::from(busy_label.unwrap_or("")),
        Status::Info(text) => Line::from(text.as_str()),
        Status::Error(text) => Line::from(vec![
            Span::styled("Error: ", styles::error_label()),
            Span::raw(text),
        ]),
    };
    if let Some(hint) = hint.map(Line::from)
        && message.width() + hint.width() < usize::from(area.width)
    {
        frame.render_widget(Paragraph::new(hint.right_aligned()), area);
    }
    frame.render_widget(Paragraph::new(message), area);
}

#[cfg(test)]
mod tests {
    use ratatui::style::{Color, Modifier};
    use ratatui::{Terminal, backend::TestBackend};

    use super::render;
    use crate::app::Status;
    use crate::command::Command;
    use crate::screens::TaskListCommand;
    use crate::test_support::app_with;
    use crate::test_support::render::{cell, draw, row};

    #[test]
    fn the_status_line_labels_errors_and_uses_default_colors() {
        let mut app = app_with(&["alpha"]);
        app.handle(Command::TaskList(TaskListCommand::OpenAdd));
        app.handle(Command::TaskList(TaskListCommand::Confirm));
        let terminal = draw(&app);
        assert!(row(&terminal, 22).contains("Error: The task name must not be empty"));
        let label = cell(&terminal, 0, 22);
        assert_eq!(label.fg, Some(Color::Red));
        assert!(label.add_modifier.contains(Modifier::BOLD));
        let message = cell(&terminal, 7, 22);
        assert_eq!(message.fg, Some(Color::Reset));
        assert!(message.add_modifier.is_empty());
    }

    #[test]
    fn the_hint_gives_way_before_it_touches_the_message() {
        for (length, shown) in [(13, true), (14, false)] {
            let status = Status::Info("x".repeat(length));
            let mut terminal = Terminal::new(TestBackend::new(20, 1)).unwrap();
            terminal
                .draw(|frame| render(frame, frame.area(), &status, None, Some("? keys")))
                .unwrap();
            let line = row(&terminal, 0);
            assert_eq!(line.contains("? keys"), shown, "{line:?}");
        }
    }

    #[test]
    fn the_idle_status_line_shows_only_the_key_hint() {
        let app = app_with(&["alpha"]);
        let terminal = draw(&app);
        assert_eq!(row(&terminal, 22).trim(), "? keys");
        let style = cell(&terminal, 0, 22);
        assert_eq!(style.fg, Some(Color::Reset));
        assert!(style.add_modifier.is_empty());
    }
}
