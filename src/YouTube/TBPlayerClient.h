#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, TBClient) {
    TBClientWeb = 0,
    TBClientIOS,
    TBClientAndroid,
    TBClientTV,
    TBClientVisionOS,
    TBClientIOSProducer,
    TBClientWebEmbedded,
};

// Playback profiles and direct media selection are Foundation-only so the host fixtures can exercise them.
@interface TBPlayerClient : NSObject
+ (NSArray *)playbackClients;
+ (NSString *)nameForClient:(TBClient)client;
+ (NSString *)userAgentForClient:(TBClient)client;
+ (NSDictionary *)contextForClient:(TBClient)client language:(NSString *)language region:(NSString *)region;
+ (NSDictionary *)headersForClient:(TBClient)client language:(NSString *)language;
+ (NSString *)directURLForFormat:(NSDictionary *)format;
+ (NSDictionary *)progressiveFormatFromFormats:(NSArray *)formats;
+ (NSArray *)progressiveFormatsFromFormats:(NSArray *)formats trackRanks:(NSDictionary *)ranks;
+ (NSInteger)progressiveHeightForFormat:(NSDictionary *)format;
@end
