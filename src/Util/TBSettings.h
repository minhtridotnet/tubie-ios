#import <Foundation/Foundation.h>
#import "TBQualityPolicy.h"

// Quality preference values (also what the quality menu of the player stores)
extern NSString * const TBQualityAuto;      // the player switches between what the device can decode
typedef NS_ENUM(NSInteger, TBCommentGIFMode) { TBCommentGIFOff, TBCommentGIFStatic, TBCommentGIFOn };
// Height-only preferences select the best supported rate. A suffix such as 720p30 limits FPS.

// User preferences, kept in NSUserDefaults. Setters post TBSettingsDidChangeNotification.
@interface TBSettings : NSObject

+ (TBQualityPolicy)qualityPolicy;
+ (NSArray *)qualityKeys;
+ (BOOL)allowsProgressiveHeight:(NSInteger)height fps:(double)fps codecs:(NSString *)codecs;
+ (void)registerDefaults;
+ (void)save;

// Appearance
+ (BOOL)darkTheme;
+ (void)setDarkTheme:(BOOL)value;

// Playback
+ (NSString *)preferredQuality;
+ (void)setPreferredQuality:(NSString *)value;
+ (BOOL)backgroundAudio;            // keep the sound playing when the app goes to the background
+ (void)setBackgroundAudio:(BOOL)value;
+ (BOOL)keepScreenOn;               // no auto-lock while a video plays
+ (void)setKeepScreenOn:(BOOL)value;
+ (BOOL)autoplayNext;               // the first related video follows when one ends
+ (void)setAutoplayNext:(BOOL)value;
+ (float)playbackRate;              // the speed picked in the player (0.5-2), kept for the next videos; 1 = normal
+ (void)setPlaybackRate:(float)value;
+ (BOOL)cinemaMode;
+ (void)setCinemaMode:(BOOL)value;
+ (NSInteger)thumbnailQuality; // 0 low, 1 medium, 2 high
+ (void)setThumbnailQuality:(NSInteger)value;
+ (BOOL)centeredControls;
+ (void)setCenteredControls:(BOOL)value;
+ (TBCommentGIFMode)commentGIFMode;
+ (void)setCommentGIFMode:(TBCommentGIFMode)value;

// Watch screen gestures
+ (BOOL)volumeBrightnessGesture;
+ (void)setVolumeBrightnessGesture:(BOOL)value;
+ (BOOL)twoFingerTapGesture;
+ (void)setTwoFingerTapGesture:(BOOL)value;
+ (BOOL)skipGesture;
+ (void)setSkipGesture:(BOOL)value;
+ (NSInteger)skipSeconds;
+ (void)setSkipSeconds:(NSInteger)value;
+ (BOOL)holdSpeedGesture;
+ (void)setHoldSpeedGesture:(BOOL)value;
+ (BOOL)pinchFullscreenGesture;
+ (void)setPinchFullscreenGesture:(BOOL)value;

// SponsorBlock
+ (BOOL)sponsorBlock;
+ (void)setSponsorBlock:(BOOL)value;
+ (NSArray *)sponsorBlockCategories;    // the categories skipped (empty when SponsorBlock is off)
+ (void)setSponsorBlockCategories:(NSArray *)value;

// Captions
+ (BOOL)captionsEnabled;
+ (void)setCaptionsEnabled:(BOOL)value;
+ (NSString *)captionsLanguage;     // "" = the device's language
+ (void)setCaptionsLanguage:(NSString *)value;

// Content
+ (NSArray *)supportedLanguages;
+ (NSString *)contentLanguage;      // "hl": "cs", "en"...
+ (void)setContentLanguage:(NSString *)value;
+ (NSString *)contentRegion;        // "gl": "CZ", "US"...
+ (void)setContentRegion:(NSString *)value;
+ (BOOL)keepHistory;
+ (void)setKeepHistory:(BOOL)value;
+ (BOOL)showDislikes;               // Return YouTube Dislike
+ (void)setShowDislikes:(BOOL)value;

// Network
+ (BOOL)verifyTLS;
+ (void)setVerifyTLS:(BOOL)value;

// YouTube resolver (yt-dlp) that hands the app fresh, fully playable streams for videos that would otherwise be stuck
// at 360p. Defaults to ""; Base URL only; the app appends
// "/resolve". The request carries only the video id - no account, nothing personal.
+ (NSString *)resolverBase;
+ (void)setResolverBase:(NSString *)value;

// Resume positions of videos: seconds by video id (the last 300 are kept)
+ (NSTimeInterval)resumePositionForVideo:(NSString *)videoId;
+ (void)setResumePosition:(NSTimeInterval)seconds forVideo:(NSString *)videoId;

// Search history (most recent first, 15 kept)
+ (NSArray *)recentSearches;
+ (void)addRecentSearch:(NSString *)query;
+ (void)removeRecentSearch:(NSString *)query;
+ (void)clearRecentSearches;

@end
