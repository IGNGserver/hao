/* Verify that hao_fnslots_image leaves static function pointers intact in
 * Go-style Mach-O images (images carrying Go runtime sections such as
 * __DATA,__go_module) so Go runtime PC range checks (minpc/maxpc, findfunc)
 * continue to see guest __TEXT addresses, while native callbacks via qsort()
 * still work through the bridge. */
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

__attribute__((noinline)) static int go_fn_a(int x) { return x * 3 + 1; }
__attribute__((noinline)) static int go_fn_b(int x) { return x * 5 + 2; }
__attribute__((noinline)) static int guest_cmp(const void *a, const void *b)
{
    int va = *(const int *)a, vb = *(const int *)b;
    return (va > vb) - (va < vb);
}

/* Go runtime metadata struct in __DATA,__go_module. Neither go_fn_a nor
 * go_fn_b has its address materialized in code, so without Go-image detection
 * fnslots would rewrite these static pointers to x86_64 thunk addresses
 * outside the guest __TEXT segment. */
struct fake_moduledata {
    int (*minpc)(int);
    int (*maxpc)(int);
};

__attribute__((used, section("__DATA,__go_module")))
static struct fake_moduledata moduledata = { go_fn_a, go_fn_b };

/* Static callback pointer in __DATA,__data read and passed to native qsort. */
static int (*volatile static_cmp)(const void *, const void *) = guest_cmp;

int main(void)
{
    const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(0);
    unsigned long text_size = 0;
    uint8_t *text = mh ? getsectiondata(mh, "__TEXT", "__text", &text_size) : NULL;
    if (!text || !text_size) {
        fprintf(stderr, "FAIL: cannot locate __TEXT,__text\n");
        return 1;
    }
    uintptr_t lo = (uintptr_t)text;
    uintptr_t hi = lo + (uintptr_t)text_size;

    volatile struct fake_moduledata *md = &moduledata;
    uintptr_t p1 = (uintptr_t)md->minpc;
    uintptr_t p2 = (uintptr_t)md->maxpc;
    if (p1 < lo || p1 >= hi || p2 < lo || p2 >= hi) {
        fprintf(stderr, "FAIL: moduledata PC outside guest __TEXT: p1=%#lx p2=%#lx text=[%#lx,%#lx)\n",
                (unsigned long)p1, (unsigned long)p2, (unsigned long)lo, (unsigned long)hi);
        return 1;
    }
    if (md->minpc(10) != 31 || md->maxpc(10) != 52) {
        fprintf(stderr, "FAIL: indirect guest call mismatch\n");
        return 1;
    }

    int arr[6] = {42, -7, 13, 0, 99, 5};
    qsort(arr, 6, sizeof arr[0], static_cmp);
    const int want[6] = {-7, 0, 5, 13, 42, 99};
    for (int i = 0; i < 6; i++) {
        if (arr[i] != want[i]) {
            fprintf(stderr, "FAIL: qsort callback mismatch at %d: got %d want %d\n", i, arr[i], want[i]);
            return 1;
        }
    }
    printf("OK: go-fnslots passed\n");
    return 0;
}
