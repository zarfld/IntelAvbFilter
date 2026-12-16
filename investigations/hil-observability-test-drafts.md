# Draft TEST issues for #560 / #561 (for Q to create on GitHub)

Template: `.github/ISSUE_TEMPLATE/07-test-case.yml`. Paste each section into the matching field.
After creation, tell Claude the issue numbers; they go into the test headers, `tests/Registry.json`
`traceability.issueRefs` (existing field) and the PR body. Backward `Verified by:` lines on #560/#561 are added
append-only (github-issue-integrity), only on Q's instruction.

---

## Draft 1 — `[TEST] TEST-HIL-PROGRESS-001: Per-invocation progress boundaries and durable local execution journal`

**Verified Requirements**
```
## Traceability
- **Verifies**: #560 (REQ-NF-HIL-PROGRESS-001)
- Related to: #563 (ADR-HIL-OBS-001)
- Related to: #552 (registry consumer contract — order and membership unchanged)
```

**Test Type:** Unit Test (offline layer) + Acceptance Test (physical HIL layer) · **Priority:** Critical (P0) · **Automation:** Partially Automated

**Test Objective**
Verifies that the shared executor (`tools/lib/AvbTestExecution.ps1`, used by `Run-Tests-CI.ps1`) emits, for every
selected work item, immediately written progress boundaries to stdout and to an append-only, flushed local journal outside
the checkout and RUNNER_TEMP, without changing order, membership, budgets, cleanup or verdicts.

**Preconditions**
- Offline layer: sandboxed executor runs (`AVB_TEST_SANDBOX=1`, fake ps1 tests outside the repository), as in
  `tests/unit/ci/test_runner_results_json.ps1`. Journal directory redirected to a temporary directory.
- HIL layer: authorized hil.yml run of the PR head (Debug and Release), lock owned by the job.

**Test Steps / Scenario** (TC-IDs)
- TC-HILPROG-001 START before dispatch: each item emits `[UTC] [START] [n/N] <registry key incl. safe args>` before any
  pre-start work; ordinal n is the work-item position, N the work-item count of this run.
- TC-HILPROG-002 Process start: on actual start the console and journal carry `PROC-START` with the PID; an item that never
  starts (BLOCKED, BUILD-FAIL, start failure, provenance) carries `NOT-DISPATCHED` with its existing reason and no PID.
- TC-HILPROG-003 END with actual disposition: after the verdict, `[END] [n/N] <runner status> exit=<code|N/A> duration=<s>`
  equal to the results document's status for that row (PASSED, FAILED, FAILED(TIMEOUT), BLOCKED(...), INFRA_FAILURE, ...).
- TC-HILPROG-004 Repeats and argument identity: two invocations of one executable with different arguments, and a repeated
  identical entry, produce distinct ordinals and keys; nothing is merged.
- TC-HILPROG-005 Post-test check boundary: the post-test state/cleanup check is journaled as its own event pair, separate
  from the functional END; a CLEANUP finding does not alter END.
- TC-HILPROG-006 Correlation fields: every journal record has host, runId, runAttempt, job, configuration, revision, suite,
  ordinal/total, key, sequence, UTC and monotonic elapsed ms; sequence strictly increasing.
- TC-HILPROG-007 Durability under interruption: kill the executor process during a running fake test; the journal contains
  START and PROC-START of that item and NO END/PASS; every earlier record is intact (each line valid JSON).
- TC-HILPROG-008 Journal failure is reported, not fatal: unwritable journal directory → `[JOURNAL-ERROR]` on console, run
  continues, verdicts and exit code identical to a run with a writable journal.
- TC-HILPROG-009 Invariance: same fake suite with journal enabled vs. the pre-change expectation: identical work-item order,
  results-document rows, verdicts and exit code; no added sleep (duration delta bounded and reported).
- TC-HILPROG-010 (physical) Connected HIL run, Debug and Release: progress visible in the Actions log during execution;
  reconcile registry plan ↔ journal ↔ results JSON ↔ Actions log; document any emitted/displayed/persisted difference.

**Expected Results**
Zero unexplained gaps between planned work items and journal records on a complete run; interrupted item has no synthetic
completion; verdicts/exit codes unchanged; Actions output contains START/END lines (display is best effort — no claim of
server receipt).

**Test Data**: fake ps1 tests (pass, fail, exit 3, hang/timeout, unstartable), registry fixture with repeated entry.

**Implementation Notes**: `tests/unit/ci/test_hil_progress_journal.ps1`, registered in `tests/Registry.json` Unit suite
(existing fields only). HIL layer evidence = Actions log + journal file + results JSON of the same run.

**Postconditions**: temporary journal/log directories removed; no ProgramData writes in the offline layer.

---

## Draft 2 — `[TEST] TEST-HIL-NETMON-001: Passive lock-driven network observer and job-scoped incident collection`

**Verified Requirements**
```
## Traceability
- **Verifies**: #561 (REQ-NF-HIL-NETMON-001)
- Related to: #563 (ADR-HIL-OBS-001)
- Related to: #560 (post-run correlation)
```

**Test Type:** Unit Test (offline layer) + Acceptance Test (physical HIL layer) · **Priority:** Critical (P0) · **Automation:** Partially Automated

**Test Objective**
Verifies that the observer reads the HIL lock only, stays idle without an owner, keeps a bounded baseline/history during
HIL activity, detects baseline changes (including default-route loss with link Up), writes partial-tolerant incident
snapshots offline with bounded retention, and that only matching sanitized incidents of the current job are collected into
`hil-evidence/NetworkIncidents`.

**Preconditions**
- Offline layer: observer functions with injected samplers/lock paths in a temporary directory; no real adapter queries
  required for decision logic.
- HIL layer: observer started manually (not as a scheduled task) during an authorized run; no injected outage unless
  separately approved.

**Test Steps / Scenario** (TC-IDs)
- TC-HILNETMON-001 Lock read-only: lock file bytes, timestamps and ACL unchanged after N observer cycles; no mutex taken.
- TC-HILNETMON-002 Owner classification: absent → idle; ci live; local live; stale (dead PID / absent worker); unreadable →
  INDETERMINATE (recorded, never acted on); other host.
- TC-HILNETMON-003 Session change / PID reuse: new acquiredUtc or run/attempt/job/configuration → new baseline and history.
- TC-HILNETMON-004 Baseline semantics: no default route at baseline + none later → no incident; default route at baseline
  disappears with all adapters Up → incident.
- TC-HILNETMON-005 Other observed changes: IPv4 address lost, DHCP state change, adapter admin/oper change, RX/TX stall
  while Up, filter service not running, netcfg/installer process appears → incident with the change named.
- TC-HILNETMON-006 Probe isolation: one probe hangs past its bound / throws → incident directory still contains all other
  probes and a probe-status record naming the failure.
- TC-HILNETMON-007 Bounded storage: history ring length and incident retention (count/size) never exceeded.
- TC-HILNETMON-008 Recovery: anomaly clears → recovery record appended to the same incident; no second incident per onset.
- TC-HILNETMON-009 Passivity: observer source contains no IOCTL/handle open on `\\.\IntelAvbFilter`, no adapter/service/
  route/IP mutation cmdlets, no traffic generators (static check) — plus the HIL layer below.
- TC-HILNETMON-010 Collection matching: incidents of another run/attempt/job/configuration/host/acquisition, local sessions
  and incidents after lock release are never copied; partial and absent snapshots are reported explicitly.
- TC-HILNETMON-011 Sanitization: collected copy has no command-line secrets/tokens, user names or other configured
  sensitive fields (redaction rules to be confirmed by Q: IP/MAC addresses?).
- TC-HILNETMON-012 (physical) Observer on vs off during a normal HIL run: no verdict change, timing impact measured; idle
  outside lock; connected upload contains the matching NetworkIncidents (or an explicit "none"); local copies retained.

**Expected Results**: as stated per TC; zero cross-job imports; detection latency and sampling gaps reported.

**Implementation Notes**: one observer script (tools/ci), one collection script used by an `always()` hil.yml step before
the existing upload. NOTE: hil.yml runs from master (workflow_run) — TC-HILNETMON-010/012 physical collection can only be
verified after merge. Tests: `tests/unit/ci/test_hil_network_observer.ps1` (Unit suite, existing registry fields).

**Postconditions**: temporary directories removed; observer stopped; no scheduled task installed by the test.
