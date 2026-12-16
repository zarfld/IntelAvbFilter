---
name: run-tests
description: "Use when running, executing, or invoking any IntelAvbFilter test, suite or test runner (Run-Tests-CI.ps1, Run-Tests-Elevated.ps1, Run-Tests.ps1, LocalSuites.ps1, Build-Tests.ps1), or any .exe under build/tools/; also when reading, interpreting, or claiming test results. Testing semantics and verdict rules live in intelavbfilter-testing."
---

# Running Tests in IntelAvbFilter

Invocation mechanics only. What a verdict **means**, which tests apply, multi-adapter rules, restoration and evidence requirements are defined by the canonical contract [`intelavbfilter-testing`](../intelavbfilter-testing/SKILL.md). Every parameter below exists in the script's current `param()` block — re-check the script before using anything not listed here.

## Hard rules

- **Never run a test `.exe` directly** from `build\tools\avb_test\x64\<Config>\`. That bypasses build provenance, the HIL safety registry, adapter baseline, post-test state check, timeouts and logging. (What an executable must do when started without arguments is a property of the executable, defined in [`intelavbfilter-testing`](../intelavbfilter-testing/SKILL.md) C.3. It is not a way to run tests.)
- **Manual local runs go through `Run-Tests-Elevated.ps1` → `Run-Tests.ps1`** and the shared executor `tools/lib/AvbTestExecution.ps1`. `Run-Tests-CI.ps1` is the CI entry point. Locally only the operator scripts `LocalSuites.ps1` and `FullSuite.ps1` still call it (with `-LocalDiagnostic`; for FullSuite its offline suites).
- Every selection resolves through `tests/Registry.json` (shared reader `tools/lib/AvbTestRegistry.ps1`). A program or argument form that is not registered fails closed (`BLOCKED(UNREGISTERED)`) and never starts. Register it first ([`intelavbfilter-testing`](../intelavbfilter-testing/SKILL.md) C.2).
- **Never claim a result without reading the results document or log** produced by this run.
- **Hardware execution, driver install/reinstall and anything elevated are run by Q** unless Q has explicitly authorized you. Give the exact command, prerequisites, expected mutations, stop conditions and evidence paths; wait for the output.

## Execution paths

| Context | Entry point | Hardware | Gates applied |
|---|---|---|---|
| GitHub-hosted CI (`ci-standards-compliance.yml`, `windows-latest`, Debug + Release) | `Run-Tests-CI.ps1 -Suite Unit` / `-Suite Integration` | none — hardware-independent tests only | build provenance, verdict contract |
| Self-hosted HIL CI (`hil.yml`, `[self-hosted, Windows, i226]`, `hil-debug` then `hil-release`) | `Run-Tests-CI.ps1 -Suite HardwareUnit / HardwareIntegration` (the only hardware suites, Q 2026-11-03) after authorized deployment of the staged driver package | real NICs + deployed driver | provenance, deployment identity, safety registry, baseline/state check, earlier-suite evidence (`-PriorResultsDir`: reported, never a veto; a process it names counts only while running now, #458) |
| Local complete run, Debug **and** Release | `tools\archive\deprecated\LocalSuites.ps1` (elevated; builds, reinstalls driver, preflight, four suites per configuration) | real NICs | `Run-Tests-CI.ps1 -LocalDiagnostic`: safety gates as HIL CI, build provenance reported per item but not enforced; evidence class `LOCAL_DIAGNOSTIC` |
| Local suite or single entry | `Run-Tests-Elevated.ps1 -Suite <suite> [-TestName '<entry>']` → `Run-Tests.ps1 -Suite` → shared executor | real NICs for `Hardware*` suites | the HIL gates of the shared executor; build provenance reported per item, not enforced (`LOCAL_DIAGNOSTIC`); no enforced timeout |
| Local single program or invocation | `Run-Tests-Elevated.ps1 -TestName <program or runnerKey>` → `Run-Tests.ps1 -TestExecutable` → its registered invocation(s), including `HardwareManualExecution` ones | as registered | same as above; unregistered programs and argument forms fail closed |

`Run-Tests-CI.ps1` is **not** "hardware-independent only": `-Suite Unit/Integration/All` are; the four `Hardware*` suites are the HIL gates.

## Parameters (verified against the scripts)

`tools/test/Run-Tests-CI.ps1` — runs unattended; for `Hardware*` suites start it from an elevated shell.

| Parameter | Notes |
|---|---|
| `-Configuration Debug\|Release` | default `Debug` |
| `-Suite Unit\|Integration\|All\|HardwareUnit\|HardwareIntegration` | default `Unit`. Both hardware suites are mandatory verification: missing binary = `FAILED(BUILD)`, driver lost = `FAILED(INFRA)`, exit 2 = `FAILED(SKIP_ONLY)` |
| `-Tests <entry>[,...]` | overrides the suite list; names **without** `.exe`; an entry may carry args, e.g. `'test_ptp_phc_stability --case UT-CORR-005'` |
| `-TestTimeoutSeconds <n>` | CI watchdog per test process. Default 0 = the suite's `suites[].defaultTimeoutSeconds` in `tests/Registry.json`. An entry's `executionPolicy.fixedTimeoutSeconds` or `perAdapterTimeout` × enumerated adapters raises it, never lowers it ([`intelavbfilter-testing`](../intelavbfilter-testing/SKILL.md) F) |
| `-ResultsJson <path>` | machine-readable results (`avb-runner-results/1`); default `logs\results-<Suite>-<Config>-<timestamp>.json` |
| `-PriorResultsDir <dir>` | earlier results documents of the same run or job: reported as evidence, never a veto (#458); a process they name (survivor of a timed-out tree, an earlier runner) is a conflict for non-ReadOnly entries only while it is running now |
| `-HilLockWaitSeconds <n>` | attended runs only; default 60 |
| `-FailFast` | stops after the first failure — **not** for gate or completeness evidence |
| `-LogsDir` | sandbox/self-test use only; ordinary HIL runs must not pass it |
| `-LocalDiagnostic` | manual local runs: existing binaries run even if built from another revision / changed sources / not in the manifest; provenance recorded per item, evidence `LOCAL_DIAGNOSTIC`. **Default outside CI** (no `GITHUB_ACTIONS=true`, no `AVB_HIL_EXPECTED_REVISION`), so a direct call is never blocked by provenance. Refused (exit 1, nothing runs) under CI |
| `-EnforceProvenance` | strict local provenance outside CI (clean committed revision = HEAD, or the local build-input digest; otherwise `BLOCKED(PROVENANCE)`). Under CI provenance is always enforced. Refused together with `-LocalDiagnostic` |
| `-CaptureDbgView` | rejected on purpose; use `Run-Tests-Elevated.ps1 -CaptureDbgView` |

`tools/test/Run-Tests-Elevated.ps1` — local wrapper; elevates via UAC, transcript to `logs\`, caller terminal shows almost nothing.

| Parameter | Notes |
|---|---|
| `-Suite <suite>` | a suite of `tests/Registry.json` (HardwareUnit, HardwareIntegration, Unit, ...; an undeclared suite fails closed, nothing runs): runs `Run-Tests.ps1 -Suite` (shared executor `tools/lib/AvbTestExecution.ps1`, `LOCAL_DIAGNOSTIC`, all gates): with `-TestName` that one entry, without it every registered entry of the suite. Every selection of the wrapper runs through `Run-Tests.ps1`; `Run-Tests-CI.ps1` is the CI entry point only (#486) |
| `-TestName <entry>` | with `-Suite`: the runner entry; without: the program or registered invocation through `Run-Tests.ps1` (`.exe` appended if missing, except for `.ps1` names and `ps1:<path> [args]` script keys, which include `.py` scripts). A program named without arguments runs all its registered invocations, each once (#473). This is runner-side selection and no evidence of the executable's own no-argument behaviour (#488) |
| `-TestArgs <args>` | appended to the entry |
| `-Configuration Debug\|Release` | default `Debug` |
| `-ResultsJson <path>` | with `-Suite` only |
| `-PriorResultsDir <dir>` | with `-Suite` only: earlier results documents of the same run, reported as evidence by the runner, never a veto (#458) |
| `-CaptureDbgView` | DebugView kernel capture; the test does not run if the capture cannot be confirmed |
| `-TimeoutSeconds <n>` | not given (default): no time limit - the wrapper waits for the end of `Run-Tests.ps1`, and registry budgets never end a local test (reported, not enforced); abort manually if needed. Given with n > 0: one deadline for the whole call, counted from the start of the wait and never restarted between tests; expiry terminates and verifies the elevated process tree, reports TIMEOUT (exit 1) and still stops and evaluates a DbgView capture. Given with n <= 0: no deadline (Q 2026-12-10, #486) |
| `-LogFile <path>` | default `logs\<TestName>_<timestamp>.log` |
| `-Full` | legacy `Run-Tests.ps1 -Full` (no HIL gates) |

`tools/archive/deprecated/LocalSuites.ps1` — despite the folder name, the current operator-driven complete local run: `-Configurations Debug,Release` (default both), `-NoReproduce`, `-ReportDir`.

`tools/archive/deprecated/FullSuite.ps1` — operator script, no parameters: per configuration build driver + tests, reinstall, then `Unit`, `Integration` (`Run-Tests-CI.ps1`; they run even when the driver build failed) and the two hardware suites HardwareUnit, HardwareIntegration (`Run-Tests-Elevated.ps1 -Suite <suite> -CaptureDbgView`, whole suite), chained through `-PriorResultsDir logs\FullSuite_<timestamp>`; summary from the results documents. Then, per configuration, the operator's authoritative per-program loop: every built `*.exe` through `Run-Tests-Elevated.ps1 -TestName <exe> -CaptureDbgView` (per-test elevation and DebugView; same runner gates), except `test_s3_sleep_wake` and `test_vv_corr_001_stability` until their infrastructure exists. Hardware* suites are NOT_EXECUTED (reported, nonpassing) for a configuration whose driver build or installation failed; the next configuration still runs, and the per-program loop's exit codes are part of the summary (#458).

`tools/build/Build-Tests.ps1` — `-Configuration`, `-TestName <target>`, `-ShowDetails`, `-BuildDiagnosticTools`, `-RequireDriverSha256`, `-Suite <suite>` (builds the targets of that registry suite), `-ListOnly` (prints the selection and exits before compiling), `-RegistryPath` (only with `-ListOnly`, offline selection tests). Its targets come from `tests/Registry.json` through the shared reader. It keeps no target list of its own.

`tools/test/Run-Tests.ps1` (local executor) — `-Configuration`, `-Quick`, `-Full`, `-SkipHardwareCheck`, `-CollectLogs`, `-TestExecutable`, `-TestArgs`, `-HardwareOnly`, `-SecureBootCheck`, `-Suite`, `-ResultsJson`, `-PriorResultsDir`. It selects through the registry reader and runs every entry through the shared executor `tools/lib/AvbTestExecution.ps1` (`LOCAL_DIAGNOSTIC`, all gates; the process start is `Invoke-AvbTestProcess`), never through `Run-Tests-CI.ps1`. It waits for the real end of every test process: a registry budget is reported, never enforced (Q 2026-12-10, #486).

## Commands

Offline suite (no driver needed; Q runs it, UAC prompt):

```powershell
.\tools\build\Build-Tests.ps1 -Configuration Debug
.\tools\test\Run-Tests-Elevated.ps1 -Configuration Debug -Suite Unit -CaptureDbgView
```

CI runs the same suite through `Run-Tests-CI.ps1 -Suite Unit` (ci-standards-compliance.yml); do not start that script locally.

Single hardware entry through the gates (Q runs it; UAC prompt):

```powershell
.\tools\build\Build-Tests.ps1 -Configuration Debug -TestName test_ptp_phc_stability
.\tools\test\Run-Tests-Elevated.ps1 -Configuration Debug -Suite HardwareIntegration -TestName 'test_ptp_phc_stability' -ResultsJson .\logs\results-single.json -CaptureDbgView
```

Complete Debug and Release HIL run (Q runs it from an elevated shell at the repository root; reinstalls the driver per configuration):

```powershell
.\tools\archive\deprecated\LocalSuites.ps1 *>&1 | Tee-Object -FilePath ".\logs\FullSuite_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
```

## Reading results

1. Prefer the **results document** (`-ResultsJson` / `results-*.json`, LocalSuites report in `logs\LocalSuites_<timestamp>\`): top level `schema`, `evidenceClass`, `overall`, `exitCode`, `counts`, `adapters`, `cleanupIncidents`, `records[]`; per record `verdict`, `executed`, `exitCode`, `artifactSha256`, `safetyClass`, `targetDid`, `logPath`, and per-testcase `testcases[]` with adapter index/DID.
2. Otherwise read the transcript/log in `logs\`; testcase lines are `[VERDICT] TC-ID/adapter:N: …` (tags parsed by `tools/lib/TestVerdict.ps1`).
3. State counts for **every** verdict category (PASSED, FAILED, FAILED(TIMEOUT), INFRA_FAILURE, CLEANUP_FAILED, INCONCLUSIVE(_RESTORATION), INCOMPLETE, BLOCKED(SAFETY/PROVENANCE), COVERAGE-GAP, SKIPPED) and the overall verdict (`PASSED`, `FAILED`, `INCOMPLETE`, `NOT_VERIFIED`, `NO_TESTS`).
4. Exit code 0 alone proves nothing; an `INCOMPLETE` or `NOT_VERIFIED` hardware suite is non-passing.

```powershell
$r = Get-ChildItem .\logs -Filter 'results-*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$doc = Get-Content $r.FullName -Raw | ConvertFrom-Json
$doc.overall; $doc.evidenceClass; $doc.counts
$doc.records | Select-Object name, verdict, executed, exitCode, targetDid, logPath
```

If a document's shape differs from this (schema change), trust the document and say so.

## Driver identity before hardware runs

Hardware results count only for the driver build under test. Before claiming anything, establish installed == intended driver SHA256 (`tools\test\Test-DriverPreFlight.ps1`; HIL CI: `hil-run-identity.json`). `Get-Service IntelAvbFilter` = Running or a file timestamp is **not** identity evidence. Driver (re)installation (`tools\setup\Install-Driver-Elevated.ps1`) is an elevated, state-changing action — Q runs it.

## Failure triage

For each non-passing row: exact message, testcase + adapter, configuration, classification (driver defect / test defect / infrastructure / provenance / safety block / coverage gap), and whether restoration was verified. Never "most tests pass" — cite numbers and the artifact you read.
