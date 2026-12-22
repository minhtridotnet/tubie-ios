#include "TBWebPPreview.h"
#include <stdlib.h>
#include <string.h>
#include <webp/demux.h>

uint8_t *TBWebPPreview(const uint8_t *bytes, size_t length, int *width, int *height)
{
    if (!bytes || !width || !height || length < 12 || length > 2 * 1024 * 1024 ||
        memcmp(bytes, "RIFF", 4) || memcmp(bytes + 8, "WEBP", 4)) return NULL;
    WebPData data = { bytes, length };
    WebPDemuxState state;
    WebPDemuxer *demux = WebPDemuxPartial(&data, &state);
    if (!demux) return NULL;
    uint8_t *result = NULL;
    WebPIterator frame;
    memset(&frame, 0, sizeof(frame));
    int haveFrame = 0;
    WebPDecoderConfig config;
    int haveConfig = WebPInitDecoderConfig(&config);
    if (!haveConfig || state < WEBP_DEMUX_PARSED_HEADER) goto done;
    uint32_t w = WebPDemuxGetI(demux, WEBP_FF_CANVAS_WIDTH);
    uint32_t h = WebPDemuxGetI(demux, WEBP_FF_CANVAS_HEIGHT);
    if (!w || !h || w > 1024 || h > 1024) goto done;
    haveFrame = WebPDemuxGetFrame(demux, 1, &frame);
    if (!haveFrame || !frame.complete || frame.width <= 0 || frame.height <= 0 || frame.x_offset < 0 || frame.y_offset < 0 ||
        (uint32_t)frame.width > w || (uint32_t)frame.height > h || (uint32_t)frame.x_offset > w - frame.width ||
        (uint32_t)frame.y_offset > h - frame.height) goto done;
    if (WebPGetFeatures(frame.fragment.bytes, frame.fragment.size, &config.input) != VP8_STATUS_OK ||
        config.input.width != frame.width || config.input.height != frame.height) goto done;

    // Scale the frame's rectangle along with the canvas, including transparent space around it.
    uint32_t longest = w > h ? w : h;
    uint32_t scale = longest > 192 ? longest : 192;
    int outW = (int)((w * 192 + scale - 1) / scale), outH = (int)((h * 192 + scale - 1) / scale);
    int x = frame.x_offset * 192 / scale, y = frame.y_offset * 192 / scale;
    int right = ((frame.x_offset + frame.width) * 192 + scale - 1) / scale;
    int bottom = ((frame.y_offset + frame.height) * 192 + scale - 1) / scale;
    config.output.colorspace = MODE_rgbA;
    config.options.use_scaling = 1;
    config.options.scaled_width = right - x;
    config.options.scaled_height = bottom - y;
    if (WebPDecode(frame.fragment.bytes, frame.fragment.size, &config) != VP8_STATUS_OK) goto done;
    if (config.output.width != right - x || config.output.height != bottom - y || !config.output.u.RGBA.rgba ||
        config.output.u.RGBA.stride < (right - x) * 4) goto done;
    result = calloc((size_t)outW * outH, 4);
    if (!result) goto done;
    for (int row = 0; row < bottom - y; row++) {
        memcpy(result + ((size_t)(y + row) * outW + x) * 4,
               config.output.u.RGBA.rgba + (size_t)row * config.output.u.RGBA.stride, (size_t)(right - x) * 4);
    }
    *width = outW;
    *height = outH;
done:
    if (haveConfig) WebPFreeDecBuffer(&config.output);
    if (haveFrame) WebPDemuxReleaseIterator(&frame);
    WebPDemuxDelete(demux);
    return result;
}

int TBWebPAnimation(const uint8_t *bytes, size_t length, int maxCanvas, int maxSide, int maxFrames,
                    size_t budget, TBWebPFrameCallback callback, void *context, int *durationMs)
{
    if (!bytes || length < 12 || length > 2 * 1024 * 1024 || memcmp(bytes, "RIFF", 4) || memcmp(bytes + 8, "WEBP", 4) ||
        maxCanvas <= 0 || maxCanvas > 1024 || maxSide <= 0 || maxSide > 192 || maxFrames < 2 || maxFrames > 48 || !callback || !durationMs) return 0;
    WebPData data = { bytes, length };
    WebPDemuxer *demux = WebPDemux(&data);
    if (!demux) return 0;
    uint32_t w = WebPDemuxGetI(demux, WEBP_FF_CANVAS_WIDTH), h = WebPDemuxGetI(demux, WEBP_FF_CANVAS_HEIGHT);
    uint32_t count = WebPDemuxGetI(demux, WEBP_FF_FRAME_COUNT);
    int result = 0;
    WebPAnimDecoder *decoder = NULL;
    uint8_t *scaled = NULL;
    if (!w || !h || w > (uint32_t)maxCanvas || h > (uint32_t)maxCanvas || count < 2 || count > 120) goto done;
    int delays[120], total = 0;
    WebPIterator frame;
    if (!WebPDemuxGetFrame(demux, 1, &frame)) goto done;
    uint32_t i = 0;
    do {
        if (!frame.complete || i >= count || frame.duration < 0 || frame.duration > 12000) break;
        delays[i++] = frame.duration < 11 ? 100 : frame.duration;
        total += delays[i - 1];
    } while (total <= 12000 && WebPDemuxNextFrame(&frame));
    WebPDemuxReleaseIterator(&frame);
    if (i != count || total <= 0 || total > 12000) goto done;

    uint32_t longest = w > h ? w : h;
    uint32_t scale = longest > (uint32_t)maxSide ? longest : (uint32_t)maxSide;
    int outW = (int)((w * maxSide + scale - 1) / scale), outH = (int)((h * maxSide + scale - 1) / scale);
    size_t frameBytes = (size_t)outW * outH * 4;
    size_t available = budget / frameBytes;
    int samples = (total + 99) / 100;  // at most ten frames per second
    if (samples < 2) samples = 2;
    if (samples > maxFrames) samples = maxFrames;
    if ((size_t)samples > available) samples = (int)available;
    if (samples < 2) goto done;
    scaled = malloc(frameBytes);
    if (!scaled) goto done;
    WebPAnimDecoderOptions options;
    if (!WebPAnimDecoderOptionsInit(&options)) goto done;
    options.color_mode = MODE_rgbA;
    options.use_threads = 0;
    decoder = WebPAnimDecoderNew(&data, &options);
    if (!decoder) goto done;
    int sample = 0, end = 0;
    for (i = 0; i < count; i++) {
        uint8_t *pixels = NULL;
        int timestamp = 0;
        if (!WebPAnimDecoderGetNext(decoder, &pixels, &timestamp) || !pixels) goto done;
        end += delays[i];
        if (sample >= samples || sample * total / samples >= end) continue;
        for (int y = 0; y < outH; y++) {
            size_t sourceY = (size_t)y * h / outH;
            for (int x = 0; x < outW; x++) {
                size_t sourceX = (size_t)x * w / outW;
                memcpy(scaled + ((size_t)y * outW + x) * 4, pixels + (sourceY * w + sourceX) * 4, 4);
            }
        }
        do {
            if (!callback(scaled, outW, outH, context)) goto done;
            sample++;
        } while (sample < samples && sample * total / samples < end);
    }
    if (sample == samples) { *durationMs = total; result = samples; }
done:
    if (decoder) WebPAnimDecoderDelete(decoder);
    free(scaled);
    WebPDemuxDelete(demux);
    return result;
}
