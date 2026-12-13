.pragma library
.import "Fixture.js" as Fixture

// Lays out one day on a vertical timeline fitted to the worked hours. Long gaps fold into a
// band of fixed height. `available` is the height to fit; the result can be taller when the
// day doesn't fit at the smallest minute height, and the view scrolls then.
function compute(day, available, tokens) {
    const entries = day.entries.map(entry => ({
                id: entry.id,
                task: entry.task,
                start: entry.start,
                end: entry.end,
                shownStart: Math.max(entry.start, 0),
                shownEnd: Math.min(Fixture.endOf(entry), 1440),
                running: entry.end === null
            })).sort((a, b) => a.shownStart - b.shownStart)
    if (entries.length === 0)
        return { empty: true, entries: [], gaps: [], folds: [], hours: [], height: 0, untracked: 0 }

    const first = Math.floor(entries[0].shownStart / 60) * 60
    const lastEnd = Math.max(...entries.map(entry => entry.shownEnd))
    const last = Math.min(1440, Math.ceil((lastEnd + 10) / 15) * 15)

    const gaps = []
    const folds = []
    for (let index = 1; index < entries.length; ++index) {
        const start = entries[index - 1].shownEnd
        const end = entries[index].shownStart
        if (end - start >= tokens.foldMinutes)
            folds.push({ start: start, end: end })
        else if (end - start >= tokens.minimumGapMinutes)
            gaps.push({ start: start, end: end })
    }

    const foldHeight = tokens.size.foldHeight
    const foldedMinutes = folds.reduce((sum, fold) => sum + fold.end - fold.start, 0)
    const shownMinutes = last - first - foldedMinutes
    const fitted = (available - folds.length * foldHeight) / shownMinutes
    const perMinute = Math.max(tokens.minuteHeightMin, Math.min(tokens.minuteHeightMax, fitted))

    function y(minutes) {
        let offset = (minutes - first) * perMinute
        for (const fold of folds) {
            if (minutes >= fold.end)
                offset -= (fold.end - fold.start) * perMinute - foldHeight
            else if (minutes > fold.start)
                offset -= (minutes - fold.start) * perMinute - (minutes - fold.start) / (fold.end - fold.start) * foldHeight
        }
        return offset
    }

    const hours = []
    for (let hour = Math.ceil(first / 60); hour * 60 <= last; ++hour) {
        const minutes = hour * 60
        if (!folds.some(fold => minutes > fold.start && minutes < fold.end))
            hours.push({ minutes: minutes, y: y(minutes) })
    }

    const place = item => Object.assign(item, { y: y(item.shownStart ?? item.start), height: y(item.shownEnd ?? item.end) - y(item.shownStart ?? item.start) })
    entries.forEach(place)
    gaps.forEach(place)
    folds.forEach(place)

    return {
        empty: false,
        entries: entries,
        gaps: gaps,
        folds: folds,
        hours: hours,
        height: y(last),
        y: y,
        untracked: gaps.reduce((sum, gap) => sum + gap.end - gap.start, 0),
        firstStart: entries[0].start,
        lastEnd: entries[entries.length - 1].end
    }
}
