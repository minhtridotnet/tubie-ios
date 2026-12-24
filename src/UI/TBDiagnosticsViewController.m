#import "TBDiagnosticsViewController.h"
#import "TBPlaybackLog.h"
#import "TBTheme.h"
#import "TBUtils.h"
#import "TBCommon.h"

@interface TBDiagnosticsViewController () <UISearchBarDelegate, UIActionSheetDelegate, UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *rows;
@property (nonatomic, strong) UIDocumentInteractionController *document;
@property (nonatomic, copy) NSString *snapshot;
@property (nonatomic, strong) UITextView *deviceDetails;
@end

@implementation TBDiagnosticsViewController

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"Diagnostics");
    self.view.backgroundColor = [[TBTheme shared] cardColor];
    self.searchBar = [[UISearchBar alloc] initWithFrame:CGRectZero];
    self.searchBar.delegate = self;
    self.searchBar.placeholder = L(@"Search playback logs");
    [[TBTheme shared] applyToSearchBar:self.searchBar];
    [self.view addSubview:self.searchBar];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 66;
    self.deviceDetails = [[UITextView alloc] initWithFrame:CGRectZero];
    self.deviceDetails.editable = NO;
    self.deviceDetails.scrollEnabled = NO;
    self.deviceDetails.font = [UIFont fontWithName:@"Courier" size:12];
    self.deviceDetails.backgroundColor = [[TBTheme shared] cardColor];
    self.deviceDetails.textColor = [[TBTheme shared] primaryTextColor];
    self.deviceDetails.text = [NSString stringWithFormat:@"%@\n%@: %@", [self deviceSummary], L(@"Log file"), TBPlaybackLogPath()];
    self.tableView.tableHeaderView = self.deviceDetails;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [[TBTheme shared] applyToTableView:self.tableView];
    [self.view addSubview:self.tableView];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(actions)];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self refresh];
}

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    CGRect b = self.view.bounds;
    self.searchBar.frame = CGRectMake(0, 0, b.size.width, 44);
    self.tableView.frame = CGRectMake(0, 44, b.size.width, MAX(0, b.size.height - 44));
    CGFloat width = b.size.width;
    CGFloat height = ceil([self.deviceDetails.text sizeWithFont:self.deviceDetails.font
        constrainedToSize:CGSizeMake(MAX(1, width - 24), CGFLOAT_MAX)].height) + 24;
    CGRect frame = CGRectMake(0, 0, width, height);
    if (!CGRectEqualToRect(self.deviceDetails.frame, frame)) {
        self.deviceDetails.frame = frame;
        self.tableView.tableHeaderView = self.deviceDetails;
    }
}

- (NSString *)deviceSummary
{
    return [NSString stringWithFormat:@"Tubie %@ • %@ • iOS %@\n%lu MB RAM • %.2f×",
        [TBUtils appVersion], [TBUtils deviceModel], [UIDevice currentDevice].systemVersion,
        (unsigned long)[TBUtils physicalMemoryMB], [TBUtils screenScale]];
}

- (void)refresh
{
    self.snapshot = TBPlaybackLogSnapshot();
    [self filter];
}

- (void)filter
{
    NSString *query = self.searchBar.text;
    NSMutableArray *matches = [NSMutableArray array];
    for (NSString *line in [[self.snapshot componentsSeparatedByString:@"\n"] reverseObjectEnumerator]) {
        if (line.length && (!query.length || [line rangeOfString:query options:NSCaseInsensitiveSearch].location != NSNotFound)) [matches addObject:line];
    }
    self.rows = matches;
    [self.tableView reloadData];
    [self.tableView setContentOffset:CGPointZero animated:NO];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return MAX(1, self.rows.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"LogLine"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"LogLine"];
    [[TBTheme shared] styleCell:cell];
    cell.textLabel.font = [UIFont fontWithName:@"Courier" size:12];
    cell.textLabel.numberOfLines = 3;
    cell.textLabel.text = self.rows.count ? self.rows[(NSUInteger)indexPath.row] : (self.searchBar.text.length ? L(@"No matching logs.") : L(@"No playback logs yet."));
    cell.selectionStyle = self.rows.count ? UITableViewCellSelectionStyleBlue : UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath
{
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!self.rows.count) return;
    [self.searchBar resignFirstResponder];
    UIViewController *details = [[UIViewController alloc] init];
    details.title = L(@"Playback logs");
    UITextView *text = [[UITextView alloc] initWithFrame:CGRectZero];
    text.editable = NO;
    text.font = [UIFont fontWithName:@"Courier" size:14];
    text.textColor = [[TBTheme shared] primaryTextColor];
    text.backgroundColor = [[TBTheme shared] cardColor];
    text.text = self.rows[(NSUInteger)indexPath.row];
    details.view = text;
    [self.navigationController pushViewController:details animated:YES];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { [self filter]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }

- (void)actions
{
    [self.searchBar resignFirstResponder];
    UIActionSheet *sheet = [[RetroActionSheet alloc] initWithTitle:L(@"Playback logs") delegate:self cancelButtonTitle:L(@"Cancel") destructiveButtonTitle:L(@"Clear logs") otherButtonTitles:L(@"Refresh"), L(@"Copy logs"), L(@"Export logs"), nil];
    if (TBIsPad()) [sheet showFromBarButtonItem:self.navigationItem.rightBarButtonItem animated:YES];
    else [sheet showInView:self.view];
}

- (void)actionSheet:(UIActionSheet *)sheet clickedButtonAtIndex:(NSInteger)index
{
    if (index == sheet.cancelButtonIndex || index < 0) return;
    if (index == sheet.destructiveButtonIndex) { TBPlaybackLogClear(); [self refresh]; return; }
    if (index == 1) { [self refresh]; return; }
    NSString *logs = [NSString stringWithFormat:@"%@\n\n%@", [self deviceSummary], TBPlaybackLogSnapshot()];
    if (index == 2) {
        [UIPasteboard generalPasteboard].string = logs;
        [TBUtils alertWithTitle:L(@"Diagnostics") message:L(@"Logs copied to the clipboard.")];
    } else if (index == 3) {
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"Tubie-playback.log"];
        if (![logs writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
            [TBUtils alertWithTitle:L(@"Diagnostics") message:L(@"Could not export logs.")];
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            self.document = [UIDocumentInteractionController interactionControllerWithURL:[NSURL fileURLWithPath:path]];
            self.document.UTI = @"public.plain-text";
            if (![self.document presentOptionsMenuFromBarButtonItem:self.navigationItem.rightBarButtonItem animated:YES]) {
                [UIPasteboard generalPasteboard].string = logs;
                [TBUtils alertWithTitle:L(@"Diagnostics") message:L(@"Logs copied to the clipboard.")];
            }
        });
    }
}
@end

@implementation TBLicensesViewController
- (void)loadView
{
    UIWebView *web = [[UIWebView alloc] initWithFrame:CGRectZero];
    web.scalesPageToFit = YES;
    self.view = web;
    self.title = L(@"Open Source Licenses");
    NSString *path = [[NSBundle mainBundle] pathForResource:@"licenses" ofType:@"html" inDirectory:@"licenses"];
    if (path.length) [web loadRequest:[NSURLRequest requestWithURL:[NSURL fileURLWithPath:path]]];
    else [web loadHTMLString:@"<html><body>License information is unavailable.</body></html>" baseURL:nil];
}
@end
