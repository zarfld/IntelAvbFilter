# Invoke-HilNetRecovery.ps1 - controlled management recovery (#562, #566).
# The observer automatically invokes -Execute. Standalone diagnostic evaluation defaults to dry run.
# Native worker is not killed on timeout; unsettled recovery retains non-reclaimable exclusion.
# No driver changes or runner termination. One lock acquisition per intervention. Physical acceptance pending.
#
# Conditions - all of them, each from a successful query; any failure, doubt or change REFUSES (operator decides):
#   1. Observer status (%ProgramData%\IntelAvbFilter-hil-netmon\status.json) readable and fresh (-StatusMaxAgeSeconds), its
#      evidence persisted (no dropped records, no write failures, log sink not stalled).
#   2. The observer reports an open 'management-lost|host' anomaly; its incident folder holds incident.json with the baseline
#      and a completed snapshot (pre-intervention evidence preserved, #561/#566).
#   3. Host journal permits a new target within the budget. Pending operations always block.
#   4. HIL machine lock CONFIRMED absent (Get-HilLockState 'none').  Active, stale, unreadable and indeterminate ownership refuse.
#      Runner/worker processes are deliberately not a condition (Q 2026-12-18): the worker outlives the lock by minutes
#      (69 s / 34 min observed, uploading after cancellation); waiting for it forfeits the chance to reconnect in time.  The
#      lock is released by the job's always() step after its test steps ended (runs 50303596433, 50312875877).
#   5. This tool's OWN fresh sample confirms the management outage against the incident's baseline (Get-HilNetAssessment):
#      unmeasured or inconclusive connectivity is not confirmation.  The observer's recoveryCandidate is never relied upon.
#   6. A target exists, selected by capability and stable identity (InterfaceGuid), never by NIC model: an adapter that at
#      baseline was Up with a default route and IPv4 Internet connectivity, and now is Up, administratively Up, media Connected
#      and still has a default route, with failed runner transport.  Lowest current route metric first, then the identity.
#   7. Conditions 1-6 hold in every sample for -PersistSeconds, sampled every -IntervalSeconds without a sampling gap.
# Output: recovery\<UTC>-<decision>-<nonce>.json under -OutDir.
# WOULD_RECOVER (0) means a diagnostic candidate only. ESCALATED (2) records unresolved verification or unsafe settlement.
# REFUSED (3) means no authorized intervention; RECOVERED (0) requires independently verified management and runner communication.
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
    [string]$RunnerRoot = 'C:\actions-runner',
    [string]$ExpectedIncident = '',
    [switch]$Execute
)

# Reuse: lock state, network sample and assessment of the observer (#566) and the machine lock (HilLock.ps1).
. (Join-Path $PSScriptRoot 'Watch-HilNetwork.ps1') -OutDir $OutDir -LockPath $LockPath -IntervalSeconds $IntervalSeconds -GapToleranceSeconds $GapToleranceSeconds -RunnerRoot $RunnerRoot -NoConsole
. (Join-Path $PSScriptRoot '..\lib\HilLock.ps1')

# Injection points (offline tests replace them).
$script:HilRecClock = { [DateTime]::UtcNow }
$script:HilRecSleep = { param([double]$s) Start-Sleep -Milliseconds ([int]($s * 1000)) }
$script:HilRecSample = { Invoke-HilRecBoundedSample }
$script:HilRecEnterLockDefault = { param([string]$Label, [string]$Path)
    # Non-blocking; every existing owner counts as alive: this tool never takes over or removes another owner's lock.
    Enter-AvbHilLock -Kind 'recovery' -Label $Label -Path $Path -WaitSeconds 0 -IsProcessAlive { param([int]$Id) $true } -IsCiJobActive { param($o) $true } -Sleep { param([int]$s) } }
$script:HilRecEnterLock = $script:HilRecEnterLockDefault
$script:HilRecPhysicalCycle = { param($Target, $Owner, $LockPath, $Marker) Invoke-HilRecPhysicalCycle $Target $Owner $LockPath $Marker }
$script:HilRecIndependentProbe = { param($Since, $Detected, $Path) Get-HilRecIndependentEvidence $Since $Detected $Path }

function Get-HilRecoveryPlan($State, [datetime]$Now, $Candidates, [switch]$Worker) {
    $plan = @{ block = ''; sequence = 1; used = @(); startedUtc = $Now.ToString('o'); candidates = @($Candidates) }
    if (-not $State) { return $plan }
    $start = ConvertFrom-HilRecUtc $State.startedUtc
    $last = ConvertFrom-HilRecUtc $State.updatedUtc
    if ($Now -lt $last -or $last -lt $start) { throw 'recovery journal clock regression' }
    $plan.sequence = $State.sequence + 1
    $used = @($State.used)
    # Resume immediately after the previous target, even on a new budget.
    $cursor = [array]::IndexOf(@($Candidates | ForEach-Object { $_.id }), $used[-1])
    if ($cursor -ge 0 -and $cursor -lt $Candidates.Count - 1) {
        $Candidates = @($Candidates[($cursor+1)..($Candidates.Count-1)]) + @($Candidates[0..$cursor])
        $plan.candidates = $Candidates
    }
    if ($Worker) {
        if ($State.phase -ne 'pending') { throw 'missing worker reservation' }
        $plan.candidates = @($Candidates | Where-Object { $_.id -eq $used[-1] })
        if ($plan.candidates.Count -ne 1) { $plan.block = 'reserved target no longer eligible' }
        return $plan
    } elseif ($State.phase -eq 'pending') {
        $plan.block = 'outstanding recovery reservation'
        return $plan
    } elseif (($Now - $last).TotalSeconds -ge $script:HilRecoveryCooldown) {
        return $plan
    } elseif ($State.phase -eq 'cooldown' -or $used.Count -ge $script:HilRecoveryLimit -or
              ($Now - $start).TotalSeconds -ge $script:HilRecoveryWindow) {
        $plan.block = 'recovery budget exhausted; cooldown'
        return $plan
    }
    $plan.used = $used
    $plan.startedUtc = $State.startedUtc
    $plan.candidates = @($Candidates | Where-Object { $used -notcontains $_.id })
    if (-not $plan.candidates.Count) { $plan.block = 'eligible adapters exhausted; cooldown' }
    return $plan
}

function Get-HilRecNow { return [datetime](& $script:HilRecClock) }

# Read-only providers can hang too. Do not block lock release after a settled cycle
# by waiting for a stuck query or synchronously disposing its runspace on timeout.
function Invoke-HilRecBoundedSample {
    param([int]$TimeoutMilliseconds = 10000, [scriptblock]$Query = {
        param($Snapshot, $Root, $Runner)
        $ErrorActionPreference = 'Stop'
        . $Snapshot -OutDir $Root
        Get-HilNetSample -ManagementRoot $Runner
    })
    $ps = [powershell]::Create()
    $pending = $null
    try {
        $snapshot = Join-Path $PSScriptRoot 'Get-HilNetworkSnapshot.ps1'
        [void]$ps.AddScript($Query.ToString()).AddArgument($snapshot).AddArgument($OutDir).AddArgument($RunnerRoot)
        $pending = $ps.BeginInvoke()
        if (-not $pending.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)) {
            [void]$ps.BeginStop($null, $null)
            throw 'read-only network sample deadline exceeded'
        }
        $items = $ps.EndInvoke($pending)
        if ($ps.HadErrors -or $items.Count -ne 1) { throw 'network sample failed or ambiguous' }
        return $items[0]
    } finally { if (-not $pending -or $pending.IsCompleted) { $ps.Dispose() } }
}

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
        if ($cc.ContainsKey($id) -and $cc[$id].Rank -eq 4 -and -not (Get-HilField $Current 'management')) { continue }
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

function ConvertFrom-HilRecUtc($Value) {
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    if ($Value -isnot [string] -or $Value -cnotmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,7})?Z$') { throw 'invalid UTC timestamp' }
    return [datetime]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
}

# The observer can fall back to ifIndex for diagnostics. A recovery target cannot.
function Assert-HilRecInventory($Sample) {
    $ids = @{}; $indices = @{}
    foreach ($a in $Sample.adapters) {
        $guid = [guid]$a.id
        if ($guid -eq [guid]::Empty -or $ids.ContainsKey($guid) -or $indices.ContainsKey($a.ifIndex)) { throw 'ambiguous adapter identity' }
        $ids[$guid] = $true; $indices[$a.ifIndex] = $true
    }
    if (-not $ids.Count) { throw 'missing adapter identity' }
}

# #561 emits snapshot-completed even for a stopped job. Check the original incident,
# collector result, manifest and actual files together, including during revalidation.
# Always close the handle before parsing. A rejected record must not block
# subsequent appends from the observer, including the fresh capture.
function Read-HilRecLifecycle($Dir) {
    $reader = Open-HilRecStatus (Join-Path $Dir 'lifecycle.jsonl')
    try { while ($null -ne ($line = $reader.ReadLine())) { $line } }
    finally { $reader.Dispose() }
}

function Read-HilRecSnapshot($Dir, $Anomaly, $Now, $WindowStart, $Evidence = $null) {
    $ErrorActionPreference = 'Stop'
    if ($Evidence -and $Evidence.folder) {
        # The refresh has its own collector history. Keep checking gaps and closure
        # on the original timeline, where observation continues during confirmation.
        foreach ($line in (Read-HilRecLifecycle $Dir)) {
            $event = ConvertFrom-Json -InputObject $line
            if ($event.event -eq 'closed' -or ($event.event -eq 'recovered' -and $event.key -eq 'management-lost|host')) {
                throw 'management incident already recovered'
            }
            if ($event.event -eq 'gap' -and $WindowStart -and (ConvertFrom-HilRecUtc $event.utc) -ge $WindowStart) {
                throw 'observer sampling gap during confirmation'
            }
        }
        $Dir = Join-Path $Dir $Evidence.folder
    }
    $ij = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $Dir 'incident.json')))
    $ctx = $ij.context
    $key = 'management-lost|host'
    if ($ij.schema -cne 'avb-hil-netmon-incident/1' -or $ij.host -isnot [string] -or $ij.host -ne $env:COMPUTERNAME -or
        $ctx.incident -isnot [string] -or $ctx.incident -cne $Anomaly.incident -or -not (Get-HilField $ctx.incidentAnomalies $key)) {
        throw 'wrong host, schema or management incident identity' }
    if (-not $ctx.baseline) { throw 'missing baseline' }
    Assert-HilRecInventory $ctx.baseline
    $onset = ConvertFrom-HilRecUtc $Anomaly.onsetUtc
    Assert-HilRecInventory $ij.current
    if ((ConvertFrom-HilRecUtc $ctx.baseline.utc) -gt $onset) { throw 'baseline postdates outage' }
    foreach ($sample in $ctx.baseline, $ij.current) {
        foreach ($field in 'adapters', 'connectivity', 'defaultRoutes', 'ipv4') {
            if ((Get-HilField $sample $field) -isnot [array]) { throw "missing or invalid $field in snapshot" }
        }
    }
    $detected = ConvertFrom-HilRecUtc $ij.detectedUtc
    $captured = ConvertFrom-HilRecUtc $ij.current.utc
    if ($captured -lt $onset -or $captured -gt $detected -or $detected -gt $Now -or
        -not (Get-HilNetAssessment $ctx.baseline $ij.current).Anomalies.Contains($key)) { throw 'invalid outage capture' }

    $opened = $false; $started = $false; $completed = $false
    foreach ($line in (Read-HilRecLifecycle $Dir)) {
        $entry = ConvertFrom-Json -InputObject $line
        $utc = ConvertFrom-HilRecUtc $entry.utc
        if (($utc -gt $Now -and $utc -gt (Get-HilRecNow)) -or $entry.event -isnot [string] -or -not $entry.event) { throw 'invalid lifecycle event' }
        switch -CaseSensitive ($entry.event) {
            'onset-reference' {
                if (-not $Evidence -or -not $Evidence.folder -or $opened -or $entry.incident -cne $Anomaly.incident -or
                    $entry.key -cne $key -or (ConvertFrom-HilRecUtc $entry.onsetUtc) -ne $onset) { throw 'invalid refresh origin' }
                $opened = $true
            }
            'onset' {
                if ($Evidence -and $Evidence.folder) { throw 'refresh requires onset-reference' }
                if ($entry.incident -cne $Anomaly.incident) { throw 'wrong incident onset' }
                if ($entry.key -ceq $key) {
                    if ($opened -or $utc -ne $onset) { throw 'ambiguous management onset' }
                    $opened = $true
                }
            }
            'snapshot-started' {
                if (-not $opened -or $started -or $utc -lt $onset -or $utc -gt $detected) { throw 'invalid collector start' }
                if ($Evidence) {
                    foreach ($field in 'dropped','writeFailures') {
                        $n = Get-HilField $entry $field
                        if (($n -isnot [int] -and $n -isnot [long]) -or $n -ne $Evidence.$field) { throw 'capture counters do not cover evidence loss' }
                    }
                    if ($WindowStart -and $utc -gt $WindowStart) { throw 'capture changed during confirmation' }
                }
                $started = $true
            }
            'snapshot-completed' {
                if (-not $started -or $completed -or $utc -lt $detected -or $entry.outcome -isnot [string] -or
                    $entry.outcome -cne 'Completed' -or $entry.errors -isnot [string] -or $entry.errors.Length) { throw 'collector unsuccessful or ambiguous' }
                $completed = $true
            }
            'recovered' { if ($entry.key -ceq $key) { throw 'management incident already recovered' } }
            'gap' { if ($null -ne $WindowStart -and $utc -ge $WindowStart) { throw 'observer sampling gap during confirmation' } }
            'closed' { throw 'incident closed' }
            'snapshot-skipped' { throw 'collector skipped' }
            'snapshot-not-collected' { throw 'collector did not run' }
        }
    }
    if (-not $completed) { throw 'no completed collector' }
    $history = [IO.File]::ReadAllText((Join-Path $Dir 'history.json'))
    if ($history -notmatch '^\s*\[') { throw 'missing sample history' }
    $previous = $null
    foreach ($point in (ConvertFrom-Json -InputObject $history)) {
        $at = ConvertFrom-HilRecUtc $point.utc
        if (($null -ne $previous -and $at -le $previous) -or $at -gt $captured) { throw 'invalid sample history timestamps' }
        $previous = $at
    }
    # Watch-HilNetwork appends the current sample before dispatching the collector.
    if ($previous -ne $captured) { throw 'sample history does not end at capture' }
    $manifest = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $Dir 'probes.json')))
    if (@($manifest.PSObject.Properties).Count -ne $script:HilNetProbes.Count) { throw 'incomplete or unexpected probe results' }
    foreach ($name in $script:HilNetProbes.Keys) {
        $result = Get-HilField $manifest $name
        if ($result -isnot [string] -or $result -cne 'OK') { throw "missing or failed probe $name" }
        $output = [IO.File]::ReadAllText((Join-Path $Dir $name))
        if ([string]::IsNullOrWhiteSpace($output) -or $output -match '^\s*receive failed:') { throw "no preserved output for $name" }
    }
    return $ctx.baseline
}

# The publisher replaces the path, never edits a generation in place. Allow
# replacement while reading one complete generation from a single handle.
function Open-HilRecStatus([string]$Path) {
    $stream = [IO.File]::Open($Path, 'Open', 'Read', ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try { return [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false, $true)) }
    catch { $stream.Dispose(); throw }
}

# Conditions 1-6 with one fresh sample.  -HeldBy: the lock owner this recovery holds (revalidation under the lock).
# @{ Ok; Why; Incident; Baseline; Target; Candidates; Sample; Utc }
function Test-HilRecConditions {
    param([string]$OutDir, [string]$LockPath, [int]$StatusMaxAgeSeconds, [int]$LogStallToleranceSeconds, $HeldBy = $null, $WindowStart = $null, [string]$AttemptIncident = '')
    $ErrorActionPreference = 'Stop'
    $res = @{ Ok = $false; Why = ''; Incident = ''; Baseline = $null; Target = $null; Candidates = @(); Sample = $null; Utc = $null }
    $sample = & $script:HilRecSample
    $now = Get-HilRecNow; $res.Sample = $sample; $res.Utc = $now
    # 1. observer status
    $sp = Join-Path $OutDir 'status.json'
    # Five opens at most, 200 ms total backoff. Never reuse a previous sample.
    # File.Replace can momentarily hide the path. Only sharing or lock
    # violations (Win32 32/33) qualify for reevaluation after local retries.
    for ($read = 1; $read -le 5; $read++) {
        try {
            $reader = Open-HilRecStatus $sp
            try { $json = $reader.ReadToEnd() } finally { $reader.Dispose() }
            break
        } catch {
            $err = $_.Exception.GetBaseException()
            $busy = $err -is [IO.IOException] -and $err.HResult -in 0x80070020, 0x80070021
            if (($busy -or $err -is [IO.FileNotFoundException]) -and $read -lt 5) {
                & $script:HilRecSleep 0.05
                continue
            }
            $res.StatusBusy = $busy
            $res.Why = "observer status unavailable after $read read(s): $($err.Message)"
            return $res
        }
    }
    try { $st = ConvertFrom-Json -InputObject $json -ErrorAction Stop }
    catch { $res.Why = "observer status unavailable: unreadable ($($_.Exception.Message))"; return $res }
    # A fresh publication may have raced the sample. Compare against the read time.
    $now = Get-HilRecNow
    try {
        $last = ConvertFrom-HilRecUtc $st.lastSampleUtc
        $written = ConvertFrom-HilRecUtc $st.utc
    } catch { $res.Why = 'observer status unavailable: invalid timestamp'; return $res }
    $age = ($now - $last).TotalSeconds
    if ($age -lt 0 -or $written -gt $now -or $written -lt $last) { $res.Why = 'observer status has future or inconsistent timestamps'; return $res }
    if ($age -gt $StatusMaxAgeSeconds) { $res.Why = "observer status is $age seconds old"; return $res }
    foreach ($field in 'logQueue', 'logDropped', 'logWriteFailures') {
        $count = Get-HilField $st $field
        if (($count -isnot [int] -and $count -isnot [long]) -or $count -lt 0 -or ($field -eq 'logQueue' -and $count -ne 0)) { $res.Why = "observer evidence not fully persisted: $field"; return $res }
    }
    $stall = Get-HilField $st 'logStalledSeconds'
    if (($stall -isnot [double] -and $stall -isnot [int]) -or $stall -lt 0 -or $stall -gt $LogStallToleranceSeconds -or
        $st.connectivityMeasured -isnot [bool] -or -not $st.connectivityMeasured) { $res.Why = 'observer evidence stalled or unmeasured'; return $res }
    # 2. open management outage and its preserved evidence
    $mg = @($st.openAnomalies | Where-Object { $_.key -ceq 'management-lost|host' })
    if ($mg.Count -ne 1) { $res.Why = 'no open management outage uniquely identified'; return $res }
    $inc = $mg[0].incident
    if ($inc -isnot [string] -or $inc -cnotmatch '^\d{8}T\d{9}Z-\d+\z' -or $st.openIncidents -cnotcontains $inc) {
        $res.Why = 'invalid incident identity'; return $res }
    $res.Incident = $inc
    $res.OnsetUtc = $mg[0].onsetUtc
    if ($AttemptIncident -and $inc -cne $AttemptIncident) { $res.Why = 'worker incident changed'; return $res }
    $id = Join-Path (Join-Path $OutDir 'incidents') $inc
    try {
        $evidence = Get-HilField $st evidence
        if ($evidence) {
            if ($evidence.incident -cne $inc -or $evidence.ready -isnot [bool] -or -not $evidence.ready -or
                $evidence.folder -isnot [string] -or $evidence.folder -cnotmatch '^(refresh-[0-9a-f]{32})?\z' -or
                $evidence.dropped -isnot [int] -or $evidence.dropped -ne $st.logDropped -or
                $evidence.writeFailures -isnot [int] -or $evidence.writeFailures -ne $st.logWriteFailures) {
                throw 'current evidence incomplete or mismatched'
            }
        } elseif ($st.logDropped -or $st.logWriteFailures) { throw 'unaccounted observer evidence loss' }
        $res.Evidence = $evidence
        $base = Read-HilRecSnapshot $id $mg[0] $now $WindowStart $evidence
        Assert-HilRecInventory $sample
        foreach ($field in 'ipv4','defaultRoutes','adapters') {
            if ((Get-HilField $sample $field) -isnot [array] -or (Get-HilField (Get-HilField $sample measurementErrors) $field)) {
                throw "unmeasured $field"
            }
        }
    } catch { $res.Why = "incident $inc snapshot evidence invalid: $($_.Exception.Message)"; return $res }
    $res.Baseline = $base
    # 3. one attempt per incident
    $state = Read-HilRecoveryState $OutDir
    if (-not $AttemptIncident -and (-not $state -or $state.incident -ne $inc)) {
        try { $null = Get-Item -LiteralPath (Join-Path $id 'recovery-attempt.json') -Force -ErrorAction Stop; $res.Why = "recovery already attempted for incident $inc"; return $res }
        catch [System.Management.Automation.ItemNotFoundException] { }
        catch { $res.Why = "recovery attempt record of incident $inc cannot be verified: $($_.Exception.Message)"; return $res }
    }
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
    if ($state -and $state.phase -eq 'pending' -and -not $AttemptIncident) {
        $res.Why = 'recovery already attempted; outstanding reservation'; return $res
    }
    $res.Plan = Get-HilRecoveryPlan $state $now $res.Candidates -Worker:([bool]$AttemptIncident -and [bool]$state)
    if ($res.Plan.block) { $res.Why = $res.Plan.block; return $res }
    $res.Target = $res.Plan.candidates[0]; $res.Ok = $true
    return $res
}

# Repeat the same evidence, current incident and ownership checks in the native process.
# Only this path has already read its exclusive ATTEMPTING marker.
function Test-HilRecWorkerConditions($Root, $LockPath, $Intent) {
    $check = Test-HilRecConditions -OutDir $Root -LockPath $LockPath -HeldBy $Intent.lockOwner -AttemptIncident $Intent.incident `
        -StatusMaxAgeSeconds $Intent.window.statusMaxAgeSeconds -LogStallToleranceSeconds $Intent.window.logStallToleranceSeconds `
        -WindowStart (ConvertFrom-HilRecUtc $Intent.window.firstUtc)
    if (-not $check.Ok) { return $check }
    $age = ((Get-HilRecNow) - (ConvertFrom-HilRecUtc $Intent.underLock.utc)).TotalSeconds
    if ($age -lt 0 -or $age -gt ($Intent.window.intervalSeconds + $Intent.window.gapToleranceSeconds)) {
        return @{ Ok = $false; Why = 'worker sampling gap or clock regression' }
    }
    if (Get-HilField $Intent 'sequence') {
        $path = Get-HilField $check.Sample management
        if (-not $path -or $path.reachable -isnot [bool] -or $path.reachable) {
            return @{ Ok = $false; Why = 'management outage unconfirmed at worker' }
        }
        $state = Read-HilRecoveryState $Root
        if (-not $state -or $state.phase -ne 'pending' -or $state.sequence -ne $Intent.sequence -or
            $state.incident -ne $Intent.incident -or $state.used[-1] -ne $Intent.target.id) {
            return @{ Ok = $false; Why = 'invalid worker reservation' }
        }
    }
    if ($check.Target.id -cne $Intent.target.id) { return @{ Ok = $false; Why = 'worker target changed' } }
    return $check
}

function Save-HilRecJson([string]$Path, $Record) {
    $ErrorActionPreference = 'Stop'
    $tmp = "$Path.$([guid]::NewGuid()).tmp"
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Record -Depth 8))
    # Replace atomically, never remove the exclusive attempt marker on failure.
    $stream = [IO.File]::Open($tmp, 'CreateNew', 'Write', 'None')
    try {
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) }
    else { [IO.File]::Move($tmp, $Path) }
}

function Write-HilRecAttempt($Path, $Record) {
    $ErrorActionPreference = 'Stop'
    $expected = ConvertTo-Json -InputObject $Record -Depth 8
    Save-HilRecJson $Path $Record
    if (-not [string]::Equals([IO.File]::ReadAllText($Path), $expected, [StringComparison]::Ordinal)) {
        throw 'attempt record verification failed' }
}

function Complete-HilRecovery {
    param($Rec, [string]$OutDir, [string]$Decision, [string]$Why)
    $Rec.decision = $Decision; $Rec.why = $Why; $Rec.endedUtc = (Get-HilRecNow).ToString('o')
    $Rec.phase = if ($Rec.lockRelease -and -not $Rec.lockRelease.Ok) { 'UNSETTLED' }
                 elseif ($Decision -eq 'RECOVERED') { 'VERIFIED_RECOVERY' }
                 elseif ($Rec.attempted) { 'ATTEMPTED' }
                 elseif ($Decision -eq 'REFUSED' -and $Rec.statusBusy) { 'TRANSIENT_PRE_ACTION' }
                 elseif ($Decision -eq 'REFUSED') { 'SAFETY_REFUSAL' }
                 else { $Decision }
    $dir = Join-Path $OutDir 'recovery'
    try {
        New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
        Save-HilRecJson (Join-Path $dir ('{0}-{1}-{2}.json' -f (Get-HilRecNow).ToString('yyyyMMddTHHmmssfff'), $Decision, (Get-Random))) $Rec
    } catch {
        $Rec.decision = $Decision = 'ESCALATED'
        $Rec.why = $Why = "$Why; decision record not written: $($_.Exception.Message); operator action required"
    }
    # The observer reads only its own child's summary. Keep the full decision above,
    # including early refusals before a first qualifying sample or lock acquisition.
    if ($Rec.mode -eq 'execute' -and $Rec.dispatchIncident -cmatch '^\d{8}T\d{9}Z-\d+\z') {
        try {
            $folder = Join-Path (Join-Path $OutDir 'incidents') $Rec.dispatchIncident
            Save-HilRecJson (Join-Path $folder 'recovery-evaluation.json') ([ordered]@{
                incident = $Rec.dispatchIncident; pid = $PID; decision = $Decision; why = $Why; endedUtc = $Rec.endedUtc
                phase = $Rec.phase; attempted = $Rec.attempted; reassessUtc = $Rec.reassessUtc })
        } catch { Write-Warning "observer summary unavailable: $($_.Exception.Message)" }
    }
    return @{ Decision = $Decision; Why = $Why; Incident = $Rec.incident; Target = $Rec.target; Record = $Rec }
}

# Keep sampling within the deadline until restoration and both independent signals agree.
function Get-HilRecVerification($Target, $VerifySeconds, $IntervalSeconds, $Since = $null, $Detected = $null) {
    $start = Get-HilRecNow
    $v = [ordered]@{ adapterRestored = $null; windowsInternet = $null; internetIfIndex = @()
                     managementReachable = $null; runnerReconnected = $null; jobOutcome = 'unknown'
                     samples = 0; seconds = 0; timedOut = $false }
    do {
        $s = & $script:HilRecSample
        $v.samples++
        $v.seconds = ((Get-HilRecNow) - $start).TotalSeconds
        $v.timedOut = $v.seconds -gt $VerifySeconds
        $adapter = @($s.adapters | Where-Object { $_.id -eq $Target.id })
        if ($adapter.Count -eq 1) { $v.adapterRestored = $adapter[0].admin -eq 'Up' -and $adapter[0].status -eq 'Up' -and $adapter[0].media -eq 'Connected' }
        else { $v.adapterRestored = $null }
        $v.link = $v.adapterRestored
        $v.route = $false; $v.address = $false
        if ($adapter.Count -eq 1) {
            $index = $adapter[0].ifIndex
            $v.route = @($s.defaultRoutes | Where-Object { $_ -and $_.ifIndex -eq $index -and $_.nextHop }).Count -gt 0
            $v.address = @($s.ipv4 | Where-Object { $_ -and $_.ifIndex -eq $index -and $_.ip -and $_.ip -notmatch '^(169\.254\.|127\.|0\.)' }).Count -gt 0
        }
        $v.adapterRestored = $v.link -and $v.route -and $v.address
        if ($null -ne $s.connectivity) {
            $v.internetIfIndex = @($s.connectivity | Where-Object { $_.ipv4 -eq 'Internet' } | ForEach-Object { $_.ifIndex })
            $v.windowsInternet = $v.internetIfIndex.Count -gt 0
        } else { $v.windowsInternet = $null; $v.internetIfIndex = @() }
        if ($null -ne $Since -and -not $v.timedOut) {
            $ind = & $script:HilRecIndependentProbe $Since $Detected (Get-HilField $s management)
            $v.managementReachable = $ind.reachable
            $v.runnerReconnected = $ind.runnerReconnected
            $v.jobOutcome = $ind.jobOutcome
            $v.independentEvidence = $ind
            $v.seconds = ((Get-HilRecNow) - $start).TotalSeconds
            $v.timedOut = $v.seconds -gt $VerifySeconds
            if ($ind.runnerReconnected -eq $true) {
                $reconnected = ConvertFrom-HilRecUtc $ind.runnerUtc
                if ($reconnected -lt $Since -or $reconnected -gt (Get-HilRecNow)) { throw 'invalid runner evidence time' }
                $v.detectionToReconnectionSeconds = ($reconnected - $Detected).TotalSeconds
                if ($v.adapterRestored -and $ind.reachable -eq $true) { break }
            }
        } elseif ($v.windowsInternet) { break }
        if ($v.seconds -ge $VerifySeconds) { break }
        & $script:HilRecSleep ([Math]::Min([double]$IntervalSeconds, $VerifySeconds - $v.seconds))
    } while ($v.samples -le [Math]::Ceiling($VerifySeconds / $IntervalSeconds))
    return $v
}

# Independent HTTPS reachability and explicit post-action runner log evidence. Windows Internet classification alone is not success.
function Get-HilRecIndependentEvidence([datetime]$Since, [datetime]$Detected, $Path) {
    $v = Get-HilRecRunnerEvidence $Since $Detected
    $v.reachable = Get-HilField $Path reachable
    $v.transport = $Path
    return $v
}

# Runner logs use UTC seconds. Only attribute disposition to a job seen at the outage,
# and never interpret a new session or another job's renewal as that job continuing.
function Get-HilRecRunnerEvidence([datetime]$Since, [datetime]$Detected) {
    $v = [ordered]@{ runnerReconnected = $null; runnerUtc = ''; jobOutcome = 'unknown'; runnerEvidence = @() }
    $original = ''
    try {
        $files = @(Get-ChildItem (Join-Path $RunnerRoot '_diag') -Filter 'Runner_*.log' -File -ErrorAction Stop |
                   Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 2 | Sort-Object LastWriteTimeUtc)
        foreach ($file in $files) {
            foreach ($line in (Get-Content -LiteralPath $file.FullName -Tail 500 -ErrorAction Stop)) {
                if ($line -notmatch '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)Z\s+INFO\s+([^\]]+)\] (.*)$') { continue }
                $source = $Matches[2]; $msg = $Matches[3]
                $at = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal).ToUniversalTime()
                if ($at -lt $Detected.AddMinutes(-2)) { continue }
                if ($source -eq 'JobDispatcher' -and $msg -match '^finish job request for job ([a-f0-9-]{36}) with result: (\w+)$') {
                    if ($Matches[1] -eq $original) {
                        if ($at -lt $Detected) { $original = '' }
                        else { $v.jobOutcome = $Matches[2]; $v.runnerEvidence += $line }
                    }
                    continue
                }
                if ($source -eq 'JobDispatcher' -and $msg -match '^Successfully renew(?:ed)? job ([a-f0-9-]{36}), job is valid till ') {
                    $job = $Matches[1]
                    if ($at -lt $Detected) { $original = $job }
                    if ($at -lt $Since) { continue }
                    if ($job -eq $original -and $v.jobOutcome -eq 'unknown') { $v.jobOutcome = 'continued' }
                } elseif ($at -lt $Since -or -not (
                    ($source -in 'MessageListener','BrokerMessageListener' -and $msg -match '^Session created\b') -or
                    ($source -eq 'Terminal' -and $msg -match '^WRITE LINE: .*Z: Runner reconnected\.?$'))) { continue }
                if (-not $v.runnerReconnected) {
                    $v.runnerReconnected = $true; $v.runnerUtc = $at.ToString('o'); $v.runnerEvidence += $line
                }
            }
        }
    } catch { $v.runnerEvidence += "runner log unavailable: $($_.Exception.Message)" }
    return $v
}

# Timeout never authorizes release. The independent worker may still finish enabling the adapter.
function Invoke-HilRecPhysicalCycle($Target, $Owner, [string]$LockPath, [string]$Marker) {
    $result = Join-Path (Split-Path -Parent $Marker) 'recovery-cycle.json'
    $tool = Join-Path $PSScriptRoot 'Invoke-HilNetRecoveryCycle.ps1'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $process = $null
    try {
        $args = @('-NoProfile', '-NonInteractive', '-File', ('"{0}"' -f $tool), '-LockPath', ('"{0}"' -f ([IO.Path]::GetFullPath($LockPath))),
                  '-RunnerRoot', ('"{0}"' -f $RunnerRoot.TrimEnd('\')), '-Marker', ('"{0}"' -f $Marker), '-ExpectedOwnerPid', ([string]$Owner.controllerPid))
        $process = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $args -PassThru -WindowStyle Hidden -ErrorAction Stop
        if (-not $process.WaitForExit(120000)) { throw 'TIMEOUT: native worker left running to complete restoration; operator verification required' }
        $act = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($result)) -ErrorAction Stop
        if ($act.targetId -cne $Target.id -or $act.ownerPid -ne $Owner.controllerPid -or $act.Settled -isnot [bool] -or
            ($act.Settled -and -not $act.Ok -and ($process.ExitCode -ne 3 -or $act.Disabled -ne $false -or $act.Enabled -ne $false)) -or
            $act.Ok -isnot [bool] -or ($act.Ok -and ($process.ExitCode -ne 0 -or -not $act.Settled -or -not $act.Disabled -or -not $act.Enabled))) { throw 'invalid native cycle result' }
        return $act
    } catch { return [ordered]@{ Ok = $false; Settled = $false; Why = $_.Exception.Message; Disabled = $null; Enabled = $null; seconds = $clock.Elapsed.TotalSeconds } }
    finally { if ($process) { $process.Dispose() } }
}

function Invoke-HilNetRecovery {
    param([string]$OutDir, [string]$LockPath, [int]$PersistSeconds = 120, [int]$IntervalSeconds = 5, [int]$GapToleranceSeconds = 10,
          [int]$StatusMaxAgeSeconds = 60, [int]$LogStallToleranceSeconds = 5, [int]$VerifySeconds = 120, [switch]$Execute, [scriptblock]$SimulateCycle, [string]$ExpectedIncident = '')
    $t0 = Get-HilRecNow
    $rec = [ordered]@{ schema = 'avb-hil-netrec-decision/1'; host = $env:COMPUTERNAME; mode = $(if ($Execute) { 'execute' } elseif ($SimulateCycle) { 'simulation' } else { 'dry-run' })
                       startedUtc = $t0.ToString('o'); endedUtc = ''; decision = ''; why = ''; incident = ''; dispatchIncident = $ExpectedIncident; target = $null; candidates = @()
                       window = [ordered]@{ persistSeconds = $PersistSeconds; intervalSeconds = $IntervalSeconds; gapToleranceSeconds = $GapToleranceSeconds
                                             statusMaxAgeSeconds = $StatusMaxAgeSeconds; logStallToleranceSeconds = $LogStallToleranceSeconds
                                             samples = 0; firstUtc = ''; lastUtc = '' }
                       reassessUtc = ''; phase = 'EVALUATING'; statusBusy = $false; attempted = $false
                       lockOwner = $null; underLock = $null; action = $null; verification = $null; lockRelease = $null }
    if ($Execute -and $SimulateCycle) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' 'cannot combine execution and simulation') }
    $ck = @{ OutDir = $OutDir; LockPath = $LockPath; StatusMaxAgeSeconds = $StatusMaxAgeSeconds; LogStallToleranceSeconds = $LogStallToleranceSeconds }
    # 7. persistence window
    if ($PersistSeconds -le 0 -or $IntervalSeconds -le 0 -or $GapToleranceSeconds -lt 0) {
        return (Complete-HilRecovery $rec $OutDir 'REFUSED' 'invalid persistence or sampling interval') }
    $first = $null; $prev = $null
    while ($true) {
        try {
            if ($null -ne $prev) { & $script:HilRecSleep $IntervalSeconds }
            $chk = Test-HilRecConditions @ck
        } catch { return (Complete-HilRecovery $rec $OutDir 'REFUSED' "measurement interrupted: $($_.Exception.Message)") }
        $rec.window.samples++
        $rec.window.lastUtc = $chk.Utc.ToString('o')
        if (-not $chk.Ok) {
            $rec.statusBusy = [bool]$chk['StatusBusy']
            return (Complete-HilRecovery $rec $OutDir 'REFUSED' $chk.Why)
        }
        if ($ExpectedIncident -and $chk.Incident -cne $ExpectedIncident) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' 'dispatched incident no longer matches current outage') }
        if ($null -eq $first) {
            $first = $chk.Utc; $rec.window.firstUtc = $first.ToString('o')
            $ck.WindowStart = $first
            $rec.incident = $chk.Incident
            $rec.detectedUtc = $chk.OnsetUtc
        } else {
            if ($rec.incident -cne $chk.Incident) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' 'the outage incident changed during the persistence window') }
            $gap = ($chk.Utc - $prev).TotalSeconds
            if ($gap -le 0) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' 'sample clock did not advance') }
            if ($gap -gt ($IntervalSeconds + $GapToleranceSeconds)) {
                return (Complete-HilRecovery $rec $OutDir 'REFUSED' ("sampling gap of {0:N1}s in the persistence window" -f $gap)) }
        }
        $prev = $chk.Utc
        if (($prev - $first).TotalSeconds -ge $PersistSeconds) { break }
    }
    $rec.target = $chk.Target; $rec.candidates = @($chk.Candidates)
    if (-not $SimulateCycle -and -not $Execute) {
        return (Complete-HilRecovery $rec $OutDir 'WOULD_RECOVER' "dry-run candidate after $PersistSeconds seconds; no lock acquired") }
    # Real operation uses the same durable attempt record and exclusive ownership as simulation.
    $reservation = $null
    $settled = $true
    $e = & $script:HilRecEnterLock "netrec $($rec.incident)" $LockPath
    if (-not $e.Ok) { return (Complete-HilRecovery $rec $OutDir 'REFUSED' "HIL lock could not be acquired exclusively: $($e.Why)") }
    $owner = $e.Owner; $rec.lockOwner = $owner
    $decision = 'REFUSED'; $why = ''; $marker = ''
    try {
        $u = Test-HilRecConditions @ck -HeldBy $owner
        $rec.underLock = [ordered]@{ ok = $u.Ok; why = $u.Why; utc = $u.Utc.ToString('o'); target = $u.Target }
        if (-not $u.Ok) { $rec.statusBusy = [bool]$u['StatusBusy']; $why = "under the lock: $($u.Why)" }
        elseif ($u.Incident -ne $rec.incident) { $why = 'under the lock: the outage incident changed' }
        elseif ($u.Utc -lt $prev -or ($u.Utc - $prev).TotalSeconds -gt ($IntervalSeconds + $GapToleranceSeconds)) { $why = 'under the lock: sampling gap or clock regression' }
        else {
            $rec.target = $u.Target
            $folder = Join-Path (Join-Path $OutDir 'incidents') $rec.incident
            if ($Execute) {
                $rec.sequence = $u.Plan.sequence
                $rec.runtime = Get-HilRuntime
                $rec.evidence = $u.Evidence
                $rec.transport = Get-HilField $u.Sample management
                if ($rec.sequence -gt 1) {
                    $folder = Join-Path $folder ("attempt-" + $rec.sequence)
                    [void][IO.Directory]::CreateDirectory($folder)
                }
            }
            $marker = Join-Path $folder 'recovery-attempt.json'
            $created = $false
            try {
                $fs = [System.IO.File]::Open($marker, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $fs.Dispose(); $created = $true
            } catch { $why = "recovery attempt record not created ($($_.Exception.Message)); no action"; $marker = '' }
            if ($created) {
                $rec.decision = 'ATTEMPTING'
                $rec.phase = 'ATTEMPTING'
                try { Write-HilRecAttempt $marker $rec }
                catch { throw "pre-action record not verified: $($_.Exception.Message)" }
                if ($Execute) {
                    $journal = Join-Path $OutDir 'recovery-state.json'
                    $reservation = [ordered]@{ host = $env:COMPUTERNAME; phase = 'pending'; sequence = $rec.sequence
                        incident = $rec.incident; startedUtc = $u.Plan.startedUtc; updatedUtc = (Get-HilRecNow).ToString('o')
                        used = @($u.Plan.used) + @($rec.target.id); baseline = $u.Baseline }
                    Write-HilRecAttempt $journal $reservation
                }
                $settled = $false
                $rec.attempted = $null # unknown until the worker reports its native result
                $actionStarted = Get-HilRecNow
                $detected = ConvertFrom-HilRecUtc $rec.detectedUtc
                $act = if ($Execute) { & $script:HilRecPhysicalCycle $rec.target $owner $LockPath $marker } else { & $SimulateCycle $rec.target }
                $rec.action = $act
                $intervention = Get-HilField $act 'interventionUtc'
                $disabled = Get-HilField $act 'Disabled'
                if ($intervention -or $act.Ok -or $disabled) { $rec.attempted = $true }
                elseif ($act.Settled -eq $true -and $disabled -is [bool]) { $rec.attempted = $false }
                if ($intervention) { $actionStarted = ConvertFrom-HilRecUtc $intervention }
                if ($intervention -or $act.Ok) { $rec.detectionToInterventionSeconds = ($actionStarted - $detected).TotalSeconds }
                $settled = $act.Settled -is [bool] -and $act.Settled
                $decision = 'ESCALATED'
                if (-not $settled -or -not $act.Ok) {
                    $why = "adapter cycle failed or unsettled: $($act.Why)"
                } else {
                    $since = if ($Execute) { Get-HilRecNow } else { $null }
                    $rec.verification = Get-HilRecVerification $rec.target $VerifySeconds $IntervalSeconds $since $detected
                    $why = 'simulation only; management and runner unverified; operator review required'
                    if ($Execute) {
                        $v = $rec.verification
                        $why = @(
                            if (-not $v.link) { 'link unavailable' }
                            if (-not $v.route) { 'route missing' }
                            if (-not $v.address) { 'address missing' }
                            if ($v.managementReachable -isnot [bool]) { 'management inconclusive' }
                            elseif (-not $v.managementReachable) { 'management unavailable' }
                            if (-not $v.runnerReconnected) { 'runner pending' }
                        ) -join '; '
                    }
                    if ($Execute -and $rec.verification.adapterRestored -and -not $rec.verification.timedOut -and
                        $rec.verification.managementReachable -eq $true -and $rec.verification.runnerReconnected -eq $true) {
                        $decision = 'RECOVERED'; $why = 'adapter restored, independent HTTPS and runner communication verified; original job outcome unchanged'
                    }
                    if ($rec.verification.timedOut) { $why = "verification deadline exceeded; $why" }
                }
            }
        }
    } catch {
        if ($marker) { $decision = 'ESCALATED'; $why = "recovery interrupted: $($_.Exception.Message); operator action required (no second attempt)" }
        else { $decision = 'REFUSED'; $why = "recovery check failed: $($_.Exception.Message)" }
    } finally {
        if (-not $settled) { $rec.lockRelease = @{ Ok = $false; Why = 'operation may still be running' } }
        else {
            if ($reservation -and $rec.action) {
                try {
                    if (-not (Test-AvbHilLockHeld -Owner $owner -Path $LockPath).Ok) { throw 'lost ownership' }
                    $now = Get-HilRecNow
                    $reservation.updatedUtc = $now.ToString('o')
                    $exhausted = $reservation.used.Count -ge $script:HilRecoveryLimit -or $u.Plan.candidates.Count -le 1 -or
                        ($now - (ConvertFrom-HilRecUtc $reservation.startedUtc)).TotalSeconds -ge $script:HilRecoveryWindow
                    $reservation.phase = if ($exhausted -or -not $rec.verification) { 'cooldown' } else { 'ready' }
                    if ($decision -ne 'RECOVERED') {
                        if ($reservation.phase -eq 'cooldown') {
                            $why += '; cooldown'
                            $rec.reassessUtc = $now.AddSeconds($script:HilRecoveryCooldown).ToString('o')
                        } else { $rec.reassessUtc = $now.ToString('o') }
                    }
                    Write-HilRecAttempt $journal $reservation
                } catch { $decision = 'ESCALATED'; $why += "; journal not settled: $($_.Exception.Message)"; $rec.reassessUtc = '' }
            }
            try { $rec.lockRelease = Exit-AvbHilLock -Owner $owner -Path $LockPath }
            catch { $rec.lockRelease = @{ Ok = $false; Why = $_.Exception.Message } }
        }
    }
    if (-not $rec.lockRelease.Ok) {
        $rec.reassessUtc = ''
        $decision = 'ESCALATED'
        $why = "$why; HIL lock NOT released ($($rec.lockRelease.Why)): operator action required".TrimStart('; ')
    }
    $out = Complete-HilRecovery $rec $OutDir $decision $why
    if ($marker -and $rec.action) { try { Save-HilRecJson $marker $rec } catch { Write-Warning "recovery attempt record not updated: $($_.Exception.Message)" } }
    return $out
}

if ($MyInvocation.InvocationName -ne '.') {
    $r = Invoke-HilNetRecovery -OutDir $OutDir -LockPath $LockPath -PersistSeconds $PersistSeconds -IntervalSeconds $IntervalSeconds -GapToleranceSeconds $GapToleranceSeconds `
                               -StatusMaxAgeSeconds $StatusMaxAgeSeconds -LogStallToleranceSeconds $LogStallToleranceSeconds -VerifySeconds $VerifySeconds -Execute:$Execute -ExpectedIncident $ExpectedIncident
    Write-Host ("[{0}] {1}: {2}" -f [DateTime]::UtcNow.ToString('o'), $r.Decision, $r.Why)
    exit $(switch ($r.Decision) { 'WOULD_RECOVER' { 0 } 'RECOVERED' { 0 } 'ESCALATED' { 2 } default { 3 } })
}
