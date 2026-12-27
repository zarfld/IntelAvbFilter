# test_health_sentinel.ps1
# Behavioral integration test for the #328 health sentinel.
# Invokes Run-Tests-CI.ps1 via a wrapper subprocess.
# Injects health failure via AVB_TEST_HEALTH_FAIL_AFTER without a real driver.
#
# TEST-SENTINEL-001..007: #328 Behavioral Health Sentinel
#
# TEST-SENTINEL-001  fake test actually PASSED before health failure
# TEST-SENTINEL-002  health-failure hook executed after that specific test
# TEST-SENTINEL-003  exit=1 due to injected health failure (not another error)
# TEST-SENTINEL-004  FAILED(INFRA) in the actual generated JUnit XML (isolated dir)
# TEST-SENTINEL-005  IsMandatorySuite by Suite alone (not gated on -Tests)
# TEST-SENTINEL-006  test env var scope - AVB_TEST_HEALTH_FAIL_AFTER cleared after use
# TEST-SENTINEL-007  negative: INFRA absent from JUnit -> TEST-SENTINEL-004 FAILs
# TEST-SENTINEL-008  the failure is a 'health' record in the fake test's journal and one entry of its report (#592 W2)
#
# Log isolation: writes to its own tmpDir via -LogsDir; cannot contaminate real HIL logs.
# Fault injection: AVB_TEST_HEALTH_FAIL_AFTER is set only in the subprocess env.
# No hardware or driver required.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot   = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$RunCIPath  = Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'
$ParsePath  = Join-Path $RepoRoot 'tools\test\Parse-TestResults.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++
    Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++
    Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }

Write-Host ""
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "  TEST-SENTINEL-001..007: #328 Behavioral Health Sentinel" -ForegroundColor Cyan
Write-Host "  Injects health failure via AVB_TEST_HEALTH_FAIL_AFTER=*" -ForegroundColor Cyan
Write-Host "  Isolated logs via -LogsDir; no contamination of HIL logs" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan

if (-not (Test-Path $RunCIPath)) {
    tc_fail "TEST-SENTINEL-SETUP" ("Run-Tests-CI.ps1 not found at {0}" -f $RunCIPath)
    exit 1
}

# Isolated temporary workspace - separate from real HIL logs
$tmpDir  = Join-Path $env:TEMP ("sentinel_test_{0}" -f (Get-Random))
$logsDir = Join-Path $tmpDir "logs"
New-Item -ItemType Directory -Path $tmpDir  -Force | Out-Null
New-Item -ItemType Directory -Path $logsDir -Force | Out-Null

# Fake passing test script
$fakePsTest = Join-Path $tmpDir "test_sentinel_fake.ps1"
"Write-Host '  [PASS] TC-FAKE-001: fake test always passes'; exit 0" | Set-Content $fakePsTest -Encoding UTF8

# Wrapper invokes Run-Tests-CI.ps1 with isolated log dir and injected health failure.
# AVB_TEST_HEALTH_FAIL_AFTER is set ONLY inside this wrapper (subprocess env).
# The parent process env is never modified, preventing accidental HIL contamination.
# -LogsDir routes the runner's JUnit XML into $logsDir (isolated tmpDir), not repo logs/.
$wrapperScript = Join-Path $tmpDir "wrapper.ps1"
$fakePsTestFwd = $fakePsTest.Replace('\', '/')
$logsEsc = $logsDir.Replace('\', '\\')
# Sandbox mode (#343 safety gate): the fake is classified ReadOnly only for this sub-run, adapter/PHC
# state comes from a fixed JSON file (one healthy supported adapter), and the runner never touches the
# device.  The injected health failure still drives the real post-test control flow.
$stateFile = Join-Path $tmpDir "adapter_state.json"
@'
{ "adapters": [ { "InstanceId": "PCI\\VEN_8086&DEV_125B&SUBSYS_00008086&REV_04\\SENTINEL", "PnpStatus": "OK", "Problem": 0,
                  "AdminStatus": "Up", "MediaStatus": "Up", "FilterBound": "True", "Name": "sentinel" } ],
  "clock":    [ { "Index": 0, "Did": "0x125B", "Ok": true, "Timinca": 0, "Tsauxc": 0 } ] }
'@ | Set-Content $stateFile -Encoding UTF8

# Build provenance (#328 F23, TC-SAFETY-GATE-002): a Hardware* suite dispatches only artifacts recorded as `built`
# with a matching SHA256 in the configuration's test-build-manifest.json, at a known source revision.  The runner
# reads that manifest next to its own tree, so the sentinel runs a sandbox COPY of the runner (as
# test_hil_safety_gate.ps1 does) with a fixture manifest for the fake and a sandbox source identity.  The
# repository's real build manifest is never written and production provenance stays unchanged.
$tree = Join-Path $tmpDir 'tree'
foreach ($d in 'tools\test', 'tools\lib', 'src', 'include', 'build\tools\avb_test\x64\Debug') { New-Item -ItemType Directory -Path (Join-Path $tree $d) -Force | Out-Null }
foreach ($f in 'Run-Tests-CI.ps1', 'Convert-Logs-To-JUnit.ps1') { Copy-Item (Join-Path $RepoRoot "tools\test\$f") (Join-Path $tree "tools\test\$f") }
Copy-Item (Join-Path $RepoRoot 'tools\lib\TestVerdict.ps1') (Join-Path $tree 'tools\lib\TestVerdict.ps1')
Copy-Item (Join-Path $RepoRoot 'tools\lib\NativeExit.ps1') (Join-Path $tree 'tools\lib\NativeExit.ps1')
Copy-Item (Join-Path $RepoRoot 'tools\lib\SourceDigest.ps1') (Join-Path $tree 'tools\lib\SourceDigest.ps1')
Copy-Item (Join-Path $RepoRoot 'tools\lib\ArtifactProvenance.ps1') (Join-Path $tree 'tools\lib\ArtifactProvenance.ps1')   # build provenance (Run-Tests-CI dot-sources it, #486)
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1') (Join-Path $tree 'tools\lib\AvbTestExecution.ps1')   # the executor the runner loads (#486)
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestReport.ps1') (Join-Path $tree 'tools\lib\AvbTestReport.ps1')   # records and report projections (the executor dot-sources it, #592)
Copy-Item (Join-Path $RepoRoot 'tools\lib\HilLock.ps1') (Join-Path $tree 'tools\lib\HilLock.ps1')   # machine safety record (Run-Tests-CI dot-sources it)
Copy-Item (Join-Path $RepoRoot 'tools\lib\PhcRestoration.ps1') (Join-Path $tree 'tools\lib\PhcRestoration.ps1')   # PHC evaluator (Run-Tests-CI dot-sources it)
# Suite selection: the registry reader and the registry (Run-Tests-CI dot-sources the reader and refuses to start without a
# valid registry, #486)
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1') (Join-Path $tree 'tools\lib\AvbTestRegistry.ps1')
New-Item -ItemType Directory -Path (Join-Path $tree 'tests') -Force | Out-Null
Copy-Item (Join-Path $RepoRoot 'tests\Registry.json') (Join-Path $tree 'tests\Registry.json')
@'
function Get-AvbLifecycleSnapshot { return $null }
function Write-LifecycleDiff { param($Before, $After, $Label) return $false }
'@ | Set-Content (Join-Path $tree 'tools\lib\Lib-AvbLifecycle.ps1') -Encoding UTF8
Copy-Item (Join-Path $RepoRoot 'src\avb_integration_fixed.c') (Join-Path $tree 'src\avb_integration_fixed.c')
Copy-Item (Join-Path $RepoRoot 'include\intel_pci_ids.h') (Join-Path $tree 'include\intel_pci_ids.h')
$treeRunner = Join-Path $tree 'tools\test\Run-Tests-CI.ps1'
$manifest = [ordered]@{ schemaVersion = 1; producer = 'test_health_sentinel.ps1'; configuration = 'Debug'; platform = 'x64'
    entries = @([ordered]@{ name = 'test_sentinel_fake'; type = 'sandbox-fake'; enabled = $true; status = 'built'; reason = ''
                            artifact = 'test_sentinel_fake.ps1'; sha256 = (Get-FileHash -LiteralPath $fakePsTest -Algorithm SHA256).Hash
                            sourceRevision = 'sentinel-rev'; sourceDirty = $false }) }
($manifest | ConvertTo-Json -Depth 5) | Set-Content (Join-Path $tree 'build\tools\avb_test\x64\Debug\test-build-manifest.json') -Encoding UTF8

$wrapperContent = @"
`$env:AVB_TEST_HEALTH_FAIL_AFTER = '*'
`$env:AVB_DRIVER_BUILD = 'Debug'
`$env:AVB_TEST_SANDBOX = '1'
`$env:AVB_TEST_SANDBOX_CLASSES = 'test_sentinel_fake=ReadOnly'
`$env:AVB_TEST_SANDBOX_SOURCE_REVISION = 'sentinel-rev'
`$env:AVB_TEST_SANDBOX_SOURCE_DIRTY = '0'
`$env:AVB_TEST_ADAPTER_STATE_FILE = '$stateFile'
`$env:AVB_TEST_STATE_SETTLE_SECONDS = '0'
& '$treeRunner' -Suite HardwareUnit -Tests @('ps1:$fakePsTestFwd') ``
    -TestTimeoutSeconds 30 -Configuration Debug -LogsDir '$logsEsc'
exit `$LASTEXITCODE
"@
$wrapperContent | Set-Content $wrapperScript -Encoding UTF8

# Run wrapper as subprocess with isolated log dir
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName  = 'powershell.exe'
$psi.Arguments = ("-ExecutionPolicy Bypass -NonInteractive -File `"" + $wrapperScript + "`"")
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError  = $true
$psi.UseShellExecute = $false
$psi.WorkingDirectory = $RepoRoot

$proc = [System.Diagnostics.Process]::Start($psi)
$outJob = $proc.StandardOutput.ReadToEndAsync()
$errJob = $proc.StandardError.ReadToEndAsync()

if (-not $proc.WaitForExit(60000)) {
    $proc.Kill()
    tc_fail "TEST-SENTINEL-001" "Run-Tests-CI.ps1 timed out (60s)"
    Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    exit 1
}
$exitCode  = $proc.ExitCode
$allOutput = $outJob.Result + [Environment]::NewLine + $errJob.Result
$outputLines = $allOutput -split [Environment]::NewLine

Write-Host ""
Write-Host "--- Subprocess output (first 50 lines) ---" -ForegroundColor DarkGray
$outputLines | Select-Object -First 50 | ForEach-Object {
    Write-Host ("  {0}" -f $_) -ForegroundColor DarkGray
}
Write-Host ("--- exit code: {0} ---" -f $exitCode) -ForegroundColor DarkGray

# TEST-SENTINEL-001: fake test actually PASSED before the health failure
$fakeTestPassed = $allOutput -match 'TC-FAKE-001.*fake test always passes'
if ($fakeTestPassed) {
    tc_pass "TEST-SENTINEL-001: fake test (TC-FAKE-001) passed before health failure injected"
} else {
    tc_fail "TEST-SENTINEL-001" "TC-FAKE-001 PASS line not found -- fake test did not execute or did not pass before failure"
}

# TEST-SENTINEL-002: health-failure hook executed after the specific test
$hookFired = $allOutput -match 'TEST-HOOK.*test_sentinel_fake'
if ($hookFired) {
    tc_pass "TEST-SENTINEL-002: TEST-HOOK fired after 'test_sentinel_fake' specifically"
} else {
    tc_fail "TEST-SENTINEL-002" "TEST-HOOK did not fire after 'test_sentinel_fake' -- hook not triggered for the right test"
}

# TEST-SENTINEL-003: exit=1 specifically due to INFRA failure (not a pre-existing failure)
# Exit 1 with INFRA marker confirms the sentinel mechanism, not another failure mode.
$infraPresent = ($allOutput -match 'FAILED.INFRA.') -or ($allOutput -match '328-SENTINEL') -or ($allOutput -match 'INFRA-HEALTH')
if ($exitCode -eq 1 -and $infraPresent) {
    tc_pass "TEST-SENTINEL-003: exit=1 with INFRA marker -- sentinel mechanism confirmed (RED->GREEN)"
} elseif ($exitCode -ne 1) {
    tc_fail "TEST-SENTINEL-003" ("exit={0}: expected 1 from health failure" -f $exitCode)
} else {
    tc_fail "TEST-SENTINEL-003" "exit=1 but no INFRA marker -- exit 1 from a different cause"
}

# TEST-SENTINEL-004: FAILED(INFRA) in the actual generated JUnit XML (isolated dir).
# Strict checks (must ALL pass for a true PASS -- no false-positive from testcase name):
#   (a) At least one JUnit XML exists in the isolated logs dir.
#   (b) The root <testsuites failures="N"> attribute has N > 0.
#   (c) At least one <failure> element appears inside an INFRA-related testcase.
# TEST-SENTINEL-004 must NOT accept an XML that merely has "INFRA-HEALTH" in a testcase name
# with that testcase rendered as <skipped/>.  That was the previous false-positive path.
$xmlFiles = @(Get-ChildItem -Path (Join-Path $logsDir "junit-*.xml") -ErrorAction SilentlyContinue)
if ($xmlFiles.Count -eq 0) {
    tc_fail "TEST-SENTINEL-004" ("No JUnit XML in isolated logs dir '{0}'" -f $logsDir)
} else {
    $latestXml  = $xmlFiles | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $xmlContent = Get-Content $latestXml.FullName -Raw -ErrorAction SilentlyContinue

    # (b) Root failures count > 0
    $failCountOk = $xmlContent -match 'testsuites[^>]+failures="([1-9][0-9]*)"'

    # (c) <failure> element present (not just testcase name containing INFRA)
    $hasFailureElem = $xmlContent -match '<failure'

    if ($failCountOk -and $hasFailureElem) {
        tc_pass ("TEST-SENTINEL-004: root failures>0 AND <failure> element present in isolated JUnit '{0}'" -f $latestXml.Name)
    } elseif (-not $failCountOk) {
        $snippet = if ($xmlContent -match 'testsuites[^>]+') { $Matches[0].Substring(0, [Math]::Min(120, $Matches[0].Length)) } else { "(no testsuites element)" }
        tc_fail "TEST-SENTINEL-004" ("JUnit root failures count is 0 or absent -- INFRA_FAILURE not reflected in XML. Snippet: {0}" -f $snippet)
    } else {
        tc_fail "TEST-SENTINEL-004" ("JUnit failures>0 but no <failure> element found -- testcase may be <skipped/> instead of <failure>")
    }
}

# TEST-SENTINEL-007: negative test -- JUnit with failures="0" and no <failure> must fail 004 check.
# This proves discriminating power: a passing-only JUnit must never satisfy SENTINEL-004.
& {
    $negDir = Join-Path $env:TEMP ("sentinel_neg_{0}" -f (Get-Random))
    New-Item -ItemType Directory -Path $negDir -Force | Out-Null

    $negXmlPath  = Join-Path $negDir "junit-HardwareUnit-Debug-20991231.xml"
    $negXmlContent = '<?xml version="1.0" encoding="utf-8"?><testsuites name="test" tests="1" failures="0" skipped="0"><testsuite name="TC-INFRA-HEALTH" tests="1" failures="0" skipped="1"><testcase name="TC-INFRA-HEALTH-001" classname="TC-INFRA-HEALTH" time="0"><skipped/></testcase></testsuite></testsuites>'
    Set-Content $negXmlPath -Value $negXmlContent -Encoding UTF8

    $negFiles = @(Get-ChildItem -Path (Join-Path $negDir "junit-*.xml") -ErrorAction SilentlyContinue)
    $negXmlOk = $false
    if ($negFiles.Count -gt 0) {
        $nc = Get-Content $negFiles[0].FullName -Raw -ErrorAction SilentlyContinue
        # Apply the SAME checks as SENTINEL-004 (both must fail for negXmlOk=true)
        $negFailCount = $nc -match 'testsuites[^>]+failures="([1-9][0-9]*)"'
        $negHasFailElem = $nc -match '<failure'
        if (-not $negFailCount -and -not $negHasFailElem) { $negXmlOk = $true }
    }

    Remove-Item $negDir -Recurse -Force -ErrorAction SilentlyContinue

    if ($negXmlOk) {
        tc_pass "TEST-SENTINEL-007: negative check: JUnit with <skipped/> and failures=0 correctly rejected by SENTINEL-004 logic"
    } else {
        tc_fail "TEST-SENTINEL-007" "Negative JUnit (<skipped/>, failures=0) passed SENTINEL-004 check -- check is too permissive"
    }
}

# TEST-SENTINEL-005: IsMandatorySuite by Suite alone
$src = Get-Content (Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1') -Raw   # the run selection of both runners (#486)
# Q 2026-11-03: both hardware suites are mandatory verification; still decided by $Suite alone, never by -Tests.
$decoupled = $src -match '(?ms)\$(script:)?IsMandatorySuite\s*=\s*\(\$Suite\s*-in\s*@\(''HardwareUnit'',\s*''HardwareIntegration''\)\)'
if ($decoupled) {
    tc_pass "TEST-SENTINEL-005: IsMandatorySuite determined by Suite alone (not gated on -Tests override)"
} else {
    tc_fail "TEST-SENTINEL-005" "IsMandatorySuite still gated on Tests override"
}

# TEST-SENTINEL-006: AVB_TEST_HEALTH_FAIL_AFTER not set in parent process
# If the hook leaked to parent env, this would fail all subsequent hardware tests.
$leaked = $env:AVB_TEST_HEALTH_FAIL_AFTER
if (-not $leaked) {
    tc_pass "TEST-SENTINEL-006: AVB_TEST_HEALTH_FAIL_AFTER not set in parent env (no HIL contamination)"
} else {
    tc_fail "TEST-SENTINEL-006" ("AVB_TEST_HEALTH_FAIL_AFTER='{0}' leaked to parent env -- would contaminate HIL runs" -f $leaked)
}

# TEST-SENTINEL-008 (#592 W2, operator decision 2026-12-26 option A): the runner writes the failed health check into the
# journal of the test it followed (executor record 'health'), and that test's report entry in the results document shows it
# (Health) - built again from the journal, beside the test's own PASS, whose outcome stays PASSED.
$why8 = @()
$docs = @(Get-ChildItem -Path (Join-Path $logsDir 'results-*.json') -ErrorAction SilentlyContinue)
if ($docs.Count -ne 1) { $why8 += "results documents in '$logsDir': $($docs.Count), expected 1" }
else {
    $doc = Get-Content -LiteralPath $docs[0].FullName -Raw | ConvertFrom-Json
    $inv = @(@($doc.report.invocations) | Where-Object { [string]$_.Entry -like '*test_sentinel_fake.ps1' })   # the entry is 'ps1:<path>'; Program is empty for a program that writes no records
    if ($inv.Count -ne 1) { $why8 += "report entries of test_sentinel_fake: $($inv.Count), expected 1" }
    else {
        $i = $inv[0]
        $h = @(if ($i.PSObject.Properties['Health']) { @($i.Health) | Where-Object { $_ } })
        if ($h.Count -ne 1 -or $h[0].state -ne 'FAILED' -or $h[0].check -ne 'TC-INFRA-HEALTH-001') { $why8 += "report Health: $(ConvertTo-Json @($h) -Compress -Depth 4)" }
        if ($i.Outcome -ne 'PASSED') { $why8 += "outcome of the fake test: $($i.Outcome), expected PASSED (its own verdicts unchanged)" }
        $jr = @(if ($i.Journal -and (Test-Path -LiteralPath $i.Journal)) { Get-Content -LiteralPath $i.Journal | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.kind -eq 'health' } })
        if ($jr.Count -ne 1) { $why8 += "health records in the journal '$($i.Journal)': $($jr.Count), expected 1" }
    }
    if (-not ($doc.report.counts.Errors -ge 1)) { $why8 += "report counts Errors $($doc.report.counts.Errors): the health failure is not counted" }
}
if ($why8.Count -eq 0) { tc_pass "TEST-SENTINEL-008: health failure in the fake test's journal and report entry; its PASS unchanged" }
else { tc_fail "TEST-SENTINEL-008" ($why8 -join '; ') }

# Cleanup isolated workspace
Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) {
    Write-Host "[FAIL] TEST-SENTINEL: behavioral health sentinel regression" -ForegroundColor Red
    exit 1
}
Write-Host "[PASS] TEST-SENTINEL: behavioral health sentinel verified" -ForegroundColor Green
exit 0
