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

## Addendum 2: observer incident 2026-12-16T20:43:15Z correlated (run 49785904614, Debug, master a57fca1)

All times UTC. Sources, preserved with SHA256 in `C:\ProgramData\IntelAvbFilter-hil-evidence\run-49785904614\MANIFEST.json`:
- the runner `Worker_20261216-195826-utc.log` and `Runner_20261216-195310-utc.log`;
- the job console block `…_49379516-….1`, which holds the whole job including HardwareUnit, and the HardwareIntegration step block `…_5d3e25d3-….1`;
- System, NCSI and Firewall event excerpts.

Also used: the observer `history.json` in incident folder `20261216T204315545Z`, the Application log (VNC Server entries; contains account names, so not exported), and `tests/hardware/test_lifecycle_coverage.c`, which was only read.

Interfaces are named by ifIndex, LUID and PCI instance. Addresses and account names are deliberately left out.

### FACTS
- **E1 (Worker log):**
  - `Run HardwareUnit` ran 20:05:29 → 21:19:17 and Failed.
  - `Run HardwareIntegration` started at **21:19:17** and was canceled at 21:34:58.
  - The lock was released at 21:35:00, and the evidence upload failed at 21:35:01.
- **E2 (observer `history.json`):** the last sample with ifIndex 9 Up and its default route present was at 20:43:10.144. The first sample without them was at **20:43:15.476**: ifIndex 9 "Ethernet" had status `Disconnected` and admin `Up`, and its default route and its DHCP address were gone. ifIndex 14, 16, 17 and 19 kept their status Up, their default routes and their addresses. ifIndex 7 was already Disconnected at baseline.
- **E3 (job console):** `test_zero_polling_overhead.exe` PASSED at 20:42:42.30. `test_lifecycle_coverage.exe [Unsafe]` was dispatched at 20:43:03.21. Its budget and parameter lines, printed right before the process starts, came at 20:43:10.49–.49 (`LCY006_DETACH_SETTLE_MS = 3000`, `LCY006_ATTACH_SETTLE_MS = 4000`). It reported PASSED at **20:43:56.85**: 25 PASS, 6 SKIP. Each adapter's TC-LCY-006 was SKIP with "NIC disable/re-enable completed (7.4–7.8 s) but no NDIS filter callbacks fired — toggled NIC not bound to IntelAvbFilter". Its post-test check at 20:44:18.79 reported `CLEANUP:FAILED` for LUID 0x0006008004000000 (`PCI\VEN_8086&DEV_125C&…\4&158bd4a7&0&00E6`), with TSAUXC and TRGTTIM changed. The next test, `test_hw_state.exe`, was dispatched at 20:44:18.80.
- **E4 (System log, `e2fnexpress`):**
  - Six "link is disconnected" events: 20:43:14.116, 21.628, 29.197, 36.999, 44.482 and 51.985, about 7.5 s apart. That spacing matches the six TC-LCY-006 durations.
  - Three "link established 1 Gbps" events: 31.879, 47.165 and 54.661.
  - The events carry no port identity.
- **E5 (Firewall 2010):** profile changes occurred only for {8f4a6274…}, which is ifIndex 9 / `ethernet_32772` (NetLuidIndex 0x8004):
  - Private→None at **20:43:11.149**;
  - None and Public alternating at 32.278, 33.901, 47.437, 48.781 and 54.908;
  - →Private at 20:44:01.311.

  No other interface changed profile.
- **E6 (NCSI, ifIndex 9):** capability reset at **20:43:11.136**, Local at 20:44:00.219, and Internet again at **20:44:04.577** (active HTTP probe succeeded). There was one other NCSI event in the window: ifIndex 19 `SuspectArpProbeFailed` at 20:43:51.202.
- **E7 (VNC Server, Application log):**
  - a session from a LAN client dropped at **20:43:12.124** (send WSAEINVAL);
  - a new attempt timed out at 20:43:23.985;
  - the client connected and authenticated again at 20:44:03.660.
- **E8 (Runner log):**
  - renewjob succeeded at 20:43:05 and 20:44:05;
  - an OAuth token request failed its first attempt at 20:44:02 with `HostNotFound` and succeeded after 23.8 s (20:44:14);
  - DNS client event 1014 at 20:43:18 (wpad: no configured DNS server responded).

  The job continued; renewals succeeded until 21:29:13.
- **E9 (`FindIntelNicDevInst`, read only):**
  - It accepts every `DEV_125C` device. It decides link state by substring-matching `SPDRP_DEVICEDESC` against the `GetAdaptersAddresses` descriptions.
  - The plain description "Intel(R) Ethernet Controller I226-V" is a substring of every "… #n" description. So every candidate gets the link state of the first matching entry, and the preference for a disconnected NIC never selects a different device.
  - The result: the first SetupDi-enumerated `DEV_125C` device is returned on every call, whichever adapter is under test.
  - A read-only SetupDi enumeration on 2026-12-17 puts index 0 among `DEV_125C` at `…\4&158BD4A7&0&00E6`, which is ifIndex 9.
  - That the enumeration order was the same on 2026-12-16 is **UNVERIFIED**; no device change is known.
- **E10 (observer coverage):** the observer was blocked by the snapshot summary from 20:43:15.5 to about 22:34 (fixed in 88295df and 416e9a8). No observer sample covers the recovery, so recovery facts come only from E4–E8.
- **E11 (second loss in the same run, not observed by the observer):**
  - The last renewjob that succeeded was at 21:29:13.
  - The first failures were a VNC write that the remote host forcibly closed (WSAECONNRESET) at **21:30:06.729**, and a broker GET at 21:30:09. `HostNotFound` errors followed from 21:30:43.
  - NCSI `SuspectArpProbeFailed` was logged on ifIndex 14, 16 and 9 at 21:30:42.7, and on ifIndex 17 at 21:31:32.
  - The System log has **no** `e2fnexpress` link events between 21:28 and 21:36, and there were no firewall profile changes.
  - Tests in the window [21:29:13, 21:30:06.7]:
    - the post-test check of `avb_test_i219.exe` (verdict 21:29:12.97);
    - **`avb_test_portability.exe [Mutating:Target]`** (dispatched 21:29:32.58, verdict 21:29:40.36, post-test check until 21:29:59.85);
    - the start of `avb_test_i217.exe` (dispatched 21:29:59.85, verdict 21:30:07.27).
  - The failure came 10 min 49 s into HardwareIntegration.
  - The runner logged "Runner reconnected" only at 2026-12-17 05:52:50. These logs do not show what restored connectivity.

### Answers
| Question | Answer (evidence) |
|---|---|
| HardwareIntegration start | 21:19:17 (E1). The 20:43 incident is in **HardwareUnit**, 37.8 min after it started at 20:05:29. |
| Last completed test before the anomaly | `test_zero_polling_overhead.exe`, PASSED 20:42:42.30 (E3). |
| Test executing during the anomaly | **`test_lifecycle_coverage.exe` [Unsafe]**: process from ~20:43:10.5 to ≤20:43:56.85. Onset is (20:43:10.144, 20:43:15.476] from the observer, and 20:43:11.136–.149 from NCSI and the firewall (E2, E3, E5, E6). |
| First test completed after the anomaly | The same test, PASSED 20:43:56.85. The next one, `test_hw_state.exe`, PASSED at 20:44:19.35 (E3). |
| `avb_test_portability.exe` overlap | **No** for 20:43: it ran at 21:29:32–21:29:40 (E11). **Yes** for the second loss at 21:30 (E11). |
| Consistent with the six previous incidents | **20:43: no.** It was in a different suite, had link-level events, recovered in about 53 s, and the job survived. **21:30: yes.** It came about 10.8 min into HardwareIntegration with `avb_test_portability` in the onset window (7th of 7), lost reachability on several ports without link events, and the runner was canceled 4.9 min later. |
| ifIndex 9 carrying GitHub or VNC traffic | **VNC: supported.** The session dropped 1 s after ifIndex 9 was reset, and nothing else changed at that moment (E5–E7). **GitHub: not established.** A token request failed with a DNS error inside the window, and renewals succeeded on both sides of it (E8). No connection table exists for 20:43. Today, runner and VNC traffic uses ifIndex 19, which describes current routing only. |
| Other adapters operational | **At link, route and address level: yes** (E2, E5). One NCSI ARP-probe failure occurred on ifIndex 19 (E6). Whether traffic over them reached the internet is not established; the DNS timeout at 20:43:18 is only a hint. |
| Physical disconnect vs administrative disable | **Neither a cable removal nor a NetAdapter admin-disable**: AdminStatus stayed Up (E2). The evidence supports a PnP disable/enable cycle (`CM_Disable_DevNode`/`CM_Enable_DevNode` in TC-LCY-006) repeated six times on ifIndex 9, each time followed by link renegotiation (E3–E6, E9). The observer's one sample caught the phase after the enable, before the link was up. Which devnode the test toggled is **not logged directly**. |

### THEORIES (unverified; nothing changed)
- **T-LCY:** TC-LCY-006 toggles the first enumerated I226-V port six times, whichever adapter is under test, and that port carried live traffic (E9, E5, E7). This would be a test target-selection defect, in the family of #499 (test-owned state and target ownership). It is a candidate explanation of the transient 20:43 loss. The test, its order and the registry are not changed here.
- **T-TWO:** the run contains two distinct mechanisms:
  - 20:43: a PnP and link cycle on one port, which recovered;
  - 21:30: loss of reachability on several ports with links up, which did not recover within the job.

  Only the second matches the earlier pattern. Causation is not inferred from test order alone.
