---
specType: component-design
standard: IEEE 1016-2009
component: Shared CI/HIL test reporting, executable lifecycle, baseline restoration and cleanup gate (proposed)
phase: 04-design
version: 1.1.0
author: Claude Code, for Q
date: "2026-12-21"
status: APPROVED by the operator on 2026-12-21 (version 1.1.0, after the scope reconciliation of section 13, which reopened the approval of 1.0.0). WP2 (#592) was merged to master as `7402d2f` (PR #600, 2026-12-26) and observed in master CI run 51902731574 and HIL run 51910632328, Debug only (section 6.6). WP3 step 3 (#593, baseline observation without repair) is on branch `feat/593-baseline-observation`, not merged (section 7.7). Nothing is accepted. No DES-C issue exists yet, so the number is not allocated.
baseline: master 7440fac
traceability:
  work_package: "#591 (WP1); followed by #592 (WP2), #593 (WP3), #594 (WP4), #595 (WP5), #596 (WP6)"
  requirements: ["#578", "#581", "#543", "#443 (Milestone 4)", "#444 (Milestone 4)", "#530", "#531", "#535", "#562", "#458"]
  architecture: ["#579", "#580", "#582", "#583", "#584", "#566", "#569", "#132", "#552"]
  tests: ["#588", "#587", "#586", "#585 (Milestone 4)", "#589 (separate)"]
inventory: DES-C-TEST-011-producers.csv
allocation: DES-C-TEST-011-allocation.csv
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

Section 12 lists the open decisions. Section 13 allocates every open issue of Milestones 2, 3 and 4.

### Changes in 1.1.0 (scope reconciliation)

| Topic | Change |
|---|---|
| Allocation | All 58 open issues of Milestones 2 to 4 and every criterion of the governing requirements are allocated (section 13, `DES-C-TEST-011-allocation.csv`) |
| Adapter identity | The enumeration index is no longer accepted as identity; an unresolved identity stays visible (section 6.3) |
| Records | Capabilities, other adapters by role, units, limits, Win32 errors, phase durations, adapter inventory, diagnostic records and the acceptance policy in force (section 6.3) |
| #444 | Reporting parts allocated; the priority policy stays inactive (section 9.2) |
| #530, #531, #535 | Interfaces defined; no work package owns them yet (sections 9.3, 9.4) |
| Consumers | Every program that reads test results is listed (section 3.4) |
| Approval | Approved 2026-12-21 together with S1 to S6 (sections 11.1, 14) |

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
| Reset does not restore everything | #581 AC4 and #587 TC-ISOLATION-03: add only the necessary capability-based actions | Operator decision Q12, 2026-12-21: one reset, no further action. **Needs confirmation (S6)** |
| Priority classes of #444 | Body: P0 I210, I225, I226; P1 I350, E610, E810; P2 I217, I219 | Comment 7215474575 (2026-11-27): P0 I226, I210; P1 I350, E610; P2 I217, I219. The comment applies (operator, 2026-12-21: comments clarify and correct issue bodies). I225 and E810 are then unclassified |
| Consolidated CI and HIL report | #578 AC6 (Milestone 3) and #443 AC1 (Milestone 4) both ask for it | #578 AC6 itself: the consolidation supports #443 and does not replace it. Split in section 9.1 (S4) |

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
| P5 | No recorded run found | 2 | 8 | 8 | 22 | 40 |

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
| A12 | Results do not identify the adapter reliably. Lines carry `adapter:N`, the enumeration index | #578 AC3, #444 AC1. The runner's state check already maps NET_LUID to one PnP instance (`Get-AvbHilState`) |
| A13 | No report shows which adapters were present. The acceptance job counts suites and cases, not adapters | `hil.yml`, acceptance step; #444 AC6. The recorded CI HIL runs of 2026-12-11 and 2026-12-17 had only I226-V adapters (#556, #499) |
| A14 | The release job publishes a driver for a `v*` tag without any HIL result | `ci-standards-compliance.yml`, "Create GitHub Release"; #535 |
| A15 | `Run-Tests-CI.ps1` rejects `-CaptureDbgView`; no Driver Verifier status is read | `Run-Tests-CI.ps1` lines 100 to 107; #530, #531 |

One suspicion was not confirmed: a cleanup result can no longer set the runner's halt variable. Its only caller is the
check for an elevated process.

### 3.4 Programs that read test results

#578 AC1 and AC7 cover consumers as well as producers. Each of these moves to the records, or is listed as legacy, in the
step named.

| Consumer | Reads today | Used by | Step |
|---|---|---|---|
| `tools/test/Convert-Logs-To-JUnit.ps1` | Logs, by file name; with `-ResultsJson` the results document; with `-ResultsDir` the results documents beside the selected logs | Runner, `Capture-RunEvidence.ps1`, the pre-commit hook | WP2 (D1, done): JUnit from `invocations[]`; log text only for runner records and logs no document reports (`LEGACY_TEXT`, named on the console) |
| `tools/test/Parse-TestResults.ps1`, `tools/lib/TestVerdict.ps1` | Verdict lines | The converter, the runner, five offline tests | WP2 keeps them for legacy programs; removed after WP5 |
| `tools/test/pre-commit-update-evidence.ps1` | Latest logs and the results documents in `logs/` (`-ResultsDir`) | `.pre-commit-config.yaml` | WP2 (done): execution errors from the documents; #533's own criteria (DbgView logs) stay open |
| `tools/test/Capture-RunEvidence.ps1` | One run's log and the results documents beside it (`-ResultsDir`) | Manual use | WP2 (done): metadata names `junit_errors`, `report_model` and `results_document` |
| `scripts/requirement_test_outcomes.py` | Traceability summary rows | `test_requirement_outcomes.ps1` | WP2 writes the rows from records; #443 later |
| `hil.yml`, acceptance step | JUnit and results documents | Every HIL run | WP2 reads `invocations[]`; report-only consolidation of every CI and HIL leg (section 6.5); WP3 adds the gate job |
| `ci-standards-compliance.yml`, summaries and the committed evidence | JUnit and the traceability summary | Every CI run | WP2: the Unit and Integration traceability artifacts also carry the results documents |
| `ci-standards-compliance.yml`, release | Nothing | `v*` tags | #535 (section 9.4) |

`scripts/generate-readme-status.py` reads only job metadata from the GitHub API and is not affected.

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

### 4.1 Runner separation (operator clarification, 2026-12-22, binding)

1. `tools/test/Run-Tests.ps1` is the only local execution entry point; `tools/test/Run-Tests-CI.ps1` is the only CI execution
   entry point. Neither invokes, imports or parses the other, directly or transitively.
2. Both use the same shared implementation: canonical records, traceability mappings, verdict semantics and report
   projections. They differ only in execution policy.
3. The shared code is `tools/lib/AvbTestExecution.ps1` (executor, `Invoke-AvbTestRun`) and `tools/lib/AvbTestReport.ps1`
   (records, collector, projections). Reporting and aggregation logic exists once.
4. TC-REPORT-04 and 05 verify the shared implementation with common offline fixtures.
5. Local integration is verified through `Run-Tests.ps1`; CI integration through `Run-Tests-CI.ps1` in CI. A sandboxed CI
   runner is not executed locally.
6. Execution policies stay apart: a local run has no mandatory watchdog (a budget overrun is recorded, the process is not
   ended); a CI run keeps its timeout and provenance enforcement. Local evidence is never presented as CI evidence: the
   evidence class of the run is part of every results document and of every projection.
7. Existing regression coverage is not removed or weakened. Tests and callers that conflict with the separation are listed
   below before any of them is changed.
8. Both runner integrations are verified before WP2 is complete.

**Conflicts found (2026-12-22).** Six registered tests of the Unit suite start a sandboxed copy of
`Run-Tests-CI.ps1`. In CI that is the CI entry point testing itself; a local Unit run through `Run-Tests.ps1` also starts
them, which contradicts point 5.

| Test | What it starts |
|---|---|
| `tests/unit/ci/test_hil_binary_provenance.ps1` | Copy of `Run-Tests-CI.ps1` with `AVB_TEST_SANDBOX=1` |
| `tests/unit/ci/test_runner_registry_selection.ps1` | Copy of `Run-Tests-CI.ps1` per suite |
| `tests/unit/ci/test_runner_results_json.ps1` | Copy of `Run-Tests-CI.ps1` on fake tests |
| `tests/unit/ioctl/test_health_sentinel.ps1` | Copy of `Run-Tests-CI.ps1` |
| `tests/unit/ioctl/test_hil_safety_gate.ps1` | Copy of `Run-Tests-CI.ps1` on fake tests |
| `tests/unit/ioctl/test_junit_verdict_normalization.ps1` | Copy of `Run-Tests-CI.ps1` in TEST-VERDICT-007 to 009 (added 2026-12-22: first listed as static by mistake) |

Eleven further tests read `Run-Tests-CI.ps1` statically (text or syntax tree) and start nothing:
`test_native_exit_codes`, `test_agent_testing_guidance`, `test_ci_driver_deploy`, `test_hil_dispatch_paths`,
`test_hil_suite_safety`, `test_hil_trust_boundary`, `test_local_suites`, `test_registry_json_completeness`,
`test_regs_configuration_context`, `Test-REGS-001`, `Test-REGS-003`. They are not in
conflict. The runners themselves meet points 1 and 3: neither names the other except in comments and an operator message.

**Resolution (operator decision D4, 2026-12-22).** Tests that start `Run-Tests-CI.ps1`, a sandboxed copy included, run in CI
only. The Registry declares this per invocation, with the smallest validated extension of the existing contract:

- `executionPolicy.executionContexts` is optional. When present it is a non-empty list of distinct contexts `ci` and
  `local`; absent means every context. The reader rejects anything else and names the invocation
  (`TEST-REGISTRY-JSON-001-reader-execution-contexts`). The selection index carries it as `ExecutionContexts`.
- The six tests above declare `["ci"]`. Suite membership, disposition, order and traceability are unchanged
  (`TEST-REGISTRY-JSON-001-registry-ci-entry-point-tests`).
- Each entry point names its context to the shared executor: `Run-Tests.ps1` `ExecutionContext = 'local'`,
  `Run-Tests-CI.ps1` `ExecutionContext = 'ci'`. The option is required and never inferred. The results document records it
  as `executionContext`.
- An invocation registered for other contexts is never started. It gets one record `NOT_APPLICABLE` (not executed, no exit
  code, reason naming the contexts) and one report invocation with dispatch `NOT_DISPATCHED`, disposition `NOT_APPLICABLE`
  (section 6.5). It is no failure, no functional verdict and no coverage claim; the acceptance rules are unchanged
  (`TEST-LOCALSUITES-049`).
- Tests of shared functionality that do not start the CI entry point declare nothing and stay eligible locally.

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
void AvbReportCaseBegin(AVB_REPORT *r, const char *tcId, const AVB_REPORT_ADAPTER *adapterOrNull);
void AvbReportCaseAdapter(AVB_REPORT *r, const char *role, const AVB_REPORT_ADAPTER *other);   /* e.g. "observer" */
void AvbReportAssert(AVB_REPORT *r, int ok, const char *what, const char *expected, const char *actual,
                     const char *unitOrNull);
void AvbReportCaseEnd(AVB_REPORT *r, AVB_VERDICT verdict, unsigned long ntstatus, unsigned long win32,
                      const char *reason);
void AvbReportCleanup(AVB_REPORT *r, AVB_REPORT_OUTCOME outcome, AVB_REPORT_REQUIRED required, const char *detail);
int  AvbReportEnd(AVB_REPORT *r);   /* the process exit code, from the case verdicts only */
```

`AVB_REPORT_ADAPTER` holds what `IOCTL_AVB_GET_ADAPTER_IDENTITY` returns: NET_LUID, vendor and device ID, capability mask,
and the enumeration index for display. A test that has not read the identity passes NET_LUID 0; the case is then reported with
identity `UNRESOLVED` (section 6.3). The expected value carries the limit, for example `<= 500`; the unit names the unit of
the expected and the actual value. `AVB_NTSTATUS_UNAVAILABLE` and `AVB_WIN32_UNAVAILABLE` mean that no status was observed;
they are written as `null`, never as a fake success value.

Phase times: `init`, `case-end`, `cleanup` and `end` carry `startUtc` and `durationMs`. Init starts at `AvbReportBegin`, a case
at its `AvbReportCaseBegin`, cleanup at the end of the phase before it, and `end` covers the whole program. Durations come from
a monotonic counter, not from the difference of two UTC times. All times have the form `2026-12-22T10:15:30.123Z`.
`cleanup.attempted` is false only for `NOT_REQUIRED`; `NOT_VERIFIED` means that the attempt could not be checked.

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
| `run` | Source revision, CI run and attempt, job, host, configuration; the driver only for a hardware run (section 6.5). Local runs carry a generated run ID |
| `invocation` | Suite, Registry invocation ID, arguments, repeat number |
| `adapter` | See below; or `null` with scope `host` or `none` |
| `adapters` | Other adapters a case uses, each with a role, for example the wire observer (#452, #556) |

A test writes only what it knows. The runner adds `run` and `invocation` when it collects the journal.

**Adapter identity** (#578 AC3, #444 AC1). The test writes NET_LUID, vendor and device ID and the capability mask it read
with `GET_ADAPTER_IDENTITY`. The runner adds the interface GUID and PnP instance, mapped from NET_LUID as `Get-AvbHilState`
does today. The record then says `identity: VERIFIED`. If no NET_LUID was written, or it maps to no instance or to several,
it says `UNRESOLVED`, with `identityReason` `NO_LUID`, `NOT_FOUND` or `AMBIGUOUS (instances)`. The same rule applies to every
adapter in `adapters`. The enumeration index is kept for display only.

- Two adapters of the same model stay separate because NET_LUID differs.
- An `UNRESOLVED` result is reported, but no view assigns it to a physical adapter, and #443 cannot count it as verified.
- The adapter type is looked up from the device ID in the Registry section `adapterTypes` (section 9.2). It never decides
  applicability; capabilities do (#464).

**Run fields.** `run` also names the adapter type section in force: the source revision and a hash of `adapterTypes`.
#444 AC7 asks for this: the policy is versioned, reviewable and attached to every run. For HIL runs `run` refers to the deployment record with the package identity; #535 uses it.

| Kind | Written by | Main fields |
|---|---|---|
| `dispatch` | executor | Planned cases; `STARTED`, or `NOT_DISPATCHED` with `disposition` and `reason` (section 6.5) |
| `init` | test | `SUCCESS` or `FAILED`; per prerequisite: expected, actual; duration |
| `case-start`, `assert`, `case-end` | test | TC-ID; one of the six existing verdicts; NTSTATUS; Win32 error; expected, actual and unit; reason; duration |
| `cleanup` | test | `SUCCESS`, `FAILED`, `NOT_VERIFIED` or `NOT_REQUIRED`; required `YES`/`NO`/`UNKNOWN`; attempted; duration |
| `end` | test | Number of records written |
| `process` | executor | Exit code or `null`; `EXITED`, `TIMEOUT`, `CRASHED` or `INTERRUPTED`; whether the process tree ended; `budgetExceeded` |
| `hardware` | executor | At session start and end: every adapter found, with identity and capabilities (#444 AC6) |
| `health` | executor | A failed driver health check after the test (#328 sentinel, `TC-INFRA-HEALTH-001`): `FAILED`, check, test it followed, reason, log reference (#592 W2) |
| `diagnostic` | executor | DbgView or Driver Verifier: requested, available, started, `COMPLETE`, `INCOMPLETE` or `UNAVAILABLE`, reason, file reference (#530, #531) |
| `posttest` | baseline | One entry per predicate, before any repair |
| `recovery-decision` | baseline | `NOT_REQUIRED`, `REQUIRED` or `NOT_POSSIBLE`; reason |
| `recovery-attempt` | baseline | Action, native result, settled, duration |
| `baseline-final` | baseline | One entry per predicate, observed after the last action |
| `connectivity` | executor | Reference to a network recovery record of #562, never a copy of its verdict |
| `gate` | gate | Scope, result, reasons |

A predicate entry has the fields `id`, `applicable`, `required`, `state` (`HEALTHY`, `UNHEALTHY`, `NOT_VERIFIED`), `observed`
and `source`. An unsupported feature is `applicable: false` with the capability as evidence. That is different from
`NOT_VERIFIED`.

Additions of WP3 step 3 (decisions Q11 and R1, 2026-12-30):

- `applicable` may be `UNKNOWN`: no capability bit is defined for the feature (B6, B10) or the capabilities were not observed.
  Requiredness follows applicability: `true` → `YES`, `false` → `NO`, `UNKNOWN` → `UNKNOWN`, which the gate treats like `YES`.
- `cause`, required when the state is `NOT_VERIFIED` and the predicate is not ruled out: `READBACK_UNAVAILABLE` (no read-only
  interface returns the state), `OBSERVATION_FAILED` (a read was attempted and failed, or there is no start observation to
  compare with) or `NEUTRAL_UNDEFINED` (read, unchanged, but no neutral value is defined; Q5). Otherwise `null`.
- `scope` (`adapter` or `host`); `adapter` with `luid`, `did` and `instance`; `startState`, the same predicate evaluated on the
  session-start observation, so a start that was not healthy stays visible.
- `posttest` also carries `boundary`, `startReference`, `observationMs` and `classificationMs`; `baseline-final` carries
  `sameObservationAs` and the reason while no repair exists.

Example, shortened:

```json
{"kind":"case-end","tc":"TC-PORT-005","adapter":{"luid":"0x0006008006000000","did":"0x125B","identity":"VERIFIED"},"verdict":"PASS"}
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
| Adapter identity `UNRESOLVED` | Result kept; not assigned to an adapter; not counted as verified by any view |
| `diagnostic` record, any state | Never a test case, never counted, never changes a verdict or the gate (#530 AC2, #531 AC2, #533) |
| `health` record | One error test case of the invocation it follows, counted and nonpassing; never a functional failure, and that test's own verdicts and outcome stay unchanged (#592 W2, TC-REPORT-15) |
| `case-end` with verdict `PASS` and a failed `assert` of the same case | Contradiction; evidence incomplete; the verdict is kept unchanged |
| One NET_LUID with two different vendor or device IDs in one journal | Contradicting identity; evidence incomplete |
| `case-end` without a `case-start` of the same TC-ID | Result without start; evidence incomplete; the result is kept |
| `assert` with a unit but no actual value | Measurement without value; evidence incomplete |
| `init`, `case-end`, `cleanup` or `end` without `startUtc` and `durationMs` | Evidence incomplete |
| Process ran past its budget in a local run | `budgetExceeded` is recorded; the process is not ended for that reason (operator decision on #480) |
| Program could not start, for example no Python interpreter | `dispatch` record `NOT_DISPATCHED`, disposition `START_FAILED` and the reason: an execution error (section 6.5). #564 decides only the case of an unavailable Python interpreter |

A migrated program's text is never parsed for results.

### 6.5 Results document and views

`avb-runner-results/1` stays, because `hil.yml` runs from master while the scripts come from the tested revision. All existing
fields keep their name and meaning. New is the object `report` (a top-level `counts` already exists with another meaning):

| Field | Content |
|---|---|
| `reportModel` | `avb-test-report/1` |
| `reportStatus` | `IN_PROGRESS` after each invocation, `COMPLETE` in the final document |
| `run` | Run provenance (`Get-AvbRunProvenance`): evidence class of the document, verification `scope`, source revision and dirty flag, configuration, suite, host, `driver` (below), `upstream`, `adapterTypes` presence and hash, `acceptanceRule` (`ALL_REQUIRED_FAILURES_BLOCK` until #444). `ci` with GitHub run id, attempt and workflow only for CI evidence; CI evidence without its run is refused |
| `invocations[]` | The canonical report of every started or not dispatched invocation (`Get-AvbInvocationReport`) |
| `counts` | Tests, failures, errors, skipped, passed of the same testcases the JUnit view shows |

**Driver identity and the CI/HIL relation (operator correction, 2026-12-22).** The driver identity belongs to the verification
scope, not to every run. No driver is built, deployed or hashed for reporting; the existing deploy-staging manifest and the
HIL deployment provenance are reused.

- `scope` `HARDWARE_INDEPENDENT`: normal CI and every Unit or Integration run, local ones included. `driver.applicability` is
  `NOT_APPLICABLE` with its reason; no SHA-256 is recorded, and `Get-AvbRunProvenance` refuses one, so no hardware-independent
  result can be tied to a driver.
- `scope` `HARDWARE`: a `Hardware*` suite. `driver.applicability` is `REQUIRED`. `stagedSha256` is the driver of the
  deploy-staging manifest: `hil.yml` authorize checks the staged `.sys` against its manifest and passes it as
  `HIL_STAGED_DRIVER_SHA256`. `installedSha256` is the file the runner hashed (`installedDriver`, as before).
  `stagedEqualsInstalled` compares them. A value that is not available, for example the staged driver of a local run without
  staging, stays `null`; it is never filled in.
- `upstream`: for a HIL run under CI, the CI run and attempt it was authorized from (`HIL_UPSTREAM_RUN_ID`,
  `HIL_UPSTREAM_RUN_ATTEMPT`). The HIL run has its own `ci` run id. The deployment record and `hil-run-identity.json` (staged,
  installed and ImagePath SHA-256) stay the deployment evidence; the run record refers to the same values.
- `Compare-AvbRunProvenance` checks the provenance of one CI/HIL pair: the CI leg is CI evidence of hardware-independent
  scope, the HIL leg CI evidence of hardware scope, of the same source revision and configuration, whose upstream run and
  attempt are the CI leg's run and attempt, and whose identified staged driver is the installed one. Then it is `MATCHED` and
  keeps both scopes apart (`Scopes.HardwareIndependent`, `Scopes.Hardware`); without the HIL leg it is `PRELIMINARY`;
  anything else is `INELIGIBLE` with every reason. The driver SHA-256 is verified on the HIL leg only.
- `Join-AvbRunEvidence` consolidates the legs of one revision (operator 2026-12-22): each leg is a run provenance with what
  the run observed itself (`ConvertTo-AvbEvidenceLeg`: overall verdict, report status, exit code, executed items, from its
  results document). It is `FINAL` only when every condition holds - matching provenance alone is never `FINAL`:
  - provenance: every HIL leg is `MATCHED` with the CI leg of its configuration;
  - completeness: every leg's report is `COMPLETE`, has an exit code and executed at least one item;
  - configurations: every required configuration (Debug, Release) has its CI leg and both HIL suites (HardwareUnit,
    HardwareIntegration);
  - verdicts: every leg's own overall verdict is `PASSED`; each is listed apart (`Verdicts`), none is aggregated away.
  Otherwise the status is `INELIGIBLE` (provenance), `PRELIMINARY` (no HIL leg yet), `INCOMPLETE` (a leg, a configuration,
  an execution or a coverage gap missing) or `NOT_PASSING` (a verdict), with every reason; `Provenance` says `MATCHED`,
  `PRELIMINARY` or `INELIGIBLE` on its own (TC-REPORT-05). The consolidation reports the evidence: the acceptance decision
  stays with the workflow (`hil.yml` hil-acceptance), and no status verifies a requirement (#443).
- Every required leg, not the first document of a configuration (Option A, operator 2026-12-22, TC-REPORT-09): with
  `-RequiredCiSuites` (Unit, Integration) and `-RequiredCiMatrix` (windows-latest, windows-2022) each CI leg is a suite, matrix
  OS (`run.ci.matrixOs`, from `AVB_CI_MATRIX_OS`; `run.ci.job` from `GITHUB_JOB`) and configuration; each HIL leg a suite and
  configuration. With `-Upstream` (run, attempt, revision) a document of another run or attempt is `Unrelated` (listed, never
  counted); a document of the authorized run with another revision, two documents for one leg, or an exit code that
  contradicts the document's own overall are evidence defects (`INELIGIBLE`). Functional (`Functional`), execution
  (`Execution`), evidence (`Evidence`) and cleanup (`Cleanup`, per HIL leg; never changes the status) are reported apart.
  Nothing is inferred from a workflow conclusion: a leg exists only as a document.
- Workflow (Option A): the CI Unit and Integration jobs upload their results documents in their existing
  `traceability-unit-*` / `traceability-integration-*` artifacts (completed and partial, `if: always()`). After its
  unchanged verdict step, `hil.yml` hil-acceptance downloads `traceability-*` of exactly the authorized upstream run and
  checks out `tools/lib` of the trusted workflow revision (`github.workflow_sha`) into a run-unique directory; a report-only
  step loads the evaluator only from there and only when that checkout succeeded (operator 2026-12-23: no candidate-controlled
  evaluator code in the privileged job; the candidate's documents are data). No trusted evaluator, or a document outside
  what it interprets (`Get-AvbEvidenceSchemaProblem`: schema `avb-runner-results/1` with report model `avb-test-report/1`;
  TC-REPORT-10), reports `NOT_VERIFIED` with the reason. The step writes the job summary only: no output, no verdict, no
  pre-merge gate change (TEST-HILTRUST-REAL-018, REAL-013). Pending: its first real run follows the merge (hosted pwsh on
  Linux and the cross-run artifact download are not verified before that).

The shared executor (`Invoke-AvbTestRun`, both entry points) produces it:

- One journal per invocation beside its log. `Invoke-AvbTestProcess -Journal` sets `AVB_TEST_JOURNAL` for the test process
  only and removes an inherited one, as for `AVB_HIL_TARGET_DID`.
- The executor writes only before the start (`dispatch STARTED`, then `NOT_DISPATCHED` with the reason if the start fails) and
  after the end (`process`). Both writers open the journal for writing alone; a write while the test runs could cost the test
  a record.
- `process`: `TIMEOUT`; `CRASHED` for an exit code from 0xC0000000 to 0xCFFFFFFF (an unhandled exception, for example
  0xC0000005; -1 is 0xFFFFFFFF and stays `EXITED`); otherwise `EXITED`. `treeEnded` is observed only when a timeout ended the
  tree, otherwise `null`. `budgetExceeded` compares the duration with the authorized budget, also when the local executor
  does not enforce it. `INTERRUPTED`: the run was interrupted while the process ran (below).
- Not dispatched (operator decisions D2 and D4, 2026-12-22): a selected invocation that is never started has a journal with
  the dispatch record `NOT_DISPATCHED`, its `disposition` and `reason`, and no process record. Its report has no program
  model and no cases; that is its own outcome, never a process or evidence failure and never a functional verdict. Every
  view shows one `(dispatch)` testcase with the disposition and the reason. The dispositions are a closed set
  (`$AvbDispatchDispositions`); an unknown or missing one is an evidence problem as well:

  | Disposition | Path | Runner record (unchanged) | Outcome, testcase |
  |---|---|---|---|
  | `NOT_APPLICABLE` | registered for another execution context (section 4.1) | `NOT_APPLICABLE(CONTEXT)` | `NOT_APPLICABLE`, skipped |
  | `ARTIFACT_MISSING_OPTIONAL` | binary not built, not required in this suite | `SKIPPED` | `SKIPPED`, skipped |
  | `ARTIFACT_MISSING_REQUIRED` | binary not built, mandatory suite or required hardware case | `FAILED(BUILD)` | `ERROR`, error |
  | `BLOCKED_SAFETY` | safety gate: hardware outside a hardware suite, unregistered, sandbox, class gate | `BLOCKED(SAFETY)` | `ERROR`, error |
  | `BLOCKED_PROVENANCE` | provenance gate, enforced | `BLOCKED(PROVENANCE)` | `ERROR`, error |
  | `START_FAILED` | the start was attempted and failed (after dispatch `STARTED`) | `INFRA_FAILURE` | `ERROR`, error |
  | `COVERAGE_GAP` | declared required coverage gap of a hardware suite | `COVERAGE-GAP` | `ERROR`, error |
  | `RUN_STOPPED` | every work item after a `-FailFast` stop; the reason names the item it stopped after | none, as before | `ERROR`, error |
  | `RUN_INTERRUPTED` | every work item not started when the run was interrupted; the reason names the running item | none | `ERROR`, error |

  A test that cannot start is an execution error, never a failed functional assertion. #564 decides the policy for an
  unavailable Python interpreter only; that decision is not extended to other start failures. Verdicts, counts, `overall` and the exit code come
  from the runner records as before (WP2 item 6), so the dispositions change no acceptance.
- Planned cases come from `traceability.testCaseIds` of the invocation; no invocation declares any yet.
- The adapter identity map is the NET_LUID map of the HIL state (`InstancesByLuid`); without a HIL state every identity
  stays `UNRESOLVED`.
- A collector error is named on the console and kept as an invocation `REPORT_ERROR`, which cannot pass; the run goes on.

The document is saved after each work item with `overall: IN_PROGRESS` and `exitCode: null`, and once more at the end as
before. `hil.yml` accepts only `PASSED` or `INCOMPLETE` with gaps, so an interrupted run can never be read as passed.

Interrupted and killed runs (operator order item 6, 2026-12-22):

- Before each start the document is saved `IN_PROGRESS` with `report.inFlight` (entry, program, journal, start time). A runner
  that is killed writes nothing more: the document stays `IN_PROGRESS`, `exitCode` null, and names the running invocation,
  whose journal has dispatch `STARTED` and no process record (TC-REPORT-03: an error). No terminal record is fabricated.
- A graceful interruption (Ctrl+C, that is a pipeline stop, or an error of the runner) reports what was observed: the running
  invocation gets the process record `INTERRUPTED` with its `processId`, `aliveAtInterruption` and `reason` (the runner does
  not end the test process); a work item not yet started is `NOT_DISPATCHED` `RUN_INTERRUPTED`; the document is saved
  `overall: INTERRUPTED`, `exitCode: 1`, `reportStatus: INTERRUPTED`. Machine lock and run marker stay as before, because the
  test process may still run. A runner error still propagates.
- Consumers: `hil.yml` rejects both (not `PASSED`/`INCOMPLETE`); `LocalSuites.ps1` `Read-AvbSuiteResults` rejects a document
  with `overall` `IN_PROGRESS` or `INTERRUPTED` or a null `exitCode`, whatever exit code was observed (TEST-LOCALSUITES-001);
  TEST-LOCALSUITES-050 covers both paths. Every
save is `Save-AvbJsonAtomic`: parse-checked text, UTF-8 with BOM as before (Windows PowerShell reads a file without BOM as
ANSI), a temporary file, then `File.Replace`. A reader therefore sees the previous or the new complete document. This
closes gap A4 for runs with a results document; a killed runner is covered by TEST-LOCALSUITES-050 (b).

`overall`, `exitCode` and `records` remain the acceptance during WP2 (operator order for WP2, item 6: today's aggregate
acceptance stays until #444).

**JUnit and traceability from the report (D1, operator 2026-12-22).** `Convert-Logs-To-JUnit.ps1` keeps its interface and
output structure and takes `-ResultsJson`; the executor saves the document and passes it, at the end of a run and after an
interruption (`Write-AvbRunJUnit`). With it the document is the authority:

- One testsuite per record log, as before. The log of an executed invocation gets its testcases from that invocation's
  report (`Get-AvbReportTestcases`): execution errors - timeout, crash, interruption, a planned case without a result, an
  evidence problem - are `<error>`, never `<failure>`, and a summary line is never a testcase.
- An invocation without a runner record (`RUN_STOPPED`, `RUN_INTERRUPTED`, interrupted while running) is a testsuite of its
  own, named by its entry.
- The runner's own record lines (gates, coverage gaps, health and state checks) are still read as text, marked
  `reportModel` `RUNNER_RECORD`, so `TC-HIL-COVERAGE-GAP-001` and `TC-INFRA-START-001` keep the names and classes the
  acceptance job reads.
- The traceability table gets an `ERROR` column after `INCONCL`. A requirement with an execution error keeps its passes and
  gets no verified credit: `scripts/requirement_test_outcomes.py` and the coverage step of `ci-standards-compliance.yml`
  count it as incomplete (not verified, never failing).
- Console: one `[ERROR]` line per execution error and the error count in the summary; exit code 1 on any failure or error.
- `Capture-RunEvidence.ps1` and the pre-commit hook pass `-ResultsDir`: the converter reads the results documents beside
  the selected logs (the invocations whose journals they name, also a test still in flight) and refuses two documents that
  contradict each other about one journal (no JUnit, exit 1; TC-REPORT-08). A log no document reports stays `LEGACY_TEXT`
  and is named on the console: a compatibility input that cannot see execution errors.

Regression example: CI run 50879362622 attempt 1 (job 157046627974, revision 7440fac), a process that passed testcases and
then timed out (TC-REPORT-06, fixture `legacy-timeout`). The acceptance job (`hil.yml`) still reads records, JUnit and
traceability files as before; JUnit `<error>` counts as nonpassing there. The views are per invocation,
suite, configuration, run, test case, adapter and requirement (#578 AC5). Each keeps these results apart: functional,
init, cleanup, execution completeness, evidence and provenance, and the gate. JUnit gets one test case per TC-ID,
adapter and repeat. Cleanup and baseline findings appear as properties, never as a functional failure. Timeouts and missing
evidence appear as errors, which also covers #495.

### 6.6 Implemented in WP2 (PR #600, merged as `7402d2f`)

State 2026-12-26. The operator merged PR #600 as `7402d2f`. Before the merge, offline tests passed and the hardware part
was observed in Debug runs of `device_open_test` (revisions `ddc0a94` and `64a2860`). Observed on master:

- CI run 51902731574: every leg passed; the CI Unit results documents name each CI-only test with its cases, all PASSED.
- HIL run 51910632328, Debug leg (both hardware suites): the results documents carry run, attempt and revision; report and
  JUnit counts agree except the coverage gaps (errors in the report, failures in the JUnit, as approved); every journal has
  the session-start record; the consolidation step reported INCOMPLETE (provenance MATCHED) from 8 CI and 2 HIL documents,
  with the Release legs missing; the acceptance step named the lost Release leg as "no HIL evidence uploaded".
- Not observed: the Release leg on hardware (its runner lost the connection, #566).

The report entry of the last test missed the session-end record that its journal had (HIL 51910632328); the follow-up
branch `fix/592-session-end-report` corrects it (hardware record paragraph below). The points below that go beyond or differ from the text above
were approved by the operator on 2026-12-25 (point 1 by implementing section 6.3 as written).

**Hardware section of the results document** (#444 AC1, AC2, AC6 reporting part; TC-HIL-POLICY-01, 02, 05).

- `hardware.sessionStart` and `hardware.sessionEnd`: every Intel adapter found, from PnP and from the driver's read-only
  `GET_ADAPTER_IDENTITY` (capabilities at offset 28; `ENUM_ADAPTERS` is not read-only and is not used). Identity
  `VERIFIED` only for exactly one PnP instance.
- `hardware.adapterView`: one row per observed adapter with family, capabilities, identity and configuration. A result is
  assigned only through a `VERIFIED` instance; everything else is listed as unattributed with its reason.
- `hardware.familyCoverage`: every declared family `VERIFIED`, `FAILED` or `NOT_VERIFIED` (`NOT_PRESENT`,
  `NO_ATTRIBUTED_PASS`). A failure of a family is never hidden, also when it cannot be attributed. No priority is read.
- `hardware.viewError` when the `adapterTypes` section cannot be resolved; the results document is still written.
- As section 6.3 says (operator decision 2026-12-25), the executor writes the session-start observation as a `hardware`
  record into the journal of every invocation, dispatched or not, so the journal names the hardware the test ran on even
  when the run's finalization is cancelled or fails. The collector keeps it per invocation as `Hardware`
  (TC-HIL-POLICY-06). The results document's `hardware` section stays the session view (observations at start and end,
  adapter view, family coverage). The session-end observation is also written into the journal of the last test that
  started (operator decision 2026-12-25), as a record of the whole run, so it survives a failed finalization once taken.
  The executor then builds that test's report entry again from its journal, so the report and the journal agree
  (`fix/592-session-end-report`, TEST-RESULTSJSON-033).

**Advisory records** (#530, #531, #566; TC-REPORT-12). `Write-AvbDiagnosticRecord` (DbgView, Driver Verifier) and
`Write-AvbConnectivityReference` (path, hash and ID of a #562 record, never its verdict). Both appear as properties in every
view. A malformed one is an advisory problem, never an evidence problem. Nothing produces them on hardware yet.

**Historical converter path** (#533; TC-REPORT-11). A DbgView capture (`dbgview_` prefix or `.capture.json`) is a diagnostic
log, never a testsuite. A log without any recognised result is one error `<name> (no recognized result)` (operator decision
AC2 = B, 2026-12-23), never SKIP or PASS. Driver, configuration, revision, adapter and time become properties only where the
log itself states them.

**Programs without a verdict line in the canonical report** (design class P4; TC-REPORT-13). One skipped testcase
`(no recognized result)`, verdict `NO_RESULT`, with the exit code as a property: visible in every view, no coverage credit,
outcome unchanged (operator decision P4 = B, 2026-12-24). A contradicting exit code stays the `(process)` failure.

**Baseline records** (#581, #543 interface; TC-ISOLATION-IF-01 to 03, TC-CLEANUP-IF-01). Writers for `posttest`,
`recovery-decision`, `recovery-attempt` and `baseline-final`, origin `baseline` only. The collector puts them per
invocation into `Baseline` (Posttest, Decisions, Attempts, Final), which the results document carries beside the test's
own cleanup record for the #543 evaluator. No recovery success is derived from an attempt, and no gate result is computed.
The producer is WP3.

- **Approved 2026-12-25 (6.4 addition):** a malformed or foreign-origin baseline record is a baseline problem (`Baseline.Problems`), not
  an evidence problem of the invocation, so it never touches the functional result. The gate is expected to treat it as
  `NOT_VERIFIED`. Section 6.4 has no row for this case.
- **Approved 2026-12-25 (6.3 clarification):** every recovery decision needs a reason, also `NOT_REQUIRED`. Section 6.3 says "; reason"
  without saying whether it is optional.
- The attempt record has the fields `action`, `ok`, `nativeResult`, `settled` and `durationMs`.

**TEST issue per testcase** (#443 AC2 interface, design 9.1; TC-HIL-TRACE-IF-01). The selection index carries the
program's `traceability.testCases`. Each testcase carries `testIssue` `#N`, or `UNMAPPED` with `testIssueReason`
`NOT_IN_REGISTRY` or `NO_TEST_ISSUE`. The requirement is not stored. `test_baseline_restoration.ps1` declares its
`testCases` (#587); a case of a program without them is `UNMAPPED` until its migration.

**Eligibility of consolidated evidence** (#443 AC5 interface; TC-HIL-TRACE-IF-03, with TC-REPORT-09). Driver mismatch,
local documents, a stale or other-revision HIL document, interrupted, in-progress and missing legs are named and never
`FINAL`. This was already the behaviour of section 6.5; the case only characterises it.

**Converter JUnit** (F8 findings 3 and 4, hardware runs of 2026-12-24 at `e9d1181`; TC-REPORT-14). A report testsuite is
named by its log name plus the entry's arguments, so modes of one program stay apart. Each report testcase carries its
properties (`reportModel`, `testIssue`, ...) after its result element.

- **Approved deviation 2026-12-25:** the runner's own record lines (coverage gaps, safety gates) still reach the
  converter's JUnit as log text, so a coverage gap is a `<failure>` there while the report section counts it as an error.
  Both are nonpassing and red, and hil.yml counts them the same. `TEST-HILGATE-035` requires the `<failure>`. Unchanged
  by the operator's view that failure and error mean the same for acceptance (2026-12-24).
- **Finding 2, corrected on `fix/592-session-end-report` (operator decision 2026-12-26, option A):** a failed driver
  health check after a program (`TC-INFRA-HEALTH-001`, #328 sentinel) is also an executor `health` record in the journal
  of the program it followed, so the evidence keeps it even when finalization never happens. That program's report entry
  is built again from its journal and shows it as one error test case; its own verdicts and outcome stay unchanged
  (TC-REPORT-15, TEST-SENTINEL-008). A diagnostic record was not used: it is never counted.
- **Approved deviation 2026-12-26 (same as the coverage gap):** in the converter's JUnit the health check stays the one
  `<failure>` of the runner's record and its log (`TEST-SENTINEL-004`); the converter does not count the report's error a
  second time. The report section counts it as an error. Both are nonpassing and red.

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

**Frame preemption.** The public Linux igc patch "igc: Add support for setting frame preemption configuration" (netdev,
`[PATCH net-next v4 09/12]`, Vinicius Costa Gomes, posted 2021-06-26,
<https://lists.openwall.net/netdev/2021/06/26/10>) enables transmit preemption with `IGC_TQAVCTRL_PREEMPT_ENA`
(`TQAVCTRL`, `0x00000002`) and marks preemptable queues with `IGC_TXQCTL_PREEMPTABLE` (`TXQCTL`, `0x00000008`).

- Both registers are returned by `TAS_QUERY_HW` on the I226, in Debug and Release. This part of the predicate can be verified
  now. `QUERY_HW_SNAPSHOT` does not help: its I226 map has no TQAVCTRL.
- The driver never sets either bit. It writes only `0x08700`, which our register definition names `FP_CONFIG` without a
  source.
- Verification therefore stops at `FP_CONFIG` in Release builds. In Debug builds the raw register read can return it.
- **Likely consequence, not verified:** `SETUP_FP` may report success without enabling preemption. The Linux patch shows how
  that driver programs the bits; it does not prove how our I226 behaves. This belongs in its own driver issue.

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
| B11 | Test resources released | No surviving test process; driver service running; no fault or hold values left in the driver's registry key (#461) | Host | Partly |
| B12 | Management connection kept | Management adapter enabled and connected | Host | Yes, by the network observer's method |

A "No" becomes `NOT_VERIFIED`. No predicate is dropped or made optional.

The register comparison that the runner makes today (target times, TSAUXC, TSYNCRXCTL, TIMINCA) keeps running and is
recorded in `posttest`. #501 and #513 forbid a comparison mask. Until decision Q5 says which values are neutral, any
difference from the session start in these registers counts as `UNHEALTHY`, also if the enable bits are clear. With this table the I226 stops at B5b, B6, B7, B9 and
B10, and the I210, I217 and I219 at B6, B9 and B10. B7, B9 and B10 use the session start and not the previous test, because
otherwise gap A6 would return.

### 7.5 Reset rule (Q12 revised by the operator, 2026-12-31)

After each hardware test process the runner reads the baseline (section 7.7). The decision is taken per adapter from the
required predicates (`required` `YES` or `UNKNOWN`, R1):

| Observation | Recovery decision |
|---|---|
| `HEALTHY` | No restoration required |
| Not applicable | No restoration required |
| `UNHEALTHY` | Simplest effective, supported restoration of the affected adapter |
| `NOT_VERIFIED`, readback unavailable | No reset solely because verification is unavailable |
| `NOT_VERIFIED`, observation failed unexpectedly | Restore only where evidence indicates a recoverable condition |

A reset cannot compensate for a missing observation interface. Required unverified predicates stay `NOT_VERIFIED` and
prevent a positive cleanup-gate result (section 8). This replaces the rule of 2026-12-21 ("not verified healthy means
one reset").

**Conflict with #583, to be recorded there by the operator:** #583 says "if not verified or unhealthy, attempt the simplest
supported effective recovery". The revision narrows that: a state that cannot be read is no reason for a reset, because a
reset cannot be shown to be effective for it. Until the operator's comment is on #583, the issue text and this section
disagree.

The restoration is one bounded reset of the affected adapter (disable, enable) through the existing bounded helper
(`Invoke-AvbAdapterAdminChange`, #510), then the same observation as before, independently, recorded as
`recovery-attempt` and `baseline-final`. No second attempt, no per-feature or per-model command, no register write. Then
the next test starts, whatever the result. Nothing turns red at this point: the gate judges the records after all
executables (section 8). The test's own initialization and cleanup stay the test's.

After the reset the runner waits, with one time limit, until the adapter is found again by its interface GUID, the driver
reports the hardware as ready and the link is up again, if it was up before. The second read uses the same function as the
first. The return code of the reset is recorded, but only the second read counts.

**Refinements (operator, 2026-12-31).** Restoration eligibility is decided separately from baseline health: every
`UNHEALTHY` and `NOT_VERIFIED` predicate stays as observed in `posttest`, `baseline-final` and the gate, whether or not a
reset is attempted.

- **P-a, approved:** an undefined neutral value (`NEUTRAL_UNDEFINED`, Q5) does not by itself justify a reset.
- **P-b, decided 2026-12-31:** an observation failure of one adapter is diagnostic evidence, not by itself proof that a
  reset helps. The runner repeats that adapter's observation once, bounded, with the same function; both attempts are
  recorded. Accepted evidence for considering a recovery: the driver reports the adapter's hardware as not ready while
  PnP shows it present and enabled, or PnP enumerates the adapter but the driver does not. Recovery is then still
  subject to ownership, process quiescence and an applicable supported recovery operation (section 7.6). Without such
  evidence the predicate stays `NOT_VERIFIED` `OBSERVATION_FAILED` and no reset is attempted.
- **P-c, decided 2026-12-31:** a deviation present at session start is not excluded automatically. A further reset of an
  adapter for a deviation part (same predicate, adapter and field, bit or register name) is suppressed only after a
  reset of that adapter in this session completed successfully, settled, and was followed by an independent observation
  that shows the same deviation part again. Eligibility is reconsidered when materially different state or evidence
  appears (another value of that part, another failure, a new session). The unhealthy observation itself is never
  suppressed: it stays `UNHEALTHY` in `posttest`, `baseline-final` and the gate. Other deviations of the adapter stay
  eligible. Nothing is carried over from earlier sessions. The suppression is retained until valid observation
  establishes that the deviation cleared or materially changed (operator 2027-01-02, PR #606 review r5121722964): a
  predicate that was not read (`NOT_VERIFIED`) or is missing ends nothing; its predicate `HEALTHY` or no longer
  applicable ends it; another value of the part is a part of its own and eligible.
- **P-d, approved for this step, pending Q3:** the management adapter gets `NOT_POSSIBLE` with the reason (section 7.6).
  Fail-closed (operator, pre-push review 2026-12-31: "including unresolved interface identity; do not rely solely on an
  assumed default route"): management is every interface with a default route (IPv4 and IPv6, any metric) and every
  interface with an established non-loopback TCP connection. An interface that cannot be resolved to a hardware adapter
  (no adapter, a virtual interface whose physical adapter is unknown, a query error) blocks every reset of the boundary.
  On the development machine both the I226 and the I210 carry a default route with equal metric (all established
  connections use the I210), so neither is reset there. P-d is checked again immediately before each reset on the current
  observation (operator 2027-01-01): an unresolved management interface, or the target's verified PnP instance or NET_LUID
  among the management keys, means nothing is sent for that adapter (step `management`, TC-ISOLATION-03-RESET, TC-ISOLATION-05-RUNNER).
- **P-e, approved 2026-12-31:** the recovery decision lists its parts with `eligible` true or false and the reason or
  evidence (for example "reset of 0x0006008006000000 at boundary N, settled and re-observed, showed TSAUXC EN_CLK0
  again"), separately from predicate health. The decision values `NOT_REQUIRED`, `REQUIRED` and `NOT_POSSIBLE` stay.
  `NOT_POSSIBLE` is used where restoration is needed but no eligible action exists; it never means, and is never shown
  as, a verified healthy baseline.
- **I226 `EN_CLK0`:** tracked as a separate driver investigation (section 7.7). B3 is not redefined, and the driver
  initialization is not changed under #593.
- **Option A, decided 2026-12-31:** the runner never enables or binds an adapter it found disabled or unbound at the
  session start. Such an adapter's B1 or B2 stays `UNHEALTHY`, none of its parts is eligible, and the decision is
  `NOT_POSSIBLE` with that reason. This creates no test exclusion, no reduced adapter coverage and no healthy baseline. An
  adapter disabled during the tests stays eligible. A lost filter binding needs its own supported operation: an adapter
  reset is not assumed to restore it, so a B2 part is never eligible for the reset. P-c holds for every other
  pre-existing deviation. "Disabled at the start" is B1's start state; the start entry of an adapter without a driver
  entry (so without a NET_LUID) is found by its PnP instance. If the administrative state or the filter binding at the start
  was not read (`startEvidence` `NOT_OBSERVED` of B1 or B2), the adapter may have been disabled or unbound there: no part of it
  is eligible, with that reason.
- **Attribution, decided 2026-12-31:** a runner intervention is never a later test's cleanup failure. The session start
  record stays unchanged; after a reset attempt the independent post-restoration observation becomes the comparison
  reference of the next invocation's post-test check, as an observed difference already does today.
- **Bounds (T2):** 180 s in total per reset: the checks before sending, disable, enable and settle together. At most
  60 s per disable or enable (the #510 deployment's limit; a helper that times out needs up to 5 s more to end) and at most
  60 s for the adapter to be back. The enable always keeps its full 60 s. Before the disable, 100 s are set aside for the
  enable, the end of both helpers and 30 s of settle; the disable gets the rest, at least 30 s. If the checks before sending
  leave less than that (they have 50 s), nothing is sent and the reason is recorded: the adapter is never disabled without
  the time to enable it again. The pause between two settle observations ends with the remaining budget. If a change takes
  longer than its timeout all the same, the enable is still sent and the attempt record names the overrun (step `bound`) with
  the time the reset took. The independent observation after the reset has its own bound of 60 s.
  Every other observation of the runner has the same 60 s bound: suite start and end, the state before a test and the
  #343 check after it. If the #343 check does not return, the item's cleanup is `NOT_VERIFIED`, the next test starts, and
  there is no further reset in the session. Differences that an earlier observation of the same check showed stay in the
  cleanup record and in the next posttest; the next item is not blamed for them.

- **Known limit:** a reset cleared the TAS schedule in 40 of 41 comparisons (#361). For other features nothing was measured
  before step 4.
- **PHC restart:** recorded as information, never as a cleanup failure, which agrees with #361.

### 7.6 When a repair is not allowed

The decision is `NOT_POSSIBLE`, the reason is recorded and the next test still starts, if:

- the test's process tree has not ended;
- the HIL lock is no longer held by this run;
- an earlier disable or enable has not settled;
- the affected adapter carries the management connection (pending decision Q3).

**Within a suite** the runner reads its job again before each non-ReadOnly test and directly before each reset, so a process
that a left-over started since the last boundary is found also when its starter has exited (PR #606 review r5122977466). It
blocks only while it runs (#458). A job that cannot be read blocks a reset, never a test. The process query has the 60 s bound of
the other observations, before a reset at most what is left of the checks' 50 s; one that does not return is a stall: nothing is
sent, and there is no further reset in the session.

**Across the suites of a session** (operator 2027-01-02; PR #606 review r5121722943): the job that owns a suite's processes
ends with that suite's runner, and a named job cannot be opened again after that (measured 2027-01-02: error 2, also while
a member still runs). So the runner reads its job once more at the suite end and writes the result into the suite-end
`hardware` record: `quiescence` (`ok`, `detail`, `running`), `startReference`, and `stalled` if one of its observations did
not return. The next suite resets adapters only if the last such record is later than every boundary of the earlier suites and
shows an empty job. Processes still running, a census that failed or a missing record (the suite ended early) mean
`NOT_POSSIBLE` with that reason for the whole suite; no test is blocked by this alone. A process named in the record is a live
operation while it runs, like one from a posttest.

Network recovery (#562) acts only when the HIL lock is confirmed absent, and then holds the same lock itself (kind
`recovery`) until its result is settled. Fallback runs only while this run holds the lock, which is checked again directly
before the disable is sent. The two therefore exclude each other, and a run cannot start during a recovery. An adapter that
was a management interface once in a session stays protected (P-d) for that whole session, also if its route and its
connections are gone at the moment; the suite-end record carries this to the next suite (`management`). Limit: a role that
was already lost at the suite start and did not return since is not known. The final session check runs before the lock is released.

### 7.7 Implemented in WP3 step 3 (#593, PR #604, merged as `7f74f34`)

**Defect found after the merge (HIL run 52953125282, Release):** HardwareUnit had baseline records for all 89 invocations,
HardwareIntegration for none of 75: every boundary printed `BASELINE:ERROR`. HardwareUnit creates the session and keeps its
start state in memory; HardwareIntegration has the same CI session id and reads it back from JSON, so the NET_LUID map is an
object, not a hashtable, and binding it to `Resolve-AvbReportAdapter` threw before `posttest` was written. Local runs did
not show it: each local suite has its own session id. Fixed on the step 4 branch (`f98cd10`, TC-ISOLATION-02-SESSION on
the real session writer and reader); HIL confirmation of the Integration leg is pending.

Operator decisions of 2026-12-30: Q5 (exact comparison, no mask), Q11 (applicability from capabilities, actual driver
implementation and the interfaces that exist; missing readback is never unhealthy; unknown stays unknown), R1 (every
applicable predicate is required after every hardware invocation, whatever its safety class; unknown requiredness counts)
and Q12 unchanged, with no restoration in this step.

**What runs.** After each hardware invocation the runner reads the state once more (PnP, adapter identity and
capabilities, two PHC samples, the register snapshot and, only where the capabilities have TSN_TAS or TSN_FP,
`TAS_QUERY_HW`). It evaluates B1 to B12 against the session-start observation and writes `posttest`, the
`recovery-decision` that Q12 would take (with "restoration not performed" in its reason) and `baseline-final` into that
invocation's journal. Nothing is reset or written. Verdicts, exit codes, JUnit and dispatch are unchanged. Capability
bits, register fields, TAS values and snapshot register states come from `intel.h`, `intel-ethernet-regs/gen` and
`avb_ioctl.h`, not from an adapter list. Tests: TC-ISOLATION-02 (offline), TEST-HILGATE-121 (CI sandbox, disabled adapter).

**Hardware observation** (local Debug, revision `73ab0ae`, clean tree; installed driver `6E4D2F6D…3AC0`, `UNIDENTIFIED`:
neither local build; HardwareUnit 2026-12-30 22:19–23:05 UTC, HardwareIntegration 2026-12-31 03:41–04:16 UTC; evidence in
`logs/wp3-593/step3-20261230_231837`, not in Git). 170 boundaries (89 + 81); the four `NOT_DISPATCHED` coverage gaps have
none. No baseline error, no baseline problem, no change to any verdict.

| Predicate | I226 (0x125B) | I210 (0x1533) | I219 (0x15BB) |
|---|---|---|---|
| B1, B2 | 170 healthy | 170 healthy | 170 healthy |
| B3 PTP outputs | 170 unhealthy: EN_CLK0 set already at session start (TSAUXC 0x78000004); further enable bits and target-time changes after some tests | 36 unhealthy (target time changed since start), 134 readback unavailable (no TSAUXC enable field in the SSOT) | 170 not verified, see below |
| B4 TAS | 115 healthy, 55 unhealthy: mode TSN with a 1 ms cycle from `test_tsn_ioctl_handlers_um` until `test_tas_activate --fault-versioned` | not applicable | not applicable |
| B5a, B5b, B7 | readback unavailable (B5a: see the correction below) | not applicable | not applicable |
| B6, B10 | applicability unknown, readback unavailable | same | same |
| B8 timestamp control | 8 unhealthy, 162 neutral undefined | 170 neutral undefined | 95 unhealthy (TSYNCTXCTL/TSYNCRXCTL changed since start), 75 neutral undefined |
| B9 EEE | readback unavailable | readback unavailable | not applicable |
| B11, B12 (host) | readback unavailable: registry (#461), management connection (#562) | | |

- **Correction found by this run:** B3 on the I219 showed `OBSERVATION_FAILED` 170 times. The SSOT defines no TRGTTIM
  register for the I219, so the driver reports those snapshot entries as not VALID, and the runner had discarded that
  state. Since `49db7e9` the runner keeps it: `NOT_IN_SSOT`, `NO_MMIO` and `NO_HAL` are `READBACK_UNAVAILABLE`,
  `READ_FAILED` or no state is `OBSERVATION_FAILED`. Confirmed on hardware 2026-12-31 (Debug, `device_open_test`, run
  `RunTests_Debug_20261231_095238`): B3 on the I219 is `READBACK_UNAVAILABLE` with TRGTTIM `NOT_IN_SSOT`.
- **Effect of the same correction on B8:** SRRCTL0 to SRRCTL3 (and RXPBSIZE on the I219) are `NOT_IN_SSOT` on all three
  adapters. Before `49db7e9` they were skipped without a trace; now they are named, and an unchanged B8 is
  `READBACK_UNAVAILABLE` instead of `NEUTRAL_UNDEFINED`, by the existing order of causes (failed, unavailable,
  undefined). A changed register is still `UNHEALTHY`. The B8 counts in the table above are from the run before the
  correction.
- **Q12 would restore at all 170 boundaries.** Each had at least one confirmed deviation and at least one unverified
  predicate. 155 had a deviation that was not there at session start; the I226 B3 deviation was present from the start.
  Without any confirmed deviation, the unverified predicates alone (B6, B10, B11, B12 and the missing readbacks) would
  still trigger the reset every time.
- **Cost of the observation:** median 1958 ms (HardwareUnit) and 1992 ms (HardwareIntegration) per boundary, of which
  about 65 ms classification; 175 s and 164 s per suite, about 6 % of HardwareUnit (46 min) and 8 % of
  HardwareIntegration (35 min).
- **Expected cost of step 4:** 170 resets per configuration under Q12. The reset and settle time was not measured here;
  each second of it costs about 2.8 minutes per configuration. Step 4 measures it.

**Correction (2026-12-31): B5a and `PREEMPT_ENA`.** The run above was taken at `73ab0ae`, whose B5a reported "TQAVCTRL
PREEMPT_ENA: no SSOT field". That was wrong: `i226_regs.h` defines `I226_TQAVCTRL_PREEMPT_ENA` (bit 1), and TQAVCTRL is
read by `TAS_QUERY_HW`. The 170 I226 B5a observations stay as recorded (`NOT_VERIFIED` `READBACK_UNAVAILABLE`) and are
not relabelled; they show only that the TXQCTL Preemptable bits were read and clear. Since the correction, B5a takes
`PREEMPT_ENA` from the SSOT field and the TQAVCTRL readback: both clear is `HEALTHY`, either set is `UNHEALTHY`, an
incomplete TAS read is `OBSERVATION_FAILED`, a family without the field is `READBACK_UNAVAILABLE`. B5a alone never shows
that frame preemption was cleaned up; B5b (`FP_CONFIG`) stays `NOT_VERIFIED`. Confirmed on hardware 2026-12-31 (Debug, `device_open_test` at
`a39aecf`): I226 B5a `HEALTHY` with TQAVCTRL `PREEMPT_ENA` clear (`0x00000000`) and every TXQCTL Preemptable bit
clear; B5b `NOT_VERIFIED`; I210 and I219 not applicable.

**Origin of the I226 B3 deviation at session start (investigated 2026-12-31).** The driver's own PTP initialization
sets `EN_CLK0` on the I226 (`init_ptp_reported`, `devices/intel_i226_impl.c` step 4: read TSAUXC, clear bit 31, set
`EN_CLK0`). Hardware evidence that this is the state right after attach: in HIL run 51910632328 the driver was installed
fresh, and the second test of the run (`test_ioctl_simple`, read-only) already saw `TSAUXC=0x78000004` with
`SYSTIM=0x29B34DB13D` (about 179 s after the PHC seed). The same value is seen in every local run. So the deviation is not
a test leftover; a reset is expected to reproduce it (expected, not yet observed: no adapter reset ran in these runs).
Whether `EN_CLK0` is needed by the driver (its comment calls bit 2 "auto-adjust") or is a clock output that the
initialization should leave off is a driver question; B3 keeps it `UNHEALTHY` until it is decided.

**Expected resets under the revised Q12** (from the step 3 records; no reset ran): applied without P-c, 170 of 170
boundaries, because the I226 B3 deviation is always present. With P-c as refined, a deviation that a reset re-creates
costs one reset per adapter and session; the others between 12 boundaries (only 5 + 7 tests introduce a deviation that
was not there before, if each reset removes it) and 155 (if resets remove nothing). Step 4 measures where reality lies.

**Known gaps, not repaired here.** The I210, I217 and
I219 headers define no TSAUXC enable field, so B3 on them rests on target times and the PHC only. B11 does not read the
driver registry (#461), B12 not the management connection (#562). Release on hardware is not observed.

### 7.8 Step 4 plan and acceptance criteria (approved 2026-12-31; implementation on `feat/593-step4-restoration`)

**State of the implementation (from master `7f74f34`):** steps 1 and 2 are implemented and checked offline:

- the offline part of the #587 testcases TC-ISOLATION-01 to -05; -03 to -05 each red first. A suffix names the part that one case of the script checks;
  `Registry.json` maps every ID to #587. This is offline verification only; the physical part is in the table below.

  | #587 testcase | Offline cases |
  |---|---|
  | TC-ISOLATION-01 | `TC-ISOLATION-01` (one init and cleanup per executable, no runner action between its cases, failed init visible) |
  | TC-ISOLATION-02 | `TC-ISOLATION-02`, `-02-SESSION` (session start read back from the session file) |
  | TC-ISOLATION-03 | `-03-DECISION`, `-03-SEQUENCE` (attempt and independent final), `-03-RESET` (reset sequence and its bounds) |
  | TC-ISOLATION-04 | `-04-OUTCOMES` (verdicts, exit codes, JUnit unchanged), `-04-PROCESS-TREE` (timeout, survivors, ownership) |
  | TC-ISOLATION-05 | `-05-RUNNER` (adapters, management, lock, handover), `-05-SESSION` (memory across the suites of a session) |

  Physical part of TC-ISOLATION-01 to -05: `tests/hardware/test_baseline_isolation.c` (section 11.1), which does not exist
  yet. Until it has run, no testcase of #587 is physically accepted.
- option A, `FinalState`, and the P-b repeat in the report projection;
- the reset sequence `Invoke-AvbAdapterResetSequence` (TC-ISOLATION-03-RESET): name, identity and HIL lock checked before
  anything is sent; disable and enable recorded apart in the `steps` of `recovery-attempt`, the enable always sent; one
  settle bound;
- the runner wiring (TC-ISOLATION-05-RUNNER, the runner's own functions in sandbox mode): `Invoke-AvbBaselineAdapterReset` only
  through that sequence, `Get-AvbBaselineConditions` (fail-closed management, lock, live operation, tree ended),
  `Set-AvbBaselineReferenceAfterRestoration` (attribution), `Invoke-AvbBaselineBoundary`;
- a reset that does not settle stops the remaining resets of the same boundary; each gets a `recovery-attempt` record
  with nothing sent and the reason (operator 2027-01-01; TC-ISOLATION-05-RUNNER (p)).

TEST-HILGATE-022 and -121 are changed for Q12 and option A. They run only in CI and passed in CI run 53278188003
(`9be0b3d`). `DriverDeploy.ps1` is loaded inside the boundary on real hardware only: the sandbox administers no
adapter, and six test fixtures copy only the runner's own libraries.

**Expected on real hardware, not yet observed:** the I226's B3 (`EN_CLK0`) is unhealthy from the session start. Where
the I226 is not a management interface, the first boundary resets it; if the reset brings `EN_CLK0` back, P-c suppresses
further resets for that part, and B4 (TAS left in TSN mode) is reset where it occurs. Each reset takes the adapter down
for its duration. On the development machine the I226 carries a default route, so the decision is `NOT_POSSIBLE` (P-d)
for it there and no reset of it happens.

**Before implementation:** PR #604 merged; the operator's approval of this design for step 4, including P-e and the
evidence list of P-b; Q9 (hardware fault injection, separate approval); the operator's comment on #583.

**Sequence, one branch from master:**

1. Offline, RED then GREEN: TC-ISOLATION-03-DECISION (decision per adapter from the table and P-a to P-d), TC-ISOLATION-03-SEQUENCE
   (`recovery-attempt` and an independent `baseline-final` for settled, not settled and timed-out resets, from injected
   helper results), TC-ISOLATION-04-OUTCOMES (dispatch, verdicts, exit codes and JUnit unchanged by any restoration). The CI
   sandbox case TEST-HILGATE-121 is extended: the disabled fake adapter is reset and `baseline-final` is `HEALTHY`.
2. Implementation in `Invoke-AvbBaselineBoundary`: the decision from the step 3 observation; for `REQUIRED`, one
   disable and enable of the affected adapter through `Invoke-AvbAdapterAdminChange` (#510, bounded, the only place with
   adapter cmdlets), the settle wait of section 7.5, then `Get-AvbHilState` again. The runner's start text "never enables,
   disables or rebinds an adapter" changes with it. Local and CI runner keep their own policies and share these functions;
   normal CI stays without hardware.
3. Hardware, Debug, targeted first (operator-approved operation): the deliberate deviation of Q9 on a non-management
   adapter, RED before the implementation (`REQUIRED`, no attempt) and GREEN after. Then HardwareUnit and
   HardwareIntegration in Debug to measure; Release after that.

**Effectiveness, measured from the records** (per predicate and adapter, never per model; E1 to E6 accepted by the operator 2026-12-31):

| # | Criterion | Target |
|---|---|---|
| E1 | Triggering: an attempt exactly where section 7.5 requires one, none elsewhere | 100 % and 0, checked from every journal |
| E2 | Independent verification: every attempt is followed by a `baseline-final` from a new observation | 100 % |
| E3 | Deliberate deviation of Q9: `HEALTHY` in `baseline-final` after the reset | Every run |
| E4 | Effectiveness per predicate: cleared / attempted, reported; a deviation the reset does not clear stays `UNHEALTHY` | Reported, no minimum; 0 % for one predicate means a capability-driven action is needed (S6) |
| E5 | No influence on test results: outcomes, case verdicts, exit codes and JUnit as without restoration | No difference (TC-ISOLATION-04-OUTCOMES; hardware: verdicts come only from test records) |
| E6 | A reset that does not settle: `settled` false, recorded, next test starts, no second attempt | Every occurrence |

**Runtime overhead** (T1 and T2 accepted 2026-12-31; T3 and T4 are performance targets: exceeding them requires an
investigation, never reduced coverage, skipped tests or relaxed acceptance criteria):

| # | Criterion | Proposed threshold |
|---|---|---|
| T1 | Duration of each reset (disable, enable, settle, observation) recorded; median and maximum reported per adapter | Always |
| T2 | One bound per reset (the helper's limit plus the settle limit); exceeding it is E6, never a hang | Always |
| T3 | Added time of observation and restoration per configuration, against the step 3 run (Unit 46 min, Integration 35 min) | At most 25 % (about 20 min) |
| T4 | One configuration's HIL job, both suites, stays below the job limit with margin | At most 240 of 300 min |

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

## 9. Interfaces to other requirements

This design supplies records and fields. Each requirement below keeps its own implementation, TEST issue and acceptance.
Nothing here activates a new acceptance rule.

### 9.1 CI/HIL traceability (#443, Milestone 4)

**Split with #578 AC6 (S4).** WP2 delivers the consolidation of one run: records of CI and HIL for the same revision and
run, missing legs explicit, preliminary until HIL has finished (TC-REPORT-05). #443 adds the requirement view: which
requirement counts as verified (#585). Without #443 no report says VERIFIED for a requirement.

- **Test case to TEST issue** (decision Q6). The Registry gets one optional field on the program record:

  ```json
  "traceability": { "testCases": [ { "id": "TC-TARGET-001", "testIssue": 199 },
                                   { "id": "TC-TARGET-015", "testIssue": 299 } ] }
  ```

  - Each case names exactly one TEST issue. An executable that covers several TEST issues simply has different values.
  - The list is on the program, not the invocation, so a case used by several invocations is written once. An invocation that
    runs only some cases lists their IDs in `testCaseIds`, without repeating the issue.
  - The requirement is not stored. It comes from the `Verifies` line of the TEST issue.
  - The reader rejects a duplicate ID in one program and an unknown ID in `testCaseIds` (implemented in WP2, check
    `reader-test-cases`). No program carries `testCases` yet; they are filled when a program is migrated (section 11.5).
  - `issueRefs` stays for defects and other links. It must not repeat a TEST issue that is in `testCases`.
  - 62 programs also carry free-text build properties (`Issue`, `Requirement`, `TestCases` as a plain count). No tool was found
    that reads them. They are removed when the program is migrated, after their content has been compared.
  - A case without a TEST issue has `"testIssue": null` and is reported as unmapped.
- **CI to HIL.** Results are combined only if the source revision and the configuration match, the HIL run's upstream run and
  attempt are the CI run and attempt, and the HIL run's staged driver is the installed one (section 6.5). Hardware-independent
  CI results carry no driver identity. Anything else is listed as ineligible with the reason.
- **Preliminary and final.** The CI-only report is marked preliminary. The final report follows the HIL result. A missing leg
  can never produce VERIFIED.
- **GitHub not readable (#386).** If the TEST issue of a case cannot be read, its requirement link is `UNKNOWN`, never
  verified.

### 9.2 Adapter priority and coverage (#444, Milestone 4, proposed)

#444 is a proposed requirement. Its body says the policy changes need explicit stakeholder approval. This design therefore
splits it:

| Part | Criteria | Proposed allocation | State |
|---|---|---|---|
| Per-adapter results | AC1 | WP2: identity and capabilities in every record, adapter view (section 6.3) | Same data as #578 AC3 |
| Unchanged test scope | AC2 | All components: no component reads a priority | Holds by design |
| Present hardware | AC6, first part | WP2: `hardware` record and a list of adapters found, per configuration | Shows what ran; does not judge |
| Priority policy | AC3, AC4, AC5, AC6 judgement, AC7 | Milestone 4, after #443, its own TEST issue and a policy decision | **Not active.** Today's rule stays: every required failure blocks |

**Operator statement, 2026-12-21**, on how the policy works:

| Situation | Result |
|---|---|
| High-priority adapter (for example I210) present, its test fails | CI red |
| High-priority adapter not present | That adapter family is reported **not verified**. CI is not red because of it |
| Low-priority adapter (for example I219) present, its test fails | The test keeps its verdict FAILED. CI is not red because of it |

- Coverage (AC6) is therefore a report, not a gate: the run lists each family as verified, failed or not verified.
  "Not verified" is visible and is never shown as passed, but it does not fail the run.
- A failing test is never changed to PASS or SKIP. Only its effect on the CI result depends on the priority (AC2, AC4).
- AC5 stays: provenance, deployment, restoration and evidence failures make CI red on any adapter.
- Today every required failure makes CI red, also on I219. The low-priority rule is a change. It becomes active with the
  #444 implementation in Milestone 4, not in WP2 to WP6. Until then the policy field in `run` names today's rule.
**Parameters in one Registry section** (operator decision, 2026-12-21). Adapters will be added and retired, and
priorities will move. The types and priorities are therefore data, kept in one place, `tests/Registry.json`, section
`adapterTypes`. Nothing else holds them: no workflow, script or test lists adapter models or priorities.

```json
"adapterTypes": {
  "priorityClasses": [ { "id": "P0", "failureMakesCiRed": true },
                       { "id": "P1", "failureMakesCiRed": false },
                       { "id": "P2", "failureMakesCiRed": false } ],
  "types": [ { "id": "I226", "priority": "P0", "devices": ["INTEL_DEV_I226_LM", "INTEL_DEV_I226_V", "INTEL_DEV_I226_IT"] },
             { "id": "I210", "priority": "P0", "devices": ["INTEL_DEV_I210_AT", "INTEL_DEV_I210_AT2"] },
             { "id": "I219", "priority": "P2", "devices": ["..."] } ]
}
```

The names and the device lists in the example are illustrative; the real values are set when the section is created.

- **Device IDs** are named by their symbol in `include/intel_pci_ids.h`, the existing single source. The reader resolves them
  and rejects an unknown symbol or a device listed under two types.
- **Initial content** from #444 comment 7215474575: P0 I226, I210; P1 I350, E610; P2 I217, I219. I225 and E810 are not in
  that list. By the #444 body an unclassified controller gets no implicit low priority, so they are treated like P0 until
  an entry is added. This is a reading of the body, not an operator statement.
- **New adapter:** a device found on the HIL host that no type lists is reported as unknown type and treated like P0. The
  report makes it visible, so an entry can be added.
- **Retired adapter:** its entry is removed. Git keeps the history; old runs keep the hash of the section they used.
- **Coverage report:** for each listed type, per configuration: verified, failed or not verified. A type without hardware
  on the host is not verified and does not make CI red.
- **Never for test selection.** Tests and the runner do not read this section to choose adapters or verdicts.
- **Registry contract** (implemented in WP2): the reader (#552, `AvbTestRegistry.ps1`) accepts the optional root section
  and checks its closed schema, unique class and type IDs, known priorities, device symbols and no device under two types.
  `Get-AvbAdapterTypes` resolves the symbols against `include/intel_pci_ids.h` and returns the section's SHA-256;
  `Get-AvbAdapterTypesDigest` returns the SHA-256 from the section alone - the run provenance uses it, so a run never depends
  on the device header (CI run 51137189500, TEST-VERDICT-008; TC-REPORT-05);
  `Get-AvbAdapterTypeOf` gives the type of one device ID. The priority classes are listed from highest to lowest; an
  unknown device is treated like the first class. `Update-AvbTestRegistry -AdapterTypes` writes the section. Checks:
  `reader-adapter-types`, `registry-adapter-types` and editor case E12 of `test_registry_json_completeness.ps1`.
- **Gaps in the device source:** `include/intel_pci_ids.h` defines no E610 device. The E610 type is therefore recorded with
  an empty device list; an E610 found on a host is reported as unknown type until its IDs are added to the header, which is
  a driver header change outside WP2. `INTEL_DEV_I211_AT` and the I225 symbols are in no type; they are unclassified.
- **CI effect:** reporting reads the section from WP2 on. The red or not-red effect per class takes effect with the #444
  implementation (Milestone 4). Until then every required failure stays red.
- P1 failures do not make CI red (operator decision S1, 2026-12-21).

### 9.3 DbgView and Driver Verifier (#530, #531)

Both requirements say their findings are advisory. In the records:

- One `diagnostic` record per capture or query, with state, reason and a file reference. It is never a case, never counted,
  and never changes a verdict, the exit code, the restoration result or the gate.
- `INCOMPLETE` is reported when the capture process ended early (#517). A finished process with a non-empty log is not
  enough.
- #531 publishes only allowlisted fields. The record holds those fields and the local path of any raw output; raw output
  never goes into the record or the uploaded evidence.

The capture, the queries and the workflow changes belong to #530 and #531, not to WP2 to WP6 (S3).

### 9.4 Release promotion (#535)

The release job publishes today without any HIL result (gap A14). #535 needs from this design:

- the run identity in each results document (revision, CI run and attempt, HIL run and attempt, configuration, driver SHA256
  and the deployment record), section 6.3;
- the final acceptance and the #543 gate result of that run, section 8.

How a gate result is required for a release is decision Q8. The promotion itself belongs to #535 (S3).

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
| missing | #444 | Proposed TEST-HIL-POLICY-001; offline entry point, physical multi-adapter evidence | Unit, Milestone 4 | TC-HIL-POLICY-01 to 06 |
| #588 (temporary) | #444, #581, #543, #443 | `tests/unit/ci/test_report_conformance.ps1`, until the own entry points exist (operator decisions D1, D3, F6 = B, 2026-12-23/24) | Unit | WP2 parts only, each under its own ID: TC-HIL-POLICY-01, 02, 05; TC-ISOLATION-IF-01 to 03 (#587); TC-CLEANUP-IF-01 (#586); TC-HIL-TRACE-IF-01, 03 (#585) |
| missing | #530 | Proposed TEST-HIL-DBGVIEW-001 | Unit, plus HIL evidence | TC-HIL-DBGVIEW-01 to 04 |
| missing | #531 | Proposed TEST-HIL-VERIFIER-001 | Unit, plus HIL evidence | TC-HIL-VERIFIER-01 to 04 |
| missing | #535 | Proposed TEST-HIL-RELEASE-001 | Unit, plus one real promotion | TC-HIL-RELEASE-01 to 04 |

The four missing TEST issues are drafted for the operator. Their numbers do not exist until they are created.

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
| Section 4.1 | Shared executor produces records and the report section, both policies | 4.1, 6.5 | TEST-LOCALSUITES-037 (offline fixture, no CI runner) |
| Section 4.1 | Local integration through `Run-Tests.ps1` | 4.1 | TEST-LOCALSUITES-041 (b), elevated, operator run |
| Section 4.1 | CI integration through `Run-Tests-CI.ps1` | 4.1 | CI run of the branch; not executed locally |
| #581 | AC1 ownership | 5 | TC-ISOLATION-01, 04 |
| #581 | AC2 fallback, AC4 simplest repair | 7.5, 7.6 | TC-ISOLATION-03, 05 |
| #581 | AC3 baseline | 7.1, 7.4 | TC-ISOLATION-02 |
| #581 | AC5 reporting, AC6 continuation | 5, 6.3 | TC-ISOLATION-04, TC-REPORT-02 |
| #581 | AC7 gate timing | 8 | TC-CLEANUP-03 |
| #581 | AC8 verification | 7.8, 10.3 | Offline parts of TC-ISOLATION-01 to 05 (7.8); the physical Debug and Release evidence is outstanding (note below) |
| #543 | AC1 to AC3: independent, attributed, functional restoration | 6.2, 6.3, 8 | TC-CLEANUP-01, 04 |
| #543 | AC4 timing, AC5 rules as clarified | 8 | TC-CLEANUP-02, 03 |
| #543 | AC6 consumers | 6.5 | TC-CLEANUP-05 |
| #543 | AC7 regression and hardware evidence | 10.3, 11 | TC-CLEANUP-01 to 05 |
| #458 | Classification never blocks | 5, 7.6 | TC-CLEANUP-04, TC-ISOLATION-04 |
| #443 | Exact attribution, eligible evidence | 9.1 | TC-HIL-TRACE-01 to 05 |
| #444 | AC1, AC2, AC6 reporting part | 6.3, 9.2 | TC-HIL-POLICY-01, 02, 05 (proposed) |
| #444 | AC3 to AC5, AC7 policy | 9.2, inactive | TC-HIL-POLICY-03, 04, 06 (proposed) |
| #530 | AC2, AC3 record and non-blocking rule | 6.3, 6.4, 9.3 | TC-HIL-DBGVIEW-02, 03 (proposed) |
| #531 | AC2 to AC4 record, non-blocking rule, allowlist | 6.3, 6.4, 9.3 | TC-HIL-VERIFIER-02 to 04 (proposed) |
| #535 | AC1, AC2, AC4 identity and acceptance inputs | 6.3, 8, 9.4 | TC-HIL-RELEASE-01, 02 (proposed) |

Every criterion of these requirements, with its class, is in `DES-C-TEST-011-allocation.csv`.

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
| Design approved | Version 1.1.0 approved on 2026-12-21, including S1 to S6. Version 1.0.0 was approved earlier the same day and reopened for the reconciliation in section 13 |
| Open decisions | Q3, Q5, Q8, Q9 and Q11 may stay open until WP3, Q10 until WP5 |
| DES-C issue | Still to be created |

WP2 step 1 was started after the first approval, on the local branch `feat/592-test-report-records`. It was
paused for the reconciliation and resumed after the approval of 1.1.0. The branch was PR #600, merged as `7402d2f` on 2026-12-26 (state in section 6.6).
The operator accepts merging it while the HIL pre-merge gate is red for reasons outside WP2 (decision D4, 2026-12-24); the
merge itself needs the operator's order. The index fallback of the first writer was replaced by
the NET_LUID rule of section 6.3 before the branch continued.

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
  **Status 2027-01-02:** #581 is closed on GitHub, but not verified. It was linked to PR #600 (WP2) and was closed by the
  merge of that PR (`7402d2f`, 2026-12-26 05:25 UTC), not by its criteria. AC8 (physical HardwareUnit and
  HardwareIntegration evidence, Debug and Release) is outstanding, and its TEST issue #587 is open. Reopening or closing is
  the operator's decision.
- **Not judged here:** whether a test checks the right prerequisites. That belongs to the test and shows in its case results.

## 12. Decisions

| # | Decision | State | Result or recommendation | Needed before |
|---|---|---|---|---|
| Q1 | Add read-only driver observation for missing states? | Direction given: track separately | Two driver issues: frame preemption (`FP_CONFIG` and the undocumented address) and a PTM query. #402 and #405 to #407 already cover CBS, VLAN, EEE and PFC | WP4 |
| Q2 | Create a DES-C issue for this design? | **Approved** | No DES-C issue or file with number 011 was found. Existing numbers end at 010 | WP2 |
| Q3 | May the runner reset the adapter that carries the management connection? | Open | Not at first. Report `NOT_POSSIBLE` and revisit with pilot data | WP3 |
| Q4 | Baseline unhealthy at one boundary, healthy later? | **Clarified** | The boundary stays FAILED (section 8) | – |
| Q5 | What is neutral for the timestamp control registers (B8) and for target-time values with the outputs off (B3)? | **Decided 2026-12-30** | Exact comparison with the session start for the specified registers; no mask, tolerance or exclusion (#501, #513). Unchanged values stay `NOT_VERIFIED` `NEUTRAL_UNDEFINED` (sections 6.3, 7.7) | – |
| Q6 | Store the link from case to TEST issue in the Registry? | **Approved** | One list per program (section 9) | – |
| Q7 | Exit code 0 when only the owned cleanup failed? | **Approved with conditions** | Conditions are in section 6.2 | – |
| Q8 | When does the gate block a merge? | Open | Visible and red from WP3 on. Required for merging only when it can become green; otherwise it would also block the pull requests that fix the defects | WP3 |
| Q9 | Which deviations may the hardware test create on purpose? | Open | Disabled adapter and PTP outputs first. Armed TAS only with separate approval, because of #328 | WP3 |
| Q10 | Who assigns IDs to programs without any? | Open | Proposed in each migration pull request, approved by review; no TEST issue is invented | WP5 |
| Q11 | Is a baseline state applicable if the driver cannot switch the feature on? | **Decided 2026-12-30** | Applicability from capabilities, the actual driver implementation and the observation interfaces that exist. Missing readback is never unhealthy. A missing capability bit for a feature that has no defined bit is no proof of non-support: such a predicate stays applicability `UNKNOWN` (B6, B10). Original recommendation: not applicable only with two proofs (`NOT_IMPLEMENTED` and no raw register write in Release) | – |
| R1 | When is a baseline predicate required? | **Decided 2026-12-30** | Every applicable predicate after every hardware invocation, independent of the safety class; `UNKNOWN` requiredness is counted like `YES` | – |
| Q12 | Reset for a state that no query can return? | **Revised by the operator 2026-12-31** | Per section 7.5: only `UNHEALTHY` and evidenced recoverable observation failures lead to one bounded adapter reset; missing readback never does and stays `NOT_VERIFIED`; eligibility apart from health. P-a, P-b, P-c and P-e decided; P-d decided pending Q3 | Step 4 |

Scope decisions from the reconciliation (section 13). The operator approved the design with these recommendations and decided S1 on 2026-12-21.

| # | Decision | State | Recommendation | Needed before |
|---|---|---|---|---|
| S1 | Value of `failureMakesCiRed` for P1 (I350, E610) in `adapterTypes` | **Decided 2026-12-21:** `false`, a P1 failure does not make CI red | A data value; can change later without code | #444 policy |
| S2 | Split #444: `adapterTypes` section, per-adapter results and coverage report (AC1, AC2, AC6, AC7) in WP2; the CI effect per class with the #444 implementation in Milestone 4 | **Approved with the design, 2026-12-21** | Approve. Nothing is excluded; until then every required failure stays red | WP2 |
| S3 | Owner of #530, #531 and #535, which no work package names | **Approved with the design, 2026-12-21** | Their own issue branches: #530 and #531 after WP2, #535 after WP3. They stay in Milestone 3 | WP2 |
| S4 | #578 AC6 in WP2; the per-requirement verdict of #443 in Milestone 4 | **Approved with the design, 2026-12-21** | Approve; it follows the wording of #578 AC6 | WP2 |
| S5 | Leave #569 (deployment scenarios) outside this design; the records only refer to the deployment record | **Approved with the design, 2026-12-21** | Approve; it belongs to #442 and #568 | – |
| S6 | Q12 versus #581 AC4: further capability-based actions if one reset does not restore everything | **Approved with the design, 2026-12-21** | Keep Q12 now. If the pilot shows a state that a reset does not restore, decide then; the gate shows it as FAILED meanwhile | WP3 |

Decisions during WP2 (operator, 2026-12-23 to 2026-12-26).

| # | Decision | State | Result | Section |
|---|---|---|---|---|
| D1 (WP2 plan) | Home of the #444 reporting cases while TEST-HIL-POLICY-001 does not exist | **Decided 2026-12-23** | Temporarily cases of #588 | 10.1 |
| D2 (WP2 plan) | Capabilities if no read-only query returns them | **Approved 2026-12-23**, not needed | `GET_ADAPTER_IDENTITY` returns them | 6.6 |
| D3 (WP2 plan) | Which #586/#587/#585 cases belong to WP2 | **Approved 2026-12-23** | One schema/collector case per record kind; TC-HIL-TRACE-01 and 03 interface parts | 6.6, 10.1 |
| D4 (WP2 plan) | Merge WP2 while the HIL pre-merge gate is red for reasons outside WP2 | **Accepted 2026-12-24** | Merge still only on the operator's order | 11.1 |
| AC2 (#533) | A historical log without a recognised result | **Decided 2026-12-23: B** | One error `(no recognized result)` | 6.6 |
| P4 | A program without a verdict line in the canonical report | **Decided 2026-12-24: B** | One skipped `(no recognized result)` with the exit code | 6.6 |
| F6 | Entry point of the interface cases | **Decided 2026-12-24: B** | Temporarily cases of #588, own IDs | 10.1 |
| Option A | An adapter disabled or unbound at the session start | **Decided 2026-12-31** | Never enabled or bound by the runner; B1/B2 stay `UNHEALTHY`, decision `NOT_POSSIBLE` with the reason; disabled during the tests stays eligible; a reset is not assumed to rebind | 7.5 |
| Attribution | State changed by a runner reset and the next test's post-test check | **Decided 2026-12-31** | The post-restoration observation is the next comparison reference; the session start stays unchanged | 7.5 |
| W2 | A failed driver health check in the report section | **Decided 2026-12-26: A** | Executor record `health` in the journal of the test it followed; one error test case there, functional verdicts unchanged; converter JUnit keeps the record's `<failure>` | 6.3, 6.6 |

## 13. Scope allocation

Operator order of 2026-12-21: allocate every relevant open issue of Milestones 2, 3 and 4 before WP1 is complete.

**Method.** All 58 open issues of the three milestones were read with all their comments, from the GitHub API on
2026-12-21. Each issue has one row in `DES-C-TEST-011-allocation.csv`. The nine requirements that govern or touch this
design (#443, #444, #530, #531, #535, #543, #562, #578, #581) also have one row per acceptance criterion. Every row names
its class, requirement, design section, work package, verification, gap and open decision. A script checked that all 58
issues and all criteria are present, that every issue number exists, and that every named section and decision exists in
this document.

| Class | Issues |
|---|---|
| Directly implemented | #495, #533, #543, #578, #579, #580, #581, #582, #583, #591, #592, #593 |
| Interface dependency | #386, #443, #444, #480, #517, #530, #531, #535, #562, #564, #566 |
| Migration dependency | #473, #488, #557, #558, #559, #594, #595 |
| Regression verification | #584, #585, #586, #587, #588, #596 |
| Independently managed defect | #401, #408, #409, #410, #411, #425, #452, #453, #455, #461, #464, #466, #476, #499, #501, #512, #513, #556, #573 |
| Explicitly excluded scope | #569 (S5), #589 and #590 (operator decisions) |

Some criteria have a different class from their issue; for example #444 AC1 is directly implemented, while #444 as a whole
is an interface dependency.

**Not allocated before this reconciliation.** Design 1.0.0 and the work package issues #591 to #596 did not name #444,
#530, #531, #535, #569 or any of the defects. Five requirement criteria were not met by design 1.0.0 and are corrected now:
#578 AC2 (units, limits, Win32 errors), #578 AC3 (index used as identity), #578 AC4 (phase durations), #578 AC5 (adapter
view), #444 AC1 (capabilities per adapter).

**Missing lifecycle artifacts.**

| Artifact | For | State |
|---|---|---|
| TEST issue | #444, #530, #531, #535 | None exists. Drafts are prepared for the operator |
| Policy or architecture decision | #444 | None. Needed before AC3 to AC7 can be activated |
| Architecture | #530, #531, #535 | None traces to them; their bodies ask to reuse existing mechanisms |
| DES-C issue | This design | Approved as Q2, not yet created |
| `Verified by` in the requirement body | #443, #543, #562, #578, #581 | Given only in comments, because the bodies must stay unchanged |
| TEST issue | #569 | None; outside this design (S5) |
| Labels | #566 | Open, but labelled `status:closed` |

**Preserved.** No criterion was removed or weakened. The dated operator clarifications used here are: #543 comment
7886408037, #583 comment 7886427975, #480 comment 7144120390, #444 comment 7215474575, #562 comments of 2026-12-17 to
2026-12-21, and the decisions Q2, Q4, Q6, Q7 and Q12 of 2026-12-21.

**Operator approval, 2026-12-21.** S1: P1 failures do not make CI red. S2: the CI effect per priority class comes with the
#444 implementation. S3: #530, #531 and #535 get their own branches. S4: #578 AC6 and #443 are split. S5: #569 is outside
this design. S6: Q12 stays; a state that a reset does not restore is decided when the pilot shows one.

## 14. Acceptance of this design

Exit criteria of #591 and where they are met:

| Criterion | Section | State |
|---|---|---|
| Inventory, reuse and gaps | 3, CSV | Reconciled with recorded output for 163 programs; preliminary for the other 40 |
| Conflicting definitions reconciled | 2 | Done |
| Schema, versioning and interfaces | 6 | Specified and approved |
| Lifecycle, fallback, ownership, interruptions | 5, 7 | Specified; reset effect measured only for TAS |
| Gate and #443 interface | 8, 9 | Specified |
| TEST mapping | 10 | Specified; #589 kept separate |
| Matrix, pilot, TDD plan, missing prerequisites | 7, 10.3, 11, CSV | Specified; driver prerequisites identified, issues to be created |
| Scope and traceability reconciliation (operator order 2026-12-21) | 13, allocation CSV | All 58 issues allocated; S1 to S6 decided |
| Operator approval | 12 | Version 1.1.0 approved 2026-12-21. Decisions Q3, Q5 and Q8 to Q11 stay open for WP3 and WP5 |
| WP2 deviations | 6.6 | Baseline problems apart, reason for every recovery decision, coverage gap as `<failure>` in the converter's JUnit: approved 2026-12-25; health check the same way: approved 2026-12-26 (W2, option A) |

No hardware test, driver build or HIL run was made for this design. The only executions were offline runs of the JUnit converter on synthetic and
recorded logs, and a read of Windows device properties.
