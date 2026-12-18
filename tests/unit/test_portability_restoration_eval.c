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

    printf("\n[TC-MOCK-PORT-008] next adapter only after verified cleanup and a reachable management path\n");
    CHECK_B("VERIFIED + probe ok", port_may_mutate_next(PORT_STATE_VERIFIED, TRUE, TRUE), TRUE);
    CHECK_B("NOT_MUTATED + probe ok", port_may_mutate_next(PORT_STATE_NOT_MUTATED, TRUE, TRUE), TRUE);
    CHECK_B("VERIFIED + probe not run (link state is not a probe)", port_may_mutate_next(PORT_STATE_VERIFIED, FALSE, TRUE), FALSE);
    CHECK_B("VERIFIED + probe failed", port_may_mutate_next(PORT_STATE_VERIFIED, TRUE, FALSE), FALSE);
    CHECK_B("INCONCLUSIVE + probe ok", port_may_mutate_next(PORT_STATE_INCONCLUSIVE, TRUE, TRUE), FALSE);
    CHECK_B("CLEANUP_FAILED + probe ok", port_may_mutate_next(PORT_STATE_CLEANUP_FAILED, TRUE, TRUE), FALSE);

    printf("\n PASS: %d / %d\n FAIL: %d / %d\n", g_run - g_fail, g_run, g_fail, g_run);
    if (g_fail) { printf("[RESULT] FAILURE\n"); return 1; }
    printf("[RESULT] ALL PORTABILITY RESTORATION CASES PASSED\n");
    return 0;
}
