param(
    [Parameter(Mandatory=$false)]
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Debug',

    [Parameter(Mandatory=$false)]
    [switch]$Full,

    [Parameter(Mandatory=$false)]
    [string]$TestName,

    [Parameter(Mandatory=$false)]
    [string]$TestExecutable,

    [Parameter(Mandatory=$false)]
    [string]$TestArgs = "",

    [Parameter(Mandatory=$false)]
    [string]$LogFile,

    # Start DebugView kernel capture around the test run and save to a log file.
    # Requires .github\skills\DbgView\DebugView\Dbgview.exe (run tools\setup\Install-DbgView.ps1 once).
    # The test is NOT executed when the capture cannot be confirmed as started (process alive + log file created).
    [Parameter(Mandatory=$false)]
    [switch]$CaptureDbgView,

    # Run -TestName as an entry of this suite of tests/Registry.json (Run-Tests.ps1 -Suite through the shared executor; for
    # the hardware suites HardwareUnit and HardwareIntegration safety class, adapter baseline and post-test state check
    # apply; build provenance is reported, not enforced).  A suite the registry does not declare fails closed in the
    # executor: nothing runs, exit 1 (#486).
    # -TestName is then the entry, e.g. 'test_ptp_phc_stability --case UT-CORR-005' or 'ps1:tests/...'.
    # -Suite without -TestName runs every registered entry of the suite (tools\archive\deprecated\FullSuite.ps1).
    [Parameter(Mandatory=$false)]
    [string]$Suite = '',

    # With -Suite: machine-readable results document of the run (Run-Tests.ps1 -ResultsJson).
    [Parameter(Mandatory=$false)]
    [string]$ResultsJson = '',

    # With -Suite: results documents of earlier suites of the same run (Run-Tests.ps1 -PriorResultsDir), so a halt
    # keeps later Init/Mutating tests BLOCKED as in LocalSuites.ps1 and hil.yml.
    [Parameter(Mandatory=$false)]
    [string]$PriorResultsDir = '',

    # Optional bound for the whole call (Q 2026-12-10).  Not given: the wrapper waits for the end of Run-Tests.ps1 however long
    # the tests run - no registry budget and no computed deadline ends a local run; the operator can still abort it.  Given
    # with a value > 0: one deadline for the call, counted from the start of the elevated child and never restarted between
    # tests; on expiry the child's process tree is terminated and verified and the run is reported as TIMEOUT (exit 1); a
    # requested DbgView capture is still stopped and evaluated.  A value <= 0 sets no deadline (it meant "default" before).
    [Parameter(Mandatory=$false)]
    [int]$TimeoutSeconds = 0
)

# The local test executor for every selection (#486): Run-Tests.ps1.  The CI entry point Run-Tests-CI.ps1 is never used here.
$scriptPath = Join-Path $PSScriptRoot 'Run-Tests.ps1'
$repoRoot   = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $PSScriptRoot '..\lib\NativeExit.ps1')   # Stop-AvbProcessTree: timed-out child + descendants, verified

function ConvertTo-AvbPsLiteral { param([string]$Text) return "'" + $Text.Replace("'", "''") + "'" }

# #458 (Q 2026-11-19): Unsafe execution requires neither attendance nor per-entry permission, so naming an entry creates
# no authorization.  AVB_HIL_AUTHORIZE_UNSAFE is a compatibility variable only: a value the operator set is forwarded
# unchanged (normalized list) and has no dispatch effect; the executor reports that when it sees it.  -TestName and
# -TestArgs are accepted for call compatibility and ignored.
function Get-AvbElevatedAuthorization {
    param([string]$Existing, [string]$TestName, [string]$TestArgs)
    $list = @($Existing -split '[;,]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    return ($list -join ',')
}

# Command for the elevated child: Run-Tests.ps1 for every selection.  Its exit code is captured BEFORE Stop-Transcript: PowerShell
# -Command exits with the value of the last expression, and Stop-Transcript's return value would overwrite it.
# Captured via $global:LASTEXITCODE (reset first; no exit code = failure), then exit explicitly.
function New-AvbElevatedCommand {
    param([string]$Configuration, [string]$TestName, [string]$TestArgs, [string]$TestExecutable, [bool]$Full,
          [string]$LogFile, [string]$Suite, [string]$ResultsJson, [string]$PriorResultsDir = '', [string]$RunTestsScript,
          [string]$AuthorizeUnsafe = '', [string]$DbgViewLog = '')
    $command = if ($LogFile) { "Start-Transcript -Path $(ConvertTo-AvbPsLiteral $LogFile) -Force | Out-Null; " } else { '' }
    $command += "`$_innerCode = 1; `$global:LASTEXITCODE = `$null; "
    # -Verb RunAs builds a new environment.  An operator-set compatibility value is carried across it unchanged; it has no
    # dispatch effect (#458).
    if ($AuthorizeUnsafe) { $command += "`$env:AVB_HIL_AUTHORIZE_UNSAFE = $(ConvertTo-AvbPsLiteral $AuthorizeUnsafe); " }

    # The log of this run's DbgView capture (#486), when one was requested: run context for every test this run starts,
    # the same for every selection.  The wrapper keeps owning the capture (starts, stops and evaluates it).
    if ($DbgViewLog) { $command += "`$env:AVB_DBGVIEW_LOG = $(ConvertTo-AvbPsLiteral $DbgViewLog); " }
    $command += "try { & $(ConvertTo-AvbPsLiteral $RunTestsScript) -Configuration $Configuration"
    if ($Suite) {
        # The registered suite, or its entry -TestName [-TestArgs] as given (no .exe added: the suite resolves it).
        $command += " -Suite $Suite"
        if ($TestName) { $command += " -TestExecutable $(ConvertTo-AvbPsLiteral $TestName)" }
        if ($TestName -and $TestArgs) { $command += " -TestArgs $(ConvertTo-AvbPsLiteral $TestArgs)" }
        if ($ResultsJson) { $command += " -ResultsJson $(ConvertTo-AvbPsLiteral $ResultsJson)" }
        if ($PriorResultsDir) { $command += " -PriorResultsDir $(ConvertTo-AvbPsLiteral $PriorResultsDir)" }
    } else {
        if ($Full) { $command += " -Full" }
        if ($TestName) {
            # PS1 test scripts (e.g. Test-DebugLevelVerbosity) and registered script entries ('ps1:<script> [arguments]', a
            # PowerShell or Python script; #486 Increment 4) are dispatched as given; a program name gets .exe appended if missing.
            $testExe = if ($TestName -match '\.ps1$' -or $TestName.StartsWith('ps1:')) { $TestName } elseif ($TestName -notmatch '\.exe$') { "$TestName.exe" } else { $TestName }
            $command += " -TestExecutable $(ConvertTo-AvbPsLiteral $testExe)"
        }
        if ($TestArgs) { $command += " -TestArgs $(ConvertTo-AvbPsLiteral $TestArgs)" }
        if ($TestExecutable) { $command += " -TestExecutable $(ConvertTo-AvbPsLiteral $TestExecutable)" }
        if ($LogFile) { $command += " -CollectLogs" }   # always collect logs when logging to file
    }
    $command += "; `$_innerCode = `$global:LASTEXITCODE; if (`$null -eq `$_innerCode) { `$_innerCode = 1 } } catch { `$_innerCode = 1 } finally { "
    $command += $(if ($LogFile) { "Stop-Transcript | Out-Null" } else { "`$null" })
    $command += " }; exit `$_innerCode"
    return $command
}

# Capture is confirmed only when the DbgView process is alive AND its log file exists.  @{ Ok; Error }
function Wait-AvbDbgViewStarted {
    param($Process, [string]$LogFile, [int]$TimeoutSeconds = 10)
    if ($null -eq $Process) { return @{ Ok = $false; Error = 'DbgView was not started (start script returned no process; Dbgview.exe missing or launch refused)' } }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        if ($Process.HasExited) { return @{ Ok = $false; Error = "DbgView PID $($Process.Id) exited during start-up (another kernel capture active?)" } }
        if (Test-Path -LiteralPath $LogFile) { return @{ Ok = $true; Error = '' } }
        if ((Get-Date) -ge $deadline) { return @{ Ok = $false; Error = "DbgView PID $($Process.Id) is running but created no log file '$LogFile' within ${TimeoutSeconds}s" } }
        Start-Sleep -Milliseconds 250
    }
}

# After the stop: CAPTURED (non-empty log) | EMPTY | MISSING.  Never claims a capture without a log.
function Get-AvbDbgViewCaptureResult {
    param([string]$LogFile)
    if (-not (Test-Path -LiteralPath $LogFile)) { return @{ Status = 'MISSING'; Bytes = 0 } }
    $bytes = (Get-Item -LiteralPath $LogFile).Length
    return @{ Status = $(if ($bytes -gt 0) { 'CAPTURED' } else { 'EMPTY' }); Bytes = $bytes }
}

# --- Waiting for the elevated child (Q 2026-12-10) --------------------------------------------------------------------
# DeadlineSeconds 0: until Run-Tests.ps1 ends - no time limit (no registry budget, no computed deadline, no report from the
# child); the wait polls in slices, so the operator can still interrupt this window.  DeadlineSeconds > 0 (an explicit
# -TimeoutSeconds): one deadline for the whole call, counted from the start of this wait and never restarted.  @{ Exited }
function Wait-AvbElevatedChild {
    param([System.Diagnostics.Process]$Process, [long]$DeadlineSeconds = 0)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $slice = if ($DeadlineSeconds -le 0) { 5000 } else { [int][Math]::Min(5000, [Math]::Max(1, [double]$DeadlineSeconds * 1000 - $sw.ElapsedMilliseconds)) }
        if ($Process.WaitForExit($slice)) { return @{ Exited = $true } }
        if ($DeadlineSeconds -gt 0 -and $sw.ElapsedMilliseconds -ge [double]$DeadlineSeconds * 1000) { return @{ Exited = $false } }
    }
}
# --- Generated log file names (#486 Increment 4, Q 2026-12-15) -------------------------------------------------------
# The transcript of the elevated child (when no -LogFile is given) and the DbgView capture log of this run: one file name
# directly in the logs directory, whatever name the operator gives.  An explicitly given -LogFile is never derived here.
# Windows file-name rules: the name keeps only word characters, '.' and '-' (every other character becomes '_': ':' '\' '/'
# and the others Windows refuses, and also the PowerShell wildcard characters, since the name reaches -Path parameters);
# it does not end with a dot or a space; its part before the first dot is no reserved device name (CON, PRN, AUX, NUL,
# COM0-9, LPT0-9; '_' is put in front); the stem is shortened so the name stays within 255 characters and the path within
# MAX_PATH (259) - the suffix (the run's timestamp and the extension) is kept whole.  The former rule kept ':' and '\', so
# a registered script entry 'ps1:<script>' named an NTFS stream and the transcript was lost (2026-12-15 10:07/10:08).
# The long form of a directory: each existing component as the file system names it (a search for a component matches its
# 8.3 short name too and returns the long one); components that do not exist yet are kept as given. The MAX_PATH budget
# below is measured on this form, because the transcript writer resolves 8.3 names (#592 F7: a name that fit
# '...\LOCALS~3\w44\LONGNA~1\logs' at 259 characters was 295 long and no transcript was written).
function Get-AvbLongDirectoryForm {
    param([string]$Directory)
    $full = [System.IO.Path]::GetFullPath($Directory)
    if ($full -notmatch '~') { return $full }
    $root = [System.IO.Path]::GetPathRoot($full); $cur = $root.TrimEnd('\')
    foreach ($part in @($full.Substring($root.Length).Split('\') | Where-Object { $_ })) {
        $hit = @(); if (Test-Path -LiteralPath ($cur + '\') -PathType Container) { $hit = @([System.IO.Directory]::GetFileSystemEntries($cur + '\', $part)) }
        $cur = if ($hit.Count -eq 1) { $hit[0].TrimEnd('\') } else { "$cur\$part" }
    }
    return $cur
}
function ConvertTo-AvbLogFileName {
    param([string]$Directory, [string]$Stem, [string]$Suffix)
    $sfx = $Suffix -replace '[^\w.\-]', '_'
    $st  = $Stem -replace '[^\w.\-]', '_'
    $max = [Math]::Min(255, 259 - (Get-AvbLongDirectoryForm $Directory).Length - 1) - $sfx.Length
    if ($max -lt 2) { throw "ConvertTo-AvbLogFileName: the directory '$Directory' leaves no room for the log file name '$Stem$Suffix' within MAX_PATH (259)" }
    if (-not $st) { $st = '_' }
    if ($st.Length -gt $max) { $st = $st.Substring(0, $max) }
    if (((($st + $sfx) -split '\.', 2)[0]) -match '^(?i)(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])$') { $st = '_' + $st.Substring(0, [Math]::Min($st.Length, $max - 1)) }
    return Join-Path $Directory (($st + $sfx).TrimEnd('.', ' '))
}
function Get-AvbElevatedLogFile {
    param([string]$LogsDir, [string]$TestName, [string]$Suite, [string]$Configuration, [bool]$Full, [string]$Timestamp)
    if ($TestName) { return ConvertTo-AvbLogFileName -Directory $LogsDir -Stem $TestName -Suffix "_$Timestamp.log" }
    if ($Suite)    { return ConvertTo-AvbLogFileName -Directory $LogsDir -Stem "${Suite}_$Configuration" -Suffix "_$Timestamp.log" }
    if ($Full)     { return ConvertTo-AvbLogFileName -Directory $LogsDir -Stem 'full_test_suite' -Suffix "_$Timestamp.log" }
    return ''
}
function Get-AvbElevatedDbgViewLog {
    param([string]$LogsDir, [string]$TestName, [string]$Suite, [string]$Configuration, [bool]$Full, [string]$Timestamp)
    $stem = if ($TestName) { "dbgview_$TestName" } elseif ($Suite) { "dbgview_${Suite}_$Configuration" } elseif ($Full) { 'dbgview_full_test_suite' } else { 'dbgview_tests' }
    return ConvertTo-AvbLogFileName -Directory $LogsDir -Stem $stem -Suffix "_$Timestamp.log"
}

# Default log file if not specified - use logs directory
$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$logsDir = Join-Path $repoRoot "logs"
if (-not $LogFile -and ($TestName -or $Full -or $Suite)) {
    if (-not (Test-Path $logsDir)) { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }
    $LogFile = Get-AvbElevatedLogFile -LogsDir $logsDir -TestName $TestName -Suite $Suite -Configuration $Configuration -Full ([bool]$Full) -Timestamp $timestamp
}
# Only a value the operator set is forwarded (compatibility, no dispatch effect, #458); nothing is added for the named entry.
$authorizeUnsafe = Get-AvbElevatedAuthorization -Existing $env:AVB_HIL_AUTHORIZE_UNSAFE -TestName $TestName -TestArgs $TestArgs
# The capture log of this run is named before the child command is built (the child receives it as AVB_DBGVIEW_LOG).
$dbgLog = $null
if ($CaptureDbgView) {
    $dbgLog = Get-AvbElevatedDbgViewLog -LogsDir $logsDir -TestName $TestName -Suite $Suite -Configuration $Configuration -Full ([bool]$Full) -Timestamp $timestamp
}
$command = New-AvbElevatedCommand -Configuration $Configuration -TestName $TestName -TestArgs $TestArgs -TestExecutable $TestExecutable `
               -Full ([bool]$Full) -LogFile $LogFile -Suite $Suite -ResultsJson $ResultsJson -PriorResultsDir $PriorResultsDir -AuthorizeUnsafe $authorizeUnsafe -DbgViewLog $(if ($CaptureDbgView) { $dbgLog } else { '' }) -RunTestsScript $scriptPath
$arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $command)
if ($authorizeUnsafe) { Write-Host "Forwarding AVB_HIL_AUTHORIZE_UNSAFE=$authorizeUnsafe to the elevated runner (compatibility only: no dispatch effect, #458)" -ForegroundColor Cyan }

if ($LogFile) {
    Write-Host "Output will be logged to: $LogFile" -ForegroundColor Cyan
}
# Deadline (Q 2026-12-10): only an explicitly given -TimeoutSeconds > 0 bounds the call; otherwise the wrapper waits for the end.
$deadlineSeconds = if ($PSBoundParameters.ContainsKey('TimeoutSeconds') -and $TimeoutSeconds -gt 0) { [long]$TimeoutSeconds } else { [long]0 }
if ($deadlineSeconds -gt 0) {
    Write-Host "Deadline: $deadlineSeconds s for the whole call (explicit -TimeoutSeconds): on expiry the elevated process tree is terminated and the run is reported as TIMEOUT" -ForegroundColor Cyan
} elseif ($PSBoundParameters.ContainsKey('TimeoutSeconds')) {
    Write-Host "Deadline: none (-TimeoutSeconds $TimeoutSeconds sets no deadline) - waiting for the end of Run-Tests.ps1" -ForegroundColor Cyan
} else {
    Write-Host "Deadline: none - waiting for the end of Run-Tests.ps1 (registry budgets never end a local run; abort manually if needed)" -ForegroundColor Cyan
}

# -- Optional: DebugView kernel capture, confirmed BEFORE the test starts --------
$dbgViewProc = $null
$capture = $null
if ($CaptureDbgView) {
    $dbgViewScript = Join-Path $repoRoot '.github\skills\DbgView\Start-DbgViewCapture.ps1'
    $started = @{ Ok = $false; Error = "start script not found at '$dbgViewScript'" }
    if (Test-Path $dbgViewScript) {
        Write-Host "[DbgView] Starting kernel capture -> $dbgLog" -ForegroundColor Cyan
        try { $dbgViewProc = & $dbgViewScript -LogFile $dbgLog } catch { $dbgViewProc = $null; Write-Host "[DbgView] start script threw: $($_.Exception.Message)" -ForegroundColor Red }
        $started = Wait-AvbDbgViewStarted -Process $dbgViewProc -LogFile $dbgLog
    }
    if (-not $started.Ok) {
        Write-Host "[DbgView] CAPTURE NOT STARTED: $($started.Error) --- test NOT executed (a reproduction without its kernel log is not the requested evidence)" -ForegroundColor Red
        if ($dbgViewProc -and -not $dbgViewProc.HasExited) { Stop-Process -Id $dbgViewProc.Id -Force -ErrorAction SilentlyContinue }
        exit 1
    }
    Write-Host "[DbgView] Capture confirmed: PID=$($dbgViewProc.Id), log $dbgLog" -ForegroundColor Green
    $capture = [ordered]@{ testName = $TestName; testArgs = $TestArgs; configuration = $Configuration; suite = $Suite; dbgViewPid = $dbgViewProc.Id
                           dbgViewLog = $dbgLog; startedUtc = (Get-Date).ToUniversalTime().ToString('o'); transcript = $LogFile; resultsJson = $ResultsJson
                           installedDriverSha256 = $null; outcome = $null; testExitCode = $null; stoppedUtc = $null; stop = $null; logStatus = $null; logBytes = 0
                           terminationVerified = $null; termination = $null; deadline = $(if ($deadlineSeconds -gt 0) { 'explicit' } else { 'none' })
                           timeoutSeconds = $(if ($deadlineSeconds -gt 0) { $deadlineSeconds } else { $null }) }
    $drv = Join-Path $env:SystemRoot 'System32\drivers\IntelAvbFilter.sys'
    if (Test-Path -LiteralPath $drv) { $capture.installedDriverSha256 = (Get-FileHash -LiteralPath $drv -Algorithm SHA256).Hash }
}

# -- Launch elevated child (bounded) and capture its exit code -------------------
# -PassThru returns a Process object; touching .Handle keeps it so ExitCode is readable after the wait (P0 fix #328).
$outcome = 'COMPLETED'
$childProc = Start-Process powershell -Verb RunAs -ArgumentList $arguments -PassThru
$childExitCode = -1
if ($null -ne $childProc) {
    $null = $childProc.Handle
    $waited = Wait-AvbElevatedChild -Process $childProc -DeadlineSeconds $deadlineSeconds
    if ($waited.Exited) {
        $childExitCode = $childProc.ExitCode
        if ($null -eq $childExitCode) { $childExitCode = 1; $outcome = 'NO_EXIT_CODE' }
    } else {
        $outcome = 'TIMEOUT'
        # The whole tree (the test and everything it started, e.g. an installer), then verified: killing only this root
        # left the 2026-10-24 UT-CORR-009 installer chain running unnoticed for two days (#328 investigation).
        $termination = Stop-AvbProcessTree -Process $childProc
        if ($capture) { $capture.terminationVerified = [bool]$termination.Ok; $capture.termination = $termination.Detail }
        if ($termination.Ok) {
            Write-Host "[TIMEOUT] elevated test process PID=$($childProc.Id) still running after the explicit deadline of $($deadlineSeconds)s --- process tree terminated and verified ($($termination.Detail)); hardware state must be inspected" -ForegroundColor Red
        } else {
            Write-Host "[TIMEOUT] elevated test process PID=$($childProc.Id) still running after the explicit deadline of $($deadlineSeconds)s --- TERMINATION NOT VERIFIED ($($termination.Detail)); these processes may still change the machine; hardware state must be inspected" -ForegroundColor Red
        }
        $childExitCode = 1
    }
} else {
    $outcome = 'NOT_STARTED'
}

# -- Stop exactly the DebugView instance started above, verify the log -----------
$captureFailed = $false
if ($capture) {
    $stopScript = Join-Path $repoRoot '.github\skills\DbgView\Stop-DbgViewCapture.ps1'
    try {
        if (Test-Path $stopScript) { & $stopScript -ProcessId $dbgViewProc.Id } else { Stop-Process -Id $dbgViewProc.Id -Force }
    } catch { Write-Host "[DbgView] stop threw: $($_.Exception.Message)" -ForegroundColor Red }
    $capture.stop = if ($dbgViewProc.WaitForExit(5000)) { 'STOPPED' } else { 'STOP_FAILED' }
    $res = Get-AvbDbgViewCaptureResult -LogFile $dbgLog
    $capture.logStatus = $res.Status; $capture.logBytes = $res.Bytes
    $capture.outcome = $outcome; $capture.testExitCode = $childExitCode; $capture.stoppedUtc = (Get-Date).ToUniversalTime().ToString('o')
    ($capture | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath "$dbgLog.capture.json" -Encoding UTF8
    if ($capture.stop -ne 'STOPPED') { Write-Host "[DbgView] CAPTURE STOP FAILED: PID=$($dbgViewProc.Id) still running (cleanup failure, distinct from the test result)" -ForegroundColor Red; $captureFailed = $true }
    if ($res.Status -ne 'CAPTURED') { Write-Host "[DbgView] CAPTURE $($res.Status): '$dbgLog' --- no kernel log for this run" -ForegroundColor Red; $captureFailed = $true }
    else { Write-Host "[DbgView] Captured $($res.Bytes) bytes -> $dbgLog (metadata: $dbgLog.capture.json)" -ForegroundColor Green }
}

if ($LogFile -and (Test-Path $LogFile)) {
    Write-Host "`nLog file created: $LogFile" -ForegroundColor Green
}

# -- Propagate child exit code -------------------------------------------------
# Exit codes of Run-Tests.ps1 (and native test binaries):
#   0 = PASS          -- all tests passed
#   1 = FAIL/BLOCKED  -- at least one test failed, blocked, or CLEANUP_FAILED; also TIMEOUT / no exit code here
#   2 = SKIP_ONLY     -- tests ran but no hardware found; all SKIP_NO_TESTS
# A requested capture that failed never turns into success.
if ($outcome -eq 'NOT_STARTED') { Write-Host "[FAIL] elevated test process was not started" -ForegroundColor Red; exit 1 }
if ($captureFailed -and $childExitCode -eq 0) { exit 1 }
exit $childExitCode
