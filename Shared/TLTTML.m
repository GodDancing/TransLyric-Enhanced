#import "TLTTML.h"
#import "TLConstants.h"

#include <libxml/parser.h>
#include <libxml/tree.h>
#include <libxml/xpath.h>

typedef NSString * _Nullable (^TLTranslationProvider)(NSUInteger index, xmlNodePtr paragraph);

@interface TLTTML ()
+ (nullable NSString *)rewriteTTML:(NSString *)ttml
                          strategy:(TLInjectionStrategy)strategy
                          provider:(TLTranslationProvider)provider
                             style:(TLTranslationStyle)style
                              type:(TLTranslationType)type;
@end

static const xmlChar *kXMLLangNamespace = (const xmlChar *)"http://www.w3.org/XML/1998/namespace";
static const xmlChar *kITunesNamespace = (const xmlChar *)"http://music.apple.com/lyric-ttml-internal";

static void TLCopyProperty(xmlNodePtr from, xmlNodePtr to, const char *name) {
    xmlChar *value = xmlGetProp(from, (const xmlChar *)name);
    if (value) {
        xmlSetProp(to, (const xmlChar *)name, value);
        xmlFree(value);
    }
}

static void TLRemoveXMLID(xmlDocPtr doc, xmlNodePtr node) {
    xmlNsPtr xmlNs = xmlSearchNsByHref(doc, node, kXMLLangNamespace);
    if (xmlNs) {
        xmlUnsetNsProp(node, xmlNs, (const xmlChar *)"id");
    }
}

static NSString *TLSanitizeXMLText(NSString *text) {
    if (text.length == 0) {
        return text ?: @"";
    }
    NSMutableString *clean = nil;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        BOOL illegal = (c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) ||
                       c == 0xFFFE || c == 0xFFFF;
        if (illegal) {
            if (!clean) {
                clean = [[text substringToIndex:i] mutableCopy];
            }
        } else if (clean) {
            [clean appendFormat:@"%C", c];
        }
    }
    return clean ?: text;
}

static void TLSetNodeTextContent(xmlNodePtr node, NSString *text) {
    if (!node) {
        return;
    }
    NSString *sanitized = TLSanitizeXMLText(text);
    const char *utf8 = sanitized.UTF8String ?: "";
    if (node->type == XML_TEXT_NODE) {
        xmlNodeSetContent(node, (const xmlChar *)utf8);
        return;
    }
    xmlNodePtr child = node->children;
    while (child) {
        xmlNodePtr next = child->next;
        xmlUnlinkNode(child);
        xmlFreeNode(child);
        child = next;
    }
    if (sanitized.length > 0) {
        // Use xmlNewText rather than xmlNodeSetContent so "&" and entity-like
        // tokens (e.g. "&nbsp;") are written as literal text, never parsed as XML entities.
        xmlNodePtr textNode = xmlNewText((const xmlChar *)utf8);
        if (textNode) {
            xmlAddChild(node, textNode);
        }
    }
}

static BOOL TLNodeIsBackgroundVocal(xmlNodePtr node) {
    for (xmlAttrPtr attr = node->properties; attr; attr = attr->next) {
        if (xmlStrcmp(attr->name, (const xmlChar *)"role") == 0) {
            xmlChar *value = xmlNodeListGetString(node->doc, attr->children, 1);
            BOOL isBackground = value && xmlStrcmp(value, (const xmlChar *)"x-bg") == 0;
            if (value) {
                xmlFree(value);
            }
            return isBackground;
        }
    }
    return NO;
}

/// Pick the last non-background-vocal span so the translation is not written
/// into an existing `ttm:role="x-bg"` harmony span.
static BOOL TLNodeIsTranslationSpan(xmlNodePtr node) {
    if (!node || node->type != XML_ELEMENT_NODE ||
        xmlStrcmp(node->name, (const xmlChar *)"span") != 0) {
        return NO;
    }
    for (xmlAttrPtr attr = node->properties; attr; attr = attr->next) {
        if (xmlStrcmp(attr->name, (const xmlChar *)"role") == 0) {
            xmlChar *value = xmlNodeListGetString(node->doc, attr->children, 1);
            BOOL translation = value &&
                xmlStrcmp(value, (const xmlChar *)"x-translation") == 0;
            if (value) {
                xmlFree(value);
            }
            return translation;
        }
    }
    return NO;
}

/// Finds an existing x-translation span at any depth.
static xmlNodePtr TLFindTranslationSpanRecursive(xmlNodePtr node) {
    for (xmlNodePtr child = node->children; child; child = child->next) {
        if (child->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (TLNodeIsTranslationSpan(child)) {
            return child;
        }
        xmlNodePtr nested = TLFindTranslationSpanRecursive(child);
        if (nested) {
            return nested;
        }
    }
    return NULL;
}

static NSString *TLTranslationSpanLanguage(xmlNodePtr span) {
    xmlChar *lang = xmlGetNsProp(span, (const xmlChar *)"lang",
                                 kXMLLangNamespace);
    NSString *result = lang
        ? [NSString stringWithUTF8String:(const char *)lang] : nil;
    if (lang) {
        xmlFree(lang);
    }
    return result ?: @"";
}

/// True when the paragraph already carries a non-empty translation span
/// (AMLL TTML and some Apple lyric streams do). Kept for reference; the
/// rewrite path now uses language-aware replacement.
__attribute__((unused))
static BOOL TLParagraphHasTranslation(xmlNodePtr paragraph) {
    for (xmlNodePtr child = paragraph->children; child; child = child->next) {
        if (!TLNodeIsTranslationSpan(child)) {
            continue;
        }
        xmlChar *content = xmlNodeGetContent(child);
        BOOL present = NO;
        if (content) {
            for (const xmlChar *p = content; *p; p++) {
                if (*p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') {
                    present = YES;
                    break;
                }
            }
            xmlFree(content);
        }
        if (present) {
            return YES;
        }
    }
    return NO;
}

/// Apple/AMLL metadata spans (x-translation, x-roman, ...) are not vocal
/// text and must never receive an injected translation.
static BOOL TLNodeHasMetadataRole(xmlNodePtr node) {
    for (xmlAttrPtr attr = node->properties; attr; attr = attr->next) {
        if (xmlStrcmp(attr->name, (const xmlChar *)"role") == 0) {
            xmlChar *value = xmlNodeListGetString(node->doc, attr->children, 1);
            BOOL metadata = value && xmlStrncmp(value, (const xmlChar *)"x-", 2) == 0;
            if (value) {
                xmlFree(value);
            }
            return metadata;
        }
    }
    return NO;
}

static xmlNodePtr TLFindInjectionTarget(xmlNodePtr paragraph) {
    xmlNodePtr lastNonBackground = NULL;
    for (xmlNodePtr child = paragraph->children; child; child = child->next) {
        if (child->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (xmlStrcmp(child->name, (const xmlChar *)"span") != 0) {
            continue;
        }
        if (!TLNodeIsBackgroundVocal(child) && !TLNodeHasMetadataRole(child)) {
            lastNonBackground = child;
        }
    }
    return lastNonBackground ?: paragraph;
}

/// Returns the paragraph's existing harmony lane, or NULL when the line has
/// no original background vocal.
static xmlNodePtr TLFindBackgroundVocalSpan(xmlNodePtr paragraph) {
    for (xmlNodePtr child = paragraph->children; child; child = child->next) {
        if (child->type == XML_ELEMENT_NODE &&
            xmlStrcmp(child->name, (const xmlChar *)"span") == 0 &&
            TLNodeIsBackgroundVocal(child)) {
            return child;
        }
    }
    return NULL;
}

static BOOL TLIsWhitespaceTextNode(xmlNodePtr node) {
    if (!node || node->type != XML_TEXT_NODE || !node->content) {
        return NO;
    }
    for (const xmlChar *p = node->content; *p; p++) {
        if (*p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') {
            return NO;
        }
    }
    return YES;
}

/// Removes formatting whitespace at the edges of a node so the outer
/// parenthesis wrapper really is the first/last character of its content.
static void TLTrimEdgeWhitespace(xmlNodePtr parent) {
    while (parent->children && TLIsWhitespaceTextNode(parent->children)) {
        xmlNodePtr node = parent->children;
        xmlUnlinkNode(node);
        xmlFreeNode(node);
    }
    while (parent->last && TLIsWhitespaceTextNode(parent->last)) {
        xmlNodePtr node = parent->last;
        xmlUnlinkNode(node);
        xmlFreeNode(node);
    }
}

static void TLCollectTextNodes(xmlNodePtr node, NSMutableArray<NSValue *> *out) {
    for (xmlNodePtr child = node->children; child; child = child->next) {
        if (child->type == XML_TEXT_NODE && child->content) {
            [out addObject:[NSValue valueWithPointer:child]];
        } else if (child->type == XML_ELEMENT_NODE) {
            TLCollectTextNodes(child, out);
        }
    }
}

static BOOL TLIsWhitespaceCharacter(unichar c) {
    return [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:c];
}

/// Apple displays a harmony lane without the parentheses that wrap its
/// authored text. Once the translation is appended after them the parser can
/// no longer remove the closing one, so remove both here.
static void TLStripOuterHarmonyParens(xmlNodePtr bgSpan) {
    NSMutableArray<NSValue *> *nodes = [NSMutableArray array];
    TLCollectTextNodes(bgSpan, nodes);

    for (NSValue *value in nodes) {
        xmlNodePtr node = (xmlNodePtr)value.pointerValue;
        if (!node->content) {
            continue;
        }
        NSString *text = [NSString stringWithUTF8String:(const char *)node->content];
        if (!text) {
            continue;
        }
        NSUInteger index = 0;
        while (index < text.length &&
               TLIsWhitespaceCharacter([text characterAtIndex:index])) {
            index++;
        }
        if (index >= text.length) {
            continue;
        }
        unichar c = [text characterAtIndex:index];
        if (c == '(' || c == 0xFF08) {
            NSMutableString *mut = [text mutableCopy];
            [mut deleteCharactersInRange:NSMakeRange(index, 1)];
            TLSetNodeTextContent(node, mut);
        }
        break;
    }

    for (NSValue *value in [nodes reverseObjectEnumerator]) {
        xmlNodePtr node = (xmlNodePtr)value.pointerValue;
        if (!node->content) {
            continue;
        }
        NSString *text = [NSString stringWithUTF8String:(const char *)node->content];
        if (!text) {
            continue;
        }
        NSInteger index = (NSInteger)text.length - 1;
        while (index >= 0 &&
               TLIsWhitespaceCharacter([text characterAtIndex:(NSUInteger)index])) {
            index--;
        }
        if (index < 0) {
            continue;
        }
        unichar c = [text characterAtIndex:(NSUInteger)index];
        if (c == ')' || c == 0xFF09) {
            NSMutableString *mut = [text mutableCopy];
            [mut deleteCharactersInRange:NSMakeRange((NSUInteger)index, 1)];
            TLSetNodeTextContent(node, mut);
        }
        break;
    }
}

/// Credit/metadata lines such as "创作者：Night to Lie" are not lyrics and
/// must not receive a translation.
static BOOL TLParagraphLooksLikeCredit(xmlNodePtr paragraph) {
    xmlChar *content = xmlNodeGetContent(paragraph);
    if (!content) {
        return NO;
    }
    NSString *text = [NSString stringWithUTF8String:(const char *)content];
    xmlFree(content);
    if (text.length == 0) {
        return NO;
    }
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    static NSArray<NSString *> *prefixes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[
            @"创作者", @"作词", @"作詞", @"作曲", @"编曲", @"編曲", @"制作", @"製作",
            @"词：", @"詞：", @"曲：",
            @"Written by", @"Songwriter", @"Composer", @"Lyricist",
            @"Produced by", @"Lyrics by", @"Music by",
            @"작사", @"작곡", @"편곡",
        ];
    });
    for (NSString *prefix in prefixes) {
        if ([trimmed hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

static xmlNodePtr TLMakeSpan(xmlDocPtr doc, xmlNodePtr paragraph, NSString *placeholder) {
    xmlNodePtr span = xmlNewDocNode(doc, paragraph->ns, (const xmlChar *)"span", NULL);
    if (!span) {
        return NULL;
    }
    xmlNsPtr xmlNs = xmlSearchNsByHref(doc, paragraph, kXMLLangNamespace);
    if (xmlNs) {
        xmlSetNsProp(span, xmlNs, (const xmlChar *)"lang", (const xmlChar *)"zh-Hans");
    }
    TLCopyProperty(paragraph, span, "begin");
    TLCopyProperty(paragraph, span, "end");

    NSString *sanitized = TLSanitizeXMLText(placeholder);
    xmlNodePtr text = xmlNewText((const xmlChar *)(sanitized.UTF8String ?: ""));
    if (text) {
        xmlAddChild(span, text);
    }
    return span;
}

// MARK: - Apple Music style translations (<head><metadata>)

static xmlNodePtr TLFindChildByLocalName(xmlNodePtr parent, const char *name) {
    for (xmlNodePtr child = parent->children; child; child = child->next) {
        if (child->type == XML_ELEMENT_NODE &&
            xmlStrcmp(child->name, (const xmlChar *)name) == 0) {
            return child;
        }
    }
    return NULL;
}

static xmlChar *TLGetAttributeByLocalName(xmlNodePtr node, const char *localName) {
    for (xmlAttrPtr attr = node->properties; attr; attr = attr->next) {
        if (xmlStrcmp(attr->name, (const xmlChar *)localName) == 0) {
            return xmlNodeListGetString(node->doc, attr->children, 1);
        }
    }
    return NULL;
}

/// "00:12.345" / "01:02:03.5" -> seconds. Returns -1 for a missing value.
static double TLClockSeconds(NSString *clock) {
    if (clock.length == 0) {
        return -1;
    }
    double seconds = 0;
    for (NSString *part in [clock componentsSeparatedByString:@":"]) {
        seconds = seconds * 60.0 + part.doubleValue;
    }
    return seconds;
}

static NSString *TLFormatClockSeconds(double seconds) {
    if (seconds < 0) {
        seconds = 0;
    }
    long long totalMillis = llround(seconds * 1000.0);
    long long hours = totalMillis / 3600000LL;
    long long rem = totalMillis % 3600000LL;
    long long minutes = rem / 60000LL;
    long long secsMillis = rem % 60000LL;
    double secs = (double)secsMillis / 1000.0;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%lld:%02lld:%06.3f", hours, minutes, secs];
    }
    if (minutes > 0) {
        return [NSString stringWithFormat:@"%lld:%06.3f", minutes, secs];
    }
    return [NSString stringWithFormat:@"%.3f", secs];
}

static void TLPreStartSpanRange(const xmlChar *beginAttr, const xmlChar *endAttr,
                                  NSString **outBegin, NSString **outEnd) {
    if (!beginAttr || beginAttr[0] == '\0') {
        if (outBegin) *outBegin = nil;
        if (outEnd) *outEnd = nil;
        return;
    }
    NSString *beginStr = [NSString stringWithUTF8String:(const char *)beginAttr];
    double b = TLClockSeconds(beginStr);
    if (b < 0) {
        if (outBegin) *outBegin = beginStr;
        if (outEnd) *outEnd = beginStr;
        return;
    }
    double e = -1;
    if (endAttr && endAttr[0] != '\0') {
        e = TLClockSeconds([NSString stringWithUTF8String:(const char *)endAttr]);
    }
    NSString *preBegin = nil;
    NSString *preEnd = nil;
    if (b >= 2.0) {
        preBegin = TLFormatClockSeconds(b - 2.0);
        preEnd = TLFormatClockSeconds(b - 1.99);
    } else if (b > 0.01) {
        preBegin = @"0.000";
        preEnd = @"0.001";
    } else {
        preBegin = @"0.000";
        preEnd = TLFormatClockSeconds((e > 0.001) ? MIN(e, 0.001) : 0.001);
    }
    if (outBegin) *outBegin = preBegin;
    if (outEnd) *outEnd = preEnd;
}

static BOOL TLParagraphHasTimedWordSpan(xmlNodePtr paragraph) {
    if (!paragraph) {
        return NO;
    }
    for (xmlNodePtr child = paragraph->children; child; child = child->next) {
        if (child->type != XML_ELEMENT_NODE ||
            xmlStrcmp(child->name, (const xmlChar *)"span") != 0) {
            continue;
        }
        if (TLNodeIsBackgroundVocal(child) || TLNodeHasMetadataRole(child)) {
            continue;
        }
        xmlChar *begin = TLGetAttributeByLocalName(child, "begin");
        BOOL hasBegin = (begin && begin[0] != '\0');
        if (begin) {
            xmlFree(begin);
        }
        if (hasBegin) {
            return YES;
        }
    }
    return NO;
}

static void TLPromoteDocToWordTiming(xmlDocPtr doc, xmlNodeSetPtr paragraphs,
                                     BOOL instantLineHighlight) {
    if (!doc) {
        return;
    }
    xmlNodePtr root = xmlDocGetRootElement(doc);
    if (root) {
        xmlNsPtr itunesNs = xmlSearchNsByHref(doc, root, kITunesNamespace);
        if (!itunesNs) {
            itunesNs = xmlNewNs(root, kITunesNamespace, (const xmlChar *)"itunes");
        }
        if (itunesNs) {
            xmlUnsetProp(root, (const xmlChar *)"timing");
            xmlSetNsProp(root, itunesNs, (const xmlChar *)"timing",
                         (const xmlChar *)"Word");
        }
    }
    if (!paragraphs) {
        return;
    }
    for (int i = 0; i < paragraphs->nodeNr; i++) {
        xmlNodePtr paragraph = paragraphs->nodeTab[i];
        if (!paragraph || paragraph->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (TLParagraphLooksLikeCredit(paragraph) ||
            TLParagraphHasTimedWordSpan(paragraph)) {
            continue;
        }
        xmlChar *begin = TLGetAttributeByLocalName(paragraph, "begin");
        xmlChar *end = TLGetAttributeByLocalName(paragraph, "end");
        BOOL hasTiming = (begin && begin[0] != '\0' && end && end[0] != '\0');
        if (!hasTiming) {
            if (begin) xmlFree(begin);
            if (end) xmlFree(end);
            continue;
        }

        NSMutableArray<NSValue *> *childrenToWrap = [NSMutableArray array];
        for (xmlNodePtr child = paragraph->children; child; child = child->next) {
            if (child->type == XML_ELEMENT_NODE &&
                xmlStrcmp(child->name, (const xmlChar *)"span") == 0 &&
                (TLNodeIsBackgroundVocal(child) || TLNodeHasMetadataRole(child))) {
                continue;
            }
            [childrenToWrap addObject:[NSValue valueWithPointer:child]];
        }

        if (childrenToWrap.count > 0) {
            xmlNodePtr wordSpan = xmlNewDocNode(doc, paragraph->ns,
                                                (const xmlChar *)"span", NULL);
            if (wordSpan) {
                if (instantLineHighlight) {
                    NSString *preBegin = nil;
                    NSString *preEnd = nil;
                    TLPreStartSpanRange(begin, end, &preBegin, &preEnd);
                    xmlSetProp(wordSpan, (const xmlChar *)"begin",
                               (const xmlChar *)(preBegin.UTF8String ?: (const char *)begin));
                    xmlSetProp(wordSpan, (const xmlChar *)"end",
                               (const xmlChar *)(preEnd.UTF8String ?: (const char *)end));
                } else {
                    xmlSetProp(wordSpan, (const xmlChar *)"begin", begin);
                    xmlSetProp(wordSpan, (const xmlChar *)"end", end);
                }
                for (NSValue *val in childrenToWrap) {
                    xmlNodePtr child = (xmlNodePtr)val.pointerValue;
                    xmlUnlinkNode(child);
                    xmlAddChild(wordSpan, child);
                }
                if (paragraph->children) {
                    xmlAddPrevSibling(paragraph->children, wordSpan);
                } else {
                    xmlAddChild(paragraph, wordSpan);
                }
            }
        }
        xmlFree(begin);
        xmlFree(end);
    }
}

static xmlNodePtr TLEnsureITunesMetadata(xmlDocPtr doc) {
    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    if (!context) {
        return NULL;
    }

    xmlNodePtr node = NULL;
    xmlNodePtr metadata = NULL;

    xmlXPathObjectPtr result = xmlXPathEvalExpression(
        (const xmlChar *)"//*[local-name()='iTunesMetadata']", context);
    if (result && result->nodesetval && result->nodesetval->nodeNr > 0) {
        node = result->nodesetval->nodeTab[0];
    }
    if (result) {
        xmlXPathFreeObject(result);
    }
    if (node) {
        xmlXPathFreeContext(context);
        return node;
    }

    result = xmlXPathEvalExpression((const xmlChar *)"//*[local-name()='metadata']", context);
    if (result && result->nodesetval && result->nodesetval->nodeNr > 0) {
        metadata = result->nodesetval->nodeTab[0];
    }
    if (result) {
        xmlXPathFreeObject(result);
    }

    if (!metadata) {
        result = xmlXPathEvalExpression((const xmlChar *)"//*[local-name()='head']", context);
        if (result && result->nodesetval && result->nodesetval->nodeNr > 0) {
            xmlNodePtr head = result->nodesetval->nodeTab[0];
            metadata = xmlNewDocNode(doc, head->ns, (const xmlChar *)"metadata", NULL);
            if (metadata) {
                xmlAddChild(head, metadata);
            }
        }
        if (result) {
            xmlXPathFreeObject(result);
        }
    }
    xmlXPathFreeContext(context);

    if (!metadata) {
        return NULL;
    }

    xmlNsPtr ns = xmlSearchNsByHref(doc, metadata,
                                    (const xmlChar *)"http://music.apple.com/lyric-ttml-internal");
    if (!ns) {
        ns = xmlNewNs(metadata,
                      (const xmlChar *)"http://music.apple.com/lyric-ttml-internal", NULL);
    }
    node = xmlNewDocNode(doc, ns, (const xmlChar *)"iTunesMetadata", NULL);
    if (node) {
        xmlAddChild(metadata, node);
    }
    return node;
}

static xmlNodePtr TLEnsureTranslations(xmlDocPtr doc) {
    xmlNodePtr meta = TLEnsureITunesMetadata(doc);
    if (!meta) {
        return NULL;
    }
    xmlNodePtr translations = TLFindChildByLocalName(meta, "translations");
    if (!translations) {
        translations = xmlNewDocNode(doc, meta->ns, (const xmlChar *)"translations", NULL);
        if (translations) {
            xmlAddChild(meta, translations);
        }
    }
    return translations;
}

static xmlNsPtr TLEnsureStyleNamespace(xmlDocPtr doc, xmlNodePtr node) {
    xmlNsPtr ns = xmlSearchNsByHref(doc, node,
                                    (const xmlChar *)"http://www.w3.org/ns/ttml#styling");
    if (!ns) {
        xmlNodePtr root = xmlDocGetRootElement(doc);
        ns = xmlNewNs(root, (const xmlChar *)"http://www.w3.org/ns/ttml#styling",
                      (const xmlChar *)"tts");
    }
    return ns;
}

static void TLApplyTranslationStyle(xmlDocPtr doc, xmlNodePtr node,
                                    TLTranslationStyle style) {
    if (style != TLTranslationStyleSmall && style != TLTranslationStyleGray) {
        return;
    }
    xmlNsPtr ttsNs = TLEnsureStyleNamespace(doc, node);
    if (!ttsNs) {
        return;
    }
    xmlSetNsProp(node, ttsNs, (const xmlChar *)"fontSize", (const xmlChar *)"75%");
    if (style == TLTranslationStyleGray) {
        xmlSetNsProp(node, ttsNs, (const xmlChar *)"color", (const xmlChar *)"#8E8E93");
    }
}

static xmlNodePtr TLEnsureTranslationBlock(xmlDocPtr doc, xmlNodePtr translations,
                                           const char *language,
                                           TLTranslationStyle style,
                                           TLTranslationType type) {
    for (xmlNodePtr child = translations->children; child; child = child->next) {
        if (child->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (xmlStrcmp(child->name, (const xmlChar *)"translation") != 0) {
            continue;
        }
        xmlChar *lang = xmlGetNsProp(child, (const xmlChar *)"lang", kXMLLangNamespace);
        if (lang && xmlStrcmp(lang, (const xmlChar *)language) == 0) {
            xmlFree(lang);
            TLApplyTranslationStyle(doc, child, style);
            return child;
        }
        if (lang) {
            xmlFree(lang);
        }
    }

    xmlNodePtr block = xmlNewDocNode(doc, translations->ns,
                                     (const xmlChar *)"translation", NULL);
    if (!block) {
        return NULL;
    }
    xmlNsPtr xmlNs = xmlSearchNsByHref(doc, block, kXMLLangNamespace);
    if (!xmlNs) {
        xmlNs = xmlNewNs(block, kXMLLangNamespace, (const xmlChar *)"xml");
    }
    if (xmlNs) {
        xmlSetNsProp(block, xmlNs, (const xmlChar *)"lang", (const xmlChar *)language);
    }
    if (type == TLTranslationTypeSubtitle) {
        xmlSetProp(block, (const xmlChar *)"type", (const xmlChar *)"subtitle");
    } else if (type == TLTranslationTypeReplacement) {
        xmlSetProp(block, (const xmlChar *)"type", (const xmlChar *)"replacement");
    }
    xmlAddChild(translations, block);
    TLApplyTranslationStyle(doc, block, style);
    return block;
}

static void TLSetTranslationText(xmlDocPtr doc, xmlNodePtr block,
                                 const char *key, NSString *text,
                                 TLTranslationStyle style) {
    for (xmlNodePtr child = block->children; child; child = child->next) {
        if (child->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (xmlStrcmp(child->name, (const xmlChar *)"text") != 0) {
            continue;
        }
        xmlChar *forAttr = xmlGetProp(child, (const xmlChar *)"for");
        if (forAttr && xmlStrcmp(forAttr, (const xmlChar *)key) == 0) {
            TLSetNodeTextContent(child, text);
            TLApplyTranslationStyle(doc, child, style);
            xmlFree(forAttr);
            return;
        }
        if (forAttr) {
            xmlFree(forAttr);
        }
    }

    xmlNodePtr textNode = xmlNewDocNode(doc, block->ns, (const xmlChar *)"text", NULL);
    if (!textNode) {
        return;
    }
    xmlSetProp(textNode, (const xmlChar *)"for", (const xmlChar *)key);
    TLSetNodeTextContent(textNode, text);
    xmlAddChild(block, textNode);
    TLApplyTranslationStyle(doc, textNode, style);
}

@implementation TLTTML

+ (NSArray<NSDictionary *> *)originalLineEvidenceInTTML:(NSString *)ttml {
    NSData *data = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return @[];
    xmlDocPtr doc = xmlReadMemory(data.bytes, (int)data.length, "reference.ttml", NULL, XML_PARSE_NONET);
    if (!doc) return @[];
    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    xmlXPathObjectPtr result = context ? xmlXPathEvalExpression((const xmlChar *)
        "//*[local-name()='body']//*[local-name()='p']", context) : NULL;
    NSMutableArray *lines = [NSMutableArray array];
    if (result && result->nodesetval) {
        for (int i = 0; i < result->nodesetval->nodeNr; i++) {
            xmlNodePtr p = result->nodesetval->nodeTab[i];
            if (TLParagraphLooksLikeCredit(p)) continue;
            xmlChar *text = xmlNodeGetContent(p);
            xmlChar *begin = TLGetAttributeByLocalName(p, "begin");
            if (text && begin) [lines addObject:@{
                @"text":[NSString stringWithUTF8String:(const char *)text] ?: @"",
                @"time":@(TLClockSeconds([NSString stringWithUTF8String:(const char *)begin]))}];
            if (text) xmlFree(text);
            if (begin) xmlFree(begin);
        }
    }
    if (result) xmlXPathFreeObject(result);
    if (context) xmlXPathFreeContext(context);
    xmlFreeDoc(doc);
    return lines;
}

+ (NSString *)inlineOfficialChineseTranslationsInTTML:(NSString *)ttml
                                                style:(TLTranslationStyle)style {
    NSData *input = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!input.length) return nil;
    xmlDocPtr doc = xmlReadMemory(input.bytes, (int)input.length, "official.ttml", NULL,
                                 XML_PARSE_NONET);
    if (!doc) return nil;
    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    if (!context) { xmlFreeDoc(doc); return nil; }
    xmlXPathObjectPtr blocks = xmlXPathEvalExpression((const xmlChar *)
        "/*[local-name()='tt']/*[local-name()='head']//*[local-name()='translations']/*[local-name()='translation']", context);
    NSMutableDictionary<NSString *, NSString *> *byKey = [NSMutableDictionary dictionary];
    if (blocks && blocks->nodesetval) {
        for (int i = 0; i < blocks->nodesetval->nodeNr; i++) {
            xmlNodePtr block = blocks->nodesetval->nodeTab[i];
            xmlChar *lang = xmlGetNsProp(block, (const xmlChar *)"lang", kXMLLangNamespace);
            NSString *language = lang ? [[NSString stringWithUTF8String:(const char *)lang] lowercaseString] : @"";
            if (lang) xmlFree(lang);
            if (![language hasPrefix:@"zh-hans"] && ![language isEqual:@"zh-cn"] && ![language isEqual:@"zh"]) continue;
            for (xmlNodePtr node = block->children; node; node = node->next) {
                if (node->type != XML_ELEMENT_NODE || xmlStrcmp(node->name, (const xmlChar *)"text")) continue;
                xmlChar *key = xmlGetProp(node, (const xmlChar *)"for");
                xmlChar *text = xmlNodeGetContent(node);
                if (key && text) {
                    NSString *value = [NSString stringWithUTF8String:(const char *)text];
                    if ([value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
                        byKey[[NSString stringWithUTF8String:(const char *)key]] = value;
                    }
                }
                if (key) xmlFree(key);
                if (text) xmlFree(text);
            }
        }
    }
    if (blocks) xmlXPathFreeObject(blocks);
    // iOS 16 can select the metadata translation as its display text. Remove
    // this alternative after extracting it, then use the proven text layout.
    xmlXPathObjectPtr wrappers = xmlXPathEvalExpression((const xmlChar *)
        "/*[local-name()='tt']/*[local-name()='head']//*[local-name()='translations']", context);
    if (wrappers && wrappers->nodesetval) {
        for (int i = wrappers->nodesetval->nodeNr - 1; i >= 0; i--) {
            xmlNodePtr node = wrappers->nodesetval->nodeTab[i];
            xmlUnlinkNode(node);
            xmlFreeNode(node);
        }
    }
    if (wrappers) xmlXPathFreeObject(wrappers);
    xmlXPathFreeContext(context);
    xmlChar *memory = NULL;
    int size = 0;
    xmlDocDumpMemory(doc, &memory, &size);
    xmlFreeDoc(doc);
    NSString *base = memory && size > 0 ? [[NSString alloc] initWithBytes:memory
        length:(NSUInteger)size encoding:NSUTF8StringEncoding] : nil;
    if (memory) xmlFree(memory);
    if (!base.length || !byKey.count) return nil;
    __block NSUInteger matched = 0;
    NSString *output = [self rewriteTTML:base strategy:TLInjectionStrategyText
        provider:^NSString *(NSUInteger index, xmlNodePtr paragraph) {
            xmlChar *key = TLGetAttributeByLocalName(paragraph, "key");
            NSString *value = key ? byKey[[NSString stringWithUTF8String:(const char *)key]] : nil;
            if (key) xmlFree(key);
            if (value.length) matched++;
            return value;
        } style:style type:TLTranslationTypeSubtitle];
    return matched > 0 ? output : nil;
}

+ (NSString *)languageFromTTML:(NSString *)ttml {
    if (ttml.length == 0) {
        return nil;
    }
    static NSRegularExpression *regex;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"xml:lang\\s*=\\s*[\"']([^\"']+)[\"']"
                                                          options:0
                                                            error:nil];
    });
    NSTextCheckingResult *match = [regex firstMatchInString:ttml options:0 range:NSMakeRange(0, ttml.length)];
    if (!match) {
        return nil;
    }
    return [ttml substringWithRange:[match rangeAtIndex:1]];
}

+ (BOOL)isWordTimedTTML:(NSString *)ttml {
    if (ttml.length == 0) {
        return NO;
    }
    NSData *utf8 = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8.length == 0) {
        return NO;
    }
    xmlDocPtr doc = xmlReadMemory((const char *)utf8.bytes, (int)utf8.length,
                                  "timing.ttml", NULL,
                                  XML_PARSE_NONET | XML_PARSE_RECOVER);
    if (!doc) {
        return NO;
    }
    xmlNodePtr root = xmlDocGetRootElement(doc);
    BOOL timingIsWord = NO;
    if (root) {
        xmlChar *timing = TLGetAttributeByLocalName(root, "timing");
        if (timing) {
            NSString *val = [NSString stringWithUTF8String:(const char *)timing];
            timingIsWord = ([val caseInsensitiveCompare:@"word"] == NSOrderedSame);
            xmlFree(timing);
        }
    }
    if (!timingIsWord) {
        xmlFreeDoc(doc);
        return NO;
    }

    BOOL hasTimedWordSpan = NO;
    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    xmlXPathObjectPtr result = context
        ? xmlXPathEvalExpression((const xmlChar *)"//*[local-name()='p']", context)
        : NULL;
    if (result && result->nodesetval) {
        for (int i = 0; i < result->nodesetval->nodeNr; i++) {
            if (TLParagraphHasTimedWordSpan(result->nodesetval->nodeTab[i])) {
                hasTimedWordSpan = YES;
                break;
            }
        }
    }
    if (result) xmlXPathFreeObject(result);
    if (context) xmlXPathFreeContext(context);
    xmlFreeDoc(doc);
    return hasTimedWordSpan;
}

+ (NSUInteger)lineCountForTTML:(NSString *)ttml {
    if (ttml.length == 0) {
        return 0;
    }
    NSUInteger count = 0;
    NSRange search = NSMakeRange(0, ttml.length);
    while (search.length > 0) {
        // Match "<p " or "<p>" so "<profile>" is not counted.
        NSRange withSpace = [ttml rangeOfString:@"<p " options:0 range:search];
        NSRange withClose = [ttml rangeOfString:@"<p>" options:0 range:search];
        NSRange found;
        if (withSpace.location == NSNotFound) {
            found = withClose;
        } else if (withClose.location == NSNotFound) {
            found = withSpace;
        } else {
            found = withSpace.location <= withClose.location ? withSpace : withClose;
        }
        if (found.location == NSNotFound) {
            break;
        }
        count++;
        NSUInteger next = NSMaxRange(found);
        search = NSMakeRange(next, ttml.length - next);
    }
    return count;
}

+ (NSArray<NSNumber *> *)lineStartTimesInTTML:(NSString *)ttml {
    if (ttml.length == 0) {
        return @[];
    }
    NSData *utf8 = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) {
        return @[];
    }
    xmlDocPtr doc = xmlReadMemory((const char *)utf8.bytes, (int)utf8.length,
                                  "lyrics.ttml", NULL,
                                  XML_PARSE_NONET | XML_PARSE_RECOVER);
    if (!doc) {
        return @[];
    }
    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    if (!context) {
        xmlFreeDoc(doc);
        return @[];
    }
    xmlXPathObjectPtr result = xmlXPathEvalExpression(
        (const xmlChar *)"//*[local-name()='p']", context);
    if (!result || !result->nodesetval) {
        if (result) {
            xmlXPathFreeObject(result);
        }
        xmlXPathFreeContext(context);
        xmlFreeDoc(doc);
        return @[];
    }

    NSMutableArray<NSNumber *> *times = [NSMutableArray array];
    xmlNodeSetPtr set = result->nodesetval;
    for (int i = 0; i < set->nodeNr; i++) {
        xmlNodePtr paragraph = set->nodeTab[i];
        if (!paragraph || paragraph->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (TLParagraphLooksLikeCredit(paragraph)) {
            continue;
        }
        xmlChar *begin = TLGetAttributeByLocalName(paragraph, "begin");
        NSString *clock = begin ? [NSString stringWithUTF8String:(const char *)begin] : nil;
        if (begin) {
            xmlFree(begin);
        }
        [times addObject:@(TLClockSeconds(clock))];
    }

    xmlXPathFreeObject(result);
    xmlXPathFreeContext(context);
    xmlFreeDoc(doc);
    return times;
}

+ (NSArray<NSString *> *)backgroundVocalTextsFromTTML:(NSString *)ttml {
    if (ttml.length == 0) {
        return @[];
    }
    NSData *utf8 = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) {
        return @[];
    }
    xmlDocPtr doc = xmlReadMemory((const char *)utf8.bytes, (int)utf8.length,
                                  "lyrics.ttml", NULL,
                                  XML_PARSE_NONET | XML_PARSE_RECOVER);
    if (!doc) {
        return @[];
    }

    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    if (!context) {
        xmlFreeDoc(doc);
        return @[];
    }
    xmlXPathObjectPtr result = xmlXPathEvalExpression(
        (const xmlChar *)"//*[local-name()='p']", context);
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    if (result && result->nodesetval) {
        for (int i = 0; i < result->nodesetval->nodeNr; i++) {
            xmlNodePtr paragraph = result->nodesetval->nodeTab[i];
            xmlNodePtr bgSpan = paragraph ? TLFindBackgroundVocalSpan(paragraph) : NULL;
            NSString *text = @"";
            if (bgSpan) {
                xmlChar *content = xmlNodeGetContent(bgSpan);
                if (content) {
                    NSString *decoded = [NSString stringWithUTF8String:(const char *)content];
                    if (decoded) {
                        text = decoded;
                    }
                    xmlFree(content);
                }
            }
            [texts addObject:text];
        }
    }
    if (result) {
        xmlXPathFreeObject(result);
    }
    xmlXPathFreeContext(context);
    xmlFreeDoc(doc);
    return texts;
}

+ (NSString *)injectPlaceholderIntoTTML:(NSString *)ttml
                               strategy:(TLInjectionStrategy)strategy
                            placeholder:(NSString *)placeholder
                                  style:(TLTranslationStyle)style
                                   type:(TLTranslationType)type {
    if (ttml.length == 0 || placeholder.length == 0) {
        return nil;
    }
    return [self rewriteTTML:ttml
                    strategy:strategy
                    provider:^NSString * _Nullable(NSUInteger index, xmlNodePtr paragraph) {
        return placeholder;
    }
                       style:style
                        type:type];
}

+ (NSString *)injectTranslationsIntoTTML:(NSString *)ttml
                                strategy:(TLInjectionStrategy)strategy
                            translations:(NSArray *)translations
                                   style:(TLTranslationStyle)style
                                    type:(TLTranslationType)type {
    if (ttml.length == 0 || translations.count == 0) {
        return nil;
    }
    return [self rewriteTTML:ttml
                    strategy:strategy
                    provider:^NSString * _Nullable(NSUInteger index, xmlNodePtr paragraph) {
        if (index >= translations.count) {
            return nil;
        }
        id value = translations[index];
        return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
    }
                       style:style
                        type:type];
}

+ (NSString *)rewriteTTML:(NSString *)ttml
                 strategy:(TLInjectionStrategy)strategy
                 provider:(TLTranslationProvider)provider
                    style:(TLTranslationStyle)style
                     type:(TLTranslationType)type {
    if (ttml.length == 0) {
        return nil;
    }
    NSData *utf8 = [ttml dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) {
        return nil;
    }

    xmlDocPtr doc = xmlReadMemory((const char *)utf8.bytes, (int)utf8.length,
                                  "lyrics.ttml", NULL,
                                  XML_PARSE_NONET | XML_PARSE_RECOVER);
    if (!doc) {
        return nil;
    }

    xmlXPathContextPtr context = xmlXPathNewContext(doc);
    if (!context) {
        xmlFreeDoc(doc);
        return nil;
    }

    xmlXPathObjectPtr result = xmlXPathEvalExpression(
        (const xmlChar *)"//*[local-name()='p']", context);
    if (!result || !result->nodesetval) {
        if (result) {
            xmlXPathFreeObject(result);
        }
        xmlXPathFreeContext(context);
        xmlFreeDoc(doc);
        return nil;
    }

    xmlNodeSetPtr set = result->nodesetval;

    if (strategy == TLInjectionStrategyText &&
        (style == TLTranslationStyleLineWordBG ||
         style == TLTranslationStyleLineWordBGLine)) {
        TLPromoteDocToWordTiming(doc, set, style == TLTranslationStyleLineWordBGLine);
    }

    xmlNodePtr translationBlocks[3] = {NULL, NULL, NULL};
    static const char *translationLanguages[3] = {"zh-Hans-CN", "zh-Hans", "zh-CN"};
    if (strategy == TLInjectionStrategyTranslations) {
        xmlNodePtr translations = TLEnsureTranslations(doc);
        if (!translations) {
            xmlXPathFreeObject(result);
            xmlXPathFreeContext(context);
            xmlFreeDoc(doc);
            return nil;
        }
        for (int i = 0; i < 3; i++) {
            translationBlocks[i] = TLEnsureTranslationBlock(doc, translations,
                                                            translationLanguages[i],
                                                            style, type);
            if (!translationBlocks[i]) {
                xmlXPathFreeObject(result);
                xmlXPathFreeContext(context);
                xmlFreeDoc(doc);
                return nil;
            }
        }
    }

    NSUInteger translationIndex = 0;
    NSUInteger totalParagraphs = 0;
    NSUInteger creditSkipped = 0;
    NSUInteger existingSkipped = 0;
    NSUInteger injected = 0;
    NSUInteger emptyTranslation = 0;
    for (int i = 0; i < set->nodeNr; i++) {
        xmlNodePtr paragraph = set->nodeTab[i];
        if (!paragraph || paragraph->type != XML_ELEMENT_NODE) {
            continue;
        }
        totalParagraphs++;
        if (TLParagraphLooksLikeCredit(paragraph)) {
            creditSkipped++;
            continue;
        }
        xmlNodePtr existingTranslation = TLFindTranslationSpanRecursive(paragraph);
        if (existingTranslation) {
            NSString *existingLanguage = TLTranslationSpanLanguage(existingTranslation);
            BOOL targetLanguage = [[existingLanguage lowercaseString] hasPrefix:@"zh"];
            if (targetLanguage) {
                translationIndex++;
                existingSkipped++;
                continue;
            }
            // Apple sometimes ships a translation span in a language the UI
            // does not display. Replace it with the provider translation
            // instead of treating the line as already translated.
            NSString *translation = provider(translationIndex, paragraph);
            translationIndex++;
            if (translation.length == 0) {
                xmlUnlinkNode(existingTranslation);
                xmlFreeNode(existingTranslation);
                emptyTranslation++;
                continue;
            }
            xmlNsPtr xmlNs = xmlSearchNsByHref(doc, paragraph, kXMLLangNamespace);
            if (xmlNs) {
                xmlSetNsProp(existingTranslation, xmlNs, (const xmlChar *)"lang",
                             (const xmlChar *)"zh-Hans-CN");
            }
            TLSetNodeTextContent(existingTranslation, translation);
            injected++;
            continue;
        }
        NSString *translation = provider(translationIndex, paragraph);
        translationIndex++;
        if (translation.length == 0) {
            emptyTranslation++;
            continue;
        }

        switch (strategy) {
            case TLInjectionStrategySameP: {
                xmlNodePtr span = TLMakeSpan(doc, paragraph, translation);
                if (span) {
                    xmlAddChild(paragraph, span);
                }
                break;
            }
            case TLInjectionStrategyNewP: {
                xmlNodePtr clone = xmlCopyNode(paragraph, 1);
                if (!clone) {
                    break;
                }
                TLRemoveXMLID(doc, clone);
                while (clone->children) {
                    xmlNodePtr child = clone->children;
                    xmlUnlinkNode(child);
                    xmlFreeNode(child);
                }
                xmlNodePtr span = TLMakeSpan(doc, paragraph, translation);
                if (span) {
                    xmlAddChild(clone, span);
                }
                xmlAddNextSibling(paragraph, clone);
                break;
            }
            case TLInjectionStrategyText: {
                if (style == TLTranslationStyleBackground ||
                    style == TLTranslationStyleLineWordBG ||
                    style == TLTranslationStyleLineWordBGLine) {
                    // All translations live in the harmony lane:
                    //   - existing harmony: strip the authored outer
                    //     parentheses (Apple's normal display omits them),
                    //     then append a standalone newline and the translation.
                    //   - new lane: plain translation only, one line.
                    // The newline is a separate text node: iOS 16.5 drops a
                    // newline written inside a timed span's text.
                    xmlNodePtr bgSpan = TLFindBackgroundVocalSpan(paragraph);
                    BOOL created = NO;
                    if (!bgSpan) {
                        bgSpan = xmlNewDocNode(doc, paragraph->ns,
                                               (const xmlChar *)"span", NULL);
                        if (!bgSpan) {
                            break;
                        }
                        xmlNsPtr ttmNs = xmlSearchNsByHref(
                            doc, paragraph,
                            (const xmlChar *)"http://www.w3.org/ns/ttml#metadata");
                        if (!ttmNs) {
                            xmlNodePtr root = xmlDocGetRootElement(doc);
                            ttmNs = xmlNewNs(root,
                                             (const xmlChar *)"http://www.w3.org/ns/ttml#metadata",
                                             (const xmlChar *)"ttm");
                        }
                        if (ttmNs) {
                            xmlSetNsProp(bgSpan, ttmNs, (const xmlChar *)"role",
                                         (const xmlChar *)"x-bg");
                        }
                        created = YES;
                    } else {
                        // Apple displays the harmony lane without the
                        // parentheses that wrap its authored text. Strip them
                        // here: because the translation now follows them, the
                        // parser can no longer remove the closing one.
                        TLTrimEdgeWhitespace(bgSpan);
                        TLStripOuterHarmonyParens(bgSpan);
                    }

                    if (!created) {
                        xmlNodePtr newline = xmlNewText((const xmlChar *)"\n");
                        if (newline) {
                            xmlAddChild(bgSpan, newline);
                        }
                    }

                    xmlNodePtr inner = xmlNewDocNode(doc, paragraph->ns,
                                                     (const xmlChar *)"span", NULL);
                    if (inner) {
                        if (style == TLTranslationStyleLineWordBGLine) {
                            xmlChar *pBegin = TLGetAttributeByLocalName(paragraph, "begin");
                            xmlChar *pEnd = TLGetAttributeByLocalName(paragraph, "end");
                            NSString *preBegin = nil;
                            NSString *preEnd = nil;
                            TLPreStartSpanRange(pBegin, pEnd, &preBegin, &preEnd);
                            if (preBegin.length > 0 && preEnd.length > 0) {
                                xmlSetProp(inner, (const xmlChar *)"begin",
                                           (const xmlChar *)preBegin.UTF8String);
                                xmlSetProp(inner, (const xmlChar *)"end",
                                           (const xmlChar *)preEnd.UTF8String);
                            } else {
                                TLCopyProperty(paragraph, inner, "begin");
                                TLCopyProperty(paragraph, inner, "end");
                            }
                            if (pBegin) xmlFree(pBegin);
                            if (pEnd) xmlFree(pEnd);
                        } else {
                            TLCopyProperty(paragraph, inner, "begin");
                            TLCopyProperty(paragraph, inner, "end");
                        }
                        xmlNsPtr innerXmlNs = xmlSearchNsByHref(doc, paragraph,
                                                                kXMLLangNamespace);
                        if (innerXmlNs) {
                            xmlSetNsProp(inner, innerXmlNs, (const xmlChar *)"lang",
                                         (const xmlChar *)"zh-Hans-CN");
                        }
                        TLSetNodeTextContent(inner, translation);
                        xmlAddChild(bgSpan, inner);
                    }

                    if (created) {
                        xmlAddChild(paragraph, bgSpan);
                    }
                    break;
                }

                xmlNodePtr target = TLFindInjectionTarget(paragraph);

                xmlNodePtr newline = xmlNewText((const xmlChar *)"\n");
                if (newline) {
                    xmlAddChild(target, newline);
                }

                if (style == TLTranslationStylePlain) {
                    NSString *sanitized = TLSanitizeXMLText(translation);
                    xmlNodePtr node = xmlNewText((const xmlChar *)(sanitized.UTF8String ?: ""));
                    if (node) {
                        xmlAddChild(target, node);
                    }
                    break;
                }

                // Styled translation: a nested span after the newline.
                // No ttm:role here: iOS 16.5's renderer ignores translation
                // roles and the role can make the span disappear entirely.
                xmlNodePtr span = xmlNewDocNode(doc, target->ns, (const xmlChar *)"span", NULL);
                if (!span) {
                    break;
                }

                xmlNsPtr xmlNs = xmlSearchNsByHref(doc, target, kXMLLangNamespace);
                if (xmlNs) {
                    xmlSetNsProp(span, xmlNs, (const xmlChar *)"lang",
                                 (const xmlChar *)"zh-Hans-CN");
                }

                xmlNsPtr ttsNs = xmlSearchNsByHref(
                    doc, target, (const xmlChar *)"http://www.w3.org/ns/ttml#styling");
                if (!ttsNs) {
                    xmlNodePtr root = xmlDocGetRootElement(doc);
                    ttsNs = xmlNewNs(root, (const xmlChar *)"http://www.w3.org/ns/ttml#styling",
                                     (const xmlChar *)"tts");
                }
                if (ttsNs) {
                    xmlSetNsProp(span, ttsNs, (const xmlChar *)"fontSize",
                                 (const xmlChar *)"75%");
                    if (style == TLTranslationStyleGray) {
                        xmlSetNsProp(span, ttsNs, (const xmlChar *)"color",
                                     (const xmlChar *)"#8E8E93");
                    }
                }

                NSString *sanitized = TLSanitizeXMLText(translation);
                xmlNodePtr text = xmlNewText((const xmlChar *)(sanitized.UTF8String ?: ""));
                if (text) {
                    xmlAddChild(span, text);
                }
                xmlAddChild(target, span);
                break;
            }
            case TLInjectionStrategyTranslations: {
                xmlChar *key = TLGetAttributeByLocalName(paragraph, "key");
                if (key) {
                    for (int i = 0; i < 3; i++) {
                        if (translationBlocks[i]) {
                            TLSetTranslationText(doc, translationBlocks[i],
                                                 (const char *)key, translation,
                                                 style);
                        }
                    }
                    xmlFree(key);
                }
                break;
            }
        }
        injected++;
    }

    TLMatchTrace(@"inject total=%lu credit=%lu existing=%lu injected=%lu empty=%lu strategy=%d",
                 (unsigned long)totalParagraphs,
                 (unsigned long)creditSkipped,
                 (unsigned long)existingSkipped,
                 (unsigned long)injected,
                 (unsigned long)emptyTranslation,
                 (int)strategy);

    xmlXPathFreeObject(result);
    xmlXPathFreeContext(context);

    xmlChar *memory = NULL;
    int size = 0;
    xmlDocDumpMemory(doc, &memory, &size);
    xmlFreeDoc(doc);
    if (!memory || size <= 0) {
        if (memory) {
            xmlFree(memory);
        }
        return nil;
    }

    NSData *output = [NSData dataWithBytes:memory length:(NSUInteger)size];
    xmlFree(memory);
    return [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding];
}

@end
