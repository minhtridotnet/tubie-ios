#import <UIKit/UIKit.h>
@class AVPlayerItem, TBPlaybackSource, TBPlayerView;

NSTimeInterval TBBufferedAhead(AVPlayerItem *item, NSTimeInterval position);
NSString *TBPlaybackContext(AVPlayerItem *item, TBPlaybackSource *source, NSTimeInterval position);

@interface TBPlaybackStatsView : UIView
@property (nonatomic, copy) dispatch_block_t onClose;
@property (nonatomic) CGPoint preferredOrigin;
- (void)placeInPlayer:(TBPlayerView *)player;
- (void)updateForPlayer:(TBPlayerView *)player source:(TBPlaybackSource *)source videoID:(NSString *)videoID;
@end
