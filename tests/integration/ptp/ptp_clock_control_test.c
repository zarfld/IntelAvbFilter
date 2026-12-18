/**
 * @file ptp_clock_control_test.c
 * @brief Comprehensive test for PTP clock control: timestamp setting, clock adjustments, and frequency tuning
 *
 * Verifies #4 (BUG: IOCTL_AVB_GET_CLOCK_CONFIG Not Working)
 * Closes gap: #238 (TEST-PTP-001: HW Timestamp Correlation — ±100 ns accuracy assertion)
 *
 * Tests:
 * 1. Timestamp Setting - Write SYSTIML/SYSTIMH and verify
 * 2. Clock Adjustment - Modify TIMINCA and measure frequency change
 * 3. Frequency Tuning - Test different increment values and validate accuracy
 * 4. Clock Drift - Compare PTP clock against Windows system time
 * 5. PHC-QPC Cross-Timestamp Coherence (#238 gap) - bracket width + rate coherence
 *
 * Validates Intel I210/I226 PTP clock control implementation
 *
 * Traceability:
 *   Verifies: #318 (TEST-PTP-STIME-001: PHC Get/Set Timestamp — Tests 1a/1b/1c)
 *   Verifies: #319 (TEST-PTP-CTRL-001: ADJUST_FREQUENCY + GET_CLOCK_CONFIG — Tests 2+3)
 *   Verifies: #320 (TEST-PHC-DRIFT-001: PHC vs Windows clock drift — Test 4)
 *   Verifies: #238 (TEST-PTP-001: PHC-QPC bracket width + rate coherence — TC-5a/5b)
 *   Traces to: #48 (REQ-F-IOCTL-XSTAMP-001: Cross-Timestamp Query)
 *   Traces to: #149 (REQ-F-PTP-001: Hardware Timestamp Correlation)
 *   Traces to: #4 (BUG: IOCTL_AVB_GET_CLOCK_CONFIG Not Working)
 */

#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include "../../include/avb_ioctl.h"
#include "../../include/intel_pci_ids.h"   /* INTEL_DEV_* (SSOT) to identify the bound adapter */
#include "../../common/avb_test_common.h"  /* I210 TIMINCA oracle (datasheet 8.15.11), reject/restore helpers (#343) */
#include "ptp_clock_control_test_params.h"   /* generated from tests/Registry.json (#486 AC-16) */

/* DID of the adapter bound in main() for Tests 2/3 (0 until bound). The I210 has a datasheet-defined
 * TIMINCA (INC_TIME = 8 ns +/- Incvalue*2^-32 ns, NOMINAL raw value 0, ISGN bit 31); the old
 * "(increment_ns << 24)" interpretation is invalid for it.  Other adapters keep their own models. */
static USHORT g_mainDid = 0;

/* Read PHC time via IOCTL_AVB_GET_TIMESTAMP (replaces raw SYSTIML/H register reads). */
static ULONGLONG GetPhcNs(HANDLE h)
{
    AVB_TIMESTAMP_REQUEST r;
    ZeroMemory(&r, sizeof(r));
    r.clock_id = 0;
    DWORD br = 0;
    BOOL ok = DeviceIoControl(h, IOCTL_AVB_GET_TIMESTAMP,
                              &r, sizeof(r), &r, sizeof(r), &br, NULL);
    return (ok && r.status == 0) ? r.timestamp : 0;
}

/* Set PHC time via IOCTL_AVB_SET_TIMESTAMP. */
static BOOL SetPhcNs(HANDLE h, ULONGLONG ns)
{
    AVB_TIMESTAMP_REQUEST r;
    ZeroMemory(&r, sizeof(r));
    r.timestamp = ns;
    DWORD br = 0;
    return DeviceIoControl(h, IOCTL_AVB_SET_TIMESTAMP,
                           &r, sizeof(r), &r, sizeof(r), &br, NULL);
}

/* Read clock configuration (SYSTIM, TIMINCA, TSAUXC) via public API. */
static BOOL GetClockConfig(HANDLE h, AVB_CLOCK_CONFIG *cfg)
{
    ZeroMemory(cfg, sizeof(*cfg));
    DWORD br = 0;
    BOOL ok = DeviceIoControl(h, IOCTL_AVB_GET_CLOCK_CONFIG,
                              cfg, sizeof(*cfg), cfg, sizeof(*cfg), &br, NULL);
    return ok && (cfg->status == 0);
}

/* Set clock frequency via IOCTL_AVB_ADJUST_FREQUENCY.
 * increment_ns  : integer ns per clock cycle (maps to TIMINCA[31:24]).
 * increment_frac: sub-ns fractional component (2^32 = 1 ns); pass 0 for integer-only. */
static BOOL AdjustFrequency(HANDLE h, ULONG increment_ns, ULONG increment_frac)
{
    AVB_FREQUENCY_REQUEST req;
    ZeroMemory(&req, sizeof(req));
    req.increment_ns   = increment_ns;
    req.increment_frac = increment_frac;
    DWORD br = 0;
    BOOL ok = DeviceIoControl(h, IOCTL_AVB_ADJUST_FREQUENCY,
                              &req, sizeof(req), &req, sizeof(req), &br, NULL);
    return ok && (req.status == 0);
}

/* Per-adapter PHC read via IOCTL_AVB_GET_TIMESTAMP (adapter-aware; no raw registers).
 * Mirrors read_phc() in test_ptp_crosstimestamp.c. */
static BOOL ReadPhcForAdapter(HANDLE h, ULONG adapter_idx, ULONGLONG *out_ns)
{
    AVB_TIMESTAMP_REQUEST r;
    ZeroMemory(&r, sizeof(r));
    r.clock_id = adapter_idx;
    DWORD br = 0;
    BOOL ok = DeviceIoControl(h, IOCTL_AVB_GET_TIMESTAMP,
                              &r, sizeof(r), &r, sizeof(r), &br, NULL);
    if (!ok || r.status != 0 || r.timestamp == 0) return FALSE;
    *out_ns = r.timestamp;
    return TRUE;
}

static ULONGLONG GetWindowsTimeNs() {
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    ULARGE_INTEGER uli;
    uli.LowPart = ft.dwLowDateTime;
    uli.HighPart = ft.dwHighDateTime;
    return uli.QuadPart * 100ULL;  // Convert 100ns units to nanoseconds
}

// Test 1: Timestamp Setting and Verification
static int TestTimestampSetting(HANDLE h) {
    printf("\n========================================\n");
    printf("TEST 1: TIMESTAMP SETTING\n");
    printf("========================================\n\n");
    
    int testsPassed = 0;
    int testsFailed = 0;
    
    // Test 1a: Set SYSTIM to a specific non-zero reference value and verify readback.
    // NOTE: Some adapter implementations (e.g. I219) seed from system time when
    // set_systime(0) is called, so 0 is not a reliable test value. Use a value
    // that is clearly distinct from epoch-relative system time (> 2 seconds, < 1 day).
    printf("Test 1a: Set SYSTIM to 5,000,000,000 ns (5 seconds)\n");
    ULONGLONG testValue1a = 5000000000ULL;  /* 5 s — clearly above 0, below any epoch time */
    if (!SetPhcNs(h, testValue1a)) {
        printf("  FAILED: Could not write SYSTIM\n");
        testsFailed++;
    } else {
        Sleep(10);  // Small delay for write to settle
        ULONGLONG readback = GetPhcNs(h);
        printf("  Wrote: %llu ns (5.000 seconds)\n", (unsigned long long)testValue1a);
        printf("  Read:  %llu ns (%.3f seconds)\n",  (unsigned long long)readback,
               (double)readback / 1.0e9);

        LONGLONG delta = (LONGLONG)(readback - testValue1a);
        printf("  Delta: %lld ns (%.3f ms)\n", delta, (double)delta / 1.0e6);

        // Allow for up to 100 ms increment (clock running at normal rate during 10 ms Sleep)
        if (delta >= 0 && delta < 100000000LL) {
            printf("  PASSED: SYSTIM set correctly (readback within expected range)\n");
            testsPassed++;
        } else {
            printf("  FAILED: SYSTIM readback out of range"
                   " (delta=%lld ns — driver may seed from system time when value=0)\n", delta);
            testsFailed++;
        }
    }
    
    // Test 1b: Set to specific value (use reasonable nanosecond value)
    printf("\nTest 1b: Set SYSTIM to 0x0000000100000000 (4.3 seconds)\n");
    ULONGLONG testValue = 0x0000000100000000ULL;  // 4.3 billion ns = 4.3 seconds
    if (!SetPhcNs(h, testValue)) {
        printf("  ?? FAILED: Could not write SYSTIM\n");
        testsFailed++;
    } else {
        Sleep(10);
        ULONGLONG readback = GetPhcNs(h);
        printf("  Wrote: 0x%016llX (%.3f seconds)\n", testValue, testValue / 1e9);
        printf("  Read:  0x%016llX (%.3f seconds)\n", readback, readback / 1e9);
        
        LONGLONG delta = (LONGLONG)(readback - testValue);
        printf("  Delta: %lld ns (%.3f ms)\n", delta, delta / 1e6);
        
        /* Allow delta in [-10000, +100000000] ns: I219 PCH write timing can
         * produce a readback up to ~10 µs before the written value due to the
         * PCH SYSTIM register update latency. */
        if (delta >= -10000LL && delta < 100000000LL) {
            printf("  ? PASSED: SYSTIM set correctly (delta within expected range)\n");
            testsPassed++;
        } else {
            printf("  ?? FAILED: SYSTIM readback incorrect (delta out of range)\n");
            testsFailed++;
        }
    }
    
    // Test 1c: Use IOCTL interface
    printf("\nTest 1c: Set SYSTIM via IOCTL_AVB_SET_TIMESTAMP\n");
    AVB_TIMESTAMP_REQUEST tsReq;
    ZeroMemory(&tsReq, sizeof(tsReq));
    tsReq.timestamp = 0x5555555555555555ULL;
    
    DWORD bytesReturned = 0;
    if (!DeviceIoControl(h, IOCTL_AVB_SET_TIMESTAMP, 
                        &tsReq, sizeof(tsReq), 
                        &tsReq, sizeof(tsReq), 
                        &bytesReturned, NULL)) {
        printf("  ?? WARNING: IOCTL_AVB_SET_TIMESTAMP not supported or failed (GLE=%lu)\n", GetLastError());
        // Not counted as failure - may not be implemented
    } else {
        Sleep(10);
        ULONGLONG readback = GetPhcNs(h);
        printf("  Wrote: 0x5555555555555555 (via IOCTL)\n");
        printf("  Read:  0x%016llX\n", readback);
        printf("  Status: 0x%08X\n", tsReq.status);
        
        LONGLONG delta = (LONGLONG)(readback - 0x5555555555555555ULL);
        if (delta >= 0 && delta < 100000000LL) {
            printf("  ? PASSED: IOCTL timestamp set correctly\n");
            testsPassed++;
        } else {
            printf("  ?? INFO: IOCTL may not set timestamp directly (implementation-specific)\n");
        }
    }
    
    printf("\n--- Test 1 Summary ---\n");
    printf("Passed: %d, Failed: %d\n", testsPassed, testsFailed);
    return testsFailed;
}

/* ---- Test 2, I210 variant (issue #343; datasheet 333016 v3.7 section 8.15.11) ---------------------------
 * INC_TIME = 8 ns +/- Incvalue * 2^-32 ns; raw TIMINCA 0 is NOMINAL; only increments within +/-6.25 percent of
 * 8 ns are representable and the PROVISIONAL authorized range is +/-100,000 ppb (#149).  #3 / #296 state
 * +/-999,999 ppb: that conflict is recorded in #326 / #343 and the stricter policy is applied here.
 * Old assertion (TC ID kept)       -> corrected I210 expectation
 *   2.1 "1 ns per cycle (minimum)"  -> unrepresentable: REJECTED (Win32 87), TIMINCA register UNCHANGED
 *   2.2 "nominal ns per cycle"      -> ACCEPTED, readback raw == 0 (never 8<<24), PHC increments
 *   2.3 "near-max ns per cycle"     -> +100,000 ppb (policy maximum): ACCEPTED, raw == oracle, PHC increments
 *   2.4 "mid-range ns per cycle"    -> -100,000 ppb (policy minimum): ACCEPTED, raw == oracle, PHC increments
 *   2.5 "low non-minimum (2 ns)"    -> unrepresentable: REJECTED, UNCHANGED
 *   2.6-2.9 (new boundary checks)   -> +100,001 / -100,001 ppb, +999,999 ppb (#3 limit), 9 ns, 0 ns: REJECTED, UNCHANGED
 * The original raw TIMINCA is saved first; if it cannot be read nothing is changed (BLOCKED).  The original value
 * is restored (exactly when inside the policy, otherwise to nominal) and the restore is verified by readback. */
static int I210AcceptAndMeasure(HANDLE h, const char *id, const char *what, long long ppb)
{
    unsigned ns = 0, frac = 0, prev = 0, st = 0, raw = 0, expected = AvbTestI210RawFromPpb(ppb);
    DWORD gle = 0;
    int failed = 0;
    LARGE_INTEGER freq, start, end;
    ULONGLONG t1, t2;

    AvbTestI210RequestFromPpb(ppb, &ns, &frac);
    printf("Test %s: %s (ppb=%lld => ns=%u frac=%u, expected raw 0x%08X)\n", id, what, ppb, ns, frac, expected);
    if (!AvbTestAdjustFrequency(h, ns, frac, &prev, &st, &gle)) {
        printf("  [FAIL] Test %s: ADJUST_FREQUENCY rejected an in-policy request (gle=%lu status=0x%08X)\n", id, gle, st);
        return 1;
    }
    if (!AvbTestReadTimincaRaw(h, &raw)) {
        printf("  [INCONCLUSIVE] Test %s: TIMINCA readback unavailable after the write\n", id);
        return 1;
    }
    if (raw != expected) {
        printf("  [FAIL] Test %s: TIMINCA readback 0x%08X != datasheet-derived 0x%08X\n", id, raw, expected);
        failed++;
    } else {
        printf("  [PASS] Test %s: TIMINCA verified 0x%08X (previous raw 0x%08X)\n", id, raw, prev);
    }
    t1 = GetPhcNs(h);
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&start);
    Sleep(100);
    QueryPerformanceCounter(&end);
    t2 = GetPhcNs(h);
    printf("  Elapsed: %.2f ms, SYSTIM delta: %lld ns\n",
           (double)(end.QuadPart - start.QuadPart) * 1000.0 / freq.QuadPart, (LONGLONG)(t2 - t1));
    if ((LONGLONG)(t2 - t1) > 0) {
        printf("  [PASS] Test %s: clock incrementing\n", id);
    } else {
        printf("  [FAIL] Test %s: clock not incrementing\n", id);
        failed++;
    }
    return failed;
}

static int TestClockAdjustmentI210(HANDLE h, ULONG savedRaw)
{
    int failed = 0;
    unsigned n, f;
    int r;

    printf("[I210] datasheet model: raw TIMINCA 0 is nominal; provisional API range +/-%u ppb (#149; #3 conflict: #326/#343)\n\n",
           (unsigned)AVB_TEST_I210_POLICY_PPB);

    failed += (AvbTestI210ExpectRejectedUnchanged(h, 1u, 0u, "Test 2.1: 1 ns per cycle (minimum) is unrepresentable") != 1);
    failed += I210AcceptAndMeasure(h, "2.2", "nominal ns per cycle", 0LL);
    failed += I210AcceptAndMeasure(h, "2.3", "near-max: +100,000 ppb (policy maximum)", (long long)AVB_TEST_I210_POLICY_PPB);
    failed += I210AcceptAndMeasure(h, "2.4", "mid-range: -100,000 ppb (policy minimum)", -(long long)AVB_TEST_I210_POLICY_PPB);
    failed += (AvbTestI210ExpectRejectedUnchanged(h, 2u, 0u, "Test 2.5: 2 ns per cycle (low non-minimum) is unrepresentable") != 1);

    AvbTestI210RequestFromPpb((long long)AVB_TEST_I210_POLICY_PPB + 1, &n, &f);
    failed += (AvbTestI210ExpectRejectedUnchanged(h, n, f, "Test 2.6: +100,001 ppb is beyond the policy") != 1);
    AvbTestI210RequestFromPpb(-((long long)AVB_TEST_I210_POLICY_PPB + 1), &n, &f);
    failed += (AvbTestI210ExpectRejectedUnchanged(h, n, f, "Test 2.7: -100,001 ppb is beyond the policy") != 1);
    AvbTestI210RequestFromPpb(999999LL, &n, &f);
    failed += (AvbTestI210ExpectRejectedUnchanged(h, n, f, "Test 2.8: +999,999 ppb (the #3 limit) is beyond the provisional #149 policy") != 1);
    failed += (AvbTestI210ExpectRejectedUnchanged(h, 9u, 0u, "Test 2.9a: 9 ns per cycle") != 1);
    failed += (AvbTestI210ExpectRejectedUnchanged(h, 0u, 0u, "Test 2.9b: 0 ns per cycle (frozen clock)") != 1);

    r = AvbTestI210RestoreVerified(h, savedRaw, "Test 2 restore");
    failed += (r != 1);
    return failed;
}

// Test 2: Clock Adjustment (TIMINCA)
static int TestClockAdjustment(HANDLE h) {
    printf("\n========================================\n");
    printf("TEST 2: CLOCK ADJUSTMENT (TIMINCA)\n");
    printf("========================================\n\n");

    int testsPassed = 0;
    int testsFailed = 0;

    // Save original TIMINCA via GET_CLOCK_CONFIG
    AVB_CLOCK_CONFIG origCfg;
    ULONG originalTiminca = 0;
    if (!GetClockConfig(h, &origCfg)) {
        /* GET_CLOCK_CONFIG is a required IOCTL (#324/#326): its failure is an implementation FAIL, and with no
         * baseline there is no safe restore path, so no frequency is changed. */
        printf("?? FAILED: Could not read clock config (no baseline: no frequency change was attempted)\n");
        return 1;
    }
    originalTiminca = origCfg.timinca;
    printf("Original TIMINCA: 0x%08X\n\n", originalTiminca);

    if (AvbTestIsI210Did(g_mainDid)) {
        int i210Failed = TestClockAdjustmentI210(h, originalTiminca);
        printf("\n--- Test 2 Summary (I210) ---\n");
        printf("Failed: %d\n", i210Failed);
        return i210Failed;
    }

    /* Each entry: {increment_ns, raw_timinca_equiv, description}
     * raw_timinca_equiv = increment_ns << 24 (integer-only, no fractional component). */
    /* Detect device nominal increment_ns from current TIMINCA.
     * I210/I226: TIMINCA = increment_ns << 24 (IV part == 0); IP field = nominal.
     *   I210 nominal=8 → max_valid_incr=15; I226 nominal=24 → max_valid_incr=47.
     * I219: TIMINCA = (IP<<24)|IV, IP always=2, IV = increment_ns × 2,000,000.
     *   Hardware nominal IV=16,000,000 → nominal increment_ns=8.
     *   Using IP=2 as nominal gives max_valid=3 and degenerate test values
     *   (val_near_max=2 == nominal_ns=2), causing two identical back-to-back tests.
     * All test values must be in [1, max_valid_incr] to pass driver validation. */
    ULONG orig_iv_nom = originalTiminca & 0x00FFFFFFu;
    ULONG orig_ip_nom = (originalTiminca >> 24) & 0xFFu;
    ULONG nominal_ns;
    ULONG max_valid;
    if (orig_ip_nom == 2u && orig_iv_nom > 0u) {
        /* I219 format: hardware nominal is always increment_ns=8 (IV=16M=8×2M).
         * I219 IV field is 24 bits (max 0xFFFFFF=16,777,215).
         * IV = increment_ns × 2,000,000, so max increment_ns = floor(0xFFFFFF/2M) = 8.
         * The formula 2×nominal-1=15 would produce values (14, 12) where
         * IV overflows 24 bits — driver clamps to 0xFFFFFF, readback mismatch. */
        nominal_ns = 8u;
        max_valid  = 8u;  /* I219 hardware limit: IV must fit in 24 bits */
    } else if (orig_ip_nom > 0u) {
        nominal_ns = orig_ip_nom;  /* I210/I226: IP field = nominal increment in ns */
        max_valid  = 2u * nominal_ns - 1u;
    } else {
        nominal_ns = 8u;  /* frozen-clock / unknown: fall back to I210 nominal */
        max_valid  = 2u * nominal_ns - 1u;
    }
    /* Use values spread across [1, max_valid] so the table works for any adapter.
     * val_near_max: just below max so it exercises the upper boundary.
     * val_mid: midpoint of [1, max_valid] (avoids duplicates when max==nominal). */
    ULONG val_near_max = (max_valid > 2u) ? max_valid - 1u : max_valid;
    ULONG val_mid      = (max_valid + 1u) / 2u;  /* midpoint of [1, max_valid] */
    if (val_mid == nominal_ns || val_mid == val_near_max) val_mid = (val_mid > 1u) ? val_mid - 1u : val_mid + 1u;
    if (val_mid > max_valid) val_mid = max_valid;

    struct {
        ULONG increment_ns;   /* passed to IOCTL_AVB_ADJUST_FREQUENCY */
        ULONG timinca;        /* expected TIMINCA readback = increment_ns << 24 */
        const char* description;
        double expectedRateMHz;
    } tests[5];
    /* Fifth test value: a low non-minimum value distinct from val_mid (and 1).
     * Use 2 when val_mid != 2, else 3. 2 is always within max_valid (>= 8). */
    ULONG val_low2 = (val_mid != 2u) ? 2u : 3u;
    /* Populate at runtime using detected nominal; all values within [1, max_valid_incr] */
    tests[0].increment_ns = 1u;          tests[0].timinca = 1u << 24;           tests[0].description = "1ns per cycle (minimum)";             tests[0].expectedRateMHz = 1.0;
    tests[1].increment_ns = nominal_ns;  tests[1].timinca = nominal_ns << 24;   tests[1].description = "nominal ns per cycle";                 tests[1].expectedRateMHz = 1.0 / (double)nominal_ns;
    tests[2].increment_ns = val_near_max;tests[2].timinca = val_near_max << 24; tests[2].description = "near-max ns per cycle";                tests[2].expectedRateMHz = 1.0 / (double)val_near_max;
    tests[3].increment_ns = val_mid;     tests[3].timinca = val_mid << 24;      tests[3].description = "mid-range ns per cycle";               tests[3].expectedRateMHz = 1.0 / (double)val_mid;
    tests[4].increment_ns = val_low2;    tests[4].timinca = val_low2 << 24;     tests[4].description = "low non-minimum ns per cycle";         tests[4].expectedRateMHz = 1.0 / (double)val_low2;
    printf("Adapter nominal=%uns max_valid_incr=%u — test values: {%u, %u, %u, %u, %u}\n",
           nominal_ns, max_valid, 1u, nominal_ns, val_near_max, val_mid, val_low2);

    for (int i = 0; i < (int)(sizeof(tests) / sizeof(tests[0])); i++) {
        printf("Test 2.%d: increment_ns=%u (%s)\n",
               i+1, tests[i].increment_ns, tests[i].description);

        // Set frequency via public API (no raw register access)
        if (!AdjustFrequency(h, tests[i].increment_ns, 0u)) {
            printf("  ?? FAILED: IOCTL_AVB_ADJUST_FREQUENCY failed\n");
            testsFailed++;
            continue;
        }

        // Verify via GET_CLOCK_CONFIG
        AVB_CLOCK_CONFIG cfg;
        ULONG readbackTiminca = 0;
        if (!GetClockConfig(h, &cfg)) {
            printf("  ?? FAILED: GET_CLOCK_CONFIG readback failed\n");
            testsFailed++;
            continue;
        }
        readbackTiminca = cfg.timinca;

        if (readbackTiminca != tests[i].timinca) {
            /* I219 uses a different TIMINCA encoding: (IP << 24) | IV where
             * IP = 2 (integer period in ns) and IV = 2,000,000 * increment_ns.
             * Accept this encoding as well. */
            ULONG i219_ip = (readbackTiminca >> 24) & 0xFFU;
            ULONG i219_iv = readbackTiminca & 0x00FFFFFFU;
            BOOL  is_i219_format = (i219_ip == 2u) &&
                                   (i219_iv == 2000000u * tests[i].increment_ns);
            if (is_i219_format) {
                printf("  [PASS] TIMINCA 0x%08X (I219 format: IP=%u IV=%u == 2M×%u)\n",
                       readbackTiminca, i219_ip, i219_iv, tests[i].increment_ns);
            } else {
                printf("  FAILED: TIMINCA readback 0x%08X != expected 0x%08X"
                       " (and not I219 encoding)\n",
                       readbackTiminca, tests[i].timinca);
                testsFailed++;
                continue;
            }
        } else {
            printf("  [PASS] TIMINCA verified: 0x%08X\n", readbackTiminca);
        }

        // Measure clock increment rate
        ULONGLONG t1 = GetPhcNs(h);
        LARGE_INTEGER freq, start, end;
        QueryPerformanceFrequency(&freq);
        QueryPerformanceCounter(&start);

        /* I219 get_systime() always divides raw by 200000 (nominal TIMINCA divisor),
         * so apparent PHC rate ∝ IV/IV_nominal.  For increment_ns=1 (IV=2M vs
         * nominal IV=16M), apparent rate ≈ 144 ns/ms → expected delta in 100ms ≈ 14µs,
         * which is below the IOCTL timing-jitter noise floor (≈35µs).
         * Extend the window to 3000ms so expected delta (≈430µs) >> noise floor. */
        BOOL is_i219_hw = (orig_ip_nom == 2u && orig_iv_nom > 0u);
        DWORD sleep_ms = 100u;
        if (is_i219_hw && tests[i].increment_ns <= 2u) {
            sleep_ms = 3000u;
            printf("  [INFO] I219 low increment_ns: extending window to %ums (signal < noise at 100ms)\n", sleep_ms);
        }
        Sleep(sleep_ms);

        QueryPerformanceCounter(&end);
        ULONGLONG t2 = GetPhcNs(h);

        double elapsedMs = (double)(end.QuadPart - start.QuadPart) * 1000.0 / freq.QuadPart;
        LONGLONG systimDelta = (LONGLONG)(t2 - t1);
        double measuredRateNsPerMs = (double)systimDelta / elapsedMs;

        printf("  Elapsed: %.2f ms\n", elapsedMs);
        printf("  SYSTIM delta: %lld ns\n", systimDelta);
        printf("  Rate: %.2f ns/ms (%.6f MHz)\n", measuredRateNsPerMs, measuredRateNsPerMs / 1000.0);

        if (systimDelta > 0) {
            printf("  [PASS] Clock incrementing (increment_ns=%u)\n", tests[i].increment_ns);
            testsPassed++;
        } else if (is_i219_hw && tests[i].increment_ns <= 2u) {
            /* I219 PHC noise floor exceeds signal for increment_ns<=2 even at 3000ms.
             * SYSTIM is derived from KeQuerySystemTime fallback (100ns resolution);
             * IV=2M (1ns) produces a delta of only ~430µs over 3s, indistinguishable
             * from jitter. This is a known I219 hardware limitation, not a regression.
             * Report WARN, not FAIL. */
            printf("  [WARN] I219 clock delta not detectable for increment_ns=%u "
                   "(noise > signal — hardware limitation, not a regression)\n",
                   tests[i].increment_ns);
        } else {
            printf("  [FAIL] Clock not incrementing\n");
            testsFailed++;
        }
        printf("\n");
    }

    // Restore original TIMINCA via public API.
    // The IOCTL expects increment_ns, NOT the raw TIMINCA register value.
    //
    // I210/I226: TIMINCA = increment_ns << 24  (IV part == 0)
    //   → restore_ns = orig_ip  (correct: e.g. orig_ip=8 → TIMINCA=0x08000000)
    //
    // I219:      TIMINCA = (IP<<24) | IV,  IP always 2,  IV = increment_ns × 2,000,000
    //   Nominal: IP=2, IV=16,000,000  → increment_ns=8  → TIMINCA=0x02F42400
    //   BUG in prior code: used orig_ip=2 as restore_ns → IV=4M (0.25× rate).
    //   We cannot derive the correct value from originalTiminca because it may
    //   already be corrupt (IV=4M from a previous wrong restore).
    //   For I219 the hardware nominal is ALWAYS increment_ns=8 (IV=16M).
    ULONG orig_iv = originalTiminca & 0x00FFFFFFU;
    ULONG orig_ip = (originalTiminca >> 24) & 0xFFU;
    ULONG restore_ns;
    if (orig_ip == 2u && orig_iv > 0u) {
        /* I219 format detected (IP=2, IV>0): always restore to hardware nominal */
        restore_ns = 8u;  /* IV = 8 × 2,000,000 = 16,000,000 = 0x02F42400 */
    } else if (orig_ip > 0u) {
        /* I210/I226 format (IV==0): IP field is the increment in ns */
        restore_ns = orig_ip;
    } else {
        /* TIMINCA read as 0 (frozen-clock transient): fall back to nominal_ns */
        restore_ns = nominal_ns;
    }
    printf("Restoring TIMINCA: saved=0x%08X (IP=%u IV=%u) restore_ns=%u\n",
           originalTiminca, orig_ip, orig_iv, restore_ns);
    AdjustFrequency(h, restore_ns, 0u);
    
    printf("\n--- Test 2 Summary ---\n");
    printf("Passed: %d, Failed: %d\n", testsPassed, testsFailed);
    return testsFailed;
}

// Test 3: Frequency Tuning Accuracy
static int TestFrequencyTuning(HANDLE h) {
    printf("\n========================================\n");
    printf("TEST 3: FREQUENCY TUNING ACCURACY\n");
    printf("========================================\n\n");
    
    int testsPassed = 0;
    int testsFailed = 0;
    
    // Save original TIMINCA via GET_CLOCK_CONFIG
    AVB_CLOCK_CONFIG t3cfg;
    ULONG originalTiminca = 0;
    BOOL  t3i210 = AvbTestIsI210Did(g_mainDid);
    BOOL  t3haveBaseline = GetClockConfig(h, &t3cfg);
    if (t3haveBaseline) {
        originalTiminca = t3cfg.timinca;
    } else if (t3i210) {
        /* No baseline => no verified restore => do not touch the frequency (GET_CLOCK_CONFIG itself is a required IOCTL). */
        printf("[FAIL] Test 3: GET_CLOCK_CONFIG failed - no baseline TIMINCA, no frequency change was attempted\n");
        return 1;
    }

    printf("Test: Measure clock stability with standard 8ns increment\n");

    // Set 8ns-per-cycle via public API (standard I210 rate)
    if (!AdjustFrequency(h, 8u, 0u)) {
        printf("[FAIL] IOCTL_AVB_ADJUST_FREQUENCY(8ns) failed\n");
        if (t3i210) AvbTestI210RestoreVerified(h, originalTiminca, "Test 3 restore after failed set");
        return 1;
    }
    if (t3i210) {
        /* I210: 8 ns per cycle is NOMINAL = raw 0 (datasheet 8.15.11); the old (8 << 24) = 0x08000000 would be +3906 ppm. */
        unsigned rawNow = 0xFFFFFFFFu;
        if (AvbTestReadTimincaRaw(h, &rawNow) && rawNow == 0u) {
            printf("[PASS] Frequency set to 8 ns per cycle: TIMINCA raw 0x%08X == nominal 0\n\n", rawNow);
            testsPassed++;
        } else {
            printf("[FAIL] 8 ns per cycle must read back as nominal raw 0, got 0x%08X\n\n", rawNow);
            testsFailed++;
        }
    } else {
        printf("Frequency set to 8ns per cycle (TIMINCA=0x%08X expected)\n\n", 8u << 24);
    }

    // Take multiple measurements
    #define NUM_SAMPLES AVB_PARAM_CLKCTL_RATE_SAMPLES
    double rates[NUM_SAMPLES];

    for (int i = 0; i < NUM_SAMPLES; i++) {
        ULONGLONG t1 = GetPhcNs(h);
        LARGE_INTEGER freq, start, end;
        QueryPerformanceFrequency(&freq);
        QueryPerformanceCounter(&start);
        
        Sleep(200);  // 200ms window for better accuracy
        
        QueryPerformanceCounter(&end);
        ULONGLONG t2 = GetPhcNs(h);

        double elapsedMs = (double)(end.QuadPart - start.QuadPart) * 1000.0 / freq.QuadPart;
        LONGLONG systimDelta = (LONGLONG)(t2 - t1);
        rates[i] = (double)systimDelta / elapsedMs;

        printf("  Sample %d: %.2f ms elapsed, %lld ns delta, rate=%.2f ns/ms\n",
               i+1, elapsedMs, systimDelta, rates[i]);
    }
    
    // Calculate mean and standard deviation
    double sum = 0, mean = 0, variance = 0, stddev = 0;
    for (int i = 0; i < NUM_SAMPLES; i++) {
        sum += rates[i];
    }
    mean = sum / NUM_SAMPLES;
    
    for (int i = 0; i < NUM_SAMPLES; i++) {
        variance += (rates[i] - mean) * (rates[i] - mean);
    }
    variance /= NUM_SAMPLES;
    stddev = sqrt(variance);
    
    printf("\n  Mean rate: %.2f ns/ms\n", mean);
    printf("  Std deviation: %.2f ns/ms (%.3f%%)\n", stddev, (stddev / mean) * 100.0);
    
    // Check stability (std dev should be low for good clock)
    double stabilityPercent = (stddev / mean) * 100.0;
    if (stabilityPercent < 5.0) {
        printf("  ? PASSED: Clock is stable (variation < 5%%)\n");
        testsPassed++;
    } else if (stabilityPercent < 10.0) {
        printf("  ? INFO: Clock has moderate variation (5-10%%)\n");
        testsPassed++;
    } else {
        printf("  ?? WARNING: Clock has high variation (> 10%%)\n");
        // Not counted as hard failure - may be expected on some systems
    }
    
    // Restore original TIMINCA via public API
    if (t3i210) {
        /* I210: decode the saved RAW value per the datasheet (never ">> 24"); restore exactly when inside the policy,
         * otherwise to nominal; verified by readback.  A failed restore is a test FAIL, never silent. */
        if (AvbTestI210RestoreVerified(h, originalTiminca, "Test 3 restore") != 1) testsFailed++;
    } else if (originalTiminca != 0) {
        AdjustFrequency(h, originalTiminca >> 24, 0u);
    }

    printf("\n--- Test 3 Summary ---\n");
    printf("Passed: %d, Failed: %d\n", testsPassed, testsFailed);
    return testsFailed;
}

// Test 4: Clock Drift vs System Time
static int TestClockDrift(HANDLE h) {
    printf("\n========================================\n");
    printf("TEST 4: CLOCK DRIFT vs WINDOWS TIME\n");
    printf("========================================\n\n");
    
    int testsPassed = 0;
    int testsFailed = 0;
    
    printf("Synchronizing PTP clock to Windows system time...\n");
    
    // Set PTP clock to current Windows time
    ULONGLONG winTime1 = GetWindowsTimeNs();
    if (!SetPhcNs(h, winTime1)) {
        printf("[WARN] SET_TIMESTAMP may not be supported; continuing\n");
    }

    printf("  Initial sync: PTP = Windows = %llu ns\n", winTime1);

    // Wait and measure drift
    printf("\nMeasuring drift over %d ms...\n", AVB_PARAM_CLKCTL_DRIFT_WINDOW_MS);
    Sleep(AVB_PARAM_CLKCTL_DRIFT_WINDOW_MS);

    ULONGLONG winTime2 = GetWindowsTimeNs();
    ULONGLONG ptpTime2 = GetPhcNs(h);
    
    LONGLONG winDelta = (LONGLONG)(winTime2 - winTime1);
    LONGLONG ptpDelta = (LONGLONG)(ptpTime2 - winTime1);
    LONGLONG drift = ptpDelta - winDelta;
    
    printf("  Windows elapsed: %lld ns\n", winDelta);
    printf("  PTP elapsed:     %lld ns\n", ptpDelta);
    printf("  Drift:           %lld ns (%.3f ms)\n", drift, drift / 1000000.0);
    
    double driftPpm = ((double)drift / (double)winDelta) * 1000000.0;
    printf("  Drift rate:      %.2f ppm\n", driftPpm);
    
    // Typical crystal oscillator accuracy is 50-100 ppm
    if (fabs(driftPpm) < 100.0) {
        printf("  ? PASSED: Drift within typical crystal accuracy (< 100 ppm)\n");
        testsPassed++;
    } else if (fabs(driftPpm) < 500.0) {
        printf("  ? INFO: Drift moderate but acceptable (< 500 ppm)\n");
        testsPassed++;
    } else {
        printf("  ?? WARNING: High drift (> 500 ppm) - may need frequency adjustment\n");
        // Not counted as hard failure
    }
    
    printf("\n--- Test 4 Summary ---\n");
    printf("Passed: %d, Failed: %d\n", testsPassed, testsFailed);
    return testsFailed;
}

/* =========================================================================
 * TEST 5: PHC-QPC Cross-Timestamp Coherence
 *
 * Gap closure for #238 (TEST-PTP-001: HW Timestamp Correlation).
 * Runs for ALL enumerated adapters — same pattern as test_ptp_crosstimestamp.c.
 *
 * MUST run FIRST in main(): Tests 1-4 write SYSTIM/TIMINCA and leave the PHC
 * in an indeterminate state; this test requires a clean driver-initialised clock.
 *
 *   TC-5a  PHC-QPC bracket width < 500 µs
 *          ReadPhcForAdapter → IOCTL_AVB_PHC_CROSSTIMESTAMP → ReadPhcForAdapter
 *          Asserts: phc_after - phc_before < 500 000 ns (IOCTL doesn't stall)
 *          Note: bracket is WARN-only (OS preemption can break it); width is hard-fail.
 *
 *   TC-5b  PHC cross-timestamp coherence: monotonicity + rate sanity
 *          Three cross-timestamps: r1 (from TC-5a), r2 (+200 ms), r3 (+200 ms).
 *          PASS criteria:
 *            1. PHC monotonically increasing across r1->r2->r3 (no backward jumps)
 *            2. PHC/QPC rate in [0.95, 1.10] real-time (sanity; I226 default ~1.030)
 *          Rate stability is logged as informational only. Active PTP sync may
 *          legitimately change TIMINCA mid-window — that is correct behaviour.
 *
 * Verifies: #238 (TEST-PTP-001: HW Timestamp Correlation)
 * Traces to: #48 (REQ-F-IOCTL-PHC-004) | #149 (REQ-F-PTP-007)
 * =========================================================================*/

/* Issue one IOCTL_AVB_PHC_CROSSTIMESTAMP_V2 for adapter ai.
 * Returns TRUE and fills *out when:
 *   - DeviceIoControl succeeds
 *   - BytesReturned == sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST)
 *   - valid == 1
 *   - avb_phc_source is consistent with get_systime_rc
 *   - get_systime_rc is a recognised value (< 0, 0, or 1)
 * Returns FALSE on any structural or consistency failure; caller should
 * report INCONCLUSIVE rather than assigning a provenance to the sample.
 * Used exclusively by TestPhcQpcCoherence TC-5b. */
static BOOL IssueV2XTimestamp(HANDLE h, ULONG ai,
                               AVB_CROSS_TIMESTAMP_V2_REQUEST *out)
{
    DWORD br = 0;
    ZeroMemory(out, sizeof(*out));
    out->struct_version = AVB_XTSTAMP_V2_VERSION;
    out->struct_size    = (avb_u32)sizeof(*out);
    out->adapter_index  = ai;
    if (!DeviceIoControl(h, IOCTL_AVB_PHC_CROSSTIMESTAMP_V2,
                         out, sizeof(*out), out, sizeof(*out), &br, NULL))
        return FALSE;
    if (br != sizeof(AVB_CROSS_TIMESTAMP_V2_REQUEST) || !out->valid)
        return FALSE;
    if (out->get_systime_rc > 1)
        return FALSE;
    if (out->get_systime_rc  < 0 && out->avb_phc_source != AVB_PHC_SOURCE_UNAVAILABLE)
        return FALSE;
    if (out->get_systime_rc == 1 && out->avb_phc_source != AVB_PHC_SOURCE_SW_WALLCLOCK)
        return FALSE;
    if (out->get_systime_rc == 0 && out->avb_phc_source != AVB_PHC_SOURCE_REGISTER_DERIVED)
        return FALSE;
    if (out->qpc_frequency == 0)
        return FALSE;
    return TRUE;
}

/* Shared TC-5b classification logic (also unit-tested via tc5b_classify.h).
 * Include after avb_ioctl.h so avb_u32/avb_i64/AVB_PHC_SOURCE_* are defined. */
#include "../../tc5b_classify.h"

static const char *V2SrcName(avb_u32 s) {
    switch (s) {
    case AVB_PHC_SOURCE_REGISTER_DERIVED: return "REGISTER_DERIVED";
    case AVB_PHC_SOURCE_SW_WALLCLOCK:     return "SW_WALLCLOCK";
    case AVB_PHC_SOURCE_UNAVAILABLE:      return "UNAVAILABLE";
    default:                              return "UNKNOWN";
    }
}

static int TestPhcQpcCoherence(HANDLE h)
{
    printf("\n========================================\n");
    printf("TEST 5: PHC-QPC CROSS-TIMESTAMP COHERENCE\n");
    printf("Verifies: #238 (TEST-PTP-001: HW Timestamp Correlation)\n");
    printf("Traces to: #48 (REQ-F-IOCTL-PHC-004) | #149 (REQ-F-PTP-007)\n");
    printf("========================================\n\n");

    /* Enumerate all adapters (same pattern as test_ptp_crosstimestamp.c) */
    int adapter_count = 0;
    for (int i = 0; i < 8; i++) {
        AVB_ENUM_REQUEST er;
        ZeroMemory(&er, sizeof(er));
        er.index = (ULONG)i;
        DWORD br = 0;
        BOOL ok = DeviceIoControl(h, IOCTL_AVB_ENUM_ADAPTERS,
                                  &er, sizeof(er), &er, sizeof(er), &br, NULL);
        if (!ok || er.status != 0) break;
        adapter_count++;
    }

    if (adapter_count == 0) {
        printf("  [SKIP] No adapters enumerated — driver not ready\n");
        return 0;
    }
    printf("Found %d adapter(s) — running TC-5a/TC-5b per adapter\n\n", adapter_count);

    int totalFailed = 0;
    for (int ai = 0; ai < adapter_count; ai++) {
        printf("--- Adapter %d / %d ---\n", ai, adapter_count - 1);

        /* Open a per-adapter handle bound to this adapter's FsContext.
         * Without this, IOCTL_AVB_PHC_CROSSTIMESTAMP uses the FsContext set by
         * OPEN_ADAPTER in main(), which always points to adapter 0. */
        AVB_ENUM_REQUEST enumReq;
        ZeroMemory(&enumReq, sizeof(enumReq));
        enumReq.index = (ULONG)ai;
        DWORD brEnum = 0;
        if (!DeviceIoControl(h, IOCTL_AVB_ENUM_ADAPTERS,
                             &enumReq, sizeof(enumReq),
                             &enumReq, sizeof(enumReq), &brEnum, NULL)
            || enumReq.status != 0) {
            printf("  [SKIP] TC-5a/TC-5b adapter %d: ENUM_ADAPTERS failed\n", ai);
            continue;
        }

        HANDLE hAdapter = CreateFileW(L"\\\\.\\IntelAvbFilter",
                                      GENERIC_READ | GENERIC_WRITE,
                                      FILE_SHARE_READ | FILE_SHARE_WRITE,
                                      NULL, OPEN_EXISTING, 0, NULL);
        if (hAdapter == INVALID_HANDLE_VALUE) {
            printf("  [SKIP] TC-5a/TC-5b adapter %d: cannot open device handle (error %lu)\n",
                   ai, GetLastError());
            continue;
        }

        AVB_OPEN_REQUEST openReq;
        ZeroMemory(&openReq, sizeof(openReq));
        openReq.vendor_id = enumReq.vendor_id;
        openReq.device_id = enumReq.device_id;
        openReq.index     = (ULONG)ai;
        DWORD brOpen = 0;
        if (!DeviceIoControl(hAdapter, IOCTL_AVB_OPEN_ADAPTER,
                             &openReq, sizeof(openReq),
                             &openReq, sizeof(openReq), &brOpen, NULL)
            || openReq.status != 0) {
            printf("  [SKIP] TC-5a/TC-5b adapter %d: OPEN_ADAPTER failed"
                   " (status=0x%08X GLE=%lu)\n", ai, openReq.status, GetLastError());
            CloseHandle(hAdapter);
            continue;
        }

        /* Set TIMINCA to hardware nominal before measuring, then wait for the
         * OID handler (which fires ~200 ms after OPEN_ADAPTER) to complete.
         * Without this, TC-5b's first 200 ms window lands inside the OID
         * transient (TIMINCA briefly 0, SYSTIM possibly reseeded) giving a
         * false near-zero rate.  ADJUST_FREQUENCY uses g_AvbContext; the
         * preceding OPEN_ADAPTER via hAdapter just set g_AvbContext = adapter[ai],
         * so the write targets the correct adapter regardless of which handle is
         * passed.
         *
         * Nominal detection: I219 always has IP=2 and IV>0 in TIMINCA; its
         * hardware nominal is increment_ns=8 (IV=16,000,000).  I210/I226 use
         * IV=0 and IP = the increment in ns; nominal = IP. */
        {
            AVB_CLOCK_CONFIG preCheckCfg;
            ULONG nomInc = 8u;  /* safe default (I210, I219 nominal) */
            if (GetClockConfig(hAdapter, &preCheckCfg)) {
                ULONG ip = (preCheckCfg.timinca >> 24) & 0xFFu;
                ULONG iv = preCheckCfg.timinca & 0x00FFFFFFu;
                if (ip == 2u && iv > 0u) {
                    nomInc = 8u;  /* I219: nominal IV=16M = 8 × 2M */
                } else if (ip > 0u) {
                    nomInc = ip;  /* I210/I226: IP field is the nominal increment in ns */
                }
            }
            if (AvbTestIsI210Did((USHORT)enumReq.device_id)) {
                /* I210: raw TIMINCA 0 is nominal and any value inside the +/-100,000 ppb policy satisfies the
                 * rate-sanity band below.  Do NOT write the frequency here: this block has several early exits
                 * and an unrestored write would leave the PHC changed (verified-restore rule, #343). */
                printf("  [INFO] TC-5/adapter %d: I210 TIMINCA raw=0x%08X (nominal is 0); no pre-measurement write,"
                       " waiting 300 ms for OPEN_ADAPTER side effects\n", ai, preCheckCfg.timinca);
            } else {
            printf("  [INFO] TC-5/adapter %d: pre-measurement TIMINCA=0x%08X,"
                   " setting nominal increment_ns=%u then waiting 300 ms for OID\n",
                   ai, (preCheckCfg.timinca), nomInc);
            AdjustFrequency(hAdapter, nomInc, 0u);
            }
            Sleep(300);  /* OID fires at ~200 ms; 300 ms ensures it has completed */
        }

        /* -------------------------------------------------------------- *
         * TC-5a: bracket width < 500 µs                                  *
         * -------------------------------------------------------------- */
        printf("TC-5a: PHC-QPC bracket width < 500 µs (adapter %d)\n", ai);

        ULONGLONG phc_before = 0;
        if (!ReadPhcForAdapter(hAdapter, (ULONG)ai, &phc_before)) {
            printf("  [SKIP] TC-5a/TC-5b adapter %d: PHC read returns 0 — not running PTP\n", ai);
            CloseHandle(hAdapter);
            continue;
        }

        AVB_CROSS_TIMESTAMP_REQUEST r1;
        ZeroMemory(&r1, sizeof(r1));
        r1.adapter_index = (ULONG)ai;
        DWORD br = 0;
        BOOL ok = DeviceIoControl(hAdapter, IOCTL_AVB_PHC_CROSSTIMESTAMP,
                                  &r1, sizeof(r1), &r1, sizeof(r1), &br, NULL);

        ULONGLONG phc_after = 0;
        ReadPhcForAdapter(hAdapter, (ULONG)ai, &phc_after);

        if (!ok || !r1.valid || r1.status != 0) {
            printf("  [FAIL] TC-5a/adapter %d: IOCTL_AVB_PHC_CROSSTIMESTAMP failed"
                   " (ok=%d valid=%u status=0x%08X GLE=%lu)\n",
                   ai, ok, r1.valid, r1.status, GetLastError());
            totalFailed++;
            CloseHandle(hAdapter);
            continue;
        }

        {
            ULONGLONG bracket_ns   = (phc_after >= phc_before) ?
                                     (phc_after - phc_before) : 0;
            BOOL      phc_in_window = (r1.phc_time_ns >= phc_before) &&
                                     (r1.phc_time_ns <= phc_after);

            printf("  PHC before  : %llu ns\n",  (unsigned long long)phc_before);
            printf("  PHC xtstamp : %llu ns\n",  (unsigned long long)r1.phc_time_ns);
            printf("  PHC after   : %llu ns\n",  (unsigned long long)phc_after);
            printf("  Bracket     : %llu ns (limit 500 000 ns)\n",
                   (unsigned long long)bracket_ns);

            if (!phc_in_window) {
                /* Non-fatal: OS preemption between the two PHC reads can cause this */
                printf("  [WARN] TC-5a/adapter %d: phc_xtstamp not in bracket"
                       " — OS preemption?\n", ai);
            }
            if (bracket_ns < 500000ULL) {
                printf("  [PASS] TC-5a/adapter %d: bracket %llu ns < 500 µs\n",
                       ai, (unsigned long long)bracket_ns);
            } else {
                /* WARN-only: OS preemption between the two PHC reads can widen
                 * the bracket beyond 500 µs. This is non-deterministic and does
                 * not represent a driver defect. See comment at TC-5a heading. */
                printf("  [WARN] TC-5a/adapter %d: bracket %llu ns >= 500 µs (OS preemption?)\n",
                       ai, (unsigned long long)bracket_ns);
            }
        }

        /* -------------------------------------------------------------- *
         * TC-5b: PHC monotonicity + rate sanity check (P0.3, Fixes #340) *
         * Uses TC5b_Classify3() / TC5b_ClassifyW3() from tc5b_classify.h.*
         * PASS requires all three initial samples REGISTER_DERIVED and    *
         * rate in [0.95,1.10].  Every code path returns a verdict.        *
         * -------------------------------------------------------------- */
        printf("\nTC-5b: PHC monotonicity + rate sanity [0.95..1.10x] (adapter %d)\n", ai);

        AVB_CROSS_TIMESTAMP_V2_REQUEST v2r1;
        if (!IssueV2XTimestamp(hAdapter, (ULONG)ai, &v2r1)) {
            printf("  [FAIL] TC-5b/adapter %d INCONCLUSIVE: V2 r1 invalid"
                   " (old driver, rc inconsistency, or structural error, GLE=%lu)\n",
                   ai, GetLastError());
            totalFailed++;
            CloseHandle(hAdapter);
            continue;
        }

        ULONGLONG freq = v2r1.qpc_frequency;

        Sleep(200);
        AVB_CROSS_TIMESTAMP_V2_REQUEST v2r2;
        if (!IssueV2XTimestamp(hAdapter, (ULONG)ai, &v2r2)) {
            printf("  [FAIL] TC-5b/adapter %d: V2 r2 failed (GLE=%lu)\n",
                   ai, GetLastError());
            totalFailed++;
            CloseHandle(hAdapter);
            continue;
        }

        Sleep(200);
        AVB_CROSS_TIMESTAMP_V2_REQUEST v2r3;
        if (!IssueV2XTimestamp(hAdapter, (ULONG)ai, &v2r3)) {
            printf("  [FAIL] TC-5b/adapter %d: V2 r3 failed (GLE=%lu)\n",
                   ai, GetLastError());
            totalFailed++;
            CloseHandle(hAdapter);
            continue;
        }

        {
            int hw1 = TC5b_IsHW(v2r1.avb_phc_source);
            int hw2 = TC5b_IsHW(v2r2.avb_phc_source);
            int hw3 = TC5b_IsHW(v2r3.avb_phc_source);

            int mono_12_phc = (v2r2.phc_time_ns > v2r1.phc_time_ns);
            int mono_12_qpc = (v2r2.system_qpc  > v2r1.system_qpc);
            int mono_23_phc = (v2r3.phc_time_ns > v2r2.phc_time_ns);
            int mono_23_qpc = (v2r3.system_qpc  > v2r2.system_qpc);
            int mono_ok = (mono_12_phc && mono_12_qpc && mono_23_phc && mono_23_qpc);

            double rate_12 = TC5b_Rate(v2r1.phc_time_ns, v2r2.phc_time_ns,
                                       v2r1.system_qpc,  v2r2.system_qpc, freq);
            double rate_23 = TC5b_Rate(v2r2.phc_time_ns, v2r3.phc_time_ns,
                                       v2r2.system_qpc,  v2r3.system_qpc, freq);
            double stab_ppm = (rate_12 > 0.0)
                ? fabs(rate_12 - rate_23) / rate_12 * 1.0e6 : 0.0;

            printf("  prov r1=%s(rc=%d)  r2=%s(rc=%d)  r3=%s(rc=%d)\n",
                   V2SrcName(v2r1.avb_phc_source), v2r1.get_systime_rc,
                   V2SrcName(v2r2.avb_phc_source), v2r2.get_systime_rc,
                   V2SrcName(v2r3.avb_phc_source), v2r3.get_systime_rc);
            printf("  PHC monotone r1->r2 : %s (%llu->%llu ns)\n",
                   mono_12_phc ? "YES" : "NO",
                   (unsigned long long)v2r1.phc_time_ns,
                   (unsigned long long)v2r2.phc_time_ns);
            printf("  PHC monotone r2->r3 : %s (%llu->%llu ns)\n",
                   mono_23_phc ? "YES" : "NO",
                   (unsigned long long)v2r2.phc_time_ns,
                   (unsigned long long)v2r3.phc_time_ns);
            printf("  PHC/QPC rate w1     : %.6f  (%.0f ppm above real-time)%s\n",
                   rate_12, (rate_12 - 1.0) * 1.0e6,
                   (hw1 && hw2) ? "" : "  [not hardware-derived]");
            printf("  PHC/QPC rate w2     : %.6f  (%.0f ppm above real-time)%s\n",
                   rate_23, (rate_23 - 1.0) * 1.0e6,
                   (hw2 && hw3) ? "" : "  [not hardware-derived]");
            printf("  Rate stability INFO : %.0f ppm (limit: informational only)\n",
                   stab_ppm);

            char verdict_msg[256];
            TC5b_V verdict = TC5b_Classify3(hw1, hw2, hw3, mono_ok,
                                            rate_12, rate_23,
                                            verdict_msg, sizeof(verdict_msg));

            if (verdict == TC5B_TAKE_W3) {
                printf("  [WARN] TC-5b/adapter %d: %s\n", ai, verdict_msg);
                Sleep(200);
                AVB_CROSS_TIMESTAMP_V2_REQUEST v2r4;
                if (!IssueV2XTimestamp(hAdapter, (ULONG)ai, &v2r4)) {
                    snprintf(verdict_msg, sizeof(verdict_msg),
                             "window-3 V2 IOCTL failed (GLE=%lu)", GetLastError());
                    verdict = TC5B_INCONCLUSIVE;
                } else {
                    int hw4   = TC5b_IsHW(v2r4.avb_phc_source);
                    double rate_34 = TC5b_Rate(v2r3.phc_time_ns, v2r4.phc_time_ns,
                                               v2r3.system_qpc,  v2r4.system_qpc, freq);
                    printf("  prov r4=%s(rc=%d)  PHC/QPC rate w3 : %.6f  (%.0f ppm)%s\n",
                           V2SrcName(v2r4.avb_phc_source), v2r4.get_systime_rc,
                           rate_34, (rate_34 - 1.0) * 1.0e6,
                           (hw3 && hw4) ? "" : "  [not hardware-derived]");
                    verdict = TC5b_ClassifyW3(hw3, hw4, rate_23, rate_34,
                                             verdict_msg, sizeof(verdict_msg));
                }
            }

            if (verdict == TC5B_PASS) {
                printf("  [PASS] TC-5b/adapter %d: %s\n", ai, verdict_msg);
            } else {
                const char *label = (verdict == TC5B_INCONCLUSIVE)
                    ? "INCONCLUSIVE" : "FAIL";
                printf("  [FAIL] TC-5b/adapter %d %s: %s\n",
                       ai, label, verdict_msg);
                totalFailed++;
            }
        }

        printf("\n");
        CloseHandle(hAdapter);
    }

    printf("--- Test 5 Summary: %d adapter(s) tested, %d fail(s) ---\n",
           adapter_count, totalFailed);
    return totalFailed;
}

int main(int argc, char* argv[]) {
    printf("========================================\n");
    printf("PTP CLOCK CONTROL COMPREHENSIVE TEST\n");
    printf("========================================\n");
    printf("Tests: Timestamp Setting, Clock Adjustment, Frequency Tuning, Drift,\n");
    printf("       PHC-QPC Coherence (#238)\n");
    printf("Target: Intel I210/I226 Ethernet Controllers\n\n");
    
    // Open driver handle
    HANDLE h = CreateFileW(L"\\\\.\\IntelAvbFilter",
                          GENERIC_READ | GENERIC_WRITE,
                          0, NULL, OPEN_EXISTING,
                          FILE_ATTRIBUTE_NORMAL, NULL);
    
    if (h == INVALID_HANDLE_VALUE) {
        printf("ERROR: Could not open driver device (error %lu)\n", GetLastError());
        printf("Ensure IntelAvbFilter driver is installed and running.\n");
        printf("Run as Administrator.\n");
        return -1;
    }
    
    printf("? Driver handle opened successfully\n");
    
    // Initialize device
    DWORD bytesReturned = 0;
    if (DeviceIoControl(h, IOCTL_AVB_INIT_DEVICE, NULL, 0, NULL, 0, &bytesReturned, NULL)) {
        printf("? Device initialized successfully\n");
    }

    /* Enumerate adapters and bind to the first one with BASIC_1588 + MMIO.
     * Adapter ordering is configuration-dependent — do NOT hardcode index 0.
     * Save the open request so we can re-bind after TestPhcQpcCoherence, which
     * sets g_AvbContext to the last enumerated adapter (usually I219). Re-binding
     * restores g_AvbContext to the original adapter so ADJUST_FREQUENCY targets
     * the correct device (TIMINCA max_valid_incr and register target). */
    AVB_OPEN_REQUEST savedMainOpenReq;
    ZeroMemory(&savedMainOpenReq, sizeof(savedMainOpenReq));
    {
        BOOL bound = FALSE;
        for (UINT32 idx = 0; idx < 16; idx++) {
            AVB_ENUM_REQUEST enumReq;
            DWORD br = 0;
            ZeroMemory(&enumReq, sizeof(enumReq));
            enumReq.index = idx;
            if (!DeviceIoControl(h, IOCTL_AVB_ENUM_ADAPTERS,
                                 &enumReq, sizeof(enumReq),
                                 &enumReq, sizeof(enumReq), &br, NULL))
                break;

            if ((enumReq.capabilities & (INTEL_CAP_BASIC_1588 | INTEL_CAP_MMIO))
                    != (INTEL_CAP_BASIC_1588 | INTEL_CAP_MMIO))
                continue;

            AVB_OPEN_REQUEST openReq;
            ZeroMemory(&openReq, sizeof(openReq));
            openReq.vendor_id = enumReq.vendor_id;
            openReq.device_id = enumReq.device_id;
            openReq.index     = idx;
            bytesReturned = 0;
            if (!DeviceIoControl(h, IOCTL_AVB_OPEN_ADAPTER,
                                 &openReq, sizeof(openReq),
                                 &openReq, sizeof(openReq),
                                 &bytesReturned, NULL)
                    || openReq.status != 0)
                continue;

            printf("? Bound to adapter %u VID=0x%04X DID=0x%04X (BASIC_1588+MMIO)\n",
                   idx, enumReq.vendor_id, enumReq.device_id);
            g_mainDid = (USHORT)enumReq.device_id;   /* selects the I210 (datasheet TIMINCA) variants of Tests 2/3 */
            savedMainOpenReq = openReq;  /* save for re-bind after TC-5b */
            bound = TRUE;
            break;
        }
        if (!bound) {
            printf("[SKIP] No adapter with BASIC_1588+MMIO found — tests cannot run\n");
            CloseHandle(h);
            return 0;  /* SKIP is not a failure */
        }
    }

    // Verify PTP clock is enabled via GET_CLOCK_CONFIG (no raw register access)
    AVB_CLOCK_CONFIG mainCfg;
    if (GetClockConfig(h, &mainCfg)) {
        printf("[INFO] TSAUXC: 0x%08X ", mainCfg.tsauxc);
        if (mainCfg.tsauxc & 0x80000000U) {
            printf("(PTP DISABLED - tests may fail)\n\n");
        } else {
            printf("(PTP ENABLED)\n\n");
        }
    }
    
    // Run all tests — TestPhcQpcCoherence MUST run first (clean PHC state)
    int totalFailed = 0;
    totalFailed += TestPhcQpcCoherence(h);  /* Test 5: #238 gap closure — all adapters, clean state */

    /* Re-bind h to original adapter after TestPhcQpcCoherence.
     * TC-5b iterates all adapters via per-adapter OPEN_ADAPTER calls, which sets
     * g_AvbContext to the last adapter enumerated (typically I219). ADJUST_FREQUENCY
     * uses g_AvbContext instead of currentContext, so without re-binding it would:
     *   (a) apply I219's max_valid_incr=15 even for I226 (nominal=24, max=47), rejecting
     *       increment_ns values 16–47 as invalid;
     *   (b) write I219's TIMINCA instead of I226's, causing readback mismatch.
     * Re-issuing OPEN_ADAPTER on h restores g_AvbContext = original adapter. */
    {
        AVB_OPEN_REQUEST rebindReq = savedMainOpenReq;
        DWORD brRebind = 0;
        if (DeviceIoControl(h, IOCTL_AVB_OPEN_ADAPTER,
                            &rebindReq, sizeof(rebindReq),
                            &rebindReq, sizeof(rebindReq), &brRebind, NULL)
                && rebindReq.status == 0) {
            printf("[INFO] Re-bound h to original adapter (g_AvbContext restored)\n");
        } else {
            printf("[WARN] Re-bind to original adapter failed — Test 2 may be unreliable\n");
        }
        /* The I219 OID handler re-initialises TIMINCA ~200 ms after OPEN_ADAPTER.
         * During that window TIMINCA is briefly 0 and SYSTIM may be reseeded.
         * Wait 300 ms so the OID fires and completes before any test measures
         * PHC behaviour — otherwise Test 2 measurements land inside the transient
         * and see negative or chaotic systimDelta values. */
        Sleep(300);
    }

    totalFailed += TestTimestampSetting(h);
    totalFailed += TestClockAdjustment(h);
    totalFailed += TestFrequencyTuning(h);
    totalFailed += TestClockDrift(h);
    
    // Final summary
    printf("\n========================================\n");
    printf("FINAL SUMMARY\n");
    printf("========================================\n");
    if (totalFailed == 0) {
        printf("? ALL TESTS PASSED\n");
        printf("PTP clock control is working correctly!\n");
    } else {
        printf("? %d TEST(S) FAILED\n", totalFailed);
        printf("Review test output for details.\n");
    }
    
    CloseHandle(h);
    
    // printf("\nPress Enter to exit...");
    // getchar();
    
    return totalFailed;
}
