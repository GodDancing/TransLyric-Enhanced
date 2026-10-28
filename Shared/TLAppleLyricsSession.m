#import "TLAppleLyricsSession.h"
#import "TLConstants.h"

// A separate local preferences file avoids embedding credentials in the tweak
// and avoids unrelated PreferenceLoader writes overwriting them.
static NSString *TLAppleLyricsCredentialsPath(void) {
    return [[TLPreferencesPath() stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"com.goddancing.translyric.apple-session.plist"];
}

static NSString *TLAppleLyricsTrim(id value) {
    return [value isKindOfClass:NSString.class]
        ? [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
}

static NSDictionary *TLAppleLyricsConfiguration(void) {
    return [NSDictionary dictionaryWithContentsOfFile:TLAppleLyricsCredentialsPath()] ?: @{};
}

static NSString *TLAppleLyricsValidStorefront(id value) {
    NSString *country = [TLAppleLyricsTrim(value) lowercaseString];
    NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
                               @"abcdefghijklmnopqrstuvwxyz"] invertedSet];
    return country.length == 2 && [country rangeOfCharacterFromSet:invalid].location == NSNotFound
        ? country : nil;
}

NSString *TLAppleLyricsAuthorizationToken(void) {
    NSString *value = TLAppleLyricsTrim(TLAppleLyricsConfiguration()[@"DeveloperToken"]);
    return value.length ? [@"Bearer " stringByAppendingString:value] : nil;
}

NSString *TLAppleLyricsMediaUserToken(void) {
    NSString *value = TLAppleLyricsTrim(TLAppleLyricsConfiguration()[@"MediaUserToken"]);
    return value.length ? value : nil;
}

NSString *TLAppleLyricsStorefront(void) {
    return TLAppleLyricsValidStorefront(TLAppleLyricsConfiguration()[@"Storefront"]);
}

BOOL TLAppleLyricsSaveCredentials(NSString *developerToken, NSString *mediaUserToken,
                                  NSString *storefront, NSError **error) {
    NSString *developer = TLAppleLyricsTrim(developerToken);
    if ([developer.lowercaseString hasPrefix:@"bearer "]) {
        developer = TLAppleLyricsTrim([developer substringFromIndex:7]);
    }
    NSString *user = TLAppleLyricsTrim(mediaUserToken);
    NSString *path = TLAppleLyricsCredentialsPath();
    NSFileManager *files = NSFileManager.defaultManager;
    if (!developer.length && !user.length) {
        return ![files fileExistsAtPath:path] || [files removeItemAtPath:path error:error];
    }
    NSString *country = TLAppleLyricsValidStorefront(storefront);
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    if (!developer.length || !user.length || !country ||
        [developer rangeOfCharacterFromSet:spaces].location != NSNotFound ||
        [user rangeOfCharacterFromSet:spaces].location != NSNotFound) {
        if (error) *error = [NSError errorWithDomain:@"TransLyricAppleCredentials" code:1
            userInfo:@{NSLocalizedDescriptionKey:@"请填写两个完整 Token 和两位账号地区代码；Token 内不能有空格或换行。"}];
        return NO;
    }
    NSDictionary *values = @{@"DeveloperToken":developer, @"MediaUserToken":user, @"Storefront":country};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:values
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data || ![files createDirectoryAtPath:[path stringByDeletingLastPathComponent]
        withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    if (![data writeToFile:path options:NSDataWritingAtomic error:error]) return NO;
    return [files setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:path error:error];
}

NSDictionary *TLAppleLyricsSessionDiagnostics(void) {
    return @{
        @"credentialSource": @"settings",
        @"automaticCaptureEnabled": @NO,
        @"bearerAvailable": @(TLAppleLyricsAuthorizationToken().length > 0),
        @"mediaTokenAvailable": @(TLAppleLyricsMediaUserToken().length > 0),
        @"storefront": TLAppleLyricsStorefront() ?: @"",
    };
}
