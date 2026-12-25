#import "TBPlaybackLog.h"
#import "TBPlaybackRequest.h"
#import "TBInnertube.h"
#import "TBResolver.h"
#import "TBMediaSelection.h"
#import <math.h>
#import <TargetConditionals.h>
#import "TBSettings.h"
#if TARGET_OS_IPHONE
#import "TBCommon.h"
#endif

// Older native adaptive clients can supply URLs that stop serving after about one minute.
static const NSTimeInterval TBRemuxMaxSeconds = 55;

typedef NS_ENUM(NSInteger, TBHLSFailureAction) {
    TBHLSNextClient,
    TBHLSLongVideoFallback,
    TBHLSLongResolverFallback,
    TBHLSNextDeferred,
    TBHLSResolverFallback
};

@interface TBPlaybackRequest ()
@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, copy) NSString *resolverURL;
@property (nonatomic) BOOL preferProgressive;
@property (nonatomic) BOOL mp4Only;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL cancelled;
@property (nonatomic) BOOL attemptedResolver;
@property (nonatomic) BOOL nativeRemuxAllowed;
@property (nonatomic) BOOL knownLive;
@property (nonatomic) BOOL recordingOnly;
@property (nonatomic) BOOL sawPostLiveDvr;
@property (nonatomic) BOOL hasFinishedDuration;
@property (nonatomic) NSTimeInterval recordingDuration;
@property (nonatomic, strong) NSMutableArray *archiveDashInfos;
@property (nonatomic) BOOL seekingOriginal;
@property (nonatomic) TBAudioRank minimumAudioRank;
@property (nonatomic, copy) NSSet *failedSelections;
@property (nonatomic, strong) TBPlaybackSource *deferredSource;
@property (nonatomic, copy) NSString *quality;
@property (nonatomic) NSInteger deferredHeight;
@property (nonatomic) double deferredRate;
@property (nonatomic) NSUInteger clientIndex;
@property (nonatomic) TBClient longVideoClient;
@property (nonatomic, strong) TBPlayerInfo *triedLongHLS;
@property (nonatomic) NSTimeInterval started;
@property (nonatomic) NSUInteger deferredIndex;
@property (nonatomic) NSUInteger operation;
@property (nonatomic, strong) NSMutableArray *clients;
@property (nonatomic, strong) NSMutableArray *deferredHLS;
@property (nonatomic, strong) TBPlayerInfo *metadata;
@property (nonatomic, strong) TBPlayerInfo *rejectedInfo;
@property (nonatomic, strong) TBPlayerInfo *dashInfo;
@property (nonatomic, strong) NSError *lastError;
@property (nonatomic, copy) NSDictionary *resolverFormats;
@property (nonatomic, strong) TBPlaybackSource *source;
@property (nonatomic, strong) TBHTTPTask *outer;
@property (nonatomic, strong) TBHTTPTask *inner;
@property (nonatomic, copy) void (^completion)(TBPlaybackSource *source, NSError *error);
- (void)cancel;
- (void)beginRecordingLookup;
- (void)askNextClient;
- (void)askResolver;
- (void)tryResolverProgressive:(TBPlayerInfo *)info;
- (void)finishNativeFallback;
- (void)finishError;
- (void)considerResolverAlternatives:(TBPlayerInfo *)info;
- (void)considerAlternatives:(TBPlayerInfo *)info client:(TBClient)client;
- (void)tryProgressive:(TBPlayerInfo *)info client:(TBClient)client index:(NSUInteger)index;
- (void)continueAfterHLS:(TBPlayerInfo *)info action:(TBHLSFailureAction)action;
- (BOOL)acceptRemuxInfo:(TBPlayerInfo *)info variants:(NSArray *)variants key:(NSString *)key;
- (void)tryNextRecordingDash;
@end

// Keep metadata from earlier responses when a different client or the optional resolver supplies the media.
static void TBMergePlayerMetadata(TBPlayerInfo *info, TBPlayerInfo *previous)
{
    if (!info || !previous || info == previous) return;
    if (!info.title.length) info.title = previous.title;
    if (!info.author.length) info.author = previous.author;
    if (!info.channelId.length) info.channelId = previous.channelId;
    if (!info.lengthSeconds && !previous.isLive) info.lengthSeconds = previous.lengthSeconds;
    if (!info.viewCount) info.viewCount = previous.viewCount;
    if (!info.captionTracks.count) info.captionTracks = previous.captionTracks;
    if (!info.shortDescription.length) info.shortDescription = previous.shortDescription;
    if (!info.thumbnailURL.length) info.thumbnailURL = previous.thumbnailURL;
    if (!info.publishDate.length) info.publishDate = previous.publishDate;
    if (!info.category.length) info.category = previous.category;
    if (!info.resumePosition) info.resumePosition = previous.resumePosition;
    if (!info.playbackUrl.length && !info.watchtimeUrl.length) {
        info.playbackUrl = previous.playbackUrl;
        info.watchtimeUrl = previous.watchtimeUrl;
        info.cpn = previous.cpn;
    }
}

static BOOL TBOnDemandInfo(TBPlayerInfo *info)
{
    return !info.isLive && (info.liveBroadcastEnded || info.lengthSeconds > 0 || info.progressiveURL.length);
}

static BOOL TBRecordingCandidate(TBPlayerInfo *info)
{
    return info && !info.isLive && (TBOnDemandInfo(info) || info.hlsManifestURL.length || (info.dashVideo.count && info.dashAudio));
}

static BOOL TBIndexedRecordingFormat(TBDashFormat *format, NSTimeInterval duration)
{
    if (!format.url.length || format.indexStart < 0 || format.indexEnd < 0 || format.indexEnd > 2000000 || format.contentLength <= format.indexEnd) return NO;
    if (format.indexEnd == 0 && format.duration <= 0) return NO; // only probe unindexed formats with a known media duration
    if (format.indexEnd > 0 && format.indexEnd <= format.indexStart) return NO;
    return format.duration <= 0 || [TBMediaSelection duration:format.duration coversRecording:duration];
}

@implementation TBPlaybackRequest

+ (TBHTTPTask *)startVideo:(NSString *)videoId clients:(NSArray *)clients resolverURL:(NSString *)resolverURL
         preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only forceResolver:(BOOL)forceResolver
                completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    return [self startVideo:videoId clients:clients resolverURL:resolverURL preferProgressive:preferProgressive
                     mp4Only:mp4Only forceResolver:forceResolver live:NO excluding:nil recordingOnly:NO completion:completion];
}

+ (TBHTTPTask *)startVideo:(NSString *)videoId clients:(NSArray *)clients resolverURL:(NSString *)resolverURL
         preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only forceResolver:(BOOL)forceResolver
                      live:(BOOL)live excluding:(NSSet *)failedSelections recordingOnly:(BOOL)recordingOnly
                completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    return [self startVideo:videoId clients:clients resolverURL:resolverURL preferProgressive:preferProgressive
                     mp4Only:mp4Only forceResolver:forceResolver live:live excluding:failedSelections recordingOnly:recordingOnly
            minimumAudioRank:TBAudioDescriptive completion:completion];
}

+ (TBHTTPTask *)startVideo:(NSString *)videoId clients:(NSArray *)clients resolverURL:(NSString *)resolverURL
         preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only forceResolver:(BOOL)forceResolver
                      live:(BOOL)live excluding:(NSSet *)failedSelections recordingOnly:(BOOL)recordingOnly
          minimumAudioRank:(TBAudioRank)minimumAudioRank completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    TBPlaybackRequest *request = [[self alloc] init];
    request.videoId = videoId;
    request.started = [NSDate timeIntervalSinceReferenceDate];
    request.resolverURL = resolverURL;
    request.clients = [clients mutableCopy];
    request.deferredHLS = [NSMutableArray array];
    request.source = [[TBPlaybackSource alloc] init];
    request.preferProgressive = preferProgressive;
    request.mp4Only = mp4Only;
    request.quality = [TBSettings preferredQuality];
    request.knownLive = live;
    request.archiveDashInfos = [NSMutableArray array];
    if (recordingOnly) [request beginRecordingLookup];
    request.minimumAudioRank = minimumAudioRank;
    request.failedSelections = failedSelections ?: [NSSet set];
    request.completion = completion;

    TBHTTPTask *task = [[TBHTTPTask alloc] init];
    request.outer = task;
    task.cancelBlock = ^{ [request cancel]; };
    if (forceResolver) [request askResolver];
    else [request askNextClient];
    return task;
}

- (BOOL)isActive
{
    return !self.finished && self.outer && !self.outer.isCancelled;
}

- (BOOL)isCurrentOperation:(NSUInteger)operation
{
    return [self isActive] && self.operation == operation;
}

- (void)keepTask:(TBHTTPTask *)task operation:(NSUInteger)operation
{
    if ([self isCurrentOperation:operation]) self.inner = task;
    else if (self.cancelled) [task cancel];
}

- (void)cancel
{
    self.cancelled = YES;
    self.finished = YES;
    self.operation++;
    TBHTTPTask *task = self.inner;
    self.inner = nil;
    self.completion = nil;
    self.outer = nil;
    [task cancel];
}

- (void)finish:(TBPlaybackSource *)source error:(NSError *)error
{
    if (![self isActive]) return;
    self.finished = YES;
    self.operation++;
    TBHTTPTask *task = self.outer;
    void (^completion)(TBPlaybackSource *, NSError *) = self.completion;
    self.completion = nil;
    self.inner = nil;
    self.outer = nil;
    task.cancelBlock = nil;
    TBPlaybackLog(@"Playback lookup %@: %.2f s, %@, %lu clients", self.videoId,
                  [NSDate timeIntervalSinceReferenceDate] - self.started, source ? source.selectionKey : @"failed", (unsigned long)self.clientIndex);
    if (!task.isCancelled && completion) completion(source, error);
}

- (void)useInfo:(TBPlayerInfo *)info
{
    TBMergePlayerMetadata(info, self.metadata);
    if (self.recordingOnly) {
        info.liveBroadcastEnded = YES;
        info.isLive = NO;
        if (self.recordingDuration > 0) info.lengthSeconds = self.recordingDuration;
    }
    self.source.info = info;
    self.source.isLive = info.isLive || (!info.liveBroadcastEnded && self.knownLive && info.lengthSeconds <= 0 && info.hlsManifestURL.length);
    self.source.progressiveURL = info.progressiveURL;
    self.source.progressiveHeight = info.progressiveHeight;
    self.source.progressiveUserAgent = info.mediaUserAgent;
}

- (void)beginRecordingLookup
{
    if (self.recordingOnly) return;
    self.recordingOnly = YES;
    self.knownLive = NO;
    if (self.deferredSource.isLive) self.deferredSource = nil;
    if (self.dashInfo) [self.archiveDashInfos addObject:self.dashInfo];
    self.nativeRemuxAllowed = NO;
    for (NSNumber *client in @[@(TBClientAndroid), @(TBClientIOS)]) {
        if (![self.clients containsObject:client]) [self.clients addObject:client];
    }
}

// A candidate carrying an explicit dub is retained while other clients are checked. A normal video
// with no track metadata still completes immediately, so the common case does not require extra requests.
- (BOOL)acceptSourceWithRank:(TBAudioRank)rank key:(NSString *)key
{
    self.source.audioRank = rank;
    self.source.selectionKey = key;
    if (rank < TBAudioUnknown || (rank < TBAudioOriginal && self.source.info.hasAlternativeAudio)) self.seekingOriginal = YES;
    // A direct MP4 can arrive before the same client's HD ladder. Keep it as a
    // fallback for an explicit 1080p request while checking HLS and adaptive formats.
    BOOL preferHD = self.quality.integerValue >= 1080 && !self.mp4Only && !self.preferProgressive &&
                    !self.recordingOnly && !self.source.isLive;
    NSInteger height = self.source.progressiveHeight;
    double rate = 0;
    if (preferHD && self.source.variants.count) {
        TBVariant *best = [TBPlayback variantFrom:self.source.variants forQuality:self.quality];
        height = [best qualityLines];
        rate = best.frameRate;
    }
    BOOL seekingHD = preferHD && (height < 720 || (height == 720 && rate <= 30.5));
    if ((self.seekingOriginal && rank < TBAudioOriginal) || seekingHD) {
        BOOL betterVideo = height > self.deferredHeight || (height == self.deferredHeight && rate > self.deferredRate);
        if (!self.deferredSource || rank > self.deferredSource.audioRank ||
            (rank == self.deferredSource.audioRank && betterVideo)) {
            self.deferredSource = self.source;
            self.deferredHeight = height;
            self.deferredRate = rate;
        }
        self.source = [[TBPlaybackSource alloc] init];
        return NO;
    }
    [self finish:self.source error:nil];
    return YES;
}

- (NSString *)keyForInfo:(TBPlayerInfo *)info kind:(NSString *)kind
{
    return [NSString stringWithFormat:@"%@:%@", info.sourceIdentifier ?: @"unknown", kind];
}

- (NSString *)keyForProgressive:(TBProgressiveFormat *)candidate info:(TBPlayerInfo *)info
{
    if (candidate.itag > 0) return [NSString stringWithFormat:@"%@:mp4:%ld:%@", info.sourceIdentifier ?: @"unknown", (long)candidate.itag, candidate.audioTrackId ?: @""];
    return [self keyForInfo:info kind:@"mp4"];
}

- (BOOL)tryRemux:(TBPlayerInfo *)info
{
    if (self.mp4Only || !info || self.recordingOnly || info.lengthSeconds >= 3600) return NO;
    NSString *key = [self keyForInfo:info kind:@"dash"];
    if ([self.failedSelections containsObject:key]) return NO;
    NSArray *variants = [TBPlayback remuxVariantsForInfo:info];
    if (!variants.count) return NO;
    return [self acceptRemuxInfo:info variants:variants key:key];
}

- (BOOL)acceptRemuxInfo:(TBPlayerInfo *)info variants:(NSArray *)variants key:(NSString *)key
{
#if TARGET_OS_IPHONE
    if (![TBPlayback variantFrom:variants forQuality:self.quality]) return NO;
#endif
    [self useInfo:info];
    self.source.variants = variants;
    TBAudioRendition *sound = [[TBAudioRendition alloc] init];
    sound.groupId = @"dash";
    sound.name = info.dashAudio.audioTrackName.length ? info.dashAudio.audioTrackName : @"Default";
    sound.url = info.dashAudio.url;
    sound.dash = info.dashAudio;
    sound.languageCode = info.dashAudio.languageCode;
    sound.audioRank = info.dashAudio.audioRank;
    if (!self.recordingOnly) {
        NSMutableArray *alternates = [NSMutableArray array];
        for (TBDashFormat *format in info.dashAudioCandidates) {
            if ([format.audioTrackId isEqualToString:info.dashAudio.audioTrackId] || !format.audioTrackId.length || !format.url.length) continue;
            TBAudioRendition *track = [[TBAudioRendition alloc] init];
            track.groupId = sound.groupId;
            track.name = format.audioTrackName.length ? format.audioTrackName : format.audioTrackId;
            track.url = format.url;
            track.dash = format;
            track.languageCode = format.languageCode;
            track.audioRank = format.audioRank;
            [alternates addObject:track];
        }
        sound.alternates = alternates;
    }
    self.source.audioRenditions = @[sound];
    if (info.progressiveAudioRank < sound.audioRank) self.source.progressiveURL = nil;
    return [self acceptSourceWithRank:sound.audioRank key:key];
}

- (NSArray *)remainingRecordingVariants:(NSArray *)variants key:(NSString *)key
{
    if (!self.recordingOnly && self.recordingDuration <= 0) return variants;
    NSMutableArray *remaining = [NSMutableArray array];
    for (TBVariant *v in variants) if (![self.failedSelections containsObject:TBRecordingVariantKey(key, v)]) [remaining addObject:v];
    return remaining;
}

- (void)tryNextRecordingDash
{
    if (![self isActive]) return;
    if (self.mp4Only) { [self finishError]; return; }
    while (self.archiveDashInfos.count) {
        TBPlayerInfo *info = self.archiveDashInfos.firstObject;
        [self.archiveDashInfos removeObjectAtIndex:0];
        NSString *key = [self keyForInfo:info kind:@"dash"];
        if ([self.failedSelections containsObject:key] || !TBRecordingCandidate(info) ||
            (info.isPostLiveDvr && !self.hasFinishedDuration) || self.recordingDuration <= 0 ||
            !TBIndexedRecordingFormat(info.dashAudio, self.recordingDuration)) continue;
        NSMutableArray *complete = [NSMutableArray array];
        for (TBDashFormat *format in info.dashVideo) {
            if (!TBIndexedRecordingFormat(format, self.recordingDuration)) continue;
            format.recordingDuration = self.recordingDuration;
            [complete addObject:format];
        }
        info.dashVideo = complete;
        info.dashAudio.recordingDuration = self.recordingDuration;
        NSArray *variants = [self remainingRecordingVariants:[TBPlayback remuxVariantsForInfo:info] key:key];
        if (!variants.count) continue;
        NSUInteger operation = ++self.operation;
        TBHTTPTask *task = [TBPlayback prepareRecordingVariants:variants audio:info.dashAudio completion:^(NSArray *ready, NSError *error) {
            if (![self isCurrentOperation:operation]) return;
            self.inner = nil;
            if (ready.count && !error && [self acceptRemuxInfo:info variants:ready key:key]) return;
            if (error) self.lastError = error;
            TBPlaybackLog(@"Recording %@ %@: adaptive validation returned %lu renditions", self.videoId, key, (unsigned long)ready.count);
            [self tryNextRecordingDash];
        }];
        [self keepTask:task operation:operation];
        return;
    }
    [self finishError];
}

- (void)finishError
{
    TBPlaybackSource *deferred = self.deferredSource;
    if (deferred && (!self.recordingOnly || (!deferred.isLive && deferred.info.liveBroadcastEnded))) {
        [self finish:deferred error:nil];
        return;
    }
    NSError *error;
    if (self.mp4Only) error = [TBPlayback noMP4Error];
    else if (self.recordingOnly && ![self.rejectedInfo.status isEqualToString:@"LOGIN_REQUIRED"]) error = [TBPlayback recordingErrorProcessing:self.sawPostLiveDvr || self.recordingDuration <= 0];
    else if (self.rejectedInfo && ![self.metadata.status isEqualToString:@"OK"]) error = [TBPlayback errorForInfo:self.rejectedInfo];
    else error = self.lastError ?: [TBPlayback errorForInfo:self.metadata];
    [self finish:nil error:error];
}

- (void)continueAfterHLS:(TBPlayerInfo *)info action:(TBHLSFailureAction)action
{
    switch (action) {
        case TBHLSNextClient: [self askNextClient]; break;
        case TBHLSLongVideoFallback: [self tryProgressive:info client:self.longVideoClient index:0]; break;
        case TBHLSLongResolverFallback: [self tryResolverProgressive:info]; break;
        case TBHLSNextDeferred: [self finishNativeFallback]; break;
        case TBHLSResolverFallback: [self considerResolverAlternatives:info]; break;
    }
}

- (void)loadHLS:(TBPlayerInfo *)info onFailure:(TBHLSFailureAction)action
{
    if (![self isActive]) return;
    NSString *key = [self keyForInfo:info kind:@"hls"];
    if ([self.failedSelections containsObject:key] || (self.recordingOnly && !TBRecordingCandidate(info))) {
        [self continueAfterHLS:info action:action];
        return;
    }
    NSUInteger operation = ++self.operation;
    NSTimeInterval expected = self.recordingOnly ? self.recordingDuration : (info.isLive || self.knownLive ? 0 : info.lengthSeconds);
    TBHTTPTask *task = [TBPlayback fetchMaster:info.hlsManifestURL userAgent:info.mediaUserAgent recording:self.recordingOnly duration:expected completion:^(NSArray *variants, NSArray *audio, NSError *error) {
        if (![self isCurrentOperation:operation]) return;
        self.inner = nil;
        variants = [self remainingRecordingVariants:variants key:key];
#if TARGET_OS_IPHONE
        if (![TBPlayback variantFrom:variants forQuality:self.quality]) {
            variants = nil;
            if (!error) error = TBMakeError(TBErrorAPI, L(@"No compatible video quality is available."));
        }
#endif
        if (!variants.count || error) {
            self.lastError = error ?: [TBPlayback badPlaylistError];
            [self continueAfterHLS:info action:action];
            return;
        }
        if (self.recordingOnly && self.recordingDuration <= 0) self.recordingDuration = [(TBVariant *)variants.firstObject recordingDuration];
        [self useInfo:info];
        self.source.variants = variants;
        self.source.audioRenditions = audio;
        TBAudioRank rank = [(TBVariant *)variants.firstObject audioRank];
        if (rank < TBAudioOriginal && !info.isLive) {
            for (TBAudioRendition *track in audio) {
                if (track.alternates.count || audio.count > 1) self.seekingOriginal = YES;
            }
        }
        if ((action == TBHLSLongVideoFallback || action == TBHLSLongResolverFallback) && rank < info.progressiveAudioRank) {
            self.source = [[TBPlaybackSource alloc] init];
            [self continueAfterHLS:info action:action];
            return;
        }
        if (info.progressiveAudioRank < rank) self.source.progressiveURL = nil;
        if (![self acceptSourceWithRank:rank key:key]) [self continueAfterHLS:info action:action];
    }];
    [self keepTask:task operation:operation];
}

- (void)finishNativeFallback
{
    if (![self isActive]) return;
    if (!self.mp4Only && self.deferredIndex < self.deferredHLS.count) {
        TBPlayerInfo *info = self.deferredHLS[self.deferredIndex++];
        [self loadHLS:info onFailure:TBHLSNextDeferred];
        return;
    }
    if (self.nativeRemuxAllowed && [self tryRemux:self.dashInfo]) return;
    if (self.recordingOnly) {
        [self.archiveDashInfos sortUsingComparator:^NSComparisonResult(TBPlayerInfo *a, TBPlayerInfo *b) {
            if (a.dashAudio.audioRank == b.dashAudio.audioRank) return NSOrderedSame;
            return a.dashAudio.audioRank > b.dashAudio.audioRank ? NSOrderedAscending : NSOrderedDescending;
        }];
        [self tryNextRecordingDash];
        return;
    }
    if (!self.mp4Only && self.dashInfo.lengthSeconds >= 3600 && self.dashInfo.dashAudio) {
        // Long native DASH is only safe after the same full-index and tail checks as an archive.
        self.recordingDuration = self.dashInfo.lengthSeconds;
        self.hasFinishedDuration = YES;
        [self.archiveDashInfos addObject:self.dashInfo];
        [self tryNextRecordingDash];
        return;
    }
    [self finishError];
}

- (void)considerResolverAlternatives:(TBPlayerInfo *)info
{
    if (![self isActive]) return;
    if (self.recordingOnly) {
        if (!self.mp4Only && TBRecordingCandidate(info) && info.dashVideo.count && info.dashAudio) [self.archiveDashInfos addObject:info];
    } else {
        if ([self tryRemux:info]) return;
        if (!self.mp4Only && info.lengthSeconds >= 3600 && info.dashVideo.count && info.dashAudio) self.dashInfo = info;
        if (!self.mp4Only && [TBPlayback patchDashFormatsIn:self.dashInfo withResolverFormats:self.resolverFormats] && [self tryRemux:self.dashInfo]) return;
    }
    TBPlaybackLog(@"Resolver: no usable formats for %@", self.videoId);
    if (self.clientIndex < self.clients.count) [self askNextClient];
    else [self finishNativeFallback];
}

- (void)askResolver
{
    if (![self isActive]) return;
    self.attemptedResolver = YES;
    if (!self.resolverURL.length || (!self.recordingOnly && (self.knownLive || self.metadata.isLive))) {
        if (self.clientIndex < self.clients.count) [self askNextClient];
        else [self finishNativeFallback];
        return;
    }
    NSUInteger operation = ++self.operation;
    TBHTTPTask *task = [TBHTTP request:@"GET" url:self.resolverURL headers:nil body:nil retries:0 completion:^(NSInteger status, NSData *data, NSDictionary *headers, NSError *error) {
        if (![self isCurrentOperation:operation]) return;
        self.inner = nil;
        id json = status == 200 && data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSDictionary *response = [json isKindOfClass:[NSDictionary class]] ? json : nil;
        id formats = response[@"formats"];
        self.resolverFormats = [formats isKindOfClass:[NSDictionary class]] ? formats : nil;
        TBPlayerInfo *info = [TBResolver playerInfoFromResponse:response videoId:self.videoId];
        info.sourceIdentifier = @"resolver";
#if TARGET_OS_IPHONE
        TBProgressiveFormat *mp4 = info.progressiveCandidates.firstObject;
        if (info.progressiveURL.length && ![TBSettings allowsProgressiveHeight:info.progressiveHeight fps:mp4.frameRate codecs:mp4.codecs]) {
            info.progressiveURL = nil;
            info.progressiveCandidates = nil;
            info.progressiveHeight = 0;
        }
#endif
        if (self.recordingOnly && !TBRecordingCandidate(info)) {
            self.resolverFormats = nil;
            [self considerResolverAlternatives:nil];
            return;
        }
        if (self.recordingOnly && isfinite(info.lengthSeconds) && info.lengthSeconds > 0) {
            self.recordingDuration = self.hasFinishedDuration ? MAX(self.recordingDuration, info.lengthSeconds) : info.lengthSeconds;
            self.hasFinishedDuration = YES;
        }
        if (!self.mp4Only && !self.preferProgressive && !info.isLive && info.hlsManifestURL.length && info.progressiveURL.length &&
            MAX(info.lengthSeconds, self.recordingDuration) >= 3600) {
            self.triedLongHLS = info;
            if (!info.mediaUserAgent.length) info.mediaUserAgent = [TBPlayerClient userAgentForClient:TBClientIOS];
            [self loadHLS:info onFailure:TBHLSLongResolverFallback];
        } else [self tryResolverProgressive:info];
    }];
    [self keepTask:task operation:operation];
}

- (void)tryResolverProgressive:(TBPlayerInfo *)info
{
    if (info.progressiveURL.length && !info.isLive) {
        TBProgressiveFormat *candidate = info.progressiveCandidates.firstObject;
        NSString *key = [self keyForProgressive:candidate info:info];
        if (info.progressiveAudioRank >= self.minimumAudioRank && ![self.failedSelections containsObject:key] &&
            (!self.recordingOnly || candidate.duration <= 0 || [TBMediaSelection duration:candidate.duration coversRecording:self.recordingDuration])) {
            [self useInfo:info];
            if ([self acceptSourceWithRank:info.progressiveAudioRank key:key]) return;
        }
        info.progressiveURL = nil;
        info.progressiveHeight = 0;
    }
    if (!self.mp4Only && info.hlsManifestURL.length && self.triedLongHLS != info) {
        if (!info.mediaUserAgent.length) info.mediaUserAgent = [TBPlayerClient userAgentForClient:TBClientIOS];
        [self loadHLS:info onFailure:TBHLSResolverFallback];
    } else {
        [self considerResolverAlternatives:info];
    }
}

- (void)considerAlternatives:(TBPlayerInfo *)info client:(TBClient)client
{
    if (![self isActive]) return;
    if (!self.mp4Only && !info.isLive && [TBPlayback remuxVariantsForInfo:info].count) {
        BOOL allowed = client == TBClientVisionOS || (info.lengthSeconds > 0 && info.lengthSeconds <= TBRemuxMaxSeconds);
        if (self.recordingOnly) [self.archiveDashInfos addObject:info];
        else if (![self.failedSelections containsObject:[self keyForInfo:info kind:@"dash"]] && (!self.dashInfo || info.dashAudio.audioRank > self.dashInfo.dashAudio.audioRank ||
            (info.dashAudio.audioRank == self.dashInfo.dashAudio.audioRank && allowed && !self.nativeRemuxAllowed))) {
            self.dashInfo = info;
            self.nativeRemuxAllowed = allowed;
        }
    }
    if (!self.mp4Only && info.hlsManifestURL.length && self.triedLongHLS != info) {
        if (!self.preferProgressive || info.isLive || self.knownLive || self.recordingOnly) {
            [self loadHLS:info onFailure:TBHLSNextClient];
            return;
        }
        [self.deferredHLS addObject:info];
    }
    [self askNextClient];
}

- (void)tryProgressive:(TBPlayerInfo *)info client:(TBClient)client index:(NSUInteger)index
{
    if (![self isActive]) return;
    if (index >= info.progressiveCandidates.count || index >= 6) {
        info.progressiveURL = nil;
        info.progressiveHeight = 0;
        [self considerAlternatives:info client:client];
        return;
    }
    TBProgressiveFormat *candidate = info.progressiveCandidates[index];
    NSString *key = [self keyForProgressive:candidate info:info];
    if (candidate.audioRank < self.minimumAudioRank || [self.failedSelections containsObject:key] ||
        (self.recordingOnly && candidate.duration > 0 && ![TBMediaSelection duration:candidate.duration coversRecording:self.recordingDuration])) {
        [self tryProgressive:info client:client index:index + 1];
        return;
    }
    info.progressiveURL = candidate.url;
    info.progressiveHeight = candidate.height;
    info.progressiveAudioRank = candidate.audioRank;
    NSDictionary *headers = info.mediaUserAgent.length ? @{@"User-Agent": info.mediaUserAgent} : nil;
    NSUInteger operation = ++self.operation;
    TBHTTPTask *task = [TBHTTP request:@"HEAD" url:candidate.url headers:headers body:nil retries:0 completion:^(NSInteger status, NSData *data, NSDictionary *responseHeaders, NSError *error) {
        if (![self isCurrentOperation:operation]) return;
        self.inner = nil;
        NSString *type = [responseHeaders[@"content-type"] lowercaseString];
        if (status == 401 || status == 403 || status == 404 || status == 410 || [type hasPrefix:@"text/html"] ||
            (self.recordingOnly && (status == 429 || status >= 500)) ||
            (MAX(info.lengthSeconds, self.recordingDuration) >= 3600 && (error || (status != 200 && status != 206)))) {
            TBPlaybackLog(@"Playback: direct MP4 refused (HTTP %ld), trying fallback", (long)status);
            [self tryProgressive:info client:client index:index + 1];
            return;
        }
        [self useInfo:info];
        self.source.variants = nil;
        self.source.audioRenditions = nil;
        if (![self acceptSourceWithRank:candidate.audioRank key:key]) {
            if (self.mp4Only) [self tryProgressive:info client:client index:index + 1];
            else [self considerAlternatives:info client:client];
        }
    }];
    [self keepTask:task operation:operation];
}

- (void)receivedPlayerInfo:(TBPlayerInfo *)info error:(NSError *)error client:(TBClient)client
{
    if (error) self.lastError = error;
    TBPlaybackLog(@"Player %@ client %ld returned %@ (HTTP/API error %@ %ld), MP4 %lu, HLS %d, DASH %lu",
                  self.videoId, (long)client, info.status ?: @"no response", error.domain, (long)error.code,
                  (unsigned long)info.progressiveCandidates.count, info.hlsManifestURL.length > 0, (unsigned long)info.dashVideo.count);
    if (info.statusReason.length) TBPlaybackLog(@"Player %@ reason: %@", self.videoId, info.statusReason);
    if (!info) { [self askNextClient]; return; }
    info.sourceIdentifier = [NSString stringWithFormat:@"client:%ld", (long)client];
    info.clientName = [TBPlayerClient nameForClient:client];
    if (info.hasAlternativeAudio && info.bestAudioRank == TBAudioOriginal) self.seekingOriginal = YES;
    BOOL recording = TBOnDemandInfo(info);
    if (info.liveBroadcastEnded || (self.knownLive && recording && info.lengthSeconds > 0 && [info.status isEqualToString:@"OK"]))
        [self beginRecordingLookup];
    if (self.recordingOnly) {
        self.sawPostLiveDvr |= info.isPostLiveDvr;
        if (!info.isLive && info.lengthSeconds > 0 && isfinite(info.lengthSeconds)) {
            if (!info.isPostLiveDvr) {
                self.recordingDuration = self.hasFinishedDuration ? MAX(self.recordingDuration, info.lengthSeconds) : info.lengthSeconds;
                self.hasFinishedDuration = YES;
            } else if (!self.hasFinishedDuration) self.recordingDuration = MAX(self.recordingDuration, info.lengthSeconds);
        }
        TBPlaybackLog(@"Recording %@ client %ld status %@, duration %.0fs, post-live %d, MP4 %lu, HLS %d, DASH %lu", self.videoId, (long)client,
              info.status ?: @"unknown", info.lengthSeconds, info.isPostLiveDvr, (unsigned long)info.progressiveCandidates.count, (int)(info.hlsManifestURL.length > 0), (unsigned long)info.dashVideo.count);
    }
    if (info.liveBroadcastEnded || (recording && info.lengthSeconds > 0 && [info.status isEqualToString:@"OK"])) self.knownLive = NO;
    TBMergePlayerMetadata(info, self.metadata);
    if (!self.metadata || [info.status isEqualToString:@"OK"]) self.metadata = info;
    if (info.isLive) {
        if (!self.recordingOnly) self.knownLive = YES;
        // Once we discover a live stream, try the live-oriented Android profile next instead of every VOD profile.
        if (!self.recordingOnly && ![self.clients containsObject:@(TBClientAndroid)]) [self.clients insertObject:@(TBClientAndroid) atIndex:self.clientIndex];
    }
    if (![info.status isEqualToString:@"OK"]) {
        if (!self.rejectedInfo || (!self.rejectedInfo.statusReason.length && info.statusReason.length)) self.rejectedInfo = info;
        [self askNextClient];
        return;
    }
    // A player can still advertise the just-ended live HLS window while its archive is processing.
    // Continue checking the on-demand clients rather than replaying that window.
    if (self.recordingOnly && !TBRecordingCandidate(info)) { [self askNextClient]; return; }
    if (self.recordingOnly && info.isPostLiveDvr) {
        info.progressiveURL = nil;
        info.progressiveCandidates = nil;
    }
    if (info.progressiveURL.length && !info.isLive && (!self.knownLive || info.lengthSeconds > 0)) {
        if (!info.progressiveCandidates.count) {
            TBProgressiveFormat *legacy = [[TBProgressiveFormat alloc] init];
            legacy.url = info.progressiveURL;
            legacy.height = info.progressiveHeight;
            legacy.audioRank = info.progressiveAudioRank;
            info.progressiveCandidates = @[legacy];
        }
        if (!self.mp4Only && !self.preferProgressive && info.hlsManifestURL.length &&
            MAX(info.lengthSeconds, self.recordingDuration) >= 3600) {
            self.triedLongHLS = info;
            self.longVideoClient = client;
            [self loadHLS:info onFailure:TBHLSLongVideoFallback];
        } else [self tryProgressive:info client:client index:0];
    } else [self considerAlternatives:info client:client];
}

- (void)askNextClient
{
    if (![self isActive]) return;
    if (self.clientIndex >= self.clients.count) {
        if (!self.preferProgressive && self.nativeRemuxAllowed && [self tryRemux:self.dashInfo]) return;
        if (!self.attemptedResolver) [self askResolver];
        else [self finishNativeFallback];
        return;
    }

    TBClient client = [self.clients[self.clientIndex++] integerValue];
    NSUInteger operation = ++self.operation;
    TBHTTPTask *task = [TBInnertube player:self.videoId client:client completion:^(TBPlayerInfo *info, NSError *error) {
        if (![self isCurrentOperation:operation]) return;
        self.inner = nil;
        [self receivedPlayerInfo:info error:error client:client];
    }];
    [self keepTask:task operation:operation];
}

@end
