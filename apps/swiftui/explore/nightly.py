#!/usr/bin/env python3
"""Decide what a nightly exploratory run looks at, set it up and close it.

README.md, "The nightly run", says how an agent uses the commands. Everything they keep lies in
~/.local/state/time-tracker-explore, or in the folder that EXPLORE_NIGHTLY_HOME names:

    state.json   the commit that each charter explored last, and what `judged` recorded
    run.json     the run that `prepare` set up, until `finish`
    checkout     the worktree of that run
    runs         the folder of the latest run, with its notes, logs and screenshots

The findings are GitHub issues with the label exploratory-finding, so they don't depend on this computer.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from pathlib import Path

from charter_folders import CHARTERS, ROOT, TARGETS, folders_by_charter


HOME = Path(os.environ.get("EXPLORE_NIGHTLY_HOME") or Path.home() / ".local/state/time-tracker-explore")
STATE, RUN = HOME / "state.json", HOME / "run.json"
CHECKOUT, RUNS = HOME / "checkout", HOME / "runs"
# Where tools/ui-explorer keeps the folder of each session, also of those that no nightly run started.
SESSIONS = Path.home() / ".cache/ui-explorer/tracker"
HERE = "apps/swiftui/explore"
# What a session runs: the app, the Rust core and the server, with their dependencies and build settings.
CODE = (*TARGETS, "apps/swiftui/TrackerClient/Package.swift", "apps/swiftui/Info.plist", "apps/swiftui/build-rust.sh",
        "apps/swiftui/TimeTracker.xcodeproj", "crates", "apps/server", "Cargo.toml", "Cargo.lock", ".cargo/config.toml")
NOT_PRODUCTION = re.compile(r"/tests?/|[/_]tests?\.rs$|/test_support|\.(md|png|svg|jpg)$")
# Such a commit can still change a production file, for example its inline `#[cfg(test)]` module.
NO_BEHAVIOR = re.compile(r"(test|docs|ci|chore)[(!:]")
LONGEST_WAIT = timedelta(days=7).total_seconds()
SESSION_AGE = timedelta(days=7).total_seconds()
LABEL = "exploratory-finding"
# GitHub refuses a larger video for an account without a paid plan.
LARGEST_VIDEO = 10_000_000
REPLAY_BLOCK = re.compile(r"^```replay\n(.*?)^```", re.MULTILINE | re.DOTALL)


class NightlyError(Exception):
    pass


def git(*arguments: str) -> str:
    result = subprocess.run(["git", "-c", "core.quotePath=false", *arguments], cwd=ROOT, capture_output=True, text=True)
    if result.returncode:
        raise NightlyError(f"git {' '.join(arguments)} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def gh(*arguments: str) -> str:
    try:
        result = subprocess.run(["gh", *arguments], cwd=ROOT, capture_output=True, text=True, timeout=600)
    except OSError as error:
        raise NightlyError(f"Can't run gh: {error}") from None
    except subprocess.TimeoutExpired:
        raise NightlyError(f"gh {' '.join(arguments[:2])} took too long. Look what it did first.") from None
    if result.returncode:
        # When only a picture or video fails, the output names the issue that exists nevertheless.
        raise NightlyError(f"gh {' '.join(arguments[:2])} failed: {result.stderr.strip()} {result.stdout.strip()}")
    return result.stdout.strip()


def read(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}


def write(path: Path, value: dict) -> None:
    """Replaces the file in one step, so a killed run leaves the old or the new one."""
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")
    temporary.replace(path)


# --- What changed ---------------------------------------------------------------------------------------------------


@dataclass
class Commit:
    sha: str
    time: int
    subject: str
    # The added and deleted lines of each production file.
    files: dict[str, tuple[int, int]]


def changed_files(commits: list[Commit]) -> dict[str, tuple[int, int]]:
    total: dict[str, tuple[int, int]] = {}
    for commit in commits:
        for path, (added, deleted) in commit.files.items():
            before = total.get(path, (0, 0))
            total[path] = before[0] + added, before[1] + deleted
    return total


def changed_lines(commits: list[Commit]) -> int:
    return sum(added + deleted for commit in commits for added, deleted in commit.files.values())


def changes(base: str, commit: str, charter: str | None) -> list[Commit]:
    """The commits after `base` that changed production code of the charter, the newest first. None stands for the code
    outside every charter."""
    log = git("log", "--no-renames", "--numstat", "--format=%x00%h%x09%ct%x09%s", f"{base}..{commit}", "--", *CODE)
    found = []
    for entry in log.split("\0")[1:]:
        head, *rows = entry.splitlines()
        sha, moment, subject = head.split("\t", 2)
        files = {}
        for added, deleted, path in (row.split("\t") for row in rows if row):
            if not NOT_PRODUCTION.search(path) and charter_of(path) == charter:
                # Git counts no lines of a binary file.
                files[path] = (0, 0) if added == "-" else (int(added), int(deleted))
        if files and not NO_BEHAVIOR.match(subject):
            found.append(Commit(sha, int(moment), subject, files))
    return found


def charter_of(path: str) -> str | None:
    return next((charter for charter, folders in folders_by_charter(ROOT).items() for folder in folders
                 if path.startswith(tuple(f"{target}/{folder}/" for target in TARGETS))), None)


def charter_changes(state: dict, charter: str, commit: str) -> list[Commit]:
    """What the charter should look at: its own folders, and the outside changes that `judged` gave it."""
    explored, requested = state["charters"].get(charter), state["requested"].get(charter)
    own = changes(explored, commit, charter) if explored else []
    given = changes(requested["from"], requested["to"], None) if requested else []
    return sorted(own + given, key=lambda change: -change.time)


@dataclass
class Due:
    charter: str
    reason: str
    commits: list[Commit]
    rank: tuple


def due_charters(state: dict, commit: str, now: float) -> list[Due]:
    """The charters with something to explore, the most urgent one first."""
    found = []
    for charter in folders_by_charter(ROOT):
        changed = charter_changes(state, charter, commit)
        since = min((change.time for change in changed), default=now)
        if charter not in state["charters"]:
            found.append(Due(charter, "never explored", changed, (0,)))
        elif now - since > LONGEST_WAIT:
            found.append(Due(charter, f"due for {(now - since) / 86400:.0f} days", changed, (1, since)))
        elif changed or charter in state["requested"]:
            lines = changed_lines(changed)
            found.append(Due(charter, f"changed lines: {lines}", changed, (2, -lines)))
    return sorted(found, key=lambda due: due.rank)


def require_charters(names: list[str]) -> None:
    if unknown := set(names) - set(folders_by_charter(ROOT)):
        raise NightlyError(f"There is no charter {', '.join(sorted(unknown))}. They are in {CHARTERS}.")


def load_state() -> dict:
    return {"charters": {}, "requested": {}, "outside": None, "judged_from": None, **read(STATE)}


# --- plan and judged ------------------------------------------------------------------------------------------------


def pull_requests(commits: list[Commit]) -> dict[str, str]:
    """The number of each commit's pull request. Only GitHub knows it, because main is rebased."""
    query = "".join(f'c{commit.sha}:object(expression:"{commit.sha}")'
                    "{...on Commit{associatedPullRequests(first:1){nodes{number}}}}" for commit in commits)
    try:
        found = json.loads(gh("api", "graphql", "-F", "owner={owner}", "-F", "repo={repo}", "-f", "query=query("
                              f"$owner:String!,$repo:String!){{repository(owner:$owner,name:$repo){{{query}}}}}"))
        found = found["data"]["repository"]
        return {commit.sha: f" #{nodes[0]['number']}" for commit in commits
                if (nodes := found[f"c{commit.sha}"]["associatedPullRequests"]["nodes"])}
    except (NightlyError, ValueError, KeyError, TypeError):
        print("GitHub didn't tell the numbers of the pull requests.", file=sys.stderr)
        return {}


def describe(commits: list[Commit], limit: int) -> str:
    """The commits and files, the largest files first, at most `limit` of each."""
    files = sorted(changed_files(commits).items(), key=lambda item: -sum(item[1]))
    numbers = pull_requests(commits[:limit])
    lines = [f"Commits ({len(commits)}):"]
    lines += [f"  {commit.sha}{numbers.get(commit.sha, '')} {commit.subject}" for commit in commits[:limit]]
    if len(commits) > limit:
        lines.append(f"  and {len(commits) - limit} older ones, cut")
    lines.append(f"Files ({len(files)}, {changed_lines(commits)} lines):")
    lines += [f"  +{added} -{deleted} {path}" for path, (added, deleted) in files[:limit]]
    if len(files) > limit:
        rest = sum(added + deleted for _, (added, deleted) in files[limit:])
        lines.append(f"  and {len(files) - limit} smaller changes with {rest} lines, cut")
    return "\n".join(lines)


def plan() -> None:
    if run := read(RUN):
        print(f"The run of {run['charter']} isn't finished. Unless it still goes on, report the confirmed findings in\n"
              f"{run['folder']}, which the next `prepare` deletes.\n"
              f"Then: {HERE}/nightly.py finish, or finish --cut-off if the charter wasn't explored to the end. "
              "Both replay the open findings first.\n")
    elif CHECKOUT.exists():
        print(f"A build was left behind. Unless a `prepare` still runs, remove it: {HERE}/nightly.py finish --cut-off\n")
    git("fetch", "--quiet", "origin", "main")
    commit = git("rev-parse", "origin/main")
    state = load_state()
    due = due_charters(state, commit, time.time())
    outside = changes(state["outside"], commit, None) if state["outside"] else []
    if not due and not outside:
        print("nothing to do")
        return
    if due:
        first, *others = due
        print(f"Charter: {first.charter}\nReason: {first.reason}")
        if first.commits:
            print(describe(first.commits, 15))
        if others:
            print(f"Later: {', '.join(f'{other.charter} ({other.reason})' for other in others)}")
    else:
        print("No charter is due.")
    if outside:
        print(f"\nChanges outside every charter since {state['outside'][:12]}. "
              "Judge which charters should explore them:")
        print(describe(outside, 15))
        print(f"First: {HERE}/nightly.py judged {commit} [CHARTER ...]\n"
              "Name no charter if none needs to. If you name one, run `plan` again.")
    if due:
        print(f"Next: {HERE}/nightly.py prepare {due[0].charter} {commit}")


def judged(commit: str, charters: list[str]) -> None:
    require_charters(charters)
    state = load_state()
    commit = git("rev-parse", "--verify", f"{commit}^{{commit}}")
    # A second call for the same commit adds to the first, for example with another charter.
    if commit != state["outside"]:
        state["judged_from"], state["outside"] = state["outside"], commit
    for charter in charters:
        state["requested"].setdefault(charter, {"from": state["judged_from"] or commit})["to"] = commit
    write(STATE, state)


# --- prepare --------------------------------------------------------------------------------------------------------


def remove_checkout() -> None:
    # Git refuses to remove a half-created worktree, but forgets one whose folder is gone. The second --force is for the
    # lock that `worktree add` leaves behind when it is killed.
    shutil.rmtree(CHECKOUT, ignore_errors=True)
    subprocess.run(["git", "worktree", "remove", "--force", "--force", str(CHECKOUT)], cwd=ROOT, capture_output=True)


def delete_old_runs() -> None:
    """The confirmed findings are issues by now. The latest run stays until here, to see what went wrong in it."""
    if RUNS.exists():
        shutil.rmtree(RUNS)
    for session in SESSIONS.glob("*/"):
        # A session lasts minutes, so none of these still runs.
        if time.time() - session.stat().st_mtime > SESSION_AGE:
            shutil.rmtree(session, ignore_errors=True)


def known_findings() -> list[dict]:
    """The findings that nobody should report again: the open ones, and those that the user leaves as they are."""
    # Anybody can open an issue in a public repository, and a replay runs on this computer.
    issues = json.loads(gh("issue", "list", "--label", LABEL, "--author", "@me", "--state", "all", "--limit", "1000",
                           "--json", "number,title,body,state,stateReason"))
    return [issue for issue in issues if issue["stateReason"] != "COMPLETED"]


def write_findings(folder: Path, findings: list[dict]) -> None:
    """KNOWN.md for the testers, and for `finish` the replay of each open finding with its title in the first line."""
    rows = [f"- #{issue['number']} {issue['title']}" + ("" if issue["state"] == "OPEN" else " (closed, stays as it is)")
            for issue in findings]
    (folder / "KNOWN.md").write_text("\n".join(["# Known findings", "", *(rows or ["None."])]) + "\n", encoding="utf-8")
    (folder / "known").mkdir()
    for issue in findings:
        if issue["state"] == "OPEN":
            # The website saves an edited text with Windows line ends.
            blocks = REPLAY_BLOCK.findall(issue["body"].replace("\r\n", "\n"))
            (folder / f"known/issue-{issue['number']}.replay").write_text(
                f"# #{issue['number']} {issue['title']}\n{blocks[-1] if blocks else ''}", encoding="utf-8")


def write_brief(folder: Path, state: dict, charter: str, commit: str, until: str) -> None:
    changed = charter_changes(state, charter, commit)
    library = (f"export UI_EXPLORER_UNTIL={until}\nEXPLORE_CHECKOUT='{CHECKOUT}'\n"
               f". \"$EXPLORE_CHECKOUT/{HERE}/nightly-lib.sh\"\n")
    (folder / "lib.sh").write_text(library, encoding="utf-8")
    (folder / "BRIEF.md").write_text(f"""\
# Exploratory run of {date.today()}: {charter}

- Read first: `{CHECKOUT}/{HERE}/nightly-testers.md`, then `README.md` and `charters/{charter}.md` next to it.
- Checkout: `{CHECKOUT}`, already built, at {commit[:12]}.
- The screen is free for you until {until}.
- Put your notes, screenshots and replays into a folder of your own in `{folder}`. `lib.sh` and `KNOWN.md` are there.

## Changes since the last run

{describe(changed, 60) if changed else "None listed. A first run has nothing to compare with."}
""", encoding="utf-8")


def prepare(charter: str, commit: str, until: str) -> None:
    require_charters([charter])
    commit = git("rev-parse", "--verify", f"{commit}^{{commit}}")
    findings = known_findings()
    RUN.unlink(missing_ok=True)
    remove_checkout()
    delete_old_runs()
    folder = RUNS / f"{date.today()}-{charter}"
    folder.mkdir(parents=True)
    write_findings(folder, findings)
    try:
        git("worktree", "add", "--detach", str(CHECKOUT), commit)
        with (folder / "build.log").open("w") as log:
            if subprocess.run([CHECKOUT / HERE / "explore", "build"], stdout=log, stderr=log).returncode:
                raise NightlyError(f"The build failed. See {folder / 'build.log'}.")
    except NightlyError:
        remove_checkout()
        raise
    state = load_state()
    write_brief(folder, state, charter, commit, until)
    write(RUN, {"charter": charter, "commit": commit, "folder": str(folder), "until": until,
                "requested": state["requested"].get(charter)})
    print(f"Ready. The testers read {folder / 'BRIEF.md'}.\n"
          f"For each confirmed finding: {HERE}/nightly.py report TITLE TEXT_FILE REPLAY_FILE [PICTURE_OR_VIDEO ...]\n"
          f"Then: {HERE}/nightly.py finish, or finish --cut-off if the charter wasn't explored to the end.")


# --- report and finish ----------------------------------------------------------------------------------------------


def usable(attachment: Path) -> bool:
    """A finding is worth more than its video, so one that is missing or that GitHub would refuse stays out."""
    if attachment.suffix != ".mp4" or attachment.exists() and attachment.stat().st_size <= LARGEST_VIDEO:
        return True
    print(f"Left out {attachment}. It is missing or larger than {LARGEST_VIDEO // 1_000_000} MB.", file=sys.stderr)
    return False


def report(title: str, text: Path, replay: Path, attachments: list[Path]) -> None:
    """Opens the issue of a finding, in the form that `prepare` reads."""
    description, steps = (file.read_text(encoding="utf-8").strip() for file in (text, replay))
    body = f"{description}\n\n```replay\n{steps}\n```\n"
    attached = [word for attachment in attachments if usable(attachment)
                for word in ("--attach", str(attachment.resolve()))]
    print(gh("issue", "create", "--label", LABEL, "--title", title, "--body", body, *attached))


def verdicts(output: str, replays: list[Path]) -> dict[str, list[str]]:
    """Sorts the findings by what `explore replay` printed. One without a result is among those that couldn't run."""
    result: dict[str, list[str]] = {"No longer occurs": [], "Still occurs": [], "Look at its screenshot": [],
                                    "Couldn't run": []}
    for replay in replays:
        found = re.search(rf"^(PASS|FAIL|BUG CONFIRMED|BROKEN) {re.escape(str(replay))}(?::(.*))?$(?:\n +(.*))?",
                          output, re.MULTILINE)
        # A failed step has its reason in the second line. A file that can't be read has it in the first.
        word, step, reason = found.groups() if found else ("", None, None)
        # Without such a line, the replay only takes a picture of the problem.
        text = replay.read_text(encoding="utf-8")
        proves = re.search(r"^\s*proves ", text, re.MULTILINE)
        name = text.partition("\n")[0].removeprefix("# ")
        if word == "BUG CONFIRMED":
            result["Still occurs"].append(name)
        elif word == "PASS":
            result["No longer occurs" if proves else "Look at its screenshot"].append(name)
        else:
            result["Couldn't run"].append(f"{name}: {(reason or step or 'no result').strip()}")
    return result


def replay_findings(run: dict) -> None:
    replays = sorted(Path(run["folder"], "known").glob("*.replay"))
    if not replays:
        print("There are no open findings to replay.")
        return
    log = Path(run["folder"]) / "findings.txt"
    with log.open("w") as output:
        # The tool starts no session that could last longer than the end time.
        subprocess.run([CHECKOUT / HERE / "explore", "replay", *replays], stdout=output, stderr=output,
                       env={**os.environ, "UI_EXPLORER_UNTIL": run["until"]})
    for verdict, names in verdicts(log.read_text(encoding="utf-8"), replays).items():
        if names:
            print(f"{verdict} ({len(names)}):", *names, sep="\n  ")
    print(f"Details: {log}. The screenshots are in {SESSIONS}/replay-issue-<number>.\n"
          "Comment on the issues that no longer occur, and leave closing them to the user.")


def finish(*, cut_off: bool) -> None:
    run = read(RUN)
    if not run and cut_off:
        remove_checkout()
        print("No run is prepared. The checkout is removed.")
        return
    if not run:
        raise NightlyError("No run is prepared.")
    if cut_off:
        print(f"{run['charter']} stays due.")
    else:
        # Before the replays, which say nothing about whether the charter was explored.
        state = load_state()
        state["charters"][run["charter"]] = run["commit"]
        # What `judged` added during the run isn't explored yet.
        if state["requested"].get(run["charter"]) == run["requested"]:
            state["requested"].pop(run["charter"], None)
        # Changes outside the charters count from the first run on.
        state["outside"] = state["outside"] or run["commit"]
        write(STATE, state)
        print(f"{run['charter']} is explored at {run['commit'][:12]}.")
    replay_findings(run)
    RUN.unlink()
    remove_checkout()


def clock(text: str) -> str:
    datetime.strptime(text, "%H:%M")
    return text


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("plan", help="print what tonight's run should look at, or \"nothing to do\"")
    command = commands.add_parser("judged", help="record that you judged the changes outside every charter")
    command.add_argument("commit", help="the commit that `plan` printed")
    command.add_argument("charters", nargs="*", metavar="CHARTER", help="becomes due because of these changes")
    command = commands.add_parser("prepare", help="check out and build the commit, and write the testers' brief")
    command.add_argument("charter")
    command.add_argument("commit")
    command.add_argument("--until", type=clock, default="04:00", help="when the screen must be free, default: 04:00")
    command = commands.add_parser("report", help="open an issue for a confirmed finding")
    command.add_argument("title")
    command.add_argument("text", type=Path, help="a Markdown file that describes the finding")
    command.add_argument("replay", type=Path)
    command.add_argument("attachments", nargs="*", type=Path, metavar="PICTURE_OR_VIDEO")
    command = commands.add_parser("finish", help="save the explored commit, replay the open findings and clean up")
    command.add_argument("--cut-off", action="store_true", help="the exploring didn't end, so the charter stays due")
    arguments = parser.parse_args()
    try:
        if arguments.command == "plan":
            plan()
        elif arguments.command == "judged":
            judged(arguments.commit, arguments.charters)
        elif arguments.command == "prepare":
            prepare(arguments.charter, arguments.commit, arguments.until)
        elif arguments.command == "report":
            report(arguments.title, arguments.text, arguments.replay, arguments.attachments)
        else:
            finish(cut_off=arguments.cut_off)
    except NightlyError as error:
        print(f"nightly: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
