# Exploratory testing through agent-device

A trial. It does the work of [`../explore`](../explore/README.md) with the open-source tool
[agent-device](https://github.com/callstack/agent-device) instead of `tools/ui-explorer`.
[The comparison](../../../docs/trials/agent-device-comparison.md) has the results, and
[the security check](../../../docs/trials/agent-device-security.md) the conditions for running it.

```sh
./explore build
./explore start --seed workday
./explore tree
./explore click --role StaticText --name "Support inbox"
./explore end
./explore replay ../explore/selftest.replay
```

The commands, the replay format, the verdicts and the exit codes are those of `../explore`, apart from this:

- `--backend native`, or `EXPLORE_BACKEND=native`, acts through the accessibility interface instead of XCTest. It moves
  no pointer, but it can't click everything, and it doesn't see menus.
- `ad <words>` runs any agent-device command in the session.
- `hover`, `click --hold`, `scroll --dx`, `tree --json` and `start --wait` are missing.
- `scroll` always scrolls at the middle of the window, because agent-device doesn't take a place.
- `shot` saves the app's front window. Without one it saves the whole desktop, with everything on it.

| File | What it does |
| --- | --- |
| `explore.py` | Sessions, the screen turn, elements, commands and replays |
| `launcher.c` | Stands in for the app's program and refuses to start without the session's test data |
| `keys.c` | Keys, left clicks, the window size and the focus, which agent-device doesn't do on macOS |

A session copies the built app to `~/.cache/explore-agent-device/sessions/<name>` and gives the copy an identifier of its
own, because agent-device finds apps by identifier and quits every copy that has it.

State is in `~/.cache/explore-agent-device`. agent-device also writes to `~/.agent-device`.
