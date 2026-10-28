#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

NSDictionary *TLReadNowPlayingMetadata(void);
void TLInstallDiagnosticsMenuHook(void);
void TLWriteCurrentDiagnosticsSnapshot(void);

#ifdef __cplusplus
}
#endif
