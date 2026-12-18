<#
.SYNOPSIS
    TC-DBGVIEW-MARKER-001: harmless probe - does the DebugView capture of this run log the OutputDebugString markers
    of this test process?

.DESCRIPTION
    #486.  tests\integration\registry_diag\Test-DebugLevelVerbosity.ps1 delimits its part of the shared run capture with
    BEGIN / END markers (tools\lib\DbgViewSection.ps1).  Whether the run's DebugView instance logs them is UNVERIFIED:
    .github\skills\DbgView\Start-DbgViewCapture.ps1 starts Dbgview.exe with /f /t /k /l <log> [/a] and -Verb RunAs;
    Win32 capture is not set on the command line, it is whatever DebugView's persisted settings hold.  This probe
    answers the question in the execution context of a test (the child of tools\test\Run-Tests-Elevated.ps1
    -CaptureDbgView, which owns the capture and hands its log over as AVB_DBGVIEW_LOG), with the same functions the
    DebugLevel test uses.  It touches no driver, adapter, registry or service; it writes one evidence file next to the
    run log, and only when the markers are not found.

      - sends BEGIN, one payload line and END (section TC-DBGVIEW-MARKER-001, nonce of this execution);
      - polls the run log for up to MARKER_WAIT_SECONDS for the END marker;
      - PASS     exactly one BEGIN and one END marker of this execution, BEGIN first, the payload between them;
      - FAIL     the section is not found within the wait (counts reported); the bytes appended to the log since
                 BEGIN are saved to <log>.TC-DBGVIEW-MARKER-001.<nonce>.unattributed.log;
      - BLOCKED  no run capture: AVB_DBGVIEW_LOG not set, its log does not exist, or it cannot be read.

    Exit codes: 1 = FAIL or BLOCKED, 0 = PASS.

    Time budget (tests/Registry.json executionPolicy.fixedTimeoutSeconds 60, #486): the only bounded wait is
    MARKER_WAIT_SECONDS (15 s) of polling; the rest is process start, Add-Type of OutputDebugStringW and log reads.  The
    longest path (markers not found: full wait, then the save) took 17.6 s offline on 2026-12-10.

.NOTES
    Traces to:  #486
    Run:        .\tools\test\Run-Tests-Elevated.ps1 -TestName Test-DbgViewMarkerProbe.ps1 -CaptureDbgView
    This file is ASCII: Windows PowerShell 5.1 reads a file without byte order mark in the ANSI code page.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
. (Join-Path $repoRoot 'tools\lib\DbgViewSection.ps1')

$ID = 'TC-DBGVIEW-MARKER-001'
$MARKER_WAIT_SECONDS = 15

function Write-ProbeVerdict {
    param([ValidateSet('PASS', 'FAIL', 'BLOCKED', 'INFO')][string]$Tag, [string]$Message)
    $color = switch ($Tag) { 'PASS' { 'Green' } 'INFO' { 'Cyan' } default { 'Red' } }
    if ($Tag -eq 'INFO') { Write-Host "  [INFO] $Message" -ForegroundColor $color } else { Write-Host "  [$Tag] ${ID}: $Message" -ForegroundColor $color }
}

Write-Host "========================================================================" -ForegroundColor White
Write-Host " Test-DbgViewMarkerProbe.ps1 (#486)" -ForegroundColor White
Write-Host "========================================================================" -ForegroundColor White
$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Write-ProbeVerdict INFO ("process {0}, session {1}, elevated {2}, PowerShell {3}" -f $PID, (Get-Process -Id $PID).SessionId, $elevated, $PSVersionTable.PSVersion)

$log = $env:AVB_DBGVIEW_LOG
if (-not $log) { Write-ProbeVerdict BLOCKED 'no run capture: AVB_DBGVIEW_LOG is not set (run through tools\test\Run-Tests-Elevated.ps1 -CaptureDbgView)'; exit 1 }
if (-not (Test-Path -LiteralPath $log -PathType Leaf)) { Write-ProbeVerdict BLOCKED "run capture log not found: $log (AVB_DBGVIEW_LOG)"; exit 1 }
Write-ProbeVerdict INFO "run capture: $log"

$nonce   = New-AvbDbgMarkerNonce
$from    = Get-AvbDbgLogLength -Path $log
$payload = "AVB-DBGVIEW-PROBE payload nonce=$nonce pid=$PID"
Send-AvbDbgMarker -Text (Get-AvbDbgMarkerText -Kind BEGIN -Section $ID -Nonce $nonce)
Send-AvbDbgMarker -Text $payload
Send-AvbDbgMarker -Text (Get-AvbDbgMarkerText -Kind END -Section $ID -Nonce $nonce)
Write-ProbeVerdict INFO "markers sent: section $ID nonce=$nonce (log length $from bytes before BEGIN)"

$read = $null; $sec = $null
for ($i = 0; $i -le $MARKER_WAIT_SECONDS; $i++) {
    $read = Read-AvbDbgLog -Path $log
    if ($read.Ok) { $sec = Get-AvbDbgSection -Lines $read.Lines -Section $ID -Nonce $nonce; if ($sec.EndCount -gt 0) { break } }
    if ($i -lt $MARKER_WAIT_SECONDS) { Start-Sleep -Seconds 1 }
}
if (-not $read.Ok) { Write-ProbeVerdict BLOCKED $read.Error; exit 1 }

$payloadHits = if ($sec.Attributed) { @($sec.Lines | Where-Object { $_.Contains($payload) }).Count } else { 0 }
if ($sec.Attributed -and $payloadHits -eq 1) {
    Write-ProbeVerdict INFO ("captured BEGIN line {0}: {1}" -f $sec.BeginLine, $read.Lines[$sec.BeginLine - 1])
    Write-ProbeVerdict PASS "the run capture logged the markers and the payload of this process (PID $PID): $($sec.Detail)"
    exit 0
}

$dest  = "$log.$ID.$nonce.unattributed.log"
$saved = Save-AvbDbgLogRange -Path $log -From $from -Destination $dest
$savedText = if ($saved.Ok) { "bytes $($saved.From)..$($saved.From + $saved.Bytes) appended since BEGIN ($(@($saved.Lines).Count) lines) saved to $dest" } else { "the bytes appended since BEGIN could not be saved: $($saved.Error)" }
$what = if ($sec.Attributed) { "$($sec.Detail), but the payload is there $payloadHits time(s) (exactly 1 required)" } else { $sec.Detail }
Write-ProbeVerdict FAIL "the run capture did not log this process's OutputDebugString within $MARKER_WAIT_SECONDS s: $what; $savedText"
exit 1
