#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Fetches simplified-Chinese lyric translations for the current song.
///
/// The provider strategy is modeled after the AMPP-Lyrics lineage: NetEase
/// `tlyric` first, QQ `trans` as the fallback. The scoring core is an adapted
/// port from AMPP-Lyrics; network, parsing and cache code is local. Every
/// lookup is asynchronous and never blocks the caller; a cache miss leaves the
/// original lyrics untouched and a later lyrics refresh can pick up the result.
@interface TLTranslator : NSObject

+ (void)registerReferenceTTML:(NSString *)ttml artist:(nullable NSString *)artist
                       title:(nullable NSString *)title;

/// Starts a background lookup when nothing is cached. Safe to call on every
/// hook invocation; duplicate work is coalesced per song.
+ (void)prefetchForArtist:(nullable NSString *)artist
                    title:(nullable NSString *)title
                 duration:(double)duration;

+ (void)prefetchForArtist:(nullable NSString *)artist
                    title:(nullable NSString *)title
                    album:(nullable NSString *)album
                 duration:(double)duration
               completion:(nullable void (^)(BOOL ready))completion;

+ (void)prefetchForArtist:(nullable NSString *)artist
                    title:(nullable NSString *)title
                    album:(nullable NSString *)album
             appleMusicID:(nullable NSString *)appleMusicID
                 duration:(double)duration
               completion:(nullable void (^)(BOOL ready))completion;

/// Same as above, but calls `completion` on the main queue once the lookup
/// finishes. `ready` is YES when translated lines are available (memory or
/// disk). Multiple callers for the same song share one request.
+ (void)prefetchForArtist:(nullable NSString *)artist
                    title:(nullable NSString *)title
                 duration:(double)duration
               completion:(nullable void (^)(BOOL ready))completion;

/// Returns an array aligned 1:1 with `times` (seconds). Each element is an
/// NSString translation or NSNull when that line has none. Returns nil when
/// no cached translation exists for the song.
+ (nullable NSArray *)translationsForLineTimes:(NSArray<NSNumber *> *)times
                                        artist:(nullable NSString *)artist
                                         title:(nullable NSString *)title
                                      duration:(double)duration;

/// Looks up one original lyric line for the non-streaming UILabel path.
/// Returns nil when no cached translation matches the line.
+ (nullable NSString *)translationForOriginalLine:(NSString *)line
                                           artist:(nullable NSString *)artist
                                            title:(nullable NSString *)title
                                         duration:(double)duration;

/// YES when parsed lyric lines are already cached in memory or on disk.
+ (BOOL)hasCachedTranslationForArtist:(nullable NSString *)artist
                                title:(nullable NSString *)title
                             duration:(double)duration;

/// YES when a recent lookup for the current translation source confirmed that
/// no usable translation exists for this song (memory or disk negative cache).
+ (BOOL)hasNegativeCacheForArtist:(nullable NSString *)artist
                            title:(nullable NSString *)title
                         duration:(double)duration;

/// Evicts all in-memory translation, reference TTML, and diagnostic caches.
+ (void)clearMemoryCache;

/// Read-only status used by the in-app diagnostics page. The returned
/// dictionary contains `cached`, `source`, and `state` (`ready`, `cached`,
/// `pending`, or `missing`). `cached` means the translation exists but its
/// historical provider candidate details were not recorded.
+ (NSDictionary<NSString *, id> *)diagnosticForArtist:(nullable NSString *)artist
                                                title:(nullable NSString *)title
                                             duration:(double)duration;

@end

NS_ASSUME_NONNULL_END
