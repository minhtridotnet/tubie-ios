#import "TBPlaybackRequest.h"
#import "TBInnertube.h"
#import "TBResolver.h"

// Older native adaptive clients can supply URLs that stop serving after about one minute.
static const NSTimeInterval TBRemuxMaxSeconds = 55;

typedef NS_ENUM(NSInteger, TBHLSFailureAction) {
    TBHLSNextClient,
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
@property (nonatomic) NSUInteger clientIndex;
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
- (void)askNextClient;
- (void)askResolver;
- (void)finishNativeFallback;
- (void)considerResolverAlternatives:(TBPlayerInfo *)info;
- (void)considerAlternatives:(TBPlayerInfo *)info client:(TBClient)client;
@end

// Keep metadata from earlier responses when a different client or the optional resolver supplies the media.
static void TBMergePlayerMetadata(TBPlayerInfo *info, TBPlayerInfo *previous)
{
    if (!info || !previous || info == previous) return;
    if (!info.title.length) info.title = previous.title;
    if (!info.author.length) info.author = previous.author;
    if (!info.channelId.length) info.channelId = previous.channelId;
    if (!info.lengthSeconds) info.lengthSeconds = previous.lengthSeconds;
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

@implementation TBPlaybackRequest

+ (TBHTTPTask *)startVideo:(NSString *)videoId clients:(NSArray *)clients resolverURL:(NSString *)resolverURL
         preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only forceResolver:(BOOL)forceResolver
                completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    TBPlaybackRequest *request = [[self alloc] init];
    request.videoId = videoId;
    request.resolverURL = resolverURL;
    request.clients = [clients mutableCopy];
    request.deferredHLS = [NSMutableArray array];
    request.source = [[TBPlaybackSource alloc] init];
    request.preferProgressive = preferProgressive;
    request.mp4Only = mp4Only;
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
    if (!task.isCancelled && completion) completion(source, error);
}

- (void)useInfo:(TBPlayerInfo *)info
{
    TBMergePlayerMetadata(info, self.metadata);
    self.source.info = info;
    self.source.isLive = info.isLive;
    self.source.progressiveURL = info.progressiveURL;
    self.source.progressiveHeight = info.progressiveHeight;
    self.source.progressiveUserAgent = info.mediaUserAgent;
}

- (BOOL)tryRemux:(TBPlayerInfo *)info
{
    if (self.mp4Only) return NO;
    NSArray *variants = [TBPlayback remuxVariantsForInfo:info];
    if (!variants.count) return NO;
    [self useInfo:info];
    self.source.variants = variants;
    TBAudioRendition *sound = [[TBAudioRendition alloc] init];
    sound.groupId = @"dash";
    sound.name = info.dashAudio.audioTrackName.length ? info.dashAudio.audioTrackName : @"Default";
    sound.url = info.dashAudio.url;
    sound.dash = info.dashAudio;
    self.source.audioRenditions = @[sound];
    [self finish:self.source error:nil];
    return YES;
}

- (void)finishError
{
    NSError *error;
    if (self.mp4Only) error = [TBPlayback noMP4Error];
    else if (self.rejectedInfo && ![self.metadata.status isEqualToString:@"OK"]) error = [TBPlayback errorForInfo:self.rejectedInfo];
    else error = self.lastError ?: [TBPlayback errorForInfo:self.metadata];
    [self finish:nil error:error];
}

- (void)loadHLS:(TBPlayerInfo *)info onFailure:(TBHLSFailureAction)action
{
    if (![self isActive]) return;
    NSUInteger operation = ++self.operation;
    TBHTTPTask *task = [TBPlayback fetchMaster:info.hlsManifestURL userAgent:info.mediaUserAgent completion:^(NSArray *variants, NSArray *audio, NSError *error) {
        if (![self isCurrentOperation:operation]) return;
        self.inner = nil;
        if (!variants.count || error) {
            self.lastError = error ?: [TBPlayback badPlaylistError];
            if (info.progressiveURL.length && !info.isLive) {
                [self useInfo:info];
                [self finish:self.source error:nil];
                return;
            }
            switch (action) {
                case TBHLSNextClient: [self askNextClient]; break;
                case TBHLSNextDeferred: [self finishNativeFallback]; break;
                case TBHLSResolverFallback: [self considerResolverAlternatives:info]; break;
            }
            return;
        }
        [self useInfo:info];
        self.source.variants = variants;
        self.source.audioRenditions = audio;
        [self finish:self.source error:nil];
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
    [self finishError];
}

- (void)considerResolverAlternatives:(TBPlayerInfo *)info
{
    if (![self isActive]) return;
    if ([self tryRemux:info]) return;
    if (!self.mp4Only && [TBPlayback patchDashFormatsIn:self.dashInfo withResolverFormats:self.resolverFormats] && [self tryRemux:self.dashInfo]) return;
    NSLog(@"[Tubie] Resolver: no usable formats for %@", self.videoId);
    if (self.clientIndex < self.clients.count) [self askNextClient];
    else [self finishNativeFallback];
}

- (void)askResolver
{
    if (![self isActive]) return;
    self.attemptedResolver = YES;
    if (!self.resolverURL.length || self.metadata.isLive) {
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
        if (info.progressiveURL.length && !info.isLive) {
            [self useInfo:info];
            [self finish:self.source error:nil];
            return;
        }
        if (!self.mp4Only && info.hlsManifestURL.length) {
            if (!info.mediaUserAgent.length) info.mediaUserAgent = [TBPlayerClient userAgentForClient:TBClientIOS];
            [self loadHLS:info onFailure:TBHLSResolverFallback];
        } else {
            [self considerResolverAlternatives:info];
        }
    }];
    [self keepTask:task operation:operation];
}

- (void)considerAlternatives:(TBPlayerInfo *)info client:(TBClient)client
{
    if (![self isActive]) return;
    if (!self.mp4Only && !self.dashInfo && !info.isLive && [TBPlayback remuxVariantsForInfo:info].count) {
        self.dashInfo = info;
        self.nativeRemuxAllowed = client == TBClientVisionOS || (info.lengthSeconds > 0 && info.lengthSeconds <= TBRemuxMaxSeconds);
    }
    if (!self.mp4Only && info.hlsManifestURL.length) {
        if (!self.preferProgressive || info.isLive) {
            [self loadHLS:info onFailure:TBHLSNextClient];
            return;
        }
        [self.deferredHLS addObject:info];
    }
    [self askNextClient];
}

- (void)probeMP4:(TBPlayerInfo *)info client:(TBClient)client
{
    if (![self isActive]) return;
    NSDictionary *headers = info.mediaUserAgent.length ? @{@"User-Agent": info.mediaUserAgent} : nil;
    NSUInteger operation = ++self.operation;
    // A HEAD request checks definite CDN refusals without buffering the video.
    TBHTTPTask *task = [TBHTTP request:@"HEAD" url:info.progressiveURL headers:headers body:nil retries:0 completion:^(NSInteger status, NSData *data, NSDictionary *responseHeaders, NSError *error) {
        if (![self isCurrentOperation:operation]) return;
        self.inner = nil;
        if (status == 401 || status == 403 || status == 404 || status == 410) {
            NSLog(@"[Tubie] Playback: direct MP4 refused (HTTP %ld), trying fallback", (long)status);
            info.progressiveURL = nil;
            info.progressiveHeight = 0;
            [self considerAlternatives:info client:client];
            return;
        }
        [self useInfo:info];
        [self finish:self.source error:nil];
    }];
    [self keepTask:task operation:operation];
}

- (void)receivedPlayerInfo:(TBPlayerInfo *)info error:(NSError *)error client:(TBClient)client
{
    if (error) self.lastError = error;
    if (!info) { [self askNextClient]; return; }
    TBMergePlayerMetadata(info, self.metadata);
    if (!self.metadata || [info.status isEqualToString:@"OK"]) self.metadata = info;
    if (info.isLive || info.isLiveContent) {
        if (![self.clients containsObject:@(TBClientAndroid)]) [self.clients addObject:@(TBClientAndroid)];
    }
    if (![info.status isEqualToString:@"OK"]) {
        if (!self.rejectedInfo || (!self.rejectedInfo.statusReason.length && info.statusReason.length)) self.rejectedInfo = info;
        [self askNextClient];
        return;
    }
    if (info.progressiveURL.length && !info.isLive) [self probeMP4:info client:client];
    else [self considerAlternatives:info client:client];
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
