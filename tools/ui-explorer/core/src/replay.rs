//! Replays: files of steps that anyone can run again.

use std::collections::BTreeMap;
use std::path::PathBuf;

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

    let NAME = <command>     keeps the command's output as $NAME for later lines. $$ is a dollar sign
    expect <find options>    waits for an element, like `find`
    expect-gone <options>    waits until no element matches, like `find --gone`
    expect-fail <command>    passes when the command fails, but not when the tool can't run it
    equal <a> <b>            compares two words after the $ names are filled in
    proves <line>            marks the step whose failure proves the bug

$SESSION_DIR is the session's folder, and the app's explorer.toml can define more names. Write the expectations for the
correct behavior: a replay of an open bug fails, and passes once the bug is fixed.

A file with a `proves` line reports the bug only when that step fails. A failure before it means that the file is broken
and says nothing about the bug. So does a step that the tool itself can't do, for example because the app crashed or
another app is in front. Without a `proves` line, every other failure after `start` counts. When a step fails, the
session folder gets a screenshot, failure.png, and the element tree, failure.tree, unless the step was misspelt.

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

/// Runs the steps of one file in a session.
pub trait Player {
    /// What the steps can use as `$NAME`.
    fn names(&self) -> BTreeMap<String, String>;
    fn run(&self, words: &[String]) -> Result<String>;
    /// Whether somebody else uses the session of the same name.
    fn taken(&self) -> bool;
    /// Saves what the screen shows now, and says where.
    fn evidence(&self) -> Vec<String>;
}

/// Runs the files one after the other. `player` gets the name of each file without its folder and ending.
pub fn run<P: Player>(
    files: &[PathBuf],
    keep: bool,
    player: &dyn Fn(&str) -> Result<P>,
) -> Result<String> {
    let mut verdicts = Vec::new();
    for path in files {
        let name = path.display().to_string();
        let stem = path.file_stem().unwrap_or_default().to_string_lossy();
        let prepared =
            player(&stem).and_then(|player| Ok((player, parse(&std::fs::read_to_string(path)?)?)));
        let (verdict, report) = match prepared {
            Ok((player, steps)) => play(&player, &name, &steps, keep),
            Err(failure) => (
                Verdict::Broken,
                format!("BROKEN {name}: {}", failure.text()),
            ),
        };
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

fn play(player: &dyn Player, path: &str, steps: &[Step], keep: bool) -> (Verdict, String) {
    let mut names = player.names();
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
        // Every other failure means that no expectation was tested.
        let tested = matches!(failure, Failure::Failed(_));
        let says_something = tested && index > 0 && (step.proves || !marked);
        let (verdict, word) = match (says_something, step.proves) {
            (true, true) => (Verdict::Failed, "BUG CONFIRMED"),
            (true, false) => (Verdict::Failed, "FAIL"),
            _ => (Verdict::Broken, "BROKEN"),
        };
        let mut lines = vec![
            format!("{word} {path}:{}: {}", step.number, step.line),
            failure.text().into(),
        ];
        if tested || matches!(failure, Failure::Blocked(_)) {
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
    let words = words
        .iter()
        .map(|word| fill_in(word, names))
        .collect::<Result<Vec<_>>>()?;
    let usage = |text: &str| Err(Failure::Usage(format!("write `{text}`")));
    let find = |more: &[&str], rest: &[String]| {
        let words = ["find"].iter().chain(more).map(ToString::to_string);
        player.run(&words.chain(rest.iter().cloned()).collect::<Vec<_>>())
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
        ("expect", rest) => drop(find(&[], rest)?),
        ("expect-gone", rest) => drop(find(&["--gone"], rest)?),
        _ => drop(player.run(&words)?),
    }
    Ok(())
}

/// Replaces `$NAME` and `${NAME}`. `$$` is a dollar sign, and one before anything but a letter or an underscore
/// stays as it is.
fn fill_in(text: &str, names: &BTreeMap<String, String>) -> Result<String> {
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
        if !name.starts_with(|character: char| character.is_ascii_alphabetic() || character == '_')
        {
            result.push('$');
            rest = after;
            continue;
        }
        result += names.get(name).ok_or_else(|| {
            Failure::Usage(format!(
                "nothing is called ${name}. Write $$ for a dollar sign"
            ))
        })?;
        rest = after_name;
    }
    Ok(result + rest)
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
        fn names(&self) -> BTreeMap<String, String> {
            BTreeMap::new()
        }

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
        let (verdict, report) = play(&fake, "case", &parse(text).unwrap(), false);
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
    fn a_step_that_the_tool_can_not_do_breaks_the_file() {
        for line in [
            "key a",
            "expect-fail find --name Stop",
            "proves expect --name Stop",
        ] {
            let blocked = Err(Failure::Blocked("the app isn't running".into()));
            let (verdict, report, calls) =
                replay(&format!("start\n{line}"), vec![passed(""), blocked]);
            assert_eq!(verdict, Verdict::Broken, "{line}");
            assert!(report.contains("isn't running"), "{report}");
            assert!(calls.contains(&"evidence".into()));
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
        for line in [
            "let A B",
            "let A =",
            "equal a",
            "expect-fail",
            "proves equal $STAET a",
        ] {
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
        let (verdict, _) = play(&fake, "case", &parse("start").unwrap(), false);
        assert_eq!(verdict, Verdict::Broken);
        assert_eq!(fake.calls.into_inner(), Vec::<String>::new());
    }

    #[test]
    fn keep_leaves_the_session_running() {
        let fake = Fake {
            results: vec![passed("")].into(),
            ..Fake::default()
        };
        play(&fake, "case", &parse("start").unwrap(), true);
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
        let names = BTreeMap::from([
            ("W".into(), "7".into()),
            ("A_1".into(), "x".into()),
            ("_b".into(), "y".into()),
        ]);
        for (text, expected) in [
            ("row.$W", "row.7"),
            ("${W}th $A_1.", "7th x."),
            ("$W$W", "77"),
            ("$_b", "y"),
            ("$5 ${} $", "$5 ${} $"),
            ("$$W", "$W"),
            ("${W", "${W"),
        ] {
            assert_eq!(fill_in(text, &names).unwrap(), expected, "{text}");
        }
        for text in ["$OTHER", "${OTHER}", "$W_", "$_W"] {
            assert!(
                matches!(fill_in(text, &names), Err(Failure::Usage(_))),
                "{text}"
            );
        }
    }

    proptest! {
        #[test]
        fn text_without_a_dollar_sign_stays_the_same(text in "[^$]*") {
            prop_assert_eq!(fill_in(&text, &BTreeMap::from([("A".into(), "x".into())])).unwrap(), text);
        }

        #[test]
        fn a_value_comes_back_exactly_even_when_it_looks_like_a_name(value in ".*[$A]?.*") {
            prop_assert_eq!(fill_in("<$A>", &BTreeMap::from([("A".into(), value.clone())])).unwrap(), format!("<{value}>"));
        }
    }
}
