#import <Foundation/Foundation.h>
/// A small duration mismatch is only eligible after exact title/artist/version
/// checks. This second gate compares original lyric text and its timeline.
BOOL TLTranslationEvidenceMatches(NSArray<NSDictionary *> *reference,
                                   NSArray<NSDictionary *> *candidate);

/// Language-agnostic script-family consistency check between Apple's original
/// lyric lines and a candidate provider's original lyric lines. Rejects
/// cross-language covers (e.g. a Japanese/Korean/Chinese song matched to a
/// pure-English cover, or vice versa) while preserving mixed-language songs.
BOOL TLTranslationScriptCompatible(NSArray<NSDictionary *> *reference,
                                   NSArray<NSDictionary *> *candidate);
