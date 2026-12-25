#import "TBWatchQueue.h"
#import "TBShortMetadata.h"
#import "TBPlaybackLog.h"
#import "TBDeviceFlow.h"
#import <Foundation/Foundation.h>
#import "TBPlaybackRequest.h"
#import "TBInnertube.h"
#import "TBSettings.h"
#import "TBMediaSelection.h"

// Exercise the real playback coordinator after its initiating stack has returned. Only the network
// and playback-format helpers are replaced; even cancelled requests can deliver a late callback.
@interface TBHTTPTask ()
@property (atomic) BOOL isCancelled;
@end
@implementation TBHTTPTask
- (void)cancel
{
    if (self.isCancelled) return;
    self.isCancelled = YES;
    dispatch_block_t block = self.cancelBlock;
    self.cancelBlock = nil;
    if (block) block();
}
@end

static NSMutableArray *pending;
static NSMutableArray *issued;
static NSMutableDictionary *playerInfos;
static NSDictionary *resolverReply;
static NSInteger headStatus;
static BOOL synchronousFirstPlayer;
static NSString *fixtureQuality;

@implementation TBSettings
+ (NSString *)preferredQuality { return fixtureQuality; }
@end

static TBHTTPTask *TBFixtureEnqueue(NSString *label, dispatch_block_t callback)
{
    TBHTTPTask *task = [[TBHTTPTask alloc] init];
    [issued addObject:@{ @"label": label, @"task": task }];
    [pending addObject:[callback copy]];
    return task;
}

static void Deliver(void)
{
    NSCAssert(pending.count, @"Expected another request");
    dispatch_block_t callback = pending[0];
    [pending removeObjectAtIndex:0];
    @autoreleasepool { callback(); }
}

static void Reset(void)
{
    NSCAssert(!pending.count, @"Previous fixture must have completed");
    pending = [NSMutableArray array];
    issued = [NSMutableArray array];
    playerInfos = [NSMutableDictionary dictionary];
    resolverReply = nil;
    headStatus = 200;
    synchronousFirstPlayer = NO;
    fixtureQuality = @"auto";
}

@implementation TBVideo
@end
@implementation TBPlaylist
@end

static NSArray *fixturePlaylistPage;
static NSString *fixturePlaylistNext;

static TBVideo *QueueVideo(NSString *videoId)
{
    TBVideo *video = [[TBVideo alloc] init];
    video.videoId = videoId;
    return video;
}

@implementation TBInnertube
+ (TBHTTPTask *)player:(NSString *)videoId client:(TBClient)client completion:(void (^)(TBPlayerInfo *, NSError *))completion
{
    TBPlayerInfo *info = playerInfos[@(client)];
    NSString *label = [NSString stringWithFormat:@"player:%ld", (long)client];
    if (synchronousFirstPlayer && !issued.count) {
        TBHTTPTask *task = [[TBHTTPTask alloc] init];
        [issued addObject:@{ @"label": label, @"task": task }];
        completion(info, nil);
        return task;
    }
    return TBFixtureEnqueue(label, ^{ completion(info, nil); });
}
+ (TBHTTPTask *)playlistPage:(TBPlaylist *)playlist continuation:(NSString *)continuation
              completion:(void (^)(TBPlaylist *, NSArray *, NSString *, NSError *))completion
{
    NSArray *items = fixturePlaylistPage;
    NSString *next = fixturePlaylistNext;
    return TBFixtureEnqueue(@"playlist", ^{ completion(playlist, items, next, nil); });
}

@end

@implementation TBHTTP
+ (TBHTTPTask *)request:(NSString *)method url:(NSString *)url headers:(NSDictionary *)headers body:(NSData *)body retries:(NSInteger)retries completion:(TBHTTPCompletion)completion
{
    if ([method isEqualToString:@"HEAD"]) {
        NSCAssert([headers[@"User-Agent"] isEqualToString:@"fixture-agent"], @"MP4 probe keeps client User-Agent");
        NSInteger status = headStatus;
        return TBFixtureEnqueue(@"HEAD", ^{ completion(status, nil, nil, nil); });
    }
    NSData *data = resolverReply ? [NSJSONSerialization dataWithJSONObject:resolverReply options:0 error:NULL] : nil;
    return TBFixtureEnqueue(@"resolver", ^{ completion(data ? 200 : 404, data, nil, nil); });
}
@end

@implementation TBPlayback
+ (TBVariant *)variantFrom:(NSArray *)variants forQuality:(NSString *)quality
{
    TBQualityPolicy policy = TBQualityForDevice("iPad3,4", 2048, 1536);
    return [TBMediaSelection orderedVariants:variants quality:quality policy:policy].firstObject;
}
+ (TBHTTPTask *)fetchMaster:(NSString *)url userAgent:(NSString *)agent recording:(BOOL)recording duration:(NSTimeInterval)duration completion:(void (^)(NSArray *, NSArray *, NSError *))completion
{
    BOOL success = [url hasSuffix:@"good.m3u8"] || (!recording && [url hasSuffix:@"partial.m3u8"]);
    TBVariant *variant = [[TBVariant alloc] init];
    variant.width = 1280;
    variant.height = 720;
    variant.frameRate = 60;
    if (recording) variant.recordingDuration = duration > 0 ? duration : 3600;
    return TBFixtureEnqueue(@"HLS", ^{ completion(success ? @[variant] : @[], @[], nil); });
}
+ (NSArray *)remuxVariantsForInfo:(TBPlayerInfo *)info
{
    if (!info.dashAudio || !info.dashVideo.count) return @[];
    NSMutableArray *variants = [NSMutableArray array];
    for (TBDashFormat *format in info.dashVideo) {
        TBVariant *variant = [[TBVariant alloc] init];
        variant.dash = format;
        [variants addObject:variant];
    }
    return variants;
}
+ (TBHTTPTask *)prepareRecordingVariants:(NSArray *)variants audio:(TBDashFormat *)audio completion:(void (^)(NSArray *, NSError *))completion
{
    NSMutableArray *ready = [NSMutableArray array];
    for (TBVariant *variant in variants) if (![variant.dash.url hasSuffix:@"bad-video"]) [ready addObject:variant];
    return TBFixtureEnqueue(@"DASH preflight", ^{ completion(ready, ready.count ? nil : [TBPlayback recordingErrorProcessing:NO]); });
}
+ (BOOL)patchDashFormatsIn:(TBPlayerInfo *)info withResolverFormats:(NSDictionary *)formats { return NO; }
+ (NSError *)errorForInfo:(TBPlayerInfo *)info { return [NSError errorWithDomain:@"fixture" code:1 userInfo:nil]; }
+ (NSError *)noMP4Error { return [NSError errorWithDomain:@"fixture" code:2 userInfo:nil]; }
+ (NSError *)badPlaylistError { return [NSError errorWithDomain:@"fixture" code:3 userInfo:nil]; }
+ (NSError *)recordingErrorProcessing:(BOOL)processing { return [NSError errorWithDomain:@"fixture" code:processing ? 4 : 5 userInfo:nil]; }
@end

static TBPlayerInfo *Info(NSString *progressive, NSString *hls)
{
    TBPlayerInfo *info = [[TBPlayerInfo alloc] init];
    info.status = @"OK";
    info.progressiveURL = progressive;
    info.progressiveHeight = progressive.length ? 360 : 0;
    info.hlsManifestURL = hls;
    info.mediaUserAgent = @"fixture-agent";
    return info;
}

static TBPlayerInfo *IndexedRecording(void)
{
    TBPlayerInfo *info = Info(nil, nil);
    info.liveBroadcastEnded = YES;
    info.lengthSeconds = 3600;
    TBDashFormat *video = [[TBDashFormat alloc] init];
    video.url = @"https://media.example/video";
    video.indexStart = 128; video.indexEnd = 4096; video.contentLength = 1000000; video.duration = 3600;
    TBDashFormat *audio = [[TBDashFormat alloc] init];
    audio.url = @"https://media.example/audio";
    audio.indexStart = 128; audio.indexEnd = 4096; audio.contentLength = 100000; audio.duration = 3600;
    info.dashVideo = @[video]; info.dashAudio = audio;
    return info;
}

static void CheckShorts(void)
{
    NSCAssert(TBShortPageSize(YES) == 18 && TBShortPageSize(NO) == 9, @"Initial Shorts counts");
    NSMutableArray *buffer = [NSMutableArray array];
    for (NSUInteger i = 0; i < 22; i++) [buffer addObject:@(i)];
    NSArray *firstPage = TBShortPage(buffer, TBShortPageSize(NO));
    NSArray *nextPage = TBShortPage(buffer, TBShortPageSize(NO));
    NSCAssert(firstPage.count == 9 && nextPage.count == 9 && buffer.count == 4, @"Retain surplus Shorts");
    NSCAssert([nextPage.firstObject integerValue] == 9 && [TBShortPage(buffer, 9) count] == 4, @"Ordered final page");
    NSDictionary *lockup = @{@"overlayMetadata": @{@"secondaryText": @{@"content": @"12K views"}}};
    NSDictionary *renderer = @{@"shortViewCountText": @{@"runs": @[@{@"text": @"12K"}, @{@"text": @" views"}]}};
    NSCAssert([TBShortCountText(lockup) isEqualToString:TBShortCountText(renderer)], @"Shorts view text");
    TBVideo *known = QueueVideo(@"known");
    known.viewCount = 12000;
    TBVideo *cached = QueueVideo(@"known"), *unknown = QueueVideo(@"missing");
    TBApplyShortCounts(@[known, cached, unknown]);
    NSCAssert(cached.viewCount == 12000 && unknown.viewCount == 0 && !unknown.viewsText.length, @"Cache only known counts");
}

int main(void)
{
    @autoreleasepool {
        CheckShorts();
        NSDictionary *customFields = TBDeviceTokenFields(@"test-id", @"test-secret", @"test-code", YES);
        NSCAssert([customFields[@"device_code"] isEqual:@"test-code"] && !customFields[@"code"], @"Use the limited-input device_code field");
        NSCAssert([customFields[@"grant_type"] isEqual:@"urn:ietf:params:oauth:grant-type:device_code"], @"Use the Google device grant");
        NSDictionary *tvFields = TBDeviceTokenFields(@"test-id", @"test-secret", @"test-code", NO);
        NSCAssert([tvFields[@"code"] isEqual:@"test-code"] && !tvFields[@"device_code"], @"Preserve the built-in TV flow");
        NSCAssert(TBDevicePollingInterval(@"slow_down", 5, NO) == 10 && TBDevicePollingInterval(@"authorization_pending", 10, NO) == 10, @"Keep Google's slower interval");
        NSCAssert(TBDevicePollingInterval(@"expired_token", 5, NO) == 0 && TBDevicePollingInterval(@"access_denied", 5, NO) == 0, @"Stop polling on terminal errors");
        NSArray *clients = [TBPlayerClient playbackClients];
        Reset();
        TBPlayerInfo *first = Info(nil, nil);
        first.title = @"Metadata from first client";
        playerInfos[clients[0]] = first;
        playerInfos[clients[1]] = Info(@"https://media.example/mp4", @"https://media.example/bad.m3u8");
        playerInfos[clients[2]] = Info(nil, @"https://media.example/good.m3u8");
        headStatus = 403;
        __block NSUInteger completions = 0;
        TBHTTPTask *outer;
        @autoreleasepool {
            outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
                completions++;
                NSCAssert(!error && source.variants.count == 1, @"A refused MP4 and bad HLS must fall through to the next client");
                NSCAssert([source.info.title isEqualToString:@"Metadata from first client"], @"Earlier metadata must survive fallback");
            }];
        }
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && !outer.cancelBlock, @"Finish exactly once and release the cancellation closure");

        for (NSString *manifest in @[@"good.m3u8", @"bad.m3u8"]) {
            Reset();
            fixtureQuality = @"1080p30";
            TBPlayerInfo *mixed = Info(@"https://media.example/sd.mp4", [@"https://media.example/" stringByAppendingString:manifest]);
            mixed.progressiveHeight = [manifest hasPrefix:@"good"] ? 480 : 720;
            playerInfos[clients[0]] = mixed;
            completions = 0;
            outer = [TBPlaybackRequest startVideo:@"test" clients:@[clients[0]] resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
                completions++;
                NSCAssert(!error, @"A usable SD fallback must survive a failed HD lookup");
                if ([manifest hasPrefix:@"good"]) {
                    TBVariant *selected = [TBPlayback variantFrom:source.variants forQuality:fixtureQuality];
                    NSCAssert([[selected title] isEqualToString:@"720p60"], @"Prefer HD over a working 480p MP4");
                } else {
                    NSCAssert(!source.hasHLS && source.progressiveHeight == 720, @"Retain the MP4 when HD fails");
                }
            }];
            while (pending.count) Deliver();
            NSCAssert(completions == 1 && issued.count == 3, @"Try HD once and finish");
        }
        Reset();
        for (NSNumber *duration in @[@3600, @10800, @17285]) {
            Reset();
            TBPlayerInfo *longVideo = Info(@"https://media.example/long.mp4", @"https://media.example/good.m3u8");
            longVideo.lengthSeconds = duration.doubleValue;
            longVideo.liveBroadcastEnded = duration.integerValue == 17285;
            playerInfos[clients[0]] = longVideo;
            completions = 0;
            outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
                completions++;
                NSCAssert(!error && source.hasHLS && source.info.lengthSeconds == duration.doubleValue, @"Use full HLS for long videos and recordings");
            }];
            while (pending.count) Deliver();
            NSCAssert(completions == 1 && issued.count == 2 && [issued[1][@"label"] isEqual:@"HLS"], @"Avoid a redundant MP4 probe");
        }
        Reset();
        TBPlayerInfo *longFallback = Info(@"https://media.example/long.mp4", @"https://media.example/bad.m3u8");
        longFallback.lengthSeconds = 17285;
        playerInfos[clients[0]] = longFallback;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && !source.hasHLS && source.progressiveURL.length, @"Fall back to progressive video after a failed manifest");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 3, @"Only probe the failed manifest once");
        Reset();
        playerInfos[clients[0]] = Info(@"https://media.example/long.mp4", @"https://media.example/good.m3u8");
        ((TBPlayerInfo *)playerInfos[clients[0]]).lengthSeconds = 17285;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            NSCAssert(NO, @"Cancelled long-video requests cannot start playback");
        }];
        Deliver();
        [outer cancel];
        Deliver();
        Reset();
        synchronousFirstPlayer = YES;
        playerInfos[clients[1]] = Info(@"https://media.example/mp4", nil);
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            NSCAssert(NO, @"Cancelled work must never complete");
        }];
        NSCAssert(issued.count == 2, @"Second client must start after synchronous failure");
        TBHTTPTask *active = issued[1][@"task"];
        [outer cancel];
        NSCAssert(active.isCancelled, @"Cancel the active request even after synchronous completion of the first");
        Deliver(); // force a stale callback after cancellation
        NSCAssert(issued.count == 2 && !pending.count, @"Late callbacks must not restart playback");

        Reset();
        resolverReply = @{@"id": @"test", @"playUrl": @"https://media.example/resolved", @"playHeight": @360};
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:@"http://resolver.example/resolve" preferProgressive:YES mp4Only:YES forceResolver:YES completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.progressiveURL.length, @"Resolver-only MP4 path must still work");
        }];
        Deliver();
        NSCAssert(completions == 1 && !outer.cancelBlock && !pending.count, @"Resolver completion must release request ownership");

        Reset();
        TBPlayerInfo *dub = Info(@"https://media.example/dub", nil);
        dub.progressiveAudioRank = TBAudioDubbed;
        TBPlayerInfo *original = Info(@"https://media.example/original", nil);
        original.progressiveAudioRank = TBAudioOriginal;
        original.bestAudioRank = TBAudioOriginal;
        playerInfos[clients[0]] = dub; playerInfos[clients[1]] = original;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && [source.progressiveURL hasSuffix:@"/original"], @"Continue past a playable dub to find original audio");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1, @"Complete original audio search exactly once");

        Reset();
        TBPlayerInfo *alternatives = Info(@"https://media.example/18", nil);
        TBProgressiveFormat *p18 = [[TBProgressiveFormat alloc] init]; p18.itag = 18; p18.url = alternatives.progressiveURL; p18.height = 360;
        TBProgressiveFormat *p22 = [[TBProgressiveFormat alloc] init]; p22.itag = 22; p22.url = @"https://media.example/22"; p22.height = 720;
        alternatives.progressiveCandidates = @[p18, p22];
        playerInfos[clients[0]] = alternatives;
        NSString *failed = [NSString stringWithFormat:@"client:%ld:mp4:18:", (long)[clients[0] integerValue]];
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO live:NO excluding:[NSSet setWithObject:failed] recordingOnly:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && [source.progressiveURL hasSuffix:@"/22"], @"A failed itag must be skipped even if the URL was regenerated");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 2, @"Only probe the unfailed candidate");

        Reset();
        TBPlayerInfo *live = Info(nil, nil); live.isLive = YES;
        TBPlayerInfo *liveHLS = Info(nil, @"https://media.example/good.m3u8"); liveHLS.isLive = YES;
        playerInfos[clients[0]] = live; playerInfos[@(TBClientAndroid)] = liveHLS;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:@"http://resolver.example/resolve" preferProgressive:YES mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.isLive && source.hasHLS, @"Discovered live streams should take the live HLS fallback");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 3, @"Try Android next and skip VOD clients/resolver for live streams");

        Reset();
        TBPlayerInfo *staleLive = Info(nil, @"https://media.example/good.m3u8");
        staleLive.isLive = YES;
        TBPlayerInfo *recording = Info(@"https://media.example/recording.mp4", nil);
        recording.lengthSeconds = 3600;
        playerInfos[clients[0]] = staleLive;
        playerInfos[clients[1]] = recording;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO live:NO excluding:nil recordingOnly:YES completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && !source.isLive && [source.progressiveURL hasSuffix:@"/recording.mp4"], @"After the live stream ends, skip the old live window and resolve the recording");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 3, @"No live-client detour or HLS request for the stale live window");

        Reset();
        TBPlayerInfo *endedHLS = Info(nil, @"https://media.example/good.m3u8");
        endedHLS.liveBroadcastEnded = YES;
        playerInfos[clients[0]] = endedHLS;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO live:YES excluding:nil recordingOnly:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && !source.isLive && source.hasHLS, @"An end timestamp overrides a stale live hint even without a duration");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1, @"Return the finished broadcast as on-demand HLS");

        Reset();
        TBPlayerInfo *partialArchive = Info(nil, @"https://media.example/partial.m3u8");
        partialArchive.liveBroadcastEnded = YES;
        partialArchive.lengthSeconds = 3600;
        playerInfos[clients[0]] = partialArchive;
        playerInfos[@(TBClientIOS)] = Info(nil, @"https://media.example/good.m3u8");
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.hasHLS && !source.isLive && source.info.liveBroadcastEnded && source.info.lengthSeconds == 3600,
                      @"Reject a live window and accept a complete archive from the extra iOS client even without fresh duration metadata");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 7, @"Archive-only client fallback is bounded");

        Reset();
        playerInfos[clients[1]] = IndexedRecording();
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.isRemuxed && !source.isLive && source.info.dashAudio.recordingDuration == 3600 &&
                      [(TBVariant *)source.variants.firstObject dash].recordingDuration == 3600,
                      @"A long recording may use indexed adaptive MP4 as a final fallback, with full-duration validation");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 6, @"Preflight adaptive playback after checking the other archive clients");

        Reset();
        TBPlayerInfo *badArchive = IndexedRecording(), *goodArchive = IndexedRecording();
        ((TBDashFormat *)badArchive.dashVideo.firstObject).url = @"https://media.example/bad-video";
        playerInfos[clients[0]] = badArchive;
        playerInfos[clients[1]] = goodArchive;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.info == goodArchive, @"An unplayable first fragment must fall through to another archive candidate");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 7, @"The archive preflights are bounded and sequential");

        Reset();
        playerInfos[clients[0]] = IndexedRecording();
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) { completions++; }];
        while (issued.count < 6 && pending.count) Deliver();
        NSCAssert([issued.lastObject[@"label"] isEqual:@"DASH preflight"], @"The cancellable request reaches archive validation");
        [outer cancel];
        while (pending.count) Deliver();
        NSCAssert(completions == 0 && issued.count == 6, @"A late preflight result cannot restart a cancelled recording");

        Reset();
        TBPlayerInfo *twoRenditions = IndexedRecording();
        TBDashFormat *high = twoRenditions.dashVideo.firstObject;
        high.itag = 137;
        TBDashFormat *low = IndexedRecording().dashVideo.firstObject;
        low.itag = 136;
        low.indexStart = low.indexEnd = 0;
        twoRenditions.dashVideo = @[high, low];
        playerInfos[clients[0]] = twoRenditions;
        NSString *sourceKey = [NSString stringWithFormat:@"client:%ld:dash", (long)[clients[0] integerValue]];
        TBVariant *failedVariant = [[TBVariant alloc] init]; failedVariant.dash = high;
        NSString *failedQuality = TBRecordingVariantKey(sourceKey, failedVariant);
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO live:NO excluding:[NSSet setWithObject:failedQuality] recordingOnly:YES completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.variants.count == 1 && [(TBVariant *)source.variants.firstObject dash].itag == 136, @"Reject only the failed rendition and probe an archive with missing index metadata");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1, @"An alternate rendition remains usable");

        Reset();
        TBPlayerInfo *incomplete = IndexedRecording();
        incomplete.dashAudio.duration = 55;
        playerInfos[clients[0]] = incomplete;
        playerInfos[clients[1]] = IndexedRecording();
        NSString *failedDash = [NSString stringWithFormat:@"client:%ld:dash", (long)[clients[1] integerValue]];
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO live:NO excluding:[NSSet setWithObject:failedDash] recordingOnly:YES completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!source && error.code == 5, @"Reject a truncated archive and skip previously failed adaptive playback");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1, @"Failed archive lookup completes once");

        Reset();
        playerInfos[clients[0]] = staleLive;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO live:NO excluding:nil recordingOnly:YES completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!source && error.code == 4, @"A recording that is still processing reports failure to the bounded UI retry");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && !outer.cancelBlock, @"An unavailable recording completes and releases its request");

        Reset();
        TBPlayerInfo *unknownMP4 = Info(@"https://media.example/unknown.mp4", nil);
        TBPlayerInfo *originalMP4 = Info(@"https://media.example/original.mp4", nil);
        originalMP4.progressiveAudioRank = TBAudioOriginal;
        playerInfos[clients[0]] = unknownMP4;
        playerInfos[clients[1]] = originalMP4;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:YES mp4Only:YES forceResolver:NO live:NO excluding:nil recordingOnly:NO minimumAudioRank:TBAudioOriginal completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.audioRank == TBAudioOriginal && [source.progressiveURL hasSuffix:@"/original.mp4"], @"A speed lookup must continue past unknown audio to the original track");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 3, @"Only probe the original-audio candidate");

        Reset();
        TBPlayerInfo *rankedMP4 = Info(@"https://media.example/default.mp4", nil);
        TBProgressiveFormat *defaultTrack = [[TBProgressiveFormat alloc] init];
        defaultTrack.url = rankedMP4.progressiveURL; defaultTrack.audioRank = TBAudioDefault;
        TBProgressiveFormat *originalTrack = [[TBProgressiveFormat alloc] init];
        originalTrack.url = @"https://media.example/original.mp4"; originalTrack.audioRank = TBAudioOriginal;
        rankedMP4.progressiveCandidates = @[defaultTrack, originalTrack];
        playerInfos[clients[0]] = rankedMP4;
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:YES mp4Only:YES forceResolver:NO live:NO excluding:nil recordingOnly:NO minimumAudioRank:TBAudioOriginal completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && [source.progressiveURL hasSuffix:@"/original.mp4"], @"Check the next format within the same client");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && issued.count == 2, @"Skip lower-ranked formats before the HEAD request");

        Reset();
        resolverReply = @{@"id": @"test", @"playUrl": @"https://media.example/dub.mp4", @"playAudioRank": @(-1)};
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:@[] resolverURL:@"http://resolver.example/resolve" preferProgressive:YES mp4Only:YES forceResolver:YES live:NO excluding:nil recordingOnly:NO minimumAudioRank:TBAudioOriginal completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!source && error, @"A resolver cannot silently replace original audio with a dub for speed");
        }];
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && !outer.cancelBlock, @"Unavailable original MP4 releases the lookup");
        Reset();
        {
            TBVideo *firstVideo = QueueVideo(@"first");
            TBVideo *second = QueueVideo(@"second");
            TBVideo *third = QueueVideo(@"third");
            TBPlaylist *playlist = [[TBPlaylist alloc] init];
            playlist.playlistId = @"PLfixture";
            TBWatchQueue *queue = [[TBWatchQueue alloc] initWithPlaylist:playlist items:@[firstVideo, second, firstVideo] currentVideo:firstVideo index:2 continuation:@"page2"];
            NSCAssert(queue.index == 2 && queue.items.count == 3 && ![queue nextVideo], @"Keep the selected occurrence in a normal playlist");
            fixturePlaylistPage = @[third, firstVideo];
            fixturePlaylistNext = @"page3";
            [queue loadMore:^(NSError *error) { NSCAssert(!error, @"Continuation succeeds"); }];
            Deliver();
            NSCAssert(queue.items.count == 5 && [queue nextVideo] == third && [queue.continuation isEqualToString:@"page3"], @"Normal playlist continuation preserves order and repeated tracks");
            playlist.isMix = YES;
            TBWatchQueue *mix = [[TBWatchQueue alloc] initWithPlaylist:playlist items:@[second, third] currentVideo:firstVideo index:NSNotFound continuation:@"more"];
            NSCAssert(mix.index == 0 && mix.items.firstObject == firstVideo && [mix nextVideo] == second, @"Attach a Mix without changing the current video");
            fixturePlaylistPage = @[third, QueueVideo(@"fourth")];
            fixturePlaylistNext = @"last";
            [mix loadMore:nil];
            Deliver();
            NSCAssert(mix.items.count == 4 && [mix.continuation isEqualToString:@"last"], @"Mix continuation excludes repeated suggestions");
            fixturePlaylistPage = @[QueueVideo(@"late")];
            fixturePlaylistNext = nil;
            [mix loadMore:nil];
            [mix cancelLoad];
            Deliver();
            NSCAssert(mix.items.count == 4 && [mix.continuation isEqualToString:@"last"] && !mix.loading, @"Cancelled queue callbacks cannot replace a new playback context");
        }
        TBPlaybackLog(@"Playback failure https://media.example/videoplayback?signature=private-value");
        TBPlaybackLog(@"Authorization: Bearer another-private-value");
        TBPlaybackLog(@"device_code=private-value");
        TBPlaybackLog(@"client_id=private-value");
        NSString *snapshot = TBPlaybackLogSnapshot();
        NSCAssert([snapshot rangeOfString:@"Playback failure [URL]"].location != NSNotFound, @"Keep safe playback context");
        NSCAssert([snapshot rangeOfString:@"private-value"].location == NSNotFound, @"Redact signed URLs and authorization");
        TBPlaybackLogClear();
        NSCAssert(!TBPlaybackLogSnapshot().length, @"Clear persistent diagnostics");
        NSLog(@"Playback request lifetime, fallback, and cancellation fixtures passed");
    }
    return 0;
}
