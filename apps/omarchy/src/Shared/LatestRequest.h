#pragma once

#include <functional>
#include <memory>
#include <utility>

// One slot for a read whose answer only matters while it is the latest one. A store keeps
// one instance per kind of read, for example its history page or its preview. start()
// hands out the ticket that a gateway read needs, and the ticket runs the store's
// callback once, and only while no newer start() or reset() replaced it and the instance
// still exists. A gateway read takes nothing but a ticket, so a store can't read without
// this check. Everything runs on the GUI thread.
template <typename Reply> class LatestRequest {
    struct State {
        bool pending = false;
    };

public:
    using Callback = std::function<void(const Reply &)>;

    LatestRequest() = default;
    // A copy would share the slot, so a request in one would drop the other's answers.
    LatestRequest(const LatestRequest &) = delete;
    LatestRequest &operator=(const LatestRequest &) = delete;

    // The right to answer one request. Only LatestRequest::start() creates one.
    class Ticket {
    public:
        // Runs the callback if the request is still the latest one and unanswered. A named
        // method instead of operator() keeps a ticket from passing for a write's callback.
        void answer(const Reply &reply) const {
            const std::shared_ptr<State> state = state_.lock();
            if (!state || !state->pending) {
                return;
            }
            state->pending = false;
            onReply_(reply);
        }

    private:
        friend class LatestRequest;
        Ticket(std::weak_ptr<State> state, Callback onReply) : state_(std::move(state)), onReply_(std::move(onReply)) {}

        std::weak_ptr<State> state_;
        Callback onReply_;
    };

    // Replaces the previous request, whose answer is then dropped.
    Ticket start(Callback onReply) {
        // A new state expires every older ticket.
        state_ = std::make_shared<State>(State{true});
        return Ticket(state_, std::move(onReply));
    }

    // Drops the answer of the request that is on its way, if any.
    void reset() { state_ = std::make_shared<State>(); }

    // Whether the latest request hasn't been answered or reset yet.
    bool pending() const { return state_->pending; }

private:
    std::shared_ptr<State> state_ = std::make_shared<State>();
};
