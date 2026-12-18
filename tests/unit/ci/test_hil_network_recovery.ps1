# test_hil_network_recovery.ps1
# TEST-HILNETREC-*: offline checks of the controlled management-connectivity recovery tool tools/ci/Invoke-HilNetRecovery.ps1
# (#562 Policy A; observer #566).  The script is dot-sourced (nothing runs).  Every input is a fixture in a temporary
# directory: observer status.json, incident folders, lock file (temporary path - the real machine lock is never read or
# written).  Network samples, the clock, sleeping and the adapter cycle are injected: no real adapter is touched, no traffic.
# Not HIL evidence: recovery on physical hardware requires separately authorized verification.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path (Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Definition) -Parent) -Parent) -Parent
$Tool = Join-Path $RepoRoot 'tools\ci\Invoke-HilNetRecovery.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_check { param([string]$n, [bool]$ok, [string]$why)
    $script:total++
    if ($ok) { $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
    else { $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red } }
function tc_scenario([string]$N, [scriptblock]$Body) {
    try { $res = & $Body; tc_check $N ([bool]$res.Ok) ([string]$res.Why) } catch { tc_check $N $false ("exception: {0} at {1}" -f $_.Exception.Message, $_.InvocationInfo.PositionMessage) } }

Write-Host ""
Write-Host "TEST-HILNETREC: controlled management-connectivity recovery (#562)" -ForegroundColor Cyan

$Tmp = Join-Path $env:TEMP ("hilnetrec_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null
if (-not (Test-Path -LiteralPath $Tool)) {
    tc_check 'TEST-HILNETREC-000-tool-exists' $false "missing $Tool"
    Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total)
    exit 1
}
. $Tool -OutDir (Join-Path $Tmp 'unused') -LockPath (Join-Path $Tmp 'unused.lock')

# --- Fixtures -----------------------------------------------------------------------------------------------
# Interfaces by stable identity (GUID); ifIndex/name are diagnostic.  G9 and G14: Internet-connected management-capable ports
# at baseline; G7: a permanently disconnected control.  Documentation addresses only (RFC 5737).
$G9 = '{00000000-0000-0000-0000-000000000009}'; $G14 = '{00000000-0000-0000-0000-000000000014}'; $G7 = '{00000000-0000-0000-0000-000000000007}'
function New-Ad([int]$If, [string]$Id, [string]$Status = 'Up', [string]$Admin = 'Up', [string]$Media = 'Connected') {
    [ordered]@{ ifIndex = $If; id = $Id; name = "Ethernet $If"; status = $Status; admin = $Admin; media = $Media } }
function New-NetSample {
    param([hashtable]$Conn = @{ 9 = 'Internet'; 14 = 'Internet' }, $Adapters = $null, $Routes = $null, [switch]$ConnUnmeasured)
    if ($null -eq $Adapters) { $Adapters = @((New-Ad 9 $G9), (New-Ad 14 $G14), (New-Ad 7 $G7 'Disconnected' 'Up' 'Disconnected')) }
    if ($null -eq $Routes) { $Routes = @([ordered]@{ ifIndex = 9; ifAlias = 'Ethernet 9'; nextHop = '192.0.2.1'; metric = 0 }, [ordered]@{ ifIndex = 14; ifAlias = 'Ethernet 14'; nextHop = '192.0.2.1'; metric = 0 }) }
    # Direct assignment: an if-expression would turn a measured empty profile list @() into $null (unmeasured).
    $profiles = $null
    if (-not $ConnUnmeasured) { $profiles = @(foreach ($k in $Conn.Keys) { [ordered]@{ ifIndex = $k; ifAlias = "Ethernet $k"; ipv4 = $Conn[$k] } }) }
    [ordered]@{ utc = ''; defaultRoutes = @($Routes)
                ipv4 = @([ordered]@{ ifIndex = 9; ifAlias = 'Ethernet 9'; ip = '192.0.2.9'; origin = 'Dhcp' }, [ordered]@{ ifIndex = 14; ifAlias = 'Ethernet 14'; ip = '192.0.2.14'; origin = 'Dhcp' })
                adapters = @($Adapters); connectivity = $profiles; connectivityError = $(if ($ConnUnmeasured) { 'simulated failure' } else { '' })
                filterService = 'Running'; measurementErrors = @{} }
}
$Healthy = New-NetSample
$Outage = New-NetSample -Conn @{ 9 = 'NoTraffic'; 14 = 'NoTraffic' }

# One fixture: OutDir with status.json, incidents\<id>\ (incident.json with baseline, lifecycle.jsonl), lock path (absent).
function New-Fixture {
    param([switch]$NoSnapshot, [switch]$NoBaseline, [switch]$NoManagement, [switch]$Attempted, [int]$LogDropped = 0, [int]$LogStalled = 0,
          [switch]$NoStatus, [switch]$BadStatus, [int]$StatusAge = 0)
    $d = Join-Path $Tmp ("fx_{0}" -f (Get-Random)); $inc = 'INC-1'
    $id = Join-Path $d "incidents\$inc"; New-Item -ItemType Directory -Path $id -Force | Out-Null
    $ctx = [ordered]@{ incident = $inc; baseline = $(if ($NoBaseline) { $null } else { $Healthy }) }
    ([ordered]@{ schema = 'avb-hil-netmon-incident/1'; host = $env:COMPUTERNAME; reason = "incident $inc"; context = $ctx; current = $Outage } | ConvertTo-Json -Depth 8) |
        Set-Content -LiteralPath (Join-Path $id 'incident.json') -Encoding UTF8
    $lc = @('{"utc":"2026-12-18T18:29:53Z","event":"onset","key":"management-lost|host","incident":"INC-1"}', '{"utc":"2026-12-18T18:29:53Z","event":"snapshot-started"}')
    if (-not $NoSnapshot) { $lc += '{"utc":"2026-12-18T18:30:05Z","event":"snapshot-completed","outcome":"Completed","errors":""}' }
    $lc | Set-Content -LiteralPath (Join-Path $id 'lifecycle.jsonl') -Encoding UTF8
    if ($Attempted) { '{"decision":"RECOVERED"}' | Set-Content -LiteralPath (Join-Path $id 'recovery-attempt.json') -Encoding UTF8 }
    $f = [pscustomobject]@{ Dir = $d; Incident = $inc; IncDir = $id; Lock = (Join-Path $d 'hil.lock'); Status = (Join-Path $d 'status.json')
                            NoManagement = [bool]$NoManagement; LogDropped = $LogDropped; LogStalled = $LogStalled; NoStatus = [bool]$NoStatus; BadStatus = [bool]$BadStatus; StatusAge = $StatusAge }
    Set-FixtureStatus $f $script:vt
    return $f
}
# The observer's status.json as it would be after its latest sample at $Utc.
function Set-FixtureStatus($F, [datetime]$Utc) {
    if ($F.NoStatus) { return }
    if ($F.BadStatus) { Set-Content -LiteralPath $F.Status -Value '{ not json' -Encoding UTF8; return }
    $Utc = $Utc.AddSeconds(-$F.StatusAge)
    $open = @([ordered]@{ key = "connectivity-lost|$G9"; incident = $F.Incident; onsetUtc = '2026-12-18T18:29:53Z' })
    if (-not $F.NoManagement) { $open += [ordered]@{ key = 'management-lost|host'; incident = $F.Incident; onsetUtc = '2026-12-18T18:29:53Z' } }
    ([ordered]@{ observerPid = 1; utc = $Utc.ToString('o'); lastSampleUtc = $Utc.ToString('o'); lock = 'none'; connectivityMeasured = $true
                 openAnomalies = $open; openIncidents = @($F.Incident); recoveryCandidate = [ordered]@{ eligible = $true; why = 'fixture' }
                 logQueue = 0; logStalledSeconds = $F.LogStalled; logDropped = $F.LogDropped; logWriteFailures = 0 } | ConvertTo-Json -Depth 6) |
        Set-Content -LiteralPath $F.Status -Encoding UTF8
}
function New-LockFile([string]$Path, $Owner) { ($Owner | ConvertTo-Json -Compress) | Set-Content -LiteralPath $Path -Encoding UTF8 }

# Injected environment.  Virtual clock; scripted samples (the last repeats); per-sample hook; recorded adapter cycles.
$script:vt = [datetime]::new(2026, 12, 18, 18, 40, 0, [DateTimeKind]::Utc)
function Invoke-Rec {
    param($F, [object[]]$Samples, [switch]$Execute, [scriptblock]$OnSample = $null, [scriptblock]$Cycle = $null, [scriptblock]$EnterLock = $null,
          [int]$Persist = 20, [int]$Interval = 5, [int]$Verify = 20)
    $script:recSamples = @($Samples); $script:recIdx = 0; $script:recCycles = @(); $script:recFx = $F; $script:recOnSample = $OnSample
    $script:HilRecClock = { $script:vt }
    $script:HilRecSleep = { param([double]$s) $script:vt = $script:vt.AddSeconds($s) }
    $script:HilRecSample = {
        $i = [Math]::Min($script:recIdx, $script:recSamples.Count - 1); $script:recIdx++
        if ($script:recOnSample) { & $script:recOnSample $script:recIdx }
        Set-FixtureStatus $script:recFx $script:vt
        $s = $script:recSamples[$i] | ConvertTo-Json -Depth 6 | ConvertFrom-Json   # an independent copy, as from a real query
        $s.utc = $script:vt.ToString('o'); return $s }
    $script:HilRecCycle = if ($Cycle) { $Cycle } else { { param($Target) $script:recCycles += $Target.id; @{ Ok = $true; Why = ''; Disabled = $true; Enabled = $true } } }
    if ($EnterLock) { $script:HilRecEnterLock = $EnterLock } else { $script:HilRecEnterLock = $script:HilRecEnterLockDefault }
    return (Invoke-HilNetRecovery -OutDir $F.Dir -LockPath $F.Lock -PersistSeconds $Persist -IntervalSeconds $Interval -VerifySeconds $Verify -Execute:$Execute)
}
function Get-AttemptRecord($F) { $p = Join-Path $F.IncDir 'recovery-attempt.json'; if (Test-Path -LiteralPath $p) { Get-Content -LiteralPath $p -Raw | ConvertFrom-Json } else { $null } }
function Get-DecisionRecords($F) { @(Get-ChildItem -LiteralPath (Join-Path $F.Dir 'recovery') -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json }) }
function Test-Refused($R, $F, [string]$Pattern) {
    $recs = @(Get-DecisionRecords $F)
    $ok = ($R.Decision -eq 'REFUSED') -and ($R.Why -match $Pattern) -and (@($script:recCycles).Count -eq 0) -and ($null -eq (Get-AttemptRecord $F)) -and
          (-not (Test-Path -LiteralPath $F.Lock) -or $script:lockPreexisting) -and ($recs.Count -eq 1) -and ($recs[0].decision -eq 'REFUSED')
    @{ Ok = $ok; Why = "decision={0} why='{1}' cycles={2} attempt={3} records={4}" -f $R.Decision, $R.Why, @($script:recCycles).Count, [bool](Get-AttemptRecord $F), $recs.Count }
}
$script:lockPreexisting = $false

# --- Refusal conditions: observer evidence --------------------------------------------------------------------
tc_scenario 'TEST-HILNETREC-001-missing-or-unreadable-observer-status-refuses' {
    $a = New-Fixture -NoStatus; $ra = Invoke-Rec $a @($Outage) -Execute; $ta = Test-Refused $ra $a 'observer status'
    $b = New-Fixture -BadStatus; $rb = Invoke-Rec $b @($Outage) -Execute; $tb = Test-Refused $rb $b 'observer status'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "missing: $($ta.Why) | unreadable: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-002-stale-observer-status-refuses' {
    $f = New-Fixture -StatusAge 300     # the observer's latest sample is 5 minutes old: it is not observing now
    $r = Invoke-Rec $f @($Outage) -Execute
    Test-Refused $r $f 'observer status .*old' }

tc_scenario 'TEST-HILNETREC-003-unpersisted-or-dropped-observer-evidence-refuses' {
    $a = New-Fixture -LogDropped 3; $ra = Invoke-Rec $a @($Outage) -Execute; $ta = Test-Refused $ra $a 'evidence'
    $b = New-Fixture -LogStalled 12; $rb = Invoke-Rec $b @($Outage) -Execute; $tb = Test-Refused $rb $b 'evidence'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "dropped: $($ta.Why) | stalled: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-004-no-open-management-outage-in-observer-refuses' {
    $f = New-Fixture -NoManagement; $r = Invoke-Rec $f @($Outage) -Execute; Test-Refused $r $f 'no open management' }

tc_scenario 'TEST-HILNETREC-005-incident-without-completed-snapshot-or-baseline-refuses' {
    $a = New-Fixture -NoSnapshot; $ra = Invoke-Rec $a @($Outage) -Execute; $ta = Test-Refused $ra $a 'snapshot'
    $b = New-Fixture -NoBaseline; $rb = Invoke-Rec $b @($Outage) -Execute; $tb = Test-Refused $rb $b 'baseline'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "no snapshot: $($ta.Why) | no baseline: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-006-an-incident-is-never-recovered-twice' {
    $f = New-Fixture -Attempted; $r = Invoke-Rec $f @($Outage) -Execute
    $recs = @(Get-DecisionRecords $f)
    @{ Ok = ($r.Decision -eq 'REFUSED') -and ($r.Why -match 'already attempted') -and (@($script:recCycles).Count -eq 0) -and ((Get-AttemptRecord $f).decision -eq 'RECOVERED') -and ($recs.Count -eq 1)
       Why = "decision={0} why='{1}' cycles={2}" -f $r.Decision, $r.Why, @($script:recCycles).Count } }

# --- Refusal conditions: HIL lock ----------------------------------------------------------------------------
$dead = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c exit 0' -PassThru -WindowStyle Hidden; $dead.WaitForExit()
tc_scenario 'TEST-HILNETREC-007-active-stale-unreadable-or-indeterminate-lock-refuses-and-is-never-changed' {
    $res = @()
    foreach ($case in @(
            @{ n = 'active';        o = [ordered]@{ kind = 'local'; label = 't'; host = $env:COMPUTERNAME; pid = $PID; acquiredUtc = 'a1' } },
            @{ n = 'stale';         o = [ordered]@{ kind = 'local'; label = 't'; host = $env:COMPUTERNAME; pid = $dead.Id; acquiredUtc = 'a2' } },
            @{ n = 'indeterminate'; o = [ordered]@{ kind = 'local'; label = 't'; host = 'SOME-OTHER-HOST'; pid = $PID; acquiredUtc = 'a3' } },
            @{ n = 'unreadable';    o = $null })) {
        $f = New-Fixture
        if ($null -eq $case.o) { Set-Content -LiteralPath $f.Lock -Value '{ not json' -Encoding UTF8 } else { New-LockFile $f.Lock $case.o }
        $h = (Get-FileHash -LiteralPath $f.Lock).Hash
        $script:lockPreexisting = $true
        $r = Invoke-Rec $f @($Outage) -Execute
        $t = Test-Refused $r $f "lock .*$($case.n)"
        $script:lockPreexisting = $false
        $res += @{ n = $case.n; ok = $t.Ok -and (Test-Path -LiteralPath $f.Lock) -and ((Get-FileHash -LiteralPath $f.Lock).Hash -eq $h); why = $t.Why }
    }
    @{ Ok = (@($res | Where-Object { -not $_.ok }).Count -eq 0); Why = (@($res | ForEach-Object { "$($_.n): ok=$($_.ok) $($_.why)" }) -join ' | ') } }

# --- Refusal conditions: own measurement and persistence --------------------------------------------------------
tc_scenario 'TEST-HILNETREC-008-own-measurement-must-confirm-the-outage-not-the-observer-candidate' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Healthy) -Execute     # the observer still reports eligible; the tool measures Internet
    Test-Refused $r $f 'not confirmed' }

tc_scenario 'TEST-HILNETREC-009-unmeasured-or-inconclusive-connectivity-refuses' {
    $a = New-Fixture; $ra = Invoke-Rec $a @((New-NetSample -ConnUnmeasured)) -Execute; $ta = Test-Refused $ra $a 'not confirmed'
    $b = New-Fixture; $rb = Invoke-Rec $b @((New-NetSample -Conn @{ 9 = 'NoTraffic' })) -Execute    # G14 Up without a profile: inconclusive
    $tb = Test-Refused $rb $b 'not confirmed'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "unmeasured: $($ta.Why) | inconclusive: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-010-outage-must-persist-through-the-whole-window' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Outage, $Outage, $Healthy, $Outage) -Execute
    $t = Test-Refused $r $f 'not confirmed'
    @{ Ok = $t.Ok -and ($script:recIdx -eq 3); Why = "$($t.Why) samplesTaken=$($script:recIdx)" } }

tc_scenario 'TEST-HILNETREC-011-lock-acquired-by-a-job-during-the-window-refuses' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -Execute -OnSample { param($n) if ($n -eq 3) { New-LockFile $script:recFx.Lock ([ordered]@{ kind = 'local'; label = 'job'; host = $env:COMPUTERNAME; pid = $PID; acquiredUtc = 'j1' }) } }
    $script:lockPreexisting = $true; $t = Test-Refused $r $f 'lock .*active'; $script:lockPreexisting = $false
    @{ Ok = $t.Ok -and (Test-Path -LiteralPath $f.Lock) -and ((Get-Content -LiteralPath $f.Lock -Raw) -match '"label":"job"'); Why = $t.Why } }

tc_scenario 'TEST-HILNETREC-012-sampling-gap-in-the-window-refuses' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -Execute -OnSample { param($n) if ($n -eq 2) { $script:vt = $script:vt.AddSeconds(40) } }
    Test-Refused $r $f 'gap' }

tc_scenario 'TEST-HILNETREC-013-no-capability-eligible-target-refuses' {
    # Both management ports disconnected (media) or administratively disabled: cycling cannot help, no target.
    $ads = @((New-Ad 9 $G9 'Disconnected' 'Up' 'Disconnected'), (New-Ad 14 $G14 'Disabled' 'Down' 'Unknown'), (New-Ad 7 $G7 'Disconnected' 'Up' 'Disconnected'))
    $f = New-Fixture; $r = Invoke-Rec $f @((New-NetSample -Conn @{} -Adapters $ads)) -Execute
    Test-Refused $r $f 'no eligible target' }

# --- Exclusive ownership and revalidation under the lock ----------------------------------------------------------
tc_scenario 'TEST-HILNETREC-014-lock-not-acquirable-refuses-without-action' {
    $f = New-Fixture
    $enter = { param([string]$Label, [string]$Path)
               New-LockFile $Path ([ordered]@{ kind = 'local'; label = 'raced'; host = $env:COMPUTERNAME; pid = $PID; acquiredUtc = 'r1' })   # a job wins the race
               & $script:HilRecEnterLockDefault $Label $Path }
    $r = Invoke-Rec $f @($Outage) -Execute -EnterLock $enter
    $script:lockPreexisting = $true; $t = Test-Refused $r $f 'lock'; $script:lockPreexisting = $false
    @{ Ok = $t.Ok -and ((Get-Content -LiteralPath $f.Lock -Raw) -match '"label":"raced"'); Why = $t.Why } }

tc_scenario 'TEST-HILNETREC-015-revalidation-under-the-lock-refuses-and-releases-the-lock' {
    $f = New-Fixture; $n = 5   # 20 s window at 5 s = 5 samples; the 6th is taken under the lock
    $r = Invoke-Rec $f @($Outage, $Outage, $Outage, $Outage, $Outage, $Healthy) -Execute
    $t = Test-Refused $r $f 'under the lock.*not confirmed'
    @{ Ok = $t.Ok -and ($script:recIdx -eq ($n + 1)) -and -not (Test-Path -LiteralPath $f.Lock); Why = "$($t.Why) samples=$($script:recIdx) lockLeft=$(Test-Path -LiteralPath $f.Lock)" } }

# --- Dry run (default) and execution ------------------------------------------------------------------------------
tc_scenario 'TEST-HILNETREC-016-dry-run-decides-without-lock-marker-or-adapter-change' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Outage)
    $recs = @(Get-DecisionRecords $f)
    @{ Ok = ($r.Decision -eq 'WOULD_RECOVER') -and ($r.Target.id -eq $G9) -and (@($script:recCycles).Count -eq 0) -and -not (Test-Path -LiteralPath $f.Lock) -and
            ($null -eq (Get-AttemptRecord $f)) -and ($recs.Count -eq 1) -and ($recs[0].decision -eq 'WOULD_RECOVER') -and ($recs[0].target.id -eq $G9) -and ($recs[0].incident -eq $f.Incident)
       Why = "decision={0} why='{1}' target={2} cycles={3} records={4}" -f $r.Decision, $r.Why, $(if ($r.Target) { $r.Target.id }), @($script:recCycles).Count, $recs.Count } }

tc_scenario 'TEST-HILNETREC-017-execute-cycles-one-target-once-verifies-connectivity-and-releases-the-lock' {
    $f = New-Fixture; $n = 5
    $script:lockSeenDuringCycle = $false
    $cycle = { param($Target) $script:recCycles += $Target.id; $script:lockSeenDuringCycle = (Get-Content -LiteralPath $script:recFx.Lock -Raw) -match 'netrec'
               @{ Ok = $true; Why = ''; Disabled = $true; Enabled = $true } }
    $samples = @(@($Outage) * ($n + 1)) + @($Outage, $Healthy)        # window, under-lock check, then verification
    $r = Invoke-Rec $f $samples -Execute -Cycle $cycle
    $a = Get-AttemptRecord $f
    @{ Ok = ($r.Decision -eq 'RECOVERED') -and ((@($script:recCycles) -join ',') -eq $G9) -and $script:lockSeenDuringCycle -and -not (Test-Path -LiteralPath $f.Lock) -and
            ($a.decision -eq 'RECOVERED') -and ($a.target.id -eq $G9) -and ($a.lockOwner.label -match 'netrec INC-1') -and $a.action.Ok -and $a.verification.connected
       Why = "decision={0} why='{1}' cycles={2} lockDuring={3} attempt={4}" -f $r.Decision, $r.Why, (@($script:recCycles) -join ','), $script:lockSeenDuringCycle, ($a | ConvertTo-Json -Depth 4 -Compress) } }

tc_scenario 'TEST-HILNETREC-018-failed-verification-escalates-without-a-second-attempt' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Outage) -Execute -Verify 20
    $a = Get-AttemptRecord $f
    $again = Invoke-Rec $f @($Outage) -Execute
    @{ Ok = ($r.Decision -eq 'ESCALATED') -and ($r.Why -match 'operator') -and ($a.decision -eq 'ESCALATED') -and -not $a.verification.connected -and
            ($again.Decision -eq 'REFUSED') -and ($again.Why -match 'already attempted') -and -not (Test-Path -LiteralPath $f.Lock)
       Why = "first={0} '{1}' second={2} '{3}' attempt={4}" -f $r.Decision, $r.Why, $again.Decision, $again.Why, ($a | ConvertTo-Json -Depth 4 -Compress) } }

tc_scenario 'TEST-HILNETREC-019-failed-adapter-action-escalates-and-releases-the-lock' {
    $f = New-Fixture
    $cycle = { param($Target) $script:recCycles += $Target.id; @{ Ok = $false; Why = 'Enable-NetAdapter: simulated failure'; Disabled = $true; Enabled = $false } }
    $r = Invoke-Rec $f @($Outage) -Execute -Cycle $cycle
    $a = Get-AttemptRecord $f
    @{ Ok = ($r.Decision -eq 'ESCALATED') -and ($r.Why -match 'simulated failure') -and (@($script:recCycles).Count -eq 1) -and ($a.decision -eq 'ESCALATED') -and -not (Test-Path -LiteralPath $f.Lock)
       Why = "decision={0} why='{1}' cycles={2}" -f $r.Decision, $r.Why, @($script:recCycles).Count } }

# --- Target selection by capability and stable identity ----------------------------------------------------------
tc_scenario 'TEST-HILNETREC-020-target-is-a-baseline-internet-port-still-up-with-route-chosen-by-metric-then-identity' {
    $routes = @([ordered]@{ ifIndex = 9; ifAlias = 'Ethernet 9'; nextHop = '192.0.2.1'; metric = 10 }, [ordered]@{ ifIndex = 14; ifAlias = 'Ethernet 14'; nextHop = '192.0.2.1'; metric = 0 })
    $byMetric = Select-HilRecoveryTarget -Baseline $Healthy -Current (New-NetSample -Conn @{ 9 = 'NoTraffic'; 14 = 'NoTraffic' } -Routes $routes)
    $byId = Select-HilRecoveryTarget -Baseline $Healthy -Current $Outage
    $onlyUp = Select-HilRecoveryTarget -Baseline $Healthy -Current (New-NetSample -Conn @{ 14 = 'NoTraffic' } -Adapters @((New-Ad 9 $G9 'Disconnected' 'Up' 'Disconnected'), (New-Ad 14 $G14), (New-Ad 7 $G7 'Disconnected' 'Up' 'Disconnected')))
    $noRoute = Select-HilRecoveryTarget -Baseline $Healthy -Current (New-NetSample -Conn @{ 9 = 'NoTraffic'; 14 = 'NoTraffic' } -Routes @($routes[1]))
    @{ Ok = ($byMetric.id -eq $G14) -and ($byId.id -eq $G9) -and ($onlyUp.id -eq $G14) -and ($noRoute.id -eq $G14)
       Why = "byMetric={0} byId={1} onlyUp={2} noRoute={3}" -f $byMetric.id, $byId.id, $onlyUp.id, $noRoute.id } }

tc_scenario 'TEST-HILNETREC-022-unverifiable-lock-release-is-reported-to-the-operator' {
    $f = New-Fixture
    $cycle = { param($Target) $script:recCycles += $Target.id; Remove-Item -LiteralPath $script:recFx.Lock -Force   # lock removed behind its owner
               @{ Ok = $true; Why = ''; Disabled = $true; Enabled = $true } }
    $r = Invoke-Rec $f (@(@($Outage) * 6) + @($Healthy)) -Execute -Cycle $cycle
    @{ Ok = ($r.Decision -eq 'RECOVERED') -and ($r.Why -match 'NOT released') -and ($r.Why -match 'operator') -and -not $r.Record.lockRelease.Ok
       Why = "decision={0} why='{1}'" -f $r.Decision, $r.Why } }

# The real adapter cycle (identity-scoped, one disable + one enable) against stand-ins of the NetAdapter cmdlets: no adapter is touched.
tc_scenario 'TEST-HILNETREC-023-adapter-cycle-addresses-one-identity-and-always-restores-enablement' {
    $script:calls = @(); $script:failDisable = $false
    function Get-NetAdapter { [CmdletBinding()] param() @([pscustomobject]@{ InterfaceGuid = $G9; Name = 'Ethernet 9' }, [pscustomobject]@{ InterfaceGuid = $G14; Name = 'Ethernet 14' }) }
    function Disable-NetAdapter { [CmdletBinding(SupportsShouldProcess)] param($InputObject) $script:calls += "disable $($InputObject.InterfaceGuid)"; if ($script:failDisable) { throw 'simulated disable failure' } }
    function Enable-NetAdapter { [CmdletBinding(SupportsShouldProcess)] param($InputObject) $script:calls += "enable $($InputObject.InterfaceGuid)" }
    function Start-Sleep { param([int]$Seconds, [int]$Milliseconds) }
    try {
        $missing = & $script:HilRecCycleDefault ([pscustomobject]@{ id = '{not-present}' }); $cMissing = @($script:calls)
        $script:calls = @(); $ok = & $script:HilRecCycleDefault ([pscustomobject]@{ id = $G14 }); $cOk = @($script:calls)
        $script:calls = @(); $script:failDisable = $true; $bad = & $script:HilRecCycleDefault ([pscustomobject]@{ id = $G14 }); $cBad = @($script:calls)
    } finally { Remove-Item function:Get-NetAdapter, function:Disable-NetAdapter, function:Enable-NetAdapter, function:Start-Sleep }
    @{ Ok = (-not $missing.Ok) -and ($cMissing.Count -eq 0) -and ($missing.Why -match 'nothing changed') -and
            $ok.Ok -and (($cOk -join ',') -eq "disable $G14,enable $G14") -and
            (-not $bad.Ok) -and (($cBad -join ',') -eq "disable $G14,enable $G14") -and $bad.Enabled -and ($bad.Why -match 'simulated disable failure')
       Why = "missing=[{0}] '{1}' ok=[{2}] bad=[{3}] '{4}'" -f ($cMissing -join ','), $missing.Why, ($cOk -join ','), ($cBad -join ','), $bad.Why } }

# --- Source review: one bounded adapter action, no register/driver/blanket operations ------------------------------
$src = [System.IO.File]::ReadAllText($Tool)
$code = ($src -split "`r?`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
$forbidden = @('(?i)READ_REGISTER|WRITE_REGISTER|DeviceIoControl|\\\\\.\\IntelAvbFilter', '(?i)\bRestart-NetAdapter\b', '(?i)\b(Restart|Stop|Start|Set)-Service\b',
               '(?i)\bnetsh\b', '(?i)\bpnputil\b', '(?i)\bdevcon\b', '(?i)Restart-Computer', '(?i)Remove-Item[^\r\n]*LockPath', '(?i)Get-NetAdapter\s*\|\s*(Disable|Enable)',
               '(?i)(Disable|Enable)-NetAdapter\s+-Name', '(?i)I2\d\d|I350|82574|0x15F3|0x125B')
$hits = @($forbidden | Where-Object { $code -match $_ })
$dis = ([regex]::Matches($code, '(?i)\bDisable-NetAdapter\b')).Count; $en = ([regex]::Matches($code, '(?i)\bEnable-NetAdapter\b')).Count
tc_check 'TEST-HILNETREC-021-source-has-one-identity-scoped-adapter-cycle-and-no-register-driver-or-model-specific-code' `
    (($hits.Count -eq 0) -and ($dis -eq 1) -and ($en -eq 1)) ("forbidden: {0}; Disable-NetAdapter={1} Enable-NetAdapter={2}" -f ($hits -join ', '), $dis, $en)

Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total)
if ($failed -gt 0) { exit 1 } else { exit 0 }
