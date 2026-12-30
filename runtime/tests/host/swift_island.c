/* Exercise the real metadata walker and W^X window with synthetic distributed
 * functions. Repeated targets straddle chunk boundaries in the sorted walk.
 * The image and its metadata stay registered for the life of this process. */
#include "hao/runtime.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

static size_t target_index(size_t i, size_t nt)
{
    /* Two runs of fields in opposite order naming the same functions. */
    return i < nt ? nt - i - 1 : i - nt;
}

static bool check(size_t nt)
{
    size_t n = 2 * nt;
    size_t len = (n * 28 + nt * 4 + 4095) & ~(size_t)4095;
    uint32_t *records = mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    hao_image *im = calloc(1, sizeof *im);
    if (records == MAP_FAILED || !im) return false;
    uint32_t *fields = records + n * 5, *code = fields + n * 2;
    im->nfstarts = nt;
    im->fstarts = malloc(nt * sizeof *im->fstarts);
    if (!im->fstarts) return false;
    for (size_t i = 0; i < nt; i++) im->fstarts[i] = (uintptr_t)&code[i];
    for (size_t i = 0; i < n; i++) {
        uint32_t *r = records + i * 5, *field = fields + i * 2;
        r[3] = (uint32_t)((uintptr_t)field - (uintptr_t)&r[3]);
        r[4] = 1;   /* distributed, Function points at an async function record */
        *field = (uint32_t)(im->fstarts[target_index(i, nt)] - (uintptr_t)field);
    }
    strcpy(im->path, "swift-island");
    im->base = (uintptr_t)records;
    im->vmsize = len;
    im->ncode = 1;
    im->code_lo[0] = (uintptr_t)code;
    im->code_hi[0] = (uintptr_t)(code + nt);
    im->nsects = 1;
    strcpy(im->sects[0].seg, "__TEXT");
    strcpy(im->sects[0].sect, "__swift5_acfuncs");
    im->sects[0].addr = im->base;
    im->sects[0].size = n * 20;
    hao_image_register(im);
    hao_swiftmeta_image(im);

    uint64_t base = (uintptr_t)&fields[2 * nt] + (int32_t)fields[2 * nt];
    if (!hao_swiftmeta_is_island(base) || !hao_wx_covers(base, 1)) return false;
    for (size_t i = 0; i < n; i++) {
        uint32_t *field = fields + i * 2;
        uint64_t entry = (uintptr_t)field + (int32_t)*field;
        size_t t = target_index(i, nt);
        if (entry != base + t * HAO_ISLAND_SLOT || hao_swiftmeta_island_target(entry) != im->fstarts[t] || field[1])
            return false;
    }
    /* The dynamic reserve and page padding must be traps, but not published. */
    size_t used = nt * HAO_ISLAND_SLOT, cap = hao_island_room(nt);
    if (hao_swiftmeta_is_island(base + used)) return false;
    for (size_t i = used; i < cap; i++)
        if (((uint8_t *)(uintptr_t)base)[i] != 0xcc) return false;
    return hao_crit_depth() == 0;
}

int main(void)
{
    if (!hao_jit_init()) return 1;
    /* Small, exactly one window slot including the reserve, one page over,
     * a tail containing only the reserve, and an island with a partial tail. */
    const size_t cases[] = {1, 261120, 261121, 262144, 295681};
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        bool ok = check(cases[i]);
        printf("swift-island %zu entries: %s\n", cases[i], ok ? "PASS" : "FAIL");
        fflush(stdout);
        if (!ok) return 1;
    }
    return 0;
}
