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

static NSArray *TBMediaPreviewURLs(NSDictionary *image)
{
    id sources = image[@"sources"] ?: image[@"thumbnails"];
    NSArray *list = [sources isKindOfClass:[NSArray class]] ? sources : @[];
    NSMutableArray *candidates = [NSMutableArray array];
    for (id object in list) {
        NSDictionary *source = TBMediaDictionary(object);
        NSString *url = TBMediaURL(source[@"url"]);
        if (!url.length) continue;
        double size = MAX(TBMediaDimension(source[@"width"]), TBMediaDimension(source[@"height"]));
        if (!size) size = INFINITY;
        if (size <= 1024 || !isfinite(size)) [candidates addObject:@{@"url":url, @"size":@(size)}];
    }
    [candidates sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"size"] compare:b[@"size"]];
    }];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSDictionary *candidate in candidates) if (![urls containsObject:candidate[@"url"]]) [urls addObject:candidate[@"url"]];
    NSString *direct = TBMediaURL(image[@"url"]);
    if (direct && ![urls containsObject:direct]) [urls addObject:direct];
    return urls;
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
    NSArray *stills = TBMediaPreviewURLs(still), *motion = TBMediaPreviewURLs(animated);
    NSMutableArray *urls = [NSMutableArray array];
    if (stills.count) [urls addObject:stills[0]];
    if (motion.count && ![urls containsObject:motion[0]]) [urls addObject:motion[0]];
    for (NSString *url in [stills arrayByAddingObjectsFromArray:motion]) if (![urls containsObject:url]) [urls addObject:url];
    NSString *direct = TBMediaURL(attachment[@"imageUrl"]);
    if (direct && ![urls containsObject:direct]) [urls addObject:direct];
    if (urls.count > 3) [urls removeObjectsInRange:NSMakeRange(3, urls.count - 3)];
    NSString *name = nil;
    for (NSDictionary *node in @[attachment, still ?: @{}, animated ?: @{}]) {
        for (NSString *key in @[@"accessibilityText", @"accessibilityLabel", @"altText", @"gifName", @"title", @"name", @"description"]) {
            name = TBMediaText(node[key]);
            if (name.length) break;
        }
        if (!name.length) name = TBMediaText(TBMediaDictionary(node[@"accessibility"])[@"accessibilityData"]) ?: TBMediaText(node[@"accessibility"]);
        if (name.length) break;
    }
    return @{@"url": urls.count ? urls[0] : @"", @"urls": urls, @"animatedURLs": motion, @"name": name ?: @""};
}
