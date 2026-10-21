#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface TLLogStore : NSObject

+ (instancetype)shared;

/// Appends one entry. `body` is optional (used for the full TTML text).
- (void)appendEvent:(NSString *)event body:(nullable NSString *)body;

- (void)clear;

/// Rendered snapshot of the ring buffer, newest entries last.
- (NSString *)snapshot;

/// Writes the snapshot (with a header) to the first writable log path.
- (nullable NSString *)writeSnapshotToFileWithError:(NSError **)error;

/// Short one-line description of the most recent hook invocation.
@property (nonatomic, copy, nullable) NSString *lastHookSummary;

@end

NS_ASSUME_NONNULL_END
