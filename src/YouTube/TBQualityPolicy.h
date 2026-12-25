#ifndef TBQualityPolicy_h
#define TBQualityPolicy_h

#include <math.h>
#include <string.h>

typedef struct {
    int maximum;
    int automatic;
    int maximumFPS;
    int avcLevel;
} TBQualityPolicy;

static inline TBQualityPolicy TBQualityForDevice(const char *model, int width, int height)
{
    int shortSide = width < height ? width : height;
    int longSide = width > height ? width : height;
    if (!strncmp(model, "iPhone2,", 8) || !strncmp(model, "iPod3,", 6))
        return (TBQualityPolicy){360, 360, 30, 31};
    if (!strncmp(model, "iPhone3,", 8) || !strncmp(model, "iPod4,", 6))
        return (TBQualityPolicy){720, 480, 30, 31};
    if (!strncmp(model, "iPad1,", 6))
        return (TBQualityPolicy){720, 720, 30, 31};
    if (!strncmp(model, "iPhone4,", 8) || !strncmp(model, "iPod5,", 6) ||
        !strncmp(model, "iPad2,", 6) || !strncmp(model, "iPad3,1", 7) ||
        !strncmp(model, "iPad3,2", 7) || !strncmp(model, "iPad3,3", 7)) {
        // The first Retina iPad uses the A5X. The fourth generation starts at iPad3,4.
        int small = (shortSide == 640 && (longSide == 960 || longSide == 1136)) ||
                    (shortSide == 768 && longSide == 1024);
        return (TBQualityPolicy){1080, small ? 720 : 1080, 60, 41};
    }
    // iPhone 5/5c (A6) and iPad 4 (A6X) support 720p60, but only 30 fps at 1080p.
    int a6 = !strncmp(model, "iPhone5,", 8) || !strncmp(model, "iPad3,4", 7) ||
             !strncmp(model, "iPad3,5", 7) || !strncmp(model, "iPad3,6", 7);
    return (TBQualityPolicy){1080, shortSide == 640 && longSide == 1136 ? 720 : 1080, 60, a6 ? 41 : 42};
}

static inline int TBQualityAllows(TBQualityPolicy policy, int lines, double fps, int automatic)
{
    if (lines <= 0 || lines > (automatic ? policy.automatic : policy.maximum) ||
        !isfinite(fps) || fps > policy.maximumFPS + 0.5) return 0;
    return lines < 1080 || policy.avcLevel >= 42 || fps <= 30.5;
}

static inline int TBQualityMatches(TBQualityPolicy policy, int lines, double fps, int preferred, int limit30)
{
    // A manual frame-rate choice applies only at its requested height.
    return TBQualityAllows(policy, lines, fps, preferred <= 0) &&
        (preferred <= 0 || lines < preferred || (lines == preferred && (!limit30 || fps <= 30.5)));
}

#endif
