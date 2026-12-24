#import "TBPlayerClient.h"
#import "TBResolver.h"
#import "TBMediaSelection.h"
#import <math.h>

// Client identifiers and versions observed in current InnerTube profiles (December 2026).
// Keep account and browsing profiles separate from the anonymous playback sequence.
static NSDictionary *TBClientConfiguration(TBClient client)
{
    switch (client) {
        case TBClientVisionOS:
            return @{@"name": @"VISIONOS", @"version": @"1.02", @"number": @"101",
                     @"agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
                     @"device": @{@"deviceMake": @"Apple", @"deviceModel": @"RealityDevice17,1", @"osName": @"visionOS", @"osVersion": @"26.5.23O471"}};
        case TBClientIOSProducer:
            return @{@"name": @"IOS_PRODUCER", @"version": @"0.147.945", @"number": @"92",
                     @"agent": @"com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                     @"device": @{@"deviceMake": @"Apple", @"deviceModel": @"iPhone16,2", @"osName": @"iPhone", @"osVersion": @"18.3.2.22D82"}};
        case TBClientWebEmbedded:
            return @{@"name": @"WEB_EMBEDDED_PLAYER", @"version": @"2.20260708.00.00", @"number": @"56",
                     @"agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)"};
        case TBClientIOS:
            return @{@"name": @"IOS", @"version": @"21.26.4", @"number": @"5",
                     @"agent": @"com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                     @"device": @{@"deviceMake": @"Apple", @"deviceModel": @"iPhone16,2", @"osName": @"iPhone", @"osVersion": @"18.3.2.22D82"}};
        case TBClientAndroid:
            return @{@"name": @"ANDROID", @"version": @"21.26.364", @"number": @"3",
                     @"agent": @"com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip",
                     @"device": @{@"androidSdkVersion": @30, @"osName": @"Android", @"osVersion": @"11"}};
        case TBClientTV:
            return @{@"name": @"TVHTML5", @"version": @"7.20250209.19.00", @"number": @"85",
                     @"agent": @"Mozilla/5.0 (SMART-TV; Linux; Tizen 6.0) AppleWebKit/537.36 (KHTML, like Gecko) SamsungBrowser/4.0 Chrome/76.0.3809.146 TV Safari/537.36",
                     @"device": @{@"platform": @"TV", @"deviceMake": @"Samsung", @"deviceModel": @"SmartTV", @"osName": @"Tizen", @"osVersion": @"6.0"}};
        default:
            return @{@"name": @"WEB", @"version": @"2.20250312.04.00", @"number": @"1",
                     @"agent": @"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"};
    }
}

static NSInteger TBFormatInteger(id value)
{
    if (![value isKindOfClass:[NSNumber class]] && ![value isKindOfClass:[NSString class]]) return 0;
    double number = [value doubleValue];
    return isfinite(number) && number >= 0 && number <= 1000000 ? (NSInteger)number : 0;
}

static BOOL TBHasDRMValue(id value)
{
    if (!value || value == [NSNull null]) return NO;
    if ([value respondsToSelector:@selector(count)]) return [value count] > 0;
    if ([value isKindOfClass:[NSString class]]) return [value length] > 0;
    return YES;
}

@implementation TBPlayerClient

+ (NSArray *)playbackClients
{
    return @[@(TBClientVisionOS), @(TBClientIOSProducer), @(TBClientWebEmbedded)];
}

+ (NSString *)nameForClient:(TBClient)client
{
    return TBClientConfiguration(client)[@"name"];
}

+ (NSString *)userAgentForClient:(TBClient)client
{
    return TBClientConfiguration(client)[@"agent"];
}

+ (NSDictionary *)contextForClient:(TBClient)client language:(NSString *)language region:(NSString *)region
{
    NSDictionary *profile = TBClientConfiguration(client);
    NSMutableDictionary *fields = [@{@"clientName": profile[@"name"], @"clientVersion": profile[@"version"],
                                     @"hl": language ?: @"en", @"gl": region ?: @"US"} mutableCopy];
    if (profile[@"device"]) [fields addEntriesFromDictionary:profile[@"device"]];
    if (client == TBClientVisionOS || client == TBClientIOSProducer || client == TBClientWebEmbedded || client == TBClientAndroid) {
        fields[@"userAgent"] = profile[@"agent"];
    }
    NSMutableDictionary *context = [@{@"client": fields} mutableCopy];
    if (client == TBClientWebEmbedded) {
        context[@"thirdParty"] = @{@"embedUrl": @"https://github.com/minhtridotnet/tubie-ios"};
    }
    return context;
}

+ (NSDictionary *)headersForClient:(TBClient)client language:(NSString *)language
{
    NSDictionary *profile = TBClientConfiguration(client);
    return @{@"User-Agent": profile[@"agent"], @"X-YouTube-Client-Name": profile[@"number"],
             @"X-YouTube-Client-Version": profile[@"version"], @"Origin": @"https://www.youtube.com",
             @"Accept-Language": language ?: @"en"};
}

+ (NSString *)directURLForFormat:(NSDictionary *)format
{
    if (![format isKindOfClass:[NSDictionary class]]) return nil;
    if (TBHasDRMValue(format[@"drmFamilies"]) || TBHasDRMValue(format[@"licenseInfos"]) ||
        TBHasDRMValue(format[@"drmTrackType"]) || [format[@"isEncrypted"] isEqual:@YES]) return nil;
    return [TBResolver streamURL:format[@"url"]];
}

+ (NSDictionary *)progressiveFormatFromFormats:(NSArray *)formats
{
    return [[self progressiveFormatsFromFormats:formats trackRanks:[TBMediaSelection audioRanksForFormats:formats]] firstObject];
}

+ (NSInteger)progressiveHeightForFormat:(NSDictionary *)format
{
    NSInteger height = TBFormatInteger(format[@"height"]), width = TBFormatInteger(format[@"width"]);
    if (width > 0 && height > 0) height = MIN(width, height);
    if (!height && (!format[@"height"] || format[@"height"] == [NSNull null])) {
        NSInteger itag = TBFormatInteger(format[@"itag"]);
        if (itag == 18) height = 360;
        else if (itag == 22) height = 720;
    }
    return height;
}

+ (NSArray *)progressiveFormatsFromFormats:(NSArray *)formats trackRanks:(NSDictionary *)ranks
{
    if (![formats isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *compatible = [NSMutableArray array];
    for (NSDictionary *format in formats) {
        if (![self directURLForFormat:format]) continue;
        NSString *mime = [format[@"mimeType"] isKindOfClass:[NSString class]] ? format[@"mimeType"] : @"";
        NSString *codecs = [TBMediaSelection codecsFromMIME:mime];
        if (![[[[mime componentsSeparatedByString:@";"] firstObject] lowercaseString] isEqualToString:@"video/mp4"] ||
            ![TBMediaSelection codecs:codecs requireVideo:YES requireAudio:YES] || ![TBMediaSelection legacyAVCLevelSupported:codecs oldDevice:NO]) continue;
        NSInteger height = [self progressiveHeightForFormat:format];
        if (height <= 0 || height > 720) continue;
        NSInteger fps = TBFormatInteger(format[@"fps"]);
        if (fps > 30) continue; // the conservative progressive fallback is usable on A4 as well as newer hardware
        [compatible addObject:format];
    }
    [compatible sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        TBAudioRank ar = [TBMediaSelection audioRankForFormat:a trackRanks:ranks], br = [TBMediaSelection audioRankForFormat:b trackRanks:ranks];
        if (ar != br) return ar > br ? NSOrderedAscending : NSOrderedDescending;
        NSInteger ai = TBFormatInteger(a[@"itag"]), bi = TBFormatInteger(b[@"itag"]);
        if ((ai == 18) != (bi == 18)) return ai == 18 ? NSOrderedAscending : NSOrderedDescending;
        if ((ai == 22) != (bi == 22)) return ai == 22 ? NSOrderedAscending : NSOrderedDescending;
        NSInteger ah = [self progressiveHeightForFormat:a], bh = [self progressiveHeightForFormat:b];
        return ah > bh ? NSOrderedAscending : (ah < bh ? NSOrderedDescending : NSOrderedSame);
    }];
    return compatible;
}

@end
