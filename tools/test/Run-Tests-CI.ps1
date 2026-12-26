# Run-Tests-CI.ps1
# CI-specific test runner for GitHub Actions and other headless CI environments.
#
# RATIONALE -- Three-script test architecture:
#   Run-Tests-Elevated.ps1  LOCAL DEV only -- spawns elevated shell via Start-Process -Verb RunAs.
#                           Interactive UAC required; caller terminal shows nothing (logs only).
#   Run-Tests.ps1           ADMIN DEV / full suite -- checks driver service, Intel hardware,
#                           device node. Requires the driver to be installed and hardware present.
#   Run-Tests-CI.ps1        CI use -- GitHub runner is already Administrator; no hardware/driver
#                           expected; hardware-independent tests only; no interactive prompts.
#
# Implements: #27 (REQ-NF-SCRIPTS-001: Consolidated Script Architecture)
# See also: tools/test/Run-Tests-Elevated.ps1, tools/test/Run-Tests.ps1
#
# The CI entry point (#486, ADR #552): its parameters, the DebugView refusal and the control flow of one run.  Selection,
# hardware path, test start, verdicts, cleanup checks and the results document are tools/lib/AvbTestExecution.ps1, the
# executor shared with the local entry point tools/test/Run-Tests.ps1, which never calls or reads this script.

param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Debug",

    # Suite selects one suite declared in tests/Registry.json (suites[]; read through tools/lib/AvbTestRegistry.ps1, #486,
    # ADR #552).  A suite the registry does not declare, or a registry with any reader finding, stops the run before the
    # first test starts.  The registry currently declares:
    # "Unit"              = fast hardware-independent unit tests (GitHub-hosted CI)
    # "Integration"       = hardware-independent integration tests (GitHub-hosted CI; currently empty)
    # "All"               = Unit + Integration combined
    # "HardwareUnit"      = unit-level tests that need Intel NIC + driver (self-hosted runner only)
    # "HardwareIntegration" = integration-level tests that need Intel NIC + driver (self-hosted runner only)
    # The ONLY hardware suites (Q 2026-11-03).  Both are mandatory verification: every registered entry is required;
    # missing binary = FAILED(BUILD), driver lost mid-suite = FAILED(INFRA), exit 2 SKIP_ONLY = FAILED(SKIP_ONLY).
    # Safety class ($HilTestSafety) is independent of the suite.
    #
    # SAFETY NOTE: test_s3_sleep_wake (TC-S3-002) sends the machine into S3 sleep via SetSuspendState (Unsafe); it is a
    # required test reported NOT EXECUTED with its blocker until an unattended wake facility exists.
    [Parameter(Mandatory=$false)]
    [string]$Suite = "Unit",

    # Override the test list entirely (names without .exe extension).
    [Parameter(Mandatory=$false)]
    [string[]]$Tests = @(),

    # Stop after first failing test instead of running all.
    [Parameter(Mandatory=$false)]
    [switch]$FailFast,

    # Per-test timeout in seconds.  0 = no timeout (use for suites without hardware).
    # Default 300 s (5 min) for hardware suites; 60 s for unit-only suites.
    [Parameter(Mandatory=$false)]
    [int]$TestTimeoutSeconds = 0,

    # Override for the logs output directory.
    # Default is <repo-root>/logs.
    # The sentinel behavioral test passes an isolated tmpDir here so its JUnit
    # output cannot contaminate or be confused with real HIL evidence.
    # Ordinary HIL executions must NOT pass this parameter; CI leaves it unset.
    [Parameter(Mandatory=$false)]
    [string]$LogsDir = "",

    # Machine-readable results document (schema avb-runner-results/1): one record per result row with verdict,
    # exit code, artifact, arguments, class, target, log path and per-testcase verdicts.  Written atomically when
    # the run completes.  Default: <logs>\results-<Suite>-<Configuration>-<timestamp>.json.
    [Parameter(Mandatory=$false)]
    [string]$ResultsJson = "",

    # Evidence root of earlier suites of the same HIL job or local run (hil.yml: RUNNER_TEMP\hil-evidence).  #458
    # (comment 7008463710): their results are reported as evidence and never block this run.  A process they name (a
    # survivor of a timed-out tree that did not terminate, an earlier runner's pid) is a conflict for non-ReadOnly items
    # only while it is running now (checked before each item).
    [Parameter(Mandatory=$false)]
    [string]$PriorResultsDir = "",

    # Bounded wait for the machine lock when no owner context of this execution holds it (attended runs only; under
    # GitHub Actions the job's deploy step must already own it - never acquired here).
    [Parameter(Mandatory=$false)]
    [int]$HilLockWaitSeconds = 60,

    # Manually initiated local diagnostic run (Q 2026-11-02): build provenance (revision, build-input digest, manifest
    # record, SHA256) is evaluated and reported per item but never blocks execution, so existing test binaries run after
    # a branch switch or source edit without a rebuild.  Safety class, halts, machine lock, baseline and
    # post-test checks are unchanged.  Evidence class LOCAL_DIAGNOSTIC, never CI.  Refused under GitHub Actions or an
    # authorized HIL revision (AVB_HIL_EXPECTED_REVISION).  Passed by the local entry points only (Run-Tests-Elevated.ps1,
    # Run-Tests.ps1, LocalSuites.ps1); never by a workflow (TEST-HILPROV-068).
    # Since Q 2026-11-03 also the DEFAULT outside CI (no GITHUB_ACTIONS=true, no AVB_HIL_EXPECTED_REVISION): a direct
    # call of this runner is a manual local run (TEST-HILPROV-069).
    [Parameter(Mandatory=$false)]
    [switch]$LocalDiagnostic,

    # Strict local provenance (clean committed revision = HEAD, or the local build-input digest) outside CI.  Under CI
    # provenance is always enforced, with or without this switch.
    [Parameter(Mandatory=$false)]
    [switch]$EnforceProvenance,

    # NOT SUPPORTED here: this runner never captured DebugView output although it accepted the switch.  Kernel
    # capture for one test is tools\test\Run-Tests-Elevated.ps1 -TestName <test> -CaptureDbgView.  The switch is
    # kept only to reject it loudly instead of silently running without a capture.
    [Parameter(Mandatory=$false)]
    [switch]$CaptureDbgView
)

$ErrorActionPreference = 'Stop'

if ($CaptureDbgView) {
    Write-Host "[FAIL] Run-Tests-CI.ps1 does not capture DebugView output (-CaptureDbgView is not supported here)." -ForegroundColor Red
    Write-Host "       Use: .\tools\test\Run-Tests-Elevated.ps1 -TestName <test> -CaptureDbgView -Configuration $Configuration" -ForegroundColor Red
    exit 1
}


# ===========================
# One run through the shared executor (tools/lib/AvbTestExecution.ps1), loaded into a module of its own: the run state
# stays inside it and none of its functions is exported into the caller's session (an in-process caller keeps its own).
# The CI timeout policy applies: every test process is bounded by its suite or registry budget.
# ===========================
$exec = New-Module -Name AvbTestExecution -ArgumentList (Join-Path $PSScriptRoot '..\lib\AvbTestExecution.ps1') -ScriptBlock {
    param([string]$Lib)
    $ErrorActionPreference = 'Stop'
    . $Lib
    Export-ModuleMember -Function @()
}
$runOptions = @{ Configuration = $Configuration; Suite = $Suite; Tests = $Tests; FailFast = [bool]$FailFast; TestTimeoutSeconds = $TestTimeoutSeconds
                 LogsDir = $LogsDir; ResultsJson = $ResultsJson; PriorResultsDir = $PriorResultsDir; HilLockWaitSeconds = $HilLockWaitSeconds
                 LocalDiagnostic = [bool]$LocalDiagnostic; EnforceProvenance = [bool]$EnforceProvenance; ExecutionContext = 'ci'; Producer = 'tools/test/Run-Tests-CI.ps1'
                 Title = 'CI Test Runner'; SummaryTitle = 'CI Test Summary' }
$run = & $exec { param($o) Invoke-AvbTestRun -Options $o } $runOptions
exit $(if ($null -ne $run.ExitCode) { [int]$run.ExitCode } else { 1 })   # no exit code is never success