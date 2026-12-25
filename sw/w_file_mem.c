// Replaces w_file_stdc.c. The WAD is already in DDR, so lumps are used in place
// when every lump is word aligned (true for the id IWADs) and copied otherwise.
#include <string.h>
#include "doomtype.h"
#include "i_swap.h"
#include "m_misc.h"
#include "w_file.h"
#include "z_zone.h"
#include "hw.h"

extern wad_file_class_t stdc_wad_file;
extern unsigned int wad_size;

static wad_file_t *open_mem(char *path)
{
    (void)path;
    const byte *base = (const byte *)WAD_BASE;
    if (memcmp(base, "IWAD", 4) && memcmp(base, "PWAD", 4)) return NULL;
    if (!M_FileExists(path)) return NULL;
    const int *h = (const int *)base, *dir = (const int *)(base + h[2]);
    int aligned = !(h[2] & 3);
    for (int i = 0; aligned && i < h[1]; i++) if (dir[4 * i + 1] && (dir[4 * i] & 3)) aligned = 0;
    wad_file_t *w = Z_Malloc(sizeof *w, PU_STATIC, 0);
    w->file_class = &stdc_wad_file;
    w->mapped = aligned ? (byte *)base : NULL;
    w->length = wad_size;
    return w;
}
static void close_mem(wad_file_t *w) { Z_Free(w); }
static size_t read_mem(wad_file_t *w, unsigned int off, void *buf, size_t n)
{
    if (off >= w->length) return 0;
    if (n > w->length - off) n = w->length - off;
    memcpy(buf, (const byte *)WAD_BASE + off, n);
    return n;
}
wad_file_class_t stdc_wad_file = { open_mem, close_mem, read_mem };
