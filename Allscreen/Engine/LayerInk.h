// LayerInk.h
//
// Allscreen: a layer's ink (coverage, one byte a pixel) cropped to where
// it has any, in plain C so a whole canvas is scanned quickly even in an
// unoptimised build (see LayerInk.swift).

#ifndef ALLSCREEN_LAYER_INK_H
#define ALLSCREEN_LAYER_INK_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The smallest rectangle holding every nonzero byte of a width x height
/// plane whose rows lie `stride` bytes apart: x0, y0 (inclusive), x1, y1
/// (exclusive) in out[0...3]. Returns 0, and an empty rectangle, when
/// every byte is zero.
int allscreen_ink_bounds(const uint8_t *plane, int width, int height, int stride, int32_t *out);

/// Lays `ink` (iw x ih coverage, rows top down) into `rgba` (a W x H
/// picture, 4 bytes a pixel, zeroed by the caller) as premultiplied black,
/// alpha the coverage, its top left at (x, y); what falls outside is cut.
void allscreen_ink_to_rgba(const uint8_t *ink, int iw, int ih, int x, int y, uint8_t *rgba, int W, int H);

#ifdef __cplusplus
}
#endif

#endif
