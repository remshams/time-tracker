#include <QTest>
#include <memory>
#include <optional>

#include "Shared/LatestRequest.h"
#include "TestRegistry.h"

namespace {
using Slot = LatestRequest<int>;
} // namespace

class LatestRequestTests : public QObject {
    Q_OBJECT
private slots:
    void theLatestRequestIsAnswered() {
        Slot slot;
        int answer = 0;
        const Slot::Ticket ticket = slot.start([&](int reply) { answer = reply; });
        QVERIFY(slot.pending());
        ticket.answer(7);
        QCOMPARE(answer, 7);
        QVERIFY(!slot.pending());
    }

    void aNewerRequestDropsTheOlderAnswer() {
        Slot slot;
        QList<int> answers;
        const Slot::Ticket older = slot.start([&](int reply) { answers.append(reply); });
        const Slot::Ticket newer = slot.start([&](int reply) { answers.append(reply); });
        older.answer(1);
        // The newer request is still on its way.
        QVERIFY(slot.pending());
        newer.answer(2);
        older.answer(3);
        QCOMPARE(answers, QList<int>({2}));
        QVERIFY(!slot.pending());
    }

    void resetDropsTheAnswerOnItsWay() {
        Slot slot;
        bool answered = false;
        const Slot::Ticket ticket = slot.start([&](int) { answered = true; });
        slot.reset();
        QVERIFY(!slot.pending());
        ticket.answer(1);
        QVERIFY(!answered);
    }

    void anAnswerAfterTheSlotIsGoneIsDropped() {
        auto slot = std::make_unique<Slot>();
        bool answered = false;
        const Slot::Ticket ticket = slot->start([&](int) { answered = true; });
        slot.reset();
        ticket.answer(1);
        QVERIFY(!answered);
    }

    void aTicketAnswersOnce() {
        Slot slot;
        int answers = 0;
        const Slot::Ticket ticket = slot.start([&](int) { ++answers; });
        ticket.answer(1);
        ticket.answer(2);
        QCOMPARE(answers, 1);
    }

    void aCallbackCanStartTheNextRequest() {
        Slot slot;
        QList<int> answers;
        std::optional<Slot::Ticket> next;
        const Slot::Ticket first = slot.start([&](int reply) {
            answers.append(reply);
            next = slot.start([&](int again) { answers.append(again); });
        });
        first.answer(1);
        QVERIFY(slot.pending());
        next->answer(2);
        QCOMPARE(answers, QList<int>({1, 2}));
        QVERIFY(!slot.pending());
    }

    void slotsDontReplaceEachOther() {
        Slot first;
        Slot second;
        QList<int> answers;
        const Slot::Ticket one = first.start([&](int reply) { answers.append(reply); });
        const Slot::Ticket two = second.start([&](int reply) { answers.append(reply); });
        one.answer(1);
        two.answer(2);
        QCOMPARE(answers, QList<int>({1, 2}));
    }
};

REGISTER_TEST(LatestRequestTests)
#include "LatestRequestTests.moc"
