# Testing in a nightly run

For the testers of a run that `nightly.py` prepared, in addition to the [README](README.md). Its rules bind you, except
that your folder for notes lies in the run's folder, which the brief names.

## Limits

- Don't run `build` again. Make no commits, pull requests, issues or subagents.
- No osascript, System Events or `screencapture`, and don't copy a built test runner. Stop only processes you started.

## How to save screen time

Other testers and jobs share the screen, so plan a session before you take it:

- Write a zsh script for each session of one to three minutes: `start`, the steps, `shot` where you need a picture, and
  `end`. Read the output and the pictures after `end`, then decide what the next script tries. Keep the scripts in your
  folder.
- `start` can wait for the screen. Run the script in the background, and read code or write the next script meanwhile.
- The run's `lib.sh` gives you `e`, which logs each command, and helpers for projects, tasks and worklogs. It ends
  the session when your script stops, also after an error, so never run two scripts with the same session name at once,
  and set no EXIT trap of your own:

  ```sh
  UI_EXPLORER_SESSION=c1 EXPLORE_NOTES=<your folder>; . <the run's folder>/lib.sh
  e start --seed workday
  ```

- Run all your new replays in one `replay` command near the end.

## Findings

- The changes in the brief say where new bugs are likely. They don't limit you.
- `KNOWN.md` lists the GitHub issues of earlier findings, also those that the user leaves as they are. Don't report them
  again. If a title sounds like your finding, read the issue with `gh issue view <number>`.
- Report only what printed `BUG CONFIRMED`. A problem that only a picture shows gets a replay without `proves` that ends
  with `shot $SESSION_DIR/<name>.png`, so each later run takes a new picture.
- Record a video if the problem only becomes clear over several steps, such as a focus that gets lost or a list that
  jumps: `replay --video`, once the replay is final. Copy the printed `video.mp4` into your notes folder, because the next
  replay of that name deletes it, and hand the copy to `nightly.py report` after the pictures. Look at some of its frames
  first, for example with `ffmpeg`, because everybody can see it. If one picture shows the problem, take only that. If
  there is no video, report the finding without it.
- Avoid fixed dates and times of day in a replay, because later runs repeat it. Its file name has no spaces.
- First check that nobody decided the behavior that way: in "Not a bug" of any charter, the README, an ADR or a comment
  in the code.
- Be strict with the severity, and say how likely a daily user meets the problem: often, occasionally, rarely.
- Note each problem with the tool itself with the exact command and its output.
- "Found nothing here" is a good result.

## Confirming a finding

Somebody other than its tester confirms a finding, and tries to disprove it:

- Does the replay's last step show the problem, or a mistake of the replay, such as a wrong element or a short wait?
- Does it happen again in a fresh session, with a longer wait, and in another way that a user would take?
- Is the severity right, and does another finding or an issue in `KNOWN.md` have the same cause?
