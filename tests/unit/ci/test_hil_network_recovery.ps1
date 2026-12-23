# test_hil_network_recovery.ps1
# Verifies: #562 (P1, offline Unit, AC1-4 decision and refusal logic only)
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
$Healthy.utc = '2026-12-18T18:28:00Z'
$Outage = New-NetSample -Conn @{ 9 = 'NoTraffic'; 14 = 'NoTraffic' }
$Outage.utc = '2026-12-18T18:29:53Z'

# Exercise the real lock file protocol with a private mutex, isolated from the active runner.
function Enter-AvbHilMutationMutex { return [Threading.Mutex]::new($true) }

# Each fixture owns its files. Reuse only the serialized, immutable test inputs.
$historyJson = ConvertTo-Json -InputObject @($Healthy, $Outage) -Depth 6
$manifest = @{}
foreach ($name in $script:HilNetProbes.Keys) { $manifest[$name] = 'OK' }
$manifestJson = $manifest | ConvertTo-Json
function New-Fixture {
    param([switch]$NoSnapshot, [switch]$NoBaseline, [switch]$NoManagement, [switch]$Attempted, [int]$LogDropped = 0, [int]$LogStalled = 0,
          [switch]$NoStatus, [switch]$BadStatus, [int]$StatusAge = 0, [string]$Inc = '20261218T182953316Z-1')
    $d = Join-Path $Tmp ("fx_{0}" -f (Get-Random))
    $id = Join-Path $d "incidents\$inc"; [void][IO.Directory]::CreateDirectory($id)
    $ctx = [ordered]@{ incident = $inc; incidentAnomalies = @{ 'management-lost|host' = 'outage' }; baseline = $(if ($NoBaseline) { $null } else { $Healthy }) }
    $incident = [ordered]@{ schema = 'avb-hil-netmon-incident/1'; host = $env:COMPUTERNAME; detectedUtc = '2026-12-18T18:29:54Z'
                            reason = "incident $inc"; context = $ctx; current = $Outage }
    [IO.File]::WriteAllText((Join-Path $id 'incident.json'), ($incident | ConvertTo-Json -Depth 8))
    $lc = @((@{ utc = $Outage.utc; event = 'onset'; key = 'management-lost|host'; incident = $inc } | ConvertTo-Json -Compress), '{"utc":"2026-12-18T18:29:53Z","event":"snapshot-started"}')
    if (-not $NoSnapshot) { $lc += '{"utc":"2026-12-18T18:30:05Z","event":"snapshot-completed","outcome":"Completed","errors":""}' }
    [IO.File]::WriteAllLines((Join-Path $id 'lifecycle.jsonl'), [string[]]$lc)
    [IO.File]::WriteAllText((Join-Path $id 'history.json'), $historyJson)
    [IO.File]::WriteAllText((Join-Path $id 'probes.json'), $manifestJson)
    foreach ($name in $script:HilNetProbes.Keys) {
        [IO.File]::WriteAllText([IO.Path]::Combine($id, $name), "fixture $name")
    }
    if ($Attempted) { '{"decision":"RECOVERED"}' | Set-Content -LiteralPath (Join-Path $id 'recovery-attempt.json') -Encoding UTF8 }
    $f = [pscustomobject]@{ Dir = $d; Incident = $inc; IncDir = $id; Lock = (Join-Path $d 'hil.lock'); Status = (Join-Path $d 'status.json')
                            LogQueue = 0; NoManagement = [bool]$NoManagement; LogDropped = $LogDropped; LogStalled = $LogStalled; NoStatus = [bool]$NoStatus; BadStatus = [bool]$BadStatus; StatusAge = $StatusAge }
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
    $status = [ordered]@{ observerPid = 1; utc = $Utc.ToString('o'); lastSampleUtc = $Utc.ToString('o'); lock = 'none'; connectivityMeasured = $true
                 openAnomalies = $open; openIncidents = @($F.Incident); recoveryCandidate = [ordered]@{ eligible = $true; why = 'fixture' }
                 logQueue = $F.LogQueue; logStalledSeconds = $F.LogStalled; logDropped = $F.LogDropped; logWriteFailures = 0 }
    if ($F.PSObject.Properties['Evidence']) { $status.evidence = $F.Evidence }
    if ($F.PSObject.Properties['WriteFailures']) { $status.logWriteFailures = $F.WriteFailures }
    [IO.File]::WriteAllText($F.Status, ($status | ConvertTo-Json -Depth 6))
}
function New-LockFile([string]$Path, $Owner) { ($Owner | ConvertTo-Json -Compress) | Set-Content -LiteralPath $Path -Encoding UTF8 }

# Injected environment.  Virtual clock; scripted samples (the last repeats); per-sample hook; recorded adapter cycles.
$script:vt = [datetime]::new(2026, 12, 18, 18, 40, 0, [DateTimeKind]::Utc)
function Invoke-Rec {
    param($F, [object[]]$Samples, [switch]$Simulate, [switch]$Execute, [scriptblock]$OnSample = $null, [scriptblock]$Cycle = $null, [scriptblock]$EnterLock = $null,
          [int]$Persist = 20, [int]$Interval = 5, [int]$Verify = 20, [string]$ExpectedIncident = '', [scriptblock]$PhysicalCycle = $null)
    $script:recSamples = @($Samples); $script:recIdx = 0; $script:recCycles = @(); $script:recFx = $F; $script:recOnSample = $OnSample
    $script:HilRecClock = { $script:vt }
    $script:HilRecSleep = { param([double]$s) $script:vt = $script:vt.AddSeconds($s) }
    $script:HilRecSample = {
        $i = [Math]::Min($script:recIdx, $script:recSamples.Count - 1); $script:recIdx++
        if ($script:recOnSample) { & $script:recOnSample $script:recIdx }
        Set-FixtureStatus $script:recFx $script:vt
        # Copy the sample before stamping it. Nested measurements are read-only.
        $s = @{} + $script:recSamples[$i]
        $s.utc = $script:vt.ToString('o'); return $s }
    $script:HilRecIndependentProbe = { param($Since) @{ reachable = $true; runnerReconnected = $null; jobOutcome = 'unknown'; runnerEvidence = @() } }
    $script:HilRecPhysicalCycle = if ($PhysicalCycle) { $PhysicalCycle } else { { throw 'physical action prohibited in the unit fixture' } }
    if (-not $Cycle) {
        $Cycle = { param($Target) $script:recCycles += $Target.id; @{ Ok = $true; Settled = $true; Why = ''; Disabled = $true; Enabled = $true } }
    }
    if (-not $Simulate) { $Cycle = $null }
    if ($EnterLock) { $script:HilRecEnterLock = $EnterLock } else { $script:HilRecEnterLock = $script:HilRecEnterLockDefault }
    $pin = @{}
    if ($ExpectedIncident) { $pin.ExpectedIncident = $ExpectedIncident }
    return (Invoke-HilNetRecovery -OutDir $F.Dir -LockPath $F.Lock -PersistSeconds $Persist -IntervalSeconds $Interval -VerifySeconds $Verify -Execute:$Execute -SimulateCycle $Cycle @pin)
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

# CR-02: perturb one part of an otherwise complete observer capture per case.
foreach ($case in @(
    @('028-failed-collector', 'lifecycle.jsonl', 'Completed', 'Failed'),
    @('029-timeout', 'lifecycle.jsonl', 'Completed', 'stopped after 105s, partial files kept'),
    @('030-collector-errors', 'lifecycle.jsonl', '"errors":""', '"errors":"write failed"'),
    @('031-malformed-lifecycle', 'lifecycle.jsonl', '"outcome":', '"outcome"'),
    @('032-wrong-onset', 'lifecycle.jsonl', '182953316Z-1', '182953316Z-7'),
    @('033-wrong-incident', 'incident.json', '182953316Z-1', '182953316Z-7'),
    @('034-other-host', 'incident.json', $env:COMPUTERNAME, 'different-host'),
    @('035-future-snapshot', 'incident.json', '2026-12-18T18:29:54', '2027-12-18T18:29:54'),
    @('036-missing-manifest', 'probes.json'),
    @('037-malformed-manifest', 'probes.json', '{', '{bad'),
    @('038-incomplete-manifest', 'probes.json', 'service.txt', 'wrong.txt'),
    @('039-failed-probe', 'probes.json', 'OK', 'FAILED: provider'),
    @('040-partial-probe', 'probes.json', 'OK', 'TIMEOUT after 45s (partial output kept)'),
    @('041-not-started', 'probes.json', 'OK', 'NOT_STARTED: job failed'),
    @('042-missing-output', 'routes.txt'),
    @('043-empty-output', 'service.txt', 'fixture service.txt', ' '),
    @('044-missing-history', 'history.json'),
    @('045-malformed-history', 'history.json', '[', '[bad'),
    @('046-invalid-baseline-identity', 'incident.json', $G9, 'if9'),
    @('047-future-completion', 'lifecycle.jsonl', '2026-12-18T18:30:05', '2027-12-18T18:30:05'),
    @('058-history-does-not-cover-capture', 'history.json', '18:29:53Z', '18:29:52Z'),
    @('059-future-baseline', 'incident.json', '2026-12-18T18:28:00Z', '2027-12-18T18:28:00Z'),
    @('060-truncated-sample', 'incident.json', '"ipv4"', '"omitted"'),
    @('061-malformed-history-sample', 'history.json', '"utc"', '"omitted"')
)) {
    tc_scenario "TEST-HILNETREC-$($case[0])" {
        $f = New-Fixture
        $path = Join-Path $f.IncDir $case[1]
        if ($case.Count -eq 2) { Remove-Item -LiteralPath $path }
        else {
            $raw = [IO.File]::ReadAllText($path)
            if (-not $raw.Contains($case[2])) { throw 'fixture field not found' }
            [IO.File]::WriteAllText($path, $raw.Replace($case[2], $case[3]))
        }
        $r = Invoke-Rec $f @($Outage)
        Test-Refused $r $f 'evidence|snapshot|identity' }
}
tc_scenario 'TEST-HILNETREC-048-future-observer-status' {
    $f = New-Fixture -StatusAge -1
    Test-Refused (Invoke-Rec $f @($Outage)) $f 'future' }

tc_scenario 'TEST-HILNETREC-049-unwritten-queue' {
    $f = New-Fixture; $f.LogQueue = 1
    Test-Refused (Invoke-Rec $f @($Outage)) $f 'evidence' }

tc_scenario 'TEST-HILNETREC-050-probe-unreadable-at-locked-revalidation' {
    $f = New-Fixture
    $script:heldFile = $null
    try {
        $r = Invoke-Rec $f @($Outage) -Simulate -OnSample { param($n)
            if ($n -eq 6) { $script:heldFile = [IO.File]::Open((Join-Path $script:recFx.IncDir 'routes.txt'), 'Open', 'Read', 'None') } }
        Test-Refused $r $f 'under the lock.*snapshot'
    } finally { if ($script:heldFile) { $script:heldFile.Dispose() } } }

tc_scenario 'TEST-HILNETREC-062-observer-sampling-gap-during-confirmation' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -OnSample { param($n)
        if ($n -eq 3) {
            @{ event = 'gap'; utc = $script:vt.ToString('o'); seconds = 30 } | ConvertTo-Json -Compress |
                Add-Content -LiteralPath (Join-Path $script:recFx.IncDir 'lifecycle.jsonl') -Encoding UTF8
        } }
    Test-Refused $r $f 'gap' }

tc_scenario 'TEST-HILNETREC-063-interrupted-query-under-default-preferences' {
    $f = New-Fixture
    Set-StrictMode -Off
    $ErrorActionPreference = 'Continue'
    $r = Invoke-Rec $f @($Outage) -OnSample { param($n) if ($n -eq 2) { Write-Error 'query failed' } } 2>$null
    Test-Refused $r $f 'query failed' }

# CR-01: every confirming sample must belong to one uninterrupted window.
tc_scenario 'TEST-HILNETREC-024-replacement-incident-cannot-inherit-persistence' {
    $f = New-Fixture
    $first = $f.Incident
    $second = New-Fixture -Inc '20261218T182953316Z-2'
    Copy-Item -LiteralPath $second.IncDir -Destination (Join-Path $f.Dir 'incidents') -Recurse
    $r = Invoke-Rec $f @($Outage) -OnSample { param($n) if ($n -eq 3) { $script:recFx.Incident = $second.Incident } }
    $t = Test-Refused $r $f 'incident changed'
    @{ Ok = $t.Ok -and $r.Incident -eq $first -and $script:recIdx -eq 3; Why = "$($t.Why) pinned=$($r.Incident)" } }

tc_scenario 'TEST-HILNETREC-025-slow-first-sample-does-not-count-toward-persistence' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -OnSample { param($n) if ($n -eq 1) { $script:vt = $script:vt.AddSeconds(25) } }
    $w = $r.Record.window
    @{ Ok = $r.Decision -eq 'WOULD_RECOVER' -and $w.samples -eq 5 -and (([datetime]$w.lastUtc - [datetime]$w.firstUtc).TotalSeconds -eq 20)
       Why = "decision=$($r.Decision) samples=$($w.samples) first=$($w.firstUtc) last=$($w.lastUtc)" } }

tc_scenario 'TEST-HILNETREC-026-clock-regression-refuses' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -OnSample { param($n) if ($n -eq 2) { $script:vt = $script:vt.AddSeconds(-6) } }
    Test-Refused $r $f 'clock' }

tc_scenario 'TEST-HILNETREC-027-interrupted-sample-refuses' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -OnSample { param($n) if ($n -eq 2) { throw 'sample interrupted' } }
    Test-Refused $r $f 'sample interrupted' }

# --- Refusal conditions: observer evidence --------------------------------------------------------------------
tc_scenario 'TEST-HILNETREC-001-missing-or-unreadable-observer-status-refuses' {
    $a = New-Fixture -NoStatus; $ra = Invoke-Rec $a @($Outage) -Simulate; $ta = Test-Refused $ra $a 'observer status'
    $b = New-Fixture -BadStatus; $rb = Invoke-Rec $b @($Outage) -Simulate; $tb = Test-Refused $rb $b 'observer status'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "missing: $($ta.Why) | unreadable: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-002-stale-observer-status-refuses' {
    $f = New-Fixture -StatusAge 300     # the observer's latest sample is 5 minutes old: it is not observing now
    $r = Invoke-Rec $f @($Outage) -Simulate
    Test-Refused $r $f 'observer status .*old' }

tc_scenario 'TEST-HILNETREC-003-unpersisted-or-dropped-observer-evidence-refuses' {
    $a = New-Fixture -LogDropped 3; $ra = Invoke-Rec $a @($Outage) -Simulate; $ta = Test-Refused $ra $a 'evidence'
    $b = New-Fixture -LogStalled 12; $rb = Invoke-Rec $b @($Outage) -Simulate; $tb = Test-Refused $rb $b 'evidence'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "dropped: $($ta.Why) | stalled: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-004-no-open-management-outage-in-observer-refuses' {
    $f = New-Fixture -NoManagement; $r = Invoke-Rec $f @($Outage) -Simulate; Test-Refused $r $f 'no open management' }

tc_scenario 'TEST-HILNETREC-005-incident-without-completed-snapshot-or-baseline-refuses' {
    $a = New-Fixture -NoSnapshot; $ra = Invoke-Rec $a @($Outage) -Simulate; $ta = Test-Refused $ra $a 'snapshot'
    $b = New-Fixture -NoBaseline; $rb = Invoke-Rec $b @($Outage) -Simulate; $tb = Test-Refused $rb $b 'baseline'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "no snapshot: $($ta.Why) | no baseline: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-006-an-incident-is-never-recovered-twice' {
    $f = New-Fixture -Attempted; $r = Invoke-Rec $f @($Outage) -Simulate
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
        $r = Invoke-Rec $f @($Outage) -Simulate
        $t = Test-Refused $r $f "lock .*$($case.n)"
        $script:lockPreexisting = $false
        $res += @{ n = $case.n; ok = $t.Ok -and (Test-Path -LiteralPath $f.Lock) -and ((Get-FileHash -LiteralPath $f.Lock).Hash -eq $h); why = $t.Why }
    }
    @{ Ok = (@($res | Where-Object { -not $_.ok }).Count -eq 0); Why = (@($res | ForEach-Object { "$($_.n): ok=$($_.ok) $($_.why)" }) -join ' | ') } }

# --- Refusal conditions: own measurement and persistence --------------------------------------------------------
tc_scenario 'TEST-HILNETREC-008-own-measurement-must-confirm-the-outage-not-the-observer-candidate' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Healthy) -Simulate     # the observer still reports eligible; the tool measures Internet
    Test-Refused $r $f 'not confirmed' }

tc_scenario 'TEST-HILNETREC-009-unmeasured-or-inconclusive-connectivity-refuses' {
    $a = New-Fixture; $ra = Invoke-Rec $a @((New-NetSample -ConnUnmeasured)) -Simulate; $ta = Test-Refused $ra $a 'not confirmed'
    $b = New-Fixture; $rb = Invoke-Rec $b @((New-NetSample -Conn @{ 9 = 'NoTraffic' })) -Simulate    # G14 Up without a profile: inconclusive
    $tb = Test-Refused $rb $b 'not confirmed'
    @{ Ok = $ta.Ok -and $tb.Ok; Why = "unmeasured: $($ta.Why) | inconclusive: $($tb.Why)" } }

tc_scenario 'TEST-HILNETREC-010-outage-must-persist-through-the-whole-window' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Outage, $Outage, $Healthy, $Outage) -Simulate
    $t = Test-Refused $r $f 'not confirmed'
    @{ Ok = $t.Ok -and ($script:recIdx -eq 3); Why = "$($t.Why) samplesTaken=$($script:recIdx)" } }

tc_scenario 'TEST-HILNETREC-011-lock-acquired-by-a-job-during-the-window-refuses' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -Simulate -OnSample { param($n) if ($n -eq 3) { New-LockFile $script:recFx.Lock ([ordered]@{ kind = 'local'; label = 'job'; host = $env:COMPUTERNAME; pid = $PID; acquiredUtc = 'j1' }) } }
    $script:lockPreexisting = $true; $t = Test-Refused $r $f 'lock .*active'; $script:lockPreexisting = $false
    @{ Ok = $t.Ok -and (Test-Path -LiteralPath $f.Lock) -and ((Get-Content -LiteralPath $f.Lock -Raw) -match '"label":"job"'); Why = $t.Why } }

tc_scenario 'TEST-HILNETREC-012-sampling-gap-in-the-window-refuses' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -Simulate -OnSample { param($n) if ($n -eq 2) { $script:vt = $script:vt.AddSeconds(40) } }
    Test-Refused $r $f 'gap' }

tc_scenario 'TEST-HILNETREC-013-no-capability-eligible-target-refuses' {
    # Both management ports disconnected (media) or administratively disabled: cycling cannot help, no target.
    $ads = @((New-Ad 9 $G9 'Disconnected' 'Up' 'Disconnected'), (New-Ad 14 $G14 'Disabled' 'Down' 'Unknown'), (New-Ad 7 $G7 'Disconnected' 'Up' 'Disconnected'))
    $f = New-Fixture; $r = Invoke-Rec $f @((New-NetSample -Conn @{} -Adapters $ads)) -Simulate
    Test-Refused $r $f 'no eligible target' }

# --- Exclusive ownership and revalidation under the lock ----------------------------------------------------------
tc_scenario 'TEST-HILNETREC-014-lock-not-acquirable-refuses-without-action' {
    $f = New-Fixture
    $enter = { param([string]$Label, [string]$Path)
               New-LockFile $Path ([ordered]@{ kind = 'local'; label = 'raced'; host = $env:COMPUTERNAME; pid = $PID; acquiredUtc = 'r1' })   # a job wins the race
               & $script:HilRecEnterLockDefault $Label $Path }
    $r = Invoke-Rec $f @($Outage) -Simulate -EnterLock $enter
    $script:lockPreexisting = $true; $t = Test-Refused $r $f 'lock'; $script:lockPreexisting = $false
    @{ Ok = $t.Ok -and ((Get-Content -LiteralPath $f.Lock -Raw) -match '"label":"raced"'); Why = $t.Why } }

tc_scenario 'TEST-HILNETREC-015-revalidation-under-the-lock-refuses-and-releases-the-lock' {
    $f = New-Fixture; $n = 5   # 20 s window at 5 s = 5 samples; the 6th is taken under the lock
    $r = Invoke-Rec $f @($Outage, $Outage, $Outage, $Outage, $Outage, $Healthy) -Simulate
    $t = Test-Refused $r $f 'under the lock.*not confirmed'
    @{ Ok = $t.Ok -and ($script:recIdx -eq ($n + 1)) -and -not (Test-Path -LiteralPath $f.Lock); Why = "$($t.Why) samples=$($script:recIdx) lockLeft=$(Test-Path -LiteralPath $f.Lock)" } }

# --- Dry run (default) and execution ------------------------------------------------------------------------------
tc_scenario 'TEST-HILNETREC-016-dry-run-decides-without-lock-marker-or-adapter-change' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Outage)
    $recs = @(Get-DecisionRecords $f)
    @{ Ok = ($r.Decision -eq 'WOULD_RECOVER') -and ($r.Target.id -eq $G9) -and (@($script:recCycles).Count -eq 0) -and -not (Test-Path -LiteralPath $f.Lock) -and
            ($null -eq (Get-AttemptRecord $f)) -and ($recs.Count -eq 1) -and ($recs[0].decision -eq 'WOULD_RECOVER') -and ($recs[0].target.id -eq $G9) -and ($recs[0].incident -eq $f.Incident)
       Why = "decision={0} why='{1}' target={2} cycles={3} records={4}" -f $r.Decision, $r.Why, $(if ($r.Target) { $r.Target.id }), @($script:recCycles).Count, $recs.Count } }

# CR-03: match CLI preferences. A successful return alone is no proof of persistence.
foreach ($fault in '051-nonterminating-error', '052-silent-partial-write') {
    tc_scenario "TEST-HILNETREC-$fault" {
        $f = New-Fixture
        $writer = (Get-Command Save-HilRecJson).ScriptBlock
        $script:injected = $false
        function Save-HilRecJson($Path, $Record) {
            if ($Record.decision -ne 'ATTEMPTING') { & $writer $Path $Record; return }
            $script:injected = $true
            if ($fault -like '051*') { Write-Error 'injected nonterminating storage failure' }
            else { [IO.File]::WriteAllText($Path, '{"decision":"ATTEMPTING"}') }
        }
        Set-StrictMode -Off
        $ErrorActionPreference = 'Continue'
        $r = Invoke-Rec $f @($Outage) -Simulate 2>$null
        $cycles = $script:recCycles.Count
        $marker = Join-Path $f.IncDir 'recovery-attempt.json'
        $again = Invoke-Rec $f @($Outage) -Simulate 2>$null
        @{ Ok = $script:injected -and $cycles -eq 0 -and $r.Decision -eq 'ESCALATED' -and $r.Why -match 'record' -and
                (Test-Path -LiteralPath $marker) -and $again.Why -match 'already attempted' -and $script:recCycles.Count -eq 0 -and
                $r.Record.lockRelease.Ok -and -not (Test-Path -LiteralPath $f.Lock)
           Why = "injected=$script:injected cycles=$cycles first=$($r.Decision) '$($r.Why)' second=$($again.Decision)" }
    }
}

tc_scenario 'TEST-HILNETREC-053-unwritable-decision-cannot-report-eligibility' {
    $f = New-Fixture
    Set-Content -LiteralPath (Join-Path $f.Dir 'recovery') -Value 'directory obstructed'
    $ErrorActionPreference = 'Continue'
    $r = Invoke-Rec $f @($Outage) 2>$null
    @{ Ok = $r.Decision -eq 'ESCALATED' -and $r.Why -match 'record' -and $script:recCycles.Count -eq 0
       Why = "decision=$($r.Decision) '$($r.Why)'" } }

tc_scenario 'TEST-HILNETREC-017-one-target-verified-record-and-independent-outcomes' {
    $f = New-Fixture; $n = 5
    $script:lockSeenDuringCycle = $false
    $cycle = { param($Target) $script:recCycles += $Target.id; $script:preAction = Get-AttemptRecord $script:recFx
               $script:lockSeenDuringCycle = (Get-Content -LiteralPath $script:recFx.Lock -Raw) -match 'netrec'
               @{ Ok = $true; Settled = $true; Why = ''; Disabled = $true; Enabled = $true } }
    $samples = @(@($Outage) * ($n + 1)) + @($Outage, $Healthy)        # window, under-lock check, then verification
    $r = Invoke-Rec $f $samples -Simulate -Cycle $cycle
    $a = Get-AttemptRecord $f
    @{ Ok = ($r.Decision -eq 'ESCALATED') -and ((@($script:recCycles) -join ',') -eq $G9) -and $script:lockSeenDuringCycle -and -not (Test-Path -LiteralPath $f.Lock) -and
            ($a.decision -eq 'ESCALATED') -and ($a.target.id -eq $G9) -and ($a.lockOwner.label -eq "netrec $($f.Incident)") -and $a.action.Ok -and $a.verification.windowsInternet -and
            $script:preAction.decision -eq 'ATTEMPTING' -and $script:preAction.target.id -eq $G9 -and $script:preAction.lockOwner.label -eq $a.lockOwner.label -and
            $a.verification.adapterRestored -and $a.lockRelease.Ok -and $null -eq $a.verification.managementReachable -and
            $null -eq $a.verification.runnerReconnected -and $a.verification.jobOutcome -eq 'unknown'
       Why = "decision={0} why='{1}' cycles={2} lockDuring={3} attempt={4}" -f $r.Decision, $r.Why, (@($script:recCycles) -join ','), $script:lockSeenDuringCycle, ($a | ConvertTo-Json -Depth 4 -Compress) } }

tc_scenario 'TEST-HILNETREC-018-failed-verification-escalates-without-a-second-attempt' {
    $f = New-Fixture; $r = Invoke-Rec $f @($Outage) -Simulate -Verify 20
    $a = Get-AttemptRecord $f
    $again = Invoke-Rec $f @($Outage) -Simulate
    @{ Ok = ($r.Decision -eq 'ESCALATED') -and ($r.Why -match 'operator') -and ($a.decision -eq 'ESCALATED') -and -not $a.verification.windowsInternet -and
            $a.phase -eq 'ATTEMPTED' -and $a.attempted -and $again.Record.phase -eq 'SAFETY_REFUSAL' -and
            ($again.Decision -eq 'REFUSED') -and ($again.Why -match 'already attempted') -and -not (Test-Path -LiteralPath $f.Lock)
       Why = "first={0} '{1}' second={2} '{3}' attempt={4}" -f $r.Decision, $r.Why, $again.Decision, $again.Why, ($a | ConvertTo-Json -Depth 4 -Compress) } }

tc_scenario 'TEST-HILNETREC-019-failed-adapter-action-escalates-and-releases-the-lock' {
    $f = New-Fixture
    $cycle = { param($Target) $script:recCycles += $Target.id; @{ Ok = $false; Settled = $true; Why = 'Enable-NetAdapter: simulated failure'; Disabled = $true; Enabled = $false } }
    $r = Invoke-Rec $f @($Outage) -Simulate -Cycle $cycle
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
               @{ Ok = $true; Settled = $true; Why = ''; Disabled = $true; Enabled = $true } }
    $r = Invoke-Rec $f (@(@($Outage) * 6) + @($Healthy)) -Simulate -Cycle $cycle
    @{ Ok = ($r.Decision -eq 'ESCALATED') -and ($r.Why -match 'NOT released') -and ($r.Why -match 'operator') -and -not $r.Record.lockRelease.Ok -and $r.Record.verification.windowsInternet
       Why = "decision={0} why='{1}'" -f $r.Decision, $r.Why } }

# CR-04: no executable adapter path until Windows operation settlement can be proved.
tc_scenario 'TEST-HILNETREC-023-execute-and-simulation-cannot-be-combined' {
    $f = New-Fixture
    $script:lockRequested = $false
    $enter = { param($Label, $Path) $script:lockRequested = $true; & $script:HilRecEnterLockDefault $Label $Path }
    $r = Invoke-Rec $f @($Outage) -Execute -Simulate -EnterLock $enter
    $t = Test-Refused $r $f 'disabled|simulation|combine'
    @{ Ok = $t.Ok -and -not $script:lockRequested -and $script:recIdx -eq 0; Why = "$($t.Why) lockRequested=$script:lockRequested" } }

tc_scenario 'TEST-HILNETREC-054-unsettled-timeout-keeps-exclusion' {
    $f = New-Fixture
    $cycle = { param($Target) $script:recCycles += $Target.id
               @{ Ok = $false; Settled = $false; Why = 'TIMEOUT'; Disabled = $true; Enabled = $false } }
    $r = Invoke-Rec $f @($Outage) -Simulate -Cycle $cycle
    @{ Ok = $r.Decision -eq 'ESCALATED' -and $r.Why -match 'TIMEOUT' -and $script:recCycles.Count -eq 1 -and
            $r.Record.phase -eq 'UNSETTLED' -and $r.Record.attempted -and
            (Test-Path -LiteralPath $f.Lock) -and -not $r.Record.lockRelease.Ok -and (Get-AttemptRecord $f).decision -eq 'ESCALATED'
       Why = "decision=$($r.Decision) '$($r.Why)' lockLeft=$(Test-Path -LiteralPath $f.Lock)" } }

tc_scenario 'TEST-HILNETREC-055-late-verification-cannot-meet-deadline' {
    $f = New-Fixture
    $r = Invoke-Rec $f (@(@($Outage) * 6) + @($Healthy)) -Simulate -OnSample {
        param($n) if ($n -eq 7) { $script:vt = $script:vt.AddSeconds(21) } }
    @{ Ok = $r.Decision -eq 'ESCALATED' -and $r.Why -match 'deadline' -and $r.Record.lockRelease.Ok -and
            $r.Record.verification.windowsInternet -and $r.Record.verification.timedOut
       Why = "decision=$($r.Decision) '$($r.Why)'" } }

tc_scenario 'TEST-HILNETREC-056-other-interface-internet-does-not-prove-target-restoration' {
    $f = New-Fixture
    $partial = New-NetSample -Conn @{14='Internet'} -Adapters @((New-Ad 9 $G9 'Disabled' 'Down'), (New-Ad 14 $G14))
    $r = Invoke-Rec $f (@(@($Outage) * 6) + @($partial)) -Simulate
    @{ Ok = $r.Decision -eq 'ESCALATED' -and $r.Record.verification.windowsInternet -and
            $r.Record.verification.adapterRestored -eq $false -and $r.Record.lockRelease.Ok
       Why = "decision=$($r.Decision) '$($r.Why)'" } }

tc_scenario 'TEST-HILNETREC-057-delayed-locked-sample-invalidates-window' {
    $f = New-Fixture
    $r = Invoke-Rec $f @($Outage) -Simulate -OnSample { param($n) if ($n -eq 6) { $script:vt = $script:vt.AddSeconds(20) } }
    Test-Refused $r $f 'under the lock.*gap' }

# #562: a dispatched evaluator must not silently evaluate a different incident after a scheduling race.
tc_scenario 'TEST-HILNETREC-064-autodispatch-refuses-a-different-incident-before-starting-the-persistence-window' {
    if (-not (Get-Command Invoke-HilNetRecovery).Parameters.ContainsKey('ExpectedIncident')) {
        return @{ Ok = $false; Why = 'expected incident pin is missing' }
    }
    $f = New-Fixture
    $q = Invoke-Rec $f @($Outage) -ExpectedIncident '20261218T182953316Z-99'
    $t = Test-Refused $q $f 'incident'
    @{ Ok = $t.Ok -and ($script:recIdx -eq 1); Why = $t.Why } }

# #562 operational increment: call the production -Execute decision/lock/action path with a fake adapter boundary.
# No live adapter access is permitted in Unit, including on failure.
tc_scenario 'TEST-HILNETREC-065-authorized-execution-invokes-one-target-under-exclusive-ownership' {
    $f = New-Fixture
    $script:physicalOwner = $null; $script:physicalIntent = $null
    $action = { param($Target, $Owner, $LockPath, $Marker)
        $script:recCycles += $Target.id
        $script:physicalOwner = Read-AvbHilLock -Path $LockPath
        $script:physicalIntent = Get-Content -LiteralPath $Marker -Raw | ConvertFrom-Json
        @{ Ok = $true; Settled = $true; Why = ''; Disabled = $true; Enabled = $true } }
    $r = Invoke-Rec $f (@(@($Outage) * 6) + @($Healthy)) -Execute -PhysicalCycle $action -ExpectedIncident $f.Incident
    $a = Get-AttemptRecord $f
    @{ Ok = ($script:recCycles.Count -eq 1) -and ($script:recCycles[0] -eq $G9) -and
            ($null -ne $script:physicalOwner) -and ($script:physicalOwner.kind -eq 'recovery') -and
            ($script:physicalIntent.decision -eq 'ATTEMPTING') -and ($script:physicalIntent.target.id -eq $G9) -and
            ($r.Record.mode -eq 'execute') -and ($a.action.Ok) -and $r.Record.verification.adapterRestored -and $r.Record.verification.managementReachable -and
            $r.Record.lockRelease.Ok -and -not (Test-Path -LiteralPath $f.Lock)
       Why = "decision=$($r.Decision) '$($r.Why)' actions=$($script:recCycles.Count) owner=$($script:physicalOwner | ConvertTo-Json -Compress)" } }

tc_scenario 'TEST-HILNETREC-066-execution-refuses-active-lock-with-no-action' {
    $f = New-Fixture
    New-LockFile $f.Lock ([ordered]@{ kind = 'local'; host = $env:COMPUTERNAME; pid = $PID; label = 'another task'; acquiredUtc = 't' })
    $hit = { throw 'unexpected physical action' }
    $r = Invoke-Rec $f @($Outage) -Execute -PhysicalCycle $hit
    @{ Ok = ($r.Decision -eq 'REFUSED') -and ($r.Why -match 'HIL lock') -and
            ($null -eq (Get-AttemptRecord $f)) -and (Test-Path -LiteralPath $f.Lock)
       Why = "decision=$($r.Decision) '$($r.Why)'" } }

tc_scenario 'TEST-HILNETREC-067-execution-timeout-retains-nonreclaimable-lock-even-after-owner-exit' {
    $f = New-Fixture
    $action = { param($Target, $Owner, $LockPath, $Marker)
        $script:recCycles += $Target.id
        @{ Ok = $false; Settled = $false; Why = 'TIMEOUT'; Disabled = $null; Enabled = $null } }
    $r = Invoke-Rec $f @($Outage) -Execute -PhysicalCycle $action
    $owner = Read-AvbHilLock -Path $f.Lock
    $stale = if ($owner) { Test-AvbHilLockStale -Owner $owner -Me @{ host = $env:COMPUTERNAME } -IsProcessAlive { $false } } else { @{ Stale = $true } }
    @{ Ok = ($r.Decision -eq 'ESCALATED') -and ($r.Why -match 'TIMEOUT') -and
            ($script:recCycles.Count -eq 1) -and -not $r.Record.lockRelease.Ok -and -not $stale.Stale -and
            ((Get-AttemptRecord $f).decision -eq 'ESCALATED')
       Why = "decision=$($r.Decision) '$($r.Why)' owner=$($owner | ConvertTo-Json -Compress) reclaimable=$($stale.Stale)" } }

tc_scenario 'TEST-HILNETREC-068-recovery-lock-cannot-be-reclaimed-merely-because-owner-exited' {
    $owner = [pscustomobject]@{ kind = 'recovery'; host = $env:COMPUTERNAME; pid = 123; label = 'netrec incident'; acquiredUtc = 't' }
    $s = Test-AvbHilLockStale -Owner $owner -Me @{ host = $env:COMPUTERNAME } -IsProcessAlive { $false }
    @{ Ok = -not $s.Stale; Why = "stale=$($s.Stale) reason=$($s.Why)" } }

# Native boundary uses the same selected GUID for both mutations; no host adapter is accessed in these tests.
foreach ($case in 'success','ambiguous','enable-fails','hidden-after-disable','ownership-expired') {
    tc_scenario "TEST-HILNETREC-native-$case" {
        $worker = Join-Path $RepoRoot 'tools\ci\Invoke-HilNetRecoveryCycle.ps1'
        if (-not (Test-Path -LiteralPath $worker)) { return @{ Ok = $false; Why = 'native cycle worker missing' } }
        . $worker
        $script:nativeCalls = @(); $script:nativeAdmin = 'Up'
        function Get-NetAdapter {
            param($ErrorAction)
            if ($case -eq 'hidden-after-disable' -and $script:nativeAdmin -eq 'Down') { return }
            $ad = [pscustomobject]@{ InterfaceGuid = $G9; AdminStatus = $script:nativeAdmin; Status = 'Up'; MediaConnectionState = 'Connected' }
            $ad
            if ($case -eq 'ambiguous') { $ad }
            [pscustomobject]@{ InterfaceGuid = $G14; AdminStatus = 'Up'; Status = 'Up'; MediaConnectionState = 'Connected' }
        }
        function Disable-NetAdapter {
            param($InputObject, [switch]$Confirm, $ErrorAction)
            $script:nativeCalls += "disable:$($InputObject.InterfaceGuid)"; $script:nativeAdmin = 'Down'
        }
        function Enable-NetAdapter {
            param($InputObject, [switch]$Confirm, $ErrorAction)
            $script:nativeCalls += "enable:$($InputObject.InterfaceGuid)"
            if ($case -eq 'enable-fails') { throw 'simulated enable failure' }
            $script:nativeAdmin = 'Up'
        }
        $guard = { if ($case -eq 'ownership-expired') { throw 'authorization expired during enumeration' } }
        $r = Invoke-HilRecNativeCycle -TargetId $G9 -BeforeDisable $guard
        $calls = $script:nativeCalls -join ','
        $ok = switch ($case) {
            'success' { $r.Ok -and $r.Settled -and $r.Disabled -and $r.Enabled -and $calls -eq "disable:$G9,enable:$G9" }
            'hidden-after-disable' { $r.Ok -and $r.Settled -and $r.Disabled -and $r.Enabled -and $calls -eq "disable:$G9,enable:$G9" }
            'ownership-expired' { -not $r.Ok -and $r.Settled -and $script:nativeCalls.Count -eq 0 }
            'ambiguous' { -not $r.Ok -and $r.Settled -and $script:nativeCalls.Count -eq 0 }
            'enable-fails' { -not $r.Ok -and -not $r.Settled -and $calls -eq "disable:$G9,enable:$G9" }
        }
        @{ Ok = $ok; Why = "result=$($r | ConvertTo-Json -Compress) calls=$calls" }
    }
}

# Verifies: #562. These are isolated fixtures for the real runner format and the legacy lock reader.
tc_scenario 'TEST-HILNETREC-069-legacy-lock-does-not-reclaim-exited-controller' {
    $f = New-Fixture
    $e = & $script:HilRecEnterLockDefault 'netrec incident' $f.Lock
    $o = Read-AvbHilLock $f.Lock
    # 4089f5b (queued master jobs) reclaims any non-ci owner with a truthy pid once that process exits.
    $legacyReclaimsAfterExit = $o.kind -ne 'ci' -and [bool]$o.pid
    $changed = Read-AvbHilLock $f.Lock
    $changed | Add-Member NoteProperty controllerPid ($PID + 1) -Force
    $wrong = Test-AvbHilLockHeld $changed $f.Lock
    $release = Exit-AvbHilLock $e.Owner $f.Lock
    @{ Ok = $e.Ok -and -not $legacyReclaimsAfterExit -and $o.controllerPid -eq $PID -and -not $wrong.Ok -and $release.Ok
       Why = "legacy reclaim=$legacyReclaimsAfterExit wrong owner accepted=$($wrong.Ok)" } }

tc_scenario 'TEST-HILNETREC-070-delayed-renewal-and-timing' {
    $f = New-Fixture
    $script:probes = 0
    $probe = { param($Since)
        $script:probes++
        @{ reachable = $true; runnerReconnected = ($script:probes -ge 2); jobOutcome = 'unknown'; runnerEvidence = @()
           runnerUtc = $script:vt.ToString('o') } }
    $action = { $script:recCycles += 1; $script:vt = $script:vt.AddSeconds(3)
        $script:HilRecIndependentProbe = $probe
        @{ Ok = $true; Settled = $true; Disabled = $true; Enabled = $true } }
    $r = Invoke-Rec $f (@(@($Outage) * 6) + @($Healthy)) -Execute -PhysicalCycle $action
    $v = $r.Record.verification
    @{ Ok = $r.Decision -eq 'RECOVERED' -and $script:recCycles.Count -eq 1 -and $script:probes -eq 2 -and
            $r.Record.phase -eq 'VERIFIED_RECOVERY' -and $r.Record.attempted -and
            $v.detectionToReconnectionSeconds -eq ($r.Record.detectionToInterventionSeconds + 8) -and $v.jobOutcome -eq 'unknown'
       Why = "decision=$($r.Decision) '$($r.Why)' probes=$script:probes" } }

tc_scenario 'TEST-HILNETREC-071-late-independent-result-is-not-success' {
    $f = New-Fixture
    $action = { $script:HilRecIndependentProbe = { $script:vt = $script:vt.AddSeconds(21)
            @{ reachable = $true; runnerReconnected = $true; runnerUtc = $script:vt.ToString('o'); jobOutcome = 'unknown' } }
        @{ Ok = $true; Settled = $true; Disabled = $true; Enabled = $true } }
    $r = Invoke-Rec $f (@(@($Outage) * 6) + @($Healthy)) -Execute -PhysicalCycle $action
    @{ Ok = $r.Decision -eq 'ESCALATED' -and $r.Record.verification.timedOut -and $r.Record.lockRelease.Ok
       Why = "decision=$($r.Decision) '$($r.Why)'" } }

tc_scenario 'TEST-HILNETREC-072-real-log-renewal-and-original-job-disposition' {
    $RunnerRoot = (New-Fixture).Dir
    $diag = [IO.Directory]::CreateDirectory((Join-Path $RunnerRoot '_diag'))
    $log = Join-Path $diag.FullName 'Runner_fixture.log'
    $since = ConvertFrom-HilRecUtc '2026-12-19T10:54:01Z'
    $lines = @("[2026-12-19 10:53:28Z INFO JobDispatcher] Successfully renew job $($G9.Trim('{}')), job is valid till 19/12/2026 11:03:28",
               '[2026-12-19 10:55:01Z INFO Terminal] Retry after session created failure')
    [IO.File]::WriteAllLines($log, [string[]]$lines)
    $before = Get-HilRecRunnerEvidence $since (ConvertFrom-HilRecUtc '2026-12-19T10:54:00Z')
    $lines += "[2026-12-19 10:55:28Z INFO JobDispatcher] Successfully renew job $($G9.Trim('{}')), job is valid till 19/12/2026 11:05:28"
    $lines += "[2026-12-19 10:55:29Z INFO JobDispatcher] finish job request for job $($G14.Trim('{}')) with result: Succeeded"
    [IO.File]::WriteAllLines($log, [string[]]$lines)
    $after = Get-HilRecRunnerEvidence $since (ConvertFrom-HilRecUtc '2026-12-19T10:54:00Z')
    $lines += "[2026-12-19 10:55:30Z INFO JobDispatcher] finish job request for job $($G9.Trim('{}')) with result: Abandoned"
    [IO.File]::WriteAllLines($log, [string[]]$lines)
    $end = Get-HilRecRunnerEvidence $since (ConvertFrom-HilRecUtc '2026-12-19T10:54:00Z')
    @{ Ok = -not $before.runnerReconnected -and $after.runnerReconnected -and $after.jobOutcome -eq 'continued' -and
            $end.jobOutcome -eq 'Abandoned' -and (ConvertFrom-HilRecUtc $end.runnerUtc) -eq $since.AddSeconds(87)
       Why = "after=$($after | ConvertTo-Json -Compress) end=$($end | ConvertTo-Json -Compress)" } }

tc_scenario 'TEST-HILNETREC-073-incident-must-still-match-at-worker-boundary' {
    $f = New-Fixture
    $action = { param($Target, $Owner, $LockPath, $Marker)
        $other = New-Fixture -Inc '20261218T182953316Z-99'
        [IO.File]::Copy($other.Status, $f.Status, $true)
        $script:HilRecSample = { $Outage }
        $script:workerCheck = Test-HilRecWorkerConditions $f.Dir $LockPath (Get-AttemptRecord $f)
        @{ Ok = $false; Settled = $true; Why = 'refused' } }
    $script:workerCheck = $null
    $r = Invoke-Rec $f @($Outage) -Execute -PhysicalCycle $action
    @{ Ok = $script:workerCheck -and -not $script:workerCheck.Ok -and $script:workerCheck.Why -match 'incident' -and $r.Record.lockRelease.Ok
       Why = "$($r.Why) worker=$($script:workerCheck | ConvertTo-Json -Compress)" } }

tc_scenario 'TEST-HILNETREC-074-bounded-read-only-sample' {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $errorText = ''
    try { Invoke-HilRecBoundedSample -Query { Start-Sleep -Seconds 20 } -TimeoutMilliseconds 200 }
    catch { $errorText = $_.Exception.Message }
    $elapsed = $clock.Elapsed.TotalSeconds
    $sample = Invoke-HilRecBoundedSample -Query { @{ adapters = @('fixture') } } -TimeoutMilliseconds 5000
    @{ Ok = $errorText -match 'deadline' -and $elapsed -lt 5 -and $sample.adapters[0] -eq 'fixture'
       Why = "elapsed=$elapsed error=$errorText" } }

tc_scenario 'TEST-HILNETREC-075-early-automatic-refusal-retains-dispatch-identity-and-reason' {
    $f = New-Fixture -NoStatus
    $r = Invoke-Rec $f @($Outage) -Execute -ExpectedIncident $f.Incident
    $result = Get-Content -LiteralPath (Join-Path $f.IncDir 'recovery-evaluation.json') -Raw | ConvertFrom-Json
    @{ Ok = $r.Decision -eq 'REFUSED' -and $result.decision -eq $r.Decision -and $result.why -eq $r.Why -and
            $result.why -match 'observer status unavailable' -and $result.incident -eq $f.Incident -and
            $result.pid -eq $PID -and -not (Test-Path -LiteralPath $f.Lock) -and $script:recCycles.Count -eq 0
       Why = "refusal=$($r.Decision) '$($r.Why)'" } }

# #589 TC-NETREC-02/03/04: Windows sharing contract (incident 20261220T112555013Z-12).
tc_scenario 'TEST-HILNETREC-076-status-reader-allows-concurrent-atomic-replacement' {
    $f = New-Fixture
    $old = [IO.File]::ReadAllText($f.Status)
    $reader = Open-HilRecStatus $f.Status
    try {
        # Keep the original handle open until the real asynchronous publisher exits.
        Start-HilNetSinks
        $script:HilSink.Status = @{ Path = $f.Status; ReadyIncident = $f.Incident
            Text = '{"samples":2,"logQueue":0,"logDropped":0,"logWriteFailures":0,"consoleDropped":0,"logLastError":"","logStalledSeconds":0}' }
        $blocked = Stop-HilNetSinks
        $before = $reader.ReadToEnd()
    } finally { $reader.Dispose() }
    $next = Open-HilRecStatus $f.Status
    try { $after = $next.ReadToEnd() } finally { $next.Dispose() }
    @{ Ok = $blocked -eq 0 -and ($before -ceq $old) -and (ConvertFrom-Json $after).samples -eq 2
       Why = 'blocked publisher, torn or stale status' } }

tc_scenario 'TEST-HILNETREC-077-transient-sharing-reopens-and-revalidates' {
    $f = New-Fixture
    $f.NoStatus = $true  # leave publication to this fixture
    $script:busy = [IO.File]::Open($f.Status, 'Open', 'ReadWrite', 'None')
    try {
        $r = Invoke-Rec $f @($Outage) -OnSample { param($n)
            if ($n -eq 1) {
                $script:HilRecSleep = { param($s)
                    if ($s -lt 1) { $script:busy.Dispose(); $script:busy = $null }
                    $script:vt = $script:vt.AddSeconds($s) }
            }
        }
        @{ Ok = ($null -eq $script:busy) -and $r.Decision -eq 'WOULD_RECOVER' -and $r.Record.window.samples -ge 5
           Why = "$($r.Decision) $($r.Why)" }
    } finally { if ($script:busy) { $script:busy.Dispose() } } }

tc_scenario 'TEST-HILNETREC-078-persistent-sharing-bounded-no-ownership-or-action' {
    $f = New-Fixture
    $f.NoStatus = $true
    $busy = [IO.File]::Open($f.Status, 'Open', 'ReadWrite', 'None')
    $start = $script:vt
    try { $r = Invoke-Rec $f @($Outage) -Execute -ExpectedIncident $f.Incident }
    finally { $busy.Dispose() }
    $summary = Get-Content (Join-Path $f.IncDir 'recovery-evaluation.json') -Raw | ConvertFrom-Json
    $delay = ($script:vt - $start).TotalSeconds
    @{ Ok = $r.Decision -eq 'REFUSED' -and $summary.phase -eq 'TRANSIENT_PRE_ACTION' -and
            $summary.attempted -eq $false -and $delay -gt 0 -and $delay -le 1 -and
            -not $r.Record.lockOwner -and -not (Get-AttemptRecord $f) -and -not (Test-Path $f.Lock)
       Why = "delay=$delay $($r.Why)" } }

tc_scenario 'TEST-HILNETREC-079-stale-and-malformed-status-are-terminal' {
    $bad = New-Fixture -BadStatus
    $old = New-Fixture -StatusAge 90
    $a = Invoke-Rec $bad @($Outage) -Execute -ExpectedIncident $bad.Incident
    $b = Invoke-Rec $old @($Outage) -Execute -ExpectedIncident $old.Incident
    @{ Ok = $a.Record.phase -eq 'SAFETY_REFUSAL' -and $b.Record.phase -eq 'SAFETY_REFUSAL' -and
            $a.Decision -eq 'REFUSED' -and $b.Decision -eq 'REFUSED' -and $b.Why -match 'old'
       Why = "$($a.Why) / $($b.Why)" } }

tc_scenario 'TEST-HILNETREC-080-lock-acquired-during-status-retry-refuses' {
    $f = New-Fixture
    $f.NoStatus = $true
    $script:busy = [IO.File]::Open($f.Status, 'Open', 'ReadWrite', 'None')
    try {
        $r = Invoke-Rec $f @($Outage) -Execute -ExpectedIncident $f.Incident -OnSample {
            $script:HilRecSleep = { param($s)
                $script:busy.Dispose()
                New-LockFile $script:recFx.Lock @{ kind = 'local'; host = $env:COMPUTERNAME; pid = $PID; label = 'busy'; acquiredUtc = 't' }
            }
        }
        @{ Ok = $r.Decision -eq 'REFUSED' -and $r.Why -match 'HIL lock' -and $r.Record.phase -eq 'SAFETY_REFUSAL' -and
                (Test-Path $f.Lock) -and -not (Get-AttemptRecord $f)
           Why = $r.Why }
    } finally { $script:busy.Dispose() } }

# File.Replace can briefly remove the directory entry on Windows even with Delete sharing.
tc_scenario 'TEST-HILNETREC-081-publication-gap-reopens-current-status-only' {
    $f = New-Fixture -NoStatus
    $r = Invoke-Rec $f @($Outage) -OnSample { param($n)
        if ($n -eq 1) {
            $script:HilRecSleep = { param($s)
                $script:vt = $script:vt.AddSeconds($s)
                if ($s -lt 1) {
                    $script:recFx.NoStatus = $false
                    Set-FixtureStatus $script:recFx $script:vt
                }
            }
        }
    }
    $absent = New-Fixture -NoStatus
    $missing = Invoke-Rec $absent @($Outage) -Execute -ExpectedIncident $absent.Incident
    @{ Ok = $r.Decision -eq 'WOULD_RECOVER' -and $missing.Decision -eq 'REFUSED' -and
            $missing.Record.phase -eq 'SAFETY_REFUSAL' -and -not (Get-AttemptRecord $absent)
       Why = "gap=$($r.Decision) $($r.Why) missing=$($missing.Decision)" } }

# Source review: zero adapter mutations, no register/driver/blanket operations.
# TEST #589, incident 13. Each invocation represents a fresh evaluator process.
$Healthy.management = @{reachable=$true}
$blind = New-NetSample
$blind.management = @{ reachable = $false; evidence = 'DNS failure' }
$online = New-NetSample
$online.management = @{ reachable = $true }
$offlineAction = { param($Target)
    $script:recCycles += $Target.id
    $script:HilRecIndependentProbe = { @{ reachable = $false; runnerReconnected = $null; jobOutcome = 'unknown' } }
    @{ Ok = $true; Settled = $true; Disabled = $true; Enabled = $true } }
function Invoke-OutageStep($F) {
    Invoke-Rec $F @($blind) -Execute -ExpectedIncident $F.Incident -PhysicalCycle $offlineAction
}
$actionSuccess = {
    $script:HilRecIndependentProbe = { @{reachable=$true; runnerReconnected=$true; runnerUtc=$script:vt.ToString('o'); jobOutcome='unknown'} }
    @{ Ok = $true; Settled = $true; Disabled = $true; Enabled = $true } }
tc_scenario 'TEST-HILNETREC-082-Windows-Internet-failed-management-next-GUID-restores' {
    $f = New-Fixture
    $first = Invoke-OutageStep $f
    $second = Invoke-Rec $f (@(@($blind)*6)+@($online)) -Execute -ExpectedIncident $f.Incident -PhysicalCycle $actionSuccess
    @{ Ok = $first.Record.target.id -eq $G9 -and $first.Why -match 'management unavailable' -and
        $second.Decision -eq 'RECOVERED' -and $second.Record.target.id -eq $G14 -and
        (Get-AttemptRecord $f).target.id -eq $G9 -and @(Get-DecisionRecords $f).Count -eq 2
       Why = "$($first.Why) / $($second.Why)" } }
tc_scenario 'TEST-HILNETREC-083-exhaustion-restart-cooldown-recheck' {
    $f = New-Fixture
    $one = Invoke-OutageStep $f
    $two = Invoke-OutageStep $f
    $early = Invoke-OutageStep $f
    $script:vt = $script:vt.AddSeconds(601)
    $next = Invoke-OutageStep $f
    @{ Ok = $one.Record.attempted -and $two.Why -match 'cooldown' -and $early.Why -match 'cooldown' -and
        -not $early.Record.attempted -and $next.Record.target.id -eq $G9 -and $next.Record.attempted
       Why = "$($two.Why) / $($early.Why) / $($next.Why)" } }
tc_scenario 'TEST-HILNETREC-084-restored-during-cooldown-no-reset' {
    $f = New-Fixture
    $null = Invoke-OutageStep $f
    $two = Invoke-OutageStep $f
    $script:vt = $script:vt.AddSeconds(601)
    $r = Invoke-Rec $f @($online) -Execute -PhysicalCycle $offlineAction
    @{ Ok = $two.Record.attempted -and -not $r.Record.attempted -and $script:recCycles.Count -eq 0
       Why = $r.Why } }
tc_scenario 'TEST-HILNETREC-085-owner-between-attempts-and-unknown-probe' {
    $f = New-Fixture
    $one = Invoke-OutageStep $f
    $unknown = New-NetSample -Conn @{9='NoTraffic';14='NoTraffic'}
    $unknown.management = @{reachable=$null}
    $r = Invoke-Rec $f @($unknown) -Execute -PhysicalCycle $offlineAction
    New-LockFile $f.Lock @{kind='local'; pid=$PID}
    $locked = Invoke-OutageStep $f
    @{ Ok = $one.Record.attempted -and $r.Why -match 'inconclusive' -and $locked.Why -match 'lock' -and
        -not $locked.Record.attempted -and -not $r.Record.attempted
       Why = "$($r.Why) / $($locked.Why)" } }
tc_scenario 'TEST-HILNETREC-086-link-without-address-or-route' {
    $f = New-Fixture
    $link = New-NetSample -Routes @()
    $link.ipv4 = @()
    $r = Invoke-Rec $f (@(@($Outage)*6)+@($link)) -Execute -PhysicalCycle $actionSuccess
    @{ Ok = $r.Decision -eq 'ESCALATED' -and -not $r.Record.verification.adapterRestored -and
        $r.Why -match 'route' -and $r.Why -match 'address'
       Why = $r.Why } }
tc_scenario 'TEST-HILNETREC-087-healthy-management-delayed-runner' {
    $f = New-Fixture
    $r = Invoke-Rec $f (@(@($Outage)*6)+@($online)) -Execute -PhysicalCycle {
        @{ Ok = $true; Settled = $true; Disabled = $true; Enabled = $true } }
    @{ Ok = $r.Decision -eq 'ESCALATED' -and $r.Why -match 'runner pending' -and $r.Record.verification.managementReachable
       Why = $r.Why } }

tc_scenario 'TEST-HILNETREC-088-unmeasured-address-refuses' {
    $f = New-Fixture
    $missing = New-NetSample
    $missing.management = @{reachable=$false}
    $missing.ipv4 = $null
    $missing.measurementErrors.ipv4 = 'query failed'
    $r = Invoke-Rec $f @($missing) -Execute -PhysicalCycle $offlineAction
    @{ Ok = $r.Decision -eq 'REFUSED' -and -not $r.Record.attempted; Why = $r.Why } }
tc_scenario 'TEST-HILNETREC-089-Windows-DNS-vs-TLS' {
    $dns = [Net.WebException]::new('dns',[Net.WebExceptionStatus]::NameResolutionFailure)
    $tls = [Net.WebException]::new('tls',[Net.WebExceptionStatus]::TrustFailure)
    @{ Ok = (Test-HilTransportLoss $dns) -and -not (Test-HilTransportLoss $tls); Why = 'transport classification' } }
tc_scenario 'TEST-HILNETREC-090-restart-pending-and-rotation' {
    $pool = @(1..5 | ForEach-Object { @{id=[string]$_} })
    $state = @{sequence=4; phase='ready'; used=@('4'); startedUtc=$script:vt; updatedUtc=$script:vt}
    $p = Get-HilRecoveryPlan $state $script:vt $pool
    $state.phase = 'pending'
    $blocked = Get-HilRecoveryPlan $state $script:vt.AddDays(1) $pool
    @{ Ok = $p.candidates[0].id -eq '5' -and $blocked.block -match 'outstanding'; Why = $p.candidates[0].id } }
tc_scenario 'TEST-HILNETREC-091-worker-rechecks-reserved-second-target' {
    $f = New-Fixture
    $first = Invoke-OutageStep $f
    $script:workerOK = $false
    $action = { param($Target,$Owner,$LockPath,$Marker)
        $intent = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Marker))
        $check = Test-HilRecWorkerConditions $f.Dir $LockPath $intent
        $script:workerOK = $check.Ok -and $check.Target.id -eq $G14
        @{ Ok=$true; Settled=$true; Disabled=$true; Enabled=$true } }
    $second = Invoke-Rec $f @($blind) -Execute -PhysicalCycle $action
    @{ Ok = $first.Record.attempted -and $script:workerOK; Why = $second.Why } }

# The old global counter must survive. Only a matching durable capture can cover it.
tc_scenario 'TEST-HILNETREC-092-historical-failure-refusals-then-execute' {
    $f = New-Fixture
    $f | Add-Member NoteProperty WriteFailures 1
    $attempt = { Invoke-Rec $f (@(@($Outage)*6)+@($online)) -Execute -ExpectedIncident $f.Incident -PhysicalCycle $actionSuccess }
    $missing = & $attempt
    $f | Add-Member NoteProperty Evidence @{incident=$f.Incident; folder=''; dropped=0; writeFailures=1; ready=$true}
    $stale = & $attempt
    $life = Join-Path $f.IncDir 'lifecycle.jsonl'
    $lines = [IO.File]::ReadAllLines($life)
    $lines[1] = '{"utc":"2026-12-18T18:29:53Z","event":"snapshot-started","dropped":0,"writeFailures":1}'
    [IO.File]::WriteAllLines($life,$lines)
    $ok = & $attempt
    @{ Ok = $missing.Decision -eq 'REFUSED' -and $stale.Decision -eq 'REFUSED' -and
        -not $missing.Record.attempted -and -not $stale.Record.attempted -and $ok.Decision -eq 'RECOVERED' -and
        $ok.Record.attempted -and @(Get-DecisionRecords $f).Count -eq 3
       Why = "$($missing.Why) / $($stale.Why) / $($ok.Why)" } }
tc_scenario 'TEST-HILNETREC-093-refreshed-generation-rechecks-loss-under-lock' {
    $f = New-Fixture
    $folder = 'refresh-' + [guid]::NewGuid().ToString('N')
    $sub = Join-Path $f.IncDir $folder
    [void][IO.Directory]::CreateDirectory($sub)
    Get-ChildItem $f.IncDir -File | Copy-Item -Destination $sub
    $life = Join-Path $sub 'lifecycle.jsonl'
    $lines = [IO.File]::ReadAllLines($life)
    $lines[1] = '{"utc":"2026-12-18T18:29:53Z","event":"snapshot-started","dropped":0,"writeFailures":1}'
    [IO.File]::WriteAllLines($life,$lines)
    $f | Add-Member NoteProperty WriteFailures 1
    $f | Add-Member NoteProperty Evidence @{incident=$f.Incident; folder=$folder; dropped=0; writeFailures=1; ready=$true}
    $invalid = Invoke-Rec $f @($Outage)
    $lines[0] = @{utc=$Outage.utc; event='onset-reference'; incident=$f.Incident; key='management-lost|host'; onsetUtc=$Outage.utc} | ConvertTo-Json -Compress
    [IO.File]::WriteAllLines($life,$lines)
    $blocked = Invoke-Rec $f @($Outage) -Execute -PhysicalCycle $offlineAction -OnSample {param($n) if ($n -eq 6) { $f.WriteFailures++ }}
    $f.WriteFailures = 1
    $ok = Invoke-Rec $f @($Outage)
    @{ Ok = $invalid.Decision -eq 'REFUSED' -and $blocked.Decision -eq 'REFUSED' -and $blocked.Why -match 'under the lock' -and
        -not $blocked.Record.attempted -and $blocked.Record.lockRelease.Ok -and $ok.Decision -eq 'WOULD_RECOVER'
       Why = "$($blocked.Why) / $($ok.Why)" } }

$src = [System.IO.File]::ReadAllText($Tool)
$code = ($src -split "`r?`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
$forbidden = @('(?i)READ_REGISTER|WRITE_REGISTER|DeviceIoControl|\\\\\.\\IntelAvbFilter', '(?i)\bRestart-NetAdapter\b', '(?i)\b(Restart|Stop|Start|Set)-Service\b',
               '(?i)\bnetsh\b', '(?i)\bpnputil\b', '(?i)\bdevcon\b', '(?i)Restart-Computer', '(?i)Remove-Item[^\r\n]*LockPath', '(?i)Get-NetAdapter\s*\|\s*(Disable|Enable)',
               '(?i)(Disable|Enable)-NetAdapter\s+-Name', '(?i)I2\d\d|I350|82574|0x15F3|0x125B')
$hits = @($forbidden | Where-Object { $code -match $_ })
$dis = ([regex]::Matches($code, '(?i)\bDisable-NetAdapter\b')).Count; $en = ([regex]::Matches($code, '(?i)\bEnable-NetAdapter\b')).Count
tc_check 'TEST-HILNETREC-021-source-has-no-adapter-cycle-and-no-register-driver-or-model-specific-code' `
    (($hits.Count -eq 0) -and ($dis -eq 0) -and ($en -eq 0)) ("forbidden: {0}; Disable-NetAdapter={1} Enable-NetAdapter={2}" -f ($hits -join ', '), $dis, $en)

Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total)
if ($failed -gt 0) { exit 1 } else { exit 0 }
