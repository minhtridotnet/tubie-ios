#import "TBResolver.h"
#import "TBMediaSelection.h"
#import <math.h>

static NSString *TBResolverString(id value) { return [value isKindOfClass:[NSString class]] ? value : nil; }
static double TBResolverNumber(id value) {
    double number=[value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0;
    return isfinite(number) && number > 0 ? MIN(number,1.0e12) : 0;
}

static NSInteger TBResolverInteger(id value) { return (NSInteger)MIN((double)NSIntegerMax,TBResolverNumber(value)); }

static TBAudioRank TBResolverAudioRank(id value, id track, id defaultAudio)
{
    if ([value isKindOfClass:[NSNumber class]] && [value integerValue] >= TBAudioDescriptive && [value integerValue] <= TBAudioOriginal) return [value integerValue];
    if ([track isKindOfClass:[NSDictionary class]]) return [TBMediaSelection audioRankForTrack:track];
    return [defaultAudio isEqual:@YES] ? TBAudioDefault : TBAudioUnknown;
}

@implementation TBResolver
+ (NSString *)streamURL:(id)value
{
    NSString *text=TBResolverString(value);
    NSURL *url=text.length ? [NSURL URLWithString:text] : nil;
    NSString *scheme=[url.scheme lowercaseString];
    return url.host.length && !url.user.length && !url.password.length && ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"]) ? text : nil;
}
+ (NSDictionary *)mediaHeaders:(id)value
{
    if (![value isKindOfClass:[NSDictionary class]]) return @{};
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    for (id key in value) {
        NSString *name=TBResolverString(key), *text=TBResolverString(value[key]);
        if (!name || !text || [text rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) continue;
        // Media requests never inherit the account's Authorization or Cookie headers.
        if ([@[@"user-agent",@"referer",@"origin",@"accept-language"] containsObject:[name lowercaseString]]) result[name]=text;
    }
    return result;
}
+ (TBPlayerInfo *)playerInfoFromResponse:(NSDictionary *)response videoId:(NSString *)videoId
{
    if (![response isKindOfClass:[NSDictionary class]]) return nil;
    NSString *returnedId=TBResolverString(response[@"id"]);
    if (returnedId.length && ![returnedId isEqualToString:videoId]) return nil;
    TBPlayerInfo *info=[[TBPlayerInfo alloc] init];
    info.videoId=videoId; info.title=TBResolverString(response[@"title"]); info.author=TBResolverString(response[@"author"]);
    info.channelId=TBResolverString(response[@"channelId"]); info.lengthSeconds=TBResolverNumber(response[@"duration"]);
    info.isLive=[response[@"isLive"] respondsToSelector:@selector(boolValue)] && [response[@"isLive"] boolValue];
    info.progressiveURL=[self streamURL:response[@"playUrl"]];
    info.progressiveHeight=TBResolverInteger(response[@"playHeight"]);
    NSString *mime = TBResolverString(response[@"playMimeType"]);
    NSString *playCodecs = [TBMediaSelection codecsFromMIME:mime];
    if ((mime.length && (![mime hasPrefix:@"video/mp4;"] || ![TBMediaSelection codecs:playCodecs requireVideo:YES requireAudio:YES] || ![TBMediaSelection legacyAVCLevelSupported:playCodecs oldDevice:NO])) || info.progressiveHeight > 720) info.progressiveURL = nil;
    info.progressiveAudioRank = TBResolverAudioRank(response[@"playAudioRank"], response[@"playAudioTrack"], nil);
    info.bestAudioRank = info.progressiveAudioRank;
    if (info.progressiveURL.length) {
        TBProgressiveFormat *candidate = [[TBProgressiveFormat alloc] init];
        candidate.url = info.progressiveURL; candidate.height = info.progressiveHeight;
        candidate.codecs = playCodecs;
        candidate.frameRate = TBResolverNumber(response[@"playFps"]);
        candidate.itag = TBResolverInteger(response[@"playItag"]);
        candidate.duration = info.lengthSeconds;
        candidate.audioRank = info.progressiveAudioRank;
        NSDictionary *track = [response[@"playAudioTrack"] isKindOfClass:[NSDictionary class]] ? response[@"playAudioTrack"] : nil;
        candidate.languageCode = TBResolverString(track[@"languageCode"]);
        candidate.audioTrackName = TBResolverString(track[@"displayName"]);
        candidate.audioTrackId = TBResolverString(track[@"id"]);
        info.progressiveCandidates = @[candidate];
    }
    info.hlsManifestURL=[self streamURL:response[@"hlsUrl"]];
    NSDictionary *mediaHeaders = [self mediaHeaders:response[@"httpHeaders"]];
    for (NSString *name in mediaHeaders) {
        if ([[name lowercaseString] isEqualToString:@"user-agent"]) info.mediaUserAgent = mediaHeaders[name];
    }
    NSArray *raw=[response[@"adaptiveFormats"] isKindOfClass:[NSArray class]] ? response[@"adaptiveFormats"] : @[];
    NSMutableArray *videos=[NSMutableArray array]; TBDashFormat *audio=nil;
    for (id object in raw) {
        if (![object isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *value=object;
        NSString *url=[self streamURL:value[@"url"]], *codec=TBResolverString(value[@"codecs"]);
        BOOL isAudio=[codec isEqualToString:@"mp4a.40.2"], isVideo=[TBMediaSelection codecs:codec requireVideo:YES requireAudio:NO] && [codec rangeOfString:@","].location == NSNotFound;
        if (!url || (!isAudio && !isVideo)) continue;
        TBDashFormat *format=[[TBDashFormat alloc] init];
        format.itag=TBResolverInteger(value[@"itag"]); if (format.itag <= 0) continue;
        format.url=url;format.codecs=codec;format.isAudio=isAudio;
        format.width=TBResolverInteger(value[@"width"]);format.height=TBResolverInteger(value[@"height"]);
        format.frameRate=TBResolverNumber(value[@"fps"]);format.bitrate=TBResolverInteger(value[@"bitrate"]);
        format.contentLength=(long long)TBResolverNumber(value[@"contentLength"]);format.duration=info.lengthSeconds;
        format.indexEnd=(long long)MIN(1048575.0,TBResolverNumber(value[@"indexEnd"]));
        format.audioSampleRate=TBResolverInteger(value[@"audioSampleRate"]);format.audioChannels=TBResolverInteger(value[@"audioChannels"]);
        format.audioRank = TBResolverAudioRank(value[@"audioRank"], value[@"audioTrack"], value[@"isDefaultAudio"]);
        format.isDefaultAudio = format.audioRank >= TBAudioDefault;
        NSDictionary *track = [value[@"audioTrack"] isKindOfClass:[NSDictionary class]] ? value[@"audioTrack"] : nil;
        format.languageCode = TBResolverString(track[@"languageCode"]);
        format.audioTrackId = TBResolverString(track[@"id"]);
        format.audioTrackName = TBResolverString(track[@"displayName"]);
        format.httpHeaders=[self mediaHeaders:value[@"httpHeaders"]];
        if (isAudio) {
            info.bestAudioRank = MAX(info.bestAudioRank, format.audioRank);
            if (!audio || format.audioRank > audio.audioRank || (format.audioRank == audio.audioRank && format.bitrate > audio.bitrate)) audio=format;
        } else if (format.width>0 && format.height>0) [videos addObject:format];
    }
    [videos sortUsingComparator:^NSComparisonResult(TBDashFormat *a,TBDashFormat *b) {
        NSInteger ah=MIN(a.width,a.height), bh=MIN(b.width,b.height);
        if (ah != bh) return ah>bh ? NSOrderedAscending : NSOrderedDescending;
        if (a.frameRate != b.frameRate) return a.frameRate > b.frameRate ? NSOrderedAscending : NSOrderedDescending;
        return a.bitrate>b.bitrate ? NSOrderedAscending : (a.bitrate<b.bitrate ? NSOrderedDescending : NSOrderedSame);
    }];
    info.dashAudio=audio;info.dashVideo=videos;
    if (!info.progressiveURL.length && !info.hlsManifestURL.length && !(audio && videos.count)) return nil;
    info.status=@"OK";return info;
}
@end
