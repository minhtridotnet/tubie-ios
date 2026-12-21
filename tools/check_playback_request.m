#import <Foundation/Foundation.h>
#import "TBPlaybackRequest.h"
#import "TBInnertube.h"

// Exercise the real playback coordinator after its initiating stack has returned. Only the network
// and playback-format helpers are replaced; even cancelled requests can deliver a late callback.
@interface TBHTTPTask ()
@property (atomic) BOOL isCancelled;
@end
@implementation TBHTTPTask
- (void)cancel
{
    if (self.isCancelled) return;
    self.isCancelled = YES;
    dispatch_block_t block = self.cancelBlock;
    self.cancelBlock = nil;
    if (block) block();
}
@end

static NSMutableArray *pending;
static NSMutableArray *issued;
static NSMutableDictionary *playerInfos;
static NSDictionary *resolverReply;
static NSInteger headStatus;
static BOOL synchronousFirstPlayer;

static TBHTTPTask *Enqueue(NSString *label, dispatch_block_t callback)
{
    TBHTTPTask *task = [[TBHTTPTask alloc] init];
    [issued addObject:@{ @"label": label, @"task": task }];
    [pending addObject:[callback copy]];
    return task;
}

static void Deliver(void)
{
    NSCAssert(pending.count, @"Expected another request");
    dispatch_block_t callback = pending[0];
    [pending removeObjectAtIndex:0];
    @autoreleasepool { callback(); }
}

static void Reset(void)
{
    NSCAssert(!pending.count, @"Previous fixture must have completed");
    pending = [NSMutableArray array];
    issued = [NSMutableArray array];
    playerInfos = [NSMutableDictionary dictionary];
    resolverReply = nil;
    headStatus = 200;
    synchronousFirstPlayer = NO;
}

@implementation TBInnertube
+ (TBHTTPTask *)player:(NSString *)videoId client:(TBClient)client completion:(void (^)(TBPlayerInfo *, NSError *))completion
{
    TBPlayerInfo *info = playerInfos[@(client)];
    NSString *label = [NSString stringWithFormat:@"player:%ld", (long)client];
    if (synchronousFirstPlayer && !issued.count) {
        TBHTTPTask *task = [[TBHTTPTask alloc] init];
        [issued addObject:@{ @"label": label, @"task": task }];
        completion(info, nil);
        return task;
    }
    return Enqueue(label, ^{ completion(info, nil); });
}
@end

@implementation TBHTTP
+ (TBHTTPTask *)request:(NSString *)method url:(NSString *)url headers:(NSDictionary *)headers body:(NSData *)body retries:(NSInteger)retries completion:(TBHTTPCompletion)completion
{
    if ([method isEqualToString:@"HEAD"]) {
        NSCAssert([headers[@"User-Agent"] isEqualToString:@"fixture-agent"], @"MP4 probe keeps client User-Agent");
        NSInteger status = headStatus;
        return Enqueue(@"HEAD", ^{ completion(status, nil, nil, nil); });
    }
    NSData *data = resolverReply ? [NSJSONSerialization dataWithJSONObject:resolverReply options:0 error:NULL] : nil;
    return Enqueue(@"resolver", ^{ completion(data ? 200 : 404, data, nil, nil); });
}
@end

@implementation TBPlayback
+ (TBHTTPTask *)fetchMaster:(NSString *)url userAgent:(NSString *)agent completion:(void (^)(NSArray *, NSArray *, NSError *))completion
{
    BOOL success = [url hasSuffix:@"good.m3u8"];
    return Enqueue(@"HLS", ^{ completion(success ? @[@"variant"] : @[], @[], nil); });
}
+ (NSArray *)remuxVariantsForInfo:(TBPlayerInfo *)info { return @[]; }
+ (BOOL)patchDashFormatsIn:(TBPlayerInfo *)info withResolverFormats:(NSDictionary *)formats { return NO; }
+ (NSError *)errorForInfo:(TBPlayerInfo *)info { return [NSError errorWithDomain:@"fixture" code:1 userInfo:nil]; }
+ (NSError *)noMP4Error { return [NSError errorWithDomain:@"fixture" code:2 userInfo:nil]; }
+ (NSError *)badPlaylistError { return [NSError errorWithDomain:@"fixture" code:3 userInfo:nil]; }
@end

static TBPlayerInfo *Info(NSString *progressive, NSString *hls)
{
    TBPlayerInfo *info = [[TBPlayerInfo alloc] init];
    info.status = @"OK";
    info.progressiveURL = progressive;
    info.progressiveHeight = progressive.length ? 360 : 0;
    info.hlsManifestURL = hls;
    info.mediaUserAgent = @"fixture-agent";
    return info;
}

int main(void)
{
    @autoreleasepool {
        NSArray *clients = [TBPlayerClient playbackClients];
        Reset();
        TBPlayerInfo *first = Info(nil, nil);
        first.title = @"Metadata from first client";
        playerInfos[clients[0]] = first;
        playerInfos[clients[1]] = Info(@"https://media.example/mp4", @"https://media.example/bad.m3u8");
        playerInfos[clients[2]] = Info(nil, @"https://media.example/good.m3u8");
        headStatus = 403;
        __block NSUInteger completions = 0;
        TBHTTPTask *outer;
        @autoreleasepool {
            outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
                completions++;
                NSCAssert(!error && source.variants.count == 1, @"A refused MP4 and bad HLS must fall through to the next client");
                NSCAssert([source.info.title isEqualToString:@"Metadata from first client"], @"Earlier metadata must survive fallback");
            }];
        }
        while (pending.count) Deliver();
        NSCAssert(completions == 1 && !outer.cancelBlock, @"Finish exactly once and release the cancellation closure");

        Reset();
        synchronousFirstPlayer = YES;
        playerInfos[clients[1]] = Info(@"https://media.example/mp4", nil);
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:nil preferProgressive:NO mp4Only:NO forceResolver:NO completion:^(TBPlaybackSource *source, NSError *error) {
            NSCAssert(NO, @"Cancelled work must never complete");
        }];
        NSCAssert(issued.count == 2, @"Second client must start after synchronous failure");
        TBHTTPTask *active = issued[1][@"task"];
        [outer cancel];
        NSCAssert(active.isCancelled, @"Cancel the active request even after synchronous completion of the first");
        Deliver(); // force a stale callback after cancellation
        NSCAssert(issued.count == 2 && !pending.count, @"Late callbacks must not restart playback");

        Reset();
        resolverReply = @{@"id": @"test", @"playUrl": @"https://media.example/resolved", @"playHeight": @360};
        completions = 0;
        outer = [TBPlaybackRequest startVideo:@"test" clients:clients resolverURL:@"http://resolver.example/resolve" preferProgressive:YES mp4Only:YES forceResolver:YES completion:^(TBPlaybackSource *source, NSError *error) {
            completions++;
            NSCAssert(!error && source.progressiveURL.length, @"Resolver-only MP4 path must still work");
        }];
        Deliver();
        NSCAssert(completions == 1 && !outer.cancelBlock && !pending.count, @"Resolver completion must release request ownership");
        NSLog(@"Playback request lifetime, fallback, and cancellation fixtures passed");
    }
    return 0;
}
