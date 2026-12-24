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

static inline double TBGraphLevel(double value, double ceiling)
{
    if (!isfinite(value) || value <= 0 || ceiling <= 0) return 0;
    return value >= ceiling ? 120 : value * 120 / ceiling;
}

#endif
