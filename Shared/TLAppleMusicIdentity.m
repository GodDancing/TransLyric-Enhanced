#import "TLAppleMusicIdentity.h"

// KVC boxes scalar getters such as universalStore.adamID. Calling those
// getters as object-returning objc_msgSend functions is not ABI-safe.
static id TLAppleIdentityValue(id object, NSString *key) {
    @try {
        return [object valueForKey:key];
    } @catch (NSException *exception) {
        return nil;
    }
}

@implementation TLAppleMusicIdentity

+ (NSString *)catalogIDFromValue:(id)value {
    NSString *text = [value isKindOfClass:NSString.class] ? value :
        ([value isKindOfClass:NSNumber.class] ? [value stringValue] : nil);
    if (text.length == 0) return nil;
    NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:
                                  @"0123456789"] invertedSet];
    if ([text rangeOfCharacterFromSet:nonDigits].location == NSNotFound &&
        text.length <= 19 && text.longLongValue > 0) return text;

    NSURLComponents *url = [NSURLComponents componentsWithString:text];
    NSString *host = url.host.lowercaseString;
    if (![host isEqualToString:@"music.apple.com"] &&
        ![host isEqualToString:@"itunes.apple.com"]) return nil;
    for (NSURLQueryItem *item in url.queryItems) {
        if ([item.name isEqualToString:@"i"] && item.value.length > 0 &&
            [item.value rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
            return [self catalogIDFromValue:item.value];
        }
    }
    if ([url.path hasPrefix:@"/song/"] || [url.path containsString:@"/song/"]) {
        return [self catalogIDFromValue:url.path.lastPathComponent];
    }
    return nil; // Album, library, opaque vendor and persistent IDs are not song IDs.
}

+ (NSString *)catalogIDFromSong:(id)song {
    NSArray *paths = @[
        @[@"identifiers", @"universalStore", @"subscriptionAdamID"],
        @[@"identifiers", @"universalStore", @"adamID"],
        @[@"identifiers", @"universalStore", @"purchasedAdamID"],
        @[@"identifiers", @"universalStore", @"storeID"],
        @[@"identifiers", @"storeID"], @[@"storeID"], @[@"storeIDString"]
    ];
    for (NSArray *path in paths) {
        id value = song;
        for (NSString *key in path) {
            value = TLAppleIdentityValue(value, key);
            if (!value) break;
        }
        NSString *candidate = [self catalogIDFromValue:value];
        if (candidate) return candidate;
    }
    return nil;
}

+ (NSString *)catalogIDFromNowPlayingInfo:(NSDictionary *)info {
    if (![info isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *key in @[@"kMRMediaRemoteNowPlayingInfoStoreIdentifier",
                            @"kMRMediaRemoteNowPlayingInfoPlaybackStoreID",
                            @"kMRMediaRemoteNowPlayingInfoiTunesStoreIdentifier",
                            @"MPNowPlayingInfoPropertyPlaybackStoreID",
                            @"MPNowPlayingInfoPropertyExternalContentIdentifier",
                            @"kMRMediaRemoteNowPlayingInfoExternalContentIdentifier",
                            @"playbackStoreID", @"storeID", @"externalContentIdentifier"]) {
        NSString *candidate = [self catalogIDFromValue:info[key]];
        if (candidate) return candidate;
    }
    return nil;
}

@end
