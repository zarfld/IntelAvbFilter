# test_runner_results_json.ps1
# TEST-RESULTSJSON-*: Run-Tests-CI.ps1 writes a machine-readable results document (schema avb-runner-results/1)
# so that local orchestration (tools/archive/deprecated/LocalSuites.ps1) and CI evidence never parse console
# Format-Table output.
#
# Contract under test:
#   - one record per result row: verdict in the runner vocabulary (PASSED, FAILED, FAILED(TIMEOUT),
#     BLOCKED(PROVENANCE), BLOCKED(SAFETY), SKIPPED, COVERAGE-GAP, INCOMPLETE, INCONCLUSIVE, INFRA_FAILURE,
#     CLEANUP_FAILED), raw runner status, executed yes/no, the observed exit code ($null = none observed),
#     artifact path + SHA256, exact arguments, safety class, target DID, log path, configuration, and the
#     per-testcase verdict lines with adapter index/DID;
#   - categories stay distinct: SKIPPED is not a failure, COVERAGE-GAP is a required test not executed (nonpassing,
#     run INCOMPLETE - P0 full HIL coverage 2026-10-21), BLOCKED is not "not run", a run in which
#     everything was blocked is not success and reports zero executed tests;
#   - a missing exit code never counts as success; an unknown runner status throws instead of defaulting;
#   - -CaptureDbgView is rejected by this runner (it never captured); written atomically to -ResultsJson.
#
# Layers: unit tests of the real functions (extracted by AST) and behavioral runs of a sandboxed runner copy
# (AVB_TEST_SANDBOX=1, as in tests/unit/ci/test_hil_binary_provenance.ps1).  Nothing here opens
# \\.\IntelAvbFilter, queries PnP, touches services/adapters, or writes repository logs.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$RunCIPath = Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1'   # statuses, verdict map, results document: the shared executor (#486)

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-RESULTSJSON: machine-readable runner results" -ForegroundColor Cyan

$Tmp = Join-Path $env:TEMP ("resjson_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

# ---------------------------------------------------------------------------------------------------------
# Unit: real functions (AST-extracted from the shared executor tools/lib/AvbTestExecution.ps1; never executed here)
# ---------------------------------------------------------------------------------------------------------
$ast = [System.Management.Automation.Language.Parser]::ParseFile($RunCIPath, [ref]$null, [ref]$null)
$fn = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'ConvertTo-AvbRunnerVerdict' }, $true)
. ([scriptblock]::Create($fn.Extent.Text))
. (Join-Path $RepoRoot 'tools\lib\TestVerdict.ps1')

$map = [ordered]@{
    'PASSED' = 'PASSED'; 'FAILED' = 'FAILED'; 'FAILED(SKIP_ONLY)' = 'FAILED'; 'FAILED(TIMEOUT)' = 'FAILED(TIMEOUT)'
    'FAILED(INCONCLUSIVE)' = 'INCONCLUSIVE'; 'INCOMPLETE(NOT_IMPLEMENTED)' = 'INCOMPLETE'; 'FAILED(INFRA)' = 'INFRA_FAILURE'
    'FAILED(BUILD)' = 'INFRA_FAILURE'; 'INFRA_FAILURE' = 'INFRA_FAILURE'; 'CLEANUP_FAILED' = 'CLEANUP_FAILED'
    'BLOCKED' = 'BLOCKED(SAFETY)'; 'BLOCKED(SAFETY)' = 'BLOCKED(SAFETY)'; 'BLOCKED(PROVENANCE)' = 'BLOCKED(PROVENANCE)'
    'SKIPPED' = 'SKIPPED'; 'SKIPPED(INFRA)' = 'SKIPPED'; 'COVERAGE-GAP' = 'COVERAGE-GAP'
    # Q 2026-10-21: missing evidence vs observed damage vs unmet initial conditions stay distinct (all nonpassing).
    'INCONCLUSIVE_RESTORATION' = 'INCONCLUSIVE_RESTORATION'; 'FAILED_SETUP' = 'FAILED_SETUP'
    # Executed test, no functional FAIL, BLOCKED testcases (exit 3 confirmed by the lines) - not a functional failure.
    'BLOCKED(TESTCASE)' = 'BLOCKED(TESTCASE)'
    # Registered for another execution context (executionPolicy.executionContexts, #592 D4): never started, no functional verdict.
    'NOT_APPLICABLE(CONTEXT)' = 'NOT_APPLICABLE'
}
$bad = @(foreach ($k in $map.Keys) { $v = ConvertTo-AvbRunnerVerdict $k; if ($v -ne $map[$k]) { "$k -> $v" } })
tc_check 'TEST-RESULTSJSON-001-every-runner-status-maps-to-a-distinct-results-verdict' ($bad.Count -eq 0) ($bad -join '; ')

# Every status string the runner emits is in the table above (a new status must be mapped deliberately).
$src = [System.IO.File]::ReadAllText($RunCIPath)
$emitted = @([regex]::Matches($src, "(?:-Status\s+|Status\s*=\s*)[`"']([A-Z_()\-]+)[`"']") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
$unmapped = @($emitted | Where-Object { -not $map.Contains($_) })
$threw = $false; try { ConvertTo-AvbRunnerVerdict 'PASSED(SOMEHOW)' | Out-Null } catch { $threw = $true }
tc_check 'TEST-RESULTSJSON-002-unknown-status-throws-and-no-emitted-status-is-unmapped' ($threw -and $unmapped.Count -eq 0 -and $emitted.Count -ge 10) `
    ("threw={0}; emitted={1}; unmapped={2}" -f $threw, $emitted.Count, ($unmapped -join ','))

$tc = Get-AvbTestcaseVerdicts -Lines @('  [PASS] [Adapter0[VEN_8086:DEV_125B]] TC-RJ-001: ok', '[FAIL] TC-RJ-002/adapter:1: mismatch', 'noise', '[SKIP] TC-RJ-003: SKIP_UNSUPPORTED: no 1588')
tc_check 'TEST-RESULTSJSON-003-testcase-lines-keep-id-verdict-and-adapter' `
    ((@($tc).Count -eq 3) -and ($tc[0].Id -eq 'TC-RJ-001') -and ($tc[0].AdapterDid -eq '0x125B') -and ($tc[0].AdapterIndex -eq 0) -and
     ($tc[1].Verdict -eq 'FAIL') -and ($tc[1].AdapterIndex -eq 1) -and ($null -eq $tc[1].AdapterDid) -and ($tc[2].Verdict -eq 'SKIP_UNSUPPORTED')) `
    (($tc | ForEach-Object { "{0}:{1}:{2}:{3}" -f $_.Id, $_.Verdict, $_.AdapterIndex, $_.AdapterDid }) -join ' ')

# A missing exit code is never success: the verdict branch has no "$null -eq $exitCode" success path.
$verdictSuccessNull = [regex]::Matches($src, '\$exitCode -eq 0 -or \$null -eq \$exitCode').Count
tc_check 'TEST-RESULTSJSON-004-missing-exit-code-is-never-a-pass' ($verdictSuccessNull -eq 0) "$verdictSuccessNull success path(s) accept a missing exit code"

# ---------------------------------------------------------------------------------------------------------
# Behavioral: sandboxed runner copy
# ---------------------------------------------------------------------------------------------------------
$Tree  = Join-Path $Tmp 'tree'
$Fakes = Join-Path $Tmp 'fakes'
foreach ($d in (Join-Path $Tree 'tools\test'), (Join-Path $Tree 'tools\lib'), (Join-Path $Tree 'src'), (Join-Path $Tree 'include'), $Fakes) {
    New-Item -ItemType Directory -Path $d -Force | Out-Null
}
foreach ($f in 'Run-Tests-CI.ps1', 'Convert-Logs-To-JUnit.ps1') { Copy-Item (Join-Path $RepoRoot "tools\test\$f") (Join-Path $Tree "tools\test\$f") }
foreach ($f in 'TestVerdict.ps1', 'NativeExit.ps1', 'SourceDigest.ps1', 'ArtifactProvenance.ps1', 'HilLock.ps1', 'PhcRestoration.ps1', 'AvbTestExecution.ps1', 'AvbTestReport.ps1') { Copy-Item (Join-Path $RepoRoot "tools\lib\$f") (Join-Path $Tree "tools\lib\$f") }
# Suite selection: the registry reader and the registry (Run-Tests-CI dot-sources the reader and refuses to start without a
# valid registry, #486)
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1') (Join-Path $Tree 'tools\lib\AvbTestRegistry.ps1')
New-Item -ItemType Directory -Path (Join-Path $Tree 'tests') -Force | Out-Null
Copy-Item (Join-Path $RepoRoot 'tests\Registry.json') (Join-Path $Tree 'tests\Registry.json')
@'
function Get-AvbLifecycleSnapshot { return $null }
function Write-LifecycleDiff { param($Before, $After, $Label) return $false }
'@ | Set-Content (Join-Path $Tree 'tools\lib\Lib-AvbLifecycle.ps1') -Encoding UTF8
Copy-Item (Join-Path $RepoRoot 'src\avb_integration_fixed.c') (Join-Path $Tree 'src\avb_integration_fixed.c')
Copy-Item (Join-Path $RepoRoot 'include\intel_pci_ids.h')     (Join-Path $Tree 'include\intel_pci_ids.h')
$TreeRunner = Join-Path $Tree 'tools\test\Run-Tests-CI.ps1'

$Classes = 'rj_pass=ReadOnly;rj_fail=ReadOnly;rj_timeout=ReadOnly;rj_incomplete=ReadOnly;rj_inconclusive=ReadOnly;rj_skip=ReadOnly;' +
           'rj_noprov=ReadOnly;rj_cleanup=ReadOnly;rj_rel=ReadOnly;' +
           'rj_x3_blocked=ReadOnly;rj_x3_inconclusive=ReadOnly;rj_x3_bare=ReadOnly;rj_x3_fail=ReadOnly;rj_missing=ReadOnly'

function New-Fake([string]$Name, [string]$Body) {
    $p = Join-Path $Fakes "$Name.ps1"
    Set-Content -LiteralPath $p -Value $Body -Encoding UTF8
    return $p
}
function Get-Entry([string]$Path) { return ('ps1:' + $Path.Replace('\', '/')) }
function Write-Manifest([string[]]$Paths, [string]$Configuration) {
    $dir = Join-Path $Tree "build\tools\avb_test\x64\$Configuration"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $entries = @(foreach ($p in $Paths) {
        $n = [System.IO.Path]::GetFileNameWithoutExtension($p)
        [ordered]@{ name = $n; type = 'sandbox-fake'; enabled = $true; status = 'built'; reason = ''; artifact = "$n.ps1"
                    sha256 = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash; sourceRevision = 'sandbox-rev'; sourceDirty = $false }
    })
    $m = [ordered]@{ schemaVersion = 1; producer = 'test_runner_results_json.ps1'; configuration = $Configuration; platform = 'x64'; entries = $entries }
    ($m | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $dir 'test-build-manifest.json') -Encoding UTF8
}
function New-StateFile([string]$Path) {
    $state = [ordered]@{
        adapters = @(
            [ordered]@{ InstanceId = 'PCI\VEN_8086&DEV_125B&SUBSYS_00008086&REV_04\RJ01'; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = 'RJ I226' },
            [ordered]@{ InstanceId = 'PCI\VEN_8086&DEV_1533&SUBSYS_00008086&REV_03\RJ02'; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = 'RJ I210' }
        )
        # Capabilities: synthetic pass-through values (031: the document reports what the observation returned), NOT hardware
        # observations of any adapter.
        clock = @(
            [ordered]@{ Index = 0; Did = '0x125B'; Ok = $true; Timinca = 0x18000000; Tsauxc = 0; Capabilities = 0x11111111 },
            [ordered]@{ Index = 1; Did = '0x1533'; Ok = $true; Timinca = 0;          Tsauxc = 0; Capabilities = 0x22222222 }
        )
        # RJ02 carries the (sandbox) management interface, so the runner never resets it (P-d, #593 step 4): rj_cleanup's
        # Down stays until the session end, and 017/018/031 keep checking one incident with two observations and the end
        # observation as a read of its own (operator decision 2027-01-01, option a). Restoration itself: TEST-HILGATE-121.
        management = @(
            [ordered]@{ Index = 2; Source = 'default route 0.0.0.0/0 (sandbox)'; Pnp = 'PCI\VEN_8086&DEV_1533&SUBSYS_00008086&REV_03\RJ02'; Hardware = $true }
        )
    }
    ($state | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $Path -Encoding UTF8
}
function Invoke-Sandbox {
    param([string]$Name, [string[]]$Tests, [string]$Configuration = 'Debug', [string[]]$Extra = @(), [int]$Timeout = 60)
    $dir = Join-Path $Tmp $Name; $logs = Join-Path $dir 'logs'
    New-Item -ItemType Directory -Path $logs -Force | Out-Null
    $stateFile = Join-Path $dir 'state.json'; New-StateFile $stateFile
    $json = Join-Path $dir 'results.json'
    $envs = [ordered]@{
        AVB_TEST_SANDBOX = '1'; AVB_TEST_ADAPTER_STATE_FILE = $stateFile; AVB_TEST_SANDBOX_CLASSES = $Classes
        AVB_TEST_STATE_SETTLE_SECONDS = '1'; GITHUB_ACTIONS = ''; GITHUB_ENV = ''; AVB_HIL_TARGET_DID = ''
        AVB_HIL_AUTHORIZE_UNSAFE = ''; AVB_TEST_HEALTH_FAIL_AFTER = ''
        AVB_TEST_SANDBOX_SOURCE_REVISION = 'sandbox-rev'; AVB_TEST_SANDBOX_SOURCE_DIRTY = '0'
        AVB_TEST_SANDBOX_SOURCE_MODE = ''; AVB_TEST_SANDBOX_SOURCE_DIGEST = ''
    }
    $lines = @()
    foreach ($k in $envs.Keys) {
        if ($envs[$k] -eq '') { $lines += "Remove-Item Env:$k -ErrorAction SilentlyContinue" }
        else { $lines += ("`$env:{0} = '{1}'" -f $k, $envs[$k].Replace("'", "''")) }
    }
    $testsLit = ($Tests | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', '
    # The sandbox clears GITHUB_ACTIONS: a bare call would be a manual local run (provenance reported, not enforced,
    # Q 2026-11-03).  These runs record the enforced verdicts, including BLOCKED(PROVENANCE) of the 'noprov' fixture.
    if ($Extra -notcontains '-LocalDiagnostic') { $Extra = @($Extra) + '-EnforceProvenance' }
    $lines += "& '$TreeRunner' -Suite HardwareUnit -Tests @($testsLit) -TestTimeoutSeconds $Timeout -Configuration $Configuration -LogsDir '$logs' -ResultsJson '$json' $($Extra -join ' ')"
    $lines += 'exit $global:LASTEXITCODE'
    $wrapper = Join-Path $dir 'wrapper.ps1'
    $lines | Set-Content -LiteralPath $wrapper -Encoding UTF8
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$wrapper`""
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $dir
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(300000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT'; Doc = $null; Json = $json; Dir = $dir } }
    $doc = $null
    if (Test-Path -LiteralPath $json) { $doc = Get-Content -LiteralPath $json -Raw | ConvertFrom-Json }
    return @{ Exit = $p.ExitCode; Out = ($o.Result + "`n" + $e.Result); Doc = $doc; Json = $json; Dir = $dir }
}
function Get-Rec($r, [string]$Stem) { if ($null -eq $r.Doc) { return $null }; return @(@($r.Doc.records) | Where-Object { $_.name -like "$Stem.ps1*" -and -not $_.check })[0] }
function Show-Rec($rec) {
    if ($null -eq $rec) { return '<no record>' }
    return ("verdict={0} status={1} executed={2} exit={3} class={4} args='{5}' sha={6} log={7} tcs={8}" -f $rec.verdict, $rec.status, $rec.executed, $rec.exitCode,
            $rec.safetyClass, $rec.arguments, [bool]$rec.artifactSha256, [bool]$rec.logPath, @($rec.testcases).Count)
}
function Tail($r) { return (($r.Out -split "`n" | Select-Object -Last 12) -join ' | ') }

$pPass  = New-Fake 'rj_pass' "Write-Host '  [PASS] [Adapter0[VEN_8086:DEV_125B]] TC-RJ-001: ok'`r`nWrite-Host '  [PASS] TC-RJ-002/adapter:1: ok'`r`nexit 0"
$pFail  = New-Fake 'rj_fail' "Write-Host '  [FAIL] [Adapter1[VEN_8086:DEV_1533]] TC-RJ-010: register mismatch'`r`nexit 3"
$pTime  = New-Fake 'rj_timeout' "Write-Host '  [INFO] hanging'`r`nStart-Sleep -Seconds 60`r`nexit 0"
$pInc   = New-Fake 'rj_incomplete' "Write-Host '  [SKIP] TC-RJ-020: SKIP_NOT_IMPLEMENTED: driver lacks it'`r`nexit 0"
$pIncl  = New-Fake 'rj_inconclusive' "Write-Host '  [INCONCLUSIVE] TC-RJ-030: no evidence'`r`nexit 0"
$pSkip  = New-Fake 'rj_skip' "Write-Host '  [SKIP] TC-RJ-040: SKIP_UNSUPPORTED: adapter lacks capability'`r`nexit 2"
$pNoProv = New-Fake 'rj_noprov' "Write-Host 'MUST NOT RUN'`r`nexit 0"
$pClean = New-Fake 'rj_cleanup' ("`$sf = `$env:AVB_TEST_ADAPTER_STATE_FILE; `$s = Get-Content -LiteralPath `$sf -Raw | ConvertFrom-Json; " +
                                 "@(`$s.adapters | Where-Object { `$_.InstanceId -match 'DEV_1533' })[0].AdminStatus = 'Down'; " +
                                 "(`$s | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath `$sf -Encoding UTF8`r`nWrite-Host '  [PASS] TC-RJ-050: ok'`r`nexit 0")
Write-Manifest @($pPass, $pFail, $pTime, $pInc, $pIncl, $pSkip, $pClean) 'Debug'   # rj_noprov deliberately absent

# --- Run A: one item per category, Debug -----------------------------------------------------------------
$rA = Invoke-Sandbox 'runA' @((Get-Entry $pPass), (Get-Entry $pFail), (Get-Entry $pTime), (Get-Entry $pInc), (Get-Entry $pIncl), (Get-Entry $pSkip),
                              (Get-Entry $pNoProv), (Get-Entry $pClean)) -Timeout 8
$docOk = ($null -ne $rA.Doc) -and ($rA.Doc.schema -eq 'avb-runner-results/1')
tc_check 'TEST-RESULTSJSON-010-completed-run-writes-the-results-document' ($docOk -and (@(Get-ChildItem -LiteralPath $rA.Dir -Filter '*.tmp-*').Count -eq 0)) (Tail $rA)
if (-not $docOk) {
    Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
    exit 1
}
$recPass = Get-Rec $rA 'rj_pass'; $recFail = Get-Rec $rA 'rj_fail'; $recTime = Get-Rec $rA 'rj_timeout'
$recInc = Get-Rec $rA 'rj_incomplete'; $recIncl = Get-Rec $rA 'rj_inconclusive'; $recSkip = Get-Rec $rA 'rj_skip'
$recNoProv = Get-Rec $rA 'rj_noprov'; $recClean = Get-Rec $rA 'rj_cleanup'
$recState = @(@($rA.Doc.records) | Where-Object { $_.check -and $_.verdict -eq 'CLEANUP_FAILED' })

tc_check 'TEST-RESULTSJSON-011-passed-record-carries-exit-artifact-hash-log-and-adapter-testcases' `
    (($recPass.verdict -eq 'PASSED') -and $recPass.executed -and ($recPass.exitCode -eq 0) -and ($recPass.artifactSha256 -eq (Get-FileHash -LiteralPath $pPass).Hash) -and
     $recPass.logPath -and (Test-Path -LiteralPath $recPass.logPath) -and ($recPass.safetyClass -eq 'ReadOnly') -and ($recPass.configuration -eq 'Debug') -and
     (@($recPass.testcases).Count -eq 2) -and (@($recPass.testcases)[0].AdapterDid -eq '0x125B') -and (@($recPass.testcases)[1].AdapterIndex -eq 1)) (Show-Rec $recPass)
tc_check 'TEST-RESULTSJSON-012-failure-keeps-the-exact-exit-code-and-failing-testcase' `
    (($recFail.verdict -eq 'FAILED') -and ($recFail.exitCode -eq 3) -and (@($recFail.testcases).Count -eq 1) -and (@($recFail.testcases)[0] -isnot [array]) -and
     (@($recFail.testcases)[0].Id -eq 'TC-RJ-010') -and (@($recFail.testcases)[0].Verdict -eq 'FAIL') -and (@($recFail.testcases)[0].AdapterDid -eq '0x1533')) (Show-Rec $recFail)
tc_check 'TEST-RESULTSJSON-013-timeout-is-executed-with-no-observed-exit-code' `
    (($recTime.verdict -eq 'FAILED(TIMEOUT)') -and $recTime.executed -and ($null -eq $recTime.exitCode)) (Show-Rec $recTime)
tc_check 'TEST-RESULTSJSON-014-incomplete-and-inconclusive-are-distinct-categories' `
    (($recInc.verdict -eq 'INCOMPLETE') -and ($recIncl.verdict -eq 'INCONCLUSIVE') -and ($recInc.exitCode -eq 0)) ("incomplete: {0} | inconclusive: {1}" -f (Show-Rec $recInc), (Show-Rec $recIncl))
# Q 2026-11-03: every hardware suite is mandatory verification - exit 2 (SKIP_ONLY: nothing verified) is a failure, never a
# skipped-but-passing run (was: "skipped is not converted to a failure", the HardwareUnit rule before the two-suite contract).
tc_check 'TEST-RESULTSJSON-015-skip-only-in-a-hardware-suite-is-not-verification' `
    (($recSkip.verdict -eq 'FAILED') -and ($recSkip.status -eq 'FAILED(SKIP_ONLY)') -and ($recSkip.exitCode -eq 2) -and ($rA.Doc.overall -ne 'PASSED')) (Show-Rec $recSkip)
tc_check 'TEST-RESULTSJSON-016-blocked-items-are-recorded-as-not-executed-with-their-reason' `
    (($recNoProv.verdict -eq 'BLOCKED(PROVENANCE)') -and -not $recNoProv.executed -and ($null -eq $recNoProv.exitCode) -and ($recNoProv.reason -match 'TC-SAFETY-GATE-002') -and
     ($rA.Out -notmatch 'MUST NOT RUN')) ("noprov: {0}" -f (Show-Rec $recNoProv))
# Decision B (Q 2026-10-22): one persistent discrepancy = ONE incident; every independent check stays a visible record.
# The per-test check (TC-INFRA-STATE-001) opens the incident; the end-of-suite session check (TC-INFRA-SESSION-002)
# confirms the SAME incident - two observations, one incident.  Since Q 2026-10-28 both are cleanup results in the
# document's 'cleanup' list (never result rows); the test's own functional verdict stays PASSED.
$cln = @(if ($rA.Doc.PSObject.Properties['cleanup']) { @($rA.Doc.cleanup) })
$recPer = @($cln | Where-Object { $_.testcase -eq 'TC-INFRA-STATE-001' -and $_.outcome -eq 'FAILED' })
$recSes = @($cln | Where-Object { $_.testcase -eq 'TC-INFRA-SESSION-002' -and $_.outcome -eq 'FAILED' })
$incPer = @(if ($recPer.Count -eq 1) { @($recPer[0].incidents) })
$incSes = @(if ($recSes.Count -eq 1) { @($recSes[0].incidents) })
tc_check 'TEST-RESULTSJSON-017-cleanup-failure-is-a-check-record-separate-from-the-test-verdict' `
    (($recClean.verdict -eq 'PASSED') -and ($recPer.Count -eq 1) -and ($recSes.Count -eq 1) -and ($recState.Count -eq 0) -and
     ($recPer[0].record -match 'rj_cleanup') -and ($recClean.cleanup.outcome -eq 'FAILED') -and
     ($incPer.Count -eq 1) -and ($incSes.Count -eq 1) -and ($incPer[0].role -eq 'opened') -and ($incSes[0].role -eq 'confirmed') -and
     ($incPer[0].incidentId -eq $incSes[0].incidentId)) `
    ("test: {0} | per-test records={1} session records={2} incidents per-test=[{3}] session=[{4}]" -f (Show-Rec $recClean), $recPer.Count, $recSes.Count,
     (($incPer | ForEach-Object { "$($_.incidentId):$($_.role)" }) -join ','), (($incSes | ForEach-Object { "$($_.incidentId):$($_.role)" }) -join ','))
$c = $rA.Doc.counts
# FAILED = rj_fail + rj_skip (exit 2 SKIP_ONLY is FAILED(SKIP_ONLY) in a hardware suite since Q 2026-11-03; was SKIPPED).
tc_check 'TEST-RESULTSJSON-018-summary-counts-executed-vs-not-executed-and-overall-matches-exit' `
    (($rA.Doc.executedCount -eq 7) -and ($rA.Doc.notExecutedCount -eq 1) -and ($c.PASSED -eq 2) -and ($c.FAILED -eq 2) -and ($c.SKIPPED -eq 0) -and ($c.'FAILED(TIMEOUT)' -eq 1) -and
     # Q 2026-10-28: no CLEANUP_FAILED result row any more; the cleanup observations (per-test + session) and their one
     # incident are summarized separately from the functional counts.
     ($c.'BLOCKED(PROVENANCE)' -eq 1) -and ($c.CLEANUP_FAILED -eq 0) -and
     ($rA.Doc.cleanupObservations -eq 2) -and (@($rA.Doc.cleanupIncidents).Count -eq 1) -and (@(@($rA.Doc.cleanupIncidents)[0].observations).Count -eq 2) -and
     ($rA.Doc.overall -eq 'FAILED') -and ($rA.Doc.exitCode -eq 1) -and ($rA.Exit -eq 1) -and ($rA.Doc.evidenceClass -eq 'sandbox')) `
    ("executed={0} notExecuted={1} counts={2} observations={6} incidents={7} overall={3} doc.exit={4} exit={5}" -f $rA.Doc.executedCount, $rA.Doc.notExecutedCount, ($c | ConvertTo-Json -Compress), $rA.Doc.overall, $rA.Doc.exitCode, $rA.Exit, $rA.Doc.cleanupObservations, @($rA.Doc.cleanupIncidents).Count)

# #560 (minimal increment): one UTC progress line right before each started test and one right after its verdict, carrying
# the results document's status.  Order: START, the test's own output, END.  A blocked item is never started: no START/END.
$outA = @($rA.Out -split "`r?`n")
function Get-LineIndex([string]$Pattern) { for ($i = 0; $i -lt $outA.Count; $i++) { if ($outA[$i] -match $Pattern) { return $i } }; return -1 }
$progBad = @()
foreach ($p in @(@('rj_pass', $recPass, 'TC-RJ-001: ok'), @('rj_fail', $recFail, 'TC-RJ-010: register mismatch'), @('rj_timeout', $recTime, '\[INFO\] hanging'))) {
    $iS = Get-LineIndex ('^\[\d\d:\d\d:\d\d\.\d{3}Z\] START ' + $p[0] + '\.ps1')
    $iO = Get-LineIndex $p[2]
    $iE = Get-LineIndex ('^\[\d\d:\d\d:\d\d\.\d{3}Z\] END   ' + $p[0] + '\.ps1 ' + [regex]::Escape([string]$p[1].status) + '$')
    if (-not ($iS -ge 0 -and $iO -gt $iS -and $iE -gt $iO)) { $progBad += "$($p[0]): start=$iS output=$iO end=$iE (status $($p[1].status))" }
}
if ((Get-LineIndex '\] (START|END  ) rj_noprov') -ge 0) { $progBad += 'rj_noprov (never started) has a START/END line' }
tc_check 'TEST-RESULTSJSON-030-progress-start-before-and-end-with-status-after-each-started-test' ($progBad.Count -eq 0) ($progBad -join '; ')

# #444 AC6 first part (#592 F3, TC-HIL-POLICY-05): the document carries the present hardware at session start and end, as
# the runner observed it (ConvertTo-AvbHardwareObservation): the driver's entries with their capability masks and the Intel
# PnP adapters.  rj_cleanup sets RJ02 Down during the run, so the end observation is a read of its own.  Nothing judged.
$hwBad = @()
$hw = $rA.Doc.PSObject.Properties['hardware']
if (-not $hw -or $null -eq $hw.Value) { $hwBad += 'no hardware section' } else {
    $hs = $hw.Value.sessionStart; $he = $hw.Value.sessionEnd
    if (-not $hs -or $hs.kind -ne 'hardware' -or $hs.phase -ne 'start') { $hwBad += "sessionStart: $($hs | ConvertTo-Json -Depth 1 -Compress)" }
    if (-not $he -or $he.kind -ne 'hardware' -or $he.phase -ne 'end') { $hwBad += "sessionEnd: $($he | ConvertTo-Json -Depth 1 -Compress)" }
    if ($hs -and $he) {
        $drv = @(@($hs.adapters) | Where-Object { $_.enumeratedByDriver -eq $true } | ForEach-Object { '{0}={1}' -f $_.did, $_.capabilities }) -join ','
        if ($drv -cne '0x125B=0x11111111,0x1533=0x22222222') { $hwBad += "driver entries at start: '$drv'" }
        $adm = { param($o) @(@($o.adapters) | Where-Object { $_.instance -like '*\RJ02' })[0].adminStatus }
        if ((& $adm $hs) -ne 'Up' -or (& $adm $he) -ne 'Down') { $hwBad += "RJ02 admin start '$(& $adm $hs)' end '$(& $adm $he)' (expected Up -> Down)" }
        if (@(@($hs.adapters) | Where-Object { $_.instance -like '*\RJ0[12]' }).Count -ne 2) { $hwBad += 'sessionStart does not list both PnP adapters' }
        foreach ($k in 'verdict', 'coverage', 'overall') { if ($hw.Value.PSObject.Properties[$k] -or $hs.PSObject.Properties[$k]) { $hwBad += "hardware section judges ($k)" } }
    }
}
tc_check 'TEST-RESULTSJSON-031-the-document-reports-the-present-hardware-at-session-start-and-end' ($hwBad.Count -eq 0) ($hwBad -join '; ')

# #592 W1 (TC-HIL-POLICY-06, operator decision 2026-12-25): the session-end observation goes into the journal of the last
# test that started, and each invocation of the report shows the hardware records of its own journal - the report and the
# journal agree, the last invocation included (HIL 51910632328: its journal had start,end, its report entry only start).
$jhBad = @(); $endSeen = 0
foreach ($inv in @($rA.Doc.report.invocations)) {
    if (-not $inv.Journal -or -not (Test-Path -LiteralPath $inv.Journal)) { continue }
    $jr = @([System.IO.File]::ReadAllLines($inv.Journal) | Where-Object { $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { $null } } |
            Where-Object { $_ -and $_.kind -eq 'hardware' } | ForEach-Object { $_.phase }) -join ','
    $rp = @(@($inv.Hardware) | Where-Object { $_ } | ForEach-Object { $_.phase }) -join ','
    if ($jr -match 'end') { $endSeen++ }
    if ($jr -cne $rp) { $jhBad += "$($inv.Entry): journal '$jr' report '$rp'" }
}
if ($endSeen -ne 1) { $jhBad += "session-end record in $endSeen journals (expected exactly 1: the last test that started)" }
tc_check 'TEST-RESULTSJSON-033-each-invocation-shows-the-hardware-records-of-its-own-journal-session-end-included' ($jhBad.Count -eq 0) ($jhBad -join '; ')

# #444 AC1/AC6 reporting part (#592 F4, TC-HIL-POLICY-01/02): the hardware section carries the adapter view and the family
# coverage of the session start (ConvertTo-AvbHardwareSection). The sandbox's driver entries have no NET_LUID, so no identity
# is VERIFIED and every result of these legacy-text fakes is unattributed: no family may be VERIFIED; rj_fail's DEV_1533
# failure makes I210 FAILED, rj_pass's DEV_125B pass leaves I226 NOT_VERIFIED; families without an adapter are NOT_PRESENT.
$vwBad = @()
if (-not $hw -or $null -eq $hw.Value) { $vwBad += 'no hardware section' } else {
    $av = $hw.Value.PSObject.Properties['adapterView']; $fc = $hw.Value.PSObject.Properties['familyCoverage']
    if (-not $av -or $null -eq $av.Value) { $vwBad += "no adapter view (viewError '$($hw.Value.viewError)')" }
    elseif ($av.Value.kind -ne 'adapter-view' -or $av.Value.configuration -ne 'Debug') { $vwBad += "adapter view kind '$($av.Value.kind)' configuration '$($av.Value.configuration)'" }
    else {
        $fams = @(@($av.Value.adapters) | ForEach-Object { "$($_.did)=$($_.family)/$($_.identity)" } | Sort-Object -Unique) -join ','
        if ($fams -cne '0x125B=I226/UNRESOLVED,0x1533=I210/UNRESOLVED') { $vwBad += "adapter rows: '$fams'" }
        if (@(@($av.Value.adapters) | Where-Object { @($_.testcases).Count }).Count) { $vwBad += 'a result is attributed to an adapter without a verified identity' }
    }
    if (-not $fc -or $null -eq $fc.Value) { $vwBad += 'no family coverage' } else {
        $st = @(@($fc.Value.families) | ForEach-Object { "$($_.family)=$($_.state)" }) -join ','
        if ($st -cne 'I226=NOT_VERIFIED,I210=FAILED,I350=NOT_VERIFIED,E610=NOT_VERIFIED,I217=NOT_VERIFIED,I219=NOT_VERIFIED') { $vwBad += "family states: '$st'" }
        $i226 = @(@($fc.Value.families) | Where-Object { $_.family -eq 'I226' })[0]
        if (-not $i226 -or $i226.reason -ne 'NO_ATTRIBUTED_PASS' -or $i226.unattributed.passed -lt 1) { $vwBad += "I226: $($i226 | ConvertTo-Json -Depth 3 -Compress)" }
    }
    if ($hw.Value.viewError) { $vwBad += "viewError '$($hw.Value.viewError)'" }
}
tc_check 'TEST-RESULTSJSON-032-the-hardware-section-carries-the-adapter-view-and-family-coverage' ($vwBad.Count -eq 0) ($vwBad -join '; ')

# --- Run B: everything blocked - not success, zero executed --------------------------------------------------
$rB = Invoke-Sandbox 'runB' @((Get-Entry $pNoProv))
tc_check 'TEST-RESULTSJSON-019-all-blocked-run-is-not-success-and-reports-zero-executed' `
    (($null -ne $rB.Doc) -and ($rB.Doc.executedCount -eq 0) -and ($rB.Doc.overall -ne 'PASSED') -and ($rB.Doc.exitCode -ne 0) -and ($rB.Exit -ne 0) -and
     ($rB.Doc.counts.'BLOCKED(PROVENANCE)' -eq 1)) `
    ("doc={0} executed={1} overall={2} exit={3}" -f ($null -ne $rB.Doc), $(if ($rB.Doc) { $rB.Doc.executedCount }), $(if ($rB.Doc) { $rB.Doc.overall }), $rB.Exit)

# --- Run C: Release configuration keeps its identity -------------------------------------------------------
$pRel = New-Fake 'rj_rel' "Write-Host '  [PASS] TC-RJ-060: ok'`r`nexit 0"
Write-Manifest @($pRel) 'Release'
$rC = Invoke-Sandbox 'runC' @((Get-Entry $pRel)) -Configuration 'Release'
$recRel = Get-Rec $rC 'rj_rel'
tc_check 'TEST-RESULTSJSON-020-configuration-is-recorded-per-document-and-record' `
    (($null -ne $recRel) -and ($rC.Doc.configuration -eq 'Release') -and ($recRel.configuration -eq 'Release') -and ($recRel.verdict -eq 'PASSED') -and ($rC.Exit -eq 0) -and ($rC.Doc.overall -eq 'PASSED')) `
    ("{0} | doc cfg={1}" -f (Show-Rec $recRel), $(if ($rC.Doc) { $rC.Doc.configuration }))

# --- 028: a registered hardware test whose binary is missing fails the hardware suite (FAILED(BUILD)), never SKIPPED ---
$rMiss = Invoke-Sandbox 'runMiss' @((Get-Entry (Join-Path $Fakes 'rj_missing.ps1')))
$recMiss = Get-Rec $rMiss 'rj_missing'
tc_check 'TEST-RESULTSJSON-028-missing-binary-in-a-hardware-suite-is-a-build-failure' `
    (($null -ne $recMiss) -and ($recMiss.status -eq 'FAILED(BUILD)') -and (-not $recMiss.executed) -and ($rMiss.Exit -eq 1) -and ($rMiss.Doc.overall -eq 'FAILED')) `
    ("{0} | exit={1} overall={2}" -f (Show-Rec $recMiss), $rMiss.Exit, $(if ($rMiss.Doc) { $rMiss.Doc.overall }))

# --- 027: the installed driver is identified by SHA256 (local Debug/Release build or the staged CI package) and
#     recorded per run; a runner never installs or replaces a driver ---------------------------------------------
$fnId = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-AvbInstalledDriverIdentity' }, $true)
if ($fnId) {
    . ([scriptblock]::Create($fnId.Extent.Text))
    $idRoot = Join-Path $Tmp 'drvid'
    foreach ($c in 'Debug', 'Release') { New-Item -ItemType Directory -Path (Join-Path $idRoot "build\x64\$c\IntelAvbFilter") -Force | Out-Null; Set-Content -LiteralPath (Join-Path $idRoot "build\x64\$c\IntelAvbFilter\IntelAvbFilter.sys") -Value "image $c" -Encoding ASCII }
    $inst = Join-Path $idRoot 'installed.sys'
    Set-Content -LiteralPath $inst -Value 'image Release' -Encoding ASCII
    $iRelAsDbg = Get-AvbInstalledDriverIdentity -InstalledPath $inst -RepoRoot $idRoot -Configuration 'Debug' -StagedSha256 ''
    $iRel = Get-AvbInstalledDriverIdentity -InstalledPath $inst -RepoRoot $idRoot -Configuration 'Release' -StagedSha256 ''
    $iNone = Get-AvbInstalledDriverIdentity -InstalledPath (Join-Path $idRoot 'absent.sys') -RepoRoot $idRoot -Configuration 'Debug' -StagedSha256 ''
    Set-Content -LiteralPath $inst -Value 'image other' -Encoding ASCII
    $otherSha = (Get-FileHash -LiteralPath $inst -Algorithm SHA256).Hash
    $iOther = Get-AvbInstalledDriverIdentity -InstalledPath $inst -RepoRoot $idRoot -Configuration 'Debug' -StagedSha256 ''
    $iStaged = Get-AvbInstalledDriverIdentity -InstalledPath $inst -RepoRoot $idRoot -Configuration 'Debug' -StagedSha256 $otherSha
    $idBad = @()
    if (-not ($iRelAsDbg.identifiedAs -eq 'Release' -and $iRelAsDbg.matchesConfiguration -eq $false -and $iRelAsDbg.sha256 -match '^[0-9A-F]{64}$')) { $idBad += "release-as-debug: $($iRelAsDbg | ConvertTo-Json -Compress)" }
    if (-not ($iRel.identifiedAs -eq 'Release' -and $iRel.matchesConfiguration -eq $true)) { $idBad += "release: $($iRel | ConvertTo-Json -Compress)" }
    if (-not ($iNone.identifiedAs -eq 'NOT_INSTALLED' -and $iNone.matchesConfiguration -eq $false -and $null -eq $iNone.sha256)) { $idBad += "absent: $($iNone | ConvertTo-Json -Compress)" }
    if (-not ($iOther.identifiedAs -eq 'UNIDENTIFIED' -and $iOther.matchesConfiguration -eq $false)) { $idBad += "other: $($iOther | ConvertTo-Json -Compress)" }
    if (-not ($iStaged.identifiedAs -eq 'STAGED' -and $iStaged.matchesConfiguration -eq $true)) { $idBad += "staged: $($iStaged | ConvertTo-Json -Compress)" }
    if ($fnId.Extent.Text -match '(?i)netcfg|pnputil|Install-Driver|Copy-Item|sc\.exe|Start-Service|Stop-Service') { $idBad += 'identification function changes driver state' }
    if (-not ($rA.Doc -and $rA.Doc.PSObject.Properties['installedDriver'] -and $rA.Doc.installedDriver.PSObject.Properties['identifiedAs'])) { $idBad += 'results document has no installedDriver.identifiedAs' }
    tc_check 'TEST-RESULTSJSON-027-installed-driver-configuration-is-identified-by-hash-without-installing' ($idBad.Count -eq 0) ($idBad -join ' ### ')
} else {
    tc_fail 'TEST-RESULTSJSON-027-installed-driver-configuration-is-identified-by-hash-without-installing' 'Get-AvbInstalledDriverIdentity missing in tools/lib/AvbTestExecution.ps1'
}

# --- Budget record (#486 AC-16, Increment 7, Q 2026-12-15: effective parameters, budgets and their origin in results.json
# and the transcript; the derived budget is reported, never applied) ----------------------------------------------------
# 028 (unit, the real registry, no production test name): the first invocation (registry order) whose build compiles a
# program-source record with an environment-overridable count that repeats declared durations, in a scheduled suite with a
# reserve.  Canonical environment -> the count's registry value with origin 'registry'; the count's variable set to another
# value inside its range -> that value with origin env:<variable>, and the need changes by exactly (value difference) x
# (the durations that repeat with it, x adapters for an adapter scope) - calculated here from the registry rows, not by the
# executor.  An entry without a registered invocation gets no derived budget and says so.
$fnBR = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-AvbItemBudgetRecord' }, $true)
if ($null -ne $fnBR) {
    . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
    . ([scriptblock]::Create($fnBR.Extent.Text))
    $brBad = @()
    $regBR = (Read-AvbTestRegistry -Path (Join-Path $RepoRoot 'tests\Registry.json')).Registry
    $script:IsSandbox = $false
    $HilTestTimeoutPerAdapter = Get-AvbTestPolicyTable -Registry $regBR -Table PerAdapterTimeout
    $HilTestTimeoutSeconds = Get-AvbTestPolicyTable -Registry $regBR -Table FixedTimeout
    $pick = $null
    foreach ($src in @($regBR.programs | Where-Object { $_.kind -eq 'source' -and [string]$_.role -ceq 'program-source' -and $_.PSObject.Properties['testParameters'] })) {
        foreach ($c in @($src.testParameters | Where-Object { [string]$_.unit -ceq 'count' -and $_.PSObject.Properties['override'] -and ([string]$_.override).StartsWith('env:') })) {
            $rep = @($src.testParameters | Where-Object { $_.PSObject.Properties['budget'] -and [string]$_.budget.PSObject.Properties['repeat'].Value -ceq [string]$c.name })
            if (-not $rep.Count) { continue }
            foreach ($prog in @($regBR.programs | Where-Object { $_.kind -eq 'executable' })) {
                $builds = @(foreach ($t in @($prog.build.targets)) { foreach ($n in 'Source', 'ExtraSources') { if ($t.properties.PSObject.Properties[$n]) { ([string]$t.properties.$n) -split '\s+' } } }) | Where-Object { $_ -and $_.Replace('\', '/') -ieq ([string]$src.path).Replace('\', '/') }
                if (-not @($builds).Count) { continue }
                foreach ($v in @($prog.invocations)) { foreach ($m in @($v.suiteMemberships | Where-Object { $_.disposition -eq 'scheduled' })) {
                    $su = @($regBR.suites | Where-Object { $_.id -eq $m.suiteId -and $_.PSObject.Properties['budgetReservePercent'] })
                    if ($su.Count -and $null -eq $pick) { $pick = @{ Key = [string]$v.runnerKey; Suite = [string]$m.suiteId; Cnt = $c; Rep = $rep } } } }
            }
        }
    }
    if ($null -eq $pick) { $brBad += 'no registered invocation builds an environment-overridable count that repeats durations (coverage not established)' }
    else {
        $var = ([string]$pick.Cnt.override).Substring(4); $v0 = [long]$pick.Cnt.value
        $v1 = if ($null -ne $pick.Cnt.PSObject.Properties['maximum'] -and $v0 + 1 -le [long]$pick.Cnt.maximum) { $v0 + 1 } else { $v0 - 1 }
        $common = @{ RepoRoot = $RepoRoot; Registry = $regBR; Entry = $pick.Key; Suite = $pick.Suite; SuiteSeconds = 300; SuiteSecondsOrigin = 'fixture'; AdapterCount = 1; AuthorizedSeconds = 300; Enforced = $true }
        $b0 = Get-AvbItemBudgetRecord @common -Environment @{}
        $b1 = Get-AvbItemBudgetRecord @common -Environment @{ $var = [string]$v1 }
        $row = { param($b) if ($null -eq $b.derived) { $null } else { @($b.derived.parameters | Where-Object { $_.name -ceq [string]$pick.Cnt.name })[0] } }
        $r0 = & $row $b0; $r1 = & $row $b1
        if ($null -eq $r0 -or $r0.value -ne $v0 -or $r0.origin -cne 'registry') { $brBad += "canonical: $($pick.Cnt.name) row $($r0 | ConvertTo-Json -Compress), expected value $v0 origin registry ($($b0.derivedNote))" }
        if ($null -eq $r1 -or $r1.value -ne $v1 -or $r1.origin -cne "env:$var") { $brBad += "override: $($pick.Cnt.name) row $($r1 | ConvertTo-Json -Compress), expected value $v1 origin env:$var ($($b1.derivedNote))" }
        $perUnit = [decimal]0; foreach ($d in $pick.Rep) { $u = [decimal][long]$d.value; if ([string]$d.unit -ceq 'ms') { $u = $u / 1000 }; if ($d.budget.PSObject.Properties['times']) { $u *= [long]$d.budget.times }; $perUnit += $u }
        if ($null -ne $b0.derived -and $null -ne $b1.derived -and ([decimal]$b1.derived.needSeconds - [decimal]$b0.derived.needSeconds) -ne (($v1 - $v0) * $perUnit)) { $brBad += "need $($b0.derived.needSeconds) -> $($b1.derived.needSeconds), expected a change of $(($v1 - $v0) * $perUnit) s" }
        if ($b0.authorizedSeconds -ne 300 -or -not $b0.enforced -or $b0.adapterCount -ne 1 -or $b0.authorizedInputs[0] -cne 'fixture 300s') { $brBad += "authorized part: $($b0 | ConvertTo-Json -Compress -Depth 2)" }
        $want = @(@('fixture 300s') + @(if ($HilTestTimeoutPerAdapter.Contains($pick.Key)) { 'executionPolicy.perAdapterTimeout' }) + @(if ($HilTestTimeoutSeconds.Contains($pick.Key)) { 'executionPolicy.fixedTimeoutSeconds' }))
        if (($b0.authorizedInputs -join '|') -cne ($want -join '|')) { $brBad += "authorized inputs [$($b0.authorizedInputs -join ', ')], expected [$($want -join ', ')]" }
        Write-Host ("  budget record {0} ({1}): {2} {3} [{4}] -> {5} [{6}]; need {7} -> {8} s" -f $pick.Key, $pick.Suite, $pick.Cnt.name, $r0.value, $r0.origin, $r1.value, $r1.origin, $b0.derived.needSeconds, $b1.derived.needSeconds)
    }
    $bU = Get-AvbItemBudgetRecord -RepoRoot $RepoRoot -Registry $regBR -Entry 'ps1:tests/zz/not_registered.ps1' -Suite HardwareUnit -SuiteSeconds 300 -SuiteSecondsOrigin 'fixture' -AuthorizedSeconds 300 -Enforced $false -Environment @{}
    if ($null -ne $bU.derived -or $bU.derivedNote -cne 'no registered invocation: no derived budget' -or $bU.adapterOrigin -cne 'not observed' -or $bU.enforced) { $brBad += "unregistered: $($bU | ConvertTo-Json -Compress -Depth 2)" }
    tc_check 'TEST-RESULTSJSON-028-budget-record-keeps-canonical-and-override-values-with-their-origin' ($brBad.Count -eq 0) ($brBad -join ' ### ')
} else {
    tc_fail 'TEST-RESULTSJSON-028-budget-record-keeps-canonical-and-override-values-with-their-origin' 'Get-AvbItemBudgetRecord missing in tools/lib/AvbTestExecution.ps1'
}
# 029 (behavioral, Run A): every executed record carries its budget - the authorized budget the sandbox applied (-TestTimeoutSeconds
# 8), enforced, the adapter count with its origin - and the transcript names it; the unregistered fake has no derived budget.
$recBP = Get-Rec $rA 'rj_pass'
$bpOk = ($null -ne $recBP) -and $recBP.PSObject.Properties['budget'] -and ($null -ne $recBP.budget) -and ($recBP.budget.authorizedSeconds -eq 8) -and
        ((@($recBP.budget.authorizedInputs) -join '|') -ceq '-TestTimeoutSeconds 8s|AVB_TEST_SANDBOX_TIMEOUTS') -and ($recBP.budget.enforced -eq $true) -and ($null -ne $recBP.budget.adapterOrigin) -and
        ($null -eq $recBP.budget.derived) -and ($recBP.budget.derivedNote -ceq 'no registered invocation: no derived budget') -and ($rA.Out -match 'rj_pass\S* budget: authorized 8s \(-TestTimeoutSeconds 8s, AVB_TEST_SANDBOX_TIMEOUTS\)')
tc_check 'TEST-RESULTSJSON-029-results-record-and-transcript-carry-the-budget-and-its-origin' $bpOk `
    ("budget={0}" -f $(if ($recBP -and $recBP.PSObject.Properties['budget']) { $recBP.budget | ConvertTo-Json -Compress -Depth 3 } else { '<none>' }))

# --- Run D: -CaptureDbgView is rejected, nothing executes ---------------------------------------------------
$rD = Invoke-Sandbox 'runD' @((Get-Entry $pPass)) -Extra @('-CaptureDbgView')
tc_check 'TEST-RESULTSJSON-021-capturedbgview-is-rejected-instead-of-silently-ignored' `
    (($rD.Exit -eq 1) -and ($rD.Out -match 'does not capture DebugView') -and ($rD.Out -match 'Run-Tests-Elevated\.ps1 -TestName') -and ($rD.Out -notmatch 'TC-RJ-001')) (Tail $rD)

# --- Run E: exit 3 = no functional FAIL, BLOCKED / INCONCLUSIVE testcases (test_ioctl_tas, test_ptp_freq_complete) ----
# The exit code alone never decides: the testcase lines must confirm it, and every outcome stays nonpassing.
# (LocalSuites_20261029_005219: test_ptp_freq_complete, 2 BLOCKED + 2 INCONCLUSIVE + 0 FAIL, was recorded FAILED.)
$pX3B = New-Fake 'rj_x3_blocked'      "Write-Host '  [PASS] TC-RJ-070: ok'`r`nWrite-Host '  [BLOCKED] TC-RJ-071: two-adapter setup required; not run'`r`nWrite-Host '  [INCONCLUSIVE] TC-RJ-072: no evidence'`r`nexit 3"
$pX3I = New-Fake 'rj_x3_inconclusive' "Write-Host '  [PASS] TC-RJ-080: ok'`r`nWrite-Host '  [INCONCLUSIVE] TC-RJ-081: not measured within the CI budget'`r`nexit 3"
$pX3N = New-Fake 'rj_x3_bare'         "Write-Host 'no verdict lines at all'`r`nexit 3"
$pX3F = New-Fake 'rj_x3_fail'         "Write-Host '  [BLOCKED] TC-RJ-090: prerequisite missing'`r`nWrite-Host '  [FAIL] TC-RJ-091: register mismatch'`r`nexit 3"
Write-Manifest @($pX3B, $pX3I, $pX3N, $pX3F) 'Debug'
$rE = Invoke-Sandbox 'runE' @((Get-Entry $pX3B), (Get-Entry $pX3I), (Get-Entry $pX3N), (Get-Entry $pX3F))
$recX3B = Get-Rec $rE 'rj_x3_blocked'; $recX3I = Get-Rec $rE 'rj_x3_inconclusive'; $recX3N = Get-Rec $rE 'rj_x3_bare'; $recX3F = Get-Rec $rE 'rj_x3_fail'
tc_check 'TEST-RESULTSJSON-022-exit3-blocked-without-fail-is-blocked-testcase-not-a-functional-failure' `
    (($null -ne $recX3B) -and ($recX3B.verdict -eq 'BLOCKED(TESTCASE)') -and $recX3B.executed -and ($recX3B.exitCode -eq 3) -and
     (@($recX3B.testcases | Where-Object { $_.Verdict -eq 'BLOCKED' }).Count -eq 1) -and (@($recX3B.testcases | Where-Object { $_.Verdict -eq 'INCONCLUSIVE' }).Count -eq 1) -and
     (@($recX3B.testcases | Where-Object { $_.Verdict -eq 'PASS' }).Count -eq 1)) (Show-Rec $recX3B)
tc_check 'TEST-RESULTSJSON-023-exit3-inconclusive-without-fail-or-blocked-is-inconclusive' `
    (($null -ne $recX3I) -and ($recX3I.verdict -eq 'INCONCLUSIVE') -and ($recX3I.exitCode -eq 3)) (Show-Rec $recX3I)
tc_check 'TEST-RESULTSJSON-024-exit3-contradicted-by-the-lines-is-a-failure-with-the-reason' `
    (($null -ne $recX3N) -and ($recX3N.verdict -eq 'FAILED') -and ($recX3N.reason -match 'exit 3') -and
     ($null -ne $recX3F) -and ($recX3F.verdict -eq 'FAILED') -and ($recX3F.reason -match 'exit 3')) ("bare: {0} reason={1} | fail: {2} reason={3}" -f (Show-Rec $recX3N), $(if ($recX3N) { $recX3N.reason }), (Show-Rec $recX3F), $(if ($recX3F) { $recX3F.reason }))
tc_check 'TEST-RESULTSJSON-025-blocked-testcase-and-inconclusive-keep-the-run-nonpassing-and-are-counted' `
    (($null -ne $rE.Doc) -and ($rE.Doc.counts.'BLOCKED(TESTCASE)' -eq 1) -and ($rE.Doc.counts.INCONCLUSIVE -eq 1) -and ($rE.Doc.counts.FAILED -eq 2) -and
     ($rE.Doc.overall -eq 'FAILED') -and ($rE.Doc.exitCode -ne 0) -and ($rE.Exit -ne 0)) `
    ("counts={0} overall={1} exit={2}" -f $(if ($rE.Doc) { $rE.Doc.counts | ConvertTo-Json -Compress }), $(if ($rE.Doc) { $rE.Doc.overall }), $rE.Exit)

# --- Run F: the suite JUnit is attributable to THIS run only ------------------------------------------------------
# LocalSuites_20261029_065141: every suite JUnit (Mutation: 6 records) reported "Found 160 test log(s)" - the converter
# took every *.exe_<date>_*.log of the shared logs directory (other suites, the other configuration, earlier aborted
# runs).  A same-date log that is not a record of this run must never appear; every record's log must; each suite
# carries the run identity.
$dirF = Join-Path $Tmp 'runF'; $logsF = Join-Path $dirF 'logs'; New-Item -ItemType Directory -Path $logsF -Force | Out-Null
$foreign = Join-Path $logsF ("rj_foreign_suite.exe_{0}_000001.log" -f (Get-Date -Format 'yyyyMMdd'))
"  [FAIL] TC-FOREIGN-001: result of another suite / an earlier run" | Set-Content -LiteralPath $foreign -Encoding UTF8
Write-Manifest @($pPass, $pFail) 'Debug'
$rF = Invoke-Sandbox 'runF' @((Get-Entry $pPass), (Get-Entry $pFail))
$junitF = @(Get-ChildItem -LiteralPath $logsF -Filter 'junit-HardwareUnit-Debug-*.xml' -ErrorAction SilentlyContinue)
$xF = $null; if ($junitF.Count -eq 1) { [xml]$xF = Get-Content -LiteralPath $junitF[0].FullName -Raw }
$suitesF = @(if ($xF) { @($xF.testsuites.testsuite) })
$propF = { param($s, [string]$n) @($s.properties.property) | Where-Object { $_.name -eq $n } | ForEach-Object { $_.value } | Select-Object -First 1 }
$junitLogs = @($suitesF | ForEach-Object { [System.IO.Path]::GetFileName((& $propF $_ 'log_file')) } | Sort-Object)   # log_file = file name
$recLogs = @(if ($rF.Doc) { @($rF.Doc.records) | Where-Object { $_.logPath } | ForEach-Object { [System.IO.Path]::GetFileName($_.logPath) } | Sort-Object -Unique })
$idOk = ($suitesF.Count -gt 0) -and (@($suitesF | Where-Object { (& $propF $_ 'source_revision') -ne 'sandbox-rev' -or (& $propF $_ 'run_started_utc') -ne [string]$rF.Doc.startedUtc -or
                                                                    -not (& $propF $_ 'results_json') -or (& $propF $_ 'suite') -ne 'HardwareUnit' }).Count -eq 0)
tc_check 'TEST-RESULTSJSON-026-suite-junit-contains-exactly-the-logs-of-this-runs-records-with-run-identity' `
    (($junitF.Count -eq 1) -and ($recLogs.Count -ge 2) -and ((Compare-Object $junitLogs $recLogs | Measure-Object).Count -eq 0) -and
     ($xF.OuterXml -notmatch 'TC-FOREIGN-001') -and $idOk) `
    ("junit files={0} junit logs=[{1}] record logs=[{2}] foreign present={3} identity ok={4}" -f $junitF.Count, ($junitLogs -join ','), ($recLogs -join ','),
     $(if ($xF) { $xF.OuterXml -match 'TC-FOREIGN-001' }), $idOk)

Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-RESULTSJSON: runner results are not machine-readable or lose categories" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-RESULTSJSON: runner writes complete machine-readable results" -ForegroundColor Green
exit 0
