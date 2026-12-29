# Time Tracker

A time tracker for one person, written in Rust. It has four clients:

| Client | For |
|---|---|
| `tt` | The terminal, on Linux and macOS |
| `tt-cli` | Scripts and agents ([reference](docs/cli.md)) |
| [macOS app](apps/swiftui/README.md) | The menu bar and a window |
| [`tt-desktop`](apps/omarchy/README.md) | Omarchy |

They share a local SQLite database, or connect to a `tt-server` on another machine.

One timer runs at a time. It keeps running when you quit a client, and starting a task again adds a new worklog. You can correct, move and delete worklogs, and see reports by day, week or month.

## Prerequisites

- Linux or macOS
- Rust, installed with [rustup](https://rustup.rs). Cargo tells you when your version is too old. For the checks, install [CI's version](docs/agents/testing.md#tools).
- For `tt`, a terminal at least 60 columns wide

## Build and run

```sh
cargo run -p tracker-tui                 # run the terminal client
cargo install --path apps/tui            # install `tt`
cargo install --path apps/cli            # install `tt-cli`
cargo install --path apps/server         # install `tt-server`
python3 scripts/install-macos-app.py     # build and install the macOS app
python3 scripts/install-omarchy-app.py   # build and install `tt-desktop`
```

## Keys in `tt`

The footer lists the keys of the current screen. These are easy to miss:

| Key | Action |
|---|---|
| `Tab`, `Shift+Tab` | Next or previous tab: Active, Archived, Worklogs, Reports |
| `gg`, `G` | First or last row |
| `Ctrl+D`, `Ctrl+U` | Page down or up |
| `j`, `k` while you correct a worklog | Move the time by five minutes |
| `J`, `K` while you correct a worklog | Move the time by one hour |
| `Ctrl+C` | Quit from every screen. A running timer keeps running. |

## Remote mode

Start a server on a loopback or Tailscale address, then point clients at it:

```sh
tt-server --bind 127.0.0.1:8765
tt --server http://127.0.0.1:8765
```

- **Security:** the server has no login and no TLS. Bind it only to an address that trusted devices can reach. It refuses public, wildcard and ordinary LAN addresses, and compares other addresses with `tailscale ip`.
- **Versions:** the server and all clients must run the same version. Update them together, and read the [upgrade notes](docs/deployment.md#protocol-and-schema-upgrades) first.
- **Clocks:** the client sets the times of a worklog, so keep the clocks of your machines in sync.
- **Data:** the server has its own database. Switching between local and remote mode copies nothing, and a client never falls back to local data when the server is unreachable. To export or remove the data, stop the server, then copy or delete the database file and the files beside it that start with the same name.

[Deploy a server](docs/deployment.md) describes how to update a server that runs under systemd.

## Where the data is

| System | Directory |
|---|---|
| Linux | `$XDG_DATA_HOME/Time Tracker`, or `~/.local/share/Time Tracker` |
| macOS | `~/Library/Application Support/Time Tracker` |

The clients use `tt.db` there, and the server uses `tt-server.db` unless you pass `--db PATH`. Only your user can read the files. An older version refuses a database that a newer one has changed.

## Development

After cloning, turn on the repository's hooks. The relative path lets each worktree use the hooks of its own branch:

```sh
git config core.hooksPath .githooks
```

Commit your change, then run the checks it needs. The pre-push hook runs the first command too:

```sh
python3 scripts/check.py          # formatting, lint, tests and coverage for what the branch changed
python3 scripts/check.py --full   # also the slow tests, before a pull request is marked ready
```

- [Architecture](docs/architecture/architecture.md): processes, modules and domain language. [architecture.html](docs/architecture/architecture.html) shows it with rendered diagrams, and [diagrams.html](docs/architecture/diagrams.html) goes down to methods. The [decision records](docs/architecture/adr/README.md) explain why.
- [Tests and tools](docs/agents/testing.md): mutation checks, property tests and tool versions.
- [macOS work](docs/agents/macos.md): what needs a Mac, and the `Mac checks` status that `main` requires.
- [Workflows](.github/workflows): CI runs on ready pull requests, not on drafts. Mutation tests and native UI tests run at night.
