#import "TBHomeViewController.h"
#import "TBNavigator.h"
#import "TBInnertube.h"
#import "TBLibrary.h"
#import "TBAccount.h"
#import "TBTheme.h"
#import "TBCells.h"
#import "TBCommon.h"

static const NSUInteger TBHomeShelfLimit = 8;

@interface TBHomeViewController ()
@property (nonatomic, strong) NSMutableArray *tasks;
@property (nonatomic, strong) NSMutableDictionary *fullShelves;   // title -> TBShelf with every item
@property (nonatomic, strong) NSMutableArray *remoteShelfTitles;  // ordered list of remote shelf titles
@property (nonatomic, strong) NSDate *loadedAt;
@property (nonatomic) BOOL loading;
@property (nonatomic, strong) NSCache *channelImages;
@property (nonatomic, strong) NSMutableDictionary *avatarRequests;
@property (nonatomic) BOOL avatarScanScheduled;
@end

@implementation TBHomeViewController

- (instancetype)init
{
    self = [super initWithStyle:TBGridStyleVideos loader:nil];
    if (self) {
        self.title = L(@"Home");
        self.refreshableShelves = YES;
        self.emptyText = L(@"Nothing could be loaded. Pull down to try again.");
        _tasks = [NSMutableArray array];
        _channelImages = [[NSCache alloc] init];
        _channelImages.countLimit = 200;
        _avatarRequests = [NSMutableDictionary dictionary];
        _fullShelves = [NSMutableDictionary dictionary];
        _remoteShelfTitles = [NSMutableArray array];
        __weak TBHomeViewController *weakSelf = self;
        self.onSelectShelf = ^(TBShelf *shelf) {
            TBHomeViewController *s = weakSelf;
            TBShelf *full = s.fullShelves[shelf.title ?: @""] ?: shelf;
            [TBNavigator openShelf:full from:s];
        };
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    for (TBHTTPTask *t in _tasks) [t cancel];
    for (TBHTTPTask *task in _avatarRequests.allValues) [task cancel];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationItem.title = @"Tubie";
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(libraryChanged) name:TBLibraryDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(accountChanged) name:TBAccountDidChangeNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (!self.loading && (!self.loadedAt || -[self.loadedAt timeIntervalSinceNow] > 900)) [self reload];
    else [self refreshLocalShelves];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [self scheduleAvatarScan];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    [self scheduleAvatarScan];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    [super scrollViewDidScroll:scrollView];
    [self scheduleAvatarScan];
}

- (void)scheduleAvatarScan
{
    if (!TBIsPad() || self.avatarScanScheduled || !self.view.window) return;
    self.avatarScanScheduled = YES;
    __weak TBHomeViewController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        TBHomeViewController *home = weakSelf;
        home.avatarScanScheduled = NO;
        [home updateVisibleAvatars];
    });
}

- (void)updateVisibleAvatars
{
    if (!self.view.window) return;
    NSArray *paths = [self.collectionView indexPathsForVisibleItems];
    for (NSIndexPath *path in paths) {
        id item = [self itemAt:path];
        if (![item isKindOfClass:[TBVideo class]]) continue;
        TBVideo *video = item;
        if (video.channelAvatarURL.length && video.channelId.length)
            [self.channelImages setObject:video.channelAvatarURL forKey:video.channelId];
    }
    for (NSIndexPath *path in paths) {
        id item = [self itemAt:path];
        if (![item isKindOfClass:[TBVideo class]]) continue;
        TBVideo *video = item;
        NSString *channelId = video.channelId;
        if (video.channelAvatarURL.length || ![channelId hasPrefix:@"UC"] || channelId.length != 24) continue;
        TBVideoCell *cell = (TBVideoCell *)[self.collectionView cellForItemAtIndexPath:path];
        if (![cell isKindOfClass:[TBVideoCell class]]) continue;
        NSString *url = [self.channelImages objectForKey:channelId];
        if (url) {
            if (url.length) {
                video.channelAvatarURL = url;
                [cell setChannelAvatar:url];
            }
            continue;
        }
        if (self.avatarRequests[channelId] || self.avatarRequests.count >= 2) continue;
        __weak TBHomeViewController *weakSelf = self;
        TBHTTPTask *task = [TBInnertube channel:channelId params:nil completion:^(TBChannel *channel, NSArray *items, NSString *continuation, NSError *error) {
            TBHomeViewController *home = weakSelf;
            if (!home) return;
            [home.avatarRequests removeObjectForKey:channelId];
            NSString *avatar = [channel.channelId isEqualToString:channelId] ? channel.avatarURL : nil;
            [home.channelImages setObject:avatar ?: @"" forKey:channelId];
            [home scheduleAvatarScan];
        }];
        if (task) self.avatarRequests[channelId] = task;
    }
}

- (void)libraryChanged
{
    if (self.isViewLoaded && self.view.window) [self refreshLocalShelves];
}

- (void)accountChanged
{
    self.loadedAt = nil;
    [self.channelImages removeAllObjects];
    [self.fullShelves removeAllObjects];
    [self.remoteShelfTitles removeAllObjects];
    if (self.isViewLoaded && self.view.window) [self reload];
}

#pragma mark - Loading

// (the base class pulls through here)
- (void)reload
{
    if (self.loading) return;
    for (TBHTTPTask *t in self.tasks) [t cancel];
    [self.tasks removeAllObjects];
    self.loading = YES;
    BOOL signedIn = [[TBAccount shared] isSignedIn];
    NSArray *pages = @[ @[ L(@"Music"), TBBrowseMusic ], @[ L(@"News"), TBBrowseNews ], @[ L(@"Sports"), TBBrowseSports ],
                        @[ L(@"Live"), TBBrowseLive ], @[ L(@"Gaming"), TBBrowseGaming ] ];
    NSMutableArray *results = [NSMutableArray array];
    for (NSUInteger i = 0; i < pages.count; i++) [results addObject:[NSNull null]];
    __block NSArray *recommendedShelves = nil;
    __block NSUInteger pending = pages.count + (signedIn ? 2 : 1);
    __weak TBHomeViewController *weakSelf = self;
    void (^finish)(void) = ^{
        TBHomeViewController *s = weakSelf;
        if (!s || --pending > 0) return;
        s.loading = NO;
        s.loadedAt = [NSDate date];
        [s.remoteShelfTitles removeAllObjects];
        NSMutableArray *shelves = [NSMutableArray array];

        // 1. Continue watching
        [shelves addObjectsFromArray:[s localContinueWatchingShelves]];

        // 2. Recommended shelves (when signed in)
        if (recommendedShelves.count) {
            for (TBShelf *recShelf in recommendedShelves) {
                if (!recShelf.items.count) continue;
                NSString *title = recShelf.title.length ? recShelf.title : L(@"Recommended");
                s.fullShelves[title] = recShelf;
                [s.remoteShelfTitles addObject:title];
                TBShelf *display = [[TBShelf alloc] init];
                display.title = title;
                display.items = recShelf.items.count > TBHomeShelfLimit ? [recShelf.items subarrayWithRange:NSMakeRange(0, TBHomeShelfLimit)] : recShelf.items;
                [shelves addObject:display];
            }
        }

        // 3. Subscriptions feed
        [shelves addObjectsFromArray:[s localSubscriptionsShelves]];

        // 4. Topic shelves (Music, News, Sports, Live, Gaming)
        for (NSUInteger i = 0; i < pages.count; i++) {
            if (results[i] == [NSNull null]) continue;
            NSArray *pageShelves = results[i];
            NSString *pageTitle = [TBArr(pages[i]) objectAtIndex:0];
            NSMutableArray *all = [NSMutableArray array];
            for (TBShelf *shelf in pageShelves) [all addObjectsFromArray:shelf.items];
            if (!all.count) continue;
            TBShelf *full = [[TBShelf alloc] init];
            full.title = pageTitle;
            full.items = all;
            s.fullShelves[pageTitle] = full;
            [s.remoteShelfTitles addObject:pageTitle];
            TBShelf *display = [[TBShelf alloc] init];
            display.title = pageTitle;
            display.items = all.count > TBHomeShelfLimit ? [all subarrayWithRange:NSMakeRange(0, TBHomeShelfLimit)] : all;
            [shelves addObject:display];
        }
        [s replaceShelves:shelves];
        [s scheduleAvatarScan];
    };
    if (signedIn) {
        TBHTTPTask *recTask = [TBInnertube authenticatedShelvesOfPage:@"FEwhat_to_watch" completion:^(NSArray *recShelves, NSError *error) {
            if (recShelves.count) recommendedShelves = recShelves;
            if (error) TBLog(@"Home: FEwhat_to_watch failed: %@", error.localizedDescription);
            finish();
        }];
        if (recTask) [self.tasks addObject:recTask];
    }
    for (NSUInteger i = 0; i < pages.count; i++) {
        NSString *browseId = [TBArr(pages[i]) objectAtIndex:1];
        TBHTTPTask *t = [TBInnertube shelvesOfPage:browseId completion:^(NSArray *pageShelves, NSError *error) {
            if (pageShelves) results[i] = pageShelves;
            if (error) TBLog(@"Home: %@ failed: %@", browseId, error.localizedDescription);
            finish();
        }];
        if (t) [self.tasks addObject:t];
    }
    TBHTTPTask *feed = [[TBLibrary shared] feedForce:self.loadedAt != nil completion:^(NSArray *videos, NSError *error) { finish(); }];
    if (feed) [self.tasks addObject:feed];
}

- (NSArray *)localContinueWatchingShelves
{
    NSMutableArray *unfinished = [NSMutableArray array];
    for (TBVideo *v in [[TBLibrary shared] history]) {
        if (v.position > 30 && (v.lengthSeconds <= 0 || v.position < v.lengthSeconds - 30) && !v.isShort) [unfinished addObject:v];
        if (unfinished.count >= 6) break;
    }
    if (unfinished.count) {
        TBShelf *shelf = [[TBShelf alloc] init];
        shelf.title = L(@"Continue watching");
        shelf.items = unfinished;
        return @[ shelf ];
    }
    return @[];
}

- (NSArray *)localSubscriptionsShelves
{
    NSArray *feed = [[TBLibrary shared] cachedFeed];
    if (feed.count) {
        TBShelf *shelf = [[TBShelf alloc] init];
        shelf.title = L(@"Subscriptions");
        shelf.items = feed.count > TBHomeShelfLimit ? [feed subarrayWithRange:NSMakeRange(0, TBHomeShelfLimit)] : feed;
        TBShelf *full = [[TBShelf alloc] init];
        full.title = shelf.title;
        full.items = feed;
        self.fullShelves[shelf.title] = full;
        return @[ shelf ];
    }
    return @[];
}

// Continue watching and the subscriptions feed, from what is on the device
- (NSArray *)localShelves
{
    NSMutableArray *shelves = [NSMutableArray arrayWithArray:[self localContinueWatchingShelves]];
    [shelves addObjectsFromArray:[self localSubscriptionsShelves]];
    return shelves;
}

- (void)refreshLocalShelves
{
    if (self.loading || !self.loadedAt) return;
    NSMutableArray *shelves = [NSMutableArray arrayWithArray:[self localContinueWatchingShelves]];
    NSSet *topicTitles = [NSSet setWithObjects:L(@"Music"), L(@"News"), L(@"Sports"), L(@"Live"), L(@"Gaming"), nil];
    NSSet *localTitles = [NSSet setWithObjects:L(@"Continue watching"), L(@"Subscriptions"), nil];
    for (NSString *title in self.remoteShelfTitles) {
        if ([topicTitles containsObject:title] || [localTitles containsObject:title]) continue;
        TBShelf *full = self.fullShelves[title];
        if (!full) continue;
        TBShelf *display = [[TBShelf alloc] init];
        display.title = title;
        display.items = full.items.count > TBHomeShelfLimit ? [full.items subarrayWithRange:NSMakeRange(0, TBHomeShelfLimit)] : full.items;
        [shelves addObject:display];
    }
    [shelves addObjectsFromArray:[self localSubscriptionsShelves]];
    for (NSString *title in self.remoteShelfTitles) {
        if (![topicTitles containsObject:title]) continue;
        TBShelf *full = self.fullShelves[title];
        if (!full) continue;
        TBShelf *display = [[TBShelf alloc] init];
        display.title = title;
        display.items = full.items.count > TBHomeShelfLimit ? [full.items subarrayWithRange:NSMakeRange(0, TBHomeShelfLimit)] : full.items;
        [shelves addObject:display];
    }
    [self replaceShelves:shelves];
    [self scheduleAvatarScan];
}

- (NSArray *)currentRemoteShelves
{
    NSMutableArray *remote = [NSMutableArray array];
    NSSet *local = [NSSet setWithObjects:L(@"Continue watching"), L(@"Subscriptions"), nil];
    for (NSString *title in self.remoteShelfTitles) {
        TBShelf *full = self.fullShelves[title];
        if (!full || [local containsObject:title]) continue;
        TBShelf *display = [[TBShelf alloc] init];
        display.title = title;
        display.items = full.items.count > TBHomeShelfLimit ? [full.items subarrayWithRange:NSMakeRange(0, TBHomeShelfLimit)] : full.items;
        [remote addObject:display];
    }
    return remote;
}

@end
