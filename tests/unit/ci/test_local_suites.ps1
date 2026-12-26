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
#   - Run-Tests-Elevated runs every selection through Run-Tests.ps1 and the shared executor (all gates; never the CI entry
#     point Run-Tests-CI.ps1) and waits for its end unless -TimeoutSeconds is given; a DbgView capture that cannot be confirmed
#     (process alive + log created) prevents the test; a capture is never claimed without a log.
# Functions are extracted by AST from the real scripts; the DbgView checks use a harmless sleeping powershell.exe
# process and temporary files - DebugView itself is never started.
#
# Modes (Q 2026-12-10, #486):
#   default       every automatable case, also from an unelevated shell: the scheduled Unit entry of tests/Registry.json.
#   -Acceptance   additionally TEST-LOCALSUITES-041, the real entry points Run-Tests-Elevated.ps1 -> Run-Tests.ps1 in a
#                 fixture without Run-Tests-CI.ps1 (Run-Tests.ps1 requires Administrator); its verdict comes from the
#                 operator's elevated run.  Registered as the invocation 'ps1:tests/unit/ci/test_local_suites.ps1
#                 -Acceptance' (arguments [-Acceptance]) without a suite membership, so no suite run selects it; the
#                 operator starts it by name:
#                     .\tools\test\Run-Tests-Elevated.ps1 -TestName test_local_suites.ps1 -TestArgs '-Acceptance' -CaptureDbgView
#                 TEST-LOCALSUITES-042 (default mode) proves that this call starts it with exactly [-Acceptance].
param([switch]$Acceptance)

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
# The fixture directory is removed however the run ends (exception, exit, Ctrl+C) - not only after the last check.
try {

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
    Import-Functions $ElevPath @('ConvertTo-AvbPsLiteral', 'Get-AvbElevatedAuthorization', 'New-AvbElevatedCommand', 'Wait-AvbDbgViewStarted', 'Get-AvbDbgViewCaptureResult',
                                 'Wait-AvbElevatedChild', 'Get-AvbLongDirectoryForm', 'ConvertTo-AvbLogFileName', 'Get-AvbElevatedLogFile', 'Get-AvbElevatedDbgViewLog')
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
# A document of a run that did not complete (#592 item 6): IN_PROGRESS (runner killed; exit code null, which [int] would read
# as 0) and INTERRUPTED (stopped; its passed records cover only what ran) are never accepted, whatever exit code was observed.
$pInc = Join-Path $Tmp 'inprogress.json'
foreach ($ov in 'IN_PROGRESS', 'INTERRUPTED') {
    $dInc = [ordered]@{ schema = 'avb-runner-results/1'; suite = 'HardwareUnit'; configuration = 'Debug'; exitCode = $(if ($ov -eq 'INTERRUPTED') { 1 } else { $null }); overall = $ov; stateHalt = ''
                        executedCount = 1; records = @((New-Rec 't_a' 'PASSED' $true -Exit 0)) }
    ($dInc | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $pInc -Encoding UTF8
    Set-Variable -Name ("a6" + $ov) -Value (Read-AvbSuiteResults -Path $pInc -Suite 'HardwareUnit' -Configuration 'Debug' -ObservedExit $(if ($ov -eq 'INTERRUPTED') { 1 } else { 0 }))
}
tc_check 'TEST-LOCALSUITES-001-missing-or-inconsistent-results-document-is-never-accepted' `
    ($a1.Ok -and -not $a2.Ok -and ($a2.Error -match 'no results document.*no exit code observed') -and -not $a3.Ok -and ($a3.Error -match 'disagrees') -and
     -not $a4.Ok -and ($a4.Error -match 'Release') -and -not $a5.Ok -and
     -not $a6IN_PROGRESS.Ok -and ($a6IN_PROGRESS.Error -match 'did not complete.*IN_PROGRESS') -and -not $a6INTERRUPTED.Ok -and ($a6INTERRUPTED.Error -match 'did not complete.*INTERRUPTED')) `
    ("ok={0} absent={1}:{2} exitMismatch={3} cfg={4} noExit={5} inProgress={6}:{7} interrupted={8}:{9}" -f $a1.Ok, $a2.Ok, $a2.Error, $a3.Ok, $a4.Ok, $a5.Ok, $a6IN_PROGRESS.Ok, $a6IN_PROGRESS.Error, $a6INTERRUPTED.Ok, $a6INTERRUPTED.Error)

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
# and every Unsafe entry stayed BLOCKED(SAFETY).  The wrapper only carries the value; the gate of the shared executor decides.
$authIssues = @()
try {
    $fwTmp = Join-Path $env:TEMP ("avb_elev_auth_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $fwTmp -Force | Out-Null
    $fakeCi = Join-Path $fwTmp 'fake-ci.ps1'; $seen = Join-Path $fwTmp 'seen.txt'
    Set-Content -LiteralPath $fakeCi -Encoding ASCII -Value @"
param([string]`$Configuration, [string]`$Suite, [string]`$TestExecutable, [string]`$TestArgs, [string]`$ResultsJson, [string]`$PriorResultsDir, [switch]`$Full, [switch]`$CollectLogs)
Set-Content -LiteralPath '$seen' -Value "[`$env:AVB_HIL_AUTHORIZE_UNSAFE]" -Encoding ASCII
`$global:LASTEXITCODE = 0
"@
    $fwArgs = @{ Configuration = 'Debug'; TestName = 'test_x'; TestArgs = ''; TestExecutable = ''; Full = $false; LogFile = ''; Suite = 'HardwareIntegration'
                 ResultsJson = ''; RunTestsScript = $fakeCi }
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
# #486 (Q 2026-12-10): every selection - also -Suite - runs through Run-Tests.ps1 (the local executor); the CI entry point
# Run-Tests-CI.ps1 is never named in the elevated command.
$cmdS = New-AvbElevatedCommand -Configuration 'Debug' -TestName "test_x --case TC-O'1" -TestArgs '' -TestExecutable '' -Full $false -LogFile 'C:\l\t.log' `
            -Suite 'HardwareUnit' -ResultsJson 'C:\r\x.json' -RunTestsScript 'C:\t\Run-Tests.ps1'
$cmdL = New-AvbElevatedCommand -Configuration 'Release' -TestName 'test_y' -TestArgs '--fast' -TestExecutable '' -Full $false -LogFile '' `
            -Suite '' -ResultsJson '' -RunTestsScript 'C:\t\Run-Tests.ps1'
$psErr = $null; [void][System.Management.Automation.Language.Parser]::ParseInput($cmdS, [ref]$null, [ref]$psErr)
tc_check 'TEST-LOCALSUITES-013-suite-reproduction-runs-through-run-tests-with-results-json' `
    (($cmdS -match [regex]::Escape("& 'C:\t\Run-Tests.ps1' -Configuration Debug -Suite HardwareUnit -TestExecutable 'test_x --case TC-O''1' -ResultsJson 'C:\r\x.json'")) -and
     ($cmdS -notmatch 'Run-Tests-CI') -and ($psErr.Count -eq 0) -and ($cmdS -match 'if \(\$null -eq \$_innerCode\) \{ \$_innerCode = 1 \}') -and
     ($cmdL -match [regex]::Escape("& 'C:\t\Run-Tests.ps1' -Configuration Release -TestExecutable 'test_y.exe' -TestArgs '--fast'"))) "suite: $cmdS | legacy: $cmdL"
# 043 (#486 Increment 4): a registered script entry - its runner key 'ps1:<script> [arguments]', a PowerShell or a Python
# script - is passed to Run-Tests.ps1 as it is: '.exe' is appended only to a program name (the former rule appended it to
# every name not ending in .ps1, so 'ps1:...ps1 -SkipReload' and 'ps1:...py' became unresolvable '...exe' names).
$cmdK = @(foreach ($k in 'ps1:tests/fx/Test-Fx.ps1 -Mode A', 'ps1:tests/fx/test_fx.py', 'ps1:tests/fx/Test-Fx.ps1') {
    New-AvbElevatedCommand -Configuration 'Debug' -TestName $k -TestArgs '' -TestExecutable '' -Full $false -LogFile '' -Suite '' -ResultsJson '' -RunTestsScript 'C:\t\Run-Tests.ps1' })
tc_check 'TEST-LOCALSUITES-043-a-registered-script-entry-reaches-run-tests-unchanged' `
    (($cmdK[0] -match [regex]::Escape("-TestExecutable 'ps1:tests/fx/Test-Fx.ps1 -Mode A'")) -and ($cmdK[1] -match [regex]::Escape("-TestExecutable 'ps1:tests/fx/test_fx.py'")) -and
     ($cmdK[2] -match [regex]::Escape("-TestExecutable 'ps1:tests/fx/Test-Fx.ps1'")) -and @($cmdK | Where-Object { $_ -match '\.exe' }).Count -eq 0) ($cmdK -join ' | ')

# 044 (#486 Increment 4, Q 2026-12-15): a generated log file name is one valid Windows file name directly in the logs
# directory, whatever name the operator gives - a registered script entry 'ps1:<script> [arguments]' (PowerShell or Python),
# a program, a reserved device name, characters Windows refuses, an overlong name - and the elevated child really writes its
# transcript there: the command New-AvbElevatedCommand builds runs (a stand-in Run-Tests.ps1 prints a marker) and the log
# exists, is readable and holds the marker.  An explicitly given valid -LogFile is used exactly as given.  (Defect seen
# 2026-12-15 10:07/10:08: the name rule kept ':' and '\', so 'logs\ps1:tests_....log' named an NTFS stream and no
# transcript was written for either run.)
$b44 = @()
try {
    $t44 = Join-Path $Tmp 'w44'; $logs44 = Join-Path $t44 'logs'; New-Item -ItemType Directory -Path $logs44 -Force | Out-Null
    $rt44 = Join-Path $t44 'Run-Tests.ps1'
    Set-Content -LiteralPath $rt44 -Encoding ASCII -Value @'
param([string]$Configuration, [string]$Suite, [string]$TestExecutable, [string]$TestArgs, [string]$ResultsJson, [string]$PriorResultsDir, [switch]$Full, [switch]$CollectLogs)
Write-Output ('STAND-IN-RAN [' + $TestExecutable + ']')
exit 0
'@
    $winBad44   = '[\x00-\x1F<>:"/\\|?*]'                       # characters a Windows file name cannot hold
    $reserved44 = '^(?i)(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])$'     # device names, also with any extension
    # The transcript runs: names that reach the elevated child as a single-quoted literal.  The name checks also cover '"'.
    $run44  = @('ps1:tests/status-generator/test_generate_readme_status.py', 'ps1:tests/integration/ioctl/Test-ISSUE328-TAS-CaseSelection.ps1 -SelectedCase TC-TAS-001',
                'ps1:tests\fx\Test-Fx.ps1', 'test_ioctl_tas.exe', 'nul.exe', 'x<y>|?*', ('t' * 300))
    $i44 = 0
    foreach ($n in @($run44) + @('q"uote')) {
        $i44++; $ts44 = '20261215_1200{0:D2}' -f $i44
        $lf44 = Get-AvbElevatedLogFile    -LogsDir $logs44 -TestName $n -Suite '' -Configuration 'Debug' -Full $false -Timestamp $ts44
        $dv44 = Get-AvbElevatedDbgViewLog -LogsDir $logs44 -TestName $n -Suite '' -Configuration 'Debug' -Full $false -Timestamp $ts44
        foreach ($p in $lf44, $dv44) {
            $short = $n.Substring(0, [Math]::Min(24, $n.Length))
            if (-not $p.StartsWith($logs44 + '\', [StringComparison]::OrdinalIgnoreCase)) { $b44 += "[$short] '$p' is not in the logs directory"; continue }
            $leaf = $p.Substring($logs44.Length + 1)
            if ($leaf -match $winBad44)                       { $b44 += "[$short] '$leaf' holds a character Windows refuses in a file name" }
            if ($leaf -match '[. ]$')                         { $b44 += "[$short] '$leaf' ends with a dot or a space" }
            if ((($leaf -split '\.', 2)[0]) -match $reserved44) { $b44 += "[$short] '$leaf' is a reserved device name" }
            if ($leaf.Length -gt 255)                         { $b44 += "[$short] '$($leaf.Substring(0,20))...' is $($leaf.Length) characters (> 255)" }
            if ($p.Length -gt 259)                            { $b44 += "[$short] the path is $($p.Length) characters (> 259, MAX_PATH)" }
            if ($leaf -notmatch [regex]::Escape($ts44))       { $b44 += "[$short] '$leaf' lost the run timestamp" }
        }
        if ($run44 -notcontains $n) { continue }
        $cmd44 = New-AvbElevatedCommand -Configuration 'Debug' -TestName $n -TestArgs '' -TestExecutable '' -Full $false -LogFile $lf44 -Suite '' -ResultsJson '' -RunTestsScript $rt44
        & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $cmd44 2>&1 | Out-Null
        $code44 = $LASTEXITCODE; $txt44 = $null
        try { if (Test-Path -LiteralPath $lf44 -PathType Leaf) { $txt44 = Get-Content -LiteralPath $lf44 -Raw } } catch { $txt44 = $null }
        if ($null -eq $txt44)                          { $b44 += "[$($n.Substring(0, [Math]::Min(24, $n.Length)))] no readable transcript at '$lf44' (child exit $code44)" }
        elseif ($txt44 -notmatch 'STAND-IN-RAN \[')    { $b44 += "[$($n.Substring(0, [Math]::Min(24, $n.Length)))] the transcript lacks the stand-in's output" }
        if ($code44 -ne 0)                             { $b44 += "[$($n.Substring(0, [Math]::Min(24, $n.Length)))] child exit $code44, expected 0" }
    }
    # The same overlong name under a logs directory given by its 8.3 short name (#592 F7; seen 2026-12-22 with TEMP =
    # C:\Users\User\cqv\LONGNA~1: no transcript for ('t' * 300), the path 259 characters short and 281 long). The name must
    # fit the path the file system resolves, and the transcript must be written. The 8.3 spelling is made here, not assumed.
    $long44 = Join-Path $t44 'longname-directory-8dot3-check\logs'; New-Item -ItemType Directory -Path $long44 -Force | Out-Null
    $short44 = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($long44).ShortPath
    if ($short44 -notmatch '~') { $b44 += "[8.3] no short name for '$long44' on this volume: the short-path case cannot be established here" }
    else {
        $lfS44 = Get-AvbElevatedLogFile -LogsDir $short44 -TestName ('t' * 300) -Suite '' -Configuration 'Debug' -Full $false -Timestamp '20261215_120099'
        $cmdS44 = New-AvbElevatedCommand -Configuration 'Debug' -TestName ('t' * 300) -TestArgs '' -TestExecutable '' -Full $false -LogFile $lfS44 -Suite '' -ResultsJson '' -RunTestsScript $rt44
        & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $cmdS44 2>&1 | Out-Null
        $codeS44 = $LASTEXITCODE
        $leafS44 = Split-Path -Leaf $lfS44
        $hitS44 = @(Get-ChildItem -LiteralPath $long44 -File | Where-Object { $_.Name -ceq $leafS44 })
        if (-not $hitS44)                                    { $b44 += "[8.3] no transcript '$leafS44' in '$long44' (given as '$short44', child exit $codeS44)" }
        elseif ($hitS44[0].FullName.Length -gt 259)          { $b44 += "[8.3] the resolved path is $($hitS44[0].FullName.Length) characters (> 259, MAX_PATH)" }
        elseif ((Get-Content -LiteralPath $hitS44[0].FullName -Raw) -notmatch 'STAND-IN-RAN \[') { $b44 += '[8.3] the transcript lacks the stand-in''s output' }
        if ((Join-Path $long44 $leafS44).Length -gt 259)     { $b44 += "[8.3] the name fits '$short44' ($($lfS44.Length) characters) but not its long form ($((Join-Path $long44 $leafS44).Length) characters)" }
        if ($codeS44 -ne 0)                                  { $b44 += "[8.3] child exit $codeS44, expected 0" }
    }
    # An explicitly given valid -LogFile (a folder and a name with spaces) is used exactly as given.
    $ex44 = Join-Path $t44 'explicit dir\my run.log'; New-Item -ItemType Directory -Path (Split-Path $ex44) -Force | Out-Null
    $cmdE44 = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'ps1:tests/fx/test_fx.py' -TestArgs '' -TestExecutable '' -Full $false -LogFile $ex44 -Suite '' -ResultsJson '' -RunTestsScript $rt44
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $cmdE44 2>&1 | Out-Null
    if (-not (Test-Path -LiteralPath $ex44 -PathType Leaf) -or ((Get-Content -LiteralPath $ex44 -Raw) -notmatch 'STAND-IN-RAN \[ps1:tests/fx/test_fx\.py\]')) { $b44 += "the explicit -LogFile '$ex44' was not written as given" }
    # The wrapper derives a name only without -LogFile, and uses these two functions for it.
    $elev44 = Get-Content -LiteralPath $ElevPath -Raw
    if ($elev44 -notmatch '(?s)if \(-not \$LogFile -and \(\$TestName -or \$Full -or \$Suite\)\) \{(?:(?!\n\}).)*?\$LogFile = Get-AvbElevatedLogFile ') { $b44 += 'Run-Tests-Elevated.ps1 does not derive the transcript name with Get-AvbElevatedLogFile only when no -LogFile is given' }
    if ($elev44 -notmatch '\$dbgLog = Get-AvbElevatedDbgViewLog ') { $b44 += 'Run-Tests-Elevated.ps1 does not name the DbgView log with Get-AvbElevatedDbgViewLog' }
} catch { $b44 += "exception: $($_.Exception.Message)" }
tc_check 'TEST-LOCALSUITES-044-a-generated-log-name-is-a-valid-windows-file-name-and-the-transcript-is-written-there' ($b44.Count -eq 0) ($b44 -join ' | ')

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

# --- 024: Run-Tests-Elevated -Suite without -TestName runs the WHOLE registered suite through Run-Tests.ps1 (#486)
#     (elevated; the DbgView handling around the child is unchanged) and carries earlier halts (-PriorResultsDir) ---
$cmdW = $null; $wErr = ''
try {
    $cmdW = New-AvbElevatedCommand -Configuration 'Release' -TestName '' -TestArgs '' -TestExecutable '' -Full $false -LogFile 'C:\l\s.log' `
                -Suite 'HardwareIntegration' -ResultsJson 'C:\r\w.json' -PriorResultsDir 'C:\r' -RunTestsScript 'C:\t\Run-Tests.ps1'
} catch { $wErr = $_.Exception.Message }
$wPsErr = $null; if ($cmdW) { [void][System.Management.Automation.Language.Parser]::ParseInput($cmdW, [ref]$null, [ref]$wPsErr) }
$elSrc = [System.IO.File]::ReadAllText($ElevPath)
tc_check 'TEST-LOCALSUITES-024-elevated-whole-suite-runs-every-registered-entry-through-run-tests-with-prior-halts' `
    (($null -ne $cmdW) -and ($cmdW -match [regex]::Escape("& 'C:\t\Run-Tests.ps1' -Configuration Release -Suite HardwareIntegration -ResultsJson 'C:\r\w.json' -PriorResultsDir 'C:\r';")) -and
     ($cmdW -notmatch ' -TestExecutable ') -and ($cmdW -notmatch 'Run-Tests-CI') -and (@($wPsErr).Count -eq 0) -and ($elSrc -notmatch '-Suite requires -TestName')) `
    $(if ($wErr) { "error: $wErr" } else { "cmd: $cmdW" })

# --- 036 (Q 2026-12-10): no deadline unless -TimeoutSeconds is given; a given value > 0 is ONE deadline for the whole call --
# The wrapper waits for the end of Run-Tests.ps1: no registry budget, no computed deadline and no report from the child ends a
# local run (the operator can still abort it).  Only an explicitly given -TimeoutSeconds > 0 bounds the call: one deadline,
# counted from the start of the wait and never restarted when the run moves on to its next test; on expiry the existing
# timeout path terminates and verifies the child's process tree (Stop-AvbProcessTree), reports TIMEOUT and still stops and
# evaluates a requested DbgView capture.  The deadline statement comes from the wrapper's syntax tree and is evaluated with and
# without the parameter; the wait itself runs against real child processes (no elevation, no driver).
$dlBad = @()
$elA = [System.Management.Automation.Language.Parser]::ParseFile($ElevPath, [ref]$null, [ref]$null)
$tp = @($elA.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'TimeoutSeconds' })
if ($tp.Count -ne 1 -or $tp[0].StaticType -ne [int] -or "$($tp[0].DefaultValue)" -ne '0') { $dlBad += "TimeoutSeconds parameter: $(if ($tp.Count) { $tp[0].Extent.Text } else { 'missing' })" }
$dlAsg = @($elA.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -ceq '$deadlineSeconds' })
if ($dlAsg.Count -ne 1) { $dlBad += "expected one top-level `$deadlineSeconds statement, found $($dlAsg.Count)" }
else {
    $dlTxt = $dlAsg[0].Right.Extent.Text
    if ($dlTxt -notmatch '\$PSBoundParameters\.ContainsKey\(''TimeoutSeconds''\)') { $dlBad += "the deadline does not distinguish a given -TimeoutSeconds: $dlTxt" }
    $dlEval = [scriptblock]::Create('param($Bound, $TimeoutSeconds) $d = ' + ($dlTxt -replace '\$PSBoundParameters\b', '$Bound') + "`n" + '$d')
    foreach ($c in @(@('not given', @{}, 0, 0), @('given 0', @{ TimeoutSeconds = 0 }, 0, 0), @('given -5', @{ TimeoutSeconds = -5 }, -5, 0),
                     @('given 4', @{ TimeoutSeconds = 4 }, 4, 4), @('given 21600 (FullSuite)', @{ TimeoutSeconds = 21600 }, 21600, 21600))) {
        $got = & $dlEval $c[1] $c[2]
        if ([long]$got -ne $c[3]) { $dlBad += "$($c[0]): deadline $got s, expected $($c[3]) s" }
    }
}
# STATIC: exactly one wait, with that value; the existing timeout path and capture record stay; nothing computes a budget.
$elT = [System.IO.File]::ReadAllText($ElevPath)
if ([regex]::Matches($elT, 'Wait-AvbElevatedChild -Process').Count -ne 1 -or $elT -notmatch 'Wait-AvbElevatedChild -Process \$childProc -DeadlineSeconds \$deadlineSeconds\r?\n') { $dlBad += 'the child is not waited for exactly once with $deadlineSeconds' }
if ($elT -notmatch 'Stop-AvbProcessTree -Process \$childProc') { $dlBad += 'the timed-out tree is no longer terminated and verified' }
foreach ($f in 'deadline', 'timeoutSeconds', 'terminationVerified') { if ($elT -notmatch "\b$f\s*=") { $dlBad += "capture record lacks $f" } }
$dlGone = @('Get-AvbElevatedBudget', 'Resolve-AvbElevatedDeadline', 'Update-AvbElevatedDeadline', 'Read-AvbObservedInventory', 'Get-AvbFilterAdapterBound', 'AVB_ELEVATED_INVENTORY_FILE') | Where-Object { $elT -match [regex]::Escape($_) }
if (@($dlGone).Count) { $dlBad += "budget or deadline computation still present: $(@($dlGone) -join ', ')" }
if (-not (Get-Command Wait-AvbElevatedChild -ErrorAction SilentlyContinue)) { $dlBad += 'Wait-AvbElevatedChild missing' }
else {
    $psExe = (Get-Command powershell.exe).Source
    # (a) not given: a child running 3 s ends on its own, its exit code intact
    $p = Start-Process $psExe -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 3; exit 7' -PassThru -WindowStyle Hidden; $null = $p.Handle
    $sw = [System.Diagnostics.Stopwatch]::StartNew(); $w = Wait-AvbElevatedChild -Process $p -DeadlineSeconds 0; $el = $sw.Elapsed.TotalSeconds
    if (-not $w.Exited -or $p.ExitCode -ne 7 -or $el -lt 2.5) { $dlBad += "no deadline: exited=$($w.Exited) exit=$($p.ExitCode) after $([Math]::Round($el, 1)) s" }
    # (b) given 4 s: the child runs two 'tests' one after the other (2 s, then 20 s); the one deadline ends the call during the
    # second (a deadline restarted at the second test would end it 2 s or more later), then the existing timeout path.
    $p = Start-Process $psExe -ArgumentList '-NoProfile', '-Command', "& '$psExe' -NoProfile -Command 'Start-Sleep -Seconds 2'; & '$psExe' -NoProfile -Command 'Start-Sleep -Seconds 20'; exit 0" -PassThru -WindowStyle Hidden; $null = $p.Handle
    $sw = [System.Diagnostics.Stopwatch]::StartNew(); $w = Wait-AvbElevatedChild -Process $p -DeadlineSeconds 4; $el = $sw.Elapsed.TotalSeconds
    $kids = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" -ErrorAction SilentlyContinue | ForEach-Object { [int]$_.ProcessId })
    $term = Stop-AvbProcessTree -Process $p
    $alive = @($kids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
    if ($w.Exited -or $el -lt 3.9 -or $el -ge 6) { $dlBad += "deadline 4 s: exited=$($w.Exited) after $([Math]::Round($el, 1)) s (one deadline for the call)" }
    if (-not $term.Ok -or -not $p.HasExited -or $kids.Count -lt 1 -or $alive.Count -gt 0) { $dlBad += "timeout path: termination '$($term.Detail)', root exited $($p.HasExited), child processes $($kids.Count), still alive $($alive.Count)" }
}
tc_check 'TEST-LOCALSUITES-036-the-wrapper-waits-for-run-tests-and-only-a-given-timeout-is-one-deadline-for-the-call' ($dlBad.Count -eq 0) ($dlBad -join ' ### ')

# --- 037 (Q 2026-12-10): a registry budget never ends a local run; no budget is reported to the wrapper -------------------
# Run-Tests.ps1 requests WaitForProcessEnd from the shared executor: an item's registry budget is reported, not enforced, and
# the test process gets no time limit ([double]::PositiveInfinity, TEST-NATIVE-EXIT-028).  The CI entry point keeps its timeout
# policy (it never requests WaitForProcessEnd).  Behaviour: the real executor in an isolated fixture WITHOUT Run-Tests-CI.ps1
# (New-AvbFxTree, shared with 041): a harmless script of a suite declared only there with a 2 s default runs 6 s and writes its
# completion marker right before its regular end.  With the local request it reaches the marker, PASSED, exit 0; with the
# executor's CI policy the same budget ends it as FAILED(TIMEOUT) before the marker (the budget is real).
function New-AvbFxTree([string]$Name) {
    $t = Join-Path $Tmp $Name
    foreach ($d in 'tools\test', 'tools\lib', 'tests\fx', 'src', 'include', 'logs', 'build\tools\avb_test\x64\Debug', '.github\skills\DbgView') { New-Item -ItemType Directory -Path (Join-Path $t $d) -Force | Out-Null }
    foreach ($f in 'Run-Tests.ps1', 'Run-Tests-Elevated.ps1', 'Convert-Logs-To-JUnit.ps1') { Copy-Item (Join-Path $RepoRoot "tools\test\$f") (Join-Path $t "tools\test\$f") }
    Get-ChildItem (Join-Path $RepoRoot 'tools\lib') -Filter '*.ps1' | Where-Object { $_.Name -ne 'Lib-AvbLifecycle.ps1' } | ForEach-Object { Copy-Item $_.FullName (Join-Path $t "tools\lib\$($_.Name)") }
    # The lifecycle snapshot queries the installed driver; the fixture has none to observe.
    "function Get-AvbLifecycleSnapshot { return `$null }`r`nfunction Write-LifecycleDiff { param(`$Before, `$After, `$Label) return `$false }" | Set-Content (Join-Path $t 'tools\lib\Lib-AvbLifecycle.ps1') -Encoding UTF8
    Copy-Item (Join-Path $RepoRoot 'src\avb_integration_fixed.c') (Join-Path $t 'src\avb_integration_fixed.c')
    Copy-Item (Join-Path $RepoRoot 'include\intel_pci_ids.h') (Join-Path $t 'include\intel_pci_ids.h')
    # Harmless tests.  Each start appends one line to tests\fx\order.log with the argument vector it received.
    # fx_args.ps1 (no param block: $args is the vector as received); fx_argv.exe (a console program built here);
    # fx_long.ps1: START, its work, then the completion marker immediately before its regular end (fx-long.log).
    @('Add-Content -LiteralPath (Join-Path $PSScriptRoot ''order.log'') -Value (''SCRIPT '' + ((@($args) | ForEach-Object { "[$_]" }) -join ''|''))',
      # A migrated test (#592): with a journal from the executor it reports through the shared writer, else as text.
      'if ($env:AVB_TEST_JOURNAL) { . (Join-Path $PSScriptRoot ''..\..\tools\lib\AvbTestReport.ps1''); $r = New-AvbTestReport -Program ''fx_args''; Write-AvbReportInit $r ''SUCCESS''; Start-AvbReportCase $r ''TEST-FX-ARGS-001''; Complete-AvbReportCase $r ''PASS'' -Reason ''arguments received''; Write-AvbReportCleanup $r ''NOT_REQUIRED'' ''NO''; exit (Complete-AvbTestReport $r) }',
      'Write-Host ''  [PASS] TEST-FX-ARGS-001: arguments received''', 'exit 0') | Set-Content (Join-Path $t 'tests\fx\fx_args.ps1') -Encoding UTF8
    @('param([string]$Label, [int]$Seconds = 6)', '$log = Join-Path $PSScriptRoot ''fx-long.log''',
      'Add-Content -LiteralPath (Join-Path $PSScriptRoot ''order.log'') -Value "LONG [$Label]"',
      # The results document as the executor left it before this item (#592: saved after every item).
      'foreach ($g in (Join-Path $PSScriptRoot ''..\..\results-*.json''), (Join-Path $PSScriptRoot ''..\..\logs\*-results.json'')) { Get-ChildItem $g -ErrorAction SilentlyContinue | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $PSScriptRoot (''snap-'' + $_.Name)) -Force } }',
      'Add-Content -LiteralPath $log -Value ("START [{0}] {1}" -f $Label, (Get-Date).ToUniversalTime().ToString(''o''))', 'Write-Host "FX-LONG-START [$Label]"',
      'Start-Sleep -Seconds $Seconds',
      'Write-Host ''  [PASS] TEST-FX-LONG-001: ran to its own end''', 'Write-Host "FX-LONG-END [$Label]"',
      'Add-Content -LiteralPath $log -Value ("END [{0}] {1}" -f $Label, (Get-Date).ToUniversalTime().ToString(''o''))', 'exit 0') |
        Set-Content (Join-Path $t 'tests\fx\fx_long.ps1') -Encoding UTF8
    $cs = @'
using System; using System.IO;
public static class FxArgv {
    public static int Main(string[] a) {
        string log = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, @"..\..\..\..\..\tests\fx\order.log"));
        string line = "EXE";
        for (int i = 0; i < a.Length; i++) { line += (i == 0 ? " " : "|") + "[" + a[i] + "]"; }
        File.AppendAllText(log, line + Environment.NewLine);
        Console.WriteLine("  [PASS] TEST-FX-ARGV-001: arguments received");
        return 0;
    }
}
'@
    Add-Type -TypeDefinition $cs -OutputAssembly (Join-Path $t 'build\tools\avb_test\x64\Debug\fx_argv.exe') -OutputType ConsoleApplication
    $inv = { param([string]$Key, [string[]]$A, [object[]]$Suites, $Timeout = $null) [ordered]@{ id = $Key; runnerKey = $Key; arguments = @($A); suiteMemberships = @($Suites)
        executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $Timeout; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [ordered]@{ issueRefs = @(486) } } }
    $in = { param([string]$S, [int]$O) [ordered]@{ suiteId = $S; disposition = 'scheduled'; order = $O } }
    # FxBudget (declared only here, 2 s default): script, executable, long script in that order; FxTimeout: one 60 s run;
    # only fx_long runs under the 2 s default - the script and the executable carry their own 60 s budget (#592 F7: fx_args
    # measured 0.95-0.98 s of its 2 s, and once in four runs went over it).
    # Unit: two variants of the executable (a named variant starts only itself).  No suite: two variants of the script
    # (042, 041 (a)), started only when named exactly, each with its registered vector.
    $reg = [ordered]@{ schemaVersion = 1
        suites = @([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'Integration'; defaultTimeoutSeconds = 120 }, [ordered]@{ id = 'HardwareUnit'; defaultTimeoutSeconds = 300 },
                   [ordered]@{ id = 'HardwareIntegration'; defaultTimeoutSeconds = 600 }, [ordered]@{ id = 'FxBudget'; defaultTimeoutSeconds = 2 }, [ordered]@{ id = 'FxTimeout'; defaultTimeoutSeconds = 2 })
        programs = @(
            [ordered]@{ id = 'tests/fx/fx_args.ps1'; kind = 'script'; script = 'tests/fx/fx_args.ps1'; invocations = @(
                (& $inv 'ps1:tests/fx/fx_args.ps1 order' @('-Label', 'two words') @((& $in 'FxBudget' 1)) 60),
                (& $inv 'ps1:tests/fx/fx_args.ps1 -Acceptance' @('-Acceptance') @()),
                (& $inv 'ps1:tests/fx/fx_args.ps1 -Label "two words"' @('-Label', 'two words') @())) }
            [ordered]@{ id = 'fx_argv'; kind = 'executable'; artifact = [ordered]@{ id = 'fx_argv'; fileName = 'fx_argv.exe'; buildTargetId = 'fx_argv'; classification = $null }
                build = [ordered]@{ targets = @([ordered]@{ id = 'fx_argv'; properties = [ordered]@{ Name = 'fx_argv'; Type = 'cl'; Source = 'tests/fx/fx_argv.c'; Output = 'fx_argv.exe'; Includes = ''; Description = 'TEST-LOCALSUITES fixture' } }) }
                invocations = @((& $inv 'fx_argv --order' @('--order', 'with space') @((& $in 'FxBudget' 2)) 60),
                                (& $inv 'fx_argv --variant a' @('--variant', 'a') @((& $in 'Unit' 1))),
                                (& $inv 'fx_argv --variant b' @('--variant', 'b') @((& $in 'Unit' 2)))) }
            [ordered]@{ id = 'tests/fx/fx_long.ps1'; kind = 'script'; script = 'tests/fx/fx_long.ps1'; invocations = @(
                (& $inv 'ps1:tests/fx/fx_long.ps1 budget' @('-Label', 'over budget') @((& $in 'FxBudget' 3))),
                (& $inv 'ps1:tests/fx/fx_long.ps1 hang' @('-Label', 'past the deadline', '-Seconds', '60') @((& $in 'FxTimeout' 1)))) }) }
    [System.IO.File]::WriteAllText((Join-Path $t 'tests\Registry.json'), (ConvertTo-Json -InputObject $reg -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    # The executor as Run-Tests.ps1 loads it (fresh module, no exported function), in its own process without CI variables.
    @('param([string]$Suite, [string]$Policy, [string]$Results)',
      'foreach ($k in ''GITHUB_ACTIONS'', ''GITHUB_ENV'', ''AVB_HIL_EXPECTED_REVISION'', ''AVB_TEST_SANDBOX'', ''AVB_HIL_TARGET_DID'') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }',
      '$ErrorActionPreference = ''Stop''',
      '$exec = New-Module -Name AvbTestExecution -ArgumentList (Join-Path $PSScriptRoot ''tools\lib\AvbTestExecution.ps1'') -ScriptBlock { param([string]$Lib) $ErrorActionPreference = ''Stop''; . $Lib; Export-ModuleMember -Function @() }',
      '$o = @{ Configuration = ''Debug''; Suite = $Suite; Tests = @(); LogsDir = (Join-Path $PSScriptRoot "logs\$Policy"); ResultsJson = $Results; LocalDiagnostic = $true; ExecutionContext = $Policy',
      '        WaitForProcessEnd = ($Policy -eq ''local''); Producer = ''tests/unit/ci/test_local_suites.ps1 fixture'' }',
      '$r = & $exec { param($x) Invoke-AvbTestRun -Options $x } $o',
      'exit $(if ($null -ne $r.ExitCode) { [int]$r.ExitCode } else { 97 })') | Set-Content (Join-Path $t 'run-executor.ps1') -Encoding UTF8
    return $t
}
# The canonical long form of an existing path.  One directory has two spellings on Windows when 8.3 names exist: %TEMP% on
# GitHub-hosted runners is C:\Users\RUNNER~1\..., while a script started from it sees its $PSScriptRoot in the long form
# (CI run 51137189500, TEST-LOCALSUITES-037).  Paths are compared in this form only, never as text of either spelling; a
# path that does not exist is returned unchanged and so matches nothing that exists.
if (-not ('AvbFxLongPath' -as [type])) {
    Add-Type -TypeDefinition 'using System; using System.Text; using System.Runtime.InteropServices; public static class AvbFxLongPath { [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern uint GetLongPathNameW(string s, StringBuilder l, uint n); public static string Get(string p) { var b = new StringBuilder(32768); uint n = GetLongPathNameW(p, b, (uint)b.Capacity); return (n == 0 || n >= b.Capacity) ? p : b.ToString(); } }'
}
function ConvertTo-AvbFxLongPath([string]$Path) { return [AvbFxLongPath]::Get([System.IO.Path]::GetFullPath($Path)).TrimEnd('\') }
function Invoke-AvbFxExecutor([string]$Tree, [string]$Suite, [string]$Policy) {
    $res = Join-Path $Tree "results-$Policy.json"
    $log = Join-Path $Tree 'tests\fx\fx-long.log'; $ord = Join-Path $Tree 'tests\fx\order.log'; Remove-Item -LiteralPath $log, $ord -ErrorAction SilentlyContinue
    $snapF = Join-Path $Tree "tests\fx\snap-results-$Policy.json"; Remove-Item -LiteralPath $snapF -ErrorAction SilentlyContinue
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File (Join-Path $Tree 'run-executor.ps1') -Suite $Suite -Policy $Policy -Results $res 2>&1 | Out-String
    $ec = $LASTEXITCODE
    $doc = $null; try { $doc = Get-Content -LiteralPath $res -Raw | ConvertFrom-Json } catch { }
    $rec = @(if ($doc) { $doc.records | Where-Object { $_.executed } })
    $marks = @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log })
    $snap = $null; try { $snap = Get-Content -LiteralPath $snapF -Raw | ConvertFrom-Json } catch { }
    return @{ Exit = $ec; Out = $out; Records = $rec; Marks = $marks; Seconds = $sw.Elapsed.TotalSeconds; Order = @(if (Test-Path -LiteralPath $ord) { Get-Content -LiteralPath $ord })
              Doc = $doc; Snapshot = $snap; Logs = (Join-Path $Tree "logs\$Policy") }
}
$rcBad = @()
$libP = Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1'
$libT = [System.IO.File]::ReadAllText($libP); $rtT = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test\Run-Tests.ps1')); $ciT = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'))
if ($libT -notmatch '(?s)if \(\$WaitForProcessEnd\) \{.{0,600}?\$script:itemTimeoutSeconds = \[double\]::PositiveInfinity') { $rcBad += 'the executor does not lift the item timeout when WaitForProcessEnd is requested' }
if ($libT -notmatch 'Invoke-AvbTestProcess [^\r\n]*-TimeoutSeconds \$itemTimeoutSeconds') { $rcBad += 'the executor does not start the test with the item timeout' }
if ($rtT -notmatch '\$options = @\{[^}]*WaitForProcessEnd = \$true') { $rcBad += 'Run-Tests.ps1 does not request WaitForProcessEnd' }
if ($ciT -match 'WaitForProcessEnd') { $rcBad += 'Run-Tests-CI.ps1 requests WaitForProcessEnd (its timeout policy stays)' }
foreach ($f in @($libP, (Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'), (Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'), $ElevPath, (Join-Path $RepoRoot 'tools\lib\NativeExit.ps1'))) {
    $t = [System.IO.File]::ReadAllText($f)
    foreach ($tok in 'AVB_ELEVATED_INVENTORY_FILE', 'Write-AvbObservedInventory', 'Read-AvbObservedInventory') { if ($t -match $tok) { $rcBad += "$([System.IO.Path]::GetFileName($f)) still names $tok" } }
}
$fx37 = New-AvbFxTree 'fx37'
if (Test-Path -LiteralPath (Join-Path $fx37 'tools\test\Run-Tests-CI.ps1')) { $rcBad += 'the fixture contains Run-Tests-CI.ps1' }
$loc = Invoke-AvbFxExecutor $fx37 'FxBudget' 'local'
$st = @($loc.Marks | Where-Object { $_ -like 'START *' }); $en = @($loc.Marks | Where-Object { $_ -like 'END *' })
$dur = if ($st.Count -eq 1 -and $en.Count -eq 1) { ([datetime]::Parse(($en[0] -split ' ')[-1]) - [datetime]::Parse(($st[0] -split ' ')[-1])).TotalSeconds } else { -1 }
$order37 = 'SCRIPT [-Label]|[two words] / EXE [--order]|[with space] / LONG [over budget]'
if ($loc.Exit -ne 0 -or $loc.Records.Count -ne 3 -or @($loc.Records | Where-Object { $_.verdict -ne 'PASSED' -or $_.exitCode -ne 0 }).Count -ne 0 -or ($loc.Order -join ' / ') -cne $order37 -or
    $en.Count -ne 1 -or $en[0] -notlike 'END `[over budget`] *' -or $dur -lt 4 -or
    $loc.Out -notmatch 'registry budget 2s not enforced') {
    $rcBad += "local policy: exit $($loc.Exit), started [$($loc.Order -join ' / ')], records $(@($loc.Records | ForEach-Object { "$($_.entry)=$($_.verdict)/$($_.exitCode)" }) -join ','), marks [$($loc.Marks -join ' | ')], test ran $([Math]::Round($dur, 1)) s; $((($loc.Out -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 6) -join ' | ')"
}
$ci = Invoke-AvbFxExecutor $fx37 'FxBudget' 'ci'
# The measured duration of every item under both policies (#592 F7: once in four runs a fixture item went just over the
# 2 s FxBudget default). Information only: it changes no verdict of this check.
$dur37 = { param($R) @($R.Records | ForEach-Object { "$(($_.entry -split ' ')[0] -replace '^ps1:tests/fx/', '')=$($_.durationSeconds)/$(if ($_.budget) { $_.budget.authorizedSeconds })" }) -join ', ' }
Write-Host ('  [INFO] TEST-LOCALSUITES-037 item duration (s) / budget: local {0}; ci {1}' -f (& $dur37 $loc), (& $dur37 $ci))
if ($ci.Exit -eq 0 -or $ci.Records.Count -ne 3 -or @($ci.Records | Where-Object { $_.entry -like '*fx_long*' -and $_.verdict -eq 'FAILED(TIMEOUT)' }).Count -ne 1 -or
    @($ci.Records | Where-Object { $_.entry -notlike '*fx_long*' -and $_.verdict -eq 'PASSED' }).Count -ne 2 -or @($ci.Marks | Where-Object { $_ -like 'END *' }).Count -ne 0) {
    $rcBad += "CI policy: exit $($ci.Exit), records $(@($ci.Records | ForEach-Object { "$($_.entry)=$($_.verdict)" }) -join ','), marks [$($ci.Marks -join ' | ')]"
}
# Shared report section (#592, DES-C-TEST-011 4.1 and 6.5), the same for both policies: one journal per item in the logs,
# named to the test only through AVB_TEST_JOURNAL; the executor's dispatch and process records; the canonical invocation
# report of every item (a migrated test by its records, the others LEGACY_TEXT); run provenance with the evidence class of
# the results document and no CI fields outside CI; the document saved after every item (IN_PROGRESS) and completed at
# the end. A local budget overrun is recorded (budgetExceeded), the CI budget ends the process (TIMEOUT, tree ended).
$want592 = @{
    local = 'ps1:tests/fx/fx_args.ps1|avb-test-record/1|PASSED|EXITED:0|tree=|over=False|complete=True / fx_argv|LEGACY_TEXT|PASSED|EXITED:0|tree=|over=False|complete=True / ps1:tests/fx/fx_long.ps1|LEGACY_TEXT|PASSED|EXITED:0|tree=|over=True|complete=True'
    ci    = 'ps1:tests/fx/fx_args.ps1|avb-test-record/1|PASSED|EXITED:0|tree=|over=False|complete=True / fx_argv|LEGACY_TEXT|PASSED|EXITED:0|tree=|over=False|complete=True / ps1:tests/fx/fx_long.ps1|LEGACY_TEXT|ERROR|TIMEOUT:|tree=True|over=True|complete=True' }
foreach ($pr in @(@{ R = $loc; P = 'local' }, @{ R = $ci; P = 'ci' })) {
    $d = $pr.R.Doc; $rep = if ($d -and $d.PSObject.Properties['report']) { $d.report } else { $null }
    if ($null -eq $rep) { $rcBad += "report ($($pr.P)): the results document has no report section"; continue }
    $got = @(@($rep.invocations) | ForEach-Object { '{0}|{1}|{2}|{3}:{4}|tree={5}|over={6}|complete={7}' -f (($_.Entry -split ' ')[0]), $_.Model, $_.Outcome, $_.Process.state, $_.Process.exitCode,
                                                     $_.Process.treeEnded, $_.Process.budgetExceeded, $_.EvidenceComplete }) -join ' / '
    if ($got -cne $want592[$pr.P]) { $rcBad += "report ($($pr.P)) invocations:`n      got  $got`n      want $($want592[$pr.P])" }
    # Ownership and uniqueness on canonical long paths: each journal exists, lies in THIS run's logs directory, and no two
    # items share one file under any spelling.
    $logsL = (ConvertTo-AvbFxLongPath $pr.R.Logs) + '\'
    $jr = @(@($rep.invocations) | Where-Object { -not $_.Journal -or -not (Test-Path -LiteralPath $_.Journal) -or -not (ConvertTo-AvbFxLongPath $_.Journal).StartsWith($logsL, [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { "$($_.Entry)=$($_.Journal)" })
    $jl = @(@($rep.invocations) | Where-Object { $_.Journal } | ForEach-Object { ConvertTo-AvbFxLongPath $_.Journal })
    if ($jr.Count -or @($jl | Sort-Object -Unique).Count -ne @($rep.invocations).Count) { $rcBad += "report ($($pr.P)): journals not one per item in $logsL : $($jr -join ', ') (canonical: $($jl -join ', '))" }
    $run = $rep.run
    if ($rep.reportModel -ne 'avb-test-report/1' -or $rep.reportStatus -ne 'COMPLETE' -or $null -eq $run -or $run.evidenceClass -ne $d.evidenceClass -or $run.evidenceClass -eq 'ci' -or
        $null -ne $run.ci -or $run.acceptanceRule -ne 'ALL_REQUIRED_FAILURES_BLOCK' -or $run.configuration -ne 'Debug' -or $run.suite -ne 'FxBudget' -or
        # hardware-independent scope: no driver identity, not applicable (operator 2026-12-22), no HIL upstream run
        $run.scope -cne 'HARDWARE_INDEPENDENT' -or $null -eq $run.driver -or $run.driver.applicability -cne 'NOT_APPLICABLE' -or $null -ne $run.driver.installedSha256 -or
        $null -ne $run.driver.stagedSha256 -or $run.PSObject.Properties['driverSha256'] -or $null -ne $run.upstream) {
        $rcBad += "report ($($pr.P)): model $($rep.reportModel), status $($rep.reportStatus), run $($run | ConvertTo-Json -Compress -Depth 3)" }
    $sn = $pr.R.Snapshot
    $snInv = if ($sn -and $sn.PSObject.Properties['report']) { @($sn.report.invocations).Count } else { -1 }
    if ($null -eq $sn -or $sn.overall -ne 'IN_PROGRESS' -or $snInv -ne 2 -or $sn.report.reportStatus -ne 'IN_PROGRESS') {
        $rcBad += "report ($($pr.P)): the document was not saved after each item: at the start of the third item overall '$(if ($sn) { $sn.overall })', invocations $snInv" }
}
# Source identity of every run (#592, provenance contract; operator 2026-12-22): a local -TestName or Unit run records the
# revision it ran and whether tracked files differed, in the results document and in the report's run, not only a
# hardware suite.  The fixture is its own git repository: clean, then with one tracked file changed.
$fxg = New-AvbFxTree 'fx49'
# git's stderr is not redirected: Windows PowerShell would turn a warning into a terminating error under 'Stop'.
$gq = { param([string[]]$A) $o = & git -C $fxg -c core.autocrlf=false -c core.safecrlf=false @A; if ($LASTEXITCODE -ne 0) { throw "git $($A -join ' ') exit $LASTEXITCODE" }; $o }
$null = & $gq @('init', '-q'); $null = & $gq @('add', '-A'); $null = & $gq @('-c', 'user.name=fixture', '-c', 'user.email=fixture@invalid', 'commit', '-q', '-m', 'fixture')
$head49 = [string](& $gq @('rev-parse', 'HEAD')).Trim()
$src49 = @()
foreach ($dirty in $false, $true) {
    if ($dirty) { Add-Content -LiteralPath (Join-Path $fxg 'tests\fx\fx_args.ps1') -Value '# tracked change' }
    $r49 = Invoke-AvbFxExecutor $fxg 'Unit' 'local'
    $d49 = $r49.Doc
    $src49 += '{0}:{1}/{2}|run {3}/{4}' -f $(if ($dirty) { 'dirty' } else { 'clean' }), $(if ($d49 -and $d49.source) { $d49.source.revision } else { '-' }), $(if ($d49 -and $d49.source) { $d49.source.dirty } else { '-' }),
        $(if ($d49 -and $d49.PSObject.Properties['report']) { $d49.report.run.sourceRevision } else { '-' }), $(if ($d49 -and $d49.PSObject.Properties['report']) { $d49.report.run.sourceDirty } else { '-' })
}
$want49 = "clean:$head49/False|run $head49/False dirty:$head49/True|run $head49/True"
if (($src49 -join ' ') -cne $want49) { $rcBad += "source identity of a local Unit run:`n      got  $($src49 -join ' ')`n      want $want49" }
tc_check 'TEST-LOCALSUITES-037-a-registry-budget-never-ends-a-local-run-and-no-budget-is-reported' ($rcBad.Count -eq 0) ($rcBad -join ' ### ')
# --- 047 (#486 AC-16/17, Increment 6, Q 2026-12-15): a suite's default timeout is read from the registry by every policy ---
# The fixture tree of 037 with one canonical change only: suites[Unit].defaultTimeoutSeconds 60 -> 2 in its registry, and
# the long fixture script (6 s) also a Unit member.  No other file is edited.  The real executor, as Run-Tests-CI.ps1 and
# Run-Tests.ps1 load it:
#   (ci)    the Unit run reports "Timeout/test : 2s" and ends the long script with FAILED(TIMEOUT), the two short entries
#           PASSED - the suite default comes from the registry, not from a list of the executor's own (before: 60 s);
#   (local) the same Unit run waits for the end of every process: all PASSED, and the budget it reports for the long
#           script is the registry's 2 s ("registry budget 2s not enforced").
$b47 = @()
try {
    $fx47 = New-AvbFxTree 'fx47'
    $rp47 = Join-Path $fx47 'tests\Registry.json'
    $reg47 = Get-Content -LiteralPath $rp47 -Raw | ConvertFrom-Json
    $u47 = @($reg47.suites | Where-Object { $_.id -ceq 'Unit' })
    if ($u47.Count -ne 1) { throw 'the fixture registry declares no Unit suite' }
    $u47[0].defaultTimeoutSeconds = 2
    $long47 = @(@($reg47.programs | ForEach-Object { @($_.invocations) }) | Where-Object { $_.runnerKey -ceq 'ps1:tests/fx/fx_long.ps1 budget' })
    if ($long47.Count -ne 1) { throw 'the fixture registry has no long budget invocation' }
    $long47[0].suiteMemberships = @(@($long47[0].suiteMemberships) + @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 3 }))
    [System.IO.File]::WriteAllText($rp47, (ConvertTo-Json -InputObject $reg47 -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    $ci47 = Invoke-AvbFxExecutor $fx47 'Unit' 'ci'
    $longCi = @($ci47.Records | Where-Object { $_.entry -like '*fx_long*' })
    $shortCi = @($ci47.Records | Where-Object { $_.entry -notlike '*fx_long*' })
    if ($ci47.Out -notmatch 'Timeout/test\s*:\s*2s\b') { $b47 += "(ci) the run header does not report the registry's 2 s: $((($ci47.Out -split "`n") | Where-Object { $_ -match 'Timeout/test' }) -join ' | ')" }
    if ($longCi.Count -ne 1 -or $longCi[0].verdict -cne 'FAILED(TIMEOUT)') { $b47 += "(ci) long script: $(if ($longCi.Count -eq 1) { $longCi[0].verdict } else { "$($longCi.Count) records" }), expected FAILED(TIMEOUT) under the registry's 2 s Unit default" }
    if ($shortCi.Count -ne 2 -or @($shortCi | Where-Object { $_.verdict -cne 'PASSED' }).Count) { $b47 += "(ci) short entries: $(@($shortCi | ForEach-Object { "$($_.entry)=$($_.verdict)" }) -join ', '), expected two PASSED" }
    $loc47 = Invoke-AvbFxExecutor $fx47 'Unit' 'local'
    if ($loc47.Exit -ne 0 -or $loc47.Records.Count -ne 3 -or @($loc47.Records | Where-Object { $_.verdict -cne 'PASSED' }).Count) { $b47 += "(local) exit $($loc47.Exit), records $(@($loc47.Records | ForEach-Object { "$($_.entry)=$($_.verdict)" }) -join ', '), expected three PASSED" }
    if ($loc47.Out -notmatch 'fx_long\.ps1 registry budget 2s not enforced') { $b47 += "(local) the reported budget of the long script is not the registry's 2 s: $((($loc47.Out -split "`n") | Where-Object { $_ -match 'registry budget' }) -join ' | ')" }
} catch { $b47 += "exception: $($_.Exception.Message)" }
tc_check 'TEST-LOCALSUITES-047-a-suite-default-timeout-comes-from-the-registry-under-every-policy' ($b47.Count -eq 0) ($b47 -join ' ### ')
# --- 048 (#486 AC-16/17 class 1a, Q 2026-12-15): a registered argument value reaches the started test unchanged ---
# The fixture tree of 037; one canonical change only, in its registry: the Unit invocation 'fx_argv --variant b' gives the
# value 'b48' (arguments, and runnerKey/id as the key of the new vector).  The real executor, as Run-Tests.ps1 loads it:
#   (a) the Unit run starts fx_argv.exe with [--variant]|[b48] (order.log, written by the started program), records the
#       new key PASSED, and neither starts nor records the old value;
#   (b) discriminator: the same change with the key left at 'fx_argv --variant b' - the program still receives
#       [--variant]|[b48], so the vector comes from the registered arguments, not from the key text.
$b48 = @()
try {
    foreach ($case in 'a', 'b') {
        $fx48 = New-AvbFxTree "fx48$case"
        $rp48 = Join-Path $fx48 'tests\Registry.json'
        $reg48 = Get-Content -LiteralPath $rp48 -Raw | ConvertFrom-Json
        $v48 = @(@($reg48.programs | ForEach-Object { @($_.invocations) }) | Where-Object { $_.runnerKey -ceq 'fx_argv --variant b' })
        if ($v48.Count -ne 1) { throw 'the fixture registry has no invocation fx_argv --variant b' }
        $v48[0].arguments = @('--variant', 'b48')
        $key48 = if ($case -eq 'a') { 'fx_argv --variant b48' } else { 'fx_argv --variant b' }
        $v48[0].runnerKey = $key48; $v48[0].id = $key48
        [System.IO.File]::WriteAllText($rp48, (ConvertTo-Json -InputObject $reg48 -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
        $r48 = Invoke-AvbFxExecutor $fx48 'Unit' 'local'
        $want48 = 'EXE [--variant]|[a] / EXE [--variant]|[b48]'
        if ($r48.Exit -ne 0 -or ($r48.Order -join ' / ') -cne $want48) { $b48 += "($case) exit $($r48.Exit), started [$($r48.Order -join ' / ')], expected [$want48]" }
        $rec48 = @($r48.Records | Where-Object { $_.entry -ceq $key48 })
        if ($rec48.Count -ne 1 -or $rec48[0].verdict -cne 'PASSED') { $b48 += "($case) record of '$key48': $(@($r48.Records | ForEach-Object { "$($_.entry)=$($_.verdict)" }) -join ', ')" }
        if ($case -eq 'a' -and @($r48.Records | Where-Object { $_.entry -ceq 'fx_argv --variant b' }).Count) { $b48 += '(a) the old key was recorded' }
    }
} catch { $b48 += "exception: $($_.Exception.Message)" }
tc_check 'TEST-LOCALSUITES-048-a-registered-argument-value-reaches-the-started-test-unchanged' ($b48.Count -eq 0) ($b48 -join ' ### ')
# --- 049 (#592, DES-C-TEST-011 4.1; operator decision D4, 2026-12-22): an invocation registered for another execution context ---
# The fixture tree of 037; one canonical change only, in its registry: the Unit invocation 'fx_argv --variant b' declares
# executionPolicy.executionContexts ['ci'].  The real executor, as each entry point loads it, with its execution context:
#   (local) variant a runs and passes; variant b is never started and is one record NOT_APPLICABLE (not executed, no exit
#           code, its reason names the contexts), one report invocation NOT_DISPATCHED / NOT_APPLICABLE with that reason (a
#           skipped '(dispatch)' testcase, no functional verdict, no coverage claim); the run stays PASSED with exit 0 - the
#           acceptance rules are unchanged; membership and order stay as registered;
#   (ci)    both variants run and pass, nothing is not applicable.
# Each entry point names its own context: Run-Tests.ps1 'local', Run-Tests-CI.ps1 'ci' (neither reads the other).
$b49 = @()
try {
    if ($rtT -notmatch '\$options = @\{[^}]*ExecutionContext = ''local''') { $b49 += "Run-Tests.ps1 does not pass ExecutionContext = 'local'" }
    if ($ciT -notmatch '\$runOptions = @\{[^}]*ExecutionContext = ''ci''') { $b49 += "Run-Tests-CI.ps1 does not pass ExecutionContext = 'ci'" }
    $fx49c = New-AvbFxTree 'fx49c'
    $rp49 = Join-Path $fx49c 'tests\Registry.json'
    $reg49 = Get-Content -LiteralPath $rp49 -Raw | ConvertFrom-Json
    $v49 = @(@($reg49.programs | ForEach-Object { @($_.invocations) }) | Where-Object { $_.runnerKey -ceq 'fx_argv --variant b' })
    if ($v49.Count -ne 1) { throw 'the fixture registry has no invocation fx_argv --variant b' }
    $v49[0].executionPolicy | Add-Member -NotePropertyName executionContexts -NotePropertyValue @('ci')
    [System.IO.File]::WriteAllText($rp49, (ConvertTo-Json -InputObject $reg49 -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    $why49 = "registered for execution context ci; this run is local"
    $l49 = Invoke-AvbFxExecutor $fx49c 'Unit' 'local'
    $d49 = $l49.Doc
    $all49 = @(if ($d49) { @($d49.records) })
    $na49 = @($all49 | Where-Object { $_.entry -like 'fx_argv*' -and $_.verdict -ceq 'NOT_APPLICABLE' })
    $got = '{0}|{1}|{2}|{3}' -f $l49.Exit, ($l49.Order -join ' / '), $(if ($d49) { $d49.overall } else { '-' }),
        (@($all49 | ForEach-Object { '{0}={1}/{2}/{3}' -f $_.entry, $_.verdict, $_.executed, $_.exitCode }) -join ',')
    $want = '0|EXE [--variant]|[a]|PASSED|fx_argv --variant a=PASSED/True/0,fx_argv --variant b=NOT_APPLICABLE/False/'
    if ($got -cne $want) { $b49 += "(local) exit|started|overall|records:`n      got  $got`n      want $want" }
    if ($na49.Count -ne 1 -or [string]$na49[0].reason -cne $why49) { $b49 += "(local) not applicable record reason '$(if ($na49.Count) { $na49[0].reason })', expected '$why49'" }
    $ri49 = @(if ($d49 -and $d49.PSObject.Properties['report']) { @($d49.report.invocations) })
    $got = @($ri49 | ForEach-Object { '{0}|{1}|{2}|{3}|{4}' -f $_.Entry, $_.Outcome, $_.Dispatch.state, $_.Dispatch.disposition, $_.Dispatch.reason }) -join ' / '
    $want = "fx_argv --variant a|PASSED|STARTED|| / fx_argv --variant b|NOT_APPLICABLE|NOT_DISPATCHED|NOT_APPLICABLE|$why49"
    if ($got -cne $want) { $b49 += "(local) report invocations:`n      got  $got`n      want $want" }
    $rc49 = if ($d49 -and $d49.PSObject.Properties['report']) { $d49.report.counts } else { $null }
    if ($null -eq $rc49 -or ('{0}/{1}/{2}/{3}' -f $rc49.failures, $rc49.errors, $rc49.skipped, $rc49.passed) -cne '0/0/1/1') { $b49 += "(local) report counts $($rc49 | ConvertTo-Json -Compress)" }
    if (-not $d49 -or [int]$d49.counts.'NOT_APPLICABLE' -ne 1 -or [string]$d49.executionContext -cne 'local') { $b49 += "(local) document counts NOT_APPLICABLE '$(if ($d49) { $d49.counts.'NOT_APPLICABLE' })', executionContext '$(if ($d49) { $d49.executionContext })'" }
    if ($l49.Out -notmatch 'NOT APPLICABLE[^\r\n]*fx_argv[^\r\n]*execution context ci') { $b49 += "(local) the console does not name the not applicable invocation: $((($l49.Out -split "`n") | Where-Object { $_ -match 'APPLICABLE' }) -join ' | ')" }
    $c49 = Invoke-AvbFxExecutor $fx49c 'Unit' 'ci'
    $got = '{0}|{1}|{2}' -f $c49.Exit, ($c49.Order -join ' / '), (@($c49.Records | ForEach-Object { "$($_.entry)=$($_.verdict)" }) -join ',')
    $want = '0|EXE [--variant]|[a] / EXE [--variant]|[b]|fx_argv --variant a=PASSED,fx_argv --variant b=PASSED'
    if ($got -cne $want) { $b49 += "(ci) exit|started|records:`n      got  $got`n      want $want" }
    if ($c49.Doc -and [string]$c49.Doc.executionContext -cne 'ci') { $b49 += "(ci) document executionContext '$($c49.Doc.executionContext)'" }
} catch { $b49 += "exception: $($_.Exception.Message) at $(($_.ScriptStackTrace -split "`n")[0])" }
tc_check 'TEST-LOCALSUITES-049-an-invocation-registered-for-another-execution-context-is-not-applicable-and-never-started' ($b49.Count -eq 0) ($b49 -join ' ### ')
# --- 045 (#486 Increment 4, Q 2026-12-15): a test process that cannot be started is one failed entry, not the end of the run ---
# The real executor (Invoke-AvbTestRun, as Run-Tests.ps1 loads it) in a fixture tree with its own registry; suite FxStart, in
# order: an .exe that is no program (CreateProcess refuses it), a PowerShell script, a script with an extension no
# interpreter is registered for, a Python script while no python.exe is on the PATH of the run, and a real program.
# Without -FailFast (a): each start failure is one record (verdict INFRA_FAILURE, not executed, no exit code) whose reason,
# log, testcase line TC-INFRA-START-001 and JUnit failure carry the original error; the console names it; the run goes on -
# the PowerShell script and the program run and pass - and ends non-zero with the three entries NOT STARTED.  With -FailFast
# (b): the run stops after the first start failure; nothing later starts.  (Before: the exception of the first start ended
# the whole run, 2026-12-15.)  A PowerShell start failure is not provoked: powershell.exe is always found (System32); the
# script kind is covered by the unknown extension, which fails in the same start call.
$b45 = @()
try {
    $fx45 = New-AvbFxTree 'fx45'
    $exeDir45 = Join-Path $fx45 'build\tools\avb_test\x64\Debug'
    Set-Content -LiteralPath (Join-Path $exeDir45 'fx_badexe.exe') -Value 'this file is no program' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $fx45 'tests\fx\fx_badext.txt') -Value 'no interpreter is registered for this extension' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $fx45 'tests\fx\fx_nopy.py') -Value 'print("  [PASS] TEST-FX-PY-001: must not run here")' -Encoding ASCII
    # The original error the operating system gives for that .exe, observed here (localized text: never written out).
    $psi45 = New-Object System.Diagnostics.ProcessStartInfo (Join-Path $exeDir45 'fx_badexe.exe'); $psi45.UseShellExecute = $false
    $osErr45 = $null; try { [void][System.Diagnostics.Process]::Start($psi45) } catch { $x = $_.Exception; while ($x.InnerException) { $x = $x.InnerException }; $osErr45 = $x.Message }
    if (-not $osErr45) { throw 'the fixture .exe started: no start failure to observe' }
    $inv45 = { param([string]$Key, [string[]]$A, [object[]]$Suites) [ordered]@{ id = $Key; runnerKey = $Key; arguments = @($A); suiteMemberships = @($Suites)
        executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [ordered]@{ issueRefs = @(486) } } }
    $in45 = { param([int]$O) [ordered]@{ suiteId = 'FxStart'; disposition = 'scheduled'; order = $O } }
    $exe45 = { param([string]$Id, [string]$Key, [string[]]$A, [int]$O) [ordered]@{ id = $Id; kind = 'executable'; artifact = [ordered]@{ id = $Id; fileName = "$Id.exe"; buildTargetId = $Id; classification = $null }
        build = [ordered]@{ targets = @([ordered]@{ id = $Id; properties = [ordered]@{ Name = $Id; Type = 'cl'; Source = "tests/fx/$Id.c"; Output = "$Id.exe"; Includes = ''; Description = 'TEST-LOCALSUITES-045 fixture' } }) }
        invocations = @((& $inv45 $Key $A @((& $in45 $O)))) } }
    $scr45 = { param([string]$Path, [string[]]$A, [int]$O) [ordered]@{ id = $Path; kind = 'script'; script = $Path; invocations = @((& $inv45 "ps1:$Path" $A @((& $in45 $O)))) } }
    $reg45 = [ordered]@{ schemaVersion = 1
        suites = @([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'Integration'; defaultTimeoutSeconds = 120 }, [ordered]@{ id = 'HardwareUnit'; defaultTimeoutSeconds = 300 },
                   [ordered]@{ id = 'HardwareIntegration'; defaultTimeoutSeconds = 600 }, [ordered]@{ id = 'FxStart'; defaultTimeoutSeconds = 60 })
        programs = @((& $exe45 'fx_badexe' 'fx_badexe' @() 1), (& $scr45 'tests/fx/fx_args.ps1' @('-Label', 'two words') 2), (& $scr45 'tests/fx/fx_badext.txt' @() 3),
                     (& $scr45 'tests/fx/fx_nopy.py' @() 4), (& $exe45 'fx_argv' 'fx_argv --variant a' @('--variant', 'a') 5), (& $exe45 'fx_nobuild' 'fx_nobuild' @() 6)) }
    [System.IO.File]::WriteAllText((Join-Path $fx45 'tests\Registry.json'), (ConvertTo-Json -InputObject $reg45 -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    @('param([string]$Results, [string]$Logs, [switch]$FailFast, [string[]]$Tests = @())',
      'foreach ($k in ''GITHUB_ACTIONS'', ''GITHUB_ENV'', ''AVB_HIL_EXPECTED_REVISION'', ''AVB_TEST_SANDBOX'', ''AVB_HIL_TARGET_DID'') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }',
      '$ErrorActionPreference = ''Stop''',
      '# No python.exe on the PATH of this run (every other entry stays): the Python start failure.',
      '$env:PATH = (@($env:PATH -split '';'') | Where-Object { $_ -and -not (Test-Path -LiteralPath (Join-Path $_ ''python.exe'')) }) -join '';''',
      'if (Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue) { Write-Host ''[FIXTURE] python.exe still on the PATH''; exit 96 }',
      '$exec = New-Module -Name AvbTestExecution -ArgumentList (Join-Path $PSScriptRoot ''tools\lib\AvbTestExecution.ps1'') -ScriptBlock { param([string]$Lib) $ErrorActionPreference = ''Stop''; . $Lib; Export-ModuleMember -Function @() }',
      '$o = @{ Configuration = ''Debug''; Suite = ''FxStart''; Tests = @($Tests); LogsDir = $Logs; ResultsJson = $Results; LocalDiagnostic = $true; WaitForProcessEnd = $true; FailFast = [bool]$FailFast; ExecutionContext = ''local''',
      '        Producer = ''tests/unit/ci/test_local_suites.ps1 fixture 045'' }',
      '$r = & $exec { param($x) Invoke-AvbTestRun -Options $x } $o',
      'exit $(if ($null -ne $r.ExitCode) { [int]$r.ExitCode } else { 97 })') | Set-Content (Join-Path $fx45 'run-executor45.ps1') -Encoding UTF8
    $run45 = {
        param([string]$Tag, [bool]$Ff, [string[]]$Only = @())
        $logs = Join-Path $fx45 "logs\$Tag"; $res = Join-Path $fx45 "results-$Tag.json"; $ord = Join-Path $fx45 'tests\fx\order.log'
        New-Item -ItemType Directory -Path $logs -Force | Out-Null; Remove-Item -LiteralPath $ord -ErrorAction SilentlyContinue
        $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NonInteractive', '-File', (Join-Path $fx45 'run-executor45.ps1'), '-Results', $res, '-Logs', $logs)
        if ($Ff) { $a += '-FailFast' }
        if ($Only.Count) { $a += '-Tests'; $a += ($Only -join ',') }
        $ErrorActionPreference = 'Continue'   # the child's stderr (an error it reports) is recorded, never thrown here
        $out = & powershell.exe @a 2>&1 | Out-String
        $ec = $LASTEXITCODE
        $doc = $null; try { $doc = Get-Content -LiteralPath $res -Raw | ConvertFrom-Json } catch { }
        $junit = @(Get-ChildItem -LiteralPath $logs -Filter 'junit-FxStart-Debug-*.xml' -ErrorAction SilentlyContinue)
        $inv = @(if ($doc -and $doc.PSObject.Properties['report']) { @($doc.report.invocations) | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.Entry, $_.Outcome, $_.Dispatch.state, $_.Dispatch.disposition } })
        return @{ Exit = $ec; Out = $out; Doc = $doc; Inv = $inv; Recs = @(if ($doc) { @($doc.records) | Where-Object { -not $_.check } }); Order = @(if (Test-Path -LiteralPath $ord) { Get-Content -LiteralPath $ord })
                  Junit = $(if ($junit.Count -eq 1) { Get-Content -LiteralPath $junit[0].FullName -Raw } else { '' }) }
    }
    # The original error per start failure: the OS text for the .exe, the executor's own refusal for the other two.
    $want45 = [ordered]@{ 'fx_badexe' = $osErr45; 'ps1:tests/fx/fx_badext.txt' = 'no interpreter for the script'; 'ps1:tests/fx/fx_nopy.py' = 'no python.exe on PATH' }
    # (a) without -FailFast
    $a45 = & $run45 'a' $false
    if ($a45.Exit -eq 0 -or $a45.Exit -ge 96) { $b45 += "(a) exit $($a45.Exit), expected a failing run (not 0, not a fixture/runner abort 96/97): $((($a45.Out -split "`n") | Select-Object -Last 6) -join ' | ')" }
    $keys45 = @($a45.Recs | ForEach-Object { $_.entry })
    $wantKeys45 = @('fx_badexe', 'ps1:tests/fx/fx_args.ps1', 'ps1:tests/fx/fx_badext.txt', 'ps1:tests/fx/fx_nopy.py', 'fx_argv --variant a', 'fx_nobuild')
    if (($keys45 -join ' / ') -cne ($wantKeys45 -join ' / ')) { $b45 += "(a) records [$($keys45 -join ' / ')], expected [$($wantKeys45 -join ' / ')]" }
    foreach ($k in $want45.Keys) {
        $r = @($a45.Recs | Where-Object { $_.entry -ceq $k })
        if ($r.Count -ne 1) { continue }
        $r = $r[0]; $frag = $want45[$k]
        if ($r.verdict -cne 'INFRA_FAILURE' -or $r.executed -or $null -ne $r.exitCode) { $b45 += "(a) $k : verdict $($r.verdict), executed $($r.executed), exit $($r.exitCode) - expected INFRA_FAILURE, not executed, no exit code" }
        if ([string]$r.reason -notlike "*TC-INFRA-START-001*" -or ([string]$r.reason).IndexOf($frag) -lt 0) { $b45 += "(a) $k : reason '$($r.reason)' lacks TC-INFRA-START-001 or the original error '$frag'" }
        if (@($r.testcases | Where-Object { $_.id -ceq 'TC-INFRA-START-001' -and $_.verdict -ceq 'INFRA_FAILURE' }).Count -ne 1) { $b45 += "(a) $k : no testcase TC-INFRA-START-001 INFRA_FAILURE in the record" }
        if (-not $r.logPath -or -not (Test-Path -LiteralPath $r.logPath) -or (Get-Content -LiteralPath $r.logPath -Raw).IndexOf($frag) -lt 0) { $b45 += "(a) $k : the record's log '$($r.logPath)' does not hold the original error" }
        if ($a45.Out.IndexOf($frag) -lt 0) { $b45 += "(a) $k : the console does not show the original error '$frag'" }
    }
    foreach ($k in 'ps1:tests/fx/fx_args.ps1', 'fx_argv --variant a') {
        $r = @($a45.Recs | Where-Object { $_.entry -ceq $k })
        if ($r.Count -ne 1 -or $r[0].verdict -cne 'PASSED' -or -not $r[0].executed -or $r[0].exitCode -ne 0) { $b45 += "(a) $k after a start failure: $(if ($r.Count -eq 1) { "verdict $($r[0].verdict), executed $($r[0].executed), exit $($r[0].exitCode)" } else { 'no record' }) - expected PASSED, executed, exit 0" }
    }
    if (($a45.Order -join ' / ') -cne 'SCRIPT [-Label]|[two words] / EXE [--variant]|[a]') { $b45 += "(a) started [$($a45.Order -join ' / ')], expected the script and the program after the start failures" }
    if ($a45.Out -notmatch 'NOT STARTED: 3\b') { $b45 += '(a) the summary does not count the three entries NOT STARTED' }
    # Execution disposition of every selected invocation (operator decision D2, 2026-12-22): a start failure is NOT_DISPATCHED
    # START_FAILED with the original error as its reason; an optional program that is not built ARTIFACT_MISSING_OPTIONAL
    # (record SKIPPED, unchanged).  Records, verdicts and the run result stay as they were.
    $inv45 = 'fx_badexe|ERROR|NOT_DISPATCHED|START_FAILED / ps1:tests/fx/fx_args.ps1|PASSED|STARTED| / ps1:tests/fx/fx_badext.txt|ERROR|NOT_DISPATCHED|START_FAILED / ' +
             'ps1:tests/fx/fx_nopy.py|ERROR|NOT_DISPATCHED|START_FAILED / fx_argv --variant a|PASSED|STARTED| / fx_nobuild|SKIPPED|NOT_DISPATCHED|ARTIFACT_MISSING_OPTIONAL'
    if (($a45.Inv -join ' / ') -cne $inv45) { $b45 += "(a) report invocations:`n      got  $($a45.Inv -join ' / ')`n      want $inv45" }
    foreach ($k in $want45.Keys) {
        $ri = @(if ($a45.Doc) { @($a45.Doc.report.invocations) | Where-Object { $_.Entry -ceq $k } })
        if ($ri.Count -ne 1 -or ([string]$ri[0].Dispatch.reason).IndexOf($want45[$k]) -lt 0) { $b45 += "(a) $k : dispatch reason '$(if ($ri.Count -eq 1) { $ri[0].Dispatch.reason })' lacks the original error '$($want45[$k])'" }
    }
    $nb = @($a45.Recs | Where-Object { $_.entry -ceq 'fx_nobuild' })
    if ($nb.Count -ne 1 -or $nb[0].verdict -cne 'SKIPPED' -or $nb[0].executed) { $b45 += "(a) fx_nobuild record: $(if ($nb.Count -eq 1) { "$($nb[0].verdict), executed $($nb[0].executed)" } else { 'none' }) - expected SKIPPED, not executed (unchanged)" }
    if ($a45.Doc -and $a45.Doc.overall -cne 'FAILED') { $b45 += "(a) overall $($a45.Doc.overall), expected FAILED (unchanged)" }
    $xfail45 = 0
    if ($a45.Junit) {
        [xml]$xj = $a45.Junit
        foreach ($frag in $want45.Values) { if (@($xj.SelectNodes('//testcase[failure]') | Where-Object { $_.OuterXml -like '*TC-INFRA-START-001*' -and $_.OuterXml.IndexOf([System.Security.SecurityElement]::Escape($frag)) -ge 0 }).Count -ge 1) { $xfail45++ } }
    }
    if ($xfail45 -ne 3) { $b45 += "(a) JUnit: $xfail45 of 3 start failures are a <failure> carrying TC-INFRA-START-001 and the original error$(if (-not $a45.Junit) { ' (no JUnit file)' })" }
    # (b) with -FailFast
    $b45r = & $run45 'b' $true
    $keysB = @($b45r.Recs | ForEach-Object { $_.entry })
    if ($b45r.Exit -eq 0 -or $b45r.Exit -ge 96 -or ($keysB -join ' / ') -cne 'fx_badexe' -or $b45r.Order.Count -ne 0 -or $b45r.Out -notmatch '-FailFast: stopping') {
        $b45 += "(b) -FailFast: exit $($b45r.Exit), records [$($keysB -join ' / ')], started [$($b45r.Order -join ' / ')], FailFast note $($b45r.Out -match '-FailFast: stopping') - expected a failing run that stops after fx_badexe"
    }
    # Every selected invocation after the stop: NOT_DISPATCHED RUN_STOPPED with the reason, no runner record (as before), the
    # run FAILED as before; the console names each one.
    $invB = 'fx_badexe|ERROR|NOT_DISPATCHED|START_FAILED / ps1:tests/fx/fx_args.ps1|ERROR|NOT_DISPATCHED|RUN_STOPPED / ps1:tests/fx/fx_badext.txt|ERROR|NOT_DISPATCHED|RUN_STOPPED / ' +
            'ps1:tests/fx/fx_nopy.py|ERROR|NOT_DISPATCHED|RUN_STOPPED / fx_argv --variant a|ERROR|NOT_DISPATCHED|RUN_STOPPED / fx_nobuild|ERROR|NOT_DISPATCHED|RUN_STOPPED'
    if (($b45r.Inv -join ' / ') -cne $invB) { $b45 += "(b) report invocations:`n      got  $($b45r.Inv -join ' / ')`n      want $invB" }
    $stopWhy = @(if ($b45r.Doc) { @($b45r.Doc.report.invocations) | Where-Object { $_.Dispatch.disposition -ceq 'RUN_STOPPED' -and ([string]$_.Dispatch.reason) -notmatch '-FailFast.*fx_badexe' } })
    if ($stopWhy.Count) { $b45 += "(b) RUN_STOPPED reasons do not name -FailFast and fx_badexe: $(@($stopWhy | ForEach-Object { "$($_.Entry)='$($_.Dispatch.reason)'" }) -join ', ')" }
    if (-not $b45r.Doc -or $b45r.Doc.overall -cne 'FAILED' -or $b45r.Doc.report.reportStatus -cne 'COMPLETE') { $b45 += "(b) overall $(if ($b45r.Doc) { $b45r.Doc.overall }), report $(if ($b45r.Doc) { $b45r.Doc.report.reportStatus }) - expected FAILED, COMPLETE" }
    if (@(($b45r.Out -split "`n") | Where-Object { $_ -match 'NOT DISPATCHED' -and $_ -match 'RUN_STOPPED' }).Count -ne 5) { $b45 += "(b) the console does not name the five stopped invocations (NOT DISPATCHED ... RUN_STOPPED)" }
    # The run's JUnit is built from its results document (#592 D1): the five stopped invocations - no runner record, no log -
    # are <error> testcases '(dispatch)' RUN_STOPPED, never a failure and never missing; the start failure stays the runner
    # record's <failure> TC-INFRA-START-001.
    if ($b45r.Junit) {
        [xml]$xb = $b45r.Junit
        $stoppedB = @($xb.SelectNodes("//testcase[@name='(dispatch)'][error[@type='RUN_STOPPED']]")).Count
        $startB = @($xb.SelectNodes('//testcase[failure]') | Where-Object { $_.OuterXml -like '*TC-INFRA-START-001*' }).Count
        $rootErrB = $xb.DocumentElement.GetAttribute('errors')
        if ($stoppedB -ne 5 -or $startB -ne 1 -or $rootErrB -cne '5') { $b45 += "(b) JUnit: $stoppedB of 5 stopped invocations an <error> RUN_STOPPED, $startB start failure <failure> (expected 1), root errors '$rootErrB' (expected 5)" }
    } else { $b45 += '(b) no JUnit file' }
    # (c) an unregistered program named by the operator: blocked by the gate, NOT_DISPATCHED BLOCKED_SAFETY with the gate's reason.
    $c45 = & $run45 'c' $false @('fx_unregistered')
    $rc = @($c45.Recs | Where-Object { $_.entry -ceq 'fx_unregistered' })
    $ic = @(if ($c45.Doc) { @($c45.Doc.report.invocations) | Where-Object { $_.Entry -ceq 'fx_unregistered' } })
    if ($rc.Count -ne 1 -or $rc[0].verdict -cne 'BLOCKED(SAFETY)' -or ($c45.Inv -join ' / ') -cne 'fx_unregistered|ERROR|NOT_DISPATCHED|BLOCKED_SAFETY' -or
        $ic.Count -ne 1 -or ([string]$ic[0].Dispatch.reason) -notmatch 'not registered') {
        $b45 += "(c) unregistered: exit $($c45.Exit), record $(if ($rc.Count -eq 1) { $rc[0].verdict } else { 'none' }), report [$($c45.Inv -join ' / ')], reason '$(if ($ic.Count -eq 1) { $ic[0].Dispatch.reason })' - expected BLOCKED(SAFETY), BLOCKED_SAFETY naming 'not registered'; $((($c45.Out -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 4) -join ' | ')"
    }
} catch { $b45 += "exception: $($_.Exception.Message)" }
tc_check 'TEST-LOCALSUITES-045-a-test-process-that-cannot-start-is-one-failed-entry-and-the-run-goes-on' ($b45.Count -eq 0) ($b45 -join ' ### ')
# --- 050 (#592, operator order item 6, 2026-12-22): an interrupted run is reported, a killed run leaves IN_PROGRESS evidence ---
# Suite FxInt of a fixture tree: a migrated script, a 60 s script, a program, in that order.
# (a) Graceful: the executor runs in a PowerShell instance that is stopped while the 60 s script runs (the pipeline stop that
#     Ctrl+C causes).  The finished item keeps its result; the running one gets the process record INTERRUPTED (its pid,
#     alive at the interruption) and is an error; the one not reached is NOT_DISPATCHED RUN_INTERRUPTED naming the running
#     item; the document is overall INTERRUPTED, exit code 1, report INTERRUPTED; the runner records stay those of the
#     finished item.
# (b) Abrupt: the executor's process is killed at the same point.  Nothing terminal is written: the document stays
#     IN_PROGRESS with exit code null and names the running item (report.inFlight) and its journal, which holds the dispatch
#     record STARTED and no process record - so every consumer sees an incomplete run (TC-REPORT-03: no process record).
$b50 = @()
$fx50 = $null
try {
    $fx50 = New-AvbFxTree 'fx50'
    $rp50 = Join-Path $fx50 'tests\Registry.json'
    $reg50 = Get-Content -LiteralPath $rp50 -Raw | ConvertFrom-Json
    $reg50.suites = @(@($reg50.suites) + [pscustomobject]@{ id = 'FxInt'; defaultTimeoutSeconds = 2 })
    $ord50 = @{ 'ps1:tests/fx/fx_args.ps1 order' = 1; 'ps1:tests/fx/fx_long.ps1 hang' = 2; 'fx_argv --order' = 3 }
    foreach ($pg in @($reg50.programs)) { foreach ($v in @($pg.invocations)) {
        if ($ord50.ContainsKey([string]$v.runnerKey)) { $v.suiteMemberships = @([pscustomobject]@{ suiteId = 'FxInt'; disposition = 'scheduled'; order = $ord50[[string]$v.runnerKey] }) }
    } }
    [System.IO.File]::WriteAllText($rp50, (ConvertTo-Json -InputObject $reg50 -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    $long50 = Join-Path $fx50 'tests\fx\fx-long.log'
    @'
param([string]$Results)
foreach ($k in 'GITHUB_ACTIONS', 'GITHUB_ENV', 'AVB_HIL_EXPECTED_REVISION', 'AVB_TEST_SANDBOX', 'AVB_HIL_TARGET_DID') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
$ErrorActionPreference = 'Stop'
$o = @{ Configuration = 'Debug'; Suite = 'FxInt'; Tests = @(); LogsDir = (Join-Path $PSScriptRoot 'logs\graceful'); ResultsJson = $Results; LocalDiagnostic = $true; ExecutionContext = 'local'
        WaitForProcessEnd = $true; Producer = 'tests/unit/ci/test_local_suites.ps1 fixture 050' }
$ps = [powershell]::Create()
[void]$ps.AddScript({ param($Lib, $Opt) $exec = New-Module -Name AvbTestExecution -ArgumentList $Lib -ScriptBlock { param([string]$L) $ErrorActionPreference = 'Stop'; . $L; Export-ModuleMember -Function @() }; & $exec { param($x) Invoke-AvbTestRun -Options $x } $Opt }).AddArgument((Join-Path $PSScriptRoot 'tools\lib\AvbTestExecution.ps1')).AddArgument($o)
$h = $ps.BeginInvoke()
$long = Join-Path $PSScriptRoot 'tests\fx\fx-long.log'; $sw = [System.Diagnostics.Stopwatch]::StartNew()
while (-not ((Test-Path -LiteralPath $long) -and @(Get-Content -LiteralPath $long | Where-Object { $_ -like 'START *' }).Count) -and -not $h.IsCompleted -and $sw.Elapsed.TotalSeconds -lt 120) { Start-Sleep -Milliseconds 100 }
if ($h.IsCompleted -or -not (Test-Path -LiteralPath $long)) { Write-Host "[FIXTURE] the long test never ran (completed $($h.IsCompleted))"; foreach ($e in $ps.Streams.Error) { Write-Host "[FIXTURE-ERROR] $e" }; exit 95 }
Start-Sleep -Milliseconds 500
$ps.Stop()
Write-Host "[FIXTURE] stopped: $($ps.InvocationStateInfo.State)"
foreach ($e in $ps.Streams.Error) { Write-Host "[FIXTURE-ERROR] $e" }
exit 0
'@ | Set-Content (Join-Path $fx50 'run-interrupt.ps1') -Encoding UTF8
    $kill50 = { Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($fx50, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and $_.CommandLine -like '*fx_long.ps1*' } |
                ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } }
    $inv50 = { param($d) @(if ($d -and $d.PSObject.Properties['report']) { @($d.report.invocations) | ForEach-Object { '{0}|{1}|{2}|{3}|{4}' -f $_.Entry, $_.Outcome, $_.Dispatch.state, $_.Dispatch.disposition, $_.Process.state } }) -join ' / ' }
    # (a) graceful
    Remove-Item -LiteralPath $long50 -ErrorAction SilentlyContinue
    $resA = Join-Path $fx50 'results-graceful.json'
    $ErrorActionPreference = 'Continue'
    $outA = & powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File (Join-Path $fx50 'run-interrupt.ps1') -Results $resA 2>&1 | Out-String
    $ecA = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    & $kill50
    $dA = $null; try { $dA = Get-Content -LiteralPath $resA -Raw | ConvertFrom-Json } catch { }
    if ($ecA -ne 0 -or $null -eq $dA) { $b50 += "(a) fixture exit $ecA, document $(if ($dA) { 'read' } else { 'missing' }): $((($outA -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 5) -join ' | ')" }
    else {
        $wantA = 'ps1:tests/fx/fx_args.ps1 order|PASSED|STARTED||EXITED / ps1:tests/fx/fx_long.ps1 hang|ERROR|STARTED||INTERRUPTED / fx_argv --order|ERROR|NOT_DISPATCHED|RUN_INTERRUPTED|'
        $gotA = & $inv50 $dA
        if ($gotA -cne $wantA) { $b50 += "(a) report invocations:`n      got  $gotA`n      want $wantA" }
        if ($dA.overall -cne 'INTERRUPTED' -or $dA.exitCode -ne 1 -or $dA.report.reportStatus -cne 'INTERRUPTED') { $b50 += "(a) overall $($dA.overall), exit $($dA.exitCode), report $($dA.report.reportStatus) - expected INTERRUPTED, 1, INTERRUPTED" }
        if ($dA.report.PSObject.Properties['inFlight'] -and $null -ne $dA.report.inFlight) { $b50 += "(a) the interrupted document still names an item in flight: $($dA.report.inFlight | ConvertTo-Json -Compress)" }
        $lp = @(@($dA.report.invocations) | Where-Object { $_.Entry -ceq 'ps1:tests/fx/fx_long.ps1 hang' })
        if ($lp.Count -ne 1 -or -not $lp[0].Process.processId -or $lp[0].Process.aliveAtInterruption -ne $true -or ([string]$lp[0].Process.reason) -notmatch 'stopped') {
            $b50 += "(a) interrupted process record: $(if ($lp.Count -eq 1) { $lp[0].Process | ConvertTo-Json -Compress } else { 'none' }) - expected processId, aliveAtInterruption true, a reason naming the stop" }
        $rs = @(@($dA.report.invocations) | Where-Object { $_.Dispatch.disposition -ceq 'RUN_INTERRUPTED' -and ([string]$_.Dispatch.reason) -notmatch 'fx_long' })
        if ($rs.Count) { $b50 += "(a) RUN_INTERRUPTED reason does not name the running item: $($rs[0].Dispatch.reason)" }
        $recA = @(@($dA.records) | Where-Object { -not $_.check } | ForEach-Object { "$($_.entry)=$($_.verdict)" }) -join ','
        if ($recA -cne 'ps1:tests/fx/fx_args.ps1 order=PASSED') { $b50 += "(a) runner records [$recA], expected only the finished item" }
        # The JUnit of the interrupted run, from its results document (#592 D1): the interrupted process and the invocation
        # not started are <error> testcases, the finished item's testcase stays a pass; no <failure> is invented.
        $jA = @(Get-ChildItem -LiteralPath (Join-Path $fx50 'logs\graceful') -Filter 'junit-FxInt-Debug-*.xml' -ErrorAction SilentlyContinue)
        if ($jA.Count -ne 1) { $b50 += "(a) $($jA.Count) JUnit file(s) of the interrupted run, expected 1" }
        else {
            [xml]$xA = Get-Content -LiteralPath $jA[0].FullName -Raw
            $pA = @($xA.SelectNodes("//testsuite[@name='ps1:tests/fx/fx_long.ps1 hang']/testcase[@name='(process)']/error") | Where-Object { $_.GetAttribute('message') -match 'INTERRUPTED' }).Count
            $sA = @($xA.SelectNodes("//testcase[@name='(dispatch)']/error[@type='RUN_INTERRUPTED']")).Count
            $okA = @($xA.SelectNodes('//testcase[not(*)] | //testcase[properties and not(failure) and not(error) and not(skipped)]')).Count
            if ($pA -ne 1 -or $sA -ne 1 -or @($xA.SelectNodes('//failure')).Count -ne 0 -or $okA -lt 1) {
                $b50 += "(a) JUnit: (process) INTERRUPTED errors $pA (expected 1), (dispatch) RUN_INTERRUPTED errors $sA (expected 1), failures $(@($xA.SelectNodes('//failure')).Count) (expected 0), passing testcases $okA (expected >= 1)" }
        }
    }
    # (b) abrupt
    Remove-Item -LiteralPath $long50 -ErrorAction SilentlyContinue
    $resB = Join-Path $fx50 'results-killed.json'
    $pB = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NonInteractive', '-File', "`"$(Join-Path $fx50 'run-executor.ps1')`"", '-Suite', 'FxInt', '-Policy', 'local', '-Results', "`"$resB`"") -WindowStyle Hidden -PassThru
    $sw50 = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not ((Test-Path -LiteralPath $long50) -and @(Get-Content -LiteralPath $long50 | Where-Object { $_ -like 'START *' }).Count) -and -not $pB.HasExited -and $sw50.Elapsed.TotalSeconds -lt 120) { Start-Sleep -Milliseconds 100 }
    $ranB = -not $pB.HasExited
    Start-Sleep -Milliseconds 500
    Stop-Process -Id $pB.Id -Force -ErrorAction SilentlyContinue; $pB.WaitForExit(10000) | Out-Null
    & $kill50
    $dB = $null; try { $dB = Get-Content -LiteralPath $resB -Raw | ConvertFrom-Json } catch { }
    if (-not $ranB -or $null -eq $dB) { $b50 += "(b) killed while the long test ran: $ranB; document $(if ($dB) { 'read' } else { 'missing' })" }
    else {
        $gotB = & $inv50 $dB
        if ($gotB -cne 'ps1:tests/fx/fx_args.ps1 order|PASSED|STARTED||EXITED') { $b50 += "(b) report invocations [$gotB], expected only the finished item" }
        if ($dB.overall -cne 'IN_PROGRESS' -or $null -ne $dB.exitCode -or $dB.report.reportStatus -cne 'IN_PROGRESS') { $b50 += "(b) overall $($dB.overall), exit $($dB.exitCode), report $($dB.report.reportStatus) - expected IN_PROGRESS, null, IN_PROGRESS (nothing terminal)" }
        $fl = if ($dB.report.PSObject.Properties['inFlight']) { $dB.report.inFlight } else { $null }
        if ($null -eq $fl -or $fl.entry -cne 'ps1:tests/fx/fx_long.ps1 hang' -or -not $fl.journal -or -not (Test-Path -LiteralPath $fl.journal) -or -not $fl.startedUtc) {
            $b50 += "(b) report.inFlight $(if ($fl) { $fl | ConvertTo-Json -Compress } else { 'missing' }) - expected the running item with its journal and start time" }
        else {
            $kinds = @(Get-Content -LiteralPath $fl.journal | Where-Object { $_.Trim() } | ForEach-Object { $j = $_ | ConvertFrom-Json; "$($j.kind):$($j.state)" }) -join ','
            if ($kinds -cne 'dispatch:STARTED') { $b50 += "(b) journal of the killed item [$kinds], expected only dispatch:STARTED (no fabricated process record)" }
        }
        $recB = @(@($dB.records) | Where-Object { -not $_.check } | ForEach-Object { "$($_.entry)=$($_.verdict)" }) -join ','
        if ($recB -cne 'ps1:tests/fx/fx_args.ps1 order=PASSED') { $b50 += "(b) runner records [$recB], expected only the finished item" }
    }
} catch { $b50 += "exception: $($_.Exception.Message)" }
finally { if ($fx50) { & $kill50 } }
tc_check 'TEST-LOCALSUITES-050-an-interrupted-run-is-reported-and-a-killed-run-leaves-in-progress-evidence' ($b50.Count -eq 0) ($b50 -join ' ### ')
# --- 051 (#592, CI run 51137189500 on PR #600, TEST-VERDICT-008): PASS beside a capability-based SKIP_UNSUPPORTED stays green
# under the CI context, from short (8.3) paths --------------------------------------------------------------------------------
# The scenario of TEST-VERDICT-008 (CI-only: it starts Run-Tests-CI.ps1) through the shared executor in the fixture tree,
# without the CI runner: execution context 'ci', a GitHub Actions environment (its GITHUB_ENV a fixture file, run and
# attempt fixture values), an external ps1 fake that prints a PASS for adapter 0 and SKIP_UNSUPPORTED (ntstatus 0xC00000BB)
# for adapter 1 and exits 0, named by the 8.3 short path as %TEMP% is on GitHub-hosted Windows runners (C:\Users\RUNNER~1),
# its logs directory likewise.  Expected in every view: record PASSED, run PASSED and exit 0, the invocation report PASSED
# with complete evidence, JUnit 2 tests / 0 failures / 0 errors / 1 skipped.
$b51 = @()
try {
    # The sandbox TEST-VERDICT-008 builds, file for file (the converter, the libraries it copies, the lifecycle stub, the real
    # registry), with the fixture runner below in place of Run-Tests-CI.ps1; nothing else of the repository.
    $fx51 = Join-Path $Tmp 'fx51-sandbox-of-test-verdict-008'
    foreach ($d in 'tools\test', 'tools\lib', 'tests') { New-Item -ItemType Directory -Path (Join-Path $fx51 $d) -Force | Out-Null }
    Copy-Item (Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1') (Join-Path $fx51 'tools\test\Convert-Logs-To-JUnit.ps1')
    foreach ($f in 'TestVerdict', 'NativeExit', 'SourceDigest', 'ArtifactProvenance', 'AvbTestExecution', 'AvbTestReport', 'HilLock', 'PhcRestoration', 'AvbTestRegistry') {
        Copy-Item (Join-Path $RepoRoot "tools\lib\$f.ps1") (Join-Path $fx51 "tools\lib\$f.ps1") }
    Copy-Item (Join-Path $RepoRoot 'tests\Registry.json') (Join-Path $fx51 'tests\Registry.json')
    "function Get-AvbLifecycleSnapshot { return `$null }`r`nfunction Write-LifecycleDiff { param(`$Before, `$After, `$Label) return `$false }" | Set-Content (Join-Path $fx51 'tools\lib\Lib-AvbLifecycle.ps1') -Encoding UTF8
    $long51 = Join-Path $Tmp 'fx51-external-fixture-directory'
    New-Item -ItemType Directory -Path (Join-Path $long51 'logs') -Force | Out-Null
    $short51 = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($long51).ShortPath
    $fake51 = Join-Path $short51 'test_fake.ps1'; $logs51 = Join-Path $short51 'logs'; $ghEnv51 = Join-Path $long51 'github-env.txt'
    @("Write-Host '  [PASS] TC-RUN-008/adapter:0: ok'", "Write-Host '  [SKIP_UNSUPPORTED] TC-RUN-008B/adapter:1: ntstatus=0xC00000BB did=0x1533 lacks capability'", 'exit 0') |
        Set-Content -LiteralPath $fake51 -Encoding UTF8
    @'
param([string]$Fake, [string]$Logs, [string]$GhEnv)
foreach ($k in 'AVB_HIL_EXPECTED_REVISION', 'AVB_TEST_SANDBOX', 'AVB_HIL_TARGET_DID', 'GITHUB_EVENT_NAME', 'GITHUB_SHA', 'GITHUB_STEP_SUMMARY', 'HIL_UPSTREAM_RUN_ID') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
$env:GITHUB_ACTIONS = 'true'; $env:GITHUB_ENV = $GhEnv; $env:GITHUB_RUN_ID = '51137189500'; $env:GITHUB_RUN_ATTEMPT = '1'; $env:GITHUB_WORKFLOW = 'fixture 051'; $env:GITHUB_JOB = 'unit-tests'; $env:AVB_CI_MATRIX_OS = 'windows-2022'
$ErrorActionPreference = 'Stop'
$exec = New-Module -Name AvbTestExecution -ArgumentList (Join-Path $PSScriptRoot 'tools\lib\AvbTestExecution.ps1') -ScriptBlock { param([string]$Lib) $ErrorActionPreference = 'Stop'; . $Lib; Export-ModuleMember -Function @() }
$o = @{ Configuration = 'Debug'; Suite = 'Unit'; Tests = @('ps1:' + $Fake.Replace('\', '/')); FailFast = $false; TestTimeoutSeconds = 60; LogsDir = $Logs; ResultsJson = ''
        LocalDiagnostic = $false; EnforceProvenance = $false; ExecutionContext = 'ci'; Producer = 'tests/unit/ci/test_local_suites.ps1 fixture 051' }
$r = & $exec { param($x) Invoke-AvbTestRun -Options $x } $o
exit $(if ($null -ne $r.ExitCode) { [int]$r.ExitCode } else { 97 })
'@ | Set-Content (Join-Path $fx51 'run-ci-context.ps1') -Encoding UTF8
    # As TEST-VERDICT-008 starts its runner: a wrapper calls the fixture runner with '&' by the short path of its tree (so
    # the executor library is loaded from that path), and exits with its exit code.
    $tree51 = (New-Object -ComObject Scripting.FileSystemObject).GetFolder($fx51).ShortPath
    if ($short51 -ceq $long51 -or $tree51 -ceq $fx51) { $b51 += "no 8.3 short names here ($short51, $tree51): the short-path part of this check is not exercised" }
    $wrap51 = Join-Path $long51 'wrapper.ps1'
    @("& '$(Join-Path $tree51 'run-ci-context.ps1')' -Fake '$fake51' -Logs '$logs51' -GhEnv '$ghEnv51'", 'exit $LASTEXITCODE') | Set-Content -LiteralPath $wrap51 -Encoding UTF8
    $ErrorActionPreference = 'Continue'
    $out51 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File $wrap51 2>&1 | Out-String
    $ec51 = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    $resF = @(Get-ChildItem -LiteralPath $long51 -Recurse -File -Filter 'results-*.json' -ErrorAction SilentlyContinue)
    $d51 = if ($resF.Count -eq 1) { Get-Content -LiteralPath $resF[0].FullName -Raw | ConvertFrom-Json } else { $null }
    $tail51 = (($out51 -split "`r?`n") | Where-Object { $_ -match 'FAIL|ERROR|BLOCKED|INCOMPLETE|PASSED|Overall|exception' } | Select-Object -Last 12) -join ' | '
    if ($ec51 -ne 0 -or $out51 -notmatch 'test_fake\.ps1 PASSED') { $b51 += "runner exit $ec51 (expected 0), 'test_fake.ps1 PASSED' $(if ($out51 -match 'test_fake\.ps1 PASSED') { 'present' } else { 'missing' }); output: $tail51" }
    if ($null -eq $d51) { $b51 += "results documents found: $($resF.Count) (expected 1)" }
    else {
        $rec51 = @(@($d51.records) | ForEach-Object { '{0}={1}{2}' -f $_.name, $_.verdict, $(if ($_.check) { '(check)' } else { '' }) }) -join ','
        if ($d51.overall -ne 'PASSED' -or $d51.exitCode -ne 0 -or $rec51 -cne 'test_fake.ps1=PASSED') { $b51 += "results document: overall $($d51.overall), exit $($d51.exitCode), records [$rec51]" }
        $i51 = @(if ($d51.PSObject.Properties['report']) { @($d51.report.invocations) })
        $g51 = @($i51 | ForEach-Object { '{0}|{1}|complete={2}|problems={3}' -f $_.Model, $_.Outcome, $_.EvidenceComplete, (@($_.Problems) -join '; ') }) -join ' / '
        if ($g51 -cne 'LEGACY_TEXT|PASSED|complete=True|problems=') { $b51 += "invocation report: $g51" }
        if ($d51.evidenceClass -ne 'ci') { $b51 += "evidence class '$($d51.evidenceClass)', expected ci (GitHub Actions environment)" }
        # The CI leg identity the consolidation needs (Option A): run, attempt, job and matrix OS in the report's run.
        $ci51 = if ($d51.PSObject.Properties['report'] -and $d51.report.run -and $d51.report.run.ci) { $d51.report.run.ci } else { $null }
        $id51 = if ($ci51) { '{0}/{1}|{2}|{3}' -f $ci51.runId, $ci51.runAttempt, $(if ($ci51.PSObject.Properties['job']) { $ci51.job }), $(if ($ci51.PSObject.Properties['matrixOs']) { $ci51.matrixOs }) } else { '-' }
        if ($id51 -cne '51137189500/1|unit-tests|windows-2022') { $b51 += "report.run.ci identity '$id51', expected '51137189500/1|unit-tests|windows-2022' (run/attempt|job|matrix OS)" }
    }
    $j51 = @(Get-ChildItem -LiteralPath $long51 -Recurse -File -Filter 'junit-*.xml' -ErrorAction SilentlyContinue)
    if ($j51.Count -ne 1) { $b51 += "JUnit files: $($j51.Count) (expected 1)" }
    else {
        $x51 = [xml](Get-Content -LiteralPath $j51[0].FullName -Raw)
        $c51 = '{0}/{1}/{2}/{3}' -f $x51.testsuites.tests, $x51.testsuites.failures, $x51.testsuites.errors, @($x51.SelectNodes('//testcase[skipped]')).Count
        if ($c51 -cne '2/0/0/1') { $b51 += "JUnit tests/failures/errors/skipped $c51, expected 2/0/0/1: $(@($x51.SelectNodes('//testcase') | ForEach-Object { $_.name + '=' + $(if ($_.error) { 'error:' + $_.error.message } elseif ($_.failure) { 'failure' } elseif ($_.skipped) { 'skipped' } else { 'pass' }) }) -join ', ')" }
    }
} catch { $b51 += "exception: $($_.Exception.Message)" }
tc_check 'TEST-LOCALSUITES-051-pass-beside-skip-unsupported-stays-green-under-the-ci-context-from-short-paths' ($b51.Count -eq 0) ($b51 -join ' ### ')
# --- 046 (#486, Q 2026-12-15): a Python test reports one testcase per test function through the executor and JUnit ---
# tests/status-generator/test_generate_readme_status.py and the generator it tests (scripts/generate-readme-status.py),
# copied unchanged into a fixture tree with its own registry, run by the real executor (Invoke-AvbTestRun, as Run-Tests.ps1
# loads it) and its JUnit conversion (tools/test/Convert-Logs-To-JUnit.ps1).  Contract: docs/testing/test-verdict-contract.md
# ("[VERDICT] TC-ID: ..." per testcase).  N = the number of top-level test functions the script declares (def test_...).
# (p) unchanged, suite FxPyPass: exit 0; record PASSED, executed, exit code 0; the record, the console and the JUnit file
#     carry exactly TEST-README-STATUS-001..N, each once, each PASS; no <skipped>, no synthetic "(overall)" case.
# (f) a copy that fails on purpose, suite FxPyFail: before its _TESTS list test_overall_pass_shown is rebound to one false
#     check and test_overall_fail_warning to a function that raises.  Exit non-zero; record FAILED with exit code 1;
#     testcase 001 FAIL carrying the check's detail, 002 FAIL carrying the exception text, 003..N PASS (an exception ends
#     one testcase, not the run); JUnit: the same N testcases, 2 failures, 0 skipped.
# Before (2026-12-15): the script printed no testcase line - the record had testcases [] and JUnit one "(overall)" case
# marked <skipped/> for a run that passed.  python.exe on the PATH is a prerequisite: without it the case fails, never skips.
$b46 = @()
try {
    if (-not (Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue)) { throw 'python.exe is not on the PATH: the Python test cannot run here' }
    $fx46 = New-AvbFxTree 'fx46'
    $pySrc46 = Join-Path $RepoRoot 'tests\status-generator\test_generate_readme_status.py'
    New-Item -ItemType Directory -Path (Join-Path $fx46 'tests\status-generator'), (Join-Path $fx46 'scripts') -Force | Out-Null
    Copy-Item -LiteralPath $pySrc46 -Destination (Join-Path $fx46 'tests\status-generator\test_generate_readme_status.py')
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'scripts\generate-readme-status.py') -Destination (Join-Path $fx46 'scripts\generate-readme-status.py')
    $pyText46 = [System.IO.File]::ReadAllText($pySrc46)
    $n46 = ([regex]::Matches($pyText46, '(?m)^def test_\w+\(')).Count
    if ($n46 -lt 3) { throw "the script declares $n46 test functions: too few for this case" }
    $ids46 = @(1..$n46 | ForEach-Object { 'TEST-README-STATUS-{0:D3}' -f $_ })
    # (f): the same directory depth as the original, so its path to scripts\generate-readme-status.py holds.
    $iT46 = $pyText46.IndexOf("`n_TESTS = [")
    if ($iT46 -lt 0) { throw 'no _TESTS list in the script: the failing copy cannot be made' }
    $inj46 = "`ndef test_overall_pass_shown() -> None:`n    check(""fixture 046 injected check"", False, ""FX46-CHECK-DETAIL"")`n`n" +
             "def test_overall_fail_warning() -> None:`n    raise RuntimeError(""FX46-EXCEPTION-TEXT"")`n"
    [System.IO.File]::WriteAllText((Join-Path $fx46 'tests\fx\test_readme_status_fail.py'), $pyText46.Insert($iT46, $inj46), (New-Object System.Text.UTF8Encoding($false)))
    $prog46 = { param([string]$Path, [string]$Suite) [ordered]@{ id = $Path; kind = 'script'; script = $Path; invocations = @([ordered]@{ id = "ps1:$Path"; runnerKey = "ps1:$Path"; arguments = @()
        suiteMemberships = @([ordered]@{ suiteId = $Suite; disposition = 'scheduled'; order = 1 }); executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }
        informationalMemberships = @(); traceability = [ordered]@{ issueRefs = @(486) } }) } }
    $reg46 = [ordered]@{ schemaVersion = 1
        suites = @([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'Integration'; defaultTimeoutSeconds = 120 }, [ordered]@{ id = 'HardwareUnit'; defaultTimeoutSeconds = 300 },
                   [ordered]@{ id = 'HardwareIntegration'; defaultTimeoutSeconds = 600 }, [ordered]@{ id = 'FxPyPass'; defaultTimeoutSeconds = 120 }, [ordered]@{ id = 'FxPyFail'; defaultTimeoutSeconds = 120 })
        programs = @((& $prog46 'tests/status-generator/test_generate_readme_status.py' 'FxPyPass'), (& $prog46 'tests/fx/test_readme_status_fail.py' 'FxPyFail')) }
    [System.IO.File]::WriteAllText((Join-Path $fx46 'tests\Registry.json'), (ConvertTo-Json -InputObject $reg46 -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    @('param([string]$Results, [string]$Logs, [string]$Suite)',
      'foreach ($k in ''GITHUB_ACTIONS'', ''GITHUB_ENV'', ''AVB_HIL_EXPECTED_REVISION'', ''AVB_TEST_SANDBOX'', ''AVB_HIL_TARGET_DID'') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }',
      '$ErrorActionPreference = ''Stop''',
      '$exec = New-Module -Name AvbTestExecution -ArgumentList (Join-Path $PSScriptRoot ''tools\lib\AvbTestExecution.ps1'') -ScriptBlock { param([string]$Lib) $ErrorActionPreference = ''Stop''; . $Lib; Export-ModuleMember -Function @() }',
      '$o = @{ Configuration = ''Debug''; Suite = $Suite; Tests = @(); LogsDir = $Logs; ResultsJson = $Results; LocalDiagnostic = $true; WaitForProcessEnd = $true; FailFast = $false; ExecutionContext = ''local''',
      '        Producer = ''tests/unit/ci/test_local_suites.ps1 fixture 046'' }',
      '$r = & $exec { param($x) Invoke-AvbTestRun -Options $x } $o',
      'exit $(if ($null -ne $r.ExitCode) { [int]$r.ExitCode } else { 97 })') | Set-Content (Join-Path $fx46 'run-executor46.ps1') -Encoding UTF8
    $run46 = {
        param([string]$Suite)
        $logs = Join-Path $fx46 "logs\$Suite"; $res = Join-Path $fx46 "results-$Suite.json"
        New-Item -ItemType Directory -Path $logs -Force | Out-Null
        $ErrorActionPreference = 'Continue'   # the child's stderr (an error it reports) is recorded, never thrown here
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File (Join-Path $fx46 'run-executor46.ps1') -Results $res -Logs $logs -Suite $Suite 2>&1 | Out-String
        $ec = $LASTEXITCODE
        $doc = $null; try { $doc = Get-Content -LiteralPath $res -Raw | ConvertFrom-Json } catch { }
        $junit = @(Get-ChildItem -LiteralPath $logs -Filter "junit-$Suite-Debug-*.xml" -ErrorAction SilentlyContinue)
        return @{ Exit = $ec; Out = $out; Recs = @(if ($doc) { @($doc.records) | Where-Object { -not $_.check } })
                  Junit = $(if ($junit.Count -eq 1) { Get-Content -LiteralPath $junit[0].FullName -Raw } else { '' }); JunitCount = $junit.Count }
    }
    # Checks shared by (p) and (f): the record's and the JUnit file's testcases against the expected verdict per id.
    $chk46 = {
        param([string]$Tag, $Run, [hashtable]$Want, [string]$RecVerdict, [int]$RecExit, [hashtable]$Frag)
        $bad = @()
        if ($Run.Recs.Count -ne 1) { return @("($Tag) $($Run.Recs.Count) records, expected 1: exit $($Run.Exit); $((($Run.Out -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 6) -join ' | ')") }
        $r = $Run.Recs[0]
        if ($r.verdict -cne $RecVerdict -or -not $r.executed -or $r.exitCode -ne $RecExit) { $bad += "($Tag) record verdict $($r.verdict), executed $($r.executed), exit $($r.exitCode) - expected $RecVerdict, executed, exit $RecExit" }
        $tc = @($r.testcases)
        $recIds = @($tc | ForEach-Object { [string]$_.id })
        if (($recIds -join ',') -cne ($ids46 -join ',')) { $bad += "($Tag) record testcases [$($recIds -join ',')], expected $($ids46[0])..$($ids46[-1]) once each, in order" }
        foreach ($t in $tc) { $w = $Want[[string]$t.id]; if ($w -and [string]$t.verdict -cne $w) { $bad += "($Tag) record testcase $($t.id) verdict $($t.verdict), expected $w" } }
        foreach ($id in $ids46) { if ($Run.Out -notmatch ('\[' + $Want[$id] + '\] ' + [regex]::Escape($id) + ':')) { $bad += "($Tag) the console has no line [$($Want[$id])] ${id}:" } }
        foreach ($id in $Frag.Keys) {
            $line = @(($Run.Out -split "`r?`n") | Where-Object { $_ -match ('\[FAIL\] ' + [regex]::Escape($id) + ':') })
            if ($line.Count -ne 1 -or $line[0].IndexOf($Frag[$id]) -lt 0) { $bad += "($Tag) the FAIL line of $id does not carry '$($Frag[$id])': [$($line -join ' | ')]" }
        }
        if ($Run.JunitCount -ne 1) { $bad += "($Tag) $($Run.JunitCount) JUnit files, expected 1"; return $bad }
        [xml]$x = $Run.Junit
        $cases = @($x.SelectNodes('//testcase'))
        $jIds = @($cases | ForEach-Object { if ($_.name -match '^(TEST-README-STATUS-\d{3})\b') { $Matches[1] } else { "<$($_.name)>" } })
        if (($jIds -join ',') -cne ($ids46 -join ',')) { $bad += "($Tag) JUnit testcases [$($jIds -join ',')], expected $($ids46[0])..$($ids46[-1]) once each" }
        $skips = @($x.SelectNodes('//testcase[skipped]')).Count
        if ($skips -ne 0) { $bad += "($Tag) JUnit: $skips testcase(s) <skipped/> in a run that executed every test" }
        foreach ($c in $cases) {
            if ($c.name -notmatch '^(TEST-README-STATUS-\d{3})\b') { continue }
            $id = $Matches[1]; $isFail = $null -ne $c.SelectSingleNode('failure')
            if ($isFail -ne ($Want[$id] -ceq 'FAIL')) { $bad += "($Tag) JUnit $id failure=$isFail, expected $($Want[$id])" }
            elseif ($Frag.ContainsKey($id) -and $c.SelectSingleNode('failure').OuterXml.IndexOf($Frag[$id]) -lt 0) { $bad += "($Tag) JUnit $id failure does not carry '$($Frag[$id])'" }
        }
        return $bad
    }
    # (p)
    $p46 = & $run46 'FxPyPass'
    if ($p46.Exit -ne 0) { $b46 += "(p) run exit $($p46.Exit), expected 0" }
    $wantP = @{}; foreach ($id in $ids46) { $wantP[$id] = 'PASS' }
    $b46 += & $chk46 'p' $p46 $wantP 'PASSED' 0 @{}
    # (f)
    $f46 = & $run46 'FxPyFail'
    if ($f46.Exit -eq 0 -or $f46.Exit -ge 96) { $b46 += "(f) run exit $($f46.Exit), expected a failing run (not 0, not a fixture/runner abort 96/97)" }
    $wantF = @{}; foreach ($id in $ids46) { $wantF[$id] = 'PASS' }; $wantF[$ids46[0]] = 'FAIL'; $wantF[$ids46[1]] = 'FAIL'
    $b46 += & $chk46 'f' $f46 $wantF 'FAILED' 1 @{ $ids46[0] = 'FX46-CHECK-DETAIL'; $ids46[1] = 'FX46-EXCEPTION-TEXT' }
} catch { $b46 += "exception: $($_.Exception.Message)" }
tc_check 'TEST-LOCALSUITES-046-a-python-test-reports-one-testcase-per-test-function-through-the-executor-and-junit' ($b46.Count -eq 0) ($b46 -join ' ### ')
# --- 042 (#486, Q 2026-12-10): the acceptance call reaches the registered variant and starts it with its argument vector ---
# Operator call: .\tools\test\Run-Tests-Elevated.ps1 -TestName test_local_suites.ps1 -TestArgs '-Acceptance' -CaptureDbgView
# tests/Registry.json registers 'ps1:tests/unit/ci/test_local_suites.ps1 -Acceptance' (arguments [-Acceptance]) without a
# suite membership.  Each hop with the real code, offline and unelevated:
#   (a) the command the wrapper builds (New-AvbElevatedCommand) hands Run-Tests.ps1 exactly -TestExecutable
#       'test_local_suites.ps1' -TestArgs '-Acceptance' and no -Suite (a stand-in Run-Tests.ps1 records what it receives);
#   (b) Run-Tests.ps1 (Get-AvbRunnerRegistry, Resolve-AvbRunnerEntry on tests/Registry.json) resolves it to that invocation:
#       no suite, named, hardware-independent path (no safety class), registered vector [-Acceptance]; without -TestArgs to
#       the scheduled Unit entry; an unregistered variant to nothing; a Unit run never selects the acceptance invocation;
#   (c) in the fixture without Run-Tests-CI.ps1 (New-AvbFxTree): the -TestExecutable statement of the fixture's copy of
#       Run-Tests.ps1, with its functions and the shared executor, starts a registered suite-less script variant and the
#       script receives exactly the registered vector ([-Acceptance]; [-Label][two words] for a key with a quoted
#       argument); counter-checks: an unregistered variant is refused before any start (BLOCKED(UNREGISTERED)), and the
#       -Suite Unit statement starts only the Unit members, never the suite-less variant.
$b42 = @()
try {
    $t42 = Join-Path $Tmp 'w42'; New-Item -ItemType Directory -Path $t42 -Force | Out-Null
    # (a)
    $seen42 = Join-Path $t42 'seen.txt'; $rt42 = Join-Path $t42 'Run-Tests.ps1'
    Set-Content -LiteralPath $rt42 -Encoding ASCII -Value @"
param([string]`$Configuration, [string]`$Suite, [string]`$TestExecutable, [string]`$TestArgs, [string]`$ResultsJson, [string]`$PriorResultsDir, [switch]`$Full, [switch]`$CollectLogs)
Set-Content -LiteralPath '$seen42' -Value ('[' + `$TestExecutable + ']|[' + `$TestArgs + ']|[' + `$Suite + ']|[' + `$Configuration + ']') -Encoding ASCII
`$global:LASTEXITCODE = 0
"@
    $cmd42 = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'test_local_suites.ps1' -TestArgs '-Acceptance' -TestExecutable '' -Full $false -LogFile '' `
        -Suite '' -ResultsJson '' -RunTestsScript $rt42 -DbgViewLog (Join-Path $t42 'dbgview.log')
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $cmd42 | Out-Null
    $got42 = if (Test-Path -LiteralPath $seen42) { (Get-Content -LiteralPath $seen42 -Raw).Trim() } else { '<stand-in never ran>' }
    if ($got42 -cne '[test_local_suites.ps1]|[-Acceptance]|[]|[Debug]') { $b42 += "(a) Run-Tests.ps1 received $got42, expected [test_local_suites.ps1]|[-Acceptance]|[]|[Debug]" }
    # (b) and (c) share one probe: the functions of a Run-Tests.ps1 (by syntax tree) in a process of its own; with -Clause it
    # also runs that statement of the script (-TestExecutable or -Suite) as written.
    $probe42 = Join-Path $t42 'probe-run-tests.ps1'
    Set-Content -LiteralPath $probe42 -Encoding ASCII -Value @'
param([string]$Root, [string]$Clause = '', [string]$Name = '', [string]$Suite = '')
$ErrorActionPreference = 'Stop'
foreach ($k in 'GITHUB_ACTIONS', 'GITHUB_ENV', 'AVB_HIL_EXPECTED_REVISION', 'AVB_TEST_SANDBOX', 'AVB_HIL_TARGET_DID') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
$repoRoot = $Root; $Configuration = 'Debug'; $PriorResultsDir = ''; $logsDir = Join-Path $Root 'logs'; $ResultsJson = ''
$executorLib = Join-Path $Root 'tools\lib\AvbTestExecution.ps1'
. (Join-Path $Root 'tools\lib\AvbTestRegistry.ps1')
$script:LocalRuns = @(); $script:totalTests = 0; $script:passedTests = 0; $script:failedTests = 0; $script:testResults = @()
$ReportDir = Join-Path $logsDir ('probe42_' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'tools\test\Run-Tests.ps1'), [ref]$null, [ref]$null)
foreach ($n in 'Write-Step', 'Write-Success', 'Write-Failure', 'Write-Info', 'ConvertTo-AvbEntryKey', 'Get-AvbRunnerRegistry', 'Get-AvbArtifactClassification',
               'Resolve-AvbRunnerEntry', 'Invoke-AvbLocalRun', 'Add-AvbUnregistered') {
    $f = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $true)
    if ($null -eq $f) { throw "function $n not found in Run-Tests.ps1" }
    . ([scriptblock]::Create($f.Extent.Text))
}
$runnerRegistry = Get-AvbRunnerRegistry
$TestArgs = [string]$env:AVB_PROBE42_TESTARGS
if (-not $Clause) {
    $r = Resolve-AvbRunnerEntry -Name $Name -Arguments $TestArgs -Registry $runnerRegistry
    'RESOLVED ' + ('{0} | suite [{1}] | named [{2}] | args [{3}]' -f $r.Entry, $r.Suite, $(if ($r.Named) { $r.Named.Suite }), $(if ($r.Named) { (@($r.Named.Arguments) | ForEach-Object { "[$_]" }) -join '|' }))
    if ($Suite) { $sel = Get-AvbTestSuiteSelection -Registry $script:AvbTestRegistryRead.Registry -Suite $Suite; 'SUITE ' + (@($sel.Scheduled) + @($sel.CoverageGaps.Keys) + @($sel.AttendedOnly.Keys) -join ' / ') }
    exit 0
}
$TestExecutable = $Name
$if = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Suite' -and
                 @($x.Clauses | Where-Object { $_.Item1.Extent.Text -eq '$TestExecutable' }).Count -eq 1 }, $true)
if ($null -eq $if) { throw 'the -Suite / -TestExecutable statement was not found in Run-Tests.ps1' }
$body = @($if.Clauses | Where-Object { $_.Item1.Extent.Text -eq "`$$Clause" })[0].Item2
# The path pieces of a script name's resolution, as this process sees them: the root, the file found under tests\ and the
# entry key it gives (CI 2026-12-10: the key of fx_args.ps1 did not match its registration).
if ($Clause -eq 'TestExecutable' -and $Name -match '(?i)\.ps1$') {
    $pf = Get-ChildItem -Path (Join-Path $repoRoot 'tests') -Filter ([System.IO.Path]::GetFileName($Name)) -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
    'PATHS repoRoot [' + $repoRoot + '] | file [' + $(if ($pf) { $pf.FullName }) + '] | key [' + (Resolve-AvbRunnerEntry -Name $Name -Arguments $TestArgs -Registry $runnerRegistry).Entry + ']'
}
. ([scriptblock]::Create($body.Extent.Text.Substring(1, $body.Extent.Text.Length - 2)))
'RESULTS ' + ((@($script:testResults | ForEach-Object { "$($_.Name)=$($_.Status)" })) -join ' / ')
'RUNS ' + ((@($script:LocalRuns | ForEach-Object { "$($_.Suite):$($_.Exit)" })) -join ' / ')
# The shared report of this call (#592): every invocation of its results documents, model and outcome.
'REPORT ' + ((@(Get-ChildItem -LiteralPath $ReportDir -Filter 'results-*.json' -Recurse -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
    $d = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
    if ($d.PSObject.Properties['report']) { @($d.report.invocations) | ForEach-Object { "$($_.Entry)=$($_.Model)/$($_.Outcome)" } } else { "$($_.Name)=<no report>" } })) -join ' / ')
exit 0
'@
    $runProbe = { param([string]$Root, [string]$Clause, [string]$Name, [string]$TestArgs, [string]$Suite)
        $env:AVB_PROBE42_TESTARGS = $TestArgs
        try {
            $a = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $probe42, '-Root', $Root)
            if ($Clause) { $a += @('-Clause', $Clause) }; if ($Name) { $a += @('-Name', $Name) }; if ($Suite) { $a += @('-Suite', $Suite) }
            return @(& powershell.exe @a 2>&1 | ForEach-Object { "$_" })
        } finally { Remove-Item Env:AVB_PROBE42_TESTARGS -ErrorAction SilentlyContinue } }
    $line42 = { param([string[]]$Out, [string]$Tag) $l = @($Out | Where-Object { $_.StartsWith("$Tag ") }); if ($l.Count -eq 1) { $l[0].Substring($Tag.Length + 1) } else { "<no single $Tag line: $((@($Out) | Select-Object -Last 3) -join ' | ')>" } }
    # (b)
    $acc42 = 'ps1:tests/unit/ci/test_local_suites.ps1 -Acceptance'
    foreach ($c in @(@('-Acceptance', "$acc42 | suite [] | named [Unit] | args [[-Acceptance]]"),
                     @('', 'ps1:tests/unit/ci/test_local_suites.ps1 | suite [Unit] | named [] | args []'),
                     @('-NotRegistered', 'ps1:tests/unit/ci/test_local_suites.ps1 -NotRegistered | suite [] | named [] | args []'))) {
        $o = & $runProbe $RepoRoot '' 'test_local_suites.ps1' $c[0] 'Unit'
        $got = & $line42 $o 'RESOLVED'
        if ($got -cne $c[1]) { $b42 += "(b) -TestArgs '$($c[0])' resolved to '$got', expected '$($c[1])'" }
        $unit = & $line42 $o 'SUITE'
        if (($unit -split ' / ') -ccontains $acc42 -or ($unit -split ' / ') -cnotcontains 'ps1:tests/unit/ci/test_local_suites.ps1') { $b42 += "(b) the Unit run selects [$unit]" }
    }
    # (c)
    $fx42 = New-AvbFxTree 'fx42'
    if (Test-Path -LiteralPath (Join-Path $fx42 'tools\test\Run-Tests-CI.ps1')) { $b42 += '(c) the fixture contains Run-Tests-CI.ps1' }
    $ord42 = Join-Path $fx42 'tests\fx\order.log'
    # Last element: the shared report of the call (#592): fx_args reports by its records (a migrated test), fx_argv as text.
    foreach ($c in @(@('TestExecutable', 'fx_args.ps1', '-Acceptance', 'SCRIPT [-Acceptance]', 'ps1:tests/fx/fx_args.ps1 -Acceptance [Unit]=PASSED', 'Unit:0', 'ps1:tests/fx/fx_args.ps1 -Acceptance=avb-test-record/1/PASSED'),
                     @('TestExecutable', 'fx_args.ps1', '-Label "two words"', 'SCRIPT [-Label]|[two words]', 'ps1:tests/fx/fx_args.ps1 -Label "two words" [Unit]=PASSED', 'Unit:0', 'ps1:tests/fx/fx_args.ps1 -Label "two words"=avb-test-record/1/PASSED'),
                     @('TestExecutable', 'fx_args.ps1', '-NotRegistered', '', 'ps1:tests/fx/fx_args.ps1 -NotRegistered=BLOCKED(UNREGISTERED)', '', ''),
                     @('Suite', '', '', 'EXE [--variant]|[a] / EXE [--variant]|[b]', 'suite [Unit]=PASSED', 'Unit:0', 'fx_argv --variant a=LEGACY_TEXT/PASSED / fx_argv --variant b=LEGACY_TEXT/PASSED'))) {
        Remove-Item -LiteralPath $ord42 -ErrorAction SilentlyContinue
        $o = if ($c[0] -eq 'Suite') { & $runProbe $fx42 'Suite' '' '' 'Unit' } else { & $runProbe $fx42 $c[0] $c[1] $c[2] '' }
        $started = (@(if (Test-Path -LiteralPath $ord42) { Get-Content -LiteralPath $ord42 }) -join ' / ')
        $res = & $line42 $o 'RESULTS'; $runs = & $line42 $o 'RUNS'
        $rep42 = & $line42 $o 'REPORT'
        if ($rep42 -cne $c[6]) { $b42 += "(c) $($c[0]) '$($c[1]) $($c[2])': report [$rep42], expected [$($c[6])]; $((@($o) | Where-Object { $_ -match 'report could not be built|REPORT_ERROR' } | Select-Object -First 2) -join ' | ')" }
        if ($started -cne $c[3] -or $res -cne $c[4] -or $runs -cne $c[5]) {
            $b42 += "(c) $($c[0]) '$($c[1]) $($c[2])': started [$started], results [$res], runs [$runs]; expected [$($c[3])], [$($c[4])], [$($c[5])]; $(if ($c[0] -eq 'TestExecutable') { (& $line42 $o 'PATHS') + '; ' })$((@($o) | Where-Object { $_ -match 'FAIL|BLOCKED|threw|Exception' } | Select-Object -First 3) -join ' | ')" }
    }
} catch { $b42 += "threw: $($_.Exception.Message)" }
tc_check 'TEST-LOCALSUITES-042-the-acceptance-call-reaches-the-registered-variant-and-starts-it-with-its-argument-vector' ($b42.Count -eq 0) ($b42 -join ' ### ')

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
    # The suites of Run-Tests.ps1 -Full: suites[].fullRunOrder of the model, the reader query the front end runs (#486
    # Increment 3, Q 2026-12-15; its use by Run-Tests.ps1 is TEST-HILPATH-019/027).
    $rtOrder = @()
    if ($Registry -and -not @($Problems).Count) { try { $rtOrder = @(Get-AvbTestFullRunOrder -Registry $Registry) } catch { $bad += "full-run order not read: $($_.Exception.Message)" } }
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
# The full run's suites are registry data too (suites[].fullRunOrder, #486 Increment 3): a non-empty mandatory suite
# without its position is a suite Run-Tests.ps1 -Full no longer dispatches.
$pos38 = @(& $fx38 { param($r) $s = @($r.suites | Where-Object { $_.id -eq 'HardwareUnit' })[0]; [void]$s.PSObject.Properties.Remove('fullRunOrder') })
if (-not @($pos38 | Where-Object { $_ -match "Run-Tests\.ps1 -Full does not dispatch suite 'HardwareUnit'" }).Count) { $b38 += "HardwareUnit without fullRunOrder not detected: [$($pos38 -join '; ')]" }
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
$cmdA = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'test_x' -TestArgs '' -TestExecutable '' -Full $false -LogFile '' -RunTestsScript 'C:\t\a.ps1' -DbgViewLog $logQ
$cmdB = New-AvbElevatedCommand -Configuration 'Release' -TestName 'Test-DebugLevelVerbosity.ps1' -TestArgs '-SkipReload' -TestExecutable '' -Full $false -LogFile 'C:\l\t.log' -RunTestsScript 'C:\t\a.ps1' -DbgViewLog $logQ
$cmdC = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'test_x' -TestArgs '' -TestExecutable '' -Full $false -LogFile '' -RunTestsScript 'C:\t\a.ps1'
$want = "`$env:AVB_DBGVIEW_LOG = 'C:\l\dbgview_it''s_20261210.log'; "
foreach ($c in @(@('test_x', $cmdA), @('Test-DebugLevelVerbosity.ps1', $cmdB))) {
    if ($c[1] -notmatch [regex]::Escape($want)) { $b39 += "$($c[0]): capture log not handed to the child: $($c[1])" }
    elseif ($c[1].IndexOf($want) -gt $c[1].IndexOf('try {')) { $b39 += "$($c[0]): AVB_DBGVIEW_LOG set after the test command starts" }
}
if ($cmdC -match 'AVB_DBGVIEW_LOG') { $b39 += "without a capture the child command names AVB_DBGVIEW_LOG: $cmdC" }
# STATIC: the wrapper passes the path of its own capture, computed before the command, only when -CaptureDbgView is set
$elT39 = [System.IO.File]::ReadAllText($ElevPath)
$iLog = $elT39.IndexOf('$dbgLog = Get-AvbElevatedDbgViewLog '); $iCmd = $elT39.IndexOf('$command = New-AvbElevatedCommand')   # the name itself: TEST-LOCALSUITES-044
if ($iLog -lt 0 -or $iCmd -lt 0 -or $iLog -gt $iCmd) { $b39 += 'the capture log path is not determined before the child command is built' }
if ($elT39 -notmatch 'New-AvbElevatedCommand[^\r\n]*(\r?\n[^\r\n]*)?-DbgViewLog \$\(if \(\$CaptureDbgView\) \{ \$dbgLog \} else \{ '''' \}\)') { $b39 += 'the wrapper does not pass its capture log (only with -CaptureDbgView) to New-AvbElevatedCommand' }
if ($elT39 -notmatch 'Stop-DbgViewCapture\.ps1') { $b39 += 'the wrapper no longer stops its own capture' }
tc_check 'TEST-LOCALSUITES-039-the-wrapper-hands-its-capture-log-to-the-child-as-run-context' ($b39.Count -eq 0) ($b39 -join ' ### ')

# --- 040 (#486, Q 2026-12-10): the local production path never reaches Run-Tests-CI.ps1 ------------------------------------
# Closure: Run-Tests-Elevated.ps1 and Run-Tests.ps1 plus every script their code names (by leaf name, found under tools\ except
# the archive, .github\skills\DbgView and tests\verification), followed transitively.  In that code (comments excluded) no
# string - also no constant '+' concatenation and no wildcard that matches it - names Run-Tests-CI, and nothing parses a
# script into a syntax tree (System.Management.Automation.Language.Parser): direct, indirect and AST-reconstructed access
# fail.  Each rule is shown on a synthetic mutation first; the behaviour without the CI file is 037 / 041.
function Get-AvbCiAccess([System.Management.Automation.Language.Ast]$Ast) {
    $hits = @()
    $fold = $null
    $fold = { param($a)
        if ($a -is [System.Management.Automation.Language.StringConstantExpressionAst]) { return $a.Value }
        if ($a -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { return $a.Value }
        if ($a -is [System.Management.Automation.Language.ParenExpressionAst]) { $pe = $a.Pipeline.PipelineElements; if (@($pe).Count -eq 1 -and $pe[0] -is [System.Management.Automation.Language.CommandExpressionAst]) { return (& $fold $pe[0].Expression) } }
        if ($a -is [System.Management.Automation.Language.BinaryExpressionAst] -and $a.Operator -eq 'Plus') { $l = & $fold $a.Left; $r = & $fold $a.Right; if ($null -ne $l -and $null -ne $r) { return "$l$r" } }
        return $null }
    foreach ($s in @($Ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $x -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -or
                                               ($x -is [System.Management.Automation.Language.BinaryExpressionAst] -and $x.Operator -eq 'Plus') }, $true))) {
        $v = & $fold $s
        if ($null -eq $v) { continue }
        if ($v -match '(?i)Run-Tests-CI') { $hits += "line $($s.Extent.StartLineNumber): names it: $v" }
        elseif ($v -match '[*?]' -and $v -match '(?i)run|ci' -and 'Run-Tests-CI.ps1' -like $v) { $hits += "line $($s.Extent.StartLineNumber): wildcard matches it: $v" }
    }
    foreach ($m in @($Ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $x.Expression.Extent.Text -match '(?i)Language\.Parser\]$' }, $true))) {
        $hits += "line $($m.Extent.StartLineNumber): parses a script: $($m.Extent.Text)"
    }
    return @($hits | Select-Object -Unique)
}
$b40 = @()
$mut40 = [ordered]@{
    'direct call'            = "& (Join-Path `$PSScriptRoot 'Run-Tests-CI.ps1') -Suite Unit"
    'bareword command'       = 'Run-Tests-CI.ps1 -Suite Unit'
    'expandable path'        = '$p = "$PSScriptRoot\Run-Tests-CI.ps1"'
    'constant concatenation' = "`$n = 'Run-Tests' + '-CI' + '.ps1'; & (Join-Path `$PSScriptRoot `$n)"
    'wildcard lookup'        = "Get-ChildItem `$PSScriptRoot -Filter 'Run-Tests-C*.ps1' | ForEach-Object { & `$_.FullName }"
    'syntax tree'            = "`$a = [System.Management.Automation.Language.Parser]::ParseFile(`$f, [ref]`$null, [ref]`$null)" }
foreach ($k in $mut40.Keys) { if (@(Get-AvbCiAccess ([System.Management.Automation.Language.Parser]::ParseInput($mut40[$k], [ref]$null, [ref]$null))).Count -eq 0) { $b40 += "mutation '$k' not detected" } }
if (@(Get-AvbCiAccess ([System.Management.Automation.Language.Parser]::ParseInput("# Run-Tests-CI.ps1 is the CI entry point`n& (Join-Path `$PSScriptRoot 'Run-Tests.ps1') -Suite Unit; Get-ChildItem -Filter '*.exe'", [ref]$null, [ref]$null))).Count -ne 0) { $b40 += 'a comment, the local executor or an unrelated wildcard is reported' }
$roots40 = @(@(Get-ChildItem (Join-Path $RepoRoot 'tools') -Recurse -File -Filter '*.ps1' | Where-Object { $_.FullName -notmatch '\\tools\\archive\\' }) +
             @(Get-ChildItem (Join-Path $RepoRoot '.github\skills\DbgView') -File -Filter '*.ps1') + @(Get-ChildItem (Join-Path $RepoRoot 'tests\verification') -Recurse -File -Filter '*.ps1'))
$byLeaf40 = @{}; foreach ($f in $roots40) { if (-not $byLeaf40.ContainsKey($f.Name)) { $byLeaf40[$f.Name] = @() }; $byLeaf40[$f.Name] += $f.FullName }
$queue40 = New-Object System.Collections.Queue; $seen40 = @{}
foreach ($e in 'tools\test\Run-Tests-Elevated.ps1', 'tools\test\Run-Tests.ps1') { $queue40.Enqueue((Join-Path $RepoRoot $e)) }
while ($queue40.Count -gt 0) {
    $f = [string]$queue40.Dequeue(); if ($seen40.ContainsKey($f)) { continue }; $seen40[$f] = $true
    $pe = $null; $a = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$null, [ref]$pe)
    if (@($pe).Count) { $b40 += "$($f.Substring($RepoRoot.Length + 1)): does not parse"; continue }
    foreach ($h in @(Get-AvbCiAccess $a)) { $b40 += "$($f.Substring($RepoRoot.Length + 1)) $h" }
    # Followed: a script name the code executes - an argument of Join-Path (every dot-source, '&', New-Module and -File target
    # here is built with it) or a value of a hashtable (Run-Tests.ps1's verification map).  Names in messages or data lists
    # (e.g. the build-input roots of SourceDigest.ps1) are not part of the path.
    foreach ($s in @($a.FindAll({ param($x) if ($x -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { return $false }
                                  $p = $x.Parent; for ($i = 0; $i -lt 8 -and $p; $i++) {
                                      if (($p -is [System.Management.Automation.Language.CommandAst] -and $p.GetCommandName() -eq 'Join-Path') -or $p -is [System.Management.Automation.Language.HashtableAst]) { return $true }
                                      $p = $p.Parent }
                                  return $false }, $true))) {
        $leaf = [regex]::Match(([string]$s.Value).Trim(), '(?i)(?<=^|[\\/])[\w.-]+\.ps1$').Value
        if ($leaf -match '(?i)^[\w.-]+\.ps1$' -and $byLeaf40.ContainsKey($leaf)) { foreach ($x in $byLeaf40[$leaf]) { if (-not $seen40.ContainsKey($x)) { $queue40.Enqueue($x) } } }
    }
}
$cl40 = @($seen40.Keys | ForEach-Object { $_.Substring($RepoRoot.Length + 1) } | Sort-Object)
foreach ($need in 'tools\lib\AvbTestExecution.ps1', 'tools\lib\NativeExit.ps1', 'tools\lib\AvbTestRegistry.ps1', 'tools\test\Convert-Logs-To-JUnit.ps1') { if ($cl40 -notcontains $need) { $b40 += "closure misses $need (follows: $($cl40 -join ', '))" } }
Write-Host "    local production path (040): $($cl40.Count) scripts: $($cl40 -join ', ')" -ForegroundColor DarkGray
tc_check 'TEST-LOCALSUITES-040-STATIC-the-local-production-path-never-names-parses-or-composes-run-tests-ci' ($b40.Count -eq 0) ($b40 -join ' ### ')

# --- 041 (#486, Q 2026-12-10): the real entry points in the same fixture without Run-Tests-CI.ps1 ------------------------
# Run-Tests-Elevated.ps1 -> Run-Tests.ps1 -> registered process, copied into the fixture of 037 (New-AvbFxTree): no CI
# runner exists there.  Run-Tests.ps1 needs an elevated session (the wrapper itself elevates with RunAs); DebugView is a
# stand-in that writes a start line and a heartbeat into the capture log until the wrapper stops it.
#   (a) -TestName fx_argv -TestArgs '--variant b': only that variant starts, with its exact arguments; -TestName fx_args.ps1
#       -TestArgs '-Acceptance': the registered suite-less script variant starts and receives exactly [-Acceptance].
#   (b) -Suite FxBudget -CaptureDbgView, no -TimeoutSeconds: script, executable, long script in the declared order with
#       their argument vectors (one with a space); the long test exceeds its 2 s registry budget and reaches its completion
#       marker; wrapper exit 0, every record PASSED with exit 0, the transcript holds the whole run to its last line, the
#       capture spans the test and ends STOPPED/CAPTURED, no process of the fixture remains.  The results document of
#       Run-Tests.ps1 carries the shared report (#592): fx_args by its records, the others LEGACY_TEXT, the long test with
#       budgetExceeded, local evidence without CI fields, and it was saved with IN_PROGRESS before the third item.
#   (c) -Suite FxTimeout -CaptureDbgView -TimeoutSeconds 15: the 60 s test is running when the one deadline expires; the
#       existing timeout path ends the call: exit 1, TIMEOUT with verified termination, no completion marker, capture
#       STOPPED/CAPTURED with deadline 'explicit', no process of the fixture remains.
# What the DebugView stand-in proves, from its own log (a first line, then a heartbeat every 500 ms until it is stopped):
# the wrapper's capture orchestration only - the capture is started and confirmed before the elevated child starts (its
# first line precedes the test's START), it records through the whole test ((b) a heartbeat after the test's END; (c)
# heartbeats while the test runs toward the deadline), and the wrapper stops exactly that process after the child ended
# or was terminated (no line after the record's stoppedUtc, stop STOPPED, log CAPTURED).  It proves NOTHING about
# DebugView itself: neither that Dbgview.exe starts, nor that kernel DbgPrint output or markers are captured.
# Acceptance mode only (-Acceptance): the operator's elevated run gives this verdict.
if ($Acceptance) {
$b41 = @()
$admin41 = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin41) { $b41 += 'NOT RUN: Run-Tests.ps1 requires Administrator; the acceptance mode runs only elevated' }
else {
    $fx41 = New-AvbFxTree 'fx41'
    if (Test-Path -LiteralPath (Join-Path $fx41 'tools\test\Run-Tests-CI.ps1')) { $b41 += 'the fixture contains Run-Tests-CI.ps1' }
    Set-Content (Join-Path $fx41 '.github\skills\DbgView\Start-DbgViewCapture.ps1') -Encoding UTF8 -Value @'
param([string]$LogFile)
$q = $LogFile.Replace("'", "''")
$cmd = "Add-Content -LiteralPath '$q' -Value ('DBGVIEW-STANDIN START ' + (Get-Date).ToUniversalTime().ToString('o')); while (`$true) { Start-Sleep -Milliseconds 500; Add-Content -LiteralPath '$q' -Value ('HEARTBEAT ' + (Get-Date).ToUniversalTime().ToString('o')) }"
return (Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', $cmd -PassThru -WindowStyle Hidden)
'@
    Set-Content (Join-Path $fx41 '.github\skills\DbgView\Stop-DbgViewCapture.ps1') -Encoding UTF8 -Value 'param([int]$ProcessId) Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue'
    $run41 = { param([string]$Name, [string[]]$WArgs)
        foreach ($f in 'order.log', 'fx-long.log') { Remove-Item -LiteralPath (Join-Path $fx41 "tests\fx\$f") -ErrorAction SilentlyContinue }
        $log = Join-Path $fx41 "logs\$Name.log"
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NonInteractive', '-File', (Join-Path $fx41 'tools\test\Run-Tests-Elevated.ps1')) + $WArgs + @('-LogFile', $log)
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'; $psi.Arguments = (@($all | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
        $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $sw = [System.Diagnostics.Stopwatch]::StartNew(); $t0 = (Get-Date).ToUniversalTime()
        $p = [System.Diagnostics.Process]::Start($psi); $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync(); $p.WaitForExit()
        $left = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -and $_.CommandLine.Contains($fx41) } | ForEach-Object { "$($_.ProcessId) $($_.Name)" })
        $cap = @(Get-ChildItem (Join-Path $fx41 'logs') -Filter '*.capture.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1)
        # Evidence of each call in the outer transcript (the fixture is deleted afterwards; 2026-12-22 one call took 24 min
        # after its test had ended): wall clock of the call, the test's own START/END lines, the last transcript line.
        $tl = @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log | Where-Object { $_.Trim() } })
        $se = @($tl | Where-Object { $_ -match '^\[\d\d:\d\d:\d\d\.\d{3}Z\] (START|END) ' }) -join ' | '
        Write-Host ("      [041 {0}] call {1:HH:mm:ss.fff}Z-{2:HH:mm:ss.fff}Z ({3:N1} s), exit {4}; test: {5}; transcript ends: {6}" -f $Name, $t0, (Get-Date).ToUniversalTime(),
                    $sw.Elapsed.TotalSeconds, $p.ExitCode, $(if ($se) { $se } else { '<no START/END line>' }), $(if ($tl.Count) { $tl[-1].Trim() } else { '<no transcript>' }))
        return @{ Exit = $p.ExitCode; Out = $o.Result + "`n" + $e.Result; Seconds = $sw.Elapsed.TotalSeconds; Left = $left
                  Order = @(if (Test-Path -LiteralPath (Join-Path $fx41 'tests\fx\order.log')) { Get-Content -LiteralPath (Join-Path $fx41 'tests\fx\order.log') })
                  Long = @(if (Test-Path -LiteralPath (Join-Path $fx41 'tests\fx\fx-long.log')) { Get-Content -LiteralPath (Join-Path $fx41 'tests\fx\fx-long.log') })
                  Log = $(if (Test-Path -LiteralPath $log) { [System.IO.File]::ReadAllText($log) } else { '' })
                  Capture = $(if ($cap.Count) { Get-Content -LiteralPath $cap[0].FullName -Raw | ConvertFrom-Json } else { $null })
                  CaptureFile = $(if ($cap.Count) { $cap[0].FullName } else { '' }) } }
    $tail41 = { param($r) ((($r.Out -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 5) -join ' | ') }
    $ts41 = { param([string]$s) [datetime]::Parse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() }
    # The stand-in's own log: first line, its time, the time of its last line.
    $sl41 = { param($cap)
        if ($null -eq $cap -or -not [string]$cap.dbgViewLog -or -not (Test-Path -LiteralPath ([string]$cap.dbgViewLog))) { return $null }
        $l = @(Get-Content -LiteralPath ([string]$cap.dbgViewLog) | Where-Object { $_ -match '^(DBGVIEW-STANDIN START|HEARTBEAT) \S+$' })
        if ($l.Count -eq 0) { return $null }
        return @{ First = $l[0]; FirstAt = (& $ts41 (($l[0] -split ' ')[-1])); LastAt = (& $ts41 (($l[-1] -split ' ')[-1])); Lines = $l.Count } }
    # (a)
    $ra = & $run41 'variant' @('-Configuration', 'Debug', '-TestName', 'fx_argv', '-TestArgs', '--variant b')
    if ($ra.Exit -ne 0 -or ($ra.Order -join ' / ') -cne 'EXE [--variant]|[b]' -or $ra.Left.Count) { $b41 += "(a) -TestName variant: exit $($ra.Exit), started [$($ra.Order -join ' / ')], left [$($ra.Left -join ', ')]; $(& $tail41 $ra)" }
    $rs = & $run41 'script-variant' @('-Configuration', 'Debug', '-TestName', 'fx_args.ps1', '-TestArgs', '-Acceptance')
    if ($rs.Exit -ne 0 -or ($rs.Order -join ' / ') -cne 'SCRIPT [-Acceptance]' -or $rs.Left.Count) { $b41 += "(a) -TestName script variant: exit $($rs.Exit), started [$($rs.Order -join ' / ')], left [$($rs.Left -join ', ')]; $(& $tail41 $rs)" }
    # (b)
    $res41 = Join-Path $fx41 'logs\fxbudget-results.json'
    Get-ChildItem (Join-Path $fx41 'logs') -Filter '*.capture.json' -ErrorAction SilentlyContinue | Remove-Item -Force
    $snap41 = Join-Path $fx41 'tests\fx\snap-fxbudget-results.json'; Remove-Item -LiteralPath $snap41 -ErrorAction SilentlyContinue
    $rb = & $run41 'budget' @('-Configuration', 'Debug', '-Suite', 'FxBudget', '-ResultsJson', $res41, '-CaptureDbgView')
    $doc41 = $null; try { $doc41 = Get-Content -LiteralPath $res41 -Raw | ConvertFrom-Json } catch { }
    # The shared report through the local entry point (#592, DES-C-TEST-011 4.1 point 5): the same report section as the
    # executor gives in 037, local evidence only, saved after every item.
    $rep41 = if ($doc41 -and $doc41.PSObject.Properties['report']) { $doc41.report } else { $null }
    $want41 = 'ps1:tests/fx/fx_args.ps1|avb-test-record/1|PASSED|EXITED:0|over=False / fx_argv|LEGACY_TEXT|PASSED|EXITED:0|over=False / ps1:tests/fx/fx_long.ps1|LEGACY_TEXT|PASSED|EXITED:0|over=True'
    $got41 = if ($rep41) { @(@($rep41.invocations) | ForEach-Object { '{0}|{1}|{2}|{3}:{4}|over={5}' -f (($_.Entry -split ' ')[0]), $_.Model, $_.Outcome, $_.Process.state, $_.Process.exitCode, $_.Process.budgetExceeded }) -join ' / ' } else { '<no report section>' }
    if ($got41 -cne $want41) { $b41 += "(b) report invocations:`n      got  $got41`n      want $want41" }
    if ($rep41 -and ($rep41.reportStatus -ne 'COMPLETE' -or $rep41.run.evidenceClass -ne $doc41.evidenceClass -or $rep41.run.evidenceClass -eq 'ci' -or $null -ne $rep41.run.ci)) {
        $b41 += "(b) report: status $($rep41.reportStatus), run $($rep41.run | ConvertTo-Json -Compress -Depth 3), document evidence class $($doc41.evidenceClass)" }
    $sn41 = $null; try { $sn41 = Get-Content -LiteralPath $snap41 -Raw | ConvertFrom-Json } catch { }
    if ($null -eq $sn41 -or $sn41.overall -ne 'IN_PROGRESS' -or -not $sn41.PSObject.Properties['report'] -or @($sn41.report.invocations).Count -ne 2) {
        $b41 += "(b) the results document was not saved after each item: at the start of the third item overall '$(if ($sn41) { $sn41.overall })'" }
    $recs41 = @(if ($doc41) { $doc41.records | Where-Object { $_.executed } })
    $st41 = @($rb.Long | Where-Object { $_ -like 'START *' }); $en41 = @($rb.Long | Where-Object { $_ -like 'END *' })
    $cb = $rb.Capture
    if ($rb.Exit -ne 0) { $b41 += "(b) wrapper exit $($rb.Exit); $(& $tail41 $rb)" }
    if (($rb.Order -join ' / ') -cne 'SCRIPT [-Label]|[two words] / EXE [--order]|[with space] / LONG [over budget]') { $b41 += "(b) started [$($rb.Order -join ' / ')]" }
    if ($recs41.Count -ne 3 -or @($recs41 | Where-Object { $_.verdict -ne 'PASSED' -or $_.exitCode -ne 0 }).Count) { $b41 += "(b) records $(@($recs41 | ForEach-Object { "$($_.entry)=$($_.verdict)/$($_.exitCode)" }) -join ', ')" }
    if ($st41.Count -ne 1 -or $en41.Count -ne 1) { $b41 += "(b) completion marker: [$($rb.Long -join ' | ')]" }
    elseif (([datetime]::Parse(($en41[0] -split ' ')[-1]) - [datetime]::Parse(($st41[0] -split ' ')[-1])).TotalSeconds -lt 4) { $b41 += "(b) the long test did not run past its 2 s budget: [$($rb.Long -join ' | ')]" }
    foreach ($m in 'FX-LONG-END [over budget]', 'registry budget 2s not enforced', 'Test Suite Complete!') { if (-not $rb.Log.Contains($m)) { $b41 += "(b) transcript lacks '$m'" } }
    if ($rb.Out -notmatch 'Deadline: none') { $b41 += '(b) the wrapper did not announce that it waits for the end' }
    if ($null -eq $cb) { $b41 += '(b) no capture record' }
    elseif ($cb.outcome -ne 'COMPLETED' -or $cb.testExitCode -ne 0 -or $cb.stop -ne 'STOPPED' -or $cb.logStatus -ne 'CAPTURED' -or $cb.deadline -ne 'none' -or $null -ne $cb.timeoutSeconds) {
        $b41 += "(b) capture: outcome $($cb.outcome), exit $($cb.testExitCode), stop $($cb.stop), log $($cb.logStatus), deadline $($cb.deadline)/$($cb.timeoutSeconds)" }
    elseif ($en41.Count -eq 1 -and [datetime]::Parse($cb.stoppedUtc).ToUniversalTime() -lt [datetime]::Parse(($en41[0] -split ' ')[-1]).ToUniversalTime()) { $b41 += '(b) the capture stopped before the test ended' }
    if ($rb.Left.Count) { $b41 += "(b) processes of the fixture left: $($rb.Left -join ', ')" }
    $sb = & $sl41 $cb
    if ($null -eq $sb) { $b41 += '(b) the DbgView stand-in log holds no line' }
    elseif ($st41.Count -eq 1 -and $en41.Count -eq 1 -and $null -ne $cb) {
        $tS = & $ts41 (($st41[0] -split ' ')[-1]); $tE = & $ts41 (($en41[0] -split ' ')[-1]); $tStop = & $ts41 ([string]$cb.stoppedUtc)
        if ($sb.First -notlike 'DBGVIEW-STANDIN START *' -or $sb.FirstAt -gt $tS) { $b41 += "(b) the capture did not start before the test: first line '$($sb.First)', test START $($tS.ToString('o'))" }
        if ($sb.LastAt -lt $tE) { $b41 += "(b) the capture stopped recording before the test ended: last line $($sb.LastAt.ToString('o')), test END $($tE.ToString('o'))" }
        if ($sb.LastAt -gt $tStop) { $b41 += "(b) the capture recorded after the wrapper stopped it: last line $($sb.LastAt.ToString('o')), stoppedUtc $($tStop.ToString('o'))" }
    }
    # (c)
    Get-ChildItem (Join-Path $fx41 'logs') -Filter '*.capture.json' -ErrorAction SilentlyContinue | Remove-Item -Force
    $rc = & $run41 'deadline' @('-Configuration', 'Debug', '-Suite', 'FxTimeout', '-CaptureDbgView', '-TimeoutSeconds', '15')
    $cc = $rc.Capture
    if ($rc.Exit -ne 1 -or $rc.Out -notmatch '\[TIMEOUT\][^\r\n]*explicit deadline of 15s[^\r\n]*terminated and verified') { $b41 += "(c) exit $($rc.Exit), no verified TIMEOUT; $(& $tail41 $rc)" }
    if (@($rc.Long | Where-Object { $_ -like 'START *' }).Count -ne 1 -or @($rc.Long | Where-Object { $_ -like 'END *' }).Count -ne 0) { $b41 += "(c) the test was not running when the deadline expired, or it completed: [$($rc.Long -join ' | ')]" }
    if ($null -eq $cc) { $b41 += '(c) no capture record' }
    elseif ($cc.outcome -ne 'TIMEOUT' -or $cc.terminationVerified -ne $true -or $cc.stop -ne 'STOPPED' -or $cc.logStatus -ne 'CAPTURED' -or $cc.deadline -ne 'explicit' -or $cc.timeoutSeconds -ne 15) {
        $b41 += "(c) capture: outcome $($cc.outcome), termination $($cc.terminationVerified), stop $($cc.stop), log $($cc.logStatus), deadline $($cc.deadline)/$($cc.timeoutSeconds)" }
    if ($rc.Seconds -ge 45) { $b41 += "(c) the call took $([Math]::Round($rc.Seconds)) s" }
    if ($rc.Left.Count) { $b41 += "(c) processes of the fixture left: $($rc.Left -join ', ')" }
    $sc = & $sl41 $cc
    $stc = @($rc.Long | Where-Object { $_ -like 'START *' })
    if ($null -eq $sc) { $b41 += '(c) the DbgView stand-in log holds no line' }
    elseif ($stc.Count -eq 1 -and $null -ne $cc) {
        $tS = & $ts41 (($stc[0] -split ' ')[-1]); $tStop = & $ts41 ([string]$cc.stoppedUtc)
        if ($sc.First -notlike 'DBGVIEW-STANDIN START *' -or $sc.FirstAt -gt $tS) { $b41 += "(c) the capture did not start before the test: first line '$($sc.First)', test START $($tS.ToString('o'))" }
        if (($sc.LastAt - $tS).TotalSeconds -lt 5) { $b41 += "(c) the capture did not record while the test ran toward the deadline: last line $($sc.LastAt.ToString('o')), test START $($tS.ToString('o'))" }
        if ($sc.LastAt -gt $tStop) { $b41 += "(c) the capture recorded after the wrapper stopped it: last line $($sc.LastAt.ToString('o')), stoppedUtc $($tStop.ToString('o'))" }
    }
}
tc_check 'TEST-LOCALSUITES-041-real-entry-points-without-the-ci-runner-wait-for-the-end-and-a-given-timeout-ends-the-call' ($b41.Count -eq 0) ($b41 -join ' ### ')
} else {
    Write-Host "  [INFO] TEST-LOCALSUITES-041 (acceptance mode, -Acceptance) is not part of this run; its verdict comes from the elevated acceptance run" -ForegroundColor Yellow
}

} finally { Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests ({3})" -f $passed, $failed, $total, $(if ($Acceptance) { 'acceptance mode, with TEST-LOCALSUITES-041' } else { 'default mode, without the acceptance case TEST-LOCALSUITES-041' })) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-LOCALSUITES: local orchestration contract violated" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-LOCALSUITES: local orchestration contract holds" -ForegroundColor Green
exit 0
