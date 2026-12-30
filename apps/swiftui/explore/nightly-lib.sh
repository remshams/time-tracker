# Helpers for the testers of a nightly run, for zsh. Set UI_EXPLORER_SESSION and EXPLORE_NOTES (your folder), then
# source the `lib.sh` in the run's folder, which sets EXPLORE_CHECKOUT and the end time. The variables have long names,
# because a tester's script that overwrites one could keep the screen.
unalias -a
export UI_EXPLORER_SESSION=${UI_EXPLORER_SESSION:?set your session name first}
export EXPLORE_NOTES=${EXPLORE_NOTES:?set your notes folder first}
EXPLORE_TOOL=$EXPLORE_CHECKOUT/apps/swiftui/explore/explore
# Without the folder, the script couldn't remember that it started a session.
mkdir -p "$EXPLORE_NOTES" || exit 1
# Before the change to the checkout, which `finish` deletes.
EXPLORE_NOTES=${EXPLORE_NOTES:A}
cd "$EXPLORE_CHECKOUT"
# A script that fails or is stopped before its `end` must not keep the screen. A shell that started no session ends none.
# The file also remembers a start in a subshell, such as `e start | tail`.
EXPLORE_STARTED=$EXPLORE_NOTES/.started-$$
rm -f "$EXPLORE_STARTED"
# Without it, zsh skips the EXIT trap when `set -e` stops the script.
setopt posix_traps
trap '[[ ! -e $EXPLORE_STARTED ]] || { rm -f "$EXPLORE_STARTED"; "$EXPLORE_TOOL" end > /dev/null 2>&1 }' EXIT
trap 'exit 1' HUP INT TERM
# e COMMAND: runs `explore` and logs the command and its output to $EXPLORE_NOTES/log.txt.
e() {
    [[ $1 != start ]] || touch "$EXPLORE_STARTED"
    print -r -- "[$(date +%T)] \$ $*" >> "$EXPLORE_NOTES/log.txt"
    print -r -- "\$ $*"
    "$EXPLORE_TOOL" "$@" 2>&1 | tee -a "$EXPLORE_NOTES/log.txt"
    return $pipestatus[1]
}
# q COMMAND: runs `explore` without the log, to set up data.
q() { "$EXPLORE_TOOL" "$@"; }
# The ID of the running worklog.
active_worklog() { q cli --field data.active_worklog.id tracking status; }
# task_id NAME: fails if there is no such task.
task_id() { q cli tasks list | jq -er --arg name "$1" 'first(.data.tasks[].task | select(.name == $name) | .id)'; }
# add_project NAME: creates a project and prints its ID.
add_project() { q cli --field data.id projects create "$1"; }
# add_task NAME [PROJECT_ID]: creates a task and prints its ID.
add_task() { q cli --field data.id tasks create ${2:+--project=$2} "$1"; }
# stop_tracking [OPTIONS OF tracking stop]
stop_tracking() { q cli tracking stop --expected-active "$(active_worklog)" "$@" > /dev/null; }
# utc DAYS HH:MM: the local time so many days from today, for example `utc -1 09:30`, as the CLI takes it.
utc() { python3 -c "
import datetime, sys
day = datetime.date.today() + datetime.timedelta(days=int(sys.argv[1]))
local = datetime.datetime.combine(day, datetime.time.fromisoformat(sys.argv[2])).astimezone()
print(local.astimezone(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))" "$1" "$2"; }
# add_worklog TASK_ID DAYS FROM TO: stores a finished worklog and prints its ID. Nothing may run, and the task may have
# no later worklog, so create a task for it.
add_worklog() {
    local id
    id=$(q cli --field data.worklog.id tracking start "$1" --at "$(utc $2 $3)") || return 1
    q cli tracking stop --expected-active "$id" --at "$(utc $2 $4)" > /dev/null || return 1
    print -r -- "$id"
}
