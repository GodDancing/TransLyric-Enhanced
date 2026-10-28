#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface TLAppleMusicIdentity : NSObject
+ (nullable NSString *)catalogIDFromValue:(nullable id)value;
+ (nullable NSString *)catalogIDFromSong:(nullable id)song;
+ (nullable NSString *)catalogIDFromNowPlayingInfo:(nullable NSDictionary *)info;
@end

NS_ASSUME_NONNULL_END
