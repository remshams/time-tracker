# 0056: pick task colors from a 24-entry hue wheel

## Status

Proposed. It partially supersedes the clause of ADR 0041 listed under [Superseded clauses](#superseded-clauses). All other decisions in that record remain accepted.

## Date

2026-12-13

## Context

The macOS app and tt-desktop hashed the task ID with 64-bit FNV-1a and took the result modulo 7 to pick one of seven named colors: blue, teal, green, orange, red, purple and pink. With seven colors, five tasks share a color about 85% of the time, so the sidebar and the day overview often showed two tasks in the same color.

tt-desktop mapped the seven names onto the Omarchy theme's terminal colors. A theme has about eight hues, pink had no match and showed as yellow, and some themes give two keys the same value. The theme can't supply more distinct colors.

## Decision

Both clients pick a task's color from 24 entries: 12 hues, 30 degrees apart, each in a light and a dark tone. The FNV-1a hash of the task ID modulo 24 gives the index; the hue step is the index modulo 12, and indexes 0 to 11 are the light tone, 12 to 23 the dark tone.

| Tone | Saturation | Brightness (HSB value) |
|---|---|---|
| light | 0.70 | 0.92 |
| dark | 0.90 | 0.62 |

The hue names, in order from 0 degrees, are red, orange, yellow, lime, green, mint, cyan, azure, blue, violet, magenta and rose. The macOS app reads a color's name, such as "dark mint", to VoiceOver.

The macOS app keeps the rule in `TaskColor` in the `TrackerClient` package, and tt-desktop in `Shared/TaskColor`. Each client's tests pin the same task IDs to the same entries. tt-desktop no longer takes task colors from the Omarchy theme.

The disc behind a white action glyph darkens the task color by 0.3 in dark mode, as before, and also in light mode for the light tone: a white glyph on light yellow or lime is unreadable.

### Rejected alternatives

- **A larger fixed palette.** Twelve or sixteen named colors still collide often, and a palette of system colors doesn't have that many distinct entries.
- **Assigning colors by task order.** Distinct until there are more tasks than colors, but a task's color would change when another task is added or archived.
- **Storing a color per task on the server.** Stable and distinct, but it needs a schema migration, a protocol change and work in every client for a cosmetic property.

### Superseded clauses

This record replaces this clause of ADR 0041:

- "Decision": "`ColorRole.actionDisc(_:in:)`, the task color behind a white glyph, darkened by 0.3 in dark mode only." The disc is darkened by 0.3 in dark mode and for the light tone in light mode.

## Consequences

Two tasks still share a color about one time in 24, and neighboring hues, such as lime and green, look alike. Most task lists now show distinct colors without any stored state.

Every existing task gets a new color.

Task colors no longer follow the Omarchy theme, so they can clash with a theme's palette.

The Omarchy bar widget lives outside this repository and keeps the old seven-color rule until it is changed, so a task's dot in the bar can differ from its color in tt-desktop.

Nothing checks that the Swift and C++ copies of the rule agree beyond the shared test vectors.
