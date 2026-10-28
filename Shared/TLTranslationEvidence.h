#import <Foundation/Foundation.h>
/// A small duration mismatch is only eligible after exact title/artist/version
/// checks. This second gate compares original lyric text and its timeline.
BOOL TLTranslationEvidenceMatches(NSArray<NSDictionary *> *reference,
                                   NSArray<NSDictionary *> *candidate);
