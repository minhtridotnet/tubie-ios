#import <Foundation/Foundation.h>

// Playback-only diagnostics. The caller supplies event details, never request headers or credentials.
void TBPlaybackLog(NSString *format, ...) NS_FORMAT_FUNCTION(1,2);
NSString *TBPlaybackLogPath(void);
NSString *TBPlaybackLogSnapshot(void);
void TBPlaybackLogClear(void);
