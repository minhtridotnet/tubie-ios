#import "TBNowPlaying.h"
#import "TBCommon.h"
#import "TBModels.h"
#import "TBImageLoader.h"
#import "TBUtils.h"
#import <MediaPlayer/MediaPlayer.h>

static __weak id TBArtworkOwner;
static const void *TBArtworkOwnerIdentity;
static NSString *TBArtworkVideoID;
static MPMediaItemArtwork *TBArtwork;
static NSDictionary *TBNowPlayingMetadata;
static id TBArtworkToken;
static NSUInteger TBArtworkGeneration;
static BOOL TBArtworkRequested;

static void TBPublishNowPlaying(void)
{
    NSMutableDictionary *info = [TBNowPlayingMetadata mutableCopy];
    if (TBArtwork) info[MPMediaItemPropertyArtwork] = TBArtwork;
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
}

static NSUInteger TBArtworkTier(void)
{
    NSInteger version = [UIDevice currentDevice].systemVersion.integerValue;
    if (version < 7) return TBIsPad() ? 2 : ([TBUtils screenScale] > 1 ? 1 : 0);
    if (version < 11 && [TBUtils physicalMemoryMB] <= 512) return 1;
    return 2;
}

static void TBLoadArtwork(NSString *videoID, NSUInteger tier, NSUInteger generation)
{
    NSArray *names = @[@"mqdefault", @"sddefault", @"maxresdefault"];
    NSArray *widths = @[@320, @640, @1280];
    NSUInteger width = [widths[tier] unsignedIntegerValue];
    NSString *url = [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/%@.jpg", videoID, names[tier]];
    id token = [[TBImageLoader shared] loadArtwork:url maxPixels:width completion:^(UIImage *image) {
        if (generation != TBArtworkGeneration || !TBArtworkOwner) return;
        TBArtworkToken = nil;
        // Missing YouTube thumbnails sometimes return a tiny placeholder image.
        if (image.CGImage && CGImageGetWidth(image.CGImage) >= width * 3 / 4) {
            TBArtwork = [[MPMediaItemArtwork alloc] initWithImage:image];
            TBPublishNowPlaying();
        } else if (tier > 0) {
            TBLoadArtwork(videoID, tier - 1, generation);
        }
    }];
    // Cache hits can invoke the completion immediately, including a fallback request.
    if (token && generation == TBArtworkGeneration) TBArtworkToken = token;
}

void TBUpdateNowPlaying(TBVideo *video, id owner)
{
    if (!NSClassFromString(@"MPNowPlayingInfoCenter") || !video.videoId.length || !owner) return;
    if (![TBArtworkVideoID isEqualToString:video.videoId]) {
        TBArtworkGeneration++;
        [[TBImageLoader shared] cancelToken:TBArtworkToken];
        TBArtworkToken = nil;
        TBArtworkVideoID = [video.videoId copy];
        TBArtwork = nil;
        TBArtworkRequested = NO;
    }
    TBArtworkOwner = owner;
    TBArtworkOwnerIdentity = (__bridge const void *)owner;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    if (video.title.length) info[MPMediaItemPropertyTitle] = video.title;
    if (video.channelName.length) info[MPMediaItemPropertyArtist] = video.channelName;
    if (video.lengthSeconds > 0) info[MPMediaItemPropertyPlaybackDuration] = @(video.lengthSeconds);
    TBNowPlayingMetadata = info;
    TBPublishNowPlaying();
    if (!TBArtworkRequested) {
        TBArtworkRequested = YES;
        TBLoadArtwork(TBArtworkVideoID, TBArtworkTier(), TBArtworkGeneration);
    }
}

void TBClearNowPlaying(id owner)
{
    if (!NSClassFromString(@"MPNowPlayingInfoCenter") || TBArtworkOwnerIdentity != (__bridge const void *)owner) return;
    TBArtworkGeneration++;
    [[TBImageLoader shared] cancelToken:TBArtworkToken];
    TBArtworkToken = nil;
    TBArtworkOwner = nil;
    TBArtworkOwnerIdentity = NULL;
    TBArtworkVideoID = nil;
    TBArtworkRequested = NO;
    TBArtwork = nil;
    TBNowPlayingMetadata = nil;
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;
}
