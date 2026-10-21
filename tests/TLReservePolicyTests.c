#include <assert.h>
#include <stdio.h>
#include "../Shared/TLReservePolicy.h"

static void testInterludePlaybackAndSeeks(void) {
    TLInterludePhase phase = TLInterludeIdle;
    // Seeking to the predecessor cannot arm or alter an instrumental row.
    phase = TLNextInterludePhase(phase, false, false, false, false);
    assert(phase == TLInterludeIdle);
    phase = TLNextInterludePhase(phase, true, false, false, true);
    assert(phase == TLInterludeIdle);

    // Enter the break, allow the seek animation to settle, reserve once.
    phase = TLNextInterludePhase(phase, true, true, false, false);
    assert(phase == TLInterludeWaiting);
    phase = TLNextInterludePhase(phase, true, true, false, false);
    assert(phase == TLInterludeWaiting);
    phase = TLNextInterludePhase(phase, true, true, false, true);
    assert(phase == TLInterludeReserved);

    // A selection overlap during dots collapse must hand off immediately.
    // The second lyric starting must not restore the previous reserved height.
    phase = TLNextInterludePhase(phase, true, true, true, false);
    assert(phase == TLInterludeNative);
    phase = TLNextInterludePhase(phase, true, false, false, true);
    assert(phase == TLInterludeNative);

    // A backward seek re-enters waiting, never adds height mid-scroll.
    phase = TLNextInterludePhase(phase, true, true, false, true);
    assert(phase == TLInterludeWaiting);
    phase = TLNextInterludePhase(phase, true, true, false, false);
    assert(phase == TLInterludeWaiting);
    phase = TLNextInterludePhase(phase, true, true, false, true);
    assert(phase == TLInterludeReserved);

    // Seek away without ever selecting the target, then return.
    phase = TLNextInterludePhase(phase, true, false, false, false);
    assert(phase == TLInterludeIdle);
    phase = TLNextInterludePhase(phase, true, true, false, false);
    assert(phase == TLInterludeWaiting);
    phase = TLNextInterludePhase(phase, false, false, false, false);
    assert(phase == TLInterludeIdle);
    // Direct seek into the target gives Music ownership, with no reservation.
    phase = TLNextInterludePhase(phase, true, false, true, false);
    assert(phase == TLInterludeNative);
}

static void testNativeLayoutRequests(void) {
    // Entering a settled break requests one native measurement, not a
    // per-tick refresh. An unserved request survives a moving tick.
    assert(TLInterludeLayoutRequired(TLInterludeReserved, true, false, false));
    assert(TLInterludeLayoutRequired(TLInterludeReserved, false, true, false));
    assert(!TLInterludeLayoutRequired(TLInterludeReserved, false, false, true));
    // Seek out before measuring: cancel without a cleanup layout.
    assert(!TLInterludeLayoutRequired(TLInterludeIdle, true, true, false));
    // Seek out after measuring: clean up through native layout once settled.
    assert(TLInterludeLayoutRequired(TLInterludeIdle, true, false, true));
    assert(TLInterludeLayoutRequired(TLInterludeIdle, false, true, true));
    assert(!TLInterludeLayoutRequired(TLInterludeIdle, false, false, false));
    // A new instrumental pair may need to clean up the old reservation
    // while waiting to reserve its own target.
    assert(TLInterludeLayoutRequired(TLInterludeWaiting, true, false, true));
    assert(!TLInterludeLayoutRequired(TLInterludeWaiting, true, false, false));
    // First and second lyric selection cannot run a late queued refresh.
    for (int pending = 0; pending <= 1; pending++) {
        for (int applied = 0; applied <= 1; applied++) {
            assert(!TLInterludeLayoutRequired(TLInterludeNative, true, pending, applied));
            assert(!TLInterludeLayoutRequired(TLInterludeNative, false, pending, applied));
        }
    }
}

static void testStaleAnimationGate(void) {
    assert(TLCanClearStaleInterludeAnimation(true, true, true, 2.1, true, 0));
    // Natural playback and native handoff are outside the recovery scope.
    assert(!TLCanClearStaleInterludeAnimation(false, true, true, 25, true, 0));
    assert(!TLCanClearStaleInterludeAnimation(true, false, true, 25, true, 0));
    // Paused/stopped callbacks and unsettled seeks must not be forced onward.
    assert(!TLCanClearStaleInterludeAnimation(true, true, false, 25, true, 0));
    assert(!TLCanClearStaleInterludeAnimation(true, true, true, 1.99, true, 0));
    // Missing reflection must not masquerade as an empty animator array.
    assert(!TLCanClearStaleInterludeAnimation(true, true, true, 25, false, 0));
    // The gate can only be released AFTER a separately guarded cleanup has
    // positively emptied the list. Paused/active/stopped entries block cleanup.
    assert(!TLCanClearStaleInterludeAnimation(true, true, true, 25, true, 1));
    assert(!TLCanClearStaleInterludeAnimation(true, true, true, 25, true, 4));
}

int main(void) {
    testInterludePlaybackAndSeeks();
    testNativeLayoutRequests();
    testStaleAnimationGate();
    for (int phase = TLInterludeIdle; phase <= TLInterludeNative; phase++) {
        for (int instrumental = 0; instrumental <= 1; instrumental++) {
            for (int settled = 0; settled <= 1; settled++) {
                assert(TLNextInterludePhase(phase, false, instrumental,
                                            false, settled) == TLInterludeIdle);
                // Selection always wins, even if dots still report selected.
                assert(TLNextInterludePhase(phase, true, instrumental,
                                            true, settled) == TLInterludeNative);
                // The second lyric never starts a new artificial reservation.
                assert(TLNextInterludePhase(TLInterludeNative, true, false,
                                            false, settled) == TLInterludeNative);
            }
        }
    }
    assert(TLShouldReserveIntro(true, true, true, false, false));
    assert(TLShouldReserveIntro(true, true, true, false, true));
    assert(!TLShouldReserveIntro(true, false, true, false, true));
    assert(TLShouldReserveIntro(true, false, false, true, true));
    assert(!TLShouldReserveIntro(false, true, false, false, false));
    puts("PASS: intro policy; interlude playback, handoff, seek, native layout and stale animation gate");
    return 0;
}
