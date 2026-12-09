#import "TLTrackIdentityResolver.h"

#import <CoreFoundation/CoreFoundation.h>

#include <math.h>
#include <stdlib.h>

static NSLock *TLIdentityLock;
static NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *TLIdentityCache;
static NSMutableDictionary<NSString *, NSMutableArray<dispatch_semaphore_t> *> *TLIdentityInFlight;

static void TLIdentityEnsureCache(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLIdentityLock = [[NSLock alloc] init];
        TLIdentityCache = [NSMutableDictionary dictionary];
        TLIdentityInFlight = [NSMutableDictionary dictionary];
    });
}

static NSURLSession *TLIdentitySharedSession(void) {
    static NSURLSession *session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.HTTPMaximumConnectionsPerHost = 8;
        configuration.timeoutIntervalForRequest = 4.0;
        configuration.timeoutIntervalForResource = 4.0;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

static NSString *TLIdentityNormalize(NSString *value) {
    NSString *normalized = [[value precomposedStringWithCompatibilityMapping] lowercaseString];
    NSMutableString *result = [NSMutableString stringWithCapacity:normalized.length];
    [normalized enumerateSubstringsInRange:NSMakeRange(0, normalized.length)
                                   options:NSStringEnumerationByComposedCharacterSequences
                                usingBlock:^(NSString *substring, NSRange substringRange,
                                             NSRange enclosingRange, BOOL *stop) {
        if ([substring rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location
            != NSNotFound) {
            [result appendString:substring];
        }
    }];
    return result;
}

static BOOL TLIdentityAlbumIsTitleWrapper(NSString *album, NSString *title) {
    if (album.length == 0 || title.length == 0) return YES;
    NSString *stripped = [album precomposedStringWithCompatibilityMapping];
    static NSRegularExpression *suffixRegex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        suffixRegex = [NSRegularExpression regularExpressionWithPattern:
            @"\\s*(?:[-–—]\\s*(?:single|ep)|[（(\\[]\\s*(?:single|ep)\\s*[）)\\]])\\s*$"
                                                                options:NSRegularExpressionCaseInsensitive
                                                                  error:NULL];
    });
    if (suffixRegex) {
        stripped = [suffixRegex stringByReplacingMatchesInString:stripped
                                                         options:0
                                                           range:NSMakeRange(0, stripped.length)
                                                    withTemplate:@""];
    }
    NSString *normAlbum = TLIdentityNormalize(stripped);
    NSString *normTitle = TLIdentityNormalize(title);
    return normAlbum.length == 0 || [normAlbum isEqualToString:normTitle];
}

static NSString *TLIdentityLatin(NSString *value) {
    NSMutableString *latin = [value mutableCopy] ?: [NSMutableString string];
    CFStringTransform((__bridge CFMutableStringRef)latin, NULL,
                      kCFStringTransformToLatin, false);
    CFStringTransform((__bridge CFMutableStringRef)latin, NULL,
                      kCFStringTransformStripDiacritics, false);
    return TLIdentityNormalize(latin);
}

static double TLIdentitySimilarity(NSString *left, NSString *right) {
    NSString *a = TLIdentityNormalize(left);
    NSString *b = TLIdentityNormalize(right);
    if (a.length == 0 || b.length == 0) return 0.0;
    if ([a isEqualToString:b]) return 1.0;
    if ([a containsString:b] || [b containsString:a]) {
        return (double)MIN(a.length, b.length) / (double)MAX(a.length, b.length);
    }
    NSString *latinA = TLIdentityLatin(left);
    NSString *latinB = TLIdentityLatin(right);
    NSUInteger n = latinA.length;
    NSUInteger m = latinB.length;
    if (n == 0 || m == 0) return 0.0;
    unichar *ac = malloc(sizeof(unichar) * n);
    unichar *bc = malloc(sizeof(unichar) * m);
    NSUInteger *previous = malloc(sizeof(NSUInteger) * (m + 1));
    NSUInteger *current = malloc(sizeof(NSUInteger) * (m + 1));
    if (!ac || !bc || !previous || !current) {
        free(ac); free(bc); free(previous); free(current);
        return 0.0;
    }
    [latinA getCharacters:ac range:NSMakeRange(0, n)];
    [latinB getCharacters:bc range:NSMakeRange(0, m)];
    for (NSUInteger j = 0; j <= m; j++) previous[j] = j;
    for (NSUInteger i = 0; i < n; i++) {
        current[0] = i + 1;
        for (NSUInteger j = 0; j < m; j++) {
            NSUInteger substitution = previous[j] + (ac[i] == bc[j] ? 0 : 1);
            current[j + 1] = MIN(current[j] + 1,
                                 MIN(previous[j + 1] + 1, substitution));
        }
        NSUInteger *swap = previous; previous = current; current = swap;
    }
    NSUInteger distance = previous[m];
    free(ac); free(bc); free(previous); free(current);
    return 1.0 - (double)distance / (double)MAX(n, m);
}

static NSSet<NSString *> *TLIdentityVersionTags(NSString *title) {
    NSString *value = [[title precomposedStringWithCompatibilityMapping] lowercaseString];
    NSMutableSet<NSString *> *tags = [NSMutableSet set];
    NSArray<NSArray<NSString *> *> *patterns = @[
        @[@"live", @"\\blive\\b|现场|ライヴ|ライブ"],
        @[@"instrumental", @"instrumental|伴奏|纯音乐|純音楽|off\\s*vocal"],
        @[@"remix", @"remix|リミックス"],
        @[@"acoustic", @"acoustic|アコースティック"],
        @[@"karaoke", @"karaoke|カラオケ"],
    ];
    for (NSArray<NSString *> *entry in patterns) {
        NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:entry[1]
                                                                                options:NSRegularExpressionCaseInsensitive
                                                                                  error:NULL];
        if ([regex firstMatchInString:value options:0 range:NSMakeRange(0, value.length)]) {
            [tags addObject:entry[0]];
        }
    }
    return tags;
}

static NSString *TLIdentityCacheKey(NSString *artist, NSString *title,
                                    NSString *album, double duration) {
    long long bucket = duration > 0 ? (long long)floor(duration / 2.0) : 0;
    return [NSString stringWithFormat:@"%@|%@|%@|%lld",
            TLIdentityNormalize(artist), TLIdentityNormalize(title),
            TLIdentityNormalize(album), bucket];
}

static NSDictionary *TLIdentitySearch(NSString *artist, NSString *title,
                                      NSString *album, double duration,
                                      NSTimeInterval timeout, NSString *country,
                                      BOOL strictCatalog, BOOL searchAlbum) {
    if (NSThread.isMainThread || artist.length == 0 || title.length == 0 || duration <= 0 ||
        timeout <= 0) return nil;

    static NSCharacterSet *queryAllowed;
    static dispatch_once_t queryOnce;
    dispatch_once(&queryOnce, ^{
        queryAllowed = [NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    });
    NSString *term = [[NSString stringWithFormat:@"%@ %@", title,
                      searchAlbum ? album : artist]
        stringByAddingPercentEncodingWithAllowedCharacters:queryAllowed];
    if (term.length == 0) return nil;
    NSString *urlString = [NSString stringWithFormat:
        @"https://itunes.apple.com/search?term=%@&media=music&entity=song&limit=20&country=%@&lang=ja_jp",
        term, country];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) return nil;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    request.timeoutInterval = timeout;
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    NSURLSession *session = TLIdentitySharedSession();
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSData *responseData = nil;
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
                                            completionHandler:^(NSData *data,
                                                                NSURLResponse *response,
                                                                NSError *error) {
        if (!error && [response isKindOfClass:NSHTTPURLResponse.class] &&
            [(NSHTTPURLResponse *)response statusCode] >= 200 &&
            [(NSHTTPURLResponse *)response statusCode] < 300) {
            responseData = data;
        }
        dispatch_semaphore_signal(semaphore);
    }];
    [task resume];
    long long waitNanos = (long long)((timeout + 0.15) * NSEC_PER_SEC);
    if (dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, waitNanos)) != 0) {
        [task cancel];
        return nil;
    }

    NSDictionary *root = responseData.length > 0
        ? [NSJSONSerialization JSONObjectWithData:responseData options:0 error:NULL] : nil;
    NSArray *results = [root isKindOfClass:NSDictionary.class] ? root[@"results"] : nil;
    if (![results isKindOfClass:NSArray.class]) return nil;

    NSMutableDictionary<NSString *, NSDictionary *> *bestByIdentity = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *scoreByIdentity = [NSMutableDictionary dictionary];
    NSSet *inputVersions = TLIdentityVersionTags(title);
    NSUInteger index = 0;
    for (NSDictionary *item in results) {
        if (![item isKindOfClass:NSDictionary.class] ||
            ![item[@"kind"] isEqual:@"song"]) {
            index++;
            continue;
        }
        NSString *candidateTitle = [item[@"trackName"] isKindOfClass:NSString.class]
            ? item[@"trackName"] : @"";
        NSString *candidateArtist = [item[@"artistName"] isKindOfClass:NSString.class]
            ? item[@"artistName"] : @"";
        NSString *candidateAlbum = [item[@"collectionName"] isKindOfClass:NSString.class]
            ? item[@"collectionName"] : @"";
        long long candidateDuration = [item[@"trackTimeMillis"] longLongValue];
        long long expectedDuration = llround(duration * 1000.0);
        long long delta = llabs(expectedDuration - candidateDuration);
        if (candidateTitle.length == 0 || candidateArtist.length == 0 ||
            candidateDuration <= 0 || delta > 15000 ||
            ![TLIdentityVersionTags(candidateTitle) isSubsetOfSet:inputVersions]) {
            index++;
            continue;
        }
        BOOL albumIsIndependent = !TLIdentityAlbumIsTitleWrapper(album, title);
        if (strictCatalog &&
            (delta > 3000 ||
             ![TLIdentityNormalize(title) isEqual:TLIdentityNormalize(candidateTitle)] ||
             ![TLIdentityVersionTags(candidateTitle) isEqualToSet:inputVersions] ||
             (![TLIdentityNormalize(artist) isEqual:TLIdentityNormalize(candidateArtist)] &&
              !(albumIsIndependent &&
                [TLIdentityNormalize(album) isEqual:TLIdentityNormalize(candidateAlbum)])))) {
            index++;
            continue;
        }
        int durationPoints = delta <= 3000 ? 40 : (delta <= 8000 ? 32 : 20);
        int titlePoints = (int)(TLIdentitySimilarity(title, candidateTitle) * 35.0);
        int artistPoints = (int)(TLIdentitySimilarity(artist, candidateArtist) * 20.0);
        int albumPoints = albumIsIndependent
            ? (int)(TLIdentitySimilarity(album, candidateAlbum) * 20.0) : 0;
        if (!strictCatalog && artistPoints < 4 && albumPoints < 15) {
            index++;
            continue;
        }
        int rankPoints = (int)MAX(0, 10 - (long long)index);
        int score = durationPoints + titlePoints + artistPoints + albumPoints + rankPoints;
        NSString *identityKey = [NSString stringWithFormat:@"%@|%@",
                                 TLIdentityNormalize(candidateTitle),
                                 TLIdentityNormalize(candidateArtist)];
        if (score > scoreByIdentity[identityKey].intValue) {
            bestByIdentity[identityKey] = @{
                @"title": candidateTitle,
                @"artist": candidateArtist,
                @"album": candidateAlbum,
                @"durationMs": @(candidateDuration),
                @"appleMusicID": item[@"trackId"] ?: @0,
                @"score": @(score),
                @"storefront": country,
            };
            scoreByIdentity[identityKey] = @(score);
        }
        index++;
    }

    NSArray<NSDictionary *> *ranked = [bestByIdentity.allValues sortedArrayUsingComparator:
        ^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
        return [right[@"score"] compare:left[@"score"]];
    }];
    NSDictionary *best = ranked.firstObject;
    // Different artists/recordings passing the same constraints remain
    // ambiguous. Search rank is not evidence that one is the playing song.
    if (strictCatalog && ranked.count > 1) return nil;
    NSInteger score = [best[@"score"] integerValue];
    NSInteger secondScore = ranked.count > 1 ? [ranked[1][@"score"] integerValue] : NSIntegerMin;
    if (!best || score < 50 ||
        (score < 75 && secondScore != NSIntegerMin && score - secondScore < 5)) return nil;
    return best;
}

static NSDictionary *TLIdentityLookupAppleMusicID(NSString *appleMusicID,
                                                   NSTimeInterval timeout) {
    if (NSThread.isMainThread || appleMusicID.length == 0 || timeout <= 0) return nil;
    NSCharacterSet *digits = NSCharacterSet.decimalDigitCharacterSet;
    if ([appleMusicID rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) {
        return nil;
    }

    NSArray<NSString *> *storefronts = @[@"jp", @"cn", @"us", @"kr"];
    NSURLSession *session = TLIdentitySharedSession();
    NSTimeInterval requestTimeout = MAX(0.5, timeout);
    NSLock *stateLock = [[NSLock alloc] init];
    NSMutableDictionary<NSNumber *, NSDictionary *> *resultsByIndex = [NSMutableDictionary dictionary];
    NSMutableIndexSet *finishedIndices = [NSMutableIndexSet indexSet];
    NSMutableArray<NSURLSessionDataTask *> *tasks = [NSMutableArray arrayWithCapacity:storefronts.count];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL signaled = NO;

    for (NSUInteger i = 0; i < storefronts.count; i++) {
        NSString *storefront = storefronts[i];
        NSString *urlString = [NSString stringWithFormat:
            @"https://itunes.apple.com/lookup?id=%@&entity=song&country=%@",
            appleMusicID, storefront];
        NSURL *url = [NSURL URLWithString:urlString];
        if (!url) {
            [stateLock lock];
            [finishedIndices addIndex:i];
            [stateLock unlock];
            continue;
        }
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.HTTPMethod = @"GET";
        request.timeoutInterval = requestTimeout;
        [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        NSURLSessionDataTask *task = [session dataTaskWithRequest:request
                                                completionHandler:^(NSData *data,
                                                                    NSURLResponse *response,
                                                                    NSError *error) {
            NSDictionary *parsed = nil;
            if (!error && [response isKindOfClass:NSHTTPURLResponse.class] &&
                [(NSHTTPURLResponse *)response statusCode] >= 200 &&
                [(NSHTTPURLResponse *)response statusCode] < 300 &&
                data.length > 0) {
                NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
                NSArray *results = [root isKindOfClass:NSDictionary.class] ? root[@"results"] : nil;
                NSDictionary *item = [results isKindOfClass:NSArray.class] ? results.firstObject : nil;
                if ([item isKindOfClass:NSDictionary.class] &&
                    [item[@"kind"] isEqual:@"song"] &&
                    [item[@"trackName"] length] > 0 &&
                    [item[@"artistName"] length] > 0) {
                    parsed = @{
                        @"title": item[@"trackName"],
                        @"artist": item[@"artistName"],
                        @"album": item[@"collectionName"] ?: @"",
                        @"durationMs": item[@"trackTimeMillis"] ?: @0,
                        @"appleMusicID": item[@"trackId"] ?: appleMusicID,
                        @"storefront": storefront,
                        @"score": @100,
                    };
                }
            }
            BOOL shouldSignal = NO;
            [stateLock lock];
            [finishedIndices addIndex:i];
            if (parsed) {
                resultsByIndex[@(i)] = parsed;
            }
            if (!signaled) {
                BOOL allHigherDoneWithWinner = NO;
                for (NSUInteger idx = 0; idx < storefronts.count; idx++) {
                    if (resultsByIndex[@(idx)]) {
                        allHigherDoneWithWinner = YES;
                        break;
                    }
                    if (![finishedIndices containsIndex:idx]) {
                        break;
                    }
                }
                if (allHigherDoneWithWinner || finishedIndices.count >= storefronts.count) {
                    signaled = YES;
                    shouldSignal = YES;
                }
            }
            [stateLock unlock];
            if (shouldSignal) {
                dispatch_semaphore_signal(done);
            }
        }];
        [tasks addObject:task];
    }

    if (tasks.count == 0) return nil;
    for (NSURLSessionDataTask *task in tasks) {
        [task resume];
    }

    long long waitNanos = (long long)((timeout + 0.1) * NSEC_PER_SEC);
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, waitNanos));

    for (NSURLSessionDataTask *task in tasks) {
        [task cancel];
    }

    NSDictionary *winner = nil;
    [stateLock lock];
    for (NSUInteger idx = 0; idx < storefronts.count; idx++) {
        if (resultsByIndex[@(idx)]) {
            winner = resultsByIndex[@(idx)];
            break;
        }
    }
    [stateLock unlock];
    return winner;
}

@implementation TLTrackIdentityResolver

+ (NSDictionary<NSString *,id> *)identityForAppleMusicID:(NSString *)appleMusicID
                                                  timeout:(NSTimeInterval)timeout {
    TLIdentityEnsureCache();
    NSString *key = [NSString stringWithFormat:@"apple-id|%@", appleMusicID ?: @""];
    dispatch_semaphore_t waiter = nil;
    [TLIdentityLock lock];
    NSDictionary *cached = TLIdentityCache[key];
    if (!cached && appleMusicID.length > 0 && !NSThread.isMainThread && timeout > 0) {
        NSMutableArray<dispatch_semaphore_t> *waiters = TLIdentityInFlight[key];
        if (waiters) {
            waiter = dispatch_semaphore_create(0);
            [waiters addObject:waiter];
        } else {
            TLIdentityInFlight[key] = [NSMutableArray array];
        }
    }
    [TLIdentityLock unlock];
    if (cached) return cached;
    if (waiter) {
        long long waitNanos = (long long)((timeout + 0.15) * NSEC_PER_SEC);
        dispatch_semaphore_wait(waiter, dispatch_time(DISPATCH_TIME_NOW, waitNanos));
        [TLIdentityLock lock];
        NSDictionary *joined = TLIdentityCache[key];
        [TLIdentityLock unlock];
        return joined;
    }

    NSDictionary *identity = TLIdentityLookupAppleMusicID(appleMusicID, timeout);
    NSArray<dispatch_semaphore_t> *waitersToSignal = nil;
    [TLIdentityLock lock];
    if (identity) {
        if (TLIdentityCache.count >= 256) [TLIdentityCache removeAllObjects];
        TLIdentityCache[key] = identity;
    }
    waitersToSignal = [TLIdentityInFlight[key] copy];
    [TLIdentityInFlight removeObjectForKey:key];
    [TLIdentityLock unlock];
    for (dispatch_semaphore_t sem in waitersToSignal) {
        dispatch_semaphore_signal(sem);
    }
    return identity;
}

+ (NSDictionary<NSString *,id> *)identityForArtist:(NSString *)artist
                                             title:(NSString *)title
                                             album:(NSString *)album
                                          duration:(double)duration
                                           timeout:(NSTimeInterval)timeout {
    TLIdentityEnsureCache();
    NSString *safeArtist = artist ?: @"";
    NSString *safeTitle = title ?: @"";
    NSString *safeAlbum = album ?: @"";
    NSString *key = TLIdentityCacheKey(safeArtist, safeTitle, safeAlbum, duration);
    [TLIdentityLock lock];
    NSDictionary *cached = TLIdentityCache[key];
    [TLIdentityLock unlock];
    if (cached) return cached;

    NSDictionary *identity = TLIdentitySearch(safeArtist, safeTitle, safeAlbum,
                                               duration, timeout, @"jp", NO, NO);
    if (!identity) return nil;
    [TLIdentityLock lock];
    if (TLIdentityCache.count >= 256) [TLIdentityCache removeAllObjects];
    TLIdentityCache[key] = identity;
    [TLIdentityLock unlock];
    return identity;
}

+ (NSDictionary<NSString *,id> *)catalogIdentityForArtist:(NSString *)artist
                                                   title:(NSString *)title
                                                   album:(NSString *)album
                                                duration:(double)duration
                                                 timeout:(NSTimeInterval)timeout {
    if (NSThread.isMainThread || title.length == 0 || artist.length == 0 ||
        duration <= 0 || timeout <= 0) return nil;
    TLIdentityEnsureCache();
    NSString *key = [@"strict-catalog|" stringByAppendingString:
        TLIdentityCacheKey(artist, title, album ?: @"", duration)];
    [TLIdentityLock lock];
    NSDictionary *cached = TLIdentityCache[key];
    [TLIdentityLock unlock];
    if (cached) return cached;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    NSDictionary *identity = nil;
    NSArray *plans = @[@[@"us", @NO], @[@"jp", @NO], @[@"us", @YES]];
    for (NSUInteger i = 0; i < plans.count; i++) {
        BOOL searchAlbum = [plans[i][1] boolValue];
        if (searchAlbum && album.length == 0) continue;
        NSTimeInterval remaining = deadline.timeIntervalSinceNow;
        if (remaining < 0.2) break;
        identity = TLIdentitySearch(artist, title, album ?: @"", duration,
                                    remaining / (plans.count - i),
                                    plans[i][0], YES, searchAlbum);
        if (identity) break;
    }
    if (!identity) return nil;
    [TLIdentityLock lock];
    if (TLIdentityCache.count >= 256) [TLIdentityCache removeAllObjects];
    TLIdentityCache[key] = identity;
    [TLIdentityLock unlock];
    return identity;
}

@end
