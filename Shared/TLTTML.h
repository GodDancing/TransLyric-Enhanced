#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, TLInjectionStrategy) {
    TLInjectionStrategySameP = 0,
    TLInjectionStrategyNewP,
    TLInjectionStrategyText,
    TLInjectionStrategyTranslations,
};

typedef NS_ENUM(NSInteger, TLTranslationStyle) {
    TLTranslationStylePlain = 0,
    TLTranslationStyleSmall,
    TLTranslationStyleGray,
    TLTranslationStyleBackground,
    TLTranslationStyleLineWordBGLine,
    TLTranslationStyleLineWordBG,
};

typedef NS_ENUM(NSInteger, TLTranslationType) {
    TLTranslationTypeSubtitle = 0,
    TLTranslationTypeReplacement,
    TLTranslationTypeNone,
};

@interface TLTTML : NSObject

/// Original paragraph text and start times, for validating translation releases.
+ (NSArray<NSDictionary *> *)originalLineEvidenceInTTML:(NSString *)ttml;

/// Converts official Chinese metadata translations to the existing bilingual
/// text layout, preserving the original paragraphs and timed word spans.
+ (nullable NSString *)inlineOfficialChineseTranslationsInTTML:(NSString *)ttml
                                                        style:(TLTranslationStyle)style;

/// Reads the root xml:lang attribute. Returns nil when the TTML cannot be parsed.
+ (nullable NSString *)languageFromTTML:(NSString *)ttml;

/// YES when root timing is "Word" and at least one non-x-bg `<span>` has `begin`.
+ (BOOL)isWordTimedTTML:(NSString *)ttml;

/// Rewrites the TTML by injecting `placeholder` according to `strategy`.
/// Returns nil when parsing or serialization fails.
+ (nullable NSString *)injectPlaceholderIntoTTML:(NSString *)ttml
                                        strategy:(TLInjectionStrategy)strategy
                                     placeholder:(NSString *)placeholder
                                           style:(TLTranslationStyle)style
                                            type:(TLTranslationType)type;

/// Rewrites the TTML with one translation per non-credit `<p>` in document
/// order. `translations` may contain NSNull entries for lines without a
/// translation; those lines are left untouched.
+ (nullable NSString *)injectTranslationsIntoTTML:(NSString *)ttml
                                         strategy:(TLInjectionStrategy)strategy
                                     translations:(NSArray *)translations
                                            style:(TLTranslationStyle)style
                                             type:(TLTranslationType)type;

/// Start time of every non-credit `<p>` in document order, in seconds.
/// Entries are -1 when the paragraph has no `begin` attribute. The order
/// matches the translation array expected by `injectTranslationsIntoTTML:`.
+ (NSArray<NSNumber *> *)lineStartTimesInTTML:(NSString *)ttml;

/// Cheap line count used for logging only.
+ (NSUInteger)lineCountForTTML:(NSString *)ttml;

/// Diagnostic only: one entry per `<p>`, holding the original text of its
/// `ttm:role="x-bg"` harmony span (empty string when the line has none).
+ (NSArray<NSString *> *)backgroundVocalTextsFromTTML:(NSString *)ttml;

@end

NS_ASSUME_NONNULL_END
