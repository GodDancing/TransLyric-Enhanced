#import "TLTranslationEvidence.h"
#import "TLTTML.h"
#import "TLTranslator.h"
#import "TLConstants.h"
#import "TLLogStore.h"
#import "TLQRC.h"
#import "TLAlbumResolver.h"
#import "TLTrackIdentityResolver.h"
#import "TLSongCacheManager.h"
#import "TLQQSession.h"

#import <CommonCrypto/CommonDigest.h>
#import <CoreFoundation/CoreFoundation.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

// Matching score formulas and thresholds in this file are adapted from
// tcrrry/AMPP-Lyrics (GPL-3.0). See THIRD_PARTY_NOTICES.md.

// MARK: - Model

@interface TLTLyricLine : NSObject
@property (nonatomic, assign) double time;
@property (nonatomic, copy) NSString *original;
@property (nonatomic, copy) NSString *translated;
/// Lazily computed TLNormalize(original); the label path looks up lines on
/// every layout pass and must not re-normalize the whole song each time.
@property (nonatomic, copy) NSString *normalizedOriginal;
@end

@implementation TLTLyricLine
@end

// MARK: - State

static NSMutableDictionary<NSString *, NSArray<TLTLyricLine *> *> *TLMemoryCache;
/// Duration-independent index: a song fetched with duration 0 can still be
/// reused when a later caller supplies the real duration, and vice versa.
static NSMutableDictionary<NSString *, NSArray<TLTLyricLine *> *> *TLDurationlessCache;
static NSMutableDictionary<NSString *, NSString *> *TLNegativeMemoryCache;
static NSMutableSet<NSString *> *TLInFlight;
static NSMutableDictionary<NSString *, NSMutableArray *> *TLCompletionBlocks;
static NSObject *TLStateLock;
static dispatch_queue_t TLWorkQueue;
static NSMutableDictionary<NSString *, NSArray *> *TLReferenceLyrics;

/// Memoizes translationForOriginalLine: (line text -> translation). The label
/// path calls it for every line on every layout pass; without this the
/// similarity fallback re-normalizes the entire song each time.
static NSMutableDictionary<NSString *, id> *TLQueryMemo;
static NSLock *TLQueryMemoLock;
static uint64_t TLTranslationGeneration;
static NSMutableDictionary<NSString *, NSDictionary *> *TLMatchDiagnostics;
static NSLock *TLMatchDiagnosticsLock;

static NSString *TLNormalize(NSString *value);
static NSString *TLTitleIdentityKey(NSString *value);

static NSString * const kTLTranslationCacheVersion = @"v5-artist-title-guard";
static const NSTimeInterval kTLNegativeCacheTTL = 7.0 * 24.0 * 3600.0;

static NSURLSession *TLSharedSession(void) {
    static NSURLSession *session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 8.0;
        configuration.timeoutIntervalForResource = 12.0;
        configuration.HTTPMaximumConnectionsPerHost = 10;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

static void TLEnsureInitialized(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLMemoryCache = [NSMutableDictionary dictionary];
        TLReferenceLyrics = [NSMutableDictionary dictionary];
        TLDurationlessCache = [NSMutableDictionary dictionary];
        TLNegativeMemoryCache = [NSMutableDictionary dictionary];
        TLInFlight = [NSMutableSet set];
        TLCompletionBlocks = [NSMutableDictionary dictionary];
        TLStateLock = [[NSObject alloc] init];
        TLWorkQueue = dispatch_queue_create("com.goddancing.translyric.translator",
                                            DISPATCH_QUEUE_CONCURRENT);
        TLQueryMemo = [NSMutableDictionary dictionary];
        TLQueryMemoLock = [[NSLock alloc] init];
        TLMatchDiagnostics = [NSMutableDictionary dictionary];
        TLMatchDiagnosticsLock = [[NSLock alloc] init];
    });
}

static NSString *TLMatchDiagnosticsKey(NSString *artist, NSString *title) {
    NSString *artistKey = TLNormalize(artist ?: @"");
    NSString *titleKey = TLTitleIdentityKey(title ?: @"");
    return artistKey.length > 0 && titleKey.length > 0
        ? [NSString stringWithFormat:@"%@|%@", artistKey, titleKey] : nil;
}

static NSString *TLReferenceKey(NSString *artist, NSString *title) {
    return TLMatchDiagnosticsKey(artist, title) ?: @"";
}

static NSString *TLMatchDiagnosticsDiskPath(NSString *key) {
    if (key.length == 0) return nil;
    NSData *data = [key dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    NSString *directory = [TLTranslationCacheDirectory() stringByAppendingPathComponent:@"matches"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    return [directory stringByAppendingPathComponent:[hex stringByAppendingPathExtension:@"json"]];
}

static void TLRecordMatchDiagnostics(NSString *artist, NSString *title,
                                     NSDictionary *match) {
    TLEnsureInitialized();
    NSString *key = TLMatchDiagnosticsKey(artist, title);
    if (key.length == 0 || match.count == 0) return;
    if ([match[@"state"] isEqual:@"matched"]) NSThread.currentThread.threadDictionary[@"TLTranslationMatchReceipt"] = match;
    [TLMatchDiagnosticsLock lock];
    if (TLMatchDiagnostics.count >= 64) [TLMatchDiagnostics removeAllObjects];
    TLMatchDiagnostics[key] = [match copy];
    [TLMatchDiagnosticsLock unlock];
    NSDictionary *record = @{@"artist": artist ?: @"", @"title": title ?: @"",
                             @"match": match, @"savedAt": @([[NSDate date] timeIntervalSince1970])};
    NSData *data = [NSJSONSerialization dataWithJSONObject:record options:0 error:NULL];
    if (data) [data writeToFile:TLMatchDiagnosticsDiskPath(key) options:NSDataWritingAtomic error:NULL];
}

static void TLInvalidateQueryMemo(void) {
    [TLQueryMemoLock lock];
    TLTranslationGeneration++;
    [TLQueryMemo removeAllObjects];
    [TLQueryMemoLock unlock];
}

static void TLTLog(NSString *format, ...) {
    if (!TLLoggingEnabled()) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[TransLyricEnhanced] translate %@", message);
    [[TLLogStore shared] appendEvent:[@"translate " stringByAppendingString:message] body:nil];
    TLAppendPreloadLog([@"translate " stringByAppendingString:message]);
}

static NSString *TLTranslationSourcePreference(void);

static NSString *TLEffectiveTranslationSource(NSString *artist, NSString *title) {
    NSString *overrideSource = [TLSongCacheManager translationSourceOverrideForArtist:artist title:title];
    if ([overrideSource isEqualToString:@"netease"] || [overrideSource isEqualToString:@"qq"]) {
        return overrideSource;
    }
    return TLTranslationSourcePreference();
}

// MARK: - String helpers

static NSString *TLString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

static NSDictionary *TLDictionary(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : @{};
}

static long long TLLongLong(id value) {
    if ([value respondsToSelector:@selector(longLongValue)]) {
        return [value longLongValue];
    }
    return 0;
}

static NSString *TLRegexReplace(NSString *input, NSString *pattern, NSString *template) {
    if (input.length == 0) {
        return input ?: @"";
    }
    NSRegularExpression *regex =
        [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:NULL];
    if (!regex) {
        return input;
    }
    return [regex stringByReplacingMatchesInString:input
                                           options:0
                                             range:NSMakeRange(0, input.length)
                                      withTemplate:template];
}

static BOOL TLMatches(NSString *input, NSString *pattern) {
    if (input.length == 0) {
        return NO;
    }
    return [input rangeOfString:pattern
                        options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location
        != NSNotFound;
}

static NSString *TLNFKC(NSString *value) {
    return [value precomposedStringWithCompatibilityMapping];
}

/// Keeps letters (Latin/CJK/Kana/Hangul) and numbers, drops punctuation and
/// whitespace. This is the identity used for titles and cache keys.
static NSString *TLStripNonAlnum(NSString *value) {
    NSMutableString *output = [NSMutableString stringWithCapacity:value.length];
    [value enumerateSubstringsInRange:NSMakeRange(0, value.length)
                              options:NSStringEnumerationByComposedCharacterSequences
                           usingBlock:^(NSString *substring, NSRange substringRange,
                                        NSRange enclosingRange, BOOL *stop) {
        if (substring.length == 0) {
            return;
        }
        unichar c = [substring characterAtIndex:0];
        if ([[NSCharacterSet alphanumericCharacterSet] characterIsMember:c]) {
            [output appendString:substring];
            return;
        }
        if ((c >= 0x3040 && c <= 0x30FF) ||   // Hiragana / Katakana
            (c >= 0x3400 && c <= 0x9FFF) ||   // CJK
            (c >= 0xAC00 && c <= 0xD7AF) ||   // Hangul
            (c >= 0xD800 && c <= 0xDFFF)) {   // surrogate pair (emoji/CJK ext)
            [output appendString:substring];
        }
    }];
    return output;
}

static NSString *TLNormalize(NSString *value) {
    if (value.length == 0) {
        return @"";
    }
    NSString *normalized = [TLNFKC(value) lowercaseString];
    // Version qualifiers are noise for identity comparisons.
    normalized = TLRegexReplace(normalized,
                                @"[（(\\[].*?(live|remaster|版|伴奏|纯音乐|翻唱).*?[）)\\]]",
                                @"");
    return TLStripNonAlnum(normalized);
}

static NSString *TLTitleIdentityKey(NSString *value) {
    NSString *key = TLNormalize(value);
    if (key.length > 0) {
        return key;
    }
    NSString *fallback = [TLNFKC(value) lowercaseString];
    return TLRegexReplace(fallback, @"\\s+", @"");
}

static NSString *TLLatinize(NSString *value) {
    if (value.length == 0) {
        return @"";
    }
    NSMutableString *mutable = [value mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL,
                      kCFStringTransformToLatin, false);
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL,
                      kCFStringTransformStripDiacritics, false);
    return mutable;
}

static NSString *TLLatinNormalized(NSString *value) {
    return TLNormalize(TLLatinize(value));
}

static NSUInteger TLEditDistance(NSString *first, NSString *second) {
    NSUInteger n = first.length;
    NSUInteger m = second.length;
    if (n == 0) {
        return m;
    }
    if (m == 0) {
        return n;
    }
    unichar *left = malloc(sizeof(unichar) * n);
    unichar *right = malloc(sizeof(unichar) * m);
    if (!left || !right) {
        free(left);
        free(right);
        return MAX(n, m);
    }
    [first getCharacters:left range:NSMakeRange(0, n)];
    [second getCharacters:right range:NSMakeRange(0, m)];

    NSUInteger *previous = malloc(sizeof(NSUInteger) * (m + 1));
    NSUInteger *current = malloc(sizeof(NSUInteger) * (m + 1));
    if (!previous || !current) {
        free(left);
        free(right);
        free(previous);
        free(current);
        return MAX(n, m);
    }
    for (NSUInteger j = 0; j <= m; j++) {
        previous[j] = j;
    }
    for (NSUInteger i = 0; i < n; i++) {
        current[0] = i + 1;
        for (NSUInteger j = 0; j < m; j++) {
            NSUInteger cost = (left[i] == right[j]) ? 0 : 1;
            NSUInteger deletion = current[j] + 1;
            NSUInteger insertion = previous[j + 1] + 1;
            NSUInteger substitution = previous[j] + cost;
            current[j + 1] = MIN(deletion, MIN(insertion, substitution));
        }
        NSUInteger *swap = previous;
        previous = current;
        current = swap;
    }
    NSUInteger distance = previous[m];
    free(left);
    free(right);
    free(previous);
    free(current);
    return distance;
}

static double TLLatinSimilarity(NSString *first, NSString *second) {
    NSString *left = TLLatinNormalized(first);
    NSString *right = TLLatinNormalized(second);
    if (left.length == 0 || right.length == 0) {
        return 0.0;
    }
    if ([left isEqualToString:right]) {
        return 1.0;
    }
    NSUInteger distance = TLEditDistance(left, right);
    return 1.0 - (double)distance / (double)MAX(left.length, right.length);
}

static double TLTextSimilarity(NSString *first, NSString *second) {
    NSString *left = TLNormalize(first);
    NSString *right = TLNormalize(second);
    if (left.length == 0 || right.length == 0) {
        return 0.0;
    }
    if ([left isEqualToString:right]) {
        return 1.0;
    }
    if ([left containsString:right] || [right containsString:left]) {
        return (double)MIN(left.length, right.length) / (double)MAX(left.length, right.length);
    }
    double latin = TLLatinSimilarity(first, second);
    double edit = 1.0 - (double)TLEditDistance(left, right) /
                            (double)MAX(left.length, right.length);
    return MAX(latin, edit);
}

static BOOL TLArtistsStrong(NSString *artist, NSString *candidateArtist);

static double TLCommonPrefixRatio(NSString *first, NSString *second) {
    NSUInteger limit = MIN(first.length, second.length);
    NSUInteger same = 0;
    while (same < limit && [first characterAtIndex:same] == [second characterAtIndex:same]) {
        same++;
    }
    return (double)same / (double)MAX(first.length, second.length);
}

static BOOL TLContainsCJK(NSString *value) {
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0x3400 && c <= 0x9FFF) ||
            (c >= 0xAC00 && c <= 0xD7AF)) {
            return YES;
        }
    }
    return NO;
}

static NSSet<NSString *> *TLVersionTags(NSString *value) {
    NSString *normalized = [TLNFKC(value) lowercaseString];
    NSMutableSet<NSString *> *tags = [NSMutableSet set];
    if (TLMatches(normalized, @"\\blive\\b|现场|ライヴ|ライブ")) {
        [tags addObject:@"live"];
    }
    if (TLMatches(normalized, @"instrumental|伴奏|纯音乐|純音楽|off\\s*vocal")) {
        [tags addObject:@"instrumental"];
    }
    if (TLMatches(normalized, @"remix|リミックス")) {
        [tags addObject:@"remix"];
    }
    if (TLMatches(normalized, @"acoustic|アコースティック")) {
        [tags addObject:@"acoustic"];
    }
    if (TLMatches(normalized, @"karaoke|カラオケ")) {
        [tags addObject:@"karaoke"];
    }
    return tags;
}

static BOOL TLArtistsStrong(NSString *artist, NSString *candidateArtist) {
    NSString *wanted = TLNormalize(artist);
    NSString *found = TLNormalize(candidateArtist);
    if (wanted.length == 0 || found.length == 0) {
        return NO;
    }
    return [wanted isEqualToString:found] ||
           [found containsString:wanted] ||
           [wanted containsString:found] ||
           TLLatinSimilarity(artist, candidateArtist) >= 0.58;
}

// MARK: - Match scoring (adapted from AMPP-Lyrics DirectLyricsRepository)

static int TLRankScore(NSString *track, NSString *artist,
                       NSString *candidateTrack, NSString *candidateArtist) {
    NSString *wantedTrack = TLNormalize(track);
    NSString *foundTrack = TLNormalize(candidateTrack);
    NSString *wantedArtist = TLNormalize(artist);
    NSString *foundArtist = TLNormalize(candidateArtist);
    if (wantedTrack.length == 0 || foundTrack.length == 0) {
        return 0;
    }
    if (wantedArtist.length > 0 && foundArtist.length > 0 &&
        ![foundArtist containsString:wantedArtist] &&
        ![wantedArtist containsString:foundArtist]) {
        return 0;
    }

    int titleScore = 0;
    if ([wantedTrack isEqualToString:foundTrack]) {
        titleScore = 80;
    } else if (wantedTrack.length >= 4 &&
               ([foundTrack containsString:wantedTrack] ||
                [wantedTrack containsString:foundTrack])) {
        titleScore = 62;
    } else if (TLCommonPrefixRatio(wantedTrack, foundTrack) >= 0.72) {
        titleScore = 50;
    }

    int artistScore = 0;
    if (wantedArtist.length == 0) {
        artistScore = 12;
    } else if ([wantedArtist isEqualToString:foundArtist]) {
        artistScore = 20;
    } else if (wantedArtist.length >= 2 &&
               ([foundArtist containsString:wantedArtist] ||
                [wantedArtist containsString:foundArtist])) {
        artistScore = 17;
    }
    return titleScore + artistScore;
}

static int TLDurationScore(long long expectedMs, long long candidateMs) {
    if (expectedMs <= 0 || candidateMs <= 0) {
        return 0;
    }
    long long delta = llabs(expectedMs - candidateMs);
    if (delta <= 3000) {
        return 12;
    }
    if (delta <= 8000) {
        return 8;
    }
    if (delta <= 15000) {
        return 4;
    }
    if (delta <= 35000) {
        return -5;
    }
    return -25;
}

static int TLPlatformMatchScore(NSString *track, NSString *artist,
                                NSString *candidateTrack, NSString *candidateArtist,
                                long long expectedMs, long long candidateMs) {
    int strict = TLRankScore(track, artist, candidateTrack, candidateArtist);
    int durationBonus = TLDurationScore(expectedMs, candidateMs);
    if (strict >= 50) {
        // A same-title release with a clearly different length is usually a
        // different recording; do not let title similarity override duration.
        if (expectedMs > 0 && candidateMs > 0 &&
            llabs(expectedMs - candidateMs) > 2000) {
            return 0;
        }
        return strict + durationBonus;
    }

    BOOL durationReliable = expectedMs > 0 && candidateMs > 0 &&
        llabs(expectedMs - candidateMs) <= 12000;
    if (!durationReliable) {
        return strict;
    }

    BOOL titleExact = TLTitleIdentityKey(track).length > 0 &&
        [TLTitleIdentityKey(track) isEqualToString:TLTitleIdentityKey(candidateTrack)];
    double titleLatin = TLLatinSimilarity(track, candidateTrack);
    double artistLatin = TLLatinSimilarity(artist, candidateArtist);

    if (titleExact && artistLatin >= 0.58) {
        return 88 + durationBonus;
    }
    if (titleLatin >= 0.56 &&
        ([TLNormalize(artist) isEqualToString:TLNormalize(candidateArtist)] ||
         artistLatin >= 0.58)) {
        return 84 + durationBonus;
    }
    return strict;
}

static int TLRankedFallbackScore(NSString *searchTrack, NSString *artist,
                                 NSString *candidateTrack, NSString *candidateArtist,
                                 long long expectedMs, long long candidateMs,
                                 NSUInteger resultIndex) {
    if (expectedMs <= 0 || candidateMs <= 0) {
        return 0;
    }
    if (llabs(expectedMs - candidateMs) > 2000) {
        return 0;
    }
    // Provider result order is only a title fallback.  Without this guard a
    // short/ambiguous title such as "VOID" can promote an unrelated artist
    // solely because its duration happens to be close.
    if (!TLArtistsStrong(artist, candidateArtist)) {
        return 0;
    }

    BOOL titleExact = TLTitleIdentityKey(searchTrack).length > 0 &&
        [TLTitleIdentityKey(searchTrack) isEqualToString:TLTitleIdentityKey(candidateTrack)];
    int durationBonus = TLDurationScore(expectedMs, candidateMs);

    if (titleExact && resultIndex <= 8 &&
        !(TLContainsCJK(artist) && TLContainsCJK(candidateArtist))) {
        return 82 + durationBonus - (int)MIN(resultIndex, (NSUInteger)8);
    }
    // A localized title must first be resolved through the catalog identity
    // bridge. Artist and duration alone cannot prove two different titles are
    // the same recording.
    return 0;
}

static NSUInteger TLSearchResultLimit(NSString *track) {
    return TLNormalize(track).length <= 3 ? 30 : 12;
}

static NSArray<NSDictionary *> *TLSearchPlans(NSString *track, NSString *artist) {
    NSMutableArray<NSString *> *variants = [NSMutableArray array];
    NSString *trimmed = [track stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length > 0) {
        [variants addObject:trimmed];
    }
    NSString *simplified = TLRegexReplace(track, @"\\s*[（(][^）)]*[）)]\\s*", @" ");
    simplified = TLRegexReplace(simplified, @"\\s*[【\\[].*?[】\\]]\\s*", @" ");
    simplified = [simplified stringByTrimmingCharactersInSet:
                  [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (simplified.length > 0 && ![variants containsObject:simplified]) {
        [variants addObject:simplified];
    }

    NSMutableArray<NSDictionary *> *plans = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *variant in variants) {
        NSString *query = artist.length > 0
            ? [NSString stringWithFormat:@"%@ %@", variant, artist]
            : variant;
        if (![seen containsObject:query]) {
            [seen addObject:query];
            [plans addObject:@{@"track": variant,
                               @"query": query,
                               @"withArtist": @(artist.length > 0)}];
        }
        // Provider search ranking is not symmetric: "artist title" can find a
        // localized title that "title artist" misses (for example
        // TOGENASHI TOGEARI + Give Me Life -> 命をくれよ).
        if (artist.length > 0) {
            NSString *artistFirst = [NSString stringWithFormat:@"%@ %@", artist, variant];
            if (![seen containsObject:artistFirst]) {
                [seen addObject:artistFirst];
                [plans addObject:@{@"track": variant,
                                   @"query": artistFirst,
                                   @"withArtist": @YES}];
            }
        }
    }
    if (artist.length > 0) {
        for (NSString *variant in variants) {
            if ([seen containsObject:variant]) {
                continue;
            }
            [seen addObject:variant];
            [plans addObject:@{@"track": variant,
                               @"query": variant,
                               @"withArtist": @NO}];
        }
    }
    return plans;
}

static NSArray<NSDictionary *> *TLRankCandidates(NSArray<NSDictionary *> *candidates,
                                                 NSString *track,
                                                 NSString *searchTrack,
                                                 NSString *artist,
                                                 long long expectedMs,
                                                 BOOL allowRankFallback) {
    NSMutableArray<NSDictionary *> *ranked = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSDictionary *> *durationBridge = [NSMutableDictionary dictionary];
    NSUInteger index = 0;
    for (NSDictionary *candidate in candidates) {
        NSString *title = TLString(candidate[@"title"]);
        NSString *candidateArtist = TLString(candidate[@"artist"]);
        long long candidateMs = TLLongLong(candidate[@"durationMs"]);

        if (![TLVersionTags(title) isEqualToSet:TLVersionTags(track)]) {
            index++;
            continue;
        }

        if (expectedMs > 0 && candidateMs > 0 &&
            llabs(expectedMs - candidateMs) <= 1000 &&
            TLArtistsStrong(artist, candidateArtist)) {
            NSString *identifier = TLString(candidate[@"id"]);
            if (identifier.length > 0) {
                durationBridge[identifier] = candidate;
            }
        }

        int original = TLPlatformMatchScore(track, artist, title, candidateArtist,
                                            expectedMs, candidateMs);
        int variant = original;
        if (![TLNormalize(searchTrack) isEqualToString:TLNormalize(track)]) {
            variant = TLPlatformMatchScore(searchTrack, artist, title, candidateArtist,
                                           expectedMs, candidateMs);
        }
        int rank = allowRankFallback
            ? TLRankedFallbackScore(searchTrack, artist, title, candidateArtist,
                                    expectedMs, candidateMs, index)
            : 0;
        int score = MAX(original, MAX(variant, rank));
        long long delta = llabs(expectedMs - candidateMs);
        BOOL needsEvidence = score < 50 && expectedMs > 0 && candidateMs > 0 &&
            delta > 2000 && delta <= 5000 &&
            [TLTitleIdentityKey(track) isEqual:TLTitleIdentityKey(title)] &&
            TLArtistsStrong(artist, candidateArtist);
        if (score >= 50 || needsEvidence) {
            NSMutableDictionary *entry = [candidate mutableCopy];
            entry[@"score"] = @(needsEvidence ? 50 : score);
            entry[@"durationNeedsEvidence"] = @(needsEvidence);
            [ranked addObject:entry];
        }
        index++;
    }
    if (ranked.count == 0 && durationBridge.count == 1) {
        NSMutableDictionary *entry = [durationBridge.allValues.firstObject mutableCopy];
        entry[@"score"] = @90;
        entry[@"durationBridge"] = @YES;
        [ranked addObject:entry];
    }
    [ranked sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        return [right[@"score"] compare:left[@"score"]];
    }];
    return ranked;
}

// MARK: - URL / HTTP

static NSString *TLURLEncode(NSString *value) {
    // RFC 3986 unreserved ASCII only: NSCharacterSet's alphanumeric set also
    // contains non-ASCII letters, which would leave CJK titles unescaped.
    static NSCharacterSet *allowed;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:
                   @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSData *TLHTTP(NSURLRequest *request) {
    __block NSData *result = nil;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [TLSharedSession()
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        @synchronized (semaphore) {
            if (!error) result = data;
        }
        dispatch_semaphore_signal(semaphore);
    }];
    [task resume];
    dispatch_semaphore_wait(semaphore,
                            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(11 * NSEC_PER_SEC)));
    NSData *completed = nil;
    @synchronized (semaphore) { completed = result; }
    if (!completed) [task cancel];
    return completed;
}

static NSData *TLHTTPGet(NSString *url, NSDictionary<NSString *, NSString *> *headers) {
    NSURL *URL = [NSURL URLWithString:url];
    if (!URL) {
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.timeoutInterval = 8.0;
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                       @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
   forHTTPHeaderField:@"User-Agent"];
    for (NSString *key in headers) {
        [request setValue:headers[key] forHTTPHeaderField:key];
    }
    return TLHTTP(request);
}

static NSData *TLHTTPPostForm(NSString *url,
                              NSDictionary<NSString *, NSString *> *headers,
                              NSDictionary<NSString *, NSString *> *fields) {
    NSURL *URL = [NSURL URLWithString:url];
    if (!URL) {
        return nil;
    }
    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
    for (NSString *key in fields) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@",
                          TLURLEncode(key), TLURLEncode(fields[key])]];
    }
    NSString *body = [pairs componentsJoinedByString:@"&"];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 8.0;
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/x-www-form-urlencoded"
   forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                       @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
   forHTTPHeaderField:@"User-Agent"];
    for (NSString *key in headers) {
        [request setValue:headers[key] forHTTPHeaderField:key];
    }
    return TLHTTP(request);
}

static id TLJSON(NSData *data) {
    if (data.length == 0) {
        return nil;
    }
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (object) {
        return object;
    }
    // Some QQ endpoints wrap JSON in a callback when format=json is ignored.
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSRange open = [text rangeOfString:@"("];
    NSRange close = [text rangeOfString:@")" options:NSBackwardsSearch];
    if (open.location != NSNotFound && close.location != NSNotFound &&
        close.location > open.location) {
        NSUInteger start = NSMaxRange(open);
        NSString *inner = [text substringWithRange:
                           NSMakeRange(start, close.location - start)];
        return [NSJSONSerialization
                JSONObjectWithData:[inner dataUsingEncoding:NSUTF8StringEncoding]
                           options:0 error:NULL];
    }
    return nil;
}

static NSString *TLHTMLUnescape(NSString *value) {
    if (value.length == 0) {
        return value;
    }
    NSMutableString *text = [value mutableCopy];
    NSArray<NSArray<NSString *> *> *entities = @[
        @[@"&amp;", @"&"], @[@"&lt;", @"<"], @[@"&gt;", @">"],
        @[@"&quot;", @"\""], @[@"&apos;", @"'"], @[@"&#39;", @"'"],
        @[@"&nbsp;", @" "],
    ];
    for (NSArray<NSString *> *pair in entities) {
        [text replaceOccurrencesOfString:pair[0]
                              withString:pair[1]
                                 options:NSCaseInsensitiveSearch
                                   range:NSMakeRange(0, text.length)];
    }

    NSRegularExpression *numeric = [NSRegularExpression
        regularExpressionWithPattern:@"&#(x?)([0-9A-Fa-f]+);"
                             options:0 error:NULL];
    if (!numeric) {
        return text;
    }
    NSArray<NSTextCheckingResult *> *matches =
        [numeric matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    for (NSTextCheckingResult *match in [matches reverseObjectEnumerator]) {
        NSString *prefix = [text substringWithRange:[match rangeAtIndex:1]];
        NSString *digits = [text substringWithRange:[match rangeAtIndex:2]];
        unsigned int code = 0;
        if (prefix.length > 0) {
            sscanf(digits.UTF8String, "%x", &code);
        } else {
            sscanf(digits.UTF8String, "%u", &code);
        }
        if (code == 0) {
            continue;
        }
        NSString *replacement = [NSString stringWithFormat:@"%C", (unichar)code];
        [text replaceCharactersInRange:match.range withString:replacement];
    }
    return text;
}

static NSString *TLMaybeBase64Decode(NSString *value) {
    if (value.length == 0 || [value containsString:@"["]) {
        return value;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || trimmed.length % 4 != 0) {
        return value;
    }
    NSData *decoded = [[NSData alloc] initWithBase64EncodedString:trimmed
                                                         options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!decoded) {
        return value;
    }
    NSString *text = [[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding];
    if (text.length > 0 && [text containsString:@"["]) {
        return text;
    }
    return value;
}

// MARK: - LRC parsing

static BOOL TLSongTextLooksLikeCredit(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    static NSArray<NSString *> *prefixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[
            @"创作者", @"作词", @"作詞", @"作曲", @"编曲", @"編曲", @"制作", @"製作",
            @"词：", @"詞：", @"曲：",
            @"Written by", @"Songwriter", @"Composer", @"Lyricist",
            @"Produced by", @"Lyrics by", @"Music by",
            @"작사", @"작곡", @"편곡",
            @"TME享有", @"本翻译作品", @"翻译作品", @"歌词由",
            @"翻译：", @"翻譯：",
        ];
    });
    for (NSString *prefix in prefixes) {
        if ([trimmed hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

static NSArray<TLTLyricLine *> *TLParseLRC(NSString *text) {
    if (text.length == 0) {
        return @[];
    }
    NSRegularExpression *tag = [NSRegularExpression
        regularExpressionWithPattern:@"\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]"
                             options:0 error:NULL];
    if (!tag) {
        return @[];
    }

    NSMutableArray<TLTLyricLine *> *lines = [NSMutableArray array];
    NSArray<NSString *> *rawLines =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *rawLine in rawLines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:
                          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length == 0) {
            continue;
        }
        NSArray<NSTextCheckingResult *> *matches =
            [tag matchesInString:line options:0 range:NSMakeRange(0, line.length)];
        if (matches.count == 0) {
            continue;
        }
        NSTextCheckingResult *last = matches.lastObject;
        NSUInteger textStart = NSMaxRange(last.range);
        NSString *content = [[line substringFromIndex:textStart]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (content.length == 0 || TLSongTextLooksLikeCredit(content)) {
            continue;
        }
        for (NSTextCheckingResult *match in matches) {
            double minutes = [[line substringWithRange:[match rangeAtIndex:1]] doubleValue];
            double seconds = [[line substringWithRange:[match rangeAtIndex:2]] doubleValue];
            double fraction = 0.0;
            NSRange fractionRange = [match rangeAtIndex:3];
            if (fractionRange.location != NSNotFound) {
                NSString *digits = [line substringWithRange:fractionRange];
                double value = digits.doubleValue;
                if (digits.length == 1) {
                    value /= 10.0;
                } else if (digits.length == 2) {
                    value /= 100.0;
                } else {
                    value /= 1000.0;
                }
                fraction = value;
            }
            TLTLyricLine *entry = [[TLTLyricLine alloc] init];
            entry.time = minutes * 60.0 + seconds + fraction;
            entry.original = content;
            entry.translated = @"";
            [lines addObject:entry];
        }
    }
    [lines sortUsingComparator:^NSComparisonResult(TLTLyricLine *left, TLTLyricLine *right) {
        if (left.time < right.time) {
            return NSOrderedAscending;
        }
        if (left.time > right.time) {
            return NSOrderedDescending;
        }
        return NSOrderedSame;
    }];
    return lines;
}

static NSArray<TLTLyricLine *> *TLMergeTranslation(NSArray<TLTLyricLine *> *original,
                                                   NSArray<TLTLyricLine *> *translated) {
    if (original.count == 0) {
        return nil;
    }
    BOOL indexFallback = translated.count == original.count;
    NSMutableArray<TLTLyricLine *> *merged = [NSMutableArray arrayWithCapacity:original.count];
    for (NSUInteger i = 0; i < original.count; i++) {
        TLTLyricLine *line = original[i];
        TLTLyricLine *best = nil;
        double bestDelta = 0.4;
        for (TLTLyricLine *candidate in translated) {
            if (candidate.original.length == 0) {
                continue;
            }
            double delta = fabs(candidate.time - line.time);
            if (delta <= bestDelta) {
                bestDelta = delta;
                best = candidate;
            }
        }
        if (!best && indexFallback) {
            best = translated[i];
        }
        TLTLyricLine *entry = [[TLTLyricLine alloc] init];
        entry.time = line.time;
        entry.original = line.original;
        entry.translated = best.original.length > 0 ? best.original : @"";
        [merged addObject:entry];
    }
    return merged;
}

static BOOL TLHasUsableLines(NSArray<TLTLyricLine *> *lines) {
    if (lines.count < 2) {
        return NO;
    }
    NSUInteger usable = 0;
    for (TLTLyricLine *line in lines) {
        if (line.original.length > 0) {
            usable++;
        }
    }
    return usable >= 2;
}

static BOOL TLHasAnyTranslation(NSArray<TLTLyricLine *> *lines) {
    for (TLTLyricLine *line in lines) {
        if (line.translated.length > 0) {
            return YES;
        }
    }
    return NO;
}

// MARK: - Providers

static NSArray<NSDictionary *> *TLNetEaseSearch(NSString *query, NSUInteger limit) {
    NSDictionary *headers = @{
        @"Referer": @"https://music.163.com/",
        @"Accept": @"application/json",
    };
    NSDictionary *fields = @{
        @"s": query,
        @"type": @"1",
        @"limit": [NSString stringWithFormat:@"%lu", (unsigned long)limit],
        @"offset": @"0",
    };
    id root = TLJSON(TLHTTPPostForm(@"https://music.163.com/api/cloudsearch/pc",
                                    headers, fields));
    if (!root) {
        NSString *url = [NSString stringWithFormat:
            @"https://music.163.com/api/search/get/?s=%@&type=1&limit=%lu",
            TLURLEncode(query), (unsigned long)limit];
        root = TLJSON(TLHTTPGet(url, headers));
    }
    if (![root isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSDictionary *dictionary = [root isKindOfClass:[NSDictionary class]] ? root : nil;
    NSArray *songs = TLDictionary(dictionary[@"result"])[@"songs"];
    if (![songs isKindOfClass:[NSArray class]]) {
        return @[];
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        long long songId = TLLongLong(song[@"id"]);
        NSString *title = TLString(song[@"name"]);
        if (songId <= 0 || title.length == 0) {
            continue;
        }
        NSArray *artists = song[@"artists"];
        if (![artists isKindOfClass:[NSArray class]]) {
            artists = song[@"ar"];
        }
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        if ([artists isKindOfClass:[NSArray class]]) {
            for (id artist in artists) {
                if ([artist isKindOfClass:[NSDictionary class]]) {
                    NSString *name = TLString(((NSDictionary *)artist)[@"name"]);
                    if (name.length > 0) {
                        [names addObject:name];
                    }
                } else if ([artist isKindOfClass:[NSString class]]) {
                    [names addObject:artist];
                }
            }
        }
        long long durationMs = TLLongLong(song[@"duration"]);
        if (durationMs <= 0) {
            durationMs = TLLongLong(song[@"dt"]);
        }
        [results addObject:@{
            @"id": @(songId),
            @"title": title,
            @"artist": [names componentsJoinedByString:@"/"],
            @"durationMs": @(durationMs),
        }];
    }
    return results;
}

static NSArray<TLTLyricLine *> *TLNetEaseLyrics(long long songId) {
    NSString *url = [NSString stringWithFormat:
        @"https://music.163.com/api/song/lyric?os=pc&id=%lld&lv=-1&kv=-1&tv=-1&yv=-1&rv=-1",
        songId];
    id root = TLJSON(TLHTTPGet(url, @{@"Referer": @"https://music.163.com/"}));
    if (![root isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *dictionary = root;
    NSString *lyrics = TLString(TLDictionary(dictionary[@"lrc"])[@"lyric"]);
    NSString *translated = TLString(TLDictionary(dictionary[@"tlyric"])[@"lyric"]);
    NSArray<TLTLyricLine *> *original = TLParseLRC(lyrics);
    if (!TLHasUsableLines(original)) {
        return nil;
    }
    NSArray<TLTLyricLine *> *translation = TLParseLRC(translated);
    return TLMergeTranslation(original, translation);
}

static NSArray<NSDictionary *> *TLQQSearch(NSString *query, NSUInteger limit) {
    NSArray *songs = nil;
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        NSMutableURLRequest *request = TLQQSessionDesktopSearchRequest(query, limit, cookie, 5.0);
        id root = request ? TLJSON(TLHTTP(request)) : nil;
        NSInteger topCode = NSIntegerMin;
        NSInteger reqCode = NSIntegerMin;
        songs = TLQQSessionDesktopSearchSongsFromJSON(root, &topCode, &reqCode);
        TLMatchTrace(@"qq.desktop.search query=«%@» top=%ld req=%ld count=%lu",
                     query ?: @"", (long)topCode, (long)reqCode,
                     (unsigned long)songs.count);
    } else {
        NSDictionary *headers = @{
            @"Referer": @"https://y.qq.com/",
            @"Accept": @"application/json",
        };
        NSString *encoded = TLURLEncode(query);
        NSString *url = [NSString stringWithFormat:
            @"https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp?format=json&p=1&n=%lu&w=%@",
            (unsigned long)limit, encoded];
        id root = TLJSON(TLHTTPGet(url, headers));
        songs = TLDictionary(TLDictionary(TLDictionary(root)[@"data"])[@"song"])[@"list"];
        if (![songs isKindOfClass:[NSArray class]] || songs.count == 0) {
            url = [NSString stringWithFormat:
                @"https://c.y.qq.com/soso/fcgi-bin/client_search_cp?format=json&p=1&n=%lu&w=%@",
                (unsigned long)limit, encoded];
            root = TLJSON(TLHTTPGet(url, headers));
            songs = TLDictionary(TLDictionary(TLDictionary(root)[@"data"])[@"song"])[@"list"];
        }
    }
    if (![songs isKindOfClass:[NSArray class]]) {
        return @[];
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *songMid = TLString(song[@"mid"]);
        if (songMid.length == 0) {
            songMid = TLString(song[@"songmid"]);
        }
        NSString *title = TLString(song[@"name"]);
        if (title.length == 0) {
            title = TLString(song[@"title"]);
        }
        if (title.length == 0) {
            title = TLString(song[@"songname"]);
        }
        if (title.length == 0) {
            title = TLString(song[@"songorig"]);
        }
        if (songMid.length == 0 || title.length == 0) {
            continue;
        }
        NSArray *singers = song[@"singer"];
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        if ([singers isKindOfClass:[NSArray class]]) {
            for (id singer in singers) {
                if ([singer isKindOfClass:[NSDictionary class]]) {
                    NSString *name = TLString(((NSDictionary *)singer)[@"name"]);
                    if (name.length > 0) {
                        [names addObject:name];
                    }
                }
            }
        }
        long long durationMs = TLLongLong(song[@"interval"]) * 1000LL;
        [results addObject:@{
            @"id": songMid,
            @"title": title,
            @"artist": [names componentsJoinedByString:@"/"],
            @"durationMs": @(durationMs),
        }];
    }
    return results;
}

static NSString *TLQQMusicuTranslation(NSString *songMid) {
    if (songMid.length == 0) {
        return nil;
    }
    NSDictionary *body = @{
        @"comm": @{@"ct": @11, @"cv": @"1003006", @"v": @"1003006"},
        @"req": @{
            @"module": @"music.musichallSong.PlayLyricInfo",
            @"method": @"GetPlayLyricInfo",
            @"param": @{
                @"songMID": songMid,
                @"songID": @0,
                @"qrc": @1,
                @"trans": @1,
            },
        },
    };
    NSData *payload = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    if (!payload) {
        return nil;
    }
    NSURL *URL = [NSURL URLWithString:@"https://u.y.qq.com/cgi-bin/musicu.fcg"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 3.0;
    request.HTTPBody = payload;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                       @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
   forHTTPHeaderField:@"User-Agent"];
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        [request setValue:cookie forHTTPHeaderField:@"Cookie"];
    }

    id root = TLJSON(TLHTTP(request));
    if (![root isKindOfClass:[NSDictionary class]]) {
        TLMatchTrace(@"qq.musicu mid=%@ request-failed", songMid);
        return nil;
    }
    id data = root[@"req"];
    data = [data isKindOfClass:[NSDictionary class]] ? data[@"data"] : nil;
    if (![data isKindOfClass:[NSDictionary class]]) {
        TLMatchTrace(@"qq.musicu mid=%@ no-data", songMid);
        return nil;
    }
    NSString *hex = TLString(data[@"lyric"]);
    NSString *trans = TLString(data[@"trans"]);
    TLMatchTrace(@"qq.musicu mid=%@ qrc=%d lyricHexLen=%lu transLen=%lu",
                 songMid, [data[@"qrc"] intValue],
                 (unsigned long)hex.length, (unsigned long)trans.length);
    if (hex.length > 0) {
        uint8_t *decrypted = NULL;
        size_t decryptedLength = 0;
        if (TLQRCDecryptHex(hex.UTF8String, &decrypted, &decryptedLength)) {
            TLMatchTrace(@"qq.musicu mid=%@ decrypted=%zu", songMid, decryptedLength);
            free(decrypted);
        } else {
            TLMatchTrace(@"qq.musicu mid=%@ decrypt-failed", songMid);
        }
    }
    if (trans.length == 0) {
        return nil;
    }
    NSString *decoded = TLMaybeBase64Decode(trans);
    TLMatchTrace(@"qq.musicu mid=%@ transDecoded=%lu",
                 songMid, (unsigned long)decoded.length);
    return decoded.length > 0 ? decoded : nil;
}

static NSArray<TLTLyricLine *> *TLQQMusicuLyricsFallback(NSString *songMid) {
    if (songMid.length == 0) {
        return nil;
    }
    NSDictionary *body = @{
        @"comm": @{@"ct": @11, @"cv": @"1003006", @"v": @"1003006"},
        @"req": @{
            @"module": @"music.musichallSong.PlayLyricInfo",
            @"method": @"GetPlayLyricInfo",
            @"param": @{
                @"songMID": songMid,
                @"songID": @0,
                @"qrc": @0,
                @"trans": @1,
            },
        },
    };
    NSData *payload = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    if (!payload) {
        return nil;
    }
    NSURL *URL = [NSURL URLWithString:@"https://u.y.qq.com/cgi-bin/musicu.fcg"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 3.5;
    request.HTTPBody = payload;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
    [request setValue:@"QQMusic/2111" forHTTPHeaderField:@"User-Agent"];
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        [request setValue:cookie forHTTPHeaderField:@"Cookie"];
    }
    id root = TLJSON(TLHTTP(request));
    id data = [root isKindOfClass:[NSDictionary class]] ? root[@"req"] : nil;
    data = [data isKindOfClass:[NSDictionary class]] ? data[@"data"] : nil;
    if (![data isKindOfClass:[NSDictionary class]]) {
        TLMatchTrace(@"qq.musicu.lrc mid=%@ no-data", songMid);
        return nil;
    }
    NSString *lyrics = TLHTMLUnescape(TLMaybeBase64Decode(TLString(data[@"lyric"])));
    NSString *translated = TLHTMLUnescape(TLMaybeBase64Decode(TLString(data[@"trans"])));
    NSArray<TLTLyricLine *> *original = TLParseLRC(lyrics);
    if (!TLHasUsableLines(original)) {
        TLMatchTrace(@"qq.musicu.lrc mid=%@ no-usable-original", songMid);
        return nil;
    }
    NSArray<TLTLyricLine *> *translation = TLParseLRC(translated);
    NSArray<TLTLyricLine *> *merged = TLMergeTranslation(original, translation);
    TLMatchTrace(@"qq.musicu.lrc mid=%@ lines=%lu hasTranslation=%d",
                 songMid, (unsigned long)merged.count, TLHasAnyTranslation(merged));
    return merged;
}

static NSArray<TLTLyricLine *> *TLQQLyrics(NSString *songMid) {
    NSString *url = [NSString stringWithFormat:
        @"https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"
         "?songmid=%@&format=json&nobase64=1&trans=1",
        TLURLEncode(songMid)];
    id root = TLJSON(TLHTTPGet(url, @{@"Referer": @"https://y.qq.com/"}));
    if (![root isKindOfClass:[NSDictionary class]]) {
        TLMatchTrace(@"qq.old mid=%@ request-failed", songMid);
        return TLQQMusicuLyricsFallback(songMid);
    }
    NSDictionary *dictionary = root;
    NSString *lyrics = TLHTMLUnescape(TLString(dictionary[@"lyric"]));
    NSString *translated = TLHTMLUnescape(TLString(dictionary[@"trans"]));
    TLMatchTrace(@"qq.old mid=%@ lyricLen=%lu transLen=%lu",
                 songMid, (unsigned long)lyrics.length,
                 (unsigned long)translated.length);
    lyrics = TLMaybeBase64Decode(lyrics);
    translated = TLMaybeBase64Decode(translated);
    if (translated.length == 0) {
        // The old fcg endpoint omits translations for many songs even when
        // the musicu QRC endpoint has them.
        translated = TLQQMusicuTranslation(songMid) ?: @"";
    }
    NSArray<TLTLyricLine *> *original = TLParseLRC(lyrics);
    if (!TLHasUsableLines(original)) {
        TLMatchTrace(@"qq.old mid=%@ no-usable-original", songMid);
        return nil;
    }
    NSArray<TLTLyricLine *> *translation = TLParseLRC(translated);
    NSArray<TLTLyricLine *> *merged = TLMergeTranslation(original, translation);
    TLMatchTrace(@"qq.old mid=%@ lines=%lu hasTranslation=%d",
                 songMid, (unsigned long)merged.count,
                 TLHasAnyTranslation(merged));
    return merged;
}

static NSArray<TLTLyricLine *> *TLFetchWithProvider(NSString *artist, NSString *title,
                                                    double duration,
                                                    NSDictionary *plan,
                                                    BOOL useNetEase) {
    if (title.length == 0 || artist.length == 0) return nil;
    NSString *query = plan[@"query"];
    NSString *searchTrack = plan[@"track"];
    BOOL allowRank = [plan[@"withArtist"] boolValue];
    long long expectedMs = duration > 0 ? (long long)llround(duration * 1000.0) : 0;
    TLMatchTrace(@"plan provider=%@ query=«%@» track=«%@» artist=«%@» withArtist=%d expectedMs=%lld",
                 useNetEase ? @"netease" : @"qq", query, searchTrack ?: @"",
                 artist ?: @"", allowRank, expectedMs);

    NSUInteger limit = TLSearchResultLimit(searchTrack);
    NSArray<NSDictionary *> *candidates = useNetEase
        ? TLNetEaseSearch(query, limit)
        : TLQQSearch(query, limit);
    NSArray<NSDictionary *> *ranked =
        TLRankCandidates(candidates, title, searchTrack, artist, expectedMs, allowRank);
    TLMatchTrace(@"raw provider=%@ query=«%@» count=%lu ranked=%lu",
                 useNetEase ? @"netease" : @"qq", query,
                 (unsigned long)candidates.count, (unsigned long)ranked.count);
    for (NSUInteger i = 0; i < MIN(candidates.count, (NSUInteger)10); i++) {
        NSDictionary *entry = candidates[i];
        TLMatchTrace(@"candidate provider=%@ i=%lu id=%@ title=«%@» artist=«%@» durMs=%lld",
                     useNetEase ? @"netease" : @"qq", (unsigned long)i,
                     entry[@"id"], entry[@"title"], entry[@"artist"],
                     TLLongLong(entry[@"durationMs"]));
    }
    for (NSUInteger i = 0; i < MIN(ranked.count, (NSUInteger)10); i++) {
        NSDictionary *entry = ranked[i];
        TLMatchTrace(@"ranked[%lu] provider=%@ id=%@ title=«%@» artist=«%@» durMs=%lld score=%@",
                     (unsigned long)i, useNetEase ? @"netease" : @"qq",
                     entry[@"id"], entry[@"title"], entry[@"artist"],
                     TLLongLong(entry[@"durationMs"]), entry[@"score"] ?: @"?");
    }
    if (ranked.count > 0) {
        NSMutableArray<NSString *> *summary = [NSMutableArray array];
        for (NSUInteger i = 0; i < MIN(ranked.count, (NSUInteger)5); i++) {
            NSDictionary *entry = ranked[i];
            [summary addObject:[NSString stringWithFormat:@"%@/%@/%@",
                                entry[@"title"], entry[@"artist"], entry[@"score"]]];
        }
        TLTLog(@"%@ query=«%@» candidates=%lu top=%@",
               useNetEase ? @"netease" : @"qq", query,
               (unsigned long)ranked.count, summary);
    } else {
        TLTLog(@"%@ query=«%@» no candidate (raw=%lu)",
               useNetEase ? @"netease" : @"qq", query,
               (unsigned long)candidates.count);
    }
    NSUInteger tried = 0;
    NSMutableArray<NSString *> *canonicalTitles = [NSMutableArray array];
    for (NSDictionary *candidate in ranked) {
        if (tried >= 3) {
            break;
        }
        tried++;
        NSString *canonicalTitle = TLString(candidate[@"title"]);
        if (canonicalTitle.length > 0 && ![canonicalTitles containsObject:canonicalTitle]) {
            [canonicalTitles addObject:canonicalTitle];
        }
        NSArray<TLTLyricLine *> *lines = useNetEase
            ? TLNetEaseLyrics(TLLongLong(candidate[@"id"]))
            : TLQQLyrics(TLString(candidate[@"id"]));
        BOOL usable = TLHasUsableLines(lines);
        BOOL translated = TLHasAnyTranslation(lines);
        TLMatchTrace(@"try provider=%@ id=%@ title=«%@» artist=«%@» usable=%d translated=%d",
                     useNetEase ? @"netease" : @"qq", candidate[@"id"],
                     candidate[@"title"], candidate[@"artist"], usable, translated);
        TLTLog(@"%@ candidate id=%@ title=«%@» usable=%d translated=%d",
               useNetEase ? @"netease" : @"qq", candidate[@"id"],
               candidate[@"title"], usable, translated);
        NSArray *reference = nil;
        @synchronized (TLStateLock) {
            reference = TLReferenceLyrics[TLReferenceKey(artist, title)];
        }
        NSMutableArray *evidence = nil;
        if (reference.count > 0 && (usable || [candidate[@"durationNeedsEvidence"] boolValue])) {
            evidence = [NSMutableArray arrayWithCapacity:lines.count];
            for (TLTLyricLine *line in lines) {
                [evidence addObject:@{@"text": line.original ?: @"", @"time": @(line.time)}];
            }
        }
        if (usable && translated && reference.count > 0 &&
            !TLTranslationScriptCompatible(reference, evidence)) {
            TLMatchTrace(@"translation.script.reject provider=%@ id=%@ title=«%@»",
                         useNetEase ? @"netease" : @"qq", candidate[@"id"],
                         candidate[@"title"]);
            continue;
        }
        if ([candidate[@"durationNeedsEvidence"] boolValue]) {
            BOOL verified = TLTranslationEvidenceMatches(reference, evidence);
            TLMatchTrace(@"translation.evidence provider=%@ id=%@ passed=%d reference=%lu candidate=%lu",
                useNetEase ? @"netease" : @"qq", candidate[@"id"], verified,
                (unsigned long)reference.count, (unsigned long)evidence.count);
            if (!verified) continue;
        }
        if (usable && translated) {
            NSThread.currentThread.threadDictionary[@"TLTranslationMatchReceipt"] = @{
                @"state": @"matched",
                @"provider": useNetEase ? @"netease" : @"qq",
                @"id": candidate[@"id"] ?: @"",
                @"title": candidate[@"title"] ?: @"",
                @"artist": candidate[@"artist"] ?: @"",
                @"album": candidate[@"album"] ?: @"",
                @"duration": @([candidate[@"durationMs"] doubleValue] / 1000.0),
                @"score": candidate[@"score"] ?: @0,
            };
            TLMatchTrace(@"hit provider=%@ id=%@ title=«%@» artist=«%@» lines=%lu",
                         useNetEase ? @"netease" : @"qq", candidate[@"id"],
                         candidate[@"title"], candidate[@"artist"],
                         (unsigned long)lines.count);
            TLTLog(@"%@ hit title=«%@» artist=«%@» score=%@ lines=%lu",
                   useNetEase ? @"netease" : @"qq",
                   candidate[@"title"], candidate[@"artist"], candidate[@"score"],
                   (unsigned long)lines.count);
            return lines;
        }
    }

    // Localized titles can resolve to a release that has no lyrics (or no
    // translation) while another release of the same recording does. Search
    // again using the provider's own title, then require artist and duration
    // to agree; this finds alternate release IDs without trusting title text.
    NSUInteger titlePass = 0;
    for (NSString *canonicalTitle in canonicalTitles) {
        if (titlePass >= 2) {
            break;
        }
        titlePass++;
        NSString *query = artist.length > 0
            ? [NSString stringWithFormat:@"%@ %@", canonicalTitle, artist]
            : canonicalTitle;
        NSArray<NSDictionary *> *alternates = useNetEase
            ? TLNetEaseSearch(query, 12)
            : TLQQSearch(query, 12);
        TLMatchTrace(@"alternate.query provider=%@ query=«%@» count=%lu",
                     useNetEase ? @"netease" : @"qq", query,
                     (unsigned long)alternates.count);
        for (NSUInteger i = 0; i < MIN(alternates.count, (NSUInteger)10); i++) {
            NSDictionary *entry = alternates[i];
            TLMatchTrace(@"alternate.candidate provider=%@ i=%lu id=%@ title=«%@» artist=«%@» durMs=%lld",
                         useNetEase ? @"netease" : @"qq", (unsigned long)i,
                         entry[@"id"], entry[@"title"], entry[@"artist"],
                         TLLongLong(entry[@"durationMs"]));
        }
        NSUInteger altTried = 0;
        for (NSDictionary *alternate in alternates) {
            if (altTried >= 3) {
                break;
            }
            long long candidateMs = TLLongLong(alternate[@"durationMs"]);
            if (expectedMs > 0 && candidateMs > 0 &&
                llabs(expectedMs - candidateMs) > 2000) {
                continue;
            }
            if (!TLArtistsStrong(artist, TLString(alternate[@"artist"]))) {
                continue;
            }
            NSString *alternateTitle = TLString(alternate[@"title"]);
            if (TLTitleIdentityKey(canonicalTitle).length == 0 ||
                ![TLTitleIdentityKey(canonicalTitle)
                    isEqualToString:TLTitleIdentityKey(alternateTitle)]) {
                TLMatchTrace(@"alternate.skip reason=title-mismatch canonical=«%@» title=«%@»",
                             canonicalTitle, alternateTitle);
                continue;
            }
            altTried++;
            NSArray<TLTLyricLine *> *lines = useNetEase
                ? TLNetEaseLyrics(TLLongLong(alternate[@"id"]))
                : TLQQLyrics(TLString(alternate[@"id"]));
            BOOL usable = TLHasUsableLines(lines);
            BOOL translated = TLHasAnyTranslation(lines);
            TLMatchTrace(@"alternate.try provider=%@ id=%@ title=«%@» artist=«%@» usable=%d translated=%d",
                         useNetEase ? @"netease" : @"qq", alternate[@"id"],
                         alternate[@"title"], alternate[@"artist"], usable, translated);
            TLTLog(@"%@ alternate query=«%@» id=%@ title=«%@» usable=%d translated=%d",
                   useNetEase ? @"netease" : @"qq", query, alternate[@"id"],
                   alternate[@"title"], usable, translated);
            if (usable && translated) {
                return lines;
            }
        }
    }
    return nil;
}

static NSArray<NSString *> *TLResolvedTranslationProviders(NSString *artist, NSString *title) {
    NSString *overrideSource = [TLSongCacheManager translationSourceOverrideForArtist:artist title:title];
    if ([overrideSource isEqualToString:@"netease"] || [overrideSource isEqualToString:@"qq"]) {
        return @[overrideSource];
    }
    NSMutableArray<NSString *> *providers = [NSMutableArray array];
    NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    NSArray *order = [preferences isKindOfClass:[NSDictionary class]] ? preferences[@"TranslationSourceOrder"] : nil;
    if ([order isKindOfClass:[NSArray class]]) {
        for (id item in order) {
            if ([item isKindOfClass:[NSString class]] &&
                ([item isEqualToString:@"netease"] || [item isEqualToString:@"qq"]) &&
                ![providers containsObject:item]) {
                [providers addObject:item];
            }
        }
    }
    if (providers.count == 0) {
        NSString *preferred = TLTranslationSourcePreference();
        if ([preferred isEqualToString:@"netease"] || [preferred isEqualToString:@"qq"]) {
            [providers addObject:preferred];
        }
    }
    for (NSString *fallback in @[@"netease", @"qq"]) {
        if (![providers containsObject:fallback]) {
            [providers addObject:fallback];
        }
    }
    return providers;
}

static NSArray<TLTLyricLine *> *TLRaceTranslationsForIdentities(
    NSArray<NSDictionary<NSString *, NSString *> *> *identities,
    NSArray<NSString *> *providers,
    double duration,
    NSString *sourceLabel,
    NSString *logTag) {
    if (identities.count == 0 || providers.count == 0) {
        return nil;
    }

    NSCondition *cond = [[NSCondition alloc] init];
    NSMutableDictionary<NSNumber *, NSArray<TLTLyricLine *> *> *providerLines = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSDictionary *> *providerReceipts = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSNumber *> *remainingByProvider = [NSMutableDictionary dictionary];
    __block NSInteger totalRemaining = 0;
    __block BOOL decided = NO;
    BOOL fastSearch = TLPreferenceBool(TLKeyFastTranslationSearch, NO);

    dispatch_queue_t raceQueue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);

    for (NSUInteger pIdx = 0; pIdx < providers.count; pIdx++) {
        remainingByProvider[@(pIdx)] = @(identities.count);
        totalRemaining += (NSInteger)identities.count;
    }

    for (NSUInteger pIdx = 0; pIdx < providers.count; pIdx++) {
        NSString *provider = providers[pIdx];
        BOOL useNetEase = [provider isEqualToString:@"netease"];
        for (NSDictionary<NSString *, NSString *> *ident in identities) {
            NSString *idTitle = ident[@"title"] ?: @"";
            NSString *idArtist = ident[@"artist"] ?: @"";
            NSArray<NSDictionary *> *plans = TLSearchPlans(idTitle, idArtist);
            dispatch_async(raceQueue, ^{
                @autoreleasepool {
                    NSArray<TLTLyricLine *> *foundLines = nil;
                    NSDictionary *foundReceipt = nil;
                    for (NSDictionary *plan in plans) {
                        [cond lock];
                        BOOL skip = decided || providerLines[@(pIdx)] != nil;
                        [cond unlock];
                        if (skip) {
                            break;
                        }
                        [NSThread.currentThread.threadDictionary removeObjectForKey:@"TLTranslationMatchReceipt"];
                        NSArray<TLTLyricLine *> *lines =
                            TLFetchWithProvider(idArtist, idTitle, duration, plan, useNetEase);
                        if (lines) {
                            foundLines = lines;
                            foundReceipt = [NSThread.currentThread.threadDictionary[@"TLTranslationMatchReceipt"] copy];
                            break;
                        }
                    }

                    [cond lock];
                    if (foundLines && !providerLines[@(pIdx)]) {
                        providerLines[@(pIdx)] = foundLines;
                        if (foundReceipt) {
                            providerReceipts[@(pIdx)] = foundReceipt;
                        }
                        if (pIdx == 0 || fastSearch) {
                            decided = YES;
                        }
                    }
                    NSInteger left = [remainingByProvider[@(pIdx)] integerValue] - 1;
                    remainingByProvider[@(pIdx)] = @(MAX(0, left));
                    totalRemaining = MAX(0, totalRemaining - 1);
                    [cond broadcast];
                    [cond unlock];
                }
            });
        }
    }

    NSDate *secondaryGraceDeadline = nil;
    NSArray<TLTLyricLine *> *winningLines = nil;
    NSDictionary *winningReceipt = nil;
    NSString *winningProvider = nil;

    [cond lock];
    while (!decided) {
        if (providerLines[@0]) {
            decided = YES;
            break;
        }
        if (totalRemaining <= 0) {
            break;
        }
        if (providers.count > 1 && providerLines[@1]) {
            if (fastSearch || [remainingByProvider[@0] integerValue] <= 0) {
                decided = YES;
                break;
            }
            if (!secondaryGraceDeadline) {
                secondaryGraceDeadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
            }
            if ([secondaryGraceDeadline timeIntervalSinceNow] <= 0) {
                decided = YES;
                break;
            }
            [cond waitUntilDate:secondaryGraceDeadline];
            continue;
        }
        [cond wait];
    }
    decided = YES;
    for (NSUInteger pIdx = 0; pIdx < providers.count; pIdx++) {
        if (providerLines[@(pIdx)]) {
            winningLines = providerLines[@(pIdx)];
            winningReceipt = providerReceipts[@(pIdx)];
            winningProvider = providers[pIdx];
            break;
        }
    }
    [cond unlock];

    if (winningLines) {
        if (winningReceipt) {
            NSThread.currentThread.threadDictionary[@"TLTranslationMatchReceipt"] = winningReceipt;
        }
        TLMatchTrace(@"%@ source=%@ provider=%@ lines=%lu",
                     logTag ?: @"translations.hit", sourceLabel ?: @"?",
                     winningProvider ?: @"?", (unsigned long)winningLines.count);
    }
    return winningLines;
}

static NSArray<TLTLyricLine *> *TLFetchTranslations(NSString *artist, NSString *title,
                                                    NSString *album,
                                                    NSString *appleMusicID,
                                                    double duration) {
    NSString *originalArtist = artist, *originalTitle = title;
    NSString *source = TLEffectiveTranslationSource(originalArtist, originalTitle);
    NSArray<NSString *> *providers = TLResolvedTranslationProviders(originalArtist, originalTitle);
    BOOL allowNetEase = [providers containsObject:@"netease"];
    BOOL allowQQ = [providers containsObject:@"qq"];

    NSDictionary *catalogIdentity = nil;
    BOOL hasCatalogDuration = NO;
    NSString *fallbackTitle = nil;
    NSString *fallbackArtist = nil;
    if (appleMusicID.length > 0) {
        catalogIdentity = [TLTrackIdentityResolver identityForAppleMusicID:appleMusicID
                                                                    timeout:1.2];
        if (catalogIdentity) {
            TLMatchTrace(@"identity.id appleID=%@ storefront=%@ title=«%@» artist=«%@» durationMs=%@",
                         appleMusicID, catalogIdentity[@"storefront"] ?: @"?",
                         catalogIdentity[@"title"] ?: @"", catalogIdentity[@"artist"] ?: @"",
                         catalogIdentity[@"durationMs"] ?: @0);
            double catalogDuration = [catalogIdentity[@"durationMs"] doubleValue] / 1000.0;
            if (catalogDuration > 0) {
                hasCatalogDuration = YES;
                if (duration <= 0 || fabs(catalogDuration - duration) > 1.5) {
                    double oldDuration = duration;
                    duration = catalogDuration;
                    TLMatchTrace(@"identity.duration seconds=%.3f was=%.3f", duration, oldDuration);
                }
            }
            NSString *catalogTitle = TLString(catalogIdentity[@"title"]);
            NSString *catalogArtist = TLString(catalogIdentity[@"artist"]);
            NSString *catalogAlbum = TLString(catalogIdentity[@"album"]);
            if (TLContainsCJK(originalTitle) && !TLContainsCJK(catalogTitle)) {
                // Keep native CJK/Kana title primary when another storefront
                // returns a localized English title (e.g. us storefront).
                fallbackTitle = catalogTitle;
                fallbackArtist = catalogArtist;
            } else if (catalogTitle.length > 0 && catalogArtist.length > 0) {
                fallbackTitle = originalTitle;
                fallbackArtist = originalArtist;
                title = catalogTitle;
                artist = catalogArtist;
            }
            if (catalogAlbum.length > 0) {
                album = catalogAlbum;
            }
        } else {
            TLMatchTrace(@"identity.id.miss appleID=%@", appleMusicID);
        }
    }

    if (allowNetEase) {
        NSDictionary *albumTrack =
            [TLAlbumResolver completedTrackForArtist:artist
                                               title:title
                                            duration:duration
                                            provider:@"netease"];
        if (albumTrack) {
            NSArray<TLTLyricLine *> *lines =
                TLNetEaseLyrics(TLLongLong(albumTrack[@"id"]));
            if (TLHasUsableLines(lines) && TLHasAnyTranslation(lines)) {
                TLMatchTrace(@"album.hit provider=netease id=%@ lines=%lu",
                             albumTrack[@"id"], (unsigned long)lines.count);
                return lines;
            }
            TLMatchTrace(@"album.miss provider=netease id=%@ usable=%d translated=%d",
                         albumTrack[@"id"], TLHasUsableLines(lines),
                         TLHasAnyTranslation(lines));
        }
    }
    if (allowQQ) {
        NSDictionary *albumTrack =
            [TLAlbumResolver completedTrackForArtist:artist
                                               title:title
                                            duration:duration
                                            provider:@"qq"];
        if (albumTrack) {
            NSArray<TLTLyricLine *> *lines =
                TLQQLyrics(TLString(albumTrack[@"id"]));
            if (TLHasUsableLines(lines) && TLHasAnyTranslation(lines)) {
                TLMatchTrace(@"album.hit provider=qq id=%@ lines=%lu",
                             albumTrack[@"id"], (unsigned long)lines.count);
                return lines;
            }
            TLMatchTrace(@"album.miss provider=qq id=%@ usable=%d translated=%d",
                         albumTrack[@"id"], TLHasUsableLines(lines),
                         TLHasAnyTranslation(lines));
        }
    }
    @synchronized (TLStateLock) {
        NSArray *reference = TLReferenceLyrics[TLReferenceKey(originalArtist, originalTitle)];
        if (reference) {
            TLReferenceLyrics[TLReferenceKey(artist, title)] = reference;
            if (fallbackTitle.length > 0 && fallbackArtist.length > 0) {
                TLReferenceLyrics[TLReferenceKey(fallbackArtist, fallbackTitle)] = reference;
            }
        }
    }

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *raceIdentities = [NSMutableArray array];
    if (title.length > 0 || artist.length > 0) {
        [raceIdentities addObject:@{@"title": title ?: @"", @"artist": artist ?: @""}];
    }
    BOOL hasFallbackSearch = fallbackTitle.length > 0 && fallbackArtist.length > 0 &&
        (![[TLTitleIdentityKey(fallbackTitle) lowercaseString]
            isEqualToString:[TLTitleIdentityKey(title) lowercaseString]] ||
         ![[TLNormalize(fallbackArtist) lowercaseString]
            isEqualToString:[TLNormalize(artist) lowercaseString]]);
    if (hasFallbackSearch) {
        [raceIdentities addObject:@{@"title": fallbackTitle, @"artist": fallbackArtist}];
    }

    TLMatchTrace(@"translations.begin source=%@ providers=[%@] fast=%d identities=%lu title=«%@» artist=«%@» dur=%.3f",
                 source, [providers componentsJoinedByString:@","],
                 TLPreferenceBool(TLKeyFastTranslationSearch, NO) ? 1 : 0,
                 (unsigned long)raceIdentities.count,
                 title ?: @"", artist ?: @"", duration);

    NSArray<TLTLyricLine *> *raced = TLRaceTranslationsForIdentities(
        raceIdentities, providers, duration, source, @"translations.hit");
    if (raced) {
        return raced;
    }

    NSDictionary *identity = (!catalogIdentity ||
        (!hasFallbackSearch && ![catalogIdentity[@"storefront"] isEqual:@"jp"]))
        ? [TLTrackIdentityResolver identityForArtist:artist title:title album:album
                                            duration:duration timeout:0.9]
        : catalogIdentity;
    double identityDuration = [identity[@"durationMs"] doubleValue] / 1000.0;
    if (identity != catalogIdentity && !hasCatalogDuration && identityDuration > 0 &&
        (duration <= 0 || (identityDuration > duration + 1.5 && identityDuration - duration <= 30.0))) {
        double oldDuration = duration;
        duration = identityDuration;
        TLMatchTrace(@"identity.duration seconds=%.3f was=%.3f", duration, oldDuration);
    }
    NSString *identityTitle = TLString(identity[@"title"]);
    NSString *identityArtist = TLString(identity[@"artist"]);
    BOOL hasLocalizedIdentity = !hasFallbackSearch && identityTitle.length > 0 && identityArtist.length > 0 &&
        (![[TLTitleIdentityKey(identityTitle) lowercaseString]
            isEqualToString:[TLTitleIdentityKey(title) lowercaseString]] ||
         ![[TLNormalize(identityArtist) lowercaseString]
            isEqualToString:[TLNormalize(artist) lowercaseString]]);
    if (hasLocalizedIdentity) {
        TLMatchTrace(@"identity.bridge appleID=%@ title=«%@» artist=«%@» album=«%@» durationMs=%lld score=%@",
                     identity[@"appleMusicID"] ?: @"?",
                     identityTitle, identityArtist, TLString(identity[@"album"]),
                     TLLongLong(identity[@"durationMs"]), identity[@"score"] ?: @0);
        @synchronized (TLStateLock) {
            NSArray *reference = TLReferenceLyrics[TLReferenceKey(originalArtist, originalTitle)];
            if (reference) TLReferenceLyrics[TLReferenceKey(identityArtist, identityTitle)] = reference;
        }
        NSArray<TLTLyricLine *> *localizedLines = TLRaceTranslationsForIdentities(
            @[@{@"title": identityTitle, @"artist": identityArtist}],
            providers, duration, source, @"identity.hit");
        if (localizedLines) {
            return localizedLines;
        }
        TLMatchTrace(@"identity.miss title=«%@» artist=«%@»",
                     identityTitle, identityArtist);
    } else if (identity) {
        TLMatchTrace(@"identity.same title=«%@» artist=«%@» score=%@",
                     identityTitle, identityArtist, identity[@"score"] ?: @0);
    } else {
        TLMatchTrace(@"identity.none title=«%@» artist=«%@» dur=%.3f",
                     title ?: @"", artist ?: @"", duration);
    }
    TLMatchTrace(@"translations.miss source=%@ title=«%@» artist=«%@»",
                 source, originalTitle ?: @"", originalArtist ?: @"");
    TLRecordMatchDiagnostics(originalArtist, originalTitle, @{
        @"state": @"unmatched",
        @"provider": source ?: @"auto",
    });
    return nil;
}

// MARK: - Cache

static NSString *TLTranslationSourcePreference(void) {
    static NSString *cached;
    static NSTimeInterval cachedAt = 0;
    static NSLock *lock;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSLock alloc] init];
    });

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    [lock lock];
    NSString *value = cached;
    BOOL fresh = value.length > 0 && now - cachedAt < 2.0;
    [lock unlock];
    if (fresh) {
        return value;
    }

    NSString *source = nil;
    NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    if ([preferences isKindOfClass:[NSDictionary class]]) {
        NSArray *order = preferences[@"TranslationSourceOrder"];
        if ([order isKindOfClass:[NSArray class]] && [order.firstObject isKindOfClass:[NSString class]]) source = order.firstObject;
        id raw = preferences[TLKeyTranslationSource];
        if (source.length == 0 && [raw isKindOfClass:[NSString class]]) {
            source = raw;
        }
    }
    if (![source isEqualToString:@"netease"] && ![source isEqualToString:@"qq"]) {
        source = @"netease";
    }

    [lock lock];
    cached = source;
    cachedAt = now;
    [lock unlock];
    return source;
}

static NSString *TLCacheKey(NSString *artist, NSString *title, double duration) {
    // Called for every visible lyric line on every layout pass, so keep the
    // normalized identity and the source preference out of the hot path.
    static NSMutableDictionary<NSString *, NSString *> *memo;
    static NSLock *memoLock;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        memo = [NSMutableDictionary dictionary];
        memoLock = [[NSLock alloc] init];
    });
    long long bucket = duration > 0 ? (long long)floor(duration / 5.0) : 0;
    NSString *effectiveSource = TLEffectiveTranslationSource(artist, title);
    NSString *raw = [NSString stringWithFormat:@"%@\x1f%@\x1f%lld\x1f%@\x1f%@",
                     artist ?: @"", title ?: @"", bucket,
                     effectiveSource, kTLTranslationCacheVersion];
    [memoLock lock];
    NSString *cachedKey = memo[raw];
    [memoLock unlock];
    if (cachedKey) {
        return cachedKey;
    }

    NSString *titleKey = TLTitleIdentityKey(title);
    if (titleKey.length == 0) {
        return nil;
    }
    NSString *artistKey = TLNormalize(artist);
    NSString *key = [NSString stringWithFormat:@"%@|%@|%lld|%@|%@",
                     artistKey, titleKey, bucket,
                     effectiveSource, kTLTranslationCacheVersion];
    [memoLock lock];
    if (memo.count >= 16) {
        [memo removeAllObjects];
    }
    memo[raw] = key;
    [memoLock unlock];
    return key;
}

/// Cache key that ignores duration. Used when one caller has duration 0
/// (preload/metadata not ready) and another has the real duration.
static NSString *TLDurationlessKey(NSString *artist, NSString *title) {
    NSString *titleKey = TLTitleIdentityKey(title);
    if (titleKey.length == 0) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@|%@|durationless|%@|%@",
            TLNormalize(artist), titleKey,
            TLEffectiveTranslationSource(artist, title), kTLTranslationCacheVersion];
}

static NSString *TLSHA1(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSString *TLCacheDirectory(void) {
    // Shared with the Settings panel so the displayed path and the clear
    // button always target the directory the tweak actually writes.
    return TLTranslationCacheDirectory();
}

static NSString *TLCachePath(NSString *key) {
    return [TLCacheDirectory() stringByAppendingPathComponent:
            [TLSHA1(key) stringByAppendingPathExtension:@"json"]];
}

static NSDictionary *TLLoadCacheRecord(NSString *key) {
    if (key.length == 0) {
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfFile:TLCachePath(key)];
    if (data.length == 0) {
        return nil;
    }
    id root = TLJSON(data);
    if (![root isKindOfClass:[NSDictionary class]] ||
        [root[@"version"] integerValue] != 1 ||
        ![root[@"lines"] isKindOfClass:[NSArray class]]) {
        return nil;
    }
    return root;
}

static NSArray<TLTLyricLine *> *TLLoadDisk(NSString *key) {
    NSDictionary *root = TLLoadCacheRecord(key);
    if (!root) return nil;
    NSArray *encoded = root[@"lines"];
    NSMutableArray<TLTLyricLine *> *lines = [NSMutableArray array];
    for (NSDictionary *entry in encoded) {
        if (![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        TLTLyricLine *line = [[TLTLyricLine alloc] init];
        line.time = [entry[@"t"] doubleValue];
        line.original = TLString(entry[@"o"]);
        line.translated = TLString(entry[@"tr"]);
        if (line.original.length > 0) {
            [lines addObject:line];
        }
    }
    return TLHasUsableLines(lines) ? lines : nil;
}

static void TLTrimCache(void) {
    NSString *directory = TLCacheDirectory();
    if (directory.length == 0) {
        return;
    }
    NSFileManager *manager = [NSFileManager defaultManager];
    NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath:directory error:NULL];
    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
    unsigned long long total = 0;
    for (NSString *name in names) {
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
        if (![attributes[NSFileType] isEqualToString:NSFileTypeRegular]) {
            continue;
        }
        unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
        total += size;
        [files addObject:@{
            @"path": path,
            @"size": @(size),
            @"date": attributes[NSFileModificationDate] ?: [NSDate distantPast],
        }];
    }

    const unsigned long long limit = 32ULL * 1024ULL * 1024ULL;
    if (total <= limit) {
        return;
    }
    [files sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        return [left[@"date"] compare:right[@"date"]];
    }];
    for (NSDictionary *entry in files) {
        if (total <= limit) {
            break;
        }
        if ([manager removeItemAtPath:entry[@"path"] error:NULL]) {
            total -= [entry[@"size"] unsignedLongLongValue];
            TLTLog(@"cache evict %@", entry[@"path"]);
        }
    }
}

static void TLWriteDisk(NSString *key, NSArray<TLTLyricLine *> *lines,
                        NSString *artist, NSString *title, double duration,
                        NSString *provider) {
    NSMutableArray *encoded = [NSMutableArray arrayWithCapacity:lines.count];
    for (TLTLyricLine *line in lines) {
        [encoded addObject:@{
            @"t": @(line.time),
            @"o": line.original ?: @"",
            @"tr": line.translated ?: @"",
        }];
    }
    NSDictionary *root = @{
        @"version": @1,
        @"artist": artist ?: @"",
        @"title": title ?: @"",
        @"duration": @(duration),
        @"provider": provider ?: @"",
        @"fetchedAt": @([[NSDate date] timeIntervalSince1970]),
        @"lines": encoded,
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:NULL];
    if (!data) {
        return;
    }
    NSString *path = TLCachePath(key);
    NSError *error = nil;
    if ([data writeToFile:path options:NSDataWritingAtomic error:&error]) {
        TLTLog(@"cache write %@", path);
        TLTrimCache();
    } else {
        TLTLog(@"cache write failed path=%@ error=%@", path, error.localizedDescription);
    }
}

static NSString *TLNegativeCachePath(NSString *key) {
    if (key.length == 0) {
        return nil;
    }
    NSString *dir = [TLTranslationCacheDirectory() stringByAppendingPathComponent:@"no-translation"];
    if (dir.length == 0) {
        return nil;
    }
    NSData *data = [key dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return [dir stringByAppendingPathComponent:[hex stringByAppendingPathExtension:@"plist"]];
}

static BOOL TLHasNegativeCacheMarkerForKey(NSString *key, NSString *source) {
    if (key.length == 0 || source.length == 0) {
        return NO;
    }
    @synchronized (TLStateLock) {
        if ([TLNegativeMemoryCache[key] isEqualToString:source]) {
            return YES;
        }
    }
    NSString *path = TLNegativeCachePath(key);
    if (path.length == 0) {
        return NO;
    }
    NSDictionary *marker = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![marker isKindOfClass:[NSDictionary class]] ||
        ![marker[@"noTranslation"] boolValue] ||
        ![marker[@"source"] isKindOfClass:[NSString class]] ||
        ![marker[@"source"] isEqualToString:source]) {
        return NO;
    }
    NSTimeInterval createdAt = [marker[@"createdAt"] respondsToSelector:@selector(doubleValue)]
        ? [marker[@"createdAt"] doubleValue] : 0;
    if (createdAt <= 0 || [[NSDate date] timeIntervalSince1970] - createdAt > kTLNegativeCacheTTL) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
        return NO;
    }
    @synchronized (TLStateLock) {
        if (TLNegativeMemoryCache.count >= 256) {
            [TLNegativeMemoryCache removeAllObjects];
        }
        TLNegativeMemoryCache[key] = source;
    }
    return YES;
}

static BOOL TLHasNegativeCacheMarker(NSString *key, NSString *durationlessKey, NSString *source) {
    return TLHasNegativeCacheMarkerForKey(key, source) ||
        (durationlessKey.length > 0 && ![durationlessKey isEqualToString:key] &&
         TLHasNegativeCacheMarkerForKey(durationlessKey, source));
}

static void TLWriteNegativeCacheMarker(NSString *key, NSString *artist, NSString *title,
                                       double duration, NSString *source) {
    if (key.length == 0 || source.length == 0) {
        return;
    }
    @synchronized (TLStateLock) {
        if (TLNegativeMemoryCache.count >= 256) {
            [TLNegativeMemoryCache removeAllObjects];
        }
        TLNegativeMemoryCache[key] = source;
    }
    NSString *path = TLNegativeCachePath(key);
    if (path.length == 0) {
        return;
    }
    [[NSFileManager defaultManager]
        createDirectoryAtPath:[path stringByDeletingLastPathComponent]
  withIntermediateDirectories:YES
                   attributes:nil
                        error:NULL];
    NSDictionary *marker = @{
        @"noTranslation": @YES,
        @"artist": artist ?: @"",
        @"title": title ?: @"",
        @"duration": @(duration),
        @"source": source,
        @"createdAt": @([[NSDate date] timeIntervalSince1970]),
    };
    [marker writeToFile:path atomically:YES];
}

static void TLRemoveNegativeCacheMarker(NSString *key) {
    if (key.length == 0) {
        return;
    }
    @synchronized (TLStateLock) {
        [TLNegativeMemoryCache removeObjectForKey:key];
    }
    NSString *path = TLNegativeCachePath(key);
    if (path.length > 0) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    }
}

static NSArray<TLTLyricLine *> *TLCachedLines(NSString *key) {
    @synchronized (TLStateLock) {
        NSArray<TLTLyricLine *> *cached = TLMemoryCache[key];
        if (cached) {
            return cached;
        }
    }
    NSArray<TLTLyricLine *> *lines = TLLoadDisk(key);
    if (lines) {
        for (TLTLyricLine *line in lines) {
            if (line.original.length > 0) {
                line.normalizedOriginal = TLNormalize(line.original);
            }
        }
        @synchronized (TLStateLock) {
            if (TLMemoryCache.count >= 32) {
                NSString *oldest = TLMemoryCache.allKeys.firstObject;
                if (oldest) {
                    TLMemoryCache[oldest] = nil;
                }
            }
            TLMemoryCache[key] = lines;
        }
        TLInvalidateQueryMemo();
    }
    return lines;
}

// MARK: - Alignment

static NSArray *TLAlignLines(NSArray<TLTLyricLine *> *lines,
                             NSArray<NSNumber *> *times) {
    if (lines.count == 0 || times.count == 0) {
        return nil;
    }

    // One-shot alignment report per song shape. Keeps the first lines visible
    // in the preload log so untranslated intro lines can be explained.
    static NSMutableSet<NSString *> *alignLogged;
    static NSLock *alignLock;
    static dispatch_once_t alignOnce;
    dispatch_once(&alignOnce, ^{
        alignLogged = [NSMutableSet set];
        alignLock = [[NSLock alloc] init];
    });
    NSString *signature = [NSString stringWithFormat:@"%lu|%.2f|%lu",
                           (unsigned long)times.count,
                           times.firstObject.doubleValue,
                           (unsigned long)lines.count];
    [alignLock lock];
    BOOL logAlign = ![alignLogged containsObject:signature];
    if (logAlign) {
        if (alignLogged.count >= 32) {
            [alignLogged removeAllObjects];
        }
        [alignLogged addObject:signature];
    }
    [alignLock unlock];
    if (logAlign) {
        TLTLog(@"align start times=%lu lines=%lu first=%.2f",
               (unsigned long)times.count, (unsigned long)lines.count,
               times.firstObject.doubleValue);
    }

    double offset = 0.0;
    NSUInteger directMatches = 0;
    for (NSNumber *number in times) {
        double time = number.doubleValue;
        if (time < 0) {
            continue;
        }
        for (TLTLyricLine *line in lines) {
            if (line.translated.length > 0 && fabs(line.time - time) <= 0.75) {
                directMatches++;
                break;
            }
        }
    }
    if (directMatches * 2 < times.count) {
        // Apple's TTML and the provider's LRC can have a small global shift.
        NSUInteger bestMatches = directMatches;
        for (int step = -20; step <= 20; step++) {
            double candidateOffset = step * 0.1;
            NSUInteger matches = 0;
            for (NSNumber *number in times) {
                double time = number.doubleValue + candidateOffset;
                if (time < 0) {
                    continue;
                }
                for (TLTLyricLine *line in lines) {
                    if (line.translated.length > 0 && fabs(line.time - time) <= 0.5) {
                        matches++;
                        break;
                    }
                }
            }
            if (matches > bestMatches) {
                bestMatches = matches;
                offset = candidateOffset;
            }
        }
    }

    TLMatchTrace(@"align times=%lu lines=%lu direct=%lu offset=%.1f",
                 (unsigned long)times.count, (unsigned long)lines.count,
                 (unsigned long)directMatches, offset);

    NSMutableArray *translations = [NSMutableArray arrayWithCapacity:times.count];
    BOOL any = NO;
    BOOL indexFallback = llabs((long long)times.count - (long long)lines.count) <= 2;
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < times.count; i++) {
        double time = times[i].doubleValue + offset;
        TLTLyricLine *best = nil;
        NSUInteger bestIndex = NSNotFound;
        if (time >= 0) {
            double bestDelta = 0.75;
            for (NSUInteger j = 0; j < lines.count; j++) {
                if ([used containsIndex:j]) {
                    continue;
                }
                TLTLyricLine *line = lines[j];
                if (line.translated.length == 0) {
                    continue;
                }
                double delta = fabs(line.time - time);
                if (delta <= bestDelta) {
                    bestDelta = delta;
                    best = line;
                    bestIndex = j;
                }
            }
        }
        if (!best && indexFallback && i < lines.count &&
            lines[i].translated.length > 0 && ![used containsIndex:i] &&
            fabs(lines[i].time - time) <= 3.0) {
            best = lines[i];
            bestIndex = i;
        }
        if (bestIndex != NSNotFound) {
            [used addIndex:bestIndex];
        }
        NSString *translation = best.translated.length > 0 ? best.translated : nil;
        if (logAlign && i < 8) {
            TLTLog(@"align[%lu] t=%.2f offset=%.1f match=%@ lineT=%.2f orig=«%@» trans=«%@»",
                   (unsigned long)i, times[i].doubleValue, offset,
                   best ? @"yes" : @"no", best ? best.time : -1.0,
                   best.original ?: @"", translation ?: @"");
        }
        if (translation) {
            any = YES;
            [translations addObject:translation];
        } else {
            [translations addObject:[NSNull null]];
        }
    }
    TLMatchTrace(@"align.done times=%lu translations=%lu any=%d",
                 (unsigned long)times.count, (unsigned long)translations.count,
                 any);
    return any ? translations : nil;
}

// MARK: - Public API

@implementation TLTranslator

+ (void)registerReferenceTTML:(NSString *)ttml artist:(NSString *)artist title:(NSString *)title {
    TLEnsureInitialized();
    NSArray *lines = [TLTTML originalLineEvidenceInTTML:ttml];
    if (!lines.count) return;
    @synchronized (TLStateLock) {
        if (TLReferenceLyrics.count >= 64) [TLReferenceLyrics removeAllObjects];
        TLReferenceLyrics[TLReferenceKey(artist, title)] = lines;
    }
}


+ (void)prefetchForArtist:(NSString *)artist
                    title:(NSString *)title
                 duration:(double)duration {
    [self prefetchForArtist:artist title:title album:nil duration:duration completion:nil];
}

+ (void)prefetchForArtist:(NSString *)artist
                    title:(NSString *)title
                 duration:(double)duration
               completion:(void (^)(BOOL))completion {
    [self prefetchForArtist:artist title:title album:nil duration:duration
                 completion:completion];
}

+ (void)prefetchForArtist:(NSString *)artist
                    title:(NSString *)title
                    album:(NSString *)album
                 duration:(double)duration
               completion:(void (^)(BOOL))completion {
    [self prefetchForArtist:artist title:title album:album appleMusicID:nil
                   duration:duration completion:completion];
}

+ (void)prefetchForArtist:(NSString *)artist
                    title:(NSString *)title
                    album:(NSString *)album
             appleMusicID:(NSString *)appleMusicID
                 duration:(double)duration
               completion:(void (^)(BOOL))completion {
    TLEnsureInitialized();
    NSString *key = TLCacheKey(artist, title, duration);
    NSString *durationlessKey = TLDurationlessKey(artist, title);
    void (^copiedCompletion)(BOOL) = completion ? [completion copy] : nil;
    if (key.length == 0) {
        if (copiedCompletion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                copiedCompletion(NO);
            });
        }
        return;
    }

    NSString *effectiveSource = TLEffectiveTranslationSource(artist, title);
    BOOL shouldStart = NO;
    NSUInteger inFlightCount = 0;
    NSTimeInterval enqueuedAt = [NSDate timeIntervalSinceReferenceDate];
    @synchronized (TLStateLock) {
        NSArray<TLTLyricLine *> *cached = TLMemoryCache[key];
        if (!cached && durationlessKey.length > 0) {
            cached = TLDurationlessCache[durationlessKey];
            if (cached) {
                TLMemoryCache[key] = cached;
            }
        }
        if (cached) {
            TLTLog(@"prefetch mem-hit title=«%@» dur=%.1f lines=%lu",
                   title ?: @"", duration, (unsigned long)cached.count);
            if (copiedCompletion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    copiedCompletion(YES);
                });
            }
            return;
        }
    }
    if (TLHasNegativeCacheMarker(key, durationlessKey, effectiveSource)) {
        TLTLog(@"prefetch neg-hit title=«%@» source=%@ dur=%.1f",
               title ?: @"", effectiveSource ?: @"", duration);
        if (copiedCompletion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                copiedCompletion(NO);
            });
        }
        return;
    }
    @synchronized (TLStateLock) {
        NSMutableArray *waiters = TLCompletionBlocks[key];
        if ([TLInFlight containsObject:key]) {
            if (copiedCompletion) {
                if (!waiters) {
                    waiters = [NSMutableArray array];
                    TLCompletionBlocks[key] = waiters;
                }
                [waiters addObject:copiedCompletion];
            }
            TLTLog(@"prefetch join-inflight title=«%@» dur=%.1f waiters=%lu totalInFlight=%lu",
                   title ?: @"", duration, (unsigned long)waiters.count,
                   (unsigned long)TLInFlight.count);
            return;
        }
        [TLInFlight addObject:key];
        inFlightCount = TLInFlight.count;
        waiters = [NSMutableArray array];
        if (copiedCompletion) {
            [waiters addObject:copiedCompletion];
        }
        TLCompletionBlocks[key] = waiters;
        shouldStart = YES;
    }
    if (!shouldStart) {
        return;
    }

    TLTLog(@"prefetch start source=%@ title=«%@» artist=«%@» dur=%.1f totalInFlight=%lu",
           TLTranslationSourcePreference(), title ?: @"", artist ?: @"", duration,
           (unsigned long)inFlightCount);
    dispatch_async(TLWorkQueue, ^{
        NSTimeInterval workStartedAt = [NSDate timeIntervalSinceReferenceDate];
        double queueDelayMs = (workStartedAt - enqueuedAt) * 1000.0;
        NSArray<TLTLyricLine *> *lines = TLLoadDisk(key);
        if (!lines && durationlessKey.length > 0) {
            lines = TLLoadDisk(durationlessKey);
        }
        BOOL diskHit = lines != nil;
        double fetchMs = 0.0;
        if (!lines) {
            NSTimeInterval fetchStart = [NSDate timeIntervalSinceReferenceDate];
            [NSThread.currentThread.threadDictionary removeObjectForKey:@"TLTranslationMatchReceipt"];
            lines = TLFetchTranslations(artist, title, album, appleMusicID, duration);
            fetchMs = ([NSDate timeIntervalSinceReferenceDate] - fetchStart) * 1000.0;
            if (lines) {
                NSDictionary *receipt = NSThread.currentThread.threadDictionary[@"TLTranslationMatchReceipt"];
                if (receipt) TLRecordMatchDiagnostics(artist, title, receipt);
                NSString *provider = [receipt[@"provider"] isKindOfClass:[NSString class]]
                    ? receipt[@"provider"]
                    : TLEffectiveTranslationSource(artist, title);
                TLWriteDisk(key, lines, artist, title, duration, provider);
                if (durationlessKey.length > 0 &&
                    ![durationlessKey isEqualToString:key]) {
                    TLWriteDisk(durationlessKey, lines, artist, title, duration, provider);
                }
                TLRemoveNegativeCacheMarker(key);
                if (durationlessKey.length > 0 && ![durationlessKey isEqualToString:key]) {
                    TLRemoveNegativeCacheMarker(durationlessKey);
                }
            } else {
                TLWriteNegativeCacheMarker(key, artist, title, duration, effectiveSource);
                if (durationlessKey.length > 0 && ![durationlessKey isEqualToString:key]) {
                    TLWriteNegativeCacheMarker(durationlessKey, artist, title, duration, effectiveSource);
                }
                TLTLog(@"prefetch neg-write title=«%@» source=%@ dur=%.1f",
                       title ?: @"", effectiveSource ?: @"", duration);
            }
        }
        NSMutableArray *waiters = nil;
        NSUInteger inFlightLeft = 0;
        if (lines) {
            for (TLTLyricLine *line in lines) {
                if (line.original.length > 0) {
                    line.normalizedOriginal = TLNormalize(line.original);
                }
            }
        }
        @synchronized (TLStateLock) {
            if (lines) {
                if (TLMemoryCache.count >= 32) {
                    NSString *oldest = TLMemoryCache.allKeys.firstObject;
                    if (oldest) {
                        TLMemoryCache[oldest] = nil;
                    }
                }
                TLMemoryCache[key] = lines;
                if (durationlessKey.length > 0) {
                    if (TLDurationlessCache.count >= 32) {
                        [TLDurationlessCache removeAllObjects];
                    }
                    TLDurationlessCache[durationlessKey] = lines;
                }
            }
            waiters = TLCompletionBlocks[key];
            [TLCompletionBlocks removeObjectForKey:key];
            [TLInFlight removeObject:key];
            inFlightLeft = TLInFlight.count;
        }
        if (lines) {
            TLInvalidateQueryMemo();
        }
        BOOL ready = lines != nil;
        NSTimeInterval workDoneAt = [NSDate timeIntervalSinceReferenceDate];
        double totalMs = (workDoneAt - enqueuedAt) * 1000.0;
        if (waiters.count > 0) {
            NSArray *callbacks = [waiters copy];
            NSString *cbTitle = [title copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                double mainDelayMs = ([NSDate timeIntervalSinceReferenceDate] - workDoneAt) * 1000.0;
                TLTLog(@"prefetch callbacks-fired title=«%@» ready=%d count=%lu mainDelayMs=%.1f",
                       cbTitle ?: @"", ready ? 1 : 0, (unsigned long)callbacks.count, mainDelayMs);
                for (void (^block)(BOOL) in callbacks) {
                    block(ready);
                }
            });
        }
        TLTLog(@"prefetch %@ title=«%@» lines=%lu diskHit=%d queueMs=%.1f fetchMs=%.1f totalMs=%.1f waiters=%lu inFlightLeft=%lu",
               ready ? @"done" : @"miss", title ?: @"", (unsigned long)lines.count,
               diskHit ? 1 : 0, queueDelayMs, fetchMs, totalMs,
               (unsigned long)waiters.count, (unsigned long)inFlightLeft);
    });
}

+ (NSArray *)translationsForLineTimes:(NSArray<NSNumber *> *)times
                               artist:(NSString *)artist
                                title:(NSString *)title
                             duration:(double)duration {
    TLEnsureInitialized();
    if (times.count == 0) {
        return nil;
    }
    NSString *key = TLCacheKey(artist, title, duration);
    if (key.length == 0) {
        return nil;
    }
    NSArray<TLTLyricLine *> *lines = TLCachedLines(key);
    BOOL keyHit = lines != nil;
    BOOL dur0Hit = NO;
    if (!lines) {
        NSString *durationlessKey = TLDurationlessKey(artist, title);
        if (durationlessKey.length > 0) {
            lines = TLCachedLines(durationlessKey);
            dur0Hit = lines != nil;
        }
    }
    NSArray *aligned = lines ? TLAlignLines(lines, times) : nil;
    if (TLLoggingEnabled()) {
        TLMatchTrace(@"diag.trans.lookup title=«%@» source=%@ dur=%.1f keyHit=%d dur0Hit=%d lines=%lu times=%lu firstL=%.2f firstT=%.2f aligned=%d",
                     title ?: @"", TLEffectiveTranslationSource(artist, title),
                     duration, keyHit, dur0Hit,
                     (unsigned long)lines.count, (unsigned long)times.count,
                     lines.firstObject ? lines.firstObject.time : -1.0,
                     times.firstObject ? times.firstObject.doubleValue : -1.0,
                     aligned != nil);
    }
    return aligned;
}

/// Apple's static lyrics view sometimes joins several source lines into one
/// label ("夜が明けたら花が咲いて" + "東の空へ登り出す"). Match the whole label
/// against a run of consecutive provider lines and join their translations.
static NSString *TLCombinedTranslation(NSString *normalizedTarget,
                                       NSArray<TLTLyricLine *> *lines) {
    if (normalizedTarget.length == 0) {
        return nil;
    }
    NSUInteger count = lines.count;
    for (NSUInteger start = 0; start < count; start++) {
        if (lines[start].translated.length == 0) {
            continue;
        }
        NSMutableString *accumulated = [NSMutableString string];
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (NSUInteger i = start; i < count && parts.count < 6; i++) {
            NSString *normalized = lines[i].normalizedOriginal;
            if (normalized.length == 0 || lines[i].translated.length == 0) {
                break;
            }
            [accumulated appendString:normalized];
            [parts addObject:lines[i].translated];
            if ([accumulated isEqualToString:normalizedTarget]) {
                return parts.count >= 2
                    ? [parts componentsJoinedByString:@" "] : nil;
            }
            if (![normalizedTarget hasPrefix:accumulated]) {
                break;
            }
        }
    }
    return nil;
}

+ (NSString *)translationForOriginalLine:(NSString *)line
                                  artist:(NSString *)artist
                                   title:(NSString *)title
                                duration:(double)duration {
    TLEnsureInitialized();
    NSString *trimmed = [line stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return nil;
    }
    NSString *key = TLCacheKey(artist, title, duration);
    if (key.length == 0) {
        return nil;
    }
    NSString *memoKey = [NSString stringWithFormat:@"%llu\x1f%@\x1f%@",
                         (unsigned long long)TLTranslationGeneration, key, trimmed];
    [TLQueryMemoLock lock];
    id memoized = TLQueryMemo[memoKey];
    [TLQueryMemoLock unlock];
    if (memoized) {
        return memoized == [NSNull null] ? nil : memoized;
    }

    NSArray<TLTLyricLine *> *lines = TLCachedLines(key);
    if (!lines) {
        NSString *durationlessKey = TLDurationlessKey(artist, title);
        if (durationlessKey.length > 0) {
            lines = TLCachedLines(durationlessKey);
        }
    }
    if (!lines) {
        return nil;
    }

    NSString *result = nil;
    for (TLTLyricLine *entry in lines) {
        if (entry.translated.length > 0 && [entry.original isEqualToString:trimmed]) {
            result = entry.translated;
            break;
        }
    }
    NSString *normalized = nil;
    if (!result) {
        normalized = TLNormalize(trimmed);
        for (TLTLyricLine *entry in lines) {
            if (entry.translated.length > 0 &&
                [entry.normalizedOriginal ?: @"" isEqualToString:normalized]) {
                result = entry.translated;
                break;
            }
        }
    }
    if (!result) {
        result = TLCombinedTranslation(normalized, lines);
    }
    if (!result) {
        double bestScore = 0.9;
        for (TLTLyricLine *entry in lines) {
            if (entry.translated.length == 0) {
                continue;
            }
            double score = TLTextSimilarity(trimmed, entry.original);
            if (score > bestScore) {
                bestScore = score;
                result = entry.translated;
            }
        }
    }

    [TLQueryMemoLock lock];
    if (TLQueryMemo.count >= 512) {
        [TLQueryMemo removeAllObjects];
    }
    TLQueryMemo[memoKey] = result ?: [NSNull null];
    [TLQueryMemoLock unlock];
    return result;
}

+ (BOOL)hasCachedTranslationForArtist:(NSString *)artist
                                title:(NSString *)title
                             duration:(double)duration {
    TLEnsureInitialized();
    NSString *key = TLCacheKey(artist, title, duration);
    if (key.length > 0 && TLCachedLines(key)) {
        return YES;
    }
    NSString *durationlessKey = TLDurationlessKey(artist, title);
    return durationlessKey.length > 0 && TLCachedLines(durationlessKey) != nil;
}

+ (BOOL)hasNegativeCacheForArtist:(NSString *)artist
                            title:(NSString *)title
                         duration:(double)duration {
    TLEnsureInitialized();
    NSString *key = TLCacheKey(artist, title, duration);
    NSString *durationlessKey = TLDurationlessKey(artist, title);
    if (key.length == 0 && durationlessKey.length == 0) {
        return NO;
    }
    NSString *effectiveSource = TLEffectiveTranslationSource(artist, title);
    return TLHasNegativeCacheMarker(key, durationlessKey, effectiveSource);
}

+ (void)clearMemoryCache {
    TLEnsureInitialized();
    @synchronized (TLStateLock) {
        [TLMemoryCache removeAllObjects];
        [TLDurationlessCache removeAllObjects];
        [TLNegativeMemoryCache removeAllObjects];
        [TLReferenceLyrics removeAllObjects];
    }
    [TLMatchDiagnosticsLock lock];
    [TLMatchDiagnostics removeAllObjects];
    [TLMatchDiagnosticsLock unlock];
    TLInvalidateQueryMemo();
}

+ (NSDictionary<NSString *,id> *)diagnosticForArtist:(NSString *)artist
                                                title:(NSString *)title
                                             duration:(double)duration {
    BOOL cached = [self hasCachedTranslationForArtist:artist title:title duration:duration];
    NSString *source = TLEffectiveTranslationSource(artist, title);
    NSString *cacheKey = TLCacheKey(artist, title, duration);
    NSString *durationlessKey = TLDurationlessKey(artist, title);
    NSString *key = TLMatchDiagnosticsKey(artist, title);
    NSDictionary *match = nil;
    [TLMatchDiagnosticsLock lock];
    match = key.length ? [TLMatchDiagnostics[key] copy] : nil;
    [TLMatchDiagnosticsLock unlock];
    if (!match && key.length > 0) {
        NSDictionary *record = [NSJSONSerialization JSONObjectWithData:
            [NSData dataWithContentsOfFile:TLMatchDiagnosticsDiskPath(key)] ?: [NSData data]
            options:NSJSONReadingMutableContainers error:NULL];
        NSDictionary *saved = [record[@"match"] isKindOfClass:[NSDictionary class]] ? record[@"match"] : nil;
        if (saved) {
            match = saved;
            [TLMatchDiagnosticsLock lock];
            TLMatchDiagnostics[key] = [saved copy];
            [TLMatchDiagnosticsLock unlock];
        }
    }
    BOOL pending = NO;
    if (!cached && cacheKey.length > 0) {
        @synchronized (TLStateLock) {
            pending = [TLInFlight containsObject:cacheKey];
        }
    }
    NSMutableDictionary *result = [@{
        @"cached": @(cached),
        @"source": source ?: @"auto",
        @"state": cached ? @"ready" : (pending ? @"pending" : @"missing"),
    } mutableCopy];
    if (match.count > 0) [result addEntriesFromDictionary:match];

    // Translation caches created before match diagnostics were added contain
    // the song identity, but no provider candidate record. Surface that
    // identity in diagnostics without presenting it as a platform match.
    NSString *existingTitle = [result[@"title"] isKindOfClass:[NSString class]]
        ? result[@"title"] : nil;
    if (cached && existingTitle.length == 0) {
        NSDictionary *cacheRecord = TLLoadCacheRecord(cacheKey);
        if (!cacheRecord && durationlessKey.length > 0) {
            cacheRecord = TLLoadCacheRecord(durationlessKey);
        }
        NSString *storedTitle = [cacheRecord[@"title"] isKindOfClass:[NSString class]]
            ? cacheRecord[@"title"] : @"";
        NSString *storedArtist = [cacheRecord[@"artist"] isKindOfClass:[NSString class]]
            ? cacheRecord[@"artist"] : @"";
        double storedDuration = [cacheRecord[@"duration"] respondsToSelector:@selector(doubleValue)]
            ? [cacheRecord[@"duration"] doubleValue] : 0;
        NSString *cachedTitle = storedTitle.length > 0 ? storedTitle : title;
        NSString *cachedArtist = storedArtist.length > 0 ? storedArtist : artist;
        NSNumber *cachedDuration = @(storedDuration > 0 ? storedDuration : duration);
        result[@"state"] = @"cached";
        result[@"title"] = cachedTitle ?: @"";
        result[@"artist"] = cachedArtist ?: @"";
        result[@"duration"] = cachedDuration ?: @0;
        result[@"candidateDetailsAvailable"] = @NO;
    }
    return result;
}

@end
