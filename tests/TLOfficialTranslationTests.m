#import <Foundation/Foundation.h>
#import "../Shared/TLTTML.h"

void TLMatchTrace(NSString *format, ...) {}

static NSArray *Nodes(NSXMLDocument *doc, NSString *query) {
    return [doc nodesForXPath:query error:NULL] ?: @[];
}

static void VerifyPreserved(NSString *input, NSString *output) {
    NSCAssert(output.length, @"bilingual TTML generated");
    NSXMLDocument *before = [[NSXMLDocument alloc] initWithXMLString:input options:0 error:NULL];
    NSXMLDocument *after = [[NSXMLDocument alloc] initWithXMLString:output options:0 error:NULL];
    NSString *query = @"//*[local-name()='body']//*[local-name()='span' and @begin and @end]";
    NSArray *oldWords = Nodes(before, query), *newWords = Nodes(after, query);
    NSCAssert(oldWords.count == newWords.count, @"original word span count preserved");
    for (NSUInteger i = 0; i < oldWords.count; i++) {
        NSXMLElement *old = oldWords[i], *new = newWords[i];
        NSCAssert([[old attributeForName:@"begin"].stringValue isEqual:[new attributeForName:@"begin"].stringValue] &&
                  [[old attributeForName:@"end"].stringValue isEqual:[new attributeForName:@"end"].stringValue], @"word timing preserved");
        NSCAssert([new.stringValue hasPrefix:old.stringValue], @"original word text preserved before appended translation");
    }
    NSCAssert(Nodes(before, @"//*[local-name()='body']//*[local-name()='p']").count ==
              Nodes(after, @"//*[local-name()='body']//*[local-name()='p']").count, @"original lyric paragraphs preserved");
    NSCAssert(!Nodes(after, @"//*[local-name()='head']//*[local-name()='translations']").count,
              @"metadata display alternative removed after extraction");
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSString *fixture = @"<tt xmlns='http://www.w3.org/ns/ttml' xmlns:am='http://music.apple.com/lyric-ttml-internal' xml:lang='en' am:timing='Word'><head><metadata><am:iTunesMetadata><translations><translation xml:lang='zh-Hans' type='replacement'><text for='L2'>第二行</text><text for='L1'>第一行</text></translation><translation xml:lang='fr'><text for='L1'>French</text></translation></translations><songwriters><songwriter>Author</songwriter></songwriters></am:iTunesMetadata></metadata></head><body><div><p am:key='L1' begin='1' end='3'><span begin='1' end='2'>Original </span><span begin='2' end='3'>one</span></p><p am:key='L2' begin='1' end='4'><span begin='1' end='4'>Other text</span></p><p am:key='L3' begin='5' end='6'><span begin='5' end='6'>Untranslated</span></p></div></body></tt>";
        NSString *output = [TLTTML inlineOfficialChineseTranslationsInTTML:fixture style:TLTranslationStylePlain];
        VerifyPreserved(fixture, output);
        NSXMLDocument *doc = [[NSXMLDocument alloc] initWithXMLString:output options:0 error:NULL];
        NSArray *paragraphs = Nodes(doc, @"//*[local-name()='body']//*[local-name()='p']");
        NSCAssert([[paragraphs[0] stringValue] isEqual:@"Original one\n第一行"], @"translation follows L1 despite reversed metadata order");
        NSCAssert([[paragraphs[1] stringValue] isEqual:@"Other text\n第二行"], @"same timestamp still maps by L2 identity");
        NSCAssert([[paragraphs[2] stringValue] isEqual:@"Untranslated"], @"missing translation leaves original unchanged");
        NSCAssert(Nodes(doc, @"//*[local-name()='songwriter']").count == 1, @"unrelated metadata retained");
        NSCAssert(![output containsString:@"French"], @"other language not injected");
        NSString *unmatched = [[fixture stringByReplacingOccurrencesOfString:@"for='L1'" withString:@"for='missing1'"]
            stringByReplacingOccurrencesOfString:@"for='L2'" withString:@"for='missing2'"];
        NSCAssert(![TLTTML inlineOfficialChineseTranslationsInTTML:unmatched style:TLTranslationStylePlain], @"unmatched IDs do not claim success");
        NSCAssert(![TLTTML inlineOfficialChineseTranslationsInTTML:@"<tt><body/></tt>" style:TLTranslationStylePlain], @"missing translation fails safely");
        NSLog(@"PASS official bilingual layout, line IDs, missing translations, original text and word timing");
        for (int i = 1; i < argc; i++) {
            NSData *data = [NSData dataWithContentsOfFile:@(argv[i])];
            NSDictionary *response = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
            NSString *ttml = [response[@"data"] firstObject][@"attributes"][@"ttmlLocalizations"];
            NSString *bilingual = [TLTTML inlineOfficialChineseTranslationsInTTML:ttml style:TLTranslationStylePlain];
            VerifyPreserved(ttml, bilingual);
            NSLog(@"PASS live response bilingual conversion sample=%d", i);
        }
    }
    return 0;
}
