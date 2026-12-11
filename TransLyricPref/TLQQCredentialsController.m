#import "TLQQCredentialsController.h"
#import "../Shared/TLQQSession.h"

@interface TLQQCredentialsController ()
@property (nonatomic, strong) UISwitch *loginSwitch;
@property (nonatomic, strong) NSArray<UITextField *> *fields;
@property (nonatomic, assign) BOOL testing;
@end

@implementation TLQQCredentialsController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"QQ Music 凭据";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(save)];

    UISwitch *toggle = [[UISwitch alloc] initWithFrame:CGRectZero];
    toggle.on = TLQQSessionUseLoggedInAPI();
    self.loginSwitch = toggle;

    NSMutableArray<UITextField *> *fields = [NSMutableArray array];
    NSArray<NSString *> *placeholders = @[
        @"粘贴 Cookie 中的 uin",
        @"粘贴 Cookie 中的 qm_keyst",
    ];
    NSArray<NSString *> *values = @[
        TLQQSessionUin() ?: @"",
        TLQQSessionQMKeyst() ?: @"",
    ];
    for (NSUInteger i = 0; i < placeholders.count; i++) {
        UITextField *field = [[UITextField alloc] initWithFrame:CGRectZero];
        field.placeholder = placeholders[i];
        field.text = values[i];
        field.secureTextEntry = (i == 1);
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        [fields addObject:field];
    }
    self.fields = fields;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 4;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return @[@"接口模式", @"uin", @"qm_keyst", @"连接测试"][section];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return @"开启后使用 u.y.qq.com 已登录接口（DoSearchForQQMusicDesktop）搜索歌曲；关闭时使用原有的免登录搜索接口（c.y.qq.com）。";
    }
    if (section == 1) {
        return @"来自 y.qq.com 登录后的 Cookie 字段 uin，与 qm_keyst 缺一不可（支持直接粘贴 uin=xxx）。";
    }
    if (section == 2) {
        return @"来自 y.qq.com 登录后的 Cookie 字段 qm_keyst（有效期约 60 天）。凭据只保存在本机，不写入诊断日志；过期后需重新填写。";
    }
    return @"同时检测免登录接口（c.y.qq.com）与当前填写的已登录 Token（u.y.qq.com）是否有效。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    if (path.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = @"已登录（使用下方 Token）";
        cell.accessoryView = self.loginSwitch;
        return cell;
    }
    if (path.section == 1 || path.section == 2) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UITextField *field = self.fields[path.section - 1];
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

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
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
        cell.textLabel.text = @"测试接口有效性";
        cell.textLabel.textColor = UIColor.systemBlueColor;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryView = nil;
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 3 && !self.testing) {
        [self runConnectivityTest];
    }
}

- (void)runConnectivityTest {
    [self.view endEditing:YES];
    self.testing = YES;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:3]
                  withRowAnimation:UITableViewRowAnimationNone];

    NSString *uin = self.fields[0].text ?: @"";
    NSString *qmKeyst = self.fields[1].text ?: @"";
    NSString *cookie = TLQQSessionBuildCookieHeader(uin, qmKeyst);

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 6.0;
    config.timeoutIntervalForResource = 7.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    dispatch_group_t group = dispatch_group_create();
    __block NSString *guestResult = @"未知";
    __block NSString *loginResult = @"未知";

    // 1. Test guest (unauthenticated) c.y.qq.com endpoint
    dispatch_group_enter(group);
    {
        NSURL *guestURL = [NSURL URLWithString:
            @"https://c.y.qq.com/soso/fcgi-bin/search_for_qq_cp?format=json&p=1&n=5&w=Nameless%20Name"];
        NSMutableURLRequest *guestReq = [NSMutableURLRequest requestWithURL:guestURL];
        guestReq.timeoutInterval = 6.0;
        [guestReq setValue:@"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
        [guestReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        NSDate *start = [NSDate date];
        [[session dataTaskWithRequest:guestReq
                    completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            double ms = -[start timeIntervalSinceNow] * 1000.0;
            if (error) {
                if (error.code == NSURLErrorTimedOut) {
                    guestResult = [NSString stringWithFormat:@"失效（超时，%.0f ms）", ms];
                } else {
                    guestResult = [NSString stringWithFormat:@"失效（%@，%.0f ms）",
                                   error.localizedDescription ?: @"网络错误", ms];
                }
            } else {
                NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                    ? [(NSHTTPURLResponse *)response statusCode] : 0;
                if (status < 200 || status >= 300) {
                    guestResult = [NSString stringWithFormat:@"失效（HTTP %ld，%.0f ms）", (long)status, ms];
                } else {
                    id root = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
                    id dataDict = [root isKindOfClass:[NSDictionary class]] ? root[@"data"] : nil;
                    id songDict = [dataDict isKindOfClass:[NSDictionary class]] ? dataDict[@"song"] : nil;
                    NSArray *list = [songDict isKindOfClass:[NSDictionary class]] ? songDict[@"list"] : nil;
                    if ([list isKindOfClass:[NSArray class]] && list.count > 0) {
                        guestResult = [NSString stringWithFormat:@"有效（返回 %lu 条，%.0f ms）",
                                       (unsigned long)list.count, ms];
                    } else {
                        guestResult = [NSString stringWithFormat:@"失效（返回 0 条，%.0f ms）", ms];
                    }
                }
            }
            dispatch_group_leave(group);
        }] resume];
    }

    // 2. Test logged-in u.y.qq.com DoSearchForQQMusicDesktop endpoint
    if (cookie.length == 0) {
        loginResult = @"未填写（请同时填写 uin 和 qm_keyst）";
    } else {
        dispatch_group_enter(group);
        NSMutableURLRequest *loginReq = TLQQSessionDesktopSearchRequest(@"Nameless Name", 5, cookie, 6.0);
        NSDate *start = [NSDate date];
        [[session dataTaskWithRequest:loginReq
                    completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            double ms = -[start timeIntervalSinceNow] * 1000.0;
            if (error) {
                if (error.code == NSURLErrorTimedOut) {
                    loginResult = [NSString stringWithFormat:@"失效（超时，%.0f ms）", ms];
                } else {
                    loginResult = [NSString stringWithFormat:@"失效（%@，%.0f ms）",
                                   error.localizedDescription ?: @"网络错误", ms];
                }
            } else {
                NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                    ? [(NSHTTPURLResponse *)response statusCode] : 0;
                if (status < 200 || status >= 300) {
                    loginResult = [NSString stringWithFormat:@"失效（HTTP %ld，%.0f ms）", (long)status, ms];
                } else {
                    id root = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
                    NSInteger topCode = NSIntegerMin;
                    NSInteger reqCode = NSIntegerMin;
                    NSArray *songs = TLQQSessionDesktopSearchSongsFromJSON(root, &topCode, &reqCode);
                    if (songs.count > 0) {
                        loginResult = [NSString stringWithFormat:@"有效（返回 %lu 条，%.0f ms）",
                                       (unsigned long)songs.count, ms];
                    } else if (reqCode == 2001) {
                        loginResult = [NSString stringWithFormat:@"失效（req.code=2001，Token 无效或已过期，%.0f ms）", ms];
                    } else if (topCode != 0 || reqCode != 0) {
                        loginResult = [NSString stringWithFormat:@"失效（code=%ld, req.code=%ld，%.0f ms）",
                                       (long)topCode, (long)reqCode, ms];
                    } else {
                        loginResult = [NSString stringWithFormat:@"失效（返回 0 条，%.0f ms）", ms];
                    }
                }
            }
            dispatch_group_leave(group);
        }] resume];
    }

    __weak typeof(self) weakSelf = self;
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        [session finishTasksAndInvalidate];
        weakSelf.testing = NO;
        [weakSelf.tableView reloadSections:[NSIndexSet indexSetWithIndex:3]
                          withRowAnimation:UITableViewRowAnimationNone];
        NSString *message = [NSString stringWithFormat:
            @"免登录接口（c.y.qq.com）：\n%@\n\n已登录接口（u.y.qq.com）：\n%@",
            guestResult, loginResult];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"QQ Music 接口测试结果"
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [weakSelf presentViewController:alert animated:YES completion:nil];
    });
}

- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)save {
    [self.view endEditing:YES];
    NSError *error = nil;
    if (!TLQQSessionSaveCredentials(self.loginSwitch.isOn,
                                    self.fields[0].text ?: @"",
                                    self.fields[1].text ?: @"",
                                    &error)) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法保存"
                                                                       message:error.localizedDescription
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好"
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end
