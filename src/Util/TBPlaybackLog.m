#import "TBPlaybackLog.h"
#import <dispatch/dispatch.h>
#import <TargetConditionals.h>
#include <stdarg.h>
#include <unistd.h>

static const NSUInteger TBLogLimit = 512 * 1024;

static dispatch_queue_t TBLogQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.minhtridotnet.tubie.playback-log", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

NSString *TBPlaybackLogPath(void)
{
#if TARGET_OS_IPHONE
    NSString *directory = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
    return [(directory ?: NSTemporaryDirectory()) stringByAppendingPathComponent:@"Tubie-playback.log"];
#else
    return [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"Tubie-playback-%d.log", getpid()]];
#endif
}

static NSString *TBRedactedLogLine(NSString *line)
{
    // Error descriptions may contain a request URL. Keep only the surrounding diagnostic context.
    static NSRegularExpression *urlPattern;
    static NSRegularExpression *secretPattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        urlPattern = [NSRegularExpression regularExpressionWithPattern:@"(?i)https?(?:://|%3a%2f%2f)\\S+" options:0 error:NULL];
        secretPattern = [NSRegularExpression regularExpressionWithPattern:@"(?i)(authorization|cookie|bearer|access_token|refresh_token|client_secret|client_id|device_code|user_code|potoken|signature|lsig|visitorData|api[_-]?key|oauth[_-]?token)" options:0 error:NULL];
    });
    NSString *redacted = [urlPattern stringByReplacingMatchesInString:line options:0 range:NSMakeRange(0, line.length) withTemplate:@"[URL]"];
    if ([secretPattern numberOfMatchesInString:redacted options:0 range:NSMakeRange(0, redacted.length)]) return @"[Sensitive diagnostic omitted]";
    redacted = [[redacted componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
    return redacted.length > 2000 ? [redacted substringToIndex:2000] : redacted;
}

void TBPlaybackLog(NSString *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSString *line = TBRedactedLogLine(message);
    NSLog(@"[Tubie] %@", line);
    NSDate *timestamp = [NSDate date];
    dispatch_async(TBLogQueue(), ^{
        @autoreleasepool {
            NSString *path = TBPlaybackLogPath();
            NSData *entry = [[NSString stringWithFormat:@"%@ %@\n", timestamp, line] dataUsingEncoding:NSUTF8StringEncoding];
            if (!entry.length) return;
            NSFileManager *manager = [NSFileManager defaultManager];
            [manager createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
            unsigned long long length = [[manager attributesOfItemAtPath:path error:NULL] fileSize];
            if (length + entry.length > TBLogLimit) {
                NSData *old = [NSData dataWithContentsOfFile:path];
                NSUInteger start = old.length > TBLogLimit / 2 ? old.length - TBLogLimit / 2 : 0;
                const unsigned char *bytes = old.bytes;
                while (start < old.length && bytes[start] != '\n') start++;
                if (start < old.length) start++;
                NSMutableData *recent = [NSMutableData data];
                if (start < old.length) [recent appendData:[old subdataWithRange:NSMakeRange(start, old.length - start)]];
                [recent appendData:entry];
                [recent writeToFile:path atomically:YES];
            } else {
                if (![manager fileExistsAtPath:path]) [manager createFileAtPath:path contents:nil attributes:nil];
                NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
                @try {
                    [handle seekToEndOfFile];
                    [handle writeData:entry];
                    [handle closeFile];
                } @catch (NSException *exception) {}
            }
        }
    });
}

NSString *TBPlaybackLogSnapshot(void)
{
    __block NSString *snapshot;
    dispatch_sync(TBLogQueue(), ^{
        snapshot = [NSString stringWithContentsOfFile:TBPlaybackLogPath() encoding:NSUTF8StringEncoding error:NULL];
    });
    return snapshot ?: @"";
}

void TBPlaybackLogClear(void)
{
    dispatch_sync(TBLogQueue(), ^{
        [[NSFileManager defaultManager] removeItemAtPath:TBPlaybackLogPath() error:NULL];
    });
}
