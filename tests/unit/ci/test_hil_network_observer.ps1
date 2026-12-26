# test_hil_network_observer.ps1
# TEST-HILNETMON-*: offline checks of the HIL network observer tools/ci/Watch-HilNetwork.ps1 (#561, ADR #563;
# first increment; #562 authorized automatic dispatch).  The script is dot-sourced (its loop does not start).  Lock files live in a temporary directory; the
# real machine lock is never read or written.  The only real-system calls are read-only network queries
# (Get-HilNetSample) - no traffic, no adapter/route/service change, no IntelAvbFilter handle.
# Not HIL evidence: physical behaviour during a real HIL session is verified separately.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path (Split-Path (Split-Path -Parent $MyInvocation.MyCommand.Definition) -Parent) -Parent) -Parent
$Observer = Join-Path $RepoRoot 'tools\ci\Watch-HilNetwork.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_check { param([string]$n, [bool]$ok, [string]$why)
    $script:total++
    if ($ok) { $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
    else { $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red } }
# A check whose evaluation throws is a FAIL of that check, never the end of the suite.  $Body returns @{ Ok; Why }.
function tc_scenario([string]$N, [scriptblock]$Body) {
    try { $res = & $Body; tc_check $N ([bool]$res.Ok) ([string]$res.Why) } catch { tc_check $N $false ("exception: {0} at {1}" -f $_.Exception.Message, $_.InvocationInfo.PositionMessage) } }

Write-Host ""
Write-Host "TEST-HILNETMON: HIL network observer" -ForegroundColor Cyan

$Tmp = Join-Path $env:TEMP ("hilnetmon_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null
$OutDir = Join-Path $Tmp 'out'
. $Observer -OutDir $OutDir -LockPath (Join-Path $Tmp 'none.lock')

# --- Lock states (read-only) --------------------------------------------------------------------------------
function New-Lock([string]$Name, $Owner) { $p = Join-Path $Tmp $Name; ($Owner | ConvertTo-Json -Compress) | Set-Content -LiteralPath $p -Encoding UTF8; return $p }
$dead = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c exit 0' -PassThru -WindowStyle Hidden; $dead.WaitForExit()
$lkActive = New-Lock 'active.lock' ([ordered]@{ kind = 'local'; label = 't'; host = $env:COMPUTERNAME; pid = $PID; acquiredUtc = 'a1' })
$lkStale  = New-Lock 'stale.lock'  ([ordered]@{ kind = 'local'; label = 't'; host = $env:COMPUTERNAME; pid = $dead.Id; acquiredUtc = 'a2' })
$lkOther  = New-Lock 'other.lock'  ([ordered]@{ kind = 'local'; label = 't'; host = 'SOME-OTHER-HOST'; pid = $PID; acquiredUtc = 'a3' })
$lkBad = Join-Path $Tmp 'bad.lock'; Set-Content -LiteralPath $lkBad -Value '{ not json' -Encoding UTF8
$before = @{}; foreach ($p in $lkActive, $lkStale, $lkOther, $lkBad) { $before[$p] = '{0}|{1}' -f (Get-FileHash -LiteralPath $p).Hash, (Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks }

$sNone = Get-HilLockState -Path (Join-Path $Tmp 'absent.lock')
$sAct = Get-HilLockState -Path $lkActive; $sSt = Get-HilLockState -Path $lkStale; $sOt = Get-HilLockState -Path $lkOther; $sBad = Get-HilLockState -Path $lkBad
# A lock of another host cannot be verified from here: indeterminate, never stale (#566 R2; HilLock.ps1 Test-AvbHilLockStale).
tc_check 'TEST-HILNETMON-001-lock-states-none-active-stale-otherhost-unreadable' `
    (($sNone.State -eq 'none') -and ($sAct.State -eq 'active') -and ($sSt.State -eq 'stale') -and ($sOt.State -eq 'indeterminate') -and ($sBad.State -eq 'unreadable') -and
     ($sAct.Id -match [regex]::Escape("|$PID|")) -and ($sAct.Id -ne $sSt.Id)) `
    ("none={0} active={1} stale={2} other={3} bad={4}" -f $sNone.State, $sAct.State, $sSt.State, $sOt.State, $sBad.State)
$changed = @($before.Keys | Where-Object { ('{0}|{1}' -f (Get-FileHash -LiteralPath $_).Hash, (Get-Item -LiteralPath $_).LastWriteTimeUtc.Ticks) -ne $before[$_] })
tc_check 'TEST-HILNETMON-002-lock-files-are-only-read' (($changed.Count -eq 0) -and (@($before.Keys | Where-Object { -not (Test-Path -LiteralPath $_) }).Count -eq 0)) ("changed: {0}" -f ($changed -join ', '))

tc_scenario 'TEST-HILNETMON-045-recovery-controller-exit-does-not-end-ownership' {
    $record = @{ kind = 'recovery'; host = $env:COMPUTERNAME; pid = $null; controllerPid = $PID; acquiredUtc = 'a4' }
    $live = Get-HilLockState (New-Lock 'recovery-live.lock' $record)
    $record.controllerPid = $dead.Id
    $gone = Get-HilLockState (New-Lock 'recovery-gone.lock' $record)
    @{ Ok = $live.State -eq 'active' -and $gone.State -eq 'indeterminate' -and $live.Id -ne $gone.Id
       Why = "live=$($live.State) gone=$($gone.State)" } }

# #566 R2: an unavailable ownership query is not proof that no owner exists.  Confirmed exit or PID reuse is stale; a failed
# process query, a CI lock without a recorded worker whose step process is gone, and another host are indeterminate.
$lkCiOld  = New-Lock 'ci-old.lock'  ([ordered]@{ kind = 'ci'; host = $env:COMPUTERNAME; pid = $dead.Id; runId = 'r1'; runAttempt = '1'; job = 'hil'; acquiredUtc = 'a5' })
$lkCiGone = New-Lock 'ci-gone.lock' ([ordered]@{ kind = 'ci'; host = $env:COMPUTERNAME; pid = $dead.Id; runId = 'r2'; runAttempt = '1'; job = 'hil'; acquiredUtc = 'a6'
                                                 runnerWorkerPid = $dead.Id; runnerWorkerStartedUtc = '2026-01-01T00:00:00.0000000Z' })
$lkCiReuse = New-Lock 'ci-reuse.lock' ([ordered]@{ kind = 'ci'; host = $env:COMPUTERNAME; pid = $dead.Id; runId = 'r3'; runAttempt = '1'; job = 'hil'; acquiredUtc = 'a7'
                                                  runnerWorkerPid = $PID; runnerWorkerStartedUtc = '2026-01-01T00:00:00.0000000Z' })
$sCiOld = Get-HilLockState -Path $lkCiOld; $sCiGone = Get-HilLockState -Path $lkCiGone; $sCiReuse = Get-HilLockState -Path $lkCiReuse
function Get-CimInstance { throw 'simulated: WMI unavailable' }
try { $sQueryFail = Get-HilLockState -Path $lkActive } catch { $sQueryFail = @{ State = 'threw'; Id = ''; Why = $_.Exception.Message } }   # a throw would end the observer loop
finally { Remove-Item function:Get-CimInstance }
tc_check 'TEST-HILNETMON-012-unverifiable-lock-ownership-is-indeterminate-not-stale' `
    (($sQueryFail.State -eq 'indeterminate') -and ($sCiOld.State -eq 'indeterminate') -and ($sCiGone.State -eq 'stale') -and ($sCiReuse.State -eq 'stale') -and ($sQueryFail.Id -eq $sAct.Id)) `
    ("queryFail={0} ({1}) ciNoWorker={2} ciWorkerGone={3} ciPidReused={4}" -f $sQueryFail.State, $sQueryFail.Why, $sCiOld.State, $sCiGone.State, $sCiReuse.State)

# PR #572 CR-02: only a confirmed absence (the file system reports the item not found) is 'none'.  A failing existence query is
# indeterminate.  Real query, no mock: an invalid path makes Test-Path report False with a non-terminating error and Get-Item
# throw ArgumentException (observed on the HIL host 2026-12-18); the old observer read that as "no lock" or terminated.
$lkBadPath = Join-Path $Tmp 'bad|name<>.lock'
$sBadPath = try { Get-HilLockState -Path $lkBadPath } catch { @{ State = 'threw'; Id = ''; Why = $_.Exception.Message } }
$sAbsent = Get-HilLockState -Path (Join-Path $Tmp 'confirmed-absent.lock')
tc_check 'TEST-HILNETMON-032-lock-absence-is-only-a-confirmed-not-found-never-a-failed-existence-query' `
    (($sBadPath.State -eq 'indeterminate') -and ($sAbsent.State -eq 'none') -and ($sAbsent.Why -match 'no lock file')) `
    ("invalidPath={0} ({1}) absent={2} ({3})" -f $sBadPath.State, $sBadPath.Why, $sAbsent.State, $sAbsent.Why)

# --- Per-path anomalies against the session baseline ---------------------------------------------------------
function New-Sample($Routes, $Ips, $Adapters, [string]$Svc = 'Running') { @{ defaultRoutes = @($Routes); ipv4 = @($Ips); adapters = @($Adapters); filterService = $Svc } }
$r7 = @{ ifIndex = 7; ifAlias = 'Ethernet'; nextHop = '10.0.0.1' }; $r9 = @{ ifIndex = 9; ifAlias = 'Ethernet 3'; nextHop = '10.0.1.1' }
$i7 = @{ ifIndex = 7; ifAlias = 'Ethernet'; ip = '10.0.0.5' }; $i9 = @{ ifIndex = 9; ifAlias = 'Ethernet 3'; ip = '10.0.1.5' }
$a7 = @{ ifIndex = 7; name = 'Ethernet'; status = 'Up' }; $a9 = @{ ifIndex = 9; name = 'Ethernet 3'; status = 'Up' }; $a4d = @{ ifIndex = 4; name = 'Ethernet 2'; status = 'Disconnected' }
$base = New-Sample @($r7, $r9) @($i7, $i9) @($a7, $a9, $a4d)
$same    = Get-HilNetAnomalies $base (New-Sample @($r7, $r9) @($i7, $i9) @($a7, $a9, $a4d))
$oneGone = Get-HilNetAnomalies $base (New-Sample @($r7) @($i7, $i9) @($a7, $a9, $a4d))                          # one of two routes gone, link Up
$ipGone  = Get-HilNetAnomalies $base (New-Sample @($r7, $r9) @($i7) @($a7, $a9, $a4d))
$down    = Get-HilNetAnomalies $base (New-Sample @($r7, $r9) @($i7, $i9) @($a7, @{ ifIndex = 9; name = 'Ethernet 3'; status = 'Disconnected' }, $a4d) 'Stopped')
$noBase  = Get-HilNetAnomalies (New-Sample @() @($i7) @($a7, $a4d)) (New-Sample @() @($i7) @($a7, $a4d))        # no default route at baseline either
# Get-HilNetAnomalies: ordered key -> detail.  The key is the stable identity (#566 R3: no status text; the interface GUID, or
# if<ifIndex> when the sample has none); ifIndex, name and the current status are diagnostic detail.
function Format-Anom($A) { @($A.Keys | ForEach-Object { "$_=$($A[$_])" }) -join ',' }
tc_scenario 'TEST-HILNETMON-003-individual-baseline-route-or-address-loss-is-an-anomaly-even-with-other-routes-and-link-up' {
    @{ Ok = (@($same.Keys).Count -eq 0) -and ((@($oneGone.Keys) -join ',') -eq 'route-lost|if9|10.0.1.1') -and ($oneGone['route-lost|if9|10.0.1.1'] -match "ifIndex=9 .*Ethernet 3") -and
            ((@($ipGone.Keys) -join ',') -eq 'ipv4-lost|if9|10.0.1.5') -and ($ipGone['ipv4-lost|if9|10.0.1.5'] -match 'ifIndex=9 ') -and (@($noBase.Keys).Count -eq 0)
       Why = "same=[{0}] oneGone=[{1}] ipGone=[{2}] noBase=[{3}]" -f (Format-Anom $same), (Format-Anom $oneGone), (Format-Anom $ipGone), (Format-Anom $noBase) } }
tc_scenario 'TEST-HILNETMON-004-adapter-down-and-service-change-only-from-a-baseline-up-or-running-state' {
    @{ Ok = ((@($down.Keys) -join ',') -eq 'adapter-down|if9,service|IntelAvbFilter') -and ($down['adapter-down|if9'] -match 'status=Disconnected') -and
            ($down['service|IntelAvbFilter'] -match 'Stopped') -and ((Format-Anom $down) -notmatch 'Ethernet 2|if4')
       Why = "down=[{0}]" -f (Format-Anom $down) } }

# --- Snapshot survives failing and hanging probes ------------------------------------------------------------
$probes = [ordered]@{ 'ok.txt' = { 'probe output ok' }; 'throws.txt' = { throw 'probe exploded' }; 'hangs.txt' = { 'partial before hang'; Start-Sleep -Seconds 120 } }
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$dir = Save-HilNetSnapshot -IncidentsDir (Join-Path $OutDir 'incidents') -Reason 'test' -Context @{ lockId = $sAct.Id } -History @(@{ utc = 'h1' }) -Current $base -LockPath $lkActive -Probes $probes -TimeoutSeconds 15   # each job is a new powershell.exe: ~4-5 s to complete when idle
$sw.Stop()
$st = Get-Content -LiteralPath (Join-Path $dir 'probes.json') -Raw | ConvertFrom-Json
$inc = Get-Content -LiteralPath (Join-Path $dir 'incident.json') -Raw | ConvertFrom-Json
tc_check 'TEST-HILNETMON-005-snapshot-keeps-partial-evidence-when-a-probe-fails-or-hangs' `
    (($inc.reason -eq 'test') -and ($inc.context.lockId -eq $sAct.Id) -and ($inc.lockFile -match "`"pid`":$PID") -and (Test-Path -LiteralPath (Join-Path $dir 'history.json')) -and
     ($st.'ok.txt' -eq 'OK') -and ((Get-Content -LiteralPath (Join-Path $dir 'ok.txt') -Raw) -match 'probe output ok') -and
     ($st.'throws.txt' -match '^FAILED') -and ($st.'hangs.txt' -match '^TIMEOUT') -and ((Get-Content -LiteralPath (Join-Path $dir 'hangs.txt') -Raw) -match 'partial before hang') -and
     ($sw.Elapsed.TotalSeconds -lt 50)) `
    ("status={0} elapsed={1:N1}s" -f ($st | ConvertTo-Json -Compress), $sw.Elapsed.TotalSeconds)

# Observed 2026-12-16 20:43Z (HIL run 49785904614): a summary serialization that ran for ~2 h and then threw delayed every probe
# and lost incident.json.  The probes start BEFORE the summary is written; a failing summary is recorded, never fatal.
$swB = [System.Diagnostics.Stopwatch]::StartNew()
$dirB = Save-HilNetSnapshot -IncidentsDir (Join-Path $OutDir 'incidents') -Reason 'bad-context' -Context @{ 1 = 'non-string key: not serializable' } `
                            -History @(@{ utc = 'h1' }) -Current $base -Probes ([ordered]@{ 'ok.txt' = { 'probe output ok' } }) -TimeoutSeconds 20
$swB.Stop()
$stB = Get-Content -LiteralPath (Join-Path $dirB 'probes.json') -Raw | ConvertFrom-Json
tc_check 'TEST-HILNETMON-010-failing-summary-does-not-prevent-or-delay-the-probes' `
    (($stB.'ok.txt' -eq 'OK') -and ((Get-Content -LiteralPath (Join-Path $dirB 'ok.txt') -Raw) -match 'probe output ok') -and
     ([string]$stB.'incident.json' -match '^FAILED') -and (Test-Path -LiteralPath (Join-Path $dirB 'history.json')) -and ($swB.Elapsed.TotalSeconds -lt 30)) `
    ("status={0} elapsed={1:N1}s" -f ($stB | ConvertTo-Json -Compress), $swB.Elapsed.TotalSeconds)

# --- Passive: no mutation, no traffic, no device access (source review) ---------------------------------------
$Snapshot = Join-Path $RepoRoot 'tools\ci\Get-HilNetworkSnapshot.ps1'
$src = [System.IO.File]::ReadAllText($Observer) + "`n" + [System.IO.File]::ReadAllText($Snapshot)
$code = ($src -split "`r?`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
$forbidden = @('(?i)\b(Set|Enable|Disable|Restart|Reset|Rename|New|Remove)-Net\w+', '(?i)\b(Restart|Stop|Start|Set)-Service\b', '(?i)\bnetsh\b', '(?i)\bnetcfg\b',
               '(?i)\bpnputil\b', '(?i)\bTest-(Connection|NetConnection)\b', '(?i)\bping\b', '(?i)Invoke-(WebRequest|RestMethod)', '(?i)Resolve-DnsName',
               '(?i)\\\\\.\\IntelAvbFilter', '(?i)DeviceIoControl', '(?i)ipconfig\s+/(release|renew|flushdns)', '(?i)route\s+(add|delete|change)',
               '(?i)(Remove-Item|Set-Content|Out-File|Add-Content|Move-Item)[^\n]*LockPath')
$hits = @($forbidden | Where-Object { $code -match $_ })
tc_check 'TEST-HILNETMON-006-observer-source-is-passive' ($hits.Count -eq 0) ("forbidden: {0}" -f ($hits -join ' ; '))

# --- Real read-only sample (this host) -----------------------------------------------------------------------
$real = Get-HilNetSample
tc_check 'TEST-HILNETMON-007-real-sample-reads-adapters-routes-and-addresses' `
    (($null -ne $real.utc) -and (@($real.adapters).Count -gt 0) -and ($null -ne $real.filterService)) ("adapters={0} routes={1} ipv4={2}" -f @($real.adapters).Count, @($real.defaultRoutes).Count, @($real.ipv4).Count)
# #566 R3/R4: stable interface identity and passive per-interface connectivity (Get-NetConnectionProfile: the OS's own NLA/NCSI
# state, no traffic from the observer).  The sample states either the measured profiles or why they could not be measured.
$realNoId = @($real.adapters | Where-Object { -not $_['id'] })
$realConnStated = $real.Contains('connectivity') -and $real.Contains('connectivityError') -and
                  (($null -ne $real['connectivity'] -and -not $real['connectivityError']) -or ($null -eq $real['connectivity'] -and $real['connectivityError']))
tc_check 'TEST-HILNETMON-029-real-sample-has-stable-interface-ids-and-connectivity-or-its-absence' `
    (($realNoId.Count -eq 0) -and $realConnStated -and (@($real.adapters | Where-Object { $_.Contains('media') }).Count -eq @($real.adapters).Count)) `
    ("adapters without id={0} connectivity stated={1} profiles={2} error='{3}'" -f $realNoId.Count, $realConnStated,
     $(if ($real.Contains('connectivity')) { @($real['connectivity']).Count } else { 'n/a' }), $(if ($real.Contains('connectivityError')) { $real['connectivityError'] } else { 'n/a' }))

# PR #572 CR-03: a failed query is unmeasured ($null field + measurementErrors entry); a query that finds nothing is a measured
# empty or absent state.  Every query on the HIL host reports "nothing found" as ObjectNotFound (observed 2026-12-18: Get-NetRoute,
# Get-NetIPAddress, Get-NetAdapter, Get-NetConnectionProfile CmdletizationQuery_NotFound; Get-Service NoServiceFoundForGivenName).
# The query cmdlets are shadowed for this check only (removed in finally); no real query fails.
$qNames = 'Get-NetRoute', 'Get-NetIPAddress', 'Get-NetAdapter', 'Get-Service'
function Set-QueryShadow([string]$Mode) {   # Mode: fail | notfound
    foreach ($n in $qNames) {
        $body = if ($Mode -eq 'fail') { "[CmdletBinding()] param([Parameter(ValueFromRemainingArguments)]`$Rest) throw 'simulated $n provider failure'" }
                else { "[CmdletBinding()] param([Parameter(ValueFromRemainingArguments)]`$Rest) `$PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new([Exception]'No objects found', 'NotFound', 'ObjectNotFound', `$null))" }
        Set-Item -Path "function:script:$n" -Value ([scriptblock]::Create($body)) } }
function Get-ShadowSample([string]$Mode) {
    try { Set-QueryShadow $Mode; return (Get-HilNetSample) } catch { return @{ threw = $_.Exception.Message } }
    finally { foreach ($n in $qNames) { Remove-Item -Path "function:script:$n" -ErrorAction SilentlyContinue } } }
tc_scenario 'TEST-HILNETMON-033-failed-queries-are-unmeasured-and-not-found-queries-are-measured-empty' {
    $f = Get-ShadowSample 'fail'; $e = Get-ShadowSample 'notfound'
    $fErr = Get-HilField $f 'measurementErrors'; $eErr = Get-HilField $e 'measurementErrors'
    $fNull = @(foreach ($k in 'defaultRoutes', 'ipv4', 'adapters', 'filterService') { if ($null -eq (Get-HilField $f $k)) { $k } })
    $fErrK = @(if ($fErr) { @($fErr.Keys) | Where-Object { @('defaultRoutes', 'ipv4', 'adapters', 'filterService') -contains $_ } })
    $eEmpty = @(foreach ($k in 'defaultRoutes', 'ipv4', 'adapters') { $v = Get-HilField $e $k; if ($null -ne $v -and @($v).Count -eq 0) { $k } })
    @{ Ok = ($fNull.Count -eq 4) -and ($fErrK.Count -eq 4) -and ($eEmpty.Count -eq 3) -and ((Get-HilField $e 'filterService') -eq 'absent') -and
            (-not $eErr -or @(@($eErr.Keys) | Where-Object { $_ -ne 'connectivity' }).Count -eq 0)
       Why = "failed: null=[{0}] errors=[{1}] | notfound: empty=[{2}] service={3} errors=[{4}] | threw: {5} {6}" -f ($fNull -join ','), ($fErrK -join ','), ($eEmpty -join ','),
             (Get-HilField $e 'filterService'), $(if ($eErr) { @($eErr.Keys) -join ',' }), (Get-HilField $f 'threw'), (Get-HilField $e 'threw') } }

# --- Manual snapshot: separate process, no lock file, same implementation -----------------------------------
$manOut = Join-Path $Tmp 'manual'
$mp = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Snapshot`"", '-OutDir', "`"$manOut`"",
                    '-Reason', 'manual-test', '-LockPath', "`"$(Join-Path $Tmp 'no-such.lock')`"", '-ProbeTimeoutSeconds', '20' -PassThru -WindowStyle Hidden

# --- The observer keeps sampling while a snapshot is collected (runs while the manual snapshot above is running) ----
# Observed 2026-12-16 20:43Z (HIL run 49785904614): ifIndex 9 flapped every ~7.5 s and was back ~50 s later; a real snapshot
# took 24-36 s on the HIL host (measured 2026-12-17).  Scripted lock and samples, real snapshot: sample 2 loses the route,
# sample 3 has it again.  The recovery must be seen within a few intervals, not after the snapshot.
$loopOut = Join-Path $Tmp 'loop'
$script:seq = 0
function Get-HilLockState { param([string]$Path) return @{ State = 'active'; Id = 'loop-test'; Owner = $null; Why = '' } }
function Get-HilNetSample {
    $script:seq++
    # A measured empty route list (not $null = failed query, PR #572 CR-03); 'if' output would unroll @() to $null.
    $r = @(); if ($script:seq -ne 2) { $r = @(@{ ifIndex = 9; ifAlias = 'Ethernet'; nextHop = '10.0.0.1'; metric = 0 }) }
    return @{ utc = (Get-HilUtc); defaultRoutes = $r; ipv4 = @(); adapters = @(); filterService = 'Running' } }
$OutDir = $loopOut; $IntervalSeconds = 1; $ProbeTimeoutSeconds = 20; $MaxCycles = 6
$swL = [System.Diagnostics.Stopwatch]::StartNew(); Invoke-HilNetObserver *> $null; $swL.Stop()
$lLog = @(Get-Content -LiteralPath (Join-Path $loopOut 'observer.log'))
function Get-LogUtc([string]$Pattern) { $l = @($lLog | Where-Object { $_ -match $Pattern }) | Select-Object -First 1
    if ($l -and $l -match '^\[(\S+)\]') { return [datetime]::Parse($Matches[1], $null, [System.Globalization.DateTimeStyles]::RoundtripKind) } return $null }
$tA = Get-LogUtc 'ANOMALY route-lost\|if9\|'; $tR = Get-LogUtc 'RECOVERED route-lost\|if9\|'
$gap = if ($tA -and $tR) { ($tR - $tA).TotalSeconds } else { -1 }
$lDirs = @(Get-ChildItem (Join-Path $loopOut 'incidents') -Directory -ErrorAction SilentlyContinue)
$lSt = if ($lDirs.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $lDirs[0].FullName 'probes.json'))) { Get-Content -LiteralPath (Join-Path $lDirs[0].FullName 'probes.json') -Raw | ConvertFrom-Json } else { $null }
$lNotOk = @(if ($lSt) { $lSt.PSObject.Properties | Where-Object { $_.Value -ne 'OK' } | ForEach-Object { "$($_.Name)=$($_.Value)" } } else { 'no probes.json' })
# The recovery is recorded in the lifecycle of the incident it belongs to (#566 R5).
$lLife = if ($lDirs.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $lDirs[0].FullName 'lifecycle.jsonl'))) { [string](Get-Content -LiteralPath (Join-Path $lDirs[0].FullName 'lifecycle.jsonl') -Raw) } else { '' }
tc_check 'TEST-HILNETMON-011-observer-keeps-sampling-and-sees-recovery-while-a-snapshot-is-collected' `
    (($gap -ge 0) -and ($gap -lt 10) -and ($lDirs.Count -eq 1) -and ($lLife -match '"event":"recovered","key":"route-lost\|if9\|') -and
     (Test-Path -LiteralPath (Join-Path $lDirs[0].FullName 'incident.json')) -and ($lNotOk.Count -eq 0) -and (@($lLog | Where-Object { $_ -match 'snapshot saved: .*\(Completed\)' }).Count -eq 1)) `
    ("anomaly->recovered {0:N1}s (limit 10s), snapshot dirs={1}, not OK=[{2}], loop {3:N1}s; log: {4}" -f $gap, $lDirs.Count, ($lNotOk -join ','), $swL.Elapsed.TotalSeconds, ($lLog -join ' | '))

$mDone = $mp.WaitForExit(120000)
$mDir = @(Get-ChildItem (Join-Path $manOut 'incidents') -Directory -ErrorAction SilentlyContinue)
$mInc = if ($mDir.Count -eq 1) { Get-Content -LiteralPath (Join-Path $mDir[0].FullName 'incident.json') -Raw | ConvertFrom-Json } else { $null }
$mSt = if ($mDir.Count -eq 1) { Get-Content -LiteralPath (Join-Path $mDir[0].FullName 'probes.json') -Raw | ConvertFrom-Json } else { $null }
$mFiles = if ($mDir.Count -eq 1) { @(Get-ChildItem $mDir[0].FullName -File | ForEach-Object { $_.Name }) } else { @() }
tc_check 'TEST-HILNETMON-008-manual-snapshot-runs-without-a-lock-and-saves-every-probe-file' `
    ($mDone -and ($mp.ExitCode -eq 0) -and $mInc -and ($mInc.reason -eq 'manual-test') -and ($null -eq $mInc.lockFile) -and (@($mInc.current.adapters).Count -gt 0) -and
     (@(@('adapters.txt', 'ipconfig.txt', 'routes.txt', 'processes.txt', 'service.txt', 'events.txt', 'runner-and-test-logs.txt', 'probes.json', 'history.json') | Where-Object { $mFiles -notcontains $_ }).Count -eq 0)) `
    ("exited={0} exit={1} dirs={2} files=[{3}] probes={4}" -f $mDone, $(if ($mDone) { $mp.ExitCode }), $mDir.Count, ($mFiles -join ','), $(if ($mSt) { $mSt | ConvertTo-Json -Compress }))
$obsSrc = [System.IO.File]::ReadAllText($Observer)
tc_check 'TEST-HILNETMON-009-observer-reuses-the-snapshot-script-instead-of-a-copy' `
    (($obsSrc -match "\.\s+\(Join-Path \`$PSScriptRoot 'Get-HilNetworkSnapshot\.ps1'\)") -and ($obsSrc -notmatch 'function (Save-HilNetSnapshot|Get-HilNetSample)\b') -and ($obsSrc -notmatch 'HilNetProbes\s*=')) 'observer defines its own snapshot code'

# ==============================================================================================================
# Continuous observation and incident lifecycle (#566 QA-SC-HIL-OBS-001; follow-up of #561, recovery boundary #562).
# Scripted lock states and samples drive Invoke-HilNetObserver for exactly MaxCycles cycles (no sleep between cycles).
# Snapshot collection is a real background job that the scenario holds open for a given number of cycles, so attribution
# while a snapshot is collected is deterministic.  The real snapshot path is covered by 005/008/010/011.
# Fixture identities are synthetic (GUID-<ifIndex>, documentation addresses 192.0.2.x / 198.51.100.x).
# ==============================================================================================================
function New-ScAdapter([int]$If, [string]$Status) {
    [ordered]@{ ifIndex = $If; id = "{GUID-$If}"; name = "Ethernet $If"; status = $Status
                admin = $(if ($Status -eq 'Disabled') { 'Down' } else { 'Up' }); media = $(if ($Status -eq 'Up') { 'Connected' } else { 'Disconnected' }); speed = '1 Gbps' } }
# Healthy host: ifIndex 9 and 19 Up with default route, IPv4 address and Internet connectivity; ifIndex 7 Disconnected
# (no cable).  -St ifIndex->status overrides/adds adapters; a not-Up adapter has no route, address or profile.
# -Lost: ifIndex whose route and address are gone while the link stays Up.  -Cn ifIndex->IPv4Connectivity ('none' = no
# profile).  -ConnError: the profile query failed (connectivity unmeasured).
function New-ScSample {
    param([hashtable]$St = @{}, [hashtable]$Cn = @{}, [int[]]$Lost = @(), [string]$ConnError = '', [string]$Svc = 'Running', [string[]]$Fail = @())
    $hop = @{ 9 = '192.0.2.1'; 19 = '198.51.100.1' }; $ip = @{ 9 = '192.0.2.9'; 19 = '198.51.100.19' }
    $ifs = @(@(7, 9, 19) + @($St.Keys | ForEach-Object { [int]$_ }) | Sort-Object -Unique)
    $ads = @(foreach ($i in $ifs) { New-ScAdapter $i $(if ($St.ContainsKey($i)) { $St[$i] } elseif ($i -eq 7) { 'Disconnected' } else { 'Up' }) })
    $up = @($ads | Where-Object { $_.status -eq 'Up' } | ForEach-Object { $_.ifIndex })
    $routes = @(foreach ($i in 9, 19) { if ($up -contains $i -and $Lost -notcontains $i) { [ordered]@{ ifIndex = $i; ifAlias = "Ethernet $i"; nextHop = $hop[$i]; metric = 25 } } })
    $ips = @(foreach ($i in 9, 19) { if ($up -contains $i -and $Lost -notcontains $i) { [ordered]@{ ifIndex = $i; ifAlias = "Ethernet $i"; ip = $ip[$i]; origin = 'Dhcp' } } })
    $conn = @(foreach ($i in $up) { $v = if ($Cn.ContainsKey($i)) { $Cn[$i] } else { 'Internet' }
                                    if ($v -ne 'none') { [ordered]@{ ifIndex = $i; ifAlias = "Ethernet $i"; ipv4 = $v } } })
    # Assigned directly: an empty profile list is a measurement ("no profile anywhere") and must stay an empty array.
    $s = [ordered]@{ utc = ''; defaultRoutes = $routes; ipv4 = $ips; adapters = $ads; connectivity = $conn; connectivityError = $ConnError; filterService = $Svc }
    if ($ConnError) { $s.connectivity = $null }
    # -Fail: these queries failed (unmeasured): the field is $null and the error is recorded (PR #572 CR-03).
    $s.measurementErrors = [ordered]@{}; if ($ConnError) { $s.measurementErrors.connectivity = $ConnError }
    foreach ($k in $Fail) { $s[$k] = $null; $s.measurementErrors[$k] = "simulated $k query failure" }
    return $s
}
$LkA = @{ State = 'active'; Id = 'ci|HILHOST|101|run-A|1|hil-debug|Debug|tA'; Owner = $null; Why = '' }
$LkB = @{ State = 'active'; Id = 'ci|HILHOST|202|run-B|1|hil-release|Release|tB'; Owner = $null; Why = '' }
$LkN = @{ State = 'none'; Id = ''; Owner = $null; Why = 'no lock file' }
$LkS = @{ State = 'stale'; Id = $LkA.Id; Owner = $null; Why = 'recorded runner worker exited' }
$LkU = @{ State = 'unreadable'; Id = ''; Owner = $null; Why = 'mid-write' }
$LkI = @{ State = 'indeterminate'; Id = $LkA.Id; Owner = $null; Why = 'owner process query failed' }
function Step($Lock, $Sample, [int]$Delay = 0) { @{ Lock = $Lock; Sample = $Sample; Delay = $Delay } }

function Get-HilLockState { param([string]$Path)
    $script:scCycle++
    if ($script:scOnCycle) { & $script:scOnCycle $script:scCycle }   # test hook at the start of each cycle (e.g. a log sink stall)
    foreach ($x in $script:scJobs) { if (-not $x.Released -and $script:scCycle -ge $x.ReleaseAt) {
        New-Item -ItemType File -Path $x.Flag -Force | Out-Null; [void](Wait-Job -Job $x.Job -Timeout 15); $x.Released = $true } }
    return $script:scSteps[[Math]::Min($script:scCycle, $script:scSteps.Count) - 1].Lock }
function Get-HilNetSample {
    $script:scCalls++; $script:scSampleAt += @([DateTime]::UtcNow)
    $s = $script:scSteps[[Math]::Min($script:scCycle, $script:scSteps.Count) - 1]
    if ($s.Delay -gt 0) { Start-Sleep -Seconds $s.Delay }
    if ($s.Sample -is [string] -and $s.Sample -eq 'THROW') { throw 'simulated: the whole sample failed' }
    $x = [ordered]@{}; foreach ($k in $s.Sample.Keys) { $x[$k] = $s.Sample[$k] }; $x.utc = (Get-HilUtc); return $x }
function Start-HilNetSnapshotJob { param([string]$Script, $Arguments)
    $flag = Join-Path $Tmp ('flag-{0}' -f [guid]::NewGuid().ToString('N'))
    $j = Start-Job -ScriptBlock { param($f) $n = 0; while (-not (Test-Path -LiteralPath $f) -and $n -lt 200) { Start-Sleep -Milliseconds 50; $n++ } } -ArgumentList $flag
    # Held for -Hold cycles, released at the latest in the last cycle (a job started in the last cycle is released at once).
    $rel = [Math]::Min($script:scCycle + [Math]::Max(1, $script:scHold), $script:MaxCycles)
    if ($rel -le $script:scCycle) { New-Item -ItemType File -Path $flag -Force | Out-Null }
    $script:scJobs += @(@{ Job = $j; Flag = $flag; ReleaseAt = $rel; Released = ($rel -le $script:scCycle); Dir = [string]$Arguments.Dir })
    return $j }

# #562: intercept only the boundary that starts another process. The real observer loop decides if/when to launch.
# Exercise the real launcher separately, without starting an external process or touching the host.
tc_scenario 'TEST-HILNETMON-039-launcher-pins-incident-and-starts-explicit-physical-mode-without-waiting' {
    if (-not (Get-Command Start-HilNetRecoveryEvaluation -ErrorAction SilentlyContinue)) {
        return @{ Ok = $false; Why = 'automatic recovery launcher is missing' }
    }
    $script:launchArgs = $null
    function Start-Process {
        param($FilePath, $ArgumentList, [switch]$PassThru, $WindowStyle, $ErrorAction, [switch]$Wait)
        $script:launchArgs = @{ File = $FilePath; Args = ($ArgumentList -join ' '); PassThru = $PassThru.IsPresent; Wait = $Wait.IsPresent }
        [pscustomobject]@{ Id = 123; HasExited = $false }
    }
    $incident = '20261218T182953316Z-1'
    $p = Start-HilNetRecoveryEvaluation -Incident $incident -OutDir (Join-Path $Tmp 'output with spaces') -LockPath (Join-Path $Tmp 'lock with spaces')
    $a = $script:launchArgs
    $null = Start-HilNetRecoveryEvaluation -Incident $incident -OutDir (Join-Path $Tmp 'output with spaces') -LockPath (Join-Path $Tmp 'lock with spaces') -Execute
    $physical = $script:launchArgs
    @{ Ok = ($physical.Args -match '(?i)(^|\s)-Execute(\s|$)') -and -not $physical.Wait -and ($null -ne $a) -and ($p.Id -eq 123) -and $a.PassThru -and -not $a.Wait -and
            ($a.File -match 'powershell\.exe$') -and ($a.Args -match 'Invoke-HilNetRecovery\.ps1') -and
            ($a.Args -match '-ExpectedIncident\s+"?20261218T182953316Z-1') -and
            ($a.Args -match '-OutDir\s+"[^"]*output with spaces"') -and ($a.Args -match '-LockPath\s+"[^"]*lock with spaces"') -and
            ($a.Args -notmatch '(?i)-Execute|-Wait')
       Why = "launch=$($a | ConvertTo-Json -Compress)" } }

function Start-HilNetRecoveryEvaluation {
    param([string]$Incident, [string]$OutDir, [string]$LockPath, [switch]$Execute)
    $script:scEvaluations += @(@{ Incident = $Incident; Cycle = $script:scCycle; OutDir = $OutDir; LockPath = $LockPath; Execute = $Execute.IsPresent })
    if ($script:scFailEvaluation) { throw 'simulated evaluator launch failure' }
    $result = Join-Path (Join-Path $OutDir "incidents\$Incident") 'recovery-evaluation.json'
    @{ incident = $Incident; pid = 123; decision = 'REFUSED'; why = 'fixture target is no longer eligible' } |
        ConvertTo-Json | Set-Content -LiteralPath $result -Encoding UTF8
    $script:scEvaluation = [pscustomobject]@{ Id = 123; HasExited = $false; ExitCode = 3 }
    $script:scEvaluation | Add-Member -MemberType ScriptMethod -Name Dispose -Value {}
    return $script:scEvaluation
}

function Get-Prop($Obj, [string]$Name) { if ($null -ne $Obj -and $Obj.PSObject.Properties[$Name]) { return $Obj.PSObject.Properties[$Name].Value } return $null }
function Invoke-Scenario {
    param([string]$Name, [object[]]$Steps, [int]$Hold = 1, [int]$Candidate = 0, [int]$GapTolerance = 30, [int]$Keep = 50,
          [switch]$Console, [switch]$FailEvaluation, [int]$LogQueue = 2000, [int]$LogStall = 10, [scriptblock]$OnCycle = $null)
    $script:scSteps = $Steps; $script:scCycle = 0; $script:scCalls = 0; $script:scJobs = @(); $script:scHold = $Hold; $script:scSampleAt = @()
    $script:scEvaluations = @(); $script:scEvaluation = $null; $script:scFailEvaluation = $FailEvaluation.IsPresent
    $script:OutDir = Join-Path $Tmp "sc-$Name"; $script:IntervalSeconds = 0; $script:IdleSeconds = 0; $script:MaxCycles = $Steps.Count
    $script:CandidateSeconds = $Candidate; $script:GapToleranceSeconds = $GapTolerance; $script:KeepIncidents = $Keep
    $script:LogQueueLimit = $LogQueue; $script:LogStallSeconds = $LogStall; $script:scOnCycle = $OnCycle
    # -Console: the observer's console output is not redirected (a stalled console destination can be simulated).
    try { if ($Console) { $script:NoConsole = $false; Invoke-HilNetObserver | Out-Null } else { $script:NoConsole = $true; Invoke-HilNetObserver *> $null } }
    finally { $script:scOnCycle = $null }
    $r = @{ Name = $Name; Calls = $script:scCalls; Evaluations = @($script:scEvaluations); Jobs = @($script:scJobs); Status = $null; Dirs = @(); Life = @{}; Log = @() }
    $lp = Join-Path $script:OutDir 'observer.log'; if (Test-Path -LiteralPath $lp) { $r.Log = @(Get-Content -LiteralPath $lp) }
    $sp = Join-Path $script:OutDir 'status.json'; if (Test-Path -LiteralPath $sp) { $r.Status = Get-Content -LiteralPath $sp -Raw | ConvertFrom-Json }
    $r.Dirs = @(Get-ChildItem (Join-Path $script:OutDir 'incidents') -Directory -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object { $_.Name })
    foreach ($d in $r.Dirs) { $f = Join-Path (Join-Path (Join-Path $script:OutDir 'incidents') $d) 'lifecycle.jsonl'
        $r.Life[$d] = @(if (Test-Path -LiteralPath $f) { Get-Content -LiteralPath $f | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } }) }
    return $r
}
# The helpers return arrays with ',' so that an empty or one-element result keeps .Count under StrictMode.
function Lines($R, [string]$Pattern) { return ,@($R.Log | Where-Object { $_ -match $Pattern }) }
function LineAt($R, [string]$Pattern) { for ($i = 0; $i -lt $R.Log.Count; $i++) { if ($R.Log[$i] -match $Pattern) { return $i } } return -1 }
function Events($R, [string]$Dir, [string]$Event, [string]$Key = '') {
    return ,@(if ($Dir -and $R.Life.ContainsKey($Dir)) { $R.Life[$Dir] | Where-Object { (Get-Prop $_ 'event') -eq $Event -and (-not $Key -or (Get-Prop $_ 'key') -eq $Key) } }) }
function OpenKeys($R) { return ,@(Get-Prop $R.Status 'openAnomalies' | Where-Object { $_ } | ForEach-Object { Get-Prop $_ 'key' }) }
function OpenRec($R, [string]$Key) { @(Get-Prop $R.Status 'openAnomalies' | Where-Object { $_ -and (Get-Prop $_ 'key') -eq $Key }) | Select-Object -First 1 }
function Why($R) { "calls={0} dirs=[{1}] status={2}; log: {3}" -f $R.Calls, ($R.Dirs -join ','), $(if ($R.Status) { $R.Status | ConvertTo-Json -Compress -Depth 5 } else { 'none' }), ($R.Log -join ' | ') }

$H = New-ScSample
$kD9 = 'adapter-down|{GUID-9}'; $kD19 = 'adapter-down|{GUID-19}'; $kC9 = 'connectivity-lost|{GUID-9}'; $kC19 = 'connectivity-lost|{GUID-19}'
$kR9 = 'route-lost|{GUID-9}|192.0.2.1'; $kI9 = 'ipv4-lost|{GUID-9}|192.0.2.9'; $kR19 = 'route-lost|{GUID-19}|198.51.100.1'; $kM = 'management-lost|host'

tc_scenario 'TEST-HILNETMON-013-healthy-idle-host-is-sampled-every-cycle-without-anomalies' {
    $r = Invoke-Scenario 'idle' @((Step $LkN $H), (Step $LkN $H), (Step $LkN $H), (Step $LkN $H))
    @{ Ok = ($r.Calls -eq 4) -and ((Lines $r '\bANOMALY\b').Count -eq 0) -and ($r.Dirs.Count -eq 0) -and ((Get-Prop $r.Status 'lock') -eq 'none') -and
            ((Get-Prop $r.Status 'samples') -eq 4) -and ((OpenKeys $r).Count -eq 0) -and ((Get-Prop (Get-Prop $r.Status 'recoveryCandidate') 'eligible') -eq $false)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-014-anomaly-starting-while-idle-is-detected-and-attributed-to-no-job' {
    $r = Invoke-Scenario 'idle-onset' @((Step $LkN $H), (Step $LkN $H), (Step $LkN (New-ScSample -Lost 19)), (Step $LkN (New-ScSample -Lost 19)))
    $on = OpenRec $r $kR19
    @{ Ok = ((Lines $r ('ANOMALY ' + [regex]::Escape($kR19))).Count -eq 1) -and ($r.Dirs.Count -eq 1) -and ((Events $r $r.Dirs[0] 'onset' $kR19).Count -eq 1) -and
            ((Get-Prop (Events $r $r.Dirs[0] 'onset' $kR19)[0] 'lock') -eq 'none') -and ((Get-Prop (Events $r $r.Dirs[0] 'onset' $kR19)[0] 'lockId') -eq '') -and
            $on -and ((Get-Prop $on 'onsetLock') -eq 'none') -and ((Get-Prop $on 'incident') -eq $r.Dirs[0])
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-015-anomaly-starting-while-locked-survives-unlock-until-verified-recovery' {
    $d19 = New-ScSample -St @{ 19 = 'Disconnected' }
    $r = Invoke-Scenario 'survives-unlock' @((Step $LkA $H), (Step $LkA $d19), (Step $LkN $d19), (Step $LkN $d19), (Step $LkN $H))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    $iRel = LineAt $r 'LOCK active -> none'; $iRec = LineAt $r ('RECOVERED ' + [regex]::Escape($kD19))
    @{ Ok = ($r.Dirs.Count -eq 1) -and ($iRel -ge 0) -and ($iRec -gt $iRel) -and ((Lines $r ('RECOVERED ' + [regex]::Escape($kD19))).Count -eq 1) -and
            ((Lines $r 'session ended').Count -eq 0) -and ((Get-Prop (Events $r $d 'onset' $kD19)[0] 'lockId') -eq $LkA.Id) -and
            ((Events $r $d 'lock').Count -ge 1) -and ((Get-Prop (Events $r $d 'lock')[0] 'to') -eq 'none') -and ((Events $r $d 'closed').Count -eq 1) -and ((OpenKeys $r).Count -eq 0)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-016-lock-reacquisition-keeps-incident-onset-baseline-and-original-owner' {
    $d19 = New-ScSample -St @{ 19 = 'Disconnected' }
    $r = Invoke-Scenario 'reacquire' @((Step $LkA $H), (Step $LkA $d19), (Step $LkN $d19), (Step $LkB $d19), (Step $LkB $d19))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }; $on = OpenRec $r $kD19
    @{ Ok = ($r.Dirs.Count -eq 1) -and ((Lines $r '\bRECOVERED\b').Count -eq 0) -and ((Lines $r '\] BASELINE adaptersUp=').Count -eq 1) -and $on -and
            ((Get-Prop $on 'onsetLockId') -eq $LkA.Id) -and ((Get-Prop $on 'incident') -eq $d) -and
            (@((Events $r $d 'lock') | Where-Object { (Get-Prop $_ 'lockId') -eq $LkB.Id }).Count -eq 1) -and ((Lines $r ('LOCK none -> active ' + [regex]::Escape($LkB.Id))).Count -eq 1)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-017-stale-unreadable-and-indeterminate-ownership-are-recorded-without-losing-the-incident' {
    $d19 = New-ScSample -St @{ 19 = 'Disconnected' }
    $r = Invoke-Scenario 'lock-unknown' @((Step $LkA $H), (Step $LkA $d19), (Step $LkS $d19), (Step $LkU $d19), (Step $LkI $d19), (Step $LkN $d19))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    $to = @((Events $r $d 'lock') | ForEach-Object { Get-Prop $_ 'to' })
    @{ Ok = ($r.Dirs.Count -eq 1) -and ((Lines $r '\bRECOVERED\b').Count -eq 0) -and (($to -join ',') -eq 'stale,unreadable,indeterminate,none') -and
            ((Lines $r 'LOCK active -> stale').Count -eq 1) -and ((Lines $r 'LOCK stale -> unreadable').Count -eq 1) -and ((Lines $r 'LOCK unreadable -> indeterminate').Count -eq 1) -and
            ((OpenKeys $r) -contains $kD19) -and ($r.Calls -eq 6)
       Why = Why $r } }

# Regression fixture: the sanitized occurrence of 2026-12-18 (#561 comment 7836840036, #566 comment 7836840591; run 50191867057).
# 05:32:18 route + IPv4 lost and ifIndex 9 Disabled; 05:32:23 Disconnected (the old observer logged RECOVERED for "Disabled");
# 05:32:29 Disconnected; 05:32:34 Disabled again, all while one snapshot was collected; 05:33:07 route/IP back; 06:24:13 no
# lock file, adapters enabled, no network connection.  UNVERIFIED (not measured in the occurrence): the status at 05:33:07
# (taken as Up) and every connectivity value (LocalNetwork after 05:33:07, both adapters at 06:24:13).
tc_scenario 'TEST-HILNETMON-018-disabled-disconnected-disabled-keeps-one-anomaly-identity-without-false-recovery' {
    $r = Invoke-Scenario 'occurrence-20261218' -Hold 3 -Steps @(
        (Step $LkA $H),
        (Step $LkA (New-ScSample -St @{ 9 = 'Disabled' })),
        (Step $LkA (New-ScSample -St @{ 9 = 'Disconnected' })),
        (Step $LkA (New-ScSample -St @{ 9 = 'Disconnected' })),
        (Step $LkA (New-ScSample -St @{ 9 = 'Disabled' })),
        (Step $LkA (New-ScSample -Cn @{ 9 = 'LocalNetwork' })),
        (Step $LkN (New-ScSample -Cn @{ 9 = 'LocalNetwork'; 19 = 'LocalNetwork' })))
    $d1 = if ($r.Dirs.Count -ge 1) { $r.Dirs[0] } else { '' }
    $onset1 = @((Events $r $d1 'onset') | ForEach-Object { Get-Prop $_ 'key' } | Sort-Object)
    $tr = @((Events $r $d1 'transition' $kD9) | ForEach-Object { '{0}>{1}' -f ((Get-Prop $_ 'from') -replace '.*status=(\S+).*', '$1'), ((Get-Prop $_ 'to') -replace '.*status=(\S+).*', '$1') })
    $iRecD = LineAt $r ('RECOVERED ' + [regex]::Escape($kD9)); $iTrLast = -1; for ($i = 0; $i -lt $r.Log.Count; $i++) { if ($r.Log[$i] -match ('TRANSITION ' + [regex]::Escape($kD9))) { $iTrLast = $i } }
    @{ Ok = ((Lines $r ('ANOMALY ' + [regex]::Escape($kD9))).Count -eq 1) -and (($tr -join ',') -eq 'Disabled>Disconnected,Disconnected>Disabled') -and
            ((Lines $r ('RECOVERED ' + [regex]::Escape($kD9))).Count -eq 1) -and ($iRecD -gt $iTrLast) -and
            (($onset1 -join ',') -eq (@($kD9, $kC9, $kI9, $kR9) | Sort-Object) -join ',') -and
            ((Lines $r ('RECOVERED ' + [regex]::Escape($kR9))).Count -eq 1) -and ((Lines $r ('RECOVERED ' + [regex]::Escape($kC9))).Count -eq 0) -and
            ((OpenKeys $r) -contains $kC9) -and ((OpenKeys $r) -contains $kM) -and ((Get-Prop (OpenRec $r $kC9) 'incident') -eq $d1) -and
            ((Events $r $d1 'closed').Count -eq 0) -and ($r.Dirs.Count -eq 2) -and ($r.Jobs.Count -eq 2) -and ((Get-Prop (OpenRec $r $kM) 'onsetLock') -eq 'none')
       Why = "transitions=[$($tr -join ',')] onset1=[$($onset1 -join ',')] " + (Why $r) } }

tc_scenario 'TEST-HILNETMON-019-unexpected-administrative-disablement-is-detected' {
    $r = Invoke-Scenario 'admin-disable' @((Step $LkA $H), (Step $LkA (New-ScSample -St @{ 7 = 'Disabled' })), (Step $LkA (New-ScSample -St @{ 7 = 'Disabled'; 19 = 'Disabled' })))
    $dis = Lines $r 'ANOMALY adapter-disabled\|\{GUID-7\}'; $down = Lines $r ('ANOMALY ' + [regex]::Escape($kD19))
    @{ Ok = ($dis.Count -eq 1) -and ($dis[0] -match 'admin=Down') -and ($down.Count -eq 1) -and ($down[0] -match 'admin=Down') -and ($down[0] -match 'status=Disabled')
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-020-connectivity-loss-with-enabled-up-adapters-and-unchanged-addresses-and-routes' {
    $r = Invoke-Scenario 'conn-loss' @((Step $LkA $H), (Step $LkA (New-ScSample -Cn @{ 9 = 'LocalNetwork' })), (Step $LkA (New-ScSample -Cn @{ 9 = 'LocalNetwork'; 19 = 'NoTraffic' })))
    @{ Ok = ((Lines $r ('ANOMALY ' + [regex]::Escape($kC9))).Count -eq 1) -and ((Lines $r ('ANOMALY ' + [regex]::Escape($kC19))).Count -eq 1) -and
            ((Lines $r ('ANOMALY ' + [regex]::Escape($kM))).Count -eq 1) -and ((Lines $r 'ANOMALY (route-lost|ipv4-lost|adapter-down|adapter-disabled)').Count -eq 0) -and
            ((Lines $r ('ANOMALY ' + [regex]::Escape($kC9)))[0] -match 'ipv4=LocalNetwork')
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-021-partial-adapter-recovery-keeps-the-incident-open' {
    $both = New-ScSample -St @{ 9 = 'Disconnected'; 19 = 'Disconnected' }; $one = New-ScSample -St @{ 19 = 'Disconnected' }
    $r = Invoke-Scenario 'partial' @((Step $LkA $H), (Step $LkA $both), (Step $LkA $one), (Step $LkA $one))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    @{ Ok = ($r.Dirs.Count -eq 1) -and ((Events $r $d 'recovered' $kD9).Count -eq 1) -and ((Events $r $d 'recovered' $kC9).Count -eq 1) -and
            ((Events $r $d 'recovered' $kD19).Count -eq 0) -and ((Events $r $d 'closed').Count -eq 0) -and ((OpenKeys $r) -contains $kD19) -and ((OpenKeys $r) -notcontains $kD9) -and
            ((Get-Prop (OpenRec $r $kD19) 'incident') -eq $d)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-022-complete-recovery-is-verified-against-the-failed-condition-not-link-route-or-another-adapter' {
    $r = Invoke-Scenario 'complete' @((Step $LkA $H), (Step $LkA (New-ScSample -St @{ 9 = 'Disconnected' })), (Step $LkA (New-ScSample -Cn @{ 9 = 'LocalNetwork' })),
                                      (Step $LkA (New-ScSample -Cn @{ 9 = 'LocalNetwork' })), (Step $LkA $H))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    $iLink = LineAt $r ('RECOVERED ' + [regex]::Escape($kD9)); $iConn = LineAt $r ('RECOVERED ' + [regex]::Escape($kC9)); $iClosed = LineAt $r ('INCIDENT ' + [regex]::Escape($d) + ' closed')
    @{ Ok = ($r.Dirs.Count -eq 1) -and ($iLink -ge 0) -and ($iConn -gt $iLink) -and ($iClosed -gt $iConn) -and ((Lines $r 'INCIDENT .* closed').Count -eq 1) -and
            ((Lines $r ('ANOMALY ' + [regex]::Escape($kM))).Count -eq 0) -and ((Events $r $d 'closed').Count -eq 1) -and ((OpenKeys $r).Count -eq 0) -and
            ((Events $r $d 'recovered' $kR9).Count -eq 1) -and ((Events $r $d 'recovered' $kC9).Count -eq 1)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-023-recovery-during-snapshot-is-attributed-and-snapshot-completion-does-not-end-tracking' {
    $both = New-ScSample -St @{ 9 = 'Disconnected' } -Lost 19; $nine = New-ScSample -St @{ 9 = 'Disconnected' }
    $r = Invoke-Scenario 'during-snapshot' -Hold 4 -Steps @((Step $LkA $H), (Step $LkA $both), (Step $LkA $nine), (Step $LkA $nine), (Step $LkA $nine), (Step $LkA $nine), (Step $LkA $nine), (Step $LkA $H))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    $iSaved = LineAt $r 'snapshot saved'; $iR19 = LineAt $r ('RECOVERED ' + [regex]::Escape($kR19)); $iD9 = LineAt $r ('RECOVERED ' + [regex]::Escape($kD9))
    @{ Ok = ($r.Dirs.Count -eq 1) -and ($iR19 -ge 0) -and ($iSaved -gt $iR19) -and ($iD9 -gt $iSaved) -and ((Events $r $d 'recovered' $kR19).Count -eq 1) -and
            ((Events $r $d 'recovered' $kD9).Count -eq 1) -and ((Events $r $d 'snapshot-completed').Count -eq 1) -and ((Events $r $d 'closed').Count -eq 1) -and ($r.Jobs.Count -eq 1)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-024-overlapping-anomalies-keep-their-own-incident-snapshot-and-recovery' {
    $x = New-ScSample -St @{ 19 = 'Disconnected' }; $xy = New-ScSample -St @{ 19 = 'Disconnected'; 9 = 'Disconnected' }
    $r = Invoke-Scenario 'overlap' -Hold 3 -Steps @((Step $LkA $H), (Step $LkA $x), (Step $LkA $xy), (Step $LkA $x), (Step $LkA $x), (Step $LkA $x), (Step $LkA $H))
    $dX = if ($r.Dirs.Count -eq 2) { $r.Dirs[0] } else { '' }; $dY = if ($r.Dirs.Count -eq 2) { $r.Dirs[1] } else { '' }
    $xHas9 = @($r.Life[$dX] | Where-Object { [string](Get-Prop $_ 'key') -match 'GUID-9' }).Count
    @{ Ok = ($r.Dirs.Count -eq 2) -and ((Events $r $dY 'onset' $kD9).Count -eq 1) -and ((Events $r $dY 'recovered' $kD9).Count -eq 1) -and ($xHas9 -eq 0) -and
            ((Events $r $dY 'snapshot-queued').Count -eq 1) -and ((Events $r $dY 'snapshot-started').Count -eq 1) -and ((Events $r $dX 'snapshot-started').Count -eq 1) -and
            ((Events $r $dX 'recovered' $kD19).Count -eq 1) -and ($r.Jobs.Count -eq 2) -and (@($r.Jobs | Where-Object { $_.Dir -match [regex]::Escape($dY) }).Count -eq 1)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-025-missing-or-inconclusive-connectivity-neither-opens-nor-closes-a-connectivity-anomaly' {
    $r = Invoke-Scenario 'conn-unknown' @((Step $LkA $H), (Step $LkA (New-ScSample -ConnError 'simulated profile query failure')), (Step $LkA (New-ScSample -Cn @{ 9 = 'LocalNetwork' })),
                                          (Step $LkA (New-ScSample -ConnError 'simulated profile query failure')), (Step $LkA (New-ScSample -Cn @{ 9 = 'none' })), (Step $LkA $H))
    @{ Ok = ((Lines $r 'CONNECTIVITY unmeasured').Count -ge 1) -and ((Lines $r ('ANOMALY ' + [regex]::Escape($kC9))).Count -eq 1) -and
            ((Lines $r ('RECOVERED ' + [regex]::Escape($kC9))).Count -eq 1) -and ((LineAt $r ('RECOVERED ' + [regex]::Escape($kC9))) -gt (LineAt $r 'ANOMALY ')) -and
            ((Lines $r 'ANOMALY (connectivity-lost\|\{GUID-19\}|management-lost)').Count -eq 0) -and ((OpenKeys $r).Count -eq 0) -and
            ((Get-Prop $r.Status 'connectivityMeasured') -eq $true)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-026-baseline-controls-disconnected-quiesced-and-unverified-management-are-not-false-failures' {
    $q = New-ScSample -St @{ 5 = 'Disabled' }
    $r = Invoke-Scenario 'controls' @((Step $LkN $q), (Step $LkA $q), (Step $LkA $q), (Step $LkN $q))
    $b = Lines $r '\] BASELINE adaptersUp='
    $ln = New-ScSample -Cn @{ 9 = 'LocalNetwork'; 19 = 'LocalNetwork' }
    $u = Invoke-Scenario 'unhealthy-baseline' @((Step $LkN $ln), (Step $LkN $ln), (Step $LkN $H), (Step $LkN $ln))
    $ub = Lines $u '\] BASELINE adaptersUp='
    @{ Ok = ((Lines $r '\bANOMALY\b').Count -eq 0) -and ($b.Count -eq 1) -and ($b[0] -match 'disabled=\[5\]') -and ($b[0] -match 'enabledNotUp=\[7\]') -and ($b[0] -match 'management=ok') -and
            ($ub.Count -eq 1) -and ($ub[0] -match 'management=unverified') -and ((Lines $u 'BASELINE extended').Count -ge 1) -and
            ((Lines $u ('ANOMALY ' + [regex]::Escape($kM))).Count -eq 1) -and ((LineAt $u ('ANOMALY ' + [regex]::Escape($kM))) -gt (LineAt $u 'BASELINE extended'))
       Why = (Why $r) + ' || ' + (Why $u) } }

tc_scenario 'TEST-HILNETMON-027-recovery-candidate-only-with-persistent-management-outage-and-confirmed-lock-absence' {
    $ln = New-ScSample -Cn @{ 9 = 'LocalNetwork'; 19 = 'LocalNetwork' }
    $r = Invoke-Scenario 'candidate' @((Step $LkN $H), (Step $LkN $ln), (Step $LkA $ln), (Step $LkN $ln), (Step $LkS $ln), (Step $LkI $ln), (Step $LkU $ln), (Step $LkN $ln))
    $p = Invoke-Scenario 'candidate-persist' -Candidate 3600 @((Step $LkN $H), (Step $LkN $ln), (Step $LkN $ln))
    $dM = Get-Prop (OpenRec $r $kM) 'incident'
    $rc = Get-Prop $r.Status 'recoveryCandidate'; $pc = Get-Prop $p.Status 'recoveryCandidate'
    $inv = Lines $r 'RECOVERY-CANDIDATE invalidated'
    @{ Ok = ((Lines $r 'RECOVERY-CANDIDATE eligible').Count -eq 3) -and ($inv.Count -eq 2) -and ($inv[0] -match 'lock active') -and ($inv[1] -match 'lock stale') -and
            ((Get-Prop $rc 'eligible') -eq $true) -and ([string](Get-Prop $rc 'why') -match 'observational') -and $dM -and ((Events $r $dM 'candidate').Count -eq 5) -and
            ((Get-Prop $pc 'eligible') -eq $false) -and ([string](Get-Prop $pc 'why') -match 'persist') -and ((Lines $p 'RECOVERY-CANDIDATE eligible').Count -eq 0)
       Why = (Why $r) + ' || ' + (Why $p) } }

tc_scenario 'TEST-HILNETMON-028-actual-sampling-gaps-are-recorded-also-in-open-incidents' {
    $l19 = New-ScSample -Lost 19
    $r = Invoke-Scenario 'gap' -GapTolerance 1 @((Step $LkN $H), (Step $LkN $l19), (Step $LkN $l19 -Delay 3), (Step $LkN $H))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    @{ Ok = ((Lines $r 'SAMPLING GAP').Count -ge 1) -and ([double](Get-Prop $r.Status 'maxSampleGapSeconds') -ge 2.5) -and ((Events $r $d 'gap').Count -ge 1)
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-030-retention-never-prunes-evidence-of-an-open-incident' {
    $d19 = New-ScSample -St @{ 19 = 'Disconnected' }; $d19d9 = New-ScSample -St @{ 19 = 'Disconnected'; 9 = 'Disconnected' }
    $r = Invoke-Scenario 'retention' -Keep 1 @((Step $LkA $H), (Step $LkA (New-ScSample -Lost 19)), (Step $LkA $H), (Step $LkA $d19), (Step $LkA $d19d9), (Step $LkA $d19d9), (Step $LkA $d19d9))
    $openInc = @(Get-Prop $r.Status 'openAnomalies' | Where-Object { $_ } | ForEach-Object { Get-Prop $_ 'incident' } | Sort-Object -Unique)
    @{ Ok = ($openInc.Count -eq 2) -and (@($openInc | Where-Object { $r.Dirs -notcontains $_ }).Count -eq 0) -and ($r.Jobs.Count -eq 3)
       Why = "open incidents=[$($openInc -join ',')] " + (Why $r) } }

# PR #572 CR-01: the open management anomaly survives missing observations, but only fresh consecutive samples that confirm the
# management loss with verified lock absence qualify the recovery candidate.  An unmeasured or failed sample, an excessive gap or
# a lock that is not verifiably absent makes it ineligible and restarts its persistence window; recovery starts a new window.
# Persistence 2 s; a 3 s sample delay passes it (gap tolerance 30 s: no gap here).
tc_scenario 'TEST-HILNETMON-031-recovery-candidate-needs-consecutive-confirmed-outage-samples-and-restarts-after-missing-observations' {
    $ln = New-ScSample -Cn @{ 9 = 'LocalNetwork'; 19 = 'LocalNetwork' }; $un = New-ScSample -ConnError 'simulated profile query failure'
    $r = Invoke-Scenario 'candidate-window' -Candidate 2 @(
        (Step $LkN $H),                 # 1 baseline
        (Step $LkN $ln),                # 2 confirmed loss: window starts
        (Step $LkN $un -Delay 3),       # 3 unmeasured past the threshold: not eligible, window reset
        (Step $LkN $ln),                # 4 confirmed again: new window
        (Step $LkN $ln -Delay 3),       # 5 eligible
        (Step $LkN $un),                # 6 unmeasured: invalidated
        (Step $LkN $ln),                # 7 new window
        (Step $LkN $ln -Delay 3),       # 8 eligible
        (Step $LkN 'THROW'),            # 9 whole sample failed: invalidated
        (Step $LkN $ln),                # 10 new window
        (Step $LkN $ln -Delay 3),       # 11 eligible
        (Step $LkA $ln),                # 12 lock reacquired: invalidated
        (Step $LkN $ln),                # 13 lock absent again: new window
        (Step $LkN $H),                 # 14 recovered: management incident closed
        (Step $LkN $ln),                # 15 new outage: new incident, new window, not eligible yet
        (Step $LkN $ln -Delay 3))       # 16 eligible
    $cl = @((Lines $r 'RECOVERY-CANDIDATE') | ForEach-Object { if ($_ -match 'RECOVERY-CANDIDATE (\w+): (.*)$') { "$($Matches[1])" } })
    $inv = Lines $r 'RECOVERY-CANDIDATE invalidated'
    # Step 14 logs no 'cleared': the candidate is already ineligible since step 12.
    @{ Ok = (($cl -join ',') -eq 'eligible,invalidated,eligible,invalidated,eligible,invalidated,eligible') -and
            ($inv.Count -eq 3) -and ($inv[0] -match 'not confirmed') -and ($inv[1] -match 'sample failed') -and ($inv[2] -match 'lock active') -and
            ((Lines $r ('ANOMALY ' + [regex]::Escape($kM))).Count -eq 2) -and ((Lines $r ('RECOVERED ' + [regex]::Escape($kM))).Count -eq 1) -and
            ((LineAt $r ('RECOVERED ' + [regex]::Escape($kM))) -gt (LineAt $r 'RECOVERY-CANDIDATE invalidated: lock active'))
       Why = "candidate=[$($cl -join ',')] " + (Why $r) } }

tc_scenario 'TEST-HILNETMON-046-collector-start-time-is-not-outage-persistence' {
    $fixtureStart = (Get-Command Start-HilNetSnapshotJob).ScriptBlock
    function Start-HilNetSnapshotJob {
        param($Script, $Arguments)
        Start-Sleep -Milliseconds 1200
        & $fixtureStart $Script $Arguments
    }
    $r = Invoke-Scenario 'slow-start' -Candidate 1 @((Step $LkN $H), (Step $LkN (New-ScSample -Cn @{9='NoTraffic';19='NoTraffic'})), (Step $LkN $H))
    @{ Ok = (Lines $r 'RECOVERY-CANDIDATE eligible').Count -eq 0 -and $r.Jobs.Count -eq 1
       Why = Why $r } }

tc_scenario 'TEST-HILNETMON-031b-an-excessive-sampling-gap-invalidates-the-recovery-candidate' {
    $ln = New-ScSample -Cn @{ 9 = 'LocalNetwork'; 19 = 'LocalNetwork' }
    $r = Invoke-Scenario 'candidate-gap' -Candidate 0 -GapTolerance 1 @((Step $LkN $H), (Step $LkN $ln), (Step $LkN $ln), (Step $LkN $ln -Delay 3), (Step $LkN $ln))
    $cl = @((Lines $r 'RECOVERY-CANDIDATE') | ForEach-Object { if ($_ -match 'RECOVERY-CANDIDATE (\w+): ') { $Matches[1] } })
    $inv = Lines $r 'RECOVERY-CANDIDATE invalidated'
    @{ Ok = (($cl -join ',') -eq 'eligible,invalidated,eligible') -and ($inv.Count -eq 1) -and ($inv[0] -match 'sampling gap') -and ((Lines $r '\bRECOVERED\b').Count -eq 0)
       Why = "candidate=[$($cl -join ',')] " + (Why $r) } }

# PR #572 CR-03: failed route, address, adapter or service queries neither open nor close anomalies nor extend the baseline;
# independent signals that were measured are still assessed.
tc_scenario 'TEST-HILNETMON-034-failed-measurements-create-no-false-anomaly-recovery-or-baseline-change' {
    $r = Invoke-Scenario 'measure-fail' @(
        (Step $LkA $H),                                                                        # 1 baseline
        (Step $LkA (New-ScSample -Fail 'defaultRoutes', 'ipv4', 'adapters' -Svc 'Stopped')),    # 2 queries failed; service Stopped is measured
        (Step $LkA (New-ScSample -Lost 19 -Svc 'Stopped')),                                    # 3 route/address of 19 really lost
        (Step $LkA (New-ScSample -Fail 'defaultRoutes', 'ipv4', 'adapters', 'filterService')),  # 4 failed again: nothing recovers
        (Step $LkA (New-ScSample -Lost 19 -Fail 'filterService')),                             # 5 service unmeasured: service stays open
        (Step $LkA $H))                                                                        # 6 everything measured and back
    $an = @((Lines $r '\bANOMALY\b') | ForEach-Object { if ($_ -match 'ANOMALY (\S+) ') { $Matches[1] } })
    $iSvcRec = LineAt $r 'RECOVERED service\|IntelAvbFilter'; $iR19 = LineAt $r ('RECOVERED ' + [regex]::Escape($kR19))
    @{ Ok = ((@($an | Sort-Object) -join ',') -eq (@('service|IntelAvbFilter', $kR19, 'ipv4-lost|{GUID-19}|198.51.100.19') | Sort-Object) -join ',') -and
            ((Lines $r '\bRECOVERED\b').Count -eq 3) -and ($iSvcRec -ge 0) -and ($iR19 -ge 0) -and
            ((Lines $r 'BASELINE extended').Count -eq 0) -and ((Lines $r 'UNMEASURED').Count -ge 1) -and ((OpenKeys $r).Count -eq 0)
       Why = "anomalies=[$($an -join ',')] " + (Why $r) } }

# PR #572 CR-03 identity: a sample without adapter inventory resolves interfaces only by ifIndex.  Its observations must not be
# compared as different interfaces with later GUID-resolved ones, and must not extend the baseline (identity unverified).
tc_scenario 'TEST-HILNETMON-035-unmeasured-adapter-identity-creates-no-false-incident-or-unverified-baseline' {
    $kI19 = 'ipv4-lost|{GUID-19}|198.51.100.19'
    $r = Invoke-Scenario 'identity' @(
        (Step $LkA (New-ScSample -Fail 'adapters' -Lost 19)),   # 1 baseline without inventory: route/address of 9 only
        (Step $LkA (New-ScSample -Fail 'adapters')),            # 2 route/address of 19 appear, identity still unmeasured
        (Step $LkA $H),                                         # 3 identical healthy observations, now with GUIDs
        (Step $LkA (New-ScSample -Lost 19)),                    # 4 genuine loss on 19
        (Step $LkA (New-ScSample -Lost 19 -Fail 'adapters')),   # 5 identity unmeasured during the loss: no change
        (Step $LkA $H))                                         # 6 genuine recovery
    $an = @((Lines $r '\bANOMALY\b') | ForEach-Object { if ($_ -match 'ANOMALY (\S+) ') { $Matches[1] } })
    $early = @((Lines $r 'BASELINE extended') | Where-Object { $_ -match '(route|ipv4|connectivity) ifIndex' -and $_ -notmatch 'adapters measured' })
    @{ Ok = ((@($an | Sort-Object) -join ',') -eq (@($kR19, $kI19) | Sort-Object) -join ',') -and ($r.Dirs.Count -eq 1) -and
            ((Lines $r '\bRECOVERED\b').Count -eq 2) -and ($early.Count -eq 0) -and ((OpenKeys $r).Count -eq 0)
       Why = "anomalies=[$($an -join ',')] early-baseline=[$($early -join ' | ')] " + (Why $r) } }

# Logging stall (run 50303596433: the observer stopped for 1674 s inside a log write).  A destination that blocks is
# simulated: a console writer that waits on a gate, and an observer.log held open exclusively.
Add-Type -TypeDefinition @'
using System; using System.IO; using System.Text; using System.Threading;
public class HilBlockingWriter : TextWriter {
    public static ManualResetEventSlim Gate = new ManualResetEventSlim(false);
    public static int Blocked = 0;
    static Timer t;
    public static void ReleaseAfter(int ms) { t = new Timer(_ => Gate.Set(), null, ms, -1); }
    public override Encoding Encoding { get { return Encoding.UTF8; } }
    public override void Write(char value) { Interlocked.Increment(ref Blocked); Gate.Wait(); }
    public override void Write(string value) { Interlocked.Increment(ref Blocked); Gate.Wait(); }
    public override void WriteLine(string value) { Interlocked.Increment(ref Blocked); Gate.Wait(); }
}
'@
function Lock-ScLog([string]$Path) {   # exclusive handle on observer.log (retried while the observer itself appends)
    for ($i = 0; $i -lt 40; $i++) { try { return [IO.File]::Open($Path, 'OpenOrCreate', 'ReadWrite', 'None') } catch { Start-Sleep -Milliseconds 50 } }
    throw "could not lock $Path" }
function LineUtc([string]$Line) { if ($Line -match '^\[([^\]]+)\]') { return [datetime]::Parse($Matches[1], $null, [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } return $null }
$LnM = New-ScSample -Cn @{ 9 = 'NoTraffic'; 19 = 'NoTraffic' }   # management outage: no interface with Internet

tc_scenario 'TEST-HILNETMON-036-stalled-console-sink-does-not-stop-sampling-or-delay-observation-time' {
    [HilBlockingWriter]::Gate.Reset(); [HilBlockingWriter]::Blocked = 0
    $orig = [Console]::Out; $t0 = [DateTime]::UtcNow
    [Console]::SetOut((New-Object HilBlockingWriter)); [HilBlockingWriter]::ReleaseAfter(4000)
    try {
        $r = Invoke-Scenario 'console-stall' -Console @(
            (Step $LkA $H), (Step $LkA (New-ScSample -Lost 19)), (Step $LkA (New-ScSample -Lost 19)), (Step $LkA $H), (Step $LkA $H), (Step $LkA $H))
    } finally { [HilBlockingWriter]::Gate.Set(); [Console]::SetOut($orig) }
    $late = @($script:scSampleAt | Where-Object { ($_ - $t0).TotalSeconds -gt 2 })
    $an = Lines $r ('ANOMALY ' + [regex]::Escape($kR19)); $rec = Lines $r ('RECOVERED ' + [regex]::Escape($kR19))
    $lateLine = @(@($an) + @($rec) | Where-Object { ((LineUtc $_) - $t0).TotalSeconds -gt 2 })
    $d = if ($r.Dirs.Count) { $r.Dirs[0] } else { '' }
    @{ Ok = ([HilBlockingWriter]::Blocked -gt 0) -and ($script:scSampleAt.Count -eq 6) -and ($late.Count -eq 0) -and ($an.Count -eq 1) -and ($rec.Count -eq 1) -and
            ($lateLine.Count -eq 0) -and ((Events $r $d 'onset').Count -ge 1) -and ((Events $r $d 'recovered').Count -ge 1)
       Why = "blocked=$([HilBlockingWriter]::Blocked) samples=$($script:scSampleAt.Count) late=$($late.Count) lateLines=$($lateLine.Count) " + (Why $r) } }

tc_scenario 'TEST-HILNETMON-037-stalled-log-file-loses-no-evidence-keeps-observation-time-and-invalidates-candidate' {
    $script:scFh = $null
    $hook = { param($c) $p = Join-Path $script:OutDir 'observer.log'
        if ($c -eq 2) { $script:scFh = Lock-ScLog $p; $script:scLockedAt = [DateTime]::UtcNow }
        if ($c -eq 5 -and $script:scFh) { $script:scFh.Dispose(); $script:scFh = $null; $script:scUnlockedAt = [DateTime]::UtcNow } }
    try {
        $r = Invoke-Scenario 'file-stall' -Candidate 0 -LogStall 1 -OnCycle $hook @(
            (Step $LkN $H), (Step $LkN $LnM), (Step $LkN $LnM -Delay 2), (Step $LkN $LnM), (Step $LkN $LnM -Delay 1), (Step $LkN $H))
    } finally { if ($script:scFh) { $script:scFh.Dispose(); $script:scFh = $null } }
    $cl = @((Lines $r 'RECOVERY-CANDIDATE') | ForEach-Object { if ($_ -match 'RECOVERY-CANDIDATE (\w+): ') { $Matches[1] } })
    $inv = Lines $r 'RECOVERY-CANDIDATE invalidated'
    $mg = Lines $r ('ANOMALY ' + [regex]::Escape($kM)); $pers = Lines $r '\[persisted '
    $d = if ($r.Dirs.Count) { $r.Dirs[0] } else { '' }
    $onset = Events $r $d 'onset' $kM
    $delayed = @($onset | Where-Object { (Get-Prop $_ 'persistedUtc') -and ([datetime](Get-Prop $_ 'persistedUtc') - [datetime](Get-Prop $_ 'utc')).TotalSeconds -ge 1 })
    @{ Ok = ($script:scSampleAt.Count -eq 6) -and ($mg.Count -eq 1) -and ((LineUtc $mg[0]) -lt $script:scUnlockedAt) -and ($pers.Count -ge 1) -and
            ($onset.Count -eq 1) -and ($delayed.Count -eq 1) -and (($cl -join ',') -eq 'eligible,invalidated,eligible,cleared') -and
            ($inv.Count -eq 1) -and ($inv[0] -match 'sink stalled') -and ([int](Get-Prop $r.Status 'logDropped') -eq 0) -and ((Lines $r 'observer stopped').Count -eq 1)
       Why = "candidate=[$($cl -join ',')] onset=$($onset.Count) delayed=$($delayed.Count) persisted=$($pers.Count) onsetRecords=$(@($onset) | ConvertTo-Json -Compress -Depth 4) " + (Why $r) } }

function Get-OverflowReports($Result) {
    return ,(Lines $Result '^\[[^\]]+\] EVIDENCE INCOMPLETE(?: at stop)?:')
}

# #562: the refusal can follow the last overflow report (CI job 155858651315).
tc_scenario 'TEST-HILNETMON-049-refusals-do-not-count-as-overflow-reports' {
    $normal = '[2026-12-19T17:18:39.7884429Z] EVIDENCE INCOMPLETE: 10 log/lifecycle record(s) not persisted'
    $stop = '[2026-12-19T17:18:39.9105861Z] EVIDENCE INCOMPLETE at stop: 1 log/lifecycle record(s) not persisted'
    $refusal = '[2026-12-19T17:18:39.8463041Z] RECOVERY-EVALUATION refused: incident example, evidence incomplete: dropped=10 writeFailures=0'
    $reports = Get-OverflowReports @{ Log = @($normal, $refusal, $stop) }
    @{ Ok = ($reports.Count -eq 2) -and ($reports[0] -eq $normal) -and ($reports[1] -eq $stop)
       Why = "Expected only normal and shutdown reports, found $($reports.Count)" }
}

tc_scenario 'TEST-HILNETMON-038-log-queue-overflow-is-reported-as-incomplete-evidence-and-sampling-continues' {
    $script:scFh = $null
    $hook = { param($c) $p = Join-Path $script:OutDir 'observer.log'
        if ($c -eq 2) { $script:scFh = Lock-ScLog $p }
        if ($c -eq 6 -and $script:scFh) { $script:scFh.Dispose(); $script:scFh = $null } }
    try {
        $r = Invoke-Scenario 'overflow' -Candidate 0 -LogQueue 6 -OnCycle $hook @(
            (Step $LkN $H), (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkN $LnM -Delay 1), (Step $LkN $LnM), (Step $LkN $H))
    } finally { if ($script:scFh) { $script:scFh.Dispose(); $script:scFh = $null } }
    $inc = Get-OverflowReports $r; $dropped = [int](Get-Prop $r.Status 'logDropped')
    $ev = @(foreach ($x in $r.Dirs) { (Events $r $x 'evidence-incomplete') | ForEach-Object { $_ } })   # the events, not one array per dir
    # Every dropped record is reported in observer.log: the last report's total equals the final status (also records lost
    # in the last cycles, which are reported at stop; 'observer stopped' itself may be among them).
    $lastTotal = if ($inc.Count -and $inc[$inc.Count - 1] -match 'total: (\d+) dropped') { [int]$Matches[1] } else { -1 }
    @{ Ok = ($script:scSampleAt.Count -eq 8) -and ($dropped -gt 0) -and ($inc.Count -ge 1) -and ($ev.Count -ge 1) -and ($lastTotal -eq $dropped)
       Why = "dropped=$dropped incomplete=$($inc.Count) lastTotal=$lastTotal events=$($ev.Count) " + (Why $r) } }

# #562 authorized automatic dispatch. Delays allow the existing asynchronous evidence writer to drain.
# Verifies: #562. No mode or operator input is required. The fixture intercepts
# only the process launcher, after the normal loop has checked all dispatch conditions.
tc_scenario 'TEST-HILNETMON-047-standard-startup-dispatches-without-a-mode-switch' {
    $params = (Get-Command $Observer).Parameters
    $r = Invoke-Scenario 'standard' -OnCycle { Start-Sleep -Milliseconds 400 } -Steps @(
        (Step $LkN $H), (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkN $LnM))
    @{ Ok = $r.Status.recoveryEnabled -and $r.Evaluations.Count -eq 1 -and $r.Evaluations[0].Execute -and
            -not $params.ContainsKey('EnableRecovery') -and -not $params.ContainsKey('Passive') -and
            (Lines $r 'RECOVERY-EVALUATION started: .*persistent management outage.*lock absence').Count -eq 1
       Why = "enabled=$($r.Status.recoveryEnabled) dispatches=$($r.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-054-transport-loss-despite-Internet-default-once-and-revision' {
    $ok = New-ScSample
    $ok.management = @{reachable=$true}
    $down = New-ScSample
    $down.management = @{reachable=$false}
    $r = Invoke-Scenario 'transport' -OnCycle { Start-Sleep -Milliseconds 400 } -Steps (@((Step $LkN $ok)) + @((Step $LkN $down))*6)
    @{ Ok = $r.Evaluations.Count -eq 1 -and $r.Evaluations[0].Execute -and $r.Status.runtime.watch -match '^[A-F0-9]{64}$'
       Why = "dispatches=$($r.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-055-cold-unverified-then-healthy' {
    $cold = New-ScSample
    $cold.management = @{reachable=$false}
    $ok = New-ScSample
    $ok.management = @{reachable=$true}
    $a = Get-HilNetAssessment $cold $cold
    $b = Update-HilNetBaseline $cold $ok @()
    $ok.ipv4 = @()
    $other = Update-HilNetBaseline $cold $ok @('ipv4-lost|{GUID-9}|192.0.2.9')
    @{ Ok = -not $a.Anomalies.Contains('management-lost|host') -and $b.Baseline.management.reachable -and
        $other.Baseline.management.reachable -and $other.Baseline.ipv4.Count -eq $cold.ipv4.Count
       Why = 'cold outage cannot supply its own health evidence' } }

tc_scenario 'TEST-HILNETMON-056-restart-cooldown-persists-and-observes' {
    $root = Join-Path $Tmp 'sc-restart'
    [void][IO.Directory]::CreateDirectory($root)
    $ok = New-ScSample
    $ok.utc = (Get-HilUtc)
    $ok.management = @{reachable=$true}
    $down = New-ScSample -Cn @{9='NoTraffic';19='NoTraffic'}
    $down.management = @{reachable=$false}
    $state = @{host=$env:COMPUTERNAME; baseline=$ok; startedUtc=$ok.utc; updatedUtc=$ok.utc; phase='cooldown'
        sequence=3; used=@([guid]::NewGuid().ToString()); incident='20261218T182953316Z-1'}
    $state | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $root 'recovery-state.json') -Encoding UTF8
    $r = Invoke-Scenario 'restart' -OnCycle { Start-Sleep -Milliseconds 350 } -Steps (@((Step $LkN $down))*6)
    @{ Ok = $r.Calls -eq 6 -and $r.Evaluations.Count -eq 0 -and (OpenKeys $r) -contains 'management-lost|host' -and
        (Lines $r 'BASELINE extended: .*route').Count -eq 0
       Why = "calls=$($r.Calls) evaluations=$($r.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-057-reassess-after-settled-failure' {
    $hook = { Start-Sleep -Milliseconds 350
        if ($script:scEvaluation -and $script:scEvaluations.Count -eq 1 -and -not $script:scEvaluation.HasExited) {
            $launch = $script:scEvaluations[-1]
            $dir = Join-Path $launch.OutDir "incidents\$($launch.Incident)"
            @{ incident=$launch.Incident; pid=123; decision='ESCALATED'; why='management unavailable'; phase='ATTEMPTED'
               attempted=$true; reassessUtc=(Get-HilUtc) } | ConvertTo-Json | Set-Content (Join-Path $dir 'recovery-evaluation.json')
            $script:scEvaluation.HasExited = $true
            $script:scEvaluation.ExitCode = 2
        }
    }
    $r = Invoke-Scenario 'reassess' -OnCycle $hook -Steps (@((Step $LkN $H)) + @((Step $LkN $LnM))*10)
    @{ Ok = $r.Evaluations.Count -eq 2 -and $r.Evaluations[1].Execute
       Why = "dispatches=$($r.Evaluations.Count)" } }

# #562/#589: the 22 Dec refusal had zero drops, one older write failure.
tc_scenario 'TEST-HILNETMON-058-historical-write-failure-multiple-refusals-then-recovery' {
    $script:recheckClock = [datetime]::UtcNow
    function Get-HilReassessmentUtc { $script:recheckClock }
    $hook = { param($c)
        $script:recheckClock = $script:recheckClock.AddSeconds(35)
        if ($c -eq 1) { Add-HilNetLifecycle (Join-Path $script:OutDir 'missing-old-folder') @{utc=(Get-HilUtc);event='closed'} }
        if ($script:scEvaluations.Count) { $script:scFailEvaluation = $false }
        if ($script:scEvaluation -and -not $script:scEvaluation.HasExited) {
            $launch = $script:scEvaluations[-1]
            $dir = Join-Path $launch.OutDir "incidents\$($launch.Incident)"
            $ok = $script:scEvaluations.Count -eq 4
            @{ incident=$launch.Incident; pid=123; decision=$(if ($ok) {'RECOVERED'} else {'REFUSED'})
               why='fixture'; attempted=$ok } | ConvertTo-Json | Set-Content (Join-Path $dir 'recovery-evaluation.json')
            $script:scEvaluation.ExitCode = if ($ok) {0} else {3}
            $script:scEvaluation.HasExited = $true
        }
        Start-Sleep -Milliseconds 300
    }
    $r = Invoke-Scenario 'historical' -FailEvaluation -OnCycle $hook -Steps (@((Step $LkN $H)) + @((Step $LkN $LnM))*24 + @((Step $LkN $H)))
    $ticks = Events $r $r.Dirs[0] 'recovery-reassessment'
    @{ Ok = $r.Status.logWriteFailures -eq 1 -and $r.Status.logDropped -eq 0 -and
        $r.Evaluations.Count -ge 4 -and $r.Evaluations[3].Execute -and $ticks.Count -eq 6 -and
        ([datetime]$ticks[1].nextUtc - [datetime]$ticks[0].nextUtc).TotalSeconds -eq 140 -and
        -not @($ticks | Where-Object { -not $_.decision -or -not $_.nextUtc }).Count -and
        (Lines $r 'RECOVERY-EVALUATION completed: .*REFUSED').Count -ge 2 -and
        (Lines $r 'RECOVERY-EVALUATION completed: .*RECOVERED').Count -ge 1 -and
        (Lines $r 'EVIDENCE INCOMPLETE:').Count -ge 1
       Why = "failures=$($r.Status.logWriteFailures) launches=$($r.Evaluations.Count) ticks=$($ticks.Count)" } }

tc_scenario 'TEST-HILNETMON-059-refresh-current-loss-and-next-incident' {
    $script:recheckClock = [datetime]::UtcNow
    function Get-HilReassessmentUtc { $script:recheckClock }
    $hook = { param($c)
        $script:recheckClock = $script:recheckClock.AddSeconds(31)
        if ($c -eq 3) { Add-HilNetLifecycle (Join-Path $script:OutDir 'missing') @{utc=(Get-HilUtc);event='gap'} }
        if ($script:scEvaluation) { $script:scEvaluation.HasExited = $true }
        Start-Sleep -Milliseconds 350
    }
    $r = Invoke-Scenario 'refresh' -OnCycle $hook -Steps (@((Step $LkN $H)) + @((Step $LkN $LnM))*9 +
        @((Step $LkN $H)) + @((Step $LkN $LnM))*6)
    @{ Ok = $r.Status.logWriteFailures -eq 1 -and $r.Jobs.Count -ge 3 -and $r.Dirs.Count -eq 2 -and
        $r.Evaluations.Count -ge 2 -and $r.Evaluations[0].Cycle -gt 4 -and
        $r.Evaluations[0].Incident -ne $r.Evaluations[-1].Incident
       Why = "launches=$($r.Evaluations.Count) captures=$($r.Jobs.Count) failures=$($r.Status.logWriteFailures)" } }

tc_scenario 'TEST-HILNETMON-060-configured-interval-even-under-lock' {
    $script:recheckClock = [datetime]::UtcNow
    function Get-HilReassessmentUtc { $script:recheckClock }
    $default = (Get-Command $Observer).Parameters.ContainsKey('ReassessSeconds')
    $ReassessSeconds = 30
    $r = Invoke-Scenario 'ticks' -OnCycle { $script:recheckClock = $script:recheckClock.AddSeconds(15) } -Steps (
        @((Step $LkA $H)) + @((Step $LkA $LnM))*7)
    $ticks = Events $r $r.Dirs[0] 'recovery-reassessment'
    @{ Ok = $default -and $r.Evaluations.Count -eq 0 -and $ticks.Count -eq 4 -and
        ([datetime]$ticks[1].nextUtc - [datetime]$ticks[0].nextUtc).TotalSeconds -eq 30 -and $ticks[0].decision -match 'lock active'
       Why = "ticks=$($ticks.Count) launched=$($r.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-061-retention-preserves-queued-lifecycle' {
    $script:held = $null
    $hook = { param($c)
        if ($c -eq 3) { $script:held = Lock-ScLog (Join-Path $script:OutDir 'observer.log') }
        if ($c -eq 7) { $script:held.Dispose(); Start-Sleep -Milliseconds 400 }
    }
    try {
        $r = Invoke-Scenario 'queued-retention' -Keep 1 -OnCycle $hook -Steps @(
            (Step $LkA $H), (Step $LkA (New-ScSample -Lost 19)), (Step $LkA $H),
            (Step $LkA $LnM), (Step $LkA $LnM), (Step $LkA $LnM), (Step $LkA $LnM))
    } finally { if ($script:held) { $script:held.Dispose() } }
    @{ Ok = $r.Status.logWriteFailures -eq 0 -and $r.Dirs.Count -eq 2 -and (Events $r $r.Dirs[0] 'closed').Count -eq 1
       Why = "dirs=$($r.Dirs.Count) writeFailures=$($r.Status.logWriteFailures)" } }

tc_scenario 'TEST-HILNETMON-062-retention-preserves-verification' {
    $r = Invoke-Scenario 'verify-retention' -Keep 1 -Candidate 0 -OnCycle { Start-Sleep -Milliseconds 350 } -Steps (
        @((Step $LkN $H)) + @((Step $LkN $LnM))*5 + @((Step $LkN $H),(Step $LkN $H)) +
        @((Step $LkN (New-ScSample -Lost 19)))*3)
    @{ Ok = $r.Evaluations.Count -eq 1 -and $r.Dirs.Count -eq 2
       Why = "dirs=$($r.Dirs.Count) launches=$($r.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-048-observer-explains-lock-refusals' {
    $r = Invoke-Scenario 'lock-refusal' -Steps @((Step $LkN $H), (Step $LkA $LnM), (Step $LkI $LnM), (Step $LkN $H))
    $d = $r.Dirs[0]
    @{ Ok = $r.Evaluations.Count -eq 0 -and (Lines $r 'RECOVERY-EVALUATION refused: .*lock active').Count -eq 1 -and
            (Lines $r 'RECOVERY-EVALUATION refused: .*lock indeterminate').Count -eq 1 -and
            (Events $r $d 'recovery-evaluation-refused').Count -eq 2
       Why = "refusals=$((Lines $r 'RECOVERY-EVALUATION refused').Count)" } }

tc_scenario 'TEST-HILNETMON-040-eligible-incident-dispatches-physical-mode-once-after-snapshot-and-unlock' {
    $hook = { param($c) Start-Sleep -Milliseconds 350
        if ($script:scEvaluation -and $c -ge 7) { $script:scEvaluation.HasExited = $true } }
    $r = Invoke-Scenario 'autoeval' -Candidate 0 -Hold 2 -OnCycle $hook -Steps @(
        (Step $LkA $H), (Step $LkA $LnM), (Step $LkN $LnM), (Step $LkN $LnM),
        (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkA $LnM), (Step $LkN $LnM), (Step $LkN $LnM))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    $launch = if ($r.Evaluations.Count -eq 1) { $r.Evaluations[0] } else { $null }
    @{ Ok = ($r.Calls -eq 9) -and $launch -and ($launch.Incident -eq $d) -and ($launch.Cycle -ge 5) -and ($launch.Cycle -le 6) -and
            ($launch.OutDir -eq $script:OutDir) -and ($launch.LockPath -eq $script:LockPath) -and $launch.Execute -and
            ((Events $r $d 'recovery-evaluation-started').Count -eq 1) -and
            ((Events $r $d 'recovery-evaluation-completed').Count -eq 1) -and
            ((Get-Prop (Events $r $d 'recovery-evaluation-completed')[0] 'exitCode') -eq 3) -and
            ((Lines $r 'completed: .*REFUSED.*fixture target is no longer eligible').Count -eq 1)
       Why = "dispatch=$($r.Evaluations | ConvertTo-Json -Compress) " + (Why $r) } }

# #589 TC-NETREC-02/04: exit 3 alone never authorizes another dispatch.
function Invoke-BusyScenario([string]$Case) {
    $script:busyCase = $Case
    $hook = { param($c)
        Start-Sleep -Milliseconds 300
        if ($script:scEvaluation -and -not $script:scEvaluation.HasExited) {
            $launch = $script:scEvaluations[-1]
            $dir = Join-Path $launch.OutDir "incidents\$($launch.Incident)"
            $summary = @{ incident = $launch.Incident; pid = 123; decision = 'REFUSED'; why = 'status sharing violation'
                          phase = 'TRANSIENT_PRE_ACTION'; attempted = $false }
            if ($script:busyCase -eq 'attempt') { [IO.File]::WriteAllText((Join-Path $dir 'recovery-attempt.json'), '{}') }
            if ($script:busyCase -eq 'unsettled') { $summary.phase = 'UNSETTLED'; $summary.attempted = $true }
            $summary | ConvertTo-Json | Set-Content (Join-Path $dir 'recovery-evaluation.json') -Encoding UTF8
            $script:scEvaluation.HasExited = $true
        }
    }
    $late = if ($Case -eq 'locked') { $LkA } else { $LkN }
    Invoke-Scenario "busy-$Case" -OnCycle $hook -Steps (@((Step $LkN $H)) + @((Step $LkN $LnM)) * 5 + @((Step $late $LnM)) * 5)
}

tc_scenario 'TEST-HILNETMON-050-busy-before-action-permits-only-one-fresh-reevaluation' {
    $r = Invoke-BusyScenario 'retry'
    @{ Ok = $r.Evaluations.Count -eq 2 -and $r.Evaluations[1].Cycle -gt ($r.Evaluations[0].Cycle + 1) -and
            $r.Evaluations[1].Execute -and $r.Evaluations[0].Incident -eq $r.Evaluations[1].Incident -and
            (Lines $r 'reevaluation limit').Count -ge 1
       Why = "dispatches=$($r.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-051-no-reevaluation-after-marker-or-unsettled-operation' {
    $a = Invoke-BusyScenario 'attempt'
    $u = Invoke-BusyScenario 'unsettled'
    @{ Ok = $a.Evaluations.Count -eq 1 -and $u.Evaluations.Count -eq 1 -and
            (Lines $a 'recovery-attempt.json').Count -ge 1
       Why = "attempt=$($a.Evaluations.Count) unsettled=$($u.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-052-new-hil-owner-prevents-reevaluation' {
    $r = Invoke-BusyScenario 'locked'
    @{ Ok = $r.Evaluations.Count -eq 1 -and (Lines $r 'refused: .*lock active').Count -ge 1
       Why = "dispatches=$($r.Evaluations.Count)" } }

tc_scenario 'TEST-HILNETMON-041-no-autoevaluation-while-lock-is-unconfirmed-or-management-is-unmeasured' {
    $r = Invoke-Scenario 'autoeval-refuse' -Candidate 0 -OnCycle { param($c) Start-Sleep -Milliseconds 350 } -Steps @(
        (Step $LkN $H), (Step $LkA $LnM), (Step $LkU $LnM), (Step $LkI $LnM), (Step $LkS $LnM),
        (Step $LkN (New-ScSample -ConnError 'simulated query failure')), (Step $LkN $H))
    @{ Ok = ($r.Calls -eq 7) -and ($r.Evaluations.Count -eq 0); Why = Why $r } }

tc_scenario 'TEST-HILNETMON-042-autoevaluation-launch-failure-is-recorded-without-retry' {
    $r = Invoke-Scenario 'autoeval-launch-error' -Candidate 0 -FailEvaluation -OnCycle { param($c) Start-Sleep -Milliseconds 350 } -Steps @(
        (Step $LkN $H), (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkN $LnM),
        (Step $LkN $LnM), (Step $LkN $LnM))
    $d = if ($r.Dirs.Count -eq 1) { $r.Dirs[0] } else { '' }
    $ev = Events $r $d 'recovery-evaluation-launch-failed'
    @{ Ok = ($r.Calls -eq 6) -and ($r.Evaluations.Count -eq 1) -and ($ev.Count -eq 1) -and
            ((Get-Prop $ev[0] 'why') -match 'simulated evaluator launch failure')
       Why = "dispatch=$($r.Evaluations | ConvertTo-Json -Compress) " + (Why $r) } }

# Snapshot completion itself enqueues lifecycle records. A successful publication after draining
# those records must suffice for dispatch on the very next qualifying sample.
tc_scenario 'TEST-HILNETMON-044-drained-snapshot-does-not-need-another-idle-publication' {
    $script:heldLog = $null
    $hook = { param($c)
        if ($c -eq 3) { $script:heldLog = Lock-ScLog (Join-Path $script:OutDir 'observer.log') }
        if ($c -eq 4) { $script:heldLog.Dispose() }
        Start-Sleep -Milliseconds 500 }
    try {
        $r = Invoke-Scenario 'drained-snapshot' -Candidate 0 -Hold 1 -OnCycle $hook -Steps @(
            (Step $LkN $H), (Step $LkN $LnM), (Step $LkN $LnM), (Step $LkN $LnM))
    } finally { if ($script:heldLog) { $script:heldLog.Dispose() } }
    @{ Ok = ($r.Evaluations.Count -eq 1) -and $r.Evaluations[0].Cycle -eq 4 -and $r.Status.recoveryEnabled
       Why = Why $r } }

# #562: the persisted status must describe persistence at publication, not records already drained.
tc_scenario 'TEST-HILNETMON-043-published-final-status-reports-drained-log-queue' {
    $r = Invoke-Scenario 'published-queue' -Steps @((Step $LkN $H), (Step $LkN $LnM), (Step $LkN $LnM))
    @{ Ok = ([int](Get-Prop $r.Status 'logQueue') -eq 0) -and ([int](Get-Prop $r.Status 'logDropped') -eq 0) -and
            ((Lines $r 'observer stopped').Count -eq 1)
       Why = Why $r } }

Get-Job | Remove-Job -Force -ErrorAction SilentlyContinue
Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-HILNETMON: observer contract violated" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-HILNETMON: observer and recovery dispatch checks" -ForegroundColor Green
exit 0
