#import "TLQQSession.h"
#import "TLConstants.h"

static NSString *TLQQSessionCredentialsPath(void) {
    return [[TLPreferencesPath() stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"com.goddancing.translyric.qq-session.plist"];
}

static NSString *TLQQSessionTrim(id value) {
    return [value isKindOfClass:[NSString class]]
        ? [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
}

static NSString *TLQQSessionCleanField(NSString *raw, NSString *prefix) {
    NSString *trimmed = TLQQSessionTrim(raw);
    if (prefix.length > 0 && [[trimmed lowercaseString] hasPrefix:[prefix lowercaseString]]) {
        trimmed = TLQQSessionTrim([trimmed substringFromIndex:prefix.length]);
    }
    while ([trimmed hasSuffix:@";"]) {
        trimmed = TLQQSessionTrim([trimmed substringToIndex:trimmed.length - 1]);
    }
    return trimmed;
}

static NSDictionary *TLQQSessionConfiguration(void) {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:TLQQSessionCredentialsPath()];
    return [dict isKindOfClass:[NSDictionary class]] ? dict : @{};
}

BOOL TLQQSessionUseLoggedInAPI(void) {
    id val = TLQQSessionConfiguration()[@"UseLoggedInAPI"];
    return [val respondsToSelector:@selector(boolValue)] ? [val boolValue] : NO;
}

NSString * _Nullable TLQQSessionUin(void) {
    NSString *value = TLQQSessionCleanField(TLQQSessionConfiguration()[@"Uin"], @"uin=");
    return value.length > 0 ? value : nil;
}

NSString * _Nullable TLQQSessionQMKeyst(void) {
    NSString *value = TLQQSessionCleanField(TLQQSessionConfiguration()[@"QMKeyst"], @"qm_keyst=");
    return value.length > 0 ? value : nil;
}

NSString * _Nullable TLQQSessionBuildCookieHeader(NSString * _Nullable uin,
                                                  NSString * _Nullable qmKeyst) {
    NSString *cleanUin = TLQQSessionCleanField(uin ?: @"", @"uin=");
    NSString *cleanKey = TLQQSessionCleanField(qmKeyst ?: @"", @"qm_keyst=");
    if (cleanUin.length == 0 || cleanKey.length == 0) {
        return nil;
    }
    NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    if ([cleanUin rangeOfCharacterFromSet:spaces].location != NSNotFound ||
        [cleanKey rangeOfCharacterFromSet:spaces].location != NSNotFound) {
        return nil;
    }
    return [NSString stringWithFormat:@"uin=%@; qm_keyst=%@", cleanUin, cleanKey];
}

NSString * _Nullable TLQQSessionCookieHeader(void) {
    if (!TLQQSessionUseLoggedInAPI()) {
        return nil;
    }
    return TLQQSessionBuildCookieHeader(TLQQSessionUin(), TLQQSessionQMKeyst());
}

BOOL TLQQSessionSaveCredentials(BOOL useLoggedInAPI,
                                NSString *uin,
                                NSString *qmKeyst,
                                NSError * _Nullable * _Nullable error) {
    NSString *cleanUin = TLQQSessionCleanField(uin, @"uin=");
    NSString *cleanKey = TLQQSessionCleanField(qmKeyst, @"qm_keyst=");
    NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];

    if ([cleanUin rangeOfCharacterFromSet:spaces].location != NSNotFound ||
        [cleanKey rangeOfCharacterFromSet:spaces].location != NSNotFound) {
        if (error) {
            *error = [NSError errorWithDomain:@"TransLyricQQCredentials"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"uin 和 qm_keyst 中不能包含空格或换行。"}];
        }
        return NO;
    }

    if (useLoggedInAPI && (cleanUin.length == 0 || cleanKey.length == 0)) {
        if (error) {
            *error = [NSError errorWithDomain:@"TransLyricQQCredentials"
                                         code:2
                                     userInfo:@{NSLocalizedDescriptionKey: @"开启「已登录（使用下方 Token）」时，必须同时填写 uin 和 qm_keyst。"}];
        }
        return NO;
    }

    NSString *path = TLQQSessionCredentialsPath();
    NSFileManager *files = [NSFileManager defaultManager];
    if (!useLoggedInAPI && cleanUin.length == 0 && cleanKey.length == 0) {
        return ![files fileExistsAtPath:path] || [files removeItemAtPath:path error:error];
    }

    NSDictionary *values = @{
        @"UseLoggedInAPI": @(useLoggedInAPI),
        @"Uin": cleanUin,
        @"QMKeyst": cleanKey,
    };
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:values
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:error];
    if (!data || ![files createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                   withIntermediateDirectories:YES
                                    attributes:nil
                                         error:error]) {
        return NO;
    }
    if (![data writeToFile:path options:NSDataWritingAtomic error:error]) {
        return NO;
    }
    return [files setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:path error:error];
}

NSMutableURLRequest * _Nullable TLQQSessionDesktopSearchRequest(NSString *query,
                                                                NSUInteger limit,
                                                                NSString * _Nullable cookieHeader,
                                                                NSTimeInterval timeout) {
    if (query.length == 0) {
        return nil;
    }
    NSUInteger count = limit > 0 ? limit : 10;
    NSDictionary *body = @{
        @"comm": @{@"ct": @19, @"cv": @2111},
        @"req": @{
            @"module": @"music.search.SearchCgiService",
            @"method": @"DoSearchForQQMusicDesktop",
            @"param": @{
                @"grp": @1,
                @"num_per_page": @(count),
                @"page_num": @1,
                @"query": query,
                @"search_type": @0,
            },
        },
    };
    NSData *payload = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    if (!payload) {
        return nil;
    }
    NSURL *URL = [NSURL URLWithString:@"https://u.y.qq.com/cgi-bin/musicu.fcg"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = timeout > 0 ? timeout : 6.0;
    request.HTTPBody = payload;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
    [request setValue:@"QQMusic/2111" forHTTPHeaderField:@"User-Agent"];
    if (cookieHeader.length > 0) {
        [request setValue:cookieHeader forHTTPHeaderField:@"Cookie"];
    }
    return request;
}

NSArray<NSDictionary *> * _Nullable TLQQSessionDesktopSearchSongsFromJSON(
    id _Nullable root,
    NSInteger * _Nullable outTopCode,
    NSInteger * _Nullable outReqCode) {
    if (outTopCode) *outTopCode = NSIntegerMin;
    if (outReqCode) *outReqCode = NSIntegerMin;
    if (![root isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *dict = root;
    NSInteger topCode = [dict[@"code"] respondsToSelector:@selector(integerValue)]
        ? [dict[@"code"] integerValue] : -1;
    if (outTopCode) *outTopCode = topCode;

    id reqObj = dict[@"req"];
    if (![reqObj isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *req = reqObj;
    NSInteger reqCode = [req[@"code"] respondsToSelector:@selector(integerValue)]
        ? [req[@"code"] integerValue] : -1;
    if (outReqCode) *outReqCode = reqCode;

    if (topCode != 0 || reqCode != 0) {
        return nil;
    }
    id dataObj = req[@"data"];
    if (![dataObj isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    id bodyObj = ((NSDictionary *)dataObj)[@"body"];
    if (![bodyObj isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    id songObj = ((NSDictionary *)bodyObj)[@"song"];
    if (![songObj isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    id listObj = ((NSDictionary *)songObj)[@"list"];
    return [listObj isKindOfClass:[NSArray class]] ? listObj : @[];
}
