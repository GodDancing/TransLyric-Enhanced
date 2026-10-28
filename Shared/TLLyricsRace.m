#import "TLLyricsRace.h"
#include <time.h>

static double TLRaceNow(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

@implementation TLLyricsRace {
    NSCondition *_condition;
    NSArray<NSString *> *_order;
    NSMutableSet<NSString *> *_pending;
    NSMutableDictionary<NSString *, NSDictionary *> *_results;
    double _firstResultAt;
}
- (instancetype)initWithProviders:(NSArray<NSString *> *)providers {
    if ((self = [super init])) {
        _condition = [NSCondition new];
        _order = [providers copy];
        _pending = [NSMutableSet setWithArray:providers];
        _results = [NSMutableDictionary dictionary];
    }
    return self;
}
- (NSDictionary *)bestLocked {
    for (NSString *provider in _order) if (_results[provider]) return _results[provider];
    return nil;
}
- (void)finishProvider:(NSString *)provider result:(NSDictionary *)result {
    [_condition lock];
    if ([_pending containsObject:provider]) {
        if (result) {
            _results[provider] = [result copy];
            if (!_firstResultAt) _firstResultAt = TLRaceNow();
        }
        [_pending removeObject:provider];
        [_condition broadcast];
    }
    [_condition unlock];
}
- (NSDictionary *)waitForResult:(NSTimeInterval)timeout grace:(NSTimeInterval)grace {
    double deadline = TLRaceNow() + MAX(0, timeout);
    [_condition lock];
    while (_pending.count) {
        NSDictionary *best = [self bestLocked];
        BOOL higherPending = NO;
        if (best) {
            for (NSString *provider in _order) {
                if (_results[provider]) break;
                if ([_pending containsObject:provider]) higherPending = YES;
            }
            if (!higherPending || TLRaceNow() >= _firstResultAt + grace) break;
        }
        double end = best ? MIN(deadline, _firstResultAt + grace) : deadline;
        double remaining = end - TLRaceNow();
        if (remaining <= 0) break;
        [_condition waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:remaining]];
    }
    NSDictionary *result = [self bestLocked];
    [_condition unlock];
    return result;
}
- (NSDictionary *)bestResult {
    [_condition lock];
    NSDictionary *result = [self bestLocked];
    [_condition unlock];
    return result;
}
- (BOOL)isFinished {
    [_condition lock];
    BOOL finished = _pending.count == 0;
    [_condition unlock];
    return finished;
}
- (NSDictionary<NSString *, NSString *> *)providerStates {
    [_condition lock];
    NSMutableDictionary *states = [NSMutableDictionary dictionary];
    for (NSString *provider in _order) states[provider] = [_pending containsObject:provider]
        ? @"pending" : (_results[provider] ? @"usable" : @"unavailable");
    [_condition unlock];
    return states;
}
@end
