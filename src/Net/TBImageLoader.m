#import "TBImageLoader.h"
#import "TBWebPPreview.h"
#import "TBHTTP.h"
#import "TBUtils.h"
#import "TBSettings.h"
#import "TBCommon.h"
#import <ImageIO/ImageIO.h>
#include <string.h>

NSString * const TBImageDidLoadNotification = @"TBImageDidLoadNotification";

static const NSUInteger TBMaxImageFileBytes = 6 * 1024 * 1024;
static const NSUInteger TBMaxPreviewFileBytes = 2 * 1024 * 1024;
static const NSInteger TBMaxConcurrentLoads = 4;
static const NSTimeInterval TBFailureRetryInterval = 45;          // a failed image is asked for again after this
static const NSTimeInterval TBDiskMaxAge = 10 * 86400.0;
static const unsigned long long TBDiskMaxBytes = 120ULL * 1024 * 1024;
static const NSUInteger TBMaxAnimationEntries = 600;              // frames after spreading unequal delays

#pragma mark - Decoding (any thread)

// A bitmap copy of the image: decoded now, on this thread, instead of at the first draw on the main thread.
static CGImageRef TBCreateDecodedImage(CGImageRef source)
{
    size_t w = CGImageGetWidth(source), h = CGImageGetHeight(source);
    if (w == 0 || h == 0 || w > 8192 || h > 8192) return NULL;
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(source);
    BOOL opaque = alpha == kCGImageAlphaNone || alpha == kCGImageAlphaNoneSkipFirst || alpha == kCGImageAlphaNoneSkipLast;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = (CGBitmapInfo)(kCGBitmapByteOrder32Little | (opaque ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaPremultipliedFirst));
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, space, info);
    CGColorSpaceRelease(space);
    if (!ctx) return NULL;
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), source);
    CGImageRef result = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return result;
}

static NSInteger TBGCD(NSInteger a, NSInteger b)
{
    while (b != 0) { NSInteger t = a % b; a = b; b = t; }
    return a;
}

// Every frame of a GIF as one animated image; nil when the frames would take more than `budget` bytes.
static UIImage *TBAnimatedImage(CGImageSourceRef source, size_t count, NSUInteger budget, NSUInteger *costOut)
{
    NSMutableArray *frames = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray *delays = [NSMutableArray arrayWithCapacity:count];   // hundredths of a second
    NSUInteger bytes = 0;
    for (size_t i = 0; i < count; i++) {
        @autoreleasepool {
            CGImageRef raw = CGImageSourceCreateImageAtIndex(source, i, NULL);
            if (!raw) continue;
            CGImageRef decoded = TBCreateDecodedImage(raw);
            CGImageRelease(raw);
            if (!decoded) continue;
            NSUInteger frameBytes = CGImageGetBytesPerRow(decoded) * CGImageGetHeight(decoded);
            bytes += frameBytes;
            if (i == 0 && frameBytes * count > budget) {
                CGImageRelease(decoded);
                return nil;
            }
            [frames addObject:[UIImage imageWithCGImage:decoded scale:1.0 orientation:UIImageOrientationUp]];
            CGImageRelease(decoded);
            double delay = 0.1;
            CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(source, i, NULL);
            if (props) {
                NSDictionary *gif = TBDict(((__bridge NSDictionary *)props)[(__bridge NSString *)kCGImagePropertyGIFDictionary]);
                NSNumber *n = gif[(__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime];
                if (![n isKindOfClass:[NSNumber class]] || n.doubleValue <= 0) n = gif[(__bridge NSString *)kCGImagePropertyGIFDelayTime];
                if ([n isKindOfClass:[NSNumber class]] && n.doubleValue > 0) delay = n.doubleValue;
                CFRelease(props);
            }
            if (delay < 0.011) delay = 0.1;   // (as browsers do: "as fast as possible" means a tenth of a second)
            [delays addObject:@((NSInteger)lrint(delay * 100.0))];
        }
    }
    if (frames.count < 2) return nil;
    NSInteger gcd = 0, total = 0;
    for (NSNumber *d in delays) {
        gcd = gcd == 0 ? d.integerValue : TBGCD(gcd, d.integerValue);
        total += d.integerValue;
    }
    if (gcd < 1) gcd = 1;
    NSArray *sequence = frames;
    if ((NSUInteger)(total / gcd) <= TBMaxAnimationEntries && (NSUInteger)(total / gcd) != frames.count) {
        // UIImage shows every entry for the same time: a frame that stays longer is entered several times
        NSMutableArray *spread = [NSMutableArray arrayWithCapacity:(NSUInteger)(total / gcd)];
        for (NSUInteger i = 0; i < frames.count; i++) {
            NSInteger repeat = [delays[i] integerValue] / gcd;
            for (NSInteger k = 0; k < repeat; k++) [spread addObject:frames[i]];
        }
        if (spread.count) sequence = spread;
    }
    if (costOut) *costOut = bytes;
    return [UIImage animatedImageWithImages:sequence duration:total / 100.0];
}

static UIImage *TBDecodeImage(NSData *data, CGFloat maxPixels, BOOL animate, NSUInteger animationBudget, NSUInteger *costOut)
{
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    UIImage *result = nil;
    size_t count = CGImageSourceGetCount(source);
    if (count > 1 && animate) result = TBAnimatedImage(source, count, animationBudget, costOut);
    if (!result && count > 0) {
        CGFloat limit = maxPixels > 0 ? maxPixels : 1024;
        CGImageRef image = NULL;
        CGImageRef raw = CGImageSourceCreateImageAtIndex(source, 0, NULL);
        if (raw && (CGFloat)MAX(CGImageGetWidth(raw), CGImageGetHeight(raw)) > limit) {
            NSDictionary *options = @{
                (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(limit),
                (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
            };
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        } else if (raw) {
            image = TBCreateDecodedImage(raw);
            if (!image) image = CGImageRetain(raw);
        }
        if (raw) CGImageRelease(raw);
        if (image) {
            if (costOut) *costOut = CGImageGetBytesPerRow(image) * CGImageGetHeight(image);
            result = [UIImage imageWithCGImage:image scale:1.0 orientation:UIImageOrientationUp];
            CGImageRelease(image);
        }
    }
    CFRelease(source);
    return result;
}

// Comment attachments deliberately decode only a bounded first frame. The encoded file and dimensions
// are checked before ImageIO is allowed to decode, even on devices that have little free memory.
static UIImage *TBDecodeStillPreview(NSData *data, NSUInteger *costOut)
{
    if (!data.length || data.length > TBMaxPreviewFileBytes) return nil;
    const uint8_t *bytes = data.bytes;
    if (data.length >= 12 && !memcmp(bytes, "RIFF", 4) && !memcmp(bytes + 8, "WEBP", 4)) {
        int width = 0, height = 0;
        uint8_t *pixels = TBWebPPreview(bytes, data.length, &width, &height);
        if (!pixels) return nil;
        size_t cost = (size_t)width * height * 4;
        NSData *rgba = [NSData dataWithBytesNoCopy:pixels length:cost freeWhenDone:YES];
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)rgba);
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGImageRef picture = provider && space ? CGImageCreate(width, height, 8, 32, width * 4, space,
            kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast, provider, NULL, NO, kCGRenderingIntentDefault) : NULL;
        UIImage *image = picture ? [UIImage imageWithCGImage:picture] : nil;
        if (picture) CGImageRelease(picture);
        if (provider) CGDataProviderRelease(provider);
        if (space) CGColorSpaceRelease(space);
        if (image && costOut) *costOut = cost;
        return image;
    }
    NSDictionary *sourceOptions = @{(__bridge id)kCGImageSourceShouldCache: @NO};
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)sourceOptions);
    if (!source) return nil;
    UIImage *image = nil;
    CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
    NSDictionary *props = (__bridge NSDictionary *)properties;
    NSUInteger width = [props[(__bridge id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger height = [props[(__bridge id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    if (width > 0 && height > 0 && width <= 1024 && height <= 1024) {
        NSDictionary *options = @{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                                  (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @192,
                                  (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES};
        CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        if (thumb) {
            CGImageRef decoded = TBCreateDecodedImage(thumb);
            if (decoded) {
                image = [UIImage imageWithCGImage:decoded];
                if (costOut) *costOut = CGImageGetBytesPerRow(decoded) * CGImageGetHeight(decoded);
                CGImageRelease(decoded);
            }
            CGImageRelease(thumb);
        }
    }
    if (properties) CFRelease(properties);
    CFRelease(source);
    return image;
}

static int TBAppendWebPFrame(const uint8_t *pixels, int width, int height, void *context)
{
    NSMutableArray *frames = (__bridge NSMutableArray *)context;
    NSData *rgba = [NSData dataWithBytes:pixels length:(size_t)width * height * 4];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)rgba);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGImageRef picture = provider && space ? CGImageCreate(width, height, 8, 32, width * 4, space,
        kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast, provider, NULL, NO, kCGRenderingIntentDefault) : NULL;
    if (picture) {
        [frames addObject:[UIImage imageWithCGImage:picture]];
        CGImageRelease(picture);
    }
    if (provider) CGDataProviderRelease(provider);
    if (space) CGColorSpaceRelease(space);
    return picture != NULL;
}

static UIImage *TBDecodeAnimatedPreview(NSData *data, BOOL smallDevice, NSUInteger budget, NSUInteger *costOut)
{
    if (!data.length || data.length > TBMaxPreviewFileBytes) return nil;
    int maxCanvas = smallDevice ? 512 : 1024;
    int side = smallDevice ? 128 : 192, maxFrames = smallDevice ? 32 : 48;
    NSMutableArray *frames = [NSMutableArray array];
    int duration = 0;
    const uint8_t *bytes = data.bytes;
    if (data.length >= 12 && !memcmp(bytes, "RIFF", 4) && !memcmp(bytes + 8, "WEBP", 4)) {
        if (!TBWebPAnimation(bytes, data.length, maxCanvas, side, maxFrames, budget, TBAppendWebPFrame, (__bridge void *)frames, &duration)) return nil;
    } else {
        // ImageIO handles GIF disposal and compositing; sample only the selected frames at preview size.
        NSDictionary *sourceOptions = @{(__bridge id)kCGImageSourceShouldCache: @NO};
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)sourceOptions);
        if (!source) return nil;
        size_t count = CGImageSourceGetCount(source);
        BOOL valid = count >= 2 && count <= 120;
        int ends[120];
        for (size_t i = 0; valid && i < count; i++) {
            CFDictionaryRef properties = CGImageSourceCopyPropertiesAtIndex(source, i, NULL);
            NSDictionary *info = (__bridge NSDictionary *)properties;
            NSUInteger w = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
            NSUInteger h = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
            NSDictionary *gif = TBDict(info[(__bridge NSString *)kCGImagePropertyGIFDictionary]);
            double delay = [gif[(__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime] doubleValue];
            if (!isfinite(delay) || delay <= 0) delay = [gif[(__bridge NSString *)kCGImagePropertyGIFDelayTime] doubleValue];
            if (!isfinite(delay) || delay < 0.011) delay = 0.1;
            if (!w || !h || w > (NSUInteger)maxCanvas || h > (NSUInteger)maxCanvas || delay > 12) valid = NO;
            else { duration += (int)lrint(delay * 1000); ends[i] = duration; valid = duration <= 12000; }
            if (properties) CFRelease(properties);
        }
        NSUInteger samples = valid ? MIN((NSUInteger)maxFrames, MIN((NSUInteger)MAX(2, (duration + 99) / 100), budget / (side * side * 4))) : 0;
        NSDictionary *options = @{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                                  (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(side),
                                  (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES};
        size_t index = 0;
        NSUInteger previous = NSNotFound;
        for (NSUInteger sample = 0; samples >= 2 && sample < samples; sample++) {
            int time = (int)(sample * duration / samples);
            while (index + 1 < count && ends[index] <= time) index++;
            if (previous == index) { [frames addObject:frames.lastObject]; continue; }
            CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, index, (__bridge CFDictionaryRef)options);
            CGImageRef decoded = thumb ? TBCreateDecodedImage(thumb) : NULL;
            if (thumb) CGImageRelease(thumb);
            if (!decoded) { [frames removeAllObjects]; break; }
            [frames addObject:[UIImage imageWithCGImage:decoded]];
            CGImageRelease(decoded);
            previous = index;
        }
        CFRelease(source);
    }
    if (frames.count < 2) return nil;
    NSUInteger cost = 0;
    for (UIImage *frame in frames) {
        size_t bytesPerFrame = CGImageGetBytesPerRow(frame.CGImage) * CGImageGetHeight(frame.CGImage);
        if (bytesPerFrame > budget - cost) return nil;
        cost += bytesPerFrame;
    }
    if (costOut) *costOut = cost;
    return [UIImage animatedImageWithImages:frames duration:duration / 1000.0];
}

#pragma mark - Bookkeeping

@interface TBImageToken : NSObject
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) void (^completion)(UIImage *image);
@end

@implementation TBImageToken
@end

@interface TBImageJob : NSObject
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *cacheKey;
@property (nonatomic) BOOL stillPreview;
@property (nonatomic) BOOL animatedPreview;
@property (nonatomic) CGFloat maxPixels;
@property (nonatomic, strong) NSMutableArray *tokens;
@property (nonatomic) BOOL notify;      // somebody asked through -imageForURL:
@property (nonatomic) BOOL started;
@end

@implementation TBImageJob
@end

@interface TBImageLoader ()
@property (nonatomic, strong) NSCache *memory;
@property (nonatomic, strong) NSMutableDictionary *jobs;      // url -> TBImageJob
@property (nonatomic, strong) NSMutableArray *queue;          // jobs not started yet, the newest last
@property (nonatomic, strong) NSMutableDictionary *failed;    // url -> NSDate
@property (nonatomic) NSInteger running;
#if OS_OBJECT_USE_OBJC
@property (nonatomic, strong) dispatch_queue_t workQueue;
@property (nonatomic, strong) dispatch_queue_t previewQueue;
#else
@property (nonatomic, assign) dispatch_queue_t workQueue;
@property (nonatomic, assign) dispatch_queue_t previewQueue;
#endif
@property (nonatomic, copy) NSString *directory;
@end

// Avatar URLs use an explicit sNN size option. Reuse the known host and existing crop flags.
static NSString *TBAvatarURLAtSize(NSString *url, NSInteger size)
{
    NSURL *parsed = [NSURL URLWithString:url];
    NSString *host = [parsed.host lowercaseString];
    if (parsed.query.length || (![host hasSuffix:@".ggpht.com"] && ![host hasSuffix:@".googleusercontent.com"])) return url;
    NSRange options = [url rangeOfString:@"=" options:NSBackwardsSearch];
    if (options.location == NSNotFound || options.location <= [url rangeOfString:@"/" options:NSBackwardsSearch].location) return url;
    NSString *suffix = [url substringFromIndex:options.location + 1];
    if (![suffix hasPrefix:@"s"]) return url;
    NSScanner *scanner = [NSScanner scannerWithString:[suffix substringFromIndex:1]];
    NSInteger original = 0;
    if (![scanner scanInteger:&original] || original == size || original <= 0 || size <= 0) return url;
    NSString *tail = [[suffix substringFromIndex:1] substringFromIndex:scanner.scanLocation];
    if (tail.length && ![tail hasPrefix:@"-"]) return url;
    return [NSString stringWithFormat:@"%@s%ld%@", [url substringToIndex:options.location + 1], (long)size, tail];
}

@implementation TBImageLoader

+ (instancetype)shared
{
    static TBImageLoader *loader;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ loader = [[TBImageLoader alloc] init]; });
    return loader;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _memory = [[NSCache alloc] init];
        _memory.totalCostLimit = ([TBUtils physicalMemoryMB] >= 400 ? 24 : 10) * 1024 * 1024;
        _jobs = [NSMutableDictionary dictionary];
        _queue = [NSMutableArray array];
        _failed = [NSMutableDictionary dictionary];
        _animationAllowed = YES;
        _workQueue = dispatch_queue_create("com.minhtridotnet.tubie.images", DISPATCH_QUEUE_CONCURRENT);
        _previewQueue = dispatch_queue_create("com.minhtridotnet.tubie.comment-previews", DISPATCH_QUEUE_SERIAL);
        _directory = [[TBUtils cachesPath] stringByAppendingPathComponent:@"images"];
        [[NSFileManager defaultManager] createDirectoryAtPath:_directory withIntermediateDirectories:YES attributes:nil error:NULL];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(clearMemory)
                                                     name:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
#if !OS_OBJECT_USE_OBJC
    if (_workQueue) dispatch_release(_workQueue);
    if (_previewQueue) dispatch_release(_previewQueue);
#endif
}

- (NSString *)pathForURL:(NSString *)url
{
    return [self.directory stringByAppendingPathComponent:[TBUtils sha1:url]];
}

- (NSUInteger)animationBudget
{
    return ([TBUtils physicalMemoryMB] >= 400 ? 4 : 2) * 1024 * 1024;
}

#pragma mark - Lookup

- (UIImage *)cachedImageForURL:(NSString *)url
{
    return url.length ? [self.memory objectForKey:url] : nil;
}

- (BOOL)hasFailed:(NSString *)url
{
    NSDate *when = url.length ? self.failed[url] : nil;
    if (!when) return NO;
    if (-[when timeIntervalSinceNow] > TBFailureRetryInterval) {
        [self.failed removeObjectForKey:url];
        return NO;
    }
    return YES;
}

- (NSString *)cacheKeyForURL:(NSString *)url maxPixels:(CGFloat)maxPixels stillPreview:(BOOL)stillPreview animatedPreview:(BOOL)animatedPreview
{
    if (animatedPreview) return [@"animated-preview:" stringByAppendingString:url];
    if (stillPreview) return [@"preview:" stringByAppendingString:url];
    return maxPixels > 0 ? [NSString stringWithFormat:@"%.0f:%@", maxPixels, url] : url;
}

- (TBImageJob *)jobForURL:(NSString *)url maxPixels:(CGFloat)maxPixels stillPreview:(BOOL)stillPreview animatedPreview:(BOOL)animatedPreview
{
    NSString *key = [self cacheKeyForURL:url maxPixels:maxPixels stillPreview:stillPreview animatedPreview:animatedPreview];
    TBImageJob *job = self.jobs[key];
    if (!job) {
        job = [[TBImageJob alloc] init];
        job.url = url;
        job.cacheKey = key;
        job.stillPreview = stillPreview;
        job.animatedPreview = animatedPreview;
        job.maxPixels = maxPixels;
        job.tokens = [NSMutableArray array];
        self.jobs[key] = job;
        [self.queue addObject:job];
    } else if (!job.started) {
        // asked for again: to the front of the line
        [self.queue removeObjectIdenticalTo:job];
        [self.queue addObject:job];
    }
    return job;
}

- (UIImage *)imageForURL:(NSString *)url
{
    if (!url.length) return nil;
    UIImage *image = [self.memory objectForKey:url];
    if (image) return image;
    if ([self hasFailed:url]) return nil;
    TBImageJob *job = [self jobForURL:url maxPixels:0 stillPreview:NO animatedPreview:NO];
    job.notify = YES;
    [self pump];
    return nil;
}

- (id)loadImage:(NSString *)url maxPixels:(CGFloat)maxPixels completion:(void (^)(UIImage *))completion
{
    NSInteger quality = [TBSettings thumbnailQuality];
    if (quality < 2 && maxPixels > 0) {
        CGFloat cap = maxPixels <= 200 ? (quality == 0 ? 80 : 128) : (quality == 0 ? 320 : 480);
        maxPixels = MIN(maxPixels, cap);
        if (url.length && cap <= 128) url = TBAvatarURLAtSize(url, (NSInteger)maxPixels);
    }
    return [self loadImage:url maxPixels:maxPixels stillPreview:NO animatedPreview:NO completion:completion];
}

- (id)loadArtwork:(NSString *)url maxPixels:(CGFloat)maxPixels completion:(void (^)(UIImage *))completion
{
    return [self loadImage:url maxPixels:maxPixels stillPreview:NO animatedPreview:NO completion:completion];
}

- (id)loadStillPreview:(NSString *)url completion:(void (^)(UIImage *))completion
{
    return [self loadImage:url maxPixels:192 stillPreview:YES animatedPreview:NO completion:completion];
}

- (id)loadAnimatedPreview:(NSString *)url completion:(void (^)(UIImage *))completion
{
    return [self loadImage:url maxPixels:192 stillPreview:YES animatedPreview:YES completion:completion];
}

- (id)loadImage:(NSString *)url maxPixels:(CGFloat)maxPixels stillPreview:(BOOL)stillPreview animatedPreview:(BOOL)animatedPreview completion:(void (^)(UIImage *))completion
{
    if (!url.length) {
        if (completion) completion(nil);
        return nil;
    }
    NSString *key = [self cacheKeyForURL:url maxPixels:maxPixels stillPreview:stillPreview animatedPreview:animatedPreview];
    UIImage *image = [self.memory objectForKey:key];
    if (image || [self hasFailed:key]) {
        if (completion) completion(image);
        return nil;
    }
    TBImageJob *job = [self jobForURL:url maxPixels:maxPixels stillPreview:stillPreview animatedPreview:animatedPreview];
    TBImageToken *token = [[TBImageToken alloc] init];
    token.url = key;
    token.completion = completion;
    [job.tokens addObject:token];
    [self pump];
    return token;
}

- (void)cancelToken:(id)token
{
    if (![token isKindOfClass:[TBImageToken class]]) return;
    TBImageToken *t = token;
    t.completion = nil;
    TBImageJob *job = t.url ? self.jobs[t.url] : nil;
    if (!job) return;
    [job.tokens removeObjectIdenticalTo:t];
    if (!job.started && !job.notify && job.tokens.count == 0) {
        [self.queue removeObjectIdenticalTo:job];
        [self.jobs removeObjectForKey:job.cacheKey];
    }
}

#pragma mark - Loading

- (void)pump
{
    while (self.running < TBMaxConcurrentLoads && self.queue.count) {
        TBImageJob *job = [self.queue lastObject];
        [self.queue removeLastObject];
        job.started = YES;
        self.running++;
        [self startJob:job];
    }
}

- (void)startJob:(TBImageJob *)job
{
    NSString *path = [self pathForURL:job.stillPreview ? job.cacheKey : job.url];
    CGFloat maxPixels = job.maxPixels;
    BOOL animate = self.animationAllowed;
    NSUInteger budget = [self animationBudget];
    BOOL smallDevice = [TBUtils physicalMemoryMB] < 400;
    dispatch_async(job.stillPreview ? self.previewQueue : self.workQueue, ^{
        @autoreleasepool {
            NSData *data = [NSData dataWithContentsOfFile:path];
            NSUInteger cost = 0;
            UIImage *image = job.animatedPreview ? TBDecodeAnimatedPreview(data, smallDevice, budget, &cost) : nil;
            if (!image) image = job.stillPreview ? TBDecodeStillPreview(data, &cost) : TBDecodeImage(data, maxPixels, animate, budget, &cost);
            if (image) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self finishJob:job image:image cost:cost]; });
                return;
            }
            if (data) [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];   // (unreadable: fetched again)
            dispatch_async(dispatch_get_main_queue(), ^{ [self downloadJob:job path:path]; });
        }
    });
}

- (void)downloadJob:(TBImageJob *)job path:(NSString *)path
{
    [self downloadJob:job path:path allowRange:YES];
}

- (void)downloadJob:(TBImageJob *)job path:(NSString *)path allowRange:(BOOL)allowRange
{
    if (job.stillPreview && !job.tokens.count) { [self finishJob:job image:nil cost:0]; return; }
    CGFloat maxPixels = job.maxPixels;
    BOOL animate = self.animationAllowed;
    NSUInteger budget = [self animationBudget];
    BOOL smallDevice = [TBUtils physicalMemoryMB] < 400;
    BOOL webpPreview = job.stillPreview && [[[[NSURL URLWithString:job.url] pathExtension] lowercaseString] isEqualToString:@"webp"];
    NSMutableDictionary *headers = [@{ @"Accept": @"image/png,image/gif,image/jpeg,image/*;q=0.8,*/*;q=0.5" } mutableCopy];
    if (webpPreview) {
        headers[@"Accept"] = @"image/webp,image/*;q=0.8";
        if (allowRange) headers[@"Range"] = [NSString stringWithFormat:@"bytes=0-%lu", (unsigned long)(TBMaxPreviewFileBytes - 1)];
    }
    TBHTTPCompletion completion = ^(NSInteger status, NSData *body, NSDictionary *responseHeaders, NSError *error) {
        if (webpPreview && allowRange && job.tokens.count && (status == 400 || status == 403 || status == 416)) {
            [self downloadJob:job path:path allowRange:NO];
            return;
        }
        NSUInteger limit = job.stillPreview ? TBMaxPreviewFileBytes : TBMaxImageFileBytes;
        if (error || (status != 200 && !(webpPreview && status == 206)) || body.length == 0 || body.length > limit || (job.stillPreview && !job.tokens.count)) {
            [self finishJob:job image:nil cost:0];
            return;
        }
        dispatch_async(job.stillPreview ? self.previewQueue : self.workQueue, ^{
            @autoreleasepool {
                NSUInteger cost = 0;
                UIImage *image = job.animatedPreview ? TBDecodeAnimatedPreview(body, smallDevice, budget, &cost) : nil;
                if (!image) image = job.stillPreview ? TBDecodeStillPreview(body, &cost) : TBDecodeImage(body, maxPixels, animate, budget, &cost);
                if (image && (!job.animatedPreview || image.images.count > 1)) {
                    [(job.stillPreview && !job.animatedPreview ? UIImagePNGRepresentation(image) : body) writeToFile:path atomically:YES];
                }
                dispatch_async(dispatch_get_main_queue(), ^{ [self finishJob:job image:image cost:cost]; });
            }
        });
    };
    if (job.stillPreview) [TBHTTP get:job.url headers:headers maximumBytes:TBMaxPreviewFileBytes completion:completion];
    else [TBHTTP get:job.url headers:headers completion:completion];
}

- (void)finishJob:(TBImageJob *)job image:(UIImage *)image cost:(NSUInteger)cost
{
    self.running--;
    if (self.jobs[job.cacheKey] == job) [self.jobs removeObjectForKey:job.cacheKey];
    if (image && (!job.animatedPreview || job.tokens.count)) {
        [self.memory setObject:image forKey:job.cacheKey cost:MAX(cost, (NSUInteger)1024)];
        [self.failed removeObjectForKey:job.cacheKey];
    } else {
        if (!job.stillPreview || job.tokens.count) self.failed[job.cacheKey] = [NSDate date];
    }
    for (TBImageToken *token in [job.tokens copy]) {
        void (^completion)(UIImage *) = token.completion;
        token.completion = nil;
        if (completion) completion(image);
    }
    if (job.notify) {
        [[NSNotificationCenter defaultCenter] postNotificationName:TBImageDidLoadNotification object:self userInfo:@{ @"url": job.url }];
    }
    [self pump];
}

#pragma mark - Housekeeping

- (void)clearMemory
{
    [self.memory removeAllObjects];
}

- (void)clearDiskWithCompletion:(dispatch_block_t)completion
{
    [self clearMemory];
    [self.failed removeAllObjects];
    NSString *dir = self.directory;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        NSFileManager *fm = [[NSFileManager alloc] init];
        [fm removeItemAtPath:dir error:NULL];
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
    });
}

- (void)diskUsage:(void (^)(unsigned long long))completion
{
    NSString *dir = self.directory;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        NSFileManager *fm = [[NSFileManager alloc] init];
        unsigned long long total = 0;
        for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
            total += [[fm attributesOfItemAtPath:[dir stringByAppendingPathComponent:name] error:NULL] fileSize];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(total); });
    });
}

- (void)pruneDisk
{
    NSString *dir = self.directory;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0), ^{
        @autoreleasepool {
            NSFileManager *fm = [[NSFileManager alloc] init];
            NSMutableArray *files = [NSMutableArray array];   // @[date, size, path]
            unsigned long long total = 0;
            NSDate *now = [NSDate date];
            NSUInteger removed = 0;
            for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
                NSString *path = [dir stringByAppendingPathComponent:name];
                NSDictionary *attributes = [fm attributesOfItemAtPath:path error:NULL];
                NSDate *modified = [attributes fileModificationDate] ?: now;
                if ([now timeIntervalSinceDate:modified] > TBDiskMaxAge) {
                    [fm removeItemAtPath:path error:NULL];
                    removed++;
                    continue;
                }
                total += [attributes fileSize];
                [files addObject:@[modified, @([attributes fileSize]), path]];
            }
            if (total > TBDiskMaxBytes) {
                [files sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) { return [a[0] compare:b[0]]; }];
                for (NSArray *f in files) {
                    if (total <= TBDiskMaxBytes * 3 / 4) break;
                    [fm removeItemAtPath:f[2] error:NULL];
                    total -= MIN(total, [f[1] unsignedLongLongValue]);
                    removed++;
                }
            }
            if (removed) TBLog(@"Image cache: %lu old files removed, %@ kept", (unsigned long)removed, [TBUtils formatFileSize:total]);
        }
    });
}

@end

#pragma mark - Image view

@interface TBImageView ()
@property (nonatomic, copy, readwrite) NSString *imageURL;
@property (nonatomic, strong) id token;
@end

@implementation TBImageView

- (void)dealloc
{
    if (_token) [[TBImageLoader shared] cancelToken:_token];
}

- (void)setImageURL:(NSString *)url placeholder:(UIImage *)placeholder
{
    [self setImageURL:url fallback:nil placeholder:placeholder];
}

- (void)setImageURL:(NSString *)url fallback:(NSString *)fallback placeholder:(UIImage *)placeholder
{
    TBImageLoader *loader = [TBImageLoader shared];
    if (self.token) {
        [loader cancelToken:self.token];
        self.token = nil;
    }
    if (!url.length) { url = fallback; fallback = nil; }
    if (self.channelArtwork && url.length && self.maxPixels <= 160 && !fallback) {
        NSString *sized = TBAvatarURLAtSize(url, (NSInteger)self.maxPixels);
        if (![sized isEqualToString:url]) { fallback = url; url = sized; }
    }
    if ([fallback isEqualToString:url]) fallback = nil;
    self.imageURL = url;
    if (!url.length) {
        self.image = placeholder;
        return;
    }
    self.image = placeholder;
    __weak TBImageView *weakSelf = self;
    NSString *expected = [url copy];
    __block BOOL answered = NO;
    void (^completion)(UIImage *) = ^(UIImage *image) {
        answered = YES;
        TBImageView *view = weakSelf;
        if (!view || ![view.imageURL isEqualToString:expected]) return;
        view.token = nil;
        if (image) view.image = image;
        else if (fallback.length) [view setImageURL:fallback fallback:view.channelArtwork ? fallback : nil placeholder:placeholder];
    };
    id token = self.channelArtwork ? [loader loadArtwork:url maxPixels:self.maxPixels completion:completion] :
        [loader loadImage:url maxPixels:self.maxPixels completion:completion];
    if (!answered) self.token = token;
}

@end
