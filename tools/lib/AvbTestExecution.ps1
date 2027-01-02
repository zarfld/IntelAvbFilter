# AvbTestExecution.ps1 - the test executor shared by the test entry points (#486, ADR #552): suite selection from
# tests/Registry.json through the shared reader, the hardware path (identity, machine lock, machine safety record,
# adapter/PHC baseline, original session baseline, build provenance, safety class, ownership, exact-target fan-out),
# the start of every registered script or executable through Invoke-AvbTestProcess (tools/lib/NativeExit.ps1), its
# verdict, the driver health and post-test state checks with their cleanup results, and the results document.
#
# Callers (each loads this file into a module of its own, one per run, so the run state below never meets the caller's
# variables; nothing is exported):
#   tools/test/Run-Tests-CI.ps1   the CI entry point (GitHub Actions, hil.yml): registry and suite timeouts bound every
#                                 test process (the CI timeout policy)
#   tools/test/Run-Tests.ps1      the local entry point (Run-Tests-Elevated.ps1 starts only this one): WaitForProcessEnd,
#                                 every test process runs to its real end, a registry budget is reported, never enforced
# One run: Invoke-AvbTestRun -Options @{ Producer; Title; SummaryTitle; Suite; Configuration; Tests; ... }, which is
#   Start-AvbTestRun                selection, hardware path, work items (an early stop sets the exit code)
#   Invoke-AvbTestWorkItem          per work item, in order; a -FailFast stop ends the loop
#   Complete-AvbTestRun             end-of-suite check, summary, JUnit, results document
#   Get-AvbTestRunOutcome           ExitCode 0 / 1, the exit code of the entry point
# Moved unchanged from tools/test/Run-Tests-CI.ps1 (its version before this file is the parent commit); the run's
# top-level statements are now the bodies of Start-AvbTestRun / Invoke-AvbTestWorkItem / Complete-AvbTestRun, their
# variables in this file's script scope (every assignment $script:), so every function below sees the same run state
# exactly as it did at the runner's script level.

$script:AvbExecutionLibDir = $PSScriptRoot   # tools/lib


# ===========================
# Lifecycle Metrics Snapshot --- SSOT: tools/lib/Lib-AvbLifecycle.ps1
# ===========================
# Gracefully skipped when driver is absent (Unit/Integration suites on GitHub-hosted runners).
# Active on HardwareUnit/HardwareIntegration suites where the driver is installed.
. (Join-Path $PSScriptRoot 'Lib-AvbLifecycle.ps1')

# Canonical verdict vocabulary (PASS/FAIL/SKIP_UNSUPPORTED/SKIP_NOT_IMPLEMENTED/BLOCKED/INCONCLUSIVE),
# shared with Parse-TestResults.ps1 and Convert-Logs-To-JUnit.ps1.  See docs/testing/test-verdict-contract.md
. (Join-Path $PSScriptRoot 'NativeExit.ps1')    # exit codes via $global:LASTEXITCODE (immune to caller shadowing)
. (Join-Path $PSScriptRoot 'SourceDigest.ps1')  # build-input digest (local pre-commit provenance)
. (Join-Path $PSScriptRoot 'ArtifactProvenance.ps1')  # build provenance: manifest, source identity, Run/Block decision (#486)
. (Join-Path $PSScriptRoot 'TestVerdict.ps1')   # shared verdict vocabulary (library; tools/lib)
. (Join-Path $PSScriptRoot 'HilLock.ps1')       # machine lock + machine-wide HIL safety record
. (Join-Path $PSScriptRoot 'PhcRestoration.ps1') # pure PHC/QPC restoration evaluator (D1 no-mutation verification)
. (Join-Path $PSScriptRoot 'AvbTestRegistry.ps1')
. (Join-Path $PSScriptRoot 'AvbTestReport.ps1')  # records, collector and report projections shared by both entry points (#592)


# ===========================
# No admin check here -- by design.
#
# Run-Tests.ps1 (the full local runner) requires admin because it accesses the
# driver device node (\\.\IntelAvbFilter) and runs hardware checks.
#
# Run-Tests-CI.ps1 only runs hardware-INDEPENDENT user-mode test executables
# that have no driver or device dependency, so admin is NOT required.
#
# GitHub Actions Windows runners run with a non-elevated token by default even
# though the account is in the Administrators group.  Checking IsInRole here
# would cause an immediate exit-1 on every CI run.
# ===========================

# ===========================
# Helper functions
# ===========================
function Write-Step   { param([string]$m) Write-Host "`n==> $m" -ForegroundColor Cyan }
function Write-Ok     { param([string]$m) Write-Host "[OK]   $m" -ForegroundColor Green }
function Write-Fail   { param([string]$m) Write-Host "[FAIL] $m" -ForegroundColor Red }
function Write-Skip   { param([string]$m) Write-Host "[SKIP] $m" -ForegroundColor DarkGray }
function Write-Note   { param([string]$m) Write-Host "[INFO] $m" -ForegroundColor Yellow }

# Test-AvbDriverHealth: verifies that the IntelAvbFilter driver is RUNNING,
# the device node is accessible, and a minimal health IOCTL succeeds.
#
# Issue #328: a RUNNING service can coexist with an inaccessible control device.
# Checking service state alone is NOT sufficient.
#
# Protocol:
#  1. Confirm service is in Running state.
#  2. Open \\.\IntelAvbFilter with FILE_SHARE_READ|WRITE (same as HIL clients).
#  3. Execute IOCTL_AVB_GET_VERSION (0x172000) --- read-only, no side effects.
#  4. Close the handle.
#  5. Return $false on any unexpected failure; log Win32 error separately.
#
# Deliberate non-actions:
#  - Never auto-restart the service to conceal a failure.
#  - Never retry: a failure here must be surfaced immediately.
#  - ACCESS_DENIED = hard $false (privilege problem, not transient).
#
# Callers: invoked before and after every test in the hardware suites.
function Test-AvbDriverHealth {
    param([string]$AfterTest = '')
    $tag = if ($AfterTest) { " after $AfterTest" } else { '' }

    # ------ 1. Service state ------------------------------------------------------------------------------------------------------------------------------------------------------------
    $svc = Get-Service -Name 'IntelAvbFilter' -ErrorAction SilentlyContinue
    if ($null -eq $svc) {
        Write-Host "  [INFRA] IntelAvbFilter service not found$tag" -ForegroundColor Red
        return $false
    }
    if ($svc.Status -eq 'StopPending') {
        Write-Host "  [INFRA] IntelAvbFilter STOP_PENDING$tag --- stuck; requires reboot" -ForegroundColor Red
        return $false
    }
    if ($svc.Status -ne 'Running') {
        Write-Host "  [INFRA] IntelAvbFilter is $($svc.Status)$tag --- not Running (NOT auto-restarted)" -ForegroundColor Red
        return $false
    }

    # ------ 2 + 3 + 4. Device node open + IOCTL_AVB_GET_VERSION + close ---------------------------
    # Define once; -ErrorAction SilentlyContinue suppresses the error if already defined.
    Add-Type -ErrorAction SilentlyContinue -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AvbHealth {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CreateFile(
        string lpFileName, uint dwDesiredAccess, uint dwShareMode,
        IntPtr lpSec, uint dwCreationDisposition,
        uint dwFlagsAndAttributes, IntPtr hTemplate);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool DeviceIoControl(
        IntPtr hDevice, uint dwIoControlCode,
        IntPtr lpInBuffer, uint nInBufferSize,
        IntPtr lpOutBuffer, uint nOutBufferSize,
        out uint lpBytesReturned, IntPtr lpOverlapped);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr hObject);
    public static readonly IntPtr INVALID = new IntPtr(-1);
    public const uint GENERIC_READ_WRITE = 0xC0000000u;
    public const uint SHARE_RW          = 3u;
    public const uint OPEN_EXISTING     = 3u;
    public const uint FLAG_NORMAL       = 0x80u;
    public const uint IOCTL_AVB_GET_VERSION = 0x00172000u;
}
'@
    $h = [AvbHealth]::CreateFile('\\.\IntelAvbFilter',
          [AvbHealth]::GENERIC_READ_WRITE, [AvbHealth]::SHARE_RW,
          [IntPtr]::Zero, [AvbHealth]::OPEN_EXISTING,
          [AvbHealth]::FLAG_NORMAL, [IntPtr]::Zero)

    if ($h -eq [AvbHealth]::INVALID) {
        $err = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
        $desc = switch ($err) {
            2   { "ERROR_FILE_NOT_FOUND: device node does not exist" }
            5   { "ERROR_ACCESS_DENIED: privilege gap - runner may not be elevated" }
            default { "Win32 error $err" }
        }
        Write-Host ("  [INFRA] Cannot open \\.\IntelAvbFilter{0}: {1} (#328 sentinel)" -f $tag, $desc) `
              -ForegroundColor Red
        return $false
    }

    $bytesReturned = [uint32]0
    $buf = [System.Runtime.InteropServices.Marshal]::AllocHGlobal(256)
    $ok  = $false
    $err2 = 0
    try {
        $ok = [AvbHealth]::DeviceIoControl(
            $h, [AvbHealth]::IOCTL_AVB_GET_VERSION,
            [IntPtr]::Zero, [uint32]0, $buf, [uint32]256,
            [ref]$bytesReturned, [IntPtr]::Zero)
        if (-not $ok) {
            # Capture Win32 error immediately -- CloseHandle in finally{} can overwrite it.
            $err2 = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
        }
    } finally {
        [AvbHealth]::CloseHandle($h) | Out-Null
        [System.Runtime.InteropServices.Marshal]::FreeHGlobal($buf)
    }

    if (-not $ok) {
        Write-Host ("  [INFRA] IOCTL_AVB_GET_VERSION failed{0}: Win32={1}" -f $tag, $err2) `
              -ForegroundColor Red
        return $false
    }

    return $true
}

# ------ Test-only health-check hook ------------------------------------------------------------------------------------------------------------------------------------
# Wraps Test-AvbDriverHealth with an optional simulation override.
# PRODUCTION BEHAVIOR: $env:AVB_TEST_HEALTH_FAIL_AFTER is never set ---
#   Invoke-DriverHealthCheck is identical to Test-AvbDriverHealth.
# TEST-SENTINEL BEHAVIOR: set $env:AVB_TEST_HEALTH_FAIL_AFTER to a test name
#   (or "*" to fail after any test).  The check returns $false once and clears
#   the variable, allowing the sentinel integration test to drive the real
#   control-flow path without requiring an actual driver failure.
#
# The production Test-AvbDriverHealth function is not modified.
function Invoke-DriverHealthCheck {
    param([string]$AfterTest = '')
    $pattern = $env:AVB_TEST_HEALTH_FAIL_AFTER
    if ($pattern -and ($pattern -eq '*' -or $AfterTest -like $pattern)) {
        Write-Host "  [TEST-HOOK] Simulated health failure after '$AfterTest' (AVB_TEST_HEALTH_FAIL_AFTER=$pattern)" `
              -ForegroundColor DarkYellow
        $env:AVB_TEST_HEALTH_FAIL_AFTER = ''   # clear after triggering once
        return $false
    }
    if ($script:IsSandbox) { return $true }   # sandbox never touches the device (see $IsSandbox)
    return (Test-AvbDriverHealth -AfterTest $AfterTest)
}
# Hardware need of one entry as registered: 'hardware' (safety class, no offline exception), 'offline-exception' (safety class,
# scheduled in Unit or Integration), 'unclassified' (no safety class: needs no hardware) or $null (not registered).
function Get-AvbRegisteredHardwareNeed {
    param([string]$Entry)
    $i = $SuiteSelection.Index[$Entry]
    if (-not $i) { return $null }
    if ($null -eq $i.SafetyClass) { return 'unclassified' }
    if ($NonHardwareRunnerKeys -ccontains $i.RunnerKey) { return 'offline-exception' }
    return 'hardware'
}

# Command-line text of one argument vector for ProcessStartInfo.Arguments, so that the started program receives exactly
# these arguments (the Windows CommandLineToArgvW / C runtime rules): an argument with white space, a double quote or no
# characters is quoted, backslashes before a quote are doubled.  Arguments without such characters are passed unchanged.
function ConvertTo-AvbArgumentText {
    param([string[]]$Arguments)
    $parts = foreach ($a in @($Arguments)) {
        if ($a.Length -gt 0 -and $a -notmatch '[\s"]') { $a; continue }
        $sb = New-Object System.Text.StringBuilder; [void]$sb.Append('"'); $bs = 0
        foreach ($c in $a.ToCharArray()) {
            if ($c -eq '\') { $bs++; continue }
            if ($c -eq '"') { [void]$sb.Append('\', 2 * $bs + 1); $bs = 0; [void]$sb.Append('"'); continue }
            if ($bs) { [void]$sb.Append('\', $bs); $bs = 0 }
            [void]$sb.Append($c)
        }
        if ($bs) { [void]$sb.Append('\', 2 * $bs) }
        [void]$sb.Append('"'); $sb.ToString()
    }
    return (@($parts) -join ' ')
}

# ===========================
# Resolve which tests to run
# ===========================
# A program named in -Tests without arguments that is no entry itself stands for all its registered modes of the suite, each
# once (#473; the same rule as Run-Tests.ps1 Resolve-AvbRunnerEntry).  Every entry is dispatched once whichever selector supplied
# it, in any order (PR #518): the first mention keeps its place, and a registered entry is passed on in its registered spelling.
# An unregistered name is passed on unchanged and still fails closed at dispatch.
function Expand-AvbBareProgram {
    param([string[]]$Names, [string[]]$Registered, [string[]]$Classified)
    $reg = @($Registered | ForEach-Object { $_ -replace '^([^\s:]+?)\.exe(?=\s|$)', '$1' } | Select-Object -Unique)
    $out = @(); $seen = @()
    foreach ($n in $Names) {
        $b = $n.Trim(); if (-not $b.StartsWith('ps1:')) { $b = ($b -replace '\s+', ' ') -replace '^([^\s:]+?)\.exe(?=\s|$)', '$1' }
        $modes = @(if ($b -notmatch '[\s:]' -and $reg -notcontains $b -and $Classified -notcontains $b) { $reg | Where-Object { ($_ -split '\s+', 2)[0] -eq $b } })
        foreach ($k in $(if ($modes.Count -gt 0) { $modes } else { $b })) {
            if ($seen -contains $k) { continue }
            $seen += $k
            $out += $(if ($reg -contains $k) { @($reg | Where-Object { $_ -eq $k })[0] } else { $n })
        }
    }
    return $out
}

function Format-AvbDid { param([int]$Value) return ('0x{0:X4}' -f $Value) }

# A number is the device id itself: an unquoted 0x125B on a command line arrives as the integer 4699 and must not be
# re-read as the hex text '4699' (2026-10-22 baseline/TX-probe runs targeted 0x4699/0x5427/0x5563).  Text is hex.
function ConvertTo-AvbDid {
    param([object]$Text)
    if ($Text -is [int] -or $Text -is [long] -or $Text -is [uint16] -or $Text -is [uint32]) {
        if ([long]$Text -ge 0 -and [long]$Text -le 0xFFFF) { return (Format-AvbDid ([int]$Text)) }
        throw "invalid PCI device id $Text (outside 0x0000..0xFFFF)"
    }
    if ([string]$Text -match '^\s*(0x)?([0-9A-Fa-f]{1,4})\s*$') { return (Format-AvbDid ([Convert]::ToInt32($Matches[2], 16))) }
    throw "invalid PCI device id '$Text'"
}

# Supported adapters = every non-commented 'case INTEL_DEV_*' of AvbGetIntelDeviceType(), resolved through
# include/intel_pci_ids.h.  Any parse problem throws: a silent empty set would make every adapter "unsupported".
function Get-AvbHilSupportedDids {
    $src = Join-Path $repoRoot 'src\avb_integration_fixed.c'
    $hdr = Join-Path $repoRoot 'include\intel_pci_ids.h'
    foreach ($f in $src, $hdr) { if (-not (Test-Path -LiteralPath $f)) { throw "SSOT file missing: $f" } }
    $m = [regex]::Match([System.IO.File]::ReadAllText($src), '(?s)\bintel_device_type_t\s+AvbGetIntelDeviceType\s*\([^)]*\)\s*\{(.*?)\r?\n\}')
    if (-not $m.Success) { throw "AvbGetIntelDeviceType() definition not found in $src" }
    $body  = [regex]::Replace($m.Groups[1].Value, '(?s)/\*.*?\*/', ' ')
    $body  = [regex]::Replace($body, '//[^\r\n]*', ' ')
    $names = @([regex]::Matches($body, '\bcase\s+(INTEL_DEV_\w+)\s*:') | ForEach-Object { $_.Groups[1].Value })
    if ($names.Count -eq 0) { throw "no 'case INTEL_DEV_*' label parsed from AvbGetIntelDeviceType()" }
    $defs = @{}
    foreach ($d in [regex]::Matches([System.IO.File]::ReadAllText($hdr), '(?m)^\s*#define\s+(INTEL_DEV_\w+)\s+0x([0-9A-Fa-f]{4})U?\b')) {
        $defs[$d.Groups[1].Value] = Format-AvbDid ([Convert]::ToInt32($d.Groups[2].Value, 16))
    }
    $out = @{}
    foreach ($n in $names) {
        if (-not $defs.ContainsKey($n)) { throw "$n is used in AvbGetIntelDeviceType() but not defined in $hdr" }
        $out[$defs[$n]] = $n
    }
    return $out
}

# AVB_HWREG_* id -> register name, from include/avb_ioctl.h (SSOT of the QUERY_HW_SNAPSHOT ids).  SRRCTL1/2 are the ids
# between SRRCTL0 and SRRCTL3 ("queues 0..3 = 6..9" in the header).  A missing header or id throws: the runner never
# guesses which register an entry describes.
function Get-AvbHwRegNames {
    $hdr = Join-Path $script:repoRoot 'include\avb_ioctl.h'
    if (-not (Test-Path -LiteralPath $hdr)) { throw "SSOT file missing: $hdr" }
    $out = @{}
    foreach ($d in [regex]::Matches([System.IO.File]::ReadAllText($hdr), '(?m)^\s*#define\s+AVB_HWREG_([A-Z0-9]+)\s+(\d+)u\b')) {
        if ($d.Groups[1].Value -eq 'COUNT') { continue }
        $out[[int]$d.Groups[2].Value] = $d.Groups[1].Value
    }
    $q0 = @($out.Keys | Where-Object { $out[$_] -eq 'SRRCTL0' }); $q3 = @($out.Keys | Where-Object { $out[$_] -eq 'SRRCTL3' })
    if ($q0.Count -ne 1 -or $q3.Count -ne 1 -or ($q3[0] - $q0[0]) -ne 3) { throw "AVB_HWREG_SRRCTL0/SRRCTL3 not parsed as a 4-queue range from $hdr" }
    $out[$q0[0] + 1] = 'SRRCTL1'; $out[$q0[0] + 2] = 'SRRCTL2'
    return $out
}

# Snapshot registers of one clock entry as an ordered name -> uint32 map (hardware: ordered dictionary; sandbox / session
# JSON: object properties).  Absent = nothing read.
function Get-AvbHilRegs {
    param($Entry)
    $m = [ordered]@{}
    if ($null -eq $Entry -or -not $Entry.PSObject.Properties['Registers'] -or $null -eq $Entry.Registers) { return $m }
    $r = $Entry.Registers
    if ($r -is [System.Collections.IDictionary]) { foreach ($k in $r.Keys) { $m[[string]$k] = [uint32]$r[$k] } }
    else { foreach ($p in $r.PSObject.Properties) { $m[$p.Name] = [uint32]$p.Value } }
    return $m
}

# State groups this item's restoration can be verified for: $HilVerifiableState plus every $HilRegisterGroups group whose
# registers were ALL read VALID in the baseline AND now on every adapter the item may touch (its target, else every
# readable adapter).  Fail closed: no clock state, a different adapter set or one missing register -> group not verifiable.
function Get-AvbHilVerifiableState {
    param($Base, $Cur, [string]$Target)
    $v = @($HilVerifiableState)
    if ($null -eq $Base -or $null -eq $Cur -or -not $Base.ClockOk -or -not $Cur.ClockOk) { return $v }
    $bl = @($Base.Clock | Where-Object { $_.Ok -and (-not $Target -or $_.Did -eq $Target) })
    $cl = @($Cur.Clock  | Where-Object { $_.Ok -and (-not $Target -or $_.Did -eq $Target) })
    if ($bl.Count -eq 0 -or $bl.Count -ne $cl.Count) { return $v }
    foreach ($g in $HilRegisterGroups.Keys) {
        $all = $true
        foreach ($e in @($bl) + @($cl)) {
            $r = Get-AvbHilRegs $e
            foreach ($n in $HilRegisterGroups[$g]) { if (-not $r.Contains($n)) { $all = $false } }
        }
        if ($all) { $v += $g }
    }
    return $v
}

function New-AvbHilAdapter {
    param([string]$InstanceId, [string]$PnpStatus, [int]$Problem, [string]$AdminStatus, [string]$MediaStatus,
          [string]$FilterBound, [string]$Name)
    $did = ''
    if ($InstanceId -match 'DEV_([0-9A-Fa-f]{4})') { $did = Format-AvbDid ([Convert]::ToInt32($Matches[1], 16)) }
    return [pscustomobject]@{ InstanceId = $InstanceId; Did = $did; PnpStatus = $PnpStatus; Problem = $Problem
                              AdminStatus = $AdminStatus; MediaStatus = $MediaStatus; FilterBound = $FilterBound; Name = $Name }
}

# Per-adapter TIMINCA/TSAUXC: ENUM_ADAPTERS -> OPEN_ADAPTER -> GET_CLOCK_CONFIG (read IOCTLs; OPEN_ADAPTER side effects:
# issue #343, documented at IOCTL_AVB_OPEN_ADAPTER in src/avb_integration_fixed.c).  -PhcReads N: N GET_CLOCK_CONFIG reads
# per adapter, each SYSTIM read (ops->get_systime) bracketed by QPC - the paired reads of a PHC window for
# tools/lib/PhcRestoration.ps1 (Samples: qpcBefore, qpcAfter, phcNs).  TIMINCA/TSAUXC are those of the first read.
# -PhcReadIntervalMs: spacing between the reads, so the window has a length over which a PHC rate and an extrapolated
# offset can be bounded (docs/testing/phc-restoration-evaluator.md, open measurement requirements 2-4).  Back-to-back
# reads spanned 0.45-1.4 ms on hardware (logs/hil-baseline/hil-baseline-evidence-20261022_214259.json): rate uncertainty
# >= 1.4e6 ppb without any mutation, so no restoration could ever be verified.  The reads stay on the adapter this
# handle opened (OPEN_ADAPTER binds FileObject->FsContext, src/device.c).
# TAS_QUERY_HW of one bound adapter (WP3 step 3, #593; layout include/avb_ioctl.h AVB_TAS_QUERY_HW_REQUEST, offsets as commented
# there): read-only (FILE_READ_ACCESS, lookup 0). Ok false with the Win32 error when the driver refuses it - a failed observation,
# never a state. Version and size come from the SSOT (Get-AvbBaselineSsot); without them the query is not sent.
function Read-AvbHilTasState {
    param([IntPtr]$Handle, [uint64]$LuidValue, [uint16]$DidValue, $Version, $Size)
    $no = { param([string]$Why) [pscustomobject]@{ Ok = $false; Error = $Why; HwRead = $null; HwMode = $null; Regs = $null } }
    if (-not $Version -or -not $Size -or $Size -lt 416) { return (& $no 'AVB_TAS_QUERY_VERSION or the request size not found in include/avb_ioctl.h') }
    $IOCTL_TAS_QUERY_HW = [uint32]0x0017602C   # IOCTL_AVB_TAS_QUERY_HW, fn 0x80B, FILE_READ_ACCESS (include/avb_ioctl.h)
    $q = New-Object byte[] ([int]$Size)
    [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]$Version), 0, $q, 0, 4)
    [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]$Size), 0, $q, 4, 4)
    $ret = [uint32]0
    if (-not [AvbHilIoctl]::DeviceIoControl($Handle, $IOCTL_TAS_QUERY_HW, $q, [uint32]$Size, $q, [uint32]$Size, [ref]$ret, [IntPtr]::Zero)) {
        return (& $no "TAS_QUERY_HW failed (Win32 $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()))")
    }
    $u32 = { param([int]$At) [System.BitConverter]::ToUInt32($q, $At) }
    if ([System.BitConverter]::ToUInt64($q, 16) -ne $LuidValue) { return (& $no ("TAS_QUERY_HW: net_luid 0x{0:X16} is not the bound adapter" -f [System.BitConverter]::ToUInt64($q, 16))) }
    if ([System.BitConverter]::ToUInt16($q, 26) -ne $DidValue) { return (& $no ("TAS_QUERY_HW: device 0x{0:X4} is not the bound adapter" -f [System.BitConverter]::ToUInt16($q, 26))) }
    # regs at 336: tqavctrl, baset_l, baset_h, qbvcyclet, qbvcyclet_s, stqt[4], endqt[4], txqctl[4], dtxmxpktsz, read_failed
    $regs = [pscustomobject]@{ tqavctrl = (& $u32 336); qbvcyclet = (& $u32 348); qbvcyclet_s = (& $u32 352)
                               stqt = @(0..3 | ForEach-Object { & $u32 (356 + 4 * $_) }); endqt = @(0..3 | ForEach-Object { & $u32 (372 + 4 * $_) })
                               txqctl = @(0..3 | ForEach-Object { & $u32 (388 + 4 * $_) }); readFailed = (& $u32 408) }
    return [pscustomobject]@{ Ok = $true; Error = ''; HwRead = [int](& $u32 32); HwMode = [int](& $u32 36); Regs = $regs }
}

# SSOT inputs of the baseline predicates, read once per run after the supported-adapter set is known (Get-AvbBaselineSsot).
function Get-AvbHilBaselineSsot {
    if ($null -eq $script:AvbBaselineSsotCache) { $script:AvbBaselineSsotCache = Get-AvbBaselineSsot -RepoRoot $repoRoot -Supported $(if ($script:HilSupported) { $script:HilSupported } else { @{} }) }
    return $script:AvbBaselineSsotCache
}

# -Tas: also TAS_QUERY_HW for each adapter whose capability mask has INTEL_CAP_TSN_TAS or INTEL_CAP_TSN_FP (the baseline
# observation, WP3 step 3); the selection is the capability contract, never the adapter model.
function Get-AvbHilClockState {
    param([int]$PhcReads = 1, [int]$PhcReadIntervalMs = 250, [switch]$Tas)
    $res = @{ Ok = $false; Error = ''; Entries = @() }
    if (-not ([System.Management.Automation.PSTypeName]'AvbHilIoctl').Type) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AvbHilIoctl {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    public static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool DeviceIoControl(IntPtr h, uint code, byte[] inBuf, uint inLen, byte[] outBuf, uint outLen, out uint ret, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool CloseHandle(IntPtr h);
}
'@
    }
    # Observer only: GET_ADAPTER_IDENTITY (NET_LUID per enumeration cursor) + OPEN_ADAPTER_BY_LUID, which binds a handle
    # without switching the driver's global context and without PTP initialization.  Never OPEN_ADAPTER: it runs
    # AvbEnsureDeviceReady on the adapter it opens (I210: clears TSAUXC bit 31; after a filter re-attach: full intel_init)
    # and makes it the global context - the observer would repair or rewrite the state it reports and change which
    # adapter an unbound test handle reaches (TEST-HILGATE-091).  No fallback: an identity failure is unobservable state.
    $IOCTL_IDENT = [uint32]0x00170110; $IOCTL_BYLUID = [uint32]0x00170114; $IOCTL_CLOCK = [uint32]0x001700B4   # fn 68 / 69 / 45
    $IOCTL_SNAP = [uint32]0x00170118   # fn 70 IOCTL_AVB_QUERY_HW_SNAPSHOT (TC-ABI-022)
    $regNames = Get-AvbHwRegNames
    $openDev = { [AvbHilIoctl]::CreateFile('\\.\IntelAvbFilter', [uint32]3221225472, [uint32]3, [IntPtr]::Zero, [uint32]3, [uint32]0x80, [IntPtr]::Zero) }
    $h = & $openDev
    if ($h -eq [IntPtr](-1)) {
        $res.Error = "open \\.\IntelAvbFilter failed (Win32 $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
        return $res
    }
    try {
        $ret = [uint32]0
        # AVB_ADAPTER_IDENTITY_REQUEST (48 bytes): version@0 index@4 net_luid@8 if_index@16 count@20 vendor@24 device@26 capabilities@28 mac@32 status@40
        $idents = @(); $count = 1
        for ($i = 0; $i -lt $count; $i++) {
            $q = New-Object byte[] 48
            [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]1), 0, $q, 0, 4)   # AVB_ADAPTER_IDENTITY_VERSION
            [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]$i), 0, $q, 4, 4)
            if (-not [AvbHilIoctl]::DeviceIoControl($h, $IOCTL_IDENT, $q, 48, $q, 48, [ref]$ret, [IntPtr]::Zero)) {
                $res.Error = "GET_ADAPTER_IDENTITY($i) failed (Win32 $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
                return $res
            }
            $count = [System.BitConverter]::ToUInt32($q, 20)
            if ($count -eq 0) { break }
            $st = [System.BitConverter]::ToUInt32($q, 40)
            if ($st -ne 0) { $res.Error = ("GET_ADAPTER_IDENTITY({0}) status 0x{1:X8} (adapter count {2}; enumeration changed while observing)" -f $i, $st, $count); return $res }
            $idents += [pscustomobject]@{ Index = $i; LuidValue = [System.BitConverter]::ToUInt64($q, 8); IfIndex = [System.BitConverter]::ToUInt32($q, 16)
                                          Didv = [System.BitConverter]::ToUInt16($q, 26); Mac = (@($q[32..37] | ForEach-Object { '{0:X2}' -f $_ }) -join '-')
                                          Caps = [System.BitConverter]::ToUInt32($q, 28) }   # the driver's cached INTEL_CAP_* mask (read-only, src/device.c)
        }
        $dupLuid = @($idents | Group-Object LuidValue | Where-Object { $_.Count -gt 1 })
        if ($dupLuid.Count -gt 0) { $res.Error = "GET_ADAPTER_IDENTITY: NET_LUID reported for more than one adapter ($(($dupLuid | ForEach-Object { '0x{0:X16}' -f [uint64]$_.Name }) -join ', '))"; return $res }
        $entries = @()
        foreach ($idn in $idents) {
            $i = $idn.Index; $didv = $idn.Didv; $did = Format-AvbDid $didv; $luid = ('0x{0:X16}' -f $idn.LuidValue)
            $hb = & $openDev
            if ($hb -eq [IntPtr](-1)) {
                $entries += [pscustomobject]@{ Index = $i; Did = $did; Luid = $luid; IfIndex = $idn.IfIndex; Mac = $idn.Mac; Ok = $false; Timinca = 0; Tsauxc = 0
                                               Error = "open \\.\IntelAvbFilter for LUID $luid failed (Win32 $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()))" }
                continue
            }
            try {
            # AVB_OPEN_BY_LUID_REQUEST (24 bytes): version@0 net_luid@8 matches@16 status@20
            $o = New-Object byte[] 24
            [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]1), 0, $o, 0, 4)   # AVB_OPEN_BY_LUID_VERSION
            [System.Array]::Copy([System.BitConverter]::GetBytes([uint64]$idn.LuidValue), 0, $o, 8, 8)
            if (-not [AvbHilIoctl]::DeviceIoControl($hb, $IOCTL_BYLUID, $o, 24, $o, 24, [ref]$ret, [IntPtr]::Zero)) {
                $entries += [pscustomobject]@{ Index = $i; Did = $did; Luid = $luid; IfIndex = $idn.IfIndex; Mac = $idn.Mac; Ok = $false; Timinca = 0; Tsauxc = 0
                                               Error = "OPEN_ADAPTER_BY_LUID($luid) failed (Win32 $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()), matches $([System.BitConverter]::ToUInt32($o, 16)))" }
                continue
            }
            $samples = @(); $first = $null; $readErr = ''
            for ($r = 0; $r -lt [Math]::Max(1, $PhcReads); $r++) {
                if ($r -gt 0) { Start-Sleep -Milliseconds $PhcReadIntervalMs }
                $c = New-Object byte[] 24   # AVB_CLOCK_CONFIG: systim u64, timinca, tsauxc, clock_rate_mhz, status
                $q0 = [System.Diagnostics.Stopwatch]::GetTimestamp()
                $clockOk = [AvbHilIoctl]::DeviceIoControl($hb, $IOCTL_CLOCK, $c, 24, $c, 24, [ref]$ret, [IntPtr]::Zero)
                $q1 = [System.Diagnostics.Stopwatch]::GetTimestamp()
                if (-not $clockOk) { $readErr = "GET_CLOCK_CONFIG failed (Win32 $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()))"; break }
                $status = [System.BitConverter]::ToUInt32($c, 20)
                if ($status -ne 0) { $readErr = ("GET_CLOCK_CONFIG status 0x{0:X8}" -f $status); break }
                if ($null -eq $first) { $first = $c }
                $samples += ,([ordered]@{ qpcBefore = [long]$q0; qpcAfter = [long]$q1; phcNs = [long][System.BitConverter]::ToUInt64($c, 0) })
            }
            if ($readErr) {
                $entries += [pscustomobject]@{ Index = $i; Did = $did; Luid = $luid; IfIndex = $idn.IfIndex; Mac = $idn.Mac; Ok = $false; Timinca = 0; Tsauxc = 0; Error = $readErr; Samples = @() }
                continue
            }
            # Register snapshot of the SAME bound adapter.  Only VALID entries of this adapter (device ID and NET_LUID
            # echoed) are kept; TIMINCA/TSAUXC come from GET_CLOCK_CONFIG above.  Any failure leaves Registers empty:
            # nothing built on a register can then be verified (fail closed), and RegistersError says why.
            $regs = [ordered]@{}; $regStates = [ordered]@{}; $regErr = ''
            $sn = New-Object byte[] 280   # AVB_HW_SNAPSHOT_REQUEST: 24-byte header + 16 x AVB_HWREG_ENTRY (id, offset, value, state)
            [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]1), 0, $sn, 0, 4)   # AVB_HW_SNAPSHOT_VERSION
            if (-not [AvbHilIoctl]::DeviceIoControl($hb, $IOCTL_SNAP, $sn, 280, $sn, 280, [ref]$ret, [IntPtr]::Zero)) {
                $regErr = "QUERY_HW_SNAPSHOT failed (Win32 $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error()))"
            } elseif ([System.BitConverter]::ToUInt32($sn, 20) -ne 0) {
                $regErr = ("QUERY_HW_SNAPSHOT status 0x{0:X8}" -f [System.BitConverter]::ToUInt32($sn, 20))
            } elseif ([System.BitConverter]::ToUInt16($sn, 18) -ne $didv) {
                $regErr = ("QUERY_HW_SNAPSHOT reports DID 0x{0:X4}, bound DID {1}" -f [System.BitConverter]::ToUInt16($sn, 18), $did)
            } elseif ([System.BitConverter]::ToUInt64($sn, 8) -ne $idn.LuidValue) {
                $regErr = ("QUERY_HW_SNAPSHOT: snapshot net_luid 0x{0:X16} is not the bound LUID {1} (handle re-bound or adapter re-enumerated)" -f [System.BitConverter]::ToUInt64($sn, 8), $luid)
            } else {
                for ($k = 0; $k -lt [Math]::Min(16, [System.BitConverter]::ToUInt32($sn, 4)); $k++) {
                    $at = 24 + 16 * $k
                    $rid = [int][System.BitConverter]::ToUInt32($sn, $at)
                    if (-not $regNames.Contains($rid) -or $regNames[$rid] -in @('TIMINCA', 'TSAUXC')) { continue }
                    $rst = [System.BitConverter]::ToUInt32($sn, $at + 12)
                    # AVB_HWREG_STATE_VALID only gives a value; any other state is kept, so the baseline can tell a
                    # register this family has no readback for (NOT_IN_SSOT, NO_MMIO, NO_HAL) from a failed read.
                    if ($rst -ne 1) { $regStates[$regNames[$rid]] = [int]$rst; continue }
                    $regs[$regNames[$rid]] = [System.BitConverter]::ToUInt32($sn, $at + 8)
                }
            }
            $tasObs = $null
            if ($Tas) {
                $ss = Get-AvbHilBaselineSsot
                $tasMask = [uint32]0; foreach ($cb in 'INTEL_CAP_TSN_TAS', 'INTEL_CAP_TSN_FP') { if ($ss.Caps.ContainsKey($cb)) { $tasMask = $tasMask -bor [uint32]$ss.Caps[$cb] } }
                if ([uint32]$idn.Caps -band $tasMask) { $tasObs = Read-AvbHilTasState -Handle $hb -LuidValue $idn.LuidValue -DidValue $didv -Version $ss.TasQueryVersion -Size $ss.TasQuerySize }
            }
            $entries += [pscustomobject]@{ Index = $i; Did = $did; Luid = $luid; IfIndex = $idn.IfIndex; Mac = $idn.Mac; Ok = $true; Error = ''
                                           Timinca = [System.BitConverter]::ToUInt32($first, 8); Tsauxc = [System.BitConverter]::ToUInt32($first, 12)
                                           Samples = $samples; Registers = $regs; RegisterStates = $regStates; RegistersError = $regErr; Tas = $tasObs }
            } finally {
                [void][AvbHilIoctl]::CloseHandle($hb)
            }
        }
        # The capability mask of each entry as GET_ADAPTER_IDENTITY reported it (#592 F3, the hardware observation).
        foreach ($e in $entries) { $e | Add-Member -Force -NotePropertyName Capabilities -NotePropertyValue (@($idents | Where-Object { $_.Index -eq $e.Index })[0].Caps) }
        $res.Entries = $entries
        $res.Ok = $true
    } finally {
        [void][AvbHilIoctl]::CloseHandle($h)
    }
    return $res
}

function Get-AvbHilSandboxState {
    param([int]$PhcReads = 1)
    $st = @{ Ok = $true; Error = ''; Adapters = @(); ClockOk = $true; ClockError = ''; Clock = @() }
    $sf = $env:AVB_TEST_ADAPTER_STATE_FILE
    if (-not $sf -or -not (Test-Path -LiteralPath $sf)) {
        $st.Ok = $false; $st.ClockOk = $false; $st.Error = "sandbox state file not found: '$sf'"; $st.ClockError = $st.Error
        return $st
    }
    $j = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json
    $st.Adapters = @(foreach ($a in @($j.adapters)) {
        New-AvbHilAdapter ([string]$a.InstanceId) ([string]$a.PnpStatus) ([int]$a.Problem) ([string]$a.AdminStatus) ([string]$a.MediaStatus) ([string]$a.FilterBound) ([string]$a.Name)
    })
    # Optional clockError: adapter state observable, PHC clock state not (as a failed driver clock read).
    if ($j.PSObject.Properties['clockError'] -and $j.clockError) { $st.ClockOk = $false; $st.ClockError = [string]$j.clockError; return $st }
    # Optional PhcOffsetNs: the sandbox PHC runs at the QPC rate with that offset (a fake "sets the PHC" by changing it);
    # absent = no PHC samples, i.e. no PHC window (exactly like a hardware read that returned no SYSTIM).
    $f = [double][System.Diagnostics.Stopwatch]::Frequency
    $st.Clock = @(foreach ($c in @($j.clock)) {
        $samples = @()
        if ($c.PSObject.Properties['PhcOffsetNs']) {
            for ($r = 0; $r -lt [Math]::Max(1, $PhcReads); $r++) {
                if ($r -gt 0) { Start-Sleep -Milliseconds 2 }
                $q0 = [System.Diagnostics.Stopwatch]::GetTimestamp(); $q1 = $q0 + 10
                $samples += ,([ordered]@{ qpcBefore = [long]$q0; qpcAfter = [long]$q1; phcNs = [long]([double]($q0 + 5) * 1e9 / $f) + [long]$c.PhcOffsetNs })
            }
        }
        $sc = [pscustomobject]@{ Index = [int]$c.Index; Did = (ConvertTo-AvbDid ([string]$c.Did)); Ok = [bool]$c.Ok
                                 Timinca = [uint32]$c.Timinca; Tsauxc = [uint32]$c.Tsauxc; Error = ''; Samples = $samples
                                 Registers = (Get-AvbHilRegs $c); RegistersError = $(if ($c.PSObject.Properties['Registers']) { '' } else { 'sandbox: no snapshot registers' }) }
        # Optional identity (as the hardware observer reports it): Luid, InstanceId.  Absent = enumeration position only.
        if ($c.PSObject.Properties['Tas']) { $sc | Add-Member -NotePropertyName Tas -NotePropertyValue $c.Tas }   # optional TAS_QUERY_HW fixture (WP3 step 3)
        foreach ($idField in 'Luid', 'InstanceId') { if ($c.PSObject.Properties[$idField]) { $sc | Add-Member -NotePropertyName $idField -NotePropertyValue ([string]$c.$idField) } }   # not $f: QPC frequency above
        # Optional Capabilities: the INTEL_CAP_* mask as GET_ADAPTER_IDENTITY reports it.  Absent = not reported.
        if ($c.PSObject.Properties['Capabilities']) { $sc | Add-Member -NotePropertyName Capabilities -NotePropertyValue ([uint32]$c.Capabilities) }
        $sc
    })
    return $st
}

function Get-AvbHilState {
    param([int]$PhcReads = 1, [switch]$Tas)
    if ($script:IsSandbox) { return (Get-AvbHilSandboxState -PhcReads $PhcReads) }
    $st = @{ Ok = $true; Error = ''; Adapters = @(); ClockOk = $false; ClockError = ''; Clock = @() }
    $pnp = @()
    try {
        $pnp = @(Get-PnpDevice -Class Net -PresentOnly -ErrorAction Stop | Where-Object { $_.InstanceId -match '^PCI\\VEN_8086&DEV_[0-9A-Fa-f]{4}' })
    } catch {
        $st.Ok = $false; $st.Error = "Get-PnpDevice failed: $($_.Exception.Message)"
    }
    $na = @{}
    foreach ($n in @(Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue)) {
        if ($n.PnPDeviceID) { $na[([string]$n.PnPDeviceID).ToUpperInvariant()] = $n }
    }
    $bind = @{}
    foreach ($b in @(Get-NetAdapterBinding -ComponentID MS_IntelAvbFilter -IncludeHidden -ErrorAction SilentlyContinue)) {
        $bind[[string]$b.Name] = [string]$b.Enabled
    }
    $list = @()
    foreach ($d in $pnp) {
        $n = $na[([string]$d.InstanceId).ToUpperInvariant()]
        $problem = -1   # unknown = unhealthy, never silently 0
        if ($null -ne $d.ConfigManagerErrorCode) { $problem = [int]$d.ConfigManagerErrorCode }
        $admin = 'Unknown'; $media = 'Unknown'; $fb = 'Unknown'; $name = ''
        if ($null -ne $n) {
            $admin = [string]$n.AdminStatus; $media = [string]$n.Status; $name = [string]$n.Name
            if ($bind.ContainsKey($name)) { $fb = $bind[$name] }
        }
        $list += New-AvbHilAdapter ([string]$d.InstanceId) ([string]$d.Status) $problem $admin $media $fb $name
    }
    $st.Adapters = $list
    $ck = Get-AvbHilClockState -PhcReads $PhcReads -Tas:$Tas
    # Physical identity: the driver's base-miniport NET_LUID mapped to exactly one Intel PnP instance (Get-NetAdapter
    # NetLuid).  No or several matches -> no InstanceId -> IdentityVerified stays false (never guessed from the DID).
    $byLuid = @{}
    foreach ($n in @($na.Values)) {
        $lk = '0x{0:X16}' -f [uint64]$n.NetLuid
        if (-not $byLuid.ContainsKey($lk)) { $byLuid[$lk] = @() }
        $byLuid[$lk] += [string]$n.PnPDeviceID
    }
    foreach ($e in @($ck.Entries)) {
        $inst = ''
        if ($e.Luid -and $byLuid.ContainsKey($e.Luid) -and @($byLuid[$e.Luid]).Count -eq 1) { $inst = @($byLuid[$e.Luid])[0] }
        $e | Add-Member -NotePropertyName InstanceId -NotePropertyValue $inst -Force
    }
    $st.InstancesByLuid = $byLuid   # every NET_LUID with all its instances: the collector names AMBIGUOUS itself (#592)
    $st.ClockOk = $ck.Ok; $st.ClockError = $ck.Error; $st.Clock = $ck.Entries
    return $st
}

# An observation with a real execution bound (PR #606 review r5116041431), for the restoration's observations: Get-AvbHilState
# runs in a worker runspace of this process and the caller waits at most TimeoutMs, so a device query that does not return
# (DeviceIoControl, PnP/CIM) cannot hold the runner. A worker that did not return is abandoned, never stopped or killed (its call
# may be inside the driver); the next observation starts a new one, which loads this library once (about 1 s, inside the bound).
# Returns the state, or an unobservable state whose Stalled names the bound. AvbObserveScript is the worker's call (TC-ISOLATION-05-RUNNER
# replaces it by one that does not return). Nothing is terminated and no test is bounded by this.
# At most one worker is outstanding (operator 2027-01-02): while an abandoned worker has not returned, every call returns at once,
# stalled, naming it - no competing query beside it and no accumulating workers. Once it has returned, it is disposed (it is no
# longer running) and the next call starts a new worker.
$script:AvbObserveWorker = $null
$script:AvbObserveAbandoned = $null   # @{ Ps; Handle; SinceUtc; Bound } of the worker that did not return
$script:AvbObserveScriptDefault = 'param($PhcReads, $Tas) Get-AvbHilState -PhcReads $PhcReads -Tas:$Tas'
$script:AvbObserveScript = $script:AvbObserveScriptDefault
# Script: another query of this library for the same worker and bound (P-d's management query, Get-AvbBaselineManagementBounded),
# instead of the state observation.
function Invoke-AvbBoundedObservation {
    param([Parameter(Mandatory = $true)][int]$TimeoutMs, [int]$PhcReads = 1, [switch]$Tas, [string]$Script = '')
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $unobs = { param([string]$Why, [bool]$Stall) $u = @{ Ok = $false; Error = $Why; Adapters = @(); ClockOk = $false; ClockError = $Why; Clock = @() }; if ($Stall) { $u.Stalled = $Why }; $u }
    $done = { param($Ps, $H)   # waits for the rest of the bound; a worker that did not return is kept as abandoned, not stopped
        if ($H.AsyncWaitHandle.WaitOne([int][Math]::Max(1, $TimeoutMs - $sw.ElapsedMilliseconds))) { return $true }
        $script:AvbObserveWorker = $null
        $script:AvbObserveAbandoned = @{ Ps = $Ps; Handle = $H; SinceUtc = [datetime]::UtcNow.ToString('o'); Bound = $TimeoutMs }
        return $false }
    $ab = $script:AvbObserveAbandoned
    if ($ab) {
        if (-not $ab.Handle.IsCompleted) {
            return (& $unobs "an earlier observation (abandoned at its bound of $($ab.Bound) ms, $($ab.SinceUtc)) has not returned: no new observation is started beside it (a device query may still be running in this process)" $true) }
        try { $null = $ab.Ps.EndInvoke($ab.Handle) } catch { }   # it returned late; its result belongs to no one
        try { $ab.Ps.Runspace.Dispose(); $ab.Ps.Dispose() } catch { }
        $script:AvbObserveAbandoned = $null
    }
    if (-not $script:AvbObserveWorker) {
        $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
        $ps = [powershell]::Create(); $ps.Runspace = $rs
        $null = $ps.AddScript('param($Lib, $Sb, $Sup, $Root, $Ssot) . $Lib; $script:IsSandbox = $Sb; $script:HilSupported = $Sup; $script:repoRoot = $Root; $script:AvbBaselineSsotCache = $Ssot').
            AddArgument((Join-Path $script:AvbExecutionLibDir 'AvbTestExecution.ps1')).AddArgument([bool]$script:IsSandbox).AddArgument($script:HilSupported).AddArgument($script:repoRoot).AddArgument($script:AvbBaselineSsotCache)
        $h = $ps.BeginInvoke()
        if (-not (& $done $ps $h)) { return (& $unobs "the observation did not return within $TimeoutMs ms (its worker was still loading; a device query may still be running in this process)" $true) }
        try { $null = $ps.EndInvoke($h) } catch { return (& $unobs "observation worker not loaded: $($_.Exception.Message)" $false) }
        if ($ps.HadErrors) { $e = @($ps.Streams.Error | Select-Object -First 1 | ForEach-Object { $_.ToString() }) -join ''; return (& $unobs "observation worker not loaded: $e" $false) }
        $script:AvbObserveWorker = $ps
    }
    $ps = $script:AvbObserveWorker
    $ps.Commands.Clear(); $ps.Streams.ClearStreams()
    if ($Script) { $null = $ps.AddScript($Script) } else { $null = $ps.AddScript($script:AvbObserveScript).AddArgument($PhcReads).AddArgument([bool]$Tas) }
    $h = $ps.BeginInvoke()
    if (-not (& $done $ps $h)) { return (& $unobs "the observation did not return within $TimeoutMs ms (a device query may still be running in this process)" $true) }
    try { $out = @($ps.EndInvoke($h)) } catch { $script:AvbObserveWorker = $null; return (& $unobs "observation failed: $($_.Exception.Message)" $false) }
    if ($out.Count -eq 0) { return (& $unobs 'observation returned no state' $false) }
    $o = $out[-1]; if ($o -is [psobject] -and $o.PSObject.BaseObject -is [System.Collections.IDictionary]) { $o = $o.PSObject.BaseObject }
    return $o
}

# The runner's own observations outside the restoration boundary (#343 check, state before a test, suite start and end) with the same
# bound and worker (PR #606 review r5121722874). One that does not return (What names it) leaves a device query running in this
# process: no further reset in this session, and the next boundary's posttest or the suite-end record carries it to later suites
# (AvbRunnerStalls). It bounds the runner's query, never a test, and no test is skipped for it.
function Get-AvbRunnerHilState {
    param([Parameter(Mandatory = $true)][string]$What, [int]$PhcReads = 1, [switch]$Tas)
    $s = Invoke-AvbBoundedObservation -TimeoutMs ($script:AvbObserveSeconds * 1000) -PhcReads $PhcReads -Tas:$Tas
    if ($s.Stalled) {
        $why = "the $What did not return: $($s.Stalled)"
        $script:AvbRunnerStalls += $why
        if (-not $script:AvbRestorationSession['Unsettled']) { $script:AvbRestorationSession['Unsettled'] = "$why; no further reset in this session" }
        Write-Host "  [STATE] $why --- the tests go on; what it would have shown is not verified" -ForegroundColor Yellow
    }
    return $s
}

# Returns @{ Diffs = enforced differences (text, unchanged semantics); Warn = observed-only differences;
#           Items = the same findings structured: Kind diff|unobservable, Key (incident key = adapter|component|expected|observed),
#           Adapter, Component, Expected, Observed, IdentityVerified, Text }.
# Adapter identity: PnP instance id for adapter state; for clock registers the base-miniport NET_LUID the observer read
# with IOCTL_AVB_GET_ADAPTER_IDENTITY ('luid:<NET_LUID>'), verified when it maps to exactly one PnP instance.  An entry
# without a LUID (sandbox fakes) keeps 'drv:<DID>#<driver index>' - an enumeration position, NOT a physical identity
# (IdentityVerified = $false; global safety semantics apply).  Base and current in different modes never pair (fail closed).
function Get-AvbHilEntryField {
    param($Entry, [string]$Name)
    if ($Entry -is [System.Collections.IDictionary]) { if ($Entry.Contains($Name)) { return $Entry[$Name] }; return $null }
    if ($Entry.PSObject.Properties[$Name]) { return $Entry.$Name }
    return $null
}
function Get-AvbHilAdapterKey {
    param($Entry)
    $l = Get-AvbHilEntryField $Entry 'Luid'
    if ($l) { return "luid:$l" }
    return ("drv:{0}#{1}" -f (Get-AvbHilEntryField $Entry 'Did'), (Get-AvbHilEntryField $Entry 'Index'))
}
function Get-AvbHilAdapterLabel {
    param($Entry)
    $l = Get-AvbHilEntryField $Entry 'Luid'; $inst = Get-AvbHilEntryField $Entry 'InstanceId'
    if ($l) { return ("DID {0} (LUID {1}{2})" -f (Get-AvbHilEntryField $Entry 'Did'), $l, $(if ($inst) { ", $inst" } else { ', no unique PnP instance' })) }
    return ("DID {0} (driver index {1})" -f (Get-AvbHilEntryField $Entry 'Did'), (Get-AvbHilEntryField $Entry 'Index'))
}
function Test-AvbHilAdapterIdentityVerified {
    param($Entry)
    return [bool]((Get-AvbHilEntryField $Entry 'Luid') -and (Get-AvbHilEntryField $Entry 'InstanceId'))
}
function Compare-AvbHilState {
    param($Base, $Cur)
    $diffs = @(); $warn = @(); $items = @()
    $add = { param($Kind, $Adapter, $Comp, $Exp, $Obs, $Text, $Verified)
             $script:__cmpItems += ,([pscustomobject]@{ Kind = $Kind; Key = ("{0}|{1}|{2}|{3}" -f $Adapter, $Comp, $Exp, $Obs); Adapter = $Adapter; Component = $Comp
                                                        Expected = $Exp; Observed = $Obs; IdentityVerified = $Verified; Text = $Text }) }
    $script:__cmpItems = @()
    if (-not $Cur.Ok) {
        $diffs += "adapter state not observable: $($Cur.Error)"
        & $add 'unobservable' 'all-adapters' 'adapter-state' 'observable' 'unobservable' $diffs[-1] $false
    } else {
        $bMap = @{}; foreach ($a in $Base.Adapters) { $bMap[$a.InstanceId] = $a }
        $cMap = @{}; foreach ($a in $Cur.Adapters)  { $cMap[$a.InstanceId] = $a }
        foreach ($k in @($bMap.Keys)) {
            if (-not $cMap.ContainsKey($k)) { $diffs += "${k}: adapter no longer present"; & $add 'diff' "pnp:$k" 'presence' 'present' 'absent' $diffs[-1] $true; continue }
            foreach ($f in 'PnpStatus', 'Problem', 'AdminStatus', 'FilterBound') {
                if ([string]$bMap[$k].$f -ne [string]$cMap[$k].$f) { $diffs += ("{0}: {1} {2} -> {3}" -f $k, $f, $bMap[$k].$f, $cMap[$k].$f); & $add 'diff' "pnp:$k" $f ([string]$bMap[$k].$f) ([string]$cMap[$k].$f) $diffs[-1] $true }
            }
            # Enforced (P0 2026-10-21): a link that does not return within the settle window is a state change.
            if ([string]$bMap[$k].MediaStatus -ne [string]$cMap[$k].MediaStatus) {
                $diffs += ("{0}: link {1} -> {2}" -f $k, $bMap[$k].MediaStatus, $cMap[$k].MediaStatus)
                & $add 'diff' "pnp:$k" 'MediaStatus' ([string]$bMap[$k].MediaStatus) ([string]$cMap[$k].MediaStatus) $diffs[-1] $true
            }
        }
        foreach ($k in @($cMap.Keys)) { if (-not $bMap.ContainsKey($k)) { $diffs += "${k}: adapter appeared"; & $add 'diff' "pnp:$k" 'presence' 'absent' 'present' $diffs[-1] $true } }
    }
    if ($Base.ClockOk) {
        if (-not $Cur.ClockOk) {
            $diffs += "PHC clock state not observable: $($Cur.ClockError)"
            & $add 'unobservable' 'all-adapters' 'clock-state' 'observable' 'unobservable' $diffs[-1] $false
        } else {
            $bc = @{}; foreach ($c in $Base.Clock) { $bc[(Get-AvbHilAdapterKey $c)] = $c }
            $cc = @{}; foreach ($c in $Cur.Clock)  { $cc[(Get-AvbHilAdapterKey $c)] = $c }
            foreach ($k in @($bc.Keys)) {
                $b = $bc[$k]; $lb = Get-AvbHilAdapterLabel $b
                if (-not $cc.ContainsKey($k)) { $diffs += "${lb}: no longer enumerated by the driver"; & $add 'diff' $k 'enumeration' 'enumerated' 'absent' $diffs[-1] (Test-AvbHilAdapterIdentityVerified $b); continue }
                $c = $cc[$k]; $lc = Get-AvbHilAdapterLabel $c; $vf = (Test-AvbHilAdapterIdentityVerified $b) -and (Test-AvbHilAdapterIdentityVerified $c)
                if ($b.Ok -and -not $c.Ok) { $diffs += ("{0}: clock config no longer readable ({1})" -f $lc, $c.Error); & $add 'unobservable' $k 'clock-config' 'readable' 'unreadable' $diffs[-1] $vf; continue }
                if ($b.Ok -and $c.Ok -and $b.Timinca -ne $c.Timinca) {
                    $diffs += ("{0}: TIMINCA 0x{1:X8} -> 0x{2:X8}" -f $lc, $b.Timinca, $c.Timinca)
                    & $add 'diff' $k 'TIMINCA' ('0x{0:X8}' -f [uint32]$b.Timinca) ('0x{0:X8}' -f [uint32]$c.Timinca) $diffs[-1] $vf
                }
                if ($b.Ok -and $c.Ok -and $b.Tsauxc -ne $c.Tsauxc) {
                    $diffs += ("{0}: TSAUXC 0x{1:X8} -> 0x{2:X8}" -f $lc, $b.Tsauxc, $c.Tsauxc)
                    & $add 'diff' $k 'TSAUXC' ('0x{0:X8}' -f [uint32]$b.Tsauxc) ('0x{0:X8}' -f [uint32]$c.Tsauxc) $diffs[-1] $vf
                }
                # Snapshot registers read VALID both times: a change is an observed difference.  A register read only once is
                # no difference - it only keeps its group unverifiable (Get-AvbHilVerifiableState).
                if ($b.Ok -and $c.Ok) {
                    $bR = Get-AvbHilRegs $b; $cR = Get-AvbHilRegs $c
                    foreach ($rn in @($bR.Keys)) {
                        if (-not $cR.Contains($rn) -or $bR[$rn] -eq $cR[$rn]) { continue }
                        $diffs += ("{0}: {1} 0x{2:X8} -> 0x{3:X8}" -f $lc, $rn, $bR[$rn], $cR[$rn])
                        & $add 'diff' $k $rn ('0x{0:X8}' -f $bR[$rn]) ('0x{0:X8}' -f $cR[$rn]) $diffs[-1] $vf
                    }
                }
            }
            foreach ($k in @($cc.Keys)) {
                if (-not $bc.ContainsKey($k)) { $diffs += ("{0}: newly enumerated by the driver" -f (Get-AvbHilAdapterLabel $cc[$k])); & $add 'diff' $k 'enumeration' 'absent' 'enumerated' $diffs[-1] (Test-AvbHilAdapterIdentityVerified $cc[$k]) }
            }
        }
    }
    $items = @($script:__cmpItems); $script:__cmpItems = @()
    return @{ Diffs = $diffs; Warn = $warn; Items = $items }
}

# Incident resolution (pure).  $Open: ordered map incident key -> @{ IncidentId; Key; observations }.  An item whose key
# matches an OPEN incident is an additional observation of it ('confirmed'); otherwise a new incident ('opened').
# Closed (verified-restored) incidents are never in $Open, so a recurrence opens a new incident.
function Resolve-AvbHilIncident {
    param($Open, $Item, [string]$Check, [string]$Record, [string]$IncidentId = '')
    $obs = [ordered]@{ check = $Check; record = $Record; utc = (Get-Date).ToUniversalTime().ToString('o'); observed = $Item.Observed }
    if ($Open.Contains($Item.Key)) {
        $inc = $Open[$Item.Key]; $inc.observations = @(@($inc.observations) + @($obs))
        return @{ IncidentId = $inc.IncidentId; Role = 'confirmed'; Key = $Item.Key }
    }
    $id = if ($IncidentId) { $IncidentId } else { [guid]::NewGuid().ToString() }
    $Open[$Item.Key] = @{ IncidentId = $id; Key = $Item.Key; Adapter = $Item.Adapter; Component = $Item.Component; Expected = $Item.Expected
                          Observed = $Item.Observed; IdentityVerified = $Item.IdentityVerified; observations = @($obs) }
    return @{ IncidentId = $id; Role = 'opened'; Key = $Item.Key }
}

# Runner status -> results verdict.  Distinct categories are kept distinct; an unknown status throws (a silent
# default would turn a new status into a pass).
function ConvertTo-AvbRunnerVerdict {
    param([string]$Status)
    switch -Exact ($Status) {
        'PASSED'                      { return 'PASSED' }
        'FAILED'                      { return 'FAILED' }
        'FAILED(SKIP_ONLY)'           { return 'FAILED' }
        'FAILED(TIMEOUT)'             { return 'FAILED(TIMEOUT)' }
        'FAILED(INCONCLUSIVE)'        { return 'INCONCLUSIVE' }
        'INCOMPLETE(NOT_IMPLEMENTED)' { return 'INCOMPLETE' }
        'FAILED(INFRA)'               { return 'INFRA_FAILURE' }
        'FAILED(BUILD)'               { return 'INFRA_FAILURE' }
        'INFRA_FAILURE'               { return 'INFRA_FAILURE' }
        'CLEANUP_FAILED'              { return 'CLEANUP_FAILED' }
        'INCONCLUSIVE_RESTORATION'    { return 'INCONCLUSIVE_RESTORATION' }
        'FAILED_SETUP'                { return 'FAILED_SETUP' }
        'BLOCKED'                     { return 'BLOCKED(SAFETY)' }
        'BLOCKED(SAFETY)'             { return 'BLOCKED(SAFETY)' }
        'BLOCKED(PROVENANCE)'         { return 'BLOCKED(PROVENANCE)' }
        'BLOCKED(TESTCASE)'           { return 'BLOCKED(TESTCASE)' }   # executed; no FAIL; BLOCKED testcases (exit 3, confirmed by the lines)
        'SKIPPED'                     { return 'SKIPPED' }
        'SKIPPED(INFRA)'              { return 'SKIPPED' }
        'COVERAGE-GAP'                { return 'COVERAGE-GAP' }
        'NOT_APPLICABLE(CONTEXT)'     { return 'NOT_APPLICABLE' }      # registered for another execution context; never started (D4)
    }
    throw "Unknown runner status '$Status' - map it in ConvertTo-AvbRunnerVerdict (tools/lib/AvbTestExecution.ps1)"
}

# -Check: a runner check attributed to the current item (post-test state, driver health); not a test execution.
function Add-AvbResult {
    param([string]$Name, [string]$Status, $Exit, [string]$Reason = '', [string]$LogPath = '', [string[]]$Lines = @(), [switch]$Check, [object[]]$Incidents = @())
    $script:results += [PSCustomObject]@{ Name = $Name; Status = $Status; Exit = $Exit }
    $it = $script:AvbItem
    $executed = ($null -ne $it -and $it.Executed -and -not $Check)
    $r = [ordered]@{
        name = $Name; entry = $(if ($it) { $it.Entry } else { $Name }); suite = $Suite; configuration = $Configuration
        verdict = (ConvertTo-AvbRunnerVerdict $Status); status = $Status; executed = $executed; check = [bool]$Check
        exitCode = $(if ($executed) { $it.ProcessExit } else { $null })
        artifact = $(if ($it) { $it.Artifact } else { $null }); artifactSha256 = $(if ($it) { $it.Sha256 } else { $null })
        arguments = $(if ($it) { $it.Arguments } else { '' }); safetyClass = $(if ($it) { $it.Class } else { '' })
        targetDid = $(if ($it -and $it.Target) { $it.Target } else { $null })
        provenance = $(if ($it) { $it.Provenance } else { $null })   # @{ verified; enforced; reason } when the provenance gate applied
        reason = $Reason; logPath = $(if ($LogPath) { $LogPath } elseif ($executed) { $it.LogPath } else { $null })
        startedUtc = $(if ($executed) { $it.StartedUtc } else { $null }); durationSeconds = $(if ($executed) { $it.DurationSeconds } else { $null })
        budget = $(if ($it -and -not $Check) { $it.Budget } else { $null })   # Get-AvbItemBudgetRecord (#486 AC-16): authorized, derived, origins
        testcases = @()
        incidents = @($Incidents | ForEach-Object { [ordered]@{ incidentId = $_.IncidentId; role = $_.Role; key = $_.Key } })
    }
    $tcLines = if ($Lines.Count -gt 0) { $Lines } elseif ($executed -and $null -ne $it.Output) { @($it.Output -split "`r?`n") } else { @() }
    $r.testcases = Get-AvbTestcaseVerdicts -Lines $tcLines   # already an array (unary-comma return); @() would nest it
    if ($executed) {
        # Unresolved cleanup of earlier tests of this run that this test followed: visible, never silently inherited; the
        # test establishes its own setup (Q 2026-10-28).
        $r['precedingCleanup'] = @($script:AvbCleanup | Where-Object { $_.outcome -in @('FAILED', 'NOT_VERIFIED') } |
                                   ForEach-Object { [ordered]@{ record = $_.record; outcome = $_.outcome; reason = $_.reason } })
        $it.Record = $r   # the post-test check attaches this test's cleanup result
    }
    $script:AvbResultRecords += ,$r
}

# Cleanup is mandatory lifecycle work, reported independently of functional verdicts (Q 2026-10-28, binding): it never
# changes a testcase verdict, never fails the functional suite result and never blocks a later test.  Outcome per executed
# item: SUCCESS (restoration verified by independent re-read), FAILED (a difference was observed), NOT_VERIFIED (what may
# have changed is not observable - never SUCCESS, never FAILED without evidence), NOT_REQUIRED (nothing to restore).
# Attempted: the runner never restores anything; cleanup belongs to the test, which the runner does not observe.
# -NoItem: a suite-level (session) check, attributed to no test.  -Incidents: session-record incident references.
function Add-AvbCleanupResult {
    param([string]$Display, [string]$Class, [string]$Required, [string]$Outcome, [string]$Reason, [string[]]$Observations = @(),
          [string]$Testcase = 'TC-INFRA-STATE-002', [string]$Subject = '', [switch]$NoItem, [object[]]$Incidents = @())
    $it = if ($NoItem) { $null } else { $script:AvbItem }
    $c = [ordered]@{
        record = $Display; entry = $(if ($it) { $it.Entry } else { $Display }); targetDid = $(if ($it -and $it.Target) { $it.Target } else { $null })
        safetyClass = $Class; testcase = $Testcase; required = $Required; attempted = 'UNKNOWN'; attemptedBy = 'the test (not observed by the runner)'
        outcome = $Outcome; adapters = @($(if ($it -and $it.Target) { $it.Target } elseif ($script:HilBaseline -and $script:HilBaseline.Clock) { @($script:HilBaseline.Clock | ForEach-Object { $_.Did }) }) | Where-Object { $_ })
        observations = @($Observations); reason = $Reason; evidence = @(@($(if ($it) { $it.LogPath }), $script:ResultsJsonPath) | Where-Object { $_ })
        incidents = @($Incidents | ForEach-Object { [ordered]@{ incidentId = $_.IncidentId; role = $_.Role; key = $_.Key } })
    }
    $script:AvbCleanup += ,$c
    if ($it -and $it.Record) { $it.Record['cleanup'] = $c }
    $color = if ($Outcome -in @('FAILED', 'NOT_VERIFIED')) { 'Yellow' } else { 'DarkGray' }
    Write-Host ("  [CLEANUP:{0}] {1}: {2} ({3}): {4}{5} --- reported separately; the functional verdict is unchanged and later tests are not blocked" -f $Outcome, $Testcase,
                $(if ($Subject) { $Subject } else { "after $Display" }), $Class, $Reason, (Format-HilIncidentRefs $Incidents)) -ForegroundColor $color
}

# Evidence class of a results document.  A -LocalDiagnostic run (provenance reported, not enforced) is LOCAL_DIAGNOSTIC:
# never 'ci', never 'local' / 'local-pre-commit'.  A sandbox run stays 'sandbox' whatever it requested.
# Identity of the installed driver for this run (results document 'installedDriver').  Read-only SHA256 comparison with
# the local driver builds (build\x64\<Config>\IntelAvbFilter\IntelAvbFilter.sys) and, in CI, the staged package SHA256.
# A runner never installs, replaces or starts a driver (LocalSuites.ps1 / FullSuite.ps1 and the CI deployment do).
function Get-AvbInstalledDriverIdentity {
    param([string]$InstalledPath, [string]$RepoRoot, [string]$Configuration, [string]$StagedSha256)
    $id = [ordered]@{ path = $InstalledPath; sha256 = $null; identifiedAs = 'NOT_INSTALLED'; requestedConfiguration = $Configuration; matchesConfiguration = $false; builds = [ordered]@{} }
    foreach ($c in 'Debug', 'Release') {
        $p = Join-Path $RepoRoot "build\x64\$c\IntelAvbFilter\IntelAvbFilter.sys"
        $id.builds[$c] = if (Test-Path -LiteralPath $p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash } else { $null }
    }
    if (-not (Test-Path -LiteralPath $InstalledPath)) { return $id }
    $id.sha256 = (Get-FileHash -LiteralPath $InstalledPath -Algorithm SHA256).Hash
    if ($StagedSha256 -and $id.sha256 -eq $StagedSha256.ToUpperInvariant()) { $id.identifiedAs = 'STAGED'; $id.matchesConfiguration = $true; return $id }
    $hit = @($id.builds.Keys | Where-Object { $id.builds[$_] -eq $id.sha256 })
    $id.identifiedAs = if ($hit.Count -eq 1) { $hit[0] } else { 'UNIDENTIFIED' }
    $id.matchesConfiguration = ($id.identifiedAs -eq $Configuration)
    return $id
}

function Get-AvbEvidenceClass {
    param([bool]$UnderGitHubActions, [bool]$IsSandbox, [bool]$LocalDiagnostic, $Source)
    if ($UnderGitHubActions -and -not $IsSandbox) { return 'ci' }
    if ($IsSandbox) { return 'sandbox' }
    if ($LocalDiagnostic) { return 'LOCAL_DIAGNOSTIC' }
    if ($Source -and $Source.Mode -eq 'local' -and $Source.Dirty) { return 'local-pre-commit' }
    return 'local'
}

# Atomic write of the results document (Save-AvbJsonAtomic: always the previous or the new complete document); returns
# the path.  Written after every work item with overall IN_PROGRESS and exitCode null (#592), and once more by Complete-AvbRun.
function Write-AvbResultsJson {
    param([Nullable[int]]$ExitCode, [string]$Overall, [System.Collections.IDictionary]$InFlight = $null)
    $records = @($script:AvbResultRecords)
    $counts = [ordered]@{}
    foreach ($v in 'PASSED', 'FAILED', 'FAILED(TIMEOUT)', 'BLOCKED(PROVENANCE)', 'BLOCKED(SAFETY)', 'BLOCKED(TESTCASE)', 'SKIPPED', 'COVERAGE-GAP',
                   'INCOMPLETE', 'INCONCLUSIVE', 'INFRA_FAILURE', 'CLEANUP_FAILED', 'INCONCLUSIVE_RESTORATION', 'FAILED_SETUP', 'NOT_APPLICABLE') {
        $counts[$v] = @($records | Where-Object { $_.verdict -eq $v }).Count
    }
    # One persistent discrepancy = one incident, whatever number of independent checks observed it (Decision B).  Since
    # Q 2026-10-28 the observations are cleanup results (Add-AvbCleanupResult), never CLEANUP_FAILED result rows.
    $cleanRecs = @($script:AvbCleanup | Where-Object { $_.outcome -eq 'FAILED' })
    $incIds = @($cleanRecs | ForEach-Object { @($_.incidents) } | Where-Object { $_ } | ForEach-Object { $_.incidentId } | Sort-Object -Unique)
    $cleanupIncidents = @(foreach ($id in $incIds) {
        $obsRecs = @($cleanRecs | Where-Object { @($_.incidents | Where-Object { $_.incidentId -eq $id }).Count -gt 0 })
        [ordered]@{ incidentId = $id; key = @(@($obsRecs[0].incidents) | Where-Object { $_.incidentId -eq $id })[0].key
                    observations = @($obsRecs | ForEach-Object { $r = $_; [ordered]@{ record = $r.record; role = @(@($r.incidents) | Where-Object { $_.incidentId -eq $id })[0].role } }) } })
    $src = $script:SourceIdentity
    $evidence = Get-AvbEvidenceClass -UnderGitHubActions $script:UnderGitHubActions -IsSandbox $script:IsSandbox -LocalDiagnostic ([bool]$LocalDiagnostic) -Source $src
    $adapters = @()
    if ($script:HilBaseline -and $script:HilBaseline.Adapters) {
        $adapters = @($script:HilBaseline.Adapters | ForEach-Object { [ordered]@{ instanceId = $_.InstanceId; did = $_.Did; name = $_.Name; filterBound = $_.FilterBound } })
    }
    $doc = [ordered]@{
        schema = 'avb-runner-results/1'; producer = $script:Producer
        suite = $Suite; configuration = $Configuration; executionContext = $script:ExecutionContext; evidenceClass = $evidence; provenanceEnforced = (-not $LocalDiagnostic); host = $env:COMPUTERNAME
        startedUtc = $script:AvbRunStartedUtc; finishedUtc = (Get-Date).ToUniversalTime().ToString('o')
        github = $(if ($script:UnderGitHubActions) { [ordered]@{ runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; sha = $env:GITHUB_SHA
                                                                 expectedRevision = $env:AVB_HIL_EXPECTED_REVISION; workflow = $env:GITHUB_WORKFLOW } } else { $null })
        source = $(if ($src) { [ordered]@{ ok = $src.Ok; revision = $src.Revision; dirty = $src.Dirty; mode = $src.Mode; digest = $src.Digest; error = $src.Error } } else { $null })
        buildManifest = $(if ($script:BuildManifest) { [ordered]@{ ok = $script:BuildManifest.Ok; path = $script:BuildManifest.Path; error = $script:BuildManifest.Error } } else { $null })
        driverIdentity = [ordered]@{ source = 'environment (HIL_DRIVER_*), not verified by this runner'; version = $env:HIL_DRIVER_VERSION; sha256 = $env:HIL_DRIVER_SHA256 }
        # Present hardware at session start and end as the runner observed it (#444 AC6, #592 F3); null without a hardware path.
        # The adapter view and family coverage of the session start (#444 AC1/AC6 reporting part, #592 F4); without a resolved
        # adapterTypes policy both are null and viewError names why. A report: no priority read, no acceptance derived.
        hardware = ConvertTo-AvbHardwareSection -Start $script:HwObsStart -End $script:HwObsEnd -Invocations @($script:AvbInvocationReports) `
                       -Policy $(if ($script:HwObsStart) { (Get-AvbRunAdapterTypes).Policy }) -PolicyError $(if ($script:HwObsStart) { (Get-AvbRunAdapterTypes).Error }) -Configuration $Configuration
        installedDriver = $script:InstalledDriver
        adapters = $adapters; stateHalt = $script:stateHalt
        machineSafety = $(if ($script:HilSafetyState) { [ordered]@{ path = $script:HilSafetyPath; stateAtStart = $script:HilSafetyState.State; why = $script:HilSafetyState.Why } } else { $null })
        executedCount = @($records | Where-Object { $_.executed }).Count; notExecutedCount = @($records | Where-Object { -not $_.executed -and -not $_.check }).Count
        counts = $counts; cleanupObservations = $cleanRecs.Count; cleanupIncidents = $cleanupIncidents
        # Independent of counts/overall (Q 2026-10-28): one cleanup result per executed Hardware* item.
        cleanupCounts = $(& { $cc = [ordered]@{}; foreach ($o in 'SUCCESS', 'FAILED', 'NOT_VERIFIED', 'NOT_ATTEMPTED', 'NOT_REQUIRED') { $cc[$o] = @($script:AvbCleanup | Where-Object { $_.outcome -eq $o }).Count }; $cc })
        cleanup = @($script:AvbCleanup)
        overall = $Overall; exitCode = $ExitCode; records = $records
        # The shared report (#592, DES-C-TEST-011 6.5): run provenance and the canonical report of every invocation so far.
        # It reports; overall, exitCode and records above stay the acceptance (WP2 changes no aggregate behaviour).
        report = ConvertTo-AvbReportSection -Run (Get-AvbRunReportProvenance -EvidenceClass $evidence -Source $src) -Invocations @($script:AvbInvocationReports) `
                     -Status $(if ($Overall -in @('IN_PROGRESS', 'INTERRUPTED')) { $Overall } else { 'COMPLETE' }) -InFlight $(if ($Overall -eq 'IN_PROGRESS') { $InFlight } else { $null })
    }
    Save-AvbJsonAtomic -Path $script:ResultsJsonPath -Value $doc
    return $script:ResultsJsonPath
}

# The resolved adapterTypes policy of the Registry this run read (Get-AvbAdapterTypes, which also reads include\intel_pci_ids.h),
# resolved once per run for the hardware section's views. A failure to resolve it is kept as Error, never replaced by an
# empty policy (CI run 51137189500: a missing header must not cost the results document, nor be hidden).
function Get-AvbRunAdapterTypes {
    if ($null -eq $script:AvbAdapterTypesResolved) {
        $script:AvbAdapterTypesResolved = if (-not ($script:RegistryRead -and $script:RegistryRead.Registry)) { [pscustomobject]@{ Policy = $null; Error = 'the runner read no Registry' } }
            else { try { [pscustomobject]@{ Policy = (Get-AvbAdapterTypes -Registry $script:RegistryRead.Registry); Error = '' } } catch { [pscustomobject]@{ Policy = $null; Error = $_.Exception.Message } } }
    }
    return $script:AvbAdapterTypesResolved
}

# Provenance of this run for the report (Get-AvbRunProvenance): the CI block only for CI evidence; the driver is the installed
# file this runner hashed (none: null); the adapter type policy of the Registry the run read, hashed once per run.
function Get-AvbRunReportProvenance {
    param([string]$EvidenceClass, $Source)
    if ($null -eq $script:AvbAdapterPolicy) {
        $script:AvbAdapterPolicy = if ($script:RegistryRead -and $script:RegistryRead.Registry) { Get-AvbAdapterTypesDigest -Registry $script:RegistryRead.Registry } else { [pscustomobject]@{ Present = $false; Sha256 = $null } }
    }
    # job and matrix OS identify the CI leg of a configuration (Option A): GITHUB_JOB, and AVB_CI_MATRIX_OS which the CI
    # Unit and Integration jobs set from matrix.os (GitHub exposes no matrix value to a step otherwise).
    $gh = if ($EvidenceClass -eq 'ci') { @{ runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; workflow = $env:GITHUB_WORKFLOW; job = $env:GITHUB_JOB; matrixOs = $env:AVB_CI_MATRIX_OS } } else { $null }
    $runId = if ($gh) { "$($env:GITHUB_RUN_ID)/$($env:GITHUB_RUN_ATTEMPT)" } else { "$EvidenceClass/$($env:COMPUTERNAME)/$($script:AvbRunStartedUtc)" }
    # Driver identity by verification scope (design 6.5, operator 2026-12-22): a hardware suite names the staged driver of the
    # deploy-staging manifest (HIL_STAGED_DRIVER_SHA256, set by hil.yml authorize; absent outside HIL) and the installed one
    # this runner hashed, and under CI the upstream CI run it was authorized from; any other run is hardware-independent and
    # names no driver.  Nothing is built, deployed or hashed for this record.
    $hw = @{}
    if ($IsHardwareSuite) {
        $hw = @{ Scope = 'HARDWARE'; StagedDriverSha256 = [string]$env:HIL_STAGED_DRIVER_SHA256; InstalledDriverSha256 = $(if ($script:InstalledDriver) { [string]$script:InstalledDriver.sha256 } else { '' }) }
        if ($EvidenceClass -eq 'ci' -and $env:HIL_UPSTREAM_RUN_ID) { $hw.Upstream = [ordered]@{ runId = $env:HIL_UPSTREAM_RUN_ID; runAttempt = $env:HIL_UPSTREAM_RUN_ATTEMPT } }
    } else { $hw = @{ Scope = 'HARDWARE_INDEPENDENT' } }
    return Get-AvbRunProvenance -EvidenceClass $EvidenceClass -SourceRevision $(if ($Source) { $Source.Revision }) -SourceDirty $(if ($Source) { $Source.Dirty }) `
        -Configuration $Configuration -Suite $Suite -RunnerHost $env:COMPUTERNAME -GitHub $gh -AdapterTypes $script:AvbAdapterPolicy -RunId $runId @hw
}

# Completion of a run: results document first, then the exit code it records ($script:AvbRunExitCode; the entry point exits).
function Complete-AvbRun {
    param([int]$Code, [string]$Overall)
    if ($script:RunMarkerPath) { Remove-Item -LiteralPath $script:RunMarkerPath -Force -ErrorAction SilentlyContinue }
    if ($script:HilLockAcquired) {
        $rel = Exit-AvbHilLock -Owner $script:HilLockAcquired -Path $script:HilLockPath
        if ($rel.Ok) { Write-Note "Machine lock released" } else { Write-Fail "machine lock NOT released: $($rel.Why)" }
    }
    try {
        $p = Write-AvbResultsJson -ExitCode $Code -Overall $Overall
        Write-Note "Results JSON: $p"
        if ($ExportGitHubEnv) { "AVB_RESULTS_JSON=$p" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8 }
    } catch {
        Write-Fail "results JSON could not be written: $($_.Exception.Message) --- run reported as failed"
        $script:AvbRunExitCode = 1; return
    }
    $script:AvbRunExitCode = $Code; $script:AvbRunOverall = $Overall
}

function Add-HilFailureRecord {
    param([string]$Display, [string]$Status, [string]$Stem, [string]$Line, [switch]$Check, [object[]]$Incidents = @(),
          [string]$Entry = '', [string]$Disposition = '', [string]$Reason = '')
    $script:failedTests++
    $script:totalTests++
    Write-Host "  $Line" -ForegroundColor Red
    $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
    $p = Join-Path $script:logsDir ("{0}.exe_{1}.log" -f $Stem, $ts)
    $i = 2
    while (Test-Path -LiteralPath $p) { $p = Join-Path $script:logsDir ("{0}~{1}.exe_{2}.log" -f $Stem, $i, $ts); $i++ }
    $Line | Set-Content -LiteralPath $p -Encoding utf8
    Add-AvbResult -Name $Display -Status $Status -Exit 'N/A' -Reason $Line -LogPath $p -Lines @($Line) -Check:$Check -Incidents $Incidents
    # A selected invocation that a gate did not start (D2): its disposition beside the record, which stays as it was.
    if ($Disposition) { Add-AvbNotDispatched -Entry $Entry -Display $Display -Stem $Stem -Disposition $Disposition -Reason $Reason }
}

# Earlier suites of the same run or job (#458, comment 7008463710, Q 2026-11-19): their results are EVIDENCE about those
# attempts, never a veto on this run.  Returns @{ Notes; Live }: Notes = every non-passing record, state halt, unreadable
# results document and killed-runner marker, reported by this run; Live = the processes such a record names (survivors of a
# timed-out tree that did not terminate, with PID and start time; an earlier runner's PID from its run-in-progress marker).
# A Live entry is a conflict only while that process is running NOW (Get-AvbHilLiveConflict, before each non-ReadOnly item).
# Only this run's own results document is excluded - never a directory: LocalSuites' -PriorResultsDir lies inside the
# runner's logs directory (TEST-HILGATE-069).  A run-in-progress.json found here is never this run's own: it is written
# after this check, so it belongs to an earlier suite whose runner died (or still runs).
function Get-AvbPriorEvidence {
    param([string]$Dir, [string]$OwnResultsPath = '')
    $res = @{ Notes = @(); Live = @() }
    if (-not (Test-Path -LiteralPath $Dir)) { return $res }
    $own = if ($OwnResultsPath) { [System.IO.Path]::GetFullPath($OwnResultsPath) } else { $null }
    # Name filter in Where-Object: Windows PowerShell 5.1 ignores -Include together with -LiteralPath, which made every
    # file in the directory (LocalSuites' console-*.log transcripts, its report, repro-*.json) a "results document".
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Recurse -File -ErrorAction Stop | Where-Object { $_.Name -like 'results-*.json' -or $_.Name -eq 'run-in-progress.json' })) {
        if ($own -and [string]::Equals($f.FullName, $own, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($f.Name -eq 'run-in-progress.json') {
            $m = try { Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { $null }
            $mPid = if ($m -and $m.PSObject.Properties['pid']) { [int]$m.pid } else { 0 }
            $res.Notes += ("{0}: run-in-progress marker - that runner ended without a results document (hardware state unverified){1}" -f $f.Directory.Name,
                           $(if ($mPid) { "; its pid $mPid is checked for liveness before each non-ReadOnly item" } else { '' }))
            if ($mPid) { $res.Live += ,([ordered]@{ pid = $mPid; name = ''; startTimeUtc = ''; notAfterUtc = [string]$m.startedUtc; origin = "earlier runner $($m.suite)/$($m.configuration) (run-in-progress marker)" }) }
            continue
        }
        try { $d = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { $res.Notes += "unreadable results document $($f.Name)"; continue }
        if ($d.stateHalt) { $res.Notes += "$($d.suite): state halt recorded: $($d.stateHalt)" }
        foreach ($r in @($d.records)) {
            if ($r.verdict -in @('PASSED', 'SKIPPED')) { continue }
            $what = "$($d.suite): $($r.name)=$($r.verdict)"
            if ($r.verdict -eq 'FAILED(TIMEOUT)' -and -not ($r.PSObject.Properties['timeoutDisposition'] -and $r.timeoutDisposition -in @('TERMINATED_STATE_VERIFIED', 'TERMINATED'))) {
                $sv = @(if ($r.PSObject.Properties['survivors']) { @($r.survivors) | Where-Object { $_ } })
                if ($sv.Count -eq 0) { $what += ': termination not evidenced, no surviving process recorded' }
                else {
                    $what += (": termination not evidenced; surviving pid(s) {0} checked for liveness before each non-ReadOnly item" -f (($sv | ForEach-Object { $_.pid }) -join ', '))
                    foreach ($s in $sv) { $res.Live += ,([ordered]@{ pid = [int]$s.pid; name = [string]$s.name; startTimeUtc = [string]$s.startTimeUtc; notAfterUtc = ''; origin = "$($d.suite) $($r.name) (timed out)" }) }
                }
            }
            $res.Notes += $what
        }
    }
    return $res
}
# The live operations of this runner, brought up to date from its job (PR #606 review r5122977466): a process an earlier test left
# running can have started another one since the last boundary and have exited. At the call no test of this runner runs, so a job
# member is left over if its parent chain breaks (its starter exited) or leads to a recorded live operation; the runner's own
# helpers lead to the runner. Returns @{ Why = '' or why the job could not be read (after one repeat: membership may change during
# it); Stalled = the census did not return }. All its process queries together have the bound TimeoutMs, through the worker of
# Invoke-AvbBoundedObservation: a CIM query has none of its own.
# An empty job stays empty until the runner starts something, so the check holds until the operation that follows it.
function Update-AvbHilLiveOps {
    param([int]$TimeoutMs = ($script:AvbObserveSeconds * 1000))
    $jobSw = [System.Diagnostics.Stopwatch]::StartNew(); $jobRead = @{ Why = ''; Stalled = '' }
    $census = {
        $left = [int]($TimeoutMs - $jobSw.ElapsedMilliseconds)
        if ($left -lt 20) { throw "no time left of the bound of $TimeoutMs ms for the process census" }   # not started: it could only be abandoned
        $o = Invoke-AvbBoundedObservation -TimeoutMs $left -Script "@{ Ok = `$true; Rows = @(& { $($script:AvbProcessCensus) }) }"
        if ($o.Stalled) { $jobRead.Stalled = [string]$o.Stalled; throw "process census: $($o.Stalled)" }
        if (-not $o.Ok) { throw "process census: $($o.Error)" }
        $o.Rows }
    if (-not ($script:AvbProcJob -and $script:AvbProcJob.Ok)) { return $jobRead }   # no test of this runner has started yet, or no ownership (the boundary reports it)
    $q = Get-AvbOwnedSurvivors -NotBefore ([datetime]::MinValue) -RootPid $PID -Census $census
    if (-not $q.Ok -and -not $jobRead.Stalled) { $q = Get-AvbOwnedSurvivors -NotBefore ([datetime]::MinValue) -RootPid $PID -Census $census }
    if (-not $q.Ok) { $jobRead.Why = [string]$q.Error; return $jobRead }
    $found = @($q.Uncertain | Where-Object { $_ }); $here = @($q.Procs | Where-Object { $_ })
    foreach ($o in @($script:HilLiveOps | Where-Object { $_ -and $_.startTimeUtc })) {
        if (-not @($here | Where-Object { [int]$_.pid -eq [int]$o.pid }).Count) { continue }
        $d = Get-AvbOwnedSurvivors -NotBefore ([DateTime]::Parse([string]$o.startTimeUtc).ToUniversalTime().AddSeconds(-2)) -RootPid ([int]$o.pid) -Census $census
        if (-not $d.Ok) { $jobRead.Why = [string]$d.Error; return $jobRead }
        $found += @($d.Procs | Where-Object { $_ })
    }
    foreach ($f in $found) {
        $st = [DateTime]::Parse([string]$f.startTimeUtc).ToUniversalTime()
        if (@($script:HilLiveOps | Where-Object { $_ -and [int]$_.pid -eq [int]$f.pid -and (-not $_.startTimeUtc -or [Math]::Abs(([DateTime]::Parse([string]$_.startTimeUtc).ToUniversalTime() - $st).TotalSeconds) -le 2) }).Count) { continue }
        $script:HilLiveOps += ,([ordered]@{ pid = [int]$f.pid; name = [string]$f.name; startTimeUtc = [string]$f.startTimeUtc; notAfterUtc = ''; origin = 'a process an earlier test of this suite left running, or one started by it since' })
    }
    return $jobRead
}
function Get-AvbHilLiveConflict {
    param([switch]$JobRead)   # the caller has just read the job
    # A job that cannot be read is no evidence of a running process: reported, no conflict by itself (#458).
    $jobWhy = ''
    if (-not $JobRead) {
        $jr = Update-AvbHilLiveOps; $jobWhy = $jr.Why
        if ($jr.Stalled) {   # as for the runner's other observations (Get-AvbRunnerHilState): recorded, no further reset, the tests go on
            $script:AvbRunnerStalls += "the process census for left-over processes did not return: $($jr.Stalled)"
            if (-not $script:AvbRestorationSession['Unsettled']) { $script:AvbRestorationSession['Unsettled'] = "$($script:AvbRunnerStalls[-1]); no further reset in this session" } }
    }
    if ($jobWhy) { Write-Host "  [STATE] the runner's job could not be read for left-over processes: $jobWhy --- no conflict by itself (#458)" -ForegroundColor Yellow }
    $keep = @(); $alive = @()
    foreach ($o in @($script:HilLiveOps)) {
        $p = Get-Process -Id ([int]$o.pid) -ErrorAction SilentlyContinue
        $same = $false; $note = ''
        if ($p) {
            $st = $null; try { $st = $p.StartTime.ToUniversalTime() } catch { }
            if ($null -eq $st) { $same = $true; $note = ' (start time unreadable)' }
            elseif ($o.startTimeUtc) { $same = [Math]::Abs(($st - ([DateTime]::Parse([string]$o.startTimeUtc)).ToUniversalTime()).TotalSeconds) -le 2 }
            elseif ($o.notAfterUtc) { $same = $st -le ([DateTime]::Parse([string]$o.notAfterUtc)).ToUniversalTime().AddSeconds(2) }
            else { $same = $true }
        }
        if ($same) { $keep += ,$o; $alive += ("pid {0} ({1}) from {2} is still running{3}" -f $o.pid, $p.ProcessName, $o.origin, $note) }
        else { Write-Host ("  [STATE] earlier operation pid {0} from {1} is no longer running{2} --- no conflict" -f $o.pid, $o.origin, $(if ($p) { ' (PID now used by another process)' } else { '' })) -ForegroundColor DarkGray }
    }
    $script:HilLiveOps = $keep
    if ($alive.Count -gt 0) { return "live competing operation: $($alive -join '; ')" }
    return ''
}

# Pure overall decision.  A required test not executed (coverage gap) or a testcase INCOMPLETE (SKIP_NOT_IMPLEMENTED)
# without any failure is INCOMPLETE, never PASSED; failures stay FAILED.
function Get-AvbRunOverall {
    param([bool]$IsHardwareSuite, [int]$Passed, [int]$Failed, [int]$Incomplete, [int]$CoverageGaps)
    if ($Failed -gt 0) { return @{ Overall = 'FAILED'; Code = 1 } }
    if ($Incomplete -gt 0 -or $CoverageGaps -gt 0) { return @{ Overall = 'INCOMPLETE'; Code = 1 } }
    if ($Passed -eq 0) {
        if ($IsHardwareSuite) { return @{ Overall = 'NOT_VERIFIED'; Code = 1 } }   # skipped-only is not hardware verification
        return @{ Overall = 'NO_TESTS'; Code = 0 }
    }
    return @{ Overall = 'PASSED'; Code = 0 }
}

# Correlates every 'diff' item of a check with the cleanup incidents of the SESSION record (Add-AvbHilSessionIncident; Q
# 2026-10-28 option b) - never the machine safety record, never a gate.  Each observation keeps time, check, record,
# suite/configuration, the observed value and the evidence; a new incident also keeps its origin (test, cleanup outcome).
# Without a usable session record the correlation is kept in memory for this run only (said so).  Returns the references.
function Register-HilIncidents {
    param([object[]]$Items, [string]$Check, [string]$Record, [string]$Outcome = 'FAILED')
    $refs = @()
    $evidence = @(@($(if ($script:AvbItem -and $Check -eq 'per-test') { $script:AvbItem.LogPath }), $script:ResultsJsonPath) | Where-Object { $_ })
    foreach ($it in @($Items | Where-Object { $_.Kind -eq 'diff' })) {
        $obs = [ordered]@{ utc = (Get-Date).ToUniversalTime().ToString('o'); check = $Check; record = $Record; suite = $Suite; configuration = $Configuration
                           observed = $it.Observed; text = $it.Text; evidence = $evidence }
        if ($script:HilSession) {
            $origin = [ordered]@{ record = $Record; entry = $(if ($script:AvbItem -and $Check -eq 'per-test') { $script:AvbItem.Entry }); check = $Check
                                  suite = $Suite; configuration = $Configuration; cleanupOutcome = $Outcome; evidence = $evidence }
            $p = Add-AvbHilSessionIncident -Path $script:HilSessionPath -Item $it -Observation $obs -Origin $origin
            if ($p.Ok) { $refs += ,@{ IncidentId = $p.IncidentId; Role = $p.Role; Key = $it.Key }; continue }
            Write-Host "  [CLEANUP] incident for '$($it.Text)' not persisted in the session record: $($p.Why) --- kept for this run only" -ForegroundColor Yellow
        }
        $refs += ,(Resolve-AvbHilIncident -Open $script:HilIncidents -Item $it -Check $Check -Record $Record)
    }
    return ,$refs
}
function Format-HilIncidentRefs([object[]]$Refs) {
    if (@($Refs).Count -eq 0) { return '' }
    return (' --- ' + ((@($Refs) | ForEach-Object { "incident $($_.IncidentId) $($_.Role)" }) -join '; '))
}

# A loss-of-control event caused by the current item (LOCK_LOST, FAILED(TIMEOUT) with a tree that did not terminate),
# persisted in the machine-wide safety record (tools/lib/HilLock.ps1) as evidence with its context.  Since #458 the
# record is history reported by later runs, never a dispatch veto.
function Save-HilSafetyEvent {
    param([string]$Reason, [string]$Verdict, $Last = $null)
    if ($Verdict -and $script:IsHardwareSuite -and $script:HilSafetyPath) {
        $it = $script:AvbItem
        $ev = [ordered]@{ verdict = $Verdict; scope = 'GLOBAL'
            hardware = [ordered]@{ did = $(if ($it) { $it.Target }); identityVerified = $false; note = 'adapter identity by DID only (no MAC/PCI correlation yet)' }
            trigger  = [ordered]@{ testcase = $(if ($it) { $it.Entry }); executable = $(if ($it) { Split-Path -Leaf ([string]$it.Artifact) }); arguments = $(if ($it) { $it.Arguments })
                                   suite = $Suite; configuration = $Configuration; runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; job = $env:GITHUB_JOB; pid = $PID; reason = $Reason }
            initialState = $script:HilBaseline; lastKnownState = $Last
            evidence = @(@($(if ($it) { $it.LogPath }), $script:ResultsJsonPath) | Where-Object { $_ }) }
        $pr = Add-AvbHilSafetyEvent -Path $script:HilSafetyPath -SafetyEvent $ev
        if ($pr.Ok) { Write-Host "  [SAFETY-RECORD] $Verdict persisted (event $($pr.EventId)) as evidence; later runs report it, it blocks nothing (#458)" -ForegroundColor Red }
        else { Write-Host "  [SAFETY-RECORD] NOT persisted in the record: $($pr.Why)" -ForegroundColor Red }
    }
}

# Run-level halt: since #458 only for a CURRENT condition of this process that is not decided per item (not elevated).
# Ownership and live competing operations are checked per non-ReadOnly item; earlier results never halt.
function Set-HilHalt {
    param([string]$Reason, [string]$Verdict = '', $Last = $null)
    if ($Verdict) { Save-HilSafetyEvent -Reason $Reason -Verdict $Verdict -Last $Last }
    if ($script:stateHalt) { return }
    $script:stateHalt = $Reason
    Write-Host "  [HALT] state-integrity halt: $Reason --- every later Init/Mutating/Unsafe test is BLOCKED; ReadOnly tests continue" -ForegroundColor Red
}

function Get-HilBinName {
    param([string]$Entry)
    if ($Entry.StartsWith('ps1:')) { return [System.IO.Path]::GetFileNameWithoutExtension($Entry.Substring(4)) }
    return (($Entry -split '\s+', 2)[0] -replace '\.exe$', '')
}

# The suite lists are authoritative (Q 2026-10-22): a listed 'x.exe' is the test 'x'.  Registry/mutation-matrix key =
# binary name without '.exe' plus the arguments, so a spelling never makes a listed test unclassified (BLOCKED).
function ConvertTo-AvbHilEntryKey {
    param([string]$Entry)
    if ($Entry.StartsWith('ps1:')) { return $Entry }
    $p = $Entry -split '\s+', 2
    $b = $p[0] -replace '\.exe$', ''
    if ($p.Count -gt 1) { return "$b $($p[1])" }
    return $b
}

# Built artifact of a listed entry: the Build-Tests Output recorded under that Name in the test-build manifest
# (hw_timestamping_control -> hw_timestamping_control_test.exe); without a manifest record '<name>.exe'.
function Resolve-AvbHilArtifactName {
    param([string]$BinName, $Manifest)
    $n = $BinName -replace '\.exe$', ''
    if ($null -ne $Manifest -and $null -ne $Manifest.ByName -and $Manifest.ByName.ContainsKey($n)) {
        $a = [string]$Manifest.ByName[$n].artifact
        if ($a) { return $a }
    }
    return "$n.exe"
}

# Sandbox: only ps1 fakes outside the repository may execute; their class comes from AVB_TEST_SANDBOX_CLASSES.
function Test-HilSandboxFake {
    param([string]$Entry)
    if (-not $Entry.StartsWith('ps1:')) { return $false }
    $p = $Entry.Substring(4).Replace('/', '\')
    if (-not [System.IO.Path]::IsPathRooted($p)) { return $false }
    $root = [System.IO.Path]::GetFullPath($script:repoRoot).TrimEnd('\') + '\'
    return (-not [System.IO.Path]::GetFullPath($p).StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase))
}

# Declared mutated state of an entry (sandbox: AVB_TEST_SANDBOX_MUTATES 'bin=STATE,STATE;...'); @() = undeclared.
function Get-AvbHilMutatedState {
    param([string]$Entry)
    if ($script:IsSandbox) {
        $bin = Get-HilBinName $Entry
        foreach ($pair in (([string]$env:AVB_TEST_SANDBOX_MUTATES) -split ';')) {
            if ($pair -match '^\s*([^=]+?)\s*=\s*(\S+)\s*$' -and $Matches[1] -eq $bin) { return @($Matches[2] -split ',') }
        }
        return @()
    }
    $k = ConvertTo-AvbHilEntryKey $Entry
    if ($HilMutatedState.Contains($k)) { return @($HilMutatedState[$k]) }
    return @()
}

# Per-entry timeout: the larger of the suite timeout and $HilTestTimeoutSeconds[entry] or the $HilTestTimeoutPerAdapter
# budget for -AdapterCount enumerated adapters (negative = not observed) (never lowers it).  Sandbox:
# AVB_TEST_SANDBOX_TIMEOUTS ('bin=seconds;...').
function Get-AvbTestTimeoutSeconds {
    param([string]$Entry, [int]$SuiteSeconds, [int]$AdapterCount = -1)
    $own = 0
    if ($script:IsSandbox) {
        $bin = Get-HilBinName $Entry
        foreach ($pair in (([string]$env:AVB_TEST_SANDBOX_TIMEOUTS) -split ';')) {
            if ($pair -match '^\s*([^=]+?)\s*=\s*(\d+)\s*$' -and $Matches[1] -eq $bin) { $own = [int]$Matches[2] }
        }
    } elseif ($HilTestTimeoutPerAdapter.Contains($Entry)) {
        $p = $HilTestTimeoutPerAdapter[$Entry]
        $n = if ($p.Contains('MaxAdapters')) {
            if ($AdapterCount -lt 0) { [int]$p.MaxAdapters } else { [Math]::Min([Math]::Max(1, $AdapterCount), [int]$p.MaxAdapters) }
        } else { [Math]::Max(1, $AdapterCount) }   # no inventory limit: the observed count, at least 1 (unknown = -1 -> 1)
        $own = [int]$p.Seconds * $n
        # Work per OTHER adapter inside each adapter run (test_tas_query_clean --invalid, PR #479 review): n x (n - 1) x that
        if ($p.Contains('PerOtherAdapterSeconds')) { $own += [int]$p.PerOtherAdapterSeconds * $n * ($n - 1) }
    }
    # A fixed entry is the entry's own budget; next to a per-adapter entry it is that budget's lower bound (Q 2026-12-09,
    # test_atdecc_aen_protocol keeps 420 s): the larger of the two applies.  Like every entry it never lowers the suite timeout.
    if (-not $script:IsSandbox -and $HilTestTimeoutSeconds.Contains($Entry)) { $own = [Math]::Max($own, [int]$HilTestTimeoutSeconds[$Entry]) }
    return [Math]::Max($SuiteSeconds, $own)
}

# Budget record of one item (#486 AC-16: "Runtime adapter counts and explicit operator overrides remain distinguishable from
# the canonical defaults; the effective configuration and its origin SHALL be recorded"; Increment 7, Q 2026-12-15: the
# derived budget is calculated and reported, the watchdog keeps the authorized budget).  The authorized budget this
# executor applies (Get-AvbTestTimeoutSeconds) with its inputs; the adapter count and its origin; the derived budget of the
# one shared calculation (Get-AvbTestDerivedBudget, shared reader) from the canonical test parameters and the environment
# the test process inherits, with every parameter value and its origin.  An entry without a registered invocation, or a
# calculation that refuses, gets no derived budget and says why (derivedNote) - never a silent default.
function Get-AvbItemBudgetRecord {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$Entry, [Parameter(Mandatory)][string]$Suite, [int]$SuiteSeconds,
          [string]$SuiteSecondsOrigin, [int]$AdapterCount = -1, [int]$AuthorizedSeconds, [bool]$Enforced, [System.Collections.IDictionary]$Environment,
          [Parameter(Mandatory)][string]$RepoRoot)
    $inputs = @("$SuiteSecondsOrigin ${SuiteSeconds}s")
    if ($script:IsSandbox) { $inputs += 'AVB_TEST_SANDBOX_TIMEOUTS' }
    else {
        if ($HilTestTimeoutPerAdapter.Contains($Entry)) { $inputs += 'executionPolicy.perAdapterTimeout' }
        if ($HilTestTimeoutSeconds.Contains($Entry)) { $inputs += 'executionPolicy.fixedTimeoutSeconds' }
    }
    $rec = [ordered]@{ authorizedSeconds = $AuthorizedSeconds; authorizedInputs = $inputs; enforced = $Enforced
        adapterCount = $AdapterCount; adapterOrigin = $(if ($AdapterCount -lt 0) { 'not observed' } else { 'enumerated by the driver (latest observed state)' })
        derived = $null; derivedNote = $null }
    if ($null -eq (Get-AvbTestInvocation -Registry $Registry -RunnerKey $Entry)) { $rec.derivedNote = 'no registered invocation: no derived budget'; return $rec }
    try { $d = Get-AvbTestDerivedBudget -Registry $Registry -RunnerKey $Entry -Suite $Suite -AdapterCount $AdapterCount -Environment $Environment -RepoRoot $RepoRoot }
    catch { $rec.derivedNote = "derived budget not available: $($_.Exception.Message)"; return $rec }
    $rec.derived = [ordered]@{ suite = $d.Suite; sources = @($d.Sources); adapterCount = $d.AdapterCount; adapterOrigin = $d.AdapterOrigin
        perAdapterSeconds = $d.PerAdapterSeconds; perRunSeconds = $d.PerRunSeconds; needSeconds = $d.NeedSeconds
        reservePercent = $d.ReservePercent; reserveOrigin = $d.ReserveOrigin; derivedSeconds = $d.DerivedSeconds
        parameters = @(foreach ($x in @($d.Parameters)) { [ordered]@{ source = $x.Source; name = $x.Name; value = $x.Value; unit = $x.Unit; origin = $x.Origin; counted = $x.Counted } }) }
    if ($null -eq $d.DerivedSeconds) { $rec.derivedNote = 'no duration test parameter counts: no derived budget' }
    return $rec
}

# Transcript lines of a budget record (Get-AvbItemBudgetRecord): what the results document records, readable.
function Write-AvbItemBudgetRecord {
    param([string]$Display, $Record)
    $b = $Record
    Write-Note ("{0} budget: authorized {1}s ({2}){3}, adapters {4} ({5})" -f $Display, $b.authorizedSeconds, ($b.authorizedInputs -join ', '),
        $(if ($b.enforced) { '' } else { ', not enforced' }), $b.adapterCount, $b.adapterOrigin)
    if ($null -ne $b.derived) {
        $d = $b.derived
        foreach ($x in @($d.parameters)) { Write-Note ("{0} test parameter {1} = {2} {3} ({4}){5}" -f $Display, $x.name, $x.value, $x.unit, $x.origin, $(if ($x.counted) { ', counted' } else { '' })) }
        if ($null -ne $d.derivedSeconds) {
            Write-Note ("{0} derived budget {1}s: need {2}s ({3}s per adapter x {4} [{5}] + {6}s per run) + {7} % reserve ({8})" -f $Display, $d.derivedSeconds, $d.needSeconds,
                $d.perAdapterSeconds, $d.adapterCount, $d.adapterOrigin, $d.perRunSeconds, $d.reservePercent, $d.reserveOrigin)
            if ($d.derivedSeconds -gt $b.authorizedSeconds) { Write-Note ("{0} derived budget {1}s exceeds the authorized {2}s: reported only, the authorized budget stays (a finding of test_registry_json_completeness)" -f $Display, $d.derivedSeconds, $b.authorizedSeconds) }
        }
    }
    if ($b.derivedNote) { Write-Note "$Display $($b.derivedNote)" }
}


# Process start, incremental stdout/stderr capture (New-/Update-/Wait-AvbStreamCapture, #458), per-item timeout and
# bounded EOF waits: Invoke-AvbTestProcess in tools/lib/NativeExit.ps1 (#486, shared with the local executor).
# Stop-AvbProcessTree (timed-out test + every descendant, verified): tools/lib/NativeExit.ps1, shared with
# Run-Tests-Elevated.ps1.

# PHC window of one adapter (Get-AvbHilState -PhcReads N) in the input format of tools/lib/PhcRestoration.ps1.  Adapter
# identity = Get-AvbHilAdapterKey (NET_LUID, or the enumeration position without one): the same identity
# Compare-AvbHilState uses for clock registers.
function ConvertTo-AvbHilPhcWindow {
    param($Entry)
    return [ordered]@{
        provenance = [ordered]@{ source = $(if ($script:IsSandbox) { 'synthetic' } else { 'hardware' }); host = $env:COMPUTERNAME; did = $Entry.Did
                                 adapterIdentity = (Get-AvbHilAdapterKey $Entry); capturedUtc = (Get-Date).ToUniversalTime().ToString('o')
                                 driverSha256 = $env:HIL_DRIVER_SHA256 }
        qpcFrequency = [System.Diagnostics.Stopwatch]::Frequency; timinca = [uint32]$Entry.Timinca; tsauxc = [uint32]$Entry.Tsauxc
        tsControl = $null   # timestamp-control state is not observed by the runner
        samples = @($Entry.Samples)
    }
}

# Hardware-derived PHC tolerances (DID -> tolerance object for Get-AvbPhcRestorationVerdict) from the evidence document of
# the machine safety record's operator-approved baseline (phcTolerance[]).  None defined = empty: every PHC judgement is
# then INCONCLUSIVE_RESTORATION (the evaluator never invents a threshold).
function Get-AvbHilPhcTolerances {
    param($SafetyRecord)
    $map = @{}
    if ($null -eq $SafetyRecord -or -not $SafetyRecord.PSObject.Properties['baseline'] -or $null -eq $SafetyRecord.baseline) { return $map }
    $ev = [string]$SafetyRecord.baseline.evidence
    if (-not $ev -or -not (Test-Path -LiteralPath $ev -PathType Leaf)) { return $map }
    try { $doc = Get-Content -LiteralPath $ev -Raw | ConvertFrom-Json } catch { return $map }
    if (-not $doc.PSObject.Properties['phcTolerance']) { return $map }
    foreach ($t in @($doc.phcTolerance)) { if ($t -and $t.did) { $map[[string]$t.did] = $t } }
    return $map
}

# D1 (Q 2026-10-22): a non-ReadOnly test that stopped at a failed precondition is NOT a restoration case when the runner
# itself verifies that nothing changed (observable adapter/TIMINCA/TSAUXC equality is checked by the caller first).
# Requires: no timeout; no cleanup-failure output; every testcase line FAILED_SETUP claiming "no state modified"; and the
# PHC of every adapter RESTORATION_VERIFIED by tools/lib/PhcRestoration.ps1 between the pre-test and post-test windows
# against its hardware-derived tolerance (a SET_TIMESTAMP, an offset or rate change, a PTP re-initialization by
# OPEN_ADAPTER - issue #343, SYSTIM reset - breaks it; I210 TSAUXC bit 31 clearing by OPEN_ADAPTER is caught by the
# TSAUXC comparison).  Not observable and therefore not claimed: the driver-global g_AvbContext switch of OPEN_ADAPTER
# (the runner's own observation does it too) and the last_ndis_tx_record of TEST_SEND_PTP (volatile driver state,
# rewritten by every send).  @{ Ok; Claimed; Why }.
function Test-AvbHilNoMutation {
    param([string]$Output, [bool]$TimedOut, $PreState, $PostState, [hashtable]$Tolerances = @{})
    $tcs = Get-AvbTestcaseVerdicts -Lines @($Output -split "`r?`n")   # already an array (unary-comma return); @() would nest it
    $claimed = ($tcs.Count -gt 0 -and @($tcs | Where-Object { $_.Verdict -ne 'FAILED_SETUP' -or $_.Detail -notmatch 'no state modified' }).Count -eq 0)
    if (-not $claimed) { return @{ Ok = $false; Claimed = $false; Why = '' } }
    if ($TimedOut) { return @{ Ok = $false; Claimed = $true; Why = 'timed out' } }
    if ($Output -match '(?m)^\s*\[CLEANUP_FAILED\]|RESTORE FAILED') { return @{ Ok = $false; Claimed = $true; Why = 'cleanup failure reported' } }
    if ($null -eq $PreState -or -not $PreState.ClockOk -or $null -eq $PostState -or -not $PostState.ClockOk) {
        return @{ Ok = $false; Claimed = $true; Why = 'PHC clock state not observable before and after the test' }
    }
    $after = @{}; foreach ($c in @($PostState.Clock)) { $after["$($c.Did)#$($c.Index)"] = $c }
    $parts = @(); $ok = $true; $n = 0; $observed = $false
    foreach ($b in @($PreState.Clock | Where-Object { $_.Ok })) {
        $a = $after["$($b.Did)#$($b.Index)"]
        if ($null -eq $a -or -not $a.Ok) { $ok = $false; $parts += "$($b.Did): clock config not readable after the test"; continue }
        $v = Get-AvbPhcRestorationVerdict -Before (ConvertTo-AvbHilPhcWindow $b) -After (ConvertTo-AvbHilPhcWindow $a) -Tolerance $Tolerances[[string]$b.Did] -Testcase 'TC-INFRA-STATE-003'
        $n++
        if ($v.Verdict -ne 'RESTORATION_VERIFIED') { $ok = $false }
        if ($v.Verdict -eq 'CLEANUP_FAILED') { $observed = $true }   # a change measured, not merely unobservable
        $parts += ("{0}: {1} ({2})" -f $b.Did, $v.Verdict, (@($v.Reasons) -join '; '))
    }
    if ($n -eq 0) { $ok = $false; $parts += 'no adapter with a readable clock' }
    return @{ Ok = $ok; Claimed = $true; Why = ($parts -join ' | '); Observed = $observed }
}

function Get-AvbHilTestClass {
    param([string]$Entry)
    if ($script:IsSandbox) {
        $bin = Get-HilBinName $Entry
        foreach ($pair in (([string]$env:AVB_TEST_SANDBOX_CLASSES) -split ';')) {
            if ($pair -match '^\s*([^=]+?)\s*=\s*(\S+)\s*$' -and $Matches[1] -eq $bin) { return $Matches[2] }
        }
        return ''
    }
    $k = ConvertTo-AvbHilEntryKey $Entry
    if ($HilTestSafety.ContainsKey($k)) { return $HilTestSafety[$k] }
    return ''
}

# Pure decision: 'Run' | 'Block' (+ Reason).  Q 2026-11-03: no static pre-execution block for Init, Mutating or a
# Mutating:Target item without an exact target (it runs with its own adapter selection); only the runtime halt blocks them.
# #458 (Q 2026-11-17 / 2026-11-19): Unsafe is a description of state-changing effects, not an execution veto - it is decided
# exactly like Init/Mutating.  Attendance and authorization strings are deliberately no inputs: neither can change the
# treatment of an unowned or lost machine lock or of a live competing operation (both arrive as $Halt).
function Get-AvbHilGateDecision {
    param([string]$Entry, [string]$Class, [string]$Target, [string]$Halt)
    switch ($Class) {
        'ReadOnly' { return @{ Action = 'Run'; Reason = '' } }
        { $_ -in @('Init', 'Mutating', 'Mutating:Target', 'Unsafe') } {
            if ($Halt) { return @{ Action = 'Block'; Reason = "state-integrity halt ($Halt)" } }
            return @{ Action = 'Run'; Reason = '' }
        }
        'Unknown' { return @{ Action = 'Block'; Reason = 'classified Unknown (no reviewable source)' } }
        ''        { return @{ Action = 'Block'; Reason = 'unclassified: no entry in the runner safety registry ($HilTestSafety)' } }
        default   { return @{ Action = 'Block'; Reason = "invalid safety class '$Class'" } }
    }
}

function Add-HilBlocked {
    param([string]$Entry, [string]$Display, [string]$Stem, [string]$Reason)
    # Every blocked item names its intended adapter (a fanned-out Mutating:Target item is one per exact target DID).
    $tgt = if ($script:AvbItem -and $script:AvbItem.Target) { "; intended target $($script:AvbItem.Target)" } else { '' }
    Add-HilFailureRecord -Display $Display -Status 'BLOCKED(SAFETY)' -Stem $Stem `
        -Line ("[BLOCKED] TC-SAFETY-GATE-001: {0}: {1} --- not executed{2}" -f $Entry, $Reason, $tgt) `
        -Entry $Entry -Disposition 'BLOCKED_SAFETY' -Reason ("{0}{1}" -f $Reason, $tgt)
}

# A declared automatic-HIL coverage gap (registry coverage-gap membership): a REQUIRED test that is not executed because its
# fixture/restoration or infrastructure is missing.  Never a skip, never green: BLOCKED (JUnit failure) and the run is
# INCOMPLETE (Get-AvbRunOverall).  P0 full HIL coverage, 2026-10-21.
# Gap rows that still apply to this run: a listed entry (spelling normalized) is executed or gate-blocked with its own
# reason, never ALSO a NOT EXECUTED coverage gap (the suite lists are authoritative, Q 2026-10-22).
function Get-AvbHilEffectiveGaps {
    param($GapTable, [string[]]$TestList)
    $listed = @($TestList | ForEach-Object { ConvertTo-AvbHilEntryKey $_ })
    $eff = [ordered]@{}
    foreach ($g in @($GapTable.Keys)) { if ($listed -notcontains (ConvertTo-AvbHilEntryKey $g)) { $eff[$g] = $GapTable[$g] } }
    return $eff
}

function Add-HilCoverageGap {
    param([string]$Entry, [string]$Reason)
    $script:coverageGapTests++
    $line = "[BLOCKED] TC-HIL-COVERAGE-GAP-001: {0} NOT EXECUTED by automatic HIL (required coverage missing) --- {1}" -f $Entry, $Reason
    Write-Host "  $line" -ForegroundColor Red
    $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
    $p = Join-Path $script:logsDir ("{0}.exe_{1}.log" -f $Entry, $ts)
    $i = 2
    while (Test-Path -LiteralPath $p) { $p = Join-Path $script:logsDir ("{0}~{1}.exe_{2}.log" -f $Entry, $i, $ts); $i++ }
    $line | Set-Content -LiteralPath $p -Encoding utf8
    Add-AvbResult -Name $Entry -Status 'COVERAGE-GAP' -Exit 'N/A' -Reason $Reason -LogPath $p -Lines @($line)
    Add-AvbNotDispatched -Entry $Entry -Display $Entry -Stem $Entry -Disposition 'COVERAGE_GAP' -Reason $Reason
}

# An invocation registered for other execution contexts than this run's (executionPolicy.executionContexts; DES-C-TEST-011
# 4.1, operator decision D4 2026-12-22): never started.  Execution disposition only - no functional verdict, no coverage
# claim, no failure: one record NOT_APPLICABLE (not executed) and one report invocation NOT_DISPATCHED / NOT_APPLICABLE with
# the reason, so every view names it.  Membership, order and traceability stay as registered.
function Add-AvbNotApplicable {
    param([string]$Entry, [string]$Display, [string]$Stem, [string[]]$Contexts)
    $script:notApplicableTests++
    $reason = 'registered for execution context {0}; this run is {1}' -f (@($Contexts) -join ', '), $script:ExecutionContext
    $line = '[NOT_APPLICABLE] {0}: {1} --- not executed' -f $Entry, $reason
    Write-Host "  NOT APPLICABLE $Display ($Entry): $reason --- not started" -ForegroundColor DarkGray
    $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
    $p = Join-Path $script:logsDir ("{0}.exe_{1}.log" -f $Stem, $ts)
    $i = 2
    while (Test-Path -LiteralPath $p) { $p = Join-Path $script:logsDir ("{0}~{1}.exe_{2}.log" -f $Stem, $i, $ts); $i++ }
    $line | Set-Content -LiteralPath $p -Encoding utf8
    Add-AvbResult -Name $Display -Status 'NOT_APPLICABLE(CONTEXT)' -Exit 'N/A' -Reason $reason -LogPath $p -Lines @($line)
    Add-AvbNotDispatched -Entry $Entry -Display $Display -Stem $Stem -Disposition 'NOT_APPLICABLE' -Reason $reason
}

# A selected invocation that is not started (operator decision D2, 2026-12-22): its own journal in the logs directory with
# the executor's dispatch record NOT_DISPATCHED, the disposition (closed set $AvbDispatchDispositions, AvbTestReport.ps1)
# and the reason, and its report invocation.  Execution disposition only: a runner record, where the path writes one, is
# written by the caller as before, so verdicts, counts and the run result are unchanged.
# The session-start hardware observation (#444 AC6, design 6.3 'hardware') as a record of this invocation's own journal
# (operator decision 2026-12-25): the journal names the hardware the test ran on even when the run's finalization is
# cancelled or fails.  Nothing when the run made no observation (not a hardware suite).  It changes no result.
function Write-AvbSessionHardwareRecord {
    param($Report)
    if ($script:HwObsStart -and $Report) { Write-AvbObservation -Report $Report -Kind 'hardware' -Fields $script:HwObsStart }
}

function Add-AvbNotDispatched {
    param([string]$Entry, [string]$Display, [string]$Stem, [string]$Disposition, [string]$Reason)
    $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
    $p = Join-Path $script:logsDir ("{0}.journal_{1}.jsonl" -f $Stem, $ts)
    $i = 2
    while (Test-Path -LiteralPath $p) { $p = Join-Path $script:logsDir ("{0}~{1}.journal_{2}.jsonl" -f $Stem, $i, $ts); $i++ }
    $script:journalFile = $p
    $script:execReport = New-AvbTestReport -Program $Display -JournalPath $p -Origin 'executor'
    Write-AvbObservation -Report $script:execReport -Kind 'dispatch' -Fields ([ordered]@{ state = 'NOT_DISPATCHED'; entry = $Entry; disposition = $Disposition; reason = $Reason })
    Write-AvbSessionHardwareRecord -Report $script:execReport
    Add-AvbInvocationReport -Entry $Entry -Display $Display -ProcessId 0
    if ($script:AvbItem -and $script:AvbItem.Entry -eq $Entry) { $script:AvbItem.Reported = $true }
}

# Build provenance (#328 F23): test build manifest, source identity and the Run/Block decision before an artifact runs -
# tools/lib/ArtifactProvenance.ps1 (#486, shared by every entry point).

# Missing baseline evidence (#458, Q 2026-11-19): recorded and reported, never a halt - every testcase establishes its own
# prerequisites; the runner's restoration verdict of each executed item is NOT_VERIFIED (Invoke-HilPostTestCheck).
function Set-HilBaselineMissing([string]$Why) {
    $script:HilBaselineMissing = if ($script:HilBaselineMissing) { "$($script:HilBaselineMissing); $Why" } else { $Why }
    Write-Host "  [STATE] runner baseline incomplete: $Why --- missing baseline evidence is no dispatch veto (#458); the runner compares what it observed, what it could not observe is NOT_VERIFIED" -ForegroundColor Yellow
}

function Invoke-HilBaseline {
    Write-Step "HIL safety gate: adapter + PHC baseline (observation; an adapter unavailable here is never enabled or rebound by the runner; after a test only the reset rule Q12 may reset one)"
    try {
        $script:HilSupported = Get-AvbHilSupportedDids
    } catch {
        Add-HilFailureRecord -Display 'HIL-BASELINE' -Status 'INFRA_FAILURE' -Stem 'TC-INFRA-ADAPTER' `
            -Line "[INFRA_FAILURE] TC-INFRA-ADAPTER-000: supported-adapter set unavailable: $($_.Exception.Message)"
        Set-HilBaselineMissing "supported-adapter set unavailable: $($_.Exception.Message)"
        return
    }
    $b = Get-AvbRunnerHilState -What "observation at the suite start" -Tas   # -Tas: the start reference of the baseline predicates (WP3 step 3); the comparisons ignore it
    $script:HilBaseline = $b
    $script:AvbBaselineSuiteStart = $b
    $script:HwObsStart = ConvertTo-AvbHardwareObservation -State $b -Phase 'start'   # present hardware (#444 AC6, #592 F3)
    if (-not $b.Ok) {
        Add-HilFailureRecord -Display 'HIL-BASELINE' -Status 'INFRA_FAILURE' -Stem 'TC-INFRA-STATE' `
            -Line "[INFRA_FAILURE] TC-INFRA-STATE-000: adapter state not observable at baseline: $($b.Error)"
        Set-HilBaselineMissing "adapter state not observable at baseline: $($b.Error)"
    }
    if (-not $b.ClockOk) {
        Add-HilFailureRecord -Display 'HIL-BASELINE' -Status 'INFRA_FAILURE' -Stem 'TC-INFRA-STATE' `
            -Line "[INFRA_FAILURE] TC-INFRA-STATE-000: PHC clock state not observable at baseline: $($b.ClockError)"
        Set-HilBaselineMissing "PHC clock state not observable at baseline: $($b.ClockError)"
    }
    # Without readable adapter state there is nothing to evaluate per adapter (it would claim "no supported adapter").
    if (-not $b.Ok) { $script:HilTargets = @(); return }
    $healthy = @()
    $n = 0
    $supportedPresent = 0
    foreach ($a in $b.Adapters) {
        if (-not $a.Did -or -not $script:HilSupported.ContainsKey($a.Did)) {
            Write-Host ("  [INFO] unsupported Intel adapter DID {0} {1}: not in AvbGetIntelDeviceType --- not a test target" -f $a.Did, $a.InstanceId) -ForegroundColor DarkGray
            $n++
            continue
        }
        $supportedPresent++
        $why = @(); $blocked = $false
        if ($a.Problem -eq 22) { $why += 'disabled (problem 22)'; $blocked = $true }
        elseif ($a.Problem -ne 0) { $why += "PnP problem $($a.Problem)" }
        if ($a.PnpStatus -ne 'OK' -and $a.Problem -ne 22) { $why += "PnP status $($a.PnpStatus)" }
        if ($a.AdminStatus -eq 'Down') { $why += 'administratively down'; $blocked = $true }
        elseif ($a.AdminStatus -ne 'Up') { $why += "admin status $($a.AdminStatus)" }
        if ($a.FilterBound -ne 'True') { $why += "IntelAvbFilter binding $($a.FilterBound)" }
        if ($why.Count -gt 0) {
            $tag = if ($blocked) { 'BLOCKED' } else { 'INFRA_FAILURE' }
            Add-HilFailureRecord -Display ("adapter {0}" -f $a.Did) -Status $tag -Stem 'TC-INFRA-ADAPTER' `
                -Line ("[{0}] TC-INFRA-ADAPTER-001/adapter:{1}: DID {2} ({3}) {4}: {5} --- supported adapter unavailable; the runner never enables or rebinds an adapter it finds unavailable (option A), restore it manually to regain coverage" -f `
                       $tag, $n, $a.Did, $script:HilSupported[$a.Did], $a.InstanceId, ($why -join ', '))
        } else {
            $healthy += $a.Did
        }
        $n++
    }
    if ($supportedPresent -eq 0) {
        Add-HilFailureRecord -Display 'HIL-BASELINE' -Status 'INFRA_FAILURE' -Stem 'TC-INFRA-ADAPTER' `
            -Line "[INFRA_FAILURE] TC-INFRA-ADAPTER-005: no supported Intel adapter present (supported set: AvbGetIntelDeviceType)"
    }
    $dups = @($healthy | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    foreach ($d in $dups) {
        Add-HilFailureRecord -Display ("adapter {0}" -f $d) -Status 'BLOCKED' -Stem 'TC-INFRA-ADAPTER' `
            -Line ("[BLOCKED] TC-INFRA-ADAPTER-003: DID {0} is present more than once --- exact targeting by device id is impossible; it is not a Mutating:Target target" -f $d)
    }
    $targets = @()
    if ($b.ClockOk) {
        foreach ($d in @($healthy | Sort-Object -Unique)) {
            if ($dups -contains $d) { continue }
            $ce = @($b.Clock | Where-Object { $_.Did -eq $d })
            if ($ce.Count -eq 0) {
                Add-HilFailureRecord -Display ("adapter {0}" -f $d) -Status 'INFRA_FAILURE' -Stem 'TC-INFRA-ADAPTER' `
                    -Line ("[INFRA_FAILURE] TC-INFRA-ADAPTER-002: DID {0} is enabled in PnP but not enumerated by the driver (filter not attached)" -f $d)
                continue
            }
            if (-not $ce[0].Ok) {
                Add-HilFailureRecord -Display ("adapter {0}" -f $d) -Status 'BLOCKED' -Stem 'TC-INFRA-ADAPTER' `
                    -Line ("[BLOCKED] TC-INFRA-ADAPTER-004: DID {0} clock config not readable ({1}) --- a mutation on it could not be verified; it is not a Mutating:Target target" -f $d, $ce[0].Error)
                continue
            }
            $targets += $d
        }
    }
    $script:HilTargets = $targets
    $tlist = if ($targets.Count -gt 0) { $targets -join ', ' } else { '(none)' }
    Write-Note "HIL exact targets for Mutating:Target tests: $tlist"
}

# Timed-out item (D2, revised Q 2026-10-28): the only loss of controlled execution here is a process tree that did NOT
# terminate (an operation may still be outstanding): disposition HALT, persisted event, and its surviving PIDs are a live
# competing operation for later non-ReadOnly items while they run (#458; no run-level halt).  A terminated tree keeps
# FAILED(TIMEOUT) as the test's own verdict and blocks nothing (TERMINATED_STATE_VERIFIED: ReadOnly with the observable
# state unchanged; TERMINATED: otherwise - its restoration is reported as cleanup).  Get-AvbPriorEvidence reads the same
# value and the recorded survivors.
function Set-HilTimeoutDisposition {
    param([string]$Display, [string]$Class, [bool]$StateVerified, $Last)
    $term = if ($script:AvbItem) { $script:AvbItem.Termination } else { $null }
    $disp = if (-not ($term -and $term.Ok)) { 'HALT' } elseif ($Class -eq 'ReadOnly' -and $StateVerified) { 'TERMINATED_STATE_VERIFIED' } else { 'TERMINATED' }
    if ($script:AvbItem -and $script:AvbItem.TimeoutRecord) { $script:AvbItem.TimeoutRecord['timeoutDisposition'] = $disp }
    if ($disp -eq 'HALT') {
        # #458: no run-level halt.  The processes still running are recorded (PID + start time) and are a live competing
        # operation for every later non-ReadOnly item while they run (Get-AvbHilLiveConflict re-checks before each item).
        $survivors = @(foreach ($sp in @(if ($term -and $term.Contains('Alive')) { $term.Alive })) {
            $p = Get-Process -Id ([int]$sp) -ErrorAction SilentlyContinue
            if ($p) { [ordered]@{ pid = [int]$sp; name = $p.ProcessName; startTimeUtc = $(try { $p.StartTime.ToUniversalTime().ToString('o') } catch { '' }) } }
        })
        if ($script:AvbItem -and $script:AvbItem.TimeoutRecord) { $script:AvbItem.TimeoutRecord['survivors'] = @($survivors) }
        foreach ($s in $survivors) { $script:HilLiveOps += ,([ordered]@{ pid = $s.pid; name = $s.name; startTimeUtc = $s.startTimeUtc; notAfterUtc = ''; origin = "$Display ($Class) timed out" }) }
        $why = "$Display ($Class) timed out and its process tree did not terminate: $(if ($term) { $term.Detail } else { 'termination not observed' })"
        Save-HilSafetyEvent -Reason $why -Verdict 'FAILED(TIMEOUT)' -Last $Last
        Write-Host ("  [STATE] {0} --- surviving pid(s) [{1}] are a live competing operation while they run: every later non-ReadOnly item re-checks; ReadOnly tests continue" -f $why, (($survivors | ForEach-Object { $_.pid }) -join ', ')) -ForegroundColor Red
    } else {
        Write-Host ("  [STATE] after {0} ({1}): FAILED(TIMEOUT) kept; process tree terminated ({2}) --- later tests not halted" -f $Display, $Class, $term.Detail) -ForegroundColor Yellow
    }
}
# After every executed test (also after a timeout kill).
$script:HilCarriedDiffs = $null   # @{ After; Diffs }: differences seen before an observation that did not return, still against the same reference
function Invoke-HilPostTestCheck {
    param([string]$Display, [string]$Class, [bool]$TimedOut, [string]$Output)
    if ($null -eq $script:HilBaseline -or -not $script:HilBaseline.Ok) {
        # #458: adapter state not observable at baseline (missing baseline evidence) never blocked this item, and it must
        # not hide what follows it: a timed-out tree still gets its termination disposition (survivors are a live
        # operation), and the runner reports its restoration as NOT_VERIFIED - FAILED when the test itself reported its
        # cleanup as failed, also before a timeout (PR #485 r4628406514).  Never SUCCESS.  A baseline whose adapter state
        # is observable but whose PHC clock state is not is compared below for what it holds (PR #485 r4628406457).
        if ($TimedOut) { Set-HilTimeoutDisposition -Display $Display -Class $Class -StateVerified $false -Last $null }
        $selfLines = @([regex]::Matches([string]$Output, '(?m)^\s*(\[CLEANUP:(FAILED|NOT_VERIFIED)\]|\[CLEANUP_FAILED\]).*$|^.*RESTORE FAILED.*$') | ForEach-Object { $_.Value.Trim() })
        $selfFail = ([string]$Output -match '(?m)^\s*\[CLEANUP:FAILED\]|^\s*\[CLEANUP_FAILED\]|RESTORE FAILED')
        Add-AvbCleanupResult -Display $Display -Class $Class -Required $(if ($Class -eq 'ReadOnly') { 'NO' } else { 'UNKNOWN' }) `
            -Outcome $(if ($selfFail) { 'FAILED' } else { 'NOT_VERIFIED' }) -Observations $selfLines `
            -Reason ("no runner baseline ({0}) --- the runner cannot compare this item's end state{1}" -f $script:HilBaselineMissing,
                     $(if ($selfFail) { '; the test reported its own cleanup as failed' } elseif ($TimedOut) { '; timed out' } else { '' }))
        return
    }
    $cur = Get-AvbRunnerHilState -What "post-test check after $Display"
    $cmp = Compare-AvbHilState $script:HilBaseline $cur
    $first = @($cmp.Diffs)
    $seen = @(if (-not $cur.Stalled) { $first })   # every difference an observation that returned showed
    $waited = 0
    while (@($cmp.Diffs).Count -gt 0 -and $waited -lt $script:HilSettleSeconds -and -not $cur.Stalled) {
        Start-Sleep -Seconds 1
        $waited++
        $cur = Get-AvbRunnerHilState -What "post-test check after $Display"
        $cmp = Compare-AvbHilState $script:HilBaseline $cur
        if (-not $cur.Stalled) { $seen += @($cmp.Diffs) }
    }
    $seen = @($seen | Select-Object -Unique)
    if ($cur.Stalled) {
        # The runner's own query did not return (r5121722874): what the earlier observations of this check showed is
        # kept (r5122977519) - in the cleanup record, in the next posttest or suite-end record, and for the next item's check - but
        # whether it settled is unknown.
        # NOT_VERIFIED, not FAILED - unless the test itself reported its cleanup as failed; the reference stays for the next check.
        if ($TimedOut) { Set-HilTimeoutDisposition -Display $Display -Class $Class -StateVerified $false -Last $null }
        $selfLines = @([regex]::Matches([string]$Output, '(?m)^\s*(\[CLEANUP:(FAILED|NOT_VERIFIED)\]|\[CLEANUP_FAILED\]).*$|^.*RESTORE FAILED.*$') | ForEach-Object { $_.Value.Trim() })
        $selfFail = ([string]$Output -match '(?m)^\s*\[CLEANUP:FAILED\]|^\s*\[CLEANUP_FAILED\]|RESTORE FAILED')
        if ($seen.Count) {
            if (@($script:AvbRunnerStalls).Count) { $script:AvbRunnerStalls[-1] += "; differences from the reference before that: $($seen -join '; ')" }
            $script:HilCarriedDiffs = @{ After = $(if ($script:HilCarriedDiffs) { "$($script:HilCarriedDiffs.After), $Display" } else { $Display }); Diffs = @(@($(if ($script:HilCarriedDiffs) { $script:HilCarriedDiffs.Diffs })) + $seen | Where-Object { $_ } | Select-Object -Unique) }
        }
        Add-AvbCleanupResult -Display $Display -Class $Class -Required $(if ($Class -eq 'ReadOnly') { 'NO' } else { 'UNKNOWN' }) -Outcome $(if ($selfFail) { 'FAILED' } else { 'NOT_VERIFIED' }) -Observations (@($seen) + @($selfLines)) `
            -Reason "the runner's post-test check did not return ($($cur.Stalled)) --- $(if ($seen.Count) { "before that it showed: $($seen -join '; '); whether this settled is not verified" } else { "this item's end state was not compared" })$(if ($selfFail) { '; the test reported its own cleanup as failed' })"
        return
    }
    $carried = $script:HilCarriedDiffs; $script:HilCarriedDiffs = $null   # this comparison is complete
    if ($carried -and @($cmp.Diffs).Count -gt 0 -and -not @($cmp.Diffs | Where-Object { $carried.Diffs -cnotcontains $_ }).Count) {
        # Nothing but what was already there before this item: no cleanup failure of this item, and not verified for it either -
        # unless the test itself reported its cleanup as failed.
        $selfLines = @([regex]::Matches([string]$Output, '(?m)^\s*(\[CLEANUP:(FAILED|NOT_VERIFIED)\]|\[CLEANUP_FAILED\]).*$|^.*RESTORE FAILED.*$') | ForEach-Object { $_.Value.Trim() })
        $selfFail = ([string]$Output -match '(?m)^\s*\[CLEANUP:FAILED\]|^\s*\[CLEANUP_FAILED\]|RESTORE FAILED')
        Add-AvbCleanupResult -Display $Display -Class $Class -Required $(if ($Class -eq 'ReadOnly') { 'NO' } else { 'UNKNOWN' }) -Outcome $(if ($selfFail) { 'FAILED' } else { 'NOT_VERIFIED' }) -Observations (@($cmp.Diffs) + @($selfLines)) `
            -Reason "every difference was already observed after $($carried.After), whose check did not return: $(@($cmp.Diffs) -join '; '); it is not attributed to this item, and the state this item left is not separable from it$(if ($selfFail) { '; the test reported its own cleanup as failed' })"
        $script:HilBaseline = $cur
        if ($TimedOut) { Set-HilTimeoutDisposition -Display $Display -Class $Class -StateVerified $false -Last $cur }
        return
    }
    foreach ($w in @($cmp.Warn)) { Write-Host "  [WARN:STATE] after ${Display}: $w (observed, not enforced)" -ForegroundColor Yellow }
    if (@($cmp.Diffs).Count -gt 0) {
        # An observed difference is a cleanup FAILED of the test that left it: reported separately with its evidence and
        # correlated in the session record - never a functional failure row, a halt or a machine-safety event (Q 2026-10-28).
        $refs = Register-HilIncidents -Items $cmp.Items -Check 'per-test' -Record $Display
        Add-AvbCleanupResult -Display $Display -Class $Class -Required $(if ($Class -eq 'ReadOnly') { 'NO' } else { 'YES' }) -Outcome 'FAILED' -Testcase 'TC-INFRA-STATE-001' `
            -Reason ("state differs from the baseline: {0}; the runner made no corrective change{1}" -f (@($cmp.Diffs) -join '; '), $(if ($carried) { $old = @($cmp.Diffs | Where-Object { $carried.Diffs -ccontains $_ }); if ($old.Count) { "; already observed after $($carried.After), not attributed to this item: $($old -join '; ')" } })) -Observations @($cmp.Diffs) -Incidents $refs
        $script:HilBaseline = $cur   # later differences are attributed to later tests
        if ($TimedOut) { Set-HilTimeoutDisposition -Display $Display -Class $Class -StateVerified $false -Last $cur }
        return
    }
    if ($first.Count -gt 0) {
        Write-Host ("  [WARN:STATE] after {0}: transient difference settled back to the baseline within {1}s: {2}" -f $Display, $waited, ($first -join '; ')) -ForegroundColor Yellow
    }
    if ($TimedOut) { Set-HilTimeoutDisposition -Display $Display -Class $Class -StateVerified $true -Last $cur }
    if ($Class -eq 'ReadOnly') {
        if ($TimedOut -and -not ($script:AvbItem -and $script:AvbItem.Termination -and $script:AvbItem.Termination.Ok)) {
            Add-AvbCleanupResult -Display $Display -Class $Class -Required 'NO' -Outcome 'NOT_VERIFIED' -Reason 'process tree did not terminate after the timeout; later state changes cannot be excluded'
        } else {
            Add-AvbCleanupResult -Display $Display -Class $Class -Required 'NO' -Outcome 'NOT_REQUIRED' -Reason 'ReadOnly; observable state equals the baseline'
        }
    }
    if ($Class -ne 'ReadOnly') {        # Restoration is verified only when everything the entry declares it modifies was re-read above and equals the
        # baseline.  Otherwise it is cleanup NOT_VERIFIED (missing evidence, distinct from an observed difference = FAILED):
        # reported separately, never a functional failure, never a halt (Q 2026-10-28, binding; supersedes the 2026-10-21
        # global halt, option 1).
        # The test's own cleanup report: a cleanup line ([CLEANUP:FAILED] / [CLEANUP:NOT_VERIFIED]; test_ptp_phc_lifecycle,
        # test_ptp_phc_stability, test_ioctl_tas) or the older CLEANUP_FAILED / RESTORE FAILED text.  Kept as observations.
        # A cleanup line printed before a timeout is the test's own report too (PR #485 r4628406514): kept as observation.
        $selfLines = @([regex]::Matches([string]$Output, '(?m)^\s*(\[CLEANUP:(FAILED|NOT_VERIFIED)\]|\[CLEANUP_FAILED\]).*$|^.*RESTORE FAILED.*$') | ForEach-Object { $_.Value.Trim() })
        $selfFail = ([string]$Output -match '(?m)^\s*\[CLEANUP:FAILED\]|^\s*\[CLEANUP_FAILED\]|RESTORE FAILED')
        $selfNotVerified = -not $selfFail -and ([string]$Output -match '(?m)^\s*\[CLEANUP:NOT_VERIFIED\]')
        $declared = @(if ($script:AvbItem) { Get-AvbHilMutatedState $script:AvbItem.Entry })
        $verifiableNow = @(Get-AvbHilVerifiableState -Base $script:HilBaseline -Cur $cur -Target $(if ($script:AvbItem -and $script:AvbItem.Target) { [string]$script:AvbItem.Target } else { '' }))
        $unobserved = @($declared | Where-Object { $verifiableNow -notcontains $_ })
        $required = if ($declared.Count -gt 0) { 'YES' } else { 'UNKNOWN' }
        $scope = if ($declared.Count -gt 0) { "declared modified state: $($declared -join ', ')$(if ($unobserved.Count) { "; not observable by the runner: $($unobserved -join ', ')" })" } else { 'modified state not declared (unknown)' }
        if ($declared.Count -gt 0 -and $unobserved.Count -eq 0 -and -not $TimedOut) {
            Write-Host ("  [STATE] after {0}: restoration verified by independent re-read ({1})" -f $Display, ($declared -join ', ')) -ForegroundColor Green
            if ($selfFail) { Add-AvbCleanupResult -Display $Display -Class $Class -Required $required -Outcome 'FAILED' -Observations $selfLines -Reason "the test reported its own cleanup as failed ($scope)" }
            elseif ($selfNotVerified) { Add-AvbCleanupResult -Display $Display -Class $Class -Required $required -Outcome 'NOT_VERIFIED' -Observations $selfLines -Reason "the runner's re-read is equal, but the test reported its own restoration as not verified ($scope)" }
            else { Add-AvbCleanupResult -Display $Display -Class $Class -Required $required -Outcome 'SUCCESS' -Reason "restoration verified by independent re-read ($scope)" }
            return
        }
        # D1: not a restoration case when the test stopped at a failed precondition and the runner verifies no change.
        $nm = Test-AvbHilNoMutation -Output $Output -TimedOut $TimedOut -PreState $script:HilPreTest -PostState (Get-AvbRunnerHilState -What "PHC check after $Display" -PhcReads $HilPhcReads) -Tolerances $script:HilPhcTolerance
        if ($nm.Ok) {
            Write-Host ("  [STATE] after {0} ({1}): no state change --- FAILED_SETUP before any mutation (test claim) independently verified: adapter/TIMINCA/TSAUXC equal to the baseline, PHC restoration evaluator per adapter: {2}" -f $Display, $Class, $nm.Why) -ForegroundColor Yellow
            Add-AvbCleanupResult -Display $Display -Class $Class -Required 'NO' -Outcome 'NOT_REQUIRED' -Reason "FAILED_SETUP before any mutation, no change independently verified: $($nm.Why)"
            return
        }
        $why = "restoration not independently verified ($scope) --- the runner observes adapter presence/PnP/admin/link/binding, TIMINCA/TSAUXC and the QUERY_HW_SNAPSHOT registers read VALID (verifiable groups now: $($verifiableNow -join ', ')); PHC time continuity, rate and offset and TAS/FP/PTM/Qav/CBS/PFC/EEE/VLAN/MDIO/target-time state are not observed" +
               $(if ($nm.Claimed) { " --- the test's FAILED_SETUP no-mutation claim is NOT verified: $($nm.Why)" } else { '' }) +
               $(if ($selfFail) { ' --- the test reported its own cleanup as failed' } elseif ($selfNotVerified) { ' --- the test reported its own restoration as not verified' } else { '' })
        $outcome = if ($selfFail -or $nm.Observed) { 'FAILED' } else { 'NOT_VERIFIED' }
        Add-AvbCleanupResult -Display $Display -Class $Class -Required $required -Outcome $outcome -Observations $selfLines -Reason $why
    }
}

# One session comparison (start or end of a suite) against the ORIGINAL session baseline: every check stays a visible,
# recorded result.  Differences are cleanup FAILED observations (TC-INFRA-SESSION-001 start / -002 end) correlated with
# the session record's incidents; components the check could not read are cleanup NOT_VERIFIED (TC-INFRA-SESSION-003)
# and never hide or close an incident.  A fully observable comparison closes the incidents it no longer shows (RESOLVED /
# SUPERSEDED, kept as history).  Never a functional failure row, a halt or a machine-safety event (Q 2026-10-28).
function Invoke-HilSessionCheck {
    param($Cmp, [string]$Phase, $Last)
    $diffItems = @($Cmp.Items | Where-Object { $_.Kind -eq 'diff' }); $unobs = @($Cmp.Items | Where-Object { $_.Kind -eq 'unobservable' })
    $null = Add-AvbHilSessionCheck -Path $script:HilSessionPath -Check ([ordered]@{ utc = (Get-Date).ToUniversalTime().ToString('o'); suite = $Suite; configuration = $Configuration; phase = $Phase
                                                                                   diffs = @($diffItems | ForEach-Object { $_.Text }); unobservable = @($unobs | ForEach-Object { $_.Text }) })
    $tc = if ($Phase -eq 'start') { 'TC-INFRA-SESSION-001' } else { 'TC-INFRA-SESSION-002' }
    $disp = "HIL-SESSION[$Suite/$Configuration $Phase]"
    $where = "at $Phase of $Suite/$Configuration"
    if ($diffItems.Count -gt 0) {
        $refs = Register-HilIncidents -Items $diffItems -Check "session-$Phase" -Record $disp
        Add-AvbCleanupResult -Display $disp -Class 'session' -Required 'YES' -Outcome 'FAILED' -Testcase $tc -Subject $where -NoItem -Incidents $refs -Observations @($diffItems | ForEach-Object { $_.Text }) `
            -Reason ("state differs from the original session baseline ({0}, captured {1}): {2}" -f $script:HilSession.sessionId, $script:HilSession.createdUtc, (@($diffItems | ForEach-Object { $_.Text }) -join '; '))
    }
    if ($unobs.Count -gt 0) {
        Add-AvbCleanupResult -Display "$disp[UNVERIFIED]" -Class 'session' -Required 'UNKNOWN' -Outcome 'NOT_VERIFIED' -Testcase 'TC-INFRA-SESSION-003' -Subject $where -NoItem `
            -Observations @($unobs | ForEach-Object { $_.Text }) -Reason ("session check could not read: {0} --- open incidents stay open" -f (@($unobs | ForEach-Object { $_.Text }) -join '; '))
        return
    }
    $cl = Close-AvbHilSessionIncidents -Path $script:HilSessionPath -Items @($Cmp.Items) -Observation ([ordered]@{ utc = (Get-Date).ToUniversalTime().ToString('o'); check = "session-$Phase"; suite = $Suite; configuration = $Configuration })
    foreach ($c in @($cl.Closed)) {
        Write-Host ("  [CLEANUP:{0}] {1}: {2}: incident {3} {4} against the original session baseline ({5}); kept as history" -f $c.Status, $tc, $where, $c.IncidentId, $c.Status.ToLowerInvariant(), $c.Key) -ForegroundColor Green
    }
}
# Before every non-ReadOnly item: the lock must still be owned by this execution.
function Test-AvbHilLockStillOwned {
    if ($script:HilLockAcquired) { return (Test-AvbHilLockHeld -Owner $script:HilLockAcquired -Path $script:HilLockPath) }
    $c = Resolve-AvbHilLockContext -Path $script:HilLockPath -GitHub $script:HilGitHubContext
    return @{ Ok = $c.Owned; Why = $c.Why }
}

# Current exclusive ownership before a non-ReadOnly item (#458): '' = owned now; otherwise the BLOCKED reason for THIS item.
# A loss of ownership held earlier in this run is recorded once (LOCK_LOST event).  Attended runs try to re-acquire a
# free or stale lock without waiting (a live foreign owner keeps it); GitHub Actions never acquires (the job's deploy step
# owns it).  The next item checks again: nothing is decided from an earlier item's result.
function Get-AvbHilOwnershipConflict([string]$Before) {
    $still = Test-AvbHilLockStillOwned
    if ($still.Ok) { $script:HilOwnershipHeld = $true; return '' }
    if ($script:HilOwnershipHeld) {
        $lost = "machine lock lost during execution before ${Before}: $($still.Why)"
        Write-Host "  [STATE] $lost" -ForegroundColor Red
        Save-HilSafetyEvent -Reason $lost -Verdict 'LOCK_LOST'
        $script:HilOwnershipHeld = $false; $script:HilLockAcquired = $null
    }
    if (-not $script:UnderGitHubActions) {
        $acq = Enter-AvbHilLock -Kind 'local' -Label "$($script:ProducerLabel) $Suite $Configuration" -Path $script:HilLockPath -WaitSeconds 0
        if ($acq.Ok) {
            $script:HilLockAcquired = $acq.Owner; $script:HilOwnershipHeld = $true
            Write-Note "machine lock re-acquired by this run before ${Before} ($($script:HilLockPath)); released at completion"
            return ''
        }
        return "machine lock not owned by this execution: $($still.Why); not acquired now: $($acq.Why)"
    }
    return "machine lock not owned by this execution: $($still.Why) (an unattended run never acquires it)"
}

# ===========================
# One run (the former top level of tools/test/Run-Tests-CI.ps1)
# ===========================
function Start-AvbTestRun {
    param([Parameter(Mandatory)][hashtable]$Options)
    # The run's inputs, as the runner's parameters were: script scope, defaults of the former runner parameters.
    $defaults = [ordered]@{ Configuration = 'Debug'; Suite = 'Unit'; Tests = @(); FailFast = $false; TestTimeoutSeconds = 0; LogsDir = ''; ResultsJson = ''
                            PriorResultsDir = ''; HilLockWaitSeconds = 60; LocalDiagnostic = $false; EnforceProvenance = $false; Producer = ''
                            Title = 'Test Runner'; SummaryTitle = 'Test Summary'; WaitForProcessEnd = $false; NamedInvocations = @(); ExecutionContext = '' }
    foreach ($k in @($Options.Keys)) { if (-not $defaults.Contains($k)) { throw "Start-AvbTestRun: unknown option '$k'" } }
    foreach ($k in @($defaults.Keys)) { Set-Variable -Scope Script -Name $k -Value $(if ($Options.ContainsKey($k)) { $Options[$k] } else { $defaults[$k] }) }
    $script:Tests = [string[]]@($script:Tests | Where-Object { $null -ne $_ })
    $script:WaitForProcessEnd = [bool]$script:WaitForProcessEnd
    $script:NamedInvocations = [string[]]@($script:NamedInvocations | Where-Object { $null -ne $_ -and [string]$_ })
    $script:LocalDiagnostic = [switch][bool]$script:LocalDiagnostic; $script:EnforceProvenance = [switch][bool]$script:EnforceProvenance; $script:FailFast = [switch][bool]$script:FailFast
    # The entry point names itself (results document producer, lock label, banner); this library names none.
    if (-not $script:Producer) { throw 'Start-AvbTestRun: option Producer (the repository path of the calling entry point) is required' }
    # The execution context the entry point runs in (DES-C-TEST-011 4.1, operator decision D4 2026-12-22): Run-Tests.ps1 'local',
    # Run-Tests-CI.ps1 'ci'.  Named by the entry point, never inferred; an invocation registered for other contexts
    # (executionPolicy.executionContexts) is reported not applicable and never started.
    if (@('ci', 'local') -cnotcontains [string]$script:ExecutionContext) { throw "Start-AvbTestRun: option ExecutionContext ('ci' or 'local', named by the calling entry point) is required, got '$($script:ExecutionContext)'" }
    $script:ProducerLabel = [System.IO.Path]::GetFileNameWithoutExtension($script:Producer)
    $script:ProducerTitle = $script:Title
    $script:ProducerSummary = $script:SummaryTitle
    $script:AvbRunExitCode = $null; $script:AvbRunOverall = $null; $script:AvbFailFastStop = $false; $script:WorkItems = @(); $script:ResultsJsonPath = $null

    # Trusted CI evidence always enforces build provenance: a diagnostic request there fails closed before anything runs.
    if ($LocalDiagnostic -and ($env:GITHUB_ACTIONS -eq 'true' -or $env:AVB_HIL_EXPECTED_REVISION)) {
        Write-Host "[FAIL] -LocalDiagnostic is refused under CI (GITHUB_ACTIONS='$env:GITHUB_ACTIONS', AVB_HIL_EXPECTED_REVISION='$env:AVB_HIL_EXPECTED_REVISION'): CI-HIL evidence always enforces build provenance --- no test executed" -ForegroundColor Red
        $script:AvbRunExitCode = 1; return
    }
    if ($LocalDiagnostic -and $EnforceProvenance) {
        Write-Host "[FAIL] -LocalDiagnostic and -EnforceProvenance contradict each other --- no test executed" -ForegroundColor Red
        $script:AvbRunExitCode = 1; return
    }
    # Provenance contract (Q 2026-11-03): enforced under CI and with -EnforceProvenance; any other run is manually initiated
    # and local - provenance reported per item, not enforced (LOCAL_DIAGNOSTIC).  Everything below reads $LocalDiagnostic.
    if (-not ($env:GITHUB_ACTIONS -eq 'true' -or $env:AVB_HIL_EXPECTED_REVISION -or $EnforceProvenance)) { $script:LocalDiagnostic = [switch]$true }

    # ===========================
    # Suite selection: tests/Registry.json through the shared reader (#486, ADR #552)
    # ===========================
    # The suites, their entries in run order with their registered spelling and argument vector, the declared coverage gaps
    # and the attended-only entries are registry data (suiteMemberships: scheduled / coverage-gap / attended-only, each with
    # its order and, for the last two, its reason).  This runner keeps no suite list of its own.  Its lists up to 4edc941 are
    # historical evidence in tools/archive/deprecated/registry-migration-486/Run-Tests-CI.ps1.pre-migration; the preservation
    # reference of their effective selection is tests/unit/ci/fixtures/runner-suites-pre-migration.json.
    # The per-test execution policy is registry data as well (executionPolicy: safetyClass, fixedTimeoutSeconds,
    # perAdapterTimeout), read through Get-AvbTestPolicyTable; artifact classifications and the informational hardware list
    # are registry data too (artifact.classification, informationalMemberships) and are not used by this runner.  Its own
    # per-test tables up to e21acaf, with the derivation of every timeout in their comments, are historical evidence in
    # tools/archive/deprecated/registry-migration-486/Run-Tests-CI.ps1.pre-policy-reader; the preservation reference of their
    # entries is tests/unit/ci/fixtures/runner-policy-pre-migration.json (test data only).  The suite defaults stay below.
    # (the shared reader is loaded with the other libraries at the top of this file)
    $script:RegistryRead = Read-AvbTestRegistry
    $script:registryProblems = @(foreach ($k in @($RegistryRead.Problems.Keys)) { foreach ($m in @($RegistryRead.Problems[$k])) { "${k}: $m" } })
    if ($registryProblems.Count -gt 0) {
        Write-Host "[FAIL] the test registry $($RegistryRead.Path) is invalid ($($registryProblems.Count) finding(s)) --- no test executed" -ForegroundColor Red
        foreach ($m in $registryProblems) { Write-Host "       $m" -ForegroundColor Red }
        $script:AvbRunExitCode = 1; return
    }
    $script:SuiteSelection = Get-AvbTestSuiteSelection -Registry $RegistryRead.Registry -Suite $Suite
    if (-not $SuiteSelection.Known) {
        Write-Host "[FAIL] -Suite '$Suite' is not declared in the test registry $($RegistryRead.Path) (declared: $((@($RegistryRead.Registry.suites) | ForEach-Object { $_.id }) -join ', ')) --- no test executed" -ForegroundColor Red
        $script:AvbRunExitCode = 1; return
    }
    # Named invocations (#486, Q 2026-12-10): registered invocations the LOCAL entry point resolved by their exact name
    # (Run-Tests.ps1 -TestExecutable) that are no member of this suite.  Only a local run may pass them (never CI evidence);
    # each must be a validated invocation of the registry and selected in -Tests, else nothing runs.  They join the
    # registered set of this run; one without a safety class counts as registered on the hardware-independent path.  Every
    # other gate - hardware need, provenance, safety class, state and cleanup checks - is unchanged.
    if ($NamedInvocations.Count -gt 0) {
        $namedBad = @()
        if (-not $LocalDiagnostic -or $env:GITHUB_ACTIONS -eq 'true' -or $env:AVB_HIL_EXPECTED_REVISION) { $namedBad += 'named invocations are a local selection only (refused under CI and with -EnforceProvenance)' }
        foreach ($n in $NamedInvocations) {
            if ($null -eq (Get-AvbTestInvocation -Registry $RegistryRead.Registry -RunnerKey $n)) { $namedBad += "'$n' is no registered invocation of $($RegistryRead.Path)" }
            elseif (@($Tests) -cnotcontains $n) { $namedBad += "'$n' is named but not selected in -Tests" }
        }
        if ($namedBad.Count -gt 0) {
            Write-Host "[FAIL] named invocations refused: $($namedBad -join '; ') --- no test executed" -ForegroundColor Red
            $script:AvbRunExitCode = 1; return
        }
    }
    # Hardware need from validated registry metadata, not from suite names (PR #551 review r4854548116, r4854548502): an
    # invocation with a safety class (executionPolicy.safetyClass) needs hardware wherever it is selected.  Documented offline
    # exception: an invocation scheduled in the established hardware-independent suites Unit or Integration (test_ioctl_abi:
    # static sizeof/code checks, no DeviceIoControl) runs offline when selected through them.  $NonHardwareSuiteEntries are the
    # scheduled entries (in every declared suite) that may run outside the hardware path: those without a safety class, and the
    # offline exceptions.  An additional suite membership never moves a hardware invocation into this list.
    $script:NonHardwareSuiteEntries = @(& {
        $sel = [ordered]@{}; foreach ($s in @($RegistryRead.Registry.suites)) { $sel[[string]$s.id] = Get-AvbTestSuiteSelection -Registry $RegistryRead.Registry -Suite ([string]$s.id) }
        $exception = @(foreach ($id in 'Unit', 'Integration') { if ($sel.Contains($id)) { foreach ($e in @($sel[$id].Scheduled)) { $SuiteSelection.Index[$e].RunnerKey } } })
        foreach ($id in $sel.Keys) { foreach ($e in @($sel[$id].Scheduled)) { $i = $SuiteSelection.Index[$e]; if ($null -eq $i.SafetyClass -or $exception -ccontains $i.RunnerKey) { $e } } }
    } | Select-Object -Unique)
    $script:NonHardwareSuiteEntries = @(@($NonHardwareSuiteEntries) + @($NamedInvocations | Where-Object { $null -eq (Get-AvbTestInvocation -Registry $RegistryRead.Registry -RunnerKey $_).SafetyClass }) | Select-Object -Unique)
    $script:NonHardwareRunnerKeys = @($NonHardwareSuiteEntries | ForEach-Object { $SuiteSelection.Index[$_].RunnerKey } | Select-Object -Unique)
    # The established hardware-independent suites (FullSuite.ps1 $OfflineSuites, and All derived from them): their runs stay
    # offline whatever they are asked for; a hardware invocation requested there is BLOCKED (TEST-HILGATE-029).
    $script:OfflineSuiteIds = @('Unit', 'Integration', 'All')

    # ===========================
    # Hardware suites (Q 2026-11-03): HardwareUnit and HardwareIntegration ONLY, both mandatory verification
    # ===========================
    # Their entries are tests/Registry.json memberships (see "Suite selection" above).  Every registered hardware test is
    # required: missing binary = FAILED(BUILD), driver lost mid-suite = FAILED(INFRA), exit 2 SKIP_ONLY = FAILED(SKIP_ONLY).
    # Unsafe entries are dispatched like every classified entry (#458), listed or named in -Tests, attended or under GitHub
    # Actions; only the state-integrity halt (lock ownership, an unterminated timed-out tree, ...) blocks them.
    # coverage-gap membership: a required test that cannot execute yet, with its specific blocker as the reason; the runner
    #   reports it as a FAILING TC-HIL-COVERAGE-GAP-001 case and the run is INCOMPLETE - never PASSED, never a permanent
    #   substitute for execution.  The fix is to remove the blocker, not the entry.  A gap row whose entry is also scheduled
    #   in the same suite is not reported (Get-AvbHilEffectiveGaps).
    # attended-only membership (decision A, Q 2026-10-21): a required test that is never accepted coverage; under GitHub
    #   Actions it is reported NOT EXECUTED with its reason and makes the run INCOMPLETE; outside it the entry is appended to
    #   the run of its suite and executes.
    # Reasons must not end in a parenthesis (the JUnit converter strips a trailing "(...)" from case names).

    # ===========================
    # HIL safety registry (#343) --- enforced by the runner before every Hardware* test
    # ===========================
    # Key = the registered invocation (runnerKey: binary + arguments); the class is its executionPolicy.safetyClass in
    # tests/Registry.json (#486, ADR #552).  An entry without a class is BLOCKED.
    # Classes (from the comment- and string-stripped source, including local headers):
    #   ReadOnly        no IOCTL that changes adapter/PHC/TSN state (may open, read, timestamp, transmit)
    #   Init            IOCTL_AVB_INIT_DEVICE only (re-runs device init; I226 reseeds SYSTIM) --- runs, state verified
    #   Mutating        changes PHC/TSN/PHY state but cannot be pointed at one exact adapter --- runs with the test's own
    #                   adapter selection (Q 2026-11-03: missing exact-target support is no reason to refuse execution)
    #   Mutating:Target changes state only on the adapter named by AVB_HIL_TARGET_DID (AvbTestSelectTarget or the
    #                   shared AvbEnumerateAdapters filter) --- run once per supported, enabled adapter; once with the
    #                   test's own selection when no exact target is available
    #   Unsafe          NIC / driver administration (disable, enable, restart, reinstall) --- runs like Init/Mutating
    #                   (#458: a description of state-changing effects, not an execution veto; no attendance or per-entry
    #                   authorization requirement, under GitHub Actions or attended)
    #   Unknown         no reviewable source --- BLOCKED
    # Init, Mutating, Mutating:Target and Unsafe are blocked only by CURRENT conditions checked before each item (#458): the
    # machine lock not owned by this execution now, a live competing operation now (a still-running survivor of a timed-out
    # tree, an earlier runner still running), and the run-level not-elevated halt.  Earlier results of this or another suite,
    # the machine safety record and missing baseline evidence are reported, never a veto.
    # The table is checked against the registry suites and the sources by tests/unit/ioctl/test_hil_safety_gate.ps1.
    # Init entries run unattended too (Q 2026-11-03: INIT_DEVICE is a valid prerequisite; the 2026-10-21 temporary policy
    # exclusion for GitHub Actions is removed).  INIT_DEVICE re-initializes the targeted adapter's PTP block (I226:
    # SYSTIM := 1, TIMINCA rewritten; I219: TIMINCA rewritten), unbound-handle callers hit whichever adapter the previous
    # test opened, and the post-test state check does not detect a PHC time discontinuity.

    $script:HilTestSafety = Get-AvbTestPolicyTable -Registry $RegistryRead.Registry -Table SafetyClass
    # -Tests expands against the entries registered for this suite: a Hardware* suite's own memberships (scheduled, coverage
    # gap, attended-only), for any other suite every entry scheduled in a hardware-independent suite.
    if ($Tests.Count -gt 0) {
        $script:TestList = @(Expand-AvbBareProgram -Names $Tests -Classified @($HilTestSafety.Keys) -Registered $(if ($Suite -like 'Hardware*') {
            @($SuiteSelection.Scheduled) + @($SuiteSelection.CoverageGaps.Keys) + @($SuiteSelection.AttendedOnly.Keys) + @($NamedInvocations) } else {
            @(@($SuiteSelection.Scheduled) + @($SuiteSelection.CoverageGaps.Keys) + @($SuiteSelection.AttendedOnly.Keys) + @($NonHardwareSuiteEntries) + @($NamedInvocations) | Select-Object -Unique) }))
        # $IsMandatorySuite is determined solely by $Suite, even when -Tests overrides the list (the behavioral sentinel
        # test injects a custom list while exercising the hardware-suite control flow).
    } else {
        $script:TestList = @($SuiteSelection.Scheduled)
    }
    # Execution path (PR #551 review r4854548116): the hardware path - identity, adapter baseline, machine lock, provenance,
    # safety class, ownership, target selection, state checks, mandatory verdicts - for a Hardware* suite, and for any other
    # suite except the established offline ones whose selection (the -Tests list, else its scheduled, coverage-gap and
    # attended-only entries) holds an invocation that needs hardware.  A free, explicit or derived selection of a hardware
    # invocation therefore never runs it without those checks.
    $script:IsHardwareSuite = ($Suite -like 'Hardware*') -or (($OfflineSuiteIds -notcontains $SuiteSelection.Id) -and
        @(@($TestList) + @(if ($Tests.Count -eq 0) { @($SuiteSelection.CoverageGaps.Keys) + @($SuiteSelection.AttendedOnly.Keys) }) |
          Where-Object { (Get-AvbRegisteredHardwareNeed $_) -ceq 'hardware' }).Count -gt 0)
    # Every hardware suite is mandatory verification (Q 2026-11-03): binary missing = FAILED(BUILD), driver loss =
    # FAILED(INFRA), exit 2 SKIP_ONLY = FAILED(SKIP_ONLY).  Determined by Suite alone - not by whether -Tests was used.
    $script:IsMandatorySuite = ($Suite -in @('HardwareUnit', 'HardwareIntegration'))

    # Verification class (not a new lane): every suite is mandatory verification
    # (tools/lib/TestVerdict.ps1).  Mandatory + SKIP_NOT_IMPLEMENTED = INCOMPLETE, mandatory + INCONCLUSIVE = nonpassing.
    $script:IsOptionalVerification = ((Get-AvbSuiteVerificationClass -Suite $Suite) -eq 'optional')

    # The suite's default timeout when none is given explicitly: suites[].defaultTimeoutSeconds through the shared reader,
    # for every suite (#486 AC-16, Increment 6; no list of this file's own - executor-no-suite-defaults-static).  An
    # explicit -TestTimeoutSeconds stays the operator's override; the run header reports the effective value.
    $script:SuiteTimeoutOrigin = '-TestTimeoutSeconds'
    if ($TestTimeoutSeconds -eq 0) {
        $script:TestTimeoutSeconds = Get-AvbTestSuiteDefaultTimeoutSeconds -Registry $RegistryRead.Registry -Suite $SuiteSelection.Id
        $script:SuiteTimeoutOrigin = "suites[$($SuiteSelection.Id)].defaultTimeoutSeconds"
    }
    # Per-entry timeout (Get-AvbTestTimeoutSeconds) where a test's own bounded waits or its measured runtime exceed the suite
    # default; it never lowers the suite timeout and never changes the test's acceptance criteria.  Every value is derived
    # from the test source or from a recorded measurement (see the archived runner named above).  Registry data:
    # executionPolicy.fixedTimeoutSeconds and perAdapterTimeout, keyed by runnerKey (#486, ADR #552).
    $script:HilTestTimeoutSeconds = Get-AvbTestPolicyTable -Registry $RegistryRead.Registry -Table FixedTimeout
    # Per-adapter budget for an entry whose one process runs the adapters one after another (PR #397 R14).  Process timeout =
    # Seconds x the adapters the driver enumerated in the latest observed state (Get-AvbHilState, re-read after every test),
    # at least 1 and at most MaxAdapters, the entry's own adapter limit; MaxAdapters when no enumeration was observed.  No
    # device id or adapter count is assumed.  Like $HilTestTimeoutSeconds it never lowers the suite timeout.
    $script:HilTestTimeoutPerAdapter = Get-AvbTestPolicyTable -Registry $RegistryRead.Registry -Table PerAdapterTimeout

    # ===========================
    # Paths
    # ===========================
    $script:scriptDir   = Join-Path (Split-Path $script:AvbExecutionLibDir -Parent) 'test'   # tools/test (JUnit converter)
    $script:repoRoot    = Split-Path (Split-Path $scriptDir -Parent) -Parent  # repository root
    $script:testExeDir  = Join-Path $repoRoot "build\tools\avb_test\x64\$Configuration"

    # -LogsDir isolates a run's evidence: the behavioral sentinel tests use it, and the automatic HIL jobs in
    # .github/workflows/hil.yml pass a per-suite directory under RUNNER_TEMP (emptied by the runner for every job)
    # so a persistent self-hosted workspace can never contribute an earlier run's logs.  Without it: <repo>/logs.
    if ($LogsDir -and $LogsDir.Trim() -ne "") {
        $script:logsDir = $LogsDir
    } else {
        $script:logsDir = Join-Path $repoRoot "logs"
    }

    # Sandbox mode (offline runner tests only, e.g. tests/unit/ioctl/test_hil_safety_gate.ps1):
    # adapter/PHC state comes from the JSON file AVB_TEST_ADAPTER_STATE_FILE, the driver health check and
    # lifecycle snapshots are stubbed, and ONLY fake ps1 tests outside the repository may execute.
    # It requires an explicit -LogsDir outside <repo>/logs so sandbox evidence can never mix with HIL evidence.
    $script:IsSandbox = $false
    if ($env:AVB_TEST_SANDBOX -eq '1') {
        $script:defaultLogsFull = [System.IO.Path]::GetFullPath((Join-Path $repoRoot 'logs')).TrimEnd('\')
        $script:logsFull        = [System.IO.Path]::GetFullPath($logsDir).TrimEnd('\')
        if (-not ($LogsDir -and $LogsDir.Trim() -ne '') -or $logsFull.StartsWith($defaultLogsFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            Write-Fail "AVB_TEST_SANDBOX=1 requires -LogsDir outside $defaultLogsFull --- refusing to run (no test executed)"
            $script:AvbRunExitCode = 1; return
        }
        $script:IsSandbox = $true
    }
    # Sandbox runs never export HIL identity or JUnit paths into the real CI job environment.
    $script:ExportGitHubEnv = (($env:GITHUB_ACTIONS -eq 'true') -and -not $IsSandbox)

    if (-not (Test-Path $logsDir)) {
        New-Item -ItemType Directory -Path $logsDir -Force | Out-Null
    }

    # ===========================
    # Driver version + build SHA (hardware suites only)
    # ===========================
    if ($IsHardwareSuite) {
        Write-Host ""
        Write-Host "==> Build and driver identity" -ForegroundColor Cyan

        # Checkout SHA --- the commit under test
        try {
            $script:gitSha = & git rev-parse HEAD 2>&1
            Write-Host "[INFO] Checkout SHA : $gitSha"
            if ($ExportGitHubEnv) {
                "HIL_CHECKOUT_SHA=$gitSha" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
            }
        } catch { Write-Host "[WARN] git rev-parse failed: $_" }

        # Installed driver SYS file version
        $script:drvPath = "$env:SystemRoot\System32\drivers\IntelAvbFilter.sys"
        if (Test-Path $drvPath) {
            $script:ver = (Get-Item $drvPath).VersionInfo
            $script:verStr = "$($ver.FileMajorPart).$($ver.FileMinorPart).$($ver.FileBuildPart).$($ver.FilePrivatePart)"
            $script:buildDate = (Get-Item $drvPath).LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
            Write-Host "[INFO] Driver version: $verStr  (SYS modified: $buildDate)"
            if ($ExportGitHubEnv) {
                "HIL_DRIVER_VERSION=$verStr"    | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
                "HIL_DRIVER_DATE=$buildDate"    | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
            }
        } else {
            Write-Host "[WARN] IntelAvbFilter.sys not found at $drvPath --- driver may not be installed"
        }

        # Runner NIC label (for per-NIC evidence matrix)
        $script:nicLabel = $env:RUNNER_LABELS -split ',' | Where-Object { $_ -match '^i[0-9]' } | Select-Object -First 1
        if (-not $nicLabel) { $script:nicLabel = $env:HIL_NIC_TYPE }
        if ($nicLabel) {
            Write-Host "[INFO] NIC type label: $nicLabel"
            if ($ExportGitHubEnv) {
                "HIL_NIC_TYPE=$nicLabel" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
            }
        }
    }

    # ===========================
    # Banner
    # ===========================
    Write-Host @"

================================================================
  Intel AVB Filter Driver - $($script:ProducerTitle)
  Configuration : $Configuration
  Suite         : $Suite  $( if ($IsMandatorySuite) { '  *** MANDATORY GATE ***' } )
  Test binaries : $testExeDir
  Log output    : $logsDir
  Timeout/test  : $(if ($WaitForProcessEnd) { "none - waits for the end of every test process (registry budgets reported, not enforced)" } else { "${TestTimeoutSeconds}s" })
  Hardware tests: $( if ($IsHardwareSuite) { 'ENABLED (self-hosted runner with Intel NIC)' } else { 'SKIPPED (no Intel NIC expected on CI runner)' } )
================================================================
"@ -ForegroundColor Cyan

    # Detect common CI environments and note them
    if ($env:GITHUB_ACTIONS -eq "true") {
        Write-Note "Running on GitHub Actions (runner: $($env:RUNNER_NAME), OS: $($env:RUNNER_OS))"
    } elseif ($env:TF_BUILD -eq "True") {
        Write-Note "Running on Azure Pipelines"
    } elseif ($env:CI -eq "true") {
        Write-Note "Running in a generic CI environment"
    } else {
        Write-Note "Running locally ($($script:ProducerLabel))"
    }

    # ===========================
    # HIL safety gate + state integrity (#343)
    # ===========================
    # The runner never enables or rebinds an adapter, a binding or the driver it finds unavailable: a supported adapter
    # that is unavailable is reported (BLOCKED / INFRA_FAILURE) and left as found (option A, 2026-12-31).  The only
    # runner intervention is the bounded reset after a test under the reset rule Q12 (Invoke-AvbBaselineBoundary).
    #
    #   baseline   supported-DID set from the SSOT (AvbGetIntelDeviceType + intel_pci_ids.h), PnP status /
    #              problem code, NetAdapter admin status, IntelAvbFilter binding, and per-adapter TIMINCA/TSAUXC
    #              via ENUM_ADAPTERS -> OPEN_ADAPTER -> GET_CLOCK_CONFIG (read-only; the same OPEN_ADAPTER loop the
    #              lifecycle snapshot already performs).
    #   gate       before every Hardware* test, from $HilTestSafety (see the table above the suite resolution).
    #   post-test  after every executed test, also after a timeout kill: compare with the baseline (settle up to
    #              $HilSettleSeconds); a difference - link state and TSAUXC included (P0 2026-10-21; previously only
    #              warnings) - is cleanup FAILED (TC-INFRA-STATE-001), no halt (Q 2026-10-28).  After a non-ReadOnly test the
    #              restoration of what the runner cannot observe (PHC time/rate/offset, TSN/PHY/timestamp-control state)
    #              is cleanup NOT_VERIFIED (TC-INFRA-STATE-002): never assumed restored, reported independently of the
    #              functional verdict, blocks no later test (Q 2026-10-28; Add-AvbCleanupResult).
    # Per-entry mutation matrix (P0 2026-10-21): the hardware/system state a non-ReadOnly entry may modify, from its source
    # and hardware evidence.  Vocabulary: ADAPTER TIMINCA TSAUXC PHC_TIME PHC_RATE TAS FP PTM QAV PFC EEE VLAN MDIO
    # TS_CONTROL TARGET_TIME DRIVER_LIFECYCLE.  The runner itself re-reads only $HilVerifiableState; an entry whose declared
    # state is a subset of it and re-reads equal to the baseline has VERIFIED restoration.  Undeclared entries, or state the
    # runner cannot observe, are cleanup NOT_VERIFIED (never a halt; Q 2026-10-28 superseded option 1).  Widen
    # $HilVerifiableState only together with a new independent check; never declare less than an entry really modifies.
    $script:HilVerifiableState = @('ADAPTER', 'TIMINCA', 'TSAUXC')
    # Register groups re-read through IOCTL_AVB_QUERY_HW_SNAPSHOT (bound adapter, read-only): a group is verifiable for an item
    # only when EVERY register of it was read VALID before and after on every adapter the item may touch (Get-AvbHilVerifiableState);
    # a changed register is always an observed difference.  TS_CONTROL = everything SET_HW_TIMESTAMPING (enable_packet_timestamping:
    # TSYNCRXCTL/TSYNCTXCTL; TSAUXC is re-read above), SET_RX_TIMESTAMP (RXPBSIZE) and SET_QUEUE_TIMESTAMP (SRRCTL0..3; queue >= 4 is
    # rejected) write.  TARGET_TIME is NOT a group: set_target_time also writes FREQOUT0 (I210), which the snapshot does not read.
    $script:HilRegisterGroups = [ordered]@{ TS_CONTROL = @('TSYNCTXCTL', 'TSYNCRXCTL', 'RXPBSIZE', 'SRRCTL0', 'SRRCTL1', 'SRRCTL2', 'SRRCTL3') }
    $script:HilPhcReads = 5            # paired PHC/QPC reads per adapter in a pre-/post-test PHC window (evaluator minimum: 3)
    $script:HilPhcTolerance = @{}      # DID -> hardware-derived tolerance (Get-AvbHilPhcTolerances); empty = PHC never verified
    $script:HilMutatedState = [ordered]@{
        # none declared yet: every real non-ReadOnly entry is treated as modifying unobserved state
    }
    # $IsHardwareSuite: the execution path, decided from the registry selection above (after the -Tests resolution).
    $script:HilSettleSeconds    = 10
    if ($IsSandbox -and $env:AVB_TEST_STATE_SETTLE_SECONDS -match '^\d+$') { $script:HilSettleSeconds = [int]$env:AVB_TEST_STATE_SETTLE_SECONDS }
    $script:stateHalt           = ''      # non-empty: every later non-ReadOnly test is BLOCKED
    $script:HilTargets          = @()     # exact-target DIDs ('0x125B') for Mutating:Target entries
    $script:HilSupported        = @{}
    $script:HilBaseline         = $null
    $script:HwObsStart          = $null   # hardware observation at session start / end (results document 'hardware', #592 F3)
    $script:HwObsEnd            = $null
    $script:LastRunExecReport   = $null   # executor report of the last test that started: gets the session-end observation
    $script:AvbAdapterTypesResolved = $null   # resolved adapterTypes policy for the hardware section's views (#592 F4)
    $script:HilBaselineMissing  = ''      # non-empty: the runner baseline is not observable (why); no halt (#458), restoration NOT_VERIFIED
    $script:UnderGitHubActions  = ($env:GITHUB_ACTIONS -eq 'true')
    # #458: AVB_HIL_AUTHORIZE_UNSAFE is no input of the dispatch decision (Unsafe is no execution veto).  A wrapper or an
    # operator may still set it (Run-Tests-Elevated.ps1, LocalSuites): the run says so instead of ignoring it silently.
    if ($env:AVB_HIL_AUTHORIZE_UNSAFE) {
        Write-Note "AVB_HIL_AUTHORIZE_UNSAFE is set ('$($env:AVB_HIL_AUTHORIZE_UNSAFE)') but has no effect on dispatch (#458): Unsafe entries are decided like every classified entry; machine-lock ownership and the state-integrity halt decide"
    }

    # Records a failure-class verdict that the runner itself determined (counted, shown, and written as a log
    # the JUnit converter turns into a <failure>).
    # ---------------------------------------------------------------------------------------------------------
    # Machine-readable results (-ResultsJson).  Every result row keeps the console columns Name/Status/Exit and adds
    # what a consumer needs without parsing console text: entry, artifact + SHA256, exact arguments, safety class,
    # target DID, whether the process was started, the observed exit code ($null = none observed, never success),
    # log path, reason and the per-testcase verdict lines (testcase ID + adapter).  Work-item context comes from
    # $script:AvbItem (set by the dispatch loop; $null outside it).
    # ---------------------------------------------------------------------------------------------------------
    $script:AvbItem = $null

    # Live competing operations (#458): processes that may still act on the hardware - survivors of a timed-out tree of this
    # run or of an earlier suite, an earlier runner still running.  Decided from CURRENT evidence before each non-ReadOnly
    # item: the PID runs now with the recorded start time (or, for a runner marker, started no later than that run).  Ended
    # or PID-reused entries are dropped with a note.  '' = no current conflict.
    $script:HilLiveOps = @()

    # ===========================
    # Run tests
    # ===========================
    $script:totalTests   = 0
    $script:passedTests  = 0
    $script:failedTests  = 0
    $script:skippedTests = 0
    $script:notApplicableTests = 0   # registered for another execution context: never started (D4)
    $script:incompleteTests = 0   # exit 0 but SKIP_NOT_IMPLEMENTED reported on mandatory verification
    $script:results      = @()
    $script:AvbResultRecords = @()
    $script:AvbInvocationReports = @()   # canonical report of every started or not dispatched invocation, in order (#592)
    $script:AvbInvocationReportArgs = @{}   # journal -> the inputs its report entry was built from (Update-AvbInvocationReport)
    $script:AvbAdapterPolicy = $null
    $script:AvbCleanup       = @()   # one cleanup result per executed Hardware* item (Add-AvbCleanupResult), independent of verdicts
    $script:AvbRunStartedUtc = (Get-Date).ToUniversalTime().ToString('o')
    $script:ResultsJsonPath  = if ($ResultsJson) { [System.IO.Path]::GetFullPath($ResultsJson) }
                        else { Join-Path $logsDir ("results-{0}-{1}-{2}.json" -f $Suite, $Configuration, (Get-Date -Format 'yyyyMMdd_HHmmss_fff')) }

    # Expose driver build type to test_perf_regression and other tests that key
    # their baseline on (device_id x driver_build)
    $env:AVB_DRIVER_BUILD = $Configuration
    Write-Note "AVB_DRIVER_BUILD=$Configuration (baseline context for perf regression)"

    # Which driver this run tests: identified, recorded, never installed here.  A mismatch does not block (the results
    # describe the installed driver); installation belongs to LocalSuites.ps1 / FullSuite.ps1 and the CI deployment.
    $script:InstalledDriver = Get-AvbInstalledDriverIdentity -InstalledPath (Join-Path $env:SystemRoot 'System32\drivers\IntelAvbFilter.sys') `
                           -RepoRoot $repoRoot -Configuration $Configuration -StagedSha256 $env:HIL_STAGED_DRIVER_SHA256
    $script:drvShort = if ($InstalledDriver.sha256) { $InstalledDriver.sha256.Substring(0, 16) + '...' } else { 'none' }
    if ($InstalledDriver.matchesConfiguration) {
        Write-Note "Installed driver: $drvShort = $($InstalledDriver.identifiedAs) build (requested -Configuration $Configuration)"
    } else {
        Write-Host "[WARN] Installed driver: $drvShort is $($InstalledDriver.identifiedAs), requested -Configuration $Configuration --- results describe the installed driver; this runner never installs one" -ForegroundColor Yellow
    }

    $script:HilSafetyPath = $null; $script:HilSafetyState = $null; $script:SourceIdentity = $null
    if ($IsHardwareSuite) {
        # Machine-wide safety record: HALTED or UNAVAILABLE (missing/corrupt/foreign/inaccessible) = fail closed for every
        # Init/Mutating test of this run; ReadOnly tests continue.  Sandbox: AVB_TEST_HIL_SAFETY_FILE if set (exactly that
        # file), else a CLEAR fixture record in the sandbox logs directory; the %ProgramData% record is never touched.
        if ($IsSandbox) {
            $script:HilSafetyPath = if ($env:AVB_TEST_HIL_SAFETY_FILE) { $env:AVB_TEST_HIL_SAFETY_FILE } else {
                $script:sp = Join-Path $logsDir 'sandbox-hil-safety.json'
                if (-not (Test-Path -LiteralPath $sp)) {   # sandbox fixture only: a CLEAR record with a synthetic, labelled baseline
                    ([ordered]@{ schema = 'avb-hil-safety/1'; host = $env:COMPUTERNAME; status = 'CLEAR'; events = @()
                                 baseline = [ordered]@{ evidence = 'SANDBOX FIXTURE - not hardware evidence'; operator = 'sandbox'; authorization = 'offline sandbox'; via = 'SANDBOX' }
                                 history = @([ordered]@{ utc = (Get-Date).ToUniversalTime().ToString('o'); operation = 'SANDBOX_FIXTURE'; operator = 'sandbox' }) } |
                        ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $sp -Encoding UTF8 }
                $sp }
        } else { $script:HilSafetyPath = Get-AvbHilSafetyPath }

        # Elevation is verified on this process's own token (sandbox: AVB_TEST_SANDBOX_ELEVATED, '0' = not elevated).
        # Necessary, never sufficient: lock ownership, the CLEAR safety record and the session baseline are checked independently.
        $script:HilElevated = if ($IsSandbox) { $env:AVB_TEST_SANDBOX_ELEVATED -ne '0' } else {
            ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
        if (-not $HilElevated) { Set-HilHalt 'not elevated: this process token is not an elevated Administrator (elevation is necessary, never sufficient)' }

        # Exclusive hardware access: the machine lock must be OWNED by this execution (Resolve-AvbHilLockContext: same CI
        # run/attempt/job, or this process / an OS ancestor holds it) - its mere existence never authorizes.  Attended:
        # acquire it (bounded wait) when no owner context holds it, release it at completion.  GitHub Actions: never acquired
        # here (the job's deploy step owns it).  #458: not owned at start is no run-level halt - ownership is a CURRENT
        # condition checked before each non-ReadOnly item (Get-AvbHilOwnershipConflict: attended runs re-try a free or stale
        # lock, GitHub Actions never acquires); an item without ownership is BLOCKED, ReadOnly items run (existing exception).
        $script:HilLockPath = if ($IsSandbox -and $env:AVB_TEST_HIL_LOCK_FILE) { $env:AVB_TEST_HIL_LOCK_FILE } elseif ($IsSandbox) { Join-Path $logsDir 'sandbox-hil.lock' } else { Get-AvbHilLockPath }
        $script:HilGitHubContext = if ($UnderGitHubActions) { @{ runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; job = $env:GITHUB_JOB } } else { $null }
        $script:HilLockAcquired = $null
        $script:lockCtx = Resolve-AvbHilLockContext -Path $HilLockPath -GitHub $HilGitHubContext
        if ($lockCtx.Owned) {
            Write-Note "Machine lock owned by this execution ($($lockCtx.How): $($lockCtx.Owner.kind) '$($lockCtx.Owner.label)')"
        } elseif (-not $UnderGitHubActions) {
            $script:acq = Enter-AvbHilLock -Kind 'local' -Label "$($script:ProducerLabel) $Suite $Configuration" -Path $HilLockPath -WaitSeconds $HilLockWaitSeconds
            if ($acq.Ok) { $script:HilLockAcquired = $acq.Owner; Write-Note "Machine lock acquired by this run ($HilLockPath); released at completion" }
            else { Write-Note "machine lock not owned by this execution at start: $($lockCtx.Why); not acquired within ${HilLockWaitSeconds}s: $($acq.Why) --- each non-ReadOnly item re-checks ownership (#458)" }
        } else {
            Write-Note "machine lock not owned by this execution at start: $($lockCtx.Why) (an unattended run never acquires it) --- each non-ReadOnly item re-checks ownership (#458)"
        }
        $script:HilOwnershipHeld = [bool]($lockCtx.Owned -or $HilLockAcquired)

        # Policy reconciliation before the record is read (Q 2026-10-29): safety events persisted by the former rule for a
        # cleanup outcome (CLEANUP_FAILED / INCONCLUSIVE_RESTORATION) are reclassified as cleanup diagnostics - idempotent,
        # history and cleanup outcome kept (tools/lib/HilLock.ps1).  Only with verified lock ownership and elevation; loss-of-
        # control events keep the halt.  Same step for LocalSuites and hil.yml, both of which run this script.
        $script:HilLockOwner = if ($lockCtx.Owned) { $lockCtx.Owner } else { $HilLockAcquired }
        if ($HilLockOwner -and $HilElevated) {
            $script:SourceIdentity = Get-AvbSourceIdentity
            if ($SourceIdentity.Ok) {
                $script:reBy = "$($script:ProducerLabel) $Suite/$Configuration pid $PID" + $(if ($UnderGitHubActions) { " GitHub run $env:GITHUB_RUN_ID attempt $env:GITHUB_RUN_ATTEMPT job $env:GITHUB_JOB" } else { ' (attended)' })
                $script:reRev = $SourceIdentity.Revision + $(if ($SourceIdentity.Dirty) { " + tracked changes (build-input digest $($SourceIdentity.Digest))" } else { '' })
                $script:rc = Invoke-AvbHilSafetyReclassification -Path $HilSafetyPath -LockOwner $HilLockOwner -LockPath $HilLockPath -SourceRevision $reRev -InitiatedBy $reBy
                if ($rc.Changed) { Write-Host ("  [SAFETY-RECORD] reclassified {0} cleanup-only safety event(s) as cleanup diagnostics (cleanup outcome kept, restoration not claimed): {1}; pre-image {2}; status {3}" -f @($rc.Events).Count, (@($rc.Events) -join ', '), $rc.Backup, $rc.State) -ForegroundColor Yellow }
                elseif (-not $rc.Ok) { Write-Host "  [SAFETY-RECORD] reclassification not applied: $($rc.Why)" -ForegroundColor Yellow }
            } else { Write-Note "Safety-record reclassification not attempted: source identity unavailable ($($SourceIdentity.Error))" }
        }
        $script:HilSafetyState = Read-AvbHilSafetyState -Path $HilSafetyPath
        Write-Note "Machine safety record: $($HilSafetyState.State) ($HilSafetyPath) $($HilSafetyState.Why)"
        $script:HilPhcTolerance = Get-AvbHilPhcTolerances -SafetyRecord $HilSafetyState.Record
        Write-Note ("PHC restoration tolerances (hardware-derived, approved baseline evidence): {0}" -f $(if ($HilPhcTolerance.Count) { ($HilPhcTolerance.Keys | Sort-Object) -join ', ' } else { 'none - a PHC judgement is INCONCLUSIVE_RESTORATION' }))
    }

    if ($IsHardwareSuite) {
        Invoke-HilBaseline
        # #458 (comment 7008463710): the machine record is evidence, never a dispatch veto.  UNBASELINED = missing baseline
        # evidence ("state unknown", contract E); HALTED = unrecovered loss-of-control events of EARLIER runs; UNAVAILABLE = the
        # record cannot be read.  Reported; the record is never changed implicitly; no session baseline is established unless
        # CLEAR (below).  Current ownership and live operations are checked per item.
        if ($HilSafetyState.State -ne 'CLEAR') {
            $script:kind = switch ($HilSafetyState.State) { 'UNBASELINED' { 'missing baseline evidence' } 'HALTED' { 'history of earlier runs' } default { 'record not readable' } }
            Write-Host "  [SAFETY-RECORD] $($HilSafetyState.State): $($HilSafetyState.Why) --- $kind, reported; no dispatch veto (#458); no session baseline is established from it and PHC judgements without hardware-derived tolerances stay inconclusive" -ForegroundColor Yellow
        }
        # Earlier suites of the same run or job: evidence, reported; a process they name counts only while it runs NOW.
        if ($PriorResultsDir) {
            $script:prior = Get-AvbPriorEvidence -Dir $PriorResultsDir -OwnResultsPath $ResultsJsonPath
            foreach ($n in @($prior.Notes)) { Write-Host "  [PRIOR] $n --- evidence of that earlier attempt, kept; no veto on this run (#458)" -ForegroundColor Yellow }
            $script:HilLiveOps += @($prior.Live)
        }
        # In-memory incident correlation, used only when no session record is available (Register-HilIncidents).
        $script:HilIncidents = [ordered]@{}
        # Original SESSION baseline (tools/lib/HilLock.ps1): read / compared / created only by a run that OWNS the lock.
        # Created only on a CLEAR machine without any halt; a different session's file is archived, never overwritten, and its
        # unresolved cleanup incidents are carried.  The session record is diagnostic evidence, never an authorization
        # mechanism (Q 2026-10-28): an unusable file is preserved and reported as cleanup NOT_VERIFIED, blocks nothing; a new record is
        # announced as captured from the current state - never as verified clean hardware.
        $script:HilSessionPath = if ($IsSandbox -and $env:AVB_TEST_HIL_SESSION_FILE) { $env:AVB_TEST_HIL_SESSION_FILE } elseif ($IsSandbox) { Join-Path $logsDir 'sandbox-hil-session.json' } else { Get-AvbHilSessionPath }
        $script:HilSession = $null; $script:HilSessionNote = ''
        $script:sessOwner = if ($HilLockAcquired) { $HilLockAcquired } elseif ($lockCtx.Owned) { $lockCtx.Owner } else { $null }
        if ($null -eq $sessOwner) {
            $script:HilSessionNote = 'no session baseline: this run does not own the machine lock (session baseline not read or written)'
        } else {
            $script:sid = Get-AvbHilSessionId -LockOwner $sessOwner -GitHub $HilGitHubContext
            $script:rs = Read-AvbHilSession -Path $HilSessionPath
            if ($rs.State -eq 'UNAVAILABLE') {
                # Infrastructure: session-level restoration cannot be verified in this run.  Reported, never "clean", never a
                # functional row or count (Q 2026-10-28, second correction; was a FAILED_SETUP result row).
                Add-AvbCleanupResult -Display "HIL-SESSION[$Suite/$Configuration start]" -Class 'session' -Required 'UNKNOWN' -Outcome 'NOT_VERIFIED' -Testcase 'TC-INFRA-SESSION-000' `
                    -Subject "at start of $Suite/$Configuration" -NoItem -Observations @($rs.Why) `
                    -Reason ("infrastructure: session baseline {0} unusable: {1} --- preserved unchanged; no session comparison and no persisted cleanup incidents in this run, so session-level restoration is not verified (never assumed clean)" -f $HilSessionPath, $rs.Why)
            } elseif ($rs.State -eq 'OK' -and $rs.Session.sessionId -eq $sid) {
                $script:HilSession = $rs.Session
                $script:cmpS = Compare-AvbHilState $HilSession.baseline $script:HilBaseline
                Invoke-HilSessionCheck -Cmp $cmpS -Phase 'start' -Last $script:HilBaseline
            } elseif ($HilSafetyState.State -eq 'CLEAR' -and -not $stateHalt -and $script:HilBaseline -and $script:HilBaseline.Ok) {
                $script:HilSession = New-AvbHilSession -Path $HilSessionPath -SessionId $sid -Owner $sessOwner -Baseline $script:HilBaseline `
                    -Provenance ([ordered]@{ suite = $Suite; configuration = $Configuration; runner = $script:Producer; pid = $PID; driverSha256 = $env:HIL_DRIVER_SHA256
                                             previousSession = $(if ($rs.State -eq 'OK') { $rs.Session.sessionId } else { $null }) })
                Write-Note "Original session baseline ($sid) at $HilSessionPath$(if ($rs.State -eq 'OK') { "; previous session $($rs.Session.sessionId) archived" }): session baseline captured from the current state --- not a verification that the hardware is clean"
                $script:carried = @($HilSession.cleanupIncidents)
                if ($carried.Count -gt 0) {
                    Write-Host ("  [CLEANUP:OPEN] {0} unresolved cleanup incident(s) carried from session {1}: {2}" -f $carried.Count, $rs.Session.sessionId, (($carried | ForEach-Object { "$($_.incidentId) ($($_.key))" }) -join '; ')) -ForegroundColor Yellow
                }
            } else {
                $script:HilSessionNote = "no session baseline established: machine safety $($HilSafetyState.State)$(if ($stateHalt) { "; halt: $stateHalt" }) - a snapshot never establishes a clean state after an unresolved failure"
            }
        }
        if ($HilSessionNote) { Write-Note $HilSessionNote }
        # The restoration memory of this session's earlier suites (design 7.5, 7.6; PR #606 review r5116041394).
        if ($PriorResultsDir) { $null = Restore-AvbSessionRestorationMemory -Dir $PriorResultsDir }
        # P-d: who carries the management connection before the first test (#587 TC-ISOLATION-05). Bounded; read only.
        $script:mgStart = Get-AvbSessionManagement -State $script:HilBaseline -When 'the suite start'
        if ($mgStart.Stalled) {
            $script:AvbRunnerStalls += "the management observation at the suite start did not return: $($mgStart.Stalled)"
            if (-not $script:AvbRestorationSession['Unsettled']) { $script:AvbRestorationSession['Unsettled'] = "$($script:AvbRunnerStalls[-1]); no further reset in this session" }
        }
        Write-Note "Management adapters protected from resets in this session: $(if (@($mgStart.Keys).Count) { @($mgStart.Keys | Sort-Object) -join ', ' } else { 'none observed' })$(if ($mgStart.Unresolved) { "; unresolved: $($mgStart.Unresolved)" })"

        # Left behind only if this process dies before Complete-AvbRun; a later suite reports it and checks this pid for
        # liveness (Get-AvbPriorEvidence, #458).  Next to
        # the results document: hil.yml per-suite LogsDir, LocalSuites' report directory (its -PriorResultsDir).
        $script:RunMarkerPath = Join-Path (Split-Path -Parent $ResultsJsonPath) 'run-in-progress.json'
        ([ordered]@{ suite = $Suite; configuration = $Configuration; pid = $PID; startedUtc = $AvbRunStartedUtc } | ConvertTo-Json) |
            Set-Content -LiteralPath $RunMarkerPath -Encoding UTF8
    }

    # Source identity of every run (#592, provenance contract, operator 2026-12-22): revision and tracked changes are recorded
    # for each suite and each -TestName run, not only for hardware suites.  Recorded only; enforcement below stays hardware.
    if (-not $SourceIdentity) { $script:SourceIdentity = Get-AvbSourceIdentity }
    $script:BuildManifest = $null
    if ($IsHardwareSuite) {
        $script:provConsequence = if ($LocalDiagnostic) { 'reported per item, not enforced (-LocalDiagnostic)' } else { 'every non-repository test artifact is BLOCKED' }
        if ($LocalDiagnostic) {
            Write-Host "  [LOCAL_DIAGNOSTIC] manual local diagnostic run: build provenance is reported per item but NOT enforced; existing test binaries run whatever revision they were built from. Evidence class LOCAL_DIAGNOSTIC --- never CI evidence" -ForegroundColor Yellow
        }
        $script:BuildManifest = Read-AvbBuildManifest -Path (Join-Path $testExeDir 'test-build-manifest.json') -Configuration $Configuration
        if ($BuildManifest.Ok) {
            Write-Note ("Build provenance: {0} ({1} artifact record(s))" -f $BuildManifest.Path, $BuildManifest.ByArtifact.Count)
        } else {
            Write-Host "  [$(if ($LocalDiagnostic) { 'LOCAL_DIAGNOSTIC' } else { 'BLOCKED' })] build provenance unavailable: $($BuildManifest.Error) --- $provConsequence" -ForegroundColor $(if ($LocalDiagnostic) { 'Yellow' } else { 'Red' })
        }
        if (-not $SourceIdentity) { $script:SourceIdentity = Get-AvbSourceIdentity }   # already determined for the reclassification step
        if ($SourceIdentity.Ok) {
            Write-Note ("Source identity: {0} (tracked changes: {1}; provenance mode: {2}; build-input digest: {3})" -f $SourceIdentity.Revision, $SourceIdentity.Dirty,
                        $SourceIdentity.Mode, $(if ($SourceIdentity.Digest) { $SourceIdentity.Digest } else { "n/a $($SourceIdentity.DigestError)" }))
            if ($SourceIdentity.Mode -eq 'local' -and $SourceIdentity.Dirty -and -not $LocalDiagnostic) {
                Write-Host "  [LOCAL-EVIDENCE] uncommitted working tree: results are LOCAL pre-commit evidence bound to the build-input digest, NOT clean-commit CI evidence" -ForegroundColor Yellow
            }
        } else {
            Write-Host "  [$(if ($LocalDiagnostic) { 'LOCAL_DIAGNOSTIC' } else { 'BLOCKED' })] source identity unavailable: $($SourceIdentity.Error) --- $provConsequence" -ForegroundColor $(if ($LocalDiagnostic) { 'Yellow' } else { 'Red' })
        }
    }

    # Declared automatic-HIL coverage gaps of this suite (not with an explicit -Tests list).
    $script:coverageGapTests = 0
    if ($IsHardwareSuite -and $Tests.Count -eq 0) {
        $script:effGaps = Get-AvbHilEffectiveGaps -GapTable $SuiteSelection.CoverageGaps -TestList $TestList
        foreach ($g in @($effGaps.Keys)) { Add-HilCoverageGap -Entry $g -Reason $effGaps[$g] }
        # Attended-only entries: failing NOT EXECUTED blocker under GitHub Actions, executed outside it.
        foreach ($g in @($SuiteSelection.AttendedOnly.Keys)) {
            if ($UnderGitHubActions) { Add-HilCoverageGap -Entry $g -Reason $SuiteSelection.AttendedOnly[$g] }
            else { $script:TestList = @($TestList) + @($g) }
        }
    }

    # Work items: a Mutating:Target entry becomes one item per exact target DID (AVB_HIL_TARGET_DID).
    $script:WorkItems = @()
    foreach ($t in $TestList) {
        if ($IsHardwareSuite -and (Get-AvbHilTestClass $t) -eq 'Mutating:Target' -and $HilTargets.Count -gt 0) {
            foreach ($d in $HilTargets) { $script:WorkItems += [pscustomobject]@{ Entry = $t; Target = $d } }
        } else {
            $script:WorkItems += [pscustomobject]@{ Entry = $t; Target = '' }
        }
    }

    Write-Step "Running $($TestList.Count) tests ($($WorkItems.Count) work items)"
}

# One work item (the former body of the runner's work-item loop; 'continue' is 'return', the -FailFast stop is FailFastStop).
function Invoke-AvbTestWorkItem {
    param([Parameter(Mandatory)]$WorkItem, [string]$NotDispatched = '', [string]$NotDispatchedReason = '')

        $script:TestName  = $WorkItem.Entry
        $script:targetDid = $WorkItem.Target
        $script:failFastStop = $false
        # Separate the binary name from any arguments embedded in the test name.
        # Entries like "test_ptp_phc_stability --case UT-CORR-005"
        # embed arguments after the binary name. Split them here so the path lookup
        # uses only the binary name and arguments are passed correctly.
        #
        # Script tests use the prefix "ps1:" followed by a repo-relative path (the registry's script entry key).
        # They run through the interpreter of their file extension (Invoke-AvbTestProcess -Script: .ps1 powershell.exe,
        # .py python.exe; #486 Increment 4), not as compiled .exe binaries.
        # A registered entry (tests/Registry.json) carries its own argument vector and, for a script, its script path; the
        # argument boundaries reach the started program unchanged (ConvertTo-AvbArgumentText).  An entry the registry does not
        # know (an operator -Tests name, a sandbox fixture) is split as before: the first word is the program, the rest is
        # passed as written; a ps1: entry is a script path without arguments.
        $script:regInv = $SuiteSelection.Index[$TestName]
        $script:isPsTest = $TestName.StartsWith("ps1:")
        $script:psScriptPath = $null
        if ($isPsTest) {
            $script:rawPsPath = $(if ($regInv -and $regInv.Kind -ceq 'script') { $regInv.Script } else { $TestName.Substring(4) }).Replace('/', '\')
            # Use absolute path directly if provided; otherwise resolve relative to repo root
            $script:psScriptPath = if ([System.IO.Path]::IsPathRooted($rawPsPath)) {
                $rawPsPath
            } else {
                Join-Path $repoRoot $rawPsPath
            }
            $script:binName = [System.IO.Path]::GetFileNameWithoutExtension($psScriptPath)
            $script:testArgs = if ($regInv -and $regInv.Kind -ceq 'script') { ConvertTo-AvbArgumentText $regInv.Arguments } else { '' }
            $script:exeName  = [System.IO.Path]::GetFileName($psScriptPath)   # the script file itself (.ps1, .py: #486 Inc 4)
        } else {
            $script:parts   = $TestName -split '\s+', 2
            $script:binName = $parts[0]
            $script:testArgs = if ($regInv -and $regInv.Kind -ceq 'executable') { ConvertTo-AvbArgumentText $regInv.Arguments } elseif ($parts.Count -gt 1) { $parts[1] } else { '' }
            $script:exeName = Resolve-AvbHilArtifactName -BinName $binName -Manifest $BuildManifest
        }
        $script:exePath = if ($isPsTest) { $psScriptPath } else { Join-Path $testExeDir $exeName }
        $script:itemStem = $binName -replace '\.(exe|ps1)$',''
        if ($targetDid) {
            $script:exeName  = "$exeName@$targetDid"
            $script:itemStem = "$itemStem@$($targetDid.Substring(2))"
        }
        $script:AvbItem = @{ Entry = $TestName; Artifact = $exePath; Arguments = $testArgs; Target = $targetDid; Class = ''; Sha256 = $null; Provenance = $null
                             Executed = $false; ProcessExit = $null; LogPath = $null; StartedUtc = $null; DurationSeconds = $null; Output = $null; Budget = $null }

        # Selected, but the run ended before it (RUN_STOPPED after a -FailFast stop, RUN_INTERRUPTED; D2 and item 6):
        # recorded with the reason, never started, no runner record.
        if ($NotDispatched) {
            Write-Host "  NOT DISPATCHED $exeName ($TestName): $NotDispatched --- $NotDispatchedReason" -ForegroundColor DarkGray
            Add-AvbNotDispatched -Entry $TestName -Display $exeName -Stem $itemStem -Disposition $NotDispatched -Reason $NotDispatchedReason
            return
        }

        # An invocation registered for other execution contexts is never started here, whatever its hardware need (D4).
        if ($regInv -and @($regInv.ExecutionContexts).Count -and @($regInv.ExecutionContexts) -cnotcontains $ExecutionContext) {
            Add-AvbNotApplicable -Entry $TestName -Display $exeName -Stem $itemStem -Contexts @($regInv.ExecutionContexts)
            return
        }

        # #458 (comment 7008463710): an earlier driver health failure is recorded where it occurred (TC-INFRA-HEALTH-001,
        # FAILED(INFRA), #328 sentinel) and never stops this item: it executes and attempts its own setup (was: every later
        # item FAILED(INFRA) / SKIPPED(INFRA) without execution).

        # Hardware need of this item from the registry (Get-AvbRegisteredHardwareNeed).  "Needs hardware" and "is mandatory" are
        # two decisions: a registered invocation without a safety class needs no hardware and runs on the hardware path without
        # the class gate and the per-test state check (mixed suite, Q 2026-12-09); every other item of the hardware path is a
        # required hardware case - a missing binary is FAILED(BUILD), exit 2 is FAILED(SKIP_ONLY) - in a Hardware* suite as in
        # any other selection, so an additional suite membership never makes it optional (PR #551 review r4854548502).
        $script:itemNeed = Get-AvbRegisteredHardwareNeed $TestName
        $script:itemOffline = ($itemNeed -ceq 'unclassified')
        $script:itemMandatory = $IsMandatorySuite -or ($IsHardwareSuite -and -not $itemOffline)
        # A known hardware entry never runs off the hardware path: there is no baseline or gate there.
        if (-not $IsHardwareSuite -and ($itemNeed -ceq 'hardware' -or $HilTestSafety.ContainsKey((ConvertTo-AvbHilEntryKey $TestName))) -and (@($NonHardwareSuiteEntries) -notcontains $TestName)) {
            Add-HilBlocked -Entry $TestName -Display $exeName -Stem $itemStem -Reason 'hardware test requested outside a Hardware* suite (no adapter baseline or safety gate)'
            return
        }
        # Nor does an unregistered one (TEST-HILGATE-094): an unclassified binary (stale or unreviewed build output, a
        # diagnostic tool) or repository script may need hardware and has no gate here.  External ps1 fixtures of the
        # sandboxed runner tests are not repository tests.
        if (-not $IsHardwareSuite -and (@($NonHardwareSuiteEntries) -notcontains $TestName) -and
            (-not $isPsTest -or ([System.IO.Path]::GetFullPath($psScriptPath)).StartsWith($repoRoot.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase))) {
            Add-HilBlocked -Entry $TestName -Display $exeName -Stem $itemStem -Reason 'not registered in a hardware-independent suite of tests/Registry.json (review and register it, or run it in a Hardware* suite)'
            return
        }
        if ($IsSandbox -and -not (Test-HilSandboxFake $TestName)) {
            Add-HilBlocked -Entry $TestName -Display $exeName -Stem $itemStem -Reason 'sandbox mode: only fake ps1 tests outside the repository may execute'
            return
        }

        if (-not (Test-Path $exePath)) {
            if ($itemMandatory) {
                Write-Fail "$exeName [BUILD-FAIL] binary not found at $exePath --- $(if ($IsMandatorySuite) { 'mandatory test suite' } else { 'required hardware case' }) requires this binary"
                $script:failedTests++
                $script:totalTests++
                Add-AvbResult -Name $exeName -Status "FAILED(BUILD)" -Exit "N/A"
                Add-AvbNotDispatched -Entry $TestName -Display $exeName -Stem $itemStem -Disposition 'ARTIFACT_MISSING_REQUIRED' `
                    -Reason "binary not found at $exePath --- $(if ($IsMandatorySuite) { 'mandatory test suite' } else { 'required hardware case' })"
            } else {
                Write-Skip "$exeName (binary not found -- not built or not applicable)"
                $script:skippedTests++
                Add-AvbResult -Name $exeName -Status "SKIPPED" -Exit "N/A"
                Add-AvbNotDispatched -Entry $TestName -Display $exeName -Stem $itemStem -Disposition 'ARTIFACT_MISSING_OPTIONAL' `
                    -Reason "binary not found at $exePath --- not built or not applicable, not required in this suite"
            }
            return
        }

        # Build provenance gate (#328 F23): before the safety class and HALT rules, never by executing the artifact.
        # -LocalDiagnostic: the same decision is made and recorded, but an unverified artifact still runs (the safety gate
        # below decides as always) and the run is LOCAL_DIAGNOSTIC evidence.
        if ($IsHardwareSuite -and (Test-AvbHilNeedsProvenance -Entry $TestName -ArtifactPath $exePath)) {
            $script:prov = Get-AvbHilProvenanceDecision -ArtifactPath $exePath -Manifest $BuildManifest -Source $SourceIdentity
            $script:AvbItem.Provenance = [ordered]@{ verified = ($prov.Action -eq 'Run'); enforced = (-not $LocalDiagnostic); reason = $prov.Reason }
            if ($prov.Action -ne 'Run') {
                if (-not $LocalDiagnostic) {
                    Add-HilFailureRecord -Display $exeName -Status 'BLOCKED(PROVENANCE)' -Stem $itemStem `
                        -Line ("[BLOCKED] TC-SAFETY-GATE-002: {0}: provenance: {1} --- not executed" -f $TestName, $prov.Reason) `
                        -Entry $TestName -Disposition 'BLOCKED_PROVENANCE' -Reason "provenance: $($prov.Reason)"
                    return
                }
                Write-Host ("  [LOCAL_DIAGNOSTIC] TC-SAFETY-GATE-002: {0}: provenance NOT verified: {1} --- not enforced (manual local diagnostic run); result is LOCAL_DIAGNOSTIC evidence only" -f $TestName, $prov.Reason) -ForegroundColor Yellow
            }
        }

        # HIL safety gate (#343): decided by the runner before the process is started.
        # A registered invocation without a safety class needs no hardware: no class gate (it has no class), no ownership.
        $script:hilClass = ''
        if ($IsHardwareSuite -and -not $itemOffline) {
            $script:hilClass = Get-AvbHilTestClass $TestName
            $script:AvbItem.Class = $hilClass
            # #458: current conditions for THIS item only - exclusive ownership now, no live competing operation now.  ReadOnly
            # entries keep their existing exception (they run without ownership; not changed in this increment).
            $script:itemConflict = ''
            if ($hilClass -in @('Init', 'Mutating', 'Mutating:Target', 'Unsafe') -and -not $stateHalt) {
                $script:itemConflict = Get-AvbHilOwnershipConflict -Before $exeName
                if (-not $itemConflict) { $script:itemConflict = Get-AvbHilLiveConflict }
            }
            $script:gate = Get-AvbHilGateDecision -Entry (ConvertTo-AvbHilEntryKey $TestName) -Class $hilClass -Target $targetDid -Halt $(if ($stateHalt) { $stateHalt } else { $itemConflict })
            if ($gate.Action -ne 'Run') {
                Add-HilBlocked -Entry $TestName -Display $exeName -Stem $itemStem -Reason $gate.Reason
                return
            }
        }

        $script:totalTests++
        $script:timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
        $script:logStem = $itemStem
        $script:logFile = Join-Path $logsDir "${logStem}.exe_${timestamp}.log"
        # The record journal of this invocation (#592, DES-C-TEST-011 section 6), beside its log.  The executor writes into it
        # only before the start and after the end of the test: both writers open it for writing alone, so a write while the
        # test runs could cost the test a record.  Hence dispatch STARTED right before the start (followed by
        # NOT_DISPATCHED if the start fails) and the process record after the end.
        $script:journalFile = Join-Path $logsDir "${logStem}.journal_${timestamp}.jsonl"
        $script:AvbItem.JournalPath = $journalFile
        $script:execReport = New-AvbTestReport -Program $exeName -JournalPath $journalFile -Origin 'executor'

        Write-Host "`n  => $exeName$(if ($testArgs) { " $testArgs" } else { '' })$(if ($hilClass) { "  [$hilClass]" } else { '' })" -ForegroundColor Cyan

        # Pre-test state of a non-ReadOnly test: the PHC continuity reference for a verified no-mutation result (D1).
        $script:HilPreTest = if ($IsHardwareSuite -and -not $itemOffline -and $hilClass -ne 'ReadOnly' -and $null -ne $script:HilBaseline) { Get-AvbRunnerHilState -What "observation before $exeName" -PhcReads $HilPhcReads } else { $null }

        # --- Lifecycle snapshot BEFORE ---
        $script:lcyBefore = if ($IsSandbox) { $null } else { Get-AvbLifecycleSnapshot }

        # Adapters the driver enumerated in the latest observed state (-1: not observed), for per-adapter budgets (PR #397 R14).
        # Inventory and budget are resolved before the start (#486; they do not depend on the test process).
        $script:enumeratedAdapters = if ($script:HilBaseline -and $script:HilBaseline.ClockOk) { @($script:HilBaseline.Clock).Count } else { -1 }
        $script:itemTimeoutSeconds = Get-AvbTestTimeoutSeconds -Entry $TestName -SuiteSeconds $TestTimeoutSeconds -AdapterCount $enumeratedAdapters
        # Effective budget configuration and its origin (#486 AC-16, Increment 7): recorded for every item, applied nowhere.
        $script:itemEnv = @{}   # case-insensitive, as Windows environment names: the environment the test process inherits
        foreach ($de in [System.Environment]::GetEnvironmentVariables().GetEnumerator()) { $itemEnv[[string]$de.Key] = [string]$de.Value }
        $script:AvbItem.Budget = Get-AvbItemBudgetRecord -Registry $RegistryRead.Registry -Entry $TestName -Suite $SuiteSelection.Id -SuiteSeconds $TestTimeoutSeconds `
            -SuiteSecondsOrigin $SuiteTimeoutOrigin -AdapterCount $enumeratedAdapters -AuthorizedSeconds $itemTimeoutSeconds -Enforced (-not $WaitForProcessEnd) -Environment $itemEnv -RepoRoot $repoRoot
        Write-AvbItemBudgetRecord -Display $exeName -Record $AvbItem.Budget
        if ($WaitForProcessEnd) {
            # Local executor (Run-Tests.ps1, Q 2026-12-10): a registry budget never ends a local test.  The run waits for the
            # real end of the test process; the operator can still abort it.  Test-internal waits stay the test's own.
            Write-Note "$exeName registry budget ${itemTimeoutSeconds}s not enforced: the local executor waits for the end of the test process"
            $script:itemTimeoutSeconds = [double]::PositiveInfinity
        } else {
            if ($itemTimeoutSeconds -ne $TestTimeoutSeconds) { Write-Note "$exeName per-test timeout ${itemTimeoutSeconds}s (suite ${TestTimeoutSeconds}s)" }
            if ($HilTestTimeoutPerAdapter.Contains($TestName)) { Write-Note "$exeName timeout budget per adapter, enumerated adapters: $enumeratedAdapters" }
        }
        # Sandbox only (tests/unit/ioctl/test_hil_safety_gate.ps1, #458): AVB_TEST_SANDBOX_LEAVE_RUNNING names fakes whose
        # timed-out tree is LEFT RUNNING - a real live process standing in for a tree that did not terminate (the test kills
        # it afterwards).  Every other item is terminated and verified by Stop-AvbProcessTree (the default of Invoke-AvbTestProcess).
        $script:onTimeout = if ($IsSandbox -and @(([string]$env:AVB_TEST_SANDBOX_LEAVE_RUNNING) -split ';' | ForEach-Object { $_.Trim() }) -contains (Get-HilBinName $TestName)) {
            { param($p) @{ Ok = $false; Detail = "sandbox: timed-out process tree left running (root pid $($p.Id))"; Alive = @($p.Id) } }
        } else { $null }
        $script:AvbItem.Sha256 = (Get-FileHash -LiteralPath $exePath -Algorithm SHA256).Hash
        $script:AvbItem.LogPath = $logFile
        $script:AvbItem.StartedUtc = (Get-Date).ToUniversalTime().ToString('o')
        # Run the test (tools/lib/NativeExit.ps1 Invoke-AvbTestProcess, #486): a script through powershell.exe -File, an .exe
        # directly; AVB_HIL_TARGET_DID only for Mutating:Target work items, never inherited by any other test; stdout and
        # stderr captured incrementally (kept even if EOF never comes), bounded by the item timeout (none for the local
        # executor: [double]::PositiveInfinity) and bounded EOF waits.
        # A test process that cannot be started (#486 Increment 4, Q 2026-12-15) - no interpreter for the script, no python.exe on
        # the PATH, a file the operating system refuses to start - is one failed entry of this run, never the end of the run:
        # INFRA_FAILURE (no process, no functional result: counted NOT STARTED), the original error in the console, the record's
        # reason, its log and testcase line TC-INFRA-START-001 (so the JUnit report carries it too); later entries run, and the
        # run ends non-zero.  -FailFast stops after it.  An error after the process started is not a start failure: it is thrown
        # as before.
        # #560: UTC progress line right before the test starts (and END after its verdict below).
        Write-Host ("[{0}] START {1}{2}" -f (Get-Date).ToUniversalTime().ToString('HH:mm:ss.fff"Z"'), $exeName, $(if ($testArgs) { " $testArgs" } else { '' }))
        Write-AvbObservation -Report $execReport -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = $TestName; planned = @($(if ($regInv) { $regInv.TestCaseIds })) })
        Write-AvbSessionHardwareRecord -Report $execReport
        $script:LastRunExecReport = $execReport
        # The document names this invocation before it starts (item 6): a killed runner leaves it IN_PROGRESS with this item.
        Save-AvbRunProgress -InFlight ([ordered]@{ entry = $TestName; program = $exeName; journal = $journalFile; startedUtc = $AvbItem.StartedUtc })
        try {
            $script:run = Invoke-AvbTestProcess -Path $exePath -Script:$isPsTest -ArgumentText $testArgs -TimeoutSeconds $itemTimeoutSeconds -TargetDid $targetDid -Journal $journalFile `
                       -OnStarted { param($p) $script:AvbItem.Executed = $true; $script:AvbItem.ProcessRef = $p } -OnTimeout $onTimeout
        } catch {
            if ($script:AvbItem.Executed) { throw }
            $script:startError = ($_.Exception.Message -replace '\s+', ' ').Trim()
            $script:startLine = "[INFRA_FAILURE] TC-INFRA-START-001: {0}: the test process could not be started: {1} --- not executed" -f $TestName, $startError
            $script:failedTests++
            Write-Fail "$exeName NOT STARTED --- the test process could not be started: $startError"
            $startLine | Set-Content -LiteralPath $logFile -Encoding utf8
            Add-AvbResult -Name $exeName -Status 'INFRA_FAILURE' -Exit 'N/A' -Reason $startLine -LogPath $logFile -Lines @($startLine)
            Write-AvbObservation -Report $execReport -Kind 'dispatch' -Fields ([ordered]@{ state = 'NOT_DISPATCHED'; entry = $TestName; disposition = 'START_FAILED'; reason = $startError })
            Add-AvbInvocationReport -Display $exeName -ProcessId 0 -ConsoleLines @($startLine)
            $script:AvbItem.Reported = $true
            if ($FailFast) {
                Write-Note "-FailFast: stopping after first failure (a test process that could not be started)"
                $script:AvbFailFastStop = $true
            }
            return
        }
        $script:timedOut = $run.TimedOut
        if ($timedOut) {
            $script:AvbItem.Termination = $run.Termination
            Write-Fail "$exeName TIMEOUT after ${itemTimeoutSeconds}s --- $($script:AvbItem.Termination.Detail)"
        }
        $script:exitCode = $run.ExitCode

        # Write captured output to log and display on console.
        $script:combined = $run.Output
        $script:AvbItem.ProcessExit = $run.ProcessExit
        $script:AvbItem.DurationSeconds = $run.DurationSeconds
        $script:AvbItem.Output = $combined
        $combined | Out-File -FilePath $logFile -Encoding utf8
        # The process record and the canonical report of this invocation (#592).  CRASHED: an exit code in the NTSTATUS error
        # range (0xC0000000-0xCFFFFFFF), as Windows ends a process on an unhandled exception (0xC0000005, 0xC0000409); -1 is
        # 0xFFFFFFFF and stays EXITED.  treeEnded is observed only when a timeout ended the tree (null: not checked).
        # budgetExceeded: the run took longer than the authorized budget, enforced or not (local executor, #480).
        $script:procState = if ($run.TimedOut) { 'TIMEOUT' } elseif ($null -ne $run.ProcessExit -and ([int64]$run.ProcessExit -band 0xFFFFFFFFL) -ge 0xC0000000L -and ([int64]$run.ProcessExit -band 0xFFFFFFFFL) -le 0xCFFFFFFFL) { 'CRASHED' } else { 'EXITED' }
        $script:authSec = if ($AvbItem.Budget) { $AvbItem.Budget.authorizedSeconds } else { $null }
        Write-AvbObservation -Report $execReport -Kind 'process' -Fields ([ordered]@{
            state = $procState; exitCode = $run.ProcessExit; treeEnded = $(if ($run.TimedOut) { [bool]$run.Termination.Ok } else { $null })
            budgetExceeded = ([bool]$run.TimedOut -or ($null -ne $authSec -and -not [double]::IsInfinity([double]$authSec) -and [double]$run.DurationSeconds -gt [double]$authSec))
            durationSeconds = $run.DurationSeconds })
        $script:AvbItem.ProcessRecorded = $true
        Add-AvbInvocationReport -Display $exeName -ProcessId $run.ProcessId -ConsoleLines @($combined -split "`r?`n")
        $script:AvbItem.Reported = $true
        $combined -split "`n" | ForEach-Object { Write-Host "    $_" }

        # --- Lifecycle snapshot AFTER + diff ---
        $script:lcyAfter = if ($IsSandbox) { $null } else { Get-AvbLifecycleSnapshot }
        $script:lcyAnomalies = Write-LifecycleDiff -Before $lcyBefore -After $lcyAfter -Label $TestName
        if ($lcyAnomalies) {
            Write-Host "  [WARN:LCY] Lifecycle anomaly detected (underflow/error/OID imbalance) -- see [LCY] lines above" -ForegroundColor Yellow
        }

        # Verdict gate: an executable exit code cannot express SKIP_NOT_IMPLEMENTED / INCONCLUSIVE,
        # so read them from the log (same vocabulary the JUnit converters use).
        $script:vc = Get-AvbVerdictCounts -Lines @($combined -split "`r?`n")

        if ($timedOut) {
            $script:failedTests++
            Add-AvbResult -Name $exeName -Status "FAILED(TIMEOUT)" -Exit -999
            $script:AvbItem.TimeoutRecord = $script:AvbResultRecords[-1]   # timeoutDisposition set by Invoke-HilPostTestCheck
        } elseif ($vc.FailedSetup -gt 0) {
            # Required initial conditions not established (any exit code): kept distinct from a test failure.
            $script:failedTests++
            Write-Fail "$exeName FAILED_SETUP ($($vc.FailedSetup) testcase(s)) --- required initial conditions not established"
            Add-AvbResult -Name $exeName -Status "FAILED_SETUP" -Exit $exitCode
        } elseif ($vc.InconclusiveRestoration -gt 0) {
            $script:failedTests++
            Write-Fail "$exeName INCONCLUSIVE_RESTORATION ($($vc.InconclusiveRestoration) testcase(s)) --- the test could not verify its own restoration"
            # The test's own testcase verdict (restoration asserted by the test itself) stays; it is no loss of control and
            # blocks no later test (Q 2026-10-28).
            Add-AvbResult -Name $exeName -Status "INCONCLUSIVE_RESTORATION" -Exit $exitCode
        } elseif (($exitCode -eq 0) -and -not $IsOptionalVerification -and $vc.Inconclusive -gt 0) {
            $script:failedTests++
            Write-Fail "$exeName INCONCLUSIVE ($($vc.Inconclusive) testcase(s)) --- insufficient evidence on mandatory verification"
            Add-AvbResult -Name $exeName -Status "FAILED(INCONCLUSIVE)" -Exit 0
        } elseif (($exitCode -eq 0) -and -not $IsOptionalVerification -and $vc.NotImplemented -gt 0) {
            $script:incompleteTests++
            Write-Fail "$exeName INCOMPLETE ($($vc.NotImplemented) testcase(s) SKIP_NOT_IMPLEMENTED) --- driver operation missing on mandatory verification"
            Add-AvbResult -Name $exeName -Status "INCOMPLETE(NOT_IMPLEMENTED)" -Exit 0
        } elseif ($exitCode -eq 0) {
            $script:passedTests++
            Write-Ok "$exeName PASSED"
            if ($vc.NotImplemented -gt 0 -or $vc.Inconclusive -gt 0) {
                Write-Note "$exeName (optional verification): $($vc.NotImplemented) SKIP_NOT_IMPLEMENTED, $($vc.Inconclusive) INCONCLUSIVE --- reported, not verified"
            }
            Add-AvbResult -Name $exeName -Status "PASSED" -Exit 0
        } elseif ($exitCode -eq 2 -and $itemMandatory) {
            # Exit 2 = SKIP_ONLY from test_tx_timestamp_provenance (driver absent / all H tests skipped).
            # On a mandatory HIL suite the driver MUST be present --- SKIP_ONLY means
            # Section H never ran, so V1/V2 canary, cross-handle isolation, etc. were not exercised.
            Write-Fail "$exeName [HIL-FAIL] exit=2 SKIP_ONLY on mandatory suite --- driver not accessible or Section H not exercised"
            $script:failedTests++
            Add-AvbResult -Name $exeName -Status "FAILED(SKIP_ONLY)" -Exit $exitCode
        } elseif ($exitCode -eq 2) {
            # Exit 2 = SKIP_ONLY on an offline suite (Unit/Integration; hardware suites: FAILED(SKIP_ONLY) above).
            # Section L passed; Section H skipped because driver is absent.
            # Expected on GitHub-hosted runners and any machine without the driver installed.
            $script:skippedTests++
            Write-Skip "$exeName (exit=2 SKIP_ONLY: Section L passed, Section H skipped -- driver absent)"
            Add-AvbResult -Name $exeName -Status "SKIPPED" -Exit $exitCode
        } elseif ($exitCode -eq 3) {
            # Exit 3 = no functional assertion failed, but BLOCKED and/or INCONCLUSIVE testcases (test_ioctl_tas,
            # test_ptp_freq_complete; tests/common/avb_test_common.h AVB_TEST_EXIT_BLOCKED).  Confirmed against the testcase
            # lines - a contradiction (a FAIL / INFRA_FAILURE line, or neither verdict) stays FAILED.  Always nonpassing.
            $script:failedTests++
            $script:x3 = "FAIL=$($vc.Fail) INFRA_FAILURE=$($vc.InfraFailure) BLOCKED=$($vc.Blocked) INCONCLUSIVE=$($vc.Inconclusive)"
            if ($vc.Fail -eq 0 -and $vc.InfraFailure -eq 0 -and $vc.Blocked -gt 0) {
                Write-Fail "$exeName BLOCKED ($($vc.Blocked) testcase(s) BLOCKED, $($vc.Inconclusive) INCONCLUSIVE, no functional FAIL) --- prerequisite or safety constraint prevented execution"
                Add-AvbResult -Name $exeName -Status "BLOCKED(TESTCASE)" -Exit $exitCode -Reason "exit 3 confirmed by the testcase lines ($x3)"
            } elseif ($vc.Fail -eq 0 -and $vc.InfraFailure -eq 0 -and $vc.Inconclusive -gt 0) {
                Write-Fail "$exeName INCONCLUSIVE ($($vc.Inconclusive) testcase(s), no functional FAIL) --- insufficient evidence on mandatory verification"
                Add-AvbResult -Name $exeName -Status "FAILED(INCONCLUSIVE)" -Exit $exitCode -Reason "exit 3 confirmed by the testcase lines ($x3)"
            } else {
                Write-Fail "$exeName FAILED (exit 3 claims no functional failure, contradicted by the testcase lines: $x3)"
                Add-AvbResult -Name $exeName -Status "FAILED" -Exit $exitCode -Reason "exit 3 (no functional FAIL claimed) contradicted by the testcase lines ($x3)"
            }
        } else {
            $script:failedTests++
            Write-Fail "$exeName FAILED (exit $(Format-AvbExitCode $exitCode))"
            Add-AvbResult -Name $exeName -Status "FAILED" -Exit $exitCode

            if ($FailFast) {
                Write-Note "-FailFast: stopping after first failure (after the health and state checks)"
                $script:failFastStop = $true
            }
        }
        # #560: UTC progress line right after the verdict, with the status the verdict chain above just recorded.
        Write-Host ("[{0}] END   {1}{2} {3}" -f (Get-Date).ToUniversalTime().ToString('HH:mm:ss.fff"Z"'), $exeName, $(if ($testArgs) { " $testArgs" } else { '' }), $script:AvbResultRecords[-1].status)

        # After each hardware test: verify the driver is still accessible.
        # MANDATORY: driver loss = hard infrastructure failure (#328 sentinel).
        # CRITICAL: this block must increment $failedTests and $totalTests unconditionally
        # when the health check fails --- even when the preceding test PASSED --- so the
        # suite always exits non-zero on driver loss, not silently exit 0.
        if ($IsHardwareSuite -and -not (Invoke-DriverHealthCheck -AfterTest $exeName)) {
            # Record driver identity at the point of failure for traceability.
            $script:drvVer   = if ($env:HIL_DRIVER_VERSION) { $env:HIL_DRIVER_VERSION } else { 'unknown' }
            $script:drvSha   = if ($env:HIL_DRIVER_SHA256)  { $env:HIL_DRIVER_SHA256.Substring(0, [Math]::Min(12, $env:HIL_DRIVER_SHA256.Length)) + '...' } else { 'unknown' }
            $script:infraMsg = "[#328-SENTINEL] driver health check FAILED after $exeName (drv=$drvVer sha=$drvSha)"
            # Increment BOTH counters --- health check failure is a first-class test failure.
            $script:failedTests++
            $script:totalTests++
            Write-Fail "INFRA: $infraMsg --- recorded; every later test still runs and attempts its own setup (#458)"
            # Write a synthetic log file so Convert-Logs-To-JUnit / Parse-TestResults
            # can emit a <failure> element for this infrastructure failure in the JUnit XML.
            # TC-INFRA-HEALTH-001 matches the TC-* pattern accepted by Parse-TestResults.
            # Written before the record and attached to it: the suite JUnit contains only record logs.
            $script:infraLogTs  = Get-Date -Format 'yyyyMMdd_HHmmss'
            $script:infraLogFile = Join-Path $logsDir ("TC-INFRA-HEALTH.exe_{0}.log" -f $infraLogTs)
            @"
[INFRA_FAILURE] TC-INFRA-HEALTH-001: $infraMsg
"@ | Set-Content $infraLogFile -Encoding utf8
            Add-AvbResult -Name "$exeName[INFRA-HEALTH]" -Status "FAILED(INFRA)" -Exit -2 -Check -LogPath $infraLogFile
            # #592 W2 (operator decision 2026-12-26, option A): the failure also goes into the journal of the test it followed,
            # as an executor 'health' record, so the evidence keeps it even when the run's finalization never happens; that
            # test's report entry is built again from its journal and shows it as one error testcase (its verdicts unchanged).
            if ($execReport -and $journalFile) {
                Write-AvbObservation -Report $execReport -Kind 'health' -Fields ([ordered]@{ state = 'FAILED'; check = 'TC-INFRA-HEALTH-001'; afterTest = $exeName
                                                                                             reason = $infraMsg; log = $infraLogFile })
                Update-AvbInvocationReport -JournalPath $journalFile
            }
        }

        # Post-test adapter/PHC state integrity (#343) --- also after a timeout kill.  An item that needs no hardware has no
        # class and no restoration duty; a change it would leave is still seen by the next check and the end-of-suite comparison.
        if ($IsHardwareSuite -and -not $itemOffline) {
            Invoke-HilPostTestCheck -Display $exeName -Class $hilClass -TimedOut $timedOut -Output $combined
            Invoke-AvbBaselineBoundary -Display $exeName -TimedOut $timedOut
        }
        if ($failFastStop) { $script:AvbFailFastStop = $true; return }
}

# WP3 step 4 bounds (design 7.8, T2): each administrative change of the bounded helper (as the #510 deployment uses it) and
# the wait for the adapter to be back after the enable. The restoration memory (P-c, 7.6) lives for this Run-Tests process.
$script:AvbResetAdminSeconds = 60
$script:AvbResetSettleSeconds = 60
$script:AvbResetTotalSeconds = 180   # one reset: checks before sending, disable, enable, settle (Invoke-AvbAdapterResetSequence)
$script:AvbObserveSeconds = 60       # bound of the restoration's other observations (Invoke-AvbBoundedObservation): posttest, final, identity
$script:AvbRestorationSession = @{}
$script:AvbRunnerStalls = @()        # observations outside a boundary that did not return, until a record carries them (Get-AvbRunnerHilState)

# At the run start, once the session is known (PR #606 review r5116041394; operator 2027-01-01, option a): P-c and the unsettled
# stop hold for the whole session, and an earlier suite of this session ran in another process. Its memory is rebuilt from its
# journals under -PriorResultsDir (Restore-AvbRestorationMemory: only this session, only journals from before this run). Without a
# session record (no lock owner, or a local suite with its own session) there is nothing to carry. The session record is unchanged.
function Restore-AvbSessionRestorationMemory {
    param([string]$Dir)
    if (-not $Dir -or -not $script:HilSession -or -not $script:HilSession.sessionId) { return $null }
    # Whatever the replay throws, the run goes on to its tests (PR #606 review r5121722936): this is before the test loop's
    # try/finally, so an exception here would end the suite before any test; the restoration state is then unknown - no reset.
    $r = try { Restore-AvbRestorationMemory -Session $script:AvbRestorationSession -Dir $Dir -StartReference "session $($script:HilSession.sessionId)" -Before $script:AvbRunStartedUtc }
         catch { $m = $_.Exception.Message -replace '\s+', ' '
                 if (-not $script:AvbRestorationSession['Unsettled']) { $script:AvbRestorationSession['Unsettled'] = "the restoration memory replay failed ($m): the restoration state of the earlier suites of this session is unknown" }
                 @{ Journals = 0; Unsettled = [string]$script:AvbRestorationSession['Unsettled']; Suppressed = 0; Problems = @("replay failed: $m"); Live = @() } }
    $script:HilLiveOps += @($r.Live)   # re-checked for liveness (PID + start time) before each non-ReadOnly item and boundary
    if ($r.Journals -gt 0 -or @($r.Problems).Count -gt 0) {
        Write-Host ("  [BASELINE:MEMORY] session {0}: {1} earlier journal(s) replayed; unsettled: {2}; P-c parts: {3}{4}{5}" -f $script:HilSession.sessionId, $r.Journals,
                    $(if ($r.Unsettled) { $r.Unsettled } else { 'none' }), $r.Suppressed, $(if (@($r.Problems).Count) { "; unreadable: $(@($r.Problems) -join '; ')" }),
                    $(if ($script:AvbRestorationSession['Quiescence']) { "; no reset: $($script:AvbRestorationSession['Quiescence'])" })) -ForegroundColor DarkCyan
    }
    return $r
}

# P-d, fail-closed (operator 2026-12-31: "protects the actual management interface, including unresolved interface
# identity; do not rely solely on an assumed default route"): the management interfaces are EVERY interface that carries a
# default route (IPv4 and IPv6, any metric) and every interface with an established non-loopback TCP connection. Each is
# resolved to its adapter's PnP instance and NET_LUID (ManagementKeys: that adapter is never reset). An interface that cannot
# be resolved - no adapter, or not a hardware interface (the physical adapter below it is unknown), or a query error - is
# ManagementUnresolved, and that blocks every reset of the boundary (Get-AvbRecoveryDecision). Interfaces: @{ Index; Source;
# Pnp; Hardware } (the sandbox reads them from the optional 'management' list of its state file; none = no management).
function Resolve-AvbBaselineManagement {
    param($State, [object[]]$Interfaces = @(), [string[]]$Errors = @())
    $keys = @(); $unres = @($Errors | Where-Object { $_ })
    foreach ($i in @($Interfaces | Where-Object { $_ })) {
        $pnp = [string](Get-AvbHilEntryField $i 'Pnp'); $src = [string](Get-AvbHilEntryField $i 'Source'); $ix = Get-AvbHilEntryField $i 'Index'
        if (-not $pnp) { $unres += "interface $ix ($src): no adapter found"; continue }
        if ((Get-AvbHilEntryField $i 'Hardware') -ne $true) { $unres += "interface $ix ($src): '$pnp' is not a hardware interface, the adapter below it is unknown"; continue }
        $keys += $pnp
        if ($State) { foreach ($c in @($State.Clock | Where-Object { $_ -and [string](Get-AvbHilEntryField $_ 'InstanceId') -ieq $pnp })) { $keys += [string](Get-AvbHilEntryField $c 'Luid') } }
    }
    return @{ Keys = @($keys | Where-Object { $_ } | Select-Object -Unique); Unresolved = (@($unres | Select-Object -Unique) -join '; ') }
}
function Get-AvbBaselineManagementInterfaces {
    if ($script:IsSandbox) {
        $sf = $env:AVB_TEST_ADAPTER_STATE_FILE
        if (-not $sf -or -not (Test-Path -LiteralPath $sf)) { return @{ Interfaces = @(); Errors = @("sandbox state file not found: '$sf'") } }
        $j = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json
        return @{ Interfaces = @(if ($j.PSObject.Properties['management']) { @($j.management) }); Errors = @() }
    }
    $src = @{}; $err = @()
    $add = { param([int]$Ix, [string]$Why) if (-not $src.ContainsKey($Ix)) { $src[$Ix] = @() }; if ($src[$Ix] -notcontains $Why) { $src[$Ix] += $Why } }
    try { foreach ($r in @(Get-NetRoute -ErrorAction Stop | Where-Object { [string]$_.DestinationPrefix -in '0.0.0.0/0', '::/0' })) { & $add ([int]$r.ifIndex) "default route $($r.DestinationPrefix)" } }
    catch { $err += "default routes not readable: $($_.Exception.Message)" }
    try {
        # Every interface of an address (PR #606 review r5121722907): a link-local fe80:: address repeats on several interfaces.
        # The connection's scope id names its interface; one candidate names it; several are all protected and the query is
        # unresolved - never the last one listed.
        $byAddr = @{}
        foreach ($a in @(Get-NetIPAddress -ErrorAction Stop)) {
            $k = [string]$a.IPAddress -replace '%.*$', ''; if (-not $byAddr.ContainsKey($k)) { $byAddr[$k] = @() }
            if ($byAddr[$k] -notcontains [int]$a.InterfaceIndex) { $byAddr[$k] += [int]$a.InterfaceIndex }
        }
        foreach ($c in @(Get-NetTCPConnection -ErrorAction Stop | Where-Object { [string]$_.State -eq 'Established' })) {
            $raw = [string]$c.LocalAddress -replace '^::ffff:', ''
            $zone = if ($raw -match '%(\d+)$') { [int]$Matches[1] } else { 0 }
            $la = $raw -replace '%.*$', ''
            if ($la -match '^127\.' -or $la -eq '::1') { continue }
            if (-not $byAddr.ContainsKey($la)) { $err += "established connection from $la`: no interface has that address"; continue }
            $cand = @($byAddr[$la])
            if ($zone -and $cand -contains $zone) { & $add $zone 'established connection'; continue }
            if ($cand.Count -eq 1) { & $add $cand[0] 'established connection'; continue }
            foreach ($ix in $cand) { & $add $ix "established connection (address $la on several interfaces)" }
            $err += "established connection from $la`: the address is on interfaces $($cand -join ', '), the connection's interface is ambiguous"
        }
    } catch { $err += "connections not readable: $($_.Exception.Message)" }
    $ifs = foreach ($ix in @($src.Keys | Sort-Object)) {
        $na = Get-NetAdapter -InterfaceIndex $ix -IncludeHidden -ErrorAction SilentlyContinue | Select-Object -First 1
        @{ Index = $ix; Source = ($src[$ix] -join ', '); Pnp = $(if ($na) { [string]$na.PnPDeviceID } else { '' }); Hardware = $(if ($na) { [bool]$na.HardwareInterface } else { $false }) }
    }
    return @{ Interfaces = @($ifs); Errors = @($err | Select-Object -Unique) }
}

# P-d's management observation with the restoration's execution bound (PR #606 review r5121170858): the NetTCPIP/CIM queries of
# Get-AvbBaselineManagementInterfaces run in the bounded observation worker. A query that does not return leaves the management
# interfaces unresolved (no reset) and names the stall (Stalled), which stops every further reset of the session; any other failure
# is an unresolved query as before. AvbManagementScript is the worker's call (TC-ISOLATION-05-RUNNER replaces it by one that does not return).
$script:AvbManagementScript = 'Get-AvbBaselineManagementInterfaces'
function Get-AvbBaselineManagementBounded {
    param([int]$TimeoutMs = ($script:AvbObserveSeconds * 1000))
    $r = Invoke-AvbBoundedObservation -TimeoutMs $TimeoutMs -Script $script:AvbManagementScript
    $g = { param([string]$N) if ($r -is [System.Collections.IDictionary]) { if ($r.Contains($N)) { $r[$N] } } elseif ($null -ne $r -and $r.PSObject.Properties[$N]) { $r.$N } }
    $stl = [string](& $g 'Stalled')
    if ($stl) { return @{ Interfaces = @(); Errors = @("management interfaces not observable: the management observation did not return: $stl"); Stalled = $stl } }
    # Keys, not values: an empty list comes back from the getter as nothing.
    if ($r -is [System.Collections.IDictionary] -and ($r.Contains('Interfaces') -or $r.Contains('Errors'))) { return @{ Interfaces = @(& $g 'Interfaces' | Where-Object { $_ }); Errors = @(& $g 'Errors' | Where-Object { $_ }); Stalled = '' } }
    return @{ Interfaces = @(); Errors = @("management interfaces not observable: $(& $g 'Error')"); Stalled = '' }
}

# P-d for the whole session (#587 TC-ISOLATION-05, #583 observer coordination): an adapter that was a management interface once in
# this session - at the suite start, at a boundary, before a reset or in an earlier suite - stays protected. While its link or
# its stack is down, its default route and connections are gone and the current observation no longer shows its role; that is
# exactly when a reset would compete with a recovery. @{ Keys; Unresolved; Stalled }: the current observation, Keys with the
# remembered adapters. The suite-end record carries them to the next suite (Add-AvbSuiteEndState). A query that fails adds
# nothing and leaves the interfaces unresolved, which already blocks the resets of that boundary.
function Get-AvbSessionManagement {
    param($State, [Parameter(Mandatory = $true)][string]$When, [int]$TimeoutMs = ($script:AvbObserveSeconds * 1000))
    $mi = Get-AvbBaselineManagementBounded -TimeoutMs $TimeoutMs
    $m = Resolve-AvbBaselineManagement -State $State -Interfaces @($mi.Interfaces) -Errors @($mi.Errors)
    if ($null -eq $script:AvbRestorationSession['Management']) { $script:AvbRestorationSession['Management'] = @{} }
    $seen = $script:AvbRestorationSession['Management']
    foreach ($k in @($m.Keys)) { if (-not $seen.ContainsKey([string]$k)) { $seen[[string]$k] = $When } }
    # A remembered PnP instance also by the NET_LUID the driver gives it now.
    if ($State) { foreach ($c in @($State.Clock | Where-Object { $_ })) {
        $ci = [string](Get-AvbHilEntryField $c 'InstanceId'); $cl = [string](Get-AvbHilEntryField $c 'Luid')
        if ($ci -and $cl -and $seen.ContainsKey($ci) -and -not $seen.ContainsKey($cl)) { $seen[$cl] = $seen[$ci] } } }
    return @{ Keys = @($seen.Keys); Unresolved = $m.Unresolved; Stalled = [string]$mi.Stalled }
}

# The conditions of one boundary's recovery decision (Get-AvbRecoveryDecision; 7.6 and P-d): management keys and any
# unresolved management interface (fail-closed), the HIL lock, a live competing operation (quiescence), and whether a
# timed-out test tree ended.
function Get-AvbBaselineConditions {
    param($State, [hashtable]$HostState = @{})
    $m = Get-AvbSessionManagement -State $State -When 'a boundary'
    $cond = @{ ManagementKeys = @($m.Keys); LockHeld = [bool](Test-AvbHilLockStillOwned).Ok }
    if ($m.Unresolved) { $cond.ManagementUnresolved = $m.Unresolved }
    if ($m.Stalled) { $cond.Stalled = "the management observation did not return: $($m.Stalled)" }   # the session stop (Invoke-AvbBaselineRestoration)
    $live = Get-AvbHilLiveConflict
    # The earlier suites' processes (Restore-AvbRestorationMemory): not shown to have ended - no reset, like a live operation.
    $live = (@($live, [string]$script:AvbRestorationSession['Quiescence']) | Where-Object { $_ }) -join '; '
    if ($live) { $cond.LiveOperation = $live }
    if ($HostState.ContainsKey('TreeEnded')) { $cond.TreeEnded = $HostState.TreeEnded }
    return $cond
}

# One bounded reset of one adapter (reset rule Q12; design 7.5, 7.8; WP3 step 4): ONLY through the tested sequence
# Invoke-AvbAdapterResetSequence (AvbTestReport.ps1, TC-ISOLATION-03-RESET) - identity (a fresh observation: the name still names
# the same PnP instance) and the HIL lock before anything is sent, disable then enable recorded apart (the enable always
# sent), one settle bound. The admin change is the bounded helper of the #510 deployment (Invoke-AvbAdapterAdminChange, the
# only code that may contain the adapter cmdlets), each change bounded by AvbResetAdminSeconds; settle AvbResetSettleSeconds.
# In the sandbox the admin change is an edit of the sandbox state file: no adapter is administered.
function Set-AvbSandboxAdapterAdmin {
    param([string]$Name, [bool]$Enabled)
    $sf = $env:AVB_TEST_ADAPTER_STATE_FILE
    $j = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json
    $sa = @($j.adapters | Where-Object { [string]$_.Name -ceq $Name }) | Select-Object -First 1
    if (-not $sa) { return @{ Ok = $false; Settled = $true; Detail = "sandbox: '$Name' not in the state file, nothing changed"; ElapsedMs = 0 } }
    # Assigned as one list: a literal "...Status = '<value>'" here would read as a runner status to TEST-RESULTSJSON-002,
    # which requires every status the executor emits to have a results verdict; these are sandbox PnP/admin values.
    $v = if ($Enabled) { 0, 'OK', 'Up' } else { 22, 'Error', 'Down' }
    $sa.Problem, $sa.PnpStatus, $sa.AdminStatus = $v
    ($j | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $sf -Encoding UTF8
    return @{ Ok = $true; Settled = $true; Detail = "sandbox: state file edited ($(if ($Enabled) { 'problem 0, admin Up' } else { 'problem 22, admin Down' })); no adapter administered"; ElapsedMs = 0 }
}
function Invoke-AvbBaselineAdapterReset {
    param([string]$Key, $Adapter, $State, $Start)
    # Each check before sending: its own observation bound, or what the sequence has left for it (total bound, r5121722983).
    $identity = { param([string]$Name, [int]$LeftMs)
        $s = Invoke-AvbBoundedObservation -TimeoutMs ([Math]::Min($LeftMs, $script:AvbObserveSeconds * 1000))
        if ($s.Stalled) { return @{ Stalled = [string]$s.Stalled } }   # passed on, not a name mismatch (PR #606 review r5121170817)
        if (-not $s.Ok) { return "adapter state not observable: $($s.Error)" }
        $m = @($s.Adapters | Where-Object { $_ -and [string]$_.Name -ceq $Name })
        if ($m.Count -ne 1) { return "$($m.Count) adapters named '$Name'" }
        return [string]($m | Select-Object -First 1).InstanceId }
    $admin = if ($script:IsSandbox) { { param([string]$N, [bool]$E) Set-AvbSandboxAdapterAdmin -Name $N -Enabled $E } }
             else { { param([string]$N, [bool]$E, [int]$Seconds) Invoke-AvbAdapterAdminChange -Name $N -Enabled $E -TimeoutSeconds $Seconds } }
    # P-d again immediately before sending: the current management interfaces, mapped with this observation (operator 2027-01-01).
    $mgmt = { param([int]$LeftMs) Get-AvbSessionManagement -State $State -When 'the check before a reset' -TimeoutMs ([Math]::Min($LeftMs, $script:AvbObserveSeconds * 1000)) }   # bounded (PR #606 review r5121170858)
    # Exclusive ownership directly before sending: no process an earlier test left running (r5122977466), and the lock - read last, it
    # is what the observer's recovery acts under. For a reset a job that cannot be read is a reason not to send.
    $exclusive = { param([int]$LeftMs)   # what is left of the checks' share of the reset's bound
                   $jr = Update-AvbHilLiveOps -TimeoutMs ([Math]::Min($LeftMs, $script:AvbObserveSeconds * 1000))
                   if ($jr.Why) { return @{ Ok = $false; Why = "left-over processes not excluded: $($jr.Why)"; Stalled = $jr.Stalled } }
                   $c = Get-AvbHilLiveConflict -JobRead; if ($c) { return @{ Ok = $false; Why = $c } }
                   Test-AvbHilLockStillOwned }
    return (Invoke-AvbAdapterResetSequence -Key $Key -Adapter $Adapter -State $State -Start $Start -IdentityOf $identity -LockHeld $exclusive -Management $mgmt `
                -AdminChange $admin -Observe { param([int]$TimeoutMs) Invoke-AvbBoundedObservation -TimeoutMs $TimeoutMs } -SettleSeconds $script:AvbResetSettleSeconds -AdminSeconds $script:AvbResetAdminSeconds -TotalSeconds $script:AvbResetTotalSeconds)
}

# Whether the driver service runs (B11): $true/$false; $null in the sandbox, which has no service (B11: not observed).
function Get-AvbBaselineServiceState {
    if ($script:IsSandbox) { return $null }
    $svc = Get-Service -Name 'IntelAvbFilter' -ErrorAction SilentlyContinue
    return [bool]($svc -and $svc.Status -eq 'Running')
}

# Attribution (operator 2026-12-31): after a reset attempt, the independent observation becomes the comparison reference of
# the next invocation's post-test check, so a runner intervention is never a later test's cleanup failure; the session
# start record is never changed. Without a usable observation after the attempt, one fresh observation is taken; if the
# state is still not observable, it becomes the reference with its reason, and the next check is NOT_VERIFIED - never a
# failure attributed to the next test. Without an attempt the reference stays as the post-test check left it.
# The fresh observation is journaled in the boundary's report (PR #606 review r5121170830): a baseline-final marked handover (the
# next comparison reference; incomplete when the boundary failed after a reset; classificationError when it could not be
# classified), and when it does not return it stops every further reset of the session (Session Unsettled) - for later suites
# through its stalled field. After a final observation that itself did not return, no second one is started: its worker is still
# outstanding and its stall is already recorded.
function Set-AvbBaselineReferenceAfterRestoration {
    param($Result, [string]$Display, $Report = $null, [hashtable]$Session = $null, [scriptblock]$Classify = $null, [string]$Incomplete = '')
    if (@($Result.Attempts).Count -eq 0) { return }
    $ref = $Result.FinalState
    $finalStall = if ($ref -is [System.Collections.IDictionary]) { [string]$ref['Stalled'] } elseif ($ref -and $ref.PSObject.Properties['Stalled']) { [string]$ref.Stalled } else { '' }
    if (-not ($ref -and $ref.Ok) -and -not $finalStall) {
        $ref = Invoke-AvbBoundedObservation -TimeoutMs ($script:AvbObserveSeconds * 1000)
        $stl = [string]$ref.Stalled
        if ($stl -and $Session -and -not $Session['Unsettled']) { $Session['Unsettled'] = "the handover observation after ${Display} did not return: $stl; no further reset in this session" }
        if ($Report) {
            try {
                $x = [ordered]@{ handover = "comparison reference for the next invocation after the runner's reset after ${Display}: $(if ($Incomplete) { $Incomplete } else { 'the final observation was not usable' })" }
                if ($stl) { $x.stalled = $stl }
                if ($Incomplete) { $x.incomplete = $Incomplete }
                $preds = $null
                try { $preds = @(& $Classify $ref) } catch { $x.classificationError = ($_.Exception.Message -replace '\s+', ' ').Trim() }
                if ($x.Contains('classificationError')) { $f = [ordered]@{ predicates = @() }; foreach ($k in @($x.Keys)) { $f[$k] = $x[$k] }; Write-AvbObservation $Report 'baseline-final' $f }
                else { Write-AvbBaselinePredicates -Report $Report -Kind 'baseline-final' -Predicates $preds -Extra $x }
            } catch { Write-Host "  [BASELINE:ERROR] handover record after ${Display} not written --- $(($_.Exception.Message -replace '\s+', ' ').Trim())" -ForegroundColor Red }
        }
    }
    $script:HilBaseline = $ref
    if (-not $ref.Ok) { Set-HilBaselineMissing "adapter state not observable after the runner's reset after ${Display}: $($ref.Error)" }
}

# The restoration boundary of one hardware invocation (WP3 step 4, #593; design 7.4, 7.5, 8; reset rule Q12 revised
# 2026-12-31, P-a to P-e, option A): after the test process has ended and the existing post-test check, Invoke-AvbBaselineRestoration
# observes (adapters, driver entries, two PHC samples, TAS_QUERY_HW where the capability names it), classifies B1-B12 against
# the original session start (or, without a session record, this suite's start), decides, performs at most one bounded reset per
# target adapter (Invoke-AvbBaselineAdapterReset) and observes again independently. Records into the test's journal (origin
# baseline). Attribution (operator 2026-12-31): after a reset attempt the independent observation becomes the comparison
# reference of the next invocation's post-test check ($script:HilBaseline), so a runner intervention is never a later test's
# cleanup failure; the session start record is never changed. Nothing here changes a verdict, an exit code, the JUnit or the
# dispatch of the next test; a failure of this step is named on the console and leaves the records missing (visible).
function Invoke-AvbBaselineBoundary {
    param([string]$Display, [bool]$TimedOut)
    if (-not $journalFile) { return }
    # A reset sent here changes the hardware whatever happens after it: if the boundary then fails before the reference is handed
    # over, the finally below observes anew and hands that over, so the next test is never judged against the state before the
    # runner's intervention (PR #606 review r5116041574).
    $blFlags = @{ ResetSent = $false; HandedOver = $false; Error = '' }
    try {
        $blHost = @{}
        $treeWhy = ''; $blSurv = @()
        # Quiescence of the test's processes (design 7.6; PR #606 reviews r5116041401, r5118331111): the processes of the runner's
        # job started since the test started, whatever their parent chain (a worker of an exited launcher included), after a
        # normal exit and after a timeout's termination alike. Nothing is killed here. A survivor = the tree has not ended (B11),
        # and a live operation for later items and, through the posttest record, later suites. Ownership not established, or the
        # job not readable: quiescence is unknown (B11 not observed) and blocks the reset as a live operation, with the reason.
        $termOk = if ($TimedOut) { [bool]($script:AvbItem -and $script:AvbItem.Termination -and $script:AvbItem.Termination.Ok) } else { $true }
        $runV = Get-Variable -Name run -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        $itemStart = if ($script:AvbItem -and $script:AvbItem.StartedUtc) { [datetime]::Parse([string]$script:AvbItem.StartedUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } else { $null }
        $own = if ($runV -and $runV.PSObject.Properties['Ownership']) { $runV.Ownership } else { $null }
        if ($runV -and $runV.ProcessId -and $itemStart) {
            if (-not ($own -and $own.Ok)) {
                $treeWhy = "the processes of $Display are not owned by the runner: $(if ($own) { $own.Detail } else { 'no ownership record' }); quiescence not established"
            }
            else {
                $tq = Get-AvbOwnedSurvivors -NotBefore $itemStart -RootPid ([int]$runV.ProcessId)
                if (-not $tq.Ok) { $treeWhy = "the process tree of $Display is not observable after its end: $($tq.Error)" }
                else {
                    # Attribution (operator 2027-01-02): a process is this test's only when its parent chain reaches the test's process.
                    # One started during the test whose chain is broken (a worker of an exited launcher) is of uncertain invocation: this
                    # test's tree end is not verified - never "did not end" by its creation time alone. One whose chain leads to a
                    # process started before this test is an earlier operation's. All are live operations for every later non-ReadOnly
                    # item and boundary while they run (PR #606 review r5118331011; PID + start time, re-checked by Get-AvbHilLiveConflict),
                    # an earlier operation's only if not tracked already, and carried to later suites in the posttest (r5118434306).
                    $how = if ($TimedOut) { 'terminated' } else { 'exited' }
                    $ear = @($tq.Earlier | Where-Object { $e = $_; -not @($script:HilLiveOps | Where-Object { $_ -and [int]$_.pid -eq [int]$e.pid -and [string]$_.startTimeUtc -ceq [string]$e.startTimeUtc }).Count })
                    $addLive = { param($E, [string]$Origin) $script:HilLiveOps += ,([ordered]@{ pid = [int]$E.pid; name = [string]$E.name; startTimeUtc = [string]$E.startTimeUtc; notAfterUtc = ''; origin = $Origin }) }
                    foreach ($e in @($tq.Procs)) { & $addLive $e "$Display ($how, process left running)" }
                    foreach ($e in @($tq.Uncertain)) { & $addLive $e "a process of uncertain invocation, started during $Display (its parent chain is not traceable to it)" }
                    foreach ($e in $ear) { & $addLive $e "a process of an earlier operation, started before $Display or by a process started before it" }
                    $blSurv = @(@($tq.Procs) + @($tq.Uncertain) + $ear)
                    if (@($tq.Procs).Count) { $blHost.TreeEnded = $false; $treeWhy = "processes started by $Display still run after its $(if ($TimedOut) { 'termination' } else { 'exit' }): $(@($tq.Names) -join ', ')" }
                    elseif (@($tq.Uncertain).Count) { $treeWhy = "processes started during $Display are not traceable to it (parent chain broken): $(@($tq.Uncertain | ForEach-Object { "$($_.name) pid $($_.pid)" }) -join ', '); its tree end is not verified" }
                    else { $blHost.TreeEnded = $termOk }
                }
            }
        }
        elseif ($TimedOut) { $blHost.TreeEnded = $termOk }
        if ($treeWhy -and -not $blHost.ContainsKey('TreeEnded')) { $blHost.TreeWhy = $treeWhy }   # B11 names why the tree end is not verified
        $sv = Get-AvbBaselineServiceState; if ($null -ne $sv) { $blHost.ServiceRunning = $sv }
        $useSession = $script:HilSession -and $script:HilSession.baseline
        $blStart = if ($useSession) { $script:HilSession.baseline } else { $script:AvbBaselineSuiteStart }
        $startRef = if ($useSession) { "session $($script:HilSession.sessionId)" } elseif ($blStart) { "suite start ($Suite/$Configuration)" } else { 'none' }
        $blSsot = Get-AvbHilBaselineSsot
        # Real hardware only: the bounded adapter administration of the #510 deployment (Invoke-AvbAdapterAdminChange), loaded
        # into this function's scope, so the reset sequence called from here sees it. The sandbox administers no adapter and the
        # test fixtures copy only the runner's libraries. Management (P-d, fail-closed), lock and live operation: Get-AvbBaselineConditions.
        if (-not $script:IsSandbox) { . (Join-Path $PSScriptRoot 'DriverDeploy.ps1') }
        $cond = Get-AvbBaselineConditions -State $script:HilBaseline -HostState $blHost
        $blStalls = @($script:AvbRunnerStalls)   # of the runner's observations since the last record: into this posttest (r5121722874)
        if ($blStalls.Count) { $cond.Stalled = (@($(if ($cond.ContainsKey('Stalled')) { $cond.Stalled })) + $blStalls | Where-Object { $_ }) -join '; ' }
        if ($treeWhy) { $cond.LiveOperation = (@($(if ($cond.ContainsKey('LiveOperation')) { $cond.LiveOperation }), $treeWhy) | Where-Object { $_ }) -join '; ' }
        $observe = { Invoke-AvbBoundedObservation -TimeoutMs ($script:AvbObserveSeconds * 1000) -PhcReads 2 -Tas }   # bounded (PR #606 review r5116041431)
        # The service state is read again for every classification (posttest, P-b repeat, final; PR #606 review r5120972235):
        # a service that stops or recovers during the restoration shows in the observation that follows it.
        $classify = { param($St) $h = @{} + $blHost; $sv = Get-AvbBaselineServiceState; if ($null -ne $sv) { $h.ServiceRunning = $sv }
                      @(Get-AvbBaselinePredicates -State $St -Start $blStart -Ssot $blSsot -HostState $h) }
        $reset = { param([string]$Key, $Adapter, $State) $blFlags.ResetSent = $true; Invoke-AvbBaselineAdapterReset -Key $Key -Adapter $Adapter -State $State -Start $blStart }
        $bl = New-AvbTestReport -Program $Display -JournalPath $journalFile -Origin 'baseline'
        $res = Invoke-AvbBaselineRestoration -Report $bl -Observe $observe -Classify $classify -Reset $reset -Session $script:AvbRestorationSession `
                   -Conditions $cond -Boundary $Display -Extra ([ordered]@{ boundary = 'invocation'; startReference = $startRef }) -Survivors $blSurv
        if (-not $bl.WriteFailed) { $script:AvbRunnerStalls = @($script:AvbRunnerStalls | Select-Object -Skip $blStalls.Count) }
        Set-AvbBaselineReferenceAfterRestoration -Result $res -Display $Display -Report $bl -Session $script:AvbRestorationSession -Classify $classify; $blFlags.HandedOver = $true
        Update-AvbInvocationReport -JournalPath $journalFile
        $req = @($res.Final | Where-Object { $_.required -cne 'NO' })
        $cnt = { param([string]$S) @($req | Where-Object { $_.state -ceq $S }).Count }
        $causes = (@($req | Where-Object { $_.state -ceq 'NOT_VERIFIED' } | Group-Object { $_.cause } | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', ')
        $dec = $res.Decision
        Write-Host ("  [BASELINE] after {0}: decision {1}, {2} reset attempt(s); final: {3} required predicates: {4} healthy, {5} unhealthy, {6} not verified ({7}); start {8}" -f `
                    $Display, $dec.Decision, @($res.Attempts).Count, $req.Count, (& $cnt 'HEALTHY'), (& $cnt 'UNHEALTHY'), (& $cnt 'NOT_VERIFIED'), $causes, $startRef) -ForegroundColor DarkCyan
        if ($dec.Decision -cne 'NOT_REQUIRED') { Write-Host "  [BASELINE:DECISION] $($dec.Decision): $($dec.Reason)" -ForegroundColor Yellow }
        if ($res.Stopped) { Write-Host "  [BASELINE:RESTORATION_STOPPED] $($res.Stopped)" -ForegroundColor Yellow }
        foreach ($k in 'ManagementUnresolved', 'LiveOperation') { if ($cond.ContainsKey($k) -and $cond[$k]) { Write-Host "  [BASELINE:BLOCK] ${k}: $($cond[$k])" -ForegroundColor Yellow } }
        foreach ($at in @($res.Attempts)) { Write-Host ("  [BASELINE:RESET] {0}: ok={1} settled={2} {3}" -f $at.Key, $at.Ok, $at.Settled, $at.Detail) -ForegroundColor $(if ($at.Ok -and $at.Settled) { 'DarkCyan' } else { 'Red' }) }
        foreach ($e in @($req | Where-Object { $_.state -ceq 'UNHEALTHY' })) { Write-Host "  [BASELINE:UNHEALTHY] $($e.id)@$(Get-AvbBaselineKey $e) --- $($e.observed)" -ForegroundColor Yellow }
    } catch {
        $blFlags.Error = ($_.Exception.Message -replace '\s+', ' ').Trim()
        Write-Host ("  [BASELINE:ERROR] after {0}: baseline boundary not completed --- {1}" -f $Display, $blFlags.Error) -ForegroundColor Red
    } finally {
        if ($blFlags.ResetSent -and -not $blFlags.HandedOver) {
            try { Set-AvbBaselineReferenceAfterRestoration -Result ([pscustomobject]@{ Attempts = @(@{ Key = 'boundary failed after a reset' }); FinalState = $null }) -Display $Display `
                      -Report $bl -Session $script:AvbRestorationSession -Classify $classify -Incomplete "the boundary failed after a reset: $($blFlags.Error)" }
            catch { Set-HilBaselineMissing "adapter state not observable after the runner's reset after ${Display}: $($_.Exception.Message)" }
        }
    }
}

# The canonical report of the current invocation (#592): its journal with the records of the test and of this executor,
# or LEGACY_TEXT from the console lines when the test wrote none.  A collector error never changes the run: it is named on
# the console and kept as an invocation that cannot pass (state REPORT_ERROR, the error as evidence problem).
function Add-AvbInvocationReport {
    param([string]$Display, [int]$ProcessId, [string[]]$ConsoleLines = @(), [string]$Entry = $TestName)
    if ($journalFile) { $script:AvbInvocationReportArgs[$journalFile] = @{ Display = $Display; ProcessId = $ProcessId; ConsoleLines = $ConsoleLines; Entry = $Entry } }
    $script:AvbInvocationReports += New-AvbInvocationReportEntry -Display $Display -ProcessId $ProcessId -ConsoleLines $ConsoleLines -Entry $Entry -Journal $journalFile
}

# The report entry of one invocation from its journal (Add-AvbInvocationReport, Update-AvbInvocationReport).
function New-AvbInvocationReportEntry {
    param([string]$Display, [int]$ProcessId, [string[]]$ConsoleLines = @(), [string]$Entry, [string]$Journal)
    $journalFile = $Journal
    $map = if ($script:HilBaseline -and $script:HilBaseline.InstancesByLuid) { $script:HilBaseline.InstancesByLuid } else { @{} }
    # The Registry's case -> TEST issue map of this entry (design 9.1, #585 interface part); none for an unregistered entry.
    $ri = if ($script:SuiteSelection -and $Entry) { $script:SuiteSelection.Index[$Entry] } else { $null }
    $issues = if ($ri) { $ri['TestCases'] } else { $null }
    try {
        $r = Get-AvbInvocationReport -Entry $Entry -JournalPath $journalFile -ProcessId $ProcessId -RunnerProcessId $PID -ConsoleLines $ConsoleLines -AdapterInstances $map -TestCaseIssues $issues
    } catch {
        $why = ($_.Exception.Message -replace '\s+', ' ').Trim()
        Write-Fail "$Display report could not be built from $journalFile --- $why"
        $r = [pscustomobject]@{ Entry = $Entry; Program = $Display; Model = 'REPORT_ERROR'; Outcome = 'ERROR'
                                Process = [pscustomobject]@{ state = 'REPORT_ERROR'; exitCode = $null; treeEnded = $null; budgetExceeded = $null }
                                Cases = @(); NotRun = @(); Init = $null; Cleanup = $null; Observations = @(); Problems = @("report error: $why"); EvidenceComplete = $false; Journal = $journalFile }
    }
    return $r
}

# Builds the report entry of an invocation again from its journal, after the executor wrote a later record into it: the
# session-end hardware observation goes into the journal of the last test that started (operator decision 2026-12-25), after
# that test's entry was built.  The report and the journal then agree (#592 W1; HIL 51910632328 showed start,end in the
# journal and only start in the report).  Same inputs as the first build; a journal without one is left as it is.
function Update-AvbInvocationReport {
    param([string]$JournalPath)
    if (-not $JournalPath -or -not $script:AvbInvocationReportArgs.ContainsKey($JournalPath)) { return }
    $a = $script:AvbInvocationReportArgs[$JournalPath]
    for ($i = $script:AvbInvocationReports.Count - 1; $i -ge 0; $i--) {
        if ($script:AvbInvocationReports[$i].Journal -eq $JournalPath) {
            $script:AvbInvocationReports[$i] = New-AvbInvocationReportEntry -Display $a.Display -ProcessId $a.ProcessId -ConsoleLines $a.ConsoleLines -Entry $a.Entry -Journal $JournalPath
            return
        }
    }
}

# The results document after each work item (#592): overall IN_PROGRESS and exitCode null until Complete-AvbRun writes the
# final document, so a run that is ended early leaves every finished invocation behind and can never read as PASSED.  A
# failed save is named; the final write decides the run (Complete-AvbRun).
function Save-AvbRunProgress {
    param([System.Collections.IDictionary]$InFlight = $null)
    if (-not $script:ResultsJsonPath) { return }
    try { $null = Write-AvbResultsJson -ExitCode $null -Overall 'IN_PROGRESS' -InFlight $InFlight }
    catch { Write-Fail "results JSON (in progress) could not be written: $($_.Exception.Message)" }
}

# The JUnit XML report of this run (tools/test/Convert-Logs-To-JUnit.ps1): at the end of a run (Complete-AvbTestRun, which saves
# the results document first: -SaveProgress) and after an interruption (Complete-AvbInterruptedRun, from the INTERRUPTED
# document just written), so an interrupted process and the invocations not started are visible in JUnit too (#592 D1).
function Write-AvbRunJUnit {
    param([switch]$SaveProgress)
    $script:junitScript = Join-Path $scriptDir 'Convert-Logs-To-JUnit.ps1'
    if (Test-Path $junitScript) {
        $script:runDateStr = Get-Date -Format 'yyyyMMdd'
        $script:junitOut   = Join-Path $logsDir "junit-${Suite}-${Configuration}-${runDateStr}.xml"
        Write-Host ""
        Write-Step "Generating JUnit XML report..."
        # Exactly the logs of THIS run's records (never every same-date log of the logs directory) and the run identity the
        # results document records, so every JUnit is attributable to one run, configuration, suite, revision and driver.
        $script:runLogs = @($script:AvbResultRecords | ForEach-Object { $_.logPath } | Where-Object { $_ } | Sort-Object -Unique)
        $script:srcId = $script:SourceIdentity
        $script:runIdentity = [ordered]@{
            run_started_utc = $script:AvbRunStartedUtc; host = $env:COMPUTERNAME
            source_revision = $(if ($srcId) { $srcId.Revision } else { '' }); source_digest = $(if ($srcId) { $srcId.Digest } else { '' })
            source_dirty = $(if ($srcId) { [string]$srcId.Dirty } else { '' })
            evidence_class = (Get-AvbEvidenceClass -UnderGitHubActions $script:UnderGitHubActions -IsSandbox $script:IsSandbox -LocalDiagnostic ([bool]$LocalDiagnostic) -Source $srcId)
            provenance_enforced = [string](-not $LocalDiagnostic)
            driver_sha256 = [string]$env:HIL_DRIVER_SHA256; github_run = $(if ($script:UnderGitHubActions) { "$env:GITHUB_RUN_ID/$env:GITHUB_RUN_ATTEMPT" } else { '' })
            results_json = [string]$script:ResultsJsonPath
        }
        $script:junitArgs = @{ LogsDir = $logsDir; RunDate = $runDateStr; OutputFile = $junitOut
                        Configuration = $Configuration; SuiteName = $Suite; LogFiles = $runLogs; RunIdentity = $runIdentity }
        if ($IsOptionalVerification) { $junitArgs.OptionalVerification = $true }
        # The canonical report of this run is the converter's authority (#592 D1): the document saved now holds every
        # invocation and record, including the end-of-suite checks above (still IN_PROGRESS; Complete-AvbRun finalizes it).
        if ($script:ResultsJsonPath) {
            if ($SaveProgress) { Save-AvbRunProgress }
            if (Test-Path -LiteralPath $script:ResultsJsonPath) { $junitArgs.ResultsJson = $script:ResultsJsonPath }
        }
        Reset-AvbExitCode
        & $junitScript @junitArgs -ErrorAction SilentlyContinue
        if (-not (Test-AvbExitSuccess (Get-AvbExitCode))) {
            Write-Note "JUnit conversion returned non-zero (failures or execution errors in the report, or no logs yet)"
        }
        if (Test-Path $junitOut) {
            Write-Ok "JUnit XML: $junitOut"
            if ($ExportGitHubEnv) {
                "JUNIT_XML=$junitOut" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
            }
        }
    }
}

# What the next suite of this session must know and only this runner can read (7.6; PR #606 review r5121722943), added to the
# suite-end hardware record: the processes still in this runner's job - the job ends with the runner, so this is the last census of
# it - and the runner's observations that did not return since the last boundary. ok = true only for an empty job, and only if this
# suite had itself found its predecessors quiescent. Nothing is killed.
function Add-AvbSuiteEndState {
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Fields)
    $q = Get-AvbOwnedSurvivors -NotBefore ([datetime]::MinValue) -RootPid $PID
    $run = @(if ($q.Ok) { @($q.Procs) + @($q.Uncertain) + @($q.Earlier) | Where-Object { $_ } })
    $why = @($(if (-not $q.Ok) { "the runner's job at the suite end: $($q.Error)" } elseif ($run.Count) { "still running at the suite end: $(@($run | ForEach-Object { "$($_.name) pid $($_.pid)" }) -join ', ')" }),
             [string]$script:AvbRestorationSession['Quiescence'] | Where-Object { $_ })
    if ($script:HilSession -and $script:HilSession.sessionId) { $Fields.startReference = "session $($script:HilSession.sessionId)" }
    $Fields.quiescence = [ordered]@{ ok = ($why.Count -eq 0); detail = $(if ($why.Count) { $why -join '; ' } else { "no process left in the runner's job" }); running = $run }
    $mg = $script:AvbRestorationSession['Management']
    if ($mg -and $mg.Count) { $Fields.management = @(foreach ($k in @($mg.Keys | Sort-Object)) { [ordered]@{ key = $k; seen = $mg[$k] } }) }
    if (@($script:AvbRunnerStalls).Count) { $Fields.stalled = @($script:AvbRunnerStalls) -join '; ' }
    return $Fields
}

function Complete-AvbTestRun {

    $script:AvbItem = $null

    # End of suite: compare with the ORIGINAL session baseline (detects changes that escaped per-test cleanup).
    $script:endState = $null
    if ($IsHardwareSuite -and $HilSession) {
        $script:endState = Get-AvbRunnerHilState -What 'observation at the suite end'
        $script:cmpE = Compare-AvbHilState $HilSession.baseline $endState
        Invoke-HilSessionCheck -Cmp $cmpE -Phase 'end' -Last $endState
    }
    # The present hardware at the end (#444 AC6, #592 F3): the session-end read when there was one, else one read of its own.
    if ($script:HwObsStart) { $script:HwObsEnd = ConvertTo-AvbHardwareObservation -State $(if ($script:endState) { $script:endState } else { Get-AvbRunnerHilState -What 'observation at the suite end' }) -Phase 'end' }
    # The session-end observation also in the journal of the last test that started (operator decision 2026-12-25), so it
    # survives a failed finalization once taken.  It is a record of the whole run, not of that test, and changes no result.
    if ($script:HwObsEnd -and $script:LastRunExecReport) {
        Write-AvbObservation -Report $script:LastRunExecReport -Kind 'hardware' -Fields (Add-AvbSuiteEndState -Fields $script:HwObsEnd)
        Update-AvbInvocationReport -JournalPath $script:LastRunExecReport.Journal
    }

    # ===========================
    # Summary
    # ===========================
    Write-Host @"

================================================================
  $($script:ProducerSummary) -- $Suite suite ($Configuration)
================================================================
"@ -ForegroundColor Cyan

    $results | Format-Table -AutoSize

    # Rows counted as failed although no process was started (blocked, missing artifact, runner infrastructure): reported as
    # NOT STARTED, never as executed functional failures.  Counts, overall verdict and exit code are unchanged by this split.
    $script:runExecuted   = @($AvbResultRecords | Where-Object { $_.executed }).Count
    $script:runNotStarted = @($AvbResultRecords | Where-Object { -not $_.executed -and -not $_.check -and $_.verdict -notin @('SKIPPED', 'COVERAGE-GAP', 'NOT_APPLICABLE') }).Count
    Write-Host "  Passed : $passedTests" -ForegroundColor Green
    Write-Host "  Failed : $failedTests$(if ($runNotStarted -gt 0) { " (of which NOT STARTED: $runNotStarted)" })" -ForegroundColor $(if ($failedTests -gt 0) { "Red" } else { "Green" })
    Write-Host "  Incomplete (SKIP_NOT_IMPLEMENTED): $incompleteTests" -ForegroundColor $(if ($incompleteTests -gt 0) { "Red" } else { "Green" })
    Write-Host "  Skipped: $skippedTests" -ForegroundColor DarkGray
    if ($notApplicableTests -gt 0) { Write-Host "  Not applicable ($ExecutionContext execution context, NOT executed, no coverage): $notApplicableTests" -ForegroundColor DarkGray }
    if ($coverageGapTests -gt 0) {
        Write-Host "  Coverage gaps (required, NOT executed): $coverageGapTests" -ForegroundColor Red
    }
    Write-Host "  Total  : $totalTests ($runExecuted executed, $runNotStarted not started)" -ForegroundColor Cyan
    Write-Host ""

    Write-AvbRunJUnit -SaveProgress

    $script:ov = Get-AvbRunOverall -IsHardwareSuite $IsHardwareSuite -Passed $passedTests -Failed $failedTests -Incomplete $incompleteTests -CoverageGaps $coverageGapTests
    if ($failedTests - $runNotStarted -gt 0) { Write-Fail "OVERALL: $($failedTests - $runNotStarted) test(s) FAILED" }
    if ($runNotStarted -gt 0)    { Write-Fail "OVERALL: $runNotStarted item(s) NOT STARTED (blocked / missing artifact / runner infrastructure) --- no functional result" }
    if ($incompleteTests -gt 0)  { Write-Fail "OVERALL: $incompleteTests test(s) INCOMPLETE (SKIP_NOT_IMPLEMENTED on mandatory verification)" }
    if ($coverageGapTests -gt 0) { Write-Fail "OVERALL: $coverageGapTests required test(s) NOT EXECUTED (coverage gap) --- $Suite is INCOMPLETE" }
    switch ($ov.Overall) {
        'NOT_VERIFIED' { Write-Fail "OVERALL: no hardware test PASSED in $Suite --- this is not hardware verification" }
        'NO_TESTS'     { Write-Note "No tests ran (all skipped -- check that Build-Tests.ps1 ran first)" }
        'PASSED'       { Write-Ok "OVERALL: All $passedTests test(s) PASSED" }
    }
    Complete-AvbRun -Code $ov.Code -Overall $ov.Overall
}

# A run that ended before its last work item (item 6, operator order 2026-12-22): Ctrl+C (pipeline stop) or a runner error.
# Only what was observed is written: the running invocation gets the process record INTERRUPTED (its pid and whether it
# was still alive; the runner does not end it) and its report; one that had not started yet, and every later work item, is
# NOT_DISPATCHED RUN_INTERRUPTED; the document is saved overall INTERRUPTED, exit code 1.  Lock and run marker stay as
# before (the test process may still run).  An abrupt kill reaches none of this: the IN_PROGRESS document names the
# running invocation (report.inFlight) and its journal has no process record.
function Complete-AvbInterruptedRun {
    param([string]$Why, [object[]]$Remaining = @())
    try {
        $it = $script:AvbItem; $running = ''
        if ($it -and $it.JournalPath -and -not $it.Reported) {
            $running = $it.Entry
            if ($it.Executed) {
                $tp = $it.ProcessRef; $tpid = $null; $alive = $null
                if ($tp) { $tpid = $tp.Id; try { $alive = -not $tp.HasExited } catch { } }
                if (-not $it.ProcessRecorded) {
                    Write-AvbObservation -Report $script:execReport -Kind 'process' -Fields ([ordered]@{ state = 'INTERRUPTED'; exitCode = $null; treeEnded = $null; budgetExceeded = $null
                                                                                                       processId = $tpid; aliveAtInterruption = $alive; reason = $Why })
                }
                Add-AvbInvocationReport -Entry $it.Entry -Display $exeName -ProcessId $(if ($tpid) { $tpid } else { 0 })
            } else {
                Write-AvbObservation -Report $script:execReport -Kind 'dispatch' -Fields ([ordered]@{ state = 'NOT_DISPATCHED'; entry = $it.Entry; disposition = 'RUN_INTERRUPTED'; reason = $Why })
                Write-AvbSessionHardwareRecord -Report $script:execReport
                Add-AvbInvocationReport -Entry $it.Entry -Display $exeName -ProcessId 0
            }
            $it.Reported = $true
            Write-Host "  [INTERRUPTED] $running --- $Why$(if ($alive) { "; test process $tpid still running" })" -ForegroundColor Red
        }
        $reason = '{0}{1}; not started' -f $Why, $(if ($running) { " while $running ran" } else { '' })
        foreach ($w in @($Remaining)) { $null = Invoke-AvbTestWorkItem -WorkItem $w -NotDispatched 'RUN_INTERRUPTED' -NotDispatchedReason $reason }
        $script:AvbRunExitCode = 1; $script:AvbRunOverall = 'INTERRUPTED'
        if ($script:ResultsJsonPath) { $null = Write-AvbResultsJson -ExitCode 1 -Overall 'INTERRUPTED' }
        Write-AvbRunJUnit
        Write-Host "[FAIL] OVERALL: INTERRUPTED --- $Why; results document: $($script:ResultsJsonPath)" -ForegroundColor Red
    } catch {
        try { Write-Host "[FAIL] the interrupted run could not be recorded completely: $($_.Exception.Message)" -ForegroundColor Red } catch { }
    }
}

# State of the current run for its entry point: ExitCode ($null while the run goes on; set by an early stop of
# Start-AvbTestRun or by Complete-AvbTestRun), the work items, the -FailFast stop and the results document.
function Get-AvbTestRunOutcome {
    return [pscustomobject]@{ ExitCode = $script:AvbRunExitCode; Overall = $script:AvbRunOverall; WorkItems = @($script:WorkItems)
                              FailFastStop = [bool]$script:AvbFailFastStop; ResultsJson = $script:ResultsJsonPath }
}

# One whole run for an entry point (tools/test/Run-Tests-CI.ps1, tools/test/Run-Tests.ps1): Start-AvbTestRun, every work item
# in order (a -FailFast stop ends the loop), Complete-AvbTestRun.  Returns Get-AvbTestRunOutcome; the exit code is set by an
# early stop or by the completion.  Each run needs its own instance of this library (run state is script scope).
function Invoke-AvbTestRun {
    param([Parameter(Mandatory)][hashtable]$Options)
    Start-AvbTestRun -Options $Options | Out-Host   # console output of the run (transcribed), never part of the outcome
    if ($null -eq $script:AvbRunExitCode) {
        # After a -FailFast stop every remaining work item is recorded NOT_DISPATCHED RUN_STOPPED, never started (D2).  A run
        # that ends otherwise - Ctrl+C (pipeline stop) or a runner error - is reported INTERRUPTED (item 6,
        # Complete-AvbInterruptedRun) and the error, if any, propagates as before.
        $stoppedAfter = ''; $done = 0; $finished = $false
        $why = 'the run was stopped (Ctrl+C or pipeline stop)'
        try {
            foreach ($workItem in @($script:WorkItems)) {
                $script:AvbItem = $null
                if ($stoppedAfter) { Invoke-AvbTestWorkItem -WorkItem $workItem -NotDispatched 'RUN_STOPPED' -NotDispatchedReason "-FailFast: the run stopped after $stoppedAfter; not started" | Out-Host }
                else { Invoke-AvbTestWorkItem -WorkItem $workItem | Out-Host }
                Save-AvbRunProgress | Out-Host
                if ($script:AvbFailFastStop -and -not $stoppedAfter) { $stoppedAfter = $workItem.Entry + $(if ($workItem.Target) { "@$($workItem.Target)" } else { '' }) }
                $done++
            }
            $finished = $true
        } catch {
            if ($_.Exception -isnot [System.Management.Automation.PipelineStoppedException]) { $why = "runner error: $(($_.Exception.Message -replace '\s+', ' ').Trim())" }
            throw
        } finally {
            if (-not $finished) { Complete-AvbInterruptedRun -Why $why -Remaining @(@($script:WorkItems) | Select-Object -Skip ($done + 1)) }
        }
        Complete-AvbTestRun | Out-Host
    }
    return (Get-AvbTestRunOutcome)
}