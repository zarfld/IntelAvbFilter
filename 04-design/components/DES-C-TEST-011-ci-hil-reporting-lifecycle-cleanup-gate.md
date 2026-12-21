---
specType: component-design
standard: IEEE 1016-2009
component: Shared CI/HIL test reporting, executable lifecycle, baseline restoration and cleanup gate (proposed)
phase: 04-design
version: 1.0.0
author: Claude Code, for Q
date: "2026-12-21"
status: APPROVED by the operator on 2026-12-21. Nothing is implemented or hardware verified yet. No DES-C issue exists yet, so the number is not allocated.
baseline: master 7440fac
traceability:
  work_package: "#591 (WP1); followed by #592 (WP2), #593 (WP3), #594 (WP4), #595 (WP5), #596 (WP6)"
  requirements: ["#578", "#581", "#543", "#443 (Milestone 4)", "#458"]
  architecture: ["#579", "#580", "#582", "#583", "#584", "#132", "#552"]
  tests: ["#588", "#587", "#586", "#585 (Milestone 4)", "#589 (separate)"]
inventory: DES-C-TEST-011-producers.csv
---

# DES-C-TEST-011: Shared test reporting, lifecycle, baseline restoration and cleanup gate

GitHub Issues are authoritative; this file is derived from them. It changes no code, test, Registry entry, workflow or
issue. Where an issue body and a dated operator clarification disagree, the clarification is used (section 2).

## 1. Summary

- **One record stream per test process.** A test writes its results to a small journal file through one shared interface.
  Console text becomes display only. The runner adds its own observations and builds every report from these records.
- **One restoration step per test process.** After each hardware test process ends, the runner compares the adapters with
  a defined neutral baseline. If they are healthy it does nothing. Otherwise it resets the adapter once and
  observes again.
- **One cleanup gate, outside the tests.** It is the single gate of #543: it judges the verified final baseline at each
  restoration boundary. It never changes a functional verdict, an exit code or which tests run.
- **The gate cannot pass on any adapter yet.** Some required baseline states cannot be observed, and five driver functions
  report success without touching hardware. Section 7 shows where verification stops for each feature. The driver work is
  separate and is not part of WP2 or WP3.

Section 12 lists the ten original decisions with their state, and two new ones.

### Changes in 0.3.0

| Topic | Change |
|---|---|
| Fallback | One rule: a baseline that is not verified healthy gets one adapter reset (section 7.5) |
| PHC restart | Recorded as information, never as a cleanup failure (section 7.5) |
| Missing preconditions in tests | Reported as test defects with their own issue; not fixed in WP2 to WP5 (section 11.5) |

### Changes in 0.2.0

| Topic | Change |
|---|---|
| Q4 | Two observations per invocation and a boundary result that later repairs cannot change (section 8) |
| Q6 | Case mapping stored once per program; overlap with older Registry fields removed (section 9) |
| Q7 | Rules for functional exit status, legacy exit codes and restoration objectives (section 6.2) |
| Finding 1 | Feature-by-feature observability; correction: frame preemption is largely observable, PTM is not (section 7) |
| Finding 2 | JUnit defect confirmed on real hardware logs (gap A1) |
| Finding 3 | Verification after a reset, per capability (section 7.5) |
| Finding 4 | Inventory rebuilt from recorded program output (section 3.1) |
| Finding 5 | WP0 is handled by another team (section 11.1) |

## 2. Which statement applies where the issues disagree

| Topic | Superseded text | Text used here |
|---|---|---|
| Test cleanup failed, fallback restored the baseline | #543 AC5, #581 AC7, #582, #584: gate FAILED | #543 comment 7886408037: gate may be PASSED; the cleanup failure stays visible |
| Unit of initialization and cleanup | "Every testcase" in #581 AC1 | #543 comment 7886408037, #583 comment 7886427975: once per executable invocation |
| Who evaluates the gate | "Assessment integration" in #583 | #583 comment 7886427975: #583 only supplies evidence |
| Baseline unhealthy after one test, healthy later | "Unresolved" in #543 comment 7886408037 left room for two readings | Operator decision Q4, 2026-12-21: a failed restoration boundary stays FAILED |
| Baseline state not verified: attempt a repair? | – | #583 comment 7886427975: yes, one adapter reset (section 7.5) |

The issue bodies stay unchanged, as ordered. A reader who sees only the bodies will find the old rule.

## 3. Current state

### 3.1 Inventory

The Registry holds 203 programs (157 executables, 46 scripts; source-only records are left out). Each program is classified by
what it printed in up to six recorded runs, taken from the results documents and logs on the development machine.

| Class | What the program printed | Hardware suites | Unit | Manual | Not scheduled | Total |
|---|---|---:|---:|---:|---:|---:|
| P1 | Verdict lines with a test case ID | 55 | 28 | 0 | 0 | 83 |
| P2 | As P1, plus several verdict lines without an ID | 12 | 1 | 0 | 0 | 13 |
| P3 | Verdict lines without any ID | 14 | 5 | 0 | 0 | 19 |
| P4 | No verdict line the runner recognises | 44 | 4 | 0 | 0 | 48 |
| P5 | No recorded run found | 2 | 8 | 5 | 25 | 40 |

**These counts are still preliminary.**

- P5 has not been observed at all; for these 40 programs only the source scan exists.
- The recorded runs date from before master 7440fac. A program changed since then may print something else.
- The first version of this table came from the source text alone. The recorded output contradicted it for 26 programs.
- A row becomes final when its program is migrated and compared with a fresh run (section 11.4).

The following numbers come only from the source scan: 95 of 157 executables keep their own counters; 50 contain no test case
ID; 74 programs in hardware suites call a state-changing IOCTL, and 17 of those mention restoration or cleanup.

`DES-C-TEST-011-producers.csv` is the migration matrix. It lists every program with its class, recorded runs, suites, safety
class, migration work and pilot flag.

### 3.2 What is reused

| Part | Kept as |
|---|---|
| `tests/common/avb_verdict.h` | The six functional verdicts and their mapping from NTSTATUS |
| `tests/common/avb_test_common.*` | Adapter enumeration, opening and target selection |
| `tests/ioctl/owned_mutation.h`, `tas_restore.h` | Test-owned restoration; they gain records, not new logic |
| `tools/lib/AvbTestExecution.ps1` | The only executor, for CI and local runs |
| `Get-AvbHilState`, `Compare-AvbHilState`, `Get-AvbHilClockState` | Baseline observation, extended |
| `Invoke-AvbAdapterAdminChange`, `Get-AvbAdapterStates` in `DriverDeploy.ps1` | The only adapter disable/enable code for fallback: bounded, and it records whether the operation settled |
| `tools/lib/HilLock.ps1` | Exclusive ownership; unchanged |
| `tests/Registry.json` and its reader | Registration authority |
| `avb-runner-results/1` | Kept and extended; existing fields keep their meaning |

The candidate parked on 2026-12-03 holds an earlier gate (`Get-AvbCleanupGate`). It implements the superseded rule and
changes the meaning of `cleanup[]`. Its result reader and formatting may be reused after review; its decision logic may not.

### 3.3 Gaps

| # | Gap | Evidence |
|---|---|---|
| A1 | JUnit can hide a failure. The converter keeps only the first line for a case name and removes a trailing `(...)` from the name. A PASS therefore hides a later FAIL of the same case | Reproduced offline. In 2,702 recorded logs it hid 6 failing lines in 4 hardware logs. For two of them the runner recorded FAILED while the converter reports 0 failures. #495 and #533 have other causes |
| A2 | Results are parsed from text by several grammars that disagree | `TestVerdict.ps1`, `Convert-Logs-To-JUnit.ps1` |
| A3 | Every case in a log inherits all `Verifies` references of that log | `Convert-Logs-To-JUnit.ps1`; the core problem of #443 |
| A4 | The structured results document is written only when a run completes | `Complete-AvbTestRun`. A killed runner leaves logs and a marker file |
| A5 | There is no neutral baseline. The runner compares with the state it found at the start | `Invoke-HilBaseline` |
| A6 | After a difference, the changed state becomes the new comparison baseline | `$script:HilBaseline = $cur` in `Invoke-HilPostTestCheck` |
| A7 | The runner never restores anything | Stated in the executor: "OBSERVATION ONLY" |
| A8 | TAS, frame preemption, CBS and PTM state are not evaluated after a test | `$HilVerifiableState`, `$HilRegisterGroups`. `TS_CONTROL` also needs SRRCTL, which no adapter family maps |
| A9 | A test's cleanup is recognised by a text pattern; its success line is not read at all | `Invoke-HilPostTestCheck` |
| A10 | Nothing in `hil.yml` reads the recorded cleanup data | `hil.yml`, acceptance job |
| A11 | Six test sources carry their own device disable/enable code | `test_tas_activate`, `test_tas_isolated_arm`, `test_tas_query_clean`, `test_lifecycle_coverage`, `test_ioctl_dev_lifecycle`, `tas_gate_investigation` |

One suspicion was not confirmed: a cleanup result can no longer set the runner's halt variable. Its only caller is the
check for an elevated process.

## 4. Responsibilities

```mermaid
flowchart LR
  REG["Registry #552<br/>what is planned"] --> EX
  subgraph run ["Runner process"]
    EX["Executor<br/>starts and observes tests"]
    BL["Baseline component #583<br/>observes and restores"]
    COL["Reporting component #580<br/>validates, aggregates, projects"]
  end
  EX -->|starts| T["Test executable<br/>init, cases, own cleanup"]
  T -->|journal| COL
  EX -->|process facts| COL
  EX -->|after exit| BL
  BL -->|observations, repairs| COL
  COL --> RES["Results, JUnit, console, summaries"]
  COL --> G["Cleanup gate #543"]
  COL --> TR["CI/HIL traceability #443"]
  G -->|gate result| RES
```

| Component | Does | Never does |
|---|---|---|
| Test executable | One init, its cases, one owned cleanup; reports all three | Evaluate the gate; rely on the previous test |
| Executor | Start, time and end processes; record facts | Interpret test text once the test is migrated |
| Baseline component (#583) | Observe, decide, repair, observe again | Aggregate, judge the gate, touch adapters without the lock |
| Reporting component (#580) | Own the schema, validation and all views | Change hardware |
| Cleanup gate (#543) | Read validated records and return one result | Start, stop or skip a test |
| Workflow | Schedule the gate and publish its result | Contain gate rules |

## 5. Lifecycle of one invocation

```mermaid
sequenceDiagram
  participant E as Executor
  participant T as Test
  participant B as Baseline component
  E->>E: record plan and dispatch
  E->>T: start with journal path
  T->>T: one init, checks its own prerequisites
  loop each test case and adapter
    T->>T: assertions, one verdict
  end
  T->>T: one owned cleanup
  T-->>E: exit or timeout
  E->>E: confirm the process tree has ended
  E->>B: observe (read-only)
  alt all required predicates healthy
    B->>E: fallback NOT_REQUIRED
  else a required predicate is not healthy
    B->>B: one adapter reset, with a time limit
    B->>B: observe again, independently
    B->>E: final baseline per predicate
  end
  E->>E: next test, whatever the result
```

Rules:

1. **Init failure.** Cases that could not start for this reason report `BLOCKED` with reason `INIT_FAILED`. They are neither
   PASS nor FAIL.
2. **No repair between cases** of one executable.
3. **Session start and end** are boundaries too. A deviation found before the first test is recorded as `PRE_EXISTING` and
   is not blamed on a test.
4. **Attribution.** The comparison target is always the neutral baseline. The state before the test is kept separately, to
   show which test caused a deviation. This removes gap A6.
5. **Hardware-independent suites** record init, cases and cleanup. They have no adapter baseline.

## 6. Reporting interface and records

### 6.1 Transport

The runner sets `AVB_TEST_JOURNAL` to a new file for each invocation. The test appends one JSON object per line and flushes
after each. A killed test therefore leaves everything it had reported.

- Only the process started by the runner writes. A record with another process ID is rejected and listed.
- Without the variable, as in a manual start, the test prints its console lines and works as before.
- If writing fails, the test continues and prints `[REPORT:WRITE_FAILED]`. The runner marks the evidence incomplete.

Standard output was rejected as the transport: #578 AC4 requires records that do not depend on it.

### 6.2 Native interface

A header-only file, `tests/common/avb_test_report.h`, in the style of `avb_verdict.h`. Header-only avoids changing the build
entry of 157 executables. The names are proposals.

```c
int  AvbReportBegin(AVB_REPORT *r, const char *program);
void AvbReportInit(AVB_REPORT *r, AVB_REPORT_OUTCOME outcome, const char *reason);
void AvbReportCaseBegin(AVB_REPORT *r, const char *tcId, const AvbAdapterInfo *adapterOrNull);
void AvbReportAssert(AVB_REPORT *r, int ok, const char *what, const char *expected, const char *actual);
void AvbReportCaseEnd(AVB_REPORT *r, AVB_VERDICT verdict, unsigned long ntstatus, const char *reason);
void AvbReportCleanup(AVB_REPORT *r, AVB_REPORT_OUTCOME outcome, AVB_REPORT_REQUIRED required, const char *detail);
int  AvbReportEnd(AVB_REPORT *r);   /* the process exit code, from the case verdicts only */
```

`AvbReportCaseEnd` also prints a `[PASS] TC-ID/adapter:N: ...` line in the form the runner already reads, so operators and
unmigrated consumers can still follow a run. `AvbReportEnd` applies the existing exit-code rules (0 pass, 1 fail, 2 only
skipped, 3 blocked or inconclusive). Cleanup does not influence it.

Rules for the functional result (decision Q7):

1. If all functional assertions passed, the exit code is 0, even if the owned cleanup failed. The failure is in the `cleanup`
   record, with its own outcome and reason.
2. A restoration assertion that is the published objective of a case is reported as that case. It can fail the case and the
   exit code. The published objective decides, not the name of the function or tag.
3. A nonzero exit code of a program that is not migrated stays a failure. The runner never guesses that it was "only
   cleanup".

Scripts use the same operations through `tools/lib/AvbTestReport.ps1`, which also holds the collector.

### 6.3 Record schema `avb-test-record/1`

Every record has these fields:

| Field | Content |
|---|---|
| `schema`, `seq`, `utc` | Version, position in the journal, time |
| `kind` | See the next table |
| `origin` | `test`, `executor`, `baseline` or `gate`, with process ID |
| `run` | Source revision, CI run and attempt, job, host, configuration, driver SHA256. Local runs carry a generated run ID |
| `invocation` | Suite, Registry invocation ID, arguments, repeat number |
| `adapter` | Interface GUID, NET_LUID, device ID, capabilities; or `null` with scope `host` or `none` |

A test writes only what it knows. The runner adds `run` and `invocation` when it collects the journal.

| Kind | Written by | Main fields |
|---|---|---|
| `dispatch` | executor | Planned cases; `STARTED` or `NOT_DISPATCHED` with reason |
| `init` | test | `SUCCESS` or `FAILED`; per prerequisite: expected, actual |
| `case-start`, `assert`, `case-end` | test | TC-ID; one of the six existing verdicts; NTSTATUS; reason; duration |
| `cleanup` | test | `SUCCESS`, `FAILED`, `NOT_VERIFIED` or `NOT_REQUIRED`; required `YES`/`NO`/`UNKNOWN`; attempted |
| `end` | test | Number of records written |
| `process` | executor | Exit code or `null`; `EXITED`, `TIMEOUT`, `CRASHED` or `INTERRUPTED`; whether the process tree ended |
| `posttest` | baseline | One entry per predicate, before any repair |
| `recovery-decision` | baseline | `NOT_REQUIRED`, `REQUIRED` or `NOT_POSSIBLE`; reason |
| `recovery-attempt` | baseline | Action, native result, settled, duration |
| `baseline-final` | baseline | One entry per predicate, observed after the last action |
| `connectivity` | executor | Reference to a network recovery record of #562, never a copy of its verdict |
| `gate` | gate | Scope, result, reasons |

A predicate entry has the fields `id`, `applicable`, `required`, `state` (`HEALTHY`, `UNHEALTHY`, `NOT_VERIFIED`), `observed`
and `source`. An unsupported feature is `applicable: false` with the capability as evidence. That is different from
`NOT_VERIFIED`.

Example, shortened:

```json
{"kind":"case-end","tc":"TC-PORT-005","adapter":{"did":"0x125B"},"verdict":"PASS"}
{"kind":"cleanup","outcome":"FAILED","required":"YES","attempted":true}
{"kind":"posttest","predicates":[{"id":"B4-TAS","required":"YES","state":"UNHEALTHY","observed":"hw_mode=TSN"}]}
{"kind":"recovery-attempt","action":"ADAPTER_RESET","ok":true,"settled":true}
{"kind":"baseline-final","predicates":[{"id":"B4-TAS","required":"YES","state":"HEALTHY","observed":"hw_mode=OFF"}]}
```

This invocation has a functional PASS, a visible cleanup FAILED, and a TAS state that lets the gate pass.

### 6.4 Validation and reconciliation

| Situation | Result |
|---|---|
| Planned case without a `case-end` | `NOT_RUN`, with the process state as reason |
| Journal without `end` | Evidence incomplete; its PASS cases stay recorded, but the invocation does not pass |
| One case reported several times (loops, adapters, parameters) | Every report kept with its adapter and repeat number; one FAIL makes the case FAIL |
| Two different verdicts for the same case, adapter and repeat | Both kept and marked as conflict; counts as not passed |
| Exit code contradicts the case verdicts | Marked as conflict; the worse one counts |
| Unknown schema version or malformed line | Line kept as raw evidence; evidence incomplete |
| Migrated program without an `init` or `cleanup` record | Listed by the evidence check (TC-REPORT-04) and in the gate's report. Case verdicts and exit code unchanged |
| Program not migrated yet | Existing text parser, marked `LEGACY_TEXT` in every report |

A migrated program's text is never parsed for results.

### 6.5 Results document and views

`avb-runner-results/1` stays, because `hil.yml` runs from master while the scripts come from the tested revision. All existing
fields keep their name and meaning. New are `reportModel: "avb-test-report/1"` and `invocations[]` with the validated records.
The document is also written after each invocation, which removes gap A4.

Console, JUnit, the traceability summary and the acceptance job read `invocations[]`. JUnit gets one test case per TC-ID,
adapter and repeat. Cleanup and baseline findings appear as properties, never as a functional failure. Timeouts and missing
evidence appear as errors, which also covers #495.

## 7. Baseline and restoration

### 7.1 When may a missing feature be skipped?

A driver response alone is not enough. The testing contract already combines the response with the capability of the adapter:

| Capability for this operation | Driver response | Test verdict | Baseline predicate |
|---|---|---|---|
| Shown to be absent | `NOT_SUPPORTED` | `SKIP_UNSUPPORTED`, accepted for this adapter | Not applicable |
| Present | `NOT_IMPLEMENTED` | `SKIP_NOT_IMPLEMENTED`, visible and **not passing** | Stays applicable (decision Q11) |
| Present | `NOT_SUPPORTED` | `FAIL`: the driver contradicts itself | Stays applicable |
| Unknown | any | `INCONCLUSIVE` | `NOT_VERIFIED` |
| any | `SUCCESS`, but no hardware effect | The response proves nothing | `NOT_VERIFIED` |

The baseline component reads the capability from `GET_ADAPTER_IDENTITY`. It never finds out by calling a `SETUP` or `ENABLE`
request, because that could change the state it is meant to observe.

The capability mask cannot answer everything. It has no bit for CBS, PFC, VLAN or launch time. `GET_HW_STATE` returns a second
mask of functions the driver implements, but in a field named `reserved`, and its EEE bit is copied from the hardware mask.

### 7.2 What the driver provides today

From reading the code at master 7440fac; no hardware was used.

| Feature | Adapter capability | Request | Effect on hardware | Read-only observation in Release |
|---|---|---|---|---|
| PTP outputs | Yes | Several | Yes | TSAUXC, target times |
| TAS | I226 | `SETUP_TAS`, `TAS_ACTIVATE` | Yes | `TAS_QUERY_HW` |
| TAS off | I226 | `DISARM_TAS` | None: always `NOT_SUPPORTED`, although the capability is present | As above |
| Frame preemption | I226 | `SETUP_FP` | Writes one register, `0x08700` (`FP_CONFIG`) | Documented enable bits: yes. `FP_CONFIG`: no |
| PTM | I226 | `SETUP_PTM` | Writes PCIe configuration space | None |
| CBS | No bit | `SETUP_QAV` | None, returns `SUCCESS` (#402) | Partly |
| VLAN | No bit | `VLAN_ENABLE` | None, returns `SUCCESS` (#405) | None |
| EEE | I210, I217, I219, I226 | `EEE_ENABLE` | None, returns `SUCCESS` with a computed "readback" (#406) | None |
| PFC | No bit | `PFC_ENABLE` | None, returns `SUCCESS` with a computed "readback" (#407) | None |
| Launch time | No bit | `SET_LAUNCH_TIME` | Deferred; stored in the driver only | None |

So the interfaces for PTP and TAS are in place. Frame preemption and PTM are partly in place. The last five rows are not
implemented but do not say so. For them no skip is justified by the response, because the response is `SUCCESS`.

### 7.3 Frame preemption and PTM in detail

**Frame preemption.** The I225 software manual (Rev 1.3) enables transmit preemption with `TQAVCTRL.PREEMPT_ENA` and marks
queues with `TXQCTL.Preemptable`.

- Both registers are returned by `TAS_QUERY_HW` on the I226, in Debug and Release. This part of the predicate can be verified
  now. `QUERY_HW_SNAPSHOT` does not help: its I226 map has no TQAVCTRL.
- The driver never sets either bit. It writes only `0x08700`. A text search finds no such address in the I225 manual, and our
  register definition names no source for it.
- Verification therefore stops at `FP_CONFIG` in Release builds. In Debug builds the raw register read can return it.
- **Likely consequence, not verified:** `SETUP_FP` may report success without enabling preemption. The I225 manual does not
  prove how the I226 behaves. This belongs in its own driver issue.

**PTM.** The control bits are in the PCIe configuration space.

- No driver request returns them, in either build. The raw register read of Debug builds covers MMIO only.
- Windows 11 lists no PTM property among the PCI properties of the I226 on the development machine.
- The operating system or firmware may enable PTM too. The neutral value is therefore the value at session
  start, not "off".
- Verification is impossible until the driver gets a read-only query. The driver already has the internal function to read this
  register.

### 7.4 Neutral baseline

| ID | Predicate | Healthy when | Applies to | Verifiable in Release today |
|---|---|---|---|---|
| B1 | Adapter enabled | Administratively enabled; link state is only recorded | All | Yes |
| B2 | Filter usable | Adapter enumerated by the driver, binding enabled | All | Yes |
| B3 | PTP test functions off | Target-time and clock-output enable bits in TSAUXC clear; the PHC keeps running | PTP capability | Yes |
| B4 | TAS off | Mode OFF and all schedule registers at their recorded baseline | TAS capability | Yes. The query contract calls this result advisory |
| B5a | Frame preemption off, documented bits | `PREEMPT_ENA` and all `Preemptable` bits clear | FP capability | Yes |
| B5b | Frame preemption off, driver register | `FP_CONFIG` enable bit clear | FP capability | **No** (Debug: raw read) |
| B6 | CBS off | Queue shaping at its neutral value | Unknown | **No**, only partly observable |
| B7 | PTM as at session start | Control bits unchanged since then | PTM capability | **No** |
| B8 | Timestamp control neutral | Decision Q5 | PTP capability | Partly: SRRCTL is not mapped |
| B9 | EEE as at session start | Configuration unchanged since then; the Intel driver owns it | EEE capability | **No** |
| B10 | PFC and VLAN as at session start | Configuration unchanged since then | Unknown | **No** |
| B11 | Test resources released | No surviving test process; driver service running | Host | Partly |
| B12 | Management connection kept | Management adapter enabled and connected | Host | Yes, by the network observer's method |

A "No" becomes `NOT_VERIFIED`. No predicate is dropped or made optional. With this table the I226 stops at B5b, B6, B7, B9 and
B10, and the I210, I217 and I219 at B6, B9 and B10. B7, B9 and B10 use the session start and not the previous test, because
otherwise gap A6 would return.

### 7.5 Reset rule

After each hardware test process the runner reads the baseline.

- **Verified healthy:** nothing to do.
- **Anything else:** reset the affected adapter once (disable, enable), wait for it, read the baseline again, record the result.

Then the next test starts, whatever the result. Nothing turns red at this point: the result is only recorded, and the test's own
verdict stays as the test reported it. The gate judges the records once, after all executables have finished (section 8).

There is one reset function for all features, no list of special cases, no
second attempt and no per-feature command. "Anything else" includes a state that could not be verified, as #583 requires.

After the reset the runner waits, with one time limit, until the adapter is found again by its interface GUID, the driver
reports the hardware as ready and the link is up again, if it was up before. The second read uses the same function as the
first. The return code of the reset is recorded, but only the second read counts.

- **Cost today:** some states cannot be read (section 7.4), so the reset runs after nearly every hardware test. It becomes rare
  when the driver can report these states; the rule stays the same. The pilot measures the time.
- **Known limit:** a reset cleared the TAS schedule in 40 of 41 comparisons (#361). For other features nothing was measured. If
  a state is still unhealthy after the reset, that is recorded for the gate at the end.
- **PHC restart:** recorded as information, never as a cleanup failure, which agrees with #361.

### 7.6 When a repair is not allowed

The decision is `NOT_POSSIBLE`, the reason is recorded and the next test still starts, if:

- the test's process tree has not ended;
- the HIL lock is no longer held by this run;
- an earlier disable or enable has not settled;
- the affected adapter carries the management connection (pending decision Q3).

Network recovery (#562) acts only when the HIL lock is confirmed absent. Fallback runs only while the lock is held. The two
therefore exclude each other. The final session check runs before the lock is released.

## 8. Cleanup gate

One evaluator, `tools/lib/CleanupGate.ps1`, with one command-line entry used by the workflow and by local runs. Its result
depends only on the validated `baseline-final` records and the Registry plan.

This is the single gate that #543 already specifies, as clarified in comment 7886408037. Test executables only report. The gate
never changes their case verdicts, counters or exit codes, and it never stops a test.

A failed, missing or contradicted init or cleanup stays visible in the gate's report, so that the defect can be fixed in its own
scope. It does not decide the gate if the baseline was restored and verified.

### Restoration boundary

Each hardware invocation has one restoration boundary. It opens when the test process has ended and closes before the next
test starts. Two separate observations belong to it:

| Observation | When | Used for |
|---|---|---|
| `posttest` | Before any repair | Shows what the test left behind. **It never decides the gate** |
| `baseline-final` | After the last repair, or directly if none was needed | Decides the result of this boundary |

Result of one boundary:

1. A predicate with required `YES` or `UNKNOWN` is `UNHEALTHY` in `baseline-final` → **FAILED**.
2. Such a predicate is `NOT_VERIFIED`, or the record is missing → **NOT_VERIFIED**.
3. Otherwise → **PASSED**. This includes an unhealthy `posttest` that was repaired and then verified.

A closed boundary never changes. A later reset, a later healthy test or the final session check cannot turn FAILED or
NOT_VERIFIED into PASSED, because the tests in between ran on that baseline.

The gate takes all boundaries, including session start and end. Any FAILED gives **FAILED**. Otherwise any NOT_VERIFIED, or a
missing suite or configuration, gives **NOT_VERIFIED**. Otherwise it is **PASSED**.

Predicates with required `NO` are listed but not counted. Every red entry and every init or cleanup problem
names the program and its tracking issue, or says "untracked".

| Test's own cleanup | `posttest` | Repair | `baseline-final` | Boundary |
|---|---|---|---|---|
| SUCCESS | healthy | not required | healthy | PASSED |
| FAILED | unhealthy | succeeded | healthy | PASSED, cleanup defect listed |
| FAILED | healthy | not required | healthy | PASSED, contradiction listed |
| SUCCESS | unhealthy | succeeded | healthy | PASSED, contradiction listed |
| any | unhealthy | failed | unhealthy | FAILED, also if a later boundary is healthy |
| any | unhealthy | reset succeeded | not verified | NOT_VERIFIED |
| no record | healthy | not required | healthy | PASSED, missing record listed |

The functional result is the same in every row: whatever the test's assertions gave.

### Placement in `hil.yml`

| Order | Step | Runs |
|---|---|---|
| 1 | HardwareUnit, HardwareIntegration | As today |
| 2 | Final baseline check and repair for this configuration | Always, before the lock is released |
| 3 | Release the lock | Always, as today |
| 4 | Configuration assessment (Debug or Release) | Always; a negative result does not fail the job |
| 5 | Upload evidence | Always, as today |
| 6 | New job: run-wide `CLEANUP-GATE` after both configurations | Always; has its own result |

A targeted single run is evaluated after its final check.

## 9. CI/HIL traceability interface (#443, Milestone 4)

This design supplies the data. #443 and #585 keep their own implementation and acceptance.

- **Test case to TEST issue** (decision Q6). The Registry gets one optional field on the program record:

  ```json
  "traceability": { "testCases": [ { "id": "TC-TARGET-001", "testIssue": 199 },
                                   { "id": "TC-TARGET-015", "testIssue": 299 } ] }
  ```

  - Each case names exactly one TEST issue. An executable that covers several TEST issues simply has different values.
  - The list is on the program, not the invocation, so a case used by several invocations is written once. An invocation that
    runs only some cases lists their IDs in `testCaseIds`, without repeating the issue.
  - The requirement is not stored. It comes from the `Verifies` line of the TEST issue.
  - The reader rejects a duplicate ID in one program and an unknown ID in `testCaseIds`.
  - `issueRefs` stays for defects and other links. It must not repeat a TEST issue that is in `testCases`.
  - 62 programs also carry free-text build properties (`Issue`, `Requirement`, `TestCases` as a plain count). No tool was found
    that reads them. They are removed when the program is migrated, after their content has been compared.
  - A case without a TEST issue has `"testIssue": null` and is reported as unmapped.
- **CI to HIL.** Results are combined only if the source revision, the triggering CI run and attempt, the configuration and the
  driver SHA256 match. Anything else is listed as ineligible with the reason.
- **Preliminary and final.** The CI-only report is marked preliminary. The final report follows the HIL result. A missing leg
  can never produce VERIFIED.

## 10. Verification

### 10.1 Entry points

Each TEST issue has its own Registry entry and its own verdicts. They share fixtures from `tests/unit/ci/fixtures/`.

| TEST | Requirement | Entry point | Suite | Case IDs |
|---|---|---|---|---|
| #588 | #578 | New: `tests/unit/ci/test_report_conformance.ps1`, with a compiled native producer | Unit | TC-REPORT-01 to 05 |
| #586 | #543 | New: `tests/unit/ci/test_cleanup_gate.ps1` | Unit | TC-CLEANUP-01 to 05 |
| #587 | #581 | New: `tests/unit/ci/test_baseline_restoration.ps1` | Unit | TC-ISOLATION-01 to 05, logic only |
| #587 | #581 | New: `tests/hardware/test_baseline_isolation.c` | HardwareIntegration | TC-ISOLATION-01 to 05, physical |
| #585 | #443 | New: `tests/unit/ci/test_hil_traceability.ps1` | Unit (Milestone 4) | TC-HIL-TRACE-01 to 05 |
| #589 | #562 | Existing: `test_hil_network_observer.ps1`, `test_hil_network_recovery.ps1` | Unchanged | TC-NETREC-01 to 05 |

The hardware program has two kinds of invocation. The first creates one named deviation and exits without repairing it. The
second is the next executable: it reads the state itself and establishes its own prerequisites. Between them the runner
repairs. The verdict therefore does not rest on the runner's own claim.

### 10.2 Requirement mapping

| Requirement | Criterion | Section | Verified by |
|---|---|---|---|
| #578 | AC1 shared contract, AC8 enforcement | 6, 11 | TC-REPORT-04 |
| #578 | AC2 separate phases | 6.3 | TC-REPORT-01, 02 |
| #578 | AC3 identity | 6.3 | TC-REPORT-01 |
| #578 | AC4 execution integrity | 6.1, 6.4 | TC-REPORT-03 |
| #578 | AC5 aggregation, AC7 consistent views | 6.4, 6.5 | TC-REPORT-01, 04 |
| #578 | AC6 CI and HIL | 9 | TC-REPORT-05 |
| #581 | AC1 ownership | 5 | TC-ISOLATION-01, 04 |
| #581 | AC2 fallback, AC4 simplest repair | 7.5, 7.6 | TC-ISOLATION-03, 05 |
| #581 | AC3 baseline | 7.1, 7.4 | TC-ISOLATION-02 |
| #581 | AC5 reporting, AC6 continuation | 5, 6.3 | TC-ISOLATION-04, TC-REPORT-02 |
| #581 | AC7 gate timing | 8 | TC-CLEANUP-03 |
| #543 | AC1 to AC3: independent, attributed, functional restoration | 6.2, 6.3, 8 | TC-CLEANUP-01, 04 |
| #543 | AC4 timing, AC5 rules as clarified | 8 | TC-CLEANUP-02, 03 |
| #543 | AC6 consumers | 6.5 | TC-CLEANUP-05 |
| #543 | AC7 regression and hardware evidence | 10.3, 11 | TC-CLEANUP-01 to 05 |
| #458 | Classification never blocks | 5, 7.6 | TC-CLEANUP-04, TC-ISOLATION-04 |
| #443 | Exact attribution, eligible evidence | 9 | TC-HIL-TRACE-01 to 05 |

### 10.3 TDD plan

One case at a time: RED, GREEN, refactor. Offline results prove report logic only.

| First RED | Fails today because |
|---|---|
| PASS then FAIL of one case gives a JUnit failure: same text, text that differs only in a trailing `(...)`, and one of the real logs (TC-REPORT-03, 04) | Gap A1, reproduced |
| A test killed after two PASS lines is not reported as passed in JUnit | #495 |
| Results exist on disk after the runner is killed in the middle of a suite | Gap A4 |
| Two cases of one executable keep different requirement links | Gap A3 |
| A second test is not compared with the state the first one left behind | Gap A6 |
| Cleanup FAILED, repair successful, baseline healthy gives gate PASSED | No gate exists |
| Boundary 5 FAILED, all later boundaries healthy gives gate FAILED | No gate exists |
| Reset succeeded but one predicate cannot be read gives NOT_VERIFIED | No gate exists |
| A migrated program without a cleanup record is listed; functional and gate results unchanged | No evidence check exists |
| All assertions passed and owned cleanup failed gives exit code 0 and a cleanup FAILED record | No shared producer exists |
| A legacy program that exits with 1 and prints only PASS lines stays failed | Guard for decision Q7 |
| Missing Release evidence gives gate NOT_VERIFIED | No gate exists |
| Hardware: an adapter left disabled is enabled before the next test | Gap A7 |

The hardware RED uses the disabled adapter first, because it needs no TSN state. The scenario that leaves TAS armed carries
a specific risk: on the I226, armed TAS came before undrained sends and a stalled driver unload (#328). It needs decision Q9.

## 11. Implementation and migration

### 11.1 Entry conditions for WP2

| Condition | Evidence needed |
|---|---|
| Design approved | Done, 2026-12-21. Q3, Q5, Q8, Q9 and Q11 may stay open until WP3, Q10 until WP5. The DES-C issue is still to be created |

WP0 (#590) is handled by another team and is not a condition here (operator decision, 2026-12-21). WP2 can be verified
offline. A master HIL run with evidence from both configurations is needed from WP3 on, as the comparison for hardware results.

### 11.2 Sequence

One active branch at a time, each merged before the next starts.

| Step | WP | Content | Done when |
|---|---|---|---|
| 1 | #592 | Record schema, collector, script and native writers, fixtures | TC-REPORT-01 to 03 GREEN offline |
| 2 | #592 | Executor writes records; results after each invocation; views from records; Registry field | TC-REPORT-04, 05 GREEN for the fixtures; master's acceptance job reads the new document |
| 3 | #593 | Baseline profile and observation, no repair yet | TC-ISOLATION-02 GREEN offline; real states recorded in HIL |
| 4 | #593 | Reset rule | TC-ISOLATION-03 to 05 GREEN offline; disabled-adapter case GREEN on hardware |
| 5 | #593 | Gate evaluator, then the workflow steps | TC-CLEANUP-01 to 05 GREEN offline |
| 6 | #594 | Pilot | Section 11.3 |
| 7 | #595 | Remaining programs, by class | No registered program reports `LEGACY_TEXT` |
| 8 | #596 | Acceptance per requirement | Debug and Release HIL evidence |

Step 3 comes before step 4 on purpose: it shows how often the baseline really deviates before anything is repaired.

Workflow changes take effect only after the merge, and then also apply to older revisions. The new steps must therefore
report `NOT_VERIFIED` if the tested revision has no evaluator, instead of failing to run.

### 11.3 Pilot

| Program | Why |
|---|---|
| `test_verdict_contract` (Unit) | Hardware-independent, native; prints verdict lines without IDs (P3) |
| `tests/unit/ci/test_runner_results_json.ps1` (Unit) | Script producer, and it tests the document that changes |
| `device_open_test` (HardwareUnit, ReadOnly) | Small program without a recognised verdict line (P4) |
| `test_ioctl_target_time` (HardwareUnit) | Many cases, per-adapter results, own cleanup, three invocations |
| `avb_test_portability` (HardwareIntegration) | Several adapters with different capabilities; sets TAS, FP and PTM and has no cleanup (#499), so it exercises the fallback without an artificial fault |
| `test_baseline_isolation` (HardwareIntegration, new) | Controlled successful and unsuccessful repair |

The pilot does not fix #499. The pilot must also measure the added time: 148 scheduled hardware invocations per
configuration share a 300-minute job limit.

### 11.4 Migration matrix

The matrix per program is `DES-C-TEST-011-producers.csv`. In summary:

| Class | Programs | Work per program | Main risk |
|---|---:|---|---|
| P1 | 83 | Replace own output and counters; report the existing init and cleanup | A verdict changes unnoticed |
| P2 | 13 | As P1; assign the lines without an ID to a case | A check moves to the wrong case |
| P3 | 19 | As P1, plus case IDs | New IDs need TEST issues |
| P4 | 48 | Identify the cases first, then as P3 | Highest: today only the exit code decides |
| P5 | 40 | Run once to classify, then as above; the 25 unscheduled programs last | Nothing is known about their output |

No program is removed from the Registry.

For each program:

1. Run it on the current master and record its cases, verdicts and exit code. Correct its matrix row if needed.
2. Connect its reporting, init and cleanup to the shared interface in one change, so that the file is touched once. Do not add
   missing precondition or cleanup logic here (section 11.5).
3. Compare with the record from step 1. Any difference must be explained and approved, never adjusted away.
4. Fill its Registry `testCases`.
5. Report defects found on the way as separate issues (section 11.5).

`test_report_conformance.ps1` lists every registered program that still uses `LEGACY_TEXT`. The list is visible from step 2
and must be empty at the end of WP5. The text parsers are then removed.

### 11.5 Tests that do not establish their own preconditions

Each executable is responsible for its own preconditions. Whether all of them do this is not known. The neutral baseline is
expected to expose programs that relied on a state left by an earlier test.

| Finding | Recorded as | Handling |
|---|---|---|
| Precondition checked, but could not be established | `init` FAILED; affected cases `BLOCKED` with `INIT_FAILED` | Cause is investigated: test, driver or environment |
| Precondition not checked; the case fails | The case result stays as it is, for example FAIL | Test defect, if the missing precondition is shown to be the cause |
| No init or cleanup in the program | Missing record listed; never written as `SUCCESS` | Test defect |

- **Issue:** search for an existing issue with the same root cause first and add the evidence there. Otherwise create a new one.
- **Fix:** in the scope of that defect issue, not in WP2 to WP5. This follows #594 and #595.
- **No workaround in the infrastructure:** the runner does not prepare a feature for a test, and the test is not skipped,
  weakened or removed.
- **Red results:** a failing or blocked case stays red in the functional result, and a baseline that is not restored stays red in the
  #543 gate, until the defect is fixed. An open issue does not turn either green.
- **Infrastructure scope** (operator decision, 2026-12-21): WP2 to WP5 make these gaps visible and attributable. They are done
  when that works, not when the gaps are closed. #581 stays open until its own criteria are met.
- **Not judged here:** whether a test checks the right prerequisites. That belongs to the test and shows in its case results.

## 12. Decisions

| # | Decision | State | Result or recommendation | Needed before |
|---|---|---|---|---|
| Q1 | Add read-only driver observation for missing states? | Direction given: track separately | Two driver issues: frame preemption (`FP_CONFIG` and the undocumented address) and a PTM query. #402 and #405 to #407 already cover CBS, VLAN, EEE and PFC | WP4 |
| Q2 | Create a DES-C issue for this design? | **Approved** | No DES-C issue or file with number 011 was found. Existing numbers end at 010 | WP2 |
| Q3 | May the runner reset the adapter that carries the management connection? | Open | Not at first. Report `NOT_POSSIBLE` and revisit with pilot data | WP3 |
| Q4 | Baseline unhealthy at one boundary, healthy later? | **Clarified** | The boundary stays FAILED (section 8) | – |
| Q5 | What is neutral for the timestamp control registers (B8)? | Open | Compare with the state right after deployment, until values per family are established | WP3 |
| Q6 | Store the link from case to TEST issue in the Registry? | **Approved** | One list per program (section 9) | – |
| Q7 | Exit code 0 when only the owned cleanup failed? | **Approved with conditions** | Conditions are in section 6.2 | – |
| Q8 | When does the gate block a merge? | Open | Visible and red from WP3 on. Required for merging only when it can become green; otherwise it would also block the pull requests that fix the defects | WP3 |
| Q9 | Which deviations may the hardware test create on purpose? | Open | Disabled adapter and PTP outputs first. Armed TAS only with separate approval, because of #328 | WP3 |
| Q10 | Who assigns IDs to programs without any? | Open | Proposed in each migration pull request, approved by review; no TEST issue is invented | WP5 |
| Q11 | Is a baseline state applicable if the driver cannot switch the feature on? | **New** | Not applicable only with two proofs: the request returns `NOT_IMPLEMENTED`, and the build has no raw register write (Release). Today neither CBS, VLAN, EEE nor PFC returns `NOT_IMPLEMENTED`, so all stay `NOT_VERIFIED` | WP3 |
| Q12 | Reset for a state that no query can return? | **Decided 2026-12-21:** keep it simple | One rule: not verified healthy means one reset (section 7.5). This follows #583 without an exception | – |

## 13. Acceptance of this design

Exit criteria of #591 and where they are met:

| Criterion | Section | State |
|---|---|---|
| Inventory, reuse and gaps | 3, CSV | Reconciled with recorded output for 163 programs; preliminary for the other 40 |
| Conflicting definitions reconciled | 2 | Done |
| Schema, versioning and interfaces | 6 | Specified, approval pending |
| Lifecycle, fallback, ownership, interruptions | 5, 7 | Specified; reset effect measured only for TAS |
| Gate and #443 interface | 8, 9 | Specified |
| TEST mapping | 10 | Specified; #589 kept separate |
| Matrix, pilot, TDD plan, missing prerequisites | 7, 10.3, 11, CSV | Specified; driver prerequisites identified, issues to be created |
| Operator approval | 12 | Approved 2026-12-21; six decisions stay open for WP3 and WP5 (Q3, Q5, Q8 to Q11) |

No test, build or HIL run was made for this design. The only executions were offline runs of the JUnit converter on synthetic and
recorded logs, and a read of Windows device properties.
