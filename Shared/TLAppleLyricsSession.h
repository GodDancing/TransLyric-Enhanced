#import <Foundation/Foundation.h>

/// Uses credentials entered in Settings. No Music requests are
/// observed or hooked. Credential values must never appear in diagnostics.
#ifdef __cplusplus
extern "C" {
#endif

NSDictionary * _Nonnull TLAppleLyricsSessionDiagnostics(void);
NSString * _Nullable TLAppleLyricsAuthorizationToken(void);
NSString * _Nullable TLAppleLyricsMediaUserToken(void);
NSString * _Nullable TLAppleLyricsStorefront(void);
BOOL TLAppleLyricsSaveCredentials(NSString * _Nonnull developerToken,
                                  NSString * _Nonnull mediaUserToken,
                                  NSString * _Nonnull storefront,
                                  NSError * _Nullable * _Nullable error);

#ifdef __cplusplus
}
#endif
