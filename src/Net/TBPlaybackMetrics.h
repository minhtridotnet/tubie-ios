#ifndef TBPlaybackMetrics_h
#define TBPlaybackMetrics_h

#include <math.h>

// A snapshot of upstream media only. Active time is the union of transfer intervals.
typedef struct {
    unsigned long long bytes;
    double activeSeconds;
    unsigned long epoch;
} TBMediaTraffic;

typedef struct {
    double speedKbps;
    double activityKBps;
} TBNetworkSample;

static inline TBNetworkSample TBMeasureNetwork(TBMediaTraffic previous, TBMediaTraffic current,
                                               double elapsed, double lastSpeed)
{
    if (previous.epoch != current.epoch || current.bytes < previous.bytes ||
        current.activeSeconds < previous.activeSeconds) {
        previous = (TBMediaTraffic){0};
        lastSpeed = 0;
    }
    unsigned long long bytes = current.bytes - previous.bytes;
    double active = current.activeSeconds - previous.activeSeconds;
    TBNetworkSample sample;
    sample.speedKbps = bytes && active > 0 ? bytes * 0.008 / active : lastSpeed;
    sample.activityKBps = elapsed > 0 ? bytes / (1024.0 * elapsed) : 0;
    return sample;
}

static inline double TBExtendBuffer(double end, double start, double limit)
{
    return isfinite(start) && isfinite(limit) && start <= end && limit > end ? limit : end;
}

// A bounded window of completely delivered segments, in presentation seconds.
typedef struct { double start, end; } TBMediaSpan;
typedef struct {
    TBMediaSpan spans[96];
    unsigned count, next;
} TBBufferWindow;

static inline void TBRecordSpan(TBBufferWindow *window, TBMediaSpan span)
{
    if (!isfinite(span.start) || !isfinite(span.end) || span.end <= span.start) return;
    for (unsigned i = 0; i < window->count; i++)
        if (window->spans[i].start == span.start && window->spans[i].end == span.end) return;
    window->spans[window->next] = span;
    window->next = (window->next + 1) % 96;
    if (window->count < 96) window->count++;
}

static inline double TBWindowAhead(const TBBufferWindow *window, double position)
{
    if (!isfinite(position) || !window->count) return NAN;
    double end = position;
    for (unsigned pass = 0; pass < window->count; pass++) {
        double previous = end;
        for (unsigned i = 0; i < window->count; i++) {
            TBMediaSpan span = window->spans[i];
            if (span.start <= end + 0.001 && span.end > end) end = span.end;
        }
        if (end == previous) break;
    }
    return end - position;
}

static inline double TBGraphLevel(double value, double ceiling)
{
    if (!isfinite(value) || value <= 0 || ceiling <= 0) return 0;
    return value >= ceiling ? 120 : value * 120 / ceiling;
}

#endif
