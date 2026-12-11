#import "TLConstants.h"

#import <roothide.h>

NSString * const TLPrefDomain = @"com.goddancing.translyricpref";
NSString * const TLModuleVersion = @"1.0.4";

NSString *TLModuleBuildTimestamp(void) {
    return [NSString stringWithFormat:@"%s %s", __DATE__, __TIME__];
}

NSString * const TLKeyEnabled = @"EnabledTweak";
NSString * const TLKeyDebugLogging = @"DebugLogging";
NSString * const TLKeySkipChinese = @"SkipChinese";
NSString * const TLKeyForceUnmute = @"EnabledRecord";
NSString * const TLKeyInjectionMode = @"InjectionMode";
NSString * const TLKeyInjectionStrategy = @"InjectionStrategy";
NSString * const TLKeyTranslationStyle = @"TranslationStyle";
NSString * const TLKeyTranslationType = @"TranslationType";
NSString * const TLKeyBackgroundStyle = @"BackgroundStyle";
NSString * const TLKeyLineTranslationStyle = @"LineTranslationStyle";
NSString * const TLKeyNativeInjection = @"NativeInjection";
NSString * const TLKeyNativeMode = @"NativeMode";
NSString * const TLKeyViewLayerTranslation = @"ViewLayerTranslation";
NSString * const TLKeyTranslationSource = @"TranslationSource";
NSString * const TLKeyFastTranslationSearch = @"FastTranslationSearch";
NSString * const TLKeyTTMLSource = @"TTMLSource";
NSString * const TLKeyPreloadUpcoming = @"PreloadUpcoming";
NSString * const TLKeyPrefetchNextTrackLyrics = @"PrefetchNextTrackLyrics";
NSString * const TLKeyReplaceLowQualityLyrics = @"ReplaceLowQualityLyrics";

NSString * const TLModeObserve = @"observe";
NSString * const TLModeIdentity = @"identity";
NSString * const TLModePlaceholder = @"placeholder";

NSString * const TLStrategySameP = @"same-p";
NSString * const TLStrategyNewP = @"new-p";
NSString * const TLStrategyText = @"text";
NSString * const TLStrategyTranslations = @"translations";

NSString * const TLStylePlain = @"plain";
NSString * const TLStyleSmall = @"small";
NSString * const TLStyleGray = @"gray";
NSString * const TLStyleBackground = @"bg";

NSString * const TLLineStyleOff = @"off";
NSString * const TLLineStyleWordBGLine = @"word-bg-line";
NSString * const TLLineStyleWordBG = @"word-bg";

NSString * const TLTypeSubtitle = @"subtitle";
NSString * const TLTypeReplacement = @"replacement";
NSString * const TLTypeNone = @"none";

NSString * const TLNativeModeAppend = @"append";
NSString * const TLNativeModeBackground = @"background";

NSString * const TLPlaceholderText = @"【译】";

NSString * const TLDumpNotification = @"com.goddancing.translyric.dump";
NSString * const TLDumpDoneNotification = @"com.goddancing.translyric.dump.done";
NSString * const TLClearNotification = @"com.goddancing.translyric.clear";
NSString * const TLMatchDiagnosticsNotification = @"com.goddancing.translyric.match-diagnostics";
NSString * const TLTranslationCacheClearNotification = @"com.goddancing.translyric.cache.clear";
NSString * const TLTranslationCacheClearDoneNotification = @"com.goddancing.translyric.cache.clear.done";
NSString * const TLTrackCacheUpdatedNotification = @"com.goddancing.translyric.cache.updated";

NSArray<NSString *> *TLLogCandidatePaths(void) {
    static NSArray<NSString *> *paths;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        paths = @[
            @"/var/mobile/Library/Preferences/com.goddancing.translyric.log",
            @"/var/mobile/Library/Caches/com.goddancing.translyric.log",
            @"/var/mobile/tmp/com.goddancing.translyric.log",
        ];
    });
    return paths;
}

NSString * _Nullable TLFirstReadableLogPath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *best = nil;
    NSDate *bestDate = nil;
    for (NSString *path in TLLogCandidatePaths()) {
        if (![fm isReadableFileAtPath:path]) {
            continue;
        }
        NSDictionary *attributes = [fm attributesOfItemAtPath:path error:NULL];
        NSDate *modified = attributes[NSFileModificationDate];
        if (!best || (modified && [modified compare:bestDate] == NSOrderedDescending)) {
            best = path;
            bestDate = modified;
        }
    }
    return best;
}

NSString * _Nullable TLFirstWritableLogPath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in TLLogCandidatePaths()) {
        NSString *dir = [path stringByDeletingLastPathComponent];
        if ([fm isWritableFileAtPath:dir]) {
            return path;
        }
    }
    return nil;
}

BOOL TLClearLogFiles(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL removedAny = NO;
    for (NSString *path in TLLogCandidatePaths()) {
        if ([fm fileExistsAtPath:path] && [fm removeItemAtPath:path error:NULL]) {
            removedAny = YES;
        }
    }
    return removedAny;
}

// MARK: - Translation cache

/// roothide resolves /var/mobile/... to the hidden .jbroot-... prefix. The
/// tweak, the Settings panel and Filza all use that resolved path.
static NSString *TLRootedPath(NSString *path) {
    const char *rooted = jbroot(path.UTF8String);
    if (!rooted || rooted[0] == '\0') {
        return path;
    }
    return [NSString stringWithUTF8String:rooted] ?: path;
}

NSString *TLPreferencesPath(void) {
    static NSString *path;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        path = TLRootedPath(@"/var/mobile/Library/Preferences/com.goddancing.translyricpref.plist");
    });
    return path;
}

BOOL TLPreferenceBool(NSString *key, BOOL fallback) {
    if (key.length == 0) {
        return fallback;
    }
    NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    id value = [preferences isKindOfClass:[NSDictionary class]] ? preferences[key] : nil;
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : fallback;
}

static BOOL TLLoggingCachedValue = NO;
static NSTimeInterval TLLoggingCachedAt = 0;
static NSLock *TLLoggingCacheLock = nil;

static NSLock *TLLoggingLock(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLLoggingCacheLock = [[NSLock alloc] init];
    });
    return TLLoggingCacheLock;
}

void TLInvalidateLoggingEnabledCache(void) {
    NSLock *lock = TLLoggingLock();
    [lock lock];
    TLLoggingCachedAt = 0;
    [lock unlock];
}

BOOL TLLoggingEnabled(void) {
    NSLock *lock = TLLoggingLock();
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    [lock lock];
    if (TLLoggingCachedAt > 0 && now - TLLoggingCachedAt < 2.0) {
        BOOL cached = TLLoggingCachedValue;
        [lock unlock];
        return cached;
    }
    [lock unlock];

    BOOL enabled = TLPreferenceBool(TLKeyDebugLogging, NO);
    [lock lock];
    TLLoggingCachedValue = enabled;
    TLLoggingCachedAt = now;
    [lock unlock];
    return enabled;
}

// MARK: - Persistent preload log

static dispatch_queue_t TLPreloadLogQueue;

NSString *TLPreloadLogPath(void) {
    static NSString *path;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager *manager = [NSFileManager defaultManager];
        NSString *base = TLRootedPath(@"/var/mobile/Library/Caches/com.goddancing.translyric");
        if (![manager createDirectoryAtPath:base
               withIntermediateDirectories:YES
                                attributes:nil
                                     error:NULL]) {
            base = [NSTemporaryDirectory()
                stringByAppendingPathComponent:@"com.goddancing.translyric"];
            [manager createDirectoryAtPath:base
                   withIntermediateDirectories:YES
                                    attributes:nil
                                         error:NULL];
        }
        path = [base stringByAppendingPathComponent:@"preload.log"];
    });
    return path;
}

void TLAppendPreloadLog(NSString *message) {
    if (message.length == 0 || !TLLoggingEnabled()) {
        return;
    }
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        TLPreloadLogQueue = dispatch_queue_create(
            "com.goddancing.translyric.preloadlog", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(TLPreloadLogQueue, ^{
        NSString *path = TLPreloadLogPath();
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        NSString *line = [NSString stringWithFormat:@"[%@] %@\n",
                          [formatter stringFromDate:[NSDate date]], message];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        NSFileManager *manager = [NSFileManager defaultManager];
        if (![manager fileExistsAtPath:path]) {
            [manager createFileAtPath:path contents:data attributes:nil];
            return;
        }
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!handle) {
            return;
        }
        @try {
            [handle seekToEndOfFile];
            [handle writeData:data];
        } @catch (NSException *exception) {
        }
        [handle closeFile];

        NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
        unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
        if (size > 4ULL * 1024ULL * 1024ULL) {
            NSData *all = [NSData dataWithContentsOfFile:path];
            if (all.length > 2ULL * 1024ULL * 1024ULL) {
                NSData *tail = [all subdataWithRange:
                    NSMakeRange(all.length - 2ULL * 1024ULL * 1024ULL,
                                2ULL * 1024ULL * 1024ULL)];
                [tail writeToFile:path atomically:YES];
            }
        }
    });
}

void TLMatchTrace(NSString *format, ...) {
    if (format.length == 0 || !TLLoggingEnabled()) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[TransLyricEnhanced] match.trace %@", message);
    TLAppendPreloadLog([@"match.trace " stringByAppendingString:message]);
}

NSString * _Nullable TLReadPreloadLog(void) {
    return [NSString stringWithContentsOfFile:TLPreloadLogPath()
                                     encoding:NSUTF8StringEncoding
                                        error:NULL];
}

BOOL TLClearPreloadLog(void) {
    NSString *path = TLPreloadLogPath();
    NSFileManager *manager = [NSFileManager defaultManager];
    if (![manager fileExistsAtPath:path]) {
        return YES;
    }
    NSError *error = nil;
    BOOL removed = [manager removeItemAtPath:path error:&error];
    if (!removed) {
        NSLog(@"[TransLyricEnhanced] preload log clear failed: %@", error.localizedDescription);
    }
    return removed;
}

NSArray<NSString *> *TLTranslationCacheCandidateDirectories(void) {
    static NSArray<NSString *> *paths;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        NSArray<NSString *> *relativePaths = @[
            @"/var/mobile/Library/Caches/com.goddancing.translyric/translations",
            @"/var/mobile/tmp/com.goddancing.translyric/translations",
        ];
        // Prefer the roothide-resolved path. This is the directory the user
        // sees in Filza as .jbroot-*/var/mobile/Library/Caches/....
        for (NSString *relative in relativePaths) {
            NSString *rooted = TLRootedPath(relative);
            if (rooted.length > 0 && ![candidates containsObject:rooted]) {
                [candidates addObject:rooted];
            }
        }
        // Raw fallbacks for non-roothide layouts or a failed jbroot lookup.
        for (NSString *relative in relativePaths) {
            if (![candidates containsObject:relative]) {
                [candidates addObject:relative];
            }
        }
        NSString *temporary = [NSTemporaryDirectory()
            stringByAppendingPathComponent:@"com.goddancing.translyric/translations"];
        if (![candidates containsObject:temporary]) {
            [candidates addObject:temporary];
        }
        paths = candidates;
    });
    return paths;
}

NSString * _Nullable TLTranslationCacheDirectory(void) {
    static NSString *directory;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *candidate in TLTranslationCacheCandidateDirectories()) {
            BOOL isDirectory = NO;
            if ([fm fileExistsAtPath:candidate isDirectory:&isDirectory] && isDirectory) {
                directory = candidate;
                return;
            }
            if ([fm createDirectoryAtPath:candidate
               withIntermediateDirectories:YES
                                attributes:nil
                                     error:NULL]) {
                directory = candidate;
                return;
            }
        }
        directory = TLTranslationCacheCandidateDirectories().lastObject;
        [fm createDirectoryAtPath:directory
       withIntermediateDirectories:YES
                        attributes:nil
                             error:NULL];
    });
    return directory;
}

unsigned long long TLTranslationCacheSizeBytes(void) {
    NSString *directory = TLTranslationCacheDirectory();
    if (directory.length == 0) {
        return 0;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    unsigned long long total = 0;
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:directory];
    for (NSString *relative in enumerator) {
        NSString *path = [directory stringByAppendingPathComponent:relative];
        NSDictionary *attributes = [fm attributesOfItemAtPath:path error:NULL];
        if ([attributes[NSFileType] isEqualToString:NSFileTypeRegular]) {
            total += [attributes[NSFileSize] unsignedLongLongValue];
        }
    }
    return total;
}

NSUInteger TLTranslationCacheFileCount(void) {
    NSString *directory = TLTranslationCacheDirectory();
    if (directory.length == 0) {
        return 0;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSUInteger count = 0;
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:directory];
    for (NSString *relative in enumerator) {
        NSString *path = [directory stringByAppendingPathComponent:relative];
        NSDictionary *attributes = [fm attributesOfItemAtPath:path error:NULL];
        if ([attributes[NSFileType] isEqualToString:NSFileTypeRegular]) {
            count++;
        }
    }
    return count;
}

BOOL TLClearTranslationCache(void) {
    NSString *directory = TLTranslationCacheDirectory();
    if (directory.length == 0) {
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    BOOL removed = YES;
    if ([fm fileExistsAtPath:directory]) {
        removed = [fm removeItemAtPath:directory error:&error];
        if (!removed) {
            NSLog(@"[TransLyricEnhanced] cache clear failed path=%@ error=%@",
                  directory, error.localizedDescription);
        }
    }
    // Keep the path present so both processes can keep using it.
    [fm createDirectoryAtPath:directory
   withIntermediateDirectories:YES
                    attributes:nil
                         error:NULL];
    return removed;
}

NSString * const TLHostPrefsDomain = @"com.apple.Music";
NSString * const TLSnapshotPrefKey = @"TransLyricEnhancedDebugLogSnapshot";
NSString * const TLMatchDiagnosticsPrefKey = @"TransLyricEnhancedMatchDiagnostics";
NSString * const TLNowPlayingSnapshotPrefKey = @"TransLyricEnhancedNowPlayingSnapshot";

static double TLSequenceFromSnapshot(NSString *text) {
    if (text.length == 0) {
        return -1;
    }
    NSRange marker = [text rangeOfString:@"# seq: "];
    if (marker.location == NSNotFound) {
        return -1;
    }
    NSUInteger start = NSMaxRange(marker);
    NSRange lineEnd = [text rangeOfString:@"\n"
                                  options:0
                                    range:NSMakeRange(start, text.length - start)];
    NSUInteger end = lineEnd.location == NSNotFound ? text.length : lineEnd.location;
    NSString *value = [text substringWithRange:NSMakeRange(start, end - start)];
    return value.doubleValue;
}

static NSString *TLPrefsSnapshot(void) {
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)TLSnapshotPrefKey,
                                                        (__bridge CFStringRef)TLHostPrefsDomain);
    if (!value) {
        return nil;
    }
    if (CFGetTypeID(value) == CFStringGetTypeID()) {
        return (__bridge_transfer NSString *)value;
    }
    CFRelease(value);
    return nil;
}

NSString * _Nullable TLReadLatestSnapshot(void) {
    NSString *best = nil;
    double bestSequence = -1;

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in TLLogCandidatePaths()) {
        if (![fm isReadableFileAtPath:path]) {
            continue;
        }
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:NULL];
        double sequence = TLSequenceFromSnapshot(text);
        if (text.length > 0 && sequence > bestSequence) {
            best = text;
            bestSequence = sequence;
        }
    }

    NSString *prefsText = TLPrefsSnapshot();
    double prefsSequence = TLSequenceFromSnapshot(prefsText);
    if (prefsText.length > 0 && prefsSequence > bestSequence) {
        best = prefsText;
    }
    return best;
}

BOOL TLWriteSnapshotToHostPrefs(NSString *text) {
    if (text.length == 0) {
        return NO;
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)TLSnapshotPrefKey,
                             (__bridge CFStringRef)text,
                             (__bridge CFStringRef)TLHostPrefsDomain);
    return CFPreferencesAppSynchronize((__bridge CFStringRef)TLHostPrefsDomain);
}

void TLClearHostPrefsSnapshot(void) {
    CFPreferencesSetAppValue((__bridge CFStringRef)TLSnapshotPrefKey,
                             NULL,
                             (__bridge CFStringRef)TLHostPrefsDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)TLHostPrefsDomain);
}

BOOL TLWriteMatchDiagnosticsToHostPrefs(NSString *text) {
    if (text.length == 0) return NO;
    CFPreferencesSetAppValue((__bridge CFStringRef)TLMatchDiagnosticsPrefKey,
                             (__bridge CFStringRef)text,
                             (__bridge CFStringRef)TLHostPrefsDomain);
    return CFPreferencesAppSynchronize((__bridge CFStringRef)TLHostPrefsDomain);
}

NSString * _Nullable TLReadMatchDiagnosticsFromHostPrefs(void) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)TLMatchDiagnosticsPrefKey,
        (__bridge CFStringRef)TLHostPrefsDomain);
    if (!value) return nil;
    if (CFGetTypeID(value) == CFStringGetTypeID()) {
        return (__bridge_transfer NSString *)value;
    }
    CFRelease(value);
    return nil;
}

BOOL TLWriteNowPlayingSnapshotToHostPrefs(NSDictionary *snapshot) {
    if (![snapshot isKindOfClass:[NSDictionary class]] || snapshot.count == 0) {
        return NO;
    }
    NSMutableDictionary *safe = [NSMutableDictionary dictionaryWithCapacity:snapshot.count];
    for (id key in snapshot) {
        if (![key isKindOfClass:[NSString class]]) {
            continue;
        }
        id value = snapshot[key];
        if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]]) {
            safe[key] = value;
        }
    }
    if (safe.count == 0) {
        return NO;
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)TLNowPlayingSnapshotPrefKey,
                             (__bridge CFPropertyListRef)safe,
                             (__bridge CFStringRef)TLHostPrefsDomain);
    return CFPreferencesAppSynchronize((__bridge CFStringRef)TLHostPrefsDomain);
}

NSDictionary * _Nullable TLReadNowPlayingSnapshotFromHostPrefs(void) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(
        (__bridge CFStringRef)TLNowPlayingSnapshotPrefKey,
        (__bridge CFStringRef)TLHostPrefsDomain);
    if (!value) {
        return nil;
    }
    if (CFGetTypeID(value) == CFDictionaryGetTypeID()) {
        return (__bridge_transfer NSDictionary *)value;
    }
    CFRelease(value);
    return nil;
}
