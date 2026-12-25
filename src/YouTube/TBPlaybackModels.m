#import "TBPlayback.h"
#import "TBShortMetadata.h"
#import <math.h>
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import "TBCommon.h"
#else
#define L(key) NSLocalizedString((key), nil)
#endif

static BOOL TBPlaybackFlag(id value)
{
    return ([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]]) && [value boolValue];
}

NSString *TBRecordingVariantKey(NSString *sourceKey, TBVariant *variant)
{
    if (!sourceKey.length || !variant) return nil;
    if (variant.dash.itag > 0) return [sourceKey stringByAppendingFormat:@":itag:%ld", (long)variant.dash.itag];
    return [sourceKey stringByAppendingFormat:@":%ldx%ld:%.2f:%@:%@", (long)variant.width, (long)variant.height,
            variant.frameRate, variant.codecs ?: @"", variant.audioGroup ?: @""];
}

// Keep known counts across pages and between the two Shorts sources.
void TBApplyShortCounts(NSArray *items)
{
    static NSCache *counts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        counts = [[NSCache alloc] init];
        counts.countLimit = 300;
    });
    for (TBVideo *video in items) {
        if (!video.videoId.length) continue;
        if (video.viewsText.length || video.viewCount > 0) {
            [counts setObject:@[video.viewsText ?: @"", @(video.viewCount)] forKey:video.videoId];
        } else {
            NSArray *cached = [counts objectForKey:video.videoId];
            if (cached.count == 2) {
                video.viewsText = cached.firstObject;
                video.viewCount = [cached.lastObject longLongValue];
            }
        }
    }
}

@implementation TBDashFormat
@end
@implementation TBAudioRendition
@end

@implementation TBProgressiveFormat
@end

@implementation TBPlayerInfo

- (void)updateLiveStateWithDetails:(NSDictionary *)details broadcast:(NSDictionary *)broadcast
{
    self.isLiveContent = TBPlaybackFlag(details[@"isLiveContent"]);
    self.isPostLiveDvr = TBPlaybackFlag(details[@"isPostLiveDvr"]) || TBPlaybackFlag(broadcast[@"isPostLiveDvr"]);
    id liveFlag = broadcast[@"isLiveNow"];
    BOOL liveNow = TBPlaybackFlag(liveFlag);
    BOOL explicitlyOffline = ([liveFlag isKindOfClass:[NSNumber class]] || [liveFlag isKindOfClass:[NSString class]]) && !liveNow;
    id end = broadcast[@"endTimestamp"];
    BOOL explicitEnd = [end isKindOfClass:[NSString class]] && [end length] > 0;
    self.isLive = liveNow || TBPlaybackFlag(details[@"isLive"]);
    BOOL finishedVideo = self.isLiveContent && (!self.isLive || explicitlyOffline) && !TBPlaybackFlag(details[@"isUpcoming"]) &&
        ![self.status isEqualToString:@"LIVE_STREAM_OFFLINE"] && isfinite(self.lengthSeconds) && self.lengthSeconds > 0;
    self.liveBroadcastEnded = !liveNow && (explicitEnd || self.isPostLiveDvr || finishedVideo);
    if (self.liveBroadcastEnded) self.isLive = NO;
}

- (BOOL)isPlayable
{
    return [self.status isEqualToString:@"OK"] && (self.hlsManifestURL.length || self.progressiveURL.length || (self.dashVideo.count && self.dashAudio));
}

@end

@implementation TBPlaybackSource

- (NSArray *)availableVariants
{
    TBAudioRendition *choice = self.audioChoice;
    if (![choice isKindOfClass:[TBAudioRendition class]]) {
        TBVariant *first = self.variants.firstObject;
        if (first.audioRank < TBAudioOriginal) return self.variants;
        NSMutableArray *original = [NSMutableArray array];
        for (TBVariant *variant in self.variants)
            if (variant.audioRank == TBAudioOriginal) [original addObject:variant];
        return original;
    }
    for (TBAudioRendition *audio in self.audioRenditions) {
        if ([audio.groupId isEqualToString:choice.groupId] && audio.compatibleVariants.count) return audio.compatibleVariants;
    }
    NSMutableArray *compatible = [NSMutableArray array];
    for (TBVariant *variant in self.variants) {
        if ([variant.audioGroup isEqualToString:choice.groupId]) [compatible addObject:variant];
    }
    return compatible;
}

- (NSArray *)availableAudioChoices
{
    if (self.isLive || self.info.liveBroadcastEnded) return @[];
    if (self.variants.count) {
        NSString *automaticGroup = [(TBVariant *)self.variants.firstObject audioGroup];
        NSMutableArray *choices = [NSMutableArray array];
        NSMutableSet *names = [NSMutableSet set];
        for (TBAudioRendition *primary in self.audioRenditions) {
            if (!primary.compatibleVariants.count && ![primary.groupId isEqualToString:automaticGroup]) continue;
            if ([primary.groupId isEqualToString:automaticGroup] && primary.name.length) [names addObject:primary.name];
        }
        for (TBAudioRendition *primary in self.audioRenditions) {
            if (!primary.compatibleVariants.count && ![primary.groupId isEqualToString:automaticGroup]) continue;
            NSMutableArray *tracks = [NSMutableArray arrayWithArray:primary.alternates ?: @[]];
            if (![primary.groupId isEqualToString:automaticGroup]) [tracks insertObject:primary atIndex:0];
            for (TBAudioRendition *track in tracks) {
                if (!track.name.length || [names containsObject:track.name]) continue;
                [names addObject:track.name];
                [choices addObject:track];
            }
        }
        return choices;
    }
    // Each language appears only once, in the best compatible progressive format.
    NSMutableArray *choices = [NSMutableArray array];
    NSMutableSet *known = [NSMutableSet set];
    for (TBProgressiveFormat *candidate in self.info.progressiveCandidates) {
        if ([candidate.url isEqualToString:self.progressiveURL] && candidate.audioTrackId.length) [known addObject:candidate.audioTrackId];
    }
    for (TBProgressiveFormat *candidate in self.info.progressiveCandidates) {
        NSString *identity = candidate.audioTrackId.length ? candidate.audioTrackId : candidate.languageCode;
        if (!identity.length || !candidate.url.length || [known containsObject:identity]) continue;
        [known addObject:identity];
        [choices addObject:candidate];
    }
    return choices;
}

static NSString *TBAudioLanguage(id track)
{
    NSString *code = nil, *name = nil;
    if ([track isKindOfClass:[TBAudioRendition class]]) {
        TBAudioRendition *audio = track;
        code = audio.languageCode.length ? audio.languageCode : audio.dash.audioTrackId;
        name = audio.name;
    } else {
        TBProgressiveFormat *audio = track;
        code = audio.languageCode.length ? audio.languageCode : audio.audioTrackId;
        name = audio.audioTrackName;
    }
    NSString *base = [[code.lowercaseString componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"-_."]] firstObject];
    if ((base.length == 2 || base.length == 3) && [base rangeOfCharacterFromSet:[[NSCharacterSet letterCharacterSet] invertedSet]].location == NSNotFound) return base;
    NSString *label = [[name componentsSeparatedByString:@"("] firstObject];
    label = [label stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;

    if ([label hasPrefix:@"english"] || [label hasPrefix:@"angličtina"] || [label hasPrefix:@"tiếng anh"]) return @"en";
    if ([label hasPrefix:@"czech"] || [label hasPrefix:@"čeština"]) return @"cs";
    if ([label hasPrefix:@"vietnamese"] || [label hasPrefix:@"tiếng việt"]) return @"vi";
    return label;
}

- (NSArray *)audioChoicesForLanguage:(NSString *)language
{
    NSMutableSet *seen = [NSMutableSet set];
    NSString *group = [(TBVariant *)self.variants.firstObject audioGroup];
    for (TBAudioRendition *audio in self.audioRenditions) {
        if (![audio.groupId isEqualToString:group] && audio.audioRank != TBAudioOriginal) continue;
        NSString *key = TBAudioLanguage(audio);
        if (key.length) [seen addObject:key];
    }
    if (!self.variants.count) {
        for (TBProgressiveFormat *audio in self.info.progressiveCandidates) {
            if (![audio.url isEqualToString:self.progressiveURL] && audio.audioRank != TBAudioOriginal) continue;
            NSString *key = TBAudioLanguage(audio);
            if (key.length) [seen addObject:key];
        }
    }
    NSMutableArray *english = [NSMutableArray array], *local = [NSMutableArray array], *rest = [NSMutableArray array];
    for (id track in [self availableAudioChoices]) {
        NSString *key = TBAudioLanguage(track);
        if (key.length && [seen containsObject:key]) continue;
        if (key.length) [seen addObject:key];
        if ([key isEqualToString:@"en"]) [english addObject:track];
        else if ([key isEqualToString:language]) [local addObject:track];
        else [rest addObject:track];
    }
    [english addObjectsFromArray:local];
    [english addObjectsFromArray:rest];
    return english;
}

- (BOOL)hasHLS
{
    return self.variants.count > 0;
}

- (BOOL)isRemuxed
{
    return self.variants.count > 0 && [(TBVariant *)self.variants[0] dash] != nil;
}

@end

@implementation TBVariant

- (BOOL)isH264
{
    return [self.codecs rangeOfString:@"avc1" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

- (NSInteger)qualityLines
{
    return self.width > 0 && self.width < self.height ? self.width : self.height;
}

- (NSString *)title
{
    NSInteger lines = [self qualityLines];
    if (lines <= 0) return L(@"Video");
    if (self.frameRate > 30.5) return [NSString stringWithFormat:@"%ldp%.0f", (long)lines, self.frameRate];
    return [NSString stringWithFormat:@"%ldp", (long)lines];
}

- (NSString *)qualityKey
{
    NSInteger lines = [self qualityLines];
    if (lines < 720 && self.frameRate <= 30.5) return [NSString stringWithFormat:@"%ld", (long)lines];
    return [NSString stringWithFormat:@"%ldp%d", (long)lines, self.frameRate > 30.5 ? 60 : 30];
}

@end
