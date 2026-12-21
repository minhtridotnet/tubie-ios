#import "TBPlayback.h"
#import "TBPlaybackRequest.h"
#import "TBResolver.h"
#import "TBInnertube.h"
#import "TBAccount.h"
#import "TBMediaProxy.h"
#import "TBSettings.h"
#import "TBUtils.h"
#import "TBCommon.h"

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

@implementation TBPlayback

#pragma mark - Master playlists

+ (NSArray *)variantsFromMaster:(NSString *)text baseURL:(NSURL *)base audioRenditions:(NSArray **)renditions
{
    NSMutableArray *variants = [NSMutableArray array];
    NSMutableArray *audio = [NSMutableArray array];
    NSDictionary *pending = nil;
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!line.length) continue;
        if ([line hasPrefix:@"#EXT-X-MEDIA:"]) {
            NSDictionary *a = TBParseAttributes([line substringFromIndex:@"#EXT-X-MEDIA:".length]);
            if ([a[@"TYPE"] isEqualToString:@"AUDIO"] && [a[@"URI"] length]) {
                NSURL *url = [[NSURL URLWithString:a[@"URI"] relativeToURL:base] absoluteURL];
                if (url.host.length) {
                    TBAudioRendition *r = [[TBAudioRendition alloc] init];
                    r.groupId = a[@"GROUP-ID"] ?: @"";
                    r.name = a[@"NAME"] ?: @"Default";
                    r.url = url.absoluteString;
                    [audio addObject:r];
                }
            }
            continue;
        }
        if ([line hasPrefix:@"#EXT-X-STREAM-INF:"]) {
            pending = TBParseAttributes([line substringFromIndex:@"#EXT-X-STREAM-INF:".length]);
            continue;
        }
        if ([line hasPrefix:@"#"]) continue;
        if (!pending) continue;
        NSURL *url = [[NSURL URLWithString:line relativeToURL:base] absoluteURL];
        if (url.host.length) {
            TBVariant *v = [[TBVariant alloc] init];
            v.url = url.absoluteString;
            v.codecs = pending[@"CODECS"] ?: @"";
            v.bandwidth = [pending[@"BANDWIDTH"] integerValue];
            v.frameRate = [pending[@"FRAME-RATE"] doubleValue];
            v.audioGroup = pending[@"AUDIO"];
            NSArray *res = [pending[@"RESOLUTION"] componentsSeparatedByString:@"x"];
            if (res.count == 2) { v.width = [res[0] integerValue]; v.height = [res[1] integerValue]; }
            if (v.frameRate <= 0) v.frameRate = 30;
            if ([v isH264]) [variants addObject:v];   // (VP9 and AV1 renditions mean nothing to this hardware)
        }
        pending = nil;
    }
    // highest first; of two with the same height the one with the better frame rate, then the lower bandwidth
    [variants sortUsingComparator:^NSComparisonResult(TBVariant *a, TBVariant *b) {
        if (a.height != b.height) return a.height > b.height ? NSOrderedAscending : NSOrderedDescending;
        if (a.frameRate != b.frameRate) return a.frameRate > b.frameRate ? NSOrderedAscending : NSOrderedDescending;
        if (a.bandwidth != b.bandwidth) return a.bandwidth < b.bandwidth ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    // one rendition per height and frame rate
    NSMutableArray *unique = [NSMutableArray array];
    for (TBVariant *v in variants) {
        TBVariant *last = unique.lastObject;
        if (last && last.height == v.height && fabs(last.frameRate - v.frameRate) < 1) continue;
        [unique addObject:v];
    }
    if (renditions) *renditions = audio;
    return unique;
}

+ (BOOL)deviceCanPlay:(TBVariant *)variant
{
    BOOL old = [TBUtils deviceIsOldGeneration];
    NSInteger height = [variant qualityLines];   // (an upright 720x1280 short takes the decoder what a 1280x720 picture does)
    double fps = variant.frameRate > 0 ? variant.frameRate : 30;
    if (old) return height <= 720 && (height < 720 || fps <= 30.5);
    // A5 and A6: H.264 High Profile up to level 4.1, 1080p30. 1080p60 (level 4.2) is beyond them; 720p60 fits.
    if (height > 1080) return NO;
    if (height >= 1080 && fps > 30.5) return NO;
    return YES;
}

+ (TBHTTPTask *)fetchMaster:(NSString *)url userAgent:(NSString *)userAgent completion:(void (^)(NSArray *variants, NSArray *audio, NSError *error))completion
{
    NSMutableDictionary *headers = [@{ @"Accept": @"application/vnd.apple.mpegurl, application/x-mpegURL, */*" } mutableCopy];
    if (userAgent.length) headers[@"User-Agent"] = userAgent;
    return [TBHTTP get:url headers:headers completion:^(NSInteger status, NSData *body, NSDictionary *responseHeaders, NSError *error) {
        if (error) { completion(nil, nil, error); return; }
        if (status != 200) { completion(nil, nil, TBMakeError(TBErrorAPI, [NSString stringWithFormat:L(@"The stream list could not be loaded (HTTP %ld)."), (long)status])); return; }
        NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"";
        NSArray *audio = nil;
        NSArray *variants = [self variantsFromMaster:text baseURL:[NSURL URLWithString:url] audioRenditions:&audio];
        NSMutableArray *playable = [NSMutableArray array];
        for (TBVariant *v in variants) {
            if (![self deviceCanPlay:v]) continue;
            v.mediaUserAgent = userAgent;
            [playable addObject:v];
        }
        for (TBAudioRendition *rendition in audio) rendition.mediaUserAgent = userAgent;
        completion(playable, audio, nil);
    }];
}

#pragma mark - Sources

+ (NSError *)errorForInfo:(TBPlayerInfo *)info
{
    NSString *status = info.status ?: @"";
    if (info.statusReason.length) return TBMakeError([status isEqualToString:@"LOGIN_REQUIRED"] ? TBErrorAuth : TBErrorRestricted, info.statusReason);
    if ([status isEqualToString:@"LOGIN_REQUIRED"]) return TBMakeError(TBErrorAuth, L(@"YouTube requires playback verification. Signing into the account does not always clear this check."));
    if ([status isEqualToString:@"LIVE_STREAM_OFFLINE"]) return TBMakeError(TBErrorOffline, info.statusReason.length ? info.statusReason : L(@"This live stream has not started yet."));
    if (info.statusReason.length) return TBMakeError(TBErrorRestricted, info.statusReason);
    return TBMakeError(TBErrorAPI, L(@"This video cannot be played."));
}

// Keep all stream selection and network requests in a dedicated request object. The outer task owns
// that object until the request finishes or is cancelled.
+ (TBHTTPTask *)sourceForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    return [self resolveVideo:videoId preferProgressive:preferProgressive mp4Only:NO completion:completion];
}

+ (TBHTTPTask *)resolveVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only
                  completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    NSMutableArray *clients = [[TBPlayerClient playbackClients] mutableCopy];
    if ([[TBAccount shared] isSignedIn]) {
        [clients addObject:@([[TBAccount shared] usesCustomOAuthClient] ? TBClientWeb : TBClientTV)];
    }
    NSString *base = [TBSettings resolverBase];
    NSString *resolverURL = base.length ? [NSString stringWithFormat:@"%@/resolve?id=%@", base, [TBUtils urlEncode:videoId]] : nil;
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *documents = [TBUtils documentsPath];
    BOOL forceResolver = [files fileExistsAtPath:[documents stringByAppendingPathComponent:@"debug"]] &&
                         [files fileExistsAtPath:[documents stringByAppendingPathComponent:@"force-resolver"]];
    return [TBPlaybackRequest startVideo:videoId clients:clients resolverURL:resolverURL
                        preferProgressive:preferProgressive mp4Only:mp4Only forceResolver:forceResolver completion:completion];
}

+ (NSError *)noMP4Error
{
    return TBMakeError(TBErrorAPI, L(@"YouTube offers no MP4 version of this video."));
}

+ (NSError *)badPlaylistError
{
    return TBMakeError(TBErrorBadResponse, L(@"The stream list could not be read."));
}

// Swaps the (PO-token-capped) URLs of the iOS client's adaptive formats for the resolver's fresh, fully-serving URLs,
// matched by itag. The sidx byte ranges stay as they were - for a given video and itag the file is identical, only
// the signed URL differs - so the proxy's remux works over the whole file. YES when video and audio were both
// matched (audio is mandatory; video renditions are trimmed to those that matched).
+ (BOOL)patchDashFormatsIn:(TBPlayerInfo *)info withResolverFormats:(NSDictionary *)formats
{
    if (!formats.count || !info.dashAudio) return NO;
    NSString *audioURL = [TBResolver streamURL:formats[[NSString stringWithFormat:@"%ld", (long)info.dashAudio.itag]]];
    if (!audioURL.length) return NO;   // no fresh audio of the right itag -> cannot remux
    NSMutableArray *kept = [NSMutableArray array];
    for (TBDashFormat *d in info.dashVideo) {
        NSString *u = [TBResolver streamURL:formats[[NSString stringWithFormat:@"%ld", (long)d.itag]]];
        if (u.length) { d.url = u; d.httpHeaders = nil; [kept addObject:d]; }
    }
    if (!kept.count) return NO;
    info.dashAudio.url = audioURL;
    info.dashAudio.httpHeaders = nil;
    info.dashVideo = kept;
    return YES;
}

// The adaptive MP4 files as renditions (the proxy converts them), the device's limits applied, highest first
+ (NSArray *)remuxVariantsForInfo:(TBPlayerInfo *)info
{
    if (!info.dashVideo.count || !info.dashAudio) return @[];
    NSMutableArray *variants = [NSMutableArray array];
    for (TBDashFormat *d in info.dashVideo) {
        TBVariant *v = [[TBVariant alloc] init];
        v.url = d.url;
        v.width = d.width;
        v.height = d.height;
        v.frameRate = d.frameRate > 0 ? d.frameRate : 30;
        v.bandwidth = d.bitrate + info.dashAudio.bitrate;
        v.codecs = [NSString stringWithFormat:@"%@,%@", d.codecs ?: @"avc1.4d401f", info.dashAudio.codecs ?: @"mp4a.40.2"];
        v.audioGroup = @"dash";
        v.dash = d;
        if (![self deviceCanPlay:v]) continue;
        TBVariant *last = variants.lastObject;
        if (last && [last qualityLines] == [v qualityLines] && fabs(last.frameRate - v.frameRate) < 1) continue;   // (one per size and frame rate)
        [variants addObject:v];
    }
    return variants;
}

#pragma mark - Player URLs

+ (TBVariant *)variantFrom:(NSArray *)variants forQuality:(NSString *)quality
{
    if (!variants.count || !quality.length || [quality isEqualToString:TBQualityAuto]) return nil;
    NSInteger wanted = [quality integerValue];
    if (wanted <= 0) return nil;
    for (TBVariant *v in variants) if ([v qualityLines] <= wanted) return v;   // (highest first)
    return variants.lastObject;
}

+ (NSString *)masterPlaylistForVariants:(NSArray *)variants audio:(NSArray *)audio startingWith:(TBVariant *)first
{
    TBMediaProxy *proxy = [TBMediaProxy shared];
    NSMutableArray *ordered = [NSMutableArray array];
    if (first && [variants containsObject:first]) [ordered addObject:first];
    for (TBVariant *v in variants) if (![ordered containsObject:v]) [ordered addObject:v];
    NSMutableString *text = [NSMutableString stringWithString:@"#EXTM3U\n#EXT-X-VERSION:4\n"];
    NSMutableSet *groupsUsed = [NSMutableSet set];
    for (TBVariant *v in ordered) if (v.audioGroup.length) [groupsUsed addObject:v.audioGroup];
    for (TBAudioRendition *r in audio) {
        if (![groupsUsed containsObject:r.groupId]) continue;
        NSString *proxied = r.dash ? [proxy proxyURLForDashFormat:r.dash] : [proxy proxyURLForURL:[NSURL URLWithString:r.url] userAgent:r.mediaUserAgent];
        if (!proxied) continue;
        [text appendFormat:@"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"%@\",NAME=\"%@\",DEFAULT=YES,AUTOSELECT=YES,URI=\"%@\"\n", r.groupId, r.name ?: @"Default", proxied];
    }
    for (TBVariant *v in ordered) {
        NSString *proxied = v.dash ? [proxy proxyURLForDashFormat:v.dash] : [proxy proxyURLForURL:[NSURL URLWithString:v.url] userAgent:v.mediaUserAgent];
        if (!proxied) continue;
        [text appendFormat:@"#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=%ld", (long)MAX(v.bandwidth, (NSInteger)100000)];
        if (v.width > 0 && v.height > 0) [text appendFormat:@",RESOLUTION=%ldx%ld", (long)v.width, (long)v.height];
        if (v.codecs.length) [text appendFormat:@",CODECS=\"%@\"", v.codecs];
        if (v.audioGroup.length) [text appendFormat:@",AUDIO=\"%@\"", v.audioGroup];
        [text appendFormat:@"\n%@\n", proxied];
    }
    return text;
}

+ (TBHTTPTask *)progressiveForVideo:(NSString *)videoId completion:(void (^)(NSString *, NSInteger, NSString *, NSError *))completion
{
    return [self resolveVideo:videoId preferProgressive:YES mp4Only:YES completion:^(TBPlaybackSource *source, NSError *error) {
        completion(source.progressiveURL, source.progressiveHeight, source.progressiveUserAgent, error);
    }];
}

+ (NSURL *)playerURLForSource:(TBPlaybackSource *)source quality:(NSString *)quality chosen:(TBVariant **)chosen title:(NSString **)title
{
    return [self playerURLForSource:source quality:quality progressive:NO chosen:chosen title:title];
}

+ (NSURL *)playerURLForSource:(TBPlaybackSource *)source quality:(NSString *)quality progressive:(BOOL)progressive chosen:(TBVariant **)chosen title:(NSString **)title
{
    TBMediaProxy *proxy = [TBMediaProxy shared];
    [proxy ensureRunning];
    [proxy resetPlaybackState];
    if (chosen) *chosen = nil;
    if (source.variants.count && !(progressive && source.progressiveURL.length)) {
        // One rendition per master, chosen here - a multi-rendition ladder does not work: iOS 6's player picks the
        // initial variant by a low bandwidth guess and never climbs, so every video sat at 480p. "Auto" means the
        // highest the device plays comfortably (720p; 1080p30 is heavy on the iPad 2 but stays in the quality menu).
        TBVariant *v = [self variantFrom:source.variants forQuality:quality];
        BOOL isAuto = (v == nil);
        if (isAuto) v = [self variantFrom:source.variants forQuality:@"720"] ?: source.variants.firstObject;
        NSString *master = [self masterPlaylistForVariants:@[ v ] audio:source.audioRenditions startingWith:v];
        if (chosen) *chosen = isAuto ? nil : v;   // (nil keeps the quality menu on "Auto")
        if (title) *title = isAuto ? L(@"Auto") : [v title];
        NSRange itag = [v.url rangeOfString:@"/itag/"];
        NSString *itagStr = itag.location != NSNotFound ? [v.url substringWithRange:NSMakeRange(itag.location + 6, MIN((NSUInteger)4, v.url.length - itag.location - 6))] : @"?";
        TBLog(@"Playback: single rendition %@ %ldx%ld itag %@%@", [v title], (long)v.width, (long)v.height, itagStr, v.dash ? @" (dash)" : @" (hls)");
        NSString *url = [proxy proxyURLForPlaylistText:master];
        return url ? [NSURL URLWithString:url] : nil;
    }
    if (source.progressiveURL.length) {
        if (title) *title = source.progressiveHeight > 0 ? [NSString stringWithFormat:@"%ldp", (long)source.progressiveHeight] : L(@"Video");
        NSString *url = [proxy proxyURLForMP4URL:[NSURL URLWithString:source.progressiveURL] userAgent:source.progressiveUserAgent];
        return url ? [NSURL URLWithString:url] : nil;
    }
    return nil;
}

@end
