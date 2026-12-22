#import "TBCommentAttachment.h"
#import <math.h>

static NSDictionary *TBMediaDictionary(id object)
{
    return [object isKindOfClass:[NSDictionary class]] ? object : nil;
}

static NSString *TBMediaText(id object)
{
    if ([object isKindOfClass:[NSString class]]) {
        NSString *text = [object stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return text.length ? text : nil;
    }
    NSDictionary *value = TBMediaDictionary(object);
    for (NSString *key in @[@"simpleText", @"content", @"label", @"text"]) {
        id candidate = value[key];
        NSString *text = [candidate isKindOfClass:[NSString class]] ? TBMediaText(candidate) : nil;
        if (text.length) return text;
    }
    return nil;
}

static NSString *TBMediaURL(id object)
{
    NSString *text = TBMediaText(object);
    if ([text hasPrefix:@"//"]) text = [@"https:" stringByAppendingString:text];
    NSURL *url = text.length ? [NSURL URLWithString:text] : nil;
    if (!url.host.length || url.user.length || url.password.length || ![[url.scheme lowercaseString] isEqualToString:@"https"]) return nil;
    return text;
}

static double TBMediaDimension(id object)
{
    if (![object isKindOfClass:[NSNumber class]] && ![object isKindOfClass:[NSString class]]) return 0;
    double value = [object doubleValue];
    return isfinite(value) && value > 0 ? value : 0;
}

static NSString *TBMediaSmallestURL(NSDictionary *image)
{
    id sources = image[@"sources"] ?: image[@"thumbnails"];
    NSArray *list = [sources isKindOfClass:[NSArray class]] ? sources : @[];
    NSString *best = nil;
    double bestSize = INFINITY;
    for (id object in list) {
        NSDictionary *source = TBMediaDictionary(object);
        NSString *url = TBMediaURL(source[@"url"]);
        if (!url.length) continue;
        double size = MAX(TBMediaDimension(source[@"width"]), TBMediaDimension(source[@"height"]));
        if (!size) size = INFINITY;
        if (!best || size < bestSize) { best = url; bestSize = size; }
    }
    return best ?: TBMediaURL(image[@"url"]);
}

NSDictionary *TBCommentAttachmentMetadata(id object)
{
    NSDictionary *surface = TBMediaDictionary(object);
    NSDictionary *attachment = TBMediaDictionary(surface[@"imageAttachmentViewModel"]) ?:
        TBMediaDictionary(surface[@"commentImageAttachmentViewModel"]) ?: TBMediaDictionary(surface[@"imageAttachment"]) ?:
        TBMediaDictionary(surface[@"gifAttachment"]);
    if (!attachment) {
        if (!surface[@"tenorId"] || surface[@"tenorId"] == [NSNull null]) return nil;
        attachment = surface;
    }
    attachment = TBMediaDictionary(attachment[@"commentImageAttachmentViewModel"]) ?:
        TBMediaDictionary(attachment[@"commentImageAttachmentView"]) ?: attachment;
    NSDictionary *still = TBMediaDictionary(attachment[@"image"]);
    NSDictionary *animated = TBMediaDictionary(attachment[@"animatedImage"]);
    NSString *url = TBMediaSmallestURL(still) ?: TBMediaSmallestURL(animated) ?: TBMediaURL(attachment[@"imageUrl"]);
    NSString *name = nil;
    for (NSDictionary *node in @[attachment, still ?: @{}, animated ?: @{}]) {
        for (NSString *key in @[@"accessibilityText", @"accessibilityLabel", @"altText", @"gifName", @"title", @"name", @"description"]) {
            name = TBMediaText(node[key]);
            if (name.length) break;
        }
        if (!name.length) name = TBMediaText(TBMediaDictionary(node[@"accessibility"])[@"accessibilityData"]) ?: TBMediaText(node[@"accessibility"]);
        if (name.length) break;
    }
    return @{@"url": url ?: @"", @"name": name ?: @""};
}
