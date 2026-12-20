#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Aggregated cache and per-song source override state for one track.
@interface TLSongCacheEntry : NSObject

@property (nonatomic, copy) NSString *songKey;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@property (nonatomic, assign) double duration;
@property (nonatomic, assign) NSTimeInterval fetchedAt;
@property (nonatomic, assign) NSUInteger lineCount;
@property (nonatomic, assign) NSUInteger translatedLineCount;
@property (nonatomic, assign) unsigned long long totalBytes;
@property (nonatomic, assign) NSUInteger fileCount;
@property (nonatomic, copy) NSString *cachedProvider;
@property (nonatomic, copy) NSString *cachedTTMLProvider;
@property (nonatomic, assign) BOOL hasTTMLCache;
@property (nonatomic, assign) BOOL hasNoTTMLMarker;
@property (nonatomic, assign) BOOL hasNoTranslationMarker;
@property (nonatomic, assign) BOOL hasOfficialTranslation;
@property (nonatomic, copy, nullable) NSString *overrideSource;
@property (nonatomic, copy, nullable) NSString *ttmlOverrideSource;
@property (nonatomic, copy) NSArray<NSString *> *filePaths;

@end

/// Scans, filters, and clears per-song translation/TTML caches and persists
/// per-song translation source overrides shared between Settings and Music.
@interface TLSongCacheManager : NSObject

/// Strips trailing/non-leading member or CV bracketed credit lists from an
/// artist name (e.g. "桜高軽音部 [平沢唯...(CV:...)]" -> "桜高軽音部"),
/// while preserving leading-bracket artist names such as "[Alexandros]" or
/// "(G)I-DLE".
+ (NSString *)stripArtistBrackets:(nullable NSString *)artist;

/// Splits a multi-artist credit string (after bracket stripping) into
/// individual artist names using common separators (/, &, ,, 、, feat., ×).
+ (NSArray<NSString *> *)splitArtists:(nullable NSString *)artist;

/// Returns the preferred concise artist token for search queries: strips
/// bracketed credits and, when the remaining string lists many artists or is
/// overly long, falls back to the primary (first) artist.
+ (NSString *)primarySearchArtist:(nullable NSString *)artist;

/// Saves manually chosen translation lines (each item: @{@"t", @"o", @"tr"})
/// for a song without touching or deleting any cached TTML files or
/// noWordTimedTTML markers. Clears old translation / match / no-translation
/// files for that song and posts TLTrackCacheUpdatedNotification.
+ (BOOL)saveManualTranslationLines:(NSArray<NSDictionary *> *)lines
                         forArtist:(nullable NSString *)artist
                             title:(nullable NSString *)title
                          duration:(double)duration
                          provider:(NSString *)provider
                     candidateInfo:(nullable NSDictionary *)candidateInfo;

+ (nullable NSString *)songIdentityKeyForArtist:(nullable NSString *)artist
                                          title:(nullable NSString *)title;

/// Parses AMLyrics's mutated trackArtistName ("<Title> — <Artist>") back into
/// the original song title and artist name.
+ (BOOL)parseAMLyricsArtist:(nullable NSString *)rawArtist
                   outTitle:(NSString * _Nullable * _Nullable)outTitle
                  outArtist:(NSString * _Nullable * _Nullable)outArtist;

/// Matches the currently playing track against cached entries, handling both
/// normal MediaRemote metadata and AMLyrics-mutated title/artist fields.
+ (nullable TLSongCacheEntry *)matchingNowPlayingEntryInSongs:(NSArray<TLSongCacheEntry *> *)songs
                                               nowPlayingInfo:(nullable NSDictionary *)nowPlayingInfo
                                           publishedSnapshot:(nullable NSDictionary *)publishedSnapshot;

+ (NSString *)displayNameForSource:(nullable NSString *)source;
+ (NSString *)displayNameForTTMLSource:(nullable NSString *)source;

+ (NSArray<TLSongCacheEntry *> *)loadAllCachedSongs;

+ (NSUInteger)cachedSongCount;

+ (nullable NSString *)translationSourceOverrideForArtist:(nullable NSString *)artist
                                                    title:(nullable NSString *)title;

+ (nullable NSString *)ttmlSourceOverrideForArtist:(nullable NSString *)artist
                                             title:(nullable NSString *)title;

+ (void)invalidateOverrideMemoryCache;

+ (BOOL)setTranslationSourceOverride:(nullable NSString *)source
                           forArtist:(nullable NSString *)artist
                               title:(nullable NSString *)title
                            duration:(double)duration;

+ (BOOL)setTTMLSourceOverride:(nullable NSString *)source
                    forArtist:(nullable NSString *)artist
                        title:(nullable NSString *)title
                     duration:(double)duration;

+ (NSUInteger)clearCacheForArtist:(nullable NSString *)artist
                            title:(nullable NSString *)title
                        filePaths:(nullable NSArray<NSString *> *)knownPaths;

/// When rawArtist begins with the exact "<title> — " prefix (U+2014 EM DASH)
/// written by AMLyrics, returns the trailing artist portion; otherwise nil.
/// Preserves any dashes inside title or artist.
+ (nullable NSString *)stripAMLyricsTitlePrefixFromArtist:(nullable NSString *)rawArtist
                                                   title:(nullable NSString *)title;

@end

NS_ASSUME_NONNULL_END
