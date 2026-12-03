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

static void VerifyStrictNSXML(NSString *xml, NSString *context) {
    NSCAssert(xml.length > 0, @"%@: non-empty XML", context);
    NSData *data = [xml dataUsingEncoding:NSUTF8StringEncoding];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:data];
    BOOL ok = [parser parse];
    NSCAssert(ok && parser.parserError == nil, @"%@: strict NSXMLParser must succeed (err=%@)", context, parser.parserError);
}

static void TestEntityEscapingAndControlCharSanitization(void) {
    NSString *fixture =
        @"<tt xmlns='http://www.w3.org/ns/ttml' "
        @"xmlns:ttm='http://www.w3.org/ns/ttml#metadata' "
        @"xmlns:itunes='http://music.apple.com/lyric-ttml-internal' "
        @"xml:lang='ja' itunes:timing='Word'>"
        @"<head><metadata/></head>"
        @"<body><div>"
        @"<p itunes:key='L1' begin='1.0' end='4.0'>"
        @"<span begin='1.0' end='2.0'>Rock &amp; Roll </span>"
        @"<span begin='2.0' end='4.0'>(\u00A0echo &amp; cry\u00A0)</span>"
        @"</p>"
        @"<p itunes:key='L2' begin='5.0' end='8.0'>"
        @"<span ttm:role='x-bg' begin='5.0' end='8.0'>(Ah &amp;amp; Oh)</span>"
        @"</p>"
        @"<p itunes:key='L3' begin='9.0' end='12.0'>"
        @"<span>Line 3</span>"
        @"<span ttm:role='x-translation' xml:lang='en'>Old &amp; text</span>"
        @"</p>"
        @"</div></body></tt>";
    NSArray *translations = @[
        @"摇滚 &nbsp; 与哭泣 <tag> &\x01 结束",
        @"和声 & 译文 &nbsp; 保留",
        @"新 &nbsp; 译文\x02完成",
    ];
    TLTranslationStyle styles[] = {
        TLTranslationStylePlain,
        TLTranslationStyleGray,
        TLTranslationStyleBackground,
    };
    for (int i = 0; i < 3; i++) {
        NSString *out = [TLTTML injectTranslationsIntoTTML:fixture
                                                  strategy:TLInjectionStrategyText
                                              translations:translations
                                                     style:styles[i]
                                                      type:TLTranslationTypeSubtitle];
        VerifyStrictNSXML(out, [NSString stringWithFormat:@"style=%d", (int)styles[i]]);
        NSError *docErr = nil;
        NSXMLDocument *doc = [[NSXMLDocument alloc] initWithXMLString:out options:0 error:&docErr];
        NSCAssert(doc && !docErr, @"NSXMLDocument parse succeeded for style=%d: %@", (int)styles[i], docErr);
        NSArray *paragraphs = Nodes(doc, @"//*[local-name()='body']//*[local-name()='p']");
        NSCAssert(paragraphs.count == 3, @"3 paragraphs preserved");
        NSString *p0 = [paragraphs[0] stringValue];
        NSString *p1 = [paragraphs[1] stringValue];
        NSString *p2 = [paragraphs[2] stringValue];
        NSCAssert([p0 containsString:@"&nbsp;"] && [p0 containsString:@"<tag> & 结束"],
                  @"literal &nbsp;, <tag>, & preserved and \\x01 stripped (got %@)", p0);
        NSCAssert([p1 containsString:@"和声 & 译文 &nbsp; 保留"], @"x-bg style translation intact (got %@)", p1);
        NSCAssert([p2 containsString:@"新 &nbsp; 译文完成"], @"replaced existing translation intact (got %@)", p2);
        NSCAssert(![out containsString:@"\x01"] && ![out containsString:@"\x02"], @"illegal control chars stripped");
    }
    NSString *metaOut = [TLTTML injectTranslationsIntoTTML:fixture
                                                  strategy:TLInjectionStrategyTranslations
                                              translations:translations
                                                     style:TLTranslationStylePlain
                                                      type:TLTranslationTypeSubtitle];
    VerifyStrictNSXML(metaOut, @"strategy=translations");
    NSLog(@"PASS entity escaping (&nbsp;, &, <, >) and control-char sanitization across all styles");
}

static void TestLineTimedStyleDetectionAndModes(void) {
    NSString *lineTTML =
        @"<tt xmlns='http://www.w3.org/ns/ttml' "
        @"xmlns:ttm='http://www.w3.org/ns/ttml#metadata' "
        @"xmlns:itunes='http://music.apple.com/lyric-ttml-internal' "
        @"xml:lang='en' itunes:timing='Line'>"
        @"<head><metadata/></head>"
        @"<body><div>"
        @"<p itunes:key='L1' begin='8.227' end='10.027' ttm:agent='v1'>Let's go out and be wild</p>"
        @"<p itunes:key='L2' begin='10.105' end='15.022' ttm:agent='v1'>Do it while we can</p>"
        @"</div></body></tt>";
    NSString *wordTTML =
        @"<tt xmlns='http://www.w3.org/ns/ttml' "
        @"xmlns:itunes='http://music.apple.com/lyric-ttml-internal' "
        @"xml:lang='en' itunes:timing='Word'>"
        @"<head><metadata/></head>"
        @"<body><div>"
        @"<p itunes:key='L1' begin='1.0' end='3.0'><span begin='1.0' end='2.0'>Hello </span><span begin='2.0' end='3.0'>world</span></p>"
        @"</div></body></tt>";

    NSCAssert(![TLTTML isWordTimedTTML:lineTTML], @"Line TTML should not be detected as word-timed");
    NSCAssert([TLTTML isWordTimedTTML:wordTTML], @"Word TTML with timed span should be detected as word-timed");

    NSArray *translations = @[@"尽情放肆吧", [NSNull null]];

    NSString *lineModeOut = [TLTTML injectTranslationsIntoTTML:lineTTML
                                                      strategy:TLInjectionStrategyText
                                                  translations:translations
                                                         style:TLTranslationStyleLineWordBGLine
                                                          type:TLTranslationTypeSubtitle];
    VerifyStrictNSXML(lineModeOut, @"LineWordBGLine");
    NSCAssert([TLTTML isWordTimedTTML:lineModeOut], @"LineWordBGLine promotes output to word-timed TTML");
    NSXMLDocument *lineDoc = [[NSXMLDocument alloc] initWithXMLString:lineModeOut options:0 error:NULL];
    NSArray *lineParas = Nodes(lineDoc, @"//*[local-name()='body']//*[local-name()='p']");
    NSCAssert(lineParas.count == 2, @"LineWordBGLine preserves 2 paragraphs");
    NSCAssert([[[lineParas[0] attributeForName:@"begin"] stringValue] isEqualToString:@"8.227"] &&
              [[[lineParas[0] attributeForName:@"end"] stringValue] isEqualToString:@"10.027"],
              @"LineWordBGLine keeps original paragraph begin/end");
    NSArray *lineP0TimedSpans = Nodes(lineParas[0], @"./*[local-name()='span' and @begin and @end and not(@*[local-name()='role']='x-bg')]");
    NSArray *lineP1TimedSpans = Nodes(lineParas[1], @"./*[local-name()='span' and @begin and @end and not(@*[local-name()='role']='x-bg')]");
    NSCAssert(lineP0TimedSpans.count == 1 &&
              [[lineP0TimedSpans[0] stringValue] isEqualToString:@"Let's go out and be wild"] &&
              [[[lineP0TimedSpans[0] attributeForName:@"begin"] stringValue] isEqualToString:@"6.227"] &&
              [[[lineP0TimedSpans[0] attributeForName:@"end"] stringValue] isEqualToString:@"6.237"],
              @"LineWordBGLine sets 2s pre-start [begin-2.0, begin-1.99] on translated primary span");
    NSCAssert(lineP1TimedSpans.count == 1 &&
              [[lineP1TimedSpans[0] stringValue] isEqualToString:@"Do it while we can"] &&
              [[[lineP1TimedSpans[0] attributeForName:@"begin"] stringValue] isEqualToString:@"8.105"] &&
              [[[lineP1TimedSpans[0] attributeForName:@"end"] stringValue] isEqualToString:@"8.115"],
              @"LineWordBGLine sets 2s pre-start [begin-2.0, begin-1.99] on untranslated primary span");
    NSArray *lineP0BGInner = Nodes(lineParas[0], @"./*[local-name()='span' and @*[local-name()='role']='x-bg']/*[local-name()='span']");
    NSCAssert(lineP0BGInner.count == 1 &&
              [[lineP0BGInner[0] stringValue] isEqualToString:@"尽情放肆吧"] &&
              [[[lineP0BGInner[0] attributeForName:@"begin"] stringValue] isEqualToString:@"6.227"] &&
              [[[lineP0BGInner[0] attributeForName:@"end"] stringValue] isEqualToString:@"6.237"],
              @"LineWordBGLine sets 2s pre-start [begin-2.0, begin-1.99] on x-bg inner span");
    NSCAssert(Nodes(lineParas[1], @"./*[local-name()='span' and @*[local-name()='role']='x-bg']").count == 0,
              @"LineWordBGLine does not inject empty x-bg on untranslated line");

    NSString *wordBGOut = [TLTTML injectTranslationsIntoTTML:lineTTML
                                                    strategy:TLInjectionStrategyText
                                                translations:translations
                                                       style:TLTranslationStyleLineWordBG
                                                        type:TLTranslationTypeSubtitle];
    VerifyStrictNSXML(wordBGOut, @"LineWordBG");
    NSCAssert([TLTTML isWordTimedTTML:wordBGOut], @"LineWordBG promotes output to word-timed TTML");
    NSXMLDocument *wordBGDoc = [[NSXMLDocument alloc] initWithXMLString:wordBGOut options:0 error:NULL];
    NSArray *wordBGParas = Nodes(wordBGDoc, @"//*[local-name()='body']//*[local-name()='p']");
    NSCAssert(wordBGParas.count == 2, @"LineWordBG preserves 2 paragraphs");
    NSArray *p0TimedSpans = Nodes(wordBGParas[0], @"./*[local-name()='span' and @begin and @end and not(@*[local-name()='role']='x-bg')]");
    NSArray *p1TimedSpans = Nodes(wordBGParas[1], @"./*[local-name()='span' and @begin and @end and not(@*[local-name()='role']='x-bg')]");
    NSCAssert(p0TimedSpans.count == 1 &&
              [[p0TimedSpans[0] stringValue] isEqualToString:@"Let's go out and be wild"] &&
              [[[p0TimedSpans[0] attributeForName:@"begin"] stringValue] isEqualToString:@"8.227"] &&
              [[[p0TimedSpans[0] attributeForName:@"end"] stringValue] isEqualToString:@"10.027"],
              @"LineWordBG wraps translated line primary text with full [begin, end]");
    NSCAssert(p1TimedSpans.count == 1 &&
              [[p1TimedSpans[0] stringValue] isEqualToString:@"Do it while we can"] &&
              [[[p1TimedSpans[0] attributeForName:@"begin"] stringValue] isEqualToString:@"10.105"] &&
              [[[p1TimedSpans[0] attributeForName:@"end"] stringValue] isEqualToString:@"15.022"],
              @"LineWordBG also wraps untranslated line primary text with full [begin, end]");
    NSArray *p0BGInner = Nodes(wordBGParas[0], @"./*[local-name()='span' and @*[local-name()='role']='x-bg']/*[local-name()='span']");
    NSArray *p1BGSpans = Nodes(wordBGParas[1], @"./*[local-name()='span' and @*[local-name()='role']='x-bg']");
    NSCAssert(p0BGInner.count == 1 &&
              [[p0BGInner[0] stringValue] isEqualToString:@"尽情放肆吧"] &&
              [[[p0BGInner[0] attributeForName:@"begin"] stringValue] isEqualToString:@"8.227"] &&
              [[[p0BGInner[0] attributeForName:@"end"] stringValue] isEqualToString:@"10.027"],
              @"LineWordBG injects x-bg translation span with full [begin, end]");
    NSCAssert(p1BGSpans.count == 0, @"LineWordBG does not inject empty x-bg on untranslated line");

    NSLog(@"PASS line-timed detection, LineWordBGLine, and LineWordBG modes");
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
        TestEntityEscapingAndControlCharSanitization();
        TestLineTimedStyleDetectionAndModes();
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
