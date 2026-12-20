#import <UIKit/UIKit.h>

@class TLSongCacheEntry;

NS_ASSUME_NONNULL_BEGIN

/// Manual translation search controller pushed from a cached song's detail page.
/// Shows the current Apple Music track as a pinned reference row (Section 0),
/// concurrently pre-loads high-match candidates from NetEase and QQ Music
/// (Section 1), and lets the user filter/search by source, inspect match rate
/// and optional lyric preview, and apply a translation without touching TTML.
@interface TLManualLyricSearchController : UIViewController

@property (nonatomic, copy, nullable) void (^onTranslationApplied)(void);

- (instancetype)initWithEntry:(TLSongCacheEntry *)entry;

@end

NS_ASSUME_NONNULL_END
