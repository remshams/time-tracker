# 0019: read coherent workflow state

## Context

The clients show tasks, the running worklog and today's totals together. When each came from its own request, a write between two requests made the answers disagree. Clients then compared revisions and retried, and had code for a refresh that succeeded without data.

At first every response carried the whole task list and the running worklog. That repeated the data in reports, history pages and writes, and tied unrelated responses together.

## Decision

- What a refresh shows together comes from one request, which the server answers from one SQLite read transaction. `GET /v1/tasks` returns the tasks, the projects and the running worklog. `/v1/state/daily-overview` adds the totals, and `/v1/state/worklog-range` returns worklogs with their tasks and projects.
- Every other response carries only its own data. History, reports and tracking have their own reads, and a write returns only its result.
- The bridge's refresh returns the task list that it read. It has no export that returns a cached one.
- A failed or invalid refresh keeps everything the client showed before.
- A write that succeeded stays a success when the refresh after it fails.

## Rejected alternatives

- **Separate reads with a revision each.** They need the comparison and the retry in every client.
- **The full state in every response.** Each new client would make it larger.
- **A route for each screen or platform, or a general query language.** One person's clients need three combinations.
