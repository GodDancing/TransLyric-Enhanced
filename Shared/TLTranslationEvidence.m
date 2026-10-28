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
