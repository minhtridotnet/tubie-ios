#import "TBInnertube.h"

@interface TBWatchQueue : NSObject
@property (nonatomic, strong) TBPlaylist *playlist;
@property (nonatomic, copy) NSArray *items;
@property (nonatomic) NSUInteger index;
@property (nonatomic, copy) NSString *continuation;
@property (nonatomic) BOOL expanded;
@property (nonatomic, readonly) BOOL loading;
- (instancetype)initWithPlaylist:(TBPlaylist *)playlist items:(NSArray *)items currentVideo:(TBVideo *)video index:(NSUInteger)index continuation:(NSString *)continuation;
- (TBVideo *)nextVideo;
- (void)loadMore:(void (^)(NSError *error))completion;
- (void)cancelLoad;
@end
