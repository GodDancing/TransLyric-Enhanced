#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "../Shared/TLAppleMusicIdentity.h"
#import "../Shared/TLTrackIdentityResolver.h"

@interface TestStore : NSObject
@property(nonatomic) long long adamID;
@property(nonatomic) long long subscriptionAdamID;
@property(nonatomic) long long purchasedAdamID;
@end
@implementation TestStore
@end

static NSArray *TestResults;
static NSDictionary *Song(NSString *title, NSString *artist, NSString *album, NSInteger ms) {
    return @{@"kind": @"song", @"trackId": @1499378615, @"trackName": title,
             @"artistName": artist, @"collectionName": album, @"trackTimeMillis": @(ms)};
}

@interface CatalogProtocol : NSURLProtocol
@end
@implementation CatalogProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    return [request.URL.host isEqualToString:@"itunes.apple.com"];
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSURL *url = self.request.URL;
    NSArray *results = TestResults ?: @[];
    if ([url.path isEqualToString:@"/lookup"]) {
        NSString *query = url.query ?: @"";
        if ([query containsString:@"id=1781751501"]) {
            results = [query containsString:@"country=cn"]
                ? @[Song(@"melt into the dark", @"TOGENASHI TOGEARI", @"2024 “凛音の理” 上海演唱会特别版", 161800)]
                : @[];
        }
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"results": results}
                                                 options:0 error:NULL];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
        statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type": @"application/json"}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:data];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

@interface NSURLSessionConfiguration (IdentityTest)
+ (instancetype)identityTestConfiguration;
@end
@implementation NSURLSessionConfiguration (IdentityTest)
+ (instancetype)identityTestConfiguration {
    NSURLSessionConfiguration *config = [self identityTestConfiguration];
    config.protocolClasses = @[CatalogProtocol.class];
    return config;
}
@end

static NSDictionary *Resolve(NSString *title, NSString *artist, NSString *album, double duration) {
    return [TLTrackIdentityResolver catalogIdentityForArtist:artist title:title album:album
                                                   duration:duration timeout:2];
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        TestStore *store = [TestStore new];
        store.adamID = 1499378615;
        // The old getter stopped at storeID=0; scalar IDs must be boxed safely.
        NSDictionary *song = @{@"identifiers": @{@"storeID": @0, @"universalStore": store}};
        NSCAssert([[TLAppleMusicIdentity catalogIDFromSong:song] isEqual:@"1499378615"], @"scalar fallback");
        store.subscriptionAdamID = 1505683998;
        NSCAssert([[TLAppleMusicIdentity catalogIDFromSong:song] isEqual:@"1505683998"], @"subscription ID");
        TestStore *purchasedStore = [TestStore new];
        purchasedStore.purchasedAdamID = 1612345678;
        NSDictionary *purchasedSong = @{@"identifiers": @{@"universalStore": purchasedStore}};
        NSCAssert([[TLAppleMusicIdentity catalogIDFromSong:purchasedSong] isEqual:@"1612345678"], @"purchased ID");
        NSCAssert([TLAppleMusicIdentity catalogIDFromSong:@{@"identifiers": @{@"vendorID": @123456789}}] == nil, @"vendor ID is not catalog ID");
        for (id value in @[@0, @(-1), @1.5, @"i.library-id", @"１２３４５６７８", NSNull.null]) {
            NSCAssert([TLAppleMusicIdentity catalogIDFromValue:value] == nil, @"invalid ID %@", value);
        }
        NSCAssert([[TLAppleMusicIdentity catalogIDFromValue:@"https://music.apple.com/us/album/after-hours/1499378108?i=1499378615"] isEqual:@"1499378615"], @"song query ID");
        NSCAssert([TLAppleMusicIdentity catalogIDFromValue:@"https://music.apple.com/us/album/after-hours/1499378108"] == nil, @"album ID rejected");
        NSCAssert([[TLAppleMusicIdentity catalogIDFromNowPlayingInfo:@{@"kMRMediaRemoteNowPlayingInfoPlaybackStoreID": @1499378615}] isEqual:@"1499378615"], @"remote key");

        BOOL live = argc > 1 && strcmp(argv[1], "--live") == 0;
        if (!live) method_exchangeImplementations(
            class_getClassMethod(NSURLSessionConfiguration.class, @selector(ephemeralSessionConfiguration)),
            class_getClassMethod(NSURLSessionConfiguration.class, @selector(identityTestConfiguration)));
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool {
                if (live) {
                    NSDictionary *found = [TLTrackIdentityResolver catalogIdentityForArtist:@"Abel Tesfaye"
                        title:@"After Hours" album:@"After Hours" duration:361.1 timeout:12];
                    NSLog(@"Live catalog result: %@", found ?: @{});
                    NSCAssert(found[@"appleMusicID"] != nil, @"live catalog identity unresolved");
                } else {
                    TestResults = @[Song(@"After Hours", @"The Weeknd", @"After Hours", 361025),
                                    Song(@"After Hours (Live)", @"The Weeknd", @"After Hours", 361000)];
                    NSDictionary *found = Resolve(@"After Hours", @"Abel Tesfaye", @"After Hours", 361.1);
                    NSCAssert([found[@"artist"] isEqual:@"The Weeknd"], @"album and duration bridge renamed artist");
                    NSCAssert(Resolve(@"After Hours", @"Abel Tesfaye", nil, 361.1) == nil, @"alias alone is not proof");
                    NSCAssert(Resolve(@"After Hours", @"Abel Tesfaye", @"After Hours", 370) == nil, @"wrong duration");
                    TestResults = @[Song(@"Different", @"Artist", @"Album", 200000)];
                    NSCAssert(Resolve(@"Wanted", @"Artist", @"Album", 200) == nil, @"wrong song with same duration");
                    TestResults = @[Song(@"Versioned (Live)", @"Artist", @"Album", 200000)];
                    NSCAssert(Resolve(@"Versioned", @"Artist", @"Album", 200) == nil, @"version mismatch");
                    TestResults = @[Song(@"Ambiguous", @"A", @"Album", 200000),
                                    Song(@"Ambiguous", @"B", @"Album", 200000)];
                    NSCAssert(Resolve(@"Ambiguous", @"Unknown", @"Album", 200) == nil, @"ambiguous performer");
                    TestResults = @[];
                    NSCAssert(Resolve(@"Missing", @"Artist", @"Album", 200) == nil, @"empty catalog");
                    // A later call to an older entry point must not reset the
                    // successfully populated strict-catalog cache.
                    [TLTrackIdentityResolver identityForArtist:nil title:nil album:nil duration:0 timeout:0];
                    NSCAssert(Resolve(@"After Hours", @"Abel Tesfaye", @"After Hours", 361.1) != nil, @"cache survives other entry points");
                    NSDictionary *cnTrack = [TLTrackIdentityResolver identityForAppleMusicID:@"1781751501" timeout:2];
                    NSCAssert([cnTrack[@"storefront"] isEqual:@"cn"] &&
                              [cnTrack[@"durationMs"] longLongValue] == 161800,
                              @"China-exclusive track ID falls through to cn storefront and returns durationMs");
                }
            }
            dispatch_semaphore_signal(done);
        });
        NSCAssert(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)) == 0, @"tests timed out");
        puts("Apple Music identity tests passed");
    }
    return 0;
}
