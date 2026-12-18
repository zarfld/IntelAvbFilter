/*
 * test_portability_restoration_eval.c
 * Offline contract cases for the cleanup outcome of avb_test_portability (#499).
 *
 * Defect: avb_test_portability sends SETUP_TAS, SETUP_FP, SETUP_PTM and SET_HW_TIMESTAMPING
 * to every adapter and restores none of them.  HIL run 50022807289 (artifact 17114432635)
 * showed TX stalled with the link up after SETUP_TAS on I226-V (0x125C); see
 * investigations/hil-connectivity-loss-20261218.md on branch docs/566-hil-connectivity-rca.
 *
 * These cases check test logic only.  They are not HIL evidence of restoration.
 *
 * Verifies: #499
 * No driver, no hardware.
 *
 * Build: cl /nologo /W4 /Zi -I include -I external/intel_avb/lib tests\unit\test_portability_restoration_eval.c
 */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include "../portability/portability_restoration_eval.h"

static int g_run = 0, g_fail = 0;

static const char *tag(int o)
{
    switch (o) {
    case PORT_STATE_NOT_MUTATED:    return "NOT_MUTATED";
    case PORT_STATE_VERIFIED:       return "VERIFIED";
    case PORT_STATE_CLEANUP_FAILED: return "CLEANUP_FAILED";
    case PORT_STATE_INCONCLUSIVE:   return "INCONCLUSIVE";
    default:                        return "?";
    }
}

#define CHECK_O(label, got, want) do { int g_ = (int)(got), w_ = (int)(want); g_run++; \
    if (g_ == w_) printf("  [PASS] %s\n", (label)); \
    else { g_fail++; printf("  [FAIL] %s: got=%s want=%s\n", (label), tag(g_), tag(w_)); } } while (0)

#define CHECK_B(label, got, want) do { int g_ = !!(got), w_ = !!(want); g_run++; \
    if (g_ == w_) printf("  [PASS] %s\n", (label)); \
    else { g_fail++; printf("  [FAIL] %s: got=%d want=%d\n", (label), g_, w_); } } while (0)

static PORT_REG_EVIDENCE reg(BOOL issued, BOOL base, BOOL fin, BOOL eq)
{
    PORT_REG_EVIDENCE e;
    e.write_issued = issued; e.baseline_read = base; e.final_read = fin; e.equal = eq;
    return e;
}

/* Every TAS restoration item satisfied (tas_restoration_eval.h). */
static TAS_RESTORATION_EVIDENCE tas_ok(void)
{
    TAS_RESTORATION_EVIDENCE e;
    memset(&e, 0, sizeof(e));
    e.cycle_completed = TRUE; e.adapter_returned = TRUE; e.attach_observed = TRUE;
    e.driver_disarmed = TRUE; e.tsn_mode_clear = TRUE; e.regs_compared = 5;
    e.phc_observed = TRUE; e.phc_continuous = TRUE; e.link_up = TRUE;
    e.tx_probed = TRUE; e.tx_healthy = TRUE;
    return e;
}

/* Gate evidence: management probe ok, nothing else mutated, or SETUP_TAS restored with every item satisfied. */
static PORT_GATE_EVIDENCE gate_base(BOOL tas_issued)
{
    PORT_GATE_EVIDENCE g;
    memset(&g, 0, sizeof(g));
    g.tas_setup_issued = tas_issued;
    if (tas_issued) {
        g.tas = tas_ok();
    }
    g.hwts = PORT_STATE_NOT_MUTATED; g.fp = PORT_STATE_NOT_MUTATED; g.ptm = PORT_STATE_NOT_MUTATED;
    g.mgmt_probe_ran = TRUE; g.mgmt_probe_ok = TRUE;
    return g;
}

static PORT_ADAPTER_CLEANUP all(PORT_STATE_OUTCOME o)
{
    PORT_ADAPTER_CLEANUP c;
    c.tas = o; c.fp = o; c.ptm = o; c.hwts = o;
    return c;
}

int main(void)
{
    PORT_REG_EVIDENCE r;
    TAS_RESTORATION_EVIDENCE t;
    PORT_ADAPTER_CLEANUP c;
    PORT_GATE_EVIDENCE g;

    printf("=== avb_test_portability cleanup outcome (offline, #499) ===\n");

    printf("\n[TC-MOCK-PORT-001] register state: no mutating request => NOT_MUTATED\n");
    r = reg(FALSE, FALSE, FALSE, FALSE);
    CHECK_O("nothing sent, nothing read", port_reg_outcome(&r), PORT_STATE_NOT_MUTATED);

    printf("\n[TC-MOCK-PORT-002] register state: sent, baseline and final read, equal => VERIFIED\n");
    r = reg(TRUE, TRUE, TRUE, TRUE);
    CHECK_O("restored to baseline", port_reg_outcome(&r), PORT_STATE_VERIFIED);

    printf("\n[TC-MOCK-PORT-003] register state: sent, both read, different => CLEANUP_FAILED\n");
    r = reg(TRUE, TRUE, TRUE, FALSE);
    CHECK_O("final differs from baseline", port_reg_outcome(&r), PORT_STATE_CLEANUP_FAILED);

    printf("\n[TC-MOCK-PORT-004] register state: sent, not measurable => INCONCLUSIVE, never VERIFIED\n");
    r = reg(TRUE, FALSE, FALSE, FALSE);
    CHECK_O("no readback path (FP_CONFIG, PTM_CTRL today)", port_reg_outcome(&r), PORT_STATE_INCONCLUSIVE);
    r = reg(TRUE, TRUE, FALSE, TRUE);
    CHECK_O("final read missing, stale equal flag", port_reg_outcome(&r), PORT_STATE_INCONCLUSIVE);
    r = reg(TRUE, FALSE, TRUE, TRUE);
    CHECK_O("baseline read missing, stale equal flag", port_reg_outcome(&r), PORT_STATE_INCONCLUSIVE);

    printf("\n[TC-MOCK-PORT-005] TAS: SETUP_TAS not sent => NOT_MUTATED\n");
    memset(&t, 0, sizeof(t));
    CHECK_O("no SETUP_TAS", port_tas_outcome(FALSE, &t), PORT_STATE_NOT_MUTATED);

    printf("\n[TC-MOCK-PORT-006] TAS: sent => outcome of tas_restoration_outcome()\n");
    t = tas_ok();
    CHECK_O("every item satisfied", port_tas_outcome(TRUE, &t), PORT_STATE_VERIFIED);
    t = tas_ok(); t.tx_healthy = FALSE;
    CHECK_O("TX probe unhealthy after the cycle", port_tas_outcome(TRUE, &t), PORT_STATE_CLEANUP_FAILED);
    t = tas_ok(); t.phc_continuous = FALSE;
    CHECK_O("PHC discontinuous (isolated-arm 10/10)", port_tas_outcome(TRUE, &t), PORT_STATE_CLEANUP_FAILED);
    t = tas_ok(); t.tx_probed = FALSE;
    CHECK_O("link up, TX not probed", port_tas_outcome(TRUE, &t), PORT_STATE_INCONCLUSIVE);
    memset(&t, 0, sizeof(t));
    CHECK_O("sent, nothing restored or observed", port_tas_outcome(TRUE, &t), PORT_STATE_CLEANUP_FAILED);

    printf("\n[TC-MOCK-PORT-007] adapter aggregate: worst item wins\n");
    c = all(PORT_STATE_NOT_MUTATED);
    CHECK_O("nothing mutated", port_adapter_cleanup(&c), PORT_STATE_NOT_MUTATED);
    c = all(PORT_STATE_VERIFIED);
    CHECK_O("all verified", port_adapter_cleanup(&c), PORT_STATE_VERIFIED);
    c = all(PORT_STATE_NOT_MUTATED); c.hwts = PORT_STATE_VERIFIED;
    CHECK_O("one verified, rest not mutated", port_adapter_cleanup(&c), PORT_STATE_VERIFIED);
    c = all(PORT_STATE_VERIFIED); c.ptm = PORT_STATE_INCONCLUSIVE;
    CHECK_O("PTM unmeasured", port_adapter_cleanup(&c), PORT_STATE_INCONCLUSIVE);
    c = all(PORT_STATE_VERIFIED); c.fp = PORT_STATE_INCONCLUSIVE; c.tas = PORT_STATE_CLEANUP_FAILED;
    CHECK_O("failure outranks unmeasured", port_adapter_cleanup(&c), PORT_STATE_CLEANUP_FAILED);
    c = all(PORT_STATE_NOT_MUTATED); c.hwts = PORT_STATE_CLEANUP_FAILED;
    CHECK_O("timestamping not restored", port_adapter_cleanup(&c), PORT_STATE_CLEANUP_FAILED);

    /* Q decision 2026-12-18: the gate depends on registers, TX progress and the management probe only.
     * A PHC reset by the owned NIC cycle stays CLEANUP_FAILED in the cleanup outcome but does not block. */
    printf("\n[TC-MOCK-PORT-008] gate: nothing mutated => management probe decides\n");
    g = gate_base(FALSE);
    CHECK_B("nothing mutated, probe ok", port_may_mutate_next(&g), TRUE);
    g = gate_base(FALSE); g.mgmt_probe_ran = FALSE;
    CHECK_B("probe not run (link state is not a probe)", port_may_mutate_next(&g), FALSE);
    g = gate_base(FALSE); g.mgmt_probe_ok = FALSE;
    CHECK_B("probe failed", port_may_mutate_next(&g), FALSE);

    printf("\n[TC-MOCK-PORT-009] gate after SETUP_TAS: registers, return and TX decide; PHC does not\n");
    g = gate_base(TRUE);
    CHECK_B("restored, TX healthy, probe ok", port_may_mutate_next(&g), TRUE);
    g = gate_base(TRUE); g.tas.phc_continuous = FALSE;
    CHECK_B("PHC reset by the owned cycle (cleanup stays CLEANUP_FAILED)", port_may_mutate_next(&g), TRUE);
    CHECK_O("  ...and its cleanup outcome", port_tas_outcome(TRUE, &g.tas), PORT_STATE_CLEANUP_FAILED);
    g = gate_base(TRUE); g.tas.regs_changed = 1;
    CHECK_B("a TAS register differs from the baseline", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.tas.tsn_mode_clear = FALSE;
    CHECK_B("TSN mode still set", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.tas.regs_unreadable = 1;
    CHECK_B("a TAS register unreadable", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.tas.regs_compared = 0;
    CHECK_B("no TAS register compared", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.tas.cycle_completed = FALSE;
    CHECK_B("NIC cycle not completed", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.tas.adapter_returned = FALSE;
    CHECK_B("adapter did not return", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.tas.tx_probed = FALSE;
    CHECK_B("TX not probed", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.tas.tx_healthy = FALSE;
    CHECK_B("TX stalled", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.mgmt_probe_ok = FALSE;
    CHECK_B("restored, but management probe failed", port_may_mutate_next(&g), FALSE);

    printf("\n[TC-MOCK-PORT-010] gate: register-backed states\n");
    g = gate_base(FALSE); g.hwts = PORT_STATE_VERIFIED;
    CHECK_B("timestamping restored", port_may_mutate_next(&g), TRUE);
    g = gate_base(FALSE); g.hwts = PORT_STATE_CLEANUP_FAILED;
    CHECK_B("timestamping differs from the baseline", port_may_mutate_next(&g), FALSE);
    g = gate_base(TRUE); g.fp = PORT_STATE_INCONCLUSIVE; g.ptm = PORT_STATE_INCONCLUSIVE;
    CHECK_B("FP/PTM unmeasurable, TAS restored, TX healthy", port_may_mutate_next(&g), TRUE);
    g = gate_base(FALSE); g.fp = PORT_STATE_INCONCLUSIVE;
    CHECK_B("FP unmeasurable, no TX probe", port_may_mutate_next(&g), FALSE);
    g = gate_base(FALSE); g.fp = PORT_STATE_INCONCLUSIVE; g.tx_probed = TRUE; g.tx_healthy = TRUE;
    CHECK_B("FP unmeasurable, TX probe healthy", port_may_mutate_next(&g), TRUE);
    g = gate_base(FALSE); g.ptm = PORT_STATE_INCONCLUSIVE; g.tx_probed = TRUE; g.tx_healthy = FALSE;
    CHECK_B("PTM unmeasurable, TX stalled", port_may_mutate_next(&g), FALSE);

    printf("\n PASS: %d / %d\n FAIL: %d / %d\n", g_run - g_fail, g_run, g_fail, g_run);
    if (g_fail) { printf("[RESULT] FAILURE\n"); return 1; }
    printf("[RESULT] ALL PORTABILITY RESTORATION CASES PASSED\n");
    return 0;
}
