// BrushCodec.h
//
// Reads Procreate brush files (.brush, and the .brushset that holds
// several) for the Imported brushes (ImportedBrushes.swift). A brush file
// is a zip archive: Brush.archive, the brush's settings as an
// NSKeyedArchiver binary property list (its root object, class
// SilicaBrush), with Shape.png (the tip) and Grain.png (the texture
// inside it) when the brush has its own, QuickLook/Thumbnail.png (its
// stroke as Procreate shows it) and, for a dual brush, the second brush in
// Sub01/. A brush set holds one such folder per brush.
//
// The format is not published: this reads what the files hold, and the
// settings' meanings are worked out in BrushTip.swift. Plain C (with
// zlib), so it builds for the app and for the harness on Linux.

#ifndef CARNET_BRUSH_CODEC_H
#define CARNET_BRUSH_CODEC_H

#include <stddef.h>
#include <stdint.h>

#define BRUSH_VALUE_NUMBER 0
#define BRUSH_VALUE_BOOL   1
#define BRUSH_VALUE_TEXT   2

/// One of the brush's settings, by Procreate's own name for it.
typedef struct {
    char key[64];
    int kind;           // BRUSH_VALUE_*
    double number;      // a number, or 1 / 0 for a boolean
    char text[256];     // UTF-8 (BRUSH_VALUE_TEXT)
} brush_value;

typedef struct {
    brush_value *values;    // the root SilicaBrush's settings
    int count;
    uint8_t *shape;         // Shape.png, or NULL: none in the file
    size_t shape_len;
    uint8_t *grain;         // Grain.png, or NULL
    size_t grain_len;
    uint8_t *thumb;         // QuickLook/Thumbnail.png, or NULL
    size_t thumb_len;
    int dual;               // 1: a dual brush (a second brush in Sub01/)
    // A dual brush's second brush, from Sub01/ (second_count 0: none read):
    // its settings and its own images, as the first's.
    brush_value *second_values;
    int second_count;
    uint8_t *second_shape;
    size_t second_shape_len;
    uint8_t *second_grain;
    size_t second_grain_len;
} brush_file;

/// A directory over borrowed bytes. Keep data alive until brush_close.
/// Only live, primary brushes have indices. The manifest, when present,
/// gives their display order by folder name (without a trailing slash).
typedef struct brush_catalog brush_catalog;
brush_catalog *brush_open(const uint8_t *data, size_t n);
void brush_close(brush_catalog *catalog);
int brush_count(const brush_catalog *catalog);
const char *brush_folder(const brush_catalog *catalog, int index);
const uint8_t *brush_manifest(const brush_catalog *catalog, size_t *length);

/// Read one indexed brush. With images == 0 the settings and thumbnail
/// are still read, but shape and grain have lengths only (both tips).
/// The returned brush is owned by the caller. Free with brush_free_all(b, 1).
brush_file *brush_read_at(const brush_catalog *catalog, int index, int images);

/// Every brush in a .brush or .brushset file's bytes, in the order the
/// archive lists them. Returns how many were read (0: not a brush file,
/// or damaged; *out is then NULL). Free with brush_free_all.
int brush_read_all(const uint8_t *data, size_t n, brush_file **out);

void brush_free_all(brush_file *brushes, int count);

#endif
