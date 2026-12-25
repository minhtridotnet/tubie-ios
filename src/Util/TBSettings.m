#import "TBSettings.h"
#import "TBCommon.h"
#import "TBUtils.h"
#import "TBMediaSelection.h"

NSString * const TBQualityAuto = @"auto";

#define DEF [NSUserDefaults standardUserDefaults]

@implementation TBSettings

+ (NSArray *)supportedLanguages
{
    static NSArray *languages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *available = [NSMutableArray array];
        NSBundle *bundle = [NSBundle mainBundle];
        for (NSString *code in bundle.localizations) {
            NSString *directory = [bundle.resourcePath stringByAppendingPathComponent:[code stringByAppendingPathExtension:@"lproj"]];
            NSString *path = [directory stringByAppendingPathComponent:@"Localizable.strings"];
            if (path && ![available containsObject:code] && [[NSFileManager defaultManager] fileExistsAtPath:path]) [available addObject:code];
        }
        [available sortUsingSelector:@selector(compare:)];
        if ([available containsObject:@"en"]) {
            [available removeObject:@"en"];
            [available insertObject:@"en" atIndex:0];
        }
        languages = [available copy];
    });
    return languages;
}

+ (NSString *)deviceLanguage
{
    NSString *language = [[NSLocale preferredLanguages] firstObject];
    NSString *code = [[language componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-_"]] firstObject];
    if (!code.length) code = [[NSLocale currentLocale] objectForKey:NSLocaleLanguageCode];
    return [[self supportedLanguages] containsObject:code ?: @""] ? code : @"en";
}

+ (NSString *)deviceRegion
{
    NSString *region = [[NSLocale currentLocale] objectForKey:NSLocaleCountryCode];
    return region.length ? [region uppercaseString] : @"US";
}

+ (void)registerDefaults
{
    if (![DEF objectForKey:@"commentGIFMode"] && [DEF objectForKey:@"commentGIFsEnabled"])
        [DEF setInteger:[DEF boolForKey:@"commentGIFsEnabled"] ? TBCommentGIFStatic : TBCommentGIFOff forKey:@"commentGIFMode"];
    if ([DEF boolForKey:@"progressiveOnly"]) {
        [DEF setObject:@"360" forKey:@"preferredQuality"];
        [DEF removeObjectForKey:@"progressiveOnly"];
    }
    NSString *model = [TBUtils deviceModel];
    BOOL veryOld = [model isEqualToString:@"iPhone2,1"] || [model isEqualToString:@"iPod3,1"];
    [DEF registerDefaults:@{
        @"darkTheme": @NO,
        @"preferredQuality": veryOld ? @"360" : TBQualityAuto,
        @"backgroundAudio": @YES,
        @"keepScreenOn": @YES,
        @"autoplayNext": @NO,
        @"playbackRate": @1.0f,
        @"centeredControls": @YES,
        @"cinemaMode": @NO,
        @"thumbnailQuality": @([TBUtils screenScale] > 1.0 ? 1 : 0),
        @"commentGIFMode": @([TBUtils physicalMemoryMB] >= 900 ? TBCommentGIFStatic : TBCommentGIFOff),
        @"volumeBrightnessGesture": @YES,
        @"twoFingerTapGesture": @YES,
        @"skipGesture": @YES,
        @"skipSeconds": @10,
        @"holdSpeedGesture": @YES,
        @"pinchFullscreenGesture": @YES,
        @"sponsorBlock": @YES,
        @"sponsorBlockCategories": @[ @"sponsor", @"selfpromo", @"interaction", @"music_offtopic" ],   // (what the SponsorBlock extension skips by itself)
        @"captionsEnabled": @NO,
        @"captionsLanguage": @"",
        @"contentLanguage": [self deviceLanguage],
        @"contentRegion": [self deviceRegion],
        @"keepHistory": @YES,
        @"showDislikes": @YES,
        @"verifyTLS": @YES,
        @"resolverBase": @"",   // user's Pi yt-dlp resolver, empty by default
    }];
}

+ (void)save
{
    [DEF synchronize];
}

+ (void)notify
{
    TBMain(^{
        [[NSNotificationCenter defaultCenter] postNotificationName:TBSettingsDidChangeNotification object:nil];
    });
}

#pragma mark - Appearance

+ (BOOL)darkTheme { return [DEF boolForKey:@"darkTheme"]; }
+ (void)setDarkTheme:(BOOL)value { [DEF setBool:value forKey:@"darkTheme"]; }

#pragma mark - Playback

+ (TBQualityPolicy)qualityPolicy
{
    static TBQualityPolicy policy;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGSize points = [UIScreen mainScreen].bounds.size;
        CGFloat scale = [TBUtils screenScale];
        policy = TBQualityForDevice([TBUtils deviceModel].UTF8String, (int)round(points.width * scale),
                                    (int)round(points.height * scale));
    });
    return policy;
}

+ (NSArray *)qualityKeys
{
    TBQualityPolicy policy = [self qualityPolicy];
    NSMutableArray *keys = [NSMutableArray arrayWithObject:TBQualityAuto];
    for (NSString *height in @[@"1080", @"720", @"480", @"360", @"240", @"144"]) {
        if (height.intValue > policy.maximum) continue;
        if (height.intValue >= 720 && TBQualityAllows(policy, height.intValue, 60, NO)) {
            [keys addObject:[height stringByAppendingString:@"p60"]];
            [keys addObject:[height stringByAppendingString:@"p30"]];
        } else [keys addObject:height];
    }
    return keys;
}

+ (NSString *)preferredQuality
{
    NSString *key = [DEF stringForKey:@"preferredQuality"] ?: TBQualityAuto;
    if ([key isEqualToString:TBQualityAuto]) return key;
    TBQualityPolicy policy = [self qualityPolicy];
    if (key.intValue > policy.maximum) return TBQualityAuto;
    if ([key hasSuffix:@"p60"] && !TBQualityAllows(policy, key.intValue, 60, NO))
        return [NSString stringWithFormat:@"%d", key.intValue];
    return key;
}

+ (BOOL)allowsProgressiveHeight:(NSInteger)height fps:(double)fps codecs:(NSString *)codecs
{
    TBQualityPolicy policy = [self qualityPolicy];
    return TBQualityAllows(policy, (int)height, fps, [[self preferredQuality] isEqualToString:TBQualityAuto]) &&
        [TBMediaSelection AVCLevelSupported:codecs maximum:policy.avcLevel];
}
+ (void)setPreferredQuality:(NSString *)value { [DEF setObject:value ?: TBQualityAuto forKey:@"preferredQuality"]; [self notify]; }

+ (BOOL)backgroundAudio { return [DEF boolForKey:@"backgroundAudio"]; }
+ (void)setBackgroundAudio:(BOOL)value { [DEF setBool:value forKey:@"backgroundAudio"]; [self notify]; }

+ (BOOL)keepScreenOn { return [DEF boolForKey:@"keepScreenOn"]; }
+ (void)setKeepScreenOn:(BOOL)value { [DEF setBool:value forKey:@"keepScreenOn"]; [self notify]; }

+ (BOOL)autoplayNext { return [DEF boolForKey:@"autoplayNext"]; }
+ (void)setAutoplayNext:(BOOL)value { [DEF setBool:value forKey:@"autoplayNext"]; [self notify]; }

+ (float)playbackRate
{
    float rate = [DEF floatForKey:@"playbackRate"];
    return (rate >= 0.5f && rate <= 2.0f) ? rate : 1.0f;
}
+ (void)setPlaybackRate:(float)value { [DEF setFloat:MAX(0.5f, MIN(2.0f, value)) forKey:@"playbackRate"]; [self notify]; }
+ (BOOL)cinemaMode { return [DEF boolForKey:@"cinemaMode"]; }
+ (void)setCinemaMode:(BOOL)value { [DEF setBool:value forKey:@"cinemaMode"]; [self notify]; }
+ (NSInteger)thumbnailQuality { return MAX(0, MIN(2, [DEF integerForKey:@"thumbnailQuality"])); }
+ (void)setThumbnailQuality:(NSInteger)value { [DEF setInteger:MAX(0, MIN(2, value)) forKey:@"thumbnailQuality"]; [self notify]; }
+ (BOOL)centeredControls { return [DEF boolForKey:@"centeredControls"]; }
+ (void)setCenteredControls:(BOOL)value { [DEF setBool:value forKey:@"centeredControls"]; [self notify]; }
+ (TBCommentGIFMode)commentGIFMode
{
    NSInteger mode = [DEF integerForKey:@"commentGIFMode"];
    return mode >= TBCommentGIFOff && mode <= TBCommentGIFOn ? (TBCommentGIFMode)mode : TBCommentGIFOff;
}
+ (void)setCommentGIFMode:(TBCommentGIFMode)value
{
    [DEF setInteger:value >= TBCommentGIFOff && value <= TBCommentGIFOn ? value : TBCommentGIFOff forKey:@"commentGIFMode"];
    [self notify];
}

#pragma mark - Gestures

+ (BOOL)volumeBrightnessGesture { return [DEF boolForKey:@"volumeBrightnessGesture"]; }
+ (void)setVolumeBrightnessGesture:(BOOL)value { [DEF setBool:value forKey:@"volumeBrightnessGesture"]; [self notify]; }
+ (BOOL)twoFingerTapGesture { return [DEF boolForKey:@"twoFingerTapGesture"]; }
+ (void)setTwoFingerTapGesture:(BOOL)value { [DEF setBool:value forKey:@"twoFingerTapGesture"]; [self notify]; }
+ (BOOL)skipGesture { return [DEF boolForKey:@"skipGesture"]; }
+ (void)setSkipGesture:(BOOL)value { [DEF setBool:value forKey:@"skipGesture"]; [self notify]; }
+ (NSInteger)skipSeconds
{
    NSInteger seconds = [DEF integerForKey:@"skipSeconds"];
    return seconds >= 1 && seconds <= 300 ? seconds : 10;
}
+ (void)setSkipSeconds:(NSInteger)value { [DEF setInteger:MAX(1, MIN(300, value)) forKey:@"skipSeconds"]; [self notify]; }
+ (BOOL)holdSpeedGesture { return [DEF boolForKey:@"holdSpeedGesture"]; }
+ (void)setHoldSpeedGesture:(BOOL)value { [DEF setBool:value forKey:@"holdSpeedGesture"]; [self notify]; }
+ (BOOL)pinchFullscreenGesture { return [DEF boolForKey:@"pinchFullscreenGesture"]; }
+ (void)setPinchFullscreenGesture:(BOOL)value { [DEF setBool:value forKey:@"pinchFullscreenGesture"]; [self notify]; }

#pragma mark - SponsorBlock

+ (BOOL)sponsorBlock { return [DEF boolForKey:@"sponsorBlock"]; }
+ (void)setSponsorBlock:(BOOL)value { [DEF setBool:value forKey:@"sponsorBlock"]; [self notify]; }

+ (NSArray *)sponsorBlockCategories
{
    if (![self sponsorBlock]) return @[];
    return [DEF arrayForKey:@"sponsorBlockCategories"] ?: @[];
}

+ (void)setSponsorBlockCategories:(NSArray *)value { [DEF setObject:value ?: @[] forKey:@"sponsorBlockCategories"]; [self notify]; }

#pragma mark - Captions

+ (BOOL)captionsEnabled { return [DEF boolForKey:@"captionsEnabled"]; }
+ (void)setCaptionsEnabled:(BOOL)value { [DEF setBool:value forKey:@"captionsEnabled"]; [self notify]; }

+ (NSString *)captionsLanguage { return [DEF stringForKey:@"captionsLanguage"] ?: @""; }
+ (void)setCaptionsLanguage:(NSString *)value { [DEF setObject:value ?: @"" forKey:@"captionsLanguage"]; [self notify]; }

#pragma mark - Content

+ (NSString *)contentLanguage
{
    NSString *code = [DEF stringForKey:@"contentLanguage"];
    return [[self supportedLanguages] containsObject:code ?: @""] ? code : [self deviceLanguage];
}
+ (void)setContentLanguage:(NSString *)value
{
    [DEF setObject:[[self supportedLanguages] containsObject:value ?: @""] ? value : [self deviceLanguage] forKey:@"contentLanguage"];
    [self notify];
}

+ (NSString *)contentRegion { return [DEF stringForKey:@"contentRegion"] ?: [self deviceRegion]; }
+ (void)setContentRegion:(NSString *)value { [DEF setObject:value ?: [self deviceRegion] forKey:@"contentRegion"]; [self notify]; }

+ (BOOL)keepHistory { return [DEF boolForKey:@"keepHistory"]; }
+ (void)setKeepHistory:(BOOL)value { [DEF setBool:value forKey:@"keepHistory"]; [self notify]; }

+ (BOOL)showDislikes { return [DEF boolForKey:@"showDislikes"]; }
+ (void)setShowDislikes:(BOOL)value { [DEF setBool:value forKey:@"showDislikes"]; [self notify]; }

#pragma mark - Network

+ (BOOL)verifyTLS { return [DEF boolForKey:@"verifyTLS"]; }
+ (void)setVerifyTLS:(BOOL)value { [DEF setBool:value forKey:@"verifyTLS"]; }

+ (NSString *)resolverBase
{
    NSString *base = [[DEF stringForKey:@"resolverBase"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([base hasSuffix:@"/"]) base = [base substringToIndex:base.length - 1];   // no trailing slash
    return base ?: @"";
}
+ (void)setResolverBase:(NSString *)value { [DEF setObject:value ?: @"" forKey:@"resolverBase"]; [self notify]; }

#pragma mark - Resume positions

+ (NSTimeInterval)resumePositionForVideo:(NSString *)videoId
{
    if (!videoId.length) return 0;
    NSDictionary *all = [DEF dictionaryForKey:@"resumePositions"];
    return TBDbl(all[videoId]);
}

+ (void)setResumePosition:(NSTimeInterval)seconds forVideo:(NSString *)videoId
{
    if (!videoId.length) return;
    NSMutableDictionary *all = [[DEF dictionaryForKey:@"resumePositions"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableArray *order = [[DEF arrayForKey:@"resumeOrder"] mutableCopy] ?: [NSMutableArray array];
    [order removeObject:videoId];
    if (seconds > 5) {
        all[videoId] = @(floor(seconds));
        [order addObject:videoId];
    } else {
        [all removeObjectForKey:videoId];
    }
    while (order.count > 300) {
        [all removeObjectForKey:order[0]];
        [order removeObjectAtIndex:0];
    }
    [DEF setObject:all forKey:@"resumePositions"];
    [DEF setObject:order forKey:@"resumeOrder"];
}

#pragma mark - Search history

+ (NSArray *)recentSearches
{
    return [DEF arrayForKey:@"recentSearches"] ?: @[];
}

+ (void)addRecentSearch:(NSString *)query
{
    NSString *q = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!q.length) return;
    NSMutableArray *list = [[self recentSearches] mutableCopy];
    for (NSInteger i = (NSInteger)list.count - 1; i >= 0; i--) {
        if ([list[(NSUInteger)i] caseInsensitiveCompare:q] == NSOrderedSame) [list removeObjectAtIndex:(NSUInteger)i];
    }
    [list insertObject:q atIndex:0];
    while (list.count > 15) [list removeLastObject];
    [DEF setObject:list forKey:@"recentSearches"];
}

+ (void)removeRecentSearch:(NSString *)query
{
    NSMutableArray *list = [[self recentSearches] mutableCopy];
    [list removeObject:query];
    [DEF setObject:list forKey:@"recentSearches"];
}

+ (void)clearRecentSearches
{
    [DEF removeObjectForKey:@"recentSearches"];
}

@end
