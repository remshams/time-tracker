# Architecture decision records

Each record explains one decision that shapes Time Tracker: why it was made, what applies now and what was rejected. `grep -m1 '^# ' docs/architecture/adr/0*.md` lists them.

## When to write one

Most changes need no record. Suggest one in a single sentence when all three apply, and write it only after the user agreed:

- The decision is expensive to reverse.
- It had a real alternative.
- A later reader would otherwise undo it.

Everything else belongs closer to the code: a rule in a comment or a test, a design value in the token file, the reason for a change in the pull request description.

## How to write one

- Name the file `NNNN-kebab-title.md` and use the sections Context, Decision and Rejected alternatives.
- Number it one above the highest number ever used. Numbers up to 0076 are taken, also those of deleted records, because old commits and issues still mention them.
- Stay under 350 words. Leave out what the code, a test or the [architecture document](../architecture.md) already says.
- A record describes what applies now. When a decision changes, edit its record. When it no longer matters, delete the record. Git keeps the old text, for example `git log -p -- 'docs/architecture/adr/0049-*'`.
- Look for a record to extend before you add one.

`scripts/adr.py check` checks the length, the file names, the headings and the citations.

Another branch can take your record's number first. After a rebase, run `python3 scripts/adr.py renumber`. It gives your record the next number and rewrites its citations.
