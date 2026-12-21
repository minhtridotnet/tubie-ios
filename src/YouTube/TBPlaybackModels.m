#import "TBPlayback.h"

@implementation TBDashFormat
@end
@implementation TBAudioRendition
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
