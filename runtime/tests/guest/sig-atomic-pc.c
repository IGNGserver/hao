/* Verify atomic signal context redirection (pc + sp + lr + registers):
 *
 * 1. Outside guest execution (inside native raise()): if a signal handler
 *    modifies sp, lr, x19 and pc together, either the redirection takes effect
 *    atomically (native arm64) or the entire register+pc redirection is
 *    ignored (hao outside in_guest). Applying sp/lr edits while ignoring pc
 *    corrupts the interrupted stack frame and crashes on return.
 *
 * 2. Inside guest execution (Go SIGURG asyncPreempt pushCall pattern): a
 *    signal handler pushes the interrupted lr onto [sp-16], sets sp -= 16,
 *    lr = orig.pc, and redirects pc to an arm64 trampoline that restores sp/lr
 *    and branches back to orig.pc. Runs across repeated async signals without
 *    stack or register corruption. */
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ucontext.h>
#include <unistd.h>

#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#define STRIP(p) ((uintptr_t)ptrauth_strip((void *)(p), ptrauth_key_function_pointer))
#define SET_PC(uc, a) do { \
    void (*f_)(void) = ptrauth_sign_unauthenticated((void (*)(void))(a), ptrauth_key_function_pointer, 0); \
    __darwin_arm_thread_state64_set_pc_fptr((uc)->uc_mcontext->__ss, f_); \
} while (0)
#else
#define STRIP(p) ((uintptr_t)(void *)(p))
#define SET_PC(uc, a) ((uc)->uc_mcontext->__ss.__pc = (uint64_t)(a))
#endif

#define SS(uc) ((uc)->uc_mcontext->__ss)
#define GET_PC(uc) ((uintptr_t)__darwin_arm_thread_state64_get_pc(SS(uc)))
#define GET_LR(uc) ((uintptr_t)__darwin_arm_thread_state64_get_lr(SS(uc)))
#define GET_SP(uc) ((uintptr_t)__darwin_arm_thread_state64_get_sp(SS(uc)))
#define SET_LR(uc, a) ((uc)->uc_mcontext->__ss.__lr = (uint64_t)(a))
#define SET_SP(uc, a) ((uc)->uc_mcontext->__ss.__sp = (uint64_t)(a))

/* ---- Test 1: signal during native raise() ---- */
static sigjmp_buf t1_jb;
static volatile uint64_t t1_orig_sp, t1_seen_sp, t1_seen_lr, t1_seen_x19;
static volatile int t1_handler_ran, t1_redirected;

__asm__(
    ".text\n .p2align 2\n .globl _t1_landing\n_t1_landing:\n"
    " mov x0, sp\n"
    " mov x1, x30\n"
    " mov x2, x19\n"
    " bl _t1_landed\n"
);
void t1_landing(void);

void t1_landed(uint64_t sp, uint64_t lr, uint64_t x19)
{
    t1_seen_sp = sp;
    t1_seen_lr = lr;
    t1_seen_x19 = x19;
    t1_redirected = 1;
    siglongjmp(t1_jb, 1);
}

static void t1_handler(int sig, siginfo_t *si, void *ctx)
{
    (void)sig; (void)si;
    ucontext_t *uc = ctx;
    t1_handler_ran++;
    uint64_t sp = GET_SP(uc);
    t1_orig_sp = sp;
    SET_SP(uc, sp - 16);
    SET_LR(uc, 0xdeadbeef0000ULL);
    SS(uc).__x[19] = 0x1122334455667788ULL;
    SET_PC(uc, STRIP(t1_landing));
}

/* Save x19/sp before raise(SIGUSR1) and return difference in x19|sp after. */
__asm__(
    ".text\n .p2align 2\n .globl _t1_call_raise\n_t1_call_raise:\n"
    " stp x29, x30, [sp, #-48]!\n"
    " mov x29, sp\n"
    " stp x19, x20, [sp, #16]\n"
    " mov x20, sp\n"
    " movz x19, #0x4242\n"
    " mov w0, #30\n"          /* SIGUSR1 on Darwin = 30 */
    " bl _raise\n"
    " mov x1, sp\n"
    " eor x0, x1, x20\n"
    " movz x2, #0x4242\n"
    " eor x2, x19, x2\n"
    " orr x0, x0, x2\n"
    " ldp x19, x20, [sp, #16]\n"
    " ldp x29, x30, [sp], #48\n"
    " ret\n"
);
uint64_t t1_call_raise(void);

static int test_outside_guest(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = t1_handler;
    sa.sa_flags = SA_SIGINFO;
    if (sigaction(SIGUSR1, &sa, NULL) != 0) {
        fprintf(stderr, "FAIL: sigaction SIGUSR1\n");
        return 1;
    }

    if (sigsetjmp(t1_jb, 1) == 0) {
        uint64_t diff = t1_call_raise();
        if (!t1_handler_ran) {
            fprintf(stderr, "FAIL: SIGUSR1 handler did not run\n");
            return 1;
        }
        if (diff != 0) {
            fprintf(stderr, "FAIL: sp/x19 corrupted after ignored pc move (diff=%#llx)\n",
                    (unsigned long long)diff);
            return 1;
        }
    } else {
        /* Redirection took effect (native arm64): verify all fields applied atomically. */
        if (!t1_redirected || t1_seen_sp != t1_orig_sp - 16 ||
            t1_seen_lr != 0xdeadbeef0000ULL || t1_seen_x19 != 0x1122334455667788ULL) {
            fprintf(stderr, "FAIL: partial redirect sp=%#llx (want %#llx) lr=%#llx x19=%#llx\n",
                    (unsigned long long)t1_seen_sp, (unsigned long long)(t1_orig_sp - 16),
                    (unsigned long long)t1_seen_lr, (unsigned long long)t1_seen_x19);
            return 1;
        }
    }
    return 0;
}

/* ---- Test 2: Go SIGURG asyncPreempt pushCall pattern inside guest spin loop ---- */
static atomic_int t2_ready, t2_stop, t2_sig_hits, t2_preempt_hits;
static uintptr_t t2_loop_lo, t2_loop_hi;

/* Trampoline mimicking Go runtime.asyncPreempt:
 * On entry: [sp] holds saved_lr, x30 holds interrupted pc, sp was decremented by 16.
 * Save volatile regs + resume pc, call C helper, restore everything, pop saved_lr
 * into x30, restore sp, and branch back to interrupted pc. */
__asm__(
    ".text\n .p2align 2\n .globl _t2_async_preempt\n_t2_async_preempt:\n"
    " stp x0, x1, [sp, #-80]!\n"
    " stp x2, x3, [sp, #16]\n"
    " stp x9, x10, [sp, #32]\n"
    " stp x11, x16, [sp, #48]\n"
    " stp x29, x30, [sp, #64]\n"   /* [sp+72] = interrupted pc */
    " bl _t2_record_preempt\n"
    " ldp x29, x16, [sp, #64]\n"   /* x16 = interrupted pc */
    " ldp x11, x2, [sp, #48]\n"
    " ldp x9, x10, [sp, #32]\n"
    " ldp x2, x3, [sp, #16]\n"
    " ldp x0, x1, [sp], #80\n"
    " ldr x30, [sp], #16\n"        /* restore original lr and sp */
    " br x16\n"                    /* resume interrupted guest instruction */
);
void t2_async_preempt(void);

void t2_record_preempt(void)
{
    atomic_fetch_add_explicit(&t2_preempt_hits, 1, memory_order_relaxed);
}

/* Spin loop verifying sp, x19 and x20 remain invariant across repeated
 * asyncPreempt pushCall round-trips (idempotent loop body so it also passes
 * under --interp where an async signal can re-execute the interrupted step). */
__asm__(
    ".text\n .p2align 2\n .globl _t2_spin\n_t2_spin:\n"
    " stp x29, x30, [sp, #-32]!\n"
    " mov x29, sp\n"
    " stp x19, x20, [sp, #16]\n"
    " mov x19, sp\n"
    " movz x20, #0x55aa\n"
    " mov w11, #1\n"
    " str w11, [x1]\n"
    ".globl _t2_spin_lo\n_t2_spin_lo:\n"
    " nop\n"
    " nop\n"
    " nop\n"
    " nop\n"
    " nop\n"
    " nop\n"
    " nop\n"
    " nop\n"
    " ldr w11, [x0]\n"
    " cbz w11, _t2_spin_lo\n"
    ".globl _t2_spin_hi\n_t2_spin_hi:\n"
    " mov x0, sp\n"
    " eor x0, x0, x19\n"
    " movz x2, #0x55aa\n"
    " eor x2, x20, x2\n"
    " orr x0, x0, x2\n"
    " ldp x19, x20, [sp, #16]\n"
    " ldp x29, x30, [sp], #32\n"
    " ret\n"
);
uint64_t t2_spin(volatile int *stop, volatile int *ready);
extern char t2_spin_lo[], t2_spin_hi[];

static void t2_handler(int sig, siginfo_t *si, void *ctx)
{
    (void)sig; (void)si;
    ucontext_t *uc = ctx;
    uintptr_t pc = GET_PC(uc);
    atomic_fetch_add_explicit(&t2_sig_hits, 1, memory_order_relaxed);
    /* Only pushCall when inside the spin loop (like Go isAsyncSafePoint). */
    if (pc >= t2_loop_lo && pc < t2_loop_hi) {
        uint64_t sp = GET_SP(uc) - 16;
        *(uint64_t *)(uintptr_t)sp = GET_LR(uc);
        SET_SP(uc, sp);
        SET_LR(uc, pc);
        SET_PC(uc, STRIP(t2_async_preempt));
    }
}

static void *t2_worker(void *arg)
{
    (void)arg;
    uint64_t bad = t2_spin((volatile int *)&t2_stop, (volatile int *)&t2_ready);
    return (void *)(uintptr_t)bad;
}

static int test_async_preempt(void)
{
    t2_loop_lo = STRIP(t2_spin_lo);
    t2_loop_hi = STRIP(t2_spin_hi);

    static char alt[1 << 16];
    stack_t ss = {.ss_sp = alt, .ss_size = sizeof alt, .ss_flags = 0};
    sigaltstack(&ss, NULL);

    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = t2_handler;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    if (sigaction(SIGUSR2, &sa, NULL) != 0) {
        fprintf(stderr, "FAIL: sigaction SIGUSR2\n");
        return 1;
    }

    pthread_t th;
    if (pthread_create(&th, NULL, t2_worker, NULL) != 0) {
        fprintf(stderr, "FAIL: pthread_create\n");
        return 1;
    }
    while (!atomic_load_explicit(&t2_ready, memory_order_acquire)) usleep(100);

    for (int i = 0; i < 60; i++) {
        int before = atomic_load_explicit(&t2_sig_hits, memory_order_acquire);
        pthread_kill(th, SIGUSR2);
        for (int w = 0; w < 2000 && atomic_load_explicit(&t2_sig_hits, memory_order_acquire) == before; w++)
            usleep(100);
    }

    atomic_store_explicit(&t2_stop, 1, memory_order_release);
    void *res = NULL;
    pthread_join(th, &res);

    int hits = atomic_load_explicit(&t2_preempt_hits, memory_order_acquire);
    if ((uintptr_t)res != 0 || hits == 0) {
        fprintf(stderr, "FAIL: async preempt bad=%#lx preempt_hits=%d sig_hits=%d\n",
                (unsigned long)(uintptr_t)res, hits,
                atomic_load_explicit(&t2_sig_hits, memory_order_acquire));
        return 1;
    }
    return 0;
}

int main(void)
{
    if (test_outside_guest() != 0) return 1;
    if (test_async_preempt() != 0) return 1;
    printf("OK: sig-atomic-pc passed\n");
    return 0;
}
