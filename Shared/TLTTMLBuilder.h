#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Rebuilds low-quality Apple Music TTML from NetEase YRC or QQ QRC lyrics.
///
/// The feature is informed by the TTML conversion stage in the AMPP lyrics
/// lineage. This Objective-C implementation and its validation rules are local.
///
/// The builder never edits the existing translation-injection path. It only
/// returns a replacement TTML string; callers keep the original TTML when the
/// result is nil. Provider lookups are synchronous and must run off the main
/// thread.
@interface TLTTMLBuilder : NSObject

+ (void)beginPlaybackMetadata:(NSDictionary *)metadata;
+ (void)recordTranslationProvider:(nullable NSString *)provider state:(NSString *)state;
+ (NSDictionary *)currentReplacementInfo;
+ (NSDictionary *)ttmlDiagnosticsForMetadata:(NSDictionary *)metadata;

/// YES when the TTML has no word-level timing, has no timing at all, or has
/// untimed paragraphs. This is intentionally conservative: word-timed Apple
/// lyrics are never considered low quality in this version.
+ (BOOL)isLowQualityTTML:(NSString *)ttml;

/// Best available duration from the final timed lyric line, or 0 when absent.
+ (double)durationHintFromTTML:(NSString *)ttml;

/// Returns a replacement TTML for `ttml`, or nil when:
/// - `ttml` is already word-timed (unless Apple is preferred and its official
///   Chinese translation is missing),
/// - no provider lyrics could be matched,
/// - the provider only has line timing while Apple already has line timing,
/// - or building/validation fails.
///
/// The returned TTML contains `<p begin end itunes:key>` paragraphs and
/// word-level `<span begin end>` elements when the provider supplies YRC/QRC.
+ (nullable NSString *)replacementTTMLForTTML:(NSString *)ttml
                                       artist:(nullable NSString *)artist
                                        title:(nullable NSString *)title
                                        album:(nullable NSString *)album
                                     duration:(double)duration;

/// Provider used by the most recent successful TTML build/cache hit in Music.
+ (nullable NSString *)lastWordTimingProvider;
+ (void)clearLastWordTimingProvider;
+ (void)recordNativeTTMLIfWordTimed:(NSString *)ttml;
+ (void)recordOriginalTTML:(NSString *)ttml;
+ (void)recordFinalTTML:(NSString *)ttml;
+ (NSDictionary *)ttmlDiagnostics;

+ (nullable NSString *)replacementTTMLForTTML:(NSString *)ttml
                                        artist:(nullable NSString *)artist
                                         title:(nullable NSString *)title
                                         album:(nullable NSString *)album
                                 appleMusicID:(nullable NSString *)appleMusicID
                                      duration:(double)duration;

/// Warms the replacement TTML memory/disk cache in the background without
/// modifying active-playback diagnostics or thread-local builder state.
+ (void)prefetchReplacementForTTML:(NSString *)ttml
                            artist:(nullable NSString *)artist
                             title:(nullable NSString *)title
                             album:(nullable NSString *)album
                      appleMusicID:(nullable NSString *)appleMusicID
                          duration:(double)duration;

/// Evicts all in-memory replacement TTML caches and active flight entries.
+ (void)clearMemoryCache;

@end

NS_ASSUME_NONNULL_END
