# NativeExit.ps1 - reliable native / child-script exit codes across PowerShell scope boundaries, and verified termination
# of a timed-out process tree (Stop-AvbProcessTree), and the bounded start of one test program with incremental
# stdout/stderr capture (Invoke-AvbTestProcess, #486) (dot-source, no side effects)
#
# PowerShell writes the exit code of a native command (and of `exit` in a script invoked with &) ONLY to
# $global:LASTEXITCODE.  An unqualified `$LASTEXITCODE = ...` in any CALLER creates a scope-local variable that
# shadows the automatic one for every script that caller invokes (dynamic scoping), so an unqualified read can
# return the caller's stale value - e.g. $null after a successful MSBuild - and `exit $null` ends the process with 0.
# Reproduced from FullSuite_20261021_095005.log by tests/unit/build/test_native_exit_codes.ps1.
#
# Contract: 0 = verified success; any other value = failure; no observed exit code ($null) = failure.
# Usage around every native call:
#     Reset-AvbExitCode
#     & $tool @args
#     $rc = Get-AvbExitCode
#     if (-not (Test-AvbExitSuccess $rc)) { "... exit code $(Format-AvbExitCode $rc)"; exit (Get-AvbFailureExitCode $rc) }

# Clears the global exit code so a value left by an EARLIER command can never be read as this command's result.
function Reset-AvbExitCode { $global:LASTEXITCODE = $null }

# Exit code of the most recent native command / script `exit`; $null when none ran since Reset-AvbExitCode.
function Get-AvbExitCode {
    $c = $global:LASTEXITCODE
    if ($null -eq $c) { return $null }
    return [int]$c
}

function Test-AvbExitSuccess { param($Code) return ($null -ne $Code -and [int]$Code -eq 0) }

function Format-AvbExitCode {
    param($Code)
    if ($null -eq $Code) { return '<none: no exit code observed>' }
    return [string]$Code
}

# Process exit code for a failure: the observed nonzero code, else 1 (never 0, never $null).
function Get-AvbFailureExitCode {
    param($Code)
    if ($null -eq $Code -or [int]$Code -eq 0) { return 1 }
    return [int]$Code
}

# Kills a timed-out test and every descendant process (PowerShell 5.1 Process.Kill() ends only the root) and waits for
# each to exit.  A process has exited only after all of its I/O requests completed or were cancelled, so Ok = every
# process of the tree gone = no outstanding driver operation of the test.  @{ Ok; Detail }.
# Shared by Run-Tests-CI.ps1 (per-test timeout) and Run-Tests-Elevated.ps1 (elevated child timeout; 2026-10-24 #328:
# killing only the root left the test's installer chain running for two days).
function Stop-AvbProcessTree {
    param([System.Diagnostics.Process]$Process, [int]$WaitSeconds = 30)
    $tree = @(); $todo = @($Process.Id)
    while ($todo.Count -gt 0) {
        $next = @()
        foreach ($p in $todo) {
            foreach ($c in @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$p" -ErrorAction SilentlyContinue)) {
                if ($tree -notcontains [int]$c.ProcessId) { $tree += [int]$c.ProcessId; $next += [int]$c.ProcessId }
            }
        }
        $todo = $next
    }
    try { $Process.Kill() } catch { }
    foreach ($id in $tree) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
    $rootGone = $Process.WaitForExit($WaitSeconds * 1000)
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    $alive = @($tree)
    while ($alive.Count -gt 0 -and (Get-Date) -lt $deadline) {
        $alive = @($alive | Where-Object { $null -ne (Get-Process -Id $_ -ErrorAction SilentlyContinue) })
        if ($alive.Count -gt 0) { Start-Sleep -Milliseconds 200 }
    }
    $detail = "root pid $($Process.Id) $(if ($rootGone) { 'exited' } else { "still running after ${WaitSeconds}s" }); descendants: " +
              $(if ($tree.Count -eq 0) { 'none' } elseif ($alive.Count -eq 0) { "$($tree -join ',') terminated" } else { "STILL RUNNING $($alive -join ',')" })
    # Alive: the PIDs still running after the kill (root first) - current evidence of a live competing operation (#458).
    return @{ Ok = ($rootGone -and $alive.Count -eq 0); Detail = $detail; Alive = @(@($(if (-not $rootGone) { $Process.Id })) + @($alive) | Where-Object { $_ }) }
}

# After a NORMAL exit of a test (PR #606 review r5116041401; design 7.6): the processes it started that still run. A child keeps
# its ParentProcessId after its parent exited; NotBefore (the test's start) keeps a reused PID out. conhost.exe is left out: it
# is the console host of a process, not an operation of the test, and it may outlive the test by moments; a conhost kept alive
# by a real child comes with that child, which is found. Nothing is killed. @{ Ok; Alive (PIDs); Names; Error }.
function Get-AvbSurvivingDescendants {
    param([Parameter(Mandatory)][int]$RootId, [Parameter(Mandatory)][datetime]$NotBefore)
    try { $all = @(Get-CimInstance Win32_Process -ErrorAction Stop | Select-Object ProcessId, ParentProcessId, CreationDate, Name) }
    catch { return @{ Ok = $false; Alive = @(); Names = @(); Procs = @(); Error = $_.Exception.Message } }
    $nb = $NotBefore.ToUniversalTime(); $alive = @(); $names = @(); $procs = @(); $todo = @($RootId)
    while ($todo.Count -gt 0) {
        $next = @()
        foreach ($p in $todo) {
            foreach ($c in @($all | Where-Object { [int]$_.ParentProcessId -eq $p -and $_.CreationDate -and $_.CreationDate.ToUniversalTime() -ge $nb })) {
                $id = [int]$c.ProcessId
                if ($alive -contains $id -or [string]$c.Name -ieq 'conhost.exe') { continue }
                $alive += $id; $names += "$($c.Name) pid $id"; $next += $id
                $procs += ,([ordered]@{ pid = $id; name = [string]$c.Name; startTimeUtc = $c.CreationDate.ToUniversalTime().ToString('o') })
            }
        }
        $todo = $next
    }
    return @{ Ok = $true; Alive = $alive; Names = $names; Procs = $procs; Error = '' }
}

# Incremental capture of one redirected stream (#458, PR #485 r4629829999), plain PowerShell (no compiled helper: a
# per-process Add-Type cost about 250 ms in every runner start).  One ReadAsync is outstanding per stream; the runner
# collects completed reads while it polls the process (Update-AvbStreamCapture) and waits for EOF only for a bounded
# time (Wait-AvbStreamCapture).  A surviving timed-out tree (or a child that inherited the pipe) keeps the stream open,
# so EOF may never come; the output received until then is kept - never replaced.
# (Moved unchanged from Run-Tests-CI.ps1, #486: used by Invoke-AvbTestProcess below.)
function New-AvbStreamCapture {
    param([System.IO.TextReader]$Reader)
    return [pscustomobject]@{ Reader = $Reader; Text = [System.Text.StringBuilder]::new(); Chunk = (New-Object char[] 4096); Task = $null; Eof = $false }
}
function Update-AvbStreamCapture {
    param($Capture)
    while (-not $Capture.Eof) {
        if ($null -eq $Capture.Task) { $Capture.Task = $Capture.Reader.ReadAsync($Capture.Chunk, 0, $Capture.Chunk.Length) }
        if (-not $Capture.Task.IsCompleted) { return }
        $n = if ($Capture.Task.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { $Capture.Task.Result } else { 0 }
        $Capture.Task = $null
        if ($n -le 0) { $Capture.Eof = $true } else { [void]$Capture.Text.Append($Capture.Chunk, 0, $n) }
    }
}
function Wait-AvbStreamCapture {
    param($Capture, [int]$Milliseconds)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        Update-AvbStreamCapture $Capture
        if ($Capture.Eof -or $sw.ElapsedMilliseconds -ge $Milliseconds) { return $Capture.Eof }
        Start-Sleep -Milliseconds 20
    }
}

# Starts one test program and waits for it, bounded by -TimeoutSeconds (#486: extracted from Run-Tests-CI.ps1, so every
# entry point starts a test the same way; tests/unit/build/test_native_exit_codes.ps1 TEST-NATIVE-EXIT-020..028).
#   -TimeoutSeconds  the executor time limit of the CI runner (registry and suite budgets).  [double]::PositiveInfinity
#                means none: the local executor (Run-Tests.ps1 through tools/lib/AvbTestExecution.ps1, #486) waits for
#                the real end of the test process; the user's Ctrl+C still ends the run.
#   -Script      the interpreter of the script's file extension (#486 Increment 4, Q 2026-12-15):
#                .ps1  powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File "<Path>" <ArgumentText>
#                .py   <python.exe on PATH> -B -X utf8 "<Path>" <ArgumentText>  (-B: no bytecode cache written into the
#                      checkout; -X utf8 and UTF-8 decoding of both streams: any text the test prints, never an encoding
#                      failure of a redirected console)
#                any other extension, or .py without a python.exe on PATH: throws before anything starts (never a
#                silent substitute);
#                otherwise <Path> itself with <ArgumentText> as its command line, verbatim.
#   stdout and stderr are redirected and captured incrementally while polling.  AVB_HIL_TARGET_DID is removed from the
#   child environment and set only to -TargetDid (exact target of a Mutating:Target work item; never inherited).
#   -Journal     the record journal of this invocation (AVB_TEST_JOURNAL, DES-C-TEST-011 section 6, #592): removed from the
#                child environment and set only to this path, so a test never writes into a journal it inherited.
#   -OnStarted { param($Process) }  runs once, right after a successful start (the runner records Executed there; a
#                start that throws leaves it unrun and propagates the exception).
#   -OnTimeout { param($Process) }  returns the termination record @{ Ok; Detail; Alive } of a timed-out test; default
#                Stop-AvbProcessTree (the whole tree, verified).
#   EOF waits are bounded (#458, PR #485 r4629829999): a surviving timed-out tree, or a child that inherited the pipes
#   after the test exited, keeps them open.  The output received until then is kept as is (stdout and stderr) and the
#   missing EOF is noted after it - never a placeholder instead of the evidence.
# Returns TimedOut; Termination ($null without a timeout); ExitCode (-999 on timeout); ProcessExit ($null on timeout);
# Output (stdout, then "`n" + stderr when there is any, then the capture note); OutEof; ErrEof; ProcessId;
# DurationSeconds (start to collected output, 3 decimals).
function Invoke-AvbTestProcess {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$ArgumentText = '',
        [switch]$Script,
        [Parameter(Mandatory)][double]$TimeoutSeconds,
        [string]$TargetDid = '',
        [string]$Journal = '',
        [scriptblock]$OnStarted = $null,
        [scriptblock]$OnTimeout = $null,
        [int]$OutEofMs = 30000,
        [int]$ErrEofMs = 5000,
        [int]$TimedOutOutEofMs = 3000,
        [int]$TimedOutErrEofMs = 1000
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    if ($Script) {
        $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
        if ($ext -ceq '.ps1') {
            $psi.FileName  = 'powershell.exe'
            $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$Path`"$(if ($ArgumentText) { " $ArgumentText" })"
        } elseif ($ext -ceq '.py') {
            $py = @(Get-Command -Name 'python.exe' -CommandType Application -ErrorAction SilentlyContinue) | Select-Object -First 1
            if ($null -eq $py) { throw "Invoke-AvbTestProcess: no python.exe on PATH: the Python test '$Path' cannot start" }
            $psi.FileName  = $py.Source
            $psi.Arguments = "-B -X utf8 `"$Path`"$(if ($ArgumentText) { " $ArgumentText" })"
            $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
            $psi.StandardErrorEncoding  = [System.Text.UTF8Encoding]::new($false)
        } else {
            throw "Invoke-AvbTestProcess: no interpreter for the script '$Path' (extension '$ext'): a registered script is .ps1 or .py"
        }
    } else {
        $psi.FileName  = $Path
        $psi.Arguments = $ArgumentText
    }
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.UseShellExecute = $false
    $psi.EnvironmentVariables.Remove('AVB_HIL_TARGET_DID')
    if ($TargetDid) { $psi.EnvironmentVariables['AVB_HIL_TARGET_DID'] = $TargetDid }
    $psi.EnvironmentVariables.Remove('AVB_TEST_JOURNAL')
    if ($Journal) { $psi.EnvironmentVariables['AVB_TEST_JOURNAL'] = $Journal }
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $proc = [System.Diagnostics.Process]::Start($psi)
    if ($null -ne $OnStarted) { [void](& $OnStarted $proc) }

    $outCap = New-AvbStreamCapture -Reader $proc.StandardOutput
    $errCap = New-AvbStreamCapture -Reader $proc.StandardError
    $timeoutMs = $TimeoutSeconds * 1000
    $waitSw = [System.Diagnostics.Stopwatch]::StartNew(); $exited = $false
    while (-not ($exited = $proc.WaitForExit(50))) {
        Update-AvbStreamCapture $outCap; Update-AvbStreamCapture $errCap
        if ($waitSw.ElapsedMilliseconds -ge $timeoutMs) { break }
    }
    $timedOut = -not $exited
    $termination = $null
    if ($timedOut) {
        $termination = if ($null -ne $OnTimeout) { & $OnTimeout $proc } else { Stop-AvbProcessTree -Process $proc }
    }
    $outEof = Wait-AvbStreamCapture $outCap $(if ($timedOut) { $TimedOutOutEofMs } else { $OutEofMs })
    $errEof = Wait-AvbStreamCapture $errCap $(if ($timedOut) { $TimedOutErrEofMs } else { $ErrEofMs })
    $outText = $outCap.Text.ToString()
    $errText = $errCap.Text.ToString()
    if (-not ($outEof -and $errEof)) {
        $held = (@($(if (-not $outEof) { 'stdout' }), $(if (-not $errEof) { 'stderr' })) | Where-Object { $_ }) -join ' and '
        $outText += ("`n[runner] output capture incomplete: {0} still held open{1}; everything received until now is kept above" -f $held,
                     $(if ($timedOut) { " by the timed-out process tree ($($termination.Detail))" } else { ' after the test process exited (a child holds the pipe)' }))
    }
    $combined = if ($errText) { $outText + "`n" + $errText } else { $outText }
    return [pscustomobject]@{
        TimedOut        = $timedOut
        Termination     = $termination
        ExitCode        = $(if ($timedOut) { -999 } else { $proc.ExitCode })
        ProcessExit     = $(if ($timedOut) { $null } else { $proc.ExitCode })
        Output          = $combined
        OutEof          = $outEof
        ErrEof          = $errEof
        ProcessId       = $proc.Id
        DurationSeconds = [Math]::Round($stopwatch.Elapsed.TotalSeconds, 3)
    }
}
