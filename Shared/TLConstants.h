#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

// Preference domain shared with PreferenceLoader.
extern NSString * const TLPrefDomain;

/// Human-readable module version shown at the bottom of the Settings panel.
extern NSString * const TLModuleVersion;
NSString *TLModuleBuildTimestamp(void);

// Preference keys. EnabledRecord keeps the original key name for compatibility.
extern NSString * const TLKeyEnabled;
extern NSString * const TLKeyDebugLogging;
extern NSString * const TLKeySkipChinese;
extern NSString * const TLKeyForceUnmute;
extern NSString * const TLKeyInjectionMode;
extern NSString * const TLKeyInjectionStrategy;
extern NSString * const TLKeyTranslationStyle;
extern NSString * const TLKeyTranslationType;
extern NSString * const TLKeyBackgroundStyle;
extern NSString * const TLKeyLineTranslationStyle;
extern NSString * const TLKeyNativeInjection;
extern NSString * const TLKeyNativeMode;
extern NSString * const TLKeyViewLayerTranslation;
extern NSString * const TLKeyTranslationSource;
extern NSString * const TLKeyFastTranslationSearch;
extern NSString * const TLKeyTTMLSource;
extern NSString * const TLKeyPreloadUpcoming;
extern NSString * const TLKeyPrefetchNextTrackLyrics;
extern NSString * const TLKeyReplaceLowQualityLyrics;

// Injection modes.
extern NSString * const TLModeObserve;
extern NSString * const TLModeIdentity;
extern NSString * const TLModePlaceholder;

// Placeholder strategies.
extern NSString * const TLStrategySameP;
extern NSString * const TLStrategyNewP;
extern NSString * const TLStrategyText;
extern NSString * const TLStrategyTranslations;

extern NSString * const TLStylePlain;
extern NSString * const TLStyleSmall;
extern NSString * const TLStyleGray;
extern NSString * const TLStyleBackground;

extern NSString * const TLLineStyleOff;
extern NSString * const TLLineStyleWordBGLine;
extern NSString * const TLLineStyleWordBG;

extern NSString * const TLTypeSubtitle;
extern NSString * const TLTypeReplacement;
extern NSString * const TLTypeNone;

extern NSString * const TLNativeModeAppend;
extern NSString * const TLNativeModeBackground;

extern NSString * const TLPlaceholderText;

// Darwin notifications used to bridge the Music process and the Settings panel.
extern NSString * const TLDumpNotification;
extern NSString * const TLDumpDoneNotification;
extern NSString * const TLClearNotification;
extern NSString * const TLMatchDiagnosticsNotification;

// Log file candidates, in priority order. Both the tweak and the preference
// bundle use the same list; the tweak writes to the first writable path and
// the panel reads the first readable one.
NSArray<NSString *> *TLLogCandidatePaths(void);
NSString * _Nullable TLFirstReadableLogPath(void);
NSString * _Nullable TLFirstWritableLogPath(void);
BOOL TLClearLogFiles(void);

// Translation cache written by the tweak. Every file here is regenerable:
// deleting the directory is safe and the next playback fetches it again.
// Both the tweak and the Settings panel use these helpers so they always
// agree on the same path.
extern NSString * const TLTranslationCacheClearNotification;
extern NSString * const TLTranslationCacheClearDoneNotification;
extern NSString * const TLTrackCacheUpdatedNotification;
NSArray<NSString *> *TLTranslationCacheCandidateDirectories(void);
NSString * _Nullable TLTranslationCacheDirectory(void);
unsigned long long TLTranslationCacheSizeBytes(void);
NSUInteger TLTranslationCacheFileCount(void);
BOOL TLClearTranslationCache(void);

/// Shared preference plist path, resolved through roothide's jbroot().
NSString *TLPreferencesPath(void);
BOOL TLPreferenceBool(NSString *key, BOOL fallback);
BOOL TLLoggingEnabled(void);
void TLInvalidateLoggingEnabledCache(void);

// Persistent preload diagnostics. Unlike the in-memory ring buffer, this
// file survives Music restarts and is capped at 1 MB (trimmed to 512 KB).
void TLAppendPreloadLog(NSString *message);
NSString * _Nullable TLReadPreloadLog(void);
BOOL TLClearPreloadLog(void);
NSString *TLPreloadLogPath(void);

/// Focused match diagnostics. Appends a `match.trace ...` line to the
/// persistent preload log; used by the temporary diagnostic build only.
void TLMatchTrace(NSString *format, ...);

// Sandbox-safe fallback channel: the tweak mirrors the snapshot into the
// Music app's own preference domain, which cfprefsd brokers across processes.
extern NSString * const TLHostPrefsDomain;
extern NSString * const TLSnapshotPrefKey;
extern NSString * const TLMatchDiagnosticsPrefKey;
extern NSString * const TLNowPlayingSnapshotPrefKey;
BOOL TLWriteSnapshotToHostPrefs(NSString *text);
void TLClearHostPrefsSnapshot(void);
BOOL TLWriteMatchDiagnosticsToHostPrefs(NSString *text);
NSString * _Nullable TLReadMatchDiagnosticsFromHostPrefs(void);
BOOL TLWriteNowPlayingSnapshotToHostPrefs(NSDictionary *snapshot);
NSDictionary * _Nullable TLReadNowPlayingSnapshotFromHostPrefs(void);

// Returns whichever snapshot (file or cfprefs) has the newest "# seq:" line.
NSString * _Nullable TLReadLatestSnapshot(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
