# test_report_conformance.ps1
# TEST-TEST-REPORT-001 (#588): shared test reporting - journal records, writers and collector.
#
# Verifies: #578 (REQ-NF-TEST-REPORT-001)
# Design: 04-design/components/DES-C-TEST-011-ci-hil-reporting-lifecycle-cleanup-gate.md, section 6
#
# Every producer runs as a real child process that gets AVB_TEST_JOURNAL, as the runner will start a test. One verdict line
# per TC-ID: all checks of a case are collected first, so a case never prints PASS and FAIL.
# Offline: no driver, no adapter, no service. Fixture results prove report logic only.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
$LibPath  = Join-Path $RepoRoot 'tools\lib\AvbTestReport.ps1'
$Tmp      = Join-Path $env:TEMP ('avbreport_{0}' -f [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

$script:failed = 0
$script:why = @()
function Expect { param([bool]$Ok, [string]$Why) if (-not $Ok) { $script:why += $Why } }
function Invoke-Case {
    param([string]$Id, [string]$Title, [scriptblock]$Body)
    $script:why = @()
    try { & $Body } catch { $script:why += "exception: $($_.Exception.Message)" }
    if ($script:why.Count -eq 0) { Write-Host "  [PASS] ${Id}: $Title" -ForegroundColor Green; return }
    $script:failed++
    Write-Host "  [FAIL] ${Id}: $Title" -ForegroundColor Red
    $script:why | ForEach-Object { Write-Host "         - $_" }
}

# Runs a producer script as its own process. Returns its PID, exit code, console lines and journal path.
function Invoke-Producer {
    param([string]$Name, [string]$Body)
    $dir = Join-Path $Tmp $Name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $script  = Join-Path $dir 'producer.ps1'
    $journal = Join-Path $dir 'journal.jsonl'
    $out     = Join-Path $dir 'console.txt'
    [System.IO.File]::WriteAllText($script, "`$ErrorActionPreference = 'Stop'`r`n. '$LibPath'`r`n$Body", (New-Object System.Text.UTF8Encoding($true)))
    $old = $env:AVB_TEST_JOURNAL
    try {
        $env:AVB_TEST_JOURNAL = $journal
        $p = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$script`"" -PassThru -NoNewWindow `
                 -RedirectStandardOutput $out -RedirectStandardError (Join-Path $dir 'stderr.txt')
        $null = $p.Handle   # keeps ExitCode readable after the process has ended
        $p.WaitForExit()
    } finally { $env:AVB_TEST_JOURNAL = $old }
    return [pscustomobject]@{ ProcessId = $p.Id; ExitCode = $p.ExitCode; Journal = $journal
                              Console = @(Get-Content -LiteralPath $out); StdErr = [string](Get-Content -LiteralPath (Join-Path $dir 'stderr.txt') -Raw) }
}

Write-Host 'TEST-TEST-REPORT-001: shared test reporting conformance'
. (Join-Path $RepoRoot 'tools\lib\TestVerdict.ps1')
if (Test-Path -LiteralPath $LibPath) { . $LibPath }

Invoke-Case 'TC-REPORT-01' 'mixed cases of one executable keep exact attribution with one init and one cleanup' {
    Expect (Test-Path -LiteralPath $LibPath) 'tools/lib/AvbTestReport.ps1 does not exist'
    if ($script:why.Count) { return }
    $p = Invoke-Producer 'mixed' @'
$a0 = @{ index = 0; guid = '{00000000-0000-0000-0000-0000000000A0}'; did = '0x125B' }
$a1 = @{ index = 1; guid = '{00000000-0000-0000-0000-0000000000A1}'; did = '0x125B' }
$r = New-AvbTestReport -Program 'fixture_mixed'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-001' -Adapter $a0
Write-AvbReportAssert $r -Ok $true -What 'first' -Expected 1 -Actual 1
Write-AvbReportAssert $r -Ok $true -What 'second' -Expected 2 -Actual 2
Complete-AvbReportCase $r -Verdict PASS
Start-AvbReportCase $r -Tc 'TC-FIX-001' -Adapter $a1
Write-AvbReportAssert $r -Ok $false -What 'first' -Expected 1 -Actual 9
Complete-AvbReportCase $r -Verdict FAIL -Reason 'value mismatch'
foreach ($i in 1, 2) { Start-AvbReportCase $r -Tc 'TC-FIX-002'; Complete-AvbReportCase $r -Verdict PASS }
Start-AvbReportCase $r -Tc 'TC-FIX-003' -Adapter $a0
Complete-AvbReportCase $r -Verdict SKIP_UNSUPPORTED -NtStatus 0xC00000BB -Reason 'capability absent'
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    Expect ($p.ExitCode -eq 1) "exit code $($p.ExitCode), expected 1; $($p.StdErr)"
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId
    Expect $j.Complete "evidence not complete: $($j.Problems -join '; ')"
    Expect ($j.Program -eq 'fixture_mixed') "program '$($j.Program)'"
    Expect (@($j.Init).Count -eq 1 -and @($j.Init)[0].outcome -eq 'SUCCESS') "init records: $(@($j.Init).Count)"
    Expect (@($j.Cleanup).Count -eq 1 -and @($j.Cleanup)[0].outcome -eq 'SUCCESS' -and @($j.Cleanup)[0].required -eq 'YES') "cleanup records: $(@($j.Cleanup).Count)"
    $got = @($j.Cases | ForEach-Object { '{0}|{1}|{2}|{3}|{4}' -f $_.tc, $(if ($_.adapter) { $_.adapter.guid.Substring(35, 2) } else { '-' }), $_.repeat, $_.verdict, @($_.asserts).Count }) -join ' '
    $want = 'TC-FIX-001|A0|1|PASS|2 TC-FIX-001|A1|1|FAIL|1 TC-FIX-002|-|1|PASS|0 TC-FIX-002|-|2|PASS|0 TC-FIX-003|A0|1|SKIP_UNSUPPORTED|0'
    Expect ($got -eq $want) "cases:`n             got  $got`n             want $want"
    $lines = Get-AvbTestcaseVerdicts -Lines $p.Console   # returns one array object
    $con = @($lines | ForEach-Object { '{0}|{1}|{2}' -f $_.Id, $_.AdapterIndex, $_.Verdict }) -join ' '
    $wantCon = 'TC-FIX-001|0|PASS TC-FIX-001|1|FAIL TC-FIX-002||PASS TC-FIX-002||PASS TC-FIX-003|0|SKIP_UNSUPPORTED'
    Expect ($con -eq $wantCon) "console lines read by the existing parser:`n             got  $con`n             want $wantCon"
}

Invoke-Case 'TC-REPORT-02' 'init, cleanup and runner observations stay separate and never change a functional result' {
    # Functional PASS, own cleanup FAILED: exit code 0, the failure is kept.
    $p = Invoke-Producer 'cleanupfail' @'
$r = New-AvbTestReport -Program 'fixture_cleanupfail'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-010'; Complete-AvbReportCase $r -Verdict PASS
Write-AvbReportCleanup $r -Outcome FAILED -Required YES -Detail 'schedule still set'
exit (Complete-AvbTestReport $r)
'@
    Expect ($p.ExitCode -eq 0) "functional PASS with failed cleanup: exit code $($p.ExitCode), expected 0"

    # The runner adds what it observed after the process has ended: dirty, reset, healthy.
    $run = New-AvbTestReport -Program 'fixture_cleanupfail' -JournalPath $p.Journal -Origin baseline
    Write-AvbObservation $run 'posttest' ([ordered]@{ predicates = @(@{ id = 'B4-TAS'; required = 'YES'; state = 'UNHEALTHY' }) })
    Write-AvbObservation $run 'recovery-decision' ([ordered]@{ decision = 'REQUIRED' })
    Write-AvbObservation $run 'recovery-attempt' ([ordered]@{ action = 'ADAPTER_RESET'; ok = $true })
    Write-AvbObservation $run 'baseline-final' ([ordered]@{ predicates = @(@{ id = 'B4-TAS'; required = 'YES'; state = 'HEALTHY' }) })
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID
    Expect $j.Complete "evidence not complete: $($j.Problems -join '; ')"
    Expect (@($j.Cases).Count -eq 1 -and @($j.Cases)[0].verdict -eq 'PASS') 'functional PASS not kept'
    Expect (@($j.Cleanup)[0].outcome -eq 'FAILED' -and @($j.Cleanup)[0].detail -eq 'schedule still set') 'cleanup FAILED not kept'
    $obs = @($j.Observations | ForEach-Object { $_.kind }) -join ' '
    Expect ($obs -eq 'posttest recovery-decision recovery-attempt baseline-final') "observations: $obs"
    Expect (@($j.Observations)[0].predicates[0].state -eq 'UNHEALTHY') 'the state before the reset was overwritten'
    Expect (@($j.Observations)[3].predicates[0].state -eq 'HEALTHY') 'the state after the reset is missing'

    # Failed init: the case that could not run is BLOCKED, never PASS or FAIL.
    $p = Invoke-Producer 'initfail' @'
$r = New-AvbTestReport -Program 'fixture_initfail'
Write-AvbReportInit $r -Outcome FAILED -Reason 'driver not reachable'
Start-AvbReportCase $r -Tc 'TC-FIX-020'; Complete-AvbReportCase $r -Verdict BLOCKED -Reason 'INIT_FAILED'
Write-AvbReportCleanup $r -Outcome NOT_REQUIRED -Required NO
exit (Complete-AvbTestReport $r)
'@
    Expect ($p.ExitCode -eq 3) "init failure: exit code $($p.ExitCode), expected 3"
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId
    Expect (@($j.Init)[0].outcome -eq 'FAILED' -and @($j.Init)[0].reason -eq 'driver not reachable') 'init FAILED not kept'
    Expect (@($j.Cases)[0].verdict -eq 'BLOCKED' -and @($j.Cases)[0].reason -eq 'INIT_FAILED') 'case is not BLOCKED with INIT_FAILED'
}

Invoke-Case 'TC-REPORT-03' 'missing, damaged, foreign or contradicting evidence is visible and never complete' {
    $has = { param($Journal, [string]$Text) [bool](@($Journal.Problems) -match [regex]::Escape($Text)).Count }

    # Killed after two PASS cases: what was reported stays, the planned rest is NOT_RUN.
    $p = Invoke-Producer 'killed' @'
$r = New-AvbTestReport -Program 'fixture_killed'
Write-AvbReportInit $r -Outcome SUCCESS
foreach ($t in 'TC-FIX-030', 'TC-FIX-031') { Start-AvbReportCase $r -Tc $t; Complete-AvbReportCase $r -Verdict PASS }
Start-AvbReportCase $r -Tc 'TC-FIX-032'
Stop-Process -Id $PID -Force
'@
    $plan = 'TC-FIX-030', 'TC-FIX-031', 'TC-FIX-032', 'TC-FIX-033'
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId -PlannedCases $plan
    Expect (-not $j.Complete) 'killed: evidence is reported as complete'
    Expect (& $has $j 'no end record') "killed: problems '$($j.Problems -join '; ')'"
    Expect ((@($j.Cases | ForEach-Object { "$($_.tc)=$($_.verdict)" }) -join ' ') -eq 'TC-FIX-030=PASS TC-FIX-031=PASS') 'killed: reported cases not kept'
    Expect ((@($j.NotRun) -join ' ') -eq 'TC-FIX-032 TC-FIX-033') "killed: NOT_RUN '$(@($j.NotRun) -join ' ')'"

    # One good journal, damaged in one way at a time.
    $good = Invoke-Producer 'good' @'
$r = New-AvbTestReport -Program 'fixture_good'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-040'; Complete-AvbReportCase $r -Verdict PASS
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    $text = @([System.IO.File]::ReadAllLines($good.Journal))
    $read = { param([string[]]$Lines, [int]$ExitCode = 0)
        $f = Join-Path $Tmp 'damaged.jsonl'; [System.IO.File]::WriteAllLines($f, $Lines)
        Read-AvbTestJournal -Path $f -ProcessId $good.ProcessId -ExitCode $ExitCode }
    $end = @($text | Where-Object { $_ -match '"kind":"case-end"' })[0]
    $damage = [ordered]@{
        'malformed line'   = @(@($text) + '{"schema":"avb-test-rec')
        'unknown schema'   = @($text -replace 'avb-test-record/1', 'avb-test-record/9')
        'other process'    = @(@($text) + ($end -replace '"pid":\d+', '"pid":1'))
        'conflicting verdicts' = @(@($text) + ($end -replace '"verdict":"PASS"', '"verdict":"FAIL"'))
        'sequence'         = @($text | Where-Object { $_ -notmatch '"kind":"case-start"' })
        'no init record'   = @($text | Where-Object { $_ -notmatch '"kind":"init"' })
        'no cleanup record' = @($text | Where-Object { $_ -notmatch '"kind":"cleanup"' })
    }
    $j = & $read $text
    Expect $j.Complete "undamaged journal: $($j.Problems -join '; ')"
    foreach ($k in $damage.Keys) {
        $j = & $read $damage[$k]
        Expect (-not $j.Complete -and (& $has $j $k)) "${k}: complete=$($j.Complete), problems '$($j.Problems -join '; ')'"
    }
    $j = & $read $damage['other process']
    Expect (@($j.Cases).Count -eq 1) 'other process: a foreign record was counted'
    $j = & $read $damage['conflicting verdicts']
    Expect (@($j.Cases).Count -eq 2) 'conflicting verdicts: not both kept'
    $j = & $read $text 1
    Expect (-not $j.Complete -and (& $has $j 'exit code 1')) "exit code 1 with only PASS: problems '$($j.Problems -join '; ')'"

    # No journal at all, and a journal that cannot be written: visible, but the test itself runs on.
    $j = Read-AvbTestJournal -Path (Join-Path $Tmp 'none.jsonl') -ProcessId 1 -PlannedCases 'TC-FIX-050'
    Expect (-not $j.Complete -and (& $has $j 'journal missing') -and @($j.NotRun).Count -eq 1) "no journal: problems '$($j.Problems -join '; ')'"
    $p = Invoke-Producer 'nowrite' @'
$r = New-AvbTestReport -Program 'fixture_nowrite' -JournalPath 'Z:\does\not\exist\journal.jsonl'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-051'; Complete-AvbReportCase $r -Verdict PASS
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    Expect ($p.ExitCode -eq 0) "failed write changed the exit code to $($p.ExitCode)"
    Expect (@($p.Console -match '^\[REPORT:WRITE_FAILED\]').Count -eq 1) 'failed write is not reported exactly once'

    # A process started by the test does not write into the journal of the test.
    $p = Invoke-Producer 'nested' @'
$r = New-AvbTestReport -Program 'fixture_nested'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-060'
powershell.exe -NoProfile -Command "[string]`$env:AVB_TEST_JOURNAL" | ForEach-Object { Write-AvbReportAssert $r -Ok ($_ -eq '') -What 'journal in child' -Expected '' -Actual $_ }
Complete-AvbReportCase $r -Verdict PASS
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId
    $checks = @(@($j.Cases)[0].asserts)
    Expect ($checks.Count -eq 1 -and $checks[0].ok) "a child process inherits the journal ($($checks.Count) check(s))"
}

Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "TEST-TEST-REPORT-001: failed cases: $($script:failed)"
exit ([int]($script:failed -gt 0))
