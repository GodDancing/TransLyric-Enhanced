#import "TLTTMLBuilder.h"

#import "TLConstants.h"
#import "TLQRC.h"
#import "TLTTML.h"
#import "TLTranslator.h"
#import "TLTranslationEvidence.h"
#import "TLAlbumResolver.h"
#import "TLTrackIdentityResolver.h"
#import "TLAppleLyricsSession.h"
#import "TLQQSession.h"
#import "TLAppleMusicIdentity.h"
#import "TLSongCacheManager.h"
#import "TLLogStore.h"
#import "TLLyricsRace.h"

#import <CommonCrypto/CommonDigest.h>

#include <libxml/parser.h>
#include <libxml/tree.h>
#include <libxml/xpath.h>
#include <math.h>
#include <stdarg.h>
#include <string.h>
#include <strings.h>

static NSString * const kTLBuilderVersion = @"16-source-order-retry";
static NSString * const kTLLegacyBuilderVersion = @"14-retryable-negative-cache";
static NSMutableDictionary *TLBPlaybackRecords;
static NSUInteger TLBPlaybackSequence;
static NSString *TLBActivePlaybackKey;

static const NSTimeInterval kTLBuilderProviderBudget = 7.0;
static const NSTimeInterval kTLBuilderProviderJoinTimeout = 8.0;
static const NSTimeInterval kTLBuilderRequestTimeout = 5.0;
static const NSTimeInterval kTLBuilderSyncWaitLowQuality = 5.5;
static dispatch_queue_t TLBProviderQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.goddancing.translyric.ttml-providers",
                                      DISPATCH_QUEUE_CONCURRENT);
    });
    return queue;
}

#pragma mark - Model

@interface TLBWord : NSObject
@property (nonatomic, assign) double start;
@property (nonatomic, assign) double end;
@property (nonatomic, copy) NSString *text;
@end

@implementation TLBWord
@end

@interface TLBLine : NSObject
@property (nonatomic, assign) double start;
@property (nonatomic, assign) double end;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy, nullable) NSArray<TLBWord *> *words;
@end

@implementation TLBLine
@end

#pragma mark - Logging

static void TLBLog(NSString *format, ...) {
    if (!TLLoggingEnabled()) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[TransLyricEnhanced] ttmlbuilder %@", message);
    TLMatchTrace(@"builder %@", message);
    if ([message hasPrefix:@"apple official"]) {
        [[TLLogStore shared] appendEvent:[@"apple.official " stringByAppendingString:message]
                                  body:nil];
    }
}

#pragma mark - String helpers

static NSString *TLBTrim(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL TLBIsCredit(NSString *text) {
    NSString *trimmed = TLBTrim(text);
    if (trimmed.length == 0) {
        return YES;
    }
    static NSArray<NSString *> *prefixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[
            @"创作者", @"作词", @"作詞", @"作曲", @"编曲", @"編曲", @"制作", @"製作",
            @"词：", @"詞：", @"曲：", @"词:", @"詞:", @"曲:",
            @"Written by", @"Songwriter", @"Composer", @"Lyricist",
            @"Produced by", @"Lyrics by", @"Music by",
            @"작사", @"작곡", @"편곡",
            @"TME享有", @"本翻译作品", @"翻译作品", @"歌词由",
            @"翻译：", @"翻譯：",
            @"[ti:", @"[ar:", @"[al:", @"[by:", @"[offset:", @"[kana:",
            @"[length:", @"[re:", @"[ve:",
        ];
    });
    for (NSString *prefix in prefixes) {
        if ([trimmed hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

static NSString *TLBNormalize(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    NSString *lower = [[value lowercaseString] precomposedStringWithCompatibilityMapping];
    NSMutableString *out = [NSMutableString stringWithCapacity:lower.length];
    BOOL pendingSpace = NO;
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        BOOL keep = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
                    (c >= 0x4E00 && c <= 0x9FFF) ||
                    (c >= 0x3400 && c <= 0x4DBF) ||
                    (c >= 0x3040 && c <= 0x30FF) ||
                    (c >= 0xAC00 && c <= 0xD7AF);
        if (keep) {
            if (pendingSpace && out.length > 0) {
                [out appendString:@" "];
            }
            pendingSpace = NO;
            [out appendFormat:@"%C", c];
        } else {
            pendingSpace = YES;
        }
    }
    return out;
}

static NSString *TLBStripVersionTags(NSString *value) {
    NSMutableString *out = [NSMutableString stringWithCapacity:value.length];
    NSInteger depth = 0;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c == '(' || c == '[' || c == 0xFF08 || c == 0x3010) {
            depth++;
        } else if (c == ')' || c == ']' || c == 0xFF09 || c == 0x3011) {
            if (depth > 0) {
                depth--;
            }
        } else if (depth == 0) {
            [out appendFormat:@"%C", c];
        }
    }
    return TLBNormalize(out);
}

/// Returns the text inside (), [], （） and 【】, one entry per segment.
static NSArray<NSString *> *TLBTitleSegments(NSString *title) {
    NSMutableArray<NSString *> *segments = [NSMutableArray array];
    NSMutableString *current = nil;
    NSInteger depth = 0;
    for (NSUInteger i = 0; i < title.length; i++) {
        unichar c = [title characterAtIndex:i];
        if (c == '(' || c == '[' || c == 0xFF08 || c == 0x3010) {
            if (depth == 0) {
                current = [NSMutableString string];
            }
            depth++;
        } else if (c == ')' || c == ']' || c == 0xFF09 || c == 0x3011) {
            if (depth > 0) {
                depth--;
                if (depth == 0 && current) {
                    [segments addObject:[current lowercaseString]];
                    current = nil;
                }
            }
        } else if (depth > 0 && current) {
            [current appendFormat:@"%C", c];
        }
    }
    return segments;
}

static BOOL TLBTitleSegmentsContain(NSArray<NSString *> *segments,
                                    NSString *keyword) {
    for (NSString *segment in segments) {
        if ([segment containsString:keyword]) {
            return YES;
        }
    }
    return NO;
}

/// Rejects a candidate that carries a recording-version tag the target does
/// not have (or vice versa). Without this, "How Long (Revelries Remix)"
/// outranks the original because its stripped title also equals "How Long".
static BOOL TLBHasUnmatchedVersionTag(NSString *candidateTitle,
                                      NSString *targetTitle,
                                      BOOL allowMissingCoverTag) {
    static NSArray<NSString *> *keywords;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keywords = @[
            @"remix", @"remixed", @"mix", @"live", @"cover", @"instrumental",
            @"karaoke", @"acoustic", @"sped up", @"slowed", @"nightcore",
            @"demo", @"reprise", @"edit", @"dj",
            @"伴奏", @"翻唱", @"现场", @"纯音乐", @"慢速", @"加速",
        ];
    });
    NSArray<NSString *> *candidateSegments = TLBTitleSegments(candidateTitle);
    NSArray<NSString *> *targetSegments = TLBTitleSegments(targetTitle);
    for (NSString *keyword in keywords) {
        BOOL candidateHas = TLBTitleSegmentsContain(candidateSegments, keyword);
        BOOL targetHas = TLBTitleSegmentsContain(targetSegments, keyword);
        if (allowMissingCoverTag && targetHas && !candidateHas &&
            ([keyword isEqualToString:@"cover"] || [keyword isEqualToString:@"翻唱"])) {
            continue;
        }
        if (candidateHas != targetHas) {
            return YES;
        }
    }
    return NO;
}

static BOOL TLBTextHasKana(NSString *value) {
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0xFF66 && c <= 0xFF9D)) {
            return YES;
        }
    }
    return NO;
}

static BOOL TLBTextHasHangul(NSString *value) {
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if ((c >= 0xAC00 && c <= 0xD7AF) || (c >= 0x1100 && c <= 0x11FF) ||
            (c >= 0x3130 && c <= 0x318F)) {
            return YES;
        }
    }
    return NO;
}

static BOOL TLBTextHasCJK(NSString *value) {
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)) {
            return YES;
        }
    }
    return NO;
}

static NSString *TLBDetectLanguage(NSArray<TLBLine *> *lines) {
    NSMutableString *sample = [NSMutableString string];
    for (NSUInteger i = 0; i < lines.count && sample.length < 2000; i++) {
        [sample appendString:lines[i].text ?: @""];
    }
    if (TLBTextHasKana(sample)) {
        return @"ja";
    }
    if (TLBTextHasHangul(sample)) {
        return @"ko";
    }
    if (TLBTextHasCJK(sample)) {
        return @"zh-Hans";
    }
    return @"en";
}

#pragma mark - URL / HTTP

static NSString *TLBURLEncode(NSString *value) {
    static NSCharacterSet *allowed;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:
                   @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSURLSession *TLBSharedSession(void) {
    static NSURLSession *session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = kTLBuilderRequestTimeout;
        configuration.timeoutIntervalForResource = kTLBuilderRequestTimeout + 2.0;
        configuration.HTTPMaximumConnectionsPerHost = 6;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

static NSData *TLBHTTP(NSURLRequest *request, NSTimeInterval timeout) {
    if (timeout <= 0) {
        return nil;
    }
    __block NSData *result = nil;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [TLBSharedSession()
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if ([request.URL.path hasSuffix:@"/syllable-lyrics"]) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            TLBLog(@"apple official http status=%ld error=%ld bytes=%lu",
                   (long)status, (long)error.code, (unsigned long)data.length);
        }
        @synchronized (semaphore) {
            if (!error) result = data;
        }
        dispatch_semaphore_signal(semaphore);
    }];
    [task resume];
    dispatch_semaphore_wait(
        semaphore,
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)((MIN(timeout, kTLBuilderRequestTimeout) + 0.2) * NSEC_PER_SEC)));
    NSData *completed = nil;
    @synchronized (semaphore) { completed = result; }
    if (!completed) [task cancel];
    return completed;
}

static NSData *TLBHTTPGet(NSString *url, NSDictionary<NSString *, NSString *> *headers,
                          NSTimeInterval timeout) {
    NSURL *URL = [NSURL URLWithString:url];
    if (!URL) {
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.timeoutInterval = MIN(timeout, kTLBuilderRequestTimeout);
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                       @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
   forHTTPHeaderField:@"User-Agent"];
    for (NSString *key in headers) {
        [request setValue:headers[key] forHTTPHeaderField:key];
    }
    return TLBHTTP(request, timeout);
}

static NSData *TLBHTTPPostForm(NSString *url,
                               NSDictionary<NSString *, NSString *> *headers,
                               NSDictionary<NSString *, NSString *> *fields,
                               NSTimeInterval timeout) {
    NSURL *URL = [NSURL URLWithString:url];
    if (!URL) {
        return nil;
    }
    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
    for (NSString *key in fields) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@",
                          TLBURLEncode(key), TLBURLEncode(fields[key])]];
    }
    NSString *body = [pairs componentsJoinedByString:@"&"];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = MIN(timeout, kTLBuilderRequestTimeout);
    request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/x-www-form-urlencoded"
   forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                       @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
   forHTTPHeaderField:@"User-Agent"];
    for (NSString *key in headers) {
        [request setValue:headers[key] forHTTPHeaderField:key];
    }
    return TLBHTTP(request, timeout);
}

static id TLBJSON(NSData *data) {
    if (data.length == 0) {
        return nil;
    }
    id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (object) {
        return object;
    }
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

#pragma mark - Search / ranking

static NSString *TLBString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

static NSArray<NSDictionary *> *TLBNetEaseSearch(NSString *query, NSUInteger limit,
                                                 NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0.0, timeout)];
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
    NSTimeInterval remaining = [deadline timeIntervalSinceNow];
    if (remaining <= 0.2) return @[];
    id root = TLBJSON(TLBHTTPPostForm(@"https://music.163.com/api/cloudsearch/pc",
                                      headers, fields, remaining));
    if (!root) {
        NSString *url = [NSString stringWithFormat:
            @"https://music.163.com/api/search/get/?s=%@&type=1&limit=%lu",
            TLBURLEncode(query), (unsigned long)limit];
        remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0.2) return @[];
        root = TLBJSON(TLBHTTPGet(url, headers, remaining));
    }
    if (![root isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSDictionary *dictionary = root;
    id result = dictionary[@"result"];
    NSArray *songs = [result isKindOfClass:[NSDictionary class]]
        ? ((NSDictionary *)result)[@"songs"] : nil;
    if (![songs isKindOfClass:[NSArray class]]) {
        return @[];
    }

    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        long long songId = [song[@"id"] respondsToSelector:@selector(longLongValue)]
            ? [song[@"id"] longLongValue] : 0;
        NSString *title = TLBString(song[@"name"]);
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
                    NSString *name = TLBString(((NSDictionary *)artist)[@"name"]);
                    if (name.length > 0) {
                        [names addObject:name];
                    }
                } else if ([artist isKindOfClass:[NSString class]]) {
                    [names addObject:artist];
                }
            }
        }
        double durationMs = [song[@"duration"] respondsToSelector:@selector(doubleValue)]
            ? [song[@"duration"] doubleValue] : 0.0;
        if (durationMs <= 0) {
            durationMs = [song[@"dt"] respondsToSelector:@selector(doubleValue)]
                ? [song[@"dt"] doubleValue] : 0.0;
        }
        [candidates addObject:@{
            @"id": @(songId),
            @"title": title,
            @"artist": [names componentsJoinedByString:@"/"],
            @"duration": @(durationMs / 1000.0),
        }];
    }
    return candidates;
}

static NSArray<NSDictionary *> *TLBQQSearch(NSString *query, NSUInteger limit,
                                            NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(0.0, timeout)];
    NSArray *songs = nil;
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0.2) return @[];
        NSMutableURLRequest *request = TLQQSessionDesktopSearchRequest(query, limit, cookie, remaining);
        id root = request ? TLBJSON(TLBHTTP(request, remaining)) : nil;
        NSInteger topCode = NSIntegerMin;
        NSInteger reqCode = NSIntegerMin;
        songs = TLQQSessionDesktopSearchSongsFromJSON(root, &topCode, &reqCode);
        TLBLog(@"qq desktop search (auth) query=«%@» top=%ld req=%ld count=%lu",
               query ?: @"", (long)topCode, (long)reqCode, (unsigned long)songs.count);
    }
    if (![songs isKindOfClass:[NSArray class]]) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0.2) return @[];
        NSMutableURLRequest *request = TLQQSessionDesktopSearchRequest(query, limit, nil, remaining);
        id root = request ? TLBJSON(TLBHTTP(request, remaining)) : nil;
        NSInteger topCode = NSIntegerMin;
        NSInteger reqCode = NSIntegerMin;
        songs = TLQQSessionDesktopSearchSongsFromJSON(root, &topCode, &reqCode);
        TLBLog(@"qq desktop search (anon) query=«%@» top=%ld req=%ld count=%lu",
               query ?: @"", (long)topCode, (long)reqCode, (unsigned long)songs.count);
    }
    if (![songs isKindOfClass:[NSArray class]]) {
        return @[];
    }

    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *mid = TLBString(song[@"mid"]);
        if (mid.length == 0) {
            mid = TLBString(song[@"songmid"]);
        }
        NSString *title = TLBString(song[@"name"]);
        if (title.length == 0) {
            title = TLBString(song[@"title"]);
        }
        if (title.length == 0) {
            title = TLBString(song[@"songname"]);
        }
        if (title.length == 0) {
            title = TLBString(song[@"songorig"]);
        }
        if (mid.length == 0 || title.length == 0) {
            continue;
        }
        id rawId = song[@"id"] ?: song[@"songid"];
        long long songId = [rawId respondsToSelector:@selector(longLongValue)]
            ? [rawId longLongValue] : 0;
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        NSArray *singers = song[@"singer"];
        if ([singers isKindOfClass:[NSArray class]]) {
            for (id singer in singers) {
                if ([singer isKindOfClass:[NSDictionary class]]) {
                    NSString *name = TLBString(((NSDictionary *)singer)[@"name"]);
                    if (name.length > 0) {
                        [names addObject:name];
                    }
                }
            }
        }
        double interval = [song[@"interval"] respondsToSelector:@selector(doubleValue)]
            ? [song[@"interval"] doubleValue] : 0.0;
        [candidates addObject:@{
            @"id": mid,
            @"songId": @(songId),
            @"title": title,
            @"artist": [names componentsJoinedByString:@"/"],
            @"duration": @(interval),
        }];
    }
    return candidates;
}

static NSString *TLBLatinNormalize(NSString *value) {
    if (value.length == 0) {
        return @"";
    }
    NSString *latin = [value stringByApplyingTransform:@"Any-Latin; Latin-ASCII"
                                               reverse:NO];
    if (latin.length == 0) {
        latin = value;
    }
    latin = [latin stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                                       locale:nil];
    return TLBNormalize(latin);
}

static NSString *TLBCompactLatinNormalize(NSString *value) {
    NSString *normalized = TLBLatinNormalize(value);
    if (normalized.length == 0) {
        return @"";
    }
    return [[normalized componentsSeparatedByCharactersInSet:
             [NSCharacterSet whitespaceAndNewlineCharacterSet]]
            componentsJoinedByString:@""];
}

/// Handles TOGENASHI TOGEARI ↔ トゲナシトゲアリ and similar localized artist
/// names. The builder only replaces lyrics when this returns YES.
static BOOL TLBArtistsPairStrong(NSString *artist, NSString *candidateArtist, BOOL allowSubstring) {
    NSString *wanted = TLBLatinNormalize(artist);
    NSString *found = TLBLatinNormalize(candidateArtist);
    NSString *compactWanted = TLBCompactLatinNormalize(artist);
    NSString *compactFound = TLBCompactLatinNormalize(candidateArtist);
    if (wanted.length == 0 || found.length == 0) {
        return NO;
    }
    if ([wanted isEqualToString:found] ||
        [compactWanted isEqualToString:compactFound]) {
        return YES;
    }
    if (allowSubstring &&
        ([found containsString:wanted] ||
         [wanted containsString:found] ||
         [compactFound containsString:compactWanted] ||
         [compactWanted containsString:compactFound])) {
        return YES;
    }
    NSUInteger limit = MIN(compactWanted.length, compactFound.length);
    NSUInteger same = 0;
    while (same < limit &&
           [compactWanted characterAtIndex:same] == [compactFound characterAtIndex:same]) {
        same++;
    }
    return (double)same / (double)MAX(compactWanted.length, compactFound.length) >= 0.58;
}

static BOOL TLBArtistsStrong(NSString *artist, NSString *candidateArtist) {
    if (TLBArtistsPairStrong(artist, candidateArtist, YES)) {
        return YES;
    }
    NSString *cleanArtist = [TLSongCacheManager stripArtistBrackets:artist];
    NSString *cleanCandidate = [TLSongCacheManager stripArtistBrackets:candidateArtist];
    if (cleanArtist.length > 0 && cleanCandidate.length > 0 &&
        TLBArtistsPairStrong(cleanArtist, cleanCandidate, YES)) {
        return YES;
    }
    NSArray<NSString *> *wantedParts = [TLSongCacheManager splitArtists:artist];
    NSArray<NSString *> *candParts = [TLSongCacheManager splitArtists:candidateArtist];
    if (wantedParts.count <= 1 && candParts.count <= 1) {
        return NO;
    }
    for (NSString *wPart in wantedParts) {
        NSString *wNorm = TLBCompactLatinNormalize(wPart);
        if (wNorm.length < 2) {
            continue;
        }
        for (NSString *cPart in candParts) {
            NSString *cNorm = TLBCompactLatinNormalize(cPart);
            if (cNorm.length < 2) {
                continue;
            }
            BOOL allowSub = MIN(wNorm.length, cNorm.length) >= 3;
            if (TLBArtistsPairStrong(wPart, cPart, allowSub)) {
                return YES;
            }
        }
    }
    return NO;
}

static NSArray<NSString *> *TLBBuildSearchQueries(NSString *title, NSString *artist,
                                                  NSString **outArtistOnlyQuery) {
    NSMutableArray<NSString *> *queries = [NSMutableArray array];
    NSString *primaryArtist = [TLSongCacheManager primarySearchArtist:artist];
    NSArray<NSString *> *splitParts = [TLSongCacheManager splitArtists:artist];
    NSString *firstSplitArtist = splitParts.firstObject ?: @"";
    if (outArtistOnlyQuery) {
        *outArtistOnlyQuery = primaryArtist;
    }
    if (title.length > 0) {
        [queries addObject:primaryArtist.length > 0
            ? [NSString stringWithFormat:@"%@ %@", title, primaryArtist] : title];
        if (primaryArtist.length > 0) {
            NSString *artistTitle = [NSString stringWithFormat:@"%@ %@", primaryArtist, title];
            if (![queries containsObject:artistTitle]) {
                [queries addObject:artistTitle];
            }
            if (firstSplitArtist.length > 0 && ![firstSplitArtist isEqualToString:primaryArtist]) {
                NSString *splitQuery = [NSString stringWithFormat:@"%@ %@", title, firstSplitArtist];
                if (![queries containsObject:splitQuery]) {
                    [queries addObject:splitQuery];
                }
            }
            if (![queries containsObject:title]) {
                [queries addObject:title];
            }
            if (![queries containsObject:primaryArtist]) {
                [queries addObject:primaryArtist];
            }
        }
    }
    return queries;
}

// Storefronts can expose the same artist in different scripts, for example
// "DIAMOND DUST" and "ダイヤモンドダスト". This is only a candidate bridge;
// callers still require an exact title and a close duration before using it.
static BOOL TLBArtistHasLatinLetters(NSString *value) {
    BOOL found = NO;
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) {
            found = YES;
            continue;
        }
        if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF) ||
            (c >= 0x3400 && c <= 0x4DBF) || (c >= 0x4E00 && c <= 0x9FFF)) {
            return NO;
        }
    }
    return found;
}

static BOOL TLBArtistHasEastAsianScript(NSString *value) {
    return TLBTextHasKana(value) || TLBTextHasHangul(value) || TLBTextHasCJK(value);
}

static BOOL TLBArtistsScriptBridge(NSString *artist, NSString *candidateArtist) {
    return (TLBArtistHasLatinLetters(artist) && TLBArtistHasEastAsianScript(candidateArtist)) ||
           (TLBArtistHasEastAsianScript(artist) && TLBArtistHasLatinLetters(candidateArtist));
}

static NSArray<NSDictionary *> *TLBRankCandidates(NSArray<NSDictionary *> *candidates,
                                                  NSString *title,
                                                  NSString *artist,
                                                  double duration) {
    if (candidates.count == 0 || duration <= 0) {
        return @[];
    }
    NSString *normalizedTitle = TLBNormalize(title);
    NSString *strippedTitle = TLBStripVersionTags(title);

    NSMutableArray<NSDictionary *> *scored = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSDictionary *> *durationBridge = [NSMutableDictionary dictionary];
    NSUInteger index = 0;
    for (NSDictionary *candidate in candidates) {
        NSUInteger rawIndex = index++;
        NSString *candidateTitle = TLBString(candidate[@"title"]);
        NSString *candidateArtist = TLBString(candidate[@"artist"]);
        double candidateDuration = [candidate[@"duration"] doubleValue];
        BOOL artistStrong = TLBArtistsStrong(artist, candidateArtist);

        if (TLBHasUnmatchedVersionTag(candidateTitle, title, artistStrong)) {
            if (rawIndex < 10) {
                TLBLog(@"reject i=%lu title=«%@» artist=«%@» reason=version-tag",
                       (unsigned long)rawIndex, candidateTitle, candidateArtist);
            }
            continue;
        }
        if (candidateDuration <= 0) {
            if (rawIndex < 10) {
                TLBLog(@"reject i=%lu title=«%@» artist=«%@» reason=no-duration",
                       (unsigned long)rawIndex, candidateTitle, candidateArtist);
            }
            continue;
        }
        double delta = fabs(candidateDuration - duration);
        if (delta > 5.0) {
            if (rawIndex < 10) {
                TLBLog(@"reject i=%lu title=«%@» artist=«%@» reason=duration delta=%.2f",
                       (unsigned long)rawIndex, candidateTitle, candidateArtist, delta);
            }
            continue;
        }
        BOOL evidenceDuration = delta > 2.0;
        NSString *normalizedCandidate = TLBNormalize(candidateTitle);
        NSString *strippedCandidate = TLBStripVersionTags(candidateTitle);
        BOOL titleExactOriginal = normalizedTitle.length > 0 &&
                                  [normalizedCandidate isEqualToString:normalizedTitle];
        BOOL titleExactStripped = !titleExactOriginal &&
                                  strippedTitle.length > 0 &&
                                  [strippedCandidate isEqualToString:strippedTitle];
        BOOL titleContains = NO;
        if (!titleExactOriginal && !titleExactStripped &&
            normalizedTitle.length > 0 && normalizedCandidate.length > 0) {
            titleContains = [normalizedCandidate containsString:normalizedTitle] ||
                            [normalizedTitle containsString:normalizedCandidate];
        }

        if (evidenceDuration &&
            (!artistStrong || (!titleExactOriginal && !titleExactStripped))) {
            if (rawIndex < 10) {
                TLBLog(@"reject i=%lu title=«%@» artist=«%@» reason=duration delta=%.2f",
                       (unsigned long)rawIndex, candidateTitle, candidateArtist, delta);
            }
            continue;
        }

        BOOL artistBridge = !artistStrong && titleExactOriginal && delta <= 1.5 &&
                            TLBArtistsScriptBridge(artist, candidateArtist);
        if (!artistStrong && !artistBridge) {
            if (rawIndex < 10) {
                TLBLog(@"reject i=%lu title=«%@» artist=«%@» reason=artist",
                       (unsigned long)rawIndex, candidateTitle, candidateArtist);
            }
            continue;
        }

        if (fabs(candidateDuration - duration) <= 1.0) {
            NSString *identifier = TLBString(candidate[@"id"]);
            if (identifier.length > 0) {
                durationBridge[identifier] = candidate;
            }
        }

        int score = 0;
        if (evidenceDuration) {
            score = titleExactOriginal ? 120 : 110;
        } else {
            score = artistStrong ? 50 : 35;
            if (titleExactOriginal) {
                score += 130;
            } else if (titleExactStripped) {
                score += 100;
            } else if (titleContains) {
                score += 55;
            } else {
                if (rawIndex < 10) {
                    TLBLog(@"reject i=%lu title=«%@» artist=«%@» reason=unresolved-title",
                           (unsigned long)rawIndex, candidateTitle, candidateArtist);
                }
                continue;
            }
            if (delta <= 1.0) {
                score += 40;
            } else {
                score += 25;
            }
        }

        if (score >= 100) {
            NSDictionary *entry = candidate;
            if (evidenceDuration) {
                NSMutableDictionary *tagged = [candidate mutableCopy];
                tagged[@"needsEvidence"] = @YES;
                entry = tagged;
            }
            [scored addObject:@{@"candidate": entry, @"score": @(score)}];
            TLBLog(@"accept i=%lu id=%@ title=«%@» artist=«%@» dur=%.1f delta=%.2f score=%d match=%@",
                   (unsigned long)rawIndex, candidate[@"id"], candidateTitle,
                   candidateArtist, candidateDuration, delta, score,
                   evidenceDuration ? @"artist-evidence" :
                   (artistStrong ? @"artist" : @"artist-script-bridge"));
        }
    }
    [scored sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        return [right[@"score"] compare:left[@"score"]];
    }];

    NSMutableArray<NSDictionary *> *ranked = [NSMutableArray array];
    for (NSDictionary *entry in scored) {
        [ranked addObject:entry[@"candidate"]];
    }
    if (ranked.count == 0 && durationBridge.count == 1) {
        NSDictionary *candidate = durationBridge.allValues.firstObject;
        TLBLog(@"accept duration-bridge id=%@ title=«%@» artist=«%@» dur=%.1f",
               candidate[@"id"], candidate[@"title"], candidate[@"artist"],
               [candidate[@"duration"] doubleValue]);
        [ranked addObject:candidate];
    }
    return ranked;
}

#pragma mark - Lyric parsing

static void TLBAppendWord(NSMutableArray<TLBWord *> *words, double start,
                          double duration, NSString *text) {
    if (text.length == 0) {
        return;
    }
    BOOL whitespaceOnly = [TLBTrim(text) length] == 0;
    if (whitespaceOnly) {
        if (words.count > 0) {
            TLBWord *last = words.lastObject;
            last.text = [last.text stringByAppendingString:text];
        }
        return;
    }
    TLBWord *word = [[TLBWord alloc] init];
    word.start = MAX(0.0, start);
    word.end = MAX(word.start + 0.01, start + MAX(0.0, duration));
    word.text = text;
    [words addObject:word];
}

static NSArray<TLBLine *> *TLBParseYRC(NSString *text) {
    if (text.length == 0) {
        return @[];
    }
    static NSRegularExpression *header;
    static NSRegularExpression *wordRegex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        header = [NSRegularExpression regularExpressionWithPattern:
                  @"^\\[(\\d+),(\\d+)\\]" options:0 error:NULL];
        wordRegex = [NSRegularExpression regularExpressionWithPattern:
                     @"\\((\\d+),(\\d+),\\d+\\)" options:0 error:NULL];
    });
    if (!header || !wordRegex) {
        return @[];
    }

    NSMutableArray<TLBLine *> *lines = [NSMutableArray array];
    NSArray<NSString *> *rawLines =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *rawLine in rawLines) {
        NSString *line = TLBTrim(rawLine);
        if (line.length == 0 || [line hasPrefix:@"{"]) {
            continue;
        }
        if (TLBIsCredit(line)) {
            continue;
        }
        NSTextCheckingResult *headerMatch =
            [header firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        if (!headerMatch) {
            continue;
        }
        double start = [[line substringWithRange:[headerMatch rangeAtIndex:1]] doubleValue] / 1000.0;
        double duration = [[line substringWithRange:[headerMatch rangeAtIndex:2]] doubleValue] / 1000.0;
        NSUInteger cursor = NSMaxRange(headerMatch.range);
        NSArray<NSTextCheckingResult *> *matches =
            [wordRegex matchesInString:line options:0
                                 range:NSMakeRange(cursor, line.length - cursor)];

        NSMutableArray<TLBWord *> *words = [NSMutableArray array];
        for (NSTextCheckingResult *match in matches) {
            if (match.range.location < cursor) {
                continue;
            }
            NSString *wordText = [line substringWithRange:
                                  NSMakeRange(cursor, match.range.location - cursor)];
            double wordStart = [[line substringWithRange:[match rangeAtIndex:1]] doubleValue] / 1000.0;
            double wordDuration = [[line substringWithRange:[match rangeAtIndex:2]] doubleValue] / 1000.0;
            TLBAppendWord(words, wordStart, wordDuration, wordText);
            cursor = NSMaxRange(match.range);
        }
        NSString *tail = cursor < line.length ? [line substringFromIndex:cursor] : @"";
        if (tail.length > 0) {
            if (words.count > 0) {
                TLBWord *last = words.lastObject;
                last.text = [last.text stringByAppendingString:tail];
            } else {
                TLBLine *entry = [[TLBLine alloc] init];
                entry.start = start;
                entry.end = start + MAX(duration, 0.5);
                entry.text = TLBTrim(tail);
                if (entry.text.length > 0 && !TLBIsCredit(entry.text)) {
                    [lines addObject:entry];
                }
                continue;
            }
        }
        if (words.count == 0) {
            continue;
        }
        NSMutableString *lineText = [NSMutableString string];
        for (TLBWord *word in words) {
            [lineText appendString:word.text];
        }
        if (TLBIsCredit(lineText)) {
            continue;
        }
        TLBLine *entry = [[TLBLine alloc] init];
        entry.start = start;
        entry.end = start + MAX(duration, 0.5);
        entry.text = lineText;
        entry.words = words;
        [lines addObject:entry];
    }
    return lines;
}

static NSArray<TLBLine *> *TLBParseQRC(NSString *text, NSString *title,
                                       NSString *artist) {
    if (text.length == 0) {
        return @[];
    }
    static NSRegularExpression *header;
    static NSRegularExpression *wordRegex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        header = [NSRegularExpression regularExpressionWithPattern:
                  @"^\\[(\\d+),(\\d+)\\]" options:0 error:NULL];
        wordRegex = [NSRegularExpression regularExpressionWithPattern:
                     @"\\((\\d+),(\\d+)\\)" options:0 error:NULL];
    });
    if (!header || !wordRegex) {
        return @[];
    }

    NSMutableArray<TLBLine *> *lines = [NSMutableArray array];
    NSArray<NSString *> *rawLines =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *rawLine in rawLines) {
        NSString *line = TLBTrim(rawLine);
        if (line.length == 0 || [line hasPrefix:@"{"]) {
            continue;
        }
        if (TLBIsCredit(line)) {
            continue;
        }
        NSTextCheckingResult *headerMatch =
            [header firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
        if (!headerMatch) {
            continue;
        }
        double start = [[line substringWithRange:[headerMatch rangeAtIndex:1]] doubleValue] / 1000.0;
        double duration = [[line substringWithRange:[headerMatch rangeAtIndex:2]] doubleValue] / 1000.0;
        NSUInteger cursor = NSMaxRange(headerMatch.range);
        NSArray<NSTextCheckingResult *> *matches =
            [wordRegex matchesInString:line options:0
                                 range:NSMakeRange(cursor, line.length - cursor)];

        NSMutableArray<TLBWord *> *words = [NSMutableArray array];
        for (NSTextCheckingResult *match in matches) {
            if (match.range.location < cursor) {
                continue;
            }
            NSString *wordText = [line substringWithRange:
                                  NSMakeRange(cursor, match.range.location - cursor)];
            double wordStart = [[line substringWithRange:[match rangeAtIndex:1]] doubleValue] / 1000.0;
            double wordDuration = [[line substringWithRange:[match rangeAtIndex:2]] doubleValue] / 1000.0;
            TLBAppendWord(words, wordStart, wordDuration, wordText);
            cursor = NSMaxRange(match.range);
        }
        NSString *tail = cursor < line.length ? [line substringFromIndex:cursor] : @"";
        if (tail.length > 0) {
            if (words.count > 0) {
                TLBWord *last = words.lastObject;
                last.text = [last.text stringByAppendingString:tail];
            } else {
                TLBLine *entry = [[TLBLine alloc] init];
                entry.start = start;
                entry.end = start + MAX(duration, 0.5);
                entry.text = TLBTrim(tail);
                if (entry.text.length > 0 && !TLBIsCredit(entry.text)) {
                    [lines addObject:entry];
                }
                continue;
            }
        }
        if (words.count == 0) {
            continue;
        }
        NSMutableString *lineText = [NSMutableString string];
        for (TLBWord *word in words) {
            [lineText appendString:word.text];
        }
        if (TLBIsCredit(lineText)) {
            continue;
        }
        // QRC starts with a timed title/artist banner ("How Long - Charlie
        // Puth") at 0s. It is not a lyric line and would otherwise become L1.
        if (lines.count == 0 && start < 1.5) {
            NSString *normalized = TLBNormalize(lineText);
            NSString *normalizedTitle = TLBStripVersionTags(title);
            NSString *normalizedArtist = TLBStripVersionTags(artist);
            BOOL titleMatch = normalizedTitle.length > 0 &&
                              [normalized containsString:normalizedTitle];
            BOOL artistMatch = normalizedArtist.length > 0 &&
                               [normalized containsString:normalizedArtist];
            if (titleMatch && (artistMatch || normalizedArtist.length == 0)) {
                continue;
            }
        }
        TLBLine *entry = [[TLBLine alloc] init];
        entry.start = start;
        entry.end = start + MAX(duration, 0.5);
        entry.text = lineText;
        entry.words = words;
        [lines addObject:entry];
    }
    return lines;
}

static NSArray<TLBLine *> *TLBParseLRC(NSString *text) {
    if (text.length == 0) {
        return @[];
    }
    static NSRegularExpression *tag;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tag = [NSRegularExpression regularExpressionWithPattern:
               @"\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]" options:0 error:NULL];
    });
    if (!tag) {
        return @[];
    }

    NSMutableArray<TLBLine *> *lines = [NSMutableArray array];
    NSArray<NSString *> *rawLines =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *rawLine in rawLines) {
        NSString *line = TLBTrim(rawLine);
        if (line.length == 0 || [line hasPrefix:@"{"]) {
            continue;
        }
        NSArray<NSTextCheckingResult *> *matches =
            [tag matchesInString:line options:0 range:NSMakeRange(0, line.length)];
        if (matches.count == 0) {
            continue;
        }
        NSTextCheckingResult *last = matches.lastObject;
        NSString *content = TLBTrim([line substringFromIndex:NSMaxRange(last.range)]);
        if (content.length == 0 || TLBIsCredit(content)) {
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
            TLBLine *entry = [[TLBLine alloc] init];
            entry.start = minutes * 60.0 + seconds + fraction;
            entry.end = entry.start + 4.0;
            entry.text = content;
            [lines addObject:entry];
        }
    }
    return lines;
}

static BOOL TLBHasWords(NSArray<TLBLine *> *lines) {
    for (TLBLine *line in lines) {
        if (line.words.count > 0) {
            return YES;
        }
    }
    return NO;
}

static void TLBFinalizeLines(NSMutableArray<TLBLine *> *lines, double duration) {
    if (lines.count == 0) {
        return;
    }
    [lines sortUsingComparator:^NSComparisonResult(TLBLine *left, TLBLine *right) {
        if (left.start < right.start) {
            return NSOrderedAscending;
        }
        if (left.start > right.start) {
            return NSOrderedDescending;
        }
        return NSOrderedSame;
    }];

    NSMutableArray<TLBLine *> *filtered = [NSMutableArray array];
    for (TLBLine *line in lines) {
        if (line.text.length == 0) {
            continue;
        }
        if (duration > 0 && line.start > duration + 5.0) {
            continue;
        }
        [filtered addObject:line];
    }
    [lines setArray:filtered];

    for (NSUInteger i = 0; i < lines.count; i++) {
        TLBLine *line = lines[i];
        double nextStart = (i + 1 < lines.count) ? lines[i + 1].start : 0.0;
        if (line.end <= line.start + 0.01) {
            line.end = nextStart > line.start ? nextStart : line.start + 4.0;
        }
        if (nextStart > line.start && line.end > nextStart + 0.5) {
            line.end = nextStart;
        }
        if (duration > 0 && line.end > duration) {
            line.end = duration;
        }
        if (line.end <= line.start) {
            line.end = line.start + 0.5;
        }

        if (line.words.count == 0) {
            continue;
        }
        NSMutableArray<TLBWord *> *words = [line.words mutableCopy];
        [words sortUsingComparator:^NSComparisonResult(TLBWord *left, TLBWord *right) {
            if (left.start < right.start) {
                return NSOrderedAscending;
            }
            if (left.start > right.start) {
                return NSOrderedDescending;
            }
            return NSOrderedSame;
        }];
        for (NSUInteger j = 0; j < words.count; j++) {
            TLBWord *word = words[j];
            double nextWordStart = (j + 1 < words.count) ? words[j + 1].start : line.end;
            if (word.start < line.start) {
                word.start = line.start;
            }
            if (word.end <= word.start + 0.01) {
                word.end = nextWordStart > word.start ? nextWordStart : word.start + 0.1;
            }
            if (word.end > line.end) {
                word.end = line.end;
            }
            if (word.end <= word.start) {
                word.end = word.start + 0.05;
            }
        }
        line.words = words;

        NSMutableString *text = [NSMutableString string];
        for (TLBWord *word in words) {
            [text appendString:word.text];
        }
        line.text = text;
    }
}

#pragma mark - Provider fetch

static NSString *TLBSourcePreference(void) {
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
        NSArray *order = preferences[@"TTMLSourceOrder"];
        if ([order isKindOfClass:[NSArray class]] && [order.firstObject isKindOfClass:[NSString class]]) source = order.firstObject;
        id raw = preferences[TLKeyTTMLSource];
        if (source.length == 0 && [raw isKindOfClass:[NSString class]]) {
            source = raw;
        }
    }
    if (![source isEqualToString:@"apple"] && ![source isEqualToString:@"netease"] &&
        ![source isEqualToString:@"qq"]) {
        source = @"netease";
    }
    [lock lock];
    cached = source;
    cachedAt = now;
    [lock unlock];
    return source;
}

static void TLBSetLastWordTimingProvider(NSString *provider) {
    NSThread.currentThread.threadDictionary[@"TLCurrentWordProvider"] = provider ?: @"";
}

static void TLBSetTTMLStatus(NSDictionary *status) {
    NSThread.currentThread.threadDictionary[@"TLCurrentTTMLStatus"] = [status mutableCopy];
}

static NSArray<TLBLine *> *TLBNetEaseLyricForID(long long songId, NSTimeInterval timeout,
                                                NSString **outKind) {
    NSString *url = [NSString stringWithFormat:
        @"https://music.163.com/api/song/lyric/v1?id=%lld&cp=false"
         "&lv=-1&kv=-1&tv=-1&yv=-1&ytv=-1&yrv=-1", songId];
    id root = TLBJSON(TLBHTTPGet(url, @{@"Referer": @"https://music.163.com/"}, timeout));
    if (![root isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *dictionary = root;

    NSString *yrc = TLBString([dictionary[@"yrc"] isKindOfClass:[NSDictionary class]]
                              ? dictionary[@"yrc"][@"lyric"] : nil);
    if (yrc.length > 0) {
        NSArray<TLBLine *> *lines = TLBParseYRC(yrc);
        if (lines.count >= 2) {
            if (outKind) *outKind = @"yrc";
            TLBLog(@"netease lyric id=%lld kind=yrc lines=%lu", songId, (unsigned long)lines.count);
            return lines;
        }
        TLBLog(@"netease lyric id=%lld kind=yrc parse-failed", songId);
    } else {
        TLBLog(@"netease lyric id=%lld no-yrc", songId);
    }

    NSString *lrc = TLBString([dictionary[@"lrc"] isKindOfClass:[NSDictionary class]]
                              ? dictionary[@"lrc"][@"lyric"] : nil);
    if (lrc.length > 0) {
        NSArray<TLBLine *> *lines = TLBParseLRC(lrc);
        if (lines.count >= 2) {
            if (outKind) *outKind = @"lrc";
            TLBLog(@"netease lyric id=%lld kind=lrc lines=%lu", songId, (unsigned long)lines.count);
            return lines;
        }
    }
    TLBLog(@"netease lyric id=%lld no-usable-lyrics", songId);
    return nil;
}

static BOOL TLBLinesMatchEvidence(NSArray<NSDictionary *> *reference,
                                  NSArray<TLBLine *> *lines) {
    if (reference.count == 0 || lines.count < 2) {
        return NO;
    }
    NSMutableArray<NSDictionary *> *candidateEvidence =
        [NSMutableArray arrayWithCapacity:lines.count];
    for (TLBLine *line in lines) {
        [candidateEvidence addObject:@{
            @"text": line.text ?: @"",
            @"time": @(line.start),
        }];
    }
    return TLTranslationEvidenceMatches(reference, candidateEvidence);
}

static BOOL TLBLinesMatchScript(NSArray<NSDictionary *> *reference,
                                NSArray<TLBLine *> *lines) {
    if (reference.count == 0 || lines.count == 0) {
        return YES;
    }
    NSMutableArray<NSDictionary *> *candidateEvidence =
        [NSMutableArray arrayWithCapacity:lines.count];
    for (TLBLine *line in lines) {
        [candidateEvidence addObject:@{
            @"text": line.text ?: @"",
            @"time": @(line.start),
        }];
    }
    return TLTranslationScriptCompatible(reference, candidateEvidence);
}

static NSArray<TLBLine *> *TLBNetEaseLines(NSString *artist, NSString *title,
                                           double duration, NSTimeInterval timeout,
                                           NSArray<NSDictionary *> *referenceEvidence,
                                           NSString **outKind) {
    NSString *artistOnlyQuery = nil;
    NSArray<NSString *> *queries = TLBBuildSearchQueries(title, artist, &artistOnlyQuery);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    for (NSString *query in queries) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0.2) {
            break;
        }
        NSUInteger limit = (artistOnlyQuery.length > 0 &&
                            [query isEqualToString:artistOnlyQuery]) ? 30 : 10;
        NSArray<NSDictionary *> *candidates = TLBNetEaseSearch(query, limit, remaining);
        NSArray<NSDictionary *> *ranked =
            TLBRankCandidates(candidates, title, artist, duration);
        TLBLog(@"netease search query=«%@» candidates=%lu ranked=%lu",
               query, (unsigned long)candidates.count, (unsigned long)ranked.count);
        for (NSUInteger i = 0; i < MIN(candidates.count, (NSUInteger)10); i++) {
            NSDictionary *entry = candidates[i];
            TLBLog(@"netease candidate i=%lu id=%@ title=«%@» artist=«%@» dur=%.1f",
                   (unsigned long)i, entry[@"id"], entry[@"title"],
                   entry[@"artist"], [entry[@"duration"] doubleValue]);
        }
        NSUInteger tried = 0;
        for (NSDictionary *candidate in ranked) {
            remaining = [deadline timeIntervalSinceNow];
            if (tried >= 3 || remaining <= 0.2) {
                break;
            }
            tried++;
            NSArray<TLBLine *> *lines =
                TLBNetEaseLyricForID([candidate[@"id"] longLongValue], remaining, outKind);
            if (lines.count >= 2 && TLBHasWords(lines)) {
                if (referenceEvidence.count > 0 && !TLBLinesMatchScript(referenceEvidence, lines)) {
                    TLBLog(@"netease script.reject id=%@ title=«%@»",
                           candidate[@"id"], candidate[@"title"]);
                    continue;
                }
                if ([candidate[@"needsEvidence"] boolValue]) {
                    if (!TLBLinesMatchEvidence(referenceEvidence, lines)) {
                        TLBLog(@"netease evidence.reject id=%@ title=«%@»",
                               candidate[@"id"], candidate[@"title"]);
                        continue;
                    }
                    TLBLog(@"netease evidence.accept id=%@ title=«%@»",
                           candidate[@"id"], candidate[@"title"]);
                }
                TLBLog(@"netease hit id=%@ title=«%@» artist=«%@» lines=%lu",
                       candidate[@"id"], candidate[@"title"],
                       candidate[@"artist"], (unsigned long)lines.count);
                return lines;
            }
        }
    }
    return nil;
}

static NSString *TLBQRCContentFromXML(NSData *data) {
    if (data.length == 0) {
        return nil;
    }

    // QRC stores real newlines inside the LyricContent attribute. XML
    // attribute-value normalization turns those into spaces, so libxml2 must
    // not be the first choice here: extract the raw attribute text instead.
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (text.length > 0) {
        NSRange open = [text rangeOfString:@"LyricContent=\""];
        if (open.location != NSNotFound) {
            NSUInteger start = NSMaxRange(open);
            NSRange close = [text rangeOfString:@"\"" options:0
                                          range:NSMakeRange(start, text.length - start)];
            if (close.location != NSNotFound) {
                NSString *raw = [text substringWithRange:
                                 NSMakeRange(start, close.location - start)];
                raw = [raw stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
                raw = [raw stringByReplacingOccurrencesOfString:@"&apos;" withString:@"'"];
                raw = [raw stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"];
                raw = [raw stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
                raw = [raw stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
                raw = [raw stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
                raw = [raw stringByReplacingOccurrencesOfString:@"&#10;" withString:@"\n"];
                raw = [raw stringByReplacingOccurrencesOfString:@"&#13;" withString:@"\r"];
                if (raw.length > 0) {
                    return raw;
                }
            }
        }
    }

    xmlDocPtr doc = xmlReadMemory((const char *)data.bytes, (int)data.length,
                                  "qrc.xml", NULL, XML_PARSE_NONET | XML_PARSE_RECOVER);
    if (!doc) {
        return nil;
    }
    xmlNodePtr root = xmlDocGetRootElement(doc);
    NSString *content = nil;
    if (root) {
        xmlNodePtr stack[128];
        int top = 0;
        stack[top++] = root;
        while (top > 0) {
            xmlNodePtr node = stack[--top];
            if (node->type == XML_ELEMENT_NODE) {
                xmlChar *value = xmlGetProp(node, (const xmlChar *)"LyricContent");
                if (value) {
                    content = [NSString stringWithUTF8String:(const char *)value];
                    xmlFree(value);
                    if (content.length > 0) {
                        break;
                    }
                }
            }
            for (xmlNodePtr child = node->children; child; child = child->next) {
                if (child->type == XML_ELEMENT_NODE && top < 128) {
                    stack[top++] = child;
                }
            }
        }
    }
    xmlFreeDoc(doc);
    return content;
}

static NSArray<TLBLine *> *TLBQQLyricForCandidate(NSDictionary *candidate,
                                                  NSTimeInterval timeout,
                                                  NSString **outKind) {
    NSString *mid = TLBString(candidate[@"id"]);
    if (mid.length == 0) {
        return nil;
    }
    NSDictionary *body = @{
        @"comm": @{@"ct": @11, @"cv": @"1003006", @"v": @"1003006"},
        // QQ accepts a single Musicu request under `req`; this is also the
        // form already proven by the translator path in this tweak.
        @"req": @{
            @"module": @"music.musichallSong.PlayLyricInfo",
            @"method": @"GetPlayLyricInfo",
            @"param": @{
                @"songMID": mid,
                @"songID": @0,
                @"qrc": @1,
                @"trans": @1,
            },
        },
    };
    NSData *payload = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    if (!payload) {
        TLBLog(@"qq lyric mid=%@ skipped reason=invalid-request", mid);
        return nil;
    }
    NSURL *URL = [NSURL URLWithString:@"https://u.y.qq.com/cgi-bin/musicu.fcg"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = MIN(timeout, kTLBuilderRequestTimeout);
    request.HTTPBody = payload;
    TLBLog(@"qq lyric request mid=%@ timeout=%.2f", mid, timeout);
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                       @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
   forHTTPHeaderField:@"User-Agent"];
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        [request setValue:cookie forHTTPHeaderField:@"Cookie"];
    }

    NSData *responseData = TLBHTTP(request, timeout);
    id root = TLBJSON(responseData);
    if (![root isKindOfClass:[NSDictionary class]]) {
        TLBLog(@"qq lyric mid=%@ invalid-response bytes=%lu", mid,
               (unsigned long)responseData.length);
        return nil;
    }
    NSString *responseKey = [root[@"req"] isKindOfClass:[NSDictionary class]]
        ? @"req" : @"req_0";
    id response = root[responseKey];
    if (![response isKindOfClass:[NSDictionary class]]) {
        TLBLog(@"qq lyric mid=%@ missing-response keys=%@", mid,
               [[(NSDictionary *)root allKeys] componentsJoinedByString:@","]);
        return nil;
    }
    NSNumber *responseCode = [response[@"code"] respondsToSelector:@selector(integerValue)]
        ? response[@"code"] : nil;
    if (responseCode && responseCode.integerValue != 0) {
        TLBLog(@"qq lyric mid=%@ key=%@ api-code=%@", mid, responseKey, responseCode);
        return nil;
    }
    TLBLog(@"qq lyric mid=%@ key=%@ response-ok", mid, responseKey);
    id data = response;
    data = ((NSDictionary *)data)[@"data"];
    if (![data isKindOfClass:[NSDictionary class]]) {
        TLBLog(@"qq lyric mid=%@ missing-data key=%@", mid, responseKey);
        return nil;
    }
    NSString *hex = TLBString(((NSDictionary *)data)[@"lyric"]);
    if (hex.length == 0) {
        NSString *trans = TLBString(((NSDictionary *)data)[@"trans"]);
        NSString *roma = TLBString(((NSDictionary *)data)[@"roma"]);
        TLBLog(@"qq lyric mid=%@ no-payload trans=%d roma=%d", mid,
               trans.length > 0, roma.length > 0);
            return nil;
    }

    uint8_t *decrypted = NULL;
    size_t decryptedLength = 0;
    if (!TLQRCDecryptHex(hex.UTF8String, &decrypted, &decryptedLength)) {
        TLBLog(@"qq lyric mid=%@ decrypt-failed hex=%lu", mid, (unsigned long)hex.length);
        return nil;
    }
    NSData *plain = [NSData dataWithBytesNoCopy:decrypted
                                         length:decryptedLength
                                   freeWhenDone:YES];
    if (plain.length == 0) {
        TLBLog(@"qq lyric mid=%@ empty-plain", mid);
        return nil;
    }
    TLBLog(@"qq lyric mid=%@ decrypted=%lu", mid, (unsigned long)plain.length);

    NSString *content = TLBQRCContentFromXML(plain);
    TLBLog(@"qq content mid=%@ length=%lu", mid, (unsigned long)content.length);
    if (content.length > 0) {
        NSArray<TLBLine *> *lines = TLBParseQRC(content,
                                                TLBString(candidate[@"title"]),
                                                TLBString(candidate[@"artist"]));
        TLBLog(@"qq parse mid=%@ lines=%lu", mid, (unsigned long)lines.count);
        if (lines.count >= 2) {
            if (outKind) *outKind = @"qrc";
            return lines;
        }
    }

    NSString *text = [[NSString alloc] initWithData:plain encoding:NSUTF8StringEncoding];
    if (text.length > 0) {
        NSArray<TLBLine *> *lines = TLBParseLRC(text);
        if (lines.count >= 2) {
            if (outKind) *outKind = @"lrc";
            return lines;
        }
    }
    TLBLog(@"qq lyric mid=%@ parsed-no-lines", mid);
    return nil;
}

static NSArray<TLBLine *> *TLBQQLines(NSString *artist, NSString *title,
                                      double duration, NSTimeInterval timeout,
                                      NSArray<NSDictionary *> *referenceEvidence,
                                      NSString **outKind) {
    NSString *artistOnlyQuery = nil;
    NSArray<NSString *> *queries = TLBBuildSearchQueries(title, artist, &artistOnlyQuery);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    for (NSString *query in queries) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0.2) {
            TLBLog(@"qq search skipped reason=deadline remaining=%.2f", remaining);
            break;
        }
        NSUInteger limit = (artistOnlyQuery.length > 0 &&
                            [query isEqualToString:artistOnlyQuery]) ? 30 : 10;
        NSArray<NSDictionary *> *candidates = TLBQQSearch(query, limit, remaining);
        NSArray<NSDictionary *> *ranked =
            TLBRankCandidates(candidates, title, artist, duration);
        TLBLog(@"qq search query=«%@» candidates=%lu ranked=%lu",
               query, (unsigned long)candidates.count, (unsigned long)ranked.count);
        for (NSUInteger i = 0; i < MIN(candidates.count, (NSUInteger)10); i++) {
            NSDictionary *entry = candidates[i];
            TLBLog(@"qq candidate i=%lu id=%@ title=«%@» artist=«%@» dur=%.1f",
                   (unsigned long)i, entry[@"id"], entry[@"title"],
                   entry[@"artist"], [entry[@"duration"] doubleValue]);
        }
        NSUInteger tried = 0;
        for (NSDictionary *candidate in ranked) {
            remaining = [deadline timeIntervalSinceNow];
            if (tried >= 3) {
                break;
            }
            if (remaining <= 0.2) {
                TLBLog(@"qq lyric mid=%@ skipped reason=deadline remaining=%.2f",
                       candidate[@"id"], remaining);
                break;
            }
            tried++;
            TLBLog(@"qq lyric attempt=%lu mid=%@ remaining=%.2f",
                   (unsigned long)tried, candidate[@"id"], remaining);
            NSArray<TLBLine *> *lines =
                TLBQQLyricForCandidate(candidate, remaining, outKind);
            if (lines.count >= 2 && TLBHasWords(lines)) {
                if (referenceEvidence.count > 0 && !TLBLinesMatchScript(referenceEvidence, lines)) {
                    TLBLog(@"qq script.reject mid=%@ title=«%@»",
                           candidate[@"id"], candidate[@"title"]);
                    continue;
                }
                if ([candidate[@"needsEvidence"] boolValue]) {
                    if (!TLBLinesMatchEvidence(referenceEvidence, lines)) {
                        TLBLog(@"qq evidence.reject mid=%@ title=«%@»",
                               candidate[@"id"], candidate[@"title"]);
                        continue;
                    }
                    TLBLog(@"qq evidence.accept mid=%@ title=«%@»",
                           candidate[@"id"], candidate[@"title"]);
                }
                TLBLog(@"qq hit mid=%@ title=«%@» artist=«%@» lines=%lu",
                       candidate[@"id"], candidate[@"title"],
                       candidate[@"artist"], (unsigned long)lines.count);
                return lines;
            }
        }
        if (ranked.count == 0) {
            TLBLog(@"qq lyric skipped reason=no-ranked-candidates query=«%@»", query);
        }
    }
    return nil;
}

static NSArray<TLBLine *> *TLBFetchProviderLines(NSString *artist, NSString *title,
                                                 NSString *album,
                                                 NSString *appleMusicID,
                                                 double duration,
                                                 BOOL appleUntimed,
                                                 NSString *requestedProvider,
                                                 NSArray<NSDictionary *> *referenceEvidence,
                                                 NSString **outProvider,
                                                 NSString **outKind) {
    NSString *source = requestedProvider;
    // "apple" means prefer a genuinely word-timed Apple lyric. This method
    // is only reached for low-quality Apple TTML, so both external providers
    // remain eligible as fallbacks.
    // The order controls which valid result wins. It must never disable a
    // provider: a missing result from the preferred service cannot prevent
    // the other service from supplying the required word timing.
    BOOL allowNetEase = [source isEqual:@"netease"];
    BOOL allowQQ = [source isEqual:@"qq"];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:kTLBuilderProviderJoinTimeout];
    TLBLog(@"fetch source=%@ title=«%@» artist=«%@»", source, title, artist ?: @"");

    BOOL hasCatalogDuration = NO;
    if (appleMusicID.length > 0) {
        NSDictionary *catalogIdentity = [TLTrackIdentityResolver
            identityForAppleMusicID:appleMusicID timeout:1.2];
        if (catalogIdentity) {
            TLBLog(@"identity.id appleID=%@ storefront=%@ title=«%@» artist=«%@»",
                   appleMusicID, catalogIdentity[@"storefront"] ?: @"?",
                   catalogIdentity[@"title"] ?: @"", catalogIdentity[@"artist"] ?: @"");
            double catalogDuration = [catalogIdentity[@"durationMs"] doubleValue] / 1000.0;
            if (catalogDuration > 0) {
                hasCatalogDuration = YES;
                if (duration <= 0 || fabs(catalogDuration - duration) > 1.5) {
                    double oldDuration = duration;
                    duration = catalogDuration;
                    TLBLog(@"identity.duration seconds=%.3f was=%.3f", duration, oldDuration);
                }
            }
            NSString *catalogTitle = TLBString(catalogIdentity[@"title"]);
            NSString *catalogArtist = TLBString(catalogIdentity[@"artist"]);
            NSString *catalogAlbum = TLBString(catalogIdentity[@"album"]);
            if (!(TLBArtistHasEastAsianScript(title) && !TLBArtistHasEastAsianScript(catalogTitle))) {
                if (catalogTitle.length > 0) {
                    title = catalogTitle;
                }
                if (catalogArtist.length > 0) {
                    artist = catalogArtist;
                }
            }
            if (catalogAlbum.length > 0) {
                album = catalogAlbum;
            }
        } else {
            TLBLog(@"identity.id.miss appleID=%@", appleMusicID);
        }
    }

    // An asynchronously resolved album identity is preferred when available.
    // A missing result falls through immediately to the existing title search.
    if ([source isEqualToString:@"qq"] && allowQQ) {
        NSDictionary *entry =
            [TLAlbumResolver completedTrackForArtist:artist
                                               title:title
                                            duration:duration
                                            provider:@"qq"];
        if (entry && [deadline timeIntervalSinceNow] > 0.2) {
            NSString *kind = nil;
            NSArray<TLBLine *> *lines =
                TLBQQLyricForCandidate(entry, [deadline timeIntervalSinceNow], &kind);
            if (lines.count >= 2 && TLBHasWords(lines)) {
                if (outProvider) *outProvider = @"qq";
                if (outKind) *outKind = kind ?: @"qrc";
                TLBLog(@"album.hit provider=qq id=%@ lines=%lu",
                       entry[@"id"], (unsigned long)lines.count);
                return lines;
            }
        }
    }
    if ([source isEqualToString:@"netease"] && allowNetEase) {
        NSDictionary *entry =
            [TLAlbumResolver completedTrackForArtist:artist
                                               title:title
                                            duration:duration
                                            provider:@"netease"];
        if (entry && [deadline timeIntervalSinceNow] > 0.2) {
            NSString *kind = nil;
            NSArray<TLBLine *> *lines =
                TLBNetEaseLyricForID([entry[@"id"] longLongValue],
                                     [deadline timeIntervalSinceNow], &kind);
            if (lines.count >= 2 && TLBHasWords(lines)) {
                if (outProvider) *outProvider = @"netease";
                if (outKind) *outKind = kind ?: @"lrc";
                TLBLog(@"album.hit provider=netease id=%@ lines=%lu",
                       entry[@"id"], (unsigned long)lines.count);
                return lines;
            }
        }
    }

    NSDictionary *identity = [TLTrackIdentityResolver
        identityForArtist:artist title:title album:album duration:duration timeout:MIN(0.9, MAX(0, [deadline timeIntervalSinceNow]))];
    double identityDuration = [identity[@"durationMs"] doubleValue] / 1000.0;
    if (identityDuration > 0) {
        if (!hasCatalogDuration &&
            (duration <= 0 || (identityDuration > duration + 1.5 && identityDuration - duration <= 30.0))) {
            double oldDuration = duration;
            duration = identityDuration;
            TLBLog(@"identity.duration seconds=%.3f was=%.3f", duration, oldDuration);
        } else {
            TLBLog(@"identity.duration ignored original=%.3f identity=%.3f", duration, identityDuration);
        }
    }
    NSString *identityTitle = TLBString(identity[@"title"]);
    NSString *identityArtist = TLBString(identity[@"artist"]);
    if (identityTitle.length > 0 && identityArtist.length > 0 &&
        (![[TLBNormalize(identityTitle) lowercaseString]
            isEqualToString:[TLBNormalize(title) lowercaseString]] ||
         ![[TLBLatinNormalize(identityArtist) lowercaseString]
            isEqualToString:[TLBLatinNormalize(artist) lowercaseString]])) {
        TLBLog(@"identity.bridge appleID=%@ title=«%@» artist=«%@» album=«%@» durationMs=%@ score=%@",
               identity[@"appleMusicID"] ?: @"?",
               identityTitle, identityArtist, TLBString(identity[@"album"]),
               identity[@"durationMs"] ?: @0, identity[@"score"] ?: @0);
        title = identityTitle;
        artist = identityArtist;
    } else if (!identity) {
        TLBLog(@"identity.none title=«%@» artist=«%@» dur=%.3f",
               title ?: @"", artist ?: @"", duration);
    }

    // These independent provider jobs are launched by the song operation.
    NSString *kind = nil;
    NSTimeInterval remaining = MIN(kTLBuilderProviderBudget, [deadline timeIntervalSinceNow]);
    if (remaining <= 0.2) return nil;
    NSArray<TLBLine *> *lines = allowNetEase
        ? TLBNetEaseLines(artist, title, duration, remaining, referenceEvidence, &kind)
        : TLBQQLines(artist, title, duration, remaining, referenceEvidence, &kind);
    if (TLBHasWords(lines)) {
        if (outProvider) *outProvider = source;
        if (outKind) *outKind = kind;
        return lines;
    }

    // A line-only LRC cannot satisfy the TTML word-level requirement. Do not
    // silently downgrade a low-quality Apple lyric into another line-only
    // representation; the caller will retain the original Apple TTML.
    return nil;
}

#pragma mark - Apple TTML quality

typedef struct {
    BOOL parsed;
    BOOL lowQuality;
    BOOL untimed;
    BOOL wordTimed;
    NSInteger lineCount;
    NSInteger timedLineCount;
    NSInteger wordSpanCount;
    double firstBegin;
    double lastEnd;
    char timing[16];
} TLBQuality;

static double TLBSecondsFromClock(NSString *clock) {
    if (clock.length == 0) {
        return -1;
    }
    double seconds = 0;
    NSArray<NSString *> *parts = [clock componentsSeparatedByString:@":"];
    for (NSString *part in parts) {
        seconds = seconds * 60.0 + part.doubleValue;
    }
    return seconds;
}

static void TLBCollectWordSpans(xmlNodePtr node, NSInteger *count) {
    for (xmlNodePtr child = node->children; child; child = child->next) {
        if (child->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (xmlStrEqual(child->name, (const xmlChar *)"span") &&
            xmlHasProp(child, (const xmlChar *)"begin")) {
            (*count)++;
        }
        TLBCollectWordSpans(child, count);
    }
}

static TLBQuality TLBQualityForTTML(NSString *ttml) {
    TLBQuality quality;
    memset(&quality, 0, sizeof(quality));
    quality.firstBegin = -1;
    if (ttml.length == 0) {
        return quality;
    }
    NSData *utf8 = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) {
        return quality;
    }
    xmlDocPtr doc = xmlReadMemory((const char *)utf8.bytes, (int)utf8.length,
                                  "lyrics.ttml", NULL,
                                  XML_PARSE_NONET | XML_PARSE_RECOVER);
    if (!doc) {
        return quality;
    }
    xmlNodePtr root = xmlDocGetRootElement(doc);
    if (!root) {
        xmlFreeDoc(doc);
        return quality;
    }

    const char *itunesHref = "http://music.apple.com/lyric-ttml-internal";
    xmlChar *timing = xmlGetNsProp(root, (const xmlChar *)"timing",
                                   (const xmlChar *)itunesHref);
    if (timing) {
        strncpy(quality.timing, (const char *)timing, sizeof(quality.timing) - 1);
        xmlFree(timing);
    }

    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    if (context) {
        xmlXPathObjectPtr result = xmlXPathEvalExpression(
            (const xmlChar *)"//*[local-name()='p']", context);
        if (result && result->nodesetval) {
            xmlNodeSetPtr set = result->nodesetval;
            for (int i = 0; i < set->nodeNr; i++) {
                xmlNodePtr paragraph = set->nodeTab[i];
                if (!paragraph || paragraph->type != XML_ELEMENT_NODE) {
                    continue;
                }
                quality.lineCount++;
                if (xmlHasProp(paragraph, (const xmlChar *)"begin")) {
                    quality.timedLineCount++;
                }
                xmlChar *begin = xmlGetProp(paragraph, (const xmlChar *)"begin");
                if (begin) {
                    double value = TLBSecondsFromClock(
                        [NSString stringWithUTF8String:(const char *)begin]);
                    if (value >= 0 &&
                        (quality.firstBegin < 0 || value < quality.firstBegin)) {
                        quality.firstBegin = value;
                    }
                    xmlFree(begin);
                }
                xmlChar *end = xmlGetProp(paragraph, (const xmlChar *)"end");
                if (end) {
                    double value = TLBSecondsFromClock(
                        [NSString stringWithUTF8String:(const char *)end]);
                    if (value > quality.lastEnd) {
                        quality.lastEnd = value;
                    }
                    xmlFree(end);
                }
                TLBCollectWordSpans(paragraph, &quality.wordSpanCount);
            }
        }
        if (result) {
            xmlXPathFreeObject(result);
        }
        xmlXPathFreeContext(context);
    }
    xmlFreeDoc(doc);

    quality.parsed = YES;
    // Require real word coverage, not one incidental span in a line-timed
    // document. Every timed paragraph must participate in the word timeline.
    quality.wordTimed = quality.wordSpanCount >= 2 &&
                        quality.wordSpanCount >= quality.timedLineCount;
    BOOL timingNone = strcasecmp(quality.timing, "None") == 0;
    quality.untimed = timingNone || quality.timedLineCount == 0 ||
                      quality.timedLineCount * 2 < quality.lineCount;
    quality.lowQuality = quality.untimed || !quality.wordTimed;
    return quality;
}

static BOOL TLBHasNonEmptyTranslation(NSString *ttml) {
    if (ttml.length == 0) {
        return NO;
    }
    NSData *utf8 = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) {
        return NO;
    }
    xmlDocPtr doc = xmlReadMemory((const char *)utf8.bytes, (int)utf8.length,
                                  "lyrics.ttml", NULL,
                                  XML_PARSE_NONET | XML_PARSE_RECOVER);
    if (!doc) {
        return NO;
    }
    BOOL found = NO;
    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    if (context) {
        xmlXPathObjectPtr result = xmlXPathEvalExpression(
            (const xmlChar *)"//*[local-name()='translation' and (starts-with(translate(@*[local-name()='lang'], 'ABCDEFGHIJKLMNOPQRSTUVWXYZ', 'abcdefghijklmnopqrstuvwxyz'), 'zh-hans') or @*[local-name()='lang']='zh-cn' or @*[local-name()='lang']='zh')]/*[local-name()='text' and @for]", context);
        if (result && result->nodesetval) {
            for (int i = 0; i < result->nodesetval->nodeNr; i++) {
                xmlNodePtr node = result->nodesetval->nodeTab[i];
                xmlChar *content = node ? xmlNodeGetContent(node) : NULL;
                if (content) {
                    NSString *text = [NSString stringWithUTF8String:(const char *)content];
                    found = [text stringByTrimmingCharactersInSet:
                             NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
                    xmlFree(content);
                }
                if (found) break;
            }
        }
        if (result) xmlXPathFreeObject(result);
        xmlXPathFreeContext(context);
    }
    xmlFreeDoc(doc);
    return found;
}

/// Fetches Apple's localized, word-timed TTML using configured desktop web
/// credentials. The response already contains the
/// translation map, so it must be kept as TTML instead of rebuilt from lines.
static NSString *TLBAppleOfficialTTMLForID(NSString *appleMusicID,
                                           NSTimeInterval timeout) {
    if (appleMusicID.length == 0 || timeout <= 0 ||
        [appleMusicID rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) {
        return nil;
    }
    NSString *authorization = TLAppleLyricsAuthorizationToken();
    NSString *mediaToken = TLAppleLyricsMediaUserToken();
    if (authorization.length == 0 || mediaToken.length == 0) {
        TLBLog(@"apple official skipped reason=no-session-token id=%@ bearer=%d media=%d source=settings",
               appleMusicID, authorization.length > 0, mediaToken.length > 0);
        return nil;
    }

    NSString *country = TLAppleLyricsStorefront() ?: [[NSLocale currentLocale].countryCode lowercaseString];
    if (country.length != 2) country = @"cn";
    NSArray<NSString *> *storefronts = @[country, @"cn", @"us", @"jp", @"kr"];
    NSMutableArray<NSString *> *unique = [NSMutableArray array];
    for (NSString *storefront in storefronts) {
        if (storefront.length == 2 && ![unique containsObject:storefront]) {
            [unique addObject:storefront];
        }
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    NSString *wordFallback = nil;
    for (NSString *storefront in unique) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0.25) break;
        NSString *url = [NSString stringWithFormat:
            @"https://amp-api.music.apple.com/v1/catalog/%@/songs/%@/syllable-lyrics?l%%5Blyrics%%5D=zh-hans-cn&l%%5Bscript%%5D=zh-Hans&extend=ttmlLocalizations",
            storefront, appleMusicID];
        NSData *data = TLBHTTPGet(url, @{
            @"Authorization": authorization,
            @"Media-User-Token": mediaToken,
            @"Origin": @"https://music.apple.com",
            @"Referer": @"https://music.apple.com/",
            @"Accept": @"application/json",
        }, remaining);
        id root = TLBJSON(data);
        NSDictionary *item = [root isKindOfClass:[NSDictionary class]]
            ? [root[@"data"] isKindOfClass:[NSArray class]] ? [root[@"data"] firstObject] : nil
            : nil;
        NSDictionary *attributes = [item isKindOfClass:[NSDictionary class]] ? item[@"attributes"] : nil;
        NSString *ttml = [attributes isKindOfClass:[NSDictionary class]]
            ? TLBString(attributes[@"ttmlLocalizations"]) : nil;
        TLBQuality quality = TLBQualityForTTML(ttml);
        BOOL hasTranslation = TLBHasNonEmptyTranslation(ttml);
        if (quality.parsed && quality.wordTimed && !wordFallback) wordFallback = ttml;
        if (!wordFallback && [attributes isKindOfClass:NSDictionary.class]) {
            NSString *plain = TLBString(attributes[@"ttml"]);
            if (TLBQualityForTTML(plain).wordTimed) wordFallback = plain;
        }
        if (quality.parsed && quality.wordTimed && hasTranslation) {
            TLBLog(@"apple official hit id=%@ storefront=%@ lines=%ld wordSpans=%ld",
                   appleMusicID, storefront, (long)quality.lineCount,
                   (long)quality.wordSpanCount);
            return ttml;
        }
        if (wordFallback.length) return wordFallback;
        TLBLog(@"apple official miss id=%@ storefront=%@ parsed=%d wordTimed=%d translation=%d",
               appleMusicID, storefront, quality.parsed, quality.wordTimed,
               hasTranslation);
    }
    return wordFallback;
}

#pragma mark - TTML building

static NSString *TLBTimeString(double seconds) {
    if (!isfinite(seconds) || seconds < 0) {
        seconds = 0;
    }
    long long milliseconds = (long long)llround(seconds * 1000.0);
    long long totalSeconds = milliseconds / 1000;
    long long millis = milliseconds % 1000;
    if (totalSeconds < 60) {
        return [NSString stringWithFormat:@"%lld.%03lld", totalSeconds, millis];
    }
    long long minutes = totalSeconds / 60;
    long long secs = totalSeconds % 60;
    if (minutes < 60) {
        return [NSString stringWithFormat:@"%lld:%02lld.%03lld",
                minutes, secs, millis];
    }
    long long hours = minutes / 60;
    minutes %= 60;
    return [NSString stringWithFormat:@"%lld:%02lld:%02lld.%03lld",
            hours, minutes, secs, millis];
}

static void TLBSetStringProp(xmlNodePtr node, const char *name, NSString *value) {
    if (node && value) {
        xmlSetProp(node, (const xmlChar *)name, (const xmlChar *)value.UTF8String);
    }
}

static NSString *TLBSanitizeXMLText(NSString *text) {
    if (text.length == 0) {
        return text ?: @"";
    }
    NSMutableString *clean = nil;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        BOOL illegal = (c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) ||
                       c == 0xFFFE || c == 0xFFFF;
        if (illegal) {
            if (!clean) {
                clean = [[text substringToIndex:i] mutableCopy];
            }
        } else if (clean) {
            [clean appendFormat:@"%C", c];
        }
    }
    return clean ?: text;
}

static void TLBSetElementTextContent(xmlNodePtr node, NSString *text) {
    if (!node) {
        return;
    }
    xmlNodePtr child = node->children;
    while (child) {
        xmlNodePtr next = child->next;
        xmlUnlinkNode(child);
        xmlFreeNode(child);
        child = next;
    }
    NSString *sanitized = TLBSanitizeXMLText(text);
    if (sanitized.length > 0) {
        xmlNodePtr textNode = xmlNewText((const xmlChar *)(sanitized.UTF8String ?: ""));
        if (textNode) {
            xmlAddChild(node, textNode);
        }
    }
}

static NSString *TLBBuildTTML(NSArray<TLBLine *> *lines, NSString *language,
                              double duration) {
    if (lines.count < 2) {
        return nil;
    }
    BOOL wordTimed = TLBHasWords(lines);
    double firstStart = lines.firstObject.start;
    double lastEnd = lines.lastObject.end;
    for (TLBLine *line in lines) {
        firstStart = MIN(firstStart, line.start);
        lastEnd = MAX(lastEnd, line.end);
    }
    if (duration > 0 && lastEnd > duration) {
        lastEnd = duration;
    }
    if (lastEnd <= firstStart) {
        lastEnd = firstStart + 1.0;
    }

    xmlDocPtr doc = xmlNewDoc((const xmlChar *)"1.0");
    if (!doc) {
        return nil;
    }
    xmlNodePtr root = xmlNewNode(NULL, (const xmlChar *)"tt");
    if (!root) {
        xmlFreeDoc(doc);
        return nil;
    }
    xmlDocSetRootElement(doc, root);

    xmlNsPtr ttNs = xmlNewNs(root, (const xmlChar *)"http://www.w3.org/ns/ttml", NULL);
    xmlSetNs(root, ttNs);
    xmlNsPtr itunesNs = xmlNewNs(
        root, (const xmlChar *)"http://music.apple.com/lyric-ttml-internal",
        (const xmlChar *)"itunes");
    xmlNsPtr ttmNs = xmlNewNs(
        root, (const xmlChar *)"http://www.w3.org/ns/ttml#metadata",
        (const xmlChar *)"ttm");
    xmlNsPtr xmlNs = xmlSearchNsByHref(
        doc, root, (const xmlChar *)"http://www.w3.org/XML/1998/namespace");
    if (!xmlNs) {
        xmlNs = xmlNewNs(
            root, (const xmlChar *)"http://www.w3.org/XML/1998/namespace",
            (const xmlChar *)"xml");
    }

    if (itunesNs) {
        xmlSetNsProp(root, itunesNs, (const xmlChar *)"timing",
                     (const xmlChar *)(wordTimed ? "Word" : "Line"));
    }
    if (xmlNs && language.length > 0) {
        xmlSetNsProp(root, xmlNs, (const xmlChar *)"lang",
                     (const xmlChar *)language.UTF8String);
    }

    xmlNodePtr head = xmlNewChild(root, ttNs, (const xmlChar *)"head", NULL);
    xmlNodePtr metadata = head
        ? xmlNewChild(head, ttNs, (const xmlChar *)"metadata", NULL) : NULL;
    if (metadata) {
        if (ttmNs) {
            xmlNodePtr agent = xmlNewChild(metadata, ttmNs,
                                           (const xmlChar *)"agent", NULL);
            if (agent) {
                xmlSetProp(agent, (const xmlChar *)"type", (const xmlChar *)"person");
                if (xmlNs) {
                    xmlSetNsProp(agent, xmlNs, (const xmlChar *)"id",
                                 (const xmlChar *)"v1");
                }
            }
        }
        xmlNodePtr itunesMetadata = xmlNewChild(
            metadata, NULL, (const xmlChar *)"iTunesMetadata", NULL);
        if (itunesMetadata) {
            xmlNsPtr defaultNs = xmlNewNs(
                itunesMetadata,
                (const xmlChar *)"http://music.apple.com/lyric-ttml-internal", NULL);
            if (defaultNs) {
                xmlSetNs(itunesMetadata, defaultNs);
                xmlNewChild(itunesMetadata, defaultNs,
                            (const xmlChar *)"translations", NULL);
                xmlNewChild(itunesMetadata, defaultNs,
                            (const xmlChar *)"songwriters", NULL);
            }
        }
    }

    xmlNodePtr body = xmlNewChild(root, ttNs, (const xmlChar *)"body", NULL);
    if (!body) {
        xmlFreeDoc(doc);
        return nil;
    }
    TLBSetStringProp(body, "dur", TLBTimeString(duration > 0 ? duration : lastEnd));

    xmlNodePtr div = xmlNewChild(body, ttNs, (const xmlChar *)"div", NULL);
    if (!div) {
        xmlFreeDoc(doc);
        return nil;
    }
    TLBSetStringProp(div, "begin", TLBTimeString(firstStart));
    TLBSetStringProp(div, "end", TLBTimeString(lastEnd));

    NSInteger keyIndex = 1;
    for (TLBLine *line in lines) {
        xmlNodePtr paragraph = xmlNewChild(div, ttNs, (const xmlChar *)"p", NULL);
        if (!paragraph) {
            continue;
        }
        TLBSetStringProp(paragraph, "begin", TLBTimeString(line.start));
        TLBSetStringProp(paragraph, "end", TLBTimeString(line.end));
        if (itunesNs) {
            NSString *key = [NSString stringWithFormat:@"L%ld", (long)keyIndex++];
            xmlSetNsProp(paragraph, itunesNs, (const xmlChar *)"key",
                         (const xmlChar *)key.UTF8String);
        }
        if (ttmNs) {
            xmlSetNsProp(paragraph, ttmNs, (const xmlChar *)"agent",
                         (const xmlChar *)"v1");
        }

        if (line.words.count > 0) {
            // Wrap the timed word spans in one line-timed span. The existing
            // injection code appends the translation to the last direct child
            // span; without this wrapper it would land inside the last word
            // and inherit that word's short timing instead of the whole line.
            xmlNodePtr wrapper = xmlNewChild(paragraph, ttNs,
                                             (const xmlChar *)"span", NULL);
            if (wrapper) {
                TLBSetStringProp(wrapper, "begin", TLBTimeString(line.start));
                TLBSetStringProp(wrapper, "end", TLBTimeString(line.end));
            }
            for (TLBWord *word in line.words) {
                xmlNodePtr span = xmlNewChild(wrapper ?: paragraph, ttNs,
                                              (const xmlChar *)"span", NULL);
                if (!span) {
                    continue;
                }
                TLBSetStringProp(span, "begin", TLBTimeString(word.start));
                TLBSetStringProp(span, "end", TLBTimeString(word.end));
                TLBSetElementTextContent(span, word.text);
            }
        } else {
            TLBSetElementTextContent(paragraph, line.text);
        }
    }

    xmlChar *memory = NULL;
    int size = 0;
    xmlDocDumpMemory(doc, &memory, &size);
    xmlFreeDoc(doc);
    if (!memory || size <= 0) {
        if (memory) {
            xmlFree(memory);
        }
        return nil;
    }
    NSData *output = [NSData dataWithBytes:memory length:(NSUInteger)size];
    xmlFree(memory);
    return [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding];
}

#pragma mark - Cache

static NSString *TLBSHA1(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSString *TLBSourcePreference(void);

static NSString *TLBEffectiveSourceForTrack(NSString *artist, NSString *title) {
    NSString *ttmlOverride = [TLSongCacheManager ttmlSourceOverrideForArtist:artist title:title];
    if (ttmlOverride.length > 0 && [@[@"apple", @"netease", @"qq"] containsObject:ttmlOverride]) {
        return ttmlOverride;
    }
    if (ttmlOverride.length == 0) {
        NSString *transOverride = [TLSongCacheManager translationSourceOverrideForArtist:artist title:title];
        if ([transOverride isEqualToString:@"apple"]) {
            return @"apple";
        }
    }
    return TLBSourcePreference();
}

static NSString *TLBCacheKey(NSString *artist, NSString *title, NSString *album,
                             NSString *appleMusicID, double duration) {
    return [NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@\x1f%@",
            TLBNormalize(artist ?: @""), TLBNormalize(title ?: @""),
            TLBNormalize(album ?: @""), TLBEffectiveSourceForTrack(artist, title),
            kTLBuilderVersion];
}

static NSString *TLBStableCacheKey(NSString *artist, NSString *title, double duration) {
    return [NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@",
            TLBNormalize(artist ?: @""), TLBNormalize(title ?: @""),
            TLBEffectiveSourceForTrack(artist, title), kTLBuilderVersion];
}

static NSString *TLBLegacyCacheKey(NSString *artist, NSString *title, NSString *album,
                                   NSString *appleMusicID, double duration) {
    long long bucket = duration > 0 ? (long long)floor(duration / 5.0) : 0;
    NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    NSString *source = preferences[TLKeyTranslationSource];
    if (![source isEqualToString:@"netease"] && ![source isEqualToString:@"qq"]) source = @"auto";
    return [NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@\x1f%lld\x1f%@\x1f%@",
            artist ?: @"", title ?: @"", album ?: @"", appleMusicID ?: @"", bucket,
            source, kTLLegacyBuilderVersion];
}

static NSString *TLBCacheDirectory(void) {
    static NSString *directory;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *base = TLTranslationCacheDirectory();
        if (base.length > 0) {
            directory = [base stringByAppendingPathComponent:@"ttml"];
            [[NSFileManager defaultManager] createDirectoryAtPath:directory
                                     withIntermediateDirectories:YES
                                                      attributes:nil
                                                           error:NULL];
        }
    });
    return directory;
}

static NSString *TLBCachePath(NSString *key) {
    NSString *directory = TLBCacheDirectory();
    if (directory.length == 0 || key.length == 0) {
        return nil;
    }
    return [directory stringByAppendingPathComponent:
            [TLBSHA1(key) stringByAppendingPathExtension:@"ttml"]];
}

static NSMutableDictionary<NSString *, NSString *> *TLBMemoryCache;
static NSMutableDictionary<NSString *, NSString *> *TLBNegativeMemoryCache;
static NSLock *TLBCacheLock;

static void TLBEnsureCache(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLBMemoryCache = [NSMutableDictionary dictionary];
        TLBNegativeMemoryCache = [NSMutableDictionary dictionary];
        TLBCacheLock = [[NSLock alloc] init];
    });
}

static NSString *TLBCachedTTML(NSString *key) {
    TLBEnsureCache();
    [TLBCacheLock lock];
    NSString *memory = TLBMemoryCache[key];
    [TLBCacheLock unlock];
    if (memory.length > 0) {
        return memory;
    }
    NSString *path = TLBCachePath(key);
    if (path.length == 0) {
        return nil;
    }
    NSError *error = nil;
    NSString *text = [NSString stringWithContentsOfFile:path
                                              encoding:NSUTF8StringEncoding
                                                 error:&error];
    if (text.length == 0 || ![text containsString:@"<tt"] ||
        ![text containsString:@"<body"]) {
        return nil;
    }
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8.length || ![[[NSXMLParser alloc] initWithData:utf8] parse]) {
        return nil;
    }
    [TLBCacheLock lock];
    if (TLBMemoryCache.count >= 16) {
        [TLBMemoryCache removeAllObjects];
    }
    TLBMemoryCache[key] = text;
    [TLBCacheLock unlock];
    return text;
}

static void TLBStoreTTML(NSString *key, NSString *ttml) {
    if (key.length == 0 || ttml.length == 0) {
        return;
    }
    TLBEnsureCache();
    [TLBCacheLock lock];
    if (TLBMemoryCache.count >= 16) {
        [TLBMemoryCache removeAllObjects];
    }
    TLBMemoryCache[key] = ttml;
    [TLBCacheLock unlock];

    NSString *path = TLBCachePath(key);
    if (path.length > 0) {
        [[NSFileManager defaultManager]
            createDirectoryAtPath:[path stringByDeletingLastPathComponent]
      withIntermediateDirectories:YES
                       attributes:nil
                            error:NULL];
        [ttml writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}

#pragma mark - Public

static NSDictionary *TLBExternalResult(NSString *, NSString *, NSString *, NSString *, NSString *, double, NSString *);

static NSDictionary *TLBReadCachedResult(NSString *key, NSString *ttml) {
    if (!TLBQualityForTTML(ttml).wordTimed) return nil;
    NSDictionary *metadata = [NSDictionary dictionaryWithContentsOfFile:[TLBCachePath(key) stringByAppendingString:@".meta.plist"]];
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:@{@"ttml":ttml, @"cached":@YES}];
    if ([metadata[@"hash"] isEqual:TLBSHA1(ttml)]) [result addEntriesFromDictionary:metadata];
    // Historical cache entries have no provider receipt. Never infer a provider
    // from the current setting. The old Apple-only metadata format is identifiable.
    if (!result[@"provider"] && [TLTTML inlineOfficialChineseTranslationsInTTML:ttml style:TLTranslationStylePlain].length) {
        // The metadata format supports bilingual rendering, but an old file
        // without a receipt cannot prove which service supplied it.
        result[@"officialTranslation"] = @YES;
    }
    return result;
}

static NSArray<NSString *> *TLBResolvedSourceOrder(NSString *artist, NSString *title) {
    NSString *ttmlOverride = [TLSongCacheManager ttmlSourceOverrideForArtist:artist title:title];
    if ([ttmlOverride isEqualToString:@"off"]) {
        return @[];
    }
    if (ttmlOverride.length > 0 && [@[@"apple", @"netease", @"qq"] containsObject:ttmlOverride]) {
        return @[ttmlOverride];
    }
    NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    NSArray *savedOrder = preferences[@"TTMLSourceOrder"];
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    NSString *transOverride = [TLSongCacheManager translationSourceOverrideForArtist:artist title:title];
    if ([transOverride isEqualToString:@"apple"]) {
        [order addObject:@"apple"];
    }
    if ([savedOrder isKindOfClass:NSArray.class]) {
        for (id value in savedOrder) {
            if ([@[@"apple", @"netease", @"qq"] containsObject:value] && ![order containsObject:value]) {
                [order addObject:value];
            }
        }
    }
    if (!order.count) {
        [order addObject:TLBEffectiveSourceForTrack(artist, title)];
    }
    for (NSString *value in @[@"apple", @"netease", @"qq"]) {
        if (![order containsObject:value]) {
            [order addObject:value];
        }
    }
    return order;
}

static NSString *TLBNoTTMLMetaPath(NSString *key) {
    NSString *base = TLBCachePath(key);
    return base.length > 0 ? [base stringByAppendingString:@".meta.plist"] : nil;
}

static BOOL TLBHasNoTTMLMarkerForKey(NSString *key, NSString *orderSignature) {
    if (key.length == 0) {
        return NO;
    }
    TLBEnsureCache();
    [TLBCacheLock lock];
    NSString *cachedOrder = TLBNegativeMemoryCache[key];
    [TLBCacheLock unlock];
    if ([cachedOrder isEqualToString:orderSignature]) {
        return YES;
    }
    NSString *metaPath = TLBNoTTMLMetaPath(key);
    if (metaPath.length == 0) {
        return NO;
    }
    NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
    if ([meta isKindOfClass:[NSDictionary class]] &&
        [meta[@"noWordTimedTTML"] boolValue] &&
        [meta[@"sourceOrder"] isKindOfClass:[NSString class]] &&
        [meta[@"sourceOrder"] isEqualToString:orderSignature]) {
        [TLBCacheLock lock];
        if (TLBNegativeMemoryCache.count >= 256) {
            [TLBNegativeMemoryCache removeAllObjects];
        }
        TLBNegativeMemoryCache[key] = orderSignature;
        [TLBCacheLock unlock];
        return YES;
    }
    return NO;
}

static BOOL TLBHasNoTTMLMarker(NSString *key, NSString *stableKey, NSString *orderSignature) {
    return TLBHasNoTTMLMarkerForKey(key, orderSignature) ||
        (![stableKey isEqualToString:key] && TLBHasNoTTMLMarkerForKey(stableKey, orderSignature));
}

static BOOL TLBStoreNoTTMLMarker(NSString *key, NSString *artist, NSString *title,
                                 NSString *album, double duration, NSString *orderSignature) {
    if (key.length == 0) {
        return NO;
    }
    TLBEnsureCache();
    @synchronized (TLTTMLBuilder.class) {
        if (TLBCachedTTML(key).length > 0) {
            return NO;
        }
        NSString *metaPath = TLBNoTTMLMetaPath(key);
        if (metaPath.length == 0) {
            return NO;
        }
        [[NSFileManager defaultManager]
            createDirectoryAtPath:[metaPath stringByDeletingLastPathComponent]
      withIntermediateDirectories:YES
                       attributes:nil
                            error:NULL];
        NSDictionary *marker = @{
            @"noWordTimedTTML": @YES,
            @"artist": artist ?: @"",
            @"title": title ?: @"",
            @"album": album ?: @"",
            @"duration": @(duration),
            @"fetchedAt": @([[NSDate date] timeIntervalSince1970]),
            @"sourceOrder": orderSignature ?: @"",
        };
        if (![marker writeToFile:metaPath atomically:YES]) {
            return NO;
        }
        [TLBCacheLock lock];
        if (TLBNegativeMemoryCache.count >= 256) {
            [TLBNegativeMemoryCache removeAllObjects];
        }
        TLBNegativeMemoryCache[key] = orderSignature ?: @"";
        [TLBCacheLock unlock];
        return YES;
    }
}

static void TLBStoreResult(NSString *key, NSDictionary *result,
                           NSString *artist, NSString *title,
                           NSString *album, double duration) {
    // Operations for different album metadata can share the stable song key.
    // Serialize file/receipt writes and never replace a translated official
    // cache with an older word-only result from another operation.
    TLBEnsureCache();
    @synchronized (TLTTMLBuilder.class) {
        NSString *existingTTML = TLBCachedTTML(key);
        NSDictionary *existing = existingTTML.length ? TLBReadCachedResult(key, existingTTML) : nil;
        if ([existing[@"officialTranslation"] boolValue] && ![result[@"officialTranslation"] boolValue]) return;
        NSString *ttml = result[@"ttml"];
        TLBStoreTTML(key, ttml);
        [TLBCacheLock lock];
        [TLBNegativeMemoryCache removeObjectForKey:key];
        [TLBCacheLock unlock];
        NSMutableDictionary *receipt = [result mutableCopy];
        [receipt removeObjectForKey:@"ttml"];
        receipt[@"hash"] = TLBSHA1(ttml);
        receipt[@"artist"] = artist ?: @"";
        receipt[@"title"] = title ?: @"";
        receipt[@"album"] = album ?: @"";
        receipt[@"duration"] = @(duration);
        receipt[@"fetchedAt"] = @([[NSDate date] timeIntervalSince1970]);
        [receipt writeToFile:[TLBCachePath(key) stringByAppendingString:@".meta.plist"] atomically:YES];
    }
}

static NSMutableDictionary *TLBFlights(void) {
    static NSMutableDictionary *flights;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ flights = [NSMutableDictionary dictionary]; });
    return flights;
}

static TLLyricsRace *TLBStartSongOperation(NSString *ttml, NSString *artist, NSString *title,
    NSString *album, NSString *appleMusicID, double duration, NSString *key, NSString *stableKey,
    BOOL needsWords, BOOL needsOfficial) {
    NSMutableDictionary *flights = TLBFlights();
    @synchronized (flights) {
        NSArray<NSString *> *order = TLBResolvedSourceOrder(artist, title);
        NSString *orderSignature = [order componentsJoinedByString:@","];
        NSMutableArray *providers = [NSMutableArray array];
        for (NSString *value in order) {
            if (([value isEqual:@"apple"] && needsOfficial) || (![value isEqual:@"apple"] && needsWords)) [providers addObject:value];
        }
        // A completed no-op must not suppress a later request that needs words
        // or new credentials. Keep token values out of the operation key/logs.
        NSString *configuration = [NSString stringWithFormat:@"%@/%@/%@/%@",
            orderSignature, TLAppleLyricsStorefront() ?: @"",
            TLAppleLyricsAuthorizationToken() ?: @"", TLAppleLyricsMediaUserToken() ?: @""];
        NSString *flightKey = [key stringByAppendingFormat:@"/%@", TLBSHA1(configuration)];
        NSDictionary *previous = flights[flightKey];
        TLLyricsRace *existing = previous[@"race"];
        NSTimeInterval age = -[previous[@"started"] timeIntervalSinceNow];
        NSTimeInterval reuse = existing.bestResult ? 60.0 : (existing.isFinished ? 3.0 : 15.0);
        if (existing && age < reuse && [[NSSet setWithArray:providers] isSubsetOfSet:previous[@"providers"]]) return existing;
        TLLyricsRace *race = [[TLLyricsRace alloc] initWithProviders:providers];
        if (!providers.count) return race;
        if (flights.count > 64) {
            for (NSString *old in [flights.allKeys copy]) {
                if (-[flights[old][@"started"] timeIntervalSinceNow] >= 60) [flights removeObjectForKey:old];
            }
        }
        flights[flightKey] = @{@"race":race, @"started":[NSDate date], @"providers":[NSSet setWithArray:providers]};
        for (NSString *provider in providers) {
            dispatch_async(TLBProviderQueue(), ^{
                @autoreleasepool {
                    NSDictionary *result = nil;
                    @try {
                        if ([provider isEqual:@"apple"]) {
                            NSString *requestID = [TLAppleMusicIdentity catalogIDFromValue:appleMusicID];
                            NSString *identitySource = @"now-playing";
                            if (!requestID.length && TLAppleLyricsMediaUserToken().length) {
                                NSDictionary *identity = [TLTrackIdentityResolver catalogIdentityForArtist:artist
                                    title:title album:album duration:duration timeout:3.0];
                                requestID = [TLAppleMusicIdentity catalogIDFromValue:identity[@"appleMusicID"]];
                                identitySource = @"catalog-search";
                            }
                            NSString *official = requestID.length ? TLBAppleOfficialTTMLForID(requestID, 3.5) : nil;
                            if (official.length) result = @{@"ttml":official, @"provider":@"apple",
                                @"officialTranslation":@(TLBHasNonEmptyTranslation(official)),
                                @"appleOfficialCatalogID":requestID, @"appleOfficialIdentitySource":identitySource};
                        } else {
                            result = TLBExternalResult(ttml, artist, title, album, appleMusicID, duration, provider);
                        }
                    } @catch (NSException *exception) {
                        TLBLog(@"provider.failure name=%@ exception=%@", provider, exception.name);
                    }
                    [race finishProvider:provider result:result];
                    // Only the best completed result may replace this song's
                    // cache; late work never changes another playback's status.
                    @synchronized (race) {
                        NSDictionary *best = race.bestResult;
                        if (best) {
                            TLBStoreResult(key, best, artist, title, album, duration);
                            if (![key isEqual:stableKey]) TLBStoreResult(stableKey, best, artist, title, album, duration);
                        } else if (race.isFinished && needsWords) {
                            BOOL wrote = TLBStoreNoTTMLMarker(key, artist, title, album, duration, orderSignature);
                            if (![key isEqual:stableKey]) {
                                TLBStoreNoTTMLMarker(stableKey, artist, title, album, duration, orderSignature);
                            }
                            if (wrote) {
                                TLBLog(@"negative-cache.write title=«%@» artist=«%@»", title, artist ?: @"");
                            }
                        }
                    }
                }
            });
        }
        return race;
    }
}

static NSDictionary *TLBExternalResult(NSString *ttml, NSString *artist, NSString *title,
    NSString *album, NSString *appleMusicID, double duration, NSString *requestedProvider) {
    TLBQuality quality = TLBQualityForTTML(ttml);
    NSString *provider = nil;
    NSString *kind = nil;
    NSArray<NSDictionary *> *referenceEvidence = [TLTTML originalLineEvidenceInTTML:ttml];
    NSArray<TLBLine *> *lines =
        TLBFetchProviderLines(artist, title, album, appleMusicID, duration, quality.untimed, requestedProvider,
                              referenceEvidence, &provider, &kind);
    if (lines.count < 2) {
        TLBLog(@"skip reason=no-provider-lines title=«%@»", title);
        return nil;
    }
    NSMutableArray<TLBLine *> *finalized = [lines mutableCopy];
    TLBFinalizeLines(finalized, duration);
    lines = finalized;
    BOOL providerWordTimed = TLBHasWords(lines);
    TLBLog(@"fetch provider=%@ kind=%@ lines=%lu words=%d title=«%@»",
           provider, kind, (unsigned long)lines.count, providerWordTimed, title);

    if (!providerWordTimed) {
        TLBLog(@"skip reason=provider-not-word-timed provider=%@", provider);
        return nil;
    }
    NSInteger allowed = MAX(3, quality.lineCount / 5);
    BOOL providerTruncated = NO;
    if (quality.lastEnd > 0 &&
        lines.lastObject.end + 20.0 < quality.lastEnd) {
        providerTruncated = YES;
    }
    if (quality.firstBegin >= 0 &&
        lines.firstObject.start > quality.firstBegin + 20.0) {
        providerTruncated = YES;
    }
    if ((NSInteger)lines.count + allowed < quality.lineCount || providerTruncated) {
        TLBLog(@"skip reason=provider-fewer-lines provider=%lu apple=%ld allowed=%ld first=%.2f/%.2f last=%.2f/%.2f truncated=%d",
               (unsigned long)lines.count, (long)quality.lineCount,
               (long)allowed, lines.firstObject.start, quality.firstBegin,
               lines.lastObject.end, quality.lastEnd, providerTruncated);
        return nil;
    }

    NSString *language = [TLTTML languageFromTTML:ttml];
    if (language.length == 0) {
        language = TLBDetectLanguage(lines);
    }
    NSString *built = TLBBuildTTML(lines, language, duration);
    if (built.length == 0) {
        TLBLog(@"skip reason=build-failed provider=%@", provider);
        return nil;
    }
    TLBQuality builtQuality = TLBQualityForTTML(built);
    if (!builtQuality.parsed || builtQuality.lineCount < 2 ||
        (providerWordTimed && builtQuality.wordSpanCount == 0)) {
        TLBLog(@"skip reason=invalid-output provider=%@", provider);
        return nil;
    }

    return @{@"ttml":built, @"provider":provider ?: requestedProvider, @"kind":kind ?: @""};
}

@implementation TLTTMLBuilder

+ (NSString *)lastWordTimingProvider {
    NSString *provider = NSThread.currentThread.threadDictionary[@"TLCurrentWordProvider"];
    return provider.length ? provider : nil;
}

+ (void)clearLastWordTimingProvider {
    TLBSetLastWordTimingProvider(nil);
    [NSThread.currentThread.threadDictionary removeObjectForKey:@"TLCurrentBuilderResult"];
    TLBSetTTMLStatus(@{});
}

+ (NSDictionary *)currentReplacementInfo {
    return NSThread.currentThread.threadDictionary[@"TLCurrentBuilderResult"] ?: @{};
}

+ (void)recordNativeTTMLIfWordTimed:(NSString *)ttml {
    if (TLBQualityForTTML(ttml).wordTimed) TLBSetLastWordTimingProvider(@"apple");
}

+ (void)recordOriginalTTML:(NSString *)ttml {
    TLBQuality quality = TLBQualityForTTML(ttml);
    TLBSetTTMLStatus(@{
        @"originalParsed":@(quality.parsed), @"originalWordTimed":@(quality.wordTimed),
        @"originalWordSpanCount":@(quality.wordSpanCount), @"originalLineCount":@(quality.lineCount),
        @"translationState":@"missing",
    });
}

static NSString *TLBPlaybackKey(NSDictionary *metadata) {
    NSString *identifier = [TLAppleMusicIdentity catalogIDFromValue:metadata[@"appleMusicID"]];
    if (identifier.length) return [@"id:" stringByAppendingString:identifier];
    NSString *title = TLBNormalize(metadata[@"title"]), *artist = TLBNormalize(metadata[@"artist"]);
    return title.length ? [NSString stringWithFormat:@"%@/%@", artist, title] : nil;
}

+ (void)beginPlaybackMetadata:(NSDictionary *)metadata {
    NSMutableDictionary *status = NSThread.currentThread.threadDictionary[@"TLCurrentTTMLStatus"];
    if (!status) status = [NSMutableDictionary dictionary];
    [status addEntriesFromDictionary:metadata];
    NSString *key = TLBPlaybackKey(metadata);
    @synchronized (self) {
        if (!TLBPlaybackRecords) TLBPlaybackRecords = [NSMutableDictionary dictionary];
        status[@"playbackSequence"] = @(++TLBPlaybackSequence);
        status[@"playbackKey"] = key ?: @"";
        TLBActivePlaybackKey = key;
        if (key.length) TLBPlaybackRecords[key] = [status copy];
    }
    NSThread.currentThread.threadDictionary[@"TLCurrentTTMLStatus"] = status;
}

+ (void)recordTranslationProvider:(NSString *)provider state:(NSString *)state {
    NSMutableDictionary *status = NSThread.currentThread.threadDictionary[@"TLCurrentTTMLStatus"];
    status[@"translationState"] = state;
    status[@"translationProvider"] = provider ?: @"";
}

+ (void)recordFinalTTML:(NSString *)ttml {
    TLBQuality quality = TLBQualityForTTML(ttml);
    NSMutableDictionary *status = NSThread.currentThread.threadDictionary[@"TLCurrentTTMLStatus"];
    if (!status) return;
    NSDictionary *result = self.currentReplacementInfo;
    status[@"finalParsed"] = @(quality.parsed);
    status[@"finalWordTimed"] = @(quality.wordTimed);
    status[@"finalWordSpanCount"] = @(quality.wordSpanCount);
    status[@"finalLineCount"] = @(quality.lineCount);
    status[@"ttmlActualSource"] = quality.wordTimed ? (self.lastWordTimingProvider ?: @"") : @"";
    status[@"ttmlCached"] = @([result[@"cached"] boolValue]);
    if (result[@"appleOfficialCatalogID"]) {
        status[@"appleOfficialCatalogID"] = result[@"appleOfficialCatalogID"];
        status[@"appleOfficialIdentitySource"] = result[@"appleOfficialIdentitySource"];
        status[@"appleOfficialState"] = [result[@"officialTranslation"] boolValue] &&
            [status[@"translationProvider"] isEqual:@"apple"] ? @"applied" : @"word-only";
    }
    status[@"updatedAt"] = [NSDate date];
    NSString *key = status[@"playbackKey"];
    @synchronized (self) {
        NSDictionary *previous = TLBPlaybackRecords[key ?: @""];
        if (key.length && [previous[@"playbackSequence"] unsignedIntegerValue] <=
            [status[@"playbackSequence"] unsignedIntegerValue]) TLBPlaybackRecords[key] = [status copy];
        if (TLBPlaybackRecords.count > 64) {
            for (NSString *old in [TLBPlaybackRecords.allKeys copy]) {
                if (![old isEqual:key] && ![old isEqual:TLBActivePlaybackKey]) [TLBPlaybackRecords removeObjectForKey:old];
            }
        }
    }
}

+ (NSDictionary *)ttmlDiagnosticsForMetadata:(NSDictionary *)metadata {
    @synchronized (self) {
        NSString *key = TLBPlaybackKey(metadata);
        // When MediaRemote temporarily goes empty, retain the latest invocation's
        // own metadata. A different identified song never receives stale data.
        NSDictionary *record = TLBPlaybackRecords[key ?: TLBActivePlaybackKey ?: @""];
        if (!record && key.length) {
            // An ID may arrive after setTTML, or disappear from MediaRemote.
            // Bridge only an unambiguous title/artist and close-duration record.
            NSMutableArray *matches = [NSMutableArray array];
            NSString *title = TLBNormalize(metadata[@"title"]), *artist = TLBNormalize(metadata[@"artist"]);
            for (NSDictionary *entry in TLBPlaybackRecords.allValues) {
                if (!title.length || !artist.length ||
                    ![title isEqual:TLBNormalize(entry[@"title"])] ||
                    ![artist isEqual:TLBNormalize(entry[@"artist"])]) continue;
                NSString *liveID = [TLAppleMusicIdentity catalogIDFromValue:metadata[@"appleMusicID"]];
                NSString *savedID = [TLAppleMusicIdentity catalogIDFromValue:entry[@"appleMusicID"]];
                if (liveID.length && savedID.length && ![liveID isEqual:savedID]) continue;
                double a = [metadata[@"duration"] doubleValue], b = [entry[@"duration"] doubleValue];
                if (a > 0 && b > 0 && fabs(a - b) > 2) continue;
                [matches addObject:entry];
            }
            if (matches.count == 1) record = matches.firstObject;
        }
        NSMutableDictionary *status = [record mutableCopy] ?: [NSMutableDictionary dictionary];
        status[@"appleOfficialSession"] = TLAppleLyricsSessionDiagnostics();
        return status;
    }
}

+ (NSDictionary *)ttmlDiagnostics {
    return [self ttmlDiagnosticsForMetadata:@{}];
}

+ (BOOL)isLowQualityTTML:(NSString *)ttml {
    TLBQuality quality = TLBQualityForTTML(ttml);
    return quality.parsed && quality.lowQuality;
}

+ (double)durationHintFromTTML:(NSString *)ttml {
    TLBQuality quality = TLBQualityForTTML(ttml);
    return quality.parsed && quality.lastEnd > 0 ? quality.lastEnd : 0;
}

+ (NSString *)replacementTTMLForTTML:(NSString *)ttml
                              artist:(NSString *)artist
                               title:(NSString *)title
                                album:(NSString *)album
                            duration:(double)duration {
    return [self replacementTTMLForTTML:ttml artist:artist title:title album:album
                          appleMusicID:nil duration:duration];
}

static NSDictionary *TLBPrepareReplacementLookup(NSString *ttml,
                                                 NSString *artist,
                                                 NSString *title,
                                                 NSString *album,
                                                 NSString *appleMusicID,
                                                 double duration,
                                                 BOOL logDetails) {
    if (ttml.length == 0 || title.length == 0) {
        return nil;
    }
    NSString *ttmlOverride = [TLSongCacheManager ttmlSourceOverrideForArtist:artist title:title];
    if ([ttmlOverride isEqualToString:@"off"]) {
        if (logDetails) {
            TLBLog(@"skip reason=per-song-ttml-off title=«%@» artist=«%@»", title, artist ?: @"");
        }
        return nil;
    }
    BOOL explicitTTMLOverride = ttmlOverride.length > 0 &&
        [@[@"apple", @"netease", @"qq"] containsObject:ttmlOverride];
    TLBQuality quality = TLBQualityForTTML(ttml);
    if (!quality.parsed) {
        return nil;
    }
    BOOL applePreferred = [TLBEffectiveSourceForTrack(artist, title) isEqualToString:@"apple"];
    BOOL hasExistingTranslation = TLBHasNonEmptyTranslation(ttml);
    BOOL appleOfficialCandidate =
        applePreferred && (!hasExistingTranslation || quality.lowQuality);
    if (!quality.lowQuality && !appleOfficialCandidate && !explicitTTMLOverride) {
        return nil;
    }
    if (duration <= 0 && quality.lastEnd > 0) {
        // MPModelSong frequently reports zero while setTTML is being built,
        // but the Apple TTML already contains the complete line timeline.
        // Its last end is a safe duration constraint for provider matching.
        duration = quality.lastEnd;
        if (logDetails) {
            TLBLog(@"duration inferred-from-ttml=%.3f title=«%@»", duration, title);
        }
    }
    if (duration <= 0) {
        // Without a duration, title-only matching can pick a completely
        // different song with the same name (Darin / Nina Girado). Keep the
        // original Apple TTML instead.
        if (logDetails) {
            TLBLog(@"skip reason=no-duration title=«%@»", title);
        }
        return nil;
    }
    if (quality.lineCount < 2) {
        return nil;
    }
    if (logDetails) {
        TLBLog(@"quality timing=%s lines=%ld timed=%ld wordSpans=%ld untimed=%d title=«%@» artist=«%@»",
               quality.timing[0] ? quality.timing : "?",
               (long)quality.lineCount, (long)quality.timedLineCount,
               (long)quality.wordSpanCount, quality.untimed,
               title, artist ?: @"");
    }

    NSString *key = TLBCacheKey(artist, title, album, appleMusicID, duration);
    NSString *stableKey = TLBStableCacheKey(artist, title, duration);
    NSString *cachedKey = key;
    NSString *cached = TLBCachedTTML(key);
    if (cached.length == 0 && ![stableKey isEqualToString:key]) {
        cachedKey = stableKey;
        cached = TLBCachedTTML(stableKey);
    }
    if (cached.length == 0) {
        cachedKey = TLBLegacyCacheKey(artist, title, album, appleMusicID, duration);
        cached = TLBCachedTTML(cachedKey);
    }
    NSDictionary *cachedResult = cached.length ? TLBReadCachedResult(cachedKey, cached) : nil;
    NSString *orderSignature = [TLBResolvedSourceOrder(artist, title) componentsJoinedByString:@","];
    if (!cachedResult && quality.lowQuality &&
        TLBHasNoTTMLMarker(key, stableKey, orderSignature)) {
        if (logDetails) {
            TLBLog(@"negative-cache.hit title=«%@» artist=«%@»; skipping provider fetch",
                   title, artist ?: @"");
        }
        return @{ @"noTTMLCached": @YES };
    }
    BOOL needsWords = !cachedResult && (quality.lowQuality || explicitTTMLOverride);
    BOOL refreshOfficial = (appleOfficialCandidate || quality.lowQuality) &&
        ![cachedResult[@"officialTranslation"] boolValue] && (!cachedResult || applePreferred);

    NSMutableDictionary *context = [NSMutableDictionary dictionaryWithDictionary:@{
        @"duration": @(duration),
        @"lowQuality": @(quality.lowQuality),
        @"key": key,
        @"stableKey": stableKey,
        @"needsWords": @(needsWords),
        @"refreshOfficial": @(refreshOfficial),
    }];
    if (cachedResult) {
        context[@"cachedResult"] = cachedResult;
    }
    return context;
}

+ (NSString *)replacementTTMLForTTML:(NSString *)ttml
                              artist:(NSString *)artist
                               title:(NSString *)title
                               album:(NSString *)album
                       appleMusicID:(NSString *)appleMusicID
                            duration:(double)duration {
    if (ttml.length == 0 || title.length == 0) {
        return nil;
    }
    // The provider fetch is synchronous. Only run it on the lyrics background
    // thread; blocking the main thread here would freeze the Now Playing UI.
    if ([NSThread isMainThread]) {
        TLBLog(@"skip reason=main-thread title=«%@»", title);
        return nil;
    }

    NSDictionary *context = TLBPrepareReplacementLookup(ttml, artist, title, album,
                                                        appleMusicID, duration, YES);
    if (!context) {
        return nil;
    }
    if ([context[@"noTTMLCached"] boolValue]) {
        NSMutableDictionary *status = NSThread.currentThread.threadDictionary[@"TLCurrentTTMLStatus"];
        status[@"wordRequestState"] = @"no-ttml-cached";
        return nil;
    }
    double resolvedDuration = [context[@"duration"] doubleValue];
    BOOL lowQuality = [context[@"lowQuality"] boolValue];
    BOOL needsWords = [context[@"needsWords"] boolValue];
    BOOL refreshOfficial = [context[@"refreshOfficial"] boolValue];
    NSDictionary *cachedResult = context[@"cachedResult"];

    // A ready word timeline wins immediately. Translation refresh is independent.
    NSTimeInterval waitStart = [NSDate timeIntervalSinceReferenceDate];
    TLLyricsRace *operation = TLBStartSongOperation(ttml, artist, title, album, appleMusicID,
        resolvedDuration, context[@"key"], context[@"stableKey"], needsWords, refreshOfficial);
    NSDictionary *result = cachedResult ?: [operation waitForResult:lowQuality ? kTLBuilderSyncWaitLowQuality : 1.5 grace:0.25];
    double waitedMs = ([NSDate timeIntervalSinceReferenceDate] - waitStart) * 1000.0;
    TLBLog(@"wait.done title=«%@» lowQuality=%d cached=%d waitedMs=%.1f finished=%d hasResult=%d provider=%@ official=%d",
           title ?: @"", lowQuality ? 1 : 0, cachedResult != nil ? 1 : 0, waitedMs,
           operation.isFinished ? 1 : 0, result != nil ? 1 : 0,
           result[@"provider"] ?: @"-", [result[@"officialTranslation"] boolValue] ? 1 : 0);
    NSMutableDictionary *status = NSThread.currentThread.threadDictionary[@"TLCurrentTTMLStatus"];
    NSDictionary *providerStates = operation.providerStates;
    status[@"wordRequestState"] = result ? @"ready" : (operation.isFinished ? @"exhausted" : @"pending");
    if (providerStates[@"apple"]) {
        status[@"appleOfficialCatalogID"] = appleMusicID ?: @"";
        status[@"appleOfficialIdentitySource"] = appleMusicID.length ? @"now-playing" : @"catalog-search";
        status[@"appleOfficialState"] = [providerStates[@"apple"] isEqual:@"pending"] ? @"requesting"
            : ([providerStates[@"apple"] isEqual:@"usable"] ? @"available-not-selected"
               : (!TLAppleLyricsAuthorizationToken().length || !TLAppleLyricsMediaUserToken().length
                    ? @"no-session-token" : @"no-usable-response"));
    }
    if (!result) {
        TLBLog(@"pending title=«%@» finished=%d; keeping original", title, operation.isFinished);
        return nil;
    }
    NSString *provider = result[@"provider"];
    TLBSetLastWordTimingProvider(provider);
    NSThread.currentThread.threadDictionary[@"TLCurrentBuilderResult"] = result;
    TLBLog(@"selected title=«%@» provider=%@ cache=%d translated=%d", title,
        provider ?: @"unknown", cachedResult != nil, [result[@"officialTranslation"] boolValue]);
    return result[@"ttml"];
}

+ (void)prefetchReplacementForTTML:(NSString *)ttml
                            artist:(NSString *)artist
                             title:(NSString *)title
                             album:(NSString *)album
                      appleMusicID:(NSString *)appleMusicID
                          duration:(double)duration {
    if (ttml.length == 0 || title.length == 0) {
        return;
    }
    if ([NSThread isMainThread]) {
        NSString *ttmlCopy = [ttml copy];
        NSString *artistCopy = [artist copy];
        NSString *titleCopy = [title copy];
        NSString *albumCopy = [album copy];
        NSString *appleIDCopy = [appleMusicID copy];
        dispatch_async(TLBProviderQueue(), ^{
            [self prefetchReplacementForTTML:ttmlCopy
                                      artist:artistCopy
                                       title:titleCopy
                                       album:albumCopy
                                appleMusicID:appleIDCopy
                                    duration:duration];
        });
        return;
    }

    NSDictionary *context = TLBPrepareReplacementLookup(ttml, artist, title, album,
                                                        appleMusicID, duration, NO);
    if (!context) {
        return;
    }
    if ([context[@"noTTMLCached"] boolValue]) {
        TLBLog(@"prefetch.skip reason=no-ttml-cached title=«%@»", title);
        return;
    }
    BOOL needsWords = [context[@"needsWords"] boolValue];
    BOOL refreshOfficial = [context[@"refreshOfficial"] boolValue];
    NSDictionary *cachedResult = context[@"cachedResult"];
    if (!needsWords && !refreshOfficial) {
        TLBLog(@"prefetch.hit title=«%@» provider=%@",
               title, cachedResult[@"provider"] ?: @"cached");
        return;
    }
    TLBLog(@"prefetch.start title=«%@» artist=«%@» words=%d official=%d",
           title, artist ?: @"", needsWords, refreshOfficial);
    TLBStartSongOperation(ttml, artist, title, album, appleMusicID,
                          [context[@"duration"] doubleValue],
                          context[@"key"], context[@"stableKey"],
                          needsWords, refreshOfficial);
}

+ (void)clearMemoryCache {
    TLBEnsureCache();
    [TLBCacheLock lock];
    [TLBMemoryCache removeAllObjects];
    [TLBNegativeMemoryCache removeAllObjects];
    [TLBCacheLock unlock];
    NSMutableDictionary *flights = TLBFlights();
    @synchronized (flights) {
        [flights removeAllObjects];
    }
}

@end
