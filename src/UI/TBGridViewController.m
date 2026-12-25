#import "TBRefreshControl.h"
#import "TBGridViewController.h"
#import "TBLibrary.h"
#import "TBCells.h"
#import "TBShortMetadata.h"
#import "TBNavigator.h"
#import "TBTheme.h"
#import "TBAccount.h"
#import "TBUtils.h"
#import "TBModern.h"
#import "TBCommon.h"

static NSString * const kFooterId = @"footer";
static NSString * const TBGridAvatarReady = @"TBGridAvatarReady";

// Home and History share these on the main thread, including the two-request limit.
static NSCache *TBGridChannelImages;
static NSMutableDictionary *TBGridAvatarRequests;

@interface TBGridFooterView : PSUICollectionReusableView
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@end

@implementation TBGridFooterView
- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:[[TBTheme shared] spinnerStyle]];
        _spinner.hidesWhenStopped = YES;
        _spinner.center = CGPointMake(frame.size.width / 2, frame.size.height / 2);
        _spinner.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
        [self addSubview:_spinner];
    }
    return self;
}
@end

@interface TBGridViewController () <PSUICollectionViewDataSource, PSUICollectionViewDelegateFlowLayout, UIActionSheetDelegate>
@property (nonatomic, strong) PSUICollectionView *collectionView;
@property (nonatomic, strong) PSUICollectionViewFlowLayout *layout;
@property (nonatomic, strong) NSMutableArray *sections;        // TBShelf; a plain list is one shelf without a title
@property (nonatomic, copy) NSString *nextContinuation;
@property (nonatomic, strong) NSMutableArray *bufferedItems;
@property (nonatomic) NSUInteger rowsPerPage;
@property (nonatomic) BOOL hasMore;
@property (nonatomic) BOOL loading;
@property (nonatomic) BOOL fixedList;
@property (nonatomic, strong) TBHTTPTask *task;
@property (nonatomic, strong) TBRefreshControl *refreshControl;
@property (nonatomic, strong) UIActivityIndicatorView *bottomRefresh;
@property (nonatomic) CGFloat bottomRefreshInset;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) NSDate *loadedAt;
@property (nonatomic) CGFloat headerHeight;
@property (nonatomic) BOOL firstPageFailed;
@property (nonatomic) BOOL avatarScanScheduled;
@property (nonatomic, strong) id pressedItem;
@end

@implementation TBGridViewController

- (instancetype)initWithStyle:(TBGridStyle)style loader:(TBGridLoader)loader
{
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _style = style;
        _loader = [loader copy];
        _sections = [NSMutableArray array];
        _refreshesOnAppear = YES;
        _staleAfter = 300;
        _shortsOpenAsFeed = YES;
        _emptyText = L(@"Nothing here right now.");
    }
    return self;
}

- (void)dealloc
{
    [_task cancel];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (NSArray *)items
{
    NSMutableArray *all = [NSMutableArray array];
    for (TBShelf *s in self.sections) [all addObjectsFromArray:s.items];
    return all;
}

- (TBShelf *)plainShelf
{
    if (!self.sections.count) {
        TBShelf *s = [[TBShelf alloc] init];
        s.items = @[];
        [self.sections addObject:s];
    }
    return self.sections[0];
}

#pragma mark - View

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.layout = [[PSUICollectionViewFlowLayout alloc] init];
    self.layout.scrollDirection = PSTCollectionViewScrollDirectionVertical;
    self.collectionView = [[PSUICollectionView alloc] initWithFrame:self.view.bounds collectionViewLayout:self.layout];
    self.collectionView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    self.collectionView.alwaysBounceVertical = YES;
    [self.collectionView registerClass:[TBVideoCell class] forCellWithReuseIdentifier:[TBVideoCell reuseIdentifier]];
    [self.collectionView registerClass:[TBShortCell class] forCellWithReuseIdentifier:[TBShortCell reuseIdentifier]];
    [self.collectionView registerClass:[TBChannelCell class] forCellWithReuseIdentifier:[TBChannelCell reuseIdentifier]];
    [self.collectionView registerClass:[TBGridFooterView class] forSupplementaryViewOfKind:PSTCollectionElementKindSectionFooter withReuseIdentifier:kFooterId];
    [self.collectionView registerClass:[TBGridHeaderView class] forSupplementaryViewOfKind:PSTCollectionElementKindSectionHeader withReuseIdentifier:[TBGridHeaderView reuseIdentifier]];
    [self.view addSubview:self.collectionView];

    NSString *documents = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    NSFileManager *files = [NSFileManager defaultManager];
    BOOL testEarlierUI = [files fileExistsAtPath:[documents stringByAppendingPathComponent:@"debug"]] &&
        [files fileExistsAtPath:[documents stringByAppendingPathComponent:@"force-ios5-ui"]];
    Class refreshClass = testEarlierUI ? [TBRefreshControl class] : (NSClassFromString(@"UIRefreshControl") ?: [TBRefreshControl class]);
    self.refreshControl = [[refreshClass alloc] init];
    [self.refreshControl addTarget:self action:@selector(pulled) forControlEvents:UIControlEventValueChanged];
    [self.collectionView addSubview:self.refreshControl];
    if (self.loadsChannelAvatars && TBIsPad()) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            TBGridChannelImages = [[NSCache alloc] init];
            TBGridChannelImages.countLimit = 200;
            TBGridAvatarRequests = [NSMutableDictionary dictionary];
        });
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(avatarReady:)
            name:TBGridAvatarReady object:nil];
    }
    if (self.refreshableShelves) {
        self.bottomRefresh = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:[[TBTheme shared] spinnerStyle]];
        self.bottomRefresh.hidesWhenStopped = YES;
        [self.collectionView addSubview:self.bottomRefresh];
    }

    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPressed:)];
    press.minimumPressDuration = 0.6;
    [self.collectionView addGestureRecognizer:press];

    self.messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.messageLabel.backgroundColor = [UIColor clearColor];
    self.messageLabel.numberOfLines = 0;
    self.messageLabel.textAlignment = UITextAlignmentCenter;
    self.messageLabel.font = [UIFont systemFontOfSize:15];
    self.messageLabel.hidden = YES;
    [self.view addSubview:self.messageLabel];

    self.retryButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.retryButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [self.retryButton setTitle:L(@"Try Again") forState:UIControlStateNormal];
    [self.retryButton addTarget:self action:@selector(reload) forControlEvents:UIControlEventTouchUpInside];
    self.retryButton.hidden = YES;
    [self.view addSubview:self.retryButton];

    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.spinner.hidesWhenStopped = YES;
    [self.view addSubview:self.spinner];

    if (self.headerView) [self installHeader];
    [self applyTheme];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(themeChanged) name:TBThemeDidChangeNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (self.navigationController) [[TBTheme shared] applyToNavigationBar:self.navigationController.navigationBar];
    if (!self.fixedList && !self.items.count && !self.loading && !self.firstPageFailed && self.loader) {
        [self reload];
    } else if (self.refreshesOnAppear && !self.fixedList && self.loadedAt && -[self.loadedAt timeIntervalSinceNow] > self.staleAfter && !self.loading) {
        [self reload];
    } else {
        // (a video watched meanwhile: its progress bar)
        [self.collectionView reloadData];
    }
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [self scheduleAvatarScan];
}

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    [self layoutChrome];
    [self scheduleAvatarScan];
}

- (void)layoutChrome
{
    CGRect b = self.view.bounds;
    self.messageLabel.frame = CGRectMake(30, b.size.height * 0.35 + self.headerHeight / 2, b.size.width - 60, 80);
    self.retryButton.frame = CGRectMake(floor((b.size.width - 120) / 2), CGRectGetMaxY(self.messageLabel.frame) + 8, 120, 34);
    self.spinner.center = CGPointMake(b.size.width / 2, b.size.height * 0.4 + self.headerHeight / 2);
    if (self.headerView) self.headerView.frame = CGRectMake(0, -self.headerHeight, b.size.width, self.headerHeight);
    [self.layout invalidateLayout];
}

- (void)willAnimateRotationToInterfaceOrientation:(UIInterfaceOrientation)toInterfaceOrientation duration:(NSTimeInterval)duration
{
    [super willAnimateRotationToInterfaceOrientation:toInterfaceOrientation duration:duration];
    [self.layout invalidateLayout];
}

- (void)applyTheme
{
    TBTheme *t = [TBTheme shared];
    self.view.backgroundColor = [t backgroundColor];
    self.collectionView.backgroundColor = [t backgroundColor];
    self.collectionView.indicatorStyle = t.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleDefault;
    self.messageLabel.textColor = [t secondaryTextColor];
    [self.retryButton setTitleColor:[t primaryTextColor] forState:UIControlStateNormal];
    [self.retryButton setBackgroundImage:[t buttonImageHighlighted:NO] forState:UIControlStateNormal];
    [self.retryButton setBackgroundImage:[t buttonImageHighlighted:YES] forState:UIControlStateHighlighted];
    self.spinner.activityIndicatorViewStyle = t.isDark ? UIActivityIndicatorViewStyleWhiteLarge : UIActivityIndicatorViewStyleGray;
    self.refreshControl.tintColor = t.isDark ? [UIColor whiteColor] : nil;
    self.bottomRefresh.activityIndicatorViewStyle = [t spinnerStyle];
    [self.collectionView reloadData];
}

- (void)themeChanged
{
    [self applyTheme];
}

#pragma mark - Header

- (void)setHeaderView:(UIView *)headerView
{
    [_headerView removeFromSuperview];
    _headerView = headerView;
    _headerHeight = headerView.frame.size.height;
    if (self.isViewLoaded) [self installHeader];
}

- (void)installHeader
{
    if (!self.headerView) return;
    [self.collectionView addSubview:self.headerView];
    [self setHeaderHeight:self.headerHeight];
}

- (void)setHeaderHeight:(CGFloat)height
{
    _headerHeight = height;
    UIEdgeInsets insets = self.collectionView.contentInset;
    insets.top = height;
    self.collectionView.contentInset = insets;
    self.collectionView.scrollIndicatorInsets = UIEdgeInsetsMake(height, 0, 0, 0);
    if (self.headerView) self.headerView.frame = CGRectMake(0, -height, self.view.bounds.size.width, height);
    [self layoutChrome];
}

#pragma mark - Loading

- (void)endRefresh
{
    [self.refreshControl endRefreshing];
    if (self.bottomRefreshInset) {
        UIEdgeInsets inset = self.collectionView.contentInset;
        inset.bottom -= self.bottomRefreshInset;
        self.collectionView.contentInset = inset;
        self.bottomRefreshInset = 0;
        [self.bottomRefresh stopAnimating];
    }
}

- (void)pulled
{
    if ((self.fixedList && !self.refreshableShelves) || self.bottomRefreshInset) {
        [self.refreshControl endRefreshing];
        return;
    }
    [self reload];
}

- (void)showMessage:(NSString *)text retry:(BOOL)retry
{
    self.messageLabel.text = text;
    self.messageLabel.hidden = text.length == 0;
    self.retryButton.hidden = !retry;
}

- (void)setLoader:(TBGridLoader)loader andReload:(BOOL)reload
{
    _loader = [loader copy];
    [self.task cancel];
    [self endRefresh];
    self.task = nil;
    self.loading = NO;
    self.firstPageFailed = NO;
    self.loadedAt = nil;
    self.bufferedItems = nil;
    self.nextContinuation = nil;
    [self.sections removeAllObjects];
    self.hasMore = NO;
    self.fixedList = NO;
    if (self.isViewLoaded) {
        [self.collectionView reloadData];
        [self showMessage:nil retry:NO];
        if (reload) [self reload];
    }
}

- (void)reload
{
    if (!self.loader) { [self endRefresh]; return; }
    [self.task cancel];
    self.fixedList = NO;
    self.loading = YES;
    self.firstPageFailed = NO;
    [self showMessage:nil retry:NO];
    if (!self.items.count && !self.refreshControl.isRefreshing) [self.spinner startAnimating];
    __weak TBGridViewController *weakSelf = self;
    self.task = self.loader(nil, ^(NSArray *items, NSString *continuation, NSError *error) {
        TBGridViewController *s = weakSelf;
        if (!s) return;
        s.task = nil;
        [s.spinner stopAnimating];
        [s endRefresh];
        s.loading = NO;
        if (error) {
            s.firstPageFailed = YES;
            if (!s.items.count) [s showMessage:error.localizedDescription retry:YES];
            else [TBUtils alertWithTitle:L(@"Could not refresh") message:error.localizedDescription];
            return;
        }
        s.loadedAt = [NSDate date];
        [s.sections removeAllObjects];
        s.nextContinuation = continuation;
        if (s.rowsPerPage || s.pageSize) {
            s.bufferedItems = [[s uniqueItems:items ?: @[] known:nil] mutableCopy];
            [s revealBufferedPage];
        } else {
            [s plainShelf].items = [s uniqueItems:items ?: @[] known:nil];
            s.hasMore = continuation.length > 0;
            [s.collectionView reloadData];
        }
        if (!s.items.count && !s.hasMore) [s showMessage:s.emptyText retry:NO];
    });
}

- (void)beginPagedItems:(NSArray *)items continuation:(NSString *)continuation rowsPerPage:(NSUInteger)rows
{
    [self view];
    self.rowsPerPage = rows;
    self.bufferedItems = [[self uniqueItems:items ?: @[] known:nil] mutableCopy];
    self.nextContinuation = continuation;
    self.fixedList = NO;
    self.loadedAt = [NSDate date];
    self.refreshesOnAppear = NO;
    [self.sections removeAllObjects];
    [self revealBufferedPage];
}

- (void)revealBufferedPage
{
    TBShelf *shelf = [self plainShelf];
    NSUInteger pageSize = self.pageSize ?: MAX((NSUInteger)1, self.rowsPerPage * (NSUInteger)[self columnsInSection:0]);
    NSUInteger oldCount = shelf.items.count;
    // Fill the first visible page across short responses before presenting it.
    if (self.pageSize && !oldCount && self.bufferedItems.count < pageSize && self.nextContinuation.length) {
        self.hasMore = YES;
        [self.spinner startAnimating];
        [self loadMore];
        return;
    }
    [self.spinner stopAnimating];
    NSUInteger count = MIN(pageSize, self.bufferedItems.count);
    if (count) {
        NSArray *page = TBShortPage(self.bufferedItems, count);
        shelf.items = [shelf.items arrayByAddingObjectsFromArray:page];
    }
    self.hasMore = self.bufferedItems.count > 0 || self.nextContinuation.length > 0;
    if (self.pageSize && !count && self.hasMore) {
        [self loadMore];
        return;
    }
    if (oldCount && count && self.pageSize) {
        NSMutableArray *paths = [NSMutableArray arrayWithCapacity:count];
        for (NSUInteger i = 0; i < count; i++)
            [paths addObject:[NSIndexPath indexPathForItem:oldCount + i inSection:0]];
        [self.collectionView insertItemsAtIndexPaths:paths];
    } else if (!oldCount || !self.pageSize) [self.collectionView reloadData];
    else [self.layout invalidateLayout];
    [self showMessage:shelf.items.count || self.hasMore ? nil : self.emptyText retry:NO];
}

- (void)loadMore
{
    if (self.loading || !self.hasMore || self.fixedList) return;
    BOOL filling = self.pageSize && ![self plainShelf].items.count && self.bufferedItems.count < self.pageSize && self.nextContinuation.length;
    if (!filling && (self.rowsPerPage || self.pageSize) && self.bufferedItems.count) { [self revealBufferedPage]; return; }
    if (!self.loader || !self.nextContinuation.length) return;
    NSString *previousToken = self.nextContinuation;
    self.loading = YES;
    __weak TBGridViewController *weakSelf = self;
    self.task = self.loader(self.nextContinuation, ^(NSArray *items, NSString *continuation, NSError *error) {
        TBGridViewController *s = weakSelf;
        if (!s) return;
        s.loading = NO;
        s.task = nil;
        if (error) {
            if (s.pageSize) {
                s.nextContinuation = nil;
                [s revealBufferedPage];
                return;
            }
            s.hasMore = NO;   // (the end of the list is shown; a pull loads again)
            [s.collectionView reloadData];
            return;
        }
        TBShelf *shelf = [s plainShelf];
        NSArray *known = s.pageSize ? [shelf.items arrayByAddingObjectsFromArray:s.bufferedItems] : shelf.items;
        NSArray *fresh = [s uniqueItems:items known:known];
        s.nextContinuation = [continuation isEqualToString:previousToken] ? nil : continuation;
        if (s.rowsPerPage || s.pageSize) {
            [s.bufferedItems addObjectsFromArray:fresh];
            [s revealBufferedPage];
        } else {
            shelf.items = [shelf.items arrayByAddingObjectsFromArray:fresh];
            s.hasMore = s.nextContinuation.length > 0 && items.count > 0;
            [s.collectionView reloadData];
        }
    });
}

// (the API repeats items across pages now and then)
- (NSArray *)uniqueItems:(NSArray *)items known:(NSArray *)known
{
    if (self.allowsRepeatedItems) return items ?: @[];
    NSMutableSet *seen = [NSMutableSet set];
    for (id item in known) [seen addObject:[self identityOf:item]];
    NSMutableArray *fresh = [NSMutableArray array];
    for (id item in items) {
        if ([item isKindOfClass:[TBShelf class]]) continue;
        NSString *key = [self identityOf:item];
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        [fresh addObject:item];
    }
    return fresh;
}

- (NSString *)identityOf:(id)item
{
    if ([item isKindOfClass:[TBVideo class]]) return [@"v:" stringByAppendingString:[(TBVideo *)item videoId] ?: @""];
    if ([item isKindOfClass:[TBChannel class]]) return [@"c:" stringByAppendingString:[(TBChannel *)item channelId] ?: @""];
    if ([item isKindOfClass:[TBPlaylist class]]) return [@"p:" stringByAppendingString:[(TBPlaylist *)item playlistId] ?: @""];
    return [NSString stringWithFormat:@"%p", item];
}

- (void)removeLoadedItem:(id)item
{
    TBShelf *shelf = [self plainShelf];
    NSMutableArray *items = [shelf.items mutableCopy];
    [items removeObjectIdenticalTo:item];
    shelf.items = items;
    [self.collectionView reloadData];
    if (!items.count && !self.hasMore) [self showMessage:self.emptyText retry:NO];
}

- (void)replaceItems:(NSArray *)items
{
    [self.task cancel];
    self.task = nil;
    self.loading = NO;
    self.fixedList = YES;
    self.hasMore = NO;
    [self.spinner stopAnimating];
    [self endRefresh];
    [self.sections removeAllObjects];
    [self plainShelf].items = items ?: @[];
    [self.collectionView reloadData];
    [self showMessage:self.items.count ? nil : self.emptyText retry:NO];
}

- (void)replaceShelves:(NSArray *)shelves
{
    [self.task cancel];
    self.task = nil;
    self.loading = NO;
    self.fixedList = YES;
    self.hasMore = NO;
    [self.spinner stopAnimating];
    [self endRefresh];
    [self.sections setArray:shelves ?: @[]];
    [self.collectionView reloadData];
    [self showMessage:self.items.count ? nil : self.emptyText retry:NO];
}

#pragma mark - Layout metrics

- (BOOL)usesCards
{
    return self.view.bounds.size.width >= 500;
}

- (BOOL)shortsSection:(NSInteger)section
{
    if (self.style == TBGridStyleShorts) return YES;
    TBShelf *shelf = section < (NSInteger)self.sections.count ? self.sections[(NSUInteger)section] : nil;
    if (!shelf.items.count) return NO;
    for (id item in shelf.items) if (![item isKindOfClass:[TBVideo class]] || ![(TBVideo *)item isShort]) return NO;
    return YES;
}

- (NSInteger)columnsInSection:(NSInteger)section
{
    CGFloat width = self.view.bounds.size.width;
    if ([self shortsSection:section]) return MAX(3, (NSInteger)floor(width / (TBIsPad() ? 170 : 112)));
    if (![self usesCards]) return 1;
    return MAX(2, MIN(4, (NSInteger)floor(width / 300)));
}

// The width the items share: the view's, minus the notch's sides in landscape (iOS 11+)
- (CGFloat)usableWidth
{
    UIEdgeInsets safe = TBSafeAreaInsets(self.view);
    return self.view.bounds.size.width - safe.left - safe.right;
}

- (CGFloat)itemWidthInSection:(NSInteger)section
{
    NSInteger columns = [self columnsInSection:section];
    CGFloat width = [self usableWidth];
    BOOL shorts = [self shortsSection:section];
    CGFloat inset = shorts ? 8 : ([self usesCards] ? 8 : 0);
    CGFloat spacing = shorts ? 6 : ([self usesCards] ? 8 : 0);
    return floor((width - 2 * inset - (columns - 1) * spacing) / columns);
}

- (CGSize)collectionView:(PSUICollectionView *)collectionView layout:(PSUICollectionViewLayout *)layout sizeForItemAtIndexPath:(NSIndexPath *)indexPath
{
    CGFloat w = [self itemWidthInSection:indexPath.section];
    id item = [self itemAt:indexPath];
    if ([self shortsSection:indexPath.section]) return CGSizeMake(w, [TBShortCell heightForWidth:w]);
    if ([item isKindOfClass:[TBChannel class]]) return CGSizeMake([self usesCards] ? [self usableWidth] - 16 : [self usableWidth], [TBChannelCell height]);
    if ([self usesCards]) return CGSizeMake(w, [TBVideoCell cardHeightForWidth:w]);
    return CGSizeMake(w, [TBVideoCell rowHeight]);
}

- (UIEdgeInsets)collectionView:(PSUICollectionView *)collectionView layout:(PSUICollectionViewLayout *)layout insetForSectionAtIndex:(NSInteger)section
{
    UIEdgeInsets safe = TBSafeAreaInsets(self.view);
    if ([self shortsSection:section]) return UIEdgeInsetsMake(6, 8 + safe.left, 10, 8 + safe.right);
    return [self usesCards] ? UIEdgeInsetsMake(8, 8 + safe.left, 8, 8 + safe.right) : UIEdgeInsetsMake(0, safe.left, 0, safe.right);
}

- (CGFloat)collectionView:(PSUICollectionView *)collectionView layout:(PSUICollectionViewLayout *)layout minimumInteritemSpacingForSectionAtIndex:(NSInteger)section
{
    if ([self shortsSection:section]) return 6;
    return [self usesCards] ? 8 : 0;
}

- (CGFloat)collectionView:(PSUICollectionView *)collectionView layout:(PSUICollectionViewLayout *)layout minimumLineSpacingForSectionAtIndex:(NSInteger)section
{
    if ([self shortsSection:section]) return 8;
    return [self usesCards] ? 8 : 1;
}

- (CGSize)collectionView:(PSUICollectionView *)collectionView layout:(PSUICollectionViewLayout *)layout referenceSizeForFooterInSection:(NSInteger)section
{
    BOOL last = section == (NSInteger)self.sections.count - 1;
    return CGSizeMake(self.view.bounds.size.width, (last && self.hasMore) ? 44 : 4);
}

- (CGSize)collectionView:(PSUICollectionView *)collectionView layout:(PSUICollectionViewLayout *)layout referenceSizeForHeaderInSection:(NSInteger)section
{
    TBShelf *shelf = self.sections[(NSUInteger)section];
    return CGSizeMake(self.view.bounds.size.width, shelf.title.length ? [TBGridHeaderView height] : 0);
}

#pragma mark - Data source

- (id)itemAt:(NSIndexPath *)indexPath
{
    if (indexPath.section >= (NSInteger)self.sections.count) return nil;
    TBShelf *shelf = self.sections[(NSUInteger)indexPath.section];
    if (indexPath.row >= (NSInteger)shelf.items.count) return nil;
    return shelf.items[(NSUInteger)indexPath.row];
}

- (NSInteger)numberOfSectionsInCollectionView:(PSUICollectionView *)collectionView
{
    return (NSInteger)self.sections.count;
}

- (NSInteger)collectionView:(PSUICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section
{
    return (NSInteger)[self.sections[(NSUInteger)section] items].count;
}

- (PSUICollectionViewCell *)collectionView:(PSUICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath
{
    id item = [self itemAt:indexPath];
    if ([self shortsSection:indexPath.section]) {
        TBShortCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:[TBShortCell reuseIdentifier] forIndexPath:indexPath];
        [cell applyTheme];
        [cell configureWithVideo:item];
        return cell;
    }
    if ([item isKindOfClass:[TBChannel class]]) {
        TBChannelCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:[TBChannelCell reuseIdentifier] forIndexPath:indexPath];
        [cell applyTheme];
        [cell configureWithChannel:item];
        return cell;
    }
    TBVideoCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:[TBVideoCell reuseIdentifier] forIndexPath:indexPath];
    [cell applyTheme];
    if ([item isKindOfClass:[TBPlaylist class]]) [cell configureWithPlaylist:item asCard:[self usesCards]];
    else {
        cell.compactHome = self.compactHome;
        [cell configureWithVideo:item asCard:[self usesCards]];
        [self scheduleAvatarScan];
    }
    return cell;
}

- (PSUICollectionReusableView *)collectionView:(PSUICollectionView *)collectionView viewForSupplementaryElementOfKind:(NSString *)kind atIndexPath:(NSIndexPath *)indexPath
{
    if ([kind isEqualToString:PSTCollectionElementKindSectionHeader]) {
        TBGridHeaderView *header = [collectionView dequeueReusableSupplementaryViewOfKind:kind withReuseIdentifier:[TBGridHeaderView reuseIdentifier] forIndexPath:indexPath];
        TBShelf *shelf = self.sections[(NSUInteger)indexPath.section];
        [header applyTheme];
        header.titleLabel.text = shelf.title ?: @"";
        header.moreButton.hidden = !(self.onSelectShelf && (shelf.browseId.length || shelf.items.count > 6));
        header.moreButton.tag = indexPath.section;
        [header.moreButton removeTarget:self action:NULL forControlEvents:UIControlEventTouchUpInside];
        [header.moreButton addTarget:self action:@selector(moreTapped:) forControlEvents:UIControlEventTouchUpInside];
        return header;
    }
    TBGridFooterView *footer = [collectionView dequeueReusableSupplementaryViewOfKind:kind withReuseIdentifier:kFooterId forIndexPath:indexPath];
    footer.spinner.activityIndicatorViewStyle = [[TBTheme shared] spinnerStyle];
    BOOL last = indexPath.section == (NSInteger)self.sections.count - 1;
    if (last && self.hasMore) [footer.spinner startAnimating];
    else [footer.spinner stopAnimating];
    return footer;
}

- (void)moreTapped:(UIButton *)button
{
    if (button.tag < (NSInteger)self.sections.count && self.onSelectShelf) self.onSelectShelf(self.sections[(NSUInteger)button.tag]);
}

- (void)collectionView:(PSUICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath
{
    [collectionView deselectItemAtIndexPath:indexPath animated:YES];
    id item = [self itemAt:indexPath];
    if (!item) return;
    if (self.onSelectItem) { self.onSelectItem(item); return; }
    if ([item isKindOfClass:[TBVideo class]] && [(TBVideo *)item isShort] && self.shortsOpenAsFeed) {
        // the shorts of this section, starting with the tapped one
        TBShelf *shelf = self.sections[(NSUInteger)indexPath.section];
        NSMutableArray *shorts = [NSMutableArray array];
        NSUInteger start = 0;
        NSArray *feed = self.pageSize ? [shelf.items arrayByAddingObjectsFromArray:self.bufferedItems] : shelf.items;
        for (id other in feed) {
            if ([other isKindOfClass:[TBVideo class]] && [(TBVideo *)other isShort]) {
                if (other == item) start = shorts.count;
                [shorts addObject:other];
            }
        }
        [TBNavigator openShorts:shorts startingAt:start from:self];
        return;
    }
    [TBNavigator openItem:item from:self];
}

- (void)avatarReady:(NSNotification *)note
{
    [self scheduleAvatarScan];
}

- (void)scheduleAvatarScan
{
    if (!self.loadsChannelAvatars || !TBIsPad() || self.avatarScanScheduled || !self.isViewLoaded || !self.view.window || ![self usesCards]) return;
    if (self.collectionView.dragging || self.collectionView.decelerating) return;
    self.avatarScanScheduled = YES;
    __weak TBGridViewController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        TBGridViewController *grid = weakSelf;
        grid.avatarScanScheduled = NO;
        [grid updateVisibleAvatars];
    });
}

- (void)updateVisibleAvatars
{
    if (!self.view.window || ![self usesCards] || self.collectionView.dragging || self.collectionView.decelerating) return;
    NSArray *paths = [self.collectionView indexPathsForVisibleItems];
    for (NSIndexPath *path in paths) {
        id item = [self itemAt:path];
        if (![item isKindOfClass:[TBVideo class]]) continue;
        TBVideo *video = item;
        if (video.channelAvatarURL.length && video.channelId.length)
            [TBGridChannelImages setObject:video.channelAvatarURL forKey:video.channelId];
    }
    NSMutableDictionary *resolved = self.confirmsHistoryRemoval ? [NSMutableDictionary dictionary] : nil;
    NSMutableArray *updatedVideos = resolved ? [NSMutableArray array] : nil;
    for (NSIndexPath *path in paths) {
        id item = [self itemAt:path];
        if (![item isKindOfClass:[TBVideo class]]) continue;
        TBVideo *video = item;
        NSString *channelId = video.channelId;
        if (video.channelAvatarURL.length || ![channelId hasPrefix:@"UC"] || channelId.length != 24) continue;
        TBVideoCell *cell = (TBVideoCell *)[self.collectionView cellForItemAtIndexPath:path];
        if (![cell isKindOfClass:[TBVideoCell class]]) continue;
        id cached = [TBGridChannelImages objectForKey:channelId];
        if ([cached isKindOfClass:[NSString class]]) {
            if (resolved) {
                resolved[channelId] = cached;
                [updatedVideos addObject:video];
            } else video.channelAvatarURL = cached;
            [cell setChannelAvatar:cached];
            continue;
        }
        if ([cached isKindOfClass:[NSDate class]]) {
            if ([cached timeIntervalSinceNow] > 0) continue;
            [TBGridChannelImages removeObjectForKey:channelId];
        }
        if (TBGridAvatarRequests[channelId] || TBGridAvatarRequests.count >= 2) continue;
        TBHTTPTask *task = [TBInnertube channel:channelId params:nil completion:^(TBChannel *channel, NSArray *items, NSString *continuation, NSError *error) {
            [TBGridAvatarRequests removeObjectForKey:channelId];
            NSString *url = [channel.channelId isEqualToString:channelId] ? channel.avatarURL : nil;
            if (url.length) [TBGridChannelImages setObject:url forKey:channelId];
            else if (![TBGridChannelImages objectForKey:channelId])
                [TBGridChannelImages setObject:[NSDate dateWithTimeIntervalSinceNow:60] forKey:channelId];
            [[NSNotificationCenter defaultCenter] postNotificationName:TBGridAvatarReady object:nil];
        }];
        if (task) TBGridAvatarRequests[channelId] = task;
    }
    if (resolved.count) {
        [[TBLibrary shared] cacheHistoryAvatars:resolved];
        for (TBVideo *video in updatedVideos) video.channelAvatarURL = resolved[video.channelId];
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView
{
    if ([self.refreshControl isKindOfClass:[TBRefreshControl class]]) [self.refreshControl trackScrollView:scrollView released:NO];
    if (!self.hasMore || self.loading || self.bottomRefreshInset) return;
    CGFloat bottom = scrollView.contentOffset.y + scrollView.bounds.size.height;
    if (self.rowsPerPage || self.pageSize) {
        if ((scrollView.dragging || scrollView.decelerating) && bottom > scrollView.contentSize.height - 80) [self loadMore];
    } else if (bottom > scrollView.contentSize.height - scrollView.bounds.size.height) [self loadMore];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView
{
    [self scheduleAvatarScan];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate
{
    if (!decelerate) [self scheduleAvatarScan];
    if ([self.refreshControl isKindOfClass:[TBRefreshControl class]]) [self.refreshControl trackScrollView:scrollView released:YES];
    if (!self.refreshableShelves || self.bottomRefreshInset || self.refreshControl.isRefreshing) return;
    UIEdgeInsets inset = scrollView.contentInset;
    CGFloat bottom = MAX(-inset.top, scrollView.contentSize.height - scrollView.bounds.size.height + inset.bottom);
    if (scrollView.contentOffset.y < bottom + 60) return;
    // Do not leave a second indicator running when a first-page request is already in flight.
    if (self.loading && !self.hasMore) return;
    self.bottomRefreshInset = 44;
    self.bottomRefresh.center = CGPointMake(scrollView.bounds.size.width / 2, bottom + scrollView.bounds.size.height + 22);
    [scrollView bringSubviewToFront:self.bottomRefresh];
    [self.bottomRefresh startAnimating];
    inset.bottom += self.bottomRefreshInset;
    scrollView.contentInset = inset;
    [self reload];
}

#pragma mark - Long press

- (void)longPressed:(UILongPressGestureRecognizer *)gesture
{
    if (gesture.state != UIGestureRecognizerStateBegan || !self.onRemoveItem) return;
    NSIndexPath *ip = [self.collectionView indexPathForItemAtPoint:[gesture locationInView:self.collectionView]];
    id item = ip ? [self itemAt:ip] : nil;
    if (!item) return;
    if (self.confirmsHistoryRemoval && [item isKindOfClass:[TBVideo class]]) {
        TBVideo *video = item;
        NSString *scope = [[TBAccount shared] isSignedIn] ? L(@"On this device and in your account") : L(@"On this device");
        NSString *message = [NSString stringWithFormat:@"%@\n%@", video.title ?: @"", scope];
        [TBUtils confirmHistoryDeletion:L(@"Remove from watch history?") message:message completion:^{
            if (self.onRemoveItem) self.onRemoveItem(item);
        }];
        return;
    }
    self.pressedItem = item;
    UIActionSheet *sheet = [[RetroActionSheet alloc] initWithTitle:nil delegate:self cancelButtonTitle:L(@"Cancel") destructiveButtonTitle:L(@"Remove") otherButtonTitles:nil];
    PSUICollectionViewCell *cell = [self.collectionView cellForItemAtIndexPath:ip];
    if (TBIsPad() && cell) [sheet showFromRect:cell.bounds inView:cell animated:YES];
    else [sheet showInView:self.view];
}

- (void)actionSheet:(UIActionSheet *)actionSheet clickedButtonAtIndex:(NSInteger)buttonIndex
{
    if (buttonIndex == actionSheet.destructiveButtonIndex && self.pressedItem && self.onRemoveItem) self.onRemoveItem(self.pressedItem);
    self.pressedItem = nil;
}

@end
