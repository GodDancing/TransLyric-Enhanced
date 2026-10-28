#import "TLAppleCredentialsController.h"
#import "../Shared/TLAppleLyricsSession.h"

@interface TLAppleCredentialsController ()
@property(nonatomic, strong) NSArray<UITextField *> *fields;
@end

@implementation TLAppleCredentialsController
- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Apple Music 凭据";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(save)];
    NSMutableArray *fields = [NSMutableArray array];
    NSArray *placeholders = @[@"粘贴开发者 Token（Bearer 可省略）", @"粘贴 Media-User-Token", @"例如 cn、us、jp"];
    NSString *authorization = TLAppleLyricsAuthorizationToken();
    NSArray *values = @[[authorization hasPrefix:@"Bearer "] ? [authorization substringFromIndex:7] : @"",
                        TLAppleLyricsMediaUserToken() ?: @"", TLAppleLyricsStorefront() ?: @"cn"];
    for (NSUInteger i = 0; i < placeholders.count; i++) {
        UITextField *field = [[UITextField alloc] initWithFrame:CGRectZero];
        field.placeholder = placeholders[i];
        field.text = values[i];
        field.secureTextEntry = i < 2;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        [fields addObject:field];
    }
    self.fields = fields;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 1; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @[@"开发者 Token", @"Media-User-Token", @"账号地区"][section];
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"填入 Apple Music 网页使用的开发者凭据。";
    if (section == 1) return @"填入已登录网页的用户凭据。两个 Token 都留空并保存可清除配置。";
    return @"保存后下次歌词请求生效，无需启动网页播放。凭据只保存在本机，不写入诊断日志；过期后需重新填写。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UITextField *field = self.fields[path.section];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:field];
    [NSLayoutConstraint activateConstraints:@[
        [field.leadingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.leadingAnchor],
        [field.trailingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.trailingAnchor],
        [field.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
        [field.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
    ]];
    return cell;
}
- (void)cancel { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)save {
    [self.view endEditing:YES];
    NSError *error = nil;
    if (!TLAppleLyricsSaveCredentials(self.fields[0].text ?: @"", self.fields[1].text ?: @"",
                                      self.fields[2].text ?: @"", &error)) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法保存"
            message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end
