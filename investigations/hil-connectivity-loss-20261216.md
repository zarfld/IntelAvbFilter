# HIL connectivity loss during HardwareIntegration — local evidence (2026-12-16)

Governing: #560 (REQ-NF-HIL-PROGRESS-001), #561 (REQ-NF-HIL-NETMON-001), ADR #563. #562 deferred.
Scope of this record: what the **existing** local evidence on the HIL host shows. No diagnosis or intervention.
Collected read-only on host 6XI226MACHINE (runner `C:\actions-runner`, service account SYSTEM) on 2026-12-16
while CI HIL run 49785904614 (Debug, revision a57fca1) held the HIL lock. Nothing was written to the runner,
the lock, adapters, driver or services.

## FACTS (verified, source cited)

F1. The runner spools every step's console output locally before upload: `C:\actions-runner\_diag\blocks\<plan>_<record>.N`
    (one block per job log and per step log, each line prefixed with the runner's receipt time in UTC).
    Blocks of jobs whose upload failed remain on disk. 8 job groups from 2026-12-06..2026-12-15 are retained.

F2. Every retained HardwareIntegration step ends with `##[error]The operation was canceled.` without a test verdict or
    suite summary; the later `actions/upload-artifact` step fails with `Failed to CreateArtifact: Unable to make request:
    ENOTFOUND` (in the 5 job groups whose full job block includes that step).

F3. The executor's existing lines (`  => <exe> <args>  [<class>]` before start, `[OK]/[FAIL] <exe> ...` after the verdict)
    arrive at the runner in real time (per-line runner timestamps match test durations). They were emitted; they were not
    uploaded once the host lost name resolution. => The GitHub console tail is missing because upload failed, not because
    the executor buffered output. (Hypothesis H-OUT-1 below is about the GitHub-displayed log only; not checked against
    GitHub because the logs API needs authentication.)

F4. `C:\actions-runner\_diag\Runner_*.log` records job renewal every ~60 s (`Successfully renew job <id>`).
    Last successful renewal and first failed request per occurrence:

    | Occurrence (cfg, upstream run) | HI step start | last renew OK | first failure | cancel logged | upload |
    |---|---|---|---|---|---|
    | 12/06 Release 47588584901 | 02:19:36 | 02:28:08 | 02:28:41 broker GET | 02:35:57 | (step block only) |
    | 12/07 Release 47921578876 | 23:06:59 | 23:15:49 | 23:17:09 renewjob POST | 23:22:18 | ENOTFOUND |
    | 12/10 Debug 48531952020 | 13:09:35 | 13:18:19 | 13:19:38 renewjob POST | 13:25:02 | (step block only) |
    | 12/10 Release 48545267695 | 15:17:25 | 15:26:36 | 15:27:38 broker GET | 15:33:44 | ENOTFOUND |
    | 12/11 Debug 48737032945 | 09:36:15 | 09:46:23 | 09:47:16 broker GET | 09:52:56 | ENOTFOUND |
    | 12/14 Debug 49399678077 | 23:45:08 | 23:54:22 | 23:55:12 broker GET | 00:00:54 | ENOTFOUND |

    12/14 detail: renewjob `ConnectionReset` at 23:55:42, then `HostNotFound` (DNS) on every retry.
    Two further groups (12/09 Release 48286464347, 12/09 Debug 48362126581) were not reduced to an onset window here.

F5. Network onset is 9–10.5 min after the HardwareIntegration step starts in all six; the runner-side cancel follows
    5–7.5 min after onset. The last test visible in the console is therefore NOT the test running at onset.

F6. Tests announced inside each onset window (runner timestamps): `avb_test_portability.exe [Mutating:Target]` (its process
    run or its post-test check) lies in all 6 windows. `avb_test_i219.exe` finished before the last OK renewal in the
    12/10 Release and 12/11 Debug windows. `avb_test_i217.exe` starts at or just after the window end in 5 of 6.

F7. Each item is followed by ~18 s without console output (post-test state check / lifecycle snapshot) before the next
    `=>` line. The `=>` line precedes pre-start work (pre-test state, lifecycle snapshot, SHA256); it is dispatch intent,
    not process start. No line carries ordinal/total, PID, UTC or duration.

F8. Repeated `[CLEANUP:FAILED] TC-INFRA-STATE-001 ... state differs from the baseline: DID 0x125C` after most Mutating
    items preceding the onset (12/14 occurrence).

F9. Operator snapshot 2026-12-16 (#561): six I226-V Up 1 Gbps, bindings enabled, no PnP problem, no IPv4 default route,
    no netcfg in sampled processes. At this record's time (HIL run active) five I226-V are Up, "Ethernet 2" Disconnected.

## THEORIES (unverified; for #561 observation design, not for action)

Cause of the loss (all consistent with F4 HostNotFound/ConnectionReset and F9 missing default route):
- T1 avb_test_portability (or an operation it performs on its target) changes the management adapter's datapath state.
     Supported by F6 (6/6) — but test identity is confounded with time-in-suite (fixed order, F5).
- T2 Time-based: something ~25 min after deployment / ~10 min after HI start (e.g. DHCP renewal through the filter
     failing, lease T1) — F5 is equally consistent; F9 "no default route" is consistent with lost DHCP config.
- T3 Cumulative state: accumulating unrestored adapter/PHC/TAS state (F8) reaches a datapath-breaking condition.
- T4 Filter resource leak over the suite (NBL/OID) stalls TX/RX on the management port.
- T5 A Mutating:Target item targets/affects the adapter carrying management traffic (identity of management NIC unknown).
- T6 External (switch, DHCP/DNS server) — less likely given F5 regularity relative to suite start.

Why the GitHub console lacks progress:
- H-OUT-1 (supported by F1–F3): lines were emitted and spooled locally; upload stopped at network loss.
- H-OUT-2: the existing lines lack ordinal, PID, UTC and boundaries, so even the spooled log cannot distinguish dispatch,
  process start, process end and post-test checks (F7).

## Addendum — avb_test_portability.exe and #499 (2026-12-16, no root-cause work)

Source: preserved copy `C:\ProgramData\IntelAvbFilter-hil-evidence\runner-diag-20261216\blocks` (SHA256 in MANIFEST.json).

| Question | Established by the six occurrences? |
|---|---|
| Test execution overlapping the loss | **At window granularity only.** The test process (~7 s) or its post-test check (~18 s) lies inside each 33–80 s onset window (last OK renew .. first failed request). The exact onset second is not known. |
| Exact last available test output | **Yes.** The complete stdout of avb_test_portability is in each step block. Its lines carry the runner's receipt time, i.e. process exit (all lines of one run within ~0.1 s) — not the time each operation ran. |
| Configuration and adapter under test | **Configuration yes** (Debug 12/10, 12/11, 12/14; Release 12/06, 12/07, 12/10). **Adapter: all six enumerated I226-V (DID 0x125C, caps 0x1FF), adapters 0..5 in one process** — the work item had no `@DID` target. Which enumerated index is the adapter carrying the runner's management traffic is **not established** (identical DIDs, no index ↔ interface mapping in the evidence). |
| Operation immediately preceding the loss | **Not observable.** Per adapter the test runs TC-PORT-001..007: caps, GET_TIMESTAMP, SET_HW_TIMESTAMPING, **SETUP_TAS** ("TAS functional"), **SETUP_FP**, MDIO_READ, **SETUP_PTM**; output is buffered until exit, so no per-operation time exists. |

#499 (open, P1): "avb_test_portability lacks owned cleanup after TAS/FP/PTM configuration" — same executable, same operations, no
owned restoration; the 2026-11-24 HIL comment records unrestored I226 state. **Relevant**: it documents that this test leaves TAS/FP/PTM
configuration applied on every enumerated adapter. It does not establish that this configuration affects the management datapath
(theory T1/T5). No change to the test, its order or the registry is made or proposed here.

## What would discriminate (no action taken)
- #560 journal: exact start/end/PID boundaries of each item outside RUNNER_TEMP.
- #561 observer: default route / IPv4 / DHCP / RX-TX counters sampled every few seconds while the lock is held gives an
  onset time with seconds resolution, independent of the 60 s renew cadence.
- Retained runner blocks/logs should be preserved durably before the runner removes them.
