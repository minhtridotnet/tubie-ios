#ifndef TB_WEBP_PREVIEW_H
#define TB_WEBP_PREVIEW_H

#include <stddef.h>
#include <stdint.h>

// Decode the first complete WebP frame into premultiplied RGBA (at most 192 pixels per side).
// A caller owns the returned buffer and frees it with free(). An incomplete tail is allowed.
uint8_t *TBWebPPreview(const uint8_t *bytes, size_t length, int *width, int *height);

#endif
