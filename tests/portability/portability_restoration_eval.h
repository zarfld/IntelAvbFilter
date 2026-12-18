/*
 * portability_restoration_eval.h - cleanup outcome of the states avb_test_portability changes.
 *
 * Pure logic, no IOCTL, no hardware.  No runtime consumer yet: avb_test_portability.c does not use it.
 * Its contract cases are in tests/unit/test_portability_restoration_eval.c.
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

/* Evidence for the gate before the next adapter is mutated. */
typedef struct {
    BOOL tas_setup_issued;           /* SETUP_TAS was sent to this adapter */
    TAS_RESTORATION_EVIDENCE tas;    /* its restoration evidence (meaningful only when sent) */
    PORT_STATE_OUTCOME hwts, fp, ptm;
    BOOL tx_probed;                  /* TX probe without SETUP_TAS (with SETUP_TAS: tas.tx_probed) */
    BOOL tx_healthy;
    BOOL mgmt_probe_ran;             /* reachability probe over the management path; link state is not a probe */
    BOOL mgmt_probe_ok;
} PORT_GATE_EVIDENCE;

/* Gate before the next adapter is mutated (decision of 2026-12-18): registers, TX progress and the management
 * probe decide.  A PHC reset by the owned NIC cycle is reported by the cleanup outcome, not used here.
 * A demonstrated register difference blocks; so does a register-backed state that cannot be measured unless a
 * TX probe shows the adapter still transmits. */
static __inline BOOL port_may_mutate_next(const PORT_GATE_EVIDENCE *g)
{
    const PORT_STATE_OUTCOME regs[3] = { g->hwts, g->fp, g->ptm };
    BOOL unmeasured = FALSE;
    BOOL tx_ok = g->tx_probed && g->tx_healthy;
    int i;

    if (!g->mgmt_probe_ran || !g->mgmt_probe_ok) {
        return FALSE;
    }
    for (i = 0; i < 3; i++) {
        if (regs[i] == PORT_STATE_INCONCLUSIVE) {
            unmeasured = TRUE;
        } else if (regs[i] != PORT_STATE_NOT_MUTATED && regs[i] != PORT_STATE_VERIFIED) {
            return FALSE;   /* CLEANUP_FAILED and any unknown value */
        }
    }
    if (g->tas_setup_issued) {
        const TAS_RESTORATION_EVIDENCE *t = &g->tas;
        if (!t->cycle_completed || !t->adapter_returned || !t->tsn_mode_clear ||
            t->regs_compared == 0 || t->regs_unreadable != 0 || t->regs_changed != 0) {
            return FALSE;
        }
        tx_ok = t->tx_probed && t->tx_healthy;
        return tx_ok;
    }
    return unmeasured ? tx_ok : TRUE;
}
