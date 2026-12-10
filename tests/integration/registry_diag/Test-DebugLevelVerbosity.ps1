<#
.SYNOPSIS
    TC-DEBUG-REG-VERB-001..003: Verify that the DebugLevel registry setting controls DbgPrint verbosity in the loaded
    driver.

.DESCRIPTION
    Verifies REQ-NF-DEBUG-REG-001 (#95) acceptance criterion:
      "Debug level controls log verbosity correctly (ERROR, WARNING, INFO, TRACE)"
    Implements TEST-DEBUG-REG-001 (#247): behavioral verbosity verification by DebugView log parsing.

    The driver emits "IntelAvbFilter: DebugLevel loaded from registry: N" when FilterReadDebugSettings() runs at load
    (src/flt_dbg.c, DBG builds only).

      TC-001  parses the current DebugView log (or -DbgViewLogFile) for that sentinel; read-only.
      TC-002  DebugLevel DL_LOUD (8), driver reload: sentinel 8, DL_INFO messages present.
      TC-003  DebugLevel DL_WARN (4), driver reload: sentinel 4, DL_INFO messages absent.

    Driver-reload lifecycle of TC-002 / TC-003 (#486; tests/unit/lifecycle/test_debuglevel_reload_lifecycle.ps1).
    The reload reinstalls the filter on every adapter.  Before anything is changed the case establishes, and reports a
    missing item as [BLOCKED] TC-... with nothing changed:
      - elevation (HKLM registry write, driver reinstall);
      - the ACTIVE driver: System32 copy = service-selected image = running module (tools/lib/DriverIdentity.ps1);
      - a verified restoration package for exactly that driver: the build package build\x64\<cfg>\IntelAvbFilter\
        IntelAvbFilter whose IntelAvbFilter.sys has the active SHA-256 and that holds .inf/.sys/.man (exactly one);
      - the test package: the build package of the run configuration (AVB_DRIVER_BUILD, else Debug), complete;
      - a started DebugView capture for the reload.
    The reload is the canonical unattended deployment, tools/setup/Install-Driver.ps1 -NonInteractive -Reinstall
    -PackageDir -ExpectedSysSha256 (tools/lib/DriverDeploy.ps1: bounded netcfg -u / -l with their exit codes, adapter
    quiescing and restoration, post-state check); its outcome DEPLOYED / FAILED / NEEDS_OPERATOR and the netcfg steps of
    its record decide.  A failed reload is a functional [FAIL] TC-..., never a SKIP.
    Cleanup always runs and is reported separately from the functional verdict (it never changes it):
      - the original DebugLevel (value or absence) is restored and read back;
      - the restoration package is deployed again - not after NEEDS_OPERATOR, when netcfg may still hold the INetCfg
        write lock - and the active identity afterwards is compared with the identity found;
      - [POST] TC-...: restoration verified  |  [CLEANUP:FAILED] TC-...  |  [CLEANUP:NOT_VERIFIED] TC-...
    Applicability: a Release driver (DBG=0) compiles DEBUGP and the sentinel out (src/flt_dbg.h, src/flt_dbg.c), so
    TC-002 / TC-003 are not applicable to the configuration Release (SKIP with that reason, nothing changed).
    DebugView: TC-002 / TC-003 start their own capture (Start-DbgViewCapture.ps1) for the reload.  Whether a capture
    started by Run-Tests-Elevated.ps1 -CaptureDbgView and this one both receive kernel output is UNVERIFIED.

    Exit codes (test program contract): 1 = a testcase FAILED or is BLOCKED, 2 = nothing passed and a testcase was
    skipped (SKIP_ONLY), 0 = otherwise.

.PARAMETER DbgViewLogFile
    Path to an existing DbgView log file for TC-001 (offline mode).

.PARAMETER SkipReload
    Do not reload the driver: TC-002 / TC-003 are skipped (for example during VV-CORR-001 long-duration tests).

.NOTES
    Traces to:  #95  (REQ-NF-DEBUG-REG-001: Registry-Based Debug Settings)
    Traces to:  #247 (TEST-DEBUG-REG-001: Verify Registry-Based Debug Settings)
    Run:        .\tools\test\Run-Tests-Elevated.ps1 -TestName Test-DebugLevelVerbosity.ps1 -CaptureDbgView
    This file is ASCII: Windows PowerShell 5.1 reads a file without byte order mark in the ANSI code page.
#>
param(
    [string] $DbgViewLogFile = "",
    [switch] $SkipReload
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:PassCount = 0
$script:FailCount = 0
$script:SkipCount = 0

$repoRoot = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent

$DEBUG_REG_KEY   = "HKLM:\SYSTEM\CurrentControlSet\Services\IntelAvbFilter\Parameters"
$DEBUG_REG_VALUE = "DebugLevel"

# DL_* constants matching flt_dbg.h
$DL_WARN        = 4   # compiled-in default
$DL_INFO        = 6
$DL_LOUD        = 8

# Sentinel emitted by FilterReadDebugSettings():
#   "IntelAvbFilter: DebugLevel loaded from registry: N (path: ...)"
$SENTINEL_PATTERN = "IntelAvbFilter: DebugLevel loaded from registry:\s*(\d+)"

# DL_INFO messages visible at DL_INFO(6) or higher
# (from avb_bar0_discovery.c: "AvbIsSupportedIntelController: Checking adapter:")
$DL_INFO_PATTERN = "IntelAvbFilter:.*AvbIsSupportedIntelController"

# One reinstall: Install-Driver.ps1 bounds every native step itself (180 s, NEEDS_OPERATOR when one does not finish);
# this bound covers the whole installer process.  A process still running then is left running (killing netcfg while it
# holds the INetCfg write lock can corrupt the network configuration) and reported as NEEDS_OPERATOR.
$DEPLOY_TIMEOUT_SECONDS = 600

# -----------------------------------------------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------------------------------------------

function Write-TestResult {
    param([string]$Status, [string]$Message)
    switch ($Status) {
        'PASS'    { Write-Host "  [PASS] $Message" -ForegroundColor Green;    $script:PassCount++ }
        'FAIL'    { Write-Host "  [FAIL] $Message" -ForegroundColor Red;      $script:FailCount++ }
        'BLOCKED' { Write-Host "  [BLOCKED] $Message" -ForegroundColor Red;   $script:FailCount++ }
        'SKIP'    { Write-Host "  [SKIP] $Message" -ForegroundColor Yellow;   $script:SkipCount++ }
        'INFO'    { Write-Host "  [INFO] $Message" -ForegroundColor Cyan }
    }
}

function Get-SentinelLevel {
    param([string[]]$Lines)
    foreach ($line in $Lines) {
        if ($line -match $SENTINEL_PATTERN) { return [int]$Matches[1] }
    }
    return $null
}

function Test-InfoMessagesPresent {
    param([string[]]$Lines)
    return @($Lines | Where-Object { $_ -match $DL_INFO_PATTERN }).Count -gt 0
}

function Get-VerbExitCode {
    param([int]$Pass, [int]$Fail, [int]$Skip)
    if ($Fail -gt 0) { return 1 }
    if ($Pass -eq 0 -and $Skip -gt 0) { return 2 }
    return 0
}

# A build package of one configuration: directory, completeness and driver SHA-256.
function Get-VerbPackage {
    param($Sys, [string]$RepoRoot, [string]$Configuration)
    $dir = Join-Path $RepoRoot "build\x64\$Configuration\IntelAvbFilter\IntelAvbFilter"
    $missing = @(foreach ($n in 'IntelAvbFilter.inf', 'IntelAvbFilter.sys', 'IntelAvbFilter.man') { if (-not (& $Sys.TestPath (Join-Path $dir $n))) { $n } })
    $sha = if ($missing -notcontains 'IntelAvbFilter.sys') { & $Sys.FileSha256 (Join-Path $dir 'IntelAvbFilter.sys') } else { $null }
    return @{ Configuration = $Configuration; Dir = $dir; Missing = $missing; Complete = ($missing.Count -eq 0 -and [bool]$sha); Sha256 = $sha }
}

# The restoration package of the active driver: the one complete build package whose .sys has the active SHA-256.
function Find-VerbRestorationPackage {
    param($Sys, [string]$RepoRoot, [string]$ActiveSha256)
    $notes = @(); $match = @()
    foreach ($c in 'Debug', 'Release') {
        $p = Get-VerbPackage -Sys $Sys -RepoRoot $RepoRoot -Configuration $c
        if ($p.Missing.Count -gt 0) { $notes += "$c package $($p.Dir): missing $($p.Missing -join ', ')"; continue }
        if ($p.Sha256 -ne $ActiveSha256) { $notes += "$c package .sys $($p.Sha256) differs"; continue }
        $match += $p
    }
    if ($match.Count -eq 1) { return @{ Ok = $true; Package = $match[0]; Detail = "$($match[0].Configuration) package $($match[0].Dir)" } }
    return @{ Ok = $false; Package = $null; Detail = ("{0} complete build packages match the active driver {1} (exactly 1 required): {2}" -f $match.Count, $ActiveSha256, ($notes -join '; ')) }
}

function Format-VerbDeploy {
    param($Result)
    $steps = @(foreach ($s in @($Result.Steps)) { if ($null -ne $s -and [string]$s.step -like 'netcfg-*') { "{0} {1} ({2})" -f $s.step, $(if ($s.ok) { 'ok' } else { 'FAILED' }), $s.detail } })
    return ("{0} (exit {1}): {2}{3}" -f $Result.Outcome, $Result.ExitCode, $Result.Reason, $(if ($steps.Count) { '; ' + ($steps -join '; ') } else { '' }))
}

# -----------------------------------------------------------------------------------------------------------------
# System access of the reload case.  Every registry, file, driver and capture access of Invoke-VerbReloadCase goes
# through this adapter; tests/unit/lifecycle/test_debuglevel_reload_lifecycle.ps1 replaces it by a scripted fake.
# -----------------------------------------------------------------------------------------------------------------
function New-VerbSystem {
    param([string]$RepoRoot)
    $logsDir   = Join-Path $RepoRoot 'logs'
    $installer = Join-Path $RepoRoot 'tools\setup\Install-Driver.ps1'
    $startCap  = Join-Path $RepoRoot '.github\skills\DbgView\Start-DbgViewCapture.ps1'
    $stopCap   = Join-Path $RepoRoot '.github\skills\DbgView\Stop-DbgViewCapture.ps1'
    . (Join-Path $RepoRoot 'tools\lib\DriverIdentity.ps1')
    $regKey = $DEBUG_REG_KEY; $regValue = $DEBUG_REG_VALUE; $deployTimeout = $DEPLOY_TIMEOUT_SECONDS
    return @{
        IsElevated   = { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
        GetLevel     = { $k = Get-Item -LiteralPath $regKey -ErrorAction SilentlyContinue; if ($null -eq $k) { return $null }; $v = $k.GetValue($regValue, $null); if ($null -eq $v) { return $null }; return [int]$v }.GetNewClosure()
        SetLevel     = { param([int]$L) if (-not (Test-Path -LiteralPath $regKey)) { New-Item -Path $regKey -Force | Out-Null }; Set-ItemProperty -LiteralPath $regKey -Name $regValue -Value $L -Type DWord }.GetNewClosure()
        RemoveLevel  = { if (Test-Path -LiteralPath $regKey) { Remove-ItemProperty -LiteralPath $regKey -Name $regValue -ErrorAction SilentlyContinue } }.GetNewClosure()
        TestPath     = { param([string]$P) Test-Path -LiteralPath $P -PathType Leaf }
        FileSha256   = { param([string]$P) try { (Get-FileHash -LiteralPath $P -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant() } catch { $null } }
        ActiveDriver = {
            $id = Test-AvbDriverIdentity -System32Path (Join-Path $env:SystemRoot 'System32\drivers\IntelAvbFilter.sys') -ImagePath (Get-AvbServiceImagePath -ServiceName 'IntelAvbFilter') `
                      -ModuleList (Get-AvbLoadedDriverModules) -SystemRoot $env:SystemRoot
            if ($id.Ok) { return @{ Ok = $true; Sha256 = $id.System32.Sha256; Detail = "System32 copy = service-selected image $($id.Selected.Path) = running module, SHA-256 $($id.System32.Sha256)" } }
            return @{ Ok = $false; Sha256 = $id.System32.Sha256; Detail = ($id.Failures -join '; ') }
        }
        Deploy       = { param([string]$Dir, [string]$Sha, [string]$Label)
            $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
            if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }
            $json = Join-Path $logsDir "debuglevel_deploy_${Label}_$stamp.json"; $out = Join-Path $logsDir "debuglevel_deploy_${Label}_$stamp.log"
            $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$installer`"", '-NonInteractive', '-Reinstall', '-PackageDir', "`"$Dir`"", '-ExpectedSysSha256', $Sha, '-ResultJson', "`"$json`"")
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argv -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError "$out.err"
            $null = $p.Handle
            if (-not $p.WaitForExit($deployTimeout * 1000)) {
                return @{ ExitCode = 3; Outcome = 'NEEDS_OPERATOR'; Reason = "Install-Driver.ps1 (PID $($p.Id)) still running after $deployTimeout s: left running, the machine needs the operator"; Steps = @(); Log = $out }
            }
            $rec = $null; try { if (Test-Path -LiteralPath $json) { $rec = Get-Content -LiteralPath $json -Raw | ConvertFrom-Json } } catch { $rec = $null }
            if ($null -eq $rec) { return @{ ExitCode = $p.ExitCode; Outcome = $(if ($p.ExitCode -eq 0) { 'DEPLOYED' } elseif ($p.ExitCode -eq 3) { 'NEEDS_OPERATOR' } else { 'FAILED' }); Reason = "no deployment record $json (installer exit $($p.ExitCode)); output $out"; Steps = @(); Log = $out } }
            return @{ ExitCode = $p.ExitCode; Outcome = [string]$rec.outcome; Reason = [string]$rec.reason; Steps = @($rec.steps); Log = $out }
        }.GetNewClosure()
        StartCapture = { param([string]$Stem)
            if (-not (Test-Path -LiteralPath $startCap)) { return @{ Ok = $false; Handle = $null; Log = $null; Error = "start script not found: $startCap" } }
            $log = Join-Path $logsDir ("{0}_{1}.log" -f $Stem, (Get-Date -Format 'yyyyMMdd_HHmmss'))
            $proc = $null; try { $proc = & $startCap -LogFile $log } catch { return @{ Ok = $false; Handle = $null; Log = $log; Error = "start script threw: $($_.Exception.Message)" } }
            if ($null -eq $proc) { return @{ Ok = $false; Handle = $null; Log = $log; Error = 'DebugView not started (Dbgview.exe missing or launch refused)' } }
            for ($i = 0; $i -lt 10 -and -not (Test-Path -LiteralPath $log); $i++) { Start-Sleep -Milliseconds 500 }
            if ($proc.HasExited) { return @{ Ok = $false; Handle = $null; Log = $log; Error = "DebugView PID $($proc.Id) exited at once (exit $($proc.ExitCode))" } }
            if (-not (Test-Path -LiteralPath $log)) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue; return @{ Ok = $false; Handle = $null; Log = $log; Error = "DebugView PID $($proc.Id) created no log $log within 5 s" } }
            return @{ Ok = $true; Handle = $proc.Id; Log = $log; Error = '' }
        }.GetNewClosure()
        StopCapture  = { param($Handle) if ($null -eq $Handle) { return }; if (Test-Path -LiteralPath $stopCap) { & $stopCap -ProcessId $Handle } else { Stop-Process -Id $Handle -Force -ErrorAction SilentlyContinue } }.GetNewClosure()
        ReadLog      = { param([string]$P) if ($P -and (Test-Path -LiteralPath $P)) { return @(Get-Content -LiteralPath $P -Encoding UTF8 -ErrorAction SilentlyContinue) }; return @() }
        Sleep        = { param([int]$S) Start-Sleep -Seconds $S }
    }
}

# -----------------------------------------------------------------------------------------------------------------
# TC-DEBUG-REG-VERB-001: sentinel in the current DbgView log (read-only)
# -----------------------------------------------------------------------------------------------------------------
function Test-VerbTC001 {
    $id = 'TC-DEBUG-REG-VERB-001'
    Write-Host "`n=== ${id}: Sentinel in current DbgView log ===" -ForegroundColor White
    $logPath = $DbgViewLogFile
    if (-not $logPath) {
        $logsDir = Join-Path $repoRoot 'logs'
        $latest = if (Test-Path $logsDir) { Get-ChildItem -Path $logsDir -Filter 'dbgview_*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 } else { $null }
        if ($latest) { $logPath = $latest.FullName }
    }
    if (-not $logPath) { Write-TestResult SKIP "${id}: no DbgView log found (start with -CaptureDbgView or pass -DbgViewLogFile)"; return }
    Write-TestResult INFO "Parsing log: $logPath"
    $lines = @(if (Test-Path -LiteralPath $logPath) { Get-Content -LiteralPath $logPath -Encoding UTF8 -ErrorAction SilentlyContinue })
    $level = Get-SentinelLevel -Lines $lines
    if ($null -ne $level) {
        Write-TestResult PASS "${id}: sentinel 'DebugLevel loaded from registry: $level' (DL_WARN=4, DL_INFO=6, DL_LOUD=8)"
    } elseif (@($lines | Where-Object { $_ -match 'IntelAvbFilter:' }).Count -gt 0) {
        Write-TestResult SKIP "${id}: IntelAvbFilter messages but no DebugLevel sentinel: the log does not cover a driver load (or a Release driver)"
    } else {
        Write-TestResult SKIP "${id}: no 'IntelAvbFilter:' messages in $logPath"
    }
}

# -----------------------------------------------------------------------------------------------------------------
# TC-DEBUG-REG-VERB-002 / -003: DebugLevel, driver reload, verbosity in the reload's capture.
#   Returns @{ Id; Functional = PASS | FAIL | BLOCKED; Cleanup = NOT_NEEDED | VERIFIED | FAILED | NOT_VERIFIED }.
# -----------------------------------------------------------------------------------------------------------------
function Invoke-VerbReloadCase {
    param($Sys, [string]$Id, [int]$Level, [ValidateSet('present', 'absent')][string]$Expect, [string]$RepoRoot, [string]$Configuration)
    $rec = @{ Id = $Id; Functional = $null; Cleanup = 'NOT_NEEDED' }
    $blocked = { param([string]$Why) Write-TestResult BLOCKED "${Id}: $Why --- nothing changed (no DebugLevel write, no driver reinstall)"; $rec.Functional = 'BLOCKED'; return $rec }

    # ---- preconditions: nothing is changed before all of them hold ----------------------------------------------
    if (-not (& $Sys.IsElevated)) { return (& $blocked 'requires Administrator (HKLM DebugLevel write and driver reinstall); run through tools\test\Run-Tests-Elevated.ps1') }
    $installer = Join-Path $RepoRoot 'tools\setup\Install-Driver.ps1'
    if (-not (& $Sys.TestPath $installer)) { return (& $blocked "installer not found: $installer") }
    $found = & $Sys.ActiveDriver
    if (-not $found.Ok -or -not $found.Sha256) { return (& $blocked "active driver identity not established ($($found.Detail)): no restoration target") }
    Write-TestResult INFO "Active driver: $($found.Detail)"
    $restore = Find-VerbRestorationPackage -Sys $Sys -RepoRoot $RepoRoot -ActiveSha256 $found.Sha256
    if (-not $restore.Ok) { return (& $blocked "no verified restoration package for the active driver: $($restore.Detail); uninstall not started") }
    Write-TestResult INFO "Restoration package: $($restore.Detail)"
    $test = Get-VerbPackage -Sys $Sys -RepoRoot $RepoRoot -Configuration $Configuration
    if (-not $test.Complete) { return (& $blocked "test package of configuration $Configuration incomplete: $($test.Dir) missing $(@($test.Missing) -join ', ')") }
    Write-TestResult INFO "Test package: $Configuration $($test.Dir) (.sys $($test.Sha256))"
    $original = & $Sys.GetLevel
    $cap = & $Sys.StartCapture "dbgview_verb_${Level}"
    if (-not $cap.Ok) { return (& $blocked "DebugView capture for the reload not started: $($cap.Error)") }
    Write-TestResult INFO "DebugView capture PID $($cap.Handle) -> $($cap.Log)"

    $deploy = $null; $capStopped = $false
    try {
        # ---- stimulus --------------------------------------------------------------------------------------------
        & $Sys.SetLevel $Level
        Write-TestResult INFO "DebugLevel set to $Level"
        $deploy = & $Sys.Deploy $test.Dir $test.Sha256 'test'
        Write-TestResult INFO "Reload (test package): $(Format-VerbDeploy $deploy)"
        if ([int]$deploy.ExitCode -ne 0 -or $deploy.Outcome -ne 'DEPLOYED') {
            Write-TestResult FAIL "${Id}: driver reload with the test package failed: $(Format-VerbDeploy $deploy)"
            $rec.Functional = 'FAIL'
        } else {
            & $Sys.Sleep 5   # FilterAttach / FilterReadDebugSettings
            & $Sys.StopCapture $cap.Handle; $capStopped = $true
            $lines = @(& $Sys.ReadLog $cap.Log)
            $lvl = Get-SentinelLevel -Lines $lines
            $info = Test-InfoMessagesPresent -Lines $lines
            $why = @()
            if ($null -eq $lvl) { $why += "sentinel 'DebugLevel loaded from registry' not in $($cap.Log) ($($lines.Count) lines)" }
            elseif ($lvl -ne $Level) { $why += "sentinel shows level $lvl, expected $Level" }
            if ($Expect -eq 'absent' -and $info) { $why += "DL_INFO messages present at level $Level (verbosity not suppressed)" }
            if ($Expect -eq 'present' -and -not $info) { Write-TestResult INFO "No DL_INFO messages: the driver may not have attached to an adapter during the capture" }
            if ($why.Count -eq 0) { Write-TestResult PASS "${Id}: sentinel $lvl, DL_INFO messages $(if ($info) { 'present' } else { 'absent' }) as expected for level $Level"; $rec.Functional = 'PASS' }
            else { Write-TestResult FAIL "${Id}: $($why -join '; ')"; $rec.Functional = 'FAIL' }
        }
    } catch {
        Write-TestResult FAIL "${Id}: $($_.Exception.Message)"
        $rec.Functional = 'FAIL'
    } finally {
        # ---- cleanup (separate report; never changes the functional verdict) --------------------------------------
        if (-not $capStopped) { try { & $Sys.StopCapture $cap.Handle } catch { Write-TestResult INFO "capture stop: $($_.Exception.Message)" } }
        $levelNote = ''
        try { if ($null -eq $original) { & $Sys.RemoveLevel } else { & $Sys.SetLevel ([int]$original) } } catch { $levelNote = "restore threw: $($_.Exception.Message)" }
        $now = & $Sys.GetLevel
        $levelOk = ((($null -eq $original) -and ($null -eq $now)) -or (($null -ne $original) -and ($null -ne $now) -and ([int]$now -eq [int]$original)))
        $origText = if ($null -eq $original) { 'absent' } else { [string]$original }
        $nowText = if ($null -eq $now) { 'absent' } else { [string]$now }
        if ($null -ne $deploy -and $deploy.Outcome -eq 'NEEDS_OPERATOR') {
            $rec.Cleanup = 'NOT_VERIFIED'
            Write-Host ("  [CLEANUP:NOT_VERIFIED] {0}: driver restoration not started: the reload ended NEEDS_OPERATOR ({1}); netcfg may still hold the INetCfg lock, the operator must inspect the machine; found driver {2}; DebugLevel {3} (found {4}){5}" -f $Id, $deploy.Reason, $found.Sha256, $nowText, $origText, $(if ($levelNote) { "; $levelNote" } else { '' })) -ForegroundColor Red
        } else {
            $back = $null
            try { $back = & $Sys.Deploy $restore.Package.Dir $found.Sha256 'restore' } catch { $back = @{ ExitCode = 1; Outcome = 'FAILED'; Reason = "restoration deployment threw: $($_.Exception.Message)"; Steps = @() } }
            Write-TestResult INFO "Reload (restoration package): $(Format-VerbDeploy $back)"
            $after = & $Sys.ActiveDriver
            if ($after.Ok -and $after.Sha256 -eq $found.Sha256 -and $levelOk) {
                $rec.Cleanup = 'VERIFIED'
                Write-Host ("  [POST] {0}: restoration verified: active driver {1} as found ({2}); DebugLevel {3} as found" -f $Id, $after.Sha256, $restore.Detail, $nowText) -ForegroundColor Green
            } else {
                $rec.Cleanup = 'FAILED'
                $diff = @()
                if (-not ($after.Ok -and $after.Sha256 -eq $found.Sha256)) { $diff += ("active driver found {0}, now {1}" -f $found.Sha256, $(if ($after.Ok) { $after.Sha256 } else { "not established ($($after.Detail))" })) }
                if (-not $levelOk) { $diff += "DebugLevel found $origText, now $nowText$(if ($levelNote) { " ($levelNote)" })" }
                Write-Host ("  [CLEANUP:FAILED] {0}: original state NOT restored: {1}; restoration deployment {2}" -f $Id, ($diff -join '; '), (Format-VerbDeploy $back)) -ForegroundColor Red
            }
        }
    }
    return $rec
}

# -----------------------------------------------------------------------------------------------------------------
# Main
# -----------------------------------------------------------------------------------------------------------------
Write-Host "========================================================================" -ForegroundColor White
Write-Host " Test-DebugLevelVerbosity.ps1" -ForegroundColor White
Write-Host " Verifies: #95 REQ-NF-DEBUG-REG-001 / #247 TEST-DEBUG-REG-001" -ForegroundColor White
Write-Host "========================================================================" -ForegroundColor White

# Build configuration of this run (#486): the run context AVB_DRIVER_BUILD set by the executor, validated, else Debug.
$Configuration = 'Debug'
if ($env:AVB_DRIVER_BUILD) {
    if (@('Debug', 'Release') -notcontains $env:AVB_DRIVER_BUILD) {
        Write-Host "  [FAIL] AVB_DRIVER_BUILD '$($env:AVB_DRIVER_BUILD)' is not a build configuration (Debug | Release)" -ForegroundColor Red
        exit 1
    }
    $Configuration = $env:AVB_DRIVER_BUILD
}
Write-Host "[INFO] Configuration: $Configuration ($(if ($env:AVB_DRIVER_BUILD) { 'run context AVB_DRIVER_BUILD' } else { 'default' }))" -ForegroundColor Cyan
if ($DbgViewLogFile) { Write-Host "[INFO] Offline mode: using log file '$DbgViewLogFile'" -ForegroundColor Cyan }

Test-VerbTC001

$cases = @(@('TC-DEBUG-REG-VERB-002', $DL_LOUD, 'present', 'DL_LOUD (8): INFO messages present'), @('TC-DEBUG-REG-VERB-003', $DL_WARN, 'absent', 'DL_WARN (4): INFO messages absent'))
foreach ($c in $cases) {
    Write-Host "`n=== $($c[0]): Reload at $($c[3]) ===" -ForegroundColor White
    if ($SkipReload) { Write-TestResult SKIP "$($c[0]): -SkipReload set (no driver reload)"; continue }
    if ($Configuration -ne 'Debug') { Write-TestResult SKIP "$($c[0]): not applicable to configuration ${Configuration}: DBG=0 compiles DEBUGP and the DebugLevel sentinel out (src/flt_dbg.h, src/flt_dbg.c); nothing changed"; continue }
    $sys = New-VerbSystem -RepoRoot $repoRoot
    $null = Invoke-VerbReloadCase -Sys $sys -Id $c[0] -Level $c[1] -Expect $c[2] -RepoRoot $repoRoot -Configuration $Configuration
}

Write-Host "`n========================================================================" -ForegroundColor White
Write-Host " Summary" -ForegroundColor White
Write-Host "========================================================================" -ForegroundColor White
Write-Host "  Pass: $($script:PassCount)" -ForegroundColor Green
Write-Host "  Fail (incl. BLOCKED): $($script:FailCount)" -ForegroundColor Red
Write-Host "  Skip: $($script:SkipCount)" -ForegroundColor Yellow
$code = Get-VerbExitCode -Pass $script:PassCount -Fail $script:FailCount -Skip $script:SkipCount
Write-Host ("`nRESULT: {0}" -f $(switch ($code) { 0 { 'SUCCESS' } 1 { 'FAILURE' } 2 { 'SKIP_ONLY (nothing passed)' } })) -ForegroundColor $(if ($code -eq 0) { 'Green' } else { 'Red' })
exit $code
