#import "TBWatchQueue.h"
#import "TBPlaybackLog.h"
#import "TBPlaybackStatsView.h"
#import "TBNowPlaying.h"
#import "TBWatchViewController.h"
#import "TBPlayerView.h"
#import "TBMiniPlayer.h"
#import "TBCells.h"
#import "TBLinkLabel.h"
#import "TBCommentsViewController.h"
#import "TBExternalOpen.h"
#import "TBNavigator.h"
#import "TBInnertube.h"
#import "TBPlayback.h"
#import "TBExtras.h"
#import "TBLibrary.h"
#import "TBAccount.h"
#import "TBMediaProxy.h"
#import "TBImageLoader.h"
#import "TBSettings.h"
#import "TBTheme.h"
#import "TBUtils.h"
#import "TBModern.h"
#import "TBCommon.h"
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <QuartzCore/QuartzCore.h>

static void *TBStatusContext = &TBStatusContext;
static void *TBBufferEmptyContext = &TBBufferEmptyContext;
static void *TBKeepUpContext = &TBKeepUpContext;

static const NSTimeInterval TBStallReloadAfter = 25;
static const NSInteger TBMaxAutomaticReloads = 3;
static const NSTimeInterval TBRecordingRetryDelay = 15;
static const NSInteger TBMaxRecordingAttempts = 2;

// The speeds the menu offers for on-demand videos.
static const float TBSpeeds[] = { 0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 1.75f, 2.0f };
static const NSUInteger TBSpeedCount = sizeof(TBSpeeds) / sizeof(TBSpeeds[0]);

static BOOL TBIsIOS6(void)
{
    return [UIDevice currentDevice].systemVersion.integerValue == 6;
}

typedef NS_ENUM(NSInteger, TBWatchSection) {
    TBWatchSectionInfo = 0,       // title + meta
    TBWatchSectionChannel,
    TBWatchSectionActions,
    TBWatchSectionChapters,
    TBWatchSectionComments,
    TBWatchSectionQueue,
    TBWatchSectionRelated,
    TBWatchSectionCount,
};

// A chapter list in the same clipped area as comments.
@interface TBChapterListViewController : UITableViewController
@property (nonatomic, strong) NSArray *chapters;    // TBChapter
@property (nonatomic) NSInteger currentIndex;
@property (nonatomic, copy) void (^onSelect)(TBChapter *chapter);
- (instancetype)initWithChapters:(NSArray *)chapters currentIndex:(NSInteger)currentIndex;
@end

@implementation TBChapterListViewController
- (instancetype)initWithChapters:(NSArray *)chapters currentIndex:(NSInteger)currentIndex
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) { _chapters = chapters; _currentIndex = currentIndex; self.title = L(@"Chapters"); }
    return self;
}
- (void)viewDidLoad
{
    [super viewDidLoad];
    TBTheme *t = [TBTheme shared];
    [t applyToTableView:self.tableView];
    self.tableView.backgroundColor = [t cardColor];
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)self.chapters.count; }
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    TBTheme *t = [TBTheme shared];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    [t styleCell:cell];
    TBChapter *c = self.chapters[(NSUInteger)indexPath.row];
    cell.textLabel.text = c.title;
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.textLabel.numberOfLines = 2;
    cell.detailTextLabel.text = [TBUtils formatDuration:c.start];
    cell.detailTextLabel.textColor = [t secondaryTextColor];
    cell.detailTextLabel.backgroundColor = [UIColor clearColor];
    if (indexPath.row == self.currentIndex) {
        cell.textLabel.textColor = [t accentColor];
        cell.detailTextLabel.textColor = [t accentColor];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.onSelect) self.onSelect(self.chapters[(NSUInteger)indexPath.row]);
}
@end

// The row with the title and the numbers
@interface TBWatchTitleCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel2;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *chevron;
@property (nonatomic, strong) TBLinkLabel *descriptionLabel;
@property (nonatomic) BOOL hasDescription;
+ (CGFloat)heightForTitle:(NSString *)title width:(CGFloat)width description:(NSString *)description expanded:(BOOL)expanded;
@end

@implementation TBWatchTitleCell
+ (CGFloat)heightForTitle:(NSString *)title width:(CGFloat)width description:(NSString *)description expanded:(BOOL)expanded
{
    CGSize s = [title sizeWithFont:[UIFont boldSystemFontOfSize:16] constrainedToSize:CGSizeMake(MAX(1, width - (description.length ? 48 : 24)), 200) lineBreakMode:UILineBreakModeWordWrap];
    CGFloat extra = expanded && description.length ? [TBLinkLabel heightForText:description font:[UIFont systemFontOfSize:13] width:width - 24 maxLines:0] + 10 : 0;
    return 10 + ceil(s.height) + 4 + 16 + 10 + extra;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _titleLabel2 = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel2.backgroundColor = [UIColor clearColor];
        _titleLabel2.font = [UIFont boldSystemFontOfSize:16];
        _titleLabel2.numberOfLines = 0;
        [self.contentView addSubview:_titleLabel2];
        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.backgroundColor = [UIColor clearColor];
        _metaLabel.font = [UIFont systemFontOfSize:12];
        [self.contentView addSubview:_metaLabel];
        _chevron = [[UILabel alloc] initWithFrame:CGRectZero];
        _chevron.backgroundColor = [UIColor clearColor];
        _chevron.textAlignment = UITextAlignmentCenter;
        _chevron.font = [UIFont boldSystemFontOfSize:16];
        [self.contentView addSubview:_chevron];
        _descriptionLabel = [[TBLinkLabel alloc] initWithFrame:CGRectZero];
        _descriptionLabel.font = [UIFont systemFontOfSize:13];
        [self.contentView addSubview:_descriptionLabel];
    }
    return self;
}
- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.contentView.bounds;
    CGFloat width = MAX(1, b.size.width - (self.hasDescription ? 48 : 24));
    CGSize s = [self.titleLabel2.text sizeWithFont:self.titleLabel2.font constrainedToSize:CGSizeMake(width, 200) lineBreakMode:UILineBreakModeWordWrap];
    self.titleLabel2.frame = CGRectMake(12, 10, width, ceil(s.height));
    self.chevron.frame = CGRectMake(b.size.width - 36, 10, 24, 24);
    self.metaLabel.frame = CGRectMake(12, CGRectGetMaxY(self.titleLabel2.frame) + 4, b.size.width - 24, 16);
    CGFloat y = CGRectGetMaxY(self.metaLabel.frame) + 10;
    self.descriptionLabel.frame = CGRectMake(12, y, b.size.width - 24, MAX(0, b.size.height - y - 10));
}
@end

// The row of buttons: like/dislike counts, watch later, quality, share
@interface TBWatchActionsCell : UITableViewCell
@property (nonatomic, strong) NSArray *buttons;
@end

@interface TBWatchChannelCell : UITableViewCell
@end

@implementation TBWatchChannelCell
- (void)layoutSubviews
{
    [super layoutSubviews];
    // The avatar is drawn separately. Reserve its space even when UIKit hides imageView.
    CGFloat left = 62;
    CGFloat width = MAX(0, self.contentView.bounds.size.width - left - 6);
    BOOL hasCount = self.detailTextLabel.text.length > 0;
    self.textLabel.frame = CGRectMake(left, hasCount ? 10 : 20, width, 20);
    self.detailTextLabel.frame = CGRectMake(left, 31, width, 18);
}
@end

@interface TBWatchActionButton : UIButton
@end
@implementation TBWatchActionButton
- (CGRect)imageRectForContentRect:(CGRect)rect
{
    return CGRectMake(floor((rect.size.width - 24) / 2), 2, 24, 24);
}
- (CGRect)titleRectForContentRect:(CGRect)rect
{
    return CGRectMake(0, 28, rect.size.width, 17);
}
@end

@implementation TBWatchActionsCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        NSMutableArray *buttons = [NSMutableArray array];
        for (int i = 0; i < 4; i++) {
            UIButton *b = [[TBWatchActionButton alloc] initWithFrame:CGRectZero];
            b.titleLabel.textAlignment = UITextAlignmentCenter;
            b.titleLabel.font = [UIFont boldSystemFontOfSize:12];
            b.titleLabel.lineBreakMode = UILineBreakModeTailTruncation;
            b.tag = i;
            [self.contentView addSubview:b];
            [buttons addObject:b];
        }
        _buttons = buttons;
    }
    return self;
}
- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.contentView.bounds;
    CGFloat gap = 6, w = floor((b.size.width - 24 - gap * 3) / 4);
    for (NSUInteger i = 0; i < self.buttons.count; i++) {
        [self.buttons[i] setFrame:CGRectMake(12 + i * (w + gap), 3, w, 48)];
    }
}
@end

// Hit testing observes the start of a touch without delaying or consuming scrolls or controls.
@interface TBWatchInteractionView : UIView
@property (nonatomic, copy) void (^onInteraction)(UIView *hit);
@end
@implementation TBWatchInteractionView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *hit = [super hitTest:point withEvent:event];
    if (event && event.type == UIEventTypeTouches && hit && self.onInteraction) self.onInteraction(hit);
    return hit;
}
@end

@interface TBWatchViewController () <TBPlayerViewDelegate, UITableViewDataSource, UITableViewDelegate, UIActionSheetDelegate>
@property (nonatomic, strong) TBVideo *video;
@property (nonatomic, strong) TBPlayerView *playerView;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UITableView *relatedTable;
@property (nonatomic) BOOL splitLayout;
@property (nonatomic) BOOL watchVisible;
@property (nonatomic) NSUInteger relatedVisible;
@property (nonatomic, strong) TBHTTPTask *relatedTask;
@property (nonatomic, strong) UIActivityIndicatorView *relatedSpinner;
@property (nonatomic, strong) TBHTTPTask *mixTask;
@property (nonatomic, strong) TBHTTPTask *qualityProbeTask;
@property (nonatomic) NSUInteger qualityProbeGeneration;
@property (nonatomic) NSUInteger mixGeneration;
@property (nonatomic) NSTimeInterval relatedRetryAfter;
@property (nonatomic, strong) UIView *autoplayPanel;
@property (nonatomic, strong) UILabel *autoplayLabel;
@property (nonatomic, strong) TBVideo *autoplayVideo;
@property (nonatomic, strong) NSTimer *autoplayTimer;
@property (nonatomic) NSTimeInterval autoplayDeadline;
@property (nonatomic) BOOL queueAdvancePending;
@property (nonatomic, strong) NSArray *qualityChoices;
@property (nonatomic) BOOL manualMP4;
@property (nonatomic) BOOL loopVideo;
@property (nonatomic) BOOL loopingSeek;
@property (nonatomic) UIInterfaceOrientation priorOrientation;
@property (nonatomic) BOOL requestedFullscreenRotation;
@property (nonatomic) BOOL suppressLandscapeFullscreen;
@property (nonatomic, weak) UIView *settingsAnchor;
@property (nonatomic, strong) NSArray *settingsActions;
@property (nonatomic, strong) NSArray *audioChoices;
@property (nonatomic, strong) id previousAudioChoice;
@property (nonatomic) BOOL audioSwitchPending;
@property (nonatomic, strong) UILabel *captionLabel;
@property (nonatomic, strong) UILabel *skipLabel;

@property (nonatomic, strong) TBPlaybackSource *source;
@property (nonatomic, strong) TBWatchInfo *info;
@property (nonatomic, strong) TBVotes *votes;
@property (nonatomic, strong) NSArray *sponsorSegments;
@property (nonatomic, copy) NSArray *sponsorCategories;
@property (nonatomic, strong) NSArray *captionCues;
@property (nonatomic, strong) TBCaptionTrack *captionTrack;
@property (nonatomic, strong) TBHTTPTask *loadTask, *infoTask, *votesTask, *sponsorTask, *captionsTask, *captionsInfoTask, *ratingTask, *accountTask;
@property (nonatomic, strong) TBHTTPTask *channelTask;
@property (nonatomic, copy) NSString *requestedChannelId;
@property (nonatomic) BOOL captionsInfoFetched;
@property (nonatomic, copy) NSString *rating;    // the account's "like" / "dislike" / "none" for this video

@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItem *item;
@property (nonatomic, strong) TBVariant *currentVariant;
@property (nonatomic, copy) NSString *quality;
@property (nonatomic) NSUInteger proxyGeneration;
@property (nonatomic) BOOL wantsToPlay;
@property (nonatomic) BOOL itemReady;
@property (nonatomic) BOOL ended;
@property (nonatomic) BOOL waitingForRecording;
@property (nonatomic) BOOL previouslyLiveRecording;
@property (nonatomic) NSInteger recordingAttempts;
@property (nonatomic, strong) NSTimer *recordingRetryTimer;
@property (nonatomic) BOOL fullscreen;
@property (nonatomic) BOOL inBackground;
@property (nonatomic) BOOL descriptionExpanded;
@property (nonatomic) BOOL commentsExpanded;
@property (nonatomic, strong) TBCommentsViewController *commentsPanel;
@property (nonatomic, strong) UIView *commentsContainer;
@property (nonatomic, strong) UIView *panelContent;
@property (nonatomic, strong) TBChapterListViewController *chaptersPanel;
@property (nonatomic, strong) UIView *chaptersHeader;
@property (nonatomic) NSUInteger panelTransition;
@property (nonatomic) NSUInteger captionGeneration;
@property (nonatomic) double pendingSeek;
@property (nonatomic) NSInteger automaticReloads;
@property (nonatomic) NSInteger archiveRenditionRetries;
@property (nonatomic, strong) NSMutableSet *failedSelections;
@property (nonatomic) NSTimeInterval lastProgressTime;
@property (nonatomic) double lastPosition;
@property (nonatomic) NSTimeInterval pausedAt;
@property (nonatomic) NSTimeInterval skipNoteUntil;
@property (nonatomic) double lastSkippedEnd;
@property (nonatomic, strong) NSTimer *tickTimer;
@property (nonatomic) NSTimeInterval lastStatsUpdate;
@property (nonatomic) NSTimeInterval ignoreJumpsUntil;
@property (nonatomic) NSTimeInterval lastPositionSample;
@property (nonatomic) float playbackRate;        // the chosen speed (TBSettings keeps it for the next videos)
@property (nonatomic) BOOL holdingFast;          // a finger held on the picture: 2x until it lets go
@property (nonatomic) BOOL speedMP4;             // iOS 6: the MP4 plays instead of the HLS rendition, for another speed
@property (nonatomic, strong) TBHTTPTask *speedTask;   // fetching that MP4's address
@property (nonatomic) float verifiedLegacyRate;
@property (nonatomic) float rejectedLegacyRate;
@property (nonatomic) BOOL speedLookupFailed;
@property (nonatomic) NSTimeInterval rateProbeStarted;
@property (nonatomic) double rateProbePosition;
@property (nonatomic) NSUInteger rateProbeMisses;
@property (nonatomic) BOOL handedOffPlayback;
@property (nonatomic) BOOL minimizeDragging;
@property (nonatomic) BOOL fullscreenDragging;
@property (nonatomic) CGRect fullscreenStartFrame;
@property (nonatomic) BOOL fullscreenControlsVisible;
@property (nonatomic) BOOL completingMinimizeDrag;
@property (nonatomic, strong) UIImageView *minimizeBackdrop;
@property (nonatomic, strong) UIView *minimizeBar;
@property (nonatomic, strong) UIView *minimizeSurface;
@property (nonatomic) CGRect minimizeStartFrame;
@property (nonatomic) CGRect minimizeTargetFrame;
@property (nonatomic) BOOL minimizeControlsVisible;
@property (nonatomic) BOOL expandingSession;
@property (nonatomic) NSInteger pendingSheet;    // 1 quality, 2 share, 3 rate
@property (nonatomic, strong) NSArray *chapters;         // TBChapter, parsed from the description
@property (nonatomic, strong) TBPlaybackSession *playbackSession;
@property (nonatomic) NSTimeInterval playbackStarted;
@property (nonatomic) BOOL suppressCaptionNotice;
@property (nonatomic, strong) TBPlaybackSession *sessionToAdopt;   // set by initWithSession: before the view loads
@end

@implementation TBWatchViewController

- (instancetype)initWithVideo:(TBVideo *)video
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _video = video;
        _quality = [TBSettings preferredQuality];
        _pendingSeek = -1;
        _playbackRate = [TBSettings playbackRate];
        _wantsToPlay = YES;
        self.wantsFullScreenLayout = YES;
    }
    return self;
}

- (instancetype)initWithSession:(TBPlaybackSession *)session
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _video = session.video;
        _quality = session.quality ?: [TBSettings preferredQuality];
        _pendingSeek = -1;
        _playbackRate = session.chosenRate > 0 ? session.chosenRate : [TBSettings playbackRate];
        _wantsToPlay = session.wantsToPlay;
        self.wantsFullScreenLayout = YES;
        _sessionToAdopt = session;
    }
    return self;
}

- (void)dealloc
{
    [self teardownPlayback];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - View

- (void)loadView
{
    TBWatchInteractionView *view = [[TBWatchInteractionView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    __weak TBWatchViewController *weakSelf = self;
    view.onInteraction = ^(UIView *hit) {
        TBWatchViewController *s = weakSelf;
        if (s.autoplayPanel && hit != s.autoplayPanel && ![hit isDescendantOfView:s.autoplayPanel]) [s cancelAutoplay];
    };
    self.view = view;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    TBTheme *t = [TBTheme shared];
    self.view.backgroundColor = [t backgroundColor];

    self.playerView = [[TBPlayerView alloc] initWithFrame:CGRectZero];
    self.playerView.delegate = self;
    self.playerView.chatButtonHidden = YES;
    self.playerView.isLive = NO;
    self.playerView.playing = YES;
    self.playerView.advancedGesturesEnabled = YES;
    [self.view addSubview:self.playerView];

    self.captionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.captionLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
    self.captionLabel.textColor = [UIColor whiteColor];
    self.captionLabel.font = [UIFont boldSystemFontOfSize:TBIsPad() ? 18 : 14];
    self.captionLabel.textAlignment = UITextAlignmentCenter;
    self.captionLabel.numberOfLines = 3;
    self.captionLabel.layer.cornerRadius = 4;
    self.captionLabel.hidden = YES;
    self.captionLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.captionLabel];

    self.skipLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.skipLabel.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
    self.skipLabel.textColor = [UIColor whiteColor];
    self.skipLabel.font = [UIFont boldSystemFontOfSize:12];
    self.skipLabel.textAlignment = UITextAlignmentCenter;
    self.skipLabel.layer.cornerRadius = 4;
    self.skipLabel.hidden = YES;
    self.skipLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.skipLabel];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];

    [self.view addSubview:self.tableView];
    self.relatedTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.relatedTable.dataSource = self;
    self.relatedTable.delegate = self;
    self.relatedTable.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    self.relatedTable.hidden = YES;
    [self.view addSubview:self.relatedTable];
    [self applyTheme];

    if (!self.sessionToAdopt) {
        NSError *audioError = nil;
        [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:&audioError];
        [[AVAudioSession sharedInstance] setActive:YES error:NULL];
    }

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(didEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(willEnterForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
    [nc addObserver:self selector:@selector(restoreVideoSurface) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(statusBarFrameChanged) name:UIApplicationDidChangeStatusBarFrameNotification object:nil];
    [nc addObserver:self selector:@selector(themeChanged) name:TBThemeDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(libraryChanged) name:TBLibraryDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(imageLoaded:) name:TBImageDidLoadNotification object:nil];
    [nc addObserver:self selector:@selector(settingsChanged) name:TBSettingsDidChangeNotification object:nil];

    self.tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    if (self.sessionToAdopt) {
        self.playerView.title = self.video.title ?: @"";
        self.playerView.subtitle = self.video.channelName ?: @"";
        self.playerView.isLive = NO;
        self.playerView.minimizeButtonHidden = YES;
        [self.playerView showControls:NO animated:NO];
        self.tableView.alpha = 0;
        self.relatedTable.alpha = 0;
    } else {
        [self startWithVideo:self.video];
        if (self.playlistToAttach) { [self attachPlaylist:self.playlistToAttach]; self.playlistToAttach = nil; }
    }
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    self.watchVisible = YES;
    self.playerView.statsView.hidden = NO;
    [self.view setNeedsLayout];
    [[UIApplication sharedApplication] setStatusBarStyle:UIStatusBarStyleBlackOpaque animated:animated];
    [self updateStatusBar];
    [self updateIdleTimer];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [[UIApplication sharedApplication] beginReceivingRemoteControlEvents];
    [self becomeFirstResponder];
    if (!self.sessionToAdopt) [self restoreVideoSurface];
    [self.playerView startVolumeObservation];
    if (self.sessionToAdopt && !self.expandingSession) {
        self.view.userInteractionEnabled = NO;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
        self.expandingSession = YES;
        self.tableView.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height * 0.35);
        self.relatedTable.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height * 0.35);
        TBPlaybackSession *session = self.sessionToAdopt;
        __weak TBWatchViewController *weakSelf = self;
        [[TBMiniPlayer shared] animateExpansionOfSession:session toView:self.playerView animations:^{
            weakSelf.tableView.transform = CGAffineTransformIdentity;
            weakSelf.relatedTable.transform = CGAffineTransformIdentity;
            weakSelf.tableView.alpha = 1;
            weakSelf.relatedTable.alpha = 1;
        } completion:^{
            TBWatchViewController *s = weakSelf;
            if (!s || s.sessionToAdopt != session) return;
            s.sessionToAdopt = nil;
            s.expandingSession = NO;
            [s adoptSession:session];
            [s.view setNeedsLayout];
            [s.playerView showControlsBriefly];
            s.view.userInteractionEnabled = YES;
        }];
        return;
    }
    if (self.wantsToPlay && self.itemReady && !self.ended && self.player.rate < 0.01f) [self resumePlayback];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [self cancelFullscreenDrag];
    self.watchVisible = NO;
    self.playerView.statsView.hidden = YES;
    [self resetPanelTransition];
    [self.commentsPanel hideInlinePanel];
    self.commentsContainer.hidden = YES;
    [self cancelAutoplay];
    [self.playerView stopVolumeObservation];
    [[UIApplication sharedApplication] setStatusBarHidden:NO withAnimation:UIStatusBarAnimationNone];
    [[UIApplication sharedApplication] setStatusBarStyle:[[TBTheme shared] statusBarStyle] animated:animated];
    [TBUtils setScreenAwake:NO];
    [self resignFirstResponder];
}

- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation { return TBIsPad() || orientation != UIInterfaceOrientationPortraitUpsideDown; }
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return TBIsPad() ? UIInterfaceOrientationMaskAll : UIInterfaceOrientationMaskAllButUpsideDown; }

- (void)willAnimateRotationToInterfaceOrientation:(UIInterfaceOrientation)orientation duration:(NSTimeInterval)duration
{
    [super willAnimateRotationToInterfaceOrientation:orientation duration:duration];
    [self cancelFullscreenDrag];
    [self resetPanelTransition];
    [self cancelAutoplay];
    if (self.minimizeDragging && !self.completingMinimizeDrag) [self resetMinimizeDrag];
    [self updateStatusBar];
    [self restoreVideoSurface];
    [self.view setNeedsLayout];
}

- (BOOL)videoFillsScreen
{
    // full screen by choice, or a phone turned on its side
    return self.fullscreen || (!TBIsPad() && !self.suppressLandscapeFullscreen && UIInterfaceOrientationIsLandscape(self.interfaceOrientation));
}

- (void)updateStatusBar
{
    [[UIApplication sharedApplication] setStatusBarHidden:[self videoFillsScreen] withAnimation:UIStatusBarAnimationFade];
    TBModernStatusBarChanged(self);   // iOS 7+ asks prefersStatusBarHidden instead
}

- (void)statusBarFrameChanged { [self.view setNeedsLayout]; }

// iOS 7 and newer (never called on iOS 6)
- (BOOL)prefersStatusBarHidden { return [self videoFillsScreen]; }
- (UIStatusBarStyle)preferredStatusBarStyle { return TBModernStatusBarStyle(UIStatusBarStyleBlackOpaque); }

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    if (self.minimizeDragging || self.fullscreenDragging) return;
    if (self.expandingSession) return;
    CGRect b = self.view.bounds;
    if (UIInterfaceOrientationIsPortrait(self.interfaceOrientation)) self.suppressLandscapeFullscreen = NO;
    BOOL fills = [self videoFillsScreen];
    if (self.playerView.fullscreen != fills) self.playerView.fullscreen = fills;
    UIEdgeInsets safe = TBSafeAreaInsets(self.view);   // the notch and the home indicator (iOS 11+), else zero
    // the status bar (20 on iOS 6), or the notch on iOS 11+ (also when the status bar is hidden)
    CGRect statusFrame = [UIApplication sharedApplication].statusBarFrame;
    CGFloat legacyInset = fills ? 0 : MAX(20, MIN(statusFrame.size.width, statusFrame.size.height));
    CGFloat statusBar = TBModernTopInset(self.view, legacyInset);
    if (!fills && self.view.window && safe.top == 0 && ![UIApplication sharedApplication].statusBarHidden) {
        CGRect inWindow = [self.view.window convertRect:statusFrame fromWindow:nil];
        CGRect overlap = CGRectIntersection(b, [self.view convertRect:inWindow fromView:self.view.window]);
        if (!CGRectIsNull(overlap) && CGRectGetMinY(overlap) <= CGRectGetMinY(b) + 1) statusBar = overlap.size.height;
    }
    BOOL split = !fills && TBIsPad() && b.size.width > b.size.height && ![TBSettings cinemaMode];
    BOOL changed = self.splitLayout != split;
    self.splitLayout = split;
    CGRect watchFrame = TBWatchVideoFrame(b, statusBar, [TBSettings cinemaMode]);
    CGFloat leftWidth = watchFrame.size.width;
    CGFloat oldWidth = self.tableView.bounds.size.width;
    CGRect playerFrame;
    if (fills) {
        playerFrame = b;
        self.playerView.safeInsets = UIEdgeInsetsMake(0, safe.left, safe.bottom, safe.right);
    } else {
        playerFrame = watchFrame;
        self.playerView.safeInsets = UIEdgeInsetsMake(0, safe.left, 0, safe.right);
    }
    self.playerView.frame = playerFrame;
    self.playerView.topInset = fills ? statusBar : 0;
    self.tableView.frame = CGRectMake(0, CGRectGetMaxY(playerFrame), leftWidth, MAX(0, b.size.height - CGRectGetMaxY(playerFrame)));
    self.tableView.hidden = fills || (self.commentsExpanded && self.panelContent.userInteractionEnabled);
    if (self.commentsContainer) {
        self.commentsContainer.frame = self.tableView.frame;
        CGRect room = self.commentsContainer.bounds;
        self.panelContent.bounds = room;
        self.panelContent.center = CGPointMake(CGRectGetMidX(room), CGRectGetMidY(room));
        UIView *header = self.chaptersHeader ?: self.commentsPanel.inlineNavigationView;
        UIView *content = self.chaptersPanel ? self.chaptersPanel.view : self.commentsPanel.view;
        header.frame = CGRectMake(0, 0, room.size.width, 40);
        content.frame = CGRectMake(0, 40, room.size.width, MAX(0, room.size.height - 40));
        BOOL visible = self.commentsExpanded && !fills && self.watchVisible;
        if (self.panelContent.userInteractionEnabled && visible != !self.commentsContainer.hidden) {
            self.commentsContainer.hidden = !visible;
            if (visible) [self.commentsPanel showInlinePanel];
            else [self.commentsPanel hideInlinePanel];
        }
    }
    self.relatedTable.hidden = !split;
    [self updateRelatedFooter];
    self.relatedTable.frame = CGRectMake(leftWidth, statusBar, MAX(0, b.size.width - leftWidth), MAX(0, b.size.height - statusBar));
    if (changed || (!fills && fabs(oldWidth - leftWidth) > 0.5)) [self reloadWatchTables];
    [self layoutOverlays];
    if (self.autoplayPanel) {
        if (self.autoplayPanel.bounds.size.width > self.playerView.bounds.size.width - 8) [self cancelAutoplay];
        else self.autoplayPanel.center = self.playerView.center;
    }
}

- (void)layoutOverlays
{
    CGRect pf = self.playerView.frame;
    UIEdgeInsets safe = self.playerView.safeInsets;
    CGFloat w = MIN(pf.size.width - 40, 640);
    CGSize s = [self.captionLabel.text sizeWithFont:self.captionLabel.font constrainedToSize:CGSizeMake(w - 16, 120) lineBreakMode:UILineBreakModeWordWrap];
    CGFloat lift = (self.playerView.controlsVisible ? ([TBSettings centeredControls] ? 76 : 54) : 14) + safe.bottom;
    self.captionLabel.frame = CGRectMake(floor((pf.size.width - s.width - 16) / 2), CGRectGetMaxY(pf) - lift - s.height - 8, ceil(s.width) + 16, ceil(s.height) + 8);
    self.skipLabel.frame = CGRectMake(pf.size.width - safe.right - 12 - 190, pf.origin.y + self.playerView.topInset + 50, 190, 24);
}

- (void)installPanel:(UIViewController *)controller header:(UIView *)header
{
    self.commentsContainer = [[UIView alloc] initWithFrame:self.tableView.frame];
    self.commentsContainer.clipsToBounds = YES;
    self.commentsContainer.hidden = YES;
    self.panelContent = [[UIView alloc] initWithFrame:self.commentsContainer.bounds];
    self.panelContent.backgroundColor = [[TBTheme shared] cardColor];
    [self.commentsContainer addSubview:self.panelContent];
    [self addChildViewController:controller];
    [self.panelContent addSubview:controller.view];
    [self.panelContent addSubview:header];
    [self.view insertSubview:self.commentsContainer aboveSubview:self.tableView];
    [controller didMoveToParentViewController:self];
}

- (void)resetPanelTransition
{
    if (!self.panelContent) return;
    self.panelTransition++;
    [self.panelContent.layer removeAllAnimations];
    self.panelContent.transform = CGAffineTransformIdentity;
    self.panelContent.userInteractionEnabled = self.tableView.userInteractionEnabled = YES;
    [self.commentsPanel resetReplyTransition];
    [self.view setNeedsLayout];
}

- (void)animateCommentsVisible:(BOOL)visible
{
    UIView *panel = self.panelContent;
    if (!panel) return;
    NSUInteger transition = ++self.panelTransition;
    self.commentsExpanded = visible;
    if (visible) {
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    }
    self.tableView.hidden = NO;
    panel.userInteractionEnabled = self.tableView.userInteractionEnabled = NO;
    CGAffineTransform down = CGAffineTransformMakeTranslation(0, panel.bounds.size.height);
    if (visible) panel.transform = down;
    [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        panel.transform = visible ? CGAffineTransformIdentity : down;
    } completion:^(BOOL finished) {
        if (transition != self.panelTransition || panel != self.panelContent) return;
        if (!visible) {
            self.commentsContainer.hidden = YES;
            [self.commentsPanel hideInlinePanel];
        }
        panel.transform = CGAffineTransformIdentity;
        panel.userInteractionEnabled = self.tableView.userInteractionEnabled = YES;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
        if (!visible && self.chaptersPanel) [self detachCommentsPanel];
    }];
}

- (void)detachCommentsPanel
{
    UIViewController *controller = self.chaptersPanel ? (UIViewController *)self.chaptersPanel : self.commentsPanel;
    if (!controller) return;
    [self resetPanelTransition];
    [self.commentsPanel hideInlinePanel];
    [controller willMoveToParentViewController:nil];
    [self.commentsContainer removeFromSuperview];
    [controller.view removeFromSuperview];
    [controller removeFromParentViewController];
    self.commentsContainer = nil;
    self.panelContent = nil;
    self.commentsPanel = nil;
    self.chaptersPanel = nil;
    self.chaptersHeader = nil;
    self.commentsExpanded = NO;
    self.tableView.hidden = [self videoFillsScreen];
}

- (void)reloadWatchTables
{
    [self.tableView reloadData];
    [self.relatedTable reloadData];
}

- (void)applyTheme
{
    TBTheme *t = [TBTheme shared];
    self.view.backgroundColor = [UIColor blackColor];
    [t applyToTableView:self.tableView];
    self.tableView.backgroundColor = [t cardColor];
    [t applyToTableView:self.relatedTable];
    self.relatedTable.backgroundColor = [t cardColor];
    [self reloadWatchTables];
}

- (void)themeChanged { [self applyTheme]; }
- (void)libraryChanged { [self reloadWatchTables]; }
- (void)settingsChanged { if (![self.sponsorCategories isEqualToArray:[TBSettings sponsorBlockCategories]]) [self loadSponsorSegments]; if (![TBSettings autoplayNext]) [self cancelAutoplay]; [self.playerView reloadGestureSettings]; [self.view setNeedsLayout]; [self reloadWatchTables]; [self updateIdleTimer]; }

- (void)imageLoaded:(NSNotification *)note
{
    // (avatars arrive after the rows were drawn)
}

- (void)restoreAfterPageDismissal
{
    if (!self.isViewLoaded || !self.view.window || self.presentedViewController) return;
    self.watchVisible = YES;
    [self updateStatusBar];
    [self restoreVideoSurface];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
}

- (void)restoreVideoSurface
{
    if (self.inBackground || self.minimizeDragging || self.sessionToAdopt || !self.isViewLoaded || !self.view.window) return;
    // Foreground/rotation may recreate the render surface while the audio session keeps playing.
    if (self.playerView.player != self.player) self.playerView.player=self.player;
    [self.playerView setNeedsLayout];
    [self updateIdleTimer];
}

- (void)updateIdleTimer
{
    BOOL active = self.watchVisible && !self.inBackground && self.wantsToPlay && !self.ended &&
        self.itemReady && self.player.rate > 0 && !self.playerView.retryHandler;
    [TBUtils setScreenAwake:active && [TBSettings keepScreenOn]];
}

#pragma mark - Loading

- (void)startWithVideo:(TBVideo *)video
{
    if (self.view.window && !self.inBackground) [self.playerView startVolumeObservation];
    [[TBMiniPlayer shared] dismiss];   // a fresh video replaces anything still floating in the mini player
    self.video = video;
    [self.playbackSession cancelRequests];
    self.playbackSession = [[TBPlaybackSession alloc] init];
    [self setStatsVisible:NO];
    self.playbackSession.video = video;
    self.suppressCaptionNotice = NO;
    self.playbackStarted = [NSDate timeIntervalSinceReferenceDate];
    [self updateNowPlaying];
    self.relatedVisible = 0;
    self.relatedRetryAfter = 0;
    self.manualMP4 = NO;
    self.loopVideo = NO;
    self.loopingSeek = NO;
    self.audioSwitchPending = NO;
    self.previousAudioChoice = nil;
    self.playerView.zoomMode = 0;
    self.source = nil;
    [self.channelTask cancel]; self.channelTask = nil;
    self.requestedChannelId = nil;
    self.previouslyLiveRecording = NO;
    self.failedSelections = [NSMutableSet set];
    self.automaticReloads = 0;
    self.playerView.title = video.title ?: @"";
    self.playerView.subtitle = video.channelName ?: @"";
    self.playerView.isLive = video.isLive;
    self.playerView.qualityTitle = @"";
    self.rating = nil;
    self.playerView.statusText = @"";
    self.playerView.minimizeButtonHidden = YES;
    [self updateSpeedTitle];
    self.info = nil;
    self.votes = nil;
    self.sponsorSegments = nil;
    self.sponsorCategories = nil;
    [self.playerView showSponsorSegments:nil];
    [self.playerView setProgress:0 duration:video.lengthSeconds position:0];
    self.captionCues = nil;
    self.captionTrack = nil;
    self.captionsInfoFetched = NO;
    self.captionLabel.hidden = YES;
    self.descriptionExpanded = NO;
    [self detachCommentsPanel];
    self.lastSkippedEnd = -1;
    self.chapters = nil;
    [self.playerView setChapterFractions:nil titles:nil];
    [self reloadWatchTables];
    [self.tableView setContentOffset:CGPointZero animated:NO];
    [self.relatedTable setContentOffset:CGPointZero animated:NO];
    [self updateIdleTimer];
    [self startPlayback];
    [self loadInfo];
    [[TBLibrary shared] addToHistory:video];
}

- (void)loadVideo:(TBVideo *)video
{
    if (!video.videoId.length) return;
    [self teardownPlayback];
    self.wantsToPlay = YES;
    self.ended = NO;
    self.holdingFast = NO;
    self.pendingSeek = -1;
    self.tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [self startWithVideo:video];
}

- (void)loadInfo
{
    NSString *videoId = self.video.videoId;
    __weak TBWatchViewController *weakSelf = self;
    TBPlaybackSession *session = self.playbackSession;
    session.onInfo = ^(TBWatchInfo *info) {
        TBWatchViewController *s = weakSelf;
        if (!s || ![s.video.videoId isEqualToString:videoId]) return;
        s.infoTask = nil;
        if (!info) return;
        if (s.info != info && s.relatedTask) {
            [s.relatedTask cancel];
            s.relatedTask = nil;
            [s updateRelatedFooter];
        }
        TBChannel *previous = s.info.channel;
        if ([previous.channelId isEqualToString:info.channel.channelId]) {
            if (!info.channel.subscribersText.length) info.channel.subscribersText = previous.subscribersText;
            if (!info.channel.avatarURL.length) info.channel.avatarURL = previous.avatarURL;
        }
        s.info = info;
        [[TBLibrary shared] fillCachedVideoDates:info.related];
        s.relatedVisible = s.playbackSession.relatedVisible;
        if (info.dateText.length && !s.video.publishedAt && !s.video.publishedText.length) s.video.publishedText = info.dateText;
        if (info.title.length && !s.video.title.length) { s.video.title = info.title; s.playerView.title = info.title; }
        [s refreshWatchChannel];
        [[TBLibrary shared] updateDetailsOf:s.video];
        [s reloadWatchTables];
        [s updateChapters];
        [s updateNowPlaying];
    };
    if (session.watchInfo) session.onInfo(session.watchInfo);
    else [session fetchWatchInfo];
    self.infoTask = session.infoTask;
    [self.votesTask cancel];
    if ([TBSettings showDislikes]) {
        self.votesTask = [TBReturnDislike votesForVideo:videoId completion:^(TBVotes *votes, NSError *error) {
            TBWatchViewController *s = weakSelf;
            if (!s || ![s.video.videoId isEqualToString:videoId]) return;
            s.votesTask = nil;
            s.votes = votes;
            [s reloadWatchTables];
        }];
    }
    [self.ratingTask cancel];
    self.rating = nil;
    if ([[TBAccount shared] isSignedIn]) {
        self.ratingTask = [[TBAccount shared] ratingOfVideo:videoId completion:^(NSString *rating, NSError *error) {
            TBWatchViewController *s = weakSelf;
            if (!s || ![s.video.videoId isEqualToString:videoId]) return;
            s.ratingTask = nil;
            if (rating) { s.rating = rating; [s reloadWatchTables]; }
        }];
    }
    [self loadSponsorSegments];
}

- (void)loadSponsorSegments
{
    [self.sponsorTask cancel];
    self.sponsorTask = nil;
    self.sponsorCategories = [TBSettings sponsorBlockCategories];
    self.sponsorSegments = nil;
    [self.playerView showSponsorSegments:nil];
    NSString *videoId = self.video.videoId;
    if (!videoId.length || !self.sponsorCategories.count) return;
    NSArray *categories = self.sponsorCategories;
    __weak TBWatchViewController *weakSelf = self;
    self.sponsorTask = [TBSponsorBlock segmentsForVideo:videoId completion:^(NSArray *segments, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || ![s.video.videoId isEqualToString:videoId]) return;
        if (s.sponsorCategories != categories) return;
        s.sponsorTask = nil;
        s.sponsorSegments = segments;
        [s.playerView showSponsorSegments:segments];
        if (error) TBPlaybackLog(@"SponsorBlock: %@", error.localizedDescription);
        else TBPlaybackLog(@"SponsorBlock: %lu segments for %@", (unsigned long)segments.count, videoId);
    }];
}

- (void)refreshWatchChannel
{
    TBChannel *owner = self.info.channel;
    TBPlayerInfo *playerInfo = self.source.info;
    NSString *channelId = playerInfo.channelId.length ? playerInfo.channelId : (owner.channelId.length ? owner.channelId : self.video.channelId);
    if (![channelId hasPrefix:@"UC"]) {
        if (!self.video.channelName.length) self.video.channelName = playerInfo.author ?: owner.title;
        self.playerView.subtitle = self.video.channelName;
        return;
    }
    BOOL sameOwner = [owner.channelId isEqualToString:channelId];
    BOOL sameVideoChannel = [self.video.channelId isEqualToString:channelId];
    TBChannel *channel = sameOwner ? owner : [[TBChannel alloc] init];
    channel.channelId = channelId;
    if (!channel.title.length) {
        if (sameVideoChannel && self.video.channelAvatarURL.length && [self.requestedChannelId isEqualToString:channelId]) channel.title = self.video.channelName;
        else if (playerInfo.author.length) channel.title = playerInfo.author;
        else if (sameVideoChannel) channel.title = self.video.channelName;
    }
    if (!channel.avatarURL.length && sameVideoChannel) channel.avatarURL = self.video.channelAvatarURL;
    self.info.channel = channel;
    self.commentsPanel.creator = channel;
    self.video.channelId = channelId;
    self.video.channelName = channel.title ?: @"";
    self.video.channelAvatarURL = channel.avatarURL;
    self.playerView.subtitle = self.video.channelName;
    if (!self.info || (channel.avatarURL.length && channel.subscribersText.length) ||
        [self.requestedChannelId isEqualToString:channelId]) return;
    [self.channelTask cancel];
    self.requestedChannelId = channelId;
    NSString *videoId = self.video.videoId;
    __weak TBWatchViewController *weakSelf = self;
    self.channelTask = [TBInnertube channel:channelId params:nil completion:^(TBChannel *details, NSArray *items, NSString *continuation, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || ![s.video.videoId isEqualToString:videoId] || ![s.video.channelId isEqualToString:channelId] || ![s.requestedChannelId isEqualToString:channelId]) return;
        s.channelTask = nil;
        if (![details.channelId isEqualToString:channelId]) return;
        TBChannel *current = s.info.channel;
        if (![current.channelId isEqualToString:channelId]) return;
        if (!current.title.length) current.title = details.title;
        if (!current.avatarURL.length) current.avatarURL = details.avatarURL;
        if (!current.subscribersText.length) current.subscribersText = details.subscribersText;
        s.video.channelName = current.title ?: s.video.channelName;
        s.video.channelAvatarURL = current.avatarURL;
        s.commentsPanel.creator = current;
        s.playerView.subtitle = s.video.channelName;
        [[TBLibrary shared] updateDetailsOf:s.video];
        [s reloadWatchTables];
    }];
}

#pragma mark - Playback

- (void)startPlayback
{
    [self.recordingRetryTimer invalidate]; self.recordingRetryTimer = nil;
    [self.speedTask cancel]; self.speedTask = nil;
    self.speedMP4 = NO;
    self.verifiedLegacyRate = 0;
    self.rejectedLegacyRate = 0;
    self.speedLookupFailed = NO;
    [self resetRateProbe];
    self.ended = NO;
    self.itemReady = NO;
    self.loopingSeek = NO;
    self.playerView.minimizeButtonHidden = NO;
    self.playerView.replay = NO;
    self.playerView.retryHandler = nil;
    [self.playerView showMessage:nil retryTitle:nil];
    self.playerView.controlsLocked = NO;
    self.playerView.playing = self.wantsToPlay;
    [self.playerView setBuffering:YES];
    BOOL recording = self.waitingForRecording || self.previouslyLiveRecording;
    if (self.waitingForRecording) self.recordingAttempts++;
    self.playbackSession.recording = recording;
    [self bindPlaybackRequest];
    [self.playbackSession resolveSourceExcluding:self.failedSelections];
    self.loadTask = self.playbackSession.sourceTask;
}

- (void)bindPlaybackRequest
{
    NSString *videoId = self.video.videoId;
    __weak TBWatchViewController *weakSelf = self;
    self.playbackSession.onSource = ^(TBPlaybackSource *source, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || ![s.video.videoId isEqualToString:videoId]) return;
        s.loadTask = nil;
        if (s.waitingForRecording && (!source || source.isLive || error)) { [s recordingUnavailable:error]; return; }
        if (error || !source) { [s failWithError:error]; return; }
        s.waitingForRecording = NO;
        s.source = source;
        s.archiveRenditionRetries = 0;
        if (source.info.liveBroadcastEnded) s.previouslyLiveRecording = YES;
        BOOL wasLive = s.video.isLive;
        TBPlayerInfo *info = source.info;
        if (info.title.length) { s.video.title = info.title; s.playerView.title = info.title; }
        if (info.publishDate.length && !s.video.publishedAt) s.video.publishedText = info.publishDate;
        [s refreshWatchChannel];
        if (info.lengthSeconds > 0) {
            s.video.lengthSeconds = info.lengthSeconds;
            if (!source.isLive) s.video.lengthText = [TBUtils formatDuration:info.lengthSeconds];
        }
        s.video.isLive = source.isLive;
        s.playerView.isLive = source.isLive;
        s.playerView.minimizeButtonHidden = NO;
        if (wasLive && !source.isLive) {
            s.playerView.statusText = @"";
            if (s.pendingSeek < 0) s.pendingSeek = 0;
            s.playbackSession.watchInfo = nil;
            [s loadInfo];
        }
        [s updateSpeedTitle];
        [[TBLibrary shared] updateDetailsOf:s.video];
        [s reloadWatchTables];
        [s updateChapters];
        if (!source.isLive && s.pendingSeek < 0) {
            NSTimeInterval resume = [TBSettings resumePositionForVideo:videoId];
            if (resume <= 0 && s.video.position > 10) resume = s.video.position;
            if (resume <= 0 && info.resumePosition > 10) resume = info.resumePosition;
            if (resume > 10 && (info.lengthSeconds <= 0 || resume < info.lengthSeconds - 20)) s.pendingSeek = resume;
        }
        [s loadCaptions];
        // Use an already available progressive rendition for legacy speeds when needed.
        s.speedMP4 = source.progressiveURL.length && [s rateNeedsMP4:s.playbackRate];
        [s updateSpeedTitle];
        [s playSource];
    };
}

- (void)recordingUnavailable:(NSError *)error
{
    NSString *message = L(@"The live stream has ended. Its recording may still be processing.");
    [self.playerView setBuffering:NO];
    if (self.recordingAttempts < TBMaxRecordingAttempts) {
        [self.playerView showMessage:message retryTitle:nil];
        self.recordingRetryTimer = [NSTimer scheduledTimerWithTimeInterval:TBRecordingRetryDelay target:self selector:@selector(retryRecording:) userInfo:nil repeats:NO];
    } else {
        self.ended = YES;
        [self failWithError:error ?: TBMakeError(TBErrorOffline, message)];
    }
}

- (void)retryRecording:(NSTimer *)timer
{
    if (timer != self.recordingRetryTimer) return;
    [self startPlayback];
}

- (void)playSource
{
    TBVariant *chosen = nil;
    NSString *title = nil;
    TBMediaProxy *proxy = [TBMediaProxy shared];
    if (self.manualMP4 && (self.source.progressiveHeight != 360 || !self.source.progressiveURL.length || self.source.audioChoice)) self.manualMP4 = NO;
    self.speedMP4 = !self.source.audioChoice && self.source.progressiveURL.length && (self.manualMP4 || [self rateNeedsMP4:self.playbackRate]);
    NSURL *url = [TBPlayback playerURLForSource:self.source quality:self.quality progressive:self.speedMP4 chosen:&chosen title:&title];
    if (!url && self.source.hasHLS && !self.source.audioChoice && !self.quality.intValue &&
        ![TBPlayback variantFrom:[self.source availableVariants] forQuality:self.quality]) {
        [self handlePlaybackFailure:TBMakeError(TBErrorAPI, L(@"No compatible video quality is available."))];
        return;
    }
    if (!url && (self.audioSwitchPending || self.source.audioChoice)) { [self handlePlaybackFailure:TBMakeError(TBErrorNetwork, L(@"Audio track unavailable."))]; return; }
    if (!url) { [self failWithError:TBMakeError(TBErrorNetwork, L(@"The local video proxy could not start."))]; return; }
    self.currentVariant = chosen;
    self.proxyGeneration = proxy.generation;
    [self updateQualityTitle];
    [self updateSpeedTitle];
    NSMutableArray *names = [NSMutableArray array];
    for (TBVariant *v in self.source.variants) [names addObject:[v title]];
    TBPlaybackLog(@"Playing %@: %@ (%@) renditions: %@ audio: %lu", self.video.videoId, title, self.speedMP4 ? @"MP4 for the speed" : (self.source.isRemuxed ? @"DASH remux" : (self.source.hasHLS ? @"HLS" : @"MP4")),
          names.count ? [names componentsJoinedByString:@", "] : @"-", (unsigned long)self.source.audioRenditions.count);
    if (self.source.info) {
        [TBInnertube reportPlayback:self.source.info];
    }
    [self loadItem:[AVPlayerItem playerItemWithURL:url]];
    if (!self.speedMP4 && [self rateNeedsMP4:self.playbackRate]) [self fetchProgressiveForSpeed];
}

- (void)observeItem:(AVPlayerItem *)item
{
    [item addObserver:self forKeyPath:@"status" options:0 context:TBStatusContext];
    [item addObserver:self forKeyPath:@"playbackBufferEmpty" options:0 context:TBBufferEmptyContext];
    [item addObserver:self forKeyPath:@"playbackLikelyToKeepUp" options:0 context:TBKeepUpContext];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(itemDidPlayToEnd:) name:AVPlayerItemDidPlayToEndTimeNotification object:item];
    [nc addObserver:self selector:@selector(itemFailed:) name:AVPlayerItemFailedToPlayToEndTimeNotification object:item];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    if (&AVPlayerItemPlaybackStalledNotification != NULL) [nc addObserver:self selector:@selector(itemStalled:) name:AVPlayerItemPlaybackStalledNotification object:item];
#pragma clang diagnostic pop
}

- (void)loadItem:(AVPlayerItem *)item
{
    [self detachItem];
    self.loopingSeek = NO;
    self.itemReady = NO;
    self.playerView.minimizeButtonHidden = NO;
    self.holdingFast = NO;
    if (!self.playbackSession.rebuiltForRestart) self.verifiedLegacyRate = 0;
    [self resetRateProbe];
    [self updateSpeedTitle];
    // iOS 7 and newer: time stretching for a faster or slower video (TimeDomain on older 32-bit CPUs for instant rate
    // changes; Spectral on newer devices); iOS 6 has no choice here and keeps the voice's pitch by itself
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    if ([item respondsToSelector:@selector(setAudioTimePitchAlgorithm:)]) {
        item.audioTimePitchAlgorithm = [TBUtils deviceIsOldGeneration] ? @"TimeDomain" : @"Spectral";
    }
#pragma clang diagnostic pop
    self.item = item;
    [self observeItem:item];
    if (!self.player) {
        self.player = [AVPlayer playerWithPlayerItem:item];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
        if ([self.player respondsToSelector:@selector(setAllowsExternalPlayback:)]) self.player.allowsExternalPlayback = NO;
        else self.player.allowsAirPlayVideo = NO;
#pragma clang diagnostic pop   // (the proxy lives on this device only)
        self.playerView.player = self.player;
    } else {
        [self.player replaceCurrentItemWithPlayerItem:item];
        if (!self.inBackground) self.playerView.player = self.player;
    }
    self.lastProgressTime = [NSDate timeIntervalSinceReferenceDate];
    self.lastPosition = -1;
    self.lastPositionSample = 0;
    [self.playerView setBuffering:YES];
    self.playerView.playing = self.wantsToPlay;
    self.playerView.controlsLocked = !self.wantsToPlay;
    if (self.wantsToPlay) {
        [self resumePlayback];
    }
}

#pragma mark - Speed

// iOS 5–6 requires a progressive MP4 for faster playback. Verify that the ready file actually
// advances at the requested rate before advertising support for it.

// YES when the item playing (or about to play) can run at this rate
- (BOOL)itemTakesRate:(float)rate
{
    if (fabsf(rate - 1.0f) < 0.01f) return YES;
    if (self.source.isLive || self.video.isLive) return NO;
    if (TBModernIOS()) return YES;
    if (fabsf(self.rejectedLegacyRate - rate) < 0.01f) return NO;
    return self.speedMP4 || ![self rateNeedsMP4:rate];
}

// YES when the chosen rate needs the MP4 instead of the HLS rendition (iOS 6)
- (BOOL)rateNeedsMP4:(float)rate
{
    if (TBModernIOS() || self.source.isLive || !self.source.variants.count || fabsf(rate - 1.0f) < 0.01f) return NO;
    if (rate < 1.0f) return !TBIsIOS6();
    return YES;
}

// The chosen speed if the item can play it (else 1x, e.g. while the MP4 is still being fetched)
- (float)appliedRate
{
    float rate = self.playbackRate > 0.01f ? self.playbackRate : 1.0f;
    return [self itemTakesRate:rate] ? rate : 1.0f;
}

// The speed the player should run at now: 2x while a finger is held on the picture, else the applied one
- (float)effectiveRate
{
    if (self.holdingFast) return 2.0f;
    return [self appliedRate];
}

// Starts (or keeps) the player going at the effective speed. Every "play" goes through here: [AVPlayer play] sets the
// rate back to 1x, which made a chosen speed silently fall back to normal after a pause, a stall or the background.
- (void)resumePlayback
{
    if (!self.wantsToPlay || self.loopingSeek) return;
    if (self.playbackSession.restartStarted && (self.player.rate > 0 || ![self.playbackSession canResumeRestart])) return;
    float rate = self.itemReady ? [self effectiveRate] : 1.0f;
    if (fabsf(rate - 1.0f) > 0.01f || fabsf(self.player.rate - 1.0f) > 0.01f) self.player.rate = rate;
    else [self.player play];
}

// A new speed (chosen, or a hold starting / ending) for a video that is playing: applied at once
- (void)applyRate
{
    [self updateSpeedTitle];
    if (self.wantsToPlay && self.itemReady && !self.ended) [self resumePlayback];
}

- (void)updateSpeedTitle
{
    BOOL live = self.source ? self.source.isLive : self.video.isLive;
    float rate = [self appliedRate];
    if (!TBModernIOS() && rate > 1.0f &&
        self.verifiedLegacyRate < rate - 0.01f) rate = 1.0f;
    self.playerView.speedTitle = live ? @"" : [NSString stringWithFormat:@"%g×", rate];
}

- (void)resetRateProbe
{
    self.rateProbeStarted = 0;
    self.rateProbeMisses = 0;
}

- (void)checkLegacyRateAtPosition:(double)position
{
    float target = self.playbackRate;
    if (TBModernIOS() || self.source.isLive || (self.source.hasHLS && !self.speedMP4) || target <= 1.0f ||
        !self.itemReady || !self.wantsToPlay || self.ended || self.holdingFast || ![self itemTakesRate:target] ||
        self.pendingSeek >= 0 || (self.inBackground && ![TBSettings backgroundAudio])) {
        [self resetRateProbe];
        return;
    }
    if (self.verifiedLegacyRate >= target - 0.01f && fabsf(self.player.rate - target) < 0.01f) return;
    NSTimeInterval now = CACurrentMediaTime();
    if (!self.rateProbeStarted) {
        self.rateProbeStarted = now;
        self.rateProbePosition = position;
        return;
    }
    NSTimeInterval elapsed = now - self.rateProbeStarted;
    if (elapsed < 2.0) return;
    double advance = position - self.rateProbePosition;
    self.rateProbeStarted = now;
    self.rateProbePosition = position;
    // Ignore gaps in the timer and discontinuities such as seeks or skipped sponsor segments.
    if (elapsed > 5 || advance < 0 || advance > target * elapsed + 1.0) {
        self.rateProbeMisses = 0;
        return;
    }
    double observed = advance / elapsed;
    if (observed >= target - MAX(0.08, target * 0.08)) {
        self.verifiedLegacyRate = MAX(self.verifiedLegacyRate, target);
        [self resetRateProbe];
        [self updateSpeedTitle];
        return;
    }
    if ((self.item.playbackBufferEmpty || !self.item.playbackLikelyToKeepUp) && observed < 0.85) {
        self.rateProbeMisses = 0;
        return;
    }
    if (++self.rateProbeMisses < 2) return;
    TBPlaybackLog(@"Speed %g×: MP4 advancing at %.2f×", target, observed);
    [self rejectLegacyRate];
}

- (void)rejectLegacyRate
{
    self.verifiedLegacyRate = 0;
    self.rejectedLegacyRate = self.playbackRate;
    [self resetRateProbe];
    [self applyRate];
    [TBUtils alertWithTitle:L(@"Speed") message:L(@"This stream cannot play at that speed. Playback continues at 1×.")];
}

- (void)showSpeedUnavailable
{
    [TBUtils alertWithTitle:L(@"Speed") message:L(@"This stream cannot play at that speed, and no MP4 could be loaded. Playback continues at 1×.")];
}

// iOS 6: moves between the HLS rendition and the MP4 when the chosen speed asks for the other one, at the same
// position. YES when a switch started (the new item applies the speed once it is ready).
- (BOOL)switchSourceForRate
{
    if (!self.source || !self.item || self.ended || self.playerView.retryHandler) return NO;
    BOOL wantMP4 = (self.manualMP4 && self.source.progressiveURL.length && !self.source.audioChoice) || [self rateNeedsMP4:self.playbackRate];
    if (wantMP4 == self.speedMP4) return NO;
    double position = self.pendingSeek >= 0 ? self.pendingSeek : CMTimeGetSeconds(self.player.currentTime);
    if (!isfinite(position)) position = 0;
    if (!wantMP4) {
        self.speedMP4 = NO;
        self.pendingSeek = position;
        TBPlaybackLog(@"Speed %g×: back to the HLS rendition at %.0f s", self.playbackRate, position);
        [self playSource];
        return YES;
    }
    if (!self.source.audioChoice && self.source.progressiveURL.length) {
        self.speedMP4 = YES;
        self.pendingSeek = position;
        TBPlaybackLog(@"Speed %g×: switching to MP4 at %.0f s", self.playbackRate, position);
        [self playSource];
        return YES;
    }
    [self applyRate]; // the rejected HLS rate must stop while the compatible MP4 resolves
    [self fetchProgressiveForSpeed];
    return YES;
}

- (void)fetchProgressiveForSpeed
{
    if (self.speedTask || self.speedLookupFailed) return;
    if ([self.source.audioChoice isKindOfClass:[TBAudioRendition class]]) {
        self.speedLookupFailed = YES;
        [self showSpeedUnavailable];
        return;
    }
    TBPlaybackSource *source = self.source;
    NSString *videoId = self.video.videoId;
    __weak TBWatchViewController *weakSelf = self;
    if (source.progressiveURL.length) return;
    self.speedTask = [TBPlayback progressiveForVideo:videoId minimumAudioRank:source.audioRank completion:^(NSString *url, NSInteger height, NSString *userAgent, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || s.source != source) return;
        s.speedTask = nil;
        if (s.ended) return;
        if (!url.length) {
            s.speedLookupFailed = YES;
            TBPlaybackLog(@"Speed: no MP4 for %@ (%@), staying at 1×", videoId, error.localizedDescription);
            if ([s rateNeedsMP4:s.playbackRate]) {
                [s showSpeedUnavailable];
                [s updateSpeedTitle];
            }
            return;
        }
        source.progressiveURL = url;
        source.progressiveHeight = height;
        source.progressiveUserAgent = userAgent;
        if ([s rateNeedsMP4:s.playbackRate]) [s switchSourceForRate];
    }];
}

- (void)choosePlaybackRate:(float)rate
{
    if (!isfinite(rate) || rate < 0.5f || rate > 2.0f) return;
    if (fabsf(rate - self.playbackRate) > 0.01f || self.speedLookupFailed || fabsf(self.rejectedLegacyRate - rate) < 0.01f) {
        self.rejectedLegacyRate = 0;
        self.speedLookupFailed = NO;
        [self resetRateProbe];
    }
    self.playbackRate = rate;
    [TBSettings setPlaybackRate:rate];
    [TBSettings save];
    TBPlaybackLog(@"Speed %g×", rate);
    if (![self switchSourceForRate]) [self applyRate];
    else [self updateSpeedTitle];
    [self reloadWatchTables];
}

- (void)showSpeedSheetFrom:(UIView *)anchor
{
    if (self.source.isLive) return;
    UIActionSheet *sheet = [[RetroActionSheet alloc] initWithTitle:L(@"Speed") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    for (NSUInteger i = 0; i < TBSpeedCount; i++) {
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"%g×%@", TBSpeeds[i], fabsf(TBSpeeds[i] - self.playbackRate) < 0.01f ? @" ✓" : @""]];
    }
    sheet.cancelButtonIndex = [sheet addButtonWithTitle:L(@"Cancel")];
    self.pendingSheet = 3;
    if (TBIsPad() && anchor.window) [sheet showFromRect:anchor.bounds inView:anchor animated:YES];
    else [sheet showInView:self.view];
}

- (void)debugHoldFastForward:(BOOL)holding
{
    BOOL taken = [self playerView:self.playerView holdsFastForward:holding];
    TBPlaybackLog(@"Hold %@: %@, rate now %.2f", holding ? @"on" : @"off", taken ? @"taken" : @"ignored", self.player.rate);
}

- (void)detachItem
{
    if (!self.item) return;
    @try {
        [self.item removeObserver:self forKeyPath:@"status" context:TBStatusContext];
        [self.item removeObserver:self forKeyPath:@"playbackBufferEmpty" context:TBBufferEmptyContext];
        [self.item removeObserver:self forKeyPath:@"playbackLikelyToKeepUp" context:TBKeepUpContext];
    } @catch (NSException *e) {}
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc removeObserver:self name:AVPlayerItemDidPlayToEndTimeNotification object:self.item];
    [nc removeObserver:self name:AVPlayerItemFailedToPlayToEndTimeNotification object:self.item];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    if (&AVPlayerItemPlaybackStalledNotification != NULL) [nc removeObserver:self name:AVPlayerItemPlaybackStalledNotification object:self.item];
#pragma clang diagnostic pop
    self.item = nil;
    if (self.loopingSeek) [self.playbackSession resetRestart];
    self.loopingSeek = NO;
}

- (void)teardownPlayback
{
    [self cancelAutoplay];
    [self detachCommentsPanel];
    [self.relatedTask cancel]; self.relatedTask = nil;
    [self updateRelatedFooter];
    [self.mixTask cancel]; self.mixTask = nil; self.mixGeneration++;
    [self.qualityProbeTask cancel]; self.qualityProbeTask = nil; self.qualityProbeGeneration++;
    if (!self.handedOffPlayback) [self.playQueue cancelLoad];
    self.queueAdvancePending = NO;
    [self.playerView stopVolumeObservation];
    [self.recordingRetryTimer invalidate]; self.recordingRetryTimer = nil;
    self.waitingForRecording = NO;
    [self.playbackSession cancelRequests];
    self.playbackSession = nil;
    [self.loadTask cancel]; self.loadTask = nil;
    [self.infoTask cancel]; self.infoTask = nil;
    [self.channelTask cancel]; self.channelTask = nil;
    self.requestedChannelId = nil;
    [self.votesTask cancel]; self.votesTask = nil;
    [self.sponsorTask cancel]; self.sponsorTask = nil;
    self.captionGeneration++;
    [self.captionsTask cancel]; self.captionsTask = nil;
    [self.captionsInfoTask cancel]; self.captionsInfoTask = nil;
    [self.ratingTask cancel]; self.ratingTask = nil;
    [self.accountTask cancel]; self.accountTask = nil;
    [self.speedTask cancel]; self.speedTask = nil;
    [self.tickTimer invalidate]; self.tickTimer = nil;
    [self setStatsVisible:NO];
    [self rememberPosition];
    [self.player pause];
    [self updateIdleTimer];
    [self detachItem];
    self.playerView.player = nil;
    self.player = nil;
    self.source = nil;
    if (!self.handedOffPlayback) TBClearNowPlaying(self);
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if (context != TBStatusContext && context != TBBufferEmptyContext && context != TBKeepUpContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self observeValueForKeyPath:keyPath ofObject:object change:change context:context]; });
        return;
    }
    if (object != self.item) return;
    if (self.ended || self.playerView.retryHandler) return;
    if (context == TBStatusContext) {
        if (self.item.status == AVPlayerItemStatusFailed) {
            TBPlaybackLog(@"Item failed: %@", self.item.error);
            [self handlePlaybackFailure:self.item.error];
        } else if (self.item.status == AVPlayerItemStatusReadyToPlay) {
            self.itemReady = YES;
            [self rotateFullscreenIfNeeded];
            if (!self.wantsToPlay) { self.audioSwitchPending = NO; self.previousAudioChoice = nil; }
            self.playerView.minimizeButtonHidden = NO;
            self.automaticReloads = 0;
            [self.playerView setBuffering:NO];
            [self restoreVideoSurface];
            if (self.pendingSeek >= 0) {
                double seek = self.pendingSeek;
                self.pendingSeek = -1;
                self.ignoreJumpsUntil = CACurrentMediaTime() + 3;
                [[TBMediaProxy shared] resetBufferEstimate];
                [self.player seekToTime:CMTimeMakeWithSeconds(seek, 600)];
            }
            // (at the chosen speed; a paused video stays paused)
            if (self.wantsToPlay) [self resumePlayback];
            [self updateNowPlaying];
        }
    } else if (context == TBBufferEmptyContext) {
        if (self.item.playbackBufferEmpty && self.wantsToPlay && !self.playbackSession.restartStarted) [self.playerView setBuffering:YES];
    } else if (context == TBKeepUpContext) {
        if (self.item.playbackLikelyToKeepUp) {
            [self.playerView setBuffering:NO];
            if (self.wantsToPlay && self.player.rate == 0 && !self.ended) [self resumePlayback];
        }
    }
}

- (void)itemDidPlayToEnd:(NSNotification *)note
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self itemDidPlayToEnd:note]; });
        return;
    }
    if (note.object != self.item) return;
    double duration = CMTimeGetSeconds(self.item.duration);
    double position = CMTimeGetSeconds(self.player.currentTime);
    if (!self.source.isLive && isfinite(duration) && isfinite(position) && position < duration - 1 &&
        self.player.rate > 0) return;
    [self finishPlayback];
}

- (void)restartPlayback
{
    TBPlaybackSession *session = self.playbackSession;
    session.player = self.player;
    session.wantsToPlay = self.wantsToPlay;
    session.speedMP4 = self.speedMP4;
    session.source = self.source;
    self.ended = NO;
    self.loopingSeek = YES;
    self.pendingSeek = -1;
    self.lastSkippedEnd = -1;
    self.lastPosition = -1;
    self.lastPositionSample = 0;
    self.lastProgressTime = [NSDate timeIntervalSinceReferenceDate];
    self.holdingFast = NO;
    self.skipLabel.hidden = YES;
    self.captionLabel.hidden = YES;
    [self resetRateProbe];
    self.playerView.replay = NO;
    [self.playerView setBuffering:NO];
    double duration = CMTimeGetSeconds(self.item.duration);
    [self.playerView setProgress:0 duration:isfinite(duration) && duration > 0 ? duration : self.video.lengthSeconds position:0];
    __weak TBWatchViewController *weakSelf = self;
    [session restartWithCompletion:^(BOOL finished) {
        TBWatchViewController *watch = weakSelf;
        if (!watch || watch.playbackSession != session) return;
        watch.loopingSeek = NO;
        if (!finished) [watch recoverRestart];
        else if (watch.wantsToPlay && (!watch.inBackground || [TBSettings backgroundAudio])) [watch resumePlayback];
    }];
}

- (void)recoverRestart
{
    TBPlaybackSession *session = self.playbackSession;
    BOOL failed = session.rebuiltForRestart;
    [session resetRestart];
    self.loopingSeek = NO;
    if (failed) {
        [self failWithError:TBMakeError(TBErrorNetwork, L(@"Playback failed."))];
        return;
    }
    session.rebuiltForRestart = YES;
    session.restartStarted = [NSDate timeIntervalSinceReferenceDate];
    self.pendingSeek = -1;
    [self playSource];
}

- (void)finishPlayback
{
    if (!self.item || self.ended || self.loopingSeek || self.playerView.retryHandler) return;
    if (self.source.isLive) {
        // The recording has the same video ID but needs a new player response and media URLs.
        TBPlaybackLog(@"Live stream ended, resolving its recording");
        [self.player pause];
        [self detachItem];
        [self.player replaceCurrentItemWithPlayerItem:nil];
        self.source = nil;
        self.currentVariant = nil;
        self.waitingForRecording = YES;
        self.recordingAttempts = 0;
        self.automaticReloads = 0;
        self.failedSelections = [NSMutableSet set];
        self.pendingSeek = 0;
        [self startPlayback];
        return;
    }
    if (self.playbackSession.restartStarted) return;
    if (self.loopVideo) {
        [self restartPlayback];
        return;
    }
    self.ended = YES;
    self.wantsToPlay = NO;
    self.holdingFast = NO;
    [self.player pause];
    [self.playerView setBuffering:NO];
    self.playerView.playing = NO;
    self.captionLabel.hidden = YES;
    self.skipLabel.hidden = YES;
    [self showReplayControl];
    double duration = CMTimeGetSeconds(self.item.duration);
    if (!isfinite(duration) || duration <= 0) duration = self.video.lengthSeconds;
    if (duration > 0) [self.playerView setProgress:1 duration:duration position:duration];
    [TBSettings setResumePosition:0 forVideo:self.video.videoId];
    [[TBLibrary shared] updatePosition:0 forVideo:self.video.videoId];
    if (self.source.info) {
        [TBInnertube reportWatchtime:self.source.info position:self.source.info.lengthSeconds isPaused:YES isFinished:YES];
    }
    [self updateIdleTimer];
    if (self.playQueue) [self advanceQueue];
    else if (!self.mixTask && [TBSettings autoplayNext] && self.watchVisible && self.view.window && !self.inBackground) [self beginAutoplay];
}

- (void)showReplayControl
{
    self.playerView.retryHandler = nil;
    [self.playerView showMessage:nil retryTitle:nil];
    self.playerView.replay = YES;
    self.playerView.controlsLocked = YES;
}

- (TBVideo *)relatedNextVideo
{
    for (id item in self.info.related) {
        if ([item isKindOfClass:[TBVideo class]] && ![(TBVideo *)item isLive] &&
            ![[(TBVideo *)item videoId] isEqualToString:self.video.videoId]) return item;
    }
    return nil;
}

- (void)advanceQueue
{
    TBWatchQueue *queue = self.playQueue;
    if (!queue || self.queueAdvancePending || queue.loading) return;
    TBVideo *next = [queue nextVideo];
    if (next) {
        queue.index++;
        [self loadVideo:next];
        return;
    }
    if (!queue.continuation.length) return;
    self.queueAdvancePending = YES;
    AVPlayerItem *item = self.item;
    __weak TBWatchViewController *weakSelf = self;
    [queue loadMore:^(NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || s.playQueue != queue || s.item != item) return;
        s.queueAdvancePending = NO;
        [s reloadWatchTables];
        if (error) { [TBUtils alertWithTitle:L(@"Playlist") message:error.localizedDescription]; return; }
        if (s.ended && ([queue nextVideo] || queue.continuation.length)) [s advanceQueue];
    }];
}

- (void)cancelAutoplay
{
    [self.autoplayTimer invalidate];
    self.autoplayTimer = nil;
    [self.autoplayPanel removeFromSuperview];
    self.autoplayPanel = nil;
    self.autoplayLabel = nil;
    self.autoplayVideo = nil;
}

- (void)autoplayNextTapped
{
    TBVideo *next = self.autoplayVideo;
    [self cancelAutoplay];
    if (next && self.ended && !self.playQueue) [self loadVideo:next];
}

- (void)autoplayTick:(NSTimer *)timer
{
    if (timer != self.autoplayTimer) return;
    if (!self.ended || self.playQueue || ![TBSettings autoplayNext] || self.inBackground || !self.watchVisible) {
        [self cancelAutoplay];
        return;
    }
    NSInteger left = (NSInteger)ceil(self.autoplayDeadline - [NSDate timeIntervalSinceReferenceDate]);
    if (left <= 0) { [self autoplayNextTapped]; return; }
    self.autoplayLabel.text = [NSString stringWithFormat:L(@"Up next in %ld"), (long)left];
}

- (void)beginAutoplay
{
    TBVideo *next = [self relatedNextVideo];
    if (!next || self.autoplayPanel || !self.watchVisible) return;
    self.autoplayVideo = next;
    UIView *panel = [[UIView alloc] initWithFrame:CGRectZero];
    panel.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.94];
    panel.layer.cornerRadius = 6;
    panel.clipsToBounds = YES;
    self.autoplayPanel = panel;
    CGFloat width = MIN(350, self.playerView.bounds.size.width - 16);
    panel.frame = CGRectMake(0, 0, width, 132);
    panel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    panel.center = self.playerView.center;
    [self.view addSubview:panel];
    UILabel *count = [[UILabel alloc] initWithFrame:CGRectMake(8, 4, width - 16, 20)];
    count.font = [UIFont boldSystemFontOfSize:14];
    count.textColor = [UIColor whiteColor];
    count.backgroundColor = [UIColor clearColor];
    self.autoplayLabel = count;
    [panel addSubview:count];
    TBImageView *image = [[TBImageView alloc] initWithFrame:CGRectMake(8, 27, 100, 56)];
    image.maxPixels = 320;
    image.contentMode = UIViewContentModeScaleAspectFill;
    image.clipsToBounds = YES;
    [image setImageURL:[next thumbnailURLForWidth:320] placeholder:[[TBTheme shared] thumbnailPlaceholder]];
    [panel addSubview:image];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(116, 26, width - 124, 36)];
    title.font = [UIFont boldSystemFontOfSize:13];
    title.numberOfLines = 2;
    title.text = next.title;
    title.textColor = [UIColor whiteColor];
    title.backgroundColor = [UIColor clearColor];
    [panel addSubview:title];
    UILabel *channel = [[UILabel alloc] initWithFrame:CGRectMake(116, 64, width - 124, 17)];
    channel.text = next.channelName;
    channel.font = [UIFont systemFontOfSize:12];
    channel.textColor = [UIColor lightGrayColor];
    channel.backgroundColor = [UIColor clearColor];
    [panel addSubview:channel];
    for (NSUInteger i = 0; i < 2; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.frame = CGRectMake(8 + i * (width - 8) / 2, 91, (width - 24) / 2, 34);
        button.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        [button setTitle:i ? L(@"Next") : L(@"Cancel") forState:UIControlStateNormal];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        button.backgroundColor = [UIColor colorWithWhite:i ? 0.32 : 0.18 alpha:1];
        [button addTarget:self action:i ? @selector(autoplayNextTapped) : @selector(cancelAutoplay) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:button];
    }
    self.autoplayDeadline = [NSDate timeIntervalSinceReferenceDate] + 5.0;
    self.autoplayTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self selector:@selector(autoplayTick:) userInfo:nil repeats:YES];
    [self autoplayTick:self.autoplayTimer];
}

- (void)updateRelatedFooter
{
    if (!self.tableView || !self.relatedTable) return;
    UITableView *active = self.splitLayout ? self.relatedTable : self.tableView;
    if (self.relatedTask && !self.relatedSpinner) {
        self.relatedSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:[[TBTheme shared] spinnerStyle]];
        self.relatedSpinner.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    }
    for (UITableView *table in @[self.tableView, self.relatedTable]) {
        BOOL show = table == active && self.relatedTask != nil;
        if (show == (table.tableFooterView.bounds.size.height > 0)) continue;
        UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, table.bounds.size.width, show ? 44 : 0)];
        if (show) {
            self.relatedSpinner.activityIndicatorViewStyle = [[TBTheme shared] spinnerStyle];
            self.relatedSpinner.center = CGPointMake(table.bounds.size.width / 2, 22);
            [footer addSubview:self.relatedSpinner];
            [self.relatedSpinner startAnimating];
        }
        table.tableFooterView = footer;
    }
    if (!self.relatedTask) [self.relatedSpinner stopAnimating];
}

- (void)loadMoreRelated
{
    if (self.relatedTask || !self.info || [NSDate timeIntervalSinceReferenceDate] < self.relatedRetryAfter) return;
    NSUInteger count = self.info.related.count;
    if (self.relatedVisible < count) {
        self.relatedVisible = MIN(count, self.relatedVisible + 10);
        [self reloadWatchTables];
        return;
    }
    NSString *token = self.info.relatedContinuation;
    if (!token.length) return;
    TBWatchInfo *info = self.info;
    __weak TBWatchViewController *weakSelf = self;
    self.relatedTask = [TBInnertube relatedContinuation:token completion:^(NSArray *items, NSString *next, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || s.info != info) return;
        s.relatedTask = nil;
        [s updateRelatedFooter];
        if (error) { s.relatedRetryAfter = [NSDate timeIntervalSinceReferenceDate] + 3; TBPlaybackLog(@"Up next continuation: %@", error.localizedDescription); return; }
        NSMutableArray *all = [info.related mutableCopy] ?: [NSMutableArray array];
        NSMutableSet *known = [NSMutableSet set];
        for (id item in all) {
            NSString *key = [item isKindOfClass:[TBVideo class]] ? [@"v:" stringByAppendingString:[item videoId] ?: @""] : ([item isKindOfClass:[TBPlaylist class]] ? [@"p:" stringByAppendingString:[item playlistId] ?: @""] : nil);
            if (key) [known addObject:key];
        }
        for (id item in items) {
            NSString *key = [item isKindOfClass:[TBVideo class]] ? [@"v:" stringByAppendingString:[item videoId] ?: @""] : ([item isKindOfClass:[TBPlaylist class]] ? [@"p:" stringByAppendingString:[item playlistId] ?: @""] : nil);
            if (!key || [known containsObject:key]) continue;
            [known addObject:key];
            [all addObject:item];
        }
        [[TBLibrary shared] fillCachedVideoDates:items];
        info.related = all;
        info.relatedContinuation = [next isEqualToString:token] ? nil : next;
        s.relatedVisible = MIN(all.count, s.relatedVisible + 10);
        [s reloadWatchTables];
    }];
    [self updateRelatedFooter];
}

- (void)attachPlaylist:(TBPlaylist *)playlist
{
    [self.mixTask cancel];
    NSUInteger generation = ++self.mixGeneration;
    NSString *videoId = self.video.videoId;
    if (!playlist.seedVideoId.length) playlist.seedVideoId = videoId;
    __weak TBWatchViewController *weakSelf = self;
    self.mixTask = [TBInnertube playlistPage:playlist continuation:nil completion:^(TBPlaylist *loaded, NSArray *items, NSString *continuation, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || s.mixGeneration != generation || ![s.video.videoId isEqualToString:videoId]) return;
        s.mixTask = nil;
        if (error) { [TBUtils alertWithTitle:L(@"Mix") message:error.localizedDescription]; return; }
        [s.playQueue cancelLoad];
        [s cancelAutoplay];
        s.playQueue = [[TBWatchQueue alloc] initWithPlaylist:loaded ?: playlist items:items currentVideo:s.video index:NSNotFound continuation:continuation];
        [s reloadWatchTables];
        if (s.ended) [s advanceQueue];
    }];
}

- (void)itemFailed:(NSNotification *)note
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self itemFailed:note]; });
        return;
    }
    if (note.object != self.item || self.ended) return;
    TBPlaybackLog(@"Failed to play to end: %@", note.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey]);
    [self handlePlaybackFailure:note.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey]];
}

- (void)itemStalled:(NSNotification *)note
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self itemStalled:note]; });
        return;
    }
    if (note.object != self.item || self.ended) return;
    TBPlaybackLog(@"Playback stalled: %@", [self playbackContext]);
    if (self.wantsToPlay && !self.playbackSession.restartStarted) [self.playerView setBuffering:YES];
}

- (void)handlePlaybackFailure:(NSError *)error
{
    if (self.ended || self.loadTask || self.playerView.retryHandler) return;
    if (self.playbackSession.restartStarted) { [self recoverRestart]; return; }
    NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
    TBPlaybackLog(@"Playback failed: %@, %@ %ld (underlying %@ %ld), proxy %@", [self playbackContext], error.domain, (long)error.code,
          underlying.domain, (long)underlying.code, [[TBMediaProxy shared] statsDescription]);
    if (self.audioSwitchPending || self.source.audioChoice) {
        double position = self.pendingSeek >= 0 ? self.pendingSeek : CMTimeGetSeconds(self.player.currentTime);
        self.pendingSeek = isfinite(position) && position >= 0 ? position : 0;
        id previous = self.audioSwitchPending ? self.previousAudioChoice : nil;
        self.source.audioChoice = previous;
        self.audioSwitchPending = NO;
        self.previousAudioChoice = nil;
        self.speedLookupFailed = NO;
        [TBUtils alertWithTitle:L(@"Audio track") message:L(@"Audio track unavailable. Restoring the previous track.")];
        [self playSource];
        return;
    }
    if (self.speedMP4 && self.source.variants.count) {
        double position = self.pendingSeek >= 0 ? self.pendingSeek : CMTimeGetSeconds(self.player.currentTime);
        self.pendingSeek = isfinite(position) ? position : 0;
        self.source.progressiveURL = nil;
        self.manualMP4 = NO;
        self.speedMP4 = NO;
        self.speedLookupFailed = YES;
        [self updateSpeedTitle];
        [self playSource];
        if ([self rateNeedsMP4:self.playbackRate]) [self showSpeedUnavailable];
        return;
    }
    BOOL archive = self.source.info.liveBroadcastEnded || self.previouslyLiveRecording;
    BOOL excludeFamily = YES;
    if (archive && self.source.selectedVariant && self.source.variants.count) {
        if (!self.failedSelections) self.failedSelections = [NSMutableSet set];
        TBVariant *failed = self.source.selectedVariant;
        NSString *key = TBRecordingVariantKey(self.source.selectionKey, failed);
        if (key.length) [self.failedSelections addObject:key];
        NSMutableArray *alternatives = [self.source.variants mutableCopy];
        [alternatives removeObjectIdenticalTo:failed];
        self.source.variants = alternatives;
        excludeFamily = ![TBPlayback variantFrom:alternatives forQuality:self.quality];
        if (!excludeFamily && self.archiveRenditionRetries < 2) {
            self.archiveRenditionRetries++;
            double position = self.pendingSeek >= 0 ? self.pendingSeek : CMTimeGetSeconds(self.player.currentTime);
            self.pendingSeek = isfinite(position) && position >= 0 ? position : 0;
            TBPlaybackLog(@"Recording %@: rendition %@ failed, trying another in %@", self.video.videoId, failed.title, self.source.selectionKey);
            [self playSource];
            return;
        }
    }
    if (self.automaticReloads < (archive ? 5 : TBMaxAutomaticReloads)) {
        if (!self.failedSelections) self.failedSelections = [NSMutableSet set];
        BOOL live = self.source.isLive || self.video.isLive;
        // An interrupted live stream may only need a fresh manifest. After that, try a different source.
        if (excludeFamily && self.source.selectionKey.length && (!live || self.automaticReloads > 0)) {
            [self.failedSelections addObject:self.source.selectionKey];
        }
        self.automaticReloads++;
        if (!live && self.pendingSeek < 0 && self.item) {
            double position = CMTimeGetSeconds(self.player.currentTime);
            if (isfinite(position) && position >= 0) self.pendingSeek = position;
        }
        TBPlaybackLog(@"Resolving an alternative stream (%ld): %@", (long)self.automaticReloads, [self playbackContext]);
        [self.player pause];
        [self detachItem];
        [self.player replaceCurrentItemWithPlayerItem:nil];
        self.source = nil;
        self.currentVariant = nil;
        [self startPlayback];
        return;
    }
    NSString *message = error.localizedDescription;
    if (self.source.isLive || self.video.isLive) message = L(@"The stream could not be played. It may have ended, or the connection is too slow.");
    else if (!message.length) message = L(@"The video could not be played.");
    [self failWithError:TBMakeError(TBErrorNetwork, message)];
}

- (void)failWithError:(NSError *)error
{
    [self.playbackSession resetRestart];
    self.loopingSeek = NO;
    self.playerView.minimizeButtonHidden = YES;
    self.wantsToPlay = NO;
    [self.player pause];
    [self.playerView setBuffering:NO];
    self.playerView.playing = NO;
    [self.playerView showMessage:error.localizedDescription ?: L(@"Playback failed.") retryTitle:L(@"Try Again")];
    __weak TBWatchViewController *weakSelf = self;
    self.playerView.retryHandler = ^{ [weakSelf retryTapped]; };
    [self updateIdleTimer];
}

- (void)retryTapped
{
    self.automaticReloads = 0;
    self.recordingAttempts = 0;
    self.failedSelections = [NSMutableSet set];
    [self.player pause];
    [self detachItem];
    [self.player replaceCurrentItemWithPlayerItem:nil];
    self.source = nil;
    self.currentVariant = nil;
    self.wantsToPlay = YES;
    self.ended = NO;
    [self startPlayback];
    [self updateIdleTimer];
}

- (void)rememberPosition
{
    if (self.ended || self.playbackSession.restartStarted || self.source.isLive || !self.item || !self.itemReady) return;
    double position = CMTimeGetSeconds(self.player.currentTime);
    if (position > 0 && !isnan(position)) {
        [TBSettings setResumePosition:position forVideo:self.video.videoId];
        [[TBLibrary shared] updatePosition:position forVideo:self.video.videoId];
        if (self.source.info) {
            [TBInnertube reportWatchtime:self.source.info position:position isPaused:!self.playerView.playing isFinished:NO];
        }
    }
}

- (void)seekToSeconds:(NSTimeInterval)seconds
{
    if (!isfinite(seconds)) return;
    seconds = MAX(0, seconds);
    double duration = self.item ? CMTimeGetSeconds(self.item.duration) : self.video.lengthSeconds;
    if (isfinite(duration) && duration > 0) seconds = MIN(seconds, duration);
    [self resetRateProbe];
    [self.playbackSession resetRestart];
    self.loopingSeek = NO;
    if (!self.item) { self.pendingSeek = seconds; return; }
    if (self.ended && !self.source.isLive) {
        self.ended = NO;
        self.playerView.replay = NO;
        self.playerView.retryHandler = nil;
        [self.playerView showMessage:nil retryTitle:nil];
        if (self.pendingSeek >= 0) {
            self.pendingSeek = MAX(0, seconds);
            self.speedMP4 = !self.source.audioChoice && self.source.progressiveURL.length && (self.manualMP4 || [self rateNeedsMP4:self.playbackRate]);
            [self playSource];
            return;
        }
    }
    self.lastProgressTime = [NSDate timeIntervalSinceReferenceDate];
    self.ignoreJumpsUntil = CACurrentMediaTime() + 3;
    [[TBMediaProxy shared] resetBufferEstimate];
    [self.player seekToTime:CMTimeMakeWithSeconds(MAX(0, seconds), 600)];
}

- (NSString *)playbackContext
{
    return TBPlaybackContext(self.item, self.source, self.item ? CMTimeGetSeconds(self.player.currentTime) : NAN);
}

- (NSString *)playbackDebugDescription
{
    if (!self.item) return @"no item";
    NSMutableArray *tracks = [NSMutableArray array];
    for (AVPlayerItemTrack *t in self.item.tracks) {
        [tracks addObject:[NSString stringWithFormat:@"%@%@", t.assetTrack.mediaType ?: @"?", t.enabled ? @"" : @"(off)"]];
    }
    NSMutableArray *ranges = [NSMutableArray array];
    for (NSValue *v in self.item.loadedTimeRanges) {
        CMTimeRange r = [v CMTimeRangeValue];
        [ranges addObject:[NSString stringWithFormat:@"%.1f-%.1f", CMTimeGetSeconds(r.start), CMTimeGetSeconds(CMTimeRangeGetEnd(r))]];
    }
    static NSString * const statusNames[] = { @"unknown", @"ready", @"failed" };
    NSInteger status = self.item.status;
    return [NSString stringWithFormat:@"rate %.2f (chosen %.2f%@%@, ff %d sf %d) at %.1f/%.1f s, item %@%@, tracks [%@], buffered [%@], size %.0fx%.0f, empty %d keepUp %d, variant %@",
            self.player.rate, self.playbackRate, self.holdingFast ? @", held 2x" : @"", self.speedMP4 ? @", MP4 for the speed" : @"",
            ([self.item respondsToSelector:@selector(canPlayFastForward)] ? self.item.canPlayFastForward : NO), ([self.item respondsToSelector:@selector(canPlaySlowForward)] ? [[self.item valueForKey:@"canPlaySlowForward"] boolValue] : NO), CMTimeGetSeconds(self.player.currentTime), CMTimeGetSeconds(self.item.duration),
            status >= 0 && status <= 2 ? statusNames[status] : @"?", self.item.error ? [NSString stringWithFormat:@" (%@)", self.item.error.localizedDescription] : @"",
            [tracks componentsJoinedByString:@", "], [ranges componentsJoinedByString:@", "],
            self.item.presentationSize.width, self.item.presentationSize.height,
            self.item.playbackBufferEmpty, self.item.playbackLikelyToKeepUp, self.currentVariant ? [self.currentVariant title] : @"auto"];
}

#pragma mark - Chapters

- (void)updateChapters
{
    NSString *description = self.info.descriptionText.length ? self.info.descriptionText : self.source.info.shortDescription;
    NSTimeInterval duration = self.source.info.lengthSeconds > 0 ? self.source.info.lengthSeconds : self.video.lengthSeconds;
    NSArray *chapters = (self.source && !self.source.isLive) ? [TBChapter chaptersFromDescription:description duration:duration] : nil;
    BOOL changed = (chapters.count != self.chapters.count);
    self.chapters = chapters;
    if (duration > 0 && chapters.count) {
        NSMutableArray *fractions = [NSMutableArray array], *titles = [NSMutableArray array];
        for (TBChapter *c in chapters) { [fractions addObject:@(c.start / duration)]; [titles addObject:c.title ?: @""]; }
        [self.playerView setChapterFractions:fractions titles:titles];
    } else {
        [self.playerView setChapterFractions:nil titles:nil];
    }
    if (changed) [self reloadWatchTables];
}

- (NSInteger)currentChapterIndex
{
    if (!self.chapters.count) return -1;
    double position = CMTimeGetSeconds(self.player.currentTime);
    if (isnan(position)) position = 0;
    NSInteger index = 0;
    for (NSUInteger i = 0; i < self.chapters.count; i++) {
        if (position + 1e-6 >= [(TBChapter *)self.chapters[i] start]) index = (NSInteger)i; else break;
    }
    return index;
}

- (void)closeChapters
{
    [self animateCommentsVisible:NO];
}

- (void)openChapters
{
    if (!self.chapters.count) return;
    [self detachCommentsPanel];
    TBChapterListViewController *list = [[TBChapterListViewController alloc] initWithChapters:self.chapters currentIndex:[self currentChapterIndex]];
    __weak TBWatchViewController *weakSelf = self;
    list.onSelect = ^(TBChapter *chapter) {
        TBWatchViewController *s = weakSelf;
        [s seekToSeconds:chapter.start];
        [s.playerView showControlsBriefly];
        [s closeChapters];
    };
    self.chaptersPanel = list;
    TBTheme *theme = [TBTheme shared];
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 40)];
    header.backgroundColor = [theme cardColor];
    UIButton *back = [UIButton buttonWithType:UIButtonTypeCustom];
    back.frame = CGRectMake(8, 0, 100, 40);
    back.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    back.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [back setTitle:L(@"Back") forState:UIControlStateNormal];
    [back setTitleColor:[theme linkColor] forState:UIControlStateNormal];
    [back addTarget:self action:@selector(closeChapters) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:back];
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(108, 0, MAX(0, header.bounds.size.width - 216), 40)];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    title.backgroundColor = [UIColor clearColor];
    title.text = L(@"Chapters");
    title.textColor = [theme primaryTextColor];
    title.font = [UIFont boldSystemFontOfSize:14];
    title.textAlignment = UITextAlignmentCenter;
    [header addSubview:title];
    self.chaptersHeader = header;
    [self installPanel:list header:header];
    [self animateCommentsVisible:YES];
    if (list.currentIndex >= 0 && (NSUInteger)list.currentIndex < list.chapters.count)
        [list.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:list.currentIndex inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
}

#pragma mark - Mini player

- (void)adoptSession:(TBPlaybackSession *)session
{
    self.playbackSession = session;
    self.suppressCaptionNotice = YES;
    self.source = session.source;
    self.previouslyLiveRecording = session.source.info.liveBroadcastEnded;
    self.currentVariant = session.currentVariant;
    self.quality = session.quality ?: self.quality;
    self.playQueue = session.playQueue;
    self.proxyGeneration = session.proxyGeneration;
    self.wantsToPlay = session.wantsToPlay;
    self.video = session.video;
    self.pendingSeek = session.pendingSeek;
    self.ended = session.ended;
    self.loopVideo = session.loopVideo;
    self.verifiedLegacyRate = session.verifiedLegacyRate;
    self.rejectedLegacyRate = session.rejectedLegacyRate;
    self.speedLookupFailed = session.speedLookupFailed;
    self.failedSelections = [NSMutableSet set];

    self.playerView.title = self.video.title ?: @"";
    self.playerView.subtitle = self.video.channelName ?: @"";
    self.playerView.isLive = self.source ? self.source.isLive : self.video.isLive;
    self.playerView.minimizeButtonHidden = NO;
    self.speedMP4 = session.speedMP4;
    self.manualMP4 = session.manualMP4;
    [self updateQualityTitle];
    [self updateSpeedTitle];

    self.player = session.player;
    self.item = self.player.currentItem;
    [self.playerView adoptVideoSurface:session.videoSurface player:self.player];
    if (session.statsVisible) [self setStatsVisible:YES];
    [[TBMiniPlayer shared] finishExpansionOfSession:session];
    [self bindPlaybackRequest];
    self.loadTask = session.sourceTask;
    self.waitingForRecording = session.recording && self.loadTask != nil;
    [self loadInfo];
    [self updateNowPlaying];
    if (session.loadError) { [self failWithError:session.loadError]; return; }
    if (self.loadTask) {
        self.playerView.playing = self.wantsToPlay;
        self.playerView.controlsLocked = !self.wantsToPlay;
        [self.playerView setBuffering:YES];
        return;
    }
    if (!self.item || [TBMediaProxy shared].generation != self.proxyGeneration) {
        self.pendingSeek = self.source.isLive ? -1 : (self.ended ? 0 : MAX(0, session.position));
        if (self.source && !self.ended) {
            [self loadCaptions];
            [self playSource];
        } else [self startPlayback];
        return;
    }
    [self observeItem:self.item];
    self.lastProgressTime = [NSDate timeIntervalSinceReferenceDate];
    self.lastPosition = -1;
    self.playerView.playing = self.wantsToPlay;
    self.playerView.controlsLocked = !self.wantsToPlay;
    if (self.ended) {
        self.itemReady = (self.item.status == AVPlayerItemStatusReadyToPlay);
        self.playerView.minimizeButtonHidden = NO;
        [self.playerView setBuffering:NO];
        [self showReplayControl];
    } else if (self.item.status == AVPlayerItemStatusFailed) {
        [self handlePlaybackFailure:self.item.error];
    } else {
        self.itemReady = (self.item.status == AVPlayerItemStatusReadyToPlay);
        self.playerView.minimizeButtonHidden = NO;
        [self.playerView setBuffering:!self.itemReady];
        if (self.itemReady) {
            AVPlayerItem *item = self.item;
            [self switchSourceForRate];
            if (self.item == item && self.pendingSeek >= 0) {
                self.ignoreJumpsUntil = CACurrentMediaTime() + 3;
                [[TBMediaProxy shared] resetBufferEstimate];
                [self.player seekToTime:CMTimeMakeWithSeconds(self.pendingSeek, 600)];
                self.pendingSeek = -1;
            }
            if (self.item == item && self.wantsToPlay && fabsf(self.player.rate - [self effectiveRate]) > 0.01f) [self resumePlayback];
        }
    }

    [self reloadWatchTables];
    self.captionTrack = session.captionTrack;
    self.captionCues = session.captionCues;
    self.captionsInfoFetched = session.captionsInfoFetched;
    if (!self.captionCues.count) [self loadCaptions];
    [self updateChapters];
    [[TBLibrary shared] addToHistory:self.video];
    if (session.advanceWhenAdopted && self.ended && self.playQueue) [self advanceQueue];
}

- (void)minimizeToMiniPlayer
{
    if (![self canMinimize]) { [self resetMinimizeDrag]; return; }
    self.playerView.advancedGesturesEnabled = NO;
    [self rememberPosition];
    TBPlaybackSession *session = self.playbackSession;
    session.statsPosition = self.playerView.statsView.preferredOrigin;
    session.watchInfo = self.info;
    session.relatedVisible = self.relatedVisible;
    session.captionTrack = self.captionTrack;
    session.captionCues = self.captionCues;
    session.captionsInfoFetched = self.captionsInfoFetched && !self.captionsInfoTask;
    session.player = self.player;
    session.video = self.video;
    session.source = self.source;
    session.playQueue = self.playQueue;
    session.quality = self.quality;
    session.currentVariant = self.currentVariant;
    session.position = self.item ? CMTimeGetSeconds(self.player.currentTime) : 0;
    if (!isfinite(session.position)) session.position = 0;
    session.pendingSeek = self.pendingSeek;
    if (self.pendingSeek >= 0) session.position = self.pendingSeek;
    session.wantsToPlay = self.wantsToPlay;
    session.ended = self.ended;
    session.loopVideo = self.loopVideo;
    session.proxyGeneration = self.proxyGeneration;
    session.playbackRate = [self appliedRate];
    if (self.wantsToPlay && self.player.rate > 0.01f) session.playbackRate = self.player.rate;
    else if (!TBModernIOS() && self.source.hasHLS && !self.speedMP4 && session.playbackRate > 1.0f &&
             self.verifiedLegacyRate < session.playbackRate - 0.01f) session.playbackRate = 1.0f;
    session.chosenRate = self.playbackRate;
    session.verifiedLegacyRate = self.verifiedLegacyRate;
    session.rejectedLegacyRate = self.rejectedLegacyRate;
    session.speedLookupFailed = self.speedLookupFailed;
    session.speedMP4 = self.speedMP4;
    session.manualMP4 = self.manualMP4;
    // Transfer the original player-backed view, keeping its AVPlayerLayer.player unchanged.
    [self detachItem];
    session.videoSurface = self.minimizeSurface ?: [self.playerView takeVideoSurface];
    self.minimizeSurface = nil;
    [TBMiniPlayer shared].onExpand = ^BOOL(TBPlaybackSession *s) {
        UIViewController *presenter = [TBNavigator presenterFrom:nil];
        if (!presenter || !presenter.view.window || presenter.isBeingPresented || presenter.isBeingDismissed || presenter.presentedViewController) return NO;
        TBWatchViewController *watch = [[TBWatchViewController alloc] initWithSession:s];
        watch.modalPresentationStyle = UIModalPresentationFullScreen;
        [presenter presentViewController:watch animated:NO completion:nil];
        return YES;
    };
    self.playbackSession = nil;
    self.loadTask = nil;
    self.infoTask = nil;
    [[TBMiniPlayer shared] showSession:session];
    [self.minimizeBar removeFromSuperview];
    self.minimizeBar = nil;
    self.player = nil;
    self.source = nil;
    self.handedOffPlayback = YES;
    self.wantsToPlay = NO;
    [self teardownPlayback];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[TBMiniPlayer shared] resumeSessionIfNeeded:session];
    [self dismissViewControllerAnimated:NO completion:^{
        [[TBMiniPlayer shared] resumeSessionIfNeeded:session];
        TBModernStatusBarChanged([TBNavigator presenterFrom:nil]);
    }];
}

- (BOOL)canMinimize
{
    return self.playbackSession && !self.playbackSession.restartStarted && !self.loopingSeek && !self.audioSwitchPending && !self.playerView.retryHandler &&
        (self.loadTask || (self.item && self.item.status != AVPlayerItemStatusFailed && self.source));
}

- (void)beginMinimizeDrag
{
    [self resetPanelTransition];
    self.minimizeDragging = YES;
    self.playerView.statsView.hidden = YES;
    self.minimizeStartFrame = self.playerView.frame;
    self.minimizeTargetFrame = [[TBMiniPlayer shared] videoRectInView:self.view];
    self.minimizeControlsVisible = self.playerView.controlsVisible;
    [self.playerView showControls:NO animated:NO];
    UIView *under = self.presentingViewController.view;
    if (under.bounds.size.width > 0 && under.bounds.size.height > 0) {
        UIGraphicsBeginImageContextWithOptions(under.bounds.size, YES, [UIScreen mainScreen].scale);
        CGContextRef context = UIGraphicsGetCurrentContext();
        if (context) {
            [under.layer renderInContext:context];
            self.minimizeBackdrop = [[UIImageView alloc] initWithImage:UIGraphicsGetImageFromCurrentImageContext()];
        }
        UIGraphicsEndImageContext();
        self.minimizeBackdrop.contentMode = UIViewContentModeScaleAspectFill;
        self.minimizeBackdrop.clipsToBounds = YES;
        CGRect rect = [under convertRect:under.bounds toView:under.window];
        if (under.window && under.window != self.view.window) rect = [under.window convertRect:rect toWindow:self.view.window];
        CGRect target = under.window ? [self.view convertRect:rect fromView:self.view.window] : self.view.bounds;
        self.minimizeBackdrop.center = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
        self.minimizeBackdrop.bounds = under.bounds;
        if (under.window) {
            CGPoint origin = [under convertPoint:CGPointZero toView:self.view];
            CGPoint edge = [under convertPoint:CGPointMake(1, 0) toView:self.view];
            self.minimizeBackdrop.transform = CGAffineTransformMakeRotation(atan2(edge.y - origin.y, edge.x - origin.x));
        }
        if (self.minimizeBackdrop) [self.view insertSubview:self.minimizeBackdrop atIndex:0];
    }
    self.minimizeBar = [[TBMiniPlayer shared] barPreviewInView:self.view title:self.video.title playing:self.wantsToPlay replay:self.ended];
    self.minimizeBar.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height - CGRectGetMinY(self.minimizeBar.frame));
    [self.view insertSubview:self.minimizeBar aboveSubview:self.playerView];
    self.minimizeSurface = [self.playerView takeVideoSurface];
    self.playerView.backgroundColor = [UIColor clearColor];
    if (self.minimizeSurface) {
        [self.view insertSubview:self.minimizeSurface aboveSubview:self.minimizeBar];
        self.minimizeSurface.frame = self.minimizeStartFrame;
    }
    self.captionLabel.alpha = 0;
    self.skipLabel.alpha = 0;
}

- (void)updateMinimizeDrag:(CGFloat)distance
{
    CGFloat range = MAX(100, self.view.bounds.size.height * 0.45f);
    CGFloat progress = MAX(0, MIN(1, distance / range));
    CGRect start = self.minimizeStartFrame, end = self.minimizeTargetFrame;
    self.minimizeBar.transform = CGAffineTransformMakeTranslation(0, (self.view.bounds.size.height - end.origin.y) * (1 - progress));
    self.minimizeSurface.frame = CGRectMake(start.origin.x + (end.origin.x - start.origin.x) * progress,
        start.origin.y + (end.origin.y - start.origin.y) * progress,
        start.size.width + (end.size.width - start.size.width) * progress,
        start.size.height + (end.size.height - start.size.height) * progress);
    self.tableView.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height * progress);
    self.relatedTable.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height * progress);
    self.panelContent.transform = CGAffineTransformMakeTranslation(0, self.commentsContainer.bounds.size.height * progress);
    self.commentsContainer.alpha = 1 - progress;
    self.tableView.alpha = 1 - progress;
    self.relatedTable.alpha = 1 - progress;
}

- (void)resetMinimizeDrag
{
    if (!self.minimizeDragging) return;
    self.completingMinimizeDrag = NO;
    [UIView animateWithDuration:0.2 animations:^{
        self.minimizeSurface.frame = self.minimizeStartFrame;
        self.minimizeBar.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height - self.minimizeTargetFrame.origin.y);
        self.tableView.transform = CGAffineTransformIdentity;
        self.relatedTable.transform = CGAffineTransformIdentity;
        self.tableView.alpha = 1;
        self.relatedTable.alpha = 1;
        self.panelContent.transform = CGAffineTransformIdentity;
        self.commentsContainer.alpha = 1;
        self.captionLabel.alpha = 1;
        self.skipLabel.alpha = 1;
    } completion:^(BOOL finished) {
        if (self.minimizeSurface) [self.playerView adoptVideoSurface:self.minimizeSurface player:self.player];
        self.minimizeSurface = nil;
        self.playerView.backgroundColor = [UIColor blackColor];
        [self.minimizeBar removeFromSuperview];
        self.minimizeBar = nil;
        [self.minimizeBackdrop removeFromSuperview];
        self.minimizeBackdrop = nil;
        self.minimizeDragging = NO;
        self.playerView.statsView.hidden = NO;
        [self.playerView showControls:self.minimizeControlsVisible animated:NO];
        [self.view setNeedsLayout];
    }];
}

- (void)completeMinimizeDrag
{
    if (!self.minimizeDragging || self.completingMinimizeDrag) return;
    if (![self canMinimize]) { [self resetMinimizeDrag]; return; }
    TBPlaybackSession *session = self.playbackSession;
    self.completingMinimizeDrag = YES;
    self.view.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self updateMinimizeDrag:self.view.bounds.size.height];
    } completion:^(BOOL finished) {
        self.view.userInteractionEnabled = YES;
        if (self.playbackSession == session && [self canMinimize]) [self minimizeToMiniPlayer];
        else [self resetMinimizeDrag];
    }];
}

- (void)playerView:(TBPlayerView *)view minimizeDrag:(UIPanGestureRecognizer *)gesture
{
    CGFloat distance = MAX(0, [gesture translationInView:self.view].y);
    switch (gesture.state) {
        case UIGestureRecognizerStateBegan:
            if (!self.minimizeDragging && ![self videoFillsScreen] && [self canMinimize]) [self beginMinimizeDrag];
            break;
        case UIGestureRecognizerStateChanged:
            if (self.minimizeDragging && !self.completingMinimizeDrag) [self updateMinimizeDrag:distance];
            break;
        case UIGestureRecognizerStateEnded: {
            if (!self.minimizeDragging || self.completingMinimizeDrag) break;
            CGFloat velocity = [gesture velocityInView:self.view].y;
            BOOL minimize = ![self videoFillsScreen] && [self canMinimize] &&
                (distance > MIN(100, self.view.bounds.size.height * 0.2f) || (distance > 25 && velocity > 650));
            if (!minimize) { [self resetMinimizeDrag]; break; }
            [self completeMinimizeDrag];
            break;
        }
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            if (self.minimizeDragging && !self.completingMinimizeDrag) [self resetMinimizeDrag];
            break;
        default: break;
    }
}

#pragma mark - Captions

- (void)loadCaptions
{
    self.captionCues = nil;
    self.captionLabel.hidden = YES;
    NSString *videoId = self.video.videoId;
    __weak TBWatchViewController *weakSelf = self;
    if (self.captionsInfoTask && !self.source.info.captionTracks.count) return;
    if (!self.source.info.captionTracks.count && !self.source.isLive && !self.captionsInfoFetched) {
        self.captionsInfoFetched = YES;
        [self.captionsInfoTask cancel];
        NSUInteger generation = ++self.captionGeneration;
        self.captionsInfoTask = [TBInnertube player:videoId client:TBClientIOS completion:^(TBPlayerInfo *iosInfo, NSError *error) {
            TBWatchViewController *s = weakSelf;
            if (!s || generation != s.captionGeneration || ![s.video.videoId isEqualToString:videoId] || !s.source.info) return;
            s.captionsInfoTask = nil;
            if (iosInfo.captionTracks.count) {
                s.source.info.captionTracks = iosInfo.captionTracks;
                [s reloadWatchTables];
                [s loadCaptions];
            } else if (error && [TBSettings captionsEnabled]) {
                if (!s.suppressCaptionNotice) [s.playerView showNotice:L(@"The captions could not be loaded.")];
                TBPlaybackLog(@"Caption metadata: %@", error.localizedDescription);
            }
        }];
        return;
    }
    TBCaptionTrack *track = [TBCaptions preferredTrackIn:self.source.info.captionTracks];
    [self applyCaptionTrack:track];
}

- (void)selectCaptionTrack:(TBCaptionTrack *)track
{
    self.suppressCaptionNotice = NO;
    [self applyCaptionTrack:track];
}

- (void)applyCaptionTrack:(TBCaptionTrack *)track
{
    NSUInteger generation = ++self.captionGeneration;
    [self.captionsInfoTask cancel];
    self.captionsInfoTask = nil;
    [self.captionsTask cancel];
    self.captionsTask = nil;
    self.captionTrack = track;
    self.captionCues = nil;
    self.captionLabel.hidden = YES;
    if (!track) return;
    NSString *videoId = self.video.videoId;
    __weak TBWatchViewController *weakSelf = self;
    self.captionsTask = [TBCaptions loadTrack:track completion:^(NSArray *cues, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || generation != s.captionGeneration || ![s.video.videoId isEqualToString:videoId]) return;
        s.captionsTask = nil;
        if (error || !cues.count) {
            s.captionTrack = nil;
            if (!s.suppressCaptionNotice) [s.playerView showNotice:L(@"The captions could not be loaded.")];
            TBPlaybackLog(@"Captions: %@", error.localizedDescription ?: @"No cues");
            return;
        }
        s.captionCues = cues;
    }];
}

#pragma mark - Tick

- (void)setStatsVisible:(BOOL)visible
{
    self.playbackSession.statsVisible = visible;
    [self.playerView.statsView removeFromSuperview];
    self.playerView.statsView = nil;
    if (!visible) return;
    TBPlaybackStatsView *stats = [[TBPlaybackStatsView alloc] initWithFrame:CGRectZero];
    stats.preferredOrigin = self.playbackSession.statsPosition;
    __weak TBWatchViewController *weakSelf = self;
    stats.onClose = ^{ [weakSelf setStatsVisible:NO]; };
    self.playerView.statsView = stats;
    [self.playerView addSubview:stats];
    [stats placeInPlayer:self.playerView];
    [stats updateForPlayer:self.playerView source:self.source videoID:self.video.videoId];
    self.lastStatsUpdate = CACurrentMediaTime();
}

- (void)tick
{
    TBPlaybackStatsView *stats = self.playerView.statsView;
    if (stats && !stats.hidden && self.watchVisible && !self.inBackground && !self.minimizeDragging &&
        CACurrentMediaTime() - self.lastStatsUpdate >= 0.98) {
        self.lastStatsUpdate = CACurrentMediaTime();
        [stats updateForPlayer:self.playerView source:self.source videoID:self.video.videoId];
    }
    if (!self.inBackground) [self rotateFullscreenIfNeeded];
    if (!self.item || self.playerView.retryHandler) return;
    if (self.playbackSession.restartStarted) {
        if (self.inBackground && ![TBSettings backgroundAudio]) return;
        self.playbackSession.wantsToPlay = self.wantsToPlay;
        if ([self.playbackSession restartTimedOutAt:[NSDate timeIntervalSinceReferenceDate]]) {
            [self recoverRestart];
            return;
        }
        if (self.playbackSession.restartStarted) {
            if (self.player.rate == 0 && self.itemReady) [self resumePlayback];
            return;
        }
        [self.playerView setBuffering:NO];
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
    if (self.playbackStarted > 0 && [self.playerView.playerLayer respondsToSelector:@selector(isReadyForDisplay)] && self.playerView.playerLayer.readyForDisplay) {
#pragma clang diagnostic pop
        TBPlaybackLog(@"First playable frame %@: %.2f s", self.video.videoId, [NSDate timeIntervalSinceReferenceDate] - self.playbackStarted);
        self.playbackStarted = 0;
    }
    if (!self.inBackground && self.view.window) {
        [self updateIdleTimer];
        if (self.wantsToPlay && self.itemReady && !self.ended) {
            if (!self.minimizeDragging && self.player && self.playerView.player != self.player) self.playerView.player = self.player;
            for (AVPlayerItemTrack *t in self.item.tracks) {
                if ([t.assetTrack.mediaType isEqualToString:AVMediaTypeVideo] && !t.enabled) t.enabled = YES;
            }
        }
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    double position = CMTimeGetSeconds(self.player.currentTime);
    BOOL validPosition = isfinite(position);
    if (!validPosition) position = 0;
    if (!self.source.isLive) {
        double duration = CMTimeGetSeconds(self.item.duration);
        // Some legacy players stop at the final frame without delivering the end notification.
        if (self.itemReady && self.wantsToPlay && !self.ended && isfinite(duration) && duration > 0 &&
            position > 0 && position >= duration - 0.1 && fabs(position - self.lastPosition) <= 0.01 &&
            now - self.lastProgressTime > 1.5) {
            [self finishPlayback];
            return;
        }
        if (!isfinite(duration) || duration <= 0) duration = self.video.lengthSeconds;
        AVPlayerItem *item = self.item;
        [self checkLegacyRateAtPosition:position];
        if (self.item != item) return;
        if (!self.ended && duration > 0) [self.playerView setProgress:position / duration duration:duration position:position];
        // SponsorBlock: a segment that starts here is jumped over
        if (self.wantsToPlay && self.itemReady) {
            for (TBSponsorSegment *seg in self.sponsorSegments) {
                if (position >= seg.start && position < seg.end - 0.5 && fabs(seg.end - self.lastSkippedEnd) > 0.1) {
                    self.lastSkippedEnd = seg.end;
                    [self resetRateProbe];
                    // Seeking through the final segment can leave older players at EOF without an end notification.
                    double declaredDuration = self.video.lengthSeconds;
                    BOOL endsVideo = duration > 0 && seg.end >= duration - 0.5;
                    if (declaredDuration > 0 && fabs(duration - declaredDuration) < 2.0 && seg.end >= declaredDuration - 0.5) endsVideo = YES;
                    if (endsVideo) {
                        [self finishPlayback];
                        return;
                    }
                    self.ignoreJumpsUntil = CACurrentMediaTime() + 3;
                    [[TBMediaProxy shared] resetBufferEstimate];
                    [self.player seekToTime:CMTimeMakeWithSeconds(seg.end, 600)];
                    self.skipLabel.text = [NSString stringWithFormat:L(@"Skipped: %@"), [seg title]];
                    self.skipLabel.hidden = NO;
                    self.skipNoteUntil = now + 3;
                    TBPlaybackLog(@"SponsorBlock: skipped %@ %.0f-%.0f", seg.category, seg.start, seg.end);
                    break;
                }
            }
        }
        // captions
        if (!self.ended && self.captionCues.count) {
            TBCaptionCue *cue = [TBCaptions cueAtTime:position inCues:self.captionCues];
            if (cue && ![cue.text isEqualToString:self.captionLabel.text]) { self.captionLabel.text = cue.text; [self layoutOverlays]; }
            self.captionLabel.hidden = !cue || self.inBackground;
        } else {
            self.captionLabel.hidden = YES;
        }
    }
    if (!self.skipLabel.hidden && now > self.skipNoteUntil) self.skipLabel.hidden = YES;
    if (self.audioSwitchPending && self.itemReady && (!self.wantsToPlay || (position > 0 && self.lastPosition >= 0 && fabs(position - self.lastPosition) > 0.01))) {
        self.audioSwitchPending = NO;
        self.previousAudioChoice = nil;
    }
    NSTimeInterval sample = CACurrentMediaTime();
    NSTimeInterval elapsed = sample - self.lastPositionSample;
    if (validPosition && self.lastPositionSample > 0 && elapsed < 2 && self.lastPosition >= 0 && !self.inBackground &&
        self.itemReady && self.wantsToPlay && !self.ended && !self.loopingSeek && !self.source.isLive &&
        sample > self.ignoreJumpsUntil && (position < self.lastPosition - 1 || position > self.lastPosition + elapsed * 2 + 2)) {
        TBPlaybackLog(@"Unexpected position change from %.2f s: %@", self.lastPosition, [self playbackContext]);
    }
    self.lastPositionSample = validPosition ? sample : 0;
    // progress watch: a playing video whose position does not move for a long time is started again
    if (fabs(position - self.lastPosition) > 0.01) {
        self.lastPosition = position;
        self.lastProgressTime = now;
    } else if (self.wantsToPlay && self.itemReady && !self.ended && now - self.lastProgressTime > TBStallReloadAfter) {
        TBPlaybackLog(@"No progress for %.0f s, reloading: %@", now - self.lastProgressTime, [self playbackContext]);
        self.lastProgressTime = now;
        if (self.audioSwitchPending) [self handlePlaybackFailure:TBMakeError(TBErrorNetwork, L(@"Audio track unavailable."))];
        else if (self.source.isLive) [self handlePlaybackFailure:TBMakeError(TBErrorNetwork, L(@"The stream could not be played. It may have ended, or the connection is too slow."))];
        else if (!TBModernIOS() && (!self.source.hasHLS || self.speedMP4) && self.playbackRate > 1.0f && [self itemTakesRate:self.playbackRate] && !self.holdingFast) {
            [self rejectLegacyRate];
        }
        else { [self.player pause]; [self resumePlayback]; }
    }
    if (self.source.isLive) self.playerView.statusText = self.info.viewsText ?: @"";
    if (!self.source.isLive && ((NSInteger)now % 15 == 0)) [self rememberPosition];
}

#pragma mark - Now playing

- (void)updateNowPlaying
{
    if (!self.handedOffPlayback) TBUpdateNowPlaying(self.video, self);
}

- (void)remoteControlReceivedWithEvent:(UIEvent *)event
{
    if (event.type != UIEventTypeRemoteControl) return;
    switch (event.subtype) {
        case UIEventSubtypeRemoteControlTogglePlayPause: [self playerViewDidTapPlayPause:self.playerView]; break;
        case UIEventSubtypeRemoteControlPlay: if (!self.wantsToPlay) [self playerViewDidTapPlayPause:self.playerView]; break;
        case UIEventSubtypeRemoteControlPause: if (self.wantsToPlay) [self playerViewDidTapPlayPause:self.playerView]; break;
        case UIEventSubtypeRemoteControlNextTrack: { if (self.playQueue) [self advanceQueue]; else { TBVideo *next = [self relatedNextVideo]; if (next) [self loadVideo:next]; } break; }
        default: break;
    }
}

#pragma mark - Background

- (void)didEnterBackground
{
    [self cancelAutoplay];
    [self.playerView stopVolumeObservation];
    [self resetRateProbe];
    self.inBackground = YES;
    self.playerView.statsView.hidden = YES;
    [self updateIdleTimer];
    if (self.wantsToPlay && [TBSettings backgroundAudio] && !self.ended) {
        // without a picture to draw the sound goes on; with the layer attached iOS pauses the player
        self.playerView.player = nil;
        __weak TBWatchViewController *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            TBWatchViewController *s = weakSelf;
            if (s && s.inBackground && s.wantsToPlay) [s resumePlayback];
        });
    } else if (self.wantsToPlay) {
        [self.player pause];
        self.pausedAt = [NSDate timeIntervalSinceReferenceDate];
    }
    [self rememberPosition];
}

- (void)willEnterForeground
{
    self.inBackground = NO;
    self.playerView.statsView.hidden = !self.watchVisible;
    self.lastPositionSample = 0;
    if (self.view.window && !self.presentedViewController) [self.playerView startVolumeObservation];
    self.playerView.player = self.player;
    [self updateIdleTimer];
    TBMediaProxy *proxy = [TBMediaProxy shared];
    [proxy ensureRunning];
    if (proxy.generation != self.proxyGeneration && !self.ended && !self.playerView.retryHandler && self.source) {
        if (!self.source.isLive && self.item) self.pendingSeek = MAX(0, CMTimeGetSeconds(self.player.currentTime));
        [self playSource];
        return;
    }
    if (self.wantsToPlay && !self.ended) {
        if (self.source.isLive && ![TBSettings backgroundAudio] && [NSDate timeIntervalSinceReferenceDate] - self.pausedAt > 60) [self playSource];
        else [self resumePlayback];
    }
    [self updateStatusBar];
}

#pragma mark - Player view delegate

- (void)playerViewDidTapPlayPause:(TBPlayerView *)view
{
    [self cancelAutoplay];
    if (self.loadTask && !self.item) {
        self.wantsToPlay = !self.wantsToPlay;
        self.playerView.playing = self.wantsToPlay;
        return;
    }
    if (!self.ended && self.playerView.retryHandler) { [self retryTapped]; return; }
    if (self.ended) {
        self.lastSkippedEnd = -1;
        if (self.waitingForRecording || self.source.isLive || !self.item ||
            self.item.status == AVPlayerItemStatusFailed || [TBMediaProxy shared].generation != self.proxyGeneration) {
            self.pendingSeek = 0;
            [self retryTapped];
            return;
        }
        self.ended = NO;
        self.wantsToPlay = YES;
        self.playerView.retryHandler = nil;
        [self.playerView showMessage:nil retryTitle:nil];
        self.lastPosition = -1;
        self.lastProgressTime = [NSDate timeIntervalSinceReferenceDate];
        self.automaticReloads = 0;
        BOOL wantMP4 = !self.source.audioChoice && self.source.progressiveURL.length && (self.manualMP4 || [self rateNeedsMP4:self.playbackRate]);
        if (self.pendingSeek >= 0 || wantMP4 != self.speedMP4) {
            self.pendingSeek = 0;
            self.speedMP4 = wantMP4;
            [self playSource];
        } else {
            [self restartPlayback];
            if ([self rateNeedsMP4:self.playbackRate] && !self.speedMP4) [self fetchProgressiveForSpeed];
        }
        self.playerView.playing = YES;
        self.playerView.controlsLocked = NO;
        [self updateIdleTimer];
        return;
    }
    if (self.wantsToPlay) {
        self.wantsToPlay = NO;
        self.player.rate = 0;
        [self resetRateProbe];
        [self.playerView setBuffering:NO];
        self.pausedAt = [NSDate timeIntervalSinceReferenceDate];
        self.playerView.playing = NO;
        self.playerView.controlsLocked = YES;
        [self rememberPosition];
    } else {
        self.wantsToPlay = YES;
        self.playerView.playing = YES;
        self.playerView.controlsLocked = NO;
        if (self.source.isLive && [NSDate timeIntervalSinceReferenceDate] - self.pausedAt > 60) [self playSource];
        else [self resumePlayback];
    }
    [self updateIdleTimer];
}

- (void)playerViewDidTapClose:(TBPlayerView *)view
{
    if ([self videoFillsScreen]) { [self playerViewDidTapFullscreen:view]; return; }
    [self teardownPlayback];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)playerViewDidTapMinimize:(TBPlayerView *)view
{
    if (self.minimizeDragging || ![self canMinimize]) return;
    [self beginMinimizeDrag];
    [self completeMinimizeDrag];
}

- (void)showSheet:(UIActionSheet *)sheet kind:(NSInteger)kind anchor:(UIView *)anchor
{
    sheet.cancelButtonIndex = [sheet addButtonWithTitle:L(@"Cancel")];
    self.pendingSheet = kind;
    if (TBIsPad() && anchor.window) [sheet showFromRect:anchor.bounds inView:anchor animated:YES];
    else [sheet showInView:self.view];
}

- (void)playerViewDidTapSettings:(TBPlayerView *)view fromView:(UIView *)anchor
{
    if (!self.source || self.audioSwitchPending) return;
    self.settingsAnchor = anchor;
    UIActionSheet *sheet = [[RetroActionSheet alloc] initWithTitle:L(@"Playback settings") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    NSMutableArray *actions = [NSMutableArray array];
    [actions addObject:@"quality"];
    [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@: %@", L(@"Quality"), view.qualityTitle ?: L(@"Auto")]];
    if (!self.source.isLive) {
        [actions addObject:@"speed"];
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@: %@", L(@"Speed"), view.speedTitle ?: @"1x"]];
        [actions addObject:@"autoplay"];
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@: %@", L(@"Autoplay next video"),
                                   self.playQueue ? L(@"On (playlist)") : ([TBSettings autoplayNext] ? L(@"On") : L(@"Off"))]];
        [actions addObject:@"loop"];
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@: %@", L(@"Loop"), self.loopVideo ? L(@"On") : L(@"Off")]];
    }
    if ([self.source audioChoicesForLanguage:[TBSettings contentLanguage]].count || self.source.audioChoice) {
        [actions addObject:@"audio"];
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@: %@", L(@"Audio track"), [self audioChoiceTitle:self.source.audioChoice]]];
    }
    [actions addObject:@"captions"];
    [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@: %@", L(@"Captions"), self.captionTrack.name ?: (self.source.info.captionTracks.count ? L(@"Off") : (self.captionsInfoTask ? L(@"Loading...") : L(@"Unavailable")))]];
    [actions addObject:@"stats"];
    [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@%@", L(@"Stats for Nerds"), self.playerView.statsView ? @" ✓" : @""]];
    self.settingsActions = actions;
    [self showSheet:sheet kind:6 anchor:anchor];
}

- (NSString *)audioChoiceTitle:(id)choice
{
    if ([choice isKindOfClass:[TBAudioRendition class]]) return [(TBAudioRendition *)choice name] ?: L(@"Audio track");
    if ([choice isKindOfClass:[TBProgressiveFormat class]]) {
        TBProgressiveFormat *format = choice;
        return format.audioTrackName.length ? format.audioTrackName : (format.audioTrackId ?: format.languageCode);
    }
    return L(@"Original");
}

- (void)showAudioSheetFrom:(UIView *)anchor
{
    if (self.audioSwitchPending) return;
    self.audioChoices = [self.source audioChoicesForLanguage:[TBSettings contentLanguage]];
    UIActionSheet *sheet = [[RetroActionSheet alloc] initWithTitle:L(@"Audio track") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@%@", L(@"Original"), self.source.audioChoice ? @"" : @" \u2713"]];
    for (id choice in self.audioChoices)
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@%@", [self audioChoiceTitle:choice], choice == self.source.audioChoice ? @" \u2713" : @""]];
    [self showSheet:sheet kind:8 anchor:anchor];
}

- (void)chooseAudio:(id)choice
{
    if (!self.source || self.audioSwitchPending || choice == self.source.audioChoice) return;
    [self.speedTask cancel]; self.speedTask = nil;
    [self.qualityProbeTask cancel]; self.qualityProbeTask = nil; self.qualityProbeGeneration++;
    self.previousAudioChoice = self.source.audioChoice;
    self.source.audioChoice = choice;
    if (choice) self.manualMP4 = NO;
    self.audioSwitchPending = YES;
    self.speedLookupFailed = NO;
    self.verifiedLegacyRate = 0;
    self.rejectedLegacyRate = 0;
    self.pendingSeek = self.ended ? 0 : CMTimeGetSeconds(self.player.currentTime);
    if (!isfinite(self.pendingSeek) || self.pendingSeek < 0) self.pendingSeek = 0;
    if (self.ended) {
        self.ended = NO;
        self.playerView.replay = NO;
    }
    TBPlaybackLog(@"Audio selection %@: %@", self.video.videoId, [self audioChoiceTitle:choice]);
    [self playSource];
}

- (void)showCaptionSheetFrom:(UIView *)anchor
{
    NSArray *tracks = self.source.info.captionTracks;
    if (!tracks.count) { [TBUtils alertWithTitle:L(@"Captions") message:self.captionsInfoTask ? L(@"Loading...") : L(@"Unavailable")]; return; }
    UIActionSheet *sheet = [[RetroActionSheet alloc] initWithTitle:L(@"Captions") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@%@", L(@"Off"), self.captionTrack ? @"" : @" \u2713"]];
    for (TBCaptionTrack *t in tracks) [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@%@", t.name ?: t.languageCode, t == self.captionTrack ? @" \u2713" : @""]];
    [self showSheet:sheet kind:4 anchor:anchor];
}

- (void)selectVerifiedMP4
{
    [self.qualityProbeTask cancel];
    NSUInteger generation = ++self.qualityProbeGeneration;
    TBPlaybackSource *source = self.source;
    NSDictionary *headers = source.progressiveUserAgent.length ? @{@"User-Agent": source.progressiveUserAgent} : nil;
    __weak TBWatchViewController *weakSelf = self;
    self.qualityProbeTask = [TBHTTP request:@"HEAD" url:source.progressiveURL headers:headers body:nil retries:0 completion:^(NSInteger status, NSData *data, NSDictionary *responseHeaders, NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || s.source != source || s.qualityProbeGeneration != generation) return;
        s.qualityProbeTask = nil;
        NSString *type = [responseHeaders[@"content-type"] lowercaseString];
        if (error || (status != 200 && status != 206) || [type hasPrefix:@"text/"]) {
            TBPlaybackLog(@"Manual MP4 refused: HTTP %ld", (long)status);
            source.progressiveURL = nil;
            [TBUtils alertWithTitle:L(@"Quality") message:L(@"The MP4 stream is unavailable.")];
            return;
        }
        if (source.audioChoice) return;
        s.manualMP4 = YES;
        s.verifiedLegacyRate = 0;
        s.rejectedLegacyRate = 0;
        s.speedLookupFailed = NO;
        double position = s.ended ? 0 : CMTimeGetSeconds(s.player.currentTime);
        s.pendingSeek = isfinite(position) ? MAX(0, position) : 0;
        if (!s.ended) [s playSource];
    }];
}

- (void)updateQualityTitle
{
    TBVariant *variant = self.source.selectedVariant;
    NSString *label = [variant title];
    if (!variant) {
        TBProgressiveFormat *track = [self.source.audioChoice isKindOfClass:[TBProgressiveFormat class]] ? self.source.audioChoice : nil;
        NSInteger height = track ? track.height : self.source.progressiveHeight;
        label = height > 0 ? [NSString stringWithFormat:@"%ldp", (long)height] : L(@"Video");
        if (self.manualMP4 || self.speedMP4) label = [label stringByAppendingString:@" (MP4)"];
    }
    self.playerView.qualityTitle = self.quality.intValue || self.speedMP4 ? label :
        [NSString stringWithFormat:@"%@ (%@)", L(@"Auto"), label];
}

- (void)showQualitySheetFrom:(UIView *)anchor
{
    UIActionSheet *sheet = [[RetroActionSheet alloc] initWithTitle:L(@"Quality") delegate:self cancelButtonTitle:nil destructiveButtonTitle:nil otherButtonTitles:nil];
    NSMutableArray *choices = [NSMutableArray array];
    if (self.source.hasHLS || !self.quality.intValue) {
        [choices addObject:TBQualityAuto];
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@%@", (!self.quality.intValue && !self.speedMP4) ? self.playerView.qualityTitle : L(@"Auto"), (!self.quality.intValue && !self.speedMP4) ? @" \u2713" : @""]];
        for (TBVariant *v in [self.source availableVariants]) {
            NSString *key = [v qualityKey];
            if ([choices containsObject:key]) continue;
            [choices addObject:key];
            [sheet addButtonWithTitle:[NSString stringWithFormat:@"%@%@", [v title], !self.speedMP4 && [key isEqualToString:[self.currentVariant qualityKey]] ? @" \u2713" : @""]];
        }
    }
    if (self.source.progressiveURL.length && self.source.progressiveHeight == 360 && !self.source.audioChoice && !self.source.isLive) {
        [choices addObject:@"mp4-360"];
        [sheet addButtonWithTitle:[NSString stringWithFormat:@"360p (MP4)%@", self.speedMP4 ? @" \u2713" : @""]];
    } else if (!self.source.hasHLS && !choices.count) {
        [choices addObject:self.quality ?: TBQualityAuto];
        [sheet addButtonWithTitle:self.playerView.qualityTitle ?: L(@"Video")];
    }
    self.qualityChoices = choices;
    [self showSheet:sheet kind:1 anchor:anchor];
}

- (void)playerViewDidTapChat:(TBPlayerView *)view
{
}


- (BOOL)playerView:(TBPlayerView *)view holdsFastForward:(BOOL)holding
{
    if (!holding) {
        if (!self.holdingFast) return NO;
        self.holdingFast = NO;
        [self resetRateProbe];
        [self applyRate];
        return YES;
    }
    // A hold uses the current ready rendition. Do not retry a rejected legacy HLS rate or
    // initiate a network lookup or item replacement for a transient gesture.
    if (self.source.isLive || !self.wantsToPlay || !self.itemReady || self.ended || self.player.rate < 0.01f) return NO;
    if (!TBModernIOS()) {
        if ((self.source.hasHLS && !self.speedMP4) || self.rejectedLegacyRate > 1.0f) return NO;
        if (self.verifiedLegacyRate < 1.99f) return NO;
    }
    self.holdingFast = YES;
    [self resetRateProbe];
    [self applyRate];
    if (self.player.rate < 1.99f) {
        self.holdingFast = NO;
        [self applyRate];
        return NO;
    }
    return YES;
}

- (void)rotateFullscreenIfNeeded
{
    if (TBIsPad() || !self.fullscreen || self.requestedFullscreenRotation || !UIInterfaceOrientationIsPortrait(self.priorOrientation)) return;
    CGSize size = self.item.presentationSize;
    if (size.width <= 0 || size.height <= 0) return;
    self.requestedFullscreenRotation = YES;
    if (size.width > size.height && UIInterfaceOrientationIsPortrait(self.interfaceOrientation))
        TBModernRotateToOrientation(self, UIInterfaceOrientationLandscapeRight);
}

- (void)cancelFullscreenDrag
{
    if (!self.fullscreenDragging) return;
    self.fullscreenDragging = NO;
    self.playerView.frame = self.fullscreenStartFrame;
    [self.playerView showControls:self.fullscreenControlsVisible animated:NO];
    [self.view setNeedsLayout];
}

- (void)playerView:(TBPlayerView *)view fullscreenDrag:(UIPanGestureRecognizer *)gesture
{
    BOOL exiting = [self videoFillsScreen];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        if (self.minimizeDragging || self.expandingSession || !self.watchVisible) return;
        [self resetPanelTransition];
        [self cancelAutoplay];
        self.fullscreenDragging = YES;
        self.fullscreenStartFrame = view.frame;
        self.fullscreenControlsVisible = view.controlsVisible;
        [view showControls:NO animated:NO];
    }
    if (!self.fullscreenDragging) return;
    CGFloat direction = exiting ? 1 : -1;
    CGFloat distance = direction * [gesture translationInView:self.view].y;
    CGFloat progress = MAX(0, MIN(1, distance / MAX(120, self.view.bounds.size.height * 0.45)));
    if (gesture.state == UIGestureRecognizerStateChanged || gesture.state == UIGestureRecognizerStateBegan) {
        CGRect start = self.fullscreenStartFrame;
        CGRect end = self.view.bounds;
        if (exiting) {
            CGFloat top = TBModernTopInset(self.view, 20);
            end = TBWatchVideoFrame(end, top, [TBSettings cinemaMode]);
        }
        view.frame = CGRectMake(start.origin.x + (end.origin.x - start.origin.x) * progress,
                                start.origin.y + (end.origin.y - start.origin.y) * progress,
                                start.size.width + (end.size.width - start.size.width) * progress,
                                start.size.height + (end.size.height - start.size.height) * progress);
        [self layoutOverlays];
        return;
    }
    CGFloat speed = direction * [gesture velocityInView:self.view].y;
    BOOL commit = gesture.state == UIGestureRecognizerStateEnded && (progress >= 1.0 / 3 || (distance > 20 && speed > 650));
    if (commit) {
        self.fullscreenDragging = NO;
        [self playerViewDidTapFullscreen:view];
        [view showControls:self.fullscreenControlsVisible animated:YES];
    } else {
        [UIView animateWithDuration:0.2 animations:^{
            [self cancelFullscreenDrag];
            [self.view layoutIfNeeded];
        }];
    }
}

- (void)playerViewDidTapFullscreen:(TBPlayerView *)view
{
    [self resetPanelTransition];
    BOOL exiting = [self videoFillsScreen];
    UIInterfaceOrientation orientation = self.interfaceOrientation;
    self.fullscreen = !exiting;
    if (!TBIsPad()) {
        if (exiting) {
            self.suppressLandscapeFullscreen = YES;
            UIInterfaceOrientation restore = self.priorOrientation ?: UIInterfaceOrientationPortrait;
            self.priorOrientation = 0;
            self.requestedFullscreenRotation = NO;
            if (orientation != restore) TBModernRotateToOrientation(self, restore);
        } else {
            self.priorOrientation = orientation;
            self.requestedFullscreenRotation = NO;
            [self rotateFullscreenIfNeeded];
        }
    }
    self.playerView.fullscreen = self.fullscreen;
    [self updateStatusBar];
    [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    } completion:nil];
}

- (void)playerViewDidTapChannel:(TBPlayerView *)view
{
    if (self.video.channelId.length) [TBNavigator openChannelId:self.video.channelId from:self];
}

- (void)playerView:(TBPlayerView *)view didSeekToFraction:(double)fraction
{
    double duration = CMTimeGetSeconds(self.item.duration);
    if (isnan(duration) || duration <= 0) duration = self.video.lengthSeconds;
    if (duration <= 0) return;
    self.lastSkippedEnd = -1;
    [self seekToSeconds:fraction * duration];
}

- (void)playerView:(TBPlayerView *)view didSkipSeconds:(double)seconds
{
    double position = CMTimeGetSeconds(self.player.currentTime);
    if (isnan(position)) position = 0;
    self.lastSkippedEnd = -1;
    [self seekToSeconds:position + seconds];
}

- (void)playerViewDidTapGoLive:(TBPlayerView *)view
{
    if (self.source.isLive) [self playSource];
}

#pragma mark - Sheets

- (void)actionSheet:(UIActionSheet *)actionSheet clickedButtonAtIndex:(NSInteger)buttonIndex
{
    NSInteger kind = self.pendingSheet;
    self.pendingSheet = 0;
    if (buttonIndex == actionSheet.cancelButtonIndex || buttonIndex < 0) return;
    if (kind == 6) {
        if ((NSUInteger)buttonIndex >= self.settingsActions.count) return;
        NSString *action = self.settingsActions[(NSUInteger)buttonIndex];
        UIView *anchor = self.settingsAnchor;
        TBPlaybackSource *menuSource = self.source;
        if ([action isEqualToString:@"stats"]) {
            [self setStatsVisible:!self.playerView.statsView];
            return;
        }
        if ([action isEqualToString:@"autoplay"]) {
            if (!self.playQueue) [TBSettings setAutoplayNext:![TBSettings autoplayNext]];
            return;
        }
        if ([action isEqualToString:@"loop"]) {
            self.loopVideo = !self.loopVideo;
            [self.playerView showNotice:self.loopVideo ? L(@"Loop on") : L(@"Loop off")];
            if (self.loopVideo && self.ended) [self playerViewDidTapPlayPause:self.playerView];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!self.view.window || self.source != menuSource) return;
            if ([action isEqualToString:@"quality"]) [self showQualitySheetFrom:anchor];
            else if ([action isEqualToString:@"speed"]) [self showSpeedSheetFrom:anchor];
            else if ([action isEqualToString:@"captions"]) [self showCaptionSheetFrom:anchor];
            else if ([action isEqualToString:@"audio"]) [self showAudioSheetFrom:anchor];
        });
    } else if (kind == 8) {
        if ((NSUInteger)buttonIndex <= self.audioChoices.count) [self chooseAudio:buttonIndex == 0 ? nil : self.audioChoices[(NSUInteger)buttonIndex - 1]];
    } else if (kind == 1) {
        if ((NSUInteger)buttonIndex >= self.qualityChoices.count) return;
        NSString *quality = self.qualityChoices[(NSUInteger)buttonIndex];
        BOOL mp4 = [quality isEqualToString:@"mp4-360"];
        if (mp4 && (!self.source.progressiveURL.length || self.source.progressiveHeight != 360 || self.source.audioChoice)) return;
        if (!self.source.hasHLS) {
            if (mp4) {
                self.manualMP4 = YES;
                self.speedMP4 = YES;
                [self updateQualityTitle];
                return;
            }
            if ([quality isEqualToString:self.quality] && !self.manualMP4) return;
            self.manualMP4 = NO;
            self.speedMP4 = NO;
            self.quality = quality;
            [TBSettings setPreferredQuality:quality];
            [self updateQualityTitle];
            return;
        }
        [self.qualityProbeTask cancel]; self.qualityProbeTask = nil; self.qualityProbeGeneration++;
        if (mp4 && !self.manualMP4) { [self selectVerifiedMP4]; return; }
        if (mp4 == self.manualMP4 && (mp4 || ([quality isEqualToString:self.quality] && !self.speedMP4))) return;
        self.manualMP4 = mp4;
        if (!mp4) {
            self.quality = quality;
            [TBSettings setPreferredQuality:quality];
            if (self.speedMP4 && [self rateNeedsMP4:self.playbackRate]) {
                self.playbackRate = 1.0f;
                [TBSettings setPlaybackRate:1.0f];
            }
        }
        self.verifiedLegacyRate = 0;
        self.rejectedLegacyRate = 0;
        self.speedLookupFailed = NO;
        if (self.ended) { self.pendingSeek = 0; return; }
        if (!self.source.isLive && self.item) {
            double position = CMTimeGetSeconds(self.player.currentTime);
            self.pendingSeek = isfinite(position) ? MAX(0, position) : 0;
        }
        [self playSource];
    } else if (kind == 3) {
        // playback rate (kept for the next videos too)
        if ((NSUInteger)buttonIndex < TBSpeedCount) [self choosePlaybackRate:TBSpeeds[buttonIndex]];
    } else if (kind == 4) {
        // captions
        if (buttonIndex == 0) { [TBSettings setCaptionsEnabled:NO]; [self selectCaptionTrack:nil]; return; }
        NSArray *tracks = self.source.info.captionTracks;
        if (buttonIndex - 1 < (NSInteger)tracks.count) {
            TBCaptionTrack *track = tracks[(NSUInteger)(buttonIndex - 1)];
            [TBSettings setCaptionsEnabled:YES];
            [TBSettings setCaptionsLanguage:track.languageCode ?: @""];
            [self selectCaptionTrack:track];
        }
    }
}

#pragma mark - Actions

- (void)rateVideo:(NSString *)rating
{
    if (![[TBAccount shared] isSignedIn]) {
        [TBUtils alertWithTitle:L(@"Rating") message:L(@"Sign in with Google")];
        return;
    }
    if ([self.rating isEqualToString:rating]) rating = @"none";
    NSString *videoId = self.video.videoId;
    __weak TBWatchViewController *weakSelf = self;
    [self.accountTask cancel];
    self.accountTask = [[TBAccount shared] rateVideo:videoId rating:rating completion:^(NSError *error) {
        TBWatchViewController *s = weakSelf;
        if (!s || ![s.video.videoId isEqualToString:videoId]) return;
        s.accountTask = nil;
        if (error) { [TBUtils alertWithTitle:L(@"Rating") message:error.localizedDescription]; return; }
        s.rating = rating;
        [s reloadWatchTables];
    }];
}

- (void)actionTapped:(UIButton *)button
{
    switch (button.tag) {
        case 0: [self rateVideo:@"like"]; break;
        case 1: [self rateVideo:@"dislike"]; break;
        case 2: {
            BOOL wasInWL = [[TBLibrary shared] isInWatchLater:self.video.videoId];
            [[TBLibrary shared] toggleWatchLater:self.video];
            if ([[TBAccount shared] isSignedIn] && self.video.videoId.length) {
                if (wasInWL) [[TBAccount shared] removeFromWatchLater:self.video.videoId completion:nil];
                else [[TBAccount shared] addToWatchLater:self.video.videoId completion:nil];
            }
            [self reloadWatchTables];
            break;
        }
        case 3: [self shareTapped]; break;
    }
}

- (void)shareTapped
{
    NSString *link = [NSString stringWithFormat:@"https://youtu.be/%@", self.video.videoId ?: @""];
    [TBExternalOpen presentShareSheetForURL:[NSURL URLWithString:link] from:self anchor:nil];
}

- (void)subscribeTapped
{
    TBChannel *channel = self.info.channel;
    if (!channel) {
        channel = [[TBChannel alloc] init];
        channel.channelId = self.video.channelId;
        channel.title = self.video.channelName;
        channel.avatarURL = self.video.channelAvatarURL;
    }
    if (!channel.channelId.length) return;
    TBLibrary *library = [TBLibrary shared];
    BOOL subscribed = [library isSubscribed:channel.channelId];
    if ([[TBAccount shared] isSignedIn]) {
        // the account first; the library follows when YouTube agreed
        __weak TBWatchViewController *weakSelf = self;
        void (^done)(NSError *) = ^(NSError *error) {
            if (error) { [TBUtils alertWithTitle:L(@"Subscriptions") message:error.localizedDescription]; return; }
            if (subscribed) [library unsubscribe:channel.channelId]; else [library subscribe:channel];
            [weakSelf reloadWatchTables];
        };
        [self.accountTask cancel];
        self.accountTask = subscribed ? [[TBAccount shared] unsubscribeFrom:channel.channelId completion:done] : [[TBAccount shared] subscribeTo:channel completion:done];
        return;
    }
    if (subscribed) [library unsubscribe:channel.channelId];
    else [library subscribe:channel];
    [self reloadWatchTables];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView
{
    return TBWatchSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    BOOL sideSection = section == TBWatchSectionQueue || section == TBWatchSectionRelated;
    if (tableView == self.relatedTable && (!self.splitLayout || !sideSection)) return 0;
    if (tableView == self.tableView && self.splitLayout && sideSection) return 0;
    switch ((TBWatchSection)section) {
        case TBWatchSectionInfo: return 1;
        case TBWatchSectionActions: return 1;
        case TBWatchSectionChannel: return 1;
        case TBWatchSectionChapters: return self.chapters.count ? 1 : 0;
        case TBWatchSectionComments: return self.info ? 1 : 0;
        case TBWatchSectionQueue: return self.playQueue ? 1 + (self.playQueue.expanded ? (NSInteger)self.playQueue.items.count : 0) : 0;
        case TBWatchSectionRelated: return (NSInteger)self.relatedVisible;
        default: return 0;
    }
}

- (NSString *)commentsTitle
{
    NSString *count = self.info.commentCountText;
    return count.length ? [NSString stringWithFormat:@"%@ (%@)", L(@"Comments"), count] : L(@"Comments");
}

- (NSString *)descriptionText
{
    return self.info.descriptionText.length ? self.info.descriptionText : self.source.info.shortDescription;
}

- (NSString *)metaText
{
    NSMutableArray *parts = [NSMutableArray array];
    NSString *views = self.info.viewsText;
    if (!views.length && self.source.info.viewCount > 0) views = [NSString stringWithFormat:L(@"%@ views"), [TBUtils formatCount:(NSInteger)MIN(self.source.info.viewCount, (long long)NSIntegerMax)]];
    if (views.length) [parts addObject:views];
    if (self.info.dateText.length) [parts addObject:self.info.dateText];
    else if (self.source.info.publishDate.length) [parts addObject:self.source.info.publishDate];
    return [parts componentsJoinedByString:@" · "];
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath
{
    CGFloat width = tableView.bounds.size.width;
    switch ((TBWatchSection)indexPath.section) {
        case TBWatchSectionInfo: return [TBWatchTitleCell heightForTitle:self.video.title ?: @"" width:width description:[self descriptionText] expanded:self.descriptionExpanded];
        case TBWatchSectionActions: return 54;
        case TBWatchSectionChannel: return 60;
        case TBWatchSectionChapters: return 44;
        case TBWatchSectionComments: return 44;
        case TBWatchSectionQueue: return indexPath.row == 0 ? 54 : [TBVideoTableCell height];
        case TBWatchSectionRelated: return [TBVideoTableCell height];
        default: return 44;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section
{
    return section == TBWatchSectionRelated && [self tableView:tableView numberOfRowsInSection:section] ? 28 : 0;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section
{
    if (section != TBWatchSectionRelated || ![self tableView:tableView numberOfRowsInSection:section]) return nil;
    TBTheme *t = [TBTheme shared];
    UIImageView *header = [[UIImageView alloc] initWithImage:[t sectionHeaderBackgroundImage]];
    header.frame = CGRectMake(0, 0, tableView.bounds.size.width, 28);
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(12, 0, tableView.bounds.size.width - 24, 28)];
    label.backgroundColor = [UIColor clearColor];
    label.font = [UIFont boldSystemFontOfSize:14];
    label.textColor = [UIColor whiteColor];
    label.shadowColor = [UIColor colorWithWhite:0 alpha:0.5];
    label.shadowOffset = CGSizeMake(0, 1);
    label.text = L(@"Up next");
    [header addSubview:label];
    return header;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    TBTheme *t = [TBTheme shared];
    switch ((TBWatchSection)indexPath.section) {
        case TBWatchSectionInfo: {
            TBWatchTitleCell *cell = [[TBWatchTitleCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            [t styleCell:cell];
            cell.titleLabel2.text = self.video.title ?: @"";
            cell.titleLabel2.textColor = [t primaryTextColor];
            cell.metaLabel.text = [self metaText];
            cell.metaLabel.textColor = [t secondaryTextColor];
            cell.hasDescription = [self descriptionText].length > 0;
            cell.chevron.hidden = !cell.hasDescription;
            cell.chevron.text = self.descriptionExpanded ? @"\u25b4" : @"\u25be";
            cell.chevron.textColor = [t primaryTextColor];
            cell.descriptionLabel.hidden = !self.descriptionExpanded;
            cell.descriptionLabel.textColor = [t secondaryTextColor];
            cell.descriptionLabel.linkColor = [t linkColor];
            [cell.descriptionLabel setText:self.descriptionExpanded ? [self descriptionText] : @"" knownLinks:self.info.descriptionLinks];
            __weak TBWatchViewController *weakSelf = self;
            cell.descriptionLabel.onLink = ^(NSString *url, TBLinkLabel *label) { [TBNavigator openLink:[NSURL URLWithString:url] from:weakSelf anchor:label]; };
            cell.selectionStyle = cell.hasDescription ? UITableViewCellSelectionStyleBlue : UITableViewCellSelectionStyleNone;
            return cell;
        }
        case TBWatchSectionActions: {
            TBWatchActionsCell *cell = [[TBWatchActionsCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            [t styleCell:cell];
            NSString *likes = self.votes ? [TBUtils formatCount:(NSInteger)MIN(self.votes.likes, (long long)NSIntegerMax)] : (self.info.likesText ?: @"–");
            NSString *dislikes = self.votes && [TBSettings showDislikes] ? [TBUtils formatCount:(NSInteger)MIN(self.votes.dislikes, (long long)NSIntegerMax)] : nil;
            BOOL later = [[TBLibrary shared] isInWatchLater:self.video.videoId];
            NSArray *titles = @[likes, dislikes ?: L(@"Dislike"), L(@"Watch later"), L(@"Share")];
            NSArray *labels = @[L(@"Like"), L(@"Dislike"), L(@"Watch later"), L(@"Share")];
            for (NSUInteger i = 0; i < titles.count; i++) {
                UIButton *b = cell.buttons[i];
                BOOL selected = (i == 0 && [self.rating isEqualToString:@"like"]) || (i == 1 && [self.rating isEqualToString:@"dislike"]) || (i == 2 && later);
                UIColor *color = selected ? [t accentColor] : [t primaryTextColor];
                [b setImage:[t videoActionIcon:i color:color] forState:UIControlStateNormal];
                [b setTitle:titles[i] forState:UIControlStateNormal];
                [b setTitleColor:color forState:UIControlStateNormal];
                b.accessibilityLabel = labels[i];
                b.accessibilityValue = selected ? L(@"On") : nil;
                [b addTarget:self action:@selector(actionTapped:) forControlEvents:UIControlEventTouchUpInside];
            }
            return cell;
        }
        case TBWatchSectionChannel: {
            UITableViewCell *cell = [[TBWatchChannelCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
            [t styleCell:cell];
            cell.textLabel.text = self.video.channelName ?: L(@"Channel");
            cell.textLabel.font = [UIFont boldSystemFontOfSize:15];
            cell.detailTextLabel.text = self.info.channel.subscribersText ?: @"";
            cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
            cell.detailTextLabel.adjustsFontSizeToFitWidth = YES;
            cell.detailTextLabel.minimumFontSize = 10;
            cell.detailTextLabel.numberOfLines = 1;
            cell.detailTextLabel.textColor = [t secondaryTextColor];
            cell.detailTextLabel.backgroundColor = [UIColor clearColor];
            TBImageView *avatar = [[TBImageView alloc] initWithFrame:CGRectMake(0, 0, 40, 40)];
            avatar.contentMode = UIViewContentModeScaleAspectFill;
            avatar.clipsToBounds = YES;
            avatar.layer.cornerRadius = 20;
            avatar.channelArtwork = YES;
            avatar.maxPixels = TBChannelArtworkWidth(88);
            [avatar setImageURL:self.info.channel.avatarURL ?: self.video.channelAvatarURL placeholder:[t avatarPlaceholderWithSize:40]];
            cell.imageView.image = [t avatarPlaceholderWithSize:40];   // (reserves the room; the real picture sits on top)
            [cell.contentView addSubview:avatar];
            avatar.frame = CGRectMake(12, 10, 40, 40);
            cell.imageView.hidden = YES;
            cell.indentationLevel = 0;
            UIButton *subscribe = [UIButton buttonWithType:UIButtonTypeCustom];
            BOOL subscribed = [[TBLibrary shared] isSubscribed:self.video.channelId];
            subscribe.titleLabel.font = [UIFont boldSystemFontOfSize:13];
            [subscribe setTitle:subscribed ? L(@"Subscribed ✓") : L(@"Subscribe") forState:UIControlStateNormal];
            [subscribe setTitleColor:subscribed ? [t primaryTextColor] : [UIColor whiteColor] forState:UIControlStateNormal];
            [subscribe setBackgroundImage:subscribed ? [t buttonImageHighlighted:NO] : [t accentButtonImageHighlighted:NO disabled:NO] forState:UIControlStateNormal];
            [subscribe setBackgroundImage:subscribed ? [t buttonImageHighlighted:YES] : [t accentButtonImageHighlighted:YES disabled:NO] forState:UIControlStateHighlighted];
            [subscribe addTarget:self action:@selector(subscribeTapped) forControlEvents:UIControlEventTouchUpInside];
            CGFloat buttonWidth = tableView.bounds.size.width <= 340 ? 92 : 106;
            subscribe.titleLabel.adjustsFontSizeToFitWidth = YES;
            subscribe.titleLabel.minimumFontSize = 10;
            subscribe.frame = CGRectMake(0, 0, buttonWidth, 30);
            cell.accessoryView = subscribe;
            cell.selectionStyle = UITableViewCellSelectionStyleBlue;
            return cell;
        }
        case TBWatchSectionChapters: {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            [t styleCell:cell];
            cell.textLabel.text = L(@"Chapters");
            NSInteger current = [self currentChapterIndex];
            NSString *now = (current >= 0 && current < (NSInteger)self.chapters.count) ? [(TBChapter *)self.chapters[(NSUInteger)current] title] : nil;
            cell.detailTextLabel.text = now.length ? now : [NSString stringWithFormat:@"%lu", (unsigned long)self.chapters.count];
            cell.detailTextLabel.textColor = [t secondaryTextColor];
            [[TBTheme shared] setDisclosureIndicatorForCell:cell enabled:YES];
            return cell;
        }
        case TBWatchSectionComments: {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
            [t styleCell:cell];
            NSString *count = self.info.commentCountText;
            cell.textLabel.text = [self commentsTitle];
            if (self.info.commentsDisabled) cell.detailTextLabel.text = L(@"Off");
            else if (!self.info.commentsToken.length && !count.length) cell.detailTextLabel.text = L(@"Unavailable");
            [[TBTheme shared] setDisclosureIndicatorForCell:cell enabled:YES];
            return cell;
        }
        case TBWatchSectionQueue: {
            if (indexPath.row == 0) {
                UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
                [t styleCell:cell];
                TBWatchQueue *queue = self.playQueue;
                cell.textLabel.text = queue.playlist.title ?: L(@"Playlist");
                NSString *type = queue.playlist.isMix ? L(@"Mix") : L(@"Playlist");
                long long total = queue.playlist.isMix ? 0 : TBNumberFromText(queue.playlist.videoCountText);
                NSUInteger count = MAX(queue.items.count, (NSUInteger)MAX(0, total));
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@    %lu/%lu%@", type, (unsigned long)queue.index + 1,
                                            (unsigned long)count, queue.continuation.length && total <= (long long)queue.items.count ? @"+" : @""];
                UILabel *chevron = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
                chevron.text = queue.expanded ? @"\u25b4" : @"\u25be";
                chevron.textColor = [t primaryTextColor];
                chevron.textAlignment = UITextAlignmentCenter;
                chevron.backgroundColor = [UIColor clearColor];
                cell.accessoryView = chevron;
                return cell;
            }
            TBVideoTableCell *cell = [tableView dequeueReusableCellWithIdentifier:[TBVideoTableCell reuseIdentifier]];
            if (!cell) cell = [[TBVideoTableCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:[TBVideoTableCell reuseIdentifier]];
            NSUInteger index = (NSUInteger)indexPath.row - 1;
            [cell configureWithVideo:self.playQueue.items[index]];
            cell.accessoryType = index == self.playQueue.index ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
            return cell;
        }
        case TBWatchSectionRelated: {
            TBVideoTableCell *cell = [tableView dequeueReusableCellWithIdentifier:[TBVideoTableCell reuseIdentifier]];
            if (!cell) cell = [[TBVideoTableCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:[TBVideoTableCell reuseIdentifier]];
            cell.accessoryType = UITableViewCellAccessoryNone;
            id item = self.info.related[(NSUInteger)indexPath.row];
            if ([item isKindOfClass:[TBPlaylist class]]) [cell configureWithPlaylist:item];
            else [cell configureWithRelatedVideo:item];
            return cell;
        }
        default: return [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    switch ((TBWatchSection)indexPath.section) {
        case TBWatchSectionInfo:
            if ([self descriptionText].length) {
                self.descriptionExpanded = !self.descriptionExpanded;
                [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
            }
            break;
        case TBWatchSectionChannel:
            if (self.video.channelId.length) [TBNavigator openChannelId:self.video.channelId from:self];
            break;
        case TBWatchSectionChapters:
            [self openChapters];
            break;
        case TBWatchSectionComments: {
            if (indexPath.row != 0) break;
            if (!self.info.commentsToken.length) {
                NSString *message = self.info.commentsDisabled ? L(@"Comments are turned off for this video.") : ([self.info.commentCountText isEqualToString:@"0"] ? L(@"No comments yet.") : L(@"Comments are unavailable."));
                [TBUtils alertWithTitle:L(@"Comments") message:message];
                break;
            }
            self.commentsExpanded = !self.commentsExpanded;
            if (self.commentsExpanded) {
                if (!self.commentsPanel) {
                    TBCommentsViewController *comments = [[TBCommentsViewController alloc] initWithToken:self.info.commentsToken title:L(@"Comments")];
                    comments.inlinePanel = YES;
                    comments.creator = self.info.channel;
                    comments.videoId = self.video.videoId;
                    NSString *videoId = self.video.videoId;
                    __weak TBWatchViewController *weakSelf = self;
                    comments.onCount = ^(NSString *count) {
                        TBWatchViewController *s = weakSelf;
                        if (count.length && [s.video.videoId isEqualToString:videoId]) {
                            s.info.commentCountText = count;
                            NSIndexPath *path = [NSIndexPath indexPathForRow:0 inSection:TBWatchSectionComments];
                            UITableViewCell *cell = [s.tableView cellForRowAtIndexPath:path];
                            cell.textLabel.text = [s commentsTitle];
                        }
                    };
                    comments.closeInlinePanel = ^{
                        TBWatchViewController *s = weakSelf;
                        if (!s) return;
                        [s animateCommentsVisible:NO];
                    };
                    self.commentsPanel = comments;
                    // viewDidLoad creates the header. Attach it outside the scrolling table.
                    [comments view];
                    [self installPanel:comments header:comments.inlineNavigationView];
                }
            }
            [self animateCommentsVisible:self.commentsExpanded];
            break;
        }
        case TBWatchSectionQueue:
            if (indexPath.row == 0) {
                self.playQueue.expanded = !self.playQueue.expanded;
                [self reloadWatchTables];
            } else {
                NSUInteger index = (NSUInteger)indexPath.row - 1;
                if (index < self.playQueue.items.count && index != self.playQueue.index) {
                    self.playQueue.index = index;
                    [self loadVideo:self.playQueue.items[index]];
                }
            }
            break;
        case TBWatchSectionRelated: {
            id item = self.info.related[(NSUInteger)indexPath.row];
            if ([item isKindOfClass:[TBVideo class]]) {
                [self.playQueue cancelLoad];
                self.playQueue = nil;
                [self loadVideo:item];
            } else if ([item isKindOfClass:[TBPlaylist class]] && ([(TBPlaylist *)item isMix] || [[(TBPlaylist *)item playlistId] hasPrefix:@"RD"])) {
                [self attachPlaylist:item];
            } else [TBNavigator openItem:item from:self];
            break;
        }
        default: break;
    }
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView
{
    [self cancelAutoplay];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    if (!scrollView.dragging && !scrollView.decelerating) return;
    [self cancelAutoplay];
    UITableView *table = self.splitLayout ? self.relatedTable : self.tableView;
    if (scrollView != table) return;
    NSArray *visible = [[table indexPathsForVisibleRows] copy];
    for (NSIndexPath *path in visible) {
        if (path.section == TBWatchSectionQueue && self.playQueue.expanded && self.playQueue.continuation.length &&
            !self.playQueue.loading && path.row >= (NSInteger)self.playQueue.items.count - 2) {
            TBWatchQueue *queue = self.playQueue;
            __weak TBWatchViewController *weakSelf = self;
            [queue loadMore:^(NSError *error) {
                TBWatchViewController *s = weakSelf;
                if (!error && s.playQueue == queue) { [s reloadWatchTables]; if (s.ended && ([queue nextVideo] || queue.continuation.length)) [s advanceQueue]; }
            }];
            break;
        }
        if (path.section == TBWatchSectionRelated && path.row >= (NSInteger)self.relatedVisible - 3) {
            [self loadMoreRelated];
            break;
        }
    }
}

@end
