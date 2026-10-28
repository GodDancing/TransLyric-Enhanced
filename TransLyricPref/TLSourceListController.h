#import <UIKit/UIKit.h>

@interface TLSourceListController : UIViewController <UITableViewDataSource, UITableViewDelegate>
- (instancetype)initWithSourceKey:(NSString *)sourceKey;
@end
