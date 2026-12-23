#import <Foundation/Foundation.h>
@class TBVideo;

// Main-thread updates. The currently presenting player owns its metadata.
void TBUpdateNowPlaying(TBVideo *video, id owner);
void TBClearNowPlaying(id owner);
