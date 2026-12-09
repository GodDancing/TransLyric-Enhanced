#import "TLTranslationEvidence.h"
#include <math.h>

static NSString *TLEvidenceText(NSString *text) {
    if (![text isKindOfClass:NSString.class]) return @"";
    NSString *folded = [[text precomposedStringWithCompatibilityMapping] stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                                                locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    return [[folded componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]
            componentsJoinedByString:@""];
}
BOOL TLTranslationEvidenceMatches(NSArray<NSDictionary *> *reference, NSArray<NSDictionary *> *candidate) {
    if (reference.count < 4 || candidate.count < 4) return NO;
    NSMutableArray<NSNumber *> *offsets = [NSMutableArray array];
    NSUInteger cursor = 0, eligible = 0;
    for (NSDictionary *line in reference) {
        NSString *text = TLEvidenceText(line[@"text"]);
        double time = [line[@"time"] doubleValue];
        if (text.length < 4 || time < 0) continue;
        eligible++;
        for (NSUInteger i = cursor; i < candidate.count; i++) {
            NSDictionary *other = candidate[i];
            double delta = [other[@"time"] doubleValue] - time;
            if (fabs(delta) > 2.5) continue;
            // Platforms often split one Apple paragraph into two or three
            // lines. Require the entire concatenated original text to match;
            // matching just a common phrase is insufficient evidence.
            NSMutableString *joined = [NSMutableString string];
            BOOL found = NO;
            for (NSUInteger j = i; j < MIN(i + 3, candidate.count); j++) {
                [joined appendString:TLEvidenceText(candidate[j][@"text"])];
                if ([text isEqual:joined]) {
                    [offsets addObject:@(delta)];
                    cursor = j + 1;
                    found = YES;
                    break;
                }
                if (joined.length >= text.length) break;
            }
            if (found) break;
        }
    }
    if (offsets.count < 4 || offsets.count < eligible * 0.65) return NO;
    NSArray *sorted = [offsets sortedArrayUsingSelector:@selector(compare:)];
    double median = [sorted[sorted.count / 2] doubleValue];
    NSUInteger consistent = 0;
    for (NSNumber *offset in offsets) if (fabs(offset.doubleValue - median) <= 0.8) consistent++;
    return consistent >= offsets.count * 0.85;
}

typedef struct {
    NSUInteger kana;
    NSUInteger hangul;
    NSUInteger han;
    NSUInteger cyrillic;
    NSUInteger latin;
    NSUInteger total;
} TLScriptProfile;

static TLScriptProfile TLCollectScriptProfile(NSArray<NSDictionary *> *lines) {
    TLScriptProfile p = {0, 0, 0, 0, 0, 0};
    for (NSDictionary *line in lines) {
        NSString *text = [line isKindOfClass:NSDictionary.class] ? line[@"text"] : nil;
        if (![text isKindOfClass:NSString.class] || text.length == 0) continue;
        NSUInteger len = text.length;
        for (NSUInteger i = 0; i < len; i++) {
            unichar c = [text characterAtIndex:i];
            if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0x31F0 && c <= 0x31FF) ||
                (c >= 0xFF66 && c <= 0xFF9F)) {
                p.kana++;
                p.total++;
            } else if ((c >= 0xAC00 && c <= 0xD7AF) || (c >= 0x1100 && c <= 0x11FF) ||
                       (c >= 0x3130 && c <= 0x318F)) {
                p.hangul++;
                p.total++;
            } else if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)) {
                p.han++;
                p.total++;
            } else if (c >= 0x0400 && c <= 0x04FF) {
                p.cyrillic++;
                p.total++;
            } else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                       (c >= 0x00C0 && c <= 0x024F && c != 0x00D7 && c != 0x00F7)) {
                p.latin++;
                p.total++;
            }
        }
    }
    return p;
}

BOOL TLTranslationScriptCompatible(NSArray<NSDictionary *> *reference,
                                   NSArray<NSDictionary *> *candidate) {
    if (reference.count == 0 || candidate.count == 0) return YES;
    TLScriptProfile ref = TLCollectScriptProfile(reference);
    TLScriptProfile cand = TLCollectScriptProfile(candidate);
    if (ref.total < 24 || cand.total < 24) return YES;

    double refTotal = (double)ref.total;
    double candTotal = (double)cand.total;

    if (ref.kana >= 12 && (double)ref.kana / refTotal >= 0.15) {
        if (cand.kana < 3 || (double)cand.kana / candTotal < 0.03) return NO;
    }
    if (ref.hangul >= 12 && (double)ref.hangul / refTotal >= 0.15) {
        if (cand.hangul < 3 || (double)cand.hangul / candTotal < 0.03) return NO;
    }
    if (ref.cyrillic >= 12 && (double)ref.cyrillic / refTotal >= 0.15) {
        if (cand.cyrillic < 3 || (double)cand.cyrillic / candTotal < 0.03) return NO;
    }
    if (ref.han >= 12 && ref.kana == 0 && ref.hangul == 0 &&
        (double)ref.han / refTotal >= 0.25) {
        if (cand.han < 3 || (double)cand.han / candTotal < 0.05) return NO;
        if ((double)cand.kana / candTotal >= 0.20 ||
            (double)cand.hangul / candTotal >= 0.20) return NO;
    }
    if ((double)ref.latin / refTotal >= 0.85 &&
        (double)(ref.kana + ref.hangul + ref.han + ref.cyrillic) / refTotal < 0.05) {
        if ((double)cand.latin / candTotal < 0.25) return NO;
    }
    return YES;
}
