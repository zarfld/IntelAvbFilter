# AvbTestReport.ps1 - shared test reporting: journal writer for PowerShell tests and the collector (dot-source, no side effects)
#
# Design: 04-design/components/DES-C-TEST-011-ci-hil-reporting-lifecycle-cleanup-gate.md, section 6 (#578, #580)
#
# A test appends one JSON object per line to the file named by AVB_TEST_JOURNAL (schema avb-test-record/1). Console lines are
# display only. This component reports; it never changes hardware, a verdict or an exit code, and it evaluates no gate (#543).

$script:AvbRecordSchema = 'avb-test-record/1'

# --- Writer ---------------------------------------------------------------------------------------------------------------

function Write-AvbReportRecord {
    param($Report, [string]$Kind, [System.Collections.IDictionary]$Fields)
    if (-not $Report.Journal) { return }   # manual start: console only
    $Report.Seq++
    $rec = [ordered]@{ schema = $script:AvbRecordSchema; seq = $Report.Seq; utc = [DateTime]::UtcNow.ToString('o'); kind = $Kind
                       origin = [ordered]@{ type = $Report.Origin; pid = $PID }; program = $Report.Program }
    foreach ($k in $Fields.Keys) { $rec[$k] = $Fields[$k] }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($rec | ConvertTo-Json -Depth 8 -Compress) + "`n")
    $fs = New-Object System.IO.FileStream($Report.Journal, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush($true) } finally { $fs.Dispose() }
}

# Origin 'test' is the test itself. The runner opens the same journal as 'executor' or 'baseline' after the process has ended.
function New-AvbTestReport {
    param([Parameter(Mandatory = $true)][string]$Program, [string]$JournalPath = $env:AVB_TEST_JOURNAL,
          [ValidateSet('test', 'executor', 'baseline')][string]$Origin = 'test')
    return [pscustomobject]@{ Program = $Program; Journal = $JournalPath; Origin = $Origin; Seq = 0; Case = $null; Seen = @{}; Verdicts = @() }
}

function Write-AvbReportInit {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][ValidateSet('SUCCESS', 'FAILED')][string]$Outcome, [string]$Reason)
    Write-AvbReportRecord $Report 'init' ([ordered]@{ outcome = $Outcome; reason = $Reason })
}

function Start-AvbReportCase {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][string]$Tc, [System.Collections.IDictionary]$Adapter)
    $key = $Tc + '|' + $(if ($Adapter) { $Adapter.guid } else { '' })
    $Report.Seen[$key] = 1 + [int]$Report.Seen[$key]
    $Report.Case = [ordered]@{ tc = $Tc; adapter = $Adapter; repeat = $Report.Seen[$key] }
    Write-AvbReportRecord $Report 'case-start' $Report.Case
}

function Write-AvbReportAssert {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][bool]$Ok, [Parameter(Mandatory = $true)][string]$What, $Expected, $Actual)
    Write-AvbReportRecord $Report 'assert' ($Report.Case + [ordered]@{ ok = $Ok; what = $What; expected = $Expected; actual = $Actual })
}

function Complete-AvbReportCase {
    param([Parameter(Mandatory = $true)]$Report,
          [Parameter(Mandatory = $true)][ValidateSet('PASS', 'FAIL', 'SKIP_UNSUPPORTED', 'SKIP_NOT_IMPLEMENTED', 'BLOCKED', 'INCONCLUSIVE')][string]$Verdict,
          $NtStatus, [string]$Reason)
    $c = $Report.Case
    $status = if ($null -ne $NtStatus) { '0x{0:X8}' -f $NtStatus } else { $null }
    Write-AvbReportRecord $Report 'case-end' ($c + [ordered]@{ verdict = $Verdict; ntstatus = $status; reason = $Reason })
    $Report.Verdicts += $Verdict
    $Report.Case = $null
    $where = if ($c.adapter) { "/adapter:$($c.adapter.index)" } else { '' }
    Write-Host "[$Verdict] $($c.tc)${where}: $Reason"
}

function Write-AvbReportCleanup {
    param([Parameter(Mandatory = $true)]$Report,
          [Parameter(Mandatory = $true)][ValidateSet('SUCCESS', 'FAILED', 'NOT_VERIFIED', 'NOT_REQUIRED')][string]$Outcome,
          [Parameter(Mandatory = $true)][ValidateSet('YES', 'NO', 'UNKNOWN')][string]$Required, [string]$Detail)
    Write-AvbReportRecord $Report 'cleanup' ([ordered]@{ outcome = $Outcome; required = $Required; detail = $Detail })
}

# One observation of the runner. It is kept next to the records of the test and replaces none of them.
function Write-AvbObservation {
    param([Parameter(Mandatory = $true)]$Report,
          [Parameter(Mandatory = $true)][ValidateSet('dispatch', 'process', 'posttest', 'recovery-decision', 'recovery-attempt', 'baseline-final', 'connectivity')][string]$Kind,
          [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Fields)
    Write-AvbReportRecord $Report $Kind $Fields
}

# Returns the process exit code. It follows from the case verdicts only: 1 = FAIL, 3 = BLOCKED or INCONCLUSIVE, 2 = only
# skipped, 0 = otherwise (as read by AvbTestExecution.ps1). Init and cleanup outcomes do not enter it.
function Complete-AvbTestReport {
    param([Parameter(Mandatory = $true)]$Report)
    Write-AvbReportRecord $Report 'end' ([ordered]@{ records = $Report.Seq })
    $v = @($Report.Verdicts)
    if ($v -contains 'FAIL') { return 1 }
    if ($v -contains 'BLOCKED' -or $v -contains 'INCONCLUSIVE') { return 3 }
    if ($v -notcontains 'PASS') { return 2 }
    return 0
}

# --- Collector ------------------------------------------------------------------------------------------------------------

# Reads one journal. Complete is true only if nothing in Problems speaks against the evidence.
function Read-AvbTestJournal {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][int]$ProcessId, [int]$RunnerProcessId)
    $j = [pscustomobject]@{ Program = $null; Init = @(); Cases = @(); Cleanup = @(); Observations = @(); Problems = @(); Complete = $false }
    $asserts = @()
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        $rec = $line | ConvertFrom-Json
        if ($rec.origin.type -ne 'test') { $j.Observations += $rec; continue }
        $j.Program = $rec.program
        switch ($rec.kind) {
            'init'       { $j.Init += $rec }
            'cleanup'    { $j.Cleanup += $rec }
            'case-start' { $asserts = @() }
            'assert'     { $asserts += $rec }
            'case-end'   { $rec | Add-Member -NotePropertyName asserts -NotePropertyValue $asserts; $j.Cases += $rec }
        }
    }
    $j.Complete = ($j.Problems.Count -eq 0)
    return $j
}
