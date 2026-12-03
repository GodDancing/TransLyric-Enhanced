#import <Foundation/Foundation.h>
#import <Preferences/PSListController.h>

@interface lycRootListController : PSListController

+ (void)writePreferenceUpdates:(NSDictionary<NSString *, id> *)updates;

@end
