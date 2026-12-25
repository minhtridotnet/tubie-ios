#import "TBWatchQueue.h"
#import "TBPlaybackLog.h"
#import "TBPlaybackStatsView.h"
#import "TBNowPlaying.h"
#import "TBPlayerView.h"
#import "TBMiniPlayer.h"
#import "TBMediaProxy.h"
#import "TBSettings.h"
#import "TBLibrary.h"
#import "TBTheme.h"
#import "TBUtils.h"
#import "TBModern.h"
#import "TBCommon.h"
#import "TBInnertube.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <MediaPlayer/MediaPlayer.h>

@interface TBPlaybackSession ()
@property (nonatomic) NSUInteger restartGeneration;
@property (nonatomic) NSTimeInterval restartSeekFinished;
@property (nonatomic) BOOL restartReady;
@property (nonatomic) NSUInteger sourceGeneration;
@property (nonatomic) NSUInteger infoGeneration;
@end

@implementation TBPlaybackSession
- (void)dealloc
{
    [_sourceTask cancel];
    [_infoTask cancel];
}

- (void)resetRestart
{
    self.restartGeneration++;
    self.loopingSeek = NO;
    self.restartStarted = 0;
    self.restartSeekFinished = 0;
    self.restartReady = NO;
    self.rebuiltForRestart = NO;
}

- (void)restartWithCompletion:(void (^)(BOOL finished))completion
{
    [self resetRestart];
    self.loopingSeek = YES;
    self.restartStarted = [NSDate timeIntervalSinceReferenceDate];
    self.position = 0;
    self.pendingSeek = -1;
    self.ended = NO;
    [self.player pause];
    [TBSettings setResumePosition:0 forVideo:self.video.videoId];
    [[TBLibrary shared] updatePosition:0 forVideo:self.video.videoId];
    NSUInteger generation = self.restartGeneration;
    AVPlayerItem *item = self.player.currentItem;
    __weak TBPlaybackSession *weakSelf = self;
    CMTime start = kCMTimeZero;
    if (item.seekableTimeRanges.count) {
        CMTimeRange range = [item.seekableTimeRanges.firstObject CMTimeRangeValue];
        if (CMTIME_IS_NUMERIC(range.start) && CMTimeCompare(range.start, kCMTimeZero) > 0) start = range.start;
    }
    [[TBMediaProxy shared] resetBufferEstimate];
    [self.player seekToTime:start toleranceBefore:kCMTimeZero toleranceAfter:CMTimeMake(1, 10) completionHandler:^(BOOL finished) {
        TBMain(^{
            TBPlaybackSession *session = weakSelf;
            if (!session || session.restartGeneration != generation || session.player.currentItem != item) return;
            session.loopingSeek = NO;
            session.restartSeekFinished = [NSDate timeIntervalSinceReferenceDate];
            TBPlaybackLog(@"Replay %@: seek %.2f s, success %d", session.video.videoId,
                          session.restartSeekFinished - session.restartStarted, finished);
            completion(finished);
        });
    }];
}

- (BOOL)canResumeRestart
{
    if (!self.restartStarted || self.restartReady) return YES;
    AVPlayerItem *item = self.player.currentItem;
    if (self.loopingSeek || item.status != AVPlayerItemStatusReadyToPlay) return NO;
    double position = CMTimeGetSeconds(self.player.currentTime);
    BOOL buffered = item.playbackLikelyToKeepUp;
    for (NSValue *value in item.loadedTimeRanges) {
        CMTimeRange range = [value CMTimeRangeValue];
        double start = CMTimeGetSeconds(range.start), end = CMTimeGetSeconds(CMTimeRangeGetEnd(range));
        if (start <= position + 0.1 && end >= position + 0.25) { buffered = YES; break; }
    }
    // Some legacy items never report a loaded range until playback is requested.
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSTimeInterval waiting = now - (self.restartSeekFinished ?: self.restartStarted);
    if (!buffered && waiting < (item.playbackBufferEmpty ? 1.0 : 0.5)) return NO;
    self.restartReady = YES;
    NSString *format = self.speedMP4 || !self.source.hasHLS ? @"MP4" : (self.source.isRemuxed ? @"DASH" : @"HLS");
    TBPlaybackLog(@"Replay %@ (%@): ready %.2f s", self.video.videoId, format, now - self.restartStarted);
    return YES;
}

- (BOOL)restartTimedOutAt:(NSTimeInterval)now
{
    if (!self.restartStarted) return NO;
    double position = CMTimeGetSeconds(self.player.currentTime);
    double duration = CMTimeGetSeconds(self.player.currentItem.duration);
    if (self.restartReady && position > 0 && (!isfinite(duration) || position < duration - MIN(0.1, duration * 0.1)) && self.player.rate > 0) {
        TBPlaybackLog(@"Replay %@: first progress %.2f s at %.2f", self.video.videoId, now - self.restartStarted, position);
        [self resetRestart];
        return NO;
    }
    if (!self.wantsToPlay && self.restartReady && self.player.currentItem.status == AVPlayerItemStatusReadyToPlay &&
        isfinite(position) && position < 1) {
        [self resetRestart];
        return NO;
    }
    return now - self.restartStarted > (self.rebuiltForRestart ? 20 : 6);
}

- (void)cancelRequests
{
    [self resetRestart];
    self.sourceGeneration++;
    self.infoGeneration++;
    [self.sourceTask cancel];
    [self.infoTask cancel];
    self.sourceTask = nil;
    self.infoTask = nil;
    self.onSource = nil;
    self.onInfo = nil;
}

- (void)resolveSourceExcluding:(NSSet *)excluded
{
    NSUInteger generation = ++self.sourceGeneration;
    [self.sourceTask cancel];
    self.sourceTask = nil;
    self.loadError = nil;
    NSString *videoID = self.video.videoId;
    __weak TBPlaybackSession *weakSelf = self;
    void (^completion)(TBPlaybackSource *, NSError *) = ^(TBPlaybackSource *source, NSError *error) {
        TBPlaybackSession *session = weakSelf;
        if (!session || generation != session.sourceGeneration || ![session.video.videoId isEqualToString:videoID]) return;
        session.sourceGeneration++;
        session.sourceTask = nil;
        session.loadError = error;
        if (session.onSource) session.onSource(source, error);
    };
    TBHTTPTask *task = self.recording ?
        [TBPlayback recordingForVideo:videoID preferProgressive:NO excluding:excluded completion:completion] :
        [TBPlayback sourceForVideo:videoID preferProgressive:NO live:self.video.isLive excluding:excluded completion:completion];
    if (generation == self.sourceGeneration) self.sourceTask = task;
}

- (void)fetchWatchInfo
{
    if (self.watchInfo || self.infoTask) return;
    NSUInteger generation = ++self.infoGeneration;
    NSString *videoID = self.video.videoId;
    __weak TBPlaybackSession *weakSelf = self;
    TBHTTPTask *task = [TBInnertube watchInfo:videoID completion:^(TBWatchInfo *info, NSError *error) {
        TBPlaybackSession *session = weakSelf;
        if (!session || generation != session.infoGeneration || ![session.video.videoId isEqualToString:videoID]) return;
        session.infoGeneration++;
        session.infoTask = nil;
        session.watchInfo = info;
        session.relatedVisible = MIN((NSUInteger)20, info.related.count);
        if (info && session.onInfo) session.onInfo(info);
    }];
    if (generation == self.infoGeneration) self.infoTask = task;
}

- (void)play
{
    // (setting the rate starts the player at that speed; play would reset it to 1x)
    float rate = self.playbackRate;
    if (rate > 0.01f && fabsf(rate - 1.0f) > 0.01f) self.player.rate = rate;
    else [self.player play];
}
@end

#pragma mark - Views

// A view whose layer shows the video
@interface TBMiniVideoView : UIView
@end
@implementation TBMiniVideoView
+ (Class)layerClass { return [AVPlayerLayer class]; }
@end

// The floating window: taps on empty space fall through to the app underneath
@interface TBMiniWindow : UIWindow
@property (nonatomic, weak) UIView *interactiveBar;
@end
@implementation TBMiniWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *hit = [super hitTest:point withEvent:event];
    UIView *bar = self.interactiveBar;
    return bar && (hit == bar || [hit isDescendantOfView:bar]) ? hit : nil;
}
@end

// The overlay may participate in status-bar decisions on iOS 7–10 even though it is never made key.
@interface TBMiniRootController : UIViewController
@end
@implementation TBMiniRootController
- (UIStatusBarStyle)preferredStatusBarStyle { return [[TBTheme shared] statusBarStyle]; }
@end

#pragma mark - Mini player

@interface TBMiniPlayer () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) TBMiniWindow *window;
@property (nonatomic, strong) UIView *container;   // rotated by hand so the bar follows the device
@property (nonatomic, strong) UIView *bar;
@property (nonatomic, strong) UIView *hairline;
@property (nonatomic, strong) UIView *videoHost;
@property (nonatomic, strong) UIView *progressBar;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic) BOOL interrupted;
@property (nonatomic) BOOL inBackground;
@property (nonatomic) NSTimeInterval stalledSince;
@property (nonatomic) double lastPosition;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) TBPlaybackSession *session;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) BOOL queueAdvancing;
@property (nonatomic, strong) id shortsToken;
@property (nonatomic) BOOL resumeQueueAfterShorts;
@property (nonatomic) NSUInteger queueGeneration;
@property (nonatomic) NSInteger ticks;
@property (nonatomic) BOOL expanding;
@property (nonatomic) BOOL expansionDragging;
@property (nonatomic) BOOL closing;
@property (nonatomic) BOOL closeDragging;
@property (nonatomic) CGRect expansionStartFrame;
@property (nonatomic) CGRect draggedFrame;
@property (nonatomic) BOOL hasDraggedFrame;
@end

@implementation TBMiniPlayer

+ (instancetype)shared
{
    static TBMiniPlayer *mini;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mini = [[TBMiniPlayer alloc] init]; });
    return mini;
}

- (AVPlayerLayer *)videoLayer { return (AVPlayerLayer *)self.session.videoSurface.layer; }

- (void)buildIfNeeded
{
    if (self.window) return;
    self.window = [[TBMiniWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.windowLevel = UIWindowLevelNormal + 1;
    self.window.backgroundColor = [UIColor clearColor];

    self.container = [[UIView alloc] initWithFrame:self.window.bounds];
    self.container.backgroundColor = [UIColor clearColor];
    if (TBModernIOS()) {
        // iOS 7 and newer rotate a window through its root view controller (and size the screen's bounds with the
        // orientation): the container is that controller's view, nothing is rotated by hand
        UIViewController *root = [[TBMiniRootController alloc] init];
        root.view = self.container;
        self.window.rootViewController = root;
    } else {
        [self.window addSubview:self.container];
    }

    self.bar = [[UIView alloc] initWithFrame:CGRectZero];
    self.bar.backgroundColor = [UIColor colorWithWhite:0.07 alpha:1];
    self.bar.clipsToBounds = YES;
    [self.container addSubview:self.bar];
    self.window.interactiveBar = self.bar;

    self.hairline = [[UIView alloc] initWithFrame:CGRectZero];
    self.hairline.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    [self.bar addSubview:self.hairline];

    self.videoHost = [[UIView alloc] initWithFrame:CGRectZero];
    self.videoHost.backgroundColor = [UIColor blackColor];
    self.videoHost.userInteractionEnabled = YES;
    [self.bar addSubview:self.videoHost];
    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    self.spinner.hidesWhenStopped = YES;
    [self.bar addSubview:self.spinner];
    self.progressBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.progressBar.backgroundColor = [[TBTheme shared] liveColor];
    self.progressBar.userInteractionEnabled = NO;
    [self.bar addSubview:self.progressBar];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.backgroundColor = [UIColor clearColor];
    self.titleLabel.textColor = [UIColor whiteColor];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.userInteractionEnabled = YES;
    [self.bar addSubview:self.titleLabel];

    self.playButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.playButton setImage:[[TBTheme shared] playIcon] forState:UIControlStateNormal];
    [self.playButton addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];
    self.playButton.showsTouchWhenHighlighted = YES;
    self.playButton.accessibilityLabel = L(@"Play");
    [self.bar addSubview:self.playButton];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.closeButton setImage:[[TBTheme shared] closeIconWhite] forState:UIControlStateNormal];
    [self.closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    self.closeButton.showsTouchWhenHighlighted = YES;
    self.closeButton.accessibilityLabel = L(@"Close");
    [self.bar addSubview:self.closeButton];

    for (UIView *v in @[ self.videoHost, self.titleLabel ]) {
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(expandTapped)];
        [v addGestureRecognizer:tap];
    }
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(expandDragged:)];
    pan.maximumNumberOfTouches = 1;
    pan.delegate = self;
    [self.bar addGestureRecognizer:pan];
}

// The window stays in fixed (portrait) coordinates; the container is rotated to match the interface
- (void)layoutForOrientation
{
    if (!self.container) return;
    if (TBModernIOS()) {   // (the root view controller rotated the container already)
        [self layoutBar];
        return;
    }
    UIInterfaceOrientation o = [UIApplication sharedApplication].statusBarOrientation;
    CGFloat angle = 0;
    if (o == UIInterfaceOrientationLandscapeLeft) angle = -M_PI_2;
    else if (o == UIInterfaceOrientationLandscapeRight) angle = M_PI_2;
    else if (o == UIInterfaceOrientationPortraitUpsideDown) angle = M_PI;
    CGSize screen = [UIScreen mainScreen].bounds.size;   // portrait: width < height
    BOOL landscape = UIInterfaceOrientationIsLandscape(o);
    CGSize size = landscape ? CGSizeMake(screen.height, screen.width) : screen;
    self.container.bounds = CGRectMake(0, 0, size.width, size.height);
    self.container.transform = CGAffineTransformMakeRotation(angle);
    self.container.center = CGPointMake(screen.width / 2, screen.height / 2);
    [self layoutBar];
}

- (CGRect)videoRectInView:(UIView *)view
{
    [self buildIfNeeded];
    [self layoutForOrientation];
    CGRect rect = [self.videoHost convertRect:self.videoHost.bounds toView:self.window];
    if (!view.window) return rect;
    rect = [self.window convertRect:rect toWindow:view.window];
    return [view convertRect:rect fromView:view.window];
}

- (UIView *)barPreviewInView:(UIView *)view title:(NSString *)title playing:(BOOL)playing replay:(BOOL)replay
{
    self.titleLabel.text = title;
    self.progressBar.hidden = YES;
    TBTheme *theme = [TBTheme shared];
    [self.playButton setImage:replay ? [theme replayIcon] : (playing ? [theme pauseIcon] : [theme playIcon]) forState:UIControlStateNormal];
    [self.bar layoutIfNeeded];
    UIGraphicsBeginImageContextWithOptions(self.bar.bounds.size, YES, [UIScreen mainScreen].scale);
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (context) [self.bar.layer renderInContext:context];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    UIImageView *preview = [[UIImageView alloc] initWithImage:image];
    preview.backgroundColor = self.bar.backgroundColor;
    CGRect rect = [self.bar convertRect:self.bar.bounds toView:self.window];
    rect = [self.window convertRect:rect toWindow:view.window];
    preview.frame = [view convertRect:rect fromView:view.window];
    return preview;
}

- (void)layoutBar
{
    // The bar is transformed during a drag. Setting its frame then moves the video twice.
    if (self.expansionDragging || self.expanding) return;
    CGFloat W = self.container.bounds.size.width, H = self.container.bounds.size.height;
    CGFloat barH = 62, tabBar = 49;
    // the bar sits on the tab bar, which is taller above the home indicator of iOS 11+ (and lower in landscape)
    UIViewController *root = [UIApplication sharedApplication].delegate.window.rootViewController;
    if ([root isKindOfClass:[UITabBarController class]]) {
        CGFloat h = ((UITabBarController *)root).tabBar.frame.size.height;
        if (h > 0) tabBar = h;
    }
    UIEdgeInsets safe = TBSafeAreaInsets(self.container);   // the notch's sides in landscape
    self.bar.frame = CGRectMake(safe.left, H - tabBar - barH, W - safe.left - safe.right, barH);
    W = self.bar.bounds.size.width;
    self.hairline.frame = CGRectMake(0, 0, W, 0.5);
    CGFloat videoW = floor(barH * 16.0 / 9.0);
    self.videoHost.frame = CGRectMake(0, 0, videoW, barH);
    self.spinner.center = self.videoHost.center;
    [self updateProgress];
    if (self.session.videoSurface.superview == self.videoHost && !self.expansionDragging && !self.expanding)
        self.session.videoSurface.frame = self.videoHost.bounds;
    CGFloat rightX = W;
    self.closeButton.frame = CGRectMake(rightX - 46, (barH - 44) / 2, 44, 44); rightX -= 46;
    self.playButton.frame = CGRectMake(rightX - 46, (barH - 44) / 2, 44, 44); rightX -= 46;
    self.titleLabel.frame = CGRectMake(videoW + 10, 0, MAX(0, rightX - videoW - 18), barH);
}

#pragma mark - Show / detach / dismiss

- (void)showSession:(TBPlaybackSession *)session
{
    if (!session.video) return;
    if (_active) [self dismiss];
    self.session = session;
    self.interrupted = NO;
    self.inBackground = NO;
    self.stalledSince = 0;
    self.lastPosition = -1;
    __weak TBMiniPlayer *weakSelf = self;
    session.onInfo = nil;
    session.onSource = ^(TBPlaybackSource *source, NSError *error) {
        [weakSelf installSource:source error:error];
    };
    self.expanding = NO;
    self.expansionDragging = NO;
    self.hasDraggedFrame = NO;
    self.closing = self.closeDragging = NO;
    [self buildIfNeeded];
    self.titleLabel.text = session.video.title ?: @"";
    self.window.hidden = NO;
    self.bar.alpha = 1;
    self.bar.transform = CGAffineTransformIdentity;
    self.bar.clipsToBounds = YES;
    self.titleLabel.alpha = self.playButton.alpha = self.closeButton.alpha = 1;
    TBModernStatusBarChanged(self.window.rootViewController);
    if (self.window.isKeyWindow) [[UIApplication sharedApplication].delegate.window makeKeyWindow];
    [self layoutForOrientation];
    if (!session.videoSurface) {
        session.videoSurface = [[TBMiniVideoView alloc] initWithFrame:self.videoHost.bounds];
        [self videoLayer].videoGravity = AVLayerVideoGravityResizeAspect;
    }
    [self.videoHost addSubview:session.videoSurface];
    session.videoSurface.frame = self.videoHost.bounds;
    if ([self videoLayer].player != session.player) [self videoLayer].player = session.player;
    [self updatePlayPauseIcon];
    [self startTimer];
    [self observe];
    _active = YES;
    TBUpdateNowPlaying(session.video, self);
    [self resumeSessionIfNeeded:session];
    if (session.ended && session.playQueue) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (self.session == session && session.ended) [self advanceMiniQueue]; });
    }
}

- (void)finishExpansionOfSession:(TBPlaybackSession *)session
{
    if (session != self.session) return;
    [self.spinner stopAnimating];
    [self stopTimer];
    [self unobserve];
    // The watch screen has already moved this same view to its own hierarchy.
    self.window.hidden = YES;
    self.session = nil;
    self.expanding = NO;
    self.expansionDragging = NO;
    self.hasDraggedFrame = NO;
    self.closing = self.closeDragging = NO;
    self.bar.alpha = 1;
    self.bar.transform = CGAffineTransformIdentity;
    self.bar.clipsToBounds = YES;
    self.titleLabel.alpha = self.playButton.alpha = self.closeButton.alpha = 1;
    _active = NO;
}

- (void)resumeSessionIfNeeded:(TBPlaybackSession *)session
{
    if (!self.shortsToken && !self.interrupted && (!self.inBackground || [TBSettings backgroundAudio]) &&
        session == self.session && session.wantsToPlay && !session.ended && !session.loopingSeek && !session.sourceTask &&
        session.player.currentItem && session.pendingSeek < 0 && session.player.rate < 0.01f && [session canResumeRestart]) [session play];
}

- (void)suspendForShorts:(id)token
{
    if (self.shortsToken == token) return;
    self.shortsToken = token;
    if (!self.session) return;
    self.resumeQueueAfterShorts = self.queueAdvancing || (self.session.ended && self.session.playQueue != nil);
    [self cancelMiniQueueAdvance];
    [self savePosition];
    [self.session.player pause];
    [self stopTimer];
    self.window.hidden = YES;
    [self.spinner stopAnimating];
    TBClearNowPlaying(self);
}

- (void)resumeAfterShorts:(id)token
{
    if (self.shortsToken != token) return;
    self.shortsToken = nil;
    BOOL advance = self.resumeQueueAfterShorts;
    self.resumeQueueAfterShorts = NO;
    if (!self.session || self.closing) return;
    self.window.hidden = NO;
    TBModernStatusBarChanged(self.window.rootViewController);
    [self layoutForOrientation];
    TBPlaybackSession *session = self.session;
    if ([self videoLayer].player != session.player) [self videoLayer].player = session.player;
    [self recoverIfNeeded];
    [self startTimer];
    [self updatePlayPauseIcon];
    TBUpdateNowPlaying(session.video, self);
    [self resumeSessionIfNeeded:session];
    if (advance) [self advanceMiniQueue];
}

- (void)dismiss
{
    self.resumeQueueAfterShorts = NO;
    [self cancelMiniQueueAdvance];
    if (self.session) {
        [self.session cancelRequests];
        [self savePosition];
        [self.session.player pause];
        TBClearNowPlaying(self);
    }
    [self.spinner stopAnimating];
    [self stopTimer];
    [self unobserve];
    [self videoLayer].player = nil;
    [self.session.videoSurface removeFromSuperview];
    self.window.hidden = YES;
    self.session = nil;
    self.expanding = NO;
    self.expansionDragging = NO;
    self.hasDraggedFrame = NO;
    self.closing = self.closeDragging = NO;
    self.bar.alpha = 1;
    [self.bar.layer removeAllAnimations];
    self.bar.transform = CGAffineTransformIdentity;
    self.bar.clipsToBounds = YES;
    self.titleLabel.alpha = self.playButton.alpha = self.closeButton.alpha = 1;
    _active = NO;
}

#pragma mark - Controls

- (void)restartPlayback
{
    TBPlaybackSession *session = self.session;
    self.lastPosition = -1;
    self.stalledSince = 0;
    __weak TBMiniPlayer *weakSelf = self;
    [session restartWithCompletion:^(BOOL finished) {
        TBMiniPlayer *mini = weakSelf;
        if (!mini || mini.session != session) return;
        if (finished) [mini resumeSessionIfNeeded:session];
        else [mini recoverRestart];
        [mini updatePlayPauseIcon];
    }];
    [self updatePlayPauseIcon];
}

- (void)recoverRestart
{
    TBPlaybackSession *session = self.session;
    BOOL failed = session.rebuiltForRestart;
    [session resetRestart];
    if (failed) {
        [self installSource:nil error:TBMakeError(TBErrorNetwork, L(@"Playback failed."))];
        return;
    }
    session.rebuiltForRestart = YES;
    session.restartStarted = [NSDate timeIntervalSinceReferenceDate];
    session.pendingSeek = -1;
    [self installSource:session.source error:nil];
}

- (void)playPauseTapped
{
    AVPlayer *p = self.session.player;
    if (!self.session || self.expanding || self.expansionDragging || self.closing || self.closeDragging) return;
    [self cancelMiniQueueAdvance];
    self.stalledSince = 0;
    if (self.session.wantsToPlay) { self.session.wantsToPlay = NO; [p pause]; }
    else {
        if (self.session.loadError) {
            self.session.recoveryAttempts = 0;
            self.session.wantsToPlay = YES;
            [self.session resolveSourceExcluding:nil];
            [self updatePlayPauseIcon];
            return;
        }
        if (self.session.ended) {
            if (p.currentItem.status == AVPlayerItemStatusFailed || [TBMediaProxy shared].generation != self.session.proxyGeneration) {
                [self expandTapped];
                return;
            }
            self.session.wantsToPlay = YES;
            [self restartPlayback];
            return;
        }
        self.session.wantsToPlay = YES;
        [self recoverIfNeeded];
        [self resumeSessionIfNeeded:self.session];
    }
    [self updatePlayPauseIcon];
}

- (void)closeTapped
{
    if (!self.session || self.expanding || self.expansionDragging || self.closing) return;
    TBPlaybackSession *session = self.session;
    self.closeDragging = NO;
    self.closing = YES;
    [self cancelMiniQueueAdvance];
    [session cancelRequests];
    [self savePosition];
    session.wantsToPlay = NO;
    [session.player pause];
    CGFloat distance = self.container.bounds.size.height - CGRectGetMinY(self.bar.frame) + 4;
    // The frame may already be translated by a drag. Complete the slide in container coordinates.
    CGFloat offset = self.bar.transform.ty;
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.bar.transform = CGAffineTransformMakeTranslation(0, offset + MAX(0, distance));
        self.bar.alpha = 0;
    } completion:^(BOOL finished) {
        if (self.session == session && self.closing) [self dismiss];
    }];
}

- (void)cancelCloseDrag
{
    TBPlaybackSession *session = self.session;
    self.closeDragging = NO;
    self.closing = YES;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.bar.transform = CGAffineTransformIdentity;
        self.bar.alpha = 1;
    } completion:^(BOOL finished) {
        if (self.session == session) {
            self.closing = NO;
            [self layoutForOrientation];
        }
    }];
}

- (void)expandTapped
{
    if (!self.session || self.session.restartStarted || self.expanding || self.expansionDragging || self.closing || self.closeDragging || !self.onExpand) return;
    TBPlaybackSession *s = self.session;
    s.advanceWhenAdopted = self.queueAdvancing || (s.ended && s.playQueue && ([s.playQueue nextVideo] || s.playQueue.continuation.length));
    [self cancelMiniQueueAdvance];
    double position = s.player.currentItem ? CMTimeGetSeconds(s.player.currentTime) : s.position;
    if (isfinite(position) && s.pendingSeek < 0 && s.player.currentItem.status != AVPlayerItemStatusFailed) s.position = position;
    [self savePosition];
    self.expanding = YES;
    [self prepareExpansion];
    if (!self.onExpand(s)) { [self cancelExpansion]; return; }
    // If UIKit declined the presentation during another transition, let the user tap again.
    __weak TBMiniPlayer *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        TBMiniPlayer *mini = weakSelf;
        if (mini.session == s && mini.expanding) [mini cancelExpansion];
    });
}

- (void)prepareExpansion
{
    UIView *surface = self.session.videoSurface;
    if (!surface || surface.superview == self.container) return;
    if (!self.hasDraggedFrame && CGAffineTransformIsIdentity(self.bar.transform))
        self.expansionStartFrame = [self.videoHost convertRect:self.videoHost.bounds toView:self.container];
    // A drag moves both the bar and the surface. Preserve the last interpolated
    // rectangle in container coordinates, independent of a pending bar layout.
    CGRect currentFrame = self.hasDraggedFrame ? self.draggedFrame : [surface convertRect:surface.bounds toView:self.container];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self.container addSubview:surface];
    surface.frame = currentFrame;
    [CATransaction commit];
}

- (void)cancelExpansion
{
    TBPlaybackSession *session = self.session;
    if (!session) return;
    self.expanding = YES;
    self.expansionDragging = NO;
    self.hasDraggedFrame = NO;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        session.videoSurface.frame = session.videoSurface.superview == self.container ? self.expansionStartFrame : self.videoHost.bounds;
        self.bar.alpha = 1;
        self.bar.transform = CGAffineTransformIdentity;
        self.titleLabel.alpha = self.playButton.alpha = self.closeButton.alpha = 1;
    } completion:^(BOOL finished) {
        if (self.session != session) return;
        [self.videoHost addSubview:session.videoSurface];
        session.videoSurface.frame = self.videoHost.bounds;
        self.bar.clipsToBounds = YES;
        self.expanding = NO;
        [self layoutForOrientation];
        if (session.ended && session.playQueue) { session.advanceWhenAdopted = NO; [self advanceMiniQueue]; }
    }];
}

- (void)animateExpansionOfSession:(TBPlaybackSession *)session toView:(UIView *)view animations:(dispatch_block_t)animations completion:(dispatch_block_t)completion
{
    if (self.session != session || !view.window) { if (animations) animations(); if (completion) completion(); return; }
    [self prepareExpansion];
    [view.superview layoutIfNeeded];
    CGRect target = [view convertRect:view.bounds toView:view.window];
    target = [view.window convertRect:target toWindow:self.window];
    target = [self.container convertRect:target fromView:self.window];
    [UIView animateWithDuration:0.26 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        session.videoSurface.frame = target;
        self.bar.transform = CGAffineTransformMakeTranslation(0, self.container.bounds.size.height - self.expansionStartFrame.origin.y);
        self.bar.alpha = 0;
        if (animations) animations();
    } completion:^(BOOL finished) { if (completion) completion(); }];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch
{
    if (self.expanding || self.closing || !self.session || self.session.restartStarted) return NO;
    for (UIView *v = touch.view; v && v != self.bar; v = v.superview) if ([v isKindOfClass:[UIControl class]]) return NO;
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture
{
    CGPoint velocity = [(UIPanGestureRecognizer *)gesture velocityInView:self.container];
    return fabs(velocity.y) > fabs(velocity.x);
}

- (void)expandDragged:(UIPanGestureRecognizer *)gesture
{
    if (!self.session || self.expanding || self.closing) return;
    if (gesture.state == UIGestureRecognizerStateBegan && [gesture velocityInView:self.container].y > 0) self.closeDragging = YES;
    if (self.closeDragging) {
        CGFloat down = MAX(0, [gesture translationInView:self.container].y);
        if (gesture.state == UIGestureRecognizerStateChanged) {
            self.bar.transform = CGAffineTransformMakeTranslation(0, down);
        } else if (gesture.state == UIGestureRecognizerStateEnded) {
            CGFloat velocity = [gesture velocityInView:self.container].y;
            if (down >= 36 || (down >= 12 && velocity > 500)) [self closeTapped];
            else [self cancelCloseDrag];
        } else if (gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed) [self cancelCloseDrag];
        return;
    }
    CGFloat distance = MAX(0, -[gesture translationInView:self.container].y);
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.expansionDragging = YES;
        self.hasDraggedFrame = NO;
        self.expansionStartFrame = [self.videoHost convertRect:self.videoHost.bounds toView:self.container];
        self.bar.clipsToBounds = NO;
    } else if (gesture.state == UIGestureRecognizerStateChanged && self.expansionDragging) {
        CGRect from = self.expansionStartFrame, bounds = self.container.bounds;
        CGFloat progress = MIN(1, distance / MAX(100, bounds.size.height * 0.45));
        CGFloat top = TBModernTopInset(self.container, 20);
        CGRect to = TBWatchVideoFrame(bounds, top, [TBSettings cinemaMode]);
        CGRect frame = CGRectMake(from.origin.x + (to.origin.x - from.origin.x) * progress,
            from.origin.y + (to.origin.y - from.origin.y) * progress,
            from.size.width + (to.size.width - from.size.width) * progress,
            from.size.height + (to.size.height - from.size.height) * progress);
        self.bar.transform = CGAffineTransformMakeTranslation(0, progress * (bounds.size.height - from.origin.y));
        // Keep the touch target attached until release. The bar has already moved.
        self.draggedFrame = frame;
        self.hasDraggedFrame = YES;
        self.session.videoSurface.frame = [self.videoHost convertRect:frame fromView:self.container];
        self.titleLabel.alpha = self.playButton.alpha = self.closeButton.alpha = 1 - progress;
    } else if (gesture.state == UIGestureRecognizerStateEnded && self.expansionDragging) {
        self.expansionDragging = NO;
        CGFloat velocity = -[gesture velocityInView:self.container].y;
        if (distance > MIN(100, self.container.bounds.size.height * 0.2) || (distance > 25 && velocity > 650)) [self expandTapped];
        else [self cancelExpansion];
    } else if (gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed) {
        if (self.expansionDragging) [self cancelExpansion];
    }
}

- (void)updateProgress
{
    AVPlayerItem *item = self.session.player.currentItem;
    double duration = item ? CMTimeGetSeconds(item.duration) : 0;
    if (!isfinite(duration) || duration <= 0) duration = self.session.video.lengthSeconds;
    BOOL visible = item && !self.session.source.isLive && isfinite(duration) && duration > 0;
    self.progressBar.hidden = !visible;
    if (!visible) return;
    double position = CMTimeGetSeconds(self.session.player.currentTime);
    double fraction = isfinite(position) ? MAX(0, MIN(1, position / duration)) : 0;
    if (self.session.ended) fraction = 1;
    else if (self.session.restartStarted || self.session.pendingSeek == 0) fraction = 0;
    CGRect bounds = self.bar.bounds;
    self.progressBar.frame = CGRectMake(0, bounds.size.height - 2, floor(bounds.size.width * fraction), 2);
    if (self.bar.subviews.lastObject != self.progressBar) [self.bar bringSubviewToFront:self.progressBar];
}

- (void)updatePlayPauseIcon
{
    [self updateProgress];
    BOOL playing = self.session.wantsToPlay;
    AVPlayerItem *item = self.session.player.currentItem;
    BOOL stalled = self.stalledSince > 0 && [NSDate timeIntervalSinceReferenceDate] - self.stalledSince > 1.0;
    BOOL loading = self.queueAdvancing || (playing && !self.session.ended && !self.session.loadError &&
        (self.session.sourceTask || !item || item.status == AVPlayerItemStatusUnknown ||
         self.session.loopingSeek || (stalled && (item.playbackBufferEmpty || self.session.player.rate == 0))));
    if (loading && !self.shortsToken) [self.spinner startAnimating];
    else [self.spinner stopAnimating];
    TBTheme *theme = [TBTheme shared];
    BOOL replay = self.session.ended;
    [self.playButton setImage:replay ? [theme replayIcon] : (playing ? [theme pauseIcon] : [theme playIcon]) forState:UIControlStateNormal];
    self.playButton.accessibilityLabel = replay ? L(@"Replay") : (playing ? L(@"Pause") : L(@"Play"));
}

#pragma mark - Timer

- (void)startTimer
{
    [self stopTimer];
    self.ticks = 0;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick) userInfo:nil repeats:YES];
}

- (void)stopTimer { [self.timer invalidate]; self.timer = nil; }

- (void)tick
{
    if (self.shortsToken || self.interrupted || (self.inBackground && ![TBSettings backgroundAudio])) return;
    TBPlaybackSession *session = self.session;
    AVPlayer *player = session.player;
    AVPlayerItem *item = player.currentItem;
    if (!session || session.sourceTask || session.loadError || !item) { [self updatePlayPauseIcon]; return; }
    if (session.restartStarted) {
        if (item.status == AVPlayerItemStatusFailed || [session restartTimedOutAt:[NSDate timeIntervalSinceReferenceDate]]) {
            [self recoverRestart];
            return;
        }
        if (session.restartStarted) {
            [self resumeSessionIfNeeded:session];
            [self updatePlayPauseIcon];
            return;
        }
    }
    if (session.wantsToPlay && item.status == AVPlayerItemStatusFailed) {
        [self refreshSource];
        return;
    }
    if (item.status == AVPlayerItemStatusReadyToPlay && session.pendingSeek >= 0) {
        [[TBMediaProxy shared] resetBufferEstimate];
        [player seekToTime:CMTimeMakeWithSeconds(session.pendingSeek, 600)];
        session.pendingSeek = -1;
    }
    if (!session.restartStarted && session.wantsToPlay && !session.ended && !session.loopingSeek && session.pendingSeek < 0 &&
        item.status == AVPlayerItemStatusReadyToPlay && player.rate < 0.01f) {
        double duration = CMTimeGetSeconds(item.duration);
        double position = CMTimeGetSeconds(player.currentTime);
        if (isfinite(duration) && duration > 0 && isfinite(position) && position > 0 && position >= duration - 0.1) {
            [self itemEnded:[NSNotification notificationWithName:AVPlayerItemDidPlayToEndTimeNotification object:item]];
            return;
        }
    }
    float rate = session.playbackRate > 0.01f ? session.playbackRate : 1.0f;
    BOOL rateSupported = TBModernIOS() || session.speedMP4 || !session.source.hasHLS || rate <= 1.0f ||
        session.verifiedLegacyRate >= rate - 0.01f;
    BOOL needsResume = player.rate < 0.01f || (rateSupported && fabsf(player.rate - rate) > 0.01f);
    double position = CMTimeGetSeconds(player.currentTime);
    if (session.wantsToPlay && !session.ended && !session.loopingSeek && isfinite(position)) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (fabs(position - self.lastPosition) > 0.01 || !self.stalledSince) {
            self.lastPosition = position;
            self.stalledSince = now;
            if (position > 0 && !session.source.isLive) session.position = position;
        } else if (now - self.stalledSince > 20) {
            [self refreshSource];
            return;
        }
    }
    if (session.wantsToPlay && !session.loopingSeek && needsResume && item.status == AVPlayerItemStatusReadyToPlay &&
        (item.playbackLikelyToKeepUp || !item.playbackBufferEmpty) &&
        ([UIApplication sharedApplication].applicationState == UIApplicationStateActive || [TBSettings backgroundAudio])) {
        [session play];
    }
    [self updatePlayPauseIcon];
    self.ticks++;
    if (self.ticks % 30 == 0) [self savePosition];   // ~15 s
}

- (void)cancelMiniQueueAdvance
{
    self.queueGeneration++;
    if (self.queueAdvancing) [self.session.playQueue cancelLoad];
    self.queueAdvancing = NO;
    self.titleLabel.text = self.session.loadError ? L(@"Try Again") : (self.session.video.title ?: @"");
}

- (void)advanceMiniQueue
{
    TBPlaybackSession *session = self.session;
    TBWatchQueue *queue = session.playQueue;
    if (self.shortsToken || !session.ended || !queue || self.queueAdvancing || self.closing || self.expanding || self.expansionDragging || self.closeDragging) return;
    if (![queue nextVideo] && !queue.continuation.length) return;
    self.queueAdvancing = YES;
    NSUInteger generation = ++self.queueGeneration;
    if (![queue nextVideo]) {
        __weak TBMiniPlayer *weakSelf = self;
        [queue loadMore:^(NSError *error) {
            TBMiniPlayer *s = weakSelf;
            if (!s || s.session != session || s.queueGeneration != generation) return;
            s.queueAdvancing = NO;
            if (!error) [s advanceMiniQueue];
            else TBPlaybackLog(@"Mini-player queue continuation failed: %@", error.localizedDescription);
        }];
        return;
    }
    TBVideo *next = [queue nextVideo];
    self.queueAdvancing = NO;
    queue.index++;
    [session resetRestart];
    session.video = next;
    session.watchInfo = nil;
    session.relatedVisible = 0;
    [session.infoTask cancel];
    session.infoTask = nil;
    session.captionTrack = nil;
    session.captionCues = nil;
    session.captionsInfoFetched = NO;
    session.source = nil;
    session.currentVariant = nil;
    session.ended = NO;
    session.wantsToPlay = YES;
    session.loopVideo = NO;
    session.statsVisible = NO;
    session.statsPosition = CGPointZero;
    session.manualMP4 = NO;
    session.speedMP4 = NO;
    session.position = 0;
    session.pendingSeek = next.isLive ? -1 : 0;
    session.recording = NO;
    session.recoveryAttempts = 0;
    self.titleLabel.text = next.title ?: @"";
    [self replaceItem:nil];
    TBUpdateNowPlaying(next, self);
    [session fetchWatchInfo];
    [session resolveSourceExcluding:nil];
    [self updatePlayPauseIcon];
}

- (void)replaceItem:(AVPlayerItem *)item
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    AVPlayerItem *old = self.session.player.currentItem;
    if (old) [nc removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:old];
    if (!self.session.player) {
        self.session.player = [[AVPlayer alloc] init];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
        if ([self.session.player respondsToSelector:@selector(setAllowsExternalPlayback:)]) self.session.player.allowsExternalPlayback = NO;
        else self.session.player.allowsAirPlayVideo = NO;
#pragma clang diagnostic pop
    }
    [self.session.player replaceCurrentItemWithPlayerItem:item];
    if (item) [nc addObserver:self selector:@selector(itemEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:item];
    if (!self.inBackground && !self.shortsToken) [self videoLayer].player = self.session.player;
    self.stalledSince = 0;
    self.lastPosition = -1;
}

- (void)installSource:(TBPlaybackSource *)source error:(NSError *)error
{
    TBPlaybackSession *session = self.session;
    if (!session || self.closing) return;
    TBVariant *variant = nil;
    float rate = session.chosenRate > 0 ? session.chosenRate : 1.0f;
    BOOL progressive = !source.audioChoice && (session.manualMP4 ||
        (!TBModernIOS() && !source.isLive && source.hasHLS && source.progressiveURL.length && rate > 1.0f));
    NSURL *url = source ? [TBPlayback playerURLForSource:source quality:session.quality progressive:progressive chosen:&variant title:NULL] : nil;
    if (!url) {
        [session resetRestart];
        [session.player pause];
        session.loadError = error ?: TBMakeError(TBErrorNetwork, L(@"The video could not be played."));
        session.wantsToPlay = NO;
        self.titleLabel.text = L(@"Try Again");
        [self updatePlayPauseIcon];
        return;
    }
    BOOL initialLoad = !session.source;
    session.source = source;
    session.currentVariant = variant;
    session.proxyGeneration = [TBMediaProxy shared].generation;
    session.speedMP4 = progressive;
    session.speedLookupFailed = NO;
    if (!session.rebuiltForRestart) {
        session.verifiedLegacyRate = 0;
        session.rejectedLegacyRate = 0;
        session.playbackRate = source.isLive || (!TBModernIOS() && rate > 1.0f) ? 1.0f : rate;
    }
    session.video.isLive = source.isLive;
    if (source.isLive) session.pendingSeek = -1;
    else if (initialLoad && session.pendingSeek < 0) {
        NSTimeInterval resume = [TBSettings resumePositionForVideo:session.video.videoId];
        if (resume <= 0) resume = session.video.position;
        if (resume <= 0) resume = source.info.resumePosition;
        if (resume > 10 && (source.info.lengthSeconds <= 0 || resume < source.info.lengthSeconds - 20)) session.pendingSeek = resume;
    }
    if (source.info.title.length) session.video.title = source.info.title;
    if (source.info.author.length) session.video.channelName = source.info.author;
    if (source.info.lengthSeconds > 0) session.video.lengthSeconds = source.info.lengthSeconds;
    self.titleLabel.text = session.video.title ?: @"";
    [self replaceItem:[AVPlayerItem playerItemWithURL:url]];
    if (initialLoad) [[TBLibrary shared] addToHistory:session.video];
    if (source.info) [TBInnertube reportPlayback:source.info];
    if (!self.shortsToken) TBUpdateNowPlaying(session.video, self);
    [self updatePlayPauseIcon];
    [self resumeSessionIfNeeded:session];
}

- (void)refreshSource
{
    TBPlaybackSession *session = self.session;
    if (!session || session.sourceTask || self.shortsToken || self.closing || self.interrupted) return;
    [self savePosition];
    if (session.recoveryAttempts++ >= 2) {
        [self installSource:nil error:TBMakeError(TBErrorNetwork, L(@"Playback failed."))];
        return;
    }
    TBPlaybackLog(@"Mini-player: refreshing source, attempt %lu: %@", (unsigned long)session.recoveryAttempts,
        TBPlaybackContext(session.player.currentItem, session.source, session.position));
    if (session.pendingSeek < 0) session.pendingSeek = session.source.isLive ? -1 : session.position;
    session.recording = session.source.info.liveBroadcastEnded;
    [self replaceItem:nil];
    [session resolveSourceExcluding:nil];
    [self updatePlayPauseIcon];
}

- (void)recoverIfNeeded
{
    TBPlaybackSession *session = self.session;
    if (!session.wantsToPlay || session.ended || session.loopingSeek || session.sourceTask || session.loadError || self.shortsToken) return;
    TBMediaProxy *proxy = [TBMediaProxy shared];
    [proxy ensureRunning];
    if (session.player.currentItem.status == AVPlayerItemStatusFailed || !session.player.currentItem) {
        [self refreshSource];
    } else if (proxy.generation != session.proxyGeneration) {
        [self savePosition];
        if (session.pendingSeek < 0) session.pendingSeek = session.source.isLive ? -1 : session.position;
        [self installSource:session.source error:nil];
    }
}

- (void)savePosition
{
    AVPlayer *p = self.session.player;
    NSString *videoId = self.session.video.videoId;
    if (!p || !videoId.length || self.session.restartStarted || self.session.source.isLive || self.session.ended || self.session.pendingSeek >= 0) return;
    double pos = CMTimeGetSeconds(p.currentTime);
    if (pos > 0 && isfinite(pos)) {
        self.session.position = pos;
        [TBSettings setResumePosition:pos forVideo:videoId];
        [[TBLibrary shared] updatePosition:pos forVideo:videoId];
        if (self.session.source.info) {
            [TBInnertube reportWatchtime:self.session.source.info position:pos isPaused:!self.session.wantsToPlay isFinished:NO];
        }
    }
}

#pragma mark - Notifications

- (void)observe
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (self.session.player.currentItem)
        [nc addObserver:self selector:@selector(itemEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:self.session.player.currentItem];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    if (&AVAudioSessionInterruptionNotification != NULL)
        [nc addObserver:self selector:@selector(interruption:) name:AVAudioSessionInterruptionNotification object:nil];
#pragma clang diagnostic pop
    [nc addObserver:self selector:@selector(willResignActive) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(didBecomeActive) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(didBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(willForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
    [nc addObserver:self selector:@selector(orientationChanged) name:UIApplicationDidChangeStatusBarOrientationNotification object:nil];
}

- (void)unobserve { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)orientationChanged
{
    if (self.expansionDragging) [self cancelExpansion];
    else if (self.closeDragging) [self cancelCloseDrag];
    else if (!self.expanding && !self.closing) [self layoutForOrientation];
}

- (void)itemEnded:(NSNotification *)note
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self itemEnded:note]; });
        return;
    }
    if (self.shortsToken || note.object != self.session.player.currentItem || self.session.ended || self.session.loopingSeek || self.session.loadError) return;
    if (self.session.source.isLive) {
        self.session.recording = YES;
        self.session.watchInfo = nil;
        [self.session fetchWatchInfo];
        self.session.pendingSeek = 0;
        self.session.position = 0;
        [self replaceItem:nil];
        [self.session resolveSourceExcluding:nil];
        [self updatePlayPauseIcon];
        return;
    }
    if (self.session.restartStarted) return;
    double duration = CMTimeGetSeconds(self.session.player.currentItem.duration);
    double position = CMTimeGetSeconds(self.session.player.currentTime);
    if (isfinite(duration) && isfinite(position) && position < duration - 1 && self.session.player.rate > 0) return;
    if (self.session.loopVideo) {
        [self restartPlayback];
        return;
    }
    NSString *videoId = self.session.video.videoId;
    if (videoId.length) {
        [TBSettings setResumePosition:0 forVideo:videoId];
        [[TBLibrary shared] updatePosition:0 forVideo:videoId];
        if (self.session.source.info) {
            NSTimeInterval dur = self.session.source.info.lengthSeconds > 0 ? self.session.source.info.lengthSeconds : CMTimeGetSeconds(self.session.player.currentTime);
            [TBInnertube reportWatchtime:self.session.source.info position:dur isPaused:YES isFinished:YES];
        }
    }
    self.session.ended = YES;
    self.session.wantsToPlay = NO;
    self.session.position = 0;
    self.session.pendingSeek = -1;
    [self.session.player pause];
    [self updatePlayPauseIcon];
    if (self.session.playQueue) [self advanceMiniQueue];
}

- (void)interruption:(NSNotification *)note
{
    TBMain(^{
        if (!self.session || self.shortsToken) return;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
        self.interrupted = [note.userInfo[AVAudioSessionInterruptionTypeKey] integerValue] == AVAudioSessionInterruptionTypeBegan;
#pragma clang diagnostic pop
        if (self.interrupted) {
            [self savePosition];
            [self.session.player pause];
        } else if (self.session.wantsToPlay && (!self.inBackground || [TBSettings backgroundAudio])) {
            [[AVAudioSession sharedInstance] setActive:YES error:NULL];
            [self recoverIfNeeded];
            [self resumeSessionIfNeeded:self.session];
        }
    });
}

- (void)willResignActive
{
    if (!self.shortsToken && self.session.wantsToPlay && [TBSettings backgroundAudio]) {
        [self videoLayer].player = nil;
        [self resumeSessionIfNeeded:self.session];
    }
}

- (void)didBecomeActive
{
    if (!self.session || self.shortsToken || self.inBackground) return;
    [self videoLayer].player = self.session.player;
    [self resumeSessionIfNeeded:self.session];
}

- (void)didBackground
{
    self.inBackground = YES;
    if (!self.session || self.shortsToken) return;
    [self savePosition];
    if (self.session.wantsToPlay && [TBSettings backgroundAudio]) {
        [self videoLayer].player = nil;
        [self resumeSessionIfNeeded:self.session];
        TBPlaybackSession *session = self.session;
        __weak TBMiniPlayer *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf resumeSessionIfNeeded:session];
        });
    } else [self.session.player pause];
}

- (void)willForeground
{
    self.inBackground = NO;
    if (!self.session || self.shortsToken) return;
    self.interrupted = NO;
    self.stalledSince = 0;
    if (self.session.wantsToPlay) [[AVAudioSession sharedInstance] setActive:YES error:NULL];
    [self recoverIfNeeded];
    [self videoLayer].player = self.session.player;
    [self resumeSessionIfNeeded:self.session];
    [self updatePlayPauseIcon];
}

@end
