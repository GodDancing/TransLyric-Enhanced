#import "lycRootListController.h"
#import "TLSourceListController.h"
#import "TLAppleCredentialsController.h"
#import "TLQQCredentialsController.h"
#import "TLCacheSongsController.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <Preferences/PSSpecifier.h>

#import <unistd.h>

#import "../Shared/TLConstants.h"
#import "../Shared/TLSongCacheManager.h"

static PSSpecifier *TLFindSpecifier(NSArray<PSSpecifier *> *specifiers, NSString *identifier) {
    for (PSSpecifier *specifier in specifiers) {
        if ([[specifier identifier] isEqualToString:identifier]) {
            return specifier;
        }
        NSArray<PSSpecifier *> *children = [specifier propertyForKey:@"specifiers"];
        if (children.count > 0) {
            PSSpecifier *found = TLFindSpecifier(children, identifier);
            if (found) {
                return found;
            }
        }
    }
    return nil;
}

static NSString *TLFormatByteCount(unsigned long long bytes) {
    if (bytes < 1024) {
        return [NSString stringWithFormat:@"%llu B", bytes];
    }
    double kilobytes = (double)bytes / 1024.0;
    if (kilobytes < 1024.0) {
        return [NSString stringWithFormat:@"%.1f KB", kilobytes];
    }
    double megabytes = kilobytes / 1024.0;
    if (megabytes < 1024.0) {
        return [NSString stringWithFormat:@"%.1f MB", megabytes];
    }
    return [NSString stringWithFormat:@"%.2f GB", megabytes / 1024.0];
}

@implementation lycRootListController

+ (void)writePreferenceUpdates:(NSDictionary<NSString *, id> *)updates {
    if (updates.count == 0) {
        return;
    }
    NSString *path = TLPreferencesPath();
    if (path.length == 0) {
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent]
  withIntermediateDirectories:YES
                   attributes:nil
                        error:NULL];
    NSDictionary *existing = [NSDictionary dictionaryWithContentsOfFile:path];
    NSMutableDictionary *mutable = [existing isKindOfClass:[NSDictionary class]]
        ? [existing mutableCopy]
        : [NSMutableDictionary dictionary];
    [updates enumerateKeysAndObjectsUsingBlock:^(NSString *key, id obj, BOOL *stop) {
        if (key.length == 0) {
            return;
        }
        if ([obj isKindOfClass:[NSNull class]]) {
            [mutable removeObjectForKey:key];
        } else {
            mutable[key] = obj;
        }
    }];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:mutable
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (data && [data writeToFile:path options:NSDataWritingAtomic error:NULL]) {
        [fm setAttributes:@{NSFilePosixPermissions: @0644} ofItemAtPath:path error:NULL];
    }
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length > 0) {
        NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
        if ([prefs isKindOfClass:[NSDictionary class]] && prefs[key] != nil) {
            return prefs[key];
        }
    }
    id defaultValue = [specifier propertyForKey:@"default"];
    if (defaultValue != nil) {
        return defaultValue;
    }
    return [super readPreferenceValue:specifier];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [super setPreferenceValue:value specifier:specifier];
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length == 0) {
        return;
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)value,
                             (__bridge CFStringRef)TLPrefDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)TLPrefDomain);
    [[self class] writePreferenceUpdates:@{key: value ?: [NSNull null]}];
    if ([key isEqualToString:TLKeyDebugLogging]) {
        TLInvalidateLoggingEnabledCache();
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *specifier = [self specifierAtIndexPath:indexPath];
    NSString *identifier = [specifier identifier];
    if ([identifier isEqualToString:@"translationCacheCell"]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        TLCacheSongsController *cacheController = [[TLCacheSongsController alloc] init];
        __weak typeof(self) weakSelf = self;
        cacheController.onDismiss = ^{
            [weakSelf updateTranslationCacheCell];
        };
        UINavigationController *navigation = [[UINavigationController alloc]
            initWithRootViewController:cacheController];
        navigation.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:navigation animated:YES completion:nil];
        return;
    }
    if ([identifier isEqualToString:@"appleCredentialsCell"]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        UINavigationController *navigation = [[UINavigationController alloc]
            initWithRootViewController:[[TLAppleCredentialsController alloc] init]];
        navigation.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:navigation animated:YES completion:nil];
        return;
    }
    if ([identifier isEqualToString:@"qqCredentialsCell"]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        UINavigationController *navigation = [[UINavigationController alloc]
            initWithRootViewController:[[TLQQCredentialsController alloc] init]];
        navigation.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:navigation animated:YES completion:nil];
        return;
    }
    NSString *sourceKey = [identifier isEqualToString:@"ttmlSourceCell"] ? @"TTMLSource" :
        ([identifier isEqualToString:@"translationSourceCell"] ? @"TranslationSource" : nil);
    if (sourceKey) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        TLSourceListController *editor = [[TLSourceListController alloc] initWithSourceKey:sourceKey];
        UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:editor];
        navigation.modalPresentationStyle = UIModalPresentationFullScreen;
        [self presentViewController:navigation animated:YES completion:nil];
        return;
    }
    [super tableView:tableView didSelectRowAtIndexPath:indexPath];
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateTranslationCacheCell];
    [self updateBuildInfoCell];
}

- (void)updateBuildInfoCell {
    PSSpecifier *specifier = TLFindSpecifier([self specifiers], @"buildInfoGroup");
    if (!specifier) {
        return;
    }
    NSString *footer = [NSString stringWithFormat:@"TransLyric Enhanced · 版本 %@ · 构建 %@ · 维护者 GodDancing",
                        TLModuleVersion, TLModuleBuildTimestamp()];
    [specifier setProperty:footer forKey:@"footerText"];
    [self reloadSpecifier:specifier animated:NO];
}

// MARK: - Log file

- (NSString *)readLogFile {
    return TLReadLatestSnapshot();
}

// MARK: - Translation cache

- (void)updateTranslationCacheCell {
    PSSpecifier *specifier = TLFindSpecifier([self specifiers], @"translationCacheCell");
    if (!specifier) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger songCount = [TLSongCacheManager cachedSongCount];
        unsigned long long bytes = TLTranslationCacheSizeBytes();
        NSString *label = songCount > 0
            ? [NSString stringWithFormat:@"管理缓存歌曲（%lu 首 · %@）",
               (unsigned long)songCount, TLFormatByteCount(bytes)]
            : @"管理缓存歌曲（暂无缓存）";
        dispatch_async(dispatch_get_main_queue(), ^{
            PSSpecifier *target = TLFindSpecifier([weakSelf specifiers], @"translationCacheCell");
            if (!target) {
                return;
            }
            target.name = label;
            [target setProperty:label forKey:@"label"];
            if ([weakSelf isViewLoaded]) {
                [weakSelf reloadSpecifier:target animated:NO];
            }
        });
    });
}

// MARK: - Darwin bridge

- (void)postDarwinNotification:(NSString *)name {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)name,
                                         NULL, NULL, YES);
}

/// Asks the tweak in the Music process to dump its ring buffer, then polls
/// the shared file. `changed` reports whether this request produced a newer
/// snapshot; the latest existing snapshot is returned as a fallback.
- (void)requestDumpWithCompletion:(void (^)(NSString * _Nullable log, BOOL changed))completion {
    NSString *before = [self readLogFile];
    [self postDarwinNotification:TLDumpNotification];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *result = nil;
        BOOL changed = NO;
        for (int i = 0; i < 12; i++) {
            usleep(150 * 1000);
            NSString *now = [self readLogFile];
            if (now.length > 0 && ![now isEqualToString:before ?: @""]) {
                result = now;
                changed = YES;
                break;
            }
        }
        if (result.length == 0) {
            // The same song can produce an identical snapshot. Focused
            // diagnostics should still receive the latest available report.
            result = [self readLogFile];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(result, changed);
        });
    });
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                              style:UIAlertActionStyleDefault
                                            handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

// MARK: - Actions (must match Root.plist `action` values)

// PreferenceLoader dispatches button actions either with or without a
// specifier argument depending on the iOS version, so provide both selectors.
- (void)refreshLog { [self refreshLog:nil]; }
- (void)copyLog { [self copyLog:nil]; }
- (void)copyFirstPlayLog { [self copyFirstPlayLog:nil]; }
- (void)copyPlaybackDiagnostic { [self copyPlaybackDiagnostic:nil]; }
- (void)copyPreloadLog { [self copyPreloadLog:nil]; }
- (void)clearPreloadLog { [self clearPreloadLog:nil]; }
- (void)clearLog { [self clearLog:nil]; }
- (void)viewMatchDiagnostics { [self viewMatchDiagnostics:nil]; }

// Deprecated diagnostic actions (hidden in release UI; kept for diagnostic builds).
- (void)refreshLog:(PSSpecifier *)specifier {
    [self requestDumpWithCompletion:^(NSString *log, BOOL changed) {
        if (changed) {
            [self showAlertWithTitle:@"刷新日志"
                             message:[NSString stringWithFormat:@"已获取 %lu 字符（%lu 字节）",
                                      (unsigned long)log.length,
                                      (unsigned long)[log lengthOfBytesUsingEncoding:NSUTF8StringEncoding]]];
        } else {
            [self showAlertWithTitle:@"未连接"
                             message:@"没有收到新的日志。请依次确认：\n1. 安装后已彻底退出并重新打开 Music；\n2. 已经打开歌词页；\n3. 「启用」开关已打开。"];
        }
    }];
}

- (void)copyLog:(PSSpecifier *)specifier {
    [self requestDumpWithCompletion:^(NSString *log, BOOL changed) {
        if (!changed || log.length == 0) {
            [self showAlertWithTitle:@"未连接"
                             message:@"没有可复制的日志。请先彻底退出并重新打开 Music，打开歌词页，再回到这里复制。"];
            return;
        }
        [UIPasteboard generalPasteboard].string = log;
        [self showAlertWithTitle:@"已复制"
                         message:[NSString stringWithFormat:@"已复制 %lu 字节到剪贴板。",
                                  (unsigned long)[log lengthOfBytesUsingEncoding:NSUTF8StringEncoding]]];
    }];
}

/// First-play diagnostics only: keeps setTTML/firstplay/reserve lines so the
/// user can paste a short, focused log instead of the whole ring buffer.
- (void)copyFirstPlayLog:(PSSpecifier *)specifier {
    [self requestDumpWithCompletion:^(NSString *log, BOOL changed) {
        if (!changed || log.length == 0) {
            [self showAlertWithTitle:@"未连接"
                             message:@"没有收到日志。请先彻底退出并重新打开 Music，再播放一首未缓存的歌并打开歌词页。"];
            return;
        }
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        BOOL inQueueDump = NO;
        for (NSString *line in [log componentsSeparatedByString:@"\n"]) {
            // Every log entry starts with "[timestamp]"; continuation lines
            // of a multi-line dump do not. Keep the whole queue dump.
            if ([line hasPrefix:@"["]) {
                inQueueDump = NO;
            }
            if ([line containsString:@"queue-"]) {
                inQueueDump = YES;
                [lines addObject:line];
                continue;
            }
            if (inQueueDump) {
                [lines addObject:line];
                continue;
            }
            if ([line containsString:@"firstplay"] ||
                [line containsString:@"setTTML"] ||
                [line containsString:@"translate"] ||
                [line containsString:@"reserve-"] ||
                [line containsString:@"preload."] ||
                [line containsString:@"prefetch."] ||
                [line containsString:@"mtext"] ||
                [line containsString:@"label-text"] ||
                [line containsString:@"lyrics-model"] ||
                [line containsString:@"static-content"] ||
                [line containsString:@"now-playing-lyrics"]) {
                [lines addObject:line];
            }
        }
        NSString *filtered = [lines componentsJoinedByString:@"\n"];
        if (filtered.length == 0) {
            [self showAlertWithTitle:@"没有首次播放日志"
                             message:@"请先彻底退出并重新打开 Music，播放一首未缓存的歌并打开歌词页，再回来复制。"];
            return;
        }
        [UIPasteboard generalPasteboard].string = filtered;
        [self showAlertWithTitle:@"已复制首次播放日志"
                         message:[NSString stringWithFormat:@"%lu 行，%lu 字节。",
                                  (unsigned long)lines.count,
                                  (unsigned long)[filtered lengthOfBytesUsingEncoding:NSUTF8StringEncoding]]];
    }];
}

/// Focused one-tap report for a failed song. The normal ring-buffer snapshot
/// and the persistent resolver/provider log use different files, so include
/// both and keep only events that explain the playback path.
- (void)copyPlaybackDiagnostic:(PSSpecifier *)specifier {
    [self requestDumpWithCompletion:^(NSString *log, BOOL changed) {
        NSString *preload = TLReadPreloadLog();
        if (log.length == 0 && preload.length == 0) {
            [self showAlertWithTitle:@"未连接"
                             message:@"没有收到诊断日志。请先播放失败的歌曲并打开歌词页，再回到这里复制。"];
            return;
        }

        NSArray<NSString *> *needles = @[
            @"setTTML", @"firstplay", @"prefetch.", @"ttmlbuilder",
            @"apple.official", @"apple official",
            @"builder quality", @"builder fetch ", @"builder identity.",
            @"builder identity.bridge", @"builder accept", @"builder album.",
            @"builder qq lyric", @"builder qq search", @"builder qq candidate",
            @"builder qq content", @"builder qq parse",
            @"builder qq hit", @"builder fetch provider=", @"builder skip reason=",
            @"builder build provider=", @"builder cache hit",
            @"identity.bridge", @"identity.hit", @"translations.begin",
            @"translations.hit", @"translations.miss", @"plan provider=",
            @"raw provider=", @"candidate provider=", @"ranked[",
            @"try provider=", @"hit provider=", @"alternate.",
            @"qq.musicu", @"qq.old", @"align start", @"align[", @"align.done",
            @"inject total", @"inject.late", @"translate prefetch done",
            @"firstplay.reserve", @"reserve.", @"now-playing-lyrics"
        ];
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        void (^appendFiltered)(NSString *) = ^(NSString *text) {
            for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
                if (line.length == 0) {
                    continue;
                }
                BOOL match = NO;
                for (NSString *needle in needles) {
                    if ([line containsString:needle]) {
                        match = YES;
                        break;
                    }
                }
                if (match && ![seen containsObject:line]) {
                    [seen addObject:line];
                    [lines addObject:line];
                }
            }
        };
        appendFiltered(preload ?: @"");
        appendFiltered(log ?: @"");
        // Both stores use the same wall-clock prefix. Merge chronologically
        // before finding the latest song, otherwise its persistent setTTML
        // anchor discards later layout events from the memory snapshot.
        [lines sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSString *aTime = a.length >= 25 ? [a substringToIndex:25] : a;
            NSString *bTime = b.length >= 25 ? [b substringToIndex:25] : b;
            return [aTime compare:bTime];
        }];

        if (lines.count == 0) {
            [self showAlertWithTitle:@"没有播放诊断"
                             message:@"请重新播放失败歌曲，等待歌词页出现后再复制。"];
            return;
        }

        // Select the most recent playback session first. The prior head/tail
        // truncation could drop the builder result from the middle of it.
        const NSUInteger maxDiagnosticBytes = 12 * 1024;
        NSUInteger sessionStart = 0;
        for (NSUInteger i = 0; i < lines.count; i++) {
            if ([lines[i] containsString:@"setTTML apple "] ||
                [lines[i] containsString:@"setTTML#"]) {
                sessionStart = i;
            }
        }
        NSMutableArray<NSString *> *selected = [NSMutableArray array];
        NSUInteger selectedBytes = 0;
        NSUInteger omittedLines = 0;
        for (NSUInteger i = sessionStart; i < lines.count; i++) {
            NSString *line = lines[i];
            NSUInteger bytes = [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
            if (bytes > maxDiagnosticBytes) {
                omittedLines++;
                continue;
            }
            [selected addObject:line];
            selectedBytes += bytes;
        }
        // Keep late freeze samples. First discard repetitive layout/align
        // chatter only when over budget; keep matching results and reserve
        // transitions if possible, then retain the song anchor + newest events.
        for (NSUInteger i = 0; i < selected.count && selectedBytes > maxDiagnosticBytes;) {
            NSString *line = selected[i];
            if ([line containsString:@"now-playing-lyrics"] ||
                [line containsString:@"translate align["] ||
                [line containsString:@"firstplay.timing"]) {
                selectedBytes -= [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
                [selected removeObjectAtIndex:i];
                omittedLines++;
            } else {
                i++;
            }
        }
        while (selectedBytes > maxDiagnosticBytes && selected.count > 0) {
            NSUInteger index = selected.count > 1 ? 1 : 0;
            selectedBytes -= [selected[index] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
            [selected removeObjectAtIndex:index];
            omittedLines++;
        }
        NSString *report = [NSString stringWithFormat:
            @"# TransLyric Enhanced playback diagnostic\n# version: %@\n# build: %@\n# limit: %lu bytes\n# omitted older/repetitive lines: %lu\n# 请保留完整内容，不要只截取最后一行。\n\n%@",
            TLModuleVersion, TLModuleBuildTimestamp(),
            (unsigned long)maxDiagnosticBytes,
            (unsigned long)omittedLines,
            [selected componentsJoinedByString:@"\n"]];
        [UIPasteboard generalPasteboard].string = report;
        [self showAlertWithTitle:@"已复制当前播放诊断"
                         message:[NSString stringWithFormat:@"%lu 行，%lu 字节。",
                                  (unsigned long)selected.count,
                                  (unsigned long)[report lengthOfBytesUsingEncoding:NSUTF8StringEncoding]]];
    }];
}

/// Persistent preload diagnostics read directly from preload.log.
- (void)copyPreloadLog:(PSSpecifier *)specifier {
    NSString *log = TLReadPreloadLog();
    if (log.length == 0) {
        [self showAlertWithTitle:@"没有预加载日志"
                         message:@"请确认「日志开关」已打开，顺序播放歌曲后再复制。"];
        return;
    }
    [UIPasteboard generalPasteboard].string = log;
    [self showAlertWithTitle:@"已复制预加载日志"
                     message:[NSString stringWithFormat:@"%lu 字节\n%@",
                              (unsigned long)[log lengthOfBytesUsingEncoding:NSUTF8StringEncoding],
                              TLPreloadLogPath()]];
}

- (void)clearPreloadLog:(PSSpecifier *)specifier {
    BOOL cleared = TLClearPreloadLog();
    [self showAlertWithTitle:cleared ? @"已清空" : @"清空失败"
                     message:cleared ? @"预加载日志文件已删除。"
                                     : @"无法删除预加载日志文件。"];
}

// Deprecated diagnostic action (hidden in release UI).
- (void)clearLog:(PSSpecifier *)specifier {
    [self postDarwinNotification:TLClearNotification];
    // Music may not be running; remove the on-disk snapshots directly too.
    TLClearLogFiles();
    [self showAlertWithTitle:@"已清空"
                     message:@"已清空内存日志和落盘快照。"];
}

- (void)viewMatchDiagnostics:(PSSpecifier *)specifier {
    NSString *before = TLReadMatchDiagnosticsFromHostPrefs();
    [self postDarwinNotification:TLMatchDiagnosticsNotification];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *result = nil;
        for (int i = 0; i < 14; i++) {
            usleep(150 * 1000);
            NSString *now = TLReadMatchDiagnosticsFromHostPrefs();
            if (now.length > 0 && ![now isEqualToString:before ?: @""]) { result = now; break; }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showAlertWithTitle:result.length > 0 ? @"当前匹配信息" : @"未连接"
                             message:result.length > 0 ? result : @"没有收到 Music 的诊断快照。请先打开 Music 播放歌曲，再点击查看。"];
        });
    });
}

// MARK: - Translation cache actions (must match Root.plist `action` values)

- (void)refreshTranslationCache { [self refreshTranslationCache:nil]; }
- (void)copyTranslationCachePath { [self copyTranslationCachePath:nil]; }
- (void)clearTranslationCache { [self clearTranslationCache:nil]; }

- (void)refreshTranslationCache:(PSSpecifier *)specifier {
    [self updateTranslationCacheCell];
    NSString *directory = TLTranslationCacheDirectory() ?: @"(不可用)";
    [self showAlertWithTitle:@"翻译缓存"
                     message:[NSString stringWithFormat:@"%lu 个文件 · %@\n%@",
                              (unsigned long)TLTranslationCacheFileCount(),
                              TLFormatByteCount(TLTranslationCacheSizeBytes()),
                              directory]];
}

- (void)copyTranslationCachePath:(PSSpecifier *)specifier {
    NSString *directory = TLTranslationCacheDirectory();
    if (directory.length == 0) {
        [self showAlertWithTitle:@"缓存路径不可用"
                         message:@"无法创建或定位翻译缓存目录。"];
        return;
    }
    [UIPasteboard generalPasteboard].string = directory;
    [self showAlertWithTitle:@"已复制缓存路径" message:directory];
}

- (void)clearTranslationCache:(PSSpecifier *)specifier {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"清除翻译缓存"
                         message:@"删除后不影响歌词显示；下次播放同一首歌会重新从网易云/QQ 拉取。"
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"清除"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        [weakSelf postDarwinNotification:TLTranslationCacheClearNotification];
        // Music may not be running; delete directly as well. Both paths are
        // idempotent and the size check reports the real outcome.
        TLClearTranslationCache();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf updateTranslationCacheCell];
            unsigned long long remaining = TLTranslationCacheSizeBytes();
            if (remaining == 0) {
                [weakSelf showAlertWithTitle:@"已清除" message:@"翻译缓存已删除。"];
            } else {
                [weakSelf showAlertWithTitle:@"清除未完成"
                                     message:[NSString stringWithFormat:
                                         @"仍有 %@ 未删除。请确认 Music 正在运行或越狱文件权限正常。",
                                         TLFormatByteCount(remaining)]];
            }
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
