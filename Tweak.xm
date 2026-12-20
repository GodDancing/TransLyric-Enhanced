#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <AVFoundation/AVFoundation.h>
#import <AVFoundation/AVPlayer.h>
#import <CoreMedia/CoreMedia.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <unistd.h>
#include <string.h>
#include <stdlib.h>
#include <stdarg.h>
#include <math.h>
#include <substrate.h>
#include <roothide.h>

#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>

#import "Shared/TLConstants.h"
#import "Shared/TLLogStore.h"
#import "Shared/TLTTML.h"
#import "Shared/TLTTMLBuilder.h"
#import "Shared/TLTranslator.h"
#import "Shared/TLAlbumResolver.h"
#import "Shared/TLDiagnostics.h"
#import "Shared/TLReservePolicy.h"
#import "Shared/TLAppleLyricsSession.h"
#import "Shared/TLAppleMusicIdentity.h"
#import "Shared/TLSongCacheManager.h"

@interface TLNativeAnimationInspector : NSObject
+ (NSArray<NSObject *> *)currentAnimatorsForController:(NSObject *)controller;
+ (BOOL)removeInactiveAnimatorsForController:(NSObject *)controller expectedAnimators:(NSArray<NSObject *> *)expected;
@end

// MARK: - MediaRemote

typedef void (*TLMediaRemoteGetNowPlayingInfo)(dispatch_queue_t queue, void (^block)(CFDictionaryRef info));
static dispatch_queue_t TLMediaRemoteCallbackQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.goddancing.translyric.mediaremote", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static TLMediaRemoteGetNowPlayingInfo TLGetNowPlayingInfo = NULL;
static CFStringRef TLNowPlayingTitleKey = NULL;
static CFStringRef TLNowPlayingArtistKey = NULL;
static CFStringRef TLNowPlayingDurationKey = NULL;
static CFStringRef TLNowPlayingStoreIDKey = NULL;
static CFStringRef TLNowPlayingElapsedKey = NULL;
static CFStringRef TLNowPlayingRateKey = NULL;

static void TLLoadMediaRemote(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        if (!handle) {
            NSLog(@"[TransLyricEnhanced] MediaRemote dlopen failed");
            return;
        }
        TLGetNowPlayingInfo = (TLMediaRemoteGetNowPlayingInfo)dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
        CFStringRef *title = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoTitle");
        CFStringRef *artist = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoArtist");
        CFStringRef *duration = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoDuration");
        CFStringRef *elapsed = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoElapsedTime");
        CFStringRef *rate = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoPlaybackRate");
        CFStringRef *storeID = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoiTunesStoreID");
        if (!storeID) {
            storeID = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoStoreID");
        }
        if (title) {
            TLNowPlayingTitleKey = *title;
        }
        if (artist) {
            TLNowPlayingArtistKey = *artist;
        }
        if (duration) {
            TLNowPlayingDurationKey = *duration;
        }
        if (storeID) {
            TLNowPlayingStoreIDKey = *storeID;
        }
        if (elapsed) TLNowPlayingElapsedKey = *elapsed;
        if (rate) TLNowPlayingRateKey = *rate;
        NSLog(@"[TransLyricEnhanced] MediaRemote symbols: get=%p title=%p artist=%p duration=%p storeID=%p",
              TLGetNowPlayingInfo, TLNowPlayingTitleKey, TLNowPlayingArtistKey,
              TLNowPlayingDurationKey, TLNowPlayingStoreIDKey);
    });
}

// MARK: - Settings

@interface TLSettings : NSObject
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL debugLogging;
@property (nonatomic, assign) BOOL skipChinese;
@property (nonatomic, assign) BOOL forceUnmute;
@property (nonatomic, assign) BOOL nativeInjection;
@property (nonatomic, assign) BOOL viewLayerTranslation;
@property (nonatomic, assign) BOOL backgroundStyle;
@property (nonatomic, assign) BOOL replaceLowQualityLyrics;
@property (nonatomic, assign) BOOL prefetchNextTrackLyrics;
@property (nonatomic, copy) NSString *nativeMode;
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, copy) NSString *strategy;
@property (nonatomic, copy) NSString *translationStyle;
@property (nonatomic, copy) NSString *translationType;
@property (nonatomic, copy) NSString *ttmlSource;
@property (nonatomic, copy) NSString *lineTranslationStyle;
+ (instancetype)current;
@end

@implementation TLSettings

+ (NSString *)preferencePath {
    return TLPreferencesPath();
}

+ (instancetype)current {
    TLSettings *settings = [[TLSettings alloc] init];

    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:[self preferencePath]];
    if (!prefs) {
        prefs = @{};
    }

    id value = prefs[TLKeyEnabled];
    settings.enabled = value ? [value boolValue] : NO;

    value = prefs[TLKeyDebugLogging];
    settings.debugLogging = value ? [value boolValue] : NO;

    value = prefs[TLKeySkipChinese];
    settings.skipChinese = value ? [value boolValue] : YES;

    value = prefs[TLKeyForceUnmute];
    settings.forceUnmute = value ? [value boolValue] : NO;

    value = prefs[TLKeyNativeInjection];
    settings.nativeInjection = value ? [value boolValue] : NO;

    value = prefs[TLKeyViewLayerTranslation];
    settings.viewLayerTranslation = value ? [value boolValue] : NO;

    value = prefs[TLKeyBackgroundStyle];
    settings.backgroundStyle = value ? [value boolValue] : NO;

    value = prefs[TLKeyReplaceLowQualityLyrics];
    settings.replaceLowQualityLyrics = value ? [value boolValue] : YES;

    value = prefs[TLKeyPrefetchNextTrackLyrics];
    settings.prefetchNextTrackLyrics = value ? [value boolValue] : YES;

    id ttmlSourceValue = prefs[TLKeyTTMLSource];
    NSString *ttmlSource = [ttmlSourceValue isKindOfClass:NSString.class] ? ttmlSourceValue : @"auto";
    settings.ttmlSource = [@[@"auto", @"apple", @"netease", @"qq"] containsObject:ttmlSource]
        ? ttmlSource : @"auto";

    id lineStyleValue = prefs[TLKeyLineTranslationStyle];
    NSString *lineStyle = [lineStyleValue isKindOfClass:NSString.class] ? lineStyleValue : TLLineStyleWordBGLine;
    settings.lineTranslationStyle = [@[TLLineStyleOff, TLLineStyleWordBGLine, TLLineStyleWordBG] containsObject:lineStyle]
        ? lineStyle : TLLineStyleWordBGLine;

    NSString *nativeMode = prefs[TLKeyNativeMode];
    settings.nativeMode = nativeMode.length > 0 ? nativeMode : TLNativeModeBackground;

    NSString *mode = prefs[TLKeyInjectionMode];
    settings.mode = mode.length > 0 ? mode : TLModeObserve;

    NSString *strategy = prefs[TLKeyInjectionStrategy];
    settings.strategy = strategy.length > 0 ? strategy : TLStrategyText;

    NSString *style = prefs[TLKeyTranslationStyle];
    settings.translationStyle = style.length > 0 ? style : TLStylePlain;

    NSString *type = prefs[TLKeyTranslationType];
    settings.translationType = type.length > 0 ? type : TLTypeSubtitle;

    // Stable configuration: the TTML "text" strategy with plain styling is
    // the only combination verified not to break line structure on iOS 16.5.
    // All later experiments (translations node, native model injection,
    // view-layer overlay) are disabled in this build.
    settings.mode = TLModePlaceholder;
    settings.strategy = TLStrategyText;
    settings.translationStyle = settings.backgroundStyle ? TLStyleBackground : TLStylePlain;
    settings.nativeInjection = NO;
    settings.viewLayerTranslation = NO;

    return settings;
}

@end

// MARK: - Helpers

static unsigned long TLCallCounter = 0;

static void TLInstallViewLayerHooks(void);
static void TLInstallStaticLyricsHooks(void);
static void TLDumpWindowTree(NSString *reason);
static BOOL TLDebugLoggingCached(void);
static void TLLogLyricsModel(id lyrics, NSString *source);
static void TLPreloadUpcomingFromResponse(id response);
static NSString *TLClipString(NSString *string, NSUInteger limit);
static id TLReadObjectIvar(id object, const char *name);
static id TLSafeValueForKey(id object, NSString *key);
static void TLRegisterQueuePlayer(AVQueuePlayer *player);
static void TLScheduleQueuePrefetchCheck(NSString *trigger);
static void TLResetQueuePrefetchCache(void);
static void TLInstallQueuePrefetchHooks(void);

static unsigned long TLDiagSeq = 0;
static const BOOL TLDiagMinimal = YES;

/// Start time of the first lyric line (the intro length) for the current
/// song, taken from the parsed MSVLyricsLine model.
static double TLFirstLyricStart = -1;
/// YES while the first lyric line's harmony row should be counted in its
/// height. Recomputed from the renderer's state on every tick so a seek,
/// a tap-to-jump and natural playback all take the same path.
static BOOL TLReserveActive = NO;
/// YES once the intro dots or the first lyric line has been seen. Until then
/// the reservation stays armed while the lyrics view is still being built.
static BOOL TLSawIntroOrFirstLine = NO;
/// The first lyric line view whose harmony row is reserved.
static __weak UIView *TLReservedLineView = nil;
/// The next lyric line after a visible mid-song instrumental row.
static __weak UIView *TLInterludeReservedLineView = nil;
static BOOL TLInterludeReserveActive = NO;
static __weak UIView *TLInterludeLineView = nil;
static NSMapTable<UIView *, UIView *> *TLInterludePairs = nil;
static TLInterludePhase TLInterludeState = TLInterludeIdle;
static CFTimeInterval TLInterludeStableSince = 0;
static CGFloat TLInterludeLastContentOffset = 0;
static CGFloat TLInterludeLastInstrumentalY = 0;
static NSUInteger TLInterludeStableTicks = 0;
static BOOL TLInterludeLayoutPending = NO;
static BOOL TLInterludeLayoutApplied = NO;
static BOOL TLInterludeMeasuringLayout = NO;
static NSUInteger TLInterludeMeasurementCount = 0;
static BOOL TLInterludeTargetWasSelected = NO;
/// One delayed local geometry sample per transition, never a per-frame dump.
static __weak UIView *TLReserveGeometryLineView = nil;
static CFTimeInterval TLReserveGeometryDeadline = 0;
/// Bounded, read-only samples after leaving an interlude without selecting its
/// target. The independent timer can observe a stopped native display link.
static CFTimeInterval TLReserveWatchSince = 0;
static NSUInteger TLReserveWatchStep = 0;
static NSUInteger TLReserveProbeEpoch = 0;
static CFTimeInterval TLNativeDisplayLinkLastAt = 0;
static unsigned long TLNativeDisplayLinkFrames = 0;
static CFTimeInterval TLReserveRecoveryQuietSince = 0;
static __weak UIView *TLReserveRecoverySelectedLine = nil;
static CGFloat TLReserveRecoveryOffset = 0;
static unsigned long TLReserveRecoveryFrames = 0;
static NSUInteger TLReserveRecoveryAttempts = 0;
/// Height the renderer adds for a harmony lane once a line is selected: the
/// background text height plus the spec's top spacing.
static const CGFloat TLHarmonyRowSpacing = 15.0;
/// One-shot diagnostic for the playback clock.
static BOOL TLReserveTimeLogged = NO;
/// Polls the reservation state while the lyrics page is visible; the
/// renderer's display link stops when playback is paused.
static NSTimer *TLReserveTimer = nil;

static volatile int32_t TLActiveSetTTMLCount = 0;
static volatile uint64_t TLSetTTMLGeneration = 0;
static CFTimeInterval TLLastSetTTMLCallAt = 0;
static CFTimeInterval TLLastSwitchTriggerAt = 0;
static uint64_t TLSwitchTriggerSeq = 0;

static void TLDecrementActiveSetTTML(int32_t *guard) {
    (void)guard;
    __sync_sub_and_fetch(&TLActiveSetTTMLCount, 1);
}

static void TLDiag(NSString *format, ...) {
    if (!TLDebugLoggingCached()) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    unsigned long seq = __sync_fetch_and_add(&TLDiagSeq, 1) + 1;
    NSString *entry = [NSString stringWithFormat:@"DIAG#%lu t=%.3f %@",
                       seq, CACurrentMediaTime(), message];
    [[TLLogStore shared] appendEvent:entry body:nil];
    if ([message containsString:@"preload."] ||
        [message containsString:@"prefetch."] ||
        [message containsString:@"diag."] ||
        [message containsString:@"firstplay."] ||
        [message containsString:@"parser."] ||
        [message containsString:@"setTTML."] ||
        [message containsString:@"switch."] ||
        [message containsString:@"queue-range"]) {
        TLAppendPreloadLog(message);
    }
}

static NSString *TLThreadLabel(void) {
    if ([NSThread isMainThread]) {
        return @"main";
    }
    const char *label = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
    if (label && label[0] != '\0') {
        return [NSString stringWithUTF8String:label];
    }
    return @"background";
}

static NSDictionary *TLNowPlayingFromInfoCenter(void) {
    NSDictionary *info = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    return info.count > 0 ? info : nil;
}

/// Current playback position in seconds, or -1 when it cannot be read.
/// Only the now-playing info is used: MPMusicPlayerController would do a
/// synchronous XPC round trip on the main thread and can hang the player.
static double TLPlaybackElapsed(void) {
    NSNumber *value =
        TLNowPlayingFromInfoCenter()[MPNowPlayingInfoPropertyElapsedPlaybackTime];
    if ([value isKindOfClass:[NSNumber class]] && value.doubleValue >= 0) {
        return value.doubleValue;
    }
    return -1;
}

/// MPModelSong duration is often 0 on preload objects. Fill it from the
/// now-playing info so a duration-0 prefetch does not create a separate cache
/// entry or run the matcher with expectedMs=0.
static double TLResolveSongDuration(double duration) {
    if (duration > 0) {
        return duration;
    }
    NSNumber *value = [MPNowPlayingInfoCenter defaultCenter]
        .nowPlayingInfo[MPMediaItemPropertyPlaybackDuration];
    return [value isKindOfClass:[NSNumber class]] ? value.doubleValue : 0;
}

static NSString *TLAppleMusicIDFromNowPlayingInfo(NSDictionary *info) {
    if (![info isKindOfClass:NSDictionary.class]) return nil;
    if (TLNowPlayingStoreIDKey) {
        NSString *candidate = [TLAppleMusicIdentity catalogIDFromValue:
            info[(__bridge NSString *)TLNowPlayingStoreIDKey]];
        if (candidate) return candidate;
    }
    NSString *external = [TLAppleMusicIdentity catalogIDFromValue:
        info[MPNowPlayingInfoPropertyExternalContentIdentifier]];
    return external ?: [TLAppleMusicIdentity catalogIDFromNowPlayingInfo:info];
}

/// Returns now-playing metadata. Never blocks the main thread: MediaRemote
/// delivers its callback on the main queue, so waiting there would deadlock.
static NSDictionary *TLNowPlayingFromMediaRemote(NSTimeInterval timeout) {
    if (!TLGetNowPlayingInfo || [NSThread isMainThread]) {
        return nil;
    }
    __block NSDictionary *result = nil;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    TLGetNowPlayingInfo(TLMediaRemoteCallbackQueue(), ^(CFDictionaryRef info) {
        if (info) {
            result = [(__bridge NSDictionary *)info copy];
        }
        dispatch_semaphore_signal(semaphore);
    });
    dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW,
                                                     (int64_t)(timeout * NSEC_PER_SEC)));
    return result;
}

static NSDictionary *TLMetadataSnapshot = nil;
static NSTimeInterval TLMetadataSnapshotAt = 0;
static NSLock *TLMetadataLock = nil;

static void TLEnsureMetadataLock(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLMetadataLock = [[NSLock alloc] init];
    });
}

static BOOL TLIsAMLyricsLoaded(void) {
    static BOOL checked = NO;
    static BOOL loaded = NO;
    if (!checked) {
        Class itemClass = NSClassFromString(@"MPNowPlayingContentItem");
        if (itemClass) {
            loaded = [itemClass instancesRespondToSelector:NSSelectorFromString(@"amlTimerFired:")] ||
                     [itemClass instancesRespondToSelector:NSSelectorFromString(@"amlTimer")];
            checked = YES;
        }
    }
    return loaded;
}

static BOOL TLMetadataSourceIsTrusted(NSString *source) {
    return [source isEqualToString:@"MPModelSong"] ||
           [source isEqualToString:@"MPAVItem"];
}

static void TLPublishCleanNowPlayingSnapshot(NSDictionary *metadata) {
    if (![metadata isKindOfClass:[NSDictionary class]]) {
        return;
    }
    NSString *title = [metadata[@"title"] isKindOfClass:[NSString class]] ? metadata[@"title"] : @"";
    NSString *artist = [metadata[@"artist"] isKindOfClass:[NSString class]] ? metadata[@"artist"] : @"";
    if (title.length == 0) {
        return;
    }
    if (TLIsAMLyricsLoaded() && [TLSongCacheManager parseAMLyricsArtist:artist outTitle:NULL outArtist:NULL]) {
        return;
    }
    NSString *appleMusicID = [metadata[@"appleMusicID"] isKindOfClass:[NSString class]] ? metadata[@"appleMusicID"] : @"";
    NSString *album = [metadata[@"album"] isKindOfClass:[NSString class]] ? metadata[@"album"] : @"";
    double duration = [metadata[@"duration"] respondsToSelector:@selector(doubleValue)]
        ? [metadata[@"duration"] doubleValue] : 0;

    NSString *signature = [NSString stringWithFormat:@"%@|%@|%@|%@|%.0f",
                           appleMusicID, artist, title, album, duration];
    static NSString *lastPublishedSignature = nil;
    static dispatch_queue_t publishQueue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        publishQueue = dispatch_queue_create("com.goddancing.translyric.nowplaying-publish",
                                             DISPATCH_QUEUE_SERIAL);
    });
    NSDictionary *payload = @{
        @"title": [title copy],
        @"artist": [artist copy],
        @"album": [album copy],
        @"appleMusicID": [appleMusicID copy],
        @"duration": @(duration),
        @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
    };
    dispatch_async(publishQueue, ^{
        if ([lastPublishedSignature isEqualToString:signature]) {
            return;
        }
        lastPublishedSignature = signature;
        TLWriteNowPlayingSnapshotToHostPrefs(payload);
    });
}

static BOOL TLMetadataStringMatches(NSString *left, NSString *right) {
    if (left.length == 0 || right.length == 0) {
        return NO;
    }
    NSString *a = [left stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *b = [right stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return a.length > 0 && [a caseInsensitiveCompare:b] == NSOrderedSame;
}

static BOOL TLMetadataSnapshotMatches(NSDictionary *snapshot,
                                      NSString *artist, NSString *title) {
    NSString *snapshotArtist = snapshot[@"artist"];
    NSString *snapshotTitle = snapshot[@"title"];
    BOOL titleMatches = TLMetadataStringMatches(snapshotTitle, title);
    BOOL artistMatches = TLMetadataStringMatches(snapshotArtist, artist);
    if (title.length > 0 && snapshotTitle.length > 0 && !titleMatches) {
        return NO;
    }
    if (artist.length > 0 && snapshotArtist.length > 0 && !artistMatches) {
        return NO;
    }
    return titleMatches || artistMatches;
}

static BOOL TLMetadataSnapshotMatchesTrackContext(NSDictionary *snapshot,
                                                  NSString *appleMusicID,
                                                  NSString *album,
                                                  double duration,
                                                  NSString *parsedArtist) {
    if (![snapshot isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSString *snapTitle = [snapshot[@"title"] isKindOfClass:[NSString class]] ? snapshot[@"title"] : @"";
    if (snapTitle.length == 0) {
        return NO;
    }
    NSString *snapID = [snapshot[@"appleMusicID"] isKindOfClass:[NSString class]] ? snapshot[@"appleMusicID"] : @"";
    if (appleMusicID.length > 0 && snapID.length > 0) {
        return [appleMusicID isEqualToString:snapID];
    }
    double snapDuration = [snapshot[@"duration"] respondsToSelector:@selector(doubleValue)]
        ? [snapshot[@"duration"] doubleValue] : 0;
    BOOL durationCompatible = (duration <= 0 || snapDuration <= 0 || fabs(duration - snapDuration) <= 2.5);
    if (!durationCompatible) {
        return NO;
    }
    NSString *snapAlbum = [snapshot[@"album"] isKindOfClass:[NSString class]] ? snapshot[@"album"] : @"";
    if (album.length > 0 && snapAlbum.length > 0 && TLMetadataStringMatches(snapAlbum, album)) {
        return YES;
    }
    NSString *snapArtist = [snapshot[@"artist"] isKindOfClass:[NSString class]] ? snapshot[@"artist"] : @"";
    if (parsedArtist.length > 0 && snapArtist.length > 0 && TLMetadataStringMatches(snapArtist, parsedArtist)) {
        return YES;
    }
    return NO;
}

/// Strips AMLyrics' "<title> — <artist>" format when AMLyrics is loaded.
/// Prefers an exact left-to-right "<title> — " prefix match so dashes inside
/// either the title or the artist name are preserved intact.
static BOOL TLSanitizeAMLyricsArtistAndTitle(NSString * __strong *artistPtr,
                                             NSString * __strong *titlePtr) {
    if (!TLIsAMLyricsLoaded() || !artistPtr) {
        return NO;
    }
    NSString *artist = [*artistPtr isKindOfClass:[NSString class]] ? *artistPtr : @"";
    NSString *title = (titlePtr && [*titlePtr isKindOfClass:[NSString class]]) ? *titlePtr : @"";
    if (artist.length == 0) {
        return NO;
    }
    NSString *stripped = [TLSongCacheManager stripAMLyricsTitlePrefixFromArtist:artist title:title];
    if (stripped.length > 0) {
        *artistPtr = stripped;
        return YES;
    }
    NSString *parsedTitle = nil;
    NSString *parsedArtist = nil;
    if ([TLSongCacheManager parseAMLyricsArtist:artist
                                       outTitle:&parsedTitle
                                      outArtist:&parsedArtist]) {
        *artistPtr = parsedArtist;
        if (titlePtr && (title.length == 0 || !TLMetadataStringMatches(title, parsedTitle))) {
            *titlePtr = parsedTitle;
        }
        return YES;
    }
    return NO;
}

/// Seeds the metadata cache from the song model the lyrics controller already
/// holds. The first lyrics layout can run before MPNowPlayingInfoCenter is
/// populated, which used to leave the opening lines untranslated.
static void TLPrimeNowPlayingMetadata(NSString *artist, NSString *title,
                                      double duration, NSString *source) {
    if (title.length == 0 && artist.length == 0) {
        return;
    }
    TLSanitizeAMLyricsArtistAndTitle(&artist, &title);
    TLEnsureMetadataLock();
    NSDictionary *snapshot = @{
        @"artist": artist ?: @"",
        @"title": title ?: @"",
        @"duration": @(duration),
        @"source": source ?: @"primed",
    };
    [TLMetadataLock lock];
    // Layout callbacks refresh metadata repeatedly. Preserve the identity
    // only when it belongs to this same track; clear it on a song change.
    if (TLMetadataSnapshotMatches(TLMetadataSnapshot, artist, title)) {
        NSMutableDictionary *merged = [snapshot mutableCopy];
        for (NSString *key in @[@"appleMusicID", @"album", @"trackNumber"]) {
            if (TLMetadataSnapshot[key]) merged[key] = TLMetadataSnapshot[key];
        }
        snapshot = merged;
    }
    TLMetadataSnapshot = snapshot;
    TLMetadataSnapshotAt = [NSDate timeIntervalSinceReferenceDate];
    [TLMetadataLock unlock];
    TLPublishCleanNowPlayingSnapshot(snapshot);
}

/// Adds the Apple Music identity fields used by the match diagnostics.
static void TLPrimeNowPlayingIdentity(NSString *appleMusicID, NSString *album,
                                      NSNumber *trackNumber) {
    TLEnsureMetadataLock();
    [TLMetadataLock lock];
    NSMutableDictionary *snapshot = [TLMetadataSnapshot mutableCopy]
        ?: [NSMutableDictionary dictionary];
    if (appleMusicID.length > 0) {
        snapshot[@"appleMusicID"] = appleMusicID;
    }
    if (album.length > 0) {
        snapshot[@"album"] = album;
    }
    if (trackNumber) {
        snapshot[@"trackNumber"] = trackNumber;
    }
    TLMetadataSnapshot = snapshot;
    TLMetadataSnapshotAt = [NSDate timeIntervalSinceReferenceDate];
    [TLMetadataLock unlock];
    TLPublishCleanNowPlayingSnapshot(snapshot);
}

static NSDictionary *TLMetadataFromTrackedPlayer(NSString *preferredAppleMusicID);
static double TLDurationFromTrackedPlayer(NSString *artist, NSString *title,
                                          NSString *appleMusicID);

/// Artist / title / duration for the current song. MPNowPlayingInfoCenter is
/// cheap and always on the main thread; MediaRemote is only used as a
/// fallback off the main thread. The result is cached briefly because the
/// non-streaming label path asks for it once per visible line.
NSDictionary *TLReadNowPlayingMetadata(void) {
    TLEnsureMetadataLock();

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    [TLMetadataLock lock];
    NSDictionary *snapshot = TLMetadataSnapshot;
    NSTimeInterval age = now - TLMetadataSnapshotAt;
    [TLMetadataLock unlock];

    BOOL amLyricsActive = TLIsAMLyricsLoaded();

    // Fast path on the main thread when AMLyrics is active: avoid repeated
    // reflection into AVQueuePlayer/MPAVItem on every MusicTextContentView
    // layout pass while the same track is still playing.
    if (amLyricsActive && [NSThread isMainThread] && snapshot && age < 0.5 &&
        TLMetadataSourceIsTrusted(snapshot[@"source"])) {
        NSDictionary *centerInfo = TLNowPlayingFromInfoCenter();
        NSString *centerID = TLAppleMusicIDFromNowPlayingInfo(centerInfo);
        NSString *snapID = [snapshot[@"appleMusicID"] isKindOfClass:[NSString class]] ? snapshot[@"appleMusicID"] : @"";
        if (centerID.length == 0 || snapID.length == 0 || [centerID isEqualToString:snapID]) {
            return snapshot;
        }
    }

    NSString *artist = nil;
    NSString *title = nil;
    NSString *source = @"none";
    NSNumber *duration = nil;
    NSString *appleMusicID = nil;
    NSString *album = nil;

    NSDictionary *info = nil;
    BOOL resolvedFromPlayerFastPath = NO;
    if (amLyricsActive && ![NSThread isMainThread]) {
        NSDictionary *centerInfo = TLNowPlayingFromInfoCenter();
        NSString *centerID = TLAppleMusicIDFromNowPlayingInfo(centerInfo);
        NSDictionary *playerMeta = TLMetadataFromTrackedPlayer(centerID);
        NSString *playerTitle = [playerMeta[@"title"] isKindOfClass:[NSString class]] ? playerMeta[@"title"] : @"";
        if (playerTitle.length > 0) {
            title = playerTitle;
            artist = [playerMeta[@"artist"] isKindOfClass:[NSString class]] ? playerMeta[@"artist"] : @"";
            album = [playerMeta[@"album"] isKindOfClass:[NSString class]] && [playerMeta[@"album"] length] > 0
                ? playerMeta[@"album"] : centerInfo[MPMediaItemPropertyAlbumTitle];
            appleMusicID = [playerMeta[@"appleMusicID"] isKindOfClass:[NSString class]] && [playerMeta[@"appleMusicID"] length] > 0
                ? playerMeta[@"appleMusicID"] : centerID;
            duration = [playerMeta[@"duration"] respondsToSelector:@selector(doubleValue)] && [playerMeta[@"duration"] doubleValue] > 0
                ? playerMeta[@"duration"] : centerInfo[MPMediaItemPropertyPlaybackDuration];
            source = @"MPAVItem";
            resolvedFromPlayerFastPath = YES;
        }
    }
    // On the background queue used by MPModelLyrics -setTTML:, MediaRemote is
    // the freshest identity during a song transition. Reading the short-lived
    // model snapshot first can combine the new TTML with the previous song.
    if (!resolvedFromPlayerFastPath && ![NSThread isMainThread]) {
        info = TLNowPlayingFromMediaRemote(0.3);
        if (info) {
            appleMusicID = TLAppleMusicIDFromNowPlayingInfo(info);
            album = info[@"kMRMediaRemoteNowPlayingInfoAlbum"];
            if (TLNowPlayingArtistKey) {
                artist = info[(__bridge NSString *)TLNowPlayingArtistKey];
            }
            if (TLNowPlayingTitleKey) {
                title = info[(__bridge NSString *)TLNowPlayingTitleKey];
            }
            if (TLNowPlayingDurationKey) {
                duration = info[(__bridge NSString *)TLNowPlayingDurationKey];
            }
            source = @"MediaRemote";
        }
    }
    if (!resolvedFromPlayerFastPath && title.length == 0 && artist.length == 0) {
        info = TLNowPlayingFromInfoCenter();
        if (info) {
            appleMusicID = TLAppleMusicIDFromNowPlayingInfo(info) ?: appleMusicID;
            artist = info[MPMediaItemPropertyArtist];
            title = info[MPMediaItemPropertyTitle];
            duration = info[MPMediaItemPropertyPlaybackDuration];
            album = info[MPMediaItemPropertyAlbumTitle];
            source = @"MPNowPlayingInfoCenter";
        }
    }
    if (![artist isKindOfClass:[NSString class]]) {
        artist = @"";
    }
    if (![title isKindOfClass:[NSString class]]) {
        title = @"";
    }
    if (![duration isKindOfClass:[NSNumber class]]) {
        duration = @0;
    }
    if (![album isKindOfClass:[NSString class]]) {
        album = nil;
    }

    // AMLyrics overwrites MPNowPlayingContentItem.title with live lyric lines
    // and rewrites trackArtistName to "<Title> — <Artist>". Only run this
    // recovery when AMLyrics is actually loaded in Music.app so non-AMLyrics
    // users are never affected even if a real artist name contains " — ".
    BOOL sanitizedByAMLyricsGuard = resolvedFromPlayerFastPath;
    if (amLyricsActive && !resolvedFromPlayerFastPath) {
        NSString *parsedTitle = nil;
        NSString *parsedArtist = nil;
        BOOL hasAMLyricsArtist = [TLSongCacheManager parseAMLyricsArtist:artist
                                                                outTitle:&parsedTitle
                                                               outArtist:&parsedArtist];
        NSDictionary *playerMeta = TLMetadataFromTrackedPlayer(appleMusicID);
        NSString *playerTitle = [playerMeta[@"title"] isKindOfClass:[NSString class]] ? playerMeta[@"title"] : @"";
        if (playerTitle.length > 0) {
            title = playerTitle;
            artist = [playerMeta[@"artist"] isKindOfClass:[NSString class]] ? playerMeta[@"artist"] : @"";
            if (album.length == 0 && [playerMeta[@"album"] isKindOfClass:[NSString class]] &&
                [playerMeta[@"album"] length] > 0) {
                album = playerMeta[@"album"];
            }
            if (appleMusicID.length == 0 && [playerMeta[@"appleMusicID"] isKindOfClass:[NSString class]] &&
                [playerMeta[@"appleMusicID"] length] > 0) {
                appleMusicID = playerMeta[@"appleMusicID"];
            }
            if ([duration doubleValue] <= 0 && [playerMeta[@"duration"] doubleValue] > 0) {
                duration = playerMeta[@"duration"];
            }
            source = @"MPAVItem";
            sanitizedByAMLyricsGuard = YES;
        } else if (TLMetadataSourceIsTrusted(snapshot[@"source"]) &&
                   TLMetadataSnapshotMatchesTrackContext(snapshot, appleMusicID, album,
                                                         duration.doubleValue, parsedArtist)) {
            title = snapshot[@"title"] ?: @"";
            artist = snapshot[@"artist"] ?: @"";
            source = snapshot[@"source"] ?: @"MPModelSong";
            sanitizedByAMLyricsGuard = YES;
        } else if (hasAMLyricsArtist) {
            NSString *sanitizedArtist = artist;
            NSString *sanitizedTitle = title;
            if (TLSanitizeAMLyricsArtistAndTitle(&sanitizedArtist, &sanitizedTitle)) {
                artist = sanitizedArtist;
                title = sanitizedTitle;
            } else {
                title = parsedTitle;
                artist = parsedArtist;
            }
            source = [source stringByAppendingString:@"-AMLyrics"];
            sanitizedByAMLyricsGuard = YES;
        }
    }

    if (appleMusicID.length == 0 || album.length == 0 || [duration doubleValue] <= 0) {
        NSDictionary *centerInfo = TLNowPlayingFromInfoCenter();
        NSString *centerID = TLAppleMusicIDFromNowPlayingInfo(centerInfo);
        BOOL centerSameTrack =
            (appleMusicID.length > 0 && centerID.length > 0 && [appleMusicID isEqualToString:centerID]) ||
            (TLMetadataStringMatches(centerInfo[MPMediaItemPropertyTitle], title) &&
             TLMetadataStringMatches(centerInfo[MPMediaItemPropertyArtist], artist));
        if (centerSameTrack) {
            appleMusicID = centerID ?: appleMusicID;
            if (album.length == 0 && [centerInfo[MPMediaItemPropertyAlbumTitle] isKindOfClass:NSString.class]) {
                album = centerInfo[MPMediaItemPropertyAlbumTitle];
            }
            if ([duration doubleValue] <= 0) {
                NSNumber *centerDuration = centerInfo[MPMediaItemPropertyPlaybackDuration];
                if ([centerDuration isKindOfClass:[NSNumber class]] &&
                    centerDuration.doubleValue > 0) {
                    duration = centerDuration;
                }
            }
        }
    }

    BOOL snapshotMatches = TLMetadataSnapshotMatches(snapshot, artist, title);
    NSNumber *snapshotDuration = snapshot[@"duration"];
    if ([duration doubleValue] <= 0 && snapshotMatches &&
        [snapshotDuration isKindOfClass:[NSNumber class]] &&
        snapshotDuration.doubleValue > 0) {
        duration = snapshotDuration;
    }
    if ([duration doubleValue] <= 0) {
        double playerDuration = TLDurationFromTrackedPlayer(artist, title, appleMusicID);
        if (playerDuration > 0) {
            duration = @(playerDuration);
        }
    }

    NSMutableDictionary *result = [@{
        @"artist": artist,
        @"title": title,
        @"duration": duration,
        @"source": source,
    } mutableCopy];
    if (snapshotMatches) {
        for (NSString *key in @[@"appleMusicID", @"album", @"trackNumber"]) {
            if (snapshot[key]) {
                result[key] = snapshot[key];
            }
        }
    }
    if (appleMusicID.length > 0) {
        result[@"appleMusicID"] = appleMusicID;
    }
    if ([album isKindOfClass:NSString.class] && album.length > 0) {
        result[@"album"] = album;
    }

    [TLMetadataLock lock];
    BOOL empty = title.length == 0 && artist.length == 0;
    BOOL shouldOverwriteSnapshot = !empty &&
        (!amLyricsActive || sanitizedByAMLyricsGuard || !TLMetadataSourceIsTrusted(TLMetadataSnapshot[@"source"]));
    if (shouldOverwriteSnapshot) {
        TLMetadataSnapshot = result;
        TLMetadataSnapshotAt = now;
    }
    // MediaRemote/InfoCenter can briefly publish an empty dictionary when a
    // cached song is resumed. Keep the last confirmed identity available for
    // diagnostics and the TTML builder during that handoff window.
    BOOL usedEmptyFallback = (empty && snapshot && age <= 30.0);
    NSDictionary *finalResult = usedEmptyFallback ? snapshot : result;
    [TLMetadataLock unlock];

    if (usedEmptyFallback && ![NSThread isMainThread]) {
        TLDiag(@"diag.switch.meta-fallback reason=empty-nowplaying age=%.2fs fallbackTitle=«%@» fallbackArtist=«%@» fallbackSource=%@",
               age, TLClipString(snapshot[@"title"], 32),
               TLClipString(snapshot[@"artist"], 32),
               snapshot[@"source"] ?: @"?");
    }

    if (!empty && (!amLyricsActive || sanitizedByAMLyricsGuard)) {
        TLPublishCleanNowPlayingSnapshot(finalResult);
    }
    return finalResult;
}

static void TLLogHook(NSString *lang, BOOL chinese, NSString *mode, NSString *strategy, NSString *ttml) {
    unsigned long callNumber = __sync_fetch_and_add(&TLCallCounter, 1) + 1;

    NSMutableString *event = [NSMutableString string];
    [event appendFormat:@"setTTML#%lu lang=%@ chinese=%d thread=%@ mode=%@ strategy=%@ bytes=%lu lines=%lu",
     callNumber,
     lang ?: @"?",
     chinese ? 1 : 0,
     TLThreadLabel(),
     mode ?: @"?",
     strategy ?: @"?",
     (unsigned long)[ttml lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
     (unsigned long)[TLTTML lineCountForTTML:ttml]];

    NSDictionary *metadata = TLReadNowPlayingMetadata();
    NSString *artist = metadata[@"artist"];
    NSString *title = metadata[@"title"];
    NSString *source = metadata[@"source"] ?: @"none";

    [event appendFormat:@" artist=%@ title=%@ source=%@",
     artist ?: @"?", title ?: @"?", source];
    NSLog(@"[TransLyricEnhanced] %@", event);

    [TLLogStore shared].lastHookSummary = [NSString stringWithFormat:
        @"lang=%@ chinese=%d artist=%@ title=%@ thread=%@ mode=%@",
        lang ?: @"?", chinese ? 1 : 0, artist ?: @"?", title ?: @"?",
        TLThreadLabel(), mode ?: @"?"];

    [[TLLogStore shared] appendEvent:event body:TLDiagMinimal ? nil : ttml];
}

/// Diagnostic only: log the original x-bg text of each paragraph so we can
/// tell whether the parentheses in the final render come from the TTML itself
/// or from the renderer.
static void TLLogBackgroundVocals(NSString *ttml) {
    NSArray<NSString *> *texts = [TLTTML backgroundVocalTextsFromTTML:ttml];
    if (texts.count == 0) {
        TLDiag(@"bg-raw unavailable");
        return;
    }
    NSMutableString *summary = [NSMutableString string];
    NSUInteger logged = 0;
    for (NSUInteger i = 0; i < texts.count && logged < 20; i++) {
        NSString *text = texts[i];
        if (text.length == 0) {
            continue;
        }
        NSString *clipped = text.length > 120 ? [text substringToIndex:120] : text;
        [summary appendFormat:@"#%lu«%@» (full=%d/%d half=%d/%d) ",
         (unsigned long)i, clipped,
         [text containsString:@"（"] ? 1 : 0,
         [text containsString:@"）"] ? 1 : 0,
         [text containsString:@"("] ? 1 : 0,
         [text containsString:@")"] ? 1 : 0];
        logged++;
    }
    TLDiag(@"bg-raw lines=%lu %@", (unsigned long)texts.count,
           summary.length > 0 ? summary : @"(no x-bg)");
}

// MARK: - Style capture diagnostics (read-only)

static NSLock *TLStyleCaptureLock(void) {
    static NSLock *lock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSLock alloc] init];
    });
    return lock;
}

static BOOL TLStyleCaptureLyricsActive = NO;
static unsigned long TLStyleCaptureFramesetterCount = 0;
static unsigned long TLStyleCaptureLabelCount = 0;
static unsigned long TLStyleCaptureLineViewCount = 0;

static NSMutableSet<NSString *> *TLStyleCaptureTTMLKeys(void) {
    static NSMutableSet<NSString *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSMutableSet set];
    });
    return set;
}

static NSMutableSet<NSString *> *TLStyleCaptureTTMLPayloads(void) {
    static NSMutableSet<NSString *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSMutableSet set];
    });
    return set;
}

static NSMutableSet<NSString *> *TLStyleCaptureFramesetterKeys(void) {
    static NSMutableSet<NSString *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSMutableSet set];
    });
    return set;
}

static NSMutableSet<NSString *> *TLStyleCaptureLabelKeys(void) {
    static NSMutableSet<NSString *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSMutableSet set];
    });
    return set;
}

static NSMutableSet<NSValue *> *TLStyleCaptureLineViewPtrs(void) {
    static NSMutableSet<NSValue *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSMutableSet set];
    });
    return set;
}

static NSMutableSet<NSString *> *TLStyleCaptureDumpedClasses(void) {
    static NSMutableSet<NSString *> *set = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSMutableSet set];
    });
    return set;
}

static void TLResetStyleCaptureForNewSong(void) {
    NSLock *lock = TLStyleCaptureLock();
    [lock lock];
    TLStyleCaptureLyricsActive = YES;
    TLStyleCaptureFramesetterCount = 0;
    TLStyleCaptureLabelCount = 0;
    TLStyleCaptureLineViewCount = 0;
    [TLStyleCaptureFramesetterKeys() removeAllObjects];
    [TLStyleCaptureLabelKeys() removeAllObjects];
    [TLStyleCaptureLineViewPtrs() removeAllObjects];
    [lock unlock];
}

static NSString *TLEscapeSingleLineForDiag(NSString *input, NSUInteger maxLen) {
    if (!input) {
        return @"";
    }
    NSString *clipped = TLClipString(input, maxLen);
    clipped = [clipped stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    return [clipped stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
}

static NSString *TLFormatColorForDiag(id colorObj) {
    if (!colorObj) {
        return @"-";
    }
    UIColor *color = nil;
    if ([colorObj isKindOfClass:[UIColor class]]) {
        color = (UIColor *)colorObj;
    } else if (CFGetTypeID((__bridge CFTypeRef)colorObj) == CGColorGetTypeID()) {
        color = [UIColor colorWithCGColor:(__bridge CGColorRef)colorObj];
    }
    if (color) {
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if ([color getRed:&r green:&g blue:&b alpha:&a]) {
            return [NSString stringWithFormat:@"rgba(%.2f,%.2f,%.2f,%.2f)", r, g, b, a];
        }
        CGFloat w = 0;
        if ([color getWhite:&w alpha:&a]) {
            return [NSString stringWithFormat:@"rgba(%.2f,%.2f,%.2f,%.2f)", w, w, w, a];
        }
    }
    return TLEscapeSingleLineForDiag([colorObj description], 48);
}

static NSString *TLFormatFontForDiag(id fontObj) {
    if (!fontObj) {
        return @"-";
    }
    if ([fontObj respondsToSelector:@selector(fontName)] &&
        [fontObj respondsToSelector:@selector(pointSize)]) {
        @try {
            NSString *name = [fontObj fontName];
            CGFloat size = [fontObj pointSize];
            return [NSString stringWithFormat:@"%@@%.1f", name ?: @"?", size];
        } @catch (__unused NSException *exception) {
        }
    }
    return TLEscapeSingleLineForDiag([fontObj description], 48);
}

static NSString *TLFormatAttributedRunsForDiag(NSAttributedString *attr, NSUInteger maxRuns) {
    if (![attr isKindOfClass:[NSAttributedString class]] || attr.length == 0) {
        return @"";
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    __block NSUInteger count = 0;
    __block BOOL truncated = NO;
    [attr enumerateAttributesInRange:NSMakeRange(0, attr.length)
                             options:0
                          usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs,
                                       NSRange range,
                                       BOOL *stop) {
        if (count >= maxRuns) {
            truncated = YES;
            *stop = YES;
            return;
        }
        count++;
        NSMutableArray<NSString *> *kv = [NSMutableArray array];
        id fontObj = attrs[NSFontAttributeName] ?: attrs[@"CTFont"];
        if (fontObj) {
            [kv addObject:[NSString stringWithFormat:@"font=%@", TLFormatFontForDiag(fontObj)]];
        }
        id colorObj = attrs[NSForegroundColorAttributeName] ?: attrs[@"CTForegroundColor"];
        if (colorObj) {
            [kv addObject:[NSString stringWithFormat:@"color=%@", TLFormatColorForDiag(colorObj)]];
        }
        id paraObj = attrs[NSParagraphStyleAttributeName];
        if ([paraObj isKindOfClass:[NSParagraphStyle class]]) {
            NSParagraphStyle *ps = (NSParagraphStyle *)paraObj;
            [kv addObject:[NSString stringWithFormat:@"align=%ld lineSpacing=%.1f",
                           (long)ps.alignment, ps.lineSpacing]];
        }
        NSMutableArray<NSString *> *others = [NSMutableArray array];
        for (id key in attrs) {
            NSString *keyStr = [key description];
            if ([keyStr isEqualToString:NSFontAttributeName] ||
                [keyStr isEqualToString:@"CTFont"] ||
                [keyStr isEqualToString:NSForegroundColorAttributeName] ||
                [keyStr isEqualToString:@"CTForegroundColor"] ||
                [keyStr isEqualToString:NSParagraphStyleAttributeName]) {
                continue;
            }
            NSString *valStr = TLEscapeSingleLineForDiag([attrs[key] description], 40);
            [others addObject:[NSString stringWithFormat:@"%@=%@", keyStr, valStr]];
        }
        if (others.count > 0) {
            [kv addObject:[NSString stringWithFormat:@"other=[%@]",
                           [others componentsJoinedByString:@","]]];
        }
        NSString *sub = TLEscapeSingleLineForDiag([attr.string substringWithRange:range], 40);
        [parts addObject:[NSString stringWithFormat:@"(%lu,%lu %@ «%@»)",
                          (unsigned long)range.location,
                          (unsigned long)range.length,
                          kv.count > 0 ? [kv componentsJoinedByString:@" "] : @"no-attrs",
                          sub]];
    }];
    if (truncated) {
        [parts addObject:@"..."];
    }
    return [parts componentsJoinedByString:@" "];
}

static void TLLogClassIvarsOnce(Class cls) {
    if (!cls || !TLDebugLoggingCached()) {
        return;
    }
    NSString *className = NSStringFromClass(cls);
    if (className.length == 0) {
        return;
    }
    NSLock *lock = TLStyleCaptureLock();
    [lock lock];
    NSMutableSet<NSString *> *dumped = TLStyleCaptureDumpedClasses();
    BOOL already = [dumped containsObject:className];
    if (!already) {
        [dumped addObject:className];
    }
    [lock unlock];
    if (already) {
        return;
    }
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    Class cursor = cls;
    int depth = 0;
    while (cursor && cursor != [NSObject class] && cursor != [UIView class] && depth < 4) {
        unsigned int ivarCount = 0;
        Ivar *ivars = class_copyIvarList(cursor, &ivarCount);
        for (unsigned int i = 0; i < ivarCount; i++) {
            const char *name = ivar_getName(ivars[i]);
            const char *type = ivar_getTypeEncoding(ivars[i]);
            NSString *prefix = depth == 0 ? @"" :
                [NSString stringWithFormat:@"%@.", NSStringFromClass(cursor)];
            [items addObject:[NSString stringWithFormat:@"%@%s:%s",
                              prefix, name ?: "?", type ?: "?"]];
        }
        if (ivars) {
            free(ivars);
        }
        cursor = class_getSuperclass(cursor);
        depth++;
    }
    NSString *joined = [items componentsJoinedByString:@", "];
    TLDiag(@"diag.style.ivars class=%@ count=%lu ivars=[%@]",
           className, (unsigned long)items.count, TLClipString(joined, 1600));
}

static void TLLogRawTTMLForStyleCapture(NSString *stage, NSString *ttml) {
    if (!TLDebugLoggingCached() || ttml.length == 0) {
        return;
    }
    unsigned long hashVal = (unsigned long)ttml.hash;
    unsigned long byteCount = (unsigned long)[ttml lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    NSString *payloadKey = [NSString stringWithFormat:@"%lu:%lu", hashVal, (unsigned long)ttml.length];
    NSString *stageKey = [NSString stringWithFormat:@"%@:%@", stage ?: @"?", payloadKey];

    NSLock *lock = TLStyleCaptureLock();
    [lock lock];
    NSMutableSet<NSString *> *stageKeys = TLStyleCaptureTTMLKeys();
    NSMutableSet<NSString *> *payloads = TLStyleCaptureTTMLPayloads();
    if ([stageKeys containsObject:stageKey] || stageKeys.count >= 32) {
        [lock unlock];
        return;
    }
    [stageKeys addObject:stageKey];
    BOOL samePayload = ![stage isEqualToString:@"setTTML-raw"] && [payloads containsObject:payloadKey];
    [payloads addObject:payloadKey];
    [lock unlock];

    if (samePayload) {
        TLDiag(@"diag.style.ttml.same stage=%@ bytes=%lu hash=%lu",
               stage ?: @"?", byteCount, hashVal);
        return;
    }

    NSString *normalized = [ttml stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    normalized = [normalized stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];

    static const NSUInteger kMaxDumpChars = 65536;
    static const NSUInteger kChunkChars = 1800;
    BOOL truncated = normalized.length > kMaxDumpChars;
    NSString *toDump = truncated ? TLClipString(normalized, kMaxDumpChars) : normalized;
    NSUInteger totalLen = toDump.length;
    NSUInteger totalChunks = (totalLen + kChunkChars - 1) / kChunkChars;
    if (totalChunks == 0) {
        totalChunks = 1;
    }

    NSMutableArray<NSString *> *chunks = [NSMutableArray arrayWithCapacity:totalChunks];
    NSUInteger pos = 0;
    while (pos < totalLen) {
        NSUInteger len = MIN(kChunkChars, totalLen - pos);
        if (pos + len < totalLen) {
            unichar c = [toDump characterAtIndex:pos + len - 1];
            if (c >= 0xD800 && c <= 0xDBFF && len > 1) {
                len--;
            }
        }
        [chunks addObject:[toDump substringWithRange:NSMakeRange(pos, len)]];
        pos += len;
    }

    TLDiag(@"diag.style.ttml.begin stage=%@ bytes=%lu hash=%lu chunks=%lu",
           stage ?: @"?", byteCount, hashVal, (unsigned long)chunks.count);
    for (NSUInteger i = 0; i < chunks.count; i++) {
        TLDiag(@"diag.style.ttml.chunk stage=%@ hash=%lu idx=%lu/%lu data=%@",
               stage ?: @"?", hashVal, (unsigned long)(i + 1),
               (unsigned long)chunks.count, chunks[i]);
    }
    TLDiag(@"diag.style.ttml.end stage=%@ hash=%lu chunks=%lu truncated=%d",
           stage ?: @"?", hashVal, (unsigned long)chunks.count, truncated ? 1 : 0);
}

static NSString *TLFormatModelValueForDiag(id value) {
    if (!value) {
        return @"";
    }
    if ([value isKindOfClass:[NSAttributedString class]]) {
        return TLFormatAttributedRunsForDiag((NSAttributedString *)value, 6);
    }
    if ([value isKindOfClass:[NSString class]]) {
        return TLEscapeSingleLineForDiag((NSString *)value, 60);
    }
    return TLEscapeSingleLineForDiag([value description], 60);
}

static void TLLogParsedLyricsModelForStyleCapture(id songInfo, NSArray *lines) {
    if (!TLDebugLoggingCached()) {
        return;
    }
    if (songInfo) {
        TLLogClassIvarsOnce([songInfo class]);
    }
    if (lines.count > 0) {
        TLLogClassIvarsOnce([lines.firstObject class]);
    }

    id typeVal = TLSafeValueForKey(songInfo, @"type");
    id langVal = TLSafeValueForKey(songInfo, @"language");
    id lyricDur = TLSafeValueForKey(songInfo, @"lyricDuration");
    id songDur = TLSafeValueForKey(songInfo, @"songDuration");
    id leadSilence = TLSafeValueForKey(songInfo, @"leadingSilence");
    id availTrans = TLSafeValueForKey(songInfo, @"availableTranslations");
    id sections = TLSafeValueForKey(songInfo, @"lyricsSections");
    id agents = TLSafeValueForKey(songInfo, @"agents");

    NSMutableArray<NSString *> *agentDescs = [NSMutableArray array];
    if ([agents isKindOfClass:[NSArray class]]) {
        for (id ag in (NSArray *)agents) {
            id agId = TLSafeValueForKey(ag, @"identifier");
            id agName = TLSafeValueForKey(ag, @"name");
            id agType = TLSafeValueForKey(ag, @"type");
            [agentDescs addObject:[NSString stringWithFormat:@"{id=%@ name=%@ type=%@}",
                                   agId ?: @"?", agName ?: @"?", agType ?: @"?"]];
        }
    }

    TLDiag(@"diag.style.model cls=%@ type=%@ lang=%@ lyricDur=%.2f songDur=%.2f lead=%.2f lines=%lu sections=%lu trans=%@ agents=[%@]",
           songInfo ? NSStringFromClass([songInfo class]) : @"-",
           typeVal ?: @"?",
           langVal ?: @"?",
           [lyricDur respondsToSelector:@selector(doubleValue)] ? [lyricDur doubleValue] : -1.0,
           [songDur respondsToSelector:@selector(doubleValue)] ? [songDur doubleValue] : -1.0,
           [leadSilence respondsToSelector:@selector(doubleValue)] ? [leadSilence doubleValue] : -1.0,
           (unsigned long)lines.count,
           [sections isKindOfClass:[NSArray class]] ? (unsigned long)[(NSArray *)sections count] : 0UL,
           [availTrans isKindOfClass:[NSArray class]] ? [(NSArray *)availTrans componentsJoinedByString:@","] : @"-",
           [agentDescs componentsJoinedByString:@" "]);

    NSUInteger logged = 0;
    NSString *baselineAgent = nil;
    NSUInteger baselineWordMode = NSUIntegerMax;
    for (NSUInteger i = 0; i < lines.count && logged < 25; i++) {
        id line = lines[i];
        id key = TLSafeValueForKey(line, @"translationKey");
        id start = TLSafeValueForKey(line, @"startTime");
        id end = TLSafeValueForKey(line, @"endTime");
        id agent = TLSafeValueForKey(line, @"agent");
        id agentId = agent ? (TLSafeValueForKey(agent, @"identifier") ?: [agent description]) : @"-";
        NSString *agentStr = [agentId description] ?: @"-";
        if (i == 0) {
            baselineAgent = agentStr;
        }
        id hasBg = TLSafeValueForKey(line, @"hasBackgroundVocal");
        BOOL bgFlag = [hasBg respondsToSelector:@selector(boolValue)] ? [hasBg boolValue] : NO;
        id bgVocals = TLSafeValueForKey(line, @"backgroundVocals");
        id isBreak = TLSafeValueForKey(line, @"isInstrumentalBreak");
        BOOL breakFlag = [isBreak respondsToSelector:@selector(boolValue)] ? [isBreak boolValue] : NO;
        id words = TLSafeValueForKey(line, @"words");
        NSUInteger wordsCount = [words isKindOfClass:[NSArray class]] ? [(NSArray *)words count] : 0;
        NSUInteger wordMode = wordsCount > 0 ? 1 : 0;
        if (i == 0) {
            baselineWordMode = wordMode;
        }

        id primary = TLSafeValueForKey(line, @"primaryVocalText");
        id lyricsText = TLSafeValueForKey(line, @"lyricsText");
        NSString *primaryFmt = TLFormatModelValueForDiag(primary);
        NSString *lyricsFmt = TLFormatModelValueForDiag(lyricsText);
        if ([lyricsFmt isEqualToString:primaryFmt]) {
            lyricsFmt = @"=primary";
        }
        NSString *bgFmt = @"";
        if (bgVocals) {
            id bgText = TLSafeValueForKey(bgVocals, @"lyricsText") ?: bgVocals;
            bgFmt = TLFormatModelValueForDiag(bgText);
        }

        BOOL interesting = (i < 12) ||
                           bgFlag ||
                           (bgVocals != nil) ||
                           breakFlag ||
                           ![agentStr isEqualToString:baselineAgent ?: @"-"] ||
                           (wordMode != baselineWordMode) ||
                           [primary isKindOfClass:[NSAttributedString class]] ||
                           [lyricsText isKindOfClass:[NSAttributedString class]];
        if (!interesting) {
            continue;
        }
        logged++;
        TLDiag(@"diag.style.line idx=%lu cls=%@ key=%@ t=%.2f-%.2f agent=%@ bg=%d words=%lu break=%d primary=[%@] lyrics=[%@] bgText=[%@]",
               (unsigned long)i,
               NSStringFromClass([line class]),
               key ?: @"?",
               [start respondsToSelector:@selector(doubleValue)] ? [start doubleValue] : -1.0,
               [end respondsToSelector:@selector(doubleValue)] ? [end doubleValue] : -1.0,
               agentStr,
               bgFlag ? 1 : 0,
               (unsigned long)wordsCount,
               breakFlag ? 1 : 0,
               primaryFmt,
               lyricsFmt,
               bgFmt);
    }
}

// MARK: - Darwin notification bridge

static void TLDumpCallback(CFNotificationCenterRef center,
                           void *observer,
                           CFNotificationName name,
                           const void *object,
                           CFDictionaryRef userInfo) {
    NSError *error = nil;
    NSString *path = [[TLLogStore shared] writeSnapshotToFileWithError:&error];
    TLWriteCurrentDiagnosticsSnapshot();
    NSLog(@"[TransLyricEnhanced] dump requested -> %@ (error: %@)", path, error);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TLDumpDoneNotification,
                                         NULL, NULL, YES);
}

static void TLClearCallback(CFNotificationCenterRef center,
                            void *observer,
                            CFNotificationName name,
                            const void *object,
                            CFDictionaryRef userInfo) {
    [[TLLogStore shared] clear];
    TLClearLogFiles();
    TLClearHostPrefsSnapshot();
    NSLog(@"[TransLyricEnhanced] log buffer and snapshot files cleared");
}

static void TLEvictAllMemoryCaches(void) {
    [TLSongCacheManager invalidateOverrideMemoryCache];
    [TLTranslator clearMemoryCache];
    [TLTTMLBuilder clearMemoryCache];
    TLResetQueuePrefetchCache();
}

/// The Settings panel asks the Music process to delete the translation cache
/// because this process owns the directory and its sandbox permissions.
static void TLCacheClearCallback(CFNotificationCenterRef center,
                                 void *observer,
                                 CFNotificationName name,
                                 const void *object,
                                 CFDictionaryRef userInfo) {
    BOOL cleared = TLClearTranslationCache();
    TLEvictAllMemoryCaches();
    NSString *directory = TLTranslationCacheDirectory();
    NSLog(@"[TransLyricEnhanced] translation cache cleared=%d path=%@", cleared, directory);
    [[TLLogStore shared] appendEvent:[NSString stringWithFormat:
        @"cache cleared=%d path=%@", cleared, directory ?: @"?"] body:nil];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TLTranslationCacheClearDoneNotification,
                                         NULL, NULL, YES);
}

static void TLTrackCacheUpdatedCallback(CFNotificationCenterRef center,
                                        void *observer,
                                        CFNotificationName name,
                                        const void *object,
                                        CFDictionaryRef userInfo) {
    TLEvictAllMemoryCaches();
    TLInvalidateLoggingEnabledCache();
}

// MARK: - Hooks

static BOOL TLForceUnmuteCached(void) {
    static BOOL cached = NO;
    static NSTimeInterval lastRefresh = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastRefresh > 2.0) {
        cached = [TLSettings current].forceUnmute;
        lastRefresh = now;
    }
    return cached;
}

static TLTranslationStyle TLEffectiveStyleForTTML(NSString *ttml,
                                                   TLTranslationStyle baseStyle,
                                                   NSString *lineStyle) {
    if ([TLTTML isWordTimedTTML:ttml]) {
        return baseStyle;
    }
    if ([lineStyle isEqualToString:TLLineStyleWordBGLine]) {
        return TLTranslationStyleLineWordBGLine;
    }
    if ([lineStyle isEqualToString:TLLineStyleWordBG]) {
        return TLTranslationStyleLineWordBG;
    }
    return baseStyle;
}

static void TLDiagInjectionPaths(NSString *ttml) {
    if (!TLDebugLoggingCached() || ttml.length == 0) {
        return;
    }
    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:
                 @"<p\\b[^>]*itunes:key=\"([^\"]+)\"[^>]*>(.*?)</p>"
                                                          options:NSRegularExpressionDotMatchesLineSeparators
                                                            error:nil];
    });
    NSArray<NSTextCheckingResult *> *matches =
        [regex matchesInString:ttml options:0 range:NSMakeRange(0, ttml.length)];
    NSUInteger logged = 0;
    for (NSTextCheckingResult *match in matches) {
        if (match.numberOfRanges < 3) {
            continue;
        }
        NSString *key = [ttml substringWithRange:[match rangeAtIndex:1]];
        NSString *body = [ttml substringWithRange:[match rangeAtIndex:2]];
        BOOL hasBackground = [body containsString:@"ttm:role=\"x-bg\""];
        BOOL hasTranslation = [body containsString:@"zh-Hans-CN"];
        if (logged < 10 || hasBackground) {
            TLDiag(@"path key=%@ bg=%d trans=%d",
                   key, hasBackground ? 1 : 0, hasTranslation ? 1 : 0);
            logged++;
            if (logged >= 20) {
                break;
            }
        }
    }
}

@interface TLXMLCheckDelegate : NSObject <NSXMLParserDelegate>
@property (nonatomic, strong) NSError *parseError;
@property (nonatomic, assign) NSInteger errorLine;
@property (nonatomic, assign) NSInteger errorColumn;
@end

@implementation TLXMLCheckDelegate
- (void)parser:(NSXMLParser *)parser parseErrorOccurred:(NSError *)parseError {
    if (!self.parseError) {
        self.parseError = parseError;
        self.errorLine = parser.lineNumber;
        self.errorColumn = parser.columnNumber;
    }
}
@end

static BOOL TLValidateAndLogFinalTTML(NSString *ttml,
                                      NSString *originalTTML,
                                      NSString *pathLabel,
                                      NSString *artist,
                                      NSString *title,
                                      NSString *appleID,
                                      double duration,
                                      NSString *wordSrc,
                                      NSString *transSrc,
                                      NSString *transState) {
    if (ttml.length == 0) {
        return NO;
    }
    NSUInteger ctrlCount = 0;
    for (NSUInteger i = 0; i < ttml.length; i++) {
        unichar c = [ttml characterAtIndex:i];
        if ((c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) ||
            c == 0xFFFE || c == 0xFFFF) {
            ctrlCount++;
        }
    }
    NSData *utf8 = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    BOOL xmlOK = NO;
    NSError *err = nil;
    NSInteger errLine = 0;
    NSInteger errCol = 0;
    if (utf8.length > 0) {
        NSXMLParser *parser = [[NSXMLParser alloc] initWithData:utf8];
        TLXMLCheckDelegate *delegate = [[TLXMLCheckDelegate alloc] init];
        parser.delegate = delegate;
        xmlOK = [parser parse];
        err = delegate.parseError;
        errLine = delegate.errorLine;
        errCol = delegate.errorColumn;
    }
    if (TLLoggingEnabled()) {
        TLDiag(@"diag.setTTML.done path=%@ title=«%@» artist=«%@» id=%@ dur=%.1f origBytes=%lu finalBytes=%lu wordSrc=%@ transSrc=%@ transState=%@ xmlOK=%d ctrl=%lu xmlErr=%ld line=%ld col=%ld",
               pathLabel ?: @"?",
               TLClipString(title, 40),
               TLClipString(artist, 40),
               appleID ?: @"?",
               duration,
               (unsigned long)originalTTML.length,
               (unsigned long)ttml.length,
               wordSrc.length > 0 ? wordSrc : @"apple-line",
               transSrc.length > 0 ? transSrc : @"none",
               transState ?: @"?",
               xmlOK,
               (unsigned long)ctrlCount,
               (long)(err ? err.code : 0),
               (long)errLine,
               (long)errCol);

        if (!xmlOK || ctrlCount > 0) {
            NSString *snippet = @"";
            NSArray<NSString *> *lines = [ttml componentsSeparatedByString:@"\n"];
            if (errLine > 0 && (NSUInteger)(errLine - 1) < lines.count) {
                NSString *lineStr = lines[(NSUInteger)(errLine - 1)];
                if (errCol > 0) {
                    NSUInteger targetCol = (NSUInteger)MIN((NSInteger)lineStr.length, errCol);
                    NSUInteger start = targetCol > 120 ? targetCol - 120 : 0;
                    NSUInteger len = MIN(lineStr.length - start, (NSUInteger)240);
                    snippet = [lineStr substringWithRange:NSMakeRange(start, len)];
                } else {
                    snippet = TLClipString(lineStr, 320);
                }
            } else {
                snippet = TLClipString(ttml, 320);
            }
            snippet = [[snippet stringByReplacingOccurrencesOfString:@"\r" withString:@"\\r"]
                       stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
            TLDiag(@"diag.xml.fail desc=%@ snippet=«%@»",
                   err.localizedDescription ?: @"control-char",
                   TLClipString(snippet, 320));
        }
    }
    return xmlOK && ctrlCount == 0;
}

static NSString *TLCheckedDeliveryTTML(NSString *candidate,
                                        NSString *originalTTML,
                                        NSString *pathLabel,
                                        NSString *artist,
                                        NSString *title,
                                        NSString *appleID,
                                        double duration,
                                        NSString *wordSrc,
                                        NSString *transSrc,
                                        NSString *transState) {
    BOOL valid = TLValidateAndLogFinalTTML(candidate, originalTTML, pathLabel,
                                           artist, title, appleID, duration,
                                           wordSrc, transSrc, transState);
    if (!valid && originalTTML.length > 0 && ![candidate isEqualToString:originalTTML]) {
        TLDiag(@"diag.xml.fallback path=%@ origBytes=%lu",
               pathLabel ?: @"?", (unsigned long)originalTTML.length);
        [TLTTMLBuilder recordFinalTTML:originalTTML];
        return originalTTML;
    }
    return candidate;
}

@interface MPModelLyrics : NSObject
- (void)setTTML:(NSString *)ttml;
@end

%hook MPModelLyrics

- (void)setTTML:(NSString *)ttml {
    TLInstallViewLayerHooks();


    if (TLLoggingEnabled()) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            TLDumpWindowTree(@"after-setTTML");
        });
    }

    TLSettings *settings = [TLSettings current];
    if (!settings.enabled) {
        %orig;
        return;
    }

    NSString *lang = [TLTTML languageFromTTML:ttml];
    BOOL chinese = [[lang lowercaseString] hasPrefix:@"zh"];

    static unsigned long setTTMLCallCount = 0;
    unsigned long call = __sync_fetch_and_add(&setTTMLCallCount, 1) + 1;
    uint64_t myGeneration = __sync_add_and_fetch(&TLSetTTMLGeneration, 1);
    int32_t activeSetTTML = __sync_add_and_fetch(&TLActiveSetTTMLCount, 1);
    int32_t activeSetTTMLGuard __attribute__((cleanup(TLDecrementActiveSetTTML))) = activeSetTTML;
    (void)activeSetTTMLGuard;
    CFTimeInterval setTTMLCallStart = CACurrentMediaTime();
    double dtPrevCallMs = TLLastSetTTMLCallAt > 0 ? (setTTMLCallStart - TLLastSetTTMLCallAt) * 1000.0 : -1.0;
    double dtSwitchMs = TLLastSwitchTriggerAt > 0 ? (setTTMLCallStart - TLLastSwitchTriggerAt) * 1000.0 : -1.0;
    TLLastSetTTMLCallAt = setTTMLCallStart;
    TLDiag(@"setTTML.call n=%lu active=%d thread=%@ main=%d dtCallMs=%.1f dtSwitchMs=%.1f bytes=%lu lang=%@ mode=%@ strategy=%@ style=%@ lineStyle=%@ hash=%lu",
           call,
           activeSetTTML,
           TLThreadLabel(),
           [NSThread isMainThread] ? 1 : 0,
           dtPrevCallMs,
           dtSwitchMs,
           (unsigned long)[ttml lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
           lang ?: @"?",
           settings.mode ?: @"?",
           settings.strategy ?: @"?",
           settings.translationStyle ?: @"?",
           settings.lineTranslationStyle ?: @"?",
           (unsigned long)ttml.hash);
    [TLTTMLBuilder clearLastWordTimingProvider];
    [TLTTMLBuilder recordNativeTTMLIfWordTimed:ttml];
    [TLTTMLBuilder recordOriginalTTML:ttml];
    TLResetStyleCaptureForNewSong();
    TLLogRawTTMLForStyleCapture(@"setTTML-raw", ttml);

    if (settings.debugLogging) {
        TLLogHook(lang, chinese, settings.mode, settings.strategy, ttml);
        TLLogBackgroundVocals(ttml);
        TLLogLyricsModel(self, @"setTTML");
    }

    if (chinese && settings.skipChinese) {
        TLValidateAndLogFinalTTML(ttml, ttml, @"skip-zh", nil, nil, nil, 0,
                                  [TLTTMLBuilder lastWordTimingProvider], @"skip", @"zh");
        %orig;
        return;
    }

    if ([settings.mode isEqualToString:TLModeIdentity]) {
        %orig(ttml);
        return;
    }

    if ([settings.mode isEqualToString:TLModePlaceholder]) {
        TLInjectionStrategy strategy = TLInjectionStrategyText;
        if ([settings.strategy isEqualToString:TLStrategySameP]) {
            strategy = TLInjectionStrategySameP;
        } else if ([settings.strategy isEqualToString:TLStrategyNewP]) {
            strategy = TLInjectionStrategyNewP;
        } else if ([settings.strategy isEqualToString:TLStrategyTranslations]) {
            strategy = TLInjectionStrategyTranslations;
        }

        TLTranslationStyle style = TLTranslationStylePlain;
        if ([settings.translationStyle isEqualToString:TLStyleSmall]) {
            style = TLTranslationStyleSmall;
        } else if ([settings.translationStyle isEqualToString:TLStyleGray]) {
            style = TLTranslationStyleGray;
        } else if ([settings.translationStyle isEqualToString:TLStyleBackground]) {
            style = TLTranslationStyleBackground;
        }

        TLTranslationType type = TLTranslationTypeSubtitle;
        if ([settings.translationType isEqualToString:TLTypeReplacement]) {
            type = TLTranslationTypeReplacement;
        } else if ([settings.translationType isEqualToString:TLTypeNone]) {
            type = TLTranslationTypeNone;
        }

        CFTimeInterval metaReadStart = CACurrentMediaTime();
        NSDictionary *metadata = TLReadNowPlayingMetadata();
        double metaReadMs = (CACurrentMediaTime() - metaReadStart) * 1000.0;
        NSString *artist = metadata[@"artist"];
        NSString *title = metadata[@"title"];
        BOOL (^TLMetadataMissing)(NSString *, NSString *) = ^BOOL(NSString *a, NSString *t) {
            if (t.length == 0 && a.length == 0) {
                return YES;
            }
            if (a.length == 0 &&
                ([t isEqualToString:@"正在载入…"] ||
                 [t isEqualToString:@"Loading…"] ||
                 [t isEqualToString:@"Loading..."])) {
                return YES;
            }
            return NO;
        };
        if (TLMetadataMissing(artist, title) && ![NSThread isMainThread]) {
            int attempts = 0;
            BOOL resolved = NO;
            for (int i = 0; i < 20; i++) {
                usleep(25 * 1000);
                attempts++;
                NSDictionary *polled = TLReadNowPlayingMetadata();
                NSString *polledArtist = polled[@"artist"];
                NSString *polledTitle = polled[@"title"];
                if (!TLMetadataMissing(polledArtist, polledTitle)) {
                    metadata = polled;
                    artist = polledArtist;
                    title = polledTitle;
                    resolved = YES;
                    break;
                }
            }
            TLDiag(@"firstplay.metadata-wait attempts=%d resolved=%d source=%@ title=«%@»",
                   attempts, resolved ? 1 : 0,
                   metadata[@"source"] ?: @"?",
                   TLClipString(title, 40));
        }
        double duration = [metadata[@"duration"] doubleValue];
        double ttmlDurationHint = [TLTTMLBuilder durationHintFromTTML:ttml];
        double durDiff = (duration > 0 && ttmlDurationHint > 0) ? fabs(duration - ttmlDurationHint) : -1.0;
        TLDiag(@"diag.switch.meta n=%lu metaMs=%.1f source=%@ id=%@ title=«%@» artist=«%@» dur=%.1f ttmlDur=%.1f durDiff=%.1f",
               call, metaReadMs, metadata[@"source"] ?: @"?",
               metadata[@"appleMusicID"] ?: @"-",
               TLClipString(title, 40), TLClipString(artist, 40),
               duration, ttmlDurationHint, durDiff);
        if (duration <= 0) {
            if (ttmlDurationHint > 0) {
                duration = ttmlDurationHint;
                TLMatchTrace(@"setTTML duration from-ttml=%.3f", duration);
            }
        }
        [TLTTMLBuilder beginPlaybackMetadata:metadata];
        [TLTranslator registerReferenceTTML:ttml artist:artist title:title];
        NSTimeInterval lookupStarted = CACurrentMediaTime();
        dispatch_semaphore_t translationReady = dispatch_semaphore_create(0);
        __block volatile int32_t setTTMLReturned = 0;
        __block CFTimeInterval setTTMLReturnedAt = 0;
        __block BOOL transCallbackFired = NO;
        __block BOOL transCallbackReady = NO;
        NSString *cbTitle = [title copy];
        NSString *cbArtist = [artist copy];
        [TLTranslator prefetchForArtist:artist title:title album:metadata[@"album"]
            appleMusicID:metadata[@"appleMusicID"] duration:duration completion:^(BOOL ready) {
                CFTimeInterval cbNow = CACurrentMediaTime();
                transCallbackFired = YES;
                transCallbackReady = ready;
                dispatch_semaphore_signal(translationReady);
                if (__sync_fetch_and_add(&setTTMLReturned, 0) != 0) {
                    TLDiag(@"diag.switch.late-ready n=%lu ready=%d afterReturnMs=%.1f totalMs=%.1f title=«%@» artist=«%@»",
                           call, ready ? 1 : 0,
                           (cbNow - setTTMLReturnedAt) * 1000.0,
                           (cbNow - lookupStarted) * 1000.0,
                           TLClipString(cbTitle, 40), TLClipString(cbArtist, 40));
                }
            }];
        TLMatchTrace(@"setTTML apple id=%@ title=«%@» artist=«%@» album=«%@» track=%@ dur=%.3f source=%@",
                     metadata[@"appleMusicID"] ?: @"?", title ?: @"",
                     artist ?: @"", metadata[@"album"] ?: @"",
                     metadata[@"trackNumber"] ?: @"?", duration,
                     metadata[@"source"] ?: @"?");

        // Resolve Apple official translations for missing-translation TTML;
        // low-quality lyrics still use the existing provider rebuild path.
        BOOL lowQualityTTML = [TLTTMLBuilder isLowQualityTTML:ttml];
        BOOL hasAppleMusicID = [metadata[@"appleMusicID"] isKindOfClass:NSString.class] &&
                               [metadata[@"appleMusicID"] length] > 0;
        NSDictionary *sourcePreferences =
            [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
        NSArray *sourceOrder = sourcePreferences[@"TTMLSourceOrder"];
        NSString *preferredTTMLSource =
            [sourceOrder isKindOfClass:NSArray.class] &&
                    [sourceOrder.firstObject isKindOfClass:NSString.class]
                ? sourceOrder.firstObject
                : sourcePreferences[TLKeyTTMLSource];
        if (![preferredTTMLSource isKindOfClass:NSString.class] ||
            preferredTTMLSource.length == 0) {
            preferredTTMLSource = @"netease";
        }
        NSString *songSourceOverride = [TLSongCacheManager translationSourceOverrideForArtist:artist title:title];
        NSString *songTTMLOverride = [TLSongCacheManager ttmlSourceOverrideForArtist:artist title:title];
        BOOL ttmlOverrideOff = [songTTMLOverride isEqualToString:@"off"];
        BOOL explicitTTMLSource = songTTMLOverride.length > 0 && !ttmlOverrideOff;
        BOOL shouldResolveAppleTranslation =
            [songSourceOverride isEqualToString:@"apple"] ||
            (!ttmlOverrideOff && songSourceOverride.length == 0 &&
             ([songTTMLOverride isEqualToString:@"apple"] ||
              (songTTMLOverride.length == 0 && [preferredTTMLSource isEqualToString:@"apple"])));
        BOOL preBuilderCached = [[TLTTMLBuilder currentReplacementInfo][@"cached"] boolValue];
        TLDiag(@"firstplay.replace.gate n=%lu enabled=%d source=%@ override=%@ ttmlOverride=%@ lowQuality=%d appleID=%d preBuilderCached=%d",
               call, settings.replaceLowQualityLyrics, preferredTTMLSource,
               songSourceOverride ?: @"-", songTTMLOverride ?: @"-",
               lowQualityTTML, hasAppleMusicID, preBuilderCached);
        if (shouldResolveAppleTranslation) {
            TLDiag(@"firstplay.official-credentials source=settings bearer=%d media=%d identity=%@",
                   TLAppleLyricsAuthorizationToken().length > 0,
                   TLAppleLyricsMediaUserToken().length > 0,
                   hasAppleMusicID ? @"now-playing" : @"catalog-search-required");
        }
        NSString *originalAppleTTML = ttml;
        BOOL officialAppleTTMLApplied = NO;
        if (!ttmlOverrideOff &&
            settings.replaceLowQualityLyrics &&
            (lowQualityTTML || shouldResolveAppleTranslation || explicitTTMLSource)) {
            NSUInteger originalBytes = ttml.length;
            NSTimeInterval replaceStart = CACurrentMediaTime();
            NSString *replacement =
                [TLTTMLBuilder replacementTTMLForTTML:ttml
                                              artist:artist
                                               title:title
                                                album:metadata[@"album"]
                                       appleMusicID:metadata[@"appleMusicID"]
                                            duration:duration];
            NSTimeInterval replaceMs = (CACurrentMediaTime() - replaceStart) * 1000.0;
            if (replacement.length > 0) {
                TLDiag(@"firstplay.replace in=%lu out=%lu ms=%.1f",
                       (unsigned long)originalBytes,
                       (unsigned long)replacement.length, replaceMs);
                ttml = replacement;
                officialAppleTTMLApplied =
                    [[TLTTMLBuilder currentReplacementInfo][@"officialTranslation"] boolValue];
            } else {
                TLDiag(@"firstplay.replace.none in=%lu ms=%.1f",
                       (unsigned long)originalBytes, replaceMs);
            }
        }
        if (songSourceOverride.length > 0 && ![songSourceOverride isEqualToString:@"apple"]) {
            officialAppleTTMLApplied = NO;
        } else if (shouldResolveAppleTranslation && !officialAppleTTMLApplied &&
                   [TLTTML inlineOfficialChineseTranslationsInTTML:ttml style:style].length > 0) {
            officialAppleTTMLApplied = YES;
        }
        TLTranslationStyle effectiveStyle = TLEffectiveStyleForTTML(
            ttml, style, settings.lineTranslationStyle);
        if (officialAppleTTMLApplied) {
            NSString *bilingual = [TLTTML inlineOfficialChineseTranslationsInTTML:ttml style:effectiveStyle];
            NSString *output = bilingual ?: originalAppleTTML;
            NSString *officialProvider = [TLTTMLBuilder currentReplacementInfo][@"provider"] ?: @"apple";
            [TLTTMLBuilder recordTranslationProvider:bilingual.length ? officialProvider : nil
                                               state:bilingual.length ? @"ready" : @"missing"];
            [TLTTMLBuilder recordFinalTTML:output];
            TLDiag(@"firstplay.official-translation bilingual=%d bytes=%lu",
                   bilingual.length > 0, (unsigned long)output.length);
            output = TLCheckedDeliveryTTML(output, originalAppleTTML, @"official",
                                           artist, title, metadata[@"appleMusicID"], duration,
                                           [TLTTMLBuilder lastWordTimingProvider],
                                           bilingual.length ? officialProvider : @"none",
                                           bilingual.length ? @"ready" : @"missing");
            %orig(output);
            return;
        }
        NSTimeInterval timingStart = CACurrentMediaTime();
        NSArray<NSNumber *> *lineTimes = [TLTTML lineStartTimesInTTML:ttml];
        NSTimeInterval parseSeconds = CACurrentMediaTime() - timingStart;
        NSArray *translations = [TLTranslator translationsForLineTimes:lineTimes
                                                                artist:artist
                                                                 title:title
                                                              duration:duration];
        NSTimeInterval lookupSeconds = CACurrentMediaTime() - timingStart - parseSeconds;
        TLDiag(@"firstplay.setTTML bytes=%lu lines=%lu artist=«%@» title=«%@» dur=%.1f source=%@ cache=%d",
               (unsigned long)ttml.length,
               (unsigned long)lineTimes.count,
               TLClipString(artist, 40),
               TLClipString(title, 40),
               duration,
               metadata[@"source"],
               translations != nil);
        static unsigned long timingCount = 0;
        unsigned long timingCall = __sync_fetch_and_add(&timingCount, 1) + 1;
        if (timingCall <= 30) {
            TLDiag(@"firstplay.timing parse=%.2fms lookup=%.2fms lines=%lu bytes=%lu",
                   parseSeconds * 1000.0, lookupSeconds * 1000.0,
                   (unsigned long)lineTimes.count, (unsigned long)ttml.length);
        }
        if (!translations) {
            TLDiag(@"firstplay.miss title=«%@» artist=«%@» dur=%.1f lines=%lu source=%@",
                   TLClipString(title, 40), TLClipString(artist, 40), duration,
                   (unsigned long)lineTimes.count, metadata[@"source"]);

            // The MPModelLyrics instance passed to setTTML: is short-lived
            // (it was already gone ~0.45s later), so an async replay cannot
            // reach the visible view. Wait on this background lyrics thread
            // for a bounded time instead; never block the main thread.
            NSDate *started = [NSDate date];
            BOOL waited = NO;
            BOOL timedOut = NO;
            BOOL abortedBySwitch = (__sync_fetch_and_add(&TLSetTTMLGeneration, 0) != myGeneration);
            // Provider work and translation started together. Skip waiting only
            // when a recent lookup already confirmed no translation exists for
            // this song, or a newer setTTML: call has already superseded this
            // track; a cached word-timed TTML does not mean translation is
            // absent (it may still be in-flight during rapid track switches).
            NSDictionary *builderInfo = [TLTTMLBuilder currentReplacementInfo];
            BOOL builderCached = [builderInfo[@"cached"] boolValue];
            BOOL transNegCached = [TLTranslator hasNegativeCacheForArtist:artist
                                                                    title:title
                                                                 duration:duration];
            NSTimeInterval elapsedBeforeWait = CACurrentMediaTime() - lookupStarted;
            NSTimeInterval remaining = (transNegCached || abortedBySwitch)
                ? 0 : MAX(0, 7.0 - elapsedBeforeWait);
            NSDictionary *preWaitReceipt = [TLTranslator diagnosticForArtist:artist title:title duration:duration];
            TLDiag(@"diag.switch.wait-plan n=%lu main=%d builderCached=%d negCached=%d aborted=%d builderProv=%@ elapsedMs=%.1f remainingMs=%.1f transState=%@ cbFired=%d cbReady=%d title=«%@»",
                   call, [NSThread isMainThread] ? 1 : 0, builderCached ? 1 : 0,
                   transNegCached ? 1 : 0, abortedBySwitch ? 1 : 0,
                   builderInfo[@"provider"] ?: @"-",
                   elapsedBeforeWait * 1000.0, remaining * 1000.0,
                   preWaitReceipt[@"state"] ?: @"?",
                   transCallbackFired ? 1 : 0, transCallbackReady ? 1 : 0,
                   TLClipString(title, 40));
            if (![NSThread isMainThread] && remaining > 0) {
                waited = YES;
                CFTimeInterval waitDeadline = CACurrentMediaTime() + remaining;
                while (YES) {
                    if (__sync_fetch_and_add(&TLSetTTMLGeneration, 0) != myGeneration) {
                        abortedBySwitch = YES;
                        break;
                    }
                    NSTimeInterval sliceLeft = waitDeadline - CACurrentMediaTime();
                    if (sliceLeft <= 0) {
                        timedOut = YES;
                        break;
                    }
                    NSTimeInterval slice = MIN(sliceLeft, 0.15);
                    long semResult = dispatch_semaphore_wait(translationReady,
                        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(slice * NSEC_PER_SEC)));
                    if (semResult == 0) {
                        break;
                    }
                }
            }
            NSArray *lateTranslations =
                [TLTranslator translationsForLineTimes:lineTimes
                                                artist:artist
                                                 title:title
                                              duration:duration];
            TLDiag(@"firstplay.sync n=%lu waited=%d timedOut=%d aborted=%d cbFired=%d cbReady=%d ready=%d cached=%d elapsed=%.2f totalMs=%.1f title=«%@»",
                   call, waited, timedOut ? 1 : 0, abortedBySwitch ? 1 : 0,
                   transCallbackFired ? 1 : 0, transCallbackReady ? 1 : 0,
                   lateTranslations != nil, lateTranslations != nil,
                   -[started timeIntervalSinceNow],
                   (CACurrentMediaTime() - setTTMLCallStart) * 1000.0,
                   TLClipString(title, 40));
            if (lateTranslations) {
                TLMatchTrace(@"inject.late.begin lines=%lu translations=%lu",
                             (unsigned long)lineTimes.count,
                             (unsigned long)lateTranslations.count);
                NSString *rewritten =
                    [TLTTML injectTranslationsIntoTTML:ttml
                                              strategy:strategy
                                          translations:lateTranslations
                                                 style:effectiveStyle
                                                  type:type];
                if (rewritten.length > 0) {
                    TLMatchTrace(@"inject.late.applied in=%lu out=%lu",
                                 (unsigned long)ttml.length,
                                 (unsigned long)rewritten.length);
                    TLDiag(@"firstplay.sync.applied lines=%lu",
                           (unsigned long)lineTimes.count);
                    NSDictionary *receipt = [TLTranslator diagnosticForArtist:artist title:title duration:duration];
                    [TLTTMLBuilder recordTranslationProvider:receipt[@"provider"] state:@"ready"];
                    [TLTTMLBuilder recordFinalTTML:rewritten];
                    rewritten = TLCheckedDeliveryTTML(rewritten, originalAppleTTML, @"late",
                                                      artist, title, metadata[@"appleMusicID"], duration,
                                                      [TLTTMLBuilder lastWordTimingProvider],
                                                      receipt[@"provider"], @"ready");
                    %orig(rewritten);
                    return;
                }
                TLMatchTrace(@"inject.late.failed reason=rewrite-nil lines=%lu",
                             (unsigned long)lineTimes.count);
            }
            NSDictionary *receipt = [TLTranslator diagnosticForArtist:artist title:title duration:duration];
            NSString *missState = [receipt[@"state"] isEqual:@"pending"] ? @"pending" : @"missing";
            [TLTTMLBuilder recordTranslationProvider:nil state:missState];
            [TLTTMLBuilder recordFinalTTML:ttml];
            ttml = TLCheckedDeliveryTTML(ttml, originalAppleTTML, @"fallback-miss",
                                         artist, title, metadata[@"appleMusicID"], duration,
                                         [TLTTMLBuilder lastWordTimingProvider],
                                         receipt[@"provider"], missState);
            setTTMLReturnedAt = CACurrentMediaTime();
            __sync_lock_test_and_set(&setTTMLReturned, 1);
            TLDiag(@"diag.switch.fallback-miss n=%lu state=%@ timedOut=%d waited=%d builderCached=%d totalMs=%.1f title=«%@»",
                   call, missState, timedOut ? 1 : 0, waited ? 1 : 0,
                   builderCached ? 1 : 0,
                   (setTTMLReturnedAt - setTTMLCallStart) * 1000.0,
                   TLClipString(title, 40));
            %orig(ttml);
            return;
        }

        NSTimeInterval injectStart = CACurrentMediaTime();
        TLMatchTrace(@"inject.begin lines=%lu translations=%lu bytes=%lu",
                     (unsigned long)lineTimes.count,
                     (unsigned long)translations.count,
                     (unsigned long)ttml.length);
        NSString *rewritten = [TLTTML injectTranslationsIntoTTML:ttml
                                                        strategy:strategy
                                                    translations:translations
                                                           style:effectiveStyle
                                                            type:type];
        if (timingCall <= 30) {
            TLDiag(@"firstplay.timing inject=%.2fms",
                   (CACurrentMediaTime() - injectStart) * 1000.0);
        }
        if (rewritten.length > 0) {
            TLMatchTrace(@"inject.applied in=%lu out=%lu",
                         (unsigned long)ttml.length,
                         (unsigned long)rewritten.length);
            TLDiag(@"setTTML.out n=%lu in=%lu out=%lu outHash=%lu",
                   call,
                   (unsigned long)ttml.length,
                   (unsigned long)rewritten.length,
                   (unsigned long)rewritten.hash);
            TLDiag(@"firstplay.hit lines=%lu source=%@",
                   (unsigned long)lineTimes.count, metadata[@"source"]);
            if (!TLDiagMinimal) {
                TLDiagInjectionPaths(rewritten);
            }
            NSLog(@"[TransLyricEnhanced] injected translations (%lu -> %lu chars, strategy=%@)",
                  (unsigned long)ttml.length, (unsigned long)rewritten.length, settings.strategy);
            if (settings.debugLogging && !TLDiagMinimal) {
                NSString *event = [NSString stringWithFormat:
                    @"inject strategy=%@ mode=%@ in=%lu chars out=%lu chars",
                    settings.strategy, settings.mode,
                    (unsigned long)ttml.length, (unsigned long)rewritten.length];
                [[TLLogStore shared] appendEvent:event body:rewritten];
            }
            NSDictionary *receipt = [TLTranslator diagnosticForArtist:artist title:title duration:duration];
            [TLTTMLBuilder recordTranslationProvider:receipt[@"provider"] state:@"ready"];
            [TLTTMLBuilder recordFinalTTML:rewritten];
            rewritten = TLCheckedDeliveryTTML(rewritten, originalAppleTTML, @"hit",
                                              artist, title, metadata[@"appleMusicID"], duration,
                                              [TLTTMLBuilder lastWordTimingProvider],
                                              receipt[@"provider"], @"ready");
            %orig(rewritten);
            return;
        }
        TLMatchTrace(@"inject.failed reason=rewrite-nil lines=%lu",
                     (unsigned long)lineTimes.count);
        TLDiag(@"firstplay.inject-failed lines=%lu",
               (unsigned long)lineTimes.count);
        NSLog(@"[TransLyricEnhanced] translation injection failed, falling back to original TTML");
        [TLTTMLBuilder recordTranslationProvider:nil state:@"rewrite-failed"];
        [TLTTMLBuilder recordFinalTTML:ttml];
        ttml = TLCheckedDeliveryTTML(ttml, originalAppleTTML, @"fallback-rewrite-failed",
                                     artist, title, metadata[@"appleMusicID"], duration,
                                     [TLTTMLBuilder lastWordTimingProvider],
                                     nil, @"rewrite-failed");
    }

    %orig;
}

%end

%hook MPNowPlayingInfoCenter

- (void)setNowPlayingInfo:(NSDictionary *)info {
    %orig;
    NSString *title = [info[MPMediaItemPropertyTitle] isKindOfClass:[NSString class]]
        ? info[MPMediaItemPropertyTitle] : nil;
    NSString *artist = [info[MPMediaItemPropertyArtist] isKindOfClass:[NSString class]]
        ? info[MPMediaItemPropertyArtist] : nil;
    NSNumber *duration = info[MPMediaItemPropertyPlaybackDuration];
    double durationSeconds = [duration respondsToSelector:@selector(doubleValue)]
        ? duration.doubleValue : 0;
    NSString *appleMusicID = TLAppleMusicIDFromNowPlayingInfo(info);
    NSString *album = [info[MPMediaItemPropertyAlbumTitle] isKindOfClass:[NSString class]]
        ? info[MPMediaItemPropertyAlbumTitle] : nil;

    if (title.length == 0 && artist.length == 0 && appleMusicID.length == 0) {
        return;
    }

    NSString *source = @"MPNowPlayingInfoCenter.setNowPlayingInfo";
    if (TLIsAMLyricsLoaded()) {
        NSString *parsedTitle = nil;
        NSString *parsedArtist = nil;
        BOOL hasAMLyricsArtist = [TLSongCacheManager parseAMLyricsArtist:artist
                                                                outTitle:&parsedTitle
                                                               outArtist:&parsedArtist];
        NSDictionary *playerMeta = TLMetadataFromTrackedPlayer(appleMusicID);
        NSString *playerTitle = [playerMeta[@"title"] isKindOfClass:[NSString class]] ? playerMeta[@"title"] : @"";
        if (playerTitle.length > 0) {
            title = playerTitle;
            artist = [playerMeta[@"artist"] isKindOfClass:[NSString class]] ? playerMeta[@"artist"] : @"";
            if (durationSeconds <= 0 && [playerMeta[@"duration"] doubleValue] > 0) {
                durationSeconds = [playerMeta[@"duration"] doubleValue];
            }
            if (album.length == 0 && [playerMeta[@"album"] isKindOfClass:[NSString class]]) {
                album = playerMeta[@"album"];
            }
            if (appleMusicID.length == 0 && [playerMeta[@"appleMusicID"] isKindOfClass:[NSString class]]) {
                appleMusicID = playerMeta[@"appleMusicID"];
            }
            source = @"MPAVItem";
        } else if (hasAMLyricsArtist) {
            title = parsedTitle;
            artist = parsedArtist;
            source = @"MPNowPlayingInfoCenter-AMLyrics";
        } else {
            // AMLyrics is active and this update may carry a live lyric line in
            // title; do not clobber a trusted MPModelSong/MPAVItem snapshot.
            TLEnsureMetadataLock();
            [TLMetadataLock lock];
            BOOL keepExisting = TLMetadataSourceIsTrusted(TLMetadataSnapshot[@"source"]) &&
                TLMetadataSnapshotMatchesTrackContext(TLMetadataSnapshot, appleMusicID, album,
                                                      durationSeconds, nil);
            [TLMetadataLock unlock];
            if (keepExisting) {
                if (appleMusicID.length > 0 || album.length > 0) {
                    TLPrimeNowPlayingIdentity(appleMusicID, album, nil);
                }
                return;
            }
        }
    }

    if (title.length > 0 || artist.length > 0) {
        TLPrimeNowPlayingMetadata(artist, title, durationSeconds, source);
        TLPrimeNowPlayingIdentity(appleMusicID, album, nil);
    }
}

%end

// MARK: - Native model injection (experimental)

static __weak id TLSharedLyricsInfo = nil;

static BOOL TLNativeInjectionCached(void) {
    static BOOL cached = NO;
    static NSTimeInterval lastRefresh = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastRefresh > 2.0) {
        cached = [TLSettings current].nativeInjection;
        lastRefresh = now;
    }
    return cached;
}

static BOOL TLDebugLoggingCached(void) {
    return TLLoggingEnabled();
}

static BOOL TLNativeBackgroundCached(void) {
    static BOOL cached = YES;
    static NSTimeInterval lastRefresh = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastRefresh > 2.0) {
        cached = [[TLSettings current].nativeMode isEqualToString:TLNativeModeBackground];
        lastRefresh = now;
    }
    return cached;
}

@interface MSVLyricsSongInfo : NSObject
- (NSArray *)availableTranslations;
- (id)translatedTextForLyricsLine:(id)line language:(NSString *)language;
- (void)setLyricsLines:(NSArray *)lines;
- (void)setTranslationsMap:(NSDictionary *)map;
@end

@interface MSVLyricsTTMLParser : NSObject
- (void)setLyricsInfo:(id)info;
- (instancetype)initWithTTMLData:(NSData *)data;
@end

@interface MSVLyricsLine : NSObject
- (NSAttributedString *)primaryVocalText;
- (NSString *)translationKey;
@end

static char kTLParserTTMLDataKey;

static NSUInteger TLCountWordTimedLyricsLines(NSArray *lines) {
    NSUInteger wordLines = 0;
    for (id line in lines) {
        @try {
            NSArray *words = [line valueForKey:@"words"];
            if ([words isKindOfClass:[NSArray class]] && words.count > 0) {
                wordLines++;
            }
        } @catch (NSException *exception) {
        }
    }
    return wordLines;
}

static IMP TLOrigParserParseWithError = NULL;
static id TLParserParseWithError(id self, SEL _cmd, NSError * __autoreleasing *errorPtr) {
    NSError * __autoreleasing localError = nil;
    NSError * __autoreleasing *effectivePtr = errorPtr ? errorPtr : &localError;
    id result = TLOrigParserParseWithError
        ? ((id (*)(id, SEL, NSError * __autoreleasing *))TLOrigParserParseWithError)(self, _cmd, effectivePtr)
        : nil;
    if (TLLoggingEnabled()) {
        NSError *err = effectivePtr ? *effectivePtr : nil;
        NSArray *lines = nil;
        @try {
            if ([result respondsToSelector:@selector(lyricsLines)]) {
                lines = [result valueForKey:@"lyricsLines"];
            }
        } @catch (NSException *exception) {
        }
        NSUInteger wordLines = [lines isKindOfClass:[NSArray class]]
            ? TLCountWordTimedLyricsLines(lines) : 0;
        TLDiag(@"diag.parser.parse ok=%d lines=%lu wordLines=%lu errDomain=%@ errCode=%ld errDesc=%@",
               result != nil,
               (unsigned long)lines.count,
               (unsigned long)wordLines,
               err.domain ?: @"-",
               (long)(err ? err.code : 0),
               TLClipString(err.localizedDescription, 120));
        if (!result || err) {
            NSData *rawData = objc_getAssociatedObject(self, &kTLParserTTMLDataKey);
            if ([rawData isKindOfClass:[NSData class]] && rawData.length > 0) {
                NSString *rawStr = [[NSString alloc] initWithData:rawData encoding:NSUTF8StringEncoding];
                NSString *cleanHead = [[TLClipString(rawStr, 400)
                                        stringByReplacingOccurrencesOfString:@"\r" withString:@"\\r"]
                                       stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
                TLDiag(@"diag.parser.fail-head bytes=%lu head=«%@»",
                       (unsigned long)rawData.length, cleanHead ?: @"(non-utf8)");
            }
        }
    }
    return result;
}

static void TLInstallParserDiagnosticHooks(void) {
    Class parserClass = NSClassFromString(@"MSVLyricsTTMLParser");
    if (!parserClass) {
        return;
    }
    SEL parseSel = NSSelectorFromString(@"parseWithError:");
    Method method = class_getInstanceMethod(parserClass, parseSel);
    if (method && method_getNumberOfArguments(method) == 3) {
        char returnType[8] = {0};
        method_getReturnType(method, returnType, sizeof(returnType));
        if (returnType[0] == '@') {
            MSHookMessageEx(parserClass, parseSel,
                            (IMP)TLParserParseWithError, &TLOrigParserParseWithError);
            TLDiag(@"diag.parser.hook parseWithError=1");
        }
    }
}

%hook MSVLyricsTTMLParser

- (instancetype)initWithTTMLData:(NSData *)data {
    id result = %orig;
    if (result && data.length > 0 && TLLoggingEnabled()) {
        objc_setAssociatedObject(result, &kTLParserTTMLDataKey, [data copy],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    TLDiag(@"parser.init bytes=%lu hash=%lu",
           (unsigned long)data.length, (unsigned long)data.hash);
    if (TLDebugLoggingCached() && data.length > 0) {
        NSString *rawStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (rawStr.length > 0) {
            TLLogRawTTMLForStyleCapture(@"parser-init", rawStr);
        }
    }
    return result;
}

- (void)setLyricsInfo:(id)info {
    %orig;
    TLSharedLyricsInfo = info;
    if (TLDebugLoggingCached()) {
        NSArray *translations = [info respondsToSelector:@selector(availableTranslations)]
            ? [info availableTranslations] : nil;
        NSArray *lines = [info respondsToSelector:@selector(lyricsLines)]
            ? [info valueForKey:@"lyricsLines"] : nil;
        NSString *language = [info respondsToSelector:@selector(language)]
            ? [info valueForKey:@"language"] : @"?";
        NSUInteger wordLines = [lines isKindOfClass:[NSArray class]]
            ? TLCountWordTimedLyricsLines(lines) : 0;
        TLDiag(@"diag.parser.info language=%@ lines=%lu wordLines=%lu translations=%lu",
               language ?: @"?",
               (unsigned long)lines.count,
               (unsigned long)wordLines,
               (unsigned long)translations.count);
        if (!TLDiagMinimal) {
            [[TLLogStore shared] appendEvent:
                [NSString stringWithFormat:@"native-info language=%@ translations=%@ lines=%lu",
                 language ?: @"?", translations ?: @"?",
                 (unsigned long)[lines count]]
                                       body:nil];
        }
    }
}

%end

static void TLAttachBackgroundVocals(id info, NSString *source) {
    if (!TLNativeInjectionCached() || !TLNativeBackgroundCached()) {
        return;
    }
    NSArray *lines = [info valueForKey:@"lyricsLines"];
    if (lines.count == 0) {
        return;
    }

    Class translationTextClass = NSClassFromString(@"MSVLyricsTranslationText");
    Class wordClass = NSClassFromString(@"MSVLyricsWord");
    if (!wordClass) {
        return;
    }

    int attached = 0;
    for (id line in lines) {
        if (translationTextClass && [line isKindOfClass:translationTextClass]) {
            continue;
        }
        if ([line valueForKey:@"backgroundVocals"]) {
            continue;
        }

        id translation = nil;
        for (NSString *candidate in @[@"zh-Hans-CN", @"zh-Hans", @"zh-CN"]) {
            @try {
                id value = [info translatedTextForLyricsLine:line language:candidate];
                NSString *plain = [value isKindOfClass:[NSAttributedString class]]
                    ? [value string] : value;
                if ([plain isKindOfClass:[NSString class]] && plain.length > 0) {
                    translation = value;
                    break;
                }
            } @catch (NSException *exception) {
            }
        }
        if (!translation) {
            continue;
        }

        NSAttributedString *attributed = [translation isKindOfClass:[NSAttributedString class]]
            ? translation
            : [[NSAttributedString alloc] initWithString:translation];

        id word = [[wordClass alloc] init];
        [word setValue:attributed forKey:@"lyricsText"];
        [word setValue:line forKey:@"parentLine"];
        [word setValue:@(0) forKey:@"wordIndex"];
        [word setValue:[line valueForKey:@"startTime"] forKey:@"startTime"];
        [word setValue:[line valueForKey:@"endTime"] forKey:@"endTime"];

        [line setValue:word forKey:@"backgroundVocals"];
        [line setValue:@YES forKey:@"hasBackgroundVocal"];
        attached++;
    }

    if (TLDebugLoggingCached() && !TLDiagMinimal) {
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"native-background source=%@ attached=%d lines=%lu",
             source, attached, (unsigned long)lines.count]
                                   body:nil];
    }
}

%hook MSVLyricsSongInfo

- (NSArray *)availableTranslations {
    TLInstallViewLayerHooks();
    NSArray *original = %orig;
    if (TLDebugLoggingCached() && !TLDiagMinimal) {
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"native-availableTranslations %@", original]
                                   body:nil];
    }
    if (TLNativeInjectionCached()) {
        // Keep the UI on the original language; translations are appended by
        // the MSVLyricsLine hook below.
        return @[];
    }
    return original;
}

- (void)setLyricsLines:(NSArray *)lines {
    %orig;
    NSUInteger wordLines = TLLoggingEnabled() ? TLCountWordTimedLyricsLines(lines) : 0;
    TLDiag(@"parser.lines count=%lu wordLines=%lu",
           (unsigned long)lines.count, (unsigned long)wordLines);
    // A new song: re-arm the first-line harmony reservation from scratch.
    TLSawIntroOrFirstLine = NO;
    TLReservedLineView = nil;
    TLInterludeReservedLineView = nil;
    TLInterludeReserveActive = NO;
    TLInterludeLineView = nil;
    TLInterludePairs = [NSMapTable weakToWeakObjectsMapTable];
    TLInterludeState = TLInterludeIdle;
    TLInterludeStableSince = 0;
    TLInterludeLastContentOffset = 0;
    TLInterludeLastInstrumentalY = 0;
    TLInterludeStableTicks = 0;
    TLInterludeLayoutPending = NO;
    TLInterludeLayoutApplied = NO;
    TLInterludeMeasuringLayout = NO;
    TLInterludeMeasurementCount = 0;
    TLInterludeTargetWasSelected = NO;
    TLReserveGeometryLineView = nil;
    TLReserveGeometryDeadline = 0;
    TLReserveWatchSince = 0;
    TLReserveWatchStep = 0;
    TLReserveProbeEpoch++;
    TLNativeDisplayLinkLastAt = 0;
    TLNativeDisplayLinkFrames = 0;
    TLReserveRecoveryQuietSince = 0;
    TLReserveRecoverySelectedLine = nil;
    TLReserveRecoveryAttempts = 0;
    TLFirstLyricStart = -1;
    TLReserveActive = NO;
    TLReserveTimeLogged = NO;
    if (lines.count > 0) {
        @try {
            id first = lines.firstObject;
            NSNumber *startTime = [first valueForKey:@"startTime"];
            if ([startTime isKindOfClass:[NSNumber class]]) {
                TLFirstLyricStart = startTime.doubleValue;
                TLReserveActive = (TLFirstLyricStart > 0.5);
            }
            NSArray *words = [first valueForKey:@"words"];
            NSAttributedString *primary = [first valueForKey:@"primaryVocalText"];
            TLDiag(@"parser.firstLine key=%@ words=%lu bg=%d primaryLen=%lu",
                   [first valueForKey:@"translationKey"] ?: @"?",
                   (unsigned long)words.count,
                   [[first valueForKey:@"hasBackgroundVocal"] boolValue] ? 1 : 0,
                   (unsigned long)primary.length);
            TLDiag(@"reserve-arm intro=%.1f", TLFirstLyricStart);
        } @catch (NSException *exception) {
            TLDiag(@"parser.firstLine error=%@", exception.reason);
        }
    }
    TLDiag(@"firstplay.parser lines=%lu firstStart=%.2f reserve=%d",
           (unsigned long)lines.count, TLFirstLyricStart, TLReserveActive);
    TLResetStyleCaptureForNewSong();
    TLLogParsedLyricsModelForStyleCapture(self, lines);
    TLAttachBackgroundVocals(self, @"lines");
}

- (void)setTranslationsMap:(NSDictionary *)map {
    %orig;
    TLDiag(@"parser.translations keys=%@", [map allKeys]);
    // The translations map is populated after the lines, so this is the
    // earliest point where translatedTextForLyricsLine: can succeed.
    TLAttachBackgroundVocals(self, @"translationsMap");
}

%end

%hook MSVLyricsLine

- (NSAttributedString *)primaryVocalText {
    TLInstallViewLayerHooks();
    NSAttributedString *original = %orig;
    if (!TLNativeInjectionCached() || original.length == 0) {
        return original;
    }

    // MSVLyricsTranslationText is a subclass of MSVLyricsLine; do not append
    // a translation to a translation.
    Class translationTextClass = NSClassFromString(@"MSVLyricsTranslationText");
    if (translationTextClass && [self isKindOfClass:translationTextClass]) {
        return original;
    }

    // In background mode the translation lives in the line's background vocal
    // slot, which the renderer already draws in a secondary style.
    if (TLNativeBackgroundCached()) {
        return original;
    }

    static char kCombinedKey;
    NSAttributedString *cached = objc_getAssociatedObject(self, &kCombinedKey);
    if (cached) {
        return cached;
    }

    id info = TLSharedLyricsInfo;
    if (!info || ![info respondsToSelector:@selector(translatedTextForLyricsLine:language:)]) {
        return original;
    }

    id translation = nil;
    NSString *language = nil;
    for (NSString *candidate in @[@"zh-Hans-CN", @"zh-Hans", @"zh-CN"]) {
        @try {
            id value = [info translatedTextForLyricsLine:self language:candidate];
            NSString *plain = [value isKindOfClass:[NSAttributedString class]] ? [value string] : value;
            if ([plain isKindOfClass:[NSString class]] && plain.length > 0) {
                translation = value;
                language = candidate;
                break;
            }
        } @catch (NSException *exception) {
        }
    }

    if (!translation) {
        return original;
    }

    NSAttributedString *translated = [translation isKindOfClass:[NSAttributedString class]]
        ? translation
        : [[NSAttributedString alloc] initWithString:translation];

    NSMutableAttributedString *combined = [original mutableCopy];
    [combined appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
    NSRange translationRange = NSMakeRange(combined.length, translated.length);
    [combined appendAttributedString:translated];

    UIFont *baseFont = [original attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
    if (![baseFont isKindOfClass:[UIFont class]]) {
        baseFont = [UIFont systemFontOfSize:17];
    }
    UIFont *smallFont = [baseFont fontWithSize:baseFont.pointSize * 0.75];
    [combined addAttribute:NSFontAttributeName value:smallFont range:translationRange];
    [combined addAttribute:NSForegroundColorAttributeName
                     value:[UIColor colorWithWhite:0.55 alpha:1.0]
                     range:translationRange];

    objc_setAssociatedObject(self, &kCombinedKey, combined, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (TLDebugLoggingCached()) {
        NSString *key = [self respondsToSelector:@selector(translationKey)]
            ? [self translationKey] : nil;
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"native-line key=%@ lang=%@ orig=%lu trans=%lu",
             key ?: @"?", language ?: @"?",
             (unsigned long)original.length, (unsigned long)translated.length]
                                   body:nil];
    }

    return combined;
}

%end

static __thread BOOL TLReadingRealPlayerMuted = NO;

%hook AVPlayer

- (instancetype)initWithPlayerItem:(AVPlayerItem *)item {
    id result = %orig;
    if ([result isKindOfClass:[AVQueuePlayer class]]) {
        TLRegisterQueuePlayer((AVQueuePlayer *)result);
        TLScheduleQueuePrefetchCheck(@"avplayer.initWithPlayerItem");
    }
    return result;
}

- (void)replaceCurrentItemWithPlayerItem:(AVPlayerItem *)item {
    %orig;
    if ([self isKindOfClass:[AVQueuePlayer class]]) {
        TLRegisterQueuePlayer((AVQueuePlayer *)self);
        TLScheduleQueuePrefetchCheck(@"avplayer.replaceCurrentItem");
    }
}

- (BOOL)isMuted {
    if (!TLReadingRealPlayerMuted && TLForceUnmuteCached()) {
        return NO;
    }
    return %orig;
}

- (void)setMuted:(BOOL)muted {
    if (TLForceUnmuteCached()) {
        %orig(NO);
        return;
    }
    %orig;
}

%end

%hook AVQueuePlayer

- (instancetype)init {
    id result = %orig;
    if (result) {
        TLRegisterQueuePlayer((AVQueuePlayer *)result);
        TLScheduleQueuePrefetchCheck(@"queue.init");
    }
    return result;
}

- (instancetype)initWithItems:(NSArray<AVPlayerItem *> *)items {
    id result = %orig;
    if (result) {
        TLRegisterQueuePlayer((AVQueuePlayer *)result);
        TLScheduleQueuePrefetchCheck(@"queue.initWithItems");
    }
    return result;
}

- (void)insertItem:(AVPlayerItem *)item afterItem:(AVPlayerItem *)afterItem {
    %orig;
    TLRegisterQueuePlayer(self);
    TLScheduleQueuePrefetchCheck(@"queue.insertItem");
}

- (void)removeItem:(AVPlayerItem *)item {
    %orig;
    TLRegisterQueuePlayer(self);
    TLScheduleQueuePrefetchCheck(@"queue.removeItem");
}

- (void)removeAllItems {
    %orig;
    TLRegisterQueuePlayer(self);
    TLScheduleQueuePrefetchCheck(@"queue.removeAllItems");
}

- (void)advanceToNextItem {
    %orig;
    TLRegisterQueuePlayer(self);
    TLScheduleQueuePrefetchCheck(@"queue.advanceToNextItem");
}

%end

// MARK: - Diagnostics

/// Lists ObjC classes related to lyrics rendering plus a sample of their
/// methods. Written into the ring buffer so the Settings panel can copy it;
/// this is what we use to find a hook point for forcing translations.
static void TLDumpLyricClasses(void) {
    if (TLDiagMinimal) {
        return;
    }
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) {
        return;
    }
    Class *classes = (Class *)malloc(sizeof(Class) * (NSUInteger)count);
    if (!classes) {
        return;
    }
    count = objc_getClassList(classes, count);

    static const char *keywords[] = {
        "Lyric", "lyric", "TTML", "ttml", "Translat", "translat",
        "Syllable", "syllable", "Karaoke", "karaoke", "SongText", "songText"
    };
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        const char *name = class_getName(classes[i]);
        if (!name) {
            continue;
        }
        for (NSUInteger k = 0; k < sizeof(keywords) / sizeof(keywords[0]); k++) {
            if (strstr(name, keywords[k]) != NULL) {
                [hits addObject:[NSString stringWithUTF8String:name]];
                break;
            }
        }
    }
    free(classes);

    if (hits.count == 0) {
        return;
    }

    NSMutableString *body = [NSMutableString string];
    [body appendString:@"# classes\n"];
    [body appendString:[hits componentsJoinedByString:@"\n"]];
    [body appendString:@"\n\n# methods (first 20 lyric/ttml/translation classes, 40 methods each)\n"];

    int dumped = 0;
    for (NSString *name in hits) {
        if (dumped >= 20) {
            break;
        }
        if (!([name containsString:@"Lyric"] ||
              [name containsString:@"TTML"] ||
              [name containsString:@"Translat"])) {
            continue;
        }
        Class cls = NSClassFromString(name);
        if (!cls) {
            continue;
        }
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        [body appendFormat:@"\n## %@ (%u)\n", name, methodCount];
        for (unsigned int m = 0; m < methodCount && m < 40; m++) {
            [body appendFormat:@"- %s\n", sel_getName(method_getName(methods[m]))];
        }
        if (methods) {
            free(methods);
        }
        dumped++;
    }

    [[TLLogStore shared] appendEvent:
        [NSString stringWithFormat:@"classdump classes=%lu", (unsigned long)hits.count]
                               body:body];

    // Targeted dump for the classes that actually parse and render lyrics.
    NSArray<NSString *> *targets = @[
        @"MSVLyricsTTMLParser",
        @"MSVLyricsSongInfo",
        @"MSVLyricsLine",
        @"MSVLyricsWord",
        @"MSVLyricsTextElement",
        @"MSVLyricsTranslation",
        @"MSVLyricsTranslationText",
        @"MSVLyricsElement",
        @"MusicLyricsLoader",
        @"MPModelLyrics",
        @"MPModelLyricsKind",
        @"MusicCoreUI.SyncedLyricsManager",
        @"MusicCoreUI.Lyrics",
        @"MusicCoreUI.SyncedLyricsLineView",
        @"MusicCoreUI.SyncedLyricsViewController",
        @"MusicNowPlayingLyricsViewController",
        @"MusicApplication.StaticLyricsViewController",
    ];
    NSMutableString *targetBody = [NSMutableString string];
    for (NSString *name in targets) {
        Class cls = NSClassFromString(name);
        if (!cls) {
            [targetBody appendFormat:@"\n## %@ MISSING\n", name];
            continue;
        }
        Class superclass = class_getSuperclass(cls);
        [targetBody appendFormat:@"\n## %@ : %s\n", name,
            superclass ? class_getName(superclass) : "nil"];

        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        [targetBody appendFormat:@"methods(%u):\n", methodCount];
        for (unsigned int i = 0; i < methodCount && i < 80; i++) {
            [targetBody appendFormat:@"- %s\n", sel_getName(method_getName(methods[i]))];
        }
        if (methods) {
            free(methods);
        }

        unsigned int propertyCount = 0;
        objc_property_t *properties = class_copyPropertyList(cls, &propertyCount);
        [targetBody appendFormat:@"properties(%u):\n", propertyCount];
        for (unsigned int i = 0; i < propertyCount && i < 60; i++) {
            [targetBody appendFormat:@"p %s %s\n",
                property_getName(properties[i]), property_getAttributes(properties[i])];
        }
        if (properties) {
            free(properties);
        }

        unsigned int ivarCount = 0;
        Ivar *ivars = class_copyIvarList(cls, &ivarCount);
        [targetBody appendFormat:@"ivars(%u):\n", ivarCount];
        for (unsigned int i = 0; i < ivarCount && i < 60; i++) {
            [targetBody appendFormat:@"i %s %s\n",
                ivar_getName(ivars[i]), ivar_getTypeEncoding(ivars[i])];
        }
        if (ivars) {
            free(ivars);
        }
    }
    [[TLLogStore shared] appendEvent:@"classdump-targets" body:targetBody];

    NSLog(@"[TransLyricEnhanced] classdump classes=%lu", (unsigned long)hits.count);
}

// MARK: - View-layer translation overlay (experimental)

static IMP TLOrigLineViewInitWithFrame = NULL;
static IMP TLOrigLineViewInitWithCoder = NULL;
static IMP TLOrigLineViewSetFrame = NULL;
static CGSize (*TLOrigLineViewSizeThatFits)(id, SEL, CGSize) = NULL;
static IMP TLOrigViewControllerDidLayout = NULL;
static IMP TLOrigViewControllerDisplayLinkFired = NULL;
static IMP TLOrigViewControllerViewDidAppear = NULL;
static IMP TLOrigViewControllerViewDidDisappear = NULL;
static const NSInteger TLTranslationLabelTag = 0x7E57;
static unsigned long TLLineViewCounter = 0;

static BOOL TLViewLayerCached(void) {
    static BOOL cached = NO;
    static NSTimeInterval lastRefresh = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastRefresh > 2.0) {
        cached = [TLSettings current].viewLayerTranslation;
        lastRefresh = now;
    }
    return cached;
}

static void TLAddTranslationLabel(UIView *view) {
    if (!view) {
        return;
    }
    UILabel *label = (UILabel *)[view viewWithTag:TLTranslationLabelTag];
    if (label) {
        return;
    }
    label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.tag = TLTranslationLabelTag;
    label.text = @"【译】";
    label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    label.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    label.textAlignment = NSTextAlignmentCenter;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.layer.zPosition = 1000;
    [view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:8],
        [label.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-8],
        [label.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-2],
    ]];
}

static void TLDumpViewTree(UIView *view, int depth, int maxDepth, NSMutableString *out) {
    if (!view || depth > maxDepth) {
        return;
    }
    for (int i = 0; i < depth; i++) {
        [out appendString:@"  "];
    }
    [out appendFormat:@"%@ frame=%@ hidden=%d\n",
        NSStringFromClass([view class]), NSStringFromCGRect(view.frame), view.hidden];
    for (UIView *subview in view.subviews) {
        TLDumpViewTree(subview, depth + 1, maxDepth, out);
    }
}

static void TLDumpWindowTree(NSString *reason) {
    if (TLDiagMinimal || !TLDebugLoggingCached()) {
        return;
    }
    UIApplication *application = [UIApplication sharedApplication];
    NSMutableString *out = [NSMutableString string];
    for (UIWindow *window in application.windows) {
        [out appendFormat:@"\n# window %@ hidden=%d level=%f\n",
            NSStringFromClass([window class]), window.hidden, window.windowLevel];
        TLDumpViewTree(window, 0, 6, out);
    }
    [[TLLogStore shared] appendEvent:
        [NSString stringWithFormat:@"window-tree %@", reason] body:out];
}

static IMP TLOrigViewDidMoveToWindow = NULL;

static void TLViewDidMoveToWindow(id self, SEL _cmd) {
    if (TLOrigViewDidMoveToWindow) {
        ((void (*)(id, SEL))TLOrigViewDidMoveToWindow)(self, _cmd);
    }
    NSString *name = NSStringFromClass([self class]);

    if (TLViewLayerCached() &&
        [name containsString:@"SBS_TextContentView"] &&
        ![name containsString:@"TextView"]) {
        UIView *contentView = (UIView *)self;
        UIView *lineView = contentView.superview;
        while (lineView &&
               ![NSStringFromClass([lineView class]) isEqualToString:@"MusicCoreUI.SyncedLyricsLineView"]) {
            lineView = lineView.superview;
        }

        static unsigned long contentCount = 0;
        unsigned long contentCall = __sync_fetch_and_add(&contentCount, 1) + 1;
        if (!TLDiagMinimal && contentCall <= 5) {
            [[TLLogStore shared] appendEvent:
                [NSString stringWithFormat:@"view-content#%lu class=%@ super=%@ line=%@",
                 contentCall, name,
                 NSStringFromClass([contentView.superview class]),
                 lineView ? @"yes" : @"no"]
                                       body:nil];
        }

        if (lineView) {
            TLAddTranslationLabel(lineView);

            CGRect contentFrame = contentView.frame;
            CGRect lineFrame = lineView.frame;
            CGFloat minimumHeight = CGRectGetMaxY(contentFrame) + 20;
            if (contentFrame.size.height > 0 && lineFrame.size.height < minimumHeight) {
                lineFrame.size.height = minimumHeight;
                lineView.frame = lineFrame;
            }

            [lineView setNeedsLayout];
            [lineView invalidateIntrinsicContentSize];
            [lineView.superview setNeedsLayout];

            static unsigned long labelCount = 0;
            unsigned long labelCall = __sync_fetch_and_add(&labelCount, 1) + 1;
            if (labelCall <= 5) {
                [[TLLogStore shared] appendEvent:
                    [NSString stringWithFormat:@"view-label#%lu added frame=%@ subviews=%lu",
                     labelCall, NSStringFromCGRect(lineView.frame),
                     (unsigned long)lineView.subviews.count]
                                       body:nil];
            }
        }
    }

    if (!([name containsString:@"Lyric"] || [name containsString:@"Line"] ||
          [name containsString:@"Glyph"] || [name containsString:@"Syllable"] ||
          [name containsString:@"Synced"])) {
        return;
    }
    static unsigned long moveCount = 0;
    unsigned long call = __sync_fetch_and_add(&moveCount, 1) + 1;
    if (!TLDiagMinimal && call <= 60) {
        UIView *view = (UIView *)self;
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"view-move#%lu class=%@ frame=%@ subviews=%lu",
             call, name, NSStringFromCGRect(view.frame),
             (unsigned long)view.subviews.count]
                                   body:nil];
    }
}

static id TLLineViewInitWithFrame(id self, SEL _cmd, CGRect frame) {
    id (*orig)(id, SEL, CGRect) = (id (*)(id, SEL, CGRect))TLOrigLineViewInitWithFrame;
    if (!orig) {
        return nil;
    }
    id result = orig(self, _cmd, frame);
    UIView *view = (UIView *)self;
    unsigned long call = __sync_fetch_and_add(&TLLineViewCounter, 1) + 1;
    if (!TLDiagMinimal && call <= 5) {
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"view-line init#%lu class=%@ frame=%@ subviews=%lu",
             call, NSStringFromClass([view class]), NSStringFromCGRect(view.frame),
             (unsigned long)view.subviews.count]
                                   body:nil];
    }
    if (result && TLViewLayerCached()) {
        TLAddTranslationLabel((UIView *)result);
    }
    return result;
}

static id TLLineViewInitWithCoder(id self, SEL _cmd, NSCoder *coder) {
    id (*orig)(id, SEL, NSCoder *) = (id (*)(id, SEL, NSCoder *))TLOrigLineViewInitWithCoder;
    if (!orig) {
        return nil;
    }
    id result = orig(self, _cmd, coder);
    UIView *view = (UIView *)self;
    unsigned long call = __sync_fetch_and_add(&TLLineViewCounter, 1) + 1;
    if (!TLDiagMinimal && call <= 5) {
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"view-line coder#%lu class=%@ frame=%@ subviews=%lu",
             call, NSStringFromClass([view class]), NSStringFromCGRect(view.frame),
             (unsigned long)view.subviews.count]
                                   body:nil];
    }
    if (result && TLViewLayerCached()) {
        TLAddTranslationLabel((UIView *)result);
    }
    return result;
}

static id TLReadObjectIvar(id object, const char *name);
static BOOL TLReadBoolIvar(id object, const char *name);
static UIView *TLFindSubviewWithClassName(UIView *root, NSString *fragment);
static BOOL TLLineIsSelected(UIView *line);
static void TLApplyReserveHeight(UIScrollView *scrollView,
                                 NSArray<UIView *> *lineViews,
                                 UIView *lineView,
                                 BOOL reserve);

static NSString *TLLabelStyleSummaryForDiag(UILabel *label) {
    if (![label isKindOfClass:[UILabel class]]) {
        return @"";
    }
    NSString *fontDesc = TLFormatFontForDiag(label.font);
    NSString *colorDesc = TLFormatColorForDiag(label.textColor);
    NSAttributedString *attr = label.attributedText;
    NSString *runs = (attr.length > 0) ? TLFormatAttributedRunsForDiag(attr, 4) : @"";
    NSString *plain = TLEscapeSingleLineForDiag(label.text, 50);
    return [NSString stringWithFormat:@"font=%@ color=%@ lines=%ld attrRuns=[%@] text=«%@»",
            fontDesc, colorDesc, (long)label.numberOfLines, runs, plain];
}

static void TLAppendViewTreeStyleDiag(UIView *view, int depth, int maxDepth,
                                      NSMutableArray<NSString *> *out,
                                      NSUInteger maxNodes) {
    if (!view || depth > maxDepth || out.count >= maxNodes) {
        return;
    }
    NSString *clsName = NSStringFromClass([view class]);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%d:%@ frame=%.0f,%.0f,%.0fx%.0f h=%d a=%.2f",
                      depth, clsName,
                      view.frame.origin.x, view.frame.origin.y,
                      view.frame.size.width, view.frame.size.height,
                      view.hidden ? 1 : 0, view.alpha]];
    if ([view isKindOfClass:[UILabel class]]) {
        [parts addObject:TLLabelStyleSummaryForDiag((UILabel *)view)];
    } else if ([view isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)view;
        NSString *runs = (tv.attributedText.length > 0)
            ? TLFormatAttributedRunsForDiag(tv.attributedText, 4) : @"";
        [parts addObject:[NSString stringWithFormat:@"font=%@ attrRuns=[%@] text=«%@»",
                          TLFormatFontForDiag(tv.font), runs,
                          TLEscapeSingleLineForDiag(tv.text, 50)]];
    } else if ([clsName containsString:@"MusicTextContentView"] ||
               [clsName containsString:@"SBS_TextContentView"]) {
        TLLogClassIvarsOnce([view class]);
        for (NSString *ivarName in @[@"label", @"selectedLabel", @"primaryTextView", @"backgroundTextView"]) {
            id ivarVal = TLReadObjectIvar(view, ivarName.UTF8String);
            if (!ivarVal) {
                continue;
            }
            if ([ivarVal isKindOfClass:[UILabel class]]) {
                [parts addObject:[NSString stringWithFormat:@"ivar.%@={%@}",
                                  ivarName, TLLabelStyleSummaryForDiag((UILabel *)ivarVal)]];
            } else {
                NSString *subText = @"";
                id attrVal = TLSafeValueForKey(ivarVal, @"attributedText");
                if ([attrVal isKindOfClass:[NSAttributedString class]]) {
                    subText = TLFormatAttributedRunsForDiag((NSAttributedString *)attrVal, 3);
                } else {
                    id txtVal = TLSafeValueForKey(ivarVal, @"text");
                    if ([txtVal isKindOfClass:[NSString class]]) {
                        subText = TLEscapeSingleLineForDiag((NSString *)txtVal, 40);
                    }
                }
                [parts addObject:[NSString stringWithFormat:@"ivar.%@=%@(%@)",
                                  ivarName, NSStringFromClass([ivarVal class]), subText]];
            }
        }
        id contentAttr = TLReadObjectIvar(view, "attributedText") ?: TLSafeValueForKey(view, @"attributedText");
        if ([contentAttr isKindOfClass:[NSAttributedString class]]) {
            [parts addObject:[NSString stringWithFormat:@"ivar.attr=[%@]",
                              TLFormatAttributedRunsForDiag((NSAttributedString *)contentAttr, 4)]];
        }
    }
    [out addObject:[parts componentsJoinedByString:@" "]];
    for (UIView *subview in view.subviews) {
        if (out.count >= maxNodes) {
            break;
        }
        TLAppendViewTreeStyleDiag(subview, depth + 1, maxDepth, out, maxNodes);
    }
}

static void TLLogLineViewHierarchyForStyleCapture(UIView *lineView, CGSize outSize) {
    if (!lineView || !TLDebugLoggingCached()) {
        return;
    }
    NSValue *ptrVal = [NSValue valueWithPointer:(__bridge const void *)lineView];
    NSLock *lock = TLStyleCaptureLock();
    [lock lock];
    if (TLStyleCaptureLineViewCount >= 12 ||
        [TLStyleCaptureLineViewPtrs() containsObject:ptrVal]) {
        [lock unlock];
        return;
    }
    [TLStyleCaptureLineViewPtrs() addObject:ptrVal];
    TLStyleCaptureLineViewCount++;
    unsigned long sampleIdx = TLStyleCaptureLineViewCount;
    [lock unlock];

    TLLogClassIvarsOnce([lineView class]);
    NSMutableArray<NSString *> *nodes = [NSMutableArray array];
    TLAppendViewTreeStyleDiag(lineView, 0, 4, nodes, 18);
    NSString *treeStr = [nodes componentsJoinedByString:@" | "];
    TLDiag(@"diag.style.view#%lu out=%.1fx%.1f tree=%@",
           sampleIdx, outSize.width, outSize.height, TLClipString(treeStr, 1800));
}

static CGSize TLLineViewSizeThatFits(id self, SEL _cmd, CGSize size) {
    if (!TLOrigLineViewSizeThatFits) {
        return size;
    }
    static unsigned long diagCount = 0;
    unsigned long diagCall = __sync_fetch_and_add(&diagCount, 1) + 1;
    CGSize result = TLOrigLineViewSizeThatFits(self, _cmd, size);
    TLLogLineViewHierarchyForStyleCapture((UIView *)self, result);
    if (TLInterludeMeasuringLayout && (UIView *)self == TLInterludeReservedLineView)
        TLInterludeMeasurementCount++;
    static unsigned long labelDiagCount = 0;
    unsigned long labelCall = __sync_fetch_and_add(&labelDiagCount, 1) + 1;
    if (labelCall <= 12) {
        UIView *content = TLFindSubviewWithClassName((UIView *)self,
                                                     @"MusicTextContentView");
        UILabel *label = content
            ? (UILabel *)TLFindSubviewWithClassName(content, @"UILabel") : nil;
        if ([label isKindOfClass:[UILabel class]]) {
            TLDiag(@"line-label#%lu h=%.1f lines=%ld text=%lu«%@»",
                   labelCall, result.height, (long)label.numberOfLines,
                   (unsigned long)label.text.length,
                   TLClipString(label.text, 60));
        }
    }
    // Only reserve the extra row when a translation label is actually
    // attached; otherwise leave the native layout untouched.
    if (TLViewLayerCached() && [(UIView *)self viewWithTag:TLTranslationLabelTag]) {
        result.height += 16;
    }
    // The renderer only counts a line's harmony lane while selected. Reserve
    // it for the first line and the line after a detected instrumental break.
    UIView *container = TLReadObjectIvar(self, "containerView");
    UIView *content = TLFindSubviewWithClassName(container ?: (UIView *)self,
                                                 @"SBS_TextContentView");
    BOOL reserveFirstLine = (content && TLReserveActive);
    if (reserveFirstLine) {
        if (TLReservedLineView == nil) {
            TLReservedLineView = (UIView *)self;
        }
        if ((UIView *)self == TLReservedLineView &&
            !TLReadBoolIvar(content, "isSelected")) {
            UIView *backgroundTextView =
                TLReadObjectIvar(content, "backgroundTextView");
            if (backgroundTextView) {
                CGFloat backgroundHeight =
                    [(id)backgroundTextView sizeThatFits:size].height;
                if (backgroundHeight > 1.0) {
                    result.height += backgroundHeight + TLHarmonyRowSpacing;
                }
            }
        }
    }
    if (content && TLInterludeReserveActive &&
        (UIView *)self == TLInterludeReservedLineView &&
        !TLReadBoolIvar(content, "isSelected")) {
        UIView *backgroundTextView =
            TLReadObjectIvar(content, "backgroundTextView");
        if (backgroundTextView) {
            CGFloat backgroundHeight =
                [(id)backgroundTextView sizeThatFits:size].height;
            if (backgroundHeight > 1.0) {
                result.height += backgroundHeight + TLHarmonyRowSpacing;
            }
        }
    }
    if (diagCall <= 5) {
        TLDiag(@"sizeThatFits#%lu in=%.1fx%.1f out=%.1fx%.1f",
               diagCall, size.width, size.height, result.width, result.height);
    }
    return result;
}

static void TLLineViewSetFrame(id self, SEL _cmd, CGRect frame) {
    static unsigned long diagCount = 0;
    unsigned long diagCall = __sync_fetch_and_add(&diagCount, 1) + 1;
    CGRect incoming = frame;
    UIView *view = (UIView *)self;
    UILabel *label = (UILabel *)[view viewWithTag:TLTranslationLabelTag];
    if (label) {
        CGFloat contentHeight = 0;
        for (UIView *subview in view.subviews) {
            if (subview != label) {
                contentHeight = MAX(contentHeight, CGRectGetMaxY(subview.frame));
            }
        }
        CGFloat minimumHeight = contentHeight + 20;
        if (frame.size.height < minimumHeight) {
            frame.size.height = minimumHeight;
        }
    }
    if (diagCall <= 5) {
        TLDiag(@"setFrame#%lu in=%@ out=%@",
               diagCall, NSStringFromCGRect(incoming), NSStringFromCGRect(frame));
    }
    if (TLOrigLineViewSetFrame) {
        ((void (*)(id, SEL, CGRect))TLOrigLineViewSetFrame)(self, _cmd, frame);
    }
}

static UIScrollView *TLDiagFindScrollView(UIView *view) {
    if ([view isKindOfClass:[UIScrollView class]]) {
        return (UIScrollView *)view;
    }
    for (UIView *subview in view.subviews) {
        UIScrollView *found = TLDiagFindScrollView(subview);
        if (found) {
            return found;
        }
    }
    return nil;
}



static id TLReadObjectIvar(id object, const char *name) {
    if (!object) {
        return nil;
    }
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) {
        return nil;
    }
    return object_getIvar(object, ivar);
}

static BOOL TLReadBoolIvar(id object, const char *name) {
    if (!object) {
        return NO;
    }
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) {
        return NO;
    }
    return *(const BOOL *)((const char *)(__bridge const void *)object +
                           ivar_getOffset(ivar));
}

static UIView *TLFindSubviewWithClassName(UIView *root, NSString *fragment) {
    for (UIView *subview in root.subviews) {
        NSString *name = NSStringFromClass([subview class]);
        if ([name containsString:fragment]) {
            return subview;
        }
        UIView *found = TLFindSubviewWithClassName(subview, fragment);
        if (found) {
            return found;
        }
    }
    return nil;
}

static BOOL TLLineIsSelected(UIView *line) {
    if (!line) {
        return NO;
    }
    UIView *container = TLReadObjectIvar(line, "containerView") ?: line;
    UIView *textContent = TLFindSubviewWithClassName(container,
                                                     @"SBS_TextContentView");
    if (textContent && TLReadBoolIvar(textContent, "isSelected")) {
        return YES;
    }
    UIView *instrumentalContent = TLFindSubviewWithClassName(
        container, @"InstrumentalContentView");
    return instrumentalContent &&
           TLReadBoolIvar(instrumentalContent, "isSelected");
}

/// Keep diagnostics local to the reserved row and its immediate successor.
/// No lyric text, full view trees, or per-tick persistent logging.
static void TLLogReserveGeometry(UIScrollView *scrollView,
                                 NSArray<UIView *> *lineViews,
                                 UIView *lineView,
                                 NSString *phase) {
    if (!lineView) {
        return;
    }
    NSUInteger index = [lineViews indexOfObjectIdenticalTo:lineView];
    if (index == NSNotFound) {
        return;
    }
    // Collapsing dots can sort between two lyric rows. They are not the
    // successor lyric and must not be reported as an overlapping second line.
    UIView *next = nil;
    for (NSUInteger i = index + 1; i < lineViews.count; i++) {
        UIView *candidate = lineViews[i];
        UIView *container = TLReadObjectIvar(candidate, "containerView") ?: candidate;
        if (TLFindSubviewWithClassName(container, @"SBS_TextContentView")) {
            next = candidate;
            break;
        }
    }
    CGFloat nativeHeight = TLOrigLineViewSizeThatFits
        ? TLOrigLineViewSizeThatFits(lineView, @selector(sizeThatFits:),
              CGSizeMake(MAX(lineView.bounds.size.width, 1.0), CGFLOAT_MAX)).height
        : -1;
    TLMatchTrace(@"reserve.geometry phase=%@ row=%lu selected=%d y=%.1f h=%.1f boundsH=%.1f scaleY=%.3f native=%.1f nextSelected=%d nextY=%.1f nextH=%.1f gap=%.1f offset=%.1f contentH=%.1f",
                 phase, (unsigned long)index, TLLineIsSelected(lineView),
                 lineView.frame.origin.y, lineView.frame.size.height,
                 lineView.bounds.size.height, lineView.transform.d, nativeHeight,
                 TLLineIsSelected(next), next ? next.frame.origin.y : -1,
                 next ? next.frame.size.height : -1,
                 next ? next.frame.origin.y - CGRectGetMaxY(lineView.frame) : -1,
                 scrollView.contentOffset.y, scrollView.contentSize.height);
}

static NSArray<UIViewPropertyAnimator *> *TLCurrentNativeAnimators(UIViewController *controller) {
    NSArray *objects = [TLNativeAnimationInspector currentAnimatorsForController:controller];
    if (!objects) return nil;
    for (id object in objects) {
        if (![object isKindOfClass:UIViewPropertyAnimator.class]) return nil;
    }
    return objects;
}

static NSString *TLNativeAnimatorSummary(UIViewController *controller) {
    NSArray<UIViewPropertyAnimator *> *animators = TLCurrentNativeAnimators(controller);
    if (!animators) return @"?";
    NSMutableArray<NSString *> *states = [NSMutableArray array];
    NSUInteger inactive = 0, active = 0, stopped = 0, unknown = 0, running = 0;
    for (UIViewPropertyAnimator *animator in animators) {
        switch (animator.state) {
            case UIViewAnimatingStateInactive: inactive++; break;
            case UIViewAnimatingStateActive: active++; break;
            case UIViewAnimatingStateStopped: stopped++; break;
            default: unknown++; break;
        }
        if (animator.running) running++;
        if (states.count < 4)
            [states addObject:[NSString stringWithFormat:@"%ld/%d/%.3f",
                (long)animator.state, animator.running, animator.fractionComplete]];
    }
    return [NSString stringWithFormat:@"%lu(i=%lu a=%lu s=%lu u=%lu run=%lu)[%@]",
        (unsigned long)animators.count, (unsigned long)inactive, (unsigned long)active,
        (unsigned long)stopped, (unsigned long)unknown, (unsigned long)running,
        [states componentsJoinedByString:@","]];
}

static void TLLogReserveEngine(UIViewController *controller,
                               NSArray<UIView *> *lineViews,
                               NSString *phase) {
    UIView *visibleDots = TLReadObjectIvar(controller, "instrumentalBreakVisibleView");
    CADisplayLink *link = TLReadObjectIvar(controller, "displayLink");
    UIScrollView *scroll = TLReadObjectIvar(controller, "scrollView");
    NSTimer *permitTimer = TLReadObjectIvar(controller, "allowAnimateToNextLineAfterScrollTimer");
    NSUInteger selectedCount = 0, selectedIndex = NSNotFound;
    for (NSUInteger i = 0; i < lineViews.count; i++) {
        if (TLLineIsSelected(lineViews[i])) {
            selectedCount++;
            if (selectedIndex == NSNotFound) selectedIndex = i;
        }
    }
    TLMatchTrace(@"reserve.engine phase=%@ selected=%lu first=%ld animating=%d scrollPermit=%d tapPending=%d link=%d paused=%d frames=%lu linkAge=%.2f dragging=%d tracking=%d decel=%d offset=%.1f permitTimer=%d dots=%d dotsSelected=%d dotsH=%.1f pending=%d applied=%d animators=%@",
        phase, (unsigned long)selectedCount,
        selectedIndex == NSNotFound ? -1L : (long)selectedIndex,
        TLReadBoolIvar(controller, "isAnimating"),
        TLReadBoolIvar(controller, "allowAnimateToNextLineAfterScroll"),
        TLReadBoolIvar(controller, "needsTapHandling"),
        link != nil, link ? link.paused : NO, TLNativeDisplayLinkFrames,
        TLNativeDisplayLinkLastAt > 0 ? CACurrentMediaTime() - TLNativeDisplayLinkLastAt : -1,
        scroll.dragging, scroll.tracking, scroll.decelerating,
        scroll.contentOffset.y, permitTimer.valid, visibleDots != nil,
        TLLineIsSelected(visibleDots), visibleDots ? visibleDots.bounds.size.height : -1,
        TLInterludeLayoutPending, TLInterludeLayoutApplied,
        TLNativeAnimatorSummary(controller));
}

static void TLLogReserveClock(NSString *phase) {
    TLLoadMediaRemote();
    if (!TLGetNowPlayingInfo) {
        TLMatchTrace(@"reserve.clock phase=%@ action=unavailable", phase);
        return;
    }
    NSUInteger epoch = TLReserveProbeEpoch;
    CFTimeInterval requestedAt = CACurrentMediaTime();
    // Never use the synchronous metadata helper or a semaphore on the main
    // thread. Ignore callbacks belonging to another song, visit or closed page.
    TLGetNowPlayingInfo(dispatch_get_main_queue(), ^(CFDictionaryRef raw) {
        if (epoch != TLReserveProbeEpoch) return;
        NSDictionary *info = (__bridge NSDictionary *)raw;
        id elapsed = TLNowPlayingElapsedKey ? info[(__bridge NSString *)TLNowPlayingElapsedKey] : nil;
        id rate = TLNowPlayingRateKey ? info[(__bridge NSString *)TLNowPlayingRateKey] : nil;
        TLMatchTrace(@"reserve.clock phase=%@ elapsed=%@ rate=%@ callbackMs=%.0f",
            phase, [elapsed isKindOfClass:NSNumber.class] ? elapsed : @"?",
            [rate isKindOfClass:NSNumber.class] ? rate : @"?",
            (CACurrentMediaTime() - requestedAt) * 1000);
    });
}

static void TLReserveWatchTick(UIViewController *controller,
                                NSArray<UIView *> *lineViews,
                                CFTimeInterval now) {
    static const double sampleAt[] = {1, 4, 12, 24};
    if (TLReserveWatchSince <= 0 || TLReserveWatchStep >= 4 ||
        now - TLReserveWatchSince < sampleAt[TLReserveWatchStep]) return;
    NSString *phase = [NSString stringWithFormat:@"seek-watch+%.0f", sampleAt[TLReserveWatchStep++]];
    TLLogReserveEngine(controller, lineViews, phase);
    TLLogReserveClock(phase);
}

/// Apply the reservation height to the reserved line right away. The
/// renderer caches measured heights and only re-measures on its own schedule,
/// so a layout invalidation is not enough for an immediate visual change.
static void TLApplyReserveHeight(UIScrollView *scrollView,
                                 NSArray<UIView *> *lineViews,
                                 UIView *lineView,
                                 BOOL reserve) {
    if (!lineView || !TLOrigLineViewSizeThatFits ||
        ![lineViews containsObject:lineView]) {
        return;
    }
    CGFloat width = lineView.bounds.size.width;
    if (width < 1.0) {
        width = 309.4;
    }
    CGSize fit = CGSizeMake(width, CGFLOAT_MAX);
    UIView *container = TLReadObjectIvar(lineView, "containerView") ?: lineView;
    UIView *content = TLFindSubviewWithClassName(container, @"SBS_TextContentView");
    BOOL selected = content && TLReadBoolIvar(content, "isSelected");
    if (selected && reserve) {
        // The renderer's selected height already includes the harmony lane.
        // Adding it again here doubled the row and widened the gap below it
        // when returning to the first line from later in the song.
        TLMatchTrace(@"reserve.apply row=%lu active=%d selected=1 action=skip-selected",
                     (unsigned long)[lineViews indexOfObjectIdenticalTo:lineView], reserve);
        return;
    }
    CGFloat nativeHeight = TLOrigLineViewSizeThatFits(
        lineView, @selector(sizeThatFits:), fit).height;
    CGFloat target = nativeHeight;
    CGFloat extra = 0;
    if (reserve) {
        UIView *backgroundTextView = TLReadObjectIvar(content, "backgroundTextView");
        if (backgroundTextView) {
            CGFloat backgroundHeight = [(id)backgroundTextView sizeThatFits:fit].height;
            if (backgroundHeight > 1.0) {
                extra = backgroundHeight + TLHarmonyRowSpacing;
                target += extra;
            }
        }
    }
    CGFloat current = lineView.frame.size.height;
    CGFloat delta = target - current;
    TLMatchTrace(@"reserve.apply row=%lu active=%d selected=%d current=%.1f native=%.1f extra=%.1f target=%.1f delta=%.1f action=%@",
                 (unsigned long)[lineViews indexOfObjectIdenticalTo:lineView],
                 reserve, selected, current, nativeHeight, extra, target, delta,
                 fabs(delta) < 0.5 || (reserve ? current >= target - 2.0
                                                       : current <= target + 2.0)
                     ? @"keep-native" : @"resize");
    if (fabs(delta) < 0.5) {
        return;
    }
    // The renderer's own frame is a little shorter than sizeThatFits (about
    // 1.6pt on this system). When it has already resized the line, leave its
    // value alone instead of nudging it by that rounding difference.
    if (reserve) {
        if (current >= target - 2.0) {
            return;
        }
    } else if (current <= target + 2.0) {
        return;
    }
    CGRect frame = lineView.frame;
    frame.size.height = target;
    lineView.frame = frame;
    BOOL after = NO;
    for (UIView *line in lineViews) {
        if (line == lineView) {
            after = YES;
            continue;
        }
        if (!after) {
            continue;
        }
        CGRect next = line.frame;
        next.origin.y += delta;
        line.frame = next;
    }
    scrollView.contentSize = CGSizeMake(scrollView.contentSize.width,
                                        scrollView.contentSize.height + delta);
    TLDiag(@"firstplay.reserve-apply active=%d delta=%.1f h=%.1f",
           reserve, delta, target);
}

static BOOL TLReserveLayerSettled(UIView *view) {
    if (!view) return YES;
    CALayer *presentation = view.layer.presentationLayer;
    if (!presentation) return YES;
    return fabs(presentation.position.y - view.layer.position.y) <= 1.0 &&
           fabs(presentation.bounds.origin.y - view.layer.bounds.origin.y) <= 1.0 &&
           fabs(presentation.bounds.size.height - view.layer.bounds.size.height) <= 1.0;
}

static void TLRecoverInterludeEngine(UIViewController *controller,
                                     UIScrollView *scrollView,
                                     NSArray<UIView *> *lineViews,
                                     CFTimeInterval now) {
    BOOL seekCleanup = TLReserveWatchSince > 0 &&
        TLInterludeState == TLInterludeIdle &&
        TLInterludeLayoutPending && TLInterludeLayoutApplied;
    if (!seekCleanup || TLReserveRecoveryAttempts >= 3 ||
        !TLReadBoolIvar(controller, "isAnimating")) {
        TLReserveRecoveryQuietSince = 0;
        return;
    }
    CADisplayLink *link = TLReadObjectIvar(controller, "displayLink");
    BOOL ticksLive = link && !link.paused && TLNativeDisplayLinkLastAt > 0 &&
        now - TLNativeDisplayLinkLastAt < 0.5;
    UIView *selected = nil;
    NSUInteger selectedCount = 0;
    for (UIView *line in lineViews) {
        if (TLLineIsSelected(line)) {
            selected = line;
            selectedCount++;
        }
    }
    BOOL visualSettled = scrollView && !scrollView.dragging &&
        !scrollView.tracking && !scrollView.decelerating &&
        selectedCount == 1 && TLReserveLayerSettled(scrollView) &&
        TLReserveLayerSettled(selected) &&
        TLReserveLayerSettled(TLInterludeReservedLineView);
    if (!ticksLive || !visualSettled) {
        TLReserveRecoveryQuietSince = 0;
        return;
    }
    if (TLReserveRecoveryQuietSince <= 0 ||
        selected != TLReserveRecoverySelectedLine ||
        fabs(scrollView.contentOffset.y - TLReserveRecoveryOffset) > 1.0) {
        TLReserveRecoveryQuietSince = now;
        TLReserveRecoverySelectedLine = selected;
        TLReserveRecoveryOffset = scrollView.contentOffset.y;
        TLReserveRecoveryFrames = TLNativeDisplayLinkFrames;
        return;
    }
    static const double inspectAfter[] = {2, 4, 8};
    double quietSeconds = now - TLReserveRecoveryQuietSince;
    if (TLReserveRecoveryAttempts >= 3 ||
        quietSeconds < inspectAfter[TLReserveRecoveryAttempts] ||
        TLNativeDisplayLinkFrames - TLReserveRecoveryFrames < 3) return;
    TLReserveRecoveryAttempts++;
    NSArray<UIViewPropertyAnimator *> *animators = TLCurrentNativeAnimators(controller);
    NSUInteger removed = 0;
    if (animators.count > 0 &&
        [TLNativeAnimationInspector removeInactiveAnimatorsForController:controller
                                                    expectedAnimators:animators]) {
        removed = animators.count;
        animators = TLCurrentNativeAnimators(controller);
    }
    if (!TLCanClearStaleInterludeAnimation(seekCleanup, YES, ticksLive,
            quietSeconds, animators != nil, animators.count)) {
        TLMatchTrace(@"reserve.recover action=defer quiet=%.2f animators=%@",
                     quietSeconds, TLNativeAnimatorSummary(controller));
        return;
    }
    Ivar flag = class_getInstanceVariable(object_getClass(controller), "isAnimating");
    ptrdiff_t offset = flag ? ivar_getOffset(flag) : -1;
    if (offset < 0 || (size_t)offset + sizeof(BOOL) > class_getInstanceSize(object_getClass(controller)))
        return;
    // Native completion recomputes this gate from currentAnimators.count.
    // The list is either originally empty or all inactive references have
    // been removed with a guarded typed Swift assignment. Do not finish/stop
    // any animation, seek, or write layout/scroll geometry.
    *(BOOL *)((char *)(__bridge void *)controller + offset) = NO;
    TLReserveRecoveryAttempts = 3;
    TLMatchTrace(@"reserve.recover action=%@ removed=%lu quiet=%.2f frames=%lu",
                 removed ? @"clear-inactive-animation-gate" : @"clear-empty-animation-gate",
                 (unsigned long)removed, quietSeconds,
                 TLNativeDisplayLinkFrames - TLReserveRecoveryFrames);
    TLLogReserveEngine(controller, lineViews, @"recovered");
}

/// Own only the extra height before the target becomes selected. The native
/// renderer owns selection, contraction and scrolling for the rest of the visit.
static void TLUpdateInterludeReserve(UIViewController *controller,
                                     UIScrollView *scrollView,
                                     NSArray<UIView *> *lineViews,
                                     CFTimeInterval now) {
    if (!scrollView) return;
    UIView *selectedInstrumental = nil;
    BOOL hasEarlierLyric = NO;
    // Use model centers here: a transformed selected row's frame can overlap
    // its neighbors during the dots-collapse animation.
    NSArray<UIView *> *ordered = [lineViews sortedArrayUsingComparator:
        ^NSComparisonResult(UIView *a, UIView *b) {
            if (a.center.y == b.center.y) return NSOrderedSame;
            return a.center.y < b.center.y ? NSOrderedAscending : NSOrderedDescending;
        }];
    for (UIView *line in ordered) {
        UIView *container = TLReadObjectIvar(line, "containerView") ?: line;
        if (hasEarlierLyric && line.bounds.size.height > 1.0 &&
            TLFindSubviewWithClassName(container, @"InstrumentalContentView") &&
            TLLineIsSelected(line)) {
            selectedInstrumental = line;
            break;
        }
        if (TLFindSubviewWithClassName(container, @"SBS_TextContentView"))
            hasEarlierLyric = YES;
    }

    TLInterludePhase previous = TLInterludeState;
    UIView *oldTarget = TLInterludeReservedLineView;
    BOOL pairChanged = selectedInstrumental && selectedInstrumental != TLInterludeLineView;
    if (pairChanged) {
        // Do not transfer an active reservation to a freshly scanned row.
        TLInterludeReserveActive = NO;
        TLInterludeLayoutPending = TLInterludeLayoutApplied;
        TLInterludeState = TLInterludeIdle;
        TLInterludeTargetWasSelected = NO;
        TLInterludeLineView = selectedInstrumental;
        TLInterludeReservedLineView = [TLInterludePairs objectForKey:selectedInstrumental];
        if (TLInterludeReservedLineView &&
            ![lineViews containsObject:TLInterludeReservedLineView]) {
            [TLInterludePairs removeObjectForKey:selectedInstrumental];
            TLInterludeReservedLineView = nil;
        }
        TLInterludeStableSince = now;
        TLInterludeStableTicks = 0;
        TLInterludeLastContentOffset = scrollView.contentOffset.y;
        TLInterludeLastInstrumentalY = selectedInstrumental.center.y;
    }
    BOOL moving = TLReadBoolIvar(controller, "isAnimating") ||
        scrollView.dragging || scrollView.tracking || scrollView.decelerating ||
        fabs(scrollView.contentOffset.y - TLInterludeLastContentOffset) > 1.0 ||
        (selectedInstrumental &&
         fabs(selectedInstrumental.center.y - TLInterludeLastInstrumentalY) > 1.0) ||
        !TLReserveLayerSettled(scrollView) ||
        !TLReserveLayerSettled(selectedInstrumental) ||
        !TLReserveLayerSettled(TLInterludeReservedLineView);
    if (moving) {
        TLInterludeStableSince = now;
        TLInterludeStableTicks = 0;
    } else {
        TLInterludeStableTicks++;
    }
    TLInterludeLastContentOffset = scrollView.contentOffset.y;
    TLInterludeLastInstrumentalY = selectedInstrumental ? selectedInstrumental.center.y : 0;
    BOOL settled = !moving && TLInterludeStableTicks >= 2 &&
                   now - TLInterludeStableSince >= 0.4;

    // Bind once during a settled instrumental. Keep the same lyric view even
    // when the instrumental collapses and animation temporarily reorders frames.
    if (selectedInstrumental && !TLInterludeReservedLineView && settled) {
        NSUInteger index = [ordered indexOfObjectIdenticalTo:selectedInstrumental];
        for (NSUInteger i = index + 1; i < ordered.count; i++) {
            UIView *line = ordered[i];
            UIView *container = TLReadObjectIvar(line, "containerView") ?: line;
            if (TLFindSubviewWithClassName(container, @"SBS_TextContentView")) {
                TLInterludeReservedLineView = line;
                if (!TLInterludePairs) TLInterludePairs = [NSMapTable weakToWeakObjectsMapTable];
                [TLInterludePairs setObject:line forKey:selectedInstrumental];
                break;
            }
        }
    }
    BOOL hasPair = TLInterludeReservedLineView &&
                   [lineViews containsObject:TLInterludeReservedLineView];
    BOOL targetSelected = hasPair && TLLineIsSelected(TLInterludeReservedLineView);
    BOOL targetFinished = TLInterludeTargetWasSelected && !targetSelected;
    TLInterludeTargetWasSelected = targetSelected;
    TLInterludeState = TLNextInterludePhase(TLInterludeState, hasPair,
        selectedInstrumental && selectedInstrumental == TLInterludeLineView,
        targetSelected, settled);
    TLInterludeReserveActive = (TLInterludeState == TLInterludeReserved);

    if (TLInterludeState == TLInterludeIdle &&
        (previous == TLInterludeWaiting || previous == TLInterludeReserved)) {
        TLReserveWatchSince = now;
        TLReserveWatchStep = 0;
        TLReserveProbeEpoch++;
        TLReserveRecoveryQuietSince = 0;
        TLReserveRecoveryAttempts = 0;
        TLLogReserveClock(@"seek-exit");
    }

    TLInterludeLayoutPending = TLInterludeLayoutRequired(TLInterludeState,
        previous != TLInterludeState || pairChanged,
        TLInterludeLayoutPending, TLInterludeLayoutApplied);
    if (TLInterludeState == TLInterludeNative) TLInterludeLayoutApplied = NO;
    if (TLInterludeState != previous || pairChanged || targetFinished) {
        TLMatchTrace(@"reserve.interlude phase=%d->%d pairChanged=%d instrumentalSelected=%d targetSelected=%d active=%d settled=%d",
            previous, TLInterludeState, pairChanged, selectedInstrumental != nil,
            targetSelected, TLInterludeReserveActive, settled);
        if (TLInterludeState == TLInterludeNative) {
            // No frame, contentSize, contentOffset or forced layout writes.
            TLLogReserveGeometry(scrollView, lineViews, TLInterludeReservedLineView,
                                 targetFinished ? @"target-finished" : @"native-handoff");
            TLReserveGeometryLineView = TLInterludeReservedLineView;
            TLReserveGeometryDeadline = now + 0.6;
        }
        TLLogReserveEngine(controller, ordered,
                           targetFinished ? @"target-finished" : @"transition");
    }
    if (TLInterludeLayoutPending && settled) {
        // iOS 16.5's override enters Music's own all-row measurement/layout
        // path (including contentSize). UIView.setNeedsLayout alone does not:
        // viewDidLayoutSubviews remeasures only when its saved bounds change.
        // Never call this while Music's line-scroll animator is running.
        Method native = class_getInstanceMethod([controller class],
                                               @selector(viewLayoutMarginsDidChange));
        Method base = class_getInstanceMethod([UIViewController class],
                                             @selector(viewLayoutMarginsDidChange));
        TLInterludeLayoutPending = NO;
        if (native && base && method_getImplementation(native) != method_getImplementation(base)) {
            TLLogReserveGeometry(scrollView, ordered, TLInterludeReservedLineView,
                                 @"native-layout-before");
            TLInterludeMeasurementCount = 0;
            TLInterludeMeasuringLayout = YES;
            [controller viewLayoutMarginsDidChange];
            TLInterludeMeasuringLayout = NO;
            TLInterludeLayoutApplied = TLInterludeReserveActive;
            TLMatchTrace(@"reserve.layout active=%d targetMeasurements=%lu action=native-refresh",
                TLInterludeReserveActive, (unsigned long)TLInterludeMeasurementCount);
            TLReserveGeometryLineView = TLInterludeReservedLineView;
            TLReserveGeometryDeadline = now + 0.6;
        } else {
            TLInterludeLayoutApplied = NO;
            TLMatchTrace(@"reserve.layout active=%d action=unsupported-native-refresh",
                         TLInterludeReserveActive);
        }
    }
    if (oldTarget && !hasPair) {
        if (TLInterludeLineView) [TLInterludePairs removeObjectForKey:TLInterludeLineView];
        TLInterludeReservedLineView = nil;
        TLInterludeLineView = nil;
    }
}

/// Recompute the first-line reservation from the renderer's state on every
/// display-link tick. Seek, tap-to-jump and natural playback all go through
/// this single path, and a state change forces a relayout so the height is
/// applied immediately instead of waiting for the next unrelated layout.
static void TLReserveTick(UIViewController *controller) {
    if (TLFirstLyricStart <= 0.5) {
        TLReserveActive = NO;
    }
    static CFTimeInterval lastTick = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastTick < 0.2) {
        return;
    }
    lastTick = now;

    if (!TLReserveTimeLogged) {
        TLReserveTimeLogged = YES;
        TLDiag(@"firstplay.reserve-time elapsed=%.1f intro=%.1f",
               TLPlaybackElapsed(), TLFirstLyricStart);
    }

    UIScrollView *scrollView = TLDiagFindScrollView(controller.view);
    static BOOL loggedScrollClass = NO;
    if (!loggedScrollClass && scrollView) {
        loggedScrollClass = YES;
        TLDiag(@"scroll-class=%@", NSStringFromClass([scrollView class]));
    }
    NSMutableArray<UIView *> *lineViews = [NSMutableArray array];
    for (UIView *subview in scrollView.subviews) {
        if ([NSStringFromClass([subview class])
                isEqualToString:@"MusicCoreUI.SyncedLyricsLineView"]) {
            [lineViews addObject:subview];
        }
    }
    [lineViews sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return a.frame.origin.y < b.frame.origin.y
            ? NSOrderedAscending : NSOrderedDescending;
    }];

    // Keep the existing intro path independent of the interlude state machine.
    UIView *dotsLine = nil;
    for (UIView *line in lineViews) {
        UIView *container = TLReadObjectIvar(line, "containerView") ?: line;
        if (line.frame.size.height > 1.0 &&
            TLFindSubviewWithClassName(container, @"InstrumentalContentView")) {
            if (dotsLine == nil) {
                dotsLine = line;
            }
        }
    }
    BOOL dotsVisible = (dotsLine != nil &&
                        dotsLine == lineViews.firstObject &&
                        dotsLine.frame.size.height > 1.0);

    if (TLReservedLineView && ![lineViews containsObject:TLReservedLineView]) {
        TLReservedLineView = nil;
    }
    if (TLReservedLineView == nil) {
        for (UIView *line in lineViews) {
            UIView *lineContent = TLFindSubviewWithClassName(
                TLReadObjectIvar(line, "containerView") ?: line,
                @"SBS_TextContentView");
            if (lineContent) {
                TLReservedLineView = line;
                break;
            }
        }
    }

    BOOL firstSelected = NO;
    BOOL laterSelected = NO;
    for (UIView *line in lineViews) {
        BOOL selected = TLLineIsSelected(line);
        if (!selected) continue;
        if (line == TLReservedLineView) {
            firstSelected = YES;
        } else {
            laterSelected = YES;
        }
    }

    if (dotsVisible || firstSelected) {
        TLSawIntroOrFirstLine = YES;
    }

    double elapsed = TLPlaybackElapsed();
    // Intro dots are an authoritative playback state. A stale selected lyric
    // can coexist with them while the lyrics page is being initialized.
    BOOL shouldReserve = TLShouldReserveIntro(TLFirstLyricStart > 0.5,
                                               dotsVisible,
                                               laterSelected,
                                               firstSelected,
                                               TLSawIntroOrFirstLine);

    BOOL firstReserveChanged = (shouldReserve != TLReserveActive);
    if (firstReserveChanged) {
        TLReserveActive = shouldReserve;
        TLApplyReserveHeight(scrollView, lineViews, TLReservedLineView,
                             TLReserveActive);
    }

    if (firstReserveChanged) {
        [controller.view setNeedsLayout];
        [scrollView setNeedsLayout];
        [controller.view layoutIfNeeded];
        TLDiag(@"firstplay.reserve-state active=%d interlude=%d dots=%d first=%d later=%d intro=%.1f elapsed=%.1f",
               shouldReserve, TLInterludeReserveActive, dotsVisible,
               firstSelected, laterSelected,
               TLFirstLyricStart, elapsed);
    }
    TLRecoverInterludeEngine(controller, scrollView, lineViews, now);
    TLUpdateInterludeReserve(controller, scrollView, lineViews, now);
    TLReserveWatchTick(controller, lineViews, now);
    if (TLReserveGeometryDeadline > 0 && now >= TLReserveGeometryDeadline) {
        TLLogReserveGeometry(scrollView, lineViews, TLReserveGeometryLineView,
                             @"settled");
        TLLogReserveEngine(controller, lineViews, @"settled");
        TLReserveGeometryLineView = nil;
        TLReserveGeometryDeadline = 0;
    }

}

static void TLViewControllerDidLayout(id self, SEL _cmd) {
    if (TLOrigViewControllerDidLayout) {
        ((void (*)(id, SEL))TLOrigViewControllerDidLayout)(self, _cmd);
    }
    UIViewController *controller = (UIViewController *)self;

    static unsigned long layoutDiagCount = 0;
    unsigned long layoutCall = __sync_fetch_and_add(&layoutDiagCount, 1) + 1;
    // Everything below is diagnostic. Stop walking the view tree after the
    // first few layout passes; doing it on every pass made long lyrics pages
    // scroll poorly.
    if (layoutCall > 40) {
        return;
    }
    UIScrollView *scrollView = TLDiagFindScrollView(controller.view);
    if (scrollView) {
        NSMutableArray<UIView *> *lineViews = [NSMutableArray array];
        for (UIView *subview in scrollView.subviews) {
            if ([NSStringFromClass([subview class]) isEqualToString:@"MusicCoreUI.SyncedLyricsLineView"]) {
                [lineViews addObject:subview];
            }
        }
        [lineViews sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
            return a.frame.origin.y < b.frame.origin.y ? NSOrderedAscending : NSOrderedDescending;
        }];

        if (layoutCall <= 40) {
        UIView *firstLine = lineViews.firstObject;
        static CGPoint lastOffset = {0, 0};
        static CGFloat lastFirstHeight = -1;
        static CGFloat lastSecondHeight = -1;
        CGFloat firstHeight = firstLine ? firstLine.frame.size.height : -1;
        CGFloat secondHeight = lineViews.count > 1 ? lineViews[1].frame.size.height : -1;
        if (layoutCall <= 5 ||
            fabs(scrollView.contentOffset.y - lastOffset.y) > 0.5 ||
            fabs(firstHeight - lastFirstHeight) > 0.5 ||
            fabs(secondHeight - lastSecondHeight) > 0.5) {
            NSMutableString *rows = [NSMutableString string];
            NSUInteger limit = MIN(lineViews.count, (NSUInteger)3);
            for (NSUInteger i = 0; i < limit; i++) {
                UIView *line = lineViews[i];
                [rows appendFormat:@"%@(%.1f,%.1f)",
                 i ? @" " : @"", line.frame.origin.y, line.frame.size.height];
            }
            TLDiag(@"layout#%lu offset=%.1f contentH=%.1f firstY=%.1f firstH=%.1f firstContentH=%.1f lines=[%@]",
                   layoutCall,
                   scrollView.contentOffset.y,
                   scrollView.contentSize.height,
                   firstLine ? firstLine.frame.origin.y : -1,
                   firstHeight,
                   (firstLine && firstLine.subviews.count > 0)
                       ? firstLine.subviews.firstObject.frame.size.height : -1,
                   rows);
            lastOffset = scrollView.contentOffset;
            lastFirstHeight = firstHeight;
            lastSecondHeight = secondHeight;
        }
        }
    }

    static int calls = 0;
    calls++;
    if (calls > 3) {
        return;
    }
    NSMutableString *tree = [NSMutableString string];
    TLDumpViewTree(controller.view, 0, 3, tree);
    if (!TLDiagMinimal) {
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"view-tree call=%d controller=%@",
             calls, NSStringFromClass([controller class])] body:tree];
    }

    static BOOL dumpedWindow = NO;
    if (!dumpedWindow) {
        dumpedWindow = YES;
        TLDumpWindowTree(@"viewDidLayoutSubviews");
    }
}

static void TLStartReserveTimer(UIViewController *controller) {
    [TLReserveTimer invalidate];
    __weak UIViewController *weakController = controller;
    TLReserveTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                     repeats:YES
                                                       block:^(NSTimer *timer) {
        UIViewController *strongController = weakController;
        if (!strongController) {
            [timer invalidate];
            TLReserveTimer = nil;
            return;
        }
        TLReserveTick(strongController);
    }];
}

static void TLStopReserveTimer(void) {
    [TLReserveTimer invalidate];
    TLReserveTimer = nil;
    TLReserveWatchSince = 0;
    TLReserveProbeEpoch++;
}

static void TLViewControllerViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (TLOrigViewControllerViewDidAppear) {
        ((void (*)(id, SEL, BOOL))TLOrigViewControllerViewDidAppear)(self, _cmd, animated);
    }
    TLStartReserveTimer((UIViewController *)self);
}

static void TLViewControllerViewDidDisappear(id self, SEL _cmd, BOOL animated) {
    if (TLOrigViewControllerViewDidDisappear) {
        ((void (*)(id, SEL, BOOL))TLOrigViewControllerViewDidDisappear)(self, _cmd, animated);
    }
    TLStopReserveTimer();
}

static void TLViewControllerDisplayLinkFired(id self, SEL _cmd, id sender) {
    TLNativeDisplayLinkFrames++;
    TLNativeDisplayLinkLastAt = CACurrentMediaTime();
    if (TLOrigViewControllerDisplayLinkFired) {
        ((void (*)(id, SEL, id))TLOrigViewControllerDisplayLinkFired)(self, _cmd, sender);
    }
    TLReserveTick((UIViewController *)self);
}

static void TLInstallViewLayerHooks(void) {
    // Retry in case MediaPlayer was not loaded yet when %ctor ran.
    TLInstallStaticLyricsHooks();

    static BOOL installed = NO;
    static BOOL loggedMissing = NO;
    if (installed) {
        return;
    }
    Class cls = NSClassFromString(@"MusicCoreUI.SyncedLyricsLineView");
    if (!cls) {
        if (!loggedMissing) {
            loggedMissing = YES;
            [[TLLogStore shared] appendEvent:@"view-hooks installed=NO class-missing" body:nil];
        }
        return;
    }
    MSHookMessageEx(cls, @selector(initWithFrame:), (IMP)TLLineViewInitWithFrame,
                    (IMP *)&TLOrigLineViewInitWithFrame);
    MSHookMessageEx(cls, @selector(initWithCoder:), (IMP)TLLineViewInitWithCoder,
                    (IMP *)&TLOrigLineViewInitWithCoder);
    MSHookMessageEx(cls, @selector(sizeThatFits:), (IMP)TLLineViewSizeThatFits,
                    (IMP *)&TLOrigLineViewSizeThatFits);
    MSHookMessageEx(cls, @selector(setFrame:), (IMP)TLLineViewSetFrame,
                    (IMP *)&TLOrigLineViewSetFrame);
    Class controllerClass = NSClassFromString(@"MusicCoreUI.SyncedLyricsViewController");
    if (controllerClass) {
        MSHookMessageEx(controllerClass, @selector(viewDidLayoutSubviews),
                        (IMP)TLViewControllerDidLayout, (IMP *)&TLOrigViewControllerDidLayout);
        MSHookMessageEx(controllerClass, @selector(displayLinkFired:),
                        (IMP)TLViewControllerDisplayLinkFired,
                        (IMP *)&TLOrigViewControllerDisplayLinkFired);
        MSHookMessageEx(controllerClass, @selector(viewDidAppear:),
                        (IMP)TLViewControllerViewDidAppear,
                        (IMP *)&TLOrigViewControllerViewDidAppear);
        MSHookMessageEx(controllerClass, @selector(viewDidDisappear:),
                        (IMP)TLViewControllerViewDidDisappear,
                        (IMP *)&TLOrigViewControllerViewDidDisappear);
    }

    MSHookMessageEx([UIView class], @selector(didMoveToWindow),
                    (IMP)TLViewDidMoveToWindow, (IMP *)&TLOrigViewDidMoveToWindow);

    installed = YES;
    [[TLLogStore shared] appendEvent:@"view-hooks installed=YES" body:nil];
    TLDiag(@"build=%@ artist-title-guard id-first-regional-lookup qrc-req0 unique-duration-bridge retryable-negative-cache intro-dots-precedence interlude-pinned-pair native-height-handoff native-interlude-relayout no-interlude-frame-writes bounded-seek-engine-probes inactive-animator-gate-recovery", TLModuleVersion);
    NSLog(@"[TransLyricEnhanced] view-layer hooks installed");
}

// MARK: - Diagnostic: final background string handed to CoreText

typedef CTFramesetterRef (*TLFramesetterCreateFn)(CFAttributedStringRef);
static TLFramesetterCreateFn TLOrigFramesetterCreate = NULL;
static unsigned long TLFramesetterLogCount = 0;

/// Read-only observer. Logs the attributed string the renderer is about to
/// lay out when it contains the injected second line, including any
/// parentheses the renderer added around the harmony lane.
static CTFramesetterRef TLFramesetterCreateWithAttributedString(CFAttributedStringRef attrString) {
    if (!TLOrigFramesetterCreate) {
        return NULL;
    }
    NSAttributedString *input = (__bridge NSAttributedString *)attrString;
    if ([input isKindOfClass:[NSAttributedString class]]) {
        NSString *string = input.string;
        if ([string containsString:@"\n"]) {
            unsigned long count = __sync_fetch_and_add(&TLFramesetterLogCount, 1) + 1;
            if (count <= 30) {
                NSString *clipped = string.length > 160
                    ? [string substringToIndex:160] : string;
                TLDiag(@"framesetter#%lu len=%lu str=«%@»", count,
                       (unsigned long)string.length, clipped);
            }
        }
        if (TLDebugLoggingCached() && string.length > 0) {
            NSLock *lock = TLStyleCaptureLock();
            [lock lock];
            BOOL active = TLStyleCaptureLyricsActive;
            unsigned long currentCount = TLStyleCaptureFramesetterCount;
            [lock unlock];
            if (active && currentCount < 40) {
                NSString *runsSummary = TLFormatAttributedRunsForDiag(input, 8);
                NSString *dedupKey = [NSString stringWithFormat:@"%lu:%lu",
                                      (unsigned long)string.hash,
                                      (unsigned long)runsSummary.hash];
                [lock lock];
                BOOL shouldLog = TLStyleCaptureLyricsActive &&
                                 TLStyleCaptureFramesetterCount < 40 &&
                                 ![TLStyleCaptureFramesetterKeys() containsObject:dedupKey];
                unsigned long sampleIdx = 0;
                if (shouldLog) {
                    [TLStyleCaptureFramesetterKeys() addObject:dedupKey];
                    TLStyleCaptureFramesetterCount++;
                    sampleIdx = TLStyleCaptureFramesetterCount;
                }
                [lock unlock];
                if (shouldLog) {
                    TLDiag(@"diag.style.ct#%lu len=%lu runs=[%@]",
                           sampleIdx, (unsigned long)string.length, runsSummary);
                }
            }
        }
    }
    return TLOrigFramesetterCreate(attrString);
}

static void TLInstallFramesetterHook(void) {
    static BOOL installed = NO;
    if (installed) {
        return;
    }
    installed = YES;
    void *symbol = dlsym(RTLD_DEFAULT, "CTFramesetterCreateWithAttributedString");
    if (!symbol) {
        TLDiag(@"framesetter-hook symbol=missing");
        return;
    }
    MSHookFunction(symbol,
                   (void *)TLFramesetterCreateWithAttributedString,
                   (void **)&TLOrigFramesetterCreate);
    TLDiag(@"framesetter-hook installed (read-only)");
}

// MARK: - Static (non-streamed) lyrics diagnostics

static NSString *TLClipString(NSString *string, NSUInteger limit) {
    if (string.length <= limit) {
        return string;
    }
    NSUInteger cut = limit;
    if (cut > 0) {
        unichar c = [string characterAtIndex:cut - 1];
        if (c >= 0xD800 && c <= 0xDBFF) {
            cut--;
        }
    }
    return [string substringToIndex:cut];
}

static id TLSafeValueForKey(id object, NSString *key) {
    if (!object) {
        return nil;
    }
    SEL selector = NSSelectorFromString(key);
    if (selector && ![object respondsToSelector:selector]) {
        return nil;
    }
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *TLKVCString(id object, NSString *key) {
    id value = TLSafeValueForKey(object, key);
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static BOOL TLKVCBool(id object, NSString *key) {
    id value = TLSafeValueForKey(object, key);
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
}

/// Logs which lyrics model path the song used and, for plain-text lyrics,
/// the text itself. This is what tells us whether the non-streaming songs
/// arrive through MPModelLyrics.text at all.
static void TLLogLyricsModel(id lyrics, NSString *source) {
    NSString *text = TLKVCString(lyrics, @"text");
    NSString *ttml = TLKVCString(lyrics, @"TTML");
    BOOL store = TLKVCBool(lyrics, @"hasStoreLyrics");
    BOOL library = TLKVCBool(lyrics, @"hasLibraryLyrics");
    BOOL synced = TLKVCBool(lyrics, @"hasTimeSyncedLyrics");
    NSUInteger lines = text.length > 0
        ? [[text componentsSeparatedByString:@"\n"] count] : 0;
    TLDiag(@"lyrics-model source=%@ text=%lu lines=%lu ttml=%lu store=%d library=%d synced=%d",
           source, (unsigned long)text.length, (unsigned long)lines,
           (unsigned long)ttml.length,
           store ? 1 : 0, library ? 1 : 0, synced ? 1 : 0);
    if (!TLDiagMinimal && text.length > 0) {
        [[TLLogStore shared] appendEvent:
            [NSString stringWithFormat:@"static-text source=%@ bytes=%lu lines=%lu",
             source,
             (unsigned long)[text lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
             (unsigned long)lines]
                                   body:TLClipString(text, 4000)];
    }
}

static void TLDumpTextTree(UIView *view, int depth, int maxDepth,
                           NSMutableString *out, int *lines) {
    if (!view || depth > maxDepth || *lines >= 240) {
        return;
    }
    for (int i = 0; i < depth; i++) {
        [out appendString:@"  "];
    }
    [out appendFormat:@"%@ frame=%@ hidden=%d",
        NSStringFromClass([view class]), NSStringFromCGRect(view.frame), view.hidden];

    NSString *text = nil;
    if ([view respondsToSelector:@selector(attributedText)]) {
        @try {
            id value = [(id)view attributedText];
            if ([value isKindOfClass:[NSAttributedString class]]) {
                text = [(NSAttributedString *)value string];
            }
        } @catch (__unused NSException *exception) {
        }
    }
    if (text.length == 0 && [view respondsToSelector:@selector(text)]) {
        @try {
            id value = [(id)view text];
            if ([value isKindOfClass:[NSString class]]) {
                text = value;
            }
        } @catch (__unused NSException *exception) {
        }
    }
    if (text.length > 0) {
        [out appendFormat:@" text=%lu«%@»",
            (unsigned long)text.length, TLClipString(text, 160)];
    }
    [out appendString:@"\n"];
    (*lines)++;

    for (UIView *subview in view.subviews) {
        TLDumpTextTree(subview, depth + 1, maxDepth, out, lines);
    }
}

/// Focused dump: only the subtree that actually holds the static lyrics, so
/// the line cap never hides the text view behind the rest of the player UI.
static void TLDumpTextTreeFromRoot(UIView *root, NSString *reason) {
    if (!root || TLDiagMinimal || !TLDebugLoggingCached()) {
        return;
    }
    NSMutableString *out = [NSMutableString string];
    int lines = 0;
    [out appendFormat:@"# root %@ frame=%@\n",
        NSStringFromClass([root class]), NSStringFromCGRect(root.frame)];
    TLDumpTextTree(root, 0, 12, out, &lines);
    [[TLLogStore shared] appendEvent:
        [NSString stringWithFormat:@"text-tree %@", reason] body:out];
}

static IMP TLOrigLyricsSetText = NULL;
static void TLLyricsSetText(id self, SEL _cmd, NSString *text) {
    TLLogLyricsModel(self, @"setText");
    if (TLDebugLoggingCached() && text.length > 0) {
        TLDiag(@"diag.style.static-text len=%lu head=«%@»",
               (unsigned long)text.length,
               TLEscapeSingleLineForDiag(text, 400));
    }
    if (TLOrigLyricsSetText) {
        ((void (*)(id, SEL, NSString *))TLOrigLyricsSetText)(self, _cmd, text);
    }
}

static IMP TLOrigStaticLyricsViewDidLoad = NULL;
static void TLStaticLyricsViewDidLoad(id self, SEL _cmd) {
    if (TLOrigStaticLyricsViewDidLoad) {
        ((void (*)(id, SEL))TLOrigStaticLyricsViewDidLoad)(self, _cmd);
    }
    TLDiag(@"static-vc viewDidLoad class=%@", NSStringFromClass([self class]));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"static-vc-viewDidLoad");
    });
}

static IMP TLOrigStaticLyricsViewDidAppear = NULL;
static void TLStaticLyricsViewDidAppear(id self, SEL _cmd, BOOL animated) {
    if (TLOrigStaticLyricsViewDidAppear) {
        ((void (*)(id, SEL, BOOL))TLOrigStaticLyricsViewDidAppear)(self, _cmd, animated);
    }
    TLDiag(@"static-vc viewDidAppear class=%@", NSStringFromClass([self class]));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"static-vc-viewDidAppear");
    });
}

static IMP TLOrigStaticContentDidLoad = NULL;
static void TLStaticContentDidLoad(id self, SEL _cmd) {
    if (TLOrigStaticContentDidLoad) {
        ((void (*)(id, SEL))TLOrigStaticContentDidLoad)(self, _cmd);
    }
    TLDiag(@"static-content viewDidLoad class=%@", NSStringFromClass([self class]));
    id lyrics = TLReadObjectIvar(self, "lyrics");
    if (lyrics) {
        TLLogLyricsModel(lyrics, @"static-content");
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"static-content-viewDidLoad");
    });
    // The lyrics text is usually attached after the first layout pass.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"static-content-delayed");
    });
}

static IMP TLOrigStaticContentMargins = NULL;
static void TLStaticContentMargins(id self, SEL _cmd) {
    if (TLOrigStaticContentMargins) {
        ((void (*)(id, SEL))TLOrigStaticContentMargins)(self, _cmd);
    }
    static CFTimeInterval lastLog = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastLog < 1.0) {
        return;
    }
    lastLog = now;
    TLDiag(@"static-content margins class=%@", NSStringFromClass([self class]));
    id lyrics = TLReadObjectIvar(self, "lyrics");
    if (lyrics) {
        TLLogLyricsModel(lyrics, @"static-content-margins");
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"static-content-margins");
    });
}

// MusicNowPlayingLyricsViewController owns the visible lyrics screen and
// chooses between the synced and static child controllers. Its `lyrics` and
// `response` ivars tell us where a non-streamed text actually arrives.

/// One-time diagnostic for playlist preloading. Dumps only object shape
/// (class/ivars/methods) and never calls unknown methods or KVC.
static id TLGetter(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) {
        return nil;
    }
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (NSException *exception) {
        return nil;
    }
}

__attribute__((unused))
static void TLDumpObjectShape(id object, NSString *prefix,
                              NSUInteger maxIvars, NSUInteger maxMethods) {
    if (!object) {
        return;
    }
    Class cls = object_getClass(object);
    NSMutableString *event = [NSMutableString string];
    [event appendFormat:@"%@ class=%@", prefix, NSStringFromClass(cls)];
    Class current = cls;
    for (int depth = 0; current && depth < 6; depth++) {
        [event appendFormat:@"\n  super[%d]=%@", depth, NSStringFromClass(current)];
        current = class_getSuperclass(current);
    }

    unsigned int ivarCount = 0;
    Ivar *ivars = class_copyIvarList(cls, &ivarCount);
    [event appendFormat:@"\n  ivars=%u", ivarCount];
    for (unsigned int i = 0; i < ivarCount && i < maxIvars; i++) {
        const char *name = ivar_getName(ivars[i]);
        const char *type = ivar_getTypeEncoding(ivars[i]);
        NSString *valueClass = @"-";
        NSMutableString *extra = [NSMutableString string];
        if (type && type[0] == '@') {
            @try {
                id value = object_getIvar(object, ivars[i]);
                if (value) {
                    valueClass = NSStringFromClass(object_getClass(value));
                    if ([value isKindOfClass:[NSArray class]]) {
                        NSArray *array = (NSArray *)value;
                        [extra appendFormat:@" count=%lu", (unsigned long)array.count];
                        if (array.count > 0) {
                            id first = array.firstObject;
                            [extra appendFormat:@" firstClass=%@",
                             NSStringFromClass(object_getClass(first))];
                        }
                    } else if ([value isKindOfClass:[NSDictionary class]]) {
                        [extra appendFormat:@" count=%lu",
                         (unsigned long)[(NSDictionary *)value count]];
                    }
                }
            } @catch (NSException *exception) {
                valueClass = @"?";
            }
        }
        [event appendFormat:@"\n  ivar %s type=%s valueClass=%@%@",
         name ?: "?", type ?: "?", valueClass, extra];
    }
    if (ivars) {
        free(ivars);
    }

    unsigned int methodCount = 0;
    Method *methods = class_copyMethodList(cls, &methodCount);
    [event appendFormat:@"\n  methods=%u", methodCount];
    for (unsigned int i = 0; i < methodCount && i < maxMethods; i++) {
        [event appendFormat:@"\n  method %@",
         NSStringFromSelector(method_getName(methods[i]))];
    }
    if (methods) {
        free(methods);
    }
    TLDiag(@"%@", event);
}


static double TLGetterDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) {
        return 0;
    }
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature) {
        return 0;
    }
    const char *returnType = signature.methodReturnType;
    @try {
        if (returnType[0] == 'd') {
            return ((double (*)(id, SEL))objc_msgSend)(object, selector);
        }
        if (returnType[0] == 'f') {
            return ((float (*)(id, SEL))objc_msgSend)(object, selector);
        }
        id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
        return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0;
    } @catch (NSException *exception) {
        return 0;
    }
}

static long long TLGetterInteger(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) {
        return -1;
    }
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature) {
        return -1;
    }
    const char *returnType = signature.methodReturnType;
    @try {
        if (returnType[0] == 'q' || returnType[0] == 'Q') {
            return ((long long (*)(id, SEL))objc_msgSend)(object, selector);
        }
        if (returnType[0] == 'i' || returnType[0] == 'I') {
            return ((int (*)(id, SEL))objc_msgSend)(object, selector);
        }
        return -1;
    } @catch (NSException *exception) {
        return -1;
    }
}

static long long TLGetterIntegerWithInt(id object, NSString *name, NSInteger argument) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) {
        return -1;
    }
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments < 3) {
        return -1;
    }
    const char *returnType = signature.methodReturnType;
    @try {
        if (returnType[0] == 'q' || returnType[0] == 'Q') {
            return ((long long (*)(id, SEL, NSInteger))objc_msgSend)(
                object, selector, argument);
        }
        if (returnType[0] == 'i' || returnType[0] == 'I') {
            return ((int (*)(id, SEL, NSInteger))objc_msgSend)(
                object, selector, argument);
        }
        return -1;
    } @catch (NSException *exception) {
        return -1;
    }
}

static id TLGetterWithIndexPath(id object, NSString *name, NSIndexPath *indexPath) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) {
        return nil;
    }
    @try {
        return ((id (*)(id, SEL, id))objc_msgSend)(object, selector, indexPath);
    } @catch (NSException *exception) {
        return nil;
    }
}

/// MPLazySectionedCollection only materialises the current item in
/// `allItems`; walk sections/index paths instead so the queue expands.
static NSArray *TLUpcomingItemsFromCollection(id collection,
                                              NSIndexPath *playingIndexPath,
                                              NSUInteger limit) {
    NSMutableArray *upcoming = [NSMutableArray array];
    if (!collection) {
        return upcoming;
    }
    NSInteger sections = TLGetterInteger(collection, @"numberOfSections");
    if (sections <= 0) {
        sections = 1;
    }
    BOOL reached = (playingIndexPath == nil);
    for (NSInteger section = 0; section < sections && upcoming.count < limit; section++) {
        long long count = TLGetterIntegerWithInt(collection,
                                                 @"numberOfItemsInSection:", section);
        long long probeCount = MAX(count, (long long)4);
        for (NSInteger index = 0; index < probeCount && upcoming.count < limit; index++) {
            NSIndexPath *path = [NSIndexPath indexPathForItem:index inSection:section];
            if (playingIndexPath && [path isEqual:playingIndexPath]) {
                reached = YES;
                continue;
            }
            if (!reached) {
                continue;
            }
            id item = TLGetterWithIndexPath(collection, @"itemAtIndexPath:", path);
            if (!item) {
                // The lazy collection bounds-checks against its materialised
                // window. The data source may still be able to build an item
                // from the response without touching MediaRemote.
                id dataSource = TLGetter(collection, @"dataSource");
                if (dataSource) {
                    item = TLGetterWithIndexPath(dataSource,
                                                 @"itemAtIndexPath:", path);
                }
            }
            if (index >= count) {
                TLDiag(@"preload.probe path=%@ item=%@",
                       path,
                       item ? NSStringFromClass(object_getClass(item)) : @"nil");
            }
            if (item) {
                [upcoming addObject:item];
            }
        }
    }
    return upcoming;
}

/// MPModelSong.artist is usually an MPModelArtist object, not a string.
static NSString *TLArtistName(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return value;
    }
    id name = TLGetter(value, @"name");
    return [name isKindOfClass:[NSString class]] ? name : nil;
}

/// Best-effort Apple Music Adam ID from an MPModelSong/MPIdentifierSet.
static NSString *TLAppleMusicIDFromSong(id song) {
    if (!song) {
        return nil;
    }
    NSString *result = [TLAppleMusicIdentity catalogIDFromSong:song];
    TLMatchTrace(@"apple.id.model found=%d class=%@", result.length > 0,
                 NSStringFromClass([song class]));
    return result;
}

static NSString *TLAlbumTitleFromSong(id song) {
    id album = TLGetter(song, @"album");
    id title = TLGetter(album, @"title");
    return [title isKindOfClass:[NSString class]] ? title : nil;
}

// MARK: - Queue TTML & translation prefetch

@protocol TLStoreLyricsResponseProtocol <NSObject>
@optional
- (nullable NSString *)lyricsContent;
- (nullable NSString *)TTML;
- (nullable id)lyrics;
@end

@protocol TLStoreLyricsRequestOperationProtocol <NSObject>
@optional
- (void)setSongAdamID:(long long)adamID;
- (void)setResponseHandler:(void (^)(id<TLStoreLyricsResponseProtocol> _Nullable response, NSError * _Nullable error))handler;
@end

static NSLock *TLPrefetchStateLock = nil;
static NSHashTable<AVQueuePlayer *> *TLTrackedQueuePlayers = nil;
static __weak AVQueuePlayer *TLActiveMusicQueuePlayer = nil;
static NSMapTable<AVPlayerItem *, id> *TLPlayerItemMPItemMap = nil;
static NSMutableDictionary<NSString *, NSNumber *> *TLPrefetchAttemptState = nil;
static NSMutableArray<NSString *> *TLPrefetchAttemptOrder = nil;
static NSMutableSet<NSString *> *TLPrefetchInFlightKeys = nil;
static NSOperationQueue *TLStoreLyricsOpQueue = nil;
static dispatch_queue_t TLPrefetchWorkQueue = nil;
static uint64_t TLPrefetchPendingGeneration = 0;
static NSString *TLPrefetchTriggerReason = nil;
static NSString *TLLastLoggedQueueSignature = nil;
static NSString *TLLastRetryQueueSignature = nil;

static void TLEnsureQueuePrefetchState(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLPrefetchStateLock = [[NSLock alloc] init];
        TLTrackedQueuePlayers = [NSHashTable weakObjectsHashTable];
        TLPlayerItemMPItemMap = [NSMapTable weakToWeakObjectsMapTable];
        TLPrefetchAttemptState = [NSMutableDictionary dictionary];
        TLPrefetchAttemptOrder = [NSMutableArray array];
        TLPrefetchInFlightKeys = [NSMutableSet set];
        TLStoreLyricsOpQueue = [[NSOperationQueue alloc] init];
        TLStoreLyricsOpQueue.name = @"com.goddancing.translyric.ttml-prefetch";
        TLStoreLyricsOpQueue.maxConcurrentOperationCount = 2;
        TLStoreLyricsOpQueue.qualityOfService = NSQualityOfServiceUtility;
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        TLPrefetchWorkQueue = dispatch_queue_create(
            "com.goddancing.translyric.prefetch-work", attr);
    });
}

static void TLResetQueuePrefetchCache(void) {
    TLEnsureQueuePrefetchState();
    [TLPrefetchStateLock lock];
    [TLPrefetchAttemptState removeAllObjects];
    [TLPrefetchAttemptOrder removeAllObjects];
    TLLastLoggedQueueSignature = nil;
    TLLastRetryQueueSignature = nil;
    [TLPrefetchStateLock unlock];
}

static void TLRegisterQueuePlayer(AVQueuePlayer *player) {
    if (!player || ![player isKindOfClass:[AVQueuePlayer class]]) {
        return;
    }
    TLEnsureQueuePrefetchState();
    [TLPrefetchStateLock lock];
    [TLTrackedQueuePlayers addObject:player];
    [TLPrefetchStateLock unlock];
}

static id TLSafeObjectGetter(id object, NSString *name) {
    if (!object || name.length == 0) {
        return nil;
    }
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) {
        return nil;
    }
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || !signature.methodReturnType || signature.methodReturnType[0] != '@') {
        return nil;
    }
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (NSException *exception) {
        return nil;
    }
}

static long long TLSafePositiveInt64Getter(id object, NSString *name) {
    if (!object || name.length == 0) {
        return 0;
    }
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) {
        return 0;
    }
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || !signature.methodReturnType) {
        return 0;
    }
    const char *returnType = signature.methodReturnType;
    @try {
        long long value = 0;
        switch (returnType[0]) {
            case 'q':
                value = ((long long (*)(id, SEL))objc_msgSend)(object, selector);
                break;
            case 'Q': {
                unsigned long long raw = ((unsigned long long (*)(id, SEL))objc_msgSend)(object, selector);
                value = raw <= (unsigned long long)LLONG_MAX ? (long long)raw : 0;
                break;
            }
            case 'l':
                value = (long long)((long (*)(id, SEL))objc_msgSend)(object, selector);
                break;
            case 'L': {
                unsigned long raw = ((unsigned long (*)(id, SEL))objc_msgSend)(object, selector);
                value = raw <= (unsigned long)LLONG_MAX ? (long long)raw : 0;
                break;
            }
            case 'i':
                value = (long long)((int (*)(id, SEL))objc_msgSend)(object, selector);
                break;
            case 'I':
                value = (long long)((unsigned int (*)(id, SEL))objc_msgSend)(object, selector);
                break;
            case '@': {
                id raw = ((id (*)(id, SEL))objc_msgSend)(object, selector);
                NSString *catalogID = [TLAppleMusicIdentity catalogIDFromValue:raw];
                value = catalogID.length > 0 ? catalogID.longLongValue : 0;
                break;
            }
            default:
                value = 0;
                break;
        }
        return value > 0 ? value : 0;
    } @catch (NSException *exception) {
        return 0;
    }
}

static BOOL TLPlayerIsReallyMuted(AVPlayer *player) {
    if (!player) {
        return NO;
    }
    TLReadingRealPlayerMuted = YES;
    BOOL muted = NO;
    @try {
        muted = [player isMuted];
    } @catch (NSException *exception) {
        muted = NO;
    }
    TLReadingRealPlayerMuted = NO;
    return muted;
}

static BOOL TLPlayerItemHasVideo(AVPlayerItem *item) {
    if (!item) {
        return NO;
    }
    @try {
        CGSize size = item.presentationSize;
        return size.width > 0.0 && size.height > 0.0;
    } @catch (NSException *exception) {
        return NO;
    }
}

static BOOL TLSafeBoolGetter(id object, NSString *name, BOOL defaultValue) {
    if (!object || name.length == 0) {
        return defaultValue;
    }
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) {
        return defaultValue;
    }
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || !signature.methodReturnType) {
        return defaultValue;
    }
    const char *returnType = signature.methodReturnType;
    @try {
        if (returnType[0] == 'B') {
            return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
        }
        if (returnType[0] == 'c') {
            return ((signed char (*)(id, SEL))objc_msgSend)(object, selector) != 0;
        }
        if (returnType[0] == 'i' || returnType[0] == 'I') {
            return ((int (*)(id, SEL))objc_msgSend)(object, selector) != 0;
        }
    } @catch (NSException *exception) {
    }
    return defaultValue;
}

static double TLPlayerItemAudioDuration(AVPlayerItem *item) {
    if (!item) {
        return 0;
    }
    double dur = 0.0;
    @try {
        CMTime duration = item.duration;
        if (CMTIME_IS_NUMERIC(duration) && !CMTIME_IS_INDEFINITE(duration)) {
            double seconds = CMTimeGetSeconds(duration);
            if (isfinite(seconds) && seconds > 0.0) {
                dur = seconds;
            }
        }
        CMTime fwdEnd = item.forwardPlaybackEndTime;
        if (CMTIME_IS_NUMERIC(fwdEnd) && !CMTIME_IS_INDEFINITE(fwdEnd)) {
            double end = CMTimeGetSeconds(fwdEnd);
            if (isfinite(end) && end > 0.0 && (dur <= 0.0 || end < dur)) {
                dur = end;
            }
        }
    } @catch (NSException *exception) {
    }
    return dur;
}

static id TLUnwrapSongFromMPAVItem(id mpItem) {
    id generic = TLSafeObjectGetter(mpItem, @"modelGenericObject");
    if (!generic) {
        return nil;
    }
    id song = TLSafeObjectGetter(generic, @"song");
    if (song) {
        return song;
    }
    id anyObject = TLSafeObjectGetter(generic, @"anyObject");
    if (!anyObject) {
        return nil;
    }
    id playlistSong = TLSafeObjectGetter(anyObject, @"song");
    return playlistSong ?: anyObject;
}

static double TLResolvedDurationForPlayerItem(AVPlayerItem *item, id mpItem) {
    double dur = TLPlayerItemAudioDuration(item);
    if (dur <= 0.0 && mpItem) {
        dur = TLGetterDouble(mpItem, @"durationIfAvailable");
        if (!isfinite(dur) || dur <= 0.0) {
            SEL validSel = NSSelectorFromString(@"durationIsValid");
            if (![mpItem respondsToSelector:validSel] ||
                TLSafeBoolGetter(mpItem, @"durationIsValid", NO)) {
                dur = TLGetterDouble(mpItem, @"durationInSeconds");
            } else {
                dur = 0.0;
            }
        }
        if (!isfinite(dur) || dur <= 0.0) {
            id song = TLUnwrapSongFromMPAVItem(mpItem);
            if (song) {
                dur = TLGetterDouble(song, @"duration");
            }
        }
    }
    return (isfinite(dur) && dur > 0.0) ? dur : 0.0;
}

static NSDictionary *TLExtractTrackMetadata(id mpItem, AVPlayerItem *playerItem) {
    id song = TLUnwrapSongFromMPAVItem(mpItem);

    NSString *title = TLSafeObjectGetter(mpItem, @"mainTitle");
    if (![title isKindOfClass:[NSString class]] || title.length == 0) {
        id songTitle = TLSafeObjectGetter(song, @"title");
        title = [songTitle isKindOfClass:[NSString class]] ? songTitle : @"";
    }

    NSString *artist = TLSafeObjectGetter(mpItem, @"artist");
    if (![artist isKindOfClass:[NSString class]] || artist.length == 0) {
        artist = TLArtistName(TLSafeObjectGetter(song, @"artist")) ?: @"";
    }

    NSString *album = TLSafeObjectGetter(mpItem, @"album");
    if (![album isKindOfClass:[NSString class]] || album.length == 0) {
        album = TLAlbumTitleFromSong(song) ?: @"";
    }

    double duration = TLResolvedDurationForPlayerItem(playerItem, mpItem);

    long long adamID = TLSafePositiveInt64Getter(mpItem, @"storeItemInt64ID");
    if (adamID <= 0) {
        adamID = TLSafePositiveInt64Getter(mpItem, @"storeSubscriptionAdamID");
    }
    if (adamID <= 0 && song) {
        id identifiers = TLSafeObjectGetter(song, @"identifiers");
        id universalStore = TLSafeObjectGetter(identifiers, @"universalStore");
        if (universalStore) {
            adamID = TLSafePositiveInt64Getter(universalStore, @"subscriptionAdamID");
            if (adamID <= 0) {
                adamID = TLSafePositiveInt64Getter(universalStore, @"adamID");
            }
            if (adamID <= 0) {
                adamID = TLSafePositiveInt64Getter(universalStore, @"purchasedAdamID");
            }
        }
        if (adamID <= 0) {
            NSString *catalogID = [TLAppleMusicIdentity catalogIDFromSong:song];
            if (catalogID.length > 0) {
                adamID = catalogID.longLongValue;
            }
        }
    }

    return @{
        @"title": title ?: @"",
        @"artist": artist ?: @"",
        @"album": album ?: @"",
        @"duration": @(duration),
        @"adamID": @(adamID),
    };
}

static NSDictionary *TLMetadataFromTrackedPlayer(NSString *preferredAppleMusicID) {
    TLEnsureQueuePrefetchState();
    NSMutableArray<AVPlayerItem *> *orderedItems = [NSMutableArray array];
    NSMutableArray<NSArray *> *mappedPairs = [NSMutableArray array];

    [TLPrefetchStateLock lock];
    AVQueuePlayer *activePlayer = TLActiveMusicQueuePlayer;
    NSArray<AVQueuePlayer *> *players = TLTrackedQueuePlayers.allObjects ?: @[];
    for (AVPlayerItem *key in TLPlayerItemMPItemMap) {
        id mp = [TLPlayerItemMPItemMap objectForKey:key];
        if (key && mp) {
            [mappedPairs addObject:@[key, mp]];
        }
    }
    [TLPrefetchStateLock unlock];

    if (mappedPairs.count == 0) {
        return nil;
    }

    if (activePlayer) {
        @try {
            AVPlayerItem *current = activePlayer.currentItem;
            if (current) {
                [orderedItems addObject:current];
            }
        } @catch (NSException *exception) {
        }
    }
    for (AVQueuePlayer *player in players) {
        if (player == activePlayer) {
            continue;
        }
        @try {
            AVPlayerItem *current = player.currentItem;
            if (current && ![orderedItems containsObject:current]) {
                [orderedItems addObject:current];
            }
        } @catch (NSException *exception) {
        }
    }

    NSMutableArray<NSArray *> *candidates = [NSMutableArray arrayWithCapacity:mappedPairs.count];
    for (AVPlayerItem *playerItem in orderedItems) {
        for (NSArray *pair in mappedPairs) {
            if (pair[0] == playerItem) {
                [candidates addObject:pair];
                break;
            }
        }
    }
    for (NSArray *pair in mappedPairs) {
        if (![orderedItems containsObject:pair[0]]) {
            [candidates addObject:pair];
        }
    }

    NSDictionary *currentFallback = nil;
    for (NSArray *pair in candidates) {
        AVPlayerItem *playerItem = pair[0];
        id mpItem = pair[1];
        NSDictionary *meta = TLExtractTrackMetadata(mpItem, playerItem);
        NSString *metaTitle = [meta[@"title"] isKindOfClass:[NSString class]] ? meta[@"title"] : @"";
        if (metaTitle.length == 0) {
            continue;
        }
        long long metaAdamID = [meta[@"adamID"] longLongValue];
        NSString *metaID = metaAdamID > 0 ? [NSString stringWithFormat:@"%lld", metaAdamID] : @"";
        NSDictionary *normalized = @{
            @"title": metaTitle,
            @"artist": [meta[@"artist"] isKindOfClass:[NSString class]] ? meta[@"artist"] : @"",
            @"album": [meta[@"album"] isKindOfClass:[NSString class]] ? meta[@"album"] : @"",
            @"duration": meta[@"duration"] ?: @0,
            @"appleMusicID": metaID,
            @"source": @"MPAVItem",
        };
        if (preferredAppleMusicID.length > 0 && metaID.length > 0 &&
            [metaID isEqualToString:preferredAppleMusicID]) {
            return normalized;
        }
        if (!currentFallback && [orderedItems containsObject:playerItem]) {
            currentFallback = normalized;
        }
    }

    // Only use the active currentItem fallback when no preferred ID was given
    // or the active item does not have a conflicting catalog ID.
    if (currentFallback) {
        NSString *fallbackID = currentFallback[@"appleMusicID"];
        if (preferredAppleMusicID.length == 0 || fallbackID.length == 0 ||
            [fallbackID isEqualToString:preferredAppleMusicID]) {
            return currentFallback;
        }
    }
    return nil;
}

static double TLDurationFromTrackedPlayer(NSString *artist, NSString *title,
                                          NSString *appleMusicID) {
    TLEnsureQueuePrefetchState();
    NSMutableArray<AVPlayerItem *> *orderedItems = [NSMutableArray array];
    NSMutableArray<NSArray *> *mappedPairs = [NSMutableArray array];

    [TLPrefetchStateLock lock];
    AVQueuePlayer *activePlayer = TLActiveMusicQueuePlayer;
    NSArray<AVQueuePlayer *> *players = TLTrackedQueuePlayers.allObjects ?: @[];
    for (AVPlayerItem *key in TLPlayerItemMPItemMap) {
        id mp = [TLPlayerItemMPItemMap objectForKey:key];
        if (key && mp) {
            [mappedPairs addObject:@[key, mp]];
        }
    }
    [TLPrefetchStateLock unlock];

    if (activePlayer) {
        @try {
            AVPlayerItem *current = activePlayer.currentItem;
            if (current) {
                [orderedItems addObject:current];
            }
        } @catch (NSException *exception) {
        }
    }
    for (AVQueuePlayer *player in players) {
        if (player == activePlayer) {
            continue;
        }
        @try {
            AVPlayerItem *current = player.currentItem;
            if (current && ![orderedItems containsObject:current]) {
                [orderedItems addObject:current];
            }
        } @catch (NSException *exception) {
        }
    }

    NSMutableArray<NSArray *> *candidates = [NSMutableArray arrayWithCapacity:mappedPairs.count];
    for (AVPlayerItem *playerItem in orderedItems) {
        for (NSArray *pair in mappedPairs) {
            if (pair[0] == playerItem) {
                [candidates addObject:pair];
                break;
            }
        }
    }
    for (NSArray *pair in mappedPairs) {
        if (![orderedItems containsObject:pair[0]]) {
            [candidates addObject:pair];
        }
    }

    for (NSArray *pair in candidates) {
        AVPlayerItem *playerItem = pair[0];
        id mpItem = pair[1];
        NSDictionary *meta = TLExtractTrackMetadata(mpItem, playerItem);
        long long metaAdamID = [meta[@"adamID"] longLongValue];
        NSString *metaID = metaAdamID > 0 ? [NSString stringWithFormat:@"%lld", metaAdamID] : nil;
        BOOL idMatch = appleMusicID.length > 0 && metaID.length > 0 &&
                       [metaID isEqualToString:appleMusicID];
        BOOL titleMatch = TLMetadataStringMatches(meta[@"title"], title) &&
                          (artist.length == 0 || [meta[@"artist"] length] == 0 ||
                           TLMetadataStringMatches(meta[@"artist"], artist));
        if (idMatch || titleMatch) {
            double dur = [meta[@"duration"] doubleValue];
            if (dur > 0) {
                return dur;
            }
        }
    }
    return 0.0;
}

static NSString *TLPrefetchKeyForTrack(long long adamID, NSString *title,
                                       NSString *artist, double duration) {
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *normTitle = [[(title ?: @"") stringByTrimmingCharactersInSet:ws] lowercaseString];
    NSString *normArtist = [[(artist ?: @"") stringByTrimmingCharactersInSet:ws] lowercaseString];
    long long durSec = duration > 0 ? llround(duration) : 0;
    if (adamID > 0) {
        return [NSString stringWithFormat:@"adam:%lld|%@|%@|%lld",
                adamID, normTitle, normArtist, durSec];
    }
    if (normTitle.length > 0) {
        return [NSString stringWithFormat:@"meta:%@|%@|%lld",
                normTitle, normArtist, durSec];
    }
    return nil;
}

static BOOL TLShouldAttemptPrefetchKey(NSString *key) {
    if (key.length == 0) {
        return NO;
    }
    [TLPrefetchStateLock lock];
    BOOL inFlight = [TLPrefetchInFlightKeys containsObject:key];
    NSNumber *state = TLPrefetchAttemptState[key];
    [TLPrefetchStateLock unlock];
    if (inFlight) {
        return NO;
    }
    if (state) {
        double val = state.doubleValue;
        if (val < 0) {
            return NO;
        }
        if (CACurrentMediaTime() - val < 30.0) {
            return NO;
        }
    }
    return YES;
}

static void TLMarkPrefetchAttemptState(NSString *key, double stateValue) {
    if (key.length == 0) {
        return;
    }
    [TLPrefetchStateLock lock];
    [TLPrefetchAttemptOrder removeObject:key];
    [TLPrefetchAttemptOrder addObject:key];
    TLPrefetchAttemptState[key] = @(stateValue);
    while (TLPrefetchAttemptOrder.count > 256) {
        NSString *oldest = TLPrefetchAttemptOrder.firstObject;
        [TLPrefetchAttemptOrder removeObjectAtIndex:0];
        if (oldest) {
            [TLPrefetchAttemptState removeObjectForKey:oldest];
        }
    }
    [TLPrefetchStateLock unlock];
}

static NSString *TLExtractTTMLFromLyricsResponse(id<TLStoreLyricsResponseProtocol> response) {
    if (!response) {
        return nil;
    }
    if ([response isKindOfClass:[NSString class]]) {
        NSString *direct = (NSString *)response;
        return direct.length > 0 ? direct : nil;
    }
    id ttml = TLSafeObjectGetter(response, @"TTML");
    if ([ttml isKindOfClass:[NSString class]] && [(NSString *)ttml length] > 0) {
        return ttml;
    }
    id content = TLSafeObjectGetter(response, @"lyricsContent");
    if ([content isKindOfClass:[NSString class]] && [(NSString *)content length] > 0) {
        return content;
    }
    id lyricsObj = TLSafeObjectGetter(response, @"lyrics");
    if ([lyricsObj isKindOfClass:[NSString class]] && [(NSString *)lyricsObj length] > 0) {
        return lyricsObj;
    }
    if (lyricsObj) {
        id nestedTTML = TLSafeObjectGetter(lyricsObj, @"TTML");
        if ([nestedTTML isKindOfClass:[NSString class]] && [(NSString *)nestedTTML length] > 0) {
            return nestedTTML;
        }
        id nestedContent = TLSafeObjectGetter(lyricsObj, @"lyricsContent");
        if ([nestedContent isKindOfClass:[NSString class]] && [(NSString *)nestedContent length] > 0) {
            return nestedContent;
        }
    }
    return nil;
}

static void TLHandlePrefetchedTTML(NSString *ttml,
                                   NSUInteger slot,
                                   long long adamID,
                                   NSString *title,
                                   NSString *artist,
                                   NSString *album,
                                   double duration,
                                   double elapsedMs,
                                   TLSettings *settings) {
    double ttmlLastEnd = [TLTTMLBuilder durationHintFromTTML:ttml];
    if (duration > 0 && ttmlLastEnd > duration + 10.0) {
        TLDiag(@"prefetch.ttml.reject reason=duration-mismatch slot=%lu adamID=%lld lastEnd=%.1f dur=%.1f title=«%@»",
               (unsigned long)slot, adamID, ttmlLastEnd, duration, TLClipString(title, 40));
        return;
    }

    double effectiveDuration = duration > 0 ? duration : ttmlLastEnd;
    NSString *adamIDString = adamID > 0 ? [NSString stringWithFormat:@"%lld", adamID] : nil;
    unsigned long bytes = (unsigned long)[ttml lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    TLDiag(@"prefetch.ttml.ok slot=%lu adamID=%lld bytes=%lu ms=%.1f dur=%.1f title=«%@» artist=«%@»",
           (unsigned long)slot, adamID, bytes, elapsedMs, effectiveDuration,
           TLClipString(title, 40), TLClipString(artist, 40));
    TLMatchTrace(@"prefetch.ttml.ok slot=%lu adamID=%lld bytes=%lu ms=%.1f title=«%@»",
                 (unsigned long)slot, adamID, bytes, elapsedMs, title ?: @"");

    NSString *lang = [TLTTML languageFromTTML:ttml];
    if (settings.skipChinese && [[lang lowercaseString] hasPrefix:@"zh"]) {
        TLDiag(@"prefetch.ttml.skip-chinese slot=%lu adamID=%lld lang=%@ title=«%@»",
               (unsigned long)slot, adamID, lang ?: @"?", TLClipString(title, 40));
        return;
    }

    if (title.length > 0) {
        [TLTranslator registerReferenceTTML:ttml artist:artist title:title];
        if ([TLTranslator hasCachedTranslationForArtist:artist title:title duration:effectiveDuration]) {
            TLDiag(@"prefetch.trans.cached slot=%lu title=«%@» artist=«%@»",
                   (unsigned long)slot, TLClipString(title, 40), TLClipString(artist, 40));
        } else {
            NSString *titleCopy = [title copy];
            NSString *artistCopy = [artist copy];
            [TLTranslator prefetchForArtist:artist
                                      title:title
                                      album:album
                               appleMusicID:adamIDString
                                   duration:effectiveDuration
                                 completion:^(BOOL ready) {
                TLDiag(@"prefetch.trans.ready slot=%lu ready=%d title=«%@» artist=«%@»",
                       (unsigned long)slot, ready,
                       TLClipString(titleCopy, 40), TLClipString(artistCopy, 40));
            }];
        }
    }

    if (settings.replaceLowQualityLyrics) {
        NSDictionary *sourcePreferences =
            [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
        NSArray *sourceOrder = sourcePreferences[@"TTMLSourceOrder"];
        NSString *preferredTTMLSource =
            [sourceOrder isKindOfClass:NSArray.class] &&
                    [sourceOrder.firstObject isKindOfClass:NSString.class]
                ? sourceOrder.firstObject
                : sourcePreferences[TLKeyTTMLSource];
        NSString *songSourceOverride = [TLSongCacheManager translationSourceOverrideForArtist:artist title:title];
        NSString *songTTMLOverride = [TLSongCacheManager ttmlSourceOverrideForArtist:artist title:title];
        BOOL ttmlOverrideOff = [songTTMLOverride isEqualToString:@"off"];
        BOOL explicitTTMLSource = songTTMLOverride.length > 0 && !ttmlOverrideOff;
        BOOL preferApple = [songSourceOverride isEqualToString:@"apple"] ||
            (!ttmlOverrideOff && songSourceOverride.length == 0 &&
             ([songTTMLOverride isEqualToString:@"apple"] ||
              (songTTMLOverride.length == 0 &&
               [preferredTTMLSource isKindOfClass:NSString.class] &&
               [preferredTTMLSource isEqualToString:@"apple"])));
        if (!ttmlOverrideOff && ([TLTTMLBuilder isLowQualityTTML:ttml] || preferApple || explicitTTMLSource)) {
            [TLTTMLBuilder prefetchReplacementForTTML:ttml
                                               artist:artist
                                                title:title
                                                album:album
                                         appleMusicID:adamIDString
                                             duration:effectiveDuration];
        }
    }
}

static void TLPrefetchTrackMetadata(NSDictionary *meta, NSUInteger slot, TLSettings *settings) {
    NSString *title = meta[@"title"] ?: @"";
    NSString *artist = meta[@"artist"] ?: @"";
    NSString *album = meta[@"album"] ?: @"";
    double duration = [meta[@"duration"] doubleValue];
    long long adamID = [meta[@"adamID"] longLongValue];

    NSString *key = TLPrefetchKeyForTrack(adamID, title, artist, duration);
    if (!TLShouldAttemptPrefetchKey(key)) {
        [TLPrefetchStateLock lock];
        BOOL inFlight = key.length > 0 && [TLPrefetchInFlightKeys containsObject:key];
        NSNumber *state = key.length > 0 ? TLPrefetchAttemptState[key] : nil;
        [TLPrefetchStateLock unlock];
        TLDiag(@"diag.switch.prefetch-skip slot=%lu reason=%@ adamID=%lld title=«%@»",
               (unsigned long)slot,
               inFlight ? @"in-flight" : (state ? (state.doubleValue < 0 ? @"done" : @"cooldown") : @"empty-key"),
               adamID, TLClipString(title, 40));
        return;
    }

    BOOL hasCachedTranslation = title.length > 0 &&
        [TLTranslator hasCachedTranslationForArtist:artist title:title duration:duration];
    if (adamID > 0 && !settings.replaceLowQualityLyrics && hasCachedTranslation) {
        TLMarkPrefetchAttemptState(key, -1.0);
        TLDiag(@"prefetch.skip.cached slot=%lu adamID=%lld title=«%@»",
               (unsigned long)slot, adamID, TLClipString(title, 40));
        return;
    }

    Class opClass = adamID > 0 ? NSClassFromString(@"MPStoreLyricsRequestOperation") : Nil;
    if (adamID > 0 && opClass) {
        id<TLStoreLyricsRequestOperationProtocol> op = [[opClass alloc] init];
        if ([op isKindOfClass:[NSOperation class]] &&
            [op respondsToSelector:@selector(setSongAdamID:)] &&
            [op respondsToSelector:@selector(setResponseHandler:)]) {
            [TLPrefetchStateLock lock];
            [TLPrefetchInFlightKeys addObject:key];
            [TLPrefetchStateLock unlock];

            NSString *keyCopy = [key copy];
            NSString *titleCopy = [title copy];
            NSString *artistCopy = [artist copy];
            NSString *albumCopy = [album copy];
            NSString *adamIDString = [NSString stringWithFormat:@"%lld", adamID];
            CFTimeInterval startedAt = CACurrentMediaTime();

            [op setSongAdamID:adamID];
            [op setResponseHandler:^(id<TLStoreLyricsResponseProtocol> response, NSError *error) {
                CFTimeInterval elapsedMs = (CACurrentMediaTime() - startedAt) * 1000.0;
                dispatch_async(TLPrefetchWorkQueue, ^{
                    @autoreleasepool {
                        [TLPrefetchStateLock lock];
                        [TLPrefetchInFlightKeys removeObject:keyCopy];
                        [TLPrefetchStateLock unlock];

                        TLSettings *liveSettings = [TLSettings current];
                        if (!liveSettings.enabled || !liveSettings.prefetchNextTrackLyrics) {
                            return;
                        }
                        NSString *ttml = TLExtractTTMLFromLyricsResponse(response);
                        if (ttml.length == 0) {
                            TLMarkPrefetchAttemptState(keyCopy, error ? CACurrentMediaTime() : -1.0);
                            TLDiag(@"prefetch.ttml.miss slot=%lu adamID=%lld ms=%.1f err=%ld title=«%@»",
                                   (unsigned long)slot, adamID, elapsedMs,
                                   (long)(error ? error.code : 0), TLClipString(titleCopy, 40));
                            if (titleCopy.length > 0 &&
                                ![TLTranslator hasCachedTranslationForArtist:artistCopy
                                                                       title:titleCopy
                                                                    duration:duration]) {
                                [TLTranslator prefetchForArtist:artistCopy
                                                          title:titleCopy
                                                          album:albumCopy
                                                   appleMusicID:adamIDString
                                                       duration:duration
                                                     completion:^(BOOL ready) {
                                    TLDiag(@"prefetch.trans.ready slot=%lu fallback=1 ready=%d title=«%@»",
                                           (unsigned long)slot, ready, TLClipString(titleCopy, 40));
                                }];
                            }
                            return;
                        }

                        TLMarkPrefetchAttemptState(keyCopy, -1.0);
                        TLHandlePrefetchedTTML(ttml, slot, adamID, titleCopy, artistCopy,
                                               albumCopy, duration, elapsedMs, liveSettings);
                    }
                });
            }];
            [TLStoreLyricsOpQueue addOperation:(NSOperation *)op];
            TLDiag(@"prefetch.ttml.start slot=%lu adamID=%lld ops=%lu title=«%@»",
                   (unsigned long)slot, adamID,
                   (unsigned long)TLStoreLyricsOpQueue.operationCount,
                   TLClipString(titleCopy, 40));
            return;
        }
    }

    // Local/non-catalog item fallback (no store adamID): warm translation cache from metadata.
    TLMarkPrefetchAttemptState(key, -1.0);
    if (title.length > 0 && !hasCachedTranslation) {
        NSString *titleCopy = [title copy];
        [TLTranslator prefetchForArtist:artist
                                  title:title
                                  album:album
                           appleMusicID:nil
                               duration:duration
                             completion:^(BOOL ready) {
            TLDiag(@"prefetch.trans.ready slot=%lu local=1 ready=%d title=«%@»",
                   (unsigned long)slot, ready, TLClipString(titleCopy, 40));
        }];
    }
}

static AVQueuePlayer *TLSelectBestMusicQueuePlayer(NSArray<AVQueuePlayer *> *candidates,
                                                   NSArray<AVPlayerItem *> **outItems) {
    AVQueuePlayer *bestPlayer = nil;
    NSArray<AVPlayerItem *> *bestItems = nil;
    NSInteger bestScore = -1;

    for (AVQueuePlayer *player in candidates) {
        if (![player isKindOfClass:[AVQueuePlayer class]]) {
            continue;
        }
        AVPlayerActionAtItemEnd actionAtEnd = AVPlayerActionAtItemEndPause;
        NSArray<AVPlayerItem *> *items = nil;
        float rate = 0;
        @try {
            actionAtEnd = player.actionAtItemEnd;
            items = [player items];
            rate = player.rate;
        } @catch (NSException *exception) {
            continue;
        }
        if (actionAtEnd != AVPlayerActionAtItemEndAdvance) {
            continue;
        }
        if (TLPlayerIsReallyMuted(player)) {
            continue;
        }
        if (items.count == 0) {
            continue;
        }
        AVPlayerItem *firstItem = items[0];
        if (TLPlayerItemHasVideo(firstItem)) {
            continue;
        }
        [TLPrefetchStateLock lock];
        BOOL hasMPItem = [TLPlayerItemMPItemMap objectForKey:firstItem] != nil;
        [TLPrefetchStateLock unlock];
        double audioDur = TLPlayerItemAudioDuration(firstItem);
        if (!hasMPItem && audioDur <= 0) {
            continue;
        }
        NSInteger score = (hasMPItem ? 10 : 1) + (rate > 0 ? 5 : 0);
        if (score > bestScore) {
            bestScore = score;
            bestPlayer = player;
            bestItems = items;
        }
    }
    if (outItems) {
        *outItems = bestItems;
    }
    return bestPlayer;
}

static void TLScheduleQueuePrefetchCheckWithDelay(NSString *trigger, NSTimeInterval delaySeconds);

static void TLRunQueuePrefetchCheck(NSString *trigger) {
    TLSettings *settings = [TLSettings current];
    if (!settings.enabled || !settings.prefetchNextTrackLyrics) {
        return;
    }

    [TLPrefetchStateLock lock];
    NSMutableArray<AVQueuePlayer *> *candidates = [NSMutableArray array];
    AVQueuePlayer *active = TLActiveMusicQueuePlayer;
    if (active) {
        [candidates addObject:active];
    }
    for (AVQueuePlayer *player in TLTrackedQueuePlayers) {
        if (player && player != active) {
            [candidates addObject:player];
        }
    }
    [TLPrefetchStateLock unlock];

    NSArray<AVPlayerItem *> *items = nil;
    AVQueuePlayer *musicPlayer = TLSelectBestMusicQueuePlayer(candidates, &items);
    if (!musicPlayer || items.count == 0) {
        return;
    }

    [TLPrefetchStateLock lock];
    TLActiveMusicQueuePlayer = musicPlayer;
    [TLPrefetchStateLock unlock];

    NSUInteger inspectCount = MIN(items.count, (NSUInteger)2);
    NSMutableArray<NSDictionary *> *slotMetas = [NSMutableArray arrayWithCapacity:inspectCount];
    BOOL needsRetry = NO;
    NSMutableString *pointerSig = [NSMutableString stringWithFormat:@"%p|%lu", musicPlayer, (unsigned long)items.count];

    for (NSUInteger i = 0; i < inspectCount; i++) {
        AVPlayerItem *playerItem = items[i];
        [pointerSig appendFormat:@"|%p", playerItem];
        if (TLPlayerItemHasVideo(playerItem)) {
            [slotMetas addObject:@{}];
            continue;
        }
        [TLPrefetchStateLock lock];
        id mpItem = [TLPlayerItemMPItemMap objectForKey:playerItem];
        [TLPrefetchStateLock unlock];
        if (!mpItem) {
            needsRetry = YES;
            [slotMetas addObject:@{}];
            continue;
        }
        NSDictionary *meta = TLExtractTrackMetadata(mpItem, playerItem);
        if ([meta[@"title"] length] == 0 && [meta[@"adamID"] longLongValue] <= 0) {
            needsRetry = YES;
        }
        [slotMetas addObject:meta];
    }

    NSDictionary *meta0 = slotMetas.count > 0 ? slotMetas[0] : @{};
    NSDictionary *meta1 = slotMetas.count > 1 ? slotMetas[1] : @{};
    NSString *queueSig = [NSString stringWithFormat:@"%lu|%@|%lld|%@|%lld",
                          (unsigned long)items.count,
                          meta0[@"title"] ?: @"", [meta0[@"adamID"] longLongValue],
                          meta1[@"title"] ?: @"", [meta1[@"adamID"] longLongValue]];

    [TLPrefetchStateLock lock];
    BOOL queueChanged = ![queueSig isEqualToString:TLLastLoggedQueueSignature ?: @""];
    if (queueChanged) {
        TLLastLoggedQueueSignature = queueSig;
    }
    BOOL shouldScheduleRetry = needsRetry && ![pointerSig isEqualToString:TLLastRetryQueueSignature ?: @""];
    if (shouldScheduleRetry) {
        TLLastRetryQueueSignature = [pointerSig copy];
    } else if (!needsRetry) {
        TLLastRetryQueueSignature = nil;
    }
    [TLPrefetchStateLock unlock];

    if (queueChanged) {
        TLDiag(@"prefetch.queue trigger=%@ count=%lu item0=«%@»(%lld) item1=«%@»(%lld)",
               trigger ?: @"?",
               (unsigned long)items.count,
               TLClipString(meta0[@"title"], 32), [meta0[@"adamID"] longLongValue],
               TLClipString(meta1[@"title"], 32), [meta1[@"adamID"] longLongValue]);
    }

    if (shouldScheduleRetry) {
        TLScheduleQueuePrefetchCheckWithDelay(@"queue.retry", 0.35);
    }

    for (NSUInteger i = 0; i < slotMetas.count; i++) {
        NSDictionary *meta = slotMetas[i];
        if ([meta[@"title"] length] == 0 && [meta[@"adamID"] longLongValue] <= 0) {
            continue;
        }
        TLPrefetchTrackMetadata(meta, i, settings);
    }
}

static void TLScheduleQueuePrefetchCheckWithDelay(NSString *trigger, NSTimeInterval delaySeconds) {
    TLEnsureQueuePrefetchState();
    CFTimeInterval now = CACurrentMediaTime();
    [TLPrefetchStateLock lock];
    double dtMs = TLLastSwitchTriggerAt > 0 ? (now - TLLastSwitchTriggerAt) * 1000.0 : -1.0;
    TLLastSwitchTriggerAt = now;
    uint64_t swSeq = ++TLSwitchTriggerSeq;
    TLPrefetchTriggerReason = [trigger copy];
    TLPrefetchPendingGeneration++;
    uint64_t scheduledGeneration = TLPrefetchPendingGeneration;
    [TLPrefetchStateLock unlock];

    TLDiag(@"diag.switch.queue-sched seq=%llu trigger=%@ dtMs=%.1f gen=%llu delay=%.2f",
           (unsigned long long)swSeq, trigger ?: @"?", dtMs,
           (unsigned long long)scheduledGeneration, delaySeconds);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySeconds * NSEC_PER_SEC)),
                   TLPrefetchWorkQueue, ^{
        @autoreleasepool {
            [TLPrefetchStateLock lock];
            uint64_t latestGeneration = TLPrefetchPendingGeneration;
            BOOL stale = (scheduledGeneration != latestGeneration);
            NSString *reason = TLPrefetchTriggerReason ?: @"queue";
            [TLPrefetchStateLock unlock];
            if (!stale) {
                TLRunQueuePrefetchCheck(reason);
            } else {
                TLDiag(@"diag.switch.queue-drop gen=%llu latest=%llu trigger=%@",
                       (unsigned long long)scheduledGeneration,
                       (unsigned long long)latestGeneration,
                       trigger ?: @"?");
            }
        }
    });
}

static void TLScheduleQueuePrefetchCheck(NSString *trigger) {
    TLScheduleQueuePrefetchCheckWithDelay(trigger, 0.08);
}

typedef id (*TLAVPlayerInitWithDispatchQueueIMP)(id __attribute__((ns_consumed)), SEL, id) __attribute__((ns_returns_retained));
static TLAVPlayerInitWithDispatchQueueIMP TLOrigAVPlayerInitWithDispatchQueue = NULL;
static id __attribute__((ns_returns_retained)) TLAVPlayerInitWithDispatchQueue(
    id __attribute__((ns_consumed)) self, SEL _cmd, id queue) {
    id result = TLOrigAVPlayerInitWithDispatchQueue
        ? TLOrigAVPlayerInitWithDispatchQueue(self, _cmd, queue)
        : self;
    if ([result isKindOfClass:[AVQueuePlayer class]]) {
        TLRegisterQueuePlayer((AVQueuePlayer *)result);
        TLScheduleQueuePrefetchCheck(@"avplayer.initWithDispatchQueue");
    }
    return result;
}

static void TLHandleMPAVItemBoundPlayerItem(id mpItem, id playerItem, NSString *trigger) {
    if (!mpItem || ![playerItem isKindOfClass:[AVPlayerItem class]]) {
        return;
    }
    TLEnsureQueuePrefetchState();
    [TLPrefetchStateLock lock];
    [TLPlayerItemMPItemMap setObject:mpItem forKey:(AVPlayerItem *)playerItem];
    TLLastRetryQueueSignature = nil;
    [TLPrefetchStateLock unlock];
    TLScheduleQueuePrefetchCheck(trigger);
}

static IMP TLOrigMPAVItemSetPlayerItem = NULL;
static void TLMPAVItemSetPlayerItem(id self, SEL _cmd, id playerItem) {
    if (TLOrigMPAVItemSetPlayerItem) {
        ((void (*)(id, SEL, id))TLOrigMPAVItemSetPlayerItem)(self, _cmd, playerItem);
    }
    TLHandleMPAVItemBoundPlayerItem(self, playerItem, @"mpavitem.setPlayerItem");
}

static IMP TLOrigMPAVItemReplacePlayerItem = NULL;
static void TLMPAVItemReplacePlayerItem(id self, SEL _cmd, id playerItem) {
    if (TLOrigMPAVItemReplacePlayerItem) {
        ((void (*)(id, SEL, id))TLOrigMPAVItemReplacePlayerItem)(self, _cmd, playerItem);
    }
    TLHandleMPAVItemBoundPlayerItem(self, playerItem, @"mpavitem.replacePlayerItem");
}

static IMP TLOrigMPAVItemAddObservations = NULL;
static void TLMPAVItemAddObservations(id self, SEL _cmd, id playerItem) {
    if (TLOrigMPAVItemAddObservations) {
        ((void (*)(id, SEL, id))TLOrigMPAVItemAddObservations)(self, _cmd, playerItem);
    }
    TLHandleMPAVItemBoundPlayerItem(self, playerItem, @"mpavitem.addObservations");
}

static BOOL TLHookVoidOneArgMethod(Class cls, SEL selector, IMP replacement, IMP *outOrig) {
    if (!cls || !selector || !replacement || !outOrig) {
        return NO;
    }
    Method method = class_getInstanceMethod(cls, selector);
    if (!method || method_getNumberOfArguments(method) != 3) {
        return NO;
    }
    char returnType[8] = {0};
    method_getReturnType(method, returnType, sizeof(returnType));
    if (returnType[0] != 'v') {
        return NO;
    }
    MSHookMessageEx(cls, selector, replacement, outOrig);
    return YES;
}

static void TLInstallQueuePrefetchHooks(void) {
    TLEnsureQueuePrefetchState();
    SEL initQueueSel = NSSelectorFromString(@"initWithDispatchQueue:");
    Method initQueueMethod = class_getInstanceMethod([AVPlayer class], initQueueSel);
    BOOL hookedInitQueue = NO;
    if (initQueueMethod && method_getNumberOfArguments(initQueueMethod) == 3) {
        char returnType[8] = {0};
        method_getReturnType(initQueueMethod, returnType, sizeof(returnType));
        if (returnType[0] == '@') {
            MSHookMessageEx([AVPlayer class], initQueueSel,
                            (IMP)TLAVPlayerInitWithDispatchQueue,
                            (IMP *)&TLOrigAVPlayerInitWithDispatchQueue);
            hookedInitQueue = YES;
        }
    }

    Class mpavItemClass = NSClassFromString(@"MPAVItem");
    BOOL hookedSet = TLHookVoidOneArgMethod(
        mpavItemClass, NSSelectorFromString(@"setPlayerItem:"),
        (IMP)TLMPAVItemSetPlayerItem, &TLOrigMPAVItemSetPlayerItem);
    BOOL hookedReplace = TLHookVoidOneArgMethod(
        mpavItemClass, NSSelectorFromString(@"replacePlayerItemWithPlayerItem:"),
        (IMP)TLMPAVItemReplacePlayerItem, &TLOrigMPAVItemReplacePlayerItem);
    BOOL hookedObs = TLHookVoidOneArgMethod(
        mpavItemClass, NSSelectorFromString(@"_addObservationsForAVPlayerItem:"),
        (IMP)TLMPAVItemAddObservations, &TLOrigMPAVItemAddObservations);
    TLDiag(@"prefetch.hooks initQueue=%d mpavitem=%d set=%d replace=%d obs=%d",
           hookedInitQueue, mpavItemClass != Nil, hookedSet, hookedReplace, hookedObs);
}

static NSArray *TLAlbumSongsFromSong(id song) {
    id album = TLGetter(song, @"album");
    id tracks = TLGetter(album, @"tracks");
    if ([tracks isKindOfClass:[NSArray class]]) {
        return tracks;
    }
    id all = TLGetter(tracks, @"allItems");
    return [all isKindOfClass:[NSArray class]] ? all : nil;
}

/// Publishes the Apple album identity and starts background provider matching.
/// This call only reads the already materialized model and never waits for I/O.
static void TLSubmitAlbumIdentity(id song, NSString *artist,
                                  NSString *title, double duration) {
    if (!song || artist.length == 0 || title.length == 0) {
        return;
    }
    NSArray *songs = TLAlbumSongsFromSong(song);
    NSString *album = TLAlbumTitleFromSong(song);
    if (songs.count < 2 || album.length == 0) {
        TLMatchTrace(@"album.apple.missing title=«%@»", title ?: @"");
        return;
    }
    NSMutableArray<NSDictionary *> *tracks = [NSMutableArray arrayWithCapacity:songs.count];
    NSInteger index = NSNotFound;
    for (NSUInteger i = 0; i < songs.count; i++) {
        id track = songs[i];
        NSString *trackTitle = TLGetter(track, @"title") ?: @"";
        double trackDuration = TLGetterDouble(track, @"duration");
        [tracks addObject:@{@"title": trackTitle,
                            @"duration": @(trackDuration)}];
        if (index == NSNotFound && trackTitle.length > 0 &&
            [trackTitle isEqualToString:title] &&
            (duration <= 0 || fabs(trackDuration - duration) <= 1.0)) {
            index = (NSInteger)i;
        }
    }
    if (index == NSNotFound && duration > 0) {
        double best = 1.0;
        for (NSUInteger i = 0; i < tracks.count; i++) {
            double delta = fabs([tracks[i][@"duration"] doubleValue] - duration);
            if (delta < best) {
                best = delta;
                index = (NSInteger)i;
            }
        }
    }
    if (index == NSNotFound) {
        TLMatchTrace(@"album.apple.no-index title=«%@» album=«%@» tracks=%lu",
                     title, album, (unsigned long)tracks.count);
        return;
    }
    TLMatchTrace(@"album.apple title=«%@» album=«%@» tracks=%lu index=%ld",
                 title, album, (unsigned long)tracks.count, (long)index);
    [TLAlbumResolver submitArtist:artist album:album tracks:tracks index:index];
}

/// Prefetch the next three queue items when the user opens the lyrics page.
/// Disabled by default; the queue shape was verified with queue-dump.
static void TLPreloadUpcomingFromResponse(id response) {
    if (!response || !TLPreferenceBool(TLKeyPreloadUpcoming, NO)) {
        return;
    }
    static BOOL dumpedQueueClasses = NO;
    if (!dumpedQueueClasses) {
        dumpedQueueClasses = YES;
        NSArray<NSString *> *classes = @[
            @"MPCMediaRemoteController",
            @"MPCPlayerResponseTracklist",
            @"_MPCPlayerResponseTracklistDataSource",
            @"MPCPlayerResponseItem",
        ];
        for (NSString *name in classes) {
            Class cls = NSClassFromString(name);
            if (!cls) {
                TLDiag(@"preload.methods %@ missing", name);
                continue;
            }
            unsigned int count = 0;
            Method *methods = class_copyMethodList(cls, &count);
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            for (unsigned int i = 0; i < count && names.count < 120; i++) {
                [names addObject:NSStringFromSelector(method_getName(methods[i]))];
            }
            free(methods);
            TLDiag(@"preload.methods %@ %@", name,
                   [names componentsJoinedByString:@","]);
        }
    }
    id tracklist = TLGetter(response, @"tracklist");
    id items = TLGetter(tracklist, @"items");
    id playingIndexPath = TLGetter(tracklist, @"playingItemIndexPath");
    if (!items) {
        return;
    }

    NSString *unique = TLGetter(tracklist, @"uniqueIdentifier");
    long long shuffleType = TLGetterInteger(tracklist, @"shuffleType");
    long long repeatType = TLGetterInteger(tracklist, @"repeatType");
    if (shuffleType > 0) {
        // Shuffle preloading is intentionally not implemented: following the
        // shuffled order requires repeated controller requests that can hang
        // the Music app. Sequential playback only.
        TLDiag(@"preload.skipped shuffle=%lld", shuffleType);
        return;
    }
    NSString *key = [NSString stringWithFormat:@"%@|%lld|%lld|%@",
                     unique ?: @"", shuffleType, repeatType,
                     playingIndexPath ?: @""];
    static NSString *lastKey = nil;
    static NSLock *lock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSLock alloc] init];
    });
    [lock lock];
    BOOL same = [key isEqualToString:lastKey ?: @""];
    if (!same) {
        lastKey = key;
    }
    [lock unlock];
    if (same) {
        return;
    }
    TLDiag(@"preload.key unique=%@ shuffle=%lld repeat=%lld playing=%@",
           unique, shuffleType, repeatType, playingIndexPath);

    long long upNext = TLGetterInteger(tracklist, @"upNextItemCount");
    long long globalCount = TLGetterInteger(tracklist, @"globalItemCount");
    long long playingGlobal = TLGetterInteger(tracklist, @"playingItemGlobalIndex");
    NSInteger sections = TLGetterInteger(items, @"numberOfSections");
    long long section0Count = TLGetterIntegerWithInt(items, @"numberOfItemsInSection:", 0);
    NSArray *allItems = TLGetter(items, @"allItems");
    NSUInteger allCount = [allItems isKindOfClass:[NSArray class]] ? allItems.count : 0;
    TLDiag(@"preload.upcoming all=%lu sections=%ld section0=%lld upNext=%lld global=%lld playingGlobal=%lld playing=%@",
           (unsigned long)allCount, (long)sections, section0Count, upNext,
           globalCount, playingGlobal, playingIndexPath);

    // playQueueIdentifiersForRange: crashes Music on some queues even when
    // called with a freshly-read controller, so it is never used here.

    id displayItems = TLGetter(tracklist, @"displayItems");
    NSInteger displaySections = TLGetterInteger(displayItems, @"numberOfSections");
    long long display0 = TLGetterIntegerWithInt(displayItems,
                                                @"numberOfItemsInSection:", 0);
    TLDiag(@"preload.display sections=%ld section0=%lld",
           (long)displaySections, display0);

    static BOOL dumpedDataSource = NO;
    if (!dumpedDataSource) {
        id dataSource = TLGetter(items, @"dataSource");
        if (dataSource) {
            dumpedDataSource = YES;
            TLDiag(@"preload.dataSource class=%@",
                   NSStringFromClass(object_getClass(dataSource)));
        }
    }

    // Do not call MPCMediaRemoteController.playQueueIdentifiersForRange:.
    // It crashes Music on some queues (observed with 世界の秘密) even when the
    // call is deferred. The tracklist items are windowed, so there is no
    // reliable in-process way to enumerate the next songs for now.

    NSMutableArray *upcoming = [NSMutableArray arrayWithArray:
        TLUpcomingItemsFromCollection(items, playingIndexPath, 3)];
    if (upcoming.count == 0) {
        id displayItems = TLGetter(tracklist, @"displayItems");
        [upcoming addObjectsFromArray:
            TLUpcomingItemsFromCollection(displayItems, playingIndexPath, 3)];
    }
    if (upcoming.count == 0) {
        TLDiag(@"preload.upcoming empty");
        return;
    }
    for (id item in upcoming) {
        id generic = TLGetter(item, @"metadataObject");
        id song = TLGetter(generic, @"song");
        if (!song) {
            song = TLGetter(generic, @"anyObject");
        }
        if (!song) {
            TLDiag(@"preload.upcoming item no-song class=%@",
                   NSStringFromClass(object_getClass(item)));
            continue;
        }
        NSString *title = TLGetter(song, @"title");
        NSString *artist = TLArtistName(TLGetter(song, @"artist"));
        double duration = TLResolveSongDuration(
            TLGetterDouble(song, @"duration"));
        if (title.length == 0 || duration <= 0) {
            continue;
        }
        [TLTranslator prefetchForArtist:artist title:title duration:duration];
        TLDiag(@"preload.upcoming title=«%@» artist=«%@» dur=%.1f",
               TLClipString(title, 40), TLClipString(artist, 40), duration);
    }
}

/// Safe fallback for "preload upcoming": prefetch the next tracks of the
/// current song's album. Reading the playback queue in-process requires a
/// private call that crashes Music on some queues, so playlists are not
/// covered; album playback still gets a head start.
static void TLPreloadAlbumNeighbors(id song) {
    if (!song || !TLPreferenceBool(TLKeyPreloadUpcoming, NO)) {
        return;
    }
    NSString *title = TLGetter(song, @"title");
    NSString *artist = TLArtistName(TLGetter(song, @"artist"));
    static NSString *lastKey = nil;
    NSString *key = [NSString stringWithFormat:@"%@|%@", title ?: @"", artist ?: @""];
    if ([key isEqualToString:lastKey ?: @""]) {
        return;
    }
    lastKey = key;

    id album = TLGetter(song, @"album");
    if (!album) {
        TLDiag(@"preload.album none title=«%@»", TLClipString(title, 30));
        return;
    }
    id tracks = TLGetter(album, @"tracks");
    NSArray *songs = nil;
    if ([tracks isKindOfClass:[NSArray class]]) {
        songs = tracks;
    } else if (tracks) {
        id all = TLGetter(tracks, @"allItems");
        if ([all isKindOfClass:[NSArray class]]) {
            songs = all;
        }
    }
    TLDiag(@"preload.album title=«%@» tracks=%@ count=%lu",
           TLClipString(title, 30),
           tracks ? NSStringFromClass(object_getClass(tracks)) : @"nil",
           (unsigned long)songs.count);
    if (songs.count == 0) {
        return;
    }

    NSUInteger index = NSNotFound;
    for (NSUInteger i = 0; i < songs.count; i++) {
        NSString *candidate = TLGetter(songs[i], @"title");
        if (candidate.length > 0 && [candidate isEqualToString:title]) {
            index = i;
            break;
        }
    }
    if (index == NSNotFound) {
        return;
    }
    NSUInteger end = MIN(index + 4, songs.count);
    for (NSUInteger i = index + 1; i < end; i++) {
        id next = songs[i];
        NSString *nextTitle = TLGetter(next, @"title");
        NSString *nextArtist = TLArtistName(TLGetter(next, @"artist"));
        double nextDuration = TLResolveSongDuration(
            TLGetterDouble(next, @"duration"));
        if (nextTitle.length == 0 || nextDuration <= 0) {
            continue;
        }
        [TLTranslator prefetchForArtist:nextArtist title:nextTitle duration:nextDuration];
        TLDiag(@"preload.album next title=«%@» artist=«%@» dur=%.1f",
               TLClipString(nextTitle, 40), TLClipString(nextArtist, 40),
               nextDuration);
    }
}

static void TLLogNowPlayingLyrics(id self, NSString *source) {
    @try {
        id lyrics = TLReadObjectIvar(self, "lyrics");
        id response = TLReadObjectIvar(self, "response");
        id song = TLReadObjectIvar(self, "song");
        if (song) {
            NSString *songTitle = TLGetter(song, @"title");
            id artistValue = TLGetter(song, @"artist");
            NSString *songArtist = [artistValue isKindOfClass:[NSString class]]
                ? artistValue : TLGetter(artistValue, @"name");
            TLSanitizeAMLyricsArtistAndTitle(&songArtist, &songTitle);
            double songDuration = TLResolveSongDuration(
                TLGetterDouble(song, @"duration"));
            TLPrimeNowPlayingMetadata(songArtist, songTitle, songDuration,
                                      @"MPModelSong");
            NSString *appleMusicID = TLAppleMusicIDFromSong(song);
            if (appleMusicID.length == 0) {
                appleMusicID = TLAppleMusicIDFromNowPlayingInfo(
                    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo);
            }
            NSString *album = TLAlbumTitleFromSong(song);
            long long track = TLGetterInteger(song, @"trackNumber");
            NSNumber *trackNumber = track > 0 ? @(track) : nil;
            TLPrimeNowPlayingIdentity(appleMusicID, album, trackNumber);
            TLSubmitAlbumIdentity(song, songArtist, songTitle, songDuration);
            TLMatchTrace(@"apple id=%@ title=«%@» artist=«%@» album=«%@» track=%@ dur=%.3f source=%@",
                         appleMusicID ?: @"?", songTitle ?: @"",
                         songArtist ?: @"", album ?: @"",
                         trackNumber ?: @"?", songDuration, source);
            TLPreloadAlbumNeighbors(song);
        }
        TLDiag(@"now-playing-lyrics source=%@ lyrics=%@ response=%@ song=%@",
               source,
               lyrics ? NSStringFromClass([lyrics class]) : @"nil",
               response ? NSStringFromClass([response class]) : @"nil",
               song ? NSStringFromClass([song class]) : @"nil");
        if (response) {
            TLPreloadUpcomingFromResponse(response);
        }
        if (lyrics) {
            TLLogLyricsModel(lyrics, [source stringByAppendingString:@"-lyrics"]);
        }
        if (response) {
            id responseLyrics = TLSafeValueForKey(response, @"lyrics");
            if (responseLyrics) {
                TLLogLyricsModel(responseLyrics,
                                 [source stringByAppendingString:@"-response"]);
            }
        }
    } @catch (NSException *exception) {
        TLDiag(@"now-playing-lyrics source=%@ error=%@", source, exception.reason);
    }
}

static IMP TLOrigNowPlayingLyricsDidLoad = NULL;
static void TLNowPlayingLyricsDidLoad(id self, SEL _cmd) {
    if (TLOrigNowPlayingLyricsDidLoad) {
        ((void (*)(id, SEL))TLOrigNowPlayingLyricsDidLoad)(self, _cmd);
    }
    TLLogNowPlayingLyrics(self, @"viewDidLoad");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLLogNowPlayingLyrics(self, @"viewDidLoad-delayed");
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"now-playing-viewDidLoad");
    });
}

static IMP TLOrigNowPlayingLyricsDidAppear = NULL;
static void TLNowPlayingLyricsDidAppear(id self, SEL _cmd, BOOL animated) {
    if (TLOrigNowPlayingLyricsDidAppear) {
        ((void (*)(id, SEL, BOOL))TLOrigNowPlayingLyricsDidAppear)(self, _cmd, animated);
    }
    TLLogNowPlayingLyrics(self, @"viewDidAppear");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLLogNowPlayingLyrics(self, @"viewDidAppear-delayed");
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"now-playing-viewDidAppear");
    });
}

static IMP TLOrigNowPlayingLyricsDidLayout = NULL;
static void TLNowPlayingLyricsDidLayout(id self, SEL _cmd) {
    if (TLOrigNowPlayingLyricsDidLayout) {
        ((void (*)(id, SEL))TLOrigNowPlayingLyricsDidLayout)(self, _cmd);
    }
    static CFTimeInterval lastLog = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (now - lastLog < 1.0) {
        return;
    }
    lastLog = now;
    TLLogNowPlayingLyrics(self, @"viewDidLayoutSubviews");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        TLDumpTextTreeFromRoot([(UIViewController *)self view],
                               @"now-playing-layout");
    });
}

static IMP TLOrigNowPlayingLyricsSetResponse = NULL;
static void TLNowPlayingLyricsSetResponse(id self, SEL _cmd, id response) {
    TLDiag(@"now-playing-lyrics setResponse class=%@",
           response ? NSStringFromClass([response class]) : @"nil");
    if (TLOrigNowPlayingLyricsSetResponse) {
        ((void (*)(id, SEL, id))TLOrigNowPlayingLyricsSetResponse)(self, _cmd, response);
    }
    TLLogNowPlayingLyrics(self, @"setResponse");
}

// The visible lyric text for the MusicCoreUI path is a UILabel inside a
// MusicTextContentView (owned by SyncedLyricsLineView). Log every setter that
// targets such a label so we can decide where to append the translation.

static BOOL TLViewIsLyricsLabel(UILabel *label) {
    UIView *view = label.superview;
    int depth = 0;
    while (view && depth < 8) {
        NSString *name = NSStringFromClass([view class]);
        if ([name containsString:@"MusicTextContentView"] ||
            [name containsString:@"SyncedLyricsLineView"]) {
            return YES;
        }
        view = view.superview;
        depth++;
    }
    return NO;
}

static void TLLogLabelStyleCapture(UILabel *label, NSString *op,
                                     NSString *plainText,
                                     NSAttributedString *attrText) {
    if (!TLDebugLoggingCached() || !TLViewIsLyricsLabel(label)) {
        return;
    }
    NSString *superName = label.superview ? NSStringFromClass([label.superview class]) : @"-";
    NSString *fontDesc = TLFormatFontForDiag(label.font);
    NSString *contentStr = attrText ? (attrText.string ?: @"") : (plainText ?: @"");
    NSString *runs = attrText ? TLFormatAttributedRunsForDiag(attrText, 8) : @"";
    NSString *dedupKey = [NSString stringWithFormat:@"%@:%@:%@:%lu:%lu",
                          op, superName, fontDesc,
                          (unsigned long)contentStr.hash,
                          (unsigned long)runs.hash];
    NSLock *lock = TLStyleCaptureLock();
    [lock lock];
    if (TLStyleCaptureLabelCount >= 40 ||
        [TLStyleCaptureLabelKeys() containsObject:dedupKey]) {
        [lock unlock];
        return;
    }
    [TLStyleCaptureLabelKeys() addObject:dedupKey];
    TLStyleCaptureLabelCount++;
    unsigned long sampleIdx = TLStyleCaptureLabelCount;
    [lock unlock];

    if (attrText) {
        TLDiag(@"diag.style.label#%lu op=%@ super=%@ font=%@ alpha=%.2f lines=%ld runs=[%@]",
               sampleIdx, op, superName, fontDesc, label.alpha, (long)label.numberOfLines, runs);
    } else {
        TLDiag(@"diag.style.label#%lu op=%@ super=%@ font=%@ color=%@ alpha=%.2f lines=%ld text=«%@»",
               sampleIdx, op, superName, fontDesc, TLFormatColorForDiag(label.textColor),
               label.alpha, (long)label.numberOfLines, TLEscapeSingleLineForDiag(contentStr, 80));
    }
}

static IMP TLOrigLabelSetText = NULL;
static void TLLabelSetText(UILabel *self, SEL _cmd, NSString *text) {
    if (!TLDiagMinimal && TLViewIsLyricsLabel(self)) {
        TLDiag(@"label-text setText len=%lu lines=%ld «%@»",
               (unsigned long)text.length, (long)self.numberOfLines,
               TLClipString(text, 80));
    }
    if (TLOrigLabelSetText) {
        ((void (*)(id, SEL, NSString *))TLOrigLabelSetText)(self, _cmd, text);
    }
    TLLogLabelStyleCapture(self, @"setText", text, nil);
}

static IMP TLOrigLabelSetAttributedText = NULL;
static void TLLabelSetAttributedText(UILabel *self, SEL _cmd,
                                     NSAttributedString *text) {
    if (!TLDiagMinimal && TLViewIsLyricsLabel(self)) {
        TLDiag(@"label-text setAttributedText len=%lu lines=%ld «%@»",
               (unsigned long)text.length, (long)self.numberOfLines,
               TLClipString(text.string, 80));
    }
    if (TLOrigLabelSetAttributedText) {
        ((void (*)(id, SEL, NSAttributedString *))TLOrigLabelSetAttributedText)(
            self, _cmd, text);
    }
    TLLogLabelStyleCapture(self, @"setAttr", nil, text);
}

/// Credit/metadata lines such as "创作者：Night to Lie" are appended to the
/// lyrics view but are not lyrics; never add a translation to them.
static BOOL TLTextIsCreditLine(NSString *text) {
    if (text.length == 0) {
        return NO;
    }
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    static NSArray<NSString *> *prefixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[
            @"创作者", @"作词", @"作詞", @"作曲", @"编曲", @"編曲", @"制作", @"製作",
            @"词：", @"詞：", @"曲：",
            @"Written by", @"Songwriter", @"Composer", @"Lyricist",
            @"Produced by", @"Lyrics by", @"Music by",
            @"작사", @"작곡", @"편곡",
        ];
    });
    for (NSString *prefix in prefixes) {
        if ([trimmed hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

static BOOL TLWriteObjectIvarStrong(id object, const char *name, id value) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) {
        return NO;
    }
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type || type[0] != '@') {
        return NO;
    }
    object_setIvarWithStrongDefault(object, ivar, value);
    return YES;
}

/// Builds the label's text with a translation line appended. Returns nil when
/// the label is empty, the translation is missing, or the label already ends
/// with that translation.
static NSAttributedString *TLTranslatedLabelText(UILabel *label, NSString *translation) {
    if (!label || translation.length == 0) {
        return nil;
    }
    NSAttributedString *base = label.attributedText;
    if (![base isKindOfClass:[NSAttributedString class]] || base.length == 0) {
        if (label.text.length == 0) {
            return nil;
        }
        NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
        paragraph.alignment = label.textAlignment;
        NSDictionary *attrs = @{
            NSFontAttributeName: label.font ?: [UIFont systemFontOfSize:17],
            NSForegroundColorAttributeName: label.textColor ?: [UIColor labelColor],
            NSParagraphStyleAttributeName: paragraph,
        };
        base = [[NSAttributedString alloc] initWithString:label.text attributes:attrs];
    }
    NSString *suffix = [@"\n" stringByAppendingString:translation];
    if ([base.string hasSuffix:suffix]) {
        return nil;
    }
    NSMutableAttributedString *mut = [base mutableCopy];
    NSDictionary *attrs = [base attributesAtIndex:(base.length - 1) effectiveRange:NULL];
    [mut appendAttributedString:[[NSAttributedString alloc] initWithString:suffix
                                                               attributes:attrs]];
    return mut;
}

static IMP TLOrigMusicTextSizeThatFits = NULL;
static CGSize TLMusicTextSizeThatFits(id self, SEL _cmd, CGSize size) {
    NSTimeInterval started = CACurrentMediaTime();
    NSTimeInterval lookupSeconds = 0;
    UILabel *label = TLReadObjectIvar(self, "label");
    UILabel *selected = TLReadObjectIvar(self, "selectedLabel");
    UILabel *source = [label isKindOfClass:[UILabel class]] ? label
        : ([selected isKindOfClass:[UILabel class]] ? selected : nil);

    NSString *text = source.text;
    if (TLTextIsCreditLine(text)) {
        static unsigned long creditSkipCount = 0;
        unsigned long skip = __sync_fetch_and_add(&creditSkipCount, 1) + 1;
        if (skip <= 3) {
            TLDiag(@"mtext-skip credit «%@»", TLClipString(text, 40));
        }
    } else if (text.length > 0) {
        NSDictionary *metadata = TLReadNowPlayingMetadata();
        NSString *artist = metadata[@"artist"];
        NSString *title = metadata[@"title"];
        double duration = [metadata[@"duration"] doubleValue];

        if (title.length == 0 && artist.length == 0) {
            // Wait for valid track identity rather than fetching with empty keys.
        } else {
            // Ignore anything already appended by an earlier measurement pass;
            // the translation lookup must use the original lyric line.
            NSString *lookupText = text;
            NSRange newline = [lookupText rangeOfString:@"\n"];
            if (newline.location != NSNotFound) {
                lookupText = [lookupText substringToIndex:newline.location];
            }

            NSString *translation = [TLTranslator translationForOriginalLine:lookupText
                                                                      artist:artist
                                                                       title:title
                                                                    duration:duration];
            lookupSeconds = CACurrentMediaTime() - started;
            if (translation.length > 0) {
                NSAttributedString *translated = TLTranslatedLabelText(source, translation);
                if (translated) {
                    if ([label isKindOfClass:[UILabel class]]) {
                        label.numberOfLines = 0;
                        label.attributedText = translated;
                    }
                    if ([selected isKindOfClass:[UILabel class]]) {
                        selected.numberOfLines = 0;
                        selected.attributedText = translated;
                    }
                    TLWriteObjectIvarStrong(self, "attributedText", translated);
                    static unsigned long injectCount = 0;
                    unsigned long inject = __sync_fetch_and_add(&injectCount, 1) + 1;
                    if (inject <= 10) {
                        TLDiag(@"mtext-inject len=%lu source=%@",
                               (unsigned long)translated.length,
                               NSStringFromClass([source class]));
                    }
                }
            } else {
                // sizeThatFits: runs for every visible line on every layout pass;
                // deduplicate by stable song identity (appleMusicID or normalized
                // artist+title) so lyric-line updates never re-trigger upstream fetches.
                static NSTimeInterval lastPrefetch = 0;
                static NSString *lastPrefetchSongKey = nil;
                NSTimeInterval now = CACurrentMediaTime();
                NSString *appleMusicID = [metadata[@"appleMusicID"] isKindOfClass:[NSString class]]
                    ? metadata[@"appleMusicID"] : @"";
                NSString *songKey = appleMusicID.length > 0
                    ? [@"id:" stringByAppendingString:appleMusicID]
                    : ([TLSongCacheManager songIdentityKeyForArtist:artist title:title] ?: (title ?: @""));
                BOOL sameSong = songKey.length > 0 && [lastPrefetchSongKey isEqualToString:songKey];
                if (!sameSong || now - lastPrefetch > 15.0) {
                    lastPrefetch = now;
                    lastPrefetchSongKey = [songKey copy];
                    [TLTranslator prefetchForArtist:artist
                                              title:title
                                              album:metadata[@"album"]
                                       appleMusicID:appleMusicID.length > 0 ? appleMusicID : nil
                                           duration:duration
                                         completion:nil];
                }
                static unsigned long missCount = 0;
                unsigned long miss = __sync_fetch_and_add(&missCount, 1) + 1;
                if (miss <= 6) {
                    TLDiag(@"mtext-miss «%@» title=«%@» artist=«%@» dur=%.1f",
                           TLClipString(lookupText, 40), TLClipString(title, 40),
                           TLClipString(artist, 40), duration);
                }
            }
        }
    }

    CGSize result = TLOrigMusicTextSizeThatFits
        ? ((CGSize (*)(id, SEL, CGSize))TLOrigMusicTextSizeThatFits)(self, _cmd, size)
        : size;
    static unsigned long diagCount = 0;
    unsigned long call = __sync_fetch_and_add(&diagCount, 1) + 1;
    if (call <= 12) {
        CGSize labelSize = source ? [source sizeThatFits:size] : CGSizeZero;
        TLDiag(@"mtext-size#%lu out=%.1fx%.1f labelH=%.1f text=«%@»",
               call, result.width, result.height, labelSize.height,
               TLClipString(source.text, 40));
    }

    static double totalLookupSeconds = 0;
    static double totalSeconds = 0;
    static unsigned long perfCalls = 0;
    totalLookupSeconds += lookupSeconds;
    totalSeconds += CACurrentMediaTime() - started;
    perfCalls++;
    if (perfCalls % 100 == 0) {
        TLDiag(@"mtext-perf calls=%lu avgLookup=%.3fms avgTotal=%.3fms",
               perfCalls, totalLookupSeconds / perfCalls * 1000.0,
               totalSeconds / perfCalls * 1000.0);
    }
    return result;
}

static void TLInstallStaticLyricsHooks(void) {
    static BOOL installed = NO;
    if (installed) {
        return;
    }
    Class lyricsClass = NSClassFromString(@"MPModelLyrics");
    if (!lyricsClass) {
        TLDiag(@"static-hooks lyrics-class=missing");
        return;
    }
    installed = YES;
    if ([lyricsClass instancesRespondToSelector:@selector(setText:)]) {
        MSHookMessageEx(lyricsClass, @selector(setText:),
                        (IMP)TLLyricsSetText, (IMP *)&TLOrigLyricsSetText);
        TLDiag(@"static-hooks setText=YES");
    } else {
        TLDiag(@"static-hooks setText=NO");
    }

    MSHookMessageEx([UILabel class], @selector(setText:),
                    (IMP)TLLabelSetText, (IMP *)&TLOrigLabelSetText);
    MSHookMessageEx([UILabel class], @selector(setAttributedText:),
                    (IMP)TLLabelSetAttributedText,
                    (IMP *)&TLOrigLabelSetAttributedText);
    TLDiag(@"static-hooks labels=YES");

    Class textContent = NSClassFromString(@"MusicTextContentView")
        ?: NSClassFromString(@"MusicCoreUI.MusicTextContentView");
    if (textContent) {
        MSHookMessageEx(textContent, @selector(sizeThatFits:),
                        (IMP)TLMusicTextSizeThatFits,
                        (IMP *)&TLOrigMusicTextSizeThatFits);
        TLDiag(@"static-hooks mtext=YES");
    } else {
        TLDiag(@"static-hooks mtext=missing");
    }

    Class staticVC = NSClassFromString(@"MusicApplication.StaticLyricsViewController");
    if (staticVC) {
        MSHookMessageEx(staticVC, @selector(viewDidLoad),
                        (IMP)TLStaticLyricsViewDidLoad,
                        (IMP *)&TLOrigStaticLyricsViewDidLoad);
        MSHookMessageEx(staticVC, @selector(viewDidAppear:),
                        (IMP)TLStaticLyricsViewDidAppear,
                        (IMP *)&TLOrigStaticLyricsViewDidAppear);
        TLDiag(@"static-hooks vc=YES");
    } else {
        TLDiag(@"static-hooks vc=missing");
    }

    Class contentVC = NSClassFromString(@"MusicApplication.StaticLyricsContentViewController");
    if (contentVC) {
        MSHookMessageEx(contentVC, @selector(viewDidLoad),
                        (IMP)TLStaticContentDidLoad,
                        (IMP *)&TLOrigStaticContentDidLoad);
        MSHookMessageEx(contentVC, @selector(viewLayoutMarginsDidChange),
                        (IMP)TLStaticContentMargins,
                        (IMP *)&TLOrigStaticContentMargins);
        TLDiag(@"static-hooks content=YES");
    } else {
        TLDiag(@"static-hooks content=missing");
    }

    Class nowPlaying = NSClassFromString(@"MusicNowPlayingLyricsViewController");
    if (nowPlaying) {
        MSHookMessageEx(nowPlaying, @selector(viewDidLoad),
                        (IMP)TLNowPlayingLyricsDidLoad,
                        (IMP *)&TLOrigNowPlayingLyricsDidLoad);
        MSHookMessageEx(nowPlaying, @selector(viewDidAppear:),
                        (IMP)TLNowPlayingLyricsDidAppear,
                        (IMP *)&TLOrigNowPlayingLyricsDidAppear);
        MSHookMessageEx(nowPlaying, @selector(viewDidLayoutSubviews),
                        (IMP)TLNowPlayingLyricsDidLayout,
                        (IMP *)&TLOrigNowPlayingLyricsDidLayout);
        MSHookMessageEx(nowPlaying, @selector(setResponse:),
                        (IMP)TLNowPlayingLyricsSetResponse,
                        (IMP *)&TLOrigNowPlayingLyricsSetResponse);
        TLDiag(@"static-hooks now-playing=YES");
    } else {
        TLDiag(@"static-hooks now-playing=missing");
    }
}

%ctor {
    TLLoadMediaRemote();

    // Diagnostic only: observe the final background string without changing it.
    TLInstallFramesetterHook();
    TLInstallStaticLyricsHooks();
    TLInstallQueuePrefetchHooks();
    TLInstallParserDiagnosticHooks();

    // Remove stale dumps from a previous Music session so the Settings panel
    // never shows logs that were not produced by this process.
    for (NSString *path in TLLogCandidatePaths()) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    }
    TLClearHostPrefsSnapshot();

    if (TLLoggingEnabled()) {
        // Load marker: lets the Settings panel distinguish "tweak never loaded"
        // from "loaded, but setTTML: has not been called yet".
        NSString *loadMarker = [NSString stringWithFormat:
            @"# TransLyric Enhanced debug log\n# seq: %.3f\n# loaded: %@\n# last_hook: (none)\n# entries: 0\n\n[TransLyricEnhanced] tweak loaded; waiting for MPModelLyrics setTTML:",
            [[NSDate date] timeIntervalSince1970], [NSDate date]];
        TLWriteSnapshotToHostPrefs(loadMarker);
        TLAppendPreloadLog([NSString stringWithFormat:
            @"diag.startup version=%@ build=%@ pid=%d amLyrics=%d",
            TLModuleVersion, TLModuleBuildTimestamp(), (int)getpid(),
            TLIsAMLyricsLoaded() ? 1 : 0]);
    }

    TLDumpLyricClasses();

    TLInstallViewLayerHooks();

    CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(center, NULL, TLDumpCallback,
                                    (__bridge CFStringRef)TLDumpNotification,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, NULL, TLDumpCallback,
                                    (__bridge CFStringRef)TLMatchDiagnosticsNotification,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, NULL, TLClearCallback,
                                    (__bridge CFStringRef)TLClearNotification,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, NULL, TLCacheClearCallback,
                                    (__bridge CFStringRef)TLTranslationCacheClearNotification,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, NULL, TLTrackCacheUpdatedCallback,
                                    (__bridge CFStringRef)TLTrackCacheUpdatedNotification,
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

    TLDiag(@"translation cache=%@", TLTranslationCacheDirectory());
    NSLog(@"[TransLyricEnhanced] %@ loaded", TLModuleVersion);
}
