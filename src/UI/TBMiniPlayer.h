#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "TBModels.h"
@class TBWatchQueue;
#import "TBPlayback.h"

// A snapshot of a playing video handed between the full watch screen and the floating mini player. It carries the live
// AVPlayer itself, so neither screen needs to recreate the item during the handoff.
@interface TBPlaybackSession : NSObject
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) UIView *videoSurface;
@property (nonatomic, strong) TBVideo *video;
@property (nonatomic, strong) TBPlaybackSource *source;
@property (nonatomic, strong) TBWatchInfo *watchInfo;
@property (nonatomic) NSUInteger relatedVisible;
@property (nonatomic, strong) TBCaptionTrack *captionTrack;
@property (nonatomic, strong) NSArray *captionCues;
@property (nonatomic) BOOL captionsInfoFetched;
@property (nonatomic, strong) TBHTTPTask *sourceTask;
@property (nonatomic, strong) TBHTTPTask *infoTask;
@property (nonatomic, strong) NSError *loadError;
@property (nonatomic, copy) void (^onSource)(TBPlaybackSource *, NSError *);
@property (nonatomic, copy) void (^onInfo)(TBWatchInfo *);
@property (nonatomic) BOOL recording;
@property (nonatomic) NSUInteger recoveryAttempts;
- (void)resolveSourceExcluding:(NSSet *)excluded;
- (void)fetchWatchInfo;
- (void)cancelRequests;
@property (nonatomic, strong) TBWatchQueue *playQueue;
@property (nonatomic, copy) NSString *quality;
@property (nonatomic, strong) TBVariant *currentVariant;
@property (nonatomic) double position;
@property (nonatomic) double pendingSeek;
@property (nonatomic) BOOL wantsToPlay;
@property (nonatomic) BOOL ended;
@property (nonatomic) BOOL loopVideo;
@property (nonatomic) BOOL statsVisible;
@property (nonatomic) CGPoint statsPosition;
@property (nonatomic) BOOL loopingSeek;
@property (nonatomic) NSTimeInterval restartStarted;
@property (nonatomic) BOOL rebuiltForRestart;
- (void)restartWithCompletion:(void (^)(BOOL finished))completion;
- (void)resetRestart;
- (BOOL)canResumeRestart;
- (BOOL)restartTimedOutAt:(NSTimeInterval)now;
@property (nonatomic) NSUInteger proxyGeneration;
@property (nonatomic) float playbackRate;   // the speed this item plays at (0 = normal)
@property (nonatomic) float chosenRate;
@property (nonatomic) float verifiedLegacyRate;
@property (nonatomic) float rejectedLegacyRate;
@property (nonatomic) BOOL speedLookupFailed;
@property (nonatomic) BOOL manualMP4;
@property (nonatomic) BOOL advanceWhenAdopted;
@property (nonatomic) BOOL speedMP4;        // iOS 6: the item is the MP4 played for another speed (not the HLS rendition)
// Plays at the chosen speed ([AVPlayer play] alone would fall back to 1x)
- (void)play;
@end

// A small floating bar (its own window above the app) that keeps a video playing after the watch screen is minimised.
// Tapping the picture or the title opens the watch screen again with the very same player; the X stops it.
@interface TBMiniPlayer : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL active;
// The watch screen attaches its layer before completing the transfer. Return NO if presentation cannot begin.
@property (nonatomic, copy) BOOL (^onExpand)(TBPlaybackSession *session);

- (void)showSession:(TBPlaybackSession *)session;   // adopt a session and float the bar
- (void)resumeSessionIfNeeded:(TBPlaybackSession *)session;
- (CGRect)videoRectInView:(UIView *)view;
- (UIView *)barPreviewInView:(UIView *)view title:(NSString *)title playing:(BOOL)playing replay:(BOOL)replay;
- (void)animateExpansionOfSession:(TBPlaybackSession *)session toView:(UIView *)view animations:(dispatch_block_t)animations completion:(dispatch_block_t)completion;
- (void)finishExpansionOfSession:(TBPlaybackSession *)session; // hide the bar after the watch surface attaches
- (void)suspendForShorts:(id)token;
- (void)resumeAfterShorts:(id)token;
- (void)dismiss;                                     // stop and clear

@end
