#import "TLAlbumResolver.h"

#import "TLConstants.h"
#import "TLQQSession.h"

#import <CommonCrypto/CommonDigest.h>

#include <math.h>

static const NSTimeInterval kTLAlbumResolveTimeout = 8.0;
static NSString * const kTLAlbumResolverVersion = @"1";

static NSMutableDictionary<NSString *, NSDictionary *> *TLAlbumResults;
static NSMutableDictionary<NSString *, NSDictionary *> *TLAlbumSongResults;
static NSMutableSet<NSString *> *TLAlbumInFlight;
static NSMutableSet<NSString *> *TLAlbumNegative;
static NSLock *TLAlbumLock;
static dispatch_queue_t TLAlbumQueue;

static NSString *TLARString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

static long long TLARLongLong(id value) {
    return [value respondsToSelector:@selector(longLongValue)] ? [value longLongValue] : 0;
}

static NSString *TLARNormalize(NSString *value) {
    NSString *s = [[value precomposedStringWithCanonicalMapping] lowercaseString];
    NSMutableString *out = [NSMutableString string];
    NSCharacterSet *allowed = [NSCharacterSet alphanumericCharacterSet];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if ([allowed characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

static NSString *TLARLatinNormalize(NSString *value) {
    NSString *latin = [value stringByApplyingTransform:NSStringTransformToLatin
                                                reverse:NO];
    return TLARNormalize(latin ?: value);
}

static BOOL TLARArtistStrong(NSString *wanted, NSString *candidate) {
    NSString *left = TLARLatinNormalize(wanted);
    NSString *right = TLARLatinNormalize(candidate);
    return left.length > 0 && right.length > 0 &&
        ([left isEqualToString:right] || [left containsString:right] ||
         [right containsString:left]);
}

static NSString *TLARSHA1(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSString *TLARKey(NSString *artist, NSString *album,
                         NSArray<NSDictionary *> *tracks) {
    if (tracks.count < 2) {
        return nil;
    }
    NSMutableString *fingerprint = [NSMutableString stringWithFormat:@"%@|%@|%lu|",
                                     TLARNormalize(artist), TLARNormalize(album),
                                     (unsigned long)tracks.count];
    for (NSDictionary *track in tracks) {
        [fingerprint appendFormat:@"%.1f,", [track[@"duration"] doubleValue]];
    }
    return TLARSHA1([NSString stringWithFormat:@"%@|%@",
                     kTLAlbumResolverVersion, fingerprint]);
}

static NSString *TLARSongKey(NSString *artist, NSString *title, double duration) {
    long long bucket = duration > 0 ? (long long)floor(duration / 5.0) : 0;
    return [NSString stringWithFormat:@"%@|%@|%lld",
            TLARNormalize(artist), TLARNormalize(title), bucket];
}

static NSString *TLARCachePath(NSString *key) {
    NSString *base = TLTranslationCacheDirectory();
    if (base.length == 0 || key.length == 0) return nil;
    NSString *directory = [base stringByAppendingPathComponent:@"albums"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return [directory stringByAppendingPathComponent:
            [key stringByAppendingPathExtension:@"json"]];
}

static NSDictionary *TLARLoad(NSString *key) {
    NSString *path = TLARCachePath(key);
    NSDictionary *root = path.length > 0
        ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    if (![root isKindOfClass:[NSDictionary class]] ||
        ![root[@"version"] isEqualToString:kTLAlbumResolverVersion] ||
        ![root[@"result"] isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    return root[@"result"];
}

static void TLARStore(NSString *key, NSDictionary *result) {
    NSString *path = TLARCachePath(key);
    if (path.length == 0 || result.count == 0) return;
    NSDictionary *root = @{@"version": kTLAlbumResolverVersion, @"result": result};
    [root writeToFile:path atomically:YES];
}

static NSURLSession *TLARSession(void) {
    static NSURLSession *session;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 3.0;
        configuration.timeoutIntervalForResource = kTLAlbumResolveTimeout;
        configuration.HTTPMaximumConnectionsPerHost = 2;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

static NSString *TLARURLEncode(NSString *value) {
    return [value stringByAddingPercentEncodingWithAllowedCharacters:
            [NSCharacterSet URLQueryAllowedCharacterSet]] ?: @"";
}

static NSData *TLARHTTP(NSURLRequest *request, NSDate *deadline) {
    NSTimeInterval remaining = [deadline timeIntervalSinceNow];
    if (remaining <= 0) {
        return nil;
    }
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSData *data = nil;
    NSURLSessionDataTask *task =
        [TLARSession() dataTaskWithRequest:request
                         completionHandler:^(NSData *body, NSURLResponse *response,
                                             NSError *error) {
        if (!error && [response isKindOfClass:[NSHTTPURLResponse class]] &&
            [(NSHTTPURLResponse *)response statusCode] >= 200 &&
            [(NSHTTPURLResponse *)response statusCode] < 300) {
            data = body;
        }
        dispatch_semaphore_signal(semaphore);
    }];
    [task resume];
    dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW,
                                                      (int64_t)(remaining * NSEC_PER_SEC)));
    if (task.state == NSURLSessionTaskStateRunning) {
        [task cancel];
    }
    return data;
}

static id TLARJSON(NSData *data) {
    return data.length > 0
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

static NSData *TLARGET(NSString *url, NSString *referer, NSDate *deadline) {
    NSURL *URL = [NSURL URLWithString:url];
    if (!URL) {
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"GET";
    [request setValue:referer forHTTPHeaderField:@"Referer"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    return TLARHTTP(request, deadline);
}

static NSArray<NSDictionary *> *TLARNetEaseArtistSearch(NSString *artist,
                                                          NSDate *deadline) {
    NSString *url = [NSString stringWithFormat:
        @"https://music.163.com/api/search/get/?s=%@&type=1&limit=8",
        TLARURLEncode(artist)];
    NSDictionary *root = TLARJSON(TLARGET(url, @"https://music.163.com/", deadline));
    NSArray *songs = [root isKindOfClass:[NSDictionary class]]
        ? [root[@"result"] isKindOfClass:[NSDictionary class]] ? root[@"result"][@"songs"] : nil
        : nil;
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) continue;
        for (NSDictionary *entry in song[@"ar"]) {
            long long identifier = TLARLongLong(entry[@"id"]);
            NSString *name = TLARString(entry[@"name"]);
            if (identifier > 0 && TLARArtistStrong(artist, name)) {
                [result addObject:@{@"id": @(identifier),
                                    @"name": name}];
            }
        }
    }
    return result;
}

static NSArray<NSDictionary *> *TLARNetEaseAlbums(long long artistID,
                                                    NSDate *deadline) {
    NSString *url = [NSString stringWithFormat:
        @"https://music.163.com/api/artist/albums/%lld?limit=100", artistID];
    NSDictionary *root = TLARJSON(TLARGET(url, @"https://music.163.com/", deadline));
    NSArray *albums = [root isKindOfClass:[NSDictionary class]] ? root[@"hotAlbums"] : nil;
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *album in albums) {
        long long identifier = TLARLongLong(album[@"id"]);
        if (identifier > 0) {
            [result addObject:@{@"id": @(identifier),
                                @"name": TLARString(album[@"name"]),
                                @"size": @(TLARLongLong(album[@"size"]))}];
        }
    }
    return result;
}

static NSArray<NSDictionary *> *TLARNetEaseTracks(long long albumID,
                                                    NSDate *deadline) {
    NSString *url = [NSString stringWithFormat:
        @"https://music.163.com/api/v1/album/%lld", albumID];
    NSDictionary *root = TLARJSON(TLARGET(url, @"https://music.163.com/", deadline));
    NSArray *songs = [root isKindOfClass:[NSDictionary class]] ? root[@"songs"] : nil;
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) continue;
        NSMutableArray *artists = [NSMutableArray array];
        for (NSDictionary *entry in song[@"ar"]) {
            NSString *name = TLARString(entry[@"name"]);
            if (name.length > 0) [artists addObject:name];
        }
        [result addObject:@{@"id": @(TLARLongLong(song[@"id"])),
                            @"title": TLARString(song[@"name"]),
                            @"artist": [artists componentsJoinedByString:@"/"],
                            @"duration": @([song[@"dt"] doubleValue] / 1000.0)}];
    }
    return result;
}

static NSArray<NSDictionary *> *TLARQQAlbumSearch(NSString *query, NSDate *deadline) {
    NSArray *songs = nil;
    NSString *cookie = TLQQSessionCookieHeader();
    if (cookie.length > 0) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        NSMutableURLRequest *request = remaining > 0.2
            ? TLQQSessionDesktopSearchRequest(query, 10, cookie, remaining) : nil;
        id root = request ? TLARJSON(TLARHTTP(request, deadline)) : nil;
        songs = TLQQSessionDesktopSearchSongsFromJSON(root, NULL, NULL);
    } else {
        NSString *url = [NSString stringWithFormat:
            @"https://c.y.qq.com/soso/fcgi-bin/client_search_cp?format=json&p=1&n=10&w=%@",
            TLARURLEncode(query)];
        NSDictionary *root = TLARJSON(TLARGET(url, @"https://y.qq.com/", deadline));
        NSDictionary *data = [root isKindOfClass:[NSDictionary class]] ? root[@"data"] : nil;
        songs = [data isKindOfClass:[NSDictionary class]] ? data[@"song"][@"list"] : nil;
    }
    NSMutableArray *result = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *song in songs) {
        if (![song isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *albumDict = [song[@"album"] isKindOfClass:[NSDictionary class]] ? song[@"album"] : nil;
        NSString *mid = TLARString(albumDict[@"mid"]);
        if (mid.length == 0) mid = TLARString(song[@"albummid"]);
        NSString *name = TLARString(albumDict[@"name"]);
        if (name.length == 0) name = TLARString(song[@"albumname"]);
        if (mid.length == 0 || [seen containsObject:mid]) continue;
        [seen addObject:mid];
        [result addObject:@{@"id": mid, @"name": name}];
    }
    return result;
}

static NSArray<NSDictionary *> *TLARQQTracks(NSString *albumMid, NSDate *deadline) {
    NSString *url = [NSString stringWithFormat:
        @"https://c.y.qq.com/v8/fcg-bin/fcg_v8_album_info_cp.fcg?albummid=%@&format=json&inCharset=utf8&outCharset=utf-8",
        TLARURLEncode(albumMid)];
    NSDictionary *root = TLARJSON(TLARGET(url, @"https://y.qq.com/", deadline));
    NSDictionary *data = [root isKindOfClass:[NSDictionary class]] ? root[@"data"] : nil;
    NSArray *songs = [data isKindOfClass:[NSDictionary class]] ? data[@"list"] : nil;
    NSMutableArray *result = [NSMutableArray array];
    for (NSDictionary *song in songs) {
        NSString *mid = TLARString(song[@"songmid"]);
        if (mid.length == 0) continue;
        NSMutableArray *artists = [NSMutableArray array];
        for (NSDictionary *entry in song[@"singer"]) {
            NSString *name = TLARString(entry[@"name"]);
            if (name.length > 0) [artists addObject:name];
        }
        [result addObject:@{@"id": mid,
                            @"title": TLARString(song[@"songname"]),
                            @"artist": [artists componentsJoinedByString:@"/"],
                            @"duration": @([song[@"interval"] doubleValue])}];
    }
    return result;
}

static double TLARScore(NSArray<NSDictionary *> *apple,
                        NSArray<NSDictionary *> *provider) {
    if (apple.count < 3 ||
        llabs((long long)apple.count - (long long)provider.count) > 1) {
        return 0;
    }
    NSUInteger count = MIN(apple.count, provider.count);
    NSUInteger good = 0;
    for (NSUInteger i = 0; i < count; i++) {
        double appleDuration = [apple[i][@"duration"] doubleValue];
        double providerDuration = [provider[i][@"duration"] doubleValue];
        if (appleDuration > 0 && providerDuration > 0 &&
            fabs(appleDuration - providerDuration) <= 6.0) {
            good++;
        }
    }
    return (double)good / (double)count;
}

static NSDictionary *TLARChoice(NSArray<NSDictionary *> *apple,
                                NSArray<NSDictionary *> *provider,
                                NSInteger index, NSString *albumName,
                                double score) {
    if (score < 0.8 || index < 0 || index >= (NSInteger)provider.count) {
        return nil;
    }
    double delta = fabs([apple[index][@"duration"] doubleValue] -
                        [provider[index][@"duration"] doubleValue]);
    if (delta > 6.0) {
        return nil;
    }
    NSMutableDictionary *choice = [provider[index] mutableCopy];
    choice[@"album"] = albumName ?: @"";
    choice[@"score"] = @(score);
    choice[@"delta"] = @(delta);
    return choice;
}

static NSDictionary *TLARChoiceWithTracks(NSDictionary *choice,
                                          NSArray<NSDictionary *> *providerTracks) {
    if (!choice || providerTracks.count == 0) return choice;
    NSMutableDictionary *expanded = [choice mutableCopy];
    expanded[@"_allTracks"] = providerTracks;
    return expanded;
}

static NSDictionary *TLARResolve(NSString *artist, NSString *album,
                                  NSArray<NSDictionary *> *tracks,
                                  NSInteger index) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:kTLAlbumResolveTimeout];
    NSDictionary *netease = nil;
    for (NSDictionary *artistEntry in TLARNetEaseArtistSearch(artist, deadline)) {
        for (NSDictionary *albumEntry in TLARNetEaseAlbums(
                 TLARLongLong(artistEntry[@"id"]), deadline)) {
            if ([deadline timeIntervalSinceNow] <= 0) break;
            long long albumID = TLARLongLong(albumEntry[@"id"]);
            long long size = TLARLongLong(albumEntry[@"size"]);
            if (size > 0 && llabs(size - (long long)tracks.count) > 1) continue;
            NSArray *providerTracks = TLARNetEaseTracks(albumID, deadline);
            NSDictionary *choice = TLARChoice(tracks, providerTracks, index,
                                              albumEntry[@"name"],
                                              TLARScore(tracks, providerTracks));
            if (choice && (!netease ||
                           [choice[@"score"] doubleValue] >
                           [netease[@"score"] doubleValue])) {
                netease = TLARChoiceWithTracks(choice, providerTracks);
            }
        }
        if (netease) break;
    }

    NSDictionary *qq = nil;
    NSString *query = [NSString stringWithFormat:@"%@ %@", netease[@"album"] ?: album ?: @"",
                       artist ?: @""];
    for (NSDictionary *albumEntry in TLARQQAlbumSearch(query, deadline)) {
        if ([deadline timeIntervalSinceNow] <= 0) break;
        NSArray *providerTracks = TLARQQTracks(TLARString(albumEntry[@"id"]), deadline);
        NSDictionary *choice = TLARChoice(tracks, providerTracks, index,
                                          albumEntry[@"name"],
                                          TLARScore(tracks, providerTracks));
        if (choice && (!qq ||
                       [choice[@"score"] doubleValue] >
                       [qq[@"score"] doubleValue])) {
            qq = TLARChoiceWithTracks(choice, providerTracks);
        }
    }

    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if (netease) result[@"netease"] = netease;
    if (qq) result[@"qq"] = qq;
    return result.count > 0 ? result : nil;
}

static void TLARIndexResult(NSDictionary *result, NSString *artist,
                            NSArray<NSDictionary *> *appleTracks) {
    for (NSString *provider in @[@"netease", @"qq"]) {
        NSDictionary *providerResult = result[provider];
        NSArray *providerTracks = providerResult[@"_allTracks"];
        if (![providerTracks isKindOfClass:[NSArray class]]) continue;
        NSUInteger count = MIN(appleTracks.count, providerTracks.count);
        for (NSUInteger i = 0; i < count; i++) {
            NSString *title = TLARString(appleTracks[i][@"title"]);
            NSString *songKey = TLARSongKey(
                artist, title, [appleTracks[i][@"duration"] doubleValue]);
            if (songKey.length == 0) continue;
            NSDictionary *providerTrack = providerTracks[i];
            NSMutableDictionary *track = [providerTrack mutableCopy];
            track[@"album"] = providerResult[@"album"] ?: @"";
            track[@"score"] = providerResult[@"score"] ?: @0;
            track[@"delta"] = @(
                fabs([appleTracks[i][@"duration"] doubleValue] -
                     [providerTrack[@"duration"] doubleValue]));
            NSMutableDictionary *songResult = [TLAlbumSongResults[songKey] mutableCopy]
                ?: [NSMutableDictionary dictionary];
            songResult[provider] = track;
            TLAlbumSongResults[songKey] = songResult;
        }
    }
}

static void TLAREnsure(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLAlbumResults = [NSMutableDictionary dictionary];
        TLAlbumSongResults = [NSMutableDictionary dictionary];
        TLAlbumInFlight = [NSMutableSet set];
        TLAlbumNegative = [NSMutableSet set];
        TLAlbumLock = [[NSLock alloc] init];
        TLAlbumQueue = dispatch_queue_create("com.goddancing.translyric.album",
                                              DISPATCH_QUEUE_CONCURRENT);
    });
}

@implementation TLAlbumResolver

+ (void)submitArtist:(NSString *)artist album:(NSString *)album
              tracks:(NSArray<NSDictionary *> *)tracks index:(NSInteger)index {
    TLAREnsure();
    NSString *key = TLARKey(artist, album, tracks);
    if (key.length == 0 || artist.length == 0 ||
        index < 0 || index >= (NSInteger)tracks.count) {
        return;
    }
    NSDictionary *diskResult = TLARLoad(key);
    [TLAlbumLock lock];
    if (diskResult && !TLAlbumResults[key]) {
        TLAlbumResults[key] = diskResult;
        TLARIndexResult(diskResult, artist, tracks);
        TLMatchTrace(@"album.resolve.cache key=%@", key);
    }
    BOOL known = TLAlbumResults[key] != nil || [TLAlbumNegative containsObject:key];
    BOOL running = [TLAlbumInFlight containsObject:key];
    if (!known && !running) {
        [TLAlbumInFlight addObject:key];
    }
    [TLAlbumLock unlock];
    if (known || running) return;

    TLMatchTrace(@"album.resolve.begin key=%@ album=«%@» tracks=%lu",
                 key, album ?: @"", (unsigned long)tracks.count);
    NSArray *copiedTracks = [tracks copy];
    dispatch_async(TLAlbumQueue, ^{
        NSDate *started = [NSDate date];
        NSDictionary *result = TLARResolve(artist, album, copiedTracks, index);
        if (result) {
            TLARStore(key, result);
        }
        [TLAlbumLock lock];
        if (result) {
            TLAlbumResults[key] = result;
            TLARIndexResult(result, artist, copiedTracks);
        } else {
            [TLAlbumNegative addObject:key];
        }
        [TLAlbumInFlight removeObject:key];
        [TLAlbumLock unlock];
        TLMatchTrace(@"album.resolve.end key=%@ ms=%.0f hit=%d providers=%lu",
                     key, -[started timeIntervalSinceNow] * 1000.0,
                     result != nil, (unsigned long)result.count);
    });
}

+ (TLAlbumTrack *)completedTrackForArtist:(NSString *)artist album:(NSString *)album
                                   tracks:(NSArray<NSDictionary *> *)tracks index:(NSInteger)index
                                provider:(NSString *)provider {
    TLAREnsure();
    NSString *key = TLARKey(artist, album, tracks);
    if (key.length == 0 || provider.length == 0 ||
        index < 0 || index >= (NSInteger)tracks.count) {
        return nil;
    }
    [TLAlbumLock lock];
    NSDictionary *result = TLAlbumResults[key];
    NSDictionary *track = result[provider];
    [TLAlbumLock unlock];
    return [track copy];
}

+ (TLAlbumTrack *)completedTrackForArtist:(NSString *)artist title:(NSString *)title
                                duration:(double)duration provider:(NSString *)provider {
    TLAREnsure();
    NSString *key = TLARSongKey(artist, title, duration);
    if (key.length == 0 || provider.length == 0) return nil;
    [TLAlbumLock lock];
    NSDictionary *result = TLAlbumSongResults[key];
    NSDictionary *track = result[provider];
    [TLAlbumLock unlock];
    return [track copy];
}

@end
