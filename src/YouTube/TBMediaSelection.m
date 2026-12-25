#import "TBMediaSelection.h"
#import <math.h>

static NSString *TBTrackString(id value)
{
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

static BOOL TBTrackContains(NSString *text, NSString *word)
{
    return [text rangeOfString:word options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static BOOL TBTrackFlag(id value)
{
    return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}

// The attribute list of an HLS tag: NAME=value,NAME="quoted, value"
static NSDictionary *TBParseAttributes(NSString *list)
{
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    NSUInteger i = 0, n = list.length;
    while (i < n) {
        while (i < n && ([list characterAtIndex:i] == ',' || [list characterAtIndex:i] == ' ')) i++;
        NSUInteger nameStart = i;
        while (i < n && [list characterAtIndex:i] != '=' && [list characterAtIndex:i] != ',') i++;
        if (i >= n || [list characterAtIndex:i] != '=') break;
        NSString *name = [[list substringWithRange:NSMakeRange(nameStart, i - nameStart)] uppercaseString];
        i++;
        NSString *value;
        if (i < n && [list characterAtIndex:i] == '"') {
            NSUInteger end = [list rangeOfString:@"\"" options:0 range:NSMakeRange(i + 1, n - i - 1)].location;
            if (end == NSNotFound) end = n;
            value = [list substringWithRange:NSMakeRange(i + 1, end - i - 1)];
            i = MIN(end + 1, n);
        } else {
            NSUInteger end = [list rangeOfString:@"," options:0 range:NSMakeRange(i, n - i)].location;
            if (end == NSNotFound) end = n;
            value = [list substringWithRange:NSMakeRange(i, end - i)];
            i = end;
        }
        if (name.length) result[name] = value;
    }
    return result;
}

@implementation TBMediaSelection

// Retain the full hardware-compatible ladder for the manual menu. Only probe eligible renditions.
+ (NSArray *)orderedVariants:(NSArray *)variants quality:(NSString *)quality policy:(TBQualityPolicy)policy
{
    int preferred = quality.intValue;
    BOOL limit30 = [quality hasSuffix:@"p30"];
    NSMutableArray *eligible = [NSMutableArray array];
    for (TBVariant *v in variants) {
        NSInteger lines = [v qualityLines];
        if (!TBQualityMatches(policy, (int)lines, v.frameRate, preferred, limit30)) continue;
        [eligible addObject:v];
    }
    [eligible sortUsingComparator:^NSComparisonResult(TBVariant *a, TBVariant *b) {
        if (a.audioRank != b.audioRank) return a.audioRank > b.audioRank ? NSOrderedAscending : NSOrderedDescending;
        if ([a qualityLines] != [b qualityLines]) return [a qualityLines] > [b qualityLines] ? NSOrderedAscending : NSOrderedDescending;
        if (a.frameRate != b.frameRate) return a.frameRate > b.frameRate ? NSOrderedAscending : NSOrderedDescending;
        if (a.legacyValidated != b.legacyValidated) return a.legacyValidated ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    return eligible;
}

+ (TBAudioRank)audioRankForTrack:(NSDictionary *)track
{
    if (![track isKindOfClass:[NSDictionary class]]) return TBAudioUnknown;
    NSString *name = TBTrackString(track[@"displayName"]);
    NSString *type = TBTrackString(track[@"audioTrackType"]);
    if (TBTrackContains(name, @"descriptive") || TBTrackContains(name, @"audio description") ||
        TBTrackContains(type, @"descriptive")) return TBAudioDescriptive;
    if (TBTrackFlag(track[@"isAutoDubbed"]) || TBTrackContains(name, @"dubbed") || TBTrackContains(name, @"lồng tiếng") || TBTrackContains(name, @"dabovan") ||
        TBTrackContains(type, @"dubbed")) return TBAudioDubbed;
    if (TBTrackFlag(track[@"audioIsOriginal"]) || TBTrackContains(name, @"original") || TBTrackContains(name, @"gốc") || TBTrackContains(name, @"původní") ||
        TBTrackContains(type, @"original")) return TBAudioOriginal;
    if (TBTrackFlag(track[@"audioIsDefault"])) return TBAudioDefault;
    if (track[@"audioIsDefault"] && track[@"audioIsDefault"] != [NSNull null]) return TBAudioDubbed;
    return TBAudioUnknown;
}

+ (NSDictionary *)audioRanksForFormats:(NSArray *)formats
{
    NSMutableDictionary *ranks = [NSMutableDictionary dictionary];
    for (id value in formats) {
        if (![value isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *track = [value[@"audioTrack"] isKindOfClass:[NSDictionary class]] ? value[@"audioTrack"] : nil;
        NSString *trackId = TBTrackString(track[@"id"]);
        if (!trackId.length) continue;
        TBAudioRank rank = [self audioRankForTrack:track];
        if (!ranks[trackId] || rank > [ranks[trackId] integerValue]) ranks[trackId] = @(rank);
    }
    return ranks;
}

+ (TBAudioRank)audioRankForFormat:(NSDictionary *)format trackRanks:(NSDictionary *)ranks
{
    NSDictionary *track = [format[@"audioTrack"] isKindOfClass:[NSDictionary class]] ? format[@"audioTrack"] : nil;
    if (TBTrackFlag(format[@"isAutoDubbed"])) return TBAudioDubbed;
    TBAudioRank rank = [self audioRankForTrack:track];
    NSNumber *shared = ranks[TBTrackString(track[@"id"])];
    // A repeated track ID can carry the original label in just one itag. Explicit dub/description flags still win.
    if (rank >= TBAudioUnknown && shared) rank = MAX(rank, [shared integerValue]);
    else if (rank == TBAudioDubbed && shared.integerValue == TBAudioOriginal && !TBTrackFlag(track[@"isAutoDubbed"]) &&
             !TBTrackContains(TBTrackString(track[@"displayName"]), @"dubbed")) rank = TBAudioOriginal;
    return rank;
}

+ (NSString *)codecsFromMIME:(NSString *)mime
{
    NSRange start = [mime rangeOfString:@"codecs=" options:NSCaseInsensitiveSearch];
    if (start.location == NSNotFound || !mime.length) return nil;
    NSString *value = [[mime substringFromIndex:NSMaxRange(start)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([value hasPrefix:@"\""]) {
        value = [value substringFromIndex:1];
        NSRange end = [value rangeOfString:@"\""];
        if (end.location != NSNotFound) value = [value substringToIndex:end.location];
    } else value = [[value componentsSeparatedByString:@";"] firstObject];
    return value;
}

+ (BOOL)codecs:(NSString *)codecs requireVideo:(BOOL)video requireAudio:(BOOL)audio
{
    if (!codecs.length) return NO;
    BOOL hasVideo = NO, hasAudio = NO;
    for (NSString *raw in [codecs componentsSeparatedByString:@","]) {
        NSString *codec = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        if ([codec isEqualToString:@"avc1"] || [codec hasPrefix:@"avc1."]) hasVideo = YES;
        else if ([@[@"mp4a.40.2", @"mp4a.40.5", @"mp4a.40.29"] containsObject:codec]) hasAudio = YES;
        else return NO; // includes VP9, AV1, HEVC, Opus, and unknown codecs
    }
    return (!video || hasVideo) && (!audio || hasAudio);
}

+ (BOOL)legacyPlaylistIsCompatible:(NSString *)text baseURL:(NSURL *)base
{
    if (![[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] hasPrefix:@"#EXTM3U"]) return NO;
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger offset = 0;
    while (offset < text.length) {
        @autoreleasepool {
            NSRange range = [text lineRangeForRange:NSMakeRange(offset, 0)];
            offset = NSMaxRange(range);
            NSString *line = [[text substringWithRange:range] stringByTrimmingCharactersInSet:whitespace];
            if ([line hasPrefix:@"#EXT-X-MAP:"]) return NO;
            if (!line.length || [line hasPrefix:@"#"]) continue;
            NSString *ext = [[[[NSURL URLWithString:line relativeToURL:base] absoluteURL] pathExtension] lowercaseString];
            if ([@[@"m4s", @"mp4", @"m4a", @"cmfv", @"cmfa"] containsObject:ext]) return NO;
        }
    }
    if (TBTrackContains(text, @"#EXT-X-PART:") && !TBTrackContains(text, @"#EXTINF:") && !TBTrackContains(text, @"#EXT-X-STREAM-INF:")) return NO;
    return YES;
}

+ (NSTimeInterval)completedPlaylistDuration:(NSString *)text
{
    if (!text.length) return 0;
    NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSTimeInterval total = 0, pending = 0;
    BOOL ended = NO, started = NO;
    // Walk one line at a time so a multi-hour manifest does not create an array of every line.
    NSUInteger offset = 0;
    while (offset < text.length) {
        @autoreleasepool {
            NSRange range = [text lineRangeForRange:NSMakeRange(offset, 0)];
            offset = NSMaxRange(range);
            NSString *line = [[text substringWithRange:range] stringByTrimmingCharactersInSet:spaces];
            if (!line.length) continue;
            if (!started) {
                if (![line isEqualToString:@"#EXTM3U"]) return 0;
                started = YES;
                continue;
            }
            if ([line isEqualToString:@"#EXT-X-ENDLIST"]) { ended = YES; continue; }
            if ([line hasPrefix:@"#EXTINF:"]) {
                if (ended || pending > 0) return 0;
                NSScanner *scanner = [NSScanner scannerWithString:line];
                scanner.scanLocation = 8;
                if (![scanner scanDouble:&pending] || !isfinite(pending) || pending <= 0) return 0;
                if (!scanner.isAtEnd && ![scanner scanString:@"," intoString:NULL]) return 0;
            } else if (![line hasPrefix:@"#"]) {
                if (ended || pending <= 0) return 0;
                total += pending;
                if (!isfinite(total)) return 0;
                pending = 0;
            }
        }
    }
    return ended && pending == 0 ? total : 0;
}

+ (NSString *)legacyRecordingPlaylist:(NSString *)text baseURL:(NSURL *)base
{
    if (![self legacyPlaylistIsCompatible:text baseURL:base] || [self completedPlaylistDuration:text] <= 0) return nil;
    NSMutableString *result = [NSMutableString string];
    BOOL byteRanges = NO;
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger offset = 0;
    while (offset < text.length) {
        @autoreleasepool {
            NSRange range = [text lineRangeForRange:NSMakeRange(offset, 0)];
            offset = NSMaxRange(range);
            NSString *line = [[text substringWithRange:range] stringByTrimmingCharactersInSet:whitespace];
            if (!line.length || [line hasPrefix:@"#EXT-X-VERSION:"]) continue;
            // Features requiring a newer media format or an incomplete/delta playlist cannot be downgraded.
            if ([line hasPrefix:@"#EXT-X-MAP:"] || [line hasPrefix:@"#EXT-X-GAP"] || [line hasPrefix:@"#EXT-X-SKIP:"] ||
                [line hasPrefix:@"#EXT-X-I-FRAMES-ONLY"] || [line hasPrefix:@"#EXT-X-DEFINE:"]) return nil;
            if ([line hasPrefix:@"#EXT-X-KEY:"]) {
                NSDictionary *attrs = TBParseAttributes([line substringFromIndex:@"#EXT-X-KEY:".length]);
                if ([attrs[@"METHOD"] isEqualToString:@"NONE"] && attrs.count == 1) { [result appendFormat:@"%@\n", line]; continue; }
                if (![attrs[@"METHOD"] isEqualToString:@"AES-128"] || ![attrs[@"URI"] length] ||
                    (attrs[@"KEYFORMAT"] && ![attrs[@"KEYFORMAT"] isEqualToString:@"identity"]) ||
                    (attrs[@"KEYFORMATVERSIONS"] && ![attrs[@"KEYFORMATVERSIONS"] isEqualToString:@"1"])) return nil;
                for (NSString *name in attrs) if (![@[@"METHOD", @"URI", @"IV", @"KEYFORMAT", @"KEYFORMATVERSIONS"] containsObject:name]) return nil;
                // Identity is the default HLS key format. Preserve the key URI and IV for the system player.
                line = [NSString stringWithFormat:@"#EXT-X-KEY:METHOD=AES-128,URI=\"%@\"", attrs[@"URI"]];
                if (attrs[@"IV"]) line = [line stringByAppendingFormat:@",IV=%@", attrs[@"IV"]];
            }
            if ([line hasPrefix:@"#EXT-X-BYTERANGE:"]) byteRanges = YES;
            // A closed, complete segment list does not require low-latency or live reload hints.
            if ([line hasPrefix:@"#EXT-X-PART:"] || [line hasPrefix:@"#EXT-X-PART-INF:"] || [line hasPrefix:@"#EXT-X-SERVER-CONTROL:"] ||
                [line hasPrefix:@"#EXT-X-PRELOAD-HINT:"] || [line hasPrefix:@"#EXT-X-RENDITION-REPORT:"] || [line hasPrefix:@"#EXT-X-START:"]) continue;
            [result appendFormat:@"%@\n", line];
        }
    }
    if (![result hasPrefix:@"#EXTM3U\n"]) return nil;
    // RFC 8216 version 3 permits fractional EXTINF; byte ranges require version 4.
    [result insertString:byteRanges ? @"#EXT-X-VERSION:4\n" : @"#EXT-X-VERSION:3\n" atIndex:@"#EXTM3U\n".length];
    return result;
}

+ (BOOL)duration:(NSTimeInterval)duration coversRecording:(NSTimeInterval)expected
{
    if (!isfinite(duration) || duration <= 0) return NO;
    if (!isfinite(expected) || expected <= 0) return YES;
    // Player metadata is rounded, and audio/video may differ by a few seconds.
    return duration >= expected - MIN(expected * 0.1, MAX(5.0, expected * 0.005));
}

+ (BOOL)legacyAVCLevelSupported:(NSString *)codecs oldDevice:(BOOL)oldDevice
{
    return [self AVCLevelSupported:codecs maximum:oldDevice ? 31 : 41];
}

+ (BOOL)AVCLevelSupported:(NSString *)codecs maximum:(NSInteger)maximum
{
    for (NSString *raw in [codecs componentsSeparatedByString:@","]) {
        NSString *codec = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
        if (![codec hasPrefix:@"avc1."]) continue;
        NSString *hex = [codec substringFromIndex:5];
        if (hex.length != 6) continue; // no usable explicit level; the resolution/fps checks still apply
        unsigned int value = 0;
        NSScanner *scanner = [NSScanner scannerWithString:hex];
        if ([scanner scanHexInt:&value] && [scanner isAtEnd] && (value & 0xff) > (unsigned int)maximum) return NO;
    }
    return YES;
}

+ (NSArray *)variantsFromMaster:(NSString *)text baseURL:(NSURL *)base audioRenditions:(NSArray **)renditions
{
    NSMutableArray *variants = [NSMutableArray array];
    NSMutableDictionary *audioByGroup = [NSMutableDictionary dictionary];
    NSMutableDictionary *allAudioByGroup = [NSMutableDictionary dictionary];
    NSDictionary *pending = nil;
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!line.length) continue;
        if ([line hasPrefix:@"#EXT-X-MEDIA:"]) {
            NSDictionary *a = TBParseAttributes([line substringFromIndex:@"#EXT-X-MEDIA:".length]);
            NSString *group = a[@"GROUP-ID"];
            if (![a[@"TYPE"] isEqualToString:@"AUDIO"] || !group.length) continue;
            NSURL *url = [a[@"URI"] length] ? [[NSURL URLWithString:a[@"URI"] relativeToURL:base] absoluteURL] : nil;
            if ([a[@"URI"] length] && !url.host.length) continue;
            TBAudioRendition *r = [[TBAudioRendition alloc] init];
            r.groupId = group;
            r.languageCode = a[@"LANGUAGE"];
            r.name = a[@"NAME"] ?: @"Default";
            r.url = url.absoluteString;
            NSMutableDictionary *track = [@{@"displayName": r.name} mutableCopy];
            if (a[@"DEFAULT"]) track[@"audioIsDefault"] = @([a[@"DEFAULT"] isEqualToString:@"YES"]);
            r.audioRank = [self audioRankForTrack:track];
            if (TBTrackContains(TBTrackString(a[@"CHARACTERISTICS"]), @"describes-video")) r.audioRank = TBAudioDescriptive;
            NSMutableArray *tracks = allAudioByGroup[group];
            if (!tracks) { tracks = [NSMutableArray array]; allAudioByGroup[group] = tracks; }
            [tracks addObject:r];
            TBAudioRendition *previous = audioByGroup[group];
            if (!previous || r.audioRank > previous.audioRank) audioByGroup[group] = r;
            continue;
        }
        if ([line hasPrefix:@"#EXT-X-STREAM-INF:"]) {
            pending = TBParseAttributes([line substringFromIndex:@"#EXT-X-STREAM-INF:".length]);
            continue;
        }
        if ([line hasPrefix:@"#"] || !pending) continue;
        NSURL *url = [[NSURL URLWithString:line relativeToURL:base] absoluteURL];
        if (url.host.length) {
            TBVariant *v = [[TBVariant alloc] init];
            v.url = url.absoluteString;
            v.codecs = pending[@"CODECS"] ?: @"";
            v.colorDescription = pending[@"VIDEO-RANGE"];
            v.bandwidth = [pending[@"BANDWIDTH"] integerValue];
            v.frameRate = [pending[@"FRAME-RATE"] doubleValue];
            v.audioGroup = pending[@"AUDIO"];
            NSArray *res = [pending[@"RESOLUTION"] componentsSeparatedByString:@"x"];
            if (res.count == 2) { v.width = [res[0] integerValue]; v.height = [res[1] integerValue]; }
            if (!isfinite(v.frameRate) || v.frameRate <= 0) v.frameRate = 30;
            if ([self codecs:v.codecs requireVideo:YES requireAudio:!v.audioGroup.length]) [variants addObject:v];
        }
        pending = nil;
    }
    NSMutableArray *compatible = [NSMutableArray array];
    for (TBVariant *v in variants) {
        TBAudioRendition *r = v.audioGroup.length ? audioByGroup[v.audioGroup] : nil;
        if (v.audioGroup.length && !r) continue;
        v.audioRank = r ? r.audioRank : TBAudioUnknown;
        [compatible addObject:v];
    }
    [compatible sortUsingComparator:^NSComparisonResult(TBVariant *a, TBVariant *b) {
        if (a.audioRank != b.audioRank) return a.audioRank > b.audioRank ? NSOrderedAscending : NSOrderedDescending;
        if ([a qualityLines] != [b qualityLines]) return [a qualityLines] > [b qualityLines] ? NSOrderedAscending : NSOrderedDescending;
        if (a.frameRate != b.frameRate) return a.frameRate > b.frameRate ? NSOrderedAscending : NSOrderedDescending;
        if (a.bandwidth != b.bandwidth) return a.bandwidth < b.bandwidth ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    if (renditions) {
        for (NSString *group in audioByGroup) {
            TBAudioRendition *primary = audioByGroup[group];
            NSMutableArray *alternates = [NSMutableArray array];
            NSMutableSet *names = [NSMutableSet setWithObject:primary.name];
            for (TBAudioRendition *track in allAudioByGroup[group]) {
                if (!track.url.length || [names containsObject:track.name]) continue;
                [alternates addObject:track];
                [names addObject:track.name];
            }
            primary.alternates = alternates;
        }
        *renditions = [audioByGroup objectsForKeys:[[audioByGroup allKeys] sortedArrayUsingSelector:@selector(compare:)] notFoundMarker:[NSNull null]];
    }
    return compatible;
}

@end
