#pragma once
#include <atomic>

// The device has one serial render callback. A project switch may claim
// the interval between blocks. Neither side waits or retries here.
class RenderAccess {
    static_assert(std::atomic<bool>::is_always_lock_free);
    std::atomic<bool> busy{false};
public:
    class Claim {
        RenderAccess &access;
        bool acquired;
    public:
        explicit Claim(RenderAccess &gate) : access(gate),
            acquired(!gate.busy.exchange(true, std::memory_order_acquire)) {}
        Claim(const Claim &) = delete;
        Claim &operator=(const Claim &) = delete;
        ~Claim() { release(); }
        void release() {
            if(!acquired) return;
            acquired=false;
            access.busy.store(false, std::memory_order_release);
        }
        explicit operator bool() const { return acquired; }
    };
};
