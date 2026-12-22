#include "TBWebPPreview.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <webp/encode.h>
#include <webp/mux.h>

static void addFrame(WebPMux *mux, int red, int blue)
{
    uint8_t pixels[256 * 128 * 4];
    for (size_t i = 0; i < sizeof(pixels); i += 4) {
        pixels[i] = red; pixels[i + 1] = 0; pixels[i + 2] = blue; pixels[i + 3] = 255;
    }
    uint8_t *encoded = NULL;
    size_t size = WebPEncodeLosslessRGBA(pixels, 256, 128, 256 * 4, &encoded);
    assert(size && encoded);
    WebPMuxFrameInfo frame = {0};
    frame.bitstream.bytes = encoded;
    frame.bitstream.size = size;
    frame.duration = 100;
    frame.id = WEBP_CHUNK_ANMF;
    assert(WebPMuxPushFrame(mux, &frame, 1) == WEBP_MUX_OK);
    WebPFree(encoded);
}

static void checkFirstFrame(const uint8_t *bytes, size_t size)
{
    int w = 0, h = 0;
    uint8_t *preview = TBWebPPreview(bytes, size, &w, &h);
    assert(preview && w == 192 && h == 96);
    assert(preview[0] == 255 && preview[1] == 0 && preview[2] == 0 && preview[3] == 255);
    free(preview);
}

static int checkAnimationFrame(const uint8_t *pixels, int w, int h, void *context)
{
    int *count = context;
    assert(w == 128 && h == 64);
    assert(pixels[0] == (*count == 0 ? 255 : 0) && pixels[2] == (*count == 0 ? 0 : 255) && pixels[3] == 255);
    (*count)++;
    return 1;
}

int main(void)
{
    WebPMux *mux = WebPMuxNew();
    assert(mux);
    WebPMuxAnimParams params = {0, 0};
    assert(WebPMuxSetAnimationParams(mux, &params) == WEBP_MUX_OK);
    addFrame(mux, 255, 0);
    addFrame(mux, 0, 255);
    WebPData encoded = {0};
    assert(WebPMuxAssemble(mux, &encoded) == WEBP_MUX_OK);
    checkFirstFrame(encoded.bytes, encoded.size);
    int frames = 0, duration = 0;
    assert(TBWebPAnimation(encoded.bytes, encoded.size, 512, 128, 32, 2 * 1024 * 1024, checkAnimationFrame, &frames, &duration) == 2);
    assert(frames == 2 && duration == 200);
    assert(!TBWebPAnimation(encoded.bytes, encoded.size - 8, 512, 128, 32, 2 * 1024 * 1024, checkAnimationFrame, &frames, &duration));
    assert(!TBWebPAnimation(encoded.bytes, encoded.size, 128, 128, 32, 2 * 1024 * 1024, checkAnimationFrame, &frames, &duration));
    assert(!TBWebPAnimation(encoded.bytes, encoded.size, 512, 128, 32, 1024, checkAnimationFrame, &frames, &duration));
    // A range response can end inside a later frame. The first complete frame is still usable.
    checkFirstFrame(encoded.bytes, encoded.size - 8);
    int w = 0, h = 0;
    assert(!TBWebPPreview(encoded.bytes, 12, &w, &h));
    WebPDataClear(&encoded);
    WebPMuxDelete(mux);

    uint8_t oversized[1025 * 4] = {0}, *large = NULL;
    size_t size = WebPEncodeLosslessRGBA(oversized, 1025, 1, 1025 * 4, &large);
    assert(size && !TBWebPPreview(large, size, &w, &h));
    WebPFree(large);
    puts("Bounded WebP static and animated preview checks passed");
    return 0;
}
