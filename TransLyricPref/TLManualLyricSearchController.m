#import "TLManualLyricSearchController.h"

#import "../Shared/TLAppleLyricsSession.h"
#import "../Shared/TLConstants.h"
#import "../Shared/TLQQSession.h"
#import "../Shared/TLSongCacheManager.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

// MARK: - Models

@interface TLManualSearchCandidate : NSObject
@property (nonatomic, copy) NSString *provider;     // @"netease" | @"qq"
@property (nonatomic, copy) NSString *songId;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@property (nonatomic, assign) double duration;      // seconds
@property (nonatomic, copy) NSString *artworkURL;
@property (nonatomic, assign) NSInteger matchPercent;
@property (nonatomic, assign) double durationDelta; // seconds, < 0 when unknown
@end

@implementation TLManualSearchCandidate
@end

@interface TLManualAppleReference : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@property (nonatomic, assign) double duration;
@property (nonatomic, copy) NSString *artworkURL;
@end

@implementation TLManualAppleReference
@end

// MARK: - Pure ephemeral network & memory-only artwork cache (0 disk usage)

static NSURLSession *TLManualEphemeralSession(void) {
    static NSURLSession *session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.URLCache = nil;
        config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        config.timeoutIntervalForRequest = 8.0;
        config.timeoutIntervalForResource = 12.0;
        config.HTTPMaximumConnectionsPerHost = 8;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    return session;
}

static NSString *TLMSString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

static NSDictionary *TLMSDict(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : @{};
}

static long long TLMSLongLong(id value) {
    return [value respondsToSelector:@selector(longLongValue)] ? [value longLongValue] : 0;
}

static NSString *TLMSURLEncode(NSString *value) {
    static NSCharacterSet *allowed;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:
                   @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *TLMSFormatDuration(double seconds) {
    if (seconds <= 0.5) {
        return @"--:--";
    }
    NSInteger total = (NSInteger)llround(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(total / 60), (long)(total % 60)];
}

static NSString *TLMSProviderDisplayName(NSString *provider) {
    if ([provider isEqualToString:@"netease"]) {
        return @"网易云";
    }
    if ([provider isEqualToString:@"qq"]) {
        return @"QQ 音乐";
    }
    return provider ?: @"";
}

static UIColor *TLMSProviderAccentColor(NSString *provider) {
    if ([provider isEqualToString:@"netease"]) {
        return [UIColor colorWithRed:0.86 green:0.20 blue:0.18 alpha:1.0];
    }
    if ([provider isEqualToString:@"qq"]) {
        return [UIColor colorWithRed:0.13 green:0.62 blue:0.35 alpha:1.0];
    }
    return UIColor.systemPinkColor;
}

static UIColor *TLMSMatchColor(NSInteger percent) {
    if (percent >= 80) {
        return UIColor.systemGreenColor;
    }
    if (percent >= 60) {
        return UIColor.systemOrangeColor;
    }
    return UIColor.secondaryLabelColor;
}

static NSData *TLMSHTTPSyncWithTimeout(NSURLRequest *request, NSTimeInterval waitSeconds) {
    __block NSData *result = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [TLManualEphemeralSession()
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL statusOK = YES;
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSInteger code = [(NSHTTPURLResponse *)response statusCode];
            statusOK = (code >= 200 && code < 300);
        }
        if (!error && statusOK && data.length > 0) {
            result = data;
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    NSTimeInterval timeout = waitSeconds > 0.5 ? waitSeconds : 5.0;
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC))) != 0) {
        [task cancel];
        return nil;
    }
    return result;
}

static NSData *TLMSHTTPSync(NSURLRequest *request) {
    return TLMSHTTPSyncWithTimeout(request, 9.0);
}

static NSData *TLMSHTTPGetWithTimeout(NSString *urlString,
                                      NSDictionary<NSString *, NSString *> *headers,
                                      NSTimeInterval timeout) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        return nil;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = timeout > 0.5 ? timeout : 8.0;
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                   @"AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
 forHTTPHeaderField:@"User-Agent"];
    for (NSString *key in headers) {
        [req setValue:headers[key] forHTTPHeaderField:key];
    }
    return TLMSHTTPSyncWithTimeout(req, req.timeoutInterval + 0.5);
}

static NSData *TLMSHTTPGet(NSString *urlString, NSDictionary<NSString *, NSString *> *headers) {
    return TLMSHTTPGetWithTimeout(urlString, headers, 8.0);
}

static NSData *TLMSHTTPPostForm(NSString *urlString,
                                NSDictionary<NSString *, NSString *> *headers,
                                NSDictionary<NSString *, NSString *> *fields) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        return nil;
    }
    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
    for (NSString *key in fields) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@",
                          TLMSURLEncode(key), TLMSURLEncode(fields[key])]];
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 8.0;
    req.HTTPBody = [[pairs componentsJoinedByString:@"&"] dataUsingEncoding:NSUTF8StringEncoding];
    [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                   @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
 forHTTPHeaderField:@"User-Agent"];
    for (NSString *key in headers) {
        [req setValue:headers[key] forHTTPHeaderField:key];
    }
    return TLMSHTTPSync(req);
}

static id TLMSJSON(NSData *data) {
    if (data.length == 0) {
        return nil;
    }
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (obj) {
        return obj;
    }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSRange open = [text rangeOfString:@"("];
    NSRange close = [text rangeOfString:@")" options:NSBackwardsSearch];
    if (open.location != NSNotFound && close.location != NSNotFound && close.location > open.location) {
        NSString *inner = [text substringWithRange:NSMakeRange(NSMaxRange(open), close.location - NSMaxRange(open))];
        return [NSJSONSerialization JSONObjectWithData:[inner dataUsingEncoding:NSUTF8StringEncoding]
                                               options:0
                                                 error:NULL];
    }
    return nil;
}

// MARK: - Similarity & metadata match rate (0..100%)

static NSString *TLMSNormalize(NSString *value) {
    if (value.length == 0) {
        return @"";
    }
    NSString *lower = [[value precomposedStringWithCompatibilityMapping] lowercaseString];
    NSMutableString *out = [NSMutableString stringWithCapacity:lower.length];
    [lower enumerateSubstringsInRange:NSMakeRange(0, lower.length)
                              options:NSStringEnumerationByComposedCharacterSequences
                           usingBlock:^(NSString *substring, NSRange substringRange,
                                        NSRange enclosingRange, BOOL *stop) {
        if (substring.length == 0) return;
        unichar c = [substring characterAtIndex:0];
        if ([[NSCharacterSet alphanumericCharacterSet] characterIsMember:c] ||
            (c >= 0x3040 && c <= 0x30FF) ||
            (c >= 0x3400 && c <= 0x9FFF) ||
            (c >= 0xAC00 && c <= 0xD7AF) ||
            (c >= 0xD800 && c <= 0xDFFF)) {
            [out appendString:substring];
        }
    }];
    return out;
}

static NSString *TLMSLatinNormalized(NSString *value) {
    if (value.length == 0) {
        return @"";
    }
    NSMutableString *mutable = [value mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformToLatin, false);
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformStripDiacritics, false);
    return TLMSNormalize(mutable);
}

static NSUInteger TLMSEditDistance(NSString *a, NSString *b) {
    NSUInteger n = a.length;
    NSUInteger m = b.length;
    if (n == 0) return m;
    if (m == 0) return n;
    unichar *ac = malloc(sizeof(unichar) * n);
    unichar *bc = malloc(sizeof(unichar) * m);
    NSUInteger *prev = malloc(sizeof(NSUInteger) * (m + 1));
    NSUInteger *curr = malloc(sizeof(NSUInteger) * (m + 1));
    if (!ac || !bc || !prev || !curr) {
        free(ac); free(bc); free(prev); free(curr);
        return MAX(n, m);
    }
    [a getCharacters:ac range:NSMakeRange(0, n)];
    [b getCharacters:bc range:NSMakeRange(0, m)];
    for (NSUInteger j = 0; j <= m; j++) prev[j] = j;
    for (NSUInteger i = 0; i < n; i++) {
        curr[0] = i + 1;
        for (NSUInteger j = 0; j < m; j++) {
            NSUInteger cost = (ac[i] == bc[j]) ? 0 : 1;
            curr[j + 1] = MIN(curr[j] + 1, MIN(prev[j + 1] + 1, prev[j] + cost));
        }
        NSUInteger *swap = prev; prev = curr; curr = swap;
    }
    NSUInteger dist = prev[m];
    free(ac); free(bc); free(prev); free(curr);
    return dist;
}

static double TLMSPairSim(NSString *a, NSString *b) {
    if (a.length == 0 || b.length == 0) {
        return 0.0;
    }
    if ([a isEqualToString:b]) {
        return 1.0;
    }
    if ([a containsString:b] || [b containsString:a]) {
        double ratio = (double)MIN(a.length, b.length) / (double)MAX(a.length, b.length);
        return (MIN(a.length, b.length) >= 3 && ratio >= 0.45) ? MAX(ratio, 0.85) : ratio;
    }
    NSUInteger dist = TLMSEditDistance(a, b);
    return MAX(0.0, 1.0 - (double)dist / (double)MAX(a.length, b.length));
}

static double TLMSTextSim(NSString *left, NSString *right) {
    NSString *a = TLMSNormalize(left);
    NSString *b = TLMSNormalize(right);
    if (a.length == 0 || b.length == 0) {
        return 0.0;
    }
    double direct = TLMSPairSim(a, b);
    if (direct >= 0.99) {
        return 1.0;
    }
    double latin = TLMSPairSim(TLMSLatinNormalized(left), TLMSLatinNormalized(right));
    return MAX(direct, latin * 0.95);
}

static double TLMSArtistSim(NSString *wanted, NSString *candidate) {
    if (wanted.length == 0 || candidate.length == 0) {
        return 0.0;
    }
    double best = TLMSTextSim(wanted, candidate);
    NSString *cleanW = [TLSongCacheManager stripArtistBrackets:wanted];
    NSString *cleanC = [TLSongCacheManager stripArtistBrackets:candidate];
    best = MAX(best, TLMSTextSim(cleanW, cleanC));

    NSArray<NSString *> *wParts = [TLSongCacheManager splitArtists:wanted];
    NSArray<NSString *> *cParts = [TLSongCacheManager splitArtists:candidate];
    for (NSString *wp in wParts) {
        if (TLMSNormalize(wp).length < 2) continue;
        for (NSString *cp in cParts) {
            if (TLMSNormalize(cp).length < 2) continue;
            best = MAX(best, TLMSTextSim(wp, cp));
        }
    }
    return best;
}

static NSSet<NSString *> *TLMSVersionTags(NSString *title) {
    NSString *lower = [[title precomposedStringWithCompatibilityMapping] lowercaseString];
    NSMutableSet<NSString *> *tags = [NSMutableSet set];
    NSArray<NSArray<NSString *> *> *rules = @[
        @[@"live", @"\\blive\\b|现场|現場|ライヴ|ライブ"],
        @[@"instrumental", @"instrumental|伴奏|纯音乐|純音楽|off\\s*vocal|インスト"],
        @[@"remix", @"remix|リミックス"],
        @[@"acoustic", @"acoustic|アコースティック"],
        @[@"karaoke", @"karaoke|カラオケ"],
        @[@"dj", @"\\bdj\\b|dj(?:版|舞曲)"],
        @[@"cover", @"\\bcover\\b|翻唱|歌ってみた"],
        @[@"speed", @"sped\\s*up|slowed|nightcore|加速|降速|降调|升调|写作业版"],
    ];
    for (NSArray<NSString *> *rule in rules) {
        if ([lower rangeOfString:rule[1] options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location != NSNotFound) {
            [tags addObject:rule[0]];
        }
    }
    return tags;
}

static NSInteger TLMSComputeMatchPercent(NSString *refTitle,
                                         NSString *refArtist,
                                         double refDuration,
                                         TLManualSearchCandidate *cand) {
    NSString *cleanRefTitle = [TLSongCacheManager stripArtistBrackets:refTitle];
    NSString *cleanCandTitle = [TLSongCacheManager stripArtistBrackets:cand.title];
    double titleSim = MAX(TLMSTextSim(refTitle, cand.title),
                          TLMSTextSim(cleanRefTitle, cleanCandTitle));
    double artistSim = refArtist.length > 0 ? TLMSArtistSim(refArtist, cand.artist) : 0.7;

    BOOL hasDur = (refDuration > 1.0 && cand.duration > 1.0);
    double delta = hasDur ? fabs(refDuration - cand.duration) : -1.0;
    cand.durationDelta = delta;

    double score = 0.0;
    if (hasDur) {
        double durPoints = 0.0;
        if (delta <= 1.5) durPoints = 25.0;
        else if (delta <= 3.0) durPoints = 22.0;
        else if (delta <= 6.0) durPoints = 16.0;
        else if (delta <= 12.0) durPoints = 10.0;
        else if (delta <= 25.0) durPoints = 4.0;
        else durPoints = 0.0;
        score = titleSim * 45.0 + artistSim * 30.0 + durPoints;
    } else {
        score = (titleSim * 45.0 + artistSim * 30.0) / 75.0 * 100.0;
    }

    if (![TLMSVersionTags(refTitle) isEqualToSet:TLMSVersionTags(cand.title)]) {
        score -= 20.0;
    }
    NSInteger clamped = (NSInteger)llround(MAX(0.0, MIN(100.0, score)));
    return clamped;
}

// MARK: - Provider search & LRC parsing

static NSArray<TLManualSearchCandidate *> *TLMSSearchNetEase(NSString *query, NSUInteger limit) {
    if (query.length == 0) {
        return @[];
    }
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
    id root = TLMSJSON(TLMSHTTPPostForm(@"https://music.163.com/api/cloudsearch/pc", headers, fields));
    if (!root) {
        NSString *url = [NSString stringWithFormat:
            @"https://music.163.com/api/search/get/?s=%@&type=1&limit=%lu",
            TLMSURLEncode(query), (unsigned long)limit];
        root = TLMSJSON(TLMSHTTPGet(url, headers));
    }
    NSArray *songs = TLMSDict(TLMSDict(root)[@"result"])[@"songs"];
    if (![songs isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<TLManualSearchCandidate *> *results = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) continue;
        long long songId = TLMSLongLong(song[@"id"]);
        NSString *title = TLMSString(song[@"name"]);
        if (songId <= 0 || title.length == 0) continue;

        NSArray *artists = [song[@"ar"] isKindOfClass:[NSArray class]] ? song[@"ar"] : song[@"artists"];
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        if ([artists isKindOfClass:[NSArray class]]) {
            for (id item in artists) {
                if ([item isKindOfClass:[NSDictionary class]]) {
                    NSString *name = TLMSString(((NSDictionary *)item)[@"name"]);
                    if (name.length > 0) [names addObject:name];
                }
            }
        }
        NSDictionary *al = [song[@"al"] isKindOfClass:[NSDictionary class]] ? song[@"al"] : TLMSDict(song[@"album"]);
        NSString *albumName = TLMSString(al[@"name"]);
        NSString *picUrl = TLMSString(al[@"picUrl"]);
        if ([picUrl hasPrefix:@"http://"]) {
            picUrl = [@"https://" stringByAppendingString:[picUrl substringFromIndex:7]];
        }
        if (picUrl.length > 0 && ![picUrl containsString:@"?"]) {
            picUrl = [picUrl stringByAppendingString:@"?param=140y140"];
        }
        long long durationMs = TLMSLongLong(song[@"dt"]);
        if (durationMs <= 0) durationMs = TLMSLongLong(song[@"duration"]);

        TLManualSearchCandidate *cand = [[TLManualSearchCandidate alloc] init];
        cand.provider = @"netease";
        cand.songId = [NSString stringWithFormat:@"%lld", songId];
        cand.title = title;
        cand.artist = [names componentsJoinedByString:@"/"];
        cand.album = albumName;
        cand.duration = (double)durationMs / 1000.0;
        cand.artworkURL = picUrl;
        [results addObject:cand];
    }
    return results;
}

static NSArray<TLManualSearchCandidate *> *TLMSSearchQQ(NSString *query, NSUInteger limit) {
    if (query.length == 0) {
        return @[];
    }
    NSArray *songs = nil;
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        NSMutableURLRequest *req = TLQQSessionDesktopSearchRequest(query, limit, cookie, 6.0);
        id root = req ? TLMSJSON(TLMSHTTPSync(req)) : nil;
        songs = TLQQSessionDesktopSearchSongsFromJSON(root, NULL, NULL);
    }
    if (![songs isKindOfClass:[NSArray class]]) {
        NSMutableURLRequest *req = TLQQSessionDesktopSearchRequest(query, limit, nil, 6.0);
        id root = req ? TLMSJSON(TLMSHTTPSync(req)) : nil;
        songs = TLQQSessionDesktopSearchSongsFromJSON(root, NULL, NULL);
    }
    if (![songs isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<TLManualSearchCandidate *> *results = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) continue;
        NSString *mid = TLMSString(song[@"mid"]);
        if (mid.length == 0) mid = TLMSString(song[@"songmid"]);
        NSString *title = TLMSString(song[@"name"]);
        if (title.length == 0) title = TLMSString(song[@"title"]);
        if (title.length == 0) title = TLMSString(song[@"songname"]);
        if (title.length == 0) title = TLMSString(song[@"songorig"]);
        if (mid.length == 0 || title.length == 0) continue;

        NSMutableArray<NSString *> *names = [NSMutableArray array];
        NSArray *singers = song[@"singer"];
        if ([singers isKindOfClass:[NSArray class]]) {
            for (id item in singers) {
                if ([item isKindOfClass:[NSDictionary class]]) {
                    NSString *name = TLMSString(((NSDictionary *)item)[@"name"]);
                    if (name.length > 0) [names addObject:name];
                }
            }
        }
        NSDictionary *albumDict = [song[@"album"] isKindOfClass:[NSDictionary class]] ? song[@"album"] : nil;
        NSString *albumName = TLMSString(albumDict[@"name"]);
        if (albumName.length == 0) albumName = TLMSString(song[@"albumname"]);
        NSString *albumMid = TLMSString(albumDict[@"mid"]);
        if (albumMid.length == 0) albumMid = TLMSString(song[@"albummid"]);
        NSString *artworkURL = albumMid.length > 0
            ? [NSString stringWithFormat:@"https://y.gtimg.cn/music/photo_new/T002R150x150M000%@.jpg", albumMid]
            : @"";
        double duration = [song[@"interval"] respondsToSelector:@selector(doubleValue)]
            ? [song[@"interval"] doubleValue] : 0.0;

        TLManualSearchCandidate *cand = [[TLManualSearchCandidate alloc] init];
        cand.provider = @"qq";
        cand.songId = mid;
        cand.title = title;
        cand.artist = [names componentsJoinedByString:@"/"];
        cand.album = albumName;
        cand.duration = duration;
        cand.artworkURL = artworkURL;
        [results addObject:cand];
    }
    return results;
}

static NSString *TLMSFormatAppleArtworkURL(id artworkField, NSUInteger size) {
    NSString *raw = nil;
    if ([artworkField isKindOfClass:[NSDictionary class]]) {
        raw = TLMSString(((NSDictionary *)artworkField)[@"url"]);
    } else if ([artworkField isKindOfClass:[NSString class]]) {
        raw = (NSString *)artworkField;
    }
    if (raw.length == 0) {
        return @"";
    }
    if ([raw hasPrefix:@"http://"]) {
        raw = [@"https://" stringByAppendingString:[raw substringFromIndex:7]];
    }
    NSString *dim = [NSString stringWithFormat:@"%lu", (unsigned long)(size > 0 ? size : 200)];
    raw = [raw stringByReplacingOccurrencesOfString:@"{w}" withString:dim];
    raw = [raw stringByReplacingOccurrencesOfString:@"{h}" withString:dim];
    return raw;
}

static NSString *TLMSMatchingNowPlayingAppleID(NSString *title, NSString *artist) {
    NSDictionary *snapshot = TLReadNowPlayingSnapshotFromHostPrefs();
    if (![snapshot isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    NSString *snapID = TLMSString(snapshot[@"appleMusicID"]);
    if (snapID.length == 0 ||
        [snapID rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) {
        return @"";
    }
    NSString *targetKey = [TLSongCacheManager songIdentityKeyForArtist:artist title:title];
    NSString *snapKey = [TLSongCacheManager songIdentityKeyForArtist:TLMSString(snapshot[@"artist"])
                                                               title:TLMSString(snapshot[@"title"])];
    if (targetKey.length > 0 && [targetKey isEqualToString:snapKey]) {
        return snapID;
    }
    return @"";
}

static NSArray<NSString *> *TLMSAppleStorefronts(void) {
    NSMutableArray<NSString *> *list = [NSMutableArray array];
    NSString *configured = TLAppleLyricsStorefront();
    if (configured.length == 2) {
        [list addObject:configured];
    }
    for (NSString *sf in @[@"cn", @"jp", @"us"]) {
        if (![list containsObject:sf]) {
            [list addObject:sf];
        }
    }
    return list;
}

static double TLMSScoreAppleCandidate(NSString *title,
                                      NSString *artist,
                                      double duration,
                                      NSString *candTitle,
                                      NSString *candArtist,
                                      double candDur) {
    NSString *cleanTitle = [TLSongCacheManager stripArtistBrackets:title];
    NSString *cleanCandTitle = [TLSongCacheManager stripArtistBrackets:candTitle];
    double titleSim = MAX(TLMSTextSim(title, candTitle), TLMSTextSim(cleanTitle, cleanCandTitle));
    double artistSim = artist.length > 0 ? TLMSArtistSim(artist, candArtist) : 0.7;
    double score = titleSim * 50.0 + artistSim * 30.0;
    if (duration > 1.0 && candDur > 1.0) {
        double delta = fabs(duration - candDur);
        if (delta <= 2.5) score += 20.0;
        else if (delta <= 6.0) score += 12.0;
        else if (delta > 20.0) score -= 20.0;
    } else {
        score = (score / 80.0) * 100.0;
    }
    return score;
}

static BOOL TLMSApplyAppleAmpSongItem(NSDictionary *item, TLManualAppleReference *ref) {
    NSDictionary *attrs = TLMSDict(item[@"attributes"]);
    NSString *artURL = TLMSFormatAppleArtworkURL(attrs[@"artwork"], 200);
    if (artURL.length == 0) {
        return NO;
    }
    ref.artworkURL = artURL;
    if (ref.album.length == 0) {
        ref.album = TLMSString(attrs[@"albumName"]);
    }
    if (ref.duration <= 0.5) {
        double candDur = [attrs[@"durationInMillis"] respondsToSelector:@selector(doubleValue)]
            ? [attrs[@"durationInMillis"] doubleValue] / 1000.0 : 0.0;
        if (candDur > 0.5) {
            ref.duration = candDur;
        }
    }
    return YES;
}

static BOOL TLMSApplyItunesSongItem(NSDictionary *item, TLManualAppleReference *ref) {
    NSString *art = TLMSString(item[@"artworkUrl100"]);
    if (art.length == 0) {
        art = TLMSString(item[@"artworkUrl60"]);
    }
    if (art.length == 0) {
        return NO;
    }
    if ([art hasPrefix:@"http://"]) {
        art = [@"https://" stringByAppendingString:[art substringFromIndex:7]];
    }
    ref.artworkURL = art;
    if (ref.album.length == 0) {
        ref.album = TLMSString(item[@"collectionName"]);
    }
    if (ref.duration <= 0.5) {
        double candDur = [item[@"trackTimeMillis"] respondsToSelector:@selector(doubleValue)]
            ? [item[@"trackTimeMillis"] doubleValue] / 1000.0 : 0.0;
        if (candDur > 0.5) {
            ref.duration = candDur;
        }
    }
    return YES;
}

static TLManualAppleReference *TLMSFetchAppleReference(NSString *title,
                                                       NSString *artist,
                                                       NSString *album,
                                                       double duration) {
    TLManualAppleReference *ref = [[TLManualAppleReference alloc] init];
    ref.title = title ?: @"";
    ref.artist = artist ?: @"";
    ref.album = album ?: @"";
    ref.duration = duration;
    ref.artworkURL = @"";

    if (title.length == 0) {
        return ref;
    }

    NSString *appleMusicID = TLMSMatchingNowPlayingAppleID(title, artist);
    NSArray<NSString *> *storefronts = TLMSAppleStorefronts();
    NSString *authHeader = TLAppleLyricsAuthorizationToken();

    NSString *cleanArtist = [TLSongCacheManager primarySearchArtist:artist];
    NSString *cleanTitle = [TLSongCacheManager stripArtistBrackets:title];
    NSMutableArray<NSString *> *terms = [NSMutableArray array];
    if (cleanArtist.length > 0) {
        [terms addObject:[NSString stringWithFormat:@"%@ %@", title, cleanArtist]];
    }
    if (![terms containsObject:title]) {
        [terms addObject:title];
    }
    if (cleanTitle.length > 0 && ![terms containsObject:cleanTitle]) {
        [terms addObject:cleanTitle];
    }

    // 1. Official Apple Music Web amp-api (same primary channel as CloudPulse).
    // Omit Media-User-Token on public catalog requests to avoid per-user 42900 throttling.
    if (authHeader.length > 0) {
        NSDictionary<NSString *, NSString *> *ampHeaders = @{
            @"Authorization": authHeader,
            @"Origin": @"https://music.apple.com",
            @"Referer": @"https://music.apple.com/",
            @"Accept": @"application/json",
        };
        if (appleMusicID.length > 0) {
            for (NSString *sf in storefronts) {
                NSString *url = [NSString stringWithFormat:
                    @"https://amp-api.music.apple.com/v1/catalog/%@/songs/%@",
                    sf, appleMusicID];
                id root = TLMSJSON(TLMSHTTPGetWithTimeout(url, ampHeaders, 4.5));
                NSArray *dataArr = TLMSDict(root)[@"data"];
                NSDictionary *songItem = ([dataArr isKindOfClass:[NSArray class]] && dataArr.count > 0 &&
                                          [dataArr.firstObject isKindOfClass:[NSDictionary class]])
                    ? dataArr.firstObject : nil;
                if (songItem && TLMSApplyAppleAmpSongItem(songItem, ref)) {
                    return ref;
                }
            }
        }

        NSDictionary *bestAmpItem = nil;
        double bestAmpScore = -1.0;
        for (NSString *sf in storefronts) {
            for (NSString *term in terms) {
                NSString *url = [NSString stringWithFormat:
                    @"https://amp-api.music.apple.com/v1/catalog/%@/search?term=%@&types=songs&limit=10",
                    sf, TLMSURLEncode(term)];
                id root = TLMSJSON(TLMSHTTPGetWithTimeout(url, ampHeaders, 4.5));
                NSArray *songs = TLMSDict(TLMSDict(TLMSDict(root)[@"results"])[@"songs"])[@"data"];
                if (![songs isKindOfClass:[NSArray class]]) continue;
                for (NSDictionary *item in songs) {
                    if (![item isKindOfClass:[NSDictionary class]]) continue;
                    NSDictionary *attrs = TLMSDict(item[@"attributes"]);
                    NSString *candTitle = TLMSString(attrs[@"name"]);
                    NSString *candArtist = TLMSString(attrs[@"artistName"]);
                    double candDur = [attrs[@"durationInMillis"] respondsToSelector:@selector(doubleValue)]
                        ? [attrs[@"durationInMillis"] doubleValue] / 1000.0 : 0.0;
                    double s = TLMSScoreAppleCandidate(title, artist, duration, candTitle, candArtist, candDur);
                    if (s > bestAmpScore) {
                        bestAmpScore = s;
                        bestAmpItem = item;
                    }
                }
                if (bestAmpScore >= 70.0) {
                    break;
                }
            }
            if (bestAmpScore >= 70.0) {
                break;
            }
        }
        if (bestAmpItem && bestAmpScore >= 40.0 && TLMSApplyAppleAmpSongItem(bestAmpItem, ref)) {
            return ref;
        }
    }

    // 2. Fallback: Apple official iTunes Lookup (by ID) and iTunes Search API.
    if (appleMusicID.length > 0) {
        for (NSString *sf in storefronts) {
            NSString *url = [NSString stringWithFormat:
                @"https://itunes.apple.com/lookup?id=%@&entity=song&country=%@",
                appleMusicID, sf];
            id root = TLMSJSON(TLMSHTTPGetWithTimeout(url, @{@"Accept": @"application/json"}, 4.5));
            NSArray *items = TLMSDict(root)[@"results"];
            if (![items isKindOfClass:[NSArray class]]) continue;
            for (NSDictionary *item in items) {
                if ([item isKindOfClass:[NSDictionary class]] &&
                    [TLMSString(item[@"kind"]) isEqualToString:@"song"] &&
                    TLMSApplyItunesSongItem(item, ref)) {
                    return ref;
                }
            }
        }
    }

    NSDictionary *bestItem = nil;
    double bestScore = -1.0;
    for (NSString *country in storefronts) {
        for (NSString *term in terms) {
            NSString *url = [NSString stringWithFormat:
                @"https://itunes.apple.com/search?term=%@&media=music&entity=song&limit=10&country=%@",
                TLMSURLEncode(term), country];
            id root = TLMSJSON(TLMSHTTPGetWithTimeout(url, @{@"Accept": @"application/json"}, 4.5));
            NSArray *items = TLMSDict(root)[@"results"];
            if (![items isKindOfClass:[NSArray class]]) continue;
            for (NSDictionary *item in items) {
                if (![item isKindOfClass:[NSDictionary class]]) continue;
                if (![TLMSString(item[@"kind"]) isEqualToString:@"song"]) continue;
                NSString *candTitle = TLMSString(item[@"trackName"]);
                NSString *candArtist = TLMSString(item[@"artistName"]);
                double candDur = [item[@"trackTimeMillis"] respondsToSelector:@selector(doubleValue)]
                    ? [item[@"trackTimeMillis"] doubleValue] / 1000.0 : 0.0;
                double s = TLMSScoreAppleCandidate(title, artist, duration, candTitle, candArtist, candDur);
                if (s > bestScore) {
                    bestScore = s;
                    bestItem = item;
                }
            }
            if (bestScore >= 70.0) {
                break;
            }
        }
        if (bestScore >= 70.0) {
            break;
        }
    }

    if (bestItem && bestScore >= 40.0) {
        TLMSApplyItunesSongItem(bestItem, ref);
    }
    return ref;
}

// MARK: - LRC & translation fetching (mirrors TLTranslator.m)

static NSString *TLMSHTMLUnescape(NSString *value) {
    if (value.length == 0) return value;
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
    NSRegularExpression *numeric = [NSRegularExpression regularExpressionWithPattern:@"&#(x?)([0-9A-Fa-f]+);"
                                                                             options:0 error:NULL];
    if (!numeric) return text;
    NSArray<NSTextCheckingResult *> *matches = [numeric matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    for (NSTextCheckingResult *match in [matches reverseObjectEnumerator]) {
        NSString *prefix = [text substringWithRange:[match rangeAtIndex:1]];
        NSString *digits = [text substringWithRange:[match rangeAtIndex:2]];
        unsigned int code = 0;
        if (prefix.length > 0) sscanf(digits.UTF8String, "%x", &code);
        else sscanf(digits.UTF8String, "%u", &code);
        if (code != 0) {
            [text replaceCharactersInRange:match.range withString:[NSString stringWithFormat:@"%C", (unichar)code]];
        }
    }
    return text;
}

static NSString *TLMSMaybeBase64Decode(NSString *value) {
    if (value.length == 0 || [value containsString:@"["]) return value;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || trimmed.length % 4 != 0) return value;
    NSData *decoded = [[NSData alloc] initWithBase64EncodedString:trimmed
                                                          options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!decoded) return value;
    NSString *text = [[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding];
    return (text.length > 0 && [text containsString:@"["]) ? text : value;
}

static BOOL TLMSLooksLikeCredit(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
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
        if ([trimmed hasPrefix:prefix]) return YES;
    }
    return NO;
}

static NSArray<NSDictionary *> *TLMSParseLRC(NSString *text) {
    if (text.length == 0) return @[];
    NSRegularExpression *tag = [NSRegularExpression
        regularExpressionWithPattern:@"\\[(\\d{1,3}):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]"
                             options:0 error:NULL];
    if (!tag) return @[];
    NSMutableArray<NSDictionary *> *lines = [NSMutableArray array];
    for (NSString *rawLine in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length == 0) continue;
        NSArray<NSTextCheckingResult *> *matches = [tag matchesInString:line options:0 range:NSMakeRange(0, line.length)];
        if (matches.count == 0) continue;
        NSString *content = [[line substringFromIndex:NSMaxRange(matches.lastObject.range)]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (content.length == 0 || TLMSLooksLikeCredit(content)) continue;
        for (NSTextCheckingResult *match in matches) {
            double mins = [[line substringWithRange:[match rangeAtIndex:1]] doubleValue];
            double secs = [[line substringWithRange:[match rangeAtIndex:2]] doubleValue];
            double frac = 0.0;
            NSRange fracRange = [match rangeAtIndex:3];
            if (fracRange.location != NSNotFound) {
                NSString *digits = [line substringWithRange:fracRange];
                double val = digits.doubleValue;
                if (digits.length == 1) val /= 10.0;
                else if (digits.length == 2) val /= 100.0;
                else val /= 1000.0;
                frac = val;
            }
            [lines addObject:@{
                @"t": @(mins * 60.0 + secs + frac),
                @"o": content,
                @"tr": @"",
            }];
        }
    }
    [lines sortUsingComparator:^NSComparisonResult(NSDictionary *l, NSDictionary *r) {
        double lt = [l[@"t"] doubleValue], rt = [r[@"t"] doubleValue];
        if (lt < rt) return NSOrderedAscending;
        if (lt > rt) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return lines;
}

static NSArray<NSDictionary *> *TLMSMergeTranslation(NSArray<NSDictionary *> *original,
                                                     NSArray<NSDictionary *> *translated) {
    if (original.count == 0) return @[];
    BOOL indexFallback = (translated.count == original.count);
    NSMutableArray<NSDictionary *> *merged = [NSMutableArray arrayWithCapacity:original.count];
    for (NSUInteger i = 0; i < original.count; i++) {
        NSDictionary *line = original[i];
        double lineTime = [line[@"t"] doubleValue];
        NSDictionary *best = nil;
        double bestDelta = 0.4;
        for (NSDictionary *cand in translated) {
            if (TLMSString(cand[@"o"]).length == 0) continue;
            double delta = fabs([cand[@"t"] doubleValue] - lineTime);
            if (delta <= bestDelta) {
                bestDelta = delta;
                best = cand;
            }
        }
        if (!best && indexFallback) {
            best = translated[i];
        }
        NSString *tr = best ? TLMSString(best[@"o"]) : @"";
        [merged addObject:@{
            @"t": @(lineTime),
            @"o": TLMSString(line[@"o"]),
            @"tr": tr,
        }];
    }
    return merged;
}

static NSArray<NSDictionary *> *TLMSFetchQQMusicuLyricsWithCookie(NSString *songMid,
                                                                  NSString *cookie) {
    if (songMid.length == 0) return nil;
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
    if (!payload) return nil;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://u.y.qq.com/cgi-bin/musicu.fcg"]];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 5.0;
    req.HTTPBody = payload;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
    [req setValue:@"QQMusic/2111" forHTTPHeaderField:@"User-Agent"];
    if (cookie.length > 0) {
        [req setValue:cookie forHTTPHeaderField:@"Cookie"];
    }
    id root = TLMSJSON(TLMSHTTPSync(req));
    NSDictionary *data = TLMSDict(TLMSDict(TLMSDict(root)[@"req"])[@"data"]);
    if (data.count == 0) return nil;
    NSString *lyrics = TLMSHTMLUnescape(TLMSMaybeBase64Decode(TLMSString(data[@"lyric"])));
    NSString *trans = TLMSHTMLUnescape(TLMSMaybeBase64Decode(TLMSString(data[@"trans"])));
    NSArray<NSDictionary *> *orig = TLMSParseLRC(lyrics);
    if (orig.count < 2) return nil;
    return TLMSMergeTranslation(orig, TLMSParseLRC(trans));
}

static NSArray<NSDictionary *> *TLMSFetchQQMusicuLyrics(NSString *songMid) {
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        NSArray<NSDictionary *> *authLines = TLMSFetchQQMusicuLyricsWithCookie(songMid, cookie);
        if (authLines) {
            return authLines;
        }
    }
    return TLMSFetchQQMusicuLyricsWithCookie(songMid, nil);
}

static NSArray<NSDictionary *> *TLMSFetchCandidateLyrics(TLManualSearchCandidate *cand) {
    if ([cand.provider isEqualToString:@"netease"]) {
        NSString *url = [NSString stringWithFormat:
            @"https://music.163.com/api/song/lyric?os=pc&id=%@&lv=-1&kv=-1&tv=-1&yv=-1&rv=-1",
            TLMSURLEncode(cand.songId)];
        id root = TLMSJSON(TLMSHTTPGet(url, @{@"Referer": @"https://music.163.com/"}));
        if (![root isKindOfClass:[NSDictionary class]]) return nil;
        NSString *lrc = TLMSString(TLMSDict(root[@"lrc"])[@"lyric"]);
        NSString *tlyric = TLMSString(TLMSDict(root[@"tlyric"])[@"lyric"]);
        NSArray<NSDictionary *> *orig = TLMSParseLRC(lrc);
        if (orig.count < 2) return nil;
        return TLMSMergeTranslation(orig, TLMSParseLRC(tlyric));
    }
    if ([cand.provider isEqualToString:@"qq"]) {
        return TLMSFetchQQMusicuLyrics(cand.songId);
    }
    return nil;
}

// MARK: - Artwork Cell Helper

static UIImage *TLMSPlaceholderArtwork(void) {
    static UIImage *placeholder;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
        placeholder = [UIImage systemImageNamed:@"music.note" withConfiguration:cfg];
    });
    return placeholder;
}

static void TLMSLoadArtwork(NSString *urlString,
                            NSCache<NSString *, UIImage *> *memoryCache,
                            UIImageView *imageView,
                            NSString * (^currentToken)(void)) {
    imageView.tintColor = UIColor.tertiaryLabelColor;
    if (urlString.length == 0) {
        imageView.image = TLMSPlaceholderArtwork();
        imageView.contentMode = UIViewContentModeCenter;
        return;
    }
    UIImage *cached = [memoryCache objectForKey:urlString];
    if (cached) {
        imageView.image = cached;
        imageView.contentMode = UIViewContentModeScaleAspectFill;
        return;
    }
    imageView.image = TLMSPlaceholderArtwork();
    imageView.contentMode = UIViewContentModeCenter;
    NSString *safeURL = urlString;
    if ([safeURL hasPrefix:@"http://"]) {
        safeURL = [@"https://" stringByAppendingString:[safeURL substringFromIndex:7]];
    }
    NSString *expectedToken = [urlString copy];
    NSURL *url = [NSURL URLWithString:safeURL];
    if (!url) return;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 8.0;
    [req setValue:@"image/*" forHTTPHeaderField:@"Accept"];
    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                   @"AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
 forHTTPHeaderField:@"User-Agent"];

    __weak UIImageView *weakImageView = imageView;
    NSURLSessionDataTask *task = [TLManualEphemeralSession()
        dataTaskWithRequest:req
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error || data.length == 0) return;
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSInteger code = [(NSHTTPURLResponse *)response statusCode];
            if (code < 200 || code >= 300) return;
        }
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        [memoryCache setObject:img forKey:expectedToken cost:data.length];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *strongView = weakImageView;
            if (!strongView) return;
            if (currentToken && ![currentToken() isEqualToString:expectedToken]) return;
            strongView.contentMode = UIViewContentModeScaleAspectFill;
            strongView.image = img;
        });
    }];
    [task resume];
}

// MARK: - Custom Track Row Cell (with Artwork + Badge + Match %)

@interface TLManualTrackCell : UITableViewCell
@property (nonatomic, strong) UIImageView *artworkView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, copy) NSString *representedArtworkURL;
@end

@implementation TLManualTrackCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        UIImageView *artwork = [[UIImageView alloc] initWithFrame:CGRectZero];
        artwork.translatesAutoresizingMaskIntoConstraints = NO;
        artwork.backgroundColor = UIColor.tertiarySystemFillColor;
        artwork.layer.cornerRadius = 8.0;
        artwork.layer.masksToBounds = YES;
        artwork.contentMode = UIViewContentModeCenter;
        artwork.image = TLMSPlaceholderArtwork();
        artwork.tintColor = UIColor.tertiaryLabelColor;
        self.artworkView = artwork;

        UILabel *title = [[UILabel alloc] initWithFrame:CGRectZero];
        title.translatesAutoresizingMaskIntoConstraints = NO;
        title.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
        title.textColor = UIColor.labelColor;
        title.numberOfLines = 1;
        self.titleLabel = title;

        UILabel *subtitle = [[UILabel alloc] initWithFrame:CGRectZero];
        subtitle.translatesAutoresizingMaskIntoConstraints = NO;
        subtitle.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
        subtitle.textColor = UIColor.secondaryLabelColor;
        subtitle.numberOfLines = 1;
        self.subtitleLabel = subtitle;

        UILabel *badge = [[UILabel alloc] initWithFrame:CGRectZero];
        badge.translatesAutoresizingMaskIntoConstraints = NO;
        badge.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
        badge.textAlignment = NSTextAlignmentCenter;
        badge.layer.cornerRadius = 4.0;
        badge.layer.masksToBounds = YES;
        [badge setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [badge setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        self.badgeLabel = badge;

        UILabel *meta = [[UILabel alloc] initWithFrame:CGRectZero];
        meta.translatesAutoresizingMaskIntoConstraints = NO;
        meta.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        meta.textColor = UIColor.secondaryLabelColor;
        meta.numberOfLines = 1;
        self.metaLabel = meta;

        [self.contentView addSubview:artwork];
        [self.contentView addSubview:title];
        [self.contentView addSubview:subtitle];
        [self.contentView addSubview:badge];
        [self.contentView addSubview:meta];

        [NSLayoutConstraint activateConstraints:@[
            [artwork.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14],
            [artwork.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [artwork.widthAnchor constraintEqualToConstant:48],
            [artwork.heightAnchor constraintEqualToConstant:48],
            [artwork.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:10],
            [artwork.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10],

            [title.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:9],
            [title.leadingAnchor constraintEqualToAnchor:artwork.trailingAnchor constant:12],
            [title.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-12],

            [subtitle.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
            [subtitle.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
            [subtitle.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],

            [badge.topAnchor constraintEqualToAnchor:subtitle.bottomAnchor constant:4],
            [badge.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
            [badge.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-9],

            [meta.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
            [meta.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:6],
            [meta.trailingAnchor constraintLessThanOrEqualToAnchor:title.trailingAnchor],
        ]];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.representedArtworkURL = nil;
    self.artworkView.image = TLMSPlaceholderArtwork();
    self.artworkView.contentMode = UIViewContentModeCenter;
}

- (void)configureBadgeText:(NSString *)text color:(UIColor *)color {
    self.badgeLabel.text = [NSString stringWithFormat:@" %@ ", text];
    self.badgeLabel.textColor = color;
    self.badgeLabel.backgroundColor = [color colorWithAlphaComponent:0.14];
}

@end

// MARK: - On-demand Lyric Preview Controller

@interface TLManualLyricPreviewController : UITableViewController
@property (nonatomic, copy) NSArray<NSDictionary *> *lines;
@property (nonatomic, copy) NSString *headerTitle;
@end

@implementation TLManualLyricPreviewController

- (instancetype)initWithTitle:(NSString *)title lines:(NSArray<NSDictionary *> *)lines {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _headerTitle = [title copy] ?: @"歌词预览";
        _lines = [lines copy] ?: @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"歌词预览";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView.estimatedRowHeight = 52;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.lines.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    NSUInteger transCount = 0;
    for (NSDictionary *line in self.lines) {
        if (TLMSString(line[@"tr"]).length > 0) transCount++;
    }
    return [NSString stringWithFormat:@"%@ · 共 %lu 行原文，%lu 行译文",
            self.headerTitle, (unsigned long)self.lines.count, (unsigned long)transCount];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"lyricLine"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"lyricLine"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    NSDictionary *line = self.lines[indexPath.row];
    double t = [line[@"t"] doubleValue];
    NSString *orig = TLMSString(line[@"o"]);
    NSString *tr = TLMSString(line[@"tr"]);

    cell.textLabel.numberOfLines = 0;
    cell.textLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    cell.textLabel.text = [NSString stringWithFormat:@"[%@] %@", TLMSFormatDuration(t), orig];

    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = tr.length > 0 ? UIColor.secondaryLabelColor : UIColor.tertiaryLabelColor;
    cell.detailTextLabel.text = tr.length > 0 ? tr : @"（无译文）";
    return cell;
}

@end

// MARK: - Candidate Confirmation Controller

@interface TLManualLyricConfirmController : UITableViewController
@property (nonatomic, strong) TLSongCacheEntry *entry;
@property (nonatomic, strong) TLManualAppleReference *appleRef;
@property (nonatomic, strong) TLManualSearchCandidate *candidate;
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *artworkCache;
@property (nonatomic, copy, nullable) void (^onApplied)(void);

@property (nonatomic, assign) BOOL loadingLyrics;
@property (nonatomic, copy, nullable) NSArray<NSDictionary *> *fetchedLines;
@property (nonatomic, assign) NSUInteger translatedLineCount;
@end

@implementation TLManualLyricConfirmController

- (instancetype)initWithEntry:(TLSongCacheEntry *)entry
                     appleRef:(TLManualAppleReference *)appleRef
                    candidate:(TLManualSearchCandidate *)candidate
                 artworkCache:(NSCache<NSString *, UIImage *> *)artworkCache {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _entry = entry;
        _appleRef = appleRef;
        _candidate = candidate;
        _artworkCache = artworkCache;
        _loadingLyrics = YES;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"确认替换译文";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    [self.tableView registerClass:[TLManualTrackCell class] forCellReuseIdentifier:@"track"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;

    [self loadCandidateLyrics];
}

- (void)loadCandidateLyrics {
    self.loadingLyrics = YES;
    [self.tableView reloadData];
    TLManualSearchCandidate *cand = self.candidate;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSDictionary *> *lines = TLMSFetchCandidateLyrics(cand);
        NSUInteger trCount = 0;
        for (NSDictionary *line in lines) {
            if (TLMSString(line[@"tr"]).length > 0) {
                trCount++;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.loadingLyrics = NO;
            strongSelf.fetchedLines = lines;
            strongSelf.translatedLineCount = trCount;
            [strongSelf.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 2;
    if (section == 1) return 4;
    return 2;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"歌曲对比（上：Apple Music · 下：所选来源）";
    if (section == 1) return @"匹配与歌词检查";
    return @"操作";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 2) {
        return @"仅替换当前歌曲的译文缓存并清除「无译文」标记，不会影响或删除逐字 TTML 缓存。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        TLManualTrackCell *cell = [tableView dequeueReusableCellWithIdentifier:@"track" forIndexPath:indexPath];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        if (indexPath.row == 0) {
            cell.titleLabel.text = self.appleRef.title.length > 0 ? self.appleRef.title : @"未知歌曲";
            NSString *sub = self.appleRef.album.length > 0
                ? [NSString stringWithFormat:@"%@ · %@", self.appleRef.artist ?: @"未知歌手", self.appleRef.album]
                : (self.appleRef.artist.length > 0 ? self.appleRef.artist : @"未知歌手");
            cell.subtitleLabel.text = sub;
            [cell configureBadgeText:@"Apple Music" color:UIColor.systemPinkColor];
            cell.metaLabel.text = [NSString stringWithFormat:@"时长 %@", TLMSFormatDuration(self.appleRef.duration)];
            cell.metaLabel.textColor = UIColor.secondaryLabelColor;
            cell.representedArtworkURL = self.appleRef.artworkURL;
            __weak TLManualTrackCell *weakCell = cell;
            TLMSLoadArtwork(self.appleRef.artworkURL, self.artworkCache, cell.artworkView, ^NSString *{
                return weakCell.representedArtworkURL;
            });
        } else {
            TLManualSearchCandidate *c = self.candidate;
            cell.titleLabel.text = c.title;
            NSString *sub = c.album.length > 0
                ? [NSString stringWithFormat:@"%@ · %@", c.artist.length > 0 ? c.artist : @"未知歌手", c.album]
                : (c.artist.length > 0 ? c.artist : @"未知歌手");
            cell.subtitleLabel.text = sub;
            [cell configureBadgeText:TLMSProviderDisplayName(c.provider) color:TLMSProviderAccentColor(c.provider)];
            cell.metaLabel.text = [NSString stringWithFormat:@"时长 %@", TLMSFormatDuration(c.duration)];
            cell.metaLabel.textColor = UIColor.secondaryLabelColor;
            cell.representedArtworkURL = c.artworkURL;
            __weak TLManualTrackCell *weakCell = cell;
            TLMSLoadArtwork(c.artworkURL, self.artworkCache, cell.artworkView, ^NSString *{
                return weakCell.representedArtworkURL;
            });
        }
        return cell;
    }

    if (indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"stat"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"stat"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        if (indexPath.row == 0) {
            cell.textLabel.text = @"元数据匹配率";
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld%%", (long)self.candidate.matchPercent];
            cell.detailTextLabel.textColor = TLMSMatchColor(self.candidate.matchPercent);
        } else if (indexPath.row == 1) {
            cell.textLabel.text = @"时长差";
            if (self.candidate.durationDelta >= 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%.1f 秒", self.candidate.durationDelta];
                if (self.candidate.durationDelta > 5.0) {
                    cell.detailTextLabel.textColor = UIColor.systemOrangeColor;
                }
            } else {
                cell.detailTextLabel.text = @"未知";
            }
        } else if (indexPath.row == 2) {
            cell.textLabel.text = @"原文歌词";
            if (self.loadingLyrics) {
                cell.detailTextLabel.text = @"正在获取…";
            } else if (self.fetchedLines.count >= 2) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"已获取（%lu 行）",
                                             (unsigned long)self.fetchedLines.count];
            } else {
                cell.detailTextLabel.text = @"无可用歌词";
                cell.detailTextLabel.textColor = UIColor.systemRedColor;
            }
        } else {
            cell.textLabel.text = @"中文译文";
            if (self.loadingLyrics) {
                cell.detailTextLabel.text = @"正在获取…";
            } else if (self.translatedLineCount > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"已获取（%lu 行）",
                                             (unsigned long)self.translatedLineCount];
                cell.detailTextLabel.textColor = UIColor.systemGreenColor;
            } else {
                cell.detailTextLabel.text = @"无译文";
                cell.detailTextLabel.textColor = UIColor.systemRedColor;
            }
        }
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"action"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"action"];
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    if (indexPath.row == 0) {
        BOOL canPreview = !self.loadingLyrics && self.fetchedLines.count >= 2;
        cell.textLabel.text = self.loadingLyrics ? @"正在加载歌词…" : @"预览歌词";
        cell.textLabel.textColor = canPreview ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
        cell.selectionStyle = canPreview ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    } else {
        BOOL canApply = !self.loadingLyrics && self.fetchedLines.count >= 2 && self.translatedLineCount > 0;
        cell.textLabel.text = self.loadingLyrics
            ? @"等待歌词加载…"
            : (canApply ? @"应用此译文" : @"该候选无译文，无法应用");
        cell.textLabel.textColor = canApply ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
        cell.selectionStyle = canApply ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 2 || self.loadingLyrics) {
        return;
    }
    if (indexPath.row == 0) {
        if (self.fetchedLines.count < 2) return;
        TLManualLyricPreviewController *preview =
            [[TLManualLyricPreviewController alloc] initWithTitle:self.candidate.title lines:self.fetchedLines];
        [self.navigationController pushViewController:preview animated:YES];
        return;
    }
    if (indexPath.row == 1) {
        if (self.fetchedLines.count < 2 || self.translatedLineCount == 0) return;
        double effectiveDuration = self.entry.duration > 0.5 ? self.entry.duration : self.appleRef.duration;
        NSDictionary *candidateInfo = @{
            @"id": self.candidate.songId ?: @"",
            @"title": self.candidate.title ?: @"",
            @"artist": self.candidate.artist ?: @"",
            @"album": self.candidate.album ?: @"",
            @"duration": @(self.candidate.duration),
            @"score": @(self.candidate.matchPercent),
        };
        BOOL saved = [TLSongCacheManager saveManualTranslationLines:self.fetchedLines
                                                          forArtist:self.entry.artist
                                                              title:self.entry.title
                                                           duration:effectiveDuration
                                                           provider:self.candidate.provider
                                                      candidateInfo:candidateInfo];
        if (!saved) {
            UIAlertController *err = [UIAlertController alertControllerWithTitle:@"保存失败"
                message:@"无法写入译文缓存文件，请检查存储权限。"
                preferredStyle:UIAlertControllerStyleAlert];
            [err addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:err animated:YES completion:nil];
            return;
        }
        if (self.onApplied) {
            self.onApplied();
        }
        UIAlertController *ok = [UIAlertController alertControllerWithTitle:@"已应用译文"
            message:@"译文缓存已更新（未改动逐字 TTML），下次播放或切歌即可生效。"
            preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [ok addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSArray<UIViewController *> *stack = weakSelf.navigationController.viewControllers;
            if (stack.count >= 3) {
                [weakSelf.navigationController popToViewController:stack[stack.count - 3] animated:YES];
            } else {
                [weakSelf.navigationController popViewControllerAnimated:YES];
            }
        }]];
        [self presentViewController:ok animated:YES completion:nil];
    }
}

@end

// MARK: - Main Search Controller

@interface TLManualLyricSearchController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>

@property (nonatomic, strong) TLSongCacheEntry *entry;
@property (nonatomic, strong) TLManualAppleReference *appleRef;
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *artworkCache;

@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UISegmentedControl *sourceSegment;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;

@property (nonatomic, copy) NSArray<TLManualSearchCandidate *> *candidates;
@property (nonatomic, assign) BOOL isInitialMode;
@property (nonatomic, assign) BOOL isLoading;
@property (nonatomic, copy) NSString *statusMessage;
@property (nonatomic, assign) NSUInteger searchGeneration;

@end

@implementation TLManualLyricSearchController

- (instancetype)initWithEntry:(TLSongCacheEntry *)entry {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _entry = entry;
        _appleRef = [[TLManualAppleReference alloc] init];
        _appleRef.title = entry.title ?: @"";
        _appleRef.artist = entry.artist ?: @"";
        _appleRef.album = entry.album ?: @"";
        _appleRef.duration = entry.duration;
        _appleRef.artworkURL = @"";

        _artworkCache = [[NSCache alloc] init];
        _artworkCache.countLimit = 80;
        _artworkCache.totalCostLimit = 8 * 1024 * 1024;
        _candidates = @[];
        _isInitialMode = YES;
        _statusMessage = @"正在同时查找网易云与 QQ 音乐候选…";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"搜索译文";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    NSString *primaryArtist = [TLSongCacheManager primarySearchArtist:self.entry.artist];
    NSString *defaultQuery = primaryArtist.length > 0
        ? [NSString stringWithFormat:@"%@ %@", self.entry.title ?: @"", primaryArtist]
        : (self.entry.title ?: @"");
    defaultQuery = [defaultQuery stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

    UISearchBar *searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    searchBar.translatesAutoresizingMaskIntoConstraints = NO;
    searchBar.placeholder = @"输入歌名或歌手搜索";
    searchBar.searchBarStyle = UISearchBarStyleMinimal;
    searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    searchBar.returnKeyType = UIReturnKeySearch;
    searchBar.text = defaultQuery;
    searchBar.delegate = self;
    self.searchBar = searchBar;
    [self.view addSubview:searchBar];

    UISegmentedControl *segment = [[UISegmentedControl alloc] initWithItems:@[@"全部", @"网易云", @"QQ 音乐"]];
    segment.translatesAutoresizingMaskIntoConstraints = NO;
    segment.selectedSegmentIndex = 0;
    [segment addTarget:self action:@selector(sourceChanged) forControlEvents:UIControlEventValueChanged];
    self.sourceSegment = segment;
    [self.view addSubview:segment];

    UITableView *tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    tableView.translatesAutoresizingMaskIntoConstraints = NO;
    tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    tableView.dataSource = self;
    tableView.delegate = self;
    tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    tableView.rowHeight = UITableViewAutomaticDimension;
    tableView.estimatedRowHeight = 72;
    [tableView registerClass:[TLManualTrackCell class] forCellReuseIdentifier:@"track"];
    self.tableView = tableView;
    [self.view addSubview:tableView];

    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.hidesWhenStopped = YES;
    self.spinner = spinner;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:spinner];

    [NSLayoutConstraint activateConstraints:@[
        [searchBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [searchBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [searchBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],

        [segment.topAnchor constraintEqualToAnchor:searchBar.bottomAnchor constant:4],
        [segment.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [segment.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],

        [tableView.topAnchor constraintEqualToAnchor:segment.bottomAnchor constant:8],
        [tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    [self loadAppleReference];
    if (defaultQuery.length > 0) {
        [self executeSearchWithQuery:defaultQuery sourceIndex:0 initialMode:YES];
    } else {
        self.statusMessage = @"请输入关键词后点击搜索";
        [self.tableView reloadData];
    }
}

- (void)loadAppleReference {
    NSString *title = self.entry.title ?: @"";
    NSString *artist = self.entry.artist ?: @"";
    NSString *album = self.entry.album ?: @"";
    double duration = self.entry.duration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        TLManualAppleReference *ref = TLMSFetchAppleReference(title, artist, album, duration);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.appleRef = ref;
            // Re-score any loaded candidates if Apple lookup supplied a previously missing duration.
            if (strongSelf.entry.duration <= 0.5 && ref.duration > 0.5 && strongSelf.candidates.count > 0) {
                for (TLManualSearchCandidate *cand in strongSelf.candidates) {
                    cand.matchPercent = TLMSComputeMatchPercent(ref.title, ref.artist, ref.duration, cand);
                }
                strongSelf.candidates = [strongSelf sortedCandidates:strongSelf.candidates];
            }
            [strongSelf.tableView reloadData];
        });
    });
}

- (NSArray<TLManualSearchCandidate *> *)sortedCandidates:(NSArray<TLManualSearchCandidate *> *)list {
    return [list sortedArrayUsingComparator:^NSComparisonResult(TLManualSearchCandidate *l, TLManualSearchCandidate *r) {
        if (l.matchPercent > r.matchPercent) return NSOrderedAscending;
        if (l.matchPercent < r.matchPercent) return NSOrderedDescending;
        double ld = l.durationDelta >= 0 ? l.durationDelta : 9999.0;
        double rd = r.durationDelta >= 0 ? r.durationDelta : 9999.0;
        if (ld < rd) return NSOrderedAscending;
        if (ld > rd) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

- (void)sourceChanged {
    [self.searchBar resignFirstResponder];
    NSString *query = [self.searchBar.text stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.isInitialMode = NO;
    self.candidates = @[];
    if (query.length == 0) {
        self.searchGeneration++;
        self.isLoading = NO;
        [self.spinner stopAnimating];
        self.statusMessage = @"请输入关键词后点击搜索";
        [self.tableView reloadData];
        return;
    }
    [self executeSearchWithQuery:query sourceIndex:self.sourceSegment.selectedSegmentIndex initialMode:NO];
}

- (void)executeSearchWithQuery:(NSString *)query
                   sourceIndex:(NSInteger)sourceIndex
                   initialMode:(BOOL)initialMode {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.searchGeneration++;
    NSUInteger generation = self.searchGeneration;
    self.isInitialMode = initialMode;
    self.candidates = @[];

    if (trimmed.length == 0) {
        self.isLoading = NO;
        [self.spinner stopAnimating];
        self.statusMessage = @"请输入关键词后点击搜索";
        [self.tableView reloadData];
        return;
    }

    self.isLoading = YES;
    self.statusMessage = initialMode
        ? @"正在同时查找网易云与 QQ 音乐高匹配候选…"
        : @"正在搜索…";
    [self.spinner startAnimating];
    [self.tableView reloadData];

    NSString *refTitle = self.appleRef.title.length > 0 ? self.appleRef.title : (self.entry.title ?: @"");
    NSString *refArtist = self.appleRef.artist.length > 0 ? self.appleRef.artist : (self.entry.artist ?: @"");
    double refDuration = self.appleRef.duration > 0.5 ? self.appleRef.duration : self.entry.duration;

    BOOL searchNetEase = (sourceIndex == 0 || sourceIndex == 1);
    BOOL searchQQ = (sourceIndex == 0 || sourceIndex == 2);
    NSUInteger limit = (sourceIndex == 0) ? 12 : 20;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __block NSArray<TLManualSearchCandidate *> *neResults = @[];
        __block NSArray<TLManualSearchCandidate *> *qqResults = @[];
        dispatch_group_t group = dispatch_group_create();
        dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);

        if (searchNetEase) {
            dispatch_group_enter(group);
            dispatch_async(queue, ^{
                neResults = TLMSSearchNetEase(trimmed, limit);
                dispatch_group_leave(group);
            });
        }
        if (searchQQ) {
            dispatch_group_enter(group);
            dispatch_async(queue, ^{
                qqResults = TLMSSearchQQ(trimmed, limit);
                dispatch_group_leave(group);
            });
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);

        NSMutableArray<TLManualSearchCandidate *> *merged = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        for (NSArray<TLManualSearchCandidate *> *batch in @[neResults ?: @[], qqResults ?: @[]]) {
            for (TLManualSearchCandidate *cand in batch) {
                NSString *key = [NSString stringWithFormat:@"%@|%@", cand.provider, cand.songId];
                if ([seen containsObject:key]) continue;
                [seen addObject:key];
                cand.matchPercent = TLMSComputeMatchPercent(refTitle, refArtist, refDuration, cand);
                [merged addObject:cand];
            }
        }

        NSArray<TLManualSearchCandidate *> *sorted = [weakSelf sortedCandidates:merged] ?: @[];
        if (initialMode && sorted.count > 0) {
            NSMutableArray<TLManualSearchCandidate *> *highMatch = [NSMutableArray array];
            for (TLManualSearchCandidate *cand in sorted) {
                if (cand.matchPercent >= 50) {
                    [highMatch addObject:cand];
                }
            }
            if (highMatch.count > 0) {
                sorted = highMatch.count > 12 ? [highMatch subarrayWithRange:NSMakeRange(0, 12)] : highMatch;
            } else if (sorted.count > 10) {
                sorted = [sorted subarrayWithRange:NSMakeRange(0, 10)];
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.searchGeneration != generation) {
                return;
            }
            strongSelf.isLoading = NO;
            [strongSelf.spinner stopAnimating];
            strongSelf.candidates = sorted;
            strongSelf.statusMessage = sorted.count == 0 ? @"未找到相关歌曲，可尝试缩短关键词或切换音源" : @"";
            [strongSelf.tableView reloadData];
        });
    });
}

// MARK: - UISearchBarDelegate

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    NSString *trimmed = [searchText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        self.searchGeneration++;
        self.isInitialMode = NO;
        self.isLoading = NO;
        [self.spinner stopAnimating];
        self.candidates = @[];
        self.statusMessage = @"已清空候选，请输入关键词并点击搜索";
        [self.tableView reloadData];
    }
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    [self executeSearchWithQuery:searchBar.text ?: @""
                     sourceIndex:self.sourceSegment.selectedSegmentIndex
                     initialMode:NO];
}

// MARK: - UITableViewDataSource & UITableViewDelegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    return self.candidates.count > 0 ? self.candidates.count : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return @"当前 Apple Music 曲目（参照对比）";
    }
    if (self.isInitialMode) {
        return self.candidates.count > 0
            ? [NSString stringWithFormat:@"推荐候选 · 网易云 + QQ（共 %lu 首）", (unsigned long)self.candidates.count]
            : @"推荐候选 · 网易云 + QQ";
    }
    NSString *srcLabel = @"全部音源";
    if (self.sourceSegment.selectedSegmentIndex == 1) srcLabel = @"网易云音乐";
    else if (self.sourceSegment.selectedSegmentIndex == 2) srcLabel = @"QQ 音乐";
    return self.candidates.count > 0
        ? [NSString stringWithFormat:@"搜索结果 · %@（共 %lu 首）", srcLabel, (unsigned long)self.candidates.count]
        : [NSString stringWithFormat:@"搜索结果 · %@", srcLabel];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        TLManualTrackCell *cell = [tableView dequeueReusableCellWithIdentifier:@"track" forIndexPath:indexPath];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.titleLabel.text = self.appleRef.title.length > 0 ? self.appleRef.title : @"未知歌曲";
        NSString *sub = self.appleRef.album.length > 0
            ? [NSString stringWithFormat:@"%@ · %@", self.appleRef.artist.length > 0 ? self.appleRef.artist : @"未知歌手", self.appleRef.album]
            : (self.appleRef.artist.length > 0 ? self.appleRef.artist : @"未知歌手");
        cell.subtitleLabel.text = sub;
        [cell configureBadgeText:@"Apple Music" color:UIColor.systemPinkColor];
        cell.metaLabel.text = [NSString stringWithFormat:@"时长 %@", TLMSFormatDuration(self.appleRef.duration)];
        cell.metaLabel.textColor = UIColor.secondaryLabelColor;
        cell.representedArtworkURL = self.appleRef.artworkURL;
        __weak TLManualTrackCell *weakCell = cell;
        TLMSLoadArtwork(self.appleRef.artworkURL, self.artworkCache, cell.artworkView, ^NSString *{
            return weakCell.representedArtworkURL;
        });
        return cell;
    }

    if (self.candidates.count == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"empty"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        cell.textLabel.numberOfLines = 0;
        cell.textLabel.font = [UIFont systemFontOfSize:14.0];
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
        cell.textLabel.text = self.statusMessage.length > 0 ? self.statusMessage : @"暂无结果";
        return cell;
    }

    TLManualTrackCell *cell = [tableView dequeueReusableCellWithIdentifier:@"track" forIndexPath:indexPath];
    TLManualSearchCandidate *cand = self.candidates[indexPath.row];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.titleLabel.text = cand.title;
    NSString *artistText = cand.artist.length > 0 ? cand.artist : @"未知歌手";
    cell.subtitleLabel.text = cand.album.length > 0
        ? [NSString stringWithFormat:@"%@ · %@", artistText, cand.album]
        : artistText;
    [cell configureBadgeText:TLMSProviderDisplayName(cand.provider) color:TLMSProviderAccentColor(cand.provider)];

    NSMutableAttributedString *meta = [[NSMutableAttributedString alloc] init];
    UIFont *metaFont = cell.metaLabel.font;
    NSString *durPart = cand.durationDelta >= 0
        ? [NSString stringWithFormat:@"%@ (Δ%.1fs) · ", TLMSFormatDuration(cand.duration), cand.durationDelta]
        : [NSString stringWithFormat:@"%@ · ", TLMSFormatDuration(cand.duration)];
    [meta appendAttributedString:[[NSAttributedString alloc] initWithString:durPart attributes:@{
        NSForegroundColorAttributeName: UIColor.secondaryLabelColor,
        NSFontAttributeName: metaFont,
    }]];
    [meta appendAttributedString:[[NSAttributedString alloc] initWithString:
        [NSString stringWithFormat:@"匹配 %ld%%", (long)cand.matchPercent]
        attributes:@{
            NSForegroundColorAttributeName: TLMSMatchColor(cand.matchPercent),
            NSFontAttributeName: [UIFont systemFontOfSize:metaFont.pointSize weight:UIFontWeightSemibold],
        }]];
    cell.metaLabel.attributedText = meta;

    cell.representedArtworkURL = cand.artworkURL;
    __weak TLManualTrackCell *weakCell = cell;
    TLMSLoadArtwork(cand.artworkURL, self.artworkCache, cell.artworkView, ^NSString *{
        return weakCell.representedArtworkURL;
    });
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1 || self.candidates.count == 0) {
        return;
    }
    [self.searchBar resignFirstResponder];
    TLManualSearchCandidate *cand = self.candidates[indexPath.row];
    TLManualLyricConfirmController *confirm =
        [[TLManualLyricConfirmController alloc] initWithEntry:self.entry
                                                     appleRef:self.appleRef
                                                    candidate:cand
                                                 artworkCache:self.artworkCache];
    __weak typeof(self) weakSelf = self;
    confirm.onApplied = ^{
        if (weakSelf.onTranslationApplied) {
            weakSelf.onTranslationApplied();
        }
    };
    [self.navigationController pushViewController:confirm animated:YES];
}

@end
