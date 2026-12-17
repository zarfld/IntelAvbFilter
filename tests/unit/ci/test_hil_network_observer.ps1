# test_hil_network_observer.ps1
# TEST-HILNETMON-*: offline checks of the passive HIL network observer tools/ci/Watch-HilNetwork.ps1 (#561, ADR #563;
# first increment).  The script is dot-sourced (its loop does not start).  Lock files live in a temporary directory; the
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

Write-Host ""
Write-Host "TEST-HILNETMON: passive HIL network observer" -ForegroundColor Cyan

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
tc_check 'TEST-HILNETMON-001-lock-states-none-active-stale-otherhost-unreadable' `
    (($sNone.State -eq 'none') -and ($sAct.State -eq 'active') -and ($sSt.State -eq 'stale') -and ($sOt.State -eq 'stale') -and ($sBad.State -eq 'unreadable') -and
     ($sAct.Id -match [regex]::Escape("|$PID|")) -and ($sAct.Id -ne $sSt.Id)) `
    ("none={0} active={1} stale={2} other={3} bad={4}" -f $sNone.State, $sAct.State, $sSt.State, $sOt.State, $sBad.State)
$changed = @($before.Keys | Where-Object { ('{0}|{1}' -f (Get-FileHash -LiteralPath $_).Hash, (Get-Item -LiteralPath $_).LastWriteTimeUtc.Ticks) -ne $before[$_] })
tc_check 'TEST-HILNETMON-002-lock-files-are-only-read' (($changed.Count -eq 0) -and (@($before.Keys | Where-Object { -not (Test-Path -LiteralPath $_) }).Count -eq 0)) ("changed: {0}" -f ($changed -join ', '))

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
tc_check 'TEST-HILNETMON-003-individual-baseline-route-or-address-loss-is-an-anomaly-even-with-other-routes-and-link-up' `
    ((@($same).Count -eq 0) -and (($oneGone -join ',') -eq 'route-lost|9|Ethernet 3|10.0.1.1') -and (($ipGone -join ',') -eq 'ipv4-lost|9|Ethernet 3|10.0.1.5') -and (@($noBase).Count -eq 0)) `
    ("same=[{0}] oneGone=[{1}] ipGone=[{2}] noBase=[{3}]" -f ($same -join ','), ($oneGone -join ','), ($ipGone -join ','), ($noBase -join ','))
tc_check 'TEST-HILNETMON-004-adapter-down-and-service-change-only-from-a-baseline-up-or-running-state' `
    ((($down -join ',') -eq 'adapter-down|9|Ethernet 3|Disconnected,service|IntelAvbFilter|Stopped') -and ($down -notmatch 'Ethernet 2')) ("down=[{0}]" -f ($down -join ','))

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
    $r = if ($script:seq -eq 2) { @() } else { @(@{ ifIndex = 9; ifAlias = 'Ethernet'; nextHop = '10.0.0.1'; metric = 0 }) }
    return @{ utc = (Get-HilUtc); defaultRoutes = $r; ipv4 = @(); adapters = @(); filterService = 'Running' } }
$OutDir = $loopOut; $IntervalSeconds = 1; $ProbeTimeoutSeconds = 20; $MaxCycles = 6
$swL = [System.Diagnostics.Stopwatch]::StartNew(); Invoke-HilNetObserver *> $null; $swL.Stop()
$lLog = @(Get-Content -LiteralPath (Join-Path $loopOut 'observer.log'))
function Get-LogUtc([string]$Pattern) { $l = @($lLog | Where-Object { $_ -match $Pattern }) | Select-Object -First 1
    if ($l -and $l -match '^\[(\S+)\]') { return [datetime]::Parse($Matches[1], $null, [System.Globalization.DateTimeStyles]::RoundtripKind) } return $null }
$tA = Get-LogUtc 'ANOMALY route-lost\|9\|'; $tR = Get-LogUtc 'RECOVERED route-lost\|9\|'
$gap = if ($tA -and $tR) { ($tR - $tA).TotalSeconds } else { -1 }
$lDirs = @(Get-ChildItem (Join-Path $loopOut 'incidents') -Directory -ErrorAction SilentlyContinue)
$lSt = if ($lDirs.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $lDirs[0].FullName 'probes.json'))) { Get-Content -LiteralPath (Join-Path $lDirs[0].FullName 'probes.json') -Raw | ConvertFrom-Json } else { $null }
$lNotOk = @(if ($lSt) { $lSt.PSObject.Properties | Where-Object { $_.Value -ne 'OK' } | ForEach-Object { "$($_.Name)=$($_.Value)" } } else { 'no probes.json' })
tc_check 'TEST-HILNETMON-011-observer-keeps-sampling-and-sees-recovery-while-a-snapshot-is-collected' `
    (($gap -ge 0) -and ($gap -lt 10) -and ($lDirs.Count -eq 1) -and (Test-Path -LiteralPath (Join-Path $lDirs[0].FullName 'recovery.jsonl')) -and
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

Get-Job | Remove-Job -Force -ErrorAction SilentlyContinue
Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-HILNETMON: observer contract violated" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-HILNETMON: passive observer checks" -ForegroundColor Green
exit 0
