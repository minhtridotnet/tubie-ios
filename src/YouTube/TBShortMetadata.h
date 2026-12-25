#import "TBModels.h"

static inline NSUInteger TBShortPageSize(BOOL pad)
{
    return pad ? 18 : 9;
}

static inline NSArray *TBShortPage(NSMutableArray *buffer, NSUInteger count)
{
    NSRange range = NSMakeRange(0, MIN(buffer.count, count));
    NSArray *page = [buffer subarrayWithRange:range];
    [buffer removeObjectsInRange:range];
    return page;
}

static inline NSString *TBShortCountText(NSDictionary *renderer)
{
    NSDictionary *overlay = renderer[@"overlayMetadata"];
    if (![overlay isKindOfClass:[NSDictionary class]]) overlay = nil;
    for (id node in @[renderer[@"shortViewCountText"] ?: @{}, renderer[@"viewCountText"] ?: @{},
                      overlay[@"secondaryText"] ?: @{}, renderer[@"secondaryText"] ?: @{}]) {
        if ([node isKindOfClass:[NSString class]] && [node length]) return node;
        if (![node isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *text = node;
        NSString *value = text[@"content"] ?: text[@"simpleText"];
        if ([value isKindOfClass:[NSString class]] && value.length) return value;
        NSArray *runs = text[@"runs"];
        if (![runs isKindOfClass:[NSArray class]]) continue;
        NSMutableString *joined = [NSMutableString string];
        for (NSDictionary *run in runs) {
            if ([run isKindOfClass:[NSDictionary class]] && [run[@"text"] isKindOfClass:[NSString class]])
                [joined appendString:run[@"text"]];
        }
        if (joined.length) return joined;
    }
    return nil;
}

// Keep known counts across pages and between the two Shorts sources.
void TBApplyShortCounts(NSArray *items);
