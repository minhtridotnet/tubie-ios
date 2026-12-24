#import "TBPlaybackLog.h"
#import "TBPlayback.h"
#import "TBPlaybackRequest.h"
#import "TBMediaSelection.h"
#import "TBResolver.h"
#import "TBInnertube.h"
#import "TBAccount.h"
#import "TBMediaProxy.h"
#import "TBSettings.h"
#import "TBUtils.h"
#import "TBCommon.h"

// Validate the first compatible rendition and audio group for legacy devices or finished broadcasts.
// Other qualities are checked by the media proxy when selected, avoiding a request for every rendition.
@interface TBHLSFetch : NSObject
@property (nonatomic, copy) void (^completion)(NSArray *variants, NSArray *audio, NSError *error);
@property (nonatomic, strong) TBHTTPTask *outer;
@property (nonatomic, strong) TBHTTPTask *inner;
@property (nonatomic, copy) NSDictionary *headers;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic, strong) NSArray *variants;
@property (nonatomic, strong) NSArray *audio;
@property (nonatomic, strong) NSMutableSet *badURLs;
@property (nonatomic, strong) NSMutableSet *badGroups;
@property (nonatomic) NSUInteger next;
@property (nonatomic) NSUInteger attempts;
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL recording;
@property (nonatomic) NSTimeInterval expectedDuration;
@property (nonatomic) NSTimeInterval selectedDuration;
@property (nonatomic) NSTimeInterval started;
+ (TBHTTPTask *)fetchURL:(NSString *)url userAgent:(NSString *)userAgent recording:(BOOL)recording duration:(NSTimeInterval)duration
              completion:(void (^)(NSArray *, NSArray *, NSError *))completion;
- (void)cancel;
- (void)loadMaster:(NSString *)url;
- (void)checkNext;
- (void)validateMediaURL:(NSString *)url expected:(NSTimeInterval)expected completion:(void (^)(BOOL, NSTimeInterval))completion;
- (void)checkAudio:(TBAudioRendition *)audio variant:(TBVariant *)variant;
- (void)select:(TBVariant *)selected;
@end

@implementation TBHLSFetch

+ (TBHTTPTask *)fetchURL:(NSString *)url userAgent:(NSString *)userAgent recording:(BOOL)recording duration:(NSTimeInterval)duration
              completion:(void (^)(NSArray *, NSArray *, NSError *))completion
{
    TBHLSFetch *fetch = [[self alloc] init];
    fetch.completion = completion;
    fetch.userAgent = userAgent;
    fetch.recording = recording;
    fetch.started = [NSDate timeIntervalSinceReferenceDate];
    fetch.expectedDuration = duration;
    NSMutableDictionary *headers = [@{@"Accept": @"application/vnd.apple.mpegurl, application/x-mpegURL, */*"} mutableCopy];
    if (userAgent.length) headers[@"User-Agent"] = userAgent;
    fetch.headers = headers;
    fetch.badURLs = [NSMutableSet set];
    fetch.badGroups = [NSMutableSet set];
    TBHTTPTask *task = [[TBHTTPTask alloc] init];
    fetch.outer = task;
    task.cancelBlock = ^{ [fetch cancel]; };
    [fetch loadMaster:url];
    return task;
}

- (BOOL)active { return !self.finished && self.outer && !self.outer.isCancelled; }

- (void)cancel
{
    self.finished = YES;
    [self.inner cancel];
    self.inner = nil;
    self.completion = nil;
    self.outer = nil;
}

- (void)finish:(NSArray *)variants audio:(NSArray *)audio error:(NSError *)error
{
    if (![self active]) return;
    self.finished = YES;
    TBHTTPTask *task = self.outer;
    void (^completion)(NSArray *, NSArray *, NSError *) = self.completion;
    self.completion = nil;
    self.inner = nil;
    self.outer = nil;
    task.cancelBlock = nil;
    TBPlaybackLog(@"HLS selection %.2f s, %lu attempts, %lu variants", [NSDate timeIntervalSinceReferenceDate] - self.started, (unsigned long)self.attempts, (unsigned long)variants.count);
    if (!task.isCancelled && completion) completion(variants, audio, error);
}

- (void)loadMaster:(NSString *)url
{
    self.inner = [TBHTTP get:url headers:self.headers maximumBytes:1024 * 1024 completionWithURL:^(NSInteger status, NSData *body, NSDictionary *headers, NSURL *finalURL, NSError *error) {
        if (![self active]) return;
        self.inner = nil;
        if (error || status != 200) {
            [self finish:nil audio:nil error:error ?: [TBPlayback badPlaylistError]];
            return;
        }
        NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"";
        NSArray *audio = nil;
        NSArray *variants = [TBMediaSelection variantsFromMaster:text baseURL:finalURL ?: [NSURL URLWithString:url] audioRenditions:&audio];
        NSMutableArray *playable = [NSMutableArray array];
        for (TBVariant *v in variants) {
            if (![TBPlayback deviceCanPlay:v]) continue;
            v.mediaUserAgent = self.userAgent;
            [playable addObject:v];
        }
        for (TBAudioRendition *r in audio) {
            r.mediaUserAgent = self.userAgent;
            for (TBAudioRendition *alternate in r.alternates) alternate.mediaUserAgent = self.userAgent;
        }
        self.audio = audio;
        // Within the best audio rank try the preferred resolution first, then lower or higher alternatives.
        NSInteger preferred = [[TBSettings preferredQuality] integerValue];
        if (preferred <= 0) preferred = 720;
        [playable sortUsingComparator:^NSComparisonResult(TBVariant *a, TBVariant *b) {
            if (a.audioRank != b.audioRank) return a.audioRank > b.audioRank ? NSOrderedAscending : NSOrderedDescending;
            NSInteger ah = [a qualityLines], bh = [b qualityLines];
            BOOL af = ah <= preferred, bf = bh <= preferred;
            if (af != bf) return af ? NSOrderedAscending : NSOrderedDescending;
            if (ah != bh) return af ? (ah > bh ? NSOrderedAscending : NSOrderedDescending) : (ah < bh ? NSOrderedAscending : NSOrderedDescending);
            return a.frameRate > b.frameRate ? NSOrderedAscending : (a.frameRate < b.frameRate ? NSOrderedDescending : NSOrderedSame);
        }];
        self.variants = playable;
        if (!self.recording && self.expectedDuration < 3600 && (![UIDevice currentDevice].systemVersion.length || [UIDevice currentDevice].systemVersion.integerValue >= 10)) {
            if (playable.count) [self select:playable.firstObject];
            else [self finish:nil audio:nil error:[TBPlayback badPlaylistError]];
        } else [self checkNext];
    }];
}

- (void)checkNext
{
    if (![self active]) return;
    // A few small manifests at most: rate-limited connections should not download a whole HLS ladder.
    if (self.next >= self.variants.count || self.attempts >= (self.recording ? 4 : 3)) {
        [self finish:nil audio:nil error:[TBPlayback badPlaylistError]];
        return;
    }
    TBVariant *variant = self.variants[self.next++];
    if ([self.badURLs containsObject:variant.url] || (variant.audioGroup.length && [self.badGroups containsObject:variant.audioGroup])) {
        [self checkNext];
        return;
    }
    self.attempts++;
    [self validateMediaURL:variant.url expected:self.expectedDuration completion:^(BOOL valid, NSTimeInterval duration) {
        if (!valid) {
            [self.badURLs addObject:variant.url];
            [self checkNext];
            return;
        }
        self.selectedDuration = duration;
        for (TBAudioRendition *r in self.audio) {
            if (r.url.length && [r.groupId isEqualToString:variant.audioGroup]) {
                [self checkAudio:r variant:variant];
                return;
            }
        }
        [self select:variant];
    }];
}

- (void)checkAudio:(TBAudioRendition *)audio variant:(TBVariant *)variant
{
    NSTimeInterval expected = self.expectedDuration > 0 ? self.expectedDuration : self.selectedDuration;
    [self validateMediaURL:audio.url expected:expected completion:^(BOOL valid, NSTimeInterval duration) {
        if (!valid) {
            [self.badGroups addObject:audio.groupId];
            [self checkNext];
            return;
        }
        [self select:variant];
    }];
}

- (void)validateMediaURL:(NSString *)url expected:(NSTimeInterval)expected completion:(void (^)(BOOL, NSTimeInterval))completion
{
    BOOL closed = self.recording || self.expectedDuration >= 3600;
    BOOL legacy = [UIDevice currentDevice].systemVersion.integerValue < 10;
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    self.inner = [TBHTTP get:url headers:self.headers maximumBytes:8 * 1024 * 1024 completionWithURL:^(NSInteger status, NSData *body, NSDictionary *headers, NSURL *finalURL, NSError *error) {
        if (![self active]) return;
        self.inner = nil;
        if (error || status != 200) {
            TBPlaybackLog(@"HLS media request failed: HTTP %ld, error %ld", (long)status, (long)error.code);
            completion(NO, 0);
            return;
        }
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            @autoreleasepool {
                NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
                NSURL *base = finalURL ?: [NSURL URLWithString:url];
                NSTimeInterval duration = closed ? [TBMediaSelection completedPlaylistDuration:text] : 0;
                BOOL valid = [text hasPrefix:@"#EXTM3U"] && (!closed || [TBMediaSelection duration:duration coversRecording:expected]);
                if (valid && legacy) {
                    if (closed) {
                        text = [TBMediaSelection legacyRecordingPlaylist:text baseURL:base];
                        valid = text != nil;
                    } else valid = [TBMediaSelection legacyPlaylistIsCompatible:text baseURL:base];
                }
                TBPlaybackLog(@"HLS validation: %lu bytes, %.0f/%.0f s, %.2f s, valid %d",
                              (unsigned long)body.length, duration, expected, [NSDate timeIntervalSinceReferenceDate] - start, valid);
                BOOL accepted = valid;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (![self active]) return;
                    if (accepted && closed) [[TBMediaProxy shared] cachePlaylist:text forURL:url baseURL:base userAgent:self.userAgent];
                    completion(accepted, duration);
                });
            }
        });
    }];
}

- (void)select:(TBVariant *)selected
{
    NSMutableArray *usable = [NSMutableArray array];
    // Keep alternative qualities with the selected audio preference, and never expose a known-bad playlist.
    for (TBVariant *v in self.variants) {
        if (v.audioRank != selected.audioRank || [self.badURLs containsObject:v.url] ||
            (v.audioGroup.length && [self.badGroups containsObject:v.audioGroup])) continue;
        [usable addObject:v];
    }
    selected.legacyValidated = YES;
    if (self.recording || self.expectedDuration >= 3600) {
        NSTimeInterval duration = self.expectedDuration > 0 ? self.expectedDuration : self.selectedDuration;
        // Other qualities are checked for a complete recording by the proxy if the user selects them.
        for (TBVariant *v in usable) v.recordingDuration = duration;
        for (TBAudioRendition *audio in self.audio) audio.recordingDuration = duration;
    }
    [usable sortUsingComparator:^NSComparisonResult(TBVariant *a, TBVariant *b) {
        if (a == b) return NSOrderedSame;
        if ([a qualityLines] != [b qualityLines]) return [a qualityLines] > [b qualityLines] ? NSOrderedAscending : NSOrderedDescending;
        if (a.frameRate != b.frameRate) return a.frameRate > b.frameRate ? NSOrderedAscending : NSOrderedDescending;
        if (a == selected) return NSOrderedAscending;
        if (b == selected) return NSOrderedDescending;
        return a.bandwidth < b.bandwidth ? NSOrderedAscending : (a.bandwidth > b.bandwidth ? NSOrderedDescending : NSOrderedSame);
    }];
    NSMutableArray *unique = [NSMutableArray array];
    for (TBVariant *v in usable) {
        TBVariant *last = unique.lastObject;
        if (last && [last qualityLines] == [v qualityLines] && fabs(last.frameRate - v.frameRate) < 1) continue;
        [unique addObject:v];
    }
    if (!self.recording) {
        for (TBAudioRendition *audio in self.audio) {
            if ([self.badGroups containsObject:audio.groupId]) continue;
            NSMutableArray *groupVariants = [NSMutableArray array];
            for (TBVariant *variant in self.variants) {
                if ([variant.audioGroup isEqualToString:audio.groupId] && ![self.badURLs containsObject:variant.url]) [groupVariants addObject:variant];
            }
            [groupVariants sortUsingComparator:^NSComparisonResult(TBVariant *a, TBVariant *b) {
                if ([a qualityLines] != [b qualityLines]) return [a qualityLines] > [b qualityLines] ? NSOrderedAscending : NSOrderedDescending;
                if (a.frameRate != b.frameRate) return a.frameRate > b.frameRate ? NSOrderedAscending : NSOrderedDescending;
                return NSOrderedSame;
            }];
            NSMutableArray *groupUnique = [NSMutableArray array];
            for (TBVariant *variant in groupVariants) {
                TBVariant *last = groupUnique.lastObject;
                if (!last || [last qualityLines] != [variant qualityLines] || fabs(last.frameRate - variant.frameRate) >= 1) [groupUnique addObject:variant];
            }
            audio.compatibleVariants = groupUnique;
        }
    }
    [self finish:unique audio:self.audio error:nil];
}

@end

@implementation TBPlayback

#pragma mark - Master playlists

+ (NSArray *)variantsFromMaster:(NSString *)text baseURL:(NSURL *)base audioRenditions:(NSArray **)renditions
{
    return [TBMediaSelection variantsFromMaster:text baseURL:base audioRenditions:renditions];
}

+ (BOOL)deviceCanPlay:(TBVariant *)variant
{
    if (![TBMediaSelection codecs:variant.codecs requireVideo:YES requireAudio:!variant.audioGroup.length]) return NO;
    BOOL old = [TBUtils deviceIsOldGeneration];
    if ([UIDevice currentDevice].systemVersion.integerValue < 11 && ![TBMediaSelection legacyAVCLevelSupported:variant.codecs oldDevice:old]) return NO;
    NSInteger height = [variant qualityLines];   // (an upright 720x1280 short takes the decoder what a 1280x720 picture does)
    double fps = variant.frameRate > 0 ? variant.frameRate : 30;
    if (old) return height <= 720 && fps <= 30.5;
    // A5 and A6: H.264 High Profile up to level 4.1, 1080p30. 1080p60 (level 4.2) is beyond them; 720p60 fits.
    if (height > 1080 || fps > 60.5) return NO;
    if (height >= 1080 && fps > 30.5) return NO;
    return YES;
}

+ (TBHTTPTask *)fetchMaster:(NSString *)url userAgent:(NSString *)userAgent recording:(BOOL)recording duration:(NSTimeInterval)duration completion:(void (^)(NSArray *variants, NSArray *audio, NSError *error))completion
{
    return [TBHLSFetch fetchURL:url userAgent:userAgent recording:recording duration:duration completion:completion];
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

+ (NSError *)recordingErrorProcessing:(BOOL)processing
{
    return processing ? TBMakeError(TBErrorOffline, L(@"The live stream has ended. Its recording may still be processing.")) :
        TBMakeError(TBErrorAPI, L(@"No compatible recording of this live stream could be loaded."));
}

// Keep all stream selection and network requests in a dedicated request object. The outer task owns
// that object until the request finishes or is cancelled.
+ (TBHTTPTask *)sourceForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    return [self sourceForVideo:videoId preferProgressive:preferProgressive live:NO excluding:nil completion:completion];
}

+ (TBHTTPTask *)sourceForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive live:(BOOL)live
                     excluding:(NSSet *)failedSelections completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    return [self resolveVideo:videoId preferProgressive:preferProgressive mp4Only:NO live:live excluding:failedSelections recordingOnly:NO minimumAudioRank:TBAudioDescriptive completion:completion];
}

+ (TBHTTPTask *)recordingForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive
                       completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    return [self recordingForVideo:videoId preferProgressive:preferProgressive excluding:nil completion:completion];
}

+ (TBHTTPTask *)recordingForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive
                       excluding:(NSSet *)failedSelections completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    return [self resolveVideo:videoId preferProgressive:preferProgressive mp4Only:NO live:NO excluding:failedSelections recordingOnly:YES minimumAudioRank:TBAudioDescriptive completion:completion];
}

+ (TBHTTPTask *)resolveVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only live:(BOOL)live excluding:(NSSet *)failedSelections recordingOnly:(BOOL)recordingOnly minimumAudioRank:(TBAudioRank)minimumAudioRank
                  completion:(void (^)(TBPlaybackSource *source, NSError *error))completion
{
    NSMutableArray *clients = [[TBPlayerClient playbackClients] mutableCopy];
    if (live) [clients insertObject:@(TBClientAndroid) atIndex:0];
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
                        preferProgressive:preferProgressive mp4Only:mp4Only forceResolver:forceResolver live:live excluding:failedSelections recordingOnly:recordingOnly minimumAudioRank:minimumAudioRank completion:completion];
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
    // An itag-only resolver map cannot establish the identity or byte ranges of a particular language track.
    if (!formats.count || !info.dashAudio || info.dashAudio.audioTrackId.length) return NO;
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
        v.colorDescription = d.colorDescription;
        v.codecs = [NSString stringWithFormat:@"%@,%@", d.codecs ?: @"avc1.4d401f", info.dashAudio.codecs ?: @"mp4a.40.2"];
        v.audioGroup = @"dash";
        v.audioRank = info.dashAudio.audioRank;
        v.dash = d;
        if (![self deviceCanPlay:v]) continue;
        TBVariant *last = variants.lastObject;
        if (last && [last qualityLines] == [v qualityLines] && fabs(last.frameRate - v.frameRate) < 1) continue;   // (one per size and frame rate)
        [variants addObject:v];
    }
    return variants;
}

+ (TBHTTPTask *)prepareRecordingVariants:(NSArray *)variants audio:(TBDashFormat *)audio completion:(void (^)(NSArray *, NSError *))completion
{
    TBHTTPTask *task = [[TBHTTPTask alloc] init];
    TBMediaProxy *proxy = [TBMediaProxy shared];
    NSInteger preferred = [[TBSettings preferredQuality] integerValue];
    if (preferred <= 0) preferred = 720;
    NSArray *ordered = [variants sortedArrayUsingComparator:^NSComparisonResult(TBVariant *a, TBVariant *b) {
        NSInteger ah = [a qualityLines], bh = [b qualityLines];
        BOOL af = ah <= preferred, bf = bh <= preferred;
        if (af != bf) return af ? NSOrderedAscending : NSOrderedDescending;
        if (ah != bh) return af ? (ah > bh ? NSOrderedAscending : NSOrderedDescending) : (ah < bh ? NSOrderedAscending : NSOrderedDescending);
        return NSOrderedSame;
    }];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        @autoreleasepool {
            if (task.isCancelled) return;
            NSString *problem = nil;
            NSMutableArray *usable = [variants mutableCopy];
            TBVariant *selected = nil;
            if ([proxy ensureRunning]) {
                dispatch_group_t group = dispatch_group_create();
                __block BOOL audioReady = NO;
                dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                    @autoreleasepool {
                        NSString *audioError = nil;
                        audioReady = !task.isCancelled && [proxy prepareRecordingDashFormat:audio error:&audioError];
                        if (!audioReady) TBPlaybackLog(@"Recording validation: audio itag %ld failed (%@)", (long)audio.itag, audioError ?: @"cancelled");
                    }
                });
                NSUInteger attempts = 0;
                for (TBVariant *variant in ordered) {
                    if (task.isCancelled) break;
                    if (attempts++ >= 3) break;
                    if ([proxy prepareRecordingDashFormat:variant.dash error:&problem]) { selected = variant; break; }
                    TBPlaybackLog(@"Recording validation: video itag %ld failed (%@)", (long)variant.dash.itag, problem ?: @"unreadable fragment");
                    [usable removeObjectIdenticalTo:variant];
                }
                dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
                dispatch_release(group);
#endif
                if (!audioReady) selected = nil;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (task.isCancelled) return;
                if (selected) {
                    selected.legacyValidated = YES;
                    completion(usable, nil);
                } else completion(nil, [self recordingErrorProcessing:NO]);
            });
        }
    });
    return task;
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
    NSMutableSet *groupsWritten = [NSMutableSet set];
    for (TBVariant *v in ordered) if (v.audioGroup.length) [groupsUsed addObject:v.audioGroup];
    for (TBAudioRendition *r in audio) {
        if (![groupsUsed containsObject:r.groupId] || [groupsWritten containsObject:r.groupId]) continue;
        NSString *proxied;
        if (r.dash) proxied = [proxy proxyURLForDashFormat:r.dash];
        else if (r.recordingDuration > 0 && r.url.length) proxied = [proxy proxyURLForRecordingPlaylist:[NSURL URLWithString:r.url] userAgent:r.mediaUserAgent duration:r.recordingDuration];
        else proxied = [proxy proxyURLForURL:[NSURL URLWithString:r.url] userAgent:r.mediaUserAgent];
        if ((r.url.length || r.dash) && !proxied) continue;
        NSString *name = [[(r.name ?: @"Default") stringByReplacingOccurrencesOfString:@"\"" withString:@"'"] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        [text appendFormat:@"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"%@\",NAME=\"%@\",DEFAULT=YES,AUTOSELECT=YES", r.groupId, name];
        if (proxied.length) [text appendFormat:@",URI=\"%@\"", proxied];
        [text appendString:@"\n"];
        [groupsWritten addObject:r.groupId];
    }
    for (TBVariant *v in ordered) {
        NSString *proxied;
        if (v.dash) proxied = [proxy proxyURLForDashFormat:v.dash];
        else if (v.recordingDuration > 0) proxied = [proxy proxyURLForRecordingPlaylist:[NSURL URLWithString:v.url] userAgent:v.mediaUserAgent duration:v.recordingDuration];
        else proxied = [proxy proxyURLForURL:[NSURL URLWithString:v.url] userAgent:v.mediaUserAgent];
        if (!proxied) continue;
        [text appendFormat:@"#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=%ld", (long)MAX(v.bandwidth, (NSInteger)100000)];
        if (v.width > 0 && v.height > 0) [text appendFormat:@",RESOLUTION=%ldx%ld", (long)v.width, (long)v.height];
        if (v.codecs.length) [text appendFormat:@",CODECS=\"%@\"", v.codecs];
        if (v.audioGroup.length) [text appendFormat:@",AUDIO=\"%@\"", v.audioGroup];
        [text appendFormat:@"\n%@\n", proxied];
    }
    return text;
}

+ (TBHTTPTask *)progressiveForVideo:(NSString *)videoId minimumAudioRank:(TBAudioRank)minimumAudioRank
                       completion:(void (^)(NSString *, NSInteger, NSString *, NSError *))completion
{
    return [self resolveVideo:videoId preferProgressive:YES mp4Only:YES live:NO excluding:nil recordingOnly:NO minimumAudioRank:minimumAudioRank completion:^(TBPlaybackSource *source, NSError *error) {
        if (source && source.audioRank < minimumAudioRank) completion(nil, 0, nil, [self noMP4Error]);
        else completion(source.progressiveURL, source.progressiveHeight, source.progressiveUserAgent, error);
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
    source.selectedVariant = nil;
    NSArray *variants = [source availableVariants];
    if (variants.count && !(progressive && source.progressiveURL.length && !source.audioChoice)) {
        // One rendition per master, chosen here - a multi-rendition ladder does not work: iOS 6's player picks the
        // initial variant by a low bandwidth guess and never climbs, so every video sat at 480p. "Auto" means the
        // highest the device plays comfortably (720p; 1080p30 is heavy on the iPad 2 but stays in the quality menu).
        TBVariant *v = [self variantFrom:variants forQuality:quality];
        BOOL isAuto = (v == nil);
        if (isAuto) {
            for (TBVariant *candidate in variants) if (candidate.legacyValidated) { v = candidate; break; }
            if (!v) v = [self variantFrom:variants forQuality:@"720"] ?: variants.firstObject;
        }
        NSArray *audio = source.audioRenditions;
        if ([source.audioChoice isKindOfClass:[TBAudioRendition class]]) audio = @[source.audioChoice];
        NSString *master = [self masterPlaylistForVariants:@[ v ] audio:audio startingWith:v];
        source.selectedVariant = v;
        if (chosen) *chosen = isAuto ? nil : v;   // (nil keeps the quality menu on "Auto")
        if (title) *title = isAuto ? L(@"Auto") : [v title];
        NSRange itag = [v.url rangeOfString:@"/itag/"];
        NSString *itagStr = itag.location != NSNotFound ? [v.url substringWithRange:NSMakeRange(itag.location + 6, MIN((NSUInteger)4, v.url.length - itag.location - 6))] : @"?";
        TBPlaybackLog(@"Playback: single rendition %@ %ldx%ld itag %@%@", [v title], (long)v.width, (long)v.height, itagStr, v.dash ? @" (dash)" : @" (hls)");
        NSString *url = [proxy proxyURLForPlaylistText:master];
        return url ? [NSURL URLWithString:url] : nil;
    }
    TBProgressiveFormat *choice = [source.audioChoice isKindOfClass:[TBProgressiveFormat class]] ? source.audioChoice : nil;
    NSString *progressiveURL = choice ? choice.url : source.progressiveURL;
    NSInteger height = choice ? choice.height : source.progressiveHeight;
    if (progressiveURL.length && ![source.audioChoice isKindOfClass:[TBAudioRendition class]]) {
        if (title) *title = height > 0 ? [NSString stringWithFormat:@"%ldp", (long)height] : L(@"Video");
        NSString *url = [proxy proxyURLForMP4URL:[NSURL URLWithString:progressiveURL] userAgent:source.progressiveUserAgent];
        return url ? [NSURL URLWithString:url] : nil;
    }
    return nil;
}

@end
