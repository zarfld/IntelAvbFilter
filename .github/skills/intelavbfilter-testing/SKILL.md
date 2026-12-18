---
name: intelavbfilter-testing
description: >-
  Canonical IntelAvbFilter testing and TDD-HIL contract. Use for any task that
  creates, modifies, reviews, builds, runs, debugs or interprets tests; TDD and
  bugfix verification; HIL and CI test gates (hil.yml, Run-Tests-CI.ps1 suites);
  adding, changing or removing a test, invocation variant or suite membership
  (tests/Registry.json); driver regression testing; test runners, timeouts and exit codes; adapter
  discovery and multi-adapter execution; hardware capabilities and
  NOT_SUPPORTED / NOT_IMPLEMENTED verdicts; test failures and coverage gaps;
  hardware-state baseline, cleanup and restoration; Debug/Release suite
  completeness; and any claim of RED, GREEN or verification evidence.
user-invocable: true
disable-model-invocation: false
---

# IntelAvbFilter Testing and TDD-HIL Contract (canonical)

This file is the **single normative cross-agent testing contract** for IntelAvbFilter.

| Consumer | How it reaches this file |
|---|---|
| GitHub Copilot | discovers `.github/skills/intelavbfilter-testing/` directly; `AGENTS.md`, `.github/copilot-instructions.md` §6 and `.github/instructions/tests.instructions.md` route here |
| Claude Code | `.claude/skills/intelavbfilter-testing/SKILL.md` (thin loader, no rules of its own) reads and applies this file; root `claude.md` imports `AGENTS.md` and requires the skill |

Companion files in this directory:

- [`reference.md`](./reference.md) — **HISTORICAL, non-normative.** Preserved previous skill text. Its adapter-specific binaries, runner commands and "CI has no hardware" statements are superseded by this file and by [`run-tests`](../run-tests/SKILL.md).
- [`scenarios.md`](./scenarios.md) — activation and behaviour scenarios for reviewing this contract. They are review aids, not evidence that the contract works.

**Guidance is not enforcement.** This contract tells an agent what to do. Only the executable anchors named below (runner gates, offline tests, CI) enforce anything, and only for what they actually check. Never report a rule as enforced because it is written here.

## 0. Authority and precedence

1. Accepted requirements in GitHub Issues (lifecycle SSOT) and Q's recorded decisions.
2. This contract.
3. The executable contracts it names — they define *current* behaviour and the canonical vocabulary:
   - verdicts: [`docs/testing/test-verdict-contract.md`](../../../docs/testing/test-verdict-contract.md), `tests/common/avb_verdict.h`, `tools/lib/TestVerdict.ps1`, runner statuses `ConvertTo-AvbRunnerVerdict` and overall `Get-AvbRunOverall` in `tools/test/Run-Tests-CI.ps1`;
   - test registration: `tests/Registry.json` is the **only authored registration source** (#486, ADR #552) — build targets, programs, invocation variants with their argument vectors, suite and set memberships, coverage-gap / attended-only reasons, safety classes, per-test timeouts, artifact classifications and source accounting. Every consumer reads it only through the shared reader `tools/lib/AvbTestRegistry.ps1`: `tools/build/Build-Tests.ps1` (build selection), `tools/test/Run-Tests-CI.ps1` (CI entry point), `tools/test/Run-Tests.ps1` (local entry point; `Run-Tests-Elevated.ps1` starts only this one and evaluates no Run-Tests-CI.ps1 code), the shared executor `tools/lib/AvbTestExecution.ps1` and the offline checks. See C for the model and the workflow. No hazard-hold table: a hold blocks tests and hides the failure, Q 2026-11-22;
   - traceability syntax: current issue templates, CI validators and the `lifecycle-traceability` skill.
4. Historical material (`reference.md`, dated analyses under `tools/test/*.md`, generated inventories) — never normative.

Executable behaviour that contradicts an accepted requirement is a **defect to report**, not the authority. On any conflict: name both sources, state which one you follow and why, and ask Q when the choice is not already decided.

## Routing

| Need | Skill / file |
|---|---|
| Exact runner invocation, parameters, logs | [`run-tests`](../run-tests/SKILL.md) |
| TDD cycle mechanics | [`test-driven-development`](../test-driven-development/SKILL.md) |
| Completion / GREEN claims | [`verification-before-completion`](../verification-before-completion/SKILL.md) |
| Issue / TEST relationship syntax | [`lifecycle-traceability`](../lifecycle-traceability/SKILL.md) |
| Cross-phase V&V artifact planning | [`testing-lifecycle-guidance`](../testing-lifecycle-guidance/SKILL.md) |
| Register constants / magic numbers | [`ssot-and-magic-numbers`](../ssot-and-magic-numbers/SKILL.md) |
| Kernel log capture | [`DbgView`](../DbgView/SKILL.md) |

## A. Dynamic adapter discovery

- Discover **all** supported adapters at run time: tests through `IOCTL_AVB_ENUM_ADAPTERS` / `AvbEnumerateAdapters()` (`tests/common/avb_test_common.h`); the runner through `Get-AvbHilSupportedDids` (derived from `AvbGetIntelDeviceType()` + `include/intel_pci_ids.h`).
- Execute every applicable testcase on **every** adapter that advertises the required capability. Never hard-code expected DIDs, models, adapter counts, adapter indices or machine-specific target lists — not in tests, runners, workflows or evidence expectations.
- Applicability, expected behaviour, setup, assertions and cleanup are never chosen by VID, DID, model, name or family. Call the generic interface; the driver/HAL decides support. Device knowledge lives in the driver/HAL and in capability verification, not in tests.
- Adapter identity is allowed **only** for targeting, correlation and reporting (`AVB_HIL_TARGET_DID`, `/adapter:N`, `did=0x…`).
- Hardware selection is capability-based and decided at run time, never registered: `tests/Registry.json` holds no DIDs, adapter counts, adapter lists or model-specific variants. The executor takes the supported set from `Get-AvbHilSupportedDids` and runs a `Mutating:Target` invocation once per supported, enabled adapter (`AVB_HIL_TARGET_DID`). It runs every other class once with the test's own enumeration. The test decides applicability per adapter from the capability the driver reports (B).
- Adapters with identical DIDs must be distinguished by a unique, verified PnP instance / PCI location or another independently verified mapping. Until that exists, the runner reports `TC-INFRA-ADAPTER-003` **BLOCKED** — that is missing coverage, never "not applicable".
- Prove that iterations hit **different** adapter instances (distinct identity in each per-adapter line, or per-adapter state evidence). Re-opening the same bound/default adapter N times is one adapter tested N times.
- Hex identifiers are parsed once, at the infrastructure boundary, by `ConvertTo-AvbDid` (Run-Tests-CI.ps1). An unquoted `0x125B` arrives in PowerShell as the integer 4699 and must not be re-read as hex text. Any new parsing path needs a regression test (precedent: `tests/unit/ci/test_hil_baseline_evidence.ps1`).
- An incorrectly advertised capability is a **defect** (`FAIL`), never a reason to remove coverage.

## B. Verdict correctness

Use the repository taxonomy exactly; do not invent parallel schemes. Mapping of this contract's terms:

| Situation | Canonical verdict | Gate effect |
|---|---|---|
| Capability for **that operation** evidenced absent, driver returns `STATUS_NOT_SUPPORTED` | `SKIP_UNSUPPORTED` (per adapter, with evidence) | green for that adapter |
| Capability advertised/present but operation fails, wrong payload, or `NOT_SUPPORTED` | `FAIL` | red |
| Capability not determinable from an authoritative per-operation contract | `INCONCLUSIVE` | red (mandatory) |
| Driver returns `STATUS_NOT_IMPLEMENTED` | `SKIP_NOT_IMPLEMENTED` → runner `INCOMPLETE` | non-passing; implementation gap stays visible |
| Unmet prerequisite / unsafe precondition | `BLOCKED` / `FAILED_SETUP` | red |
| Missing executable, deployment, permissions, driver interface, runner error | `INFRA_FAILURE`, `FAILED(BUILD)`, `BLOCKED(PROVENANCE)` | red — **never** hardware unsupported |
| Timeout | `FAILED(TIMEOUT)` | red; verify process termination and affected hardware state |
| Cleanup failed / restoration unverifiable | `CLEANUP_FAILED` / `INCONCLUSIVE_RESTORATION` | red; subsequent tests establish their own prerequisites |
| Required test not executed | `COVERAGE-GAP` (`TC-HIL-COVERAGE-GAP-001`) | suite `INCOMPLETE` |
| Hardware suite with zero passes | overall `NOT_VERIFIED` | non-passing |

- `SKIP` without suffix is only a runtime not-applicable (e.g. link down), never a capability claim.
- `GetLastError()` is lossy for `METHOD_BUFFERED` errors; verdicts that depend on the exact status capture the raw NTSTATUS (`avb_verdict.h`).
- Every per-adapter failure propagates to the binary exit code, the suite verdict and the overall verdict. Mixed adapter results are never collapsed into success.
- Timeout, unresolved cleanup, inconclusive evidence and non-execution never satisfy a mandatory gate.

## C. Complete test inventory

### C.1 What is registered, and what is not

| Concept | Where it lives | Authored? |
|---|---|---|
| Build target (source, extra sources, includes, libraries, output, disabled reason) | `programs[].build.targets[]` of an `executable` program | yes, registry |
| Executable / script identity | `programs[]`: `executable` (`artifact.fileName`, `artifact.classification`) or `script` (`.ps1` started through `powershell.exe -File`, `.py` through `python.exe -B -X utf8`) | yes, registry |
| Invocation variant (a mode, case selection or other selectable argument form) | `programs[].invocations[]`: `runnerKey` = program + exact `arguments[]`; one record per distinct argument vector | yes, registry |
| Suite membership | `invocations[].suiteMemberships[]` (`suiteId`, `disposition` `scheduled` / `coverage-gap` / `attended-only` with its reason, `order`). One invocation may belong to several suites; it is declared once and listed in each suite | yes, registry |
| Selection sets of `Run-Tests.ps1` | `invocations[].informationalMemberships[]` (`setId` `Quick`, `HardwareOnly`, `StaticVerification`, `HardwareDependentTests`) | yes, registry |
| Execution policy | `invocations[].executionPolicy` (`safetyClass`, `fixedTimeoutSeconds`, `perAdapterTimeout`); suite defaults in `suites[]` (`defaultTimeoutSeconds`, `fullRunOrder`, `derivedFrom`, `budgetReservePercent`) | yes, registry |
| Test parameter (an iteration count or stimulus duration the test may vary) | `testParameters[]` (`name`, `value`, `minimum` / `maximum`, `unit` `count` / `ms` / `s`, `override`, `budget`, `reason`) on the record of the file that reads it: the `program-source` record of a C/C++ source or shared header, or the `script` record of a registered PowerShell script. `Build-Tests.ps1` generates `build\generated\test-params\<stem>_params.h` with `AVB_PARAM_<NAME>` for every record in the program's compiled closure (its sources and the quoted `#include`s they reach, `Get-AvbTestSourceClosure`); a script reads its values with `Get-AvbTestScriptParameters` | yes, registry; the header is generated |
| Operator input (an argument or environment variable the test reads and no runner sets) | `operatorInputs[]` (`input`, `class`, `reason`) on the `script` record, or on the `program-source` record of the C/C++ source that reads it | yes, registry |
| Testcase identity (`TC-…`, `UT-…`, `TEST-…`) | printed by the test itself as `[VERDICT] <ID>: …` (`docs/testing/test-verdict-contract.md`) | in the test source, **never** in the registry |
| Generated build manifest | `build\tools\avb_test\x64\<Config>\test-build-manifest.json`, written by `Build-Tests.ps1` | no, generated |
| Runtime evidence | results document (`avb-runner-results/1`), logs, JUnit, DbgView captures | no, produced per run |
| Traceability | `traceability.issueRefs` per record; GitHub Issues remain the lifecycle SSOT (H) | links only |

Suites (`suites[]`): `Unit` and `Integration` are offline (no driver). `All` is derived from both. `HardwareUnit` and `HardwareIntegration` are the automatic HIL suites, in `fullRunOrder`, run by hil.yml and `Run-Tests.ps1 -Full`. `HardwareManualExecution` holds registered hardware invocations that no automatic plan starts. They run only when named: `Run-Tests-Elevated.ps1 -Suite HardwareManualExecution`, or `-TestName '<runnerKey>'`. A hardware test (any safety class, or sources that open `\\.\IntelAvbFilter`) belongs to one of the three Hardware suites, never to `Unit` or `Integration`. An executable with no device access in its compiled sources is the only offline exception, and it is reported as such.

Files below `tests/` that are not a program of their own are accounted for, never ignored:

- **Build inputs** of a registered program count through its build target (sources, extra sources, includes).
- **`supportingFiles[]`** (`path`, `reason`) on the consuming program covers any other file that program uses, such as a makefile wrapper.
- **`kind: "source"`** is a record with no invocation (`path`, `role`, `consumer` `{path, relation}`, `reason`, `traceability`). It is only for a file whose consumer is outside the registry or that has a documented historical role, for example `relation: "ClCompile"` in `IntelAvbFilter.vcxproj`. `None` in a project file proves no compilation.
- **`diagnosticOptions[]`** (`argument`, `usage`, `reason`) on a program lists options that select no testcase and give no verdict (diagnostic or output options). An option that runs an independently evaluable test is an invocation variant instead, even in a program that also has diagnostic functions.
- **`role: "program-source"`** is a `kind: "source"` record of a C/C++ source that registered executables build. It holds the source's `operatorInputs[]` and `testParameters[]` and has no `consumer`. There is one record per source, however many programs build it, so the declarations do not depend on program order. A shared header that holds test parameters has its own record; every program that reaches it through a quoted `#include` compiles its generated header. A registered script declares its inputs and test parameters in its own record.
- **`operatorInputs[]` classes:** `OperatorInput` (a value the operator gives for a manual or shortened run), `LabEquipment` (lab equipment present), `HardwareRegisterInput` (register address or value of a manual diagnostic call), `FixtureInput` (selects a simulated outcome of a fixture). An input that a registered invocation already gives with its exact value, or that the runner sets, needs no declaration. A declaration of such an input, a duplicate, or one that no registered program reads is rejected.
- `--help` and pure output options are CLI features and need no record.

**Registry editing (#486, addendum 7447283608).** Change `tests/Registry.json` through `Update-AvbTestRegistry` in `tools/lib/AvbTestRegistry.ps1`: `-ProgramId` (optionally `-RunnerKey`) with an `-Update` script block on one canonical record, or `-NewProgram`. It holds no test names, suites or parameters of its own; it validates the whole result with the validator of the completeness check, serializes deterministically in the file's format, writes atomically, re-reads and validates, and leaves the prior file unchanged on any error. A direct JSON edit is held to the same validator.

No production script keeps its own test list, suite list, argument table, safety or timeout table: such data is registry data. Tests may keep **independent oracles** (frozen pre-migration fixtures under `tests/unit/ci/fixtures/`, tables derived from test sources, approved policy snapshots); they verify the registry and are not a second registration source.

**Canonical parameter ownership (#486 AC-16/17).** A configurable iteration count or stimulus duration is a `testParameters[]` entry. The source includes the generated header and uses only the `AVB_PARAM_*` macro, with no fallback `#define` and no literal copy. A PowerShell test script reads its values once through `Get-AvbTestScriptParameters -Script <its repo path>` and names each declared parameter (no `override` for scripts). The registry value is the no-argument default (C.3) and the value every scheduled invocation runs with.

- What becomes a parameter: waits, timeouts, setup / teardown / recovery and worker-wait bounds, observation windows, polling periods of 1 s and more, iteration, sample, thread and retry counts (a thread count is the number of identical workers; one thread per entry of a fixed stimulus set, such as one per mode or adjustment value, follows that set and stays), and configurable stimuli (a hold or arm duration the test sends). Their coupled uses change with them: array sizes, divisors, printed counts, expected totals, and a test's own budget arithmetic.
- What stays in the source, with its reason: acceptance thresholds and windows, standard and physical constants, ABI and protocol sizes, oracle-coupled stimuli and synthetic test vectors (the expected result depends on the value), buffer capacities, mock work, enumeration caps, polling periods below 1 s and schedule geometry.

- An operator override stays possible: `override: "env:TC_CYCLES"` names an `operatorInputs[]` entry of the same record. The source checks it against `minimum`..`maximum` and prints the effective value with its origin (registry default or the override).
- Acceptance thresholds a requirement fixes (tolerances, sample counts, a required duration) stay in the source with their requirement reference. Hardware and ABI constants stay in their SSOT headers. Neither is a test parameter.
- `budget` (`scope` `adapter` or `run`, `group` for alternatives, `times`, `repeat` = a count parameter, `invocations` = runnerKey -> count) makes the parameter part of the **derived budget**. `invocations` replaces `times` for a program that runs several modes from one source: the duration counts only for the invocations it names, times their count; `0` states that the invocation does not run the wait. An overridden duration is an alternative of a `group`. A parameter without `budget` is outside it.
- **Derived budget (#486 Increment 7).** One shared calculation, `Get-AvbTestDerivedBudget` in `tools/lib/AvbTestRegistry.ps1`, computes it from the `testParameters[]` of the sources an invocation builds. Need = per-adapter durations × adapters + per-run durations; derived = ceiling(need × (100 + `suites[].budgetReservePercent`) / 100). The hardware suites carry a 30 % reserve (Q 2026-12-15). Modes: the test's environment (an `env:` count override applies inside its range; an `env:` duration alternative applies when the variable is set and not empty) or the worst case (count at its maximum, longest alternative). Adapters follow the per-adapter rule of F.
- The completeness check (C.4) compares the worst-case need and derived budget with the authorized budget of every scheduled invocation and adapter count. A need above the authorized budget is a finding. A derived budget above it with the need inside is listed as `RESERVE-SHORTFALL` and is no verdict: the reserve is no authorized acceptance limit, an authorized budget is never shortened, and a shortfall is raised separately. A program that runs several modes from one source states its counts per invocation (`invocations`); a named invocation whose program does not compile the file is a finding. A scheduled invocation of a program with such counts that none of them names is listed as `BUDGET-UNCOVERED` and is no verdict: its waits are not counted, its budget is a decision of its own. Waits per *other* adapter (observer trials, recovery of another adapter) have no scope; an entry without `MaxAdapters` is compared at one adapter only. The executor records, per item, the authorized budget with its inputs, the adapter count with its origin, and the derived budget with every parameter value and its origin (`registry`, `env:X`, an ignored override) in the transcript and as `budget` in the results document. It never applies the derived budget: the watchdog keeps the authorized one (F).
- Zero completeness findings do not prove AC-16/17. The completeness check lists fixed waits, deadlines and loop counts in the compiled closure of every hardware-suite program as `OPEN-HARDCODED` candidates with their coupling to an authored budget. They are listed, not judged: owner and migration are decided per finding, with the rules above. Rules: `wait`, `poll` (the period of a time-bounded loop), `deadline`, `wait-count`, `stimulus` (a value written to a request member that carries a duration or a count), `helper` (a parameter used in one of these roles, also through local variables), `iterations` (a named bound, a literal bound of a loop that does test work, a named start value). Known limits: code inside `#if 0` is not excluded, a loop that only reads samples another loop produced is found at the producing loop, and nmake targets (`integration_suite`, `taef_tests`) get no generated header, so their values cannot move yet.

### C.2 Adding, changing or removing a test or variant

1. Write the test (TDD, D) and print one `[VERDICT] <ID>: …` line per testcase.
2. Register it in `tests/Registry.json` in the same change. Use an `executable` program with its build target, or a `script` program. Add one invocation per selectable argument vector with its suite memberships, safety class, timeouts and `issueRefs`. Never let a runner or build script name it.
3. A new mode, `--case` value or other test-selecting argument of an existing program is a new invocation. Values the test only parameterizes (duration, interval, adapter number) are not invocations. A value the operator gives is an `operatorInputs[]` entry; a configurable default is a `testParameters[]` entry (C.1). Never invent register addresses or write data just to make an invocation registrable.
4. Changing an argument vector, suite, disposition, safety class or timeout changes the registry record only. A safety class follows from the IOCTLs and operations the source actually performs (`test_hil_safety_gate.ps1`). A downgrade needs call-path evidence.
5. Removing or retiring a test means removing its registry records together with the source. Moving it to `kind: "source"` with a reason is the alternative. A required test that cannot run yet stays registered as a visible `coverage-gap` (below); it is never de-listed.
6. Build (`Build-Tests.ps1`), run the checks of C.4, and run the test itself through `Run-Tests-Elevated.ps1` (`run-tests`).

### C.3 Executable no-argument contract and defect accountability

- An executable with several independently identifiable testcases runs **all of them when started directly without arguments**, each with an attributable verdict line (#486 AC-07). Recognized arguments may select a subset.
- Runner-side expansion does not prove this contract. `Run-Tests-Elevated.ps1 -TestName <program>` without arguments runs every registered invocation of the program, each once (#473), which is a different contract. Direct no-argument behaviour is owned separately (#488).
- An executable that does not run all its testcases without arguments is a defect of **that executable**. It gets its own root-cause issue, linked to the executable and to #486 AC-14, or an existing one with the same cause. One issue per distinct root cause. Never fix it by adding registry variants, wrapper logic or exclusions.

### C.4 Required checks

| Check | Proves |
|---|---|
| `tests/unit/ci/test_registry_json_completeness.ps1` (TEST-REGISTRY-JSON) | schema and references via the shared reader. Preservation of the pre-migration build, suite and policy tables (fixtures, DELTA / AUTHORIZED lines). Every test source and every test-selecting argument under `tests/` registered (source inventory, program modes: names the exact source / mode). Supporting-source accounting. Operator inputs and test parameters: declared once, read by a registered program, header included, no competing `#define`, worst-case derived budget (shared calculation, suite reserve) within the authorized budget. `OPEN-HARDCODED` candidates (C.1). Suite placement of hardware tests. No registration data in `Run-Tests.ps1` and its selection parity |
| `tests/unit/ci/test_artifact_completeness.ps1` (TEST-COMPLETE) | every build target built from the registry and accounted for in the manifest |
| `tests/unit/ci/test_runner_registry_selection.ps1`, `tests/unit/ci/test_hil_dispatch_paths.ps1` | suite / entry selection through the reader; every execution route through the shared executor |
| `tests/unit/ioctl/test_hil_safety_gate.ps1` (TEST-HILGATE) | safety classes against the sources |
| `tests/unit/ci/test_local_suites.ps1`, `tests/unit/ci/test_runner_results_json.ps1`, `tests/unit/ci/test_hil_binary_provenance.ps1`, `tests/unit/ci/test_hil_suite_safety.ps1` | local entry points, results document (including the per-item `budget` record), build provenance, hardware-suite safety |

All are `Unit` members and run in CI. Run the checks that cover the records you changed, and the test itself, before committing. A RED from the completeness check names the source or mode; the corrective action is to register it, never to exclude it.

### C.5 Inventory rules

- Reconcile sources → registry build targets → build manifest → produced executables → registry invocations and suite memberships → executed testcases → results document → report. C.4 enforces the static part. Per-run reconciliation is the runner's results document (`-ResultsJson`, schema `avb-runner-results/1`).
- Every active testcase is built and accounted for; a missing executable is a failure row, never silence.
- **Debug and Release each need their own evidence** (hil.yml `hil-debug` and `hil-release`; local: `LocalSuites.ps1 -Configurations Debug,Release`).
- Never de-list a test, add a permanent exclusion/allowlist, or add a separate lane to get green. A test that cannot run yet is **repaired** or stays a visible coverage-gap row with its reason.
- Do not shorten acceptance criteria (duration, sample count, tolerance) to fit a timeout; declare the gap instead (precedent: `test_vv_corr_001_stability`).
- Reuse the suites declared in `suites[]` and the safety classes ReadOnly / Init / Mutating / Mutating:Target / Unsafe / Unknown. The former suites `HardwareMandatory` / `HardwareMutation` no longer exist (Q 2026-11-03).
- A build or suite failure must not prevent later independent tests or suites from running (hil.yml runs every suite after a successful deployment).

## D. TDD with real hardware

For hardware-dependent behaviour changes:

1. Identify the governing issue, acceptance criteria and TEST traceability (`Verifies: #N`).
2. Define the observable behaviour and the per-operation capability it depends on.
3. Write or update the failing testcase first.
4. Observe **actual RED on physical applicable hardware** (or reuse existing validated HIL evidence that demonstrably applies — cite it).
5. Make the smallest implementation change.
6. Observe **actual GREEN against the intended driver build** (see G).
7. Run the relevant regressions and the required suites, Debug and Release.
8. Report exact outcomes and every remaining gap.

Offline fixtures, mocks and sandboxed runner tests validate pure logic, parsers, ABI and orchestration only. They are supplementary. Hardware-behaviour fixtures must trace to observed evidence (adapter, driver build, configuration, values, artifact) or be marked **UNVERIFIED**. Never claim hardware RED/GREEN from a mock, synthetic register values, a compile, or an offline test. If HIL has not run, say **"HIL verification pending"** / BLOCKED.

## E. Hardware-state establishment and restoration

Every state-changing test must:

- establish and verify its prerequisites;
- capture an independently meaningful baseline **before** the first mutation;
- identify every real mutation, including implicit ones from `OPEN_ADAPTER` (re-points the global default adapter), `INIT_DEVICE` (re-initialises the PTP block) and other open/initialisation side effects — "read-only" is a claim to be proven from the IOCTLs actually sent, not assumed;
- execute the operation;
- restore the relevant state on success, failure, exception and timeout;
- verify restoration **independently against hardware**, preserving cleanup evidence even when the primary assertion failed.

Responsibilities:

- **Driver/HAL:** Implement advertised operations correctly, maintain a healthy operating state, and provide the required disable/disarm/restore mechanisms.
- **Testcase:** Independently establish prerequisites, capture the baseline, execute the operation, invoke cleanup, and verify restoration.
- **Runner:** Execute and account for tests, preserve verdicts and evidence, and continue independently executable tests.

Every testcase must establish its own prerequisites and must not depend on the execution order, adapter selection, initialization or cleanup performed by preceding tests.

Use invariants that fit time-varying state (PHC keeps running, counters move, some registers reset): compare rate/offset/configuration, not equality of a running clock. The runner currently re-reads only adapter enumeration, `TIMINCA` and `TSAUXC`, and `$HilMutatedState` is empty — so any other mutated state is **unobserved**, and restoration of it cannot be claimed. That is an interface/design gap needing an explicit engineering decision, not a pass.

Distinguish and report exactly one of:

1. failed **before** any mutation, unchanged state independently shown → ordinary failure, no safety halt;
2. failed, restoration **verified** → ordinary failure;
3. cleanup failed or restoration uncertain → `CLEANUP_FAILED` / `INCONCLUSIVE_RESTORATION`.

After (1) or (2), continue independent tests. After (3), preserve the failure verdict and restoration evidence; do not impose an automatic global halt solely because of `CLEANUP_FAILED` or `INCONCLUSIVE_RESTORATION`. Every subsequent testcase must independently establish and verify its prerequisites and baseline. If those prerequisites cannot be established, report the applicable failure for that testcase. Continue other independently executable tests. Never convert a cleanup failure into PASS/SKIP or clear the safety record without verified evidence and Q's authorization. An UNBASELINED record means "state unknown", not "hardware damaged".

## F. Timeouts and unattended execution

- Every unattended (CI) test process is bounded by a **CI-only watchdog** that `Run-Tests-CI.ps1` enforces. Its budget is `-TestTimeoutSeconds`, or else the suite's `suites[].defaultTimeoutSeconds`. An entry's `executionPolicy.fixedTimeoutSeconds` or `perAdapterTimeout` × the adapters the driver enumerated can raise it, never lower it. All values are registry data read through the shared reader. A budget is sized from the test's own bounded waits or a recorded measurement, never to shorten the test. The executor reads the suite default only through the shared reader (`Get-AvbTestSuiteDefaultTimeoutSeconds`) and keeps no list of its own; the registry check fails on a suite timeout written into a runner, the executor or the build script. For a source with `testParameters[]`, the registry check computes the worst-case derived budget (C.1, shared calculation with the suite's `budgetReservePercent`) per scheduled invocation and adapter count and reports an authorized budget that is too small. The executor reports the derived budget per item and never applies it. Budgets are never raised or shortened automatically.
- A manually started local run has **no enforced timeout** (Q 2026-12-10, #486). `Run-Tests.ps1` waits for the end of every test process, and the registry budget is reported, not enforced. `Run-Tests-Elevated.ps1` waits for the end of `Run-Tests.ps1`. Only an explicitly given `-TimeoutSeconds n > 0` is one deadline for the whole call. A test's own bounded waits are unchanged.
- No unbounded prompts (`system("pause")`, `getchar()`, `Read-Host`); guarded by `tests/unit/ioctl/test_no_interactive_waits.ps1` (TEST-NOWAIT-001).
- A timeout is a recorded failure; verify process termination, outstanding I/O and device state before continuing.
- An optional operator interruption after an ordinary failure defaults to **continue** after 30 s (`Read-AvbTimedChoice`). CI is fully unattended.
- Preserve real exit codes through wrappers, pipelines and nested scripts (`tools/lib/NativeExit.ps1`; `tests/unit/build/test_native_exit_codes.ps1`). A missing exit code is a failure.

## G. Provenance and evidence

Never claim GREEN without evidence identifying: source commit and worktree state; build configuration; test executable identity (manifest SHA256); intended **and** deployed driver identity (`Test-DriverPreFlight.ps1`, hil.yml `hil-run-identity.json`); evidence of the running driver; HIL host and uniquely identified adapter; reported capabilities; exact testcase, verdict and reason; safety class and mutation classification; baseline, operations and cleanup outcome; log / results / trace paths.

- Service `RUNNING` or an installed file proves neither device accessibility nor which image is loaded (hil.yml itself records "loaded image not hashed").
- A HIL run against a driver other than the change under test is not evidence for that change.
- Results carry an evidence class (`ci`, `local`, `local-pre-commit`, `LOCAL_DIAGNOSTIC`, `sandbox`). Keep current execution evidence separate from historical/imported logs; never re-label an old log as a new pass.
- `LOCAL_DIAGNOSTIC` (Q 2026-11-02): manually started local runs (`Run-Tests-Elevated.ps1` → `Run-Tests.ps1`, which requests it from the shared executor `tools/lib/AvbTestExecution.ps1`; `LocalSuites.ps1` → `Run-Tests-CI.ps1 -LocalDiagnostic`) execute existing test binaries whatever revision/digest/manifest they come from; provenance is reported per item (`records[].provenance`, `provenanceEnforced = false`), never enforced. Such a result is diagnostic only — never CI evidence and never GREEN for the change under test unless the record shows `provenance.verified = true` for that change. Under CI the switch is refused (TEST-HILPROV-065). Since Q 2026-11-03 it is also the default of a direct `Run-Tests-CI.ps1` call outside CI (TEST-HILPROV-069); strict local provenance needs `-EnforceProvenance`, and CI always enforces it (TEST-HILPROV-070).

## H. Existing infrastructure and authority

- Reuse the current scripts, fixtures, capability contract, verdict taxonomy, results documents and traceability outputs. Do not add another framework, matrix, runner, lane, skip policy or source of truth.
- `intel-ethernet-regs` (submodule, `gen/*_regs.h`) is the only register-definition source; no register constants in tests (`Test-REGS-002-MagicNumberDetection.ps1`).
- GitHub Issues are the lifecycle SSOT. TEST → requirement is `Verifies: #N`; parent lineage is `Traces to: #N`; backward links are `Verified by: #N` and are added append-only (`github-issue-integrity`).
- Confirmed defects in tests or test infrastructure (including setup, cleanup, restoration, multi-adapter discovery, capability handling and verdict correctness) require a separate GitHub issue and repair in a separate branch/PR. Preserve the original issue, test scope and acceptance criteria. Do not silently repair unrelated test defects within a driver-fix branch.

### Unjustified test blocking is a defect

Every required, applicable testcase that is not executed
MUST have its non-execution reason recorded and evaluated.

An unjustified pre-execution refusal, including refusal
based solely on an Unsafe classification, MUST be tracked
as a test-infrastructure defect.

Search for an existing root-cause issue before creating
a new defect. Attach each new occurrence as evidence to
the existing issue when the cause is the same.

A distinct root cause requires a separate GitHub defect
and an independently traceable repair.

Do not replace an execution failure with a coverage
exemption, unsupported-hardware verdict or passing mock.

## I. Elevated execution and hardware authorization

- Read the actual script and its `param()` block before proposing a command; use only parameters that exist (see `run-tests`).
- Give Q exact, copy-paste-ready PowerShell, plus prerequisites, expected mutations, cleanup behaviour, timeout/stop conditions and evidence paths.
- Let Q run elevated commands when elevation is needed; wait for the real results before claiming anything.
- Never initiate, without explicit authorization: driver install/replace/restart, adapter disable/enable, firmware change, S3/reboot, or safety-record clearing.  (These are agent actions outside the test runners; a registered testcase that performs such an operation is dispatched by the runners without that authorization.)
- `Unsafe` execution requires neither operator attendance nor per-entry permission (#458). `AVB_HIL_AUTHORIZE_UNSAFE` is a compatibility variable with no dispatch effect; runners and wrappers say so when it is set.
- Earlier functional, setup, build, health, timeout, cleanup or infrastructure results never stop later independent tests, suites, configurations or CI test jobs (#458, comment 7008463710): they stay failures in the report and the aggregate result; each later test establishes its own prerequisites. Current machine-lock ownership and a live competing operation (a process still running now) are checked per non-ReadOnly item; ReadOnly entries run without ownership (existing exception).
- `Unsafe` is a hardware-mutation classification, not a general prohibition against HIL testing. Required hardware-mutating tests remain part of normal HIL-TDD. Use existing authorization mechanisms without introducing additional per-test approval gates solely because a test modifies hardware. Do not bypass safety mechanisms or reclassify mutating tests as ReadOnly.

## Anti-patterns (observed failures → required behaviour)

| Observed failure | Required behaviour | Executable guard today |
|---|---|---|
| Same bound adapter re-tested while "iterating all adapters" | Distinct adapter identity per iteration, proven in output | none generic — review |
| Double hex conversion of DIDs (`0x4699` targeted) | One parser (`ConvertTo-AvbDid`), regression-tested | `test_hil_baseline_evidence.ps1` (unquoted DID case) |
| Missing driver implementation reported as unsupported hardware | `SKIP_NOT_IMPLEMENTED` → `INCOMPLETE` | `avb_verdict.h`, `test_verdict_contract` |
| Running service taken as proof the control device works | Device-node + identity + functional evidence | `Test-DriverPreFlight.ps1` (partial) |
| Timestamp assertion on stale/identical values | Assert a real new transaction (fresh sample, provenance) | `test_tx_corr_verdict` (TX provenance only) |
| Cleanup declared unsafe although failure preceded mutation and state was shown unchanged | Classify per E(1) | runner state check (limited observables) |
| "Read-only" assumed without reading IOCTL/init effects | Classify from IOCTLs actually sent | `test_hil_safety_gate.ps1` (registry vs sources) |
| Results lost through PowerShell exit-code handling | `NativeExit.ps1`; missing code is failure | `test_native_exit_codes.ps1` |
| Old logs reported as new passes | Evidence class + timestamps + identity | results document `evidence` field |
| Tests excluded because cleanup/execution needs repair | Repair, or keep a visible gap row | `test_artifact_completeness.ps1`, `coverage-gap` memberships |
| Test source, mode or case selection added without a registry record, or a list kept in a script | Register it in `tests/Registry.json` (C.2) | `test_registry_json_completeness.ps1` |
| Hardware tests disabled / separate lane for green CI | Forbidden | review only |
| HIL against a different driver build | Deployed == staged SHA256 before suites | hil.yml deploy + acceptance |
| Registered tests not compiled or not dispatched | Inventory reconciliation (C.5) | `test_artifact_completeness.ps1` |

## Reporting

Report per testcase and adapter: `TC-ID/adapter:N`, verdict, reason, DID/instance, configuration, evidence class and artifact path; then suite and overall verdicts with counts for every verdict category. State plainly what was **not** run and why. Never write "tests pass" without citing the results document or log you read in this session.