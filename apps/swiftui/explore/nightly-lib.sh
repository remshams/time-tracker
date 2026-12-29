# Helpers for the testers of a nightly run, for zsh. Set UI_EXPLORER_SESSION and N (your notes folder), then source the
# `lib.sh` in the run's folder, which sets R (the checkout) and the end time.
unalias -a
export UI_EXPLORER_SESSION=${UI_EXPLORER_SESSION:?set your session name first} N=${N:?set your notes folder first}
X=$R/apps/swiftui/explore/explore
# Before the change to the checkout, which `finish` deletes.
N=${N:A}
cd "$R"
# A script that fails or is stopped before its `end` must not keep the screen. A shell that started no session ends none.
# The file also remembers a start in a subshell, such as `e start | tail`.
STARTED=$N/.started-$$
rm -f "$STARTED"
# Without it, zsh skips the EXIT trap when `set -e` stops the script.
setopt posix_traps
trap '[[ ! -e $STARTED ]] || { rm -f "$STARTED"; "$X" end > /dev/null 2>&1 }' EXIT
trap 'exit 1' HUP INT TERM
# e COMMAND: runs `explore` and logs the command and its output to $N/log.txt.
e() {
    [[ $1 != start ]] || touch "$STARTED"
    print -r -- "[$(date +%T)] \$ $*" >> "$N/log.txt"
    print -r -- "\$ $*"
    "$X" "$@" 2>&1 | tee -a "$N/log.txt"
    return $pipestatus[1]
}
# q COMMAND: runs `explore` without the log, to set up data.
q() { "$X" "$@"; }
# The ID of the running worklog.
active_worklog() { q cli --field data.active_worklog.id tracking status; }
# task_id NAME
task_id() { q cli tasks list | jq -r --arg name "$1" 'first(.data.tasks[].task | select(.name == $name) | .id)'; }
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
