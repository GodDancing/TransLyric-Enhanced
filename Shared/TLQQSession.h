#import <Foundation/Foundation.h>

/// Uses QQ Music Cookie credentials entered in Settings.
/// Credential values must never appear in diagnostics or logs.
NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

BOOL TLQQSessionUseLoggedInAPI(void);
NSString * _Nullable TLQQSessionUin(void);
NSString * _Nullable TLQQSessionQMKeyst(void);
NSString * _Nullable TLQQSessionCookieHeader(void);
NSString * _Nullable TLQQSessionBuildCookieHeader(NSString * _Nullable uin,
                                                  NSString * _Nullable qmKeyst);
BOOL TLQQSessionSaveCredentials(BOOL useLoggedInAPI,
                                NSString *uin,
                                NSString *qmKeyst,
                                NSError * _Nullable * _Nullable error);

/// Builds a POST request for u.y.qq.com DoSearchForQQMusicDesktop.
/// When `cookieHeader` is nil or empty, sends an anonymous request.
NSMutableURLRequest * _Nullable TLQQSessionDesktopSearchRequest(NSString *query,
                                                                NSUInteger limit,
                                                                NSString * _Nullable cookieHeader,
                                                                NSTimeInterval timeout);

/// Extracts song dictionaries from a DoSearchForQQMusicDesktop JSON response.
/// Returns nil if the response structure is invalid or returns a non-zero code.
NSArray<NSDictionary *> * _Nullable TLQQSessionDesktopSearchSongsFromJSON(
    id _Nullable root,
    NSInteger * _Nullable outTopCode,
    NSInteger * _Nullable outReqCode);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
