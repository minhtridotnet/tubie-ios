#import "TBCells.h"
#import "TBLinkLabel.h"
#import "TBImageLoader.h"
#import "TBTheme.h"
#import "TBUtils.h"
#import "TBModern.h"
#import "TBCommon.h"
#import "TBSettings.h"
#import <QuartzCore/QuartzCore.h>

static NSInteger TBCompactThumbnailWidth(void)
{
    return [TBSettings thumbnailQuality] == 0 ? 120 : 320;
}

static const CGFloat kCardPad = 8;
static const CGFloat kCardTextHeight = 64;
static const CGFloat kRowHeight = 92;
static const CGFloat kRowThumbWidth = 136;

#pragma mark - Pill

@interface TBPillLabel ()
@property (nonatomic, strong) UIImageView *background;
@property (nonatomic, strong) UILabel *label;
@end

@implementation TBPillLabel

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _background = [[UIImageView alloc] initWithFrame:self.bounds];
        _background.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_background];
        _label = [[UILabel alloc] initWithFrame:self.bounds];
        _label.backgroundColor = [UIColor clearColor];
        _label.textColor = [UIColor whiteColor];
        _label.font = [UIFont boldSystemFontOfSize:11];
        _label.textAlignment = UITextAlignmentCenter;
        _label.shadowColor = [UIColor colorWithWhite:0 alpha:0.5];
        _label.shadowOffset = CGSizeMake(0, -1);
        [self addSubview:_label];
        self.userInteractionEnabled = NO;
    }
    return self;
}

- (void)setText:(NSString *)text image:(UIImage *)image
{
    self.label.text = text;
    self.background.image = image;
    CGSize size = [text sizeWithFont:self.label.font];
    CGRect f = self.frame;
    f.size = CGSizeMake(ceil(size.width) + 12, 18);
    self.frame = f;
    self.label.frame = self.bounds;
    self.hidden = text.length == 0;
}

@end

#pragma mark - Video cell

@interface TBVideoCell ()
@property (nonatomic, strong) UIImageView *cardBackground;
@property (nonatomic, strong) TBImageView *thumbnail;
@property (nonatomic, strong) TBImageView *avatar;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) TBPillLabel *lengthPill;
@property (nonatomic, strong) TBPillLabel *livePill;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressBar;
@property (nonatomic, strong) UIImageView *stackImage;      // the "list" sign of playlists
@property (nonatomic) BOOL card;
@property (nonatomic) BOOL showsAvatar;
@property (nonatomic) double progress;
@end

@implementation TBVideoCell

+ (NSString *)reuseIdentifier { return @"video"; }
+ (CGFloat)rowHeight { return kRowHeight; }

+ (CGFloat)cardHeightForWidth:(CGFloat)width
{
    return floor((width - 2 * kCardPad) * 9.0 / 16.0) + kCardTextHeight + kCardPad * 2;
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _cardBackground = [[UIImageView alloc] initWithFrame:self.bounds];
        [self.contentView addSubview:_cardBackground];
        _thumbnail = [[TBImageView alloc] initWithFrame:CGRectZero];
        _thumbnail.contentMode = UIViewContentModeScaleAspectFill;
        _thumbnail.clipsToBounds = YES;
        _thumbnail.maxPixels = 640;
        [self.contentView addSubview:_thumbnail];
        _avatar = [[TBImageView alloc] initWithFrame:CGRectZero];
        _avatar.contentMode = UIViewContentModeScaleAspectFill;
        _avatar.clipsToBounds = YES;
        _avatar.maxPixels = TBChannelArtworkWidth(88);
        _avatar.channelArtwork = YES;
        [self.contentView addSubview:_avatar];
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.backgroundColor = [UIColor clearColor];
        _titleLabel.numberOfLines = 2;
        _titleLabel.lineBreakMode = UILineBreakModeTailTruncation;
        [self.contentView addSubview:_titleLabel];
        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.backgroundColor = [UIColor clearColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.lineBreakMode = UILineBreakModeTailTruncation;
        [self.contentView addSubview:_metaLabel];
        _lengthPill = [[TBPillLabel alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:_lengthPill];
        _livePill = [[TBPillLabel alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:_livePill];
        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.backgroundColor = [UIColor colorWithWhite:1 alpha:0.35];
        _progressTrack.hidden = YES;
        [self.contentView addSubview:_progressTrack];
        _progressBar = [[UIView alloc] initWithFrame:CGRectZero];
        [_progressTrack addSubview:_progressBar];
        _stackImage = [[UIImageView alloc] initWithFrame:CGRectZero];
        _stackImage.hidden = YES;
        [self.contentView addSubview:_stackImage];
        [self applyTheme];
    }
    return self;
}

- (void)applyTheme
{
    TBTheme *t = [TBTheme shared];
    self.cardBackground.image = [t cardBackgroundImage];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:TBIsPad() ? 14 : 13];
    self.titleLabel.textColor = [t primaryTextColor];
    self.metaLabel.font = [UIFont systemFontOfSize:TBIsPad() ? 12 : 11];
    self.metaLabel.textColor = [t secondaryTextColor];
    self.thumbnail.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1];
    self.progressBar.backgroundColor = [t liveColor];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    TBTheme *t = [TBTheme shared];
    self.cardBackground.image = highlighted ? [t cardBackgroundImageHighlighted] : [t cardBackgroundImage];
}

- (void)setChannelAvatar:(NSString *)url
{
    if (self.showsAvatar) [self.avatar setImageURL:url placeholder:[[TBTheme shared] avatarPlaceholderWithSize:28]];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    [self.thumbnail setImageURL:nil placeholder:nil];
    [self.avatar setImageURL:nil placeholder:nil];
}

- (void)configureWithVideo:(TBVideo *)video asCard:(BOOL)card
{
    TBTheme *t = [TBTheme shared];
    self.card = card;
    self.titleLabel.text = video.title.length ? video.title : L(@"Untitled");
    self.metaLabel.text = [video metaText];
    self.showsAvatar = card && (TBIsPad() || video.channelAvatarURL.length > 0);
    self.avatar.hidden = !self.showsAvatar;
    if (self.showsAvatar) [self setChannelAvatar:video.channelAvatarURL];
    NSInteger width = card ? ([TBUtils screenScale] > 1.5 ? 640 : 480) : (self.compactHome ? TBCompactThumbnailWidth() : 320);
    self.thumbnail.maxPixels = card ? 640 : width;
    NSString *thumb = [video thumbnailURLForWidth:width];
    if (!video.videoId.length) thumb = video.thumbnailURL;
    [self.thumbnail setImageURL:thumb placeholder:[t thumbnailPlaceholder]];
    // (a short among ordinary videos says so where the length would be)
    [self.lengthPill setText:video.isLive ? nil : (video.lengthText.length ? video.lengthText : (video.isShort ? L(@"Shorts") : nil)) image:[t darkPillImage]];
    [self.livePill setText:video.isLive ? L(@"LIVE") : (video.isUpcoming ? L(@"UPCOMING") : nil) image:video.isLive ? [t pillImageWithColor:[t liveColor]] : [t darkPillImage]];
    self.progress = (video.position > 5 && video.lengthSeconds > 0) ? MIN(1.0, video.position / video.lengthSeconds) : 0;
    self.progressTrack.hidden = self.progress <= 0;
    self.stackImage.hidden = YES;
    [self setNeedsLayout];
}

- (void)configureWithPlaylist:(TBPlaylist *)playlist asCard:(BOOL)card
{
    TBTheme *t = [TBTheme shared];
    self.card = card;
    self.titleLabel.text = playlist.title.length ? playlist.title : (playlist.isMix ? L(@"Mix") : L(@"Playlist"));
    NSMutableArray *parts = [NSMutableArray array];
    if (playlist.ownerName.length) [parts addObject:playlist.ownerName];
    [parts addObject:(playlist.isMix ? L(@"Mix") : L(@"Playlist"))];
    self.metaLabel.text = [parts componentsJoinedByString:@" · "];
    self.showsAvatar = NO;
    self.avatar.hidden = YES;
    [self.thumbnail setImageURL:playlist.thumbnailURL placeholder:[t thumbnailPlaceholder]];
    [self.lengthPill setText:playlist.videoCountText.length ? playlist.videoCountText : (playlist.isMix ? L(@"Mix") : L(@"Playlist")) image:[t darkPillImage]];
    [self.livePill setText:nil image:nil];
    self.progress = 0;
    self.progressTrack.hidden = YES;
    self.stackImage.hidden = YES;
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.contentView.bounds;
    self.cardBackground.frame = b;
    if (self.card) {
        CGFloat w = b.size.width - 2 * kCardPad;
        CGFloat h = floor(w * 9.0 / 16.0);
        self.thumbnail.frame = CGRectMake(kCardPad, kCardPad, w, h);
        CGFloat y = kCardPad + h + 7;
        CGFloat x = kCardPad;
        if (self.showsAvatar) {
            self.avatar.frame = CGRectMake(kCardPad, y + 2, 28, 28);
            self.avatar.layer.cornerRadius = 14;
            x = kCardPad + 36;
        }
        CGFloat tw = b.size.width - x - kCardPad;
        self.titleLabel.numberOfLines = 2;
        self.titleLabel.frame = CGRectMake(x, y, tw, 34);
        self.metaLabel.numberOfLines = 1;
        self.metaLabel.frame = CGRectMake(x, y + 36, tw, 16);
    } else {
        CGFloat th = floor(kRowThumbWidth * 9.0 / 16.0);
        self.thumbnail.frame = CGRectMake(kCardPad, floor((b.size.height - th) / 2), kRowThumbWidth, th);
        CGFloat x = kCardPad + kRowThumbWidth + 10;
        CGFloat tw = b.size.width - x - kCardPad;
        self.titleLabel.numberOfLines = 2;
        self.titleLabel.frame = CGRectMake(x, 9, tw, 36);
        self.metaLabel.numberOfLines = 2;
        self.metaLabel.frame = CGRectMake(x, 47, tw, 32);
    }
    CGRect tf = self.thumbnail.frame;
    CGRect lp = self.lengthPill.frame;
    self.lengthPill.frame = CGRectMake(CGRectGetMaxX(tf) - 5 - lp.size.width, CGRectGetMaxY(tf) - 23, lp.size.width, lp.size.height);
    CGRect lv = self.livePill.frame;
    self.livePill.frame = CGRectMake(tf.origin.x + 5, tf.origin.y + 5, lv.size.width, lv.size.height);
    self.progressTrack.frame = CGRectMake(tf.origin.x, CGRectGetMaxY(tf) - 3, tf.size.width, 3);
    self.progressBar.frame = CGRectMake(0, 0, floor(tf.size.width * self.progress), 3);
}

@end

#pragma mark - Short cell

@interface TBShortCell ()
@property (nonatomic, strong) TBImageView *thumbnail;
@property (nonatomic, strong) UIImageView *shade;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *viewsLabel;
@end

@implementation TBShortCell

+ (NSString *)reuseIdentifier { return @"short"; }

+ (CGFloat)heightForWidth:(CGFloat)width
{
    return floor(width * 16.0 / 9.0);
}

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _thumbnail = [[TBImageView alloc] initWithFrame:self.bounds];
        _thumbnail.contentMode = UIViewContentModeScaleAspectFill;
        _thumbnail.clipsToBounds = YES;
        _thumbnail.maxPixels = 480;
        _thumbnail.layer.cornerRadius = 6;
        _thumbnail.backgroundColor = [UIColor colorWithWhite:0.15 alpha:1];
        [self.contentView addSubview:_thumbnail];
        _shade = [[UIImageView alloc] initWithFrame:CGRectZero];
        _shade.layer.cornerRadius = 6;
        _shade.clipsToBounds = YES;
        [self.contentView addSubview:_shade];
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.backgroundColor = [UIColor clearColor];
        _titleLabel.textColor = [UIColor whiteColor];
        _titleLabel.font = [UIFont boldSystemFontOfSize:12];
        _titleLabel.numberOfLines = 2;
        _titleLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.8];
        _titleLabel.shadowOffset = CGSizeMake(0, 1);
        [self.contentView addSubview:_titleLabel];
        _viewsLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _viewsLabel.backgroundColor = [UIColor clearColor];
        _viewsLabel.textColor = [UIColor colorWithWhite:0.9 alpha:1];
        _viewsLabel.font = [UIFont systemFontOfSize:11];
        _viewsLabel.shadowColor = [UIColor colorWithWhite:0 alpha:0.8];
        _viewsLabel.shadowOffset = CGSizeMake(0, 1);
        [self.contentView addSubview:_viewsLabel];
        [self applyTheme];
    }
    return self;
}

- (void)applyTheme
{
    self.shade.image = [[TBTheme shared] controlsGradientImageTop:NO];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    self.thumbnail.alpha = highlighted ? 0.7 : 1.0;
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    [self.thumbnail setImageURL:nil placeholder:nil];
}

- (void)configureWithVideo:(TBVideo *)video
{
    // hqdefault (16 KB) has the upright picture in its middle, between black bars that the aspect-fill crops away;
    // the upright "oar2" picture itself is ten times the size - too much for a grid of them on this hardware
    NSString *url = video.videoId.length ? [video thumbnailURLForWidth:480] : video.thumbnailURL;
    [self.thumbnail setImageURL:url fallback:video.thumbnailURL placeholder:[[TBTheme shared] thumbnailPlaceholder]];
    self.titleLabel.text = video.title ?: @"";
    self.viewsLabel.text = video.viewsText.length ? video.viewsText : (video.viewCount > 0 ?
        [NSString stringWithFormat:L(@"%@ views"), [TBUtils formatCount:(NSInteger)MIN(video.viewCount, (long long)NSIntegerMax)]] : @"");
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.contentView.bounds;
    self.thumbnail.frame = b;
    self.shade.frame = CGRectMake(0, b.size.height - 70, b.size.width, 70);
    self.titleLabel.frame = CGRectMake(6, b.size.height - 50, b.size.width - 12, 30);
    self.viewsLabel.frame = CGRectMake(6, b.size.height - 19, b.size.width - 12, 14);
}

@end

#pragma mark - Channel cell

@interface TBChannelCell ()
@property (nonatomic, strong) UIImageView *cardBackground;
@property (nonatomic, strong) TBImageView *avatar;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIImageView *chevron;
@end

@implementation TBChannelCell

+ (NSString *)reuseIdentifier { return @"channel"; }
+ (CGFloat)height { return 64; }

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _cardBackground = [[UIImageView alloc] initWithFrame:self.bounds];
        [self.contentView addSubview:_cardBackground];
        _avatar = [[TBImageView alloc] initWithFrame:CGRectZero];
        _avatar.contentMode = UIViewContentModeScaleAspectFill;
        _avatar.clipsToBounds = YES;
        _avatar.maxPixels = TBChannelArtworkWidth(88);
        _avatar.channelArtwork = YES;
        [self.contentView addSubview:_avatar];
        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.backgroundColor = [UIColor clearColor];
        _nameLabel.font = [UIFont boldSystemFontOfSize:15];
        [self.contentView addSubview:_nameLabel];
        _detailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _detailLabel.backgroundColor = [UIColor clearColor];
        _detailLabel.font = [UIFont systemFontOfSize:12];
        _detailLabel.lineBreakMode = UILineBreakModeTailTruncation;
        [self.contentView addSubview:_detailLabel];
        _chevron = [[UIImageView alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:_chevron];
        [self applyTheme];
    }
    return self;
}

- (void)applyTheme
{
    TBTheme *t = [TBTheme shared];
    self.cardBackground.image = [t cardBackgroundImage];
    self.nameLabel.textColor = [t primaryTextColor];
    self.detailLabel.textColor = [t secondaryTextColor];
    self.chevron.image = [t disclosureChevronImage];
}

- (void)setHighlighted:(BOOL)highlighted
{
    [super setHighlighted:highlighted];
    TBTheme *t = [TBTheme shared];
    self.cardBackground.image = highlighted ? [t cardBackgroundImageHighlighted] : [t cardBackgroundImage];
}

- (void)configureWithChannel:(TBChannel *)channel
{
    [self.avatar setImageURL:channel.avatarURL placeholder:[[TBTheme shared] avatarPlaceholderWithSize:44]];
    self.nameLabel.text = channel.title ?: channel.handle;
    NSMutableArray *parts = [NSMutableArray array];
    if (channel.handle.length) [parts addObject:channel.handle];
    if (channel.subscribersText.length) [parts addObject:channel.subscribersText];
    if (channel.videoCountText.length) [parts addObject:channel.videoCountText];
    self.detailLabel.text = [parts componentsJoinedByString:@" · "];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.contentView.bounds;
    self.cardBackground.frame = CGRectMake(0, 0, b.size.width, b.size.height);
    self.avatar.frame = CGRectMake(12, 10, 44, 44);
    self.avatar.layer.cornerRadius = 22;
    CGFloat x = 68, w = b.size.width - x - 30;
    self.nameLabel.frame = CGRectMake(x, 13, w, 20);
    self.detailLabel.frame = CGRectMake(x, 35, w, 16);
    CGSize cs = self.chevron.image.size;
    self.chevron.frame = CGRectMake(b.size.width - 12 - cs.width, floor((b.size.height - cs.height) / 2), cs.width, cs.height);
}

@end

#pragma mark - Header

@interface TBGridHeaderView ()
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *moreButton;
@end

@implementation TBGridHeaderView

+ (NSString *)reuseIdentifier { return @"header"; }
+ (CGFloat)height { return 34; }

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.backgroundColor = [UIColor clearColor];
        _titleLabel.font = [UIFont boldSystemFontOfSize:16];
        _titleLabel.shadowOffset = CGSizeMake(0, 1);
        [self addSubview:_titleLabel];
        _moreButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _moreButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        [_moreButton setTitle:L(@"More") forState:UIControlStateNormal];
        _moreButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
        [self addSubview:_moreButton];
        [self applyTheme];
    }
    return self;
}

- (void)applyTheme
{
    TBTheme *t = [TBTheme shared];
    self.titleLabel.textColor = [t primaryTextColor];
    self.titleLabel.shadowColor = t.isDark ? [UIColor colorWithWhite:0 alpha:0.6] : [UIColor colorWithWhite:1 alpha:0.8];
    [self.moreButton setTitleColor:[t accentColor] forState:UIControlStateNormal];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.bounds;
    self.titleLabel.frame = CGRectMake(12, 8, b.size.width - 100, 22);
    self.moreButton.frame = CGRectMake(b.size.width - 92, 6, 80, 26);
}

@end

#pragma mark - Video table cell

@interface TBVideoTableCell ()
@property (nonatomic, strong) TBImageView *thumbnail;
@property (nonatomic, strong) TBPillLabel *lengthPill;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *channelLabel;
@property (nonatomic, strong) UIImageView *viewsIcon;
@property (nonatomic, strong) UIView *progressTrack;
@property (nonatomic, strong) UIView *progressBar;
@property (nonatomic) double progress;
@end

@implementation TBVideoTableCell

+ (NSString *)reuseIdentifier { return @"videoRow"; }
+ (CGFloat)height { return 84; }

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        _thumbnail = [[TBImageView alloc] initWithFrame:CGRectZero];
        _thumbnail.contentMode = UIViewContentModeScaleAspectFill;
        _thumbnail.clipsToBounds = YES;
        _thumbnail.maxPixels = 320;
        _thumbnail.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1];
        [self.contentView addSubview:_thumbnail];
        _lengthPill = [[TBPillLabel alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:_lengthPill];
        _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _titleLabel.backgroundColor = [UIColor clearColor];
        _titleLabel.numberOfLines = 2;
        _titleLabel.font = [UIFont boldSystemFontOfSize:13];
        [self.contentView addSubview:_titleLabel];
        _metaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _metaLabel.backgroundColor = [UIColor clearColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.font = [UIFont systemFontOfSize:11];
        [self.contentView addSubview:_metaLabel];
        _progressTrack = [[UIView alloc] initWithFrame:CGRectZero];
        _progressTrack.backgroundColor = [UIColor colorWithWhite:1 alpha:0.35];
        _progressTrack.hidden = YES;
        [self.contentView addSubview:_progressTrack];
        _progressBar = [[UIView alloc] initWithFrame:CGRectZero];
        [_progressTrack addSubview:_progressBar];
        self.accessoryType = UITableViewCellAccessoryNone;
    }
    return self;
}

- (void)applyTheme
{
    TBTheme *t = [TBTheme shared];
    [t styleCell:self];
    self.titleLabel.textColor = [t primaryTextColor];
    self.metaLabel.textColor = [t secondaryTextColor];
    self.channelLabel.textColor = [t secondaryTextColor];
    self.progressBar.backgroundColor = [t liveColor];
}

- (void)clearRelatedDetails
{
    self.channelLabel.hidden = self.viewsIcon.hidden = YES;
    self.metaLabel.numberOfLines = 2;
    self.metaLabel.adjustsFontSizeToFitWidth = NO;
}

- (void)configureWithVideo:(TBVideo *)video
{
    [self configureWithVideo:video related:NO];
}

- (void)configureWithVideo:(TBVideo *)video related:(BOOL)related
{
    [self clearRelatedDetails];
    [self applyTheme];
    TBTheme *t = [TBTheme shared];
    NSInteger width = related ? TBCompactThumbnailWidth() : 320;
    self.thumbnail.maxPixels = width;
    [self.thumbnail setImageURL:[video thumbnailURLForWidth:width] fallback:video.thumbnailURL placeholder:[t thumbnailPlaceholder]];
    [self.lengthPill setText:video.isLive ? L(@"LIVE") : video.lengthText image:video.isLive ? [t pillImageWithColor:[t liveColor]] : [t darkPillImage]];
    self.titleLabel.text = video.title.length ? video.title : L(@"Untitled");
    self.metaLabel.text = [video metaText];
    self.progress = (video.position > 5 && video.lengthSeconds > 0) ? MIN(1.0, video.position / video.lengthSeconds) : 0;
    self.progressTrack.hidden = self.progress <= 0;
    [self setNeedsLayout];
}

- (void)configureWithRelatedVideo:(TBVideo *)video
{
    [self configureWithVideo:video related:YES];
    if (!self.channelLabel) {
        self.channelLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.channelLabel.font = self.metaLabel.font;
        self.channelLabel.backgroundColor = [UIColor clearColor];
        self.channelLabel.lineBreakMode = UILineBreakModeTailTruncation;
        self.channelLabel.numberOfLines = 1;
        [self.contentView addSubview:self.channelLabel];
        self.viewsIcon = [[UIImageView alloc] initWithFrame:CGRectZero];
        self.viewsIcon.contentMode = UIViewContentModeCenter;
        [self.contentView addSubview:self.viewsIcon];
    }
    self.channelLabel.hidden = NO;
    self.channelLabel.text = video.channelName;
    self.channelLabel.textColor = self.metaLabel.textColor;
    self.viewsIcon.image = [[TBTheme shared] viewCountIcon];
    NSString *date = video.publishedText;
    if (!date.length && video.publishedAt) date = [TBUtils formatRelativeDate:video.publishedAt];
    NSString *views = video.viewsText;
    if (!views.length && video.viewCount > 0)
        views = [NSString stringWithFormat:L(@"%@ views"), [TBUtils formatCount:(NSInteger)MIN(video.viewCount, (long long)NSIntegerMax)]];
    self.viewsIcon.hidden = !views.length;
    self.metaLabel.numberOfLines = 1;
    self.metaLabel.lineBreakMode = UILineBreakModeTailTruncation;
    self.metaLabel.text = views.length && date.length ? [NSString stringWithFormat:@"%@ · %@", views, date] : (views.length ? views : date);
    self.metaLabel.adjustsFontSizeToFitWidth = YES;
    self.metaLabel.minimumFontSize = 9;
}

- (void)configureWithPlaylist:(TBPlaylist *)playlist
{
    [self clearRelatedDetails];
    [self applyTheme];
    TBTheme *t = [TBTheme shared];
    [self.thumbnail setImageURL:playlist.thumbnailURL placeholder:[t thumbnailPlaceholder]];
    [self.lengthPill setText:playlist.videoCountText.length ? playlist.videoCountText : (playlist.isMix ? L(@"Mix") : L(@"Playlist")) image:[t darkPillImage]];
    self.titleLabel.text = playlist.title.length ? playlist.title : (playlist.isMix ? L(@"Mix") : L(@"Playlist"));
    self.metaLabel.text = playlist.ownerName.length ? [NSString stringWithFormat:@"%@ · %@", playlist.ownerName, (playlist.isMix ? L(@"Mix") : L(@"Playlist"))] : (playlist.isMix ? L(@"Mix") : L(@"Playlist"));
    self.progress = 0;
    self.progressTrack.hidden = YES;
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGRect b = self.contentView.bounds;
    CGFloat tw = 128, th = 72;
    self.thumbnail.frame = CGRectMake(8, floor((b.size.height - th) / 2), tw, th);
    CGRect lp = self.lengthPill.frame;
    self.lengthPill.frame = CGRectMake(CGRectGetMaxX(self.thumbnail.frame) - 5 - lp.size.width, CGRectGetMaxY(self.thumbnail.frame) - 23, lp.size.width, lp.size.height);
    CGRect tf = self.thumbnail.frame;
    self.progressTrack.frame = CGRectMake(tf.origin.x, CGRectGetMaxY(tf) - 3, tf.size.width, 3);
    self.progressBar.frame = CGRectMake(0, 0, floor(tf.size.width * self.progress), 3);
    CGFloat x = 8 + tw + 10;
    CGFloat w = b.size.width - x - 10;
    self.titleLabel.frame = CGRectMake(x, 7, w, 34);
    if (self.channelLabel && !self.channelLabel.hidden) {
        self.channelLabel.frame = CGRectMake(x, 42, w, 16);
        CGFloat iconWidth = self.viewsIcon.hidden ? 0 : 12;
        self.viewsIcon.frame = CGRectMake(x, 58, iconWidth, 16);
        self.metaLabel.frame = CGRectMake(x + iconWidth, 58, MAX(0, w - iconWidth), 16);
    } else self.metaLabel.frame = CGRectMake(x, 43, w, 30);
}

@end

#pragma mark - Comment cell

@interface TBCommentCell ()
@property (nonatomic, strong) TBImageView *avatar;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) TBLinkLabel *bodyLabel;
@property (nonatomic, strong) UIButton *readMoreButton;
@property (nonatomic) BOOL expandedText;
@property (nonatomic, strong) UILabel *footerLabel;
@property (nonatomic, strong) TBImageView *creatorAvatar;
@property (nonatomic, strong) UIImageView *creatorHeart;
@property (nonatomic, strong) UIImageView *mediaPreview;
@property (nonatomic, strong) UILabel *mediaPlaceholder;
@property (nonatomic, strong) id mediaToken;
@property (nonatomic) BOOL hasMediaAttachment;
@property (nonatomic) NSUInteger mediaGeneration;
@property (nonatomic, copy) NSArray *previewURLs;
@property (nonatomic) TBCommentGIFMode mediaMode;
@property (nonatomic) BOOL mediaActive;
@property (nonatomic) BOOL mediaRequested;
@end

@implementation TBCommentCell

+ (NSString *)reuseIdentifier { return @"comment"; }

+ (UIFont *)textFont { return [UIFont systemFontOfSize:14]; }

+ (NSArray *)previewURLsForComment:(id)comment
{
    if ([TBSettings commentGIFMode] == TBCommentGIFOff || ![[comment valueForKey:@"hasMediaAttachment"] boolValue]) return @[];
    NSArray *urls = [comment valueForKey:@"mediaPreviewURLs"];
    NSString *url = [comment valueForKey:@"mediaURL"];
    if (!urls.count) urls = url.length ? @[url] : @[];
    if ([TBSettings commentGIFMode] != TBCommentGIFOn) return urls;
    NSMutableArray *animated = [NSMutableArray arrayWithArray:[comment valueForKey:@"mediaAnimatedURLs"] ?: @[]];
    for (NSString *candidate in urls) if (![animated containsObject:candidate]) [animated addObject:candidate];
    return animated;
}

+ (NSString *)mediaNameForComment:(id)comment
{
    NSString *name = [comment valueForKey:@"mediaName"];
    return name.length ? [NSString stringWithFormat:@"[%@]", name] : @"[GIF]";
}

+ (NSString *)displayTextForComment:(id)comment
{
    return [comment valueForKey:@"text"] ?: @"";
}

// The width the text gets in a cell of this width: right of the avatar (smaller and indented for a reply), clear of
// the disclosure chevron of a comment with replies. The same sum for the height and the layout.
+ (CGFloat)textWidthForCellWidth:(CGFloat)width reply:(BOOL)reply accessory:(BOOL)accessory
{
    CGFloat indent = reply ? 24 : 0, size = reply ? 28 : 36;
    return width - (12 + indent + size + 10) - 12 - (accessory ? 40 : 0);
}

+ (CGFloat)heightForComment:(id)comment width:(CGFloat)width expanded:(BOOL)expanded
{
    NSString *text = [self displayTextForComment:comment];
    BOOL reply = [[comment valueForKey:@"isReply"] boolValue];
    BOOL accessory = !reply && [[comment valueForKey:@"replyCount"] integerValue] > 0;
    CGFloat textWidth = [self textWidthForCellWidth:width reply:reply accessory:accessory];
    BOOL truncated;
    CGFloat textHeight = [TBLinkLabel heightForText:text font:[self textFont] width:textWidth maxLines:expanded ? 0 : 4 truncated:&truncated];
    if (truncated) textHeight += 22;
    CGFloat mediaHeight = [[comment valueForKey:@"hasMediaAttachment"] boolValue] ? 104 : 0;
    return MAX(66, 10 + 18 + 2 + textHeight + mediaHeight + 4 + 16 + 10);
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier
{
    self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _avatar = [[TBImageView alloc] initWithFrame:CGRectZero];
        _avatar.contentMode = UIViewContentModeScaleAspectFill;
        _avatar.clipsToBounds = YES;
        _avatar.maxPixels = TBChannelArtworkWidth(88);
        _avatar.channelArtwork = YES;
        [self.contentView addSubview:_avatar];
        _authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _authorLabel.backgroundColor = [UIColor clearColor];
        _authorLabel.font = [UIFont boldSystemFontOfSize:12];
        _authorLabel.lineBreakMode = UILineBreakModeTailTruncation;
        [self.contentView addSubview:_authorLabel];
        _bodyLabel = [[TBLinkLabel alloc] initWithFrame:CGRectZero];
        _bodyLabel.font = [TBCommentCell textFont];
        __weak TBCommentCell *weakSelf = self;
        _bodyLabel.onLink = ^(NSString *url, TBLinkLabel *label) {
            TBCommentCell *s = weakSelf;
            if (s.onLink) s.onLink(url, label);
        };
        [self.contentView addSubview:_bodyLabel];
        _readMoreButton = [UIButton buttonWithType:UIButtonTypeCustom];
        _readMoreButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        _readMoreButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [_readMoreButton setTitle:L(@"Read more") forState:UIControlStateNormal];
        [_readMoreButton addTarget:self action:@selector(readMoreTapped) forControlEvents:UIControlEventTouchUpInside];
        _readMoreButton.hidden = YES;
        [self.contentView addSubview:_readMoreButton];
        _mediaPreview = [[UIImageView alloc] initWithFrame:CGRectZero];
        _mediaPreview.contentMode = UIViewContentModeScaleAspectFit;
        _mediaPreview.clipsToBounds = YES;
        _mediaPreview.hidden = YES;
        [self.contentView addSubview:_mediaPreview];
        _mediaPlaceholder = [[UILabel alloc] initWithFrame:CGRectZero];
        _mediaPlaceholder.font = [UIFont systemFontOfSize:12];
        _mediaPlaceholder.textAlignment = UITextAlignmentCenter;
        _mediaPlaceholder.numberOfLines = 2;
        _mediaPlaceholder.hidden = YES;
        [self.contentView addSubview:_mediaPlaceholder];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(mediaMemoryWarning) name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
        _footerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _footerLabel.backgroundColor = [UIColor clearColor];
        _footerLabel.font = [UIFont systemFontOfSize:11];
        [self.contentView addSubview:_footerLabel];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_mediaToken) [[TBImageLoader shared] cancelToken:_mediaToken];
}

- (void)clearMediaPreview
{
    [self setMediaPreviewVisible:NO];
    self.previewURLs = nil;
    self.hasMediaAttachment = NO;
    self.mediaPreview.image = nil;
    self.mediaPreview.hidden = YES;
    self.mediaPlaceholder.hidden = YES;
}

- (void)setMediaPreviewVisible:(BOOL)visible
{
    self.mediaRequested = visible;
    if (!visible) {
        self.mediaActive = NO;
        self.mediaGeneration++;
        if (self.mediaToken) [[TBImageLoader shared] cancelToken:self.mediaToken];
        self.mediaToken = nil;
        [self.mediaPreview stopAnimating];
        if (self.mediaPreview.image.images.count) self.mediaPreview.image = self.mediaPreview.image.images.firstObject;
        return;
    }
    if (self.mediaActive || !self.window || !self.hasMediaAttachment || self.mediaMode == TBCommentGIFOff) return;
    self.mediaActive = YES;
    self.mediaGeneration++;
    [self loadPreviewURLs:self.previewURLs index:0 generation:self.mediaGeneration];
}

- (void)didMoveToWindow
{
    [super didMoveToWindow];
    if (!self.window) [self setMediaPreviewVisible:NO];
    else if (self.mediaRequested) [self setMediaPreviewVisible:YES];
}

- (void)mediaMemoryWarning { [self setMediaPreviewVisible:NO]; }

- (void)loadPreviewURLs:(NSArray *)urls index:(NSUInteger)index generation:(NSUInteger)generation
{
    if (index >= urls.count || index >= 3 || generation != self.mediaGeneration || !self.mediaActive || [TBSettings commentGIFMode] != self.mediaMode) return;
    __weak TBCommentCell *weakSelf = self;
    __block BOOL answered = NO;
    void (^completion)(UIImage *) = ^(UIImage *image) {
        answered = YES;
        TBCommentCell *cell = weakSelf;
        if (!cell || generation != cell.mediaGeneration || !cell.mediaActive || [TBSettings commentGIFMode] != cell.mediaMode) return;
        cell.mediaToken = nil;
        if (image) {
            if (!cell.mediaPreview.image || image.images.count > 1) cell.mediaPreview.image = image;
            cell.mediaPlaceholder.hidden = cell.mediaPreview.image != nil;
            if (cell.mediaMode != TBCommentGIFOn || image.images.count > 1) return;
        }
        [cell loadPreviewURLs:urls index:index + 1 generation:generation];
    };
    TBImageLoader *loader = [TBImageLoader shared];
    id token = self.mediaMode == TBCommentGIFOn ? [loader loadAnimatedPreview:urls[index] completion:completion] : [loader loadStillPreview:urls[index] completion:completion];
    if (!answered) self.mediaToken = token;
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    [self clearMediaPreview];
}

- (void)showCreatorHeart:(TBChannel *)channel
{
    TBTheme *theme = [TBTheme shared];
    if (!self.creatorHeart) {
        self.creatorAvatar = [[TBImageView alloc] initWithFrame:CGRectZero];
        self.creatorAvatar.maxPixels = TBChannelArtworkWidth(88);
        self.creatorAvatar.channelArtwork = YES;
        self.creatorAvatar.clipsToBounds = YES;
        self.creatorAvatar.layer.cornerRadius = 8;
        self.creatorAvatar.contentMode = UIViewContentModeScaleAspectFill;
        [self.contentView addSubview:self.creatorAvatar];
        self.creatorHeart = [[UIImageView alloc] initWithImage:[theme creatorHeartIcon]];
        self.creatorHeart.isAccessibilityElement = YES;
        [self.contentView addSubview:self.creatorHeart];
    }
    self.creatorHeart.hidden = NO;
    self.creatorAvatar.hidden = !channel.avatarURL.length;
    [self.creatorAvatar setImageURL:channel.avatarURL placeholder:nil];
    self.creatorHeart.accessibilityLabel = channel.title.length ?
        [NSString stringWithFormat:@"%@, %@", L(@"Hearted by creator"), channel.title] : L(@"Hearted by creator");
    [self setNeedsLayout];
}

- (void)readMoreTapped { if (self.onReadMore) self.onReadMore(); }

- (void)configureWithComment:(id)comment expanded:(BOOL)expanded
{
    self.expandedText = expanded;
    self.bodyLabel.numberOfLines = expanded ? 0 : 4;
    TBTheme *t = [TBTheme shared];
    [t styleCell:self];
    NSString *author = [comment valueForKey:@"authorName"] ?: @"";
    NSString *published = [comment valueForKey:@"publishedText"] ?: @"";
    BOOL creator = [[comment valueForKey:@"isCreator"] boolValue];
    BOOL pinned = [[comment valueForKey:@"isPinned"] boolValue];
    NSMutableString *head = [NSMutableString stringWithString:author];
    if (published.length) [head appendFormat:@" · %@", published];
    if (pinned) [head appendFormat:@" · %@", L(@"Pinned")];
    self.authorLabel.text = head;
    self.authorLabel.textColor = creator ? [t accentColor] : [t secondaryTextColor];
    [self.bodyLabel setText:[TBCommentCell displayTextForComment:comment] knownLinks:[comment valueForKey:@"textLinks"]];
    self.bodyLabel.textColor = [t primaryTextColor];
    self.bodyLabel.linkColor = [t linkColor];
    [self.readMoreButton setTitleColor:[t linkColor] forState:UIControlStateNormal];
    [self clearMediaPreview];
    self.hasMediaAttachment = [[comment valueForKey:@"hasMediaAttachment"] boolValue];
    self.mediaMode = [TBSettings commentGIFMode];
    self.previewURLs = [TBCommentCell previewURLsForComment:comment];
    if (self.hasMediaAttachment) {
        self.mediaPreview.hidden = NO;
        self.mediaPlaceholder.hidden = NO;
        self.mediaPlaceholder.text = [TBCommentCell mediaNameForComment:comment];
        self.mediaPlaceholder.textColor = [UIColor colorWithWhite:0.9 alpha:1];
        self.mediaPlaceholder.backgroundColor = [UIColor blackColor];
    }
    NSMutableArray *footer = [NSMutableArray array];
    NSString *likes = [comment valueForKey:@"likesText"];
    if (likes.length) [footer addObject:[NSString stringWithFormat:L(@"%@ likes"), likes]];
    NSInteger replies = [[comment valueForKey:@"replyCount"] integerValue];
    if (replies > 0) [footer addObject:[NSString stringWithFormat:L(@"%ld replies"), (long)replies]];
    self.creatorHeart.hidden = self.creatorAvatar.hidden = YES;
    self.footerLabel.text = [footer componentsJoinedByString:@"   "];
    self.footerLabel.textColor = [t secondaryTextColor];
    self.avatar.maxPixels = TBChannelArtworkWidth([[comment valueForKey:@"isReply"] boolValue] ? 68 : 88);
    [self.avatar setImageURL:[comment valueForKey:@"authorAvatarURL"] placeholder:[t avatarPlaceholderWithSize:36]];
    [t setDisclosureIndicatorForCell:self enabled:replies > 0 && ![[comment valueForKey:@"isReply"] boolValue]];
    self.selectionStyle = replies > 0 ? UITableViewCellSelectionStyleBlue : UITableViewCellSelectionStyleNone;
    self.indentationLevel = [[comment valueForKey:@"isReply"] boolValue] ? 1 : 0;
    [self setNeedsLayout];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    BOOL reply = self.indentationLevel > 0;
    CGFloat indent = reply ? 24 : 0;
    CGFloat size = reply ? 28 : 36;
    self.avatar.frame = CGRectMake(12 + indent, 10, size, size);
    self.avatar.layer.cornerRadius = size / 2;
    CGFloat x = 12 + indent + size + 10;
    // (the width the height was computed for: the cell's, less the notch on iOS 11+, as the table gave it)
    UIEdgeInsets safe = TBSafeAreaInsets(self);
    CGFloat w = [TBCommentCell textWidthForCellWidth:self.bounds.size.width - safe.left - safe.right reply:reply accessory:self.accessoryType != UITableViewCellAccessoryNone || self.accessoryView != nil];
    self.authorLabel.frame = CGRectMake(x, 10, w, 16);
    BOOL truncated;
    CGFloat textHeight = [TBLinkLabel heightForText:self.bodyLabel.text font:self.bodyLabel.font width:w maxLines:self.expandedText ? 0 : 4 truncated:&truncated];
    self.bodyLabel.frame = CGRectMake(x, 28, w, textHeight);
    CGFloat bottom = CGRectGetMaxY(self.bodyLabel.frame);
    self.readMoreButton.hidden = !truncated;
    if (!self.readMoreButton.hidden) {
        self.readMoreButton.frame = CGRectMake(x, bottom, w, 22);
        bottom += 22;
    }
    if (self.hasMediaAttachment) {
        CGRect mediaFrame = CGRectMake(x, bottom + 4, MIN(160, MAX(0, w)), 100);
        self.mediaPreview.frame = self.mediaPlaceholder.frame = mediaFrame;
        bottom = CGRectGetMaxY(mediaFrame);
    }
    CGFloat footerWidth = w;
    if (self.creatorHeart && !self.creatorHeart.hidden) {
        CGFloat badgeWidth = self.creatorAvatar.hidden ? 12 : 22;
        footerWidth = MIN(MAX(0, w - badgeWidth - 6), ceil([self.footerLabel.text sizeWithFont:self.footerLabel.font].width));
        CGFloat badgeX = x + footerWidth + (footerWidth > 0 ? 6 : 0);
        self.creatorAvatar.frame = CGRectMake(badgeX, bottom + 3, 16, 16);
        self.creatorHeart.frame = CGRectMake(badgeX + (self.creatorAvatar.hidden ? 0 : 10), bottom + 8, 12, 12);
    }
    self.footerLabel.frame = CGRectMake(x, bottom + 4, footerWidth, 16);
}

@end
