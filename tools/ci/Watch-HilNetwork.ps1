# Watch-HilNetwork.ps1 - continuous HIL monitoring and automatic controlled recovery (#561, #562, #563, #566).
#
# Samples the local network state for as long as it runs, whether or not the HIL machine lock
# (%ProgramData%\IntelAvbFilter-hil.lock, tools/lib/HilLock.ps1) is held: every -IntervalSeconds while the lock is held or not
# verifiably absent, an anomaly is open or a snapshot is collected, otherwise every -IdleSeconds.  The lock supplies context
# (acquisition, release, replacement, stale, unreadable or indeterminate ownership), never the observer lifetime, the baseline
# or an incident's identity.
#
# BASELINE: first sample or prior recovery evidence on an unresolved restart.  It is extended (logged as "BASELINE extended") only by an improvement of an interface that has
# no open anomaly; a degradation never becomes the baseline.  What was missing, disconnected or disabled at baseline is never
# an anomaly (permanently disconnected and quiesced controls).  A runtime change is never assumed to be intentional.
#
# ANOMALIES (recorded, not interpreted as proven loss).  The key is the stable identity: the interface GUID (if<ifIndex> when
# the sample has none); ifIndex, name and current status are diagnostic detail.  A detail change of an open anomaly is a
# TRANSITION (e.g. Disabled -> Disconnected), never a recovery.
#   route-lost|<if>|<nextHop>  a baseline default route is gone
#   ipv4-lost|<if>|<ip>        an IPv4 address of an interface that carried a baseline default route is gone
#   adapter-down|<if>          an adapter that was Up at baseline is not Up (Disabled, Disconnected, absent, ...)
#   adapter-disabled|<if>      an adapter that was enabled but not Up at baseline is disabled or absent
#   connectivity-lost|<if>     the interface's IPv4 connectivity (LocalNetwork or Internet at baseline) dropped below baseline
#   management-lost|host       previously reachable management transport now unavailable
#   service|IntelAvbFilter     the filter service was Running at baseline and is not now
# Connectivity is the IPv4Connectivity of the connection profiles that Windows NLA/NCSI maintains (passive for the observer).
# A failed query (unmeasured) or an Up adapter without a profile (inconclusive) neither opens nor closes a connectivity anomaly.
# An anomaly is RECOVERED only when its own condition is back: link, route or address alone does not close connectivity-lost,
# and connectivity through another adapter does not close the affected adapter's anomaly.
#
# INCIDENTS: the anomalies that appear in one sample form an incident, a folder incidents\<UTC>-<n>\ created at onset with
# lifecycle.jsonl (onset, observations, transitions, lock changes, sampling gaps, snapshot outcome, recoveries, closed).  Its
# snapshot (tools/ci/Get-HilNetworkSnapshot.ps1, the same implementation as a manual snapshot) runs in a background job, so
# sampling continues; one at a time, later incidents wait in a bounded queue.  Retention never removes an open or waiting
# incident.  RECOVERY CANDIDATE (status.json): a management outage that persisted -CandidateSeconds while the lock was
# verifiably absent. The observer automatically dispatches the recovery tool for each qualifying
# incident after successful snapshot collection and evidence publication. No opt-in is required.
#
# Sampling includes credential-free HTTPS probes. Only the separate recovery tool can cycle one eligible adapter, after
# independent confirmation and revalidation under the exclusive HIL lock. Runner presence is irrelevant.
# Dispatch and refusal reasons are recorded in observer.log and the incident lifecycle. A completed
# evaluation also records recovery-evaluation.json in the incident folder and a full decision under recovery.
#
# Standard start from the integrated repository root in elevated Windows PowerShell:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\ci\Watch-HilNetwork.ps1
# Verify the new observerPid, fresh lastSampleUtc and recoveryEnabled=true in status.json.
# Stop with Ctrl+C.  Output: %ProgramData%\IntelAvbFilter-hil-netmon\observer.log, status.json and incidents\<UTC>-<n>\.
#
# Dot-sourcing the script (". .\Watch-HilNetwork.ps1") defines its functions without starting the loop (offline tests).

param(
    [string]$OutDir = (Join-Path $env:ProgramData 'IntelAvbFilter-hil-netmon'),
    [string]$LockPath = (Join-Path $env:ProgramData 'IntelAvbFilter-hil.lock'),
    [string]$RunnerRoot = 'C:\actions-runner',
    [int]$IntervalSeconds = 5,       # sampling period while locked / lock not verifiably absent / anomaly open / snapshot running
    [int]$IdleSeconds = 15,          # sampling period otherwise
    [int]$ProbeTimeoutSeconds = 45,  # bound for all snapshot probes together (they run in parallel)
    [int]$HistorySamples = 60,       # recent samples kept in memory and saved with a snapshot
    [int]$KeepIncidents = 50,        # newest incident folders kept; older closed ones are deleted
    [int]$MaxQueuedSnapshots = 3,    # incidents waiting for the collector (a snapshot runs 7 probe jobs for 24-36 s on the HIL
                                     # host); beyond that the snapshot is skipped and recorded - the incident's lifecycle is kept
    [ValidateRange(1,86400)][int]$ReassessSeconds = 120,
    [int]$CandidateSeconds = 60,     # persistence of management outage + verified lock absence before the recovery candidate
    [int]$GapToleranceSeconds = 10,  # a sample interval longer than the planned wait + this is logged as SAMPLING GAP
    [int]$LogQueueLimit = 2000,      # unwritten log/lifecycle records kept in memory; more are dropped and reported
    [int]$LogStallSeconds = 10,      # oldest unwritten record older than this = log sink stalled (no recovery candidate)
    [int]$DrainSeconds = 30,         # on stop: longest wait for the log writers
    [switch]$NoConsole,              # no console copy of observer.log (offline tests)
    [int]$MaxCycles = 0             # 0 = run until stopped; > 0 = stop after that many cycles (offline tests)
)

# The one snapshot implementation (sample, probes, Save-HilNetSnapshot); same parameter values, so nothing is overridden.
. (Join-Path $PSScriptRoot 'Get-HilNetworkSnapshot.ps1') -OutDir $OutDir -LockPath $LockPath -RunnerRoot $RunnerRoot -ProbeTimeoutSeconds $ProbeTimeoutSeconds

# Lock state, read-only.  @{ State = none|active|stale|unreadable|indeterminate; Id; Owner; Why }
# Same ownership rules as tools/lib/HilLock.ps1: stale only when the owner's exit (or PID reuse) is confirmed; an ownership
# query that fails, a lock of another host, or a CI lock without a recorded runner worker whose step process is gone are
# indeterminate - never proof that no owner exists.
function Get-HilLockState {
    param([string]$Path)
    # 'none' only when the file system confirms that the item does not exist; any other failure of the existence query is
    # indeterminate (Test-Path reports False for a failed query, e.g. an invalid path; PR #572 CR-02).
    try { $null = Get-Item -LiteralPath $Path -Force -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] { return @{ State = 'none'; Id = ''; Owner = $null; Why = 'no lock file' } }
    catch { return @{ State = 'indeterminate'; Id = ''; Owner = $null; Why = "lock existence query failed: $($_.Exception.Message)" } }
    try { $o = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { return @{ State = 'unreadable'; Id = ''; Owner = $null; Why = $_.Exception.Message } }
    # Fields may be missing (older or hand-written lock): absent = empty, never an error.
    $f = @{}; foreach ($n in 'kind', 'host', 'pid', 'runId', 'runAttempt', 'job', 'configuration', 'acquiredUtc', 'runnerWorkerPid', 'runnerWorkerStartedUtc') {
        $f[$n] = if ($null -ne $o -and $o.PSObject.Properties[$n]) { [string]$o.PSObject.Properties[$n].Value } else { '' } }
    if (-not $f.kind) { return @{ State = 'unreadable'; Id = ''; Owner = $o; Why = 'lock has no owner kind' } }
    if ($f.kind -eq 'recovery' -and $o.PSObject.Properties['controllerPid']) {
        # The operation lock deliberately has no reclaimable pid. Observe its controller for diagnostics only.
        $f.pid = [string]$o.controllerPid
    }
    $id = '{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}' -f $f.kind, $f.host, $f.pid, $f.runId, $f.runAttempt, $f.job, $f.configuration, $f.acquiredUtc
    $as = { param([string]$State, [string]$Why) @{ State = $State; Id = $id; Owner = $o; Why = $Why } }
    if ($f.host -and $f.host -ne $env:COMPUTERNAME) { return (& $as 'indeterminate' "lock of host $($f.host): ownership cannot be verified here") }
    # The owning process: the CI job's Runner.Worker (with its start time) or the owner's PID.
    $worker = ($f.kind -eq 'ci') -and $f.runnerWorkerPid -and $f.runnerWorkerStartedUtc
    $ownerPid = 0
    [void][int]::TryParse($(if ($worker) { $f.runnerWorkerPid } else { $f.pid }), [ref]$ownerPid)
    if ($ownerPid -le 0) { return (& $as 'indeterminate' 'lock names no owner process') }
    try {
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$ownerPid" -ErrorAction Stop
        $pStarted = if ($p) { ([datetime]$p.CreationDate).ToUniversalTime().ToString('o') } else { '' }
    } catch { return (& $as 'indeterminate' "owner process query failed: $($_.Exception.Message)") }
    if ($worker) {
        if ($null -eq $p) { return (& $as 'stale' "recorded runner worker $ownerPid exited") }
        if ([string]$p.Name -ine 'Runner.Worker.exe' -or $pStarted -cne $f.runnerWorkerStartedUtc) { return (& $as 'stale' "PID $ownerPid belongs to another process now") }
        return (& $as 'active' '')
    }
    if ($null -eq $p) {
        if ($f.kind -eq 'recovery') { return (& $as 'indeterminate' 'recovery owner exited; settlement unverifiable') }
        if ($f.kind -eq 'ci') { return (& $as 'indeterminate' "CI lock without recorded runner worker; step process $ownerPid exited, a later step may still own it") }
        return (& $as 'stale' "owner process '$ownerPid' not running")
    }
    return (& $as 'active' '')
}

# Host-wide journal, independent of observer lifetime and incident retention.
# A pending reservation can only be settled by its controller while holding the HIL lock.
$script:HilRecoveryLimit = 3
$script:HilRecoveryCooldown = 600
$script:HilRecoveryWindow = 900
function Read-HilRecoveryState([string]$Root) {
    $path = Join-Path $Root 'recovery-state.json'
    try { $json = [IO.File]::ReadAllText($path) }
    catch [IO.FileNotFoundException] { return $null }
    $state = ConvertFrom-Json -InputObject $json -ErrorAction Stop
    if ($state.host -ne $env:COMPUTERNAME -or $state.phase -cnotin 'pending','ready','cooldown' -or
        $state.sequence -isnot [int] -or $state.sequence -lt 1 -or $state.used -isnot [array] -or
        $state.used.Count -lt 1 -or $state.used.Count -gt $script:HilRecoveryLimit -or
        $state.incident -cnotmatch '^\d{8}T\d{9}Z-\d+\z' -or -not $state.baseline.utc) { throw 'invalid recovery journal' }
    foreach ($id in $state.used) { if ([guid]$id -eq [guid]::Empty) { throw 'invalid journal adapter' } }
    foreach ($value in $state.startedUtc,$state.updatedUtc) {
        if ($value -notmatch 'Z$') { throw 'invalid journal time' }
        $null = [datetime]::Parse($value, [Globalization.CultureInfo]::InvariantCulture)
    }
    return $state
}

function Get-HilRuntime {
    $files = [ordered]@{ watch = 'Watch-HilNetwork.ps1'; evaluator = 'Invoke-HilNetRecovery.ps1'
        worker = 'Invoke-HilNetRecoveryCycle.ps1'; sample = 'Get-HilNetworkSnapshot.ps1'; lock = '..\lib\HilLock.ps1' }
    $runtime = [ordered]@{}
    foreach ($key in $files.Keys) {
        $runtime[$key] = (Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $files[$key]) -Algorithm SHA256 -ErrorAction Stop).Hash
    }
    return $runtime
}

# Optional field of a sample element (a dictionary, or an object from JSON): $null when absent.  An array is returned as
# one array: an empty connectivity list (no profile at all, e.g. every interface down) must not become $null (unmeasured).
function Get-HilField {
    param($Obj, [string]$Name)
    $v = $null
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) { if ($Obj.Contains($Name)) { $v = $Obj[$Name] } }
    elseif ($Obj.PSObject.Properties[$Name]) { $v = $Obj.PSObject.Properties[$Name].Value }
    if ($v -is [array]) { return ,$v }
    return $v
}

function Get-HilAdapterId { param($Adapter) $g = [string](Get-HilField $Adapter 'id'); if ($g) { return $g } return "if$($Adapter.ifIndex)" }

# The elements of a measured list, without $null entries; an empty array for an unmeasured ($null) list.  Use it in an
# expression (foreach, assignment); it returns one array.
function Get-HilList { param($List) if ($null -eq $List) { return ,@() } return ,@(@($List) | Where-Object { $null -ne $_ }) }

# Stable identity of the interface with $IfIndex in $Sample (or, failing that, in $Ref).
# Baseline entries keep their ifIndex and are resolved with the baseline's inventory or, if that was unmeasured, the current
# one; the baseline is never extended while the current inventory is unmeasured (PR #572 CR-03 identity).
function Get-HilIfId {
    param($Sample, $Ref, $IfIndex)
    foreach ($s in $Sample, $Ref) {
        if ($null -eq $s) { continue }
        $a = @((Get-HilList $s.adapters) | Where-Object { $_.ifIndex -eq $IfIndex }) | Select-Object -First 1
        if ($a) { return (Get-HilAdapterId $a) }
    }
    return "if$IfIndex"
}

# 3 Up, 2 enabled but not Up, 1 administratively disabled, 0 absent / not present.
function Get-HilAdapterRank {
    param($Adapter)
    if ($null -eq $Adapter) { return 0 }
    $st = [string]$Adapter.status
    if ($st -eq 'Up') { return 3 }
    if ($st -eq 'Not Present') { return 0 }
    if ($st -eq 'Disabled' -or [string](Get-HilField $Adapter 'admin') -eq 'Down') { return 1 }
    return 2
}

function Format-HilAdapter {
    param($Adapter)
    "ifIndex={0} name='{1}' status={2} admin={3} media={4}" -f $Adapter.ifIndex, $Adapter.name, $Adapter.status, (Get-HilField $Adapter 'admin'), (Get-HilField $Adapter 'media')
}

$script:HilConnRank = @{ Disconnected = 0; NoTraffic = 1; Subnet = 2; LocalNetwork = 3; Internet = 4 }

# Per-interface IPv4 connectivity of a sample: id -> @{ Rank = 0..4, -1 = inconclusive; Detail }.  $null = not measured.
# An interface without a profile counts as disconnected only when the adapter query succeeded and shows it not Up.
function Get-HilNetConnectivity {
    param($Sample, $Ref)
    $c = Get-HilField $Sample 'connectivity'
    if ($null -eq $c) { return $null }
    $out = @{}
    foreach ($p in (Get-HilList $c)) {
        $r = if ($script:HilConnRank.ContainsKey([string]$p.ipv4)) { $script:HilConnRank[[string]$p.ipv4] } else { -1 }
        $out[(Get-HilIfId $Sample $Ref $p.ifIndex)] = @{ Rank = $r; Detail = "ifIndex=$($p.ifIndex) ipv4=$($p.ipv4)" }
    }
    foreach ($a in (Get-HilList $Sample.adapters)) {
        $id = Get-HilAdapterId $a
        if ($out.ContainsKey($id)) { continue }
        $out[$id] = if ([string]$a.status -ne 'Up') { @{ Rank = 0; Detail = "ifIndex=$($a.ifIndex) no connection profile, adapter $($a.status)" } }
                    else { @{ Rank = -1; Detail = "ifIndex=$($a.ifIndex) adapter Up without a connection profile (inconclusive)" } }
    }
    return $out
}

# Anomalies of $Current against $Baseline (see the header).  Anomalies = ordered key -> detail.  Unknown = keys, UnknownKinds =
# anomaly kinds whose state this sample cannot determine because a query failed or the evidence is inconclusive: they are
# neither opened nor closed.  A signal that is unmeasured in the baseline has no baseline yet (no anomaly).  PR #572 CR-03.
function Get-HilNetAssessment {
    param($Baseline, $Current)
    $out = [ordered]@{}; $unknown = @(); $kinds = @()
    if ($null -ne $Baseline.defaultRoutes) {
        if ($null -eq $Current.defaultRoutes) { $kinds += 'route-lost' }
        else {
            $curRoutes = @(foreach ($r in (Get-HilList $Current.defaultRoutes)) { "$(Get-HilIfId $Current $Baseline $r.ifIndex)|$($r.nextHop)" })
            foreach ($r in (Get-HilList $Baseline.defaultRoutes)) {
                $id = Get-HilIfId $Baseline $Current $r.ifIndex
                if ($curRoutes -notcontains "$id|$($r.nextHop)") { $out["route-lost|$id|$($r.nextHop)"] = "ifIndex=$($r.ifIndex) alias='$($r.ifAlias)' nextHop=$($r.nextHop)" } }
        }
        if ($null -ne $Baseline.ipv4) {
            if ($null -eq $Current.ipv4) { $kinds += 'ipv4-lost' }
            else {
                $routeIds = @(foreach ($r in (Get-HilList $Baseline.defaultRoutes)) { Get-HilIfId $Baseline $Current $r.ifIndex })
                $curIps = @(foreach ($a in (Get-HilList $Current.ipv4)) { "$(Get-HilIfId $Current $Baseline $a.ifIndex)|$($a.ip)" })
                foreach ($a in (Get-HilList $Baseline.ipv4)) {
                    $id = Get-HilIfId $Baseline $Current $a.ifIndex
                    if ($routeIds -contains $id -and $curIps -notcontains "$id|$($a.ip)") { $out["ipv4-lost|$id|$($a.ip)"] = "ifIndex=$($a.ifIndex) alias='$($a.ifAlias)' ip=$($a.ip)" } }
            }
        }
    }
    if ($null -ne $Baseline.adapters) {
        if ($null -eq $Current.adapters) { $kinds += 'adapter-down', 'adapter-disabled' }
        else {
            $curById = @{}; foreach ($c in (Get-HilList $Current.adapters)) { $curById[(Get-HilAdapterId $c)] = $c }
            foreach ($ad in (Get-HilList $Baseline.adapters)) {
                $id = Get-HilAdapterId $ad; $now = $curById[$id]
                $b = Get-HilAdapterRank $ad; $c = Get-HilAdapterRank $now
                $detail = if ($now) { Format-HilAdapter $now } else { "ifIndex=$($ad.ifIndex) name='$($ad.name)' status=absent" }
                if ($b -eq 3 -and $c -lt 3) { $out["adapter-down|$id"] = $detail }
                elseif ($b -eq 2 -and $c -lt 2) { $out["adapter-disabled|$id"] = $detail }
            }
        }
    }
    $bc = Get-HilNetConnectivity $Baseline $Current
    if ($null -ne $bc) {
        $cc = Get-HilNetConnectivity $Current $Baseline
        foreach ($id in @($bc.Keys | Sort-Object)) {
            if ($bc[$id].Rank -lt 3) { continue }
            $k = "connectivity-lost|$id"
            if ($null -eq $cc) { $unknown += $k; continue }
            # Without a profile and without a successful adapter query the interface's state is unknown, not lost.
            $now = if ($cc.ContainsKey($id)) { $cc[$id] } elseif ($null -eq $Current.adapters) { @{ Rank = -1; Detail = 'adapters unmeasured' } } else { @{ Rank = 0; Detail = 'interface absent' } }
            if (-not $cc.ContainsKey($id)) { $cc[$id] = $now }   # the management check below sees the same state
            if ($now.Rank -lt 0) { $unknown += $k } elseif ($now.Rank -lt $bc[$id].Rank) { $out[$k] = $now.Detail }
        }
        if (@($bc.Values | Where-Object { $_.Rank -eq 4 }).Count -gt 0) {
            $k = 'management-lost|host'
            $path = Get-HilField $Current 'management'
            if ($null -eq $cc -or ($path -and ($path.reachable -isnot [bool] -or @($cc.Values | Where-Object { $_.Rank -lt 0 }).Count))) { $unknown += $k }
            elseif ($path) {
                $priorPath = Get-HilField $Baseline management
                if (-not $path.reachable -and (-not $priorPath -or $priorPath.reachable -isnot [bool] -or -not $priorPath.reachable)) { $unknown += $k }
                elseif (-not $path.reachable) { $out[$k] = 'runner management transport unavailable' }
            }
            elseif (@($cc.Values | Where-Object { $_.Rank -eq 4 }).Count -gt 0) { }
            elseif (@($cc.Values | Where-Object { $_.Rank -lt 0 }).Count -gt 0) { $unknown += $k }
            else { $out[$k] = 'no interface with IPv4 Internet connectivity: ' + (@($cc.Keys | Sort-Object | ForEach-Object { $cc[$_].Detail }) -join '; ') }
        }
    }
    if ($null -ne $Baseline.filterService) {
        if ($null -eq $Current.filterService) { $kinds += 'service' }
        elseif ($Baseline.filterService -eq 'Running' -and $Current.filterService -ne 'Running') { $out['service|IntelAvbFilter'] = "status=$($Current.filterService)" }
    }
    $unmeasured = @(foreach ($n in 'defaultRoutes', 'ipv4', 'adapters', 'connectivity', 'filterService') { if ($null -eq (Get-HilField $Current $n)) { $n } })
    return @{ Anomalies = $out; Unknown = $unknown; UnknownKinds = $kinds; Unmeasured = $unmeasured }
}

# Anomaly keys of $Current against $Baseline: ordered key -> detail.
function Get-HilNetAnomalies {
    param($Baseline, $Current)
    return (Get-HilNetAssessment -Baseline $Baseline -Current $Current).Anomalies
}

# Adopts improvements of interfaces without an open anomaly into a copy of the baseline.  @{ Baseline; Changes }
# A signal whose query failed in $Current changes nothing; a signal unmeasured in the baseline is adopted once measured.
function Update-HilNetBaseline {
    param($Baseline, $Current, [string[]]$OpenKeys)
    $busy = { param([string]$Id) @($OpenKeys | Where-Object { $_ -like "*|$Id" -or $_ -like "*|$Id|*" }).Count -gt 0 }
    $nb = [ordered]@{}; foreach ($k in $Baseline.Keys) { $nb[$k] = $Baseline[$k] }
    $changes = @()
    $health = Get-HilField $Current management
    $previous = Get-HilField $Baseline management
    if ($health -and $health.reachable -is [bool] -and $health.reachable -and
        (-not $previous -or -not $previous.reachable) -and
        $null -ne $Current.adapters -and $null -ne $Current.defaultRoutes -and $null -ne $Current.ipv4 -and
        @($Current.connectivity | Where-Object { $_ -and $_.ipv4 -eq 'Internet' }).Count) {
        $nb.management = $health
        $changes += 'verified management path'
    }
    if ($null -ne $Current.adapters) {
        $ads = Get-HilList $Baseline.adapters
        foreach ($c in (Get-HilList $Current.adapters)) {
            $id = Get-HilAdapterId $c
            $old = @($ads | Where-Object { (Get-HilAdapterId $_) -eq $id }) | Select-Object -First 1
            $was = if ($old) { Get-HilAdapterRank $old } else { -1 }
            if ((Get-HilAdapterRank $c) -gt $was -and -not (& $busy $id)) {
                $ads = @(@($ads | Where-Object { (Get-HilAdapterId $_) -ne $id }) + @($c)); $changes += "adapter $(Format-HilAdapter $c)" }
        }
        if ($null -eq $Baseline.adapters) { $changes += 'adapters measured' }
        $nb.adapters = $ads
    }
    foreach ($spec in @(@('defaultRoutes', 'nextHop', 'route'), @('ipv4', 'ip', 'ipv4'))) {
        $f = $spec[0]; $v = $spec[1]
        if ($null -eq $Current[$f] -or $null -eq $Current.adapters) { continue }   # identity unverified: not adopted
        $base = Get-HilList $Baseline[$f]
        $has = @(foreach ($e in $base) { "$(Get-HilIfId $Baseline $Current $e.ifIndex)|$($e.$v)" })
        $add = @(foreach ($e in (Get-HilList $Current[$f])) { $id = Get-HilIfId $Current $Baseline $e.ifIndex
                     if (($has -notcontains "$id|$($e.$v)") -and -not (& $busy $id)) { $e } })
        if ($add.Count -or $null -eq $Baseline[$f]) {
            $nb[$f] = @($base + $add)
            $changes += @(foreach ($e in $add) { "$($spec[2]) ifIndex=$($e.ifIndex)" }); if ($null -eq $Baseline[$f]) { $changes += "$f measured" } }
    }
    $cc = Get-HilField $Current 'connectivity'
    if ($null -ne $cc -and $null -ne $Current.adapters) {
        $bc = Get-HilNetConnectivity $Baseline $Current
        $bl = Get-HilField $Baseline 'connectivity'
        $list = @(); if ($null -ne $bc) { $list = Get-HilList $bl }
        foreach ($p in (Get-HilList $cc)) {
            $id = Get-HilIfId $Current $Baseline $p.ifIndex
            $r = if ($script:HilConnRank.ContainsKey([string]$p.ipv4)) { $script:HilConnRank[[string]$p.ipv4] } else { -1 }
            $was = if ($null -ne $bc -and $bc.ContainsKey($id)) { $bc[$id].Rank } else { -1 }
            if ($r -gt $was -and -not (& $busy $id)) {
                $list = @(@($list | Where-Object { (Get-HilIfId $Baseline $Current $_.ifIndex) -ne $id }) + @($p)); $changes += "connectivity ifIndex=$($p.ifIndex) ipv4=$($p.ipv4)" }
        }
        if ($null -eq $bc) { $changes += 'connectivity measured' }
        $nb.connectivity = $list
    }
    if ($null -ne $Current.filterService -and (($Current.filterService -eq 'Running' -and $Baseline.filterService -ne 'Running') -or $null -eq $Baseline.filterService)) {
        $nb.filterService = $Current.filterService; $changes += "service $($Current.filterService)" }
    return @{ Baseline = $(if ($changes.Count) { $nb } else { $Baseline }); Changes = $changes }
}

function Format-HilNetBaseline {
    param($B)
    $by = { param([int]$R) (@((Get-HilList $B.adapters) | Where-Object { (Get-HilAdapterRank $_) -eq $R } | ForEach-Object { [int]$_.ifIndex } | Sort-Object) -join ',') }
    $n = { param($L) if ($null -eq $L) { 'unmeasured' } else { (Get-HilList $L).Count } }
    $c = Get-HilNetConnectivity $B $null
    $bl = Get-HilField $B 'connectivity'
    $cs = if ($null -eq $c) { 'unmeasured' } else { '[' + (@(foreach ($e in (Get-HilList $bl)) { "$($e.ifIndex):$($e.ipv4)" }) -join ',') + ']' }
    $mg = if ($null -ne $c -and @($c.Values | Where-Object { $_.Rank -eq 4 }).Count -gt 0) { 'ok' } else { 'unverified' }
    $ad = if ($null -eq $B.adapters) { 'adapters=unmeasured' } else { 'adaptersUp=[{0}] enabledNotUp=[{1}] disabled=[{2}]' -f (& $by 3), (& $by 2), (& $by 1) }
    $sv = if ($null -eq $B.filterService) { 'unmeasured' } else { $B.filterService }
    "BASELINE {0} defaultRoutes={1} ipv4={2} connectivity={3} management={4} service={5}" -f $ad, (& $n $B.defaultRoutes), (& $n $B.ipv4), $cs, $mg, $sv
}

# --- Log sinks (#566; run 50303596433 stopped sampling for 1674 s inside one log write) ------------------------------------
# While the observer runs, the sampling loop never writes to the console or to a file itself: it queues.  One background
# runspace writes observer.log, the lifecycle.jsonl files and status.json; another copies log lines to the console.  A
# blocked console or file delays only its writer.  The queues are bounded: a record that does not fit, or that cannot be
# written for another reason than a busy file, is counted, reported as EVIDENCE INCOMPLETE and keeps the recovery candidate
# ineligible.  A log line keeps the time it was observed; a write delayed by 1 s or more appends its persistence time, and
# a lifecycle record carries persistedUtc next to its observation utc.  Outside the loop the writes stay synchronous.
$script:HilSink = $null; $script:HilSinkWorkers = @()

$script:HilFileWriter = {
    param($S)
    $enc = New-Object System.Text.UTF8Encoding($false)
    while ($true) {
        $item = $null
        if ($S.File.TryPeek([ref]$item)) {
            $now = [DateTime]::UtcNow
            try {
                $text = $item.Text
                if ($item.Kind -eq 'log') {
                    $d = ($now - $item.Enq).TotalSeconds
                    if ($d -ge 1) { $text += (' [persisted {0} +{1:N1}s]' -f $now.ToString('o'), $d) }
                    if ([IO.File]::Exists($item.Path) -and (New-Object IO.FileInfo $item.Path).Length -gt 5MB) {
                        if ([IO.File]::Exists("$($item.Path).1")) { [IO.File]::Delete("$($item.Path).1") }; [IO.File]::Move($item.Path, "$($item.Path).1") }
                } elseif ($item.Kind -eq 'jsonl') { $text = $text.Substring(0, $text.Length - 1) + ',"persistedUtc":"' + $now.ToString('o') + '"}' }
                [IO.File]::AppendAllText($item.Path, $text + "`r`n", $enc)
                [void]$S.File.TryDequeue([ref]$item)
            } catch {
                $e = $_.Exception; while ($e -is [System.Management.Automation.MethodInvocationException] -and $e.InnerException) { $e = $e.InnerException }
                $S.LastError = $e.Message
                if ($e -is [IO.IOException] -and -not ($e -is [IO.DirectoryNotFoundException] -or $e -is [IO.FileNotFoundException] -or $e -is [IO.PathTooLongException])) {
                    Start-Sleep -Milliseconds 200                                  # busy or locked file: retried, the queue waits
                } else { [void]$S.File.TryDequeue([ref]$item); $S.Failed++ }       # not writable: counted, reported
            }
        } elseif ($S.Status) {
            $st = $S.Status; $S.Status = $null; $S.ReadyIncident = ''
            try {
                $tmp = "$($st.Path).$([guid]::NewGuid()).tmp"
                # Status is published only after draining prior records. Report the actual queue at
                # publication, not the earlier sample's count (which would incorrectly refuse recovery).
                $published = ConvertFrom-Json -InputObject $st.Text -ErrorAction Stop
                $published.logQueue = $S.File.Count
                $published.logDropped = $S.Dropped; $published.logWriteFailures = $S.Failed
                $published.consoleDropped = $S.ConsoleDropped; $published.logLastError = $S.LastError
                $head = $null
                $published.logStalledSeconds = if ($S.File.TryPeek([ref]$head)) { [Math]::Round(([DateTime]::UtcNow - $head.Enq).TotalSeconds, 1) } else { 0 }
                # Do not let a queued publication hide a loss after the capture began.
            $ready = $published.logQueue -eq 0 -and $published.logDropped -eq 0 -and $published.logWriteFailures -eq 0
            if ($published.PSObject.Properties['evidence'] -and $published.evidence) {
                $proof = $published.evidence
                $ready = $published.logQueue -eq 0 -and $proof.ready -and $proof.dropped -eq $S.Dropped -and $proof.writeFailures -eq $S.Failed
                $proof.ready = $ready
            }
            [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $published -Depth 5), $enc)
                if ([IO.File]::Exists($st.Path)) { [IO.File]::Replace($tmp, $st.Path, [NullString]::Value) }
                else { [IO.File]::Move($tmp, $st.Path) }
                $S.ReadySample = $published.samples
                $S.ReadyIncident = if ($ready) { $st.ReadyIncident } else { '' }
            } catch {
                # Leave readiness cleared. The next sample publishes a new generation.
                $S.LastError = $_.Exception.Message
                try { [IO.File]::Delete($tmp) } catch { }
            }
        }
        elseif ($S.Stop) { break }
        else { Start-Sleep -Milliseconds 50 }
    }
}
$script:HilConsoleWriter = {
    param($S)
    while ($true) {
        $line = $null
        if ($S.Console.TryDequeue([ref]$line)) { try { [Console]::Out.WriteLine($line) } catch { } }
        elseif ($S.Stop) { break }
        else { Start-Sleep -Milliseconds 50 }
    }
}

function Start-HilNetSinks {
    $S = [hashtable]::Synchronized(@{ Stop = $false; Limit = [Math]::Max(1, $LogQueueLimit); Dropped = 0; DroppedLog = 0; DroppedLifecycle = 0
                                      Failed = 0; ConsoleDropped = 0; LastError = ''; Status = $null; ReadyIncident = ''; ReadySample = 0 })
    $S.File = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
    $S.Console = if ($NoConsole) { $null } else { New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]' }
    $script:HilSinkWorkers = @(foreach ($w in @($script:HilFileWriter) + @(if (-not $NoConsole) { $script:HilConsoleWriter })) {
        $ps = [powershell]::Create(); [void]$ps.AddScript($w.ToString()).AddArgument($S); @{ PS = $ps; Async = $ps.BeginInvoke() } })
    $script:HilSink = $S
}

# Lets the writers finish within -DrainSeconds; a writer still blocked then is left behind and reported.
function Stop-HilNetSinks {
    $S = $script:HilSink; if (-not $S) { return 0 }
    $S.Stop = $true
    $deadline = (Get-Date).AddSeconds([Math]::Max(1, $DrainSeconds)); $blocked = 0
    foreach ($w in $script:HilSinkWorkers) {
        if ($w.Async.AsyncWaitHandle.WaitOne([int][Math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds))) { try { [void]$w.PS.EndInvoke($w.Async) } catch { }; $w.PS.Dispose() }
        else { $blocked++; [void]$w.PS.BeginStop($null, $null) }
    }
    $script:HilSink = $null; $script:HilSinkWorkers = @()
    if ($blocked -or $S.File.Count) { Write-Warning ("observer stopped with {0} unwritten log record(s); {1} log writer(s) still blocked; last error: {2}" -f $S.File.Count, $blocked, $S.LastError) }
    return $blocked
}

function Add-HilNetSinkRecord {
    param([string]$Kind, [string]$Path, [string]$Text)
    $S = $script:HilSink
    if ($S.File.Count -ge $S.Limit) { $S.Dropped++; if ($Kind -eq 'log') { $S.DroppedLog++ } else { $S.DroppedLifecycle++ }; return }
    $S.File.Enqueue([pscustomobject]@{ Kind = $Kind; Path = $Path; Text = $Text; Enq = [DateTime]::UtcNow })
}

# Text of an EVIDENCE INCOMPLETE report: $New records lost since the previous report, with the totals.
function Format-HilNetLoss {
    param($S, [int]$New, [string]$When = '')
    "EVIDENCE INCOMPLETE{0}: {1} log/lifecycle record(s) not persisted since the previous report (total: {2} dropped at the queue limit of {3} - {4} log line(s), {5} lifecycle record(s); {6} not writable; last error: {7})" -f
        $When, $New, $S.Dropped, $S.Limit, $S.DroppedLog, $S.DroppedLifecycle, $S.Failed, $S.LastError
}

# Seconds the oldest unwritten record has waited (0 = none).
function Get-HilNetSinkStall {
    $S = $script:HilSink; $h = $null
    if ($S -and $S.File.TryPeek([ref]$h)) { return ([DateTime]::UtcNow - $h.Enq).TotalSeconds }
    return 0.0
}

function Write-HilNetLog {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-HilUtc), $Message
    $S = $script:HilSink
    if ($S) {
        if ($S.Console) { if ($S.Console.Count -lt $S.Limit) { $S.Console.Enqueue($line) } else { $S.ConsoleDropped++ } }
        Add-HilNetSinkRecord 'log' (Join-Path $OutDir 'observer.log') $line
        return
    }
    Write-Host $line
    try {
        $log = Join-Path $OutDir 'observer.log'
        if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 5MB) { Move-Item -LiteralPath $log -Destination "$log.1" -Force }
        Add-Content -LiteralPath $log -Value $line -Encoding UTF8
    } catch { Write-Host "[observer.log not writable: $($_.Exception.Message)]" }
}

# Appends one event to an incident's lifecycle.jsonl.
function Add-HilNetLifecycle {
    param([string]$Dir, [System.Collections.IDictionary]$Record)
    $json = $Record | ConvertTo-Json -Depth 8 -Compress
    if ($script:HilSink) { Add-HilNetSinkRecord 'jsonl' (Join-Path $Dir 'lifecycle.jsonl') $json; return }
    try { $json | Add-Content -LiteralPath (Join-Path $Dir 'lifecycle.jsonl') -Encoding UTF8 }
    catch { Write-HilNetLog "[lifecycle.jsonl of $Dir not writable: $($_.Exception.Message)]" }
}

function Start-HilNetSnapshotJob {
    param([string]$Script, [hashtable]$Arguments)
    Start-Job -ScriptBlock { param($Script, $A) . $Script; [void](Save-HilNetSnapshot @A) } -ArgumentList $Script, $Arguments
}

# Ends a snapshot job: stops it when it ran past its limit (the files written so far stay), logs and records the outcome,
# prunes old incident folders except -Protect (open or waiting incidents).
function Complete-HilNetSnapshotJob {
    param($Job, [string]$Dir, [int]$LimitSeconds, [string]$IncidentsDir, [string[]]$Protect = @())
    $how = if ($Job.State -eq 'Running') { Stop-Job -Job $Job; "stopped after ${LimitSeconds}s, partial files kept" } else { [string]$Job.State }
    $err = @($Job.ChildJobs | ForEach-Object { $_.Error } | ForEach-Object { "$_" }) -join '; '
    if ($Job.State -eq 'Failed' -and $Job.ChildJobs[0].JobStateInfo.Reason) { $err = "$err $($Job.ChildJobs[0].JobStateInfo.Reason.Message)".Trim() }
    Remove-Job -Job $Job -Force -ErrorAction SilentlyContinue
    Write-HilNetLog ("snapshot saved: {0} ({1}{2})" -f $Dir, $how, $(if ($err) { "; errors: $err" } else { '' }))
    Add-HilNetLifecycle $Dir ([ordered]@{ utc = (Get-HilUtc); event = 'snapshot-completed'; outcome = $how; errors = $err })
    # The writer dequeues only after append. A just-closed incident may still
    # own queued lifecycle writes, including the completion queued above.
    if ($script:HilSink) {
        foreach ($item in $script:HilSink.File.ToArray()) {
            if ($item.Kind -eq 'jsonl') {
                $relative = $item.Path.Substring($IncidentsDir.Length).TrimStart('\','/')
                $Protect += ($relative -split '[\\/]')[0]
            }
        }
    }
    Get-ChildItem $IncidentsDir -Directory | Sort-Object Name | Select-Object -SkipLast $KeepIncidents | Where-Object { $Protect -notcontains $_.Name } |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    return ($how -eq 'Completed' -and -not $err)
}

function Start-HilNetRecoveryEvaluation {
    param([string]$Incident, [string]$OutDir, [string]$LockPath, [switch]$Execute)
    if ($Incident -cnotmatch '^\d{8}T\d{9}Z-\d+$') { throw 'invalid recovery incident identity' }
    $tool = Join-Path $PSScriptRoot 'Invoke-HilNetRecovery.ps1'
    $out = [IO.Path]::GetFullPath($OutDir).TrimEnd('\')
    $lockFile = [IO.Path]::GetFullPath($LockPath)
    $runner = [IO.Path]::GetFullPath($RunnerRoot).TrimEnd('\')
    if ($runner -match '"' -or $out -match '"' -or $lockFile -match '"' -or $tool -match '"') { throw 'invalid recovery path' }
    $args = @('-NoProfile', '-NonInteractive', '-File', ('"{0}"' -f $tool), '-OutDir', ('"{0}"' -f $out),
              '-LockPath', ('"{0}"' -f $lockFile), '-ExpectedIncident', $Incident, '-RunnerRoot', ('"{0}"' -f $runner))
    if ($Execute) { $args += '-Execute' }
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $args -PassThru -WindowStyle Hidden -ErrorAction Stop
}

# Only positive absence permits a second evaluation. Unknown state is terminal.
function Get-HilNetRetryBlock([string]$Dir) {
    foreach ($name in 'recovery-attempt.json', 'recovery-cycle-started.json', 'recovery-cycle.json') {
        try {
            $null = Get-Item -LiteralPath (Join-Path $Dir $name) -Force -ErrorAction Stop
            return "$name exists"
        } catch [System.Management.Automation.ItemNotFoundException] { continue }
        catch { return "cannot verify absence of $name ($($_.Exception.Message))" }
    }
    return ''
}

function Get-HilReassessmentUtc { [datetime]::UtcNow }

function Test-HilCaptureCurrent($Capture, $Sink) {
    return ($null -ne $Capture -and $Capture.dropped -eq $Sink.Dropped -and $Capture.writeFailures -eq $Sink.Failed)
}

function Invoke-HilNetObserver {
    $incidentsDir = Join-Path $OutDir 'incidents'
    $snapshotScript = Join-Path $PSScriptRoot 'Get-HilNetworkSnapshot.ps1'
    $snapLimit = $ProbeTimeoutSeconds + 60
    New-Item -ItemType Directory -Path $incidentsDir -Force | Out-Null
    Start-HilNetSinks
    Write-HilNetLog "observer started (pid $PID, lock $LockPath, interval ${IntervalSeconds}s active / ${IdleSeconds}s idle, recovery enabled=True)"
    $runtime = Get-HilRuntime
    Write-HilNetLog ("runtime SHA256 " + ($runtime | ConvertTo-Json -Compress))
    $baseline = $null; $prior = $null; $resumeAfter = [datetime]::MinValue
    try {
        $prior = Read-HilRecoveryState $OutDir
        if ($prior -and $prior.phase -eq 'cooldown') {
            $resumeAfter = [datetime]::Parse($prior.updatedUtc).ToUniversalTime().AddSeconds($script:HilRecoveryCooldown)
        }
    } catch { Write-HilNetLog "recovery state unavailable: $($_.Exception.Message)" }
    $history = New-Object System.Collections.Generic.List[object]
    $open = [ordered]@{}                                        # anomaly key -> @{ incident; onsetUtc; onsetLock; onsetLockId; detail }
    $incidents = @{}                                            # incident id -> folder
    $pending = New-Object System.Collections.Generic.List[string]
    $snap = $null                                               # @{ Job; Incident; Started }
    $lock = $null; $lastLock = $null; $sample = $null; $lastUnmeasured = ''
    $candidate = $false; $candWhy = 'no management outage'; $candIncident = ''; $candSince = $null
    $completedSnapshots = @{}; $dispatched = @{}; $evaluation = $null; $lastRefusal = ''
    $nextCheck = @{}; $captures = @{}; $needsRefresh = @{}
    $mg = $null
    $retryAfter = @{} # incident -> first completion sample; never remove this budget record
    $lostReported = 0; $lostSeen = 0
    $connMeasured = $true; $seq = 0; $cycle = 0; $samples = 0; $lastSampleAt = $null; $lastSampleUtc = ''; $maxGap = 0.0; $plannedWait = 0
    $openIncidents = { @($open.Values | ForEach-Object { $_.incident } | Select-Object -Unique) }
    $protectedIncidents = {
        & $openIncidents
        $pending
        if ($evaluation) { $evaluation.Incident }
    }
    $toOpen = { param($Ev) foreach ($i in (& $openIncidents)) { Add-HilNetLifecycle $incidents[$i] $Ev } }
    $startSnap = {   # dot-invoked: uses the loop's variables and sets $snap
        param([string]$IncId, [switch]$Refresh)
        $folder = if ($Refresh) { 'refresh-' + [guid]::NewGuid().ToString('N') } else { '' }
        $dir = $incidents[$IncId]
        $proof = [ordered]@{ incident = $IncId; folder = $folder; dropped = $script:HilSink.Dropped
                             writeFailures = $script:HilSink.Failed; ready = $false }
        $captures[$IncId] = $proof
        $completedSnapshots[$IncId] = $false
        if ($Refresh) {
            $dir = Join-Path $dir $folder
            [void][IO.Directory]::CreateDirectory($dir)
            Add-HilNetLifecycle $dir ([ordered]@{ utc = (Get-HilUtc); event = 'onset-reference'; incident = $IncId
                key = 'management-lost|host'; onsetUtc = $mg.onsetUtc })
            Add-HilNetLifecycle $incidents[$IncId] ([ordered]@{ utc = (Get-HilUtc); event = 'evidence-refresh'; folder = $folder })
        }
        $mine = [ordered]@{}; foreach ($k in $open.Keys) { if ($open[$k].incident -eq $IncId) { $mine[$k] = $open[$k].detail } }
        $all = [ordered]@{}; foreach ($k in $open.Keys) { $all[$k] = $open[$k].detail }
        $sa = @{ IncidentsDir = $incidentsDir; Dir = $dir; LockPath = $LockPath; History = $history.ToArray(); Current = $sample
                 TimeoutSeconds = $ProbeTimeoutSeconds; RunnerRoot = $RunnerRoot
                 Reason = ("incident {0}: {1}" -f $IncId, $(if ($mine.Count) { @($mine.Keys) -join '; ' } else { 'recovered before collection' }))
                 Context = [ordered]@{ incident = $IncId; lockState = $lock.State; lockId = $lock.Id; lock = $lock.Owner; incidentAnomalies = $mine; allOpenAnomalies = $all; baseline = $baseline } }
        Add-HilNetLifecycle $dir ([ordered]@{ utc = (Get-HilUtc); event = 'snapshot-started'; dropped = $proof.dropped; writeFailures = $proof.writeFailures; lockState = $lock.State; lockId = $lock.Id })
        $snap = @{ Job = (Start-HilNetSnapshotJob -Script $snapshotScript -Arguments $sa); Incident = $IncId; Dir = $dir; Started = (Get-Date) }
    }
    $writeStatus = {
        try {
            $proof = $null
            if ($mg -and $captures.ContainsKey($mg.incident)) {
                $proof = $captures[$mg.incident]
                $proof.ready = $completedSnapshots[$mg.incident] -and (Test-HilCaptureCurrent $proof $script:HilSink)
            }
            $st = [ordered]@{ evidence = $proof; observerPid = $PID; runtime = $runtime; management = (Get-HilField $sample management); utc = (Get-HilUtc); lock = $lock.State; lockId = $lock.Id; lockWhy = $lock.Why
                        samples = $samples; lastSampleUtc = $lastSampleUtc; maxSampleGapSeconds = [Math]::Round($maxGap, 1); connectivityMeasured = $connMeasured
                        openAnomalies = @(foreach ($k in $open.Keys) { $o = $open[$k]
                            [ordered]@{ key = $k; incident = $o.incident; onsetUtc = $o.onsetUtc; onsetLock = $o.onsetLock; onsetLockId = $o.onsetLockId; detail = $o.detail } })
                        openIncidents = @(& $openIncidents); snapshotRunning = [bool]$snap; snapshotIncident = $(if ($snap) { $snap.Incident } else { '' })
                        pendingSnapshots = @($pending)
                        recoveryCandidate = [ordered]@{ eligible = $candidate; why = $candWhy; note = 'eligibility is independently revalidated (#562)' }
                        recoveryEnabled = $true; recoveryEvaluationIncident = $(if ($evaluation) { $evaluation.Incident } else { '' })
                        logQueue = $(if ($script:HilSink) { $script:HilSink.File.Count } else { 0 }); logStalledSeconds = [Math]::Round((Get-HilNetSinkStall), 1)
                        logDropped = $(if ($script:HilSink) { $script:HilSink.Dropped } else { 0 }); logWriteFailures = $(if ($script:HilSink) { $script:HilSink.Failed } else { 0 })
                        consoleDropped = $(if ($script:HilSink) { $script:HilSink.ConsoleDropped } else { 0 }); logLastError = $(if ($script:HilSink) { $script:HilSink.LastError } else { '' }) } |
                ConvertTo-Json -Depth 5
            $statusPath = Join-Path $OutDir 'status.json'
            if ($script:HilSink) {
                # The file writer decides readiness after draining the records for this sample.
                $ready = if ($candidate -and $proof -and $proof.ready) { $candIncident } else { '' }
                $script:HilSink.Status = @{ Path = $statusPath; Text = $st; ReadyIncident = $ready }
            } else { $st | Set-Content -LiteralPath $statusPath -Encoding UTF8 }
        } catch { }
    }
    try {
        while ($MaxCycles -le 0 -or $cycle -lt $MaxCycles) {
            $cycle++
            # --- Lock context ---------------------------------------------------------------------------------------
            $lock = Get-HilLockState -Path $LockPath
            if ($null -eq $lastLock -or $lock.State -ne $lastLock.State -or $lock.Id -ne $lastLock.Id) {
                $from = if ($lastLock) { $lastLock.State } else { 'start' }
                Write-HilNetLog ("LOCK {0} -> {1} {2} {3}" -f $from, $lock.State, $lock.Id, $lock.Why)
                if ($lastLock) { & $toOpen ([ordered]@{ utc = (Get-HilUtc); event = 'lock'; from = $from; to = $lock.State; lockId = $lock.Id; why = $lock.Why }) }
                $lastLock = $lock
            }
            # --- Sample -----------------------------------------------------------------------------------------------
            $sample = $null; $gapNow = 0.0; $mgConfirmed = $false
            try { $sample = Get-HilNetSample -ManagementRoot $RunnerRoot } catch { Write-HilNetLog "SAMPLE failed: $($_.Exception.Message)" }
            if ($sample) {
                $t = Get-Date; $samples++; $lastSampleUtc = $sample.utc
                if ($lastSampleAt) {
                    $g = ($t - $lastSampleAt).TotalSeconds; if ($g -gt $maxGap) { $maxGap = $g }
                    if ($g -gt $plannedWait + $GapToleranceSeconds) {
                        $gapNow = $g
                        Write-HilNetLog ("SAMPLING GAP {0:N1}s since the previous sample (planned wait {1}s)" -f $g, $plannedWait)
                        & $toOpen ([ordered]@{ utc = (Get-HilUtc); event = 'gap'; seconds = [Math]::Round($g, 1); plannedWaitSeconds = $plannedWait })
                    }
                }
                $lastSampleAt = $t
                $history.Add($sample); while ($history.Count -gt $HistorySamples) { $history.RemoveAt(0) }
                if ($null -eq $baseline -and $prior) {
                    $path = Get-HilField $sample management
                    if (-not $path -or $path.reachable -isnot [bool] -or -not $path.reachable) {
                        $baseline = [ordered]@{}
                        foreach ($p in $prior.baseline.PSObject.Properties) { $baseline[$p.Name] = $p.Value }
                        Write-HilNetLog "resuming recovery baseline from $($prior.incident)"
                    }
                }
                if ($null -eq $baseline) { $baseline = $sample; Write-HilNetLog (Format-HilNetBaseline $baseline) }
                $cm = $null -ne (Get-HilField $sample 'connectivity')
                if ($cm -ne $connMeasured) {
                    $connMeasured = $cm
                    Write-HilNetLog $(if ($cm) { 'CONNECTIVITY measured again' } else { "CONNECTIVITY unmeasured: $(Get-HilField $sample 'connectivityError')" })
                }
                # --- Anomalies: transitions, recoveries, onsets -----------------------------------------------------
                $a = Get-HilNetAssessment -Baseline $baseline -Current $sample
                $now = $a.Anomalies
                $mgConfirmed = $now.Contains('management-lost|host')   # confirmed by this sample, not merely still open
                # Failed queries other than connectivity (logged above): recorded, never read as loss or recovery (PR #572 CR-03).
                $um = @($a.Unmeasured | Where-Object { $_ -ne 'connectivity' }) -join ', '
                if ($um -ne $lastUnmeasured) {
                    $errs = Get-HilField $sample 'measurementErrors'
                    $msg = if ($um) { "UNMEASURED $um" + $(if ($errs) { ': ' + (@(foreach ($n in @($um -split ', ')) { if ($errs.Contains($n)) { "$n=$($errs[$n])" } }) -join '; ') } else { '' }) }
                           else { "MEASURED again: $lastUnmeasured" }
                    Write-HilNetLog $msg
                    & $toOpen ([ordered]@{ utc = $sample.utc; event = $(if ($um) { 'unmeasured' } else { 'measured' }); signals = $(if ($um) { $um } else { $lastUnmeasured }) })
                    $lastUnmeasured = $um
                }
                $new = @($now.Keys | Where-Object { -not $open.Contains($_) })
                $cleared = @($open.Keys | Where-Object { -not $now.Contains($_) -and $a.Unknown -notcontains $_ -and $a.UnknownKinds -notcontains ($_ -split '\|')[0] })
                foreach ($k in @($open.Keys | Where-Object { $now.Contains($_) -and $now[$_] -ne $open[$_].detail })) {
                    Write-HilNetLog ("TRANSITION {0} ({1}) -> ({2}) incident {3}" -f $k, $open[$k].detail, $now[$k], $open[$k].incident)
                    Add-HilNetLifecycle $incidents[$open[$k].incident] ([ordered]@{ utc = $sample.utc; event = 'transition'; key = $k; from = $open[$k].detail; to = $now[$k] })
                    $open[$k].detail = $now[$k]
                }
                $touched = @()
                foreach ($k in $cleared) {
                    $o = $open[$k]; $open.Remove($k); $touched += $o.incident
                    Write-HilNetLog ("RECOVERED {0} (was: {1}) incident {2}" -f $k, $o.detail, $o.incident)
                    Add-HilNetLifecycle $incidents[$o.incident] ([ordered]@{ utc = $sample.utc; event = 'recovered'; key = $k; was = $o.detail; onsetUtc = $o.onsetUtc })
                }
                $still = & $openIncidents
                foreach ($i in @($touched | Select-Object -Unique)) {
                    if ($still -contains $i) { Write-HilNetLog ("PARTIAL recovery of incident {0}; open: {1}" -f $i, (@($open.Keys | Where-Object { $open[$_].incident -eq $i }) -join '; ')) }
                    else { Write-HilNetLog "INCIDENT $i closed"; Add-HilNetLifecycle $incidents[$i] ([ordered]@{ utc = $sample.utc; event = 'closed' }) }
                }
                if ($new.Count -gt 0) {
                    $seq++
                    $incId = '{0}-{1}' -f (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssfffZ'), $seq
                    $incidents[$incId] = Join-Path $incidentsDir $incId
                    New-Item -ItemType Directory -Path $incidents[$incId] -Force | Out-Null
                    foreach ($k in $new) {
                        $open[$k] = @{ incident = $incId; onsetUtc = $sample.utc; onsetLock = $lock.State; onsetLockId = $lock.Id; detail = $now[$k] }
                        Write-HilNetLog ("ANOMALY {0} ({1}) incident {2} lock {3} {4}" -f $k, $now[$k], $incId, $lock.State, $lock.Id)
                        Add-HilNetLifecycle $incidents[$incId] ([ordered]@{ utc = $sample.utc; event = 'onset'; key = $k; detail = $now[$k]; incident = $incId; lock = $lock.State; lockId = $lock.Id })
                    }
                    Add-HilNetLifecycle $incidents[$incId] ([ordered]@{ utc = $sample.utc; event = 'observations'; lockState = $lock.State; lockId = $lock.Id; lockWhy = $lock.Why
                                                                       lock = $lock.Owner; baseline = $baseline; sample = $sample })
                    if (-not $snap) { . $startSnap $incId }
                    elseif ($pending.Count -lt $MaxQueuedSnapshots) {
                        $pending.Add($incId)
                        Write-HilNetLog "snapshot queued: incident $incId (collector busy with incident $($snap.Incident))"
                        Add-HilNetLifecycle $incidents[$incId] ([ordered]@{ utc = (Get-HilUtc); event = 'snapshot-queued'; busyWith = $snap.Incident })
                    } else {
                        Write-HilNetLog "snapshot skipped: incident $incId (queue of $MaxQueuedSnapshots full)"
                        Add-HilNetLifecycle $incidents[$incId] ([ordered]@{ utc = (Get-HilUtc); event = 'snapshot-skipped'; why = "queue of $MaxQueuedSnapshots full" })
                    }
                }
                $u = Update-HilNetBaseline -Baseline $baseline -Current $sample -OpenKeys @($open.Keys)
                if ($u.Changes.Count) { $baseline = $u.Baseline; Write-HilNetLog ("BASELINE extended: {0}" -f ($u.Changes -join '; ')) }
            }
            # --- Recovery candidate (observational only) --------------------------------------------------------------
            # Only consecutive samples that confirm the management loss while the lock is verifiably absent count (PR #572 CR-01).
            # A failed or inconclusive observation, a sampling gap or a lock that is not verifiably absent makes the candidate
            # ineligible and restarts its persistence window; the open management anomaly itself stays open.
            # Records the log sink could not keep (queue full, not writable) are reported once room is available again.
            $lost = 0; $stall = Get-HilNetSinkStall
            if ($script:HilSink) {
                $lost = $script:HilSink.Dropped + $script:HilSink.Failed
                if ($lost -gt $lostReported -and $script:HilSink.File.Count -lt $script:HilSink.Limit) {
                    $msg = Format-HilNetLoss $script:HilSink ($lost - $lostReported)
                    $ev = [ordered]@{ utc = (Get-HilUtc); event = 'evidence-incomplete'; notPersisted = ($lost - $lostReported); dropped = $script:HilSink.Dropped; notWritable = $script:HilSink.Failed; lastError = $script:HilSink.LastError }
                    $lostReported = $lost
                    Write-HilNetLog $msg
                    & $toOpen $ev
                }
            }
            $mg = if ($open.Contains('management-lost|host')) { $open['management-lost|host'] } else { $null }
            $clock = Get-HilReassessmentUtc
            $due = $false
            if ($mg) {
                $candIncident = $mg.incident
                $due = -not $nextCheck.ContainsKey($candIncident) -or $clock -ge $nextCheck[$candIncident]
                if ($due) {
                    $nextCheck[$candIncident] = $clock.AddSeconds($ReassessSeconds)
                    if (-not $evaluation) {
                        $dispatched.Remove($candIncident)
                        $retryAfter.Remove($candIncident)
                    }
                }
            }
            $persisting = $false
            $why = if (-not $mg) { 'no management outage' }
                   elseif (-not $sample) { 'sample failed: management outage not confirmed' }
                   elseif ($lock.State -ne 'none') { "lock $($lock.State): HIL lock absence not verified" }
                   elseif ($gapNow -gt 0) { "sampling gap {0:N1}s: observation interrupted" -f $gapNow }
                   elseif ($stall -gt $LogStallSeconds) { "log sink stalled {0:N1}s: evidence not persisted" -f $stall }
                   elseif ($lost -ne $lostSeen) { "evidence not persisted: {0} log/lifecycle record(s) dropped or not writable" -f ($lost - $lostSeen) }
                   elseif (-not $mgConfirmed) { 'management outage not confirmed in this sample (unmeasured or inconclusive)' }
                   else {
                       $persisting = $true
                       if ($null -eq $candSince) { $candSince = $t }
                       # Collector startup after this sample is not another confirmed outage observation.
                       $held = ($t - $candSince).TotalSeconds
                       if ($held -lt $CandidateSeconds) { "confirmed management outage with verified lock absence persisted {0:N0}s < {1}s" -f $held, $CandidateSeconds } else { '' }
                   }
            if (-not $persisting) { $candSince = $null }
            $lostSeen = $lost
            $elig = -not $why
            if ($elig) { $why = 'observational candidate: persistent management outage with verified HIL lock absence; separate evaluator must revalidate (#562)' }
            if ($elig -ne $candidate) {
                Write-HilNetLog $(if ($elig) { "RECOVERY-CANDIDATE eligible: $why" } elseif (-not $mg) { "RECOVERY-CANDIDATE cleared: $why" } else { "RECOVERY-CANDIDATE invalidated: $why" })
                if ($candIncident) { Add-HilNetLifecycle $incidents[$candIncident] ([ordered]@{ utc = (Get-HilUtc); event = 'candidate'; eligible = $elig; why = $why }) }
                $candidate = $elig
            }
            $candWhy = $why
            # --- Snapshot collector -------------------------------------------------------------------------------------
            if ($snap -and ($snap.Job.State -ne 'Running' -or ((Get-Date) - $snap.Started).TotalSeconds -gt $snapLimit)) {
                $protect = @(& $protectedIncidents)
                $completedSnapshots[$snap.Incident] = Complete-HilNetSnapshotJob -Job $snap.Job -Dir $snap.Dir -LimitSeconds $snapLimit -IncidentsDir $incidentsDir -Protect $protect
                $snap = $null
            }
            if (-not $snap -and $pending.Count -gt 0) { $next = $pending[0]; $pending.RemoveAt(0); . $startSnap $next }
            # Dispatch only from successfully published, clean evidence for the same incident; never wait.
            if ($evaluation -and $evaluation.Process.HasExited) {
                $code = $evaluation.Process.ExitCode
                # A missing summary must not consume the outage. Only the evaluator can
                # authorize work, after rereading the durable reservation and lock.
                if ($due -and $evaluation.Incident -ceq $candIncident) {
                    $dispatched.Remove($candIncident)
                    $retryAfter.Remove($candIncident)
                }
                $dir = $incidents[$evaluation.Incident]
                try {
                    $result = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $dir 'recovery-evaluation.json'))) -ErrorAction Stop
                    if ($result.incident -cne $evaluation.Incident -or $result.pid -ne $evaluation.Process.Id -or
                        -not $result.decision -or -not $result.why) { throw 'unmatched or incomplete evaluation record' }
                    $outcome = "$($result.decision) - $($result.why)"
                    $next = Get-HilField $result 'reassessUtc'
                    if ($code -eq 3 -and $result.why -match 'snapshot evidence invalid') {
                        $needsRefresh[$evaluation.Incident] = $true
                    }
                    if ($next -and $code -eq 2) {
                        # Preserve the quicker next-adapter path for a settled attempt.
                        # A cooldown limits actions, never observation or the periodic check.
                        $resume = [datetime]::Parse($next).ToUniversalTime()
                        if ($resume -le $clock) { $nextCheck[$evaluation.Incident] = $clock }
                        else { $resumeAfter = $resume }
                    }
                    $phase = Get-HilField $result 'phase'
                    $attempted = Get-HilField $result 'attempted'
                    if ($phase) { $outcome += " [phase=$phase attempted=$attempted]" }
                    # Exit 3 alone includes permanent safety refusals. Only the matching
                    # exited controller can attest to exhausted sharing retries before action.
                    if ($code -eq 3 -and $result.decision -ceq 'REFUSED' -and $phase -ceq 'TRANSIENT_PRE_ACTION' -and
                        $attempted -is [bool] -and -not $attempted) {
                        $id = $evaluation.Incident
                        $block = if ($retryAfter.ContainsKey($id)) { 'reevaluation limit reached' }
                                 elseif (-not $mg -or $id -cne $candIncident) { 'original outage no longer open' }
                                 else { Get-HilNetRetryBlock $dir }
                        if ($block) { $outcome += "; no reevaluation: $block" }
                        else {
                            $retryAfter[$id] = $samples
                            $dispatched.Remove($id)
                            $outcome += '; one fresh reevaluation pending'
                        }
                    }
                } catch { $outcome = "evaluation result unavailable: $($_.Exception.Message)" }
                $outcome += "; next reassessment $($nextCheck[$evaluation.Incident].ToString('o'))"
                Write-HilNetLog "RECOVERY-EVALUATION completed: incident $($evaluation.Incident), exit $code, $outcome"
                Add-HilNetLifecycle $dir ([ordered]@{ utc = (Get-HilUtc); event = 'recovery-evaluation-completed'; exitCode = $code; why = $outcome })
                $evaluation.Process.Dispose(); $evaluation = $null
            }
            $decision = ''
            $current = $mg -and (Test-HilCaptureCurrent $captures[$candIncident] $script:HilSink)
            if ($due -and $mgConfirmed -and -not $evaluation -and -not $snap -and -not $pending.Count -and
                (-not $current -or -not $completedSnapshots[$candIncident] -or $needsRefresh[$candIncident])) {
                try {
                    . $startSnap $candIncident -Refresh
                    $needsRefresh.Remove($candIncident)
                    $decision = 'collecting fresh evidence'
                } catch {
                    $decision = "evidence refresh failed: $($_.Exception.Message)"
                }
            }
            # Record each change of refusal reason once. Repeating an unchanged refusal every
            # sample would keep adding work to the very evidence queue we need to drain.
            $refusal = if (-not $mg -or $dispatched.ContainsKey($candIncident)) { '' }
                       elseif (-not $candidate) { $candWhy }
                       elseif ($clock -lt $resumeAfter) { 'persisted recovery cooldown' }
                       elseif ($evaluation) { "evaluation still running for incident $($evaluation.Incident)" }
                       elseif (-not $completedSnapshots[$candIncident]) { 'successful snapshot not confirmed' }
                       elseif (-not $current -or $needsRefresh[$candIncident]) {
                           "evidence incomplete: dropped=$($script:HilSink.Dropped) writeFailures=$($script:HilSink.Failed)" }
                       elseif ($retryAfter.ContainsKey($candIncident) -and $script:HilSink.ReadySample -le $retryAfter[$candIncident]) {
                           'waiting for fresh status after transient pre-action refusal' }
                       elseif ($script:HilSink.ReadyIncident -ne $candIncident -or $script:HilSink.File.Count -ne 0) {
                           'waiting for persisted evidence and matching status publication' }
                       else { '' }
            if ($mg -and $candidate -and -not $refusal -and $retryAfter.ContainsKey($candIncident) -and -not $dispatched.ContainsKey($candIncident)) {
                $refusal = Get-HilNetRetryBlock $incidents[$candIncident]
                if ($refusal) { $dispatched[$candIncident] = $true }
            }
            if ($mg -and $candidate -and -not $refusal -and -not $evaluation -and -not $dispatched.ContainsKey($candIncident)) {
                try {
                    $state = Read-HilRecoveryState $OutDir
                    if ($state -and $state.phase -eq 'pending') { $refusal = 'outstanding recovery reservation' }
                    elseif ($state -and $state.phase -eq 'cooldown') {
                        $resumeAfter = [datetime]::Parse($state.updatedUtc).ToUniversalTime().AddSeconds($script:HilRecoveryCooldown)
                        if ($clock -lt $resumeAfter) { $refusal = 'persisted recovery cooldown' }
                    }
                } catch { $refusal = "recovery state unavailable: $($_.Exception.Message)" }
            }
            if ($refusal -and $lastRefusal -ne "$candIncident|$refusal") {
                Write-HilNetLog "RECOVERY-EVALUATION refused: incident $candIncident, $refusal"
                Add-HilNetLifecycle $incidents[$candIncident] ([ordered]@{ utc = (Get-HilUtc); event = 'recovery-evaluation-refused'; why = $refusal })
            }
            $lastRefusal = "$candIncident|$refusal"
            if ($mg -and $candidate -and -not $refusal -and -not $evaluation -and -not $dispatched.ContainsKey($candIncident)) {
                $dispatched[$candIncident] = $true
                try {
                    $p = Start-HilNetRecoveryEvaluation -Incident $candIncident -OutDir $OutDir -LockPath $LockPath -Execute
                    $decision = 'evaluator launched'
                    $evaluation = @{ Process = $p; Incident = $candIncident }
                    Write-HilNetLog "RECOVERY-EVALUATION started: incident $candIncident, pid $($p.Id), execution enabled, $candWhy"
                    Add-HilNetLifecycle $incidents[$candIncident] ([ordered]@{ utc = (Get-HilUtc); event = 'recovery-evaluation-started'; pid = $p.Id; why = $candWhy })
                } catch {
                    $decision = "launch failed: $($_.Exception.Message)"
                    Write-HilNetLog "RECOVERY-EVALUATION launch failed: incident $candIncident, $($_.Exception.Message); next reassessment $($nextCheck[$candIncident].ToString('o'))"
                    Add-HilNetLifecycle $incidents[$candIncident] ([ordered]@{ utc = (Get-HilUtc); event = 'recovery-evaluation-launch-failed'; why = $_.Exception.Message })
                }
            }
            if ($due) {
                if (-not $decision) {
                    $decision = if ($refusal) { $refusal } elseif ($evaluation) { 'evaluation in progress' } else { 'waiting for fresh evaluation' }
                }
                $nextUtc = $nextCheck[$candIncident].ToString('o')
                Write-HilNetLog "RECOVERY-REASSESSMENT incident $candIncident, $decision, next $nextUtc"
                Add-HilNetLifecycle $incidents[$candIncident] ([ordered]@{ utc = (Get-HilUtc); event = 'recovery-reassessment'
                    decision = $decision; nextUtc = $nextUtc })
            }
            . $writeStatus
            $plannedWait = if ($lock.State -ne 'none' -or $open.Count -gt 0 -or $snap -or $pending.Count -gt 0) { $IntervalSeconds } else { $IdleSeconds }
            Start-Sleep -Seconds $plannedWait
        }
        # Only reached with -MaxCycles: let a running snapshot finish within its limit.
        if ($snap) {
            [void](Wait-Job -Job $snap.Job -Timeout ([Math]::Max(1, $snapLimit - [int]((Get-Date) - $snap.Started).TotalSeconds)))
            [void](Complete-HilNetSnapshotJob -Job $snap.Job -Dir $snap.Dir -LimitSeconds $snapLimit -IncidentsDir $incidentsDir -Protect (@(& $protectedIncidents)))
            $snap = $null
        }
    } finally {
        # Also on Ctrl+C: what was not collected and what is still unresolved is recorded, never dropped.
        foreach ($i in @($pending)) {
            Write-HilNetLog "snapshot not collected: incident $i (observer stopped)"
            Add-HilNetLifecycle $incidents[$i] ([ordered]@{ utc = (Get-HilUtc); event = 'snapshot-not-collected'; why = 'observer stopped' })
        }
        if ($open.Count -gt 0) {
            Write-HilNetLog ("observer stopped with unresolved anomalies: {0}" -f (@($open.Keys) -join '; '))
            & $toOpen ([ordered]@{ utc = (Get-HilUtc); event = 'observer-stopped'; unresolved = @($open.Keys) })
        } else { Write-HilNetLog 'observer stopped' }
        if ($lock) { . $writeStatus }
        $S = $script:HilSink
        $blockedWriters = Stop-HilNetSinks
        # Records lost in the last cycles (queue full at stop) are reported with one direct line once the file writer has
        # finished; with a writer still blocked the file is not touched and the warning above stands.
        if ($S -and ($S.Dropped + $S.Failed) -gt $lostReported) {
            $line = '[{0}] {1}' -f (Get-HilUtc), (Format-HilNetLoss $S (($S.Dropped + $S.Failed) - $lostReported) ' at stop')
            if ($blockedWriters -eq 0) { try { [IO.File]::AppendAllText((Join-Path $OutDir 'observer.log'), $line + "`r`n", (New-Object System.Text.UTF8Encoding($false))) } catch { Write-Warning $line } }
            else { Write-Warning $line }
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-HilNetObserver }
