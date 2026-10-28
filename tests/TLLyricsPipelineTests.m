#import <Foundation/Foundation.h>
#import <objc/runtime.h>
// Include implementations to exercise the actual ranking and cache paths,
// while intercepting all HTTP requests with deterministic provider responses.
#import "../Shared/TLTTMLBuilder.m"
#import "../Shared/TLTranslator.m"

NSString * const TLKeyTTMLSource = @"TTMLSource";
NSString * const TLKeyTranslationSource = @"TranslationSource";
static NSString *TestDirectory;
NSString *TLPreferencesPath(void) { return [TestDirectory stringByAppendingPathComponent:@"prefs.plist"]; }
NSString *TLTranslationCacheDirectory(void) { return TestDirectory; }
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
@implementation TLTrackIdentityResolver
+ (NSDictionary *)identityForAppleMusicID:(NSString *)identifier timeout:(NSTimeInterval)timeout { return nil; }
+ (NSDictionary *)identityForArtist:(NSString *)artist title:(NSString *)title album:(NSString *)album duration:(double)duration timeout:(NSTimeInterval)timeout { return nil; }
+ (NSDictionary *)catalogIdentityForArtist:(NSString *)artist title:(NSString *)title album:(NSString *)album duration:(double)duration timeout:(NSTimeInterval)timeout { return nil; }
@end
@implementation TLAlbumResolver
+ (void)submitArtist:(NSString *)artist album:(NSString *)album tracks:(NSArray *)tracks index:(NSInteger)index {}
+ (NSDictionary *)completedTrackForArtist:(NSString *)artist album:(NSString *)album tracks:(NSArray *)tracks index:(NSInteger)index provider:(NSString *)provider { return nil; }
+ (NSDictionary *)completedTrackForArtist:(NSString *)artist title:(NSString *)title duration:(double)duration provider:(NSString *)provider { return nil; }
@end

static NSString *WordTTML, *LineTTML, *OriginalLRC, *TranslationLRC, *YRC;
static NSUInteger OfficialRequests;
static dispatch_semaphore_t OfficialFinished;
static BOOL WrongTranslationOriginal;
static NSTimeInterval OfficialDelay = 1.2;

@interface PipelineProtocol : NSURLProtocol
@property(atomic) BOOL stopped;
@end
@implementation PipelineProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSURL *url = self.request.URL;
    NSDictionary *reply = @{};
    NSTimeInterval delay = 0.01;
    BOOL official = [url.path hasSuffix:@"/syllable-lyrics"];
    if (official) {
        @synchronized (PipelineProtocol.class) { OfficialRequests++; }
        reply = @{@"data":@[@{@"attributes":@{@"ttml":WordTTML}}]};
        delay = OfficialDelay;
    } else if ([url.path containsString:@"cloudsearch"] || [url.path containsString:@"search/get"]) {
        // First candidate has line timing only; the second has genuine YRC.
        reply = @{@"result":@{@"songs":@[
            @{@"id":@101, @"name":@"Fixture Song", @"ar":@[@{@"name":@"Fixture Artist"}], @"dt":@30000},
            @{@"id":@102, @"name":@"Fixture Song", @"ar":@[@{@"name":@"Fixture Artist"}], @"dt":@30000}]}};
    } else if ([url.path containsString:@"song/lyric"]) {
        BOOL first = [url.query containsString:@"id=101"];
        reply = @{@"lrc":@{@"lyric":WrongTranslationOriginal ? @"[00:01.00]Wrong lyrics here\n[00:05.00]Wrong second line\n[00:10.00]Wrong third line\n[00:15.00]Wrong fourth line" : OriginalLRC},
            @"tlyric":@{@"lyric":TranslationLRC}, @"yrc":@{@"lyric":first ? @"" : YRC}};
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
                TestRace(); TestBuilder(); TestTranslationEvidence(); TestDiagnostics();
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
