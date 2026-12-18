/*++

Module Name:

    avb_integration.h

Abstract:

    Header file for AVB integration with Intel filter driver
    Provides hardware access bridge between NDIS filter and Intel AVB library

--*/

#ifndef _AVB_INTEGRATION_H_
#define _AVB_INTEGRATION_H_

#include "precomp.h"
/* Share IOCTL ABI (codes and request structs) with user-mode */
#include "include/avb_ioctl.h"
#include "src/avb_tas_retained.h"         /* AVB_TAS_RETAINED: the retained commit of an adapter context (#350) */
#include "src/avb_tas_op_store.h"         /* AVB_TAS_OP_STORE: the completed ACTIVATE records of an open instance (#352) */
#include "include/avb_init_fault_dbg.h"   /* #412: shared layout of the Debug-only initialization fault mechanism */

/* #505: the Debug-only PHC reseed hold control (IOCTL_AVB_DEBUG_PHC_RESEED_HOLD), its context storage and its hooks are
 * compiled only into a Debug driver: inside the canonical NDEBUG boundary (#122) and only with the Debug build identity
 * DBG=1, which IOCTL_AVB_GET_VERSION reports. A driver built without NDEBUG but without DBG therefore neither serves the
 * control (STATUS_INVALID_DEVICE_REQUEST, like any unknown code) nor runs its hooks. */
#if !defined(NDEBUG) && defined(DBG) && DBG
#define AVB_DBG_PHC_HOLD 1
#else
#define AVB_DBG_PHC_HOLD 0
#endif

// Intel constants
#define INTEL_VENDOR_ID         0x8086
#define BAR0LENGTH_128KB         0x20000 

/* ------------------------------------------------------------------------- */
/* Intel hardware context for MMIO mapping */
typedef struct _INTEL_HARDWARE_CONTEXT {
    PHYSICAL_ADDRESS physical_address;  // BAR0 physical address
    PUCHAR mmio_base;                  // Mapped virtual address for register access
    ULONG mmio_length;                 // Size of mapped region
    BOOLEAN mapped;                    // TRUE if successfully mapped
} INTEL_HARDWARE_CONTEXT, *PINTEL_HARDWARE_CONTEXT;

/* Utility: readable name for state (for debug prints) */
__forceinline const char* AvbHwStateName(LONG s) {
    switch ((AVB_HW_STATE)s) {
    case AVB_HW_TEARDOWN:  return "TEARDOWN";
    case AVB_HW_UNBOUND:   return "UNBOUND";
    case AVB_HW_BOUND:     return "BOUND";
    case AVB_HW_BAR_MAPPED: return "BAR_MAPPED";
    case AVB_HW_PTP_READY: return "PTP_READY";
    default: return "?";
    }
}

/*
 * Thread-safe hw_state accessors.
 *
 * AVB_READ_HW_STATE(ctx):   volatile 32-bit load — sufficient for reads at any IRQL on x86/x64.
 * AVB_SET_HW_STATE(ctx, s): InterlockedExchange — full memory fence, safe from any IRQL.
 */
#define AVB_READ_HW_STATE(ctx)    ((AVB_HW_STATE)((ctx)->hw_state))
#define AVB_SET_HW_STATE(ctx, s)  ((void)InterlockedExchange(&(ctx)->hw_state, (LONG)(s)))

/* Forward decl */
typedef struct _INTEL_HARDWARE_CONTEXT INTEL_HARDWARE_CONTEXT, *PINTEL_HARDWARE_CONTEXT;

/*=======================================================================
 * ATDECC Entity Event Subscription Management (Issue #236 — IEEE 1722.1)
 * Provides a simple per-subscription FIFO event queue for ADP entity
 * discovery events.  Events are enqueued by the driver (e.g. from ADP
 * frame parsing) and dequeued one-at-a-time via IOCTL_AVB_ATDECC_EVENT_POLL.
 *=======================================================================*/
#define MAX_ATDECC_SUBSCRIPTIONS  16   /* 16 slots: subscriptions are driver-global (not per-handle);
                                        * leak mitigation for tests that subscribe without unsubscribing. */
#define ATDECC_EVENT_QUEUE_DEPTH  16   /* power-of-2; per-subscription ring */

typedef struct _ATDECC_EVENT_ENTRY {
    avb_u64 entity_guid;    /* EUI-64 entity GUID */
    avb_u32 capabilities;   /* entity capabilities bitmask */
    avb_u32 event_type;     /* ATDECC_EVENT_* constant */
} ATDECC_EVENT_ENTRY;

typedef struct _ATDECC_SUBSCRIPTION {
    avb_u32  sub_id;        /* 1-based handle; 0 = unused slot */
    avb_u32  event_mask;    /* ATDECC_EVENT_* bitmask subscribed to */
    avb_u8   active;        /* 1 = live, 0 = unused */
    avb_u8   _pad[3];
    PFILE_OBJECT file_object; /* owning file handle — cleared on IRP_MJ_CLEANUP */
    /* Lock-free ring: head=next-dequeue, tail=next-enqueue */
    volatile LONG head;
    volatile LONG tail;
    ATDECC_EVENT_ENTRY queue[ATDECC_EVENT_QUEUE_DEPTH];
} ATDECC_SUBSCRIPTION;

/*=======================================================================
 * SRP Stream Reservations (Issue #211 — IEEE 802.1Qat)
 *=======================================================================*/
#define MAX_SRP_STREAMS  16

typedef struct _SRP_RESERVATION {
    avb_u32 handle;         /* 1-based; 0 = unused slot */
    avb_u64 stream_id;      /* IEEE 802.1Qat stream identifier */
    avb_u32 bandwidth_bps;  /* reserved bandwidth in bits/sec */
} SRP_RESERVATION;

/* Timestamp Event Subscription Management (Issue #13)
 * Supports up to 32 concurrent subscriptions per adapter
 * NOTE: Increased from 8 to support full test suite execution
 *       (19 tests × 5 adapters with no implicit cleanup until handle close)
 */
#define MAX_TS_SUBSCRIPTIONS 32

typedef struct _TS_SUBSCRIPTION {
    avb_u32 ring_id;                      // Subscription ID (1-based, 0=unused)
    avb_u32 event_mask;                   // TS_EVENT_* bitmask
    avb_u16 vlan_filter;                  // VLAN ID filter (INTEL_MASK_16BIT=no filter)
    avb_u8  pcp_filter;                   // PCP filter (0xFF=no filter)
    avb_u8  active;                       // 1=active, 0=unused slot
    PVOID ring_buffer;                    // NonPagedPool allocation (header + events)
    ULONG ring_count;                     // Number of event slots (power of 2)
    PMDL  ring_mdl;                       // MDL for user-space mapping
    PVOID user_va;                        // User virtual address (after mapping)
    volatile LONG sequence_num;           // Next event sequence number
    PFILE_OBJECT file_object;             // Owning handle (for cleanup on close)
} TS_SUBSCRIPTION;

// AVB device context structure
/* Pre-allocated NBL ring for fast SEND_PTP path.
 * Each slot owns its own packet buffer, MDL, NET_BUFFER, and NET_BUFFER_LIST.
 * Eliminates per-call NdisAllocateNetBuffer/NdisAllocateNetBufferList overhead (~10µs).
 * in_use: 0=free, 1=in-flight (CAS'd on acquire),
 *         2=deferred-cleanup (set by AvbCleanupDevice when slot is in-flight;
 *           FilterSendNetBufferListsComplete sees this and frees the slot instead of
 *           returning it to the ring, then decrements ring_cleanup_deferred).
 * Ring size of 32 supports bursts of up to 32 in-flight test packets simultaneously.
 * Implements: Issue #35 (REQ-F-IOCTL-TS-001) - throughput optimization.   */
#define AVB_TEST_NBL_RING_SIZE  32   /* large enough to absorb ~100µs NIC completion jitter at 150K ops/sec */
typedef struct _AVB_TEST_NBL_SLOT {
    PNET_BUFFER_LIST nbl;     /* pre-allocated NBL, never freed until context teardown */
    PNET_BUFFER      nb;      /* pre-allocated NB, linked to this slot's MDL */
    PVOID            buffer;  /* per-slot packet buffer (TEST_PACKET_SIZE bytes, NonPaged) */
    PMDL             mdl;     /* per-slot MDL describing buffer */
    volatile LONG    in_use;  /* 0=free, 1=in-flight, 2=deferred-cleanup (see above) */
    LONG             _pad;    /* ensure 8-byte alignment */
} AVB_TEST_NBL_SLOT, *PAVB_TEST_NBL_SLOT;

typedef struct _AVB_DEVICE_CONTEXT {
    device_t intel_device;
    BOOLEAN initialized;
    PDEVICE_OBJECT filter_device;
    PMS_FILTER filter_instance;
    BOOLEAN hw_access_enabled;
    NDIS_HANDLE miniport_handle;
    PINTEL_HARDWARE_CONTEXT hardware_context;  // Real hardware access context

    // Hardware lifecycle state
    // Accessed from both PASSIVE_LEVEL (IOCTL) and DISPATCH_LEVEL (DPC).
    // All writes use InterlockedExchange for a full memory barrier.
    // All reads see the volatile field directly (x86/x64 aligned 32-bit load is atomic).
    volatile LONG hw_state;

    // ABI and capabilities tracking
    ULONG last_seen_abi_version;

    // Timestamp Event Subscriptions (Issue #13)
    TS_SUBSCRIPTION subscriptions[MAX_TS_SUBSCRIPTIONS];  // Subscription table
    NDIS_SPIN_LOCK subscription_lock;                     // Protects subscription table
    NDIS_SPIN_LOCK systim_lock;                           // I219: serialises SYSTIML+SYSTIMH atomic read
    volatile LONG next_ring_id;                           // Monotonic ring_id allocator (1, 2, 3, ...)

    // TX Timestamp Polling (Task 6c)
    NDIS_TIMER tx_poll_timer;                             // Periodic timer for TX timestamp FIFO polling
    BOOLEAN tx_poll_active;                               // Timer running flag

    // Target Time DPC Timer (Task 7 - Issue #13)
    KTIMER target_time_timer;                             // Windows kernel timer object
    KDPC target_time_dpc;                                 // Deferred Procedure Call object
    BOOLEAN target_time_poll_active;                      // Flag: Timer is running
    ULONG target_time_poll_interval_ms;                   // Poll interval (default: 10ms)
    volatile LONG target_time_dpc_call_count;             // Diagnostic: DPC invocation counter

    // NDIS Packet Injection Pools (Step 8b - Test IOCTL for TX timestamp validation)
    NDIS_HANDLE nbl_pool_handle;                          // NET_BUFFER_LIST pool for test packets
    NDIS_HANDLE nb_pool_handle;                           // NET_BUFFER pool for test packets
    PVOID test_packet_buffer;                             // Pre-allocated PTP Sync frame (64 bytes, Non-Paged Pool)
    PMDL test_packet_mdl;                                 // MDL describing test_packet_buffer
    NDIS_SPIN_LOCK test_send_lock;                        // Protects test packet send operations
    volatile LONG test_packets_pending;                   // Count of outstanding test NBLs (for completion tracking)
    volatile LONG ring_cleanup_deferred;                  // # of in-flight ring slots deferred for cleanup by FilterSendNetBufferListsComplete

    // Legacy ring (deprecated - kept for compatibility)
    // Timestamp event ring (section-based mapping)
    BOOLEAN ts_ring_allocated;
    ULONG   ts_ring_id;
    PVOID   ts_ring_buffer;     // System-space view base address
    ULONG   ts_ring_length;     // bytes (requested/actual)
    PMDL    ts_ring_mdl;        // reserved for MDL-based mapping option
    ULONGLONG ts_user_cookie;   // echoed back to UM
    HANDLE  ts_ring_section;    // section handle returned to UM
    SIZE_T  ts_ring_view_size;  // mapped system-space view size

    // Qav (Credit-Based Shaper) last request snapshot (placeholder)
    UCHAR   qav_last_tc;
    ULONG   qav_idle_slope;
    ULONG   qav_send_slope;
    ULONG   qav_hi_credit;
    ULONG   qav_lo_credit;

    /* IEEE 802.1Qbv per-TC launch time snapshot — implements #6 (REQ-F-LAUNCH-001).
     * Indexed by traffic_class (0-7). 0 = never set.
     * Written/read by IOCTL_AVB_SET_LAUNCH_TIME handler; returned as
     * previous_launch_time_ns for UT-LAUNCH-007 register-integrity verification. */
    ULONGLONG last_launch_time[8];

    /* IEEE 802.1AS-2020 §11.3 timestampCorrectionPortDS latency calibration.
     * Set via IOCTL_AVB_SET_PORT_LATENCY.  Both default to 0 (no correction). */
    volatile LONG64 ingress_latency_ns;   /* Added to RX hardware timestamps (signed, ns) */
    volatile LONG64 egress_latency_ns;    /* Added to TX hardware timestamps (signed, ns) */

    /* Adapter's current unicast MAC address — captured at FilterRestart from
     * OID_802_3_CURRENT_ADDRESS.  Used as source MAC bytes [6-11] in injected
     * test packets.  Zero until the first successful FilterRestart. */
    UCHAR source_mac[ETH_LENGTH_OF_ADDRESS];   /* 6 bytes */
    UCHAR source_mac_pad[2];                   /* pad to 8-byte alignment */

    /* NDIS 6.82 TaggedTransmitHw TX timestamp + provenance
    /* Packed TX timestamp record — single 64-bit atomic value encoding both the
     * nanosecond timestamp and its provenance in one InterlockedExchange64 operation.
     *
     * Layout (ULONGLONG view):
     *   Bits 63-61 : provenance   (3 bits; AVB_TX_PROV_* values 0-7; see AVB_TX_RECORD_*)
     *   Bits 60-0  : timestamp_ns (61 bits; up to 2.305e18 ns covers all current Unix+TAI values)
     *
     * Encoding macros (avb_ioctl.h): AVB_TX_RECORD_PACK, AVB_TX_RECORD_GET_TS, AVB_TX_RECORD_GET_PROV
     *
     * Zero value = no record (no SEND_PTP since last GET_TX_TIMESTAMP).
     * When ts=0, prov is irrelevant — PACK always yields 0 for ts=0.
     *
     * Concurrency: a single InterlockedExchange64 makes both fields atomic.
     * Multiple concurrent SEND_PTP writers: last write wins (FIFO semantics; correct).
     * GET_TX_TIMESTAMP reader: single read-and-clear atomically retrieves both fields. */
    volatile LONGLONG last_ndis_tx_record;   /* packed: prov[63:61] | ts_ns[60:0] */

    /* Pre-allocated NBL ring for fast IOCTL_AVB_TEST_SEND_PTP path.
     * Slots are allocated at context creation (AvbCreateMinimalContext) and
     * freed at context teardown.  Each slot is independently recycled on
     * FilterSendNetBufferListsComplete without touching the NDIS pool allocator. */
    AVB_TEST_NBL_SLOT test_nbl_ring[AVB_TEST_NBL_RING_SIZE];

    /*
     * Runtime statistics — queried via IOCTL_AVB_GET_STATISTICS (0x9C40A020).
     * Implements #270 (TEST-STATISTICS-001).
     * Fields are incremented with InterlockedIncrement64 so they are safe
     * from concurrent IOCTL dispatch and NDIS send/receive paths.
     * Layout MUST match AVB_DRIVER_STATISTICS in avb_ioctl.h (192 bytes, ABI 2.0).
     * Original 13 fields (ABI 1.0, 104 bytes) + 11 extended fields (ABI 2.0).
     */
    volatile LONGLONG stats_tx_packets;
    volatile LONGLONG stats_rx_packets;
    volatile LONGLONG stats_tx_bytes;
    volatile LONGLONG stats_rx_bytes;
    volatile LONGLONG stats_phc_query_count;
    volatile LONGLONG stats_phc_adjust_count;
    volatile LONGLONG stats_phc_set_count;
    volatile LONGLONG stats_timestamp_count;
    volatile LONGLONG stats_ioctl_count;
    volatile LONGLONG stats_error_count;
    volatile LONGLONG stats_memory_alloc_failures;
    volatile LONGLONG stats_hardware_faults;
    volatile LONGLONG stats_filter_attach_count;
    /* --- Extended fields (ABI 2.0) — lifecycle and datapath coverage --- */
    volatile LONGLONG stats_filter_pause_count;       /* FilterPause entry count */
    volatile LONGLONG stats_filter_restart_count;     /* FilterRestart entry count */
    volatile LONGLONG stats_filter_detach_count;      /* FilterDetach entry count */
    volatile LONGLONG stats_outstanding_send_nbls;    /* Outstanding send NBL gauge */
    volatile LONGLONG stats_outstanding_receive_nbls; /* Outstanding receive NBL gauge */
    volatile LONGLONG stats_oid_request_count;        /* FilterOidRequest entry count */
    volatile LONGLONG stats_oid_complete_count;       /* FilterOidRequestComplete entry count */
    volatile LONGLONG stats_outstanding_oids;         /* Outstanding OID gauge */
    volatile LONGLONG stats_filter_status_count;      /* FilterStatus entry count */
    volatile LONGLONG stats_filter_net_pnp_count;     /* FilterNetPnPEvent entry count */
    volatile LONGLONG stats_pause_restart_generation; /* Incremented at each FilterPause entry */

    /* ATDECC Entity Event Subscriptions (Issue #236) */
    ATDECC_SUBSCRIPTION atdecc_subscriptions[MAX_ATDECC_SUBSCRIPTIONS];
    NDIS_SPIN_LOCK      atdecc_sub_lock;
    volatile LONG       next_atdecc_sub_id;   /* 1-based monotonic allocator */

    /* VLAN tagging state (Issue #213 — IEEE 802.1Q) */
    avb_u16 vlan_id;
    avb_u8  vlan_pcp;
    avb_u8  vlan_strip_rx;
    avb_u8  vlan_enabled;
    avb_u8  vlan_pad[3];

    /* EEE / LPI state (Issue #223 — IEEE 802.3az) */
    avb_u8  eee_enabled;
    avb_u8  eee_pad[3];
    avb_u32 eee_lpi_timer_us;

    /* PFC state (Issue #219 — IEEE 802.1Qbb) */
    avb_u8  pfc_enabled;
    avb_u8  pfc_priority_mask;
    avb_u8  pfc_pad[2];

    /* SRP stream reservations (Issue #211 — IEEE 802.1Qat) */
    SRP_RESERVATION srp_reservations[MAX_SRP_STREAMS];
    NDIS_SPIN_LOCK  srp_lock;
    volatile LONG   next_srp_handle;  /* 1-based monotonic allocator */

    // Per-adapter list linkage — protected by g_AvbContextListLock
    struct _AVB_DEVICE_CONTEXT *next_context;

    /*
     * IOCTL lifetime tracking — prevents use-after-free during FilterDetach.
     *
     * Protocol:
     *   - Initialized (+ initial reference acquired) in AvbCreateMinimalContext.
     *   - IoAcquireRemoveLock called in device.c under FilterListLock before
     *     each IOCTL dispatch.  The acquire occurs only when the context is
     *     confirmed live in FilterModuleList and hw_state != AVB_HW_TEARDOWN.
     *   - IoReleaseRemoveLock called after each IOCTL completes.
     *   - FilterDetach: sets AVB_HW_TEARDOWN + RemoveEntryList under
     *     FilterListLock, then calls IoReleaseRemoveLockAndWait to drain all
     *     in-flight IOCTLs before AvbCleanupDevice / ExFreePoolWithTag.
     */
    IO_REMOVE_LOCK ioctl_remove_lock;

    /*
     * TAS armed state tracking (fix #328 / test-state-restoration contract).
     * Set to 1 by the IOCTL_AVB_SETUP_TAS handler on successful arm.
     * Used to detect dirty state at FilterPause/FilterDetach and by tests
     * for snapshot/restore verification.
     * Access: InterlockedExchange/InterlockedOr (may be read at DISPATCH_LEVEL).
     */
    volatile LONG tas_armed;   /* AVB_TAS_STATE_CLEAN, _ARMED or _DIRTY (include/avb_ioctl.h) */

    /* One mutating TAS operation per adapter across all handles, claimed at entry without waiting (ADR-TSN-002, #357).
     * Held by IOCTL_AVB_TAS_ACTIVATE, IOCTL_AVB_SETUP_TAS and IOCTL_AVB_DISARM_TAS from their state check to their published
     * state, so two of them can never interleave register writes, rollbacks or state updates. 0 free, 1 held. */
    volatile LONG tas_op_claim;

    /* TAS operation sequence (#350): incremented right after a mutating TAS operation takes tas_op_claim and again right
     * before it releases it (avb_tas_op_claim / avb_tas_op_release), so an odd value means one is running. The read-only
     * IOCTL_AVB_TAS_QUERY_HW compares it before and after its register pass: any change, also an operation that started
     * and finished in between, reports OP_IN_PROGRESS and UNKNOWN slots. Interlocked access only. */
    volatile LONG tas_op_seq;

    /* TAS register access (#45 REQ-F-REG-ACCESS-001, #52 REQ-F-DEVICE-ABS-005; #350): serialises every TAS register write
     * pass of this adapter, together with the TAS record it publishes, against the read pass of IOCTL_AVB_TAS_QUERY_HW.
     * IOCTL_AVB_TAS_ACTIVATE, IOCTL_AVB_SETUP_TAS and IOCTL_AVB_DISARM_TAS hold it exclusively across their device
     * operation and record update, after they took tas_op_claim. The query tries it once in shared mode and never waits:
     * not obtained, it reads nothing and reports OP_IN_PROGRESS. No other lock is taken under it and the code under it
     * does not log; the hold time (from acquisition to release, without any wait for it) is logged after release
     * (avb_tas_reg_unlock). A PHC operation or a device initialization under a retained schedule holds it for its two short
     * publications of tas_retained only, never across its register writes (avb_tas_phc_begin / avb_tas_phc_end, #350). Other
     * register writers, such as the diagnostic register IOCTLs, do not take it (#45 is not implemented for them). */
    EX_SPIN_LOCK tas_reg_lock;

    /* The schedule and commit bracket the last TAS commit of this context left (#350, C6 of #365; src/avb_tas_retained.h). Written
     * under tas_meta_order and tas_reg_lock exclusive, in the lock section that also publishes the record or the generation it
     * belongs to; read under tas_reg_lock. Zero in a new context (#352 R1 L11): nothing retained. */
    AVB_TAS_RETAINED tas_retained;

    /* Event sequence of this context (#365 K8 events decision 2026-11-26, C; src/avb_tas_retained.h). Advanced by FilterStatus for every
     * NDIS_STATUS_LINK_STATE, interlocked only (DISPATCH_LEVEL, no lock); read by an activation before its first register write and by
     * the query after its register pass. 0 in a new context; AVB_TAS_EVSEQ_LOST: tracking lost. Reset, power and pause are not counted
     * yet, so runtime coverage (decision E) cannot hold */
    volatile LONG64 tas_event_seq;

    /* Lifecycle protection of IOCTL_AVB_TAS_QUERY_HW's register pass (#350): the query reads registers only while it
     * holds this rundown, and reads nothing when it cannot acquire it. FilterPause waits for the current holders before it
     * publishes FilterPausing, so a query register pass happens only while the filter is FilterRunning. FilterRestart
     * re-arms it only after a successful hardware bring-up. Run down from allocation until then. */
    EX_RUNDOWN_REF tas_query_rundown;
    volatile LONG tas_query_armed;   /* 1 between a successful bring-up in FilterRestart and the next FilterPause */

    /* Initialization ownership (#404 part 2; #12 amendment 2026-11-12 row "Another initialization running"): one hardware
     * initialization per adapter at a time, claimed at entry without waiting by AvbBringUpHardware, AvbEnsureDeviceReady's
     * intel_init path and IOCTL_AVB_INIT_DEVICE (AvbInitClaim / AvbInitRelease). A competing caller gets STATUS_DEVICE_BUSY
     * before any hardware access or context write; FilterRestart instead waits for it, bounded (AvbBringUpHardwareWaitOwner).
     * 0 free, 1 held. Interlocked access only. */
    volatile LONG init_owner;

    /* Last programmed TAS GCL parameters (valid when tas_armed==1).
     * Populated by IOCTL_AVB_SETUP_TAS on success; cleared by IOCTL_AVB_DISARM_TAS. */
    struct tsn_tas_config last_tas_config;

    /* TAS metadata of this adapter context (#352 R1 L1-L5, L11-L13; #365 13.3, R7 step 4). The epoch is a non-zero value from
     * the kernel cryptographic random source, distinct from the epochs of all live contexts of this driver load, set once at
     * creation (AvbCreateMinimalContext) and constant afterwards; 0 means metadata unavailable (bounded random-generation
     * failure), and then generation stays 0 too. The generation starts at 1 and advances exactly once per logical TAS mutation
     * that attempted a register write (L7, L9) and once per PHC reseed that invalidated a retained schedule (L10), never wraps
     * (L12). It advances only under tas_meta_order, for a TAS mutation also under tas_op_claim and published before the claim is
     * released (L8). The query reads both without waiting (avb_tas_meta_read). Interlocked access only. */
    avb_u64 tas_context_epoch;
    volatile LONG64 tas_generation;

    /* TAS metadata order (#357 F1/F2; #352 R1 L8, L10, L12): one total order of the TAS mutations and the PHC reseeds of this
     * adapter. TAS_ACTIVATE, SETUP_TAS and DISARM_TAS hold it from their metadata check or L12 decision to their published state;
     * SET_TIMESTAMP and PHC_OFFSET_ADJUST hold it from their PHC read and retained-schedule sample to the PHC write and its
     * transition; a device initialization holds it around the device call only (AvbDeviceInitOrdered), with the resource discovery
     * and the #412 hooks outside, which need PASSIVE_LEVEL. So a reseed never writes on a sample that a commit has overtaken (F1),
     * and an L12 decision and its increment are one step against every other writer (F2). Order: tas_op_claim or init_owner, then
     * this, then tas_reg_lock. Acquired by waiting, never BUSY; the PHC path takes no claim, so there is no cycle. Raises to
     * APC_LEVEL: the code under it must not need PASSIVE_LEVEL. */
    FAST_MUTEX tas_meta_order;

    /* A schedule committed under explicit unverified acceptance (#365 R4, #362 amendment) is retained: the query reports
     * AVB_TAS_FLAG_UNVERIFIED_CONFIG_ACTIVE. Set when such a commit leaves a schedule; cleared only when the retained state is
     * actually removed (a successful disarm), not because another request failed. A new context starts with 0. Interlocked. */
    volatile LONG tas_unverified_active;

#if AVB_DBG_PHC_HOLD
    /* #505 Debug-only PHC reseed hold control (IOCTL_AVB_DEBUG_PHC_RESEED_HOLD). dbg_phc_lock guards dbg_phc and
     * dbg_phc_deadline; it is held only for short field updates, never while waiting and never with logging. dbg_phc holds
     * the current or last arm's evidence in its wire layout. dbg_seq is the per-context marker counter (Interlocked). A held
     * PHC reseed keeps the IOCTL remove lock, so a detach waits for the bounded hold to end. */
    KSPIN_LOCK dbg_phc_lock;
    AVB_DEBUG_PHC_HOLD_REQUEST dbg_phc;
    ULONGLONG dbg_phc_deadline;   /* KeQueryInterruptTime (100 ns) at which an unused arm expires */
    avb_u64 dbg_phc_next_arm;
    avb_u64 dbg_phc_write_arm;    /* arm whose held reseed's write is still in flight (0 = none); ARM is BUSY meanwhile */
    volatile LONG64 dbg_seq;
    avb_u32 dbg_phc_td_state;     /* #505 r4: control state where FilterDetach starts the remove-lock drain (under dbg_phc_lock) */
    avb_u64 dbg_phc_td_seq;       /* #505 r4: marker taken there (under dbg_phc_lock); 0 = no detach began */
    /* #505 r8: the PHC_OFFSET_ADJUST record. dbg_phc_op is the published one (under dbg_phc_lock). dbg_phc_op_work is built by that
     * handler alone, under tas_meta_order, without a lock. dbg_phc_op_trace/_thread are set by it only around its PHC write call:
     * AvbDbgPhcTracedMmioWrite records into the work record only on that thread. */
    AVB_DEBUG_PHC_OP_RECORD dbg_phc_op;
    AVB_DEBUG_PHC_OP_RECORD dbg_phc_op_work;
    PAVB_DEBUG_PHC_OP_RECORD volatile dbg_phc_op_trace;
    PKTHREAD volatile dbg_phc_op_thread;
#endif
} AVB_DEVICE_CONTEXT, *PAVB_DEVICE_CONTEXT;

#if AVB_DBG_PHC_HOLD
/* #505 r4 Debug-only teardown record of the PHC reseed hold control: FilterDetach calls Enter after the context is marked TEARDOWN
 * and immediately before IoReleaseRemoveLockAndWait; AvbCleanupDevice calls Released immediately before it frees the context (#505 r5;
 * PASSIVE_LEVEL). The record is kept per NET_LUID and reported by AVB_DEBUG_PHC_HOLD_TEARDOWN on the adapter's next context */
VOID AvbDbgPhcTeardownEnter(_In_ PAVB_DEVICE_CONTEXT ctx);
VOID AvbDbgPhcTeardownReleased(_In_ PAVB_DEVICE_CONTEXT ctx);

/* #505 r8 Debug-only: the device's MMIO write of the I226 PHC set sequence. The same ndis_platform_ops.mmio_write; when the
 * PHC_OFFSET_ADJUST record is being taken on the calling thread, also its QPC bracket into that record. No lock, no output */
int AvbDbgPhcTracedMmioWrite(_In_ device_t *dev, _In_ avb_u32 offset, _In_ avb_u32 value);

/* #505 r8 Debug-only: intel_gettime (unchanged behaviour), also reporting which of its branches gave the value
 * (AVB_DEBUG_PHC_OP_SRC_DEVICE / _PLATFORM / _SYSTEM_TIME; source may be NULL). intel_gettime calls it with NULL */
int intel_gettime_reported(device_t *dev, clockid_t clk_id, ULONGLONG *curtime, struct timespec *system_time, avb_u32 *source);
#endif

/*
 * Per-open-instance context (#404; P2 step 3, logs/issue352-20261117/DELIVERY-PLAN-r3-20261117.md, recorded decisions r5):
 * one per open instance of the control device, i.e. per file object (duplicated or inherited handles share it). Allocated at
 * IRP_MJ_CREATE (CREATE fails with STATUS_INSUFFICIENT_RESOURCES without it), held in FileObject->FsContext2, freed at
 * IRP_MJ_CLOSE only (never at IRP_MJ_CLEANUP: cleanup and cancellation stay with #401). FileObject->FsContext keeps the
 * adapter binding set by OPEN_ADAPTER. It holds this instance's INIT_DEVICE success marker (#404 part 2) and #352's operation
 * records (store decision 2026-11-26).
 */
#define AVB_OPEN_INSTANCE_TAG 'AvbO'

typedef struct _AVB_OPEN_INSTANCE {
    /* 1 after this open instance's successful IOCTL_AVB_INIT_DEVICE, else 0; set only under the adapter's initialization
     * ownership (AVB_DEVICE_CONTEXT.init_owner) and before it is released. Interlocked access only */
    volatile LONG init_succeeded;

    /* #352: the completed IOCTL_AVB_TAS_ACTIVATE records and the active id reservations of this instance. tas_store_lock (initialized
     * at IRP_MJ_CREATE) guards tas_store; it is held only for one avb_tas_store_* call (step 1b reservation, publication, lookup copy),
     * never across the adapter claim, the adapter locks, MMIO, a wait or logging. Freed with the instance at IRP_MJ_CLOSE, when no IRP
     * of the instance is outstanding */
    KSPIN_LOCK tas_store_lock;
    AVB_TAS_OP_STORE tas_store;
} AVB_OPEN_INSTANCE, *PAVB_OPEN_INSTANCE;

/*========================================================================
 * Global context registry
 *
 * g_AvbContext        – the currently *selected* adapter (used by IOCTLs that
 *                       do not carry a per-adapter handle).  Writable only under
 *                       g_AvbContextListLock.
 *
 * g_AvbContextList    – head of a singly-linked list of ALL attached adapter
 *                       contexts (linked via AVB_DEVICE_CONTEXT::next_context).
 *                       Protected by g_AvbContextListLock.
 *
 * g_AvbContextListLock – NDIS spin lock protecting both g_AvbContext and
 *                        g_AvbContextList.  Acquired at DISPATCH_LEVEL.
 *=======================================================================*/
extern PAVB_DEVICE_CONTEXT g_AvbContext;
extern PAVB_DEVICE_CONTEXT g_AvbContextList;
extern NDIS_SPIN_LOCK      g_AvbContextListLock;

/*========================================================================
 * Device lifecycle & IOCTL handling
 *=======================================================================*/
/**
 * @brief Initialize AVB device context and bind to an Intel miniport filter instance.
 * @param FilterModule Pointer to NDIS filter module instance.
 * @param AvbContext Pointer to receive allocated AVB device context.
 * @param InitOrigin AVB_INITFAULT_ORIGIN_* of the caller (include/avb_init_fault_dbg.h): which path started the
 *        initialization attempt. Used only by the Debug-only #412 fault mechanism; no effect on behaviour.
 * @return NTSTATUS STATUS_SUCCESS on success or appropriate NTSTATUS error.
 */
NTSTATUS AvbInitializeDevice(
    _In_ PMS_FILTER FilterModule,
    _Outptr_ PAVB_DEVICE_CONTEXT *AvbContext,
    _In_ ULONG InitOrigin
);

/**
 * @brief Re-run hardware bring-up (capabilities + intel_init) without re-mapping BAR0.
 * Safe to call when BAR0 is already mapped (AvbPerformBasicInitialization returns early).
 * Use after S3/S4 resume to restore TIMINCA, TSAUXC, and TSYNCRXCTL/TSYNCTXCTL, which
 * are reset to 0 by the hardware power cycle.
 * @note Runs at PASSIVE_LEVEL; intel_init/init_ptp perform MMIO and a short delay.
 * @param Ctx Device context.
 * @param InitOrigin AVB_INITFAULT_ORIGIN_* of the caller; Debug-only #412 attribution, no effect on behaviour.
 * @return NTSTATUS STATUS_SUCCESS or error.
 */
NTSTATUS AvbBringUpHardware(
    _Inout_ PAVB_DEVICE_CONTEXT Ctx,
    _In_ ULONG InitOrigin
);

/**
 * @brief AvbBringUpHardware for a lifecycle owner that must not skip its bring-up (#404 part 2, PR #469 review): while
 *        another initialization owns the adapter it waits (PASSIVE_LEVEL only, bounded by AVB_INIT_OWNER_WAIT_MS), then runs
 *        the bring-up under the ownership. Used by FilterRestart, whose bring-up is the S3/S4 resume re-initialization and
 *        reopens the #350 TAS query gate; the "STATUS_DEVICE_BUSY, no wait" contract row applies to INIT_DEVICE clients.
 * @return the bring-up's status, or STATUS_DEVICE_BUSY only when the bound expired (or not at PASSIVE_LEVEL).
 */
NTSTATUS AvbBringUpHardwareWaitOwner(
    _Inout_ PAVB_DEVICE_CONTEXT Ctx,
    _In_ ULONG InitOrigin
);

/*========================================================================
 * #412: Debug-only adapter-initialization fault mechanism (src/avb_init_fault_dbg.c, include/avb_init_fault_dbg.h)
 * Every intel_init call site of the adapter lifecycle brackets the call with AvbInitFaultEnter / AvbInitFaultExit. Only
 * AVB_INITFAULT_SITE_BASIC consumes armed actions; the other sites are recorded. In a Release build both are inline
 * functions without effect, so the Release driver contains no arm, no registry access and no wait.
 *=======================================================================*/
typedef struct AVB_INITFAULT_CALL {
    BOOLEAN active;                 /* the attempt is on the armed adapter and its record will be written */
    AVB_INITFAULT_RECORD rec;
} AVB_INITFAULT_CALL, *PAVB_INITFAULT_CALL;

#if DBG
/** DriverEntry, PASSIVE_LEVEL: remembers <RegistryPath>\Parameters; the mechanism is inert until this ran */
VOID AvbInitFaultSetRegistryPath(_In_ PUNICODE_STRING RegistryPath);
/** Before an intel_init call. Returns the AVB_INITFAULT_ACT_* applied; on ACT_FAIL the caller must not call intel_init and
 *  must treat the attempt as failed (intel_init result -1). A HOLD has already been waited out when this returns */
ULONG AvbInitFaultEnter(_In_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG Origin, _In_ ULONG Site, _Out_ PAVB_INITFAULT_CALL Call);
/** After the intel_init call (or its replacement): writes the attempt's record for the test */
VOID AvbInitFaultExit(_In_ PAVB_DEVICE_CONTEXT Ctx, _Inout_ PAVB_INITFAULT_CALL Call, _In_ int InitResult);
/** IOCTL_AVB_DBG_INITFAULT_CONTROL (METHOD_BUFFERED, PASSIVE_LEVEL): ARM / DISARM / CLEAR_UNCONSUMED under the admission lock.
 *  The handler does not wait for in-flight attempts to drain (the executable performs that bounded drain); it only takes the
 *  admission lock. Code defined in include/avb_ioctl.h; a Release driver rejects it with STATUS_INVALID_DEVICE_REQUEST */
NTSTATUS AvbInitFaultControl(_Inout_ PVOID Buffer, _In_ ULONG InLen, _In_ ULONG OutLen, _Out_ ULONG *Info);
#else
static __inline VOID AvbInitFaultSetRegistryPath(_In_ PUNICODE_STRING RegistryPath) { UNREFERENCED_PARAMETER(RegistryPath); }
static __inline ULONG AvbInitFaultEnter(_In_ PAVB_DEVICE_CONTEXT Ctx, _In_ ULONG Origin, _In_ ULONG Site, _Out_ PAVB_INITFAULT_CALL Call)
{
    UNREFERENCED_PARAMETER(Ctx); UNREFERENCED_PARAMETER(Origin); UNREFERENCED_PARAMETER(Site);
    Call->active = FALSE;
    return AVB_INITFAULT_ACT_NONE;
}
static __inline VOID AvbInitFaultExit(_In_ PAVB_DEVICE_CONTEXT Ctx, _Inout_ PAVB_INITFAULT_CALL Call, _In_ int InitResult)
{
    UNREFERENCED_PARAMETER(Ctx); UNREFERENCED_PARAMETER(Call); UNREFERENCED_PARAMETER(InitResult);
}
#endif

/**
 * @brief Stop all periodic timers/DPCs for an AVB device context.
 * Must be called from FilterPause to prevent MMIO reads on powered-down hardware (0x9F fix).
 * Safe to call if timers are already stopped (idempotent).
 * @param AvbContext Device context (may be NULL).
 */
VOID AvbStopTimers(
    _In_opt_ PAVB_DEVICE_CONTEXT AvbContext
);

/**
 * @brief Restart periodic timers if active subscriptions exist (call from FilterRestart).
 * @param AvbContext Device context (may be NULL).
 */
VOID AvbRestartTimers(
    _In_opt_ PAVB_DEVICE_CONTEXT AvbContext
);

/**
 * @brief Cleanup and free an AVB device context.
 * @param AvbContext Device context returned by AvbInitializeDevice (may be NULL).
 */
VOID AvbCleanupDevice(
    _In_opt_ PAVB_DEVICE_CONTEXT AvbContext
);

/** @brief Debug trace of the adapter's transmit enable state at a lifecycle stage; read-only, no-op in Release (#328). */
VOID AvbTraceTxState(_In_ PAVB_DEVICE_CONTEXT Ctx, _In_ const char *Stage);

/** * @brief Cleanup timestamp subscriptions for a file object in one adapter context.
 * @param FileObject File object being closed.
 * @param AvbContext Adapter context to clean (caller holds its ioctl_remove_lock).
 * Implements: Issue #13 (REQ-F-TS-SUB-001) Task 5 - Option B
 */
VOID AvbCleanupFileSubscriptionsForContext(
    _In_ PFILE_OBJECT      FileObject,
    _In_ PAVB_DEVICE_CONTEXT AvbContext
);

/**
 * @brief Post timestamp event to all matching subscriptions (Task 6c).
 * @param event_type One of TS_EVENT_* constants (RX_TIMESTAMP, TX_TIMESTAMP, etc.)
 * @param timestamp_ns Hardware timestamp in nanoseconds
 * @param vlan_id VLAN ID (0xFFFF if no VLAN tag)
 * @param pcp Priority Code Point (0xFF if not applicable)
 * @param queue RX/TX queue number
 * @param packet_length Packet length in bytes
 * @param trigger_source Timer index or GPIO pin (for target time/aux events)
 * Implements: Issue #13 (REQ-F-TS-SUB-001) Task 6c - Event posting helper
 */
VOID AvbPostTimestampEvent(    _In_ PVOID AvbContextParam,    _In_ avb_u32 event_type,
    _In_ avb_u64 timestamp_ns,
    _In_ avb_u16 vlan_id,
    _In_ avb_u8 pcp,
    _In_ avb_u8 queue,
    _In_ avb_u16 packet_length,
    _In_ avb_u8 trigger_source,
    _In_ avb_i64 correction_field
);

/** * @brief Handle an incoming DeviceIoControl IRP targeting the AVB filter device.
 * @param AvbContext Device context.
 * @param Irp Pointer to IRP from I/O manager.
 * @return NTSTATUS from processing.
 */
/* Fast-path SEND_PTP core — called by both the IRP handler and FastIoDeviceControl.
 * Caller must have validated activeContext != NULL and test_req != NULL / accessible.
 * On success: test_req->timestamp_ns, ->phc_at_send_ns, ->packets_sent, ->status are written.
 * V2 fields (ts_provenance/_reserved) written only when out_len >= sizeof(AVB_TEST_SEND_PTP_REQUEST). */
NTSTATUS AvbSendPtpCore(
    _In_ PAVB_DEVICE_CONTEXT activeContext,
    _Inout_ PAVB_TEST_SEND_PTP_REQUEST test_req,
    _In_ ULONG out_len
);

NTSTATUS AvbHandleDeviceIoControl(
    _In_ PAVB_DEVICE_CONTEXT AvbContext,
    _In_ PIRP Irp
);

/*========================================================================
 * BAR0 hardware resource discovery (NDIS patterns)
 *=======================================================================*/
/**
 * @brief Discover Intel controller BAR0 physical address and length from filter module resources.
 * @param FilterModule NDIS filter module.
 * @param Bar0Address Output physical address of BAR0.
 * @param Bar0Length Output length (bytes) of BAR0 region.
 * @return NTSTATUS STATUS_SUCCESS or error.
 */
NTSTATUS AvbDiscoverIntelControllerResources(
    _In_ PMS_FILTER FilterModule,
    _Out_ PPHYSICAL_ADDRESS Bar0Address,
    _Out_ PULONG Bar0Length
);

/**
 * @brief Read the actual PCI Vendor ID and Device ID from hardware config space.
 *
 * AvbIsSupportedIntelController() returns a representative family DID based on
 * friendly-name matching (e.g. INTEL_DEV_I219_LM = 0x15B7 for all I219 variants).
 * This function reads the authoritative DID from PCI config register 0x00 via the
 * PDO path.  AvbInitializeDevice() calls this after AvbCreateMinimalContext() to
 * correct pci_device_id to the real hardware value (e.g. 0x15BB for I219-LM4).
 *
 * @param FilterModule NDIS filter module.
 * @param OutVendorId  Receives actual PCI Vendor ID.
 * @param OutDeviceId  Receives actual PCI Device ID.
 * @return STATUS_SUCCESS on success; caller retains representative DID on failure.
 */
NTSTATUS AvbReadActualPciIds(
    _In_  PMS_FILTER FilterModule,
    _Out_ USHORT*    OutVendorId,
    _Out_ USHORT*    OutDeviceId
);

/**
 * @brief Convenience initializer that performs BAR0 discovery then device initialization.
 * @param FilterModule NDIS filter module.
 * @param AvbContext Receives created context.
 * @return NTSTATUS.
 */
NTSTATUS AvbInitializeDeviceWithBar0Discovery(
    _In_ PMS_FILTER FilterModule,
    _Outptr_ PAVB_DEVICE_CONTEXT *AvbContext
);

/**
 * @brief Alternative BAR0 discovery path (fallback enumeration strategy).
 * @param FilterModule NDIS filter module.
 * @param Bar0Address Output BAR0 physical address.
 * @param Bar0Length Output BAR0 size.
 * @return NTSTATUS.
 */
NTSTATUS AvbDiscoverIntelControllerResourcesAlternative(
    _In_ PMS_FILTER FilterModule,
    _Out_ PPHYSICAL_ADDRESS Bar0Address,
    _Out_ PULONG Bar0Length
);

/**
 * @brief Read a DWORD from the device's PCIe config space via BUS_INTERFACE_STANDARD.
 * Supports the full 4 KB PCIe config space (0x000-0xFFC), including Extended
 * Capabilities (0x100-0xFFC).  Must be called at PASSIVE_LEVEL.
 */
NTSTATUS AvbPciReadConfigDwordViaBusInterface(
    _In_  PMS_FILTER FilterModule,
    _In_  ULONG      Offset,
    _Out_ ULONG     *Value
);

/**
 * @brief Write a DWORD to the device's PCIe config space via BUS_INTERFACE_STANDARD.
 * Supports the full 4 KB PCIe config space (0x000-0xFFC), including Extended
 * Capabilities (0x100-0xFFC).  Must be called at PASSIVE_LEVEL.
 */
NTSTATUS AvbPciWriteConfigDwordViaBusInterface(
    _In_ PMS_FILTER FilterModule,
    _In_ ULONG      Offset,
    _In_ ULONG      Value
);

/*========================================================================
 * Real hardware memory mapping
 *=======================================================================*/
/**
 * @brief Map Intel controller MMIO register space (BAR0) into system virtual address space.
 * @param AvbContext Device context.
 * @param PhysicalAddress Physical BAR0 base.
 * @param Length Length (bytes) to map.
 * @return NTSTATUS STATUS_SUCCESS if mapped.
 */
NTSTATUS AvbMapIntelControllerMemory(
    _In_ PAVB_DEVICE_CONTEXT AvbContext,
    _In_ PHYSICAL_ADDRESS PhysicalAddress,
    _In_ ULONG Length
);

/**
 * @brief Unmap previously mapped controller MMIO space.
 * @param AvbContext Device context.
 */
VOID AvbUnmapIntelControllerMemory(
    _In_ PAVB_DEVICE_CONTEXT AvbContext
);

/*========================================================================
 * Low-level real hardware accessors
 *=======================================================================*/
/**
 * @brief Read 32-bit MMIO register from real hardware.
 * @param dev Intel library device wrapper.
 * @param offset Byte offset into BAR0.
 * @param value Output register value.
 * @return 0 on success, negative errno style on failure.
 */
int AvbMmioReadReal(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _Out_ ULONG *value
);

/**
 * @brief Write 32-bit MMIO register.
 */
int AvbMmioWriteReal(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _In_ ULONG value
);

/**
 * @brief Read raw IEEE 1588 timestamp registers and compose 64-bit value.
 */
int AvbReadTimestampReal(
    _In_ device_t *dev,
    _Out_ ULONGLONG *timestamp
);

/**
 * @brief Read DWORD from PCI configuration space (filter mediated).
 */
int AvbPciReadConfigReal(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _Out_ ULONG *value
);

/**
 * @brief Attempt to write PCI configuration dword (not supported in filter context).
 */
int AvbPciWriteConfigReal(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _In_ ULONG value
);

/*========================================================================
 * Platform wrapper ops (selected by Intel library)
 *=======================================================================*/
NTSTATUS AvbPlatformInit(
    _In_ device_t *dev
);
VOID AvbPlatformCleanup(
    _In_ device_t *dev
);
int AvbPciReadConfig(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _Out_ ULONG *value
);
int AvbPciWriteConfig(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _In_ ULONG value
);
int AvbMmioRead(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _Out_ ULONG *value
);
int AvbMmioWrite(
    _In_ device_t *dev,
    _In_ ULONG offset,
    _In_ ULONG value
);
int AvbMdioRead(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _Out_ USHORT *value
);
int AvbMdioWrite(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _In_ USHORT value
);
int AvbReadTimestamp(
    _In_ device_t *dev,
    _Out_ ULONGLONG *timestamp
);

/*========================================================================
 * MDIO accessors (real hardware)
 *=======================================================================*/
int AvbMdioReadReal(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _Out_ USHORT *value
);
int AvbMdioWriteReal(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _In_ USHORT value
);
int AvbMdioReadI219DirectReal(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _Out_ USHORT *value
);
int AvbMdioWriteI219DirectReal(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _In_ USHORT value
);

/* Legacy/direct wrappers (to be unified) */
int AvbMdioReadI219Direct(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _Out_ USHORT *value
);
int AvbMdioWriteI219Direct(
    _In_ device_t *dev,
    _In_ USHORT phy_addr,
    _In_ USHORT reg_addr,
    _In_ USHORT value
);

/*========================================================================
 * Helper / discovery utilities
 *=======================================================================*/
PMS_FILTER AvbFindIntelFilterModule(VOID);

BOOLEAN AvbIsIntelDevice(
    _In_ USHORT vendor_id,
    _In_ USHORT device_id
);
BOOLEAN AvbIsFilterIntelAdapter(
    _In_ PMS_FILTER FilterInstance
);
intel_device_type_t AvbGetIntelDeviceType(
    _In_ USHORT device_id
);
BOOLEAN AvbIsSupportedIntelController(
    _In_ PMS_FILTER FilterModule,
    _Out_opt_ USHORT* OutVendorId,
    _Out_opt_ USHORT* OutDeviceId
);

// Enhanced I210 PTP initialization and context management
NTSTATUS AvbI210EnsureSystimRunning(PAVB_DEVICE_CONTEXT context);
BOOLEAN AvbVerifyHardwareContext(PAVB_DEVICE_CONTEXT context);
NTSTATUS AvbForceContextReinitialization(PAVB_DEVICE_CONTEXT context);

#endif // _AVB_INTEGRATION_H_
