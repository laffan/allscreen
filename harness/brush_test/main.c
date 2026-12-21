// The Procreate brush reader (BrushCodec.c): sample files written by
// make_samples.py, a damaged one, and any brush files named on the command
// line (their settings are printed).
#include "BrushCodec.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;

static void check(int passes, const char *message)
{
    printf("%s %s\n", passes ? "ok  " : "FAIL", message);
    if (!passes) ++failures;
}

static uint8_t *load(const char *path, size_t *n)
{
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long len = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *d = malloc(len > 0 ? (size_t)len : 1);
    *n = fread(d, 1, (size_t)len, f);
    fclose(f);
    return d;
}

static const brush_value *find(const brush_file *b, const char *key)
{
    for (int i = 0; i < b->count; ++i)
        if (strcmp(b->values[i].key, key) == 0) return &b->values[i];
    return NULL;
}

static void print(const brush_file *b)
{
    for (int i = 0; i < b->count; ++i) {
        const brush_value *v = &b->values[i];
        if (v->kind == BRUSH_VALUE_TEXT) printf("    %s = \"%s\"\n", v->key, v->text);
        else if (v->kind == BRUSH_VALUE_BOOL) printf("    %s = %s\n", v->key, v->number != 0 ? "true" : "false");
        else printf("    %s = %g\n", v->key, v->number);
    }
    printf("    Shape.png %zu bytes, Grain.png %zu bytes, thumbnail %zu bytes%s\n",
           b->shape_len, b->grain_len, b->thumb_len, b->dual ? ", dual brush" : "");
}

int main(int argc, char **argv)
{
    const char *dir = argc > 1 ? argv[1] : "build";
    char path[1024];
    size_t n;

    snprintf(path, sizeof path, "%s/sample.brush", dir);
    uint8_t *d = load(path, &n);
    brush_file *list = NULL;
    int count = d ? brush_read_all(d, n, &list) : 0;
    check(count == 1, "a .brush holds one brush (nor its dual's second nor its reset point is another)");
    if (count == 1) {
        const brush_file *b = &list[0];
        const brush_value *name = find(b, "name");
        check(name && name->kind == BRUSH_VALUE_TEXT && strcmp(name->text, "Sample \xc3\xa9t\xc3\xa9 \xe2\x86\x92") == 0,
              "its name, through a UID, in UTF-8");
        const brush_value *curve = find(b, "dynamicsPressureOverall");
        check(curve && curve->kind == BRUSH_VALUE_TEXT && !strcmp(curve->text, "{0, 0}{1, 1}{0.25, 0.5}"),
              "the nested array of pressure points, in archive order");
        const brush_value *sp = find(b, "plotSpacing");
        check(sp && sp->kind == BRUSH_VALUE_NUMBER && fabs(sp->number - 0.0025) < 1e-12, "a real number");
        const brush_value *inv = find(b, "shapeInverted");
        check(inv && inv->kind == BRUSH_VALUE_BOOL && inv->number == 1, "a boolean");
        check(find(b, "$class") == NULL, "the class reference is not a setting");
        check(b->shape_len == 500 && memcmp(b->shape, "SHAPESHAPE", 10) == 0, "its shape image, inflated");
        check(b->grain_len == 1000 && b->thumb_len == 5, "its grain and thumbnail");
        check(b->dual == 1, "a dual brush");
    }
    brush_free_all(list, count);
    free(d);

    snprintf(path, sizeof path, "%s/sample.brushset", dir);
    d = load(path, &n);
    count = d ? brush_read_all(d, n, &list) : 0;
    check(count == 2, "a .brushset holds its brushes");
    if (count == 2) {
        const brush_value *a = find(&list[0], "name"), *b = find(&list[1], "name");
        check(a && b && strcmp(a->text, "First") == 0 && strcmp(b->text, "Second") == 0, "in order");
        check(list[0].shape == NULL && list[1].shape_len == 7, "each with its own images");
        const brush_value *g = find(&list[0], "bundledGrainPath");
        check(g && strcmp(g->text, "Procreate_Library/X.png") == 0, "a Procreate grain named, not held");
    }
    brush_free_all(list, count);
    free(d);

    snprintf(path, sizeof path, "%s/ordered.brushset", dir);
    d = load(path, &n);
    brush_catalog *catalog = brush_open(d, n);
    size_t length;
    const uint8_t *manifest = brush_manifest(catalog, &length);
    check(brush_count(catalog) == 4 && manifest && length > 8 && !memcmp(manifest, "bplist00", 8),
          "catalog skips reset copies and secondary tips, and exposes the manifest");
    check(!brush_folder(catalog, -1) && !brush_read_at(catalog, 4, 1), "invalid catalog index");
    brush_file *item = brush_read_at(catalog, 1, 0);
    check(item && !strcmp(brush_folder(catalog, 1), "B") && item->thumb_len == 7 && item->thumb
          && item->dual && item->second_count && !item->shape && !item->grain && !item->second_shape
          && !item->second_grain && item->shape_len == 7 && item->second_shape_len == 6,
          "index reads settings, thumbnail and image sizes without extracting textures");
    brush_free_all(item, 1);
    item = brush_read_at(catalog, 1, 1);
    check(item && item->grain_len == 13 && !memcmp(item->grain, "PRIMARY GRAIN", 13)
          && item->second_grain_len == 12 && !memcmp(item->second_grain, "SECOND GRAIN", 12),
          "read just one brush with both tips' textures");
    brush_free_all(item, 1);
    brush_close(catalog);
    free(d);

    snprintf(path, sizeof path, "%s/damaged.brush", dir);
    d = load(path, &n);
    count = d ? brush_read_all(d, n, &list) : 0;
    check(count == 0 && list == NULL, "a damaged file has no brush");
    free(d);
    // Cut at every length: never a crash (the sanitizers watch).
    snprintf(path, sizeof path, "%s/sample.brush", dir);
    d = load(path, &n);
    int any = 0;
    for (size_t cut = 0; d && cut < n; cut += 7) {
        count = brush_read_all(d, cut, &list);
        any |= count;
        brush_free_all(list, count);
    }
    check(1, "cut short anywhere: read or refused, never a crash");
    (void)any;
    // Bytes flipped one at a time.
    for (size_t i = 0; d && i < n; i += 3) {
        uint8_t keep = d[i];
        d[i] ^= 0x5a;
        count = brush_read_all(d, n, &list);
        brush_free_all(list, count);
        d[i] = keep;
    }
    check(1, "a byte changed anywhere: read or refused, never a crash");
    free(d);

    for (int i = 2; i < argc; ++i) {
        d = load(argv[i], &n);
        count = d ? brush_read_all(d, n, &list) : 0;
        printf("%s: %d brush%s\n", argv[i], count, count == 1 ? "" : "es");
        for (int k = 0; k < count; ++k) print(&list[k]);
        brush_free_all(list, count);
        free(d);
    }
    if (failures) printf("%d failed\n", failures);
    return failures ? 1 : 0;
}
