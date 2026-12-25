#import "TBModels.h"
#import "TBQualityPolicy.h"

// Shared, Foundation-only rules for native, resolver and HLS media.
@interface TBMediaSelection : NSObject
+ (NSArray *)orderedVariants:(NSArray *)variants quality:(NSString *)quality policy:(TBQualityPolicy)policy;
+ (TBAudioRank)audioRankForTrack:(NSDictionary *)track;
+ (NSDictionary *)audioRanksForFormats:(NSArray *)formats;
+ (TBAudioRank)audioRankForFormat:(NSDictionary *)format trackRanks:(NSDictionary *)ranks;
+ (NSString *)codecsFromMIME:(NSString *)mime;
+ (BOOL)codecs:(NSString *)codecs requireVideo:(BOOL)video requireAudio:(BOOL)audio;
+ (BOOL)AVCLevelSupported:(NSString *)codecs maximum:(NSInteger)maximum;
+ (BOOL)legacyAVCLevelSupported:(NSString *)codecs oldDevice:(BOOL)oldDevice;
+ (BOOL)legacyPlaylistIsCompatible:(NSString *)text baseURL:(NSURL *)base;
// A closed HLS media playlist with complete positive-length segments, or zero if incomplete.
+ (NSTimeInterval)completedPlaylistDuration:(NSString *)text;
+ (NSString *)legacyRecordingPlaylist:(NSString *)text baseURL:(NSURL *)base;
+ (BOOL)duration:(NSTimeInterval)duration coversRecording:(NSTimeInterval)expected;
+ (NSArray *)variantsFromMaster:(NSString *)text baseURL:(NSURL *)base audioRenditions:(NSArray **)renditions;
@end
