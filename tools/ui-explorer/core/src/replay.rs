//! Replays: files of steps that anyone can run again.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use crate::commands::Explorer;
use crate::session::Session;
use crate::{Failure, Result};

pub const HELP: &str = "\
Run steps from files, each file in a session of its own.

A replay file records one finding, or one check of the tool itself:

    # The search finds a task by a part of its name.
    start --data many
    key cmd+f
    type support
    proves expect --role Button --contains \"Support inbox\"

Each line is a command without the program and the session. The first one must be `start`. Besides the commands, a line
can be:

    let NAME = <command>     keeps the command's output as $NAME for later lines
    expect <find options>    waits for an element, like `find`
    expect-gone <options>    waits until no element matches, like `find --gone`
    expect-fail <command>    passes when the command fails, but not on a usage error or without a session
    equal <a> <b>            compares two words after the $ names are filled in
    proves <line>            marks the step whose failure proves the bug

$SESSION_DIR is the session's folder, and the app's explorer.toml can define more names. Write the expectations for the
correct behavior: a replay of an open bug fails, and passes once the bug is fixed.

A file with a `proves` line reports the bug only when that step fails. A failure before it means that the file is broken
and says nothing about the bug. Without such a line, every failure after `start` counts. When a step fails while the
session runs, the session folder gets a screenshot, failure.png, and the element tree, failure.tree.

Each session waits for the screen, takes at most eight minutes and leaves the screen to others for a minute before the
next one. Exits with 1 when a file failed, and with 3 when a file is broken.";

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum Verdict {
    Passed,
    Failed,
    /// It says nothing about the app.
    Broken,
}

#[derive(Debug, PartialEq)]
struct Step {
    number: usize,
    line: String,
    /// The rest of a `proves` line, or the whole line.
    words: Vec<String>,
    proves: bool,
}

/// Runs the steps. The tests replace the real program.
trait Player {
    fn run(&self, words: &[String]) -> Result<String>;
    /// Whether somebody else uses the session of the same name.
    fn taken(&self) -> bool;
    /// Saves what the screen shows now, and says where.
    fn evidence(&self) -> Vec<String>;
}

struct Real<'a> {
    explorer: &'a Explorer,
    session: Session,
}

impl Player for Real<'_> {
    fn run(&self, words: &[String]) -> Result<String> {
        self.explorer.run(&self.session, words)
    }

    fn taken(&self) -> bool {
        self.session.supervised().unwrap_or(false)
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

/// Runs the files one after the other.
pub fn run(explorer: &Explorer, files: &[PathBuf], keep: bool) -> Result<String> {
    let mut verdicts = Vec::new();
    for path in files {
        let (verdict, report) = replay(explorer, path, keep);
        // Each file takes a while, so its result doesn't wait for the others.
        println!("{report}");
        verdicts.push(verdict);
    }
    summary(&verdicts)
}

fn summary(verdicts: &[Verdict]) -> Result<String> {
    let count = |wanted| {
        verdicts
            .iter()
            .filter(|&&verdict| verdict == wanted)
            .count()
    };
    let text = format!(
        "{} passed, {} failed, {} broken",
        count(Verdict::Passed),
        count(Verdict::Failed),
        count(Verdict::Broken)
    );
    match verdicts.iter().max() {
        Some(Verdict::Broken) => Err(Failure::Over(text)),
        Some(Verdict::Failed) => Err(Failure::Failed(text)),
        _ => Ok(text),
    }
}

fn replay(explorer: &Explorer, path: &Path, keep: bool) -> (Verdict, String) {
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let prepared = Session::new(&explorer.sessions, &format!("replay-{stem}"))
        .and_then(|session| Ok((session, parse(&std::fs::read_to_string(path)?)?)));
    let (session, steps) = match prepared {
        Ok(prepared) => prepared,
        Err(failure) => {
            return (
                Verdict::Broken,
                format!("BROKEN {}: {}", path.display(), failure.text()),
            );
        }
    };
    let mut names = explorer.settings.replay_variables.clone();
    names.insert("SESSION_DIR".into(), session.folder.display().to_string());
    play(
        &Real { explorer, session },
        &path.display().to_string(),
        &steps,
        names,
        keep,
    )
}

fn parse(text: &str) -> Result<Vec<Step>> {
    let mut steps = Vec::new();
    for (index, line) in text.lines().enumerate() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let number = index + 1;
        let mut words = shlex::split(line).ok_or_else(|| {
            Failure::Usage(format!("line {number} has an unclosed quote: {line}"))
        })?;
        let proves = words.first().is_some_and(|word| word == "proves");
        if proves {
            words.remove(0);
        }
        if words.is_empty() {
            return Err(Failure::Usage(format!(
                "line {number} has no command: {line}"
            )));
        }
        steps.push(Step {
            number,
            line: line.into(),
            words,
            proves,
        });
    }
    match steps.first() {
        Some(Step {
            words,
            proves: false,
            ..
        }) if words[0] == "start" => Ok(steps),
        _ => Err(Failure::Usage("the first command must be `start`".into())),
    }
}

fn play(
    player: &dyn Player,
    path: &str,
    steps: &[Step],
    mut names: BTreeMap<String, String>,
    keep: bool,
) -> (Verdict, String) {
    if player.taken() {
        return (
            Verdict::Broken,
            format!("BROKEN {path}: another replay with this name runs"),
        );
    }
    let marked = steps.iter().any(|step| step.proves);
    let mut result = (Verdict::Passed, format!("PASS {path}"));
    for (index, step) in steps.iter().enumerate() {
        let Err(failure) = run_step(player, &step.words, &mut names) else {
            continue;
        };
        let runs = matches!(failure, Failure::Failed(_));
        // Without a running app, no expectation was tested.
        let says_something = runs && index > 0 && (step.proves || !marked);
        let (verdict, word) = match (says_something, step.proves) {
            (true, true) => (Verdict::Failed, "BUG CONFIRMED"),
            (true, false) => (Verdict::Failed, "FAIL"),
            _ => (Verdict::Broken, "BROKEN"),
        };
        let mut lines = vec![
            format!("{word} {path}:{}: {}", step.number, step.line),
            failure.text().into(),
        ];
        if runs {
            lines.extend(player.evidence());
        }
        result = (verdict, lines.join("\n").replace('\n', "\n     "));
        break;
    }
    if !keep && let Err(failure) = player.run(&["end".into()]) {
        // The next file's session cleans up too, so this doesn't change the result.
        eprintln!(
            "The session of {path} didn't end properly: {}",
            failure.text()
        );
    }
    result
}

fn run_step(
    player: &dyn Player,
    words: &[String],
    names: &mut BTreeMap<String, String>,
) -> Result<()> {
    let words: Vec<_> = words.iter().map(|word| fill_in(word, names)).collect();
    let usage = |text: &str| Err(Failure::Usage(format!("write `{text}`")));
    let command = |words: &[&str], rest: &[String]| {
        let words: Vec<_> = words
            .iter()
            .map(ToString::to_string)
            .chain(rest.iter().cloned())
            .collect();
        player.run(&words)
    };
    match (words[0].as_str(), &words[1..]) {
        ("let", [name, equals, rest @ ..]) if equals == "=" && !rest.is_empty() => {
            let output = player.run(rest)?;
            names.insert(name.clone(), output.trim().into());
        }
        ("let", _) => return usage("let NAME = <command>"),
        ("equal", [one, other]) => {
            if one != other {
                return Err(Failure::Failed(format!("{one:?} is not {other:?}")));
            }
        }
        ("equal", _) => return usage("equal <a> <b>"),
        ("expect-fail", []) => return usage("expect-fail <command>"),
        ("expect-fail", rest) => match player.run(rest) {
            Ok(output) => {
                return Err(Failure::Failed(format!(
                    "expected a failure, got: {}",
                    output.trim()
                )));
            }
            Err(Failure::Failed(_)) => {}
            Err(failure) => return Err(failure),
        },
        ("expect", rest) => drop(command(&["find"], rest)?),
        ("expect-gone", rest) => drop(command(&["find", "--gone"], rest)?),
        _ => drop(player.run(&words)?),
    }
    Ok(())
}

/// Replaces `$NAME` and `${NAME}`. An unknown name stays as it is, and `$$` is a dollar sign.
fn fill_in(text: &str, names: &BTreeMap<String, String>) -> String {
    let mut result = String::new();
    let mut rest = text;
    while let Some((before, after)) = rest.split_once('$') {
        result += before;
        if let Some(after) = after.strip_prefix('$') {
            result.push('$');
            rest = after;
            continue;
        }
        let braced = after
            .strip_prefix('{')
            .and_then(|inner| inner.split_once('}'));
        let (name, after_name) = braced.unwrap_or_else(|| {
            let end = after
                .find(|character: char| !character.is_ascii_alphanumeric() && character != '_');
            after.split_at(end.unwrap_or(after.len()))
        });
        match names.get(name) {
            Some(value) => {
                result += value;
                rest = after_name;
            }
            None => {
                result.push('$');
                rest = after;
            }
        }
    }
    result + rest
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;
    use std::cell::RefCell;

    /// Answers the steps with these results and remembers what it was asked to run.
    #[derive(Default)]
    struct Fake {
        results: RefCell<Vec<Result<String>>>,
        calls: RefCell<Vec<String>>,
        taken: bool,
    }

    impl Player for Fake {
        fn run(&self, words: &[String]) -> Result<String> {
            self.calls.borrow_mut().push(words.join(" "));
            if words == ["end"] {
                Ok(String::new())
            } else {
                self.results.borrow_mut().remove(0)
            }
        }

        fn taken(&self) -> bool {
            self.taken
        }

        fn evidence(&self) -> Vec<String> {
            self.calls.borrow_mut().push("evidence".into());
            vec!["saved failure.png".into()]
        }
    }

    fn passed(output: &str) -> Result<String> {
        Ok(output.into())
    }

    fn failed() -> Result<String> {
        Err(Failure::Failed("no such element".into()))
    }

    fn over() -> Result<String> {
        Err(Failure::Over("the session ended".into()))
    }

    fn replay(text: &str, results: Vec<Result<String>>) -> (Verdict, String, Vec<String>) {
        let fake = Fake {
            results: results.into(),
            ..Fake::default()
        };
        let (verdict, report) = play(&fake, "case", &parse(text).unwrap(), BTreeMap::new(), false);
        (verdict, report, fake.calls.into_inner())
    }

    #[test]
    fn a_file_passes_when_every_expectation_holds() {
        let text = "# A comment\nstart\n\nlet STATE = data state\nequal $STATE idle\nexpect-gone --id x\nexpect-fail find --id x";
        let (verdict, report, calls) = replay(
            text,
            vec![passed(""), passed("idle\n"), passed("gone"), failed()],
        );
        assert_eq!((verdict, report.as_str()), (Verdict::Passed, "PASS case"));
        assert_eq!(
            calls,
            [
                "start",
                "data state",
                "find --gone --id x",
                "find --id x",
                "end"
            ]
        );
    }

    #[test]
    fn without_a_marked_step_every_failure_after_the_start_fails_the_file() {
        let (verdict, report, calls) = replay(
            "start\nexpect --name Wrong\nkey a",
            vec![passed(""), failed()],
        );
        assert_eq!(verdict, Verdict::Failed);
        assert_eq!(
            report,
            "FAIL case:2: expect --name Wrong\n     no such element\n     saved failure.png"
        );
        assert_eq!(calls, ["start", "find --name Wrong", "evidence", "end"]);
        assert_eq!(
            replay("start\nequal a b", vec![passed("")]).0,
            Verdict::Failed
        );
        assert_eq!(
            replay("start\nexpect-fail find", vec![passed(""), passed("found")]).0,
            Verdict::Failed
        );
    }

    #[test]
    fn only_the_marked_step_confirms_the_bug() {
        let text = "start\nexpect --id dialog\nproves expect-gone --id dialog\nkey a";
        let (verdict, report, calls) = replay(text, vec![passed(""), failed()]);
        assert_eq!(verdict, Verdict::Broken);
        assert!(report.starts_with("BROKEN case:2:"), "{report}");
        assert!(calls.contains(&"evidence".into()));
        let (verdict, report, _) = replay(text, vec![passed(""), passed(""), failed()]);
        assert_eq!(verdict, Verdict::Failed);
        assert!(
            report.starts_with("BUG CONFIRMED case:3: proves expect-gone --id dialog"),
            "{report}"
        );
        assert_eq!(
            replay(text, vec![passed(""), passed(""), passed(""), failed()]).0,
            Verdict::Broken
        );
        assert_eq!(
            replay(text, vec![passed(""), passed(""), passed(""), passed("")]).0,
            Verdict::Passed
        );
    }

    #[test]
    fn a_session_that_is_gone_breaks_the_file_instead_of_failing_or_passing_it() {
        for line in [
            "expect --name Stop",
            "expect-fail find --name Stop",
            "proves expect --name Stop",
        ] {
            let (verdict, _, calls) = replay(&format!("start\n{line}"), vec![passed(""), over()]);
            assert_eq!(verdict, Verdict::Broken, "{line}");
            assert!(!calls.contains(&"evidence".into()));
        }
    }

    #[test]
    fn an_app_that_does_not_start_breaks_the_file() {
        assert_eq!(replay("start", vec![failed()]).0, Verdict::Broken);
    }

    #[test]
    fn a_misspelt_command_can_not_pass_as_an_expected_failure() {
        let usage = Err(Failure::Usage("unknown command".into()));
        assert_eq!(
            replay("start\nexpect-fail fnid", vec![passed(""), usage]).0,
            Verdict::Broken
        );
        for line in ["let A B", "let A =", "equal a", "expect-fail"] {
            assert_eq!(
                replay(&format!("start\n{line}"), vec![passed("")]).0,
                Verdict::Broken,
                "{line}"
            );
        }
    }

    #[test]
    fn a_file_must_begin_with_start_and_close_its_quotes() {
        for text in [
            "",
            "key a",
            "proves start",
            "start\ntype \"open",
            "start\nproves",
        ] {
            assert!(parse(text).is_err(), "{text}");
        }
        assert_eq!(
            parse("start\ntype \"code rev\"").unwrap()[1].words,
            ["type", "code rev"]
        );
    }

    #[test]
    fn a_running_session_of_the_same_name_stays_untouched() {
        let fake = Fake {
            taken: true,
            ..Fake::default()
        };
        let (verdict, _) = play(
            &fake,
            "case",
            &parse("start").unwrap(),
            BTreeMap::new(),
            false,
        );
        assert_eq!(verdict, Verdict::Broken);
        assert_eq!(fake.calls.into_inner(), Vec::<String>::new());
    }

    #[test]
    fn keep_leaves_the_session_running() {
        let fake = Fake {
            results: vec![passed("")].into(),
            ..Fake::default()
        };
        play(
            &fake,
            "case",
            &parse("start").unwrap(),
            BTreeMap::new(),
            true,
        );
        assert_eq!(fake.calls.into_inner(), ["start"]);
    }

    #[test]
    fn the_worst_file_decides_the_exit_code() {
        use Verdict::{Broken, Failed, Passed};
        assert_eq!(
            summary(&[Passed]),
            Ok("1 passed, 0 failed, 0 broken".into())
        );
        assert_eq!(
            summary(&[Failed, Passed, Failed]),
            Err(Failure::Failed("1 passed, 2 failed, 0 broken".into()))
        );
        assert_eq!(
            summary(&[Broken, Failed]),
            Err(Failure::Over("0 passed, 1 failed, 1 broken".into()))
        );
    }

    #[test]
    fn names_fill_in_with_and_without_braces() {
        let names = BTreeMap::from([("W".into(), "7".into()), ("A_1".into(), "x".into())]);
        for (text, expected) in [
            ("row.$W", "row.7"),
            ("${W}th $A_1.", "7th x."),
            ("$W$W", "77"),
            ("$OTHER ${OTHER} $", "$OTHER ${OTHER} $"),
            ("$$W", "$W"),
            ("${W", "${W"),
        ] {
            assert_eq!(fill_in(text, &names), expected, "{text}");
        }
    }

    proptest! {
        #[test]
        fn text_without_a_dollar_sign_stays_the_same(text in "[^$]*") {
            prop_assert_eq!(fill_in(&text, &BTreeMap::from([("A".into(), "x".into())])), text);
        }

        #[test]
        fn a_value_comes_back_exactly_even_when_it_looks_like_a_name(value in ".*[$A]?.*") {
            prop_assert_eq!(fill_in("<$A>", &BTreeMap::from([("A".into(), value.clone())])), format!("<{value}>"));
        }
    }
}
