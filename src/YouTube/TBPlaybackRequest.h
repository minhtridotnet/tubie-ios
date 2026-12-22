#import "TBPlayback.h"
#import "TBPlayerClient.h"

// Internal coordinator for one cancellable playback request.
@interface TBPlaybackRequest : NSObject
+ (TBHTTPTask *)startVideo:(NSString *)videoId clients:(NSArray *)clients resolverURL:(NSString *)resolverURL
         preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only forceResolver:(BOOL)forceResolver
                completion:(void (^)(TBPlaybackSource *source, NSError *error))completion;
+ (TBHTTPTask *)startVideo:(NSString *)videoId clients:(NSArray *)clients resolverURL:(NSString *)resolverURL
         preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only forceResolver:(BOOL)forceResolver
                      live:(BOOL)live excluding:(NSSet *)failedSelections recordingOnly:(BOOL)recordingOnly
                completion:(void (^)(TBPlaybackSource *source, NSError *error))completion;
+ (TBHTTPTask *)startVideo:(NSString *)videoId clients:(NSArray *)clients resolverURL:(NSString *)resolverURL
         preferProgressive:(BOOL)preferProgressive mp4Only:(BOOL)mp4Only forceResolver:(BOOL)forceResolver
                      live:(BOOL)live excluding:(NSSet *)failedSelections recordingOnly:(BOOL)recordingOnly
          minimumAudioRank:(TBAudioRank)minimumAudioRank completion:(void (^)(TBPlaybackSource *source, NSError *error))completion;
@end

@interface TBPlayback (RequestSupport)
+ (TBHTTPTask *)fetchMaster:(NSString *)url userAgent:(NSString *)userAgent recording:(BOOL)recording duration:(NSTimeInterval)duration
                completion:(void (^)(NSArray *variants, NSArray *audio, NSError *error))completion;
+ (NSError *)errorForInfo:(TBPlayerInfo *)info;
+ (NSError *)noMP4Error;
+ (NSError *)badPlaylistError;
+ (NSError *)recordingErrorProcessing:(BOOL)processing;
+ (BOOL)patchDashFormatsIn:(TBPlayerInfo *)info withResolverFormats:(NSDictionary *)formats;
+ (NSArray *)remuxVariantsForInfo:(TBPlayerInfo *)info;
+ (TBHTTPTask *)prepareRecordingVariants:(NSArray *)variants audio:(TBDashFormat *)audio completion:(void (^)(NSArray *variants, NSError *error))completion;
@end
