# 0066: check rules for every input with property tests

## Status

Proposed

## Date

2026-12-23

## Context

Most tests of the Rust core check inputs that someone picked. Several rules must hold for every input: a worklog's day segments add up to its length in any time zone, stored worklogs of one task never overlap, and text from a request never panics the server. The rewrite from chrono to jiff ([ADR 0061](0061-use-jiff-for-time-and-keep-chronos-text.md)) broke the last one until `83bae920`, and no existing test failed. The nightly mutation tests ([ADR 0062](0062-run-every-mutation-test-at-night.md)) show where the picked inputs are too weak, but they don't try new ones.

## Decision

- Rules of the Rust core that must hold for every input get a property test with `proptest`, next to the example tests of the same code. It is a development dependency without its default features, so no program contains it.
- `.cargo/config.toml` fixes the seed for every `cargo` command started inside the repository. A run checks the same inputs every time, and cargo-mutants gives the same result twice.
- An input that breaks a rule, or that shows a surviving mutant, becomes an example test. `.cargo/config.toml` turns off proptest's regression files, which would hold the same inputs as unreadable seeds.
- An example stays when it shows an exact result or documents a case a reader would look up. An example that a property covers goes.
- The Swift and Qt clients get no property tests. They take these rules from the Rust core ([ADR 0049](0049-group-worklogs-into-local-days-in-the-rust-core.md), [ADR 0057](0057-suggest-and-read-backdated-switch-times-in-the-rust-core.md)).

A generator written by hand, without a dependency, was rejected. It would not reduce a failing input to a small one, which matters for the random series of database writes. A new seed for every run was rejected as well. It would find more over time, but a pull request could fail because of a bug it didn't add.

## Consequences

- The property tests run with every `cargo test`, so in `check.py`, the pre-push hook, CI and the mutation tests.
- Every run checks the same inputs, so a rare failure stays hidden until someone runs another seed. The inputs change when a generator, the `proptest` version or the compiled-in time zone rules do.
- cargo-mutants runs every property once per mutant. A slow one gets a fraction of the default number of inputs, such as the one that writes to a database, so `PROPTEST_CASES` still raises it.
- A test binary started without `cargo`, or `cargo` started outside the repository with `--manifest-path`, picks a random seed.
- A property needs a rule that holds without knowing the exact answer. Wording, error kinds and layouts stay examples.
