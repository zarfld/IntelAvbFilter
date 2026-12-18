# HIL connectivity loss: root cause analysis (2026-12-18)

- **Governing issue:** #566 (QA-SC-HIL-OBS-001).
- **Related:** #499, #328, #510, #355, #382, #349, #385, #560 and #561.
- **Follows:** `investigations/hil-connectivity-loss-20261216.md`.
- **Scope:** read-only investigation on host 6XI226MACHINE. No driver, NIC, runner, test or registry change was made.
- **Conventions:** all times are UTC. Interfaces are named by ifIndex, NET_LUID index and PCI location. Addresses and account names are omitted.

## Evidence sources
Local evidence was preserved read-only on the host, with SHA256 manifests, in `C:\ProgramData\IntelAvbFilter-hil-evidence\run-50191867057\`:
- `netmon\`: the observer log and all 50 incident folders;
- `runner-diag\`: the Runner and Worker logs and the job and step blocks of run 50191867057;
- `prior-20261217\`: the Worker logs and retained blocks of runs 50022807289, 50066645612 and 50107009170.

Windows event logs (System, NCSI/Operational, Firewall) were read in place.

Artifact `hil-evidence-Debug` of run 50022807289 (artifact ID 17114432635) was retrieved separately, outside this host. Its content is quoted below as **[R]**: reported, not independently verified here.

Revisions:
- Run 50191867057 tested f93ce8c.
- Run 50022807289 tested source revision **033a4fd**. a57fca1 is that run's workflow revision, the `head_sha` of the `workflow_run`.
- Run 50022807289 driver [R]: the authorized, installed and service-selected driver had SHA256 `7015C19DBAE4E8F1C9CA9AC001337FD70686CC1DC0464B6301DF9EFBE28CD16E`. The in-memory image was not hashed.
- `git diff 033a4fd f93ce8c` is **empty** for every file that implements or exercises `SETUP_TAS`, and also for `tests/ioctl/test_ioctl_dev_lifecycle.c`. The files are:
  - `devices/intel_i226_impl.c`;
  - `include/avb_ioctl.h` and `include/avb_ioctl.md`;
  - `src/avb_integration.h`, `src/avb_integration_fixed.c`, `src/device.c` and `src/intel_kernel_real.c`;
  - `tests/portability/avb_test_portability.c`;
  - `tests/hardware/test_tas_isolated_arm.c` and `tests/hardware/test_tas_activate.c`;
  - `tests/integration/tsn/*`.
- The HardwareIntegration order in `tests/Registry.json` is identical at 033a4fd and f93ce8c. Between them, the registry differs only in one `issueRefs` entry (442) and one `fixedTimeoutSeconds` value (300 → 600).

## FACTS

### F1. Onset follows `avb_test_portability` (HardwareIntegration order 24, Mutating:Target)
In each occurrence with START/END records, `avb_test_portability` is the only test inside the window from the last successful job renewal to the first network error.

| Run (configuration) | HI start | Last renewal OK | portability START–END | First error | NCSI `SuspectArpProbeFailed` |
|---|---|---|---|---|---|
| 50066645612 (Release) | 15:01:02 | 15:10:19 | 15:10:45.0–45.7 | 15:11:36 | 3 interfaces at 15:11, 1 at 15:15 |
| 50107009170 (Debug) | 18:10:39 | 18:20:01 | 18:20:50.8–51.3 | 18:21:20 | 3 at 18:21, 1 at 18:25 |
| 50107009170 (Release) | 20:32:52 | 20:37:47 | 20:38:11.8–12.4 | 20:39:00 | 3 at 20:39, 1 at 20:40 |
| 50191867057 (Release) | 01:39:00 | 01:47:38 | 01:48:29.9–30.5 | 01:48:49 | 3 at 01:49:30, 1 at 01:53:04 |
| 50022807289 (Debug) | 10:41:53 | 10:46:40 | not on host (blocks uploaded) | 10:47:59 | 3 at 10:47:53, 1 at 10:48:48 |

- Neighbours excluded on timing: `avb_test_i217` started after the first error, and `avb_test_i219` ran before an exchange that succeeded.
- The time into HardwareIntegration varies (5.3 to 10.2 min). The test order does not.
- The six reduced occurrences of 12/06–12/14 and the 12/16 21:30 occurrence (previous record) also contain portability in the window.

### F2. Signature of the loss
- Links stay up: there are no `e2fnexpress` 27/32 events during the outage.
- Default routes and IPv4 addresses are unchanged: the observer recorded no anomaly, and no firewall profile changed.
- NCSI ARP probes to the gateway fail on three interfaces at onset and on a fourth a few minutes later.
- DNS `HostNotFound` follows within about 10 s, and existing TCP connections are reset (10054).
- All five Up I226-V ports hold an equal-metric default route (route metric 0, interface metric 25).

### F3. What portability does
TC-PORT-004/005/007 send `SETUP_TAS`, `SETUP_FP` and `SETUP_PTM` to **all six** enumerated I226-V (0x125C) ports. Every call succeeds; 12/18 reports "TAS functional" on adapters 0–5. No restoration follows (#499).

### F4. What the driver writes
`setup_tas()` (`devices/intel_i226_impl.c:592-648`):
- writes `TQAVCTRL |= TRANSMIT_MODE_TSN | ENHANCED_QAV` and `QBVCYCLET`;
- ignores the gate list and the base time;
- never writes `STQT`, `ENDQT` or `QBVCYCLET_S`.

Every successful `SETUP_TAS` therefore produces the same register state, whatever request it receives.

### F5. Physical evidence on 0x125C [R]
Source: `HardwareIntegration/test_tas_isolated_arm.exe_20261217_130628.log` and `_131213.log`, run 50022807289, Debug, source 033a4fd, driver SHA256 `7015C19D…CD16E` (file identity, not an in-memory image hash). The file names are in local time (UTC+1), i.e. 12:06:28 and 12:12:13 UTC.
- After `SETUP_TAS`, TX was unhealthy on all five connected I226-V ports.
- `TQAVCTRL` 0x00000000 → 0x00000009; `QBVCYCLET` 0x3B9ACA00 → 0x000F4240; BaseT and the shadow cycle stayed 0.
- ifIndex 9: `TDH` stalled at 931 while `TDT` advanced, OS output stopped advancing, and the outstanding TX gauge rose from 0 to 814.
- Restoration, both runs: after the NIC cycle, `TQAVCTRL` was 0 and `QBVCYCLET` was 0x3B9ACA00; the shadow cycle, BaseT, `STQT`, `ENDQT` and `TXQCTL` were 0.
- Even so, **all ten cleanup verdicts were `CLEANUP_FAILED`**: PHC continuity failed, and post-cycle TX health was verified on only two adapters per run. So the register reset alone does **not** establish restoration.

Local corroboration: the observer recorded one disable/enable per port about 1 min apart:
- 9, 14, 16, 17, 19 from 12:07:24 to 12:11:40;
- 19, 17, 16, 14, 9 from 12:13:10 to 12:17:28.

That pattern matches the test's per-port arming and its NIC-cycle restoration. The runner stayed connected throughout, so one stalled port at a time was tolerated.

### F6. Connectivity recovered only after NIC cycles, per port
A NIC cycle is necessary for connectivity to come back in these observations. It is not proof of complete restoration: see F5, where every cleanup verdict was `CLEANUP_FAILED`.

- 12/18: no link event from 01:40 to 04:51. The operator's adapter cycle at 04:51:13–47 was followed by Internet on all five ports by 04:51:48, and the runner reconnected at 04:51:49.
- 12/17 20:43:41.7: `test_tas_activate --fault-versioned` (order 47) cycled ifIndex 9 as its owned restoration. Internet came back on one interface at 20:44. The job was still cancelled at 20:45:38 (renewal deadline exceeded), but the host stayed reachable and took the next job at 00:23 without an operator.
- 12/18 01:01:03: `test_tsn_ioctl_handlers` armed TAS, FP and PTM on the default adapter only. There was a short disruption: WebSocket closed at 01:01:29, ConnectionReset at 01:02:19, and the next renewal succeeded at 01:02:31.

### F7. Why the 12/17 Debug run 50022807289 survived
- Onset at 10:47:53 (F1). Renewals failed from 10:47:59 with `HostNotFound`; at 10:50:59 the runner had "2 attempts left".
- **At 10:51:34 a link cycle started on every I226 port.** It produced 17 `e2fnexpress` events in that minute and continued until 10:53:07. The observer recorded `Disconnected` and brief address and route loss on all five ports from 10:51:38.
- The renewal succeeded at **10:51:45**, 11 s after the first link cycle. NCSI reports Internet on all five interfaces between 10:51:51 and 10:54:50. Every later renewal succeeded and the job finished with an upload.
- The TAS NIC cycles that Q asked about came much later:
  - `test_tas_activate`, orders 47–50, Debug-only paths: the per-port cycles from about 11:48 onwards;
  - `test_tas_isolated_arm`, order 61: 12:06 and 12:12 [R].

  They come **after** the recovery and cannot explain it. They do explain the later per-port events.
- The 10:51:34 cycle came from **`test_dev_lifecycle --init-retry-fault`** (order 43) [R]:
  - it started at 10:51:32.504 and performed 12 successful NIC cycles across six adapters;
  - `--init-concurrent` (order 44) started only at 10:52:33.730.
  - The test performs owned `CM_Disable_DevNode`/`CM_Enable_DevNode` per adapter (`tests/ioctl/test_ioctl_dev_lifecycle.c`). On a Release driver it ends `FAILED_SETUP` without a NIC cycle; Release 12/17 at 20:42:39 shows FAILED_SETUP.
  - Its host-side blocks were uploaded and deleted, so the timing above comes from the artifact.
- The abandoned Debug run (12/17 18:21) reached only order 37 (`avb_multi_adapter_test`, 18:26:15) before the runner cancelled at 18:26:30.

Conclusion: **the recovering Debug run did not differ in mechanism. A Debug-only test whose NIC cycles covered all six adapters ran before the renewal deadline expired.** Connectivity came back. Whether every hardware state was restored was not verified (see F5).

### F8. Separate defect candidate: IOMMU faults on ifIndex 9
- System log HAL event 15 ("The IOMMU has detected an error"), Device 0x500 = PCI 05:00.0 = ifIndex 9, FaultReason 0x6.
- 18 events from 12/06 to 12/18, including 12/17 10:50:29, 12/17 20:41:33.97 and 12/18 01:54:24.05.
- Two of them fall inside an `avb_i226_advanced_test` run (order 38): 20:41:33.08 START, and 01:54:22.99–24.57.
- The test writes raw registers, including 0x02800–0x0280C, which it calls "Queue TX control". In the igb/igc legacy layout 0x02800 aliases RDBAL0. This is **unverified for I226**.
- `IOCTL_AVB_WRITE_REGISTER` is routed only in Debug builds (`src/device.c:746-749`), yet faults occur in Release runs too. The mechanism is unknown.
- Several faults happened on days without a recorded loss, and the losses on 12/17 at 15:11 and 18:21 have none.
- In **8 of the 11** losses, an ifIndex-9 fault follows the onset by 2.5–6 min:
  - 12/06 02:33, 12/10 13:24 and 15:32, 12/11 09:52, 12/15 00:00;
  - 12/17 10:50 and 20:41;
  - 12/18 01:54.

  That is when `avb_i226_advanced_test` (order 38) would run, so it is confounded with test order. The two with START/END records fall inside that test.
- **Whether they are causally involved has not been ruled out**, for example a DMA fault on a port whose TX ring has stalled.
- Recorded as a separate defect candidate.

## THEORIES (ranked)
1. **H1 (leading; mechanism physically confirmed on 0x125C [R]).** Legacy `SETUP_TAS` puts each armed port into a state that stops on-wire transmission while the link stays up. Portability arms all six ports and does not restore them, so every management path stalls until a NIC cycle.
   - Open: why the default-adapter `SETUP_TAS` at 01:39:35 and 01:40:01 (HardwareIntegration) showed no effect. A possible explanation is that this port no longer carried the runner's traffic after the 01:01 disruption. **UNVERIFIED.**
2. **H2.** FP or PTM contributes. Not needed to explain the loss, since TAS alone stalled TX [R]. Not excluded.
3. **H3.** Cumulative state or time in the suite. Contradicted by the varying elapsed time; the confound with the fixed test order remains.
4. **H4.** A filter datapath stall unrelated to TSN registers. Not supported; TX stopped at the descriptor level [R]. A contribution from the IOMMU faults (F8) is not ruled out.
5. **H5.** External network. Contradicted by F1, F2 and F6.

## Relations (no causality asserted)
- **#328:** same register state as the 2026-11-05 TX-stall finding (0x125B). Now confirmed on 0x125C [R].
- **#510:** same signature (adapters Up, addresses and routes present, recovery by adapter cycle), but during `netcfg -u`. A shared factor, sends that never complete on armed ports, is a hypothesis.
- **#355:** row 8 requires `SETUP_TAS` on a clean adapter to behave "as today". That is the state that stalls TX. Changing the driver's behaviour therefore needs a requirements decision.
- **#349:** a contract schedule survived a NIC cycle. It remains open. F5 shows TSN registers reset by a NIC cycle after the legacy footprint, but with `CLEANUP_FAILED` (PHC continuity, TX health only partly verified). Restoration must be verified per state, not assumed from a NIC cycle.

## Missing diagnostics
1. The observer detects route, IPv4, link and service changes only. A stall with links up produces no snapshot (0 snapshots in 5 occurrences).
2. The observer stops when the lock is released, so the outage and its recovery after cancellation are unrecorded.
3. The post-test state check (TC-INFRA-STATE-001) compares TSAUXC and TRGTTIM, not `TQAVCTRL`, `QBVCYCLET`, `STQT/ENDQT` or TX progress.
4. Portability reports only `adapter:N`, with no NET_LUID or ifIndex.
5. Which interface carries the runner's connections is not sampled.
6. Observer retention (50 incidents) can drop evidence from an earlier job of the same run.

## Need for a further physical experiment
Not needed for root cause:
- F5 [R] shows the mechanism on this hardware and source.
- F4 shows that portability's request reaches the same driver path.
- F6 and F7 explain the recovery behaviour.

The remaining questions are answered by:
- the RED and GREEN runs of the corrections, which measure the same registers per port;
- the artifact's per-test timestamps (F7, now obtained).

Do not intentionally reproduce an all-adapter outage. The single-port experiment proposed on 2026-12-18 is withdrawn as redundant.
