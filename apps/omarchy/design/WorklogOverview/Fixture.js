.pragma library

// The same day as OverviewFixture in apps/swiftui/Tests/WorklogOverviewDesigns/Harness.swift:
// Friday 13 November 2026, 16:42, Checkout redesign running since 15:30, 5:51 today.
// Times are minutes after the day's midnight; the overnight worklog starts at -90 on Thursday.

var now = 16 * 60 + 42

// Color names follow TaskColor's set. The real app derives them from the task id.
var tasks = {
    "t1": { name: "Checkout redesign", color: "red", lastWorked: "Running since 15:30" },
    "t2": { name: "Code review", color: "orange", lastWorked: "Today 13:12" },
    "t3": { name: "Team sync and planning", color: "blue", lastWorked: "Today 11:42" },
    "t4": { name: "Invoice export for the quarterly finance report", color: "purple", lastWorked: "Yesterday" },
    "t5": { name: "Support inbox", color: "green", lastWorked: "2 days ago" },
    "t6": { name: "Database migration", color: "teal", lastWorked: "6 days ago" },
    "t7": { name: "Hiring interviews", color: "pink", lastWorked: "Never" }
}
var taskOrder = ["t1", "t2", "t3", "t4", "t5", "t6", "t7"]

function at(hour, minute) {
    return hour * 60 + minute
}

function w(id, task, start, end) {
    return { id: id, task: task, start: start, end: end }
}

// Oldest first. `end` is null while the worklog runs.
var days = [
    { weekday: "Saturday", short: "Sat", date: 7, entries: [w("w60", "t6", at(10, 0), at(12, 0))] },
    { weekday: "Sunday", short: "Sun", date: 8, entries: [] },
    { weekday: "Monday", short: "Mon", date: 9, entries: [
            w("w40", "t3", at(9, 30), at(10, 30)), w("w41", "t4", at(10, 45), at(12, 15)),
            w("w42", "t5", at(13, 30), at(17, 0))] },
    { weekday: "Tuesday", short: "Tue", date: 10, entries: [
            w("w30", "t1", at(8, 30), at(12, 0)), w("w31", "t2", at(13, 0), at(14, 15)),
            w("w32", "t5", at(14, 15), at(15, 0)), w("w33", "t1", at(15, 0), at(17, 30))] },
    { weekday: "Wednesday", short: "Wed", date: 11, entries: [
            w("w20", "t3", at(9, 0), at(10, 0)), w("w21", "t5", at(10, 10), at(12, 30)),
            w("w22", "t1", at(14, 0), at(15, 0)), w("w23", "t2", at(15, 15), at(16, 0)),
            w("w24", "t4", at(22, 30), at(24, 40))] },
    { weekday: "Thursday", short: "Thu", date: 12, entries: [
            w("w24", "t4", at(-2, 30), at(0, 40)), w("w10", "t4", at(8, 45), at(10, 30)),
            w("w11", "t2", at(10, 30), at(11, 15)), w("w12", "t1", at(13, 0), at(15, 30)),
            w("w13", "t3", at(15, 45), at(16, 20)), w("w14", "t1", at(16, 20), at(18, 5))] },
    { weekday: "Friday", short: "Fri", date: 13, today: true, entries: [
            w("w1", "t3", at(9, 27), at(10, 12)), w("w2", "t1", at(10, 12), at(11, 42)),
            w("w3", "t3", at(11, 42), at(12, 27)), w("w4", "t2", at(13, 12), at(13, 57)),
            w("w5", "t1", at(13, 57), at(14, 51)), w("w6", "t1", at(15, 30), null)] }
]

var todayIndex = 6

function endOf(entry) {
    return entry.end === null ? now : entry.end
}

// The part of a worklog inside its day, in minutes.
function minutesInDay(entry) {
    return Math.max(0, Math.min(endOf(entry), 1440) - Math.max(entry.start, 0))
}

function dayMinutes(day) {
    return day.entries.reduce((sum, entry) => sum + minutesInDay(entry), 0)
}

// Per-task totals inside the day, longest first.
function totalsByTask(day) {
    const totals = {}
    for (const entry of day.entries)
        totals[entry.task] = (totals[entry.task] || 0) + minutesInDay(entry)
    return Object.keys(totals).map(task => ({ task: task, minutes: totals[task] })).sort((a, b) => b.minutes - a.minutes)
}

// Today's minutes per task, for the sidebar rows.
function todayMinutesFor(task) {
    const total = totalsByTask(days[todayIndex]).find(item => item.task === task)
    return total ? total.minutes : 0
}

function clock(minutes) {
    const value = ((minutes % 1440) + 1440) % 1440
    return String(Math.floor(value / 60)).padStart(2, "0") + ":" + String(value % 60).padStart(2, "0")
}

// "Wed 22:30" for a time before the day began, "09:27" otherwise.
function moment(minutes, previousShort) {
    return minutes < 0 ? previousShort + " " + clock(minutes) : clock(minutes)
}

// "45 min", "1 h 24 min", "2 h".
function span(minutes) {
    const hours = Math.floor(minutes / 60)
    const rest = minutes % 60
    if (hours === 0)
        return rest + " min"
    return rest === 0 ? hours + " h" : hours + " h " + rest + " min"
}
