#import "TLCacheSongsController.h"
#import "TLManualLyricSearchController.h"
#import "../Shared/TLConstants.h"
#import "../Shared/TLSongCacheManager.h"

#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>

typedef void (*TLCacheMediaRemoteGetNowPlayingInfo)(dispatch_queue_t queue, void (^block)(CFDictionaryRef info));

static NSString *TLCacheExtractStoreID(NSDictionary *dict) {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    NSArray<NSString *> *keys = @[
        @"kMRMediaRemoteNowPlayingInfoiTunesStoreIdentifier",
        @"kMRMediaRemoteNowPlayingInfoStoreIdentifier",
        @"kMRMediaRemoteNowPlayingInfoPlaybackStoreID",
        @"kMRMediaRemoteNowPlayingInfoExternalContentIdentifier",
        @"MPNowPlayingInfoPropertyPlaybackStoreID",
        @"MPNowPlayingInfoPropertyExternalContentIdentifier",
    ];
    for (NSString *key in keys) {
        id value = dict[key];
        if ([value isKindOfClass:[NSNumber class]]) {
            long long num = [value longLongValue];
            if (num > 0) {
                return [NSString stringWithFormat:@"%lld", num];
            }
        } else if ([value isKindOfClass:[NSString class]]) {
            NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:
                                 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length > 0 && trimmed.longLongValue > 0) {
                return trimmed;
            }
        }
    }
    return @"";
}

static NSDictionary *TLCacheReadNowPlayingInfo(void) {
    if ([NSThread isMainThread]) {
        return nil;
    }
    static TLCacheMediaRemoteGetNowPlayingInfo getNowPlayingInfo = NULL;
    static CFStringRef titleKey = NULL;
    static CFStringRef artistKey = NULL;
    static CFStringRef albumKey = NULL;
    static CFStringRef durationKey = NULL;
    static dispatch_queue_t callbackQueue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        callbackQueue = dispatch_queue_create("com.goddancing.translyric.pref-mediaremote",
                                              DISPATCH_QUEUE_SERIAL);
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
                              RTLD_LAZY);
        if (!handle) {
            return;
        }
        getNowPlayingInfo = (TLCacheMediaRemoteGetNowPlayingInfo)dlsym(handle, "MRMediaRemoteGetNowPlayingInfo");
        CFStringRef *titlePtr = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoTitle");
        CFStringRef *artistPtr = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoArtist");
        CFStringRef *albumPtr = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoAlbum");
        CFStringRef *durationPtr = (CFStringRef *)dlsym(handle, "kMRMediaRemoteNowPlayingInfoDuration");
        if (titlePtr) {
            titleKey = *titlePtr;
        }
        if (artistPtr) {
            artistKey = *artistPtr;
        }
        if (albumPtr) {
            albumKey = *albumPtr;
        }
        if (durationPtr) {
            durationKey = *durationPtr;
        }
    });
    if (!getNowPlayingInfo || !titleKey) {
        return nil;
    }
    __block NSString *title = nil;
    __block NSString *artist = nil;
    __block NSString *album = nil;
    __block NSString *appleMusicID = nil;
    __block NSNumber *duration = nil;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    getNowPlayingInfo(callbackQueue, ^(CFDictionaryRef info) {
        if (info) {
            NSDictionary *dict = (__bridge NSDictionary *)info;
            id rawTitle = dict[(__bridge NSString *)titleKey];
            id rawArtist = artistKey ? dict[(__bridge NSString *)artistKey] : nil;
            id rawAlbum = albumKey ? dict[(__bridge NSString *)albumKey] : dict[@"kMRMediaRemoteNowPlayingInfoAlbum"];
            id rawDuration = durationKey ? dict[(__bridge NSString *)durationKey] : dict[@"kMRMediaRemoteNowPlayingInfoDuration"];
            if ([rawTitle isKindOfClass:[NSString class]]) {
                title = [rawTitle copy];
            }
            if ([rawArtist isKindOfClass:[NSString class]]) {
                artist = [rawArtist copy];
            }
            if ([rawAlbum isKindOfClass:[NSString class]]) {
                album = [rawAlbum copy];
            }
            if ([rawDuration isKindOfClass:[NSNumber class]]) {
                duration = [rawDuration copy];
            }
            appleMusicID = TLCacheExtractStoreID(dict);
        }
        dispatch_semaphore_signal(semaphore);
    });
    dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)));
    if (title.length == 0 && artist.length == 0 && appleMusicID.length == 0 && album.length == 0) {
        return nil;
    }
    return @{
        @"title": title ?: @"",
        @"artist": artist ?: @"",
        @"album": album ?: @"",
        @"appleMusicID": appleMusicID ?: @"",
        @"duration": duration ?: @0,
    };
}

static NSString *TLCacheFormatByteCount(unsigned long long bytes) {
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

static NSString *TLCacheProviderLabel(NSString *provider) {
    if ([provider isEqualToString:@"netease"]) {
        return @"网易云音乐";
    }
    if ([provider isEqualToString:@"qq"]) {
        return @"QQ 音乐";
    }
    if ([provider isEqualToString:@"apple"]) {
        return @"Apple Music 官方";
    }
    return @"已缓存";
}

static BOOL TLCacheEntryHasNoTranslation(TLSongCacheEntry *entry) {
    return entry.fileCount > 0 &&
           entry.translatedLineCount == 0 &&
           !entry.hasOfficialTranslation;
}

static NSString *TLCacheAcquiredStatusWithProvider(NSString *provider) {
    if (provider.length > 0) {
        return [NSString stringWithFormat:@"「%@」已获取", TLCacheProviderLabel(provider)];
    }
    return @"已获取";
}

// MARK: - Marquee Label & Song Cell

@interface TLMarqueeLabel : UIView

@property (nonatomic, strong) UIFont *font;
@property (nonatomic, strong) UIColor *textColor;
@property (nonatomic, copy, nullable) NSString *text;
@property (nonatomic, copy, nullable) NSAttributedString *attributedText;

- (void)refreshAnimationIfNeeded;
- (void)stopAnimation;

@end

@implementation TLMarqueeLabel {
    UIView *_containerView;
    UILabel *_primaryLabel;
    UILabel *_secondaryLabel;
    CAGradientLayer *_fadeMask;
    CGFloat _lastMeasuredWidth;
    CGFloat _lastContentWidth;
    BOOL _isScrolling;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.clipsToBounds = YES;
        self.userInteractionEnabled = NO;

        _containerView = [[UIView alloc] initWithFrame:CGRectZero];
        [self addSubview:_containerView];

        _primaryLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _primaryLabel.numberOfLines = 1;
        _primaryLabel.lineBreakMode = NSLineBreakByClipping;
        [_containerView addSubview:_primaryLabel];

        _secondaryLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _secondaryLabel.numberOfLines = 1;
        _secondaryLabel.lineBreakMode = NSLineBreakByClipping;
        _secondaryLabel.hidden = YES;
        [_containerView addSubview:_secondaryLabel];
    }
    return self;
}

- (UIFont *)font {
    return _primaryLabel.font;
}

- (void)setFont:(UIFont *)font {
    _primaryLabel.font = font;
    _secondaryLabel.font = font;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (UIColor *)textColor {
    return _primaryLabel.textColor;
}

- (void)setTextColor:(UIColor *)textColor {
    _primaryLabel.textColor = textColor;
    _secondaryLabel.textColor = textColor;
}

- (NSString *)text {
    return _primaryLabel.text;
}

- (void)setText:(NSString *)text {
    if ((text == nil && _primaryLabel.text == nil) ||
        ([text isEqualToString:_primaryLabel.text] && _primaryLabel.attributedText == nil)) {
        return;
    }
    _primaryLabel.attributedText = nil;
    _secondaryLabel.attributedText = nil;
    _primaryLabel.text = text;
    _secondaryLabel.text = text;
    _lastContentWidth = -1.0;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (NSAttributedString *)attributedText {
    return _primaryLabel.attributedText;
}

- (void)setAttributedText:(NSAttributedString *)attributedText {
    if ((attributedText == nil && _primaryLabel.attributedText == nil) ||
        [attributedText isEqualToAttributedString:_primaryLabel.attributedText]) {
        return;
    }
    _primaryLabel.attributedText = attributedText;
    _secondaryLabel.attributedText = attributedText;
    _lastContentWidth = -1.0;
    [self invalidateIntrinsicContentSize];
    [self setNeedsLayout];
}

- (CGSize)intrinsicContentSize {
    CGFloat height = ceil(_primaryLabel.font ? _primaryLabel.font.lineHeight : 18.0);
    return CGSizeMake(UIViewNoIntrinsicMetric, height);
}

- (void)stopAnimation {
    [_containerView.layer removeAnimationForKey:@"tlMarquee"];
    _containerView.transform = CGAffineTransformIdentity;
    _isScrolling = NO;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self refreshAnimationIfNeeded];
    } else {
        [self stopAnimation];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat boundsWidth = CGRectGetWidth(self.bounds);
    CGFloat boundsHeight = CGRectGetHeight(self.bounds);
    if (boundsWidth <= 0.5 || boundsHeight <= 0.5) {
        return;
    }

    CGSize textSize = [_primaryLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, boundsHeight)];
    CGFloat contentWidth = ceil(textSize.width);
    CGFloat labelHeight = ceil(MIN(boundsHeight, MAX(textSize.height, _primaryLabel.font.lineHeight)));
    CGFloat y = floor((boundsHeight - labelHeight) * 0.5);
    const CGFloat gap = 36.0;

    BOOL needsScroll = (contentWidth > boundsWidth + 1.0);
    BOOL geometryChanged = (fabs(boundsWidth - _lastMeasuredWidth) > 0.5 ||
                            fabs(contentWidth - _lastContentWidth) > 0.5);
    _lastMeasuredWidth = boundsWidth;
    _lastContentWidth = contentWidth;

    if (!needsScroll) {
        [self stopAnimation];
        _secondaryLabel.hidden = YES;
        self.layer.mask = nil;
        _containerView.frame = CGRectMake(0, 0, boundsWidth, boundsHeight);
        _primaryLabel.frame = CGRectMake(0, y, boundsWidth, labelHeight);
        return;
    }

    _secondaryLabel.hidden = NO;
    CGFloat totalWidth = contentWidth * 2.0 + gap;
    _containerView.frame = CGRectMake(0, 0, totalWidth, boundsHeight);
    _primaryLabel.frame = CGRectMake(0, y, contentWidth, labelHeight);
    _secondaryLabel.frame = CGRectMake(contentWidth + gap, y, contentWidth, labelHeight);

    if (!_fadeMask) {
        _fadeMask = [CAGradientLayer layer];
        _fadeMask.startPoint = CGPointMake(0.0, 0.5);
        _fadeMask.endPoint = CGPointMake(1.0, 0.5);
        _fadeMask.colors = @[
            (id)UIColor.clearColor.CGColor,
            (id)UIColor.blackColor.CGColor,
            (id)UIColor.blackColor.CGColor,
            (id)UIColor.clearColor.CGColor,
        ];
    }
    CGFloat fadeRatio = MIN(0.08, 10.0 / boundsWidth);
    _fadeMask.frame = self.bounds;
    _fadeMask.locations = @[@0.0, @(fadeRatio), @(1.0 - fadeRatio), @1.0];
    self.layer.mask = _fadeMask;

    if (geometryChanged || !_isScrolling || ![_containerView.layer animationForKey:@"tlMarquee"]) {
        [self startMarqueeWithDistance:(contentWidth + gap)];
    }
}

- (void)startMarqueeWithDistance:(CGFloat)distance {
    if (!self.window || distance <= 1.0) {
        return;
    }
    [_containerView.layer removeAnimationForKey:@"tlMarquee"];
    CGFloat speed = 30.0; // points per second
    CFTimeInterval pause = 1.4;
    CFTimeInterval scroll = MAX(1.5, distance / speed);
    CFTimeInterval total = pause + scroll;

    CAKeyframeAnimation *anim = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
    anim.values = @[@0.0, @0.0, @(-distance)];
    anim.keyTimes = @[@0.0, @(pause / total), @1.0];
    anim.duration = total;
    anim.repeatCount = HUGE_VALF;
    anim.removedOnCompletion = NO;
    CAMediaTimingFunction *linear = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    anim.timingFunctions = @[linear, linear];
    [_containerView.layer addAnimation:anim forKey:@"tlMarquee"];
    _isScrolling = YES;
}

- (void)refreshAnimationIfNeeded {
    _lastContentWidth = -1.0;
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

@end

@interface TLCacheSongCell : UITableViewCell
@property (nonatomic, strong) TLMarqueeLabel *titleMarquee;
@property (nonatomic, strong) TLMarqueeLabel *detailMarquee;
@end

@implementation TLCacheSongCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

        TLMarqueeLabel *titleLabel = [[TLMarqueeLabel alloc] initWithFrame:CGRectZero];
        titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        titleLabel.textColor = UIColor.labelColor;
        self.titleMarquee = titleLabel;

        TLMarqueeLabel *detailLabel = [[TLMarqueeLabel alloc] initWithFrame:CGRectZero];
        detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        detailLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        detailLabel.textColor = UIColor.secondaryLabelColor;
        self.detailMarquee = detailLabel;

        [self.contentView addSubview:titleLabel];
        [self.contentView addSubview:detailLabel];

        [NSLayoutConstraint activateConstraints:@[
            [titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:9],
            [titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8],

            [detailLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:2],
            [detailLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
            [detailLabel.trailingAnchor constraintEqualToAnchor:titleLabel.trailingAnchor],
            [detailLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-9],
        ]];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.titleMarquee stopAnimation];
    [self.detailMarquee stopAnimation];
}

@end

// MARK: - Detail controller

@interface TLCacheSongDetailController : UITableViewController

@property (nonatomic, strong) TLSongCacheEntry *entry;
@property (nonatomic, copy, nullable) void (^onEntryChanged)(void);

- (instancetype)initWithEntry:(TLSongCacheEntry *)entry;

@end

@implementation TLCacheSongDetailController {
    NSArray<NSString *> *_sourceValues;
    NSArray<NSString *> *_sourceTitles;
    NSArray<NSString *> *_ttmlSourceValues;
    NSArray<NSString *> *_ttmlSourceTitles;
}

- (instancetype)initWithEntry:(TLSongCacheEntry *)entry {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _entry = entry;
        _sourceValues = @[@"", @"netease", @"qq", @"apple"];
        _sourceTitles = @[
            @"跟随全局设置",
            @"网易云音乐",
            @"QQ 音乐",
            @"Apple Music 官方译文",
        ];
        _ttmlSourceValues = @[@"", @"netease", @"qq", @"apple", @"off"];
        _ttmlSourceTitles = @[
            @"跟随全局设置",
            @"网易云音乐",
            @"QQ 音乐",
            @"Apple Music 官方 TTML",
            @"关闭（回退 Apple Music 默认）",
        ];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.entry.title.length > 0 ? self.entry.title : @"歌曲缓存";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"搜索"
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(openManualSearch)];
}

- (void)openManualSearch {
    TLManualLyricSearchController *searchVC = [[TLManualLyricSearchController alloc] initWithEntry:self.entry];
    __weak typeof(self) weakSelf = self;
    searchVC.onTranslationApplied = ^{
        [weakSelf reloadCurrentEntryFromDisk];
        if (weakSelf.onEntryChanged) {
            weakSelf.onEntryChanged();
        }
    };
    [self.navigationController pushViewController:searchVC animated:YES];
}

- (void)reloadCurrentEntryFromDisk {
    NSString *targetKey = self.entry.songKey;
    if (targetKey.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<TLSongCacheEntry *> *songs = [TLSongCacheManager loadAllCachedSongs];
        TLSongCacheEntry *updated = nil;
        for (TLSongCacheEntry *item in songs) {
            if ([item.songKey isEqualToString:targetKey]) {
                updated = item;
                break;
            }
        }
        if (!updated) {
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.entry = updated;
            [weakSelf.tableView reloadData];
        });
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 2;
    }
    if (section == 1) {
        return 4;
    }
    if (section == 2) {
        return _sourceValues.count;
    }
    if (section == 3) {
        return _ttmlSourceValues.count;
    }
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return @"歌曲信息";
    }
    if (section == 1) {
        return @"缓存信息";
    }
    if (section == 2) {
        return @"单独设置翻译来源";
    }
    if (section == 3) {
        return @"单独设置 TTML 来源";
    }
    return @"缓存管理";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 2) {
        return @"为当前歌曲指定独立翻译来源后，会自动清除该歌曲的旧译文缓存；下次播放时按新来源重新拉取。";
    }
    if (section == 3) {
        return @"为当前歌曲指定独立逐字 TTML 来源；选择「关闭」将跳过逐字重建并保留 Apple Music 默认歌词。切换时仅清除该歌曲的 TTML 缓存，不影响译文缓存。";
    }
    if (section == 4) {
        return @"清除当前歌曲缓存不会影响其他歌曲或插件设置；下次播放会重新获取歌词与译文。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 || indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"info"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.detailTextLabel.numberOfLines = 1;
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        if (indexPath.section == 0) {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"歌名";
                cell.detailTextLabel.text = self.entry.title.length > 0 ? self.entry.title : @"未知";
            } else {
                cell.textLabel.text = @"歌手";
                cell.detailTextLabel.text = self.entry.artist.length > 0 ? self.entry.artist : @"未知";
            }
        } else {
            if (indexPath.row == 0) {
                cell.textLabel.text = @"原文";
                cell.detailTextLabel.text = (self.entry.lineCount > 0 || self.entry.hasTTMLCache)
                    ? @"已获取" : @"未获取";
            } else if (indexPath.row == 1) {
                cell.textLabel.text = @"译文";
                if (self.entry.translatedLineCount > 0 || self.entry.hasOfficialTranslation) {
                    NSString *trProvider = self.entry.cachedProvider.length > 0
                        ? self.entry.cachedProvider
                        : (self.entry.hasOfficialTranslation ? @"apple" : @"");
                    cell.detailTextLabel.text = TLCacheAcquiredStatusWithProvider(trProvider);
                } else if (TLCacheEntryHasNoTranslation(self.entry)) {
                    cell.detailTextLabel.text = @"无译文";
                    cell.detailTextLabel.textColor = UIColor.systemRedColor;
                } else {
                    cell.detailTextLabel.text = @"未获取";
                }
            } else if (indexPath.row == 2) {
                cell.textLabel.text = @"逐词";
                if (self.entry.hasTTMLCache) {
                    cell.detailTextLabel.text = TLCacheAcquiredStatusWithProvider(self.entry.cachedTTMLProvider);
                } else if (self.entry.hasNoTTMLMarker) {
                    cell.detailTextLabel.text = @"无逐字";
                    cell.detailTextLabel.textColor = UIColor.systemRedColor;
                } else {
                    cell.detailTextLabel.text = @"未获取";
                }
            } else {
                cell.textLabel.text = @"大小";
                cell.detailTextLabel.text = self.entry.fileCount > 0
                    ? TLCacheFormatByteCount(self.entry.totalBytes) : @"无";
            }
        }
        return cell;
    }

    if (indexPath.section == 2) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"source"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"source"];
        NSString *value = _sourceValues[indexPath.row];
        NSString *active = self.entry.overrideSource ?: @"";
        cell.textLabel.text = _sourceTitles[indexPath.row];
        cell.accessoryType = [value isEqualToString:active]
            ? UITableViewCellAccessoryCheckmark
            : UITableViewCellAccessoryNone;
        return cell;
    }

    if (indexPath.section == 3) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ttmlSource"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ttmlSource"];
        NSString *value = _ttmlSourceValues[indexPath.row];
        NSString *active = self.entry.ttmlOverrideSource ?: @"";
        cell.textLabel.text = _ttmlSourceTitles[indexPath.row];
        cell.accessoryType = [value isEqualToString:active]
            ? UITableViewCellAccessoryCheckmark
            : UITableViewCellAccessoryNone;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"clear"]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"clear"];
    BOOL hasFiles = self.entry.fileCount > 0;
    cell.textLabel.text = hasFiles ? @"清除当前歌曲缓存" : @"当前歌曲暂无缓存";
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.textLabel.textColor = hasFiles ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
    cell.selectionStyle = hasFiles ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)resetEntryCacheStats {
    self.entry.fileCount = 0;
    self.entry.totalBytes = 0;
    self.entry.lineCount = 0;
    self.entry.translatedLineCount = 0;
    self.entry.hasTTMLCache = NO;
    self.entry.hasNoTTMLMarker = NO;
    self.entry.hasNoTranslationMarker = NO;
    self.entry.hasOfficialTranslation = NO;
    self.entry.cachedProvider = @"";
    self.entry.cachedTTMLProvider = @"";
    self.entry.filePaths = @[];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2) {
        NSString *selected = _sourceValues[indexPath.row];
        NSString *target = selected.length > 0 ? selected : nil;
        NSString *current = self.entry.overrideSource.length > 0 ? self.entry.overrideSource : nil;
        if ((target == nil && current == nil) || [target isEqualToString:current]) {
            return;
        }
        BOOL saved = [TLSongCacheManager setTranslationSourceOverride:target
                                                            forArtist:self.entry.artist
                                                                title:self.entry.title
                                                             duration:self.entry.duration];
        if (!saved) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"保存失败"
                message:@"无法写入单曲来源设置，请检查文件权限。"
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
            return;
        }
        self.entry.overrideSource = target;
        [self reloadCurrentEntryFromDisk];
        [tableView reloadData];
        if (self.onEntryChanged) {
            self.onEntryChanged();
        }
        return;
    }

    if (indexPath.section == 3) {
        NSString *selected = _ttmlSourceValues[indexPath.row];
        NSString *target = selected.length > 0 ? selected : nil;
        NSString *current = self.entry.ttmlOverrideSource.length > 0 ? self.entry.ttmlOverrideSource : nil;
        if ((target == nil && current == nil) || [target isEqualToString:current]) {
            return;
        }
        BOOL saved = [TLSongCacheManager setTTMLSourceOverride:target
                                                     forArtist:self.entry.artist
                                                         title:self.entry.title
                                                      duration:self.entry.duration];
        if (!saved) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"保存失败"
                message:@"无法写入单曲 TTML 来源设置，请检查文件权限。"
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:alert animated:YES completion:nil];
            return;
        }
        self.entry.ttmlOverrideSource = target;
        [self reloadCurrentEntryFromDisk];
        [tableView reloadData];
        if (self.onEntryChanged) {
            self.onEntryChanged();
        }
        return;
    }

    if (indexPath.section == 4 && self.entry.fileCount > 0) {
        [TLSongCacheManager clearCacheForArtist:self.entry.artist
                                          title:self.entry.title
                                      filePaths:self.entry.filePaths];
        [self resetEntryCacheStats];
        [tableView reloadData];
        if (self.onEntryChanged) {
            self.onEntryChanged();
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已清除"
            message:@"当前歌曲的翻译与 TTML 缓存已删除，下次播放时将重新获取。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end

// MARK: - Cache songs list controller

@interface TLCacheSongsController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>

@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) NSArray<TLSongCacheEntry *> *allSongs;
@property (nonatomic, strong) NSArray<TLSongCacheEntry *> *filteredSongs;
@property (nonatomic, copy, nullable) NSString *pinnedNowPlayingKey;

@end

@implementation TLCacheSongsController

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"翻译缓存";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(reloadSongs)
                                                 name:UIApplicationWillEnterForegroundNotification
                                               object:nil];

    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithDefaultBackground];
    self.navigationController.navigationBar.standardAppearance = appearance;
    self.navigationController.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationController.navigationBar.tintColor = UIColor.systemBlueColor;

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"刷新" style:UIBarButtonItemStylePlain target:self action:@selector(reloadSongs)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];

    UISearchBar *searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    searchBar.translatesAutoresizingMaskIntoConstraints = NO;
    searchBar.placeholder = @"搜索歌名、歌手或来源";
    searchBar.searchBarStyle = UISearchBarStyleMinimal;
    searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    searchBar.returnKeyType = UIReturnKeySearch;
    searchBar.delegate = self;
    self.searchBar = searchBar;
    [self.view addSubview:searchBar];

    UITableView *tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    tableView.translatesAutoresizingMaskIntoConstraints = NO;
    tableView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    tableView.dataSource = self;
    tableView.delegate = self;
    tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    tableView.rowHeight = UITableViewAutomaticDimension;
    tableView.estimatedRowHeight = 56;
    [tableView registerClass:[TLCacheSongCell class] forCellReuseIdentifier:@"song"];
    self.tableView = tableView;
    [self.view addSubview:tableView];

    UILabel *emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    emptyLabel.textAlignment = NSTextAlignmentCenter;
    emptyLabel.numberOfLines = 0;
    emptyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    emptyLabel.textColor = UIColor.secondaryLabelColor;
    emptyLabel.text = @"正在读取缓存…";
    self.emptyLabel = emptyLabel;
    [self.view addSubview:emptyLabel];

    [NSLayoutConstraint activateConstraints:@[
        [searchBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [searchBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [searchBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
        [tableView.topAnchor constraintEqualToAnchor:searchBar.bottomAnchor],
        [tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [emptyLabel.centerXAnchor constraintEqualToAnchor:tableView.centerXAnchor],
        [emptyLabel.centerYAnchor constraintEqualToAnchor:tableView.centerYAnchor],
        [emptyLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.leadingAnchor constant:32],
        [emptyLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-32],
    ]];

    [self reloadSongs];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        if ([cell isKindOfClass:[TLCacheSongCell class]]) {
            TLCacheSongCell *songCell = (TLCacheSongCell *)cell;
            [songCell.titleMarquee refreshAnimationIfNeeded];
            [songCell.detailMarquee refreshAnimationIfNeeded];
        }
    }
}

- (void)done {
    [self.view endEditing:YES];
    __weak typeof(self) weakSelf = self;
    [self dismissViewControllerAnimated:YES completion:^{
        if (weakSelf.onDismiss) {
            weakSelf.onDismiss();
        }
    }];
}

static void TLCacheAppendSegment(NSMutableAttributedString *output,
                                   NSString *text,
                                   UIColor *color,
                                   UIFont *font) {
    if (text.length == 0) {
        return;
    }
    if (output.length > 0) {
        NSMutableDictionary *sepAttrs = [NSMutableDictionary dictionaryWithObject:UIColor.secondaryLabelColor
                                                                           forKey:NSForegroundColorAttributeName];
        if (font) {
            sepAttrs[NSFontAttributeName] = font;
        }
        [output appendAttributedString:[[NSAttributedString alloc] initWithString:@" · " attributes:sepAttrs]];
    }
    NSMutableDictionary *attrs = [NSMutableDictionary dictionaryWithObject:color ?: UIColor.secondaryLabelColor
                                                                    forKey:NSForegroundColorAttributeName];
    if (font) {
        attrs[NSFontAttributeName] = font;
    }
    [output appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:attrs]];
}

- (void)reloadSongs {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<TLSongCacheEntry *> *loaded = [TLSongCacheManager loadAllCachedSongs];
        NSDictionary *np = TLCacheReadNowPlayingInfo();
        NSDictionary *snapshot = TLReadNowPlayingSnapshotFromHostPrefs();
        TLSongCacheEntry *pinned = [TLSongCacheManager matchingNowPlayingEntryInSongs:loaded
                                                                       nowPlayingInfo:np
                                                                    publishedSnapshot:snapshot];
        NSString *pinnedKey = pinned.songKey;
        NSArray<TLSongCacheEntry *> *ordered = loaded;
        if (pinned) {
            NSMutableArray<TLSongCacheEntry *> *mutable = [loaded mutableCopy];
            [mutable removeObjectIdenticalTo:pinned];
            [mutable insertObject:pinned atIndex:0];
            ordered = mutable;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.pinnedNowPlayingKey = pinnedKey;
            weakSelf.allSongs = ordered;
            [weakSelf applyFilter];
        });
    });
}

- (void)applyFilter {
    NSString *query = [self.searchBar.text stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (query.length == 0) {
        self.filteredSongs = self.allSongs ?: @[];
    } else {
        NSMutableArray<TLSongCacheEntry *> *matches = [NSMutableArray array];
        for (TLSongCacheEntry *entry in self.allSongs) {
            NSString *overrideLabel = entry.overrideSource.length > 0
                ? [TLSongCacheManager displayNameForSource:entry.overrideSource] : @"";
            NSString *ttmlOverrideLabel = entry.ttmlOverrideSource.length > 0
                ? [TLSongCacheManager displayNameForTTMLSource:entry.ttmlOverrideSource] : @"";
            NSString *providerLabel = entry.cachedProvider.length > 0
                ? TLCacheProviderLabel(entry.cachedProvider) : @"";
            NSString *ttmlStatusLabel = (entry.hasNoTTMLMarker && !entry.hasTTMLCache)
                ? @"无逐字" : @"";
            NSString *translationStatusLabel = TLCacheEntryHasNoTranslation(entry)
                ? @"无译文" : @"";
            NSString *nowPlayingLabel = (self.pinnedNowPlayingKey.length > 0 &&
                                         [entry.songKey isEqualToString:self.pinnedNowPlayingKey])
                ? @"正在播放" : @"";
            if ([entry.title localizedCaseInsensitiveContainsString:query] ||
                [entry.artist localizedCaseInsensitiveContainsString:query] ||
                [entry.album localizedCaseInsensitiveContainsString:query] ||
                [overrideLabel localizedCaseInsensitiveContainsString:query] ||
                [ttmlOverrideLabel localizedCaseInsensitiveContainsString:query] ||
                [providerLabel localizedCaseInsensitiveContainsString:query] ||
                [ttmlStatusLabel localizedCaseInsensitiveContainsString:query] ||
                [translationStatusLabel localizedCaseInsensitiveContainsString:query] ||
                [nowPlayingLabel localizedCaseInsensitiveContainsString:query]) {
                [matches addObject:entry];
            }
        }
        self.filteredSongs = matches;
    }

    if (self.filteredSongs.count == 0) {
        self.emptyLabel.hidden = NO;
        self.emptyLabel.text = query.length > 0
            ? @"没有找到匹配的歌曲"
            : @"暂无已缓存的歌词或单曲设置\n播放歌曲后会自动缓存到这里";
    } else {
        self.emptyLabel.hidden = YES;
    }
    [self.tableView reloadData];
}

// MARK: - UISearchBarDelegate

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    [self applyFilter];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

// MARK: - UITableViewDataSource & UITableViewDelegate

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.filteredSongs.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (self.filteredSongs.count == 0) {
        return nil;
    }
    return [NSString stringWithFormat:@"共 %lu 首（左滑可清除缓存，点击可单独设置来源）",
            (unsigned long)self.filteredSongs.count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    TLCacheSongCell *cell = [tableView dequeueReusableCellWithIdentifier:@"song" forIndexPath:indexPath];
    TLSongCacheEntry *entry = self.filteredSongs[indexPath.row];
    cell.titleMarquee.text = entry.title.length > 0 ? entry.title : @"未知歌曲";
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;

    UIFont *baseFont = cell.detailMarquee.font;
    UIFont *accentFont = baseFont
        ? [UIFont systemFontOfSize:baseFont.pointSize weight:UIFontWeightMedium]
        : nil;
    NSMutableAttributedString *details = [[NSMutableAttributedString alloc] init];
    BOOL isNowPlaying = self.pinnedNowPlayingKey.length > 0 &&
                        [entry.songKey isEqualToString:self.pinnedNowPlayingKey];
    if (isNowPlaying) {
        TLCacheAppendSegment(details, @"正在播放", UIColor.systemPinkColor, accentFont);
    }
    TLCacheAppendSegment(details,
                         entry.artist.length > 0 ? entry.artist : @"未知歌手",
                         UIColor.secondaryLabelColor,
                         baseFont);
    if (entry.overrideSource.length > 0) {
        NSString *overrideText = [NSString stringWithFormat:@"指定：%@",
                                  [TLSongCacheManager displayNameForSource:entry.overrideSource]];
        TLCacheAppendSegment(details, overrideText, UIColor.systemBlueColor, baseFont);
    } else if (entry.cachedProvider.length > 0) {
        TLCacheAppendSegment(details,
                             TLCacheProviderLabel(entry.cachedProvider),
                             UIColor.secondaryLabelColor,
                             baseFont);
    }
    if (entry.ttmlOverrideSource.length > 0) {
        NSString *ttmlText = [NSString stringWithFormat:@"TTML：%@",
                              [TLSongCacheManager displayNameForTTMLSource:entry.ttmlOverrideSource]];
        UIColor *ttmlColor = [entry.ttmlOverrideSource isEqualToString:@"off"]
            ? UIColor.systemOrangeColor : UIColor.systemIndigoColor;
        TLCacheAppendSegment(details, ttmlText, ttmlColor, baseFont);
    }
    if (entry.hasNoTTMLMarker && !entry.hasTTMLCache) {
        TLCacheAppendSegment(details, @"无逐字", UIColor.systemRedColor, accentFont);
    }
    if (TLCacheEntryHasNoTranslation(entry)) {
        TLCacheAppendSegment(details, @"无译文", UIColor.systemRedColor, accentFont);
    }
    if (entry.fileCount == 0) {
        TLCacheAppendSegment(details, @"待下次播放获取", UIColor.secondaryLabelColor, baseFont);
    }
    cell.detailMarquee.attributedText = details;
    return cell;
}

- (void)tableView:(UITableView *)tableView
  willDisplayCell:(UITableViewCell *)cell
forRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([cell isKindOfClass:[TLCacheSongCell class]]) {
        TLCacheSongCell *songCell = (TLCacheSongCell *)cell;
        [songCell.titleMarquee refreshAnimationIfNeeded];
        [songCell.detailMarquee refreshAnimationIfNeeded];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self.view endEditing:YES];
    TLSongCacheEntry *entry = self.filteredSongs[indexPath.row];
    TLCacheSongDetailController *detail = [[TLCacheSongDetailController alloc] initWithEntry:entry];
    __weak typeof(self) weakSelf = self;
    detail.onEntryChanged = ^{
        [weakSelf reloadSongs];
    };
    [self.navigationController pushViewController:detail animated:YES];
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    TLSongCacheEntry *entry = self.filteredSongs[indexPath.row];
    if (entry.fileCount == 0) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    UIContextualAction *clearAction = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
                            title:@"清除缓存"
                          handler:^(UIContextualAction *action, UIView *sourceView, void (^completionHandler)(BOOL)) {
        [TLSongCacheManager clearCacheForArtist:entry.artist
                                          title:entry.title
                                      filePaths:entry.filePaths];
        [weakSelf reloadSongs];
        completionHandler(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[clearAction]];
}

@end
