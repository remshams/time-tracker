//! Replay files and steps.

use std::process::Stdio;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::computer::*;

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

#[test]
fn a_replay_can_record_a_video_that_changes_no_verdict() {
    for (mode, saved) in [("good", true), ("no video", false)] {
        let computer = Computer::new(mode);
        let bug = write(
            &computer,
            "bug.replay",
            "start\nproves expect --id missing --timeout 0\n",
        );
        let ran = computer.run(&["replay", "--video", &bug]);
        assert_eq!(ran.code, 1, "{ran:?}");
        assert!(ran.output.starts_with("BUG CONFIRMED"), "{ran:?}");
        let video = computer.session("replay-bug").join("video.mp4");
        let line = if saved {
            format!("\n     saved {}", video.display())
        } else {
            "\n     no video: macOS refused".into()
        };
        assert!(ran.output.contains(&line), "{ran:?}");
        assert_eq!(video.exists(), saved);
        let recorded = |computer: &Computer| computer.sent("replay-bug")[0]["video"].clone();
        assert_eq!(recorded(&computer), json!(video));
        // Without the option, the driver doesn't touch the app.
        let ran = computer.run(&["replay", &bug]);
        assert!(!ran.output.contains("video"), "{ran:?}");
        assert_eq!(recorded(&computer), Value::Null);
        computer.assert_clean("replay-bug");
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
        // The cleanup after killed sessions leaves the earlier files of the turn alone.
        computer.assert_reason(name, "you ended it");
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
fn a_turn_that_ends_while_a_video_is_written_keeps_the_verdict() {
    let computer = Computer::new("good");
    computer.limit_sessions(5);
    let files = ["a.replay", "slow-video.replay"].map(|name| {
        write(
            &computer,
            name,
            "start\nproves expect --id missing --timeout 0\n",
        )
    });
    let ran = computer.run(&["replay", "--video", &files[0], &files[1]]);
    assert!(
        ran.errors.ends_with("0 passed, 2 failed, 0 broken"),
        "{ran:?}"
    );
    assert!(ran.output.contains("no video: "), "{ran:?}");
    assert!(!ran.errors.contains("starts again"), "{ran:?}");
    // The time was over for the session that both files shared.
    assert_eq!(computer.state("replay-slow-video")["cut_off"], true);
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
