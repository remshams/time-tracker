# Tagging prototype

Throwaway code to choose how time gets a project. It keeps its data in memory, never opens `tt.db`, and isn't part of the Xcode project. The choice fell on option A, which `../ProjectPerTask` shows in more detail.

```sh
apps/swiftui/Prototypes/Tagging/run.sh
```

Switch options at the top of the window and press ⌘K for Quick Track. To replay the key-driven checks and render the screenshots, run `run.sh --snapshots <dir>`.

- **A, project per task.** A task belongs to one project.
- **B, hashtags.** A task has any number of tags.
- **C, ask on start.** Quick Track asks for the project after the task.
- **D, current project.** All new time goes to one project until you switch.
- **E, usual project, typed override.** A task has a usual project, and each time can have another one. `code #glo` starts Code review for Globex.
