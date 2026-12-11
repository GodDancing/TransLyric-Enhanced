#import "TLAppleCredentialsController.h"
#import "../Shared/TLAppleLyricsSession.h"

@interface TLAppleCredentialsController ()
@property(nonatomic, strong) NSArray<UITextField *> *fields;
@property(nonatomic, assign) BOOL testing;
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
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 1; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @[@"开发者 Token", @"Media-User-Token", @"账号地区", @"连接测试"][section];
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"填入 Apple Music 网页使用的开发者凭据。";
    if (section == 1) return @"填入已登录网页的用户凭据。两个 Token 都留空并保存可清除配置。";
    if (section == 2) return @"保存后下次歌词请求生效，无需启动网页播放。凭据只保存在本机，不写入诊断日志；过期后需重新填写。";
    return @"使用当前填写的开发者 Token 与 Media-User-Token 请求 Apple Music 接口验证是否有效。";
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (path.section == 3) {
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
        if (self.testing) {
            cell.textLabel.text = @"正在测试…";
            cell.textLabel.textColor = UIColor.secondaryLabelColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
                initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
        } else {
            cell.textLabel.text = @"测试 Token 有效性";
            cell.textLabel.textColor = UIColor.systemBlueColor;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessoryView = nil;
        }
        return cell;
    }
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
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 3 && !self.testing) {
        [self runTokenTest];
    }
}
- (void)runTokenTest {
    [self.view endEditing:YES];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *dev = [(self.fields[0].text ?: @"") stringByTrimmingCharactersInSet:ws];
    if ([[dev lowercaseString] hasPrefix:@"bearer "]) {
        dev = [[dev substringFromIndex:7] stringByTrimmingCharactersInSet:ws];
    }
    NSString *user = [(self.fields[1].text ?: @"") stringByTrimmingCharactersInSet:ws];
    NSString *enteredStorefront = [[(self.fields[2].text ?: @"") stringByTrimmingCharactersInSet:ws] lowercaseString];
    if (dev.length == 0 || user.length == 0) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法测试"
            message:@"请先填写开发者 Token 和 Media-User-Token。"
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    self.testing = YES;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:3]
                  withRowAnimation:UITableViewRowAnimationNone];

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 8.0;
    config.timeoutIntervalForResource = 9.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:@"https://amp-api.music.apple.com/v1/me/storefront"]];
    req.timeoutInterval = 8.0;
    [req setValue:[@"Bearer " stringByAppendingString:dev] forHTTPHeaderField:@"Authorization"];
    [req setValue:user forHTTPHeaderField:@"Media-User-Token"];
    [req setValue:@"https://music.apple.com" forHTTPHeaderField:@"Origin"];
    [req setValue:@"https://music.apple.com/" forHTTPHeaderField:@"Referer"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    NSDate *start = [NSDate date];
    __weak typeof(self) weakSelf = self;
    [[session dataTaskWithRequest:req
                completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        double ms = -[start timeIntervalSinceNow] * 1000.0;
        NSString *message = nil;
        if (error) {
            if (error.code == NSURLErrorTimedOut) {
                message = [NSString stringWithFormat:@"失效（请求超时，%.0f ms）", ms];
            } else {
                message = [NSString stringWithFormat:@"失效（%@，%.0f ms）",
                           error.localizedDescription ?: @"网络错误", ms];
            }
        } else {
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            if (status == 200) {
                NSString *actualStorefront = nil;
                id root = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
                if ([root isKindOfClass:[NSDictionary class]] && [root[@"data"] isKindOfClass:[NSArray class]]) {
                    id first = [(NSArray *)root[@"data"] firstObject];
                    if ([first isKindOfClass:[NSDictionary class]] && [first[@"id"] isKindOfClass:[NSString class]]) {
                        actualStorefront = [(NSString *)first[@"id"] lowercaseString];
                    }
                }
                if (actualStorefront.length > 0 && enteredStorefront.length > 0 &&
                    ![actualStorefront isEqualToString:enteredStorefront]) {
                    message = [NSString stringWithFormat:
                        @"有效（HTTP 200，%.0f ms）\n账号实际地区为 %@，当前填写为 %@，建议改为 %@。",
                        ms, actualStorefront, enteredStorefront, actualStorefront];
                } else if (actualStorefront.length > 0) {
                    message = [NSString stringWithFormat:
                        @"有效（HTTP 200，账号地区：%@，%.0f ms）", actualStorefront, ms];
                } else {
                    message = [NSString stringWithFormat:@"有效（HTTP 200，%.0f ms）", ms];
                }
            } else if (status == 401) {
                message = [NSString stringWithFormat:@"失效（HTTP 401，开发者 Token 无效或已过期，%.0f ms）", ms];
            } else if (status == 403) {
                message = [NSString stringWithFormat:@"失效（HTTP 403，Media-User-Token 无效、已过期或无订阅权限，%.0f ms）", ms];
            } else {
                message = [NSString stringWithFormat:@"失效（HTTP %ld，%.0f ms）", (long)status, ms];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [session finishTasksAndInvalidate];
            weakSelf.testing = NO;
            [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:3]
                              withRowAnimation:UITableViewRowAnimationNone];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Apple Music Token 测试结果"
                message:message preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [weakSelf presentViewController:alert animated:YES completion:nil];
        });
    }] resume];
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
