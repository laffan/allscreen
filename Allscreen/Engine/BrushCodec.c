// BrushCodec.c
//
// Procreate brush files: a zip archive's central directory, its stored and
// deflated entries (zlib), and a binary property list (bplist00) written
// by NSKeyedArchiver, from which the root object's settings are read. See
// BrushCodec.h. Every offset is checked against the bytes there are, so a
// damaged file gives no brush rather than a crash.

#include "BrushCodec.h"

#include <stdlib.h>
#include <string.h>
// zlib is in every Apple SDK (the app links it with -lz) and on Linux.
#include <zlib.h>

// An entry larger than this is not read (a brush's images are a few MB).
#define BRUSH_ENTRY_MAX (64u << 20)
#define BRUSH_MAX_VALUES 512

static uint32_t le16(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8; }
static uint32_t le32(const uint8_t *p) { return le16(p) | le16(p + 2) << 16; }

// ---------------------------------------------------------------------------
// Zip
// ---------------------------------------------------------------------------

typedef struct {
    const uint8_t *name;
    size_t name_len;
    uint32_t method;
    uint32_t csize, usize, crc;
    uint32_t local;     // offset of the local header
} zip_entry;

typedef struct {
    const uint8_t *data;
    size_t n;
    zip_entry *entries;
    int count;
} zip_dir;

static int zip_open(const uint8_t *data, size_t n, zip_dir *z)
{
    memset(z, 0, sizeof *z);
    z->data = data;
    z->n = n;
    if (n < 22) return 0;
    // The end of central directory record, within the last 64 KB (its comment).
    size_t lo = n > 65557 ? n - 65557 : 0;
    size_t eocd = (size_t)-1;
    for (size_t i = n - 22 + 1; i-- > lo;) {
        if (le32(data + i) == 0x06054b50u) { eocd = i; break; }
    }
    if (eocd == (size_t)-1) return 0;
    uint32_t total = le16(data + eocd + 10);
    uint32_t cd_size = le32(data + eocd + 12);
    uint32_t cd_off = le32(data + eocd + 16);
    if (total == 0xFFFF || cd_off == 0xFFFFFFFFu) return 0;   // zip64: never a brush
    if ((size_t)cd_off > n || (size_t)cd_size > n - cd_off) return 0;
    z->entries = calloc(total ? total : 1, sizeof(zip_entry));
    if (!z->entries) return 0;
    size_t p = cd_off, end = (size_t)cd_off + cd_size;
    for (uint32_t i = 0; i < total; ++i) {
        if (p + 46 > end || le32(data + p) != 0x02014b50u) break;
        zip_entry *e = &z->entries[z->count];
        e->method = le16(data + p + 10);
        e->crc = le32(data + p + 16);
        e->csize = le32(data + p + 20);
        e->usize = le32(data + p + 24);
        size_t nl = le16(data + p + 28), xl = le16(data + p + 30), cl = le16(data + p + 32);
        e->local = le32(data + p + 42);
        if (p + 46 + nl + xl + cl > end) break;
        e->name = data + p + 46;
        e->name_len = nl;
        z->count++;
        p += 46 + nl + xl + cl;
    }
    if (z->count == 0) { free(z->entries); z->entries = NULL; }
    return z->count > 0;
}

static int name_is(const zip_entry *e, const char *prefix, const char *name)
{
    size_t a = strlen(prefix), b = strlen(name);
    return e->name_len == a + b && memcmp(e->name, prefix, a) == 0 && memcmp(e->name + a, name, b) == 0;
}

static const zip_entry *zip_find(const zip_dir *z, const char *prefix, const char *name)
{
    for (int i = 0; i < z->count; ++i)
        if (name_is(&z->entries[i], prefix, name)) return &z->entries[i];
    return NULL;
}

// The entry's bytes (malloc'd), or NULL.
static uint8_t *zip_read(const zip_dir *z, const zip_entry *e, size_t *len)
{
    *len = 0;
    if (!e || e->usize > BRUSH_ENTRY_MAX) return NULL;
    size_t p = e->local;
    if (p + 30 > z->n || le32(z->data + p) != 0x04034b50u) return NULL;
    size_t start = p + 30 + le16(z->data + p + 26) + le16(z->data + p + 28);
    if (start > z->n || e->csize > z->n - start) return NULL;
    const uint8_t *src = z->data + start;
    uint8_t *out = malloc(e->usize ? e->usize : 1);
    if (!out) return NULL;
    if (e->method == 0) {
        if (e->csize != e->usize) { free(out); return NULL; }
        memcpy(out, src, e->usize);
    } else if (e->method == 8) {
        z_stream s;
        memset(&s, 0, sizeof s);
        if (inflateInit2(&s, -MAX_WBITS) != Z_OK) { free(out); return NULL; }
        s.next_in = (Bytef *)src;
        s.avail_in = e->csize;
        s.next_out = out;
        s.avail_out = e->usize;
        int rc = inflate(&s, Z_FINISH);
        size_t got = s.total_out;
        inflateEnd(&s);
        if ((rc != Z_STREAM_END && rc != Z_OK && rc != Z_BUF_ERROR) || got != e->usize) { free(out); return NULL; }
    } else {
        free(out);
        return NULL;
    }
    if (crc32(0, out, e->usize) != e->crc) { free(out); return NULL; }
    *len = e->usize;
    return out;
}

// ---------------------------------------------------------------------------
// Binary property list (bplist00)
// ---------------------------------------------------------------------------

typedef struct {
    const uint8_t *d;
    size_t n;
    int off_size, ref_size;
    uint64_t count, top, table;
} bplist;

static uint64_t be_uint(const uint8_t *p, int size)
{
    uint64_t v = 0;
    for (int i = 0; i < size; ++i) v = v << 8 | p[i];
    return v;
}

static int bp_open(const uint8_t *d, size_t n, bplist *b)
{
    if (n < 8 + 32 || memcmp(d, "bplist00", 8) != 0) return 0;
    const uint8_t *t = d + n - 32;
    b->d = d;
    b->n = n;
    b->off_size = t[6];
    b->ref_size = t[7];
    b->count = be_uint(t + 8, 8);
    b->top = be_uint(t + 16, 8);
    b->table = be_uint(t + 24, 8);
    if (b->off_size < 1 || b->off_size > 8 || b->ref_size < 1 || b->ref_size > 8) return 0;
    if (b->count == 0 || b->count > n || b->top >= b->count) return 0;
    if (b->table > n - 32 || b->count * (uint64_t)b->off_size > n - 32 - b->table) return 0;
    return 1;
}

// Where object `i` starts, or 0 (never a valid object's offset).
static size_t bp_at(const bplist *b, uint64_t i)
{
    if (i >= b->count) return 0;
    uint64_t o = be_uint(b->d + b->table + i * b->off_size, b->off_size);
    return o >= 8 && o < b->table ? (size_t)o : 0;
}

// An object's element count and where its contents start (strings,
// data, arrays, dictionaries). 0 when damaged.
static int bp_count(const bplist *b, size_t at, uint64_t *count, size_t *body)
{
    uint8_t m = b->d[at];
    uint64_t c = m & 15;
    size_t p = at + 1;
    if (c == 15) {
        if (p >= b->table) return 0;
        uint8_t im = b->d[p];
        if ((im >> 4) != 1) return 0;
        int size = 1 << (im & 15);
        if (size > 8 || p + 1 + size > b->table) return 0;
        c = be_uint(b->d + p + 1, size);
        p += 1 + size;
    }
    *count = c;
    *body = p;
    return 1;
}

static uint64_t bp_ref(const bplist *b, size_t body, uint64_t k)
{
    return be_uint(b->d + body + k * b->ref_size, b->ref_size);
}

// A UID's value (NSKeyedArchiver's object references), or -1.
static int64_t bp_uid(const bplist *b, size_t at)
{
    uint8_t m = b->d[at];
    if ((m >> 4) != 8) return -1;
    int size = (m & 15) + 1;
    if (at + 1 + size > b->table || size > 8) return -1;
    return (int64_t)be_uint(b->d + at + 1, size);
}

// A string object into UTF-8 (NUL-terminated, cut to fit). 0 if not one.
static int bp_string(const bplist *b, size_t at, char *out, size_t cap)
{
    uint8_t type = b->d[at] >> 4;
    uint64_t count;
    size_t body;
    if ((type != 5 && type != 6) || !bp_count(b, at, &count, &body)) return 0;
    size_t w = 0;
    if (type == 5) {
        if (count > b->table - body) return 0;
        for (uint64_t i = 0; i < count && w + 1 < cap; ++i) out[w++] = (char)b->d[body + i];
    } else {
        if (count > (b->table - body) / 2) return 0;
        for (uint64_t i = 0; i < count; ++i) {
            uint32_t c = (uint32_t)be_uint(b->d + body + 2 * i, 2);
            if (c >= 0xD800 && c < 0xDC00 && i + 1 < count) {
                uint32_t lo = (uint32_t)be_uint(b->d + body + 2 * (i + 1), 2);
                if (lo >= 0xDC00 && lo < 0xE000) { c = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00); ++i; }
            }
            char tmp[4];
            size_t k;
            if (c < 0x80) { tmp[0] = (char)c; k = 1; }
            else if (c < 0x800) { tmp[0] = (char)(0xC0 | c >> 6); tmp[1] = (char)(0x80 | (c & 63)); k = 2; }
            else if (c < 0x10000) {
                tmp[0] = (char)(0xE0 | c >> 12); tmp[1] = (char)(0x80 | (c >> 6 & 63)); tmp[2] = (char)(0x80 | (c & 63)); k = 3;
            } else {
                tmp[0] = (char)(0xF0 | c >> 18); tmp[1] = (char)(0x80 | (c >> 12 & 63));
                tmp[2] = (char)(0x80 | (c >> 6 & 63)); tmp[3] = (char)(0x80 | (c & 63)); k = 4;
            }
            if (w + k + 1 > cap) break;
            memcpy(out + w, tmp, k);
            w += k;
        }
    }
    out[w] = 0;
    return 1;
}

// A number or boolean object: its kind (BRUSH_VALUE_NUMBER or _BOOL) and
// value, or -1 if it is neither.
static int bp_number(const bplist *b, size_t at, double *v)
{
    uint8_t m = b->d[at];
    uint8_t type = m >> 4;
    if (m == 0x08 || m == 0x09) { *v = m == 0x09; return BRUSH_VALUE_BOOL; }
    int size = 1 << (m & 15);
    if (at + 1 + size > b->table) return -1;
    if (type == 1 && size <= 8) {
        uint64_t u = be_uint(b->d + at + 1, size);
        *v = size == 8 ? (double)(int64_t)u : (double)u;
        return BRUSH_VALUE_NUMBER;
    }
    if (type == 2 && (size == 4 || size == 8)) {
        uint64_t u = be_uint(b->d + at + 1, size);
        if (size == 4) { uint32_t u32 = (uint32_t)u; float f; memcpy(&f, &u32, 4); *v = f; }
        else { double f; memcpy(&f, &u, 8); *v = f; }
        return BRUSH_VALUE_NUMBER;
    }
    return -1;
}

// In dictionary object `dict`, the object under the string key `key` (its
// offset), or 0.
static size_t bp_dict_get(const bplist *b, size_t dict, const char *key)
{
    if ((b->d[dict] >> 4) != 13) return 0;
    uint64_t count;
    size_t body;
    if (!bp_count(b, dict, &count, &body) || count > (b->table - body) / (2 * b->ref_size)) return 0;
    char name[128];
    for (uint64_t k = 0; k < count; ++k) {
        size_t ka = bp_at(b, bp_ref(b, body, k));
        if (ka && bp_string(b, ka, name, sizeof name) && strcmp(name, key) == 0)
            return bp_at(b, bp_ref(b, body, count + k));
    }
    return 0;
}

static size_t bp_resolve(const bplist *b, size_t at, size_t objects, uint64_t count)
{
    int64_t uid = at ? bp_uid(b, at) : -1;
    if (uid <= 0 || (uint64_t)uid >= count) return 0;
    return bp_at(b, bp_ref(b, objects, (uint64_t)uid));
}

// Pressure curves are keyed objects, with points -> NSArray -> NS.objects
// -> point strings. Keep these strings together under the original key.
// Follow only this fixed path, never deserialize an arbitrary object graph.
static int bp_curve(const bplist *b, size_t at, size_t objects, uint64_t count, brush_value *v)
{
    if (strncmp(v->key, "dynamicsPressure", 16) != 0 || (b->d[at] >> 4) != 13) return 0;
    size_t points = bp_resolve(b, bp_dict_get(b, at, "points"), objects, count);
    if (!points) return 0;
    size_t array = bp_dict_get(b, points, "NS.objects"), body;
    uint64_t n;
    if (!array || (b->d[array] >> 4) != 10 || !bp_count(b, array, &n, &body)
        || n < 2 || n > 10 || n > (b->table - body) / b->ref_size) return 0;
    size_t used = 0;
    for (uint64_t i = 0; i < n; ++i) {
        size_t ref = bp_at(b, bp_ref(b, body, i));
        size_t point = bp_resolve(b, ref, objects, count);
        char pair[64];
        if (!point || !bp_string(b, point, pair, sizeof pair)) return 0;
        size_t len = strlen(pair);
        if (len < 5 || pair[0] != '{' || pair[len - 1] != '}' || used + len >= sizeof v->text) return 0;
        memcpy(v->text + used, pair, len + 1);
        used += len;
    }
    return 1;
}

// The archive's root object's settings into `out`.
static int read_archive(const uint8_t *d, size_t n, brush_file *out)
{
    bplist b;
    if (!bp_open(d, n, &b)) return 0;
    size_t top = bp_at(&b, b.top);
    if (!top) return 0;
    size_t objects = bp_dict_get(&b, top, "$objects");
    size_t tops = bp_dict_get(&b, top, "$top");
    if (!objects || !tops || (b.d[objects] >> 4) != 10) return 0;
    uint64_t ocount;
    size_t obody;
    if (!bp_count(&b, objects, &ocount, &obody) || ocount > (b.table - obody) / b.ref_size) return 0;
    size_t rootRef = bp_dict_get(&b, tops, "root");
    int64_t rootUID = rootRef ? bp_uid(&b, rootRef) : -1;
    if (rootUID < 0 || (uint64_t)rootUID >= ocount) return 0;
    size_t root = bp_at(&b, bp_ref(&b, obody, (uint64_t)rootUID));
    if (!root || (b.d[root] >> 4) != 13) return 0;

    uint64_t count;
    size_t body;
    if (!bp_count(&b, root, &count, &body) || count > (b.table - body) / (2 * b.ref_size)) return 0;
    out->values = calloc(count ? (count < BRUSH_MAX_VALUES ? count : BRUSH_MAX_VALUES) : 1, sizeof(brush_value));
    if (!out->values) return 0;
    for (uint64_t k = 0; k < count && out->count < BRUSH_MAX_VALUES; ++k) {
        brush_value *v = &out->values[out->count];
        size_t ka = bp_at(&b, bp_ref(&b, body, k));
        size_t va = bp_at(&b, bp_ref(&b, body, count + k));
        if (!ka || !va || !bp_string(&b, ka, v->key, sizeof v->key)) continue;
        // An object (a string, or a boxed number) is referenced by UID.
        int64_t uid = bp_uid(&b, va);
        if (uid >= 0) {
            if ((uint64_t)uid >= ocount) continue;
            va = bp_at(&b, bp_ref(&b, obody, (uint64_t)uid));
            if (!va) continue;
        }
        double num;
        int kind = bp_number(&b, va, &num);
        if (kind >= 0) {
            v->kind = kind;
            v->number = num;
            out->count++;
        } else if (bp_string(&b, va, v->text, sizeof v->text) || bp_curve(&b, va, obody, ocount, v)) {
            if (strcmp(v->text, "$null") == 0) continue;
            v->kind = BRUSH_VALUE_TEXT;
            out->count++;
        }
    }
    return 1;
}

// ---------------------------------------------------------------------------
// Brushes
// ---------------------------------------------------------------------------

// Whether a Brush.archive at `prefix` is a dual brush's second (in a
// folder named Sub and digits), which belongs to the brush above it.
static int is_sub(const uint8_t *name, size_t len)
{
    // name ends "/Brush.archive"; its folder is the component before.
    size_t end = len - strlen("Brush.archive");
    if (end == 0) return 0;
    size_t start = end - 1;
    while (start > 0 && name[start - 1] != '/') --start;
    size_t fl = end - 1 - start;
    if (fl < 4 || memcmp(name + start, "Sub", 3) != 0) return 0;
    for (size_t i = start + 3; i < end - 1; ++i)
        if (name[i] < '0' || name[i] > '9') return 0;
    return 1;
}

// Whether the Brush.archive in folder `prefix` ("" or ending in a slash)
// is a brush's reset point: the brush as its maker left it, kept whole in
// a folder named Reset beside the brush as it is now.
static int is_reset(const zip_dir *z, const char *prefix)
{
    const char *folder = "Reset/";
    size_t len = strlen(prefix), fl = strlen(folder);
    if (len < fl || strcmp(prefix + len - fl, folder) != 0) return 0;
    if (len > fl && prefix[len - fl - 1] != '/') return 0;
    char above[512];
    memcpy(above, prefix, len - fl);
    above[len - fl] = 0;
    return zip_find(z, above, "Brush.archive") != NULL;
}

struct brush_catalog {
    zip_dir zip;
    char **folders;
    int count;
    uint8_t *manifest;
    size_t manifest_len;
};

void brush_close(brush_catalog *c)
{
    if (!c) return;
    for (int i = 0; i < c->count; ++i) free(c->folders[i]);
    free(c->folders);
    free(c->manifest);
    free(c->zip.entries);
    free(c);
}

brush_catalog *brush_open(const uint8_t *data, size_t n)
{
    brush_catalog *c = calloc(1, sizeof *c);
    if (!c || !data || !zip_open(data, n, &c->zip)) { free(c); return NULL; }
    const zip_dir *z = &c->zip;
    c->folders = calloc(z->count, sizeof *c->folders);
    if (!c->folders) { brush_close(c); return NULL; }
    const zip_entry *manifest = zip_find(z, "", "brushset.plist");
    if (manifest && manifest->usize <= (4u << 20))
        c->manifest = zip_read(z, manifest, &c->manifest_len);

    const char *archive = "Brush.archive";
    size_t al = strlen(archive);
    for (int i = 0; i < z->count; ++i) {
        const zip_entry *e = &z->entries[i];
        if (e->name_len < al || memcmp(e->name + e->name_len - al, archive, al) != 0) continue;
        size_t pl = e->name_len - al;
        if (pl >= 512 || (pl && e->name[pl - 1] != '/') || memchr(e->name, 0, pl)) continue;
        if (is_sub(e->name, e->name_len)) continue;
        char prefix[512];
        memcpy(prefix, e->name, pl);
        prefix[pl] = 0;
        if (is_reset(z, prefix)) continue;
        // Keep the exact directory name. Never use it as a filesystem path.
        if (pl) prefix[pl - 1] = 0;
        char *folder = malloc(pl + 1);
        if (!folder) { brush_close(c); return NULL; }
        strcpy(folder, prefix);
        c->folders[c->count++] = folder;
    }
    if (!c->count) { brush_close(c); return NULL; }
    return c;
}

int brush_count(const brush_catalog *c) { return c ? c->count : 0; }

const char *brush_folder(const brush_catalog *c, int index)
{
    return c && index >= 0 && index < c->count ? c->folders[index] : NULL;
}

const uint8_t *brush_manifest(const brush_catalog *c, size_t *length)
{
    *length = c ? c->manifest_len : 0;
    return c ? c->manifest : NULL;
}

static int read_tip(const zip_dir *z, const char *prefix, brush_file *b)
{
    size_t len;
    uint8_t *bytes = zip_read(z, zip_find(z, prefix, "Brush.archive"), &len);
    if (!bytes) return 0;
    int ok = read_archive(bytes, len, b) && b->count > 0;
    free(bytes);
    return ok;
}

// A missing image may be a named preset. A damaged embedded image must
// never silently turn into a preset or a plain tip.
static int image_entry(const zip_dir *z, const char *prefix, const char *name,
                       int images, uint8_t **out, size_t *len)
{
    const zip_entry *e = zip_find(z, prefix, name);
    if (!e) return 1;
    if (!e->usize || e->usize > BRUSH_ENTRY_MAX || (e->method != 0 && e->method != 8)) return 0;
    *len = e->usize;
    if (images) *out = zip_read(z, e, len);
    return !images || *out != NULL;
}

brush_file *brush_read_at(const brush_catalog *c, int index, int images)
{
    const char *folder = brush_folder(c, index);
    if (!folder) return NULL;
    const zip_dir *z = &c->zip;
    brush_file *b = calloc(1, sizeof *b);
    if (!b) return NULL;
    char prefix[520];
    strcpy(prefix, folder);
    if (*prefix) strcat(prefix, "/");
    if (!read_tip(z, prefix, b)
        || !image_entry(z, prefix, "Shape.png", images, &b->shape, &b->shape_len)
        || !image_entry(z, prefix, "Grain.png", images, &b->grain, &b->grain_len)) goto fail;
    b->thumb = zip_read(z, zip_find(z, prefix, "QuickLook/Thumbnail.png"), &b->thumb_len);

    strcat(prefix, "Sub01/");
    if (zip_find(z, prefix, "Brush.archive")) {
        brush_file s = {0};
        int ok = read_tip(z, prefix, &s);
        b->dual = 1;
        b->second_values = s.values;
        b->second_count = s.count;
        if (!ok || !image_entry(z, prefix, "Shape.png", images, &b->second_shape, &b->second_shape_len)
                || !image_entry(z, prefix, "Grain.png", images, &b->second_grain, &b->second_grain_len)) goto fail;
    }
    return b;
fail:
    brush_free_all(b, 1);
    return NULL;
}

int brush_read_all(const uint8_t *data, size_t n, brush_file **out)
{
    *out = NULL;
    brush_catalog *c = brush_open(data, n);
    if (!c) return 0;
    brush_file *list = calloc(c->count, sizeof *list);
    int count = 0;
    for (int i = 0; list && i < c->count; ++i) {
        brush_file *b = brush_read_at(c, i, 1);
        if (!b) continue;
        list[count++] = *b;
        free(b);
    }
    brush_close(c);
    if (!count) free(list);
    else *out = list;
    return count;
}

void brush_free_all(brush_file *brushes, int count)
{
    if (!brushes) return;
    for (int i = 0; i < count; ++i) {
        free(brushes[i].values);
        free(brushes[i].shape);
        free(brushes[i].grain);
        free(brushes[i].thumb);
        free(brushes[i].second_values);
        free(brushes[i].second_shape);
        free(brushes[i].second_grain);
    }
    free(brushes);
}
