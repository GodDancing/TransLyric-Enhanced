#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Resolves Apple Music's localized metadata to a provider-facing track
/// identity using the Japanese iTunes catalog. Must only be called off-main.
@interface TLTrackIdentityResolver : NSObject

+ (nullable NSDictionary<NSString *, id> *)identityForArtist:(nullable NSString *)artist
                                                       title:(nullable NSString *)title
                                                       album:(nullable NSString *)album
                                                    duration:(double)duration
                                                     timeout:(NSTimeInterval)timeout;

+ (nullable NSDictionary<NSString *, id> *)identityForAppleMusicID:(NSString *)appleMusicID
                                                            timeout:(NSTimeInterval)timeout;

@end

NS_ASSUME_NONNULL_END
