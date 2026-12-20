#import "TLSourceListController.h"
#import "lycRootListController.h"
#import "../Shared/TLConstants.h"

@interface TLSourceListController ()
@property(nonatomic, copy) NSString *sourceKey;
@property(nonatomic, copy) NSArray<NSString *> *allValues;
@property(nonatomic, copy) NSArray<NSString *> *allTitles;
@property(nonatomic, strong) NSMutableArray<NSString *> *activeValues;
@property(nonatomic, strong) UITableView *sourceTable;
@end

@implementation TLSourceListController

- (NSUserDefaults *)sourceDefaults {
    return [[NSUserDefaults alloc] initWithSuiteName:@"com.goddancing.translyricpref"];
}

- (instancetype)initWithSourceKey:(NSString *)sourceKey {
    if ((self = [super initWithNibName:nil bundle:nil])) _sourceKey = [sourceKey copy];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self.sourceKey isEqualToString:@"TranslationSource"]) {
        self.allValues = @[@"netease", @"qq"];
        self.allTitles = @[@"网易云音乐", @"QQ 音乐"];
    } else {
        self.allValues = @[@"apple", @"netease", @"qq"];
        self.allTitles = @[@"Apple Music 官方 TTML", @"网易云音乐 YRC", @"QQ 音乐 QRC"];
    }
    NSString *orderKey = [self.sourceKey stringByAppendingString:@"Order"];
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:TLPreferencesPath()];
    NSArray *saved = ([prefs isKindOfClass:[NSDictionary class]] && [prefs[orderKey] isKindOfClass:[NSArray class]])
        ? prefs[orderKey]
        : [[self sourceDefaults] arrayForKey:orderKey];
    self.activeValues = [NSMutableArray array];
    for (NSString *value in saved) if ([self.allValues containsObject:value] && ![self.activeValues containsObject:value]) [self.activeValues addObject:value];
    if (saved.count == 0) {
        [self.activeValues addObjectsFromArray:self.allValues];
    }
    [self saveOrder];
    self.title = [self.sourceKey isEqualToString:@"TranslationSource"] ? @"翻译来源" : @"逐字歌词来源";
    UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
    [appearance configureWithDefaultBackground];
    self.navigationController.navigationBar.standardAppearance = appearance;
    self.navigationController.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationController.navigationBar.tintColor = UIColor.systemBlueColor;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(done)];
    self.sourceTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.sourceTable.translatesAutoresizingMaskIntoConstraints = NO;
    self.sourceTable.dataSource = self;
    self.sourceTable.delegate = self;
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.sourceTable.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.sourceTable.editing = YES;
    self.sourceTable.allowsSelectionDuringEditing = YES;
    [self.view addSubview:self.sourceTable];
    [NSLayoutConstraint activateConstraints:@[
        [self.sourceTable.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.sourceTable.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.sourceTable.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.sourceTable.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
}

- (void)done { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)saveOrder {
    NSString *orderKey = [self.sourceKey stringByAppendingString:@"Order"];
    NSString *primary = self.activeValues.firstObject ?: @"netease";
    NSUserDefaults *defaults = [self sourceDefaults];
    [defaults setObject:self.activeValues forKey:orderKey];
    [defaults setObject:primary forKey:self.sourceKey];
    [defaults synchronize];
    [lycRootListController writePreferenceUpdates:@{
        orderKey: [self.activeValues copy],
        self.sourceKey: primary,
    }];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TLTrackCacheUpdatedNotification,
                                         NULL, NULL, YES);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return self.activeValues.count;
    NSUInteger count = 0; for (NSString *value in self.allValues) if (![self.activeValues containsObject:value]) count++;
    return count;
}
- (NSString *)valueForAvailableRow:(NSInteger)row {
    NSMutableArray *available = [NSMutableArray array];
    for (NSString *value in self.allValues) if (![self.activeValues containsObject:value]) [available addObject:value];
    return row < (NSInteger)available.count ? available[row] : nil;
}
- (NSInteger)titleIndexForValue:(NSString *)value { return [self.allValues indexOfObject:value]; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"source"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"source"];
    NSString *value = path.section == 0 ? self.activeValues[path.row] : [self valueForAvailableRow:path.row];
    NSInteger index = [self titleIndexForValue:value];
    cell.textLabel.text = index == NSNotFound ? value : self.allTitles[index];
    cell.textLabel.textColor = path.section == 0 ? UIColor.labelColor : UIColor.secondaryLabelColor;
    return cell;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section { return section == 0 ? @"已启用来源（首项优先）" : @"添加来源"; }
- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)path { return path.section == 0 ? UITableViewCellEditingStyleDelete : UITableViewCellEditingStyleInsert; }
- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)path { return path.section == 0; }
- (NSIndexPath *)tableView:(UITableView *)tableView targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)source toProposedIndexPath:(NSIndexPath *)destination { return destination.section == 0 ? destination : [NSIndexPath indexPathForRow:self.activeValues.count - 1 inSection:0]; }
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if (path.section == 0 && style == UITableViewCellEditingStyleDelete) {
        if (self.activeValues.count <= 1) return;
        [self.activeValues removeObjectAtIndex:path.row];
    } else if (path.section == 1 && style == UITableViewCellEditingStyleInsert) {
        NSString *value = [self valueForAvailableRow:path.row]; if (value) [self.activeValues addObject:value];
    }
    [self saveOrder]; [tableView reloadData];
}
- (void)tableView:(UITableView *)tableView moveRowAtIndexPath:(NSIndexPath *)source toIndexPath:(NSIndexPath *)destination {
    NSString *value = self.activeValues[source.row]; [self.activeValues removeObjectAtIndex:source.row]; [self.activeValues insertObject:value atIndex:destination.row]; [self saveOrder];
}
@end
