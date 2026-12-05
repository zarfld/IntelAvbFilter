#pragma once

/*
 * Shared IOCTL ABI for Intel AVB Filter Driver
 * Used by kernel-mode driver and user-mode clients (AVBServices, tests)
 */

#ifdef __cplusplus
extern "C" {
#endif

/* ABI versioning for coordination across components */
/* ABI 2.0: AVB_DRIVER_STATISTICS extended from 13 fields (104 bytes) to
 *          24 fields (192 bytes) to support lifecycle/datapath coverage.
 *          Old clients (v1.x) must be recompiled against this header.
 * ABI 2.1: IOCTL_AVB_TAS_QUERY_HW (0x0017602C) is served (#350). A compatible addition, so the minor version rises
 *          (#64, DES-C-TAS-010 3.3); no existing structure or code changes. The query's own structure is
 *          AVB_TAS_QUERY_VERSION 2 (#365 Amendment 1, a semantic change of hw_read PARTIAL), 536 bytes; it carries its
 *          own version (3.4), so the ABI version does not change with it.
 * ABI 2.2: IOCTL_AVB_TAS_ACTIVATE is served as the versioned 0x80C request AVB_TAS_OP_REQUEST (#357 atomic cutover, #365
 *          13.1, R4: "API service-version changes happen when the operation is served"). Function 71 (0x0017811C, 80-byte
 *          request) is withdrawn in the same change, never served alongside 0x80C; it was never released. The query layout and
 *          AVB_TAS_OP_VERSION 1 are unchanged. */
#define AVB_IOCTL_ABI_VERSION 0x00020002u

/* Bring in SSOT TSN/PTM types */
/* Relative include path (header lives in include/, external path is sibling) */
#include "../external/intel_avb/lib/intel.h"

/* Basic fixed-width types for UM/KM */
#if defined(_KERNEL_MODE)
  #include <ntdef.h>
  typedef UINT8   avb_u8;
  typedef UINT16  avb_u16;
  typedef UINT32  avb_u32;
  typedef UINT64  avb_u64;
  typedef INT32   avb_i32;
  typedef INT64   avb_i64;
#else
  #include <stdint.h>
  typedef uint8_t   avb_u8;
  typedef uint16_t  avb_u16;
  typedef uint32_t  avb_u32;
  typedef uint64_t  avb_u64;
  typedef int32_t   avb_i32;
  typedef int64_t   avb_i64;
#endif

/* Optional request header carried at the start of IOCTL payloads to convey ABI info */
typedef struct AVB_REQUEST_HEADER {
    avb_u32 abi_version;   /* must match AVB_IOCTL_ABI_VERSION major */
    avb_u32 header_size;   /* sizeof(AVB_REQUEST_HEADER) when present */
} AVB_REQUEST_HEADER, *PAVB_REQUEST_HEADER;

/* Driver version query response (Issue #64, #273)
 * Used by IOCTL_AVB_GET_VERSION (0x9C40A000)
 * No input buffer required.
 * 
 * Version format: Major.Minor.Build.Revision
 *   Major.Minor = API version (manually set when API changes)
 *   Build       = Incrementing build counter (set by CI/CD or build infrastructure)
 *   Revision    = Source control commit count or patch number (set by CI/CD)
 * 
 * Build and Revision default to 0 if not set by build infrastructure.
 * See src/avb_version.h for infrastructure integration.
 */
typedef struct _IOCTL_VERSION {
    avb_u16 Major;     /* API version - breaking changes (manually set) */
    avb_u16 Minor;     /* API version - compatible additions (manually set) */
    avb_u16 Build;     /* Incrementing build counter (default: 0) */
    avb_u16 Revision;  /* Source control commit count or patch number (default: 0) */
    avb_u16 Flags;     /* Build configuration flags (see AVB_VERSION_FLAG_*) */
    avb_u16 Reserved;  /* Reserved, must be zero */
} IOCTL_VERSION, *PIOCTL_VERSION;

/* Build configuration flags returned in IOCTL_VERSION.Flags */
#define AVB_VERSION_FLAG_DEBUG_BUILD  0x0001u  /* Driver was built in Debug configuration (DBG=1) */

/* IOCTL macro (METHOD_BUFFERED) */
#ifndef _NDIS_CONTROL_CODE
  #include <winioctl.h>
  #define _NDIS_CONTROL_CODE(Request,Method) \
          CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, (Request), (Method), FILE_ANY_ACCESS)
#endif

/* AVB-specific IOCTLs (must match kernel) */
/* Version query IOCTL - MUST be first (Issue #64, #273) */
/* NOTE: _NDIS_CONTROL_CODE values use CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD=0x17, fn, METHOD_BUFFERED, FILE_ANY_ACCESS).
 * Modern WDK (10.0.26100+) ndis.h does NOT define _NDIS_CONTROL_CODE, so both kernel and user-mode code
 * use the fallback definition below.  Formula: 0x170000 | (fn << 2).
 * Previously incorrect inline comments (0x9C40Axxx) referred to an older NDIS-header definition—removed. */
#define IOCTL_AVB_GET_VERSION           _NDIS_CONTROL_CODE(0x800, METHOD_BUFFERED)  /* 0x00172000 */
#define IOCTL_AVB_INIT_DEVICE           _NDIS_CONTROL_CODE(20, METHOD_BUFFERED)
#define IOCTL_AVB_GET_DEVICE_INFO       _NDIS_CONTROL_CODE(21, METHOD_BUFFERED)
#ifndef NDEBUG
/* Debug-only IOCTLs - Provide raw register access for diagnostics.
 * These are DISABLED in Release builds for security.
 * Use proper abstractions (ADJUST_FREQUENCY, GET_CLOCK_CONFIG) in production. */
#define IOCTL_AVB_READ_REGISTER         _NDIS_CONTROL_CODE(22, METHOD_BUFFERED)
#define IOCTL_AVB_WRITE_REGISTER        _NDIS_CONTROL_CODE(23, METHOD_BUFFERED)
#endif
#define IOCTL_AVB_GET_TIMESTAMP         _NDIS_CONTROL_CODE(24, METHOD_BUFFERED)
#define IOCTL_AVB_SET_TIMESTAMP         _NDIS_CONTROL_CODE(25, METHOD_BUFFERED)
#define IOCTL_AVB_SETUP_TAS             _NDIS_CONTROL_CODE(26, METHOD_BUFFERED)
#define IOCTL_AVB_SETUP_FP              _NDIS_CONTROL_CODE(27, METHOD_BUFFERED)
#define IOCTL_AVB_SETUP_PTM             _NDIS_CONTROL_CODE(28, METHOD_BUFFERED)
#define IOCTL_AVB_MDIO_READ             _NDIS_CONTROL_CODE(29, METHOD_BUFFERED)
#define IOCTL_AVB_MDIO_WRITE            _NDIS_CONTROL_CODE(30, METHOD_BUFFERED)
#define IOCTL_AVB_ENUM_ADAPTERS         _NDIS_CONTROL_CODE(31, METHOD_BUFFERED)
#define IOCTL_AVB_OPEN_ADAPTER          _NDIS_CONTROL_CODE(32, METHOD_BUFFERED)
#define IOCTL_AVB_TS_SUBSCRIBE          _NDIS_CONTROL_CODE(33, METHOD_BUFFERED)
#define IOCTL_AVB_TS_RING_MAP           _NDIS_CONTROL_CODE(34, METHOD_BUFFERED)
#define IOCTL_AVB_TS_UNSUBSCRIBE        _NDIS_CONTROL_CODE(46, METHOD_BUFFERED)  /* Cleanup subscription slot */
#define IOCTL_AVB_SETUP_QAV             _NDIS_CONTROL_CODE(35, METHOD_BUFFERED)
#ifdef AVB_DEV_SIMULATION
#define IOCTL_AVB_REG_READ_UBER         _NDIS_CONTROL_CODE(36, METHOD_BUFFERED)
#endif
#define IOCTL_AVB_GET_HW_STATE          _NDIS_CONTROL_CODE(37, METHOD_BUFFERED)
#define IOCTL_AVB_ADJUST_FREQUENCY      _NDIS_CONTROL_CODE(38, METHOD_BUFFERED)
#define IOCTL_AVB_GET_CLOCK_CONFIG      _NDIS_CONTROL_CODE(45, METHOD_BUFFERED)  /* Changed from 39 to 45 - testing if 0x9C blocked */
#define IOCTL_AVB_SET_HW_TIMESTAMPING   _NDIS_CONTROL_CODE(40, METHOD_BUFFERED)
#define IOCTL_AVB_SET_RX_TIMESTAMP      _NDIS_CONTROL_CODE(41, METHOD_BUFFERED)
#define IOCTL_AVB_SET_QUEUE_TIMESTAMP   _NDIS_CONTROL_CODE(42, METHOD_BUFFERED)
#define IOCTL_AVB_SET_TARGET_TIME       _NDIS_CONTROL_CODE(47, METHOD_BUFFERED)  /* Use code 47 (next available after 46) - bypasses Windows interception */
#define IOCTL_AVB_GET_AUX_TIMESTAMP     _NDIS_CONTROL_CODE(44, METHOD_BUFFERED)
#define IOCTL_AVB_PHC_OFFSET_ADJUST     _NDIS_CONTROL_CODE(48, METHOD_BUFFERED)  /* PHC time offset adjustment (nanosecond-precision) */
#define IOCTL_AVB_GET_TX_TIMESTAMP      _NDIS_CONTROL_CODE(49, METHOD_BUFFERED)  /* Get TX timestamp for performance testing */
#define IOCTL_AVB_GET_RX_TIMESTAMP      _NDIS_CONTROL_CODE(50, METHOD_BUFFERED)  /* Get RX timestamp for performance testing */
#define IOCTL_AVB_TEST_SEND_PTP         _NDIS_CONTROL_CODE(51, METHOD_BUFFERED)  /* Test IOCTL: Send PTP packet from kernel (bypasses Npcap bypass issue) */
/* IEEE 802.1AS-2020 §11.3: timestampCorrectionPortDS — per-port ingress/egress latency calibration.
 * The driver adds ingress_latency_ns to every RX hardware timestamp and egress_latency_ns to every
 * TX hardware timestamp so that user-mode gPTP stacks receive boundary-corrected timestamps without
 * needing to know NIC-specific PHY latency values.
 * Both values are signed so that negative latencies (early timestamp capture) are representable.
 * Typical range: ±200 ns.  Persists until the driver is unloaded or a new SET_PORT_LATENCY is issued. */
#define IOCTL_AVB_SET_PORT_LATENCY      _NDIS_CONTROL_CODE(52, METHOD_BUFFERED)

/* Per-packet TX launch time scheduling via TQAVLAUNCHTIME registers.
 * Implements: #6 (REQ-F-LAUNCH-001: Launch Time Offload) per IEEE 802.1Qbv §8.6.8.4.
 * When enable_launch_time=1 and launch_time_ns > 0, the NIC holds each packet in the
 * TX queue until PHC time >= launch_time_ns (hardware-gated transmission).
 * When enable_launch_time=0 or launch_time_ns=0, packets are transmitted immediately.
 * Supported on I225/I226 (devices with INTEL_CAP_TSN_TAS capability).
 * Note: Code 53 was already taken by IOCTL_AVB_VLAN_ENABLE; using 64 instead. */
#define IOCTL_AVB_SET_LAUNCH_TIME       _NDIS_CONTROL_CODE(64, METHOD_BUFFERED)

/* TAS state query — test-state-restoration contract (requirement #9, test issue #206).
 * Returns whether TAS is currently armed on the active adapter and the last
 * programmed GCL parameters, as remembered by the driver.  This is driver-level
 * state only; it does NOT read back hardware GCL registers because no documented
 * readback path exists for the GCL entries on I225/I226.
 * Use for snapshot/restore verification in tests; do not treat as authoritative
 * hardware state after a power cycle, NIC reset, or direct register manipulation. */
#define IOCTL_AVB_GET_TAS_STATE         _NDIS_CONTROL_CODE(65, METHOD_BUFFERED)

/* TAS disarm — request hardware TAS disable and clear driver-tracked armed flag.
 * On I226/I225: returns STATUS_NOT_SUPPORTED (BLOCKED) — no safe NDIS-compatible
 * in-place TAS disable path exists without an adapter reset (see P0.2 analysis in
 * devices/intel_i226_impl.c).  Tests requiring disarm on TAS-capable hardware must
 * be classified BLOCKED until a supported transition path is established.
 * KNOWN CONTRACT GAP: STATUS_NOT_SUPPORTED means the hardware lacks the capability
 * (docs/testing/test-verdict-contract.md).  The missing safe-disable path on TAS-capable
 * I225/I226 is a driver implementation gap and should report STATUS_NOT_IMPLEMENTED;
 * tests treat NOT_SUPPORTED from a TAS-advertising adapter as a contract FAIL.
 * On non-TAS devices (I219, I210, etc.): clears driver flag, returns success.
 * No input parameters required. */
#define IOCTL_AVB_DISARM_TAS            _NDIS_CONTROL_CODE(66, METHOD_BUFFERED)

/* Driver statistics query — implements #270 (TEST-STATISTICS-001) */
/* Function 0x808 → value 0x00172020: 0x170000 | (0x808 << 2) */
#define IOCTL_AVB_GET_STATISTICS        _NDIS_CONTROL_CODE(0x808, METHOD_BUFFERED)  /* 0x00172020 */
/* Function 0x80A → value 0x00172028 */
#define IOCTL_AVB_RESET_STATISTICS      _NDIS_CONTROL_CODE(0x80A, METHOD_BUFFERED)  /* 0x00172028 */

/* ---------------------------------------------------------------------------------------------------------------
 * HIL hardware-state verification (Q 2026-10-22).  Available in Debug AND Release.
 *   GET_ADAPTER_IDENTITY  stable physical identity of the adapter at an enumeration position (NET_LUID of the base
 *                         miniport: user mode maps it to the Interface GUID / PnP instance; the position is only a
 *                         cursor and may change between calls).
 *   OPEN_ADAPTER_BY_LUID  binds the handle to the ONE adapter with that NET_LUID; no enumeration index involved.
 *                         0 or >1 matching adapters -> not bound, explicit status (never a fallback adapter).
 *   QUERY_HW_SNAPSHOT     read-only snapshot of every register HIL tests modify, on the handle's bound adapter, with
 *                         the bound NET_LUID so a caller detects a re-bound/re-enumerated handle.  Offsets per family
 *                         come from intel-ethernet-regs/gen through the device HAL; a register the family's SSOT does
 *                         not define is reported AVB_HWREG_STATE_NOT_IN_SSOT, never guessed.
 * Each request starts with a version; a driver without these IOCTLs fails them with STATUS_INVALID_DEVICE_REQUEST. */
#define IOCTL_AVB_GET_ADAPTER_IDENTITY  _NDIS_CONTROL_CODE(68, METHOD_BUFFERED)  /* 0x00170110 */
#define IOCTL_AVB_OPEN_ADAPTER_BY_LUID  _NDIS_CONTROL_CODE(69, METHOD_BUFFERED)  /* 0x00170114 */
#define IOCTL_AVB_QUERY_HW_SNAPSHOT     _NDIS_CONTROL_CODE(70, METHOD_BUFFERED)  /* 0x00170118 */

/* Read-only TAS hardware query (#350 REQ-F-TAS-STATE-001, #361), allocated by #362 (ADR-TSN-002, accepted) decision 1:
 * vendor-range function 0x800-0xFFF, FILE_READ_ACCESS so the I/O manager serves it only on a handle holding read access.
 * Code only: the driver does not serve it yet (STATUS_INVALID_DEVICE_REQUEST), and its versioned request layout stays
 * provisional until DES-C-TAS-010 (#365) is accepted. */
#define IOCTL_AVB_TAS_QUERY_HW          CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, 0x80B, METHOD_BUFFERED, FILE_READ_ACCESS)  /* 0x0017602C (#350, #362) */

/* First gate schedule on a clean adapter at a future PHC time (#357): the versioned activation code of #362 decision 1, request
 * AVB_TAS_OP_REQUEST below, contract #365 13.1-13.5 with its 2026-11-19 resolution (R1/R2/R4/R5/R7/R8). One 144-byte
 * METHOD_BUFFERED structure: only COMMITTED completes STATUS_SUCCESS with the structure (Information 144, out_flags written);
 * every other result completes with its error status and no output (#365 13.4, R5). COMMITTED, BASE_PASSED (STATUS_IO_TIMEOUT)
 * and COMMITTED_UNTIMED (STATUS_IO_DEVICE_ERROR) leave the schedule programmed and the adapter not clean (GET_TAS_STATE ARMED).
 * FAILED_NOT_RESTORED (STATUS_UNSUCCESSFUL), and FAILED_RESTORED once the transmit-mode write had reached the adapter, leave the
 * hardware state unknown (GET_TAS_STATE DIRTY, #362 decision 4). A shared error status alone does not establish which outcome
 * occurred (#365 R5): the operation's #352 record reports it (lookup through IOCTL_AVB_TAS_QUERY_HW), GET_TAS_STATE the
 * resulting state. Return to legacy mode is not part of this operation; cleanup after TAS is the caller's NIC cycle, and the
 * driver never cycles the NIC (#362 decision 2). pre_activation has no default; PASS is
 * NOT_IMPLEMENTED until #363 is accepted. A mutating operation, so FILE_WRITE_ACCESS: the I/O manager delivers it only on a
 * handle opened with write access (CTL_CODE RequiredAccess, Microsoft "Defining I/O Control Codes").
 * Canonical since the #357 atomic cutover; IOCTL_AVB_TAS_ACTIVATE_80C is the transitional name of the same code, kept for
 * existing clients. */
#define IOCTL_AVB_TAS_ACTIVATE          CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, 0x80C, METHOD_BUFFERED, FILE_WRITE_ACCESS)  /* 0x0017A030 (#357, #362, #365 13.1) */
#define IOCTL_AVB_TAS_ACTIVATE_80C      IOCTL_AVB_TAS_ACTIVATE   /* transitional name (#357 declaration step, 2026-11-18) */

/* WITHDRAWN: function 71, the former 80-byte activation request (AVB_TAS_ACTIVATE_REQUEST). Withdrawn by the #357 atomic cutover
 * and never served alongside 0x80C (#365 13.1); the driver completes it STATUS_INVALID_DEVICE_REQUEST like any unknown code.
 * Declared only so tests can probe that withdrawal (#368 LEGACY_FUNCTION_71, the --fault withdrawal check of D-C on #482/#357). */
#define IOCTL_AVB_TAS_ACTIVATE_LEGACY_FN71 CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, 71, METHOD_BUFFERED, FILE_WRITE_ACCESS)  /* 0x0017811C, withdrawn */

/* Debug-only test control of the #412 initialization fault mechanism (UT-DEV-LIFECYCLE-002): ARM, DISARM and
 * CLEAR_UNCONSUMED, performed by a Debug (DBG) driver under the lock that admits an initialization attempt. Request layout,
 * operations and semantics: AVB_INITFAULT_CONTROL in include/avb_init_fault_dbg.h. A Release driver does not implement it
 * and rejects it with STATUS_INVALID_DEVICE_REQUEST. Vendor-range function 0x8F0 (the #362 decision 1 range 0x800-0xFFF),
 * FILE_WRITE_ACCESS because it changes driver state. */
#define IOCTL_AVB_DBG_INITFAULT_CONTROL CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, 0x8F0, METHOD_BUFFERED, FILE_WRITE_ACCESS)  /* 0x0017A3C0 (#412) */

/* Versioned target-time requests (#515 increment 1, decision D-1 on #515, 2026-11-24): two METHOD_BUFFERED codes sharing
 * AVB_TARGET_TIME_V2_REQUEST, whose operation field must match the code. QUERY reads the selected timer's target and needs
 * FILE_READ_ACCESS; ARM programs it and needs FILE_WRITE_ACCESS, checked by the I/O manager against the handle before
 * dispatch. DECLARATION ONLY: no driver serves these codes yet (STATUS_INVALID_DEVICE_REQUEST like any unknown code). The
 * legacy IOCTL_AVB_SET_TARGET_TIME (function 47) and its AVB_TARGET_TIME_REQUEST are unchanged. */
#define IOCTL_AVB_TARGET_TIME_V2_QUERY  CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, 0x80D, METHOD_BUFFERED, FILE_READ_ACCESS)   /* 0x00176034 (#515) */
#define IOCTL_AVB_TARGET_TIME_V2_ARM    CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, 0x80E, METHOD_BUFFERED, FILE_WRITE_ACCESS)  /* 0x0017A038 (#515) */

#define AVB_TAS_ACTIVATE_VERSION 1u
#define AVB_TAS_QUEUES           4u
#define AVB_TAS_PRE_HOLD         1u   /* frames held until the first window after BaseT */
#define AVB_TAS_PRE_PASS         2u   /* frames flow until BaseT, then gated */
#define AVB_TAS_MIN_LEAD_NS      100000000ULL   /* BaseT must be at least this far ahead of the PHC when the writes start */

#define AVB_TAS_ACT_COMMITTED           0u  /* schedule written, BaseT still ahead at the read after commit */
#define AVB_TAS_ACT_INVALID             1u  /* refused: bad field, or BaseT not far enough ahead. Nothing written */
#define AVB_TAS_ACT_NOT_CLEAN           2u  /* refused: armed, left-over schedule state or unreadable. Nothing written */
#define AVB_TAS_ACT_FAILED_RESTORED     3u  /* a write failed before commit, every register read back at its old value. Registers only:
                                               if the transmit-mode write had reached the adapter, the state is DIRTY (readback does
                                               not prove the transmit mode) */
#define AVB_TAS_ACT_FAILED_NOT_RESTORED 4u  /* a write failed before commit and the restore did not complete */
#define AVB_TAS_ACT_BASE_PASSED         5u  /* schedule written, but the PHC had passed BaseT at the read after commit */
#define AVB_TAS_ACT_COMMITTED_UNTIMED   6u  /* schedule written, but the PHC read after the commit failed: whether BaseT was still ahead is unknown */
#define AVB_TAS_ACT_BUSY                7u  /* refused: another TAS operation holds this adapter. Nothing read or written */
/* Further results of the versioned request (#365 13.4); each completes with its error status and no output */
#define AVB_TAS_ACT_READ_FAILED           8u  /* STATUS_IO_DEVICE_ERROR: a required read (clean state, PHC) failed. Nothing written */
#define AVB_TAS_ACT_NOT_HARDWARE_VERIFIED 9u  /* STATUS_REQUEST_NOT_ACCEPTED: unverified tier without explicit acceptance (#351 R4) */
#define AVB_TAS_ACT_NOT_SUPPORTED        10u  /* STATUS_NOT_SUPPORTED: the capability is evidenced absent */
#define AVB_TAS_ACT_NOT_IMPLEMENTED      11u  /* STATUS_NOT_IMPLEMENTED: PASS (#363), Strict (D-D 2026-11-20), or no device operation */
#define AVB_TAS_ACT_STATE_CONFLICT       12u  /* STATUS_INVALID_DEVICE_STATE: zero, stale or unavailable metadata (#352 R1) */
#define AVB_TAS_ACT_NOT_READY            13u  /* STATUS_DEVICE_NOT_READY: link speed unknown (#351 R2) or the PTP clock not ready */
#define AVB_TAS_ACT_NOT_BOUND            15u  /* STATUS_INVALID_DEVICE_STATE: the open instance is not bound */
#define AVB_TAS_ACT_ADAPTER_MISMATCH     16u  /* STATUS_INVALID_DEVICE_STATE: net_luid is not the bound adapter */

/* WITHDRAWN 80-byte request of function 71 (IOCTL_AVB_TAS_ACTIVATE_LEGACY_FN71). No driver serves it since the #357 cutover;
 * kept so withdrawal probes can send it and the offline cases of the former device sequence still compile */
typedef struct AVB_TAS_ACTIVATE_REQUEST {
    avb_u32 version;                          /* in: AVB_TAS_ACTIVATE_VERSION */
    avb_u32 pre_activation;                   /* in: AVB_TAS_PRE_HOLD or AVB_TAS_PRE_PASS */
    avb_u64 base_time_ns;                     /* in: BaseT, PHC time */
    avb_u32 cycle_ns;                         /* in */
    avb_u32 link_mbps;                        /* in: current link rate, for the minimum window */
    avb_u32 max_frame_bytes;                  /* in: largest frame in the queues, on the wire */
    avb_u32 reserved;                         /* in: 0. Debug drivers only: N fails write N and the first restore write (#357) */
    avb_u32 window_start_ns[AVB_TAS_QUEUES];  /* in: open time within the cycle, queues 0 to 3 */
    avb_u32 window_end_ns[AVB_TAS_QUEUES];    /* in: close time within the cycle */
    avb_u64 phc_at_commit_ns;                 /* out: PHC read after the commit write, 0 if none */
    avb_u32 result;                           /* out: AVB_TAS_ACT_* */
    avb_u32 status;                           /* out: NTSTATUS of the operation */
} AVB_TAS_ACTIVATE_REQUEST, *PAVB_TAS_ACTIVATE_REQUEST;

/* ---- IOCTL_AVB_TAS_QUERY_HW request (#350; layout and values published in #365 "Query v1 contract", 12.2, and its
 * Amendment 1, 12.10: version 2) ----
 * PROVISIONAL: #362 decision 1 keeps the 536-byte layout provisional until #365 is accepted. Any semantic change raises
 * AVB_TAS_QUERY_VERSION. Version 2 is the only version served; a request with version 1 is refused with
 * STATUS_REVISION_MISMATCH and nothing is written (#365 12.1 row 3). The layout, size and enum values are those of v1.
 * In: version, size, lookup_client_op_id. Every other byte is output, valid only on STATUS_SUCCESS (#365 12.1).
 * 0 never denotes a state in an enumerated out field; it means "not reported". Counters where 0 is meaningful use
 * AVB_TAS_NOT_REPORTED_U32. Hardware fields are never filled from the driver record, nor record fields from hardware.
 * Temporal progression compares the retained target current.base_time_ns with the PHC bracket (phc_before_ns,
 * phc_after_ns); the live regs.baset_l/baset_h readback is diagnostic only (#365 12.3, 12.4).
 * Not settled through this layout, with their "not reported" values in v1: lookup/context_epoch/generation (#352),
 * limits.tier_* (#351), limits.min_margin_ns (lead time open, #362), origin/gate_policy/legacy_conflicts (#355, #359),
 * next/next_commit (#358), revision_id (K9) and link_speed_mbps (K8) acquisition. Ring pointers (TDH, TDT) are not in v1:
 * #353 and #392 stay open for them (#365 12.6). */
#define AVB_TAS_QUERY_VERSION    2u   /* #365 Amendment 1 (12.10); 1 is no longer served */
#define AVB_TAS_NOT_REPORTED_U32 0xFFFFFFFFu   /* counters where 0 is a meaningful value (legacy_conflicts until #355) */

#define AVB_TAS_HWREAD_READ        1u  /* complete observation: every v1 register and both PHC values valid */
#define AVB_TAS_HWREAD_NOT_RUNNING 2u  /* filter not Running: no MMIO performed */
/* Incomplete hardware observation: at least one v1 register or PHC value invalid because its read failed or was not
 * attempted (#365 12.3, Amendment 1). Never implies that MMIO occurred: which values were read follows only from
 * regs.read_failed and snapshot_reasons. Includes the register-lock case (12.10), where no register or PHC is read */
#define AVB_TAS_HWREAD_PARTIAL     3u
#define AVB_TAS_HWREAD_NO_MMIO     4u  /* Running, but no MMIO access: nothing read, no initialization started */

#define AVB_TAS_HWMODE_OFF        1u  /* from TQAVCTRL.TRANSMIT_MODE (SSOT field) */
#define AVB_TAS_HWMODE_TSN        2u
#define AVB_TAS_HWMODE_UNREADABLE 3u  /* TQAVCTRL invalid (regs.read_failed bit 0) */

#define AVB_TAS_ORIGIN_NONE            1u  /* driver record facts */
#define AVB_TAS_ORIGIN_SETUP_TAS       2u
#define AVB_TAS_ORIGIN_CONTRACT        3u
#define AVB_TAS_ORIGIN_FOUND_AT_ATTACH 4u
#define AVB_TAS_GATE_NONE      1u
#define AVB_TAS_GATE_SCHEDULED 2u
#define AVB_TAS_GATE_OPEN_ALL  3u

#define AVB_TAS_ST_NONE              1u  /* reached only from observed hardware */
#define AVB_TAS_ST_PROGRAMMED        2u
#define AVB_TAS_ST_PENDING           3u
#define AVB_TAS_ST_INFERRED_ACTIVE   4u  /* not returned while link events are unobserved (K8) */
#define AVB_TAS_ST_HARDWARE_VERIFIED 5u  /* never returned in v1; no v1 code path sets it (#381) */
#define AVB_TAS_ST_INCONSISTENT      6u
#define AVB_TAS_ST_UNKNOWN           7u

/* restoration: ADVISORY, from the SSOT observed baselines only. Never proof of a clean adapter, restoration or TX (#361) */
#define AVB_TAS_RESTORE_COMPLETE         1u  /* TSN off; restoration set at its baselines (ENDQT 0, or _ALT only under DES-C-TAS-010 3.6) */
#define AVB_TAS_RESTORE_PARTIAL_OPEN_ALL 2u  /* TSN on; every window covers the cycle */
#define AVB_TAS_RESTORE_PARTIAL_RESIDUE  3u  /* TSN off; a restoration-set register differs */
#define AVB_TAS_RESTORE_NONE             4u  /* TSN on, otherwise */
#define AVB_TAS_RESTORE_UNKNOWN          5u  /* an input register is invalid */
#define AVB_TAS_RESTORE_NO_SSOT_BASELINE 6u  /* the family's SSOT has no observed baselines */

#define AVB_TAS_FLAG_OP_IN_PROGRESS           0x00000001u
#define AVB_TAS_FLAG_UNVERIFIED_CONFIG_ACTIVE 0x00000002u  /* a schedule committed under explicit unverified acceptance is
                                                               retained; cleared only when that state is removed (#365 R4) */
#define AVB_TAS_FLAG_PHC_RESET_SEEN           0x00000004u  /* sticky in the adapter context */

#define AVB_TAS_LOOKUP_NOT_REQUESTED   1u
#define AVB_TAS_LOOKUP_FOUND           2u
#define AVB_TAS_LOOKUP_NOT_FOUND       3u  /* a #352 store exists and holds no such record */
#define AVB_TAS_LOOKUP_NOT_IMPLEMENTED 4u  /* no #352 store: nothing searched (a driver without the store; #365 supplement 2026-11-26) */

#define AVB_TAS_DTX_DECODED       1u  /* DTXMXPKTSZ decoded with the SSOT mask and _SCALE; raw value stays in regs */
#define AVB_TAS_DTX_READ_FAILED   2u
#define AVB_TAS_DTX_NO_SSOT_SCALE 3u
#define AVB_TAS_DTX_NOT_READ      4u  /* DTXMXPKTSZ not read (NOT_RUNNING, NO_MMIO, or the register-lock case, #365 12.10) */

#define AVB_TAS_REV_VALID       1u           /* revision_state; 0 = not reported */
#define AVB_TAS_CONS_BASET_TORN 0x00000001u  /* regs.consistency: BASET_H differed around BASET_L after one repeat */

#define AVB_TAS_SNAP_RSN_NOT_RUNNING        0x00000001u
#define AVB_TAS_SNAP_RSN_RESERVED_02        0x00000002u  /* never set */
#define AVB_TAS_SNAP_RSN_READ_FAILED        0x00000004u
#define AVB_TAS_SNAP_RSN_READ_INCONSISTENT  0x00000008u
#define AVB_TAS_SNAP_RSN_PHC_DISCONTINUITY  0x00000010u  /* backward move in this context; forward jumps undetected (#348) */
#define AVB_TAS_SNAP_RSN_EVENT_UNRECONCILED 0x00000020u
#define AVB_TAS_SNAP_RSN_NO_MMIO            0x00000040u
#define AVB_TAS_SNAP_RSN_PHC_BEFORE_INVALID 0x00000080u
#define AVB_TAS_SNAP_RSN_PHC_AFTER_INVALID  0x00000100u
#define AVB_TAS_SNAP_RSN_REG_UNMAPPED       0x00000200u

#define AVB_TAS_SLOT_RSN_HW_ARMED_NO_RECORD         0x00000001u
#define AVB_TAS_SLOT_RSN_DRIVER_ARMED_HW_OFF        0x00000002u
#define AVB_TAS_SLOT_RSN_BASE_FAR_AHEAD             0x00000004u
#define AVB_TAS_SLOT_RSN_WINDOW_MISMATCH            0x00000008u
#define AVB_TAS_SLOT_RSN_CYCLE_MISMATCH             0x00000010u
#define AVB_TAS_SLOT_RSN_TXQCTL_MISMATCH            0x00000020u
#define AVB_TAS_SLOT_RSN_LINK_SPEED_CHANGED         0x00000040u
#define AVB_TAS_SLOT_RSN_PHC_RESET_SINCE_COMMIT     0x00000080u
#define AVB_TAS_SLOT_RSN_ACTIVATION_AMBIGUOUS       0x00000100u
#define AVB_TAS_SLOT_RSN_COMMIT_INFO_LOST           0x00000200u
#define AVB_TAS_SLOT_RSN_TRANSITION_DURING_SNAPSHOT 0x00000400u  /* retained target inside the PHC bracket */
#define AVB_TAS_SLOT_RSN_LINK_EVENTS_UNOBSERVED     0x00000800u
#define AVB_TAS_SLOT_RSN_SLOT_UNATTRIBUTED          0x00001000u

#define AVB_TAS_TIER_HW_UNSUPPORTED         1u  /* limits.tier_*: 0 = not reported until the #351 table */
#define AVB_TAS_TIER_NOT_IMPLEMENTED        2u
#define AVB_TAS_TIER_IMPLEMENTED_UNVERIFIED 3u
#define AVB_TAS_TIER_IMPLEMENTED_VERIFIED   4u
#define AVB_TAS_COMMIT_NONE              1u
#define AVB_TAS_COMMIT_RETAINED          2u
#define AVB_TAS_COMMIT_PHC_DISCONTINUOUS 3u
#define AVB_TAS_COMMIT_HW_MISMATCH       4u
#define AVB_TAS_COMMIT_LOST              5u
#define AVB_TAS_LIMIT_NOT_ESTABLISHED    1u
#define AVB_TAS_LIMIT_ESTABLISHED        2u

typedef struct AVB_TAS_QUEUE_WINDOW {
    avb_u32 start_ns, end_ns, max_frame_bytes, flags;
} AVB_TAS_QUEUE_WINDOW;                                                       /* 16 */

typedef struct AVB_TAS_SCHEDULE {           /* driver record of a schedule, never hardware readback */
    avb_u64 base_time_ns;                   /* the retained target BaseT (PHC ns): the temporal progression input */
    avb_u32 cycle_ns;
    avb_u32 reserved;
    AVB_TAS_QUEUE_WINDOW queue[AVB_TAS_QUEUES];
} AVB_TAS_SCHEDULE;                                                           /* 80 */

typedef struct AVB_TAS_REGS {               /* hardware: raw v1 register set, read once inside the PHC bracket */
    avb_u32 tqavctrl, baset_l, baset_h, qbvcyclet, qbvcyclet_s;  /* read_failed bits 0-4; baset_* diagnostic readback */
    avb_u32 stqt[4], endqt[4], txqctl[4];                         /* bits 5-8, 9-12, 13-16 */
    avb_u32 dtxmxpktsz;                                           /* bit 17; read only, never substituted */
    avb_u32 read_failed;                    /* bit set = value invalid (read failed or not attempted), value then 0 */
    avb_u32 consistency;                    /* AVB_TAS_CONS_* */
} AVB_TAS_REGS;                                                               /* 80 */

typedef struct AVB_TAS_LIMITS {
    avb_u32 queues, windows_per_queue;      /* 4; 1 */
    avb_u32 hw_cycle_min_ns, hw_cycle_max_ns;  /* 0 = not reported */
    avb_u64 min_margin_ns;                  /* the lead the driver enforces now */
    avb_u32 min_margin_state;               /* AVB_TAS_LIMIT_*: NOT_ESTABLISHED in v1 */
    avb_u32 tier_hold, tier_pass, tier_strict_end, tier_strict_cycle, tier_per_queue;  /* AVB_TAS_TIER_*, 0 = not reported */
} AVB_TAS_LIMITS;                                                             /* 48 */

typedef struct AVB_TAS_OP_RECORD {          /* #352 record wire format; production and storage are #352's */
    avb_u64 client_op_id, net_luid, context_epoch, generation_after, phc_before_commit_ns, phc_after_commit_ns;
    avb_u32 operation, result, ntstatus, stage, hw_effect, op_flags;
} AVB_TAS_OP_RECORD;                                                          /* 72 */

/* AVB_TAS_OP_RECORD encodings: #352 store decision 2026-11-26 (issue comment 7197749021) and the #365 supplement (7197761605). 0 is
 * never a known outcome. The 72-byte layout, the query and the request are unchanged */
#define AVB_TAS_REC_OP_ACTIVATE 1u
#define AVB_TAS_REC_OP_REPLACE  2u   /* reserved for #358; not produced */

/* stage: the point whose finding decided the result. A rollback keeps the stage of the failure that started it; a clean COMMITTED
 * ends at READBACK, and a read-back failure after the commit is decided there (R8) */
#define AVB_TAS_REC_STAGE_ADMISSION        1u   /* reserved for identity-admission diagnostics; no instance-wide BUSY */
#define AVB_TAS_REC_STAGE_PRE_ACTIVATION   2u
#define AVB_TAS_REC_STAGE_DEVICE           3u   /* capability, device operation, readiness */
#define AVB_TAS_REC_STAGE_CLAIM            4u
#define AVB_TAS_REC_STAGE_METADATA         5u
#define AVB_TAS_REC_STAGE_LINK             6u
#define AVB_TAS_REC_STAGE_SCHEDULE         7u
#define AVB_TAS_REC_STAGE_MARGIN           8u
#define AVB_TAS_REC_STAGE_POLICY           9u
#define AVB_TAS_REC_STAGE_PRESTATE        10u
#define AVB_TAS_REC_STAGE_SCHEDULE_WRITE  11u   /* pre-commit programming */
#define AVB_TAS_REC_STAGE_PHC_RECHECK     12u
#define AVB_TAS_REC_STAGE_COMMIT_WRITE    13u   /* the BaseT write sequence */
#define AVB_TAS_REC_STAGE_POST_COMMIT_PHC 14u
#define AVB_TAS_REC_STAGE_READBACK        15u

/* hw_effect: the operation's effect. Never HARDWARE_VERIFIED, gate timing or successful cleanup; RESTORED is no proof of clean
 * hardware (the R8 mode-write rule stands) */
#define AVB_TAS_REC_EFFECT_NONE                  1u   /* no TAS-register or PHC access */
#define AVB_TAS_REC_EFFECT_READ_ONLY             2u   /* read access attempted, no register write */
#define AVB_TAS_REC_EFFECT_RESTORED              3u   /* rollback verified, the activation mode write did not reach the hardware */
#define AVB_TAS_REC_EFFECT_RESTORED_MODE_UNKNOWN 4u   /* rollback verified after the mode write reached the hardware: interim DIRTY */
#define AVB_TAS_REC_EFFECT_NOT_RESTORED          5u   /* rollback failed or incomplete */
#define AVB_TAS_REC_EFFECT_PROGRAMMED            6u   /* commit sequence completed and the read-back passed */
#define AVB_TAS_REC_EFFECT_PROGRAMMED_UNVERIFIED 7u   /* the post-commit read-back failed or mismatched */

/* op_flags, the record's own namespace; other bits 0. Bit 0 has exactly the R4 meaning of the public out_flags bit 0: COMMITTED
 * with explicit unverified acceptance acted, never BASE_PASSED, COMMITTED_UNTIMED or a failure. The public out_flags are unchanged */
#define AVB_TAS_REC_FLAG_UNVERIFIED_CONFIG_ACTIVE 0x00000001u
#define AVB_TAS_REC_FLAG_WRITE_ATTEMPTED          0x00000002u
#define AVB_TAS_REC_FLAG_MODE_WRITTEN             0x00000004u
#define AVB_TAS_REC_FLAG_COMMIT_ATTEMPTED         0x00000008u   /* a BaseT commit-sequence write was attempted: no proof of a commit */
#define AVB_TAS_REC_FLAG_PHC_BEFORE_COMMIT_VALID  0x00000010u   /* phc_before_commit_ns: the R8 recheck sample, else 0 */
#define AVB_TAS_REC_FLAG_PHC_AFTER_COMMIT_VALID   0x00000020u   /* phc_after_commit_ns: the post-commit sample, else 0 */

typedef struct AVB_TAS_COMMIT_INFO {        /* per-adapter commit timing, independent of the #352 store */
    avb_u64 phc_before_commit_ns, phc_after_commit_ns;
    avb_u32 state;                          /* AVB_TAS_COMMIT_* */
    avb_u32 reserved;
} AVB_TAS_COMMIT_INFO;                                                        /* 24 */

typedef struct AVB_TAS_QUERY_HW_REQUEST {
    avb_u32 version;              /*   0 in  AVB_TAS_QUERY_VERSION */
    avb_u32 size;                 /*   4 in  sizeof(AVB_TAS_QUERY_HW_REQUEST) = 536 */
    avb_u64 lookup_client_op_id;  /*   8 in  0 = no lookup */
    avb_u64 net_luid;             /*  16 out bound adapter */
    avb_u16 vendor_id;            /*  24 out */
    avb_u16 device_id;            /*  26 out */
    avb_u16 revision_id;          /*  28 out valid only if revision_state == AVB_TAS_REV_VALID */
    avb_u16 revision_state;       /*  30 out 0 = not reported */
    avb_u32 hw_read;              /*  32 out AVB_TAS_HWREAD_* */
    avb_u32 hw_mode;              /*  36 out AVB_TAS_HWMODE_* */
    avb_u32 origin;               /*  40 out AVB_TAS_ORIGIN_*, record */
    avb_u32 gate_policy;          /*  44 out AVB_TAS_GATE_*, record */
    avb_u32 current_status;       /*  48 out AVB_TAS_ST_* */
    avb_u32 current_reasons;      /*  52 out AVB_TAS_SLOT_RSN_* */
    avb_u32 next_status;          /*  56 out AVB_TAS_ST_*; never NONE without observed hardware */
    avb_u32 next_reasons;         /*  60 out */
    avb_u32 snapshot_reasons;     /*  64 out AVB_TAS_SNAP_RSN_* */
    avb_u32 restoration;          /*  68 out AVB_TAS_RESTORE_*, advisory */
    avb_u32 flags;                /*  72 out AVB_TAS_FLAG_* */
    avb_u32 lookup_result;        /*  76 out AVB_TAS_LOOKUP_* */
    avb_u32 link_speed_mbps;      /*  80 out 0 = unknown */
    avb_u32 legacy_conflicts;     /*  84 out AVB_TAS_NOT_REPORTED_U32 until #355 */
    avb_u64 context_epoch;        /*  88 out 0 = not reported */
    avb_u64 generation;           /*  96 out 0 = not reported */
    avb_u64 phc_before_ns;        /* 104 out valid iff AVB_TAS_SNAP_RSN_PHC_BEFORE_INVALID clear */
    avb_u64 phc_after_ns;         /* 112 out valid iff AVB_TAS_SNAP_RSN_PHC_AFTER_INVALID clear */
    avb_u32 dtx_max_frame_bytes;  /* 120 out valid iff dtx_max_frame_state == AVB_TAS_DTX_DECODED */
    avb_u32 dtx_max_frame_state;  /* 124 out AVB_TAS_DTX_* */
    AVB_TAS_LIMITS limits;        /* 128 out */
    AVB_TAS_SCHEDULE current;     /* 176 out record; valid iff current_commit.state is RETAINED, PHC_DISCONTINUOUS or HW_MISMATCH */
    AVB_TAS_SCHEDULE next;        /* 256 out record; v1: all 0 */
    AVB_TAS_REGS regs;            /* 336 out hardware */
    AVB_TAS_OP_RECORD lookup;     /* 416 out valid iff lookup_result == AVB_TAS_LOOKUP_FOUND, else all 0 */
    AVB_TAS_COMMIT_INFO current_commit;  /* 488 out */
    AVB_TAS_COMMIT_INFO next_commit;     /* 512 out v1: state NONE */
} AVB_TAS_QUERY_HW_REQUEST, *PAVB_TAS_QUERY_HW_REQUEST;                      /* 536 */

/* Compile-time size pins (offsets: TC-ABI-026 in tests/unit/abi/test_ioctl_abi.c). Same pattern as the other requests. */
#if defined(_KERNEL_MODE)
C_ASSERT(sizeof(AVB_TAS_SCHEDULE) == 80);
C_ASSERT(sizeof(AVB_TAS_REGS) == 80);
C_ASSERT(sizeof(AVB_TAS_LIMITS) == 48);
C_ASSERT(sizeof(AVB_TAS_OP_RECORD) == 72);
C_ASSERT(sizeof(AVB_TAS_COMMIT_INFO) == 24);
C_ASSERT(sizeof(AVB_TAS_QUERY_HW_REQUEST) == 536);
#elif defined(__cplusplus)
static_assert(sizeof(AVB_TAS_QUERY_HW_REQUEST) == 536, "TAS query v1 size changed");
#endif

/* ---- IOCTL_AVB_TAS_ACTIVATE request (#357; layout and values published in #365 13.1-13.3 and DES-C-TAS-010 3.5) ----
 * Served since the #357 atomic cutover (ABI 2.2). The comments below cite the published contract; hardware evidence is the
 * tests' own. A later semantic change raises AVB_TAS_OP_VERSION, never a silent re-layout. One 144-byte METHOD_BUFFERED
 * structure (#365 13.1): bytes 0-135 are input, bytes 136-143 output, written only on STATUS_SUCCESS. There is no separate
 * response layout; an operation's outcome detail is its AVB_TAS_OP_RECORD (#352), retained per open instance (#352 store decision
 * 2026-11-26) and read through the query's lookup.
 * Behaviour: #365's coordinated 2026-11-19 resolution (R1/R2/R4/R5/R7/R8) with #352 (metadata lifecycle), #351 (admission,
 * link speed) and #362 (scoped acceptance); the HOLD tier reported as IMPLEMENTED_UNVERIFIED (D-A, 2026-11-21) and Strict
 * NOT_IMPLEMENTED at R7 step 8 (D-D, 2026-11-20). AVB_TAS_OP_VERSION, the 144-byte layout and the query layout are unchanged. */
#define AVB_TAS_OP_VERSION 1u

#define AVB_TAS_F_ACCEPT_UNVERIFIED 0x00000001u  /* flags bit 0 (#365 13.2, 13.6 D.4) */
#define AVB_TAS_F_OPEN_ALL          0x00000002u  /* flags bit 1: REPLACE only (#359); not valid on activation (#365 13.3) */

/* out_flags (#365 13.4, R4 2026-11-19): set on COMMITTED only when unverified acceptance actually acted, otherwise 0; all other
 * bits 0. A different namespace from the query's AVB_TAS_FLAG_UNVERIFIED_CONFIG_ACTIVE (0x2), whose meaning is unchanged */
#define AVB_TAS_OUT_UNVERIFIED_CONFIG_ACTIVE 0x00000001u

#define AVB_TAS_Q_STRICT_END   0x00000001u  /* AVB_TAS_QUEUE_WINDOW.flags (DES-C-TAS-010 3.5, #365 13.2) */
#define AVB_TAS_Q_STRICT_CYCLE 0x00000002u

/* debug_fault encoding as published (#365 13.3, #357 AC4): 0 for Release drivers; the reserved bits 0 for any driver */
#define AVB_TAS_DEBUG_FAULT_WRITE_MASK 0x000000FFu  /* bits 0-7: write number N, 1 = first write, 0 = none (Debug only) */
#define AVB_TAS_DEBUG_FAULT_RESTORE    0x00000100u  /* bit 8: also fail the first restore write (Debug only) */
#define AVB_TAS_DEBUG_FAULT_RESERVED   0xFFFFFE00u  /* bits 9-31: 0 */

typedef struct AVB_TAS_OP_REQUEST {
    avb_u32 version;              /*   0 in  AVB_TAS_OP_VERSION */
    avb_u32 size;                 /*   4 in  sizeof(AVB_TAS_OP_REQUEST) = 144 */
    avb_u64 net_luid;             /*   8 in  the open instance's bound adapter */
    avb_u64 client_op_id;         /*  16 in  non-zero; key of the #352 record */
    avb_u64 expected_generation;  /*  24 in  generation from the caller's last TAS_QUERY_HW (#365 13.6 D.1) */
    avb_u64 context_epoch;        /*  32 in  context_epoch from the same query (#365 13.6 D.1) */
    avb_u32 flags;                /*  40 in  AVB_TAS_F_* */
    avb_u32 pre_activation;       /*  44 in  AVB_TAS_PRE_HOLD or AVB_TAS_PRE_PASS; no default */
    avb_u32 debug_fault;          /*  48 in  0; AVB_TAS_DEBUG_FAULT_* (Debug drivers only) */
    avb_u32 reserved0;            /*  52 in  0 */
    AVB_TAS_SCHEDULE schedule;    /*  56 in  80 bytes, shared with the query (DES-C-TAS-010 3.5, #365 12.2) */
    avb_u32 out_flags;            /* 136 out success only; AVB_TAS_OUT_* */
    avb_u32 reserved1;            /* 140 out success only, 0 */
} AVB_TAS_OP_REQUEST, *PAVB_TAS_OP_REQUEST;                                   /* 144 */

/* Compile-time size pin (offsets: TC-ABI-029 in tests/unit/abi/test_ioctl_abi.c) */
#if defined(_KERNEL_MODE)
C_ASSERT(sizeof(AVB_TAS_OP_REQUEST) == 144);
#elif defined(__cplusplus)
static_assert(sizeof(AVB_TAS_OP_REQUEST) == 144, "TAS activation request v1 size changed");
#endif

#define AVB_ADAPTER_IDENTITY_VERSION 1u
typedef struct AVB_ADAPTER_IDENTITY_REQUEST {
    avb_u32 version;       /* in: AVB_ADAPTER_IDENTITY_VERSION */
    avb_u32 index;         /* in: enumeration position, same order as IOCTL_AVB_ENUM_ADAPTERS */
    avb_u64 net_luid;      /* out: NET_LUID.Value of the base miniport */
    avb_u32 if_index;      /* out: NET_IFINDEX of the base miniport */
    avb_u32 count;         /* out: number of supported Intel adapters */
    avb_u16 vendor_id;     /* out */
    avb_u16 device_id;     /* out */
    avb_u32 capabilities;  /* out: INTEL_CAP_* */
    avb_u8  mac[6];        /* out: current MAC address NDIS reported at FilterAttach */
    avb_u16 reserved0;
    avb_u32 status;        /* out: NDIS_STATUS */
    avb_u32 reserved1;
} AVB_ADAPTER_IDENTITY_REQUEST, *PAVB_ADAPTER_IDENTITY_REQUEST;   /* 48 bytes */

#define AVB_OPEN_BY_LUID_VERSION 1u
typedef struct AVB_OPEN_BY_LUID_REQUEST {
    avb_u32 version;       /* in: AVB_OPEN_BY_LUID_VERSION */
    avb_u32 reserved0;
    avb_u64 net_luid;      /* in: NET_LUID.Value from GET_ADAPTER_IDENTITY */
    avb_u32 matches;       /* out: supported adapters with this NET_LUID (bound only when exactly 1) */
    avb_u32 status;        /* out: NDIS_STATUS_SUCCESS when bound.  Not bound: the IOCTL fails - 0 matches with
                                    STATUS_NO_SUCH_DEVICE, >1 (ambiguous) with STATUS_INVALID_DEVICE_STATE; the
                                    handle's previous binding is unchanged */
} AVB_OPEN_BY_LUID_REQUEST, *PAVB_OPEN_BY_LUID_REQUEST;           /* 24 bytes */

/* Stable wire identifiers of the registers HIL tests modify (vocabulary of Run-Tests-CI.ps1 $HilMutatedState). */
#define AVB_HWREG_TIMINCA      1u
#define AVB_HWREG_TSAUXC       2u
#define AVB_HWREG_TSYNCTXCTL   3u   /* TS_CONTROL */
#define AVB_HWREG_TSYNCRXCTL   4u   /* TS_CONTROL */
#define AVB_HWREG_RXPBSIZE     5u   /* TS_CONTROL (SET_RX_TIMESTAMP) */
#define AVB_HWREG_SRRCTL0      6u   /* TS_CONTROL (SET_QUEUE_TIMESTAMP), queues 0..3 = 6..9 */
#define AVB_HWREG_SRRCTL3      9u
#define AVB_HWREG_TRGTTIML0   10u   /* TARGET_TIME */
#define AVB_HWREG_TRGTTIMH0   11u
#define AVB_HWREG_TRGTTIML1   12u
#define AVB_HWREG_TRGTTIMH1   13u
#define AVB_HWREG_TQAVCTRL    14u   /* TAS / QAV */
#define AVB_HWREG_RAL0        15u   /* identity corroboration (MAC address filter 0) */
#define AVB_HWREG_RAH0        16u
#define AVB_HWREG_COUNT       16u   /* version 1: ids 1..16 (unchanged) */
#define AVB_HWREG_SYSTIML     17u   /* PHC_TIME, version 2 only (#503) */
#define AVB_HWREG_SYSTIMH     18u   /* PHC_TIME, version 2 only (#503) */
#define AVB_HWREG_COUNT_V2    18u   /* version 2: ids 1..18 */

#define AVB_HWREG_STATE_VALID        1u   /* value read from the family's SSOT offset */
#define AVB_HWREG_STATE_NOT_IN_SSOT  2u   /* intel-ethernet-regs defines no such register for this family */
#define AVB_HWREG_STATE_READ_FAILED  3u   /* the family register read returned an error */
#define AVB_HWREG_STATE_NO_MMIO      4u   /* the adapter has no MMIO access (INTEL_CAP_MMIO clear) */
#define AVB_HWREG_STATE_NO_HAL       5u   /* the device family implements no SSOT offset map */

typedef struct AVB_HWREG_ENTRY {
    avb_u32 id;            /* AVB_HWREG_* */
    avb_u32 offset;        /* SSOT offset used (0 when not VALID/READ_FAILED) */
    avb_u32 value;         /* register value when VALID */
    avb_u32 state;         /* AVB_HWREG_STATE_* */
} AVB_HWREG_ENTRY;                                               /* 16 bytes */

#define AVB_HW_SNAPSHOT_VERSION 1u
typedef struct AVB_HW_SNAPSHOT_REQUEST {
    avb_u32 version;       /* in: AVB_HW_SNAPSHOT_VERSION */
    avb_u32 count;         /* out: entries filled (AVB_HWREG_COUNT) */
    avb_u64 net_luid;      /* out: NET_LUID.Value of the adapter this handle is bound to */
    avb_u16 vendor_id;     /* out */
    avb_u16 device_id;     /* out */
    avb_u32 status;        /* out: NDIS_STATUS */
    AVB_HWREG_ENTRY entries[AVB_HWREG_COUNT];   /* out: one per AVB_HWREG_* id 1..AVB_HWREG_COUNT, in id order */
} AVB_HW_SNAPSHOT_REQUEST, *PAVB_HW_SNAPSHOT_REQUEST;           /* 24 + 16*16 = 280 bytes */

/* Version 2 (#503, opt-in): the same 24-byte header and entry layout with ids 1..AVB_HWREG_COUNT_V2.  Version 1 above
 * stays unchanged for existing callers.  Read-only like version 1; consecutive entries are not one coherent PHC sample. */
#define AVB_HW_SNAPSHOT_VERSION_2 2u
typedef struct AVB_HW_SNAPSHOT_REQUEST_V2 {
    avb_u32 version;       /* in: AVB_HW_SNAPSHOT_VERSION_2 */
    avb_u32 count;         /* out: entries filled (AVB_HWREG_COUNT_V2) */
    avb_u64 net_luid;      /* out: NET_LUID.Value of the adapter this handle is bound to */
    avb_u16 vendor_id;     /* out */
    avb_u16 device_id;     /* out */
    avb_u32 status;        /* out: NDIS_STATUS */
    AVB_HWREG_ENTRY entries[AVB_HWREG_COUNT_V2];   /* out: one per AVB_HWREG_* id 1..AVB_HWREG_COUNT_V2, in id order */
} AVB_HW_SNAPSHOT_REQUEST_V2, *PAVB_HW_SNAPSHOT_REQUEST_V2;     /* 24 + 18*16 = 312 bytes */

/* Request/response structures (mirror of avb_integration.h) */
#define AVB_DEVICE_INFO_MAX 1024u

typedef struct AVB_DEVICE_INFO_REQUEST {
    char    device_info[AVB_DEVICE_INFO_MAX];
    avb_u32 buffer_size;  /* in/out: size of device_info used */
    avb_u32 status;       /* NDIS_STATUS value */
} AVB_DEVICE_INFO_REQUEST, *PAVB_DEVICE_INFO_REQUEST;

#ifndef NDEBUG
/* Raw register access for diagnostics only. Debug builds only.
 * Use IOCTL_AVB_ADJUST_FREQUENCY and IOCTL_AVB_GET_CLOCK_CONFIG in production. */
typedef struct AVB_REGISTER_REQUEST {
    avb_u32 offset;  /* MMIO offset */
    avb_u32 value;   /* in for WRITE, out for READ */
    avb_u32 status;  /* NDIS_STATUS value */
} AVB_REGISTER_REQUEST, *PAVB_REGISTER_REQUEST;

/* #505 Debug-only test control: a bound-adapter-only, one-shot, bounded hold of the next PHC reseed (SET_TIMESTAMP or
 * PHC_OFFSET_ADJUST) immediately before its physical write, plus driver-side sequenced evidence of the hold, the PHC write
 * and IOCTL_AVB_TAS_ACTIVATE arrival/commit, so a test can prove the internal order of a PHC write and a TAS commit. Not
 * compiled into Release drivers: a Release driver completes the code STATUS_INVALID_DEVICE_REQUEST. Vendor-range function
 * 0x8F1 after the Debug control 0x8F0 (#412); FILE_WRITE_ACCESS because ARM/DISARM change driver state. It performs no
 * register access itself and changes no result or status of any other IOCTL. */
#define IOCTL_AVB_DEBUG_PHC_RESEED_HOLD CTL_CODE(FILE_DEVICE_PHYSICAL_NETCARD, 0x8F1, METHOD_BUFFERED, FILE_WRITE_ACCESS)  /* 0x0017A3C4 (#505) */

#define AVB_DEBUG_PHC_HOLD_VERSION            1u
#define AVB_DEBUG_PHC_HOLD_ARM                1u   /* arm one hold of the next eligible PHC reseed on the bound context */
#define AVB_DEBUG_PHC_HOLD_QUERY              2u   /* report state and evidence; never waits for a TAS claim or order lock */
#define AVB_DEBUG_PHC_HOLD_DISARM             3u   /* cancel an unused ARMED control; no-op in any other state */
#define AVB_DEBUG_PHC_HOLD_TEARDOWN           4u   /* report the teardown record of the last detached context of this adapter */
#define AVB_DEBUG_PHC_HOLD_TD_WRITE_PENDING   0x100u   /* TEARDOWN reserved_out: a held reseed's write still marked in flight */
#define AVB_DEBUG_PHC_HOLD_TD_AT_RELEASE      0x200u   /* TEARDOWN reserved_out: taken immediately before the context is freed */
#define AVB_DEBUG_PHC_HOLD_MIN_HOLD_MS        1u
#define AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS        2000u
#define AVB_DEBUG_PHC_HOLD_MIN_ARM_TIMEOUT_MS 1u
#define AVB_DEBUG_PHC_HOLD_MAX_ARM_TIMEOUT_MS 10000u

#define AVB_DEBUG_PHC_HOLD_IDLE     0u   /* no arm on this context (initial, or after DISARM of an unused arm) */
#define AVB_DEBUG_PHC_HOLD_ARMED    1u   /* armed, not yet consumed */
#define AVB_DEBUG_PHC_HOLD_HOLDING  2u   /* consumed: a PHC reseed is waiting before its write */
#define AVB_DEBUG_PHC_HOLD_RELEASED 3u   /* the hold ended and its PHC write proceeded (see the write markers) */
#define AVB_DEBUG_PHC_HOLD_EXPIRED  4u   /* the arm was not consumed within arm_timeout_ms */

#define AVB_DEBUG_PHC_HOLD_SRC_SET_TIMESTAMP     1u
#define AVB_DEBUG_PHC_HOLD_SRC_PHC_OFFSET_ADJUST 2u

/* Sequenced markers: values of one per-context counter that every marker increments (0 = not observed). Their order is the
 * driver-internal order of the events; a test never infers it from IOCTL return times. The ACTIVATE markers belong to the
 * first IOCTL_AVB_TAS_ACTIVATE that arrived while this arm was ARMED or HOLDING (activate_op_id); its commit marker is taken
 * where the record is published after its writes.
 * TEARDOWN (#505 r4; hold_ms and arm_timeout_ms 0): the record the driver kept when a context of the bound adapter's NET_LUID was last
 * detached, STATUS_NOT_FOUND when there is none. Its fields are those of the detached context and its arm, with three exceptions:
 * state is the control state where the detach starts its remove-lock drain (new requests are refused from there), reserved_in the
 * marker taken there, and reserved_out the state after the drain returned, ORed with AVB_DEBUG_PHC_HOLD_TD_WRITE_PENDING when a held
 * reseed's write was still marked in flight and with AVB_DEBUG_PHC_HOLD_TD_AT_RELEASE when it was taken on the release path itself,
 * immediately before the context's memory is freed (#505 r5); every other field is its value at that point */
typedef struct AVB_DEBUG_PHC_HOLD_REQUEST {
    avb_u32 version;              /*   0 in:  AVB_DEBUG_PHC_HOLD_VERSION */
    avb_u32 action;               /*   4 in:  AVB_DEBUG_PHC_HOLD_ARM / _QUERY / _DISARM / _TEARDOWN */
    avb_u32 hold_ms;              /*   8 in:  ARM 1..2000; QUERY/DISARM 0. out: the arm's hold_ms */
    avb_u32 arm_timeout_ms;       /*  12 in:  ARM 1..10000; QUERY/DISARM 0. out: the arm's timeout */
    avb_u64 reserved_in;          /*  16 in:  0. out: 0; TEARDOWN: marker at the drain entry */
    avb_u64 arm_id;               /*  24 out: the arm the evidence belongs to (per context, non-zero); 0 = never armed */
    avb_u64 context_epoch;        /*  32 out: TAS context epoch of the bound adapter context (#352) */
    avb_u64 net_luid;             /*  40 out: NET_LUID.Value of the bound adapter */
    avb_u32 state;                /*  48 out: AVB_DEBUG_PHC_HOLD_IDLE .. _EXPIRED */
    avb_u32 holds_completed;      /*  52 out: holds consumed on this context (all arms) */
    avb_u32 phc_source;           /*  56 out: AVB_DEBUG_PHC_HOLD_SRC_* of the consuming reseed; 0 none */
    avb_i32 phc_rc;               /*  60 out: result of that real PHC write (0 success); valid when phc_write_done_seq != 0 */
    avb_u64 armed_seq;            /*  64 out: marker: ARM accepted */
    avb_u64 hold_begin_seq;       /*  72 out: marker: the reseed consumed the arm and starts waiting */
    avb_u64 hold_end_seq;         /*  80 out: marker: the wait ended */
    avb_u64 phc_write_enter_seq;  /*  88 out: marker: immediately before the physical PHC write */
    avb_u64 phc_write_done_seq;   /*  96 out: marker: immediately after it */
    avb_u64 activate_arrival_seq; /* 104 out: marker: that ACTIVATE reached its handler */
    avb_u64 activate_commit_seq;  /* 112 out: marker: that ACTIVATE published its record after writes; 0 = no commit */
    avb_u64 activate_op_id;       /* 120 out: client_op_id of that ACTIVATE */
    avb_u32 hold_elapsed_us;      /* 128 out: measured wait (kernel interrupt time), not a scheduling bound */
    avb_u32 activate_result;      /* 132 out: AVB_TAS_ACT_* of that ACTIVATE; 0xFFFFFFFF = none or not completed */
    avb_u32 status;               /* 136 out: NDIS_STATUS */
    avb_u32 reserved_out;         /* 140 out: 0; TEARDOWN: state after the drain | _TD_WRITE_PENDING | _TD_AT_RELEASE */
} AVB_DEBUG_PHC_HOLD_REQUEST, *PAVB_DEBUG_PHC_HOLD_REQUEST;   /* 144 bytes */

/* #505 r8 Debug-only evidence of one IOCTL_AVB_PHC_OFFSET_ADJUST, read by QUERY in version 2 (AVB_DEBUG_PHC_HOLD_REQUEST_V2: the
 * version-1 record unchanged, then this record). It describes the last PHC_OFFSET_ADJUST of the bound context that reached its
 * write decision, held (arm_id != 0) or not; one that failed its read or validation earlier leaves the previous record in place.
 * Times are KeQueryPerformanceCounter ticks (qpc_frequency per second) taken immediately around the named software accesses: they
 * bound when the driver executed the read and issued each MMIO write. They do not establish when the device latched a value or
 * adopted a written time. Nothing is printed and nothing waits between the read and the write for this record. */
#define AVB_DEBUG_PHC_HOLD_VERSION_2      2u     /* QUERY only, with AVB_DEBUG_PHC_HOLD_REQUEST_V2 buffers */
#define AVB_DEBUG_PHC_OP_MAX_MMIO         4u
#define AVB_DEBUG_PHC_OP_SRC_DEVICE       1u     /* intel_gettime: the device's get_systime (SYSTIM register reads) */
#define AVB_DEBUG_PHC_OP_SRC_PLATFORM     2u     /* intel_gettime: the platform read_timestamp fallback */
#define AVB_DEBUG_PHC_OP_SRC_SYSTEM_TIME  3u     /* intel_gettime: the KeQuerySystemTime fallback, not a PHC value */
#define AVB_DEBUG_PHC_OP_SRC_READ_TS      4u     /* AvbReadTimestamp, after intel_gettime failed */
#define AVB_DEBUG_PHC_OP_WROTE            0x1u   /* the PHC write call was made (write_rc valid) */
#define AVB_DEBUG_PHC_OP_REREAD           0x2u   /* the target came from the re-read after the hold */
#define AVB_DEBUG_PHC_OP_MMIO_OVERFLOW    0x4u   /* more MMIO writes than entries: the later ones are not recorded */
#define AVB_DEBUG_PHC_OP_STALE_REFUSED    0x8u   /* #505 r10: after a hold, every re-read exceeded the window: no write, the IOCTL failed */
/* #505 r10: after a hold, the re-read, the target and the PHC write run at DISPATCH_LEVEL, and the write is made only when the QPC time from
 * immediately before the re-read to immediately before the write is at most AVB_DEBUG_PHC_REREAD_WINDOW_US. The target is the re-read value
 * plus the offset, so time passing after the PHC sample is lost from the step. A longer window is re-read, up to
 * AVB_DEBUG_PHC_REREAD_MAX_ATTEMPTS reads in all; then nothing is written (AVB_DEBUG_PHC_OP_STALE_REFUSED). The window bounds the loss of
 * the software path; it does not bound when the device adopts the written time */
#define AVB_DEBUG_PHC_REREAD_WINDOW_US    100u
#define AVB_DEBUG_PHC_REREAD_MAX_ATTEMPTS 3u

typedef struct AVB_DEBUG_PHC_OP_MMIO {
    avb_u32 offset;               /*  0 out: register offset of the MMIO write */
    avb_u32 value;                /*  4 out: value written */
    avb_i64 qpc_before;           /*  8 out: immediately before the MMIO write call */
    avb_i64 qpc_after;            /* 16 out: immediately after it returned */
    avb_i32 rc;                   /* 24 out: its result (0 success) */
    avb_u32 reserved;             /* 28 out: 0 */
} AVB_DEBUG_PHC_OP_MMIO;          /* 32 bytes */

typedef struct AVB_DEBUG_PHC_OP_RECORD {
    avb_u64 op_seq;               /*   0 out: marker taken when the record was published, after the write decision; 0 = none */
    avb_u64 arm_id;               /*   8 out: the arm this operation consumed (held); 0 = it did not hold */
    avb_i64 offset_ns;            /*  16 out: the requested offset */
    avb_u64 read_value;           /*  24 out: the PHC value the target was computed from (after a hold: the re-read) */
    avb_i64 read_qpc_before;      /*  32 out: immediately before that read */
    avb_i64 read_qpc_after;       /*  40 out: immediately after it */
    avb_u64 target;               /*  48 out: the time passed to the PHC write; valid with AVB_DEBUG_PHC_OP_WROTE */
    avb_i64 write_qpc_before;     /*  56 out: immediately before the PHC write call (AvbPhcSetOrdered) */
    avb_i64 write_qpc_after;      /*  64 out: immediately after it returned */
    avb_i64 qpc_frequency;        /*  72 out: QPC ticks per second */
    avb_i32 read_rc;              /*  80 out: result of that read (0 success) */
    avb_u32 read_source;          /*  84 out: AVB_DEBUG_PHC_OP_SRC_* of that read */
    avb_i32 write_rc;             /*  88 out: result of the PHC write call */
    avb_u32 flags;                /*  92 out: AVB_DEBUG_PHC_OP_* */
    avb_u32 mmio_count;           /*  96 out: valid entries in mmio */
    avb_u32 read_attempts;        /* 100 out: #505 r10: re-reads after a hold (1..AVB_DEBUG_PHC_REREAD_MAX_ATTEMPTS); 0 without a hold */
    AVB_DEBUG_PHC_OP_MMIO mmio[AVB_DEBUG_PHC_OP_MAX_MMIO];   /* 104 out: the device's MMIO writes inside the write call, in issue
                                                             * order; recorded for the I226 set sequence only (else 0 entries) */
} AVB_DEBUG_PHC_OP_RECORD, *PAVB_DEBUG_PHC_OP_RECORD;   /* 232 bytes */

typedef struct AVB_DEBUG_PHC_HOLD_REQUEST_V2 {
    AVB_DEBUG_PHC_HOLD_REQUEST hold;   /*   0: version AVB_DEBUG_PHC_HOLD_VERSION_2, action QUERY; otherwise as version 1 */
    AVB_DEBUG_PHC_OP_RECORD op;        /* 144 out: the last PHC_OFFSET_ADJUST record (in: ignored) */
} AVB_DEBUG_PHC_HOLD_REQUEST_V2;       /* 376 bytes */
#endif

typedef struct AVB_TIMESTAMP_REQUEST {
    avb_u64 timestamp; /* in for SET, out for GET */
    avb_u32 clock_id;  /* optional; 0 default */
    avb_u32 status;    /* NDIS_STATUS value */
} AVB_TIMESTAMP_REQUEST, *PAVB_TIMESTAMP_REQUEST;

/* Production clock frequency adjustment (replaces raw TIMINCA register access) */
typedef struct AVB_FREQUENCY_REQUEST {
    avb_u32 increment_ns;      /* Clock increment in nanoseconds per cycle (e.g., 8 for 8ns @ 125MHz) */
    avb_u32 increment_frac;    /* Fractional part (2^32 = 1ns, optional fine-tuning) */
    avb_u32 current_increment; /* out: current TIMINCA value before change */
    avb_u32 status;            /* NDIS_STATUS value */
} AVB_FREQUENCY_REQUEST, *PAVB_FREQUENCY_REQUEST;

/* PHC time offset adjustment (nanosecond-precision time correction) */
typedef struct AVB_OFFSET_REQUEST {
    INT64   offset_ns;  /* in: Offset in nanoseconds (positive or negative) */
    avb_u32 status;     /* out: NDIS_STATUS value */
} AVB_OFFSET_REQUEST, *PAVB_OFFSET_REQUEST;

/* Production clock configuration query (replaces raw register reads) */
typedef struct AVB_CLOCK_CONFIG {
    avb_u64 systim;            /* out: Current SYSTIM counter value */
    avb_u32 timinca;           /* out: Current clock increment configuration */
    avb_u32 tsauxc;            /* out: Auxiliary clock control register */
    avb_u32 clock_rate_mhz;    /* out: Base clock rate (125/156/200/250 MHz) */
    avb_u32 status;            /* out: NDIS_STATUS value */
} AVB_CLOCK_CONFIG, *PAVB_CLOCK_CONFIG;

/* RX packet timestamping enable (RXPBSIZE.CFG_TS_EN bit)
 * Allocates 16 bytes in packet buffer for hardware timestamp.
 * Must be set before enabling per-queue timestamping.
 * Requires port software reset (CTRL.RST) after changing.
 */
typedef struct AVB_RX_TIMESTAMP_REQUEST {
    avb_u32 enable;            /* in: 1=enable 16-byte timestamp in RX buffer, 0=disable */
    avb_u32 previous_rxpbsize; /* out: RXPBSIZE value before change */
    avb_u32 current_rxpbsize;  /* out: RXPBSIZE value after change */
    avb_u32 requires_reset;    /* out: 1=port reset required for change to take effect */
    avb_u32 status;            /* out: NDIS_STATUS value */
} AVB_RX_TIMESTAMP_REQUEST, *PAVB_RX_TIMESTAMP_REQUEST;

/* Per-queue timestamp enable (SRRCTL[n].TIMESTAMP bit)
 * Enables hardware timestamping for specific receive queue.
 * Requires RXPBSIZE.CFG_TS_EN=1 first.
 */
typedef struct AVB_QUEUE_TIMESTAMP_REQUEST {
    avb_u32 queue_index;       /* in: Queue index (0-3 for I210/I226) */
    avb_u32 enable;            /* in: 1=enable timestamping for this queue, 0=disable */
    avb_u32 previous_srrctl;   /* out: SRRCTL[n] value before change */
    avb_u32 current_srrctl;    /* out: SRRCTL[n] value after change */
    avb_u32 status;            /* out: NDIS_STATUS value */
} AVB_QUEUE_TIMESTAMP_REQUEST, *PAVB_QUEUE_TIMESTAMP_REQUEST;

/* Target time configuration (TRGTTIML/H registers)
 * Used for generating time-triggered interrupts or SDP output events.
 * When SYSTIM crosses the target time, interrupt/event is generated.
 */
typedef struct AVB_TARGET_TIME_REQUEST {
    avb_u32 timer_index;       /* in: Timer index (0 or 1) */
    avb_u64 target_time;       /* in: Target time in nanoseconds */
    avb_u32 enable_interrupt;  /* in: 1=enable interrupt when target reached */
    avb_u32 enable_sdp_output; /* in: 1=enable SDP pin output change */
    avb_u32 sdp_mode;          /* in: 0=level change, 1=pulse, 2=start clock */
    avb_u32 previous_target;   /* out: Previous target time (for verification) */
    avb_u32 status;            /* out: NDIS_STATUS value */
} AVB_TARGET_TIME_REQUEST, *PAVB_TARGET_TIME_REQUEST;

/* ---- IOCTL_AVB_TARGET_TIME_V2_QUERY / _ARM request (#515 increment 1; layout and values as published on #515, 2026-11-24:
 * D-1, D-3, D-4, D-7) ----
 * One 48-byte, 8-byte-aligned METHOD_BUFFERED structure for both codes. The API unit is nanoseconds of the adapter's hardware
 * PHC; the register encoding is the device backend's, never a binary split of this value (#515, #7 clarification).
 * - Actual input or output buffer < 48 bytes: STATUS_BUFFER_TOO_SMALL. Larger buffers are accepted; only 48 bytes are read and
 *   written. version != 2, size != 48, operation unknown or not matching the code, timer_index > 1, flags != 0, reserved0 or
 *   reserved1 != 0, or (QUERY) target_time_ns != 0: STATUS_INVALID_PARAMETER.
 * - Incoming result_target_ns / result_state are ignored (output-only) and overwritten on success (D-4).
 * - Success: Information 48; every error: Information 0. No status field: the NTSTATUS is the result.
 * - result_state other than VALID returns result_target_ns 0, an explicitly invalid value, never a zero-time claim (D-7).
 * - ARM (flags 0) programs only the selected target; no comparator, event, ownership or restoration promise (D-3).
 * DECLARATION ONLY: no handler exists yet; what a driver serves is the hardware tests' evidence (TC-TARGET-V2-001). */
#define AVB_TARGET_TIME_V2_VERSION 2u

#define AVB_TT_V2_OP_QUERY 1u
#define AVB_TT_V2_OP_ARM   2u

#define AVB_TT_V2_STATE_VALID                1u  /* decodable, no mismatch, coherence assumptions established */
#define AVB_TT_V2_STATE_UNDECODABLE          2u  /* outside the backend's documented representation; value 0 */
#define AVB_TT_V2_STATE_INCOHERENT           3u  /* a mismatch was observed while sampling; value 0 */
#define AVB_TT_V2_STATE_COHERENCE_UNVERIFIED 4u  /* no mismatch, but coherence assumptions not established; value 0 (D-7) */

typedef struct AVB_TARGET_TIME_V2_REQUEST {
    avb_u32 version;           /*  0 in  AVB_TARGET_TIME_V2_VERSION */
    avb_u32 size;              /*  4 in  sizeof(AVB_TARGET_TIME_V2_REQUEST) = 48; negotiation only, never a buffer bound */
    avb_u32 operation;         /*  8 in  AVB_TT_V2_OP_*; must match the code */
    avb_u32 timer_index;       /* 12 in  0 or 1 */
    avb_u32 flags;             /* 16 in  0 (increment 1, D-3) */
    avb_u32 reserved0;         /* 20 in  0 */
    avb_u64 target_time_ns;    /* 24 in  ARM: requested target; QUERY: 0 */
    avb_u64 result_target_ns;  /* 32 out QUERY: current target; ARM: target before this ARM; 0 unless result_state VALID */
    avb_u32 result_state;      /* 40 out AVB_TT_V2_STATE_* */
    avb_u32 reserved1;         /* 44 in/out 0 */
} AVB_TARGET_TIME_V2_REQUEST, *PAVB_TARGET_TIME_V2_REQUEST;                   /* 48 */

/* Compile-time size pin (offsets, alignment and codes: TC-ABI-034..036 in tests/unit/abi/test_ioctl_abi.c) */
#if defined(_KERNEL_MODE)
C_ASSERT(sizeof(AVB_TARGET_TIME_V2_REQUEST) == 48);
#elif defined(__cplusplus)
static_assert(sizeof(AVB_TARGET_TIME_V2_REQUEST) == 48, "target-time v2 request size changed");
#endif

/* Auxiliary timestamp query (AUXSTMPL/H registers)
 * Read captured timestamp from auxiliary timestamp registers.
 * Captured when SDP pin event occurs (if EN_TS0/EN_TS1 enabled).
 */
typedef struct AVB_AUX_TIMESTAMP_REQUEST {
    avb_u32 timer_index;       /* in: Auxiliary timer index (0 or 1) */
    avb_u64 timestamp;         /* out: Captured timestamp in nanoseconds */
    avb_u32 valid;             /* out: 1=timestamp is valid (AUTT0/AUTT1 flag set) */
    avb_u32 clear_flag;        /* in: 1=clear AUTT flag after reading */
    avb_u32 status;            /* out: NDIS_STATUS value */
} AVB_AUX_TIMESTAMP_REQUEST, *PAVB_AUX_TIMESTAMP_REQUEST;

/* ---- ABI versioning for provenance-extended structs ----
 * V1 sizes match the structs as shipped before the ts_provenance extension.
 * Drivers MUST accept V1-sized buffers and only write provenance when the
 * caller provided a V2-sized buffer.  Callers compiled against old headers
 * send V1 buffers and receive correct V1 responses; callers compiled against
 * new headers send V2 buffers and receive provenance too.
 */
#define AVB_TX_TIMESTAMP_REQUEST_V1_SIZE    24u   /* sizeof without ts_provenance/_reserved */
#define AVB_TEST_SEND_PTP_REQUEST_V1_SIZE   32u   /* sizeof without ts_provenance/_reserved */

/* ---- Timestamp provenance constants ----
 * Returned in ts_provenance fields of AVB_TX_TIMESTAMP_REQUEST and
 * AVB_TEST_SEND_PTP_REQUEST.
 *
 * Consumers MUST treat any value other than AVB_TX_PROV_VERIFIED_HARDWARE_TX
 * as NOT_VERIFIED for hardware TX-PHC correlation claims; report SKIP instead
 * of PASS when the provenance is weaker than VERIFIED_HARDWARE_TX.
 */
#define AVB_TX_PROV_UNAVAILABLE           0u  /* hardware not ready; no timestamp available */
#define AVB_TX_PROV_PRE_SEND_PHC          1u  /* SYSTIM sampled BEFORE NdisFSendNetBufferLists — not an egress timestamp */
#define AVB_TX_PROV_SOFTWARE_FALLBACK     2u  /* wall-clock fallback (SYSTIME_RC_SW_OK) — correct ns domain but not hardware MMIO */
#define AVB_TX_PROV_NDIS_TX_COMPLETION    3u  /* NDIS 6.82 TaggedTransmitHw (slot 26) from FilterSendNetBufferListsComplete */
#define AVB_TX_PROV_VERIFIED_HARDWARE_TX  4u  /* hardware egress latch read from TXSTMPL/TXSTMPH FIFO after send-complete */
#define AVB_RX_PROV_HARDWARE_REGISTER     5u  /* hardware RX timestamp read from RXSTMPL/H register pair (not a TX event) */

/* ---- Single-atomic packed record: timestamp + provenance in one LONGLONG ----
 * Stored in AVB_DEVICE_CONTEXT::last_ndis_tx_record (volatile LONGLONG).
 * Atomic read-modify-write via InterlockedExchange64 — no separate provenance field,
 * no write-ordering or reader-retry needed, concurrent writers safe (last wins).
 *
 * Bit layout (ULONGLONG view):
 *   Bits 63-61 : provenance (3 bits; AVB_TX_PROV_* values 0-7)
 *   Bits 60-0  : timestamp_ns (61 bits; max 2.305e18 ns > today's Unix+TAI ~1.79e18 ns)
 *
 * Zero value = no record (cleared by GET_TX_TIMESTAMP or context zeroing).
 * When ts_ns == 0: pack always produces 0 (prov irrelevant). */
#define AVB_TX_RECORD_PROV_SHIFT  61ULL
#define AVB_TX_RECORD_PROV_MASK   ((ULONGLONG)0x7 << 61)
#define AVB_TX_RECORD_TS_MASK     (~AVB_TX_RECORD_PROV_MASK)
/* Pack ts+prov into a record; yields 0 when ts==0 regardless of prov. */
#define AVB_TX_RECORD_PACK(ts_ns, prov)  \
    ((LONGLONG)( (ULONGLONG)(ts_ns) != 0ULL                                              \
        ? ((ULONGLONG)(ts_ns) & AVB_TX_RECORD_TS_MASK) |                                 \
          (((ULONGLONG)(prov) & 0x7ULL) << AVB_TX_RECORD_PROV_SHIFT)                     \
        : 0ULL ))
#define AVB_TX_RECORD_GET_TS(r)    ((ULONGLONG)((LONGLONG)(r)) & AVB_TX_RECORD_TS_MASK)
#define AVB_TX_RECORD_GET_PROV(r)  ((avb_u32)(((ULONGLONG)((LONGLONG)(r))) >> AVB_TX_RECORD_PROV_SHIFT))

/* TX timestamp retrieval (TXSTMPL/H registers)
 * Read TX timestamp from hardware FIFO.
 * Implements: Issue #35 (REQ-F-IOCTL-TS-001) - TX timestamp retrieval
 *
 * Hardware behavior:
 * - When packet with 2STEP_1588 flag is transmitted, hardware latches SYSTIM into TXSTMPL/H
 * - Bit 31 of TXSTMPH indicates valid timestamp in FIFO
 * - Reading TXSTMPL advances FIFO to next entry
 * - FIFO depth: typically 4-8 entries (device-specific)
 *
 * Critical: Must read TXSTMPL before TXSTMPH to unlock registers for next capture
 */
typedef struct AVB_TX_TIMESTAMP_REQUEST {
    avb_u64 timestamp_ns;      /* out: TX timestamp in nanoseconds */
    avb_u32 valid;             /* out: 1=timestamp present, 0=no timestamp available */
    avb_u32 sequence_id;       /* out: Packet sequence ID (if tracking enabled) */
    avb_u32 adapter_index;     /* in:  Adapter index (0-based, for multi-adapter systems) */
    avb_u32 status;            /* out: NDIS_STATUS value */
    avb_u32 ts_provenance;     /* out: AVB_TX_PROV_* constant describing timestamp origin */
    avb_u32 _reserved;         /* reserved; write 0 */
} AVB_TX_TIMESTAMP_REQUEST, *PAVB_TX_TIMESTAMP_REQUEST;

/* Test IOCTL: Send PTP packet from kernel
 * Implements: Step 8 (Kernel-Mode Test Packet Injection)
 *
 * Purpose: Solves Npcap bypass issue by injecting PTP packets directly
 *          from kernel mode via NdisFSendNetBufferLists, ensuring filter
 *          driver can attach hardware timestamping metadata.
 *
 * Workflow:
 * 1. User-mode test calls IOCTL_AVB_TEST_SEND_PTP
 * 2. Kernel allocates NET_BUFFER_LIST and crafts PTP Sync frame
 * 3. Calls NdisFSendNetBufferLists → routes through FilterSendNetBufferLists
 * 4. Filter detects EtherType 0x88F7 → attaches NdisHardwareTimestampInfo metadata
 * 5. Miniport driver sets 2STEP_1588 descriptor bit → hardware captures TX timestamp
 * 6. Test retrieves timestamp via IOCTL_AVB_GET_TX_TIMESTAMP (49)
 *
 * NOTE: timestamp_ns and phc_at_send_ns are TWO DISTINCT PHC snapshots captured at
 * different points within the same kernel IOCTL call.  Neither is a hardware egress
 * timestamp from the TXSTMPL/TXSTMPH FIFO.  ts_provenance is always PRE_SEND_PHC or
 * SOFTWARE_FALLBACK.  For hardware TX-PHC correlation, use IOCTL_AVB_GET_TX_TIMESTAMP
 * and verify ts_provenance == AVB_TX_PROV_VERIFIED_HARDWARE_TX before claiming PASS.
 */
typedef struct AVB_TEST_SEND_PTP_REQUEST {
    avb_u32 adapter_index;     /* in:  Adapter index (0-based, for multi-adapter systems) */
    avb_u32 sequence_id;       /* in:  PTP sequence ID for packet tracking */
    avb_u32 packets_sent;      /* out: Number of packets successfully queued for transmission */
    avb_u32 status;            /* out: NDIS_STATUS value */
    avb_u64 timestamp_ns;      /* out: PRE-SEND SYSTIM snapshot (captured just before NdisFSendNetBufferLists) */
    avb_u64 phc_at_send_ns;    /* out: IOCTL-ENTRY SYSTIM snapshot (captured after buffer probe, before ring setup).
                                *      delta = timestamp_ns - phc_at_send_ns represents kernel IOCTL setup overhead
                                *      (~100-500 ns); both are pre-send and neither is a hardware egress timestamp.
                                *      ts_provenance distinguishes software-fallback from hardware SYSTIM paths. */
    avb_u32 ts_provenance;     /* out: AVB_TX_PROV_PRE_SEND_PHC or AVB_TX_PROV_SOFTWARE_FALLBACK */
    avb_u32 _reserved;         /* reserved; write 0 */
} AVB_TEST_SEND_PTP_REQUEST, *PAVB_TEST_SEND_PTP_REQUEST;

/* Hardware timestamping control (TSAUXC register) 
 * Based on Intel Foxville Ethernet Controller specification:
 * - Bit 31: Disable SYSTIM0 (primary timer)
 * - Bit 30: DIS_TS_CLEAR (auto-clear timestamp interrupt flags)
 * - Bit 29: Disable SYSTIM3
 * - Bit 28: Disable SYSTIM2
 * - Bit 27: Disable SYSTIM1
 * - Bits 10-11: AUTT1 (Auxiliary Timestamp 1)
 * - Bit 9: AUTT0 (Auxiliary Timestamp 0)
 * - Bit 8: EN_TS0 (Enable timestamp on SDP to AUXSTMP0)
 * - Bit 10: EN_TS1 (Enable timestamp on SDP to AUXSTMP1)
 * - Bit 4: EN_TT1 (Enable target time 1 interrupt)
 * - Bit 0: EN_TT0 (Enable target time 0 interrupt)
 */
typedef struct AVB_HW_TIMESTAMPING_REQUEST {
    avb_u32 enable;            /* in: 1=enable HW timestamping (clear bit 31), 0=disable (set bit 31) */
    avb_u32 timer_mask;        /* in: Bitmask of timers to enable (bit 0=SYSTIM0, bit 1=SYSTIM1, etc.) Default: 0x1 (SYSTIM0 only) */
    avb_u32 enable_target_time; /* in: 1=enable target time interrupts (EN_TT0/EN_TT1), 0=disable */
    avb_u32 enable_aux_ts;     /* in: 1=enable auxiliary timestamp capture on SDP pins, 0=disable */
    avb_u32 previous_tsauxc;   /* out: TSAUXC value before change */
    avb_u32 current_tsauxc;    /* out: TSAUXC value after change */
    avb_u32 status;            /* out: NDIS_STATUS value */
} AVB_HW_TIMESTAMPING_REQUEST, *PAVB_HW_TIMESTAMPING_REQUEST;

typedef struct AVB_TAS_REQUEST {
    struct tsn_tas_config  config;
    avb_u32                status; /* NDIS_STATUS value */
} AVB_TAS_REQUEST, *PAVB_TAS_REQUEST;

/* TAS state query response (IOCTL_AVB_GET_TAS_STATE).
 * Returns driver-tracked armed state and last programmed GCL parameters.
 * No input fields required; output only. */
/* Values of AVB_TAS_STATE.armed. Any nonzero value means the adapter is not clean */
#define AVB_TAS_STATE_CLEAN 0u   /* no TAS operation of this driver left state behind */
#define AVB_TAS_STATE_ARMED 1u   /* a schedule was written: by IOCTL_AVB_SETUP_TAS, or by IOCTL_AVB_TAS_ACTIVATE (#357) */
#define AVB_TAS_STATE_DIRTY 2u   /* a TAS operation failed and restoration is not established (its restore did not complete, or
                                    TAS_ACTIVATE's transmit-mode write had reached the adapter, which a readback cannot prove
                                    restored):
                                    hardware state unknown, a NIC cycle is owed */

typedef struct AVB_TAS_STATE {
    avb_u32               armed;   /* out: AVB_TAS_STATE_CLEAN, _ARMED or _DIRTY */
    struct tsn_tas_config  config;  /* out: last programmed GCL (valid only when armed=1) */
    avb_u32               status;  /* out: NDIS_STATUS value */
} AVB_TAS_STATE, *PAVB_TAS_STATE;

/* TAS disarm response (IOCTL_AVB_DISARM_TAS). No input required. */
typedef struct AVB_DISARM_TAS_REQUEST {
    avb_u32 status; /* out: NDIS_STATUS value */
} AVB_DISARM_TAS_REQUEST, *PAVB_DISARM_TAS_REQUEST;

typedef struct AVB_FP_REQUEST {
    struct tsn_fp_config   config;
    avb_u32                status; /* NDIS_STATUS value */
} AVB_FP_REQUEST, *PAVB_FP_REQUEST;

typedef struct AVB_PTM_REQUEST {
    struct ptm_config      config;
    avb_u32                status; /* NDIS_STATUS value */
} AVB_PTM_REQUEST, *PAVB_PTM_REQUEST;

typedef struct AVB_MDIO_REQUEST {
    avb_u32 page;
    avb_u32 reg;
    avb_u16 value;   /* out for READ, in for WRITE */
    avb_u32 status;  /* NDIS_STATUS value */
} AVB_MDIO_REQUEST, *PAVB_MDIO_REQUEST;

/* Enumeration and adapter selection */
typedef struct AVB_ENUM_REQUEST {
    avb_u32 index;        /* in: adapter index to query (0..N-1) */
    avb_u32 count;        /* out: total adapter count */
    avb_u16 vendor_id;    /* out */
    avb_u16 device_id;    /* out */
    avb_u32 capabilities; /* out: INTEL_CAP_* bitmask */
    avb_u32 status;       /* out: NDIS_STATUS */
} AVB_ENUM_REQUEST, *PAVB_ENUM_REQUEST;

typedef struct AVB_OPEN_REQUEST {
    avb_u16 vendor_id;    /* in */
    avb_u16 device_id;    /* in */
    avb_u32 index;        /* in: adapter instance index (0-based) for multi-adapter */
    avb_u32 status;       /* out: NDIS_STATUS */
} AVB_OPEN_REQUEST, *PAVB_OPEN_REQUEST;

typedef struct AVB_TS_SUBSCRIBE_REQUEST {
    avb_u32 types_mask;   /* in: bitmask of event types */
    avb_u16 vlan;         /* in: optional filter */
    avb_u8  pcp;          /* in: optional filter */
    avb_u8  reserved0;    /* align */
    avb_u32 ring_id;      /* in/out: ring identifier */
    avb_u32 status;       /* out: NDIS_STATUS */
} AVB_TS_SUBSCRIBE_REQUEST, *PAVB_TS_SUBSCRIBE_REQUEST;

typedef struct AVB_TS_RING_MAP_REQUEST {
    avb_u32 ring_id;      /* in */
    avb_u32 length;       /* in/out: requested/actual length in bytes */
    avb_u64 user_cookie;  /* in: opaque UM cookie; KM echoes back */
    avb_u64 shm_token;    /* out: opaque token to map shared buffer (HANDLE value on UM) */
    avb_u32 status;       /* out: NDIS_STATUS */
} AVB_TS_RING_MAP_REQUEST, *PAVB_TS_RING_MAP_REQUEST;

typedef struct AVB_TS_UNSUBSCRIBE_REQUEST {
    avb_u32 ring_id;      /* in: Subscription ID to clean up */
    avb_u32 status;       /* out: NDIS_STATUS */
} AVB_TS_UNSUBSCRIBE_REQUEST, *PAVB_TS_UNSUBSCRIBE_REQUEST;

typedef struct AVB_QAV_REQUEST {
    avb_u8  tc;           /* traffic class */
    avb_u8  reserved1[3]; /* align */
    avb_u32 idle_slope;   /* bytes/sec */
    avb_u32 send_slope;   /* bytes/sec (two's complement if negative) */
    avb_u32 hi_credit;    /* bytes */
    avb_u32 lo_credit;    /* bytes */
    avb_u32 status;       /* out: NDIS_STATUS */
} AVB_QAV_REQUEST, *PAVB_QAV_REQUEST;

/* Hardware lifecycle state machine (shared ABI) */
typedef enum _AVB_HW_STATE {
    AVB_HW_TEARDOWN  = -1,   /* Context is being freed; no new IOCTL access allowed */
    AVB_HW_UNBOUND   =  0,   /* Filter not yet attached to supported Intel miniport */
    AVB_HW_BOUND,            /* Filter attached to supported Intel adapter (no BAR/MMIO yet) */
    AVB_HW_BAR_MAPPED,       /* BAR0 resources discovered + MMIO mapped + basic register access validated */
    AVB_HW_PTP_READY         /* PTP clock verified incrementing & timestamp capture enabled */
} AVB_HW_STATE;

/* Hardware state query (diagnostics) */
typedef struct AVB_HW_STATE_QUERY {
    avb_u32 hw_state;     /* AVB_HW_STATE enum value */
    avb_u16 vendor_id;
    avb_u16 device_id;
    avb_u32 capabilities; /* hardware capability bitmask (INTEL_CAP_*) */
    avb_u32 reserved;     /* LWF driver-supported capability bitmask (INTEL_CAP_*) */
} AVB_HW_STATE_QUERY, *PAVB_HW_STATE_QUERY;

/* Accessor for AVB_HW_STATE_QUERY.reserved to preserve ABI size and layout. */
#define AVB_HW_STATE_DRIVER_CAPABILITIES(_q_) ((_q_).reserved)

/*==============================================================================
 * Ring Buffer Structures (Issue #13 - Timestamp Event Subscription)
 *============================================================================*/

/* Timestamp event types (bitmask for types_mask) */
#define TS_EVENT_RX_TIMESTAMP      0x00000001  /* RX packet timestamped */
#define TS_EVENT_TX_TIMESTAMP      0x00000002  /* TX packet complete + timestamped */
#define TS_EVENT_TARGET_TIME       0x00000004  /* Target time reached (SDP0) */
#define TS_EVENT_AUX_TIMESTAMP     0x00000008  /* Aux timestamp captured (GPIO) */
#define TS_EVENT_ERROR             0x00000010  /* Timestamp error (overflow, invalid) */

/* Timestamp event entry (written to ring buffer by driver ISR) */
typedef struct AVB_TIMESTAMP_EVENT {
    avb_u64  timestamp_ns;      /* [0-7]   Hardware timestamp (System Time Register in ns) */
    avb_u32  event_type;        /* [8-11]  One of TS_EVENT_* constants */
    avb_u32  sequence_num;      /* [12-15] Monotonically increasing sequence number */
    avb_u16  vlan_id;           /* [16-17] VLAN tag (if present, else INTEL_MASK_16BIT) */
    avb_u8   pcp;               /* [18]    Priority Code Point (802.1Q) */
    avb_u8   queue;             /* [19]    Tx/Rx queue number */
    avb_u16  packet_length;     /* [20-21] Packet length (bytes) */
    avb_u8   trigger_source;    /* [22]    PTP message type / Target time source / GPIO pin */
    avb_u8   reserved[1];       /* [23]    Alignment pad */
    /* IEEE 1588-2019 §9.5 correctionField: signed 64-bit fixed-point, 2^-16 ns units.
     * Positive or NEGATIVE — MUST be declared INT64 (signed), not UINT64.
     * To convert to nanoseconds: correctionField >> 16 (arithmetic right-shift). */
    avb_i64  correction_field;  /* [24-31] PTP correctionField from packet header (0 if N/A) */
} AVB_TIMESTAMP_EVENT, *PAVB_TIMESTAMP_EVENT;

/* Ring buffer header (lock-free producer/consumer) 
 * 
 * Layout in memory:
 *   [AVB_TIMESTAMP_RING_HEADER] (64 bytes)
 *   [AVB_TIMESTAMP_EVENT[0]]
 *   [AVB_TIMESTAMP_EVENT[1]]
 *   ...
 *   [AVB_TIMESTAMP_EVENT[count-1]]
 * 
 * Lock-free protocol:
 *   Producer (Driver ISR):
 *     1. local_prod = producer_index (atomic read)
 *     2. if ((local_prod + 1) & mask) == consumer_index: ring full, drop event
 *     3. events[local_prod & mask] = new_event
 *     4. MemoryBarrier() - ensure event written before index update
 *     5. producer_index++ (atomic write)
 * 
 *   Consumer (User Mode):
 *     1. local_cons = consumer_index (atomic read)
 *     2. if (local_cons == producer_index): ring empty, no events
 *     3. event = events[local_cons & mask]
 *     4. MemoryBarrier() - ensure event read before index update
 *     5. consumer_index++ (atomic write)
 */
typedef struct AVB_TIMESTAMP_RING_HEADER {
    volatile avb_u32 producer_index;  /* Written by driver (ISR context) */
    volatile avb_u32 consumer_index;  /* Written by user (any context) */
    avb_u32 mask;                     /* (count - 1) for wrap-around (count is power of 2) */
    avb_u32 count;                    /* Ring size (power of 2: 64, 128, 256, ..., 4096) */
    volatile avb_u32 overflow_count;  /* Number of events dropped due to full ring */
    avb_u32 event_mask;               /* Copy of subscription event_mask for diagnostics */
    avb_u16 vlan_filter;              /* Copy of VLAN filter (INTEL_MASK_16BIT = no filter) */
    avb_u8  pcp_filter;               /* Copy of PCP filter (0xFF = no filter) */
    avb_u8  reserved0;                /* Align */
    avb_u64 total_events;             /* Total events posted (including dropped) */
    avb_u8  reserved[32];             /* Pad to 64 bytes (cache-line boundary) */
    /* AVB_TIMESTAMP_EVENT events[count]; // Follows immediately in memory */
} AVB_TIMESTAMP_RING_HEADER, *PAVB_TIMESTAMP_RING_HEADER;

/* IEEE 802.1AS-2020 §11.3 timestampCorrectionPortDS latency calibration.
 * Input to IOCTL_AVB_SET_PORT_LATENCY.
 *
 * ingress_latency_ns — time (ns) from physical wire arrival to hardware RX timestamp latch.
 *                      Driver ADDS this to each RX timestamp before posting the event.
 * egress_latency_ns  — time (ns) from hardware TX timestamp latch to physical wire departure.
 *                      Driver ADDS this to each TX timestamp before posting the event.
 *
 * Both fields are signed INT64:
 *   A NIC that latches the timestamp slightly BEFORE the wire event has a NEGATIVE latency.
 *   A NIC that latches the timestamp slightly AFTER  the wire event has a POSITIVE latency.
 *
 * Set both to 0  (default) for no correction.
 * Typical calibrated values: ±10 ns to ±200 ns depending on PHY.
 */
typedef struct AVB_PORT_LATENCY_REQUEST {
    avb_i64 ingress_latency_ns;  /* Added to RX hardware timestamps (signed, nanoseconds) */
    avb_i64 egress_latency_ns;   /* Added to TX hardware timestamps (signed, nanoseconds) */
} AVB_PORT_LATENCY_REQUEST, *PAVB_PORT_LATENCY_REQUEST;

/**
 * Per-adapter runtime statistics returned by IOCTL_AVB_GET_STATISTICS.
 * Implements: #270 (TEST-STATISTICS-001)
 * Verifies:   #67  (REQ-F-STATISTICS-001)
 *
 * Structure size MUST be 24 × 8 = 192 bytes with 8-byte packing.
 * Tests assert sizeof(AVB_DRIVER_STATISTICS) == 192.
 *
 * ABI history:
 *   v1.0 (ABI 0x00010000): 13 fields, 104 bytes — basic traffic + IOCTL counters
 *   v2.0 (ABI 0x00020000): 24 fields, 192 bytes — + lifecycle/datapath coverage fields
 */
#pragma pack(push, 8)
typedef struct _AVB_DRIVER_STATISTICS {
    /* --- Original 13 fields (ABI 1.0) ------------------------------------ */
    avb_u64 TxPackets;               /* Transmitted packet count               (offset   0) */
    avb_u64 RxPackets;               /* Received packet count                  (offset   8) */
    avb_u64 TxBytes;                 /* Transmitted byte count                 (offset  16) */
    avb_u64 RxBytes;                 /* Received byte count                    (offset  24) */
    avb_u64 PhcQueryCount;           /* PHC time query IOCTL calls             (offset  32) */
    avb_u64 PhcAdjustCount;          /* PHC frequency-adjust IOCTL calls       (offset  40) */
    avb_u64 PhcSetCount;             /* PHC set-time IOCTL calls               (offset  48) */
    avb_u64 TimestampCount;          /* Hardware timestamp captures            (offset  56) */
    avb_u64 IoctlCount;              /* Total IOCTL dispatch calls             (offset  64) */
    avb_u64 ErrorCount;              /* IOCTL calls that returned an error     (offset  72) */
    avb_u64 MemoryAllocFailures;     /* NdisAllocate* failures                 (offset  80) */
    avb_u64 HardwareFaults;          /* Hardware-fault events                  (offset  88) */
    avb_u64 FilterAttachCount;       /* FilterAttach invocations               (offset  96) */
    /* --- Extended fields (ABI 2.0) — lifecycle and datapath coverage ------ */
    avb_u64 FilterPauseCount;        /* FilterPause entry count                (offset 104) */
    avb_u64 FilterRestartCount;      /* FilterRestart entry count              (offset 112) */
    avb_u64 FilterDetachCount;       /* FilterDetach entry count               (offset 120) */
    avb_u64 OutstandingSendNBLs;     /* Outstanding send NBL gauge             (offset 128)
                                      * Inc: FilterSendNetBufferLists entry
                                      * Dec: FilterSendNetBufferListsComplete  */
    avb_u64 OutstandingReceiveNBLs;  /* Outstanding receive NBL gauge          (offset 136)
                                      * Inc: FilterReceiveNetBufferLists entry
                                      * Dec: FilterReturnNetBufferLists        */
    avb_u64 OidRequestCount;         /* FilterOidRequest entry count           (offset 144) */
    avb_u64 OidCompleteCount;        /* FilterOidRequestComplete entry count   (offset 152) */
    avb_u64 OutstandingOids;         /* Outstanding OID gauge                  (offset 160)
                                      * Inc: FilterOidRequest entry
                                      * Dec: FilterOidRequestComplete          */
    avb_u64 FilterStatusCount;       /* FilterStatus invocations               (offset 168) */
    avb_u64 FilterNetPnPCount;       /* FilterNetPnPEvent invocations          (offset 176) */
    avb_u64 PauseRestartGeneration;  /* Inc at FilterPause entry — cycle count (offset 184) */
} AVB_DRIVER_STATISTICS, *PAVB_DRIVER_STATISTICS;
#pragma pack(pop)

/*==============================================================================
 * ATDECC Entity Event Subscription (Issue #236 — IEEE 1722.1 §7.5 ADP)
 *
 * Provides a subscribe/poll/unsubscribe API for IEEE 1722.1 ATDECC entity
 * discovery events (Entity Available / Entity Departing) announced via ADP.
 *
 * IOCTLs:
 *   IOCTL_AVB_ATDECC_EVENT_SUBSCRIBE   (58) — register subscription, return handle
 *   IOCTL_AVB_ATDECC_EVENT_POLL        (59) — non-blocking dequeue of next event
 *   IOCTL_AVB_ATDECC_EVENT_UNSUBSCRIBE (62) — release subscription handle
 *
 * Usage flow:
 *   1. SUBSCRIBE  → receive subscription_id
 *   2. Poll loop: POLL(subscription_id) → event_available=1 + entity_guid/event_type
 *   3. UNSUBSCRIBE(subscription_id)  when done
 *============================================================================*/

/* ATDECC event type bitmask (use in event_mask for SUBSCRIBE; set in event_type on POLL) */
#define ATDECC_EVENT_ENTITY_AVAILABLE    0x00000001u  /* ADP Entity Available received  */
#define ATDECC_EVENT_ENTITY_DEPARTING    0x00000002u  /* ADP Entity Departing received  */
#define ATDECC_EVENT_ENTITY_DISCOVER     0x00000004u  /* ADP Entity Discover received   */

/* Subscribe to ATDECC entity events */
typedef struct AVB_ATDECC_SUBSCRIBE_REQUEST {
    avb_u32 event_mask;        /* in:  ATDECC_EVENT_* bitmask (≥1 bit required) */
    avb_u32 subscription_id;   /* out: opaque 1-based subscription handle        */
    avb_u32 status;            /* out: 0=NDIS_STATUS_SUCCESS, else error         */
} AVB_ATDECC_SUBSCRIBE_REQUEST, *PAVB_ATDECC_SUBSCRIBE_REQUEST;

/* Poll (non-blocking dequeue) for the next queued ATDECC event */
typedef struct AVB_ATDECC_POLL_REQUEST {
    avb_u32 subscription_id;   /* in:  subscription handle from SUBSCRIBE         */
    avb_u32 timeout_ms;        /* in:  reserved — always non-blocking in v1       */
    avb_u64 entity_guid;       /* out: EUI-64 entity GUID                         */
    avb_u32 capabilities;      /* out: ATDECC entity capabilities bitmask         */
    avb_u32 event_type;        /* out: ATDECC_EVENT_* constant for this event     */
    avb_u32 event_available;   /* out: 1=event returned, 0=queue empty            */
    avb_u32 status;            /* out: 0=NDIS_STATUS_SUCCESS, else error          */
} AVB_ATDECC_POLL_REQUEST, *PAVB_ATDECC_POLL_REQUEST;

/* IOCTL codes */
#define IOCTL_AVB_ATDECC_EVENT_SUBSCRIBE    _NDIS_CONTROL_CODE(58, METHOD_BUFFERED)
#define IOCTL_AVB_ATDECC_EVENT_POLL         _NDIS_CONTROL_CODE(59, METHOD_BUFFERED)
#define IOCTL_AVB_ATDECC_EVENT_UNSUBSCRIBE  _NDIS_CONTROL_CODE(62, METHOD_BUFFERED)

/*==============================================================================
 * IEEE 802.1Q VLAN Tagging (Issue #213)
 * IOCTLs:
 *   IOCTL_AVB_VLAN_ENABLE  (53) — enable VLAN insertion / RX strip
 *   IOCTL_AVB_VLAN_DISABLE (54) — disable VLAN insertion
 *============================================================================*/
typedef struct AVB_VLAN_REQUEST {
    avb_u16 vlan_id;     /* in:  802.1Q VLAN ID (1-4094) */
    avb_u8  pcp;         /* in:  Priority Code Point (0-7) */
    avb_u8  strip_rx;    /* in:  1=strip 802.1Q tag on RX */
    avb_u16 vlan_id_out; /* out: current vlan_id for read-back */
    avb_u8  pcp_out;     /* out: current pcp for read-back */
    avb_u8  enabled;     /* out: 1=VLAN insertion currently enabled */
    avb_u32 status;      /* out: NDIS_STATUS */
} AVB_VLAN_REQUEST, *PAVB_VLAN_REQUEST;

#define IOCTL_AVB_VLAN_ENABLE    _NDIS_CONTROL_CODE(53, METHOD_BUFFERED)
#define IOCTL_AVB_VLAN_DISABLE   _NDIS_CONTROL_CODE(54, METHOD_BUFFERED)

/*==============================================================================
 * IEEE 802.3az Energy-Efficient Ethernet — LPI (Issue #223)
 * IOCTLs:
 *   IOCTL_AVB_EEE_ENABLE  (55) — enable LPI (program EEER register)
 *   IOCTL_AVB_EEE_DISABLE (56) — disable LPI (clear EEER register)
 *============================================================================*/
typedef struct AVB_EEE_REQUEST {
    avb_u32 lpi_timer_us;  /* in:  LPI Assert timer in microseconds (1-255) */
    avb_u32 eeer_readback; /* out: EEER register value after write */
    avb_u32 status;        /* out: NDIS_STATUS */
} AVB_EEE_REQUEST, *PAVB_EEE_REQUEST;

#define IOCTL_AVB_EEE_ENABLE     _NDIS_CONTROL_CODE(55, METHOD_BUFFERED)
#define IOCTL_AVB_EEE_DISABLE    _NDIS_CONTROL_CODE(56, METHOD_BUFFERED)

/*==============================================================================
 * IEEE 802.1Qbb Priority Flow Control (Issue #219)
 * IOCTL:
 *   IOCTL_AVB_PFC_ENABLE (57) — req.enable=1 enables, req.enable=0 disables
 * Note: IOCTL_AVB_PFC_DISABLE is an alias; req.enable field selects operation.
 *============================================================================*/
typedef struct AVB_PFC_REQUEST {
    avb_u8  enable;          /* in:  1=enable, 0=disable */
    avb_u8  priority_mask;   /* in:  8-bit bitmask of PFC-enabled Traffic Classes */
    avb_u8  quanta[8];       /* in:  per-TC pause quanta (0=default 0xFFFF) */
    avb_u32 pfctop_readback; /* out: PFCTOP register after write */
    avb_u32 status;          /* out: NDIS_STATUS */
} AVB_PFC_REQUEST, *PAVB_PFC_REQUEST;

#define IOCTL_AVB_PFC_ENABLE     _NDIS_CONTROL_CODE(57, METHOD_BUFFERED)
#define IOCTL_AVB_PFC_DISABLE    IOCTL_AVB_PFC_ENABLE  /* same code; req.enable=0 disables */

/*==============================================================================
 * IEEE 802.1Qat Stream Reservation Protocol (Issue #211)
 * IOCTLs:
 *   IOCTL_AVB_SRP_REGISTER_STREAM   (60) — reserve bandwidth for a stream
 *   IOCTL_AVB_SRP_DEREGISTER_STREAM (61) — release a stream reservation
 *============================================================================*/
#define SRP_CLASS_A  0u   /* max latency <2ms,  observation interval 125us */
#define SRP_CLASS_B  1u   /* max latency <50ms, observation interval 250us */

typedef struct AVB_SRP_REGISTER_REQUEST {
    avb_u64 stream_id;          /* in:  IEEE 802.1Qat 64-bit stream identifier */
    avb_u32 bandwidth_bps;      /* in:  required bandwidth in bits per second */
    avb_u16 vlan_id;            /* in:  802.1Q VLAN ID for the stream */
    avb_u8  priority;           /* in:  802.1p PCP (5=SR Class A, 4=SR Class B) */
    avb_u8  latency_class;      /* in:  SRP_CLASS_A or SRP_CLASS_B */
    avb_u16 max_frame_size;     /* in:  maximum frame size in bytes */
    avb_u8  reserved[2];        /* padding */
    avb_u32 reservation_handle; /* out: opaque 1-based handle for deregistration */
    avb_u32 reserved_bw_bps;    /* out: actual bandwidth reserved by driver */
    avb_u32 status;             /* out: NDIS_STATUS */
} AVB_SRP_REGISTER_REQUEST, *PAVB_SRP_REGISTER_REQUEST;

typedef struct AVB_SRP_DEREGISTER_REQUEST {
    avb_u32 reservation_handle; /* in:  handle returned by REGISTER_STREAM */
    avb_u32 status;             /* out: NDIS_STATUS */
} AVB_SRP_DEREGISTER_REQUEST, *PAVB_SRP_DEREGISTER_REQUEST;

#define IOCTL_AVB_SRP_REGISTER_STREAM    _NDIS_CONTROL_CODE(60, METHOD_BUFFERED)
#define IOCTL_AVB_SRP_DEREGISTER_STREAM  _NDIS_CONTROL_CODE(61, METHOD_BUFFERED)

/*==============================================================================
 * PHC ↔ System Cross-Timestamp (Issue #48 / REQ-F-IOCTL-PHC-004)
 * IOCTL:
 *   IOCTL_AVB_PHC_CROSSTIMESTAMP (63) — atomically sample PHC (SYSTIM via
 *   ops->get_systime) and system counter (KeQueryPerformanceCounter) so
 *   user-mode can compute the PHC↔wall-clock offset to <10µs accuracy.
 *
 * Input:  AVB_CROSS_TIMESTAMP_REQUEST.adapter_index  (which adapter)
 * Output: AVB_CROSS_TIMESTAMP_REQUEST.phc_time_ns    (PHC nanoseconds)
 *         AVB_CROSS_TIMESTAMP_REQUEST.system_qpc     (QPC ticks)
 *         AVB_CROSS_TIMESTAMP_REQUEST.qpc_frequency  (QPC Hz)
 *         AVB_CROSS_TIMESTAMP_REQUEST.valid           (1=both reads OK)
 *         AVB_CROSS_TIMESTAMP_REQUEST.status          (NDIS_STATUS)
 *
 * Accuracy note: the two reads are sequential (not HW-atomic).  Latency
 * is typically <1µs on modern x86; worst-case interrupt latency may push
 * this to ~10µs which is still within the REQ-F-IOCTL-PHC-004 budget.
 *
 * HAL compliance: phc_time_ns read via ops->get_systime() — no register
 * addresses in src/.
 *============================================================================*/
typedef struct AVB_CROSS_TIMESTAMP_REQUEST {
    avb_u32 adapter_index; /* in:  adapter index (0-based, from ENUM_ADAPTERS) */
    avb_u64 phc_time_ns;   /* out: PHC time in nanoseconds (ops->get_systime)  */
    avb_u64 system_qpc;    /* out: KeQueryPerformanceCounter tick value         */
    avb_u64 qpc_frequency; /* out: QPC ticks per second                        */
    avb_u32 valid;         /* out: 1=both reads succeeded                      */
    avb_u32 status;        /* out: NDIS_STATUS value                           */
} AVB_CROSS_TIMESTAMP_REQUEST, *PAVB_CROSS_TIMESTAMP_REQUEST;

/* Compile-time size verification for V1. */
#if defined(_KERNEL_MODE)
C_ASSERT(sizeof(AVB_CROSS_TIMESTAMP_REQUEST) == 40);
#elif defined(__cplusplus)
static_assert(sizeof(AVB_CROSS_TIMESTAMP_REQUEST) == 40, "V1 size changed");
#endif

#define IOCTL_AVB_PHC_CROSSTIMESTAMP     _NDIS_CONTROL_CODE(63, METHOD_BUFFERED)

/*============================================================================
 * IOCTL_AVB_PHC_CROSSTIMESTAMP_V2 (67) — PHC cross-timestamp with provenance.
 *
 * Same semantics as IOCTL_AVB_PHC_CROSSTIMESTAMP (code 63), but additionally
 * reports the provenance of the PHC sample so callers can distinguish
 * hardware-register reads from software wall-clock fallback.
 *
 * The PHC value and provenance originate from exactly ONE ops->get_systime()
 * call.  There is no raw SYSTIM or TIMINCA field: separate MMIO reads are
 * not guaranteed to represent the same sample.
 *
 * PHC provenance constants (avb_phc_source field):
 *   AVB_PHC_SOURCE_REGISTER_DERIVED (0): get_systime() returned SYSTIME_RC_HW_OK.
 *     The value is derived from hardware MMIO register reads.  This does NOT
 *     imply the underlying hardware clock counter is advancing correctly;
 *     clock quality must be assessed independently.
 *   AVB_PHC_SOURCE_SW_WALLCLOCK (1): get_systime() returned SYSTIME_RC_SW_OK.
 *     The value is derived from KeQuerySystemTime() (wall-clock fallback).
 *     The value is advancing and in the correct ns/TAI domain, but it is NOT
 *     from a hardware SYSTIM register.
 *   AVB_PHC_SOURCE_UNAVAILABLE (2): get_systime() returned an error (rc < 0).
 *     phc_time_ns is 0 and valid is 0.
 *   AVB_PHC_SOURCE_UNKNOWN (3): this field was not populated (e.g. old driver
 *     returning STATUS_NOT_SUPPORTED for this IOCTL).  Callers must treat
 *     UNKNOWN as indicating that hardware provenance cannot be claimed.
 *
 * Versioning protocol:
 *   Client: set struct_version = AVB_XTSTAMP_V2_VERSION (2),
 *           set struct_size    = sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST).
 *   Driver: rejects struct_version != 2 with STATUS_INVALID_PARAMETER.
 *   Driver: rejects actual InputBufferLength or OutputBufferLength <
 *           sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST) with STATUS_BUFFER_TOO_SMALL.
 *   New client / old driver: old driver returns STATUS_NOT_SUPPORTED for
 *           unknown IOCTL code 67 — caller should fall back to V1.
 *
 * IoStatus.Information: set to sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST) on
 * success; 0 on all error status codes.
 *
 * ABI safety: struct_size supplied by the client is used for version negotiation
 * only; it is NEVER used as a memory-access bound.  All reads and writes use
 * sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST) after InputBufferLength/
 * OutputBufferLength have been validated against that exact size.
 *
 * This IOCTL is dispatched via the IRP path only; it is not accelerated via
 * FastIo.  Callers that require the ~0.5µs FastIo latency should use V1.
 *
 * Implements: #48 (REQ-F-IOCTL-PHC-004: PHC↔System Cross-Timestamp Query)
 *============================================================================*/

/* PHC source provenance constants for AVB_CROSS_TIMESTAMP_V2_REQUEST */
#define AVB_PHC_SOURCE_REGISTER_DERIVED  0u   /* SYSTIME_RC_HW_OK: MMIO-register path */
#define AVB_PHC_SOURCE_SW_WALLCLOCK      1u   /* SYSTIME_RC_SW_OK: KeQuerySystemTime fallback */
#define AVB_PHC_SOURCE_UNAVAILABLE       2u   /* get_systime() failed (rc < 0) */
#define AVB_PHC_SOURCE_UNKNOWN           3u   /* not populated — old driver or error */

#define AVB_XTSTAMP_V2_VERSION  2u

typedef struct AVB_CROSS_TIMESTAMP_V2_REQUEST {
    /* ── input fields (IN) ─────────────────────────────────────── */
    avb_u32 struct_version;     /* in:  must be AVB_XTSTAMP_V2_VERSION (2)          */
    avb_u32 struct_size;        /* in:  must be sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST);
                                 *      used for protocol version detection only —
                                 *      never used as a memory-access bound           */
    avb_u32 adapter_index;      /* in:  adapter index (0-based, from ENUM_ADAPTERS)  */
    avb_u32 _reserved_in;       /* in:  reserved; must be 0                          */
    /* ── output fields (OUT) ───────────────────────────────────── */
    avb_u64 phc_time_ns;        /* out: PHC time in nanoseconds from get_systime()   */
    avb_u64 system_qpc;         /* out: KeQueryPerformanceCounter ticks              */
    avb_u64 qpc_frequency;      /* out: QPC ticks per second                        */
    avb_u32 valid;              /* out: 1 = phc_time_ns and system_qpc are populated */
    avb_u32 avb_phc_source;     /* out: AVB_PHC_SOURCE_* constant                   */
    avb_i32 get_systime_rc;     /* out: raw return code from ops->get_systime()      */
    avb_u32 _reserved_out;      /* out: 0                                           */
} AVB_CROSS_TIMESTAMP_V2_REQUEST, *PAVB_CROSS_TIMESTAMP_V2_REQUEST;

/* Compile-time layout verification.
 * In kernel mode (WDK C build) use C_ASSERT, which is a WDK-provided
 * sizeof-based no-op that fires a compile-time error on false conditions.
 * In C++ and user-mode C builds, use static_assert.
 * Only sizeof is checked here — offsetof in array subscripts requires C11
 * _Static_assert and is not portable across all WDK/MSVC combinations. */
#if defined(_KERNEL_MODE)
C_ASSERT(sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST) == 56);
#elif defined(__cplusplus)
static_assert(sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST) == 56, "V2 size changed");
#endif

#define IOCTL_AVB_PHC_CROSSTIMESTAMP_V2  _NDIS_CONTROL_CODE(67, METHOD_BUFFERED)

/*============================================================================
 * IOCTL_AVB_SET_LAUNCH_TIME — IEEE 802.1Qbv per-packet TX launch time scheduling.
 * Implements: #6 (REQ-F-LAUNCH-001: Launch Time Offload)
 * Verifies:   #209 (TEST-LAUNCH-TIME-001)
 *
 * traffic_class     — Target TX queue (0-7 matching 802.1Q priority).
 * enable_launch_time — 1=hold packets until launch_time_ns; 0=transmit immediately.
 * launch_time_ns    — Absolute PHC time (nanoseconds).  0 means immediate (no hold).
 *                     If enable_launch_time=1 and launch_time_ns < current SYSTIM,
 *                     the driver rejects with STATUS_INVALID_PARAMETER (past-time
 *                     guard, same semantics as IOCTL_AVB_SET_TARGET_TIME).
 * previous_launch_time_ns — Out: last value written for this TC (0 if never set).
 *                           Enables UT-LAUNCH-007 register-integrity verification.
 * status            — Out: NDIS_STATUS (0 = success).
 *
 * NOTE: Hardware register programming (TQAVLAUNCHTIME / TQAVCTRL offsets) is
 * validated as a stub until register offsets are confirmed in SSOT headers.
 * Context-level tracking (last_launch_time[8]) is fully operational.
 *============================================================================*/
typedef struct AVB_LAUNCH_TIME_REQUEST {
    avb_u8  traffic_class;           /* in:  TX traffic class (0-7) */
    avb_u8  enable_launch_time;      /* in:  1 = hold until launch_time_ns; 0 = immediate */
    avb_u8  reserved[2];             /* in:  padding — set to 0 */
    avb_u64 launch_time_ns;          /* in:  absolute PHC launch time (ns); 0 = immediate */
    avb_u64 previous_launch_time_ns; /* out: last set value for this TC (0 if never set) */
    avb_u32 status;                  /* out: NDIS_STATUS value */
} AVB_LAUNCH_TIME_REQUEST, *PAVB_LAUNCH_TIME_REQUEST;

#ifdef __cplusplus
}
#endif
