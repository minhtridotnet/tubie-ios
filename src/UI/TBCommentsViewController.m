#import "TBCommentsViewController.h"
#import "TBCells.h"
#import "TBInnertube.h"
#import "TBAccount.h"
#import "TBNavigator.h"
#import "TBUtils.h"
#import "TBModern.h"
#import "TBTheme.h"
#import "TBCommon.h"

@interface TBCommentsViewController () <UIAlertViewDelegate>
@property (nonatomic, copy) NSString *token;
@property (nonatomic, copy) NSString *nextToken;
@property (nonatomic, strong) NSMutableArray *comments;
@property (nonatomic, strong) TBHTTPTask *task;
@property (nonatomic, strong) TBHTTPTask *postTask;
@property (nonatomic) BOOL loading;
@property (nonatomic) BOOL loadedOnce;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIActivityIndicatorView *footerSpinner;
@property (nonatomic, strong) NSMutableSet *expandedComments;
@property (nonatomic, strong) NSCache *rowHeights;
@property (nonatomic) CGFloat measuredWidth;
@property (nonatomic, strong) NSArray *savedComments;
@property (nonatomic, copy) NSString *savedToken;
@property (nonatomic, copy) NSString *savedNextToken;
@property (nonatomic) CGPoint savedOffset;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL inlineVisible;
@property (nonatomic, strong) UIImageView *replySnapshot;
@property (nonatomic, strong) UIView *inlineNavigationView;
@property (nonatomic, strong) UILabel *inlineTitle;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UIButton *composeButton;
@end

@implementation TBCommentsViewController

- (instancetype)initWithToken:(NSString *)token title:(NSString *)title
{
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _token = [token copy];
        _comments = [NSMutableArray array];
        _expandedComments = [NSMutableSet set];
        _rowHeights = [[NSCache alloc] init];
        _rowHeights.countLimit = 256;
        self.title = title ?: L(@"Comments");
    }
    return self;
}

- (void)dealloc
{
    [_task cancel];
    [_postTask cancel];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// The account can write here: a top-level comment when this is a video's comments, a reply on a replies screen
- (BOOL)canPost
{
    return [[TBAccount shared] isSignedIn] && (self.videoId.length || self.replyParentId.length);
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    if (self.parentComment) [self.comments addObject:self.parentComment];

    if ([self canPost] && !self.inlinePanel) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:(self.replyParentId.length ? L(@"Reply") : L(@"Add")) style:UIBarButtonItemStyleBordered target:self action:@selector(composeTapped)];
    }
    self.messageLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.messageLabel.backgroundColor = [UIColor clearColor];
    self.messageLabel.numberOfLines = 0;
    self.messageLabel.textAlignment = UITextAlignmentCenter;
    self.messageLabel.font = [UIFont systemFontOfSize:15];
    self.messageLabel.hidden = YES;
    [self.tableView addSubview:self.messageLabel];
    self.spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    self.spinner.hidesWhenStopped = YES;
    [self.tableView addSubview:self.spinner];
    self.footerSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleGray];
    self.footerSpinner.frame = CGRectMake(0, 0, 44, 44);
    self.footerSpinner.hidesWhenStopped = YES;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    [self.tableView.tableFooterView addSubview:self.footerSpinner];
    if (self.inlinePanel) {
        UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 40)];
        self.inlineNavigationView = header;
        self.backButton = [UIButton buttonWithType:UIButtonTypeCustom];
        self.backButton.frame = CGRectMake(8, 0, 100, 40);
        self.backButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        self.backButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [self.backButton addTarget:self action:@selector(backToComments) forControlEvents:UIControlEventTouchUpInside];
        [header addSubview:self.backButton];
        self.inlineTitle = [[UILabel alloc] initWithFrame:CGRectMake(108, 0, 104, 40)];
        self.inlineTitle.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        self.inlineTitle.font = [UIFont boldSystemFontOfSize:14];
        self.inlineTitle.textAlignment = UITextAlignmentCenter;
        self.inlineTitle.backgroundColor = [UIColor clearColor];
        [header addSubview:self.inlineTitle];
        self.composeButton = [UIButton buttonWithType:UIButtonTypeCustom];
        self.composeButton.frame = CGRectMake(224, 0, 88, 40);
        self.composeButton.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        self.composeButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        [self.composeButton addTarget:self action:@selector(composeTapped) forControlEvents:UIControlEventTouchUpInside];
        [header addSubview:self.composeButton];
        [self updateInlineHeader];
    }
    [self applyTheme];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(applyTheme) name:TBThemeDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(commentSettingsChanged) name:TBSettingsDidChangeNotification object:nil];
}

- (void)updateInlineHeader
{
    if (!self.inlinePanel) return;
    self.inlineNavigationView.backgroundColor = [[TBTheme shared] cardColor];
    self.inlineTitle.textColor = [[TBTheme shared] primaryTextColor];
    self.inlineTitle.text = self.parentComment ? L(@"Replies") : L(@"Comments");
    [self.backButton setTitle:L(@"Back") forState:UIControlStateNormal];
    self.composeButton.hidden = ![self canPost];
    [self.backButton setTitleColor:[[TBTheme shared] linkColor] forState:UIControlStateNormal];
    [self.composeButton setTitleColor:[[TBTheme shared] linkColor] forState:UIControlStateNormal];
    [self.composeButton setTitle:self.parentComment ? L(@"Reply") : L(@"Add") forState:UIControlStateNormal];
}

- (void)showInlinePanel
{
    self.inlineVisible = YES;
    [self view];
    [self updateInlineHeader];
    if (!self.loadedOnce && !self.loading) [self load];
    for (TBCommentCell *cell in self.tableView.visibleCells) if ([cell isKindOfClass:[TBCommentCell class]]) [cell setMediaPreviewVisible:YES];
}

- (void)resetReplyTransition
{
    if (!self.replySnapshot) return;
    [self.replySnapshot.layer removeAllAnimations];
    [self.tableView.layer removeAllAnimations];
    [self.inlineNavigationView.layer removeAllAnimations];
    self.tableView.transform = self.inlineNavigationView.transform = CGAffineTransformIdentity;
    [self.replySnapshot removeFromSuperview];
    self.replySnapshot = nil;
    self.tableView.superview.userInteractionEnabled = YES;
}

- (void)hideInlinePanel
{
    [self resetReplyTransition];
    self.inlineVisible = NO;
    for (TBCommentCell *cell in self.tableView.visibleCells) if ([cell isKindOfClass:[TBCommentCell class]]) [cell setMediaPreviewVisible:NO];
}

- (void)setCreator:(TBChannel *)creator
{
    _creator = creator;
    if (!self.isViewLoaded || (self.inlinePanel && !self.inlineVisible)) return;
    for (NSIndexPath *path in self.tableView.indexPathsForVisibleRows) {
        if ((NSUInteger)path.row >= self.comments.count) continue;
        TBComment *comment = self.comments[(NSUInteger)path.row];
        if (comment.isHearted) {
            TBCommentCell *cell = (TBCommentCell *)[self.tableView cellForRowAtIndexPath:path];
            [cell showCreatorHeart:creator];
        }
    }
}

- (void)transitionRepliesOpening:(BOOL)opening change:(dispatch_block_t)change
{
    UIView *panel = self.tableView.superview;
    if (!panel.window || !self.inlineVisible) { change(); return; }
    CGSize size = panel.bounds.size;
    CGFloat scale = [TBUtils physicalMemoryMB] < 900 ? 1 : [TBUtils screenScale];
    UIGraphicsBeginImageContextWithOptions(size, YES, scale);
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (context) [panel.layer renderInContext:context];
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (!image) { change(); return; }
    UIImageView *snapshot = [[UIImageView alloc] initWithImage:image];
    snapshot.frame = panel.bounds;
    [panel addSubview:snapshot];
    panel.userInteractionEnabled = NO;
    change();
    [self.tableView layoutIfNeeded];
    self.replySnapshot = snapshot;
    CGFloat direction = opening ? 1 : -1;
    self.tableView.transform = self.inlineNavigationView.transform = CGAffineTransformMakeTranslation(direction * size.width, 0);
    [UIView animateWithDuration:0.24 animations:^{
        self.tableView.transform = self.inlineNavigationView.transform = CGAffineTransformIdentity;
        snapshot.transform = CGAffineTransformMakeTranslation(-direction * size.width, 0);
    } completion:^(BOOL finished) {
        if (self.replySnapshot == snapshot) [self resetReplyTransition];
    }];
}

- (void)backToComments
{
    if (!self.parentComment) { if (self.closeInlinePanel) self.closeInlinePanel(); return; }
    [self transitionRepliesOpening:NO change:^{ [self restoreComments]; }];
}

- (void)restoreComments
{
    self.generation++;
    [self.task cancel]; self.task = nil;
    [self.postTask cancel]; self.postTask = nil;
    self.loading = NO;
    self.loadedOnce = YES;
    [self.spinner stopAnimating];
    [self.footerSpinner stopAnimating];
    self.token = self.savedToken;
    self.nextToken = self.savedNextToken;
    [self.comments setArray:self.savedComments ?: @[]];
    self.savedComments = nil;
    self.parentComment = nil;
    self.replyParentId = nil;
    self.messageLabel.hidden = YES;
    [self updateInlineHeader];
    [self.tableView reloadData];
    [self.tableView setContentOffset:self.savedOffset animated:NO];
}

- (void)openInlineReplies:(TBComment *)comment
{
    [self transitionRepliesOpening:YES change:^{ [self loadInlineReplies:comment]; }];
}

- (void)loadInlineReplies:(TBComment *)comment
{
    self.generation++;
    [self.task cancel]; self.task = nil;
    [self.postTask cancel]; self.postTask = nil;
    self.loading = NO;
    self.loadedOnce = NO;
    self.savedComments = [self.comments copy];
    self.savedToken = self.token;
    self.savedNextToken = self.nextToken;
    self.savedOffset = self.tableView.contentOffset;
    self.parentComment = comment;
    self.replyParentId = comment.commentId;
    self.token = comment.repliesToken;
    self.nextToken = nil;
    self.messageLabel.hidden = YES;
    [self.comments setArray:@[comment]];
    [self updateInlineHeader];
    [self.tableView reloadData];
    [self.tableView setContentOffset:CGPointZero animated:NO];
    [self load];
}

- (void)commentSettingsChanged { [self.tableView reloadData]; }

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (self.inlinePanel) {
        if (self.inlineVisible) [self showInlinePanel];
        return;
    }
    [[TBTheme shared] applyToNavigationBar:self.navigationController.navigationBar];
    if (!self.loadedOnce && !self.loading) [self load];
    for (TBCommentCell *cell in self.tableView.visibleCells) if ([cell isKindOfClass:[TBCommentCell class]]) [cell setMediaPreviewVisible:YES];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    for (TBCommentCell *cell in self.tableView.visibleCells) if ([cell isKindOfClass:[TBCommentCell class]]) [cell setMediaPreviewVisible:NO];
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    CGRect b = self.tableView.bounds;
    self.messageLabel.frame = CGRectMake(30, 60, b.size.width - 60, 80);
    self.spinner.center = CGPointMake(b.size.width / 2, 70);
    self.footerSpinner.center = CGPointMake(b.size.width / 2, 22);
}

- (void)applyTheme
{
    TBTheme *t = [TBTheme shared];
    [t applyToTableView:self.tableView];
    self.tableView.backgroundColor = [t cardColor];
    self.messageLabel.textColor = [t secondaryTextColor];
    self.spinner.activityIndicatorViewStyle = [t spinnerStyle];
    self.footerSpinner.activityIndicatorViewStyle = [t spinnerStyle];
    [self updateInlineHeader];
    [self.tableView reloadData];
}

- (void)load
{
    if (!self.token.length) { self.messageLabel.text = L(@"Comments are turned off for this video."); self.messageLabel.hidden = NO; return; }
    self.loading = YES;
    if (self.parentComment) [self.footerSpinner startAnimating];
    else [self.spinner startAnimating];
    NSUInteger generation = self.generation;
    __weak TBCommentsViewController *weakSelf = self;
    self.task = [TBInnertube comments:self.token completion:^(NSArray *comments, NSString *continuation, NSString *countText, NSError *error) {
        TBCommentsViewController *s = weakSelf;
        if (!s || s.generation != generation) return;
        s.loading = NO;
        s.loadedOnce = YES;
        s.task = nil;
        [s.spinner stopAnimating];
        [s.footerSpinner stopAnimating];
        if (error) {
            if (s.parentComment) {
                [TBUtils alertWithTitle:L(@"Replies") message:error.localizedDescription];
                [s.tableView reloadData];
            } else {
                s.messageLabel.text = error.localizedDescription;
                s.messageLabel.hidden = NO;
            }
            return;
        }
        [s.comments removeAllObjects];
        if (s.parentComment) [s.comments addObject:s.parentComment];
        for (TBComment *comment in comments) {
            if (s.parentComment && [comment.commentId isEqualToString:s.parentComment.commentId]) continue;
            [s.comments addObject:comment];
        }
        if (!s.parentComment && s.onCount) s.onCount(countText.length ? countText : (!comments.count && !continuation.length ? @"0" : nil));
        s.nextToken = continuation;
        if (!s.parentComment && countText.length) s.title = [NSString stringWithFormat:@"%@ (%@)", L(@"Comments"), countText];
        [s.tableView reloadData];
        if (!s.comments.count) { s.messageLabel.text = L(@"No comments yet."); s.messageLabel.hidden = NO; }
    }];
}

- (void)loadMore
{
    if (self.loading || !self.nextToken.length) return;
    self.loading = YES;
    [self.footerSpinner startAnimating];
    NSUInteger generation = self.generation;
    __weak TBCommentsViewController *weakSelf = self;
    self.task = [TBInnertube comments:self.nextToken completion:^(NSArray *comments, NSString *continuation, NSString *countText, NSError *error) {
        TBCommentsViewController *s = weakSelf;
        if (!s || s.generation != generation) return;
        s.loading = NO;
        s.task = nil;
        [s.footerSpinner stopAnimating];
        if (error) { s.nextToken = nil; return; }
        NSMutableSet *known = [NSMutableSet set];
        for (id c in s.comments) [known addObject:[c valueForKey:@"commentId"] ?: @""];
        NSMutableArray *paths = [NSMutableArray array];
        for (TBComment *comment in comments) {
            if (comment.commentId.length && [known containsObject:comment.commentId]) continue;
            if (comment.commentId.length) [known addObject:comment.commentId];
            [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)s.comments.count inSection:0]];
            [s.comments addObject:comment];
        }
        s.nextToken = paths.count ? continuation : nil;
        if (paths.count) [s.tableView insertRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationNone];
    }];
}

#pragma mark - Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return (NSInteger)self.comments.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath
{
    // (on iOS 11+ the table keeps the cells' content clear of the notch, which narrows the text)
    UIEdgeInsets safe = TBSafeAreaInsets(tableView);
    TBComment *comment = self.comments[(NSUInteger)indexPath.row];
    BOOL expanded = comment == self.parentComment || [self.expandedComments containsObject:comment.commentId.length ? (id)comment.commentId : comment];
    CGFloat width = floor(tableView.bounds.size.width - safe.left - safe.right);
    if (width != self.measuredWidth) {
        [self.rowHeights removeAllObjects];
        self.measuredWidth = width;
    }
    NSArray *key = @[comment, @(expanded)];
    NSNumber *cached = [self.rowHeights objectForKey:key];
    if (cached) return cached.doubleValue;
    CGFloat height = [TBCommentCell heightForComment:comment width:width expanded:expanded];
    [self.rowHeights setObject:@(height) forKey:key];
    return height;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    TBCommentCell *cell = [tableView dequeueReusableCellWithIdentifier:[TBCommentCell reuseIdentifier]];
    if (!cell) cell = [[TBCommentCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:[TBCommentCell reuseIdentifier]];
    TBComment *comment = self.comments[(NSUInteger)indexPath.row];
    BOOL expanded = comment == self.parentComment || [self.expandedComments containsObject:comment.commentId.length ? (id)comment.commentId : comment];
    [cell configureWithComment:comment expanded:expanded];
    if (comment.isHearted) [cell showCreatorHeart:self.creator];
    if (comment == self.parentComment) [[TBTheme shared] setDisclosureIndicatorForCell:cell enabled:NO];
    __weak TBCommentsViewController *weakSelf = self;
    cell.onLink = ^(NSString *url, UIView *anchor) {
        TBCommentsViewController *s = weakSelf;
        [TBNavigator openLink:[NSURL URLWithString:url] from:s.inlinePanel ? s.parentViewController : s anchor:anchor];
    };
    cell.onReadMore = ^{
        TBCommentsViewController *s = weakSelf;
        [s.expandedComments addObject:comment.commentId.length ? (id)comment.commentId : comment];
        NSUInteger row = [s.comments indexOfObjectIdenticalTo:comment];
        if (row != NSNotFound) [s.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row inSection:0]] withRowAnimation:UITableViewRowAnimationNone];
    };
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    TBComment *comment = self.comments[(NSUInteger)indexPath.row];
    if (comment != self.parentComment && comment.repliesToken.length) {
        if (self.inlinePanel) { [self openInlineReplies:comment]; return; }
        TBCommentsViewController *replies = [[TBCommentsViewController alloc] initWithToken:comment.repliesToken title:L(@"Replies")];
        replies.parentComment = comment;
        replies.replyParentId = comment.commentId;   // (a signed-in account can reply here)
        [self.navigationController pushViewController:replies animated:YES];
    } else if (comment.authorChannelId.length) {
        [TBNavigator openChannelId:comment.authorChannelId from:self.inlinePanel ? self.parentViewController : self];
    }
}

#pragma mark - Posting

- (void)composeTapped
{
    UIAlertView *alert = [[RetroAlertView alloc] initWithTitle:(self.replyParentId.length ? L(@"Reply") : L(@"Add a comment"))
                                                   message:nil delegate:self cancelButtonTitle:L(@"Cancel") otherButtonTitles:L(@"Post"), nil];
    alert.alertViewStyle = UIAlertViewStylePlainTextInput;
    alert.tag = 90;
    [alert show];
}

- (void)alertView:(UIAlertView *)alertView clickedButtonAtIndex:(NSInteger)buttonIndex
{
    if (alertView.tag != 90 || buttonIndex == alertView.cancelButtonIndex) return;
    NSString *text = [[alertView textFieldAtIndex:0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) return;
    NSUInteger generation = self.generation;
    __weak TBCommentsViewController *weakSelf = self;
    void (^done)(TBComment *, NSError *) = ^(TBComment *comment, NSError *error) {
        TBCommentsViewController *s = weakSelf;
        if (!s || s.generation != generation) return;
        s.postTask = nil;
        if (error || !comment) { [TBUtils alertWithTitle:L(@"Comment") message:error.localizedDescription ?: L(@"The comment could not be posted.")]; return; }
        [s.comments insertObject:comment atIndex:s.parentComment ? 1 : 0];
        s.messageLabel.hidden = YES;
        [s.tableView reloadData];
        [s.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0] atScrollPosition:UITableViewScrollPositionTop animated:YES];
    };
    [self.postTask cancel];
    if (self.replyParentId.length) self.postTask = [[TBAccount shared] replyWithText:text toComment:self.replyParentId completion:done];
    else self.postTask = [[TBAccount shared] postComment:text onVideo:self.videoId completion:done];
}

- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ([cell isKindOfClass:[TBCommentCell class]]) [(TBCommentCell *)cell setMediaPreviewVisible:!self.inlinePanel || self.inlineVisible];
    if ((!self.inlinePanel || self.inlineVisible) && self.nextToken.length && !self.loading && indexPath.row >= (NSInteger)self.comments.count - 5) [self loadMore];
}

- (void)tableView:(UITableView *)tableView didEndDisplayingCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if ([cell isKindOfClass:[TBCommentCell class]]) [(TBCommentCell *)cell setMediaPreviewVisible:NO];
}

@end
