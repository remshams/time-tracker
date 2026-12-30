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
and says nothing about the bug. So does a step that the tool itself can't do, for example because the app crashed,
another app is in front or several elements match a click. Without a `proves` line, every other failure after `start`
counts. When a step fails, the session folder gets a screenshot, failure.png, and the element tree, failure.tree, unless
the step was misspelt.

With --video, the session folder also gets video.mp4, which shows only the app and at most its last minute. A launch in
the middle of a file starts the video again. Each input waits a moment, so that somebody can follow. This can hide a bug
that needs fast input, so look at the verdict. A video that fails changes no verdict. There is none if the app doesn't
run at the end of the file, or if another copy of it ran meanwhile, because the video could show that one. A menu of the
status item is in the video, but not the item itself.

The files share a turn on the screen, but nothing else: each one gets the app, the driver and the data new. On a computer
with a session limit, a turn lasts that long. A file that doesn't fit into the rest of it starts again in the next turn,
after the break. One that needs longer than a whole turn is broken. Without a limit, all files share one turn, and other
sessions wait until it is over. With --keep, each file has a turn of its own. After a crash of the app or the driver, the
next file still runs. Stopping this command also ends its session, except with --keep.

A file's session is called replay- and the name of the file. If several files have the same name, the later ones get a
number, so each one keeps its folder. The next replay of the same name deletes the folder, so copy what you need longer.

Exits with 1 when a file failed, and with 3 when a file is broken.";

pub const STEPS_HELP: &str = "\
Run several steps, one after the other, until one fails.

Each step is one argument, written like a line of a replay file, see `replay --help`:

    explore steps \"click --role Button --name New\" \"type 'a new note'\" \"expect --id status --value Ready\"

It prints what the steps print. The first step that fails is named, and none after it runs. Its exit code is that of the
failed step.";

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

/// Runs steps in a session.
pub trait Player {
    /// What the steps can use as `$NAME`.
    fn names(&self) -> BTreeMap<String, String>;
    fn run(&self, words: &[String]) -> Result<String>;
    /// Whether somebody else uses the session of the same name.
    fn taken(&self) -> bool;
    /// Whether somebody or something has ended the session, even if parts of it still run.
    fn is_ending(&self) -> bool;
    /// Whether the time was over because files before this one had used it up. Asked after the end of the session.
    fn cut_off(&self) -> bool;
    /// Saves what the screen shows now, and says where.
    fn evidence(&self) -> Vec<String>;
    /// Saves the video of the session, and says where. None when nobody asked for one.
    fn video(&self) -> Option<String>;
}

/// Runs the steps until one fails, and prints what they print.
pub fn run_steps(lines: &[String], player: &dyn Player) -> Result<String> {
    let steps = (1..)
        .zip(lines)
        .map(|(number, line)| parse_step(number, line))
        .collect::<Result<Vec<_>>>()?;
    if let Some(step) = steps.iter().find(|step| step.proves) {
        return Err(Failure::Usage(format!(
            "`proves` works only in a replay file: {}",
            step.line
        )));
    }
    let mut names = player.names();
    for step in &steps {
        let output = run_step(player, &step.words, &mut names).map_err(|failure| {
            failure.under(&format!("Step {} failed: {}", step.number, step.line))
        })?;
        if !output.is_empty() {
            println!("{output}");
        }
    }
    Ok(String::new())
}

/// Runs the files one after the other. `player` gets a name for the session of each file.
pub fn run<P: Player>(
    files: &[PathBuf],
    keep: bool,
    player: &dyn Fn(&str) -> Result<P>,
) -> Result<String> {
    let mut verdicts = Vec::new();
    for (path, session) in files.iter().zip(session_names(files)) {
        let name = path.display().to_string();
        let prepared = player(&session)
            .and_then(|player| Ok((player, parse(&std::fs::read_to_string(path)?)?)));
        let (verdict, report) = match prepared {
            Ok((player, steps)) => {
                let (mut played, ended_early) = play(&player, &name, &steps, keep);
                if ended_early && player.cut_off() {
                    eprintln!("{name} starts again in a new turn, because the time was over.");
                    (played, _) = play(&player, &name, &steps, keep);
                }
                played
            }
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

/// The name of each file without its folder and ending. A repeated one gets a number that makes it unique.
fn session_names(files: &[PathBuf]) -> Vec<String> {
    let mut names: Vec<String> = Vec::new();
    for path in files {
        let stem = path.file_stem().unwrap_or_default().to_string_lossy();
        let mut name = stem.to_string();
        let mut number = 1;
        // On some disks, folders that differ only in upper and lower case are the same.
        while names
            .iter()
            .any(|used| used.to_lowercase() == name.to_lowercase())
        {
            number += 1;
            name = format!("{stem}-{number}");
        }
        names.push(name);
    }
    names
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
        steps.push(parse_step(index + 1, line)?);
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

fn parse_step(number: usize, line: &str) -> Result<Step> {
    let mut words =
        shlex::split(line).ok_or_else(|| Failure::Usage(format!("unclosed quote: {line}")))?;
    let proves = words.first().is_some_and(|word| word == "proves");
    if proves {
        words.remove(0);
    }
    if words.is_empty() {
        return Err(Failure::Usage(format!("no command: {line}")));
    }
    Ok(Step {
        number,
        line: line.into(),
        words,
        proves,
    })
}

/// Returns the result, and whether the session began to end before the last step was over. Then the result can be wrong,
/// because the app's own commands still work while the app already quits.
fn play(player: &dyn Player, path: &str, steps: &[Step], keep: bool) -> ((Verdict, String), bool) {
    let mut names = player.names();
    if player.taken() {
        let report = format!("BROKEN {path}: another replay with this name runs");
        return ((Verdict::Broken, report), false);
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
        result = (verdict, lines.join("\n"));
        break;
    }
    // Before the video, because that can take long and doesn't change the result.
    let ended_early = player.is_ending();
    if let Some(video) = player.video() {
        result.1 += &format!("\n{video}");
    }
    result.1 = result.1.replace('\n', "\n     ");
    if !keep && let Err(failure) = player.run(&["end".into()]) {
        // The next file's session cleans up too, so this doesn't change the result.
        eprintln!(
            "The session of {path} didn't end properly: {}",
            failure.text()
        );
    }
    (result, ended_early)
}

/// Returns what the step printed.
fn run_step(
    player: &dyn Player,
    words: &[String],
    names: &mut BTreeMap<String, String>,
) -> Result<String> {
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
            Ok(String::new())
        }
        ("let", _) => usage("let NAME = <command>"),
        ("equal", [one, other]) if one == other => Ok(String::new()),
        ("equal", [one, other]) => Err(Failure::Failed(format!("{one:?} is not {other:?}"))),
        ("equal", _) => usage("equal <a> <b>"),
        ("expect-fail", []) => usage("expect-fail <command>"),
        ("expect-fail", rest) => match player.run(rest) {
            Ok(output) => Err(Failure::Failed(format!(
                "expected a failure, got: {}",
                output.trim()
            ))),
            Err(Failure::Failed(_)) => Ok(String::new()),
            Err(failure) => Err(failure),
        },
        ("expect", rest) => find(&[], rest),
        ("expect-gone", rest) => find(&["--gone"], rest),
        _ => player.run(&words),
    }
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
    use std::time::Duration;

    /// Answers the steps with these results and remembers what it was asked to run.
    #[derive(Default)]
    struct Fake {
        results: RefCell<Vec<Result<String>>>,
        calls: RefCell<Vec<String>>,
        taken: bool,
        ends_early: bool,
        cut_off: bool,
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

        fn is_ending(&self) -> bool {
            self.ends_early
        }

        fn cut_off(&self) -> bool {
            self.cut_off
        }

        fn video(&self) -> Option<String> {
            None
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
        let ((verdict, report), _) = play(&fake, "case", &parse(text).unwrap(), false);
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
    fn files_with_the_same_name_keep_their_own_sessions() {
        // In a thread, so a search for a free name that never ends fails the test.
        let names = |files: &[&str]| {
            let files: Vec<_> = files.iter().map(PathBuf::from).collect();
            let (sender, receiver) = std::sync::mpsc::channel();
            std::thread::spawn(move || sender.send(session_names(&files)));
            receiver
                .recv_timeout(Duration::from_secs(10))
                .expect("the names in time")
        };
        assert_eq!(names(&["a/x.replay", "b/y.replay"]), ["x", "y"]);
        assert_eq!(
            names(&["a/x.replay", "b/X.replay", "x-2.replay", "x.replay"]),
            ["x", "X-2", "x-2-2", "x-3"]
        );
    }

    fn steps(lines: &[&str], results: Vec<Result<String>>) -> (Result<String>, Vec<String>) {
        let fake = Fake {
            results: results.into(),
            ..Fake::default()
        };
        let lines: Vec<_> = lines.iter().map(ToString::to_string).collect();
        (run_steps(&lines, &fake), fake.calls.into_inner())
    }

    #[test]
    fn steps_stop_at_the_first_one_that_fails_and_name_it() {
        let lines = ["let A = data x", "type '$A b'", "key a"];
        let (result, calls) = steps(&lines, vec![passed("a"), failed()]);
        let text = "Step 2 failed: type '$A b'\nno such element";
        assert_eq!(result, Err(Failure::Failed(text.into())));
        assert_eq!(calls, ["data x", "type a b"]);
        // The exit code says what kind of failure it was.
        assert!(matches!(
            steps(&lines, vec![over()]).0,
            Err(Failure::Over(_))
        ));
    }

    #[test]
    fn no_step_runs_when_one_of_them_can_not_be_read() {
        for wrong in ["type 'open", "", "proves key a"] {
            let (result, calls) = steps(&["key a", wrong], vec![passed("")]);
            assert!(matches!(result, Err(Failure::Usage(_))), "{wrong}");
            assert_eq!(calls, Vec::<String>::new());
        }
    }

    #[test]
    fn a_running_session_of_the_same_name_stays_untouched() {
        let fake = Fake {
            taken: true,
            ..Fake::default()
        };
        let ((verdict, _), _) = play(&fake, "case", &parse("start").unwrap(), false);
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
    fn only_a_file_whose_steps_reached_the_end_of_the_turn_starts_again() {
        let folder = tempfile::tempdir().unwrap();
        let file = folder.path().join("bug.replay");
        std::fs::write(&file, "start\nproves expect --id a").unwrap();
        // The second try passes.
        for (ends_early, cut_off, text) in [
            (true, true, "1 passed, 0 failed, 0 broken"),
            (false, true, "0 passed, 1 failed, 0 broken"),
            (true, false, "0 passed, 1 failed, 0 broken"),
        ] {
            let result = run(std::slice::from_ref(&file), false, &|_| {
                Ok(Fake {
                    results: vec![
                        passed(""),
                        Err(Failure::Failed("missing".into())),
                        passed(""),
                        passed(""),
                    ]
                    .into(),
                    ends_early,
                    cut_off,
                    ..Fake::default()
                })
            });
            assert_eq!(result.unwrap_or_else(|failure| failure.text().into()), text);
        }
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
