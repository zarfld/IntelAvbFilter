# AvbTestReport.ps1 - shared test reporting: journal writer for PowerShell tests and the collector (dot-source, no side effects)
#
# Design: 04-design/components/DES-C-TEST-011-ci-hil-reporting-lifecycle-cleanup-gate.md, section 6 (#578, #580)
#
# A test appends one JSON object per line to the file named by AVB_TEST_JOURNAL (schema avb-test-record/1). Console lines are
# display only. This component reports; it never changes hardware, a verdict or an exit code, and it evaluates no gate (#543).

$script:AvbRecordSchema = 'avb-test-record/1'

# --- Writer ---------------------------------------------------------------------------------------------------------------

# Text fields as the native writer writes them: $null stays null, anything else is text ('' stays ''). A [string] parameter
# would turn $null into ''.
function ConvertTo-AvbReportText { param($Value) if ($null -ne $Value) { return [string]$Value } return $null }

# Times as the native writer writes them: UTC, milliseconds, 'Z'.
function Get-AvbReportUtc { return [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", [Globalization.CultureInfo]::InvariantCulture) }

# A phase record (init, case-end, cleanup, end) gets startUtc and durationMs from a start mark: Ms of the report's clock and
# the Utc written at that moment. Durations come from a monotonic clock, never from the difference of two UTC times.
function Write-AvbReportRecord {
    param($Report, [string]$Kind, [System.Collections.IDictionary]$Fields, $Since)
    if (-not $Report.Journal) { return }   # manual start: console only
    $Report.Seq++
    $Report.LastUtc = Get-AvbReportUtc
    $Report.LastMs = $Report.Clock.ElapsedMilliseconds
    $Timing = [ordered]@{}
    if ($Since) { $Timing.startUtc = $Since.Utc; $Timing.durationMs = [int]($Report.LastMs - $Since.Ms) }
    $rec = [ordered]@{ schema = $script:AvbRecordSchema; seq = $Report.Seq; utc = $Report.LastUtc; kind = $Kind
                       origin = [ordered]@{ type = $Report.Origin; pid = $PID }; program = $Report.Program }
    foreach ($k in $Fields.Keys) { $rec[$k] = $Fields[$k] }
    foreach ($k in @($Timing.Keys)) { $rec[$k] = $Timing[$k] }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($rec | ConvertTo-Json -Depth 8 -Compress) + "`n")
    try {
        $fs = New-Object System.IO.FileStream($Report.Journal, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush($true) } finally { $fs.Dispose() }
    } catch {   # the test runs on; the collector finds the gap in the journal
        if (-not $Report.WriteFailed) { Write-Host "[REPORT:WRITE_FAILED] $($Report.Journal): $($_.Exception.Message)" }
        $Report.WriteFailed = $true
    }
}

# Origin 'test' is the test itself. The runner opens the same journal as 'executor' or 'baseline' after the process has ended.
function New-AvbTestReport {
    param([Parameter(Mandatory = $true)][string]$Program, [string]$JournalPath = $env:AVB_TEST_JOURNAL,
          [ValidateSet('test', 'executor', 'baseline')][string]$Origin = 'test')
    if ($Origin -eq 'test') { $env:AVB_TEST_JOURNAL = $null }   # processes the test starts do not write into its journal
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $begin = [pscustomobject]@{ Utc = (Get-AvbReportUtc); Ms = 0 }
    return [pscustomobject]@{ Program = $Program; Journal = $JournalPath; Origin = $Origin; WriteFailed = $false; Seq = 0; Case = $null; Seen = @{}; Verdicts = @()
                              Clock = $clock; Begin = $begin; Phase = $begin; CaseStart = $null; LastUtc = $null; LastMs = 0 }
}

# The end of the record just written starts the next phase.
function Set-AvbReportPhaseMark {
    param($Report, [string]$Name)
    $Report.$Name = [pscustomobject]@{ Utc = $Report.LastUtc; Ms = $Report.LastMs }
}

# An adapter as GET_ADAPTER_IDENTITY returned it, in the form the native writer writes (AVB_REPORT_ADAPTER). NetLuid 0 means
# the test did not read it: luid is null and the case's identity stays UNRESOLVED.
function New-AvbReportAdapter {
    param([Parameter(Mandatory = $true)][int]$Index, [Parameter(Mandatory = $true)][uint32]$VendorId, [Parameter(Mandatory = $true)][uint32]$DeviceId,
          [Parameter(Mandatory = $true)][uint32]$Capabilities, [uint64]$NetLuid = 0)
    return [ordered]@{ index = $Index; vid = '0x{0:X4}' -f $VendorId; did = '0x{0:X4}' -f $DeviceId; caps = '0x{0:X8}' -f $Capabilities
                       luid = $(if ($NetLuid) { '0x{0:X16}' -f $NetLuid } else { $null }) }
}

function Write-AvbReportInit {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][ValidateSet('SUCCESS', 'FAILED')][string]$Outcome, $Reason)
    Write-AvbReportRecord $Report 'init' ([ordered]@{ outcome = $Outcome; reason = (ConvertTo-AvbReportText $Reason) }) $Report.Begin
    Set-AvbReportPhaseMark $Report 'Phase'
}

# One case on one adapter. An adapter record holds what GET_ADAPTER_IDENTITY returned: luid (NET_LUID), vid, did, caps, and the
# enumeration index for display. NET_LUID keeps two adapters of one model apart. Without it the index only keeps the records
# apart; it never identifies an adapter (design section 6.3).
function Get-AvbCaseKey {
    param([string]$Tc, $Adapter)
    if (-not $Adapter) { return $Tc }
    return $Tc + '|' + $(if ($Adapter.luid) { "luid $($Adapter.luid)" } else { "unresolved index $($Adapter.index)" })
}

function Start-AvbReportCase {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][string]$Tc, [System.Collections.IDictionary]$Adapter)
    $key = Get-AvbCaseKey $Tc $Adapter
    $Report.Seen[$key] = 1 + [int]$Report.Seen[$key]
    $Report.Case = [ordered]@{ tc = $Tc; adapter = $Adapter; adapters = @(); repeat = $Report.Seen[$key] }
    Write-AvbReportRecord $Report 'case-start' $Report.Case
    Set-AvbReportPhaseMark $Report 'CaseStart'
}

# Another adapter the current case uses, with its role, for example 'observer' for the wire observer (#452, #556).
function Add-AvbReportCaseAdapter {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][string]$Role, [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Adapter)
    $entry = [ordered]@{ role = $Role }
    foreach ($k in $Adapter.Keys) { $entry[$k] = $Adapter[$k] }
    $Report.Case.adapters = @($Report.Case.adapters) + $entry
}

# Expected carries the limit of a measurement, for example '<= 500'; Unit names the unit of both values. Values are written as
# text, as the native writer writes them.
function Write-AvbReportAssert {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][bool]$Ok, [Parameter(Mandatory = $true)][string]$What, $Expected, $Actual, $Unit)
    Write-AvbReportRecord $Report 'assert' ($Report.Case + [ordered]@{ ok = $Ok; what = $What; expected = (ConvertTo-AvbReportText $Expected)
                                                                        actual = (ConvertTo-AvbReportText $Actual); unit = (ConvertTo-AvbReportText $Unit) })
}

function Complete-AvbReportCase {
    param([Parameter(Mandatory = $true)]$Report,
          [Parameter(Mandatory = $true)][ValidateSet('PASS', 'FAIL', 'SKIP_UNSUPPORTED', 'SKIP_NOT_IMPLEMENTED', 'BLOCKED', 'INCONCLUSIVE')][string]$Verdict,
          $NtStatus, [Nullable[uint32]]$Win32Error, $Reason)
    $c = $Report.Case
    # NTSTATUS as the 32 bits the driver returned, whether given as int (negative for errors), long or text such as '0xC00000BB'
    $status = if ($null -ne $NtStatus) { '0x{0:X8}' -f [uint32]([int64]$NtStatus -band [int64]4294967295) } else { $null }
    Write-AvbReportRecord $Report 'case-end' ($c + [ordered]@{ verdict = $Verdict; ntstatus = $status; win32 = $Win32Error; reason = (ConvertTo-AvbReportText $Reason) }) $Report.CaseStart
    Set-AvbReportPhaseMark $Report 'Phase'
    $Report.Verdicts += $Verdict
    $Report.Case = $null
    $where = if ($c.adapter) { "/adapter:$($c.adapter.index)" } else { '' }
    Write-Host "[$Verdict] $($c.tc)${where}: $Reason"
}

function Write-AvbReportCleanup {
    param([Parameter(Mandatory = $true)]$Report,
          [Parameter(Mandatory = $true)][ValidateSet('SUCCESS', 'FAILED', 'NOT_VERIFIED', 'NOT_REQUIRED')][string]$Outcome,
          [Parameter(Mandatory = $true)][ValidateSet('YES', 'NO', 'UNKNOWN')][string]$Required, $Detail)
    # NOT_REQUIRED is the only outcome reached without an attempt; NOT_VERIFIED means the attempt could not be checked.
    Write-AvbReportRecord $Report 'cleanup' ([ordered]@{ outcome = $Outcome; required = $Required; attempted = ($Outcome -ne 'NOT_REQUIRED'); detail = (ConvertTo-AvbReportText $Detail) }) $Report.Phase
    Set-AvbReportPhaseMark $Report 'Phase'
}

# One observation of the runner. It is kept next to the records of the test and replaces none of them.
function Write-AvbObservation {
    param([Parameter(Mandatory = $true)]$Report,
          [Parameter(Mandatory = $true)][ValidateSet('dispatch', 'process', 'posttest', 'recovery-decision', 'recovery-attempt', 'baseline-final', 'connectivity')][string]$Kind,
          [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Fields)
    Write-AvbReportRecord $Report $Kind $Fields
}

# The process exit code follows from the case verdicts only: 1 = FAIL, 3 = BLOCKED or INCONCLUSIVE, 2 = only skipped,
# 0 = otherwise (as read by AvbTestExecution.ps1). Init and cleanup outcomes do not enter it.
function Get-AvbReportExitCode {
    param([string[]]$Verdicts)
    if ($Verdicts -contains 'FAIL') { return 1 }
    if ($Verdicts -contains 'BLOCKED' -or $Verdicts -contains 'INCONCLUSIVE') { return 3 }
    if ($Verdicts -notcontains 'PASS') { return 2 }
    return 0
}

function Complete-AvbTestReport {
    param([Parameter(Mandatory = $true)]$Report)
    Write-AvbReportRecord $Report 'end' ([ordered]@{ records = $Report.Seq }) $Report.Begin
    return (Get-AvbReportExitCode $Report.Verdicts)
}

# --- Collector ------------------------------------------------------------------------------------------------------------

# Resolves one adapter record against the runner's map NET_LUID -> PnP instance ids. VERIFIED only for exactly one instance;
# otherwise UNRESOLVED with the reason: NO_LUID (the test did not read it), NOT_FOUND, or AMBIGUOUS with the instances.
function Resolve-AvbReportAdapter {
    param($Adapter, [hashtable]$AdapterInstances)
    $luid = [string]$Adapter.luid
    $inst = @(if ($luid -and $AdapterInstances.ContainsKey($luid)) { $AdapterInstances[$luid] })
    $reason = if (-not $luid) { 'NO_LUID' } elseif ($inst.Count -eq 0) { 'NOT_FOUND' } elseif ($inst.Count -gt 1) { "AMBIGUOUS ($($inst -join ', '))" } else { $null }
    $Adapter | Add-Member -Force -NotePropertyName identity -NotePropertyValue $(if ($reason) { 'UNRESOLVED' } else { 'VERIFIED' })
    $Adapter | Add-Member -Force -NotePropertyName instance -NotePropertyValue $(if ($reason) { $null } else { [string]$inst[0] })
    $Adapter | Add-Member -Force -NotePropertyName identityReason -NotePropertyValue $reason
}

# Reads one journal. Every defect of the evidence is named in Problems; Complete is true only if there is none. A defect
# never changes a reported verdict. NotRun lists the planned cases without a result.
# AdapterInstances is the runner's map NET_LUID -> PnP instance ids. A case's adapter is VERIFIED only when its NET_LUID maps
# to exactly one instance; otherwise it is UNRESOLVED and no view may assign it to a physical adapter.
function Read-AvbTestJournal {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][int]$ProcessId, [int]$RunnerProcessId,
          [string[]]$PlannedCases = @(), [Nullable[int]]$ExitCode, [hashtable]$AdapterInstances = @{})
    $j = [pscustomobject]@{ Program = $null; Init = @(); Cases = @(); Cleanup = @(); Observations = @(); NotRun = @(); Problems = @(); Complete = $false }
    $asserts = @(); $open = $null; $seq = 0; $ended = $false; $lineNo = 0; $models = @{}
    $lines = @(if (Test-Path -LiteralPath $Path) { [System.IO.File]::ReadAllLines($Path) } else { $j.Problems += 'journal missing' })
    foreach ($line in $lines) {
        $lineNo++
        $rec = $null
        try { $rec = $line | ConvertFrom-Json } catch { }
        if ($null -eq $rec -or -not $rec.PSObject.Properties['schema'] -or -not $rec.PSObject.Properties['kind'] -or -not $rec.PSObject.Properties['origin']) {
            $j.Problems += "malformed line ${lineNo}: $line"; continue
        }
        if ($rec.schema -ne $script:AvbRecordSchema) { $j.Problems += "unknown schema '$($rec.schema)' in line $lineNo"; continue }
        $isTest = $rec.origin.type -eq 'test'
        if ($rec.origin.pid -ne $(if ($isTest) { $ProcessId } else { $RunnerProcessId })) {
            $j.Problems += "other process $($rec.origin.pid) wrote line $lineNo ($($rec.kind))"; continue
        }
        if (-not $isTest) { $j.Observations += $rec; continue }
        if ($rec.seq -ne $seq + 1) { $j.Problems += "sequence $($rec.seq) after $seq in line $lineNo" }
        $seq = $rec.seq
        $j.Program = $rec.program
        if ($rec.kind -in 'init', 'case-end', 'cleanup', 'end' -and (-not $rec.PSObject.Properties['durationMs'] -or $rec.durationMs -isnot [int] -or -not $rec.PSObject.Properties['startUtc'])) {
            $j.Problems += "no duration in $($rec.kind) line $lineNo"
        }
        switch ($rec.kind) {
            'init'       { $j.Init += $rec }
            'cleanup'    { $j.Cleanup += $rec }
            'case-start' { if ($open) { $j.Problems += "$open started without a result" }; $open = $rec.tc; $asserts = @() }
            'assert'     {
                if ($rec.PSObject.Properties['unit'] -and $rec.unit -and ($null -eq $rec.actual -or "$($rec.actual)" -eq '')) {
                    $j.Problems += "measurement without value in line ${lineNo}: $($rec.what)"
                }
                $asserts += $rec
            }
            'case-end'   {
                if ($open -ne $rec.tc) { $j.Problems += "result without start for $($rec.tc) in line $lineNo" }
                $rec | Add-Member -NotePropertyName asserts -NotePropertyValue $asserts
                if ($rec.verdict -eq 'PASS' -and @($asserts | Where-Object { -not $_.ok }).Count) {
                    $j.Problems += "PASS with failed assert for $($rec.tc) in line ${lineNo}: $(@($asserts | Where-Object { -not $_.ok } | ForEach-Object { $_.what }) -join ', ')"
                }
                # The case's adapter and the other adapters it used. One NET_LUID must always name the same model.
                $all = @(@($rec.adapter) + @(if ($rec.PSObject.Properties['adapters']) { $rec.adapters }) | Where-Object { $_ })
                foreach ($a in $all) {
                    Resolve-AvbReportAdapter $a $AdapterInstances
                    if (-not $a.luid) { continue }
                    $model = "vid $($a.vid) did $($a.did)"
                    if (-not $models.ContainsKey($a.luid)) { $models[$a.luid] = $model }
                    elseif ($models[$a.luid] -ne $model) { $j.Problems += "contradicting identity for luid $($a.luid): $($models[$a.luid]) and $model" }
                }
                if ($rec.adapter) {
                    foreach ($f in 'identity', 'instance', 'identityReason') { $rec | Add-Member -NotePropertyName $f -NotePropertyValue $rec.adapter.$f }
                }
                $j.Cases += $rec; $open = $null
            }
            'end'        { $ended = $true }
            default      { $j.Problems += "unknown record kind '$($rec.kind)' in line $lineNo" }
        }
    }
    if ($open) { $j.Problems += "$open started without a result" }
    $done = @($j.Cases | ForEach-Object { $_.tc })
    $j.NotRun = @($PlannedCases | Where-Object { $done -notcontains $_ })
    foreach ($g in @($j.Cases | Group-Object { (Get-AvbCaseKey $_.tc $_.adapter) + " repeat $($_.repeat)" } | Where-Object { $_.Count -gt 1 })) {
        $v = @($g.Group | ForEach-Object { $_.verdict })
        $j.Problems += $(if (@($v | Sort-Object -Unique).Count -gt 1) { 'conflicting verdicts' } else { 'duplicate result' }) + " for $($g.Name): $($v -join ', ')"
    }
    if ($lines.Count) {
        if (@($j.Init).Count -ne 1) { $j.Problems += $(if ($j.Init) { "$(@($j.Init).Count) init records" } else { 'no init record' }) }
        if (@($j.Cleanup).Count -ne 1) { $j.Problems += $(if ($j.Cleanup) { "$(@($j.Cleanup).Count) cleanup records" } else { 'no cleanup record' }) }
        if (-not $ended) { $j.Problems += 'no end record' }
        if ($null -ne $ExitCode) {
            $want = Get-AvbReportExitCode @($j.Cases | ForEach-Object { $_.verdict })
            if ($ExitCode -ne $want) { $j.Problems += "exit code $ExitCode contradicts the case verdicts ($want)" }
        }
    }
    if ($j.NotRun) { $j.Problems += "planned cases without a result: $($j.NotRun -join ', ')" }
    $j.Complete = ($j.Problems.Count -eq 0)
    return $j
}
