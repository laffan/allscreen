// LayerInk.c (see LayerInk.h)

#include "LayerInk.h"

#include <stddef.h>
#include <string.h>

// The first nonzero byte in row[from, to), or -1. Eight bytes at a time
// once aligned (most rows of a layer are empty).
static int first_nonzero(const uint8_t *row, int from, int to)
{
    int x = from;
    while (x < to && ((uintptr_t)(row + x) & 7u) != 0) {
        if (row[x] != 0) return x;
        x++;
    }
    while (x + 8 <= to) {
        uint64_t v;
        memcpy(&v, row + x, 8);
        if (v != 0) break;
        x += 8;
    }
    while (x < to) {
        if (row[x] != 0) return x;
        x++;
    }
    return -1;
}

// The last nonzero byte in row[from, to), or -1.
static int last_nonzero(const uint8_t *row, int from, int to)
{
    int x = to;
    while (x > from && ((uintptr_t)(row + x) & 7u) != 0) {
        if (row[x - 1] != 0) return x - 1;
        x--;
    }
    while (x - 8 >= from) {
        uint64_t v;
        memcpy(&v, row + x - 8, 8);
        if (v != 0) break;
        x -= 8;
    }
    while (x > from) {
        if (row[x - 1] != 0) return x - 1;
        x--;
    }
    return -1;
}

int allscreen_ink_bounds(const uint8_t *plane, int width, int height, int stride, int32_t *out)
{
    int x0 = width, y0 = height, x1 = 0, y1 = 0;
    for (int y = 0; plane != NULL && y < height; y++) {
        const uint8_t *row = plane + (size_t)y * (size_t)stride;
        int f = first_nonzero(row, 0, width);
        if (f < 0) continue;
        if (y < y0) y0 = y;
        y1 = y + 1;
        if (f < x0) x0 = f;
        // Only a byte past the right edge so far can move it.
        int l = last_nonzero(row, f > x1 ? f : x1, width);
        if (l >= 0 && l + 1 > x1) x1 = l + 1;
    }
    if (y1 <= y0 || x1 <= x0) {
        out[0] = out[1] = out[2] = out[3] = 0;
        return 0;
    }
    out[0] = x0;
    out[1] = y0;
    out[2] = x1;
    out[3] = y1;
    return 1;
}

void allscreen_ink_to_rgba(const uint8_t *ink, int iw, int ih, int x, int y, uint8_t *rgba, int W, int H)
{
    if (ink == NULL || rgba == NULL) return;
    int x0 = x < 0 ? 0 : x, y0 = y < 0 ? 0 : y;
    int x1 = x + iw < W ? x + iw : W, y1 = y + ih < H ? y + ih : H;
    for (int py = y0; py < y1; py++) {
        const uint8_t *src = ink + (size_t)(py - y) * (size_t)iw + (size_t)(x0 - x);
        uint8_t *dst = rgba + ((size_t)py * (size_t)W + (size_t)x0) * 4;
        for (int px = x0; px < x1; px++, src++, dst += 4) dst[3] = *src;
    }
}
