# Day overview mockup for tt-desktop

A static mockup of the day overview (design A of the SwiftUI design round in
`apps/swiftui/Tests/WorklogOverviewDesigns`) in tt-desktop's own look. It uses fixture data
from `Fixture.js`, the same day as `OverviewFixture`: Friday 13 November 2026 at 16:42 with
Checkout redesign running since 15:30.

Nothing here is part of the app build or of `bin/lint`. The QML imports `src/Shared` for the
tokens and the shared components, and the runner compiles the app's `Theme` and `Format`.
`OverviewTokens.qml` holds the values `Tokens.qml` doesn't have yet.

## Render

```sh
apps/omarchy/design/WorklogOverview/render.sh
```

It builds the runner with qmake6 into `build/`, renders offscreen at twice the pixel density
and writes `renders/<scenario>-<light|dark>.png`. Light uses Omarchy's Rosé Pine theme and dark
uses Tokyo Night, both copied into `themes/`. `SCENARIO_FILTER=small` renders one scenario.

| Scenario | Window | Shows |
| --- | --- | --- |
| `today` | 1100 × 760 | Today with the running worklog and the "now" line |
| `thursday` | 1100 × 760 | The overnight worklog from Wednesday and the folded night |
| `selected` | 1100 × 760 | A selected worklog with its keys and the worklog column |
| `small` | 640 × 420 | The app's minimum size: no right column, totals in one line, the timeline scrolls |
