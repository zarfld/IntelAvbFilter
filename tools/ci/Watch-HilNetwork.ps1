# Watch-HilNetwork.ps1 - passive network observer for HIL runs (#561, ADR #563; first increment).
#
# While the HIL machine lock (%ProgramData%\IntelAvbFilter-hil.lock, tools/lib/HilLock.ps1) is held by a live owner, samples
# the IPv4 default routes, IPv4 addresses, adapter status and the filter service every -IntervalSeconds and compares each
# sample with the BASELINE taken at the start of that lock session.  Anomalies (recorded, not interpreted as proven loss):
#   route-lost     a default route (interface + next hop) present at baseline is gone
#   ipv4-lost      an IPv4 address on an interface that carried a baseline default route is gone
#   adapter-down   an adapter that was Up at baseline is no longer Up
#   service        the IntelAvbFilter service was Running at baseline and is not now
# A newly appearing anomaly saves a snapshot (tools/ci/Get-HilNetworkSnapshot.ps1, the same implementation as a manual
# snapshot) in a background job, so sampling continues meanwhile; one snapshot at a time (an anomaly that appears while one is
# collected is logged only).  An anomaly that disappears again is recorded as recovered in that snapshot folder.  State that
# was already missing at baseline is never an anomaly.
#
# Passive by design: reads the lock file only (never creates, changes or removes it), sends no network traffic, opens no
# IntelAvbFilter device and changes no adapter, address, route or service.  No automatic recovery (#562 is deferred).
# Independent of the test executor and of GitHub: everything is written locally under -OutDir.
#
# Manual start (elevated PowerShell, so process command lines of all users are visible):
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\ci\Watch-HilNetwork.ps1
# Stop with Ctrl+C.  Output: %ProgramData%\IntelAvbFilter-hil-netmon\observer.log, status.json and incidents\<UTC>\.
#
# Dot-sourcing the script (". .\Watch-HilNetwork.ps1") defines its functions without starting the loop (offline tests).

param(
    [string]$OutDir = (Join-Path $env:ProgramData 'IntelAvbFilter-hil-netmon'),
    [string]$LockPath = (Join-Path $env:ProgramData 'IntelAvbFilter-hil.lock'),
    [string]$RunnerRoot = 'C:\actions-runner',
    [int]$IntervalSeconds = 5,       # sampling period while a HIL session is active
    [int]$IdleSeconds = 15,          # lock poll period while no HIL session is active
    [int]$ProbeTimeoutSeconds = 45,  # bound for all snapshot probes together (they run in parallel)
    [int]$HistorySamples = 60,       # recent samples kept in memory and saved with a snapshot
    [int]$KeepIncidents = 50,        # newest snapshot folders kept; older ones are deleted
    [int]$MaxCycles = 0              # 0 = run until stopped; > 0 = stop after that many cycles (offline tests)
)

# The one snapshot implementation (sample, probes, Save-HilNetSnapshot); same parameter values, so nothing is overridden.
. (Join-Path $PSScriptRoot 'Get-HilNetworkSnapshot.ps1') -OutDir $OutDir -LockPath $LockPath -RunnerRoot $RunnerRoot -ProbeTimeoutSeconds $ProbeTimeoutSeconds

# Lock state, read-only.  @{ State = none|active|stale|unreadable; Id; Owner; Why }
function Get-HilLockState {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @{ State = 'none'; Id = ''; Owner = $null; Why = 'no lock file' } }
    try { $o = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { return @{ State = 'unreadable'; Id = ''; Owner = $null; Why = $_.Exception.Message } }
    # Fields may be missing (older or hand-written lock): absent = empty, never an error.
    $f = @{}; foreach ($n in 'kind', 'host', 'pid', 'runId', 'runAttempt', 'job', 'configuration', 'acquiredUtc', 'runnerWorkerPid', 'runnerWorkerStartedUtc') {
        $f[$n] = if ($null -ne $o -and $o.PSObject.Properties[$n]) { [string]$o.PSObject.Properties[$n].Value } else { '' } }
    if (-not $f.kind) { return @{ State = 'unreadable'; Id = ''; Owner = $o; Why = 'lock has no owner kind' } }
    $id = '{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}' -f $f.kind, $f.host, $f.pid, $f.runId, $f.runAttempt, $f.job, $f.configuration, $f.acquiredUtc
    if ($f.host -and $f.host -ne $env:COMPUTERNAME) { return @{ State = 'stale'; Id = $id; Owner = $o; Why = "lock of host $($f.host)" } }
    # The owning process: the CI job's Runner.Worker (with its start time) or the local owner's PID.
    $ownerPid = 0
    [void][int]::TryParse($(if ($f.kind -eq 'ci' -and $f.runnerWorkerPid) { $f.runnerWorkerPid } else { $f.pid }), [ref]$ownerPid)
    $p = if ($ownerPid -gt 0) { Get-CimInstance Win32_Process -Filter "ProcessId=$ownerPid" -ErrorAction SilentlyContinue } else { $null }
    if ($null -eq $p) { return @{ State = 'stale'; Id = $id; Owner = $o; Why = "owner process '$ownerPid' not running" } }
    if ($f.kind -eq 'ci' -and $f.runnerWorkerStartedUtc -and
        ([datetime]$p.CreationDate).ToUniversalTime().ToString('o') -ne $f.runnerWorkerStartedUtc) {
        return @{ State = 'stale'; Id = $id; Owner = $o; Why = "PID $ownerPid belongs to another process now" }
    }
    return @{ State = 'active'; Id = $id; Owner = $o; Why = '' }
}

# Anomaly keys of $Current against $Baseline (see the header).  Only what existed at baseline can go missing.
function Get-HilNetAnomalies {
    param($Baseline, $Current)
    $out = @()
    $curRoutes = @($Current.defaultRoutes | ForEach-Object { "$($_.ifIndex)|$($_.nextHop)" })
    foreach ($r in @($Baseline.defaultRoutes)) {
        if ($curRoutes -notcontains "$($r.ifIndex)|$($r.nextHop)") { $out += "route-lost|$($r.ifIndex)|$($r.ifAlias)|$($r.nextHop)" } }
    $routeIfs = @($Baseline.defaultRoutes | ForEach-Object { $_.ifIndex } | Select-Object -Unique)
    $curIps = @($Current.ipv4 | ForEach-Object { "$($_.ifIndex)|$($_.ip)" })
    foreach ($a in @($Baseline.ipv4 | Where-Object { $routeIfs -contains $_.ifIndex })) {
        if ($curIps -notcontains "$($a.ifIndex)|$($a.ip)") { $out += "ipv4-lost|$($a.ifIndex)|$($a.ifAlias)|$($a.ip)" } }
    foreach ($ad in @($Baseline.adapters | Where-Object { $_.status -eq 'Up' })) {
        $now = @($Current.adapters | Where-Object { $_.ifIndex -eq $ad.ifIndex }) | Select-Object -First 1
        $st = if ($now) { $now.status } else { 'absent' }
        if ($st -ne 'Up') { $out += "adapter-down|$($ad.ifIndex)|$($ad.name)|$st" } }
    if ($Baseline.filterService -eq 'Running' -and $Current.filterService -ne 'Running') { $out += "service|IntelAvbFilter|$($Current.filterService)" }
    return ,@($out)
}

function Write-HilNetLog {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-HilUtc), $Message
    Write-Host $line
    try {
        $log = Join-Path $OutDir 'observer.log'
        if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 5MB) { Move-Item -LiteralPath $log -Destination "$log.1" -Force }
        Add-Content -LiteralPath $log -Value $line -Encoding UTF8
    } catch { Write-Host "[observer.log not writable: $($_.Exception.Message)]" }
}

# Ends a snapshot job: stops it when it ran past its limit (the files written so far stay), logs the outcome, prunes old folders.
function Complete-HilNetSnapshotJob {
    param($Job, [string]$Dir, [int]$LimitSeconds, [string]$IncidentsDir)
    $how = if ($Job.State -eq 'Running') { Stop-Job -Job $Job; "stopped after ${LimitSeconds}s, partial files kept" } else { [string]$Job.State }
    $err = @($Job.ChildJobs | ForEach-Object { $_.Error } | ForEach-Object { "$_" }) -join '; '
    if ($Job.State -eq 'Failed' -and $Job.ChildJobs[0].JobStateInfo.Reason) { $err = "$err $($Job.ChildJobs[0].JobStateInfo.Reason.Message)".Trim() }
    Remove-Job -Job $Job -Force -ErrorAction SilentlyContinue
    Write-HilNetLog ("snapshot saved: {0} ({1}{2})" -f $Dir, $how, $(if ($err) { "; errors: $err" } else { '' }))
    Get-ChildItem $IncidentsDir -Directory | Sort-Object Name | Select-Object -SkipLast $KeepIncidents | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}

function Invoke-HilNetObserver {
    $incidentsDir = Join-Path $OutDir 'incidents'
    $snapshotScript = Join-Path $PSScriptRoot 'Get-HilNetworkSnapshot.ps1'
    $snapJob = $null; $snapStarted = [datetime]::MinValue; $snapLimit = $ProbeTimeoutSeconds + 60
    New-Item -ItemType Directory -Path $incidentsDir -Force | Out-Null
    Write-HilNetLog "observer started (pid $PID, lock $LockPath, interval ${IntervalSeconds}s)"
    $sessionId = ''; $baseline = $null; $history = New-Object System.Collections.Generic.List[object]
    $open = @(); $lastSnapshot = ''; $lastState = ''; $cycle = 0
    while ($MaxCycles -le 0 -or $cycle -lt $MaxCycles) {
        $cycle++
        $lock = Get-HilLockState -Path $LockPath
        if ($lock.State -ne $lastState) { Write-HilNetLog "lock $($lock.State) $($lock.Id) $($lock.Why)"; $lastState = $lock.State }
        $sample = $null
        if ($lock.State -eq 'active') {
            $sample = Get-HilNetSample
            if ($lock.Id -ne $sessionId) {
                $sessionId = $lock.Id; $baseline = $sample; $history.Clear(); $open = @(); $lastSnapshot = ''
                Write-HilNetLog ("session {0}: baseline defaultRoutes={1} ipv4={2} adaptersUp={3} service={4}" -f $sessionId, @($sample.defaultRoutes).Count,
                                 @($sample.ipv4).Count, @($sample.adapters | Where-Object { $_.status -eq 'Up' }).Count, $sample.filterService)
            }
            $history.Add($sample); while ($history.Count -gt $HistorySamples) { $history.RemoveAt(0) }
            $now = Get-HilNetAnomalies -Baseline $baseline -Current $sample
            $new = @($now | Where-Object { $open -notcontains $_ }); $cleared = @($open | Where-Object { $now -notcontains $_ })
            if ($new.Count -gt 0 -and $snapJob) {
                Write-HilNetLog ("ANOMALY {0} - no new snapshot: {1} is still being collected" -f ($new -join '; '), $lastSnapshot)
            } elseif ($new.Count -gt 0) {
                Write-HilNetLog ("ANOMALY {0} - saving snapshot" -f ($new -join '; '))
                $lastSnapshot = Join-Path $incidentsDir ((Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssfffZ'))
                New-Item -ItemType Directory -Path $lastSnapshot -Force | Out-Null
                # A background job, so sampling and recovery detection go on while the probes run (a real snapshot took 24-36 s
                # on the HIL host, 2026-12-17; the observer was blind for that long when it waited for it).
                $snapArgs = @{ IncidentsDir = $incidentsDir; Dir = $lastSnapshot; Reason = ('anomaly: ' + ($new -join '; ')); LockPath = $LockPath
                               History = $history.ToArray(); Current = $sample; TimeoutSeconds = $ProbeTimeoutSeconds; RunnerRoot = $RunnerRoot
                               Context = [ordered]@{ lockId = $lock.Id; lock = $lock.Owner; newAnomalies = $new; allAnomalies = $now; baseline = $baseline } }
                $snapJob = Start-Job -ScriptBlock { param($Script, $A) . $Script; [void](Save-HilNetSnapshot @A) } -ArgumentList $snapshotScript, $snapArgs
                $snapStarted = Get-Date
            }
            if ($cleared.Count -gt 0) {
                Write-HilNetLog ("RECOVERED {0}" -f ($cleared -join '; '))
                if ($lastSnapshot -and (Test-Path -LiteralPath $lastSnapshot)) {
                    ([ordered]@{ recoveredUtc = (Get-HilUtc); cleared = $cleared; remaining = $now; sample = $sample } | ConvertTo-Json -Depth 6 -Compress) |
                        Add-Content -LiteralPath (Join-Path $lastSnapshot 'recovery.jsonl') -Encoding UTF8
                }
            }
            $open = $now
        } elseif ($lock.State -ne 'unreadable') {   # an unreadable lock may be mid-write: keep the session for this cycle
            if ($sessionId -and $open.Count -gt 0) { Write-HilNetLog ("session ended with open anomalies: {0}" -f ($open -join '; ')) }
            $sessionId = ''; $open = @()
        }
        if ($snapJob -and ($snapJob.State -ne 'Running' -or ((Get-Date) - $snapStarted).TotalSeconds -gt $snapLimit)) {
            Complete-HilNetSnapshotJob -Job $snapJob -Dir $lastSnapshot -LimitSeconds $snapLimit -IncidentsDir $incidentsDir; $snapJob = $null
        }
        try {
            [ordered]@{ observerPid = $PID; utc = (Get-HilUtc); lock = $lock.State; session = $sessionId; openAnomalies = $open; lastSnapshot = $lastSnapshot
                        snapshotRunning = [bool]$snapJob } |
                ConvertTo-Json | Set-Content -LiteralPath (Join-Path $OutDir 'status.json') -Encoding UTF8
        } catch { }
        Start-Sleep -Seconds $(if ($lock.State -eq 'active' -or $snapJob) { $IntervalSeconds } else { $IdleSeconds })
    }
    # Only reached with -MaxCycles: let a running snapshot finish within its limit.
    if ($snapJob) {
        [void](Wait-Job -Job $snapJob -Timeout ([Math]::Max(1, $snapLimit - [int]((Get-Date) - $snapStarted).TotalSeconds)))
        Complete-HilNetSnapshotJob -Job $snapJob -Dir $lastSnapshot -LimitSeconds $snapLimit -IncidentsDir $incidentsDir
    }
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-HilNetObserver }
