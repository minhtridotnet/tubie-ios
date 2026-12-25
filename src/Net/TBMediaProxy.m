#import "TBPlaybackLog.h"
#import <QuartzCore/QuartzCore.h>
#import "TBMediaProxy.h"
#import "TBMediaSelection.h"
#import "TBHTTPRequest.h"
#import "TBRemux.h"
#import "TBSettings.h"
#import "TBCommon.h"

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <poll.h>
#include <limits.h>
#include <stdio.h>

static const NSUInteger TBProxyMaxFileEntries = 16384;     // (a live stream or multi-hour VOD playlist registers every segment it lists)
static const NSUInteger TBProxyMaxPlaylistEntries = 512;
static const int TBProxyMaxRedirects = 6;

typedef NS_ENUM(NSInteger, TBProxyEntryKind) {
    TBProxyEntryFile = 0,       // /<secret>/u/<id>/<name>: one absolute URL
    TBProxyEntrySegments,       // one opaque ID for a complete set of absolute segment URLs
    TBProxyEntryDirectory,      // /<secret>/d/<id>/<path>: a playlist and whatever it names relative to itself
    TBProxyEntryText,           // /<secret>/t/<id>/<name>: a playlist written by the app
    TBProxyEntryDash,           // /<secret>/x/<id>/playlist.m3u8 and <n>.ts|.aac: an adaptive MP4 file, remuxed
};

@interface TBProxyEntry : NSObject
@property (nonatomic) TBProxyEntryKind kind;
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, strong) NSArray *segments;
@property (nonatomic, copy) NSString *mediaUserAgent;
@property (nonatomic, copy) NSString *registryKey;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) TBDashFormat *dash;
@property (nonatomic, strong) TBDashIndex *index;     // read on the first request (under @synchronized (entry))
@property (nonatomic, copy) NSString *indexError;
@property (nonatomic) NSTimeInterval recordingDuration;
@property (nonatomic) BOOL recordingPrepared;
@end

@implementation TBProxyEntry
@end

typedef struct {
    TBMediaSpan span;
    BOOL audio;
} TBTimedSegment;

@interface TBBufferTracker : NSObject
- (void)record:(TBTimedSegment)segment;
- (double)ahead:(double)position separateAudio:(BOOL)separate;
@end

@implementation TBBufferTracker {
    TBBufferWindow _video, _audio;
}

- (void)record:(TBTimedSegment)segment
{
    @synchronized (self) {
        TBRecordSpan(segment.audio ? &_audio : &_video, segment.span);
    }
}

- (double)ahead:(double)position separateAudio:(BOOL)separate
{
    @synchronized (self) {
        double video = TBWindowAhead(&_video, position);
        if (!separate) return video;
        double audio = TBWindowAhead(&_audio, position);
        return isfinite(video) && isfinite(audio) ? MIN(video, audio) : NAN;
    }
}
@end

// Each transfer keeps its original meter so a late response cannot pollute a new video.
@interface TBMediaMeter : NSObject
- (void)begin;
- (void)receive:(NSUInteger)length;
- (void)end;
- (TBMediaTraffic)snapshot;
@end

@implementation TBMediaMeter {
    TBMediaTraffic _traffic;
    NSUInteger _active;
    NSTimeInterval _started;
}

- (void)begin
{
    @synchronized (self) {
        if (_active++ == 0) _started = CACurrentMediaTime();
    }
}

- (void)receive:(NSUInteger)length
{
    @synchronized (self) { _traffic.bytes += length; }
}

- (void)end
{
    @synchronized (self) {
        if (--_active == 0) _traffic.activeSeconds += CACurrentMediaTime() - _started;
    }
}

- (TBMediaTraffic)snapshot
{
    @synchronized (self) {
        TBMediaTraffic result = _traffic;
        if (_active) result.activeSeconds += CACurrentMediaTime() - _started;
        return result;
    }
}
@end

@interface TBMediaProxy ()
@property (atomic, strong) TBMediaMeter *meter;
@property (atomic, strong) TBBufferTracker *bufferTracker;
@property (atomic, strong) NSCache *segmentTimes;
@property (atomic, strong) NSMutableDictionary *playlistTracks;
@property (nonatomic) NSUInteger trafficEpoch;
@property (atomic) int listenFD;
@property (atomic) uint16_t port;
@property (atomic, copy) NSString *secret;
@property (atomic) NSUInteger generation;
@property (atomic) BOOL adBreakActive;
@property (atomic) NSTimeInterval lastRequestTime;
@property (nonatomic, strong) NSMutableDictionary *entries;     // id -> TBProxyEntry
@property (nonatomic, strong) NSMutableDictionary *idsByURL;    // "u:"/"d:" + absolute URL -> id
@property (nonatomic, strong) NSMutableArray *fileOrder;        // ids of file entries, oldest first
@property (nonatomic, strong) NSMutableArray *playlistOrder;    // ids of directory and text entries, oldest first
@property (nonatomic) NSUInteger nextId;
@property (nonatomic, strong) NSCache *segmentCache;
@property (nonatomic, strong) NSCache *playlistCache;
@property (nonatomic, strong) NSMutableArray *segmentOrder;
@property (nonatomic, strong) NSMutableDictionary *servedCounts;   // content type -> @(requests)
@property (nonatomic, strong) NSMutableDictionary *servedBytes;    // content type -> @(bytes)
- (TBProxyEntry *)dashEntryForFormat:(TBDashFormat *)format identifier:(NSString **)identifier;
@end

static NSString * const TBProxyPlaylistName = @"playlist.m3u8";

static BOOL TBSendAll(int fd, const void *bytes, size_t length)
{
    const char *p = bytes;
    while (length > 0) {
        ssize_t n = send(fd, p, length, 0);
        if (n < 0) { if (errno == EINTR) continue; return NO; }
        if (n == 0) return NO;
        p += n;
        length -= (size_t)n;
    }
    return YES;
}

static BOOL TBSendString(int fd, NSString *s)
{
    NSData *d = [s dataUsingEncoding:NSISOLatin1StringEncoding allowLossyConversion:YES];
    return TBSendAll(fd, d.bytes, d.length);
}

static NSString *TBReasonPhrase(NSInteger status)
{
    switch (status) {
        case 200: return @"OK";
        case 206: return @"Partial Content";
        case 304: return @"Not Modified";
        case 403: return @"Forbidden";
        case 404: return @"Not Found";
        case 416: return @"Range Not Satisfiable";
        case 502: return @"Bad Gateway";
        default: return @"Status";
    }
}

static void TBSendStatus(int fd, NSInteger status)
{
    TBSendString(fd, [NSString stringWithFormat:@"HTTP/1.1 %ld %@\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", (long)status, TBReasonPhrase(status)]);
}

// What the player should take the file for: YouTube's servers call every segment "application/octet-stream" and
// their URLs carry no file extension, so the first bytes decide (MPEG-TS starts with 0x47, the packed AAC of the
// sound renditions with an ID3 tag or an ADTS sync word, MP4 with "ftyp").
static NSString *TBContentTypeForPath(NSString *path, NSString *upstream, NSData *firstBytes)
{
    // (the bytes first: YouTube's sound segments are called ".ts" too, and they are packed AAC, not transport streams)
    if (firstBytes.length >= 8) {
        const unsigned char *b = firstBytes.bytes;
        if (b[0] == 0x47 && (firstBytes.length < 189 || b[188] == 0x47)) return @"video/MP2T";
        if (b[0] == 'I' && b[1] == 'D' && b[2] == '3') return @"audio/aac";
        if (b[0] == 0xFF && (b[1] & 0xF6) == 0xF0) return @"audio/aac";
        if (b[4] == 'f' && b[5] == 't' && b[6] == 'y' && b[7] == 'p') return @"video/mp4";
    }
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqualToString:@"ts"]) return @"video/MP2T";
    if ([ext isEqualToString:@"mp4"] || [ext isEqualToString:@"m4v"]) return @"video/mp4";
    if ([ext isEqualToString:@"m4s"]) return @"video/iso.segment";
    if ([ext isEqualToString:@"aac"]) return @"audio/aac";
    if ([ext isEqualToString:@"m3u8"]) return @"application/vnd.apple.mpegurl";
    if (upstream.length && [upstream rangeOfString:@"octet-stream"].location == NSNotFound) return upstream;
    return @"application/octet-stream";
}

// The response head for the player: the headers of the file (the length only when the body is passed as it came)
static NSString *TBResponseHead(NSInteger status, NSDictionary *headers, NSString *contentType, BOOL keepLength)
{
    NSMutableString *s = [NSMutableString stringWithFormat:@"HTTP/1.1 %ld %@\r\n", (long)status, TBReasonPhrase(status)];
    if (contentType.length) [s appendFormat:@"Content-Type: %@\r\n", contentType];
    NSArray *names = @[@[@"content-length", @"Content-Length"], @[@"content-range", @"Content-Range"],
                       @[@"accept-ranges", @"Accept-Ranges"], @[@"last-modified", @"Last-Modified"], @[@"etag", @"ETag"]];
    for (NSArray *n in names) {
        NSString *v = headers[n[0]];
        if (!v.length || ([n[0] isEqualToString:@"content-length"] && !keepLength)) continue;
        [s appendFormat:@"%@: %@\r\n", n[1], v];
    }
    [s appendString:@"Connection: close\r\n\r\n"];
    return s;
}

@implementation TBMediaProxy

+ (instancetype)shared
{
    static TBMediaProxy *proxy;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        proxy = [[TBMediaProxy alloc] init];
        [proxy ensureRunning];
    });
    return proxy;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        self.segmentCache=[[NSCache alloc] init];self.segmentCache.totalCostLimit=6*1024*1024;self.segmentCache.countLimit=8;
        _playlistCache = [[NSCache alloc] init];
        _playlistCache.totalCostLimit = 12 * 1024 * 1024;
        _playlistCache.countLimit = 4;
        _segmentOrder = [NSMutableArray array];
        _meter = [[TBMediaMeter alloc] init];
        _listenFD = -1;
        _entries = [NSMutableDictionary dictionary];
        _idsByURL = [NSMutableDictionary dictionary];
        _fileOrder = [NSMutableArray array];
        _playlistOrder = [NSMutableArray array];
        _servedCounts = [NSMutableDictionary dictionary];
        _servedBytes = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)countServed:(NSString *)contentType bytes:(NSUInteger)bytes
{
    NSString *key = contentType.length ? contentType : @"?";
    @synchronized (self.servedCounts) {
        if (bytes == 0) self.servedCounts[key] = @([self.servedCounts[key] unsignedIntegerValue] + 1);
        else self.servedBytes[key] = @([self.servedBytes[key] unsignedLongLongValue] + bytes);
    }
}

- (NSString *)statsDescription
{
    NSMutableArray *parts = [NSMutableArray array];
    @synchronized (self.servedCounts) {
        for (NSString *key in [[self.servedCounts allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            [parts addObject:[NSString stringWithFormat:@"%@: %@ (%.1f MB)", key, self.servedCounts[key], [self.servedBytes[key] unsignedLongLongValue] / 1048576.0]];
        }
    }
    return parts.count ? [parts componentsJoinedByString:@", "] : @"nothing served yet";
}

#pragma mark - Server

// Whether something still answers on the port (a socket the system reclaimed refuses the connection)
static BOOL TBProxyPortAnswers(uint16_t port)
{
    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd < 0) return NO;
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    BOOL ok = NO;
    int rc = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (rc == 0) {
        ok = YES;
    } else if (errno == EINPROGRESS) {
        struct pollfd pfd = { fd, POLLOUT, 0 };
        if (poll(&pfd, 1, 300) > 0) {
            int soerr = 0;
            socklen_t len = sizeof(soerr);
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &len);
            ok = soerr == 0;
        }
    }
    close(fd);
    return ok;
}

- (BOOL)ensureRunning
{
    @synchronized (self) {
        if (self.listenFD >= 0) {
            if (TBProxyPortAnswers(self.port)) return YES;
            TBPlaybackLog(@"Media proxy: port %u does not answer any more, starting again", self.port);
            close(self.listenFD);   // (the accept thread of that socket ends with the error this gives it)
            self.listenFD = -1;
        }
        return [self startServer];
    }
}

// (with the lock held)
- (BOOL)startServer
{
    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd < 0) { TBPlaybackLog(@"Media proxy: no socket (%d)", errno); return NO; }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_port = 0;   // (any free port)
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t length = sizeof(addr);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(fd, 32) != 0 || getsockname(fd, (struct sockaddr *)&addr, &length) != 0) {
        TBPlaybackLog(@"Media proxy: cannot listen (%d)", errno);
        close(fd);
        return NO;
    }
    NSMutableString *secret = [NSMutableString string];
    for (int i = 0; i < 4; i++) [secret appendFormat:@"%08x", arc4random()];
    self.secret = secret;
    self.port = ntohs(addr.sin_port);
    self.listenFD = fd;
    self.generation = self.generation + 1;
    [self.entries removeAllObjects];
    [self.idsByURL removeAllObjects];
    [self.fileOrder removeAllObjects];
    [self.playlistOrder removeAllObjects];
    [self.segmentOrder removeAllObjects];
    [NSThread detachNewThreadSelector:@selector(acceptLoop:) toTarget:self withObject:@(fd)];
    TBPlaybackLog(@"Media proxy listening on 127.0.0.1:%u", self.port);
    return YES;
}

- (void)acceptLoop:(NSNumber *)socketNumber
{
    @autoreleasepool { [[NSThread currentThread] setName:@"TBMediaProxy"]; }
    int listenFD = socketNumber.intValue;
    int failures = 0;
    for (;;) {
        @autoreleasepool {
            int c = accept(listenFD, NULL, NULL);
            if (c < 0) {
                int err = errno;
                if (err == EINTR) continue;
                if (self.listenFD != listenFD) return;   // closed by ensureRunning: another socket took over
                if (++failures < 6) { usleep(100000); continue; }
                TBPlaybackLog(@"Media proxy: accept keeps failing (%d), the listening socket is given up", err);
                @synchronized (self) {
                    if (self.listenFD == listenFD) {
                        close(listenFD);
                        self.listenFD = -1;
                    }
                }
                return;
            }
            failures = 0;
            int on = 1;
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
            [NSThread detachNewThreadSelector:@selector(serveConnection:) toTarget:self withObject:@(c)];
        }
    }
}

#pragma mark - Entries

// (with the lock held)
- (NSString *)addEntry:(TBProxyEntry *)entry key:(NSString *)key
{
    NSString *ident = [NSString stringWithFormat:@"%lu", (unsigned long)++self.nextId];
    entry.registryKey = key;
    self.entries[ident] = entry;
    if (key) self.idsByURL[key] = ident;
    NSMutableArray *order = entry.kind == TBProxyEntryFile ? self.fileOrder : self.playlistOrder;
    NSUInteger limit = entry.kind == TBProxyEntryFile ? TBProxyMaxFileEntries : TBProxyMaxPlaylistEntries;
    if (entry.kind == TBProxyEntrySegments) { order = self.segmentOrder; limit = 8; }
    [order addObject:ident];
    while (order.count > limit) {
        NSString *old = order[0];
        TBProxyEntry *e = self.entries[old];
        if (e.registryKey && [self.idsByURL[e.registryKey] isEqualToString:old]) {
            [self.idsByURL removeObjectForKey:e.registryKey];
        }
        [self.entries removeObjectForKey:old];
        [order removeObjectAtIndex:0];
    }
    return ident;
}

- (NSString *)proxyURLForURL:(NSURL *)url
{
    return [self proxyURLForURL:url userAgent:nil];
}

- (NSString *)proxyURLForURL:(NSURL *)url userAgent:(NSString *)userAgent
{
    return [self proxyURLForURL:url asPlaylist:[[url.path lowercaseString] hasSuffix:@".m3u8"] userAgent:userAgent];
}

- (NSString *)proxyURLForURL:(NSURL *)url asPlaylist:(BOOL)playlist userAgent:(NSString *)userAgent
{
    return [self proxyURLForURL:url asPlaylist:playlist userAgent:userAgent recordingDuration:0];
}

- (void)cachePlaylist:(NSString *)text forURL:(NSString *)url baseURL:(NSURL *)base userAgent:(NSString *)agent
{
    if (!text.length || !base || !url.length) return;
    NSString *key = [NSString stringWithFormat:@"%@\n%@", url, agent ?: @""];
    NSDictionary *record = @{@"text": text, @"base": base, @"time": [NSDate date]};
    [self.playlistCache setObject:record forKey:key cost:text.length * 2];
}

- (NSString *)proxyURLForRecordingPlaylist:(NSURL *)url userAgent:(NSString *)userAgent duration:(NSTimeInterval)duration
{
    return [self proxyURLForURL:url asPlaylist:YES userAgent:userAgent recordingDuration:duration];
}

- (NSString *)proxyURLForURL:(NSURL *)url asPlaylist:(BOOL)playlist userAgent:(NSString *)userAgent recordingDuration:(NSTimeInterval)duration
{
    NSString *absolute = url.absoluteString;
    if (!absolute.length || !url.host.length) return nil;
    if (userAgent.length && [userAgent rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location != NSNotFound) userAgent = nil;
    @synchronized (self) {
        if (self.listenFD < 0) return nil;
        NSString *key = [(playlist ? @"d:" : @"u:") stringByAppendingString:absolute];
        if (userAgent.length) key = [key stringByAppendingFormat:@"\n%@", userAgent];
        if (duration > 0) key = [key stringByAppendingFormat:@"\narchive:%.6f", duration];
        NSString *ident = self.idsByURL[key];
        if (!ident) {
            TBProxyEntry *entry = [[TBProxyEntry alloc] init];
            entry.kind = playlist ? TBProxyEntryDirectory : TBProxyEntryFile;
            entry.url = url;
            entry.mediaUserAgent = userAgent;
            entry.recordingDuration = duration;
            ident = [self addEntry:entry key:key];
        }
        if (playlist) {
            return [NSString stringWithFormat:@"http://127.0.0.1:%u/%@/d/%@/%@", self.port, self.secret, ident, TBProxyPlaylistName];
        }
        // (the extension tells the player the kind of file; the names themselves are hundreds of characters long)
        NSString *ext = [[url.path pathExtension] lowercaseString];
        NSCharacterSet *other = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
        if (!ext.length || ext.length > 5 || [ext rangeOfCharacterFromSet:other].location != NSNotFound) ext = @"bin";
        return [NSString stringWithFormat:@"http://127.0.0.1:%u/%@/u/%@/file.%@", self.port, self.secret, ident, ext];
    }
}

- (NSString *)proxyURLForMP4URL:(NSURL *)url
{
    return [self proxyURLForMP4URL:url userAgent:nil];
}

- (NSString *)proxyURLForMP4URL:(NSURL *)url userAgent:(NSString *)userAgent
{
    NSString *proxied = [self proxyURLForURL:url asPlaylist:NO userAgent:userAgent];
    return [[proxied stringByDeletingPathExtension] stringByAppendingPathExtension:@"mp4"];
}

- (NSString *)proxyURLForPlaylistText:(NSString *)text
{
    if (!text.length) return nil;
    @synchronized (self) {
        if (self.listenFD < 0) return nil;
        TBProxyEntry *entry = [[TBProxyEntry alloc] init];
        entry.kind = TBProxyEntryText;
        entry.text = text;
        NSString *ident = [self addEntry:entry key:nil];
        return [NSString stringWithFormat:@"http://127.0.0.1:%u/%@/t/%@/master.m3u8", self.port, self.secret, ident];
    }
}

- (NSString *)proxyURLForDashFormat:(TBDashFormat *)format
{
    if (!format.url.length) return nil;
    NSString *result = nil;
    TBProxyEntry *toWarm = nil;
    @synchronized (self) {
        if (self.listenFD < 0) return nil;
        NSString *ident = nil;
        TBProxyEntry *entry = [self dashEntryForFormat:format identifier:&ident];
        if (!entry) return nil;
        if (!entry.index) toWarm = entry;
        result = [NSString stringWithFormat:@"http://127.0.0.1:%u/%@/x/%@/%@", self.port, self.secret, ident, TBProxyPlaylistName];
    }
    if (toWarm) {
        __weak TBMediaProxy *weakSelf = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
            [weakSelf indexForEntry:toWarm error:NULL];
        });
    }
    return result;
}

// Called under the registry lock, also by the recording preflight so the player reuses the same index.
- (TBProxyEntry *)dashEntryForFormat:(TBDashFormat *)format identifier:(NSString **)identifier
{
    if (!format.url.length || self.listenFD < 0) return nil;
    NSString *key = [@"x:" stringByAppendingString:format.url];
    if (format.recordingDuration > 0) key = [key stringByAppendingFormat:@"\narchive:%.6f", format.recordingDuration];
    for (NSString *name in format.httpHeaders) {
        if ([[name lowercaseString] isEqualToString:@"user-agent"]) {
            key = [key stringByAppendingFormat:@"\n%@", format.httpHeaders[name]];
            break;
        }
    }
    NSString *ident = self.idsByURL[key];
    TBProxyEntry *entry = ident ? self.entries[ident] : nil;
    if (!entry) {
        entry = [[TBProxyEntry alloc] init];
        entry.kind = TBProxyEntryDash;
        entry.url = [NSURL URLWithString:format.url];
        entry.dash = format;
        ident = [self addEntry:entry key:key];
    }
    if (identifier) *identifier = ident;
    return entry;
}

- (TBMediaTraffic)mediaTraffic
{
    @synchronized (self) {
        TBMediaTraffic result = [self.meter snapshot];
        result.epoch = self.trafficEpoch;
        return result;
    }
}

- (void)registerPlaylist:(NSString *)url audio:(BOOL)audio
{
    if (!url.length) return;
    @synchronized (self) { self.playlistTracks[url] = @(audio); }
}

- (void)resetBufferEstimate
{
    self.bufferTracker = [[TBBufferTracker alloc] init];
}

- (double)estimatedBufferAt:(double)position separateAudio:(BOOL)separateAudio
{
    return [self.bufferTracker ahead:position separateAudio:separateAudio];
}

- (void)resetPlaybackState
{
    @synchronized (self) {
        self.meter = [[TBMediaMeter alloc] init];
        self.trafficEpoch++;
        [self resetBufferEstimate];
        self.segmentTimes = [[NSCache alloc] init];
        self.segmentTimes.countLimit = 16384;
        self.segmentTimes.totalCostLimit = 2 * 1024 * 1024;
        self.playlistTracks = [NSMutableDictionary dictionary];
    }
    self.adBreakActive = NO;
}

#pragma mark - Connections

- (void)serveConnection:(NSNumber *)socketNumber
{
    @autoreleasepool {
        int fd = socketNumber.intValue;
        [[NSThread currentThread] setName:@"TBMediaProxy connection"];
        struct timeval tv = { 30, 0 };
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        NSMutableData *buffer = [NSMutableData data];
        NSData *blank = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
        NSRange end = NSMakeRange(NSNotFound, 0);
        char chunk[4096];
        while (buffer.length < 32768) {
            ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
            if (n <= 0) break;
            [buffer appendBytes:chunk length:(NSUInteger)n];
            end = [buffer rangeOfData:blank options:0 range:NSMakeRange(0, buffer.length)];
            if (end.location != NSNotFound) break;
        }
        if (end.location == NSNotFound) { close(fd); return; }
        NSString *head = [[NSString alloc] initWithData:[buffer subdataWithRange:NSMakeRange(0, end.location)] encoding:NSISOLatin1StringEncoding] ?: @"";
        NSArray *lines = [head componentsSeparatedByString:@"\r\n"];
        NSArray *requestLine = [lines.firstObject componentsSeparatedByString:@" "];
        NSString *method = requestLine.count >= 2 ? [requestLine[0] uppercaseString] : nil;
        NSMutableDictionary *headers = [NSMutableDictionary dictionary];
        for (NSUInteger i = 1; i < lines.count; i++) {
            NSRange colon = [lines[i] rangeOfString:@":"];
            if (colon.location == NSNotFound) continue;
            headers[[[lines[i] substringToIndex:colon.location] lowercaseString]] =
                [[lines[i] substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
        if (requestLine.count < 2 || !([method isEqualToString:@"GET"] || [method isEqualToString:@"HEAD"])) {
            TBSendStatus(fd, 404);
            close(fd);
            return;
        }
        self.lastRequestTime = [NSDate timeIntervalSinceReferenceDate];
        [self serveTarget:requestLine[1] method:method headers:headers to:fd];
        close(fd);
    }
}

// "/<secret>/<kind>/<id>/<rest>"
- (void)serveTarget:(NSString *)target method:(NSString *)method headers:(NSDictionary *)headers to:(int)fd
{
    NSArray *parts = [target componentsSeparatedByString:@"/"];
    if (parts.count < 5 || ![parts[1] isEqualToString:self.secret]) { [self countServed:@"HTTP 404" bytes:0]; TBSendStatus(fd, 404); return; }
    NSString *kind = parts[2];
    NSString *rest = [[parts subarrayWithRange:NSMakeRange(4, parts.count - 4)] componentsJoinedByString:@"/"];
    TBProxyEntry *entry;
    @synchronized (self) { entry = self.entries[parts[3]]; }
    if (self.logRequests) {
        NSString *range = headers[@"range"];
        TBPlaybackLog(@"Proxy %@ %@%@ -> %@", method, kind,
              range.length ? [NSString stringWithFormat:@" [%@]", range] : @"", entry ? (entry.url.host ?: @"text") : @"unknown entry");
    }
    if (!entry) { [self countServed:@"HTTP 404" bytes:0]; TBSendStatus(fd, 404); return; }

    if (entry.kind == TBProxyEntryText && [kind isEqualToString:@"t"]) {
        [self sendPlaylist:entry.text method:method to:fd];
        return;
    }
    NSString *label = [NSString stringWithFormat:@"%@/%@", kind, parts[3]];
    // The registered media client supplies the User-Agent; only the player's byte-range headers are relayed.
    NSMutableDictionary *relayHeaders = [headers mutableCopy];
    [relayHeaders removeObjectForKey:@"user-agent"];
    if (entry.mediaUserAgent.length) relayHeaders[@"user-agent"] = entry.mediaUserAgent;
    if (entry.kind == TBProxyEntryFile && [kind isEqualToString:@"u"]) {
        NSString *expectedType = [rest isEqualToString:@"file.mp4"] ? @"video/mp4" : nil;
        [self relayURL:entry.url method:method headers:relayHeaders viaDirectory:NO label:label expectedType:expectedType recordingDuration:0 to:fd];
        return;
    }
    if (entry.kind == TBProxyEntryDash && [kind isEqualToString:@"x"]) {
        NSRange query = [rest rangeOfString:@"?"];
        [self serveDash:entry name:query.location != NSNotFound ? [rest substringToIndex:query.location] : rest method:method label:label to:fd];
        return;
    }
    if (entry.kind == TBProxyEntrySegments && [kind isEqualToString:@"s"]) {
        NSString *number = [rest stringByDeletingPathExtension];
        NSScanner *scanner = [NSScanner scannerWithString:number];
        long long index = -1;
        if (![scanner scanLongLong:&index] || !scanner.isAtEnd || index < 0 || index >= (long long)entry.segments.count) {
            TBSendStatus(fd, 404);
            return;
        }
        NSURL *url = [NSURL URLWithString:entry.segments[(NSUInteger)index]];
        if (!url.host.length) { TBSendStatus(fd, 404); return; }
        [self relayURL:url method:method headers:relayHeaders viaDirectory:NO label:label expectedType:nil recordingDuration:0 to:fd];
        return;
    }
    if (entry.kind == TBProxyEntryDirectory && [kind isEqualToString:@"d"]) {
        NSURL *url = entry.url;
        NSString *name = rest;
        NSRange query = [name rangeOfString:@"?"];
        if (query.location != NSNotFound) name = [name substringToIndex:query.location];
        if (![name isEqualToString:TBProxyPlaylistName]) {
            // something the playlist names relative to itself
            if (!rest.length || [rest hasPrefix:@"/"] || [rest rangeOfString:@".."].location != NSNotFound) { TBSendStatus(fd, 404); return; }
            url = [[NSURL URLWithString:rest relativeToURL:entry.url] absoluteURL];
            if (!url.host.length) { TBSendStatus(fd, 404); return; }
        }
        NSTimeInterval duration = [name isEqualToString:TBProxyPlaylistName] ? entry.recordingDuration : 0;
        [self relayURL:url method:method headers:relayHeaders viaDirectory:YES label:label expectedType:nil recordingDuration:duration to:fd];
        return;
    }
    [self countServed:@"HTTP 404" bytes:0];
    TBSendStatus(fd, 404);
}

- (void)sendPlaylist:(NSString *)text method:(NSString *)method to:(int)fd
{
    NSData *body = [text dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    NSString *head = [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: %lu\r\n"
                                                 "Cache-Control: no-cache\r\nConnection: close\r\n\r\n", (unsigned long)body.length];
    [self countServed:@"playlist" bytes:0];
    if (TBSendString(fd, head) && ![method isEqualToString:@"HEAD"]) {
        TBSendAll(fd, body.bytes, body.length);
        [self countServed:@"playlist" bytes:body.length];
    }
}

// One request of the player, through the app's network layer, on this thread: redirects followed here, the body
// passed on as it comes (a player that lets go ends the request), a playlist rewritten first.
- (void)relayURL:(NSURL *)startURL method:(NSString *)method headers:(NSDictionary *)playerHeaders
             viaDirectory:(BOOL)viaDirectory label:(NSString *)label expectedType:(NSString *)expectedType recordingDuration:(NSTimeInterval)recordingDuration to:(int)fd
{
    NSURL *url = startURL;
    TBBufferTracker *tracker = self.bufferTracker;
    NSData *timing = [self.segmentTimes objectForKey:startURL.absoluteString];
    NSNumber *track;
    @synchronized (self) { track = self.playlistTracks[startURL.absoluteString]; }
    if (recordingDuration > 0) {
        NSString *key = [NSString stringWithFormat:@"%@\n%@", startURL.absoluteString, playerHeaders[@"user-agent"] ?: @""];
        NSDictionary *cached = [self.playlistCache objectForKey:key];
        if (cached && [[cached objectForKey:@"time"] timeIntervalSinceNow] > -60 &&
            [TBMediaSelection duration:[TBMediaSelection completedPlaylistDuration:cached[@"text"]] coversRecording:recordingDuration]) {
            if (![method isEqualToString:@"HEAD"]) [self.playlistCache removeObjectForKey:key];
            NSString *rewritten = [self rewritePlaylist:cached[@"text"] baseURL:cached[@"base"] track:track viaDirectory:YES userAgent:playerHeaders[@"user-agent"]];
            [self sendPlaylist:rewritten method:method to:fd];
            TBPlaybackLog(@"Proxy: reused validated playlist (%lu bytes)", (unsigned long)[cached[@"text"] length]);
            return;
        }
    }
    for (int hop = 0; hop < TBProxyMaxRedirects; hop++) {
        BOOL playlistByName = recordingDuration > 0 || [[url.path lowercaseString] hasSuffix:@".m3u8"];
        NSMutableDictionary *h = [NSMutableDictionary dictionary];
        h[@"Accept"] = @"*/*";
        if ([playerHeaders[@"user-agent"] length]) h[@"User-Agent"] = playerHeaders[@"user-agent"];
        if (!playlistByName) {
            if (playerHeaders[@"range"]) h[@"Range"] = playerHeaders[@"range"];
            if (playerHeaders[@"if-range"]) h[@"If-Range"] = playerHeaders[@"if-range"];
        }
        TBHTTPRequest *r = [[TBHTTPRequest alloc] initWithMethod:recordingDuration > 0 ? @"GET" : method URL:url];
        r.headers = h;
        r.verifyTLS = [TBSettings verifyTLS];
        r.highPriority = YES;   // (never behind image downloads)
        r.noCompression = !playlistByName;
        r.connectTimeout = 15;
        r.readTimeout = 30;
        __block NSURL *redirect = nil;
        __block BOOL playlist = NO, headSent = NO, broken = NO;
        __block NSInteger playlistStatus = 200;
        __block NSInteger pendingStatus = 200;
        __block NSDictionary *pendingHeaders = nil;
        __block BOOL pendingKeepLength = YES;
        __block NSString *servedType = nil;
        __block NSUInteger sentBytes = 0;
        TBMediaMeter *meter = [method isEqualToString:@"GET"] && !playlistByName ? self.meter : nil;
        __block BOOL measuring = NO;
        NSMutableData *collected = [NSMutableData data];
        NSURL *current = url;
        __weak TBHTTPRequest *weakRequest = r;
        __weak TBMediaProxy *weakSelf = self;
        r.onHeaders = ^(NSInteger status, NSDictionary *hdrs) {
            NSString *location = hdrs[@"location"];
            if (status >= 300 && status < 400 && status != 304 && location.length) {
                redirect = [[NSURL URLWithString:location relativeToURL:current] absoluteURL];
                return;
            }
            NSString *type = [hdrs[@"content-type"] lowercaseString] ?: @"";
            if (weakSelf.logRequests && expectedType) {
                TBPlaybackLog(@"Proxy MP4 range: status %ld, Content-Range %@, Content-Length %@",
                      (long)status, hdrs[@"content-range"] ?: @"-", hdrs[@"content-length"] ?: @"-");
            }
            playlist = status < 300 && (playlistByName || [type rangeOfString:@"mpegurl"].location != NSNotFound);
            if (playlist) { playlistStatus = status; return; }
            NSString *encoding = [hdrs[@"content-encoding"] lowercaseString] ?: @"";
            BOOL keepLength = !encoding.length || [encoding isEqualToString:@"identity"];
            if (status < 300 && status != 204) {
                // the type comes from the first bytes: the head waits for them (they follow right away)
                if (meter) {
                    [meter begin];
                    measuring = YES;
                }
                pendingStatus = status;
                pendingHeaders = hdrs;
                pendingKeepLength = keepLength;
                return;
            }
            headSent = YES;
            NSString *contentType = status < 300 ? (expectedType ?: TBContentTypeForPath(current.path, hdrs[@"content-type"], nil)) : hdrs[@"content-type"];
            servedType = status < 300 ? contentType : [NSString stringWithFormat:@"HTTP %ld", (long)status];
            [weakSelf countServed:servedType bytes:0];
            if (!TBSendString(fd, TBResponseHead(status, hdrs, contentType, keepLength))) { broken = YES; [weakRequest cancel]; }
        };
        r.onData = ^(NSData *data) {
            if (redirect || broken) return;
            if (playlist) {
                if (data.length > 8 * 1024 * 1024 - collected.length) {
                    broken = YES;
                    [weakRequest cancel];
                    TBSendStatus(fd, 502);
                    TBPlaybackLog(@"Proxy: playlist exceeds the 8 MiB limit");
                } else [collected appendData:data];
                return;
            }
            if ([method isEqualToString:@"HEAD"]) return;
            if (measuring) [meter receive:data.length];
            if (!headSent && pendingHeaders) {
                headSent = YES;
                NSString *contentType = expectedType ?: TBContentTypeForPath(current.path, pendingHeaders[@"content-type"], data);
                servedType = contentType;
                [weakSelf countServed:servedType bytes:0];
                if (!TBSendString(fd, TBResponseHead(pendingStatus, pendingHeaders, contentType, pendingKeepLength))) { broken = YES; [weakRequest cancel]; return; }
            }
            if (!TBSendAll(fd, data.bytes, data.length)) { broken = YES; [weakRequest cancel]; return; }
            sentBytes += data.length;
            [weakSelf countServed:servedType bytes:data.length];
        };
        __block NSError *failure = nil;
        r.onComplete = ^(NSError *error) { failure = error; };
        [r runSynchronously];
        if (measuring) [meter end];
        if (self.logRequests && !playlist && !redirect) {
            TBPlaybackLog(@"Proxy %@ done: %@, %lu bytes%@%@", label, servedType ?: @"no head", (unsigned long)sentBytes, broken ? @", player let go" : @"",
                  failure ? [NSString stringWithFormat:@", %@", failure.localizedDescription] : @"");
        }
        if (broken) return;
        if (!headSent && pendingHeaders && !redirect) {
            // an empty body (or a HEAD request): the head goes out as it is
            headSent = YES;
            NSString *contentType = expectedType ?: TBContentTypeForPath(current.path, pendingHeaders[@"content-type"], nil);
            TBSendString(fd, TBResponseHead(pendingStatus, pendingHeaders, contentType, pendingKeepLength));
        }
        if (redirect.host.length) { url = redirect; continue; }
        if (playlist) {
            if (failure) { TBPlaybackLog(@"Media proxy: playlist %@ failed: %@", url.host, failure.localizedDescription); [self countServed:@"HTTP 502" bytes:0]; TBSendStatus(fd, 502); return; }
            NSString *text = [[NSString alloc] initWithData:collected encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:collected encoding:NSISOLatin1StringEncoding] ?: @"";
            if (recordingDuration > 0 && ![TBMediaSelection duration:[TBMediaSelection completedPlaylistDuration:text] coversRecording:recordingDuration]) {
                TBPlaybackLog(@"Media proxy: refusing an incomplete broadcast recording from %@", url.host);
                [self countServed:@"HTTP 502" bytes:0];
                TBSendStatus(fd, 502);
                return;
            }
            if ([UIDevice currentDevice].systemVersion.integerValue < 10 && ![TBMediaSelection legacyPlaylistIsCompatible:text baseURL:url]) {
                TBPlaybackLog(@"Media proxy: refusing an incompatible legacy HLS playlist from %@", url.host);
                [self countServed:@"HTTP 415" bytes:0];
                TBSendStatus(fd, 415);
                return;
            }
            if (recordingDuration > 0 && [UIDevice currentDevice].systemVersion.integerValue < 10) {
                text = [TBMediaSelection legacyRecordingPlaylist:text baseURL:url];
                if (!text) { [self countServed:@"HTTP 415" bytes:0]; TBSendStatus(fd, 415); return; }
            }
            NSString *rewritten = [self rewritePlaylist:text baseURL:url track:track viaDirectory:viaDirectory userAgent:playerHeaders[@"user-agent"]];
            if (self.logRequests) TBPlaybackLog(@"Proxy playlist from %@: %lu bytes, status %ld, %lu lines", url.host, (unsigned long)collected.length, (long)playlistStatus, (unsigned long)[rewritten componentsSeparatedByString:@"\n"].count);
            [self sendPlaylist:rewritten method:method to:fd];
            return;
        }
        if (timing && !failure && pendingStatus == 200 && sentBytes &&
            (!pendingHeaders[@"content-length"] || [pendingHeaders[@"content-length"] longLongValue] == (long long)sentBytes)) {
            TBTimedSegment segment;
            [timing getBytes:&segment length:sizeof(segment)];
            [tracker record:segment];
        }
        if (!headSent) {
            if (failure) TBPlaybackLog(@"Media proxy: %@ failed: %@", url.host, failure.localizedDescription);
            [self countServed:@"HTTP 502" bytes:0];
            TBSendStatus(fd, 502);
        } else if (self.logRequests && failure) {
            TBPlaybackLog(@"Proxy: %@ broke off: %@", url.host, failure.localizedDescription);
        }
        return;
    }
    [self countServed:@"HTTP 502" bytes:0];
    TBSendStatus(fd, 502);
}

#pragma mark - Adaptive MP4 files

// A byte range of the file, fetched on this thread (YouTube's servers redirect to another host now and then)
- (NSData *)fetchRangeOf:(NSString *)url start:(long long)start end:(long long)end headers:(NSDictionary *)headers allowShort:(BOOL)allowShort verifyRange:(BOOL)verifyRange meter:(TBMediaMeter *)meter error:(NSString **)error
{
    if (start<0 || end<start || end-start>=16LL*1024*1024) { if(error)*error=@"invalid byte range";return nil; }
    long long wanted=end-start+1;
    NSString *lastError=nil;
    for (int attempt=0;attempt<3;attempt++) {
        if (attempt>0) usleep((useconds_t)(150000*attempt));
        NSURL *current=[NSURL URLWithString:url];
        BOOL retryable=NO;
        for (int hop=0;hop<TBProxyMaxRedirects && current;hop++) {
            TBHTTPRequest *r=[[TBHTTPRequest alloc] initWithMethod:@"GET" URL:current];
            NSMutableDictionary *requestHeaders=[headers mutableCopy] ?: [NSMutableDictionary dictionary];
            requestHeaders[@"Accept"]=@"*/*";requestHeaders[@"Range"]=[NSString stringWithFormat:@"bytes=%lld-%lld",start,end];
            r.headers=requestHeaders;r.verifyTLS=[TBSettings verifyTLS];r.highPriority=YES;r.noCompression=YES;r.connectTimeout=15;r.readTimeout=30;
            __block NSError *failure=nil;__block BOOL prefixComplete=NO,ignoredRange=NO,tooLarge=NO;
            NSMutableData *body=[NSMutableData data];__weak TBHTTPRequest *weakRequest=r;
            r.onHeaders=^(NSInteger status,NSDictionary *responseHeaders) {
                if (status==200 && start>0) { ignoredRange=YES;[weakRequest cancel]; }
            };
            r.onData=^(NSData *data) {
                if (weakRequest.statusCode>=300) return;
                NSUInteger remaining=(NSUInteger)MAX(0,wanted-(long long)body.length);
                [meter receive:MIN(remaining, data.length)];
                [body appendData:data.length<=remaining ? data : [data subdataWithRange:NSMakeRange(0,remaining)]];
                if (data.length>remaining) {
                    if (weakRequest.statusCode==200 && start==0) prefixComplete=YES;else tooLarge=YES;
                    [weakRequest cancel];
                }
            };
            r.onComplete=^(NSError *e) { failure=e; };
            [meter begin];
            [r runSynchronously];
            [meter end];
            if (ignoredRange) { if(error)*error=@"the media server ignored a byte range";return nil; }
            if (tooLarge) { if(error)*error=@"the media server exceeded its byte range";return nil; }
            if (failure && !prefixComplete) { lastError=failure.localizedDescription;retryable=YES;break; }
            NSInteger status=r.statusCode;
            if (status>=300 && status<400 && status!=304) {
                NSString *location=r.responseHeaders[@"location"];
                current=location.length ? [[NSURL URLWithString:location relativeToURL:current] absoluteURL] : nil;
                if (!current.host.length) { if(error)*error=@"redirect without a location";return nil; }
                continue;
            }
            if (status>=500 || status==429 || status==0) { lastError=[NSString stringWithFormat:@"HTTP %ld",(long)status];retryable=YES;break; }
            if (status!=206 && status!=200) { if(error)*error=[NSString stringWithFormat:@"HTTP %ld",(long)status];return nil; }
            if (status == 206 && verifyRange) {
                NSString *range = [r.responseHeaders[@"content-range"] lowercaseString];
                long long first = -1, last = -1;
                if (!range.length || sscanf([range UTF8String], "bytes %lld-%lld/", &first, &last) != 2 || first != start || last < first || last > end || last - first + 1 != (long long)body.length) {
                    if (error) *error = @"incorrect media Content-Range";
                    return nil;
                }
            }
            if (body.length==0 || ((long long)body.length<wanted && !allowShort)) {
                lastError=[NSString stringWithFormat:@"short answer (%lu of %lld bytes)",(unsigned long)body.length,wanted];
                retryable=YES;
                break;
            }
            return body;
        }
        if (!retryable) {
            if(error)*error=@"too many redirects";
            return nil;
        }
    }
    if(error)*error=lastError ?: @"byte range request failed";
    return nil;
}

// The file's index, read once (a failed attempt is tried again on the next request)
- (TBDashIndex *)indexForEntry:(TBProxyEntry *)entry error:(NSString **)error
{
    @synchronized (entry) {
        if (entry.index) return entry.index;
        NSString *problem = nil;
        TBDashIndex *index=nil;
        NSTimeInterval started = [NSDate timeIntervalSinceReferenceDate];
        long long probeEnd=entry.dash.indexEnd>0 ? entry.dash.indexEnd : 65535;
        for (int attempt=0;attempt<3;attempt++) {
            if (entry.dash.contentLength>0) probeEnd=MIN(probeEnd,entry.dash.contentLength-1);
            TBDashFormat *format = entry.dash;
            BOOL split = format.initStart == 0 && format.initEnd > 0 && format.initEnd < 1024 * 1024 &&
                         format.indexStart > format.initEnd + 1 && format.indexEnd > format.indexStart &&
                         format.indexEnd <= 2000000 && format.indexEnd == probeEnd;
            NSData *head = [self fetchRangeOf:format.url start:0 end:split ? format.initEnd : probeEnd headers:format.httpHeaders allowShort:!split verifyRange:format.recordingDuration > 0 meter:nil error:&problem];
            if (split && head) {
                NSData *sidx = [self fetchRangeOf:format.url start:format.indexStart end:format.indexEnd headers:format.httpHeaders allowShort:NO verifyRange:YES meter:nil error:&problem];
                if (sidx) index = [TBDashIndex indexWithInitialization:head indexData:sidx offset:format.indexStart format:format error:&problem];
            } else if (head) index = [TBDashIndex indexWithData:head format:format error:&problem];
            if (index || !head || entry.dash.indexEnd>0 || head.length<(NSUInteger)(probeEnd+1)) break;
            probeEnd=MIN(1048575, (probeEnd+1)*4-1);
        }
        if (index && entry.dash.recordingDuration > 0 && ![index coversRecordingDuration:entry.dash.recordingDuration]) {
            problem = @"incomplete recording index";
            index = nil;
        }
        if (index && entry.dash.recordingDuration > 55) {
            // Some native media URLs have a full index but refuse ranges beyond the opening minute.
            // Check access to the last fragment before the player starts the recording.
            TBDashFragment *last = index.fragments.lastObject;
            long long tail = last.offset;
            long long probeSize = MIN(1024LL, last.size);
            if (![self fetchRangeOf:entry.dash.url start:tail end:tail + probeSize - 1 headers:entry.dash.httpHeaders allowShort:NO verifyRange:YES meter:nil error:&problem]) index = nil;
        }
        if (!index) {
            entry.indexError = problem ?: @"unreadable index";
            TBPlaybackLog(@"Remux: the index of itag %ld could not be read: %@", (long)entry.dash.itag, entry.indexError);
            if (error) *error = entry.indexError;
            return nil;
        }
        TBPlaybackLog(@"Remux: itag %ld (%@) has %lu fragments, timescale %u%@", (long)entry.dash.itag, entry.dash.codecs, (unsigned long)index.fragments.count, index.timescale,
              index.editOffset ? [NSString stringWithFormat:@", edit %lld", index.editOffset] : @"");
        TBPlaybackLog(@"Remux index and range verification: %.2f s", [NSDate timeIntervalSinceReferenceDate] - started);
        entry.index = index;
        return index;
    }
}

- (NSData *)convertedFragmentForEntry:(TBProxyEntry *)entry index:(TBDashIndex *)index number:(NSUInteger)number meter:(TBMediaMeter *)meter error:(NSString **)error
{
    NSString *key = [NSString stringWithFormat:@"%@:%lu", entry.registryKey ?: entry.dash.url, (unsigned long)number];
    NSData *converted = [self.segmentCache objectForKey:key];
    if (converted) return converted;
    TBDashFragment *fragment = index.fragments[number];
    if (fragment.size <= 0 || fragment.offset < 0 || fragment.offset > LLONG_MAX - fragment.size) {
        if (error) *error = @"invalid fragment range";
        return nil;
    }
    NSTimeInterval started = [NSDate timeIntervalSinceReferenceDate];
    NSData *raw = [self fetchRangeOf:entry.dash.url start:fragment.offset end:fragment.offset + fragment.size - 1 headers:entry.dash.httpHeaders allowShort:NO verifyRange:entry.dash.recordingDuration > 0 meter:meter error:error];
    if (!raw) return nil;
    NSTimeInterval fetched = [NSDate timeIntervalSinceReferenceDate];
    converted = entry.dash.isAudio ? [index packedAudioForFragment:number data:raw error:error] : [index transportStreamForFragment:number data:raw error:error];
    if (converted.length) {
        [self.segmentCache setObject:converted forKey:key cost:converted.length];
        if (self.logRequests || number == 0) TBPlaybackLog(@"Remux itag %ld fragment %lu: %lu -> %lu bytes, fetch %.2f s, convert %.2f s", (long)entry.dash.itag, (unsigned long)number,
                                    (unsigned long)raw.length, (unsigned long)converted.length, fetched - started, [NSDate timeIntervalSinceReferenceDate] - fetched);
    }
    return converted;
}

- (BOOL)prepareRecordingDashFormat:(TBDashFormat *)format error:(NSString **)error
{
    TBProxyEntry *entry;
    @synchronized (self) { entry = [self dashEntryForFormat:format identifier:NULL]; }
    if (!entry) { if (error) *error = @"media proxy unavailable"; return NO; }
    @synchronized (entry) {
        if (entry.recordingPrepared) return YES;
        TBDashIndex *index = [self indexForEntry:entry error:error];
        if (!index) return NO;
        TBDashFragment *first = index.fragments.firstObject;
        if (!first || first.size > 8 * 1024 * 1024) { if (error) *error = @"first recording fragment too large"; return NO; }
        NSData *converted = [self convertedFragmentForEntry:entry index:index number:0 meter:nil error:error];
        if (!converted.length) return NO;
        entry.recordingPrepared = YES;
        return YES;
    }
}

// "playlist.m3u8" or "<n>.ts" / "<n>.aac"
- (void)serveDash:(TBProxyEntry *)entry name:(NSString *)name method:(NSString *)method label:(NSString *)label to:(int)fd
{
    NSString *problem = nil;
    TBDashIndex *index = [self indexForEntry:entry error:&problem];
    if (!index) { [self countServed:@"HTTP 502" bytes:0]; TBSendStatus(fd, 502); return; }
    if ([name isEqualToString:TBProxyPlaylistName]) {
        if (entry.dash.recordingDuration > 0 && ![self prepareRecordingDashFormat:entry.dash error:&problem]) {
            TBPlaybackLog(@"Recording itag %ld first fragment unavailable: %@", (long)entry.dash.itag, problem);
            [self countServed:@"HTTP 502" bytes:0]; TBSendStatus(fd, 502); return;
        }
        [self sendPlaylist:[index mediaPlaylist] method:method to:fd];
        return;
    }
    NSInteger n = [[name stringByDeletingPathExtension] integerValue];
    BOOL numeric = [[name stringByDeletingPathExtension] rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound;
    if (!numeric || n < 0 || (NSUInteger)n >= index.fragments.count) { [self countServed:@"HTTP 404" bytes:0]; TBSendStatus(fd, 404); return; }
    TBMediaMeter *meter = [method isEqualToString:@"GET"] ? self.meter : nil;
    TBBufferTracker *tracker = self.bufferTracker;
    NSData *converted = [self convertedFragmentForEntry:entry index:index number:(NSUInteger)n meter:meter error:&problem];
    if (!converted.length) {
        TBPlaybackLog(@"Remux: fragment %ld of itag %ld could not be served: %@", (long)n, (long)entry.dash.itag, problem);
        [self countServed:@"HTTP 502" bytes:0]; TBSendStatus(fd, 502); return;
    }
    NSString *type = entry.dash.isAudio ? @"audio/aac" : @"video/MP2T";
    [self countServed:type bytes:0];
    NSString *head = [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\nContent-Type: %@\r\nContent-Length: %lu\r\nAccept-Ranges: none\r\nConnection: close\r\n\r\n", type, (unsigned long)converted.length];
    if (TBSendString(fd, head) && ![method isEqualToString:@"HEAD"]) {
        if (TBSendAll(fd, converted.bytes, converted.length)) {
            [self countServed:type bytes:converted.length];
            TBDashFragment *fragment = index.fragments[(NSUInteger)n];
            TBDashFragment *first = index.fragments.firstObject;
            double start = ((double)fragment.startTime - first.startTime) / index.timescale;
            [tracker record:(TBTimedSegment){{start, start + [index durationOfFragment:(NSUInteger)n]}, entry.dash.isAudio}];
        }
    }
}

#pragma mark - Playlists

// A playlist for the player: URIs through the proxy, and only the tags the HLS of 2012 knows. YouTube's live
// playlists carry #EXT-X-DATERANGE, #EXT-X-CUEPOINT and #EXT-X-PROGRAM-DATE-TIME lines on every reload.
- (NSString *)rewritePlaylist:(NSString *)text baseURL:(NSURL *)base track:(NSNumber *)track viaDirectory:(BOOL)viaDirectory userAgent:(NSString *)userAgent
{
    static NSRegularExpression *uriAttribute;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uriAttribute = [NSRegularExpression regularExpressionWithPattern:@"URI=\"([^\"]+)\"" options:0 error:NULL];
    });
    NSMutableArray *out = [NSMutableArray array];
    BOOL closed = [text rangeOfString:@"#EXT-X-ENDLIST"].location != NSNotFound;
    NSMutableArray *segments = nil;
    NSString *segmentPrefix = nil;
    NSString *directory = nil;
    BOOL media = NO, ad = NO;
    double start = 0, duration = 0;
    NSCache *timings = self.segmentTimes;
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger offset = 0;
    while (offset < text.length) {
        @autoreleasepool {
            NSRange range = [text lineRangeForRange:NSMakeRange(offset, 0)];
            offset = NSMaxRange(range);
            NSString *line = [text substringWithRange:range];
            NSString *t = [line stringByTrimmingCharactersInSet:whitespace];
            if (!t.length) continue;
            if ([t hasPrefix:@"#"]) {
                if ([t hasPrefix:@"#EXT-X-DATERANGE"]) {
                    if ([t rangeOfString:@"stitched-ad"].location != NSNotFound) ad = YES;
                    continue;
                }
                if ([t hasPrefix:@"#EXT-X-CUEPOINT"] || [t hasPrefix:@"#EXT-X-PROGRAM-DATE-TIME"] || [t hasPrefix:@"#EXT-X-SESSION-"] || [t hasPrefix:@"#EXT-X-INDEPENDENT-SEGMENTS"]) continue;
                if ([t hasPrefix:@"#EXTINF:"]) {
                    media = YES;
                    duration = [[t substringFromIndex:8] doubleValue];
                }
                NSArray *found = [uriAttribute matchesInString:t options:0 range:NSMakeRange(0, t.length)];
                if (!found.count) { [out addObject:t]; continue; }
                NSMutableString *m = [t mutableCopy];
                for (NSTextCheckingResult *r in [found reverseObjectEnumerator]) {
                    NSURL *abs = [[NSURL URLWithString:[t substringWithRange:[r rangeAtIndex:1]] relativeToURL:base] absoluteURL];
                    NSString *proxied = abs ? [self proxyURLForURL:abs userAgent:userAgent] : nil;
                    if (proxied) [m replaceCharactersInRange:[r rangeAtIndex:1] withString:proxied];
                }
                [out addObject:m];
                continue;
            }
            // Closed playlists have a stable origin. Sliding live windows may have no absolute timeline.
            if (closed && track && media && duration > 0 && isfinite(duration)) {
                NSString *absolute = [NSURL URLWithString:t relativeToURL:base].absoluteURL.absoluteString;
                if (absolute.length) {
                    TBTimedSegment segment = {{start, start + duration}, track.boolValue};
                    [timings setObject:[NSData dataWithBytes:&segment length:sizeof(segment)]
                                forKey:absolute cost:sizeof(segment) + 2 * absolute.length];
                }
                start += duration;
                duration = 0;
            }
            // a URI line: what the directory entry reaches by itself stays as it is (thousands of lines in a long video)
            BOOL hasScheme = [t rangeOfString:@"://"].location != NSNotFound;
            if (viaDirectory && !hasScheme && ![t hasPrefix:@"/"] && ![t hasPrefix:@"?"] &&
                ![[[t componentsSeparatedByString:@"?"][0] lowercaseString] hasSuffix:@".m3u8"] &&
                [t rangeOfString:@".."].location == NSNotFound) {
                // Anchor relative segments to the final URL after any CDN redirect.
                // Reuse one directory entry even for extensionless manifests.
                if (!directory) directory = [self proxyURLForURL:base asPlaylist:YES userAgent:userAgent];
                NSURL *local = directory ? [[NSURL URLWithString:t relativeToURL:[NSURL URLWithString:directory]] absoluteURL] : nil;
                [out addObject:local.absoluteString ?: t];
                continue;
            }
            NSURL *abs = [[NSURL URLWithString:t relativeToURL:base] absoluteURL];
            if (closed && media && abs.host.length) {
                if (!segments) {
                    segments = [NSMutableArray array];
                    TBProxyEntry *group = [[TBProxyEntry alloc] init];
                    group.kind = TBProxyEntrySegments;
                    group.mediaUserAgent = userAgent;
                    group.segments = segments;
                    @synchronized (self) {
                        NSString *ident = [self addEntry:group key:nil];
                        segmentPrefix = [NSString stringWithFormat:@"http://127.0.0.1:%u/%@/s/%@/", self.port, self.secret, ident];
                    }
                }
                NSString *ext = [abs.path.pathExtension lowercaseString];
                if (![@[@"ts", @"aac", @"m4s", @"mp4"] containsObject:ext]) ext = @"bin";
                [out addObject:[NSString stringWithFormat:@"%@%lu.%@", segmentPrefix, (unsigned long)segments.count, ext]];
                [segments addObject:abs.absoluteString];
            } else [out addObject:(abs ? [self proxyURLForURL:abs userAgent:userAgent] : nil) ?: t];
        }
    }
    if (media) self.adBreakActive = ad;
    return [[out componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

@end
