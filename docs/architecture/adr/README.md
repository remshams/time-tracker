# Architecture decision records

This directory holds the architecture decisions for Time Tracker. Each record is one Markdown file named `NNNN-kebab-title.md`, numbered in decision order. Records use a lightweight format with five sections: Status, Date, Context, Decision, and Consequences.

## Rules

- A record starts as Proposed. Once a decision is approved, its status changes to Accepted.
- Accepted records are immutable. Fixing a typo is fine; changing what was decided is not. Write a new record instead.
- When every decision in a record changes, write a new record and mark the old one Superseded. The old record keeps its content and gains a Status note pointing at the replacement, for example `Superseded by ADR 0009`.
- When only part of a record changes, mark it `Partially superseded by ADR NNNN; all other decisions remain accepted.`
- When a record replaces all or part of an older one, the two link to each other. The new record doesn't need to list the replaced clauses.
- There is no index to update. The file names and headings hold the numbers and titles, and `grep -m1 '^# ' docs/architecture/adr/0*.md` lists them. `scripts/adr.py check` compares the file names, headings and citations.
- Another branch can take your record's number first. After a rebase, run `python3 scripts/adr.py renumber`. It gives your record the next free number and rewrites its citations.
