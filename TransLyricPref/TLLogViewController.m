#import "TLLogViewController.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <unistd.h>

#import "../Shared/TLConstants.h"

@interface TLLogViewController ()
@property (nonatomic, strong) UITextView *textView;
@end

@implementation TLLogViewController

- (instancetype)initForContentSize:(CGSize)size {
    self = [super initForContentSize:size];
    if (self) {
        self.title = @"调试日志";
    }
    return self;
}

- (void)loadView {
    self.view = [[UIView alloc] initWithFrame:CGRectZero];

    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectZero];
    textView.editable = NO;
    textView.selectable = YES;
    textView.alwaysBounceVertical = YES;
    textView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:textView];
    [NSLayoutConstraint activateConstraints:@[
        [textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [textView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [textView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    self.textView = textView;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"调试日志";
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"刷新"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(refreshLog)],
        [[UIBarButtonItem alloc] initWithTitle:@"复制"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(copyLog)],
    ];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self loadFromDisk];
}

// MARK: - Data

- (NSString *)readLogFile {
    return TLReadLatestSnapshot();
}

- (void)loadFromDisk {
    NSString *text = [self readLogFile];
    self.textView.text = text.length > 0
        ? text
        : @"（暂无日志。先播放一首歌并打开歌词页，再点右上角「刷新」。）";
}

- (void)refreshLog {
    NSString *before = [self readLogFile];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)TLDumpNotification,
                                         NULL, NULL, YES);

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *result = nil;
        for (int i = 0; i < 12; i++) {
            usleep(150 * 1000);
            NSString *now = [self readLogFile];
            if (now.length > 0 && ![now isEqualToString:before ?: @""]) {
                result = now;
                break;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (result.length > 0) {
                weakSelf.textView.text = result;
            } else {
                weakSelf.textView.text = @"（未连接：Music 未运行，或总开关未打开，或当前没有新的 hook 事件。）";
            }
        });
    });
}

- (void)copyLog {
    NSString *text = self.textView.text ?: @"";
    [UIPasteboard generalPasteboard].string = text;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"已复制"
                                                                   message:[NSString stringWithFormat:@"%lu 字节",
                                                                            (unsigned long)[text lengthOfBytesUsingEncoding:NSUTF8StringEncoding]]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
