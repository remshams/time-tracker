# Project per task prototype

Throwaway code for the chosen design: a task belongs to one project, and all its time counts there. The data is made up and kept in memory. It never opens `tt.db` and isn't part of the Xcode project. The other options are in `../Tagging`.

```sh
apps/swiftui/Prototypes/ProjectPerTask/run.sh                 # build and open
apps/swiftui/Prototypes/ProjectPerTask/run.sh --app <dir>     # write a double-clickable app
apps/swiftui/Prototypes/ProjectPerTask/run.sh --check <dir>   # replay the Quick Track checks, write PNGs
apps/swiftui/Prototypes/ProjectPerTask/video/record.sh <mp4>  # record the walkthrough
```

`record.sh` needs ffmpeg from Homebrew, Accessibility and Screen Recording permission, and a screen that nothing else uses.
