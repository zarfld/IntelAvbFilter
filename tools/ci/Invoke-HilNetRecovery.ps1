# Invoke-HilNetRecovery.ps1 - controlled management-connectivity recovery of the HIL host (#562, Policy A; observer #566).
#
# Operator-launched; nothing starts it automatically and the observer (Watch-HilNetwork.ps1) never calls it - the observer stays
# passive (#563).  DRY RUN by default: every condition is evaluated over the persistence window and the decision is recorded, but
# no lock is taken and no adapter is changed.  -Execute performs the one bounded intervention; it is reserved for the separately
# authorized physical verification (#562 AC1) and must not be scheduled.
#
# Conditions - all of them, each from a successful query; any failure, doubt or change REFUSES (operator decides):
#   1. Observer status (%ProgramData%\IntelAvbFilter-hil-netmon\status.json) readable and fresh (-StatusMaxAgeSeconds), its
#      evidence persisted (no dropped records, no write failures, log sink not stalled).
#   2. The observer reports an open 'management-lost|host' anomaly; its incident folder holds incident.json with the baseline
#      and a completed snapshot (pre-intervention evidence preserved, #561/#566).
#   3. No recovery was attempted for that incident before (incidents\<id>\recovery-attempt.json): at most one per incident.
#   4. HIL machine lock CONFIRMED absent (Get-HilLockState 'none').  Active, stale, unreadable and indeterminate ownership refuse.
#      Runner/worker processes are deliberately not a condition (Q 2026-12-18): the worker outlives the lock by minutes
#      (69 s / 34 min observed, uploading after cancellation); waiting for it forfeits the chance to reconnect in time.  The
#      lock is released by the job's always() step after its test steps ended (runs 50303596433, 50312875877).
#   5. This tool's OWN fresh sample confirms the management outage against the incident's baseline (Get-HilNetAssessment):
#      unmeasured or inconclusive connectivity is not confirmation.  The observer's recoveryCandidate is never relied upon.
#   6. A target exists, selected by capability and stable identity (InterfaceGuid), never by NIC model: an adapter that at
#      baseline was Up with a default route and IPv4 Internet connectivity, and now is Up, administratively Up, media Connected
#      and still has a default route, without Internet connectivity.  Lowest current route metric first, then the identity.
#   7. Conditions 1-6 hold in every sample for -PersistSeconds, sampled every -IntervalSeconds without a sampling gap.
# Execute: the existing machine lock (tools/lib/HilLock.ps1) is acquired WITHOUT waiting as a local owner 'netrec <incident>'
# (never taking over a stale lock), conditions 1-6 are checked again while holding it, recovery-attempt.json is created
# atomically, ONE target adapter is disabled and re-enabled once, and success is verified as IPv4 Internet connectivity on any
# interface within -VerifySeconds (link Up alone never counts).  Otherwise ESCALATED: operator action, no second attempt.
# The lock is always released.  No register access, driver/service operation, blanket NIC reset or retry.
#
# Output: recovery\<UTC>-<decision>.json under -OutDir for every run; the incident's recovery-attempt.json for an attempt.
# Decision: REFUSED | WOULD_RECOVER (dry run) | RECOVERED | ESCALATED.  Exit code 0 (WOULD_RECOVER, RECOVERED), 2 (ESCALATED),
# 3 (REFUSED).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\ci\Invoke-HilNetRecovery.ps1            # dry run
# Dot-sourcing defines the functions without running (offline tests).

param(
    [string]$OutDir = (Join-Path $env:ProgramData 'IntelAvbFilter-hil-netmon'),
    [string]$LockPath = (Join-Path $env:ProgramData 'IntelAvbFilter-hil.lock'),
    [int]$PersistSeconds = 120,          # initial proposed bound (#562 2026-12-18), not a measured optimum
    [int]$IntervalSeconds = 5,
    [int]$GapToleranceSeconds = 10,      # a sample interval longer than -IntervalSeconds + this refuses (sampling gap)
    [int]$StatusMaxAgeSeconds = 60,      # the observer samples every 5-15 s; older status = the observer is not observing
    [int]$LogStallToleranceSeconds = 5,  # observer log sink stall above this = evidence not persisted
    [int]$VerifySeconds = 120,
    [switch]$Execute
)

# Reuse: lock state, network sample and assessment of the observer (#566) and the machine lock (HilLock.ps1).
. (Join-Path $PSScriptRoot 'Watch-HilNetwork.ps1') -OutDir $OutDir -LockPath $LockPath -IntervalSeconds $IntervalSeconds -GapToleranceSeconds $GapToleranceSeconds -NoConsole
. (Join-Path $PSScriptRoot '..\lib\HilLock.ps1')

# Injection points (offline tests replace them).
$script:HilRecClock = { [DateTime]::UtcNow }
$script:HilRecSleep = { param([double]$s) Start-Sleep -Milliseconds ([int]($s * 1000)) }
$script:HilRecSample = { Get-HilNetSample }
$script:HilRecEnterLockDefault = { param([string]$Label, [string]$Path)
    # Non-blocking; every existing owner counts as alive: this tool never takes over or removes another owner's lock.
    Enter-AvbHilLock -Kind 'local' -Label $Label -Path $Path -WaitSeconds 0 -IsProcessAlive { param([int]$Id) $true } -IsCiJobActive { param($o) $true } -Sleep { param([int]$s) } }
$script:HilRecEnterLock = $script:HilRecEnterLockDefault
# The one bounded intervention: disable and re-enable ONE adapter, addressed by its InterfaceGuid.
$script:HilRecCycleDefault = { param($Target)
    $r = [ordered]@{ Ok = $false; Why = ''; Disabled = $false; Enabled = $false; disableUtc = ''; enableUtc = '' }
    try { $a = @(Get-NetAdapter -ErrorAction Stop | Where-Object { [string]$_.InterfaceGuid -eq [string]$Target.id }) }
    catch { $r.Why = "adapter query failed: $($_.Exception.Message); nothing changed"; return $r }
    if ($a.Count -ne 1) { $r.Why = "target $($Target.id) found $($a.Count) times; nothing changed"; return $r }
    $why = @()
    try {
        $r.disableUtc = [DateTime]::UtcNow.ToString('o')
        Disable-NetAdapter -InputObject $a[0] -Confirm:$false -ErrorAction Stop
        $r.Disabled = $true
        Start-Sleep -Seconds 5
    } catch { $why += "disable failed: $($_.Exception.Message)" }
    # Always restore the enabled state, also after a failed disable (the adapter may be disabled despite the error).
    try {
        $r.enableUtc = [DateTime]::UtcNow.ToString('o')
        Enable-NetAdapter -InputObject $a[0] -Confirm:$false -ErrorAction Stop
        $r.Enabled = $true
    } catch { $why += "enable failed: $($_.Exception.Message)" }
    $r.Ok = $r.Disabled -and $r.Enabled; $r.Why = $why -join '; '
    return $r }
$script:HilRecCycle = $script:HilRecCycleDefault

function Get-HilRecNow { return [datetime](& $script:HilRecClock) }

# Capability-eligible targets (see header, condition 6), best first.  Each: id, ifIndex, name, metric.
function Get-HilRecoveryCandidates {
    param($Baseline, $Current)
    if ($null -eq $Baseline -or $null -eq $Current) { return ,@() }
    $bc = Get-HilNetConnectivity $Baseline $Current; $cc = Get-HilNetConnectivity $Current $Baseline
    if ($null -eq $bc -or $null -eq $cc -or $null -eq (Get-HilField $Baseline 'adapters') -or $null -eq (Get-HilField $Current 'adapters') -or
        $null -eq (Get-HilField $Baseline 'defaultRoutes') -or $null -eq (Get-HilField $Current 'defaultRoutes')) { return ,@() }
    $baseRouteIds = @(foreach ($r in (Get-HilList $Baseline.defaultRoutes)) { Get-HilIfId $Baseline $Current $r.ifIndex })
    $cands = @(foreach ($ba in (Get-HilList $Baseline.adapters)) {
        $id = Get-HilAdapterId $ba
        if ([string]$ba.status -ne 'Up' -or $baseRouteIds -notcontains $id -or -not $bc.ContainsKey($id) -or $bc[$id].Rank -ne 4) { continue }
        $ca = @((Get-HilList $Current.adapters) | Where-Object { (Get-HilAdapterId $_) -eq $id }) | Select-Object -First 1
        if ($null -eq $ca -or [string]$ca.status -ne 'Up' -or [string](Get-HilField $ca 'admin') -ne 'Up' -or [string](Get-HilField $ca 'media') -ne 'Connected') { continue }
        if ($cc.ContainsKey($id) -and $cc[$id].Rank -eq 4) { continue }
        $routes = @((Get-HilList $Current.defaultRoutes) | Where-Object { (Get-HilIfId $Current $Baseline $_.ifIndex) -eq $id })
        if ($routes.Count -eq 0) { continue }
        $metric = ($routes | ForEach-Object { $m = Get-HilField $_ 'metric'; if ($null -eq $m) { [int]::MaxValue } else { [int]$m } } | Measure-Object -Minimum).Minimum
        [pscustomobject]@{ id = $id; ifIndex = $ca.ifIndex; name = [string]$ca.name; metric = $metric } })
    return ,@($cands | Sort-Object -Property metric, @{ Expression = { $_.id } })
}

function Select-HilRecoveryTarget {
    param($Baseline, $Current)
    $c = Get-HilRecoveryCandidates -Baseline $Baseline -Current $Current
    if ($c.Count -eq 0) { return $null }
    return $c[0]
}

# Conditions 1-6 with one fresh sample.  -HeldBy: the lock owner this recovery holds (revalidation under the lock).
# @{ Ok; Why; Incident; Baseline; Target; Candidates; Sample; Utc }
function Test-HilRecConditions {
    param([string]$OutDir, [string]$LockPath, [int]$StatusMaxAgeSeconds, [int]$LogStallToleranceSeconds, $HeldBy = $null)
    $res = @{ Ok = $false; Why = ''; Incident = ''; Baseline = $null; Target = $null; Candidates = @(); Sample = $null; Utc = $null }
    $sample = & $script:HilRecSample
    $now = Get-HilRecNow; $res.Sample = $sample; $res.Utc = $now
    # 1. observer status
    $sp = Join-Path $OutDir 'status.json'
    try { $null = Get-Item -LiteralPath $sp -Force -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] { $res.Why = "observer status unavailable: $sp does not exist"; return $res }
    catch { $res.Why = "observer status unavailable: $($_.Exception.Message)"; return $res }
    try { $st = Get-Content -LiteralPath $sp -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { $res.Why = "observer status unavailable: unreadable ($($_.Exception.Message))"; return $res }
    $last = [datetime]::MinValue
    if (-not [datetime]::TryParse([string](Get-HilField $st 'lastSampleUtc'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal -bor [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$last)) {
        $res.Why = 'observer status unavailable: no valid lastSampleUtc'; return $res }
    $age = ($now - $last).TotalSeconds
    if ($age -gt $StatusMaxAgeSeconds) { $res.Why = ("observer status is {0:N0}s old (limit {1}s): the observer is not observing now" -f $age, $StatusMaxAgeSeconds); return $res }
    $dropped = Get-HilField $st 'logDropped'; $failures = Get-HilField $st 'logWriteFailures'; $stall = Get-HilField $st 'logStalledSeconds'
    if ($null -eq $dropped -or $null -eq $failures -or $null -eq $stall) { $res.Why = 'observer evidence persistence not reported (observer without durable log sink)'; return $res }
    if ([int]$dropped -gt 0 -or [int]$failures -gt 0) { $res.Why = "observer evidence not fully persisted: $dropped record(s) dropped, $failures write failure(s)"; return $res }
    if ([double]$stall -gt $LogStallToleranceSeconds) { $res.Why = "observer evidence not persisted: log sink stalled $($stall)s"; return $res }
    # 2. open management outage and its preserved evidence
    $mg = @((Get-HilList (Get-HilField $st 'openAnomalies')) | Where-Object { [string]$_.key -eq 'management-lost|host' }) | Select-Object -First 1
    if ($null -eq $mg) { $res.Why = 'no open management outage reported by the observer'; return $res }
    $inc = [string]$mg.incident; $res.Incident = $inc
    $id = Join-Path (Join-Path $OutDir 'incidents') $inc
    try { $ij = Get-Content -LiteralPath (Join-Path $id 'incident.json') -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { $res.Why = "incident $inc evidence not preserved: incident.json unavailable ($($_.Exception.Message))"; return $res }
    $ctx = Get-HilField $ij 'context'; $base = Get-HilField $ctx 'baseline'
    if ($null -eq $base) { $res.Why = "incident $inc has no recorded baseline"; return $res }
    $res.Baseline = $base
    $lc = @(try { Get-Content -LiteralPath (Join-Path $id 'lifecycle.jsonl') -ErrorAction Stop } catch { })
    $snap = @($lc | Where-Object { $_ -match '"event"\s*:\s*"snapshot-completed"' })
    if ($snap.Count -eq 0) { $res.Why = "incident $inc has no completed snapshot (pre-intervention evidence not preserved)"; return $res }
    # 3. one attempt per incident
    try { $null = Get-Item -LiteralPath (Join-Path $id 'recovery-attempt.json') -Force -ErrorAction Stop; $res.Why = "recovery already attempted for incident $inc"; return $res }
    catch [System.Management.Automation.ItemNotFoundException] { }
    catch { $res.Why = "recovery attempt record of incident $inc cannot be verified: $($_.Exception.Message)"; return $res }
    # 4. HIL lock: confirmed absent, or (under the lock) held by this recovery
    if ($null -eq $HeldBy) {
        $ls = Get-HilLockState -Path $LockPath
        if ($ls.State -ne 'none') { $res.Why = "HIL lock is $($ls.State): $($ls.Why) $($ls.Id)".Trim(); return $res }
    } else {
        $held = Test-AvbHilLockHeld -Owner $HeldBy -Path $LockPath
        if (-not $held.Ok) { $res.Why = "HIL lock not held by this recovery: $($held.Why)"; return $res }
    }
    # 5. own measurement
    $as = Get-HilNetAssessment -Baseline $base -Current $sample
    if (-not $as.Anomalies.Contains('management-lost|host')) {
        $how = if (@($as.Unknown) -contains 'management-lost|host') { 'connectivity unmeasured or inconclusive' } else { 'an interface has IPv4 Internet connectivity' }
        $res.Why = "management outage not confirmed by this tool's own measurement ($how)"; return $res }
    # 6. target
    $res.Candidates = Get-HilRecoveryCandidates -Baseline $base -Current $sample
    if ($res.Candidates.Count -eq 0) { $res.Why = 'no eligible target: no baseline Internet-connected adapter is now Up, enabled, media connected and routed'; return $res }
    $res.Target = $res.Candidates[0]; $res.Ok = $true
    return $res
}

function Save-HilRecJson([string]$Path, $Record) {
    $tmp = "$Path.tmp-$PID"
    ($Record | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Complete-HilRecovery {
    param($Rec, [string]$OutDir, [string]$Decision, [string]$Why)
    $Rec.decision = $Decision; $Rec.why = $Why; $Rec.endedUtc = (Get-HilRecNow).ToString('o')
    $dir = Join-Path $OutDir 'recovery'
    try {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Save-HilRecJson (Join-Path $dir ('{0}-{1}-{2}.json' -f (Get-HilRecNow).ToString('yyyyMMddTHHmmssfff'), $Decision, (Get-Random))) $Rec
    } catch { Write-Warning "decision record not written: $($_.Exception.Message)" }
    return @{ Decision = $Decision; Why = $Why; Incident = $Rec.incident; Target = $Rec.target; Record = $Rec }
}

function Invoke-HilNetRecovery {
    param([string]$OutDir, [string]$LockPath, [int]$PersistSeconds = 120, [int]$IntervalSeconds = 5, [int]$GapToleranceSeconds = 10,
          [int]$StatusMaxAgeSeconds = 60, [int]$LogStallToleranceSeconds = 5, [int]$VerifySeconds = 120, [switch]$Execute)
    $t0 = Get-HilRecNow
    $rec = [ordered]@{ schema = 'avb-hil-netrec-decision/1'; host = $env:COMPUTERNAME; mode = $(if ($Execute) { 'execute' } else { 'dry-run' })
                       startedUtc = $t0.ToString('o'); endedUtc = ''; decision = ''; why = ''; incident = ''; target = $null; candidates = @()
                       window = [ordered]@{ persistSeconds = $PersistSeconds; intervalSeconds = $IntervalSeconds; samples = 0; firstUtc = ''; lastUtc = '' }
                       lockOwner = $null; underLock = $null; action = $null; verification = $null; lockRelease = $null }
    $ck = @{ OutDir = $OutDir; LockPath = $LockPath; StatusMaxAgeSeconds = $StatusMaxAgeSeconds; LogStallToleranceSeconds = $LogStallToleranceSeconds }
    # 7. persistence window
    $prev = $null; $chk = $null
    while ($true) {
        $chk = Test-HilRecConditions @ck
        $rec.window.samples++
        if (-not $rec.window.firstUtc) { $rec.window.firstUtc = $chk.Utc.ToString('o') }
        $rec.window.lastUtc = $chk.Utc.ToString('o')
        if ($chk.Incident) { $rec.incident = $chk.Incident }
        if ($null -ne $prev -and ($chk.Utc - $prev).TotalSeconds -gt ($IntervalSeconds + $GapToleranceSeconds)) {
            return (Complete-HilRecovery $rec $OutDir 'REFUSED' ("sampling gap of {0:N0}s in the persistence window" -f ($chk.Utc - $prev).TotalSeconds)) }
        $prev = $chk.Utc
        if (-not $chk.Ok) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' $chk.Why) }
        if ($rec.incident -ne $chk.Incident) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' 'the outage incident changed during the persistence window') }
        if (($chk.Utc - $t0).TotalSeconds -ge $PersistSeconds) { break }
        & $script:HilRecSleep $IntervalSeconds
    }
    $rec.target = $chk.Target; $rec.candidates = @($chk.Candidates)
    if (-not $Execute) {
        return (Complete-HilRecovery $rec $OutDir 'WOULD_RECOVER' ("all conditions held for {0}s; dry run: no lock taken, no adapter changed (-Execute performs one cycle of {1})" -f $PersistSeconds, $chk.Target.id)) }
    # Exclusive ownership, revalidation, one bounded cycle, verification.
    $e = & $script:HilRecEnterLock "netrec $($rec.incident)" $LockPath
    if (-not $e.Ok) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' "HIL lock could not be acquired exclusively: $($e.Why)") }
    $owner = $e.Owner; $rec.lockOwner = $owner
    $decision = 'REFUSED'; $why = ''; $marker = ''
    try {
        $u = Test-HilRecConditions @ck -HeldBy $owner
        $rec.underLock = [ordered]@{ ok = $u.Ok; why = $u.Why; utc = $u.Utc.ToString('o'); target = $u.Target }
        if (-not $u.Ok) { $why = "under the lock: $($u.Why)" }
        elseif ($u.Incident -ne $rec.incident) { $why = 'under the lock: the outage incident changed' }
        else {
            $rec.target = $u.Target
            $marker = Join-Path (Join-Path (Join-Path $OutDir 'incidents') $rec.incident) 'recovery-attempt.json'
            $created = $false
            try {
                $fs = [System.IO.File]::Open($marker, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $fs.Dispose(); $created = $true
            } catch { $why = "recovery attempt record not created ($($_.Exception.Message)); no action"; $marker = '' }
            if ($created) {
                $rec.decision = 'ATTEMPTING'; Save-HilRecJson $marker $rec
                $act = & $script:HilRecCycle $rec.target
                $rec.action = $act
                if (-not $act.Ok) {
                    $decision = 'ESCALATED'; $why = "adapter cycle of $($rec.target.id) failed: $($act.Why); operator action required (no second attempt)"
                } else {
                    $v0 = Get-HilRecNow; $n = 0; $up = @()
                    while ($true) {
                        $s = & $script:HilRecSample; $n++
                        $up = @((Get-HilList (Get-HilField $s 'connectivity')) | Where-Object { [string]$_.ipv4 -eq 'Internet' } | ForEach-Object { $_.ifIndex })
                        if ($up.Count -gt 0 -or ((Get-HilRecNow) - $v0).TotalSeconds -ge $VerifySeconds) { break }
                        & $script:HilRecSleep $IntervalSeconds
                    }
                    $rec.verification = [ordered]@{ connected = ($up.Count -gt 0); internetIfIndex = @($up); samples = $n; seconds = [math]::Round(((Get-HilRecNow) - $v0).TotalSeconds, 1) }
                    if ($up.Count -gt 0) { $decision = 'RECOVERED'; $why = "IPv4 Internet connectivity restored (ifIndex $($up -join ',')) after one cycle of $($rec.target.id)" }
                    else { $decision = 'ESCALATED'; $why = "management connectivity not restored within $($VerifySeconds)s after one cycle of $($rec.target.id); operator action required (no second attempt)" }
                }
            }
        }
    } catch {
        if ($marker) { $decision = 'ESCALATED'; $why = "recovery interrupted: $($_.Exception.Message); operator action required (no second attempt)" }
        else { $decision = 'REFUSED'; $why = "recovery check failed: $($_.Exception.Message)" }
    } finally {
        $rec.lockRelease = Exit-AvbHilLock -Owner $owner -Path $LockPath
    }
    if (-not $rec.lockRelease.Ok) { $why = "$why; HIL lock NOT released ($($rec.lockRelease.Why)): operator action required".TrimStart('; ') }
    $out = Complete-HilRecovery $rec $OutDir $decision $why
    if ($marker) { try { Save-HilRecJson $marker $rec } catch { Write-Warning "recovery attempt record not updated: $($_.Exception.Message)" } }
    return $out
}

if ($MyInvocation.InvocationName -ne '.') {
    $r = Invoke-HilNetRecovery -OutDir $OutDir -LockPath $LockPath -PersistSeconds $PersistSeconds -IntervalSeconds $IntervalSeconds -GapToleranceSeconds $GapToleranceSeconds `
                               -StatusMaxAgeSeconds $StatusMaxAgeSeconds -LogStallToleranceSeconds $LogStallToleranceSeconds -VerifySeconds $VerifySeconds -Execute:$Execute
    Write-Host ("[{0}] {1}: {2}" -f [DateTime]::UtcNow.ToString('o'), $r.Decision, $r.Why)
    exit $(switch ($r.Decision) { 'WOULD_RECOVER' { 0 } 'RECOVERED' { 0 } 'ESCALATED' { 2 } default { 3 } })
}
