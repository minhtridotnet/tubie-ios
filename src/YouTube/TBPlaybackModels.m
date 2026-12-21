#import "TBPlayback.h"

@implementation TBDashFormat
@end
@implementation TBAudioRendition
@end

@implementation TBProgressiveFormat
@end

@implementation TBPlayerInfo

- (BOOL)isPlayable
{
    return [self.status isEqualToString:@"OK"] && (self.hlsManifestURL.length || self.progressiveURL.length || (self.dashVideo.count && self.dashAudio));
}

@end

@implementation TBPlaybackSource

- (BOOL)hasHLS
{
    return self.variants.count > 0;
}

- (BOOL)isRemuxed
{
    return self.variants.count > 0 && [(TBVariant *)self.variants[0] dash] != nil;
}

@end

@implementation TBVariant

- (BOOL)isH264
{
    return [self.codecs rangeOfString:@"avc1" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

- (NSInteger)qualityLines
{
    return self.width > 0 && self.width < self.height ? self.width : self.height;
}

- (NSString *)title
{
    NSInteger lines = [self qualityLines];
    if (lines <= 0) return NSLocalizedString(@"Video", nil);
    if (self.frameRate > 30.5) return [NSString stringWithFormat:@"%ldp%.0f", (long)lines, self.frameRate];
    return [NSString stringWithFormat:@"%ldp", (long)lines];
}

- (NSString *)qualityKey
{
    return [NSString stringWithFormat:@"%ld", (long)[self qualityLines]];
}

@end
