#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "../Shared/TLAppleLyricsSession.h"

static NSString *TestPreferencesPath;
NSString *TLPreferencesPath(void) { return TestPreferencesPath; }

// Exercise settings persistence with dummy values; no live account or network.
static NSUInteger FinishedRequests;
@interface AppleSessionTestProtocol : NSURLProtocol
@end
@implementation AppleSessionTestProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    FinishedRequests++;
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL
        statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:[@"{}" dataUsingEncoding:NSUTF8StringEncoding]];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading {}
@end

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        TestPreferencesPath = [directory stringByAppendingPathComponent:@"preferences.plist"];
        NSCAssert(!TLAppleLyricsAuthorizationToken() && !TLAppleLyricsMediaUserToken(), @"fresh install has no embedded credentials");
        NSCAssert(TLAppleLyricsSaveCredentials(@"  Bearer dummy-development-credential  ",
            @"dummy-music-user-credential", @"CN", NULL), @"manual save succeeds");
        BOOL configured = YES;
        NSString *path = [directory stringByAppendingPathComponent:@"com.goddancing.translyric.apple-session.plist"];
        NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
        NSCAssert([attributes[NSFilePosixPermissions] unsignedIntegerValue] == 0600, @"credential file is private");
        NSCAssert(!TLAppleLyricsSaveCredentials(@"invalid\nheader", @"dummy", @"cn", NULL), @"reject embedded newlines");
        NSCAssert(!TLAppleLyricsSaveCredentials(@"dummy", @"", @"cn", NULL), @"reject incomplete credentials");
        NSCAssert(!TLAppleLyricsSaveCredentials(@"dummy", @"dummy", @"../cn", NULL), @"reject invalid storefront");
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.protocolClasses = @[AppleSessionTestProtocol.class];
        config.HTTPAdditionalHeaders = @{@"Authorization": @"Bearer unrelated-native-token",
                                        @"Media-User-Token": @"unrelated-native-user-token"};
        NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
        Method method = class_getInstanceMethod(session.class, @selector(dataTaskWithRequest:completionHandler:));
        IMP before = method_getImplementation(method);
        NSDictionary *status = TLAppleLyricsSessionDiagnostics();
        NSCAssert(![status[@"automaticCaptureEnabled"] boolValue], @"automatic interception disabled");
        NSCAssert([status[@"bearerAvailable"] boolValue] == configured &&
                  [status[@"mediaTokenAvailable"] boolValue] == configured, @"configured availability");
        if (configured) {
            NSCAssert([TLAppleLyricsAuthorizationToken() isEqual:@"Bearer dummy-development-credential"], @"configured bearer");
            NSCAssert([TLAppleLyricsMediaUserToken() isEqual:@"dummy-music-user-credential"], @"configured user token");
            NSCAssert([TLAppleLyricsStorefront() isEqual:@"cn"], @"configured storefront");
        } else {
            NSCAssert(!TLAppleLyricsAuthorizationToken() && !TLAppleLyricsMediaUserToken(), @"no invented credentials");
            NSCAssert(!TLAppleLyricsStorefront(), @"no invented storefront");
        }
        NSCAssert(![status.description containsString:@"dummy"] &&
                  ![status.description containsString:@"unrelated-native"], @"diagnostics redact credentials");
        NSCAssert(method_getImplementation(method) == before, @"credential lookup does not replace network methods");

        NSURL *url = [NSURL URLWithString:@"https://amp-api.music.apple.com/v1/catalog/cn/songs/123"];
        __block BOOL completed = NO;
        NSURLSessionDataTask *task = [session dataTaskWithRequest:[NSURLRequest requestWithURL:url]
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                NSCAssert(!error && data.length > 0, @"native request completes normally");
                completed = YES;
            }];
        IMP resume = class_getMethodImplementation(task.class, @selector(resume));
        [task resume];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
        while (!completed && deadline.timeIntervalSinceNow > 0) {
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        NSCAssert(completed && FinishedRequests == 1, @"exactly one original request");
        NSCAssert(class_getMethodImplementation(task.class, @selector(resume)) == resume, @"resume is unchanged");
        NSCAssert([TLAppleLyricsSessionDiagnostics() isEqual:status], @"native requests cannot capture or overwrite credentials");
        [session finishTasksAndInvalidate];
        NSCAssert(TLAppleLyricsSaveCredentials(@"", @"", @"", NULL), @"clear saved credentials");
        NSCAssert(!TLAppleLyricsAuthorizationToken() && !TLAppleLyricsMediaUserToken(), @"cleared credentials take effect immediately");
        NSCAssert(![NSFileManager.defaultManager fileExistsAtPath:path], @"clear removes secret file");
        [NSFileManager.defaultManager removeItemAtPath:directory error:NULL];
        NSLog(@"PASS desktop web credentials configured=%d; native networking unchanged", configured);
    }
    return 0;
}
