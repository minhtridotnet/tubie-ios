#import "TBWatchQueue.h"
#import "TBPlaybackLog.h"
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
#import <MediaPlayer/MediaPlayer.h>

@implementation TBPlaybackSession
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
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) TBPlaybackSession *session;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) TBHTTPTask *queuePlaybackTask;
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

- (void)layoutBar
{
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
    if (self.session.videoSurface.superview == self.videoHost) self.session.videoSurface.frame = self.videoHost.bounds;
    CGFloat rightX = W;
    self.closeButton.frame = CGRectMake(rightX - 46, (barH - 44) / 2, 44, 44); rightX -= 46;
    self.playButton.frame = CGRectMake(rightX - 46, (barH - 44) / 2, 44, 44); rightX -= 46;
    self.titleLabel.frame = CGRectMake(videoW + 10, 0, MAX(0, rightX - videoW - 18), barH);
}

#pragma mark - Show / detach / dismiss

- (void)showSession:(TBPlaybackSession *)session
{
    if (!session.player) return;
    if (_active) [self dismiss];
    self.session = session;
    self.expanding = NO;
    self.expansionDragging = NO;
    self.closing = self.closeDragging = NO;
    [self buildIfNeeded];
    self.titleLabel.text = session.video.title ?: @"";
    self.window.hidden = NO;
    self.bar.alpha = 1;
    self.bar.transform = CGAffineTransformIdentity;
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
    if (session.wantsToPlay && session.player.rate < 0.01) [session play];
    if (session.ended && session.playQueue) {
        dispatch_async(dispatch_get_main_queue(), ^{ if (self.session == session && session.ended) [self advanceMiniQueue]; });
    }
}

- (void)finishExpansionOfSession:(TBPlaybackSession *)session
{
    if (session != self.session) return;
    [self stopTimer];
    [self unobserve];
    // The watch screen has already moved this same view to its own hierarchy.
    self.window.hidden = YES;
    self.session = nil;
    self.expanding = NO;
    self.expansionDragging = NO;
    self.closing = self.closeDragging = NO;
    self.bar.alpha = 1;
    self.bar.transform = CGAffineTransformIdentity;
    self.bar.clipsToBounds = YES;
    self.titleLabel.alpha = self.playButton.alpha = self.closeButton.alpha = 1;
    _active = NO;
}

- (void)resumeSessionIfNeeded:(TBPlaybackSession *)session
{
    if (!self.shortsToken && session == self.session && session.wantsToPlay && session.player.rate < 0.01f) [session play];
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
    if (session.wantsToPlay && !session.ended) {
        TBMediaProxy *proxy = [TBMediaProxy shared];
        [proxy ensureRunning];
        if (session.proxyGeneration != proxy.generation || session.player.currentItem.status == AVPlayerItemStatusFailed) {
            TBVariant *variant = nil;
            NSURL *url = [TBPlayback playerURLForSource:session.source quality:session.quality progressive:session.speedMP4 || session.manualMP4 chosen:&variant title:NULL];
            if (url) {
                NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
                [nc removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:session.player.currentItem];
                AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
                [session.player replaceCurrentItemWithPlayerItem:item];
                [nc addObserver:self selector:@selector(itemEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:item];
                session.currentVariant = variant;
                session.proxyGeneration = proxy.generation;
                if (session.pendingSeek < 0) session.pendingSeek = MAX(0, session.position);
            }
        }
    }
    [self startTimer];
    [self updatePlayPauseIcon];
    TBUpdateNowPlaying(session.video, self);
    if (session.pendingSeek < 0 && ([UIApplication sharedApplication].applicationState == UIApplicationStateActive || [TBSettings backgroundAudio])) [self resumeSessionIfNeeded:session];
    if (advance) [self advanceMiniQueue];
}

- (void)dismiss
{
    self.resumeQueueAfterShorts = NO;
    [self cancelMiniQueueAdvance];
    if (self.session) {
        [self savePosition];
        [self.session.player pause];
        TBClearNowPlaying(self);
    }
    [self stopTimer];
    [self unobserve];
    [self videoLayer].player = nil;
    [self.session.videoSurface removeFromSuperview];
    self.window.hidden = YES;
    self.session = nil;
    self.expanding = NO;
    self.expansionDragging = NO;
    self.closing = self.closeDragging = NO;
    self.bar.alpha = 1;
    [self.bar.layer removeAllAnimations];
    self.bar.transform = CGAffineTransformIdentity;
    self.bar.clipsToBounds = YES;
    self.titleLabel.alpha = self.playButton.alpha = self.closeButton.alpha = 1;
    _active = NO;
}

#pragma mark - Controls

- (void)playPauseTapped
{
    AVPlayer *p = self.session.player;
    if (!p || self.expanding || self.expansionDragging || self.closing || self.closeDragging) return;
    [self cancelMiniQueueAdvance];
    if (self.session.wantsToPlay) { self.session.wantsToPlay = NO; [p pause]; }
    else {
        if (self.session.ended) {
            if (p.currentItem.status == AVPlayerItemStatusFailed || [TBMediaProxy shared].generation != self.session.proxyGeneration) {
                [self expandTapped];
                return;
            }
            self.session.ended = NO;
            self.session.position = 0;
            self.session.pendingSeek = -1;
            [p seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        }
        self.session.wantsToPlay = YES;
        [self.session play];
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
    if (!self.session || self.expanding || self.expansionDragging || self.closing || self.closeDragging || !self.onExpand) return;
    TBPlaybackSession *s = self.session;
    s.advanceWhenAdopted = self.queueAdvancing || (s.ended && s.playQueue && ([s.playQueue nextVideo] || s.playQueue.continuation.length));
    [self cancelMiniQueueAdvance];
    double position = CMTimeGetSeconds(s.player.currentTime);
    if (isfinite(position) && s.pendingSeek < 0 && s.player.currentItem.status != AVPlayerItemStatusFailed) s.position = position;
    [self savePosition];
    [self prepareExpansion];
    self.expanding = YES;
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
    self.expansionStartFrame = [self.videoHost convertRect:self.videoHost.bounds toView:self.container];
    CGRect currentFrame = [surface convertRect:surface.bounds toView:self.container];
    [self.container addSubview:surface];
    surface.frame = currentFrame;
}

- (void)cancelExpansion
{
    TBPlaybackSession *session = self.session;
    if (!session) return;
    self.expansionDragging = NO;
    self.expanding = YES;
    [UIView animateWithDuration:0.2 animations:^{
        session.videoSurface.frame = session.videoSurface.superview == self.container ? self.expansionStartFrame : self.videoHost.bounds;
        self.bar.alpha = 1;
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
    CGRect target = [view convertRect:view.bounds toView:view.window];
    target = [view.window convertRect:target toWindow:self.window];
    target = [self.container convertRect:target fromView:self.window];
    [UIView animateWithDuration:0.26 animations:^{
        session.videoSurface.frame = target;
        self.bar.alpha = 0;
        if (animations) animations();
    } completion:^(BOOL finished) { if (completion) completion(); }];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch
{
    if (self.expanding || self.closing || !self.session) return NO;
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
        // Keep the touched surface in the bar's hierarchy until the pan ends.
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

- (void)updatePlayPauseIcon
{
    BOOL playing = self.session.wantsToPlay;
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
    if (self.shortsToken) return;
    TBPlaybackSession *session = self.session;
    AVPlayer *player = session.player;
    AVPlayerItem *item = player.currentItem;
    if (session.wantsToPlay && item.status == AVPlayerItemStatusFailed) {
        TBPlaybackLog(@"Mini-player item failed: %@ %ld", item.error.domain, (long)item.error.code);
        session.wantsToPlay = NO;
        session.ended = YES;
        [player pause];
    }
    if (item.status == AVPlayerItemStatusReadyToPlay && session.pendingSeek >= 0) {
        [player seekToTime:CMTimeMakeWithSeconds(session.pendingSeek, 600)];
        session.pendingSeek = -1;
    }
    if (session.wantsToPlay && !session.ended && !session.loopingSeek && session.pendingSeek < 0 &&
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
    if (session.wantsToPlay && needsResume && item.status == AVPlayerItemStatusReadyToPlay &&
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
    [self.queuePlaybackTask cancel];
    self.queuePlaybackTask = nil;
    if (self.queueAdvancing) [self.session.playQueue cancelLoad];
    self.queueAdvancing = NO;
    self.titleLabel.text = self.session.video.title ?: @"";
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
    self.titleLabel.text = [NSString stringWithFormat:@"%@ %@", L(@"Loading..."), next.title ?: @""];
    __weak TBMiniPlayer *weakSelf = self;
    self.queuePlaybackTask = [TBPlayback sourceForVideo:next.videoId preferProgressive:NO live:next.isLive excluding:nil completion:^(TBPlaybackSource *source, NSError *error) {
        TBMiniPlayer *s = weakSelf;
        if (!s || s.session != session || s.queueGeneration != generation) return;
        s.queuePlaybackTask = nil;
        s.queueAdvancing = NO;
        s.titleLabel.text = session.video.title ?: @"";
        if (!source) { TBPlaybackLog(@"Mini-player next video failed: %@", error.localizedDescription); return; }
        TBVariant *variant = nil;
        float rate = session.chosenRate > 0 ? session.chosenRate : 1.0f;
        BOOL progressive = !TBModernIOS() && !source.isLive && source.hasHLS && source.progressiveURL.length && rate > 1.0f;
        NSURL *url = [TBPlayback playerURLForSource:source quality:session.quality progressive:progressive chosen:&variant title:NULL];
        if (!url) { TBPlaybackLog(@"Mini-player next video has no compatible URL"); return; }
        AVPlayerItem *old = session.player.currentItem;
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc removeObserver:s name:AVPlayerItemDidPlayToEndTimeNotification object:old];
        AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
        [session.player replaceCurrentItemWithPlayerItem:item];
        [nc addObserver:s selector:@selector(itemEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:item];
        queue.index++;
        session.video = next;
        session.source = source;
        session.currentVariant = variant;
        session.proxyGeneration = [TBMediaProxy shared].generation;
        session.position = 0;
        session.pendingSeek = source.isLive ? -1 : 0;
        session.ended = NO;
        session.wantsToPlay = YES;
        session.loopVideo = NO;
        session.manualMP4 = NO;
        session.speedMP4 = progressive;
        session.speedLookupFailed = NO;
        session.verifiedLegacyRate = 0;
        session.rejectedLegacyRate = 0;
        session.playbackRate = source.isLive || (!TBModernIOS() && rate > 1.0f) ? 1.0f : rate;
        if (source.info.title.length) next.title = source.info.title;
        if (source.info.author.length) next.channelName = source.info.author;
        s.titleLabel.text = next.title ?: @"";
        [[TBLibrary shared] addToHistory:next];
        [TBSettings setResumePosition:0 forVideo:next.videoId];
        if (source.info) [TBInnertube reportPlayback:source.info];
        TBUpdateNowPlaying(next, s);
        [s updatePlayPauseIcon];
        if ([UIApplication sharedApplication].applicationState == UIApplicationStateActive || [TBSettings backgroundAudio]) [session play];
    }];
}

- (void)savePosition
{
    AVPlayer *p = self.session.player;
    NSString *videoId = self.session.video.videoId;
    if (!p || !videoId.length || self.session.source.isLive || self.session.ended || self.session.pendingSeek >= 0) return;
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
    [nc addObserver:self selector:@selector(itemEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:self.session.player.currentItem];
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
    if (self.shortsToken || note.object != self.session.player.currentItem || self.session.ended || self.session.loopingSeek) return;
    if (self.session.loopVideo) {
        TBPlaybackSession *session = self.session;
        session.loopingSeek = YES;
        session.position = 0;
        [TBSettings setResumePosition:0 forVideo:session.video.videoId];
        [[TBLibrary shared] updatePosition:0 forVideo:session.video.videoId];
        [session.player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL finished) {
            TBMain(^{
                session.loopingSeek = NO;
                if (!self.shortsToken && self.session == session && session.wantsToPlay) [session play];
            });
        }];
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

- (void)didBackground
{
    AVPlayer *p = self.session.player;
    if (!p || self.shortsToken) return;
    if (self.session.wantsToPlay && [TBSettings backgroundAudio]) {
        [self videoLayer].player = nil;   // without a layer iOS lets the sound carry on
        __weak TBMiniPlayer *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            TBMiniPlayer *s = weakSelf;
            if (!s.shortsToken && s.session.wantsToPlay && s.session.player.rate < 0.01) [s.session play];
        });
    } else if (self.session.wantsToPlay) {
        [p pause];
    }
    [self savePosition];
}

- (void)willForeground
{
    if (!self.session.player || self.shortsToken) return;
    [self videoLayer].player = self.session.player;
    [[TBMediaProxy shared] ensureRunning];
    if (self.session.wantsToPlay && self.session.player.rate < 0.01) [self.session play];
}

@end
