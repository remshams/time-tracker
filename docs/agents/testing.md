# Tests and tools

Read this before you run a mutation check, act on a surviving mutant, write a property test or install a check tool.

## Which mutation checks to run

Select the scope from the whole task's changes, committed and uncommitted ([ADR 0014](../architecture/adr/0014-scope-mutation-checks-to-task-changes.md)).

| Change | Check |
|---|---|
| Rust production files | `cargo mutants --workspace --file <path>`, with one `--file` for each changed file. `check.py` prints this command for the branch |
| Only Rust tests | The production files they exercise, or `--package <name>` when that is unclear |
| Shared Rust code, dependencies, features or build configuration | The affected crates, or `--workspace` when you can't bound the impact |
| `tools/ui-explorer` | `cargo mutants` in that folder, which is a workspace of its own. For the files that its README names, use a machine without other work: such a mutant can stop unrelated processes |
| Portable Swift production files | `python3 scripts/check.py --full` runs them. `python3 scripts/swift-mutations.py --files <path> ...` is quicker for single files |
| Only Swift tests, test support or `Package.swift` | None. The nightly run covers them ([ADR 0064](../architecture/adr/0064-mutate-only-the-production-files-a-swift-branch-changed.md)) |
| Documentation, or anything that can't affect production behavior, tests or build inputs | None |

Add `--test-workspace true` when the mutants rely on tests in other crates. `--in-diff` and `--iterate` help while you work but don't replace the check, because they miss reduced coverage in unchanged code. cargo-mutants doesn't mutate SQL, so check by hand that a test covers each changed query or trigger. Report the scope, or why you skipped it, at handoff.

The nightly run on `main` doesn't replace this check.

On Linux, create two folders first, one on the disk for the build copies and one in `/tmp` for the test files, and delete both afterwards:

```sh
TMPDIR=<new folder on disk> cargo mutants --workspace --file <path> \
  -C --config -C "env.TMPDIR.value='<new folder in /tmp>'" \
  -C --config -C "env.TMPDIR.force=true"
```

## Surviving mutants

Missed and timed-out mutants count as failures. Muter reports a missed one as `passed`. Resolve it by adding a test. Before you delete the code instead, trace every path that reaches it, including error paths, and confirm that none needs it. If the code is needed but no test can observe the change, keep it and report the mutant.

`cargo-crap` can't match the macro-generated functions in `crates/tracker-domain/src/ids.rs`. Test them directly and don't refactor the ID types to satisfy the report.

## Property tests

- Write one with `proptest` for a rule in the Rust core that must hold for every input, such as "a worklog's segments add up to its length". Keep an example that shows an exact result or documents a case a reader would look up, and remove one that a property covers ([ADR 0066](../architecture/adr/0066-check-rules-for-every-input-with-property-tests.md)).
- Make the inputs that matter likely. Fully random text fails at its first character, so change one character of a valid text instead.
- To look further than the fixed seed, run `PROPTEST_RNG_SEED=7 PROPTEST_CASES=100000 cargo test --release <test>`. Turn an input that breaks the rule into an example test. A slow property takes a fraction of `ProptestConfig::default().cases`, not a fixed number.
- `.cargo/config.toml` fixes the seed. Don't set one in a test, and don't change the seed or the number of cases to kill a mutant.

## Tools

`check.py` names the install command of a tool it misses (`INSTALL_HINTS`). It pins Rust and Swift but doesn't check the versions of the other tools, so compare them when a result differs from CI. These need their own commands:

| Tool | Install |
|---|---|
| Rust | `rustup toolchain install 1.100.1 --component clippy,rustfmt,llvm-tools-preview` |
| cargo-mutants | `cargo install --locked cargo-mutants --version 27.1.0` |
| `apps/omarchy/bin/e2e` | `sway`, `wtype`, `at-spi2-core`, `python-gobject`, and a C compiler with `wayland-scanner` |

After `cargo llvm-cov` ran with another Rust version, delete `target/llvm-cov-target`. Coverage binaries from another toolchain stay there and skew the CRAP scores.

Dependabot updates Cargo dependencies and GitHub Actions. Update the rest by hand:

- the Swift toolchain, swiftly, Xcode, Muter and arbitre
- cargo-audit in `dependencies.yml`
- the tool versions in `check.py` and in the table above, with their pins in the workflows and `setup-rust`
- `rust_image` in the server's `deploy.json`
