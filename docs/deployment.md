# Deploy a server

`scripts/deploy-server.py` updates a `tt-server` instance that runs under systemd on another machine. Run it from a checkout on your workstation. SSH must reach the host without a password prompt.

```sh
python3 scripts/deploy-server.py --host HOST --root /path/to/deployment
```

The script deploys the committed `HEAD`, or the commit in `--revision`.

## What the script does

1. It uploads the source and itself to `ROOT/build` on the host.
2. It builds the `tt-server` binary in the configured Rust container. A candidate from an earlier run is reused unless you pass `--rebuild`.
3. The preflight starts the candidate on a copy of the live database, compares what its routes return with the rows, and stops when the startup changed the schema version or a row. If the candidate doesn't start or a route is wrong, the error names the folder with the server's log. Delete that folder once you are done.
4. It backs up the live binary, stops the service, backs up the database, swaps in the candidate and runs the same checks against the live server. If a step fails after the swap, it restores the database and the previous binary and starts the service again.
5. After a successful deployment it deletes the backup, unless you pass `--keep-backup`, and checks the health route from your workstation.

The SSH user needs Docker, write access to the database and its folder, and `sudo` without a password.

## Migrations

The server migrates its database when it opens it. The preflight shows what a migration changed on the copy, such as `schema version 7 -> 8; worklogs: 1 removed`, and refuses to continue until you approve it. The first command leaves the live service alone:

```sh
python3 scripts/deploy-server.py --host HOST --root /path/to/deployment --preflight-only
python3 scripts/deploy-server.py --host HOST --root /path/to/deployment --accept-migration-changes
```

The live database must then produce exactly the approved result. If somebody writes to the server between the preflight and the stop of the service, the deployment stops before the swap. Run the script again.

An older binary rejects a database with a newer schema version, so a rollback also restores the database. If that fails, the service stays stopped and the script prints the folder of the backup, so you can restore it by hand.

The checks read the SQLite tables directly. Update the script when the table columns, the list of migrations or the checked routes change.

## Protocol and schema upgrades

Deploy the server, then update every client together. Mismatched protocol versions fail the health check ([ADR 0063](architecture/adr/0063-raise-the-protocol-version-for-every-api-change.md)). Back up a local `tt.db`, and update every app that opens it together. Saved previews and history cursors of `tt-cli` can stop working, so read new ones after an upgrade.

This section names only what the current version needs. If you skip versions, read the earlier notes with `git log -p -- docs/deployment.md`.

- **Protocol 7** comes with migration 9, which adds projects and changes no existing values. The preflight reports `schema version 8 -> 9` and needs `--accept-migration-changes`.

## Host configuration

To set up a new host, create `ROOT` and `ROOT/deploy.json`. The script creates `ROOT/build` and `ROOT/bin` on its first run. The host keeps its settings in `deploy.json`, so this repository holds no host addresses:

```json
{
  "service": "time-tracker.service",
  "live_binary": "/usr/local/bin/tt",
  "database": "data/tt-server.db",
  "base_url": "http://<tailscale-ip>:8765",
  "rust_image": "rust:1.100.1-bookworm"
}
```

- `service`: the systemd unit that runs the HTTP server.
- `live_binary`: the binary path in the unit's `ExecStart`.
- `database`: the server database, relative to `ROOT`.
- `base_url`: the address clients use. The server rejects DNS names in the Host header, so use the bind IP address.
- `rust_image`: the container image used for the build. Pick one whose C library matches the host's.

## Existing units and rollback

The script installs `tt-server` at `live_binary`, even if that path is named `tt`. A new unit uses `ExecStart=<live_binary> --bind ADDRESS:PORT --db PATH`. A unit from the time when the terminal UI held the server can keep `ExecStart=<live_binary> serve --bind ADDRESS:PORT --db PATH`, because `tt-server` accepts the leading `serve`. Only that form can roll back to such an old binary.
