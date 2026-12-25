#import "TBShortsTabViewController.h"
#import "TBInnertube.h"
#import "TBLibrary.h"
#import "TBTheme.h"
#import "TBCommon.h"
#import "TBShortMetadata.h"

static NSString * const TBChannelShortsParams = @"EgZzaG9ydHPyBgUKA5oBAA%3D%3D";

@interface TBShortsTabViewController ()
@property (nonatomic, strong) UISegmentedControl *segments;
@end

@implementation TBShortsTabViewController

- (instancetype)init
{
    self = [super initWithStyle:TBGridStyleShorts loader:nil];
    if (self) {
        self.pageSize = TBShortPageSize(TBIsPad());
        self.title = L(@"Shorts");
        self.emptyText = L(@"No shorts found.");
        [self useSource:0];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.segments = [[UISegmentedControl alloc] initWithItems:@[ L(@"Popular"), L(@"Subscriptions") ]];
    self.segments.segmentedControlStyle = UISegmentedControlStyleBar;
    self.segments.selectedSegmentIndex = 0;
    self.segments.frame = CGRectMake(0, 0, 220, 30);
    [self.segments addTarget:self action:@selector(segmentChanged) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = self.segments;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(libraryChanged) name:TBLibraryDidChangeNotification object:nil];
}

- (void)segmentChanged
{
    [self useSource:self.segments.selectedSegmentIndex];
    [self reload];
}

- (void)libraryChanged
{
    if (self.segments.selectedSegmentIndex == 1) [self setLoader:self.loader andReload:self.isViewLoaded && self.view.window != nil];
}

- (void)useSource:(NSInteger)source
{
    if (source == 0) {
        // the search for "shorts" in the user's language returns shelves of them
        [self setLoader:^TBHTTPTask *(NSString *continuation, TBItemsCompletion completion) {
            return [TBInnertube popularShorts:continuation completion:^(NSArray *items, NSString *next, NSError *error) {
                TBApplyShortCounts(items);
                completion(items, next, error);
            }];
        } andReload:NO];
        self.emptyText = L(@"No shorts found.");
        return;
    }
    // Fetch a few channels at a time. Requeue their continuations behind channels still waiting.
    __block NSMutableArray *pendingPages;
    __block NSUInteger pageNumber;
    __block NSMutableSet *tokens;
    [self setLoader:^TBHTTPTask *(NSString *continuation, TBItemsCompletion completion) {
        if (!continuation.length) {
            pendingPages = [NSMutableArray array];
            pageNumber = 0;
            tokens = [NSMutableSet set];
            for (TBChannel *channel in [[TBLibrary shared] subscriptions]) {
                if (channel.channelId.length) [pendingPages addObject:@{@"channel": channel}];
            }
        }
        if (!pendingPages.count) { TBMain(^{ completion(@[], nil, nil); }); return nil; }
        NSMutableArray *queue = pendingPages;
        NSUInteger count = MIN((NSUInteger)6, queue.count);
        NSArray *pages = [queue subarrayWithRange:NSMakeRange(0, count)];
        [queue removeObjectsInRange:NSMakeRange(0, count)];
        TBHTTPTask *outer = [[TBHTTPTask alloc] init];
        NSMutableArray *tasks = [NSMutableArray array];
        outer.cancelBlock = ^{ for (TBHTTPTask *t in tasks) [t cancel]; };
        NSMutableArray *perChannel = [NSMutableArray array];
        for (NSUInteger i = 0; i < count; i++) [perChannel addObject:@[]];
        __block NSUInteger pending = count;
        for (NSUInteger i = 0; i < count; i++) {
            NSDictionary *page = pages[i];
            TBChannel *c = page[@"channel"];
            NSString *token = page[@"token"];
            TBHTTPTask *t = [TBInnertube browse:c.channelId params:TBChannelShortsParams continuation:token completion:^(NSDictionary *response, NSArray *items, NSString *next, NSError *error) {
                if (outer.isCancelled) return;
                NSMutableArray *shorts = [NSMutableArray array];
                for (id item in items) {
                    if (![item isKindOfClass:[TBVideo class]]) continue;
                    TBVideo *v = item;
                    v.isShort = YES;
                    if (!v.channelName.length) { v.channelName = c.title; v.channelId = c.channelId; }
                    [shorts addObject:v];
                }
                if (!error && next.length && ![tokens containsObject:next]) {
                    [tokens addObject:next];
                    [queue addObject:@{@"channel": c, @"token": next}];
                }
                perChannel[i] = shorts;
                if (--pending > 0) return;
                // interleaved: the newest of every channel first
                NSMutableArray *merged = [NSMutableArray array];
                NSUInteger longest = 0;
                for (NSArray *list in perChannel) longest = MAX(longest, list.count);
                for (NSUInteger round = 0; round < longest; round++) {
                    for (NSArray *list in perChannel) if (round < list.count) [merged addObject:list[round]];
                }
                TBApplyShortCounts(merged);
                NSString *more = queue.count ? [NSString stringWithFormat:@"%lu", (unsigned long)++pageNumber] : nil;
                completion(merged, more, nil);
            }];
            if (t) [tasks addObject:t];
        }
        return outer;
    } andReload:NO];
    self.emptyText = [[TBLibrary shared] subscriptions].count ? L(@"The channels you follow have no shorts.") : L(@"Subscribe to channels and their shorts show up here.");
}

@end
