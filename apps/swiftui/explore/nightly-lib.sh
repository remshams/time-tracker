# Helpers for the testers of a nightly run, for zsh. Set UI_EXPLORER_SESSION and N (your notes folder), then source the
# `lib.sh` in the run's folder, which sets R (the checkout) and the end time.
unalias -a
export UI_EXPLORER_SESSION=${UI_EXPLORER_SESSION:?set your session name first} N=${N:?set your notes folder first}
X=$R/apps/swiftui/explore/explore
cd "$R"
# e COMMAND: runs `explore` and logs the command and its output to $N/log.txt.
e() { echo "[$(date +%T)] \$ $*" >> "$N/log.txt"; echo "\$ $*"; "$X" "$@" 2>&1 | tee -a "$N/log.txt"; return $pipestatus[1]; }
# q COMMAND: runs `explore` without the log and the errors, to set up data.
q() { "$X" "$@" 2>/dev/null; }
# The ID of the running worklog.
active_worklog() { q cli --field data.active_worklog.id tracking status; }
# task_id NAME
task_id() { q cli tasks list | python3 -c "
import json, sys
def find(value):
    if isinstance(value, dict):
        if value.get('name') == sys.argv[1]: print(value['id'])
        value = list(value.values())
    if isinstance(value, list):
        for item in value: find(item)
find(json.load(sys.stdin))" "$1" | head -1; }
# stop_tracking [OPTIONS OF tracking stop]
stop_tracking() { q cli tracking stop --expected-active "$(active_worklog)" "$@" > /dev/null; }
# utc DAYS HH:MM: the local time so many days from today, for example `utc -1 09:30`, as the CLI takes it.
utc() { python3 -c "
import datetime, sys
day = datetime.date.today() + datetime.timedelta(days=int(sys.argv[1]))
local = datetime.datetime.combine(day, datetime.time.fromisoformat(sys.argv[2])).astimezone()
print(local.astimezone(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))" "$1" "$2"; }
# add_worklog TASK_ID DAYS FROM TO: stores a finished worklog and prints its ID. Nothing may run.
add_worklog() {
    local id
    id=$(q cli --field data.worklog.id tracking start "$1" --at "$(utc $2 $3)") || { echo "start failed: $*" >&2; return 1; }
    q cli tracking stop --expected-active "$id" --at "$(utc $2 $4)" > /dev/null || { echo "stop failed: $*" >&2; return 1; }
    echo "$id"
}
