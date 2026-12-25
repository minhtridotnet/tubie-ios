#import "TBInnertube.h"
#import "TBAccount.h"
#import "TBSettings.h"
#import "TBUtils.h"
#import "TBCommon.h"
#import "TBResolver.h"
#import "TBMediaSelection.h"
#import "TBShortMetadata.h"
#import "TBCommentAttachment.h"
#include <math.h>

NSString * const TBSearchFilterVideos    = @"EgIQAQ%3D%3D";
NSString * const TBSearchFilterChannels  = @"EgIQAg%3D%3D";
NSString * const TBSearchFilterPlaylists = @"EgIQAw%3D%3D";
NSString * const TBSearchFilterLive      = @"EgJAAQ%3D%3D";

NSString * const TBBrowseMusic  = @"UC-9-kyTW8ZkZNDHQJ6FgpwQ";
NSString * const TBBrowseGaming = @"UCOpNcN46UbXVtpKMrmU4Abg";
NSString * const TBBrowseNews   = @"UCYfdidRxbB8Qhf0Nx7ioOYw";
NSString * const TBBrowseSports = @"UCEgdi0XIXXZ-qJOFPf4JSKw";
NSString * const TBBrowseLive   = @"UC4R8DWoMoI7CAwX8_LjQHig";

static NSString * const TBInnertubeBase = @"https://www.youtube.com/youtubei/v1/";

static NSString *sVisitorData = nil;

#pragma mark - JSON helpers

// The first dictionary under a property of this name, anywhere below `node` (breadth first: the shallowest wins)
static NSDictionary *TBFindFirst(id node, NSString *key)
{
    NSMutableArray *queue = [NSMutableArray arrayWithObject:node ?: [NSNull null]];
    NSUInteger visited = 0;
    while (queue.count && visited < 20000) {
        id current = queue[0];
        [queue removeObjectAtIndex:0];
        visited++;
        if ([current isKindOfClass:[NSDictionary class]]) {
            id direct = [current objectForKey:key];
            if ([direct isKindOfClass:[NSDictionary class]]) return direct;
            for (id value in [current allValues]) {
                if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) [queue addObject:value];
            }
        } else if ([current isKindOfClass:[NSArray class]]) {
            for (id value in current) {
                if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) [queue addObject:value];
            }
        }
    }
    return nil;
}

// Every dictionary under a property of this name, in document order
static void TBFindAll(id node, NSString *key, NSMutableArray *into, NSInteger depth)
{
    if (depth > 80) return;
    if ([node isKindOfClass:[NSDictionary class]]) {
        for (NSString *k in node) {
            id value = [node objectForKey:k];
            if ([k isEqualToString:key] && [value isKindOfClass:[NSDictionary class]]) [into addObject:value];
            TBFindAll(value, key, into, depth + 1);
        }
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id value in node) TBFindAll(value, key, into, depth + 1);
    }
}

static NSDictionary *TBWatchPlaylistPanel(NSDictionary *watchResults)
{
    NSDictionary *wrapper = TBDict(watchResults[@"playlist"]);
    NSDictionary *panel = TBDict(wrapper[@"playlist"]);
    if (TBArr(panel[@"contents"])) return panel;
    if (TBArr(wrapper[@"contents"])) return wrapper;
    return TBFindFirst(wrapper, @"playlistPanelRenderer");
}

static NSString *TBBrowseIdIn(id node)
{
    // navigationEndpoint / onTap / innertubeCommand -> browseEndpoint.browseId
    NSDictionary *endpoint = TBFindFirst(node, @"browseEndpoint");
    return TBStr(endpoint[@"browseId"]);
}

static NSString *TBVideoIdIn(id node)
{
    NSDictionary *watch = TBFindFirst(node, @"watchEndpoint") ?: TBFindFirst(node, @"reelWatchEndpoint");
    return TBStr(watch[@"videoId"]);
}

static NSTimeInterval TBSecondsFromLengthText(NSString *text)
{
    // "1:02:03", "19:00", "0:45"
    if (!text.length) return 0;
    NSArray *parts = [text componentsSeparatedByString:@":"];
    if (parts.count < 2 || parts.count > 3) return 0;
    NSTimeInterval seconds = 0;
    for (NSString *p in parts) {
        NSString *digits = [p stringByTrimmingCharactersInSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]];
        if (!digits.length) return 0;
        seconds = seconds * 60 + [digits integerValue];
    }
    return seconds;
}

#pragma mark - Item parsers

// YouTube video ids are 11 characters; anything else is some other kind of item
static BOOL TBLooksLikeVideoId(NSString *s)
{
    return s.length == 11;
}

static void TBReadVideoMetadata(TBVideo *video, NSString *text)
{
    if (!text.length) return;
    NSArray *parts = [text componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"·•"]];
    for (NSString *part in parts) {
        NSString *value = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!value.length) continue;
        NSString *lower = value.lowercaseString;
        BOOL watching = [lower rangeOfString:@"watching"].location != NSNotFound ||
            [lower rangeOfString:@"sleduj"].location != NSNotFound || [lower rangeOfString:@"đang xem"].location != NSNotFound;
        BOOL views = [lower rangeOfString:@"view"].location != NSNotFound ||
            [lower rangeOfString:@"zhlédnut"].location != NSNotFound || [lower rangeOfString:@"lượt xem"].location != NSNotFound;
        if (watching) { video.isLive = YES; video.viewsText = value; }
        else if (views && !video.viewsText.length) video.viewsText = value;
        else if (!views && !video.publishedText.length && [value rangeOfString:@":"].location == NSNotFound &&
                 [value rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound)
            video.publishedText = value;
    }
}

static TBVideo *TBVideoFromRenderer(NSDictionary *r)
{
    NSString *videoId = TBStr(r[@"videoId"]);
    if (!TBLooksLikeVideoId(videoId)) return nil;
    TBVideo *v = [TBVideo videoWithId:videoId];
    v.title = TBText(r[@"title"]) ?: TBText(r[@"headline"]);
    v.thumbnailURL = TBThumbnailURL(r[@"thumbnail"]);
    v.lengthText = TBText(r[@"lengthText"]);
    if (!v.lengthText.length) {
        NSInteger secs = TBInt(r[@"lengthSeconds"]);
        if (secs > 0) v.lengthText = [TBUtils formatDuration:secs];
    }
    v.lengthSeconds = TBInt(r[@"lengthSeconds"]) > 0 ? TBInt(r[@"lengthSeconds"]) : TBSecondsFromLengthText(v.lengthText);
    v.viewsText = TBText(r[@"shortViewCountText"]) ?: TBText(r[@"viewCountText"]);
    if (v.viewsText.length && [v.viewsText rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"·•"]].length) {
        NSString *combined = v.viewsText;
        v.viewsText = nil;
        TBReadVideoMetadata(v, combined);
    }
    v.viewCount = TBNumberFromText(TBText(r[@"viewCountText"]) ?: v.viewsText);
    if (!v.publishedText.length) v.publishedText = TBText(r[@"publishedTimeText"]) ?: TBText(r[@"publishedText"]) ?: TBText(r[@"dateText"]);
    NSDictionary *owner = TBDict(r[@"ownerText"]) ?: (TBDict(r[@"shortBylineText"]) ?: TBDict(r[@"longBylineText"]));
    v.channelName = TBText(owner);
    v.channelId = TBBrowseIdIn(owner);
    v.channelAvatarURL = TBArtworkURL(TBFindFirst(r[@"channelThumbnailSupportedRenderers"], @"thumbnail") ?: r[@"channelThumbnail"], TBChannelArtworkWidth(88));
    v.descriptionSnippet = TBText(r[@"descriptionSnippet"]);
    if (!v.descriptionSnippet.length) {
        NSArray *snippets = TBArr(r[@"detailedMetadataSnippets"]);
        if (snippets.count) v.descriptionSnippet = TBText(TBDict(snippets[0])[@"snippetText"]);
    }
    // "videoInfo" of playlist rows: "1.2M views · 3 years ago"
    TBReadVideoMetadata(v, TBText(r[@"videoInfo"]));
    if (!v.viewCount) v.viewCount = TBNumberFromText(v.viewsText);
    for (id b in TBArr(r[@"badges"])) {
        NSString *style = TBStr(TBDict(TBDict(b)[@"metadataBadgeRenderer"])[@"style"]);
        NSString *label = TBStr(TBDict(TBDict(b)[@"metadataBadgeRenderer"])[@"label"]);
        if ([style rangeOfString:@"LIVE"].location != NSNotFound || [label isEqualToString:@"LIVE"]) v.isLive = YES;
    }
    for (id o in TBArr(r[@"thumbnailOverlays"])) {
        NSDictionary *status = TBDict(TBDict(o)[@"thumbnailOverlayTimeStatusRenderer"]);
        NSString *style = TBStr(status[@"style"]);
        if ([style isEqualToString:@"LIVE"]) v.isLive = YES;
        else if ([style isEqualToString:@"UPCOMING"]) v.isUpcoming = YES;
        else if ([style isEqualToString:@"SHORTS"]) v.isShort = YES;
        NSDictionary *resume = TBDict(TBDict(o)[@"thumbnailOverlayResumePlaybackRenderer"]);
        if (resume) {
            double percent = TBDbl(resume[@"percentDurationWatched"]);
            if (percent > 0 && v.lengthSeconds > 0) {
                v.position = (percent / 100.0) * v.lengthSeconds;
            }
        }
    }
    NSDictionary *watch = TBDict([TBDict(r[@"navigationEndpoint"]) objectForKey:@"watchEndpoint"]) ?: TBDict([TBDict(r[@"defaultNavigationEndpoint"]) objectForKey:@"watchEndpoint"]);
    if (watch[@"startTimeSeconds"]) {
        NSTimeInterval startSec = TBDbl(watch[@"startTimeSeconds"]);
        if (startSec > 0) v.position = startSec;
    }
    if (v.isLive) { v.lengthText = nil; v.lengthSeconds = 0; }
    return v;
}

static TBVideo *TBVideoFromLockup(NSDictionary *lockup)
{
    TBVideo *v = [TBVideo videoWithId:TBStr(lockup[@"contentId"]) ?: TBVideoIdIn(lockup[@"rendererContext"])];
    if (!TBLooksLikeVideoId(v.videoId)) return nil;
    NSDictionary *meta = TBDict(TBDict(lockup[@"metadata"])[@"lockupMetadataViewModel"]);
    v.title = TBText(meta[@"title"]);
    NSDictionary *image = TBDict(lockup[@"contentImage"]);
    v.thumbnailURL = TBThumbnailURL(TBDict(image[@"thumbnailViewModel"]) ?: image);
    // badges over the picture: the length, or LIVE
    NSMutableArray *badges = [NSMutableArray array];
    TBFindAll(image, @"thumbnailBadgeViewModel", badges, 0);
    for (NSDictionary *badge in badges) {
        NSString *text = TBText(badge[@"text"]);
        if (!text.length) continue;
        if ([text isEqualToString:@"LIVE"] || [TBStr(badge[@"badgeStyle"]) rangeOfString:@"LIVE"].location != NSNotFound) { v.isLive = YES; continue; }
        if ([text rangeOfString:@":"].location != NSNotFound && !v.lengthText) { v.lengthText = text; v.lengthSeconds = TBSecondsFromLengthText(text); }
    }
    // metadata rows: [channel] [views · age]
    NSArray *rows = TBArr(TBDict(TBDict(meta[@"metadata"])[@"contentMetadataViewModel"])[@"metadataRows"]);
    NSInteger rowIndex = 0;
    for (id row in rows) {
        for (id part in TBArr(TBDict(row)[@"metadataParts"])) {
            NSDictionary *p = TBDict(part);
            NSString *text = TBText(p[@"text"]);
            if (!text.length) continue;
            if (rowIndex == 0 && !v.channelName.length) {
                v.channelName = text;
                v.channelId = TBBrowseIdIn(p);
            } else {
                TBReadVideoMetadata(v, text);
            }
        }
        rowIndex++;
    }
    if (!v.publishedText.length) v.publishedText = TBText(meta[@"publishedTimeText"]) ?: TBText(lockup[@"publishedTimeText"]);
    v.viewCount = TBNumberFromText(v.viewsText);
    NSDictionary *avatar = TBFindFirst(meta[@"image"], @"avatarViewModel");
    v.channelAvatarURL = TBArtworkURL(avatar ?: meta[@"image"], TBChannelArtworkWidth(88));
    if (!v.channelId.length) v.channelId = TBBrowseIdIn(meta[@"image"]);
    NSMutableArray *resumes = [NSMutableArray array];
    TBFindAll(lockup, @"thumbnailOverlayResumePlaybackRenderer", resumes, 0);
    if (resumes.count) {
        double percent = TBDbl([TBDict(resumes[0]) objectForKey:@"percentDurationWatched"]);
        if (percent > 0 && v.lengthSeconds > 0) {
            v.position = (percent / 100.0) * v.lengthSeconds;
        }
    }
    NSDictionary *watch = TBDict(TBFindFirst(lockup, @"watchEndpoint"));
    if (watch[@"startTimeSeconds"]) {
        NSTimeInterval startSec = TBDbl(watch[@"startTimeSeconds"]);
        if (startSec > 0) v.position = startSec;
    }
    return v;
}

static TBPlaylist *TBPlaylistFromLockup(NSDictionary *lockup)
{
    TBPlaylist *p = [[TBPlaylist alloc] init];
    NSString *contentId = TBStr(lockup[@"contentId"]);
    if ([contentId hasPrefix:@"VL"]) contentId = [contentId substringFromIndex:2];
    p.playlistId = contentId;
    NSDictionary *watch = TBFindFirst(lockup, @"watchEndpoint") ?: TBFindFirst(lockup, @"watchPlaylistEndpoint");
    NSString *type = TBStr(lockup[@"contentType"]) ?: @"";
    if (!p.playlistId.length) p.playlistId = TBStr(watch[@"playlistId"]);
    p.isMix = [p.playlistId hasPrefix:@"RD"] || [type rangeOfString:@"RADIO"].location != NSNotFound || [type rangeOfString:@"MIX"].location != NSNotFound;
    p.seedVideoId = TBStr(watch[@"videoId"]);
    p.playlistParams = TBStr(watch[@"params"]);
    if (!p.playlistId.length) return nil;
    NSDictionary *meta = TBDict(TBDict(lockup[@"metadata"])[@"lockupMetadataViewModel"]);
    p.title = TBText(meta[@"title"]);
    p.thumbnailURL = TBThumbnailURL(lockup[@"contentImage"]);
    NSMutableArray *badges = [NSMutableArray array];
    TBFindAll(lockup[@"contentImage"], @"thumbnailBadgeViewModel", badges, 0);
    for (NSDictionary *badge in badges) { NSString *t = TBText(badge[@"text"]); if (t.length) { p.videoCountText = t; break; } }
    NSArray *rows = TBArr(TBDict(TBDict(meta[@"metadata"])[@"contentMetadataViewModel"])[@"metadataRows"]);
    for (id row in rows) {
        for (id part in TBArr(TBDict(row)[@"metadataParts"])) {
            NSString *text = TBText(TBDict(part)[@"text"]);
            if (!text.length) continue;
            NSString *owner = TBBrowseIdIn(part);
            if (owner.length && !p.ownerId.length) { p.ownerId = owner; p.ownerName = text; }
            else if (!p.ownerName.length && [text rangeOfString:@"video" options:NSCaseInsensitiveSearch].location == NSNotFound && [text rangeOfString:@"Playlist"].location == NSNotFound) p.ownerName = text;
        }
    }
    return p;
}

static BOOL TBIsSubscriberCount(NSString *text)
{
    if (!text.length) return NO;
    NSString *lower = [text lowercaseString];
    return [lower rangeOfString:@"subscriber"].location != NSNotFound ||
           [lower rangeOfString:@"odběratel"].location != NSNotFound ||
           [lower rangeOfString:@"đăng ký"].location != NSNotFound;
}

static TBChannel *TBChannelFromLockup(NSDictionary *lockup)
{
    TBChannel *c = [[TBChannel alloc] init];
    c.channelId = TBStr(lockup[@"contentId"]) ?: TBBrowseIdIn(lockup[@"rendererContext"]);
    if (![c.channelId hasPrefix:@"UC"]) return nil;
    NSDictionary *meta = TBDict(TBDict(lockup[@"metadata"])[@"lockupMetadataViewModel"]);
    c.title = TBText(meta[@"title"]);
    c.avatarURL = TBArtworkURL(lockup[@"contentImage"], TBChannelArtworkWidth(160)) ?: TBArtworkURL(meta[@"image"], TBChannelArtworkWidth(160));
    NSArray *rows = TBArr(TBDict(TBDict(meta[@"metadata"])[@"contentMetadataViewModel"])[@"metadataRows"]);
    for (id row in rows) {
        for (id part in TBArr(TBDict(row)[@"metadataParts"])) {
            NSString *text = TBText(TBDict(part)[@"text"]);
            if (!text.length) continue;
            if ([text hasPrefix:@"@"]) c.handle = text;
            else if (!c.subscribersText.length && TBIsSubscriberCount(text)) c.subscribersText = text;
            else if (!c.videoCountText.length && [text rangeOfString:@"video" options:NSCaseInsensitiveSearch].location != NSNotFound) c.videoCountText = text;
        }
    }
    return c;
}

static TBVideo *TBShortFromLockup(NSDictionary *lockup)
{
    TBVideo *v = [TBVideo videoWithId:TBVideoIdIn(lockup[@"onTap"])];
    if (!TBLooksLikeVideoId(v.videoId)) return nil;
    NSDictionary *overlay = TBDict(lockup[@"overlayMetadata"]);
    v.title = TBText(overlay[@"primaryText"]) ?: TBStr(lockup[@"accessibilityText"]);
    v.viewsText = TBShortCountText(lockup);
    v.viewCount = TBNumberFromText(v.viewsText);
    v.thumbnailURL = TBThumbnailURL(lockup[@"thumbnailViewModel"]) ?: TBThumbnailURL(lockup[@"thumbnail"]);
    v.isShort = YES;
    return v;
}

static TBChannel *TBChannelFromRenderer(NSDictionary *r)
{
    TBChannel *c = [[TBChannel alloc] init];
    c.channelId = TBStr(r[@"channelId"]) ?: TBBrowseIdIn(r[@"navigationEndpoint"]);
    if (!c.channelId.length) return nil;
    c.title = TBText(r[@"title"]);
    c.avatarURL = TBArtworkURL(r[@"thumbnail"], TBChannelArtworkWidth(160));
    c.descriptionText = TBText(r[@"descriptionSnippet"]);
    // (YouTube swaps these two fields on the web: the one with "@" is the handle)
    for (NSString *text in @[ TBText(r[@"subscriberCountText"]) ?: @"", TBText(r[@"videoCountText"]) ?: @"" ]) {
        if (!text.length) continue;
        if ([text hasPrefix:@"@"]) c.handle = text;
        else if ([text rangeOfString:@"video" options:NSCaseInsensitiveSearch].location != NSNotFound && c.subscribersText.length) c.videoCountText = text;
        else c.subscribersText = text;
    }
    return c;
}

static TBPlaylist *TBPlaylistFromRenderer(NSDictionary *r)
{
    TBPlaylist *p = [[TBPlaylist alloc] init];
    NSDictionary *watch = TBFindFirst(r, @"watchEndpoint") ?: TBFindFirst(r, @"watchPlaylistEndpoint");
    p.playlistId = TBStr(r[@"playlistId"]) ?: TBStr(watch[@"playlistId"]);
    p.isMix = [p.playlistId hasPrefix:@"RD"];
    p.seedVideoId = TBStr(watch[@"videoId"]);
    p.playlistParams = TBStr(watch[@"params"]);
    if (!p.playlistId.length) return nil;
    p.title = TBText(r[@"title"]);
    NSArray *thumbs = TBArr(r[@"thumbnails"]);
    p.thumbnailURL = TBThumbnailURL(thumbs.count ? thumbs[0] : r[@"thumbnail"]) ?: TBThumbnailURL(TBFindFirst(r[@"thumbnailRenderer"], @"thumbnail"));
    NSString *count = TBText(r[@"videoCountText"]) ?: (TBText(r[@"videoCountShortText"]) ?: TBStr(r[@"videoCount"]));
    if (count.length && !p.isMix && [count rangeOfString:@"video" options:NSCaseInsensitiveSearch].location == NSNotFound) count = [NSString stringWithFormat:L(@"%@ videos"), count];
    p.videoCountText = count;
    NSDictionary *owner = TBDict(r[@"shortBylineText"]) ?: TBDict(r[@"longBylineText"]);
    p.ownerName = TBText(owner);
    p.ownerId = TBBrowseIdIn(owner);
    return p;
}

static TBVideo *TBVideoFromTile(NSDictionary *tile)
{
    NSDictionary *onSelect = TBDict(tile[@"onSelectCommand"]);
    NSDictionary *watch = TBDict(onSelect[@"watchEndpoint"]) ?: TBDict(onSelect[@"watchPlaylistEndpoint"]);
    NSString *videoId = TBStr(watch[@"videoId"]) ?: TBVideoIdIn(tile);
    if (!TBLooksLikeVideoId(videoId)) return nil;
    TBVideo *v = [TBVideo videoWithId:videoId];

    NSDictionary *metadata = TBDict(TBDict(tile[@"metadata"])[@"tileMetadataRenderer"]);
    v.title = TBText(metadata[@"title"]) ?: TBText(tile[@"title"]);

    v.thumbnailURL = TBThumbnailURL(tile[@"thumbnailRenderer"] ?: tile[@"thumbnail"]);
    if (!v.thumbnailURL.length) {
        NSDictionary *thumbVM = TBFindFirst(tile, @"thumbnailViewModel");
        v.thumbnailURL = TBThumbnailURL(thumbVM);
    }
    if (!v.thumbnailURL.length) {
        v.thumbnailURL = [v thumbnailURLForWidth:480];
    }

    NSDictionary *header = TBDict(TBDict(tile[@"header"])[@"tileHeaderRenderer"]);
    if (header) {
        NSString *dur = TBText(header[@"durationText"]) ?: TBText(header[@"thumbnailOverlays"]);
        if (!dur.length) {
            NSDictionary *status = TBFindFirst(header, @"thumbnailOverlayTimeStatusRenderer");
            dur = TBText(status[@"text"]);
        }
        if (dur.length) {
            v.lengthText = dur;
            v.lengthSeconds = TBSecondsFromLengthText(dur);
        }
    }

    NSArray *lines = TBArr(metadata[@"lines"]);
    if (lines.count > 0) {
        NSDictionary *line0 = TBDict(lines[0]);
        NSDictionary *lr0 = TBDict(line0[@"lineRenderer"]);
        NSArray *items0 = TBArr(lr0[@"items"]);
        if (items0.count > 0) {
            NSDictionary *item0 = TBDict(items0[0]);
            NSDictionary *lineItem0 = TBDict(item0[@"lineItemRenderer"]);
            v.channelName = TBText(lineItem0[@"text"]);
            v.channelId = TBBrowseIdIn(lineItem0);
            if (!v.channelId.length) v.channelId = TBBrowseIdIn(line0);
            if (!v.channelId.length) v.channelId = TBBrowseIdIn(metadata);
            if (!v.channelId.length) v.channelId = TBBrowseIdIn(tile);
        }
    }
    if (!v.channelAvatarURL.length) {
        v.channelAvatarURL = TBArtworkURL(TBFindFirst(tile, @"channelThumbnail") ?: TBFindFirst(tile, @"avatar"), TBChannelArtworkWidth(88));
    }
    for (NSUInteger row = 1; row < lines.count; row++) {
        NSDictionary *line1 = TBDict(lines[row]);
        NSDictionary *lr1 = TBDict(line1[@"lineRenderer"]);
        NSArray *items1 = TBArr(lr1[@"items"]);
        for (id it in items1) {
            NSDictionary *lineItem = TBDict(TBDict(it)[@"lineItemRenderer"]);
            NSString *t = TBText(lineItem[@"text"]);
            if (!t.length) continue;
            if ([t rangeOfString:@":"].location != NSNotFound && !v.lengthText.length && [t rangeOfString:@"·"].location == NSNotFound) {
                v.lengthText = t;
                v.lengthSeconds = TBSecondsFromLengthText(t);
            } else TBReadVideoMetadata(v, t);
        }
    }
    if (!v.publishedText.length) v.publishedText = TBText(tile[@"publishedTimeText"]) ?: TBText(metadata[@"publishedTimeText"]);
    v.viewCount = TBNumberFromText(v.viewsText);
    NSMutableArray *resumes = [NSMutableArray array];
    TBFindAll(tile, @"thumbnailOverlayResumePlaybackRenderer", resumes, 0);
    if (resumes.count) {
        double percent = TBDbl([TBDict(resumes[0]) objectForKey:@"percentDurationWatched"]);
        if (percent > 0 && v.lengthSeconds > 0) {
            v.position = (percent / 100.0) * v.lengthSeconds;
        }
    }
    if (watch[@"startTimeSeconds"]) {
        NSTimeInterval startSec = TBDbl(watch[@"startTimeSeconds"]);
        if (startSec > 0) v.position = startSec;
    }
    return v;
}

// Renderers that are items themselves; the walk does not descend into them
static NSSet *TBItemKeys(void)
{
    static NSSet *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[ @"videoRenderer", @"compactVideoRenderer", @"gridVideoRenderer", @"playlistVideoRenderer", @"playlistPanelVideoRenderer",
                                      @"videoWithContextRenderer", @"reelItemRenderer", @"shortsLockupViewModel", @"lockupViewModel", @"tileRenderer",
                                      @"channelRenderer", @"gridChannelRenderer", @"playlistRenderer", @"gridPlaylistRenderer", @"compactPlaylistRenderer", @"radioRenderer", @"compactRadioRenderer",
                                      @"continuationItemRenderer" ]];
    });
    return keys;
}

// Renderers nothing good comes out of (ads, movies to rent, radios); not descended into either
static NSSet *TBSkipKeys(void)
{
    static NSSet *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[ @"adSlotRenderer", @"promotedSparklesWebRenderer", @"promotedVideoRenderer", @"movieRenderer", @"compactMovieRenderer",
                                      @"showRenderer", @"searchRefinementCardRenderer", @"horizontalCardListRenderer",
                                      @"backgroundPromoRenderer", @"messageRenderer", @"didYouMeanRenderer", @"showingResultsForRenderer", @"infoPanelContainerRenderer",
                                      @"topbar", @"header", @"engagementPanels", @"playerOverlays", @"frameworkUpdates", @"responseContext",
                                      @"menu", @"menuRenderer", @"trackingParams", @"accessibility", @"searchFilterRenderer", @"sortFilterSubMenuRenderer", @"chipCloudRenderer",
                                      @"inlinePlaybackEndpoint", @"richThumbnail", @"channelThumbnailSupportedRenderers" ]];
    });
    return keys;
}

static void TBWalk(id node, NSMutableArray *items, NSMutableArray *continuations, NSInteger depth)
{
    if (depth > 60) return;
    if ([node isKindOfClass:[NSArray class]]) {
        for (id value in node) TBWalk(value, items, continuations, depth + 1);
        return;
    }
    if (![node isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *d = node;
    for (NSString *key in d) {
        id value = d[key];
        if ([TBSkipKeys() containsObject:key]) continue;
        if ([TBItemKeys() containsObject:key] && [value isKindOfClass:[NSDictionary class]]) {
            NSDictionary *r = value;
            id item = nil;
            if ([key isEqualToString:@"continuationItemRenderer"]) {
                NSString *token = TBStr(TBDict(TBDict(r[@"continuationEndpoint"])[@"continuationCommand"])[@"token"]);
                if (!token.length) token = TBStr(TBDict(r[@"continuationCommand"])[@"token"]);
                if (!token.length) token = TBStr(TBDict(r[@"continuationEndpoint"])[@"token"]);
                if (token.length) [continuations addObject:token];
                continue;
            }
            if ([key isEqualToString:@"lockupViewModel"]) {
                NSString *type = TBStr(r[@"contentType"]) ?: @"";
                if ([type rangeOfString:@"RADIO"].location != NSNotFound || [type rangeOfString:@"MIX"].location != NSNotFound || [type rangeOfString:@"PLAYLIST"].location != NSNotFound || [type rangeOfString:@"PODCAST"].location != NSNotFound || [type rangeOfString:@"ALBUM"].location != NSNotFound) item = TBPlaylistFromLockup(r);
                else if ([type rangeOfString:@"CHANNEL"].location != NSNotFound) item = TBChannelFromLockup(r);
                else item = TBVideoFromLockup(r);
            } else if ([key isEqualToString:@"shortsLockupViewModel"]) {
                item = TBShortFromLockup(r);
            } else if ([key isEqualToString:@"reelItemRenderer"]) {
                TBVideo *v = TBVideoFromRenderer(r);
                v.isShort = YES;
                item = v;
            } else if ([key isEqualToString:@"tileRenderer"]) {
                item = TBVideoFromTile(r);
            } else if ([key isEqualToString:@"videoRenderer"] || [key hasSuffix:@"VideoRenderer"] || [key isEqualToString:@"videoWithContextRenderer"]) {
                // (plain "videoRenderer" - the search results - has a small v, which the suffix test alone missed)
                item = TBVideoFromRenderer(r);
            } else if ([key isEqualToString:@"channelRenderer"] || [key isEqualToString:@"gridChannelRenderer"]) {
                item = TBChannelFromRenderer(r);
            } else {
                item = TBPlaylistFromRenderer(r);
                if ([key isEqualToString:@"radioRenderer"] || [key isEqualToString:@"compactRadioRenderer"]) [(TBPlaylist *)item setIsMix:YES];
            }
            if ([item isKindOfClass:[TBVideo class]]) {
                TBVideo *video = item;
                id count = r[@"viewCount"];
                if (!video.viewCount && [count respondsToSelector:@selector(longLongValue)]) video.viewCount = [count longLongValue];
                if (video.isShort && !video.viewsText.length) {
                    video.viewsText = TBShortCountText(r);
                    if (!video.viewsText.length) TBReadVideoMetadata(video, TBStr(r[@"accessibilityText"]));
                }
                if (!video.viewCount) video.viewCount = TBNumberFromText(video.viewsText);
            }
            if (item) [items addObject:item];
            continue;
        }
        if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) TBWalk(value, items, continuations, depth + 1);
    }
}

#pragma mark - Requests

static NSString *TBCommentCountLabel(NSString *text)
{
    if (!text.length || [text rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location == NSNotFound) return nil;
    NSString *value = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([[value lowercaseString] hasSuffix:@" comments"]) value = [value substringToIndex:value.length - @" comments".length];
    else if ([[value lowercaseString] hasSuffix:@" comment"]) value = [value substringToIndex:value.length - @" comment".length];
    else if ([[value lowercaseString] hasPrefix:@"comments "]) value = [value substringFromIndex:@"comments ".length];
    return value;
}

@implementation TBInnertube

+ (NSString *)visitorData
{
    @synchronized (self) {
        if (!sVisitorData.length) {
            sVisitorData = TBStr([[NSUserDefaults standardUserDefaults] stringForKey:@"TBVisitorData"]);
        }
        return sVisitorData;
    }
}

+ (void)setVisitorData:(NSString *)visitorData
{
    if (!visitorData.length) return;
    @synchronized (self) {
        if ([sVisitorData isEqualToString:visitorData]) return;
        sVisitorData = [visitorData copy];
        [[NSUserDefaults standardUserDefaults] setObject:sVisitorData forKey:@"TBVisitorData"];
    }
}

+ (TBHTTPTask *)ensureVisitorData:(void (^)(NSString *visitorData))completion
{
    NSString *existing = [self visitorData];
    if (existing.length) {
        if (completion) completion(existing);
        return nil;
    }
    return [self call:@"visitor_id" body:@{} client:TBClientWeb completion:^(NSDictionary *response, NSError *error) {
        NSString *fresh = TBStr(TBDict(response[@"responseContext"])[@"visitorData"]) ?: [self visitorData];
        if (fresh.length) [self setVisitorData:fresh];
        if (completion) completion(fresh);
    }];
}

+ (NSString *)userAgentForClient:(TBClient)client
{
    return [TBPlayerClient userAgentForClient:client];
}

+ (TBHTTPTask *)call:(NSString *)endpoint body:(NSDictionary *)body client:(TBClient)client
          completion:(void (^)(NSDictionary *response, NSError *error))completion
{
    return [self call:endpoint body:body client:client token:nil completion:completion];
}

+ (TBHTTPTask *)call:(NSString *)endpoint body:(NSDictionary *)body client:(TBClient)client token:(NSString *)token
          completion:(void (^)(NSDictionary *response, NSError *error))completion
{
    return [self call:endpoint body:body client:client token:token processingQueue:NULL completion:completion];
}

+ (TBHTTPTask *)call:(NSString *)endpoint body:(NSDictionary *)body client:(TBClient)client token:(NSString *)token
     processingQueue:(dispatch_queue_t)queue completion:(void (^)(NSDictionary *response, NSError *error))completion
{
    NSMutableDictionary *full = [body mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *language = [TBSettings contentLanguage];
    NSMutableDictionary *context = [[TBPlayerClient contextForClient:client language:language region:[TBSettings contentRegion]] mutableCopy];
    NSMutableDictionary *clientDict = [context[@"client"] mutableCopy];
    NSMutableDictionary *headers = [[TBPlayerClient headersForClient:client language:language] mutableCopy];
    if (client == TBClientWebEmbedded && [endpoint isEqualToString:@"player"]) {
        headers[@"Referer"] = [NSString stringWithFormat:@"https://www.youtube.com/embed/%@", [TBUtils urlEncode:TBStr(body[@"videoId"]) ?: @""]];
    }
    if (token.length) {
        headers[@"Authorization"] = [NSString stringWithFormat:@"Bearer %@", token];
    } else {
        NSString *visitor = [self visitorData];
        if (visitor.length) {
            clientDict[@"visitorData"] = visitor;
            headers[@"X-Goog-Visitor-Id"] = visitor;
        }
    }
    context[@"client"] = clientDict;
    full[@"context"] = context;
    NSString *url = [NSString stringWithFormat:@"%@%@?prettyPrint=false", TBInnertubeBase, endpoint];
    return [TBHTTP postJSON:url headers:headers object:full retries:1 processingQueue:queue completion:^(id json, NSInteger status, NSError *error) {
        NSDictionary *response = TBDict(json);
        if (!token.length) {
            NSString *freshVisitor = TBStr(TBDict(response[@"responseContext"])[@"visitorData"]);
            if (freshVisitor.length) [self setVisitorData:freshVisitor];
        }
        if (error && !response) {
            if (status >= 500) error = TBMakeError(TBErrorAPI, L(@"YouTube is not answering right now. Try again in a moment."));
            else if (status == 400 || status == 404) error = TBMakeError(TBErrorAPI, L(@"YouTube did not understand the request (it may have changed its API)."));
            completion(nil, error);
            return;
        }
        NSDictionary *apiError = TBDict(response[@"error"]);
        if (apiError) {
            completion(nil, TBMakeError(TBErrorAPI, TBStr(apiError[@"message"]) ?: L(@"YouTube returned an error.")));
            return;
        }
        completion(response, nil);
    }];
}

+ (NSArray *)itemsInNode:(id)node continuation:(NSString **)continuation
{
    NSMutableArray *items = [NSMutableArray array];
    NSMutableArray *tokens = [NSMutableArray array];
    TBWalk(node, items, tokens, 0);
    if (continuation) *continuation = tokens.lastObject;
    return items;
}

#pragma mark - Search

+ (TBHTTPTask *)search:(NSString *)query filter:(NSString *)filter continuation:(NSString *)continuation completion:(TBItemsCompletion)completion
{
    return [self search:query filter:filter continuation:continuation shortsOnly:NO completion:completion];
}

+ (TBHTTPTask *)popularShorts:(NSString *)continuation completion:(TBItemsCompletion)completion
{
    return [self search:@"#shorts" filter:nil continuation:continuation shortsOnly:YES completion:completion];
}

+ (TBHTTPTask *)search:(NSString *)query filter:(NSString *)filter continuation:(NSString *)continuation
            shortsOnly:(BOOL)shortsOnly completion:(TBItemsCompletion)completion
{
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (continuation.length) body[@"continuation"] = continuation;
    else {
        body[@"query"] = query ?: @"";
        if (filter.length) body[@"params"] = filter;
    }
    return [self call:@"search" body:body client:TBClientWeb completion:^(NSDictionary *response, NSError *error) {
        if (error) { completion(nil, nil, error); return; }
        NSString *next = nil;
        NSArray *items = [self itemsInNode:response continuation:&next];
        if (shortsOnly) {
            NSMutableArray *shorts = [NSMutableArray array];
            for (id item in items) {
                if (![item isKindOfClass:[TBVideo class]]) continue;
                TBVideo *video = item;
                if (!video.isShort && (video.lengthSeconds <= 0 || video.lengthSeconds > 60)) continue;
                video.isShort = YES;
                [shorts addObject:video];
            }
            completion(shorts, next, nil);
            return;
        }
        // YouTube pushes a shelf of two dozen shorts into the first page; here the videos, channels and playlists
        // come first and a handful of shorts follow (the Shorts tab is the place for them)
        NSMutableArray *regular = [NSMutableArray array], *shorts = [NSMutableArray array];
        for (id item in items) {
            if ([item isKindOfClass:[TBVideo class]] && [(TBVideo *)item isShort]) { if (shorts.count < 6) [shorts addObject:item]; }
            else [regular addObject:item];
        }
        if (regular.count) [regular addObjectsFromArray:shorts]; else regular = shorts;
        TBLog(@"Search '%@': %lu items (%lu shorts)%@", query ?: @"", (unsigned long)regular.count, (unsigned long)shorts.count, next.length ? @", more" : @"");
        completion(regular, next, nil);
    }];
}

+ (TBHTTPTask *)searchSuggestions:(NSString *)query completion:(void (^)(NSArray *suggestions, NSError *error))completion
{
    NSString *url = [NSString stringWithFormat:@"https://suggestqueries-clients6.youtube.com/complete/search?client=youtube&ds=yt&hl=%@&gl=%@&q=%@",
                     [TBSettings contentLanguage], [TBSettings contentRegion], [TBUtils urlEncode:query ?: @""]];
    return [TBHTTP get:url headers:@{ @"User-Agent": [self userAgentForClient:TBClientWeb] } completion:^(NSInteger status, NSData *body, NSDictionary *headers, NSError *error) {
        if (error) { completion(nil, error); return; }
        // window.google.ac.h(["query",[["suggestion",0,[...]],...],{...}])
        NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"";
        NSRange open = [text rangeOfString:@"("];
        NSRange close = [text rangeOfString:@")" options:NSBackwardsSearch];
        NSMutableArray *result = [NSMutableArray array];
        if (open.location != NSNotFound && close.location != NSNotFound && close.location > open.location) {
            id json = [TBUtils JSONObjectFromData:[[text substringWithRange:NSMakeRange(open.location + 1, close.location - open.location - 1)] dataUsingEncoding:NSUTF8StringEncoding]];
            NSArray *list = TBArr(TBArr(json).count > 1 ? TBArr(json)[1] : nil);
            for (id entry in list) {
                NSString *s = TBStr(TBArr(entry).count ? TBArr(entry)[0] : entry);
                if (s.length) [result addObject:s];
            }
        }
        completion(result, nil);
    }];
}

#pragma mark - Browse

+ (TBHTTPTask *)browse:(NSString *)browseId params:(NSString *)params continuation:(NSString *)continuation
            completion:(void (^)(NSDictionary *response, NSArray *items, NSString *continuation, NSError *error))completion
{
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (continuation.length) body[@"continuation"] = continuation;
    else {
        body[@"browseId"] = browseId ?: @"";
        if (params.length) body[@"params"] = params;
    }
    return [self call:@"browse" body:body client:TBClientWeb completion:^(NSDictionary *response, NSError *error) {
        if (error) { completion(nil, nil, nil, error); return; }
        NSString *next = nil;
        id scope = response;
        // a channel page: only the selected tab's content, not the links of the other tabs
        NSArray *tabs = TBArr(TBDict(TBDict(response[@"contents"])[@"twoColumnBrowseResultsRenderer"])[@"tabs"]);
        for (id tab in tabs) {
            NSDictionary *t = TBDict(TBDict(tab)[@"tabRenderer"]);
            if (TBBool(t[@"selected"]) && t[@"content"]) { scope = t[@"content"]; break; }
        }
        if (continuation.length) scope = response[@"onResponseReceivedActions"] ?: (response[@"onResponseReceivedEndpoints"] ?: response);
        NSArray *items = [self itemsInNode:scope continuation:&next];
        completion(response, items, next, nil);
    }];
}

+ (TBHTTPTask *)authenticatedBrowse:(NSString *)browseId params:(NSString *)params continuation:(NSString *)continuation
                         completion:(void (^)(NSDictionary *response, NSArray *items, NSString *continuation, NSError *error))completion
{
    if (![[TBAccount shared] isSignedIn]) {
        return [self browse:browseId params:params continuation:continuation completion:completion];
    }
    return [[TBAccount shared] withAccessToken:^(NSString *token, NSError *authError) {
        if (!token.length) {
            [self browse:browseId params:params continuation:continuation completion:completion];
            return;
        }
        NSMutableDictionary *body = [NSMutableDictionary dictionary];
        if (continuation.length) body[@"continuation"] = continuation;
        else {
            body[@"browseId"] = browseId ?: @"";
            if (params.length) body[@"params"] = params;
        }
        TBClient client = [[TBAccount shared] usesCustomOAuthClient] ? TBClientWeb : TBClientTV;
        [self call:@"browse" body:body client:client token:token completion:^(NSDictionary *response, NSError *error) {
            if (error) { completion(nil, nil, nil, error); return; }
            NSString *next = nil;
            id scope = response;
            NSArray *tabs = TBArr(TBDict(TBDict(response[@"contents"])[@"twoColumnBrowseResultsRenderer"])[@"tabs"]);
            for (id tab in tabs) {
                NSDictionary *t = TBDict(TBDict(tab)[@"tabRenderer"]);
                if (TBBool(t[@"selected"]) && t[@"content"]) { scope = t[@"content"]; break; }
            }
            if (continuation.length) scope = response[@"onResponseReceivedActions"] ?: (response[@"onResponseReceivedEndpoints"] ?: response);
            NSArray *items = [self itemsInNode:scope continuation:&next];
            completion(response, items, next, nil);
        }];
    }];
}

+ (TBChannel *)channelFromBrowseResponse:(NSDictionary *)response
{
    TBChannel *c = [[TBChannel alloc] init];
    NSDictionary *meta = TBDict(TBDict(response[@"metadata"])[@"channelMetadataRenderer"]);
    c.channelId = TBStr(meta[@"externalId"]);
    c.title = TBStr(meta[@"title"]);
    c.descriptionText = TBStr(meta[@"description"]);
    c.avatarURL = TBArtworkURL(meta[@"avatar"], TBChannelArtworkWidth(160));
    NSString *vanity = TBStr(meta[@"vanityChannelUrl"]);
    NSRange at = [vanity rangeOfString:@"@"];
    if (at.location != NSNotFound) c.handle = [vanity substringFromIndex:at.location];
    // the header: banner, subscriber count, the handle when the metadata has none
    NSDictionary *header = TBDict(response[@"header"]);
    NSDictionary *old = TBDict(header[@"c4TabbedHeaderRenderer"]);
    if (old) {
        if (!c.channelId.length) c.channelId = TBStr(old[@"channelId"]);
        if (!c.title.length) c.title = TBText(old[@"title"]);
        if (!c.avatarURL.length) c.avatarURL = TBArtworkURL(old[@"avatar"], TBChannelArtworkWidth(160));
        if (![TBUtils deviceIsOldGeneration]) c.bannerURL = TBArtworkURL(old[@"banner"], TBChannelBannerWidth());
        c.subscribersText = TBText(old[@"subscriberCountText"]);
        c.videoCountText = TBText(old[@"videosCountText"]);
        if (!c.handle.length) c.handle = TBText(old[@"channelHandleText"]);
    }
    NSDictionary *page = TBDict(TBDict(TBDict(header[@"pageHeaderRenderer"])[@"content"])[@"pageHeaderViewModel"]);
    if (page) {
        if (!c.title.length) c.title = TBStr(TBDict(header[@"pageHeaderRenderer"])[@"pageTitle"]);
        if (!c.avatarURL.length) c.avatarURL = TBArtworkURL(TBFindFirst(page[@"image"], @"avatarViewModel"), TBChannelArtworkWidth(160));
        if (![TBUtils deviceIsOldGeneration]) {
            id banner = page[@"banner"];
            NSInteger width = TBChannelBannerWidth();
            c.bannerURL = TBArtworkURL(banner, width) ?: TBArtworkURL(TBFindFirst(banner, @"image"), width)
                ?: TBArtworkURL(TBFindFirst(banner, @"imageViewModel"), width) ?: c.bannerURL;
        }
        NSArray *rows = TBArr(TBDict(TBDict(page[@"metadata"])[@"contentMetadataViewModel"])[@"metadataRows"]);
        for (id row in rows) {
            for (id part in TBArr(TBDict(row)[@"metadataParts"])) {
                NSString *text = TBText(TBDict(part)[@"text"]);
                if (!text.length) continue;
                if ([text hasPrefix:@"@"]) { if (!c.handle.length) c.handle = text; }
                else if (TBIsSubscriberCount(text)) c.subscribersText = text;
                else if ([text rangeOfString:@"video" options:NSCaseInsensitiveSearch].location != NSNotFound) c.videoCountText = text;
            }
        }
        if (!c.descriptionText.length) c.descriptionText = TBText(TBFindFirst(page[@"description"], @"description"));
    }
    // tabs
    NSMutableArray *tabs = [NSMutableArray array];
    for (id tab in TBArr(TBDict(TBDict(response[@"contents"])[@"twoColumnBrowseResultsRenderer"])[@"tabs"])) {
        NSDictionary *t = TBDict(TBDict(tab)[@"tabRenderer"]);
        NSString *title = TBStr(t[@"title"]);
        if (!title.length) continue;
        TBChannelTab *ct = [[TBChannelTab alloc] init];
        ct.title = title;
        ct.params = TBStr(TBDict(TBDict(t[@"endpoint"])[@"browseEndpoint"])[@"params"]);
        ct.selected = TBBool(t[@"selected"]);
        [tabs addObject:ct];
    }
    c.tabs = tabs;
    return c.channelId.length ? c : nil;
}

+ (TBHTTPTask *)channel:(NSString *)channelId params:(NSString *)params
             completion:(void (^)(TBChannel *channel, NSArray *items, NSString *continuation, NSError *error))completion
{
    return [self browse:channelId params:params continuation:nil completion:^(NSDictionary *response, NSArray *items, NSString *continuation, NSError *error) {
        if (error) { completion(nil, nil, nil, error); return; }
        TBChannel *channel = [self channelFromBrowseResponse:response];
        if (!channel) { completion(nil, nil, nil, TBMakeError(TBErrorAPI, L(@"This channel does not exist."))); return; }
        // items of the channel's own tab carry the channel's name when the API left it out
        for (id item in items) {
            if ([item isKindOfClass:[TBVideo class]]) {
                TBVideo *v = item;
                if (!v.channelName.length) { v.channelName = channel.title; v.channelId = channel.channelId; }
                if (!v.channelAvatarURL.length) v.channelAvatarURL = channel.avatarURL;
            }
        }
        completion(channel, items, continuation, nil);
    }];
}

+ (TBHTTPTask *)relatedContinuation:(NSString *)continuation completion:(TBItemsCompletion)completion
{
    return [self call:@"next" body:@{@"continuation": continuation ?: @""} client:TBClientWeb completion:^(NSDictionary *response, NSError *error) {
        if (error) { completion(nil, nil, error); return; }
        id scope = response[@"onResponseReceivedEndpoints"] ?: response[@"onResponseReceivedActions"] ?: response[@"continuationContents"] ?: response;
        NSString *next = nil;
        NSArray *items = [self itemsInNode:scope continuation:&next];
        completion(items, next, nil);
    }];
}

+ (TBHTTPTask *)playlistPage:(TBPlaylist *)playlist continuation:(NSString *)continuation
              completion:(void (^)(TBPlaylist *, NSArray *, NSString *, NSError *))completion
{
    if (!playlist.isMix && ![playlist.playlistId hasPrefix:@"RD"]) {
        if (!continuation.length) return [self playlist:playlist.playlistId completion:completion];
        return [self browse:nil params:nil continuation:continuation completion:^(NSDictionary *response, NSArray *items, NSString *next, NSError *error) {
            completion(playlist, items, next, error);
        }];
    }
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (continuation.length) body[@"continuation"] = continuation;
    else {
        body[@"playlistId"] = playlist.playlistId ?: @"";
        if (playlist.seedVideoId.length) body[@"videoId"] = playlist.seedVideoId;
        else if (playlist.playlistId.length == 13 && [playlist.playlistId hasPrefix:@"RD"]) body[@"videoId"] = [playlist.playlistId substringFromIndex:2];
        if (playlist.playlistParams.length) body[@"params"] = playlist.playlistParams;
    }
    return [self call:@"next" body:body client:TBClientWeb completion:^(NSDictionary *response, NSError *error) {
        if (error) { completion(nil, nil, nil, error); return; }
        NSDictionary *panel = TBWatchPlaylistPanel(TBDict(TBDict(response[@"contents"])[@"twoColumnWatchNextResults"]));
        if (!panel) panel = TBFindFirst(response[@"continuationContents"], @"playlistPanelContinuation");
        if (!panel) panel = TBFindFirst(response, @"playlistPanelContinuation");
        id scope = panel[@"contents"];
        if (!scope && continuation.length) scope = response[@"onResponseReceivedEndpoints"] ?: response[@"onResponseReceivedActions"];
        NSString *next = nil;
        NSArray *items = [self itemsInNode:scope continuation:&next];
        if (!next.length) {
            NSDictionary *data = TBFindFirst(panel[@"continuations"], @"nextContinuationData") ?: TBFindFirst(panel[@"continuations"], @"nextRadioContinuationData");
            next = TBStr(data[@"continuation"]);
        }
        if (!items.count && !continuation.length) {
            completion(nil, nil, nil, TBMakeError(TBErrorAPI, L(@"This Mix could not be loaded.")));
            return;
        }
        playlist.isMix = YES;
        if (TBText(panel[@"title"]).length) playlist.title = TBText(panel[@"title"]);
        if (!playlist.title.length) playlist.title = L(@"Mix");
        completion(playlist, items, next, nil);
    }];
}

+ (TBHTTPTask *)playlist:(NSString *)playlistId
              completion:(void (^)(TBPlaylist *playlist, NSArray *items, NSString *continuation, NSError *error))completion
{
    NSString *browseId = [playlistId hasPrefix:@"VL"] ? playlistId : [@"VL" stringByAppendingString:playlistId ?: @""];
    return [self browse:browseId params:nil continuation:nil completion:^(NSDictionary *response, NSArray *items, NSString *continuation, NSError *error) {
        if (error) { completion(nil, nil, nil, error); return; }
        TBPlaylist *p = [[TBPlaylist alloc] init];
        p.playlistId = [browseId substringFromIndex:2];
        NSDictionary *meta = TBDict(TBDict(response[@"metadata"])[@"playlistMetadataRenderer"]);
        p.title = TBStr(meta[@"title"]);
        p.descriptionText = TBStr(meta[@"description"]);
        NSDictionary *header = TBDict(TBDict(response[@"header"])[@"playlistHeaderRenderer"]);
        if (header) {
            if (!p.title.length) p.title = TBText(header[@"title"]);
            p.videoCountText = TBText(header[@"numVideosText"]);
            p.ownerName = TBText(header[@"ownerText"]);
            p.ownerId = TBBrowseIdIn(header[@"ownerText"]);
            p.thumbnailURL = TBThumbnailURL(TBFindFirst(header[@"playlistHeaderBanner"], @"thumbnail"));
        } else {
            NSDictionary *page = TBDict(TBDict(TBDict(TBDict(response[@"header"])[@"pageHeaderRenderer"])[@"content"])[@"pageHeaderViewModel"]);
            if (!p.title.length) p.title = TBStr(TBDict(TBDict(response[@"header"])[@"pageHeaderRenderer"])[@"pageTitle"]);
            NSArray *rows = TBArr(TBDict(TBDict(page[@"metadata"])[@"contentMetadataViewModel"])[@"metadataRows"]);
            for (id row in rows) {
                for (id part in TBArr(TBDict(row)[@"metadataParts"])) {
                    NSString *text = TBText(TBDict(part)[@"text"]);
                    NSString *owner = TBBrowseIdIn(part);
                    if (owner.length) { p.ownerId = owner; p.ownerName = text; }
                    else if ([text rangeOfString:@"video" options:NSCaseInsensitiveSearch].location != NSNotFound) p.videoCountText = text;
                }
            }
            p.thumbnailURL = TBThumbnailURL(TBFindFirst(page[@"heroImage"], @"image")) ?: TBThumbnailURL(TBFindFirst(response[@"sidebar"], @"thumbnail"));
        }
        if (!p.thumbnailURL.length) {
            for (id item in items) if ([item isKindOfClass:[TBVideo class]]) { p.thumbnailURL = [(TBVideo *)item thumbnailURLForWidth:480]; break; }
        }
        if (!p.title.length && !items.count) { completion(nil, nil, nil, TBMakeError(TBErrorAPI, L(@"This playlist does not exist or is private."))); return; }
        completion(p, items, continuation, nil);
    }];
}

+ (TBHTTPTask *)shelvesOfPage:(NSString *)browseId completion:(void (^)(NSArray *shelves, NSError *error))completion
{
    return [self browse:browseId params:nil continuation:nil completion:^(NSDictionary *response, NSArray *allItems, NSString *continuation, NSError *error) {
        if (error) { completion(nil, error); return; }
        NSMutableArray *shelves = [NSMutableArray array];
        NSMutableArray *renderers = [NSMutableArray array];
        TBFindAll(response, @"shelfRenderer", renderers, 0);
        TBFindAll(response, @"richShelfRenderer", renderers, 0);
        TBFindAll(response, @"reelShelfRenderer", renderers, 0);
        NSMutableSet *seen = [NSMutableSet set];
        for (NSDictionary *r in renderers) {
            NSString *title = TBText(r[@"title"]) ?: TBText(r[@"headerRenderer"]);
            NSArray *items = [self itemsInNode:r[@"content"] ?: (r[@"contents"] ?: r[@"items"]) continuation:NULL];
            NSMutableArray *fresh = [NSMutableArray array];
            for (id item in items) {
                NSString *key = [item isKindOfClass:[TBVideo class]] ? [(TBVideo *)item videoId] : ([item isKindOfClass:[TBPlaylist class]] ? [(TBPlaylist *)item playlistId] : [(TBChannel *)item channelId]);
                if (!key.length || [seen containsObject:key]) continue;
                [seen addObject:key];
                [fresh addObject:item];
            }
            if (!fresh.count) continue;
            TBShelf *shelf = [[TBShelf alloc] init];
            shelf.title = title.length ? title : L(@"Videos");
            shelf.items = fresh;
            NSDictionary *endpoint = TBFindFirst(r[@"endpoint"] ?: r[@"title"], @"browseEndpoint");
            shelf.browseId = TBStr(endpoint[@"browseId"]);
            shelf.params = TBStr(endpoint[@"params"]);
            [shelves addObject:shelf];
        }
        if (!shelves.count && allItems.count) {
            // no shelves, just a grid: one shelf with everything
            NSMutableArray *videos = [NSMutableArray array];
            for (id item in allItems) if ([item isKindOfClass:[TBVideo class]]) [videos addObject:item];
            if (videos.count) {
                TBShelf *shelf = [[TBShelf alloc] init];
                shelf.title = TBStr(TBDict(TBDict(response[@"metadata"])[@"channelMetadataRenderer"])[@"title"]) ?: L(@"Videos");
                shelf.items = videos;
                [shelves addObject:shelf];
            }
        }
        completion(shelves, nil);
    }];
}

+ (TBHTTPTask *)authenticatedShelvesOfPage:(NSString *)browseId completion:(void (^)(NSArray *shelves, NSError *error))completion
{
    if (![[TBAccount shared] isSignedIn]) {
        return [self shelvesOfPage:browseId completion:completion];
    }
    return [self authenticatedBrowse:browseId params:nil continuation:nil completion:^(NSDictionary *response, NSArray *allItems, NSString *continuation, NSError *error) {
        if (error) {
            [self shelvesOfPage:browseId completion:completion];
            return;
        }
        NSMutableArray *shelves = [NSMutableArray array];
        NSMutableArray *renderers = [NSMutableArray array];
        TBFindAll(response, @"shelfRenderer", renderers, 0);
        TBFindAll(response, @"richShelfRenderer", renderers, 0);
        TBFindAll(response, @"reelShelfRenderer", renderers, 0);
        TBFindAll(response, @"horizontalListRenderer", renderers, 0);
        TBFindAll(response, @"itemSectionRenderer", renderers, 0);
        NSMutableSet *seen = [NSMutableSet set];
        for (NSDictionary *r in renderers) {
            NSString *title = TBText(r[@"title"]) ?: TBText(r[@"headerRenderer"]);
            if (!title.length) title = TBText([TBDict(TBDict(r[@"header"])[@"shelfHeaderRenderer"]) objectForKey:@"title"]);
            NSString *shelfNext = nil;
            NSArray *items = [self itemsInNode:r[@"content"] ?: (r[@"contents"] ?: r[@"items"]) continuation:&shelfNext];
            NSMutableArray *fresh = [NSMutableArray array];
            for (id item in items) {
                NSString *key = [item isKindOfClass:[TBVideo class]] ? [(TBVideo *)item videoId] : ([item isKindOfClass:[TBPlaylist class]] ? [(TBPlaylist *)item playlistId] : [(TBChannel *)item channelId]);
                if (!key.length || [seen containsObject:key]) continue;
                [seen addObject:key];
                [fresh addObject:item];
            }
            if (!fresh.count) continue;
            TBShelf *shelf = [[TBShelf alloc] init];
            shelf.title = title.length ? title : L(@"Recommended");
            shelf.items = fresh;
            NSDictionary *endpoint = TBFindFirst(r[@"endpoint"] ?: r[@"title"], @"browseEndpoint");
            shelf.browseId = TBStr(endpoint[@"browseId"]);
            shelf.params = TBStr(endpoint[@"params"]);
            shelf.authenticated = YES;
            shelf.recommendations = [browseId isEqualToString:@"FEwhat_to_watch"];
            shelf.continuation = shelfNext.length ? shelfNext : (!shelf.browseId.length && shelf.recommendations ? continuation : nil);
            [shelves addObject:shelf];
        }
        if (!shelves.count && allItems.count) {
            NSMutableArray *videos = [NSMutableArray array];
            for (id item in allItems) if ([item isKindOfClass:[TBVideo class]]) [videos addObject:item];
            if (videos.count) {
                TBShelf *shelf = [[TBShelf alloc] init];
                shelf.title = TBStr(TBDict(TBDict(response[@"metadata"])[@"channelMetadataRenderer"])[@"title"]) ?: L(@"Recommended");
                shelf.items = videos;
                shelf.authenticated = YES;
                shelf.recommendations = [browseId isEqualToString:@"FEwhat_to_watch"];
                shelf.continuation = continuation;
                [shelves addObject:shelf];
            }
        }
        completion(shelves, nil);
    }];
}

+ (TBHTTPTask *)authenticatedGuide:(void (^)(NSDictionary *response, NSArray *channels, NSError *error))completion
{
    if (![[TBAccount shared] isSignedIn]) {
        if (completion) completion(nil, @[], nil);
        return nil;
    }
    return [[TBAccount shared] withAccessToken:^(NSString *token, NSError *authError) {
        if (!token.length) {
            if (completion) completion(nil, @[], authError);
            return;
        }
        TBClient client = [[TBAccount shared] usesCustomOAuthClient] ? TBClientWeb : TBClientTV;
        [self call:@"guide" body:@{} client:client token:token completion:^(NSDictionary *response, NSError *error) {
            if (error) { if (completion) completion(nil, nil, error); return; }
            NSMutableArray *channels = [NSMutableArray array];
            NSMutableArray *entries = [NSMutableArray array];
            TBFindAll(response, @"guideEntryRenderer", entries, 0);
            TBFindAll(response, @"guideItemRenderer", entries, 0);
            TBFindAll(response, @"compactLinkRenderer", entries, 0);
            TBFindAll(response, @"guideAccountRenderer", entries, 0);
            if (!entries.count) {
                TBFindAll(response, @"browseEndpoint", entries, 0);
            }
            NSMutableSet *seen = [NSMutableSet set];
            for (NSDictionary *entry in entries) {
                NSString *browseId = TBBrowseIdIn(entry);
                if (![browseId hasPrefix:@"UC"] || [seen containsObject:browseId]) continue;
                [seen addObject:browseId];
                TBChannel *c = [[TBChannel alloc] init];
                c.channelId = browseId;
                c.title = TBText(entry[@"formattedTitle"]) ?: (TBText(entry[@"title"]) ?: (TBText(entry[@"text"]) ?: TBText(entry[@"accessibility"])));
                if (!c.title.length) c.title = TBText(TBFindFirst(entry, @"text"));
                c.avatarURL = TBArtworkURL(entry[@"thumbnail"] ?: TBFindFirst(entry, @"thumbnail"), TBChannelArtworkWidth(160));
                [channels addObject:c];
            }
            if (channels.count > 0 || [[TBAccount shared] usesCustomOAuthClient]) {
                TBLog(@"authenticatedGuide: found %lu channels", (unsigned long)channels.count);
                if (completion) completion(response, channels, nil);
                return;
            }
            TBLog(@"authenticatedGuide (TV): 0 channels from guide, trying Web client guide...");
            [self call:@"guide" body:@{} client:TBClientWeb token:token completion:^(NSDictionary *webResp, NSError *webErr) {
                NSMutableArray *webEntries = [NSMutableArray array];
                TBFindAll(webResp, @"guideEntryRenderer", webEntries, 0);
                TBFindAll(webResp, @"guideItemRenderer", webEntries, 0);
                for (NSDictionary *entry in webEntries) {
                    NSString *browseId = TBBrowseIdIn(entry);
                    if (![browseId hasPrefix:@"UC"] || [seen containsObject:browseId]) continue;
                    [seen addObject:browseId];
                    TBChannel *c = [[TBChannel alloc] init];
                    c.channelId = browseId;
                    c.title = TBText(entry[@"formattedTitle"]) ?: (TBText(entry[@"title"]) ?: TBText(entry[@"text"]));
                    c.avatarURL = TBArtworkURL(entry[@"thumbnail"] ?: TBFindFirst(entry, @"thumbnail"), TBChannelArtworkWidth(160));
                    [channels addObject:c];
                }
                if (channels.count > 0) {
                    TBLog(@"authenticatedGuide (Web client guide): found %lu channels", (unsigned long)channels.count);
                    if (completion) completion(webResp, channels, nil);
                    return;
                }
                TBLog(@"authenticatedGuide (Web guide): 0 channels, trying FEsubscriptions extract...");
                [self authenticatedBrowse:@"FEsubscriptions" params:nil continuation:nil completion:^(NSDictionary *subResp, NSArray *subItems, NSString *subCont, NSError *subErr) {
                    for (id it in subItems) {
                        if ([it isKindOfClass:[TBChannel class]]) {
                            TBChannel *c = (TBChannel *)it;
                            if (c.channelId.length && ![seen containsObject:c.channelId]) {
                                [seen addObject:c.channelId];
                                [channels addObject:c];
                            }
                        } else if ([it isKindOfClass:[TBVideo class]]) {
                            TBVideo *v = (TBVideo *)it;
                            NSString *cid = v.channelId.length ? v.channelId : v.channelName;
                            if (cid.length && ![seen containsObject:cid]) {
                                [seen addObject:cid];
                                TBChannel *c = [[TBChannel alloc] init];
                                c.channelId = v.channelId.length ? v.channelId : [NSString stringWithFormat:@"channel:%@", v.channelName];
                                c.title = v.channelName.length ? v.channelName : @"Channel";
                                c.avatarURL = v.channelAvatarURL;
                                [channels addObject:c];
                            }
                        }
                    }
                    TBLog(@"authenticatedGuide (FEsubscriptions extract): found %lu channels", (unsigned long)channels.count);
                    if (completion) completion(subResp ?: response, channels, subErr ?: error);
                }];
            }];
        }];
    }];
}

+ (TBHTTPTask *)resolveURL:(NSString *)url completion:(void (^)(NSString *channelId, NSString *videoId, NSString *playlistId, NSError *error))completion
{
    return [self call:@"navigation/resolve_url" body:@{ @"url": url ?: @"" } client:TBClientWeb completion:^(NSDictionary *response, NSError *error) {
        if (error) { completion(nil, nil, nil, error); return; }
        NSDictionary *endpoint = TBDict(response[@"endpoint"]);
        NSString *channelId = TBStr(TBDict(endpoint[@"browseEndpoint"])[@"browseId"]);
        NSString *videoId = TBStr(TBDict(endpoint[@"watchEndpoint"])[@"videoId"]);
        NSString *playlistId = TBStr(TBDict(endpoint[@"watchEndpoint"])[@"playlistId"]);
        if ([channelId hasPrefix:@"VL"]) { playlistId = [channelId substringFromIndex:2]; channelId = nil; }
        if (!channelId.length && !videoId.length && !playlistId.length) { completion(nil, nil, nil, TBMakeError(TBErrorAPI, L(@"Nothing was found at this address."))); return; }
        completion(channelId, videoId, playlistId, nil);
    }];
}

#pragma mark - Watch page

+ (TBHTTPTask *)watchInfo:(NSString *)videoId completion:(void (^)(TBWatchInfo *info, NSError *error))completion
{
    return [self call:@"next" body:@{ @"videoId": videoId ?: @"" } client:TBClientWeb completion:^(NSDictionary *response, NSError *error) {
        if (error) { completion(nil, error); return; }
        TBWatchInfo *info = [[TBWatchInfo alloc] init];
        NSDictionary *results = TBDict(TBDict(response[@"contents"])[@"twoColumnWatchNextResults"]);
        NSDictionary *primary = TBFindFirst(results[@"results"], @"videoPrimaryInfoRenderer");
        NSDictionary *secondary = TBFindFirst(results[@"results"], @"videoSecondaryInfoRenderer");
        info.title = TBText(primary[@"title"]);
        NSDictionary *viewCount = TBDict(TBDict(primary[@"viewCount"])[@"videoViewCountRenderer"]);
        info.viewsText = TBText(viewCount[@"viewCount"]) ?: TBText(viewCount[@"shortViewCount"]);
        info.dateText = TBText(primary[@"dateText"]) ?: TBText(primary[@"relativeDateText"]);
        NSDictionary *like = TBFindFirst(primary[@"videoActions"], @"likeButtonViewModel");
        if (like) {
            NSDictionary *inner = TBDict(like[@"likeButtonViewModel"]) ?: like;
            NSDictionary *button = TBFindFirst(inner, @"buttonViewModel");
            info.likesText = TBStr(button[@"title"]);
        }
        if (!info.likesText.length) {
            NSDictionary *toggle = TBFindFirst(primary[@"videoActions"], @"toggleButtonRenderer");
            info.likesText = TBText(TBDict(toggle[@"defaultText"]));
        }
        NSDictionary *owner = TBDict(TBDict(secondary[@"owner"])[@"videoOwnerRenderer"]);
        if (owner) {
            TBChannel *c = [[TBChannel alloc] init];
            c.title = TBText(owner[@"title"]);
            c.channelId = TBBrowseIdIn(owner[@"title"]) ?: TBBrowseIdIn(owner[@"navigationEndpoint"]);
            c.avatarURL = TBArtworkURL(owner[@"thumbnail"], TBChannelArtworkWidth(160));
            c.subscribersText = TBText(owner[@"subscriberCountText"]) ?: TBText(owner[@"subscriberCount"]);
            // Collaborative videos can have several separately linked names in the owner title.
            // Pair the first channel's name with its endpoint; an ambiguous avatar is fetched by channel ID.
            for (id value in TBArr(TBDict(owner[@"title"])[@"runs"])) {
                NSDictionary *run = TBDict(value);
                NSString *channelId = TBBrowseIdIn(run);
                NSString *name = TBStr(run[@"text"]);
                if ([channelId hasPrefix:@"UC"] && name.length) {
                    c.channelId = channelId;
                    c.title = name;
                    break;
                }
            }
            if (!c.channelId.length) c.channelId = TBBrowseIdIn(owner);
            info.channel = c;
        }
        id descriptionNode = TBText(secondary[@"attributedDescription"]) ? secondary[@"attributedDescription"] : secondary[@"description"];
        info.descriptionText = TBText(descriptionNode);
        info.descriptionLinks = TBTextLinks(descriptionNode);
        // comments: the continuation of the comments section, and the count shown at its entry point
        for (id content in TBArr(TBDict(TBDict(results[@"results"])[@"results"])[@"contents"])) {
            NSDictionary *section = TBDict(TBDict(content)[@"itemSectionRenderer"]);
            if (!section) continue;
            NSString *identifier = TBStr(section[@"sectionIdentifier"]);
            if ([identifier isEqualToString:@"comment-item-section"]) {
                NSString *token = nil;
                [self itemsInNode:section continuation:&token];
                info.commentsToken = token;
                NSDictionary *messageRenderer = TBFindFirst(section, @"messageRenderer");
                NSString *message = TBText(messageRenderer[@"text"]);
                if (message.length && ([message rangeOfString:@"comments are turned off" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                    [message rangeOfString:@"comments are disabled" options:NSCaseInsensitiveSearch].location != NSNotFound)) info.commentsDisabled = YES;
            } else if ([identifier isEqualToString:@"comments-entry-point"]) {
                NSDictionary *entry = TBFindFirst(section, @"commentsEntryPointHeaderRenderer");
                info.commentCountText = TBText(entry[@"commentCount"]);
                if (!info.commentCountText.length) info.commentCountText = TBText(entry[@"commentCountText"]);
                if (TBBool(entry[@"commentsDisabled"])) info.commentsDisabled = YES;
            }
        }
        if (!info.commentsToken.length) {
            // the engagement panel carries the same continuation
            for (id panel in TBArr(response[@"engagementPanels"])) {
                NSDictionary *p = TBDict(TBDict(panel)[@"engagementPanelSectionListRenderer"]);
                if ([TBStr(p[@"panelIdentifier"]) isEqualToString:@"engagement-panel-comments-section"]) {
                    NSString *token = nil;
                    [self itemsInNode:p[@"content"] continuation:&token];
                    if (token.length) info.commentsToken = token;
                    NSDictionary *header = TBFindFirst(p[@"header"], @"engagementPanelTitleHeaderRenderer");
                    if (!info.commentCountText.length) info.commentCountText = TBText(header[@"contextualInfo"]);
                }
            }
        }
        if (!info.commentCountText.length) {
            NSDictionary *entry = TBFindFirst(results, @"commentsEntryPointHeaderRenderer");
            info.commentCountText = TBText(entry[@"commentCount"]) ?: TBText(entry[@"commentCountText"]);
        }
        if (!info.commentsToken.length) {
            // A disabled entry is distinct from a missing continuation or a zero-count thread.
            NSDictionary *entry = TBFindFirst(results, @"commentsEntryPointHeaderRenderer");
            if (TBBool(entry[@"commentsDisabled"]) || TBFindFirst(results, @"commentsDisabledRenderer")) info.commentsDisabled = YES;
            NSString *message = TBText(entry[@"headerText"]) ?: TBText(entry[@"title"]);
            if (message.length && ([message rangeOfString:@"comments are turned off" options:NSCaseInsensitiveSearch].location != NSNotFound || [message rangeOfString:@"comments are disabled" options:NSCaseInsensitiveSearch].location != NSNotFound)) info.commentsDisabled = YES;
            if (!info.commentsDisabled && !info.commentCountText.length && entry && TBBool(entry[@"isEmpty"])) info.commentCountText = @"0";
        }
        info.commentCountText = TBCommentCountLabel(info.commentCountText);
        NSString *relatedNext = nil;
        NSMutableArray *related = [NSMutableArray array];
        for (id item in [self itemsInNode:results[@"secondaryResults"] continuation:&relatedNext]) {
            if ([item isKindOfClass:[TBVideo class]] || [item isKindOfClass:[TBPlaylist class]]) [related addObject:item];
        }
        NSDictionary *panel = TBWatchPlaylistPanel(results);
        NSString *mixId = TBStr(panel[@"playlistId"]);
        if ([mixId hasPrefix:@"RD"]) {
            BOOL found = NO;
            for (id item in related) if ([item isKindOfClass:[TBPlaylist class]] && [[item playlistId] isEqualToString:mixId]) { found = YES; break; }
            if (!found) {
                TBPlaylist *mix = [[TBPlaylist alloc] init];
                mix.playlistId = mixId;
                mix.isMix = YES;
                mix.seedVideoId = videoId;
                mix.title = TBText(panel[@"title"]) ?: L(@"Mix");
                [related insertObject:mix atIndex:0];
            }
        }
        info.related = related;
        info.relatedContinuation = relatedNext;
        if (!info.title.length && !info.related.count) { completion(nil, TBMakeError(TBErrorAPI, L(@"This video is not available."))); return; }
        completion(info, nil);
    }];
}

+ (TBHTTPTask *)comments:(NSString *)token completion:(void (^)(NSArray *comments, NSString *continuation, NSString *countText, NSError *error))completion
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.minhtridotnet.tubie.comments", DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(queue, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
    });
    __block __weak TBHTTPTask *weakTask;
    TBHTTPTask *task = [self call:@"next" body:@{ @"continuation": token ?: @"" } client:TBClientWeb token:nil processingQueue:queue completion:^(NSDictionary *response, NSError *error) {
        TBHTTPTask *pending = weakTask;
        if (pending.isCancelled) return;
        if (error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!pending.isCancelled) completion(nil, nil, nil, error);
            });
            return;
        }
        // the texts: entity payloads keyed by comment id
        NSMutableDictionary *payloads = [NSMutableDictionary dictionary];
        NSMutableDictionary *surfaces = [NSMutableDictionary dictionary];
        NSMutableDictionary *toolbars = [NSMutableDictionary dictionary];   // toolbar state key -> state (hearted)
        for (id m in TBArr(TBDict(TBDict(response[@"frameworkUpdates"])[@"entityBatchUpdate"])[@"mutations"])) {
            NSDictionary *payload = TBDict(TBDict(m)[@"payload"]);
            NSDictionary *comment = TBDict(payload[@"commentEntityPayload"]);
            if (comment) {
                NSString *commentId = TBStr(TBDict(comment[@"properties"])[@"commentId"]);
                if (commentId) payloads[commentId] = comment;
            }
            NSDictionary *toolbar = TBDict(payload[@"engagementToolbarStateEntityPayload"]);
            if (toolbar) {
                NSString *key = TBStr(toolbar[@"key"]);
                if (key) toolbars[key] = toolbar;
            }
            NSDictionary *surface = TBDict(payload[@"commentSurfaceEntityPayload"]);
            if (surface) {
                NSString *mutationKey = TBStr(TBDict(m)[@"entityKey"]), *surfaceKey = TBStr(surface[@"key"]);
                if (mutationKey.length) surfaces[mutationKey] = surface;
                if (surfaceKey.length) surfaces[surfaceKey] = surface;
            }
        }
        // the order: the thread renderers of the continuation items
        NSMutableArray *threads = [NSMutableArray array];
        TBFindAll(response[@"onResponseReceivedEndpoints"] ?: response, @"commentThreadRenderer", threads, 0);
        NSMutableArray *viewModels = [NSMutableArray array];
        if (!threads.count) TBFindAll(response[@"onResponseReceivedEndpoints"] ?: response, @"commentViewModel", viewModels, 0);   // (replies have no thread)
        NSMutableArray *comments = [NSMutableArray array];
        NSArray *sources = threads.count ? threads : viewModels;
        for (NSDictionary *source in sources) {
            if (pending.isCancelled) return;
            NSDictionary *vm = threads.count ? (TBDict(TBDict(source[@"commentViewModel"])[@"commentViewModel"]) ?: TBDict(source[@"commentViewModel"])) : (TBDict(source[@"commentViewModel"]) ?: source);
            NSString *commentId = TBStr(vm[@"commentId"]);
            NSDictionary *payload = payloads[commentId ?: @""];
            if (!payload) continue;
            TBComment *c = [[TBComment alloc] init];
            c.commentId = commentId;
            NSDictionary *props = TBDict(payload[@"properties"]);
            c.text = TBText(props[@"content"]);
            c.textLinks = TBTextLinks(props[@"content"]);
            NSString *surfaceKey = TBStr(vm[@"commentSurfaceKey"]) ?: TBStr(props[@"commentSurfaceKey"]);
            NSDictionary *media = nil;
            NSMutableArray *previewURLs = [NSMutableArray array];
            NSMutableArray *animatedURLs = [NSMutableArray array];
            for (id node in @[surfaces[surfaceKey ?: @""] ?: @{}, vm ?: @{}, props ?: @{}, payload ?: @{}]) {
                NSDictionary *candidate = TBCommentAttachmentMetadata(node);
                if (!candidate) continue;
                if (!media || (![media[@"name"] length] && [candidate[@"name"] length])) media = candidate;
                for (NSString *url in candidate[@"urls"]) if (previewURLs.count < 3 && ![previewURLs containsObject:url]) [previewURLs addObject:url];
                for (NSString *url in candidate[@"animatedURLs"]) if (animatedURLs.count < 3 && ![animatedURLs containsObject:url]) [animatedURLs addObject:url];
            }
            if (media) {
                c.hasMediaAttachment = YES;
                c.mediaURL = previewURLs.firstObject;
                c.mediaPreviewURLs = previewURLs;
                c.mediaAnimatedURLs = animatedURLs;
                c.mediaName = media[@"name"];
            }
            c.publishedText = TBStr(props[@"publishedTime"]);
            c.isReply = TBInt(props[@"replyLevel"]) > 0;
            NSDictionary *author = TBDict(payload[@"author"]);
            c.authorName = TBStr(author[@"displayName"]);
            c.authorChannelId = TBStr(author[@"channelId"]);
            c.authorAvatarURL = TBImageURL(TBStr(author[@"avatarThumbnailUrl"]));
            c.isCreator = TBBool(author[@"isCreator"]);
            NSDictionary *toolbar = TBDict(payload[@"toolbar"]);
            c.likesText = TBStr(toolbar[@"likeCountNotliked"]) ?: TBStr(toolbar[@"likeCountLiked"]);
            if ([c.likesText isEqualToString:@"0"]) c.likesText = nil;
            c.replyCount = (NSInteger)TBNumberFromText(TBStr(toolbar[@"replyCount"]));
            NSDictionary *state = toolbars[TBStr(props[@"toolbarStateKey"]) ?: @""];
            c.isHearted = [TBStr(state[@"heartState"]) isEqualToString:@"TOOLBAR_HEART_STATE_HEARTED"];
            c.isPinned = TBDict(vm[@"pinnedText"]) != nil || TBFindFirst(source, @"pinnedCommentBadge") != nil;
            if (threads.count) {
                NSString *repliesToken = nil;
                [self itemsInNode:source[@"replies"] continuation:&repliesToken];
                c.repliesToken = repliesToken;
            }
            [comments addObject:c];
        }
        // the next page: the last continuation item outside the threads
        NSString *next = nil;
        NSMutableArray *tokens = [NSMutableArray array];
        for (id endpoint in TBArr(response[@"onResponseReceivedEndpoints"])) {
            NSDictionary *e = TBDict(endpoint);
            NSArray *items = TBArr(TBDict(e[@"appendContinuationItemsAction"])[@"continuationItems"]) ?: TBArr(TBDict(e[@"reloadContinuationItemsCommand"])[@"continuationItems"]);
            for (id item in items) {
                NSDictionary *cont = TBDict(TBDict(item)[@"continuationItemRenderer"]);
                NSString *t = TBStr(TBDict(TBDict(cont[@"continuationEndpoint"])[@"continuationCommand"])[@"token"])
                              ?: TBStr(TBDict(TBDict(TBDict(TBDict(cont[@"button"])[@"buttonRenderer"])[@"command"])[@"continuationCommand"])[@"token"]);
                if (t.length) [tokens addObject:t];
            }
        }
        next = tokens.lastObject;
        NSDictionary *header = TBFindFirst(response, @"commentsHeaderRenderer");
        NSString *countText = TBText(header[@"countText"]) ?: TBText(header[@"commentsCount"]);
        NSString *count = TBCommentCountLabel(countText);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!pending.isCancelled) completion(comments, next, count, nil);
        });
    }];
    weakTask = task;
    return task;
}

#pragma mark - Player

static NSString *TBFormatColor(NSDictionary *format)
{
    NSDictionary *color = TBDict(format[@"colorInfo"]);
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *key in @[@"primaries", @"transferCharacteristics", @"matrixCoefficients"]) {
        NSString *value = TBStr(color[key]);
        if (!value.length) continue;
        NSString *name = [[value componentsSeparatedByString:@"_"] lastObject];
        if (name.length && ![parts containsObject:name]) [parts addObject:name];
    }
    return [parts componentsJoinedByString:@" / "];
}

static NSString *TBGenerateCPN(void)
{
    const char chars[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_";
    char cpn[17];
    for (int i = 0; i < 16; i++) {
        cpn[i] = chars[arc4random_uniform(sizeof(chars) - 1)];
    }
    cpn[16] = '\0';
    return [NSString stringWithUTF8String:cpn];
}

+ (TBPlayerInfo *)playerInfoFromResponse:(NSDictionary *)response videoId:(NSString *)videoId
{
    TBPlayerInfo *info = [[TBPlayerInfo alloc] init];
    NSDictionary *status = TBDict(response[@"playabilityStatus"]);
    info.status = TBStr(status[@"status"]) ?: @"";
    info.statusReason = TBStr(status[@"reason"]) ?: TBText(TBFindFirst(status[@"errorScreen"], @"subreason"));
    NSDictionary *details = TBDict(response[@"videoDetails"]);
    info.videoId = TBStr(details[@"videoId"]) ?: videoId;
    info.title = TBStr(details[@"title"]);
    info.author = TBStr(details[@"author"]);
    info.channelId = TBStr(details[@"channelId"]);
    info.lengthSeconds = TBDbl(details[@"lengthSeconds"]);
    NSDictionary *micro = TBDict(TBDict(response[@"microformat"])[@"playerMicroformatRenderer"]);
    NSDictionary *broadcast = TBDict(micro[@"liveBroadcastDetails"]);
    [info updateLiveStateWithDetails:details broadcast:broadcast];
    NSTimeInterval resumeSec = TBDbl(details[@"initialStartTimeSeconds"]) ?: (TBDbl(details[@"playbackPosition"]) ?: TBDbl(details[@"startSeconds"]));
    if (resumeSec > 0) info.resumePosition = resumeSec;

    NSDictionary *tracking = TBDict(response[@"playbackTracking"]);
    info.playbackUrl = TBStr(TBDict(tracking[@"videostatsPlaybackUrl"])[@"baseUrl"]);
    info.watchtimeUrl = TBStr(TBDict(tracking[@"videostatsWatchtimeUrl"])[@"baseUrl"]);
    info.cpn = TBGenerateCPN();
    NSDictionary *audioConfig = TBDict(TBDict(response[@"playerConfig"])[@"audioConfig"]);
    NSNumber *loudness = audioConfig[@"loudnessDb"];
    if ([loudness isKindOfClass:[NSNumber class]] && isfinite(loudness.doubleValue)) info.loudnessDB = loudness;

    info.viewCount = (long long)TBDbl(details[@"viewCount"]);
    info.shortDescription = TBStr(details[@"shortDescription"]);
    info.thumbnailURL = TBThumbnailURL(details[@"thumbnail"]);
    NSDictionary *streaming = TBDict(response[@"streamingData"]);
    info.hlsManifestURL = [TBResolver streamURL:streaming[@"hlsManifestUrl"]];
    NSArray *formats = TBArr(streaming[@"formats"]) ?: @[];
    NSArray *adaptive = TBArr(streaming[@"adaptiveFormats"]) ?: @[];
    NSDictionary *trackRanks = [TBMediaSelection audioRanksForFormats:[formats arrayByAddingObjectsFromArray:adaptive]];
    info.hasAlternativeAudio = trackRanks.count > 1;
    for (NSNumber *rank in [trackRanks allValues]) info.bestAudioRank = MAX(info.bestAudioRank, rank.integerValue);
    NSMutableArray *progressive = [NSMutableArray array];
    for (NSDictionary *format in [TBPlayerClient progressiveFormatsFromFormats:formats trackRanks:trackRanks]) {
        if (![TBSettings allowsProgressiveHeight:[TBPlayerClient progressiveHeightForFormat:format]
            fps:TBDbl(format[@"fps"]) codecs:[TBMediaSelection codecsFromMIME:TBStr(format[@"mimeType"])]]) continue;
        TBProgressiveFormat *candidate = [[TBProgressiveFormat alloc] init];
        candidate.url = [TBPlayerClient directURLForFormat:format];
        candidate.itag = TBInt(format[@"itag"]);
        candidate.width = TBInt(format[@"width"]);
        candidate.frameRate = TBDbl(format[@"fps"]);
        candidate.codecs = [TBMediaSelection codecsFromMIME:TBStr(format[@"mimeType"])];
        candidate.colorDescription = TBFormatColor(format);
        candidate.height = [TBPlayerClient progressiveHeightForFormat:format];
        candidate.duration = TBDbl(format[@"approxDurationMs"]) / 1000.0;
        candidate.languageCode = TBStr(TBDict(format[@"audioTrack"])[@"languageCode"]);
        candidate.audioTrackId = TBStr(TBDict(format[@"audioTrack"])[@"id"]);
        candidate.audioTrackName = TBText(TBDict(format[@"audioTrack"])[@"displayName"]);
        candidate.audioRank = [TBMediaSelection audioRankForFormat:format trackRanks:trackRanks];
        info.bestAudioRank = MAX(info.bestAudioRank, candidate.audioRank);
        [progressive addObject:candidate];
    }
    info.progressiveCandidates = progressive;
    TBProgressiveFormat *first = progressive.firstObject;
    info.progressiveURL = first.url;
    info.progressiveHeight = first.height;
    info.progressiveAudioRank = first.audioRank;
    // adaptive MP4 files (DASH): H.264 pictures, AAC-LC sound - the media proxy remuxes them when there is no HLS
    NSMutableArray *dashVideo = [NSMutableArray array];
    NSMutableArray *dashAudio = [NSMutableArray array];
    for (id f in adaptive) {
        NSDictionary *format = TBDict(f);
        NSString *url = [TBPlayerClient directURLForFormat:format];
        NSString *mime = TBStr(format[@"mimeType"]) ?: @"";
        NSDictionary *initRange = TBDict(format[@"initRange"]), *indexRange = TBDict(format[@"indexRange"]);
        if (!url.length || ((!initRange || !indexRange) && !info.liveBroadcastEnded)) continue;
        NSString *codecs = [TBMediaSelection codecsFromMIME:mime];
        BOOL video = [mime hasPrefix:@"video/mp4;"] && [TBMediaSelection codecs:codecs requireVideo:YES requireAudio:NO] && [codecs rangeOfString:@","].location == NSNotFound;
        BOOL audio = [mime hasPrefix:@"audio/mp4;"] && [codecs isEqualToString:@"mp4a.40.2"];
        if (!video && !audio) continue;
        TBDashFormat *d = [[TBDashFormat alloc] init];
        d.itag = TBInt(format[@"itag"]);
        d.url = url;
        d.isAudio = audio;
        d.codecs = codecs;
        d.colorDescription = TBFormatColor(format);
        d.width = TBInt(format[@"width"]);
        d.height = TBInt(format[@"height"]);
        d.frameRate = TBDbl(format[@"fps"]);
        d.bitrate = TBInt(format[@"bitrate"]);
        d.initStart = (long long)TBDbl(initRange[@"start"]);
        d.initEnd = (long long)TBDbl(initRange[@"end"]);
        d.indexStart = (long long)TBDbl(indexRange[@"start"]);
        d.indexEnd = (long long)TBDbl(indexRange[@"end"]);
        d.contentLength = (long long)TBDbl(format[@"contentLength"]);
        if (info.liveBroadcastEnded && d.contentLength <= 0) {
            // The signed media URL can carry the file length even when adaptive metadata omits it.
            for (NSString *field in [[NSURL URLWithString:url].query componentsSeparatedByString:@"&"]) {
                if (![field hasPrefix:@"clen="]) continue;
                NSScanner *scanner = [NSScanner scannerWithString:[field substringFromIndex:5]];
                long long length = 0;
                if ([scanner scanLongLong:&length] && [scanner isAtEnd] && length > 0) d.contentLength = length;
                break;
            }
        }
        d.duration = TBDbl(format[@"approxDurationMs"]) / 1000.0;
        d.audioSampleRate = TBInt(format[@"audioSampleRate"]);
        d.audioChannels = TBInt(format[@"audioChannels"]);
        NSDictionary *track = TBDict(format[@"audioTrack"]);
        d.audioRank = [TBMediaSelection audioRankForFormat:format trackRanks:trackRanks];
        if (audio) info.bestAudioRank = MAX(info.bestAudioRank, d.audioRank);
        d.isDefaultAudio = d.audioRank >= TBAudioDefault;
        d.audioTrackName = TBText(track[@"displayName"]);
        d.languageCode = TBStr(track[@"languageCode"]);
        d.audioTrackId = TBStr(track[@"id"]);
        if (d.indexEnd <= d.indexStart || d.indexEnd > 2000000) {
            if (!info.liveBroadcastEnded || d.contentLength <= 0 || d.duration <= 0 || d.indexEnd > 2000000) continue;
            d.indexStart = d.indexEnd = 0;   // the proxy probes a bounded prefix for the sidx
        }
        [video ? dashVideo : dashAudio addObject:d];
    }
    [dashVideo sortUsingComparator:^NSComparisonResult(TBDashFormat *a, TBDashFormat *b) {
        NSInteger ah = MIN(a.width, a.height), bh = MIN(b.width, b.height);
        if (ah != bh) return ah > bh ? NSOrderedAscending : NSOrderedDescending;
        if (a.frameRate != b.frameRate) return a.frameRate > b.frameRate ? NSOrderedAscending : NSOrderedDescending;
        return a.bitrate < b.bitrate ? NSOrderedAscending : (a.bitrate > b.bitrate ? NSOrderedDescending : NSOrderedSame);
    }];
    info.dashVideo = dashVideo;
    TBDashFormat *bestAudio = nil;
    for (TBDashFormat *a in dashAudio) {
        if (!bestAudio || a.audioRank > bestAudio.audioRank || (a.audioRank == bestAudio.audioRank && a.bitrate > bestAudio.bitrate)) bestAudio = a;
    }
    info.dashAudio = bestAudio;
    NSMutableDictionary *audioById = [NSMutableDictionary dictionary];
    for (TBDashFormat *audio in dashAudio) {
        if (!audio.audioTrackId.length || !audio.url.length) continue;
        TBDashFormat *previous = audioById[audio.audioTrackId];
        if (!previous || audio.bitrate > previous.bitrate) audioById[audio.audioTrackId] = audio;
    }
    info.dashAudioCandidates = [audioById allValues];
    NSMutableArray *tracks = [NSMutableArray array];
    for (id t in TBArr(TBDict(TBDict(response[@"captions"])[@"playerCaptionsTracklistRenderer"])[@"captionTracks"])) {
        NSDictionary *track = TBDict(t);
        TBCaptionTrack *ct = [[TBCaptionTrack alloc] init];
        ct.url = TBStr(track[@"baseUrl"]);
        ct.languageCode = TBStr(track[@"languageCode"]);
        ct.name = TBText(track[@"name"]);
        ct.isAuto = [TBStr(track[@"kind"]) isEqualToString:@"asr"];
        if (ct.url.length) [tracks addObject:ct];
    }
    info.captionTracks = tracks;
    if (info.liveBroadcastEnded) {
        NSString *start = TBStr(broadcast[@"startTimestamp"]), *end = TBStr(broadcast[@"endTimestamp"]);
        if ([start hasSuffix:@"Z"] && [end hasSuffix:@"Z"]) {
            NSDate *startDate = TBDateFromISO(start), *endDate = TBDateFromISO(end);
            if (startDate && endDate && info.lengthSeconds <= 0)
                info.lengthSeconds = MAX(0, [endDate timeIntervalSinceDate:startDate]);
        }
    }
    info.publishDate = TBStr(micro[@"publishDate"]) ?: TBStr(micro[@"uploadDate"]);
    info.category = TBStr(micro[@"category"]);
    return info;
}

+ (TBHTTPTask *)player:(NSString *)videoId client:(TBClient)client completion:(void (^)(TBPlayerInfo *info, NSError *error))completion
{
    TBHTTPTask *outer = [[TBHTTPTask alloc] init];
    __block TBHTTPTask *visitorTask = nil, *authTask = nil, *requestTask = nil;
    outer.cancelBlock = ^{ [visitorTask cancel]; [authTask cancel]; [requestTask cancel]; };
    NSDictionary *body = @{ @"videoId": videoId ?: @"", @"contentCheckOk": @YES, @"racyCheckOk": @YES };
    NSDictionary *mediaHeaders = @{ @"User-Agent": [self userAgentForClient:client] };
    void (^attachHeaders)(TBPlayerInfo *) = ^(TBPlayerInfo *info) {
        if (!info) return;
        info.mediaUserAgent = mediaHeaders[@"User-Agent"];
        for (TBDashFormat *d in info.dashVideo) if (!d.httpHeaders.count) d.httpHeaders = mediaHeaders;
        if (info.dashAudio && !info.dashAudio.httpHeaders.count) info.dashAudio.httpHeaders = mediaHeaders;
        for (TBDashFormat *d in info.dashAudioCandidates) if (!d.httpHeaders.count) d.httpHeaders = mediaHeaders;
    };
    void (^authenticatedFallback)(TBPlayerInfo *, NSError *) = ^(TBPlayerInfo *anonInfo, NSError *anonError) {
        if (outer.isCancelled) return;
        if (![[TBAccount shared] isSignedIn] || client == TBClientVisionOS || client == TBClientAndroid || client == TBClientIOSProducer || client == TBClientWebEmbedded) {
            completion(anonInfo, anonError);
            return;
        }
        authTask = [[TBAccount shared] withAccessToken:^(NSString *token, NSError *authError) {
            if (outer.isCancelled) return;
            if (!token.length) { completion(anonInfo, anonError ?: authError); return; }
            requestTask = [self call:@"player" body:body client:client token:token completion:^(NSDictionary *response, NSError *error) {
                if (outer.isCancelled) return;
                TBPlayerInfo *info = response ? [self playerInfoFromResponse:response videoId:videoId] : nil;
                attachHeaders(info);
                if (info.isPlayable) completion(info, nil);
                else if (anonInfo) completion(anonInfo, anonError);
                else completion(info, error);
            }];
        }];
    };
    void (^anonymous)(TBPlayerInfo *, NSError *, BOOL) = ^(TBPlayerInfo *original, NSError *originalError, BOOL allowAuthFallback) {
        if (outer.isCancelled) return;
        requestTask = [self call:@"player" body:body client:client completion:^(NSDictionary *response, NSError *error) {
            if (outer.isCancelled) return;
            TBPlayerInfo *info = response ? [self playerInfoFromResponse:response videoId:videoId] : nil;
            attachHeaders(info);
            if (!info.isPlayable && allowAuthFallback && [[TBAccount shared] isSignedIn]) {
                authenticatedFallback(info, error);
                return;
            }
            if (!info.isPlayable && original.statusReason.length) completion(original, originalError);
            else completion(info, error);
        }];
    };
    if (client == TBClientVisionOS || client == TBClientIOSProducer || client == TBClientWebEmbedded || client == TBClientAndroid) {
        visitorTask = [self ensureVisitorData:^(NSString *visitorData) {
            if (outer.isCancelled) return;
            anonymous(nil, nil, NO);
        }];
        return outer;
    }
    BOOL tryAuthFirst = [[TBAccount shared] isSignedIn] && (client == TBClientTV || [[TBAccount shared] usesCustomOAuthClient]);
    if (tryAuthFirst) {
        authTask = [[TBAccount shared] withAccessToken:^(NSString *token, NSError *authError) {
            if (outer.isCancelled) return;
            if (!token.length) { anonymous(nil, authError, NO); return; }
            requestTask = [self call:@"player" body:body client:client token:token completion:^(NSDictionary *response, NSError *error) {
                if (outer.isCancelled) return;
                TBPlayerInfo *info = response ? [self playerInfoFromResponse:response videoId:videoId] : nil;
                attachHeaders(info);
                if (!info.isPlayable) { anonymous(info, error, NO); return; }
                completion(info, error);
            }];
        }];
    } else {
        anonymous(nil, nil, YES);
    }
    return outer;
}

+ (void)reportPlayback:(TBPlayerInfo *)info
{
    if (!info.playbackUrl.length || ![[TBAccount shared] isSignedIn]) return;
    [[TBAccount shared] withAccessToken:^(NSString *token, NSError *error) {
        if (!token.length) return;
        NSMutableString *url = [NSMutableString stringWithFormat:@"%@&cpn=%@&ns=yt&docid=%@", info.playbackUrl, info.cpn ?: @"", info.videoId ?: @""];
        [url appendString:@"&el=detailpage"];
        NSDictionary *headers = @{
            @"Authorization": [NSString stringWithFormat:@"Bearer %@", token],
            @"User-Agent": [self userAgentForClient:TBClientIOS]
        };
        [TBHTTP get:url headers:headers completion:^(NSInteger status, NSData *body, NSDictionary *respHeaders, NSError *err) {
            TBLog(@"Playback reported to YouTube for %@: HTTP %ld", info.videoId, (long)status);
        }];
    }];
}

+ (void)reportWatchtime:(TBPlayerInfo *)info position:(NSTimeInterval)position isPaused:(BOOL)isPaused isFinished:(BOOL)isFinished
{
    if (!info.watchtimeUrl.length || ![[TBAccount shared] isSignedIn] || info.isLive) return;
    [[TBAccount shared] withAccessToken:^(NSString *token, NSError *error) {
        if (!token.length) return;
        NSString *state = isFinished ? @"completed" : (isPaused ? @"paused" : @"playing");
        NSMutableString *url = [NSMutableString stringWithFormat:@"%@&cpn=%@&cmt=%.1f&state=%@&ns=yt&docid=%@",
                         info.watchtimeUrl, info.cpn ?: @"", position, state, info.videoId ?: @""];
        if (info.lengthSeconds > 0) {
            [url appendFormat:@"&len=%.1f", info.lengthSeconds];
        }
        [url appendString:@"&el=detailpage"];
        NSDictionary *headers = @{
            @"Authorization": [NSString stringWithFormat:@"Bearer %@", token],
            @"User-Agent": [self userAgentForClient:TBClientIOS]
        };
        [TBHTTP get:url headers:headers completion:^(NSInteger status, NSData *body, NSDictionary *respHeaders, NSError *err) {
            TBLog(@"Watchtime reported to YouTube for %@ (%.1f s, %@): HTTP %ld", info.videoId, position, state, (long)status);
        }];
    }];
}

@end
