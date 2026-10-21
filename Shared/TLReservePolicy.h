#ifndef TL_RESERVE_POLICY_H
#define TL_RESERVE_POLICY_H

#include <stdbool.h>

static inline bool TLShouldReserveIntro(bool hasIntroTime,
                                        bool dotsVisible,
                                        bool laterSelected,
                                        bool firstSelected,
                                        bool sawIntroOrFirstLine) {
    if (!hasIntroTime) return false;
    if (dotsVisible) return true;
    if (laterSelected) return false;
    if (firstSelected) return true;
    return !sawIntroOrFirstLine;
}

typedef enum {
    TLInterludeIdle,
    TLInterludeWaiting,
    TLInterludeReserved,
    TLInterludeNative
} TLInterludePhase;

// Selection hands height ownership to Music immediately. In particular,
// leaving the target later must never schedule another manual contraction.
static inline TLInterludePhase TLNextInterludePhase(TLInterludePhase phase,
                                                     bool hasPair,
                                                     bool instrumentalSelected,
                                                     bool targetSelected,
                                                     bool settled) {
    if (!hasPair) return TLInterludeIdle;
    if (targetSelected) return TLInterludeNative;
    if (!instrumentalSelected) {
        return phase == TLInterludeNative ? TLInterludeNative : TLInterludeIdle;
    }
    // Re-entry after native ownership is a new visit, including a backward seek.
    if (phase == TLInterludeNative || phase == TLInterludeIdle)
        return TLInterludeWaiting;
    if (phase == TLInterludeWaiting && settled) return TLInterludeReserved;
    return phase;
}

// A seek away needs a native cleanup only if an earlier native refresh
// actually applied a reservation. Selection itself already owns layout:
// cancel even an unserved request, so it cannot resize the following lyric.
static inline bool TLInterludeLayoutRequired(TLInterludePhase phase,
                                              bool phaseChanged,
                                              bool pending,
                                              bool applied) {
    if (phase == TLInterludeNative) return false;
    if (phase == TLInterludeReserved) return pending || phaseChanged;
    return applied;
}

// A live renderer with an empty animator list cannot be waiting for an
// animation completion to release its gate. Unknown, paused and stopped
// animators are deliberately not treated as empty.
static inline bool TLCanClearStaleInterludeAnimation(bool seekCleanup,
                                                     bool animating,
                                                     bool ticksLive,
                                                     double quietSeconds,
                                                     bool animatorsKnown,
                                                     unsigned long animatorCount) {
    return seekCleanup && animating && ticksLive && quietSeconds >= 2.0 &&
           animatorsKnown && animatorCount == 0;
}

#endif
