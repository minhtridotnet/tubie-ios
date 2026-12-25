#import <Foundation/Foundation.h>
#import "TBHTTP.h"
#import "TBModels.h"


// Everything the player needs for one video: how YouTube serves it and what this device can decode.
// Prefer direct MP4 for shorter videos and compatible HLS for videos of an hour or longer.
@interface TBPlaybackSource : NSObject
@property (nonatomic, strong) TBPlayerInfo *info;
@property (nonatomic, strong) NSArray *variants;            // TBVariant, H.264 only, the device's limits applied, highest first
@property (nonatomic, strong) id audioChoice; // explicit TBAudioRendition or TBProgressiveFormat, nil = automatic
- (NSArray *)availableVariants;
- (NSArray *)availableAudioChoices;
- (NSArray *)audioChoicesForLanguage:(NSString *)language;
@property (nonatomic, strong) NSArray *audioRenditions;     // TBAudioRendition (empty when the sound is inside the pictures)
@property (nonatomic, copy) NSString *progressiveURL;       // fallback / shorts
@property (nonatomic) NSInteger progressiveHeight;
@property (nonatomic, copy) NSString *progressiveUserAgent;
@property (nonatomic, copy) NSString *selectionKey;
@property (nonatomic, strong) TBVariant *selectedVariant; // actual rendition, including when the quality UI says Auto
@property (nonatomic) TBAudioRank audioRank;
@property (nonatomic) BOOL isLive;
- (BOOL)hasHLS;
- (BOOL)isRemuxed;                                          // the renditions are adaptive MP4 files converted by the proxy
@end

// A stable recording-rendition identity within a client/format family, independent of signed URL expiry.
NSString *TBRecordingVariantKey(NSString *sourceKey, TBVariant *variant);

@interface TBPlayback : NSObject

// The source of a video (a bounded sequence of requests in one cancellable task)
+ (TBHTTPTask *)sourceForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive completion:(void (^)(TBPlaybackSource *source, NSError *error))completion;
+ (TBHTTPTask *)sourceForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive live:(BOOL)live
                     excluding:(NSSet *)failedSelections completion:(void (^)(TBPlaybackSource *source, NSError *error))completion;
// Refresh a finished broadcast, looking for its on-demand recording.
+ (TBHTTPTask *)recordingForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive
                       completion:(void (^)(TBPlaybackSource *source, NSError *error))completion;
+ (TBHTTPTask *)recordingForVideo:(NSString *)videoId preferProgressive:(BOOL)preferProgressive
                      excluding:(NSSet *)failedSelections completion:(void (^)(TBPlaybackSource *source, NSError *error))completion;

// A URL for AVPlayer through the media proxy. quality: TBQualityAuto, a height ("720") or a rate ("720p30"); `chosen` receives the
// rendition when one was picked (nil = Auto), `title` what the quality button shows.
+ (NSURL *)playerURLForSource:(TBPlaybackSource *)source quality:(NSString *)quality chosen:(TBVariant **)chosen title:(NSString **)title;
// The same, with progressive YES taking the source's MP4 even when it has HLS renditions.
+ (NSURL *)playerURLForSource:(TBPlaybackSource *)source quality:(NSString *)quality progressive:(BOOL)progressive chosen:(TBVariant **)chosen title:(NSString **)title;

// A direct MP4 with sound, for playing at another speed on iOS 6 or recovering from a failed adaptive stream.
+ (TBHTTPTask *)progressiveForVideo:(NSString *)videoId minimumAudioRank:(TBAudioRank)minimumAudioRank
                       completion:(void (^)(NSString *url, NSInteger height, NSString *userAgent, NSError *error))completion;

// Device limits: hardware limits independent of the automatic quality cap
+ (TBVariant *)variantFrom:(NSArray *)variants forQuality:(NSString *)quality;
+ (BOOL)deviceCanPlay:(TBVariant *)variant;
+ (NSArray *)variantsFromMaster:(NSString *)text baseURL:(NSURL *)base audioRenditions:(NSArray **)renditions;

@end
