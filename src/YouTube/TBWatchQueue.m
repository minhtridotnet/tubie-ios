#import "TBWatchQueue.h"

@interface TBWatchQueue ()
@property (nonatomic, strong) TBHTTPTask *task;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) NSUInteger emptyPages;
@end

@implementation TBWatchQueue

- (instancetype)initWithPlaylist:(TBPlaylist *)playlist items:(NSArray *)items currentVideo:(TBVideo *)video index:(NSUInteger)index continuation:(NSString *)continuation
{
    self = [super init];
    if (self) {
        _playlist = playlist;
        _continuation = [continuation copy];
        NSMutableArray *videos = [NSMutableArray array];
        NSUInteger matched = NSNotFound;
        for (NSUInteger i = 0; i < items.count; i++) {
            if (![items[i] isKindOfClass:[TBVideo class]]) continue;
            if (i == index) matched = videos.count;
            [videos addObject:items[i]];
        }
        if (matched == NSNotFound && video.videoId.length) {
            for (NSUInteger i = 0; i < videos.count; i++) {
                if ([[(TBVideo *)videos[i] videoId] isEqualToString:video.videoId]) { matched = i; break; }
            }
        }
        if (matched == NSNotFound && video) { [videos insertObject:video atIndex:0]; matched = 0; }
        _items = videos;
        _index = matched == NSNotFound ? 0 : matched;
    }
    return self;
}

- (void)dealloc { [_task cancel]; }

- (TBVideo *)nextVideo
{
    return self.index < self.items.count && self.index + 1 < self.items.count ? self.items[self.index + 1] : nil;
}

- (void)cancelLoad
{
    self.generation++;
    [self.task cancel];
    self.task = nil;
    self.loading = NO;
}

- (void)loadMore:(void (^)(NSError *))completion
{
    if (self.loading || !self.continuation.length) { if (completion) completion(nil); return; }
    NSString *token = self.continuation;
    self.loading = YES;
    NSUInteger generation = ++self.generation;
    __weak TBWatchQueue *weakSelf = self;
    TBHTTPTask *task = [TBInnertube playlistPage:self.playlist continuation:token completion:^(TBPlaylist *playlist, NSArray *page, NSString *next, NSError *error) {
        TBWatchQueue *s = weakSelf;
        if (!s || s.generation != generation) return;
        s.task = nil;
        s.loading = NO;
        if (!error) {
            NSMutableArray *items = [s.items mutableCopy];
            NSMutableSet *known = [NSMutableSet set];
            if (s.playlist.isMix) for (TBVideo *video in items) if (video.videoId.length) [known addObject:video.videoId];
            NSUInteger added = 0;
            for (id item in page) {
                if (![item isKindOfClass:[TBVideo class]]) continue;
                TBVideo *video = item;
                if (!video.videoId.length || [known containsObject:video.videoId]) continue;
                [items addObject:video];
                added++;
                if (s.playlist.isMix) [known addObject:video.videoId];
            }
            s.items = items;
            s.emptyPages = added ? 0 : s.emptyPages + 1;
            s.continuation = s.emptyPages < 3 && ![token isEqualToString:next] ? next : nil;
        }
        if (completion) completion(error);
    }];
    if (self.loading && self.generation == generation) self.task = task;
}
@end
