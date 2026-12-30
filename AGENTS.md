# AGENTS.md

Time Tracker is a Rust core with four clients: a terminal UI (`tt`), a CLI (`tt-cli`), a macOS app (`apps/swiftui`) and an Omarchy app (`tt-desktop`, `apps/omarchy`). They use local SQLite storage or connect to `tt-server`.

Read [macOS work](docs/agents/macos.md) before you change `apps/swiftui` or run anything on a Mac, and [Tests and tools](docs/agents/testing.md) before you run mutation checks or write a property test. The [architecture document](docs/architecture/architecture.md) and the [decision records](docs/architecture/adr/README.md) explain the design.

## Design

- One person uses the app, in one window at a time. Don't design for teams or optimize for concurrent use. Don't add much code for a rare case: when another window or machine changed the data, asking the user to reload is fine.
- The server refuses stale writes. Don't make a client refuse one because an earlier request failed or its data may be stale ([ADR 0048](docs/architecture/adr/0048-let-the-server-refuse-stale-writes.md)).
- The server and all clients run the same version. Don't write code for older ones ([ADR 0063](docs/architecture/adr/0063-raise-the-protocol-version-for-every-api-change.md)).
- Domain rules live in the Rust core. The apps call them through `tt_bridge_*` and never copy them.
- Split code by feature and name it after the [domain concepts](docs/architecture/architecture.md#domain-language). Features may depend on each other, but not in a cycle. Nothing checks this inside a Rust crate.
- When modules, crate dependencies, processes or external systems change, update the architecture document in the same change. Nothing checks it.
- Suggest a decision record in one sentence. Write it only after the user agreed.

## Tests

- E2E and UI tests cover user journeys and platform behavior, only through the CLI, HTTP API or UI. A single rule, validation or message belongs in a unit test ([ADR 0067](docs/architecture/adr/0067-choose-what-each-kind-of-test-covers.md)).
- A rule of the Rust core that must hold for every input gets a property test.
- Before you add a test, name the realistic bug it catches that no existing check does. If there is none, don't add it, unless a rule in this file asks for it. A surviving mutant counts as such a bug, unless no test can observe it.

## Pull requests

- Open every PR as a draft. Before `gh pr ready`, run `python3 scripts/check.py --full`. Turn it back into a draft before larger changes.
- Before the merge, run `python3 scripts/mac-checks.py` for the pushed head commit. `main` requires its status. Never set the status by hand.
- Don't run code from an outside contributor's PR, including its copy of our scripts, before somebody has read it.

## Install

To install the current version on this machine, run `scripts/install-macos-app.py` or `scripts/install-omarchy-app.py` and report its output. On a machine set aside for agent work, add `--no-launch`, because nothing there needs the app to stay open.

## Corrections

When the user corrects you, prevent the mistake with a type, a test or a lint whose message names the fix. Add a line here only when no check can catch it, and delete a line once a check does. Don't keep a table of rules here.
