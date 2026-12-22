// Networkless fixture for the actual playlist rewriter and proxy registry.
#import <Foundation/Foundation.h>
#import "TBMediaProxy.h"
#include <limits.h>

@interface TBMediaProxy (PlaylistTests)
- (NSString *)rewritePlaylist:(NSString *)text baseURL:(NSURL *)base viaDirectory:(BOOL)directory ;
- (NSString *)rewritePlaylist:(NSString *)text baseURL:(NSURL *)base viaDirectory:(BOOL)directory userAgent:(NSString *)userAgent;
- (void)serveTarget:(NSString *)target method:(NSString *)method headers:(NSDictionary *)headers to:(int)fd;
@end

@interface TBTestProxy : TBMediaProxy
@property (nonatomic, strong) NSURL *observedURL;
@property (nonatomic, strong) NSDictionary *observedHeaders;
@property (nonatomic) NSTimeInterval observedRecordingDuration;
@end
@implementation TBTestProxy
- (void)relayURL:(NSURL *)url method:(NSString *)method headers:(NSDictionary *)headers viaDirectory:(BOOL)directory label:(NSString *)label expectedType:(NSString *)expectedType recordingDuration:(NSTimeInterval)duration to:(int)fd {
    self.observedURL = url;
    self.observedHeaders = headers;
    self.observedRecordingDuration = duration;
}
@end

static NSString *LocalTarget(NSString *value) {
    NSURL *u = [NSURL URLWithString:value];
    NSCAssert([u.host isEqualToString:@"127.0.0.1"], @"All playable references must stay in the local proxy");
    return u.query.length ? [u.path stringByAppendingFormat:@"?%@", u.query] : u.path;
}
static void Resolve(TBTestProxy *p, NSString *local, NSString *expected) {
    p.observedURL = nil;
    [p serveTarget:LocalTarget(local) method:@"GET" headers:@{} to:-1];
    NSCAssert([p.observedURL.absoluteString isEqualToString:expected], @"%@ != %@", p.observedURL, expected);
}

int main(void) {
    @autoreleasepool {
        TBTestProxy *p = [[TBTestProxy alloc] init];
        // Registration requires a started state; no socket is created or used.
        [p setValue:@(INT_MAX) forKey:@"listenFD"];
        [p setValue:@8080 forKey:@"port"];
        [p setValue:@"fixture" forKey:@"secret"];
        NSURL *old = [NSURL URLWithString:@"https://old.example/original/master.m3u8"];
        [p proxyURLForURL:old];
        NSURL *base = [NSURL URLWithString:@"https://cdn.example/new/manifest?token=one"];
        NSString *input = @"#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\n#EXTINF:6,\nsegment.ts?token=two\nplaylist.m3u8\nhttps://other.example/seg.ts\n";
        NSString *output = [p rewritePlaylist:input baseURL:base viaDirectory:YES userAgent:@"fixture-client"];
        NSCAssert([output rangeOfString:@"#EXT-X-MAP:"].location != NSNotFound, @"Initialization segment tag must survive");
        NSMutableArray *media = [NSMutableArray array];
        NSRegularExpression *uri = [NSRegularExpression regularExpressionWithPattern:@"URI=\"([^\"]+)\"" options:0 error:NULL];
        for (NSString *line in [output componentsSeparatedByString:@"\n"]) {
            if ([line hasPrefix:@"#EXT-X-KEY:"] || [line hasPrefix:@"#EXT-X-MAP:"]) {
                NSTextCheckingResult *m = [uri firstMatchInString:line options:0 range:NSMakeRange(0,line.length)];
                NSCAssert(m != nil, @"URI attribute must survive");
                NSString *expected = [line hasPrefix:@"#EXT-X-KEY:"] ? @"https://cdn.example/new/key.bin" : @"https://cdn.example/new/init.mp4";
                Resolve(p,[line substringWithRange:[m rangeAtIndex:1]],expected);
                
            } else if (line.length && ![line hasPrefix:@"#"]) [media addObject:line];
        }
        NSCAssert(media.count == 3, @"All media URLs must survive");
        Resolve(p,media[0],@"https://cdn.example/new/segment.ts?token=two");
        
        Resolve(p,media[1],@"https://cdn.example/new/playlist.m3u8");
        Resolve(p,media[2],@"https://other.example/seg.ts");
        NSCAssert([p.observedHeaders[@"user-agent"] isEqualToString:@"fixture-client"], @"Nested media must inherit the registered User-Agent");
        NSString *first = [p proxyURLForMP4URL:old userAgent:@"first-client"];
        NSString *second = [p proxyURLForMP4URL:old userAgent:@"second-client"];
        NSCAssert(![first isEqualToString:second], @"Different media clients must not share a proxy entry");
        Resolve(p,first,old.absoluteString);
        NSCAssert([p.observedHeaders[@"user-agent"] isEqualToString:@"first-client"], @"MP4 fetch must keep its own User-Agent");
        Resolve(p,second,old.absoluteString);
        NSCAssert([p.observedHeaders[@"user-agent"] isEqualToString:@"second-client"], @"Second MP4 fetch must keep its own User-Agent");
        NSString *archive = [p proxyURLForRecordingPlaylist:base userAgent:@"fixture-client" duration:3600];
        NSCAssert(![archive isEqualToString:[p proxyURLForURL:base userAgent:@"fixture-client"]], @"Archive validation must have its own proxy entry");
        Resolve(p,archive,base.absoluteString);
        NSCAssert(p.observedRecordingDuration == 3600, @"Validate a completed recording even when the URL lacks an extension");
        NSString *segment = [[archive stringByDeletingLastPathComponent] stringByAppendingString:@"/segment.ts"];
        Resolve(p,segment,@"https://cdn.example/new/segment.ts");
        NSCAssert(p.observedRecordingDuration == 0, @"Segment requests do not use playlist validation");
        
        
        [p setValue:@(-1) forKey:@"listenFD"];
        NSLog(@"PASS: playlist redirect base, nested playlist, init segment and local URI mapping");
    }
    return 0;
}
