#import "TBPlaybackStatsView.h"
#import "TBPlayerView.h"
#import "TBPlayback.h"
#import "TBMediaProxy.h"
#import "TBUtils.h"
#import "TBCommon.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <mach/mach.h>

static NSString *const TBMissing = @"—";

NSTimeInterval TBBufferedAhead(AVPlayerItem *item, NSTimeInterval position)
{
    if (!item || !isfinite(position)) return NAN;
    NSTimeInterval end = position;
    // Join touching ranges, even if the player returns them out of order.
    NSArray *ranges = item.loadedTimeRanges;
    for (NSUInteger pass = 0; pass < ranges.count; pass++) {
        NSTimeInterval previous = end;
        for (NSValue *value in ranges) {
            CMTimeRange range = value.CMTimeRangeValue;
            double start = CMTimeGetSeconds(range.start);
            double limit = CMTimeGetSeconds(CMTimeRangeGetEnd(range));
            end = TBExtendBuffer(end, start, limit);
        }
        if (previous == end) break;
    }
    return end > position ? end - position : NAN;
}

static double TBPlaybackBuffer(AVPlayerItem *item, TBPlaybackSource *source, double position, BOOL *estimated)
{
    *estimated = NO;
    double measured = TBBufferedAhead(item, position);
    if (isfinite(measured) || !source.selectedVariant) return measured;
    BOOL separate = source.selectedVariant.dash != nil;
    for (TBAudioRendition *track in source.audioRenditions) {
        if (track.url.length && [track.groupId isEqualToString:source.selectedVariant.audioGroup]) separate = YES;
    }
    double result = [[TBMediaProxy shared] estimatedBufferAt:position separateAudio:separate];
    *estimated = isfinite(result);
    return result;
}

static NSString *TBBufferText(double seconds, BOOL estimated)
{
    return isfinite(seconds) ? [NSString stringWithFormat:@"%@%.2f s", estimated ? @"~" : @"", seconds] : TBMissing;
}

static NSString *TBResidentMemory(void)
{
    task_basic_info_data_t info;
    mach_msg_type_number_t count = TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_BASIC_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return nil;
    return [NSString stringWithFormat:@"%lu/%lu MB", (unsigned long)(info.resident_size / 1048576),
            (unsigned long)[TBUtils physicalMemoryMB]];
}

static NSString *TBStreamName(TBPlaybackSource *source)
{
    if (!source) return TBMissing;
    if (!source.selectedVariant) return source.progressiveURL.length ? @"MP4" : TBMissing;
    return source.selectedVariant.dash ? @"DASH → TS" : @"HLS";
}

NSString *TBPlaybackContext(AVPlayerItem *item, TBPlaybackSource *source, NSTimeInterval position)
{
    NSString *time = isfinite(position) ? [NSString stringWithFormat:@"%.2f", position] : TBMissing;
    BOOL estimated;
    double seconds = TBPlaybackBuffer(item, source, position, &estimated);
    return [NSString stringWithFormat:@"%@ at %@ s, buffer %@, %@ %@",
        source.info.videoId ?: TBMissing, time, TBBufferText(seconds, estimated),
        TBStreamName(source), source.info.clientName ?: source.info.sourceIdentifier ?: TBMissing];
}

static NSString *TBResolution(CGFloat width, CGFloat height, double fps)
{
    if (width <= 0 || height <= 0 || !isfinite(width) || !isfinite(height)) return TBMissing;
    NSString *size = [NSString stringWithFormat:@"%.0f×%.0f", width, height];
    return fps > 0 && isfinite(fps) ? [size stringByAppendingFormat:@"@%.0f", fps] : size;
}

static NSInteger TBMediaItag(NSString *url)
{
    if (!url.length) return 0;
    NSURL *address = [NSURL URLWithString:url];
    NSArray *path = address.pathComponents;
    NSUInteger index = [path indexOfObject:@"itag"];
    if (index != NSNotFound && index + 1 < path.count) {
        NSString *tag = path[index + 1];
        return tag.integerValue;
    }
    for (NSString *parameter in [address.query componentsSeparatedByString:@"&"])
        if ([parameter hasPrefix:@"itag="]) return [[parameter substringFromIndex:5] integerValue];
    return 0;
}

static NSString *TBCodecName(NSString *codec, NSInteger itag)
{
    if (!codec.length && itag <= 0) return TBMissing;
    return itag > 0 ? [NSString stringWithFormat:@"%@ (%ld)", codec.length ? codec : TBMissing, (long)itag] : codec;
}

static NSString *TBDroppedFrames(AVPlayerItem *item)
{
    if (![item respondsToSelector:@selector(accessLog)]) return TBMissing;
    NSArray *events = item.accessLog.events;
    long long dropped = 0;
    BOOL found = NO;
    for (AVPlayerItemAccessLogEvent *event in events) {
        if (![event respondsToSelector:@selector(numberOfDroppedVideoFrames)]) continue;
        NSInteger count = event.numberOfDroppedVideoFrames;
        if (count >= 0) { found = YES; dropped += count; }
    }
    return found ? [NSString stringWithFormat:@"%lld", dropped] : TBMissing;
}

@interface TBStatsGraph : UIView
@property (nonatomic) double ceiling;
- (void)append:(double)value;
- (void)clear;
@end

@implementation TBStatsGraph {
    double _samples[60];
    NSUInteger _next;
    NSUInteger _count;
}

- (void)clear
{
    _next = _count = 0;
    [self setNeedsDisplay];
}

- (void)append:(double)value
{
    _samples[_next] = value;
    _next = (_next + 1) % 60;
    _count = MIN(60, _count + 1);
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect
{
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGRect bounds = self.bounds;
    CGFloat width = bounds.size.width / 60;
    CGFloat height = bounds.size.height;
    // Each band spans 30 seconds on the buffer scale. Network graphs use the same proportions.
    static const double starts[] = {0, 15, 30, 60, 90};
    static const double ends[] = {30, 60, 90, 120, 120};
    static const CGFloat colors[][3] = {{1,.48,.08},{.72,.9,.12},{.12,.78,.25},{.15,.52,1},{1,1,1}};
    for (NSUInteger band = 0; band < 5; band++) {
        CGContextSetRGBFillColor(context, colors[band][0], colors[band][1], colors[band][2], 1);
        for (NSUInteger i = 0; i < _count; i++) {
            double value = TBGraphLevel(_samples[(_next + 60 - _count + i) % 60], self.ceiling);
            if (value <= starts[band]) continue;
            CGFloat top = (CGFloat)(MIN(value, ends[band]) / 120 * height);
            CGFloat bottom = (CGFloat)(starts[band] / 120 * height);
            CGContextFillRect(context, CGRectMake((60 - _count + i) * width, height - top, width, top - bottom));
        }
    }
}
@end

typedef NS_ENUM(NSUInteger, TBStatsRow) {
    TBStatsID, TBStatsCPN, TBStatsViewport, TBStatsCurrent,
    TBStatsVolume, TBStatsMemory, TBStatsColor, TBStatsCodecs, TBStatsStream, TBStatsSpeed,
    TBStatsActivity, TBStatsBuffer, TBStatsPosition, TBStatsDate, TBStatsRowCount
};

static const CGFloat TBStatsScrollWidth = 22;
static const CGFloat TBStatsButtonWidth = 32;

@interface TBStatsMoveHandle : UIView
@end

@implementation TBStatsMoveHandle
- (void)drawRect:(CGRect)rect
{
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextTranslateCTM(context, CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    CGContextSetStrokeColorWithColor(context, [UIColor whiteColor].CGColor);
    CGContextSetLineWidth(context, 1.5);
    CGContextSetLineCap(context, kCGLineCapRound);
    CGContextSetLineJoin(context, kCGLineJoinRound);
    for (NSUInteger i = 0; i < 4; i++) {
        CGContextMoveToPoint(context, 0, 0);
        CGContextAddLineToPoint(context, 0, -8);
        CGContextMoveToPoint(context, -3, -5);
        CGContextAddLineToPoint(context, 0, -8);
        CGContextAddLineToPoint(context, 3, -5);
        CGContextStrokePath(context);
        CGContextRotateCTM(context, M_PI_2);
    }
}
@end

@interface TBPlaybackStatsView ()
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIView *handle;
@property (nonatomic, strong) UIView *scrollStrip;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) NSArray *labels;
@property (nonatomic, strong) NSArray *values;
@property (nonatomic, strong) NSArray *graphs;
@property (nonatomic, strong) NSDateFormatter *formatter;
@property (nonatomic) TBMediaTraffic previous;
@property (nonatomic) NSTimeInterval lastSample;
@property (nonatomic) double speed;

@property (nonatomic) CGPoint dragOrigin;
@property (nonatomic) CGFloat labelWidth;
@end

@implementation TBPlaybackStatsView

- (instancetype)initWithFrame:(CGRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5];
    self.layer.cornerRadius = 5;
    self.clipsToBounds = YES;
    _scroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _scroll.alwaysBounceVertical = NO;
    _scroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    [self addSubview:_scroll];
    _scrollStrip = [[UIView alloc] initWithFrame:CGRectZero];
    _scrollStrip.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    _scrollStrip.userInteractionEnabled = NO;
    [self addSubview:_scrollStrip];
    _handle = [[TBStatsMoveHandle alloc] initWithFrame:CGRectZero];
    _handle.backgroundColor = [UIColor clearColor];
    _handle.isAccessibilityElement = YES;
    _handle.accessibilityLabel = L(@"Move stats");
    [self addSubview:_handle];
    [_handle addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    _closeButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [_closeButton setTitle:@"×" forState:UIControlStateNormal];
    _closeButton.titleLabel.font = [UIFont boldSystemFontOfSize:22];
    _closeButton.accessibilityLabel = L(@"Close");
    [_closeButton addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_closeButton];

    NSArray *titles = @[L(@"Video ID"), @"CPN", L(@"Viewport / Frames"), L(@"Current / Optimal"),
        L(@"Volume"), L(@"Memory"), L(@"Color"), L(@"Video / Audio"), L(@"Stream / client"),
        L(@"Connection speed"), L(@"Network activity"), L(@"Buffer health"), L(@"Position"), L(@"Date")];
    NSMutableArray *labels = [NSMutableArray array], *values = [NSMutableArray array];
    CGFloat size = [TBUtils screenScale] > 1 ? 11 : 12;
    for (NSString *title in titles) {
        UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.font = [UIFont fontWithName:@"Courier-Bold" size:size];
        label.text = title;
        _labelWidth = MAX(_labelWidth, ceil([title sizeWithFont:label.font].width));
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumFontSize = 9;
        label.textAlignment = UITextAlignmentRight;
        label.textColor = [UIColor whiteColor];
        label.backgroundColor = [UIColor clearColor];
        if (labels.count == 0) [self addSubview:label];
        else [_scroll addSubview:label];
        [labels addObject:label];
        UILabel *value = [[UILabel alloc] initWithFrame:CGRectZero];
        value.font = [UIFont fontWithName:@"Courier" size:size];
        value.textColor = [UIColor whiteColor];
        value.backgroundColor = [UIColor clearColor];
        value.numberOfLines = 0;
        if (values.count == 0) [self addSubview:value];
        else [_scroll addSubview:value];
        [values addObject:value];
    }
    _labelWidth = MAX(_labelWidth, ceil([L(@"Volume / Loudness") sizeWithFont:[UIFont fontWithName:@"Courier-Bold" size:size]].width));
    _labels = labels;
    _values = values;
    NSMutableArray *graphs = [NSMutableArray array];
    for (NSNumber *limit in @[@50000, @1024, @120]) {
        TBStatsGraph *graph = [[TBStatsGraph alloc] initWithFrame:CGRectZero];
        graph.ceiling = limit.doubleValue;
        graph.backgroundColor = [UIColor blackColor];
        [_scroll addSubview:graph];
        [graphs addObject:graph];
    }
    _graphs = graphs;
    _formatter = [[NSDateFormatter alloc] init];
    _formatter.dateFormat = @"EEE dd MMM yyyy HH:mm:ss Z";
    _previous = [[TBMediaProxy shared] mediaTraffic];
    if (_previous.activeSeconds > 0) _speed = _previous.bytes * 0.008 / _previous.activeSeconds;
    _lastSample = CACurrentMediaTime();
    return self;
}

- (void)close
{
    dispatch_block_t handler = self.onClose;
    if (handler) handler();
}

- (void)placeInPlayer:(TBPlayerView *)player
{
    UIEdgeInsets safe = player.safeInsets;
    CGRect area = UIEdgeInsetsInsetRect(player.bounds, UIEdgeInsetsMake(player.topInset + 4, safe.left + 4, safe.bottom + 4, safe.right + 4));
    if (area.size.width < 100 || area.size.height < 60) return;
    CGFloat width = MIN(area.size.width, TBIsPad() ? 450 : 390);
    CGFloat height = MIN(area.size.height, [TBUtils screenScale] > 1 ? 240 : 268);
    CGPoint origin = self.preferredOrigin;
    origin.x = MIN(MAX(origin.x, area.origin.x), CGRectGetMaxX(area) - width);
    origin.y = MIN(MAX(origin.y, area.origin.y), CGRectGetMaxY(area) - height);
    self.frame = CGRectMake(origin.x, origin.y, width, height);
}

// Only the two buttons and the scrolling gutter take touches from the player.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    if (self.hidden || !self.userInteractionEnabled || !CGRectContainsPoint(self.bounds, point)) return nil;
    if (CGRectContainsPoint(self.closeButton.frame, point)) return self.closeButton;
    if (CGRectContainsPoint(self.handle.frame, point)) return self.handle;
    if (self.scroll.scrollEnabled && CGRectContainsPoint(self.scrollStrip.frame, point)) return self.scroll;
    return nil;
}

- (void)drag:(UIPanGestureRecognizer *)gesture
{
    if (gesture.state == UIGestureRecognizerStateBegan) self.dragOrigin = self.frame.origin;
    CGPoint delta = [gesture translationInView:self.superview];
    self.preferredOrigin = CGPointMake(self.dragOrigin.x + delta.x, self.dragOrigin.y + delta.y);
    [self placeInPlayer:(TBPlayerView *)self.superview];
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width;
    CGFloat buttons = 2 * TBStatsButtonWidth;
    self.handle.frame = CGRectMake(width - buttons, 0, TBStatsButtonWidth, 28);
    self.closeButton.frame = CGRectMake(width - TBStatsButtonWidth, 0, TBStatsButtonWidth, 28);

    CGFloat labelWidth = MIN(width * .38, self.labelWidth);
    CGFloat valueX = labelWidth + 8, right = width - TBStatsScrollWidth - 4, y = 4;
    CGFloat lineHeight = [TBUtils screenScale] > 1 ? 16 : 18;
    for (NSUInteger i = 0; i < TBStatsRowCount; i++) {
        UILabel *label = self.labels[i], *value = self.values[i];
        label.frame = CGRectMake(2, y, labelWidth, lineHeight);
        CGFloat valueWidth = right - valueX;
        // Leave space for the fixed controls even when the first line wraps.
        if (i == TBStatsID) valueWidth = width - buttons - valueX - 4;
        if (i >= TBStatsSpeed && i <= TBStatsBuffer) {
            TBStatsGraph *graph = self.graphs[i - TBStatsSpeed];
            CGFloat graphWidth = MIN(132, floor(valueWidth * .48));
            graph.frame = CGRectMake(right - graphWidth, y + 1, graphWidth, lineHeight - 2);
            valueWidth -= graphWidth + 4;
        }
        CGFloat height = MAX(lineHeight, ceil([value.text sizeWithFont:value.font constrainedToSize:CGSizeMake(MAX(1, valueWidth), 200)].height));
        if (i == TBStatsID) {
            height = MAX(height, 24);
            CGFloat top = y + height;
            self.scroll.frame = CGRectMake(0, top, width, MAX(0, self.bounds.size.height - top));
            self.scrollStrip.frame = CGRectMake(width - TBStatsScrollWidth, top, TBStatsScrollWidth, self.scroll.bounds.size.height);
            value.frame = CGRectMake(valueX, y, valueWidth, height);
            y = 0;
        } else {
            value.frame = CGRectMake(valueX, y, valueWidth, height);
            y += height;
        }
    }
    self.scroll.contentSize = CGSizeMake(width, y + 4);
    self.scroll.scrollEnabled = self.scroll.contentSize.height > self.scroll.bounds.size.height;
    if (!self.scroll.scrollEnabled) self.scroll.contentOffset = CGPointZero;
    self.scrollStrip.hidden = !self.scroll.scrollEnabled;
}

- (void)setValueText:(NSString *)text row:(TBStatsRow)row
{
    UILabel *label = self.values[row];
    NSString *value = text.length ? text : TBMissing;
    if (![label.text isEqualToString:value]) label.text = value;
}

- (void)updateNetworkWithBuffer:(double)buffer estimated:(BOOL)estimated
{
    TBMediaTraffic sample = [[TBMediaProxy shared] mediaTraffic];
    NSTimeInterval now = CACurrentMediaTime();
    double elapsed = now - self.lastSample;
    if (sample.epoch != self.previous.epoch || elapsed > 2) {
        for (TBStatsGraph *graph in self.graphs) [graph clear];
        if (elapsed > 2) {
            self.previous = sample;
            if (sample.activeSeconds > 0) self.speed = sample.bytes * 0.008 / sample.activeSeconds;
            else self.speed = 0;
        }
    }
    TBNetworkSample network = TBMeasureNetwork(self.previous, sample, elapsed, self.speed);
    self.speed = network.speedKbps;
    double activity = network.activityKBps;
    self.previous = sample;
    self.lastSample = now;
    [self setValueText:self.speed > 0 ? [NSString stringWithFormat:@"%.0f Kbps", self.speed] : TBMissing row:TBStatsSpeed];
    [self setValueText:[NSString stringWithFormat:@"%.0f KB/s", activity] row:TBStatsActivity];
    [self setValueText:TBBufferText(buffer, estimated) row:TBStatsBuffer];
    TBStatsGraph *speedGraph = self.graphs[0], *activityGraph = self.graphs[1], *bufferGraph = self.graphs[2];
    [speedGraph append:self.speed];
    [activityGraph append:activity];
    [bufferGraph append:buffer];
}


- (void)updateForPlayer:(TBPlayerView *)player source:(TBPlaybackSource *)source videoID:(NSString *)videoID
{
    AVPlayerItem *item = player.player.currentItem;
    TBPlayerInfo *info = source.info;
    TBVariant *variant = source.selectedVariant;
    TBProgressiveFormat *mp4 = nil;
    if (!variant && [source.audioChoice isKindOfClass:[TBProgressiveFormat class]]) {
        mp4 = source.audioChoice;
    } else if (!variant) {
        for (TBProgressiveFormat *format in info.progressiveCandidates) {
            if ([format.url isEqualToString:source.progressiveURL]) { mp4 = format; break; }
        }
    }
    NSString *state = player.replay ? L(@"Ended") : (player.playing ? L(@"Playing") : L(@"Paused"));
    if (!player.replay && player.playing && (!item || item.playbackBufferEmpty)) state = L(@"Buffering");
    if (source.isLive) state = [NSString stringWithFormat:@"%@ · %@", L(@"Live"), state];
    [self setValueText:[NSString stringWithFormat:@"%@ [%@]", videoID ?: TBMissing, state] row:TBStatsID];
    BOOL differentMP4 = !variant && source.progressiveUserAgent.length && ![source.progressiveUserAgent isEqualToString:info.mediaUserAgent];
    [self setValueText:differentMP4 ? nil : info.cpn row:TBStatsCPN];
    CGSize viewport = player.bounds.size;
    NSString *dropped = TBDroppedFrames(item);
    if (![dropped isEqualToString:TBMissing]) dropped = [NSString stringWithFormat:L(@"%@ dropped"), dropped];
    [self setValueText:[NSString stringWithFormat:@"%.0f×%.0f*%.2f / %@", viewport.width, viewport.height,
        [TBUtils screenScale], dropped] row:TBStatsViewport];
    CGSize size = item.presentationSize;
    if (size.width <= 0 || size.height <= 0) {
        size = variant ? CGSizeMake(variant.width, variant.height) : CGSizeMake(mp4.width, mp4.height);
    }
    double fps = variant ? variant.frameRate : mp4.frameRate;
    NSString *current = TBResolution(size.width, size.height, fps);
    if ([current isEqualToString:TBMissing] && source.progressiveHeight > 0 && !variant)
        current = [NSString stringWithFormat:@"%ldp", (long)source.progressiveHeight];
    TBVariant *optimal = [TBPlayback variantFrom:[source availableVariants] forQuality:@"auto"];
    NSString *best = optimal ? TBResolution(optimal.width, optimal.height, optimal.frameRate) : TBResolution(mp4.width, mp4.height, mp4.frameRate);
    if (!optimal && source.progressiveHeight > 0 && !mp4.width) best = [NSString stringWithFormat:@"%ldp", (long)source.progressiveHeight];
    [self setValueText:[NSString stringWithFormat:@"%@ / %@", current, best] row:TBStatsCurrent];

    CGFloat volume = [player systemVolume];
    NSString *level = isfinite(volume) && volume >= 0 ? [NSString stringWithFormat:@"%.0f%%", 100 * volume] : TBMissing;
    BOOL loudness = info.loudnessDB && !differentMP4;
    UILabel *volumeLabel = self.labels[TBStatsVolume];
    NSString *volumeTitle = loudness ? L(@"Volume / Loudness") : L(@"Volume");
    if (![volumeLabel.text isEqualToString:volumeTitle]) volumeLabel.text = volumeTitle;
    if (loudness) level = [level stringByAppendingFormat:@" / %+.1f dB", info.loudnessDB.doubleValue];
    [self setValueText:TBResidentMemory() row:TBStatsMemory];
    [self setValueText:level row:TBStatsVolume];
    [self setValueText:variant.colorDescription ?: mp4.colorDescription row:TBStatsColor];
    NSString *videoCodec = nil, *audioCodec = nil;
    for (NSString *raw in [(variant.codecs ?: mp4.codecs) componentsSeparatedByString:@","]) {
        NSString *codec = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([codec hasPrefix:@"avc"]) videoCodec = codec;
        if ([codec hasPrefix:@"mp4a"]) audioCodec = codec;
    }
    TBAudioRendition *audio = [source.audioChoice isKindOfClass:[TBAudioRendition class]] ? source.audioChoice : nil;
    if (!audio && variant.audioGroup.length) {
        for (TBAudioRendition *track in source.audioRenditions) {
            if ([track.groupId isEqualToString:variant.audioGroup]) { audio = track; break; }
        }
    }
    NSInteger videoTag = variant.dash.itag ?: mp4.itag ?: TBMediaItag(variant.url ?: mp4.url ?: source.progressiveURL);
    NSInteger audioTag = audio.dash.itag ?: TBMediaItag(audio.url);
    NSString *videoText = TBCodecName(videoCodec, videoTag);
    NSString *audioText = TBCodecName(audio.dash.codecs ?: audioCodec, audioTag);
    [self setValueText:[NSString stringWithFormat:@"%@ / %@", videoText, audioText] row:TBStatsCodecs];
    NSString *client = info.clientName ?: info.sourceIdentifier ?: TBMissing;
    if (differentMP4) client = TBMissing;
    [self setValueText:[NSString stringWithFormat:@"%@ / %@", TBStreamName(source), client] row:TBStatsStream];

    double position = item ? CMTimeGetSeconds(item.currentTime) : NAN;
    BOOL estimated;
    double buffer = TBPlaybackBuffer(item, source, position, &estimated);
    [self updateNetworkWithBuffer:buffer estimated:estimated];
    [self setValueText:!isfinite(position) ? TBMissing : (isfinite(buffer) ?
        [NSString stringWithFormat:@"%.2f–%@%.2f s", position, estimated ? @"~" : @"", position + buffer] :
        [NSString stringWithFormat:@"%.2f s", position]) row:TBStatsPosition];
    [self setValueText:[self.formatter stringFromDate:[NSDate date]] row:TBStatsDate];
    [self setNeedsLayout];
}
@end
