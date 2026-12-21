#!/usr/bin/env python3
"""ytresolve - a tiny YouTube resolver for Tubie, meant to run on your own computer (not the Pi, not tikie).

Tubie on iOS 6 can only fetch the first ~60 s of YouTube's adaptive files without a PO token, so long videos fall
back to the 360p progressive MP4. This helper lets yt-dlp - which keeps up with YouTube - hand the app a fresh,
fully playable stream instead: the best progressive MP4 (<=720p, H.264+AAC) to play straight away, plus the best
adaptive H.264 video and AAC audio for a later 1080p remux in the app.

Run it on a computer on the same network as the iPad:
    pip install -U yt-dlp
    python tools/ytresolve.py              # listens on 0.0.0.0:8740
Then in Tubie point the resolver at  http://<this-computer-LAN-IP>:8740  (see the Tubie settings / debug command).
The phone only asks this service for the stream URL; the video bytes still come straight from YouTube's CDN through
Tubie's own proxy, so this service is only needed at the moment a video starts.

Endpoints (JSON):
    GET /health
    GET /resolve?id=<videoId|watch url>
Set YTRESOLVE_KEY to require ?k=<key> on every call if you expose it beyond your LAN.
"""
import json
import os
import re
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

try:
    import yt_dlp
except ImportError:
    sys.exit("ytresolve: yt-dlp is not installed (pip install -U yt-dlp)")

KEY = os.environ.get("YTRESOLVE_KEY", "")
PORT = int(os.environ.get("YTRESOLVE_PORT", "8740"))
# A current iOS YouTube app user-agent: the "ios" player client hands back direct, un-throttled URLs.
UA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3 like Mac OS X)"

_LOCK = threading.Lock()


class TTLCache:
    def __init__(self):
        self._d = {}
        self._lock = threading.Lock()

    def get(self, key):
        with self._lock:
            item = self._d.get(key)
            if not item:
                return None
            if item[0] < time.time():
                self._d.pop(key, None)
                return None
            return item[1]

    def put(self, key, value, ttl):
        with self._lock:
            self._d[key] = (time.time() + ttl, value)


CACHE = TTLCache()


def video_id(s):
    s = (s or "").strip()
    m = re.search(r"(?:v=|/shorts/|/embed/|youtu\.be/|/v/|/live/)([A-Za-z0-9_-]{11})", s)
    if m:
        return m.group(1)
    return s if re.fullmatch(r"[A-Za-z0-9_-]{11}", s) else None


def _ydl():
    # Default player clients return the full H.264 DASH ladder (itags 133-137 ...) with direct URLs; forcing
    # ios/web cut it down to the 360p progressive only. The permissive format selector keeps extract_info from
    # failing with "no requested format" (we read info["formats"] ourselves; there is no ffmpeg to merge a pick).
    return yt_dlp.YoutubeDL({
        "quiet": True,
        "no_warnings": True,
        "skip_download": True,
        "noplaylist": True,
        "format": "bv*+ba/b/bv*/ba",
        "ignore_no_formats_error": True,
    })


def _audio_rank(f):
    note = (f.get("format_note") or "").lower()
    preference = f.get("language_preference")
    if "descriptive" in note or "audio description" in note:
        return -2
    if "dubbed" in note:
        return -1
    if "original" in note or (isinstance(preference, (int, float)) and preference >= 10):
        return 2
    if "default" in note or (isinstance(preference, (int, float)) and preference >= 5):
        return 1
    if isinstance(preference, (int, float)) and preference < 0:
        return -1
    return 0


def _pick(fmts, want):
    """want: 'prog' (video+audio mp4 <=720), 'video' (avc1 video-only <=1080), 'audio' (m4a audio-only)."""
    out = []
    for f in fmts:
        if not f.get("url") or f.get("protocol") not in ("http", "https") or f.get("has_drm"):
            continue
        has_v = f.get("vcodec") not in (None, "none")
        has_a = f.get("acodec") not in (None, "none")
        vc = f.get("vcodec") or ""
        h = f.get("height") or 0
        if want == "prog":
            if not (has_v and has_a and f.get("ext") == "mp4" and vc.startswith("avc1") and (f.get("acodec") or "") in ("mp4a.40.2", "mp4a.40.5", "mp4a.40.29") and (h == 0 or h <= 720) and (f.get("fps") or 30) <= 30):
                continue
        elif want == "video":
            if not (has_v and not has_a and vc.startswith("avc1") and (h == 0 or h <= 1080)):
                continue
        elif want == "audio":
            ac = f.get("acodec") or ""
            if not (has_a and not has_v and ac == "mp4a.40.2"):
                continue
        out.append(f)
    if want == "prog":
        out.sort(key=lambda f: (_audio_rank(f), str(f.get("format_id") or "").split("-")[0] == "18",
                               str(f.get("format_id") or "").split("-")[0] == "22", f.get("height") or 0))
    elif want == "audio":
        out.sort(key=lambda f: (_audio_rank(f), f.get("abr") or f.get("tbr") or 0))
    else:
        out.sort(key=lambda f: (f.get("height") or 0, f.get("tbr") or 0))
    return out[-1] if out else None


def _headers(info, f):
    h = {"User-Agent": UA}
    if isinstance(info.get("http_headers"), dict):
        h.update(info["http_headers"])
    if isinstance(f.get("http_headers"), dict):
        h.update(f["http_headers"])
    return h


def resolve(ref):
    vid = video_id(ref)
    if not vid:
        raise ValueError("no youtube video id")
    ckey = "yt:%s" % vid
    cached = CACHE.get(ckey)
    if cached is not None:
        return cached
    url = "https://www.youtube.com/watch?v=%s" % vid
    with _LOCK, _ydl() as ydl:
        info = ydl.extract_info(url, download=False)
    fmts = info.get("formats") or []
    # A map itag -> fresh direct URL for every format served straight over https (the DASH ladder 133-137 etc. and
    # the audio 139/140), skipping HLS. Tubie keeps the sidx byte ranges it already got from its own InnerTube for
    # each itag and just swaps in these URLs, so the proxy can remux the whole video (no 60 s PO-token wall).
    formats = {}
    audio_pick = {}   # base itag -> (score, url): for dubbed videos keep only the original/default track
    for f in fmts:
        u = f.get("url")
        if not u or f.get("has_drm") or (f.get("protocol") or "") not in ("https", "http"):
            continue   # skip m3u8/HLS; we want the directly-ranged files
        fid = str(f.get("format_id") or "")
        base = fid.split("-")[0]   # multi-language audio comes as "140-0".."140-19"
        if not base.isdigit():
            continue
        is_audio = f.get("acodec") not in (None, "none") and f.get("vcodec") in (None, "none")
        if is_audio:
            if f.get("acodec") != "mp4a.40.2":
                continue
            score = (_audio_rank(f), f.get("abr") or f.get("tbr") or 0)
            if base not in audio_pick or score > audio_pick[base][0]:
                audio_pick[base] = (score, u)
        else:
            formats[base] = u
    for base, (score, u) in audio_pick.items():
        formats.setdefault(base, u)
    selected = []
    for f in fmts:
        fid = str(f.get("format_id") or "").split("-")[0]
        u = f.get("url")
        if not fid.isdigit() or not u or formats.get(fid) != u:
            continue
        video, audio = f.get("vcodec") or "", f.get("acodec") or ""
        if f.get("has_drm") or (video.startswith("avc1") and audio != "none"):
            continue
        codec = video if video.startswith("avc1") else audio
        if not (codec.startswith("avc1") or (video == "none" and codec == "mp4a.40.2")):
            continue
        media_headers = {k: v for k, v in _headers(info, f).items()
                         if k.lower() in ("user-agent", "referer", "origin", "accept-language")}
        selected.append({
            "itag": int(fid), "url": u, "codecs": codec,
            "width": f.get("width") or 0, "height": f.get("height") or 0,
            "fps": f.get("fps") or 0, "bitrate": int((f.get("tbr") or f.get("abr") or 0) * 1000),
            "contentLength": f.get("filesize") or 0,
            "audioSampleRate": f.get("asr") or 0, "audioChannels": f.get("audio_channels") or 0,
            "isDefaultAudio": _audio_rank(f) >= 1,
            "audioRank": _audio_rank(f),
            "audioTrack": {"displayName": f.get("format_note") or "", "id": f.get("language") or ""},
            "httpHeaders": media_headers,
        })
    prog = _pick(fmts, "prog")
    out = {
        "id": vid,
        "title": info.get("title") or "",
        "duration": info.get("duration") or 0,
        "isLive": bool(info.get("is_live")),
        "formats": formats,
        "schemaVersion": 2,
        "author": info.get("channel") or info.get("uploader") or "",
        "channelId": info.get("channel_id") or "",
        "adaptiveFormats": selected,
    }
    if prog:
        out["playUrl"] = prog.get("url")
        out["playHeight"] = prog.get("height") or 0
        out["playItag"] = str(prog.get("format_id") or "")
        out["playMimeType"] = 'video/mp4; codecs="%s, %s"' % (prog.get("vcodec"), prog.get("acodec"))
        out["playAudioRank"] = _audio_rank(prog)
        out["playAudioTrack"] = {"displayName": prog.get("format_note") or "", "id": prog.get("language") or ""}
        out["httpHeaders"] = {k: v for k, v in _headers(info, prog).items() if k.lower() == "user-agent"}
    CACHE.put(ckey, out, 3600)   # googlevideo URLs last ~6 h; refresh well before that
    return out



class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "ytresolve/1.0"

    def _json(self, obj, status=200):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _ok_key(self, q):
        return not KEY or q.get("k", [""])[0] == KEY or self.headers.get("X-Ytresolve-Key", "") == KEY

    def log_message(self, fmt, *args):
        sys.stderr.write("ytresolve %s - %s\n" % (self.address_string(), fmt % args))

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        q = urllib.parse.parse_qs(parsed.query)
        if path in ("/health", "/"):
            return self._json({"ok": True, "ytdlp": getattr(yt_dlp.version, "__version__", "?")})
        if not self._ok_key(q):
            return self._json({"error": "unauthorized"}, 401)
        try:
            if path == "/resolve":
                return self._json(resolve(q.get("id", [""])[0] or q.get("url", [""])[0]))
        except ValueError as e:
            return self._json({"error": str(e)}, 400)
        except Exception as e:
            sys.stderr.write("ytresolve error on %s: %s\n" % (path, e))
            return self._json({"error": "upstream failed", "detail": str(e)[:200]}, 502)
        return self._json({"error": "not found"}, 404)


def main():
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    sys.stderr.write("ytresolve listening on :%d (key %s)\n" % (PORT, "set" if KEY else "off"))
    srv.serve_forever()


if __name__ == "__main__":
    main()
