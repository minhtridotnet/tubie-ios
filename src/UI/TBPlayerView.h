#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

@class TBPlayerView, TBPlaybackStatsView;
CGRect TBWatchVideoFrame(CGRect bounds, CGFloat top, BOOL cinemaMode);

@protocol TBPlayerViewDelegate <NSObject>
- (void)playerViewDidTapPlayPause:(TBPlayerView *)view;
- (void)playerViewDidTapClose:(TBPlayerView *)view;
- (void)playerViewDidTapSettings:(TBPlayerView *)view fromView:(UIView *)anchor;
- (void)playerViewDidTapChat:(TBPlayerView *)view;
- (void)playerViewDidTapFullscreen:(TBPlayerView *)view;
- (void)playerViewDidTapChannel:(TBPlayerView *)view;
- (void)playerView:(TBPlayerView *)view didSeekToFraction:(double)fraction;    // videos and clips
- (void)playerView:(TBPlayerView *)view didSkipSeconds:(double)seconds;
- (void)playerViewDidTapGoLive:(TBPlayerView *)view;                            // live: back to the live edge
@optional
- (void)playerViewDidTapMinimize:(TBPlayerView *)view;                          // shrink to the floating mini player
// A finger held on the picture plays at 2x until it lets go (YES), then the chosen speed again (NO). Returns whether
// the hold took effect (a paused or still loading video ignores it), so the "2x" note shows only when it did.
- (BOOL)playerView:(TBPlayerView *)view holdsFastForward:(BOOL)holding;
- (void)playerView:(TBPlayerView *)view minimizeDrag:(UIPanGestureRecognizer *)gesture;
- (void)playerView:(TBPlayerView *)view fullscreenDrag:(UIPanGestureRecognizer *)gesture;
@end

// The video (AVPlayerLayer) with the controls drawn over it: a top bar with the title and the quality, a bottom bar
// with play/pause, LIVE or the time slider, chat and full screen buttons, a spinner and messages in the middle.
// The controls hide by themselves after a few seconds; a tap shows them again.
@interface TBPlayerView : UIView

@property (nonatomic, weak) id<TBPlayerViewDelegate> delegate;
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) TBPlaybackStatsView *statsView;
@property (nonatomic, readonly) AVPlayerLayer *playerLayer;
// Move the actual player-backed view between the watch screen and mini player without detaching its player.
- (UIView *)takeVideoSurface;
- (void)adoptVideoSurface:(UIView *)surface player:(AVPlayer *)player;

@property (nonatomic) BOOL isLive;                   // LIVE badge instead of the slider
@property (nonatomic) BOOL playing;                  // the play/pause button's state
@property (nonatomic) BOOL replay;
@property (nonatomic) NSInteger zoomMode; // Fit (0) or Fill (1)
@property (nonatomic) BOOL fullscreen;               // the button's state
@property (nonatomic) BOOL chatVisible;
@property (nonatomic) BOOL chatButtonHidden;         // (no chat for clips)
@property (nonatomic) BOOL closeIsBack;              // a chevron instead of an X (a stack behind this screen)
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subtitle;      // channel · game
@property (nonatomic, copy) NSString *qualityTitle;
@property (nonatomic, copy) NSString *speedTitle;    // "1.5×" effective playback speed shown in settings
@property (nonatomic, copy) NSString *statusText;    // viewers · uptime, or the position in a video
@property (nonatomic) BOOL adBreak;                  // shows a small "Ad" note

- (void)setBuffering:(BOOL)buffering;                // spinner in the middle
- (void)showMessage:(NSString *)text retryTitle:(NSString *)retry;   // an error with a button; nil hides it
@property (nonatomic, copy) dispatch_block_t retryHandler;
- (void)showSponsorSegments:(NSArray *)segments;
- (void)setProgress:(double)fraction duration:(NSTimeInterval)duration position:(NSTimeInterval)position;   // videos
- (void)showControls:(BOOL)show animated:(BOOL)animated;
- (void)showControlsBriefly;
- (void)showNotice:(NSString *)text;
@property (nonatomic, readonly) BOOL controlsVisible;
@property (nonatomic) BOOL controlsLocked;           // stay visible (while paused, while an error shows)
@property (nonatomic) CGFloat topInset;              // room for the status bar (the notch on iOS 11+)
@property (nonatomic) UIEdgeInsets safeInsets;       // the home indicator (bottom) and the notch sides (left/right) on iOS 11+; top is unused

// Watch-screen gestures. Fullscreen enables vertical brightness / volume drags.
// Off by default (shorts keep their own swipe); the watch screen turns it on.
@property (nonatomic) BOOL advancedGesturesEnabled;
- (void)reloadGestureSettings;
- (CGFloat)systemVolume;
- (void)checkSystemVolume;
- (void)startVolumeObservation;
- (void)stopVolumeObservation;
@property (nonatomic) BOOL minimizeButtonHidden;     // show Close when the watch screen cannot minimize

// The chapters' boundaries as fractions of the duration (0..1) and their titles; nil clears them
- (void)setChapterFractions:(NSArray *)fractions titles:(NSArray *)titles;

@end
