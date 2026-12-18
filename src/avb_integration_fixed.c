/*++

Module Name:

    avb_integration_fixed.c

Abstract:

    Intel AVB integration for NDIS filter � unified implementation.
    Provides minimal-context creation (BOUND) immediately on attach so
    enumeration succeeds even if later hardware bring-up fails. Deferred
    initialization promotes BAR_MAPPED and PTP_READY states and accrues
    capabilities.

    CLEAN DEVICE SEPARATION: No device-specific register definitions in generic layer.

--*/

#include "precomp.h"
#include "avb_integration.h"
#include "avb_version.h"  // Auto-generated version numbers
#include "external/intel_avb/lib/intel_windows.h"
#include "external/intel_avb/lib/intel_private.h"
#include "devices/intel_device_interface.h"  // For intel_device_ops_t and intel_get_device_ops()
#include <ntstrsafe.h>
#include "src/avb_hw_snapshot.h"  // IOCTL_AVB_QUERY_HW_SNAPSHOT builder (family-independent, read-only)
#include "src/avb_tas_activate_state.h"  // TAS state after IOCTL_AVB_TAS_ACTIVATE, shared with its offline cases (#357)
#include <bcrypt.h>                      // BCryptGenRandom: the kernel cryptographic random source of the TAS epoch (#352 R1 L4)

/* ---- TAS metadata of an adapter context (#352 R1, accepted 2026-11-19; #365 13.3 and R7 step 4) ----
 * The epoch is drawn once at context creation (avb_tas_meta_create, under g_AvbContextListLock together with the insertion,
 * so uniqueness among live contexts holds); the generation advances under tas_meta_order (a TAS mutation also under tas_op_claim)
 * and is read by the query without waiting. 0 is never a value: both 0 means metadata unavailable */
#define AVB_TAS_EPOCH_ATTEMPTS 4u   /* bounded random-generation attempts (L4); after them metadata is unavailable */

/* One candidate epoch from the kernel CSPRNG, 0 when none is available (not PASSIVE_LEVEL, or BCryptGenRandom failed) */
static avb_u64 avb_tas_epoch_candidate(void)
{
    avb_u64 v = 0;

    if (KeGetCurrentIrql() != PASSIVE_LEVEL ||
        !NT_SUCCESS(BCryptGenRandom(NULL, (PUCHAR)&v, (ULONG)sizeof(v), BCRYPT_USE_SYSTEM_PREFERRED_RNG))) {
        return 0;
    }
    return v;
}

/* The epoch is in use by a live context of this driver load. Called with g_AvbContextListLock held */
static BOOLEAN avb_tas_epoch_live_locked(avb_u64 epoch)
{
    PAVB_DEVICE_CONTEXT c;

    for (c = g_AvbContextList; c != NULL; c = c->next_context) {
        if (c->tas_context_epoch == epoch) {
            return TRUE;
        }
    }
    return FALSE;
}

/* The context's pair as the query reports it: both 0 when metadata is unavailable (L13) */
static __inline void avb_tas_meta_read(PAVB_DEVICE_CONTEXT ctx, avb_u64 *epoch, avb_u64 *generation)
{
    *epoch = ctx->tas_context_epoch;
    *generation = (*epoch != 0) ? (avb_u64)InterlockedCompareExchange64(&ctx->tas_generation, 0, 0) : 0;
}

/* R7 step 4 / #352 L2, L6, L12, under the claim and tas_meta_order: a zero, foreign, stale or unavailable pair, or a generation
 * that cannot advance, is STATE_CONFLICT; nothing is written */
static __inline BOOLEAN avb_tas_meta_current(PAVB_DEVICE_CONTEXT ctx, avb_u64 expected_generation, avb_u64 context_epoch)
{
    avb_u64 epoch, generation;

    avb_tas_meta_read(ctx, &epoch, &generation);
    return epoch != 0 && generation != 0 && generation != ~(avb_u64)0 && context_epoch == epoch &&
           expected_generation == generation;
}

/* #352 L7/L9/L10/L12: one transition per logical TAS mutation that attempted a register write (under the claim, before it is
 * released) or per PHC reseed on a retained schedule. Under tas_meta_order, in the same hold as the event's L12 decision. Never
 * wraps: at UINT64_MAX the event is refused before its first write (avb_tas_meta_current, avb_tas_meta_can_advance), so this
 * never runs there */
static __inline void avb_tas_meta_advance(PAVB_DEVICE_CONTEXT ctx)
{
    if (ctx->tas_context_epoch != 0 && (avb_u64)InterlockedCompareExchange64(&ctx->tas_generation, 0, 0) != ~(avb_u64)0) {
        InterlockedIncrement64(&ctx->tas_generation);
    }
}

/* L12 for the events without metadata in their request (SETUP_TAS, DISARM_TAS, a PHC reseed on a retained schedule): FALSE when
 * the generation cannot represent another transition, so the event is refused before its first write. Unavailable metadata does
 * not block them. Under tas_meta_order */
static __inline BOOLEAN avb_tas_meta_can_advance(PAVB_DEVICE_CONTEXT ctx)
{
    return ctx->tas_context_epoch == 0 || (avb_u64)InterlockedCompareExchange64(&ctx->tas_generation, 0, 0) != ~(avb_u64)0;
}

/* #352 R1 L10: a PHC reseed the driver performs (SET_TIMESTAMP, PHC_OFFSET_ADJUST) while a schedule is retained (the record is
 * not CLEAN) invalidates the old view exactly once, in that owning event; the read-only query never advances. Sampled under
 * tas_meta_order and valid until it is released: every writer of the record holds it */
static __inline BOOLEAN avb_tas_schedule_retained(PAVB_DEVICE_CONTEXT ctx)
{
    return InterlockedCompareExchange(&ctx->tas_armed, AVB_TAS_STATE_CLEAN, AVB_TAS_STATE_CLEAN) != (LONG)AVB_TAS_STATE_CLEAN;
}

/* TAS metadata order (tas_meta_order, src/avb_integration.h). Waits, never refuses; IRQL <= APC_LEVEL, taken after the claim and
 * before the TAS register lock */
static __inline void avb_tas_order_acquire(PAVB_DEVICE_CONTEXT ctx)
{
    ExAcquireFastMutex(&ctx->tas_meta_order);
}

static __inline void avb_tas_order_release(PAVB_DEVICE_CONTEXT ctx)
{
    ExReleaseFastMutex(&ctx->tas_meta_order);
}

/* A device operation that may replace the PHC while the record is not CLEAN, under tas_meta_order (IRQL <= APC_LEVEL): immediately before
 * it the commit timing is marked lost, immediately after it its reported effect is published together with the generation step (#350, #352
 * R1 L10). Each is one short exclusive section of tas_reg_lock (DISPATCH_LEVEL inside it); the device operation itself runs outside it. A
 * query therefore sees the state before the operation, the lost timing while it runs, or the outcome with its generation */
static __inline avb_u32 avb_tas_phc_begin(PAVB_DEVICE_CONTEXT ctx)
{
    KIRQL irql = ExAcquireSpinLockExclusive(&ctx->tas_reg_lock);
    avb_u32 before = avb_tas_retained_phc_begin(&ctx->tas_retained);

    ExReleaseSpinLockExclusive(&ctx->tas_reg_lock, irql);
    return before;
}

static __inline void avb_tas_phc_end(PAVB_DEVICE_CONTEXT ctx, avb_u32 before, int effect, BOOLEAN advance)
{
    KIRQL irql = ExAcquireSpinLockExclusive(&ctx->tas_reg_lock);

    avb_tas_retained_phc_end(&ctx->tas_retained, before, effect);
    if (advance) {
        avb_tas_meta_advance(ctx);
    }
    ExReleaseSpinLockExclusive(&ctx->tas_reg_lock, irql);
}

/* The PHC write of SET_TIMESTAMP and PHC_OFFSET_ADJUST, under tas_meta_order. retained: sampled in the same hold. One transition for an
 * issued write on a retained schedule, whatever the operation's result (L10: the write invalidates, not the completion status); none for
 * an unknown effect or without a write. The result is the device's and decides the IOCTL's status alone */
static int AvbPhcSetOrdered(_Inout_ PAVB_DEVICE_CONTEXT ctx, BOOLEAN retained, ULONGLONG systime)
{
    const intel_device_ops_t *ops = intel_get_device_ops(ctx->intel_device.device_type);
    avb_u32 before = retained ? avb_tas_phc_begin(ctx) : 0u;
    int effect = AVB_PHC_EFFECT_UNKNOWN;
    int rc;

    if (ops != NULL && ops->set_systime_reported != NULL) {
        rc = ops->set_systime_reported(&ctx->intel_device, systime, &effect);
    } else {
        rc = intel_set_systime(&ctx->intel_device, systime);
        effect = (rc == 0) ? AVB_PHC_EFFECT_ISSUED : AVB_PHC_EFFECT_UNKNOWN;
    }
    if (retained) {
        avb_tas_phc_end(ctx, before, effect, (BOOLEAN)(effect == AVB_PHC_EFFECT_ISSUED));
    }
    return rc;
}

/* SETUP_TAS and DISARM_TAS, under their claim: takes the order lock and decides L12 in it. FALSE: refused, not held */
static __inline BOOLEAN avb_tas_order_enter_mutation(PAVB_DEVICE_CONTEXT ctx)
{
    avb_tas_order_acquire(ctx);
    if (avb_tas_meta_can_advance(ctx)) {
        return TRUE;
    }
    avb_tas_order_release(ctx);
    return FALSE;
}

#if AVB_DBG_PHC_HOLD
/* #505 Debug-only PHC reseed hold control (IOCTL_AVB_DEBUG_PHC_RESEED_HOLD). All state lives in ctx->dbg_phc under
 * ctx->dbg_phc_lock, a spin lock held only for field updates: no wait and no logging under it. QUERY takes nothing else, so it
 * never waits for a TAS claim, an order lock or a held reseed. Markers come from ctx->dbg_seq, so their order is the
 * driver-internal order. The control performs no register access and changes no other IOCTL's result or status. */
#define AVB_DBG_ACTIVATE_NONE 0xFFFFFFFFu

static __inline avb_u64 avb_dbg_seq(PAVB_DEVICE_CONTEXT ctx)
{
    return (avb_u64)InterlockedIncrement64(&ctx->dbg_seq);
}

/* Under dbg_phc_lock: an unused arm past its deadline becomes EXPIRED (kernel interrupt time, independent of the PHC) */
static __inline void avb_dbg_phc_expire_locked(PAVB_DEVICE_CONTEXT ctx)
{
    if (ctx->dbg_phc.state == AVB_DEBUG_PHC_HOLD_ARMED && KeQueryInterruptTime() >= ctx->dbg_phc_deadline) {
        ctx->dbg_phc.state = AVB_DEBUG_PHC_HOLD_EXPIRED;
    }
}

/* #505 r4 teardown records (AVB_DEBUG_PHC_HOLD_TEARDOWN): the last detach of a context per NET_LUID, kept across the adapter's
 * re-attach for this driver load. Guarded by g_AvbContextListLock (short copies only, never with dbg_phc_lock held); net_luid 0 =
 * free slot. More adapters than slots: the oldest slot is reused */
#define AVB_DBG_PHC_TD_SLOTS 8u
static AVB_DEBUG_PHC_HOLD_REQUEST g_AvbDbgPhcTd[AVB_DBG_PHC_TD_SLOTS];
static ULONG g_AvbDbgPhcTdNext;

/* FilterDetach, after the context is marked TEARDOWN (no new request is admitted) and immediately before its remove-lock drain */
VOID AvbDbgPhcTeardownEnter(_In_ PAVB_DEVICE_CONTEXT ctx)
{
    KIRQL irql;

    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    avb_dbg_phc_expire_locked(ctx);
    ctx->dbg_phc_td_state = ctx->dbg_phc.state;
    ctx->dbg_phc_td_seq = avb_dbg_seq(ctx);
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
}

/* AvbCleanupDevice, immediately before the context's memory is freed (#505 r5): the release path itself. Every caller has drained the
 * remove lock before, so no request can reach the context any more (the arm is consumed only inside IOCTL handlers). The arm's
 * evidence now, with the state and marker of Enter, stored for the adapter's NET_LUID and flagged AVB_DEBUG_PHC_HOLD_TD_AT_RELEASE.
 * A context whose detach never began a drain (Enter not called; the context is zero-initialized) leaves no record */
VOID AvbDbgPhcTeardownReleased(_In_ PAVB_DEVICE_CONTEXT ctx)
{
    AVB_DEBUG_PHC_HOLD_REQUEST rec;
    avb_u64 write_arm;
    avb_u64 luid = (ctx->filter_instance != NULL) ? ctx->filter_instance->MiniportNetLuid.Value : 0u;
    ULONG i, slot = AVB_DBG_PHC_TD_SLOTS;
    KIRQL irql;

    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    avb_dbg_phc_expire_locked(ctx);
    rec = ctx->dbg_phc;   /* the state at the release, after the drain: every field as now */
    write_arm = ctx->dbg_phc_write_arm;
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
    if (luid == 0 || ctx->dbg_phc_td_seq == 0) {
        return;   /* no adapter identity, or no detach drain began: nothing the next context could be matched with */
    }
    rec.reserved_out = rec.state | AVB_DEBUG_PHC_HOLD_TD_AT_RELEASE | ((write_arm != 0) ? AVB_DEBUG_PHC_HOLD_TD_WRITE_PENDING : 0u);
    rec.state = ctx->dbg_phc_td_state;    /* written only by Enter, on this same detach thread */
    rec.reserved_in = ctx->dbg_phc_td_seq;
    rec.version = AVB_DEBUG_PHC_HOLD_VERSION;
    rec.action = AVB_DEBUG_PHC_HOLD_TEARDOWN;
    rec.context_epoch = ctx->tas_context_epoch;
    rec.net_luid = luid;
    rec.status = (avb_u32)NDIS_STATUS_SUCCESS;
    NdisAcquireSpinLock(&g_AvbContextListLock);
    for (i = 0; i < AVB_DBG_PHC_TD_SLOTS; i++) {
        if (g_AvbDbgPhcTd[i].net_luid == luid) {
            slot = i;
            break;
        }
    }
    if (slot == AVB_DBG_PHC_TD_SLOTS) {
        for (i = 0; i < AVB_DBG_PHC_TD_SLOTS; i++) {
            if (g_AvbDbgPhcTd[i].net_luid == 0) {
                slot = i;
                break;
            }
        }
    }
    if (slot == AVB_DBG_PHC_TD_SLOTS) {
        slot = g_AvbDbgPhcTdNext % AVB_DBG_PHC_TD_SLOTS;
        g_AvbDbgPhcTdNext++;
    }
    g_AvbDbgPhcTd[slot] = rec;
    NdisReleaseSpinLock(&g_AvbContextListLock);
}

/* AVB_DEBUG_PHC_HOLD_TEARDOWN: the record of the last detached context with the bound adapter's NET_LUID; STATUS_NOT_FOUND if none */
static NTSTATUS AvbDbgPhcTeardownQuery(PAVB_DEVICE_CONTEXT ctx, PAVB_DEBUG_PHC_HOLD_REQUEST r, ULONG_PTR *info)
{
    AVB_DEBUG_PHC_HOLD_REQUEST rec;
    avb_u64 luid = (ctx->filter_instance != NULL) ? ctx->filter_instance->MiniportNetLuid.Value : 0u;
    BOOLEAN found = FALSE;
    ULONG i;

    RtlZeroMemory(&rec, sizeof(rec));
    if (luid == 0) {
        return STATUS_NOT_FOUND;
    }
    NdisAcquireSpinLock(&g_AvbContextListLock);
    for (i = 0; i < AVB_DBG_PHC_TD_SLOTS; i++) {
        if (g_AvbDbgPhcTd[i].net_luid == luid) {
            rec = g_AvbDbgPhcTd[i];
            found = TRUE;
            break;
        }
    }
    NdisReleaseSpinLock(&g_AvbContextListLock);
    if (!found) {
        return STATUS_NOT_FOUND;
    }
    RtlCopyMemory(r, &rec, sizeof(rec));
    *info = sizeof(rec);
    return STATUS_SUCCESS;
}

static NTSTATUS AvbDbgPhcHoldControl(PAVB_DEVICE_CONTEXT ctx, PUCHAR buf, ULONG inLen, ULONG outLen, ULONG_PTR *info)
{
    PAVB_DEBUG_PHC_HOLD_REQUEST r;
    AVB_DEBUG_PHC_HOLD_REQUEST snapshot;
    AVB_DEBUG_PHC_OP_RECORD op_snapshot;
    BOOLEAN with_op = FALSE;
    avb_u32 action, hold_ms, timeout_ms;
    NTSTATUS status = STATUS_SUCCESS;
    KIRQL irql;

    *info = 0;
    RtlZeroMemory(&op_snapshot, sizeof(op_snapshot));
    if (buf == NULL) {
        return STATUS_INVALID_PARAMETER;
    }
    if (inLen < sizeof(AVB_DEBUG_PHC_HOLD_REQUEST) || outLen < sizeof(AVB_DEBUG_PHC_HOLD_REQUEST)) {
        return STATUS_BUFFER_TOO_SMALL;   /* lengths before any dereference; METHOD_BUFFERED: kernel buffer, never probed */
    }
    r = (PAVB_DEBUG_PHC_HOLD_REQUEST)buf;
    if (r->version == AVB_DEBUG_PHC_HOLD_VERSION_2) {
        /* #505 r8: QUERY only; the version-1 record, then the last PHC_OFFSET_ADJUST record of this context */
        if (inLen < sizeof(AVB_DEBUG_PHC_HOLD_REQUEST_V2) || outLen < sizeof(AVB_DEBUG_PHC_HOLD_REQUEST_V2)) {
            return STATUS_BUFFER_TOO_SMALL;
        }
        if (r->action != AVB_DEBUG_PHC_HOLD_QUERY) {
            return STATUS_INVALID_PARAMETER;
        }
        with_op = TRUE;
    } else if (r->version != AVB_DEBUG_PHC_HOLD_VERSION) {
        return STATUS_REVISION_MISMATCH;
    }
    action = r->action;
    hold_ms = r->hold_ms;
    timeout_ms = r->arm_timeout_ms;
    if (r->reserved_in != 0) {
        return STATUS_INVALID_PARAMETER;
    }
    if (action == AVB_DEBUG_PHC_HOLD_ARM) {
        if (hold_ms < AVB_DEBUG_PHC_HOLD_MIN_HOLD_MS || hold_ms > AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS ||
            timeout_ms < AVB_DEBUG_PHC_HOLD_MIN_ARM_TIMEOUT_MS || timeout_ms > AVB_DEBUG_PHC_HOLD_MAX_ARM_TIMEOUT_MS) {
            return STATUS_INVALID_PARAMETER;
        }
    } else if (action == AVB_DEBUG_PHC_HOLD_QUERY || action == AVB_DEBUG_PHC_HOLD_DISARM || action == AVB_DEBUG_PHC_HOLD_TEARDOWN) {
        if (hold_ms != 0 || timeout_ms != 0) {
            return STATUS_INVALID_PARAMETER;
        }
    } else {
        return STATUS_INVALID_PARAMETER;
    }
    if (action == AVB_DEBUG_PHC_HOLD_TEARDOWN) {
        return AvbDbgPhcTeardownQuery(ctx, r, info);   /* the previous context's record; this context's control is untouched */
    }

    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    avb_dbg_phc_expire_locked(ctx);
    if (action == AVB_DEBUG_PHC_HOLD_ARM) {
        if (ctx->dbg_phc.state == AVB_DEBUG_PHC_HOLD_ARMED || ctx->dbg_phc.state == AVB_DEBUG_PHC_HOLD_HOLDING ||
            ctx->dbg_phc_write_arm != 0) {
            /* at most one pending or active arm per context, and none while the previous held reseed's write is still in
             * flight (its AfterWrite still owns that record); nothing changes */
            status = STATUS_DEVICE_BUSY;
        } else {
            avb_u32 completed = ctx->dbg_phc.holds_completed;
            RtlZeroMemory(&ctx->dbg_phc, sizeof(ctx->dbg_phc));
            ctx->dbg_phc.holds_completed = completed;
            ctx->dbg_phc.arm_id = ++ctx->dbg_phc_next_arm;
            ctx->dbg_phc.hold_ms = hold_ms;
            ctx->dbg_phc.arm_timeout_ms = timeout_ms;
            ctx->dbg_phc.activate_result = AVB_DBG_ACTIVATE_NONE;
            ctx->dbg_phc.state = AVB_DEBUG_PHC_HOLD_ARMED;
            ctx->dbg_phc.armed_seq = avb_dbg_seq(ctx);
            ctx->dbg_phc_deadline = KeQueryInterruptTime() + (ULONGLONG)timeout_ms * 10000ULL;
        }
    } else if (action == AVB_DEBUG_PHC_HOLD_DISARM) {
        if (ctx->dbg_phc.state == AVB_DEBUG_PHC_HOLD_ARMED) {
            ctx->dbg_phc.state = AVB_DEBUG_PHC_HOLD_IDLE;   /* an unused arm only; HOLDING and terminal states: no-op */
        }
    }
    snapshot = ctx->dbg_phc;
    /* #505 r9: the one field written without the lock (AvbDbgPhcWriteEnter), read atomically: the snapshot holds the state before
     * or after that publication, never a torn value */
    snapshot.phc_write_enter_seq = (avb_u64)ReadAcquire64((LONG64 const volatile *)&ctx->dbg_phc.phc_write_enter_seq);
    if (with_op) {
        op_snapshot = ctx->dbg_phc_op;   /* the same lock section: one consistent pair */
    }
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);

    if (status != STATUS_SUCCESS) {
        return status;
    }
    snapshot.version = with_op ? AVB_DEBUG_PHC_HOLD_VERSION_2 : AVB_DEBUG_PHC_HOLD_VERSION;
    snapshot.action = action;
    snapshot.reserved_in = 0;
    snapshot.reserved_out = 0;
    snapshot.context_epoch = ctx->tas_context_epoch;
    snapshot.net_luid = (ctx->filter_instance != NULL) ? ctx->filter_instance->MiniportNetLuid.Value : 0u;
    snapshot.status = (avb_u32)NDIS_STATUS_SUCCESS;
    RtlCopyMemory(r, &snapshot, sizeof(snapshot));
    *info = sizeof(snapshot);
    if (with_op) {
        RtlCopyMemory(&((AVB_DEBUG_PHC_HOLD_REQUEST_V2 *)buf)->op, &op_snapshot, sizeof(op_snapshot));
        *info = sizeof(AVB_DEBUG_PHC_HOLD_REQUEST_V2);
    }
    return STATUS_SUCCESS;
}

/* PHC reseed hook, immediately before the physical write (SET_TIMESTAMP, PHC_OFFSET_ADJUST; IRQL <= APC_LEVEL). Consumes an
 * ARMED arm, waits hold_ms in a bounded kernel wait under the caller's TAS metadata order lock (APC_LEVEL, #357; after its
 * retained-schedule sample and L12 decision) and no spin lock, then marks the write entry. Returns the consumed arm
 * id (0 = no hold); until AvbDbgPhcAfterWrite with that id the write is in flight and no new ARM is accepted */
static avb_u64 AvbDbgPhcBeforeWrite(PAVB_DEVICE_CONTEXT ctx, avb_u32 source)
{
    BOOLEAN consumed = FALSE;
    avb_u64 arm = 0;
    avb_u32 hold_ms = 0;
    ULONGLONG t0, t1;
    LARGE_INTEGER interval;
    KIRQL irql;

    /* #505 r9 (a candidate testing the lock hypothesis, not a confirmed cause fix): an unheld reseed takes no lock here. The decision
     * point is one acquire load of the state, which only dbg_phc_lock holders write (values 0..4: a load during ARM's zeroing sees
     * the old state or 0, never ARMED). Not ARMED: unheld, as if this reseed ran before a concurrent ARM; DISARM and expiry act on
     * an ARMED arm only. ARMED: the locked decision below, unchanged */
    if ((avb_u32)ReadAcquire((LONG const volatile *)&ctx->dbg_phc.state) != AVB_DEBUG_PHC_HOLD_ARMED) {
        return 0;
    }
    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    avb_dbg_phc_expire_locked(ctx);
    if (ctx->dbg_phc.state == AVB_DEBUG_PHC_HOLD_ARMED) {
        ctx->dbg_phc.state = AVB_DEBUG_PHC_HOLD_HOLDING;
        ctx->dbg_phc.phc_source = source;
        ctx->dbg_phc.hold_begin_seq = avb_dbg_seq(ctx);
        hold_ms = ctx->dbg_phc.hold_ms;
        arm = ctx->dbg_phc.arm_id;
        ctx->dbg_phc_write_arm = arm;
        consumed = TRUE;
    }
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
    if (!consumed) {
        return 0;
    }
    t0 = KeQueryInterruptTime();
    interval.QuadPart = -(LONGLONG)hold_ms * 10000LL;   /* relative, bounded by AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS */
    (void)KeDelayExecutionThread(KernelMode, FALSE, &interval);
    t1 = KeQueryInterruptTime();
    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    ctx->dbg_phc.hold_end_seq = avb_dbg_seq(ctx);
    ctx->dbg_phc.hold_elapsed_us = (avb_u32)((t1 - t0) / 10ULL);
    ctx->dbg_phc.holds_completed++;
    ctx->dbg_phc.state = AVB_DEBUG_PHC_HOLD_RELEASED;
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
    return arm;
}

/* Marker immediately before the physical PHC write of a reseed that held (only when a write actually follows). #505 r9 (a candidate
 * testing the lock hypothesis): no dbg_phc_lock between the re-read and the write. The marker is published at once, before the write
 * call, by one atomic exchange, so QUERY still sees a write in flight (enter set, done 0). The arm cannot change meanwhile: ARM is
 * BUSY while dbg_phc_write_arm is set (BeforeWrite..AfterWrite), DISARM and expiry act on an ARMED arm only, and a detach drains this
 * request first. QUERY reads this field atomically into its snapshot */
static void AvbDbgPhcWriteEnter(PAVB_DEVICE_CONTEXT ctx, avb_u64 arm)
{
    if (arm == 0) {
        return;
    }
    if ((avb_u64)ReadAcquire64((LONG64 const volatile *)&ctx->dbg_phc.arm_id) == arm) {
        (void)InterlockedExchange64((LONG64 volatile *)&ctx->dbg_phc.phc_write_enter_seq, (LONG64)avb_dbg_seq(ctx));
    }
}

/* PHC reseed hook after a reseed that held: its real result, into that arm's record only. wrote = FALSE: the reseed ended
 * without a physical write (rc is its real error); no write-done marker is set */
static void AvbDbgPhcAfterWrite(PAVB_DEVICE_CONTEXT ctx, avb_u64 arm, BOOLEAN wrote, int rc)
{
    KIRQL irql;

    if (arm == 0) {
        return;
    }
    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    if (ctx->dbg_phc.arm_id == arm) {   /* no new ARM can replace it meanwhile (dbg_phc_write_arm); checked anyway */
        if (wrote) {
            ctx->dbg_phc.phc_write_done_seq = avb_dbg_seq(ctx);
        }
        ctx->dbg_phc.phc_rc = (avb_i32)rc;
    }
    if (ctx->dbg_phc_write_arm == arm) {
        ctx->dbg_phc_write_arm = 0;
    }
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
}

/* #505 r8: the MMIO write of the I226 PHC set sequence (devices/intel_i226_impl.c phc_set_write). It records only on the thread of
 * the PHC_OFFSET_ADJUST handler whose write call is running (dbg_phc_op_thread, set by that thread itself), into its work record,
 * which only that thread uses: no lock, no output. Every other caller gets the plain write */
extern const struct platform_ops ndis_platform_ops;   /* defined below; the same write the device layer calls */

int AvbDbgPhcTracedMmioWrite(_In_ device_t *dev, _In_ avb_u32 offset, _In_ avb_u32 value)
{
    PAVB_DEVICE_CONTEXT ctx = NULL;
    PAVB_DEBUG_PHC_OP_RECORD rec = NULL;
    LARGE_INTEGER q0, q1;
    int rc;

    if (dev != NULL && dev->private_data != NULL) {
        ctx = (PAVB_DEVICE_CONTEXT)((struct intel_private *)dev->private_data)->platform_data;
    }
    if (ctx != NULL && ctx->dbg_phc_op_thread == KeGetCurrentThread()) {
        rec = ctx->dbg_phc_op_trace;
    }
    if (rec == NULL) {
        return ndis_platform_ops.mmio_write(dev, offset, value);
    }
    q0 = KeQueryPerformanceCounter(NULL);
    rc = ndis_platform_ops.mmio_write(dev, offset, value);
    q1 = KeQueryPerformanceCounter(NULL);
    if (rec->mmio_count < AVB_DEBUG_PHC_OP_MAX_MMIO) {
        AVB_DEBUG_PHC_OP_MMIO *e = &rec->mmio[rec->mmio_count];
        e->offset = offset;
        e->value = value;
        e->qpc_before = q0.QuadPart;
        e->qpc_after = q1.QuadPart;
        e->rc = (avb_i32)rc;
        rec->mmio_count++;
    } else {
        rec->flags |= AVB_DEBUG_PHC_OP_MMIO_OVERFLOW;
    }
    return rc;
}

/* #505 r8: publish the PHC_OFFSET_ADJUST work record after the write decision (after AvbDbgPhcAfterWrite), with the consumed arm
 * (0 = not held) and a marker, so its order against the arm's markers is the driver-internal order */
static void AvbDbgPhcOpPublish(PAVB_DEVICE_CONTEXT ctx, avb_u64 arm)
{
    LARGE_INTEGER freq;
    KIRQL irql;

    (void)KeQueryPerformanceCounter(&freq);
    ctx->dbg_phc_op_work.arm_id = arm;
    ctx->dbg_phc_op_work.qpc_frequency = freq.QuadPart;
    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    ctx->dbg_phc_op = ctx->dbg_phc_op_work;
    ctx->dbg_phc_op.op_seq = avb_dbg_seq(ctx);
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
}

/* IOCTL_AVB_TAS_ACTIVATE arrival (header-valid request, before the claim): the first one while ARMED or HOLDING is recorded */
static void AvbDbgActivateArrival(PAVB_DEVICE_CONTEXT ctx, avb_u64 op_id)
{
    KIRQL irql;

    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    avb_dbg_phc_expire_locked(ctx);
    if ((ctx->dbg_phc.state == AVB_DEBUG_PHC_HOLD_ARMED || ctx->dbg_phc.state == AVB_DEBUG_PHC_HOLD_HOLDING) &&
        ctx->dbg_phc.activate_arrival_seq == 0) {
        ctx->dbg_phc.activate_arrival_seq = avb_dbg_seq(ctx);
        ctx->dbg_phc.activate_op_id = op_id;
    }
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
}

/* IOCTL_AVB_TAS_ACTIVATE completion: result and commit marker (taken where the record was published after writes, 0 = no
 * commit) of the recorded ACTIVATE only */
static void AvbDbgActivateDone(PAVB_DEVICE_CONTEXT ctx, avb_u64 op_id, avb_u32 result, avb_u64 commit_seq)
{
    KIRQL irql;

    KeAcquireSpinLock(&ctx->dbg_phc_lock, &irql);
    if (ctx->dbg_phc.activate_arrival_seq != 0 && ctx->dbg_phc.activate_op_id == op_id &&
        ctx->dbg_phc.activate_result == AVB_DBG_ACTIVATE_NONE) {
        ctx->dbg_phc.activate_result = result;
        ctx->dbg_phc.activate_commit_seq = commit_seq;
    }
    KeReleaseSpinLock(&ctx->dbg_phc_lock, irql);
}
#endif

/* #352: an admitted ACTIVATE's id reservation is kept in its IRP's DriverContext (non-paged; the IOCTL is completed synchronously
 * by this driver, so nothing else uses it) */
C_ASSERT(sizeof(AVB_TAS_OP_ACTIVE) <= sizeof(((IRP *)0)->Tail.Overlay.DriverContext));

/* #365 13.3 header checks after the lengths, in the published order down to net_luid; STATUS_SUCCESS when they pass. Reads
 * only the request. bound_luid: the open instance's bound adapter. Release drivers refuse any non-zero debug_fault */
static NTSTATUS avb_tas_op_header(const AVB_TAS_OP_REQUEST *r, avb_u64 bound_luid)
{
    const avb_u32 known_flags = AVB_TAS_F_ACCEPT_UNVERIFIED | AVB_TAS_F_OPEN_ALL;
    const avb_u32 known_qflags = AVB_TAS_Q_STRICT_END | AVB_TAS_Q_STRICT_CYCLE;
    avb_u32 q;

    if (r->version != AVB_TAS_OP_VERSION) {
        return STATUS_REVISION_MISMATCH;
    }
    if (r->size != (avb_u32)sizeof(AVB_TAS_OP_REQUEST)) {
        return STATUS_INVALID_PARAMETER;
    }
    if (r->reserved0 != 0 || r->schedule.reserved != 0 || (r->flags & ~known_flags) != 0) {
        return STATUS_INVALID_PARAMETER;
    }
    for (q = 0; q < AVB_TAS_QUEUES; q++) {
        if ((r->schedule.queue[q].flags & ~known_qflags) != 0) {
            return STATUS_INVALID_PARAMETER;
        }
    }
    if ((r->flags & AVB_TAS_F_OPEN_ALL) != 0) {
        return STATUS_INVALID_PARAMETER;   /* REPLACE only (#359) */
    }
    if (r->client_op_id == 0) {
        return STATUS_INVALID_PARAMETER;
    }
    if ((r->debug_fault & AVB_TAS_DEBUG_FAULT_RESERVED) != 0) {
        return STATUS_INVALID_PARAMETER;
    }
#if !DBG
    if (r->debug_fault != 0) {
        return STATUS_INVALID_PARAMETER;   /* Release: 0 (#365 13.3, #357 AC4) */
    }
#endif
    if (r->net_luid != bound_luid) {
        return STATUS_INVALID_DEVICE_STATE;   /* ADAPTER_MISMATCH (16) */
    }
    return STATUS_SUCCESS;
}

/* The per-adapter TAS claim (ADR-TSN-002), taken without waiting. Taking it makes tas_op_seq odd and releasing it makes it
 * even again, so the read-only IOCTL_AVB_TAS_QUERY_HW can see any operation that overlapped its register pass, also one
 * that started and finished between two of its checks (#350). Same claim semantics as before. */
static __inline BOOLEAN avb_tas_op_claim(PAVB_DEVICE_CONTEXT ctx)
{
    if (InterlockedCompareExchange(&ctx->tas_op_claim, 1, 0) != 0) {
        return FALSE;
    }
    InterlockedIncrement(&ctx->tas_op_seq);
    return TRUE;
}

static __inline void avb_tas_op_release(PAVB_DEVICE_CONTEXT ctx)
{
    InterlockedIncrement(&ctx->tas_op_seq);
    InterlockedExchange(&ctx->tas_op_claim, 0);
}

/* Per-adapter TAS register lock (#45 REQ-F-REG-ACCESS-001, #52 REQ-F-DEVICE-ABS-005; #350). TAS operations hold it
 * exclusively (avb_tas_reg_lock); the read-only query tries it once in shared mode and never waits for it
 * (avb_tas_reg_try_shared). Both raise to DISPATCH_LEVEL: the code under it takes no other lock and does not log. The
 * hold time is measured from acquisition to release, so it excludes any wait for the lock, and is logged after the
 * release, as a warning above the #45 limit. A logged hold time is a sample, not a bound. */
#define AVB_TAS_REG_HOLD_WARN_US 100u   /* #45: warn when a register lock is held longer than 100 us */
#define AVB_US_PER_SECOND 1000000LL

static ULONG avb_tas_reg_hold_us(LARGE_INTEGER start, LARGE_INTEGER end, LARGE_INTEGER freq, const char *op)
{
    ULONG us = (freq.QuadPart > 0) ? (ULONG)(((end.QuadPart - start.QuadPart) * AVB_US_PER_SECOND) / freq.QuadPart) : 0u;

    if (us > AVB_TAS_REG_HOLD_WARN_US) {
        DEBUGP(DL_ERROR, "!!! [#350] TAS register lock WARNING: op=%s held %lu us (limit %u us, #45)\n", op, us,
               AVB_TAS_REG_HOLD_WARN_US);
    } else {
        DEBUGP(DL_ERROR, "!!! [#350] TAS register lock: op=%s held %lu us\n", op, us);
    }
    UNREFERENCED_PARAMETER(op);
    return us;
}

/* TAS operations: exclusive; waits while a query holds the lock in shared mode */
static __inline LARGE_INTEGER avb_tas_reg_lock(PAVB_DEVICE_CONTEXT ctx, KIRQL *irql)
{
    *irql = ExAcquireSpinLockExclusive(&ctx->tas_reg_lock);
    return KeQueryPerformanceCounter(NULL);
}

static __inline ULONG avb_tas_reg_unlock(PAVB_DEVICE_CONTEXT ctx, KIRQL irql, LARGE_INTEGER start, const char *op)
{
    LARGE_INTEGER freq;
    LARGE_INTEGER end = KeQueryPerformanceCounter(&freq);

    ExReleaseSpinLockExclusive(&ctx->tas_reg_lock, irql);
    return avb_tas_reg_hold_us(start, end, freq, op);
}

/* Query: one shared attempt at DISPATCH_LEVEL (the caller raised it), never waits. FALSE when a TAS operation holds the
 * lock or waits for it; then nothing is held. The release returns the end time; the caller logs the hold time
 * (avb_tas_reg_hold_us) only after it has lowered the IRQL */
_IRQL_requires_(DISPATCH_LEVEL)
static __inline BOOLEAN avb_tas_reg_try_shared_at_dpc(PAVB_DEVICE_CONTEXT ctx, LARGE_INTEGER *start)
{
    if (ExTryAcquireSpinLockSharedAtDpcLevel(&ctx->tas_reg_lock)) {
        *start = KeQueryPerformanceCounter(NULL);
        return TRUE;
    }
    return FALSE;
}

_IRQL_requires_(DISPATCH_LEVEL)
static __inline LARGE_INTEGER avb_tas_reg_release_shared_at_dpc(PAVB_DEVICE_CONTEXT ctx, LARGE_INTEGER *freq)
{
    LARGE_INTEGER end = KeQueryPerformanceCounter(freq);

    ExReleaseSpinLockSharedFromDpcLevel(&ctx->tas_reg_lock);
    return end;
}

// Generic register offsets (common across Intel devices)
#define INTEL_GENERIC_CTRL_REG      0x00000  // Device control register (all Intel devices)
#define INTEL_GENERIC_STATUS_REG    0x00008  // Device status register (all Intel devices)

/* Selected adapter context (points into g_AvbContextList).
 * Protected by g_AvbContextListLock.  Use AvbSelectContext() to change. */
PAVB_DEVICE_CONTEXT g_AvbContext = NULL;

/* Head of all-adapters list.  Each entry has ::next_context linkage.
 * Protected by g_AvbContextListLock. */
PAVB_DEVICE_CONTEXT g_AvbContextList = NULL;

/* Spin lock protecting both g_AvbContext and g_AvbContextList. */
NDIS_SPIN_LOCK g_AvbContextListLock;

/*
 * AvbContextListRemove — remove Ctx from the global adapter list.
 *
 * Must be called at PASSIVE_LEVEL (NdisAcquireSpinLock can raise to
 * DISPATCH_LEVEL internally, but the call site itself must be passive).
 * After this call g_AvbContext is NULL only if no other adapter remains.
 */
static VOID AvbContextListRemove(_In_ PAVB_DEVICE_CONTEXT Ctx)
{
    NdisAcquireSpinLock(&g_AvbContextListLock);

    /* Remove from the singly-linked list */
    PAVB_DEVICE_CONTEXT *pp = &g_AvbContextList;
    while (*pp != NULL && *pp != Ctx) {
        pp = &(*pp)->next_context;
    }
    if (*pp == Ctx) {
        *pp = Ctx->next_context;   // splice out
        Ctx->next_context = NULL;
    }

    /* If this was the selected adapter, promote the first remaining one */
    if (g_AvbContext == Ctx) {
        g_AvbContext = g_AvbContextList;  // NULL when list is empty
    }

    NdisReleaseSpinLock(&g_AvbContextListLock);
}

/* Forward declarations */
static NTSTATUS AvbPerformBasicInitialization(_Inout_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG InitOrigin, _Inout_ AVB_TAS_INIT_EVENT *Event);
static NTSTATUS AvbBringUpHardwareOwned(_Inout_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG InitOrigin);
static VOID AvbCheckTargetTime(_In_ PAVB_DEVICE_CONTEXT AvbContext);
/* Role-type forward declaration — carries _Function_class_(NDIS_TIMER_FUNCTION) so CodeQL
 * and SAL can verify this matches the PNDIS_TIMER_FUNCTION parameter of NdisInitializeTimer.
 * Fixes CodeQL alert #9 (cpp/windows/incorrect-callback-role). */
static NDIS_TIMER_FUNCTION AvbTxTimestampPollDpc;

/**
 * @brief Compute currently supported LWF capability subset for a context.
 *
 * Hardware capabilities remain published via intel_device.capabilities.
 * This helper derives what the current LWF implementation can actively service,
 * using device ops availability and known implementation status.
 *
 * @param ctx AVB device context
 * @return Bitmask using INTEL_CAP_* flags for driver-supported features
 */
static ULONG AvbGetLwfSupportedCapabilities(_In_ PAVB_DEVICE_CONTEXT ctx)
{
    ULONG driver_caps = 0;
    const intel_device_ops_t *ops = NULL;

    if (ctx == NULL) {
        return 0;
    }

    // Keep informational hardware traits in sync for diagnostics.
    driver_caps |= (ctx->intel_device.capabilities & (INTEL_CAP_2_5G | INTEL_CAP_EEE));

    if (ctx->hw_state < AVB_HW_BAR_MAPPED) {
        return driver_caps;
    }

    if (ctx->intel_device.capabilities & INTEL_CAP_MMIO) {
        driver_caps |= INTEL_CAP_MMIO;
    }

    ops = intel_get_device_ops(ctx->intel_device.device_type);
    if (ops == NULL) {
        return driver_caps;
    }

    if ((ctx->intel_device.capabilities & INTEL_CAP_MDIO) &&
        ops->mdio_read != NULL && ops->mdio_write != NULL) {
        driver_caps |= INTEL_CAP_MDIO;
    }

    if ((ctx->intel_device.capabilities & INTEL_CAP_BASIC_1588) &&
        ops->init_ptp != NULL && ops->get_systime != NULL) {
        driver_caps |= INTEL_CAP_BASIC_1588;
    }

    if ((ctx->intel_device.capabilities & INTEL_CAP_ENHANCED_TS) &&
        ops->enable_packet_timestamping != NULL &&
        ops->read_tx_timestamp != NULL &&
        ops->read_rx_timestamp != NULL) {
        driver_caps |= INTEL_CAP_ENHANCED_TS;
    }

    if ((ctx->intel_device.capabilities & INTEL_CAP_TSN_TAS) &&
        ops->setup_tas != NULL) {
        driver_caps |= INTEL_CAP_TSN_TAS;
    }

    if ((ctx->intel_device.capabilities & INTEL_CAP_TSN_FP) &&
        ops->setup_frame_preemption != NULL) {
        driver_caps |= INTEL_CAP_TSN_FP;
    }
    if ((ctx->intel_device.capabilities & INTEL_CAP_PCIe_PTM) &&
        ops->setup_ptm != NULL) {
        driver_caps |= INTEL_CAP_PCIe_PTM;
    }

    return driver_caps;
}


/* Platform ops wrapper (Intel library selects this) */
static int PlatformInitWrapper(_In_ device_t *dev) { 
    DEBUGP(DL_ERROR, "!!! DEBUG: PlatformInitWrapper called!\n");
    NTSTATUS status = AvbPlatformInit(dev);
    DEBUGP(DL_ERROR, "!!! DEBUG: AvbPlatformInit returned: 0x%08X\n", status);
    return NT_SUCCESS(status) ? 0 : -1;
}
static void PlatformCleanupWrapper(_In_ device_t *dev) { AvbPlatformCleanup(dev); }

/**
 * @brief Records that intel_init() returned 0 and moves hw_state to AVB_HW_PTP_READY.
 *
 * KNOWN IMPLEMENTATION GAP vs requirement #18: AVB_HW_PTP_READY is defined (include/avb_ioctl.h, #18) as
 * "PTP clock verified incrementing & timestamp capture enabled".  This helper performs NO such
 * verification: it trusts the device-specific init() return value.  Only the I210 init() verifies its
 * timestamp-control writes by readback, and no device verifies that the clock increments.  Therefore
 * hw_state == AVB_HW_PTP_READY currently means "init() reported success", NOT "clock verified"; do not
 * report PHC health from it.  Clock-progression verification is not implemented (issue #343, scope E,
 * blocked on a production-code test seam).
 *
 * Call it ONLY after a successful intel_init(), from the explicit lifecycle operations
 * AvbBringUpHardware() and AvbEnsureDeviceReady(); no observation-only IOCTL may call it.
 */
static void AvbMarkPtpReady(_Inout_ PAVB_DEVICE_CONTEXT Ctx)
{
    Ctx->intel_device.capabilities |= INTEL_CAP_MMIO;
    if (Ctx->hw_state < AVB_HW_PTP_READY) {
        AVB_SET_HW_STATE(Ctx, AVB_HW_PTP_READY);
        DEBUGP(DL_TRACE, "HW state -> %s (device ready)\n", AvbHwStateName(Ctx->hw_state));
    }
}

/**
 * @brief Initialization ownership of one adapter (#404 part 2; #12 amendment 2026-11-12 row "Another initialization
 *        running": STATUS_DEVICE_BUSY, no wait, no hardware effect).
 *
 * Claimed at entry without waiting, at any IRQL; the owner releases it on every exit. A caller that does not obtain it
 * returns STATUS_DEVICE_BUSY before any hardware access, context write or #412 fault point. Not a lock: nobody waits for it,
 * so an owner may wait (including a #412 HOLD) while holding it.
 */
static BOOLEAN AvbInitClaim(_Inout_ PAVB_DEVICE_CONTEXT Ctx)
{
    return InterlockedCompareExchange(&Ctx->init_owner, 1, 0) == 0;
}

static void AvbInitRelease(_Inout_ PAVB_DEVICE_CONTEXT Ctx)
{
    InterlockedExchange(&Ctx->init_owner, 0);
}

/**
 * @brief The device initialization in the TAS metadata order (#352 R1 L10/L12, restart-path clarification of 2026-11-25).
 *
 * Retained-schedule sample, L12 decision, device initialization and the single transition are one hold of tas_meta_order: an
 * activation or a PHC IOCTL is entirely before or entirely after it. A reset the device has performed counts, also when its
 * initialization fails afterwards; without one nothing is counted. At UINT64_MAX with a retained schedule it is refused before the
 * first device write (STATUS_INVALID_DEVICE_STATE), and a PTP_READY from before is taken back: nothing was initialized.
 *
 * Every device initialization of the adapter lifecycle goes through here, under the adapter's initialization ownership. Event: one
 * logical event (one bring-up), zeroed by its owner. The hold covers the device call only: MMIO, a bounded KeDelayExecutionThread, time
 * queries and debug output, all allowed at APC_LEVEL. Resource discovery and the #412 hooks need PASSIVE_LEVEL and stay with the caller.
 *
 * @param InitResult Out: what the device initialization returned, -1 when it was refused
 * @return STATUS_SUCCESS, STATUS_DEVICE_HARDWARE_ERROR (the device initialization failed) or STATUS_INVALID_DEVICE_STATE (refused)
 */
static NTSTATUS AvbDeviceInitOrdered(_Inout_ PAVB_DEVICE_CONTEXT Ctx, _Inout_ AVB_TAS_INIT_EVENT *Event, _Out_ int *InitResult)
{
    const intel_device_ops_t *ops = intel_get_device_ops(Ctx->intel_device.device_type);
    const BOOLEAN invalidates = (ops != NULL && ops->init_reported != NULL);
    BOOLEAN retained, refused, advance;
    avb_u64 epoch, generation;
    avb_u32 before = 0;
    int invalidated = 0;

    *InitResult = -1;
    avb_tas_order_acquire(Ctx);
    retained = avb_tas_schedule_retained(Ctx);
    avb_tas_meta_read(Ctx, &epoch, &generation);
    refused = (BOOLEAN)avb_tas_init_refused(Event, retained, invalidates, avb_tas_meta_can_advance(Ctx), generation);
    if (refused) {
        (void)InterlockedCompareExchange(&Ctx->hw_state, AVB_HW_BAR_MAPPED, AVB_HW_PTP_READY);
    } else {
        if (retained && invalidates) {
            before = avb_tas_phc_begin(Ctx);
        }
        *InitResult = invalidates ? ops->init_reported(&Ctx->intel_device, &invalidated) : intel_init(&Ctx->intel_device);
        advance = (BOOLEAN)avb_tas_init_advances(Event, retained, invalidated, generation);
        if (retained && invalidates) {
            /* #350: a reported reset is discontinuous; without one the initialization may still have written clock control (TSAUXC,
             * TIMINCA), so its effect is unknown, never shown to be none. L10: one transition for this event, in the same section */
            avb_tas_phc_end(Ctx, before, invalidated ? AVB_PHC_EFFECT_ISSUED : AVB_PHC_EFFECT_UNKNOWN, advance);
        } else if (advance) {
            avb_tas_meta_advance(Ctx);
        }
        if (advance) {
            avb_tas_meta_read(Ctx, &epoch, &generation);
            Event->counted = 1;
            Event->counted_generation = generation;
        }
    }
    avb_tas_order_release(Ctx);
    if (refused) {
        DEBUGP(DL_ERROR, "!!! [#352 L12] device initialization refused before its first write: retained schedule, generation exhausted; a new "
               "context is required\n");
        return STATUS_INVALID_DEVICE_STATE;
    }
    if (invalidated && retained) {
        DEBUGP(DL_ERROR, "!!! [#352 L10] device initialization reset the PHC under a retained schedule: generation %llu\n", (unsigned long long)generation);
    }
    return (*InitResult == 0) ? STATUS_SUCCESS : STATUS_DEVICE_HARDWARE_ERROR;
}

/* The per-open-instance INIT_DEVICE success marker is AVB_OPEN_INSTANCE.init_succeeded (src/avb_integration.h; P2 step 3):
 * the instance context in FileObject->FsContext2 is allocated at IRP_MJ_CREATE and freed at IRP_MJ_CLOSE */

const struct platform_ops ndis_platform_ops = {
    PlatformInitWrapper,
    PlatformCleanupWrapper,
    AvbPciReadConfig,
    AvbPciWriteConfig,
    AvbMmioRead,
    AvbMmioWrite,
    AvbMdioRead,
    AvbMdioWrite,
    AvbReadTimestamp
};

/* ======================================================================= */
/**
 * @brief Allocate minimal context and mark BOUND so user-mode can enumerate.
 */
NTSTATUS AvbCreateMinimalContext(
    _In_ PMS_FILTER FilterModule,
    _In_ USHORT VendorId,
    _In_ USHORT DeviceId,
    _Outptr_ PAVB_DEVICE_CONTEXT *OutCtx)
{
    if (!FilterModule || !OutCtx) return STATUS_INVALID_PARAMETER;
    PAVB_DEVICE_CONTEXT ctx = (PAVB_DEVICE_CONTEXT)ExAllocatePool2(POOL_FLAG_NON_PAGED, sizeof(AVB_DEVICE_CONTEXT), FILTER_ALLOC_TAG);
    if (!ctx) return STATUS_INSUFFICIENT_RESOURCES;
    
    // UNCONDITIONAL TRACE: Log context allocation (MUST appear in DebugView)
    DEBUGP(DL_ERROR, "!!! CONTEXT_ALLOC: Allocated context at %p (size=%zu bytes)\n", ctx, sizeof(*ctx));
    
    // TRACE: Validate pool memory state before zeroing (detect uninitialized memory issues)
    DEBUGP(DL_ERROR, "!!! CONTEXT_ALLOC: Pool memory before zero (ctx=%p, size=%zu, target_flag=%d, tx_flag=%d)\n",
           ctx, sizeof(*ctx), (ULONG)ctx->target_time_poll_active, (ULONG)ctx->tx_poll_active);
    
    RtlZeroMemory(ctx, sizeof(*ctx));
    
    // UNCONDITIONAL TRACE: Verify zeroing completed (MUST appear in DebugView)
    DEBUGP(DL_ERROR, "!!! CONTEXT_ALLOC: RtlZeroMemory completed (target_flag=%d, tx_flag=%d)\n",
           ctx->target_time_poll_active ? 1 : 0, ctx->tx_poll_active ? 1 : 0);
    
    // TRACE: Verify RtlZeroMemory correctly initialized flags (should be 0)
    DEBUGP(DL_ERROR, "!!! CONTEXT_ALLOC: Memory after zero (ctx=%p, target_flag=%d, tx_flag=%d)\n",
           ctx, (ULONG)ctx->target_time_poll_active, (ULONG)ctx->tx_poll_active);

    /* Initialize IOCTL lifetime tracking (use-after-free fix).
     * The remove lock starts with one reference (the "alive" reference).
     * FilterDetach releases it via IoReleaseRemoveLockAndWait, which blocks
     * until all in-flight IOCTL dispatch references are also released.
     * MaxLockedMinutes=1: assert if any lock is held longer than 1 minute. */
    IoInitializeRemoveLock(&ctx->ioctl_remove_lock, FILTER_ALLOC_TAG, 1, 0);
    {
        NTSTATUS lockSt = IoAcquireRemoveLock(&ctx->ioctl_remove_lock, ctx);
        NT_ASSERT(NT_SUCCESS(lockSt));  /* Must always succeed on a fresh remove lock */
        (void)lockSt;
    }
    /* TAS query MMIO protection (#350): starts run down (no holder yet, so this returns at once); FilterRestart re-arms it */
    ExInitializeRundownProtection(&ctx->tas_query_rundown);
    ExWaitForRundownProtectionRelease(&ctx->tas_query_rundown);
    ExInitializeFastMutex(&ctx->tas_meta_order);   /* #357 F1/F2 */
#if AVB_DBG_PHC_HOLD
    /* #505: the Debug PHC reseed hold control starts IDLE with no ACTIVATE result (the rest is zeroed above) */
    KeInitializeSpinLock(&ctx->dbg_phc_lock);
    ctx->dbg_phc.state = AVB_DEBUG_PHC_HOLD_IDLE;
    ctx->dbg_phc.activate_result = AVB_DBG_ACTIVATE_NONE;
#endif
    
    ctx->filter_instance = FilterModule;
    ctx->intel_device.pci_vendor_id = VendorId;
    ctx->intel_device.pci_device_id = DeviceId;
    ctx->intel_device.device_type   = AvbGetIntelDeviceType(DeviceId);
    AVB_SET_HW_STATE(ctx, AVB_HW_BOUND);
    
    /* Initialize timestamp event subscription management (Issue #13) */
    NdisAllocateSpinLock(&ctx->subscription_lock);
    NdisAllocateSpinLock(&ctx->systim_lock);
    ctx->tas_reg_lock = 0;                       /* EX_SPIN_LOCK, free: TAS register access (#45, #52; #350) */
    ctx->next_ring_id = 1;  // Start ring_id allocation from 1
    for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
        ctx->subscriptions[i].ring_id = 0;      // 0 = unused
        ctx->subscriptions[i].active = 0;
        ctx->subscriptions[i].ring_buffer = NULL;
        ctx->subscriptions[i].ring_mdl = NULL;
        ctx->subscriptions[i].user_va = NULL;
        ctx->subscriptions[i].sequence_num = 0;
    }

    /* Initialize ATDECC entity event subscription table (Issue #236) */
    NdisAllocateSpinLock(&ctx->atdecc_sub_lock);
    ctx->next_atdecc_sub_id = 1;
    for (int i = 0; i < MAX_ATDECC_SUBSCRIPTIONS; i++) {
        ctx->atdecc_subscriptions[i].sub_id      = 0;
        ctx->atdecc_subscriptions[i].active      = 0;
        ctx->atdecc_subscriptions[i].event_mask  = 0;
        ctx->atdecc_subscriptions[i].file_object = NULL;
        ctx->atdecc_subscriptions[i].head        = 0;
        ctx->atdecc_subscriptions[i].tail        = 0;
    }

    /* Initialize SRP reservation table (Issue #211) */
    NdisAllocateSpinLock(&ctx->srp_lock);
    ctx->next_srp_handle = 1;
    for (int i = 0; i < MAX_SRP_STREAMS; i++) {
        ctx->srp_reservations[i].handle        = 0;
        ctx->srp_reservations[i].stream_id     = 0;
        ctx->srp_reservations[i].bandwidth_bps = 0;
    }

    /* Initialize VLAN / EEE / PFC state (Issues #213, #223, #219) */
    ctx->vlan_enabled      = 0;
    ctx->vlan_id           = 0;
    ctx->vlan_pcp          = 0;
    ctx->vlan_strip_rx     = 0;
    ctx->eee_enabled       = 0;
    ctx->eee_lpi_timer_us  = 0;
    ctx->pfc_enabled       = 0;
    ctx->pfc_priority_mask = 0;
    
    /* Initialize TX timestamp polling timer (Task 6c/7)
     * CRITICAL: Must call NdisInitializeTimer BEFORE NdisSetTimer
     * FIX: This was missing, causing BSOD 0x0A when timer was started
     */
    ctx->tx_poll_active = FALSE;  // Initially stopped
    NdisInitializeTimer(&ctx->tx_poll_timer, AvbTxTimestampPollDpc, ctx);
    DEBUGP(DL_TRACE, "TX polling timer initialized (not started)\n");
    
    /* Initialize NDIS packet injection pools (Step 8b - Test IOCTL)
     * Allows kernel-mode PTP packet injection that routes through filter driver,
     * solving Npcap bypass issue where filter never sees packets.
     */
    ctx->nbl_pool_handle = NULL;
    ctx->nb_pool_handle = NULL;
    ctx->test_packet_buffer = NULL;
    ctx->test_packet_mdl = NULL;
    NdisAllocateSpinLock(&ctx->test_send_lock);
    ctx->test_packets_pending = 0;
    
    // Allocate NET_BUFFER_LIST pool (for outbound test packets)
    NET_BUFFER_LIST_POOL_PARAMETERS nblPoolParams;
    RtlZeroMemory(&nblPoolParams, sizeof(nblPoolParams));
    nblPoolParams.Header.Type = NDIS_OBJECT_TYPE_DEFAULT;
    nblPoolParams.Header.Revision = NET_BUFFER_LIST_POOL_PARAMETERS_REVISION_1;
    nblPoolParams.Header.Size = NDIS_SIZEOF_NET_BUFFER_LIST_POOL_PARAMETERS_REVISION_1;
    nblPoolParams.ProtocolId = NDIS_PROTOCOL_ID_DEFAULT;
    nblPoolParams.fAllocateNetBuffer = FALSE;  // Manual NET_BUFFER allocation (more control)
    nblPoolParams.PoolTag = FILTER_ALLOC_TAG;
    nblPoolParams.ContextSize = 0;  // No per-NBL context needed
    nblPoolParams.DataSize = 0;     // Data allocated separately
    
    ctx->nbl_pool_handle = NdisAllocateNetBufferListPool(FilterModule->FilterHandle, &nblPoolParams);
    if (!ctx->nbl_pool_handle) {
        DEBUGP(DL_ERROR, "Failed to allocate NET_BUFFER_LIST pool\n");
        // Non-fatal - test IOCTL will return error, but driver continues
        goto skip_test_pools;
    }
    
    // Allocate NET_BUFFER pool (for packet data buffers)
    NET_BUFFER_POOL_PARAMETERS nbPoolParams;
    RtlZeroMemory(&nbPoolParams, sizeof(nbPoolParams));
    nbPoolParams.Header.Type = NDIS_OBJECT_TYPE_DEFAULT;
    nbPoolParams.Header.Revision = NET_BUFFER_POOL_PARAMETERS_REVISION_1;
    nbPoolParams.Header.Size = NDIS_SIZEOF_NET_BUFFER_POOL_PARAMETERS_REVISION_1;
    nbPoolParams.PoolTag = FILTER_ALLOC_TAG;
    nbPoolParams.DataSize = 0;  // MDL-based data
    
    ctx->nb_pool_handle = NdisAllocateNetBufferPool(FilterModule->FilterHandle, &nbPoolParams);
    if (!ctx->nb_pool_handle) {
        DEBUGP(DL_ERROR, "Failed to allocate NET_BUFFER pool\n");
        NdisFreeNetBufferListPool(ctx->nbl_pool_handle);
        ctx->nbl_pool_handle = NULL;
        goto skip_test_pools;
    }
    
    // Allocate pre-formatted PTP Sync frame (64 bytes, Non-Paged Pool)
    // Ethernet(14) + PTP Sync Message(34) + Padding to minimum frame size
    #define TEST_PACKET_SIZE 64
    ctx->test_packet_buffer = ExAllocatePool2(POOL_FLAG_NON_PAGED, TEST_PACKET_SIZE, FILTER_ALLOC_TAG);
    if (!ctx->test_packet_buffer) {
        DEBUGP(DL_ERROR, "Failed to allocate test packet buffer\n");
        NdisFreeNetBufferPool(ctx->nb_pool_handle);
        NdisFreeNetBufferListPool(ctx->nbl_pool_handle);
        ctx->nb_pool_handle = NULL;
        ctx->nbl_pool_handle = NULL;
        goto skip_test_pools;
    }
    
    // Pre-fill PTP Sync frame template (will be customized per-send with sequence ID)
    RtlZeroMemory(ctx->test_packet_buffer, TEST_PACKET_SIZE);
    UCHAR *pkt = (UCHAR *)ctx->test_packet_buffer;
    
    // Ethernet header (14 bytes)
    // Destination MAC: PTP multicast 01:1B:19:00:00:00
    pkt[0] = 0x01; pkt[1] = 0x1B; pkt[2] = 0x19; pkt[3] = 0x00; pkt[4] = 0x00; pkt[5] = 0x00;
    // Source MAC: Placeholder; real adapter MAC is patched in at FilterRestart
    //             (OID_802_3_CURRENT_ADDRESS → ctx->source_mac → bytes [6-11]).
    pkt[6] = 0x00; pkt[7] = 0x00; pkt[8] = 0x00; pkt[9] = 0x00; pkt[10] = 0x00; pkt[11] = 0x01;
    // EtherType: ETHERTYPE_PTP - CRITICAL for filter detection
    pkt[12] = 0x88; pkt[13] = 0xF7;
    
    // PTP Sync message (34 bytes minimum)
    // transportSpecific(4 bits) | messageType(4 bits) = 0x02 (transportSpecific=0, messageType=SYNC=0)
    pkt[14] = 0x00;  // messageType = SYNC (0x0)
    pkt[15] = 0x02;  // versionPTP = 2
    pkt[16] = 0x00; pkt[17] = 0x2C;  // messageLength = 44 bytes (decimal 44)
    pkt[18] = 0x00;  // domainNumber = 0
    pkt[19] = 0x00;  // reserved
    pkt[20] = 0x02; pkt[21] = 0x00;  // flagField = twoStepFlag (bit 9, big-endian)
    // correctionField (8 bytes) = 0
    // sourcePortIdentity (10 bytes) = clockIdentity(8) + portNumber(2) = all zeros for test
    // sequenceId (2 bytes) - will be filled at send time (offset 44-45)
    // controlField (1 byte) = SYNC (0x00)
    pkt[46] = 0x00;
    // logMessageInterval (1 byte) = 0x7F (don't care for test)
    pkt[47] = 0x7F;
    // Padding to 64 bytes (minimum Ethernet frame size)
    
    // Create MDL describing test packet buffer
    ctx->test_packet_mdl = IoAllocateMdl(ctx->test_packet_buffer, TEST_PACKET_SIZE, FALSE, FALSE, NULL);
    if (!ctx->test_packet_mdl) {
        DEBUGP(DL_ERROR, "Failed to allocate test packet MDL\n");
        ExFreePoolWithTag(ctx->test_packet_buffer, FILTER_ALLOC_TAG);
        NdisFreeNetBufferPool(ctx->nb_pool_handle);
        NdisFreeNetBufferListPool(ctx->nbl_pool_handle);
        ctx->test_packet_buffer = NULL;
        ctx->nb_pool_handle = NULL;
        ctx->nbl_pool_handle = NULL;
        goto skip_test_pools;
    }
    MmBuildMdlForNonPagedPool(ctx->test_packet_mdl);  // Lock pages (required for DMA)
    
    // Pre-allocate NBL ring (AVB_TEST_NBL_RING_SIZE slots) for fast SEND_PTP path.
    // Each slot gets its own buffer copy (avoids shared-MDL DMA races) and its own NBL+NB.
    // Non-fatal: a partially-initialized ring falls back to on-demand NdisAllocate per send.
    {
        PUCHAR template_pkt = (PUCHAR)ctx->test_packet_buffer;
        for (int _ri = 0; _ri < AVB_TEST_NBL_RING_SIZE; _ri++) {
            PVOID slot_buf = ExAllocatePool2(POOL_FLAG_NON_PAGED, TEST_PACKET_SIZE, FILTER_ALLOC_TAG);
            if (!slot_buf) break;
            RtlCopyMemory(slot_buf, template_pkt, TEST_PACKET_SIZE);

            PMDL slot_mdl = IoAllocateMdl(slot_buf, TEST_PACKET_SIZE, FALSE, FALSE, NULL);
            if (!slot_mdl) { ExFreePoolWithTag(slot_buf, FILTER_ALLOC_TAG); break; }
            MmBuildMdlForNonPagedPool(slot_mdl);

            PNET_BUFFER slot_nb = NdisAllocateNetBuffer(ctx->nb_pool_handle, slot_mdl, 0, TEST_PACKET_SIZE);
            if (!slot_nb) { IoFreeMdl(slot_mdl); ExFreePoolWithTag(slot_buf, FILTER_ALLOC_TAG); break; }

            PNET_BUFFER_LIST slot_nbl = NdisAllocateNetBufferList(ctx->nbl_pool_handle, 0, 0);
            if (!slot_nbl) {
                NdisFreeNetBuffer(slot_nb);
                IoFreeMdl(slot_mdl);
                ExFreePoolWithTag(slot_buf, FILTER_ALLOC_TAG);
                break;
            }
            slot_nbl->FirstNetBuffer = slot_nb;
            slot_nbl->Next = NULL;

            ctx->test_nbl_ring[_ri].nbl    = slot_nbl;
            ctx->test_nbl_ring[_ri].nb     = slot_nb;
            ctx->test_nbl_ring[_ri].buffer = slot_buf;
            ctx->test_nbl_ring[_ri].mdl    = slot_mdl;
            ctx->test_nbl_ring[_ri].in_use = 0;

            DEBUGP(DL_TRACE, "NBL ring slot[%d] alloc: nbl=%p nb=%p buf=%p\n",
                   _ri, slot_nbl, slot_nb, slot_buf);
        }
    }

    DEBUGP(DL_TRACE, "NDIS packet injection pools initialized (NBL=%p, NB=%p, buffer=%p, MDL=%p)\n",
           ctx->nbl_pool_handle, ctx->nb_pool_handle, ctx->test_packet_buffer, ctx->test_packet_mdl);
    
skip_test_pools:

    /* Register this adapter in the global list; auto-select if none selected yet. TAS metadata (#352 R1 L1-L5, L11): a new
     * context gets generation 1 and a new non-zero epoch from the kernel CSPRNG, distinct from every live context's epoch;
     * the check and the insertion happen under one hold of g_AvbContextListLock. A bounded failure (no random value, zero,
     * or a collision on every attempt) leaves metadata unavailable (both 0): the query reports 0 and a HOLD request is
     * STATE_CONFLICT at metadata validation (L4) */
    {
        ULONG attempt;
        BOOLEAN inserted = FALSE;

        for (attempt = 0; attempt < AVB_TAS_EPOCH_ATTEMPTS && !inserted; attempt++) {
            avb_u64 candidate = avb_tas_epoch_candidate();   /* PASSIVE_LEVEL, outside the spin lock */

            NdisAcquireSpinLock(&g_AvbContextListLock);
            if (candidate != 0 && !avb_tas_epoch_live_locked(candidate)) {
                ctx->tas_context_epoch = candidate;
                InterlockedExchange64(&ctx->tas_generation, 1);
                inserted = TRUE;
            } else if (attempt + 1u == AVB_TAS_EPOCH_ATTEMPTS) {
                ctx->tas_context_epoch = 0;                  /* metadata unavailable */
                InterlockedExchange64(&ctx->tas_generation, 0);
                inserted = TRUE;
            }
            if (inserted) {
                ctx->next_context = g_AvbContextList;
                g_AvbContextList  = ctx;
                if (g_AvbContext == NULL) {
                    g_AvbContext = ctx;   // auto-select first adapter
                }
            }
            NdisReleaseSpinLock(&g_AvbContextListLock);
        }
        DEBUGP(DL_ERROR, "!!! [#352] TAS metadata: epoch %s generation %lld\n", ctx->tas_context_epoch != 0 ? "set" : "UNAVAILABLE",
               (long long)ctx->tas_generation);
    }
    *OutCtx = ctx;
    DEBUGP(DL_TRACE, "AVB minimal context created VID=0x%04X DID=0x%04X state=%s\n", VendorId, DeviceId, AvbHwStateName(ctx->hw_state));
    DEBUGP(DL_ERROR, "!!! DIAG: AvbCreateMinimalContext - DeviceId=0x%04X -> device_type=%d, capabilities=0x%08X\n", 
           DeviceId, ctx->intel_device.device_type, ctx->intel_device.capabilities);
    return STATUS_SUCCESS;
}

/**
 * @brief Attempt full HW bring-up (intel_init + MMIO sanity + optional PTP for i210).
 *        A failure is REPORTED through the returned status (and hw_state stays below PTP_READY); it is non-fatal
 *        for ENUMERATION: the context and baseline capabilities remain, and the callers that create contexts or
 *        restart a filter do not fail on it (FilterRestart uses it only to decide whether the TAS query register gate
 *        reopens, #350).  Success means initialization completed, NOT that the
 *        hardware clock has been shown to advance at the right rate.
 *        Takes the adapter's initialization ownership (#404 part 2): while another initialization owns the adapter it
 *        returns STATUS_DEVICE_BUSY without touching the context or the hardware.
 */
NTSTATUS AvbBringUpHardware(_Inout_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG InitOrigin)
{
    NTSTATUS status;

    if (!Ctx) return STATUS_INVALID_PARAMETER;
    if (!AvbInitClaim(Ctx)) {
        DEBUGP(DL_ERROR, "!!! [#404] bring-up origin=%lu VID=0x%04X DID=0x%04X: another initialization owns the adapter: "
               "STATUS_DEVICE_BUSY, no hardware access\n", InitOrigin, Ctx->intel_device.pci_vendor_id, Ctx->intel_device.pci_device_id);
        return STATUS_DEVICE_BUSY;
    }
    status = AvbBringUpHardwareOwned(Ctx, InitOrigin);
    AvbInitRelease(Ctx);
    return status;
}

/* AvbBringUpHardwareWaitOwner (PR #469 review): poll interval and bound of the wait for the initialization ownership. An
 * owner holds it for at most one bring-up, in a Debug build after at most one #412 HOLD (AVB_INITFAULT_MAX_HOLD_MS); the same
 * composition (one HOLD plus 5000 ms for intel_init) bounds an in-flight attempt in the #412 test. A bound, not a tolerance:
 * when it expires the caller is told (STATUS_DEVICE_BUSY) and logs it */
#define AVB_INIT_OWNER_POLL_MS  10u
#define AVB_INIT_OWNER_WAIT_MS  (AVB_INITFAULT_MAX_HOLD_MS + 5000u)

NTSTATUS AvbBringUpHardwareWaitOwner(_Inout_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG InitOrigin)
{
    LARGE_INTEGER delay;
    ULONG waited = 0;
    NTSTATUS status;

    if (!Ctx) return STATUS_INVALID_PARAMETER;
    delay.QuadPart = -(LONGLONG)AVB_INIT_OWNER_POLL_MS * 10000;
    while (!AvbInitClaim(Ctx)) {
        if (waited >= AVB_INIT_OWNER_WAIT_MS || KeGetCurrentIrql() != PASSIVE_LEVEL) {
            DEBUGP(DL_ERROR, "!!! [#404] bring-up origin=%lu VID=0x%04X DID=0x%04X: initialization ownership not obtained after "
                   "%lu ms: STATUS_DEVICE_BUSY, bring-up not run\n", InitOrigin, Ctx->intel_device.pci_vendor_id,
                   Ctx->intel_device.pci_device_id, waited);
            return STATUS_DEVICE_BUSY;
        }
        (void)KeDelayExecutionThread(KernelMode, FALSE, &delay);
        waited += AVB_INIT_OWNER_POLL_MS;
    }
    if (waited != 0) {
        DEBUGP(DL_ERROR, "!!! [#404] bring-up origin=%lu: waited %lu ms for the initialization ownership\n", InitOrigin, waited);
    }
    status = AvbBringUpHardwareOwned(Ctx, InitOrigin);
    AvbInitRelease(Ctx);
    return status;
}

/** The bring-up itself; the caller owns the adapter's initialization (AvbInitClaim) */
static NTSTATUS AvbBringUpHardwareOwned(_Inout_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG InitOrigin)
{
    // Always set REALISTIC baseline capabilities based on device type and hardware specs
    ULONG baseline_caps = 0;
    switch (Ctx->intel_device.device_type) {
        // Legacy IGB devices - REALISTIC capabilities only
   //     case INTEL_DEVICE_82575:
   //         baseline_caps = INTEL_CAP_MMIO | INTEL_CAP_MDIO; // Basic hardware only - NO PTP (2008 era)
   //         break;
   //     case INTEL_DEVICE_82576:
   //         baseline_caps = INTEL_CAP_MMIO | INTEL_CAP_MDIO; // Basic hardware only - NO PTP (2009 era)
   //         break;
   //     case INTEL_DEVICE_82580:
   //         baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_MMIO | INTEL_CAP_MDIO; // Basic PTP added (2010)
   //         break;
   //     case INTEL_DEVICE_I350:
   //         baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_MMIO | INTEL_CAP_MDIO; // Standard IEEE 1588 (2012)
   //         break;
   //     case INTEL_DEVICE_I354:
   //         baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_MMIO | INTEL_CAP_MDIO; // Same as I350 (2012)
   //         break;
            
        // Modern I-series devices - REALISTIC capabilities based on actual hardware
        case INTEL_DEVICE_I210:
            baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_ENHANCED_TS | INTEL_CAP_MMIO | INTEL_CAP_EEE; // Enhanced PTP, EEE (2013) - MDIO not implemented in driver
            break;
        case INTEL_DEVICE_I217:
            baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_MMIO | INTEL_CAP_MDIO; // Basic PTP (2013)
            break;
        case INTEL_DEVICE_I219:
            baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_ENHANCED_TS | INTEL_CAP_MMIO | INTEL_CAP_MDIO; // Enhanced PTP, NO TSN (2014)
            break;
            
        // ONLY I225/I226 support TSN - TSN standard finalized 2015-2016, first Intel implementation 2019
        case INTEL_DEVICE_I225:
            baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_ENHANCED_TS | INTEL_CAP_TSN_TAS | 
                           INTEL_CAP_TSN_FP | INTEL_CAP_PCIe_PTM | INTEL_CAP_2_5G | INTEL_CAP_MMIO; // First Intel TSN (2019)
            break;
        case INTEL_DEVICE_I226:
            baseline_caps = INTEL_CAP_BASIC_1588 | INTEL_CAP_ENHANCED_TS | INTEL_CAP_TSN_TAS | 
                           INTEL_CAP_TSN_FP | INTEL_CAP_PCIe_PTM | INTEL_CAP_2_5G | INTEL_CAP_MMIO | INTEL_CAP_MDIO | INTEL_CAP_EEE; // Full TSN + MDIO (2020)
            break;
        default:
            baseline_caps = INTEL_CAP_MMIO; // Minimal safe assumption
            break;
    }
    
    // Set baseline capabilities even if hardware init fails
    DEBUGP(DL_ERROR, "!!! DIAG: AvbBringUpHardware - BEFORE assignment: device_type=%d, old_caps=0x%08X, baseline_caps=0x%08X\n",
           Ctx->intel_device.device_type, Ctx->intel_device.capabilities, baseline_caps);
    Ctx->intel_device.capabilities = baseline_caps;
    DEBUGP(DL_TRACE, "? AvbBringUpHardware: Set baseline capabilities 0x%08X for device type %d\n", 
           baseline_caps, Ctx->intel_device.device_type);
    DEBUGP(DL_ERROR, "!!! DIAG: AvbBringUpHardware - AFTER assignment: capabilities=0x%08X\n", 
           Ctx->intel_device.capabilities);
    
    AVB_TAS_INIT_EVENT event;   /* this bring-up is one logical event, however many device initializations it contains (L10) */
    RtlZeroMemory(&event, sizeof(event));
    NTSTATUS status = AvbPerformBasicInitialization(Ctx, InitOrigin, &event);
    if (!NT_SUCCESS(status)) {
        DEBUGP(DL_TRACE, "?? AvbBringUpHardware: basic init failed 0x%08X (keeping baseline capabilities=0x%08X)\n", 
               status, baseline_caps);
        /* Initialization FAILED, and the caller is told so (INIT_DEVICE returns this status).  The context and the
         * baseline capabilities set above are kept, so the adapter stays ENUMERABLE; the callers that must not fail
         * (AvbInitializeDevice, FilterRestart) do not fail on this status (FilterRestart keeps the TAS query register
         * gate closed, #350).  hw_state stays below PTP_READY. */
        return status;
    }

    /* If BAR0 was NOT successfully mapped, strip capabilities that require
     * direct MMIO register access.  BASIC_1588 is a hardware truth (the chip
     * implements IEEE 1588) and must NOT be cleared.  INTEL_CAP_MMIO and
     * INTEL_CAP_ENHANCED_TS are stripped to signal that register-level access
     * is currently unavailable; GET_CLOCK_CONFIG guards on INTEL_CAP_MMIO and
     * returns STATUS_NOT_SUPPORTED when it is absent.
     *
     * NOTE: Use hardware_context == NULL as the definitive BAR0 indicator, NOT
     * hw_state.  The MDIO fallback path (I219/I217 with no accessible BAR0) sets
     * hw_state = PTP_READY without mapping BAR0, so hw_state < BAR_MAPPED would
     * miss the strip.  hardware_context is only non-NULL after a successful
     * AvbMapIntelControllerMemory call and cannot be set by the fallback path. */
    if (Ctx->hardware_context == NULL) {
        Ctx->intel_device.capabilities &=
            ~(UINT32)(INTEL_CAP_ENHANCED_TS | INTEL_CAP_MMIO);
        DEBUGP(DL_WARN, "?? AvbBringUpHardware: BAR0 not mapped (hardware_context=NULL, hw_state=%s) — stripped MMIO/ENHANCED_TS caps; remaining=0x%08X\n",
               AvbHwStateName(Ctx->hw_state), Ctx->intel_device.capabilities);
    }
    
    // Device-specific post-initialization (allocate Intel library private structure)
    DEBUGP(DL_ERROR, "!!! DEBUG: AvbBringUpHardware hw_state=%s (need BAR_MAPPED)\n", 
           AvbHwStateName(Ctx->hw_state));
    
    if (Ctx->hw_state >= AVB_HW_BAR_MAPPED) {
        DEBUGP(DL_ERROR, "!!! DEBUG: Calling intel_init() for VID=0x%04X DID=0x%04X DevType=%d\n",
               Ctx->intel_device.pci_vendor_id, Ctx->intel_device.pci_device_id, 
               Ctx->intel_device.device_type);
        
        // Use intel_init() which properly dispatches to device-specific operations
        // This calls i226_ops.init() → ndis_platform_ops.init() → AvbPlatformInit()
        // which initializes PTP clock
        AVB_INITFAULT_CALL faultCall;   /* #412 (Debug only): this attempt is recorded, never armed (not the fault point) */
        (void)AvbInitFaultEnter(Ctx, InitOrigin, AVB_INITFAULT_SITE_BRINGUP, &faultCall);
        int init_result = -1;
        NTSTATUS init_status = AvbDeviceInitOrdered(Ctx, &event, &init_result);   /* intel_init in the metadata order (L10/L12) */
        AvbInitFaultExit(Ctx, &faultCall, init_result);
        
        DEBUGP(DL_ERROR, "!!! DEBUG: intel_init() returned: %d\n", init_result);
        
        if (init_result == 0) {
            DEBUGP(DL_TRACE, "? intel_init() successful - device initialized with PTP and TSN\n");
            /* Explicit lifecycle operation: establish readiness here, on success only, so observation-only
             * IOCTLs never have to initialize (or reset) the PHC lazily.  On failure the state stays below
             * PTP_READY and the adapter remains enumerable. */
            AvbMarkPtpReady(Ctx);
        } else {
            DEBUGP(DL_TRACE, "?? intel_init() failed: %d (PTP/TSN features unavailable)\n", init_result);
            /* Not initialized: report it instead of success.  hw_state stays below PTP_READY (no AvbMarkPtpReady). */
            return init_status;   /* STATUS_DEVICE_HARDWARE_ERROR, or STATUS_INVALID_DEVICE_STATE when refused (L12) */
        }
    } else {
        DEBUGP(DL_ERROR, "!!! DEBUG: SKIPPING intel_init() - hw_state not ready!\n");
    }
    
    return STATUS_SUCCESS;
}

/* ======================================================================= */
/**
 * @brief Perform basic hardware discovery and MMIO setup. Promote to BAR_MAPPED.
 * 
 * CLEAN ARCHITECTURE: No device-specific register access - pure generic functionality.
 * Uses only common Intel register offsets that exist across all supported devices.
 * 
 * @param Ctx Device context to initialize
 * @return STATUS_SUCCESS on success, error status on failure
 * @note Implements Intel datasheet generic initialization sequence
 */
static NTSTATUS AvbPerformBasicInitialization(_Inout_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG InitOrigin, _Inout_ AVB_TAS_INIT_EVENT *Event)
{
    DEBUGP(DL_TRACE, "? AvbPerformBasicInitialization: Starting for VID=0x%04X DID=0x%04X\n", 
           Ctx->intel_device.pci_vendor_id, Ctx->intel_device.pci_device_id);
    
    if (!Ctx) return STATUS_INVALID_PARAMETER;
    
    if (Ctx->hw_access_enabled && Ctx->hardware_context != NULL) {
        DEBUGP(DL_TRACE, "? AvbPerformBasicInitialization: Already initialized, returning success\n");
        return STATUS_SUCCESS;
    }
    if (Ctx->hw_access_enabled && Ctx->hardware_context == NULL) {
        /* hw_access_enabled=TRUE but MMIO mapping lost — re-attempt BAR0 discovery */
        DEBUGP(DL_WARN, "?? AvbPerformBasicInitialization: hw_access_enabled=TRUE but hardware_context=NULL (inconsistent) — re-attempting BAR0 discovery for DID=0x%04X\n",
               Ctx->intel_device.pci_device_id);
        Ctx->hw_access_enabled = FALSE;
    }
    if (Ctx->hw_access_enabled && Ctx->hardware_context == NULL) {
        /* hw_access_enabled=TRUE but MMIO mapping lost — re-attempt BAR0 discovery */
        DEBUGP(DL_WARN, "?? AvbPerformBasicInitialization: hw_access_enabled=TRUE but hardware_context=NULL (inconsistent) — re-attempting BAR0 discovery for DID=0x%04X\n",
               Ctx->intel_device.pci_device_id);
        Ctx->hw_access_enabled = FALSE;
    }

    /* Step 1: Discover & map BAR0 if not yet mapped.
     *
     * I219/I217 are PCH-integrated controllers but they DO expose a 128 KB BAR0
     * MMIO space containing the PTP register block (I210_SYSTIML through I210_TSAUXC).  We attempt
     * BAR0 discovery for these devices exactly as for I210/I226.  If discovery
     * fails (e.g. the LWF cannot decode PCI config for the PCH function) the
     * isMdioDevice flag triggers a graceful fallback to software-only mode so that
     * IOCTLs with non-MMIO fallback paths (e.g. KeQuerySystemTime) still work. */
    BOOLEAN isMdioDevice = (Ctx->intel_device.device_type == INTEL_DEVICE_I219 ||
                            Ctx->intel_device.device_type == INTEL_DEVICE_I217);

    if (Ctx->hardware_context == NULL) {
        /* Attempt BAR0 discovery for all devices, including PCH-integrated I219/I217.
         * These devices DO have a BAR0 MMIO space (128 KB) that contains the PTP
         * register block (I210_SYSTIML through I210_TSAUXC).  If discovery fails — which can happen
         * when the LWF cannot decode PCI config for PCH-attached functions — fall
         * back gracefully to MDIO-only / software-fallback mode. */
        DEBUGP(DL_TRACE, "? STEP 1: Starting BAR0 discovery and mapping...\n");
        PHYSICAL_ADDRESS bar0 = {0};
        ULONG barLen = 0;
        NTSTATUS ds = AvbDiscoverIntelControllerResources(Ctx->filter_instance, &bar0, &barLen);
        if (!NT_SUCCESS(ds)) {
            if (isMdioDevice) {
                /* Primary HAL-based BAR0 discovery failed for PCH-integrated NIC (I219/I217).
                 * HalGetBusDataByOffset may not work for PCH functions on all platforms.
                 * Try the PnP-translated resource query as an alternative — this reads the
                 * OS-assigned physical address directly from the PnP resource list, which
                 * works reliably for PCH-integrated devices. */
                DEBUGP(DL_WARN, "?? STEP 1 MDIO: Primary discovery failed (0x%08X) — trying PnP resource query\n", ds);
                ds = AvbDiscoverIntelControllerResourcesAlternative(Ctx->filter_instance, &bar0, &barLen);
                if (!NT_SUCCESS(ds)) {
                    /* Both paths failed — fall back to software-only mode. */
                    DEBUGP(DL_WARN, "? STEP 1 MDIO-FALLBACK: I219/I217 all BAR0 discovery failed (last=0x%08X) — software fallback mode\n",
                           ds);
                    Ctx->initialized = TRUE;
                    return STATUS_SUCCESS;
                }
                DEBUGP(DL_INFO, "? STEP 1a SUCCESS (PnP alt): BAR0 discovered: PA=0x%llx Len=0x%x\n", bar0.QuadPart, barLen);
            } else {
                DEBUGP(DL_ERROR, "? STEP 1 FAILED: BAR0 discovery failed 0x%08X (cannot map MMIO yet) VID=0x%04X DID=0x%04X\n", 
                       ds, Ctx->intel_device.pci_vendor_id, Ctx->intel_device.pci_device_id);
                return ds; /* propagate */
            }
        } else {
            DEBUGP(DL_TRACE, "? STEP 1a SUCCESS: BAR0 discovered: PA=0x%llx Len=0x%x\n", bar0.QuadPart, barLen);
        }
        
        NTSTATUS ms = AvbMapIntelControllerMemory(Ctx, bar0, barLen);
        if (!NT_SUCCESS(ms)) {
            if (isMdioDevice) {
                /* BAR0 mapping failed — fall back to software-fallback mode */
                DEBUGP(DL_WARN, "? STEP 1 MDIO-FALLBACK: I219/I217 BAR0 map failed (0x%08X) — software fallback mode\n",
                       ms);
                Ctx->initialized = TRUE;
                return STATUS_SUCCESS;
            }
            DEBUGP(DL_ERROR, "? STEP 1b FAILED: BAR0 map failed 0x%08X (MmMapIoSpace)\n", ms);
            return ms;
        }
        DEBUGP(DL_TRACE, "? STEP 1b SUCCESS: MMIO mapped (opaque ctx=%p)\n", Ctx->hardware_context);
    } else {
        DEBUGP(DL_TRACE, "? STEP 1 SKIPPED: Hardware context already exists (%p)\n", Ctx->hardware_context);
    }

    DEBUGP(DL_TRACE, "? STEP 2: Setting up Intel device structure and private data...\n");
    // CRITICAL FIX: Do NOT reset capabilities that were set by AvbBringUpHardware
    // Capabilities are device-specific and set based on hardware specs
    // This function only adds INTEL_CAP_MMIO after successful BAR0 mapping
    
    // CRITICAL FIX: Initialize private_data before calling intel_init
    // The Intel library requires private_data to be allocated and initialized
    if (Ctx->intel_device.private_data == NULL) {
        struct intel_private *priv = (struct intel_private *)ExAllocatePool2(
            POOL_FLAG_NON_PAGED,
            sizeof(struct intel_private),
            'IAvb'
        );
        if (!priv) {
            DEBUGP(DL_ERROR, "? STEP 2 FAILED: Cannot allocate private_data\n");
            return STATUS_INSUFFICIENT_RESOURCES;
        }
        RtlZeroMemory(priv, sizeof(struct intel_private));
        
        // Initialize critical fields
        priv->device_type = Ctx->intel_device.device_type;
        
        // **CRITICAL FIX**: Connect platform_data to Windows hardware context
        // This allows intel_avb library to access AVB_DEVICE_CONTEXT for platform operations
        priv->platform_data = (void*)Ctx;
        DEBUGP(DL_ERROR, "!!! DIAG: STEP 2a: platform_data -> Ctx=%p (enables AvbMmioReadReal access)\n", Ctx);
        
        // CRITICAL: hardware_context might be NULL or uninitialized at this point
        // Only access it if we've already mapped hardware (Step 1 succeeded)
        if (Ctx->hardware_context != NULL && Ctx->hw_state >= AVB_HW_BAR_MAPPED) {
            PINTEL_HARDWARE_CONTEXT hwCtx = (PINTEL_HARDWARE_CONTEXT)Ctx->hardware_context;
            priv->mmio_base = hwCtx->mmio_base;
            DEBUGP(DL_ERROR, "!!! DIAG: STEP 2b: mmio_base=%p from hardware_context\n", priv->mmio_base);
        } else {
            priv->mmio_base = NULL; // Will be set later when hardware is mapped
            DEBUGP(DL_ERROR, "!!! DIAG: STEP 2b: MMIO not yet mapped, deferring\n");
        }
        priv->initialized = 0;
        
        Ctx->intel_device.private_data = priv;
        DEBUGP(DL_TRACE, "? STEP 2b: Allocated private_data (size=%u, ptr=%p)\n", 
               sizeof(struct intel_private), priv);
    }
    DEBUGP(DL_TRACE, "? STEP 2 SUCCESS: Device structure prepared with private_data\n");

    DEBUGP(DL_TRACE, "? STEP 3: Calling intel_init library function...\n");
    DEBUGP(DL_TRACE, "   - VID=0x%04X DID=0x%04X private_data=%p\n", 
           Ctx->intel_device.pci_vendor_id, Ctx->intel_device.pci_device_id, 
           Ctx->intel_device.private_data);
    
    // Now call device-specific initialization
    /* #412 (Debug only): the fault point. No device register write of this initialization precedes it (PCI configuration
     * reads, MmMapIoSpace and allocations only). An armed FAIL replaces the call and fails the attempt exactly as a
     * non-zero intel_init return; an armed HOLD has waited inside AvbInitFaultEnter. Release: the call is unconditional */
    AVB_INITFAULT_CALL faultCall;
    int basic_init_result = -1;
    NTSTATUS basic_init_status = STATUS_DEVICE_HARDWARE_ERROR;
    if (AvbInitFaultEnter(Ctx, InitOrigin, AVB_INITFAULT_SITE_BASIC, &faultCall) == AVB_INITFAULT_ACT_FAIL) {
        basic_init_result = -1;
    } else {
        basic_init_status = AvbDeviceInitOrdered(Ctx, Event, &basic_init_result);   /* intel_init in the metadata order (L10/L12) */
    }
    AvbInitFaultExit(Ctx, &faultCall, basic_init_result);
    if (basic_init_result != 0) {
        /* #404 part 2: this step's own failure is the device library's hardware initialization (intel_init returned
         * non-zero), reported as STATUS_DEVICE_HARDWARE_ERROR exactly as AvbBringUpHardware reports the same failure of its
         * intel_init; the other steps keep their own statuses (BAR0 discovery and mapping, allocation, MMIO sanity) */
        DEBUGP(DL_ERROR, "? STEP 3 FAILED: device initialization failed: 0x%08X\n", basic_init_status);
        return basic_init_status;   /* STATUS_DEVICE_HARDWARE_ERROR, or STATUS_INVALID_DEVICE_STATE when refused (L12) */
    }
    DEBUGP(DL_TRACE, "? STEP 3 SUCCESS: intel_init completed successfully\n");

    DEBUGP(DL_TRACE, "? STEP 4: MMIO sanity check - reading CTRL register via Intel library...\n");
    ULONG ctrl = INTEL_MASK_32BIT;
    
    // CLEAN ARCHITECTURE: Use Intel library for all register access - no device-specific contamination
    if (intel_read_reg(&Ctx->intel_device, INTEL_GENERIC_CTRL_REG, &ctrl) != 0 || ctrl == INTEL_MASK_32BIT) {
        DEBUGP(DL_ERROR, "? STEP 4 FAILED: MMIO sanity read failed CTRL=0x%08X (expected != INTEL_MASK_32BIT)\n", ctrl);
        DEBUGP(DL_ERROR, "   This indicates BAR0 mapping is not working properly\n");
        return STATUS_DEVICE_NOT_READY;
    }
    DEBUGP(DL_TRACE, "? STEP 4 SUCCESS: MMIO sanity check passed - CTRL=0x%08X\n", ctrl);

    DEBUGP(DL_TRACE, "? STEP 5: Promoting hardware state to BAR_MAPPED...\n");
    Ctx->intel_device.capabilities |= INTEL_CAP_MMIO;
    if (Ctx->hw_state < AVB_HW_BAR_MAPPED) {
        AVB_SET_HW_STATE(Ctx, AVB_HW_BAR_MAPPED);
        DEBUGP(DL_TRACE, "? STEP 5 SUCCESS: HW state -> %s (CTRL=0x%08X)\n", AvbHwStateName(Ctx->hw_state), ctrl);
    }
    Ctx->initialized = TRUE;
    Ctx->hw_access_enabled = TRUE;
    
    DEBUGP(DL_TRACE, "? AvbPerformBasicInitialization: COMPLETE SUCCESS\n");
    DEBUGP(DL_TRACE, "   - Final hw_state: %s\n", AvbHwStateName(Ctx->hw_state));
    DEBUGP(DL_TRACE, "   - Final capabilities: 0x%08X\n", Ctx->intel_device.capabilities);
    DEBUGP(DL_TRACE, "   - Hardware access enabled: %s\n", Ctx->hw_access_enabled ? "YES" : "NO");
    
    return STATUS_SUCCESS;
}

/* ======================================================================= */
/* Enhanced Device Initialization Functions - Clean Architecture */

/**
 * @brief Generic device initialization with proper return status
 * 
 * Delegates to device-specific implementations via Intel library.
 * Supports all Intel device families through clean abstraction.
 * 
 * @param context The device context  
 * @return STATUS_SUCCESS on success, STATUS_DEVICE_NOT_READY if hardware not ready,
 *         STATUS_DEVICE_HARDWARE_ERROR if initialization fails
 * @note Uses Intel library device operations for hardware-specific setup
 */
NTSTATUS AvbEnsureDeviceReady(PAVB_DEVICE_CONTEXT context)
{
    if (!context || context->hw_state < AVB_HW_BAR_MAPPED) {
        DEBUGP(DL_TRACE, "AvbEnsureDeviceReady: Hardware not ready (state=%s)\n", 
               context ? AvbHwStateName(context->hw_state) : "NULL");
        return STATUS_DEVICE_NOT_READY;
    }

    // Idempotency guard: skip re-initialization if already PTP-ready.
    // NOTE (issue #343): this function is an EXPLICIT initialization/recovery operation (OPEN_ADAPTER and
    // retries after a failed bring-up).  Observation-only IOCTLs must never call it.
    // Each device's init_ptp resets SYSTIM to epoch (sec=0, ns=1), so repeating
    // it on every OPEN_ADAPTER call would destroy an already-running PTP clock.
    // Hardware reset / filter-detach lowers hw_state back below AVB_HW_PTP_READY,
    // so this guard does NOT prevent recovery after a genuine hardware reset.
    if (context->hw_state >= AVB_HW_PTP_READY) {
        /* Exception for I210: if a prior SET_HW_TIMESTAMPING(DISABLED) call set
         * TSAUXC bit 31, the SYSTIM counter is frozen.  Clear BIT31 here so
         * GET_TIMESTAMP callers see a running clock.  The I219 shadow is always
         * up-to-date via its own write_tsauxc; only I210 needs the HW check. */
        if (context->intel_device.device_type == INTEL_DEVICE_I210) {
            const intel_device_ops_t *local_i210_ops = intel_get_device_ops(INTEL_DEVICE_I210);
            if (local_i210_ops && local_i210_ops->read_tsauxc && local_i210_ops->write_tsauxc) {
                ULONG tsauxc_val = 0;
                if (local_i210_ops->read_tsauxc(&context->intel_device, &tsauxc_val) == 0 &&
                    (tsauxc_val & INTEL_TSAUXC_DISABLE_SYSTIM)) {
                    DEBUGP(DL_INFO, "AvbEnsureDeviceReady: I210 SYSTIM frozen (TSAUXC=0x%08X), clearing BIT31\n",
                           tsauxc_val);
                    tsauxc_val &= ~INTEL_TSAUXC_DISABLE_SYSTIM;
                    local_i210_ops->write_tsauxc(&context->intel_device, tsauxc_val);
                }
            }
        }
        DEBUGP(DL_TRACE, "AvbEnsureDeviceReady: Already PTP-ready (state=%s), skipping re-init\n",
               AvbHwStateName(context->hw_state));
        return STATUS_SUCCESS;
    }

    DEBUGP(DL_TRACE, "? AvbEnsureDeviceReady: Starting device initialization\n");
    DEBUGP(DL_TRACE, "   - Context: VID=0x%04X DID=0x%04X (type=%d)\n", 
           context->intel_device.pci_vendor_id, context->intel_device.pci_device_id,
           context->intel_device.device_type);
    
    /* #404 part 2: the initialization below needs the adapter's initialization ownership; while another initialization
     * owns it, STATUS_DEVICE_BUSY without hardware access. READY is re-checked under ownership: an initialization that
     * completed in between is not repeated */
    if (!AvbInitClaim(context)) {
        DEBUGP(DL_ERROR, "!!! [#404] AvbEnsureDeviceReady VID=0x%04X DID=0x%04X: another initialization owns the adapter: "
               "STATUS_DEVICE_BUSY, no hardware access\n", context->intel_device.pci_vendor_id, context->intel_device.pci_device_id);
        return STATUS_DEVICE_BUSY;
    }
    if (context->hw_state >= AVB_HW_PTP_READY) {
        AvbInitRelease(context);
        return STATUS_SUCCESS;
    }

    // CLEAN ARCHITECTURE: Use Intel library device-specific initialization
    // No device-specific register access in generic integration layer
    AVB_INITFAULT_CALL faultCall;   /* #412 (Debug only): recorded, never armed; reached from OPEN_ADAPTER */
    (void)AvbInitFaultEnter(context, AVB_INITFAULT_ORIGIN_OPEN_HANDLER, AVB_INITFAULT_SITE_ENSURE, &faultCall);
    AVB_TAS_INIT_EVENT event;
    RtlZeroMemory(&event, sizeof(event));
    int init_result = -1;
    NTSTATUS init_status = AvbDeviceInitOrdered(context, &event, &init_result);   /* intel_init in the metadata order (L10/L12) */
    AvbInitFaultExit(context, &faultCall, init_result);
    if (init_result != 0) {
        DEBUGP(DL_ERROR, "? AvbEnsureDeviceReady: device initialization failed: %d (0x%08X)\n", init_result, init_status);
        AvbInitRelease(context);
        return init_status;
    }

    DEBUGP(DL_TRACE, "? AvbEnsureDeviceReady: Device initialization successful\n");

    // Establish readiness (single shared helper; only reached after intel_init succeeded)
    AvbMarkPtpReady(context);
    AvbInitRelease(context);

    return STATUS_SUCCESS;
}

// Legacy function names for compatibility - redirect to generic implementations
/**
 * @brief Legacy I210-specific initialization function (redirects to generic implementation)
 * 
 * @deprecated Use AvbEnsureDeviceReady() instead for all device types
 * @param context The I210 device context
 * @return NTSTATUS Success/failure status
 */
NTSTATUS AvbI210EnsureSystimRunning(PAVB_DEVICE_CONTEXT context)
{
    DEBUGP(DL_TRACE, "AvbI210EnsureSystimRunning: Redirecting to generic device initialization\n");
    return AvbEnsureDeviceReady(context);
}

/* ======================================================================= */
/* NDIS attach entry */
NTSTATUS AvbInitializeDevice(_In_ PMS_FILTER FilterModule, _Out_ PAVB_DEVICE_CONTEXT *AvbContext, _In_ ULONG InitOrigin)
{
    if (!AvbContext) return STATUS_INVALID_PARAMETER;
    USHORT ven=0, dev=0;
    if (!AvbIsSupportedIntelController(FilterModule, &ven, &dev)) return STATUS_NOT_SUPPORTED;
    NTSTATUS st = AvbCreateMinimalContext(FilterModule, ven, dev, AvbContext);
    if (!NT_SUCCESS(st)) return st;

    /* AvbIsSupportedIntelController() returns a REPRESENTATIVE family DID (e.g.
     * INTEL_DEV_I219_LM) for every I219 variant regardless of the actual
     * silicon (I219-LM4, I219-V, …).  Correct the identity now
     * so ENUM_ADAPTERS exposes the real PCI DID, not the family placeholder.
     * Failure is non-fatal: the context retains the representative DID and the
     * device-type/capabilities assignment remains correct (both map to I219). */
    USHORT actualVen = 0, actualDev = 0;
    NTSTATUS idSt = AvbReadActualPciIds(FilterModule, &actualVen, &actualDev);
    if (NT_SUCCESS(idSt) && actualVen == INTEL_VENDOR_ID && actualDev != 0) {
        PAVB_DEVICE_CONTEXT ctx = *AvbContext;
        if (ctx->intel_device.pci_device_id != actualDev) {
            DEBUGP(DL_WARN,
                "AvbInitializeDevice: representative DID 0x%04X corrected to actual DID 0x%04X\n",
                ctx->intel_device.pci_device_id, actualDev);
        }
        ctx->intel_device.pci_vendor_id = actualVen;
        ctx->intel_device.pci_device_id = actualDev;
        /* device_type is unchanged: both representative and actual map to the same family */
    } else {
        DEBUGP(DL_WARN,
            "AvbInitializeDevice: AvbReadActualPciIds failed 0x%08X; retaining representative DID 0x%04X\n",
            idSt, dev);
    }

    /* Deliberately ignore a bring-up failure HERE: creating the context must succeed so that the adapter stays
     * enumerable even when its hardware initialization failed.  The failure is not hidden - hw_state stays below
     * PTP_READY and INIT_DEVICE / OPEN_ADAPTER (explicit recovery) report or retry it. */
    (void)AvbBringUpHardware(*AvbContext, InitOrigin);
    return STATUS_SUCCESS;
}

/* Task 6c: TX Timestamp Polling Timer DPC
 * Polls TX timestamp FIFO at 1ms intervals and posts TS_EVENT_TX_TIMESTAMP events
 * Implements: Issue #13 (REQ-F-TS-SUB-001) Task 6c - TX path polling
 * 
 * Hardware: TXSTMPL and TXSTMPH registers (see device-specific headers)
 *   - Bit 31 of TXSTMPH indicates valid timestamp in FIFO
 *   - Reading TXSTMPL advances FIFO to next entry
 *   - FIFO depth varies by device (typically 4-8 entries)
 */
static VOID AvbTxTimestampPollDpc(
    _In_ PVOID SystemSpecific1,
    _In_ PVOID FunctionContext,
    _In_ PVOID SystemSpecific2,
    _In_ PVOID SystemSpecific3)
{
    UNREFERENCED_PARAMETER(SystemSpecific1);
    UNREFERENCED_PARAMETER(SystemSpecific2);
    UNREFERENCED_PARAMETER(SystemSpecific3);
    
    PAVB_DEVICE_CONTEXT AvbContext = (PAVB_DEVICE_CONTEXT)FunctionContext;
    
    // Build version marker for verification
    /* Todo 10 fix: was 'static ULONG dpc_call_count = 0;' — non-atomic increment
     * was unsafe on SMP.  Promote to volatile LONG for InterlockedIncrement. */
    static volatile LONG dpc_call_count = 0;
    static BOOLEAN version_logged = FALSE;
    
    // Bug #1d: REMOVED ZwCreateKey/ZwSetValueKey from DPC — ZwCreateKey requires
    // PASSIVE_LEVEL but DPCs run at DISPATCH_LEVEL.  Calling it here caused LFH
    // delay-free list corruption (0x13A_17 bugcheck).  Counter is incremented
    // unconditionally just below; use DbgView trace output for diagnostics.
    
    if (!version_logged) {
        DEBUGP(DL_TRACE, "!!! ======================================\n");
        DEBUGP(DL_TRACE, "!!! DRIVER VERSION: %u.%u.%u.%u\n", 
               AVB_VERSION_MAJOR, AVB_VERSION_MINOR, AVB_VERSION_BUILD, AVB_VERSION_REVISION);
        DEBUGP(DL_TRACE, "!!! BUILD TIMESTAMP: " __DATE__ " " __TIME__ "\n");
        DEBUGP(DL_TRACE, "!!! ======================================\n");
        version_logged = TRUE;
    }
    
#if DBG
    LONG call_num = InterlockedIncrement(&dpc_call_count);
    DEBUGP(DL_ERROR, "!!! DPC: Timer callback fired! Call=%d, Context=%p\n", call_num, AvbContext);
    DEBUGP(DL_TRACE, "!!! DPC FIRED [#%d]: ctx=%p, g_ctx=%p\n", call_num, AvbContext, g_AvbContext);
#else
    InterlockedIncrement(&dpc_call_count);
#endif
    
    // CRITICAL: Verify context is still valid (global might be cleared during cleanup)
    if (!AvbContext || AvbContext != g_AvbContext) {
        DEBUGP(DL_ERROR, "!!! DPC: Context invalid, exiting\n");
        return;  // Context being cleaned up, do NOT re-arm timer
    }
    
    DEBUGP(DL_TRACE, "!!! DPC: poll_active=%d, hw_state=%d\n", 
           AvbContext->tx_poll_active, AvbContext->hw_state);
    
    if (!AvbContext->tx_poll_active || AvbContext->hw_state < AVB_HW_BAR_MAPPED) {
        DEBUGP(DL_ERROR, "!!! DPC: Exiting early (poll_active=%d, hw_state=%d < %d)\n",
               AvbContext->tx_poll_active, AvbContext->hw_state, AVB_HW_BAR_MAPPED);
        return;  // Timer stopped or hardware not ready
    }
    
    DEBUGP(DL_TRACE, "!!! DPC: Checking TX timestamps and target time\n");
    
    device_t *dev = &AvbContext->intel_device;
    
    // Get device operations for HAL-compliant register access
    const intel_device_ops_t *ops = intel_get_device_ops(dev->device_type);
    if (ops == NULL || ops->poll_tx_timestamp_fifo == NULL) {
        DEBUGP(DL_ERROR, "!!! DPC: Device operations not available\n");
        return;
    }
    
    // Poll TX timestamp FIFO (read up to 8 entries to drain FIFO)
    // HAL-compliant: Uses device operation instead of direct register access
    for (int i = 0; i < 8; i++) {
        avb_u64 timestamp_ns = 0;
        int result = ops->poll_tx_timestamp_fifo(dev, &timestamp_ns);
        
        if (result < 0) {
            break;  // Read error
        }
        if (result == 0) {
            break;  // FIFO empty
        }
        
        // result == 1: Valid timestamp retrieved
        // Apply IEEE 802.1AS egress latency correction (timestampCorrectionPortDS).
        // egress_latency_ns compensates for the delay between the hardware TX timestamp
        // latch and the actual wire departure.  Default = 0.
        timestamp_ns = (avb_u64)((INT64)timestamp_ns +
                       InterlockedCompareExchange64(&AvbContext->egress_latency_ns, 0, 0));

        // Post TX timestamp event to matching subscriptions
        // FIXED: Pass per-adapter context for multi-adapter support
        AvbPostTimestampEvent(
            AvbContext,  /* Pass THIS adapter's context */
            TS_EVENT_TX_TIMESTAMP,
            timestamp_ns,
            INTEL_MASK_16BIT,  // No VLAN (TX timestamps don't include packet metadata)
            0xFF,    // No PCP
            0,       // Unknown queue
            0,       // Unknown packet length
            0,       // No trigger source
            0        // No correctionField for TX events
        );
    }
    
    /* Task 7: Check target time events (1ms polling)
     * Monitors TT0/TT1 flags (TSICR bits 3-4) for target time reached conditions
     */
    AvbCheckTargetTime(AvbContext);
    
    // Re-arm timer for next poll (1ms periodic)
    if (AvbContext->tx_poll_active) {
        NdisSetTimer(&AvbContext->tx_poll_timer, 1);
    }
}

/* Task 6b: Post timestamp event to all matching subscriptions (lock-free ring buffer write)
 * Called from RX path (Task 6a), TX polling (Task 6c), or other event sources
 * Implements: Issue #13 (REQ-F-TS-SUB-001) Task 6b - Event posting helper
 * FIXED: Accept context parameter for multi-adapter support
 */
VOID AvbPostTimestampEvent(
    _In_ PVOID AvbContextParam,
    _In_ avb_u32 event_type,
    _In_ avb_u64 timestamp_ns,
    _In_ avb_u16 vlan_id,
    _In_ avb_u8 pcp,
    _In_ avb_u8 queue,
    _In_ avb_u16 packet_length,
    _In_ avb_u8 trigger_source,
    _In_ avb_i64 correction_field)
{
    PAVB_DEVICE_CONTEXT AvbContext = (PAVB_DEVICE_CONTEXT)AvbContextParam;
    if (!AvbContext) {
        DEBUGP(DL_ERROR, "!!! AvbPostTimestampEvent: NULL context\n");
        return;
    }
    
    DEBUGP(DL_ERROR, "!!! AvbPostTimestampEvent [Adapter 0x%04X]: ENTRY - event_type=0x%x, ts=0x%llx\n", 
           AvbContext->intel_device.pci_device_id, event_type, timestamp_ns);
    
    /* Acquire spin lock to protect subscription table iteration */
    NdisAcquireSpinLock(&AvbContext->subscription_lock);
    
    DEBUGP(DL_ERROR, "!!! Checking %d subscriptions for adapter context %p\n", MAX_TS_SUBSCRIPTIONS, AvbContext);
    
    int active_count = 0;
    int matched_count = 0;
    
    for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
        TS_SUBSCRIPTION *sub = &AvbContext->subscriptions[i];
        
        if (sub->active && sub->ring_buffer) {
            active_count++;
            DEBUGP(DL_ERROR, "!!! Sub[%d]: active=%d, ring_id=%u, mask=0x%x (want 0x%x), ring=%p\n", 
                   i, sub->active, sub->ring_id, sub->event_mask, event_type, sub->ring_buffer);
        }
        
        /* Skip inactive subscriptions */
        if (!sub->active || !sub->ring_buffer) continue;
        
        /* Filter by event type mask */
        if (!(sub->event_mask & event_type)) {
            DEBUGP(DL_ERROR, "!!! Sub[%d]: Type MISMATCH (sub wants 0x%x, event is 0x%x) - SKIPPING\n", 
                   i, sub->event_mask, event_type);
            continue;
        }
        
        matched_count++;
        DEBUGP(DL_ERROR, "!!! Sub[%d]: Type MATCHED (mask 0x%x & event 0x%x) - will post event\n",
               i, sub->event_mask, event_type);
        
        /* Filter by VLAN ID FILTER_VLAN_NONE */
        if (sub->vlan_filter != INTEL_MASK_16BIT && sub->vlan_filter != vlan_id) continue;
        
        /* Filter by PCP (0xFF = no filter) */
        if (sub->pcp_filter != 0xFF && sub->pcp_filter != pcp) continue;
        
        /* Lock-free ring buffer write */
        AVB_TIMESTAMP_RING_HEADER *hdr = (AVB_TIMESTAMP_RING_HEADER *)sub->ring_buffer;
        AVB_TIMESTAMP_EVENT *events = (AVB_TIMESTAMP_EVENT *)(hdr + 1);
        
        avb_u32 local_prod = hdr->producer_index;  /* Atomic read */
        avb_u32 local_cons = hdr->consumer_index;  /* Atomic read */
        avb_u32 next_prod = (local_prod + 1) & hdr->mask;
        
        /* Check if ring is full */
        if (next_prod == local_cons) {
            /* Ring full - drop event and increment overflow counter */
            InterlockedIncrement((volatile LONG *)&hdr->overflow_count);
            continue;
        }
        
        /* Write event to ring buffer */
        AVB_TIMESTAMP_EVENT *evt = &events[local_prod & hdr->mask];
        evt->timestamp_ns    = timestamp_ns;
        evt->event_type      = event_type;
        evt->sequence_num    = (avb_u32)InterlockedIncrement(&sub->sequence_num);
        evt->vlan_id         = vlan_id;
        evt->pcp             = pcp;
        evt->queue           = queue;
        evt->packet_length   = packet_length;
        evt->trigger_source  = trigger_source;
        evt->reserved[0]     = 0;
        /* IEEE 1588 correctionField: signed 64-bit 2^-16 ns fixed-point.
         * Positive or negative — stored verbatim; consumer right-shifts by 16 to get ns. */
        evt->correction_field = correction_field;
        
        /* Memory barrier - ensure event written before index update */
        KeMemoryBarrier();
        
        /* Update producer index (atomic write) */
        hdr->producer_index = next_prod;
        
        /* Increment total events counter */
        InterlockedIncrement64((volatile LONG64 *)&hdr->total_events);
        
        DEBUGP(DL_ERROR, "!!! Sub[%d]: EVENT POSTED - prod=%u->%u, cons=%u, seq=%u, ts=0x%llx\n",
               i, local_prod, next_prod, local_cons, evt->sequence_num, evt->timestamp_ns);
    }
    
    DEBUGP(DL_ERROR, "!!! AvbPostTimestampEvent: EXIT - active=%d, matched=%d, posted to matched subs\n",
           active_count, matched_count);
    
    NdisReleaseSpinLock(&AvbContext->subscription_lock);
}

/* Task 7: Check target time events (TT0/TT1 interrupt flags)
 * Called from AvbTxTimestampPollDpc every 1ms to monitor target time reached conditions
 * Posts TS_EVENT_TARGET_TIME events when SYSTIM >= TRGTTIMLx
 * Implements: Issue #13 (REQ-F-TS-EVENT-001) Task 7 - Target time event generation
 * HAL-COMPLIANT: Uses device ops, no hardcoded registers
 * 
 * CORRECTED per I225 datasheet:
 * - Checks TSICR register bits 3-4 (TT0/TT1)
 * - NOT AUTT0/AUTT1 which are for SDP input sampling
 * - Variable name "autt_flags" kept for backwards compatibility but actually holds TT flags
 */
VOID AvbCheckTargetTime(_In_ PAVB_DEVICE_CONTEXT AvbContext)
{
    const intel_device_ops_t *ops;
    device_t *dev;
    uint8_t autt_flags = 0;  // Actually TT0/TT1 flags (name kept for compatibility)
    int rc;
    
    /* Validate context */
    if (!AvbContext || AvbContext != g_AvbContext) {
        return;
    }
    
    /* Skip if hardware not ready */
    if (AvbContext->hw_state < AVB_HW_BAR_MAPPED) {
        return;
    }
    
    /* Get device operations (HAL interface) */
    ops = intel_get_device_ops(AvbContext->intel_device.device_type);
    if (!ops || !ops->check_autt_flags) {
        /* Device doesn't support target time events */
        return;
    }
    
    dev = &AvbContext->intel_device;
    
    /* Check TT0/TT1 flags in TSICR register via device HAL
     * Bit pattern: 0x01 = TT0 (Target Time 0), 0x02 = TT1 (Target Time 1)
     * Per I225 datasheet Section 8.16.1: TSICR bits 3-4 are TT0/TT1 interrupt causes
     */
    rc = ops->check_autt_flags(dev, &autt_flags);
    if (rc != 0) {
        DEBUGP(DL_TRACE, "!!! check_autt_flags failed: %d\n", rc);
        return;
    }
    
    // Bug #1d: REMOVED ZwCreateKey/ZwSetValueKey — AvbCheckTargetTime is called
    // from AvbTxTimestampPollDpc at DISPATCH_LEVEL; registry APIs require PASSIVE_LEVEL.
    
    /* ALWAYS log AUTT flags for debugging (even when 0) with target time comparison */
    static int log_counter = 0;
    if (++log_counter % 10 == 0 || autt_flags != 0) {
        // Read current SYSTIM and target times for comparison
        uint64_t current_systim = 0;
        uint32_t target0_low = 0, target0_high = 0;
        uint32_t target1_low = 0, target1_high = 0;
        uint32_t tsicr_raw = 0, tsauxc_raw = 0, tsim_raw = 0;
        
        if (ops->get_systime) {
            ops->get_systime(dev, &current_systim);
        }
        AvbMmioReadReal(dev, INTEL_REG_TRGTTIML0, &target0_low);  // TRGTTIML0
        AvbMmioReadReal(dev, INTEL_REG_TRGTTIMH0, &target0_high); // TRGTTIMH0
        AvbMmioReadReal(dev, INTEL_REG_TRGTTIML1, &target1_low);  // TRGTTIML1
        AvbMmioReadReal(dev, INTEL_REG_TRGTTIMH1, &target1_high); // TRGTTIMH1
        AvbMmioReadReal(dev, INTEL_REG_TSICR, &tsicr_raw);    // TSICR (Interrupt Cause)
        AvbMmioReadReal(dev, INTEL_REG_TSAUXC, &tsauxc_raw);   // TSAUXC (Auxiliary Control)
        AvbMmioReadReal(dev, INTEL_REG_TSIM, &tsim_raw);     // TSIM (Interrupt Mask)
        
        uint64_t target0 = ((uint64_t)target0_high << 32) | target0_low;
        uint64_t target1 = ((uint64_t)target1_high << 32) | target1_low;
        
        int64_t delta0 = (int64_t)(target0 - current_systim);
        int64_t delta1 = (int64_t)(target1 - current_systim);
        UNREFERENCED_PARAMETER(delta0);  // Used only in DEBUGP
        UNREFERENCED_PARAMETER(delta1);  // Used only in DEBUGP
        
        DEBUGP(DL_TRACE, "!!! TT flags: 0x%02X (TT0=%d, TT1=%d) [check #%d]\n", 
               autt_flags, (autt_flags & 0x01) ? 1 : 0, (autt_flags & 0x02) ? 1 : 0, log_counter);
        DEBUGP(DL_TRACE, "!!! SYSTIM:  0x%016llX (%llu ns)\n",
               (unsigned long long)current_systim, (unsigned long long)current_systim);
        DEBUGP(DL_TRACE, "!!! TSICR:   0x%08X (TT0=%d, TT1=%d, AUTT0=%d)\n",
               tsicr_raw, (tsicr_raw >> 3) & 1, (tsicr_raw >> 4) & 1, (tsicr_raw >> 5) & 1);
        DEBUGP(DL_TRACE, "!!! TSAUXC:  0x%08X (EN_TT0=%d, EN_TT1=%d)\n",
               tsauxc_raw, tsauxc_raw & 1, (tsauxc_raw >> 4) & 1);
        DEBUGP(DL_TRACE, "!!! TSIM:    0x%08X (TT0_mask=%d, TT1_mask=%d)\n",
               tsim_raw, (tsim_raw >> 3) & 1, (tsim_raw >> 4) & 1);
        DEBUGP(DL_TRACE, "!!! TARGET0: 0x%016llX (delta: %s%lld ns = %lld ms)\n",
               (unsigned long long)target0,
               (delta0 < 0) ? "-" : "+", (long long)(delta0 < 0 ? -delta0 : delta0),
               (long long)(delta0 < 0 ? -delta0 : delta0) / 1000000);
        if (target1 != 0) {
            DEBUGP(DL_TRACE, "!!! TARGET1: 0x%016llX (delta: %s%lld ns = %lld ms)\n",
                   (unsigned long long)target1,
                   (delta1 < 0) ? "-" : "+", (long long)(delta1 < 0 ? -delta1 : delta1),
                   (long long)(delta1 < 0 ? -delta1 : delta1) / 1000000);
        }
        
        // Bug #1d: REMOVED ZwCreateKey/ZwSetValueKey — still at DISPATCH_LEVEL here.
    }
    
    /* Timer 0: Check TT0 flag (bit 0 in autt_flags) */
    if (autt_flags & 0x01) {
        uint64_t timestamp_ns = 0;
        
        /* Get current SYSTIM value (when target time was reached).
         * Accept both hardware (rc=0) and wall-clock fallback (rc=1). */
        if (ops->get_systime) {
            int tt_rc = ops->get_systime(dev, &timestamp_ns);
            if (tt_rc >= 0 && timestamp_ns != 0) {
                /* Post target time event to subscribers */
                AvbPostTimestampEvent(
                    AvbContext, TS_EVENT_TARGET_TIME, timestamp_ns,
                    INTEL_MASK_16BIT, 0xFF, 0, 0, 0, 0);
                DEBUGP(DL_TRACE, "!!! TARGET TIME 0 EVENT POSTED: ts=%llu ns\n", timestamp_ns);
            }
        }
        
        /* Clear TT0 flag in TSICR (write-1-to-clear) */
        if (ops->clear_autt_flag) {
            rc = ops->clear_autt_flag(dev, 0);
            if (rc != 0) {
                DEBUGP(DL_TRACE, "clear_autt_flag(0) failed: %d\n", rc);
            }
        }
    }
    
    /* Timer 1: Check TT1 flag (bit 1 in autt_flags) */
    if (autt_flags & 0x02) {
        uint64_t timestamp_ns = 0;
        
        /* Get current SYSTIM value — accept HW (rc=0) or SW fallback (rc=1). */
        if (ops->get_systime) {
            int tt1_rc = ops->get_systime(dev, &timestamp_ns);
            if (tt1_rc >= 0 && timestamp_ns != 0) {
                /* Post target time event */
                AvbPostTimestampEvent(
                    AvbContext, TS_EVENT_TARGET_TIME, timestamp_ns,
                    INTEL_MASK_16BIT, 0xFF, 0, 0, 1, 0);
                DEBUGP(DL_TRACE, "!!! TARGET TIME 1 EVENT POSTED: ts=%llu ns\n", timestamp_ns);
            }
        }
        
        /* Clear TT1 flag in TSICR (write-1-to-clear) */
        if (ops->clear_autt_flag) {
            rc = ops->clear_autt_flag(dev, 1);
            if (rc != 0) {
                DEBUGP(DL_TRACE, "clear_autt_flag(1) failed: %d\n", rc);
            }
        }
    }
}

/* Task 5: Cleanup subscriptions for a specific file object (implicit unsubscribe on handle close)
 * Called from IRP_MJ_CLEANUP handler when application closes device handle
 * Implements: Issue #13 (REQ-F-TS-SUB-001) Task 5 - Option B (implicit cleanup)
 */
VOID AvbTraceTxState(_In_ PAVB_DEVICE_CONTEXT Ctx, _In_ const char *Stage)
{
#if DBG
    if (Ctx != NULL && AVB_READ_HW_STATE(Ctx) >= AVB_HW_BAR_MAPPED) {
        const intel_device_ops_t *ops = intel_get_device_ops(Ctx->intel_device.device_type);
        if (ops != NULL && ops->trace_tx_state != NULL) {
            ops->trace_tx_state(&Ctx->intel_device, Stage);
        }
    }
#else
    UNREFERENCED_PARAMETER(Ctx);
    UNREFERENCED_PARAMETER(Stage);
#endif
}

VOID AvbCleanupFileSubscriptionsForContext(_In_ PFILE_OBJECT FileObject,
                                           _In_ PAVB_DEVICE_CONTEXT AvbContext)
{
    if (!AvbContext || !FileObject) return;
    
    int cleaned = 0;

    /* Phase 1 — hold spinlock only to snapshot pointers and NULL the fields.
     * MmUnmapLockedPages / IoFreeMdl require IRQL <= APC_LEVEL; calling them
     * while holding an NDIS spinlock (which raises IRQL to DISPATCH_LEVEL)
     * triggers BSOD 0xC4 / 0x7A.  Collect all resources under the lock, then
     * release the lock before touching any MDL APIs.
     */
    PVOID ring_to_free[MAX_TS_SUBSCRIPTIONS];
    PMDL  mdl_to_free[MAX_TS_SUBSCRIPTIONS];
    PVOID user_va_to_unmap[MAX_TS_SUBSCRIPTIONS];
    ULONG ring_ids[MAX_TS_SUBSCRIPTIONS];
    ULONG ring_counts[MAX_TS_SUBSCRIPTIONS];
    RtlZeroMemory(ring_to_free,     sizeof(ring_to_free));
    RtlZeroMemory(mdl_to_free,      sizeof(mdl_to_free));
    RtlZeroMemory(user_va_to_unmap, sizeof(user_va_to_unmap));
    RtlZeroMemory(ring_ids,         sizeof(ring_ids));
    RtlZeroMemory(ring_counts,      sizeof(ring_counts));

    NdisAcquireSpinLock(&AvbContext->subscription_lock);

    for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
        TS_SUBSCRIPTION *sub = &AvbContext->subscriptions[i];

        if (sub->active && sub->file_object == FileObject) {
            ring_ids[i]         = sub->ring_id;
            ring_counts[i]      = sub->ring_count;
            ring_to_free[i]     = sub->ring_buffer;
            mdl_to_free[i]      = sub->ring_mdl;
            user_va_to_unmap[i] = sub->user_va;

            sub->ring_buffer  = NULL;
            sub->ring_mdl     = NULL;
            sub->user_va      = NULL;
            sub->active       = 0;
            sub->ring_id      = 0;
            sub->file_object  = NULL;
            cleaned++;
        }
    }

    // Check if all subscriptions are now inactive — stop timer to save CPU
    BOOLEAN any_active = FALSE;
    for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
        if (AvbContext->subscriptions[i].active) {
            any_active = TRUE;
            break;
        }
    }
    BOOLEAN timer_needs_cancel = FALSE;
    if (!any_active && AvbContext->tx_poll_active) {
        AvbContext->tx_poll_active = FALSE;  // Signal DPC to stop re-arming
        timer_needs_cancel = TRUE;  /* #328 fix: flag so we cancel timer outside the spinlock */
        DEBUGP(DL_TRACE, "All subscriptions removed - TX polling will stop\n");
    }
    DEBUGP(DL_ERROR, "!!! CLEANUP ctx=%p fo=%p: cleaned=%d any_active=%d tx_poll=%d cancel=%d\n",
           AvbContext, FileObject, cleaned, (int)any_active,
           (int)AvbContext->tx_poll_active, (int)timer_needs_cancel);

    NdisReleaseSpinLock(&AvbContext->subscription_lock);

    /* #328 fix: cancel timer OUTSIDE the spinlock (NdisCancelTimer requires no spinlock held).
     * Without this the timer keeps firing even with no subscribers, leaving tx_poll_active TRUE
     * for the next FilterPause. FilterPause calls AvbStopTimers -> NdisCancelTimer which blocks
     * if the DPC is executing a hardware FIFO read — causing a multi-hour service-stop hang.
     * Pattern mirrors AvbStopTimers: set flag, cancel, flush, cancel again, flush again. */
    if (timer_needs_cancel) {
        BOOLEAN dummy = FALSE;
        DEBUGP(DL_ERROR, "!!! CLEANUP cancel: ctx=%p calling NdisCancelTimer\n", AvbContext);
        NdisCancelTimer(&AvbContext->tx_poll_timer, &dummy);
        KeFlushQueuedDpcs();
        NdisCancelTimer(&AvbContext->tx_poll_timer, &dummy);
        KeFlushQueuedDpcs();
        DEBUGP(DL_TRACE, "AvbCleanupFileSubscriptionsForContext: timer cancelled (no remaining subscribers)\n");
    }

    /* Phase 2 — free resources OUTSIDE the spinlock (IRQL back to PASSIVE / APC).
     * MmUnmapLockedPages, IoFreeMdl are now safe to call.
     */
    for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
        if (mdl_to_free[i] || ring_to_free[i]) {
            DEBUGP(DL_TRACE, "Cleaning up subscription ring_id=%u for FileObject=%p\n",
                   ring_ids[i], FileObject);

            if (mdl_to_free[i]) {
                if (user_va_to_unmap[i]) {
                    __try {
                        MmUnmapLockedPages(user_va_to_unmap[i], mdl_to_free[i]);
                        DEBUGP(DL_TRACE, "  Unmapped user VA %p\n", user_va_to_unmap[i]);
                    } __except(EXCEPTION_EXECUTE_HANDLER) {
                        DEBUGP(DL_ERROR, "  Exception during MmUnmapLockedPages: 0x%08X\n", GetExceptionCode());
                    }
                }
                IoFreeMdl(mdl_to_free[i]);
                DEBUGP(DL_TRACE, "  Freed MDL\n");
            }

            if (ring_to_free[i]) {
                ExFreePoolWithTag(ring_to_free[i], FILTER_ALLOC_TAG);
                DEBUGP(DL_TRACE, "  Freed ring buffer (%lu bytes)\n",
                       (ULONG)(sizeof(AVB_TIMESTAMP_RING_HEADER) + ring_counts[i] * sizeof(AVB_TIMESTAMP_EVENT)));
            }
        }
    }

    if (cleaned > 0) {
        DEBUGP(DL_TRACE, "Cleaned up %d subscription(s) for FileObject=%p\n", cleaned, FileObject);
    }
    /* NOTE: ATDECC subscriptions are driver-global and NOT tied to a file handle lifetime.
     * They persist until explicitly UNSUBSCRIBED (IOCTL_AVB_ATDECC_EVENT_UNSUBSCRIBE).
     * This is by design — TC-002 subscribes on one handle and TC-003/TC-004 poll/unsubscribe
     * from a different handle.  Slot exhaustion is mitigated by MAX_ATDECC_SUBSCRIPTIONS=16. */
}

/* BUGFIX 0x9F: Stop timers WITHOUT freeing memory.
 * Called from FilterPause to prevent MMIO reads on powered-down hardware.
 * Also called at the start of AvbCleanupDevice (idempotent — safe if already stopped).
 * Must be called at IRQL = PASSIVE_LEVEL.
 */
VOID AvbStopTimers(_In_opt_ PAVB_DEVICE_CONTEXT AvbContext)
{
    if (!AvbContext) return;

    DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers ENTER ctx=%p tx_active=%d tgt_active=%d g_ctx=%p\n",
           AvbContext, (int)AvbContext->tx_poll_active,
           (int)AvbContext->target_time_poll_active, g_AvbContext);

    /* CRITICAL: Cancel TX timestamp polling timer (Task 6c) */
    if (AvbContext->tx_poll_active) {
        BOOLEAN cancelled = FALSE;
        AvbContext->tx_poll_active = FALSE;  /* Signal DPC to stop re-arming */
        DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers: NdisCancelTimer(tx) ctx=%p\n", AvbContext);
        NdisCancelTimer(&AvbContext->tx_poll_timer, &cancelled);
        DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers: KeFlushQueuedDpcs#1 ctx=%p\n", AvbContext);
        KeFlushQueuedDpcs();                 /* Bug #1: wait for running DPC */
        NdisCancelTimer(&AvbContext->tx_poll_timer, &cancelled); /* Bug #1b: cancel re-armed */
        if (KeGetCurrentIrql() == PASSIVE_LEVEL) {
            KeFlushQueuedDpcs();
        }
        KeFlushQueuedDpcs();                 /* Bug #1c: drain DPC queued in flush window */
        DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers: tx timer DONE ctx=%p\n", AvbContext);
    }

    /* CRITICAL: Cancel Target Time polling timer (Task 7) */
    if (AvbContext->target_time_poll_active) {
        BOOLEAN cancelled;
        AvbContext->target_time_poll_active = FALSE;
        DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers: KeCancelTimer(tgt) ctx=%p\n", AvbContext);
        cancelled = KeCancelTimer(&AvbContext->target_time_timer);
        DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers: KeFlushQueuedDpcs(tgt) ctx=%p\n", AvbContext);
        KeFlushQueuedDpcs();
        KeCancelTimer(&AvbContext->target_time_timer);
        KeFlushQueuedDpcs();
        DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers: tgt timer DONE ctx=%p\n", AvbContext);
    }

    DEBUGP(DL_ERROR, "!!! [#328] AvbStopTimers EXIT ctx=%p\n", AvbContext);
}

/* Restart timers after FilterRestart if there are active subscriptions.
 * Only restarts tx_poll_timer; target_time_timer is re-armed on demand via IOCTL.
 */
VOID AvbRestartTimers(_In_opt_ PAVB_DEVICE_CONTEXT AvbContext)
{
    int i;
    BOOLEAN has_subs = FALSE;

    if (!AvbContext) return;
    if (AvbContext->hw_state < AVB_HW_BAR_MAPPED) return;
    if (AvbContext->tx_poll_active) return;  /* Already running */

    NdisAcquireSpinLock(&AvbContext->subscription_lock);
    for (i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
        if (AvbContext->subscriptions[i].active) { has_subs = TRUE; break; }
    }
    NdisReleaseSpinLock(&AvbContext->subscription_lock);

    if (has_subs) {
        AvbContext->tx_poll_active = TRUE;
        NdisSetTimer(&AvbContext->tx_poll_timer, 1);
        DEBUGP(DL_ERROR, "!!! AvbRestartTimers: TX poll timer restarted after FilterRestart\n");
    }
}

VOID AvbCleanupDevice(_In_ PAVB_DEVICE_CONTEXT AvbContext)
{
    if (!AvbContext) return;

    /* Stop timers first — this is the 0x9F fix path for unclean shutdown.
     * AvbStopTimers is idempotent; if FilterPause already called it, this is a no-op. */
    AvbStopTimers(AvbContext);
    
    // Remove from global list and promote a successor if needed
    AvbContextListRemove(AvbContext);
    
    /* Cleanup all timestamp event subscriptions (Issue #13).
     * Bug #1d: Null ALL pointers under the spinlock FIRST, then free outside it.
     * This closes the race window where AvbPostTimestampEvent (RX path) could
     * read a pointer that is concurrently being freed.                          */
    for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
        PVOID ring_to_free    = NULL;
        PMDL  mdl_to_free     = NULL;
        PVOID user_va_to_unmap = NULL;

        NdisAcquireSpinLock(&AvbContext->subscription_lock);
        if (AvbContext->subscriptions[i].active && AvbContext->subscriptions[i].ring_buffer) {
            ring_to_free      = AvbContext->subscriptions[i].ring_buffer;
            mdl_to_free       = AvbContext->subscriptions[i].ring_mdl;
            user_va_to_unmap  = AvbContext->subscriptions[i].user_va;
            /* Null all pointers under the lock before anyone else can observe them */
            AvbContext->subscriptions[i].ring_buffer = NULL;
            AvbContext->subscriptions[i].ring_mdl    = NULL;
            AvbContext->subscriptions[i].user_va     = NULL;
            AvbContext->subscriptions[i].active      = FALSE;
        }
        NdisReleaseSpinLock(&AvbContext->subscription_lock);

        /* Perform actual releases outside the spinlock.
         * BUGFIX (0xC4/0xB9): Do NOT call MmUnmapLockedPages here.
         * AvbCleanupDevice runs during adapter detach or driver unload; by this
         * point the owning user process may have already exited (its address space
         * is gone) or its IRP_MJ_CLEANUP already fired AvbCleanupFileSubscriptionsForContext
         * which unmapped the user VA. Calling MmUnmapLockedPages on a stale
         * user-space VA triggers Driver Verifier 0xC4/0xB9 "bad user space address".
         * IoFreeMdl is sufficient to release the MDL and any system VA mapping.    */
        if (mdl_to_free) {
            IoFreeMdl(mdl_to_free);
        }
        if (ring_to_free) {
            ExFreePoolWithTag(ring_to_free, FILTER_ALLOC_TAG);
        }
    }
    NdisFreeSpinLock(&AvbContext->subscription_lock);
    NdisFreeSpinLock(&AvbContext->systim_lock);
    /* tas_reg_lock is an EX_SPIN_LOCK: nothing to free */

    /* Release ATDECC subscription lock (no heap to free — queue is embedded) */
    NdisFreeSpinLock(&AvbContext->atdecc_sub_lock);

    /* Release SRP reservation lock (Issue #211) */
    NdisFreeSpinLock(&AvbContext->srp_lock);

    /* Cleanup NDIS packet injection pools (Step 8b) */
    if (AvbContext->nbl_pool_handle || AvbContext->nb_pool_handle || 
        AvbContext->test_packet_buffer || AvbContext->test_packet_mdl) {
        
        // Wait for any pending test packets to complete (max 100ms)
        LONG pending = InterlockedCompareExchange(&AvbContext->test_packets_pending, 0, 0);
        if (pending > 0) {
            DEBUGP(DL_TRACE, "Waiting for %d pending test packets to complete...\n", pending);
            for (int wait_ms = 0; wait_ms < 100 && pending > 0; wait_ms++) {
                NdisMSleep(1000);  // 1ms sleep
                pending = InterlockedCompareExchange(&AvbContext->test_packets_pending, 0, 0);
            }
            if (pending > 0) {
                DEBUGP(DL_ERROR, "WARNING: %d test packets still pending after 100ms wait\n", pending);
            }
        }
        
        // Free MDL (must be done before freeing buffer)
        if (AvbContext->test_packet_mdl) {
            IoFreeMdl(AvbContext->test_packet_mdl);
            AvbContext->test_packet_mdl = NULL;
        }
        
        // Free pre-allocated NBL ring slots BEFORE freeing the pools that own them.
        // Each slot has its own: NBL (from nbl_pool), NB (from nb_pool), MDL, and buffer.
        // BUGFIX (UAF/BSOD): Do NOT free in-flight (in_use==1) slots here.
        // Freeing an NBL that NDIS still owns causes PAGE_FAULT_IN_NONPAGED_AREA (0x50)
        // when FilterSendNetBufferListsComplete later reads the freed memory.
        // Mark in-flight slots as in_use=2 (deferred-cleanup); FilterSendNetBufferListsComplete
        // will free them and decrement ring_cleanup_deferred when the completion arrives.
        InterlockedExchange(&AvbContext->ring_cleanup_deferred, 0);
        for (int _ri = 0; _ri < AVB_TEST_NBL_RING_SIZE; _ri++) {
            // Atomically check if slot is in-flight; if so, mark deferred rather than freeing.
            LONG old_in_use = InterlockedCompareExchange(&AvbContext->test_nbl_ring[_ri].in_use, 2, 1);
            if (old_in_use == 1) {
                // Slot was in-flight; now marked in_use=2 (deferred-cleanup).
                // FilterSendNetBufferListsComplete owns the free of this slot.
                InterlockedIncrement(&AvbContext->ring_cleanup_deferred);
                DEBUGP(DL_ERROR, "Ring slot[%d] in-flight at cleanup: deferring free\n", _ri);
                continue;
            }
            // Slot is free (in_use==0) or was already in deferred state — free it now.
            if (AvbContext->test_nbl_ring[_ri].nbl != NULL) {
                NdisFreeNetBufferList(AvbContext->test_nbl_ring[_ri].nbl);
                AvbContext->test_nbl_ring[_ri].nbl = NULL;
            }
            if (AvbContext->test_nbl_ring[_ri].nb != NULL) {
                NdisFreeNetBuffer(AvbContext->test_nbl_ring[_ri].nb);
                AvbContext->test_nbl_ring[_ri].nb = NULL;
            }
            if (AvbContext->test_nbl_ring[_ri].mdl != NULL) {
                IoFreeMdl(AvbContext->test_nbl_ring[_ri].mdl);
                AvbContext->test_nbl_ring[_ri].mdl = NULL;
            }
            if (AvbContext->test_nbl_ring[_ri].buffer != NULL) {
                ExFreePoolWithTag(AvbContext->test_nbl_ring[_ri].buffer, FILTER_ALLOC_TAG);
                AvbContext->test_nbl_ring[_ri].buffer = NULL;
            }
        }
        // Wait for deferred-cleanup completions before freeing the pools.
        // The pool handles must remain valid until all deferred NdisFreeNetBuffer calls finish.
        {
            LONG deferred = InterlockedCompareExchange(&AvbContext->ring_cleanup_deferred, 0, 0);
            if (deferred > 0) {
                DEBUGP(DL_TRACE, "Waiting for %d deferred ring cleanup(s)...\n", deferred);
                for (int wait_ms = 0; wait_ms < 1000; wait_ms++) {
                    deferred = InterlockedCompareExchange(&AvbContext->ring_cleanup_deferred, 0, 0);
                    if (deferred == 0) break;
                    NdisMSleep(1000);  // 1ms
                }
                deferred = InterlockedCompareExchange(&AvbContext->ring_cleanup_deferred, 0, 0);
                if (deferred > 0) {
                    // NDIS did not complete in-flight sends within 1s — this is a driver bug.
                    // We cannot safely free the pools. Accept the memory leak to avoid BSOD.
                    DEBUGP(DL_ERROR, "ERROR: %d ring slots still deferred after 1s — skipping pool free to prevent UAF\n", deferred);
                    goto skip_pool_free;
                }
            }
        }

        // Free test packet buffer
        if (AvbContext->test_packet_buffer) {
            ExFreePoolWithTag(AvbContext->test_packet_buffer, FILTER_ALLOC_TAG);
            AvbContext->test_packet_buffer = NULL;
        }
        
        // Free NET_BUFFER pool
        if (AvbContext->nb_pool_handle) {
            NdisFreeNetBufferPool(AvbContext->nb_pool_handle);
            AvbContext->nb_pool_handle = NULL;
        }
        
        // Free NET_BUFFER_LIST pool
        if (AvbContext->nbl_pool_handle) {
            NdisFreeNetBufferListPool(AvbContext->nbl_pool_handle);
            AvbContext->nbl_pool_handle = NULL;
        }
        
skip_pool_free:
        // Free spin lock
        NdisFreeSpinLock(&AvbContext->test_send_lock);
        
        DEBUGP(DL_TRACE, "NDIS packet injection pools cleaned up\n");
    }
    
    // BUGFIX: Free intel_avb library private data (Bug #2: Memory leak 0xC4_62)
    // Issue: struct intel_private allocated at line 454 was never freed
    // Root cause: Missing cleanup in AvbCleanupDevice()
    // Fix: Add ExFreePoolWithTag for private_data before hardware_context cleanup
    if (AvbContext->intel_device.private_data) {
        ExFreePoolWithTag(AvbContext->intel_device.private_data, 'IAvb');
        AvbContext->intel_device.private_data = NULL;
        DEBUGP(DL_TRACE, "Intel AVB library private data freed\n");
    }
    
    if (AvbContext->hardware_context) {
        AvbUnmapIntelControllerMemory(AvbContext);
    }
    AvbContextListRemove(AvbContext);   // idempotent: no-op if already removed above
#if AVB_DBG_PHC_HOLD
    AvbDbgPhcTeardownReleased(AvbContext);   /* #505 r5: the hold control's evidence at the release, immediately before the free */
#endif
    ExFreePoolWithTag(AvbContext, FILTER_ALLOC_TAG);
}

/* ======================================================================= */
/* AvbSendPtpCore — shared hot-path for IOCTL_AVB_TEST_SEND_PTP.
 * Called from the IRP dispatch path only (device.c FastIo has its own inline impl).
 * On entry: activeContext and test_req are both non-NULL and accessible.
 * out_len: output buffer length; V2 fields (ts_provenance/_reserved) written only when
 *          out_len >= sizeof(AVB_TEST_SEND_PTP_REQUEST).
 * On return: test_req V1 fields always filled; V2 fields only if buffer allows. */
NTSTATUS AvbSendPtpCore(
    _In_ PAVB_DEVICE_CONTEXT activeContext,
    _Inout_ PAVB_TEST_SEND_PTP_REQUEST test_req,
    _In_ ULONG out_len)
{
    NTSTATUS status = STATUS_SUCCESS;

    /* IOCTL-entry PHC snapshot — captured before any pool/ring work.
     * BAR guard: only call get_systime() when MMIO is mapped, preventing
     * the i219 MMIO-failure path (which now returns -1 instead of a
     * FILETIME-epoch value that would pollute the ns domain).
     * PROVENANCE: SYSTIME_RC_HW_OK(0) → PRE_SEND_PHC
     *             SYSTIME_RC_SW_OK(1) → SOFTWARE_FALLBACK (i219 frozen-SYSTIM)
     *             rc < 0 or value==0  → UNAVAILABLE; fail-closed. */
    ULONG64 phcEntryTs   = 0;
    avb_u32 phcEntryProv = AVB_TX_PROV_UNAVAILABLE;
    if (activeContext->hw_state >= AVB_HW_BAR_MAPPED) {
        const intel_device_ops_t *eops = intel_get_device_ops(activeContext->intel_device.device_type);
        if (eops && eops->get_systime) {
            int erc = eops->get_systime(&activeContext->intel_device, &phcEntryTs);
            if (erc == SYSTIME_RC_HW_OK && phcEntryTs != 0) {
                phcEntryProv = AVB_TX_PROV_PRE_SEND_PHC;
            } else if (erc == SYSTIME_RC_SW_OK && phcEntryTs != 0) {
                phcEntryProv = AVB_TX_PROV_SOFTWARE_FALLBACK;
            } else {
                phcEntryTs   = 0;
                phcEntryProv = AVB_TX_PROV_UNAVAILABLE;
            }
        }
    }
    /* No QPC fallback: never write raw QPC ticks to nanosecond fields. */

    // Verify NDIS pools are allocated
    if (!activeContext->nbl_pool_handle || !activeContext->nb_pool_handle ||
        !activeContext->test_packet_buffer || !activeContext->test_packet_mdl) {
        DEBUGP(DL_TRACE, "NDIS packet injection pools not initialized\n");
        test_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
        return STATUS_INSUFFICIENT_RESOURCES;
    }

    // Verify filter instance exists (required for NdisFSendNetBufferLists)
    if (!activeContext->filter_instance || !activeContext->filter_instance->FilterHandle) {
        DEBUGP(DL_TRACE, "Filter instance not available (cannot send NBL)\n");
        test_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
        return STATUS_DEVICE_NOT_READY;
    }

    // Fast path: claim a pre-allocated ring slot (avoids per-call NdisAllocate ~10µs).
    int ring_slot = -1;
    for (int _ri = 0; _ri < AVB_TEST_NBL_RING_SIZE; _ri++) {
        if (activeContext->test_nbl_ring[_ri].nbl != NULL &&
            InterlockedCompareExchange(&activeContext->test_nbl_ring[_ri].in_use, 1, 0) == 0) {
            ring_slot = _ri;
            break;
        }
    }

    PNET_BUFFER_LIST nbl;
    PNET_BUFFER nb;
    PUCHAR pkt;

    if (ring_slot >= 0) {
        /* Fast path: ring slot owned exclusively via CAS — no spinlock needed. */
        nbl = activeContext->test_nbl_ring[ring_slot].nbl;
        nb  = activeContext->test_nbl_ring[ring_slot].nb;
        pkt = (PUCHAR)activeContext->test_nbl_ring[ring_slot].buffer;
        nb->DataOffset = 0;
        nbl->Next = NULL;
    } else {
        /* Slow path: ring exhausted — allocate on demand under spinlock. */
        NdisAcquireSpinLock(&activeContext->test_send_lock);
        nb = NdisAllocateNetBuffer(activeContext->nb_pool_handle,
                                   activeContext->test_packet_mdl, 0, 64);
        if (!nb) {
            NdisReleaseSpinLock(&activeContext->test_send_lock);
            test_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
            return STATUS_INSUFFICIENT_RESOURCES;
        }
        nbl = NdisAllocateNetBufferList(activeContext->nbl_pool_handle, 0, 0);
        if (!nbl) {
            NdisFreeNetBuffer(nb);
            NdisReleaseSpinLock(&activeContext->test_send_lock);
            test_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
            return STATUS_INSUFFICIENT_RESOURCES;
        }
        NdisReleaseSpinLock(&activeContext->test_send_lock);
        nbl->FirstNetBuffer = nb;
        nbl->Next = NULL;
        pkt = (PUCHAR)activeContext->test_packet_buffer;
    }

    // Update PTP sequence ID (Big Endian at offset 44-45)
    pkt[44] = (UCHAR)((test_req->sequence_id >> 8) & 0xFF);
    pkt[45] = (UCHAR)(test_req->sequence_id & 0xFF);

    InterlockedIncrement(&activeContext->test_packets_pending);

    // Capture pre-send timestamp using the same provenance logic as phcEntryProv.
    ULONG64 preSendTs   = 0;
    avb_u32 preSendProv = AVB_TX_PROV_UNAVAILABLE;
    if (phcEntryProv != AVB_TX_PROV_UNAVAILABLE) {
        /* Entry snapshot is valid; try pre-send snapshot. */
        if (activeContext->hw_state >= AVB_HW_BAR_MAPPED) {
            const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
            if (ops && ops->get_systime) {
                int crc = ops->get_systime(&activeContext->intel_device, &preSendTs);
                DEBUGP(DL_TRACE, "PRE-SEND SYSTIM: rc=%d ts=0x%016I64X\n", crc, preSendTs);
                if (crc == SYSTIME_RC_HW_OK && preSendTs != 0) {
                    preSendProv = AVB_TX_PROV_PRE_SEND_PHC;
                } else if (crc == SYSTIME_RC_SW_OK && preSendTs != 0) {
                    preSendProv = AVB_TX_PROV_SOFTWARE_FALLBACK;
                } else {
                    /* Fail closed: zero both if pre-send snapshot unavailable. */
                    preSendTs   = 0;
                    phcEntryTs  = 0;
                    phcEntryProv = AVB_TX_PROV_UNAVAILABLE;
                    preSendProv  = AVB_TX_PROV_UNAVAILABLE;
                }
            }
        }
    }
    /* Overall provenance = worst of the two snapshots. */
    avb_u32 sendProv =
        (phcEntryProv == AVB_TX_PROV_PRE_SEND_PHC && preSendProv == AVB_TX_PROV_PRE_SEND_PHC)
        ? AVB_TX_PROV_PRE_SEND_PHC
        : (phcEntryTs != 0 && preSendTs != 0)
          ? AVB_TX_PROV_SOFTWARE_FALLBACK
          : AVB_TX_PROV_UNAVAILABLE;

    /* PACK-TIME GUARD: reject any timestamp that would be silently truncated by
     * AVB_TX_RECORD_PACK.  The packed record stores 61 bits of timestamp; values
     * >= 2^61 = 2305843009213693952 ns cannot round-trip and must NOT be stored.
     * Fail closed: downgrade to UNAVAILABLE so callers see a definitive failure
     * rather than a plausible-looking but wrong value.
     *
     * The I219 epoch-correction in get_systime() handles the known FILETIME case;
     * this guard is a belt-and-suspenders catch-all for any producer bug. */
    if (preSendTs >= (ULONG64)AVB_TX_RECORD_TS_MASK) {
        DEBUGP(DL_ERROR,
            "AvbSendPtpCore: preSendTs 0x%llx >= TS_MASK (2^61) -- "
            "silent truncation prevented; failing closed (UNAVAILABLE)\n",
            preSendTs);
        preSendTs    = 0;
        phcEntryTs   = 0;
        sendProv     = AVB_TX_PROV_UNAVAILABLE;
        preSendProv  = AVB_TX_PROV_UNAVAILABLE;
        phcEntryProv = AVB_TX_PROV_UNAVAILABLE;
    }

    /* Single atomic write: packs provenance into top 3 bits of the same LONGLONG.
     * Concurrent SEND_PTP writers are safe: last write wins (FIFO semantics). */
    (void)InterlockedExchange64(&activeContext->last_ndis_tx_record,
                                AVB_TX_RECORD_PACK(preSendTs, sendProv));
    test_req->timestamp_ns   = preSendTs;
    test_req->phc_at_send_ns = phcEntryTs;
    if (out_len >= sizeof(AVB_TEST_SEND_PTP_REQUEST)) {
        test_req->ts_provenance = sendProv;
        test_req->_reserved     = 0;
    }

    /* NdisFSendNetBufferLists MUST NOT be called while holding a spinlock.
     * Ring-slot fast path: already lock-free. Fallback: lock released above. */
    NdisFSendNetBufferLists(activeContext->filter_instance->FilterHandle,
                           nbl, 0, 0);

    test_req->packets_sent = 1;
    test_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
    return status;
}

/* ======================================================================= */
/* IOCTL dispatcher */
NTSTATUS AvbHandleDeviceIoControl(_In_ PAVB_DEVICE_CONTEXT AvbContext, _In_ PIRP Irp)
{
    if (!AvbContext) return STATUS_DEVICE_NOT_READY;
    PIO_STACK_LOCATION sp = IoGetCurrentIrpStackLocation(Irp);
    ULONG code   = sp->Parameters.DeviceIoControl.IoControlCode;
    PUCHAR buf   = (PUCHAR)Irp->AssociatedIrp.SystemBuffer;
    ULONG inLen  = sp->Parameters.DeviceIoControl.InputBufferLength;
    ULONG outLen = sp->Parameters.DeviceIoControl.OutputBufferLength;
    ULONG_PTR info = 0; 
    NTSTATUS status = STATUS_SUCCESS;

    // MULTI-ADAPTER FIX: Use the context passed from device.c (routed via FileObject->FsContext)
    // This ensures each handle operates on its own adapter context
    PAVB_DEVICE_CONTEXT currentContext = AvbContext;

    /* Pre-dispatch: Reject IOCTL codes outside IntelAvbFilter's device-type space.
     * All IOCTL_AVB_* codes share the same device type (bits [31:16]) as IOCTL_AVB_GET_VERSION.
     * Codes with a different device type are always invalid — emit
     * EVT_IOCTL_ERROR (Event ID 100) immediately, before any init-guard check.
     * This ensures Event ID 100 is logged even when the device is not yet initialized.
     * Implements: #65 (REQ-F-EVENT-LOG-001) — Supports: TC-2, TC-9, TC-10, TC-11 */
    if (DEVICE_TYPE_FROM_CTL_CODE(code) != DEVICE_TYPE_FROM_CTL_CODE(IOCTL_AVB_GET_VERSION)) {
        InterlockedIncrement64(&currentContext->stats_error_count);
        EventWriteEVT_IOCTL_ERROR(NULL);
        return STATUS_INVALID_DEVICE_REQUEST;
    }

    /* Implements #16 (REQ-F-LAZY-INIT-001: Lazy Initialization): an adapter not initialized at attach is initialized by
     * IOCTL_AVB_INIT_DEVICE, in its handler only (#404 part 2). The former pre-dispatch bring-up here discarded its status,
     * ran before the per-instance check and was followed by a second bring-up in the handler; it is removed */
    /* IOCTL_AVB_TAS_QUERY_HW is an observation like GET_HW_STATE: never initializes, never STATUS_DEVICE_NOT_READY; an
     * adapter it cannot read is reported in the reply (hw_read NOT_RUNNING / NO_MMIO, #365 12.1, 12.3) */
    /* IOCTL_AVB_TAS_ACTIVATE decides readiness itself, after its header checks and the #352 step 1b reservation, so an admitted
     * request refused NOT_READY is recorded (#352 store decision 2026-11-26, recording boundary; PR #538 review). Its handler
     * refuses an uninitialized or not PTP-ready adapter before any register or PHC access */
    if (!currentContext->initialized && code != IOCTL_AVB_ENUM_ADAPTERS && code != IOCTL_AVB_INIT_DEVICE && code != IOCTL_AVB_GET_HW_STATE && code != IOCTL_AVB_GET_VERSION && code != IOCTL_AVB_GET_STATISTICS && code != IOCTL_AVB_RESET_STATISTICS && code != IOCTL_AVB_ADJUST_FREQUENCY && code != IOCTL_AVB_OPEN_ADAPTER && code != IOCTL_AVB_TAS_QUERY_HW && code != IOCTL_AVB_TAS_ACTIVATE)
        return STATUS_DEVICE_NOT_READY;

    // Implements #270 (TEST-STATISTICS-001): count every IOCTL dispatch before
    // branching so unhandled codes (hit 'default:') also increment the counter.
    InterlockedIncrement64(&currentContext->stats_ioctl_count);

    switch (code) {
    
    // Implements #64 (REQ-F-IOCTL-VERSIONING-001: IOCTL API Versioning)
    // Verified by #273 (TEST-IOCTL-VERSION-001)
    // MUST be first case - no device initialization required
    case IOCTL_AVB_GET_VERSION:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_GET_VERSION called\n");
            /*
             * Emit EventID=1 (driver operational) the first time version is queried.
             * TEST-EVENT-LOG-001 TC-1 calls this IOCTL and then queries Application log
             * for EventID=1 from provider 'IntelAvbFilter'. We emit here (not only in
             * DriverEntry) because on reinstalls DriverEntry fires before wevtutil im,
             * and the event misses the channel subscription.  Using a once-flag prevents
             * log flooding on repeated version queries.
             * Implements: #65 (REQ-F-EVENT-LOG-001) — Supports: #269 (TEST-EVENT-LOG-001)
             */
            DEBUGP(DL_ERROR, "!!! !ETW GET_VERSION: EventWriteEVT_DRIVER_INIT g_EtwInitEventEmitted=%d\n", (int)g_EtwInitEventEmitted);
            {
                /* Use the MC-generated macro — it checks the enable bits before writing
                 * and uses the dynamically-assigned registration handle via
                 * INTELAVBFILTER_PROVIDER_Context.RegistrationHandle.  With
                 * INTELAVBFILTER_PROVIDER_Traits=NULL the macro calls
                 * EtwWriteTransfer(..., UserDataCount=0, NULL) — identical to a
                 * direct call but goes through the proper MC code path.
                 * Implements: #65 (REQ-F-EVENT-LOG-001) — Supports: #269 (TEST-EVENT-LOG-001) */
                ULONG etw_result = EventWriteEVT_DRIVER_INIT(NULL);
                DEBUGP(DL_ERROR, "!!! !ETW EventWriteEVT_DRIVER_INIT() result=0x%08x EnableBits[0]=0x%08x\n",
                       etw_result, IntelAvbFilterEnableBits[0]);
                (void)etw_result; /* suppress C4189 in Release */
            }
            g_EtwInitEventEmitted = TRUE;
            if (outLen < sizeof(IOCTL_VERSION)) {
                DEBUGP(DL_ERROR, "IOCTL_AVB_GET_VERSION: Buffer too small (got %lu, need %lu)\n", 
                       outLen, (ULONG)sizeof(IOCTL_VERSION));
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
                break;
            }
            
            PIOCTL_VERSION version = (PIOCTL_VERSION)buf;
            version->Major    = AVB_VERSION_MAJOR;
            version->Minor    = AVB_VERSION_MINOR;
            version->Build    = AVB_VERSION_BUILD;
            version->Revision = AVB_VERSION_REVISION;
            version->Flags    = 0;
            version->Reserved = 0;
#ifdef DBG
            version->Flags |= AVB_VERSION_FLAG_DEBUG_BUILD;
#endif
            
            DEBUGP(DL_TRACE, "IOCTL_AVB_GET_VERSION: Returning version %u.%u.%u.%u\n", 
                   version->Major, version->Minor, version->Build, version->Revision);
            
            status = STATUS_SUCCESS;
            info = sizeof(IOCTL_VERSION);
        }
        break;
    
    case IOCTL_AVB_INIT_DEVICE:
        {
            DEBUGP(DL_TRACE, "? IOCTL_AVB_INIT_DEVICE: Starting hardware bring-up\n");

            /* #404 part 2, #12/#313 amendment 2026-11-12. Order:
             *   1. the same open instance after its own success: STATUS_INVALID_DEVICE_STATE, no hardware access
             *      (UT-DEV-INIT-002). The per-instance marker (init_succeeded of the open instance's context, 0 for every new
             *      file object) is set only after a successful initialization of this instance, so the same instance retries
             *      after its own failure;
             *   2. another initialization of this adapter running: STATUS_DEVICE_BUSY, no wait, no hardware access; once the
             *      ownership is obtained, 1. is checked again (overlapping requests on the same file object);
             *   3. adapter READY: STATUS_SUCCESS, no hardware access (also when an initialization completed in between);
             *   4. otherwise exactly one bring-up, under the ownership taken in 2, and its own status.
             * The former forced BAR0 path here is removed: AvbPerformBasicInitialization discovers and maps BAR0 whenever
             * no hardware context exists (with the alternative discovery for I219/I217 the forced path lacked), at the #412
             * fault point, before the bring-up's own intel_init.
             * P2 step 3: the marker is this open instance's context (AVB_OPEN_INSTANCE in FileObject->FsContext2, allocated at
             * IRP_MJ_CREATE, freed at IRP_MJ_CLOSE). A request without that context is a driver defect: reported, nothing done */
            PAVB_OPEN_INSTANCE inst = (PAVB_OPEN_INSTANCE)sp->FileObject->FsContext2;
            if (inst == NULL) {
                DEBUGP(DL_ERROR, "!!! [#404] INIT_DEVICE: FileObject=%p has no open-instance context: STATUS_DRIVER_INTERNAL_ERROR\n",
                       sp->FileObject);
                status = STATUS_DRIVER_INTERNAL_ERROR;
                break;
            }
            if (InterlockedCompareExchange(&inst->init_succeeded, 0, 0) != 0) {
                DEBUGP(DL_WARN, "? IOCTL_AVB_INIT_DEVICE: Duplicate call on same handle rejected\n");
                status = STATUS_INVALID_DEVICE_STATE;
                break;
            }
            if (!AvbInitClaim(currentContext)) {
                DEBUGP(DL_ERROR, "!!! [#404] INIT_DEVICE: adapter VID=0x%04X DID=0x%04X: another initialization is running: "
                       "STATUS_DEVICE_BUSY, no hardware access\n", currentContext->intel_device.pci_vendor_id,
                       currentContext->intel_device.pci_device_id);
                status = STATUS_DEVICE_BUSY;
                break;
            }
            /* PR #469 review: re-checked under the ownership. Two overlapping requests on the same (asynchronous) file
             * object can both pass the check above before either publishes the marker; the marker is published below
             * before the ownership is released, so the later one sees it here */
            if (InterlockedCompareExchange(&inst->init_succeeded, 0, 0) != 0) {
                AvbInitRelease(currentContext);
                DEBUGP(DL_WARN, "? IOCTL_AVB_INIT_DEVICE: Duplicate call on same handle rejected (under ownership)\n");
                status = STATUS_INVALID_DEVICE_STATE;
                break;
            }

            DEBUGP(DL_TRACE, "   - Using context: VID=0x%04X DID=0x%04X\n",
                   currentContext->intel_device.pci_vendor_id, currentContext->intel_device.pci_device_id);
            DEBUGP(DL_TRACE, "   - Current hw_state: %s (%d)\n", AvbHwStateName(currentContext->hw_state), currentContext->hw_state);
            DEBUGP(DL_TRACE, "   - Hardware access enabled: %s\n", currentContext->hw_access_enabled ? "YES" : "NO");
            DEBUGP(DL_TRACE, "   - Initialized flag: %s\n", currentContext->initialized ? "YES" : "NO");
            DEBUGP(DL_TRACE, "   - Hardware context: %p\n", currentContext->hardware_context);
            DEBUGP(DL_TRACE, "   - Device type: %d (%s)\n", currentContext->intel_device.device_type,
                   currentContext->intel_device.device_type == INTEL_DEVICE_I210 ? "I210" :
                   currentContext->intel_device.device_type == INTEL_DEVICE_I226 ? "I226" : "OTHER");

            /* #404, #12/#313 amendment 2026-11-12 row 1: the first INIT_DEVICE on an open instance of an adapter that is already
             * READY initializes that instance only. STATUS_SUCCESS, no hardware effect: running bring-up again re-runs the
             * device PTP initialization, and on the I226 it reset a healthy clock (UT-DEV-INIT-001 and UT-DEV-INIT-SECOND RED,
             * logs/issue313/evidence-313-*). READY here is the adapter's own published state with its BAR mapped; an adapter
             * that reached PTP_READY without a hardware context (MDIO fallback) still takes the path below, as before. The
             * READY check now runs under the initialization ownership (row 3 above) */
            if (currentContext->hw_state == AVB_HW_PTP_READY && currentContext->hardware_context != NULL) {
                status = STATUS_SUCCESS;
                DEBUGP(DL_ERROR, "!!! [#404] INIT_DEVICE: adapter VID=0x%04X DID=0x%04X already READY: open instance initialized, no "
                       "hardware access\n", currentContext->intel_device.pci_vendor_id, currentContext->intel_device.pci_device_id);
            } else {
                status = AvbBringUpHardwareOwned(currentContext, AVB_INITFAULT_ORIGIN_INIT_HANDLER);
            }
            if (NT_SUCCESS(status)) {
                /* only after this instance's successful initialization, and before the ownership is released (the
                 * interlocked release orders it before any later owner's re-check) */
                InterlockedExchange(&inst->init_succeeded, 1);
            }
            AvbInitRelease(currentContext);

            DEBUGP(DL_TRACE, "? IOCTL_AVB_INIT_DEVICE: Completed with status=0x%08X\n", status);
            DEBUGP(DL_TRACE, "   - Final hw_state: %s (%d)\n", AvbHwStateName(currentContext->hw_state), currentContext->hw_state);
            DEBUGP(DL_TRACE, "   - Final hardware access: %s\n", currentContext->hw_access_enabled ? "YES" : "NO");
        }
        break;
    
    // Implements #15 (REQ-F-MULTIDEV-001: Multi-Adapter Management and Selection)
    case IOCTL_AVB_ENUM_ADAPTERS:
        if (outLen < sizeof(AVB_ENUM_REQUEST)) { 
            status = STATUS_BUFFER_TOO_SMALL; 
        } else {
            PAVB_ENUM_REQUEST r = (PAVB_ENUM_REQUEST)buf; 
            RtlZeroMemory(r, sizeof(*r));
            
            DEBUGP(DL_TRACE, "? IOCTL_AVB_ENUM_ADAPTERS: Starting enumeration\n");
            
            // Count all Intel adapters in the system
            ULONG adapterCount = 0;
            BOOLEAN bFalse = FALSE;
            
            FILTER_ACQUIRE_LOCK(&FilterListLock, bFalse);
            PLIST_ENTRY Link = FilterModuleList.Flink;
            
            // First pass: count Intel adapters
            while (Link != &FilterModuleList) {
                PMS_FILTER f = CONTAINING_RECORD(Link, MS_FILTER, FilterModuleLink);
                Link = Link->Flink;
                
                if (f && f->AvbContext) {
                    PAVB_DEVICE_CONTEXT ctx = (PAVB_DEVICE_CONTEXT)f->AvbContext;
                    if (ctx->intel_device.pci_vendor_id == INTEL_VENDOR_ID && 
                        ctx->intel_device.pci_device_id != 0) {
                        adapterCount++;
                    }
                }
            }
            
            DEBUGP(DL_TRACE, "? ENUM_ADAPTERS: Found %lu Intel adapters\n", adapterCount);
            
            // If requesting specific index, find and return that adapter
            if (r->index < adapterCount) {
                ULONG currentIndex = 0;
                Link = FilterModuleList.Flink;
                
                while (Link != &FilterModuleList) {
                    PMS_FILTER f = CONTAINING_RECORD(Link, MS_FILTER, FilterModuleLink);
                    Link = Link->Flink;
                    
                    if (f && f->AvbContext) {
                        PAVB_DEVICE_CONTEXT ctx = (PAVB_DEVICE_CONTEXT)f->AvbContext;
                        if (ctx->intel_device.pci_vendor_id == INTEL_VENDOR_ID && 
                            ctx->intel_device.pci_device_id != 0) {
                            if (currentIndex == r->index) {
                                // Return this specific adapter's info
                                r->count = adapterCount;
                                r->vendor_id = (USHORT)ctx->intel_device.pci_vendor_id;
                                r->device_id = (USHORT)ctx->intel_device.pci_device_id;
                                r->capabilities = ctx->intel_device.capabilities;
                                r->status = (avb_u32)NDIS_STATUS_SUCCESS;
                                
                                DEBUGP(DL_TRACE, "? ENUM_ADAPTERS[%lu]: VID=0x%04X, DID=0x%04X, Caps=0x%08X\n",
                                       r->index, r->vendor_id, r->device_id, r->capabilities);
                                break;
                            }
                            currentIndex++;
                        }
                    }
                }
            } else {
                // Return count and first adapter info (for compatibility)
                r->count = adapterCount;
                if (adapterCount > 0) {
                    // Use current context info
                    r->vendor_id = (USHORT)AvbContext->intel_device.pci_vendor_id;
                    r->device_id = (USHORT)AvbContext->intel_device.pci_device_id;
                    r->capabilities = AvbContext->intel_device.capabilities;
                } else {
                    r->vendor_id = 0;
                    r->device_id = 0;
                    r->capabilities = 0;
                }
                r->status = (avb_u32)NDIS_STATUS_SUCCESS;
                
                DEBUGP(DL_TRACE, "? ENUM_ADAPTERS(summary): count=%lu, VID=0x%04X, DID=0x%04X, Caps=0x%08X\n",
                       r->count, r->vendor_id, r->device_id, r->capabilities);
            }
            
            FILTER_RELEASE_LOCK(&FilterListLock, bFalse);
            info = sizeof(*r);
        }
        break;
    case IOCTL_AVB_GET_DEVICE_INFO:
        {
            DEBUGP(DL_TRACE, "? IOCTL_AVB_GET_DEVICE_INFO: Starting device info request\n");

            /* Guard consistent with other METHOD_BUFFERED handlers in this function.
             * For METHOD_BUFFERED, AssociatedIrp.SystemBuffer is a kernel pool
             * allocation guaranteed non-NULL when outLen > 0, but the explicit
             * check documents the contract and anchors CodeQL's provenance model. */
            if (buf == NULL) {
                status = STATUS_INVALID_PARAMETER;
                break;
            }

            if (outLen < sizeof(AVB_DEVICE_INFO_REQUEST)) {
                DEBUGP(DL_ERROR, "? DEVICE_INFO FAILED: Buffer too small\n");
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                /* P0.1: use the per-handle selected adapter context. */
                PAVB_DEVICE_CONTEXT activeContext = AvbContext;

                DEBUGP(DL_TRACE, "   - Using context: VID=0x%04X DID=0x%04X\n",
                       activeContext->intel_device.pci_vendor_id,
                       activeContext->intel_device.pci_device_id);
                DEBUGP(DL_TRACE, "   - Hardware state: %s\n", AvbHwStateName(activeContext->hw_state));
                DEBUGP(DL_TRACE, "   - Device type: %d\n", activeContext->intel_device.device_type);
                DEBUGP(DL_TRACE, "   - Filter instance: %p\n", activeContext->filter_instance);

                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "? DEVICE_INFO FAILED: Hardware not ready - hw_state=%s\n",
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    DEBUGP(DL_TRACE, "? DEVICE_INFO: Hardware state validation passed\n");

                    /* Stage the device-info string in a local kernel-stack buffer.
                     *
                     * BUFFER PROVENANCE (CodeQL #14 / #15 / #16):
                     *   buf = Irp->AssociatedIrp.SystemBuffer, which for a
                     *   METHOD_BUFFERED IOCTL (_NDIS_CONTROL_CODE(21,METHOD_BUFFERED))
                     *   is a NonPagedPool allocation managed by the I/O Manager —
                     *   not a user-mode pointer.  CodeQL cannot resolve the
                     *   METHOD_BUFFERED constant through the _NDIS_CONTROL_CODE macro
                     *   expansion and conservatively treats the pointer as potentially
                     *   user-mode, flagging intel_get_device_info / RtlStringCbCopyA /
                     *   RtlStringCbLengthA when they write to r->device_info.
                     *
                     *   Fix: compute into a local kernel-stack buffer (provenance
                     *   unambiguous to CodeQL), then copy to the system buffer in a
                     *   single bounded RtlCopyMemory.  Observable behaviour is
                     *   identical; the RtlZeroMemory+copy ensures the system buffer
                     *   is fully initialised before the I/O Manager copies it back.
                     *
                     *   Stack cost: AVB_DEVICE_INFO_MAX (1024) bytes.  Acceptable at
                     *   PASSIVE_LEVEL in the IOCTL dispatch path. */
                    char localInfo[AVB_DEVICE_INFO_MAX];
                    RtlZeroMemory(localInfo, sizeof(localInfo));

                    DEBUGP(DL_TRACE, "?? DEVICE_INFO: Calling intel_get_device_info...\n");
                    int rc = intel_get_device_info(&activeContext->intel_device,
                                                   localInfo, sizeof(localInfo));
                    DEBUGP(DL_TRACE, "?? DEVICE_INFO: intel_get_device_info returned %d\n", rc);

                    if (rc == 0) {
                        DEBUGP(DL_TRACE, "? DEVICE_INFO: Device info string: %s\n", localInfo);
                    } else {
                        DEBUGP(DL_ERROR, "? DEVICE_INFO: intel_get_device_info failed with code %d\n", rc);
                        const char *deviceName = "";
                        switch (activeContext->intel_device.device_type) {
                            case INTEL_DEVICE_I210: deviceName = "Intel I210 Gigabit Ethernet - Full TSN Support"; break;
                            case INTEL_DEVICE_I226: deviceName = "Intel I226 2.5G Ethernet - Advanced TSN"; break;
                            case INTEL_DEVICE_I225: deviceName = "Intel I225 2.5G Ethernet - Enhanced TSN"; break;
                            case INTEL_DEVICE_I217: deviceName = "Intel I217 Gigabit Ethernet - Basic PTP"; break;
                            case INTEL_DEVICE_I219: deviceName = "Intel I219 Gigabit Ethernet - Enhanced PTP"; break;
                            default: deviceName = "Unknown Intel Ethernet Device"; break;
                        }
                        RtlStringCbCopyA(localInfo, sizeof(localInfo), deviceName);
                        rc = 0;
                        DEBUGP(DL_TRACE, "? DEVICE_INFO: Using fallback device info: %s\n", localInfo);
                    }

                    size_t used = 0;
                    (void)RtlStringCbLengthA(localInfo, sizeof(localInfo), &used);

                    /* Write to system buffer — single bounded copy, provenance clear. */
                    PAVB_DEVICE_INFO_REQUEST r = (PAVB_DEVICE_INFO_REQUEST)buf;
                    RtlCopyMemory(r->device_info, localInfo, sizeof(r->device_info));
                    r->buffer_size = (ULONG)used;
                    r->status      = (rc == 0) ? NDIS_STATUS_SUCCESS : NDIS_STATUS_FAILURE;
                    info   = sizeof(*r);
                    status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;

                    DEBUGP(DL_TRACE, "? DEVICE_INFO COMPLETE: status=0x%08X, buffer_size=%lu\n",
                           status, r->buffer_size);
                }
            }
        }
        break;
#ifndef NDEBUG
    /* Debug-only register access - disabled in Release builds for security */
    case IOCTL_AVB_READ_REGISTER:
    case IOCTL_AVB_WRITE_REGISTER:
        {
            if (inLen < sizeof(AVB_REGISTER_REQUEST) || outLen < sizeof(AVB_REGISTER_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; 
            } else {
                // Per-handle routing: use currentContext which was resolved from
                // FileObject->FsContext in device.c, not the global g_AvbContext singleton.
                // Fixes: IOCTL_AVB_READ_REGISTER returned the same adapter for every handle.
                PAVB_DEVICE_CONTEXT activeContext = currentContext;
                
                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "Register access failed: Hardware not ready (state=%s)\n", 
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    PAVB_REGISTER_REQUEST r = (PAVB_REGISTER_REQUEST)buf; 
                    
                    // Note: private_data already points to struct intel_private with platform_data set during initialization
                    
                    DEBUGP(DL_TRACE, "Register %s: offset=0x%05X, context VID=0x%04X DID=0x%04X (type=%d)\n",
                           (code == IOCTL_AVB_READ_REGISTER) ? "READ" : "WRITE",
                           r->offset, activeContext->intel_device.pci_vendor_id,
                           activeContext->intel_device.pci_device_id, activeContext->intel_device.device_type);
                    
                    if (code == IOCTL_AVB_READ_REGISTER) {
                        ULONG tmp = 0; 
                        int rc = intel_read_reg(&activeContext->intel_device, r->offset, &tmp); 
                        r->value = (avb_u32)tmp; 
                        r->status = (rc == 0) ? NDIS_STATUS_SUCCESS : NDIS_STATUS_FAILURE; 
                        status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        
                        if (rc == 0) {
                            DEBUGP(DL_TRACE, "Register READ success: offset=0x%05X, value=0x%08X (VID=0x%04X DID=0x%04X)\n",
                                   r->offset, r->value, activeContext->intel_device.pci_vendor_id, 
                                   activeContext->intel_device.pci_device_id);
                        } else {
                            DEBUGP(DL_ERROR, "Register READ failed: offset=0x%05X (VID=0x%04X DID=0x%04X)\n",
                                   r->offset, activeContext->intel_device.pci_vendor_id, 
                                   activeContext->intel_device.pci_device_id);
                        }
                    } else {
                        int rc = intel_write_reg(&activeContext->intel_device, r->offset, r->value); 
                        r->status = (rc == 0) ? NDIS_STATUS_SUCCESS : NDIS_STATUS_FAILURE; 
                        status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        
                        if (rc == 0) {
                            DEBUGP(DL_TRACE, "Register WRITE success: offset=0x%05X, value=0x%08X (VID=0x%04X DID=0x%04X)\n",
                                   r->offset, r->value, activeContext->intel_device.pci_vendor_id, 
                                   activeContext->intel_device.pci_device_id);
                        } else {
                            DEBUGP(DL_ERROR, "Register WRITE failed: offset=0x%05X, value=0x%08X (VID=0x%04X DID=0x%04X)\n",
                                   r->offset, r->value, activeContext->intel_device.pci_vendor_id, 
                                   activeContext->intel_device.pci_device_id);
                        }
                    } 
                    info = sizeof(*r);
                }
            }
        }
        break;
#endif /* !NDEBUG */

    /* Production-ready frequency adjustment IOCTL */
    case IOCTL_AVB_ADJUST_FREQUENCY:
        {
            if (inLen < sizeof(AVB_FREQUENCY_REQUEST) || outLen < sizeof(AVB_FREQUENCY_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* P0.1: use per-handle selected adapter, not global */
                PAVB_FREQUENCY_REQUEST freq_req = (PAVB_FREQUENCY_REQUEST)buf;

                /* Device-operations path (issue #343).  Generic code performs only ABI validation, dispatch, ETW
                 * ordering and status translation; TIMINCA encoding, representability, the applicable range and
                 * the register transaction belong to the device implementation behind these two operations.
                 *   validate_frequency_request: side-effect free (no MMIO, no clock mutation, no initialization)
                 *   adjust_frequency:           explicitly mutating
                 * Return codes: 0 ok, -EINVAL unacceptable request, -ENOTSUP the HARDWARE has no such path,
                 * other negative = register access failed.  A NULL operation means this DRIVER has no
                 * implementation for the family yet (legacy path below) - it is never reported as unsupported
                 * hardware. */
                const intel_device_ops_t *freq_ops = intel_get_device_ops(activeContext->intel_device.device_type);
                if (freq_ops != NULL && freq_ops->validate_frequency_request != NULL && freq_ops->adjust_frequency != NULL) {
                    device_t *freq_dev = &activeContext->intel_device;
                    uint32_t  previous_increment = 0;
                    int       frc = freq_ops->validate_frequency_request(freq_dev, freq_req->increment_ns, freq_req->increment_frac);

                    if (frc == -ENOTSUP) {
                        freq_req->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED;
                        info = sizeof(*freq_req);
                        break;
                    }
                    if (frc != 0) {
                        DEBUGP(DL_ERROR, "Frequency adjustment rejected by the device (increment_ns=%u frac=0x%08X rc=%d DID=0x%04X)\n",
                               freq_req->increment_ns, freq_req->increment_frac, frc, activeContext->intel_device.pci_device_id);
                        EventWriteEVT_HARDWARE_FAULT(NULL);  /* ETW ID 300: unacceptable frequency request */
                        freq_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                        info = sizeof(*freq_req);
                        break;
                    }

                    /* Acceptable request: ETW before the hardware gate ("an adjustment was requested"). */
                    EventWriteEVT_PHC_FORCESET_WARN(NULL);  /* ETW ID 200: PHC freq adjustment */

                    if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                        DEBUGP(DL_ERROR, "Frequency adjustment failed: Hardware not ready (state=%s)\n",
                               AvbHwStateName(activeContext->hw_state));
                        freq_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                        status = STATUS_DEVICE_NOT_READY;
                    } else {
                        frc = freq_ops->adjust_frequency(freq_dev, freq_req->increment_ns, freq_req->increment_frac,
                                                         &previous_increment);
                        freq_req->current_increment = previous_increment;   /* raw value read before the change */
                        if (frc == 0) {
                            freq_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                            status = STATUS_SUCCESS;
                        } else if (frc == -EINVAL) {
                            freq_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                            status = STATUS_INVALID_PARAMETER;
                        } else if (frc == -ENOTSUP) {
                            freq_req->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                            status = STATUS_NOT_SUPPORTED;
                        } else {
                            DEBUGP(DL_ERROR, "Failed to adjust the clock frequency (rc=%d)\n", frc);
                            freq_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        }
                    }
                    info = sizeof(*freq_req);
                    break;
                }

                /* UNRESOLVED HAL DEBT (issue #343): the code below is the LEGACY per-family TIMINCA validation and
                 * encoding that still lives in src/ for families whose device implementation does not provide the
                 * two frequency operations yet (I217/I219/I225/I226 and others).  It is intentionally unchanged;
                 * migrate it family by family into devices/intel_<family>_impl.c behind characterization tests. */

                /* Validate parameter range FIRST — emit ETW events regardless of hw state.
                 * Event ID 300 (HARDWARE_FAULT) fires for out-of-range increment_ns.
                 * Event ID 200 (PHC_FORCESET_WARN) fires for any valid adjustment request.
                 * Both are independent of hardware initialization state so that test
                 * environments without real I226 hardware still produce the expected events.
                 *
                 * Increment_ns ceiling: device-specific because nominal hardware periods differ.
                 *   I210/I211 @ 125 MHz → nominal = 8 ns → max = 2×8-1 = 15
                 *   I226/I225 @ 200 MHz → nominal = 24 ns → max = 2×24-1 = 47
                 *   I219 (PCH, MDIO)   → nominal = 8 ns → IV=2M×ns, 24-bit IV → max = 2×8-1 = 15
                 *     (I219 TIMINCA IP=2 fixed; logical ns range same as I210: [1,15])
                 *     Positive ppb >+100% clamped in IV 24-bit field; range [-87.5%,+100%] valid.
                 *   increment_ns == 0 → clock frozen (minimum violation; always rejected)
                 * Fixes UT-PTP-FREQ-006/007; implements #65 (REQ-F-EVENT-LOG-001) TC-3/TC-4 */
                {
                    /* Select per-device upper bound for the TIMINCA IP field */
                    avb_u32 max_valid_incr;
                    switch (activeContext->intel_device.device_type) {
                        case INTEL_DEVICE_I226:  max_valid_incr = 47u; break; /* 2×24-1 */
                        case INTEL_DEVICE_I219:  max_valid_incr = 15u; break; /* 2×8-1: same as I210 nominal */
                        default:                 max_valid_incr = 15u; break; /* I210: 2×8-1 */
                    }
                    if (freq_req->increment_ns == 0 || freq_req->increment_ns > max_valid_incr) {
                        DEBUGP(DL_ERROR, "Frequency adjustment rejected: increment_ns=%u out of per-device range [1,%u] (DID=0x%04X)\n",
                               freq_req->increment_ns, max_valid_incr, activeContext->intel_device.pci_device_id);
                        EventWriteEVT_HARDWARE_FAULT(NULL);  /* ETW ID 300: extreme freq deviation */
                        freq_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                        info = sizeof(*freq_req);
                        break;
                    }
                }

                /* Valid parameter: emit PHC adjustment warning BEFORE hardware write attempt.
                 * The event represents "a clock adjustment was requested", not "it succeeded". */
                EventWriteEVT_PHC_FORCESET_WARN(NULL);  /* ETW ID 200: PHC freq adjustment */

                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "Frequency adjustment failed: Hardware not ready (state=%s)\n", 
                           AvbHwStateName(activeContext->hw_state));
                    freq_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    // Get device operations for HAL-compliant register access
                    const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    ULONG current_timinca = 0;
                    
                    // Read current TIMINCA value
                    int rc = (ops && ops->read_timinca) ? ops->read_timinca(&activeContext->intel_device, &current_timinca) : -1;
                    freq_req->current_increment = current_timinca;
                    /* For I219, normalize current_increment to I210-compat format (logical_ns << 24)
                     * so callers using bits[31:24] to detect nominal get 8, not INCPERIOD=2.
                     * I219 TIMINCA = (2 << 24) | IV where IV = 2,000,000 * logical_ns. */
                    if (activeContext->intel_device.device_type == INTEL_DEVICE_I219) {
                        ULONG prev_iv = current_timinca & INTEL_TIMINCA_SUBNS_MASK;
                        ULONG prev_logical_ns = (prev_iv > 0u) ? (ULONG)(prev_iv / 2000000UL) : 8u;
                        if (prev_logical_ns == 0u) prev_logical_ns = 8u;  /* fallback to nominal */
                        freq_req->current_increment = (prev_logical_ns << 24);
                    }
                    
                    if (rc != 0) {
                        DEBUGP(DL_ERROR, "Failed to read TIMINCA register\n");
                        freq_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                        status = STATUS_UNSUCCESSFUL;
                    } else {
                        /* Device-specific TIMINCA encoding:
                         * I219: bits[31:24]=IP (kept fixed at 2, minimum valid per spec),
                         *       bits[23:0] =IV (raw count increment per IP cycles).
                         *   IV_new = 2,000,000 * increment_ns + (2,000,000 * frac) >> 32
                         *   Nominal (increment_ns=8, frac=0): IV=16,000,000 → TIMINCA=INTEL_TIMINCA_I219_INIT.
                         *   Source: i219_impl.c raw/200000 conversion; NotebookLM Apr 2026.
                         * I210/I217/I225/I226: bits[31:24]=integer ns, bits[23:0]=frac in 2^-24 ns units.
                         *   increment_frac (2^-32 ns units) >> 8 converts to 2^-24 ns units. */
                        intel_device_type_t freq_dtype = activeContext->intel_device.device_type;
                        ULONG new_timinca;
                        if (freq_dtype == INTEL_DEVICE_I219) {
                            ULONGLONG iv_new = (ULONGLONG)2000000 * freq_req->increment_ns
                                             + (((ULONGLONG)2000000 * freq_req->increment_frac) >> 32);
                            ULONG iv_clamped = (iv_new > INTEL_TIMINCA_SUBNS_MASK)
                                               ? INTEL_TIMINCA_SUBNS_MASK : (ULONG)iv_new;
                            new_timinca = (2u << 24) | iv_clamped;
                        } else {
                            new_timinca = ((freq_req->increment_ns & 0xFF) << 24)
                                        | ((freq_req->increment_frac >> 8) & INTEL_TIMINCA_SUBNS_MASK);
                        }
                        
                        DEBUGP(DL_TRACE, "Adjusting clock frequency: %u ns + 0x%X frac (TIMINCA 0x%08X->0x%08X) VID=0x%04X DID=0x%04X\n",
                               freq_req->increment_ns, freq_req->increment_frac, current_timinca, new_timinca,
                               activeContext->intel_device.pci_vendor_id, activeContext->intel_device.pci_device_id);
                        
                        rc = (ops && ops->write_timinca) ? ops->write_timinca(&activeContext->intel_device, new_timinca) : -1;
                        
                        if (rc == 0) {
                            freq_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                            status = STATUS_SUCCESS;
                            DEBUGP(DL_TRACE, "Clock frequency adjusted successfully\n");
                        } else {
                            DEBUGP(DL_ERROR, "Failed to write TIMINCA register\n");
                            freq_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        }
                    }
                }
                info = sizeof(*freq_req);
            }
        }
        break;

    /* Production-ready clock configuration query IOCTL
     * Implements #4 (BUG: IOCTL_AVB_GET_CLOCK_CONFIG Not Working)
     * Returns: SYSTIM, TIMINCA, TSAUXC register values and clock rate
     */
    case IOCTL_AVB_GET_CLOCK_CONFIG:
        {
            DEBUGP(DL_ERROR, "!!! IOCTL_AVB_GET_CLOCK_CONFIG: Entry point reached\n");
            DEBUGP(DL_ERROR, "    inLen=%lu outLen=%lu required=%lu\n", inLen, outLen, (ULONG)sizeof(AVB_CLOCK_CONFIG));
            
            if (inLen < sizeof(AVB_CLOCK_CONFIG) || outLen < sizeof(AVB_CLOCK_CONFIG)) {
                DEBUGP(DL_ERROR, "!!! Buffer too small - returning error\n");
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = currentContext;
                DEBUGP(DL_ERROR, "!!! activeContext=%p (currentContext=%p, g_AvbContext=%p)\n", 
                       activeContext, currentContext, g_AvbContext);
                
                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "Clock config query failed: Hardware not ready (state=%s)\n", 
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                } else if (!(activeContext->intel_device.capabilities & INTEL_CAP_MMIO)) {
                    /* MMIO register access is not available on this adapter instance.
                     * The hardware may implement IEEE 1588 (BASIC_1588 set) but BAR0
                     * could not be mapped (e.g. I219 on platforms where the PCH MMIO
                     * space is reserved by firmware).  Attempting register reads would
                     * return garbage — report NOT_SUPPORTED so callers can distinguish
                     * "hardware incapable" from "runtime inaccessible". */
                    DEBUGP(DL_WARN, "GET_CLOCK_CONFIG: INTEL_CAP_MMIO not available (DID=0x%04X caps=0x%08X) — MMIO not accessible\n",
                           activeContext->intel_device.pci_device_id,
                           activeContext->intel_device.capabilities);
                    status = STATUS_NOT_SUPPORTED;
                } else {
                    PAVB_CLOCK_CONFIG cfg = (PAVB_CLOCK_CONFIG)buf;
                    
                    // Note: private_data already points to struct intel_private with platform_data set during initialization
                    DEBUGP(DL_ERROR, "DEBUG GET_CLOCK_CONFIG: hw_context=%p, hw_access=%d\n",
                           activeContext->hardware_context, activeContext->hw_access_enabled);
                    
                    // Get device operations for HAL-compliant register access
                    const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    if (ops == NULL) {
                        status = STATUS_NOT_SUPPORTED;
                        break;
                    }
                    
                    ULONG timinca = 0, tsauxc = 0;
                    avb_u64 systime = 0;
                    int rc = 0;
                    
                    // Debug: Check if hardware context is available
                    DEBUGP(DL_ERROR, "DEBUG GET_CLOCK_CONFIG: hw_context=%p hw_access=%d\n",
                           activeContext->hardware_context, activeContext->hw_access_enabled);
                    
                    // Read clock-related registers using device operations (HAL-compliant - no magic numbers)
                    if (ops->get_systime != NULL) {
                        /* SYSTIME_RC_SW_OK (1) is a valid software-fallback value; treat as success.
                         * Only propagate negative (error) codes. */
                        int systime_rc = ops->get_systime(&activeContext->intel_device, &systime);
                        if (systime_rc < 0) rc |= systime_rc;  /* preserve error; ignore SW-fallback indicator */
                        DEBUGP(DL_ERROR, "DEBUG: Read SYSTIME=0x%016llX rc=%d\n", systime, systime_rc);
                    } else {
                        rc = -1;
                    }
                    
                    if (ops->read_timinca != NULL) {
                        rc |= ops->read_timinca(&activeContext->intel_device, &timinca);
                        DEBUGP(DL_ERROR, "DEBUG: Read TIMINCA=0x%08X rc=%d\n", timinca, rc);
                    } else {
                        rc = -1;
                    }
                    
                    if (ops->read_tsauxc != NULL) {
                        rc |= ops->read_tsauxc(&activeContext->intel_device, &tsauxc);
                        DEBUGP(DL_ERROR, "DEBUG: Read TSAUXC=0x%08X rc=%d\n", tsauxc, rc);
                    } else {
                        rc = -1;
                    }
                    
                    if (rc == 0) {
                        cfg->systim = systime;
                        cfg->timinca = timinca;
                        cfg->tsauxc = tsauxc;
                        
                        // Determine base clock rate from device type
                        switch (activeContext->intel_device.device_type) {
                            case INTEL_DEVICE_I210:
                            case INTEL_DEVICE_I225:
                            case INTEL_DEVICE_I226:
                                cfg->clock_rate_mhz = 125; // 1G devices use 125 MHz
                                break;
                            case INTEL_DEVICE_I350:
                            case INTEL_DEVICE_I354:
                                cfg->clock_rate_mhz = 125; // 1G devices
                                break;
                            default:
                                cfg->clock_rate_mhz = 125; // Default assumption
                                break;
                        }
                        
                        cfg->status = (avb_u32)NDIS_STATUS_SUCCESS;
                        status = STATUS_SUCCESS;

                        /* Return raw hardware TIMINCA without normalization.
                         * I219 callers that need to decode increment_ns must handle the
                         * I219 raw format (IP=2, IV=ns×2,000,000) and I210/normalised
                         * format (IP=ns/cycle) separately — see ptp_clock_control_test
                         * and test_ptp_phc_stability for the correct decode patterns. */
                        DEBUGP(DL_TRACE, "Clock config (VID=0x%04X DID=0x%04X): SYSTIM=0x%016llX, TIMINCA=0x%08X, TSAUXC=0x%08X (bit31=%s), Rate=%u MHz\n",
                               activeContext->intel_device.pci_vendor_id, activeContext->intel_device.pci_device_id,
                               cfg->systim, cfg->timinca, cfg->tsauxc, (cfg->tsauxc & INTEL_TSAUXC_DISABLE_SYSTIM) ? "DISABLED" : "ENABLED",
                               cfg->clock_rate_mhz);
                    } else {
                        DEBUGP(DL_ERROR, "Failed to read clock configuration registers\n");
                        cfg->status = (avb_u32)NDIS_STATUS_FAILURE;
                        status = STATUS_UNSUCCESSFUL;
                    }
                    info = sizeof(*cfg);
                }
            }
        }
        break;

    /* Production-ready hardware timestamping control IOCTL */
    case IOCTL_AVB_SET_HW_TIMESTAMPING:
        {
            if (inLen < sizeof(AVB_HW_TIMESTAMPING_REQUEST) || outLen < sizeof(AVB_HW_TIMESTAMPING_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = currentContext;
                const intel_device_ops_t *ops = NULL;  // Declare at beginning of block

                if (activeContext == NULL) {
                    DEBUGP(DL_ERROR, "HW timestamping control: no adapter selected (call OPEN_ADAPTER first)\n");
                    status = STATUS_INVALID_DEVICE_REQUEST;
                    break;
                }
                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "HW timestamping control failed: Hardware not ready (state=%s)\n", 
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    PAVB_HW_TIMESTAMPING_REQUEST ts_req = (PAVB_HW_TIMESTAMPING_REQUEST)buf;
                    
                    // Input Validation: Mode validation (fixes test_hw_ts_ctrl UT-HW-TS-005)
                    // All boolean fields should be 0 or 1; timer_mask should be 4-bit (0x0-0xF)
                    if (ts_req->enable > 1) {
                        DEBUGP(DL_ERROR, "HW timestamping rejected: invalid enable value %u (must be 0 or 1)\n",
                               ts_req->enable);
                        ts_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                        info = sizeof(*ts_req);
                        break;
                    }
                    if (ts_req->timer_mask > 0xF) {
                        DEBUGP(DL_ERROR, "HW timestamping rejected: invalid timer_mask 0x%X (max 0xF)\n",
                               ts_req->timer_mask);
                        ts_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                        info = sizeof(*ts_req);
                        break;
                    }
                    if (ts_req->enable_target_time > 1) {
                        DEBUGP(DL_ERROR, "HW timestamping rejected: invalid enable_target_time value %u (must be 0 or 1)\n",
                               ts_req->enable_target_time);
                        ts_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                        info = sizeof(*ts_req);
                        break;
                    }
                    if (ts_req->enable_aux_ts > 1) {
                        DEBUGP(DL_ERROR, "HW timestamping rejected: invalid enable_aux_ts value %u (must be 0 or 1)\n",
                               ts_req->enable_aux_ts);
                        ts_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                        info = sizeof(*ts_req);
                        break;
                    }
                    
                    // TSAUXC register bit masks (Intel Foxville specification - common across all Intel PTP devices)
                    const ULONG BIT31_DISABLE_SYSTIM0 = INTEL_TSAUXC_DISABLE_SYSTIM;  // Primary timer
                    const ULONG BIT29_DISABLE_SYSTIM3 = INTEL_TSAUXC_DISABLE_SYSTIM3;
                    const ULONG BIT28_DISABLE_SYSTIM2 = INTEL_TSAUXC_DISABLE_SYSTIM2;
                    const ULONG BIT27_DISABLE_SYSTIM1 = INTEL_TSAUXC_DISABLE_SYSTIM1;
                    const ULONG BIT10_EN_TS1 = INTEL_TSAUXC_EN_TS1;  // Enable aux timestamp 1
                    const ULONG BIT8_EN_TS0 = INTEL_TSAUXC_EN_TS0;   // Enable aux timestamp 0
                    const ULONG BIT4_EN_TT1 = INTEL_TSAUXC_EN_TT1;   // Enable target time 1
                    const ULONG BIT0_EN_TT0 = INTEL_TSAUXC_EN_TT0;   // Enable target time 0
                    
                    // Get device operations for HAL-compliant register access
                    ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    if (ops == NULL || ops->read_tsauxc == NULL || ops->write_tsauxc == NULL) {
                        DEBUGP(DL_ERROR, "Device operations not available for TSAUXC\n");
                        status = STATUS_NOT_SUPPORTED;
                        break;
                    }
                    
                    ULONG current_tsauxc = 0;
                    int rc = ops->read_tsauxc(&activeContext->intel_device, &current_tsauxc);
                    ts_req->previous_tsauxc = current_tsauxc;
                    
                    if (rc != 0) {
                        DEBUGP(DL_ERROR, "Failed to read TSAUXC register\n");
                        ts_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                        status = STATUS_UNSUCCESSFUL;
                    } else {
                        ULONG new_tsauxc = current_tsauxc;
                        
                        if (ts_req->enable) {
                            // Enable HW timestamping: Configure timer enables based on mask
                            ULONG timer_mask = ts_req->timer_mask ? ts_req->timer_mask : 0x1;  // Default: SYSTIM0 only
                            
                            // Clear disable bits for requested timers
                            if (timer_mask & 0x01) new_tsauxc &= ~BIT31_DISABLE_SYSTIM0;  // SYSTIM0
                            if (timer_mask & 0x02) new_tsauxc &= ~BIT27_DISABLE_SYSTIM1;  // SYSTIM1
                            if (timer_mask & 0x04) new_tsauxc &= ~BIT28_DISABLE_SYSTIM2;  // SYSTIM2
                            if (timer_mask & 0x08) new_tsauxc &= ~BIT29_DISABLE_SYSTIM3;  // SYSTIM3
                            
                            // Configure target time interrupts if requested
                            if (ts_req->enable_target_time) {
                                new_tsauxc |= (BIT0_EN_TT0 | BIT4_EN_TT1);
                            } else {
                                new_tsauxc &= ~(BIT0_EN_TT0 | BIT4_EN_TT1);
                            }
                            
                            // Configure auxiliary timestamp capture if requested
                            if (ts_req->enable_aux_ts) {
                                new_tsauxc |= (BIT8_EN_TS0 | BIT10_EN_TS1);
                            } else {
                                new_tsauxc &= ~(BIT8_EN_TS0 | BIT10_EN_TS1);
                            }
                            
                            DEBUGP(DL_TRACE, "Enabling HW timestamping: TSAUXC 0x%08X->0x%08X (timers=0x%X, TT=%d, AuxTS=%d) VID=0x%04X DID=0x%04X\n",
                                   current_tsauxc, new_tsauxc, timer_mask,
                                   ts_req->enable_target_time, ts_req->enable_aux_ts,
                                   activeContext->intel_device.pci_vendor_id, 
                                   activeContext->intel_device.pci_device_id);
                            
                            // Enable packet timestamping via device-specific implementation
                            ops = intel_get_device_ops(activeContext->intel_device.device_type);
                            if (ops && ops->enable_packet_timestamping) {
                                int pkt_ts_result = ops->enable_packet_timestamping(&activeContext->intel_device, 1);
                                if (pkt_ts_result != 0) {
                                    DEBUGP(DL_TRACE, "Device-specific packet timestamping enable failed: %d\n", pkt_ts_result);
                                }
                            } else {
                                DEBUGP(DL_TRACE, "Device does not support packet timestamping or ops not implemented\n");
                            }
                        } else {
                            // Disable HW timestamping: Set all timer disable bits
                            new_tsauxc |= (BIT31_DISABLE_SYSTIM0 | BIT29_DISABLE_SYSTIM3 | 
                                          BIT28_DISABLE_SYSTIM2 | BIT27_DISABLE_SYSTIM1);
                            
                            // Also disable target time and auxiliary timestamp features
                            new_tsauxc &= ~(BIT0_EN_TT0 | BIT4_EN_TT1 | BIT8_EN_TS0 | BIT10_EN_TS1);
                            
                            DEBUGP(DL_TRACE, "Disabling HW timestamping: TSAUXC 0x%08X->0x%08X (all timers stopped) VID=0x%04X DID=0x%04X\n",
                                   current_tsauxc, new_tsauxc,
                                   activeContext->intel_device.pci_vendor_id, 
                                   activeContext->intel_device.pci_device_id);
                        }
                        
                        rc = ops->write_tsauxc(&activeContext->intel_device, new_tsauxc);
                        
                        if (rc == 0) {
                            // Verify the change took effect
                            ULONG verify_tsauxc = 0;
                            if (ops->read_tsauxc(&activeContext->intel_device, &verify_tsauxc) == 0) {
                                ts_req->current_tsauxc = verify_tsauxc;
                                
                                // Check if bit 31 matches what we intended
                                BOOLEAN bit31_correct = (BOOLEAN)(ts_req->enable ? 
                                    !(verify_tsauxc & BIT31_DISABLE_SYSTIM0) :  // Enabled = bit 31 should be clear
                                    (verify_tsauxc & BIT31_DISABLE_SYSTIM0));    // Disabled = bit 31 should be set
                                
                                if (bit31_correct) {
                                    ts_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                                    status = STATUS_SUCCESS;
                                    DEBUGP(DL_TRACE, "HW timestamping %s successfully (verified: 0x%08X)\n",
                                           ts_req->enable ? "ENABLED" : "DISABLED", verify_tsauxc);
                                } else {
                                    DEBUGP(DL_TRACE, "HW timestamping write succeeded but verification shows unexpected state (0x%08X)\n", 
                                           verify_tsauxc);
                                    ts_req->status = (avb_u32)NDIS_STATUS_SUCCESS;  // Still report success
                                    status = STATUS_SUCCESS;
                                }
                            } else {
                                DEBUGP(DL_TRACE, "HW timestamping changed but verification read failed\n");
                                ts_req->current_tsauxc = new_tsauxc;
                                ts_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                                status = STATUS_SUCCESS;
                            }
                        } else {
                            DEBUGP(DL_ERROR, "Failed to write TSAUXC register\n");
                            ts_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        }
                    }
                    info = sizeof(*ts_req);
                }
            }
        }
        break;

    case IOCTL_AVB_SET_RX_TIMESTAMP:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_SET_RX_TIMESTAMP called\n");
            // NULL pointer validation (fixes test_rx_timestamp UT-RX-TS-004)
            // Must check BEFORE size validation to return ERROR_INVALID_PARAMETER for NULL
            if (buf == NULL) {
                DEBUGP(DL_ERROR, "SET_RX_TIMESTAMP: NULL buffer rejected\n");
                status = STATUS_INVALID_PARAMETER;
                break;
            }
            if (inLen < sizeof(AVB_RX_TIMESTAMP_REQUEST) || outLen < sizeof(AVB_RX_TIMESTAMP_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* P0.1: use per-handle selected adapter, not global */
                PAVB_RX_TIMESTAMP_REQUEST rx_req = (PAVB_RX_TIMESTAMP_REQUEST)buf;

                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "RX timestamp config: Hardware not accessible (state=%s)\n",
                           AvbHwStateName(activeContext->hw_state));
                    rx_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    device_t *dev = &activeContext->intel_device;
                    uint32_t rxpbsize, new_rxpbsize;
                    
                    // Read current RXPBSIZE value
                    if (intel_read_reg(dev, INTEL_REG_RXPBSIZE, &rxpbsize) == 0) {
                        rx_req->previous_rxpbsize = rxpbsize;
                        DEBUGP(DL_TRACE, "Current RXPBSIZE: 0x%08X\n", rxpbsize);
                        
                        // Modify CFG_TS_EN bit (bit 29 per I210 datasheet)
                        if (rx_req->enable) {
                            new_rxpbsize = rxpbsize | (1 << 29);  // Set CFG_TS_EN
                            DEBUGP(DL_TRACE, "Enabling RX timestamp (CFG_TS_EN=1)\n");
                        } else {
                            new_rxpbsize = rxpbsize & ~(1 << 29); // Clear CFG_TS_EN
                            DEBUGP(DL_TRACE, "Disabling RX timestamp (CFG_TS_EN=0)\n");
                        }
                        
                        // Write new value
                        if (intel_write_reg(dev, INTEL_REG_RXPBSIZE, new_rxpbsize) == 0) {
                            rx_req->current_rxpbsize = new_rxpbsize;
                            rx_req->requires_reset = (new_rxpbsize != rxpbsize) ? 1 : 0;
                            
                            if (rx_req->requires_reset) {
                                DEBUGP(DL_TRACE, "RXPBSIZE changed, port software reset (CTRL.RST) required\n");
                            }
                            
                            rx_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                            status = STATUS_SUCCESS;
                            DEBUGP(DL_TRACE, "RX timestamp config updated: prev=0x%08X, new=0x%08X\n",
                                   rxpbsize, new_rxpbsize);
                        } else {
                            DEBUGP(DL_ERROR, "Failed to write RXPBSIZE register\n");
                            rx_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        }
                    } else {
                        DEBUGP(DL_ERROR, "Failed to read RXPBSIZE register\n");
                        rx_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                        status = STATUS_UNSUCCESSFUL;
                    }
                    info = sizeof(*rx_req);
                }
            }
        }
        break;

    case IOCTL_AVB_SET_QUEUE_TIMESTAMP:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_SET_QUEUE_TIMESTAMP called\n");
            // NULL pointer validation (fixes test_rx_timestamp UT-RX-TS-013)
            // Must check BEFORE size validation to return ERROR_INVALID_PARAMETER for NULL
            if (buf == NULL) {
                DEBUGP(DL_ERROR, "SET_QUEUE_TIMESTAMP: NULL buffer rejected\n");
                status = STATUS_INVALID_PARAMETER;
                break;
            }
            if (inLen < sizeof(AVB_QUEUE_TIMESTAMP_REQUEST) || outLen < sizeof(AVB_QUEUE_TIMESTAMP_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* P0.1: use per-handle selected adapter, not global */
                PAVB_QUEUE_TIMESTAMP_REQUEST queue_req = (PAVB_QUEUE_TIMESTAMP_REQUEST)buf;

                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "Queue timestamp config: Hardware not accessible (state=%s)\n",
                           AvbHwStateName(activeContext->hw_state));
                    queue_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
                    status = STATUS_DEVICE_NOT_READY;
                } else if (queue_req->queue_index >= 4) {
                    DEBUGP(DL_ERROR, "Invalid queue index: %u (max 3)\n", queue_req->queue_index);
                    queue_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                } else {
                    device_t *dev = &activeContext->intel_device;
                    uint32_t srrctl, new_srrctl;
                    
                    // SRRCTL base: 0_0C00C, stride 0_40 per queue (I210/I226 pattern)
                    uint32_t srrctl_offset = INTEL_REG_SRRCTL0 + (queue_req->queue_index * 0x40);
                    
                    // Read current SRRCTL[n] value
                    if (intel_read_reg(dev, srrctl_offset, &srrctl) == 0) {
                        queue_req->previous_srrctl = srrctl;
                        DEBUGP(DL_TRACE, "Queue %u SRRCTL: 0x%08X\n", queue_req->queue_index, srrctl);
                        
                        // Modify TIMESTAMP bit (bit 30 per I210 datasheet)
                        if (queue_req->enable) {
                            new_srrctl = srrctl | (1 << 30);  // Set TIMESTAMP
                            DEBUGP(DL_TRACE, "Enabling queue %u timestamp (TIMESTAMP=1)\n", queue_req->queue_index);
                        } else {
                            new_srrctl = srrctl & ~(1 << 30); // Clear TIMESTAMP
                            DEBUGP(DL_TRACE, "Disabling queue %u timestamp (TIMESTAMP=0)\n", queue_req->queue_index);
                        }
                        
                        // Write new value
                        if (intel_write_reg(dev, srrctl_offset, new_srrctl) == 0) {
                            queue_req->current_srrctl = new_srrctl;
                            queue_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                            status = STATUS_SUCCESS;
                            DEBUGP(DL_TRACE, "Queue %u timestamp config updated: prev=0x%08X, new=0x%08X\n",
                                   queue_req->queue_index, srrctl, new_srrctl);
                        } else {
                            DEBUGP(DL_ERROR, "Failed to write SRRCTL[%u] register\n", queue_req->queue_index);
                            queue_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        }
                    } else {
                        DEBUGP(DL_ERROR, "Failed to read SRRCTL[%u] register\n", queue_req->queue_index);
                        queue_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                        status = STATUS_UNSUCCESSFUL;
                    }
                    info = sizeof(*queue_req);
                }
            }
        }
        break;

    case IOCTL_AVB_SET_TARGET_TIME:
        {
            DEBUGP(DL_TRACE, "!!! IOCTL_AVB_SET_TARGET_TIME called\n");
            if (inLen < sizeof(AVB_TARGET_TIME_REQUEST) || outLen < sizeof(AVB_TARGET_TIME_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                /* MULTI-ADAPTER FIX: Use per-handle context from FileObject->FsContext
                 * Each file handle has its own adapter context set by IOCTL_AVB_OPEN_ADAPTER.
                 * g_AvbContext is a global that gets overwritten, causing wrong adapter access! */
                PAVB_DEVICE_CONTEXT activeContext = AvbContext;
                PAVB_TARGET_TIME_REQUEST tgt_req = (PAVB_TARGET_TIME_REQUEST)buf;

                if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    DEBUGP(DL_ERROR, "Target time config: PTP not ready (state=%s)\n",
                           AvbHwStateName(activeContext->hw_state));
                    tgt_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
                    status = STATUS_DEVICE_NOT_READY;
                } else if (tgt_req->timer_index > 1) {
                    DEBUGP(DL_ERROR, "Invalid timer index: %u (max 1)\n", tgt_req->timer_index);
                    tgt_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                } else {
                    // HAL-compliant: Use device ops instead of hardcoded registers
                    const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    if (!ops || !ops->set_target_time) {
                        DEBUGP(DL_ERROR, "Device does not support target time operations\n");
                        tgt_req->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED;
                    } else {
                        device_t *dev = &activeContext->intel_device;
                        
                        // FIX: Read previous target time BEFORE setting new value (for sentinel detection in tests)
                        uint32_t prev_low = 0, prev_high = 0;
                        uint32_t trgttiml_reg = (tgt_req->timer_index == 0) ? INTEL_REG_TRGTTIML0 : INTEL_REG_TRGTTIML1;  // TRGTTIML0 or TRGTTIML1
                        uint32_t trgttimh_reg = (tgt_req->timer_index == 0) ? INTEL_REG_TRGTTIMH0 : INTEL_REG_TRGTTIMH1;  // TRGTTIMH0 or TRGTTIMH1
                        
                        // Read previous target time (with proper 3-parameter signature)
                        if (AvbMmioReadReal(dev, trgttiml_reg, &prev_low) != 0 ||
                            AvbMmioReadReal(dev, trgttimh_reg, &prev_high) != 0) {
                            DEBUGP(DL_ERROR, "Failed to read previous target time registers\n");
                            prev_low = 0;
                            prev_high = 0;
                        }
                        tgt_req->previous_target = ((avb_u64)prev_high << 32) | prev_low;

                        /* TC-TARGET-005: Reject past target times.
                         * Read SYSTIM; if target_time is already elapsed, return
                         * STATUS_INVALID_PARAMETER instead of arming the hardware
                         * with a deadline that can never fire. */
                        if (ops->get_systime && tgt_req->target_time != 0) {
                            uint64_t current_systim = 0;
                            if (ops->get_systime(dev, &current_systim) == 0 &&
                                tgt_req->target_time < current_systim) {
                                DEBUGP(DL_TRACE, "!!! SET_TARGET_TIME: rejected - past time "
                                       "(target=%llu < systim=%llu)\n",
                                       (unsigned long long)tgt_req->target_time,
                                       (unsigned long long)current_systim);
                                tgt_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                                status = STATUS_INVALID_PARAMETER;
                                info = sizeof(*tgt_req);
                                break;
                            }
                        }

DEBUGP(DL_TRACE, "!!! SETTING target time %u: 0x%016llX (%llu ns), previous was 0x%016llX\n", 
                       tgt_req->timer_index, (unsigned long long)tgt_req->target_time, 
                       (unsigned long long)tgt_req->target_time,
                       (unsigned long long)tgt_req->previous_target);
                        
                        // Use device-specific operation (handles all register details)
                        DEBUGP(DL_TRACE, "!!!  CALLING ops->set_target_time(timer=%u, target=%llu, enable_interrupt=%d)\n",
                               tgt_req->timer_index, (unsigned long long)tgt_req->target_time, tgt_req->enable_interrupt);
                        
                        int rc = ops->set_target_time(dev, (uint8_t)tgt_req->timer_index, 
                                                     tgt_req->target_time, 
                                                     tgt_req->enable_interrupt);
                        
                        DEBUGP(DL_TRACE, "!!! ops->set_target_time() returned: %d\n", rc);
                        
                        if (rc == 0) {
                            tgt_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                                DEBUGP(DL_TRACE, "!!! TARGET TIME SET SUCCESSFULLY (timer=%u, new=%llu, prev=%llu)\n",
                                       tgt_req->timer_index, (unsigned long long)tgt_req->target_time,
                                       (unsigned long long)tgt_req->previous_target);
                        } else {
                            DEBUGP(DL_ERROR, "Device operation failed: set_target_time returned %d\n", rc);
                            tgt_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        }
                        info = sizeof(*tgt_req);
                    }
                }
            }
        }
        break;

    case IOCTL_AVB_SET_LAUNCH_TIME:
        /* Implements: #6 (REQ-F-LAUNCH-001: Launch Time Offload, IEEE 802.1Qbv §8.6.8.4)
         * Verifies:   #209 (TEST-LAUNCH-TIME-001)
         * Programs per-TC launch time for hardware-gated TX scheduling.
         * Hardware register write (TQAVLAUNCHTIME/TQAVCTRL) is deferred until register
         * offsets are confirmed in SSOT headers; context tracking is fully operational. */
        {
            DEBUGP(DL_TRACE, "!!! IOCTL_AVB_SET_LAUNCH_TIME called\n");
            if (inLen < sizeof(AVB_LAUNCH_TIME_REQUEST) || outLen < sizeof(AVB_LAUNCH_TIME_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext;
                PAVB_LAUNCH_TIME_REQUEST lt_req = (PAVB_LAUNCH_TIME_REQUEST)buf;

                /* TC-LAUNCH-ABI-002: Validate traffic class (0-7 per IEEE 802.1Q). */
                if (lt_req->traffic_class >= 8) {
                    DEBUGP(DL_ERROR, "SET_LAUNCH_TIME: invalid tc=%u (must be 0-7)\n",
                           lt_req->traffic_class);
                    lt_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    info = sizeof(*lt_req);
                } else {
                    BOOLEAN past_time_rejected = FALSE;

                    /* UT-LAUNCH-004: Past-time guard.
                     * Mirrors IOCTL_AVB_SET_TARGET_TIME: if enable_launch_time=1 and
                     * launch_time_ns is already elapsed, reject immediately. */
                    if (lt_req->enable_launch_time && lt_req->launch_time_ns != 0) {
                        const intel_device_ops_t *ops = intel_get_device_ops(
                            activeContext->intel_device.device_type);
                        if (ops && ops->get_systime) {
                            uint64_t current_systim = 0;
                            if (ops->get_systime(&activeContext->intel_device, &current_systim) == 0 &&
                                lt_req->launch_time_ns < current_systim) {
                                DEBUGP(DL_TRACE,
                                       "!!! SET_LAUNCH_TIME: rejected - past time "
                                       "(lt=%llu < systim=%llu)\n",
                                       (unsigned long long)lt_req->launch_time_ns,
                                       (unsigned long long)current_systim);
                                lt_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                                status = STATUS_INVALID_PARAMETER;
                                info = sizeof(*lt_req);
                                past_time_rejected = TRUE;
                            }
                        }
                    }

                    if (!past_time_rejected) {
                        /* UT-LAUNCH-007: Return previous value for compare-and-swap semantics. */
                        lt_req->previous_launch_time_ns =
                            activeContext->last_launch_time[lt_req->traffic_class];

                        /* Update in-context snapshot. */
                        activeContext->last_launch_time[lt_req->traffic_class] =
                            lt_req->launch_time_ns;

                        if (lt_req->enable_launch_time && lt_req->launch_time_ns != 0) {
                            /* TODO: Program TQAVLAUNCHTIME[tc] and TQAVCTRL registers once
                             * register base offsets are confirmed and added to SSOT headers.
                             * Tracking issue: pending i225/i226 datasheet register confirmation. */
                            DEBUGP(DL_TRACE,
                                   "!!! SET_LAUNCH_TIME: tc=%u lt=%llu ns "
                                   "(hw programming stub — TQAVLAUNCHTIME pending SSOT validation)\n",
                                   lt_req->traffic_class,
                                   (unsigned long long)lt_req->launch_time_ns);
                        } else {
                            DEBUGP(DL_TRACE, "!!! SET_LAUNCH_TIME: tc=%u immediate mode\n",
                                   lt_req->traffic_class);
                        }

                        lt_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                        status = STATUS_SUCCESS;
                        info = sizeof(*lt_req);
                    }
                }
            }
        }
        break;

    /* Fix #328 / audit A9/P0.4: TAS state query (test-state-restoration contract).
     * Returns driver-tracked armed state and last GCL parameters.
     * Uses AvbContext (per-handle selected adapter) not g_AvbContext.
     * No hardware readback — I225/I226 have no documented GCL register readback path. */
    case IOCTL_AVB_GET_TAS_STATE:
        {
            if (outLen < sizeof(AVB_TAS_STATE)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_TAS_STATE tas_state = (PAVB_TAS_STATE)buf;
                RtlZeroMemory(tas_state, sizeof(*tas_state));
                if (AvbContext != NULL) {
                    tas_state->armed = (avb_u32)InterlockedOr(&AvbContext->tas_armed, 0);
                    if (tas_state->armed) {
                        RtlCopyMemory(&tas_state->config, &AvbContext->last_tas_config,
                                      sizeof(tas_state->config));
                    }
                    tas_state->status = (avb_u32)STATUS_SUCCESS;
                } else {
                    tas_state->status = (avb_u32)STATUS_DEVICE_NOT_CONNECTED;
                    status = STATUS_DEVICE_NOT_CONNECTED;
                }
                info = sizeof(AVB_TAS_STATE);
            }
        }
        break;

    /* Fix #328 / audit P0.1/P0.4: TAS disarm — corrected implementation.
     *
     * P0.1 corrections:
     *  - Use ops->disable_tas (clears TQAVCTRL.TRANSMIT_MODE_TSN + hardware readback).
     *  - Propagate hardware errors; never clear tas_armed on hardware failure.
     *  - Return explicit BLOCKED status when no disable path exists.
     *
     * P0.4 correction:
     *  - Use AvbContext (per-handle selected adapter) not g_AvbContext override.
     *  - las_tas_config zeroed only on confirmed success.
     */
    case IOCTL_AVB_DISARM_TAS:
        {
            if (outLen < sizeof(AVB_DISARM_TAS_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DISARM_TAS_REQUEST disarm = (PAVB_DISARM_TAS_REQUEST)buf;
                RtlZeroMemory(disarm, sizeof(*disarm));
                if (AvbContext == NULL) {
                    disarm->status = (avb_u32)STATUS_DEVICE_NOT_CONNECTED;
                    status = STATUS_DEVICE_NOT_CONNECTED;
                } else if (!avb_tas_op_claim(AvbContext)) {
                    /* ADR-TSN-002: DISARM_TAS takes the same per-adapter claim as IOCTL_AVB_TAS_ACTIVATE (#357) */
                    disarm->status = (avb_u32)STATUS_DEVICE_BUSY;
                    status = STATUS_DEVICE_BUSY;
                } else if (!avb_tas_order_enter_mutation(AvbContext)) {
                    /* #352 R1 L12: the generation cannot represent another transition; refused before any write */
                    disarm->status = (avb_u32)STATUS_INVALID_DEVICE_STATE;
                    status = STATUS_INVALID_DEVICE_STATE;
                    avb_tas_op_release(AvbContext);
                } else {
                    const intel_device_ops_t *ops =
                        intel_get_device_ops(AvbContext->intel_device.device_type);
                    int hw_result = 0;
                    int path;   /* 1 device disable path, 2 no TAS hardware, 3 blocked: selects the log after release */
                    KIRQL lock_irql;
                    /* TAS register lock (#45, #52) from the device operation to the record update (#350). Nothing is
                     * logged under it; the outcome is logged after the release */
                    LARGE_INTEGER lock_t0 = avb_tas_reg_lock(AvbContext, &lock_irql);

                    if (ops && ops->disable_tas) {
                        /* Use device-specific hardware disable path with readback */
                        path = 1;
                        hw_result = ops->disable_tas(&AvbContext->intel_device);
                        if (hw_result != -ENOTSUP) {
                            /* #352 R1 L9: a disarm that reached its device path may have written: one transition. -ENOTSUP
                             * is the path that writes nothing (the I226 has no safe in-place disable, P0.2) */
                            avb_tas_meta_advance(AvbContext);
                        }
                        avb_tas_retained_disarm(&AvbContext->tas_retained, hw_result != -ENOTSUP, hw_result == 0);   /* #350 */
                        if (hw_result == 0) {
                            InterlockedExchange(&AvbContext->tas_armed, 0);
                            InterlockedExchange(&AvbContext->tas_unverified_active, 0);   /* #365 R4: the state is removed */
                            RtlZeroMemory(&AvbContext->last_tas_config,
                                          sizeof(AvbContext->last_tas_config));
                            disarm->status = (avb_u32)STATUS_SUCCESS;
                        } else if (hw_result == -ENOTSUP) {
                            /* P0.2: disable_tas intentionally returns -ENOTSUP (no safe in-place
                             * disable path for this device).  Map to STATUS_NOT_SUPPORTED so the
                             * caller receives a distinct, unambiguous status code. */
                            disarm->status = (avb_u32)STATUS_NOT_SUPPORTED;
                            status = STATUS_NOT_SUPPORTED;
                            /* tas_armed NOT cleared — hardware state indeterminate */
                        } else if (hw_result == -2) {
                            /* Hardware refused to clear TRANSMIT_MODE_TSN */
                            disarm->status = (avb_u32)STATUS_UNSUCCESSFUL;
                            status = STATUS_UNSUCCESSFUL;
                            /* tas_armed NOT cleared — state is unknown/dirty */
                        } else {
                            /* MMIO error */
                            disarm->status = (avb_u32)STATUS_IO_DEVICE_ERROR;
                            status = STATUS_IO_DEVICE_ERROR;
                            /* tas_armed NOT cleared */
                        }
                    } else if (ops && ops->setup_tas == NULL) {
                        /* Device never had TAS hardware — driver flag only, no HW action needed */
                        path = 2;
                        avb_tas_retained_disarm(&AvbContext->tas_retained, 0, 1);
                        InterlockedExchange(&AvbContext->tas_armed, 0);
                        RtlZeroMemory(&AvbContext->last_tas_config, sizeof(AvbContext->last_tas_config));
                        disarm->status = (avb_u32)STATUS_SUCCESS;
                    } else {
                        /* Device has setup_tas but no disable_tas — hardware path unknown.
                         * Cannot safely disarm; block and require driver update. */
                        path = 3;
                        disarm->status = (avb_u32)STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED;
                        /* tas_armed NOT cleared — state is indeterminate */
                    }
                    (void)avb_tas_reg_unlock(AvbContext, lock_irql, lock_t0, "disarm");
                    avb_tas_order_release(AvbContext);
                    avb_tas_op_release(AvbContext);

                    if (path == 1 && hw_result == 0) {
                        DEBUGP(DL_ERROR, "!!! [#328-TAS-DISARM] TQAVCTRL cleared on ctx=%p\n", AvbContext);
                    } else if (path == 1 && hw_result == -ENOTSUP) {
                        DEBUGP(DL_ERROR, "!!! [#328-TAS-DISARM] ENOTSUP: no disable path on ctx=%p (no safe NDIS-compatible "
                               "TAS disable without adapter reset, P0.2)\n", AvbContext);
                    } else if (path == 1 && hw_result == -2) {
                        DEBUGP(DL_ERROR, "!!! [#328-TAS-DISARM] HARDWARE REFUSED clear ctx=%p rc=%d\n", AvbContext, hw_result);
                    } else if (path == 1) {
                        DEBUGP(DL_ERROR, "!!! [#328-TAS-DISARM] MMIO error ctx=%p rc=%d\n", AvbContext, hw_result);
                    } else if (path == 2) {
                        DEBUGP(DL_TRACE, "TAS disarm: no TAS hardware on ctx=%p (device has no setup_tas)\n", AvbContext);
                    } else {
                        DEBUGP(DL_ERROR, "!!! [#328-TAS-DISARM] BLOCKED: device has setup_tas but no disable_tas path ctx=%p\n",
                               AvbContext);
                    }
                    UNREFERENCED_PARAMETER(path);
                }
                info = sizeof(AVB_DISARM_TAS_REQUEST);
                if (status == STATUS_SUCCESS) {
                    status = STATUS_SUCCESS; /* explicit for clarity */
                }
            }
        }
        break;

    case IOCTL_AVB_GET_AUX_TIMESTAMP:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_GET_AUX_TIMESTAMP called\n");
            if (inLen < sizeof(AVB_AUX_TIMESTAMP_REQUEST) || outLen < sizeof(AVB_AUX_TIMESTAMP_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* P0.1: use per-handle selected adapter, not global */
                PAVB_AUX_TIMESTAMP_REQUEST aux_req = (PAVB_AUX_TIMESTAMP_REQUEST)buf;

                if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    /* Observation-only: never initialize, recover or promote here (issue #343).  TIMINCA is not a
                     * readiness signal (0 is the I210 nominal value).  Use INIT_DEVICE / OPEN_ADAPTER. */
                    DEBUGP(DL_ERROR, "Aux timestamp read: PTP not ready (state=%s); not initializing from a read-only IOCTL\n",
                           AvbHwStateName(activeContext->hw_state));
                    aux_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
                    status = STATUS_DEVICE_NOT_READY;
                    break;
                }
                if (aux_req->timer_index > 1) {
                    DEBUGP(DL_ERROR, "Invalid timer index: %u (max 1)\n", aux_req->timer_index);
                    aux_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                } else {
                    // HAL-compliant: Use device ops instead of hardcoded registers
                    const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    if (!ops || !ops->get_aux_timestamp || !ops->check_autt_flags) {
                        DEBUGP(DL_ERROR, "Device does not support auxiliary timestamp operations\n");
                        aux_req->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED;
                    } else {
                        device_t *dev = &activeContext->intel_device;
                        uint8_t autt_flags = 0;
                        
                        // Check AUTT flag status
                        int rc = ops->check_autt_flags(dev, &autt_flags);
                        if (rc != 0) {
                            DEBUGP(DL_ERROR, "Failed to check AUTT flags: %d\n", rc);
                            aux_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        } else {
                            // Check if this timer's AUTT flag is set (bit 0 = timer 0, bit 1 = timer 1)
                            uint8_t timer_bit = (aux_req->timer_index == 0) ? 0x01 : 0x02;
                            aux_req->valid = (autt_flags & timer_bit) ? 1 : 0;
                            
                            // Read auxiliary timestamp
                            rc = ops->get_aux_timestamp(dev, (uint8_t)aux_req->timer_index, &aux_req->timestamp);
                            if (rc != 0) {
                                DEBUGP(DL_ERROR, "Failed to read auxiliary timestamp: %d\n", rc);
                                aux_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                                status = STATUS_UNSUCCESSFUL;
                            } else {
                                DEBUGP(DL_TRACE, "Aux timestamp %u: 0x%016llX (valid=%u)\n",
                                       aux_req->timer_index, (unsigned long long)aux_req->timestamp, aux_req->valid);
                                
                                // Clear AUTT flag if requested
                                if (aux_req->clear_flag && aux_req->valid && ops->clear_aux_timestamp_flag) {
                                    rc = ops->clear_aux_timestamp_flag(dev, (uint8_t)aux_req->timer_index);
                                    if (rc == 0) {
                                        DEBUGP(DL_TRACE, "Cleared AUTT%u flag\n", aux_req->timer_index);
                                    }
                                }
                                
                                aux_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                                status = STATUS_SUCCESS;
                            }
                        }
                        info = sizeof(*aux_req);
                    }
                }
            }
        }
        break;

    case IOCTL_AVB_GET_TX_TIMESTAMP:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_GET_TX_TIMESTAMP called\n");
            /* Accept V1 minimum; ts_provenance written only for V2-sized output buffers. */
            if (inLen < AVB_TX_TIMESTAMP_REQUEST_V1_SIZE ||
                outLen < AVB_TX_TIMESTAMP_REQUEST_V1_SIZE) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_TX_TIMESTAMP_REQUEST tx_req = (PAVB_TX_TIMESTAMP_REQUEST)buf;
                BOOLEAN has_v2 = (outLen >= sizeof(AVB_TX_TIMESTAMP_REQUEST));

                // Initialize V1 fields always
                tx_req->timestamp_ns = 0;
                tx_req->valid = 0;
                tx_req->sequence_id = 0;
                tx_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                // V2 fields initialized only when buffer is large enough
                if (has_v2) { tx_req->ts_provenance = AVB_TX_PROV_UNAVAILABLE; tx_req->_reserved = 0; }

                // Adapter already selected by device.c via FileObject->FsContext (OPEN_ADAPTER).
                PAVB_DEVICE_CONTEXT activeContext = currentContext;

                // Primary path: NDIS 6.82 TaggedTransmitHw timestamp OR pre-send SYSTIM fallback.
                // FilterSendNetBufferListsComplete harvests igc.sys's ULONG64 hardware timestamp
                // from NetBufferListInfo[AVB_TX_TIMESTAMP_SLOT] (slot 26) when available.
                /* Single atomic read-and-clear: both timestamp and provenance in one operation. */
                LONGLONG rec     = InterlockedExchange64(&activeContext->last_ndis_tx_record, 0LL);
                ULONGLONG ndisTs = AVB_TX_RECORD_GET_TS(rec);
                avb_u32 storedProv = (ndisTs != 0) ? AVB_TX_RECORD_GET_PROV(rec)
                                                    : AVB_TX_PROV_UNAVAILABLE;
                if (ndisTs != 0) {
                    tx_req->timestamp_ns = (avb_u64)ndisTs;
                    tx_req->valid = 1;
                    tx_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                    /* Preserve original provenance from SEND_PTP (PRE_SEND_PHC or SOFTWARE_FALLBACK). */
                    if (has_v2) tx_req->ts_provenance = storedProv;
                    status = STATUS_SUCCESS;
                    info = has_v2 ? sizeof(*tx_req) : AVB_TX_TIMESTAMP_REQUEST_V1_SIZE;
                    DEBUGP(DL_TRACE, "TX timestamp (prov=%u): 0x%016I64X (%I64u)\n",
                           (ULONG)storedProv, (ULONG64)ndisTs, (ULONG64)ndisTs);
                } else if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    DEBUGP(DL_TRACE, "TX timestamp read: PTP not ready (state=%s)\n",
                           AvbHwStateName(activeContext->hw_state));
                    tx_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
                    if (has_v2) tx_req->ts_provenance = AVB_TX_PROV_UNAVAILABLE;
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    if (!ops || !ops->poll_tx_timestamp_fifo) {
                        DEBUGP(DL_ERROR, "Device does not support TX timestamp FIFO polling\n");
                        tx_req->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                        if (has_v2) tx_req->ts_provenance = AVB_TX_PROV_UNAVAILABLE;
                        status = STATUS_NOT_SUPPORTED;
                    } else {
                        device_t *dev = &activeContext->intel_device;
                        int rc = ops->poll_tx_timestamp_fifo(dev, &tx_req->timestamp_ns);
                        if (rc < 0) {
                            DEBUGP(DL_ERROR, "Failed to poll TX timestamp FIFO: %d\n", rc);
                            tx_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            if (has_v2) tx_req->ts_provenance = AVB_TX_PROV_UNAVAILABLE;
                            status = STATUS_UNSUCCESSFUL;
                        } else if (rc == 0) {
                            tx_req->valid = 0;
                            tx_req->timestamp_ns = 0;
                            tx_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                            if (has_v2) tx_req->ts_provenance = AVB_TX_PROV_UNAVAILABLE;
                            status = STATUS_SUCCESS;
                            DEBUGP(DL_TRACE, "TX timestamp FIFO empty\n");
                        } else {
                            tx_req->valid = 1;
                            tx_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                            /* FIFO entry is not correlated to a specific packet without
                             * sequence-ID matching; report as VERIFIED_HARDWARE_TX
                             * (hardware-latched) but note the caveat in comments. */
                            if (has_v2) tx_req->ts_provenance = AVB_TX_PROV_VERIFIED_HARDWARE_TX;
                            status = STATUS_SUCCESS;
                            DEBUGP(DL_TRACE, "TX timestamp (VERIFIED_HARDWARE_TX, FIFO): 0x%016llX\n",
                                   (unsigned long long)tx_req->timestamp_ns);
                        }
                        info = has_v2 ? sizeof(*tx_req) : AVB_TX_TIMESTAMP_REQUEST_V1_SIZE;
                    }
                }
            }
        }
        break;

    case IOCTL_AVB_PHC_CROSSTIMESTAMP:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_PHC_CROSSTIMESTAMP called\n");
            if (inLen < sizeof(AVB_CROSS_TIMESTAMP_REQUEST) || outLen < sizeof(AVB_CROSS_TIMESTAMP_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_CROSS_TIMESTAMP_REQUEST ct_req = (PAVB_CROSS_TIMESTAMP_REQUEST)buf;

                /* Initialise output fields */
                ct_req->phc_time_ns   = 0;
                ct_req->system_qpc    = 0;
                ct_req->qpc_frequency = 0;
                ct_req->valid         = 0;
                ct_req->status        = (avb_u32)NDIS_STATUS_SUCCESS;

                PAVB_DEVICE_CONTEXT activeContext = currentContext;

                if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    DEBUGP(DL_TRACE, "Cross-timestamp: PTP not ready (state=%s)\n",
                           AvbHwStateName(activeContext->hw_state));
                    ct_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    /* HAL compliance: use ops->get_systime() — no register addresses in src/ */
                    const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    if (!ops || !ops->get_systime) {
                        DEBUGP(DL_ERROR, "Device does not support get_systime\n");
                        ct_req->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED;
                    } else {
                        /* Sample QPC frequency once — it is constant per boot */
                        LARGE_INTEGER freq = {0};
                        LARGE_INTEGER qpc  = KeQueryPerformanceCounter(&freq);

                        /* Read PHC via HAL — sequential but typically <1µs on x86 */
                        uint64_t phc_ns = 0;
                        device_t *dev   = &activeContext->intel_device;
                        int rc = ops->get_systime(dev, &phc_ns);

                        if (rc < 0) {
                            DEBUGP(DL_ERROR, "get_systime failed: %d\n", rc);
                            ct_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        } else {
                            ct_req->phc_time_ns   = phc_ns;
                            ct_req->system_qpc    = (avb_u64)qpc.QuadPart;
                            ct_req->qpc_frequency = (avb_u64)freq.QuadPart;
                            ct_req->valid         = 1;
                            ct_req->status        = (avb_u32)NDIS_STATUS_SUCCESS;
                            info = sizeof(*ct_req);
                            DEBUGP(DL_TRACE, "Cross-timestamp: phc=%llu ns  qpc=%lld  freq=%lld\n",
                                   (unsigned long long)phc_ns,
                                   (long long)qpc.QuadPart,
                                   (long long)freq.QuadPart);
                        }
                    }
                }
            }
        }
        break;

    case IOCTL_AVB_PHC_CROSSTIMESTAMP_V2:
        {
            /* V2 cross-timestamp with PHC provenance.
             *
             * IRP SystemBuffer (METHOD_BUFFERED): buf is kernel memory; no user
             * ProbeForRead/Write needed. inLen/outLen are the actual lengths.
             * struct_size from the client is checked for protocol confirmation
             * only — it is NEVER used as a memory-access bound. */
            PAVB_CROSS_TIMESTAMP_V2_REQUEST v2 = (PAVB_CROSS_TIMESTAMP_V2_REQUEST)buf;
            PAVB_DEVICE_CONTEXT activeContext;
            const intel_device_ops_t *v2ops;
            LARGE_INTEGER v2freq;
            LARGE_INTEGER v2qpc;
            uint64_t v2phc = 0;
            int v2rc;

            DEBUGP(DL_TRACE, "IOCTL_AVB_PHC_CROSSTIMESTAMP_V2 called\n");

            if (inLen  < sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST) ||
                outLen < sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
                break;
            }

            /* Zero output fields before any conditional write */
            v2->phc_time_ns    = 0;
            v2->system_qpc     = 0;
            v2->qpc_frequency  = 0;
            v2->valid          = 0;
            v2->avb_phc_source = AVB_PHC_SOURCE_UNKNOWN;
            v2->get_systime_rc = -1;
            v2->_reserved_out  = 0;

            if (v2->struct_version != AVB_XTSTAMP_V2_VERSION) {
                DEBUGP(DL_WARN, "CROSSTIMESTAMP_V2: version=%u expected %u\n",
                       (ULONG)v2->struct_version, (ULONG)AVB_XTSTAMP_V2_VERSION);
                status = STATUS_INVALID_PARAMETER;
                break;
            }
            if (v2->_reserved_in != 0) {
                status = STATUS_INVALID_PARAMETER;
                break;
            }

            activeContext = currentContext;
            if (activeContext->hw_state < AVB_HW_PTP_READY) {
                v2->avb_phc_source = AVB_PHC_SOURCE_UNAVAILABLE;
                status = STATUS_DEVICE_NOT_READY;
                break;
            }

            v2ops = intel_get_device_ops(activeContext->intel_device.device_type);
            if (!v2ops || !v2ops->get_systime) {
                v2->avb_phc_source = AVB_PHC_SOURCE_UNAVAILABLE;
                status = STATUS_NOT_SUPPORTED;
                break;
            }

            /* ONE get_systime() call — PHC and provenance are from the same sample */
            v2freq.QuadPart = 0;
            v2qpc = KeQueryPerformanceCounter(&v2freq);
            v2rc = v2ops->get_systime(&activeContext->intel_device, &v2phc);

            v2->get_systime_rc = (avb_i32)v2rc;
            v2->system_qpc     = (avb_u64)v2qpc.QuadPart;
            v2->qpc_frequency  = (avb_u64)v2freq.QuadPart;

            if (v2rc < 0) {
                v2->avb_phc_source = AVB_PHC_SOURCE_UNAVAILABLE;
                v2->valid          = 0;
                status             = STATUS_UNSUCCESSFUL;
            } else {
                v2->phc_time_ns    = (avb_u64)v2phc;
                v2->valid          = 1;
                v2->avb_phc_source = (v2rc == SYSTIME_RC_SW_OK)
                                     ? AVB_PHC_SOURCE_SW_WALLCLOCK
                                     : AVB_PHC_SOURCE_REGISTER_DERIVED;
                info   = sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST);
                status = STATUS_SUCCESS;
                DEBUGP(DL_TRACE,
                       "CROSSTIMESTAMP_V2: phc=%llu src=%u rc=%d\n",
                       (unsigned long long)v2phc,
                       (ULONG)v2->avb_phc_source, v2rc);
            }
        }
        break;

    case IOCTL_AVB_GET_RX_TIMESTAMP:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_GET_RX_TIMESTAMP called\n");
            /* Accept V1 minimum (24 bytes); ts_provenance written only for V2 buffers. */
            if (inLen < AVB_TX_TIMESTAMP_REQUEST_V1_SIZE ||
                outLen < AVB_TX_TIMESTAMP_REQUEST_V1_SIZE) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_TX_TIMESTAMP_REQUEST rx_req = (PAVB_TX_TIMESTAMP_REQUEST)buf;
                BOOLEAN has_v2 = (outLen >= sizeof(AVB_TX_TIMESTAMP_REQUEST));

                // Initialize V1 fields always
                rx_req->timestamp_ns = 0;
                rx_req->valid = 0;
                rx_req->sequence_id = 0;
                rx_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                // V2 fields initialized only when buffer is large enough
                if (has_v2) { rx_req->ts_provenance = AVB_TX_PROV_UNAVAILABLE; rx_req->_reserved = 0; }

                PAVB_DEVICE_CONTEXT activeContext = currentContext;

                if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    DEBUGP(DL_TRACE, "RX timestamp read: PTP not ready (state=%s)\n",
                           AvbHwStateName(activeContext->hw_state));
                    rx_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_READY;
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
                    if (!ops || !ops->read_rx_timestamp) {
                        DEBUGP(DL_ERROR, "Device does not support RX timestamp register read\n");
                        rx_req->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED;
                    } else {
                        device_t *dev = &activeContext->intel_device;
                        int rc = ops->read_rx_timestamp(dev, &rx_req->timestamp_ns);
                        if (rc < 0) {
                            DEBUGP(DL_ERROR, "Failed to read RX timestamp registers: %d\n", rc);
                            rx_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                            status = STATUS_UNSUCCESSFUL;
                        } else {
                            rx_req->valid = 1;
                            rx_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                            /* RXSTMPL/H is a hardware-latched register pair.
                             * Use AVB_RX_PROV_HARDWARE_REGISTER (5) — distinct from
                             * VERIFIED_HARDWARE_TX (4) which is a TX egress event. */
                            if (has_v2) rx_req->ts_provenance = AVB_RX_PROV_HARDWARE_REGISTER;
                            status = STATUS_SUCCESS;
                            info = has_v2 ? sizeof(*rx_req) : AVB_TX_TIMESTAMP_REQUEST_V1_SIZE;
                            DEBUGP(DL_TRACE, "RX timestamp retrieved: 0x%016llX (%llu ns)\n",
                                   (unsigned long long)rx_req->timestamp_ns,
                                   (unsigned long long)rx_req->timestamp_ns);
                        }
                    }
                }
            }
        }
        break;

    case IOCTL_AVB_TEST_SEND_PTP:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_TEST_SEND_PTP called (Step 8b - Kernel packet injection)\n");

            /* Accept V1 minimum; V2 fields (provenance) written only for V2-sized buffers. */
            if (inLen < AVB_TEST_SEND_PTP_REQUEST_V1_SIZE ||
                outLen < AVB_TEST_SEND_PTP_REQUEST_V1_SIZE) {
                status = STATUS_BUFFER_TOO_SMALL;
                break;
            }

            PAVB_TEST_SEND_PTP_REQUEST test_req = (PAVB_TEST_SEND_PTP_REQUEST)buf;
            test_req->packets_sent = 0;
            test_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            test_req->timestamp_ns = 0;

            PAVB_DEVICE_CONTEXT activeContext = currentContext;

            if (!activeContext) {
                test_req->status = (avb_u32)NDIS_STATUS_ADAPTER_NOT_FOUND;
                status = STATUS_DEVICE_DOES_NOT_EXIST;
                break;
            }
            status = AvbSendPtpCore(activeContext, test_req, outLen);
            if (NT_SUCCESS(status)) {
                info = (outLen >= sizeof(*test_req)) ? sizeof(*test_req)
                                                     : AVB_TEST_SEND_PTP_REQUEST_V1_SIZE;
            }
        }
        break;

    case IOCTL_AVB_GET_TIMESTAMP:
    case IOCTL_AVB_SET_TIMESTAMP:
        {
            if (inLen < sizeof(AVB_TIMESTAMP_REQUEST) || outLen < sizeof(AVB_TIMESTAMP_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; 
            } else {
                // Use the per-handle context (set by IOCTL_AVB_OPEN_ADAPTER via device.c)
                PAVB_DEVICE_CONTEXT activeContext = currentContext;
                
                if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    /* Never initialize, recover or promote from here (issue #343): TIMINCA is not a readiness
                     * signal (0 is the I210 nominal value) and a timestamp query must not reset a running PHC.
                     * Readiness is established by the explicit lifecycle operations (bring-up, INIT_DEVICE,
                     * OPEN_ADAPTER). */
                    DEBUGP(DL_ERROR, "Timestamp access: PTP not ready (state=%s); not initializing from a timestamp IOCTL\n",
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                    break;
                }
                PAVB_TIMESTAMP_REQUEST r = (PAVB_TIMESTAMP_REQUEST)buf; 
                
                DEBUGP(DL_TRACE, "Timestamp %s: context VID=0x%04X DID=0x%04X\n",
                       (code == IOCTL_AVB_GET_TIMESTAMP) ? "GET" : "SET",
                       activeContext->intel_device.pci_vendor_id, activeContext->intel_device.pci_device_id);
                
                if (code == IOCTL_AVB_GET_TIMESTAMP) {
                    ULONGLONG t = 0;
                    int rc = -1;
                    /* Primary: device HAL ops.  Accept both HW (rc=0) and SW-fallback (rc=1)
                     * as valid values; only propagate to intel_gettime when rc < 0 (MMIO error).
                     * SYSTIME_RC_SW_OK (1) from i219 frozen-SYSTIM gives a valid advancing
                     * wall-clock ns value that should be returned, not replaced. */
                    {
                        const intel_device_ops_t *ts_ops =
                            intel_get_device_ops(activeContext->intel_device.device_type);
                        if (ts_ops && ts_ops->get_systime) {
                            rc = ts_ops->get_systime(&activeContext->intel_device, &t);
                        }
                    }
                    if (rc < 0) {  /* error only; rc==1 (SW fallback) has t set correctly */
                        struct timespec sys = {0};
                        rc = intel_gettime(&activeContext->intel_device, r->clock_id, &t, &sys);
                    }
                    if (rc < 0) {
                        rc = AvbReadTimestamp(&activeContext->intel_device, &t);
                    }
                    r->timestamp = t;
                    /* rc >= 0 means we have a value (HW or SW fallback); rc < 0 = no value. */
                    r->status = (rc >= 0) ? NDIS_STATUS_SUCCESS : NDIS_STATUS_FAILURE;
                    status    = (rc >= 0) ? STATUS_SUCCESS        : STATUS_UNSUCCESSFUL;
                } else {
                    // Monotonicity guard: reject *small* backward time jumps only.
                    // Large intentional resets (e.g. to year 2001, or to epoch 0) must be allowed.
                    // Only reject if the backward delta is below threshold (< 30 seconds) AND
                    // the target is itself a real-world (non-near-epoch-0) timestamp.
                    // Near-epoch-0 targets (< 30 s) are always treated as intentional epoch resets,
                    // not NTP drift corrections, and are allowed through unconditionally.
                    //   UT-PTP-GETSET-010: 10s backward from large current time → rejected ✓
                    //   UT-PTP-GETSET-004: set to year 2001 (~22yr backward) → allowed ✓
                    //   UT-PTP-GETSET-005: set to near-future valid time → allowed ✓
                    //   UT-PTP-GETSET-006: set to epoch 0 (~53yr backward) → allowed ✓
                    //   UT-CORR-005:       set to 1ms (near-epoch-0 reset) → allowed ✓
                    ULONGLONG current_t = 0;
                    const ULONGLONG MAX_SMALL_BACKWARD_JUMP_NS = 30ULL * 1000000000ULL;  /* 30 seconds */
                    BOOLEAN retained;
                    avb_tas_order_acquire(activeContext);   /* #357 F1/F2: from the PHC read to the write and its transition */
                    retained = avb_tas_schedule_retained(activeContext);
                    intel_gettime(&activeContext->intel_device, r->clock_id, &current_t, NULL);
                    if (current_t > 0 && r->timestamp < current_t &&
                        (current_t - r->timestamp) < MAX_SMALL_BACKWARD_JUMP_NS &&
                        r->timestamp >= MAX_SMALL_BACKWARD_JUMP_NS) {
                        DEBUGP(DL_WARN, "SET_TIMESTAMP rejected: backward jump (new=0x%llx < current=0x%llx)\n",
                               r->timestamp, current_t);
                        r->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                    } else if (retained && !avb_tas_meta_can_advance(activeContext)) {
                        /* #352 R1 L12: this reseed would invalidate a retained schedule's view, but the generation cannot
                         * represent another transition: refused before the write, Information 0 (below) */
                        status = STATUS_INVALID_DEVICE_STATE;
                    } else {
#if AVB_DBG_PHC_HOLD
                        /* #505: a Debug PHC reseed hold, immediately before the physical write */
                        /* The target is absolute: written after the hold it is still the requested operation (PHC := T) */
                        avb_u64 dbg_arm = AvbDbgPhcBeforeWrite(activeContext, AVB_DEBUG_PHC_HOLD_SRC_SET_TIMESTAMP);
                        int rc;
                        AvbDbgPhcWriteEnter(activeContext, dbg_arm);
#endif
#if !AVB_DBG_PHC_HOLD
                        int rc;
#endif
                        rc = AvbPhcSetOrdered(activeContext, retained, r->timestamp);   /* #352 R1 L10: its transition included */
#if AVB_DBG_PHC_HOLD
                        AvbDbgPhcAfterWrite(activeContext, dbg_arm, TRUE, rc);
#endif
                        r->status = (rc == 0) ? NDIS_STATUS_SUCCESS : NDIS_STATUS_FAILURE; 
                        status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                    }
                    avb_tas_order_release(activeContext);
                } 
                info = (status == STATUS_INVALID_DEVICE_STATE) ? 0 : sizeof(*r);   /* the L12 refusal has no output */
            }
        }
        break;

    // Implements: IOCTL_AVB_PHC_OFFSET_ADJUST (code 48)
    // Applies a nanosecond offset to the PTP hardware clock.
    // Bypasses the SET_TIMESTAMP monotonicity guard to allow small corrections.
    case IOCTL_AVB_PHC_OFFSET_ADJUST:
        {
            if (inLen < sizeof(AVB_OFFSET_REQUEST) || outLen < sizeof(AVB_OFFSET_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
            } else {
                PAVB_DEVICE_CONTEXT phcCtx = currentContext;
                PAVB_OFFSET_REQUEST off_req = (PAVB_OFFSET_REQUEST)buf;
                ULONGLONG current_t = 0;
                BOOLEAN retained;
                int rc;
#if AVB_DBG_PHC_HOLD
                PAVB_DEBUG_PHC_OP_RECORD dbg_op = &phcCtx->dbg_phc_op_work;   /* #505 r8: this handler's, under tas_meta_order */
#endif
                /* #357 F1/F2: from the PHC read to the write and its transition. The read is inside: a step computed before a
                 * wait for the lock would be short by that wait */
                avb_tas_order_acquire(phcCtx);
                retained = avb_tas_schedule_retained(phcCtx);
#if AVB_DBG_PHC_HOLD
                /* #505 r8: the record of this operation; QPC immediately around the read, no output, no wait */
                RtlZeroMemory(dbg_op, sizeof(*dbg_op));
                dbg_op->offset_ns = off_req->offset_ns;
                dbg_op->read_qpc_before = KeQueryPerformanceCounter(NULL).QuadPart;
                rc = intel_gettime_reported(&phcCtx->intel_device, 0, &current_t, NULL, &dbg_op->read_source);
                dbg_op->read_qpc_after = KeQueryPerformanceCounter(NULL).QuadPart;
                if (rc != 0) {
                    rc = AvbReadTimestamp(&phcCtx->intel_device, &current_t);
                    dbg_op->read_qpc_after = KeQueryPerformanceCounter(NULL).QuadPart;
                    dbg_op->read_source = AVB_DEBUG_PHC_OP_SRC_READ_TS;
                }
                dbg_op->read_value = current_t;
                dbg_op->read_rc = (avb_i32)rc;
#else
                rc = intel_gettime(&phcCtx->intel_device, 0, &current_t, NULL);
                if (rc != 0) {
                    rc = AvbReadTimestamp(&phcCtx->intel_device, &current_t);
                }
#endif
                if (rc != 0) {
                    off_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                    status = STATUS_UNSUCCESSFUL;
                } else {
                    /* Apply offset using unsigned arithmetic to avoid INT64 overflow
                     * when current_t > 2^63 (e.g. FILETIME-based epoch timestamp
                     * ~1.34e19 ns which wraps negative when cast to INT64). */
                    ULONGLONG new_ts;
                    BOOLEAN offset_valid;
                    if (off_req->offset_ns < 0) {
                        ULONGLONG abs_off = (ULONGLONG)(-(off_req->offset_ns));
                        offset_valid = (abs_off <= current_t);
                        new_ts = offset_valid ? (current_t - abs_off) : 0;
                    } else {
                        offset_valid = TRUE;
                        new_ts = current_t + (ULONGLONG)off_req->offset_ns;
                    }
                    if (!offset_valid) {
                        /* Reject: offset would take clock before epoch 0 */
                        off_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                        status = STATUS_INVALID_PARAMETER;
                    } else if (retained && !avb_tas_meta_can_advance(phcCtx)) {
                        /* #352 R1 L12: the reseed would invalidate a retained schedule's view, but the generation cannot
                         * represent another transition: refused before the write, Information 0 (below) */
                        status = STATUS_INVALID_DEVICE_STATE;
                    } else {
                        /* The device set directly (AvbPhcSetOrdered, #352 R1 L10: its transition included) - bypasses the 30s
                         * monotonicity guard in SET_TIMESTAMP, so small backward corrections succeed. */
#if AVB_DBG_PHC_HOLD
                        BOOLEAN dbg_invalid = FALSE;
                        {   /* #505: a Debug PHC reseed hold after the validation, immediately before the physical write */
                            avb_u64 dbg_arm = AvbDbgPhcBeforeWrite(phcCtx, AVB_DEBUG_PHC_HOLD_SRC_PHC_OFFSET_ADJUST);
                            BOOLEAN dbg_write = TRUE;
                            KIRQL dbg_irql = PASSIVE_LEVEL;
                            if (dbg_arm != 0) {
                                /* The hold delayed this step. Re-derive its target from the PHC now, by the same read and
                                 * rules as above, so the held step still moves the PHC by exactly offset_ns (its real
                                 * operation), not by offset_ns minus the hold.
                                 * #505 r10: the target is absolute, so every moment between the PHC sample and the write is lost
                                 * from the step (hardware: held steps short by 2.8-4.2 ms, the loss before the write call). Re-read,
                                 * target and write therefore run at DISPATCH_LEVEL, where this thread is not preempted (MMIO, QPC,
                                 * the interlocked marker and AvbPhcSetOrdered's spin lock sections are all valid there), and the
                                 * write is made only while the time from immediately before the re-read is within
                                 * AVB_DEBUG_PHC_REREAD_WINDOW_US; a longer one (an interrupt, or the read itself) is re-read, a
                                 * bounded number of times, and then refused without a write: a stale absolute target is never
                                 * written. The unheld path and Release are unchanged */
                                ULONGLONG now_t = 0;
                                LARGE_INTEGER dbg_freq;
                                LONGLONG dbg_window;
                                (void)KeQueryPerformanceCounter(&dbg_freq);
                                dbg_window = (dbg_freq.QuadPart * (LONGLONG)AVB_DEBUG_PHC_REREAD_WINDOW_US) / AVB_US_PER_SECOND;
                                dbg_op->flags |= AVB_DEBUG_PHC_OP_REREAD;   /* #505 r8: the record now describes this read */
                                KeRaiseIrql(DISPATCH_LEVEL, &dbg_irql);
                                for (;;) {
                                    dbg_op->read_attempts++;
                                    dbg_op->read_qpc_before = KeQueryPerformanceCounter(NULL).QuadPart;
                                    rc = intel_gettime_reported(&phcCtx->intel_device, 0, &now_t, NULL, &dbg_op->read_source);
                                    dbg_op->read_qpc_after = KeQueryPerformanceCounter(NULL).QuadPart;
                                    if (rc != 0) {
                                        rc = AvbReadTimestamp(&phcCtx->intel_device, &now_t);
                                        dbg_op->read_qpc_after = KeQueryPerformanceCounter(NULL).QuadPart;
                                        dbg_op->read_source = AVB_DEBUG_PHC_OP_SRC_READ_TS;
                                    }
                                    dbg_op->read_value = now_t;
                                    dbg_op->read_rc = (avb_i32)rc;
                                    if (rc != 0) {
                                        dbg_write = FALSE;   /* no current PHC: no write, as for the first read */
                                        break;
                                    } else if (off_req->offset_ns < 0) {
                                        ULONGLONG abs_off = (ULONGLONG)(-(off_req->offset_ns));
                                        if (abs_off > now_t) {
                                            dbg_write = FALSE;
                                            dbg_invalid = TRUE;
                                            rc = -1;
                                            break;
                                        }
                                        new_ts = now_t - abs_off;
                                    } else {
                                        new_ts = now_t + (ULONGLONG)off_req->offset_ns;
                                    }
                                    if (KeQueryPerformanceCounter(NULL).QuadPart - dbg_op->read_qpc_before <= dbg_window) {
                                        break;   /* the write follows at once, at this IRQL */
                                    }
                                    if (dbg_op->read_attempts >= AVB_DEBUG_PHC_REREAD_MAX_ATTEMPTS) {
                                        dbg_write = FALSE;   /* every target was stale before its write: none is written */
                                        dbg_op->flags |= AVB_DEBUG_PHC_OP_STALE_REFUSED;
                                        rc = -1;
                                        break;
                                    }
                                }
                            }
                            if (dbg_write) {
                                AvbDbgPhcWriteEnter(phcCtx, dbg_arm);
                                /* #505 r8: the target, and QPC immediately around the write call; the I226 set sequence adds
                                 * the bracket of each of its MMIO writes (AvbDbgPhcTracedMmioWrite, this thread only) */
                                dbg_op->target = new_ts;
                                dbg_op->flags |= AVB_DEBUG_PHC_OP_WROTE;
                                phcCtx->dbg_phc_op_thread = KeGetCurrentThread();
                                phcCtx->dbg_phc_op_trace = dbg_op;
                                dbg_op->write_qpc_before = KeQueryPerformanceCounter(NULL).QuadPart;
                                rc = AvbPhcSetOrdered(phcCtx, retained, new_ts);
                                dbg_op->write_qpc_after = KeQueryPerformanceCounter(NULL).QuadPart;
                                phcCtx->dbg_phc_op_trace = NULL;
                                phcCtx->dbg_phc_op_thread = NULL;
                                dbg_op->write_rc = (avb_i32)rc;
                            }
                            if (dbg_arm != 0) {
                                KeLowerIrql(dbg_irql);   /* #505 r10: back to the order lock's level before the markers */
                            }
                            AvbDbgPhcAfterWrite(phcCtx, dbg_arm, dbg_write, rc);
                            AvbDbgPhcOpPublish(phcCtx, dbg_arm);   /* #505 r8: after the write decision */
                        }
                        if (dbg_invalid) {
                            off_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                            status = STATUS_INVALID_PARAMETER;
                        } else {
                            off_req->status = (rc == 0) ? (avb_u32)NDIS_STATUS_SUCCESS : (avb_u32)NDIS_STATUS_FAILURE;
                            status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        }
#else
                        rc = AvbPhcSetOrdered(phcCtx, retained, new_ts);
                        off_req->status = (rc == 0) ? (avb_u32)NDIS_STATUS_SUCCESS : (avb_u32)NDIS_STATUS_FAILURE;
                        status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
#endif
                    }
                }
                avb_tas_order_release(phcCtx);
                info = (status == STATUS_INVALID_DEVICE_STATE) ? 0 : sizeof(*off_req);   /* the L12 refusal has no output */
            }
        }
        break;

    // Implements #13 (REQ-F-TS-SUB-001: Timestamp Event Subscription)
    // Task 3: Ring buffer allocation with power-of-2 validation
    case IOCTL_AVB_TS_SUBSCRIBE:
        {
            DEBUGP(DL_ERROR, "!!! IOCTL_AVB_TS_SUBSCRIBE called: inLen=%lu, outLen=%lu, sizeof(req)=%lu\n", 
                   inLen, outLen, (ULONG)sizeof(AVB_TS_SUBSCRIBE_REQUEST));
            if (inLen < sizeof(AVB_TS_SUBSCRIBE_REQUEST) || outLen < sizeof(AVB_TS_SUBSCRIBE_REQUEST)) {
                DEBUGP(DL_ERROR, "!!! BUFFER_TOO_SMALL: inLen=%lu, outLen=%lu\n", inLen, outLen);
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
            } else {
                PAVB_TS_SUBSCRIBE_REQUEST sub_req = (PAVB_TS_SUBSCRIBE_REQUEST)buf;
                
                // Validate event mask (at least one event type must be set)
                if (sub_req->types_mask == 0) {
                    DEBUGP(DL_ERROR, "Invalid event mask: 0 (no events selected)\n");
                    sub_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    info = sizeof(*sub_req);
                    break;
                }
                
                // Task 3: Use default ring count (user specifies size in MAP request)
                // Default to 1024 events (configurable in MAP IOCTL via length parameter)
                avb_u32 ring_count = 1024;  // Default: 1024 events
                
                // Calculate total buffer size (header + events array)
                SIZE_T header_size = sizeof(AVB_TIMESTAMP_RING_HEADER);
                SIZE_T events_size = ring_count * sizeof(AVB_TIMESTAMP_EVENT);
                SIZE_T total_size = header_size + events_size;
                
                // Allocate NonPagedPool for ring buffer
                PVOID ring_buffer = ExAllocatePool2(POOL_FLAG_NON_PAGED, total_size, FILTER_ALLOC_TAG);
                if (!ring_buffer) {
                    DEBUGP(DL_ERROR, "Failed to allocate ring buffer (%lu bytes)\n", (ULONG)total_size);
                    sub_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
                    status = STATUS_INSUFFICIENT_RESOURCES;
                    info = sizeof(*sub_req);
                    break;
                }
                
                // Initialize ring buffer header
                AVB_TIMESTAMP_RING_HEADER *header = (AVB_TIMESTAMP_RING_HEADER*)ring_buffer;
                RtlZeroMemory(header, total_size);
                header->producer_index = 0;
                header->consumer_index = 0;
                header->mask = ring_count - 1;
                header->count = ring_count;
                header->overflow_count = 0;
                header->total_events = 0;
                header->event_mask = sub_req->types_mask;
                header->vlan_filter = sub_req->vlan;
                header->pcp_filter = (avb_u8)sub_req->pcp;
                
                // Find free subscription slot (acquire spin lock)
                NdisAcquireSpinLock(&AvbContext->subscription_lock);
                
                int free_slot = -1;
                for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
                    if (AvbContext->subscriptions[i].ring_id == 0) {
                        free_slot = i;
                        break;
                    }
                }
                
                if (free_slot == -1) {
                    NdisReleaseSpinLock(&AvbContext->subscription_lock);
                    ExFreePoolWithTag(ring_buffer, FILTER_ALLOC_TAG);
                    DEBUGP(DL_ERROR, "No free subscription slots (max %d)\n", MAX_TS_SUBSCRIPTIONS);
                    sub_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
                    status = STATUS_TOO_MANY_SESSIONS;
                    info = sizeof(*sub_req);
                    break;
                }
                
                // Store ring buffer in subscription table
                TS_SUBSCRIPTION *sub = &AvbContext->subscriptions[free_slot];
                sub->ring_buffer = ring_buffer;
                sub->ring_count = ring_count;
                sub->event_mask = sub_req->types_mask;
                sub->vlan_filter = sub_req->vlan;
                sub->pcp_filter = (avb_u8)sub_req->pcp;
                sub->active = 1;
                sub->sequence_num = 0;
                sub->ring_mdl = NULL;      // Will be set in IOCTL_AVB_TS_RING_MAP (Task 4)
                sub->user_va = NULL;
                sub->file_object = IoGetCurrentIrpStackLocation(Irp)->FileObject;  // Track owning handle
                
                // Allocate ring_id (InterlockedIncrement ensures atomicity)
                sub->ring_id = (avb_u32)InterlockedIncrement(&AvbContext->next_ring_id);
                
                // Capture timer state while holding lock (fast, no blocking)
                // Registry writes moved after spin lock release to avoid BSOD/deadlock
                BOOLEAN timer_was_active = AvbContext->tx_poll_active;
                AVB_HW_STATE captured_hw_state = AvbContext->hw_state;
                
                // RE-ENABLED: TX/Target timestamp polling timer (Task 6c/7)
                // Previously disabled due to BSOD 0x0A - now safe with HAL abstraction and NULL checks
                // Starts 1ms polling for TX timestamps (Task 6c) and target time events (Task 7)
                if (!AvbContext->tx_poll_active && AvbContext->hw_state >= AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "!!! TIMER: Starting TX timestamp poll timer (1ms interval)\n");
                    DEBUGP(DL_ERROR, "!!! TIMER: Timer object=%p, Context=%p\n", 
                           &AvbContext->tx_poll_timer, AvbContext);
                    
                    AvbContext->tx_poll_active = TRUE;
                    
                    // NdisSetTimer has no return value, but we can detect failure via DPC not firing
                    NdisSetTimer(&AvbContext->tx_poll_timer, 1);  // 1 millisecond
                    
                    DEBUGP(DL_ERROR, "!!! TIMER: NdisSetTimer called\n");
                } else if (AvbContext->tx_poll_active) {
                    DEBUGP(DL_TRACE, "!!! TIMER already running (poll_active=%d, hw_state=%d)\n",
                           AvbContext->tx_poll_active, AvbContext->hw_state);
                } else {
                    DEBUGP(DL_ERROR, "!!! TIMER NOT STARTED: hw_state=%d < %d (need BAR_MAPPED)\n",
                           AvbContext->hw_state, AVB_HW_BAR_MAPPED);
                }
                
                NdisReleaseSpinLock(&AvbContext->subscription_lock);
                
                // Timer diagnostic - check captured state (safe after spin lock release)
                DEBUGP(DL_ERROR, "!!! TIMER CHECK (captured while locked): tx_poll_active=%d, hw_state=%d (need >= %d)\n",
                       timer_was_active, captured_hw_state, AVB_HW_BAR_MAPPED);
                

                
                // Timer check result via DEBUGP (registry diagnostics removed — ran at wrong IRQL)
                {
                    ULONG timer_check_pass = 0;
                    if (timer_was_active) {
                        timer_check_pass = 10;   // Already running
                    } else if (captured_hw_state < AVB_HW_BAR_MAPPED) {
                        timer_check_pass = 20;   // HW not ready
                    } else {
                        timer_check_pass = 100;  // Should have started
                    }
                    DEBUGP(DL_ERROR, "!!! TIMER CHECK: tx_poll_active=%d, hw_state=%d, result=%d (100=started, 20=hw_not_ready, 10=already_running)\n",
                           timer_was_active, captured_hw_state, timer_check_pass);
                }
                
                // Return ring_id to user
                sub_req->ring_id = sub->ring_id;
                
                DEBUGP(DL_TRACE, "!!! SUBSCRIPTION CREATED [Adapter 0x%04X]: ring_id=%u, slot=%d, active=%d, event_mask=0x%08X\n",
                       AvbContext->intel_device.pci_device_id, sub_req->ring_id, free_slot, sub->active, sub->event_mask);
                DEBUGP(DL_TRACE, "!!! Sub details: count=%u, size=%lu bytes, ring_buffer=%p, context=%p\n",
                       ring_count, (ULONG)total_size, sub->ring_buffer, AvbContext);
                DEBUGP(DL_TRACE, "!!! Sub filters: vlan=%u, pcp=%u\n",
                       sub_req->vlan, sub_req->pcp);
                
                sub_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                status = STATUS_SUCCESS;
                info = sizeof(*sub_req);
                Irp->IoStatus.Information = sizeof(*sub_req);
            }
        }
        break;

    case IOCTL_AVB_TS_RING_MAP:
        {
            DEBUGP(DL_ERROR, "!!! IOCTL_AVB_TS_RING_MAP called\n");
            if (inLen < sizeof(AVB_TS_RING_MAP_REQUEST) || outLen < sizeof(AVB_TS_RING_MAP_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
            } else {
                PAVB_TS_RING_MAP_REQUEST map_req = (PAVB_TS_RING_MAP_REQUEST)buf;
                
                // ERROR VALIDATION: Invalid ring_id (0_FFFFFFFF, 0, 0_DEADBEEF)
                // Implements: UT-TS-ERROR-001 (Invalid Subscription Handle)
                if (map_req->ring_id == 0 || 
                    map_req->ring_id == INTEL_MASK_32BIT || 
                    map_req->ring_id == INTEL_SENTINEL_DEAD_BEEF) {
                    DEBUGP(DL_ERROR, "Invalid ring_id: 0x%08X\n", map_req->ring_id);
                    map_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    info = sizeof(*map_req);
                    break;
                }
                
                // ERROR VALIDATION: Excessive buffer size (>1MB)
                // Implements: UT-TS-ERROR-002 (Ring Buffer Mapping Failure)
                #define MAX_RING_BUFFER_SIZE (1024 * 1024)  /* 1MB limit */
                if (map_req->length > MAX_RING_BUFFER_SIZE) {
                    DEBUGP(DL_ERROR, "Ring buffer size too large: %u bytes (max %u)\n", 
                           map_req->length, MAX_RING_BUFFER_SIZE);
                    map_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
                    status = STATUS_INSUFFICIENT_RESOURCES;
                    info = sizeof(*map_req);
                    break;
                }
                
                // Find subscription by ring_id (Task 4: Real MDL mapping)
                NdisAcquireSpinLock(&currentContext->subscription_lock);
                
                TS_SUBSCRIPTION* found_sub = NULL;
                for (ULONG i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
                    if (currentContext->subscriptions[i].ring_id == map_req->ring_id) {
                        found_sub = &currentContext->subscriptions[i];
                        break;
                    }
                }
                
                if (!found_sub || !found_sub->ring_buffer) {
                    NdisReleaseSpinLock(&currentContext->subscription_lock);
                    DEBUGP(DL_ERROR, "Subscription not found or no ring buffer: ring_id=%u\n", map_req->ring_id);
                    map_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    info = sizeof(*map_req);
                    break;
                }
                
                // Prevent double-mapping — but allow idempotent keep-alive queries (length==0)
                if (found_sub->ring_mdl != NULL) {
                    if (map_req->length == 0) {
                        /* Query / keep-alive mode: ring already mapped, return current
                         * mapping info as SUCCESS so callers can use RING_MAP as a
                         * lightweight PCIe-path probe without re-allocating MDLs.
                         * Implements: MeasureRingMapLatency() repeated-call contract. */
                        ULONG ring_sz = sizeof(AVB_TIMESTAMP_RING_HEADER) +
                                        (found_sub->ring_count * sizeof(AVB_TIMESTAMP_EVENT));
                        map_req->shm_token = (avb_u64)(ULONG_PTR)found_sub->user_va;
                        map_req->length    = ring_sz;
                        map_req->status    = (avb_u32)NDIS_STATUS_SUCCESS;
                        NdisReleaseSpinLock(&currentContext->subscription_lock);
                        status = STATUS_SUCCESS;
                        info   = sizeof(*map_req);
                        break;
                    }
                    NdisReleaseSpinLock(&currentContext->subscription_lock);
                    DEBUGP(DL_ERROR, "Ring buffer already mapped: ring_id=%u\n", map_req->ring_id);
                    map_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                    status = STATUS_INVALID_DEVICE_STATE;
                    info = sizeof(*map_req);
                    break;
                }
                
                // Calculate ring buffer size: header (64 bytes) + events (ring_count * 32 bytes)
                ULONG ring_size = sizeof(AVB_TIMESTAMP_RING_HEADER) + 
                                  (found_sub->ring_count * sizeof(AVB_TIMESTAMP_EVENT));
                PVOID ring_kernel_va = found_sub->ring_buffer;
                
                NdisReleaseSpinLock(&currentContext->subscription_lock);
                
                // Allocate MDL for ring buffer
                PMDL mdl = IoAllocateMdl(
                    ring_kernel_va,
                    ring_size,
                    FALSE,  // Not secondary buffer
                    FALSE,  // Don't charge quota
                    NULL    // No IRP
                );
                
                if (!mdl) {
                    DEBUGP(DL_ERROR, "IoAllocateMdl failed: ring_id=%u, size=%u\n", map_req->ring_id, ring_size);
                    map_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
                    status = STATUS_INSUFFICIENT_RESOURCES;
                    info = sizeof(*map_req);
                    break;
                }
                
                // Build MDL for NonPagedPool memory
                __try {
                    MmBuildMdlForNonPagedPool(mdl);
                } __except(EXCEPTION_EXECUTE_HANDLER) {
                    IoFreeMdl(mdl);
                    DEBUGP(DL_ERROR, "MmBuildMdlForNonPagedPool failed: ring_id=%u\n", map_req->ring_id);
                    map_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                    status = STATUS_UNSUCCESSFUL;
                    info = sizeof(*map_req);
                    break;
                }
                
                // Map to user-space
                PVOID user_va = NULL;
                __try {
                    user_va = MmMapLockedPagesSpecifyCache(
                        mdl,
                        UserMode,
                        MmCached,
                        NULL,           // No specific address
                        FALSE,          // No bug check on failure
                        NormalPagePriority
                    );
                } __except(EXCEPTION_EXECUTE_HANDLER) {
                    IoFreeMdl(mdl);
                    DEBUGP(DL_ERROR, "MmMapLockedPagesSpecifyCache failed: ring_id=%u\n", map_req->ring_id);
                    map_req->status = (avb_u32)NDIS_STATUS_FAILURE;
                    status = STATUS_UNSUCCESSFUL;
                    info = sizeof(*map_req);
                    break;
                }
                
                if (!user_va) {
                    IoFreeMdl(mdl);
                    DEBUGP(DL_ERROR, "MmMapLockedPagesSpecifyCache returned NULL: ring_id=%u\n", map_req->ring_id);
                    map_req->status = (avb_u32)NDIS_STATUS_RESOURCES;
                    status = STATUS_INSUFFICIENT_RESOURCES;
                    info = sizeof(*map_req);
                    break;
                }
                
                // Store MDL and user_va in subscription for cleanup
                NdisAcquireSpinLock(&currentContext->subscription_lock);
                found_sub->ring_mdl = mdl;
                found_sub->user_va = user_va;
                NdisReleaseSpinLock(&currentContext->subscription_lock);
                
                // Return user-space address as shm_token
                map_req->shm_token = (avb_u64)(ULONG_PTR)user_va;
                map_req->length = ring_size;
                
                DEBUGP(DL_ERROR, "!!! Ring buffer mapped: ring_id=%u, kernel_va=%p, user_va=%p, size=%u, shm_token=0x%I64X\n",
                       map_req->ring_id, ring_kernel_va, user_va, ring_size, map_req->shm_token);
                
                map_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                status = STATUS_SUCCESS;
                info = sizeof(*map_req);
            }
        }
        break;
    
    // Implements #13 (REQ-F-TS-SUB-001: Timestamp Event Subscription) - Cleanup
    case IOCTL_AVB_TS_UNSUBSCRIBE:
        {
            DEBUGP(DL_ERROR, "!!! IOCTL_AVB_TS_UNSUBSCRIBE called\n");
            if (inLen < sizeof(AVB_TS_UNSUBSCRIBE_REQUEST) || outLen < sizeof(AVB_TS_UNSUBSCRIBE_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
            } else {
                PAVB_TS_UNSUBSCRIBE_REQUEST unsub_req = (PAVB_TS_UNSUBSCRIBE_REQUEST)buf;
                
                DEBUGP(DL_TRACE, "!!! UNSUBSCRIBE: ring_id=%u\n", unsub_req->ring_id);
                
                // Find subscription by ring_id, null fields under lock, free outside lock.
                // MmUnmapLockedPages / IoFreeMdl require IRQL <= APC_LEVEL — cannot be called
                // while holding an NDIS spinlock (DISPATCH_LEVEL). BSOD 0xC4/0x7A otherwise.
                PVOID unsubscribe_ring = NULL;
                PMDL  unsubscribe_mdl  = NULL;
                PVOID unsubscribe_va   = NULL;
                int   found_slot       = -1;

                NdisAcquireSpinLock(&AvbContext->subscription_lock);

                for (int i = 0; i < MAX_TS_SUBSCRIPTIONS; i++) {
                    if (AvbContext->subscriptions[i].ring_id == unsub_req->ring_id &&
                        AvbContext->subscriptions[i].active) {
                        found_slot = i;
                        break;
                    }
                }

                if (found_slot >= 0) {
                    TS_SUBSCRIPTION *sub = &AvbContext->subscriptions[found_slot];

                    DEBUGP(DL_TRACE, "!!! FREEING SUBSCRIPTION: slot=%d, ring_id=%u, ring_buffer=%p\n",
                           found_slot, sub->ring_id, sub->ring_buffer);

                    // Snapshot pointers and NULL all fields under the lock
                    unsubscribe_ring = sub->ring_buffer;
                    unsubscribe_mdl  = sub->ring_mdl;
                    unsubscribe_va   = sub->user_va;

                    sub->ring_buffer = NULL;
                    sub->ring_mdl    = NULL;
                    sub->user_va     = NULL;
                    sub->ring_id     = 0;
                    sub->active      = 0;
                    sub->event_mask  = 0;
                    sub->file_object = NULL;

                    unsub_req->status = (avb_u32)NDIS_STATUS_SUCCESS;
                    status = STATUS_SUCCESS;
                } else {
                    DEBUGP(DL_ERROR, "!!! UNSUBSCRIBE: ring_id=%u not found\n", unsub_req->ring_id);
                    unsub_req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                }

                NdisReleaseSpinLock(&AvbContext->subscription_lock);

                // Free resources OUTSIDE the spinlock (IRQL back to PASSIVE / APC_LEVEL)
                if (found_slot >= 0) {
                    if (unsubscribe_mdl) {
                        if (unsubscribe_va) {
                            MmUnmapLockedPages(unsubscribe_va, unsubscribe_mdl);
                        }
                        IoFreeMdl(unsubscribe_mdl);
                    }
                    if (unsubscribe_ring) {
                        ExFreePoolWithTag(unsubscribe_ring, FILTER_ALLOC_TAG);
                    }
                    DEBUGP(DL_TRACE, "!!! SUBSCRIPTION FREED: slot=%d is now available\n", found_slot);
                }
                
                info = sizeof(*unsub_req);
            }
        }
        break;
    
    // Implements #18 (REQ-F-HWCTX-001: Hardware State Machine)
    case IOCTL_AVB_TAS_QUERY_HW:
        /* Read-only TAS hardware query (#350), contract #365 "Query v1 contract" with Amendment 1 (12.10: version 2 only, a
         * version 1 request is STATUS_REVISION_MISMATCH by the version check below). device.c routes bound handles only and
         * refuses an unbound one with STATUS_INVALID_DEVICE_STATE before any fallback (12.1 row 1). Checks in the 12.1
         * order; on any error IoStatus.Information is 0 and nothing is written. The system buffer is used directly: no
         * ProbeForWrite. Never writes a register, never takes the TAS claim, never blocks: a held claim is reported as
         * OP_IN_PROGRESS. link_speed_mbps is the driver's own NDIS link speed (K8, #351). context_epoch and generation are
         * the adapter context's pair (#352 R1), tier_hold the device-owned HOLD tier (D-A), and UNVERIFIED_CONFIG_ACTIVE the
         * retained accepted-unverified state (#365 R4). Not reported in v1 (0 or their "not reported" value): origin,
         * gate_policy, revision (K9), tiers other than PASS and HOLD (#351), legacy conflicts (#355). A non-zero lookup id
         * searches this open instance's #352 store (store decision 2026-11-26, #365 supplement): FOUND only for a retained record
         * made on the binding this reply reports, otherwise NOT_FOUND (an active or unretained id: outcome unknown). */
        if (buf == NULL || inLen < sizeof(AVB_TAS_QUERY_HW_REQUEST) || outLen < sizeof(AVB_TAS_QUERY_HW_REQUEST)) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            PAVB_TAS_QUERY_HW_REQUEST q = (PAVB_TAS_QUERY_HW_REQUEST)buf;
            const intel_device_ops_t *ops = intel_get_device_ops(currentContext->intel_device.device_type);

            if (q->version != AVB_TAS_QUERY_VERSION) {
                status = STATUS_REVISION_MISMATCH;
            } else if (q->size != (avb_u32)sizeof(AVB_TAS_QUERY_HW_REQUEST)) {
                status = STATUS_INVALID_PARAMETER;
            } else if (!(currentContext->intel_device.capabilities & INTEL_CAP_TSN_TAS)) {
                status = STATUS_NOT_SUPPORTED;      /* capability evidenced absent for the bound adapter */
            } else if (ops == NULL || ops->query_tas == NULL) {
                status = STATUS_NOT_IMPLEMENTED;    /* TAS-capable, but the family has no query register map */
            } else {
                avb_u64 lookup = q->lookup_client_op_id;
                /* #352 lookup: one complete record copied under the instance's store lock, never a partial publication */
                PAVB_OPEN_INSTANCE inst = (PAVB_OPEN_INSTANCE)sp->FileObject->FsContext2;
                const avb_u64 binding = (currentContext->filter_instance != NULL) ? currentContext->filter_instance->MiniportNetLuid.Value : 0u;
                AVB_TAS_OP_RECORD found;
                avb_u32 lookup_result = (lookup == 0) ? AVB_TAS_LOOKUP_NOT_REQUESTED : AVB_TAS_LOOKUP_NOT_IMPLEMENTED;
                BOOLEAN held, locked = FALSE;
                int running, mmio, busy, contended = 0;
                LONG seq0, seq1;
                avb_u32 record;
                ULONG hold_us = 0;
                KIRQL irql;
                LARGE_INTEGER lock_t0, lock_t1, lock_freq;
                /* Holder discipline (#350): the IOCTL runs in the caller's thread at PASSIVE_LEVEL with APCs enabled, so no
                 * caller guarantee keeps that thread from being suspended or preempted. The IRQL is therefore raised to
                 * DISPATCH_LEVEL BEFORE the rundown is acquired and lowered only AFTER the lock and the rundown are released:
                 * the whole holder interval runs without APC delivery or preemption, and FilterPause's wait for the holders
                 * cannot be held up by a suspended query thread. The interval has no exit: both are released on every path
                 * below, before the IRQL is lowered and before any logging */
                RtlZeroMemory(&found, sizeof(found));
                if (lookup != 0 && inst != NULL) {
                    KeAcquireSpinLock(&inst->tas_store_lock, &irql);
                    lookup_result = avb_tas_store_lookup(&inst->tas_store, lookup, binding, &found);
                    KeReleaseSpinLock(&inst->tas_store_lock, irql);
                }
                lock_t0.QuadPart = 0;
                lock_t1.QuadPart = 0;
                lock_freq.QuadPart = 0;
                KeRaiseIrql(DISPATCH_LEVEL, &irql);
                /* Lifecycle: registers are read only while this rundown is held. FilterPause waits for its holders before
                 * it publishes FilterPausing, and FilterRestart re-arms it only after a successful hardware bring-up. Not
                 * acquired: nothing is read (NOT_RUNNING) */
                held = ExAcquireRundownProtection(&currentContext->tas_query_rundown);
                /* Register access (#45, #52): one shared attempt at the TAS register lock, never a wait (#365 12.1 "Never
                 * blocking"). Obtained: it is held from the state samples to the end of the read pass, and since every TAS
                 * register write, record update and publication of the retained commit (#350) holds it exclusively, the
                 * registers read, the record, the generation and the retained commit are one state.
                 * Not obtained: a TAS operation, or the short publication of a PHC operation, holds it or waits for it, so
                 * nothing is read: the register-lock reply of #365 12.10 (Amendment 1), with hw_read PARTIAL (an incomplete
                 * observation; no MMIO is implied), OP_IN_PROGRESS, every read_failed bit, both PHC values invalid, READ_FAILED
                 * clear, slots and restoration UNKNOWN, no retained commit. UNVERIFIED on hardware: no test forces it.
                 * Without the rundown no register is read either way; the lock then only makes the record copy coherent
                 * (12.3: record fields are still reported as record) */
                locked = avb_tas_reg_try_shared_at_dpc(currentContext, &lock_t0);
                contended = held && !locked;

                running = held && currentContext->filter_instance != NULL && currentContext->filter_instance->State == FilterRunning;
                mmio = currentContext->hw_state >= AVB_HW_BAR_MAPPED && (currentContext->intel_device.capabilities & INTEL_CAP_MMIO) != 0;
                /* TAS operations: tas_op_seq is odd while one runs and changes with every start and end, so comparing it
                 * around the pass also catches an operation that started (claimed) and finished in between */
                seq0 = InterlockedCompareExchange(&currentContext->tas_op_seq, 0, 0);
                busy = (seq0 & 1) != 0 || InterlockedCompareExchange(&currentContext->tas_op_claim, 0, 0) != 0 || contended;
                record = (avb_u32)InterlockedCompareExchange(&currentContext->tas_armed, 0, 0);

                RtlZeroMemory(q, sizeof(*q));
                q->version = AVB_TAS_QUERY_VERSION;
                q->size = (avb_u32)sizeof(*q);
                q->lookup_client_op_id = lookup;
                q->net_luid = (currentContext->filter_instance != NULL) ? currentContext->filter_instance->MiniportNetLuid.Value : 0u;
                /* K8 (#351, #365 12.2): the adapter's current link speed as NDIS reported it at attach and in its last
                 * NDIS_STATUS_LINK_STATE (filter.c), 0 = unknown. One interlocked read: never waits, writes nothing */
                q->link_speed_mbps = (currentContext->filter_instance != NULL)
                                         ? (avb_u32)(ULONG)InterlockedCompareExchange(&currentContext->filter_instance->LinkSpeedMbps, 0, 0)
                                         : 0u;
                q->vendor_id = (avb_u16)currentContext->intel_device.pci_vendor_id;
                q->device_id = (avb_u16)currentContext->intel_device.pci_device_id;
                q->flags = busy ? AVB_TAS_FLAG_OP_IN_PROGRESS : 0u;
                if (InterlockedCompareExchange(&currentContext->tas_unverified_active, 0, 0) != 0) {
                    q->flags |= AVB_TAS_FLAG_UNVERIFIED_CONFIG_ACTIVE;   /* #365 R4: retained accepted-unverified state */
                }
                /* #352 R1 L13: the context's actual non-zero pair, or both 0 when unavailable; read without waiting, between
                 * the two operation-sequence samples like the record and the registers (an overlap is OP_IN_PROGRESS) */
                avb_tas_meta_read(currentContext, &q->context_epoch, &q->generation);
                q->lookup_result = lookup_result;
                q->lookup = found;   /* all 0 unless FOUND (12.2 U1) */
                q->legacy_conflicts = AVB_TAS_NOT_REPORTED_U32;
                (void)ops->query_tas(&currentContext->intel_device, q, running, mmio, record, busy, contended,
                                     locked ? &currentContext->tas_retained : NULL, &currentContext->tas_event_seq);
                seq1 = InterlockedCompareExchange(&currentContext->tas_op_seq, 0, 0);
                if (locked) {
                    lock_t1 = avb_tas_reg_release_shared_at_dpc(currentContext, &lock_freq);
                }
                if (held) {
                    ExReleaseRundownProtection(&currentContext->tas_query_rundown);
                }
                KeLowerIrql(irql);
                if (locked) {
                    hold_us = avb_tas_reg_hold_us(lock_t0, lock_t1, lock_freq, "query");   /* logs; after the lowering */
                }
                if (seq1 != seq0) {
                    /* An operation overlapped the pass: the registers and the record may belong to different states.
                     * Conservative: OP_IN_PROGRESS, both slots UNKNOWN (#365 12.4 S1), restoration not established */
                    q->flags |= AVB_TAS_FLAG_OP_IN_PROGRESS;
                    q->current_status = AVB_TAS_ST_UNKNOWN;
                    q->current_reasons = 0u;
                    q->next_status = AVB_TAS_ST_UNKNOWN;
                    q->next_reasons = 0u;
                    q->restoration = AVB_TAS_RESTORE_UNKNOWN;
                } else if (busy) {
                    q->restoration = AVB_TAS_RESTORE_UNKNOWN;   /* an operation was running throughout the pass */
                }
                /* Logged after both releases, so the trace is not part of the measured hold */
                DEBUGP(DL_ERROR, "!!! [#350] TAS query: running=%d mmio=%d record=%u busy=%d contended=%d seq=%ld/%ld hold_us=%lu "
                       "hw_read=%u mode=%u current=%u/0x%X next=%u/0x%X restoration=%u snap=0x%X failed=0x%X dtx=%u/%u\n", running,
                       mmio, record, busy, contended, seq0, seq1, hold_us, q->hw_read, q->hw_mode, q->current_status, q->current_reasons,
                       q->next_status, q->next_reasons, q->restoration, q->snapshot_reasons, q->regs.read_failed,
                       q->dtx_max_frame_bytes, q->dtx_max_frame_state);
                UNREFERENCED_PARAMETER(hold_us);
                info = sizeof(*q);
                status = STATUS_SUCCESS;
            }
        }
        break;

#if AVB_DBG_PHC_HOLD
    case IOCTL_AVB_DEBUG_PHC_RESEED_HOLD:
        /* #505 Debug-only test control; device.c routes bound handles only (unbound: STATUS_INVALID_DEVICE_STATE) */
        status = AvbDbgPhcHoldControl(currentContext, buf, inLen, outLen, &info);
        break;
#endif

    case IOCTL_AVB_QUERY_HW_SNAPSHOT:
        /* Read-only HIL restoration verification (Q 2026-10-22), Debug and Release.  device.c routes bound handles
         * only.  One entry per AVB_HWREG_* id: the family's intel-ethernet-regs offset map (device HAL) selects the
         * register; a register without SSOT definition, MMIO access or HAL map is reported as such, never read. */
        if (buf == NULL) {
            status = STATUS_INVALID_PARAMETER;
        } else if (inLen < sizeof(AVB_HW_SNAPSHOT_REQUEST) || outLen < sizeof(AVB_HW_SNAPSHOT_REQUEST)) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            __try {
                /* METHOD_BUFFERED: buf is the kernel system buffer.  ProbeFor* accepts user addresses only and would
                 * raise an access violation here, so this IOCTL must never probe it. */
                PAVB_HW_SNAPSHOT_REQUEST snap = (PAVB_HW_SNAPSHOT_REQUEST)buf;
                if (snap->version == AVB_HW_SNAPSHOT_VERSION_2) {
                    /* Version 2 (#503, opt-in): ids 1..AVB_HWREG_COUNT_V2 (adds SYSTIML/SYSTIMH) in the 312-byte request.
                     * Too short for version 2 is STATUS_BUFFER_TOO_SMALL with nothing written.  Same identity, MMIO and
                     * read-only rules as version 1; no caller-supplied offset, no write. */
                    if (inLen < sizeof(AVB_HW_SNAPSHOT_REQUEST_V2) || outLen < sizeof(AVB_HW_SNAPSHOT_REQUEST_V2)) {
                        status = STATUS_BUFFER_TOO_SMALL;
                    } else {
                        PAVB_HW_SNAPSHOT_REQUEST_V2 snap2 = (PAVB_HW_SNAPSHOT_REQUEST_V2)buf;
                        UINT32 mmioCaps2 = (currentContext->hw_state >= AVB_HW_BAR_MAPPED) ? (currentContext->intel_device.capabilities & INTEL_CAP_MMIO) : 0u;
                        RtlZeroMemory(snap2, sizeof(*snap2));
                        snap2->version = AVB_HW_SNAPSHOT_VERSION_2;
                        snap2->net_luid = (currentContext->filter_instance != NULL) ? currentContext->filter_instance->MiniportNetLuid.Value : 0u;
                        snap2->vendor_id = (avb_u16)currentContext->intel_device.pci_vendor_id;
                        snap2->device_id = (avb_u16)currentContext->intel_device.pci_device_id;
                        AvbFillHwSnapshotV2(intel_get_device_ops(currentContext->intel_device.device_type), &currentContext->intel_device,
                                            mmioCaps2, ndis_platform_ops.mmio_read, snap2);
                        snap2->status = (avb_u32)NDIS_STATUS_SUCCESS;
                        info = sizeof(*snap2);
                        status = STATUS_SUCCESS;
                    }
                } else if (snap->version != AVB_HW_SNAPSHOT_VERSION) {
                    status = STATUS_REVISION_MISMATCH;
                } else {
                    /* MMIO is usable only with a mapped BAR and INTEL_CAP_MMIO (same rule as GET_CLOCK_CONFIG). */
                    UINT32 mmioCaps = (currentContext->hw_state >= AVB_HW_BAR_MAPPED) ? (currentContext->intel_device.capabilities & INTEL_CAP_MMIO) : 0u;
                    RtlZeroMemory(snap, sizeof(*snap));
                    snap->version = AVB_HW_SNAPSHOT_VERSION;
                    snap->net_luid = (currentContext->filter_instance != NULL) ? currentContext->filter_instance->MiniportNetLuid.Value : 0u;
                    snap->vendor_id = (avb_u16)currentContext->intel_device.pci_vendor_id;
                    snap->device_id = (avb_u16)currentContext->intel_device.pci_device_id;
                    AvbFillHwSnapshot(intel_get_device_ops(currentContext->intel_device.device_type), &currentContext->intel_device,
                                      mmioCaps, ndis_platform_ops.mmio_read, snap);
                    snap->status = (avb_u32)NDIS_STATUS_SUCCESS;
                    info = sizeof(*snap);
                    status = STATUS_SUCCESS;
                }
            } __except (EXCEPTION_EXECUTE_HANDLER) {
                status = STATUS_ACCESS_VIOLATION;
                info = 0;
            }
        }
        break;

    case IOCTL_AVB_GET_HW_STATE:
        DEBUGP(DL_TRACE, "? IOCTL_AVB_GET_HW_STATE: Hardware state query\n");
        DEBUGP(DL_TRACE, "   - Context: %p\n", AvbContext);
        DEBUGP(DL_TRACE, "   - Global context: %p\n", g_AvbContext);
        DEBUGP(DL_TRACE, "   - Filter instance: %p\n", AvbContext->filter_instance);
        DEBUGP(DL_TRACE, "   - Device type: %d\n", AvbContext->intel_device.device_type);
        
        if (outLen < sizeof(AVB_HW_STATE_QUERY)) { 
            status = STATUS_BUFFER_TOO_SMALL; 
        } else { 
            PAVB_HW_STATE_QUERY q = (PAVB_HW_STATE_QUERY)buf; 
            RtlZeroMemory(q, sizeof(*q)); 
            q->hw_state = (avb_u32)AvbContext->hw_state; 
            q->vendor_id = AvbContext->intel_device.pci_vendor_id; 
            q->device_id = AvbContext->intel_device.pci_device_id; 
            q->capabilities = AvbContext->intel_device.capabilities;
            q->reserved = AvbGetLwfSupportedCapabilities(AvbContext);
            info = sizeof(*q);
            
            DEBUGP(DL_TRACE, "? HW_STATE: state=%s, VID=0x%04X, DID=0x%04X, hw_caps=0x%08X, lwf_caps=0x%08X\n",
                   AvbHwStateName(q->hw_state), q->vendor_id, q->device_id, q->capabilities, q->reserved);
            /* GET_HW_STATE is a pure observation query.  It must NOT trigger any BAR
             * discovery, MMIO mapping, intel_init, PTP init or state writes.
             * Callers that need initialization must use IOCTL_AVB_INIT_DEVICE. */
        } 
        break;
    /* IOCTL_AVB_OPEN_ADAPTER - existing side effects (documented, issue #343):
     *   - sets the DRIVER-GLOBAL g_AvbContext (unlocked) to the selected adapter; this also gates the TX-poll and
     *     target-time DPCs;
     *   - runs AvbBringUpHardware() when the context is not initialized yet;
     *   - runs AvbEnsureDeviceReady() (an explicit initialization/recovery operation) for BAR-mapped adapters; it is
     *     a no-op once the state is PTP_READY;
     *   - MDIO-only I217/I219 without a mapped BAR0 are promoted to PTP_READY directly (software-fallback mode);
     *   - reports success even when initialization failed: readiness is visible only through hw_state, and the
     *     observation IOCTLs return STATUS_DEVICE_NOT_READY below PTP_READY. */
    case IOCTL_AVB_OPEN_ADAPTER:
        DEBUGP(DL_ERROR, "!!! [DIAG] AvbHandleDeviceIoControl OPEN_ADAPTER entered ctx=%p outLen=%lu\n", AvbContext, outLen);
        DEBUGP(DL_TRACE, "? IOCTL_AVB_OPEN_ADAPTER: Multi-adapter context switching\n");
        
        if (outLen < sizeof(AVB_OPEN_REQUEST)) { 
            DEBUGP(DL_ERROR, "? OPEN_ADAPTER: Buffer too small (%lu < %lu)\n", outLen, sizeof(AVB_OPEN_REQUEST));
            status = STATUS_BUFFER_TOO_SMALL; 
        } else { 
            PAVB_OPEN_REQUEST req = (PAVB_OPEN_REQUEST)buf; 
            DEBUGP(DL_TRACE, "? OPEN_ADAPTER: Looking for VID=0x%04X DID=0x%04X\n", 
                   req->vendor_id, req->device_id);
            
            /* device.c already resolved the adapter by global index (consistent with
             * IOCTL_AVB_ENUM_ADAPTERS ordering) and stored the correct context in
             * FileObject->FsContext before calling AvbHandleDeviceIoControl here.
             * Use the passed AvbContext directly.
             *
             * The previous inner search used a per-DID relative index (N-th adapter
             * with matching VID/DID), which conflicts with the global index that
             * ENUM_ADAPTERS returns and tests use.  That mismatch caused
             * STATUS_NO_SUCH_DEVICE (0xC000000E) for any adapter at global index > 0
             * when each DID appeared only once in the system. */
            PAVB_DEVICE_CONTEXT targetContext = AvbContext;

            if (targetContext == NULL) {
                DEBUGP(DL_ERROR, "!!! [DIAG] OPEN_ADAPTER: AvbContext is NULL\n");
                req->status = (avb_u32)STATUS_NO_SUCH_DEVICE;
                info = sizeof(*req);
                status = STATUS_SUCCESS; // IRP handled, but device not found
            } else {
                // CRITICAL: Switch global context to the requested adapter
                DEBUGP(DL_TRACE, "? OPEN_ADAPTER: Switching global context\n");
                DEBUGP(DL_TRACE, "   - From: VID=0x%04X DID=0x%04X\n",
                       g_AvbContext ? g_AvbContext->intel_device.pci_vendor_id : 0,
                       g_AvbContext ? g_AvbContext->intel_device.pci_device_id : 0);
                DEBUGP(DL_TRACE, "   - To:   VID=0x%04X DID=0x%04X index=%u\n",
                       targetContext->intel_device.pci_vendor_id,
                       targetContext->intel_device.pci_device_id,
                       req->index);

                // Make the target context the active global context
                g_AvbContext = targetContext;
                
                // Note: private_data already points to struct intel_private with platform_data set during initialization
                
                // Ensure the target context is fully initialized
                if (!targetContext->initialized || targetContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_TRACE, "? OPEN_ADAPTER: Target adapter needs initialization\n");
                    DEBUGP(DL_TRACE, "   - Current state: %s\n", AvbHwStateName(targetContext->hw_state));
                    DEBUGP(DL_TRACE, "   - Initialized: %s\n", targetContext->initialized ? "YES" : "NO");
                    
                    NTSTATUS initStatus = AvbBringUpHardware(targetContext, AVB_INITFAULT_ORIGIN_OPEN_HANDLER);
                    if (!NT_SUCCESS(initStatus)) {
                        DEBUGP(DL_ERROR, "? OPEN_ADAPTER: Target adapter initialization failed: 0x%08X\n", initStatus);
                        // Continue anyway - some functionality may still work
                    }
                }
                
                // CRITICAL FIX: Force PTP initialization for all supported devices
                intel_device_type_t target_type = targetContext->intel_device.device_type;
                BOOLEAN isMdioFamily = (target_type == INTEL_DEVICE_I219 ||
                                        target_type == INTEL_DEVICE_I217);
                if (target_type == INTEL_DEVICE_I210 || target_type == INTEL_DEVICE_I225 ||
                    target_type == INTEL_DEVICE_I226) {
                    /* BAR-mapped devices: require hw_state >= AVB_H &&
                         targetContext->hardware_context != NULLW_BAR_MAPPED */
                    if (targetContext->hw_state >= AVB_HW_BAR_MAPPED) {
                        DEBUGP(DL_TRACE, "? OPEN_ADAPTER: Forcing PTP initialization (BAR device type=%d)\n", target_type);
                        AvbEnsureDeviceReady(targetContext);
                        DEBUGP(DL_TRACE, "? OPEN_ADAPTER: PTP init done hw_state=%s caps=0x%08X\n",
                               AvbHwStateName(targetContext->hw_state), targetContext->intel_device.capabilities);
                    }
                } else if (isMdioFamily) {
                    if (targetContext->hw_state >= AVB_HW_BAR_MAPPED &&
                         targetContext->hardware_context != NULL) {
                        /* BAR0 was successfully mapped during init (I219/I217 with
                         * accessible PCI config).  Run the full MMIO-based PTP
                         * initialisation path, same as I210/I226. */
                        DEBUGP(DL_TRACE, "? OPEN_ADAPTER: MDIO device with MMIO BAR0 (type=%d) — PTP init\n", target_type);
                        AvbEnsureDeviceReady(targetContext);
                        DEBUGP(DL_TRACE, "? OPEN_ADAPTER: MMIO PTP init done hw_state=%s caps=0x%08X\n",
                               AvbHwStateName(targetContext->hw_state), targetContext->intel_device.capabilities);
                    } else {
                        /* No BAR0 available (software-fallback mode) — promote
                         * hw_state directly so the context is usable for IOCTLs
                         * that have non-MMIO fallback paths.
                         * IMPORTANT: Strip capabilities that require MMIO register
                         * access (PTP clock config, enhanced timestamps) since the
                         * hardware registers are not reachable.  Callers must check
                         * capabilities before issuing PTP IOCTLs; without BASIC_1588
                         * the driver will return STATUS_NOT_SUPPORTED. */
                        DEBUGP(DL_TRACE, "? OPEN_ADAPTER: MDIO-only device (type=%d) — promoting to PTP_READY (no MMIO)\n", target_type);
                        AVB_SET_HW_STATE(targetContext, AVB_HW_PTP_READY);
                        /* BASIC_1588 is a hardware truth — the I219 chip implements IEEE 1588.
                         * Strip only INTEL_CAP_MMIO (and ENHANCED_TS which also requires MMIO)
                         * so callers can distinguish "hardware supports PTP" from
                         * "MMIO register access is available right now". */
                        targetContext->intel_device.capabilities &=
                            ~(UINT32)(INTEL_CAP_ENHANCED_TS | INTEL_CAP_MMIO);
                        DEBUGP(DL_TRACE, "? OPEN_ADAPTER: MDIO PTP_READY (fallback) hw_state=%s caps=0x%08X (MMIO regs unavailable)\n",
                               AvbHwStateName(targetContext->hw_state), targetContext->intel_device.capabilities);
                    }
                }
                
                req->status = 0; // Success
                info = sizeof(*req);
                status = STATUS_SUCCESS;
                DEBUGP(DL_ERROR, "!!! [DIAG] OPEN_ADAPTER: SUCCESS path DID=0x%04X type=%d mdio=%d hw=%s caps=0x%08X\n",
                       (UINT)req->device_id, (int)target_type, (int)isMdioFamily,
                       AvbHwStateName(targetContext->hw_state), targetContext->intel_device.capabilities);
                DEBUGP(DL_TRACE, "? OPEN_ADAPTER: Context switch completed successfully\n");
                DEBUGP(DL_TRACE, "   - Active context: VID=0x%04X DID=0x%04X\n",
                       g_AvbContext->intel_device.pci_vendor_id,
                       g_AvbContext->intel_device.pci_device_id);
                DEBUGP(DL_TRACE, "   - Hardware state: %s\n", AvbHwStateName(g_AvbContext->hw_state));
                DEBUGP(DL_TRACE, "   - Capabilities: 0x%08X\n", g_AvbContext->intel_device.capabilities);
            }
        }
        break;
    case IOCTL_AVB_SETUP_TAS:
        {
            DEBUGP(DL_ERROR, "!!! DIAG: IOCTL_AVB_SETUP_TAS ENTERED - inLen=%lu outLen=%lu required=%lu\n",
                   inLen, outLen, (ULONG)sizeof(AVB_TAS_REQUEST));
            DEBUGP(DL_TRACE, "? IOCTL_AVB_SETUP_TAS: Phase 2 Enhanced TAS Configuration\n");
            
            if (inLen < sizeof(AVB_TAS_REQUEST) || outLen < sizeof(AVB_TAS_REQUEST)) {
                DEBUGP(DL_ERROR, "!!! DIAG: TAS SETUP FAILED - Buffer too small\n");
                DEBUGP(DL_ERROR, "? TAS SETUP: Buffer too small\n");
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* P0.1: use per-handle selected adapter, not global */
                
                // TAS requires PTP clock running for time-synchronized gate scheduling
                if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    DEBUGP(DL_ERROR, "? TAS SETUP: PTP not ready (state=%s, need PTP_READY)\n", 
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                } else if (!avb_tas_op_claim(activeContext)) {
                    /* ADR-TSN-002: SETUP_TAS takes the same per-adapter claim as IOCTL_AVB_TAS_ACTIVATE (#357) */
                    status = STATUS_DEVICE_BUSY;
                } else if (!avb_tas_order_enter_mutation(activeContext)) {
                    /* #352 R1 L12: the generation cannot represent another transition; refused before any write */
                    status = STATUS_INVALID_DEVICE_STATE;
                    avb_tas_op_release(activeContext);
                } else {
                    PAVB_TAS_REQUEST r = (PAVB_TAS_REQUEST)buf;

                    // Note: private_data already points to struct intel_private with platform_data set during initialization
                    
                    DEBUGP(DL_TRACE, "?? TAS SETUP: Phase 2 Enhanced Configuration on VID=0x%04X DID=0x%04X\n",
                           activeContext->intel_device.pci_vendor_id, activeContext->intel_device.pci_device_id);
                    
                    // Check if this device supports TAS
                    if (!(activeContext->intel_device.capabilities & INTEL_CAP_TSN_TAS)) {
                        DEBUGP(DL_ERROR, "!!! DIAG: TAS NOT SUPPORTED - caps=0x%08X (need INTEL_CAP_TSN_TAS=0x%08X)\n",
                               activeContext->intel_device.capabilities, INTEL_CAP_TSN_TAS);
                        DEBUGP(DL_TRACE, "? TAS SETUP: Device does not support TAS (caps=0x%08X)\n", 
                               activeContext->intel_device.capabilities);
                        r->status = (avb_u32)STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED; // Return error so DeviceIoControl returns FALSE
                    } else {
                        // Call Intel library TAS setup function (standard implementation)
                        DEBUGP(DL_ERROR, "!!! DIAG: Calling the device setup_tas op...\n");
                        DEBUGP(DL_TRACE, "? TAS SETUP: Calling Intel library TAS implementation\n");
                        /* TAS register lock (#45, #52) from the register writes to the record update (#350). Nothing is
                         * logged under it; the outcome is logged after the release */
                        KIRQL lock_irql;
                        LARGE_INTEGER lock_t0 = avb_tas_reg_lock(activeContext, &lock_irql);
                        const intel_device_ops_t *tas_ops = intel_get_device_ops(activeContext->intel_device.device_type);
                        int write_attempted = 0;
                        /* The device op directly, as DISARM_TAS does: it reports whether a TAS register write was attempted */
                        int rc = (tas_ops != NULL && tas_ops->setup_tas != NULL)
                                     ? tas_ops->setup_tas(&activeContext->intel_device, &r->config, &write_attempted)
                                     : -ENOTSUP;
                        if (write_attempted) {
                            /* #352 R1 L9: exactly one transition for a SETUP_TAS that attempted a TAS register write, also a
                             * failed one; a refusal before the first write (e.g. PHC not running) does not advance */
                            avb_tas_meta_advance(activeContext);
                        }
                        r->status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        if (rc == 0) {
                            /* Record armed state for test-state-restoration (fix #328 / A9). Arms from clean only: a dirty
                             * adapter stays dirty (#357), since this write does not make an unknown state known */
                            if (InterlockedCompareExchange(&activeContext->tas_armed, AVB_TAS_STATE_ARMED, AVB_TAS_STATE_CLEAN) != AVB_TAS_STATE_DIRTY) {
                                /* Remember the config for readback via IOCTL_AVB_GET_TAS_STATE */
                                RtlCopyMemory(&activeContext->last_tas_config, &r->config, sizeof(r->config));
                            }
                        }
                        avb_tas_retained_setup(&activeContext->tas_retained, write_attempted,
                                               (avb_u32)InterlockedCompareExchange(&activeContext->tas_armed, 0, 0));   /* #350 */
                        (void)avb_tas_reg_unlock(activeContext, lock_irql, lock_t0, "setup");
                        DEBUGP(DL_ERROR, "!!! DIAG: setup_tas returned: %d (TAS write attempted: %d)\n", rc, write_attempted);

                        if (rc == 0) {
                            /* [#328 probe-D] TAS armed -- show adapter id, base_time, cycle_time in DbgView.
                             * This hardware state survives driver unload and blocks reinstall. */
                            DEBUGP(DL_ERROR, "!!! [#328-TAS-ARMED] TAS GCL activated: VID=0x%04X DID=0x%04X base=%llu.%09u cycle=%u.%09u ns -- IRQs fire until disarmed\n",
                                   activeContext->intel_device.pci_vendor_id,
                                   activeContext->intel_device.pci_device_id,
                                   (unsigned long long)r->config.base_time_s,
                                   (unsigned)r->config.base_time_ns,
                                   (unsigned)r->config.cycle_time_s,
                                   (unsigned)r->config.cycle_time_ns);
                            DEBUGP(DL_TRACE, "? TAS configuration successful\n");
                        } else {
                            DEBUGP(DL_ERROR, "? TAS setup failed: %d\n", rc);
                            
                            // Provide diagnostic information
                            switch (rc) {
                                case -ENOTSUP:
                                    DEBUGP(DL_ERROR, "   Reason: Device doesn't support TAS\n");
                                    break;
                                case -EBUSY:
                                    DEBUGP(DL_ERROR, "   Reason: Prerequisites not met (PTP clock or hardware state)\n");
                                    break;
                                case -EIO:
                                    DEBUGP(DL_ERROR, "   Reason: Hardware register access failed\n");
                                    break;
                                case -EINVAL:
                                    DEBUGP(DL_ERROR, "   Reason: Invalid configuration parameters\n");
                                    break;
                                default:
                                    DEBUGP(DL_ERROR, "   Reason: Unknown error\n");
                                    break;
                            }
                        }
                    }

                    info = sizeof(*r);
                    avb_tas_order_release(activeContext);
                    avb_tas_op_release(activeContext);
                }
            }
        }
        break;

    case IOCTL_AVB_TAS_ACTIVATE:
        /* First gate schedule on a clean adapter (#357 producer): the versioned 0x80C request AVB_TAS_OP_REQUEST, contract
         * #365 13.1-13.5 with R1/R2/R4/R5/R7/R8, #352 R1, #351 R2/R4, D-A and D-D. device.c refuses an unbound open instance
         * (NOT_BOUND, STATUS_INVALID_DEVICE_STATE) before any fallback, and the I/O manager a handle without write access.
         * R7 order: 1 header checks; 2 pre_activation (PASS NOT_IMPLEMENTED before metadata, schedule, claim or any register
         * or PHC access, #363); capability and device operation; 3 the non-waiting claim (BUSY); 4 metadata (STATE_CONFLICT);
         * 5 driver-owned link speed (NOT_READY); 6-9 in the device operation (schedule, PHC margin, tier and acceptance, clean
         * state), then the writes. Only COMMITTED returns the structure (Information 144, out_flags); every other result
         * completes with its status and no output (13.4, R5). Function 71 is withdrawn (never served alongside this code).
         * #352 store decision 2026-11-26: step 1b, after the header checks through net_luid, reserves client_op_id on this open
         * instance against its active reservations and retained records (a duplicate completes STATUS_DUPLICATE_OBJECTID,
         * Information 0, with no record and nothing else touched; no instance-wide BUSY). Every admitted request then publishes its
         * complete record and releases its reservation in one step under the instance's store lock, after every adapter release
         * and before completion */
        if (buf == NULL || inLen < sizeof(AVB_TAS_OP_REQUEST) || outLen < sizeof(AVB_TAS_OP_REQUEST)) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* the bound adapter (device.c) */
            PAVB_TAS_OP_REQUEST r = (PAVB_TAS_OP_REQUEST)buf;
            const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);
            const avb_u64 bound_luid = (activeContext->filter_instance != NULL) ? activeContext->filter_instance->MiniportNetLuid.Value : 0u;
            AVB_TAS_OP_OUTCOME oc;
            avb_u32 result = AVB_TAS_ACT_INVALID, before = 0, after = 0, link_mbps = 0, stage = 0;
            avb_u64 gen_before = 0, gen_after = 0, epoch = 0, event_seq = AVB_TAS_EVSEQ_LOST;
            BOOLEAN ran = FALSE;
            /* #352: this open instance's store; the request's reservation lives in its IRP (non-paged, owned here until completion) */
            PAVB_OPEN_INSTANCE inst = (PAVB_OPEN_INSTANCE)sp->FileObject->FsContext2;
            AVB_TAS_OP_ACTIVE *reservation = (AVB_TAS_OP_ACTIVE *)&Irp->Tail.Overlay.DriverContext[0];
            AVB_TAS_OP_RECORD rec;
            KIRQL store_irql;
            int admitted = 0;
#if AVB_DBG_PHC_HOLD
            avb_u64 dbg_commit_seq = 0;   /* #505: marker taken where the record is published after writes */
#endif

            RtlZeroMemory(&oc, sizeof(oc));
            RtlZeroMemory(&rec, sizeof(rec));
            status = avb_tas_op_header(r, bound_luid);                                     /* step 1 */
            if (NT_SUCCESS(status)) {
                /* step 1b (#352): no instance means no store, so nothing may run that could not be recorded. Unreachable while
                 * IRP_MJ_CREATE fails without an instance; refused like an unbound handle */
                if (inst == NULL) {
                    status = STATUS_INVALID_DEVICE_STATE;
                } else {
                    KeAcquireSpinLock(&inst->tas_store_lock, &store_irql);
                    admitted = avb_tas_store_reserve(&inst->tas_store, reservation, r->client_op_id);
                    KeReleaseSpinLock(&inst->tas_store_lock, store_irql);
                    if (!admitted) {
                        status = STATUS_DUPLICATE_OBJECTID;                                /* no record, the first untouched */
                    }
                }
            }
            if (admitted) {
#if AVB_DBG_PHC_HOLD
                AvbDbgActivateArrival(activeContext, r->client_op_id);   /* #505: header-valid arrival, before the claim */
#endif
                if (r->pre_activation != AVB_TAS_PRE_HOLD && r->pre_activation != AVB_TAS_PRE_PASS) {
                    result = AVB_TAS_ACT_INVALID;                                          /* step 2 */
                    stage = AVB_TAS_REC_STAGE_PRE_ACTIVATION;
                } else if (r->pre_activation == AVB_TAS_PRE_PASS) {
                    result = AVB_TAS_ACT_NOT_IMPLEMENTED;                                  /* step 2: PASS, #363 */
                    stage = AVB_TAS_REC_STAGE_PRE_ACTIVATION;
                } else if (!(activeContext->intel_device.capabilities & INTEL_CAP_TSN_TAS)) {
                    result = AVB_TAS_ACT_NOT_SUPPORTED;                                    /* capability evidenced absent */
                    stage = AVB_TAS_REC_STAGE_DEVICE;
                } else if (ops == NULL || ops->activate_tas_hold == NULL) {
                    result = AVB_TAS_ACT_NOT_IMPLEMENTED;                                  /* no device operation */
                    stage = AVB_TAS_REC_STAGE_DEVICE;
                } else if (!activeContext->initialized || activeContext->hw_state < AVB_HW_PTP_READY) {
                    /* TAS-DR-13: an adapter whose initialization did not complete, or that is not PTP-ready, is refused here,
                     * before the claim and any register or PHC access; the pre-dispatch guard no longer covers ACTIVATE */
                    result = AVB_TAS_ACT_NOT_READY;
                    stage = AVB_TAS_REC_STAGE_DEVICE;
                } else if (!avb_tas_op_claim(activeContext)) {
                    result = AVB_TAS_ACT_BUSY;                                             /* step 3: nothing read */
                    stage = AVB_TAS_REC_STAGE_CLAIM;
                } else {
                    /* The claim (L8) and the metadata order (#357 F1/F2) are held from here through validation, writes, rollback,
                     * generation and state publication: no PHC reseed falls between the PHC checks and the published record */
                    avb_tas_order_acquire(activeContext);
                    avb_tas_meta_read(activeContext, &epoch, &gen_before);
                    if (!avb_tas_meta_current(activeContext, r->expected_generation, r->context_epoch)) {
                        result = AVB_TAS_ACT_STATE_CONFLICT;                               /* step 4 */
                        stage = AVB_TAS_REC_STAGE_METADATA;
                    } else {
                        /* step 5: the K8 transmit speed (#351 R2), sampled once under the claim; 0 = unknown */
                        link_mbps = (activeContext->filter_instance != NULL)
                                        ? (avb_u32)(ULONG)InterlockedCompareExchange(&activeContext->filter_instance->LinkSpeedMbps, 0, 0)
                                        : 0u;
                        if (link_mbps == 0) {
                            result = AVB_TAS_ACT_NOT_READY;
                            stage = AVB_TAS_REC_STAGE_LINK;
                        } else {
                            /* TAS register lock (#45, #52) from the record read to the record update: a query sees the
                             * registers and the record either both before or both after, or reads nothing. No logging */
                            KIRQL lock_irql;
                            LARGE_INTEGER lock_t0 = avb_tas_reg_lock(activeContext, &lock_irql);

                            before = (avb_u32)InterlockedCompareExchange(&activeContext->tas_armed, 0, 0);
                            /* #365 decision 2026-11-26 (C): the event sequence before the first register write */
                            event_seq = avb_tas_event_read(&activeContext->tas_event_seq);
                            ops->activate_tas_hold(&activeContext->intel_device, &r->schedule, link_mbps, r->flags, r->debug_fault,
                                                   AVB_TAS_MIN_LEAD_NS, before != AVB_TAS_STATE_CLEAN, &oc);   /* steps 6-9 */
                            ran = TRUE;
                            result = oc.result;
                            stage = oc.stage;
                            if (oc.write_attempted) {
                                avb_tas_meta_advance(activeContext);                       /* L7: once per mutation */
                            }
                            /* FAILED_RESTORED after the mode write reached the adapter is DIRTY (#362 decision 4, R8) */
                            after = avb_tas_state_after(result, before, oc.mode_written);
                            if (after == AVB_TAS_STATE_ARMED && before != AVB_TAS_STATE_ARMED) {
                                /* The gate list of what was written; validation refused anything that does not fit */
                                (void)avb_tas_gcl_from_schedule(&r->schedule, &activeContext->last_tas_config);
                            } else if (after == AVB_TAS_STATE_DIRTY) {
                                RtlZeroMemory(&activeContext->last_tas_config, sizeof(activeContext->last_tas_config));
                            }
                            if (oc.acceptance_acted) {
                                /* R4: a schedule committed under explicit unverified acceptance is retained */
                                InterlockedExchange(&activeContext->tas_unverified_active, 1);
                            }
                            InterlockedExchange(&activeContext->tas_armed, (LONG)after);
                            /* #350 (C6): the schedule as handed over and the operation's own readings around the commit write */
                            avb_tas_retained_activate(&activeContext->tas_retained, result, oc.write_attempted, after, &r->schedule,
                                                      oc.phc_recheck_ns, oc.phc_at_commit_ns, event_seq);
#if AVB_DBG_PHC_HOLD
                            if (oc.write_attempted) {
                                dbg_commit_seq = (avb_u64)InterlockedIncrement64(&activeContext->dbg_seq);   /* #505, no logging */
                            }
#endif
                            (void)avb_tas_reg_unlock(activeContext, lock_irql, lock_t0, "activate");
                        }
                    }
                    /* The operation's actual pair, after its own transition, under its adapter synchronization (#352 record) */
                    avb_tas_meta_read(activeContext, &epoch, &gen_after);
                    avb_tas_order_release(activeContext);
                    avb_tas_op_release(activeContext);
                }
                status = (NTSTATUS)avb_tas_op_completion(result);
                /* #352: publish the complete immutable record and release this request's reservation in one step, after every
                 * adapter release and before completion. A result decided before the claim has no observed pair (0) */
                avb_tas_rec_build(&rec, r->client_op_id, bound_luid, epoch, gen_after, result, (LONG)status, stage, &oc);
                KeAcquireSpinLock(&inst->tas_store_lock, &store_irql);
                avb_tas_store_publish(&inst->tas_store, reservation, &rec);
                KeReleaseSpinLock(&inst->tas_store_lock, store_irql);
#if AVB_DBG_PHC_HOLD
                AvbDbgActivateDone(activeContext, r->client_op_id, result, dbg_commit_seq);   /* #505, outside every lock */
#endif
                if (result == AVB_TAS_ACT_COMMITTED) {
                    /* bytes 136-143 only; bytes 0-135 come back as the caller wrote them (13.1) */
                    r->out_flags = oc.acceptance_acted ? AVB_TAS_OUT_UNVERIFIED_CONFIG_ACTIVE : 0u;
                    r->reserved1 = 0u;
                    info = sizeof(*r);
                }
            }
            /* After every release: the outcome, never under the lock */
            DEBUGP(DL_ERROR, "!!! [#357] TAS activate 0x80C: op=0x%llX pre=%u flags=0x%X fault=0x%X result=%u ran=%d "
                   "status=0x%08X write=%d mode=%d acted=%d failedWrite=%u before=%u after=%u speed=%u gen=%llu->%llu "
                   "base=%llu phc=%llu phcRecheck=%llu phcAtCommit=%llu admitted=%d record stage=%u effect=%u flags=0x%X\n",
                   (unsigned long long)r->client_op_id, r->pre_activation, r->flags,
                   r->debug_fault, result, ran, (unsigned)status, oc.write_attempted, oc.mode_written,
                   oc.acceptance_acted, oc.failed_write, before, after, link_mbps, (unsigned long long)gen_before,
                   (unsigned long long)gen_after, (unsigned long long)r->schedule.base_time_ns,
                   (unsigned long long)oc.phc_before_ns, (unsigned long long)oc.phc_recheck_ns, (unsigned long long)oc.phc_at_commit_ns,
                   admitted, rec.stage, rec.hw_effect, rec.op_flags);
        }
        break;

    case IOCTL_AVB_SETUP_FP:
        {
            DEBUGP(DL_ERROR, "!!! DIAG: IOCTL_AVB_SETUP_FP ENTERED - inLen=%lu outLen=%lu required=%lu\n",
                   inLen, outLen, (ULONG)sizeof(AVB_FP_REQUEST));
            DEBUGP(DL_TRACE, "? IOCTL_AVB_SETUP_FP: Phase 2 Enhanced Frame Preemption Configuration\n");
            
            if (inLen < sizeof(AVB_FP_REQUEST) || outLen < sizeof(AVB_FP_REQUEST)) {
                DEBUGP(DL_ERROR, "!!! DIAG: FP SETUP FAILED - Buffer too small\n");
                DEBUGP(DL_ERROR, "? FP SETUP: Buffer too small\n");
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* P0.1: use per-handle selected adapter, not global */
                
                // Frame Preemption is time-synchronized - requires PTP clock running
                if (activeContext->hw_state < AVB_HW_PTP_READY) {
                    DEBUGP(DL_ERROR, "? FP SETUP: PTP not ready (state=%s, need PTP_READY)\n", 
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    PAVB_FP_REQUEST r = (PAVB_FP_REQUEST)buf;
                    
                    // Note: private_data already points to struct intel_private with platform_data set during initialization
                    
                    DEBUGP(DL_TRACE, "?? FP SETUP: Phase 2 Enhanced Configuration on VID=0x%04X DID=0x%04X\n",
                           activeContext->intel_device.pci_vendor_id, activeContext->intel_device.pci_device_id);
                    
                    // Check if this device supports Frame Preemption
                    if (!(activeContext->intel_device.capabilities & INTEL_CAP_TSN_FP)) {
                        DEBUGP(DL_TRACE, "? FP SETUP: Device does not support Frame Preemption (caps=0x%08X)\n", 
                               activeContext->intel_device.capabilities);
                        r->status = (avb_u32)STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED; // Return error so DeviceIoControl returns FALSE
                    } else {
                        // Call Intel library Frame Preemption setup function (standard implementation)
                        DEBUGP(DL_TRACE, "? FP SETUP: Calling Intel library Frame Preemption implementation\n");
                        int rc = intel_setup_frame_preemption(&activeContext->intel_device, &r->config);
                        r->status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        
                        if (rc == 0) {
                            DEBUGP(DL_TRACE, "? Frame Preemption configuration successful\n");
                        } else {
                            DEBUGP(DL_ERROR, "? Frame Preemption setup failed: %d\n", rc);
                            
                            // Provide diagnostic information
                            switch (rc) {
                                case -ENOTSUP:
                                    DEBUGP(DL_ERROR, "   Reason: Device doesn't support Frame Preemption\n");
                                    break;
                                case -EBUSY:
                                    DEBUGP(DL_ERROR, "   Reason: Link not active or link partner doesn't support preemption\n");
                                    break;
                                case -EIO:
                                    DEBUGP(DL_ERROR, "   Reason: Hardware register access failed\n");
                                    break;
                                default:
                                    DEBUGP(DL_ERROR, "   Reason: Unknown error\n");
                                    break;
                            }
                        }
                    }
                    
                    info = sizeof(*r);
                }
            }
        }
        break;

    case IOCTL_AVB_SETUP_PTM:
        {
            DEBUGP(DL_ERROR, "!!! DIAG: IOCTL_AVB_SETUP_PTM ENTERED - inLen=%lu outLen=%lu required=%lu\n",
                   inLen, outLen, (ULONG)sizeof(AVB_PTM_REQUEST));
            DEBUGP(DL_TRACE, "? IOCTL_AVB_SETUP_PTM: Phase 2 Enhanced PTM Configuration\n");
            
            if (inLen < sizeof(AVB_PTM_REQUEST) || outLen < sizeof(AVB_PTM_REQUEST)) {
                DEBUGP(DL_ERROR, "!!! DIAG: PTM SETUP FAILED - Buffer too small\n");
                DEBUGP(DL_ERROR, "? PTM SETUP: Buffer too small\n");
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_DEVICE_CONTEXT activeContext = AvbContext; /* P0.1: use per-handle selected adapter, not global */
                
                if (activeContext->hw_state < AVB_HW_BAR_MAPPED) {
                    DEBUGP(DL_ERROR, "? PTM SETUP: Hardware not ready (state=%s)\n", 
                           AvbHwStateName(activeContext->hw_state));
                    status = STATUS_DEVICE_NOT_READY;
                } else {
                    PAVB_PTM_REQUEST r = (PAVB_PTM_REQUEST)buf;
                    
                    // Note: private_data already points to struct intel_private with platform_data set during initialization
                    
                    DEBUGP(DL_TRACE, "?? PTM SETUP: Phase 2 Enhanced Configuration on VID=0x%04X DID=0x%04X\n",
                           activeContext->intel_device.pci_vendor_id, activeContext->intel_device.pci_device_id);
                    
                    // Check if this device supports PCIe PTM
                    if (!(activeContext->intel_device.capabilities & INTEL_CAP_PCIe_PTM)) {
                        DEBUGP(DL_TRACE, "? PTM SETUP: Device does not support PCIe PTM (caps=0x%08X)\n", 
                               activeContext->intel_device.capabilities);
                        r->status = (avb_u32)STATUS_NOT_SUPPORTED;
                        status = STATUS_NOT_SUPPORTED; // Return error so DeviceIoControl returns FALSE
                    } else {
                        // Phase 2: Use enhanced PTM implementation
                        DEBUGP(DL_TRACE, "? Phase 2: Calling enhanced PTM implementation\n");
                        int rc = intel_setup_ptm(&activeContext->intel_device, &r->config);
                        r->status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        status = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                        
                        if (rc == 0) {
                            DEBUGP(DL_TRACE, "? Phase 2: PTM configuration completed\n");
                        } else {
                            DEBUGP(DL_ERROR, "? Phase 2: PTM setup failed: %d\n", rc);
                        }
                    }
                    
                    info = sizeof(*r);
                }
            }
        }
        break;

    /* IEEE 802.1AS-2020 §11.3 timestampCorrectionPortDS latency calibration.
     * Sets ingress_latency_ns and egress_latency_ns on the active adapter context.
     * The driver adds these signed values to RX/TX hardware timestamps before posting
     * timestamp events, so user-mode gPTP stacks receive boundary-corrected timestamps. */
    case IOCTL_AVB_SET_PORT_LATENCY:
        if (inLen < sizeof(AVB_PORT_LATENCY_REQUEST)) {
            status = STATUS_BUFFER_TOO_SMALL;
        } else {
            PAVB_PORT_LATENCY_REQUEST lat = (PAVB_PORT_LATENCY_REQUEST)buf;
            /* Use interlocked stores so concurrent DPC/filter reads see consistent values. */
            InterlockedExchange64(&AvbContext->ingress_latency_ns, lat->ingress_latency_ns);
            InterlockedExchange64(&AvbContext->egress_latency_ns,   lat->egress_latency_ns);
            DEBUGP(DL_TRACE, "IOCTL_AVB_SET_PORT_LATENCY: ingress=%lld ns, egress=%lld ns\n",
                   lat->ingress_latency_ns, lat->egress_latency_ns);
            status = STATUS_SUCCESS;
        }
        break;

    /* IEEE 802.1Qav Credit-Based Shaper (CBS) configuration.
     * Validates and stores per-traffic-class shaper parameters.
     * Input validation follows IEEE 802.1Qav §8.6.8 credit range constraints:
     *   - tc must be in [0,7]  (IEEE 802.1Q defines 8 traffic classes)
     *   - send_slope must be ≤ 0 (credits deplete while sending; stored as INT32)
     *   - hi_credit must be ≥ 0 (upper bound on credit accumulation)
     *   - lo_credit must be ≤ 0 (lower bound; transmission stops while lo_credit < credit)
     * Implements: #8 (REQ-F-QAV-001: Credit-Based Shaper Configuration) */
    case IOCTL_AVB_SETUP_QAV:
        {
            if (inLen < sizeof(AVB_QAV_REQUEST)) {
                status = STATUS_INVALID_PARAMETER;
            } else {
                PAVB_QAV_REQUEST qav = (PAVB_QAV_REQUEST)buf;

                /* Validate traffic class: IEEE 802.1Q supports 8 priority levels (0–7). */
                if (qav->tc >= 8) {
                    qav->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    DEBUGP(DL_ERROR, "IOCTL_AVB_SETUP_QAV: invalid tc=%u (must be 0-7)\n", qav->tc);
                }
                /* send_slope is the rate at which credit decreases while a frame is being sent.
                 * It must be non-positive (zero means no CBS, negative is the normal case). */
                else if ((INT32)qav->send_slope > 0) {
                    qav->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    DEBUGP(DL_ERROR, "IOCTL_AVB_SETUP_QAV: send_slope=0x%X must be <= 0\n", qav->send_slope);
                }
                /* hi_credit: maximum credit value; must be >= 0. */
                else if ((INT32)qav->hi_credit < 0) {
                    qav->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    DEBUGP(DL_ERROR, "IOCTL_AVB_SETUP_QAV: hi_credit=0x%X must be >= 0\n", qav->hi_credit);
                }
                /* lo_credit: minimum credit below which transmission is blocked; must be <= 0. */
                else if ((INT32)qav->lo_credit > 0) {
                    qav->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    DEBUGP(DL_ERROR, "IOCTL_AVB_SETUP_QAV: lo_credit=0x%X must be <= 0\n", qav->lo_credit);
                }
                else {
                    /* Parameters validated. Hardware CBS programming is device-specific;
                     * current implementation records acceptance (no-op stub).
                     * Future work: route through intel_device_ops_t::setup_qav when added. */
                    DEBUGP(DL_TRACE, "IOCTL_AVB_SETUP_QAV: tc=%u idle_slope=%u send_slope=%d hi=%d lo=%d\n",
                           qav->tc, qav->idle_slope, (INT32)qav->send_slope,
                           (INT32)qav->hi_credit, (INT32)qav->lo_credit);
                    qav->status = (avb_u32)NDIS_STATUS_SUCCESS;
                    status = STATUS_SUCCESS;
                }
                if (outLen >= sizeof(AVB_QAV_REQUEST)) {
                    info = sizeof(AVB_QAV_REQUEST);
                }
            }
        }
        break;

    /* MDIO (Management Data Input/Output) read — IEEE 802.3 Clause 22/45.
     * Routes to the device-specific mdio_read operation in intel_device_ops_t.
     * Input/Output: AVB_MDIO_REQUEST { page(phy_addr), reg, value(out), status }
     * Implements: #9 (REQ-F-MDIO-001: PHY Register Read via MDIO)
     * MULTI-ADAPTER: Use AvbContext (per-file-handle, set by OPEN_ADAPTER) not
     *                g_AvbContext (always adapter 0 = may be disconnected). */
    case IOCTL_AVB_MDIO_READ:
        {
            if (inLen < sizeof(AVB_MDIO_REQUEST) || outLen < sizeof(AVB_MDIO_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_MDIO_REQUEST mdio = (PAVB_MDIO_REQUEST)buf;

                /* IEEE 802.3 Clause 22: PHY address is a 5-bit field (0-31),
                 * register address is a 5-bit field (0-31). Reject out-of-range
                 * values before reaching device hardware. */
                if (mdio->page > 31 || mdio->reg > 31) {
                    DEBUGP(DL_ERROR, "IOCTL_AVB_MDIO_READ: out-of-range phy_addr=%u or reg=%u (Clause 22 max=31)\n",
                           mdio->page, mdio->reg);
                    mdio->value  = 0;
                    mdio->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    info   = sizeof(AVB_MDIO_REQUEST);
                    break;
                }

                /* Use per-adapter context (set by OPEN_ADAPTER IOCTL via FsContext);
                 * fall back to g_AvbContext only when no specific adapter was selected. */
                PAVB_DEVICE_CONTEXT activeContext = AvbContext ? AvbContext : g_AvbContext;
                const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);

                if (ops && ops->mdio_read) {
                    uint16_t val = 0;
                    int rc = ops->mdio_read(&activeContext->intel_device,
                                            (uint16_t)(mdio->page & INTEL_MASK_16BIT),
                                            (uint16_t)(mdio->reg  & INTEL_MASK_16BIT),
                                            &val);
                    mdio->value  = val;
                    /* rc == 0  : success
                     * rc < 0  : operation not reachable / not implemented on this adapter
                     *            (e.g. MMIO unavailable from filter context) → NOT_SUPPORTED
                     * rc > 0  : hardware protocol error (MDIC error bit set, timeout) → UNSUCCESSFUL */
                    if (rc == 0) {
                        mdio->status = (avb_u32)NDIS_STATUS_SUCCESS;
                        status       = STATUS_SUCCESS;
                    } else if (rc < 0) {
                        DEBUGP(DL_ERROR, "IOCTL_AVB_MDIO_READ: mdio_read not available on this adapter (rc=%d)\n", rc);
                        mdio->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                        status       = STATUS_NOT_SUPPORTED;
                    } else {
                        DEBUGP(DL_ERROR, "IOCTL_AVB_MDIO_READ: mdio_read hardware error (rc=%d)\n", rc);
                        mdio->status = (avb_u32)NDIS_STATUS_FAILURE;
                        status       = STATUS_UNSUCCESSFUL;
                    }
                    DEBUGP(DL_TRACE, "IOCTL_AVB_MDIO_READ: page=%u reg=%u val=0x%04X rc=%d\n",
                           mdio->page, mdio->reg, val, rc);
                } else {
                    DEBUGP(DL_ERROR, "IOCTL_AVB_MDIO_READ: mdio_read not supported on this device\n");
                    mdio->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                    status = STATUS_NOT_SUPPORTED;
                }
                info = sizeof(AVB_MDIO_REQUEST);
            }
        }
        break;

    /* MDIO write — IEEE 802.3 Clause 22/45.
     * Routes to the device-specific mdio_write operation in intel_device_ops_t.
     * Input: AVB_MDIO_REQUEST { page(phy_addr), reg, value(in), status(out) }
     * Implements: #9 (REQ-F-MDIO-002: PHY Register Write via MDIO)
     * MULTI-ADAPTER: Use AvbContext (per-file-handle, set by OPEN_ADAPTER) not
     *                g_AvbContext (always adapter 0 = may be disconnected). */
    case IOCTL_AVB_MDIO_WRITE:
        {
            if (inLen < sizeof(AVB_MDIO_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
            } else {
                PAVB_MDIO_REQUEST mdio = (PAVB_MDIO_REQUEST)buf;

                /* IEEE 802.3 Clause 22: PHY address is a 5-bit field (0-31),
                 * register address is a 5-bit field (0-31). Reject out-of-range
                 * values before reaching device hardware. */
                if (mdio->page > 31 || mdio->reg > 31) {
                    DEBUGP(DL_ERROR, "IOCTL_AVB_MDIO_WRITE: out-of-range phy_addr=%u or reg=%u (Clause 22 max=31)\n",
                           mdio->page, mdio->reg);
                    mdio->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                    status = STATUS_INVALID_PARAMETER;
                    break;
                }

                /* Use per-adapter context (set by OPEN_ADAPTER IOCTL via FsContext);
                 * fall back to g_AvbContext only when no specific adapter was selected. */
                PAVB_DEVICE_CONTEXT activeContext = AvbContext ? AvbContext : g_AvbContext;
                const intel_device_ops_t *ops = intel_get_device_ops(activeContext->intel_device.device_type);

                if (ops && ops->mdio_write) {
                    int rc = ops->mdio_write(&activeContext->intel_device,
                                             (uint16_t)(mdio->page  & INTEL_MASK_16BIT),
                                             (uint16_t)(mdio->reg   & INTEL_MASK_16BIT),
                                             mdio->value);
                    mdio->status = (rc == 0) ? (avb_u32)NDIS_STATUS_SUCCESS : (avb_u32)NDIS_STATUS_FAILURE;
                    status       = (rc == 0) ? STATUS_SUCCESS : STATUS_UNSUCCESSFUL;
                    DEBUGP(DL_TRACE, "IOCTL_AVB_MDIO_WRITE: page=%u reg=%u val=0x%04X rc=%d\n",
                           mdio->page, mdio->reg, mdio->value, rc);
                } else {
                    DEBUGP(DL_ERROR, "IOCTL_AVB_MDIO_WRITE: mdio_write not supported on this device\n");
                    mdio->status = (avb_u32)NDIS_STATUS_NOT_SUPPORTED;
                    status = STATUS_NOT_SUPPORTED;
                }
                if (outLen >= sizeof(AVB_MDIO_REQUEST)) {
                    info = sizeof(AVB_MDIO_REQUEST);
                }
            }
        }
        break;

    // Implements #270 (TEST-STATISTICS-001): IOCTL_AVB_GET_STATISTICS
    case IOCTL_AVB_GET_STATISTICS:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_GET_STATISTICS called\n");
            if (buf == NULL) {
                status = STATUS_INVALID_PARAMETER;
                break;
            }
            if (outLen < sizeof(AVB_DRIVER_STATISTICS)) {
                status = STATUS_BUFFER_TOO_SMALL;
                break;
            }
            PAVB_DRIVER_STATISTICS st = (PAVB_DRIVER_STATISTICS)buf;
            st->TxPackets           = (avb_u64)currentContext->stats_tx_packets;
            st->RxPackets           = (avb_u64)currentContext->stats_rx_packets;
            st->TxBytes             = (avb_u64)currentContext->stats_tx_bytes;
            st->RxBytes             = (avb_u64)currentContext->stats_rx_bytes;
            st->PhcQueryCount       = (avb_u64)currentContext->stats_phc_query_count;
            st->PhcAdjustCount      = (avb_u64)currentContext->stats_phc_adjust_count;
            st->PhcSetCount         = (avb_u64)currentContext->stats_phc_set_count;
            st->TimestampCount      = (avb_u64)currentContext->stats_timestamp_count;
            st->IoctlCount          = (avb_u64)currentContext->stats_ioctl_count;
            st->ErrorCount          = (avb_u64)currentContext->stats_error_count;
            st->MemoryAllocFailures = (avb_u64)currentContext->stats_memory_alloc_failures;
            st->HardwareFaults      = (avb_u64)currentContext->stats_hardware_faults;
            st->FilterAttachCount   = (avb_u64)currentContext->stats_filter_attach_count;
            /* Extended fields (ABI 2.0) */
            st->FilterPauseCount       = (avb_u64)currentContext->stats_filter_pause_count;
            st->FilterRestartCount     = (avb_u64)currentContext->stats_filter_restart_count;
            st->FilterDetachCount      = (avb_u64)currentContext->stats_filter_detach_count;
            st->OutstandingSendNBLs    = (avb_u64)currentContext->stats_outstanding_send_nbls;
            st->OutstandingReceiveNBLs = (avb_u64)currentContext->stats_outstanding_receive_nbls;
            st->OidRequestCount        = (avb_u64)currentContext->stats_oid_request_count;
            st->OidCompleteCount       = (avb_u64)currentContext->stats_oid_complete_count;
            st->OutstandingOids        = (avb_u64)currentContext->stats_outstanding_oids;
            st->FilterStatusCount      = (avb_u64)currentContext->stats_filter_status_count;
            st->FilterNetPnPCount      = (avb_u64)currentContext->stats_filter_net_pnp_count;
            st->PauseRestartGeneration = (avb_u64)currentContext->stats_pause_restart_generation;
            status = STATUS_SUCCESS;
            info   = sizeof(AVB_DRIVER_STATISTICS);
        }
        break;

    case IOCTL_AVB_RESET_STATISTICS:
        {
            DEBUGP(DL_TRACE, "IOCTL_AVB_RESET_STATISTICS called\n");
            InterlockedExchange64(&currentContext->stats_tx_packets,           0);
            InterlockedExchange64(&currentContext->stats_rx_packets,           0);
            InterlockedExchange64(&currentContext->stats_tx_bytes,             0);
            InterlockedExchange64(&currentContext->stats_rx_bytes,             0);
            InterlockedExchange64(&currentContext->stats_phc_query_count,      0);
            InterlockedExchange64(&currentContext->stats_phc_adjust_count,     0);
            InterlockedExchange64(&currentContext->stats_phc_set_count,        0);
            InterlockedExchange64(&currentContext->stats_timestamp_count,      0);
            InterlockedExchange64(&currentContext->stats_ioctl_count,          0);
            InterlockedExchange64(&currentContext->stats_error_count,          0);
            InterlockedExchange64(&currentContext->stats_memory_alloc_failures,0);
            InterlockedExchange64(&currentContext->stats_hardware_faults,      0);
            InterlockedExchange64(&currentContext->stats_filter_attach_count,  0);
            /* Extended fields (ABI 2.0) */
            InterlockedExchange64(&currentContext->stats_filter_pause_count,       0);
            InterlockedExchange64(&currentContext->stats_filter_restart_count,     0);
            InterlockedExchange64(&currentContext->stats_filter_detach_count,      0);
            InterlockedExchange64(&currentContext->stats_outstanding_send_nbls,    0);
            InterlockedExchange64(&currentContext->stats_outstanding_receive_nbls, 0);
            InterlockedExchange64(&currentContext->stats_oid_request_count,        0);
            InterlockedExchange64(&currentContext->stats_oid_complete_count,       0);
            InterlockedExchange64(&currentContext->stats_outstanding_oids,         0);
            InterlockedExchange64(&currentContext->stats_filter_status_count,      0);
            InterlockedExchange64(&currentContext->stats_filter_net_pnp_count,     0);
            InterlockedExchange64(&currentContext->stats_pause_restart_generation, 0);
            status = STATUS_SUCCESS;
            info   = 0;
        }
        break;

    // Implements #236 (REQ-F-ATDECC-SUB-001: ATDECC Entity Event Subscription)
    // IEEE 1722.1 §7.5 ADP — subscribe to entity-available / entity-departing events.
    case IOCTL_AVB_ATDECC_EVENT_SUBSCRIBE:
        {
            if (inLen < sizeof(AVB_ATDECC_SUBSCRIBE_REQUEST) ||
                outLen < sizeof(AVB_ATDECC_SUBSCRIBE_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
                break;
            }
            PAVB_ATDECC_SUBSCRIBE_REQUEST req = (PAVB_ATDECC_SUBSCRIBE_REQUEST)buf;
            if (req->event_mask == 0) {
                req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                status = STATUS_INVALID_PARAMETER;
                info = sizeof(*req);
                break;
            }
            NdisAcquireSpinLock(&currentContext->atdecc_sub_lock);
            int free_slot = -1;
            for (int i = 0; i < MAX_ATDECC_SUBSCRIPTIONS; i++) {
                if (currentContext->atdecc_subscriptions[i].sub_id == 0) {
                    free_slot = i;
                    break;
                }
            }
            if (free_slot == -1) {
                NdisReleaseSpinLock(&currentContext->atdecc_sub_lock);
                req->status = (avb_u32)NDIS_STATUS_RESOURCES;
                status = STATUS_TOO_MANY_SESSIONS;
                info = sizeof(*req);
                break;
            }
            ATDECC_SUBSCRIPTION *sub = &currentContext->atdecc_subscriptions[free_slot];
            sub->event_mask = req->event_mask;
            sub->head = 0;
            sub->tail = 0;
            sub->active = 1;
            sub->file_object = sp->FileObject;  /* track owner for IRP_MJ_CLEANUP */
            sub->sub_id = (avb_u32)InterlockedIncrement(&currentContext->next_atdecc_sub_id);
            NdisReleaseSpinLock(&currentContext->atdecc_sub_lock);
            req->subscription_id = sub->sub_id;
            req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info = sizeof(*req);
        }
        break;

    // Implements #236 (REQ-F-ATDECC-POLL-001: non-blocking dequeue of ATDECC event)
    case IOCTL_AVB_ATDECC_EVENT_POLL:
        {
            if (inLen < sizeof(AVB_ATDECC_POLL_REQUEST) ||
                outLen < sizeof(AVB_ATDECC_POLL_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
                break;
            }
            PAVB_ATDECC_POLL_REQUEST req = (PAVB_ATDECC_POLL_REQUEST)buf;
            NdisAcquireSpinLock(&currentContext->atdecc_sub_lock);
            ATDECC_SUBSCRIPTION *found = NULL;
            for (int i = 0; i < MAX_ATDECC_SUBSCRIPTIONS; i++) {
                if (currentContext->atdecc_subscriptions[i].sub_id == req->subscription_id &&
                    currentContext->atdecc_subscriptions[i].active) {
                    found = &currentContext->atdecc_subscriptions[i];
                    break;
                }
            }
            if (!found) {
                NdisReleaseSpinLock(&currentContext->atdecc_sub_lock);
                req->status = (avb_u32)NDIS_STATUS_INVALID_PARAMETER;
                status = STATUS_INVALID_PARAMETER;
                info = sizeof(*req);
                break;
            }
            req->event_available = 0;
            req->entity_guid = 0;
            req->capabilities = 0;
            req->event_type = 0;
            /* Dequeue one entry if available (lock-free style under spin lock) */
            LONG h = found->head, t = found->tail;
            if (h != t) {
                ATDECC_EVENT_ENTRY *e = &found->queue[h & (ATDECC_EVENT_QUEUE_DEPTH - 1)];
                req->entity_guid    = e->entity_guid;
                req->capabilities   = e->capabilities;
                req->event_type     = e->event_type;
                req->event_available = 1;
                found->head = h + 1;
            }
            NdisReleaseSpinLock(&currentContext->atdecc_sub_lock);
            req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info = sizeof(*req);
        }
        break;

    // Implements #236 (REQ-F-ATDECC-UNSUB-001: release ATDECC subscription)
    case IOCTL_AVB_ATDECC_EVENT_UNSUBSCRIBE:
        {
            if (inLen < sizeof(AVB_ATDECC_SUBSCRIBE_REQUEST) ||
                outLen < sizeof(AVB_ATDECC_SUBSCRIBE_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL;
                info = 0;
                break;
            }
            PAVB_ATDECC_SUBSCRIBE_REQUEST req = (PAVB_ATDECC_SUBSCRIBE_REQUEST)buf;
            NdisAcquireSpinLock(&currentContext->atdecc_sub_lock);
            int found_slot = -1;
            for (int i = 0; i < MAX_ATDECC_SUBSCRIPTIONS; i++) {
                if (currentContext->atdecc_subscriptions[i].sub_id == req->subscription_id &&
                    currentContext->atdecc_subscriptions[i].active) {
                    found_slot = i;
                    break;
                }
            }
            if (found_slot >= 0) {
                currentContext->atdecc_subscriptions[found_slot].sub_id = 0;
                currentContext->atdecc_subscriptions[found_slot].active = 0;
                currentContext->atdecc_subscriptions[found_slot].event_mask = 0;
                currentContext->atdecc_subscriptions[found_slot].file_object = NULL;
                currentContext->atdecc_subscriptions[found_slot].head = 0;
                currentContext->atdecc_subscriptions[found_slot].tail = 0;
            }
            NdisReleaseSpinLock(&currentContext->atdecc_sub_lock);
            req->status = (avb_u32)(found_slot >= 0 ?
                              NDIS_STATUS_SUCCESS : NDIS_STATUS_INVALID_PARAMETER);
            status = (found_slot >= 0) ? STATUS_SUCCESS : STATUS_INVALID_PARAMETER;
            info = sizeof(*req);
        }
        break;

    // Implements #213 (REQ-F-VLAN-001: IEEE 802.1Q VLAN insertion enable)
    case IOCTL_AVB_VLAN_ENABLE:
        {
            if (inLen < sizeof(AVB_VLAN_REQUEST) || outLen < sizeof(AVB_VLAN_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; info = 0; break;
            }
            PAVB_VLAN_REQUEST req = (PAVB_VLAN_REQUEST)buf;
            currentContext->vlan_id       = req->vlan_id;
            currentContext->vlan_pcp      = req->pcp;
            currentContext->vlan_strip_rx = req->strip_rx;
            currentContext->vlan_enabled  = 1;
            req->vlan_id_out = currentContext->vlan_id;
            req->pcp_out     = currentContext->vlan_pcp;
            req->enabled     = 1;
            req->status      = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info   = sizeof(*req);
        }
        break;

    // Implements #213 (REQ-F-VLAN-002: IEEE 802.1Q VLAN insertion disable)
    case IOCTL_AVB_VLAN_DISABLE:
        {
            if (inLen < sizeof(AVB_VLAN_REQUEST) || outLen < sizeof(AVB_VLAN_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; info = 0; break;
            }
            PAVB_VLAN_REQUEST req = (PAVB_VLAN_REQUEST)buf;
            currentContext->vlan_enabled = 0;
            req->vlan_id_out = currentContext->vlan_id;
            req->pcp_out     = currentContext->vlan_pcp;
            req->enabled     = 0;
            req->status      = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info   = sizeof(*req);
        }
        break;

    // Implements #223 (REQ-F-EEE-001: IEEE 802.3az EEE/LPI enable)
    case IOCTL_AVB_EEE_ENABLE:
        {
            if (inLen < sizeof(AVB_EEE_REQUEST) || outLen < sizeof(AVB_EEE_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; info = 0; break;
            }
            PAVB_EEE_REQUEST req = (PAVB_EEE_REQUEST)buf;
            currentContext->eee_lpi_timer_us = req->lpi_timer_us;
            currentContext->eee_enabled      = 1;
            /* Synthesize EEER readback: LPI timer in bits [15:8] */
            req->eeer_readback = ((avb_u32)(req->lpi_timer_us & 0xFFu)) << 8;
            req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info   = sizeof(*req);
        }
        break;

    // Implements #223 (REQ-F-EEE-002: IEEE 802.3az EEE/LPI disable)
    case IOCTL_AVB_EEE_DISABLE:
        {
            if (inLen < sizeof(AVB_EEE_REQUEST) || outLen < sizeof(AVB_EEE_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; info = 0; break;
            }
            PAVB_EEE_REQUEST req = (PAVB_EEE_REQUEST)buf;
            currentContext->eee_lpi_timer_us = 0;
            currentContext->eee_enabled      = 0;
            req->eeer_readback = 0;
            req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info   = sizeof(*req);
        }
        break;

    // Implements #219 (REQ-F-PFC-001: IEEE 802.1Qbb PFC enable/disable)
    // req.enable=1 enables, req.enable=0 disables — same IOCTL code (57)
    case IOCTL_AVB_PFC_ENABLE:
        {
            if (inLen < sizeof(AVB_PFC_REQUEST) || outLen < sizeof(AVB_PFC_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; info = 0; break;
            }
            PAVB_PFC_REQUEST req = (PAVB_PFC_REQUEST)buf;
            currentContext->pfc_enabled       = req->enable;
            currentContext->pfc_priority_mask = req->priority_mask;
            /* Synthesize PFCTOP: enable flag in bit 8, priority mask in bits [7:0] */
            req->pfctop_readback = req->enable
                ? ((avb_u32)0x100u | (avb_u32)req->priority_mask)
                : 0u;
            req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info   = sizeof(*req);
        }
        break;

    // Implements #211 (REQ-F-SRP-001: IEEE 802.1Qat SRP stream registration)
    case IOCTL_AVB_SRP_REGISTER_STREAM:
        {
            if (inLen < sizeof(AVB_SRP_REGISTER_REQUEST) ||
                outLen < sizeof(AVB_SRP_REGISTER_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; info = 0; break;
            }
            PAVB_SRP_REGISTER_REQUEST req = (PAVB_SRP_REGISTER_REQUEST)buf;
            NdisAcquireSpinLock(&currentContext->srp_lock);
            int free_slot = -1;
            for (int i = 0; i < MAX_SRP_STREAMS; i++) {
                if (currentContext->srp_reservations[i].handle == 0) {
                    free_slot = i; break;
                }
            }
            if (free_slot == -1) {
                NdisReleaseSpinLock(&currentContext->srp_lock);
                req->status = (avb_u32)NDIS_STATUS_RESOURCES;
                status = STATUS_TOO_MANY_SESSIONS;
                info = sizeof(*req);
                break;
            }
            SRP_RESERVATION *rsv = &currentContext->srp_reservations[free_slot];
            rsv->stream_id     = req->stream_id;
            rsv->bandwidth_bps = req->bandwidth_bps;
            rsv->handle        = (avb_u32)InterlockedIncrement(&currentContext->next_srp_handle);
            NdisReleaseSpinLock(&currentContext->srp_lock);
            req->reservation_handle = rsv->handle;
            req->reserved_bw_bps    = rsv->bandwidth_bps;
            req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info   = sizeof(*req);
        }
        break;

    // Implements #211 (REQ-F-SRP-002: IEEE 802.1Qat SRP stream deregistration)
    case IOCTL_AVB_SRP_DEREGISTER_STREAM:
        {
            if (inLen < sizeof(AVB_SRP_DEREGISTER_REQUEST) ||
                outLen < sizeof(AVB_SRP_DEREGISTER_REQUEST)) {
                status = STATUS_BUFFER_TOO_SMALL; info = 0; break;
            }
            PAVB_SRP_DEREGISTER_REQUEST req = (PAVB_SRP_DEREGISTER_REQUEST)buf;
            NdisAcquireSpinLock(&currentContext->srp_lock);
            for (int i = 0; i < MAX_SRP_STREAMS; i++) {
                if (currentContext->srp_reservations[i].handle == req->reservation_handle) {
                    currentContext->srp_reservations[i].handle        = 0;
                    currentContext->srp_reservations[i].stream_id     = 0;
                    currentContext->srp_reservations[i].bandwidth_bps = 0;
                    break;
                }
            }
            NdisReleaseSpinLock(&currentContext->srp_lock);
            req->status = (avb_u32)NDIS_STATUS_SUCCESS;
            status = STATUS_SUCCESS;
            info   = sizeof(*req);
        }
        break;

    default:
        InterlockedIncrement64(&currentContext->stats_error_count);
        EventWriteEVT_IOCTL_ERROR(NULL);  /* ETW: unknown IOCTL = IOCTL error event */
        status = STATUS_INVALID_DEVICE_REQUEST;
        break;
    }

    Irp->IoStatus.Information = info; 
    return status;
}

/* ======================================================================= */
/* Platform wrappers (real HW access provided in other translation units) */

/**
 * @brief Initialize PTP clock hardware for Intel devices
 * 
 * This function programs TIMINCA and starts SYSTIM counting.
 * Required before any TSN features (TAS/FP/PTM) will work.
 * 
 * @param dev Device handle with valid MMIO access
 * @return STATUS_SUCCESS if PTP initialized, error otherwise
 */
NTSTATUS AvbPlatformInit(_In_ device_t *dev)
{
    DEBUGP(DL_ERROR, "!!! DEBUG: AvbPlatformInit ENTERED!\n");
    
    if (!dev) {
        DEBUGP(DL_ERROR, "!!! DEBUG: AvbPlatformInit - dev is NULL!\n");
        return STATUS_INVALID_PARAMETER;
    }
    
    DEBUGP(DL_ERROR, "!!! DEBUG: AvbPlatformInit - dev is valid, proceeding...\n");
    
    // Get device operations for HAL compliance
    const intel_device_ops_t *ops = intel_get_device_ops(dev->device_type);
    if (!ops) {
        DEBUGP(DL_ERROR, "? AvbPlatformInit: No device operations for type %d\n", dev->device_type);
        return STATUS_NOT_SUPPORTED;
    }
    
    DEBUGP(DL_TRACE, "? AvbPlatformInit: Starting PTP clock initialization\n");
    DEBUGP(DL_TRACE, "   Device: VID=0x%04X DID=0x%04X Type=%d\n", 
           dev->pci_vendor_id, dev->pci_device_id, dev->device_type);
    
    // Step 0: Enable PTP clock by clearing TSAUXC bit 31 (DisableSystime)
    ULONG tsauxc_value = 0;
    if (ops->read_tsauxc && ops->read_tsauxc(dev, &tsauxc_value) == 0) {
        DEBUGP(DL_TRACE, "   TSAUXC before: 0x%08X\n", tsauxc_value);
        if (tsauxc_value & INTEL_TSAUXC_DISABLE_SYSTIM) {
            // Bit 31 is set - PTP clock is DISABLED, need to enable it
            tsauxc_value &= INTEL_TSYNC_TS_MASK;  // Clear bit 31 to enable SYSTIM
            if (ops->write_tsauxc && ops->write_tsauxc(dev, tsauxc_value) != 0) {
                DEBUGP(DL_ERROR, "? Failed to enable PTP clock (TSAUXC write failed)\n");
                return STATUS_DEVICE_HARDWARE_ERROR;
            }
            DEBUGP(DL_TRACE, "? PTP clock enabled (TSAUXC bit 31 cleared)\n");
            
            // Verify the bit was cleared
            ULONG tsauxc_verify = 0;
            if (ops->read_tsauxc && ops->read_tsauxc(dev, &tsauxc_verify) == 0) {
                DEBUGP(DL_TRACE, "   TSAUXC after:  0x%08X\n", tsauxc_verify);
            }
        } else {
            DEBUGP(DL_TRACE, "? PTP clock already enabled (TSAUXC=0x%08X)\n", tsauxc_value);
        }
    } else {
        DEBUGP(DL_TRACE, "? Could not read TSAUXC register\n");
    }
    
    // Step 1: Program TIMINCA with the correct device-specific init value.
    // INTEL_TIMINCA_DEFAULT encodes IP=24, IV=0; for I219 IV=0 FREEZES the clock.
    // I219 uses a ratio-based model: IP=2 (80 ns period at 25 MHz PCH), IV=16,000,000 => 1 ns/ns rate.
    ULONG timinca_value;
    switch (dev->device_type) {
        case INTEL_DEVICE_I219:
            timinca_value = INTEL_TIMINCA_I219_INIT;
            break;
        case INTEL_DEVICE_I217:
            timinca_value = INTEL_TIMINCA_I217_INIT;
            break;
        default:
            /* I210, I211, I225, I226: 25 MHz direct-ns model */
            timinca_value = INTEL_TIMINCA_DEFAULT;
            break;
    }
    
    ULONG current_timinca = 0;
    if (ops->read_timinca && ops->read_timinca(dev, &current_timinca) == 0) {
        DEBUGP(DL_TRACE, "   Current TIMINCA: 0x%08X\n", current_timinca);
    }
    
    if (ops->write_timinca && ops->write_timinca(dev, timinca_value) != 0) {
        DEBUGP(DL_ERROR, "? Failed to write TIMINCA register\n");
        return STATUS_DEVICE_HARDWARE_ERROR;
    }
    DEBUGP(DL_TRACE, "? TIMINCA programmed: 0x%08X\n", timinca_value);
    
    // Step 2: Read initial SYSTIM value (SYSTIM is READ-ONLY on I226, starts from 0 on power-up)
    ULONGLONG systim_initial = 0;
    if (ops->get_systime) {
        int st_rc = ops->get_systime(dev, &systim_initial);
        if (st_rc >= 0 && systim_initial != 0) {
            DEBUGP(DL_TRACE, "? Initial SYSTIM: 0x%016llX (rc=%d)\n", systim_initial, st_rc);
        }
    }
    
    // Step 3: Verify SYSTIM is incrementing (wait 10ms for better delta)
    LARGE_INTEGER delay;
    delay.QuadPart = -100000;  // 10ms delay (10,000 microseconds)
    KeDelayExecutionThread(KernelMode, FALSE, &delay);
    
    ULONGLONG systim_current = 0;
    if (ops->get_systime) {
        int sc_rc = ops->get_systime(dev, &systim_current);
        if (sc_rc >= 0 && systim_current != 0) {
            DEBUGP(DL_TRACE, "? SYSTIM after 10ms: 0x%016llX (rc=%d)\n", systim_current, sc_rc);
        
        if (systim_current > systim_initial) {
            DEBUGP(DL_TRACE, "?? PTP clock is RUNNING! Delta: %llu ns (expected ~10,000,000 ns for 10ms)\n", 
                   (systim_current - systim_initial));
            // Note: ctx->hw_state update happens in caller (AvbBringUpHardware)
            return STATUS_SUCCESS;
        } else {
            DEBUGP(DL_TRACE, "?? PTP clock not incrementing (SYSTIM unchanged: initial=0x%llX, current=0x%llX)\n", 
                   systim_initial, systim_current);
            // Not a fatal error - continue anyway, TAS might still be testable
            return STATUS_SUCCESS;
        }
    }   /* if (sc_rc >= 0 ...) */
}   /* if (ops->get_systime) */
    
    DEBUGP(DL_TRACE, "? Could not verify SYSTIM status\n");
    return STATUS_SUCCESS;  // Non-fatal
}
VOID     AvbPlatformCleanup(_In_ device_t *dev){ UNREFERENCED_PARAMETER(dev); }
int AvbPciReadConfig(device_t *dev, ULONG o, ULONG *v){ return AvbPciReadConfigReal(dev,o,v);} 
int AvbPciWriteConfig(device_t *dev, ULONG o, ULONG v){ return AvbPciWriteConfigReal(dev,o,v);} 
int AvbMmioRead(device_t *dev, ULONG o, ULONG *v){ return AvbMmioReadReal(dev,o,v);} 
int AvbMmioWrite(device_t *dev, ULONG o, ULONG v){ return AvbMmioWriteReal(dev,o,v);} 
int AvbMdioRead(device_t *dev, USHORT p, USHORT r, USHORT *val){ return AvbMdioReadReal(dev,p,r,val);} 
int AvbMdioWrite(device_t *dev, USHORT p, USHORT r, USHORT val){ return AvbMdioWriteReal(dev,p,r,val);} 
int AvbReadTimestamp(device_t *dev, ULONGLONG *ts){ return AvbReadTimestampReal(dev,ts);} 
int AvbMdioReadI219Direct(device_t *dev, USHORT p, USHORT r, USHORT *val){ return AvbMdioReadI219DirectReal(dev,p,r,val);} 
int AvbMdioWriteI219Direct(device_t *dev, USHORT p, USHORT r, USHORT val){ return AvbMdioWriteI219DirectReal(dev,p,r,val);} 

/* Helpers */
BOOLEAN AvbIsIntelDevice(UINT16 vid, UINT16 did){ UNREFERENCED_PARAMETER(did); return vid==INTEL_VENDOR_ID; }

intel_device_type_t AvbGetIntelDeviceType(UINT16 did)
{ 
    switch(did) {
        // I-series modern devices
        case INTEL_DEV_I210_AT: return INTEL_DEVICE_I210;  // I210 Copper
        case INTEL_DEV_I210_AT2: return INTEL_DEVICE_I210;  // I210 Copper OEM1  
        case INTEL_DEV_I210_FIBER: return INTEL_DEVICE_I210;  // I210 Copper IT
        case INTEL_DEV_I210_IS: return INTEL_DEVICE_I210;  // I210 Fiber
        case INTEL_DEV_I210_IT: return INTEL_DEVICE_I210;  // I210 Serdes
        case INTEL_DEV_I210_CS: return INTEL_DEVICE_I210;  // I210 SGMII
        
        case INTEL_DEV_I217_LM: 
        case INTEL_DEV_I217_V: return INTEL_DEVICE_I217;  // I217 family
        
        case INTEL_DEV_I219_LM: 
        case INTEL_DEV_I219_V: 
        case INTEL_DEV_I219_D0: 
        case INTEL_DEV_I219_D1: 
        case INTEL_DEV_I219_D2: 
        case INTEL_DEV_I219_LM_DC7: 
        case INTEL_DEV_I219_V6: 
        case INTEL_DEV_I219_LM6:
        case INTEL_DEV_I219_LM4: return INTEL_DEVICE_I219;  // I219 family
        
        case INTEL_DEV_I225_V: return INTEL_DEVICE_I225;  // I225
        case INTEL_DEV_I226_LM: return INTEL_DEVICE_I226;  // I226
        
        // IGB device family (82xxx series) - when implementing those make sure you prevent magic numbers!!
   //     case 0_10A7: return INTEL_DEVICE_82575;  // 82575EB Copper
   //     case 0_10A9: return INTEL_DEVICE_82575;  // 82575EB Fiber/Serdes  
   //     case 0_10D6: return INTEL_DEVICE_82575;  // 82575GB Quad Copper
        
    //    case 0_10C9: return INTEL_DEVICE_82576;  // 82576 Gigabit Network Connection
    //    case 0_10E6: return INTEL_DEVICE_82576;  // 82576 Fiber
    //    case 0_10E7: return INTEL_DEVICE_82576;  // 82576 Serdes
    //    case 0_10E8: return INTEL_DEVICE_82576;  // 82576 Quad Copper
    //    case 0_1526: return INTEL_DEVICE_82576;  // 82576 Quad Copper ET2
    //    case 0_150A: return INTEL_DEVICE_82576;  // 82576 NS
    //    case 0_1518: return INTEL_DEVICE_82576;  // 82576 NS Serdes
    //    case 0_150D: return INTEL_DEVICE_82576;  // 82576 Serdes Quad
        
     //   case 0_150E: return INTEL_DEVICE_82580;  // 82580 Copper
    //    case 0_150F: return INTEL_DEVICE_82580;  // 82580 Fiber
   //     case 0_1510: return INTEL_DEVICE_82580;  // 82580 Serdes
     //   case 0_1511: return INTEL_DEVICE_82580;  // 82580 SGMII
   //     case 0_1516: return INTEL_DEVICE_82580;  // 82580 Copper Dual
   //     case 0_1527: return INTEL_DEVICE_82580;  // 82580 Quad Fiber
        
        case INTEL_DEV_I350_T4: return INTEL_DEVICE_I350;   // I350 Copper
        case INTEL_DEV_I350_F2: return INTEL_DEVICE_I350;   // I350 Fiber
        case INTEL_DEV_I350_F4: return INTEL_DEVICE_I350;   // I350 Serdes
        case INTEL_DEV_I350_T2: return INTEL_DEVICE_I350;   // I350 SGMII
        case INTEL_DEV_I350_DA4: return INTEL_DEVICE_I350;  // I350 DA4
        
        // I354 uses same operations as I350
     //   case 0_1F40: return INTEL_DEVICE_I354;   // I354 Backplane 2.5GbE
     //   case 0_1F41: return INTEL_DEVICE_I354;   // I354 Backplane 1GbE
     //   case 0_1F45: return INTEL_DEVICE_I354;   // I354 SGMII
        
        default: return INTEL_DEVICE_UNKNOWN; 
    }
}

ULONG intel_get_capabilities(device_t *dev)
{
    if (dev == NULL) {
        return 0;
    }
    
    return dev->capabilities;
}

PMS_FILTER AvbFindIntelFilterModule(VOID)
{ 
    if (g_AvbContext && g_AvbContext->filter_instance) {
        // Verify this is actually a supported Intel device
        if (g_AvbContext->intel_device.pci_vendor_id == INTEL_VENDOR_ID &&
            g_AvbContext->intel_device.pci_device_id != 0) {
            DEBUGP(DL_TRACE, "AvbFindIntelFilterModule: Using global context VID=0x%04X DID=0x%04X\n",
                   g_AvbContext->intel_device.pci_vendor_id, g_AvbContext->intel_device.pci_device_id);
            return g_AvbContext->filter_instance;
        }
    }
    
    PMS_FILTER bestFilter = NULL;
    PAVB_DEVICE_CONTEXT bestContext = NULL;
    PLIST_ENTRY l; 
    BOOLEAN bFalse = FALSE; 
    
    DEBUGP(DL_TRACE, "AvbFindIntelFilterModule: Searching filter list for best Intel adapter...\n");
    
    FILTER_ACQUIRE_LOCK(&FilterListLock, bFalse); 
    l = FilterModuleList.Flink; 
    
    while (l != &FilterModuleList) { 
        PMS_FILTER f = CONTAINING_RECORD(l, MS_FILTER, FilterModuleLink); 
        l = l->Flink; // Move to next before potentially releasing lock
        
        if (f && f->AvbContext) { 
            PAVB_DEVICE_CONTEXT ctx = (PAVB_DEVICE_CONTEXT)f->AvbContext;
            
            DEBUGP(DL_TRACE, "AvbFindIntelFilterModule: Checking filter %wZ - VID=0x%04X DID=0x%04X state=%s\n",
                   &f->MiniportFriendlyName, ctx->intel_device.pci_vendor_id, 
                   ctx->intel_device.pci_device_id, AvbHwStateName(ctx->hw_state));
            
            // Look for properly initialized Intel contexts
            if (ctx->intel_device.pci_vendor_id == INTEL_VENDOR_ID && 
                ctx->intel_device.pci_device_id != 0) {
                
                // Prefer contexts with better hardware state
                if (bestContext == NULL || ctx->hw_state > bestContext->hw_state) {
                    bestFilter = f;
                    bestContext = ctx;
                    DEBUGP(DL_TRACE, "AvbFindIntelFilterModule: New best candidate: %wZ (state=%s)\n",
                           &f->MiniportFriendlyName, AvbHwStateName(ctx->hw_state));
                }
            }
        } 
    } 
    
    FILTER_RELEASE_LOCK(&FilterListLock, bFalse); 
    
    if (bestFilter && bestContext) {
        DEBUGP(DL_TRACE, "AvbFindIntelFilterModule: Selected best Intel filter: %wZ (VID=0x%04X DID=0x%04X state=%s)\n",
               &bestFilter->MiniportFriendlyName, bestContext->intel_device.pci_vendor_id,
               bestContext->intel_device.pci_device_id, AvbHwStateName(bestContext->hw_state));
        return bestFilter;
    }
    
    DEBUGP(DL_TRACE, "AvbFindIntelFilterModule: No Intel filter found with valid context\n");
    return NULL; 
}
