#import <Foundation/Foundation.h>
#import "TBResolver.h"
#import "TBPlayerClient.h"
#import "TBMediaSelection.h"
#import "TBPlayback.h"
#import "TBRemux.h"
#import "TBPlaybackMetrics.h"
#import "TBQualityPolicy.h"
#import <math.h>
#import <float.h>

static NSData *Box(NSString *type,NSData *payload) {
    uint32_t length=CFSwapInt32HostToBig((uint32_t)payload.length+8);
    NSMutableData *result=[NSMutableData dataWithBytes:&length length:4];
    [result appendData:[type dataUsingEncoding:NSASCIIStringEncoding]];[result appendData:payload];return result;
}
static void CheckQualityPolicy(void)
{
    const struct { const char *model; int width, height, maximum, automatic, fps; } devices[] = {
        {"iPhone2,1", 320, 480, 360, 360, 30}, {"iPod3,1", 320, 480, 360, 360, 30},
        {"iPhone3,1", 640, 960, 720, 480, 30}, {"iPod4,1", 960, 640, 720, 480, 30},
        {"iPad1,1", 1024, 768, 720, 720, 30}, {"iPhone4,1", 640, 960, 1080, 720, 30},
        {"iPod5,1", 640, 1136, 1080, 720, 30}, {"iPad2,5", 768, 1024, 1080, 720, 30},
        {"iPad3,1", 1536, 2048, 1080, 1080, 30}, {"iPad3,4", 2048, 1536, 1080, 1080, 30},
        {"iPad3,5", 1536, 2048, 1080, 1080, 30}, {"iPad3,6", 1536, 2048, 1080, 1080, 30},
        {"iPad4,4", 1536, 2048, 1080, 1080, 60}, {"iPhone6,1", 640, 1136, 1080, 720, 60},
        {"iPhone5,1", 1136, 640, 1080, 720, 30}, {"iPhone5,3", 640, 1136, 1080, 720, 30}, {"iPhone8,2", 1242, 2208, 1080, 1080, 60}
    };
    for (unsigned i = 0; i < sizeof(devices) / sizeof(devices[0]); i++) {
        TBQualityPolicy limit = TBQualityForDevice(devices[i].model, devices[i].width, devices[i].height);
        NSCAssert(limit.maximum == devices[i].maximum && limit.automatic == devices[i].automatic, @"Device and Auto limits");
        NSCAssert(TBQualityAllows(limit, limit.maximum, devices[i].fps, 0), @"Manual maximum");
        NSCAssert(!TBQualityAllows(limit, limit.maximum, devices[i].fps + 1, 0), @"Reject excessive frame rates");
        NSCAssert(!TBQualityMatches(limit, limit.automatic + 1, 30, 0, 0), @"Auto must try another source");
    }
    TBQualityPolicy a6 = TBQualityForDevice("iPad3,4", 2048, 1536);
    NSCAssert(!TBQualityMatches(a6, 1080, 59.94, 1080, 0) && TBQualityMatches(a6, 1080, 30, 1080, 1), @"A6X 1080p limit");
    NSCAssert(TBQualityMatches(a6, 720, 59.94, 1080, 1) && TBQualityMatches(a6, 720, 60, 1080, 0), @"1080p30 falls back to 720p60");
    NSMutableArray *ladder = [NSMutableArray array];
    for (NSNumber *lines in @[@480, @720, @1080]) {
        TBVariant *variant = [[TBVariant alloc] init];
        variant.width = lines.integerValue * 16 / 9;
        variant.height = lines.integerValue;
        variant.frameRate = lines.integerValue == 480 ? 30 : 60;
        [ladder addObject:variant];
    }
    TBVariant *fallback = [TBMediaSelection orderedVariants:ladder quality:@"1080p30" policy:a6].firstObject;
    NSCAssert([[fallback title] isEqualToString:@"720p60"], @"Prefer 720p60 to 480p when 1080p60 is unsupported");
    TBVariant *fullHD = ladder.lastObject;
    fullHD.frameRate = 30;
    NSCAssert([TBMediaSelection orderedVariants:ladder quality:@"1080p30" policy:a6].firstObject == fullHD, @"Keep supported 1080p30");
    TBQualityPolicy phone = TBQualityForDevice("iPhone6,1", 640, 1136);
    NSCAssert(TBQualityMatches(phone, 720, 59.94, 720, 0) && !TBQualityMatches(phone, 720, 60, 720, 1), @"Height-only and explicit 30 fps preferences");
    NSCAssert(TBQualityMatches(phone, 1080, 60, 1080, 0) && !TBQualityMatches(phone, 1080, 60, 0, 0), @"Manual above Auto");
    NSCAssert([TBMediaSelection AVCLevelSupported:@"avc1.64002a" maximum:42] && ![TBMediaSelection AVCLevelSupported:@"avc1.64002a" maximum:41], @"AVC 4.2");
    TBVariant *portrait = [[TBVariant alloc] init];
    portrait.width = 720;
    portrait.height = 1280;
    portrait.frameRate = 59.94;
    NSCAssert([[portrait qualityKey] isEqualToString:@"720p60"], @"Portrait quality");
    portrait.frameRate = 30;
    NSCAssert([[portrait qualityKey] isEqualToString:@"720p30"], @"Separate rates");
}

static void CheckPlaybackMetrics(void)
{
    TBBufferWindow window = {0};
    NSCAssert(isnan(TBWindowAhead(&window, 0)), @"No timing information");
    TBRecordSpan(&window, (TBMediaSpan){4, 8});
    TBRecordSpan(&window, (TBMediaSpan){0, 4});
    TBRecordSpan(&window, (TBMediaSpan){4, 8});
    TBRecordSpan(&window, (TBMediaSpan){10, 16});
    NSCAssert(window.count == 3 && TBWindowAhead(&window, 2) == 6, @"Join out-of-order spans, ignore duplicates and stop at gaps");
    window = (TBBufferWindow){0};
    NSCAssert(isnan(TBWindowAhead(&window, 2)), @"Reset after seek");
    for (unsigned i = 0; i < 120; i++) TBRecordSpan(&window, (TBMediaSpan){i, i+1});
    NSCAssert(window.count == 96 && TBWindowAhead(&window, 100) == 20, @"Bounded delivery window");
    TBMediaTraffic start = {0, 0, 1}, end = {1024000, 0.5, 1};
    TBNetworkSample measured = TBMeasureNetwork(start, end, 1, 0);
    NSCAssert(measured.speedKbps == 16384 && measured.activityKBps == 1000, @"Use active transfer time for speed");
    TBNetworkSample idle = TBMeasureNetwork(end, end, 1, measured.speedKbps);
    NSCAssert(idle.activityKBps == 0 && idle.speedKbps == measured.speedKbps, @"Keep the last speed when idle");
    TBNetworkSample reset = TBMeasureNetwork(end, (TBMediaTraffic){0, 0, 2}, 1, idle.speedKbps);
    NSCAssert(reset.activityKBps == 0 && reset.speedKbps == 0, @"Reset measurements on a new source");
    NSCAssert(TBExtendBuffer(10, 12, 15) == 10 && TBExtendBuffer(10, 10, 15) == 15, @"Stop at buffer gaps");
    NSCAssert(TBExtendBuffer(10, NAN, 30) == 10 && TBExtendBuffer(10, 5, INFINITY) == 10, @"Ignore invalid ranges");
    NSCAssert(TBGraphLevel(600, 120) == 120 && TBGraphLevel(0, 120) == 0, @"Clamp graph height only");
    NSCAssert(TBGraphLevel(25000, 50000) == 60 && TBGraphLevel(128, 1024) == 15, @"Scale network graphs consistently");
}

int main(void) { @autoreleasepool {
    CheckPlaybackMetrics();
    CheckQualityPolicy();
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
    NSDictionary *dubTrack = @{@"id": @"en.10", @"displayName": @"English dubbed-auto", @"audioIsDefault": @YES};
    NSDictionary *originalTrack = @{@"id": @"es.4", @"displayName": @"Spanish original", @"audioIsDefault": @NO};
    NSMutableDictionary *dubMP4 = [mp4 mutableCopy]; dubMP4[@"audioTrack"] = dubTrack;
    NSMutableDictionary *originalMP4 = [hd mutableCopy]; originalMP4[@"audioTrack"] = originalTrack;
    NSCAssert(([TBPlayerClient progressiveFormatFromFormats:@[dubMP4, originalMP4]] == originalMP4), @"Original audio beats a dubbed default even at a different itag");
    NSMutableDictionary *unlabelledOriginal = [mp4 mutableCopy];
    unlabelledOriginal[@"audioTrack"] = @{@"id": @"es.4", @"audioIsDefault": @NO};
    NSDictionary *ranks = [TBMediaSelection audioRanksForFormats:@[dubMP4, originalMP4, unlabelledOriginal]];
    NSCAssert([TBMediaSelection audioRankForFormat:unlabelledOriginal trackRanks:ranks] == TBAudioOriginal, @"Track identity follows the original across itags");
    NSCAssert(![TBMediaSelection codecs:@"avc1.42001e,opus" requireVideo:YES requireAudio:YES], @"Unsupported audio must not be selected with AVC");
    NSURL *base = [NSURL URLWithString:@"https://media.example/live/master.m3u8"];
    NSString *master = @"#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"English dubbed\",DEFAULT=YES,URI=\"dub.m3u8\"\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Spanish original\",DEFAULT=NO,URI=\"orig.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=640x360,CODECS=\"avc1.42001e,mp4a.40.2\",AUDIO=\"a\"\nvideo.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=1000000,CODECS=\"vp09.00.10.08,mp4a.40.2\"\nvp9.m3u8\n";
    NSArray *renditions = nil;
    NSArray *variants = [TBMediaSelection variantsFromMaster:master baseURL:base audioRenditions:&renditions];
    TBAudioRendition *track = renditions.firstObject;
    NSCAssert(variants.count == 1 && renditions.count == 1 && track.audioRank == TBAudioOriginal && [track.url hasSuffix:@"/orig.m3u8"], @"One original HLS audio rendition per group; no VP9");
    TBAudioRendition *dubbed = track.alternates.firstObject;
    NSCAssert(track.alternates.count == 1 && [dubbed.url hasSuffix:@"/dub.m3u8"], @"Keep the manual alternate without changing the original default");
    TBPlaybackSource *audioSource = [[TBPlaybackSource alloc] init];
    audioSource.variants = variants;
    audioSource.audioRenditions = renditions;
    audioSource.selectedVariant = variants.firstObject;
    NSCAssert([audioSource availableAudioChoices].firstObject == dubbed, @"Expose the compatible alternate");
    audioSource.audioChoice = dubbed;
    NSCAssert([audioSource availableVariants].firstObject == variants.firstObject, @"A manual track stays with its compatible video group");
    TBAudioRendition *separate = [[TBAudioRendition alloc] init];
    separate.groupId = @"other"; separate.name = @"French";
    TBVariant *separateVariant = [[TBVariant alloc] init];
    separateVariant.audioGroup = separate.groupId;
    separate.compatibleVariants = @[separateVariant];
    audioSource.audioRenditions = @[track, separate];
    NSCAssert([[audioSource availableAudioChoices] containsObject:separate], @"A separate compatible audio group is selectable");
    audioSource.audioChoice = separate;
    NSCAssert([audioSource availableVariants].firstObject == separateVariant, @"Switching group also switches to its associated video");
    audioSource.audioChoice = nil;
    NSCAssert([audioSource availableVariants].firstObject == variants.firstObject, @"Original restores the original video group");
    track.languageCode = @"es-ES";
    dubbed.languageCode = @"en-US";
    TBAudioRendition *vietnamese = [[TBAudioRendition alloc] init];
    vietnamese.name = @"Tiếng Việt"; vietnamese.languageCode = @"vi-VN"; vietnamese.groupId = track.groupId;
    TBAudioRendition *duplicateEnglish = [[TBAudioRendition alloc] init];
    duplicateEnglish.name = @"English UK"; duplicateEnglish.languageCode = @"en-GB"; duplicateEnglish.groupId = track.groupId;
    separate.languageCode = @"fr";
    track.alternates = @[vietnamese, dubbed, duplicateEnglish];
    audioSource.audioRenditions = @[separate, track];
    NSCAssert(([[audioSource audioChoicesForLanguage:@"vi"] isEqualToArray:@[dubbed, vietnamese, separate]]), @"English then UI language, with regional duplicates removed");
    NSCAssert(([[audioSource audioChoicesForLanguage:@"en"] isEqualToArray:@[dubbed, separate, vietnamese]]), @"English UI does not duplicate English");
    track.languageCode = @"en";
    NSCAssert(([[audioSource audioChoicesForLanguage:@"vi"] isEqualToArray:@[vietnamese, separate]]), @"Original English is listed only once");
    TBPlaybackSource *mp4Source = [[TBPlaybackSource alloc] init];
    mp4Source.info = [[TBPlayerInfo alloc] init];
    TBProgressiveFormat *mainTrack = [[TBProgressiveFormat alloc] init];
    mainTrack.audioTrackId = @"ja.4"; mainTrack.url = @"https://media.example/main";
    TBProgressiveFormat *csTrack = [[TBProgressiveFormat alloc] init];
    csTrack.audioTrackId = @"cs-CZ.10"; csTrack.url = @"https://media.example/cs";
    TBProgressiveFormat *enTrack = [[TBProgressiveFormat alloc] init];
    enTrack.audioTrackId = @"en.10"; enTrack.url = @"https://media.example/en";
    mp4Source.progressiveURL = mainTrack.url;
    mp4Source.info.progressiveCandidates = @[mainTrack, csTrack, enTrack];
    NSCAssert(([[mp4Source audioChoicesForLanguage:@"cs"] isEqualToArray:@[enTrack, csTrack]]), @"MP4 language order uses track IDs");
    NSCAssert([TBMediaSelection legacyPlaylistIsCompatible:@"#EXTM3U\n#EXTINF:6,\nsegment.ts\n" baseURL:base], @"Legacy MPEG-TS must remain available");
    NSCAssert(![TBMediaSelection legacyPlaylistIsCompatible:@"#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:6,\nsegment.m4s\n" baseURL:base], @"Reject fragmented HLS on legacy players");
    NSString *closed = @"#EXTM3U\n#EXTINF:6,\n1.ts\n#EXTINF:4.5,\n2.ts\n#EXT-X-ENDLIST\n";
    NSString *newVersion = @"#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:6\n#EXT-X-SERVER-CONTROL:CAN-BLOCK-RELOAD=YES\n#EXTINF:6,\n1.ts\n#EXT-X-ENDLIST\n";
    NSString *legacyArchive = [TBMediaSelection legacyRecordingPlaylist:newVersion baseURL:base];
    NSCAssert([legacyArchive rangeOfString:@"#EXT-X-VERSION:3"].location != NSNotFound && [legacyArchive rangeOfString:@"SERVER-CONTROL"].location == NSNotFound && [TBMediaSelection completedPlaylistDuration:legacyArchive] == 6, @"A complete MPEG-TS archive only needs an older compatible playlist version");
    NSCAssert(![TBMediaSelection legacyRecordingPlaylist:@"#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:6,\npart.m4s\n#EXT-X-ENDLIST\n" baseURL:base], @"A fragmented MP4 recording cannot be downgraded by changing its HLS version");
    NSCAssert(![TBMediaSelection legacyRecordingPlaylist:@"#EXTM3U\n#EXT-X-GAP\n#EXTINF:6,\npart.ts\n#EXT-X-ENDLIST\n" baseURL:base], @"A playlist with a missing media segment is not a complete legacy recording");
    NSCAssert(fabs([TBMediaSelection completedPlaylistDuration:closed] - 10.5) < 0.01, @"Sum completed media segment durations");
    NSCAssert([TBMediaSelection completedPlaylistDuration:@"#EXTM3U\n#EXTINF:6,\n1.ts\n"] == 0, @"A live window is not a completed recording");
    NSCAssert([TBMediaSelection completedPlaylistDuration:@"#EXTM3U\n#EXTINF:6,\n#EXT-X-ENDLIST\n"] == 0, @"An incomplete segment list is invalid");
    NSCAssert([TBMediaSelection completedPlaylistDuration:@"#EXTM3U\n#EXTINF:nan,\n1.ts\n#EXT-X-ENDLIST\n"] == 0, @"Malformed durations are invalid");
    NSCAssert(![TBMediaSelection duration:55 coversRecording:3600] && [TBMediaSelection duration:3598 coversRecording:3600], @"Reject clipped archives while allowing metadata rounding");
    TBDashIndex *archiveIndex = [[TBDashIndex alloc] init];
    archiveIndex.format = [[TBDashFormat alloc] init];
    archiveIndex.format.contentLength = 100000;
    archiveIndex.timescale = 1000;
    TBDashFragment *archiveFragment = [[TBDashFragment alloc] init];
    archiveFragment.offset = 4096; archiveFragment.size = 50000; archiveFragment.duration = 3600000;
    archiveIndex.fragments = @[archiveFragment];
    NSCAssert([archiveIndex coversRecordingDuration:3600], @"A complete index within the file is usable");
    archiveFragment.duration = 55000;
    NSCAssert(![archiveIndex coversRecordingDuration:3600], @"A short index cannot represent an hour-long recording");
    archiveFragment.duration = 3600000; archiveFragment.size = 100000;
    NSCAssert(![archiveIndex coversRecordingDuration:3600], @"The recording index may not address bytes outside the advertised MP4");
    TBPlayerInfo *broadcast = [[TBPlayerInfo alloc] init];
    broadcast.status = @"OK";
    broadcast.lengthSeconds = 3600;
    [broadcast updateLiveStateWithDetails:@{@"isLiveContent": @YES} broadcast:@{}];
    NSCAssert(broadcast.liveBroadcastEnded && !broadcast.isLive, @"A finite on-demand video with live metadata is an archive");
    [broadcast updateLiveStateWithDetails:@{@"isLiveContent": @YES, @"isLive": @YES} broadcast:@{@"isLiveNow": @NO, @"endTimestamp": @"2026-12-01T00:00:00Z"}];
    NSCAssert(broadcast.liveBroadcastEnded && !broadcast.isLive, @"An explicit end overrides stale live metadata");
    [broadcast updateLiveStateWithDetails:@{@"isLiveContent": @YES, @"isLive": @YES} broadcast:@{@"isLiveNow": @YES}];
    NSCAssert(broadcast.isLive && !broadcast.liveBroadcastEnded, @"An active live stream retains its live playback path");
    [broadcast updateLiveStateWithDetails:@{@"isLiveContent": @YES, @"isPostLiveDvr": @YES} broadcast:@{}];
    NSCAssert(broadcast.liveBroadcastEnded && broadcast.isPostLiveDvr && !broadcast.isLive, @"Post-live DVR is distinguished from a current broadcast");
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
    NSMutableDictionary *dubAudio = [audio mutableCopy]; dubAudio[@"audioRank"] = @(-1); dubAudio[@"bitrate"] = @256000;
    NSMutableDictionary *originalAudio = [audio mutableCopy]; originalAudio[@"audioRank"] = @2; originalAudio[@"url"] = @"https://media.example/original";
    TBPlayerInfo *ranked = [TBResolver playerInfoFromResponse:@{@"adaptiveFormats":@[video,dubAudio,originalAudio]} videoId:@"test"];
    NSCAssert([ranked.dashAudio.url hasSuffix:@"/original"], @"Original AAC wins over higher bitrate dubbed AAC");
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
    NSMutableString *longPlaylist = [NSMutableString stringWithString:@"#EXTM3U\n"];
    for (NSUInteger i = 0; i < 17285; i++) [longPlaylist appendFormat:@"#EXTINF:1,\n%lu.ts\n", (unsigned long)i];
    [longPlaylist appendString:@"#EXT-X-ENDLIST\n"];
    NSCAssert([TBMediaSelection completedPlaylistDuration:longPlaylist] == 17285, @"4:48:05 with more than 16,384 segments");
    NSCAssert([TBMediaSelection legacyRecordingPlaylist:longPlaylist baseURL:base] != nil, @"Long legacy HLS remains playable");
    archiveIndex.format.contentLength = 6LL * 1024 * 1024 * 1024;
    archiveFragment.offset = 5LL * 1024 * 1024 * 1024;
    archiveFragment.size = 1024;
    archiveFragment.duration = 17285000;
    NSCAssert([archiveIndex coversRecordingDuration:17285], @"Keep ranges beyond 4 GiB intact");
    archiveFragment.offset = archiveIndex.format.contentLength - 1;
    NSCAssert(![archiveIndex coversRecordingDuration:17285], @"Reject a final range extending beyond the file");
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
