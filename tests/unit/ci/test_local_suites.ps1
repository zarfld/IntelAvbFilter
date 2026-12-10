# test_local_suites.ps1
# TEST-LOCALSUITES-*: operator-driven local pre-commit HIL orchestration (tools/archive/deprecated/LocalSuites.ps1)
# and its DbgView reproduction path (tools/test/Run-Tests-Elevated.ps1 -CaptureDbgView -Suite).
#
# Contract under test (offline; nothing is built, installed or executed against hardware):
#   - suite order HardwareUnit, HardwareIntegration, HardwareMutation, HardwareMandatory; results come from the
#     runner's results documents (never console Format-Table text); a missing or inconsistent document stops the run;
#   - failure inventory keeps FAILED / FAILED(TIMEOUT) / INFRA_FAILURE / INCOMPLETE / INCONCLUSIVE / CLEANUP_FAILED as
#     failures, BLOCKED(*) as not executed, SKIPPED / COVERAGE-GAP as non-failures; testcase + adapter + configuration survive;
#   - TIMEOUT / INFRA / CLEANUP / state halt stop the run;
#   - reproduction: operator-confirmed, this configuration only (its driver is installed), executed ReadOnly failures
#     without a target, deduplicated across suites;
#   - Run-Tests-Elevated -Suite routes through Run-Tests-CI.ps1 (all gates); a DbgView capture that cannot be confirmed
#     (process alive + log created) prevents the test; a capture is never claimed without a log.
# Functions are extracted by AST from the real scripts; the DbgView checks use a harmless sleeping powershell.exe
# process and temporary files - DebugView itself is never started.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$LocalPath = Join-Path $RepoRoot 'tools\archive\deprecated\LocalSuites.ps1'
$ElevPath  = Join-Path $RepoRoot 'tools\test\Run-Tests-Elevated.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-LOCALSUITES: local pre-commit HIL orchestration" -ForegroundColor Cyan

$Tmp = Join-Path $env:TEMP ("localsuites_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

function Import-Functions([string]$Path, [string[]]$Names) {
    $a = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
    foreach ($n in $Names) {
        $f = $a.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)
        if ($null -eq $f) { throw "function $n not found in $Path" }
        . ([scriptblock]::Create($f.Extent.Text))
        Set-Item -Path "function:script:$n" -Value (Get-Item "function:$n").ScriptBlock
    }
}
$missing = ''
try {
    . (Join-Path $RepoRoot 'tools\lib\NativeExit.ps1')
    Import-Functions $LocalPath @('Read-AvbSuiteResults', 'Get-AvbFailureInventory', 'Get-AvbStopReason', 'Get-AvbReproductionQueue', 'Format-AvbStepResult', 'Get-AvbSafetyHalt', 'Get-AvbCleanupIncidentSummary',
                                  'Read-AvbTimedChoice', 'New-AvbUntrustedSuiteRow')
    Import-Functions $ElevPath @('ConvertTo-AvbPsLiteral', 'Get-AvbElevatedAuthorization', 'New-AvbElevatedCommand', 'Wait-AvbDbgViewStarted', 'Get-AvbDbgViewCaptureResult')
} catch { $missing = $_.Exception.Message }
tc_check 'TEST-LOCALSUITES-000-decision-functions-present' ($missing -eq '') $missing
if ($missing) { Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue; Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total); exit 1 }

# Synthetic results document in the runner's schema (avb-runner-results/1; produced for real by
# tests/unit/ci/test_runner_results_json.ps1 against the sandboxed runner).
function New-Rec([string]$Name, [string]$Verdict, [bool]$Executed, [string]$Class = 'ReadOnly', $Exit = $null, [object[]]$Tcs = @(), [string]$Target = $null, [bool]$Check = $false) {
    return [ordered]@{ name = "$Name.exe"; entry = $Name; suite = 'X'; configuration = 'X'; verdict = $Verdict; status = $Verdict; executed = $Executed; check = $Check
                       exitCode = $Exit; artifact = "C:\b\$Name.exe"; artifactSha256 = ('A' * 64); arguments = ''; safetyClass = $Class; targetDid = $Target
                       reason = "reason of $Name"; logPath = "C:\l\$Name.log"; testcases = @($Tcs) }
}
function New-Tc([string]$Id, [string]$Verdict, $Idx = $null, $Did = $null) { return [ordered]@{ Id = $Id; Verdict = $Verdict; AdapterIndex = $Idx; AdapterDid = $Did; AdapterLabel = $null; Detail = '' } }
function Write-Doc([string]$Path, [string]$Suite, [string]$Cfg, [int]$Exit, [object[]]$Records, [string]$Halt = '') {
    $d = [ordered]@{ schema = 'avb-runner-results/1'; suite = $Suite; configuration = $Cfg; exitCode = $Exit; overall = 'FAILED'; stateHalt = $Halt
                     executedCount = @($Records | Where-Object { $_.executed }).Count; records = @($Records) }
    ($d | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $Path -Encoding UTF8
    return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json)
}

# --- Results document acceptance ---------------------------------------------------------------------------
$pOk = Join-Path $Tmp 'ok.json'
$null = Write-Doc $pOk 'HardwareUnit' 'Debug' 1 @((New-Rec 't_a' 'FAILED' $true -Exit 3))
$a1 = Read-AvbSuiteResults -Path $pOk -Suite 'HardwareUnit' -Configuration 'Debug' -ObservedExit 1
$a2 = Read-AvbSuiteResults -Path (Join-Path $Tmp 'absent.json') -Suite 'HardwareUnit' -Configuration 'Debug' -ObservedExit $null
$a3 = Read-AvbSuiteResults -Path $pOk -Suite 'HardwareUnit' -Configuration 'Debug' -ObservedExit 0
$a4 = Read-AvbSuiteResults -Path $pOk -Suite 'HardwareUnit' -Configuration 'Release' -ObservedExit 1
$a5 = Read-AvbSuiteResults -Path $pOk -Suite 'HardwareUnit' -Configuration 'Debug' -ObservedExit $null
tc_check 'TEST-LOCALSUITES-001-missing-or-inconsistent-results-document-is-never-accepted' `
    ($a1.Ok -and -not $a2.Ok -and ($a2.Error -match 'no results document.*no exit code observed') -and -not $a3.Ok -and ($a3.Error -match 'disagrees') -and
     -not $a4.Ok -and ($a4.Error -match 'Release') -and -not $a5.Ok) ("ok={0} absent={1}:{2} exitMismatch={3} cfg={4} noExit={5}" -f $a1.Ok, $a2.Ok, $a2.Error, $a3.Ok, $a4.Ok, $a5.Ok)

# --- Inventory categories (addendum cases 10, 11, 12, 15) ---------------------------------------------------
$pInv = Join-Path $Tmp 'inv.json'
$doc = Write-Doc $pInv 'HardwareIntegration' 'Release' 1 @(
    (New-Rec 't_fail' 'FAILED' $true -Exit 3 -Tcs @((New-Tc 'TC-A-001' 'FAIL' 0 '0x125B'), (New-Tc 'TC-A-002' 'PASS' 1 '0x1533'), (New-Tc 'TC-A-003' 'FAIL' 1 $null))),
    (New-Rec 't_time' 'FAILED(TIMEOUT)' $true), (New-Rec 't_infra' 'INFRA_FAILURE' $false), (New-Rec 't_incomplete' 'INCOMPLETE' $true -Exit 0),
    (New-Rec 't_inconcl' 'INCONCLUSIVE' $true -Exit 0), (New-Rec 't_skip' 'SKIPPED' $true -Exit 2), (New-Rec 't_gap' 'COVERAGE-GAP' $false),
    (New-Rec 't_blk' 'BLOCKED(SAFETY)' $false -Class 'Mutating'), (New-Rec 't_prov' 'BLOCKED(PROVENANCE)' $false), (New-Rec 't_new' 'SOMETHING-NEW' $true),
    (New-Rec 't_pass' 'PASSED' $true -Exit 0))
$inv = Get-AvbFailureInventory -Doc $doc -Configuration 'Release' -Suite 'HardwareIntegration'
function Get-InvCategory([string]$n) { return @($inv | Where-Object { $_.Name -eq "$n.exe" })[0].Category }
tc_check 'TEST-LOCALSUITES-002-failed-timeout-infra-incomplete-inconclusive-and-unknown-are-failures' `
    (@(@('t_fail', 't_time', 't_infra', 't_incomplete', 't_inconcl', 't_new') | Where-Object { (Get-InvCategory $_) -ne 'Failure' }).Count -eq 0) `
    (($inv | ForEach-Object { "$($_.Name)=$($_.Category)" }) -join ' ')
# Requirement changed 2026-10-21 (P0 full HIL coverage): a coverage gap is a required test NOT executed - its own
# nonpassing category (never NotFailure, never conflated with an executed failure or a safety block).
tc_check 'TEST-LOCALSUITES-003-skipped-stays-nonfailure-coverage-gap-is-required-not-executed' (((Get-InvCategory 't_skip') -eq 'NotFailure') -and ((Get-InvCategory 't_gap') -eq 'NotExecuted') -and ((Get-InvCategory 't_pass') -eq 'NotFailure')) `
    ("skip={0} gap={1} pass={2}" -f (Get-InvCategory 't_skip'), (Get-InvCategory 't_gap'), (Get-InvCategory 't_pass'))
$rowF = @($inv | Where-Object { $_.Name -eq 't_fail.exe' })[0]
tc_check 'TEST-LOCALSUITES-004-testcase-adapter-configuration-and-exit-code-survive' `
    (($rowF.Testcases -eq 'TC-A-001@0x125B TC-A-003/adapter:1') -and ($rowF.Configuration -eq 'Release') -and ($rowF.Suite -eq 'HardwareIntegration') -and ($rowF.ExitCode -eq 3)) `
    ("tcs='{0}' cfg={1} exit={2}" -f $rowF.Testcases, $rowF.Configuration, $rowF.ExitCode)
$blocked = @($inv | Where-Object { $_.Category -eq 'Blocked' })
tc_check 'TEST-LOCALSUITES-005-blocked-items-are-reported-as-not-executed' `
    (($blocked.Count -eq 2) -and (@($blocked | Where-Object { $_.Executed }).Count -eq 0) -and (@($inv | Where-Object { $_.Executed }).Count -eq 7)) `
    ("blocked={0} executed={1}" -f $blocked.Count, @($inv | Where-Object { $_.Executed }).Count)
# An EXECUTED test whose testcases were BLOCKED without a functional FAIL (runner verdict BLOCKED(TESTCASE), exit 3
# confirmed by the lines; test_ptp_freq_complete in LocalSuites_20261029_005219 was listed as a failure): its own
# nonpassing category - neither an executed functional failure nor a not-executed block; the failing testcases survive.
$docBt = Write-Doc (Join-Path $Tmp 'inv-blktc.json') 'HardwareUnit' 'Debug' 1 @(
    (New-Rec 't_blktc' 'BLOCKED(TESTCASE)' $true -Class 'Mutating:Target' -Exit 3 -Target '0x125B' -Tcs @((New-Tc 'UT-FREQ-001' 'PASS'), (New-Tc 'IT-FREQ-002' 'BLOCKED'), (New-Tc 'VV-FREQ-001' 'INCONCLUSIVE'))),
    (New-Rec 't_fail2' 'FAILED' $true -Exit 1 -Tcs @((New-Tc 'TC-B-001' 'FAIL'))))
$invBt = Get-AvbFailureInventory -Doc $docBt -Configuration 'Debug' -Suite 'HardwareUnit'
$rowBt = @($invBt | Where-Object { $_.Name -eq 't_blktc.exe' })[0]
tc_check 'TEST-LOCALSUITES-023-executed-blocked-testcases-are-their-own-nonpassing-category-not-a-failure' `
    (($null -ne $rowBt) -and ($rowBt.Category -eq 'BlockedTestcases') -and $rowBt.Executed -and ($rowBt.Testcases -eq 'IT-FREQ-002 VV-FREQ-001') -and
     (@($invBt | Where-Object { $_.Category -eq 'Failure' }).Count -eq 1) -and (@($invBt | Where-Object { $_.Category -eq 'NotFailure' }).Count -eq 0)) `
    (($invBt | ForEach-Object { "$($_.Name)=$($_.Category) tcs='$($_.Testcases)'" }) -join ' | ')

# 017 (Decision B, Q 2026-10-22): two observations of ONE cleanup incident stay two visible failure rows, but the
# inventory carries the incident references and counts unique incidents separately from observations.
$docInc = Write-Doc (Join-Path $Tmp 'incidents.json') 'HardwareUnit' 'Debug' 1 @(
    (New-Rec 't_x[STATE]' 'CLEANUP_FAILED' $false -Check $true), (New-Rec 'HIL-SESSION[end]' 'CLEANUP_FAILED' $false -Check $true), (New-Rec 't_y[STATE]' 'CLEANUP_FAILED' $false -Check $true))
$j = Get-Content (Join-Path $Tmp 'incidents.json') -Raw | ConvertFrom-Json
$j.records[0] | Add-Member -NotePropertyName incidents -NotePropertyValue @([pscustomobject]@{ incidentId = 'inc-1'; role = 'opened'; key = 'k1' })
$j.records[1] | Add-Member -NotePropertyName incidents -NotePropertyValue @([pscustomobject]@{ incidentId = 'inc-1'; role = 'confirmed'; key = 'k1' })
$j.records[2] | Add-Member -NotePropertyName incidents -NotePropertyValue @([pscustomobject]@{ incidentId = 'inc-2'; role = 'opened'; key = 'k2' })
$invInc = Get-AvbFailureInventory -Doc $j -Configuration 'Debug' -Suite 'HardwareUnit'
$sumInc = Get-AvbCleanupIncidentSummary -Inventory $invInc
tc_check 'TEST-LOCALSUITES-017-cleanup-observations-stay-visible-incidents-counted-once' `
    (@($invInc | Where-Object { $_.Category -eq 'Failure' }).Count -eq 3 -and (@($invInc)[1].Incidents -eq 'inc-1:confirmed') -and $sumInc.Incidents -eq 2 -and $sumInc.Observations -eq 3) `
    ("rows={0} row2='{1}' incidents={2} observations={3}" -f @($invInc).Count, @($invInc)[1].Incidents, $sumInc.Incidents, $sumInc.Observations)

# --- Stop rules ---------------------------------------------------------------------------------------------
$stopT = Get-AvbStopReason $doc
$docClean = Write-Doc (Join-Path $Tmp 'clean.json') 'HardwareUnit' 'Debug' 1 @((New-Rec 't_fail' 'FAILED' $true -Exit 3), (New-Rec 't_blk' 'BLOCKED(SAFETY)' $false))
$docHalt  = Write-Doc (Join-Path $Tmp 'halt.json') 'HardwareUnit' 'Debug' 1 @((New-Rec 't_fail' 'FAILED' $true -Exit 3)) -Halt 'CLEANUP_FAILED after x'
$docClean2 = Write-Doc (Join-Path $Tmp 'cleanup.json') 'HardwareUnit' 'Debug' 1 @((New-Rec 't_pass' 'PASSED' $true -Exit 0), (New-Rec 't_pass[STATE]' 'CLEANUP_FAILED' $false -Check $true))
# Contract changed 2026-10-21 (Q): a safety halt (TIMEOUT / CLEANUP_FAILED / INCONCLUSIVE_RESTORATION / stateHalt) no
# longer stops the run - later suites still execute their eligible ReadOnly tests while every Init/Mutating test stays
# BLOCKED (the halt is carried by Run-Tests-CI -PriorResultsDir <ReportDir>, same as hil.yml) and the run stays
# nonpassing.  Only global driver/device infrastructure loss (INFRA_FAILURE) stops it.
$docUnv = Write-Doc (Join-Path $Tmp 'unverified.json') 'HardwareMutation' 'Debug' 1 @((New-Rec 't_tgt' 'PASSED' $true -Exit 0), (New-Rec 't_tgt[STATE-UNVERIFIED]' 'INCONCLUSIVE_RESTORATION' $false -Check $true)) -Halt 't_tgt: restoration not verified'
$halts = [ordered]@{ timeout = (Get-AvbSafetyHalt $doc); halt = (Get-AvbSafetyHalt $docHalt); cleanup = (Get-AvbSafetyHalt $docClean2); unverified = (Get-AvbSafetyHalt $docUnv); clean = (Get-AvbSafetyHalt $docClean) }
tc_check 'TEST-LOCALSUITES-006-only-infrastructure-loss-stops-the-run-safety-halts-are-carried-not-stopping' `
    (($stopT -match 'INFRA_FAILURE') -and ($stopT -notmatch 'TIMEOUT') -and ((Get-AvbStopReason $docClean) -eq '') -and ((Get-AvbStopReason $docHalt) -eq '') -and
     ((Get-AvbStopReason $docClean2) -eq '') -and ((Get-AvbStopReason $docUnv) -eq '') -and
     # Q 2026-10-28: a CLEANUP_FAILED row alone (older runner) is a cleanup observation, not a halt (was: carried halt).
     ($halts.timeout -match 'FAILED\(TIMEOUT\)') -and ($halts.halt -match 'state-integrity halt') -and ($halts.cleanup -eq '') -and
     ($halts.unverified -match 'INCONCLUSIVE_RESTORATION|restoration not verified') -and ($halts.clean -eq '') -and
     ([System.IO.File]::ReadAllText($LocalPath) -match '-PriorResultsDir \$ReportDir')) `
    ("stop: infra/timeout='{0}' halt='{1}' cleanup='{2}' unverified='{3}'; carried: {4}" -f $stopT, (Get-AvbStopReason $docHalt), (Get-AvbStopReason $docClean2), (Get-AvbStopReason $docUnv), (($halts.GetEnumerator() | ForEach-Object { "$($_.Key)='$($_.Value)'" }) -join ' '))

# 022 (Q 2026-10-28, binding): an INCONCLUSIVE_RESTORATION record without a state halt - a test's own restoration verdict,
# or an older runner's restoration row - is missing evidence, not loss of control: no safety halt (same rule as
# Run-Tests-CI Get-AvbPriorHalt).  The record itself stays a non-passing inventory row.
$docUnvOnly = Write-Doc (Join-Path $Tmp 'unverified_only.json') 'HardwareUnit' 'Debug' 1 @((New-Rec 't_rst' 'INCONCLUSIVE_RESTORATION' $true -Exit 1))
$hUnvOnly = Get-AvbSafetyHalt $docUnvOnly
$invUnvOnly = @(Get-AvbFailureInventory -Doc $docUnvOnly -Configuration 'Debug' -Suite 'HardwareUnit')
tc_check 'TEST-LOCALSUITES-022-inconclusive-restoration-record-alone-is-no-safety-halt-but-stays-nonpassing' `
    ($hUnvOnly -eq '' -and @($invUnvOnly | Where-Object { $_.Category -ne 'NotFailure' }).Count -eq 1) `
    ("halt='{0}' inventory categories=[{1}]" -f $hUnvOnly, (@($invUnvOnly | ForEach-Object { $_.Category }) -join ','))

# D2, revised (Q 2026-10-28): the same rule as Run-Tests-CI Get-AvbPriorHalt - a FAILED(TIMEOUT) whose process tree was
# terminated (timeoutDisposition TERMINATED_STATE_VERIFIED or TERMINATED, any class) is no safety halt; without a
# disposition (older runner, termination not evidenced) or with HALT (tree did not terminate) it still is.
function New-TimeoutRec([string]$Class, [string]$Disp) { $r = New-Rec 't_to' 'FAILED(TIMEOUT)' $true -Class $Class; if ($Disp) { $r.timeoutDisposition = $Disp }; return $r }
$toV = Get-AvbSafetyHalt (Write-Doc (Join-Path $Tmp 'to_v.json') 'HardwareUnit' 'Debug' 1 @(New-TimeoutRec 'ReadOnly' 'TERMINATED_STATE_VERIFIED'))
$toH = Get-AvbSafetyHalt (Write-Doc (Join-Path $Tmp 'to_h.json') 'HardwareUnit' 'Debug' 1 @(New-TimeoutRec 'ReadOnly' 'HALT'))
$toL = Get-AvbSafetyHalt (Write-Doc (Join-Path $Tmp 'to_l.json') 'HardwareUnit' 'Debug' 1 @(New-TimeoutRec 'ReadOnly' ''))
$toI = Get-AvbSafetyHalt (Write-Doc (Join-Path $Tmp 'to_i.json') 'HardwareUnit' 'Debug' 1 @(New-TimeoutRec 'Init' 'TERMINATED_STATE_VERIFIED'))
$toT = Get-AvbSafetyHalt (Write-Doc (Join-Path $Tmp 'to_t.json') 'HardwareUnit' 'Debug' 1 @(New-TimeoutRec 'Init' 'TERMINATED'))
$toIH = Get-AvbSafetyHalt (Write-Doc (Join-Path $Tmp 'to_ih.json') 'HardwareUnit' 'Debug' 1 @(New-TimeoutRec 'Init' 'HALT'))
tc_check 'TEST-LOCALSUITES-018-only-a-timeout-without-evidenced-termination-is-a-safety-halt' `
    ($toV -eq '' -and $toI -eq '' -and $toT -eq '' -and $toH -match 'FAILED\(TIMEOUT\)' -and $toL -match 'FAILED\(TIMEOUT\)' -and $toIH -match 'FAILED\(TIMEOUT\)') `
    ("verified='{0}' halt='{1}' legacy='{2}' init-verified='{3}' init-terminated='{4}' init-halt='{5}'" -f $toV, $toH, $toL, $toI, $toT, $toIH)

# --- Reproduction queue (addendum case 13 + Debug/Release separation) ----------------------------------------
$dU = Write-Doc (Join-Path $Tmp 'u.json') 'HardwareUnit' 'Debug' 1 @(
    (New-Rec 't_ro' 'FAILED' $true -Exit 3), (New-Rec 't_mut' 'FAILED' $true -Class 'Mutating:Target' -Exit 3 -Target '0x125B'),
    (New-Rec 't_init' 'FAILED' $true -Class 'Init' -Exit 3), (New-Rec 't_time' 'FAILED(TIMEOUT)' $true), (New-Rec 't_blk' 'BLOCKED(SAFETY)' $false),
    (New-Rec 't_incomplete' 'INCOMPLETE' $true -Exit 0), (New-Rec 't_ro[STATE]' 'CLEANUP_FAILED' $false -Check $true))
$dM = Write-Doc (Join-Path $Tmp 'm.json') 'HardwareMandatory' 'Debug' 1 @((New-Rec 't_ro' 'FAILED' $true -Exit 3))
$dR = Write-Doc (Join-Path $Tmp 'r.json') 'HardwareUnit' 'Release' 1 @((New-Rec 't_rel' 'FAILED' $true -Exit 3))
# Accumulated exactly as LocalSuites.ps1 does ($inv = ...; $x += $inv); @(f) would nest the unary-comma array.
$all = @()
$i1 = Get-AvbFailureInventory -Doc $dU -Configuration 'Debug' -Suite 'HardwareUnit'; $all += $i1
$i2 = Get-AvbFailureInventory -Doc $dM -Configuration 'Debug' -Suite 'HardwareMandatory'; $all += $i2
$i3 = Get-AvbFailureInventory -Doc $dR -Configuration 'Release' -Suite 'HardwareUnit'; $all += $i3
$qD = @(Get-AvbReproductionQueue -Inventory $all -Configuration 'Debug'); $qR = @(Get-AvbReproductionQueue -Inventory $all -Configuration 'Release')
tc_check 'TEST-LOCALSUITES-007-reproduction-only-readonly-executed-failures-of-this-configuration-without-duplicates' `
    (((($qD | ForEach-Object { $_.Entry }) -join ',') -eq 't_ro,t_incomplete') -and ((($qR | ForEach-Object { $_.Entry }) -join ',') -eq 't_rel') -and
     (@($qD | Where-Object { $_.Configuration -ne 'Debug' }).Count -eq 0)) `
    ("debug=[{0}] release=[{1}]" -f (($qD | ForEach-Object { "$($_.Entry)/$($_.Suite)" }) -join ','), (($qR | ForEach-Object { $_.Entry }) -join ','))

# --- Static: LocalSuites orchestration ---------------------------------------------------------------------
$ls = [System.IO.File]::ReadAllText($LocalPath)
$lsAst = [System.Management.Automation.Language.Parser]::ParseFile($LocalPath, [ref]$null, [ref]$null)
$suitesAssign = $lsAst.Find({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$Suites' }, $true)
$order = if ($suitesAssign) { @($suitesAssign.Right.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value }) -join ',' } else { '' }
# Q 2026-11-03: the only hardware suites, in this order (was: ...,HardwareMutation,HardwareMandatory last).
tc_check 'TEST-LOCALSUITES-008-suite-order-the-two-hardware-suites' ($order -eq 'HardwareUnit,HardwareIntegration') "order: $order"
tc_check 'TEST-LOCALSUITES-009-results-come-from-results-json-not-console-table-parsing' `
    (($ls -match '-ResultsJson \$json') -and ($ls -notmatch 'CI Test Summary --') -and ($ls -notmatch '\(\?<Status>FAILED')) 'LocalSuites still parses console output or does not request -ResultsJson'
# 010 (intent Q 2026-10-22, LocalSuites.ps1 suite comment): the run never waits indefinitely for an operator.  The
# reproduction offer is a bounded window with a default; with redirected input (noninteractive) it returns the default
# at once and never touches the console key buffer ([Console]::KeyAvailable throws there and ended the run after Debug).
$rk = 0; $keyN = { $script:rk++; return 'N' }; $keyNone = { $script:rk++; return $null }
$t0 = [Diagnostics.Stopwatch]::StartNew(); $cRed = Read-AvbTimedChoice -Prompt 'p' -Seconds 30 -Default 'y' -Keys @{ N = 'n'; Y = 'y'; Enter = 'y' } -Interactive $false -ReadKey $keyN; $msRed = $t0.ElapsedMilliseconds
$rkRed = $rk; $cN = Read-AvbTimedChoice -Prompt 'p' -Seconds 30 -Default 'y' -Keys @{ N = 'n'; Y = 'y' } -Interactive $true -ReadKey $keyN
$t0 = [Diagnostics.Stopwatch]::StartNew(); $cT = Read-AvbTimedChoice -Prompt 'p' -Seconds 1 -Default 'y' -Keys @{ N = 'n' } -Interactive $true -ReadKey $keyNone; $msT = $t0.ElapsedMilliseconds
$code = (($ls -split "`r?`n") | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
$iOffer = $code.IndexOf('Read-AvbTimedChoice -Prompt "Reproduce'); $iRepro = $code.IndexOf('& $RunElevated')
$fnTimed = $lsAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Read-AvbTimedChoice' }, $true)
$keyAvailOutside = [regex]::Matches($code, 'KeyAvailable').Count - $(if ($fnTimed) { [regex]::Matches($fnTimed.Extent.Text, 'KeyAvailable').Count } else { 0 })
tc_check 'TEST-LOCALSUITES-010-reproduction-offer-is-bounded-default-continues-noninteractive-and-runs-through-the-runner-gates' `
    ($cRed -eq 'y' -and $rkRed -eq 0 -and $msRed -lt 1000 -and $cN -eq 'n' -and $cT -eq 'y' -and $msT -ge 900 -and $msT -lt 5000 -and
     ($code -notmatch '(?i)Read-Host') -and $keyAvailOutside -eq 0 -and $iOffer -gt 0 -and $iRepro -gt $iOffer -and ($code -match '-not \$NoReproduce') -and
     ($code -match '& \$RunElevated -TestName \$item\.Entry -Suite \$item\.Suite -Configuration \$Configuration -CaptureDbgView')) `
    ("redirected->{0} ({1} key reads, {2} ms) key N->{3} timeout->{4} ({5} ms) read-host={6} KeyAvailable outside helper={7} offer@{8} call@{9}" -f
     $cRed, $rkRed, $msRed, $cN, $cT, $msT, ($code -match '(?i)Read-Host'), $keyAvailOutside, $iOffer, $iRepro)

# 019: a missing/untrusted results document must not silently remove a suite from the run (861e318 removed the stop
# without a replacement: the suite then contributed no inventory row and the run could exit 0 without it).  It is a
# Failure row (never reproduced: not executed) and the matrix continues with the next suite.
$ur = New-AvbUntrustedSuiteRow -Configuration 'Release' -Suite 'HardwareUnit' -Why 'no results document at x'
$loop = $lsAst.Find({ param($x) $x -is [System.Management.Automation.Language.ForEachStatementAst] -and $x.Variable.Extent.Text -eq '$Suite' }, $true)
$notOk = if ($loop) { $loop.Body.Find({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '-not $res.Ok' }, $false) } else { $null }
$loopText = if ($loop) { (($loop.Body.Extent.Text -split "`r?`n") | Where-Object { $_ -notmatch '^\s*#' }) -join "`n" } else { '' }
$thenText = if ($notOk) { $notOk.Clauses[0].Item2.Extent.Text } else { '' }
$elseText = if ($notOk -and $notOk.ElseClause) { (($notOk.ElseClause.Extent.Text -split "`r?`n") | Where-Object { $_ -notmatch '^\s*#' }) -join "`n" } else { $null }
$docOutsideElse = if ($null -ne $elseText) { [regex]::Matches($loopText.Replace($elseText, ''), '\$res\.Doc\b').Count } else { -1 }
$breaks = @([regex]::Matches($loopText, '(?m)^.*\bbreak\b.*$') | ForEach-Object { $_.Value })
tc_check 'TEST-LOCALSUITES-019-untrusted-results-document-is-a-failure-row-and-the-matrix-continues' `
    ($ur.Category -eq 'Failure' -and $ur.Verdict -eq 'RESULTS_UNTRUSTED' -and -not $ur.Executed -and $ur.Suite -eq 'HardwareUnit' -and $ur.Configuration -eq 'Release' -and
     $ur.Reason -match 'no results document' -and (Get-AvbReproductionQueue -Inventory @($ur) -Configuration 'Release').Count -eq 0 -and
     $null -ne $notOk -and ($thenText -match 'New-AvbUntrustedSuiteRow') -and ($thenText -match '\$cfgInventory \+=') -and $docOutsideElse -eq 0 -and
     $breaks.Count -eq 1 -and $breaks[0] -match 'operator stop') `
    ("row={0}/{1}/executed={2} notOk-branch={3} res.Doc outside trusted branch={4} breaks=[{5}]" -f $ur.Category, $ur.Verdict, $ur.Executed, [bool]$notOk, $docOutsideElse, ($breaks -join ' || '))

# 020: after a suite with failures/blocked items: optional bounded operator stop window, default CONTINUE; only the
# explicit stop choice ends the run (intent Q 2026-10-22).  Window length: the operator's committed 3 s (16be977,
# Q 2026-11-03; was 30 s).
tc_check 'TEST-LOCALSUITES-020-failed-suite-offers-a-bounded-stop-window-default-continue' `
    (($loopText -match "Read-AvbTimedChoice -Prompt `"[^`"]*stop[^`"]*`" -Seconds 3 -Default 'continue'") -and ($loopText -match "-eq 'stop'\) \{ \`$Stop = `"operator stop")) `
    'no bounded default-continue stop window after a failed suite'
$iInstall = $ls.IndexOf('Install-Driver-Elevated $Configuration'); $iPre = $ls.IndexOf('Invoke-AvbPreFlight $cfg.builtDriverSha256'); $iSuites = $ls.IndexOf('foreach ($Suite in $Suites)')
tc_check 'TEST-LOCALSUITES-011-installed-driver-must-equal-the-locally-built-driver-before-any-suite' `
    (($iInstall -gt 0) -and ($iPre -gt $iInstall) -and ($iSuites -gt $iPre) -and ($ls -match "HIL_REQUIRE_DEPLOYED_SHA = '1'") -and ($ls -match 'BUILD_DRIVER_SHA256 = \$BuiltSha256')) `
    ("install@{0} preflight@{1} suites@{2}" -f $iInstall, $iPre, $iSuites)
# 016: a step never reached is NOT_RUN, distinct from a step that ran without an exit code (a failure);
# LocalSuite_20261021_143840.log reported the unreached pre-flight as "<none: no exit code observed>".
$cfgInit = $lsAst.Find({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$cfg' }, $true)
$cfgInitText = if ($cfgInit) { $cfgInit.Right.Extent.Text } else { '' }
tc_check 'TEST-LOCALSUITES-016-unreached-step-reported-not-run-distinct-from-missing-exit-code' `
    (((Format-AvbStepResult 'NOT_RUN') -eq 'NOT_RUN') -and ((Format-AvbStepResult $null) -eq '<none: no exit code observed>') -and ((Format-AvbStepResult 0) -eq '0') -and
     ((Format-AvbStepResult 3) -eq '3') -and ($cfgInitText -match "install = 'NOT_RUN'") -and ($cfgInitText -match "preflight = 'NOT_RUN'") -and
     ($ls -match 'Format-AvbStepResult \$c\.install') -and ($ls -match 'Format-AvbStepResult \$c\.preflight')) `
    ("NOT_RUN->[{0}] null->[{1}] init: {2}" -f (Format-AvbStepResult 'NOT_RUN'), (Format-AvbStepResult $null), ($cfgInitText -replace '\s+', ' '))
tc_check 'TEST-LOCALSUITES-012-never-reboots-or-retries-installation' `
    (($ls -notmatch '(?i)Restart-Computer|shutdown(\.exe)?\s+/r|bcdedit') -and ([regex]::Matches($ls, 'Install-Driver-Elevated \$Configuration').Count -eq 1)) 'reboot command or repeated install found'

# --- Run-Tests-Elevated: the operator's Unsafe authorization survives the relaunch -------------------------------
# Start-Process -Verb RunAs builds a new environment, so the runner's safety gate never saw a variable set by the operator
# and every Unsafe entry stayed BLOCKED(SAFETY).  The wrapper only carries the value; the gate in Run-Tests-CI.ps1 decides.
$authIssues = @()
try {
    $fwTmp = Join-Path $env:TEMP ("avb_elev_auth_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fwTmp -Force | Out-Null
    $fakeCi = Join-Path $fwTmp 'fake-ci.ps1'; $seen = Join-Path $fwTmp 'seen.txt'
    Set-Content -LiteralPath $fakeCi -Encoding ASCII -Value @"
param([string]`$Suite, [string]`$Configuration, [string[]]`$Tests, [string]`$ResultsJson, [switch]`$LocalDiagnostic)
Set-Content -LiteralPath '$seen' -Value "[`$env:AVB_HIL_AUTHORIZE_UNSAFE]" -Encoding ASCII
`$global:LASTEXITCODE = 0
"@
    $fwArgs = @{ Configuration = 'Debug'; TestName = 'test_x'; TestArgs = ''; TestExecutable = ''; Full = $false; LogFile = ''; Suite = 'HardwareIntegration'
                 ResultsJson = ''; LegacyScript = 'C:\t\Run-Tests.ps1'; RunCiScript = $fakeCi }
    foreach ($case in @(@{ Value = "test_o'x"; Want = "[test_o'x]" }, @{ Value = ''; Want = '[]' })) {
        $cmdA = New-AvbElevatedCommand @fwArgs -AuthorizeUnsafe $case.Value
        $parseErr = $null; [void][System.Management.Automation.Language.Parser]::ParseInput($cmdA, [ref]$null, [ref]$parseErr)
        if ($parseErr.Count -ne 0) { $authIssues += "generated command does not parse for '$($case.Value)'" }
        Remove-Item -LiteralPath $seen -ErrorAction SilentlyContinue
        $saved = $env:AVB_HIL_AUTHORIZE_UNSAFE; $env:AVB_HIL_AUTHORIZE_UNSAFE = $null
        try { & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $cmdA | Out-Null } finally { $env:AVB_HIL_AUTHORIZE_UNSAFE = $saved }
        $got = if (Test-Path -LiteralPath $seen) { (Get-Content -LiteralPath $seen -Raw).Trim() } else { '<stand-in never ran>' }
        if ($got -cne $case.Want) { $authIssues += "for '$($case.Value)' the elevated child saw $got, expected $($case.Want)" }
    }
    Remove-Item -LiteralPath $fwTmp -Recurse -Force -ErrorAction SilentlyContinue
} catch { $authIssues += $_.Exception.Message }
tc_check 'TEST-LOCALSUITES-030-unsafe-authorization-reaches-the-elevated-runner-unchanged-and-is-absent-when-not-set' ($authIssues.Count -eq 0) ($authIssues -join ' || ')

# #458 (Q 2026-11-19): Unsafe execution requires neither attendance nor per-entry permission, so naming an entry creates
# no authorization (was: on by default).  An operator-set AVB_HIL_AUTHORIZE_UNSAFE is a compatibility variable only: it is
# forwarded unchanged (030) and every message about it says it has no dispatch effect.
$a31 = @(
    @{ Existing = ''; Name = 'test_x'; Args = ''; Want = '' }
    @{ Existing = ''; Name = 'test_x.exe'; Args = ''; Want = '' }
    @{ Existing = ''; Name = 'test_x'; Args = '--case TC-1'; Want = '' }
    @{ Existing = 'test_a,test_b'; Name = 'test_x'; Args = ''; Want = 'test_a,test_b' }
    @{ Existing = 'test_x'; Name = 'test_x'; Args = ''; Want = 'test_x' }
    @{ Existing = 'test_a'; Name = ''; Args = ''; Want = 'test_a' }
    @{ Existing = ''; Name = ''; Args = ''; Want = '' }
)
$bad31 = @()
foreach ($c in $a31) {
    $got = try { Get-AvbElevatedAuthorization -Existing $c.Existing -TestName $c.Name -TestArgs $c.Args } catch { "threw: $($_.Exception.Message)" }
    if ("$got" -cne $c.Want) { $bad31 += "existing='$($c.Existing)' name='$($c.Name)' args='$($c.Args)': got '$got', want '$($c.Want)'" }
}
$elevTxt31 = Get-Content -LiteralPath $ElevPath -Raw
$msg31 = @([regex]::Matches($elevTxt31, '(?m)^.*Write-Host[^\r\n]*AVB_HIL_AUTHORIZE_UNSAFE[^\r\n]*') | ForEach-Object { $_.Value })
if ($msg31.Count -eq 0 -or @($msg31 | Where-Object { $_ -notmatch 'no dispatch effect' }).Count -gt 0) { $bad31 += "STATIC: wrapper messages about the variable must say 'no dispatch effect': [$($msg31 -join ' | ')]" }
if ($elevTxt31 -match '(?i)authorizes exactly that entry|operator-attended') { $bad31 += 'STATIC: wrapper still describes manual runs as attended or entry-authorizing' }
tc_check 'TEST-LOCALSUITES-031-named-entry-gets-no-authorization-an-operator-value-is-forwarded-with-no-dispatch-effect' ($bad31.Count -eq 0) ($bad31 -join ' || ')

# STATIC, not runtime evidence: a literal at the call site passed every check above while the child received '1' (2026-11-04).
$elevSrc = Get-Content -LiteralPath $ElevPath -Raw
tc_check 'TEST-LOCALSUITES-032-STATIC-the-wrapper-passes-the-computed-authorization-to-the-elevated-command' `
    (($elevSrc -match 'New-AvbElevatedCommand[\s\S]{0,400}-AuthorizeUnsafe \$authorizeUnsafe\b') -and ($elevSrc -match '\$authorizeUnsafe = Get-AvbElevatedAuthorization')) `
    'Run-Tests-Elevated.ps1 does not pass $authorizeUnsafe to New-AvbElevatedCommand'

# --- Run-Tests-Elevated: routing and DbgView capture --------------------------------------------------------
$cmdS = New-AvbElevatedCommand -Configuration 'Debug' -TestName "test_x --case TC-O'1" -TestArgs '' -TestExecutable '' -Full $false -LogFile 'C:\l\t.log' `
            -Suite 'HardwareUnit' -ResultsJson 'C:\r\x.json' -LegacyScript 'C:\t\Run-Tests.ps1' -RunCiScript 'C:\t\Run-Tests-CI.ps1'
$cmdL = New-AvbElevatedCommand -Configuration 'Release' -TestName 'test_y' -TestArgs '--fast' -TestExecutable '' -Full $false -LogFile '' `
            -Suite '' -ResultsJson '' -LegacyScript 'C:\t\Run-Tests.ps1' -RunCiScript 'C:\t\Run-Tests-CI.ps1'
$psErr = $null; [void][System.Management.Automation.Language.Parser]::ParseInput($cmdS, [ref]$null, [ref]$psErr)
tc_check 'TEST-LOCALSUITES-013-suite-reproduction-runs-through-run-tests-ci-with-results-json' `
    (($cmdS -match [regex]::Escape("& 'C:\t\Run-Tests-CI.ps1' -Suite HardwareUnit -Configuration Debug -Tests @('test_x --case TC-O''1') -ResultsJson 'C:\r\x.json'")) -and
     ($cmdS -notmatch 'Run-Tests\.ps1') -and ($psErr.Count -eq 0) -and ($cmdS -match 'if \(\$null -eq \$_innerCode\) \{ \$_innerCode = 1 \}') -and
     ($cmdL -match [regex]::Escape("& 'C:\t\Run-Tests.ps1' -Configuration Release -TestExecutable 'test_y.exe' -TestArgs '--fast'"))) "suite: $cmdS | legacy: $cmdL"

$logMissing = Join-Path $Tmp 'never.log'; $logPresent = Join-Path $Tmp 'present.log'; $logEmpty = Join-Path $Tmp 'empty.log'
$sleeper = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 30' -PassThru -WindowStyle Hidden
$exited  = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', 'exit 0' -PassThru -WindowStyle Hidden
$null = $exited.Handle; $exited.WaitForExit(15000) | Out-Null
try {
    $w0 = Wait-AvbDbgViewStarted -Process $null -LogFile $logMissing -TimeoutSeconds 1
    $w1 = Wait-AvbDbgViewStarted -Process $exited -LogFile $logMissing -TimeoutSeconds 1
    $w2 = Wait-AvbDbgViewStarted -Process $sleeper -LogFile $logMissing -TimeoutSeconds 1
    Set-Content -LiteralPath $logPresent -Value '00000001 0.0 IntelAvbFilter: hello' -Encoding ASCII
    $w3 = Wait-AvbDbgViewStarted -Process $sleeper -LogFile $logPresent -TimeoutSeconds 1
} finally { Stop-Process -Id $sleeper.Id -Force -ErrorAction SilentlyContinue }
tc_check 'TEST-LOCALSUITES-014-dbgview-activation-failure-is-reported-and-never-confirmed' `
    ((-not $w0.Ok) -and ($w0.Error -match 'not started') -and (-not $w1.Ok) -and ($w1.Error -match 'exited') -and (-not $w2.Ok) -and ($w2.Error -match 'created no log file') -and $w3.Ok) `
    ("null={0} exited={1} nolog={2} ok={3}" -f $w0.Error, $w1.Error, $w2.Error, $w3.Ok)
New-Item -ItemType File -Path $logEmpty -Force | Out-Null
$c1 = Get-AvbDbgViewCaptureResult $logMissing; $c2 = Get-AvbDbgViewCaptureResult $logEmpty; $c3 = Get-AvbDbgViewCaptureResult $logPresent
$el = [System.IO.File]::ReadAllText($ElevPath)
tc_check 'TEST-LOCALSUITES-015-capture-never-claimed-without-a-log-and-test-not-run-without-capture' `
    (($c1.Status -eq 'MISSING') -and ($c2.Status -eq 'EMPTY') -and ($c3.Status -eq 'CAPTURED') -and ($c3.Bytes -gt 0) -and
     ($el.IndexOf('CAPTURE NOT STARTED') -gt 0) -and ($el.IndexOf('CAPTURE NOT STARTED') -lt $el.IndexOf('Start-Process powershell -Verb RunAs')) -and
     ($el -match 'if \(\$captureFailed -and \$childExitCode -eq 0\) \{ exit 1 \}') -and ($el -match "'STOP_FAILED'") -and ($el -match "\`$outcome = 'TIMEOUT'")) `
    ("missing={0} empty={1} captured={2}/{3}" -f $c1.Status, $c2.Status, $c3.Status, $c3.Bytes)

# 021: a failed test build never stops the matrix and never passes silently (repair 3b, Q 2026-10-27).  Defect observed in
# LocalSuites_20261024_133502: one LNK1168 in the Release test build ended the whole run ("[STOPPED] test build failed
# (Release)"), so no Release suite ran.  Build-Tests records each failure in the manifest and Run-Tests-CI BLOCKs a
# not-built entry by provenance, so the matrix continues; the failure is listed and the run stays nonpassing.
$tbBad = @()
try { Import-Functions $LocalPath @('Get-AvbTestBuildFailures') } catch { $tbBad += $_.Exception.Message }
if ($tbBad.Count -eq 0) {
    $manTb = [pscustomobject]@{ entries = @(
        [pscustomobject]@{ name = 't_ok';  status = 'built';  reason = '' },
        [pscustomobject]@{ name = 't_lnk'; status = 'failed'; reason = 'compiler exit code 2 or output missing' },
        [pscustomobject]@{ name = 't_nm';  status = 'failed'; reason = 'nmake exit 0 but x.exe was not written by this build' }) }
    $tb0 = @(Get-AvbTestBuildFailures -ExitCode 0 -Manifest $manTb)
    $tb1 = @(Get-AvbTestBuildFailures -ExitCode 1 -Manifest $manTb)
    $tb2 = @(Get-AvbTestBuildFailures -ExitCode 1 -Manifest ([pscustomobject]@{ entries = @() }))
    $tb3 = @(Get-AvbTestBuildFailures -ExitCode $null -Manifest ([pscustomobject]@{ entries = @() }))
    if ($tb0.Count -ne 0) { $tbBad += "exit 0 reported failures: [$($tb0 -join '; ')]" }
    if ($tb1.Count -ne 2 -or ($tb1 -join ' ') -notmatch 't_lnk: compiler' -or ($tb1 -join ' ') -notmatch 't_nm: nmake') { $tbBad += "exit 1: [$($tb1 -join '; ')]" }
    if ($tb2.Count -ne 1 -or $tb2[0] -notmatch 'exit 1') { $tbBad += "nonzero exit without a failed entry passed silently: [$($tb2 -join '; ')]" }
    if ($tb3.Count -ne 1) { $tbBad += "missing exit code passed silently: [$($tb3 -join '; ')]" }
}
# STATIC (script body): the Build-Tests step sets no $Stop, and build failures make the final exit nonzero.
$lsTxt = [System.IO.File]::ReadAllText($LocalPath)
if ($lsTxt -match '\$Stop = "test build failed') { $tbBad += 'a test build failure still stops the run' }
if ($lsTxt -notmatch '\$BuildFailures\.Count -gt 0') { $tbBad += 'build failures do not make the run nonpassing' }
if ($lsTxt -notmatch 'Get-AvbTestBuildFailures \$cfg\.testBuild \$man') { $tbBad += 'the Build-Tests step does not use Get-AvbTestBuildFailures' }
tc_check 'TEST-LOCALSUITES-021-failed-test-build-continues-the-matrix-and-stays-nonpassing' ($tbBad.Count -eq 0) ($tbBad -join ' ### ')

# --- 024: Run-Tests-Elevated -Suite without -TestName runs the WHOLE registered suite through Run-Tests-CI.ps1
#     (elevated; the DbgView handling around the child is unchanged) and carries earlier halts (-PriorResultsDir) ---
$cmdW = $null; $wErr = ''
try {
    $cmdW = New-AvbElevatedCommand -Configuration 'Release' -TestName '' -TestArgs '' -TestExecutable '' -Full $false -LogFile 'C:\l\s.log' `
                -Suite 'HardwareIntegration' -ResultsJson 'C:\r\w.json' -PriorResultsDir 'C:\r' -LegacyScript 'C:\t\Run-Tests.ps1' -RunCiScript 'C:\t\Run-Tests-CI.ps1'
} catch { $wErr = $_.Exception.Message }
$wPsErr = $null; if ($cmdW) { [void][System.Management.Automation.Language.Parser]::ParseInput($cmdW, [ref]$null, [ref]$wPsErr) }
$elSrc = [System.IO.File]::ReadAllText($ElevPath)
tc_check 'TEST-LOCALSUITES-024-elevated-whole-suite-runs-every-registered-entry-through-run-tests-ci-with-prior-halts' `
    (($null -ne $cmdW) -and ($cmdW -match [regex]::Escape("& 'C:\t\Run-Tests-CI.ps1' -Suite HardwareIntegration -Configuration Release -ResultsJson 'C:\r\w.json' -PriorResultsDir 'C:\r' -LocalDiagnostic")) -and
     ($cmdW -notmatch ' -Tests ') -and ($cmdW -notmatch 'Run-Tests\.ps1') -and (@($wPsErr).Count -eq 0) -and ($elSrc -notmatch '-Suite requires -TestName')) `
    $(if ($wErr) { "error: $wErr" } else { "cmd: $cmdW" })

# --- 036 (#480): the default outer deadline of the elevated child covers the budget of what it runs --------------------
# Expected values are written out from the documented per-adapter budgets (n x 980 + n x (n-1) x 5 s and 1960 / 10 s) and the
# HardwareIntegration suite default of 600 s (four bare entries: --phc-hold-control, --metadata-events, since #379
# --failure-retrieval and since #460 --success-retrieval), plus the wrapper's own 300 s and 60 s per item.  Nothing is executed.
# --metadata-events has its own per-adapter budget since Q 2026-12-09 (n x 1430 + n x (n-1) x 35 s); the two retrieval modes
# keep the flat 600 s.
$dlBad = @()
try { Import-Functions $ElevPath @('Get-AvbElevatedBudget', 'Resolve-AvbElevatedDeadline', 'Get-AvbFilterAdapterBound') } catch { $dlBad += $_.Exception.Message }
if ($dlBad.Count -eq 0) {
    $dlCi = Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'; $dlFe = Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'
    $bud = { param([string]$Name, [string]$TArgs, [int]$N, [string]$S = '', [bool]$F = $false) Get-AvbElevatedBudget -RunCiScript $dlCi -FrontEndScript $dlFe -Suite $S -TestName $Name -TestArgs $TArgs -Full $F -AdapterCount $N }
    $hold = { param([int]$n) $m = [Math]::Max(1, $n); 980 * $m + 5 * $m * ($m - 1) }
    $meta = { param([int]$n) $m = [Math]::Max(1, $n); 1430 * $m + 35 * $m * ($m - 1) }
    foreach ($n in -1, 0, 1, 3, 9) {
        $b = & $bud 'test_tas_activate' '--hold' $n $(if ($n -eq 3) { '' } else { 'HardwareIntegration' }); if ($b.Seconds -ne (& $hold $n) + 360) { $dlBad += "--hold with $n adapter(s): $($b.Seconds) s, expected $((& $hold $n) + 360) s" }
        # #505 (PR #546 review r4791256362): --phc-hold-control has 1610 s per PHC adapter; Q 2026-12-09: --metadata-events its own
        # per-adapter budget, so two entries keep the flat 600 s
        $all = 3 * (& $hold $n) + 2 * (& $hold $n) + 2 * 600 + (& $meta $n) + 1610 * [Math]::Max(1, $n) + 8 * 60 + 300
        foreach ($s in $(if ($n -eq 3) { '', 'HardwareIntegration' } else { 'HardwareIntegration' })) {
            $b = & $bud 'test_tas_activate' '' $n $s
            if ($b.Seconds -ne $all -or @($b.Entries).Count -ne 8) { $dlBad += "bare program (suite '$s') with $n adapter(s): $($b.Seconds) s for $(@($b.Entries).Count) entries, expected $all s for 8" }
        }
    }
    # #505 (PR #546 review r4791256362): the mode's own registration, 1610 s per PHC adapter, plus the wrapper's 300 s and 60 s per item
    $b = & $bud 'test_tas_activate.exe' '--phc-hold-control' 3; if ($b.Seconds -ne 3 * 1610 + 360) { $dlBad += "--phc-hold-control: $($b.Seconds) s, expected $(3 * 1610 + 360) s" }
    $b = & $bud 'test_x_not_registered' '' 3; if ($b.Seconds -ne 960 -or -not $b.Note) { $dlBad += "unregistered name: $($b.Seconds) s, note '$($b.Note)'" }
    $b = & $bud 'Test-DebugLevelVerbosity.ps1' '' 3; if (@($b.Entries).Count -ne 1 -or $b.Seconds -lt 960) { $dlBad += "registered script: $($b.Seconds) s for $(@($b.Entries) -join '|')" }
    $hi = & $bud '' '' 3 'HardwareIntegration'; $hu = & $bud '' '' 3 'HardwareUnit'; $full = & $bud '' '' 3 '' $true
    if (@($hu.Entries).Count -lt 50 -or $hu.Seconds -le 1800 -or @($hi.Entries).Count -lt 40 -or $hi.Seconds -le 1800) { $dlBad += "suite budgets: HardwareUnit $($hu.Seconds) s / $(@($hu.Entries).Count), HardwareIntegration $($hi.Seconds) s / $(@($hi.Entries).Count)" }
    if ($full.Seconds -le $hi.Seconds + $hu.Seconds - 300) { $dlBad += "full run $($full.Seconds) s does not cover its suites ($($hu.Seconds) + $($hi.Seconds) s)" }
    if ((& $bud '' '' 9 'HardwareIntegration').Seconds -le $hi.Seconds) { $dlBad += 'the suite budget does not scale with the adapters' }
    # below, at and above the former fixed default; explicit values keep their meaning and never shrink silently
    $at = @{ Seconds = 1800; Entries = @('x'); Note = '' }; $above = @{ Seconds = 16050; Entries = @('x'); Note = '' }; $below = @{ Seconds = 960; Entries = @('x'); Note = '' }
    foreach ($c in @(@($at, 0, 1800, $false), @($above, 0, 16050, $false), @($below, 0, 960, $false), @($above, 1200, 1200, $true), @($above, 16050, 16050, $false), @($above, 20000, 20000, $false), @($below, 959, 959, $true))) {
        $r = Resolve-AvbElevatedDeadline -Requested $c[1] -Budget $c[0]
        if ($r.Seconds -ne $c[2] -or [bool]$r.Warning -ne $c[3] -or ($c[3] -and ($r.Warning -notmatch [string]$c[1] -or $r.Warning -notmatch [string]$c[0].Seconds))) { $dlBad += "requested $($c[1]) for budget $($c[0].Seconds): $($r.Seconds) s, warning '$($r.Warning)'" }
    }
    $unk = & $bud 'test_tas_activate' '--hold' -1 'HardwareIntegration'; if (-not $unk.Note) { $dlBad += 'an unknown adapter count is not reported' }
    $n0 = Get-AvbFilterAdapterBound; if ($n0 -isnot [int] -or $n0 -lt -1) { $dlBad += "adapter bound '$n0'" }
    # STATIC: the script itself uses the computed deadline, keeps the verified tree termination, and records both values.
    $elA = [System.Management.Automation.Language.Parser]::ParseFile($ElevPath, [ref]$null, [ref]$null)
    $tp = @($elA.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'TimeoutSeconds' })
    if ($tp.Count -ne 1 -or $tp[0].DefaultValue.Extent.Text -ne '0') { $dlBad += "TimeoutSeconds default '$($tp[0].DefaultValue)'" }
    $elT = [System.IO.File]::ReadAllText($ElevPath)
    if ($elT -notmatch 'Wait-AvbElevatedChild -Process \$childProc -Deadline \$deadline -Requested \$TimeoutSeconds') { $dlBad += 'the child is not waited for with the resolved deadline' }
    if ($elT -notmatch 'Stop-AvbProcessTree -Process \$childProc') { $dlBad += 'the timed-out tree is no longer terminated and verified' }
    foreach ($f in 'timeoutSeconds', 'timeoutBudgetSeconds') { if ($elT -notmatch "\b$f\s*=") { $dlBad += "capture record lacks $f" } }
}
tc_check 'TEST-LOCALSUITES-036-the-default-elevated-deadline-covers-the-budget-of-what-it-runs' ($dlBad.Count -eq 0) ($dlBad -join ' ### ')

# --- 037 (#480, PR #518 review): parent count unknown, the elevated runner enumerates three adapters ---------------------
# The runner reports the count it budgets with (real function of Run-Tests-CI.ps1); the wrapper reconciles its DEFAULT deadline
# with it while it waits.  Explicit deadlines, a smaller count or an unreadable report change nothing.  Real child processes; no
# elevation, no driver.
$rcBad = @()
try { Import-Functions $ElevPath @('Get-AvbElevatedBudget', 'Resolve-AvbElevatedDeadline', 'Read-AvbObservedInventory', 'Update-AvbElevatedDeadline', 'Wait-AvbElevatedChild') } catch { $rcBad += $_.Exception.Message }
try { Import-Functions (Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1') @('Write-AvbObservedInventory') } catch { $rcBad += $_.Exception.Message }
if ($rcBad.Count -eq 0) {
    $rcBudget = { param([int]$n) Get-AvbElevatedBudget -RunCiScript (Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1') -FrontEndScript (Join-Path $RepoRoot 'tools\test\Run-Tests.ps1') -Suite 'HardwareIntegration' -TestName 'test_tas_activate' -TestArgs '--hold' -AdapterCount $n }
    $inv = Join-Path $Tmp 'inventory.txt'
    $b0 = & $rcBudget -1
    $d0 = Resolve-AvbElevatedDeadline -Requested 0 -Budget $b0
    # the review's case: outside unknown, inside three (inner allowance 2970 s)
    Write-AvbObservedInventory -Path $inv -AdapterCount 3
    $d1 = Update-AvbElevatedDeadline -Deadline $d0 -Requested 0 -BudgetedCount -1 -Observed (Read-AvbObservedInventory $inv) -BudgetFor $rcBudget
    if ($d1.Deadline.Seconds -lt 2970 + 360 -or $d1.BudgetedCount -ne 3) { $rcBad += "unknown outside, three inside: deadline $($d1.Deadline.Seconds) s for $($d1.BudgetedCount) adapter(s), the runner allows 2970 s" }
    # fewer bindings than enumerated adapters (count known, too small)
    $d2 = Update-AvbElevatedDeadline -Deadline (Resolve-AvbElevatedDeadline -Requested 0 -Budget (& $rcBudget 2)) -Requested 0 -BudgetedCount 2 -Observed 9 -BudgetFor $rcBudget
    if ($d2.Deadline.Seconds -ne 980 * 9 + 5 * 72 + 360) { $rcBad += "two outside, nine inside: $($d2.Deadline.Seconds) s" }
    foreach ($c in @(@(3, 1), @(3, 3), @(3, -1), @(3, 0))) {
        $k = Resolve-AvbElevatedDeadline -Requested 0 -Budget (& $rcBudget $c[0])
        $u = Update-AvbElevatedDeadline -Deadline $k -Requested 0 -BudgetedCount $c[0] -Observed $c[1] -BudgetFor $rcBudget
        if ($u.Deadline.Seconds -ne $k.Seconds -or $u.BudgetedCount -ne $c[0]) { $rcBad += "budgeted $($c[0]), observed $($c[1]): the deadline changed to $($u.Deadline.Seconds) s" }
    }
    $ex = Resolve-AvbElevatedDeadline -Requested 1200 -Budget $b0
    if ((Update-AvbElevatedDeadline -Deadline $ex -Requested 1200 -BudgetedCount -1 -Observed 3 -BudgetFor $rcBudget).Deadline.Seconds -ne 1200) { $rcBad += 'an explicit deadline was changed' }
    # the report: largest count wins, nothing is written for an unobserved inventory, unreadable content is "not observed"
    Write-AvbObservedInventory -Path $inv -AdapterCount 2; if ((Read-AvbObservedInventory $inv) -ne 2 -and (Read-AvbObservedInventory $inv) -ne 3) { $rcBad += 'a later report is not readable' }
    $none = Join-Path $Tmp 'inventory-none.txt'; Write-AvbObservedInventory -Path $none -AdapterCount -1; if (Test-Path -LiteralPath $none) { $rcBad += 'an unobserved inventory was reported' }
    Write-AvbObservedInventory -Path '' -AdapterCount 3   # no report requested: no error
    foreach ($t in 'x', '', '-5', '3 adapters') { [System.IO.File]::WriteAllText($none, $t); if ((Read-AvbObservedInventory $none) -ne -1) { $rcBad += "report '$t' read as a count" } }
    if ((Read-AvbObservedInventory (Join-Path $Tmp 'absent.txt')) -ne -1) { $rcBad += 'a missing report read as a count' }
    # the wait itself: a child that outlives the first deadline is not ended when the runner reports three adapters, and is without it
    $fast = { param([int]$n) @{ Seconds = $(if ($n -ge 3) { 60 } else { 4 }); Entries = @('x'); Note = '' } }
    foreach ($c in @(@('reported', $true, $true), @('not reported', $false, $false))) {
        $f = Join-Path $Tmp "wait-$($c[0] -replace ' ','').txt"
        $p = Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', "Start-Sleep -Milliseconds 700; if ('$($c[1])' -eq 'True') { [IO.File]::WriteAllText('$f', '3') }; Start-Sleep -Seconds 6; exit 7" -PassThru -WindowStyle Hidden
        $null = $p.Handle
        $w = Wait-AvbElevatedChild -Process $p -Deadline (Resolve-AvbElevatedDeadline -Requested 0 -Budget (& $fast -1)) -Requested 0 -BudgetedCount -1 -InventoryFile $f -BudgetFor $fast
        if ([bool]$w.Exited -ne $c[2]) { $rcBad += "child with inventory $($c[0]): exited=$($w.Exited) deadline $($w.Deadline.Seconds) s" }
        if ($c[2] -and ($p.ExitCode -ne 7 -or $w.Deadline.Seconds -ne 60)) { $rcBad += "reconciled wait: exit $($p.ExitCode), deadline $($w.Deadline.Seconds) s" }
        if (-not $p.HasExited) { $p.Kill(); [void]$p.WaitForExit(5000) }
    }
    # STATIC: the runner reports exactly the count it budgets the item with; the wrapper hands the path to the elevated child and waits through it
    $ciT = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1')); $elT2 = [System.IO.File]::ReadAllText($ElevPath)
    if ($ciT -notmatch 'Write-AvbObservedInventory -Path \$env:AVB_ELEVATED_INVENTORY_FILE -AdapterCount \$enumeratedAdapters') { $rcBad += 'the runner does not report its enumeration' }
    if ($elT2 -notmatch 'Wait-AvbElevatedChild -Process \$childProc') { $rcBad += 'the wrapper does not wait through the reconciliation' }
    $cmdI = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'test_x' -TestArgs '' -TestExecutable '' -Full $false -LogFile '' -Suite 'HardwareUnit' -ResultsJson '' -LegacyScript 'C:\t\a.ps1' -RunCiScript 'C:\t\b.ps1' -InventoryFile "C:\l\it's.txt"
    if ($cmdI -notmatch [regex]::Escape("`$env:AVB_ELEVATED_INVENTORY_FILE = 'C:\l\it''s.txt'; ")) { $rcBad += 'the path is not handed to the elevated child' }
}
tc_check 'TEST-LOCALSUITES-037-an-unknown-outer-adapter-count-is-reconciled-with-the-runners-enumeration' ($rcBad.Count -eq 0) ($rcBad -join ' ### ')

# --- 025 (STATIC): FullSuite.ps1 dispatches the canonical suite sequence through the runner gates -------------------
# Defects in FullSuite_20261103_063836.log: a bare Run-Tests-CI.ps1 call (default Unit/Debug in both configurations),
# the suite list overwritten by @("All") and -CaptureDbgView passed to Run-Tests-CI.ps1 (rejected, nothing ran).  The
# per-program *.exe loop is the operator's authoritative path (Q 2026-11-03) and stays, verbatim, beside the suite runs.
$fsPath = Join-Path $RepoRoot 'tools\archive\deprecated\FullSuite.ps1'
$fsAst = [System.Management.Automation.Language.Parser]::ParseFile($fsPath, [ref]$null, [ref]$null)
$lsAst = [System.Management.Automation.Language.Parser]::ParseFile($LocalPath, [ref]$null, [ref]$null)
$fsCmds = @($fsAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true))
$hasParam = { param($c, [string]$p) @($c.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq $p }).Count -gt 0 }
$listOf = { param($a, [string]$var) @($a.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq $var }, $true)) }
$valuesOf = { param($asg) @($asg.Right.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value }) }
$fsBad = @()
$ciCalls = @($fsCmds | Where-Object { [string]$_.GetCommandName() -match 'Run-Tests-CI\.ps1$' })
$elCalls = @($fsCmds | Where-Object { [string]$_.GetCommandName() -match 'Run-Tests-Elevated\.ps1$' })
foreach ($c in $ciCalls) {
    if (-not (& $hasParam $c 'Suite')) { $fsBad += "Run-Tests-CI.ps1 without -Suite: $($c.Extent.Text)" }
    if (& $hasParam $c 'CaptureDbgView') { $fsBad += "Run-Tests-CI.ps1 with -CaptureDbgView (rejected by the runner): $($c.Extent.Text)" }
}
# Two kinds of elevated calls: the whole-suite runs, and the operator's per-program loop over the built *.exe (restored
# verbatim, Q 2026-11-03: authoritative, per-test elevation and DebugView capture; its blacklist of the 24 h and S3 tests
# stays until their infrastructure exists).  Both go through Run-Tests-Elevated.ps1 -> Run-Tests-CI.ps1 (all gates).
$elSuite = @($elCalls | Where-Object { & $hasParam $_ 'Suite' })
$elProg  = @($elCalls | Where-Object { -not (& $hasParam $_ 'Suite') })
foreach ($c in $elSuite) {
    foreach ($p in 'PriorResultsDir', 'ResultsJson', 'CaptureDbgView') { if (-not (& $hasParam $c $p)) { $fsBad += "Run-Tests-Elevated.ps1 -Suite without -${p}: $($c.Extent.Text)" } }
    if (& $hasParam $c 'TestName') { $fsBad += "whole-suite call restricted by -TestName: $($c.Extent.Text)" }
}
foreach ($c in $elProg) {
    foreach ($p in 'TestName', 'CaptureDbgView') { if (-not (& $hasParam $c $p)) { $fsBad += "per-program Run-Tests-Elevated.ps1 call without -${p}: $($c.Extent.Text)" } }
}
if ($ciCalls.Count -eq 0 -or $elSuite.Count -eq 0) { $fsBad += "expected Run-Tests-CI.ps1 (offline suites) and Run-Tests-Elevated.ps1 -Suite (hardware suites) calls; found $($ciCalls.Count) / $($elSuite.Count)" }
if ($elProg.Count -eq 0) { $fsBad += 'the per-program Run-Tests-Elevated.ps1 -TestName -CaptureDbgView loop is missing (authoritative, Q 2026-11-03)' }
$fsHw = @(& $listOf $fsAst '$HardwareSuites'); $fsOff = @(& $listOf $fsAst '$OfflineSuites'); $lsSuites = @(& $listOf $lsAst '$Suites')
if ($fsHw.Count -ne 1 -or $fsOff.Count -ne 1) { $fsBad += "suite lists must be assigned exactly once (HardwareSuites x$($fsHw.Count), OfflineSuites x$($fsOff.Count))" }
elseif ($lsSuites.Count -ne 1 -or ((& $valuesOf $fsHw[0]) -join ',') -ne ((& $valuesOf $lsSuites[0]) -join ',')) { $fsBad += "HardwareSuites '$((& $valuesOf $fsHw[0]) -join ',')' is not the LocalSuites order" }
elseif (((& $valuesOf $fsOff[0]) -join ',') -ne 'Unit,Integration') { $fsBad += "OfflineSuites '$((& $valuesOf $fsOff[0]) -join ',')'" }
tc_check 'TEST-LOCALSUITES-025-STATIC-fullsuite-runs-the-suites-and-the-per-program-loop-through-the-gates-without-invalid-arguments' ($fsBad.Count -eq 0) ($fsBad -join ' ### ')

# --- 026 (STATIC): complete enumeration - each of the four mandatory suites is declared in the registry and dispatched by
#     FullSuite.ps1, every non-empty one by Run-Tests.ps1 -Full, and the documentation-only HardwareDependentTests
#     (registry informationalMemberships; the runner keeps no copy, #486) are all inside a mandatory suite (removing the *.exe loop drops no registered test).  Additional optional suites need no
#     orchestration (PR #551 review r4854548189; 038) ---
# Suites and their registered entries (scheduled, coverage gap, attended-only): tests/Registry.json through the shared
# reader and its suite selection (#486, ADR #552).  A derived suite (All) is no suite of its own.
. (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
$suiteRegRead = Read-AvbTestRegistry
$suiteRegProblems = @(foreach ($k in @($suiteRegRead.Problems.Keys)) { foreach ($m in @($suiteRegRead.Problems[$k])) { "${k}: $m" } })
$entryKey = { param([string]$e) (($e.Trim() -split '\s+')[0]) -replace '(?i)\.exe$', '' }
$fsSuites = @(if ($fsHw.Count -eq 1) { & $valuesOf $fsHw[0] }) + @(if ($fsOff.Count -eq 1) { & $valuesOf $fsOff[0] })
$rtAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'), [ref]$null, [ref]$null)
$rtOrder = @(& $listOf $rtAst '$suiteOrder' | ForEach-Object { & $valuesOf $_ })
# The enumeration rule over one registry model (026 on tests/Registry.json, 038 on fixtures of it).
$enumerateSuites = {
    param($Registry, [string[]]$Problems, [string]$Origin)
    $regSuites = [ordered]@{}
    foreach ($s in @(if ($Registry) { $Registry.suites })) {
        if ($s.PSObject.Properties['derivedFrom'] -and $null -ne $s.derivedFrom) { continue }
        $sel = Get-AvbTestSuiteSelection -Registry $Registry -Suite ([string]$s.id)
        $regSuites[[string]$s.id] = @(@($sel.Scheduled) + @($sel.CoverageGaps.Keys) + @($sel.AttendedOnly.Keys))
    }
    $dispatched = @(foreach ($s in 'Unit', 'Integration', 'HardwareUnit', 'HardwareIntegration') { if ($regSuites.Contains($s)) { @($regSuites[$s]) } }) | ForEach-Object { & $entryKey $_ } | Sort-Object -Unique
    $bad = @(if (@($Problems).Count) { "test registry $Origin is invalid: $($Problems -join '; ')" })
    # The mandated orchestration (PR #551 review r4854548189): the four mandatory suites (Q 2026-11-03: Unit and Integration,
    # the hardware suites HardwareUnit and HardwareIntegration) are declared, FullSuite dispatches each and Run-Tests.ps1 -Full
    # each non-empty one, and every HardwareDependentTests entry is inside one of them.  An additional optional suite is
    # registry data only: it needs no orchestration change and is never scheduled by FullSuite.
    foreach ($s in 'Unit', 'Integration', 'HardwareUnit', 'HardwareIntegration') {
        if (-not $regSuites.Contains($s)) { $bad += "mandatory suite '$s' is not declared in the test registry"; continue }
        if ($fsSuites -notcontains $s) { $bad += "FullSuite does not dispatch suite '$s' ($(@($regSuites[$s]).Count) registered entries)" }
        if (@($regSuites[$s]).Count -gt 0 -and $rtOrder -notcontains $s) { $bad += "Run-Tests.ps1 -Full does not dispatch suite '$s' ($(@($regSuites[$s]).Count) registered entries)" }
    }
    $hwDep = @(foreach ($p in @(if ($Registry) { $Registry.programs })) { foreach ($v in @($p.invocations)) { foreach ($m in @($v.informationalMemberships)) {
        if ($null -ne $m -and [string]$m.setId -ceq 'HardwareDependentTests') { & $entryKey ([string]$v.runnerKey) } } } })
    if ($hwDep.Count -eq 0) { $bad += "the test registry $Origin has no HardwareDependentTests informational membership" }
    $orphan = @($hwDep | Where-Object { $dispatched -notcontains $_ })
    if ($orphan.Count -gt 0) { $bad += "HardwareDependentTests outside every mandatory suite: $($orphan -join ', ')" }
    return $bad
}
$enBad = @(& $enumerateSuites $suiteRegRead.Registry $suiteRegProblems $suiteRegRead.Path)
tc_check 'TEST-LOCALSUITES-026-STATIC-every-mandatory-suite-is-declared-and-dispatched-no-registered-test-left-out' ($enBad.Count -eq 0) ($enBad -join ' ### ')

# --- 038 (PR #551 review r4854548189): the same rule on fixtures of tests/Registry.json (mutated in memory, as the registry
#     checker's suite fixtures).  An additional optional suite (OptProbe, one already scheduled Unit invocation) needs no
#     orchestration change; the four mandatory suites stay mandatory: removing HardwareIntegration is detected.  A
#     HardwareDependentTests entry outside every mandatory suite, and a registry without that set, are detected (#486). ---
$fx38 = {
    param([scriptblock]$Mutate)
    $m = (Read-AvbTestRegistry).Registry; & $Mutate $m
    $p = Test-AvbTestRegistry $m
    return @(& $enumerateSuites $m @(foreach ($k in @($p.Keys)) { foreach ($x in @($p[$k])) { "${k}: $x" } }) 'fixture')
}
$b38 = @()
# The optional-suite fixture (also loaded by the FullSuite tree of 034).
$optProbeFixture = {
    param($r)
    $r.suites += [pscustomobject]@{ id = 'OptProbe'; defaultTimeoutSeconds = 45 }
    $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.suiteMemberships | Where-Object { $_.suiteId -eq 'Unit' -and $_.disposition -eq 'scheduled' }).Count -gt 0 })[0]
    $v.suiteMemberships = @(@($v.suiteMemberships) + [pscustomobject]@{ suiteId = 'OptProbe'; disposition = 'scheduled'; order = 1 }) }
$opt38 = @(& $fx38 $optProbeFixture)
if ($opt38.Count) { $b38 += "optional suite OptProbe: $($opt38 -join '; ')" }
$rem38 = @(& $fx38 {
    param($r)
    $r.suites = @($r.suites | Where-Object { $_.id -ne 'HardwareIntegration' })
    foreach ($v in @($r.programs | ForEach-Object { @($_.invocations) })) { $v.suiteMemberships = @($v.suiteMemberships | Where-Object { $_.suiteId -ne 'HardwareIntegration' }) } })
if (-not @($rem38 | Where-Object { $_ -match 'HardwareIntegration' }).Count) { $b38 += "removed mandatory suite HardwareIntegration not detected: [$($rem38 -join '; ')]" }
# The HardwareDependentTests set is registry data (informationalMemberships, #486): an entry of it moved out of every
# mandatory suite is detected, and so is a registry without the set (never an empty list that passes).
$hdt38 = @(& $fx38 {
    param($r)
    $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.informationalMemberships | Where-Object { $_.setId -eq 'HardwareDependentTests' }).Count -gt 0 })[0]
    $v.suiteMemberships = @(); $script:hdtMoved38 = [string]$v.runnerKey })
if (-not @($hdt38 | Where-Object { $_ -match 'HardwareDependentTests outside every mandatory suite' -and $_.Contains(($script:hdtMoved38 -split '\s+')[0]) }).Count) { $b38 += "HardwareDependentTests entry '$script:hdtMoved38' outside every mandatory suite not detected: [$($hdt38 -join '; ')]" }
$none38 = @(& $fx38 { param($r) foreach ($v in @($r.programs | ForEach-Object { @($_.invocations) })) { $v.informationalMemberships = @() } })
if (-not @($none38 | Where-Object { $_ -match 'no HardwareDependentTests' }).Count) { $b38 += "registry without HardwareDependentTests not detected: [$($none38 -join '; ')]" }
tc_check 'TEST-LOCALSUITES-038-optional-suite-needs-no-orchestration-and-a-removed-mandatory-suite-is-detected' ($b38.Count -eq 0) ($b38 -join ' ### ')

# --- 027: a program classified Diagnostic/Supporting/Obsolete (artifact.classification in tests/Registry.json) requested
#     through Run-Tests.ps1 is reported NOT_EXECUTED with its classification - not mislabelled as an inventory gap, never
#     run.  The classification comes from the registry through the shared reader, never from Run-Tests-CI.ps1 (#486,
#     ADR #552: a local entry point does not parse the CI runner) ---
$rtSrc = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'))
$clsFn = $rtAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-AvbArtifactClassification' }, $true)
$clsBad = @()
if ($clsFn) {
    $runCi = Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'
    . ([scriptblock]::Create($clsFn.Extent.Text))
    $cls = Get-AvbArtifactClassification
    foreach ($n in 'quick_diagnostics', 'intel_avb_diagnostics') { if (-not ($cls.Contains($n) -and [string]$cls[$n] -match '^Diagnostic:')) { $clsBad += "$n not classified Diagnostic" } }
    if ($rtSrc -notmatch "NOT_EXECUTED\(") { $clsBad += 'no NOT_EXECUTED(<classification>) status in Run-Tests.ps1' }
    # The production function in an isolated fixture, in its own process under Set-StrictMode -Version Latest (no read
    # cached by this script): the shared reader and a copy of tests/Registry.json in which only the classification of
    # quick_diagnostics is changed; no Run-Tests-CI.ps1.  It must return exactly the changed value for that artifact id: a
    # return to parsing the CI runner returns nothing, a hard-coded table returns the old value.
    $fx27 = Join-Path $Tmp 'classification27'
    foreach ($d in 'tools\lib', 'tools\test', 'tests') { New-Item -ItemType Directory -Path (Join-Path $fx27 $d) -Force | Out-Null }
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1') -Destination (Join-Path $fx27 'tools\lib\AvbTestRegistry.ps1')
    $want27 = "Diagnostic: TEST-LOCALSUITES-027 fixture value $([guid]::NewGuid().ToString('N'))"
    $m27 = (Read-AvbTestRegistry).Registry
    $a27 = @($m27.programs | Where-Object { $null -ne $_.PSObject.Properties['artifact'] -and $null -ne $_.artifact -and [string]$_.artifact.id -ceq 'quick_diagnostics' })
    if ($a27.Count -ne 1) { $clsBad += "fixture: tests/Registry.json has $($a27.Count) artifacts with id quick_diagnostics, expected 1" }
    else {
        $a27[0].artifact.classification = $want27
        [System.IO.File]::WriteAllText((Join-Path $fx27 'tests\Registry.json'), (ConvertTo-Json -InputObject $m27 -Depth 40), (New-Object System.Text.UTF8Encoding($false)))
        $probe27 = Join-Path $fx27 'probe27.ps1'
        $probeLines27 = @(
            'Set-StrictMode -Version Latest'
            "`$ErrorActionPreference = 'Stop'"
            ("`$repoRoot = '{0}'" -f $fx27.Replace("'", "''"))
            "`$runCi = Join-Path `$repoRoot 'tools\test\Run-Tests-CI.ps1'"
            $clsFn.Extent.Text
            "try { `$c = Get-AvbArtifactClassification; ""RUNCI-PRESENT=`$(Test-Path -LiteralPath `$runCi)""; ""COUNT=`$(`$c.Count)""; ""VALUE=`$([string]`$c['quick_diagnostics'])"" }"
            "catch { ""ERROR=`$(`$_.Exception.Message)"" }"
        )
        [System.IO.File]::WriteAllText($probe27, ($probeLines27 -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
        $o27 = @(& powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $probe27 | ForEach-Object { [string]$_ })
        $err27 = @($o27 | Where-Object { $_ -like 'ERROR=*' })
        $val27 = @($o27 | Where-Object { $_ -like 'VALUE=*' } | ForEach-Object { $_.Substring(6) })
        if ($err27.Count) { $clsBad += "isolated fixture (no CI runner, strict mode): $($err27 -join '; ')" }
        elseif (@($o27 | Where-Object { $_ -ceq 'RUNCI-PRESENT=False' }).Count -ne 1) { $clsBad += "isolated fixture: Run-Tests-CI.ps1 is not absent [$($o27 -join ' | ')]" }
        elseif ($val27.Count -ne 1 -or $val27[0] -cne $want27) { $clsBad += "isolated fixture (no CI runner, strict mode): quick_diagnostics -> '$($val27 -join '|')', expected the fixture value '$want27' [$($o27 -join ' | ')]" }
    }
} else { $clsBad += 'Get-AvbArtifactClassification missing in tools/test/Run-Tests.ps1' }
tc_check 'TEST-LOCALSUITES-027-classified-non-test-program-is-not-executed-and-reported-with-its-classification' ($clsBad.Count -eq 0) ($clsBad -join ' ### ')

# --- 028 (STATIC): only HardwareUnit and HardwareIntegration are hardware suites (Q 2026-11-03).  HardwareMandatory and
#     HardwareMutation are no suite, list, lane, step or acceptance bundle in any executable script or workflow ---
$twoBad = @()
$codeFiles = @('tools\test\Run-Tests-CI.ps1', 'tools\test\Run-Tests.ps1', 'tools\test\Run-Tests-Elevated.ps1', 'tools\archive\deprecated\LocalSuites.ps1',
               'tools\archive\deprecated\FullSuite.ps1', 'tools\development\Check-System.ps1', 'tools\lib\TestVerdict.ps1', '.github\workflows\hil.yml')
foreach ($rel in $codeFiles) {
    $lines = [System.IO.File]::ReadAllLines((Join-Path $RepoRoot $rel))
    $n = 0
    foreach ($l in $lines) { $n++; if ($l -notmatch '^\s*#' -and $l -match '\bHardware(Mandatory|Mutation)\w*') { $twoBad += "${rel}:${n}: $($l.Trim())" } }
}
$lsVals = @(& $listOf $lsAst '$Suites' | ForEach-Object { & $valuesOf $_ }) -join ','
if ($lsVals -ne 'HardwareUnit,HardwareIntegration') { $twoBad += "LocalSuites `$Suites = '$lsVals'" }
$fsVals = @(& $listOf $fsAst '$HardwareSuites' | ForEach-Object { & $valuesOf $_ }) -join ','
if ($fsVals -ne 'HardwareUnit,HardwareIntegration') { $twoBad += "FullSuite `$HardwareSuites = '$fsVals'" }
$hilTxt = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\hil.yml'))
if ($hilTxt -notmatch [regex]::Escape("SUITES = ['HardwareUnit', 'HardwareIntegration']")) { $twoBad += 'hil.yml acceptance SUITES is not exactly HardwareUnit, HardwareIntegration' }
tc_check 'TEST-LOCALSUITES-028-STATIC-only-hardwareunit-and-hardwareintegration-are-hardware-suites' ($twoBad.Count -eq 0) (($twoBad | Select-Object -First 12) -join ' ### ')

# --- 029 (STATIC): every former HardwareMandatory / HardwareMutation entry is dispatched by HardwareUnit or
#     HardwareIntegration with identical arguments, and no entry is dispatched twice (investigations/hil-suite-migration-2026-11-03.md) ---
$keyOf = { param([string]$e) $p = $e.Trim() -split '\s+', 2; (($p[0] -replace '(?i)\.exe$', '') + $(if ($p.Count -gt 1) { ' ' + $p[1] } else { '' })) }
$hwDispatch = @(foreach ($s in 'HardwareUnit', 'HardwareIntegration') { $x = Get-AvbTestSuiteSelection -Registry $suiteRegRead.Registry -Suite $s; @($x.Scheduled) + @($x.AttendedOnly.Keys) | ForEach-Object { & $keyOf $_ } })
$migBad = @()
$dups = @($hwDispatch | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { "$($_.Name) x$($_.Count)" })
if ($dups.Count -gt 0) { $migBad += "dispatched more than once: $($dups -join ', ')" }
$migrated = @('test_ioctl_version', 'test_ioctl_routing', 'test_ioctl_simple', 'test_ioctl_abi', 'test_tx_timestamp_provenance', 'test_tx_timestamp_retrieval',
              'test_ioctl_phc_query', 'test_ioctl_xstamp', 'test_ioctl_phc_crosstimestamp_v2', 'test_all_adapters', 'test_multidev_adapter_enum',
              'test_multi_adapter_phc_sync', 'test_send_ptp_debug', 'test_minimal_ioctl', 'ptp_clock_control_test', 'test_rx_timestamp',
              'test_rx_timestamp_complete', 'test_ptp_phc_stability --case UT-CORR-005', 'test_ptp_phc_stability --case UT-CORR-006')
$lost = @($migrated | Where-Object { $hwDispatch -notcontains $_ })
if ($lost.Count -gt 0) { $migBad += "former HardwareMandatory/HardwareMutation entries not dispatched by a hardware suite: $($lost -join ', ')" }
tc_check 'TEST-LOCALSUITES-029-STATIC-every-migrated-entry-dispatched-exactly-once-by-a-hardware-suite' ($migBad.Count -eq 0) ($migBad -join ' ### ')

# --- End-to-end orchestration (#458 comment 7008463710, Q 2026-11-19): earlier failures never stop later suites or
#     configurations.  The REAL LocalSuites.ps1 / FullSuite.ps1 run from a temporary tree whose step scripts (driver and
#     test build, install, pre-flight, Run-Tests-CI, Run-Tests-Elevated) are stubs that log each call and write
#     avb-runner-results/1 documents; tools\lib\HilLock.ps1 is a stub (the real machine lock is never touched).  Nothing is
#     built, installed or executed against hardware.  Behavioural evidence of the orchestration only, not of any test.
function New-OrchTree([string]$Name, [string]$Script) {
    $t = Join-Path $Tmp $Name
    foreach ($d in 'tools\archive\deprecated', 'tools\lib', 'tools\build', 'tools\setup', 'tools\test', 'logs') { New-Item -ItemType Directory -Path (Join-Path $t $d) -Force | Out-Null }
    Copy-Item (Join-Path $RepoRoot "tools\archive\deprecated\$Script") (Join-Path $t "tools\archive\deprecated\$Script")
    Copy-Item (Join-Path $RepoRoot 'tools\lib\NativeExit.ps1') (Join-Path $t 'tools\lib\NativeExit.ps1')
    $log = 'Add-Content -LiteralPath $env:ORCH_CALLS -Value'
    Set-Content -LiteralPath (Join-Path $t 'tools\lib\HilLock.ps1') -Encoding ASCII -Value @"
function Enter-AvbHilLock { param([string]`$Kind, [string]`$Label, [string]`$Path, [int]`$WaitSeconds) $log 'LOCK enter'; return @{ Ok = `$true; Owner = [ordered]@{ kind = 'local'; label = `$Label; pid = `$PID }; PreviousOwner = `$null; Why = '' } }
function Exit-AvbHilLock { param(`$Owner, [string]`$Path) $log 'LOCK exit'; return @{ Ok = `$true; Why = '' } }
"@
    Set-Content -LiteralPath (Join-Path $t 'tools\build\Build-Driver.ps1') -Encoding ASCII -Value @"
param([string]`$Configuration)
$log "BUILD-DRIVER `$Configuration"
if ((`$env:ORCH_FAIL_DRIVER -split ',') -contains `$Configuration) { exit 1 }
`$d = Join-Path `$PSScriptRoot "..\..\build\x64\`$Configuration\IntelAvbFilter"; New-Item -ItemType Directory -Path `$d -Force | Out-Null
Set-Content -LiteralPath (Join-Path `$d 'IntelAvbFilter.sys') -Value "stub `$Configuration"
exit 0
"@
    Set-Content -LiteralPath (Join-Path $t 'tools\build\Build-Tests.ps1') -Encoding ASCII -Value @"
param([string]`$Configuration)
$log "BUILD-TESTS `$Configuration"
`$d = Join-Path `$PSScriptRoot "..\..\build\tools\avb_test\x64\`$Configuration"; New-Item -ItemType Directory -Path `$d -Force | Out-Null
([ordered]@{ schemaVersion = 1; configuration = `$Configuration; provenanceMode = 'clean-commit'; sourceDigest = 'stub'; entries = @() } | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path `$d 'test-build-manifest.json') -Encoding UTF8
Set-Content -LiteralPath (Join-Path `$d 'test_dummy.exe') -Value 'stub'
exit 0
"@
    Set-Content -LiteralPath (Join-Path $t 'tools\setup\Install-Driver-Elevated.ps1') -Encoding ASCII -Value @"
param([string]`$Configuration, [string]`$Action, [switch]`$CaptureDbgView)
$log "INSTALL `$Configuration"
if ((`$env:ORCH_FAIL_INSTALL -split ',') -contains `$Configuration) { exit 1 }
exit 0
"@
    Set-Content -LiteralPath (Join-Path $t 'tools\test\Test-DriverPreFlight.ps1') -Encoding ASCII -Value "$log 'PREFLIGHT'`r`nexit 0"
    # One stub writes the runner's results document for Run-Tests-CI.ps1 and for Run-Tests-Elevated.ps1 -Suite.
    $writer = @"
`$fail = (`$env:ORCH_FAIL_SUITE -split ',') -contains "`$Configuration/`$Suite"
`$recs = if (`$fail) { @([ordered]@{ name = 'test_t.exe'; entry = 'test_t'; arguments = ''; verdict = 'FAILED(TIMEOUT)'; status = 'FAILED(TIMEOUT)'; executed = `$true; check = `$false; exitCode = -999; safetyClass = 'Init'; targetDid = `$null; timeoutDisposition = 'HALT'; testcases = @(); reason = ''; logPath = '' },
                        [ordered]@{ name = 'test_b.exe'; entry = 'test_b'; arguments = ''; verdict = 'INFRA_FAILURE'; status = 'FAILED(BUILD)'; executed = `$false; check = `$false; exitCode = `$null; safetyClass = 'ReadOnly'; targetDid = `$null; testcases = @(); reason = '[BUILD-FAIL] binary not found'; logPath = '' }) }
         else { @([ordered]@{ name = 'test_ok.exe'; entry = 'test_ok'; arguments = ''; verdict = 'PASSED'; status = 'PASSED'; executed = `$true; check = `$false; exitCode = 0; safetyClass = 'ReadOnly'; targetDid = `$null; testcases = @(); reason = ''; logPath = '' }) }
`$ec = if (`$fail) { 1 } else { 0 }
if (`$ResultsJson) {
    ([ordered]@{ schema = 'avb-runner-results/1'; suite = `$Suite; configuration = `$Configuration; overall = `$(if (`$fail) { 'FAILED' } else { 'PASSED' }); exitCode = `$ec
                 executedCount = @(`$recs | Where-Object { `$_.executed }).Count; notExecutedCount = 0; evidenceClass = 'LOCAL_DIAGNOSTIC'; counts = [ordered]@{ PASSED = 1 }
                 stateHalt = `$(if (`$fail) { 'machine lock lost during execution before test_b.exe' } else { '' }); records = @(`$recs) } | ConvertTo-Json -Depth 6) |
        Set-Content -LiteralPath `$ResultsJson -Encoding UTF8
}
exit `$ec
"@
    Set-Content -LiteralPath (Join-Path $t 'tools\test\Run-Tests-CI.ps1') -Encoding ASCII -Value @"
param([string]`$Suite, [string]`$Configuration, [string]`$ResultsJson, [string]`$PriorResultsDir, [switch]`$LocalDiagnostic)
$log "RUNCI `$Configuration `$Suite"
$writer
"@
    Set-Content -LiteralPath (Join-Path $t 'tools\test\Run-Tests-Elevated.ps1') -Encoding ASCII -Value @"
param([string]`$Suite, [string]`$Configuration = 'Debug', [string]`$TestName, [switch]`$CaptureDbgView, [string]`$ResultsJson, [string]`$PriorResultsDir, [int]`$TimeoutSeconds)
if (-not `$Suite) {
    `$n = [System.IO.Path]::GetFileNameWithoutExtension([string]`$TestName)
    $log "ELEVATED-PROGRAM `$Configuration `$n"
    if ((`$env:ORCH_FAIL_PROGRAM -split ',') -contains `$n) { exit 1 }
    exit 0
}
$log "ELEVATED-SUITE `$Configuration `$Suite"
$writer
"@
    # A repository of its own, so the orchestrator's 'git rev-parse HEAD' reads this tree, never the real checkout.
    try { $null = & git -C $t init -q; $null = & git -C $t -c user.name=orch -c user.email=orch@example.invalid commit -q --allow-empty -m orch } catch { }
    return $t
}
function Invoke-OrchTree([string]$Tree, [string]$Command, [hashtable]$Env) {
    $calls = Join-Path $Tree 'calls.log'; if (Test-Path $calls) { Remove-Item $calls -Force }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'; $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command `"$Command`""
    $psi.WorkingDirectory = $Tree; $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    foreach ($k in 'ORCH_FAIL_DRIVER', 'ORCH_FAIL_INSTALL', 'ORCH_FAIL_SUITE', 'ORCH_FAIL_PROGRAM', 'GITHUB_ACTIONS') { $psi.EnvironmentVariables.Remove($k) }
    $psi.EnvironmentVariables['ORCH_CALLS'] = $calls
    foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = $Env[$k] }
    $p = [System.Diagnostics.Process]::Start($psi); $p.StandardInput.Close()
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(240000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT'; Calls = @() } }
    return @{ Exit = $p.ExitCode; Out = ($o.Result + "`n" + $e.Result); Calls = @(if (Test-Path $calls) { Get-Content $calls }) }
}
function Format-Orch($r) { return ("exit {0}; calls: {1}; tail: {2}" -f $r.Exit, ($r.Calls -join ' / '), ((($r.Out -split "`n") | Select-Object -Last 15) -join ' | ')) }

# 033: LocalSuites - a failed driver build (A) or driver installation (B) of the FIRST configuration does not stop the
#      second: its hardware suites run, and a failed suite there does not stop the next suite.  The first configuration's
#      suites are recorded NOT_EXECUTED with the reason (its own driver, an essential input, is absent), the second's
#      failures stay in the inventory, and the run exits nonpassing.  (Was: break - Release never ran.)
$lsBad = @()
foreach ($sc in @(@{ Id = 'A'; Env = @{ ORCH_FAIL_DRIVER = 'Debug'; ORCH_FAIL_SUITE = 'Release/HardwareUnit' }; Why = 'driver build' },
                  @{ Id = 'B'; Env = @{ ORCH_FAIL_INSTALL = 'Debug'; ORCH_FAIL_SUITE = 'Release/HardwareUnit' }; Why = 'install' })) {
    $lt = New-OrchTree ("lsTree" + $sc.Id) 'LocalSuites.ps1'
    $rd = Join-Path $lt 'report'
    $r = Invoke-OrchTree $lt (".\tools\archive\deprecated\LocalSuites.ps1 -Configurations Debug,Release -NoReproduce -ReportDir '$rd'; exit `$LASTEXITCODE") $sc.Env
    $rep = $null; $rp = Join-Path $rd 'local-suites-report.json'; if (Test-Path $rp) { $rep = Get-Content -LiteralPath $rp -Raw | ConvertFrom-Json }
    foreach ($want in 'RUNCI Release HardwareUnit', 'RUNCI Release HardwareIntegration', 'INSTALL Release', 'PREFLIGHT') { if ($r.Calls -notcontains $want) { $lsBad += "$($sc.Id): '$want' never happened -- $(Format-Orch $r)" } }
    if (@($r.Calls | Where-Object { $_ -like 'RUNCI Debug *' }).Count -ne 0) { $lsBad += "$($sc.Id): Debug suites ran against a driver that was not built/installed" }
    if ($r.Exit -ne 1) { $lsBad += "$($sc.Id): exit $($r.Exit), expected 1 (nonpassing)" }
    if (-not $rep) { $lsBad += "$($sc.Id): no local-suites-report.json"; continue }
    $inv = @($rep.inventory)
    $dbgNe = @($inv | Where-Object { $_.Configuration -eq 'Debug' -and $_.Verdict -eq 'NOT_EXECUTED' -and $_.Category -eq 'Failure' -and -not $_.Executed -and $_.Reason -match $sc.Why })
    if (($dbgNe | ForEach-Object { $_.Suite } | Sort-Object) -join ',' -ne 'HardwareIntegration,HardwareUnit') { $lsBad += "$($sc.Id): Debug suites not recorded NOT_EXECUTED with the $($sc.Why) reason: $(@($inv | Where-Object { $_.Configuration -eq 'Debug' } | ForEach-Object { "$($_.Suite)=$($_.Verdict) '$($_.Reason)'" }) -join '; ')" }
    foreach ($v in 'FAILED(TIMEOUT)', 'INFRA_FAILURE') { if (@($inv | Where-Object { $_.Configuration -eq 'Release' -and $_.Suite -eq 'HardwareUnit' -and $_.Verdict -eq $v }).Count -ne 1) { $lsBad += "$($sc.Id): Release HardwareUnit $v row missing from the report" } }
    if ($rep.stopped) { $lsBad += "$($sc.Id): report says stopped: $($rep.stopped)" }
}
tc_check 'TEST-LOCALSUITES-033-failed-first-configuration-never-stops-the-next-and-every-failure-stays-in-the-report' ($lsBad.Count -eq 0) ($lsBad -join ' ### ')

# 034: FullSuite - a failed Debug driver build does not stop Debug's offline suites, the Release configuration, a failed
#      Release suite or the per-program loop; the Debug hardware suites are NOT_EXECUTED with the reason; the per-program
#      loop's failures are part of the summary; the run exits nonpassing.
$ft = New-OrchTree 'fsTree' 'FullSuite.ps1'
# PR #551 review r4854548189: the tree carries the optional-suite fixture (OptProbe) as its tests/Registry.json and the real
# shared reader; its runner stubs read that registry and log the declared suites, so the call log proves which registry the
# tree saw before it proves that FullSuite schedules the mandatory suites and leaves OptProbe out.
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1') (Join-Path $ft 'tools\lib\AvbTestRegistry.ps1')
$fx34 = (Read-AvbTestRegistry).Registry; & $optProbeFixture $fx34
New-Item -ItemType Directory -Path (Join-Path $ft 'tests') -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $ft 'tests\Registry.json'), (ConvertTo-Json -InputObject $fx34 -Depth 40), (New-Object System.Text.UTF8Encoding($false)))
foreach ($stub in 'Run-Tests-CI.ps1', 'Run-Tests-Elevated.ps1') {
    $sp = Join-Path $ft "tools\test\$stub"; $sl = @(Get-Content -LiteralPath $sp)
    $probe = '. (Join-Path $PSScriptRoot ''..\lib\AvbTestRegistry.ps1''); $rr = Read-AvbTestRegistry; Add-Content -LiteralPath $env:ORCH_CALLS -Value (''REGISTRY '' + ((@($rr.Registry.suites) | ForEach-Object { $_.id }) -join '',''))'
    (@($sl[0], $probe) + @($sl | Select-Object -Skip 1)) | Set-Content -LiteralPath $sp -Encoding ASCII
}
$rF = Invoke-OrchTree $ft ".\tools\archive\deprecated\FullSuite.ps1; exit `$LASTEXITCODE" @{ ORCH_FAIL_DRIVER = 'Debug'; ORCH_FAIL_SUITE = 'Release/HardwareUnit'; ORCH_FAIL_PROGRAM = 'test_dummy' }
$fsBad = @()
foreach ($want in 'RUNCI Debug Unit', 'RUNCI Debug Integration', 'RUNCI Release Unit', 'RUNCI Release Integration', 'ELEVATED-SUITE Release HardwareUnit',
                  'ELEVATED-SUITE Release HardwareIntegration', 'ELEVATED-PROGRAM Release test_dummy') { if ($rF.Calls -notcontains $want) { $fsBad += "'$want' never happened" } }
if (@($rF.Calls | Where-Object { $_ -like 'ELEVATED-SUITE Debug *' }).Count -ne 0) { $fsBad += 'Debug hardware suites ran against a driver that was not built' }
if ($rF.Out -notmatch 'Debug\s+HardwareUnit[^\r\n]*NOT_EXECUTED: driver build exit 1') { $fsBad += 'Debug HardwareUnit not reported NOT_EXECUTED with the driver build exit' }
if ($rF.Out -notmatch 'Release\s+HardwareUnit\s+exit 1') { $fsBad += 'failed Release HardwareUnit missing from the summary' }
if ($rF.Out -notmatch 'program test_dummy[^\r\n]*exit 1') { $fsBad += 'per-program failure (test_dummy exit 1) missing from the summary' }
if ($rF.Exit -ne 1) { $fsBad += "exit $($rF.Exit), expected 1" }
$regLines = @($rF.Calls | Where-Object { $_ -like 'REGISTRY *' } | Select-Object -Unique)
if ($regLines.Count -ne 1 -or ($regLines[0] -split '[ ,]') -notcontains 'OptProbe') { $fsBad += "the tree's runners did not read the OptProbe fixture (registry lines: [$($regLines -join ' | ')])" }
else {
    foreach ($cfg in 'Debug', 'Release') { foreach ($s in 'Unit', 'Integration') { if ($rF.Calls -notcontains "RUNCI $cfg $s") { $fsBad += "mandatory suite $s not scheduled for $cfg" } } }
    foreach ($s in 'HardwareUnit', 'HardwareIntegration') { if ($rF.Calls -notcontains "ELEVATED-SUITE Release $s") { $fsBad += "mandatory suite $s not scheduled for Release" } }
    if (@($rF.Calls | Where-Object { $_ -match '\bOptProbe\b' -and $_ -notlike 'REGISTRY *' }).Count) { $fsBad += 'FullSuite scheduled the optional suite OptProbe' }
}
tc_check 'TEST-LOCALSUITES-034-fullsuite-continues-after-failed-build-suite-and-program-failures-stay-in-the-summary' ($fsBad.Count -eq 0) (($fsBad -join ' ### ') + ' -- ' + (Format-Orch $rF))

# 035 (#458, Q 2026-11-19): FullSuite's per-program loop skips only the identified exceptions, shows each reason (its case
#      and requirement) and records it NOT_EXECUTED in the summary; every other built program still runs.
$ft35 = New-OrchTree 'fsTree35' 'FullSuite.ps1'
foreach ($cfg in 'Debug', 'Release') {
    $bd = Join-Path $ft35 "build\tools\avb_test\x64\$cfg"; New-Item -ItemType Directory -Path $bd -Force | Out-Null
    foreach ($x in 'test_s3_sleep_wake.exe', 'test_vv_corr_001_stability.exe', 'test_other.exe') { Set-Content -LiteralPath (Join-Path $bd $x) -Value 'stub' }
}
# Build-Tests (stub) recreates its own program; these three were placed beside it beforehand and stay.
$r35 = Invoke-OrchTree $ft35 ".\tools\archive\deprecated\FullSuite.ps1; exit `$LASTEXITCODE" @{}
$b35 = @()
foreach ($cfg in 'Debug', 'Release') {
    foreach ($p in 'test_other', 'test_dummy') { if ($r35.Calls -notcontains "ELEVATED-PROGRAM $cfg $p") { $b35 += "$cfg ${p}: not run" } }
    foreach ($p in 'test_s3_sleep_wake', 'test_vv_corr_001_stability') { if ($r35.Calls -contains "ELEVATED-PROGRAM $cfg $p") { $b35 += "$cfg ${p}: identified exception was run" } }
    if ($r35.Out -notmatch "$cfg\s+program test_s3_sleep_wake[^\r\n]*NOT_EXECUTED[^\r\n]*TC-S3-002") { $b35 += "$cfg test_s3_sleep_wake: no NOT_EXECUTED summary row naming TC-S3-002" }
    if ($r35.Out -notmatch "$cfg\s+program test_vv_corr_001_stability[^\r\n]*NOT_EXECUTED[^\r\n]*24-hour") { $b35 += "$cfg test_vv_corr_001_stability: no NOT_EXECUTED summary row naming the 24-hour requirement" }
}
if ($r35.Exit -ne 1) { $b35 += "exit $($r35.Exit), expected 1 (not executed exceptions keep the run nonpassing)" }
tc_check 'TEST-LOCALSUITES-035-fullsuite-skips-only-identified-exceptions-shows-their-reason-and-runs-every-other-program' ($b35.Count -eq 0) (($b35 -join ' ### ') + ' -- ' + (Format-Orch $r35))

# --- 039 (#486): the wrapper hands the log of ITS DbgView capture to the elevated child as run context ---------------
# AVB_DBGVIEW_LOG = the capture log of this run, set in the child command exactly when -CaptureDbgView is requested; the
# same for every selection (no test name decides it); never set without a capture.  The wrapper determines the path
# before it builds the command and keeps owning (starting, stopping, evaluating) its DbgView instance.
$b39 = @()
$logQ = "C:\l\dbgview_it's_20261210.log"
$cmdA = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'test_x' -TestArgs '' -TestExecutable '' -Full $false -LogFile '' -LegacyScript 'C:\t\a.ps1' -RunCiScript 'C:\t\b.ps1' -DbgViewLog $logQ
$cmdB = New-AvbElevatedCommand -Configuration 'Release' -TestName 'Test-DebugLevelVerbosity.ps1' -TestArgs '-SkipReload' -TestExecutable '' -Full $false -LogFile 'C:\l\t.log' -LegacyScript 'C:\t\a.ps1' -RunCiScript 'C:\t\b.ps1' -DbgViewLog $logQ
$cmdC = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'test_x' -TestArgs '' -TestExecutable '' -Full $false -LogFile '' -LegacyScript 'C:\t\a.ps1' -RunCiScript 'C:\t\b.ps1'
$want = "`$env:AVB_DBGVIEW_LOG = 'C:\l\dbgview_it''s_20261210.log'; "
foreach ($c in @(@('test_x', $cmdA), @('Test-DebugLevelVerbosity.ps1', $cmdB))) {
    if ($c[1] -notmatch [regex]::Escape($want)) { $b39 += "$($c[0]): capture log not handed to the child: $($c[1])" }
    elseif ($c[1].IndexOf($want) -gt $c[1].IndexOf('try {')) { $b39 += "$($c[0]): AVB_DBGVIEW_LOG set after the test command starts" }
}
if ($cmdC -match 'AVB_DBGVIEW_LOG') { $b39 += "without a capture the child command names AVB_DBGVIEW_LOG: $cmdC" }
# STATIC: the wrapper passes the path of its own capture, computed before the command, only when -CaptureDbgView is set
$elT39 = [System.IO.File]::ReadAllText($ElevPath)
$iLog = $elT39.IndexOf('$dbgLog = Join-Path $logsDir'); $iCmd = $elT39.IndexOf('$command = New-AvbElevatedCommand')
if ($iLog -lt 0 -or $iCmd -lt 0 -or $iLog -gt $iCmd) { $b39 += 'the capture log path is not determined before the child command is built' }
if ($elT39 -notmatch 'New-AvbElevatedCommand[^\r\n]*(\r?\n[^\r\n]*)?-DbgViewLog \$\(if \(\$CaptureDbgView\) \{ \$dbgLog \} else \{ '''' \}\)') { $b39 += 'the wrapper does not pass its capture log (only with -CaptureDbgView) to New-AvbElevatedCommand' }
if ($elT39 -notmatch 'Stop-DbgViewCapture\.ps1') { $b39 += 'the wrapper no longer stops its own capture' }
tc_check 'TEST-LOCALSUITES-039-the-wrapper-hands-its-capture-log-to-the-child-as-run-context' ($b39.Count -eq 0) ($b39 -join ' ### ')

Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-LOCALSUITES: local orchestration contract violated" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-LOCALSUITES: local orchestration contract holds" -ForegroundColor Green
exit 0
