# test_requirement_outcomes.ps1
# TEST-COVERAGE-VERDICT-001..009: scripts/requirement_test_outcomes.py classifies requirements from
# the traceability matrix that Convert-Logs-To-JUnit.ps1 writes (generated here, not hand-written),
# so a requirement carrying SKIP_NOT_IMPLEMENTED / INCONCLUSIVE is INCOMPLETE and never verified.
#
# Implements: test verdict taxonomy (docs/testing/test-verdict-contract.md)
# Verifies:   #340 (fail-closed verification)
# No hardware, no driver.  Requires python on PATH (CI Windows runners have it); missing python is a FAILURE.

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$Convert   = Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1'
$Script    = Join-Path $RepoRoot 'scripts\requirement_test_outcomes.py'

$total = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; Write-Host "  [PASS] $n" -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host "  [FAIL] ${n}: $why" -ForegroundColor Red }

Write-Host "  TEST-COVERAGE-VERDICT-001..009 - requirement outcome classification (no hardware)" -ForegroundColor Cyan

$py = $null
foreach ($c in 'python', 'py') { if (Get-Command $c -ErrorAction SilentlyContinue) { $py = $c; break } }
if (-not $py) { tc_fail 'TEST-COVERAGE-VERDICT-SETUP' 'python not found on PATH'; exit 1 }

$Tmp = Join-Path $env:TEMP ("req_outcomes_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

# Build a matrix with the real converter from synthetic logs: one requirement per scenario.
function New-Matrix {
    param([string]$Name, [string]$Req, [string]$LogBody)
    $dir = Join-Path $Tmp $Name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Set-Content (Join-Path $dir 'suite.exe_20260101_000000.log') -Value "  Verifies: #$Req (REQ-X)`n$LogBody" -Encoding UTF8
    & $Convert -LogsDir $dir -RunDate 20260101 -OutputFile (Join-Path $dir 'o.xml') *>$null
    return $dir
}
function Run-Outcomes { param([string]$Dir, [switch]$Strict)
    $a = @($Script, $Dir); if ($Strict) { $a += '--fail-on-incomplete' }
    $ErrorActionPreference = 'Continue'   # PS 5.1 turns native stderr into a terminating error under 'Stop'
    $out = & $py @a 2>&1 | Out-String
    return @{ Out = $out; Exit = $LASTEXITCODE }
}

$d1 = New-Matrix 'verified'   '101' "  [PASS] TC-A-1/adapter:0: ok`n  [SKIP_UNSUPPORTED] TC-A-1/adapter:1: ntstatus=0xC00000BB"
$d2 = New-Matrix 'incomplete' '102' "  [PASS] TC-B-1/adapter:0: ok`n  [SKIP_NOT_IMPLEMENTED] TC-B-2/adapter:0: ntstatus=0xC0000002"
$d3 = New-Matrix 'inconcl'    '103' "  [PASS] TC-C-1/adapter:0: ok`n  [INCONCLUSIVE] TC-C-2/adapter:0: capability unknown"
$d4 = New-Matrix 'failing'    '104' "  [PASS] TC-D-1/adapter:0: ok`n  [FAIL] TC-D-2/adapter:0: wrong"
$d5 = New-Matrix 'skiponly'   '105' "  [SKIP_UNSUPPORTED] TC-E-1/adapter:0: ntstatus=0xC00000BB"

$r = Run-Outcomes $d1 -Strict
if ($r.Exit -eq 0 -and $r.Out -match 'Verified: 1' -and $r.Out -notmatch 'Incomplete requirements') { tc_pass 'TEST-COVERAGE-VERDICT-001-pass-plus-genuine-unsupported-is-verified' }
else { tc_fail 'TEST-COVERAGE-VERDICT-001' "exit=$($r.Exit)`n$($r.Out)" }

$r = Run-Outcomes $d2
if ($r.Exit -eq 0 -and $r.Out -match 'Incomplete: 1' -and $r.Out -match 'Incomplete requirements: #102' -and $r.Out -match 'Verified: 0') { tc_pass 'TEST-COVERAGE-VERDICT-002-not-implemented-requirement-is-incomplete-not-verified' }
else { tc_fail 'TEST-COVERAGE-VERDICT-002' "exit=$($r.Exit)`n$($r.Out)" }

$r = Run-Outcomes $d2 -Strict
if ($r.Exit -eq 1) { tc_pass 'TEST-COVERAGE-VERDICT-003-strict-mode-fails-on-incomplete' } else { tc_fail 'TEST-COVERAGE-VERDICT-003' "exit=$($r.Exit) expected 1" }

$r = Run-Outcomes $d3
if ($r.Out -match 'Incomplete requirements: #103' -and $r.Out -match 'Verified: 0') { tc_pass 'TEST-COVERAGE-VERDICT-004-inconclusive-requirement-is-incomplete-not-verified' }
else { tc_fail 'TEST-COVERAGE-VERDICT-004' $r.Out }

$r = Run-Outcomes $d4 -Strict
if ($r.Exit -eq 1 -and $r.Out -match 'Failing requirements: #104') { tc_pass 'TEST-COVERAGE-VERDICT-005-failure-is-failing-and-strict-fails' } else { tc_fail 'TEST-COVERAGE-VERDICT-005' "exit=$($r.Exit)`n$($r.Out)" }

$r = Run-Outcomes $d5
if ($r.Out -match 'Skip-only \(no evidence\): 1' -and $r.Out -match 'Verified: 0') { tc_pass 'TEST-COVERAGE-VERDICT-006-skip-only-is-not-verified' } else { tc_fail 'TEST-COVERAGE-VERDICT-006' $r.Out }

# Legacy 3-count rows (matrix written before this change) still parse
$legacy = Join-Path $Tmp 'legacy'; New-Item -ItemType Directory -Path $legacy -Force | Out-Null
@'
| Requirement | Test Suite | Test Issue | :white_check_mark: PASS | :x: FAIL | :next_track_button: SKIP |
|-------------|------------|:----------:|:-----------------------:|:--------:|:------------------------:|
| [#7](https://x/7) | s | [#1](https://x/1) | 2 | 0 | 1 |
'@ | Set-Content (Join-Path $legacy 'traceability-summary-20260101.md') -Encoding UTF8
$r = Run-Outcomes $legacy
if ($r.Out -match 'Verified: 1') { tc_pass 'TEST-COVERAGE-VERDICT-007-legacy-3-count-rows-still-parse' } else { tc_fail 'TEST-COVERAGE-VERDICT-007' $r.Out }

# Execution errors (#592 D1, CI run 50879362622 attempt 1): a row of the converter's results-document mode carries an ERROR
# column after INCONCL - a timeout, a crash or a planned case without a result.  The requirement keeps its passes and gets no
# verified credit: it is incomplete (never a functional failure), and strict mode fails.  The row as TC-REPORT-06 sees the
# converter write it (tests/unit/ci/test_report_conformance.ps1).
$errDir = Join-Path $Tmp 'execerror'; New-Item -ItemType Directory -Path $errDir -Force | Out-Null
@'
| Requirement | Test Suite | Test Issue | :white_check_mark: PASS | :x: FAIL | :next_track_button: SKIP | NOT_IMPL | INCONCL | ERROR |
|-------------|------------|:----------:|:-----------------------:|:--------:|:------------------------:|:--------:|:-------:|:-----:|
| [#108](https://x/108) | fixture_legacy_timeout | [#2](https://x/2) | 2 | 0 | 0 | 0 | 0 | 4 |
| [#109](https://x/109) | clean | [#3](https://x/3) | 3 | 0 | 0 | 0 | 0 | 0 |
'@ | Set-Content (Join-Path $errDir 'traceability-summary-20261221.md') -Encoding UTF8
$r = Run-Outcomes $errDir
$rs = Run-Outcomes $errDir -Strict
if ($r.Exit -eq 0 -and $r.Out -match 'Verified: 1' -and $r.Out -match 'Failing: 0' -and $r.Out -match 'Incomplete requirements: #108\b' -and $r.Out -notmatch 'Incomplete requirements: [^\r\n]*#109' -and $rs.Exit -eq 1) {
    tc_pass 'TEST-COVERAGE-VERDICT-008-execution-error-is-incomplete-never-verified-never-failing'
} else { tc_fail 'TEST-COVERAGE-VERDICT-008' "exit=$($r.Exit) strict=$($rs.Exit)`n$($r.Out)" }

# The same rows through the coverage step CI runs ('Enforce test execution coverage', ci-standards-compliance.yml): its
# inline Python, extracted unchanged except the workflow's MIN_REQ_TEST_COVERAGE expression (0 there, set here).
$yml = Get-Content (Join-Path $RepoRoot '.github\workflows\ci-standards-compliance.yml')
$s = [Array]::FindIndex($yml, [Predicate[string]]{ param($l) $l -match '^\s+- name: Enforce test execution coverage\s*$' })
$b = if ($s -ge 0) { [Array]::FindIndex($yml, $s, [Predicate[string]]{ param($l) $l -match "python - <<'PYTHON_SCRIPT'" }) } else { -1 }
$e = if ($b -ge 0) { [Array]::FindIndex($yml, $b + 1, [Predicate[string]]{ param($l) $l -match '^\s+PYTHON_SCRIPT\s*$' }) } else { -1 }
if ($e -lt 0) { tc_fail 'TEST-COVERAGE-VERDICT-009' "inline coverage script not found in ci-standards-compliance.yml (step $s, begin $b, end $e)" }
else {
    $ind = ($yml[$b + 1] -replace '^(\s*).*', '$1').Length
    $code = (($yml[($b + 1)..($e - 1)] | ForEach-Object { if ($_.Length -ge $ind) { $_.Substring($ind) } else { $_.TrimStart() } }) -join "`n") -replace "\$\{\{ env\.MIN_REQ_TEST_COVERAGE \}\}", '0'
    $wf = Join-Path $Tmp 'wf'; New-Item -ItemType Directory -Path (Join-Path $wf 'test-traceability') -Force | Out-Null
    Copy-Item (Join-Path $errDir 'traceability-summary-20261221.md') (Join-Path $wf 'test-traceability\traceability-summary-20261221.md')
    [System.IO.File]::WriteAllText((Join-Path $wf 'coverage.py'), $code)
    $old = $env:GITHUB_TOKEN; $env:GITHUB_TOKEN = $null; $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    Push-Location $wf
    try { $wout = & $py -I coverage.py 2>&1 | Out-String; $wexit = $LASTEXITCODE } finally { Pop-Location; $env:GITHUB_TOKEN = $old; $ErrorActionPreference = $oldEap }
    if ($wexit -eq 0 -and $wout -match 'Pass: 1\s' -and $wout -match 'Fail: 0\s' -and $wout -match 'Error \(not verified\): 1\b' -and $wout -match 'Not verified \(execution error\): #108\b') {
        tc_pass 'TEST-COVERAGE-VERDICT-009-ci-coverage-step-gives-no-pass-credit-to-an-execution-error'
    } else { tc_fail 'TEST-COVERAGE-VERDICT-009' "exit=$wexit`n$wout" }
}

Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "  Summary: $($total - $failed)/$total passed, $failed failed"
if ($failed -gt 0) { exit 1 }
exit 0
