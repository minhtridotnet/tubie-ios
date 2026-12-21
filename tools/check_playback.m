#import <Foundation/Foundation.h>
#import "TBResolver.h"
#import "TBPlayerClient.h"
#import "TBRemux.h"
#import <math.h>
#import <float.h>

static NSData *Box(NSString *type,NSData *payload) {
    uint32_t length=CFSwapInt32HostToBig((uint32_t)payload.length+8);
    NSMutableData *result=[NSMutableData dataWithBytes:&length length:4];
    [result appendData:[type dataUsingEncoding:NSASCIIStringEncoding]];[result appendData:payload];return result;
}
int main(void) { @autoreleasepool {
    NSArray *clients = [TBPlayerClient playbackClients];
    NSArray *names = @[@"VISIONOS", @"IOS_PRODUCER", @"WEB_EMBEDDED_PLAYER"];
    NSArray *versions = @[@"1.02", @"0.147.945", @"2.20260708.00.00"];
    NSArray *numbers = @[@"101", @"92", @"56"];
    NSCAssert(clients.count == names.count, @"Use a bounded native playback sequence");
    for (NSUInteger i = 0; i < clients.count; i++) {
        TBClient client = [clients[i] integerValue];
        NSDictionary *context = [TBPlayerClient contextForClient:client language:@"en" region:@"US"];
        NSDictionary *headers = [TBPlayerClient headersForClient:client language:@"en"];
        NSDictionary *fields = context[@"client"];
        NSCAssert([fields[@"clientName"] isEqual:names[i]] && [fields[@"clientVersion"] isEqual:versions[i]], @"Incorrect playback context");
        NSCAssert([headers[@"X-YouTube-Client-Name"] isEqual:numbers[i]] && [headers[@"X-YouTube-Client-Version"] isEqual:fields[@"clientVersion"]], @"Client headers must match context");
        NSCAssert([fields[@"userAgent"] isEqual:headers[@"User-Agent"]], @"User-Agent must match context");
        if (client == TBClientWebEmbedded) NSCAssert([context[@"thirdParty"][@"embedUrl"] length], @"Embedded client needs its embedding context");
        else NSCAssert(!context[@"thirdParty"], @"Native clients must not inherit embedded context");
    }
    NSString *muxed = @"video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"";
    NSDictionary *mp4 = @{@"itag":@18, @"height":@360, @"mimeType":muxed, @"url":@"https://media.example/360.mp4"};
    NSDictionary *hd = @{@"itag":@22, @"height":@720, @"mimeType":muxed, @"url":@"https://media.example/720.mp4"};
    NSDictionary *encrypted = @{@"itag":@18, @"height":@360, @"mimeType":muxed, @"url":@"https://media.example/protected", @"drmFamilies":@[@"widevine"]};
    NSDictionary *cipher = @{@"itag":@18, @"height":@360, @"mimeType":muxed, @"signatureCipher":@"s=example"};
    NSDictionary *silent = @{@"itag":@18, @"height":@360, @"mimeType":@"video/mp4; codecs=\"avc1.42001E\"", @"url":@"https://media.example/silent"};
    NSDictionary *webm = @{@"itag":@43, @"height":@360, @"mimeType":@"video/webm; codecs=\"vp8, vorbis\"", @"url":@"https://media.example/webm"};
    NSCAssert(([TBPlayerClient progressiveFormatFromFormats:@[hd, cipher, mp4]] == mp4), @"Prefer direct itag 18");
    NSCAssert(([TBPlayerClient progressiveFormatFromFormats:@[encrypted, cipher, silent, webm, hd]] == hd), @"Fall back to another compatible direct MP4");
    NSCAssert((![TBPlayerClient progressiveFormatFromFormats:@[encrypted, cipher, silent, webm, [NSNull null]]]), @"No direct compatible MP4 means try another stream");
    TBPlayerInfo *hls = [[TBPlayerInfo alloc] init];
    hls.status = @"OK";
    hls.hlsManifestURL = @"https://media.example/master.m3u8";
    NSCAssert(hls.isPlayable, @"HLS-only responses remain playable");
    hls.hlsManifestURL = nil;
    NSCAssert(!hls.isPlayable, @"OK without usable media is not playable");
    NSDictionary *video=@{@"itag":@134,@"url":@"https://media.example/video",@"codecs":@"avc1.4d401e",@"width":@640,@"height":@360,@"bitrate":@500000};
    NSDictionary *audio=@{@"itag":@140,@"url":@"https://media.example/audio",@"codecs":@"mp4a.40.2",@"bitrate":@128000,@"isDefaultAudio":@YES};
    // A bot-blocked/missing InnerTube response must not be needed to interpret independent resolver media.
    TBPlayerInfo *info=[TBResolver playerInfoFromResponse:@{@"id":@"jNQXAC9IVRw",@"duration":@240,@"adaptiveFormats":@[video,audio]} videoId:@"jNQXAC9IVRw"];
    NSCAssert((info.isPlayable && info.dashVideo.count==1 && info.dashAudio.itag==140),@"DASH-only source must be playable without HLS or progressive MP4");
    NSCAssert((info.dashAudio.indexEnd==0),@"Missing InnerTube byte ranges require bounded MP4 probing");
    NSCAssert((![TBResolver playerInfoFromResponse:@{@"id":@"wrong",@"playUrl":@"https://media.example/movie"} videoId:@"jNQXAC9IVRw"]),@"Response must belong to the requested video");
    NSCAssert((![TBResolver playerInfoFromResponse:@{@"adaptiveFormats":@[video]} videoId:@"jNQXAC9IVRw"]),@"Silent video cannot replace an audio/video source");
    NSCAssert((![TBResolver streamURL:@"file:///etc/passwd"] && ![TBResolver streamURL:@"https://user:password@media.example/movie"]),@"Reject nonmedia URLs and embedded credentials");
    NSDictionary *headers=[TBResolver mediaHeaders:@{@"Authorization":@"secret",@"Cookie":@"secret",@"User-Agent":@"media-client",@"Referer":@"bad\r\nheader"}];
    NSCAssert((headers.count==1 && [headers[@"User-Agent"] isEqualToString:@"media-client"]),@"Keep only safe media headers");
    TBPlayerInfo *progressive = [TBResolver playerInfoFromResponse:@{@"id":@"test", @"playUrl":@"https://media.example/prog", @"httpHeaders":headers} videoId:@"test"];
    NSCAssert([progressive.mediaUserAgent isEqualToString:@"media-client"], @"Keep the resolver's progressive media User-Agent");
    NSMutableDictionary *huge=[video mutableCopy];huge[@"width"]=@(DBL_MAX);huge[@"bitrate"]=@(INFINITY);huge[@"indexEnd"]=@(DBL_MAX);
    info=[TBResolver playerInfoFromResponse:@{@"adaptiveFormats":@[huge,audio]} videoId:@"jNQXAC9IVRw"];
    NSCAssert((info.dashVideo.count==1 && ((TBDashFormat *)info.dashVideo[0]).indexEnd<=1048575),@"Malformed numeric metadata must not overflow or request an unlimited index");
    // Actual MP4 parser: a truncated version-1 sidx must fail before its 64-bit fields are read.
    NSMutableData *sidx=[NSMutableData dataWithLength:24];((uint8_t *)sidx.mutableBytes)[0]=1;
    NSString *error=nil;TBDashFormat *format=[[TBDashFormat alloc] init];format.isAudio=YES;
    NSCAssert((![TBDashIndex indexWithData:Box(@"sidx",sidx) format:format error:&error]),@"Truncated sidx must be rejected");
    for (NSUInteger length=0;length<64;length++) {
        NSMutableData *malformed=[NSMutableData dataWithLength:length];
        [TBDashIndex indexWithData:Box(@"sidx",malformed) format:format error:NULL];
    }
    NSLog(@"Playback profiles, direct MP4/HLS selection, resolver, header isolation and truncated-index checks passed");
} return 0; }
