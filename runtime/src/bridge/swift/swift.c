/*
 * hao — register a guest image's Swift metadata with the native runtime.
 * The native Swift runtime learns about dyld-loaded images through image
 * callbacks; guest images are not loaded by dyld, so their protocol
 * conformances, type metadata records and protocol descriptors are handed
 * over explicitly (the same entry points static linking uses). Records are
 * relative pointers, valid wherever the guest image is mapped.
 */
#include "hao/runtime.h"
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>
#include <limits.h>
#include <sched.h>

typedef void (*reg_fn)(const void *begin, const void *end);

/* A finite binary16 magnitude in units of 2^-24 (one subnormal step). */
static uint64_t half_units(unsigned magnitude)
{
    unsigned exponent = magnitude >> 10, fraction = magnitude & 1023;
    return exponent ? (uint64_t)(1024 + fraction) << (exponent - 1) : fraction;
}

static void half_description(uint16_t bits, char out[32])
{
    unsigned magnitude = bits & 0x7fff;
    const char *sign = bits & 0x8000 ? "-" : "";
    if (magnitude >= 0x7c00) {
        strcpy(out, magnitude > 0x7c00 ? "nan" : bits & 0x8000 ? "-inf" : "inf");
        return;
    }
    const uint64_t unit = 1u << 24;
    uint64_t value = half_units(magnitude);
    if (value % unit == 0) {
        snprintf(out, 32, "%s%llu.0", sign, value / unit);
        return;
    }
    /* Shortest decimal inside the half's rounding interval. The midpoints
     * belong to this value when its significand is even. By eight decimal
     * places the grid is finer than the smallest binary16 gap. Nonintegral
     * halves are below 2048, so even doubled scaled values fit uint64_t. */
    uint64_t low = value + half_units(magnitude - 1);
    uint64_t high = value + half_units(magnitude + 1);
    uint64_t scale = 1, decimal = 0;
    unsigned places;
    for (places = 0; places <= 8; places++, scale *= 10) {
        uint64_t scaled = value * scale;
        uint64_t floor = scaled / unit, remainder = scaled % unit;
        bool up = 2 * remainder > unit || (2 * remainder == unit && (floor & 1));
        decimal = floor + up;
        for (unsigned attempt = 0; attempt < 2; attempt++) {
            uint64_t twice = 2 * decimal * unit;
            if ((twice > low * scale && twice < high * scale) ||
                (!(magnitude & 1) && (twice == low * scale || twice == high * scale))) goto found;
            decimal = floor + !up;
        }
    }
    abort();   /* eight decimal places always separate adjacent half values */
found:
    if (value * 10000 < unit) {
        char digits[24];
        int count = snprintf(digits, sizeof digits, "%llu", decimal);
        snprintf(out, 32, "%s%c%s%se-%02u", sign, digits[0], count > 1 ? "." : "", digits + 1,
                 places + 1 - (unsigned)count);
    } else if (places) {
        snprintf(out, 32, "%s%llu.%0*llu", sign, decimal / scale, (int)places, decimal % scale);
    } else {
        snprintf(out, 32, "%s%llu.0", sign, decimal);
    }
}

typedef struct { uint64_t word[2]; } swift_string;
typedef swift_string __attribute__((swiftcall)) make_string_fn(const char *);

static void float16_description_trap(hao_thread *t, uint64_t constructor)
{
    char text[32];
    half_description(t->cpu.v[0].h[0], text);
    swift_string result = ((make_string_fn *)(uintptr_t)constructor)(text);
    t->cpu.x[0] = result.word[0];
    t->cpu.x[1] = result.word[1];
}

uint64_t hao_swift_float16_description(const char *name, void *constructor)
{
    return hao_trap_address(name, float16_description_trap, (uint64_t)(uintptr_t)constructor);
}

/* Resolution holds the runtime loader lock. Locate the optional native Swift
 * helper beside this runtime, and let dyld apply its ordinary loading policy. */
static void *swift_compat_handle(void)
{
    static void *helper;
    if (!helper) {
        Dl_info info;
        if (!dladdr((void *)swift_compat_handle, &info) || !info.dli_fname) return NULL;
        const char *slash = strrchr(info.dli_fname, '/');
        if (!slash) return NULL;
        char path[PATH_MAX];
        int n = snprintf(path, sizeof path, "%.*s/libhao_swift_compat.dylib", (int)(slash - info.dli_fname), info.dli_fname);
        if (n < 0 || (size_t)n >= sizeof path) return NULL;
        helper = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    }
    return helper;
}

void *hao_swift_float16_array(void)
{
    void *helper = swift_compat_handle();
    return helper ? dlsym(helper, "hao_swift_float16_to_float") : NULL;
}

/* Swift.Float16's metadata once its 2-byte POD witnesses are installed and
 * read back (float16_layout); NULL before, or if that failed. */
static const void *float16_relaid;
bool hao_swift_relaid_type(const void *type)
{
    return type && __atomic_load_n(&float16_relaid, __ATOMIC_ACQUIRE) == type;
}

/* Swift.Float16 is a frozen 2-byte POD (Builtin.FPIEEE16) in the arm64 ABI
 * guest code is compiled for. x86_64 macOS libswiftCore declares it as a
 * stub with no stored field: its metadata's value witnesses are the empty
 * tuple's (size 0, stride 1), so generic code, native or guest, sized
 * and copied guest Float16 values as empty. Native x86_64 code
 * cannot use the type, so its metadata is the guest's: point it at the
 * value witnesses of a 2-byte POD (Builtin.Int16's: size and stride 2,
 * alignment 2, no extra inhabitants, as Builtin.FPIEEE16's on arm64).
 * Only a stub is changed: a struct with no fields whose witnesses have
 * size 0. */
static void float16_layout(void *h)
{
    uint64_t *md = dlsym(h, "$ss7Float16VN");
    const uint64_t *pod = dlsym(h, "$sBi16_WV");
    if (!md || !pod || md[0] != 0x200 || !md[1]) return;
    const uint64_t *vwt = (const uint64_t *)(uintptr_t)md[-1];
    const uint32_t *desc = (const uint32_t *)(uintptr_t)md[1];
    /* StructDescriptor: flags, parent, name, accessor, fields, NumFields, FieldOffsetVectorOffset */
    if (!vwt || vwt[8] != 0 || desc[5] != 0) return;
    if (pod[8] != 2 || pod[9] != 2 || (uint32_t)pod[10] != 1 || pod[10] >> 32) return;
    long pg = getpagesize();
    uintptr_t lo = (uintptr_t)&md[-1] & ~(uintptr_t)(pg - 1);
    mach_vm_address_t region = lo;
    mach_vm_size_t bytes = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &region, &bytes, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info,
                                      &count, &object);
    if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
    int prot = PROT_READ | (kr == KERN_SUCCESS && region <= lo && (info.protection & VM_PROT_WRITE) ? PROT_WRITE : 0);
    if (kr != KERN_SUCCESS || region > lo || mprotect((void *)lo, (size_t)pg, PROT_READ | PROT_WRITE)) {
        if (hao_verbose) fprintf(stderr, "hao: Swift.Float16 metadata not writable; generic Float16 has size 0\n");
        return;
    }
    md[-1] = (uint64_t)(uintptr_t)pod;
    mprotect((void *)lo, (size_t)pg, prot);   /* as it was */
    if (*(volatile uint64_t *)&md[-1] == (uint64_t)(uintptr_t)pod) __atomic_store_n(&float16_relaid, (const void *)md, __ATOMIC_RELEASE);
    if (hao_verbose > 1) fprintf(stderr, "hao: Swift.Float16 metadata: 2-byte POD value witnesses\n");
}

static int float16_layout_state;   /* 0 uninit, 1 running, 2 done */
static void ensure_float16_layout(void *h)
{
    int expected = 0;
    if (__atomic_compare_exchange_n(&float16_layout_state, &expected, 1, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
        float16_layout(h);
        __atomic_store_n(&float16_layout_state, 2, __ATOMIC_RELEASE);
    } else {
        while (__atomic_load_n(&float16_layout_state, __ATOMIC_ACQUIRE) != 2) sched_yield();
    }
}

/* Swift.Float16 protocol conformances (FloatingPoint and its ancestor
 * hierarchy), absent from x86_64 libswiftCore. Built lazily on first import
 * from HaoFloat16's witness tables in libhao_swift_compat.dylib, whose
 * 2-byte POD representation matches arm64 Swift.Float16. */
enum {
    F16_EQ, F16_HASH, F16_COMP, F16_ADD, F16_INTLIT,
    F16_NUM, F16_SIGNED, F16_STRIDE, F16_FP, F16_NPROTOS
};

typedef struct {
    int32_t protocol;
    int32_t typeref;
    int32_t witness_table_pattern;
    uint32_t flags;
} f16_pcd;

static struct {
    const void *proto_ptrs[F16_NPROTOS];
    const void *type_ptr;
    f16_pcd mc[F16_NPROTOS];
    int32_t records[F16_NPROTOS];
    uint64_t wp_eq[2];
    uint64_t wp_hash[5];
    uint64_t wp_comp[6];
    uint64_t wp_add[7];
    uint64_t wp_intlit[4];
    uint64_t wp_num[10];
    uint64_t wp_signed[4];
    uint64_t wp_stride[8];
    uint64_t wp_fp[55];
} f16_state;

static uint64_t *const f16_wp_tab[F16_NPROTOS] = {
    [F16_EQ]     = f16_state.wp_eq,
    [F16_HASH]   = f16_state.wp_hash,
    [F16_COMP]   = f16_state.wp_comp,
    [F16_ADD]    = f16_state.wp_add,
    [F16_INTLIT] = f16_state.wp_intlit,
    [F16_NUM]    = f16_state.wp_num,
    [F16_SIGNED] = f16_state.wp_signed,
    [F16_STRIDE] = f16_state.wp_stride,
    [F16_FP]     = f16_state.wp_fp,
};

static bool f16_check_req_kind(const uint32_t *pd, uint32_t wt_slot, unsigned expected_kind)
{
    uint32_t nsig = pd[3], nreq = pd[4];
    if (wt_slot == 0 || wt_slot > nreq) return false;
    const uint32_t *reqs = pd + 6 + 3 * nsig;
    return (reqs[2 * (wt_slot - 1)] & 0xFu) == expected_kind;
}

static bool f16_init_conformances(void *core)
{
    static int state;   /* 0 uninit, 1 ok, -1 failed (caller holds load_lock) */
    if (state) return state > 0;
    state = -1;

    ensure_float16_layout(core);
    const void *f16_md = dlsym(core, "$ss7Float16VN");
    const void *f16_mn = dlsym(core, "$ss7Float16VMn");
    if (!hao_swift_relaid_type(f16_md) || !f16_mn) return false;

    const void *int_md = dlsym(core, "$sSiN");
    const void *int_sz_wp = dlsym(core, "$sSiSZsWP");
    const void *int64_md = dlsym(core, "$ss5Int64VN");
    const void *int64_lit_wp = dlsym(core, "$ss5Int64Vs35_ExpressibleByBuiltinIntegerLiteralsWP");
    typedef const uint64_t *(*conforms_fn)(const void *, const void *);
    conforms_fn conforms = (conforms_fn)dlsym(core, "swift_conformsToProtocol");
    reg_fn reg_conf = (reg_fn)dlsym(core, "swift_registerProtocolConformances");
    if (!int_md || !int_sz_wp || !int64_md || !int64_lit_wp || !conforms || !reg_conf) return false;

    void *compat = swift_compat_handle();
    if (!compat) return false;
    typedef const void *(*donor_md_fn)(void);
    donor_md_fn get_donor = (donor_md_fn)dlsym(compat, "hao_swift_float16_donor_metadata");
    const void *donor_md = get_donor ? get_donor() : NULL;
    if (!donor_md) return false;

    static const struct { const char *sym; uint32_t nreq; } pinfo[F16_NPROTOS] = {
        [F16_EQ]     = {"$sSQMp", 1},
        [F16_HASH]   = {"$sSHMp", 4},
        [F16_COMP]   = {"$sSLMp", 5},
        [F16_ADD]    = {"$ss18AdditiveArithmeticMp", 6},
        [F16_INTLIT] = {"$ss27ExpressibleByIntegerLiteralMp", 3},
        [F16_NUM]    = {"$sSjMp", 9},
        [F16_SIGNED] = {"$ss13SignedNumericMp", 3},
        [F16_STRIDE] = {"$sSxMp", 7},
        [F16_FP]     = {"$sSFMp", 54},
    };

    const uint32_t *pd[F16_NPROTOS];
    for (int i = 0; i < F16_NPROTOS; i++) {
        pd[i] = (const uint32_t *)dlsym(core, pinfo[i].sym);
        if (!pd[i] || pd[i][4] != pinfo[i].nreq) return false;
    }
    /* Verify BaseProtocol (0), AssociatedType (7), AssociatedConformance (8)
     * slot indices before patching witness tables. */
    if (!f16_check_req_kind(pd[F16_HASH], 1, 0) ||
        !f16_check_req_kind(pd[F16_COMP], 1, 0) ||
        !f16_check_req_kind(pd[F16_ADD], 1, 0) ||
        !f16_check_req_kind(pd[F16_INTLIT], 1, 8) || !f16_check_req_kind(pd[F16_INTLIT], 2, 7) ||
        !f16_check_req_kind(pd[F16_NUM], 1, 0) || !f16_check_req_kind(pd[F16_NUM], 2, 0) ||
        !f16_check_req_kind(pd[F16_NUM], 3, 8) || !f16_check_req_kind(pd[F16_NUM], 4, 8) ||
        !f16_check_req_kind(pd[F16_NUM], 5, 7) ||
        !f16_check_req_kind(pd[F16_SIGNED], 1, 0) ||
        !f16_check_req_kind(pd[F16_STRIDE], 1, 0) || !f16_check_req_kind(pd[F16_STRIDE], 2, 8) ||
        !f16_check_req_kind(pd[F16_STRIDE], 3, 8) || !f16_check_req_kind(pd[F16_STRIDE], 4, 7) ||
        !f16_check_req_kind(pd[F16_FP], 1, 0) || !f16_check_req_kind(pd[F16_FP], 2, 0) ||
        !f16_check_req_kind(pd[F16_FP], 3, 0) || !f16_check_req_kind(pd[F16_FP], 4, 8) ||
        !f16_check_req_kind(pd[F16_FP], 5, 7))
        return false;

    for (int i = 0; i < F16_NPROTOS; i++) {
        const uint64_t *dwt = conforms(donor_md, pd[i]);
        if (!dwt) return false;
        memcpy(f16_wp_tab[i], dwt, (size_t)(pinfo[i].nreq + 1) * sizeof(uint64_t));
        f16_wp_tab[i][0] = (uint64_t)(uintptr_t)&f16_state.mc[i];
    }

    /* Patch parent witness tables, associated types and associated conformances.
     * Direct aligned pointers (bit 0 == 0) satisfy swift_getAssociatedTypeWitness
     * and swift_getAssociatedConformanceWitness without lazy mangled-name lookup. */
    f16_state.wp_hash[1]   = (uint64_t)(uintptr_t)f16_state.wp_eq;
    f16_state.wp_comp[1]   = (uint64_t)(uintptr_t)f16_state.wp_eq;
    f16_state.wp_add[1]    = (uint64_t)(uintptr_t)f16_state.wp_eq;
    f16_state.wp_intlit[1] = (uint64_t)(uintptr_t)int64_lit_wp;
    f16_state.wp_intlit[2] = (uint64_t)(uintptr_t)int64_md;
    f16_state.wp_num[1]    = (uint64_t)(uintptr_t)f16_state.wp_add;
    f16_state.wp_num[2]    = (uint64_t)(uintptr_t)f16_state.wp_intlit;
    f16_state.wp_num[3]    = (uint64_t)(uintptr_t)f16_state.wp_comp;
    f16_state.wp_num[4]    = (uint64_t)(uintptr_t)f16_state.wp_num;
    f16_state.wp_num[5]    = (uint64_t)(uintptr_t)f16_md;
    f16_state.wp_signed[1] = (uint64_t)(uintptr_t)f16_state.wp_num;
    f16_state.wp_stride[1] = (uint64_t)(uintptr_t)f16_state.wp_comp;
    f16_state.wp_stride[2] = (uint64_t)(uintptr_t)f16_state.wp_comp;
    f16_state.wp_stride[3] = (uint64_t)(uintptr_t)f16_state.wp_signed;
    f16_state.wp_stride[4] = (uint64_t)(uintptr_t)f16_md;
    f16_state.wp_fp[1]     = (uint64_t)(uintptr_t)f16_state.wp_hash;
    f16_state.wp_fp[2]     = (uint64_t)(uintptr_t)f16_state.wp_signed;
    f16_state.wp_fp[3]     = (uint64_t)(uintptr_t)f16_state.wp_stride;
    f16_state.wp_fp[4]     = (uint64_t)(uintptr_t)int_sz_wp;
    f16_state.wp_fp[5]     = (uint64_t)(uintptr_t)int_md;

    f16_state.type_ptr = f16_mn;
    for (int i = 0; i < F16_NPROTOS; i++) {
        f16_state.proto_ptrs[i] = pd[i];
        f16_pcd *c = &f16_state.mc[i];
        c->protocol = (int32_t)((const char *)&f16_state.proto_ptrs[i] - (const char *)&c->protocol) | 1;
        c->typeref = (int32_t)((const char *)&f16_state.type_ptr - (const char *)&c->typeref);
        c->witness_table_pattern = (int32_t)((const char *)f16_wp_tab[i] - (const char *)&c->witness_table_pattern);
        c->flags = 1u << 3;   /* TypeReferenceKind::IndirectTypeDescriptor */
        f16_state.records[i] = (int32_t)((const char *)c - (const char *)&f16_state.records[i]);
    }

    reg_conf(&f16_state.records[0], &f16_state.records[F16_NPROTOS]);
    if (hao_verbose > 1) fprintf(stderr, "hao: Swift.Float16 conformances: registered %d protocols\n", F16_NPROTOS);
    state = 1;
    return true;
}

void *hao_swift_float16_symbol(void *core_handle, const char *name)
{
    if (!core_handle || !name || strncmp(name, "_$ss7Float16V", 13)) return NULL;
    static const struct { const char *sym; uint8_t proto; uint8_t is_wp; } syms[] = {
        {"_$ss7Float16VSFsMc", F16_FP, 0},
        {"_$ss7Float16VSFsWP", F16_FP, 1},
        {"_$ss7Float16Vs13SignedNumericsMc", F16_SIGNED, 0},
        {"_$ss7Float16Vs13SignedNumericsWP", F16_SIGNED, 1},
        {"_$ss7Float16Vs18AdditiveArithmeticsMc", F16_ADD, 0},
        {"_$ss7Float16Vs18AdditiveArithmeticsWP", F16_ADD, 1},
        {"_$ss7Float16VSjsMc", F16_NUM, 0},
        {"_$ss7Float16VSjsWP", F16_NUM, 1},
        {"_$ss7Float16VSxsMc", F16_STRIDE, 0},
        {"_$ss7Float16VSxsWP", F16_STRIDE, 1},
        {"_$ss7Float16VSLsMc", F16_COMP, 0},
        {"_$ss7Float16VSLsWP", F16_COMP, 1},
        {"_$ss7Float16VSHsMc", F16_HASH, 0},
        {"_$ss7Float16VSHsWP", F16_HASH, 1},
        {"_$ss7Float16VSQsMc", F16_EQ, 0},
        {"_$ss7Float16VSQsWP", F16_EQ, 1},
        {"_$ss7Float16Vs27ExpressibleByIntegerLiteralsMc", F16_INTLIT, 0},
        {"_$ss7Float16Vs27ExpressibleByIntegerLiteralsWP", F16_INTLIT, 1},
    };
    for (size_t i = 0; i < sizeof syms / sizeof *syms; i++) {
        if (!strcmp(name, syms[i].sym)) {
            if (!f16_init_conformances(core_handle)) return NULL;
            return syms[i].is_wp ? (void *)f16_wp_tab[syms[i].proto] : (void *)&f16_state.mc[syms[i].proto];
        }
    }
    return NULL;
}

/* The registration entry points are looked up only for an image that has
 * Swift metadata, and libswiftCore is opened RTLD_LOCAL: a program without
 * Swift (launchd, C tools) must not get the Swift runtime loaded, initialized
 * and visible to flat lookups. A Swift guest's own dependency on
 * libswiftCore already loads it natively. */
void hao_swift_register_image(hao_image *img)
{
    if (hao_opt.no_swiftreg) return;
    /* before the image's code runs: once libswiftCore is loaded (a Swift
     * guest's dependency on it loads it natively) */
    if (__atomic_load_n(&float16_layout_state, __ATOMIC_ACQUIRE) != 2) {
        void *h = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_LAZY | RTLD_LOCAL | RTLD_NOLOAD);
        if (h) {
            ensure_float16_layout(h);
            dlclose(h);
        }
    }
    static reg_fn conf, types, protos;
    struct { const char *sect; reg_fn *fn; } tab[] = {
        {"__swift5_protos", &protos}, {"__swift5_types", &types}, {"__swift5_types2", &types}, {"__swift5_proto", &conf},
    };
    bool any = false;
    for (unsigned k = 0; k < sizeof tab / sizeof *tab && !any; k++) {
        uint64_t n;
        any = hao_image_section(img, NULL, tab[k].sect, &n) && n;
    }
    if (!any) return;
    static int init;
    if (!init) {
        init = 1;
        void *h = dlopen("/usr/lib/swift/libswiftCore.dylib", RTLD_LAZY | RTLD_LOCAL);
        if (h) {
            conf = (reg_fn)dlsym(h, "swift_registerProtocolConformances");
            types = (reg_fn)dlsym(h, "swift_registerTypeMetadataRecords");
            protos = (reg_fn)dlsym(h, "swift_registerProtocols");
        }
    }
    for (unsigned k = 0; k < sizeof tab / sizeof *tab; k++) {
        uint64_t n, a = hao_image_section(img, NULL, tab[k].sect, &n);
        if (!a || !n || !*tab[k].fn) continue;
        (*tab[k].fn)((const void *)(uintptr_t)a, (const void *)(uintptr_t)(a + n));
        if (hao_verbose > 1) fprintf(stderr, "hao: swift %s: %llu bytes registered\n", tab[k].sect, (unsigned long long)n);
    }
}
