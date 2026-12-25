#import <Foundation/Foundation.h>
#import "TBModels.h"
#import "TBPlaybackMetrics.h"

// The media player of iOS 6 (AVPlayer) loads streams with the system's own network stack, which cannot talk to
// YouTube's servers: they only accept current TLS ciphers. This small HTTP server on 127.0.0.1 hands the stream to
// the player through the app's network layer (TBTLSSocket) instead:
//   - HLS playlists are fetched, cleaned of the tags the 2012 player does not know and rewritten so that their
//     segments, sound renditions and nested playlists come through the proxy too,
//   - segments and MP4 files are passed on as they arrive, Range requests included (seeking), with a content type
//     read from their first bytes (YouTube's URLs have no file extension).
// URLs carry a random secret, so only what the app handed out is served.
@interface TBMediaProxy : NSObject

+ (instancetype)shared;

// YES when the server listens. When the system took the listening socket away (the app was suspended for long),
// the server starts again on another port: everything handed out before is void then, `generation` counts that.
- (BOOL)ensureRunning;
@property (atomic, readonly) NSUInteger generation;

// http://127.0.0.1:<port>/<secret>/... for a playlist, a segment or a media file; nil when the server is down
- (NSString *)proxyURLForURL:(NSURL *)url;
- (NSString *)proxyURLForMP4URL:(NSURL *)url;
// Optional media User-Agent follows the URL through playlist and segment requests.
- (NSString *)proxyURLForURL:(NSURL *)url userAgent:(NSString *)userAgent;
- (NSString *)proxyURLForMP4URL:(NSURL *)url userAgent:(NSString *)userAgent;
// A verified, closed media playlist can serve the first player request without a second download.
- (void)cachePlaylist:(NSString *)text forURL:(NSString *)url baseURL:(NSURL *)base userAgent:(NSString *)agent;
- (NSString *)proxyURLForRecordingPlaylist:(NSURL *)url userAgent:(NSString *)userAgent duration:(NSTimeInterval)duration;

// The same for a playlist the app wrote itself (the master playlist with the renditions the device can play).
// URIs in the text must already be proxy URLs.
- (NSString *)proxyURLForPlaylistText:(NSString *)text;

// A media playlist for one of YouTube's adaptive MP4 files: its fragments come out as MPEG-TS segments (pictures)
// or packed AAC segments (sound), converted here as the player asks for them (see TBRemux)
- (NSString *)proxyURLForDashFormat:(TBDashFormat *)format;
// Run on a worker queue before selecting a completed recording. Reuses the registered index and caches the first segment.
- (BOOL)prepareRecordingDashFormat:(TBDashFormat *)format error:(NSString **)error;

// The media playlist served last carried a stitched-in advertisement (the player shows a note)
@property (atomic, readonly) BOOL adBreakActive;
// When the player last asked for anything (a player that stopped asking has given up)
@property (atomic, readonly) NSTimeInterval lastRequestTime;

- (TBMediaTraffic)mediaTraffic;
- (void)registerPlaylist:(NSString *)url audio:(BOOL)audio;
- (void)resetBufferEstimate;
- (double)estimatedBufferAt:(double)position separateAudio:(BOOL)separateAudio;

// A new playback: forgets the ad state and starts a new measurement epoch.
- (void)resetPlaybackState;

// What was served since the start, by content type ("video/MP2T: 12 (4.1 MB), audio/aac: 12 (0.6 MB)") - for the
// debug "stats" command: it tells whether the player fetches the sound rendition at all
- (NSString *)statsDescription;
// Every request of the player goes to the log (debug mode)
@property (atomic) BOOL logRequests;

@end
