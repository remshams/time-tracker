# 0056: pick task colors from a 24-entry hue wheel

## Status

Proposed.

## Date

2026-12-13

## Context

The macOS app and tt-desktop hashed the task ID with 64-bit FNV-1a and took the result modulo 7 to pick one of seven named colors: blue, teal, green, orange, red, purple and pink. With seven colors, five tasks share a color about 85% of the time, so the sidebar and the day overview often showed two tasks in the same color.

tt-desktop mapped the seven names onto the Omarchy theme's terminal colors. A theme has about eight hues, pink had no match and showed as yellow, and some themes give two keys the same value. The theme can't supply more distinct colors.

## Decision

Both clients pick a task's color from 24 entries: 12 hues, 30 degrees apart, each in a pale and a deep tone. The FNV-1a hash of the task ID modulo 24 gives the index; the hue step is the index modulo 12, and indexes 0 to 11 are the pale tone, 12 to 23 the deep tone.

The entries are OKLCH colors with chroma 0.14 and hue 25 + 30 × step degrees. Lightness depends on the tone and the appearance:

| Tone | Dark appearance | Light appearance |
|---|---|---|
| pale | 0.82 | 0.64 |
| deep | 0.68 | 0.50 |

The conversion uses Björn Ottosson's Oklab matrices and the sRGB transfer function, and clamps channels outside the sRGB gamut.

The hue names, in step order, are red, orange, yellow, lime, green, mint, cyan, azure, blue, violet, magenta and pink. Only the macOS app names the colors: it reads a name, such as "deep mint", to VoiceOver.

The macOS app keeps the rule in `TaskColor` in the `TrackerClient` package and resolves it per appearance through a dynamic `NSColor`. tt-desktop keeps it in `Shared/TaskColor`, and QML calls `theme.taskColor(taskId, theme.dark)`, so a binding follows a switch between a light and a dark theme. Both clients' tests pin one task ID for each of the 24 entries to the same colors in both appearances. tt-desktop no longer takes task colors from the Omarchy theme.

### Rejected alternatives

- **Hue, saturation and brightness steps.** The first version of this change used HSB. Equal brightness doesn't mean equal perceived lightness: dark blue text was unreadable on a dark theme while yellow stood out. OKLCH keeps every hue at the same perceived lightness.
- **Computing the color in the Rust core.** The bridge would hold the one copy of the rule, as it does for worklog days ([ADR 0049](0049-group-worklogs-into-local-days-in-the-rust-core.md)). But the views ask for a color per row on every redraw, synchronously, and the rule is about 30 lines with no domain data behind it. A new C-ABI export and a cache in each client cost more than two copies that the same test vectors pin.
- **A larger fixed palette.** Twelve or sixteen named colors still collide often, and a palette of system colors doesn't have that many distinct entries.
- **Assigning colors by task order.** Distinct until there are more tasks than colors, but a task's color would change when another task is added or archived.
- **Storing a color per task on the server.** Stable and distinct, but it needs a schema migration, a protocol change and work in every client for a cosmetic property.

## Consequences

Two tasks still share a color about one time in 24, and neighboring hues, such as lime and green, look alike. Most task lists now show distinct colors without any stored state.

Every existing task gets a new color.

Task colors no longer follow the Omarchy theme, so they can clash with a theme's palette.

The Omarchy bar widget lives outside this repository and keeps the old seven-color rule until it is changed, so a task's dot in the bar can differ from its color in tt-desktop.

Only the shared test table checks that the Swift and C++ copies of the rule agree.
