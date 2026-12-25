#import "TBPlaybackLog.h"
#import "TBNowPlaying.h"
#import "TBShortsViewController.h"
#import "TBNavigator.h"
#import "TBPlayback.h"
#import "TBLibrary.h"
#import "TBMediaProxy.h"
#import "TBImageLoader.h"
#import "TBSettings.h"
#import "TBShortMetadata.h"
#import "TBMiniPlayer.h"
#import "TBTheme.h"
#import "TBUtils.h"
#import "TBModern.h"
#import "TBCommon.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>

static void *TBShortStatusContext = &TBShortStatusContext;
static void *TBShortSizeContext = &TBShortSizeContext;

@interface TBShortLayerView : UIView
@end
@implementation TBShortLayerView
+ (Class)layerClass { return [AVPlayerLayer class]; }
@end

@interface TBShortsViewController () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSArray *videos;
@property (nonatomic) NSUInteger index;
@property (nonatomic, strong) TBShortLayerView *videoView;
@property (nonatomic, strong) UIView *page;
@property (nonatomic, strong) UIImageView *adjacentPoster;
@property (nonatomic, strong) UIPanGestureRecognizer *pagePan;
@property (nonatomic, strong) id adjacentToken;
@property (nonatomic) NSInteger adjacentIndex;
@property (nonatomic) BOOL pageTransition;
@property (nonatomic) NSUInteger transitionGeneration;
@property (nonatomic) CGFloat videoAspect;
@property (nonatomic, strong) UIImage *transitionPoster;
@property (nonatomic, strong) UIImageView *poster;
@property (nonatomic, strong) UIImageView *shade;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *channelButton;
@property (nonatomic, strong) UILabel *viewsLabel;
@property (nonatomic, strong) UILabel *counterLabel;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressBar;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIImageView *pausedBadge;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItem *item;
@property (nonatomic, strong) TBHTTPTask *loadTask;
@property (nonatomic, strong) TBHTTPTask *preloadTask;
@property (nonatomic, strong) TBPlaybackSource *currentSource;
@property (nonatomic, strong) TBPlaybackSource *nextSource;
@property (nonatomic, copy) NSString *nextSourceId;
@property (nonatomic, strong) NSTimer *tickTimer;
@property (nonatomic) BOOL paused;
@property (nonatomic) NSInteger recoveryAttempts;
@property (nonatomic, strong) NSMutableSet *failedSelections;
@property (nonatomic) NSTimeInterval recoverySeek;
@property (nonatomic) NSUInteger loadGeneration;
@property (nonatomic, strong) UITapGestureRecognizer *singleTap;
@property (nonatomic, strong) UITapGestureRecognizer *twoFingerTap;
@property (nonatomic, strong) UILongPressGestureRecognizer *hold;
@property (nonatomic, strong) UILabel *speedBadge;
@property (nonatomic) NSUInteger tapGeneration;
@property (nonatomic) BOOL holdingFast;
@property (nonatomic) BOOL inBackground;
@property (nonatomic) BOOL visible;
@property (nonatomic, strong) id miniSuspensionToken;
@property (nonatomic) BOOL leavingShorts;
@property (nonatomic) NSTimeInterval holdProbeStart;
@property (nonatomic) NSTimeInterval holdProbePosition;
@end

@implementation TBShortsViewController

- (instancetype)initWithVideos:(NSArray *)videos startingAt:(NSUInteger)index
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _videos = videos ?: @[];
        _index = MIN(index, videos.count ? videos.count - 1 : 0);
        self.wantsFullScreenLayout = YES;
    }
    return self;
}

- (void)dealloc
{
    [self teardown];
    [self restoreMiniPlayer];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    TBTheme *t = [TBTheme shared];
    self.videoAspect = 9.0 / 16.0;
    self.adjacentIndex = -1;
    self.view.clipsToBounds = YES;
    self.adjacentPoster = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.adjacentPoster.contentMode = UIViewContentModeScaleAspectFit;
    self.adjacentPoster.backgroundColor = [UIColor blackColor];
    self.adjacentPoster.hidden = YES;
    [self.view addSubview:self.adjacentPoster];
    self.page = [[UIView alloc] initWithFrame:self.view.bounds];
    self.page.backgroundColor = [UIColor blackColor];
    [self.view addSubview:self.page];

    self.poster = [[UIImageView alloc] initWithFrame:self.view.bounds];
    self.poster.contentMode = UIViewContentModeScaleAspectFit;

    [self.page addSubview:self.poster];

    self.videoView = [[TBShortLayerView alloc] initWithFrame:self.view.bounds];
    self.videoView.backgroundColor = [UIColor clearColor];

    ((AVPlayerLayer *)self.videoView.layer).videoGravity = AVLayerVideoGravityResizeAspect;
    [self.page addSubview:self.videoView];

    self.shade = [[UIImageView alloc] initWithImage:[t controlsGradientImageTop:NO]];
    [self.page addSubview:self.shade];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.closeButton setImage:[t closeIconWhite] forState:UIControlStateNormal];
    self.closeButton.accessibilityLabel = L(@"Close");
    self.closeButton.showsTouchWhenHighlighted = YES;
    [self.closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.closeButton];

    self.counterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.counterLabel.backgroundColor = [UIColor clearColor];
    self.counterLabel.textColor = [UIColor colorWithWhite:1 alpha:0.8];
    self.counterLabel.font = [UIFont boldSystemFontOfSize:13];
    self.counterLabel.textAlignment = UITextAlignmentRight;
    self.counterLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.8];
    self.counterLabel.shadowOffset = CGSizeMake(0, 1);
    [self.view addSubview:self.counterLabel];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.backgroundColor = [UIColor clearColor];
    self.titleLabel.textColor = [UIColor whiteColor];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    self.titleLabel.numberOfLines = 3;
    self.titleLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.8];
    self.titleLabel.shadowOffset = CGSizeMake(0, 1);
    [self.page addSubview:self.titleLabel];

    self.channelButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.channelButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    self.channelButton.titleLabel.shadowOffset = CGSizeMake(0, 1);
    self.channelButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [self.channelButton setTitleColor:[UIColor colorWithWhite:0.92 alpha:1] forState:UIControlStateNormal];
    [self.channelButton setTitleShadowColor:[UIColor colorWithWhite:0 alpha:0.8] forState:UIControlStateNormal];
    [self.channelButton addTarget:self action:@selector(channelTapped) forControlEvents:UIControlEventTouchUpInside];
    self.channelButton.accessibilityLabel = L(@"Channel");
    [self.page addSubview:self.channelButton];

    self.viewsLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.viewsLabel.backgroundColor = [UIColor clearColor];
    self.viewsLabel.textColor = [UIColor colorWithWhite:0.85 alpha:1];
    self.viewsLabel.font = [UIFont systemFontOfSize:12];
    self.viewsLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.8];
    self.viewsLabel.shadowOffset = CGSizeMake(0, 1);
    [self.page addSubview:self.viewsLabel];

    self.progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
    self.progressTrack.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    [self.page addSubview:self.progressTrack];
    self.progressBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.progressBar.backgroundColor = [t liveColor];
    [self.progressTrack addSubview:self.progressBar];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.hidesWhenStopped = YES;
    [self.page addSubview:self.spinner];

    self.pausedBadge = [[UIImageView alloc] initWithImage:[t playIcon]];
    self.pausedBadge.hidden = YES;
    self.pausedBadge.alpha = 0.85;
    [self.page addSubview:self.pausedBadge];

    self.messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.messageLabel.backgroundColor = [UIColor clearColor];
    self.messageLabel.textColor = [UIColor whiteColor];
    self.messageLabel.font = [UIFont systemFontOfSize:15];
    self.messageLabel.textAlignment = UITextAlignmentCenter;
    self.messageLabel.numberOfLines = 0;
    self.messageLabel.hidden = YES;
    [self.page addSubview:self.messageLabel];

    self.speedBadge = [[UILabel alloc] initWithFrame:CGRectZero];
    self.speedBadge.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
    self.speedBadge.textColor = [UIColor whiteColor];
    self.speedBadge.textAlignment = UITextAlignmentCenter;
    self.speedBadge.font = [UIFont boldSystemFontOfSize:16];
    self.speedBadge.text = @"2× »";
    self.speedBadge.layer.cornerRadius = 8;
    self.speedBadge.clipsToBounds = YES;
    self.speedBadge.hidden = YES;
    [self.page addSubview:self.speedBadge];

    self.singleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)];
    self.twoFingerTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(twoFingerTapped)];
    self.twoFingerTap.numberOfTouchesRequired = 2;
    self.hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
    self.hold.minimumPressDuration = 0.5;
    [self.singleTap requireGestureRecognizerToFail:self.twoFingerTap];
    [self.singleTap requireGestureRecognizerToFail:self.hold];
    for (UIGestureRecognizer *gesture in @[self.singleTap, self.twoFingerTap, self.hold]) {
        gesture.delegate = self;
        [self.view addGestureRecognizer:gesture];
    }
    self.pagePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pagePanned:)];
    self.pagePan.maximumNumberOfTouches = 1;
    self.pagePan.delegate = self;
    [self.view addGestureRecognizer:self.pagePan];
    [self.singleTap requireGestureRecognizerToFail:self.pagePan];

    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:NULL];
    [[AVAudioSession sharedInstance] setActive:YES error:NULL];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(didEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(willEnterForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
    [nc addObserver:self selector:@selector(gestureSettingsChanged) name:TBSettingsDidChangeNotification object:nil];
    [self gestureSettingsChanged];
    self.tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [self showCurrent];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    self.visible = YES;
    if (!self.miniSuspensionToken) self.miniSuspensionToken = [[NSObject alloc] init];
    [[TBMiniPlayer shared] suspendForShorts:self.miniSuspensionToken];
    TBUpdateNowPlaying([self current], self);
    [self applyPlaybackIntent];
    [self gestureSettingsChanged];
    [[UIApplication sharedApplication] setStatusBarHidden:YES withAnimation:UIStatusBarAnimationFade];
    [self updateIdleTimer];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    self.visible = NO;
    self.leavingShorts = self.isBeingDismissed;
    [self.player pause];
    [self resetPageTransition];
    [self cancelTap];
    [self endFastHold];
    [[UIApplication sharedApplication] setStatusBarHidden:NO withAnimation:UIStatusBarAnimationFade];
    [TBUtils setScreenAwake:NO];
}

- (void)viewDidDisappear:(BOOL)animated
{
    [super viewDidDisappear:animated];
    if (self.leavingShorts || !self.presentingViewController) {
        [self teardown];
        [self restoreMiniPlayer];
    }
}

- (void)restoreMiniPlayer
{
    if (!self.miniSuspensionToken) return;
    [[TBMiniPlayer shared] resumeAfterShorts:self.miniSuspensionToken];
    self.miniSuspensionToken = nil;
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation { return TBIsPad() || orientation == UIInterfaceOrientationPortrait; }
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return TBIsPad() ? UIInterfaceOrientationMaskAll : UIInterfaceOrientationMaskPortrait; }

// iOS 7 and newer (never called on iOS 6): no status bar over the video
- (BOOL)prefersStatusBarHidden { return YES; }
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 110000
// iOS 11 and newer: the swipe up for the next short must not be taken for the home gesture (it needs a second swipe
// then), and the home indicator fades away
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeBottom; }
- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
#endif

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    CGRect b = self.view.bounds;
    // the notch and the home indicator (iOS 11+), else zero: the text and the buttons keep clear of them
    UIEdgeInsets safe = TBSafeAreaInsets(self.view);
    if (!CGSizeEqualToSize(self.page.bounds.size, b.size) && self.pageTransition) [self resetPageTransition];
    self.page.bounds = b;
    if (!self.pageTransition && self.pagePan.state != UIGestureRecognizerStateChanged)
        self.page.center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
    CGFloat aspect = self.videoAspect > 0 ? self.videoAspect : 9.0 / 16.0;
    CGFloat w = MIN(b.size.width, floor(b.size.height * aspect));
    CGFloat h = MIN(b.size.height, w / aspect);
    CGFloat x = floor((b.size.width - w) / 2), y = floor((b.size.height - h) / 2);
    CGRect picture = CGRectMake(x, y, w, h);
    self.poster.frame = picture;
    self.videoView.frame = picture;
    CGFloat bottom = MIN(CGRectGetMaxY(picture), b.size.height - safe.bottom);
    CGFloat top = MAX(y, safe.top);
    CGFloat shadeHeight = MIN(180, h);
    self.shade.frame = CGRectMake(x, bottom - shadeHeight, w, shadeHeight);
    self.closeButton.frame = CGRectMake(MAX(x, safe.left) + 6, top + 10, 44, 44);
    self.counterLabel.frame = CGRectMake(MAX(x, x + w - 110), top + 22, MIN(w, 100), 20);
    self.viewsLabel.frame = CGRectMake(x + 12, bottom - 28, MAX(0, w - 24), 16);
    self.channelButton.frame = CGRectMake(x + 12, bottom - 50, MAX(0, w - 24), 20);
    CGSize ts = [self.titleLabel.text sizeWithFont:self.titleLabel.font constrainedToSize:CGSizeMake(MAX(1, w - 24), 60) lineBreakMode:UILineBreakModeWordWrap];
    self.titleLabel.frame = CGRectMake(x + 12, bottom - 56 - ts.height, MAX(0, w - 24), ts.height);
    self.progressTrack.frame = CGRectMake(x, bottom - 3, w, 3);
    self.spinner.center = CGPointMake(CGRectGetMidX(picture), CGRectGetMidY(picture));
    self.pausedBadge.frame = CGRectMake(CGRectGetMidX(picture) - 30, CGRectGetMidY(picture) - 30, 60, 60);
    self.speedBadge.frame = CGRectMake(CGRectGetMidX(picture) - 36, top + 18, 72, 30);
    self.messageLabel.frame = CGRectMake(x + 20, CGRectGetMidY(picture) - 40, MAX(0, w - 40), 80);
}

#pragma mark - Showing

- (void)showVideos:(NSArray *)videos startingAt:(NSUInteger)index
{
    self.videos = videos ?: @[];
    self.index = MIN(index, videos.count ? videos.count - 1 : 0);
    [self showCurrent];
}

- (TBVideo *)current
{
    return self.index < self.videos.count ? self.videos[self.index] : nil;
}

- (void)showCurrent
{
    TBVideo *video = [self current];
    if (!video) return;
    self.loadGeneration++;
    NSUInteger generation = self.loadGeneration;
    [self.loadTask cancel]; self.loadTask = nil;
    [self detachItem];
    [self.player replaceCurrentItemWithPlayerItem:nil];
    self.videoView.hidden = YES;
    self.currentSource = nil;
    self.videoAspect = 9.0 / 16.0;
    self.recoveryAttempts = 0;
    self.failedSelections = [NSMutableSet set];
    self.recoverySeek = -1;
    self.paused = NO;
    self.pausedBadge.hidden = YES;
    self.messageLabel.hidden = YES;
    self.progressBar.frame = CGRectMake(0, 0, 0, 3);
    self.titleLabel.text = video.title ?: @"";
    if (self.visible) TBUpdateNowPlaying(video, self);
    [self.channelButton setTitle:video.channelName.length ? [@"@ " stringByAppendingString:video.channelName] : @"" forState:UIControlStateNormal];
    self.viewsLabel.text = video.viewsText.length ? video.viewsText : (video.viewCount > 0 ?
        [NSString stringWithFormat:L(@"%@ views"), [TBUtils formatCount:(NSInteger)MIN(video.viewCount, (long long)NSIntegerMax)]] : @"");
    self.counterLabel.text = self.videos.count > 1 ? [NSString stringWithFormat:@"%lu / %lu", (unsigned long)self.index + 1, (unsigned long)self.videos.count] : @"";
    [self.view setNeedsLayout];
    // the poster while the video loads (the upright picture; not every short has one)
    NSString *posterURL = [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/oar2.jpg", video.videoId];
    NSString *fallbackURL = video.thumbnailURL.length ? video.thumbnailURL : [video thumbnailURLForWidth:640];
    self.poster.image = self.transitionPoster;
    self.transitionPoster = nil;
    __weak TBShortsViewController *weakSelf = self;
    [[TBImageLoader shared] loadImage:posterURL maxPixels:720 completion:^(UIImage *image) {
        TBShortsViewController *s = weakSelf;
        if (!s || s.loadGeneration != generation || s.item) return;
        if (image) { s.poster.image = image; return; }
        [[TBImageLoader shared] loadImage:fallbackURL maxPixels:720 completion:^(UIImage *other) {
            TBShortsViewController *s2 = weakSelf;
            if (s2 && s2.loadGeneration == generation && !s2.item) s2.poster.image = other;
        }];
    }];
    [self.spinner startAnimating];
    [[TBLibrary shared] addToHistory:video];

    void (^play)(TBPlaybackSource *) = ^(TBPlaybackSource *source) {
        TBShortsViewController *s = weakSelf;
        if (!s || s.loadGeneration != generation) return;
        s.currentSource = source;
        if (source.info.title.length) { video.title = source.info.title; s.titleLabel.text = video.title; }
        if (source.info.author.length) { video.channelName = source.info.author; [s.channelButton setTitle:[@"@ " stringByAppendingString:video.channelName] forState:UIControlStateNormal]; }
        if (source.info.channelId.length) video.channelId = source.info.channelId;
        if (s.visible) TBUpdateNowPlaying(video, s);
        if (!video.viewsText.length && source.info.viewCount > 0) { video.viewsText = [NSString stringWithFormat:L(@"%@ views"), [TBUtils formatCount:(NSInteger)MIN(source.info.viewCount, (long long)NSIntegerMax)]]; s.viewsLabel.text = video.viewsText; }
        TBApplyShortCounts(@[video]);
        [s.view setNeedsLayout];
        NSString *title = nil;
        NSURL *url = [TBPlayback playerURLForSource:source quality:[TBSettings preferredQuality] chosen:NULL title:&title];
        if (!url) { [s showMessage:L(@"This short cannot be played.")]; return; }
        TBPlaybackLog(@"Short %@: %@ (%@)", video.videoId, title, source.isRemuxed ? @"DASH remux" : (source.hasHLS ? @"HLS" : @"MP4"));
        [s loadItemWithURL:url];
        [s preloadNext];
    };
    if (self.nextSource && [self.nextSourceId isEqualToString:video.videoId]) {
        TBPlaybackSource *ready = self.nextSource;
        self.nextSource = nil;
        self.nextSourceId = nil;
        play(ready);
        return;
    }
    self.loadTask = [TBPlayback sourceForVideo:video.videoId preferProgressive:NO completion:^(TBPlaybackSource *source, NSError *error) {
        TBShortsViewController *s = weakSelf;
        if (!s || s.loadGeneration != generation) return;
        s.loadTask = nil;
        if (error) { [s showMessage:error.localizedDescription]; return; }
        play(source);
    }];
}

- (void)preloadNext
{
    if (self.index + 1 >= self.videos.count) return;
    TBVideo *next = self.videos[self.index + 1];
    if (!self.pageTransition && self.pagePan.state == UIGestureRecognizerStatePossible) {
        [self prepareAdjacent:(NSInteger)self.index + 1];
        self.adjacentPoster.frame = CGRectOffset(self.view.bounds, 0, self.view.bounds.size.height);
    }
    if ([self.nextSourceId isEqualToString:next.videoId]) return;
    [self.preloadTask cancel];
    self.nextSource = nil;
    self.nextSourceId = nil;
    __weak TBShortsViewController *weakSelf = self;
    self.preloadTask = [TBPlayback sourceForVideo:next.videoId preferProgressive:NO completion:^(TBPlaybackSource *source, NSError *error) {
        TBShortsViewController *s = weakSelf;
        if (!s) return;
        s.preloadTask = nil;
        if (source) { s.nextSource = source; s.nextSourceId = next.videoId; }
    }];
}

- (void)showMessage:(NSString *)text
{
    [self.spinner stopAnimating];
    self.messageLabel.text = text;
    self.messageLabel.hidden = NO;
    // on to the next one after a moment
    NSUInteger generation = self.loadGeneration;
    __weak TBShortsViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TBShortsViewController *s = weakSelf;
        if (s && s.loadGeneration == generation && s.index + 1 < s.videos.count) [s swipedUp];
    });
}

#pragma mark - Player

- (void)loadItemWithURL:(NSURL *)url
{
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    self.videoView.hidden = YES;
    self.item = item;
    [item addObserver:self forKeyPath:@"presentationSize" options:0 context:TBShortSizeContext];
    [item addObserver:self forKeyPath:@"status" options:0 context:TBShortStatusContext];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(itemEnded:) name:AVPlayerItemDidPlayToEndTimeNotification object:item];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(itemFailed:) name:AVPlayerItemFailedToPlayToEndTimeNotification object:item];
    if (!self.player) {
        self.player = [AVPlayer playerWithPlayerItem:item];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
        if ([self.player respondsToSelector:@selector(setAllowsExternalPlayback:)]) self.player.allowsExternalPlayback = NO;
        else self.player.allowsAirPlayVideo = NO;
#pragma clang diagnostic pop
        ((AVPlayerLayer *)self.videoView.layer).player = self.player;
    } else {
        [self.player replaceCurrentItemWithPlayerItem:item];
    }
    [self applyPlaybackIntent];
}

- (void)detachItem
{
    [self cancelTap];
    self.holdingFast = NO;
    self.holdProbeStart = 0;
    self.speedBadge.hidden = YES;
    // Cancel an active touch so its eventual release cannot act on the replacement item.
    self.singleTap.enabled = NO;
    self.twoFingerTap.enabled = NO;
    self.hold.enabled = NO;
    self.singleTap.enabled = YES;
    self.twoFingerTap.enabled = [TBSettings twoFingerTapGesture];
    self.hold.enabled = [TBSettings holdSpeedGesture];
    if (!self.item) return;
    [self.item removeObserver:self forKeyPath:@"presentationSize" context:TBShortSizeContext];
    @try { [self.item removeObserver:self forKeyPath:@"status" context:TBShortStatusContext]; } @catch (NSException *e) {}
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:self.item];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:AVPlayerItemFailedToPlayToEndTimeNotification object:self.item];
    [self.player pause];
    self.item = nil;
}

- (void)teardown
{
    self.visible = NO;
    TBClearNowPlaying(self);
    [self resetPageTransition];
    self.loadGeneration++;
    [self.loadTask cancel]; self.loadTask = nil;
    [self.preloadTask cancel]; self.preloadTask = nil;
    [self.tickTimer invalidate]; self.tickTimer = nil;
    [self detachItem];
    ((AVPlayerLayer *)self.videoView.layer).player = nil;
    self.player = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)handleShortFailure
{
    if (!self.item || self.loadTask) return;
    TBVideo *video = [self current];
    NSError *error = self.item.error;
    TBPlaybackLog(@"Short failed: %@ %ld; proxy %@", error.domain, (long)error.code, [[TBMediaProxy shared] statsDescription]);
    if (!video || self.recoveryAttempts >= 2) { [self showMessage:L(@"This short cannot be played.")]; return; }
    self.recoveryAttempts++;
    if (self.currentSource.selectionKey.length) [self.failedSelections addObject:self.currentSource.selectionKey];
    double position = CMTimeGetSeconds(self.player.currentTime);
    if (isfinite(position) && position >= 0) self.recoverySeek = position;
    [self.preloadTask cancel]; self.preloadTask = nil;
    [self.player pause];
    [self detachItem];
    [self.player replaceCurrentItemWithPlayerItem:nil];
    [self.spinner startAnimating];
    NSUInteger generation = self.loadGeneration;
    __weak TBShortsViewController *weakSelf = self;
    self.loadTask = [TBPlayback sourceForVideo:video.videoId preferProgressive:NO
                                         live:NO excluding:self.failedSelections completion:^(TBPlaybackSource *source, NSError *failure) {
        TBShortsViewController *s = weakSelf;
        if (!s || s.loadGeneration != generation) return;
        s.loadTask = nil;
        if (!source) { [s showMessage:L(@"This short cannot be played.")]; return; }
        s.currentSource = source;
        NSURL *url = [TBPlayback playerURLForSource:source quality:[TBSettings preferredQuality] chosen:NULL title:NULL];
        if (url) { [s loadItemWithURL:url]; [s preloadNext]; }
        else [s showMessage:L(@"This short cannot be played.")];
    }];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if (context != TBShortStatusContext && context != TBShortSizeContext) { [super observeValueForKeyPath:keyPath ofObject:object change:change context:context]; return; }
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ [self observeValueForKeyPath:keyPath ofObject:object change:change context:context]; }); return; }
    if (object != self.item) return;
    CGSize size = self.item.presentationSize;
    if (isfinite(size.width) && isfinite(size.height) && size.width > 0 && size.height > 0) {
        self.videoAspect = size.width / size.height;
        [self.view setNeedsLayout];
    }
    if (context == TBShortSizeContext) return;
    if (self.item.status == AVPlayerItemStatusReadyToPlay) {
        [self.spinner stopAnimating];
        self.videoView.hidden = NO;
        self.poster.image = nil;
        if (self.recoverySeek >= 0) {
            [self.player seekToTime:CMTimeMakeWithSeconds(self.recoverySeek, 600)];
            self.recoverySeek = -1;
        }
        [self applyPlaybackIntent];
    } else if (self.item.status == AVPlayerItemStatusFailed) {
        TBPlaybackLog(@"Short failed: %@", self.item.error);
        [self handleShortFailure];
    }
}

- (void)itemEnded:(NSNotification *)note
{
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ [self itemEnded:note]; }); return; }
    if (note.object != self.item) return;
    // shorts loop
    [self.player seekToTime:kCMTimeZero];
    if (self.holdingFast && self.holdProbeStart > 0) {
        self.holdProbeStart = CACurrentMediaTime();
        self.holdProbePosition = 0;
    }
    [self applyPlaybackIntent];
}

- (void)itemFailed:(NSNotification *)note
{
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ [self itemFailed:note]; }); return; }
    if (note.object == self.item) [self handleShortFailure];
}

- (void)updateIdleTimer
{
    BOOL active = self.visible && !self.inBackground && !self.paused && self.item && self.player.rate > 0;
    [TBUtils setScreenAwake:active && [TBSettings keepScreenOn]];
}

- (void)tick
{
    if (self.visible && self.view.window) {
        [self updateIdleTimer];
        if (self.player && ((AVPlayerLayer *)self.videoView.layer).player != self.player) {
            ((AVPlayerLayer *)self.videoView.layer).player = self.player;
        }
    }
    if (!self.item) return;
    double duration = CMTimeGetSeconds(self.item.duration), position = CMTimeGetSeconds(self.player.currentTime);
    if (self.holdingFast && self.holdProbeStart > 0 && isfinite(position)) {
        NSTimeInterval elapsed = CACurrentMediaTime() - self.holdProbeStart;
        double advance = position - self.holdProbePosition;
        if (elapsed >= 0.75) {
            if (advance >= 1.8 * elapsed && advance <= 2.2 * elapsed + 0.25 && self.player.rate >= 1.99f) {
                self.speedBadge.hidden = NO;
                self.holdProbeStart = 0;
            } else if (elapsed >= 1.5) [self endFastHold];
        }
    }
    if (isnan(duration) || duration <= 0 || isnan(position)) return;
    CGFloat w = self.progressTrack.bounds.size.width;
    self.progressBar.frame = CGRectMake(0, 0, floor(w * MIN(1, position / duration)), 3);
}

#pragma mark - Gestures

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch
{
    for (UIView *view = touch.view; view && view != self.view; view = view.superview) {
        if ([view isKindOfClass:[UIControl class]]) return NO;
    }
    return YES;
}

- (void)gestureSettingsChanged
{
    [self cancelTap];
    self.twoFingerTap.enabled = [TBSettings twoFingerTapGesture];
    self.hold.enabled = [TBSettings holdSpeedGesture];
    if (!self.hold.enabled) [self endFastHold];
}

- (void)cancelTap
{
    self.tapGeneration++;
}

- (void)applyPlaybackIntent
{
    if (!self.visible || !self.item || self.paused || self.inBackground) [self.player pause];
    else if (self.holdingFast) self.player.rate = 2.0f;
    else [self.player play];
}

- (void)endFastHold
{
    BOOL wasHolding = self.holdingFast;
    self.holdingFast = NO;
    self.holdProbeStart = 0;
    self.speedBadge.hidden = YES;
    if (wasHolding) [self applyPlaybackIntent];
}

- (void)held:(UILongPressGestureRecognizer *)gesture
{
    if (gesture.state == UIGestureRecognizerStateBegan) {
        [self cancelTap];
        if (!self.visible || self.inBackground || self.paused || self.currentSource.isLive ||
            self.item.status != AVPlayerItemStatusReadyToPlay || self.player.rate < 0.01f) return;
        BOOL legacy = !TBModernIOS();
        if (legacy && (self.currentSource.hasHLS || ![self.item respondsToSelector:@selector(canPlayFastForward)] || !self.item.canPlayFastForward)) return;
        self.holdingFast = YES;
        [self applyPlaybackIntent];
        if (self.player.rate < 1.99f) { [self endFastHold]; return; }
        if (legacy) {
            self.holdProbeStart = CACurrentMediaTime();
            self.holdProbePosition = CMTimeGetSeconds(self.player.currentTime);
        } else self.speedBadge.hidden = NO;
    } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed) [self endFastHold];
}

- (void)tapped
{
    if (!self.visible || self.inBackground || !self.item) return;
    if (!self.twoFingerTap.enabled && !self.hold.enabled) { [self togglePlayback]; return; }
    NSUInteger generation = self.tapGeneration;
    AVPlayerItem *item = self.item;
    __weak TBShortsViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        TBShortsViewController *s = weakSelf;
        if (s && s.visible && !s.inBackground && s.item == item && s.tapGeneration == generation && !s.holdingFast) [s togglePlayback];
    });
}

- (void)twoFingerTapped
{
    [self cancelTap];
    if (self.visible && !self.inBackground) [self togglePlayback];
}

- (void)togglePlayback
{
    if (!self.item) return;
    self.paused = !self.paused;
    [self endFastHold];
    [self applyPlaybackIntent];
    self.pausedBadge.hidden = !self.paused;
    [self updateIdleTimer];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer
{
    if (recognizer != self.pagePan) return !self.pageTransition;
    CGPoint velocity = [self.pagePan velocityInView:self.view];
    return !self.pageTransition && fabs(velocity.y) > fabs(velocity.x);
}

- (void)resetPageTransition
{
    self.transitionGeneration++;
    self.pageTransition = NO;
    [[TBImageLoader shared] cancelToken:self.adjacentToken];
    self.adjacentToken = nil;
    self.adjacentIndex = -1;
    self.adjacentPoster.image = nil;
    self.adjacentPoster.hidden = YES;
    [self.page.layer removeAllAnimations];
    [self.adjacentPoster.layer removeAllAnimations];
    self.page.transform = CGAffineTransformIdentity;
    if (self.isViewLoaded) [self.view setNeedsLayout];
}

- (void)prepareAdjacent:(NSInteger)index
{
    if (self.adjacentIndex == index) return;
    [[TBImageLoader shared] cancelToken:self.adjacentToken];
    self.adjacentToken = nil;
    self.adjacentIndex = index;
    self.adjacentPoster.image = nil;
    self.adjacentPoster.hidden = index < 0 || index >= (NSInteger)self.videos.count;
    if (self.adjacentPoster.hidden) return;
    TBVideo *video = self.videos[(NSUInteger)index];
    NSUInteger generation = self.transitionGeneration;
    __weak TBShortsViewController *weakSelf = self;
    self.adjacentToken = [[TBImageLoader shared] loadImage:[video thumbnailURLForWidth:320] maxPixels:320 completion:^(UIImage *image) {
        TBShortsViewController *s = weakSelf;
        if (s && s.transitionGeneration == generation && s.adjacentIndex == index) s.adjacentPoster.image = image;
    }];
}

- (void)positionPage:(CGFloat)offset
{
    CGFloat height = self.view.bounds.size.height;
    NSInteger direction = offset < 0 ? 1 : -1;
    NSInteger next = (NSInteger)self.index + direction;
    [self prepareAdjacent:next];
    if (self.adjacentPoster.hidden) offset *= 0.2;
    self.page.transform = CGAffineTransformMakeTranslation(0, offset);
    self.adjacentPoster.frame = CGRectOffset(self.view.bounds, 0, direction * height + offset);
}

- (void)finishPage:(BOOL)commit direction:(NSInteger)direction
{
    if (self.pageTransition) return;
    NSInteger next = (NSInteger)self.index + direction;
    commit = commit && next >= 0 && next < (NSInteger)self.videos.count;
    self.pageTransition = YES;
    NSUInteger generation = self.transitionGeneration;
    CGFloat target = commit ? -direction * self.view.bounds.size.height : 0;
    [UIView animateWithDuration:0.23 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.page.transform = CGAffineTransformMakeTranslation(0, target);
        self.adjacentPoster.frame = CGRectOffset(self.view.bounds, 0, direction * self.view.bounds.size.height + target);
    } completion:^(BOOL finished) {
        if (generation != self.transitionGeneration) return;
        if (commit && finished && self.visible && !self.inBackground) {
            self.transitionPoster = self.adjacentPoster.image;
            self.index = (NSUInteger)next;
            [self resetPageTransition];
            [self showCurrent];
        } else {
            [self resetPageTransition];
        }
    }];
}

- (void)pagePanned:(UIPanGestureRecognizer *)pan
{
    if (!self.visible || self.inBackground) return;
    CGFloat offset = [pan translationInView:self.view].y;
    if (pan.state == UIGestureRecognizerStateBegan) {
        [self cancelTap];
        [self endFastHold];
    }
    if (pan.state == UIGestureRecognizerStateChanged) [self positionPage:offset];
    else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat velocity = [pan velocityInView:self.view].y;
        NSInteger direction = offset < 0 ? 1 : -1;
        BOOL commit = pan.state == UIGestureRecognizerStateEnded &&
            (fabs(offset) > self.view.bounds.size.height * 0.23 || (fabs(offset) > 16 && velocity * offset > 0 && fabs(velocity) > 500));
        [self finishPage:commit direction:direction];
    }
}

- (void)swipedUp
{
    if (self.pageTransition || !self.visible || self.inBackground || self.pagePan.state == UIGestureRecognizerStateChanged || self.index + 1 >= self.videos.count) return;
    [self prepareAdjacent:(NSInteger)self.index + 1];
    self.adjacentPoster.frame = CGRectOffset(self.view.bounds, 0, self.view.bounds.size.height);
    [self finishPage:YES direction:1];
}

- (void)closeTapped
{
    [self teardown];
    [self dismissViewControllerAnimated:YES completion:^{ [self restoreMiniPlayer]; }];
}

- (void)channelTapped
{
    TBVideo *video = [self current];
    if (video.channelId.length) [TBNavigator openChannelId:video.channelId from:self];
}

#pragma mark - Background

- (void)didEnterBackground
{
    self.inBackground = YES;
    [self updateIdleTimer];
    [self resetPageTransition];
    [self cancelTap];
    [self endFastHold];
    [self.player pause];
}

- (void)willEnterForeground
{
    self.inBackground = NO;
    [[TBMediaProxy shared] ensureRunning];
    if (self.item && !self.paused) [self showCurrent];   // (the proxy may have moved: a fresh start is the simplest)
}

@end
