# Changelog

## 0.5.12 (25/12/2026)

- Limit A6 and A6X playback to 1080p30 or 720p60. Prefer 720p60 over SD when a 1080p request needs a fallback.

- Extend the universal rootful package to iOS 14 and add launch images for larger iPhones and iPads.
- Separate automatic and manual resolution limits by device. Show the active Auto resolution and offer separate frame rates.
- Add fullscreen swipes when volume and brightness gestures are off. Rotate the replay arrow clockwise.
- Restore the stats drag handle, add resident memory and estimate buffered seconds from delivered segments when needed.
- Reduce History and Shorts scrolling work. Load 18 Shorts on iPad or 9 on iPhone per batch and reuse known view counts.
- Match compact Home and Up Next thumbnails to the selected thumbnail quality.

- Compact the Stats for Nerds overlay and let video gestures pass through the readout.
- Restore History refresh gestures and channel avatars on iPad cards. Show missing subscriber counts in Now Playing.

- Add Stats for Nerds to Playback settings with live connection speed, network activity and buffer graphs.
- Show device details and the active log path in Diagnostics. Include playback context in failure and retry logs.
- Smooth the mini-player expansion, redraw the replay icon and adjust the playback settings button.
- Restore channel banners on A5 and newer devices.

## 0.5.11 (25/12/2026)

- Restore the comments header and Back button, move parsing off the main thread and reduce layout work during playback.
- Improve iPad navigation, correct older devices’ playback limits and use the native red scrubber.
- Reduce channel artwork sizes and use 320×180 thumbnails in Up Next.

- Fix the iOS 5.1.1 launch crash in Foundation collection lookups and allow paused devices to sleep.
- Refine mini-player transitions, progress indicators, zoom, caption notices and loop restarts.
- Add inline chapters, improve comments navigation, channel artwork and Up Next metadata.
- Separate search and watch history deletion in Settings.
- Fix replay, looping, pause responsiveness and mini-player loading indicators.
- Improve player transitions, controls, chapter labels, SponsorBlock markers and original audio selection.
- Refine Up Next, comments, Home refresh, history confirmations and language selection.
- Build the classic package for armv7 and arm64 and use native collection views on arm64.
- Improve long-video startup, playlist handling and playback recovery after sleep.
- Allow minimizing while loading and during live streams. Retain watch details and captions on expansion.
- Fix custom Google device sign-in and credential entry.
- Declare the original Tubie package as a conflict, replacement and provided package.

## 0.5.10 (23/12/2026)

- Landscape iPad watch layout with optional cinema mode.
- Consolidated playback menu, video actions, loop and fullscreen zoom.
- Audio-language selection for compatible tracks in the current playback source.
- Comment counts and parent comments in reply threads.
- Aspect-aware Shorts viewport and animated vertical paging.
- Configurable thumbnail quality, playback diagnostics and offline license notices.

- Build revision in About, wider iPad player, and gesture-driven Fit/Fill.
- Mix and playlist queues in Now Playing, continuation paging, and a cancellable autoplay countdown.
- Inline comments and replies, compact comments and expandable video descriptions.
- Device-specific thumbnail, GIF and quality defaults.

## 0.5.9 (23/12/2026)

- Preflight completed livestream recordings, retry individual failed renditions, and normalize compatible legacy HLS recording playlists.
- Add downward mini-player dismissal and retain completed videos with Replay.
- Simplify Now Playing controls and restore the combined timestamp beside the full-width scrubber.
- Offer Off, Static and On comment GIF modes in Content settings, with bounded animated WebP and GIF previews.
- Animate mini-player expansion and minimization by swipe or tap, and hide Close on minimizable videos.
- Improve centered controls, split timestamps, extend the scrubber, and respond faster to hardware volume changes.
- Keep video below the status bar, fix legacy dark disclosure indicators, and look up missing uploader avatars on collaborative videos.
- Show a consistent comment GIF placeholder and decode small first-frame WebP previews when enabled.
- Recognize finished broadcasts, look up additional recording formats, and check completed playlists and adaptive indexes for the full recording.
- Add hold-to-2× and two-finger play/pause in Shorts using the existing gesture settings, with a short single-tap delay when enabled.
- Remove the duplicate replay icon implementation that prevented the app from compiling.
- Search for a compatible MP4 with original audio for faster playback on iOS 5–6, verify its speed, and show a warning when faster playback is unavailable.
- Reuse the player during mini player transitions and allow touches outside the floating bar to reach the app.
- Transfer the same video surface between the watch and mini player, and add an animated downward swipe to minimize.
- Add an optional centered playback layout, show a replay icon on the play button, and complete playback when SponsorBlock skips the final segment.
- Fix legacy system volume gestures and limit volume and brightness swipes to fullscreen.
- Show the volume gesture HUD when hardware volume buttons change the system volume.
- Add pinch/spread fullscreen controls, two-finger play/pause, and configurable gesture switches and skip duration.
- Add experimental, opt-in comment GIF still previews with a size limit and named placeholders when disabled.

## 0.5.8 (22/12/2026)

- Show Replay when a video finishes, clear the buffering spinner, and resolve the on-demand recording of an ended live stream with a bounded retry while it is being processed.
- Fix a macOS system header name collision in the playback request test and cover finished-broadcast fallback.
- Prefer original audio across MP4, DASH and HLS, even when YouTube marks an automatic dub as default.
- Filter incompatible legacy HLS containers and codecs, recover with alternative streams, and prioritize live playback on slow connections.
- Keep playback fallback state in a request object, avoiding escaped recursive blocks on older iOS runtimes.
- Refresh playback client profiles and prefer direct compatible MP4 streams, with HLS, adaptive and resolver fallbacks. Retain the media client's User-Agent through the proxy.
- Update the host test runner and allow package jobs to start independently of macOS runner availability.
- First release maintained by minhtridotnet, with the new package and bundle identifier `com.minhtridotnet.tubie`.
- Restore the MIT license and third-party notices, and build with optional private Google service configuration.
- Resolve HLS segment references against the final playlist URL after CDN redirects, including extensionless manifests and nested playlists. Preserve initialization-segment references.
- Reused connections preserve the full configured read timeout instead of failing after ten seconds.
- Incomplete Content-Length and chunked responses now fail rather than being reported as complete.
- The pooled-socket exchange only retries GET/HEAD before any reply bytes; it no longer silently replays other methods. Higher-level explicitly requested retries are unchanged.
- Production decision checks pass on the host; mock-socket Objective-C fixtures compile. Device, actual EDGE and live playback checks remain pending (#130, playback reports).

## 0.5.7 (07/11/2026)

- Resolve the Objective-C startup dependency across iOS versions where the system library providing it changed.

## 0.5.6 (07/11/2026)

- Fix the Objective-C library dependency that could prevent the app from launching on iOS 5.

## 0.5.5 (07/11/2026)

- Slow down on-demand HLS directly on iOS 6, without switching streams or restarting playback.

## 0.5.4 (06/11/2026)

- Start playback while the MP4 for a different speed resolves. Reuse the same lookup when the speed changes.
- Preserve the current position when switching between HLS and MP4. Return to HLS at 1× if the MP4 cannot play.

## 0.5.3 (04/11/2026)

- Fix launch crash on iOS 7.1.2 (iPhone 4) caused by calling `-setTranslucent:` and `-setCellLayoutMarginsFollowReadableWidth:` on `UIAppearance` proxies before iOS 8/9 marked them as appearance selectors.
- Fix `"The operation could not be completed"` playback failures on iOS 9.0–9.3.6 by adding `NSAllowsArbitraryLoads` alongside the iOS 10+ `NSAllowsLocalNetworking` key in `NSAppTransportSecurity`, and automatically falling back to the 360p MP4 when an HLS or DASH remux stream fails in `AVPlayer` (both regular videos and Shorts).
- Speed up video startup and eliminate the 60-second PO-token cutoff without waiting on the external resolver by fetching full-length adaptive MP4 and HLS streams directly via the `VISIONOS` InnerTube client with `visitorData`, pre-warming DASH `sidx` indices in parallel, and avoiding redundant TV OAuth player requests when signed in.
- Make playback speed switching instant by pre-fetching the fallback MP4 in the background on iOS 6, applying `1.0x` rate directly when returning from another speed, and using time-domain pitch stretching on older 32-bit CPUs.
- Prevent the screen from turning black while audio continues after ~3 minutes in landscape by keeping `idleTimerDisabled` asserted across video loads and playback ticks, re-enabling any dropped video track, and retrying transient byte-range socket failures in the media proxy.

## 0.5.1 (24/10/2026)

- Studio adds country, device, operating-system, traffic-source, content-type and playback-location reports, loaded on demand through the existing sign-in.
- Compare matching available days with the previous period; unavailable data and zero percentage baselines remain explicit.
- Open per-video analytics from top videos. Add shares and average view percentage.
- Switch the daily graph between views, watch minutes and net subscribers; tap a bar for exact daily figures.
- Export detailed reports and comparisons to CSV locally. Preserve classic iOS 6 controls and Czech/English text.
- No new Google Cloud setup, server backend, account permissions or video/comment changes.

## 0.5.0 (24/10/2026)

- Playback recovery now tries the configured resolver even when YouTube returns a bot check or no playable formats. DASH video and audio are recognized as playable without requiring a progressive MP4.
- Resolver metadata supplies complete H.264/AAC tracks, safe media headers and bounded MP4 index discovery. Repeated converted segments are cached.
- Returning to the player restores its video surface and keep-screen-on preference.
- Library now includes a native Studio dashboard with 7/28/90-day analytics, daily views and top videos. Channel totals and reports show separate errors when Google permissions or APIs are unavailable.
- Classic switches, alerts and section headers retain the iOS 6 appearance on modern devices.
- Playback parser tests run with address and undefined-behavior sanitizers alongside both device builds.

## 0.4.3 (16/10/2026)

- The app icon now has the standard iOS rounded corners baked in (UIPrerenderedIcon), matching the other apps on the home screen and in package managers (Cydia, Sileo, Zebra) instead of showing as a square tile.

## 0.4.2 (14/10/2026)

- Playback speed works now. iOS 6's player cannot change the speed of an HLS stream (it silently stayed at 1×, and
  from a pause the video did not start again); on iOS 6 a speed other than 1× now plays the video's 360p MP4, which
  it can speed up, and 1× returns to the full-quality stream at the same spot. iOS 7 and newer change the speed of
  every stream directly.
- A chosen speed no longer falls back to 1× after a pause, after buffering, in the mini player, in the background
  or from the lock screen.
- The speed is remembered for the next videos, and the player shows it as a pill next to the quality (also in full
  screen), so it can be changed without leaving the video. 1.75× was added to 0.5×–2×.
- Hold a finger on the picture to play at 2× while it stays down, as on YouTube; let go and the chosen speed returns
  (on iOS 6 while the MP4 plays, i.e. at a speed other than 1×).
- iOS 7 and newer use the best-quality time stretching for faster or slower speech.
- The iOS 6 package now declares iOS 6.x only; 64-bit devices with iOS 15 and newer use the arm64 package.

## 0.4.1 (14/10/2026)

- Links in video descriptions, comments and replies and on channel pages can be tapped (they show in blue). YouTube
  links - videos, shorts, channels, `@handles`, playlists - open in Tubie itself; links to Twitch, Kick and TikTok
  open in Twitcher, Kicker or TikTak when that sister app is installed.
- Any other link: on iOS 6 a sheet offers Safari or Surfari (when installed); iOS 7 and newer open Safari directly
  and share through the system's share sheet.
- The iOS 6 package now declares iOS 6.0 up to 10.x. 64-bit devices use the arm64 package.

## 0.4.0 (14/10/2026)

- A second build for 64-bit devices with iOS 14–17 (iPhone X and newer), from the same source tree: the `.deb` with
  `iphoneos-arm64` in its name for rootless jailbreaks (palera1n, Dopamine; it installs into `/var/jb`) and
  `Tubie-<version>-arm64.ipa` for TrollStore. Tried on an iPhone X with iOS 16.
- On iOS 7 and newer the app draws the glossy iOS 6 bars, the black glass tab bar, bordered bar buttons and rounded
  grouped tables itself, stays in light mode and opens the players full screen, so it looks the same as on the
  iPad 2. The player's controls, the shorts, the mini player and the grids keep clear of the notch and the home
  indicator.
- The 32-bit build gets the same look on devices with iOS 7–10.

## 0.3.1 (14/10/2026)

## 0.3.0 (04/10/2026)

- Chapters: a video whose description lists timestamps now shows chapter marks on the scrubber, the current chapter's
  name above it, and a "Chapters" row on the watch page that opens the list and jumps to any part.
- Player gestures: double-tap the left or right half of the picture to skip 10 seconds back or forward; drag up and
  down on the left half for screen brightness, on the right half for volume.
- Mini player: a button at the top of the player shrinks the video to a small floating bar, so you can keep browsing
  while it plays on; tap the bar to open the video again, the X to close it. (Not for live streams.)
- Optional stream resolver (experimental): point the app at a yt-dlp helper (on the Pi behind the existing tunnel, or
  `tools/ytresolve.py` on any computer) and the long videos that otherwise fall back to 360p are remuxed at up to
  1080p from fresh, fully-serving stream URLs. Off by default; set the address with the
  `tubie:resolver?url=http://192.168.1.100:8730/yt` debug command (the app appends `/resolve`).

## 0.2.2 (03/10/2026)

- Adaptive videos were stuck at 480p: "Automatic" quality now starts at 720p (iOS 6's player hardly climbs once it
  begins low) and the player drops only if the connection cannot keep up. 1080p stays in the quality menu. (Long
  videos with no adaptive stream are still the 360p MP4 that YouTube serves without a PO token.)

## 0.2.1 (03/10/2026)

- Fixed a crash on the Google sign-in screen (the token polling ran against a freed block).
- The Google **client ID** is now entered in Settings too, so the whole repository can stay public: each person uses
  their own OAuth client (ID + secret from a 5-minute Google Cloud project), nothing shared is baked in. See the
  README; a build may still carry the author's client as a default for its own test users.
- Post comments and replies when signed in (needs the broader `youtube.force-ssl` permission, so sign in again).
- Sharing a video now offers an "Open in..." chooser: copy the link, or open it in Safari or Surfari.

## 0.2.0 (03/10/2026)

- Google account: sign in with a code at google.com/device (the way a TV does). The account's subscriptions come
  into the app and stay in step (Subscribe buttons act on the account), videos can be liked and disliked, and the
  Library gains "Liked videos" and "My playlists". The watch history and "watch later" remain on the device - the
  YouTube Data API does not offer them. Settings → Account takes your own Google OAuth client ID and secret (a short
  one-time setup, see the README); both stay in the keychain, never in the repository or the build.
- Search showed only shorts, channels and playlists: ordinary videos were dropped by the parser. Fixed; shorts now
  follow the videos in the results (at most six) and carry a "Shorts" badge.
- SponsorBlock skips "non-music" parts of music videos by default as well (the extension's own default); the log
  tells how many segments a video has.

## 0.1.0 (03/10/2026)

First version.

- Videos: YouTube's HLS stream where it exists (renditions up to 1080p, automatic or chosen), otherwise the 360p MP4;
  shorts and clips up to a minute are converted from the adaptive MP4 files to HLS on the device and play in 720p.
  Quality and speed choice, resume positions, background sound, keep-screen-on, autoplay of the next video.
- Shorts tab with a swipe player; the shorts of followed channels. Live streams (adaptive, up to 720p60).
- Home with topic shelves (music, news, sports, live, gaming), "continue watching" and the subscriptions feed.
- Channels (videos, shorts, live, playlists), playlists with continuous play, related videos, comments and replies.
- Search with suggestions, filters (videos, channels, playlists, live) and recent searches.
- Subscriptions (followed through RSS), watch history and "watch later" kept on the device - no Google account.
- SponsorBlock with configurable categories, captions (also auto-generated) in the language of choice, Return YouTube
  Dislike counts.
- Light and dark theme in the iOS 6 style, English and Czech.
- Other apps can open content with the `tubie:` URL scheme (`watch/<id>`, `short/<id>`, `channel/<id or @handle>`,
  `playlist/<id>`, `search?q=`, `open?url=<youtube link>`); `youtube.com` and `youtu.be` links too.

Tested on an iPad 2 with iOS 6.1.3.
