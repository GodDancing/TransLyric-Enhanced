#import <Foundation/Foundation.h>
#import <objc/runtime.h>
// Include implementations to exercise the actual ranking and cache paths,
// while intercepting all HTTP requests with deterministic provider responses.
#import "../Shared/TLSongCacheManager.m"
#import "../Shared/TLTTMLBuilder.m"
#import "../Shared/TLTranslator.m"

NSString * const TLKeyTTMLSource = @"TTMLSource";
NSString * const TLKeyTranslationSource = @"TranslationSource";
NSString * const TLKeyFastTranslationSearch = @"FastTranslationSearch";
NSString * const TLTrackCacheUpdatedNotification = @"com.goddancing.translyric.cache.updated";
static NSString *TestDirectory;
NSString *TLPreferencesPath(void) { return [TestDirectory stringByAppendingPathComponent:@"prefs.plist"]; }
NSString *TLTranslationCacheDirectory(void) { return TestDirectory; }
BOOL TLPreferenceBool(NSString *key, BOOL fallback) {
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    id val = [prefs isKindOfClass:[NSDictionary class]] ? prefs[key] : nil;
    return [val respondsToSelector:@selector(boolValue)] ? [val boolValue] : fallback;
}
BOOL TLLoggingEnabled(void) { return YES; }
void TLMatchTrace(NSString *format, ...) {}
void TLAppendPreloadLog(NSString *message) {}
NSString *TLAppleLyricsAuthorizationToken(void) { return @"Bearer test-only"; }
NSString *TLAppleLyricsMediaUserToken(void) { return @"test-only"; }
NSString *TLAppleLyricsStorefront(void) { return @"cn"; }
NSDictionary *TLAppleLyricsSessionDiagnostics(void) { return @{}; }
@implementation TLLogStore
+ (instancetype)shared { return nil; }
- (void)appendEvent:(NSString *)event body:(NSString *)body {}
- (void)clear {}
- (NSString *)snapshot { return @""; }
- (NSString *)writeSnapshotToFileWithError:(NSError **)error { return nil; }
@end
static NSMutableDictionary<NSString *, NSDictionary *> *TestIdentityByID;
static NSMutableDictionary<NSString *, NSDictionary *> *TestIdentityByArtist;
@implementation TLTrackIdentityResolver
+ (NSDictionary *)identityForAppleMusicID:(NSString *)identifier timeout:(NSTimeInterval)timeout {
    return identifier.length ? TestIdentityByID[identifier] : nil;
}
+ (NSDictionary *)identityForArtist:(NSString *)artist title:(NSString *)title album:(NSString *)album duration:(double)duration timeout:(NSTimeInterval)timeout {
    if (title.length == 0 && artist.length == 0) return nil;
    NSString *key = [NSString stringWithFormat:@"%@|%@", artist ?: @"", title ?: @""];
    return TestIdentityByArtist[key];
}
+ (NSDictionary *)catalogIdentityForArtist:(NSString *)artist title:(NSString *)title album:(NSString *)album duration:(double)duration timeout:(NSTimeInterval)timeout { return nil; }
@end
@implementation TLAlbumResolver
+ (void)submitArtist:(NSString *)artist album:(NSString *)album tracks:(NSArray *)tracks index:(NSInteger)index {}
+ (NSDictionary *)completedTrackForArtist:(NSString *)artist album:(NSString *)album tracks:(NSArray *)tracks index:(NSInteger)index provider:(NSString *)provider { return nil; }
+ (NSDictionary *)completedTrackForArtist:(NSString *)artist title:(NSString *)title duration:(double)duration provider:(NSString *)provider { return nil; }
@end

static NSString *WordTTML, *LineTTML, *OriginalLRC, *TranslationLRC, *YRC;
static NSUInteger OfficialRequests;
static NSUInteger NoTTMLRequests;
static dispatch_semaphore_t OfficialFinished;
static BOOL WrongTranslationOriginal;
static NSTimeInterval OfficialDelay = 1.2;

@interface PipelineProtocol : NSURLProtocol
@property(atomic) BOOL stopped;
@end
static NSString *TestRequestBodyString(NSURLRequest *request) {
    if (request.HTTPBody.length > 0) {
        return [[NSString alloc] initWithData:request.HTTPBody encoding:NSUTF8StringEncoding] ?: @"";
    }
    NSInputStream *stream = request.HTTPBodyStream;
    if (!stream) {
        return @"";
    }
    [stream open];
    NSMutableData *data = [NSMutableData data];
    uint8_t buffer[1024];
    while ([stream hasBytesAvailable]) {
        NSInteger read = [stream read:buffer maxLength:sizeof(buffer)];
        if (read <= 0) {
            break;
        }
        [data appendBytes:buffer length:(NSUInteger)read];
    }
    [stream close];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

@implementation PipelineProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSURL *url = self.request.URL;
    NSDictionary *reply = @{};
    NSTimeInterval delay = 0.01;
    BOOL official = [url.path hasSuffix:@"/syllable-lyrics"];
    NSString *bodyString = TestRequestBodyString(self.request);
    NSString *rawQuery = [NSString stringWithFormat:@"%@ %@", url.query ?: @"", bodyString ?: @""];
    NSString *queryString = [rawQuery stringByRemovingPercentEncoding] ?: rawQuery;
    if ([url.path containsString:@"/songs/999000111/"] || [queryString containsString:@"NoTTML"]) {
        @synchronized (PipelineProtocol.class) { NoTTMLRequests++; }
        if (official) {
            delay = 0.7;
        }
    } else if (official) {
        @synchronized (PipelineProtocol.class) { OfficialRequests++; }
        reply = @{@"data":@[@{@"attributes":@{@"ttml":WordTTML}}]};
        delay = OfficialDelay;
    } else if ([url.path containsString:@"cloudsearch"] || [url.path containsString:@"search/get"]) {
        if ([queryString containsString:@"Prefetch"]) {
            reply = @{@"result":@{@"songs":@[
                @{@"id":@102, @"name":@"Prefetch Song", @"ar":@[@{@"name":@"Fixture Artist"}], @"dt":@30000}]}};
        } else if ([queryString containsString:@"心臓"] || [queryString containsString:@"だれかの心臓"]) {
            reply = @{@"result":@{@"songs":@[
                @{@"id":@201, @"name":@"だれかの心臓になれたなら (Cover)", @"ar":@[@{@"name":@"MyGO!!!!!"}], @"dt":@234760}]}};
        } else if ([queryString containsString:@"羅永線"]) {
            reply = @{@"result":@{@"songs":@[
                @{@"id":@202, @"name":@"羅永線", @"ar":@[@{@"name":@"MyGO!!!!!"}], @"dt":@233640}]}};
        } else if ([queryString containsString:@"闇に溶けてく"]) {
            reply = @{@"result":@{@"songs":@[
                @{@"id":@203, @"name":@"闇に溶けてく", @"ar":@[@{@"name":@"トゲナシトゲアリ"}], @"dt":@161773}]}};
        } else if ([queryString containsString:@"ETERNAL FLAME"] || [queryString containsString:@"空の箱"]) {
            reply = @{@"result":@{@"songs":@[
                @{@"id":@204, @"name":@"ETERNAL FLAME 〜空の箱〜", @"ar":@[@{@"name":@"ダイヤモンドダスト"}], @"dt":@204640}]}};
        } else if ([queryString containsString:@"Heart"] || [queryString containsString:@"melt into the dark"]) {
            reply = @{@"result":@{@"songs":@[]}};
        } else {
            // First candidate has line timing only; the second has genuine YRC.
            reply = @{@"result":@{@"songs":@[
                @{@"id":@101, @"name":@"Fixture Song", @"ar":@[@{@"name":@"Fixture Artist"}], @"dt":@30000},
                @{@"id":@102, @"name":@"Fixture Song", @"ar":@[@{@"name":@"Fixture Artist"}], @"dt":@30000}]}};
        }
    } else if ([url.path containsString:@"song/lyric"]) {
        BOOL first = [url.query containsString:@"id=101"];
        if ([url.query containsString:@"id=204"]) {
            NSMutableString *lrc = [NSMutableString string], *trans = [NSMutableString string], *yrc = [NSMutableString string];
            for (int i = 0; i < 6; i++) {
                int t = 1 + i * 4;
                if (WrongTranslationOriginal) {
                    [lrc appendFormat:@"[00:%02d.00]Wrong lyrics %d\n", t, i];
                    [yrc appendFormat:@"[%d,3000](%d,1000,0)Wrong (%d,2000,0)lyrics %d\n", t*1000, t*1000, (t+1)*1000, i];
                } else {
                    [lrc appendFormat:@"[00:%02d.00]Original line %d\n", t, i];
                    [yrc appendFormat:@"[%d,3000](%d,1000,0)Original (%d,2000,0)line %d\n", t*1000, t*1000, (t+1)*1000, i];
                }
                [trans appendFormat:@"[00:%02d.00]译文第%d行\n", t, i];
            }
            reply = @{@"lrc":@{@"lyric":lrc}, @"tlyric":@{@"lyric":trans}, @"yrc":@{@"lyric":yrc}};
        } else if ([url.query containsString:@"id=201"] || [url.query containsString:@"id=202"] ||
            [url.query containsString:@"id=203"]) {
            NSMutableString *lrc = [NSMutableString string], *trans = [NSMutableString string], *yrc = [NSMutableString string];
            for (int i = 0; i < 6; i++) {
                int t = 1 + i * 4;
                [lrc appendFormat:@"[00:%02d.00]Original line %d\n", t, i];
                [trans appendFormat:@"[00:%02d.00]译文第%d行\n", t, i];
                [yrc appendFormat:@"[%d,3000](%d,1000,0)Orig (%d,2000,0)line%d\n", t*1000, t*1000, (t+1)*1000, i];
            }
            reply = @{@"lrc":@{@"lyric":lrc}, @"tlyric":@{@"lyric":trans}, @"yrc":@{@"lyric":yrc}};
        } else {
            reply = @{@"lrc":@{@"lyric":WrongTranslationOriginal ? @"[00:01.00]Wrong lyrics here\n[00:05.00]Wrong second line\n[00:10.00]Wrong third line\n[00:15.00]Wrong fourth line" : OriginalLRC},
                @"tlyric":@{@"lyric":TranslationLRC}, @"yrc":@{@"lyric":first ? @"" : YRC}};
        }
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (self.stopped) return;
            NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200
                HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type":@"application/json"}];
            [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
            [self.client URLProtocol:self didLoadData:data];
            [self.client URLProtocolDidFinishLoading:self];
            if (official && OfficialFinished) dispatch_semaphore_signal(OfficialFinished);
        });
}
- (void)stopLoading { self.stopped = YES; }
@end
@interface NSURLSessionConfiguration (PipelineTests)
+ (instancetype)pipelineTestConfiguration;
@end
@implementation NSURLSessionConfiguration (PipelineTests)
+ (instancetype)pipelineTestConfiguration {
    NSURLSessionConfiguration *config = [self pipelineTestConfiguration];
    config.protocolClasses = @[PipelineProtocol.class];
    return config;
}
@end

static void MakeFixtures(void) {
    NSMutableString *words = [NSMutableString stringWithString:@"<tt xmlns='http://www.w3.org/ns/ttml' xmlns:am='http://music.apple.com/lyric-ttml-internal' xml:lang='en' am:timing='Word'><body><div>"];
    NSMutableString *lines = [NSMutableString stringWithString:@"<tt xmlns='http://www.w3.org/ns/ttml' xmlns:am='http://music.apple.com/lyric-ttml-internal' xml:lang='en' am:timing='Line'><body><div>"];
    NSMutableString *lrc = [NSMutableString string], *trans = [NSMutableString string], *yrc = [NSMutableString string];
    for (int i = 0; i < 6; i++) {
        int t = 1 + i * 4;
        [words appendFormat:@"<p begin='%d' end='%d'><span begin='%d' end='%d'>Original </span><span begin='%d' end='%d'>line %d</span></p>",t,t+3,t,t+1,t+1,t+3,i];
        [lines appendFormat:@"<p begin='%d' end='%d'>Original line %d</p>",t,t+3,i];
        [lrc appendFormat:@"[00:%02d.00]Original line %d\n",t,i];
        [trans appendFormat:@"[00:%02d.00]翻译第%d行\n",t,i];
        [yrc appendFormat:@"[%d,3000](%d,1000,0)Original (%d,2000,0)line %d\n",t*1000,t*1000,(t+1)*1000,i];
    }
    [words appendString:@"</div></body></tt>"]; [lines appendString:@"</div></body></tt>"];
    WordTTML = words; LineTTML = lines; OriginalLRC = lrc; TranslationLRC = trans; YRC = yrc;
}

static void TestRace(void) {
    TLLyricsRace *race = [[TLLyricsRace alloc] initWithProviders:@[@"apple",@"netease",@"qq"]];
    NSDate *start = [NSDate date];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{
        [race finishProvider:@"qq" result:@{@"provider":@"qq"}];
    });
    NSDictionary *early = [race waitForResult:2 grace:0.1];
    NSCAssert([early[@"provider"] isEqual:@"qq"] && -start.timeIntervalSinceNow < 0.5, @"fast QQ not held by pending preferred services");
    [race finishProvider:@"apple" result:@{@"provider":@"apple"}];
    [race finishProvider:@"netease" result:nil];
    NSCAssert(race.isFinished && [race.bestResult[@"provider"] isEqual:@"apple"], @"late preferred result upgrades best result");
    TLLyricsRace *failed = [[TLLyricsRace alloc] initWithProviders:@[@"apple"]];
    [failed finishProvider:@"apple" result:nil];
    NSCAssert(![failed waitForResult:2 grace:0.1] && failed.isFinished, @"failure is not a successful word result");
    NSCAssert([failed.providerStates[@"apple"] isEqual:@"unavailable"], @"completed failure distinguishable from pending request");
    TLLyricsRace *priority = [[TLLyricsRace alloc] initWithProviders:@[@"apple",@"qq"]];
    [priority finishProvider:@"qq" result:@{@"provider":@"qq"}];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_MSEC), dispatch_get_global_queue(0,0), ^{
        [priority finishProvider:@"apple" result:@{@"provider":@"apple"}];
    });
    NSCAssert([[priority waitForResult:1 grace:0.2][@"provider"] isEqual:@"apple"], @"preferred service wins within grace window");
}

static void TestBuilder(void) {
    OfficialFinished = dispatch_semaphore_create(0);
    NSString *key = TLBCacheKey(@"Fixture Artist",@"Fixture Song",@"Fixture Album",@"123456789",30);
    NSString *stableKey = TLBStableCacheKey(@"Fixture Artist",@"Fixture Song",30);
    TLLyricsRace *empty = TLBStartSongOperation(LineTTML,@"Fixture Artist",@"Fixture Song",@"Fixture Album",@"123456789",30,key,stableKey,NO,NO);
    NSCAssert(empty.isFinished && !empty.bestResult, @"no-op operation finishes without poisoning future requests");
    [TLTTMLBuilder clearLastWordTimingProvider];
    NSDate *start = [NSDate date];
    NSString *built = [TLTTMLBuilder replacementTTMLForTTML:LineTTML artist:@"Fixture Artist"
        title:@"Fixture Song" album:@"Fixture Album" appleMusicID:@"123456789" duration:30];
    double elapsed = -start.timeIntervalSinceNow;
    NSCAssert(built.length && TLBQualityForTTML(built).wordTimed, @"real word timeline built");
    NSCAssert([[TLTTMLBuilder lastWordTimingProvider] isEqual:@"netease"] && elapsed < 0.9,
        @"fast YRC selected without waiting 1.2 seconds for Apple; got %.3f",elapsed);
    NSCAssert(![[TLTTMLBuilder currentReplacementInfo][@"officialTranslation"] boolValue], @"YRC is not official translated lyrics");
    start = [NSDate date];
    NSString *again = [TLTTMLBuilder replacementTTMLForTTML:LineTTML artist:@"Fixture Artist"
        title:@"Fixture Song" album:@"Fixture Album" appleMusicID:@"123456789" duration:30];
    NSCAssert(again.length && -start.timeIntervalSinceNow < 0.1, @"ready word cache returns immediately");
    NSCAssert([[TLTTMLBuilder currentReplacementInfo][@"cached"] boolValue], @"cache hit reported");
    NSCAssert(!dispatch_semaphore_wait(OfficialFinished, dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC)), @"late Apple request completed");
    // Wait for the same coalesced operation to finish publishing its cache.
    TLLyricsRace *operation = TLBStartSongOperation(LineTTML,@"Fixture Artist",@"Fixture Song",@"Fixture Album",@"123456789",30,
        TLBCacheKey(@"Fixture Artist",@"Fixture Song",@"Fixture Album",@"123456789",30),
        TLBStableCacheKey(@"Fixture Artist",@"Fixture Song",30),YES,YES);
    NSCAssert([[operation waitForResult:1 grace:2][@"provider"] isEqual:@"apple"], @"late official word-only response remains valid");
    NSCAssert(OfficialRequests == 1, @"simultaneous and cached requests coalesce instead of multiplying HTTP work");
    NSDictionary *legacy = TLBReadCachedResult(@"unrecorded",WordTTML);
    NSCAssert(!legacy[@"provider"], @"old cache never invents a provider");
    NSCAssert(!TLBReadCachedResult(@"invalid",LineTTML), @"line timing cache never counts as word timing");
    NSLog(@"PASS provider pipeline: YRC %.3fs, immediate cache, late Apple word-only, coalescing, no fabricated source",elapsed);
}

static void TestTranslationEvidence(void) {
    [TLTranslator registerReferenceTTML:LineTTML artist:@"Fixture Artist" title:@"Fixture Song"];
    NSDictionary *plan = @{@"query":@"Fixture Song Fixture Artist",@"track":@"Fixture Song",@"withArtist":@YES};
    // Same 2237ms discrepancy that rejected かみさま in the user's log.
    NSArray *verified = TLFetchWithProvider(@"Fixture Artist",@"Fixture Song",27.763,plan,YES);
    NSCAssert(TLHasAnyTranslation(verified), @"2237ms duration difference accepted with original text/timing evidence");
    WrongTranslationOriginal = YES;
    NSCAssert(!TLFetchWithProvider(@"Fixture Artist",@"Fixture Song",27.763,plan,YES), @"same title/artist/duration with wrong lyrics rejected");
    WrongTranslationOriginal = NO;
    NSDictionary *liveVersion = @{@"id":@201,@"title":@"Fixture Song (Live)",@"artist":@"Fixture Artist",@"durationMs":@30000};
    NSCAssert(!TLRankCandidates(@[liveVersion],@"Fixture Song",@"Fixture Song",@"Fixture Artist",27763,YES).count, @"live version not relaxed by duration evidence");
    NSArray *reference = [TLTTML originalLineEvidenceInTTML:LineTTML];
    NSMutableArray *shifted = [NSMutableArray array];
    for (NSDictionary *line in reference) [shifted addObject:@{@"text":line[@"text"],@"time":@([line[@"time"] doubleValue]+1.1)}];
    NSCAssert(TLTranslationEvidenceMatches(reference,shifted), @"consistent small timing shift accepted");
    shifted[2] = @{@"text":reference[2][@"text"],@"time":@100};
    shifted[3] = @{@"text":reference[3][@"text"],@"time":@101};
    shifted[4] = @{@"text":reference[4][@"text"],@"time":@102};
    NSCAssert(!TLTranslationEvidenceMatches(reference,shifted), @"poor lyric/timing coverage rejected");
    NSLog(@"PASS actual translation fetch/rank: close duration recovery, wrong text, live versions, timeline coverage");
}

static void TestDiagnostics(void) {
    NSDictionary *songA = @{@"artist":@"Artist A",@"title":@"Song A",@"appleMusicID":@"123456",@"duration":@30};
    NSDictionary *songB = @{@"artist":@"Artist B",@"title":@"Song B",@"appleMusicID":@"654321",@"duration":@30};
    dispatch_semaphore_t began = dispatch_semaphore_create(0), finish = dispatch_semaphore_create(0), done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(0,0), ^{
        [TLTTMLBuilder clearLastWordTimingProvider]; [TLTTMLBuilder recordOriginalTTML:LineTTML];
        [TLTTMLBuilder beginPlaybackMetadata:songA];
        dispatch_semaphore_signal(began); dispatch_semaphore_wait(finish,DISPATCH_TIME_FOREVER);
        TLBSetLastWordTimingProvider(@"netease"); [TLTTMLBuilder recordTranslationProvider:@"netease" state:@"ready"];
        [TLTTMLBuilder recordFinalTTML:WordTTML]; dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(began,DISPATCH_TIME_FOREVER);
    [TLTTMLBuilder clearLastWordTimingProvider]; [TLTTMLBuilder recordOriginalTTML:WordTTML];
    [TLTTMLBuilder beginPlaybackMetadata:songB]; TLBSetLastWordTimingProvider(@"apple");
    [TLTTMLBuilder recordTranslationProvider:@"apple" state:@"ready"]; [TLTTMLBuilder recordFinalTTML:WordTTML];
    dispatch_semaphore_signal(finish); dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);
    NSCAssert([[TLTTMLBuilder ttmlDiagnostics][@"title"] isEqual:@"Song B"], @"older song completion cannot replace active song");
    NSCAssert([[TLTTMLBuilder ttmlDiagnosticsForMetadata:songA][@"translationProvider"] isEqual:@"netease"], @"per-song source retained");
    NSCAssert([[TLTTMLBuilder ttmlDiagnosticsForMetadata:songB][@"translationProvider"] isEqual:@"apple"], @"Apple translation not mislabeled as NetEase");
    NSDictionary *noID = @{@"artist":@"Artist B",@"title":@"Song B"};
    NSCAssert([[TLTTMLBuilder ttmlDiagnosticsForMetadata:noID][@"finalWordTimed"] boolValue], @"transient missing playback ID bridged with matching metadata");
    NSDictionary *wrongID = @{@"artist":@"Artist B",@"title":@"Song B",@"appleMusicID":@"999999"};
    NSCAssert(![TLTTMLBuilder ttmlDiagnosticsForMetadata:wrongID][@"title"], @"conflicting IDs never share diagnostics");
    NSLog(@"PASS diagnostics: concurrent songs, actual providers, missing versus conflicting playback IDs");
}

static void TestPrefetchIsolation(void) {
    NSDictionary *activeSong = @{@"artist":@"Artist B",@"title":@"Song B",@"appleMusicID":@"654321",@"duration":@30};
    [TLTTMLBuilder clearLastWordTimingProvider];
    [TLTTMLBuilder recordOriginalTTML:WordTTML];
    [TLTTMLBuilder beginPlaybackMetadata:activeSong];
    TLBSetLastWordTimingProvider(@"apple");
    [TLTTMLBuilder recordTranslationProvider:@"apple" state:@"ready"];
    [TLTTMLBuilder recordFinalTTML:WordTTML];

    [TLTTMLBuilder prefetchReplacementForTTML:LineTTML
                                       artist:@"Fixture Artist"
                                        title:@"Prefetch Song"
                                        album:@"Prefetch Album"
                                 appleMusicID:@"987654321"
                                     duration:30];

    NSCAssert([[TLTTMLBuilder ttmlDiagnostics][@"title"] isEqual:@"Song B"],
              @"prefetch must not overwrite active song diagnostics");
    NSCAssert([[TLTTMLBuilder lastWordTimingProvider] isEqual:@"apple"],
              @"prefetch must not overwrite thread-local word timing provider");

    NSString *cacheKey = TLBCacheKey(@"Fixture Artist", @"Prefetch Song", @"Prefetch Album", @"987654321", 30);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.0];
    while (!TLBCachedTTML(cacheKey) && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    NSCAssert(TLBCachedTTML(cacheKey).length > 0, @"prefetch must populate builder cache in background");
    NSCAssert([[TLTTMLBuilder ttmlDiagnostics][@"title"] isEqual:@"Song B"],
              @"completed prefetch must still keep active song diagnostics isolated");

    NSDate *start = [NSDate date];
    NSString *cached = [TLTTMLBuilder replacementTTMLForTTML:LineTTML
                                                      artist:@"Fixture Artist"
                                                       title:@"Prefetch Song"
                                                       album:@"Prefetch Album"
                                                appleMusicID:@"987654321"
                                                    duration:30];
    NSCAssert(cached.length > 0 && -start.timeIntervalSinceNow < 0.1,
              @"replacement after prefetch must hit cache immediately");
    NSCAssert([[TLTTMLBuilder currentReplacementInfo][@"cached"] boolValue],
              @"replacement after prefetch must report cached=YES");
    NSLog(@"PASS prefetch isolation: active song preserved, background cache populated");
}

static void TestPerSongCacheAndOverride(void) {
    NSArray<TLSongCacheEntry *> *initial = [TLSongCacheManager loadAllCachedSongs];
    TLSongCacheEntry *fixtureEntry = nil;
    for (TLSongCacheEntry *entry in initial) {
        if ([entry.title isEqualToString:@"Fixture Song"]) {
            fixtureEntry = entry;
            break;
        }
    }
    if (!fixtureEntry) {
        NSArray<TLTLyricLine *> *lines = TLParseLRC(OriginalLRC);
        TLWriteDisk(TLCacheKey(@"Fixture Artist", @"Fixture Song", 30), lines, @"Fixture Artist", @"Fixture Song", 30, @"netease");
        TLWriteDisk(TLDurationlessKey(@"Fixture Artist", @"Fixture Song"), lines, @"Fixture Artist", @"Fixture Song", 30, @"netease");
        initial = [TLSongCacheManager loadAllCachedSongs];
        for (TLSongCacheEntry *entry in initial) {
            if ([entry.title isEqualToString:@"Fixture Song"]) {
                fixtureEntry = entry;
                break;
            }
        }
    }
    NSCAssert(fixtureEntry != nil && fixtureEntry.totalBytes > 0 && fixtureEntry.fileCount >= 1,
              @"cached song entry deduplicated with file metadata");
    NSUInteger matchCount = 0;
    for (TLSongCacheEntry *entry in initial) {
        if ([entry.title isEqualToString:@"Fixture Song"]) {
            matchCount++;
        }
    }
    NSCAssert(matchCount == 1, @"duration and durationless files merge into a single song entry");

    NSArray<TLTLyricLine *> *otherLines = TLParseLRC(OriginalLRC);
    TLWriteDisk(TLCacheKey(@"Other Artist", @"Other Song", 40), otherLines, @"Other Artist", @"Other Song", 40, @"netease");

    NSCAssert([TLSongCacheManager setTranslationSourceOverride:@"qq"
                                                   forArtist:@"Fixture Artist"
                                                       title:@"Fixture Song"
                                                    duration:30],
              @"per-song override persisted");
    NSCAssert([[TLEffectiveTranslationSource(@"Fixture Artist", @"Fixture Song") description] isEqual:@"qq"],
              @"per-song override takes effect for target song");
    NSCAssert([[TLEffectiveTranslationSource(@"Other Artist", @"Other Song") description] isEqual:@"netease"],
              @"other songs keep global translation source");

    NSArray<TLSongCacheEntry *> *afterOverride = [TLSongCacheManager loadAllCachedSongs];
    TLSongCacheEntry *updatedFixture = nil;
    TLSongCacheEntry *otherEntry = nil;
    for (TLSongCacheEntry *entry in afterOverride) {
        if ([entry.title isEqualToString:@"Fixture Song"]) updatedFixture = entry;
        if ([entry.title isEqualToString:@"Other Song"]) otherEntry = entry;
    }
    NSCAssert(updatedFixture && [updatedFixture.overrideSource isEqual:@"qq"] && updatedFixture.translatedLineCount == 0,
              @"overridden song retains entry with cleared stale translation cache files");
    NSCAssert(otherEntry && otherEntry.fileCount >= 1,
              @"clearing/overriding one song leaves other cached songs intact");

    // Verify independent per-song TTML override ("off" and "qq") does not disturb translation override.
    NSCAssert([TLSongCacheManager setTTMLSourceOverride:@"off"
                                              forArtist:@"Fixture Artist"
                                                  title:@"Fixture Song"
                                               duration:30],
              @"per-song TTML override persisted");
    NSCAssert([[TLSongCacheManager ttmlSourceOverrideForArtist:@"Fixture Artist" title:@"Fixture Song"] isEqualToString:@"off"],
              @"TTML override returns off");
    NSCAssert([[TLSongCacheManager translationSourceOverrideForArtist:@"Fixture Artist" title:@"Fixture Song"] isEqualToString:@"qq"],
              @"setting TTML override must preserve translation override");
    NSCAssert([TLTTMLBuilder replacementTTMLForTTML:LineTTML
                                             artist:@"Fixture Artist"
                                              title:@"Fixture Song"
                                              album:@"Fixture Album"
                                       appleMusicID:@"123456789"
                                           duration:30] == nil,
              @"TTML override off must skip replacement and keep Apple Music default TTML");

    [TLSongCacheManager setTTMLSourceOverride:nil forArtist:@"Fixture Artist" title:@"Fixture Song" duration:30];
    NSCAssert([TLSongCacheManager ttmlSourceOverrideForArtist:@"Fixture Artist" title:@"Fixture Song"] == nil,
              @"clearing TTML override resets to follow global");
    NSCAssert([[TLSongCacheManager translationSourceOverrideForArtist:@"Fixture Artist" title:@"Fixture Song"] isEqualToString:@"qq"],
              @"clearing TTML override must keep translation override intact");

    [TLSongCacheManager clearCacheForArtist:@"Other Artist" title:@"Other Song" filePaths:otherEntry.filePaths];
    for (TLSongCacheEntry *entry in [TLSongCacheManager loadAllCachedSongs]) {
        NSCAssert(![entry.title isEqualToString:@"Other Song"] || entry.fileCount == 0,
                  @"clearCacheForArtist removes target song files");
    }
    [TLSongCacheManager setTranslationSourceOverride:nil forArtist:@"Fixture Artist" title:@"Fixture Song" duration:30];
    [TLTranslator clearMemoryCache];
    [TLTTMLBuilder clearMemoryCache];
    NSLog(@"PASS per-song cache manager: deduplication, single-track override, isolated clear");
}

static void TestXMLEscapingAndCacheHealing(void) {
    TLBWord *w1 = [[TLBWord alloc] init];
    w1.start = 1.0; w1.end = 2.0; w1.text = @"Rock &nbsp; ";
    TLBWord *w2 = [[TLBWord alloc] init];
    w2.start = 2.0; w2.end = 3.5; w2.text = @"& <Roll>\x01";
    TLBLine *l1 = [[TLBLine alloc] init];
    l1.start = 1.0; l1.end = 3.5; l1.words = @[w1, w2]; l1.text = @"Rock &nbsp; & <Roll>";
    TLBLine *l2 = [[TLBLine alloc] init];
    l2.start = 5.0; l2.end = 7.0; l2.words = @[]; l2.text = @"Plain &nbsp; & <tag>\x02";

    NSString *ttml = TLBBuildTTML(@[l1, l2], @"ja", 10.0);
    NSCAssert(ttml.length > 0, @"TLBBuildTTML generated TTML");
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:[ttml dataUsingEncoding:NSUTF8StringEncoding]];
    NSCAssert([parser parse] && parser.parserError == nil,
              @"TLBBuildTTML output must pass strict NSXMLParser (err=%@)", parser.parserError);
    NSCAssert(![ttml containsString:@"\x01"] && ![ttml containsString:@"\x02"],
              @"TLBBuildTTML must strip illegal XML control chars");
    NSXMLDocument *doc = [[NSXMLDocument alloc] initWithXMLString:ttml options:0 error:NULL];
    NSArray *pNodes = [doc nodesForXPath:@"//*[local-name()='body']//*[local-name()='p']" error:NULL];
    NSCAssert(pNodes.count == 2, @"2 paragraphs parsed");
    NSCAssert([[pNodes[0] stringValue] isEqual:@"Rock &nbsp; & <Roll>"],
              @"decoded word line preserves literal &nbsp; & <Roll> (got %@)", [pNodes[0] stringValue]);
    NSCAssert([[pNodes[1] stringValue] isEqual:@"Plain &nbsp; & <tag>"],
              @"decoded plain line preserves literal entities (got %@)", [pNodes[1] stringValue]);

    NSString *corruptKey = @"corrupt-entity-cache-key";
    NSString *corruptTTML = @"<tt xmlns='http://www.w3.org/ns/ttml'><body><div><p begin='1' end='2'>&nbsp;</p></div></body></tt>";
    TLBStoreTTML(corruptKey, corruptTTML);
    [TLTTMLBuilder clearMemoryCache];
    NSCAssert(TLBCachedTTML(corruptKey) == nil, @"corrupt disk cache with undeclared &nbsp; must be rejected");
    NSLog(@"PASS TLBBuildTTML XML escaping, control-char stripping, and corrupt cache self-healing");
}

static void TestPlaylistRegressions(void) {
    // 1. Same-artist (Cover) target matches official candidate without (Cover) tag.
    NSDictionary *coverCand = @{@"id":@"002M9jE41jNtHa", @"title":@"ノンブレス・オブリージュ (Non-breath oblige)", @"artist":@"MyGO!!!!!", @"duration":@207.0};
    NSArray *matchedCover = TLBRankCandidates(@[coverCand], @"ノンブレス・オブリージュ (Cover)", @"MyGO!!!!!", 207.25);
    NSCAssert(matchedCover.count == 1, @"same-artist (Cover) target accepts (Non-breath oblige) candidate");

    // Different artist cover must still be rejected.
    NSDictionary *otherCover = @{@"id":@"1", @"title":@"だれかの心臓になれたなら", @"artist":@"まふまふ", @"duration":@234.0};
    NSCAssert(TLBRankCandidates(@[otherCover], @"だれかの心臓になれたなら (Cover)", @"MyGO!!!!!", 234.8).count == 0,
              @"different artist missing (Cover) remains rejected");

    // Reverse: non-cover target must still reject (Cover) candidate even by same artist.
    NSDictionary *candWithCover = @{@"id":@"2", @"title":@"春日影 (Cover)", @"artist":@"MyGO!!!!!", @"duration":@256.0};
    NSCAssert(TLBRankCandidates(@[candWithCover], @"春日影", @"MyGO!!!!!", 256.0).count == 0,
              @"non-cover target still rejects (Cover) candidate");

    // 2. Preserve Japanese title when appleMusicID resolves to English localized US storefront,
    // and adopt authoritative catalog duration over TTML-inferred shorter duration.
    TestIdentityByID = [NSMutableDictionary dictionary];
    TestIdentityByID[@"1801099792"] = @{
        @"appleMusicID":@"1801099792",
        @"storefront":@"us",
        @"title":@"I Want to be Your Heart (Cover)",
        @"artist":@"MyGO!!!!!",
        @"album":@"Single",
        @"durationMs":@234760,
    };
    TestIdentityByID[@"6784529615"] = @{
        @"appleMusicID":@"6784529615",
        @"storefront":@"jp",
        @"title":@"羅永線",
        @"artist":@"MyGO!!!!!",
        @"album":@"致並跡",
        @"durationMs":@233640,
    };

    [TLTranslator registerReferenceTTML:LineTTML artist:@"MyGO!!!!!" title:@"だれかの心臓になれたなら (Cover)"];
    NSArray *heartLines = TLFetchTranslations(@"MyGO!!!!!", @"だれかの心臓になれたなら (Cover)", @"Single", @"1801099792", 228.597);
    NSCAssert(TLHasAnyTranslation(heartLines),
              @"Japanese title preserved & catalog duration adopted when US storefront returns English title");

    NSString *wordProvider = nil;
    NSString *wordKind = nil;
    NSArray *referenceEvidence = [TLTTML originalLineEvidenceInTTML:LineTTML];
    NSArray<TLBLine *> *builtLines = TLBFetchProviderLines(@"MyGO!!!!!", @"羅永線", @"致並跡", @"6784529615", 228.597, NO, @"netease", referenceEvidence, &wordProvider, &wordKind);
    NSCAssert(TLBHasWords(builtLines),
              @"builder adopts authoritative 233.640s catalog duration over 228.597s TTML-inferred duration");

    // 3. Cross-language duration-bridge & catalog duration protection when JP bridge returns studio edition length.
    NSDictionary *meltBridgeCand = @{@"id":@"001dSwcS2iirOH", @"title":@"闇に溶けてく", @"artist":@"トゲナシトゲアリ (TOGENASHI TOGEARI)", @"duration":@161.0};
    NSArray *meltMatched = TLBRankCandidates(@[meltBridgeCand], @"melt into the dark", @"TOGENASHI TOGEARI", 161.8);
    NSCAssert(meltMatched.count == 1,
              @"English title matches Japanese track via duration-bridge when true duration 161.8s is known");

    TestIdentityByID[@"1781751501"] = @{
        @"appleMusicID":@"1781751501",
        @"storefront":@"cn",
        @"title":@"melt into the dark",
        @"artist":@"TOGENASHI TOGEARI",
        @"album":@"2024 “凛音の理” 上海演唱会特别版",
        @"durationMs":@161773,
    };
    TestIdentityByArtist = [NSMutableDictionary dictionary];
    TestIdentityByArtist[@"TOGENASHI TOGEARI|melt into the dark"] = @{
        @"appleMusicID":@"1763003796",
        @"storefront":@"jp",
        @"title":@"闇に溶けてく",
        @"artist":@"トゲナシトゲアリ",
        @"album":@"棘ナシ",
        @"durationMs":@164592,
        @"score":@76,
    };
    [TLTranslator registerReferenceTTML:LineTTML artist:@"TOGENASHI TOGEARI" title:@"melt into the dark"];
    NSArray *meltTrans = TLFetchTranslations(@"TOGENASHI TOGEARI", @"melt into the dark",
                                             @"2024 “凛音の理” 上海演唱会特别版", @"1781751501", 144.685);
    NSCAssert(TLHasAnyTranslation(meltTrans),
              @"TLTranslator bridges non-JP catalog title to JP title while preserving authoritative 161.773s duration");
    NSArray<TLBLine *> *meltWords = TLBFetchProviderLines(@"TOGENASHI TOGEARI", @"melt into the dark",
                                                          @"2024 “凛音の理” 上海演唱会特别版", @"1781751501",
                                                          144.685, NO, @"netease", referenceEvidence, &wordProvider, &wordKind);
    NSCAssert(TLBHasWords(meltWords),
              @"TLTTMLBuilder keeps authoritative 161.773s catalog duration instead of 164.592s bridge duration");

    // 4. Evidence-gated 2s..5s matching for mastering tail / integer QQ duration rounding (ETERNAL FLAME).
    NSArray *efCands = @[
        @{@"id":@"000HPUu52ANXNS", @"title":@"ETERNAL FLAME 〜空の箱〜", @"artist":@"ダイヤモンドダスト", @"duration":@204.0},
        @{@"id":@"bad_edit", @"title":@"ETERNAL FLAME 〜空の箱〜 (1chorus edit)", @"artist":@"ダイヤモンドダスト", @"duration":@204.6},
        @{@"id":@"bad_artist", @"title":@"ETERNAL FLAME 〜空の箱", @"artist":@"Aran", @"duration":@204.6},
    ];
    NSArray *efRanked = TLBRankCandidates(efCands, @"ETERNAL FLAME 〜空の箱〜", @"ダイヤモンドダスト", 207.471);
    NSCAssert(efRanked.count == 1 && [efRanked[0][@"needsEvidence"] boolValue] &&
              [efRanked[0][@"id"] isEqual:@"000HPUu52ANXNS"],
              @"exact title + strong artist with delta=3.47s enters needsEvidence while edit/other artist remain rejected");

    TestIdentityByID[@"1763003795"] = @{
        @"appleMusicID":@"1763003795",
        @"storefront":@"jp",
        @"title":@"ETERNAL FLAME 〜空の箱〜",
        @"artist":@"ダイヤモンドダスト",
        @"album":@"TOGENASHI",
        @"durationMs":@207471,
    };
    WrongTranslationOriginal = NO;
    NSArray<TLBLine *> *efWords = TLBFetchProviderLines(@"DIAMOND DUST", @"ETERNAL FLAME (VOID)",
                                                        @"TOGENASHI", @"1763003795",
                                                        198.654, NO, @"netease", referenceEvidence, &wordProvider, &wordKind);
    NSCAssert(TLBHasWords(efWords),
              @"2.83s duration delta accepted when lyrics/timeline match Apple reference evidence");
    WrongTranslationOriginal = YES;
    NSArray<TLBLine *> *efRejected = TLBFetchProviderLines(@"DIAMOND DUST", @"ETERNAL FLAME (VOID)",
                                                           @"TOGENASHI", @"1763003795",
                                                           198.654, NO, @"netease", referenceEvidence, &wordProvider, &wordKind);
    WrongTranslationOriginal = NO;
    NSCAssert(efRejected == nil,
              @"2.83s duration delta rejected when lyrics/timeline contradict Apple reference evidence");
    NSLog(@"PASS playlist regressions: same-artist (Cover), storefront title, catalog duration, evidence-gated 2-5s");
}

static void TestCapturedSong(NSString *applePath, NSString *netEasePath) {
    NSDictionary *apple = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:applePath] options:0 error:NULL];
    NSDictionary *netEase = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:netEasePath] options:0 error:NULL];
    NSString *ttml = [apple[@"data"] firstObject][@"attributes"][@"ttmlLocalizations"];
    NSArray *reference = [TLTTML originalLineEvidenceInTTML:ttml];
    NSMutableArray *candidate = [NSMutableArray array];
    for (TLTLyricLine *line in TLParseLRC(netEase[@"lrc"][@"lyric"])) {
        [candidate addObject:@{@"text":line.original ?: @"",@"time":@(line.time)}];
    }
    NSCAssert(TLTranslationEvidenceMatches(reference,candidate), @"captured かみさま reference must verify against NetEase original lyrics");
    NSLog(@"PASS captured かみさま lyric/timing verification: Apple=%lu NetEase=%lu",(unsigned long)reference.count,(unsigned long)candidate.count);
}

static void TestNoTTMLNegativeCacheAndSongManager(void) {
    @synchronized (PipelineProtocol.class) { NoTTMLRequests = 0; }
    [TLTTMLBuilder clearMemoryCache];

    NSDate *firstStart = [NSDate date];
    NSString *first = [TLTTMLBuilder replacementTTMLForTTML:LineTTML
                                                      artist:@"NoTTMLArtist"
                                                       title:@"NoTTMLSong"
                                                       album:@"NoTTMLAlbum"
                                                appleMusicID:@"999000111"
                                                    duration:30];
    double firstElapsed = -firstStart.timeIntervalSinceNow;
    NSCAssert(first == nil, @"song without word-timed TTML falls back to nil");
    NSCAssert(firstElapsed <= kTLBuilderSyncWaitLowQuality + 0.5,
              @"sync wait must honor low-quality budget instead of blocking 8-9s (got %.2fs)",
              firstElapsed);

    TLSongCacheEntry *noTTMLEntry = nil;
    NSDate *pollDeadline = [NSDate dateWithTimeIntervalSinceNow:4.0];
    while ([pollDeadline timeIntervalSinceNow] > 0) {
        for (TLSongCacheEntry *entry in [TLSongCacheManager loadAllCachedSongs]) {
            if ([entry.title isEqualToString:@"NoTTMLSong"]) {
                noTTMLEntry = entry;
                break;
            }
        }
        if (noTTMLEntry.hasNoTTMLMarker) {
            break;
        }
        usleep(100 * 1000);
    }
    NSCAssert(noTTMLEntry != nil && noTTMLEntry.hasNoTTMLMarker &&
              !noTTMLEntry.hasTTMLCache && noTTMLEntry.fileCount >= 1,
              @"cache manager must surface persisted noWordTimedTTML marker");

    NSUInteger requestsAfterFirst = 0;
    @synchronized (PipelineProtocol.class) { requestsAfterFirst = NoTTMLRequests; }
    NSCAssert(requestsAfterFirst > 0, @"initial playback should have queried providers");

    // Simulate process restart by dropping all in-memory TTML/flight caches.
    [TLTTMLBuilder clearMemoryCache];
    [TLTTMLBuilder clearLastWordTimingProvider];
    [TLTTMLBuilder recordOriginalTTML:LineTTML];
    [TLTTMLBuilder beginPlaybackMetadata:@{
        @"artist": @"NoTTMLArtist",
        @"title": @"NoTTMLSong",
        @"appleMusicID": @"999000111",
        @"duration": @30,
    }];
    NSDate *secondStart = [NSDate date];
    NSString *second = [TLTTMLBuilder replacementTTMLForTTML:LineTTML
                                                       artist:@"NoTTMLArtist"
                                                        title:@"NoTTMLSong"
                                                        album:@"NoTTMLAlbum"
                                                 appleMusicID:@"999000111"
                                                     duration:30];
    double secondElapsed = -secondStart.timeIntervalSinceNow;
    [TLTTMLBuilder recordFinalTTML:LineTTML];
    NSUInteger requestsAfterSecond = 0;
    @synchronized (PipelineProtocol.class) { requestsAfterSecond = NoTTMLRequests; }
    NSCAssert(second == nil && secondElapsed < 0.1,
              @"second playback skips fetch immediately via disk negative cache (got %.3fs)",
              secondElapsed);
    NSCAssert(requestsAfterSecond == requestsAfterFirst,
              @"second playback must trigger zero HTTP requests (before=%lu after=%lu)",
              (unsigned long)requestsAfterFirst, (unsigned long)requestsAfterSecond);
    NSDictionary *diag = [TLTTMLBuilder ttmlDiagnostics];
    NSCAssert([diag[@"wordRequestState"] isEqual:@"no-ttml-cached"],
              @"diagnostics should report no-ttml-cached state, got %@", diag[@"wordRequestState"]);

    // Verify clearing per-song cache deletes the negative marker.
    NSUInteger removed = [TLSongCacheManager clearCacheForArtist:@"NoTTMLArtist"
                                                           title:@"NoTTMLSong"
                                                       filePaths:noTTMLEntry.filePaths];
    NSCAssert(removed >= 1, @"clearing song cache must delete negative marker file");
    [TLTTMLBuilder clearMemoryCache];
    TLSongCacheEntry *afterClear = nil;
    for (TLSongCacheEntry *entry in [TLSongCacheManager loadAllCachedSongs]) {
        if ([entry.title isEqualToString:@"NoTTMLSong"]) {
            afterClear = entry;
            break;
        }
    }
    NSCAssert(afterClear == nil, @"cleared no-TTML song should disappear from cache list");
    NSLog(@"PASS no-TTML fast timeout (%.2fs) + persistent negative cache (%.3fs, 0 extra requests)",
          firstElapsed, secondElapsed);
}

static void TestMatchOnlyReceiptsDoNotCreateGhostEntries(void) {
    NSString *matchesDir = [TLTranslationCacheDirectory() stringByAppendingPathComponent:@"matches"];
    [NSFileManager.defaultManager createDirectoryAtPath:matchesDir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:NULL];

    // 1. Standalone unmatched receipt (e.g. Chinese song with no translation)
    NSDictionary *unmatched = @{
        @"artist": @"GhostUnmatchedArtist",
        @"title": @"GhostUnmatchedSong",
        @"savedAt": @([[NSDate date] timeIntervalSince1970]),
        @"match": @{@"state": @"unmatched", @"provider": @"qq"},
    };
    NSData *unmatchedData = [NSJSONSerialization dataWithJSONObject:unmatched options:0 error:NULL];
    NSString *unmatchedPath = [matchesDir stringByAppendingPathComponent:@"ghost-unmatched.json"];
    [unmatchedData writeToFile:unmatchedPath atomically:YES];

    // 2. Standalone alias matched receipt (from legacy cross-region fallback bug)
    NSDictionary *alias = @{
        @"artist": @"結束バンド",
        @"title": @"GhostAliasSong",
        @"savedAt": @([[NSDate date] timeIntervalSince1970]),
        @"match": @{@"state": @"matched", @"provider": @"qq", @"id": @"001", @"title": @"GhostAliasSong", @"artist": @"結束バンド"},
    };
    NSData *aliasData = [NSJSONSerialization dataWithJSONObject:alias options:0 error:NULL];
    NSString *aliasPath = [matchesDir stringByAppendingPathComponent:@"ghost-alias.json"];
    [aliasData writeToFile:aliasPath atomically:YES];

    for (TLSongCacheEntry *entry in [TLSongCacheManager loadAllCachedSongs]) {
        NSCAssert(![entry.title isEqualToString:@"GhostUnmatchedSong"] &&
                  ![entry.title isEqualToString:@"GhostAliasSong"],
                  @"match-only diagnostic receipt must not create standalone cache entry: %@",
                  entry.title);
    }

    [NSFileManager.defaultManager removeItemAtPath:unmatchedPath error:NULL];
    [NSFileManager.defaultManager removeItemAtPath:aliasPath error:NULL];
    NSLog(@"PASS match-only receipts do not create ghost cache entries");
}

static void TestScriptCompatibility(void) {
    NSArray<NSDictionary *> *jpRef = @[
        @{@"text": @"もう忘れてしまったかな", @"time": @10.0},
        @{@"text": @"夏の木陰に座ったまま、氷菓を口に放り込んで風を待っていた", @"time": @15.0},
        @{@"text": @"もう忘れてしまったかな、世の中の全部嘘だらけ", @"time": @20.0},
    ];
    NSArray<NSDictionary *> *enCoverWithCredit = @[
        @{@"text": @"Composed by：ヨルシカ", @"time": @1.0},
        @{@"text": @"Now, I'm sure there's not a thought in your mind", @"time": @10.0},
        @{@"text": @"Sitting beneath the summer shade waiting for the breeze to pass us by", @"time": @15.0},
        @{@"text": @"Everything in this world is just a lie we tell ourselves", @"time": @20.0},
    ];
    NSArray<NSDictionary *> *jpMixedOrig = @[
        @{@"text": @"もう忘れてしまったかな (oh, yeah)", @"time": @10.0},
        @{@"text": @"夏の木陰に座ったまま waiting for the wind", @"time": @15.0},
        @{@"text": @"世の中の全部嘘だらけ", @"time": @20.0},
    ];
    NSCAssert(!TLTranslationScriptCompatible(jpRef, enCoverWithCredit),
              @"English cover with tiny kana credit must be rejected for Japanese original");
    NSCAssert(TLTranslationScriptCompatible(jpRef, jpMixedOrig),
              @"Japanese/English mixed original must remain compatible");

    NSArray<NSDictionary *> *krRef = @[
        @{@"text": @"밤하늘에 별이 빛나는 이 순간 너와 함께", @"time": @10.0},
        @{@"text": @"우리의 이야기는 끝없이 계속될 거야", @"time": @15.0},
    ];
    NSCAssert(!TLTranslationScriptCompatible(krRef, enCoverWithCredit),
              @"English cover must be rejected for Korean original");
    NSCAssert(!TLTranslationScriptCompatible(enCoverWithCredit, jpRef),
              @"Japanese cover must be rejected for English original");

    NSArray<NSDictionary *> *zhRef = @[
        @{@"text": @"如果那天没有遇见你，或许我不会如此想念", @"time": @10.0},
        @{@"text": @"在人海茫茫之中寻找你留下的微光", @"time": @15.0},
    ];
    NSCAssert(!TLTranslationScriptCompatible(zhRef, enCoverWithCredit),
              @"English cover must be rejected for Chinese original");
    NSCAssert(!TLTranslationScriptCompatible(zhRef, jpRef),
              @"Japanese cover must be rejected for Chinese original");
    NSLog(@"PASS universal script compatibility gate");
}

static void TestAMLyricsCompatibility(void) {
    NSString *parsedTitle = nil;
    NSString *parsedArtist = nil;
    NSCAssert([TLSongCacheManager parseAMLyricsArtist:@"夜に駆ける \u2014 YOASOBI"
                                             outTitle:&parsedTitle
                                            outArtist:&parsedArtist],
              @"standard AMLyrics trackArtistName must parse");
    NSCAssert([parsedTitle isEqualToString:@"夜に駆ける"] && [parsedArtist isEqualToString:@"YOASOBI"],
              @"parsed AMLyrics title/artist mismatch: %@ / %@", parsedTitle, parsedArtist);

    NSCAssert([TLSongCacheManager parseAMLyricsArtist:@"Symphony No. 5 \u2014 Finale \u2014 Beethoven"
                                             outTitle:&parsedTitle
                                            outArtist:&parsedArtist],
              @"title containing em-dash must split on last separator");
    NSCAssert([parsedTitle isEqualToString:@"Symphony No. 5 \u2014 Finale"] &&
              [parsedArtist isEqualToString:@"Beethoven"],
              @"last-separator split mismatch: %@ / %@", parsedTitle, parsedArtist);

    NSCAssert(![TLSongCacheManager parseAMLyricsArtist:@"(null) \u2014 YOASOBI"
                                              outTitle:NULL
                                             outArtist:NULL],
              @"null title placeholder must be rejected");
    NSCAssert(![TLSongCacheManager parseAMLyricsArtist:@"YOASOBI"
                                              outTitle:NULL
                                             outArtist:NULL],
              @"plain artist without separator must not parse as AMLyrics");

    TLSongCacheEntry *yoru = [[TLSongCacheEntry alloc] init];
    yoru.title = @"夜に駆ける";
    yoru.artist = @"YOASOBI";
    yoru.album = @"THE BOOK";
    yoru.songKey = [TLSongCacheManager songIdentityKeyForArtist:yoru.artist title:yoru.title];

    TLSongCacheEntry *idol = [[TLSongCacheEntry alloc] init];
    idol.title = @"アイドル";
    idol.artist = @"YOASOBI";
    idol.album = @"THE BOOK 3";
    idol.songKey = [TLSongCacheManager songIdentityKeyForArtist:idol.artist title:idol.title];

    NSArray<TLSongCacheEntry *> *songs = @[yoru, idol];

    // 1. Standard unmodified MediaRemote metadata.
    TLSongCacheEntry *m1 = [TLSongCacheManager matchingNowPlayingEntryInSongs:songs
        nowPlayingInfo:@{@"title": @"アイドル", @"artist": @"YOASOBI"}
        publishedSnapshot:nil];
    NSCAssert(m1 == idol, @"standard match must find アイドル");

    // 2. AMLyrics live lyric in title + "<Real Title> — <Real Artist>" in artist (no snapshot).
    TLSongCacheEntry *m2 = [TLSongCacheManager matchingNowPlayingEntryInSongs:songs
        nowPlayingInfo:@{
            @"title": @"沈むように溶けてゆくように",
            @"artist": @"夜に駆ける \u2014 YOASOBI",
            @"album": @"THE BOOK",
            @"appleMusicID": @"1490256993",
            @"duration": @261.0,
        }
        publishedSnapshot:nil];
    NSCAssert(m2 == yoru, @"AMLyrics artist fallback must find 夜に駆ける");

    // 3. AMLyrics lyric in BOTH title and artist prefix, recovered via cross-verified snapshot.
    NSDictionary *snapYoru = @{
        @"title": @"夜に駆ける",
        @"artist": @"YOASOBI",
        @"album": @"THE BOOK",
        @"appleMusicID": @"1490256993",
        @"duration": @261.0,
    };
    TLSongCacheEntry *m3 = [TLSongCacheManager matchingNowPlayingEntryInSongs:songs
        nowPlayingInfo:@{
            @"title": @"二人だけの空が広がる夜に",
            @"artist": @"沈むように溶けてゆくように \u2014 YOASOBI",
            @"album": @"THE BOOK",
            @"appleMusicID": @"1490256993",
            @"duration": @261.0,
        }
        publishedSnapshot:snapYoru];
    NSCAssert(m3 == yoru, @"cross-verified snapshot must recover 夜に駆ける even when artist prefix is lyric");

    // 4. Stale snapshot must be rejected when user switches to a different uncached song.
    TLSongCacheEntry *m4 = [TLSongCacheManager matchingNowPlayingEntryInSongs:songs
        nowPlayingInfo:@{
            @"title": @"Some Lyric Line",
            @"artist": @"Uncached Song \u2014 Other Artist",
            @"album": @"Other Album",
            @"appleMusicID": @"9999999999",
            @"duration": @200.0,
        }
        publishedSnapshot:snapYoru];
    NSCAssert(m4 == nil, @"stale snapshot must not match when appleMusicID conflicts");

    // 5. Empty MediaRemote (nothing playing) must not pin a stale snapshot.
    TLSongCacheEntry *m5 = [TLSongCacheManager matchingNowPlayingEntryInSongs:songs
        nowPlayingInfo:nil
        publishedSnapshot:snapYoru];
    NSCAssert(m5 == nil, @"empty MediaRemote must not pin stale snapshot");

    NSLog(@"PASS AMLyrics compatibility parsing and now-playing matching");
}

static void TestArtistBracketCleaningAndMultiArtist(void) {
    // 1. Bracket stripping preserves leading-bracket names and cleans trailing CV/member lists.
    NSCAssert([[TLSongCacheManager stripArtistBrackets:@"[Alexandros]"] isEqualToString:@"[Alexandros]"],
              @"leading square brackets must be preserved");
    NSCAssert([[TLSongCacheManager stripArtistBrackets:@"(G)I-DLE"] isEqualToString:@"(G)I-DLE"],
              @"leading parens must be preserved");
    NSCAssert([[TLSongCacheManager stripArtistBrackets:@"(K)NoW_NAME"] isEqualToString:@"(K)NoW_NAME"],
              @"leading parens with suffix must be preserved");

    NSString *konArtist = @"桜高軽音部 [平沢唯・秋山澪・田井中律・琴吹紬(CV:豊崎愛生、日笠陽子、佐藤聡美、寿美菜子)]";
    NSCAssert([[TLSongCacheManager stripArtistBrackets:konArtist] isEqualToString:@"桜高軽音部"],
              @"nested CV brackets must strip cleanly to core group name");
    NSCAssert([[TLSongCacheManager primarySearchArtist:konArtist] isEqualToString:@"桜高軽音部"],
              @"primarySearchArtist must strip nested CV brackets");

    NSString *fiveMembers = @"高松燈(CV.羊宮妃那)、千早愛音(CV.立石凛)、要楽奈(CV.青木陽菜)、長崎そよ(CV.小日向美香)、椎名立希(CV.林鼓子)";
    NSArray<NSString *> *parts = [TLSongCacheManager splitArtists:fiveMembers];
    NSCAssert(parts.count == 5 && [parts[0] isEqualToString:@"高松燈"] && [parts[4] isEqualToString:@"椎名立希"],
              @"multi-artist CV list must split cleanly into 5 member names");
    NSCAssert([[TLSongCacheManager primarySearchArtist:fiveMembers] isEqualToString:@"高松燈"],
              @"primarySearchArtist must take first artist for 5-member list");

    NSArray<NSString *> *dotName = [TLSongCacheManager splitArtists:@"泰勒·斯威夫特"];
    NSCAssert(dotName.count == 1 && [dotName[0] isEqualToString:@"泰勒·斯威夫特"],
              @"middle dot must not split single foreign artist name");

    // 2. Search plans & ranking in TLTranslator and TLTTMLBuilder.
    NSArray<NSDictionary *> *plans = TLSearchPlans(@"Cagayake!GIRLS", konArtist);
    NSCAssert(plans.count > 0 && [plans.firstObject[@"query"] isEqualToString:@"Cagayake!GIRLS 桜高軽音部"],
              @"TLSearchPlans must use bracket-stripped artist first");
    NSCAssert(TLArtistsStrong(konArtist, @"桜高軽音部"),
              @"TLArtistsStrong must match bracketed CV artist against core group name");
    NSCAssert(TLRankScore(@"Cagayake!GIRLS", konArtist, @"Cagayake!GIRLS", @"桜高軽音部") >= 95,
              @"TLRankScore must score bracketed CV artist high against core group name");
    NSCAssert(TLArtistsStrong(@"DJ OKAWARI & fox capture plan", @"DJ OKAWARI/fox capture plan"),
              @"TLArtistsStrong must match multi-artist separators");
    NSCAssert(TLArtistsStrong(@"高松燈(CV.羊宮妃那) & 千早愛音(CV.立石凛)", @"千早愛音"),
              @"TLArtistsStrong must match split member against collaborator");
    NSCAssert(!TLArtistsStrong(konArtist, @"Completely Different Band"),
              @"TLArtistsStrong must still reject unrelated artist");

    NSString *artistOnly = nil;
    NSArray<NSString *> *builderQueries = TLBBuildSearchQueries(@"Cagayake!GIRLS", konArtist, &artistOnly);
    NSCAssert([builderQueries.firstObject isEqualToString:@"Cagayake!GIRLS 桜高軽音部"] &&
              [artistOnly isEqualToString:@"桜高軽音部"],
              @"TLBBuildSearchQueries must use cleaned primary artist");
    NSCAssert(TLBArtistsStrong(konArtist, @"桜高軽音部"),
              @"TLBArtistsStrong must match bracketed CV artist against core group name");
    NSCAssert(!TLBArtistsStrong(konArtist, @"Completely Different Band"),
              @"TLBArtistsStrong must still reject unrelated artist");

    NSLog(@"PASS artist bracket cleaning and multi-artist splitting");
}

static void TestNoTranslationScanAndManualSavePreservesTTML(void) {
    NSString *artist = @"ManualTestArtist";
    NSString *title = @"ManualTestSong";
    double duration = 185.0;

    // 1. Write a no-translation negative marker and verify loadAllCachedSongs surfaces it.
    NSString *key = TLCacheKey(artist, title, duration);
    TLWriteNegativeCacheMarker(key, artist, title, duration, @"netease");

    // Also plant a word-timed TTML cache + meta file for the same song.
    NSString *ttmlDir = [TestDirectory stringByAppendingPathComponent:@"ttml"];
    [NSFileManager.defaultManager createDirectoryAtPath:ttmlDir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *ttmlPath = [ttmlDir stringByAppendingPathComponent:@"manual-preserve-test.ttml"];
    NSString *metaPath = [ttmlPath stringByAppendingString:@".meta.plist"];
    NSString *ttmlSentinel = @"<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div><p begin=\"0:01.000\" end=\"0:03.000\">hello</p></div></body></tt>";
    [ttmlSentinel writeToFile:ttmlPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [@{
        @"title": title,
        @"artist": artist,
        @"duration": @(duration),
        @"provider": @"netease",
        @"fetchedAt": @([[NSDate date] timeIntervalSince1970]),
    } writeToFile:metaPath atomically:YES];

    NSString *songKey = [TLSongCacheManager songIdentityKeyForArtist:artist title:title];
    TLSongCacheEntry *before = nil;
    for (TLSongCacheEntry *e in [TLSongCacheManager loadAllCachedSongs]) {
        if ([e.songKey isEqualToString:songKey]) {
            before = e;
            break;
        }
    }
    NSCAssert(before != nil, @"no-translation + TTML song must appear in loadAllCachedSongs");
    NSCAssert(before.hasNoTranslationMarker && before.translatedLineCount == 0 && before.hasTTMLCache,
              @"entry before manual save must reflect hasNoTranslationMarker and hasTTMLCache");

    // 2. Save manual translation chosen from QQ Music.
    NSArray<NSDictionary *> *manualLines = @[
        @{@"t": @1.0, @"o": @"First original line", @"tr": @"第一行译文"},
        @{@"t": @5.0, @"o": @"Second original line", @"tr": @"第二行译文"},
    ];
    BOOL saved = [TLSongCacheManager saveManualTranslationLines:manualLines
                                                      forArtist:artist
                                                          title:title
                                                       duration:duration
                                                       provider:@"qq"
                                                  candidateInfo:@{@"id": @"qq-mid-1", @"title": title, @"artist": artist, @"score": @98}];
    NSCAssert(saved, @"saveManualTranslationLines must succeed");

    // 3. Verify TTML files and override plist were NOT touched.
    NSCAssert([NSFileManager.defaultManager fileExistsAtPath:ttmlPath] &&
              [NSFileManager.defaultManager fileExistsAtPath:metaPath],
              @"manual translation save must never delete TTML cache files");
    NSCAssert([[NSString stringWithContentsOfFile:ttmlPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:ttmlSentinel],
              @"manual translation save must not alter TTML contents");
    NSCAssert([TLSongCacheManager translationSourceOverrideForArtist:artist title:title] == nil,
              @"manual translation save must not mutate song-overrides.plist");

    // 4. Verify negative marker cleared and TLTranslator reads the manual translation immediately.
    [TLTranslator clearMemoryCache];
    NSCAssert(![TLTranslator hasNegativeCacheForArtist:artist title:title duration:duration],
              @"no-translation negative marker must be cleared after manual save");
    NSCAssert([TLTranslator hasCachedTranslationForArtist:artist title:title duration:duration],
              @"TLTranslator must immediately see manually saved translation");
    NSArray *aligned = [TLTranslator translationsForLineTimes:@[@1.0, @5.0]
                                                       artist:artist
                                                        title:title
                                                     duration:duration];
    NSCAssert(aligned.count == 2 && [aligned[0] isEqualToString:@"第一行译文"] && [aligned[1] isEqualToString:@"第二行译文"],
              @"aligned translations must match manually saved lines");

    // 5. Verify loadAllCachedSongs reflects updated translation while preserving TTML cache.
    TLSongCacheEntry *after = nil;
    for (TLSongCacheEntry *e in [TLSongCacheManager loadAllCachedSongs]) {
        if ([e.songKey isEqualToString:songKey]) {
            after = e;
            break;
        }
    }
    NSCAssert(after != nil && after.translatedLineCount == 2 && !after.hasNoTranslationMarker &&
              after.hasTTMLCache && [after.cachedProvider isEqualToString:@"qq"] &&
              [after.cachedTTMLProvider isEqualToString:@"netease"],
              @"entry after manual save must show qq translation provider and preserved netease TTML provider");

    NSLog(@"PASS no-translation scan and TTML-preserving manual translation save");
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        TestDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [NSFileManager.defaultManager createDirectoryAtPath:TestDirectory withIntermediateDirectories:YES attributes:nil error:NULL];
        [@{@"TTMLSourceOrder":@[@"apple",@"netease",@"qq"],@"TranslationSource":@"netease"} writeToFile:TLPreferencesPath() atomically:YES];
        MakeFixtures();
        method_exchangeImplementations(class_getClassMethod(NSURLSessionConfiguration.class,@selector(ephemeralSessionConfiguration)),
            class_getClassMethod(NSURLSessionConfiguration.class,@selector(pipelineTestConfiguration)));
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
            @autoreleasepool {
                TestRace(); TestBuilder(); TestTranslationEvidence(); TestDiagnostics(); TestPrefetchIsolation(); TestPerSongCacheAndOverride(); TestXMLEscapingAndCacheHealing(); TestPlaylistRegressions(); TestNoTTMLNegativeCacheAndSongManager(); TestMatchOnlyReceiptsDoNotCreateGhostEntries(); TestScriptCompatibility(); TestAMLyricsCompatibility(); TestArtistBracketCleaningAndMultiArtist(); TestNoTranslationScanAndManualSavePreservesTTML();
                if (argc == 3) TestCapturedSong(@(argv[1]),@(argv[2]));
            }
            dispatch_semaphore_signal(done);
        });
        NSCAssert(!dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,20*NSEC_PER_SEC)), @"test pipeline must finish without blocked callbacks");
        [NSFileManager.defaultManager removeItemAtPath:TestDirectory error:NULL];
        NSLog(@"PASS all local lyric pipeline regressions");
    }
    return 0;
}
