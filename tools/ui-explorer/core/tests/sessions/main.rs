//! Whole sessions of the real program against a driver without a screen: what a user gets, and what is left afterwards
//! when a part crashes, hangs or controls the wrong app.

mod computer;
mod replays;

use std::process::{Command, Stdio};
use std::time::Instant;

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde_json::{Value, json};

use crate::computer::*;

#[test]
fn a_session_runs_commands_until_its_end_and_leaves_nothing_behind() {
    let computer = Computer::new("good");
    let ready = computer.ok(&["start", "--data", "many", "--idle", "60"]);
    assert!(
        ready.contains("ready after") && ready.contains("60 s without a command"),
        "{ready}"
    );
    assert_eq!(
        std::fs::read_to_string(computer.path("left-by-default")).unwrap(),
        "--data many\n"
    );
    assert!(!computer.screen_is_free());
    // The driver and the app. The supervisor is the program itself, which lies elsewhere.
    assert_eq!(computer.running().len(), 2, "{:?}", computer.running());

    assert_eq!(computer.ok(&["type", "code rev"]), "app in front");
    assert_eq!(
        computer.ok(&["find", "--id", "search", "--field", "value"]),
        "code rev"
    );
    assert_eq!(
        computer.ok(&["find", "--id", "search", "--field", "frame"]),
        "[10.0,10.0,20.0,20.0]"
    );
    assert_eq!(computer.ok(&["find", "--id", "nothing", "--gone"]), "gone");
    assert_eq!(
        computer.ok(&["tree", "--grep", "search"]),
        "  TextField #search value=\"code rev\" @10,10 20x20"
    );
    assert_eq!(
        computer.ok(&["tree", "--grep", r"search\|field"]),
        "No line contains \"search\\|field\". --grep takes plain text, not a pattern."
    );
    assert_eq!(computer.ok(&["tree", "--json"]).lines().count(), 3);
    assert_eq!(
        computer.ok(&["click", "--id", "search", "--double", "--hold", "cmd"]),
        "clicked 20,20, app in front"
    );
    assert_eq!(
        computer.ok(&["click", "--at", "5,6", "--button", "right"]),
        "clicked 5,6, app in front"
    );
    computer.ok(&["scroll", "--id", "search", "--dy", "-30"]);
    computer.ok(&["hover", "--at", "1,2"]);
    computer.ok(&["resize", "70x50"]);
    assert_eq!(computer.ok(&["clipboard"]), "code rev");
    assert_eq!(computer.ok(&["data", "--field", "x"]), "data: --field x");
    let picture = computer.path("a.png");
    assert_eq!(
        computer.ok(&["shot", picture.to_str().unwrap()]),
        picture.to_str().unwrap()
    );
    assert!(picture.exists());
    let status: Value = serde_json::from_str(&computer.ok(&["status"])).unwrap();
    assert_eq!(
        (&status["phase"], &status["supervised"]),
        (&"ready".into(), &true.into())
    );
    assert!((10..=20).contains(&(status["seconds_left"].as_f64().unwrap() as u32)));

    let end = computer.ok(&["end"]);
    assert!(
        end.starts_with("ended: you ended it. It held the screen for "),
        "{end}"
    );
    computer.assert_clean("default");
    let sent = computer.sent("default");
    let actions: Vec<_> = sent
        .iter()
        .map(|command| command["action"].as_str().unwrap())
        .collect();
    assert_eq!(actions[..4], ["launch", "front", "menu", "tree"]);
    assert_eq!(sent[0]["environment"]["DATA"], "1");
    let of = |action: &str| -> Vec<_> {
        sent.iter()
            .filter(|command| command["action"] == action)
            .collect()
    };
    let clicks = of("click");
    assert_eq!(
        (&clicks[0]["count"], &clicks[0]["modifiers"]),
        (&2.into(), &json!(["cmd"]))
    );
    assert_eq!(
        (&clicks[1]["x"], &clicks[1]["count"], &clicks[1]["button"]),
        (&5.0.into(), &1.into(), &"right".into())
    );
    assert_eq!(of("scroll")[0]["dy"], -30.0);
    // Every session starts with the same size.
    let resizes = of("resize");
    assert_eq!(resizes[0]["size"], json!([9.0, 8.0]));
    assert_eq!(
        (&resizes[1]["size"], &resizes[1]["hook"]),
        (&json!([70.0, 50.0]), &"h".into())
    );

    assert_eq!(computer.run(&["tree"]).code, 3);
    assert_eq!(computer.run(&["data"]).code, 3);
    assert_eq!(computer.ok(&["log"]), "data: log");
}

#[test]
fn a_failed_command_leaves_the_session_running() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    for (words, code, part) in [
        (
            &["find", "--id", "nothing", "--timeout", "0.1"][..],
            1,
            "No such element",
        ),
        (
            &["find", "--id", "search", "--gone", "--timeout", "0.1"],
            1,
            "Still there",
        ),
        (
            &["find", "--id", "search", "--nth", "1", "--timeout", "0"],
            1,
            "1 match",
        ),
        (
            &["find", "--id", "nothing", "--field", "color"],
            2,
            "possible values: role, id,",
        ),
        (&["click", "--at", "0,1"], 1, "nothing there"),
        (&["click", "--at", "here"], 2, "--at needs"),
        (
            &["click", "--id", "hidden", "--timeout", "0"],
            1,
            "Can't reach",
        ),
        (&["front", "notes"], 0, ""),
        (&["key", "a", "hyper+a"], 2, "Unknown modifier"),
        (&["resize", "big"], 2, "900x600"),
        (&["data", "missing"], 1, "no such field"),
        (&["clipboard"], 1, "Nothing was copied"),
        (&["front", "mail"], 2, "front desktop"),
        (&["fnid"], 2, "Unknown command"),
        (&["click", "--colour"], 2, "--colour"),
        (&["start"], 1, "still runs"),
    ] {
        let ran = computer.run(words);
        assert_eq!(ran.code, code, "{words:?}: {ran:?}");
        assert!(ran.errors.contains(part), "{words:?}: {ran:?}");
    }
    assert!(
        !computer
            .sent("default")
            .iter()
            .any(|command| command["action"] == "key")
    );
    assert_eq!(
        computer.ok(&["click", "--id", "search"]),
        "clicked 20,20, app in front"
    );
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_click_waits_until_its_element_is_free_and_says_why_it_cannot() {
    let computer = Computer::new("obstacles");
    computer.ok(&["start"]);
    let sent = |action: &str| {
        computer
            .sent("default")
            .iter()
            .filter(|command| command["action"] == action)
            .count()
    };
    // The dialog is there until the fifth look, and the launch took one.
    assert_eq!(
        computer.ok(&["click", "--id", "free soon"]),
        "clicked 5,45, app in front"
    );
    assert_eq!(sent("tree"), 5);

    for (id, reason) in [
        ("covered", "Popover #help @0,20 10x10 covers it"),
        ("save", "it is disabled"),
    ] {
        let began = Instant::now();
        let ran = computer.run(&["click", "--id", id]);
        let waited = began.elapsed().as_secs_f64();
        assert_eq!(ran.code, 1, "{ran:?}");
        assert!(ran.errors.contains(reason), "{ran:?}");
        assert!((2.0..6.0).contains(&waited), "{id}: {waited}");
    }
    let ran = computer.run(&["drag", "--id", "search", "--to-id", "covered"]);
    assert_eq!(ran.code, 1, "{ran:?}");
    assert!(
        ran.errors.starts_with("The destination") && ran.errors.contains("covers it"),
        "{ran:?}"
    );
    assert_eq!(
        computer
            .run(&["drag", "--id", "save", "--to-at", "1,1"])
            .code,
        1
    );
    assert_eq!(computer.run(&["drag", "--id", "search"]).code, 2);
    assert_eq!(sent("drag"), 0);
    for command in ["click", "hover", "scroll"] {
        let ran = computer.run(&[command, "--name", "Delete"]);
        assert_eq!(ran.code, 1, "{command}: {ran:?}");
        assert_eq!(
            ran.errors,
            "2 elements match. Describe one more closely, or choose one with --nth:\n  \
             --nth 0: Button \"Delete\" #first @40,0 10x10\n  \
             --nth 1: Button \"Delete\" #second @60,0 10x10"
        );
    }
    assert_eq!((sent("click"), sent("hover"), sent("scroll")), (1, 0, 0));

    computer.ok(&["find", "--name", "Delete"]);
    for (words, output) in [
        (
            &["click", "--name", "Delete", "--nth", "0"][..],
            "clicked 45,5, app in front",
        ),
        (
            &["click", "--name", "Delete", "--nth", "1"],
            "clicked 65,5, app in front",
        ),
        (&["click", "--at", "25,5"], "clicked 25,5, app in front"),
        (&["hover", "--id", "save"], "app in front"),
        (&["scroll", "--id", "save"], "app in front"),
        (
            &["drag", "--id", "search", "--to-id", "save"],
            "dragged 5,5 to 25,5, app in front",
        ),
        (
            &[
                "drag",
                "--at",
                "1,2",
                "--to-name",
                "Delete",
                "--to-nth",
                "1",
            ],
            "dragged 1,2 to 65,5, app in front",
        ),
        (
            &[
                "drag",
                "--id",
                "first",
                "--to-contains",
                "elet",
                "--to-nth",
                "0",
            ],
            "dragged 45,5 to 45,5, app in front",
        ),
        (
            &["drag", "--id", "first", "--to-role", "TextField"],
            "dragged 45,5 to 5,5, app in front",
        ),
        (
            &["drag", "--id", "second", "--to-at", "-3,4"],
            "dragged 65,5 to -3,4, app in front",
        ),
    ] {
        assert_eq!(computer.ok(words), output);
    }
    let commands = computer.sent("default");
    let drag = commands.iter().find(|command| command["action"] == "drag");
    assert_eq!(
        drag,
        Some(&json!({"action": "drag", "x": 5.0, "y": 5.0, "to": [25.0, 5.0]}))
    );
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_drag_starts_where_its_source_is_once_the_destination_is_free() {
    let computer = Computer::new("obstacles");
    computer.ok(&["start"]);
    assert_eq!(
        computer.ok(&["drag", "--id", "pushed", "--to-id", "free soon"]),
        "dragged 85,65 to 5,45, app in front"
    );
    computer.ok(&["end"]);
}

#[test]
fn plain_keys_never_go_to_another_app_but_global_shortcuts_do() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    assert_eq!(computer.ok(&["front", "desktop"]), "app in the background");
    for words in [["key", "return"], ["type", "text"]] {
        let ran = computer.run(&words);
        assert_eq!(ran.code, 1);
        assert!(ran.errors.contains("front notes"), "{ran:?}");
    }
    assert!(!computer.sent("default").iter().any(|command| {
        let action = &command["action"];
        action == "key" || action == "type"
    }));
    assert_eq!(computer.ok(&["key", "ctrl+alt+shift+n"]), "app in front");
    computer.ok(&["key", "return"]);
    // A failed command can also leave another app in front.
    assert_eq!(computer.run(&["click", "--at", "0,1"]).code, 1);
    let ran = computer.run(&["key", "return"]);
    assert!(ran.errors.contains("front notes"), "{ran:?}");
    computer.ok(&["end"]);
    let sent = computer.sent("default");
    let background: Vec<_> = sent
        .iter()
        .filter(|command| command["action"] == "key")
        .map(|command| command["background"] == true)
        .collect();
    assert_eq!(background, [true, false]);
}

#[test]
fn a_restarted_app_is_ready_again_and_a_stopped_one_is_gone() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    let app = |computer: &Computer| {
        computer
            .running()
            .into_iter()
            .filter(|(_, command)| command.contains("app/Notes"))
            .collect::<Vec<_>>()
    };
    let first = app(&computer);
    assert_eq!(computer.ok(&["app", "restart"]), "restart");
    let second = app(&computer);
    assert_eq!((first.len(), second.len()), (1, 1));
    assert_ne!(first, second);
    assert_eq!(computer.ok(&["app", "stop"]), "stop");
    assert_eq!(app(&computer), []);
    assert_eq!(computer.ok(&["app", "start"]), "start");
    assert_eq!(app(&computer).len(), 1);
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_crashed_driver_ends_the_session_and_its_app() {
    let computer = Computer::new("crash");
    computer.ok(&["start"]);
    let ran = computer.run(&["click", "--id", "search"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("the driver ended by itself"), "{ran:?}");
    computer.assert_clean("default");
}

#[test]
fn a_driver_that_hangs_and_ignores_the_end_is_stopped() {
    for mode in ["hang", "deaf"] {
        let computer = Computer::new(mode);
        computer.ok(&["start"]);
        let mut click = computer.command(&["click", "--id", "search"]);
        let ran = output(click.env("TEST_ANSWER", "300"));
        assert_eq!(ran.code, 3);
        assert!(
            ran.errors
                .contains("the driver didn't finish click in 0.3 seconds"),
            "{ran:?}"
        );
        computer.wait_until_ended("default");
        computer.assert_clean("default");
        computer.assert_reason("default", "didn't finish click");
    }
}

#[test]
fn a_session_gives_the_screen_back_when_its_time_is_over() {
    let computer = Computer::new("good");
    computer.limit_sessions(3);
    let began = Instant::now();
    computer.ok(&["start"]);
    computer.wait_until_ended("default");
    let whole = began.elapsed().as_secs_f64();
    computer.assert_clean("default");
    computer.assert_reason("default", "its turn on the screen is over after 3 seconds");
    let state = computer.state("default");
    let held = state["held"].as_f64().unwrap();
    // Rounding can add a little.
    assert!((3.0..whole + 0.1).contains(&held), "{held} of {whole}");
    // The driver's own deadline comes a little later.
    let driver = std::fs::read(computer.session("default").join("driver.json")).unwrap();
    let driver: Value = serde_json::from_slice(&driver).unwrap();
    let later = driver["deadline"].as_f64().unwrap() - state["ends_at"].as_f64().unwrap();
    assert!((4.9..5.1).contains(&later), "{later}");
    let ran = computer.run(&["tree"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("turn on the screen is over"), "{ran:?}");
}

#[test]
fn a_command_warns_only_when_little_time_is_left() {
    let computer = Computer::new("good");
    computer.limit_sessions(200);
    let start = computer.run(&["start"]);
    let ends_at = computer.state("default")["ends_at"].as_f64().unwrap();
    let clock = Timestamp::from_second(ends_at as i64)
        .unwrap()
        .to_zoned_datetime(TimeZone::system())
        .strftime("%H:%M:%S")
        .to_string();
    assert!(
        start.output.contains(&format!("ends at {clock} at")),
        "{start:?}"
    );
    assert!(!start.errors.contains("seconds left"), "{start:?}");
    assert!(start.output.contains("\nLimits from "), "{start:?}");
    assert!(start.output.contains(", 200 s per turn, "), "{start:?}");
    assert_eq!(computer.run(&["tree"]).errors, "");
    computer.ok(&["end"]);
    computer.limit_sessions(20);
    computer.ok(&["start"]);
    let ran = computer.run(&["tree"]);
    assert!(ran.errors.contains("seconds left"), "{ran:?}");
    computer.ok(&["end"]);
}

#[test]
fn without_settings_for_the_computer_a_session_has_no_limit() {
    let computer = Computer::new("good");
    std::fs::remove_file(computer.path(MACHINE)).unwrap();
    let start = computer.ok(&["start"]);
    assert!(start.contains("The session ends after 150 s"), "{start}");
    assert!(start.contains("machine.toml doesn't exist"), "{start}");
    assert_eq!(computer.run(&["tree"]).errors, "");
    assert_eq!(computer.state("default")["ends_at"], Value::Null);
    let driver = std::fs::read(computer.session("default").join("driver.json")).unwrap();
    let driver: Value = serde_json::from_slice(&driver).unwrap();
    assert_eq!(driver["deadline"], Value::Null);
    computer.ok(&["end"]);
    // Nothing of another project was touched.
    assert!(!computer.path("shared").exists());
}

#[test]
fn a_session_without_a_limit_still_ends_before_the_end_time() {
    let computer = Computer::new("good");
    std::fs::remove_file(computer.path(MACHINE)).unwrap();
    let until = Timestamp::now().as_second() / 60 * 60 + 2 * 3600;
    let clock = Timestamp::from_second(until)
        .unwrap()
        .to_zoned_datetime(TimeZone::system())
        .strftime("%H:%M")
        .to_string();
    let mut start = computer.command(&["start"]);
    let ran = output(start.env("UI_EXPLORER_UNTIL", clock));
    assert_eq!(ran.code, 0, "{ran:?}");
    let ends_at = computer.state("default")["ends_at"].as_f64().unwrap();
    // The cleanup needs a minute.
    assert!(
        (58.0..=61.0).contains(&(until as f64 - ends_at)),
        "{ends_at}"
    );
    computer.ok(&["end"]);
}

#[test]
fn a_mistake_in_the_settings_of_the_computer_stops_a_start_but_not_the_end() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    std::fs::write(computer.path(MACHINE), "[screen]\nbreaks = 1\n").unwrap();
    computer.ok(&["end"]);
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("machine.toml"), "{ran:?}");
}

#[test]
fn an_app_with_global_shortcuts_does_not_start_beside_another_copy() {
    let computer = Computer::new("copy");
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.errors.contains("another copy of the app runs"),
        "{ran:?}"
    );
    computer.wait_until_ended("default");
    computer.assert_clean("default");
    computer.change_settings("global = 'ctrl+alt'", "");
    computer.ok(&["start"]);
    computer.ok(&["end"]);
}

#[test]
fn a_copy_that_starts_later_never_gets_a_global_shortcut() {
    let computer = Computer::new("late copy");
    computer.ok(&["start"]);
    let ran = computer.run(&["key", "ctrl+alt+shift+n"]);
    assert_eq!(ran.code, 1);
    assert!(ran.errors.contains("another copy"), "{ran:?}");
    // Only the shortcuts reach every copy.
    computer.ok(&["key", "a"]);
    computer.ok(&["end"]);
}

#[test]
fn a_session_waits_without_the_screen_until_another_copy_quits() {
    let computer = Computer::new("good");
    std::fs::write(computer.path("copies"), "process 7, /old/Notes\n").unwrap();
    let (waiting, errors) = computer.begin(&["start"]);
    wait_until(|| errors().contains("shortcuts: process 7, /old/Notes."));
    assert!(computer.screen_is_free());
    // A look that fails doesn't end the wait.
    let looked = computer.path("looked");
    std::fs::write(computer.path("driver/copies"), "echo >> ~/looked; exit 1").unwrap();
    wait_until(|| std::fs::read(&looked).is_ok_and(|looks| looks.len() > 1));
    std::fs::write(computer.path("driver/copies"), COPIES).unwrap();
    std::fs::write(computer.path("copies"), "process 8, /new/Notes\n").unwrap();
    wait_until(|| errors().contains("shortcuts: process 8, /new/Notes."));
    std::fs::remove_file(computer.path("copies")).unwrap();
    assert_eq!(finish(waiting).code, 0);
    assert_eq!(errors().matches("waiting for").count(), 2); // It says each thing once.
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_copy_that_never_quits_holds_up_only_the_first_replay() {
    let computer = Computer::new("good");
    std::fs::write(computer.path("copies"), "process 7, /old/Notes\n").unwrap();
    let first = write(&computer, "a.replay", "start --wait 0.5\n");
    let second = write(&computer, "b.replay", "start\n");
    let third = write(&computer, "c.replay", "start\n");
    let ran = computer.run(&["replay", &first, &second, &third]);
    assert_eq!(ran.code, 3);
    let reason = "another copy of the app runs and would react to the same global shortcuts: process 7, /old/Notes. Quit";
    assert_eq!(ran.output.matches(reason).count(), 3, "{ran:?}");
}

#[test]
fn a_copy_that_starts_between_two_replays_makes_the_next_one_wait_without_the_screen() {
    let computer = Computer::new("good");
    let copies = computer.path("copies");
    // The picture is what the list of copies says from now on.
    let first = format!("start\nshot {}\n", copies.display());
    let first = write(&computer, "a.replay", &first);
    let second = write(&computer, "b.replay", "start\n");
    let (replay, errors) = computer.begin(&["replay", &first, &second]);
    wait_until(|| errors().contains("shortcuts: picture."));
    assert!(computer.screen_is_free());
    std::fs::remove_file(copies).unwrap();
    assert_eq!(finish(replay).code, 0);
}

#[test]
fn a_driver_that_can_not_look_for_copies_ends_the_session() {
    let computer = Computer::new("good");
    std::fs::write(computer.path("driver/copies"), "exit 1").unwrap();
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("can't tell whether"), "{ran:?}");
    computer.assert_clean("default");
}

#[test]
fn start_names_a_system_dialog_in_front_of_the_app() {
    let computer = Computer::new("dialog");
    let ready = computer.ok(&["start"]);
    assert!(ready.starts_with("A system dialog of Installer is in front"));
    assert!(ready.contains("\nready after"), "{ready}");
    computer.ok(&["end"]);
}

#[test]
fn slow_test_data_does_not_count_as_a_session_that_nobody_uses() {
    let computer = Computer::new("good");
    computer.ok(&["start", "--slow", "--idle", "1.5"]);
    computer.ok(&["end"]);
    computer.assert_reason("default", "you ended it");
}

#[test]
fn reading_the_elements_is_tried_again_until_the_time_is_over() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    computer.ok(&["scroll", "--at", "1,1", "--dy", "2"]);
    computer.ok(&["find", "--id", "search"]);
    computer.ok(&["scroll", "--at", "1,1", "--dy", "2"]);
    computer.ok(&["find", "--id", "nothing", "--gone"]);
    computer.ok(&["scroll", "--at", "1,1", "--dy", "9999"]);
    let ran = computer.run(&["find", "--id", "search", "--timeout", "0.3"]);
    assert_eq!(ran.code, 1);
    assert!(ran.errors.contains("the app is busy"), "{ran:?}");
    computer.ok(&["end"]);
}

#[test]
fn a_failed_clean_script_is_reported() {
    let computer = Computer::new("good");
    computer.ok(&["start", "--unclean"]);
    computer.ok(&["end"]);
    computer.assert_reason("default", "clean script failed");
    assert!(computer.screen_is_free());
}

#[test]
fn a_session_ends_when_nobody_uses_it() {
    let computer = Computer::new("good");
    computer.ok(&["start", "--idle", "1.5"]);
    computer.wait_until_ended("default");
    computer.assert_clean("default");
    computer.assert_reason("default", "no command came for 1.5 seconds");
}

#[test]
fn a_process_from_another_path_gets_no_input_and_keeps_running() {
    let computer = Computer::new("wrong");
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.errors.contains("Notes-installed") && ran.errors.contains("instead of"),
        "{ran:?}"
    );
    computer.wait_until_ended("default");
    let sent = computer.sent("default");
    assert_eq!(sent.len(), 1);
    assert_eq!(sent[0]["action"], "launch");
    computer.assert_reason("default", "Notes-installed");
    assert!(computer.screen_is_free());
    let running = computer.running();
    assert!(
        matches!(running.as_slice(), [(_, command)] if command.contains("Notes-installed")),
        "{running:?}"
    );
}

#[test]
fn a_driver_that_refuses_to_go_on_ends_the_session() {
    let computer = Computer::new("unsafe");
    let ran = computer.run(&["start"]);
    assert_eq!(ran.code, 3);
    assert!(
        ran.errors.contains("the installed app would get the input"),
        "{ran:?}"
    );
    computer.wait_until_ended("default");
    assert_eq!(computer.sent("default").len(), 1);
    computer.assert_clean("default");
}

#[test]
fn a_supervisor_that_gets_a_signal_cleans_up() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    kill("-TERM", &computer.state("default")["supervisor"]);
    computer.wait_until_ended("default");
    computer.assert_clean("default");
    computer.assert_reason("default", "signal");
}

#[test]
fn a_killed_supervisor_frees_the_screen_and_the_next_session_cleans_up_after_it() {
    let computer = Computer::new("deaf");
    computer.ok(&["--session", "first", "start"]);
    kill("-KILL", &computer.state("first")["supervisor"]);
    wait_until(|| computer.screen_is_free());
    let ran = computer.run(&["--session", "first", "tree"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("is gone"), "{ran:?}");
    assert!(computer.path("left-by-first").exists());
    let old = computer.running();
    assert_eq!(old.len(), 2);

    computer.ok(&["--session", "second", "start"]);
    assert!(!computer.path("left-by-first").exists());
    assert!(
        computer
            .running()
            .iter()
            .all(|process| !old.contains(process))
    );
    assert_eq!(computer.state("first")["phase"], "ended");
    computer.ok(&["--session", "second", "end"]);
    computer.assert_clean("second");
}

#[test]
fn a_session_of_another_app_also_stops_what_a_killed_supervisor_left() {
    let computer = Computer::new("deaf");
    computer.ok(&["start"]);
    kill("-KILL", &computer.state("default")["supervisor"]);
    computer.change_settings("name = 'notes'", "name = 'mail'");
    computer.ok(&["start"]);
    assert_eq!(computer.state("default")["phase"], "ended");
    computer.ok(&["end"]);
}

#[test]
fn a_new_session_of_the_same_name_also_stops_what_a_killed_supervisor_left() {
    let computer = Computer::new("deaf");
    computer.ok(&["start"]);
    kill("-KILL", &computer.state("default")["supervisor"]);
    wait_until(|| computer.screen_is_free());
    let old = computer.running();
    assert_eq!(old.len(), 2);
    computer.ok(&["end"]);
    // The hanging driver of the old session can still write here.
    computer.ok(&["start"]);
    let new = computer.running();
    assert_eq!(new.len(), 2, "{new:?}");
    assert!(new.iter().all(|process| !old.contains(process)));
    computer.ok(&["end"]);
    computer.assert_clean("default");
}

#[test]
fn a_session_ends_when_somebody_stops_its_start() {
    let computer = Computer::new("good");
    let mut start = computer
        .command(&["start", "--hang"])
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    wait_until(|| computer.path("left-by-default").exists());
    start.kill().unwrap();
    start.wait().unwrap();
    computer.wait_until_ended("default");
    computer.assert_reason("default", "the command that started it was stopped");
    computer.assert_clean("default");
}

#[test]
fn over_another_app_text_goes_out_one_character_at_a_time() {
    let computer = Computer::new("panel");
    computer.ok(&["start"]);
    computer.ok(&["front", "desktop"]);
    // The app closes its panel after two characters.
    let ran = computer.run(&["type", "abcd"]);
    assert_eq!(ran.code, 1);
    assert!(ran.errors.contains("would get the keys"), "{ran:?}");
    let sent = computer.sent("default");
    let typed: Vec<_> = sent
        .iter()
        .filter(|command| command["action"] == "type")
        .map(|command| command["text"].as_str().unwrap())
        .collect();
    assert_eq!(typed, ["a", "b"]);
    computer.ok(&["end"]);
}

#[test]
fn end_removes_the_data_of_a_session_whose_supervisor_was_killed() {
    let computer = Computer::new("good");
    computer.ok(&["start"]);
    kill("-KILL", &computer.state("default")["supervisor"]);
    // The driver notices by itself.
    wait_until(|| computer.running().is_empty());
    let end = computer.ok(&["end"]);
    assert!(end.contains("somebody killed the supervisor"), "{end}");
    assert!(!computer.path("left-by-default").exists());
    computer.ok(&["start"]);
    computer.ok(&["end"]);
    computer.assert_clean("default");
    // The next session on the screen needed the killed one's folder and deleted it.
    let folders = || {
        std::fs::read_dir(computer.path(".cache/ui-explorer/notes"))
            .unwrap()
            .count()
    };
    assert_eq!(folders(), 1);
    computer.ok(&["start"]);
    computer.ok(&["end"]);
    assert_eq!(folders(), 1);
}

#[test]
fn a_wrong_option_stops_the_start_before_it_waits_for_the_screen() {
    let computer = Computer::new("good");
    let ran = computer.run(&["start", "--misspelt"]);
    assert_eq!(
        (ran.code, ran.errors.as_str()),
        (2, "unknown option --misspelt")
    );
    assert!(!computer.session("default").exists());
    let ran = computer.run(&["tree"]);
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("Run `start` first"), "{ran:?}");
}

#[test]
fn no_session_starts_too_close_to_the_end_time() {
    let computer = Computer::new("good");
    let now: Ran = Command::new("date").arg("+%H:%M").output().unwrap().into();
    let mut start = computer.command(&["start"]);
    let ran = output(start.env("UI_EXPLORER_UNTIL", &now.output));
    assert_eq!(ran.code, 3);
    assert!(ran.errors.contains("UI_EXPLORER_UNTIL"), "{ran:?}");
    assert!(!computer.session("default").exists());
}

#[test]
fn data_that_can_not_be_created_ends_the_session() {
    let computer = Computer::new("good");
    computer.change_settings("[launch]", "[launch]\nprepare_seconds = 1.5");
    for option in ["--fail", "--hang"] {
        let ran = computer.run(&["start", option]);
        assert_eq!(ran.code, 3);
        assert!(ran.errors.contains("prepare script failed"), "{ran:?}");
        computer.assert_clean("default");
    }
}

#[test]
fn a_session_that_waits_for_the_screen_can_be_ended() {
    let computer = Computer::new("good");
    computer.ok(&["--session", "first", "start"]);
    let (waiting, errors) = computer.begin(&["--session", "second", "start", "--wait", "15"]);
    wait_until(|| {
        errors().contains("waiting for another exploratory session. Exploratory session \"first\"")
    });
    let end = computer.ok(&["--session", "second", "end"]);
    assert!(end.contains("It held the screen for 0"), "{end}");
    let ran = finish(waiting);
    assert_eq!(ran.code, 3);
    let errors = errors();
    assert!(errors.contains("you ended it"), "{errors}");
    // It says each thing once.
    assert!(
        errors
            .lines()
            .skip(1)
            .all(|line| line.starts_with("The session didn't start")),
        "{errors}"
    );
    assert_eq!(computer.sent("second").len(), 0);
    computer.ok(&["--session", "first", "tree"]);
    computer.ok(&["--session", "first", "end"]);
}

#[test]
fn build_builds_the_driver_and_the_app() {
    let computer = Computer::new("good");
    assert_eq!(computer.ok(&["build"]), "built the driver and the app");
    assert!(computer.path("built").exists());
    std::fs::write(
        computer.path("driver/driver.toml"),
        "build = ['false']\nrun = []\nprograms = '.'\ncopies = []\nother_app = 'desktop'\n",
    )
    .unwrap();
    assert_eq!(computer.run(&["build"]).code, 1);
}

#[test]
fn the_help_names_the_commands_of_the_app() {
    // The real program, with the real limits.
    let computer = Computer::new("good");
    let help = output(
        Command::new(env!("CARGO_BIN_EXE_ui-explorer"))
            .arg("--help")
            .env("HOME", computer.home.path())
            .env("UI_EXPLORER_SETTINGS", computer.path("app/explorer.toml")),
    );
    let help = help.output;
    assert!(help.contains("data       print the data"), "{help}");
    assert!(help.contains("Exit codes"), "{help}");
}
