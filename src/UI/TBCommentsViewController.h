#import <UIKit/UIKit.h>
@class TBComment, TBChannel;

// The comments of a video (or the replies to one comment): a paged table, a tap on a comment with replies opens them
@interface TBCommentsViewController : UITableViewController
- (instancetype)initWithToken:(NSString *)token title:(NSString *)title;
// The video the comments belong to (lets a signed-in account post a top-level comment)
@property (nonatomic, copy) NSString *videoId;
@property (nonatomic, strong) TBChannel *creator;
// Set on a replies screen: the parent comment's id (lets a signed-in account post a reply)
@property (nonatomic, copy) NSString *replyParentId;
@property (nonatomic, strong) TBComment *parentComment;
@property (nonatomic, copy) void (^onCount)(NSString *count);
@property (nonatomic) BOOL inlinePanel;
@property (nonatomic, readonly) UIView *inlineNavigationView;
@property (nonatomic, copy) dispatch_block_t closeInlinePanel;
- (void)showInlinePanel;
- (void)hideInlinePanel;
- (void)resetReplyTransition;
@end
