#ifndef TB_WEBP_PREVIEW_H
#define TB_WEBP_PREVIEW_H

#include <stddef.h>
#include <stdint.h>

// Decode the first complete WebP frame into premultiplied RGBA (at most 192 pixels per side).
// A caller owns the returned buffer and frees it with free(). An incomplete tail is allowed.
uint8_t *TBWebPPreview(const uint8_t *bytes, size_t length, int *width, int *height);

// Full, bounded animations only. The frame callback receives temporary premultiplied RGBA pixels,
// sampled at equal intervals. Return 0 to stop. On success the return value is the number of samples.
typedef int (*TBWebPFrameCallback)(const uint8_t *pixels, int width, int height, void *context);
int TBWebPAnimation(const uint8_t *bytes, size_t length, int maxCanvas, int maxSide, int maxFrames,
                    size_t budget, TBWebPFrameCallback callback, void *context, int *durationMs);

#endif
