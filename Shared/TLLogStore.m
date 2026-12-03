#import "TLLogStore.h"
#import "TLConstants.h"

#import <sys/stat.h>
#import <unistd.h>

static const NSUInteger kMaxEntries = 200;
static const NSUInteger kMaxTotalBytes = 256 * 1024;
static const NSUInteger kMaxBodyBytes = 64 * 1024;

@implementation TLLogStore {
    NSMutableArray<NSString *> *_entries;
    NSUInteger _totalBytes;
    NSLock *_lock;
    NSDateFormatter *_formatter;
}

+ (instancetype)shared {
    static TLLogStore *store;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        store = [[TLLogStore alloc] init];
    });
    return store;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _entries = [NSMutableArray array];
        _totalBytes = 0;
        _lock = [[NSLock alloc] init];
        _formatter = [[NSDateFormatter alloc] init];
        _formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
        _formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    }
    return self;
}

- (NSString *)timestamp {
    // NSDateFormatter is not thread-safe; callers hold _lock.
    return [_formatter stringFromDate:[NSDate date]];
}

- (void)appendEvent:(NSString *)event body:(nullable NSString *)body {
    if (event.length == 0 || !TLLoggingEnabled()) {
        return;
    }

    NSString *truncatedBody = body;
    if (truncatedBody.length > kMaxBodyBytes) {
        NSUInteger cut = kMaxBodyBytes;
        // Avoid splitting a surrogate pair.
        while (cut > 0) {
            unichar c = [truncatedBody characterAtIndex:cut - 1];
            if (c >= 0xD800 && c <= 0xDBFF) {
                cut--;
            } else {
                break;
            }
        }
        truncatedBody = [truncatedBody substringToIndex:cut];
        truncatedBody = [truncatedBody stringByAppendingFormat:
            @"\n…(truncated, %lu bytes total)", (unsigned long)[body lengthOfBytesUsingEncoding:NSUTF8StringEncoding]];
    }

    [_lock lock];
    NSString *entry;
    if (truncatedBody.length > 0) {
        entry = [NSString stringWithFormat:@"[%@] %@\n--- ttml begin (%lu bytes) ---\n%@\n--- ttml end ---",
                 [self timestamp], event,
                 (unsigned long)[body lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                 truncatedBody];
    } else {
        entry = [NSString stringWithFormat:@"[%@] %@", [self timestamp], event];
    }

    [_entries addObject:entry];
    _totalBytes += [entry lengthOfBytesUsingEncoding:NSUTF8StringEncoding];

    while (_entries.count > kMaxEntries) {
        _totalBytes -= [_entries.firstObject lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        [_entries removeObjectAtIndex:0];
    }
    while (_totalBytes > kMaxTotalBytes && _entries.count > 1) {
        _totalBytes -= [_entries.firstObject lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        [_entries removeObjectAtIndex:0];
    }
    [_lock unlock];
}

- (void)clear {
    [_lock lock];
    [_entries removeAllObjects];
    _totalBytes = 0;
    self.lastHookSummary = nil;
    [_lock unlock];
}

- (NSString *)snapshot {
    [_lock lock];
    NSArray<NSString *> *copy = [_entries copy];
    NSString *summary = self.lastHookSummary;
    [_lock unlock];

    NSMutableString *out = [NSMutableString string];
    [out appendString:@"# TransLyric Enhanced debug log\n"];
    [out appendFormat:@"# generated: %@\n", [[NSDate date] description]];
    [out appendFormat:@"# seq: %.3f\n", [[NSDate date] timeIntervalSince1970]];
    [out appendFormat:@"# pid: %d\n", (int)getpid()];
    [out appendFormat:@"# last_hook: %@\n", summary ?: @"(none)"];
    [out appendFormat:@"# entries: %lu\n\n", (unsigned long)copy.count];
    [out appendString:[copy componentsJoinedByString:@"\n\n"]];
    return out;
}

- (NSString *)writeSnapshotToFileWithError:(NSError **)error {
    NSString *text = [self snapshot];

    // Mirror into the host app's preference domain first: cfprefsd brokers
    // this across the app sandbox, so the Settings panel can read it even
    // when the Music app cannot write the shared log file.
    NSString *prefsText = text.length > (128 * 1024)
        ? [text substringToIndex:(128 * 1024)]
        : text;
    BOOL prefsOK = TLWriteSnapshotToHostPrefs(prefsText);

    NSString *path = TLFirstWritableLogPath();
    if (path) {
        NSError *writeError = nil;
        BOOL ok = [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&writeError];
        if (ok) {
            chmod(path.fileSystemRepresentation, 0644);
            return path;
        }
        if (error) {
            *error = writeError;
        }
    }

    if (prefsOK) {
        return @"cfprefs:com.apple.Music";
    }

    if (error && !*error) {
        *error = [NSError errorWithDomain:@"TransLyricEnhanced" code:1
                                 userInfo:@{NSLocalizedDescriptionKey: @"no writable log path or cfprefs channel"}];
    }
    return nil;
}

@end
