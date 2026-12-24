# Security check of agent-device

Checked on 2026-12-24, before anything was installed or run. All downloads were made with `curl`, `git clone` and
`pnpm install --lockfile-only --ignore-scripts`, so none of the project's code ran during the check. The trial afterwards
corrected one point, where the tool writes its files.

## Verdict

**Safe with conditions**, for local use on the Mac mini with test data. I found nothing hostile, no install scripts and
no telemetry. The conditions are:

1. Pin `agent-device` 0.22.11 and `@agent-device/macos` 0.22.11 by hash, and install without scripts.
2. Keep its state, plugins, claims and build products in a folder of our own, through the variables listed below. The
   macOS helper and some logs go to `~/.agent-device` all the same, so look there when you clean up.
3. Never run `connect`, `proxy`, `auth`, `settings`, `alert accept`, `alert dismiss` or `plugins add` for anything but the
   checked macOS plugin.
4. Give the tested app a bundle identifier that no installed app has. The tool finds apps by that identifier, and its
   `close` quits every running copy of it.
5. Read the changes again before an update. A new version appears almost every working day.

A careful check that finds nothing isn't proof. The last section says what stays uncertain.

## What was checked

| Package | Version | Published | SHA-512 of the tarball (start) |
| --- | --- | --- | --- |
| `agent-device` | 0.22.11 | 2026-12-23 | `tT4RCej/hnJUkCo9viRqnm+D` |
| `@agent-device/macos` | 0.22.11 | 2026-12-23 | `uerXZrnvnSg9/aHI3MbS/KKq` |

0.22.12 was seven hours old at that moment. I took the version before it, because a hijacked release is usually noticed
within the first day. The source is the tag `v0.22.11`, commit `937cb0fea090f484e69f9f4b23f17a61600fd86e`.

### 1. Publisher

- Callstack, a verified GitHub organization since 2018. The repository is from 2026-01-30 and has about 5,900 stars. The
  licence is MIT.
- One person, `thymikee`, wrote most of the commits (3,382; the next one has 60) and is the only npm maintainer of both
  packages. That is a single point of failure.
- GitHub Actions publishes with npm's trusted publishing. `gh attestation verify` accepted the provenance of both
  tarballs: signer `callstack/agent-device/.github/workflows/release.yml@refs/tags/v0.22.11`, GitHub-hosted runner, and
  the commit is the one the tag points to. The hashes in the npm registry match the downloaded files.
- 306 published versions of `agent-device` in eleven months, nightlies included. `@agent-device/macos` exists since
  2026-11-21.
- Eight published security advisories, four of them high, all fixed in 0.21.43 or earlier. Most concern remote use: file
  writes and reads for remote callers, server-side request forgery, and a runner on a physical iPhone without a token.
  `pnpm audit` and OSV list nothing for 0.22.11.

### 2. Install scripts and dependencies

- Neither package has `preinstall`, `install`, `postinstall` or `prepare`.
- Neither has a runtime dependency. The only peer dependency, `ai`, is optional and stays out. The lock file holds
  exactly two packages.
- `agent-device plugins add` runs `npm install` with `--ignore-scripts`. It accepts a local `.tgz`, so the trial installs
  the checked file.

### 3. Prebuilt binaries

- The npm packages contain no macOS binary, so there was no signature to check with `codesign` or `spctl`. They contain
  two Android `.apk` helpers, which a Mac never runs.
- The macOS helper and the XCTest runner come as Swift and Objective-C source. The tool builds them on the Mac with
  `swift build` and `xcodebuild`, unsigned, with `CODE_SIGNING_ALLOWED=NO`.
- I compared all 145 Swift, Objective-C and project files with the repository. 131 are equal apart from comments and
  white space. In the other 14, blocks are missing, mostly unit tests. In the Swift and Objective-C files among them, no
  line exists that the repository doesn't have.

### 4. Downloads while running

- A prebuilt runner from the GitHub release, but only for iOS simulators on Xcode 27. It checks a SHA-256 from a manifest
  in the same release, so the hash protects against damage and not against a hijacked release. A macOS session doesn't
  take this path.
- Plugins from npm, only through `plugins add`, or when the tool's version changes and an installed plugin has to follow.
- An update check asks `registry.npmjs.org` for the newest version, at most every 14 days, and only in a terminal. It
  sends the package name and nothing else. `AGENT_DEVICE_NO_UPDATE_NOTIFIER=1` turns it off.

### 5. Network

- No telemetry or analytics. "Telemetry" in the code means a file with the gestures of a recording.
- The daemon listens on `127.0.0.1` with random ports. Requests need a token of 24 random bytes that is new at each
  start and lies in a file with mode 0600. Only `GET /health` works without it. The XCTest runner does the same with its
  own port and token.
- `cloud.agent-device.dev` is contacted only after `connect` or `auth`, or with `AGENT_DEVICE_CLOUD_AUTH` or an API key
  set. `agent-device proxy` is the way to open the daemon to other machines. The trial uses none of this.

### 6. What it does to the Mac

- **Permissions.** The native backend needs Accessibility, and Screen Recording for screenshots. Both are already granted
  to the program that starts it here, which `AXIsProcessTrusted` and `CGPreflightScreenCaptureAccess` confirmed without a
  dialog. Only `settings permission grant` asks for a permission.
- **System settings.** `settings appearance` switches dark mode through `osascript` and System Events, which opens a
  dialog the first time. Nothing else changes a setting on macOS.
- **`osascript`.** Apart from that, one function runs a small JavaScript to read process paths. It calls `proc_pidpath`
  and talks to no other app. On this path only plugins use it.
- **Files.** By default everything goes to `~/.agent-device`. The trial showed that the variables below don't move all of
  it: the built helper in `macos-helper/` and the logs of failed commands in `logs/` still went there. No login item, no launch agent, nothing in `~/Library` by
  its own code. Xcode and SwiftPM write their usual caches.
- **`~/Library/Developer/XCTestDevices`.** The code does remove a symlink there when the daemon starts, and it moves
  `XCTestDevices.agent-device-backup` back. Neither existed on this Mac before the trial.
- **Processes.** The daemon ends itself after five idle minutes. It stops an old runner with `/usr/bin/pkill -f`. The
  pattern contains the name of its own `.xctestrun` file with a random token, so it can't match another project's
  `xcodebuild`.

### 7. Code

- No `eval`, `new Function` or `vm` in either package. The Maestro plugin, which isn't installed, has one.
- Child processes go through one module without a shell.
- The JavaScript is minified, 4,231 lines with up to 145,000 characters. Its TypeScript source is in the repository.
- The repository's skills aren't part of the npm packages, and the trial doesn't use them. I looked through all
  four. Two mention `npm install -g agent-device@latest`, and tell agents not to run it by themselves.

## Settings for the trial

| Variable | Why |
| --- | --- |
| `AGENT_DEVICE_STATE_DIR`, `AGENT_DEVICE_HOME`, `AGENT_DEVICE_CLAIMS_DIR` | Daemon, plugins and claims in our own folder |
| `AGENT_DEVICE_IOS_RUNNER_DERIVED_PATH`, `AGENT_DEVICE_IOS_RUNNER_LEASE_DIR` | The XCTest runner's build and leases there too |
| `AGENT_DEVICE_NO_UPDATE_NOTIFIER=1` | No update check |
| `AGENT_DEVICE_MACOS_GHOST_CURSOR=0` | No second pointer drawn on the screen |

The layer drops every other `AGENT_DEVICE_*` variable from the environment, so no cloud key or remote daemon can slip in.

## What stays uncertain

- I didn't build the minified JavaScript from source and compare it. The provenance says that GitHub's runner built it
  from the tag. It doesn't say that the build tools were clean.
- I searched the code for risky calls and read the macOS parts closely. I didn't read all of it.
- I didn't compare the Android helpers with their source.
- The runner uses private XCTest and accessibility interfaces. They can break with an Xcode update.
- One maintainer account and automatic releases mean that a stolen GitHub account would reach npm with valid provenance.
