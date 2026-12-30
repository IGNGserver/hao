// Verify arm64 x8 -> x86_64 hidden rdi struct-return ABI bridging for
// _mstats (40-byte struct mstats) and _CTFontGetMatrix (48-byte CGAffineTransform).
#include <CoreText/CoreText.h>
#include <malloc/malloc.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures = 0;
#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL line %d: " fmt "\n", __LINE__, ##__VA_ARGS__); \
        failures++; \
    } \
} while (0)

int main(void)
{
    struct mstats s0 = mstats();
    CHECK(s0.bytes_total > 0, "mstats bytes_total=%zu", s0.bytes_total);
    CHECK(s0.chunks_used > 0, "mstats chunks_used=%zu", s0.chunks_used);
    CHECK(s0.bytes_used > 0 && s0.bytes_used <= s0.bytes_total,
          "mstats bytes_used=%zu bytes_total=%zu", s0.bytes_used, s0.bytes_total);

    enum { N = 256 };
    void *ptrs[N];
    for (int i = 0; i < N; i++) {
        ptrs[i] = malloc(1024);
        CHECK(ptrs[i] != NULL, "malloc failed");
        if (ptrs[i]) memset(ptrs[i], 0x5A, 1024);
    }

    struct mstats s1 = mstats();
    CHECK(s1.bytes_used > s0.bytes_used, "mstats bytes_used did not grow (%zu -> %zu)",
          s0.bytes_used, s1.bytes_used);
    CHECK(s1.chunks_used > s0.chunks_used, "mstats chunks_used did not grow (%zu -> %zu)",
          s0.chunks_used, s1.chunks_used);
    CHECK(s1.bytes_used <= s1.bytes_total, "mstats bytes_used=%zu > bytes_total=%zu",
          s1.bytes_used, s1.bytes_total);
    for (int i = 0; i < N; i++) free(ptrs[i]);

    struct mstats s2 = mstats();
    CHECK(s2.bytes_total > 0 && s2.chunks_used > 0, "mstats after free");

    /* CoreText strips translation (tx, ty) from CTFont matrices, preserving a..d. */
    CGAffineTransform in = {1.25, 0.5, -0.25, 2.0, 3.5, -4.75};
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica"), 14.0, &in);
    CHECK(font != NULL, "CTFontCreateWithName failed");
    if (font) {
        CGAffineTransform got = CTFontGetMatrix(font);
        CHECK(got.a == in.a && got.b == in.b && got.c == in.c &&
              got.d == in.d && got.tx == 0.0 && got.ty == 0.0,
              "CTFontGetMatrix got {%g,%g,%g,%g,%g,%g}",
              got.a, got.b, got.c, got.d, got.tx, got.ty);
        CFRelease(font);
    }

    if (failures) {
        fprintf(stderr, "FAILED: %d checks\n", failures);
        return 1;
    }
    puts("OK: sret-c-abi passed");
    return 0;
}
