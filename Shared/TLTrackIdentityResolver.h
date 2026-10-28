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

/// A searched catalog ID, not a claim about the currently playing store ID.
/// Requires exact title, close duration and matching artist or exact album.
/// Ambiguous recordings are rejected. Must be called off the main thread.
+ (nullable NSDictionary<NSString *, id> *)catalogIdentityForArtist:(nullable NSString *)artist
                                                           title:(NSString *)title
                                                           album:(nullable NSString *)album
                                                        duration:(double)duration
                                                         timeout:(NSTimeInterval)timeout;

@end

NS_ASSUME_NONNULL_END
