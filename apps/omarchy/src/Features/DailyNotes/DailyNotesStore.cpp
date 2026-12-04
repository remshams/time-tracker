#include "Features/DailyNotes/DailyNotesStore.h"

#include <QJsonArray>
#include <QJsonObject>
#include <QLocale>
#include <QPointer>

#include "Contracts/TrackerGateway.h"
#include "Features/DailyNotes/DailyNoteCopy.h"
#include "Features/DailyNotes/DailyNoteText.h"
#include "Features/DailyTotals/DailyTotalsStore.h"
#include "Features/TaskCatalog/TaskCatalogStore.h"
#include "Features/Tracking/TrackingStore.h"
#include "Shared/DisplayClock.h"
#include "Shared/TaskColor.h"

namespace {

// The counter separates thousands like the approved design, whatever the system locale.
QString grouped(int value) {
    return QLocale(QLocale::English, QLocale::UnitedStates).toString(value);
}

} // namespace

DailyNotesStore::DailyNotesStore(TrackerGateway *gateway, TaskCatalogStore *catalog, TrackingStore *tracking,
                                 DailyTotalsStore *totals, DisplayClock *clock, Clipboard clipboard, QObject *parent)
    : QObject(parent), gateway_(gateway), catalog_(catalog), tracking_(tracking), totals_(totals), clock_(clock),
      clipboard_(std::move(clipboard)), date_(today()) {
    messageTimer_.setSingleShot(true);
    messageTimer_.setInterval(5000);
    connect(&messageTimer_, &QTimer::timeout, this, &DailyNotesStore::clearMessage);
    // Totals announce catalog and tracking changes too, so this covers names and the running task.
    connect(totals_, &DailyTotalsStore::totalsChanged, this, &DailyNotesStore::takeTotals);
    connect(clock_, &DisplayClock::dayChanged, this, &DailyNotesStore::catchUpDay);
    takeTotals();
}

QDate DailyNotesStore::today() const {
    return clock_->now().toLocalTime().date();
}

QString DailyNotesStore::date() const {
    return date_.toString(Qt::ISODate);
}

void DailyNotesStore::takeTotals() {
    // A draft held over midnight keeps the durations of its own day.
    if (date_ != today()) {
        return;
    }
    seconds_ = totals_->seconds();
    totalsKnown_ = totals_->known();
    refreshRows();
}

QList<DailyNotesStore::Row> DailyNotesStore::rowsNow() const {
    QList<TaskItem> tasks;
    for (const TaskItem &task : catalog_->tasks()) {
        if (seconds_.value(task.id) > 0) {
            tasks.append(task);
        }
    }
    QList<Row> rows;
    for (const TaskItem &task : DailyTotalsStore::byTimeToday(tasks, seconds_)) {
        rows.append({task.id, task.name, task.archived, seconds_.value(task.id), notes_.value(task.id)});
    }
    return rows;
}

std::optional<DailyNotesStore::Row> DailyNotesStore::rowFor(const QString &taskId) const {
    const std::optional<TaskItem> task = catalog_->task(taskId);
    const qint64 seconds = seconds_.value(taskId);
    if (!task || seconds <= 0) {
        return std::nullopt;
    }
    return Row{task->id, task->name, task->archived, seconds, notes_.value(taskId)};
}

void DailyNotesStore::refreshRows() {
    QStringList ids;
    for (const Row &row : rowsNow()) {
        ids.append(row.taskId);
    }
    if (ids != rowIds_) {
        rowIds_ = ids;
        emit rowIdsChanged();
    }
    ++revision_;
    emit rowsChanged();
}

int DailyNotesStore::doneCount() const {
    int done = 0;
    for (const QString &id : rowIds_) {
        done += notes_.value(id).isEmpty() ? 0 : 1;
    }
    return done;
}

QString DailyNotesStore::subtitle() const {
    QString day = QLocale().toString(date_, QStringLiteral("dddd, d MMMM"));
    if (!totalsKnown_) {
        return day;
    }
    const QList<Row> rows = rowsNow();
    if (rows.isEmpty()) {
        return tr("%1 · nothing tracked yet").arg(day);
    }
    // The sum of the rounded rows, so it matches what a spreadsheet adds up after a copy.
    qint64 total = 0;
    for (const Row &row : rows) {
        total += DailyNoteCopy::roundedSeconds(row.seconds);
    }
    QStringList parts{day, DailyNoteCopy::roundedDuration(total)};
    if (known_) {
        const int missing = totalCount() - doneCount();
        parts.append(missing == 0   ? tr("all notes written")
                     : missing == 1 ? tr("1 note missing")
                                    : tr("%1 notes missing").arg(missing));
    }
    return parts.join(QStringLiteral(" · "));
}

QVariantMap DailyNotesStore::row(const QString &taskId) const {
    const std::optional<Row> row = rowFor(taskId);
    if (!row) {
        return {};
    }
    return {{QStringLiteral("taskId"), row->taskId},
            {QStringLiteral("name"), row->name},
            {QStringLiteral("colorName"), TaskColor::nameFor(row->taskId)},
            {QStringLiteral("archived"), row->archived},
            {QStringLiteral("running"), date_ == today() && tracking_->runningTaskId() == row->taskId},
            {QStringLiteral("seconds"), row->seconds},
            {QStringLiteral("duration"), DailyNoteCopy::roundedDuration(row->seconds)},
            {QStringLiteral("note"), row->note}};
}

bool DailyNotesStore::hasTime(const QString &taskId) const {
    return rowFor(taskId).has_value();
}

QString DailyNotesStore::draftPreview() const {
    const std::optional<Row> row = rowFor(editingTaskId_);
    if (!row) {
        return {};
    }
    return DailyNoteCopy::row({row->name, row->seconds, draft_}).replace(QLatin1Char('\t'), QStringLiteral(" ⇥ "));
}

void DailyNotesStore::catchUpDay() {
    // A draft keeps its day until it is saved or discarded.
    if (editingTaskId_.isEmpty()) {
        reload();
    }
}

void DailyNotesStore::reload() {
    if (editingTaskId_.isEmpty() && date_ != today()) {
        startToday();
    }
    if (reading_) {
        readAgain_ = true;
        return;
    }
    reading_ = true;
    const QDate date = date_;
    const int generation = generation_;
    QPointer<DailyNotesStore> self(this);
    gateway_->dailyNotes(date.toString(Qt::ISODate), [self, generation, date](const BridgeReply &reply) {
        if (self) {
            self->finishRead(generation, date, reply);
        }
    });
}

void DailyNotesStore::finishRead(int generation, const QDate &date, const BridgeReply &reply) {
    reading_ = false;
    if (generation == generation_ && date == date_) {
        if (reply.ok) {
            QHash<QString, QString> notes;
            const QJsonArray stored = reply.data.toArray();
            for (const auto &value : stored) {
                const QJsonObject note = value.toObject();
                notes.insert(note.value(QStringLiteral("taskId")).toString(),
                             note.value(QStringLiteral("text")).toString());
            }
            notes_ = std::move(notes);
            // A draft started before the first read took no stored note; an unedited one takes it now.
            const bool firstDraftRead = !known_ && !edited();
            known_ = true;
            loadError_.clear();
            if (draftReload_) {
                takeReloadedNote(*draftReload_);
            } else if (firstDraftRead && !editingTaskId_.isEmpty()) {
                reviewedText_ = notes_.value(editingTaskId_);
                draft_ = reviewedText_;
                emit draftChanged();
            }
        } else {
            loadError_ = reply.error;
        }
        draftReload_.reset();
        emit notesChanged();
        refreshRows();
    } else {
        // The answer is for a day or data source the store has left; read the current one.
        readAgain_ = true;
    }
    if (readAgain_) {
        readAgain_ = false;
        reload();
    }
}

void DailyNotesStore::takeReloadedNote(const DraftReload &request) {
    // A draft that was closed, replaced or edited since keeps its text.
    if (request.taskId != editingTaskId_) {
        return;
    }
    const QString stored = notes_.value(editingTaskId_);
    if (uncertain_) {
        uncertain_ = false;
        saveError_.clear();
        if (stored == sentText_ || stored == reviewedText_) {
            // The save was stored or lost: the draft stays and the next save expects what is stored.
            reviewedText_ = stored;
        } else {
            // Another client changed the note, so Reload shows its text before a save can replace it.
            conflict_ = true;
        }
        emit draftChanged();
    } else if (conflict_ && draft_ == request.draft) {
        reviewedText_ = stored;
        draft_ = stored;
        conflict_ = false;
        emit draftChanged();
    }
}

void DailyNotesStore::reset() {
    ++generation_;
    readAgain_ = reading_;
    const bool wasSaving = saving_;
    saving_ = false;
    endDraft();
    startToday();
    if (wasSaving) {
        emit saveFinished();
    }
}

void DailyNotesStore::startToday() {
    date_ = today();
    notes_.clear();
    known_ = false;
    loadError_.clear();
    emit notesChanged();
    takeTotals();
}

void DailyNotesStore::setDraft(const QString &draft) {
    if (draft_ == draft) {
        return;
    }
    draft_ = draft;
    // An unconfirmed save keeps its message next to Reload until the stored note is read.
    if (!uncertain_) {
        saveError_.clear();
    }
    emit draftChanged();
}

bool DailyNotesStore::edited() const {
    return DailyNoteText::normalized(draft_) != DailyNoteText::normalized(reviewedText_);
}

int DailyNotesStore::draftLength() const {
    return DailyNoteText::length(DailyNoteText::normalized(draft_));
}

bool DailyNotesStore::counterVisible() const {
    return draftLength() >= DailyNoteText::counterThreshold;
}

QString DailyNotesStore::counterText() const {
    return QStringLiteral("%1 / %2").arg(grouped(draftLength()), grouped(DailyNoteText::maximumLength));
}

bool DailyNotesStore::canSave() const {
    return !editingTaskId_.isEmpty() && !saving_ && draftLength() <= DailyNoteText::maximumLength;
}

bool DailyNotesStore::edit(const QString &taskId) {
    if (!hasTime(taskId)) {
        return false;
    }
    if (editingTaskId_ == taskId) {
        return true;
    }
    if (saving_) {
        return false;
    }
    moveTo(taskId);
    // After midnight an unchanged draft ends without starting this one.
    return saving_ || !editingTaskId_.isEmpty();
}

void DailyNotesStore::beginDraft(const QString &taskId) {
    editingTaskId_ = taskId;
    reviewedText_ = notes_.value(taskId);
    draft_ = reviewedText_;
    conflict_ = false;
    uncertain_ = false;
    draftReload_.reset();
    saveError_.clear();
    emit draftChanged();
}

void DailyNotesStore::endDraft() {
    editingTaskId_.clear();
    reviewedText_.clear();
    draft_.clear();
    conflict_ = false;
    uncertain_ = false;
    draftReload_.reset();
    saveError_.clear();
    nextTaskId_.clear();
    copyAfterSave_ = false;
    emit draftChanged();
}

void DailyNotesStore::advance(int step) {
    const qsizetype count = rowIds_.size();
    if (count == 0) {
        return;
    }
    const qsizetype current = rowIds_.indexOf(editingTaskId_);
    qsizetype target = step > 0 ? 0 : count - 1;
    if (current >= 0) {
        target = ((current + step) % count + count) % count;
    }
    // The only row wraps to itself: the key saves the draft, as on the last row.
    if (rowIds_.at(target) == editingTaskId_) {
        save();
        return;
    }
    moveTo(rowIds_.at(target));
}

void DailyNotesStore::moveTo(const QString &taskId) {
    if (editingTaskId_ == taskId || saving_ || !hasTime(taskId)) {
        return;
    }
    if (editingTaskId_.isEmpty() || !edited()) {
        // After midnight the rows are the new day's, so the unchanged draft ends without a next one.
        if (!editingTaskId_.isEmpty() && date_ != today()) {
            discard();
            return;
        }
        beginDraft(taskId);
        return;
    }
    saveThen(taskId, false);
}

void DailyNotesStore::save() {
    saveThen({}, false);
}

void DailyNotesStore::saveAndCopy() {
    saveThen({}, true);
}

void DailyNotesStore::saveThen(const QString &nextTaskId, bool copy) {
    if (editingTaskId_.isEmpty() || saving_) {
        return;
    }
    if (draftLength() > DailyNoteText::maximumLength) {
        saveError_ = tr("A note can have at most %1 characters.").arg(grouped(DailyNoteText::maximumLength));
        // The length message replaces an unconfirmed save's message, so typing clears it again.
        uncertain_ = false;
        emit draftChanged();
        return;
    }
    // An unchanged draft copies the note shown, which is blank while the notes are unread.
    if (copy && !edited() && hintUnreadNotes()) {
        return;
    }
    nextTaskId_ = nextTaskId;
    copyAfterSave_ = copy;
    if (!edited()) {
        afterSave();
        return;
    }
    saving_ = true;
    conflict_ = false;
    uncertain_ = false;
    draftReload_.reset();
    saveError_.clear();
    emit draftChanged();
    const int generation = generation_;
    QPointer<DailyNotesStore> self(this);
    sentText_ = DailyNoteText::normalized(draft_);
    gateway_->saveDailyNote(editingTaskId_, date(), reviewedText_, sentText_, clock_->now(),
                            [self, generation](const BridgeReply &reply) {
        if (self) {
            self->finishSave(generation, reply);
        }
    });
}

void DailyNotesStore::finishSave(int generation, const BridgeReply &reply) {
    if (generation != generation_) {
        return;
    }
    takeSaveReply(reply);
    emit saveFinished();
}

void DailyNotesStore::takeSaveReply(const BridgeReply &reply) {
    saving_ = false;
    if (!reply.ok) {
        nextTaskId_.clear();
        copyAfterSave_ = false;
        if (reply.kind == QStringLiteral("note_changed")) {
            conflict_ = true;
            emit draftChanged();
            // The row shows the stored note once the draft is discarded; the draft keeps its
            // expected text until the user asks for the stored one.
            reload();
            return;
        }
        uncertain_ = reply.uncertain;
        saveError_ =
            reply.userMessage(tr("The note may have been saved. Reload to see what was stored; your text stays."));
        emit draftChanged();
        return;
    }
    const QJsonObject note = reply.data.toObject();
    if (note.value(QStringLiteral("date")).toString() == date()) {
        const QString taskId = note.value(QStringLiteral("taskId")).toString();
        const QJsonValue text = note.value(QStringLiteral("text"));
        if (text.isString()) {
            notes_.insert(taskId, text.toString());
        } else {
            notes_.remove(taskId);
        }
        emit notesChanged();
        refreshRows();
    }
    afterSave();
}

void DailyNotesStore::afterSave() {
    const QString taskId = editingTaskId_;
    // After midnight the rows are the new day's, so the next draft doesn't start.
    const QString next = date_ == today() ? nextTaskId_ : QString();
    const bool copy = copyAfterSave_;
    endDraft();
    if (copy) {
        copyRowNow(taskId);
    }
    // A next row that lost its time takes no draft, so the dialog closes as after a plain save.
    if (next.isEmpty() || !edit(next)) {
        emit saved();
    }
    // Shows what the core kept, and moves to a new day that began while the draft was open.
    reload();
}

void DailyNotesStore::discard() {
    if (saving_ || editingTaskId_.isEmpty()) {
        return;
    }
    endDraft();
    if (date_ != today()) {
        reload();
    }
}

void DailyNotesStore::leave() {
    if (editingTaskId_.isEmpty() || saving_) {
        return;
    }
    if (edited()) {
        save();
        return;
    }
    discard();
}

void DailyNotesStore::reloadAfterConflict() {
    if (editingTaskId_.isEmpty()) {
        return;
    }
    draftReload_ = DraftReload{editingTaskId_, draft_};
    reload();
}

bool DailyNotesStore::hintUnreadNotes() {
    if (known_) {
        return false;
    }
    showMessage(tr("The notes aren't read yet, so a copy would leave them out. Try again once they show."), true);
    return true;
}

void DailyNotesStore::copyDay() {
    takeTotals();
    if (rowIds_.isEmpty() || hintUnreadNotes()) {
        return;
    }
    const QList<Row> rows = rowsNow();
    if (rows.isEmpty()) {
        return;
    }
    QList<DailyNoteCopy::Row> copied;
    int missing = 0;
    for (const Row &row : rows) {
        copied.append({row.name, row.seconds, row.note});
        missing += row.note.isEmpty() ? 1 : 0;
    }
    clipboard_(DailyNoteCopy::rows(copied));
    QString text = rows.size() == 1 ? tr("Copied 1 row") : tr("Copied %1 rows").arg(rows.size());
    if (missing > 0) {
        text += tr(", %1 without a note").arg(missing);
    }
    showMessage(text + tr(". Paste into a spreadsheet with a cell selected."), false);
}

bool DailyNotesStore::copyRow(const QString &taskId) {
    takeTotals();
    if (hasTime(taskId) && hintUnreadNotes()) {
        return false;
    }
    return copyRowNow(taskId);
}

bool DailyNotesStore::copyRowNow(const QString &taskId) {
    takeTotals();
    const std::optional<Row> row = rowFor(taskId);
    if (!row) {
        hintNoTime();
        return false;
    }
    clipboard_(DailyNoteCopy::row({row->name, row->seconds, row->note}));
    showMessage(tr("Copied %1.").arg(row->name), false);
    return true;
}

void DailyNotesStore::hintNoTime() {
    showMessage(tr("Only tasks with time today take a note."), true);
}

void DailyNotesStore::hintWhyNoEdit() {
    if (saving_) {
        showMessage(tr("Wait until the note is saved."), true);
    } else {
        hintNoTime();
    }
}

void DailyNotesStore::showMessage(const QString &text, bool hint) {
    message_ = text;
    messageIsHint_ = hint;
    messageTimer_.start();
    emit messageChanged();
}

void DailyNotesStore::clearMessage() {
    if (message_.isEmpty()) {
        return;
    }
    message_.clear();
    messageTimer_.stop();
    emit messageChanged();
}
