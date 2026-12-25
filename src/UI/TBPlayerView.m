#import "TBPlayerView.h"
#import "TBPlaybackStatsView.h"
#import "TBTheme.h"
#import "TBExtras.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import "TBUtils.h"
#import "TBCommon.h"
#import "TBSettings.h"
#import "TBModern.h"
#import <MediaPlayer/MediaPlayer.h>

static const NSTimeInterval TBControlsHideDelay = 4.0;
static const CGFloat TBBarHeight = 44;
static void *TBVolumeContext = &TBVolumeContext;

// A view whose layer shows the video
@interface TBVideoLayerView : UIView
@end

@implementation TBVideoLayerView
+ (Class)layerClass { return [AVPlayerLayer class]; }
@end

@interface TBPlayerView () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIView *videoView;
@property (nonatomic, strong) UIView *controls;
@property (nonatomic, strong) UIImageView *topGradient;
@property (nonatomic, strong) UIImageView *bottomGradient;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *subtitleButton;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UIButton *forwardButton;
@property (nonatomic, strong) UIButton *liveButton;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UISlider *slider;
@property (nonatomic, strong) UIView *sponsorTrack;
@property (nonatomic, strong) NSArray *sponsorSegments;
@property (nonatomic) NSTimeInterval markerDuration;
@property (nonatomic) CGFloat markerWidth;
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) UIButton *chatButton;
@property (nonatomic, strong) UIButton *fullscreenButton;
@property (nonatomic, strong) UILabel *adLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic) BOOL controlsVisible;
@property (nonatomic) BOOL scrubbing;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic) NSTimeInterval position;
@property (nonatomic, strong) NSTimer *hideTimer;
// chapters, gestures, the floating-player button and the brightness/volume HUD
@property (nonatomic, strong) UIButton *minimizeButton;
@property (nonatomic, strong) UILabel *chapterLabel;
@property (nonatomic, strong) UILabel *hudLabel;
@property (nonatomic, strong) UITapGestureRecognizer *singleTap;
@property (nonatomic, strong) UITapGestureRecognizer *doubleTap;
@property (nonatomic, strong) UITapGestureRecognizer *twoFingerTap;
@property (nonatomic, strong) UIPinchGestureRecognizer *pinch;
@property (nonatomic) BOOL pinchingPicture;
@property (nonatomic) CGFloat pinchPictureScale;
@property (nonatomic, strong) UIPanGestureRecognizer *pan;
@property (nonatomic, strong) UIPanGestureRecognizer *minimizePan;
@property (nonatomic, strong) UIPanGestureRecognizer *fullscreenPan;
@property (nonatomic, strong) UILongPressGestureRecognizer *hold;
@property (nonatomic) BOOL holdActive;               // a finger is held on the picture and the video runs at 2x
@property (nonatomic, strong) NSArray *chapterFractions;
@property (nonatomic, strong) NSArray *chapterTitles;
@property (nonatomic, strong) NSMutableArray *chapterMarkViews;
@property (nonatomic, strong) NSMutableArray *chapterMarkFractions;
@property (nonatomic, strong) MPVolumeView *volumeView;
@property (nonatomic, strong) UISlider *systemVolumeSlider;
@property (nonatomic) BOOL panActive;
@property (nonatomic) BOOL panIgnore;
@property (nonatomic) BOOL panIsVolume;
@property (nonatomic) CGFloat panStartValue;
@property (nonatomic, strong) NSTimer *hudTimer;
@property (nonatomic) CGFloat lastSystemVolume;
@property (nonatomic) BOOL volumeSampled;
@property (nonatomic) BOOL observingVolume;
@property (nonatomic, strong) NSTimer *volumeTimer;
@property (nonatomic) NSUInteger hudGeneration;
@end

CGRect TBWatchVideoFrame(CGRect bounds, CGFloat top, BOOL cinemaMode)
{
    BOOL split = TBIsPad() && bounds.size.width > bounds.size.height && !cinemaMode;
    CGFloat width = split ? floor(bounds.size.width * 2.0 / 3.0) : bounds.size.width;
    CGFloat height = width * 9.0 / 16.0;
    if (!split) height = MIN(floor(height), floor(bounds.size.height * 0.56));
    return CGRectMake(0, top, width, height);
}

@implementation TBPlayerView

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor blackColor];
        self.clipsToBounds = YES;
        TBTheme *t = [TBTheme shared];

        _videoView = [[TBVideoLayerView alloc] initWithFrame:self.bounds];
        _videoView.backgroundColor = [UIColor blackColor];
        ((AVPlayerLayer *)_videoView.layer).videoGravity = AVLayerVideoGravityResizeAspect;
        [self addSubview:_videoView];

        _controls = [[UIView alloc] initWithFrame:self.bounds];
        _controls.backgroundColor = [UIColor clearColor];
        [self addSubview:_controls];

        _topGradient = [[UIImageView alloc] initWithImage:[t controlsGradientImageTop:YES]];
        [_controls addSubview:_topGradient];
        _bottomGradient = [[UIImageView alloc] initWithImage:[t controlsGradientImageTop:NO]];
        [_controls addSubview:_bottomGradient];

        // (the icon buttons carry labels for VoiceOver; they also let the debug URL commands find them by name)
        _closeButton = [self iconButtonWithImage:[t closeIconWhite] action:@selector(closeTapped)];
        _closeButton.accessibilityLabel = L(@"Close");
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.backgroundColor = [UIColor clearColor];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.font = [UIFont boldSystemFontOfSize:15];
        _titleLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.7];
        _titleLabel.shadowOffset = CGSizeMake(0, 1);
        _titleLabel.lineBreakMode = UILineBreakModeTailTruncation;
        [_controls addSubview:_titleLabel];
        _subtitleButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _subtitleButton.titleLabel.font = [UIFont systemFontOfSize:12];
        _subtitleButton.titleLabel.lineBreakMode = UILineBreakModeTailTruncation;
        _subtitleButton.titleLabel.shadowOffset = CGSizeMake(0, 1);
        _subtitleButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [_subtitleButton setTitleColor:[UIColor colorWithWhite:0.85 alpha:1] forState:UIControlStateNormal];
        [_subtitleButton setTitleShadowColor:[UIColor colorWithWhite:0 alpha:0.7] forState:UIControlStateNormal];
        [_subtitleButton addTarget:self action:@selector(channelTapped) forControlEvents:UIControlEventTouchUpInside];
        _subtitleButton.accessibilityLabel = L(@"Channel");
        [_controls addSubview:_subtitleButton];
        _settingsButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _settingsButton.accessibilityLabel = L(@"Playback settings");
        [_settingsButton setImage:[t gearIconWhite] forState:UIControlStateNormal];
        _settingsButton.hidden = YES;
        _settingsButton.backgroundColor = [UIColor clearColor];
        [_settingsButton addTarget:self action:@selector(settingsTapped) forControlEvents:UIControlEventTouchUpInside];
        [_controls addSubview:_settingsButton];

        _playButton = [self iconButtonWithImage:[t playIcon] action:@selector(playTapped)];
        _playButton.accessibilityLabel = L(@"Play");
        _backButton = [self iconButtonWithImage:[t skipIconForward:NO] action:@selector(backTapped)];
        _backButton.accessibilityLabel = L(@"Back 10 seconds");
        _forwardButton = [self iconButtonWithImage:[t skipIconForward:YES] action:@selector(forwardTapped)];
        _forwardButton.accessibilityLabel = L(@"Forward 10 seconds");
        _liveButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _liveButton.titleLabel.font = [UIFont boldSystemFontOfSize:11];
        [_liveButton setTitle:L(@"LIVE") forState:UIControlStateNormal];
        [_liveButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [_liveButton setBackgroundImage:[t pillImageWithColor:[t liveColor]] forState:UIControlStateNormal];
        [_liveButton addTarget:self action:@selector(liveTapped) forControlEvents:UIControlEventTouchUpInside];
        [_controls addSubview:_liveButton];
        _statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _statusLabel.backgroundColor = [UIColor clearColor];
        _statusLabel.textColor = [UIColor colorWithWhite:0.9 alpha:1];
        _statusLabel.font = [UIFont systemFontOfSize:12];
        _statusLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.7];
        _statusLabel.shadowOffset = CGSizeMake(0, 1);
        [_controls addSubview:_statusLabel];
        _slider = [[UISlider alloc] initWithFrame:CGRectZero];
        _slider.minimumValue = 0;
        _slider.maximumValue = 1;
        _slider.continuous = YES;
        _slider.minimumTrackTintColor = [t liveColor];
        _sponsorTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _sponsorTrack.userInteractionEnabled = NO;
        _sponsorTrack.clipsToBounds = YES;

        [_slider addTarget:self action:@selector(sliderTouchDown) forControlEvents:UIControlEventTouchDown];
        [_slider addTarget:self action:@selector(sliderChanged) forControlEvents:UIControlEventValueChanged];
        [_slider addTarget:self action:@selector(sliderTouchUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [_controls addSubview:_slider];
        [_controls addSubview:_sponsorTrack];
        _timeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _timeLabel.backgroundColor = [UIColor clearColor];
        _timeLabel.textColor = [UIColor whiteColor];
        _timeLabel.font = [UIFont boldSystemFontOfSize:11];
        _timeLabel.textAlignment = UITextAlignmentRight;
        [_controls addSubview:_timeLabel];
        _chatButton = [self iconButtonWithImage:[t chatIconOn:YES] action:@selector(chatTapped)];
        _chatButton.accessibilityLabel = L(@"Chat");
        _fullscreenButton = [self iconButtonWithImage:[t fullscreenIconEnter:YES] action:@selector(fullscreenTapped)];
        _fullscreenButton.accessibilityLabel = L(@"Full screen");
        _adLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _adLabel.backgroundColor = [UIColor colorWithRed:0.85 green:0.65 blue:0.1 alpha:0.9];
        _adLabel.textColor = [UIColor blackColor];
        _adLabel.font = [UIFont boldSystemFontOfSize:11];
        _adLabel.textAlignment = UITextAlignmentCenter;
        _adLabel.text = L(@"Ad");
        _adLabel.hidden = YES;
        [self addSubview:_adLabel];

        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
        _spinner.hidesWhenStopped = YES;
        [self addSubview:_spinner];
        _messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _messageLabel.backgroundColor = [UIColor clearColor];
        _messageLabel.textColor = [UIColor whiteColor];
        _messageLabel.font = [UIFont systemFontOfSize:15];
        _messageLabel.numberOfLines = 0;
        _messageLabel.textAlignment = UITextAlignmentCenter;
        _messageLabel.hidden = YES;
        [self addSubview:_messageLabel];
        _retryButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _retryButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        [_retryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [_retryButton setBackgroundImage:[t accentButtonImageHighlighted:NO disabled:NO] forState:UIControlStateNormal];
        [_retryButton setBackgroundImage:[t accentButtonImageHighlighted:YES disabled:NO] forState:UIControlStateHighlighted];
        [_retryButton addTarget:self action:@selector(retryTapped) forControlEvents:UIControlEventTouchUpInside];
        _retryButton.hidden = YES;
        [self addSubview:_retryButton];

        _minimizeButton = [self iconButtonWithImage:[t minimizeChevronWhite] action:@selector(minimizeTapped)];
        _minimizeButton.accessibilityLabel = L(@"Minimize");
        _minimizeButton.hidden = YES;

        _chapterLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _chapterLabel.backgroundColor = [UIColor clearColor];
        _chapterLabel.textColor = [UIColor whiteColor];
        _chapterLabel.font = [UIFont boldSystemFontOfSize:11];
        _chapterLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.7];
        _chapterLabel.shadowOffset = CGSizeMake(0, 1);
        _chapterLabel.lineBreakMode = UILineBreakModeTailTruncation;
        _chapterLabel.hidden = YES;
        [_controls addSubview:_chapterLabel];
        _chapterMarkViews = [NSMutableArray array];
        _chapterMarkFractions = [NSMutableArray array];

        _hudLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _hudLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
        _hudLabel.textColor = [UIColor whiteColor];
        _hudLabel.font = [UIFont boldSystemFontOfSize:15];
        _hudLabel.textAlignment = UITextAlignmentCenter;
        _hudLabel.layer.cornerRadius = 6;
        _hudLabel.clipsToBounds = YES;
        _hudLabel.hidden = YES;
        [self addSubview:_hudLabel];

        // an off-screen system volume control: setting its slider moves the volume without the system HUD appearing
        _volumeView = [[MPVolumeView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
        _volumeView.alpha = 0.02;
        _volumeView.userInteractionEnabled = NO;
        [self insertSubview:_volumeView atIndex:0];

        _singleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
        _singleTap.delegate = self;
        [self addGestureRecognizer:_singleTap];
        _doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTapped:)];
        _doubleTap.numberOfTapsRequired = 2;
        _doubleTap.delegate = self;
        _doubleTap.enabled = NO;
        [self addGestureRecognizer:_doubleTap];
        [_singleTap requireGestureRecognizerToFail:_doubleTap];
        _twoFingerTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(twoFingerTapped:)];
        _twoFingerTap.numberOfTouchesRequired = 2;
        _twoFingerTap.delegate = self;
        _twoFingerTap.enabled = NO;
        [self addGestureRecognizer:_twoFingerTap];
        [_singleTap requireGestureRecognizerToFail:_twoFingerTap];
        [_doubleTap requireGestureRecognizerToFail:_twoFingerTap];
        _pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(pinched:)];
        _pinch.delegate = self;
        _pinch.enabled = NO;
        [self addGestureRecognizer:_pinch];
        _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        _pan.delegate = self;
        _pan.enabled = NO;
        _pan.maximumNumberOfTouches = 1;
        [self addGestureRecognizer:_pan];
        _minimizePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(minimizeDragged:)];
        _minimizePan.maximumNumberOfTouches = 1;
        _minimizePan.delegate = self;
        _minimizePan.enabled = NO;
        [self addGestureRecognizer:_minimizePan];
        _fullscreenPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(fullscreenDragged:)];
        _fullscreenPan.maximumNumberOfTouches = 1;
        _fullscreenPan.delegate = self;
        _fullscreenPan.enabled = NO;
        [self addGestureRecognizer:_fullscreenPan];
        // (a finger that stays put for half a second; one that moves first becomes the brightness/volume drag)
        _hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
        _hold.minimumPressDuration = 0.5;
        _hold.delegate = self;
        _hold.enabled = NO;
        [self addGestureRecognizer:_hold];

        for (UIGestureRecognizer *gesture in self.gestureRecognizers) {
            gesture.delaysTouchesBegan = NO;
            gesture.delaysTouchesEnded = NO;
        }
        _controlsVisible = YES;
        _isLive = YES;
        [self updateModeViews];
    }
    return self;
}

- (void)dealloc
{
    [self stopVolumeObservation];
    [_hideTimer invalidate];
    [_hudTimer invalidate];
}

- (UIButton *)iconButtonWithImage:(UIImage *)image action:(SEL)action
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setImage:image forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    b.showsTouchWhenHighlighted = YES;
    [self.controls addSubview:b];
    return b;
}

- (AVPlayerLayer *)playerLayer
{
    return (AVPlayerLayer *)self.videoView.layer;
}

- (void)setPlayer:(AVPlayer *)player
{
    _player = player;
    if (self.playerLayer.player != player) self.playerLayer.player = player;
}

- (UIView *)takeVideoSurface
{
    UIView *surface = self.videoView;
    surface.transform = CGAffineTransformIdentity;
    self.playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    self.videoView = nil;
    _player = nil;
    return surface;
}

- (void)adoptVideoSurface:(UIView *)surface player:(AVPlayer *)player
{
    if (!surface) { self.player = player; return; }
    [self.videoView removeFromSuperview];
    self.videoView = surface;
    [self insertSubview:surface belowSubview:self.controls];
    surface.frame = self.bounds;
    self.player = player;
}

#pragma mark - State

- (void)setIsLive:(BOOL)isLive { _isLive = isLive; [self updateModeViews]; }
- (void)setChatButtonHidden:(BOOL)hidden { _chatButtonHidden = hidden; [self updateModeViews]; }
- (void)setPlaying:(BOOL)playing
{
    _playing = playing;
    if (!playing) [self endHold];
    if (playing) _replay = NO;
    [self updatePlayButton];
}

- (void)setReplay:(BOOL)replay { _replay = replay; [self updatePlayButton]; }

- (void)updatePlayButton
{
    TBTheme *theme = [TBTheme shared];
    UIImage *image = self.replay ? [theme replayIcon] : (self.playing ? [theme pauseIcon] : [theme playIcon]);
    [self.playButton setImage:image forState:UIControlStateNormal];
    self.playButton.accessibilityLabel = self.replay ? L(@"Replay") : (self.playing ? L(@"Pause") : L(@"Play"));
}

- (void)setZoomMode:(NSInteger)zoomMode
{
    _zoomMode = self.fullscreen && zoomMode ? 1 : 0;
    self.pinchingPicture = NO;
    self.pinchPictureScale = _zoomMode ? [self fillScale] : 1;
    [self reloadGestureSettings];
    [self setNeedsLayout];
}

- (void)setFullscreen:(BOOL)fullscreen
{
    _fullscreen = fullscreen;
    if (!fullscreen) self.zoomMode = 0;
    [self.fullscreenButton setImage:[[TBTheme shared] fullscreenIconEnter:!fullscreen] forState:UIControlStateNormal];
    self.fullscreenButton.accessibilityLabel = fullscreen ? L(@"Exit full screen") : L(@"Full screen");
    [self reloadGestureSettings];
}

- (void)setChatVisible:(BOOL)chatVisible
{
    _chatVisible = chatVisible;
    [self.chatButton setImage:[[TBTheme shared] chatIconOn:chatVisible] forState:UIControlStateNormal];
    self.chatButton.accessibilityLabel = chatVisible ? L(@"Hide chat") : L(@"Show chat");
}

- (void)setCloseIsBack:(BOOL)closeIsBack
{
    _closeIsBack = closeIsBack;
    [self.closeButton setImage:closeIsBack ? [[TBTheme shared] backChevronWhite] : [[TBTheme shared] closeIconWhite] forState:UIControlStateNormal];
    self.closeButton.accessibilityLabel = closeIsBack ? L(@"Back") : L(@"Close");
}
- (void)setTitle:(NSString *)title { _title = [title copy]; self.titleLabel.text = title; }
- (void)setSubtitle:(NSString *)subtitle { _subtitle = [subtitle copy]; [self.subtitleButton setTitle:subtitle forState:UIControlStateNormal]; }
- (void)setStatusText:(NSString *)statusText { _statusText = [statusText copy]; self.statusLabel.text = statusText; }
- (void)setAdBreak:(BOOL)adBreak { _adBreak = adBreak; self.adLabel.hidden = !adBreak; }
- (void)setTopInset:(CGFloat)topInset { _topInset = topInset; [self setNeedsLayout]; }
- (void)setSafeInsets:(UIEdgeInsets)safeInsets { _safeInsets = safeInsets; [self setNeedsLayout]; }
// where the bottom bar's row starts (above the home indicator on iOS 11+)
- (BOOL)usesCenteredControls { return self.advancedGesturesEnabled && [TBSettings centeredControls]; }
- (CGFloat)bottomBarTop { return self.bounds.size.height - self.safeInsets.bottom - ([self usesCenteredControls] && !self.isLive ? 66 : TBBarHeight); }

- (void)setQualityTitle:(NSString *)qualityTitle
{
    _qualityTitle = [qualityTitle copy];
    self.settingsButton.hidden = qualityTitle.length == 0;
    [self setNeedsLayout];
}

- (void)setSpeedTitle:(NSString *)speedTitle
{
    _speedTitle = [speedTitle copy];
    [self setNeedsLayout];
}

- (void)updateModeViews
{
    if (self.isLive) [self endHold];
    self.liveButton.hidden = !self.isLive;
    self.slider.hidden = self.isLive;
    self.chapterLabel.hidden = self.isLive || !self.chapterTitles.count;
    self.sponsorTrack.hidden = self.isLive;
    self.timeLabel.hidden = self.isLive;
    self.backButton.hidden = self.isLive;
    self.forwardButton.hidden = self.isLive;
    self.chatButton.hidden = self.chatButtonHidden;
    [self reloadGestureSettings];
    [self setNeedsLayout];
}

- (void)setBuffering:(BOOL)buffering
{
    if (buffering) [self.spinner startAnimating];
    else [self.spinner stopAnimating];
    [self setNeedsLayout];
}

- (void)showMessage:(NSString *)text retryTitle:(NSString *)retry
{
    self.messageLabel.text = text;
    self.messageLabel.hidden = text.length == 0;
    self.retryButton.hidden = retry.length == 0;
    [self.retryButton setTitle:retry forState:UIControlStateNormal];
    if (text.length || retry.length) {
        [self.spinner stopAnimating];
        self.controlsLocked = YES;
        [self showControls:YES animated:YES];
    }
    [self setNeedsLayout];
}

- (void)setProgress:(double)fraction duration:(NSTimeInterval)duration position:(NSTimeInterval)position
{
    if (self.duration != duration) [self setNeedsLayout];
    self.duration = duration;
    if (!self.scrubbing) {
        self.slider.value = (float)MAX(0, MIN(1, fraction));
        [self updateSponsorThumbMask];
        self.position = position;
        [self updateTimeLabels];
        [self updateChapterLabelForFraction:fraction];
    }
}

- (void)updateTimeLabels
{
    NSString *elapsed = [TBUtils formatDuration:self.position];
    NSString *total = [TBUtils formatDuration:self.duration];
    self.timeLabel.textAlignment = [self usesCenteredControls] ? UITextAlignmentLeft : UITextAlignmentRight;
    NSString *time = [NSString stringWithFormat:@"%@ / %@", elapsed, total];
    if (![self.timeLabel.text isEqualToString:time]) {
        self.timeLabel.text = time;
        [self setNeedsLayout];
    }
}

#pragma mark - Controls visibility

- (void)showControls:(BOOL)show animated:(BOOL)animated
{
    [self.hideTimer invalidate];
    self.hideTimer = nil;
    self.controlsVisible = show;
    self.controls.userInteractionEnabled = show;
    void (^change)(void) = ^{ self.controls.alpha = show ? 1.0 : 0.0; };
    if (animated) [UIView animateWithDuration:0.25 animations:change];
    else change();
    if (show && !self.controlsLocked) {
        self.hideTimer = [NSTimer scheduledTimerWithTimeInterval:TBControlsHideDelay target:self selector:@selector(hideTimerFired) userInfo:nil repeats:NO];
    }
}

- (void)showControlsBriefly
{
    [self showControls:YES animated:YES];
}

- (void)hideTimerFired
{
    if (self.controlsLocked || self.scrubbing) { [self showControls:YES animated:NO]; return; }
    [self showControls:NO animated:YES];
}

- (void)setControlsLocked:(BOOL)controlsLocked
{
    _controlsLocked = controlsLocked;
    if (controlsLocked) [self showControls:YES animated:YES];
    else if (self.controlsVisible) [self showControls:YES animated:NO];   // (starts the timer)
}

- (void)tapped:(UITapGestureRecognizer *)gesture
{
    CGPoint p = [gesture locationInView:self];
    if (self.controlsVisible && !self.retryHandler && self.messageLabel.hidden && self.retryButton.hidden && !self.scrubbing) {
        // a tap on the bars is for the buttons (they handle it themselves); one on the picture hides the controls
        if (p.y > self.topInset + TBBarHeight && p.y < [self bottomBarTop]) [self showControls:NO animated:YES];
        else [self showControls:YES animated:NO];
    } else {
        [self showControls:YES animated:YES];
    }
}

#pragma mark - Actions

- (void)closeTapped { [self.delegate playerViewDidTapClose:self]; }
- (void)playTapped { [self.delegate playerViewDidTapPlayPause:self]; [self showControls:YES animated:NO]; }
- (void)settingsTapped { [self.delegate playerViewDidTapSettings:self fromView:self.settingsButton]; }

- (void)chatTapped { [self.delegate playerViewDidTapChat:self]; [self showControls:YES animated:NO]; }
- (void)fullscreenTapped { [self.delegate playerViewDidTapFullscreen:self]; [self showControls:YES animated:NO]; }
- (void)channelTapped { [self.delegate playerViewDidTapChannel:self]; }
- (void)liveTapped { [self.delegate playerViewDidTapGoLive:self]; [self showControls:YES animated:NO]; }
- (void)backTapped { [self.delegate playerView:self didSkipSeconds:-[TBSettings skipSeconds]]; [self showControls:YES animated:NO]; }
- (void)forwardTapped { [self.delegate playerView:self didSkipSeconds:[TBSettings skipSeconds]]; [self showControls:YES animated:NO]; }
- (void)retryTapped { if (self.retryHandler) self.retryHandler(); }

- (void)sliderTouchDown
{
    self.scrubbing = YES;
    [self showControls:YES animated:NO];
}

- (void)sliderChanged
{
    if (self.duration > 0) {
        self.position = self.slider.value * self.duration;
        [self updateTimeLabels];
    }
    [self updateSponsorThumbMask];
    [self updateChapterLabelForFraction:self.slider.value];
}

- (void)sliderTouchUp
{
    self.scrubbing = NO;
    [self.delegate playerView:self didSeekToFraction:self.slider.value];
    [self showControls:YES animated:NO];
}

- (void)minimizeTapped
{
    if ([self.delegate respondsToSelector:@selector(playerViewDidTapMinimize:)]) [self.delegate playerViewDidTapMinimize:self];
}

#pragma mark - Minimize button visibility

- (void)setDelegate:(id<TBPlayerViewDelegate>)delegate
{
    _delegate = delegate;
    [self updateMinimizeVisibility];
}

- (void)setMinimizeButtonHidden:(BOOL)minimizeButtonHidden
{
    _minimizeButtonHidden = minimizeButtonHidden;
    [self updateMinimizeVisibility];
}

- (void)updateMinimizeVisibility
{
    BOOL responds = [self.delegate respondsToSelector:@selector(playerViewDidTapMinimize:)];
    self.minimizeButton.hidden = !(responds && !self.minimizeButtonHidden);
    self.closeButton.hidden = !self.minimizeButton.hidden;
    [self reloadGestureSettings];
    [self setNeedsLayout];
}

- (void)showSponsorSegments:(NSArray *)segments
{
    self.sponsorSegments = segments;
    if (!segments.count) self.sponsorTrack.layer.mask = nil;
    self.markerWidth = -1;
    [self setNeedsLayout];
}

- (void)updateSponsorThumbMask
{
    if (!self.sponsorSegments.count || self.isLive || self.sponsorTrack.bounds.size.width <= 0) return;
    CGRect bounds = self.slider.bounds;
    CGRect track = [self.slider trackRectForBounds:bounds];
    CGRect thumb = [self.slider thumbRectForBounds:bounds trackRect:track value:self.slider.value];
    CGFloat center = CGRectGetMidX(thumb) - track.origin.x;
    CGFloat radius = MIN(thumb.size.width / 2, 14);
    CGRect cutout = CGRectMake(center - radius, 0, radius * 2, self.sponsorTrack.bounds.size.height);
    UIBezierPath *path = [UIBezierPath bezierPathWithRect:self.sponsorTrack.bounds];
    CGRect intersection = CGRectIntersection(cutout, self.sponsorTrack.bounds);
    if (!CGRectIsEmpty(intersection)) [path appendPath:[UIBezierPath bezierPathWithRect:intersection]];
    CAShapeLayer *mask = (CAShapeLayer *)self.sponsorTrack.layer.mask;
    if (!mask) {
        mask = [CAShapeLayer layer];
        mask.fillRule = kCAFillRuleEvenOdd;
        self.sponsorTrack.layer.mask = mask;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.frame = self.sponsorTrack.bounds;
    mask.path = path.CGPath;
    [CATransaction commit];
}

- (void)layoutSponsorTrack:(CGRect)track
{
    self.sponsorTrack.frame = track;
    [self updateSponsorThumbMask];
    if (self.markerDuration == self.duration && self.markerWidth == track.size.width) return;
    self.markerDuration = self.duration;
    self.markerWidth = track.size.width;
    for (UIView *marker in self.sponsorTrack.subviews) [marker removeFromSuperview];
    if (self.duration <= 0 || !isfinite(self.duration) || !self.sponsorSegments.count) return;
    NSDictionary *colors = @{
        @"sponsor": @0x00d400, @"selfpromo": @0xffff00, @"interaction": @0xcc00ff,
        @"intro": @0x00ffff, @"outro": @0x0202ed, @"preview": @0x008fd6,
        @"music_offtopic": @0xff9900, @"filler": @0xff5588
    };
    for (TBSponsorSegment *segment in self.sponsorSegments) {
        NSNumber *value = colors[segment.category];
        if (!value || !isfinite(segment.start) || !isfinite(segment.end)) continue;
        CGFloat start = MAX(0, segment.start / self.duration);
        CGFloat end = MIN(1, segment.end / self.duration);
        if (end <= start) continue;
        NSUInteger rgb = value.unsignedIntegerValue;
        UIView *marker = [[UIView alloc] initWithFrame:CGRectMake(start * track.size.width, 0,
            MAX(1, (end - start) * track.size.width), track.size.height)];
        marker.backgroundColor = [UIColor colorWithRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
        [self.sponsorTrack addSubview:marker];
    }
}

#pragma mark - Chapters

- (void)setChapterFractions:(NSArray *)fractions titles:(NSArray *)titles
{
    self.chapterFractions = fractions;
    self.chapterTitles = titles;
    for (UIView *v in self.chapterMarkViews) [v removeFromSuperview];
    [self.chapterMarkViews removeAllObjects];
    [self.chapterMarkFractions removeAllObjects];
    for (NSUInteger i = 0; i < fractions.count; i++) {
        double f = [fractions[i] doubleValue];
        if (f <= 0.001 || f >= 0.999) continue;   // the 0:00 start and anything at the very end need no mark
        UIView *tick = [[UIView alloc] initWithFrame:CGRectZero];
        tick.backgroundColor = [UIColor colorWithWhite:1 alpha:0.85];
        tick.userInteractionEnabled = NO;
        [self.controls addSubview:tick];
        [self.chapterMarkViews addObject:tick];
        [self.chapterMarkFractions addObject:@(f)];
    }
    self.chapterLabel.hidden = (titles.count == 0) || self.isLive;
    [self updateChapterLabelForFraction:self.slider.value];
    [self setNeedsLayout];
}

- (void)updateChapterLabelForFraction:(double)fraction
{
    if (!self.chapterTitles.count || self.isLive) { self.chapterLabel.text = @""; return; }
    NSInteger idx = 0;
    for (NSUInteger i = 0; i < self.chapterFractions.count; i++) {
        if (fraction + 1e-6 >= [self.chapterFractions[i] doubleValue]) idx = (NSInteger)i; else break;
    }
    NSString *title = self.chapterTitles[(NSUInteger)idx];
    if (![title isEqualToString:self.chapterLabel.text]) self.chapterLabel.text = title;
}

#pragma mark - Gestures

- (void)setAdvancedGesturesEnabled:(BOOL)advancedGesturesEnabled
{
    _advancedGesturesEnabled = advancedGesturesEnabled;
    [self reloadGestureSettings];
}

- (void)reloadGestureSettings
{
    BOOL enabled = self.advancedGesturesEnabled;
    self.doubleTap.enabled = enabled && !self.isLive && [TBSettings skipGesture];
    self.twoFingerTap.enabled = enabled && [TBSettings twoFingerTapGesture];
    self.pinch.enabled = enabled && [TBSettings pinchFullscreenGesture];
    BOOL sliders = [TBSettings volumeBrightnessGesture];
    self.pan.enabled = enabled && self.fullscreen && sliders;
    self.fullscreenPan.enabled = enabled && !sliders && [self.delegate respondsToSelector:@selector(playerView:fullscreenDrag:)];
    self.minimizePan.enabled = enabled && !self.fullscreen && !self.minimizeButtonHidden &&
        [self.delegate respondsToSelector:@selector(playerView:minimizeDrag:)];
    self.hold.enabled = enabled && !self.isLive && [TBSettings holdSpeedGesture];
    if (!self.hold.enabled) [self endHold];
    if (!self.pan.enabled && self.panActive) {
        self.panActive = NO;
        self.panIgnore = NO;
        [self hideHUDAfterDelay];
    }
    NSInteger seconds = [TBSettings skipSeconds];
    self.backButton.accessibilityLabel = [NSString stringWithFormat:L(@"Back %ld seconds"), (long)seconds];
    self.forwardButton.accessibilityLabel = [NSString stringWithFormat:L(@"Forward %ld seconds"), (long)seconds];
    [self setNeedsLayout];
}

- (void)fullscreenDragged:(UIPanGestureRecognizer *)gesture
{
    [self.delegate playerView:self fullscreenDrag:gesture];
}

- (void)minimizeDragged:(UIPanGestureRecognizer *)gesture
{
    if ([self.delegate respondsToSelector:@selector(playerView:minimizeDrag:)]) [self.delegate playerView:self minimizeDrag:gesture];
}

// A finger held still on the picture: 2x while it stays, the chosen speed again when it lets go (as on YouTube)
- (void)held:(UILongPressGestureRecognizer *)gesture
{
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
            if (!self.advancedGesturesEnabled || self.isLive || self.holdActive) return;
            if (![self.delegate respondsToSelector:@selector(playerView:holdsFastForward:)]) return;
            if (![self.delegate playerView:self holdsFastForward:YES]) return;
            self.holdActive = YES;
            [self showHUD:@"2× »"];
            break;
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            [self endHold];
            break;
        default:
            break;
    }
}

- (void)endHold
{
    if (!self.holdActive) return;
    self.holdActive = NO;
    if ([self.delegate respondsToSelector:@selector(playerView:holdsFastForward:)]) [self.delegate playerView:self holdsFastForward:NO];
    [self hideHUDAfterDelay];
}

- (void)doubleTapped:(UITapGestureRecognizer *)gesture
{
    if (!self.doubleTap.enabled || self.isLive) return;
    CGPoint p = [gesture locationInView:self];
    BOOL forward = p.x > self.bounds.size.width / 2;
    NSInteger seconds = [TBSettings skipSeconds];
    [self.delegate playerView:self didSkipSeconds:forward ? seconds : -seconds];
    [self showHUD:[NSString stringWithFormat:@"%@%ld s", forward ? @"+" : @"-", (long)seconds]];
    [self hideHUDAfterDelay];
}

- (void)twoFingerTapped:(UITapGestureRecognizer *)gesture
{
    if (gesture.state == UIGestureRecognizerStateRecognized) [self playTapped];
}

- (CGFloat)fillScale
{
    CGSize video = self.player.currentItem.presentationSize, view = self.bounds.size;
    if (video.width <= 0 || video.height <= 0 || view.width <= 0 || view.height <= 0) return 1;
    CGFloat horizontal = view.width / video.width, vertical = view.height / video.height;
    return MAX(horizontal, vertical) / MIN(horizontal, vertical);
}

- (void)pinched:(UIPinchGestureRecognizer *)gesture
{
    if (!self.fullscreen) {
        if (gesture.state == UIGestureRecognizerStateEnded && gesture.scale >= 1.2) [self fullscreenTapped];
        return;
    }
    CGFloat fill = [self fillScale];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.pinchingPicture = YES;
        self.pinchPictureScale = self.zoomMode ? fill : 1;
        self.videoView.transform = CGAffineTransformMakeScale(self.pinchPictureScale, self.pinchPictureScale);
    } else if (gesture.state == UIGestureRecognizerStateChanged && self.pinchingPicture) {
        self.pinchPictureScale = MAX(1, MIN(fill, (self.zoomMode ? fill : 1) * gesture.scale));
        self.videoView.transform = CGAffineTransformMakeScale(self.pinchPictureScale, self.pinchPictureScale);
    } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed) {
        BOOL finished = gesture.state == UIGestureRecognizerStateEnded;
        BOOL exit = finished && !self.zoomMode && gesture.scale <= 0.8;
        NSInteger mode = self.zoomMode;
        if (finished && gesture.scale >= 1.12 && fill > 1.01) mode = 1;
        else if (finished && gesture.scale <= 0.88) mode = 0;
        self.pinchingPicture = NO;
        if (exit) { self.zoomMode = 0; [self fullscreenTapped]; return; }
        _zoomMode = mode;
        self.pinchPictureScale = mode ? fill : 1;
        [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            self.videoView.transform = CGAffineTransformMakeScale(self.pinchPictureScale, self.pinchPictureScale);
        } completion:nil];
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture
{
    if (!self.pan.enabled || !self.fullscreen) return;
    CGPoint t = [gesture translationInView:self];
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
            self.panActive = NO;
            self.panIgnore = NO;
            self.panIsVolume = [gesture locationInView:self].x - t.x > self.bounds.size.width / 2;
            break;
        case UIGestureRecognizerStateChanged: {
            if (self.panIgnore) return;
            if (!self.panActive) {
                if (fabs(t.y) > 10 && fabs(t.y) > fabs(t.x)) {
                    self.panActive = YES;
                    self.panStartValue = self.panIsVolume ? [self systemVolume] : [UIScreen mainScreen].brightness;
                } else if (fabs(t.x) > 10) {
                    self.panIgnore = YES;   // a horizontal drag is not ours
                    return;
                } else {
                    return;
                }
            }
            CGFloat range = MAX(120.0, self.bounds.size.height * 0.75);
            CGFloat value = MAX(0, MIN(1, self.panStartValue + (-t.y / range)));   // drag up raises
            if (self.panIsVolume) {
                if (![self setSystemVolume:value]) return;
            }
            else [UIScreen mainScreen].brightness = value;
            [self showHUD:[NSString stringWithFormat:@"%@ %d%%", self.panIsVolume ? @"\U0001F50A" : @"☀", (int)round(value * 100)]];
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            self.panActive = NO;
            self.panIgnore = NO;
            [self hideHUDAfterDelay];
            break;
        default:
            break;
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch
{
    for (UIView *v = touch.view; v && v != self; v = v.superview) {
        if (v == self.statsView || [v isKindOfClass:[UIControl class]]) return NO;
    }
    if (gestureRecognizer != self.singleTap) {
        if (!self.advancedGesturesEnabled) return NO;
        CGPoint p = [touch locationInView:self];
        if (self.controlsVisible && (p.y > [self bottomBarTop] || p.y < self.topInset + TBBarHeight)) return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer
{
    if (gestureRecognizer == self.pan) {
        CGPoint velocity = [self.pan velocityInView:self];
        return self.fullscreen && fabs(velocity.y) > fabs(velocity.x);
    }
    if (gestureRecognizer == self.fullscreenPan) {
        CGPoint velocity = [self.fullscreenPan velocityInView:self];
        return self.player && fabs(velocity.y) > fabs(velocity.x) && (self.fullscreen ? velocity.y > 0 : velocity.y < 0);
    }
    if (gestureRecognizer == self.minimizePan) {
        CGPoint velocity = [self.minimizePan velocityInView:self];
        return self.player && !self.fullscreen && velocity.y > 0 && velocity.y > fabs(velocity.x);
    }
    return YES;
}

#pragma mark - Brightness / volume HUD

- (UISlider *)findVolumeSlider
{
    if ([self.systemVolumeSlider isDescendantOfView:self.volumeView]) return self.systemVolumeSlider;
    self.systemVolumeSlider = [self volumeSliderInView:self.volumeView];
    return self.systemVolumeSlider;
}

- (UISlider *)volumeSliderInView:(UIView *)view
{
    if ([view isKindOfClass:[UISlider class]]) return (UISlider *)view;
    for (UIView *child in view.subviews) {
        UISlider *slider = [self volumeSliderInView:child];
        if (slider) return slider;
    }
    return nil;
}

- (CGFloat)systemVolume
{
    AVAudioSession *session = [AVAudioSession sharedInstance];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    if ([session respondsToSelector:@selector(outputVolume)]) return session.outputVolume;
#pragma clang diagnostic pop
    if (!TBModernIOS()) return [MPMusicPlayerController iPodMusicPlayer].volume;
    UISlider *slider = [self findVolumeSlider];
    if (slider) return slider.value;
    // The audio-session volume getter was introduced in iOS 6.
    return [MPMusicPlayerController iPodMusicPlayer].volume;
}

- (void)checkSystemVolume
{
    [self volumeChangedTo:[self systemVolume]];
}

- (void)volumeChangedTo:(CGFloat)volume
{
    if (!self.advancedGesturesEnabled || !self.window || [UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
        self.volumeSampled = NO;
        return;
    }
    if (self.volumeSampled && fabs(volume - self.lastSystemVolume) > 0.001 && !(self.panActive && self.panIsVolume)) {
        [self showHUD:[NSString stringWithFormat:@"\U0001F50A %d%%", (int)round(volume * 100)]];
        [self hideHUDAfterDelay];
    }
    self.lastSystemVolume = volume;
    self.volumeSampled = YES;
}

- (void)startVolumeObservation
{
    if (self.volumeTimer) return;
    self.volumeSampled = NO;
    [self checkSystemVolume];
    AVAudioSession *session = [AVAudioSession sharedInstance];
    if ([session respondsToSelector:@selector(outputVolume)]) {
        [session addObserver:self forKeyPath:@"outputVolume" options:NSKeyValueObservingOptionNew context:TBVolumeContext];
        self.observingVolume = YES;
    }
    // Older systems do not always deliver volume notifications, especially on their first button press.
    self.volumeTimer = [NSTimer timerWithTimeInterval:0.12 target:self selector:@selector(checkSystemVolume) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.volumeTimer forMode:NSRunLoopCommonModes];
}

- (void)stopVolumeObservation
{
    [self.volumeTimer invalidate];
    self.volumeTimer = nil;
    if (self.observingVolume) {
        self.observingVolume = NO;
        [[AVAudioSession sharedInstance] removeObserver:self forKeyPath:@"outputVolume" context:TBVolumeContext];
    }
    self.volumeSampled = NO;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if (context != TBVolumeContext) { [super observeValueForKeyPath:keyPath ofObject:object change:change context:context]; return; }
    NSNumber *value = change[NSKeyValueChangeNewKey];
    TBMain(^{
        if (!self.observingVolume) return;
        if ([value isKindOfClass:[NSNumber class]]) [self volumeChangedTo:value.floatValue];
        else [self checkSystemVolume];
    });
}

- (BOOL)setSystemVolume:(CGFloat)volume
{
    if (!TBModernIOS()) {
        [MPMusicPlayerController iPodMusicPlayer].volume = (float)volume;
        return YES;
    }
    UISlider *slider = [self findVolumeSlider];
    if (!slider) return NO;
    [slider setValue:(float)volume animated:NO];
    [slider sendActionsForControlEvents:UIControlEventValueChanged];
    return YES;
}

- (void)showNotice:(NSString *)text
{
    [self showHUD:text];
    self.hudTimer = [NSTimer scheduledTimerWithTimeInterval:1.8 target:self selector:@selector(fadeHUD) userInfo:nil repeats:NO];
}

- (void)showHUD:(NSString *)text
{
    self.hudGeneration++;
    [self.hudTimer invalidate];
    self.hudTimer = nil;
    [self.hudLabel.layer removeAllAnimations];
    self.hudLabel.text = text;
    [self.hudLabel sizeToFit];
    CGFloat w = MIN(MAX(1, self.bounds.size.width - 12), self.hudLabel.bounds.size.width + 28), h = 34;
    self.hudLabel.adjustsFontSizeToFitWidth = YES;
    self.hudLabel.frame = CGRectMake(floor((self.bounds.size.width - w) / 2), floor((self.bounds.size.height - h) / 2), w, h);
    self.hudLabel.hidden = NO;
    self.hudLabel.alpha = 1;
}

- (void)hideHUDAfterDelay
{
    [self.hudTimer invalidate];
    self.hudTimer = [NSTimer scheduledTimerWithTimeInterval:0.6 target:self selector:@selector(fadeHUD) userInfo:nil repeats:NO];
}

- (void)fadeHUD
{
    NSUInteger generation = self.hudGeneration;
    [UIView animateWithDuration:0.25 animations:^{ self.hudLabel.alpha = 0; } completion:^(BOOL finished) {
        if (generation == self.hudGeneration) self.hudLabel.hidden = YES;
    }];
}

#pragma mark - Layout

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.bounds;
    self.clipsToBounds = YES;
    self.videoView.bounds = b;
    self.videoView.center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
    if (self.playerLayer.videoGravity != AVLayerVideoGravityResizeAspect)
        self.playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    CGFloat scale = self.pinchingPicture ? self.pinchPictureScale : (self.zoomMode ? [self fillScale] : 1);
    CGAffineTransform picture = CGAffineTransformMakeScale(scale, scale);
    if (!CGAffineTransformEqualToTransform(self.videoView.transform, picture)) self.videoView.transform = picture;
    self.controls.frame = b;
    [self.statsView placeInPlayer:self];
    CGFloat top = self.topInset;
    // (the controls keep clear of the notch's sides and the home indicator; the gradients run to the edges)
    CGFloat left = self.safeInsets.left, right = self.safeInsets.right, bottom = self.safeInsets.bottom;
    self.topGradient.frame = CGRectMake(0, 0, b.size.width, top + TBBarHeight + 20);
    CGFloat bottomHeight = b.size.height - [self bottomBarTop] + 20;
    self.bottomGradient.frame = CGRectMake(0, b.size.height - bottomHeight, b.size.width, bottomHeight);

    // top bar
    self.closeButton.frame = CGRectMake(left + 4, top + 2, 40, 40);
    CGFloat textX = left + 48;
    self.minimizeButton.frame = self.closeButton.frame;
    for (UIButton *button in @[self.minimizeButton, self.settingsButton]) {
        button.layer.shadowColor = [UIColor blackColor].CGColor;
        button.layer.shadowOffset = CGSizeMake(0, 1);
        button.layer.shadowRadius = 3;
        button.layer.shadowOpacity = 0.9;
        button.clipsToBounds = NO;
    }
    CGFloat textEnd = b.size.width - right - 8;
    if (!self.settingsButton.hidden) {
        self.settingsButton.frame = CGRectMake(textEnd - 36, top + 2, 40, 40);
        textEnd -= 46;
    }
    CGFloat textW = MAX(0, textEnd - 8 - textX);
    self.titleLabel.frame = CGRectMake(textX, top + 4, textW, 20);
    self.subtitleButton.frame = CGRectMake(textX, top + 24, textW, 16);
    self.titleLabel.hidden = !self.fullscreen;
    self.subtitleButton.hidden = !self.fullscreen;

    // bottom bar
    CGFloat y = [self bottomBarTop];
    CGFloat x = left + 4;
    BOOL centered = [self usesCenteredControls];
    [self updateTimeLabels];
    BOOL centerObscured = centered && (self.spinner.isAnimating || !self.messageLabel.hidden || !self.retryButton.hidden);
    self.playButton.hidden = centerObscured;
    self.backButton.hidden = self.forwardButton.hidden = self.isLive || centerObscured;
    if (centered) {
        CGFloat centerX = (left + b.size.width - right) / 2;
        CGFloat centerY = floor(CGRectGetMidY(b));
        self.playButton.frame = CGRectMake(centerX - 26, centerY - 26, 52, 52);
        CGFloat spacing = MIN(76, (b.size.width - left - right) / 3);
        self.backButton.frame = CGRectMake(centerX - spacing - 22, centerY - 22, 44, 44);
        self.forwardButton.frame = CGRectMake(centerX + spacing - 22, centerY - 22, 44, 44);
    } else {
        self.playButton.frame = CGRectMake(x, y + 2, 40, 40);
        x += 44;
        if (!self.isLive) {
            self.backButton.frame = CGRectMake(x, y + 2, 40, 40);
            x += 40;
            self.forwardButton.frame = CGRectMake(x, y + 2, 40, 40);
            x += 44;
        }
    }
    for (UIButton *button in @[self.playButton, self.backButton, self.forwardButton]) {
        button.alpha = centered ? 0.75 : 1;
        button.imageView.layer.shadowColor = [UIColor blackColor].CGColor;
        button.imageView.layer.shadowOpacity = centered ? 0.85 : 0;
        button.imageView.layer.shadowOffset = CGSizeMake(0, 1);
        button.imageView.layer.shadowRadius = 3;
        button.clipsToBounds = NO;
        button.imageView.clipsToBounds = NO;
    }
    CGFloat rightX = b.size.width - right - 4;
    BOOL centeredVideo = centered && !self.isLive;
    CGFloat buttonY = centeredVideo ? y + 8 : y + 2;
    CGFloat buttonH = centeredVideo ? 36 : 40;
    self.fullscreenButton.frame = CGRectMake(rightX - 40, buttonY, 40, buttonH);
    rightX -= 44;
    if (!self.chatButton.hidden) {
        self.chatButton.frame = CGRectMake(rightX - 40, buttonY, 40, buttonH);
        rightX -= 44;
    }
    if (self.isLive) {
        self.liveButton.frame = CGRectMake(x, y + 12, 44, 20);
        x += 50;
        self.statusLabel.frame = CGRectMake(x, y + 13, MAX(0, rightX - x - 4), 18);
    } else if (centered) {
        CGFloat available = MAX(0, rightX - left - 12);
        CGFloat timeWidth = MIN(available, ceil([self.timeLabel.text sizeWithFont:self.timeLabel.font].width) + 2);
        self.timeLabel.frame = CGRectMake(left + 8, y + 17, timeWidth, 20);
        self.chapterLabel.frame = CGRectMake(CGRectGetMaxX(self.timeLabel.frame) + 8, y + 17, MAX(0, available - timeWidth - 8), 20);
        self.slider.frame = CGRectMake(left + 8, y + 40, MAX(0, b.size.width - left - right - 16), 22);
        self.statusLabel.frame = CGRectZero;
    } else {
        CGFloat timeW = MIN(MAX(0, rightX - x), ceil([self.timeLabel.text sizeWithFont:self.timeLabel.font].width) + 2);
        if (!self.chapterLabel.hidden && rightX - x - timeW < 130) {
            self.timeLabel.frame = CGRectMake(x, y + 1, timeW, 18);
            self.chapterLabel.frame = CGRectMake(x + timeW + 6, y + 1, MAX(0, rightX - x - timeW - 6), 18);
            self.slider.frame = CGRectMake(x, y + 17, MAX(0, rightX - x), 22);
        } else {
            self.timeLabel.frame = CGRectMake(rightX - timeW, y + 13, timeW, 18);
            rightX -= timeW + 6;
            CGFloat chapterW = self.chapterLabel.hidden ? 0 : MIN(120, MAX(0, rightX - x - 86));
            self.chapterLabel.frame = CGRectMake(rightX - chapterW, y + 13, chapterW, 18);
            rightX -= chapterW > 0 ? chapterW + 6 : 0;
            self.slider.frame = CGRectMake(x, y + 3, MAX(0, rightX - x), 30);
        }
        self.statusLabel.frame = CGRectZero;
    }
    // chapters drawn over the scrubber (videos only)
    if (!self.isLive) {
        CGRect sf = self.slider.frame;
        CGRect track = [self.slider trackRectForBounds:self.slider.bounds];
        CGFloat trackX = sf.origin.x + track.origin.x, trackW = MAX(1, track.size.width);
        CGFloat cy = sf.origin.y + CGRectGetMidY(track);
        [self layoutSponsorTrack:CGRectMake(trackX, cy - 2, trackW, 4)];
        for (NSUInteger i = 0; i < self.chapterMarkViews.count; i++) {
            UIView *tick = self.chapterMarkViews[i];
            tick.frame = CGRectMake(floor(trackX + trackW * [self.chapterMarkFractions[i] doubleValue]) - 1, cy - 4, 2, 8);
            tick.hidden = NO;
        }

    } else {
        for (UIView *tick in self.chapterMarkViews) tick.hidden = YES;
    }
    self.adLabel.frame = CGRectMake(b.size.width - right - 50, top + TBBarHeight + 8, 40, 18);
    self.spinner.center = CGPointMake(b.size.width / 2, b.size.height / 2);
    CGFloat messageW = MIN(b.size.width - 40, 420);
    self.messageLabel.frame = CGRectMake(floor((b.size.width - messageW) / 2), b.size.height / 2 - 50, messageW, 70);
    CGFloat retryY = b.size.height / 2 + (self.messageLabel.hidden ? -17 : 26);
    self.retryButton.frame = CGRectMake(floor((b.size.width - 140) / 2), retryY, 140, 34);
}

@end
