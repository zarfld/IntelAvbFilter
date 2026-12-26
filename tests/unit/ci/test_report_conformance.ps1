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
# The fixture directory is removed however the run ends (exception, exit, Ctrl+C) - not only after the last case.
try {

$script:failed = 0
$script:why = @()
function Expect { param([bool]$Ok, [string]$Why) if (-not $Ok) { $script:why += $Why } }
function Invoke-Case {
    param([string]$Id, [string]$Title, [scriptblock]$Body)
    $script:why = @()
    try { & $Body } catch { $script:why += "exception: $($_.Exception.Message) at $(($_.ScriptStackTrace -split "`n")[0])" }
    if ($script:why.Count -eq 0) { Write-Host "  [PASS] ${Id}: $Title" -ForegroundColor Green; return }
    $script:failed++
    Write-Host "  [FAIL] ${Id}: $Title" -ForegroundColor Red
    $script:why | ForEach-Object { Write-Host "         - $_" }
}

# Runs a producer script as its own process. Returns its PID, exit code, console lines and journal path.
function Invoke-Producer {
    param([string]$Name, [string]$Body, [switch]$Native)
    $dir = Join-Path $Tmp $(if ($Native) { "native-$Name" } else { $Name })
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $script  = Join-Path $dir 'producer.ps1'
    $journal = Join-Path $dir 'journal.jsonl'
    $out     = Join-Path $dir 'console.txt'
    $exe = 'powershell.exe'; $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$script`""
    if ($Native) { $exe = $NativeExe; $arg = $Name }
    else { [System.IO.File]::WriteAllText($script, "`$ErrorActionPreference = 'Stop'`r`n. '$LibPath'`r`n$Body", (New-Object System.Text.UTF8Encoding($true))) }
    $old = $env:AVB_TEST_JOURNAL
    try {
        $env:AVB_TEST_JOURNAL = $journal
        $p = Start-Process $exe -ArgumentList $arg -PassThru -NoNewWindow `
                 -RedirectStandardOutput $out -RedirectStandardError (Join-Path $dir 'stderr.txt')
        $null = $p.Handle   # keeps ExitCode readable after the process has ended
        $p.WaitForExit()
    } finally { $env:AVB_TEST_JOURNAL = $old }
    return [pscustomobject]@{ ProcessId = $p.Id; ExitCode = $p.ExitCode; Journal = $journal
                              Console = @(Get-Content -LiteralPath $out); StdErr = [string](Get-Content -LiteralPath (Join-Path $dir 'stderr.txt') -Raw) }
}

# A journal without what differs between two runs by nature: times, durations, process IDs. Keys sorted, so the C and the
# PowerShell writer can be compared record by record.
function ConvertTo-AvbComparable {
    param($Value)
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $o = [ordered]@{}
        foreach ($n in @($Value.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object)) {   # also for {}
            if ($n -notin 'utc', 'startUtc', 'durationMs', 'pid') { $o[$n] = ConvertTo-AvbComparable $Value.$n }
        }
        return $o
    }
    if ($Value -is [array]) { return , @($Value | ForEach-Object { ConvertTo-AvbComparable $_ }) }
    return $Value
}
function Get-AvbComparableJournal {
    param([string]$Path)
    return @([System.IO.File]::ReadAllLines($Path) | ForEach-Object { ConvertTo-AvbComparable ($_ | ConvertFrom-Json) | ConvertTo-Json -Depth 10 -Compress })
}
# Both writers must write the same records; the first difference is named.
function Expect-SameJournal {
    param($Script, $Native, [string]$Name)
    if (-not $Native) { return }
    $s = @(Get-AvbComparableJournal $Script.Journal); $n = @(Get-AvbComparableJournal $Native.Journal)
    for ($i = 0; $i -lt [Math]::Max($s.Count, $n.Count); $i++) {
        if ($s[$i] -cne $n[$i]) { Expect $false "${Name}: writers differ in record $($i + 1):`n             script $($s[$i])`n             native $($n[$i])"; return }
    }
}
# Every record of both writers carries its time in one format.
function Expect-UtcFormat {
    param($Producer)
    foreach ($line in [System.IO.File]::ReadAllLines($Producer.Journal)) {
        $rec = $line | ConvertFrom-Json
        foreach ($f in 'utc', 'startUtc') {
            if ($rec.PSObject.Properties[$f] -and "$($rec.$f)" -notmatch '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$') { Expect $false "$f '$($rec.$f)' in $($rec.kind)" }
        }
    }
}

Write-Host 'TEST-TEST-REPORT-001: shared test reporting conformance'
. (Join-Path $RepoRoot 'tools\lib\TestVerdict.ps1')
if (Test-Path -LiteralPath $LibPath) { . $LibPath }

# The native producer: the same scenarios as the script producers, through tests/common/avb_test_report.h.
$NativeExe = Join-Path $Tmp 'producer.exe'
$NativeSrc = Join-Path $Tmp 'producer.c'
[System.IO.File]::WriteAllText($NativeSrc, @'
#include "avb_test_report.h"
int main(int argc, char **argv)
{
    const char *mode = argc > 1 ? argv[1] : "";
    /* same model; a2's NET_LUID maps to two instances; a3 has no NET_LUID; a9's NET_LUID is not in the runner's map */
    AVB_REPORT_ADAPTER a0 = { 0, 0x8086, 0x125B, 0x1C3, 0x00060080060000A0ULL }, a1 = { 1, 0x8086, 0x125B, 0x1C3, 0x00060080060000A1ULL };
    AVB_REPORT_ADAPTER a2 = { 2, 0x8086, 0x125B, 0x1C3, 0x00060080060000A2ULL }, a3 = { 3, 0x8086, 0x125B, 0x1C3, 0 };
    AVB_REPORT_ADAPTER a9 = { 9, 0x8086, 0x125B, 0x1C3, 0x00060080060000A9ULL };
    AVB_REPORT r;
    char prog[64];
    int i;
    if (!strcmp(mode, "nowrite")) SetEnvironmentVariableW(L"AVB_TEST_JOURNAL", L"Z:\\does\\not\\exist\\journal.jsonl");
    sprintf_s(prog, sizeof(prog), "fixture_%s", mode);
    AvbReportBegin(&r, prog);
    if (!strcmp(mode, "initfail")) {
        AvbReportInit(&r, AVB_REPORT_FAILED, "driver not reachable");
        AvbReportCaseBegin(&r, "TC-FIX-020", NULL); AvbReportCaseEnd(&r, AVB_VERDICT_BLOCKED, AVB_NTSTATUS_UNAVAILABLE, AVB_WIN32_UNAVAILABLE, "INIT_FAILED");
        AvbReportCleanup(&r, AVB_REPORT_NOT_REQUIRED, AVB_REPORT_REQUIRED_NO, NULL);
        return AvbReportEnd(&r);
    }
    AvbReportInit(&r, AVB_REPORT_SUCCESS, NULL);
    if (!strcmp(mode, "mixed")) {
        AvbReportCaseBegin(&r, "TC-FIX-001", &a0);
        AvbReportCaseAdapter(&r, "observer", &a1);
        Sleep(60);
        AvbReportAssert(&r, 1, "latency", "<= 500", "120", "ns"); AvbReportAssert(&r, 1, "second", "2", "2", NULL);
        AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, ERROR_SUCCESS, NULL);
        AvbReportCaseBegin(&r, "TC-FIX-001", &a1);
        AvbReportAssert(&r, 0, "first", "1", "9", NULL);
        AvbReportCaseEnd(&r, AVB_VERDICT_FAIL, STATUS_SUCCESS, AVB_WIN32_UNAVAILABLE, "value mismatch");
        for (i = 0; i < 2; i++) { AvbReportCaseBegin(&r, "TC-FIX-002", NULL); AvbReportCaseEnd(&r, AVB_VERDICT_PASS, AVB_NTSTATUS_UNAVAILABLE, AVB_WIN32_UNAVAILABLE, NULL); }
        AvbReportCaseBegin(&r, "TC-FIX-003", &a0); AvbReportCaseAdapter(&r, "observer", &a9);
        AvbReportCaseEnd(&r, AVB_VERDICT_SKIP_UNSUPPORTED, STATUS_NOT_SUPPORTED, ERROR_NOT_SUPPORTED, "capability absent");
        AvbReportCaseBegin(&r, "TC-FIX-004", &a2); AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, ERROR_SUCCESS, NULL);
        AvbReportCaseBegin(&r, "TC-FIX-004", &a3); AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, ERROR_SUCCESS, NULL);
    } else if (!strcmp(mode, "killed")) {
        AvbReportCaseBegin(&r, "TC-FIX-030", NULL); AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, AVB_WIN32_UNAVAILABLE, NULL);
        AvbReportCaseBegin(&r, "TC-FIX-031", NULL); AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, AVB_WIN32_UNAVAILABLE, NULL);
        AvbReportCaseBegin(&r, "TC-FIX-032", NULL);
        TerminateProcess(GetCurrentProcess(), 99);
    } else if (!strcmp(mode, "text")) {
        AvbReportCaseBegin(&r, "TC-FIX-070", NULL);
        AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, AVB_WIN32_UNAVAILABLE, "quote \" backslash \\ tab \t newline \n umlaut \xC3\xBC 100%s");
    } else if (!strcmp(mode, "nested")) {
        wchar_t v[8];
        AvbReportCaseBegin(&r, "TC-FIX-060", NULL);
        AvbReportAssert(&r, GetEnvironmentVariableW(L"AVB_TEST_JOURNAL", v, 8) == 0, "journal in child", "", "", NULL);
        AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, AVB_WIN32_UNAVAILABLE, NULL);
    } else {
        AvbReportCaseBegin(&r, "TC-FIX-010", NULL); AvbReportCaseEnd(&r, AVB_VERDICT_PASS, STATUS_SUCCESS, AVB_WIN32_UNAVAILABLE, NULL);
    }
    if (!strcmp(mode, "cleanupfail")) AvbReportCleanup(&r, AVB_REPORT_FAILED, AVB_REPORT_REQUIRED_YES, "schedule still set");
    else AvbReportCleanup(&r, AVB_REPORT_SUCCESS, AVB_REPORT_REQUIRED_YES, NULL);
    return AvbReportEnd(&r);
}
'@, (New-Object System.Text.ASCIIEncoding))
$common = Join-Path $RepoRoot 'tests\common'
$ErrorActionPreference = 'Continue'   # the VS environment prints warnings to stderr; the produced exe decides
$cc = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'tools\vs_compile.ps1') `
          -BuildCmd "cl /nologo /W4 /WX /MT '/I$common' '/Fe$NativeExe' '/Fo$Tmp\producer.obj' '$NativeSrc'" 2>&1 | ForEach-Object { "$_" })
$ErrorActionPreference = 'Stop'
$NativeWhy = if (Test-Path -LiteralPath $NativeExe) { $null } else { "native producer does not compile: $(@($cc -match 'error') -join ' / ')" }

Invoke-Case 'TC-REPORT-01' 'mixed cases of one executable keep exact attribution with one init and one cleanup' {
    Expect (Test-Path -LiteralPath $LibPath) 'tools/lib/AvbTestReport.ps1 does not exist'
    if ($script:why.Count) { return }
    $p = Invoke-Producer 'mixed' @'
$a = foreach ($i in 0..3) { New-AvbReportAdapter -Index $i -VendorId 0x8086 -DeviceId 0x125B -Capabilities 0x1C3 -NetLuid $(if ($i -lt 3) { 0x00060080060000A0 + $i } else { 0 }) }
$a0, $a1, $a2, $a3 = $a
$a9 = New-AvbReportAdapter -Index 9 -VendorId 0x8086 -DeviceId 0x125B -Capabilities 0x1C3 -NetLuid 0x00060080060000A9
$r = New-AvbTestReport -Program 'fixture_mixed'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-001' -Adapter $a0
Add-AvbReportCaseAdapter $r -Role observer -Adapter $a1
Start-Sleep -Milliseconds 60
Write-AvbReportAssert $r -Ok $true -What 'latency' -Expected '<= 500' -Actual 120 -Unit ns
Write-AvbReportAssert $r -Ok $true -What 'second' -Expected 2 -Actual 2
Complete-AvbReportCase $r -Verdict PASS -NtStatus 0 -Win32Error 0
Start-AvbReportCase $r -Tc 'TC-FIX-001' -Adapter $a1
Write-AvbReportAssert $r -Ok $false -What 'first' -Expected 1 -Actual 9
Complete-AvbReportCase $r -Verdict FAIL -NtStatus 0 -Reason 'value mismatch'
foreach ($i in 1, 2) { Start-AvbReportCase $r -Tc 'TC-FIX-002'; Complete-AvbReportCase $r -Verdict PASS }
Start-AvbReportCase $r -Tc 'TC-FIX-003' -Adapter $a0
Add-AvbReportCaseAdapter $r -Role observer -Adapter $a9
Complete-AvbReportCase $r -Verdict SKIP_UNSUPPORTED -NtStatus 0xC00000BB -Win32Error 50 -Reason 'capability absent'
foreach ($x in $a2, $a3) { Start-AvbReportCase $r -Tc 'TC-FIX-004' -Adapter $x; Complete-AvbReportCase $r -Verdict PASS -NtStatus 0 -Win32Error 0 }
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    # The runner's NET_LUID -> PnP instance map (Get-AvbHilState). A2 is ambiguous, A3 has no NET_LUID, A9 is not in the map:
    # all three UNRESOLVED, each with its reason.
    $instances = @{ '0x00060080060000A0' = @('PCI\A0'); '0x00060080060000A1' = @('PCI\A1'); '0x00060080060000A2' = @('PCI\A2', 'PCI\A2B') }
    $who = { param($c) if ($c) { "$($c.identity):$(if ($c.instance) { $c.instance } else { $c.identityReason })" } else { '-' } }
    Expect (-not $NativeWhy) $NativeWhy
    $both = @($p; if (-not $NativeWhy) { Invoke-Producer 'mixed' -Native })
    Expect-SameJournal $both[0] $(if ($both.Count -gt 1) { $both[1] }) 'mixed'
    foreach ($p in $both) {
    Expect ($p.ExitCode -eq 1) "exit code $($p.ExitCode), expected 1; $($p.StdErr)"
    Expect-UtcFormat $p
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId -AdapterInstances $instances
    Expect $j.Complete "evidence not complete: $($j.Problems -join '; ')"
    Expect ($j.Program -eq 'fixture_mixed') "program '$($j.Program)'"
    $c0 = @($j.Cases)[0].adapter
    Expect ($c0.vid -eq '0x8086' -and $c0.did -eq '0x125B' -and $c0.caps -eq '0x000001C3' -and $c0.luid -eq '0x00060080060000A0') "adapter record: $($c0 | ConvertTo-Json -Compress)"
    Expect (@($j.Init).Count -eq 1 -and @($j.Init)[0].outcome -eq 'SUCCESS') "init records: $(@($j.Init).Count)"
    Expect (@($j.Cleanup).Count -eq 1 -and @($j.Cleanup)[0].outcome -eq 'SUCCESS' -and @($j.Cleanup)[0].required -eq 'YES' -and @($j.Cleanup)[0].attempted -eq $true) "cleanup records: $(@($j.Cleanup) | ConvertTo-Json -Compress)"
    $got = @($j.Cases | ForEach-Object { '{0}|{1}|{2}|{3}|{4}' -f $_.tc, (& $who $(if ($_.adapter) { $_ })), $_.repeat, $_.verdict, @($_.asserts).Count }) -join ' '
    $want = 'TC-FIX-001|VERIFIED:PCI\A0|1|PASS|2 TC-FIX-001|VERIFIED:PCI\A1|1|FAIL|1 TC-FIX-002|-|1|PASS|0 TC-FIX-002|-|2|PASS|0 ' +
            'TC-FIX-003|VERIFIED:PCI\A0|1|SKIP_UNSUPPORTED|0 TC-FIX-004|UNRESOLVED:AMBIGUOUS (PCI\A2, PCI\A2B)|1|PASS|0 TC-FIX-004|UNRESOLVED:NO_LUID|1|PASS|0'
    Expect ($got -eq $want) "cases:`n             got  $got`n             want $want"
    # Original status values and the other adapters of a case, each with its role and its own identity.
    $got = @($j.Cases | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.tc, $(if ($null -ne $_.ntstatus) { $_.ntstatus } else { '-' }), $(if ($null -ne $_.win32) { $_.win32 } else { '-' }),
                                          (@($_.adapters | ForEach-Object { "$($_.role)=$(& $who $_)" }) -join ',') }) -join ' '
    $want = 'TC-FIX-001|0x00000000|0|observer=VERIFIED:PCI\A1 TC-FIX-001|0x00000000|-| TC-FIX-002|-|-| TC-FIX-002|-|-| ' +
            'TC-FIX-003|0xC00000BB|50|observer=UNRESOLVED:NOT_FOUND TC-FIX-004|0x00000000|0| TC-FIX-004|0x00000000|0|'
    Expect ($got -eq $want) "status and roles:`n             got  $got`n             want $want"
    # A measurement keeps its value, its limit and its unit.
    $got = @(@($j.Cases)[0].asserts | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.what, $_.expected, $_.actual, $_.unit }) -join ' '
    Expect ($got -ceq 'latency|<= 500|120|ns second|2|2|') "measurements: $got"
    # Phase times: the case lasted at least its 60 ms sleep; init, every case, cleanup and end carry start and duration.
    $raw = @([System.IO.File]::ReadAllLines($p.Journal) | ForEach-Object { $_ | ConvertFrom-Json })
    $timed = @($raw | Where-Object { $_.kind -in 'init', 'case-end', 'cleanup', 'end' })
    Expect (@($timed | Where-Object { $_.durationMs -isnot [int] -or $_.durationMs -lt 0 -or -not $_.startUtc }).Count -eq 0) "phase without start or duration: $(@($timed | ForEach-Object { "$($_.kind)=$($_.durationMs)" }) -join ' ')"
    Expect (@($j.Cases)[0].durationMs -ge 50) "case with a 60 ms sleep lasted $(@($j.Cases)[0].durationMs) ms"
    $starts = @($raw | Where-Object { $_.kind -eq 'case-start' } | ForEach-Object { $_.utc }) -join ' '
    Expect ((@($j.Cases | ForEach-Object { $_.startUtc }) -join ' ') -eq $starts) 'case-end startUtc is not the time of its case-start'
    $prev = $raw[[array]::IndexOf($raw, @($raw | Where-Object { $_.kind -eq 'cleanup' })[0]) - 1]
    Expect (@($j.Cleanup)[0].startUtc -eq $prev.utc) "cleanup starts at $(@($j.Cleanup)[0].startUtc), the phase before it ended at $($prev.utc)"
    $lines = Get-AvbTestcaseVerdicts -Lines $p.Console   # returns one array object
    $con = @($lines | ForEach-Object { '{0}|{1}|{2}' -f $_.Id, $_.AdapterIndex, $_.Verdict }) -join ' '
    $wantCon = 'TC-FIX-001|0|PASS TC-FIX-001|1|FAIL TC-FIX-002||PASS TC-FIX-002||PASS TC-FIX-003|0|SKIP_UNSUPPORTED TC-FIX-004|2|PASS TC-FIX-004|3|PASS'
    Expect ($con -eq $wantCon) "console lines read by the existing parser:`n             got  $con`n             want $wantCon"
    }
}

Invoke-Case 'TC-REPORT-02' 'init, cleanup and runner observations stay separate and never change a functional result' {
    # Functional PASS, own cleanup FAILED: exit code 0, the failure is kept.
    $p = Invoke-Producer 'cleanupfail' @'
$r = New-AvbTestReport -Program 'fixture_cleanupfail'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-010'; Complete-AvbReportCase $r -Verdict PASS -NtStatus 0
Write-AvbReportCleanup $r -Outcome FAILED -Required YES -Detail 'schedule still set'
exit (Complete-AvbTestReport $r)
'@
    Expect (-not $NativeWhy) $NativeWhy
    $both = @($p; if (-not $NativeWhy) { Invoke-Producer 'cleanupfail' -Native })
    Expect-SameJournal $both[0] $(if ($both.Count -gt 1) { $both[1] }) 'cleanupfail'
    foreach ($p in $both) {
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
    Expect (@($j.Cleanup)[0].attempted -eq $true) 'failed cleanup is not marked as attempted'
    $obs = @($j.Observations | ForEach-Object { $_.kind }) -join ' '
    Expect ($obs -eq 'posttest recovery-decision recovery-attempt baseline-final') "observations: $obs"
    Expect (@($j.Observations)[0].predicates[0].state -eq 'UNHEALTHY') 'the state before the reset was overwritten'
    Expect (@($j.Observations)[3].predicates[0].state -eq 'HEALTHY') 'the state after the reset is missing'
    }

    # Failed init: the case that could not run is BLOCKED, never PASS or FAIL.
    $p = Invoke-Producer 'initfail' @'
$r = New-AvbTestReport -Program 'fixture_initfail'
Write-AvbReportInit $r -Outcome FAILED -Reason 'driver not reachable'
Start-AvbReportCase $r -Tc 'TC-FIX-020'; Complete-AvbReportCase $r -Verdict BLOCKED -Reason 'INIT_FAILED'
Write-AvbReportCleanup $r -Outcome NOT_REQUIRED -Required NO
exit (Complete-AvbTestReport $r)
'@
    $both = @($p; if (-not $NativeWhy) { Invoke-Producer 'initfail' -Native })
    Expect-SameJournal $both[0] $(if ($both.Count -gt 1) { $both[1] }) 'initfail'
    foreach ($p in $both) {
    Expect ($p.ExitCode -eq 3) "init failure: exit code $($p.ExitCode), expected 3"
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId
    Expect (@($j.Init)[0].outcome -eq 'FAILED' -and @($j.Init)[0].reason -eq 'driver not reachable') 'init FAILED not kept'
    Expect (@($j.Cleanup)[0].attempted -eq $false) 'cleanup that was not required is marked as attempted'
    Expect (@($j.Cases)[0].verdict -eq 'BLOCKED' -and @($j.Cases)[0].reason -eq 'INIT_FAILED') 'case is not BLOCKED with INIT_FAILED'
    }
}

Invoke-Case 'TC-REPORT-03' 'missing, damaged, foreign or contradicting evidence is visible and never complete' {
    $has = { param($Journal, [string]$Text) [bool](@($Journal.Problems) -match [regex]::Escape($Text)).Count }

    # Killed after two PASS cases: what was reported stays, the planned rest is NOT_RUN.
    $p = Invoke-Producer 'killed' @'
$r = New-AvbTestReport -Program 'fixture_killed'
Write-AvbReportInit $r -Outcome SUCCESS
foreach ($t in 'TC-FIX-030', 'TC-FIX-031') { Start-AvbReportCase $r -Tc $t; Complete-AvbReportCase $r -Verdict PASS -NtStatus 0 }
Start-AvbReportCase $r -Tc 'TC-FIX-032'
Stop-Process -Id $PID -Force
'@
    $plan = 'TC-FIX-030', 'TC-FIX-031', 'TC-FIX-032', 'TC-FIX-033'
    Expect (-not $NativeWhy) $NativeWhy
    $both = @($p; if (-not $NativeWhy) { Invoke-Producer 'killed' -Native })
    Expect-SameJournal $both[0] $(if ($both.Count -gt 1) { $both[1] }) 'killed'
    foreach ($p in $both) {
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId -PlannedCases $plan
    Expect (-not $j.Complete) 'killed: evidence is reported as complete'
    Expect (& $has $j 'no end record') "killed: problems '$($j.Problems -join '; ')'"
    Expect ((@($j.Cases | ForEach-Object { "$($_.tc)=$($_.verdict)" }) -join ' ') -eq 'TC-FIX-030=PASS TC-FIX-031=PASS') 'killed: reported cases not kept'
    Expect ((@($j.NotRun) -join ' ') -eq 'TC-FIX-032 TC-FIX-033') "killed: NOT_RUN '$(@($j.NotRun) -join ' ')'"
    Expect (& $has $j 'TC-FIX-032 started without a result') "killed: problems '$($j.Problems -join '; ')'"
    }

    # One good journal, damaged in one way at a time.
    $good = Invoke-Producer 'good' @'
$g = New-AvbReportAdapter -Index 0 -VendorId 0x8086 -DeviceId 0x125B -Capabilities 0x1C3 -NetLuid 0x00060080060000B0
$h = New-AvbReportAdapter -Index 1 -VendorId 0x8086 -DeviceId 0x1533 -Capabilities 0x1 -NetLuid 0x00060080060000B1
$r = New-AvbTestReport -Program 'fixture_good'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-040' -Adapter $g
Add-AvbReportCaseAdapter $r -Role observer -Adapter $h
Write-AvbReportAssert $r -Ok $true -What 'latency' -Expected '<= 500' -Actual 120 -Unit ns
Complete-AvbReportCase $r -Verdict PASS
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
        'result without start' = @($text | Where-Object { $_ -notmatch '"kind":"case-start"' })
        'PASS with failed assert' = @($text -replace '"ok":true', '"ok":false')
        'contradicting identity' = @($text -replace '00060080060000B1', '00060080060000B0')
        'measurement without value' = @($text -replace '"actual":"120"', '"actual":null')
        'no duration' = @($text -replace ',"durationMs":\d+', '')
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
    foreach ($p in @($p; if (-not $NativeWhy) { Invoke-Producer 'nowrite' -Native })) {
    Expect ($p.ExitCode -eq 0) "failed write changed the exit code to $($p.ExitCode)"
    Expect (@($p.Console -match '^\[REPORT:WRITE_FAILED\]').Count -eq 1) 'failed write is not reported exactly once'
    }

    # A process started by the test does not write into the journal of the test.
    $p = Invoke-Producer 'nested' @'
$r = New-AvbTestReport -Program 'fixture_nested'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FIX-060'
powershell.exe -NoProfile -Command "[string]`$env:AVB_TEST_JOURNAL" | ForEach-Object { Write-AvbReportAssert $r -Ok ($_ -eq '') -What 'journal in child' -Expected '' -Actual $_ }
Complete-AvbReportCase $r -Verdict PASS -NtStatus 0
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    $both = @($p; if (-not $NativeWhy) { Invoke-Producer 'nested' -Native })
    Expect-SameJournal $both[0] $(if ($both.Count -gt 1) { $both[1] }) 'nested'
    foreach ($p in $both) {
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId
    $checks = @(@($j.Cases)[0].asserts)
    Expect ($checks.Count -eq 1 -and $checks[0].ok) "a child process inherits the journal ($($checks.Count) check(s))"
    }

    # Any text of a native test arrives unchanged.
    if (-not $NativeWhy) {
        $p = Invoke-Producer 'text' -Native
        $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId -ExitCode $p.ExitCode
        $want = "quote `" backslash \ tab `t newline `n umlaut $([char]0xFC) 100%s"
        Expect ($j.Complete -and @($j.Cases)[0].reason -ceq $want) "native text: '$(@($j.Cases)[0].reason)'; $($j.Problems -join '; ')"
    }
}

Invoke-Case 'TC-REPORT-04' 'one canonical report per invocation; JUnit and counts are projections of it, each case once, legacy text kept' {
    # Common offline fixtures (tests/unit/ci/fixtures/report): a journal with the runner's dispatch and process records and
    # the console text of the same invocation. Test process 4242, runner 4343.
    $fixtures = [ordered]@{   # name: journal, console text (repository paths, so the Registry sees what this test reads)
        'migrated-mixed'  = @('tests/unit/ci/fixtures/report/migrated-mixed.jsonl', 'tests/unit/ci/fixtures/report/migrated-mixed.console.txt')
        'migrated-killed' = @('tests/unit/ci/fixtures/report/migrated-killed.jsonl', 'tests/unit/ci/fixtures/report/migrated-killed.console.txt')
        'migrated-noinit' = @('tests/unit/ci/fixtures/report/migrated-noinit.jsonl', 'tests/unit/ci/fixtures/report/migrated-noinit.console.txt')
        'legacy-passfail' = @('tests/unit/ci/fixtures/report/legacy-passfail.jsonl', 'tests/unit/ci/fixtures/report/legacy-passfail.console.txt')
        'legacy-exit1'    = @('tests/unit/ci/fixtures/report/legacy-exit1.jsonl', 'tests/unit/ci/fixtures/report/legacy-exit1.console.txt')
    }
    $instances = @{ '0x00060080060000A0' = @('PCI\A0') }
    $inv = @(foreach ($n in $fixtures.Keys) {
        Get-AvbInvocationReport -Entry $n -JournalPath (Join-Path $RepoRoot $fixtures[$n][0]) -ProcessId 4242 -RunnerProcessId 4343 `
            -ConsoleLines @(Get-Content -LiteralPath (Join-Path $RepoRoot $fixtures[$n][1])) -AdapterInstances $instances })
    $show = { param($i) '{0}|{1}|{2}|{3}|{4}|notrun={5}|cleanup={6}|process={7}:{8}' -f $i.Entry, $i.Model, $i.Outcome, $i.EvidenceComplete,
        (@($i.Cases | ForEach-Object { '{0}:{1}:{2}:{3}' -f $_.tc, $(if ($_.adapter) { $_.identity } else { '-' }), $_.repeat, $_.verdict }) -join ','),
        (@($i.NotRun) -join ','), (@($i.Cleanup | ForEach-Object { $_.outcome }) -join ','), $i.Process.state, $i.Process.exitCode }
    $want = @(
        'migrated-mixed|avb-test-record/1|FAILED|True|TC-M-001:VERIFIED:1:PASS,TC-M-002:-:1:FAIL|notrun=|cleanup=FAILED|process=EXITED:1'
        'migrated-killed|avb-test-record/1|ERROR|False|TC-K-001:-:1:PASS,TC-K-002:-:1:PASS|notrun=TC-K-003,TC-K-004|cleanup=|process=TIMEOUT:'
        'migrated-noinit|avb-test-record/1|PASSED|False|TC-N-001:-:1:PASS|notrun=|cleanup=|process=EXITED:0'
        'legacy-passfail|LEGACY_TEXT|FAILED|True|TC-L-001:-:1:PASS,TC-L-001:-:2:FAIL|notrun=|cleanup=|process=EXITED:1'
        'legacy-exit1|LEGACY_TEXT|FAILED|False|TC-L-002:-:1:PASS|notrun=|cleanup=|process=EXITED:1')
    for ($k = 0; $k -lt $want.Count; $k++) {
        $got = if ($k -lt $inv.Count) { & $show $inv[$k] } else { '<none>' }
        Expect ($got -ceq $want[$k]) "invocation report:`n             got  $got`n             want $($want[$k])"
    }
    Expect (@($inv[2].Problems -match 'no init record').Count -and @($inv[2].Problems -match 'no cleanup record').Count) "missing init/cleanup not listed: $($inv[2].Problems -join '; ')"
    Expect (@($inv[4].Problems -match 'exit code 1 contradicts').Count) "exit code conflict not listed: $($inv[4].Problems -join '; ')"

    # JUnit: one testcase per case report (TC, adapter, repeat); NOT_RUN, process and evidence findings as their own
    # testcases; cleanup only as a property. The totals equal the counts of the same records.
    $xml = [xml](ConvertTo-AvbJUnitXml -Invocations $inv -Suite 'Fixture' -EvidenceClass 'local')
    $suite = $xml.testsuites.testsuite
    $cls = { param($tc) if ($tc.SelectSingleNode('failure')) { 'failure' } elseif ($tc.SelectSingleNode('error')) { 'error' } elseif ($tc.SelectSingleNode('skipped')) { 'skipped' } else { 'pass' } }
    $got = @($suite.testcase | ForEach-Object { '{0}/{1}={2}' -f $_.classname, $_.name, (& $cls $_) }) -join ' '
    $wantX = 'migrated-mixed/TC-M-001 @PCI\A0 #1=pass migrated-mixed/TC-M-002 #1=failure ' +
             'migrated-killed/TC-K-001 #1=pass migrated-killed/TC-K-002 #1=pass migrated-killed/TC-K-003=error migrated-killed/TC-K-004=error ' +
             'migrated-killed/(process)=error migrated-killed/(evidence)=error ' +
             'migrated-noinit/TC-N-001 #1=pass migrated-noinit/(evidence)=error ' +
             'legacy-passfail/TC-L-001 #1=pass legacy-passfail/TC-L-001 #2=failure ' +
             'legacy-exit1/TC-L-002 #1=pass legacy-exit1/(process)=failure'
    Expect ($got -ceq $wantX) "JUnit testcases:`n             got  $got`n             want $wantX"
    $c = Get-AvbReportCounts -Invocations $inv
    $x = '{0}/{1}/{2}/{3}' -f $suite.tests, $suite.failures, $suite.errors, $suite.skipped
    Expect ($x -eq ('{0}/{1}/{2}/{3}' -f $c.Tests, $c.Failures, $c.Errors, $c.Skipped) -and $x -eq '14/3/5/0') "JUnit totals $x, counts $($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped), expected 14/3/5/0"
    $prop = { param($node, $name) @($node.properties.property | Where-Object { $_.name -eq $name } | ForEach-Object { $_.value }) -join ',' }
    Expect ((& $prop $suite 'evidenceClass') -eq 'local') "evidenceClass property '$(& $prop $suite 'evidenceClass')'"
    $mixed = @($suite.testcase | Where-Object { $_.classname -eq 'migrated-mixed' })
    Expect (@($mixed | Where-Object { (& $prop $_ 'cleanup') -ne 'FAILED' }).Count -eq 0) 'cleanup FAILED is not a property of every testcase of its invocation'
    Expect ((& $prop @($suite.testcase | Where-Object { $_.classname -eq 'legacy-exit1' })[0] 'reportModel') -eq 'LEGACY_TEXT') 'legacy testcase not marked LEGACY_TEXT'
    # The dispatch of every report: STARTED for an invocation that ran (the fixtures' dispatch records).
    Expect ((@($inv | ForEach-Object { $_.Dispatch.state }) -join ',') -ceq 'STARTED,STARTED,STARTED,STARTED,STARTED') "dispatch states $(@($inv | ForEach-Object { $_.Dispatch.state }) -join ',')"

    # Not dispatched (operator decisions D2 and D4, 2026-12-22): a selected invocation that never started has the executor's
    # dispatch record NOT_DISPATCHED with its disposition and reason, and no process record.  That is an outcome of its own,
    # never a process or evidence failure and never a functional verdict.  NOT_APPLICABLE (the invocation is registered for
    # another execution context): no program model, one skipped '(dispatch)' testcase with the reason, evidence complete.
    $nd = Join-Path $Tmp 'not-dispatched-context.jsonl'
    $ndWhy = 'registered for execution context ci; this run is local'
    $er = New-AvbTestReport -Program 'ctx_only.ps1' -JournalPath $nd -Origin 'executor'
    Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'NOT_DISPATCHED'; entry = 'ps1:ctx_only.ps1'; disposition = 'NOT_APPLICABLE'; reason = $ndWhy })
    $ni = Get-AvbInvocationReport -Entry 'ps1:ctx_only.ps1' -JournalPath $nd -ProcessId 0
    $got = '{0}|{1}|{2}|{3}|{4}|{5}|process={6}|problems={7}' -f $ni.Model, $ni.Outcome, $ni.EvidenceComplete, $ni.Dispatch.state, $ni.Dispatch.disposition, $ni.Dispatch.reason,
        $ni.Process.state, (@($ni.Problems) -join '; ')
    $want = "|NOT_APPLICABLE|True|NOT_DISPATCHED|NOT_APPLICABLE|$ndWhy|process=|problems="
    Expect ($got -ceq $want) "not dispatched (not applicable):`n             got  $got`n             want $want"
    $t = @(Get-AvbReportTestcases -Invocations @($ni))
    $got = @($t | ForEach-Object { '{0}/{1}={2}:{3}:{4}' -f $_.Invocation, $_.Name, $_.Class, $_.Verdict, $_.Message }) -join ' '
    $want = "ps1:ctx_only.ps1/(dispatch)=skipped:NOT_APPLICABLE:$ndWhy"
    Expect ($got -ceq $want) "not dispatched (not applicable) testcases:`n             got  $got`n             want $want"
    $nx = ([xml](ConvertTo-AvbJUnitXml -Invocations @($ni) -Suite 'Fixture' -EvidenceClass 'local')).testsuites.testsuite.testcase
    $got = '{0}|{1}' -f $nx.name, $(if ($nx.SelectSingleNode('skipped')) { $nx.SelectSingleNode('skipped').GetAttribute('message') } else { '<not skipped>' })
    Expect ($got -ceq "(dispatch)|NOT_APPLICABLE: $ndWhy") "not applicable JUnit testcase '$got'"
    $c = Get-AvbReportCounts -Invocations @($ni)
    Expect (('{0}/{1}/{2}/{3}/{4}' -f $c.Tests, $c.Failures, $c.Errors, $c.Skipped, $c.Passed) -ceq '1/0/0/1/0') "not applicable counts $($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed), expected 1/0/0/1/0"

    # Every disposition of a selected invocation that was never started (operator decision D2, 2026-12-22), a closed set.
    # Only NOT_APPLICABLE and an optional artifact that is not built are skipped (as their records are today); every other
    # disposition is an execution error - never a functional failure.  An unknown or missing disposition is an evidence
    # problem besides: a consumer can never read it as a reason to skip.
    $dispCases = [ordered]@{
        'NOT_APPLICABLE'            = 'NOT_APPLICABLE|skipped|'
        'ARTIFACT_MISSING_OPTIONAL' = 'SKIPPED|skipped|'
        'ARTIFACT_MISSING_REQUIRED' = 'ERROR|error|'
        'BLOCKED_SAFETY'            = 'ERROR|error|'
        'BLOCKED_PROVENANCE'        = 'ERROR|error|'
        'START_FAILED'              = 'ERROR|error|'
        'COVERAGE_GAP'              = 'ERROR|error|'
        'RUN_STOPPED'               = 'ERROR|error|'
        'RUN_INTERRUPTED'           = 'ERROR|error|'
        'BOGUS'                     = "ERROR|error,error|unknown dispatch disposition 'BOGUS'"
        ''                          = 'ERROR|error,error|NOT_DISPATCHED without a disposition'
    }
    $n = 0
    foreach ($dk in $dispCases.Keys) {
        $n++
        $p = Join-Path $Tmp "not-dispatched-$n.jsonl"
        $er = New-AvbTestReport -Program 'nd.exe' -JournalPath $p -Origin 'executor'
        $f = [ordered]@{ state = 'NOT_DISPATCHED'; entry = 'nd' }
        if ($dk) { $f.disposition = $dk }
        $f.reason = "why $n"
        Write-AvbObservation -Report $er -Kind 'dispatch' -Fields $f
        $ri = Get-AvbInvocationReport -Entry 'nd' -JournalPath $p -ProcessId 0
        $tc = @(Get-AvbReportTestcases -Invocations @($ri))
        $got = '{0}|{1}|{2}' -f $ri.Outcome, (@($tc | ForEach-Object { $_.Class }) -join ','), (@($ri.Problems) -join '; ')
        Expect ($got -ceq $dispCases[$dk]) "disposition '$dk': got $got, want $($dispCases[$dk])"
        Expect ($tc[0].Name -ceq '(dispatch)' -and $tc[0].Message -ceq "why $n" -and $null -eq $ri.Model -and $null -eq $ri.Process.state) "disposition '$dk': first testcase $($tc[0].Name) '$($tc[0].Message)', model '$($ri.Model)'"
    }
}

Invoke-Case 'TC-REPORT-05' 'run provenance, atomic persistence after each invocation, CI and HIL consolidation of one run' {
    . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
    $policy = Get-AvbAdapterTypes -Registry (Read-AvbTestRegistry).Registry
    # What a run records (Get-AvbRunReportProvenance): the digest of the section, the same hash as the resolved policy,
    # computed without the device header (CI run 51137189500: a missing header must not cost the results document).
    $dg = Get-AvbAdapterTypesDigest -Registry (Read-AvbTestRegistry).Registry
    Expect ($dg.Present -and $dg.Sha256 -and $dg.Sha256 -ceq $policy.Sha256) "adapterTypes digest '$($dg.Sha256)' differs from the resolved policy hash '$($policy.Sha256)'"
    $gh = [ordered]@{ runId = '9001'; runAttempt = '1'; workflow = 'ci' }
    # Local evidence never carries CI fields; a CI leg needs its run.
    $local = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision 'abc123' -SourceDirty $false -Configuration 'Debug' -Suite 'Unit' -RunnerHost 'H' -AdapterTypes $policy -GitHub $gh -RunId 'local-1'
    Expect ($local.evidenceClass -eq 'local' -and $null -eq $local.ci) "local run: class $($local.evidenceClass), ci $($local.ci | ConvertTo-Json -Compress)"
    Expect ($local.acceptanceRule -eq 'ALL_REQUIRED_FAILURES_BLOCK') "acceptance rule '$($local.acceptanceRule)' (#444 is not active in WP2)"
    Expect ($local.adapterTypes.sha256 -eq $policy.Sha256 -and $local.adapterTypes.sha256) "adapterTypes hash '$($local.adapterTypes.sha256)'"
    $threw = $false; try { $null = Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision 'abc123' -Configuration 'Debug' -Suite 'Unit' -RunnerHost 'H' -AdapterTypes $policy -RunId 'x' } catch { $threw = $true }
    Expect $threw 'a CI provenance without GitHub run was accepted'
    # Driver identity by verification scope (operator 2026-12-22): a hardware-independent run has none - not required, not
    # applicable, never fabricated, and refused when given.  A hardware run names the staged driver (deploy-staging manifest)
    # and the installed one the runner hashed; what is unavailable stays null, never filled in.
    $drv = { param($r) '{0}|{1}|{2}|{3}|{4}' -f $r.scope, $r.driver.applicability, $r.driver.stagedSha256, $r.driver.installedSha256, $r.driver.stagedEqualsInstalled }
    Expect ((& $drv $local) -ceq 'HARDWARE_INDEPENDENT|NOT_APPLICABLE|||' -and [string]$local.driver.reason -and $local.Contains('driver') -and -not $local.Contains('driverSha256')) "hardware-independent driver: $(& $drv $local)"
    $threw = $false; try { $null = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE_INDEPENDENT' -InstalledDriverSha256 ('A' * 64) -AdapterTypes $policy -RunId 'x' } catch { $threw = $true }
    Expect $threw 'a driver identity was accepted for a hardware-independent run'
    $hw = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE' -SourceRevision 'abc123' -Configuration 'Debug' -Suite 'HardwareUnit' -RunnerHost 'H' -InstalledDriverSha256 ('B' * 64) -AdapterTypes $policy -RunId 'local-2'
    Expect ((& $drv $hw) -ceq ('HARDWARE|REQUIRED||{0}|' -f ('B' * 64)) -and $null -eq $hw.upstream) "local hardware driver (no staging): $(& $drv $hw), upstream $($hw.upstream | ConvertTo-Json -Compress)"

    # The results file is replaced atomically: a reader in another process never sees a partial document.
    $doc = Join-Path $Tmp 'atomic\results.json'
    $big = [ordered]@{ filler = ('x' * 200000); n = 0 }
    Save-AvbJsonAtomic -Path $doc -Value $big
    $reader = Join-Path $Tmp 'atomic\reader.ps1'
    # A reader that cannot open the file during a swap gets an IOException and retries, as every consumer must; only text
    # that was read and does not parse is a partial document.
    [System.IO.File]::WriteAllText($reader, "`$bad = 0; `$busy = 0; for (`$i = 0; `$i -lt 300; `$i++) { try { `$t = [System.IO.File]::ReadAllText('$doc') } catch [System.IO.IOException] { `$busy++; continue } catch [System.UnauthorizedAccessException] { `$busy++; continue }; try { `$null = `$t | ConvertFrom-Json } catch { `$bad++ } }; `"`$bad `$busy`"")
    $rp = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$reader`"" -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $Tmp 'atomic\reader.txt')
    for ($i = 1; $i -le 100; $i++) { $big.n = $i; Save-AvbJsonAtomic -Path $doc -Value $big }
    $rp.WaitForExit()
    # The format of the results document stays what its readers know: UTF-8 with BOM, so Windows PowerShell's Get-Content
    # reads non-ASCII text (a localized system error message) unchanged.
    $txt = "Datei ausf$([char]0x00FC)hrbar"
    Save-AvbJsonAtomic -Path $doc -Value ([ordered]@{ reason = $txt })
    $head = [System.IO.File]::ReadAllBytes($doc)[0..2] -join ','
    $back = (Get-Content -LiteralPath $doc -Raw | ConvertFrom-Json).reason
    Expect ($head -eq '239,187,191' -and $back -ceq $txt) "encoding: first bytes $head, Get-Content gives '$back'"
    $bad, $busy = ([string](Get-Content -LiteralPath (Join-Path $Tmp 'atomic\reader.txt') -Raw)).Trim() -split ' '
    Expect ($bad -eq '0') "reader saw $bad partial document(s) during 100 replacements (busy at open: $busy)"
    Expect (@(Get-ChildItem -LiteralPath (Join-Path $Tmp 'atomic') -Filter '*.tmp-*').Count -eq 0) 'temporary file left behind'

    # After each invocation the document holds every invocation so far, IN_PROGRESS until the run completes.
    $fxd = 'tests/unit/ci/fixtures/report/migrated-mixed.jsonl', 'tests/unit/ci/fixtures/report/legacy-exit1.jsonl'
    $invs = @(); $states = @()
    foreach ($f in $fxd) {
        $invs += Get-AvbInvocationReport -Entry (Split-Path -Leaf $f) -JournalPath (Join-Path $RepoRoot $f) -ProcessId 4242 -RunnerProcessId 4343 -ConsoleLines @('[PASS] TC-L-002: ok')
        Save-AvbJsonAtomic -Path $doc -Value (ConvertTo-AvbReportSection -Run $local -Invocations $invs -Status 'IN_PROGRESS')
        $r = Get-Content -LiteralPath $doc -Raw | ConvertFrom-Json
        $states += '{0}:{1}:{2}' -f $r.reportStatus, @($r.invocations).Count, (@($r.invocations | ForEach-Object { $_.Outcome }) -join '/')
    }
    Save-AvbJsonAtomic -Path $doc -Value (ConvertTo-AvbReportSection -Run $local -Invocations $invs -Status 'COMPLETE')
    $r = Get-Content -LiteralPath $doc -Raw | ConvertFrom-Json
    $states += '{0}:{1}:{2}' -f $r.reportStatus, @($r.invocations).Count, $r.run.evidenceClass
    Expect (($states -join ' ') -ceq 'IN_PROGRESS:1:FAILED IN_PROGRESS:2:FAILED/FAILED COMPLETE:2:local') "documents: $($states -join ' ')"
    Expect ($r.reportModel -eq 'avb-test-report/1' -and @($r.invocations)[0].Cases[0].identity -eq 'UNRESOLVED') "document: model $($r.reportModel), first identity $(@($r.invocations)[0].Cases[0].identity)"
    Expect ("$($r.counts.Tests)/$($r.counts.Failures)/$($r.counts.Errors)" -eq '4/2/0') "document counts $($r.counts | ConvertTo-Json -Compress)"

    # Normal CI and HIL-CI of one authorized revision (#578 AC6; operator 2026-12-22): the CI leg is hardware-independent and
    # carries no driver; the HIL leg is its own workflow run whose upstream run and attempt are the CI run, of the same
    # revision and configuration, and whose staged driver (deploy-staging manifest) is the installed one.  FINAL keeps the
    # two verification scopes apart; every mismatch is a reason.
    $S = 'C' * 64; $S2 = 'D' * 64
    $ci = Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision 'abc123' -Configuration 'Debug' -Suite 'Unit' -RunnerHost 'gh' -AdapterTypes $policy -GitHub $gh -RunId '9001/1'
    $hilOf = { param([string]$Rev = 'abc123', [string]$Cfg = 'Debug', [string]$UpRun = '9001', [string]$UpAttempt = '1', [string]$Staged = $S, [string]$Installed = $S, [string]$Suite = 'HardwareUnit')
        Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE' -SourceRevision $Rev -Configuration $Cfg -Suite $Suite -RunnerHost 'hil' -AdapterTypes $policy `
            -GitHub ([ordered]@{ runId = '7001'; runAttempt = '1'; workflow = 'hil' }) -Upstream ([ordered]@{ runId = $UpRun; runAttempt = $UpAttempt }) `
            -StagedDriverSha256 $Staged -InstalledDriverSha256 $Installed -RunId '7001/1' }
    $hil = & $hilOf
    Expect ((& $drv $hil) -ceq "HARDWARE|REQUIRED|$S|$S|True" -and $hil.upstream.runId -eq '9001' -and $hil.upstream.runAttempt -eq '1') "HIL leg: $(& $drv $hil), upstream $($hil.upstream | ConvertTo-Json -Compress)"
    # The provenance of one CI/HIL pair: MATCHED, PRELIMINARY or INELIGIBLE with every reason.  MATCHED is provenance only -
    # never a consolidation status of its own (operator 2026-12-22).
    $j = { param($c, $h) $x = Compare-AvbRunProvenance -Ci $c -Hil $h; "$($x.Status):$(@($x.Reasons) -join ',')" }
    $got = @((& $j $ci $hil), (& $j $ci $null), (& $j $local $hil), (& $j $ci (& $hilOf -Cfg 'Release')), (& $j $ci (& $hilOf -UpAttempt '2')),
             (& $j $ci (& $hilOf -UpRun '9002')), (& $j $ci (& $hilOf -Rev 'abc124')), (& $j $ci (& $hilOf -Installed $S2)), (& $j $ci (& $hilOf -Staged ''))
             (& $j $hil $hil), (& $j $ci $ci))
    $want = 'MATCHED:', 'PRELIMINARY:HIL leg missing', 'INELIGIBLE:CI leg is local evidence', 'INELIGIBLE:configuration Debug/Release',
            'INELIGIBLE:upstream run attempt 1/2', 'INELIGIBLE:upstream run 9001/9002', 'INELIGIBLE:sourceRevision abc123/abc124',
            "INELIGIBLE:installed driver $S2 is not the staged $S", 'INELIGIBLE:staged driver not identified',
            'INELIGIBLE:CI leg scope HARDWARE (expected HARDWARE_INDEPENDENT)', 'INELIGIBLE:HIL leg scope HARDWARE_INDEPENDENT (expected HARDWARE)'
    for ($k = 0; $k -lt $want.Count; $k++) { Expect ($got[$k] -ceq $want[$k]) "provenance ${k}:`
             got  $($got[$k])`
             want $($want[$k])" }
    $pm = Compare-AvbRunProvenance -Ci $ci -Hil $hil
    $sc = '{0}/{1}/{2}|{3}/{4}/{5}|{6}' -f $pm.Scopes.HardwareIndependent.runId, $pm.Scopes.HardwareIndependent.suite, $pm.Scopes.HardwareIndependent.driver.applicability,
        $pm.Scopes.Hardware.runId, $pm.Scopes.Hardware.suite, $pm.Scopes.Hardware.driver.installedSha256, $pm.Revision
    Expect ($sc -ceq "9001/1/Unit/NOT_APPLICABLE|7001/1/HardwareUnit/$S|abc123") "matched scopes: $sc"

    # Consolidation of the revision (operator 2026-12-22): FINAL only when, besides matching provenance of every pair, the
    # execution is complete (report COMPLETE, an exit code, a test executed), every required configuration has its CI leg and
    # both HIL suites, and every leg's own verdict is PASSED.  Matching provenance alone is never FINAL: it gives INCOMPLETE or
    # NOT_PASSING with every reason, and Provenance MATCHED.  The acceptance decision stays hil.yml's; no status here verifies
    # a requirement (#443).
    $leg = { param($Run, [string]$Overall = 'PASSED', [string]$Status = 'COMPLETE', $Exit = 0, [int]$Executed = 3)
        ConvertTo-AvbEvidenceLeg -Run $Run -Overall $Overall -ReportStatus $Status -ExitCode $Exit -Executed $Executed }
    $ciOf = { param([string]$Cfg) Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision 'abc123' -Configuration $Cfg -Suite 'Unit' -RunnerHost 'gh' -AdapterTypes $policy -GitHub $gh -RunId '9001/1' }
    $ciLegs = @((& $leg (& $ciOf 'Debug')), (& $leg (& $ciOf 'Release')))
    $hilLegs = { param([hashtable]$Change = @{})   # key 'Cfg Suite' -> scriptblock that returns the changed leg, or $null to drop it
        $all = @(foreach ($cf in 'Debug', 'Release') { foreach ($su in 'HardwareUnit', 'HardwareIntegration') {
            $k = "$cf $su"
            if ($Change.ContainsKey($k)) { & $Change[$k] $cf $su } else { & $leg (& $hilOf -Cfg $cf -Suite $su) }
        } })
        , @($all | Where-Object { $_ }) }
    $jn = { param($Ci, $Hil) $x = Join-AvbRunEvidence -Ci $Ci -Hil $Hil; "$($x.Status)|$($x.Provenance):$(@($x.Reasons) -join ',')" }
    $cases = [ordered]@{
        'complete and passing' = @((& $jn $ciLegs (& $hilLegs)), 'FINAL|MATCHED:')
        'a HIL verdict FAILED' = @((& $jn $ciLegs (& $hilLegs @{ 'Release HardwareIntegration' = { param($cf, $su) & $leg (& $hilOf -Cfg $cf -Suite $su) 'FAILED' 'COMPLETE' 1 } })),
                                  'NOT_PASSING|MATCHED:HIL Release HardwareIntegration overall FAILED')
        'a CI verdict FAILED' = @((& $jn @((& $leg (& $ciOf 'Debug') 'FAILED' 'COMPLETE' 1), $ciLegs[1]) (& $hilLegs)), 'NOT_PASSING|MATCHED:CI Debug Unit overall FAILED')
        'a configuration without HIL' = @((& $jn $ciLegs (& $hilLegs @{ 'Release HardwareUnit' = { $null }; 'Release HardwareIntegration' = { $null } })),
                                         'INCOMPLETE|MATCHED:Release: HIL HardwareUnit missing,Release: HIL HardwareIntegration missing')
        'a configuration without CI' = @((& $jn @($ciLegs[0]) (& $hilLegs)), 'INCOMPLETE|MATCHED:Release: CI leg missing')
        'a run still in progress' = @((& $jn $ciLegs (& $hilLegs @{ 'Debug HardwareUnit' = { param($cf, $su) & $leg (& $hilOf -Cfg $cf -Suite $su) 'IN_PROGRESS' 'IN_PROGRESS' $null } })),
                                     'INCOMPLETE|MATCHED:HIL Debug HardwareUnit report IN_PROGRESS,HIL Debug HardwareUnit exit code missing,HIL Debug HardwareUnit overall IN_PROGRESS')
        'nothing executed' = @((& $jn $ciLegs (& $hilLegs @{ 'Debug HardwareIntegration' = { param($cf, $su) & $leg (& $hilOf -Cfg $cf -Suite $su) 'PASSED' 'COMPLETE' 0 0 } })),
                              'INCOMPLETE|MATCHED:HIL Debug HardwareIntegration no test executed')
        'a coverage gap' = @((& $jn $ciLegs (& $hilLegs @{ 'Release HardwareUnit' = { param($cf, $su) & $leg (& $hilOf -Cfg $cf -Suite $su) 'INCOMPLETE' 'COMPLETE' 1 } })),
                            'INCOMPLETE|MATCHED:HIL Release HardwareUnit overall INCOMPLETE')
        'no HIL leg' = @((& $jn $ciLegs @()), 'PRELIMINARY|PRELIMINARY:HIL leg missing')
        'a provenance mismatch' = @((& $jn $ciLegs (& $hilLegs @{ 'Release HardwareUnit' = { param($cf, $su) & $leg (& $hilOf -Cfg $cf -Suite $su -Installed $S2) } })),
                                   "INELIGIBLE|INELIGIBLE:Release HardwareUnit: installed driver $S2 is not the staged $S")
    }
    foreach ($ck in $cases.Keys) { Expect ($cases[$ck][0] -ceq $cases[$ck][1]) "consolidation, ${ck}:`
             got  $($cases[$ck][0])`
             want $($cases[$ck][1])" }
    $fin = Join-AvbRunEvidence -Ci $ciLegs -Hil (& $hilLegs)
    $sc = @($fin.Configurations | ForEach-Object { '{0}:{1}/{2}' -f $_.Configuration, $_.Scopes.HardwareIndependent.runId, (@($_.Scopes.Hardware | ForEach-Object { $_.suite }) -join '+') }) -join ' '
    $vd = @($fin.Verdicts) -join ','
    Expect ($sc -ceq 'Debug:9001/1/HardwareUnit+HardwareIntegration Release:9001/1/HardwareUnit+HardwareIntegration' -and $fin.Revision -ceq 'abc123') "FINAL scopes: $sc, revision $($fin.Revision)"
    Expect ($vd -ceq 'CI Debug Unit PASSED,CI Release Unit PASSED,HIL Debug HardwareUnit PASSED,HIL Debug HardwareIntegration PASSED,HIL Release HardwareUnit PASSED,HIL Release HardwareIntegration PASSED') "FINAL verdicts kept per leg: $vd"
}

Invoke-Case 'TC-REPORT-06' 'a process that passed testcases and then timed out: passes kept, the timeout an error in every view, no credit for the missing results' {
    # Regression of CI run 50879362622 attempt 1 (job 157046627974, revision 7440fac; operator 2026-12-22, evidence
    # logs/wp2-592/ci-50879362622-attempt1-evidence.txt): a process emitted passing testcase lines and timed out before its
    # planned cases had results.  The fixture reproduces the reporting situation only - no observer, no hardware: an
    # unmigrated program (LEGACY_TEXT) whose console has two [PASS] lines and summary text, the executor's dispatch with four
    # planned cases and its process record TIMEOUT.  D1 (operator 2026-12-22): Convert-Logs-To-JUnit.ps1 keeps its
    # interface and output structure and builds every invocation it can from the canonical report of the results document.
    $dir = Join-Path $Tmp 'tc06'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $stem = 'fixture_legacy_timeout'; $ts = '20261221_193127'
    $journal = Join-Path $dir "$stem.journal_$ts.jsonl"; $log = Join-Path $dir "$stem.exe_$ts.log"
    Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/unit/ci/fixtures/report/legacy-timeout.jsonl') -Destination $journal
    $console = @(Get-Content -LiteralPath (Join-Path $RepoRoot 'tests/unit/ci/fixtures/report/legacy-timeout.console.txt'))
    Set-Content -LiteralPath $log -Value $console -Encoding UTF8
    $inv = Get-AvbInvocationReport -Entry $stem -JournalPath $journal -ProcessId 4242 -RunnerProcessId 4343 -ConsoleLines $console

    # The canonical report: the emitted PASS verdicts unchanged, the timeout its own process state, the two planned cases
    # without a result NOT_RUN, the invocation an execution ERROR.  Summary text is no testcase.
    $got = '{0}|{1}|{2}|notrun={3}|process={4}:{5}' -f $inv.Model, $inv.Outcome, (@($inv.Cases | ForEach-Object { '{0}:{1}' -f $_.tc, $_.verdict }) -join ','),
        (@($inv.NotRun) -join ','), $inv.Process.state, $inv.Process.exitCode
    $want = 'LEGACY_TEXT|ERROR|TC-OBS-001:PASS,TC-OBS-002:PASS|notrun=TC-OBS-003,TC-OBS-004|process=TIMEOUT:'
    Expect ($got -ceq $want) "report:`n             got  $got`n             want $want"
    $t = @(Get-AvbReportTestcases -Invocations @($inv))
    $got = @($t | ForEach-Object { '{0}={1}:{2}' -f $_.Name, $_.Class, $_.Verdict }) -join ' '
    $wantT = 'TC-OBS-001 #1=pass:PASS TC-OBS-002 #1=pass:PASS TC-OBS-003=error:NOT_RUN TC-OBS-004=error:NOT_RUN (process)=error:ERROR (evidence)=error:ERROR'
    Expect ($got -ceq $wantT) "testcases:`n             got  $got`n             want $wantT"
    $c = Get-AvbReportCounts -Invocations @($inv)
    Expect (('{0}/{1}/{2}/{3}/{4}' -f $c.Tests, $c.Passed, $c.Failures, $c.Errors, $c.Skipped) -ceq '6/2/0/4/0') "counts $($c.Tests)/$($c.Passed)/$($c.Failures)/$($c.Errors)/$($c.Skipped), expected 6/2/0/4/0"
    # Acceptance stays the runner's (records, overall): a timeout is a failed item, so the run is FAILED (Get-AvbRunOverall
    # of the executor, extracted unchanged).
    $exec = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1'), [ref]$null, [ref]$null)
    $ovFn = $exec.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Get-AvbRunOverall' }, $true)
    . ([scriptblock]::Create($ovFn.Extent.Text))
    $ov = Get-AvbRunOverall -IsHardwareSuite $false -Passed 0 -Failed 1 -Incomplete 0 -CoverageGaps 0
    Expect ($ov.Overall -eq 'FAILED' -and $ov.Code -ne 0) "overall of a run whose only item timed out: $($ov.Overall), code $($ov.Code)"

    # The results document as the executor writes it: the record FAILED(TIMEOUT) and the report of the same invocation.
    $run = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision '7440fac5439ee844e0121f7ce600aa9acd52e23f' -Configuration 'Release' -Suite 'Unit' -RunnerHost 'fixture' -RunId 'tc06'
    $rec = [ordered]@{ name = "$stem.exe"; entry = $stem; suite = 'Unit'; configuration = 'Release'; verdict = 'FAILED(TIMEOUT)'; status = 'FAILED(TIMEOUT)'
                       executed = $true; check = $false; exitCode = $null; logPath = $log; testcases = (Get-AvbTestcaseVerdicts -Lines $console) }
    $docPath = Join-Path $dir 'results-Unit-Release-193127.json'
    Save-AvbJsonAtomic -Path $docPath -Value ([ordered]@{ schema = 'avb-runner-results/1'; suite = 'Unit'; configuration = 'Release'; overall = 'FAILED'; exitCode = 1
                                                           records = @($rec); report = (ConvertTo-AvbReportSection -Run $run -Invocations @($inv) -Status 'COMPLETE') })

    # The converter as the executor calls it, in its own process (its console is a view too).
    $Convert = Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1'
    $out = Join-Path $dir 'junit-Unit-Release-20261221.xml'
    $cout = Join-Path $dir 'convert.txt'
    $p = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput $cout -RedirectStandardError (Join-Path $dir 'convert-err.txt') -ArgumentList (
        "-NoProfile -ExecutionPolicy Bypass -File `"$Convert`" -LogsDir `"$dir`" -RunDate 20261221 -OutputFile `"$out`" -Configuration Release -SuiteName Unit -LogFiles `"$log`" -ResultsJson `"$docPath`"")
    $null = $p.Handle; $p.WaitForExit()
    $ctext = [string](Get-Content -LiteralPath $cout -Raw)
    $cerr = [string](Get-Content -LiteralPath (Join-Path $dir 'convert-err.txt') -Raw)
    Expect ($p.ExitCode -eq 1) "converter exit code $($p.ExitCode), expected 1 (an execution error is nonpassing); stderr: $cerr"
    if (-not (Test-Path -LiteralPath $out)) { Expect $false "no JUnit written; stderr: $cerr; console: $ctext"; return }
    $xml = [xml](Get-Content -LiteralPath $out -Raw)
    $suites = @($xml.testsuites.testsuite)
    $suite = $suites[0]
    $prop = { param($node, $name) @($node.properties.property | Where-Object { $_.name -eq $name } | ForEach-Object { $_.value }) -join ',' }
    Expect ($suites.Count -eq 1 -and (& $prop $suite 'log_file') -ceq "$stem.exe_$ts.log") "testsuites: $($suites.Count), log_file '$(& $prop $suite 'log_file')' (one per record log, as before)"
    Expect ((& $prop $suite 'reportModel') -ceq 'LEGACY_TEXT') "reportModel property '$(& $prop $suite 'reportModel')', expected LEGACY_TEXT (the canonical report's model)"
    $cls = { param($tc) if ($tc.SelectSingleNode('failure')) { 'failure' } elseif ($tc.SelectSingleNode('error')) { 'error' } elseif ($tc.SelectSingleNode('skipped')) { 'skipped' } else { 'pass' } }
    $got = @($suite.testcase | ForEach-Object { '{0}={1}' -f $_.name, (& $cls $_) }) -join ' '
    $wantX = 'TC-OBS-001 #1=pass TC-OBS-002 #1=pass TC-OBS-003=error TC-OBS-004=error (process)=error (evidence)=error'
    Expect ($got -ceq $wantX) "JUnit testcases:`n             got  $got`n             want $wantX"
    $attrs = { param($n) '{0}/{1}/{2}/{3}' -f $n.tests, $n.failures, $n.errors, $n.skipped }
    Expect ((& $attrs $suite) -ceq '6/0/4/0' -and (& $attrs $xml.testsuites) -ceq '6/0/4/0') "JUnit totals suite $(& $attrs $suite), root $(& $attrs $xml.testsuites), expected 6/0/4/0 (tests/failures/errors/skipped)"
    Expect (@($xml.SelectNodes('//failure')).Count -eq 0) 'a <failure> was invented for an execution error'
    $pe = $suite.SelectSingleNode("testcase[@name='(process)']/error")
    Expect ($null -ne $pe -and $pe.GetAttribute('message') -match 'TIMEOUT') "(process) error message '$(if ($pe) { $pe.GetAttribute('message') })' does not name the TIMEOUT"
    Expect (@($suite.testcase | Where-Object { $_.name -match 'overall|Total|Section|PASS:' }).Count -eq 0) 'a summary line became a testcase'

    # Traceability: the requirement row keeps the two passes and shows the four execution errors, so the requirement gets no
    # verified credit; the console names the timeout and counts the errors.
    $md = [string](Get-Content -LiteralPath (Join-Path $dir 'traceability-summary-20261221.md') -Raw -ErrorAction SilentlyContinue)
    $row = @(($md -split "`r?`n") | Where-Object { $_ -match '^\| \[#990001\]' })
    Expect ($row.Count -eq 1 -and $row[0] -match '\| 2 \| 0 \| 0 \| 0 \| 0 \| 4 \|\s*$') "traceability row of #990001: [$($row -join ' / ')], expected PASS 2, FAIL 0, SKIP 0, NOT_IMPL 0, INCONCL 0, ERROR 4"
    Expect ($md -match '\| ERROR \|') 'traceability table has no ERROR column'
    Expect ($ctext -match '\[ERROR\][^\r\n]*\(process\)[^\r\n]*TIMEOUT') "converter console names no [ERROR] (process) TIMEOUT line:`n$ctext"
    Expect ($ctext -match '\| 4 errors \|') "converter summary does not count 4 errors:`n$ctext"

    # Without a results document the converter reads log text only: it says so (LEGACY_TEXT compatibility input) and
    # cannot see the timeout - never a parallel authority beside the canonical report.
    $out2 = Join-Path $dir 'legacy\junit-legacy.xml'
    New-Item -ItemType Directory -Path (Split-Path $out2) -Force | Out-Null
    $cout2 = Join-Path $dir 'convert-legacy.txt'
    $p2 = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput $cout2 -RedirectStandardError (Join-Path $dir 'convert-legacy-err.txt') -ArgumentList (
        "-NoProfile -ExecutionPolicy Bypass -File `"$Convert`" -LogsDir `"$dir`" -RunDate 20261221 -OutputFile `"$out2`" -LogFiles `"$log`"")
    $null = $p2.Handle; $p2.WaitForExit()
    $x2 = if (Test-Path -LiteralPath $out2) { [xml](Get-Content -LiteralPath $out2 -Raw) } else { $null }
    $m2 = if ($x2) { & $prop @($x2.testsuites.testsuite)[0] 'reportModel' } else { '<no JUnit>' }
    Expect ($m2 -ceq 'LEGACY_TEXT' -and ([string](Get-Content -LiteralPath $cout2 -Raw)) -match 'LEGACY_TEXT') "legacy conversion: reportModel '$m2'; console does not name LEGACY_TEXT"
}

Invoke-Case 'TC-REPORT-07' 'capability-based SKIP_UNSUPPORTED beside a passing check stays a skip: no error, converter exit 0, requirement verified' {
    # CI run 51137189500 (PR #600, 0dec908), TEST-VERDICT-008: a program that passes on one adapter and reports
    # SKIP_UNSUPPORTED (ntstatus 0xC00000BB) for the adapter without the capability must stay green in every view.
    $dir = Join-Path $Tmp 'tc07'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $stem = 'test_fake.ps1'; $ts = '20261222_183300'
    $journal = Join-Path $dir "$stem.journal_$ts.jsonl"; $log = Join-Path $dir "$stem.exe_$ts.log"
    $er = New-AvbTestReport -Program $stem -JournalPath $journal -Origin 'executor'
    Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = "ps1:$stem"; planned = @() })
    Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = 0; treeEnded = $null; budgetExceeded = $false })
    $console = @('  Verifies: #990003 (fixture requirement of TC-REPORT-07)', '  [PASS] TC-RUN-008/adapter:0: ok',
                 '  [SKIP_UNSUPPORTED] TC-RUN-008B/adapter:1: ntstatus=0xC00000BB did=0x1533 lacks capability')
    Set-Content -LiteralPath $log -Value $console -Encoding UTF8
    $inv = Get-AvbInvocationReport -Entry "ps1:$stem" -JournalPath $journal -ProcessId 0 -ConsoleLines $console
    $got = '{0}|{1}|{2}|problems={3}' -f $inv.Model, $inv.Outcome, (@($inv.Cases | ForEach-Object { '{0}:{1}' -f $_.tc, $_.verdict }) -join ','), (@($inv.Problems) -join '; ')
    Expect ($got -ceq 'LEGACY_TEXT|PASSED|TC-RUN-008:PASS,TC-RUN-008B:SKIP_UNSUPPORTED|problems=') "report: $got"
    $run = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision 'abc' -Configuration 'Debug' -Suite 'Unit' -RunnerHost 'fixture' -RunId 'tc07'
    $rec = [ordered]@{ name = $stem; entry = "ps1:$stem"; verdict = 'PASSED'; status = 'PASSED'; executed = $true; check = $false; exitCode = 0; logPath = $log
                       testcases = (Get-AvbTestcaseVerdicts -Lines $console) }
    $docPath = Join-Path $dir 'results.json'
    Save-AvbJsonAtomic -Path $docPath -Value ([ordered]@{ schema = 'avb-runner-results/1'; overall = 'PASSED'; exitCode = 0; executedCount = 1; records = @($rec)
                                                           report = (ConvertTo-AvbReportSection -Run $run -Invocations @($inv) -Status 'IN_PROGRESS') })
    $Convert = Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1'
    $out = Join-Path $dir 'junit-Unit-Debug-20261222.xml'
    $p = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $dir 'c.txt') -RedirectStandardError (Join-Path $dir 'e.txt') -ArgumentList (
        "-NoProfile -ExecutionPolicy Bypass -File `"$Convert`" -LogsDir `"$dir`" -RunDate 20261222 -OutputFile `"$out`" -Configuration Debug -SuiteName Unit -LogFiles `"$log`" -ResultsJson `"$docPath`"")
    $null = $p.Handle; $p.WaitForExit()
    $cerr = "$(Get-Content -LiteralPath (Join-Path $dir 'e.txt') -Raw)"
    Expect ($p.ExitCode -eq 0 -and -not $cerr.Trim()) "converter exit $($p.ExitCode), stderr: $cerr"
    if (Test-Path -LiteralPath $out) {
        $x = [xml](Get-Content -LiteralPath $out -Raw)
        $s = @($x.testsuites.testsuite)[0]
        $got = '{0}/{1}/{2}/{3}' -f $s.tests, $s.failures, $s.errors, $s.skipped
        Expect ($got -ceq '2/0/0/1') "JUnit tests/failures/errors/skipped $got, expected 2/0/0/1"
        $sk = $s.SelectSingleNode("testcase[skipped]")
        Expect ($null -ne $sk -and $sk.SelectSingleNode('skipped').GetAttribute('message') -match 'SKIP_UNSUPPORTED.*0xC00000BB') 'SKIP_UNSUPPORTED is not a labelled skip carrying its ntstatus'
    } else { Expect $false "no JUnit; stderr: $cerr" }
    $md = [string](Get-Content -LiteralPath (Join-Path $dir 'traceability-summary-20261222.md') -Raw -ErrorAction SilentlyContinue)
    Expect ($md -match '\| \[#990003\][^\r\n]*\| 1 \| 0 \| 1 \| 0 \| 0 \| 0 \|') "traceability row of #990003 not PASS 1 / FAIL 0 / SKIP 1 / ERROR 0:`n$md"
}

Invoke-Case 'TC-REPORT-08' 'the evidence consumers: date-selected logs take their testcases from the results documents beside them; uncovered logs stay labelled text' {
    # WP2 consumers (operator order 2026-12-22, design 3.4): tools/test/pre-commit-update-evidence.ps1 and
    # tools/test/Capture-RunEvidence.ps1 convert with -ResultsDir.  The selection of logs stays as it is (date-based,
    # latest per executable; #533 AC5); every selected log that a results document in that directory reports gets its
    # testcases from that invocation report, so a timeout after passes is an error there too; a log no document reports
    # stays LEGACY_TEXT, labelled; a killed run's running item (IN_PROGRESS document, report.inFlight) is an error from its
    # journal, never a text PASS; two documents that report one invocation differently stop the conversion.
    $dir = Join-Path $Tmp 'tc08'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $mkLog = { param([string]$Stem, [string]$Ts, [string[]]$Lines) $p = Join-Path $dir "$Stem.exe_$Ts.log"; Set-Content -LiteralPath $p -Value $Lines -Encoding UTF8; $p }
    $mkJournal = { param([string]$Stem, [string]$Ts, [bool]$Exited)
        $j = Join-Path $dir "$Stem.journal_$Ts.jsonl"; $er = New-AvbTestReport -Program $Stem -JournalPath $j -Origin 'executor'
        Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = $Stem; planned = @() })
        if ($Exited) { Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = 0; treeEnded = $null; budgetExceeded = $false }) }
        $j }
    $run = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision 'abc' -Configuration 'Debug' -Suite 'Unit' -RunnerHost 'fixture' -RunId 'tc08'
    $mkRec = { param([string]$Stem, [string]$Verdict, [string]$Log, [string[]]$Lines) [ordered]@{ name = "$Stem.exe"; entry = $Stem; verdict = $Verdict; status = $Verdict; executed = $true; check = $false
                                                                                                    exitCode = $(if ($Verdict -eq 'PASSED') { 0 } else { $null }); logPath = $Log; testcases = (Get-AvbTestcaseVerdicts -Lines $Lines) } }
    # A: passes, then TIMEOUT (the fixture of TC-REPORT-06); B: a clean PASS; both reported by one COMPLETE document.
    $cA = @(Get-Content -LiteralPath (Join-Path $RepoRoot 'tests/unit/ci/fixtures/report/legacy-timeout.console.txt'))
    $lA = & $mkLog 'fx_timeout' '20261222_100000' $cA
    $jA = Join-Path $dir 'fx_timeout.journal_20261222_100000.jsonl'; Copy-Item -LiteralPath (Join-Path $RepoRoot 'tests/unit/ci/fixtures/report/legacy-timeout.jsonl') -Destination $jA
    $iA = Get-AvbInvocationReport -Entry 'fx_timeout' -JournalPath $jA -ProcessId 4242 -RunnerProcessId 4343 -ConsoleLines $cA
    $cB = @('  [PASS] TC-B-001: ok'); $lB = & $mkLog 'fx_pass' '20261222_100100' $cB; $jB = & $mkJournal 'fx_pass' '20261222_100100' $true
    $iB = Get-AvbInvocationReport -Entry 'fx_pass' -JournalPath $jB -ProcessId 0 -RunnerProcessId $PID -ConsoleLines $cB
    Save-AvbJsonAtomic -Path (Join-Path $dir 'results-Unit-Debug-20261222_100000_000.json') -Value ([ordered]@{ schema = 'avb-runner-results/1'; overall = 'FAILED'; exitCode = 1; executedCount = 2
        records = @((& $mkRec 'fx_timeout' 'FAILED(TIMEOUT)' $lA $cA), (& $mkRec 'fx_pass' 'PASSED' $lB $cB)); report = (ConvertTo-AvbReportSection -Run $run -Invocations @($iA, $iB) -Status 'COMPLETE') })
    # An earlier log of the same executable on that date with a FAIL: not selected (latest per executable).
    # (The selection orders by LastWriteTime, unchanged; the earlier log is made older.)
    $lE = & $mkLog 'fx_pass' '20261222_090000' @('  [FAIL] TC-B-001: earlier run'); (Get-Item -LiteralPath $lE).LastWriteTime = (Get-Item -LiteralPath $lB).LastWriteTime.AddHours(-1)
    # C: no document reports it; an old document without report section names it (before #592): it stays text.
    $cC = @('  [PASS] TC-C-001: ok'); $lC = & $mkLog 'fx_legacy' '20261222_100200' $cC
    Save-AvbJsonAtomic -Path (Join-Path $dir 'results-Unit-Debug-20261201_000000_000.json') -Value ([ordered]@{ overall = 'PASSED'; exitCode = 0; records = @((& $mkRec 'fx_legacy' 'PASSED' $lC $cC)) })
    # D: running when its runner was killed: the document stays IN_PROGRESS and names it in report.inFlight.
    $cD = @('  [PASS] TC-D-001: ok so far'); $lD = & $mkLog 'fx_killed' '20261222_100300' $cD; $jD = & $mkJournal 'fx_killed' '20261222_100300' $false
    $secD = ConvertTo-AvbReportSection -Run $run -Invocations @() -Status 'IN_PROGRESS' -InFlight ([ordered]@{ entry = 'fx_killed'; program = 'fx_killed.exe'; journal = $jD; startedUtc = '2026-12-22T10:03:00Z' })
    Save-AvbJsonAtomic -Path (Join-Path $dir 'results-Unit-Debug-20261222_100300_000.json') -Value ([ordered]@{ schema = 'avb-runner-results/1'; overall = 'IN_PROGRESS'; exitCode = $null; executedCount = 0; records = @(); report = $secD })

    $Convert = Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1'
    $runConv = { param([string]$D, [string]$Name)
        $o = Join-Path $D "junit-$Name.xml"
        $p = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $D "$Name-out.txt") -RedirectStandardError (Join-Path $D "$Name-err.txt") -ArgumentList (
            "-NoProfile -ExecutionPolicy Bypass -File `"$Convert`" -LogsDir `"$D`" -RunDate 20261222 -OutputFile `"$o`" -ResultsDir `"$D`"")
        $null = $p.Handle; $p.WaitForExit()
        @{ Exit = $p.ExitCode; Xml = $(if (Test-Path -LiteralPath $o) { [xml](Get-Content -LiteralPath $o -Raw) }); Out = "$(Get-Content -LiteralPath (Join-Path $D "$Name-out.txt") -Raw)"; Err = ("$(Get-Content -LiteralPath (Join-Path $D "$Name-err.txt") -Raw)" -replace '\s+', ' ') } }
    $r = & $runConv $dir 'consumer'
    Expect ($r.Exit -eq 1 -and -not $r.Err.Trim()) "converter exit $($r.Exit) (expected 1: execution errors), stderr: $($r.Err)"
    if ($r.Xml) {
        $suites = @($r.Xml.testsuites.testsuite)
        $view = @($suites | ForEach-Object { $s = $_
            $src = @($s.properties.property | Where-Object { $_.name -eq 'resultsDocument' } | ForEach-Object { $_.value })
            '{0}|{1}|doc={2}|{3}' -f $s.name, @($s.properties.property | Where-Object { $_.name -eq 'reportModel' } | ForEach-Object { $_.value })[0], ($src -join ','),
                (@($s.SelectNodes('testcase') | ForEach-Object { '{0}={1}' -f $_.name, $(if ($_.SelectSingleNode('error')) { 'error' } elseif ($_.SelectSingleNode('failure')) { 'failure' } elseif ($_.SelectSingleNode('skipped')) { 'skipped' } else { 'pass' }) }) -join ',') }) -join ' / '
        $want = 'fx_killed|LEGACY_TEXT|doc=results-Unit-Debug-20261222_100300_000.json|TC-D-001 #1=pass,(process)=error,(evidence)=error' +
                ' / fx_legacy|LEGACY_TEXT|doc=|TC-C-001: ok=pass' +
                ' / fx_pass|LEGACY_TEXT|doc=results-Unit-Debug-20261222_100000_000.json|TC-B-001 #1=pass' +
                ' / fx_timeout|LEGACY_TEXT|doc=results-Unit-Debug-20261222_100000_000.json|TC-OBS-001 #1=pass,TC-OBS-002 #1=pass,TC-OBS-003=error,TC-OBS-004=error,(process)=error,(evidence)=error'
        Expect ($view -ceq $want) "suites:`n             got  $view`n             want $want"
        Expect ($r.Out -match 'LEGACY_TEXT' -and $r.Out -match 'fx_legacy') "the console does not name the log read as text: $($r.Out)"
    } else { Expect $false "no JUnit; stderr: $($r.Err)" }
    # Two documents that report one invocation differently: the conversion stops (exit 1, both named, no JUnit).
    $dir2 = Join-Path $Tmp 'tc08b'; New-Item -ItemType Directory -Path $dir2 -Force | Out-Null
    Copy-Item -LiteralPath $lB, $jB -Destination $dir2
    Copy-Item -LiteralPath (Join-Path $dir 'results-Unit-Debug-20261222_100000_000.json') -Destination (Join-Path $dir2 'results-Unit-Debug-20261222_100000_000.json')
    $iB2 = $iB | ConvertTo-Json -Depth 20 | ConvertFrom-Json; $iB2.Outcome = 'ERROR'
    Save-AvbJsonAtomic -Path (Join-Path $dir2 'results-Unit-Debug-20261222_110000_000.json') -Value ([ordered]@{ schema = 'avb-runner-results/1'; overall = 'FAILED'; exitCode = 1; executedCount = 1
        records = @((& $mkRec 'fx_pass' 'FAILED' (Join-Path $dir2 (Split-Path $lB -Leaf)) $cB)); report = (ConvertTo-AvbReportSection -Run $run -Invocations @($iB2) -Status 'COMPLETE') })
    $r2 = & $runConv $dir2 'conflict'
    Expect ($r2.Exit -eq 1 -and $null -eq $r2.Xml -and ($r2.Err + $r2.Out) -match 'fx_pass\.journal_20261222_100100\.jsonl' -and ($r2.Err + $r2.Out) -match 'results-Unit-Debug-20261222_110000_000\.json') `
        "contradicting documents: exit $($r2.Exit), JUnit written $($null -ne $r2.Xml), output: $($r2.Err) $($r2.Out)"
    # STATIC: both consumers convert with -ResultsDir (the hook: the repository's logs directory; the capture: the log's
    # own directory and exactly that log).  Behaviour above; the scripts stage files or write test-evidence/runs and are not
    # run here.
    $hook = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test\pre-commit-update-evidence.ps1'))
    Expect ($hook -match "& \`$converter -ResultsDir \(Join-Path \`$repoRoot 'logs'\)") 'STATIC: pre-commit-update-evidence.ps1 does not convert with -ResultsDir <repo>\logs'
    $cap = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test\Capture-RunEvidence.ps1'))
    Expect ($cap -match '-LogFiles @\(\$logItem\.FullName\)' -and $cap -match '-ResultsDir \$logItem\.DirectoryName' -and $cap -match 'junit_errors') 'STATIC: Capture-RunEvidence.ps1 does not convert its log with -ResultsDir <log directory> or does not record the errors'
}

Invoke-Case 'TC-REPORT-09' 'consolidation checks every required CI and HIL leg: missing, duplicate, contradictory and unrelated documents; independent verdicts' {
    # Option A (operator 2026-12-22): the CI Unit and Integration jobs upload their results documents; hil.yml consolidates
    # them with this run's HIL documents.  Every required leg is checked - CI per configuration, suite and matrix OS, HIL
    # per configuration and suite - never only the first CI document of a configuration.  A document of another run or
    # attempt is unrelated (listed, never counted); two documents for one leg, a document of the authorized run with
    # another revision, or an exit code that contradicts the document's own overall are evidence defects (INELIGIBLE).
    # Functional, execution, cleanup and evidence verdicts stay apart; cleanup never changes the status (single cleanup
    # gate, WP3).  Nothing is inferred from a workflow conclusion: a leg exists only as a document.
    . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
    $policy = Get-AvbAdapterTypesDigest -Registry (Read-AvbTestRegistry).Registry
    $S = 'E' * 64; $rev = 'f' * 40; $rev2 = 'e' * 40
    $doc = { param([string]$Kind, [string]$Cfg, [string]$Suite, [string]$Os = '', [string]$Overall = 'PASSED', $Exit = 0, [string]$Status = 'COMPLETE', [int]$Executed = 3,
                   [string]$Run = '777', [string]$Attempt = '2', [string]$Rev = $rev, [string]$UpAttempt = '2', [int]$CleanFailed = 0, [string]$Started = '2026-12-22T10:00:00Z')
        $r = if ($Kind -eq 'CI') {
            Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision $Rev -Configuration $Cfg -Suite $Suite -RunnerHost 'gh' -AdapterTypes $policy -RunId "$Run/$Attempt" `
                -GitHub ([ordered]@{ runId = $Run; runAttempt = $Attempt; workflow = 'ci'; job = $(if ($Suite -eq 'Unit') { 'unit-tests' } else { 'integration-tests' }); matrixOs = $Os })
        } else {
            Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE' -SourceRevision $Rev -Configuration $Cfg -Suite $Suite -RunnerHost 'hil' -AdapterTypes $policy -RunId '8800/1' `
                -GitHub ([ordered]@{ runId = '8800'; runAttempt = '1'; workflow = 'hil'; job = 'hil' }) -Upstream ([ordered]@{ runId = $Run; runAttempt = $UpAttempt }) -StagedDriverSha256 $S -InstalledDriverSha256 $S
        }
        [ordered]@{ schema = 'avb-runner-results/1'; suite = $Suite; configuration = $Cfg; startedUtc = $Started; overall = $Overall; exitCode = $Exit; executedCount = $Executed
                    cleanupCounts = [ordered]@{ SUCCESS = $(if ($Kind -eq 'HIL') { 3 } else { 0 }); FAILED = $CleanFailed; NOT_VERIFIED = 0; NOT_ATTEMPTED = 0; NOT_REQUIRED = 0 }
                    report = [ordered]@{ reportModel = 'avb-test-report/1'; reportStatus = $Status; run = $r } } | ConvertTo-Json -Depth 20 | ConvertFrom-Json }
    $ciLegs = { param([hashtable]$Change = @{})   # key 'Cfg Suite Os' -> scriptblock returning the leg(s), or $null to drop it
        , @(@(foreach ($cf in 'Debug', 'Release') { foreach ($su in 'Unit', 'Integration') { foreach ($os in 'windows-latest', 'windows-2022') {
            $k = "$cf $su $os"
            if ($Change.ContainsKey($k)) { & $Change[$k] $cf $su $os } else { ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os) -Source "traceability-$($su.ToLower())-$os-$cf/results-$su-$cf.json" }
        } } }) | Where-Object { $_ }) }
    $hilLegs = { param([hashtable]$Change = @{})
        , @(@(foreach ($cf in 'Debug', 'Release') { foreach ($su in 'HardwareUnit', 'HardwareIntegration') {
            $k = "$cf $su"
            if ($Change.ContainsKey($k)) { & $Change[$k] $cf $su } else { ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su) -Source "hil-evidence-$cf/$su/results-$su-$cf.json" }
        } }) | Where-Object { $_ }) }
    $join = { param($Ci, $Hil) Join-AvbRunEvidence -Ci $Ci -Hil $Hil -RequiredCiSuites 'Unit', 'Integration' -RequiredCiMatrix 'windows-latest', 'windows-2022' `
                                   -Upstream @{ runId = '777'; runAttempt = '2'; revision = $rev } }
    $jn = { param($Ci, $Hil) $x = & $join $Ci $Hil; "$($x.Status)|$(@($x.Reasons) -join ',')" }
    $src = { param($cf, $su, $os) "traceability-$($su.ToLower())-$os-$cf/results-$su-$cf.json" }
    $cases = [ordered]@{
        'complete and passing' = @((& $jn (& $ciLegs) (& $hilLegs)), 'FINAL|')
        'a CI Integration leg missing' = @((& $jn (& $ciLegs @{ 'Release Integration windows-2022' = { $null } }) (& $hilLegs)), 'INCOMPLETE|Release: CI Integration windows-2022 missing')
        'a CI Unit leg missing' = @((& $jn (& $ciLegs @{ 'Debug Unit windows-latest' = { $null } }) (& $hilLegs)), 'INCOMPLETE|Debug: CI Unit windows-latest missing')
        # An additional document of attempt 1: unrelated, listed apart, not counted (the leg stays the attempt-2 document).
        'an additional CI document of another attempt' = @((& $jn (& $ciLegs @{ 'Debug Unit windows-latest' = { param($cf, $su, $os)
                (ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os) -Source (& $src $cf $su $os)),
                (ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Attempt '1') -Source 'old/results-Unit-Debug.json') } }) (& $hilLegs)), 'FINAL|')
        # The only document of a leg is of attempt 1: unrelated, so the leg is missing - never filled by it.
        'a leg only from another attempt' = @((& $jn (& $ciLegs @{ 'Release Unit windows-2022' = { param($cf, $su, $os) ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Attempt '1') -Source 'old/x.json' } }) (& $hilLegs)),
                                             'INCOMPLETE|Release: CI Unit windows-2022 missing')
        'two documents for one leg' = @((& $jn (& $ciLegs @{ 'Debug Integration windows-2022' = { param($cf, $su, $os)
                (ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os) -Source 'a/results-Integration-Debug.json'),
                (ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Started '2026-12-22T10:05:00Z') -Source 'b/results-Integration-Debug.json') } }) (& $hilLegs)),
                                       'INELIGIBLE|CI Debug Integration windows-2022: 2 documents (a/results-Integration-Debug.json, b/results-Integration-Debug.json)')
        'a document of the authorized run with another revision' = @((& $jn (& $ciLegs @{ 'Release Unit windows-latest' = { param($cf, $su, $os) ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Rev $rev2) -Source 'r.json' } }) (& $hilLegs)),
                                                                    "INELIGIBLE|CI Release Unit windows-latest: revision $rev2 contradicts the authorized $rev of run 777/2")
        'an exit code contradicting the overall' = @((& $jn (& $ciLegs @{ 'Debug Unit windows-2022' = { param($cf, $su, $os) ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Exit 1) -Source 'e.json' } }) (& $hilLegs)),
                                                    'INELIGIBLE|CI Debug Unit windows-2022: exit code 1 contradicts overall PASSED')
        'a HIL exit code contradicting the overall' = @((& $jn (& $ciLegs) (& $hilLegs @{ 'Release HardwareUnit' = { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -Overall 'FAILED' -Exit 0) -Source 'h.json' } })),
                                                       'INELIGIBLE|HIL Release HardwareUnit: exit code 0 contradicts overall FAILED')
        'a HIL leg of another upstream attempt' = @((& $jn (& $ciLegs) (& $hilLegs @{ 'Debug HardwareIntegration' = { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -UpAttempt '1') -Source 'u.json' } })),
                                                   'INELIGIBLE|Debug HardwareIntegration: upstream run attempt 2/1')
        'a CI leg FAILED' = @((& $jn (& $ciLegs @{ 'Release Integration windows-latest' = { param($cf, $su, $os) ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Overall 'FAILED' -Exit 1) -Source 'f.json' } }) (& $hilLegs)),
                             'NOT_PASSING|CI Release Integration windows-latest overall FAILED')
        'no HIL leg, CI complete' = @((& $jn (& $ciLegs) @()), 'PRELIMINARY|HIL leg missing')
        'no HIL leg, a CI leg missing' = @((& $jn (& $ciLegs @{ 'Debug Integration windows-latest' = { $null } }) @()), 'INCOMPLETE|Debug: CI Integration windows-latest missing,HIL leg missing')
    }
    foreach ($ck in $cases.Keys) { Expect ($cases[$ck][0] -ceq $cases[$ck][1]) "consolidation, ${ck}:`
             got  $($cases[$ck][0])`
             want $($cases[$ck][1])" }
    # Unrelated documents are named apart, with their run.
    $u = & $join (& $ciLegs @{ 'Debug Unit windows-latest' = { param($cf, $su, $os) (ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os) -Source (& $src $cf $su $os)),
                                                                                       (ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Run '776' -Attempt '1') -Source 'old/results-Unit-Debug.json') } }) (& $hilLegs)
    Expect ((@($u.Unrelated) -join ',') -ceq 'old/results-Unit-Debug.json: run 776/1, not the authorized 777/2') "unrelated: $(@($u.Unrelated) -join ',')"
    # Independent verdicts: a failed cleanup of a passing HIL leg is reported apart and changes no status; functional and
    # execution verdicts per leg, evidence defects apart.
    $c = & $join (& $ciLegs) (& $hilLegs @{ 'Debug HardwareUnit' = { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -CleanFailed 1) -Source 'c.json' } })
    Expect ($c.Status -ceq 'FINAL' -and (@($c.Cleanup) -join ',') -ceq 'HIL Debug HardwareUnit FAILED,HIL Debug HardwareIntegration SUCCESS,HIL Release HardwareUnit SUCCESS,HIL Release HardwareIntegration SUCCESS') `
        "cleanup apart: status $($c.Status), cleanup $(@($c.Cleanup) -join ',')"
    Expect (@($c.Functional).Count -eq 12 -and @($c.Functional)[0] -ceq 'CI Debug Unit windows-latest PASSED' -and @($c.Execution).Count -eq 0 -and @($c.Evidence).Count -eq 0) `
        "functional $(@($c.Functional) -join ','); execution $(@($c.Execution) -join ','); evidence $(@($c.Evidence) -join ',')"
    $e = & $join (& $ciLegs @{ 'Debug Unit windows-2022' = { param($cf, $su, $os) ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Exit 1) -Source 'e.json' } }) (& $hilLegs @{ 'Release HardwareUnit' = { $null } })
    Expect ((@($e.Evidence) -join ',') -ceq 'CI Debug Unit windows-2022: exit code 1 contradicts overall PASSED' -and (@($e.Execution) -join ',') -ceq 'Release: HIL HardwareUnit missing') `
        "evidence $(@($e.Evidence) -join ','); execution $(@($e.Execution) -join ',')"
}

Invoke-Case 'TC-REPORT-10' 'the consolidation evaluator names the documents it cannot interpret instead of guessing' {
    # Operator 2026-12-23: hil.yml loads the evaluator from the trusted workflow revision and treats the candidate's documents
    # as data.  A document of a schema or report model this evaluator does not interpret makes the consolidation
    # NOT_VERIFIED with its reason - never a leg, never a guess.  The evaluator states what it interprets (one place).
    $ok = [ordered]@{ schema = 'avb-runner-results/1'; overall = 'PASSED'; report = [ordered]@{ reportModel = 'avb-test-report/1'; reportStatus = 'COMPLETE' } } | ConvertTo-Json -Depth 5 | ConvertFrom-Json
    $mk = { param([string]$Json) $Json | ConvertFrom-Json }
    $cases = [ordered]@{
        'interpretable'          = @($ok, '')
        'other schema'           = @((& $mk '{"schema":"avb-runner-results/2","report":{"reportModel":"avb-test-report/1"}}'), "schema 'avb-runner-results/2' is not interpreted by this evaluator (avb-runner-results/1)")
        'no schema'              = @((& $mk '{"overall":"PASSED","report":{"reportModel":"avb-test-report/1"}}'), "schema '' is not interpreted by this evaluator (avb-runner-results/1)")
        'no report section'      = @((& $mk '{"schema":"avb-runner-results/1","overall":"PASSED"}'), 'no report section (written by a runner without the shared report)')
        'other report model'     = @((& $mk '{"schema":"avb-runner-results/1","report":{"reportModel":"avb-test-report/9"}}'), "report model 'avb-test-report/9' is not interpreted by this evaluator (avb-test-report/1)")
        'not an object'          = @((& $mk '[1,2]'), 'not a results document object')
    }
    foreach ($ck in $cases.Keys) {
        $got = [string](Get-AvbEvidenceSchemaProblem -Document $cases[$ck][0])
        Expect ($got -ceq $cases[$ck][1]) "schema problem, ${ck}: got '$got', want '$($cases[$ck][1])'"
    }
}

Invoke-Case 'TC-REPORT-11' 'historical evidence path: a DbgView capture is never a testcase, a log without results is an error, never a skip; explicit verdicts, legacy summaries and latest-per-executable stay (#533)' {
    # #533 AC1 to AC8 through the real converter on the path the pre-commit hook uses (date discovery,
    # -ResultsDir).  Run-Tests-Elevated -CaptureDbgView names its capture dbgview_<TestName>_<ts>.log with a .capture.json
    # beside it, so dbgview_<x>.exe_<ts>.log matches the test-log pattern.  Today such a capture becomes a testsuite with a
    # synthetic "(overall)" SKIP (test-evidence/hardware-results-latest.xml of 2026-10-12: 129 of them).
    $dir = Join-Path $Tmp 'tc11'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $mkLog = { param([string]$Name, [string[]]$Lines) $p = Join-Path $dir $Name; Set-Content -LiteralPath $p -Value $Lines -Encoding UTF8; $p }
    $cap = & $mkLog 'dbgview_fx_cap.exe_20261222_100500.log' @('[\\FIXTURE]', "00000001`t10:05:00.001`tSystem`t[0004:0001]IntelAvbFilter: AvbInit", "00000002`t10:05:00.002`tSystem`t[0004:0001]IntelAvbFilter: ready")
    Set-Content -LiteralPath "$cap.capture.json" -Value '{"requested":true,"bytes":120}' -Encoding UTF8
    # #533 AC6: metadata in the forms the real logs print it (logs of 2026-12-16); reported as observed in this log, never
    # taken from the machine converting it.  AC7: a log without metadata (fx_summary) is still reported.
    $sha = '1419714284548B1033FB821DE83D8DC0A1790E9EF1B78390930DAEB4A0B0123'.PadRight(64, '0')
    $lV = & $mkLog 'fx_verdicts.exe_20261222_100100.log' @('  [EVIDENCE] driver version 1.2 flags=0x0001 (Debug build)',
        "  [EVIDENCE] loaded driver image: C:\WINDOWS\System32\DriverStore\FileRepository\intelavbfilter.inf_amd64_f60942a8592f1fba\IntelAvbFilter.sys sha256=$sha",
        '  Device: VID=0x8086 DID=0x125B', '  [PASS] TC-V-001: ok', '  [FAIL] TC-V-002: bad', '  [SKIP] TC-V-003: link down')
    $lO = & $mkLog 'fx_verdicts.exe_20261222_090000.log' @('  [FAIL] TC-V-001: earlier run')   # same date, older: not selected
    (Get-Item -LiteralPath $lO).LastWriteTime = (Get-Item -LiteralPath $lV).LastWriteTime.AddHours(-1)
    $null = & $mkLog 'fx_summary.exe_20261222_100200.log' @('Running checks', 'Total: 3  Passed: 3  Failed: 0  Skipped: 0')
    # #533 AC2 (operator decision B, 2026-12-23): a test log without any recognized verdict or summary (avb_i226_test
    # prints register dumps only) is one error entry "<name> (no recognized result)" naming its log - never SKIP or PASS,
    # never a functional failure.
    $null = & $mkLog 'fx_noresult.exe_20261222_100300.log' @('Intel I226 Test Tool', '   I226_TAS_CTRL (0x08600): 0x00000000', '     TAS Enabled: NO')

    $Convert = Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1'
    $o = Join-Path $dir 'junit-historical.xml'
    $p = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $dir 'out.txt') -RedirectStandardError (Join-Path $dir 'err.txt') -ArgumentList (
        "-NoProfile -ExecutionPolicy Bypass -File `"$Convert`" -LogsDir `"$dir`" -RunDate 20261222 -OutputFile `"$o`" -ResultsDir `"$dir`"")
    $null = $p.Handle; $p.WaitForExit()
    $out = "$(Get-Content -LiteralPath (Join-Path $dir 'out.txt') -Raw)"; $err = ("$(Get-Content -LiteralPath (Join-Path $dir 'err.txt') -Raw)" -replace '\s+', ' ')
    Expect ($p.ExitCode -eq 1 -and -not $err.Trim()) "converter exit $($p.ExitCode) (expected 1: TC-V-002 failed), stderr: $err"
    if (Test-Path -LiteralPath $o) {
        $xml = [xml](Get-Content -LiteralPath $o -Raw)
        $view = @(@($xml.testsuites.testsuite) | Sort-Object { [string]$_.name } | ForEach-Object { $s = $_
            '{0}:{1}' -f $s.name, (@($s.SelectNodes('testcase') | ForEach-Object {
                $id = if ([string]$_.name -match '^(TC-[A-Z0-9-]+)') { $Matches[1] } elseif ([string]$_.name -match '(\((overall|no recognized result)\))$') { $Matches[1] } else { [string]$_.name }
                '{0}={1}' -f $id, $(if ($_.SelectSingleNode('error')) { 'error' } elseif ($_.SelectSingleNode('failure')) { 'failure' } elseif ($_.SelectSingleNode('skipped')) { 'skipped' } else { 'pass' }) }) -join ',') }) -join ' / '
        $want = 'fx_noresult:(no recognized result)=error / fx_summary:(overall)=pass / fx_verdicts:TC-V-001=pass,TC-V-002=failure,TC-V-003=skipped'
        Expect ($view -ceq $want) "suites:`n             got  $view`n             want $want"
        $meta = @(@($xml.testsuites.testsuite) | Sort-Object { [string]$_.name } | ForEach-Object { $s = $_
            '{0}:{1}' -f $s.name, (@($s.properties.property | Where-Object { [string]$_.name -match '^(observed_|execution_started$)' } | ForEach-Object { '{0}={1}' -f $_.name, $_.value }) -join ',') }) -join ' / '
        $wantMeta = 'fx_noresult:execution_started=2026-12-22T10:03:00' +
                    ' / fx_summary:execution_started=2026-12-22T10:02:00' +
                    " / fx_verdicts:execution_started=2026-12-22T10:01:00,observed_driver_version=1.2,observed_build_configuration=Debug,observed_driver_image_sha256=$sha,observed_adapters=8086:125B"
        Expect ($meta -ceq $wantMeta) "observed metadata:`n             got  $meta`n             want $wantMeta"
        $nr = @($xml.SelectNodes("//testcase[contains(@name,'fx_noresult')]/error"))
        Expect ($nr.Count -eq 1 -and [string]$nr[0].message -match 'fx_noresult\.exe_20261222_100300\.log') "the no-result entry does not name its log: $(@($nr | ForEach-Object { $_.message }) -join ' | ')"
    } else { Expect $false "no JUnit; stdout: $out stderr: $err" }
    # The capture is kept for analysis and named as a diagnostic log, never deleted or silently dropped.
    Expect ((Test-Path -LiteralPath $cap) -and (Test-Path -LiteralPath "$cap.capture.json")) 'the DbgView capture or its metadata was removed'
    Expect ($out -match '(?i)diagnostic' -and $out -match 'dbgview_fx_cap\.exe_20261222_100500\.log') "the console does not name the DbgView capture as a diagnostic log: $out"
}

# TC-REPORT-12 (#592 F5; design 6.3, 6.4, 9.3; #530 AC2/AC3, #531 AC2/AC3 record part, #566 connectivity record): the
# executor's advisory records. A diagnostic record (DbgView, Driver Verifier) and a connectivity record (a reference to a
# #562 network recovery record) are shown in every view and change nothing: no testcase, no count, no outcome, no evidence
# problem - not even when malformed (named apart as an advisory problem). A connectivity record never copies a verdict.
Invoke-Case 'TC-REPORT-12' 'diagnostic and connectivity records are visible in every view and never a testcase, a count, an outcome or an evidence problem' {
    $p = Invoke-Producer 'advisory' @'
$r = New-AvbTestReport -Program 'fixture_advisory'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-ADV-001'; Complete-AvbReportCase $r -Verdict PASS
Start-AvbReportCase $r -Tc 'TC-ADV-002'; Complete-AvbReportCase $r -Verdict FAIL -Reason 'mismatch'
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    Expect ($p.ExitCode -eq 1) "producer exit code $($p.ExitCode), expected 1"
    $run = New-AvbTestReport -Program 'fixture_advisory' -JournalPath $p.Journal -Origin executor
    Write-AvbObservation $run 'process' ([ordered]@{ exitCode = $p.ExitCode; state = 'EXITED'; treeEnded = $true; budgetExceeded = $false })   # as the runner records it
    $plain = Join-Path (Split-Path $p.Journal) 'plain.jsonl'; Copy-Item -LiteralPath $p.Journal -Destination $plain
    Write-AvbDiagnosticRecord $run -Tool DBGVIEW -Requested $true -Available $true -Started $true -State INCOMPLETE -Reason 'capture process ended early' -File 'logs\dbgview_x.log'
    Write-AvbDiagnosticRecord $run -Tool DRIVER_VERIFIER -Requested $true -Available $false -Started $false -State UNAVAILABLE -Reason 'verifier query not permitted'
    Write-AvbConnectivityReference $run -RecordPath 'logs\hil-netrec\incident-1.json' -RecordSha256 ('AB' * 32) -RecordId 'incident-1'
    # Malformed advisory records, written past the writers: named as advisory problems, never as evidence problems.
    Write-AvbObservation $run 'diagnostic' ([ordered]@{ tool = 'DBGVIEW'; state = 'CAPTURED' })
    Write-AvbObservation $run 'connectivity' ([ordered]@{ reference = [ordered]@{ path = 'logs\hil-netrec\incident-2.json' }; verdict = 'RECOVERED' })
    $base = Get-AvbInvocationReport -Entry 'fixture_advisory' -JournalPath $plain -ProcessId $p.ProcessId -RunnerProcessId $PID
    $adv = Get-AvbInvocationReport -Entry 'fixture_advisory' -JournalPath $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID
    $tcs = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class)" }) -join ',' }
    Expect ((& $tcs $adv) -ceq (& $tcs $base) -and (& $tcs $adv) -ceq 'TC-ADV-001 #1=pass,TC-ADV-002 #1=failure') "testcases: $(& $tcs $adv) (without advisory records: $(& $tcs $base))"
    $cnt = { param($i) $c = Get-AvbReportCounts -Invocations @($i); "$($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)" }
    Expect ((& $cnt $adv) -ceq (& $cnt $base)) "counts $(& $cnt $adv), without advisory records $(& $cnt $base)"
    Expect ($adv.Outcome -ceq $base.Outcome -and $adv.Outcome -ceq 'FAILED' -and $adv.EvidenceComplete -and (@($adv.Problems) -join ';') -ceq (@($base.Problems) -join ';')) "outcome $($adv.Outcome) complete $($adv.EvidenceComplete) problems $(@($adv.Problems) -join '; ')"
    $dg = @($adv.Diagnostics | ForEach-Object { "$($_.tool)|$($_.requested)|$($_.available)|$($_.started)|$($_.state)|$($_.reason)|$($_.file)" }) -join ' / '
    Expect ($dg -ceq 'DBGVIEW|True|True|True|INCOMPLETE|capture process ended early|logs\dbgview_x.log / DRIVER_VERIFIER|True|False|False|UNAVAILABLE|verifier query not permitted|') "diagnostics: $dg"
    $cn = @($adv.Connectivity | ForEach-Object { "$($_.path)|$($_.sha256)|$($_.id)" }) -join ' / '
    Expect ($cn -ceq "logs\hil-netrec\incident-1.json|$('AB' * 32)|incident-1") "connectivity references: $cn"
    $ap = @($adv.AdvisoryProblems) -join ' / '
    Expect ($ap -match "diagnostic record .*state 'CAPTURED'" -and $ap -match 'connectivity record .*copies a verdict \(verdict\)') "advisory problems: $ap"
    # JUnit: the same testcases, the records as properties.
    $x = [xml](ConvertTo-AvbJUnitXml -Invocations @($adv) -Suite 'fx' -EvidenceClass 'local')
    $names = @($x.testsuites.testsuite.testcase | ForEach-Object { $_.name }) -join ','
    Expect ($names -ceq 'TC-ADV-001 #1,TC-ADV-002 #1') "JUnit testcases: $names"
    $pv = @{}; foreach ($q in @($x.testsuites.testsuite.testcase)[0].properties.property) { $pv[$q.name] = $q.value }
    Expect ($pv['diagnostics'] -ceq 'DBGVIEW=INCOMPLETE,DRIVER_VERIFIER=UNAVAILABLE' -and $pv['connectivity'] -ceq 'logs\hil-netrec\incident-1.json') "JUnit properties: diagnostics '$($pv['diagnostics'])' connectivity '$($pv['connectivity'])'"
    # The writers keep the contract: COMPLETE needs a started capture; INCOMPLETE and UNAVAILABLE need a reason; a connectivity
    # record has no field for a verdict.
    $threw = { param([scriptblock]$S) try { & $S; $false } catch { $true } }
    Expect (& $threw { Write-AvbDiagnosticRecord $run -Tool DBGVIEW -Requested $true -Available $true -Started $false -State COMPLETE }) 'COMPLETE without a started capture was written'
    Expect (& $threw { Write-AvbDiagnosticRecord $run -Tool DBGVIEW -Requested $true -Available $true -Started $true -State INCOMPLETE }) 'INCOMPLETE without a reason was written'
    $cp = @((Get-Command Write-AvbConnectivityReference).Parameters.Keys | Where-Object { $_ -match '(?i)verdict|result|outcome|state|conclusion' })
    Expect ($cp.Count -eq 0) "the connectivity writer takes a verdict-like parameter: $($cp -join ',')"
}

# TC-REPORT-13 (#592 finalization; #533 AC2 counterpart in the canonical report; operator decision 2026-12-24: option B):
# an unmigrated program that prints no verdict line the runner recognises (design class P4) is one skipped testcase
# '(no recognized result)' carrying its exit code - visible in every view, no coverage credit, no changed outcome. The
# console is the one observed on hardware: device_open_test, Debug, revision ddc0a94, 2026-12-24 07:32 (results document
# logs/RunTests_Debug_20261224_073218/results-HardwareUnit-Debug-073220.json: record PASSED, report SKIPPED, 0 testcases).
# A non-zero exit without verdict lines stays the '(process)' failure alone; a program with verdict lines gets no such case.
Invoke-Case 'TC-REPORT-13' 'a program without a recognised verdict line is one skipped "(no recognized result)" testcase with its exit code; outcomes unchanged' {
    $dir = Join-Path $Tmp 'tc13'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $console = @('========================================', 'INTEL AVB FILTER DEVICE OPEN TEST', '========================================', '',
                 'Attempting to open device: \\.\IntelAvbFilter', '', '? SUCCESS: Device opened!', '   Handle: 0x00000000000000D0', '',
                 'Testing basic IOCTL communication...', '? Device responds to IOCTLs (invalid function expected)', '',
                 '========================================', 'DEVICE ACCESS WORKING - Driver Ready!', '========================================')
    $mk = { param([string]$Name, [int]$Exit, [string[]]$Lines)
        $journal = Join-Path $dir "$Name.journal.jsonl"
        $er = New-AvbTestReport -Program "$Name.exe" -JournalPath $journal -Origin 'executor'
        Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = $Name; planned = @() })
        Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = $Exit; treeEnded = $null; budgetExceeded = $false })
        Get-AvbInvocationReport -Entry $Name -JournalPath $journal -ProcessId 0 -ConsoleLines $Lines }
    $tcs = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class):$($_.Verdict)" }) -join ',' }
    $cnt = { param($i) $c = Get-AvbReportCounts -Invocations @($i); "$($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)" }
    $i0 = & $mk 'fx_p4_exit0' 0 $console
    Expect ("$($i0.Model)|$($i0.Outcome)|$($i0.EvidenceComplete)|$(@($i0.Problems) -join ';')" -ceq 'LEGACY_TEXT|SKIPPED|True|') "exit 0: model/outcome/complete/problems $($i0.Model)|$($i0.Outcome)|$($i0.EvidenceComplete)|$(@($i0.Problems) -join ';')"
    Expect ((& $tcs $i0) -ceq '(no recognized result)=skipped:NO_RESULT') "exit 0 testcases: '$(& $tcs $i0)'"
    Expect ((& $cnt $i0) -ceq '1/0/0/1/0') "exit 0 counts tests/failures/errors/skipped/passed $(& $cnt $i0), expected 1/0/0/1/0"
    $t0 = @(Get-AvbReportTestcases -Invocations @($i0))
    if ($t0.Count -eq 1) {
        Expect ("$($t0[0].Properties['exitCode'])" -ceq '0' -and $t0[0].Message -match 'no verdict line' -and $t0[0].Message -match 'exit code 0') "exit 0: exitCode property '$($t0[0].Properties['exitCode'])', message '$($t0[0].Message)'"
    }
    $x = [xml](ConvertTo-AvbJUnitXml -Invocations @($i0) -Suite 'fx' -EvidenceClass 'local')
    $s = @($x.testsuites.testsuite)[0]
    Expect (('{0}/{1}/{2}/{3}' -f $s.tests, $s.failures, $s.errors, $s.skipped) -ceq '1/0/0/1') "JUnit tests/failures/errors/skipped $('{0}/{1}/{2}/{3}' -f $s.tests, $s.failures, $s.errors, $s.skipped)"
    $sk = $s.SelectSingleNode('testcase[skipped]')
    Expect ($null -ne $sk -and $sk.GetAttribute('name') -match '\(no recognized result\)') 'JUnit has no skipped "(no recognized result)" testcase'
    $i2 = & $mk 'fx_p4_exit2' 2 $console
    Expect ((& $tcs $i2) -ceq '(no recognized result)=skipped:NO_RESULT' -and $i2.Outcome -ceq 'SKIPPED') "exit 2: outcome $($i2.Outcome) testcases '$(& $tcs $i2)'"
    $i1 = & $mk 'fx_p4_exit1' 1 $console
    Expect ((& $tcs $i1) -ceq '(process)=failure:FAIL' -and $i1.Outcome -ceq 'FAILED') "exit 1: outcome $($i1.Outcome) testcases '$(& $tcs $i1)', expected the (process) failure alone"
    $iv = & $mk 'fx_p4_verdict' 0 @('  [PASS] TC-P4-001: ok')
    Expect ((& $tcs $iv) -ceq 'TC-P4-001 #1=pass:PASS') "with a verdict line: testcases '$(& $tcs $iv)'"
}

# TC-REPORT-14 (#592 F8 findings 3 and 4, operator approval 2026-12-24): the converter's JUnit, as the runner publishes it,
# keeps each Registry entry apart and carries the testcase properties of the canonical report. One testsuite per
# invocation, named by its log name plus the entry's arguments (two modes of one program never merge); each report
# testcase carries its properties (reportModel, testIssue, ...) AFTER its result element, so <testcase ...><failure stays
# adjacent for the existing readers. Synthetic fixture (no hardware observation).
Invoke-Case 'TC-REPORT-14' 'converter JUnit: one testsuite per Registry entry (log name + arguments), report testcase properties after the result element' {
    $dir = Join-Path $Tmp 'tc14'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $map = @{ 'TC-MODE-001' = 990201 }
    $mk = { param([string]$Entry, [string]$Ts, [string[]]$Lines, [int]$Exit)
        $journal = Join-Path $dir "fx_mode.journal_$Ts.jsonl"; $log = Join-Path $dir "fx_mode.exe_$Ts.log"
        Set-Content -LiteralPath $log -Value $Lines -Encoding UTF8
        $er = New-AvbTestReport -Program 'fx_mode.exe' -JournalPath $journal -Origin 'executor'
        Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = $Entry; planned = @() })
        Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = $Exit; treeEnded = $true; budgetExceeded = $false })
        $inv = Get-AvbInvocationReport -Entry $Entry -JournalPath $journal -ProcessId 0 -ConsoleLines $Lines -TestCaseIssues $map
        $rec = [ordered]@{ name = 'fx_mode.exe'; entry = $Entry; suite = 'HardwareUnit'; configuration = 'Debug'; verdict = $(if ($Exit) { 'FAILED' } else { 'PASSED' })
                           status = $(if ($Exit) { 'FAILED' } else { 'PASSED' }); executed = $true; check = $false; exitCode = $Exit; logPath = $log; testcases = (Get-AvbTestcaseVerdicts -Lines $Lines) }
        return @{ Inv = $inv; Log = $log; Rec = $rec } }
    $a = & $mk 'fx_mode --a' '20261224_120001' @('  [PASS] TC-MODE-001: ok') 0
    $b = & $mk 'fx_mode --b' '20261224_120002' @('  [FAIL] TC-MODE-001: mismatch') 1
    $run = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE' -SourceRevision 'abc' -Configuration 'Debug' -Suite 'HardwareUnit' -RunnerHost 'fixture' -RunId 'tc14'
    $docPath = Join-Path $dir 'results-HardwareUnit-Debug-120000.json'
    Save-AvbJsonAtomic -Path $docPath -Value ([ordered]@{ schema = 'avb-runner-results/1'; suite = 'HardwareUnit'; configuration = 'Debug'; overall = 'FAILED'; exitCode = 1
                                                           records = @($a.Rec, $b.Rec); report = (ConvertTo-AvbReportSection -Run $run -Invocations @($a.Inv, $b.Inv) -Status 'COMPLETE') })
    $Convert = Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1'
    $out = Join-Path $dir 'junit-HardwareUnit-Debug-20261224.xml'
    $p = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $dir 'convert.txt') -RedirectStandardError (Join-Path $dir 'convert-err.txt') -ArgumentList (
        "-NoProfile -ExecutionPolicy Bypass -Command `"& '$Convert' -LogsDir '$dir' -RunDate 20261224 -OutputFile '$out' -Configuration Debug -SuiteName HardwareUnit -LogFiles @('$($a.Log)', '$($b.Log)') -ResultsJson '$docPath'; exit `$LASTEXITCODE`"")
    $null = $p.Handle; $p.WaitForExit()
    if (-not (Test-Path -LiteralPath $out)) { Expect $false "no JUnit written; stderr: $([string](Get-Content -LiteralPath (Join-Path $dir 'convert-err.txt') -Raw))"; return }
    $raw = [string](Get-Content -LiteralPath $out -Raw)
    $xml = [xml]$raw
    $names = @($xml.testsuites.testsuite | ForEach-Object { $_.name }) -join ' | '
    Expect ($names -ceq 'fx_mode --a | fx_mode --b') "testsuite names: '$names', expected 'fx_mode --a | fx_mode --b' (log name + entry arguments)"
    $prop = { param($tc, $n) @($tc.SelectNodes("properties/property[@name='$n']") | ForEach-Object { $_.GetAttribute('value') }) -join ',' }
    $got = @($xml.testsuites.testsuite | ForEach-Object { $s = $_; @($s.testcase) | ForEach-Object { '{0}/{1}={2}|{3}' -f $s.name, $_.name, (& $prop $_ 'testIssue'), (& $prop $_ 'reportModel') } }) -join ' ; '
    Expect ($got -ceq 'fx_mode --a/TC-MODE-001 #1=#990201|LEGACY_TEXT ; fx_mode --b/TC-MODE-001 #1=#990201|LEGACY_TEXT') "testcase properties: '$got'"
    Expect ($raw -match '<testcase name="TC-MODE-001 #1"[^>]*><failure') 'the failing testcase does not keep <failure> directly after its opening tag'
    $fb = $xml.SelectSingleNode("//testsuite[@name='fx_mode --b']/testcase")
    $order = if ($fb) { @($fb.ChildNodes | ForEach-Object { $_.LocalName }) -join ',' } else { '' }
    Expect ($order -ceq 'failure,properties') "child order of the failing testcase: '$order', expected 'failure,properties'"
    $attrs = { param($n) '{0}/{1}/{2}/{3}' -f $n.tests, $n.failures, $n.errors, $n.skipped }
    Expect ((& $attrs $xml.testsuites) -ceq '2/1/0/0') "JUnit totals $(& $attrs $xml.testsuites), expected 2/1/0/0"
}

# TC-REPORT-15 (#592 W2, operator decision 2026-12-26 option A; F8 finding 2): a failed driver health check after a test
# ([#328-SENTINEL], TC-INFRA-HEALTH-001) is an executor 'health' record in the journal of the test it followed. The report
# shows it as one error testcase of that invocation - counted, nonpassing, never a functional failure - and the test's own
# verdicts and outcome stay unchanged. The converter's JUnit keeps the runner record's <failure> (TEST-SENTINEL-004) and
# does not count the failure a second time. Synthetic fixture (no hardware observation).
Invoke-Case 'TC-REPORT-15' 'a failed driver health check is an error testcase of the test it followed: counted once, the test''s verdicts unchanged' {
    $dir = Join-Path $Tmp 'tc15'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $ts = '20261226_120001'; $lines = @('  [PASS] TC-HC-001: ok')
    $journal = Join-Path $dir "fx_hc.journal_$ts.jsonl"; $log = Join-Path $dir "fx_hc.exe_$ts.log"
    Set-Content -LiteralPath $log -Value $lines -Encoding UTF8
    $er = New-AvbTestReport -Program 'fx_hc.exe' -JournalPath $journal -Origin 'executor'
    Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = 'fx_hc'; planned = @() })
    Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = 0; treeEnded = $true; budgetExceeded = $false })
    $plain = Get-AvbInvocationReport -Entry 'fx_hc' -JournalPath $journal -ProcessId 0 -ConsoleLines $lines
    $msg = '[#328-SENTINEL] driver health check FAILED after fx_hc.exe (drv=unknown sha=unknown)'
    $hlog = Join-Path $dir "TC-INFRA-HEALTH.exe_20261226_120002.log"
    Set-Content -LiteralPath $hlog -Value @("[INFRA_FAILURE] TC-INFRA-HEALTH-001: $msg") -Encoding UTF8
    Write-AvbObservation -Report $er -Kind 'health' -Fields ([ordered]@{ state = 'FAILED'; check = 'TC-INFRA-HEALTH-001'; afterTest = 'fx_hc.exe'; reason = $msg; log = $hlog })
    $inv = Get-AvbInvocationReport -Entry 'fx_hc' -JournalPath $journal -ProcessId 0 -ConsoleLines $lines
    $tcs = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class)" }) -join ',' }
    $cnt = { param($i) $c = Get-AvbReportCounts -Invocations @($i); "$($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)" }
    Expect ((& $tcs $plain) -ceq 'TC-HC-001 #1=pass') "testcases without the health record: $(& $tcs $plain)"
    Expect ((& $tcs $inv) -ceq 'TC-HC-001 #1=pass,TC-INFRA-HEALTH-001 (after fx_hc)=error') "testcases: $(& $tcs $inv), expected the pass and one health error"
    Expect ((& $cnt $inv) -ceq '2/0/1/0/1') "counts $(& $cnt $inv), expected 2/0/1/0/1"
    Expect ($inv.Outcome -ceq 'PASSED' -and $inv.Outcome -ceq $plain.Outcome) "outcome $($inv.Outcome) (without the health record: $($plain.Outcome)): the test's own outcome must stay PASSED"
    Expect (@($inv.Problems).Count -eq 0 -and $inv.EvidenceComplete) "evidence problems: $(@($inv.Problems) -join '; ')"
    $h = @($inv.Health)
    Expect ($h.Count -eq 1 -and $h[0].state -ceq 'FAILED' -and $h[0].check -ceq 'TC-INFRA-HEALTH-001' -and $h[0].afterTest -ceq 'fx_hc.exe') "Health: $(ConvertTo-Json @($h) -Compress -Depth 4)"
    $ht = @(Get-AvbReportTestcases -Invocations @($inv) | Where-Object { $_.Name -like 'TC-INFRA-HEALTH-001*' })
    Expect ($ht.Count -eq 1 -and $ht[0].Verdict -ceq 'INFRA_FAILURE' -and $ht[0].Message -ceq $msg) "health testcase: $(ConvertTo-Json @($ht) -Compress -Depth 4)"
    $lx = [xml](ConvertTo-AvbJUnitXml -Invocations @($inv) -Suite 'fx' -EvidenceClass 'local')
    $le = $lx.SelectSingleNode("//testcase[@name='TC-INFRA-HEALTH-001 (after fx_hc)']/error")
    Expect ($null -ne $le -and $null -eq $lx.SelectSingleNode('//failure')) 'report JUnit: the health check is not one <error> (and no <failure>)'
    # The converter, as the runner publishes it: the runner record's log stays the one <failure> of the health check.
    $recT = [ordered]@{ name = 'fx_hc.exe'; entry = 'fx_hc'; suite = 'HardwareUnit'; configuration = 'Debug'; verdict = 'PASSED'; status = 'PASSED'; executed = $true; check = $false
                        exitCode = 0; logPath = $log; testcases = (Get-AvbTestcaseVerdicts -Lines $lines) }
    $recH = [ordered]@{ name = 'fx_hc.exe[INFRA-HEALTH]'; suite = 'HardwareUnit'; configuration = 'Debug'; verdict = 'FAILED'; status = 'FAILED(INFRA)'; executed = $false; check = $true
                        exitCode = -2; logPath = $hlog }
    $run = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE' -SourceRevision 'abc' -Configuration 'Debug' -Suite 'HardwareUnit' -RunnerHost 'fixture' -RunId 'tc15'
    $docPath = Join-Path $dir 'results-HardwareUnit-Debug-120000.json'
    Save-AvbJsonAtomic -Path $docPath -Value ([ordered]@{ schema = 'avb-runner-results/1'; suite = 'HardwareUnit'; configuration = 'Debug'; overall = 'FAILED'; exitCode = 1
                                                           records = @($recT, $recH); report = (ConvertTo-AvbReportSection -Run $run -Invocations @($inv) -Status 'COMPLETE') })
    $Convert = Join-Path $RepoRoot 'tools\test\Convert-Logs-To-JUnit.ps1'
    $out = Join-Path $dir 'junit-HardwareUnit-Debug-20261226.xml'
    $p = Start-Process powershell.exe -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $dir 'convert.txt') -RedirectStandardError (Join-Path $dir 'convert-err.txt') -ArgumentList (
        "-NoProfile -ExecutionPolicy Bypass -Command `"& '$Convert' -LogsDir '$dir' -RunDate 20261226 -OutputFile '$out' -Configuration Debug -SuiteName HardwareUnit -LogFiles @('$log', '$hlog') -ResultsJson '$docPath'; exit `$LASTEXITCODE`"")
    $null = $p.Handle; $p.WaitForExit()
    if (-not (Test-Path -LiteralPath $out)) { Expect $false "no JUnit written; stderr: $([string](Get-Content -LiteralPath (Join-Path $dir 'convert-err.txt') -Raw))"; return }
    $xml = [xml](Get-Content -LiteralPath $out -Raw)
    $got = @($xml.testsuites.testsuite | ForEach-Object { $s = $_; @($s.testcase) | ForEach-Object { '{0}/{1}={2}' -f $s.name, $_.name, $(if ($_.SelectSingleNode('failure')) { 'failure' } elseif ($_.SelectSingleNode('error')) { 'error' } elseif ($_.SelectSingleNode('skipped')) { 'skipped' } else { 'pass' }) } }) -join ' ; '
    Expect ($got -cmatch '^fx_hc/TC-HC-001 #1=pass ; TC-INFRA-HEALTH/[^;]*=failure$') "converter testcases: '$got', expected the pass and the runner record's one failure"
    $attrs = { param($n) '{0}/{1}/{2}/{3}' -f $n.tests, $n.failures, $n.errors, $n.skipped }
    Expect ((& $attrs $xml.testsuites) -ceq '2/1/0/0') "converter JUnit totals $(& $attrs $xml.testsuites), expected 2/1/0/0 (the health check counted once)"
}

# TC-ISOLATION-IF-01 (#587 interface part, temporarily a #588 case: operator decisions D1/D3 and F6 = B, 2026-12-24;
# design 6.3, 6.4, 8): the 'posttest' record of the baseline component (#581). One entry per predicate with id, applicable,
# required YES/NO/UNKNOWN, state HEALTHY/UNHEALTHY/NOT_VERIFIED, observed and source; an unsupported feature is
# applicable false with the capability as its source. The collector keeps it per invocation for the #543 evaluator and it
# changes nothing functional: no testcase, no count, no outcome, no evidence problem. A malformed or foreign-origin record is
# a baseline problem, named apart. Fixture values are synthetic (no hardware observation); the producer is WP3 (#593).
Invoke-Case 'TC-ISOLATION-IF-01' 'posttest record: typed writer, validated predicates, collected per invocation, never a functional result' {
    $p = Invoke-Producer 'posttest' @'
$r = New-AvbTestReport -Program 'fixture_posttest'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-PT-001'; Complete-AvbReportCase $r -Verdict PASS
Start-AvbReportCase $r -Tc 'TC-PT-002'; Complete-AvbReportCase $r -Verdict FAIL -Reason 'mismatch'
Write-AvbReportCleanup $r -Outcome FAILED -Required YES -Detail 'schedule still set'
exit (Complete-AvbTestReport $r)
'@
    $run = New-AvbTestReport -Program 'fixture_posttest' -JournalPath $p.Journal -Origin executor
    Write-AvbObservation $run 'process' ([ordered]@{ exitCode = $p.ExitCode; state = 'EXITED'; treeEnded = $true; budgetExceeded = $false })
    $plain = Join-Path (Split-Path $p.Journal) 'plain.jsonl'; Copy-Item -LiteralPath $p.Journal -Destination $plain
    $bl = New-AvbTestReport -Program 'fixture_posttest' -JournalPath $p.Journal -Origin baseline
    Write-AvbBaselinePredicates $bl -Kind posttest -Predicates @(
        [ordered]@{ id = 'B4-TAS'; applicable = $true; required = 'YES'; state = 'UNHEALTHY'; observed = 'hw_mode=TSN'; source = 'TAS_QUERY_HW' }
        [ordered]@{ id = 'B6-FP'; applicable = $false; required = 'NO'; state = 'NOT_VERIFIED'; observed = $null; source = 'capability 0x1533 lacks FP' })
    # Written past the writer: a state outside the set, and a posttest of the executor instead of the baseline component.
    Write-AvbObservation $bl 'posttest' ([ordered]@{ predicates = @([ordered]@{ id = 'B4-TAS'; applicable = $true; required = 'YES'; state = 'BROKEN'; observed = 'x'; source = 'y' }) })
    Write-AvbObservation $run 'posttest' ([ordered]@{ predicates = @([ordered]@{ id = 'B1-LINK'; applicable = $true; required = 'YES'; state = 'HEALTHY'; observed = 'Up'; source = 'Get-NetAdapter' }) })
    $base = Get-AvbInvocationReport -Entry 'fixture_posttest' -JournalPath $plain -ProcessId $p.ProcessId -RunnerProcessId $PID
    $inv = Get-AvbInvocationReport -Entry 'fixture_posttest' -JournalPath $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID
    $tcs = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class)" }) -join ',' }
    $cnt = { param($i) $c = Get-AvbReportCounts -Invocations @($i); "$($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)" }
    Expect ((& $tcs $inv) -ceq (& $tcs $base) -and (& $tcs $inv) -ceq 'TC-PT-001 #1=pass,TC-PT-002 #1=failure') "testcases: $(& $tcs $inv) (without baseline records: $(& $tcs $base))"
    Expect ((& $cnt $inv) -ceq (& $cnt $base)) "counts $(& $cnt $inv), without baseline records $(& $cnt $base)"
    Expect ($inv.Outcome -ceq $base.Outcome -and $inv.EvidenceComplete -eq $base.EvidenceComplete -and (@($inv.Problems) -join ';') -ceq (@($base.Problems) -join ';')) "outcome $($inv.Outcome) complete $($inv.EvidenceComplete) problems $(@($inv.Problems) -join '; ')"
    Expect ((@($inv.Cleanup | ForEach-Object { $_.outcome }) -join ',') -ceq 'FAILED') "the test's own cleanup is not kept beside the posttest: $(@($inv.Cleanup | ForEach-Object { $_.outcome }) -join ',')"
    $b = if ($inv.PSObject.Properties['Baseline']) { $inv.Baseline } else { $null }
    Expect ($null -ne $b) 'the invocation report has no Baseline section'
    if ($b) {
        $pt = @($b.Posttest | ForEach-Object { @($_.predicates | ForEach-Object { "$($_.id)|$($_.applicable)|$($_.required)|$($_.state)|$($_.observed)|$($_.source)" }) -join ';' }) -join ' / '
        Expect ($pt -ceq 'B4-TAS|True|YES|UNHEALTHY|hw_mode=TSN|TAS_QUERY_HW;B6-FP|False|NO|NOT_VERIFIED||capability 0x1533 lacks FP') "posttest records collected: $pt"
        $bp = @($b.Problems) -join ' / '
        Expect ($bp -match "posttest record \d+: predicate 'B4-TAS' state 'BROKEN'" -and $bp -match "posttest record \d+: origin 'executor', expected baseline") "baseline problems: $bp"
    }
    $threw = { param([scriptblock]$S) try { & $S; $false } catch { $true } }
    $ok = [ordered]@{ id = 'B4-TAS'; applicable = $true; required = 'YES'; state = 'HEALTHY'; observed = 'hw_mode=OFF'; source = 'TAS_QUERY_HW' }
    $with = { param($k, $v) $c = [ordered]@{}; foreach ($n in $ok.Keys) { $c[$n] = $ok[$n] }; $c[$k] = $v; $c }
    Expect (& $threw { Write-AvbBaselinePredicates $bl -Kind posttest -Predicates @((& $with 'state' 'BROKEN')) }) 'a state outside HEALTHY/UNHEALTHY/NOT_VERIFIED was written'
    Expect (& $threw { Write-AvbBaselinePredicates $bl -Kind posttest -Predicates @((& $with 'required' 'MAYBE')) }) 'a required value outside YES/NO/UNKNOWN was written'
    Expect (& $threw { Write-AvbBaselinePredicates $bl -Kind posttest -Predicates @((& $with 'id' '')) }) 'a predicate without id was written'
    Expect (& $threw { Write-AvbBaselinePredicates $bl -Kind posttest -Predicates @((& $with 'applicable' $false) | ForEach-Object { $_.source = $null; $_ }) }) 'applicable false without its capability evidence was written'
    Expect (& $threw { Write-AvbBaselinePredicates $bl -Kind posttest -Predicates @() }) 'a posttest without predicates was written'
    Expect (& $threw { Write-AvbBaselinePredicates $run -Kind posttest -Predicates @($ok) }) 'the executor wrote a posttest (only the baseline component may)'
}

# TC-ISOLATION-IF-02 (#587 interface part, temporarily a #588 case; design 6.3, 7.5): the 'recovery-decision' record of the
# baseline component: NOT_REQUIRED, REQUIRED or NOT_POSSIBLE, each with its reason (design 6.3 "; reason"). Collected per
# invocation, never a functional result; malformed or foreign-origin records are baseline problems. Synthetic values.
Invoke-Case 'TC-ISOLATION-IF-02' 'recovery-decision record: typed writer, decision with reason, collected per invocation, never a functional result' {
    $p = Invoke-Producer 'recdecision' @'
$r = New-AvbTestReport -Program 'fixture_recdecision'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-RD-001'; Complete-AvbReportCase $r -Verdict PASS
Write-AvbReportCleanup $r -Outcome FAILED -Required YES -Detail 'schedule still set'
exit (Complete-AvbTestReport $r)
'@
    $run = New-AvbTestReport -Program 'fixture_recdecision' -JournalPath $p.Journal -Origin executor
    Write-AvbObservation $run 'process' ([ordered]@{ exitCode = $p.ExitCode; state = 'EXITED'; treeEnded = $true; budgetExceeded = $false })
    $plain = Join-Path (Split-Path $p.Journal) 'plain.jsonl'; Copy-Item -LiteralPath $p.Journal -Destination $plain
    $bl = New-AvbTestReport -Program 'fixture_recdecision' -JournalPath $p.Journal -Origin baseline
    Write-AvbRecoveryDecision $bl -Decision REQUIRED -Reason 'B4-TAS UNHEALTHY in posttest'
    Write-AvbRecoveryDecision $bl -Decision NOT_POSSIBLE -Reason 'no supported reset for 0x15BB'
    Write-AvbObservation $bl 'recovery-decision' ([ordered]@{ decision = 'MAYBE'; reason = 'x' })
    Write-AvbObservation $bl 'recovery-decision' ([ordered]@{ decision = 'REQUIRED' })
    Write-AvbObservation $run 'recovery-decision' ([ordered]@{ decision = 'NOT_REQUIRED'; reason = 'posttest healthy' })
    $base = Get-AvbInvocationReport -Entry 'fixture_recdecision' -JournalPath $plain -ProcessId $p.ProcessId -RunnerProcessId $PID
    $inv = Get-AvbInvocationReport -Entry 'fixture_recdecision' -JournalPath $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID
    $tcs = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class)" }) -join ',' }
    $cnt = { param($i) $c = Get-AvbReportCounts -Invocations @($i); "$($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)" }
    Expect ((& $tcs $inv) -ceq (& $tcs $base) -and (& $tcs $inv) -ceq 'TC-RD-001 #1=pass' -and (& $cnt $inv) -ceq (& $cnt $base)) "testcases $(& $tcs $inv) counts $(& $cnt $inv) (without: $(& $tcs $base) $(& $cnt $base))"
    Expect ($inv.Outcome -ceq $base.Outcome -and $inv.Outcome -ceq 'PASSED' -and $inv.EvidenceComplete -and (@($inv.Problems) -join ';') -ceq (@($base.Problems) -join ';')) "outcome $($inv.Outcome) complete $($inv.EvidenceComplete) problems $(@($inv.Problems) -join '; ')"
    $b = $inv.Baseline
    $dc = @($b.Decisions | ForEach-Object { "$($_.decision)|$($_.reason)" }) -join ' / '
    Expect ($dc -ceq 'REQUIRED|B4-TAS UNHEALTHY in posttest / NOT_POSSIBLE|no supported reset for 0x15BB') "decisions collected: $dc"
    $bp = @($b.Problems) -join ' / '
    Expect ($bp -match "recovery-decision record \d+: decision 'MAYBE'" -and $bp -match "recovery-decision record \d+: decision 'REQUIRED' without a reason" -and
            $bp -match "recovery-decision record \d+: origin 'executor', expected baseline") "baseline problems: $bp"
    $threw = { param([scriptblock]$S) try { & $S; $false } catch { $true } }
    Expect (& $threw { Write-AvbRecoveryDecision $bl -Decision MAYBE -Reason 'x' }) 'a decision outside NOT_REQUIRED/REQUIRED/NOT_POSSIBLE was written'
    Expect (& $threw { Write-AvbRecoveryDecision $bl -Decision NOT_REQUIRED -Reason '' }) 'a decision without a reason was written'
    Expect (& $threw { Write-AvbRecoveryDecision $run -Decision NOT_REQUIRED -Reason 'posttest healthy' }) 'the executor wrote a recovery decision'
}

# TC-ISOLATION-IF-03 (#587 interface part, temporarily a #588 case; design 6.3, 7.5): the 'recovery-attempt' record: action,
# native result (ok and the return code), settled, duration. The return code is recorded, but only the second read
# (baseline-final) counts: the collector derives no recovery success from an attempt (TC-ISOLATION-03 "no inferred recovery
# success"). Never a functional result; malformed or foreign-origin records are baseline problems. Synthetic values.
Invoke-Case 'TC-ISOLATION-IF-03' 'recovery-attempt record: action, native result, settled and duration kept as written; no success inferred; never a functional result' {
    $p = Invoke-Producer 'recattempt' @'
$r = New-AvbTestReport -Program 'fixture_recattempt'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-RA-001'; Complete-AvbReportCase $r -Verdict FAIL -Reason 'mismatch'
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    $run = New-AvbTestReport -Program 'fixture_recattempt' -JournalPath $p.Journal -Origin executor
    Write-AvbObservation $run 'process' ([ordered]@{ exitCode = $p.ExitCode; state = 'EXITED'; treeEnded = $true; budgetExceeded = $false })
    $plain = Join-Path (Split-Path $p.Journal) 'plain.jsonl'; Copy-Item -LiteralPath $p.Journal -Destination $plain
    $bl = New-AvbTestReport -Program 'fixture_recattempt' -JournalPath $p.Journal -Origin baseline
    Write-AvbRecoveryAttempt $bl -Action ADAPTER_RESET -Ok $true -NativeResult '0x00000000' -Settled $false -DurationMs 30000
    Write-AvbRecoveryAttempt $bl -Action ADAPTER_RESET -Ok $false -NativeResult 'Win32 1168' -Settled $true -DurationMs 812
    Write-AvbObservation $bl 'recovery-attempt' ([ordered]@{ action = ''; ok = $true; nativeResult = '0'; settled = $true; durationMs = 5 })
    Write-AvbObservation $bl 'recovery-attempt' ([ordered]@{ action = 'ADAPTER_RESET'; ok = 'yes'; nativeResult = '0'; settled = $true; durationMs = 5 })
    Write-AvbObservation $bl 'recovery-attempt' ([ordered]@{ action = 'ADAPTER_RESET'; ok = $true; settled = $true; durationMs = 5 })
    Write-AvbObservation $run 'recovery-attempt' ([ordered]@{ action = 'ADAPTER_RESET'; ok = $true; nativeResult = '0'; settled = $true; durationMs = 5 })
    $base = Get-AvbInvocationReport -Entry 'fixture_recattempt' -JournalPath $plain -ProcessId $p.ProcessId -RunnerProcessId $PID
    $inv = Get-AvbInvocationReport -Entry 'fixture_recattempt' -JournalPath $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID
    $tcs = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class)" }) -join ',' }
    $cnt = { param($i) $c = Get-AvbReportCounts -Invocations @($i); "$($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)" }
    Expect ((& $tcs $inv) -ceq (& $tcs $base) -and (& $tcs $inv) -ceq 'TC-RA-001 #1=failure' -and (& $cnt $inv) -ceq (& $cnt $base)) "testcases $(& $tcs $inv) counts $(& $cnt $inv) (without: $(& $tcs $base) $(& $cnt $base))"
    Expect ($inv.Outcome -ceq $base.Outcome -and $inv.Outcome -ceq 'FAILED' -and $inv.EvidenceComplete -and (@($inv.Problems) -join ';') -ceq (@($base.Problems) -join ';')) "outcome $($inv.Outcome) complete $($inv.EvidenceComplete) problems $(@($inv.Problems) -join '; ')"
    $b = $inv.Baseline
    $at = @($b.Attempts | ForEach-Object { "$($_.action)|$($_.ok)|$($_.nativeResult)|$($_.settled)|$($_.durationMs)" }) -join ' / '
    Expect ($at -ceq 'ADAPTER_RESET|True|0x00000000|False|30000 / ADAPTER_RESET|False|Win32 1168|True|812') "attempts collected: $at"
    $derived = @($b.Attempts | ForEach-Object { @($_.PSObject.Properties.Name | Where-Object { $_ -notin 'seq', 'action', 'ok', 'nativeResult', 'settled', 'durationMs' }) })
    Expect ($derived.Count -eq 0) "the collector adds fields to an attempt (a derived success?): $($derived -join ',')"
    $bp = @($b.Problems) -join ' / '
    Expect ($bp -match "recovery-attempt record \d+: no action" -and $bp -match "recovery-attempt record \d+: ok 'yes' is not true or false" -and
            $bp -match "recovery-attempt record \d+: no native result" -and $bp -match "recovery-attempt record \d+: origin 'executor', expected baseline") "baseline problems: $bp"
    $threw = { param([scriptblock]$S) try { & $S; $false } catch { $true } }
    Expect (& $threw { Write-AvbRecoveryAttempt $bl -Action '' -Ok $true -NativeResult '0' -Settled $true -DurationMs 1 }) 'an attempt without an action was written'
    Expect (& $threw { Write-AvbRecoveryAttempt $bl -Action ADAPTER_RESET -Ok $true -NativeResult '' -Settled $true -DurationMs 1 }) 'an attempt without its native result was written'
    Expect (& $threw { Write-AvbRecoveryAttempt $bl -Action ADAPTER_RESET -Ok $true -NativeResult '0' -Settled $true -DurationMs -1 }) 'an attempt with a negative duration was written'
    Expect (& $threw { Write-AvbRecoveryAttempt $run -Action ADAPTER_RESET -Ok $true -NativeResult '0' -Settled $true -DurationMs 1 }) 'the executor wrote a recovery attempt'
}

# TC-CLEANUP-IF-01 (#586 interface part, temporarily a #588 case; design 6.3, 6.5, 8): the 'baseline-final' record and the
# aggregation input of the #543 evaluator. The results document carries, per invocation, the test's own cleanup, the
# posttest, the repair records and the final predicates side by side - an unhealthy posttest repaired to a healthy final
# state keeps the original cleanup FAILED visible (TC-CLEANUP-01). The reporting subsystem computes no gate result
# (TC-CLEANUP-05: no gate implementation outside the evaluator, WP3 #593) and the functional result stays unchanged.
Invoke-Case 'TC-CLEANUP-IF-01' 'baseline-final record: collected beside the original cleanup and posttest, carried by the results document, no gate computed, functional result unchanged' {
    $p = Invoke-Producer 'final' @'
$r = New-AvbTestReport -Program 'fixture_final'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-BF-001'; Complete-AvbReportCase $r -Verdict PASS
Write-AvbReportCleanup $r -Outcome FAILED -Required YES -Detail 'schedule still set'
exit (Complete-AvbTestReport $r)
'@
    $run = New-AvbTestReport -Program 'fixture_final' -JournalPath $p.Journal -Origin executor
    Write-AvbObservation $run 'process' ([ordered]@{ exitCode = $p.ExitCode; state = 'EXITED'; treeEnded = $true; budgetExceeded = $false })
    $plain = Join-Path (Split-Path $p.Journal) 'plain.jsonl'; Copy-Item -LiteralPath $p.Journal -Destination $plain
    $bl = New-AvbTestReport -Program 'fixture_final' -JournalPath $p.Journal -Origin baseline
    $pred = { param($st, $obs) [ordered]@{ id = 'B4-TAS'; applicable = $true; required = 'YES'; state = $st; observed = $obs; source = 'TAS_QUERY_HW' } }
    Write-AvbBaselinePredicates $bl -Kind posttest -Predicates @((& $pred 'UNHEALTHY' 'hw_mode=TSN'))
    Write-AvbRecoveryDecision $bl -Decision REQUIRED -Reason 'B4-TAS UNHEALTHY in posttest'
    Write-AvbRecoveryAttempt $bl -Action ADAPTER_RESET -Ok $true -NativeResult '0x00000000' -Settled $true -DurationMs 4200
    Write-AvbBaselinePredicates $bl -Kind baseline-final -Predicates @((& $pred 'HEALTHY' 'hw_mode=OFF'))
    Write-AvbObservation $bl 'baseline-final' ([ordered]@{ predicates = @() })
    Write-AvbObservation $run 'baseline-final' ([ordered]@{ predicates = @((& $pred 'HEALTHY' 'hw_mode=OFF')) })
    $base = Get-AvbInvocationReport -Entry 'fixture_final' -JournalPath $plain -ProcessId $p.ProcessId -RunnerProcessId $PID
    $inv = Get-AvbInvocationReport -Entry 'fixture_final' -JournalPath $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID
    $tcs = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class)" }) -join ',' }
    $cnt = { param($i) $c = Get-AvbReportCounts -Invocations @($i); "$($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)" }
    Expect ((& $tcs $inv) -ceq (& $tcs $base) -and (& $tcs $inv) -ceq 'TC-BF-001 #1=pass' -and (& $cnt $inv) -ceq (& $cnt $base)) "testcases $(& $tcs $inv) counts $(& $cnt $inv) (without: $(& $tcs $base) $(& $cnt $base))"
    Expect ($inv.Outcome -ceq 'PASSED' -and $base.Outcome -ceq 'PASSED' -and $inv.EvidenceComplete -and (@($inv.Problems) -join ';') -ceq (@($base.Problems) -join ';')) "outcome $($inv.Outcome) complete $($inv.EvidenceComplete) problems $(@($inv.Problems) -join '; ')"
    $bp = @($inv.Baseline.Problems) -join ' / '
    Expect ($bp -match "baseline-final record \d+: no predicate" -and $bp -match "baseline-final record \d+: origin 'executor', expected baseline") "baseline problems: $bp"
    $gateLike = @(@($inv.PSObject.Properties.Name) + @($inv.Baseline.PSObject.Properties.Name) | Where-Object { $_ -match '(?i)gate|verdict|result|outcome' -and $_ -cne 'Outcome' })
    Expect ($gateLike.Count -eq 0) "the reporting subsystem computes a gate-like result: $($gateLike -join ',')"
    # The evaluator's input: the results document as written, read back.
    $doc = Join-Path (Split-Path $p.Journal) 'results.json'
    $runP = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE' -SourceRevision 'abc' -Configuration 'Debug' -Suite 'HardwareUnit' -RunnerHost 'fixture' -RunId 'cif01'
    Save-AvbJsonAtomic -Path $doc -Value ([ordered]@{ schema = 'avb-runner-results/1'; report = (ConvertTo-AvbReportSection -Run $runP -Invocations @($inv) -Status 'COMPLETE') })
    $ri = @((Get-Content -LiteralPath $doc -Raw | ConvertFrom-Json).report.invocations)[0]
    $side = '{0} | pt {1} | dec {2} | att {3} | final {4}' -f (@($ri.Cleanup | ForEach-Object { "$($_.outcome)/$($_.required)" }) -join ','),
        (@($ri.Baseline.Posttest | ForEach-Object { @($_.predicates | ForEach-Object { "$($_.id)=$($_.state)" }) -join ';' }) -join ','),
        (@($ri.Baseline.Decisions | ForEach-Object { $_.decision }) -join ','), (@($ri.Baseline.Attempts | ForEach-Object { "$($_.action)/$($_.ok)/$($_.settled)" }) -join ','),
        (@($ri.Baseline.Final | ForEach-Object { @($_.predicates | ForEach-Object { "$($_.id)=$($_.state)/$($_.observed)" }) -join ';' }) -join ',')
    Expect ($side -ceq 'FAILED/YES | pt B4-TAS=UNHEALTHY | dec REQUIRED | att ADAPTER_RESET/True/True | final B4-TAS=HEALTHY/hw_mode=OFF') "results document, side by side: $side"
}

# TC-HIL-TRACE-IF-01 (#585 TC-HIL-TRACE-01 interface part, temporarily a #588 case; design 9.1, decision Q6): one executable
# with mixed TC-IDs of different TEST issues. Each case testcase carries exactly its own TEST issue from the Registry map
# (traceability.testCases, passed per invocation); a case not in the map, or mapped to null, is UNMAPPED with its reason.
# The requirement is not stored (it comes from the TEST issue's Verifies line, #443). The runner's own testcases carry no
# TEST issue. A caller that passes no map gets no attribution at all - never a guessed one. Synthetic issue numbers.
Invoke-Case 'TC-HIL-TRACE-IF-01' 'each testcase carries only its own TEST issue from the Registry map; unmapped cases are explicit; no requirement stored' {
    $p = Invoke-Producer 'trace' @'
$r = New-AvbTestReport -Program 'fixture_trace'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-TR-001'; Complete-AvbReportCase $r -Verdict PASS
Start-AvbReportCase $r -Tc 'TC-TR-002'; Complete-AvbReportCase $r -Verdict FAIL -Reason 'mismatch'
Start-AvbReportCase $r -Tc 'TC-TR-003'; Complete-AvbReportCase $r -Verdict PASS
Start-AvbReportCase $r -Tc 'TC-TR-004'; Complete-AvbReportCase $r -Verdict SKIP_UNSUPPORTED -Reason 'capability absent'
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    $run = New-AvbTestReport -Program 'fixture_trace' -JournalPath $p.Journal -Origin executor
    Write-AvbObservation $run 'process' ([ordered]@{ exitCode = $p.ExitCode; state = 'EXITED'; treeEnded = $true; budgetExceeded = $false })
    $map = @{ 'TC-TR-001' = 990101; 'TC-TR-002' = 990102; 'TC-TR-004' = $null; 'TC-TR-009' = 990109 }
    $inv = Get-AvbInvocationReport -Entry 'fixture_trace' -JournalPath $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID -TestCaseIssues $map
    $show = { param($i) @(Get-AvbReportTestcases -Invocations @($i) | ForEach-Object { "$($_.Name)=$($_.Class)|$($_.Properties['testIssue'])|$($_.Properties['testIssueReason'])" }) -join ' / ' }
    Expect ((& $show $inv) -ceq 'TC-TR-001 #1=pass|#990101| / TC-TR-002 #1=failure|#990102| / TC-TR-003 #1=pass|UNMAPPED|NOT_IN_REGISTRY / TC-TR-004 #1=skipped|UNMAPPED|NO_TEST_ISSUE') "testcases: $(& $show $inv)"
    $req = @(Get-AvbReportTestcases -Invocations @($inv) | ForEach-Object { @($_.Properties.Keys | Where-Object { $_ -match '(?i)require|verifies' }) })
    Expect ($req.Count -eq 0) "a requirement is stored with a testcase: $($req -join ',')"
    $plainInv = Get-AvbInvocationReport -Entry 'fixture_trace' -JournalPath $p.Journal -ProcessId $p.ProcessId -RunnerProcessId $PID
    $none = @(Get-AvbReportTestcases -Invocations @($plainInv) | Where-Object { $_.Properties.Contains('testIssue') -or $_.Properties.Contains('testIssueReason') })
    Expect ($none.Count -eq 0) "without a map $($none.Count) testcases carry a TEST issue attribution"
    $x = [xml](ConvertTo-AvbJUnitXml -Invocations @($inv) -Suite 'fx' -EvidenceClass 'local')
    $jp = @($x.testsuites.testsuite.testcase | ForEach-Object { $tc = $_; "$($tc.name)=$(@($tc.properties.property | Where-Object { $_.name -eq 'testIssue' } | ForEach-Object { $_.value }) -join '')" }) -join ','
    Expect ($jp -ceq 'TC-TR-001 #1=#990101,TC-TR-002 #1=#990102,TC-TR-003 #1=UNMAPPED,TC-TR-004 #1=UNMAPPED') "JUnit testIssue properties: $jp"
    # The same attribution from the results document read back (the converter's -ResultsJson path): the map is then JSON data.
    $docT = Join-Path (Split-Path $p.Journal) 'results-trace.json'
    $runT = Get-AvbRunProvenance -EvidenceClass 'local' -Scope 'HARDWARE' -SourceRevision 'abc' -Configuration 'Debug' -Suite 'HardwareUnit' -RunnerHost 'fixture' -RunId 'tr01'
    Save-AvbJsonAtomic -Path $docT -Value ([ordered]@{ schema = 'avb-runner-results/1'; report = (ConvertTo-AvbReportSection -Run $runT -Invocations @($inv) -Status 'COMPLETE') })
    $back = @((Get-Content -LiteralPath $docT -Raw | ConvertFrom-Json).report.invocations)
    $rt = try { & $show $back[0] } catch { "exception: $($_.Exception.Message)" }
    Expect ($rt -ceq (& $show $inv)) "read back from the results document: $rt"
    # The runner's own testcases are no cases: a program without a verdict line, and a killed one, carry no TEST issue.
    $dir = Join-Path $Tmp 'trace-own'; New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $j2 = Join-Path $dir 'p4.jsonl'; $er = New-AvbTestReport -Program 'fx_p4.exe' -JournalPath $j2 -Origin 'executor'
    Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = 'fx_p4'; planned = @() })
    Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'TIMEOUT'; exitCode = $null; treeEnded = $true; budgetExceeded = $true })
    $own = Get-AvbInvocationReport -Entry 'fx_p4' -JournalPath $j2 -ProcessId 0 -ConsoleLines @('no verdict here') -TestCaseIssues $map
    $ownShow = @(Get-AvbReportTestcases -Invocations @($own) | ForEach-Object { "$($_.Name)|$($_.Properties['testIssue'])" }) -join ' / '
    Expect ($ownShow -match '\(process\)\|' -and $ownShow -notmatch '\|(#|UNMAPPED)') "the runner's own testcases: $ownShow"
}

# TC-HIL-TRACE-IF-03 (#585 TC-HIL-TRACE-03 interface part, temporarily a #588 case; design 9.1): ineligible evidence never
# yields FINAL. Beside TC-REPORT-09 (missing CI legs, duplicates, revision and exit contradictions, wrong upstream attempt,
# unrelated documents): a driver mismatch, manual (local) CI and HIL documents, a stale HIL document of an earlier upstream
# run, a HIL leg of another revision, interrupted and in-progress HIL legs, a missing HIL leg. Each names its defect.
# Characterization of Join-AvbRunEvidence/Compare-AvbRunProvenance (no new behaviour). Synthetic documents.
Invoke-Case 'TC-HIL-TRACE-IF-03' 'ineligible CI/HIL evidence (driver, manual, stale, revision, interrupted, missing) is named and never FINAL' {
    . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
    $policy = Get-AvbAdapterTypesDigest -Registry (Read-AvbTestRegistry).Registry
    $S = 'E' * 64; $D = 'D' * 64; $rev = 'f' * 40; $rev2 = 'e' * 40
    $doc = { param([string]$Kind, [string]$Cfg, [string]$Suite, [string]$Os = '', [string]$Overall = 'PASSED', $Exit = 0, [string]$Status = 'COMPLETE',
                   [string]$Class = 'ci', [string]$Rev = $rev, [string]$UpRun = '777', [string]$Installed = $S)
        $r = if ($Kind -eq 'CI') {
            Get-AvbRunProvenance -EvidenceClass $Class -Scope 'HARDWARE_INDEPENDENT' -SourceRevision $Rev -Configuration $Cfg -Suite $Suite -RunnerHost 'gh' -AdapterTypes $policy -RunId '777/2' `
                -GitHub ([ordered]@{ runId = '777'; runAttempt = '2'; workflow = 'ci'; job = $(if ($Suite -eq 'Unit') { 'unit-tests' } else { 'integration-tests' }); matrixOs = $Os })
        } else {
            Get-AvbRunProvenance -EvidenceClass $Class -Scope 'HARDWARE' -SourceRevision $Rev -Configuration $Cfg -Suite $Suite -RunnerHost 'hil' -AdapterTypes $policy -RunId '8800/1' `
                -GitHub ([ordered]@{ runId = '8800'; runAttempt = '1'; workflow = 'hil'; job = 'hil' }) -Upstream ([ordered]@{ runId = $UpRun; runAttempt = '2' }) -StagedDriverSha256 $S -InstalledDriverSha256 $Installed
        }
        [ordered]@{ schema = 'avb-runner-results/1'; suite = $Suite; configuration = $Cfg; overall = $Overall; exitCode = $Exit; executedCount = 3
                    cleanupCounts = [ordered]@{ SUCCESS = 0; FAILED = 0; NOT_VERIFIED = 0; NOT_ATTEMPTED = 0; NOT_REQUIRED = 0 }
                    report = [ordered]@{ reportModel = 'avb-test-report/1'; reportStatus = $Status; run = $r } } | ConvertTo-Json -Depth 20 | ConvertFrom-Json }
    $legs = { param([string]$Kind, [hashtable]$Change = @{})
        , @(@(foreach ($cf in 'Debug', 'Release') {
            if ($Kind -eq 'CI') { foreach ($su in 'Unit', 'Integration') { foreach ($os in 'windows-latest', 'windows-2022') { $k = "$cf $su $os"
                if ($Change.ContainsKey($k)) { & $Change[$k] $cf $su $os } else { ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os) -Source "ci/$k.json" } } } }
            else { foreach ($su in 'HardwareUnit', 'HardwareIntegration') { $k = "$cf $su"
                if ($Change.ContainsKey($k)) { & $Change[$k] $cf $su } else { ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su) -Source "hil/$k.json" } } }
        }) | Where-Object { $_ }) }
    $jn = { param($Ci, $Hil) $x = Join-AvbRunEvidence -Ci $Ci -Hil $Hil -RequiredCiSuites 'Unit', 'Integration' -RequiredCiMatrix 'windows-latest', 'windows-2022' -Upstream @{ runId = '777'; runAttempt = '2'; revision = $rev }
        "$($x.Status)|$(@($x.Reasons) -join ',')" }
    $ok = & $jn (& $legs 'CI') (& $legs 'HIL')
    Expect ($ok -ceq 'FINAL|') "baseline of this case is not FINAL: $ok"
    $hilAt = { param([string]$Key, [scriptblock]$Make) & $jn (& $legs 'CI') (& $legs 'HIL' @{ $Key = $Make }) }
    $cases = [ordered]@{
        'driver mismatch'        = @((& $hilAt 'Release HardwareUnit' { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -Installed $D) -Source 'd.json' }),
                                     "^INELIGIBLE\|.*Release HardwareUnit: installed driver $D is not the staged $S")
        'manual HIL document'    = @((& $hilAt 'Debug HardwareIntegration' { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -Class 'local') -Source 'm.json' }),
                                     '^INELIGIBLE\|.*Debug HardwareIntegration: HIL leg is local evidence')
        'stale HIL document'     = @((& $hilAt 'Debug HardwareUnit' { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -UpRun '776') -Source 's.json' }),
                                     '^INELIGIBLE\|.*Debug HardwareUnit: upstream run 777/776')
        'HIL of another revision' = @((& $hilAt 'Release HardwareIntegration' { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -Rev $rev2) -Source 'r.json' }),
                                     "^INELIGIBLE\|.*Release HardwareIntegration: sourceRevision $rev/$rev2")
        'interrupted HIL leg'    = @((& $hilAt 'Debug HardwareUnit' { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -Overall 'INTERRUPTED' -Exit 1 -Status 'INTERRUPTED') -Source 'i.json' }),
                                     '^(INCOMPLETE|NOT_PASSING)\|.*HIL Debug HardwareUnit report INTERRUPTED')
        'in-progress HIL leg'    = @((& $hilAt 'Release HardwareUnit' { param($cf, $su) ConvertTo-AvbEvidenceLeg -Document (& $doc 'HIL' $cf $su -Overall 'IN_PROGRESS' -Exit $null -Status 'IN_PROGRESS') -Source 'p.json' }),
                                     '^(INCOMPLETE|NOT_PASSING|INELIGIBLE)\|.*HIL Release HardwareUnit (report IN_PROGRESS|exit code missing)')
        'missing HIL leg'        = @((& $hilAt 'Release HardwareIntegration' { param($cf, $su) $null }), '^INCOMPLETE\|.*Release: HIL HardwareIntegration missing')
        'manual CI document'     = @((& $jn (& $legs 'CI' @{ 'Debug Unit windows-latest' = { param($cf, $su, $os) ConvertTo-AvbEvidenceLeg -Document (& $doc 'CI' $cf $su $os -Class 'local') -Source 'mc.json' } }) (& $legs 'HIL')),
                                     '^(INELIGIBLE|INCOMPLETE)\|.*(CI leg is local evidence|Debug: CI Unit windows-latest missing)')
    }
    foreach ($k in $cases.Keys) { Expect ($cases[$k][0] -match $cases[$k][1] -and $cases[$k][0] -notmatch '^FINAL') "${k}: $($cases[$k][0])`n             want /$($cases[$k][1])/" }
}

# TC-HIL-POLICY-01 (#444 AC1, AC2; design 9.2; operator decision D1 2026-12-23: temporarily a #588 case).
Invoke-Case 'TC-HIL-POLICY-01' 'per-adapter view: every physical adapter with family, identity, capabilities, configuration and its own verdicts; nothing assigned by guess; no priority read' {
    $p = Invoke-Producer 'policy01' @'
$a0 = New-AvbReportAdapter -Index 0 -VendorId 0x8086 -DeviceId 0x125B -Capabilities 0x1C3 -NetLuid 0x00060080060000A0
$a1 = New-AvbReportAdapter -Index 1 -VendorId 0x8086 -DeviceId 0x125B -Capabilities 0x1C3 -NetLuid 0x00060080060000A1
$b0 = New-AvbReportAdapter -Index 2 -VendorId 0x8086 -DeviceId 0x1533 -Capabilities 0x41 -NetLuid 0x00060080060000B0
$a2 = New-AvbReportAdapter -Index 3 -VendorId 0x8086 -DeviceId 0x125B -Capabilities 0x1C3 -NetLuid 0x00060080060000A2
$r = New-AvbTestReport -Program 'fixture_policy01'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-P-001' -Adapter $a0; Complete-AvbReportCase $r -Verdict PASS
Start-AvbReportCase $r -Tc 'TC-P-001' -Adapter $a1; Complete-AvbReportCase $r -Verdict FAIL -Reason 'mismatch'
Start-AvbReportCase $r -Tc 'TC-P-002' -Adapter $b0; Complete-AvbReportCase $r -Verdict SKIP_UNSUPPORTED -Reason 'capability absent'
Start-AvbReportCase $r -Tc 'TC-P-003'; Complete-AvbReportCase $r -Verdict PASS
Start-AvbReportCase $r -Tc 'TC-P-004' -Adapter $a2; Complete-AvbReportCase $r -Verdict PASS
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    $iA0 = 'PCI\VEN_8086&DEV_125B\A0'; $iA1 = 'PCI\VEN_8086&DEV_125B\A1'; $iB0 = 'PCI\VEN_8086&DEV_1533\B0'
    $iA2 = 'PCI\VEN_8086&DEV_125B\A2'; $iA2b = 'PCI\VEN_8086&DEV_125B\A2B'; $iC0 = 'PCI\VEN_8086&DEV_15F3\C0'
    $map = @{ '0x00060080060000A0' = @($iA0); '0x00060080060000A1' = @($iA1); '0x00060080060000B0' = @($iB0); '0x00060080060000A2' = @($iA2, $iA2b) }
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId -AdapterInstances $map
    Expect $j.Complete "evidence not complete: $($j.Problems -join '; ')"
    $pnp = { param([string]$Inst) [pscustomobject]@{ InstanceId = $Inst; Did = ''; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = $Inst } }
    $ck = { param([int]$I, [string]$Did, [string]$Luid, [uint32]$Caps, [string]$Inst) [pscustomobject]@{ Index = $I; Did = $Did; Luid = $Luid; Capabilities = $Caps; InstanceId = $Inst } }
    $hw = ConvertTo-AvbHardwareObservation -Phase 'start' -State @{ Ok = $true; Error = ''; ClockOk = $true; ClockError = ''; InstancesByLuid = $map
        Adapters = @((& $pnp $iA0), (& $pnp $iA1), (& $pnp $iB0), (& $pnp $iA2), (& $pnp $iA2b), (& $pnp $iC0))
        Clock = @((& $ck 0 '0x125B' '0x00060080060000A0' 0x1C3 $iA0), (& $ck 1 '0x125B' '0x00060080060000A1' 0x1C3 $iA1), (& $ck 2 '0x1533' '0x00060080060000B0' 0x41 $iB0), (& $ck 3 '0x125B' '0x00060080060000A2' 0x1C3 '')) }
    . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
    $policy = Get-AvbAdapterTypes -Registry (Read-AvbTestRegistry).Registry
    $v = ConvertTo-AvbAdapterView -Invocations @([pscustomobject]@{ Entry = 'fixture_policy01'; Cases = $j.Cases }) -Hardware $hw -Policy $policy -Configuration 'Debug'
    # One row per entry of the hardware observation, in its order and with its identity words: driver entries (by index),
    # then the PnP adapters no driver entry claims.  Two adapters of one family stay apart by their instance.
    $rows = @($v.adapters | ForEach-Object { '{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}' -f $_.instance, $_.did, $_.family, $_.capabilities, $_.identity, $_.identityReason, $_.configuration, (@($_.testcases | ForEach-Object { "$($_.tc) #$($_.repeat)=$($_.verdict)" }) -join ',') }) -join ' / '
    $want = "$iA0|0x125B|I226|0x000001C3|VERIFIED||Debug|TC-P-001 #1=PASS" +
            " / $iA1|0x125B|I226|0x000001C3|VERIFIED||Debug|TC-P-001 #1=FAIL" +
            " / $iB0|0x1533|I210|0x00000041|VERIFIED||Debug|TC-P-002 #1=SKIP_UNSUPPORTED" +
            " / |0x125B|I226|0x000001C3|UNRESOLVED|AMBIGUOUS ($iA2, $iA2b)|Debug|" +
            " / $iA2|0x125B|I226||UNRESOLVED|AMBIGUOUS_CANDIDATE (0x00060080060000A2)|Debug|" +
            " / $iA2b|0x125B|I226||UNRESOLVED|AMBIGUOUS_CANDIDATE (0x00060080060000A2)|Debug|" +
            " / $iC0|0x15F3|UNKNOWN||UNRESOLVED|NOT_ENUMERATED|Debug|"
    Expect ($rows -ceq $want) "adapters:`n             got  $rows`n             want $want"
    $un = @($v.unattributed | ForEach-Object { "$($_.tc) #$($_.repeat)=$($_.verdict) ($($_.reason))" }) -join ' / '
    $wantUn = "TC-P-003 #1=PASS (NO_ADAPTER) / TC-P-004 #1=PASS (AMBIGUOUS ($iA2, $iA2b))"
    Expect ($un -ceq $wantUn) "unattributed:`n             got  $un`n             want $wantUn"
    # AC2: the view reads no priority and judges nothing; the test's own verdicts stay as reported.
    $keys = @($v.Keys) + @(@($v.adapters) | ForEach-Object { @($_.Keys) }) | Select-Object -Unique
    Expect (@($keys | Where-Object { $_ -match '(?i)priority|failureMakesCiRed|verdict$|coverage|overall' }).Count -eq 0) "the view carries a judging or priority key: $($keys -join ',')"
}

# TC-HIL-POLICY-02 (#444 AC6 reporting part, AC1 third bullet; design 9.2; operator decision D1 2026-12-23: a #588 case).
Invoke-Case 'TC-HIL-POLICY-02' 'family coverage: every declared family verified, failed or not verified; a pass credits only a verified adapter, a failure is never hidden; nothing judged by priority' {
    $p = Invoke-Producer 'policy02' @'
$x = @{}
foreach ($d in @(@('a0', 0, 0x125B, 0x00060080060000A0), @('b0', 1, 0x1533, 0x00060080060000B0), @('b1', 2, 0x1533, 0x00060080060000B1),
                 @('d0', 3, 0x153A, 0x00060080060000D0), @('e0', 4, 0x15B7, 0x00060080060000E0), @('f0', 5, 0x1521, 0))) {
    $x[$d[0]] = New-AvbReportAdapter -Index $d[1] -VendorId 0x8086 -DeviceId $d[2] -Capabilities 0x1 -NetLuid $d[3] }
$r = New-AvbTestReport -Program 'fixture_policy02'
Write-AvbReportInit $r -Outcome SUCCESS
foreach ($c in @(@('TC-F-001', 'a0', 'PASS'), @('TC-F-002', 'b0', 'PASS'), @('TC-F-002', 'b1', 'FAIL'), @('TC-F-003', 'd0', 'SKIP_UNSUPPORTED'),
                 @('TC-F-004', 'e0', 'PASS'), @('TC-F-005', 'f0', 'PASS'))) {
    Start-AvbReportCase $r -Tc $c[0] -Adapter $x[$c[1]]; Complete-AvbReportCase $r -Verdict $c[2] -Reason $(if ($c[2] -ne 'PASS') { 'fixture' } else { $null }) }
Start-AvbReportCase $r -Tc 'TC-F-009'; Complete-AvbReportCase $r -Verdict FAIL -Reason 'shared'
Write-AvbReportCleanup $r -Outcome SUCCESS -Required YES
exit (Complete-AvbTestReport $r)
'@
    # Synthetic instances. b1's NET_LUID is not in the map (NOT_FOUND), f0 has none (NO_LUID); C0 (I225, no declared type)
    # is a PnP adapter no driver entry claims.
    $inst = @{ a0 = 'PCI\VEN_8086&DEV_125B\A0'; b0 = 'PCI\VEN_8086&DEV_1533\B0'; d0 = 'PCI\VEN_8086&DEV_153A\D0'; e0 = 'PCI\VEN_8086&DEV_15B7\E0'; c0 = 'PCI\VEN_8086&DEV_15F3\C0' }
    $map = @{ '0x00060080060000A0' = @($inst.a0); '0x00060080060000B0' = @($inst.b0); '0x00060080060000D0' = @($inst.d0); '0x00060080060000E0' = @($inst.e0) }
    $j = Read-AvbTestJournal -Path $p.Journal -ProcessId $p.ProcessId -AdapterInstances $map
    Expect $j.Complete "evidence not complete: $($j.Problems -join '; ')"
    $pnp = { param([string]$I) [pscustomobject]@{ InstanceId = $I; Did = ''; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = $I } }
    $ck = { param([int]$I, [string]$Did, [string]$Luid, [string]$Inst) [pscustomobject]@{ Index = $I; Did = $Did; Luid = $Luid; Capabilities = [uint32]1; InstanceId = $Inst } }
    $hw = ConvertTo-AvbHardwareObservation -Phase 'start' -State @{ Ok = $true; Error = ''; ClockOk = $true; ClockError = ''; InstancesByLuid = $map
        Adapters = @(foreach ($k in 'a0', 'b0', 'd0', 'e0', 'c0') { & $pnp $inst[$k] })
        Clock = @((& $ck 0 '0x125B' '0x00060080060000A0' $inst.a0), (& $ck 1 '0x1533' '0x00060080060000B0' $inst.b0), (& $ck 2 '0x1533' '0x00060080060000B1' ''),
                  (& $ck 3 '0x153A' '0x00060080060000D0' $inst.d0), (& $ck 4 '0x15B7' '0x00060080060000E0' $inst.e0), (& $ck 5 '0x1521' '' '')) }
    . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
    $policy = Get-AvbAdapterTypes -Registry (Read-AvbTestRegistry).Registry
    $v = ConvertTo-AvbAdapterView -Invocations @([pscustomobject]@{ Entry = 'fixture_policy02'; Cases = $j.Cases }) -Hardware $hw -Policy $policy -Configuration 'Release'
    $cov = ConvertTo-AvbFamilyCoverage -View $v -Policy $policy
    Expect ($cov.kind -ceq 'family-coverage' -and $cov.configuration -ceq 'Release') "header: $($cov.kind) / $($cov.configuration)"
    # Declared families in Registry order, then families seen but not declared. Columns: state | reason | adapters seen |
    # adapters with VERIFIED identity | attributed pass/fail/skip | unattributed pass/fail/skip (DID known, instance not).
    $got = @($cov.families | ForEach-Object { '{0}|{1}|{2}|{3}|{4}|{5}/{6}/{7}|{8}/{9}/{10}' -f $_.family, $_.state, $_.reason, $_.adapters, $_.verifiedAdapters,
              $_.attributed.passed, $_.attributed.failed, $_.attributed.skipped, $_.unattributed.passed, $_.unattributed.failed, $_.unattributed.skipped }) -join ' / '
    $want = 'I226|VERIFIED||1|1|1/0/0|0/0/0 / I210|FAILED||2|1|1/0/0|0/1/0 / I350|NOT_VERIFIED|NO_ATTRIBUTED_PASS|1|0|0/0/0|1/0/0' +
            ' / E610|NOT_VERIFIED|NOT_PRESENT|0|0|0/0/0|0/0/0 / I217|NOT_VERIFIED|NO_ATTRIBUTED_PASS|1|1|0/0/1|0/0/0 / I219|VERIFIED||1|1|1/0/0|0/0/0' +
            ' / UNKNOWN|NOT_VERIFIED|NO_ATTRIBUTED_PASS|1|0|0/0/0|0/0/0'
    Expect ($got -ceq $want) "families:`n             got  $got`n             want $want"
    # A result of no adapter belongs to no family; it stays in the view's unattributed list.
    Expect (@($v.unattributed | Where-Object { $_.tc -eq 'TC-F-009' -and $_.reason -eq 'NO_ADAPTER' -and $_.verdict -eq 'FAIL' }).Count -eq 1) 'the failure without an adapter is not listed as unattributed NO_ADAPTER'
    # AC2: no priority class is read or reported.
    $keys = @($cov.Keys) + @(@($cov.families) | ForEach-Object { @($_.Keys) }) | Select-Object -Unique
    Expect (@($keys | Where-Object { $_ -match '(?i)priority|failureMakesCiRed|gate|blocking' }).Count -eq 0) "the coverage carries a priority or gate key: $($keys -join ',')"
    # The results document's hardware section (the runner writes it): both observations and both views of the session start.
    # Without a resolvable adapterTypes policy the views are absent with their reason, never silently empty.
    $inv = @([pscustomobject]@{ Entry = 'fixture_policy02'; Cases = $j.Cases })
    $hs = ConvertTo-AvbHardwareSection -Start $hw -End $hw -Invocations $inv -Policy $policy -Configuration 'Release'
    $states = @($hs.familyCoverage.families | ForEach-Object { "$($_.family)=$($_.state)" }) -join ','
    Expect ($states -ceq 'I226=VERIFIED,I210=FAILED,I350=NOT_VERIFIED,E610=NOT_VERIFIED,I217=NOT_VERIFIED,I219=VERIFIED,UNKNOWN=NOT_VERIFIED' -and @($hs.adapterView.adapters).Count -eq 7 -and
            $null -eq $hs.viewError -and $hs.sessionStart.phase -ceq 'start' -and $hs.adapterView.configuration -ceq 'Release') "section: states $states, rows $(@($hs.adapterView.adapters).Count), viewError '$($hs.viewError)'"
    foreach ($nv in @(@{ Policy = $null; PolicyError = 'include\intel_pci_ids.h not found'; Want = 'adapterTypes policy not resolved: include\intel_pci_ids.h not found' },
                      @{ Policy = [pscustomobject]@{ Present = $false; Types = @(); Problems = @() }; PolicyError = ''; Want = 'the Registry declares no adapterTypes section' },
                      @{ Policy = [pscustomobject]@{ Present = $true; Types = @(); Problems = @('device symbol X undefined') }; PolicyError = ''; Want = 'adapterTypes policy not resolved: device symbol X undefined' })) {
        $hn = ConvertTo-AvbHardwareSection -Start $hw -End $null -Invocations $inv -Policy $nv.Policy -PolicyError $nv.PolicyError -Configuration 'Release'
        Expect ($null -eq $hn.adapterView -and $null -eq $hn.familyCoverage -and $hn.viewError -ceq $nv.Want -and $hn.sessionStart.phase -ceq 'start') "unresolved policy: viewError '$($hn.viewError)', want '$($nv.Want)'"
    }
    Expect ($null -eq (ConvertTo-AvbHardwareSection -Start $null -End $null -Invocations $inv -Policy $policy -Configuration 'Release')) 'a run without a hardware observation has a hardware section'
}

# TC-HIL-POLICY-05 (#444 AC6 first part, design 9.2; operator decision D1 2026-12-23: temporarily a #588 case).
Invoke-Case 'TC-HIL-POLICY-05' 'present hardware: every Intel adapter found, with driver identity and capabilities; identity only VERIFIED for one instance; nothing judged' {
    # The runner's observation (Get-AvbHilState): PnP adapters plus the driver's GET_ADAPTER_IDENTITY entries (NET_LUID, DID,
    # capabilities) mapped to PnP instances by NET_LUID.  A: one adapter verified, one whose NET_LUID names two instances,
    # one PnP adapter the driver does not enumerate (disabled).  B: the driver enumeration could not be read.
    $pnp = { param([string]$Inst, [string]$Admin, [string]$Fb) [pscustomobject]@{ InstanceId = $Inst; Did = ''; PnpStatus = 'OK'; Problem = 0; AdminStatus = $Admin; MediaStatus = 'Up'; FilterBound = $Fb; Name = "n-$Inst" } }
    $i1 = 'PCI\VEN_8086&DEV_125B&SUBSYS_00008086&REV_04\1'; $i2 = 'PCI\VEN_8086&DEV_1533&SUBSYS_00008086&REV_03\2'
    $i2b = 'PCI\VEN_8086&DEV_1533&SUBSYS_00008086&REV_03\2B'; $i3 = 'PCI\VEN_8086&DEV_15F3&SUBSYS_00008086&REV_03\3'
    $stA = @{ Ok = $true; Error = ''; ClockOk = $true; ClockError = ''
              Adapters = @((& $pnp $i1 'Up' 'True'), (& $pnp $i2 'Up' 'True'), (& $pnp $i2b 'Up' 'True'), (& $pnp $i3 'Down' 'True'))
              Clock = @([pscustomobject]@{ Index = 0; Did = '0x125B'; Luid = '0x0006008006000000'; Capabilities = [uint32]0xC3; InstanceId = $i1 },
                        [pscustomobject]@{ Index = 1; Did = '0x1533'; Luid = '0x0006008007000000'; Capabilities = [uint32]0x41; InstanceId = '' })
              InstancesByLuid = @{ '0x0006008006000000' = @($i1); '0x0006008007000000' = @($i2, $i2b) } }
    $a = ConvertTo-AvbHardwareObservation -State $stA -Phase 'start'
    $row = { param($x) '{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}' -f $x.luid, $x.did, $x.capabilities, $x.instance, $x.identity, $x.identityReason, $x.enumeratedByDriver, $x.adminStatus }
    $got = @($a.adapters | ForEach-Object { & $row $_ }) -join ' / '
    $want = "0x0006008006000000|0x125B|0x000000C3|$i1|VERIFIED||True|Up" +
            " / 0x0006008007000000|0x1533|0x00000041||UNRESOLVED|AMBIGUOUS ($i2, $i2b)|True|" +
            " / |0x1533||$i2|UNRESOLVED|AMBIGUOUS_CANDIDATE (0x0006008007000000)||Up" +
            " / |0x1533||$i2b|UNRESOLVED|AMBIGUOUS_CANDIDATE (0x0006008007000000)||Up" +
            " / |0x15F3||$i3|UNRESOLVED|NOT_ENUMERATED|False|Down"
    Expect ($got -ceq $want) "adapters:`n             got  $got`n             want $want"
    Expect ($a.kind -ceq 'hardware' -and $a.phase -ceq 'start' -and $a.driverEnumeration.ok -eq $true -and $a.observedUtc -match '^\d{4}-\d{2}-\d{2}T') "A: header kind/phase/driverEnumeration/observedUtc: $($a | ConvertTo-Json -Depth 2 -Compress)"
    Expect (-not ($a.Keys -contains 'verdict') -and -not ($a.Keys -contains 'coverage')) 'the hardware observation judges something (verdict/coverage key)'
    # B: driver enumeration not readable: the PnP adapters are still listed; no capability is invented.
    $stB = @{ Ok = $true; Error = ''; ClockOk = $false; ClockError = 'open \\.\IntelAvbFilter failed (Win32 2)'; Adapters = @((& $pnp $i1 'Up' 'Unknown')); Clock = @(); InstancesByLuid = @{} }
    $b = ConvertTo-AvbHardwareObservation -State $stB -Phase 'end'
    $gotB = @($b.adapters | ForEach-Object { & $row $_ }) -join ' / '
    Expect ($b.driverEnumeration.ok -eq $false -and $b.driverEnumeration.error -ceq 'open \\.\IntelAvbFilter failed (Win32 2)' -and $b.phase -ceq 'end') "B: driverEnumeration $($b.driverEnumeration | ConvertTo-Json -Compress)"
    Expect ($gotB -ceq "|0x125B||$i1|UNRESOLVED|ENUMERATION_NOT_OBSERVED||Up") "B adapters: got $gotB"
    # C: a driver entry without NET_LUID may be any unassigned PnP adapter: none of them is called NOT_ENUMERATED.
    $stC = @{ Ok = $true; Error = ''; ClockOk = $true; ClockError = ''; Adapters = @((& $pnp $i1 'Up' 'True'), (& $pnp $i3 'Up' 'True'))
              Clock = @([pscustomobject]@{ Index = 0; Did = '0x125B'; Luid = ''; Capabilities = [uint32]0xC3 }); InstancesByLuid = @{} }
    $gotC = @((ConvertTo-AvbHardwareObservation -State $stC -Phase 'start').adapters | ForEach-Object { & $row $_ }) -join ' / '
    $wantC = "|0x125B|0x000000C3||UNRESOLVED|NO_LUID|True|" +
             " / |0x125B||$i1|UNRESOLVED|NOT_ASSIGNED (1 driver entry without a PnP instance)||Up" +
             " / |0x15F3||$i3|UNRESOLVED|NOT_ASSIGNED (1 driver entry without a PnP instance)||Up"
    Expect ($gotC -ceq $wantC) "C adapters:`n             got  $gotC`n             want $wantC"
}

# TC-HIL-POLICY-06 (#444 AC6, design 6.3 'hardware' record; operator decision 2026-12-25: the observation is a record of each
# test's own journal, so it survives a run whose finalization is cancelled or fails). The executor writes the session-start
# observation into the journal of every invocation, dispatched or not. The collector keeps it per invocation as Hardware,
# from the journal alone (no results document), and it changes nothing: no testcase, no count, no outcome, no evidence
# problem. Synthetic observation (no hardware value).
Invoke-Case 'TC-HIL-POLICY-06' 'hardware observation in each test journal: kept per invocation from the journal alone, never a testcase, count, outcome or problem' {
    $dir = Join-Path $Tmp 'pol06'; New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $i1 = 'PCI\VEN_8086&DEV_125B&SUBSYS_00008086&REV_04\1'
    $hw = ConvertTo-AvbHardwareObservation -Phase 'start' -State @{ Ok = $true; Error = ''; ClockOk = $true; ClockError = ''; InstancesByLuid = @{ '0x0006008006000000' = @($i1) }
        Adapters = @([pscustomobject]@{ InstanceId = $i1; Did = ''; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = 'n1' })
        Clock = @([pscustomobject]@{ Index = 0; Did = '0x125B'; Luid = '0x0006008006000000'; Capabilities = [uint32]0x1FF; InstanceId = $i1 }) }
    $mk = { param([string]$Entry, [string]$Dispatch, [string[]]$Lines)
        $journal = Join-Path $dir "$Entry.journal.jsonl"
        $er = New-AvbTestReport -Program "$Entry.exe" -JournalPath $journal -Origin 'executor'
        if ($Dispatch -ceq 'STARTED') { Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = $Entry; planned = @() }) }
        else { Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'NOT_DISPATCHED'; entry = $Entry; disposition = 'COVERAGE_GAP'; reason = 'fixture gap' }) }
        Write-AvbObservation -Report $er -Kind 'hardware' -Fields $hw
        if ($Dispatch -ceq 'STARTED') { Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = 0; treeEnded = $true; budgetExceeded = $false }) }
        Get-AvbInvocationReport -Entry $Entry -JournalPath $journal -ProcessId 0 -ConsoleLines $Lines }
    $show = { param($i) @($i.Hardware | ForEach-Object { '{0}:{1}:{2}:{3}' -f $_.phase, @($_.adapters).Count, @($_.adapters)[0].did, @($_.adapters)[0].capabilities }) -join ',' }
    $a = & $mk 'fx_hw_run' 'STARTED' @('  [PASS] TC-HW6-001: ok')
    Expect ((& $show $a) -ceq 'start:1:0x125B:0x000001FF') "dispatched invocation: Hardware '$(& $show $a)', expected 'start:1:0x125B:0x000001FF'"
    Expect ("$($a.Outcome)|$($a.EvidenceComplete)|$(@($a.Problems) -join ';')" -ceq 'PASSED|True|') "dispatched: outcome/complete/problems $($a.Outcome)|$($a.EvidenceComplete)|$(@($a.Problems) -join ';')"
    $tcs = @(Get-AvbReportTestcases -Invocations @($a) | ForEach-Object { "$($_.Name)=$($_.Class)" }) -join ','
    $c = Get-AvbReportCounts -Invocations @($a)
    Expect ($tcs -ceq 'TC-HW6-001 #1=pass' -and ('{0}/{1}/{2}/{3}/{4}' -f $c.Tests, $c.Failures, $c.Errors, $c.Skipped, $c.Passed) -ceq '1/0/0/0/1') "testcases '$tcs', counts $($c.Tests)/$($c.Failures)/$($c.Errors)/$($c.Skipped)/$($c.Passed)"
    $g = & $mk 'fx_hw_gap' 'NOT_DISPATCHED' @()
    Expect ((& $show $g) -ceq 'start:1:0x125B:0x000001FF' -and $g.Outcome -ceq 'ERROR' -and $g.EvidenceComplete) "not dispatched: Hardware '$(& $show $g)', outcome $($g.Outcome), complete $($g.EvidenceComplete)"
    $plain = Join-Path $dir 'fx_hw_plain.journal.jsonl'; $er = New-AvbTestReport -Program 'fx_hw_plain.exe' -JournalPath $plain -Origin 'executor'
    Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = 'fx_hw_plain'; planned = @() })
    Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = 0; treeEnded = $true; budgetExceeded = $false })
    $p = Get-AvbInvocationReport -Entry 'fx_hw_plain' -JournalPath $plain -ProcessId 0 -ConsoleLines @('  [PASS] TC-HW6-003: ok')
    Expect (@($p.Hardware).Count -eq 0 -and $p.Outcome -ceq 'PASSED') "a journal without a hardware record: Hardware count $(@($p.Hardware).Count), outcome $($p.Outcome)"
    # The last test that started also gets the session-end observation (operator decision 2026-12-25): both are kept, in
    # order, and still change nothing.
    $lastJ = Join-Path $dir 'fx_hw_last.journal.jsonl'; $er = New-AvbTestReport -Program 'fx_hw_last.exe' -JournalPath $lastJ -Origin 'executor'
    Write-AvbObservation -Report $er -Kind 'dispatch' -Fields ([ordered]@{ state = 'STARTED'; entry = 'fx_hw_last'; planned = @() })
    Write-AvbObservation -Report $er -Kind 'hardware' -Fields $hw
    Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = 0; treeEnded = $true; budgetExceeded = $false })
    $hwEnd = [ordered]@{}; foreach ($k in $hw.Keys) { $hwEnd[$k] = $hw[$k] }; $hwEnd.phase = 'end'
    Write-AvbObservation -Report $er -Kind 'hardware' -Fields $hwEnd
    $l = Get-AvbInvocationReport -Entry 'fx_hw_last' -JournalPath $lastJ -ProcessId 0 -ConsoleLines @('  [PASS] TC-HW6-004: ok')
    Expect ((& $show $l) -ceq 'start:1:0x125B:0x000001FF,end:1:0x125B:0x000001FF' -and "$($l.Outcome)|$($l.EvidenceComplete)" -ceq 'PASSED|True') "last test: Hardware '$(& $show $l)', outcome $($l.Outcome), complete $($l.EvidenceComplete)"
}

} finally { Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "TEST-TEST-REPORT-001: failed cases: $($script:failed)"
exit ([int]($script:failed -gt 0))
