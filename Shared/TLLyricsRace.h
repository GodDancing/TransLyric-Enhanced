#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// One operation per song. Completed results and failures are synchronized;
/// a slow provider may improve the cache after a caller stops waiting.
@interface TLLyricsRace : NSObject
- (instancetype)initWithProviders:(NSArray<NSString *> *)providers;
- (void)finishProvider:(NSString *)provider result:(nullable NSDictionary *)result;
- (nullable NSDictionary *)waitForResult:(NSTimeInterval)timeout grace:(NSTimeInterval)grace;
- (nullable NSDictionary *)bestResult;
- (BOOL)isFinished;
- (NSDictionary<NSString *, NSString *> *)providerStates;
@end
NS_ASSUME_NONNULL_END
