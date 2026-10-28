#import "TLDiagnostics.h"
#import "TLTranslator.h"
#import "TLAlbumResolver.h"
#import "TLTTMLBuilder.h"
#import "TLConstants.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <substrate.h>

static NSString *TLProviderName(NSString *provider) {
    if ([provider isEqualToString:@"apple"]) return @"Apple Music 官方翻译";
    if ([provider isEqualToString:@"qq"]) return @"QQ 音乐";
    if ([provider isEqualToString:@"netease"]) return @"网易云音乐";
    return provider.length ? provider : @"未知";
}

static NSDictionary *TLDiagnosticSnapshot(void) {
    NSDictionary *live = TLReadNowPlayingMetadata() ?: @{};
    NSDictionary *rendered = [TLTTMLBuilder ttmlDiagnosticsForMetadata:live];
    NSMutableDictionary *metadata = [live mutableCopy];
    for (NSString *key in @[@"artist", @"title", @"album", @"appleMusicID", @"duration"]) {
        id value = metadata[key];
        BOOL missing = !value || ([value isKindOfClass:NSString.class] && ![value length]) ||
            ([key isEqual:@"duration"] && [value doubleValue] <= 0);
        if (missing && rendered[key]) metadata[key] = rendered[key];
    }
    NSString *artist = metadata[@"artist"] ?: @"", *title = metadata[@"title"] ?: @"";
    double duration = [metadata[@"duration"] doubleValue];
    NSMutableDictionary *match = [[TLTranslator diagnosticForArtist:artist title:title duration:duration] mutableCopy];
    NSMutableDictionary *snapshot = [metadata mutableCopy];
    [snapshot addEntriesFromDictionary:rendered];
    snapshot[@"match"] = match;
    if ([rendered[@"translationProvider"] isEqual:@"apple"] &&
        [rendered[@"translationState"] isEqual:@"ready"]) {
        // The song was fetched by catalog ID. These are playback metadata,
        // not an invented cross-platform search candidate or match score.
        snapshot[@"match"] = @{@"state":@"matched", @"provider":@"apple",
            @"id":rendered[@"appleOfficialCatalogID"] ?: metadata[@"appleMusicID"] ?: @"未知",
            @"title":title, @"artist":artist, @"album":metadata[@"album"] ?: @"未知",
            @"duration":@(duration), @"score":@"不适用（按 Apple 歌曲 ID 获取）"};
    }
    if (!snapshot[@"translationState"]) snapshot[@"translationState"] = @"not-observed";
    if (!snapshot[@"translationProvider"]) snapshot[@"translationProvider"] = @"";
    NSDictionary *preferences = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    NSString *ttmlSource = preferences[TLKeyTTMLSource];
    NSArray *ttmlOrder = preferences[@"TTMLSourceOrder"];
    if ([ttmlOrder isKindOfClass:[NSArray class]] && [ttmlOrder.firstObject isKindOfClass:[NSString class]]) {
        ttmlSource = ttmlOrder.firstObject;
    }
    if (![ttmlSource isKindOfClass:[NSString class]] || ttmlSource.length == 0) {
        ttmlSource = @"netease";
    }
    snapshot[@"ttmlSource"] = ttmlSource;
    return snapshot;
}

static NSString *TLTTMLSourceName(NSString *source) {
    if ([source isEqualToString:@"apple"]) return @"Apple Music 官方 TTML";
    if ([source isEqualToString:@"qq"]) return @"QQ 音乐 QRC";
    if ([source isEqualToString:@"netease"]) return @"网易云音乐 YRC";
    return source.length ? source : @"未知";
}

static NSString *TLAppleOfficialDiagnosticText(NSDictionary *snapshot) {
    NSDictionary *session = snapshot[@"appleOfficialSession"];
    NSString *identitySource = [snapshot[@"appleOfficialIdentitySource"] isEqual:@"catalog-search"]
        ? @"Apple 目录补查候选（非播放元数据 ID）" : @"当前播放元数据";
    NSString *state = snapshot[@"appleOfficialState"] ?: @"not-requested";
    NSDictionary *names = @{@"no-session-token": @"未请求：缺少接口会话凭据",
                            @"no-catalog-id": @"未请求：没有可确认的歌曲 ID",
                            @"requesting": @"请求中", @"applied": @"官方 TTML 已交给播放器",
                            @"available-not-selected": @"官方逐字可用，本次采用了其他逐字来源",
                            @"no-usable-response": @"响应没有可用逐字 TTML", @"word-only": @"已使用官方逐字，中文译文独立匹配"};
    return [NSString stringWithFormat:
        @"Apple 官方接口\n请求歌曲 ID：%@\nID 来源：%@\n交给播放器时的结果：%@（%@）\n\n凭据来源：设置手动输入\n手机自动获取：已移除\n开发者凭据（Bearer）：%@\n用户凭据（Media-User-Token）：%@\n账号地区：%@",
        [snapshot[@"appleOfficialCatalogID"] length] ? snapshot[@"appleOfficialCatalogID"] : @"未知",
        identitySource, names[state] ?: @"未请求", state,
        [session[@"bearerAvailable"] boolValue] ? @"已配置" : @"未配置",
        [session[@"mediaTokenAvailable"] boolValue] ? @"已配置" : @"未配置",
        session[@"storefront"] ?: @"未知"];
}

void TLWriteCurrentDiagnosticsSnapshot(void) {
    NSDictionary *s = TLDiagnosticSnapshot();
    NSDictionary *m = s[@"match"];
    NSString *text = [NSString stringWithFormat:
        @"当前匹配信息\n更新时间：%@\n\n播放歌曲\nApple Music ID：%@\n歌名：%@\n歌手：%@\n专辑：%@\n时长：%.1f 秒\n\n歌词结构诊断\n原始 TTML：%@（逐词 span：%@，行数：%@）\n最终 TTML：%@（逐词 span：%@，行数：%@）\n逐词来源：%@\n译文来源：%@\n翻译状态：%@\n\n译文匹配到的歌曲\n歌名：%@\n歌手：%@\n专辑：%@\n时长：%.1f 秒\n平台：%@\n平台 ID：%@\n匹配评分：%@\n状态：%@",
        [NSDateFormatter localizedStringFromDate:[NSDate date] dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterMediumStyle],
        s[@"appleMusicID"] ?: @"未知", s[@"title"] ?: @"未知", s[@"artist"] ?: @"未知",
        s[@"album"] ?: @"未知", [s[@"duration"] doubleValue],
        [s[@"originalParsed"] boolValue] ? @"已解析" : @"无效",
        s[@"originalWordSpanCount"] ?: @0, s[@"originalLineCount"] ?: @0,
        [s[@"finalParsed"] boolValue] ? @"已解析" : @"无效",
        s[@"finalWordSpanCount"] ?: @0, s[@"finalLineCount"] ?: @0,
        [s[@"ttmlActualSource"] length] ? TLTTMLSourceName(s[@"ttmlActualSource"]) : ([s[@"finalWordTimed"] boolValue] ? @"有逐词时间轴，来源未记录" : @"无（未生成逐词 TTML）"),
        TLProviderName(s[@"translationProvider"]), s[@"translationState"] ?: @"unknown",
        m[@"title"] ?: @"未知", m[@"artist"] ?: @"未知", m[@"album"] ?: @"未知",
        [m[@"duration"] doubleValue],
        TLProviderName(m[@"provider"]), m[@"id"] ?: @"未知", m[@"score"] ?: @"未知",
        m[@"state"] ?: @"unknown"];
    if (s[@"appleOfficialState"]) {
        text = [text stringByAppendingFormat:@"\n\n%@", TLAppleOfficialDiagnosticText(s)];
    }
    TLWriteMatchDiagnosticsToHostPrefs(text);
}

@interface TLMatchInfoViewController : UIViewController
- (instancetype)initWithSnapshot:(NSDictionary *)snapshot;
@end

@implementation TLMatchInfoViewController {
    NSDictionary *_snapshot;
}
- (instancetype)initWithSnapshot:(NSDictionary *)snapshot {
    if ((self = [super init])) _snapshot = [snapshot copy] ?: @{};
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    UIScrollView *scroll = [UIScrollView new];
    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 18;
    scroll.translatesAutoresizingMaskIntoConstraints = NO; stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll]; [scroll addSubview:stack];
    UILabel *(^label)(NSString *, CGFloat, UIFontWeight) = ^UILabel *(NSString *text, CGFloat size, UIFontWeight weight) {
        UILabel *v = [UILabel new]; v.text = text; v.font = [UIFont systemFontOfSize:size weight:weight];
        v.textColor = UIColor.labelColor; v.numberOfLines = 0; return v;
    };
    NSDictionary *s = _snapshot, *m = s[@"match"];
    NSString *title = s[@"title"] ?: @"";
    [stack addArrangedSubview:label(@"当前匹配信息", 32, UIFontWeightBold)];
    [stack addArrangedSubview:label(title.length ? @"播放歌曲" : @"播放歌曲（当前无歌曲）", 23, UIFontWeightSemibold)];
    [stack addArrangedSubview:label(title.length ? [NSString stringWithFormat:@"Apple Music ID：%@\n歌名：%@\n歌手：%@\n专辑：%@\n时长：%.1f 秒", s[@"appleMusicID"] ?: @"未知", title, s[@"artist"] ?: @"未知", s[@"album"] ?: @"未知", [s[@"duration"] doubleValue]] : @"没有当前播放歌曲。", 18, UIFontWeightRegular)];
    [stack addArrangedSubview:label(@"当前显示来源", 23, UIFontWeightSemibold)];
    NSString *sourceText = [s[@"translationState"] isEqualToString:@"ready"]
        ? [NSString stringWithFormat:@"译文来源：%@（已交给播放器）", TLProviderName(s[@"translationProvider"])]
        : ([s[@"translationState"] isEqualToString:@"pending"]
            ? @"译文来源：匹配中" : @"译文来源：尚无可用译文");
    NSString *actualWordSource = [s[@"ttmlActualSource"] length] ? TLTTMLSourceName(s[@"ttmlActualSource"]) : ([s[@"finalWordTimed"] boolValue] ? @"有逐词时间轴，来源未记录" : @"未生成逐词 TTML");
    NSString *finalWordState = [s[@"finalWordTimed"] boolValue] ? @"是" : @"否";
    [stack addArrangedSubview:label([NSString stringWithFormat:@"Apple Music 歌词\n原始 TTML 逐词：%@（%@ 个 span）\n最终 TTML 逐词：%@（%@ 个 span）\n实际逐词来源：%@\n设置优先级首项：%@\n%@\n译文/发音：以当前歌词内容为准", [s[@"originalWordTimed"] boolValue] ? @"是" : @"否", s[@"originalWordSpanCount"] ?: @0, finalWordState, s[@"finalWordSpanCount"] ?: @0, actualWordSource, TLTTMLSourceName(s[@"ttmlSource"]), sourceText], 18, UIFontWeightRegular)];
    [stack addArrangedSubview:label(@"译文匹配到的歌曲", 23, UIFontWeightSemibold)];
    if (s[@"appleOfficialState"]) {
        [stack addArrangedSubview:label(TLAppleOfficialDiagnosticText(s), 18, UIFontWeightRegular)];
    }
    NSString *matchText = [m[@"state"] isEqualToString:@"matched"] ? [NSString stringWithFormat:@"歌名：%@\n歌手：%@\n专辑：%@\n时长：%.1f 秒\n平台：%@\n平台 ID：%@\n匹配评分：%@", m[@"title"], m[@"artist"] ?: @"未知", m[@"album"] ?: @"未知", [m[@"duration"] doubleValue], TLProviderName(m[@"provider"]), m[@"id"] ?: @"未知", m[@"score"] ?: @"未知"] : ([m[@"state"] isEqualToString:@"cached"] ? [NSString stringWithFormat:@"翻译缓存命中\n缓存歌曲：%@\n歌手：%@\n时长：%.1f 秒\n平台：%@\n平台候选详情：未记录（平台 ID、专辑和评分不可用）。", m[@"title"] ?: @"未知", m[@"artist"] ?: @"未知", [m[@"duration"] doubleValue], TLProviderName(m[@"provider"])] : (title.length ? ([m[@"state"] isEqualToString:@"unmatched"] ? @"当前歌曲尚未匹配到可用的译文歌词。" : @"当前歌曲的匹配结果暂不可确认。") : @"没有当前播放歌曲，无法匹配。"));
    [stack addArrangedSubview:label(matchText, 18, UIFontWeightRegular)];
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem]; [close setTitle:@"关闭" forState:UIControlStateNormal]; close.titleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold]; close.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor; close.layer.cornerRadius = 12; [close.heightAnchor constraintEqualToConstant:60].active = YES; [close addTarget:self action:@selector(closeDiagnostics) forControlEvents:UIControlEventTouchUpInside]; [stack addArrangedSubview:close];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],[scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24],[scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24],[scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],[stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],[stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],[stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],[stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],[stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]]];
}
- (void)closeDiagnostics { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

static UIViewController *TLTopController(UIViewController *controller) {
    while (controller.presentedViewController) controller = controller.presentedViewController;
    if ([controller isKindOfClass:UINavigationController.class]) return TLTopController(((UINavigationController *)controller).visibleViewController);
    if ([controller isKindOfClass:UITabBarController.class]) return TLTopController(((UITabBarController *)controller).selectedViewController);
    return controller;
}
static void TLShowDiagnostics(void) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) if ([scene isKindOfClass:UIWindowScene.class] && scene.activationState == UISceneActivationStateForegroundActive) for (UIWindow *candidate in ((UIWindowScene *)scene).windows) if (candidate.isKeyWindow) { window = candidate; break; }
    UIViewController *presenter = TLTopController(window.rootViewController); if (!presenter || presenter.presentedViewController) return;
    TLMatchInfoViewController *vc = [[TLMatchInfoViewController alloc] initWithSnapshot:TLDiagnosticSnapshot()]; vc.modalPresentationStyle = UIModalPresentationFullScreen; [presenter presentViewController:vc animated:YES completion:nil];
}

static BOOL TLLooksLikeSongMenu(NSArray *children) {
    NSUInteger hits = 0; NSArray *needles = @[@"下载", @"添加到播放列表", @"分享歌曲", @"显示专辑", @"创建电台", @"喜欢", @"download", @"add to playlist", @"share song", @"show album"];
    for (id child in children) { NSString *title = [child respondsToSelector:@selector(title)] ? [child title] : nil; for (NSString *needle in needles) if ([title.lowercaseString containsString:needle]) { hits++; break; } }
    return hits >= 2;
}
static id TLInjectMatchInfoMenu(id menu, NSString *title, NSArray *children) {
    if (!menu || !TLLooksLikeSongMenu(children) ||
        [TLReadNowPlayingMetadata()[@"title"] length] == 0) return menu;
    for (id child in children) if ([child respondsToSelector:@selector(identifier)] && [[child identifier] isEqual:@"com.goddancing.translyric.match-info"]) return menu;
    UIAction *action = [UIAction actionWithTitle:@"当前匹配信息" image:[UIImage systemImageNamed:@"info.circle"] identifier:@"com.goddancing.translyric.match-info" handler:^(__kindof UIAction *ignored) { dispatch_async(dispatch_get_main_queue(), ^{ TLShowDiagnostics(); }); }];
    NSMutableArray *updated = [children mutableCopy]; [updated addObject:action];
    return [UIMenu menuWithTitle:title children:updated];
}

static IMP TLOriginalMenuFactory;
static id TLMenuFactory(id self, SEL cmd, NSString *title, NSArray *children) {
    id menu = ((id (*)(id, SEL, NSString *, NSArray *))TLOriginalMenuFactory)(self, cmd, title, children);
    return TLInjectMatchInfoMenu(menu, title, children);
}

static IMP TLOriginalMenuChildrenFactory;
static id TLMenuChildrenFactory(id self, SEL cmd, NSArray *children) {
    id menu = ((id (*)(id, SEL, NSArray *))TLOriginalMenuChildrenFactory)(self, cmd, children);
    return TLInjectMatchInfoMenu(menu, @"", children);
}

static IMP TLOriginalMenuInitializer;
static id TLMenuInitializer(id self, SEL cmd, NSString *title, UIImage *image,
                            NSString *identifier, NSUInteger options, NSArray *children) {
    id menu = ((id (*)(id, SEL, NSString *, UIImage *, NSString *, NSUInteger, NSArray *))TLOriginalMenuInitializer)
        (self, cmd, title, image, identifier, options, children);
    if (!menu || !TLLooksLikeSongMenu(children) ||
        [TLReadNowPlayingMetadata()[@"title"] length] == 0) return menu;
    for (id child in children) if ([child respondsToSelector:@selector(identifier)] && [[child identifier] isEqual:@"com.goddancing.translyric.match-info"]) return menu;
    UIAction *action = [UIAction actionWithTitle:@"当前匹配信息" image:[UIImage systemImageNamed:@"info.circle"] identifier:@"com.goddancing.translyric.match-info" handler:^(__kindof UIAction *ignored) { dispatch_async(dispatch_get_main_queue(), ^{ TLShowDiagnostics(); }); }];
    NSMutableArray *updated = [children mutableCopy]; [updated addObject:action];
    return [UIMenu menuWithTitle:title children:updated];
}

static IMP TLOriginalAlertAddAction;
static void TLAlertAddAction(UIAlertController *self, SEL cmd, UIAlertAction *action) {
    ((void (*)(id, SEL, id))TLOriginalAlertAddAction)(self, cmd, action);
    if (self.preferredStyle != UIAlertControllerStyleActionSheet ||
        [TLReadNowPlayingMetadata()[@"title"] length] == 0) return;
    NSString *title = action.title.lowercaseString;
    NSArray *needles = @[@"下载", @"添加到播放列表", @"分享歌曲", @"显示专辑", @"创建电台", @"喜欢", @"download", @"add to playlist", @"share song", @"show album"];
    BOOL songAction = NO;
    for (NSString *needle in needles) if ([title containsString:needle]) { songAction = YES; break; }
    if (!songAction || [self.actions filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(UIAlertAction *candidate, NSDictionary *bindings) { return [candidate.title isEqualToString:@"当前匹配信息"]; }]].count > 0) return;
    UIAlertAction *diagnostic = [UIAlertAction actionWithTitle:@"当前匹配信息" style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *ignored) { dispatch_async(dispatch_get_main_queue(), ^{ TLShowDiagnostics(); }); }];
    ((void (*)(id, SEL, id))TLOriginalAlertAddAction)(self, @selector(addAction:), diagnostic);
}

static IMP TLOriginalFullMenuFactory;
static id TLFullMenuFactory(id self, SEL cmd, NSString *title, UIImage *image,
                            NSString *identifier, NSUInteger options, NSArray *children) {
    id menu = ((id (*)(id, SEL, NSString *, UIImage *, NSString *, NSUInteger, NSArray *))TLOriginalFullMenuFactory)
        (self, cmd, title, image, identifier, options, children);
    return TLInjectMatchInfoMenu(menu, title, children);
}
void TLInstallDiagnosticsMenuHook(void) {
    static dispatch_once_t onceToken; dispatch_once(&onceToken, ^{
        Method titleMethod = class_getClassMethod(UIMenu.class, @selector(menuWithTitle:children:));
        if (titleMethod) MSHookMessageEx(object_getClass(UIMenu.class), @selector(menuWithTitle:children:), (IMP)TLMenuFactory, &TLOriginalMenuFactory);
        Method childrenMethod = class_getClassMethod(UIMenu.class, @selector(menuWithChildren:));
        if (childrenMethod) MSHookMessageEx(object_getClass(UIMenu.class), @selector(menuWithChildren:), (IMP)TLMenuChildrenFactory, &TLOriginalMenuChildrenFactory);
        SEL fullSelector = NSSelectorFromString(@"menuWithTitle:image:identifier:options:children:");
        Method fullMethod = class_getClassMethod(UIMenu.class, fullSelector);
        if (fullMethod) MSHookMessageEx(object_getClass(UIMenu.class), fullSelector, (IMP)TLFullMenuFactory, &TLOriginalFullMenuFactory);
        Method initializer = class_getInstanceMethod(UIMenu.class, @selector(initWithTitle:image:identifier:options:children:));
        if (initializer) MSHookMessageEx(UIMenu.class, @selector(initWithTitle:image:identifier:options:children:), (IMP)TLMenuInitializer, &TLOriginalMenuInitializer);
        Method alertMethod = class_getInstanceMethod(UIAlertController.class, @selector(addAction:));
        if (alertMethod) MSHookMessageEx(UIAlertController.class, @selector(addAction:), (IMP)TLAlertAddAction, &TLOriginalAlertAddAction);
    });
}
