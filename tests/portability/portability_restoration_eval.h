/*
 * portability_restoration_eval.h - cleanup outcome of the states avb_test_portability changes.
 *
 * Pure logic, no IOCTL, no hardware.  Shared by avb_test_portability.c and its offline
 * contract cases in tests/unit/test_portability_restoration_eval.c.
 *
 * The cleanup outcome is kept apart from the functional verdict of a testcase
 * (docs/testing/test-verdict-contract.md): a functional PASS never implies a restored adapter.
 *
 * Verifies: #499
 */
#pragma once

#include <windows.h>
#include "../ioctl/tas_restoration_eval.h"

typedef enum {
    PORT_STATE_NOT_MUTATED = 0,   /* no request that changes this state was sent */
    PORT_STATE_VERIFIED,          /* changed, and the final readback equals the baseline */
    PORT_STATE_CLEANUP_FAILED,    /* restoration demonstrably unsuccessful */
    PORT_STATE_INCONCLUSIVE       /* changed, and the state could not be measured */
} PORT_STATE_OUTCOME;

/* One register-backed state (hardware timestamping, FP, PTM). */
typedef struct {
    BOOL write_issued;    /* a mutating request was sent, whatever it returned */
    BOOL baseline_read;   /* the state was read before the first mutating request */
    BOOL final_read;      /* the state was read after the restoration attempt */
    BOOL equal;           /* final readback equals the baseline (meaningful only when both were read) */
} PORT_REG_EVIDENCE;

/* Per-adapter cleanup items for every state the portability test can change. */
typedef struct {
    PORT_STATE_OUTCOME tas;    /* SETUP_TAS (TC-PORT-004) */
    PORT_STATE_OUTCOME fp;     /* SETUP_FP (TC-PORT-005) */
    PORT_STATE_OUTCOME ptm;    /* SETUP_PTM (TC-PORT-007) */
    PORT_STATE_OUTCOME hwts;   /* SET_HW_TIMESTAMPING (TC-PORT-003) */
} PORT_ADAPTER_CLEANUP;

/* One register-backed state.  A demonstrated difference outranks anything unmeasured. */
static __inline PORT_STATE_OUTCOME port_reg_outcome(const PORT_REG_EVIDENCE *e)
{
    if (!e->write_issued) {
        return PORT_STATE_NOT_MUTATED;
    }
    if (!e->baseline_read || !e->final_read) {
        return PORT_STATE_INCONCLUSIVE;   /* the equal flag means nothing without both reads */
    }
    return e->equal ? PORT_STATE_VERIFIED : PORT_STATE_CLEANUP_FAILED;
}

/* TAS restoration follows tas_restoration_outcome() unchanged (same rules as test_tas_isolated_arm). */
static __inline PORT_STATE_OUTCOME port_tas_outcome(BOOL setup_issued, const TAS_RESTORATION_EVIDENCE *e)
{
    if (!setup_issued) {
        return PORT_STATE_NOT_MUTATED;
    }
    switch (tas_restoration_outcome(e)) {
    case TAS_RESTORATION_VERIFIED:       return PORT_STATE_VERIFIED;
    case TAS_RESTORATION_CLEANUP_FAILED: return PORT_STATE_CLEANUP_FAILED;
    default:                             return PORT_STATE_INCONCLUSIVE;
    }
}

/* Severity order: NOT_MUTATED < VERIFIED < INCONCLUSIVE < CLEANUP_FAILED; an unknown value counts as CLEANUP_FAILED. */
static __inline int port_state_rank(PORT_STATE_OUTCOME o)
{
    switch (o) {
    case PORT_STATE_NOT_MUTATED:  return 0;
    case PORT_STATE_VERIFIED:     return 1;
    case PORT_STATE_INCONCLUSIVE: return 2;
    default:                      return 3;
    }
}

/* Adapter cleanup: the worst item.  Kept apart from the functional verdict of the testcases. */
static __inline PORT_STATE_OUTCOME port_adapter_cleanup(const PORT_ADAPTER_CLEANUP *c)
{
    const PORT_STATE_OUTCOME items[4] = { c->tas, c->fp, c->ptm, c->hwts };
    PORT_STATE_OUTCOME worst = PORT_STATE_NOT_MUTATED;
    int i;
    for (i = 0; i < 4; i++) {
        if (port_state_rank(items[i]) > port_state_rank(worst)) {
            worst = port_state_rank(items[i]) == 3 ? PORT_STATE_CLEANUP_FAILED : items[i];
        }
    }
    return worst;
}

/* Gate before mutating the next adapter: this adapter's cleanup verified (or nothing was changed), and a
 * reachability probe over the management path succeeded.  Link state alone is not a probe. */
static __inline BOOL port_may_mutate_next(PORT_STATE_OUTCOME adapter_cleanup, BOOL mgmt_probe_ran, BOOL mgmt_probe_ok)
{
    if (adapter_cleanup != PORT_STATE_VERIFIED && adapter_cleanup != PORT_STATE_NOT_MUTATED) {
        return FALSE;
    }
    return mgmt_probe_ran && mgmt_probe_ok;
}
