#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NSDictionary<NSString *, id> TLAlbumTrack;

/// Resolves localized provider releases without blocking lyric rendering.
/// Only completed results are exposed to synchronous lyric paths.
@interface TLAlbumResolver : NSObject

/// Publishes an Apple album identity and starts one background resolution for
/// the album fingerprint. Calling this repeatedly is cheap and coalesced.
+ (void)submitArtist:(nullable NSString *)artist
               album:(nullable NSString *)album
              tracks:(NSArray<NSDictionary *> *)tracks
               index:(NSInteger)index;

/// Returns the completed provider track for the current Apple track, or nil
/// when the album has not resolved yet or resolution failed.
+ (nullable TLAlbumTrack *)completedTrackForArtist:(nullable NSString *)artist
                                             album:(nullable NSString *)album
                                            tracks:(NSArray<NSDictionary *> *)tracks
                                             index:(NSInteger)index
                                          provider:(NSString *)provider;

/// Convenience lookup for lyric paths after a song identity was submitted.
+ (nullable TLAlbumTrack *)completedTrackForArtist:(nullable NSString *)artist
                                             title:(nullable NSString *)title
                                          duration:(double)duration
                                          provider:(NSString *)provider;

@end

NS_ASSUME_NONNULL_END
