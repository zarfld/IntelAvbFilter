# Intel AVB Filter Driver - Comprehensive Test Suite
# CANONICAL SCRIPT - Use wrappers for common scenarios
# Based on: test_driver.ps1 (comprehensive diagnostics) + run_tests.ps1 (test executor)
#
# Implements: #27 (REQ-NF-SCRIPTS-001: Consolidated Script Architecture)
# Reference: tools/test/test_driver.ps1 (THE reference diagnostic implementation)
#            tools/test/run_tests.ps1 (test execution logic)
#
# Wrappers:
#   - Quick-Test-Debug.bat   -> Run-Tests.ps1 -Configuration Debug -Quick
#   - Quick-Test-Release.bat -> Run-Tests.ps1 -Configuration Release -Quick
#   - Run-Full-Tests.bat     -> Run-Tests.ps1 -Full
#
# Local executor (#486, ADR #552): every selection (-TestExecutable, -Suite, -Quick, -HardwareOnly, -Full, no switch) is
# resolved through the registry reader (tools/lib/AvbTestRegistry.ps1) and run by the shared executor
# tools/lib/AvbTestExecution.ps1, whose process start is tools/lib/NativeExit.ps1 Invoke-AvbTestProcess (the registered
# script or program with its registered arguments).  It waits for the real end of every test process: a registry budget
# never ends a local test (Q 2026-12-10); the operator can still abort the run.  This script never calls or reads
# tools/test/Run-Tests-CI.ps1, the CI entry point.

param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Debug",
    
    [Parameter(Mandatory=$false)]
    [switch]$Quick,
    
    [Parameter(Mandatory=$false)]
    [switch]$Full,
    
    [Parameter(Mandatory=$false)]
    [switch]$SkipHardwareCheck,
    
    [Parameter(Mandatory=$false)]
    [switch]$CollectLogs,
    
    [Parameter(Mandatory=$false)]
    [string]$TestExecutable,
    
    [Parameter(Mandatory=$false)]
    [string]$TestArgs = "",

    [Parameter(Mandatory=$false)]
    [switch]$HardwareOnly,
    
    [Parameter(Mandatory=$false)]
    [switch]$SecureBootCheck,

    # Run one suite of tests/Registry.json: every registered entry, or with -TestExecutable [-TestArgs] that entry of it.
    [Parameter(Mandatory=$false)]
    [string]$Suite = '',

    # With -Suite: the results document of the run (schema avb-runner-results/1).
    [Parameter(Mandatory=$false)]
    [string]$ResultsJson = '',

    # Results documents of earlier suites of the same run, so a state-integrity halt carries forward (as in hil.yml);
    # without it, the report directory of this run.
    [Parameter(Mandatory=$false)]
    [string]$PriorResultsDir = ''
)

$ErrorActionPreference = 'Stop'

# Require Administrator
if (-NOT ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "This script requires Administrator privileges. Please run as Administrator."
    exit 1
}

# ===========================
# Helper Functions
# ===========================
function Write-Step {
    param([string]$Message)
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Write-Success {
    param([string]$Message)
    Write-Host "[OK] $Message" -ForegroundColor Green
}

function Write-Failure {
    param([string]$Message)
    Write-Host "[FAIL] $Message" -ForegroundColor Red
}

function Write-Info {
    param([string]$Message)
    Write-Host "[INFO] $Message" -ForegroundColor Yellow
}

# ===========================
# Lifecycle Metrics Snapshot -- SSOT: tools/lib/Lib-AvbLifecycle.ps1
# ===========================
. (Join-Path $PSScriptRoot '..\lib\Lib-AvbLifecycle.ps1')

# ===========================
# Gated execution (TEST-HILPATH-001, Q decision 1 2026-10-29; #486)
# ===========================
# Every test runs through the shared executor tools\lib\AvbTestExecution.ps1, the code the CI runner runs as well: machine
# lock, build provenance, HIL safety class, exact-target fan-out, adapter baseline, post-test state check, cleanup records,
# verdicts and results document.  An entry the registry does not know fails closed (inventory gap, TEST-COMPLETE).
$executorLib = Join-Path $PSScriptRoot '..\lib\AvbTestExecution.ps1'
$script:LocalRuns = @()

# Same normalization as the executor's ConvertTo-AvbHilEntryKey, trimmed first: 'x.exe args' -> 'x args'; ps1: unchanged.
function ConvertTo-AvbEntryKey([string]$Entry) {
    if ($Entry.StartsWith('ps1:')) { return $Entry }
    $p = $Entry.Trim() -split '\s+', 2
    $b = $p[0] -replace '\.exe$', ''
    if ($p.Count -gt 1) { return "$b $($p[1])" }
    return $b
}

# Runner registry: suite -> the entry keys a run of that suite selects, from tests/Registry.json through
# the shared reader and its suite selection (#486, ADR #552): scheduled entries, declared coverage gaps and attended-only
# entries.  Suite preference order of this front end; only two hardware suites exist (Q 2026-11-03).  An invalid registry
# resolves nothing: fail closed with the findings.  The registry is read once per process; the reader is loaded here
# because this function is also extracted from this script and run on its own (offline tests).
function Get-AvbRunnerRegistry {
    # The reader's functions are loaded into this function's scope whenever they are not visible here: an earlier caller
    # may have cached the read result while its own dot-sourced functions went out of scope with it.
    if (-not (Get-Command Get-AvbTestSuiteSelection -ErrorAction SilentlyContinue)) { . (Join-Path $repoRoot 'tools\lib\AvbTestRegistry.ps1') }
    if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue)) { $script:AvbTestRegistryRead = Read-AvbTestRegistry }
    $read = $script:AvbTestRegistryRead
    $regProblems = @(foreach ($k in @($read.Problems.Keys)) { foreach ($m in @($read.Problems[$k])) { "${k}: $m" } })
    if ($regProblems.Count -gt 0) { throw "Run-Tests: the test registry $($read.Path) is invalid ($($regProblems.Count) problem(s)): $($regProblems -join '; ')" }
    $reg = [ordered]@{}
    foreach ($s in 'HardwareUnit', 'HardwareIntegration', 'Unit', 'Integration') {
        $sel = Get-AvbTestSuiteSelection -Registry $read.Registry -Suite $s
        if (-not $sel.Known) { throw "Run-Tests: suite '$s' is not declared in the test registry $($read.Path)" }
        $reg[$s] = @(@($sel.Scheduled) + @($sel.CoverageGaps.Keys) + @($sel.AttendedOnly.Keys) | ForEach-Object { ConvertTo-AvbEntryKey $_ } | Sort-Object -Unique)
    }
    return $reg
}

# Build targets that are deliberately NOT runner entries, never executed: artifact id -> 'Diagnostic: ...' |
# 'Supporting: ...' | 'Obsolete: ...', the artifact.classification of tests/Registry.json through the shared reader
# (#486, ADR #552: a local entry point does not parse the CI runner).  An invalid registry resolves nothing: fail closed
# with the findings.  The registry is read once per process; the reader is loaded here like in Get-AvbRunnerRegistry.
# Registry contract (closed schema, checked by the reader): only an executable record has the property artifact, and its
# value may be null; an artifact object always has the property classification, and its value may be null.  Both are read
# through PSObject.Properties, so a caller under Set-StrictMode -Version Latest reads a script record or a null artifact
# without error.
function Get-AvbArtifactClassification {
    if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue)) {
        if (-not (Get-Command Read-AvbTestRegistry -ErrorAction SilentlyContinue)) { . (Join-Path $repoRoot 'tools\lib\AvbTestRegistry.ps1') }
        $script:AvbTestRegistryRead = Read-AvbTestRegistry
    }
    $read = $script:AvbTestRegistryRead
    $regProblems = @(foreach ($k in @($read.Problems.Keys)) { foreach ($m in @($read.Problems[$k])) { "${k}: $m" } })
    if ($regProblems.Count -gt 0) { throw "Run-Tests: the test registry $($read.Path) is invalid ($($regProblems.Count) problem(s)); no artifact classification was read: $($regProblems -join '; ')" }
    $cls = [ordered]@{}
    foreach ($p in @($read.Registry.programs)) {
        $pa = $p.PSObject.Properties['artifact']
        if ($null -eq $pa -or $null -eq $pa.Value) { continue }
        $pc = $pa.Value.PSObject.Properties['classification']
        if ($null -eq $pc -or $null -eq $pc.Value) { continue }
        $cls[[string]$pa.Value.id] = [string]$pc.Value
    }
    return $cls
}

# Program name as typed (Build-Tests Output, e.g. avb_test_i210_um.exe, or a test script name) -> runner entry + suite.
# Suite preference: HardwareUnit, HardwareIntegration, Unit, Integration.  Groups: suite -> the entries to run.  An exact
# entry (with its arguments) is run as it is, once.  A program selected WITHOUT arguments that is no entry itself stands for
# all its registered modes, each once, in the first suite that has it (#473); the program name must match exactly.
function Resolve-AvbRunnerEntry {
    param([string]$Name, [string]$Arguments, $Registry)
    $n = $Name.Trim()
    if ($n -match '(?i)\.ps1$' -and -not $n.StartsWith('ps1:')) {
        # The path below tests\ as the enumeration itself reports it (-Name: relative to the searched folder), never cut
        # out of FullName by the length of $repoRoot: Windows PowerShell 5.1 reports the long FullName of a file below an
        # 8.3 short root (C:\Users\RUNNER~1\... on the CI runner), so the cut moved into the root (CI 2026-12-10,
        # TEST-LOCALSUITES-042 (c): 'ps1:87508366/fx42/tests/fx/fx_args.ps1 -Acceptance').
        $rel = Get-ChildItem -Path (Join-Path $repoRoot 'tests') -Filter ([System.IO.Path]::GetFileName($n)) -Recurse -File -Name -ErrorAction SilentlyContinue | Select-Object -First 1
        $n = if ($rel) { 'ps1:tests/' + ([string]$rel).Replace('\', '/') } else { "ps1:$n" }
    } elseif (-not $n.StartsWith('ps1:')) {
        $base = $n -replace '(?i)\.exe$', ''
        # An output executable name (artifact.fileName) stands for its build target (artifact.buildTargetId), from
        # tests/Registry.json.  An invalid registry resolves nothing: fail closed with the findings.  The registry is read
        # once per process; the shared reader is loaded here because this function is also extracted from this script
        # and run on its own (offline tests).
        if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue)) {
            if (-not (Get-Command Read-AvbTestRegistry -ErrorAction SilentlyContinue)) { . (Join-Path $repoRoot 'tools\lib\AvbTestRegistry.ps1') }
            $script:AvbTestRegistryRead = Read-AvbTestRegistry
        }
        $reg = $script:AvbTestRegistryRead
        $regProblems = @(foreach ($k in @($reg.Problems.Keys)) { foreach ($m in @($reg.Problems[$k])) { "${k}: $m" } })
        if ($regProblems.Count -gt 0) { throw "Run-Tests: the test registry $($reg.Path) is invalid ($($regProblems.Count) problem(s)); '$Name' was not resolved: $($regProblems -join '; ')" }
        foreach ($p in @($reg.Registry.programs)) {
            if ([string]$p.kind -cne 'executable' -or $null -eq $p.artifact) { continue }
            if ([System.IO.Path]::GetFileNameWithoutExtension([string]$p.artifact.fileName) -eq $base) { $base = [string]$p.artifact.buildTargetId; break }
        }
        $n = $base
    }
    $key = ConvertTo-AvbEntryKey $(if ($Arguments) { "$n $Arguments" } else { $n })
    foreach ($s in $Registry.Keys) { if (@($Registry[$s]) -contains $key) { return @{ Entry = $key; Suite = $s; Groups = ([ordered]@{ $s = @($key) }) } } }
    $groups = [ordered]@{}; $taken = @()
    if (-not $Arguments -and -not $key.StartsWith('ps1:')) {
        foreach ($s in $Registry.Keys) {
            $modes = @($Registry[$s] | Where-Object { ($_ -split '\s+', 2)[0] -eq $key -and $taken -notcontains $_ })
            if ($modes.Count -gt 0) { $groups[$s] = $modes; $taken += $modes }
        }
    }
    $suite = @($groups.Keys) | Select-Object -First 1
    # A registered invocation without a membership in these suites, named exactly (with its arguments as registered; #486,
    # Q 2026-12-10): the reader's validated invocation.  Suite stays empty; the explicit -TestExecutable call and a list
    # selection (-Quick, Invoke-AvbSetRun) start it by this exact name (Named), alone: on the hardware path (HardwareUnit:
    # hardware, provenance and cleanup checks) when it declares a safety class - which is no reason to refuse it - else on
    # the hardware-independent path (Unit).  The argument vector the test is started with is the registry's (executor).
    $named = $null
    if (-not $suite) {
        if (-not (Get-Command Get-AvbTestInvocation -ErrorAction SilentlyContinue)) { . (Join-Path $repoRoot 'tools\lib\AvbTestRegistry.ps1') }
        if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue)) { $script:AvbTestRegistryRead = Read-AvbTestRegistry }
        $read = $script:AvbTestRegistryRead
        $regProblems = @(foreach ($k in @($read.Problems.Keys)) { foreach ($m in @($read.Problems[$k])) { "${k}: $m" } })
        if ($regProblems.Count -gt 0) { throw "Run-Tests: the test registry $($read.Path) is invalid ($($regProblems.Count) problem(s)); '$Name' was not resolved: $($regProblems -join '; ')" }
        $inv = Get-AvbTestInvocation -Registry $read.Registry -RunnerKey $key
        if ($null -ne $inv) { $named = [pscustomobject]@{ RunnerKey = $inv.RunnerKey; Suite = $(if ($null -ne $inv.SafetyClass) { 'HardwareUnit' } else { 'Unit' }); SafetyClass = $inv.SafetyClass; Arguments = $inv.Arguments } }
    }
    return @{ Entry = $key; Suite = $suite; Groups = $groups; Named = $named }
}

# One run of the shared executor, loaded into a module of its own per run (fresh run state; none of its functions is
# exported into this script): results document + logs under $ReportDir; earlier suites of this run are prior evidence
# (-PriorResultsDir, else this run's report directory), so a halt carries forward as in hil.yml.  Manually started:
# LOCAL_DIAGNOSTIC (provenance reported, not enforced; refused under CI).  WaitForProcessEnd: no executor timeout, every
# test process runs to its real end (Q 2026-12-10).
function Invoke-AvbLocalRun {
    param([string]$Label, [string]$Suite, [string[]]$Entries = @(), [string]$ReportDir, [string]$ResultsDocument = '', [string[]]$NamedInvocations = @())
    $logs = Join-Path $ReportDir $Suite
    New-Item -ItemType Directory -Path $logs -Force | Out-Null
    $json = if ($ResultsDocument) { $ResultsDocument } else { Join-Path $ReportDir ("results-{0}-{1}-{2}.json" -f $Suite, $Configuration, (Get-Date -Format 'HHmmss')) }
    $prior = if ($PriorResultsDir) { $PriorResultsDir } else { $ReportDir }
    Write-Host ("`n  => {0}: suite {1}{2} (shared executor, waits for the end of every test process)" -f $Label, $Suite, $(if (@($Entries).Count) { ' -- ' + (@($Entries) -join ', ') } else { '' })) -ForegroundColor Cyan
    $exec = New-Module -Name AvbTestExecution -ArgumentList $executorLib -ScriptBlock { param([string]$Lib) $ErrorActionPreference = 'Stop'; . $Lib; Export-ModuleMember -Function @() }
    $options = @{ Configuration = $Configuration; Suite = $Suite; Tests = @($Entries); LogsDir = $logs; ResultsJson = $json; PriorResultsDir = $prior
                  LocalDiagnostic = $true; WaitForProcessEnd = $true; ExecutionContext = 'local'; Producer = 'tools/test/Run-Tests.ps1'; NamedInvocations = @($NamedInvocations)
                  Title = 'Local Test Executor (Run-Tests.ps1)'; SummaryTitle = 'Local Test Summary (Run-Tests.ps1)' }
    $ec = $null
    # A run that throws is recorded as a failure of this suite; the next suite still runs (#458).
    try { $ec = (& $exec { param($o) Invoke-AvbTestRun -Options $o } $options).ExitCode }
    catch { Write-Failure "${Label}: suite $Suite stopped by an executor error: $($_.Exception.Message)" }
    if ($null -eq $ec) { $ec = 1 }   # no exit code = failure
    $script:totalTests++
    # A dispatch whose results document shows no started process failed without a functional result: NOT_STARTED.
    $executed = $null
    try { if (Test-Path -LiteralPath $json) { $executed = [int](Get-Content -LiteralPath $json -Raw | ConvertFrom-Json).executedCount } } catch { $executed = $null }
    $st = if ($ec -eq 0) { 'PASSED' } elseif ($executed -eq 0) { 'NOT_STARTED' } else { 'FAILED' }
    if ($ec -eq 0) { $script:passedTests++ } else { $script:failedTests++ }
    $script:testResults += [PSCustomObject]@{ Name = "$Label [$Suite]"; Status = $st; ExitCode = $ec }
    $script:LocalRuns += [PSCustomObject]@{ Label = $Label; Suite = $Suite; Exit = $ec; Results = $json }
}

# Hardware-independent static verification scripts (no test program; CI runs them as workflow steps too): members of the
# set StaticVerification of tests/Registry.json (#486 Increment 3), run in this process in the order given, each with its
# registered arguments; the configuration is the run context AVB_DRIVER_BUILD set below before any start (Q 2026-12-15).
# The result name is the TEST id in the script file name (Test-SSOT-001-NoDuplicates.ps1 -> TEST-SSOT-001).
function Invoke-AvbStaticVerification([object[]]$Members) {
    if (-not (Test-Path $logsDir)) { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }
    foreach ($m in @($Members)) {
        $stem = [System.IO.Path]::GetFileNameWithoutExtension([string]$m.Script)
        $id = if ($stem -match '^Test-([A-Za-z]+-\d+)') { 'TEST-' + $Matches[1].ToUpperInvariant() } else { $stem }
        $script:totalTests++
        $verificationScript = Join-Path $repoRoot ([string]$m.Script)
        if (-not (Test-Path -LiteralPath $verificationScript)) {
            $script:failedTests++; Write-Failure "$id script missing: $verificationScript"
            $script:testResults += [PSCustomObject]@{ Name = $id; Status = 'FAILED'; ExitCode = 'N/A' }; continue
        }
        $logFile = Join-Path $logsDir "${id}_$(Get-Date -Format 'yyyyMMdd_HHmmss').log"
        Invoke-AvbStaticScript -Label $id -Path $verificationScript -Arguments @($m.Arguments) -LogFile $logFile
        $ec = $global:LASTEXITCODE
        if ($ec -eq 0) { $script:passedTests++; Write-Success "$id PASSED"; $script:testResults += [PSCustomObject]@{ Name = $id; Status = 'PASSED'; ExitCode = 0 } }
        else { $script:failedTests++; Write-Failure "$id FAILED (exit $ec)"; $script:testResults += [PSCustomObject]@{ Name = $id; Status = 'FAILED'; ExitCode = $ec } }
    }
}

# One static verification script in this process with its registered arguments; its output is this function's output
# (as before #486 Increment 3: the caller's output stream, so a redirection of the run keeps it) and goes to $LogFile.
# Its exit code is left in $LASTEXITCODE.  The argument vector is passed as powershell.exe -File passes it when the shared
# executor starts a registered script (tools/lib/AvbTestExecution.ps1): an argument in the form of a parameter name (-Name)
# names a parameter, every other argument is one literal value (an array splat would pass -Name as a value).
function Invoke-AvbStaticScript([string]$Label, [string]$Path, [string[]]$Arguments = @(), [string]$LogFile) {
    Write-Host "`n    => $Label" -ForegroundColor Yellow
    $global:LASTEXITCODE = $null
    $call = @("& '$($Path.Replace("'", "''"))'") + @(foreach ($a in @($Arguments)) { if ($a -cmatch '^-[A-Za-z_]\w*$') { $a } else { "'" + $a.Replace("'", "''") + "'" } })
    & ([scriptblock]::Create($call -join ' ')) 2>&1 | Tee-Object -FilePath $LogFile
}

# The members of one informational set of tests/Registry.json (informationalMemberships[].setId; #486 Increment 3,
# AC-01) through the shared reader, in set order, from the registry Get-AvbRunnerRegistry read and validated: Static - its
# static verification scripts (members of the set StaticVerification), Entries - the runner keys of its other members.
function Get-AvbRunnerSet([string]$Set) {
    if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue)) { throw "Run-Tests: set '$Set' requested before the test registry was read (Get-AvbRunnerRegistry)" }
    if (-not (Get-Command Get-AvbTestSetSelection -ErrorAction SilentlyContinue)) { . (Join-Path $repoRoot 'tools\lib\AvbTestRegistry.ps1') }
    $reg = $script:AvbTestRegistryRead.Registry
    $staticKeys = @((Get-AvbTestSetSelection -Registry $reg -Set 'StaticVerification').Members | ForEach-Object { $_.RunnerKey })
    $members = @((Get-AvbTestSetSelection -Registry $reg -Set $Set).Members)
    return [pscustomobject]@{ Static = @($members | Where-Object { $staticKeys -ccontains $_.RunnerKey })
                              Entries = [string[]]@($members | Where-Object { $staticKeys -cnotcontains $_.RunnerKey } | ForEach-Object { $_.RunnerKey }) }
}

# The suites of the full run in their order: suites[].fullRunOrder of tests/Registry.json through the shared reader (#486
# Increment 3, Q 2026-12-15); a list selection groups its entries by suite in the same order.
function Get-AvbRunnerSuiteOrder {
    if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue)) { throw 'Run-Tests: the full-run order requested before the test registry was read (Get-AvbRunnerRegistry)' }
    if (-not (Get-Command Get-AvbTestFullRunOrder -ErrorAction SilentlyContinue)) { . (Join-Path $repoRoot 'tools\lib\AvbTestRegistry.ps1') }
    return [string[]]@(Get-AvbTestFullRunOrder -Registry $script:AvbTestRegistryRead.Registry)
}

# A list selection (-Quick, -HardwareOnly): the set's static verification first, then each of its entries resolved like an
# explicitly named one (Resolve-AvbRunnerEntry), grouped by its suite and run per suite in the full-run order.  A member
# that is a registered invocation without a membership in the runner suites (HardwareManualExecution only, or no suite)
# starts afterwards by its exact name, in set order, as -TestExecutable starts it (#486 Increment 4; Q 2026-12-10: an
# empty suite membership list neither reports BLOCKED(UNREGISTERED) nor drops the entry).  Only a member that resolves
# to no registered invocation is reported unregistered, and never run.
function Invoke-AvbSetRun([string]$Set, [string]$Label) {
    $sel = Get-AvbRunnerSet $Set
    if (@($sel.Static).Count) { Invoke-AvbStaticVerification -Members $sel.Static }
    $bySuite = [ordered]@{}; $named = New-Object System.Collections.Generic.List[object]
    foreach ($q in @($sel.Entries)) {
        $r = Resolve-AvbRunnerEntry -Name $q -Arguments '' -Registry $runnerRegistry
        if (-not $r.Suite) { if ($r.Named) { $named.Add($r) } else { Add-AvbUnregistered $r.Entry }; continue }
        foreach ($s in @($r.Groups.Keys)) {
            if (-not $bySuite.Contains($s)) { $bySuite[$s] = @() }
            $bySuite[$s] += @($r.Groups[$s])
        }
    }
    foreach ($s in $suiteOrder) { if ($bySuite.Contains($s)) { Invoke-AvbLocalRun -Label $Label -Suite $s -Entries $bySuite[$s] -ReportDir $ReportDir } }
    foreach ($n in $named) { Invoke-AvbLocalRun -Label $Label -Suite $n.Named.Suite -Entries @($n.Entry) -NamedInvocations @($n.Entry) -ReportDir $ReportDir }
}

# Banner
Write-Host @"
================================================================
  Intel AVB Filter Driver - Test Suite
  Configuration: $Configuration
================================================================
"@ -ForegroundColor Cyan

# Calculate paths
$scriptDir = $PSScriptRoot  # tools/test
$toolsDir = Split-Path $scriptDir -Parent  # tools
$repoRoot = Split-Path $toolsDir -Parent  # repository root
$logsDir = Join-Path $repoRoot "logs"
$testExeDir = Join-Path $repoRoot "build\tools\avb_test\x64\$Configuration"

# Run context of every test this script starts (#486, ADR #552): the build configuration, the same variable the shared
# executor sets for each run.  Generic, never per test; a test that depends on the configuration reads it.
$env:AVB_DRIVER_BUILD = $Configuration

# Test execution tracking
$script:totalTests = 0
$script:passedTests = 0
$script:failedTests = 0
$script:skippedTests = 0   # initialized here; do not rely on implicit $null
$script:testResults = @()

# ===========================
# Precondition Gate -- test signing, Secure Boot, driver, hardware
# ===========================
$precondScript = Join-Path $toolsDir 'setup\Test-Preconditions.ps1'
if (Test-Path $precondScript) {
    Write-Step "Checking test preconditions"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $precondScript -ForTest
    $precondExit = $LASTEXITCODE
    if ($precondExit -eq 1) {
        # #458 (comment 7008463710): recorded as a failure (the run is nonpassing), never a stop - every suite still runs
        # and each test attempts its own setup and reports its actual outcome.
        Write-Host "[PRECONDITIONS] Critical checks failed (see above) --- recorded as a failure; every suite still runs and each test attempts its own setup" -ForegroundColor Red
        $script:totalTests++; $script:failedTests++
        $script:testResults += [PSCustomObject]@{ Name = 'Test-Preconditions.ps1 -ForTest'; Status = 'FAILED(PRECONDITIONS)'; ExitCode = $precondExit }
    }
    # Exit code 2 (warnings only) -- continue with caution
} else {
    Write-Host "[WARN] Test-Preconditions.ps1 not found -- skipping precondition checks." -ForegroundColor Yellow
}

# ===========================
# Feature: Secure Boot Check (from test_secure_boot_compatible.bat)
# ===========================
if ($SecureBootCheck) {
    Write-Step "Checking Secure Boot Status"
    
    try {
        $secureBootEnabled = Confirm-SecureBootUEFI
        if ($secureBootEnabled) {
            Write-Info "Secure Boot is ENABLED - test signing may be blocked"
            Write-Host "  Alternative testing methods:" -ForegroundColor Yellow
            Write-Host "    1. Disable Secure Boot in BIOS/UEFI (recommended for development)" -ForegroundColor Gray
            Write-Host "    2. Use EV code signing certificate" -ForegroundColor Gray
            Write-Host "    3. Test in VM without Secure Boot" -ForegroundColor Gray
        } else {
            Write-Success "Secure Boot is disabled or not supported"
        }
    } catch {
        Write-Info "Could not determine Secure Boot status (may not be supported)"
    }
    
    # Check for test certificate
    $certPath = Join-Path $repoRoot "build\x64\$Configuration\IntelAvbFilter.cer"
    if (Test-Path $certPath) {
        Write-Host "`n  Installing test certificate to Trusted Root..." -ForegroundColor Gray
        try {
            certutil -addstore root $certPath | Out-Null
            Write-Success "Test certificate installed"
        } catch {
            Write-Info "Certificate installation failed (may require manual installation)"
        }
    }
}

# ===========================
# NOTE: -CompileDiagnostics MOVED to Build-Tests.ps1 -BuildDiagnosticTools
# Separation of Concerns: BUILD logic belongs in Build-Tests.ps1, not Run-Tests.ps1
# To compile diagnostic tools, use: .\tools\build\Build-Tests.ps1 -BuildDiagnosticTools
# ===========================

# ===========================
# Feature: Hardware-Only Mode (from test_hardware_only.bat)
# ===========================
if ($HardwareOnly) {
    # Legacy: compiled tests\device_specific\i219\avb_test_i219.c with /DHARDWARE_ONLY=1 into the repository root and
    # started it directly.  The source never references HARDWARE_ONLY (checked 2026-10-29): the program is a registered
    # entry (Mutating:Target, one run per supported adapter).  Since #486 Increment 3 the run is the set HardwareOnly of
    # tests/Registry.json, run in Test 5 through the shared executor before the selected mode.
    Write-Step "Hardware-Only test requested: the set HardwareOnly of tests\Registry.json (runs in Test 5 through the shared executor)"
}

# ===========================
# Test 1: Check Driver Service Status
# ===========================
Write-Step "Checking Driver Service Status"

$service = Get-Service -Name "IntelAvbFilter" -ErrorAction SilentlyContinue
if ($service) {
    Write-Success "Service found: $($service.Status)"
    
    if ($service.Status -ne 'Running') {
        Write-Info "Service is not running. Driver may not be loaded."
    }
} else {
    Write-Failure "Service 'IntelAvbFilter' not found. Driver may not be installed."
    Write-Info "Install driver first: .\tools\setup\Install-Driver.ps1 -Configuration $Configuration -InstallDriver"
}

# ===========================
# Test 2: Enumerate Intel Network Adapters (Detailed)
# ===========================
if (-not $SkipHardwareCheck) {
    Write-Step "Enumerating Intel Network Adapters"
    
    $intelAdapters = Get-NetAdapter | Where-Object {$_.InterfaceDescription -like "*Intel*"}
    
    if ($intelAdapters) {
        Write-Success "Found $($intelAdapters.Count) Intel network adapter(s)"
        
        foreach ($adapter in $intelAdapters) {
            Write-Host "`n  Adapter: $($adapter.InterfaceDescription)" -ForegroundColor White
            Write-Host "    Name: $($adapter.Name)" -ForegroundColor Gray
            Write-Host "    Status: $($adapter.Status)" -ForegroundColor Gray
            Write-Host "    MAC: $($adapter.MacAddress)" -ForegroundColor Gray
            Write-Host "    Speed: $($adapter.LinkSpeed)" -ForegroundColor Gray
            
            # Get hardware ID and identify device
            try {
                $device = Get-PnpDevice -InstanceId $adapter.PnPDeviceID -ErrorAction SilentlyContinue
                if ($device -and $device.HardwareID) {
                    Write-Host "    Hardware ID: $($device.HardwareID[0])" -ForegroundColor Gray
                    
                    # Parse VID/DID
                    if ($device.HardwareID[0] -match 'VEN_([0-9A-F]{4})&DEV_([0-9A-F]{4})') {
                        $vid = $matches[1]
                        $did = $matches[2]
                        Write-Host "    VID: 0x$vid, DID: 0x$did" -ForegroundColor Gray
                        
                        # Identify device type
                        $deviceName = switch ($did) {
                            "1533" { "Intel I210 Gigabit Network Connection" }
                            "153A" { "Intel I217-LM Gigabit Network Connection" }
                            "15BB" { "Intel I219-LM Gigabit Network Connection" }
                            "15BC" { "Intel I219-V Gigabit Network Connection" }
                            "15BD" { "Intel I219-LM Gigabit Network Connection" }
                            "15BE" { "Intel I219-V Gigabit Network Connection" }
                            "15F3" { "Intel I219-LM Gigabit Network Connection" }
                            "15F4" { "Intel I219-V Gigabit Network Connection" }
                            "125B" { "Intel I226-V 2.5GbE Network Connection" }
                            "125C" { "Intel I226-LM 2.5GbE Network Connection" }
                            "1521" { "Intel I350 Gigabit Network Connection" }
                            default { "Unknown Intel Device (0x$did)" }
                        }
                        Write-Host "    Device: $deviceName" -ForegroundColor Cyan
                        
                        # Check if supported
                        $supported = $did -in @("1533", "153A", "15BB", "15BC", "15BD", "15BE", "15F3", "15F4", "125B", "125C", "1521")
                        if ($supported) {
                            Write-Success "    [SUPPORTED] This device is supported by the driver"
                        } else {
                            Write-Info "    [UNSUPPORTED] This device may not be fully supported"
                        }
                    }
                }
            } catch {
                Write-Host "    Could not retrieve hardware details" -ForegroundColor DarkGray
            }
        }
    } else {
        Write-Failure "No Intel network adapters found"
        Write-Info "The driver requires Intel Ethernet hardware to function"
    }
}

# ===========================
# Test 3: Check Device Node Access
# ===========================
Write-Step "Testing Device Node Access"

$devicePath = "\\.\IntelAvbFilter"

# Use Win32 CreateFile API (device nodes don't work with FileStream)
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class DeviceAccess {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CreateFile(
        string lpFileName,
        uint dwDesiredAccess,
        uint dwShareMode,
        IntPtr lpSecurityAttributes,
        uint dwCreationDisposition,
        uint dwFlagsAndAttributes,
        IntPtr hTemplateFile);
        
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);
    
    public const uint GENERIC_READ = 0x80000000;
    public const uint GENERIC_WRITE = 0x40000000;
    public const uint OPEN_EXISTING = 3;
    public const uint FILE_ATTRIBUTE_NORMAL = 0x80;
    public static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);
}
"@

try {
    $handle = [DeviceAccess]::CreateFile(
        $devicePath,
        [DeviceAccess]::GENERIC_READ -bor [DeviceAccess]::GENERIC_WRITE,
        0,
        [IntPtr]::Zero,
        [DeviceAccess]::OPEN_EXISTING,
        [DeviceAccess]::FILE_ATTRIBUTE_NORMAL,
        [IntPtr]::Zero
    )
    
    if ($handle -ne [DeviceAccess]::INVALID_HANDLE_VALUE) {
        [DeviceAccess]::CloseHandle($handle) | Out-Null
        Write-Success "Device node accessible: $devicePath"
    } else {
        $lastError = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
        Write-Failure "Cannot access device node: $devicePath"
        Write-Info "Win32 Error Code: $lastError"
        Write-Info "Driver may not be loaded or device not created"
    }
} catch {
    Write-Failure "Cannot access device node: $devicePath"
    Write-Info "Error: $($_.Exception.Message)"
    Write-Info "Driver may not be loaded or installed correctly"
}

# ===========================
# Test 4: Locate Test Executables
# ===========================
Write-Step "Locating Test Executables"

# #458: a missing or empty test directory is recorded (nonpassing) and dispatch continues - the runner reports each
# missing binary as FAILED(BUILD) without pretending it ran, and script entries that need no binary still run.
$availableTests = @()
if (-not (Test-Path $testExeDir)) {
    Write-Failure "Test directory not found: $testExeDir --- recorded as a failure; every suite still runs and reports each missing binary"
    Write-Info "Build tests first: .\tools\build\Build-Driver.ps1 -Configuration $Configuration -BuildTests"
    $script:totalTests++; $script:failedTests++
    $script:testResults += [PSCustomObject]@{ Name = $testExeDir; Status = 'FAILED(BUILD): test directory not found'; ExitCode = 'N/A' }
} else {
    $availableTests = @(Get-ChildItem -Path $testExeDir -Filter "*.exe" -ErrorAction SilentlyContinue)
    if ($availableTests.Count -eq 0) {
        Write-Failure "No test executables found in: $testExeDir --- recorded as a failure; every suite still runs and reports each missing binary"
        $script:totalTests++; $script:failedTests++
        $script:testResults += [PSCustomObject]@{ Name = $testExeDir; Status = 'FAILED(BUILD): no test executables'; ExitCode = 'N/A' }
    }
}

Write-Success "Found $($availableTests.Count) test executable(s)"
foreach ($test in $availableTests) {
    Write-Host "  [OK] $($test.Name) ($($test.Length) bytes)" -ForegroundColor Green
}

# ===========================
# Test 5: Execute Tests -- through the shared executor tools\lib\AvbTestExecution.ps1 only
# ===========================
#   -Suite S [-TestExecutable X [-TestArgs A]]  the registered suite S of tests/Registry.json, all its entries or the entry
#                                    'X A' of it (-ResultsJson names the results document, -PriorResultsDir earlier ones)
#   -TestExecutable X [-TestArgs A]  the registered runner entry 'X A' in the suite that lists or declares it; an
#                                    unregistered program fails closed (inventory gap, TEST-COMPLETE) and never runs
#   -Quick                           PARTIAL / SMOKE run: the set Quick of tests/Registry.json - its static verification,
#                                    then its entries per suite in the full-run order, then its members without a runner
#                                    suite by their exact names; its success never satisfies HIL coverage
#   -HardwareOnly                    before the selected mode: the set HardwareOnly of tests/Registry.json, as -Quick
#   -Full, or no mode switch         FULL run (the legacy default ran every test): the set StaticVerification, then the
#                                    suites with suites[].fullRunOrder in that order (Unit, HardwareUnit,
#                                    HardwareIntegration: the only hardware suites, as in hil.yml and LocalSuites),
#                                    chained through -PriorResultsDir
#                                    (#486 Increment 3: sets and order are registry data; this script keeps no list)
# Not done here any more: the legacy EventLog subscription refresh before *event_log* tests (EventLog restart, which can
# detach the filter, then an IntelAvbFilter service start) - an ungated service change outside the machine lock and
# without restoration.  test_event_log is gate-BLOCKED (Mutating); its setup is an open requirement in $HilTestSafety.
$ReportDir = Join-Path $logsDir ("RunTests_{0}_{1}" -f $Configuration, (Get-Date -Format 'yyyyMMdd_HHmmss'))
New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null
$runnerRegistry = Get-AvbRunnerRegistry
$suiteOrder = Get-AvbRunnerSuiteOrder
Write-Info "Executor: $executorLib   Report: $ReportDir"

function Add-AvbUnregistered([string]$Entry) {
    # A classified non-test program (e.g. a Diagnostic tool) is not an inventory gap: report its classification.
    # Never executed and never a pass either way.
    $c = (Get-AvbArtifactClassification)[(($Entry -split '\s+')[0])]
    if ($c) {
        $kind = ($c -split ':')[0].Trim().ToUpperInvariant()
        Write-Failure "[NOT_EXECUTED] '$Entry' is classified '$c' (artifact.classification in tests\Registry.json): not a test program, never executed by the runners"
        $status = "NOT_EXECUTED($kind)"
    } else {
        Write-Failure "[BLOCKED] '$Entry' is not a registered runner entry (no scheduled, coverage-gap or attended-only suite membership in tests\Registry.json) - inventory gap, not executed"
        $status = 'BLOCKED(UNREGISTERED)'
    }
    $script:totalTests++; $script:failedTests++
    $script:testResults += [PSCustomObject]@{ Name = $Entry; Status = $status; ExitCode = 'N/A' }
}

if ($HardwareOnly) { Invoke-AvbSetRun -Set 'HardwareOnly' -Label 'hardware-only' }

if ($Suite) {
    # The suite as registered; an explicitly named entry is passed with its arguments as given and resolved by the run
    # against the suite's own memberships (a bare program stands for all its registered modes of the suite).
    $suiteEntries = @(if ($TestExecutable) { ("$TestExecutable $TestArgs").Trim() })
    Write-Step "Running Suite $Suite$(if ($suiteEntries.Count) { ': ' + $suiteEntries[0] }) (shared executor)"
    Invoke-AvbLocalRun -Label $(if ($suiteEntries.Count) { $suiteEntries[0] } else { 'suite' }) -Suite $Suite -Entries $suiteEntries -ReportDir $ReportDir -ResultsDocument $ResultsJson
} elseif ($TestExecutable) {
    Write-Step "Running Specific Test: $TestExecutable $TestArgs (shared executor)"
    $r = Resolve-AvbRunnerEntry -Name $TestExecutable -Arguments $TestArgs -Registry $runnerRegistry
    # One run per suite: it runs the entries one after another, a failing one never stops the next (#473)
    if ($r.Suite) { foreach ($s in @($r.Groups.Keys)) { Invoke-AvbLocalRun -Label $r.Entry -Suite $s -Entries @($r.Groups[$s]) -ReportDir $ReportDir } }
    elseif ($r.Named) { Invoke-AvbLocalRun -Label $r.Entry -Suite $r.Named.Suite -Entries @($r.Entry) -NamedInvocations @($r.Entry) -ReportDir $ReportDir }
    else { Add-AvbUnregistered $r.Entry }
} elseif ($Quick) {
    Write-Step "Running Quick Verification Tests -- PARTIAL / SMOKE RUN (never satisfies HIL coverage)"
    Invoke-AvbSetRun -Set 'Quick' -Label 'quick (partial)'
    Write-Host "`n  [PARTIAL] Quick run only - HIL coverage requires the full run (-Full: Unit + all four hardware suites)" -ForegroundColor Yellow
} else {
    Write-Step "Running Full Test Suite: static verification + $($suiteOrder -join ', ')"
    Invoke-AvbStaticVerification -Members (Get-AvbRunnerSet 'StaticVerification').Static
    foreach ($s in $suiteOrder) { Invoke-AvbLocalRun -Label 'full' -Suite $s -ReportDir $ReportDir }
}
foreach ($d in $script:LocalRuns) { Write-Info ("Suite {0} [{1}] exit {2}: {3}" -f $d.Suite, $d.Label, $d.Exit, $d.Results) }

# ===========================
# Optional: Collect Logs
# ===========================
if ($CollectLogs) {
    Write-Step "Collecting Event Logs"
    
    $logDir = Join-Path $repoRoot "logs"
    if (-not (Test-Path $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $logFile = Join-Path $logDir "test_logs_$timestamp.txt"
    
    Write-Host "Saving logs to: $logFile" -ForegroundColor Gray
    
    # Get System event log entries
    Get-EventLog -LogName System -Source "IntelAvbFilter" -Newest 50 -ErrorAction SilentlyContinue | 
        Format-List TimeGenerated, EntryType, Message | 
        Out-File $logFile
    
    Write-Success "Logs saved to: $logFile"
}

# ===========================
# Test Summary
# ===========================
Write-Host "`n" -NoNewline
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "                       TEST SUMMARY" -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan

# Determine overall status
$hasService = (Get-Service -Name "IntelAvbFilter" -ErrorAction SilentlyContinue) -ne $null
$intelAdapters = Get-NetAdapter | Where-Object {$_.InterfaceDescription -like "*Intel*"} -ErrorAction SilentlyContinue
$hasIntelHw = $intelAdapters.Count -gt 0

# Check device node using same Win32 API as the test above
$hasDeviceNode = $false
try {
    $handle = [DeviceAccess]::CreateFile(
        "\\.\IntelAvbFilter",
        [DeviceAccess]::GENERIC_READ -bor [DeviceAccess]::GENERIC_WRITE,
        0,
        [IntPtr]::Zero,
        [DeviceAccess]::OPEN_EXISTING,
        [DeviceAccess]::FILE_ATTRIBUTE_NORMAL,
        [IntPtr]::Zero
    )
    
    if ($handle -ne [DeviceAccess]::INVALID_HANDLE_VALUE) {
        [DeviceAccess]::CloseHandle($handle) | Out-Null
        $hasDeviceNode = $true
    }
} catch {
    $hasDeviceNode = $false
}

$hasTests = (Get-ChildItem -Path $testExeDir -Filter "*.exe" -ErrorAction SilentlyContinue).Count -gt 0

# ===========================
# Infrastructure Status
# ===========================
Write-Host "`nInfrastructure Status:" -ForegroundColor Yellow
if ($hasService) {
    $svc = Get-Service -Name "IntelAvbFilter"
    Write-Host "  [OK] Driver service: $($svc.Status)" -ForegroundColor Green
} else {
    Write-Host "  [FAIL] Driver service not found" -ForegroundColor Red
}

if ($hasIntelHw) {
    Write-Host "  [OK] Intel adapters: $($intelAdapters.Count) detected" -ForegroundColor Green
} else {
    Write-Host "  [FAIL] No Intel network adapters detected" -ForegroundColor Red
}

if ($hasDeviceNode) {
    Write-Host "  [OK] Device node: Accessible" -ForegroundColor Green
} else {
    Write-Host "  [FAIL] Device node: Not created" -ForegroundColor Red
}

if ($hasTests) {
    $testCount = (Get-ChildItem -Path $testExeDir -Filter "*.exe" -ErrorAction SilentlyContinue).Count
    Write-Host "  [OK] Test executables: $testCount available" -ForegroundColor Green
} else {
    Write-Host "  [WARN] Test executables: Not built" -ForegroundColor Yellow
}

# ===========================
# Test Execution Results
# ===========================
if ($script:totalTests -gt 0) {
    Write-Host "`nTest Execution Results:" -ForegroundColor Yellow
    Write-Host "  Total Tests Run:    $($script:totalTests)" -ForegroundColor Cyan
    
    if ($script:passedTests -gt 0) {
        Write-Host "  OK Passed:          $($script:passedTests)" -ForegroundColor Green
    }
    if ($script:failedTests -gt 0) {
        Write-Host "  X Failed:          $($script:failedTests)" -ForegroundColor Red
        $notStarted = @($script:testResults | Where-Object { $_.Status -eq 'NOT_STARTED' }).Count
        if ($notStarted -gt 0) { Write-Host "    of which NOT STARTED (no process started, no functional result): $notStarted" -ForegroundColor Red }
    }
    if ($script:skippedTests -gt 0) {
        Write-Host "  o Skipped:         $($script:skippedTests)" -ForegroundColor Yellow
    }
    
    # Calculate success rate
    $successRate = [math]::Round(($script:passedTests / $script:totalTests) * 100, 1)
    Write-Host "  Success Rate:       $successRate%" -ForegroundColor $(if ($successRate -eq 100) { "Green" } elseif ($successRate -ge 80) { "Yellow" } else { "Red" })
    
    # Show failed tests details if any
    if ($script:failedTests -gt 0) {
        Write-Host "`n  Failed Tests:" -ForegroundColor Red
        $script:testResults | Where-Object { $_.Status -ne "PASSED" } | ForEach-Object {
            Write-Host "    - $($_.Name) [$($_.Status)] (Exit code: $($_.ExitCode))" -ForegroundColor Red
        }
    }
}

# ===========================
# Overall Assessment
# ===========================
Write-Host "`nOverall Assessment:" -ForegroundColor Yellow

# Determine overall status
$infraOK = $hasService -and $hasIntelHw -and $hasDeviceNode
$testsOK = $script:totalTests -eq 0 -or ($script:failedTests -eq 0 -and $script:totalTests -gt 0)

if ($infraOK -and $testsOK) {
    Write-Host "  => ALL SYSTEMS OPERATIONAL!" -ForegroundColor Green
    if ($script:totalTests -gt 0) {
        Write-Host "     Infrastructure validated, $($script:totalTests) tests passed." -ForegroundColor Green
    } else {
        Write-Host "     Infrastructure validated, ready for testing." -ForegroundColor Green
    }
} elseif ($infraOK -and -not $testsOK) {
    Write-Host "  => INFRASTRUCTURE OK, BUT TESTS FAILED" -ForegroundColor Yellow
    Write-Host "     Driver installed, but $($script:failedTests) test(s) failed." -ForegroundColor Yellow
    Write-Host "     Review test output above for details." -ForegroundColor Yellow
} elseif (-not $infraOK -and $testsOK) {
    if ($hasService -and -not $hasIntelHw) {
        Write-Host "  => DRIVER INSTALLED BUT NO INTEL HARDWARE" -ForegroundColor Yellow
        Write-Host "     The driver requires Intel Ethernet hardware." -ForegroundColor Yellow
    } elseif (-not $hasService) {
        Write-Host "  => DRIVER NOT PROPERLY INSTALLED" -ForegroundColor Red
        Write-Host "     The driver service is not installed or registered." -ForegroundColor Red
        Write-Host "`n  Try:" -ForegroundColor Cyan
        Write-Host "    .\tools\setup\Install-Driver.ps1 -Configuration $Configuration -InstallDriver" -ForegroundColor White
    } else {
        Write-Host "  => PARTIAL INSTALLATION" -ForegroundColor Yellow
        Write-Host "     The driver is installed but not fully functional." -ForegroundColor Yellow
    }
} else {
    Write-Host "  => INFRASTRUCTURE AND TESTS FAILED" -ForegroundColor Red
    Write-Host "     Both infrastructure and test execution have issues." -ForegroundColor Red
}

Write-Host "`n"

# ===========================
# Interactive Test Prompt -- removed 2026-10-29 (TEST-HILPATH-001): it ran every *.exe of the test directory
# directly.  Running this script without a mode switch now IS the full run (all registered suites, gated).
# ===========================

Write-Host "For detailed kernel debug output, use DebugView:" -ForegroundColor Cyan
Write-Host "  https://docs.microsoft.com/en-us/sysinternals/downloads/debugview" -ForegroundColor White
Write-Host ""

Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  Test Suite Complete!" -ForegroundColor Green
Write-Host "================================================================" -ForegroundColor Cyan

# ===========================
# Propagate exit code
# Exit codes:
#   0 = PASS      -- all tests passed (or no tests were run as a deliberate no-op)
#   1 = FAIL      -- at least one test failed, blocked, or reported CLEANUP_FAILED
#   2 = SKIP_ONLY -- tests ran but all produced SKIP_NO_TESTS (no hardware/device)
# ===========================
if ($script:failedTests -gt 0) {
    exit 1
} elseif ($script:passedTests -eq 0 -and $script:skippedTests -gt 0) {
    exit 2
} else {
    exit 0
}
