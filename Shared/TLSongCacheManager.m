#import "TLSongCacheManager.h"
#import "TLConstants.h"

#import <CommonCrypto/CommonDigest.h>
#import <CoreFoundation/CoreFoundation.h>

@implementation TLSongCacheEntry
@end

static NSString * const kTLBuilderCacheVersion = @"16-source-order-retry";

static NSString *TLSCOverridesPath(void) {
    return [[TLPreferencesPath() stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"com.goddancing.translyric.song-overrides.plist"];
}

static NSString *TLSCSHA1(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA1_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSString *TLSCString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

static NSString *TLSCStripNonAlnum(NSString *value) {
    NSMutableString *output = [NSMutableString stringWithCapacity:value.length];
    [value enumerateSubstringsInRange:NSMakeRange(0, value.length)
                              options:NSStringEnumerationByComposedCharacterSequences
                           usingBlock:^(NSString *substring, NSRange substringRange,
                                        NSRange enclosingRange, BOOL *stop) {
        if (substring.length == 0) {
            return;
        }
        unichar c = [substring characterAtIndex:0];
        if ([[NSCharacterSet alphanumericCharacterSet] characterIsMember:c]) {
            [output appendString:substring];
            return;
        }
        if ((c >= 0x3040 && c <= 0x30FF) ||
            (c >= 0x3400 && c <= 0x9FFF) ||
            (c >= 0xAC00 && c <= 0xD7AF) ||
            (c >= 0xD800 && c <= 0xDFFF)) {
            [output appendString:substring];
        }
    }];
    return output;
}

static NSString *TLSCNormalize(NSString *value) {
    if (value.length == 0) {
        return @"";
    }
    NSString *normalized = [[value precomposedStringWithCompatibilityMapping] lowercaseString];
    NSRegularExpression *regex =
        [NSRegularExpression regularExpressionWithPattern:@"[（(\\[].*?(live|remaster|版|伴奏|纯音乐|翻唱).*?[）)\\]]"
                                                options:0
                                                  error:NULL];
    if (regex) {
        normalized = [regex stringByReplacingMatchesInString:normalized
                                                   options:0
                                                     range:NSMakeRange(0, normalized.length)
                                              withTemplate:@""];
    }
    return TLSCStripNonAlnum(normalized);
}

static NSString *TLSCTitleKey(NSString *value) {
    NSString *key = TLSCNormalize(value);
    if (key.length > 0) {
        return key;
    }
    NSString *fallback = [[value precomposedStringWithCompatibilityMapping] lowercaseString];
    NSRegularExpression *ws =
        [NSRegularExpression regularExpressionWithPattern:@"\\s+" options:0 error:NULL];
    return ws ? [ws stringByReplacingMatchesInString:fallback
                                             options:0
                                               range:NSMakeRange(0, fallback.length)
                                        withTemplate:@""] : fallback;
}

static NSString *TLSCBuilderNormalize(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    NSString *lower = [[value lowercaseString] precomposedStringWithCompatibilityMapping];
    NSMutableString *out = [NSMutableString stringWithCapacity:lower.length];
    BOOL pendingSpace = NO;
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        BOOL keep = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
                    (c >= 0x4E00 && c <= 0x9FFF) ||
                    (c >= 0x3400 && c <= 0x4DBF) ||
                    (c >= 0x3040 && c <= 0x30FF) ||
                    (c >= 0xAC00 && c <= 0xD7AF);
        if (keep) {
            if (pendingSpace && out.length > 0) {
                [out appendString:@" "];
            }
            pendingSpace = NO;
            [out appendFormat:@"%C", c];
        } else {
            pendingSpace = YES;
        }
    }
    return out;
}

static NSString *TLSCValidOverride(id value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [@[@"netease", @"qq", @"apple"] containsObject:trimmed] ? trimmed : nil;
}

static NSDictionary<NSString *, NSDictionary *> *TLSCReadOverridesDictionary(void) {
    NSDictionary *raw = [NSDictionary dictionaryWithContentsOfFile:TLSCOverridesPath()];
    return [raw isKindOfClass:[NSDictionary class]] ? raw : @{};
}

static NSLock *TLSCOverrideLock(void) {
    static NSLock *lock;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSLock alloc] init];
    });
    return lock;
}

static NSDictionary<NSString *, NSDictionary *> *TLSCOverrideMemo = nil;
static NSTimeInterval TLSCOverrideMemoAt = 0;

static NSDictionary<NSString *, NSDictionary *> *TLSCCachedOverrides(void) {
    NSLock *lock = TLSCOverrideLock();
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    [lock lock];
    if (TLSCOverrideMemo && now - TLSCOverrideMemoAt < 1.5) {
        NSDictionary *copy = TLSCOverrideMemo;
        [lock unlock];
        return copy;
    }
    [lock unlock];

    NSDictionary *loaded = TLSCReadOverridesDictionary();
    [lock lock];
    TLSCOverrideMemo = loaded;
    TLSCOverrideMemoAt = now;
    [lock unlock];
    return loaded;
}

static unsigned long long TLSCFileSize(NSFileManager *fm, NSString *path) {
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
    if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
        return 0;
    }
    return [attrs[NSFileSize] unsignedLongLongValue];
}

static TLSongCacheEntry *TLSCGetOrCreateEntry(NSMutableDictionary<NSString *, TLSongCacheEntry *> *entries,
                                              NSString *songKey,
                                              NSString *artist,
                                              NSString *title) {
    TLSongCacheEntry *entry = entries[songKey];
    if (!entry) {
        entry = [[TLSongCacheEntry alloc] init];
        entry.songKey = songKey;
        entry.title = title ?: @"";
        entry.artist = artist ?: @"";
        entry.album = @"";
        entry.cachedProvider = @"";
        entry.filePaths = @[];
        entries[songKey] = entry;
    } else {
        if (entry.title.length == 0 && title.length > 0) {
            entry.title = title;
        }
        if (entry.artist.length == 0 && artist.length > 0) {
            entry.artist = artist;
        }
    }
    return entry;
}

static void TLSCAttachFileToEntry(TLSongCacheEntry *entry,
                                  NSString *path,
                                  unsigned long long size,
                                  NSMutableSet<NSString *> *seenPaths) {
    if (path.length == 0 || [seenPaths containsObject:path]) {
        return;
    }
    [seenPaths addObject:path];
    entry.totalBytes += size;
    entry.fileCount += 1;
    entry.filePaths = [entry.filePaths arrayByAddingObject:path];
}

static void TLSCMergeBuilderFilesForEntry(TLSongCacheEntry *entry,
                                          NSString *ttmlDir,
                                          NSFileManager *fm,
                                          NSMutableSet<NSString *> *seenPaths) {
    if (ttmlDir.length == 0 || entry.title.length == 0) {
        return;
    }
    NSString *normArtist = TLSCBuilderNormalize(entry.artist);
    NSString *normTitle = TLSCBuilderNormalize(entry.title);
    NSString *normAlbum = TLSCBuilderNormalize(entry.album);
    NSArray<NSString *> *sources = @[@"apple", @"netease", @"qq", @"auto"];
    for (NSString *source in sources) {
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        [keys addObject:[NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@",
                         normArtist, normTitle, source, kTLBuilderCacheVersion]];
        if (normAlbum.length > 0) {
            [keys addObject:[NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@\x1f%@",
                             normArtist, normTitle, normAlbum, source, kTLBuilderCacheVersion]];
        }
        for (NSString *key in keys) {
            NSString *sha = TLSCSHA1(key);
            NSString *ttmlPath = [ttmlDir stringByAppendingPathComponent:
                                  [sha stringByAppendingPathExtension:@"ttml"]];
            NSString *metaPath = [ttmlPath stringByAppendingString:@".meta.plist"];
            BOOL hasTTMLFile = [fm fileExistsAtPath:ttmlPath];
            if (hasTTMLFile) {
                entry.hasTTMLCache = YES;
                entry.hasNoTTMLMarker = NO;
                TLSCAttachFileToEntry(entry, ttmlPath, TLSCFileSize(fm, ttmlPath), seenPaths);
            }
            if ([fm fileExistsAtPath:metaPath]) {
                NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
                BOOL isNoTTML = [meta isKindOfClass:[NSDictionary class]] &&
                                [meta[@"noWordTimedTTML"] boolValue];
                if (isNoTTML && !hasTTMLFile) {
                    if (!entry.hasTTMLCache) {
                        entry.hasNoTTMLMarker = YES;
                    }
                } else {
                    entry.hasTTMLCache = YES;
                    entry.hasNoTTMLMarker = NO;
                }
                TLSCAttachFileToEntry(entry, metaPath, TLSCFileSize(fm, metaPath), seenPaths);
                if ([meta isKindOfClass:[NSDictionary class]]) {
                    if ([meta[@"officialTranslation"] boolValue]) {
                        entry.hasOfficialTranslation = YES;
                    }
                    if (entry.cachedProvider.length == 0 &&
                        [meta[@"provider"] isKindOfClass:[NSString class]]) {
                        entry.cachedProvider = meta[@"provider"];
                    }
                }
            }
        }
    }
}

static NSArray<NSString *> *TLSCCandidateTTMLKeys(NSString *artist, NSString *title, NSString *album) {
    NSString *normArtist = TLSCBuilderNormalize(artist);
    NSString *normTitle = TLSCBuilderNormalize(title);
    NSString *normAlbum = TLSCBuilderNormalize(album);
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *source in @[@"apple", @"netease", @"qq", @"auto"]) {
        [keys addObject:[NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@",
                         normArtist, normTitle, source, kTLBuilderCacheVersion]];
        [keys addObject:[NSString stringWithFormat:@"%@\x1f%@\x1f%@\x1f%@\x1f%@",
                         normArtist, normTitle, normAlbum, source, kTLBuilderCacheVersion]];
    }
    return keys;
}

static NSUInteger TLSCRemoveFilesForTrack(NSString *artist,
                                          NSString *title,
                                          NSArray<NSString *> *knownPaths) {
    NSString *targetKey = [TLSongCacheManager songIdentityKeyForArtist:artist title:title];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableSet<NSString *> *toRemove = [NSMutableSet set];
    for (NSString *path in knownPaths) {
        if ([path isKindOfClass:[NSString class]] && path.length > 0) {
            [toRemove addObject:path];
        }
    }

    NSString *cacheDir = TLTranslationCacheDirectory();
    if (cacheDir.length > 0 && targetKey.length > 0) {
        NSArray<NSString *> *topNames = [fm contentsOfDirectoryAtPath:cacheDir error:NULL];
        for (NSString *name in topNames) {
            if (![name hasSuffix:@".json"]) {
                continue;
            }
            NSString *path = [cacheDir stringByAppendingPathComponent:name];
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (data.length == 0) {
                continue;
            }
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if (![root isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSString *rawTitle = TLSCString(root[@"title"]);
            NSString *rawArtist = TLSCString(root[@"artist"]);
            NSString *cleanArtist = [TLSongCacheManager stripAMLyricsTitlePrefixFromArtist:rawArtist title:rawTitle] ?: rawArtist;
            NSString *fileKey = [TLSongCacheManager songIdentityKeyForArtist:cleanArtist
                                                                       title:rawTitle];
            if ([fileKey isEqualToString:targetKey]) {
                [toRemove addObject:path];
            }
        }

        NSString *matchesDir = [cacheDir stringByAppendingPathComponent:@"matches"];
        NSString *matchDirect = [matchesDir stringByAppendingPathComponent:
                                 [TLSCSHA1(targetKey) stringByAppendingPathExtension:@"json"]];
        if ([fm fileExistsAtPath:matchDirect]) {
            [toRemove addObject:matchDirect];
        }
        for (NSString *name in [fm contentsOfDirectoryAtPath:matchesDir error:NULL]) {
            if (![name hasSuffix:@".json"]) {
                continue;
            }
            NSString *path = [matchesDir stringByAppendingPathComponent:name];
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (data.length == 0) {
                continue;
            }
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if (![root isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSString *rawTitle = TLSCString(root[@"title"]);
            NSString *rawArtist = TLSCString(root[@"artist"]);
            NSString *cleanArtist = [TLSongCacheManager stripAMLyricsTitlePrefixFromArtist:rawArtist title:rawTitle] ?: rawArtist;
            NSString *fileKey = [TLSongCacheManager songIdentityKeyForArtist:cleanArtist
                                                                       title:rawTitle];
            if ([fileKey isEqualToString:targetKey]) {
                [toRemove addObject:path];
            }
        }

        NSString *ttmlDir = [cacheDir stringByAppendingPathComponent:@"ttml"];
        NSMutableSet<NSString *> *albums = [NSMutableSet setWithObject:@""];
        for (NSString *name in [fm contentsOfDirectoryAtPath:ttmlDir error:NULL]) {
            if (![name hasSuffix:@".ttml.meta.plist"]) {
                continue;
            }
            NSString *metaPath = [ttmlDir stringByAppendingPathComponent:name];
            NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
            if (![meta isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSString *rawTitle = TLSCString(meta[@"title"]);
            NSString *rawArtist = TLSCString(meta[@"artist"]);
            NSString *cleanArtist = [TLSongCacheManager stripAMLyricsTitlePrefixFromArtist:rawArtist title:rawTitle] ?: rawArtist;
            NSString *fileKey = [TLSongCacheManager songIdentityKeyForArtist:cleanArtist
                                                                       title:rawTitle];
            if ([fileKey isEqualToString:targetKey]) {
                [toRemove addObject:metaPath];
                NSString *ttmlPath = [metaPath substringToIndex:metaPath.length - [@".meta.plist" length]];
                if ([fm fileExistsAtPath:ttmlPath]) {
                    [toRemove addObject:ttmlPath];
                }
                NSString *album = TLSCString(meta[@"album"]);
                if (album.length > 0) {
                    [albums addObject:album];
                }
            }
        }

        for (NSString *album in albums) {
            for (NSString *candidateKey in TLSCCandidateTTMLKeys(artist ?: @"", title ?: @"", album)) {
                NSString *sha = TLSCSHA1(candidateKey);
                NSString *ttmlPath = [ttmlDir stringByAppendingPathComponent:
                                      [sha stringByAppendingPathExtension:@"ttml"]];
                NSString *metaPath = [ttmlPath stringByAppendingString:@".meta.plist"];
                if ([fm fileExistsAtPath:ttmlPath]) {
                    [toRemove addObject:ttmlPath];
                }
                if ([fm fileExistsAtPath:metaPath]) {
                    [toRemove addObject:metaPath];
                }
            }
        }

        NSString *negDir = [cacheDir stringByAppendingPathComponent:@"no-translation"];
        for (NSString *name in [fm contentsOfDirectoryAtPath:negDir error:NULL]) {
            if (![name hasSuffix:@".plist"]) {
                continue;
            }
            NSString *negPath = [negDir stringByAppendingPathComponent:name];
            NSDictionary *marker = [NSDictionary dictionaryWithContentsOfFile:negPath];
            if (![marker isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSString *fileKey = [TLSongCacheManager songIdentityKeyForArtist:TLSCString(marker[@"artist"])
                                                                       title:TLSCString(marker[@"title"])];
            if ([fileKey isEqualToString:targetKey]) {
                [toRemove addObject:negPath];
            }
        }
    }

    NSUInteger removedCount = 0;
    for (NSString *path in toRemove) {
        if ([fm fileExistsAtPath:path] && [fm removeItemAtPath:path error:NULL]) {
            removedCount++;
        }
    }
    return removedCount;
}

@implementation TLSongCacheManager

+ (nullable NSString *)songIdentityKeyForArtist:(nullable NSString *)artist
                                          title:(nullable NSString *)title {
    NSString *titleKey = TLSCTitleKey(title ?: @"");
    if (titleKey.length == 0) {
        return nil;
    }
    NSString *artistKey = TLSCNormalize(artist ?: @"");
    return [NSString stringWithFormat:@"%@|%@", artistKey, titleKey];
}

+ (NSString *)displayNameForSource:(nullable NSString *)source {
    NSString *valid = TLSCValidOverride(source);
    if ([valid isEqualToString:@"netease"]) {
        return @"网易云音乐";
    }
    if ([valid isEqualToString:@"qq"]) {
        return @"QQ 音乐";
    }
    if ([valid isEqualToString:@"apple"]) {
        return @"Apple Music 官方译文";
    }
    return @"跟随全局设置";
}

+ (NSArray<TLSongCacheEntry *> *)loadAllCachedSongs {
    NSMutableDictionary<NSString *, TLSongCacheEntry *> *entries = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *seenPathsByKey = [NSMutableDictionary dictionary];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *cacheDir = TLTranslationCacheDirectory();
    NSDictionary<NSString *, NSDictionary *> *overrides = TLSCReadOverridesDictionary();

    NSMutableSet<NSString *> *(^seenSetFor)(NSString *) = ^NSMutableSet<NSString *> *(NSString *key) {
        NSMutableSet<NSString *> *set = seenPathsByKey[key];
        if (!set) {
            set = [NSMutableSet set];
            seenPathsByKey[key] = set;
        }
        return set;
    };

    if (cacheDir.length > 0) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:cacheDir error:NULL]) {
            if (![name hasSuffix:@".json"]) {
                continue;
            }
            NSString *path = [cacheDir stringByAppendingPathComponent:name];
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (data.length == 0) {
                continue;
            }
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if (![root isKindOfClass:[NSDictionary class]] ||
                [root[@"version"] integerValue] != 1 ||
                ![root[@"lines"] isKindOfClass:[NSArray class]]) {
                continue;
            }
            NSString *title = TLSCString(root[@"title"]);
            NSString *artist = TLSCString(root[@"artist"]);
            artist = [self stripAMLyricsTitlePrefixFromArtist:artist title:title] ?: artist;
            NSString *songKey = [self songIdentityKeyForArtist:artist title:title];
            if (songKey.length == 0) {
                continue;
            }
            TLSongCacheEntry *entry = TLSCGetOrCreateEntry(entries, songKey, artist, title);
            double duration = [root[@"duration"] respondsToSelector:@selector(doubleValue)]
                ? [root[@"duration"] doubleValue] : 0;
            if (duration > entry.duration) {
                entry.duration = duration;
            }
            NSTimeInterval fetchedAt = [root[@"fetchedAt"] respondsToSelector:@selector(doubleValue)]
                ? [root[@"fetchedAt"] doubleValue] : 0;
            if (fetchedAt > entry.fetchedAt) {
                entry.fetchedAt = fetchedAt;
            }
            NSString *provider = TLSCString(root[@"provider"]);
            if (provider.length > 0 && entry.cachedProvider.length == 0) {
                entry.cachedProvider = provider;
            }
            NSArray *lines = root[@"lines"];
            if (lines.count > entry.lineCount) {
                entry.lineCount = lines.count;
            }
            NSUInteger translatedCount = 0;
            for (NSDictionary *line in lines) {
                if ([line isKindOfClass:[NSDictionary class]] &&
                    TLSCString(line[@"tr"]).length > 0) {
                    translatedCount++;
                }
            }
            if (translatedCount > entry.translatedLineCount) {
                entry.translatedLineCount = translatedCount;
            }
            TLSCAttachFileToEntry(entry, path, TLSCFileSize(fm, path), seenSetFor(songKey));
        }

        NSString *ttmlDir = [cacheDir stringByAppendingPathComponent:@"ttml"];
        for (NSString *name in [fm contentsOfDirectoryAtPath:ttmlDir error:NULL]) {
            if (![name hasSuffix:@".ttml.meta.plist"]) {
                continue;
            }
            NSString *metaPath = [ttmlDir stringByAppendingPathComponent:name];
            NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
            if (![meta isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSString *title = TLSCString(meta[@"title"]);
            NSString *artist = TLSCString(meta[@"artist"]);
            artist = [self stripAMLyricsTitlePrefixFromArtist:artist title:title] ?: artist;
            NSString *songKey = [self songIdentityKeyForArtist:artist title:title];
            if (songKey.length == 0) {
                continue;
            }
            TLSongCacheEntry *entry = TLSCGetOrCreateEntry(entries, songKey, artist, title);
            NSString *ttmlPath = [metaPath substringToIndex:metaPath.length - [@".meta.plist" length]];
            BOOL hasTTMLFile = [fm fileExistsAtPath:ttmlPath];
            BOOL isNoTTML = [meta[@"noWordTimedTTML"] boolValue];
            if (isNoTTML && !hasTTMLFile) {
                if (!entry.hasTTMLCache) {
                    entry.hasNoTTMLMarker = YES;
                }
            } else {
                entry.hasTTMLCache = YES;
                entry.hasNoTTMLMarker = NO;
            }
            NSString *album = TLSCString(meta[@"album"]);
            if (album.length > 0 && entry.album.length == 0) {
                entry.album = album;
            }
            double duration = [meta[@"duration"] respondsToSelector:@selector(doubleValue)]
                ? [meta[@"duration"] doubleValue] : 0;
            if (duration > entry.duration) {
                entry.duration = duration;
            }
            NSTimeInterval fetchedAt = [meta[@"fetchedAt"] respondsToSelector:@selector(doubleValue)]
                ? [meta[@"fetchedAt"] doubleValue] : 0;
            if (fetchedAt > entry.fetchedAt) {
                entry.fetchedAt = fetchedAt;
            }
            if ([meta[@"officialTranslation"] boolValue]) {
                entry.hasOfficialTranslation = YES;
            }
            NSString *provider = TLSCString(meta[@"provider"]);
            if (provider.length > 0 &&
                ([meta[@"officialTranslation"] boolValue] || entry.cachedProvider.length == 0)) {
                entry.cachedProvider = provider;
            }
            TLSCAttachFileToEntry(entry, metaPath, TLSCFileSize(fm, metaPath), seenSetFor(songKey));
            if (hasTTMLFile) {
                TLSCAttachFileToEntry(entry, ttmlPath, TLSCFileSize(fm, ttmlPath), seenSetFor(songKey));
            }
        }

        NSString *matchesDir = [cacheDir stringByAppendingPathComponent:@"matches"];
        for (NSString *name in [fm contentsOfDirectoryAtPath:matchesDir error:NULL]) {
            if (![name hasSuffix:@".json"]) {
                continue;
            }
            NSString *path = [matchesDir stringByAppendingPathComponent:name];
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (data.length == 0) {
                continue;
            }
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            if (![root isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSString *title = TLSCString(root[@"title"]);
            NSString *artist = TLSCString(root[@"artist"]);
            artist = [self stripAMLyricsTitlePrefixFromArtist:artist title:title] ?: artist;
            NSString *songKey = [self songIdentityKeyForArtist:artist title:title];
            if (songKey.length == 0) {
                continue;
            }
            // Match receipts are diagnostic-only; attach them to existing cached songs
            // without creating standalone empty entries for unmatched or alias receipts.
            TLSongCacheEntry *entry = entries[songKey];
            if (!entry) {
                continue;
            }
            NSDictionary *match = [root[@"match"] isKindOfClass:[NSDictionary class]] ? root[@"match"] : nil;
            NSString *provider = TLSCString(match[@"provider"]);
            if (provider.length > 0 && ![provider isEqualToString:@"auto"] && entry.cachedProvider.length == 0) {
                entry.cachedProvider = provider;
            }
            NSString *album = TLSCString(match[@"album"]);
            if (album.length > 0 && entry.album.length == 0) {
                entry.album = album;
            }
            NSTimeInterval savedAt = [root[@"savedAt"] respondsToSelector:@selector(doubleValue)]
                ? [root[@"savedAt"] doubleValue] : 0;
            if (savedAt > entry.fetchedAt) {
                entry.fetchedAt = savedAt;
            }
            TLSCAttachFileToEntry(entry, path, TLSCFileSize(fm, path), seenSetFor(songKey));
        }

        for (NSString *songKey in [entries allKeys]) {
            TLSongCacheEntry *entry = entries[songKey];
            TLSCMergeBuilderFilesForEntry(entry, ttmlDir, fm, seenSetFor(songKey));
        }
    }

    for (NSString *songKey in overrides) {
        NSDictionary *record = overrides[songKey];
        if (![record isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *validSource = TLSCValidOverride(record[@"source"]);
        if (validSource.length == 0) {
            continue;
        }
        NSString *title = TLSCString(record[@"title"]);
        NSString *artist = TLSCString(record[@"artist"]);
        TLSongCacheEntry *entry = entries[songKey];
        if (!entry) {
            if (title.length == 0) {
                continue;
            }
            entry = TLSCGetOrCreateEntry(entries, songKey, artist, title);
            double duration = [record[@"duration"] respondsToSelector:@selector(doubleValue)]
                ? [record[@"duration"] doubleValue] : 0;
            entry.duration = duration;
            NSTimeInterval updatedAt = [record[@"updatedAt"] respondsToSelector:@selector(doubleValue)]
                ? [record[@"updatedAt"] doubleValue] : 0;
            entry.fetchedAt = updatedAt;
        }
        entry.overrideSource = validSource;
    }

    NSArray<TLSongCacheEntry *> *sorted = [[entries allValues] sortedArrayUsingComparator:
        ^NSComparisonResult(TLSongCacheEntry *left, TLSongCacheEntry *right) {
        if (left.fetchedAt > right.fetchedAt) {
            return NSOrderedAscending;
        }
        if (left.fetchedAt < right.fetchedAt) {
            return NSOrderedDescending;
        }
        return [left.title localizedCaseInsensitiveCompare:right.title];
    }];
    return sorted;
}

+ (NSUInteger)cachedSongCount {
    NSUInteger count = 0;
    for (TLSongCacheEntry *entry in [self loadAllCachedSongs]) {
        if (entry.fileCount > 0) {
            count++;
        }
    }
    return count;
}

+ (nullable NSString *)translationSourceOverrideForArtist:(nullable NSString *)artist
                                                    title:(nullable NSString *)title {
    NSString *songKey = [self songIdentityKeyForArtist:artist title:title];
    if (songKey.length == 0) {
        return nil;
    }
    NSDictionary<NSString *, NSDictionary *> *overrides = TLSCCachedOverrides();
    NSDictionary *record = overrides[songKey];
    if (![record isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    return TLSCValidOverride(record[@"source"]);
}

+ (void)invalidateOverrideMemoryCache {
    NSLock *lock = TLSCOverrideLock();
    [lock lock];
    TLSCOverrideMemo = nil;
    TLSCOverrideMemoAt = 0;
    [lock unlock];
}

+ (BOOL)setTranslationSourceOverride:(nullable NSString *)source
                           forArtist:(nullable NSString *)artist
                               title:(nullable NSString *)title
                            duration:(double)duration {
    NSString *songKey = [self songIdentityKeyForArtist:artist title:title];
    if (songKey.length == 0) {
        return NO;
    }
    NSString *validSource = TLSCValidOverride(source);
    NSMutableDictionary *overrides = [TLSCReadOverridesDictionary() mutableCopy] ?: [NSMutableDictionary dictionary];
    if (validSource.length > 0) {
        overrides[songKey] = @{
            @"source": validSource,
            @"title": title ?: @"",
            @"artist": artist ?: @"",
            @"duration": @(duration),
            @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
        };
    } else {
        [overrides removeObjectForKey:songKey];
    }

    NSString *path = TLSCOverridesPath();
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent]
  withIntermediateDirectories:YES
                   attributes:nil
                        error:NULL];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:overrides
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:NULL];
    BOOL written = data && [data writeToFile:path options:NSDataWritingAtomic error:NULL];
    if (written) {
        [fm setAttributes:@{NSFilePosixPermissions: @0644} ofItemAtPath:path error:NULL];
    }

    [self invalidateOverrideMemoryCache];
    TLSCRemoveFilesForTrack(artist ?: @"", title ?: @"", nil);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TLTrackCacheUpdatedNotification,
                                         NULL, NULL, YES);
    return written;
}

+ (nullable NSString *)stripAMLyricsTitlePrefixFromArtist:(nullable NSString *)rawArtist
                                                   title:(nullable NSString *)title {
    if (![rawArtist isKindOfClass:[NSString class]] || rawArtist.length == 0 ||
        ![title isKindOfClass:[NSString class]] || title.length == 0) {
        return nil;
    }
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *trimmedArtist = [rawArtist stringByTrimmingCharactersInSet:ws];
    NSString *trimmedTitle = [title stringByTrimmingCharactersInSet:ws];
    if (trimmedTitle.length == 0) {
        return nil;
    }
    NSString *prefix = [trimmedTitle stringByAppendingString:@" \u2014 "];
    if (trimmedArtist.length <= prefix.length) {
        return nil;
    }
    NSRange match = [trimmedArtist rangeOfString:prefix
                                         options:NSCaseInsensitiveSearch | NSAnchoredSearch];
    if (match.location == NSNotFound) {
        return nil;
    }
    NSString *rest = [[trimmedArtist substringFromIndex:NSMaxRange(match)]
                      stringByTrimmingCharactersInSet:ws];
    if (rest.length == 0 || [rest isEqualToString:@"(null)"]) {
        return nil;
    }
    return rest;
}

+ (BOOL)parseAMLyricsArtist:(nullable NSString *)rawArtist
                   outTitle:(NSString * _Nullable * _Nullable)outTitle
                  outArtist:(NSString * _Nullable * _Nullable)outArtist {
    if (![rawArtist isKindOfClass:[NSString class]] || rawArtist.length == 0) {
        return NO;
    }
    // AMLyrics formats MPNowPlayingContentItem.trackArtistName as "<title> — <artist>"
    // using U+2014 EM DASH surrounded by single ASCII spaces.
    NSString *separator = @" \u2014 ";
    NSRange range = [rawArtist rangeOfString:separator options:NSBackwardsSearch];
    if (range.location == NSNotFound) {
        return NO;
    }
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *left = [[rawArtist substringToIndex:range.location] stringByTrimmingCharactersInSet:ws];
    NSString *right = [[rawArtist substringFromIndex:NSMaxRange(range)] stringByTrimmingCharactersInSet:ws];
    if (left.length == 0 || right.length == 0 ||
        [left isEqualToString:@"(null)"] || [right isEqualToString:@"(null)"]) {
        return NO;
    }
    if (outTitle) {
        *outTitle = left;
    }
    if (outArtist) {
        *outArtist = right;
    }
    return YES;
}

static TLSongCacheEntry *TLSCMatchEntryByArtistTitle(NSArray<TLSongCacheEntry *> *songs,
                                                     NSString *artist,
                                                     NSString *title) {
    if (title.length == 0 || songs.count == 0) {
        return nil;
    }
    NSString *safeArtist = artist ?: @"";
    NSString *exactKey = [TLSongCacheManager songIdentityKeyForArtist:safeArtist title:title];
    if (exactKey.length > 0) {
        for (TLSongCacheEntry *entry in songs) {
            if ([entry.songKey isEqualToString:exactKey]) {
                return entry;
            }
        }
    }
    NSString *titleOnlyKey = [TLSongCacheManager songIdentityKeyForArtist:@"" title:title];
    if (titleOnlyKey.length == 0) {
        return nil;
    }
    NSMutableArray<TLSongCacheEntry *> *titleMatches = [NSMutableArray array];
    for (TLSongCacheEntry *entry in songs) {
        NSString *entryTitleOnly = [TLSongCacheManager songIdentityKeyForArtist:@"" title:entry.title];
        if ([entryTitleOnly isEqualToString:titleOnlyKey]) {
            [titleMatches addObject:entry];
        }
    }
    if (titleMatches.count == 1) {
        return titleMatches.firstObject;
    }
    if (titleMatches.count > 1 && safeArtist.length > 0) {
        NSString *artistNorm = [safeArtist lowercaseString];
        NSMutableArray<TLSongCacheEntry *> *artistMatches = [NSMutableArray array];
        for (TLSongCacheEntry *entry in titleMatches) {
            NSString *entryArtistNorm = [entry.artist lowercaseString];
            if (entryArtistNorm.length > 0 &&
                ([entryArtistNorm containsString:artistNorm] ||
                 [artistNorm containsString:entryArtistNorm])) {
                [artistMatches addObject:entry];
            }
        }
        if (artistMatches.count == 1) {
            return artistMatches.firstObject;
        }
    }
    return nil;
}

+ (nullable TLSongCacheEntry *)matchingNowPlayingEntryInSongs:(NSArray<TLSongCacheEntry *> *)songs
                                               nowPlayingInfo:(nullable NSDictionary *)nowPlayingInfo
                                           publishedSnapshot:(nullable NSDictionary *)publishedSnapshot {
    if (songs.count == 0 || ![nowPlayingInfo isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *npTitle = TLSCString(nowPlayingInfo[@"title"]);
    NSString *npArtist = TLSCString(nowPlayingInfo[@"artist"]);
    NSString *npAlbum = TLSCString(nowPlayingInfo[@"album"]);
    NSString *npID = TLSCString(nowPlayingInfo[@"appleMusicID"]);
    double npDuration = [nowPlayingInfo[@"duration"] respondsToSelector:@selector(doubleValue)]
        ? [nowPlayingInfo[@"duration"] doubleValue] : 0;

    if (npTitle.length == 0 && npArtist.length == 0 && npID.length == 0 && npAlbum.length == 0) {
        return nil;
    }

    // 1. Standard direct match (no AMLyrics mutation, or unmodified metadata).
    TLSongCacheEntry *direct = TLSCMatchEntryByArtistTitle(songs, npArtist, npTitle);
    if (direct) {
        return direct;
    }

    NSString *amTitle = nil;
    NSString *amArtist = nil;
    BOOL parsedAMLyrics = [self parseAMLyricsArtist:npArtist outTitle:&amTitle outArtist:&amArtist];

    // 2. Cross-verified unpolluted snapshot published by Music.app.
    if ([publishedSnapshot isKindOfClass:[NSDictionary class]]) {
        NSString *snapTitle = TLSCString(publishedSnapshot[@"title"]);
        NSString *snapArtist = TLSCString(publishedSnapshot[@"artist"]);
        NSString *snapAlbum = TLSCString(publishedSnapshot[@"album"]);
        NSString *snapID = TLSCString(publishedSnapshot[@"appleMusicID"]);
        double snapDuration = [publishedSnapshot[@"duration"] respondsToSelector:@selector(doubleValue)]
            ? [publishedSnapshot[@"duration"] doubleValue] : 0;

        if (snapTitle.length > 0) {
            BOOL idConflict = npID.length > 0 && snapID.length > 0 && ![npID isEqualToString:snapID];
            if (!idConflict) {
                BOOL idMatches = npID.length > 0 && snapID.length > 0 && [npID isEqualToString:snapID];
                BOOL durationCompatible = (npDuration <= 0 || snapDuration <= 0 ||
                                           fabs(npDuration - snapDuration) <= 2.5);
                BOOL albumMatches = npAlbum.length > 0 && snapAlbum.length > 0 &&
                                    [npAlbum caseInsensitiveCompare:snapAlbum] == NSOrderedSame &&
                                    durationCompatible;
                BOOL artistMatches = NO;
                if (parsedAMLyrics && snapArtist.length > 0 && durationCompatible) {
                    NSString *amArtistLower = [amArtist lowercaseString];
                    NSString *snapArtistLower = [snapArtist lowercaseString];
                    artistMatches = [amArtistLower isEqualToString:snapArtistLower] ||
                                    [amArtistLower containsString:snapArtistLower] ||
                                    [snapArtistLower containsString:amArtistLower];
                }
                if (idMatches || albumMatches || artistMatches) {
                    TLSongCacheEntry *snapMatch = TLSCMatchEntryByArtistTitle(songs, snapArtist, snapTitle);
                    if (snapMatch) {
                        return snapMatch;
                    }
                }
            }
        }
    }

    // 3. Direct AMLyrics fallback: parse "<Real Title> — <Real Artist>" from trackArtistName.
    if (parsedAMLyrics) {
        TLSongCacheEntry *amMatch = TLSCMatchEntryByArtistTitle(songs, amArtist, amTitle);
        if (amMatch) {
            return amMatch;
        }
    }

    return nil;
}

+ (NSUInteger)clearCacheForArtist:(nullable NSString *)artist
                            title:(nullable NSString *)title
                        filePaths:(nullable NSArray<NSString *> *)knownPaths {
    NSUInteger removed = TLSCRemoveFilesForTrack(artist ?: @"", title ?: @"", knownPaths);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TLTrackCacheUpdatedNotification,
                                         NULL, NULL, YES);
    return removed;
}

@end
