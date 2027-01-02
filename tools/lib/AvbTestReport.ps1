# AvbTestReport.ps1 - shared test reporting: journal writer for PowerShell tests and the collector (dot-source, no side effects)
#
# Design: 04-design/components/DES-C-TEST-011-ci-hil-reporting-lifecycle-cleanup-gate.md, section 6 (#578, #580)
#
# A test appends one JSON object per line to the file named by AVB_TEST_JOURNAL (schema avb-test-record/1). Console lines are
# display only. This component reports; it never changes hardware, a verdict or an exit code, and it evaluates no gate (#543).

$script:AvbRecordSchema = 'avb-test-record/1'
. (Join-Path $PSScriptRoot 'TestVerdict.ps1')   # the verdict vocabulary, its JUnit classes and the legacy line parser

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
          [Parameter(Mandatory = $true)][ValidateSet('dispatch', 'process', 'hardware', 'health', 'diagnostic', 'posttest', 'recovery-decision', 'recovery-attempt', 'baseline-final', 'connectivity')][string]$Kind,
          [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Fields)
    Write-AvbReportRecord $Report $Kind $Fields
}

# Advisory records of the executor (design 6.3, 6.4, 9.3). They are shown in every view and change nothing: never a
# testcase, never counted, never an outcome, an exit code or an evidence problem (#530 AC2, #531 AC2, #533).
$script:AvbDiagnosticTools = @('DBGVIEW', 'DRIVER_VERIFIER')
$script:AvbDiagnosticStates = @('COMPLETE', 'INCOMPLETE', 'UNAVAILABLE')
$script:AvbVerdictLikeFields = @('verdict', 'result', 'outcome', 'state', 'conclusion')

# One DbgView capture or Driver Verifier query (#530 AC3, #531 AC3). COMPLETE needs an available tool and a started capture;
# INCOMPLETE (#517: the capture ended early) and UNAVAILABLE need their reason. File: a reference, never raw content.
function Write-AvbDiagnosticRecord {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][ValidateSet('DBGVIEW', 'DRIVER_VERIFIER')][string]$Tool,
          [Parameter(Mandatory = $true)][bool]$Requested, [Parameter(Mandatory = $true)][bool]$Available, [Parameter(Mandatory = $true)][bool]$Started,
          [Parameter(Mandatory = $true)][ValidateSet('COMPLETE', 'INCOMPLETE', 'UNAVAILABLE')][string]$State, [string]$Reason, [string]$File)
    if ($State -eq 'COMPLETE' -and -not ($Available -and $Started)) { throw "Write-AvbDiagnosticRecord: $Tool COMPLETE needs an available tool and a started capture" }
    if ($State -ne 'COMPLETE' -and -not $Reason) { throw "Write-AvbDiagnosticRecord: $Tool $State needs its reason" }
    Write-AvbObservation $Report 'diagnostic' ([ordered]@{ tool = $Tool; requested = $Requested; available = $Available; started = $Started; state = $State
                                                           reason = (ConvertTo-AvbReportText $(if ($Reason) { $Reason })); file = (ConvertTo-AvbReportText $(if ($File) { $File })) })
}

# A reference to a #562 network recovery record (#566 connectivity record): where it is and its hash - never a copy of
# its verdict, which stays the owner's (WP0 #590).
function Write-AvbConnectivityReference {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][string]$RecordPath, [string]$RecordSha256, [string]$RecordId)
    Write-AvbObservation $Report 'connectivity' ([ordered]@{ reference = [ordered]@{ path = $RecordPath; sha256 = $(if ($RecordSha256) { $RecordSha256.ToUpperInvariant() } else { $null })
                                                                                     id = $(if ($RecordId) { $RecordId } else { $null }) } })
}

# The advisory records of one journal's runner observations: valid diagnostic records, valid connectivity references and
# the problems of the others, which stay advisory problems (never evidence problems of the invocation).
function Get-AvbAdvisoryRecords {
    param([object[]]$Observations = @())
    $r = [pscustomobject]@{ Diagnostics = @(); Connectivity = @(); Problems = @() }
    $n = 0
    foreach ($o in @($Observations | Where-Object { $_ -and $_.kind -in 'diagnostic', 'connectivity' })) {
        $n++
        $has = { param([string]$f) [bool]$o.PSObject.Properties[$f] }
        if ($o.kind -eq 'diagnostic') {
            $tool = if (& $has 'tool') { [string]$o.tool } else { '' }; $state = if (& $has 'state') { [string]$o.state } else { '' }
            if ($script:AvbDiagnosticTools -cnotcontains $tool -or $script:AvbDiagnosticStates -cnotcontains $state) {
                $r.Problems += "diagnostic record ${n}: tool '$tool' state '$state' is not one of $($script:AvbDiagnosticTools -join '/') with $($script:AvbDiagnosticStates -join '/')"; continue
            }
            $r.Diagnostics += [pscustomobject]@{ tool = $tool; requested = $(if (& $has 'requested') { $o.requested }); available = $(if (& $has 'available') { $o.available })
                                                 started = $(if (& $has 'started') { $o.started }); state = $state; reason = $(if (& $has 'reason') { $o.reason }); file = $(if (& $has 'file') { $o.file }) }
        } else {
            $copied = @($script:AvbVerdictLikeFields | Where-Object { & $has $_ })
            if ($copied) { $r.Problems += "connectivity record ${n}: copies a verdict ($($copied -join ', ')); only a reference is kept"; continue }
            if (-not (& $has 'reference') -or -not $o.reference -or -not $o.reference.PSObject.Properties['path'] -or -not $o.reference.path) { $r.Problems += "connectivity record ${n}: no reference path"; continue }
            $r.Connectivity += [pscustomobject]@{ path = [string]$o.reference.path; sha256 = $o.reference.sha256; id = $o.reference.id }
        }
    }
    return $r
}

# Records of the baseline component (#581, design 6.3, 8): written after a test's process has ended, read by the #543
# evaluator. They change nothing functional: never a testcase, a count, an outcome, an exit code or an evidence problem of
# the invocation. A malformed or foreign-origin record is a baseline problem, named apart for the evaluator (NOT_VERIFIED).
$script:AvbPredicateRequired = @('YES', 'NO', 'UNKNOWN')
$script:AvbPredicateStates = @('HEALTHY', 'UNHEALTHY', 'NOT_VERIFIED')

# The problems of one list of predicate entries (id, applicable, required, state, observed, source); empty when valid. An
# unsupported feature is applicable false with the capability as its source - that is not NOT_VERIFIED.
function Get-AvbPredicateProblems {
    param([object[]]$Predicates = @())
    $out = @()
    $list = @($Predicates | Where-Object { $null -ne $_ })   # an empty JSON list reaches here as $null
    if ($list.Count -eq 0) { return @('no predicate') }
    foreach ($e in $list) {
        $get = { param([string]$f) if ($e -is [System.Collections.IDictionary]) { if ($e.Contains($f)) { $e[$f] } } elseif ($e -and $e.PSObject.Properties[$f]) { $e.$f } }
        $id = [string](& $get 'id')
        if (-not $id) { $out += 'predicate without id'; continue }
        $req = [string](& $get 'required'); $st = [string](& $get 'state'); $app = & $get 'applicable'
        if ($script:AvbPredicateRequired -cnotcontains $req) { $out += "predicate '$id' required '$req' is not one of $($script:AvbPredicateRequired -join '/')" }
        if ($script:AvbPredicateStates -cnotcontains $st) { $out += "predicate '$id' state '$st' is not one of $($script:AvbPredicateStates -join '/')" }
        if ($app -isnot [bool] -and -not ($app -is [string] -and $app -ceq 'UNKNOWN')) { $out += "predicate '$id' applicable '$app' is not true, false or UNKNOWN" }
        elseif ($app -is [bool] -and -not $app -and -not [string](& $get 'source')) { $out += "predicate '$id' is not applicable without the capability as its source" }
        # Q11 (2026-12-30): NOT_VERIFIED names why - missing readback, a failed observation or an undefined neutral value.
        if ($st -ceq 'NOT_VERIFIED' -and -not ($app -is [bool] -and -not $app) -and $script:AvbPredicateCauses -cnotcontains [string](& $get 'cause')) {
            $out += "predicate '$id' NOT_VERIFIED without a cause (one of $($script:AvbPredicateCauses -join '/'))"
        }
    }
    return $out
}

# A posttest (before any repair) or baseline-final (after the last action) record: one entry per predicate.
# Extra: further fields of the boundary (for example the observation's duration and its start reference); never 'predicates'.
function Write-AvbBaselinePredicates {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][ValidateSet('posttest', 'baseline-final')][string]$Kind,
          [object[]]$Predicates = @(), [System.Collections.IDictionary]$Extra = @{})
    if ($Report.Origin -ne 'baseline') { throw "a $Kind record is written by the baseline component, not by origin '$($Report.Origin)'" }
    $bad = @(Get-AvbPredicateProblems -Predicates $Predicates)
    if ($bad) { throw "$Kind record not written: $($bad -join '; ')" }
    $f = [ordered]@{ predicates = @($Predicates) }
    foreach ($k in @($Extra.Keys)) { if ($k -cne 'predicates') { $f[$k] = $Extra[$k] } }
    Write-AvbObservation $Report $Kind $f
}

$script:AvbRecoveryDecisions = @('NOT_REQUIRED', 'REQUIRED', 'NOT_POSSIBLE')

# Whether the boundary needs a repair, with its reason (design 6.3, 7.5). Parts (WP3 step 4, P-e): one entry per unhealthy
# deviation part or not-verified predicate with eligible true/false and its reason, apart from predicate health; Targets: the
# adapter keys a reset is attempted for. Both optional: step 3 records carry neither.
function Write-AvbRecoveryDecision {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][string]$Decision, [string]$Reason, [object[]]$Parts = @(), [string[]]$Targets = @())
    if ($Report.Origin -ne 'baseline') { throw "a recovery-decision record is written by the baseline component, not by origin '$($Report.Origin)'" }
    if ($script:AvbRecoveryDecisions -cnotcontains $Decision) { throw "recovery decision '$Decision' is not one of $($script:AvbRecoveryDecisions -join '/')" }
    if (-not $Reason) { throw "recovery decision '$Decision' without a reason" }
    $bad = @(Get-AvbDecisionPartProblems -Parts $Parts)
    if ($bad) { throw "recovery decision '$Decision' not written: $($bad -join '; ')" }
    Write-AvbObservation $Report 'recovery-decision' ([ordered]@{ decision = $Decision; reason = $Reason; parts = @($Parts | Where-Object { $_ }); targets = @($Targets | Where-Object { $_ }) })
}

# One repair attempt (design 7.5): the action, its native result (ok and the return code as reported), whether the adapter
# settled, and the duration. Only the second read (baseline-final) counts; nothing here says the repair succeeded.
function Write-AvbRecoveryAttempt {
    param([Parameter(Mandatory = $true)]$Report, [string]$Action, [Parameter(Mandatory = $true)][bool]$Ok, [string]$NativeResult,
          [Parameter(Mandatory = $true)][bool]$Settled, [Parameter(Mandatory = $true)][int]$DurationMs, [object[]]$Steps = @())
    if ($Report.Origin -ne 'baseline') { throw "a recovery-attempt record is written by the baseline component, not by origin '$($Report.Origin)'" }
    if (-not $Action) { throw 'recovery attempt without an action' }
    if (-not $NativeResult) { throw "recovery attempt '$Action' without its native result" }
    if ($DurationMs -lt 0) { throw "recovery attempt '$Action' with a negative duration ($DurationMs ms)" }
    $rec = [ordered]@{ action = $Action; ok = $Ok; nativeResult = $NativeResult; settled = $Settled; durationMs = $DurationMs }
    if (@($Steps | Where-Object { $_ }).Count) { $rec.steps = @($Steps | Where-Object { $_ }) }   # identity, lock, disable, enable, settle: each its own result
    Write-AvbObservation $Report 'recovery-attempt' $rec
}

# The baseline records of one journal's runner observations, in journal order, and the problems of the others.
function Get-AvbBaselineRecords {
    param([object[]]$Observations = @())
    $r = [pscustomobject]@{ Posttest = @(); Decisions = @(); Attempts = @(); Final = @(); Problems = @() }
    $nAtt = 0   # attempt records written before a baseline-final, valid or not
    foreach ($o in @($Observations | Where-Object { $_ -and $_.kind -in 'posttest', 'recovery-decision', 'recovery-attempt', 'baseline-final' })) {
        $at = "$($o.kind) record $($o.seq)"
        if ($o.kind -eq 'recovery-attempt') { $nAtt++ }
        if ($o.kind -eq 'baseline-final') {   # incomplete restoration evidence (PR #606 review r5118434359); the observation itself stays
            if ($o.PSObject.Properties['incomplete'] -and [string]$o.incomplete) { $r.Problems += "${at}: restoration evidence incomplete: $($o.incomplete)" }
            if ($o.PSObject.Properties['afterAttempt'] -and [int]$o.afterAttempt -gt $nAtt) { $r.Problems += "${at}: after $($o.afterAttempt) attempt(s), but $nAtt attempt record(s) before it: restoration evidence incomplete" }
        }
        if ($o.origin.type -ne 'baseline') { $r.Problems += "${at}: origin '$($o.origin.type)', expected baseline"; continue }
        if ($o.kind -eq 'recovery-decision') {
            $d = if ($o.PSObject.Properties['decision']) { [string]$o.decision } else { '' }; $why = if ($o.PSObject.Properties['reason']) { [string]$o.reason } else { '' }
            if ($script:AvbRecoveryDecisions -cnotcontains $d) { $r.Problems += "${at}: decision '$d' is not one of $($script:AvbRecoveryDecisions -join '/')"; continue }
            if (-not $why) { $r.Problems += "${at}: decision '$d' without a reason"; continue }
            $pts = if ($o.PSObject.Properties['parts']) { @($o.parts | Where-Object { $_ }) } else { @() }
            $tgs = if ($o.PSObject.Properties['targets']) { @($o.targets | Where-Object { $_ } | ForEach-Object { [string]$_ }) } else { @() }
            $bad = @(Get-AvbDecisionPartProblems -Parts $pts)
            if ($bad) { $r.Problems += @($bad | ForEach-Object { "${at}: $_" }); continue }
            $r.Decisions += [pscustomobject]@{ seq = $o.seq; decision = $d; reason = $why; parts = $pts; targets = $tgs }; continue
        }
        if ($o.kind -eq 'recovery-attempt') {
            $f = { param([string]$k) if ($o.PSObject.Properties[$k]) { $o.$k } }
            if (-not [string](& $f 'action')) { $r.Problems += "${at}: no action"; continue }
            $bad = @(foreach ($k in 'ok', 'settled') { if ((& $f $k) -isnot [bool]) { "$k '$(& $f $k)' is not true or false" } })
            if ($null -eq (& $f 'nativeResult') -or "$(& $f 'nativeResult')" -eq '') { $bad += 'no native result' }
            $ms = & $f 'durationMs'; if ($ms -isnot [int] -and $ms -isnot [long] -or $ms -lt 0) { $bad += "duration '$ms' is not a non-negative number of ms" }
            $sts = if ($o.PSObject.Properties['steps']) { @($o.steps | Where-Object { $_ }) } else { @() }
            $i = 0; foreach ($s in $sts) { $i++; if (-not ($s.PSObject.Properties['step'] -and [string]$s.step) -or -not ($s.PSObject.Properties['ok'] -and $s.ok -is [bool])) { $bad += "step $i without a name or without ok true/false" } }
            if ($bad) { $r.Problems += @($bad | ForEach-Object { "${at}: $_" }); continue }
            $pa = [ordered]@{ seq = $o.seq; action = [string]$o.action; ok = $o.ok; nativeResult = $o.nativeResult; settled = $o.settled; durationMs = $ms }
            if ($o.PSObject.Properties['steps']) { $pa.steps = $sts }   # only as written: the collector derives no field (TC-ISOLATION-IF-03)
            $r.Attempts += [pscustomobject]$pa; continue
        }
        $bad = @(Get-AvbPredicateProblems -Predicates $(if ($o.PSObject.Properties['predicates']) { @($o.predicates) } else { @() }))
        if ($bad) { $r.Problems += @($bad | ForEach-Object { "${at}: $_" }); continue }
        if ($o.kind -eq 'baseline-final') { $r.Final += [pscustomobject]@{ seq = $o.seq; predicates = @($o.predicates) } }
        else {
            $pt = [pscustomobject]@{ seq = $o.seq; predicates = @($o.predicates) }
            if ($o.PSObject.Properties['repeatOf']) {   # the one bounded repeat of a failed observation (P-b) names the posttest it repeats
                if (@($r.Posttest | Where-Object { $_.seq -eq $o.repeatOf }).Count -ne 1) { $r.Problems += "${at}: repeatOf $($o.repeatOf) names no earlier posttest"; continue }
                $pt | Add-Member -NotePropertyName repeatOf -NotePropertyValue $o.repeatOf
                $pt | Add-Member -NotePropertyName reason -NotePropertyValue $(if ($o.PSObject.Properties['reason']) { [string]$o.reason } else { '' })
            }
            $r.Posttest += $pt
        }
    }
    return $r
}

# --- Baseline predicates (WP3 step 3, #593; design 7.1, 7.4; #583 observe, #581 AC3) --------------------------------------
# One observation of the runner (Get-AvbHilState: PnP adapters, the driver's GET_ADAPTER_IDENTITY / clock / snapshot entries and,
# for adapters whose capability names TAS or frame preemption, TAS_QUERY_HW) becomes one entry per predicate B1-B12, per
# supported adapter and for the host. Pure: it reads the state it is given and the SSOT values it is given; it never reads or
# changes hardware and judges no gate (#543). Operator decisions 2026-12-30: Q5 exact comparisons with the session start, no
# mask (#501, #513); Q11 applicability from the capability contract, unknown applicability and requiredness kept explicit;
# R1 every applicable predicate required after every hardware invocation, whatever its safety class. The session start is
# not assumed healthy: each entry also carries the state the same rule gives for the start observation (startState).
#
# NOT_VERIFIED always names its cause: READBACK_UNAVAILABLE (no read-only interface or SSOT definition for the state),
# OBSERVATION_FAILED (a read was attempted and failed, partial, or its identity or comparison input was missing) or
# NEUTRAL_UNDEFINED (read and unchanged, but no neutral value is defined, decision Q5). None of them is UNHEALTHY.
$script:AvbPredicateCauses = @('READBACK_UNAVAILABLE', 'OBSERVATION_FAILED', 'NEUTRAL_UNDEFINED')

# SSOT inputs of the predicates: INTEL_CAP_* bits (external/intel_avb/lib/intel.h), per family the TSAUXC enable bits and the
# TXQCTL Preemptable bit (intel-ethernet-regs/gen/<family>_regs.h) and the TAS query values (include/avb_ioctl.h). Supported:
# DID -> INTEL_DEV_* name as the runner derives it from AvbGetIntelDeviceType (Get-AvbHilSupportedDids). A missing file or
# field is no guess: the field stays undefined and the predicate that needs it is NOT_VERIFIED READBACK_UNAVAILABLE.
function Get-AvbBaselineSsot {
    param([Parameter(Mandatory = $true)][string]$RepoRoot, [hashtable]$Supported = @{})
    $out = @{ Caps = @{}; Supported = $Supported; Fields = @{}; TasHwRead = @{}; TasHwMode = @{}; TasQueryVersion = $null; TasQuerySize = $null; HwRegState = @{}; Error = '' }
    $err = @()
    $read = { param([string]$Rel) $f = Join-Path $RepoRoot $Rel; if (Test-Path -LiteralPath $f) { [System.IO.File]::ReadAllText($f) } else { $null } }
    $intel = & $read 'external\intel_avb\lib\intel.h'
    if ($null -eq $intel) { $err += 'external/intel_avb/lib/intel.h missing' }
    else { foreach ($m in [regex]::Matches($intel, '(?m)^\s*#define\s+(INTEL_CAP_\w+)\s+\(1\s*<<\s*(\d+)\)')) { $out.Caps[$m.Groups[1].Value] = [uint32](1 -shl [int]$m.Groups[2].Value) } }
    $ioctl = & $read 'include\avb_ioctl.h'
    if ($null -eq $ioctl) { $err += 'include/avb_ioctl.h missing' }
    else {
        foreach ($m in [regex]::Matches($ioctl, '(?m)^\s*#define\s+AVB_TAS_HWREAD_(\w+)\s+(\d+)u\b')) { $out.TasHwRead[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
        foreach ($m in [regex]::Matches($ioctl, '(?m)^\s*#define\s+AVB_TAS_HWMODE_(\w+)\s+(\d+)u\b')) { $out.TasHwMode[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
        foreach ($m in [regex]::Matches($ioctl, '(?m)^\s*#define\s+AVB_HWREG_STATE_(\w+)\s+(\d+)u\b')) { $out.HwRegState[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
        $v = [regex]::Match($ioctl, '(?m)^\s*#define\s+AVB_TAS_QUERY_VERSION\s+(\d+)u\b'); $z = [regex]::Match($ioctl, 'sizeof\(AVB_TAS_QUERY_HW_REQUEST\)\s*==\s*(\d+)')
        $out.TasQueryVersion = $(if ($v.Success) { [int]$v.Groups[1].Value }); $out.TasQuerySize = $(if ($z.Success) { [int]$z.Groups[1].Value })
    }
    $mask = { param([string]$Text, [string]$Name)
        $s = [regex]::Match($Text, "(?m)^\s*#define\s+${Name}_SHIFT\s+(\d+)\b"); $w = [regex]::Match($Text, "(?m)^\s*#define\s+${Name}_MASK\s+\(\(\(1ULL<<(\d+)\)-1ULL\)")
        if ($s.Success -and $w.Success) { [uint32]((([uint64]1 -shl [int]$w.Groups[1].Value) - 1) -shl [int]$s.Groups[1].Value) } else { $null } }
    foreach ($fam in @($Supported.Values | ForEach-Object { Get-AvbBaselineFamily ([string]$_) } | Where-Object { $_ } | Sort-Object -Unique)) {
        $h = & $read ("intel-ethernet-regs\gen\{0}_regs.h" -f $fam.ToLowerInvariant())
        $en = [ordered]@{}
        if ($null -ne $h) {
            foreach ($m in [regex]::Matches($h, "(?m)^\s*#define\s+${fam}_TSAUXC_(EN_\w+)_SHIFT\s+\d+")) { $v = & $mask $h "${fam}_TSAUXC_$($m.Groups[1].Value)"; if ($null -ne $v) { $en[$m.Groups[1].Value] = $v } }
        }
        $out.Fields[$fam] = @{ TSAUXC_EN = $en; TXQCTL_PREEMPTABLE = $(if ($null -ne $h) { & $mask $h "${fam}_TXQCTL_PREEMPTABLE" })
                               TQAVCTRL_PREEMPT_ENA = $(if ($null -ne $h) { & $mask $h "${fam}_TQAVCTRL_PREEMPT_ENA" }); Header = ($null -ne $h) }
    }
    $out.Error = $err -join '; '
    return $out
}

# The register family of an INTEL_DEV_* name (INTEL_DEV_I226_V -> I226); $null when the name has no family.
function Get-AvbBaselineFamily { param([string]$Name) if ($Name -match '^INTEL_DEV_(I\d{3})') { return $Matches[1] } return $null }

# One predicate entry. Requiredness follows applicability (R1): applicable -> YES, not applicable -> NO, UNKNOWN -> UNKNOWN.
# deviations: the confirmed deviation parts, each as one text with its value (WP3 step 4: the parts the reset rule's P-c
# compares exactly; empty unless UNHEALTHY).
function New-AvbBaselinePredicate {
    param([string]$Id, [string]$Scope, $Adapter, $Applicable, [string]$State, [string]$Cause, [string]$Observed, [string]$Source, [string[]]$Deviations = @())
    $req = if ($Applicable -is [bool]) { if ($Applicable) { 'YES' } else { 'NO' } } else { 'UNKNOWN' }
    $e = [ordered]@{ id = $Id; scope = $Scope; adapter = $Adapter; applicable = $Applicable; required = $req; state = $State }
    $e.cause = $(if ($State -ceq 'NOT_VERIFIED' -and -not ($Applicable -is [bool] -and -not $Applicable)) { $Cause } else { $null })   # null unless NOT_VERIFIED and not ruled out
    $e.deviations = @($Deviations | Where-Object { $_ }); $e.observed = $Observed; $e.source = $Source
    return $e
}

# The state of parts: any confirmed deviation -> UNHEALTHY; otherwise a failed observation, then missing readback, then an
# undefined neutral value -> NOT_VERIFIED with that cause; otherwise HEALTHY.
function Resolve-AvbBaselineParts {
    param([string[]]$Deviations = @(), [string[]]$Failed = @(), [string[]]$Unavailable = @(), [string[]]$Undefined = @())
    if (@($Deviations).Count) { return @{ State = 'UNHEALTHY'; Cause = $null } }
    if (@($Failed).Count) { return @{ State = 'NOT_VERIFIED'; Cause = 'OBSERVATION_FAILED' } }
    if (@($Unavailable).Count) { return @{ State = 'NOT_VERIFIED'; Cause = 'READBACK_UNAVAILABLE' } }
    if (@($Undefined).Count) { return @{ State = 'NOT_VERIFIED'; Cause = 'NEUTRAL_UNDEFINED' } }
    return @{ State = 'HEALTHY'; Cause = $null }
}

function Get-AvbBaselinePredicates {
    param([Parameter(Mandatory = $true)]$State, $Start, [Parameter(Mandatory = $true)][hashtable]$Ssot, [hashtable]$HostState = @{})
    $list = @(Get-AvbBaselinePredicateList -State $State -Start $Start -Ssot $Ssot -HostState $HostState)
    # Option A's evidence (PR #606 review r5122977501): what the start observation read of this adapter - B1: its administrative
    # state, B2: its filter binding - ENABLED, DISABLED or NOT_OBSERVED. Kept apart from startState, which also covers the driver's
    # enumeration and hides an unread binding behind another deviation.
    $sfld = { param($o, [string]$n) if ($null -eq $o) { $null } elseif ($o -is [System.Collections.IDictionary]) { $o[$n] } elseif ($o.PSObject.Properties[$n]) { $o.$n } else { $null } }
    $startPnp = @{}; foreach ($sa in @(& $sfld $Start 'Adapters' | Where-Object { $_ })) { $startPnp[([string](& $sfld $sa 'InstanceId')).ToUpperInvariant()] = $sa }
    $evidence = { param($Entries) foreach ($e in @($Entries | Where-Object { $_ -and [string]$_.id -cin 'B1-ENABLED', 'B2-FILTER' })) {
        $sa = if ($e.adapter.instance) { $startPnp[([string]$e.adapter.instance).ToUpperInvariant()] } else { $null }
        $ev = 'NOT_OBSERVED'
        if ($sa -and [string]$e.id -ceq 'B1-ENABLED') {
            if ([string](& $sfld $sa 'Problem') -ceq '22' -or [string](& $sfld $sa 'AdminStatus') -ceq 'Down') { $ev = 'DISABLED' } elseif ([string](& $sfld $sa 'AdminStatus') -ceq 'Up') { $ev = 'ENABLED' } }
        elseif ($sa) { switch -CaseSensitive ([string](& $sfld $sa 'FilterBound')) { 'True' { $ev = 'ENABLED' } 'False' { $ev = 'DISABLED' } } }
        $e.startEvidence = $ev } }
    if ($null -eq $Start) { & $evidence $list; foreach ($e in $list) { $e.startState = $(if ($e.scope -ceq 'host') { $null } else { 'NOT_OBSERVED' }) }; return $list }
    $startList = @(Get-AvbBaselinePredicateList -State $Start -Start $Start -Ssot $Ssot -HostState @{})
    # A state that was not observed at all (operator 2027-01-02) drops no required adapter predicate: every adapter of the start
    # observation keeps its predicates with the start's identity, applicability and requiredness, NOT_VERIFIED with the observation
    # failure (OBSERVATION_FAILED, the reason in observed) - never healthy, no hardware state invented. An adapter the start does not
    # name stays unknown (Invoke-AvbBaselineRestoration reports that uncertainty when no adapter is known at all).
    # The same for an observation that succeeded but no longer lists an adapter of the start (PR #606 review r5121722919): State.Ok
    # says the enumeration ran, not that every session adapter was found. The start's predicate is present when the current list
    # has it for the same adapter - its NET_LUID or its PnP instance (a disabled adapter has no NET_LUID, option A) - otherwise it
    # is kept NOT_VERIFIED as missing from this observation.
    $stOk = if ($State -is [System.Collections.IDictionary]) { $State['Ok'] -eq $true } else { $null -ne $State -and $State.Ok -eq $true }
    $why = if ($stOk) { 'the adapter is missing from this observation (neither PnP nor the driver lists it)' } else {
        $stl = if ($State -is [System.Collections.IDictionary]) { [string]$State['Stalled'] } elseif ($null -ne $State -and $State.PSObject.Properties['Stalled']) { [string]$State.Stalled } else { '' }
        $err = if ($State -is [System.Collections.IDictionary]) { [string]$State['Error'] } elseif ($null -ne $State -and $State.PSObject.Properties['Error']) { [string]$State.Error } else { 'no state' }
        if ($stl) { "the observation did not return: $stl" } else { $err } }
    $have = @{}
    foreach ($e in @($list | Where-Object { $_.scope -cne 'host' -and $_.adapter })) {
        if ($e.adapter.luid) { $have["$($e.id)|l|$($e.adapter.luid)"] = $true }
        if ($e.adapter.instance) { $have["$($e.id)|i|$(([string]$e.adapter.instance).ToUpperInvariant())"] = $true }
    }
    foreach ($s0 in @($startList | Where-Object { $_.scope -ceq 'adapter' -and $_.adapter })) {
        if (($s0.adapter.luid -and $have.ContainsKey("$($s0.id)|l|$($s0.adapter.luid)")) -or
            ($s0.adapter.instance -and $have.ContainsKey("$($s0.id)|i|$(([string]$s0.adapter.instance).ToUpperInvariant())"))) { continue }
        $ref = [ordered]@{ luid = $s0.adapter.luid; did = $s0.adapter.did; instance = $s0.adapter.instance }
        $list += ,(New-AvbBaselinePredicate -Id $s0.id -Scope 'adapter' -Adapter $ref -Applicable $s0.applicable -State 'NOT_VERIFIED' -Cause 'OBSERVATION_FAILED' `
                       -Observed "not observed: $why" -Source "$($s0.source); identity and applicability from the start observation - the current state was not observed")
    }
    # The same rule for the start observation against itself: the start's own state, never assumed healthy.
    $atStart = @{}
    # An adapter without a driver entry (disabled) has no NET_LUID and is keyed by its PnP instance: the instance is the stable
    # identity, so an adapter disabled at the start and enabled now still finds its start state (option A, 2026-12-31).
    # The start entry's deviation parts are kept with its state (startDeviations): B2 UNHEALTHY at the start is either a disabled
    # binding or driver readiness, and only the first is "found unbound" (PR #606 review r5116041415).
    foreach ($s in $startList) {
        $at = @{ State = $s.state; Deviations = @(Get-AvbPredicateDeviations $s) }
        $atStart["$($s.id)|$(Get-AvbBaselineKey $s)"] = $at
        if ($s.scope -cne 'host' -and $s.adapter.instance) { $atStart["$($s.id)|inst|$($s.adapter.instance)"] = $at } }
    foreach ($e in $list) {
        $k = "$($e.id)|$(Get-AvbBaselineKey $e)"; $ki = if ($e.scope -cne 'host' -and $e.adapter.instance) { "$($e.id)|inst|$($e.adapter.instance)" } else { $null }
        $at = if ($e.scope -ceq 'host') { $null } elseif ($atStart.ContainsKey($k)) { $atStart[$k] } elseif ($ki -and $atStart.ContainsKey($ki)) { $atStart[$ki] } else { $null }
        $e.startState = $(if ($e.scope -ceq 'host') { $null } elseif ($at) { $at.State } else { 'NOT_OBSERVED' })
        if ($at) { $e.startDeviations = @($at.Deviations) } }
    & $evidence $list
    return $list
}

# Where an entry belongs: the adapter's NET_LUID, else its PnP instance; 'host' for the host predicates.
function Get-AvbBaselineKey { param($Entry) if ($Entry.scope -ceq 'host') { return 'host' }; $a = $Entry.adapter; if ($a.luid) { return [string]$a.luid }; return [string]$a.instance }

function Get-AvbBaselinePredicateList {
    param($State, $Start, [hashtable]$Ssot, [hashtable]$HostState)
    $hw = ConvertTo-AvbHardwareObservation -State $State -Phase 'end'
    $clockOf = { param($St, [string]$Luid) if ($St -and $Luid) { @($St.Clock | Where-Object { $_ -and [string]$_.Luid -ceq $Luid }) | Select-Object -First 1 } }
    $field = { param($o, [string]$n) if ($null -eq $o) { $null } elseif ($o -is [System.Collections.IDictionary]) { $o[$n] } elseif ($o.PSObject.Properties[$n]) { $o.$n } else { $null } }
    $hex = { param($v) if ($null -eq $v) { 'none' } else { '0x{0:X8}' -f [uint32]$v } }
    # A snapshot register without a value: the driver's AVB_HWREG_STATE says why. NOT_IN_SSOT, NO_MMIO and NO_HAL: no
    # readback exists (Unavailable). READ_FAILED, a state not in avb_ioctl.h or no state at all: the attempt failed.
    $stName = @{}; if ($Ssot.ContainsKey('HwRegState')) { foreach ($k in @($Ssot.HwRegState.Keys)) { $stName[[int]$Ssot.HwRegState[$k]] = $k } }
    $regMiss = { param($Entry, [string]$Reg, [string]$When)
        $st = & $field (& $field $Entry 'RegisterStates') $Reg
        if ($null -eq $st) { return [pscustomobject]@{ Unavailable = $false; Text = "$Reg not read$When$(if ($Entry -and $Entry.RegistersError) { ": $($Entry.RegistersError)" })" } }
        $nm = if ($stName.ContainsKey([int]$st)) { $stName[[int]$st] } else { "state $st" }
        return [pscustomobject]@{ Unavailable = ($nm -in @('NOT_IN_SSOT', 'NO_MMIO', 'NO_HAL')); Text = "$Reg not read${When}: $nm" } }
    $out = @()
    foreach ($a in @($hw.adapters)) {
        if (-not $a.did -or -not $Ssot.Supported.ContainsKey([string]$a.did)) { continue }   # not a test target of this driver
        $ref = [ordered]@{ luid = $a.luid; did = $a.did; instance = $a.instance }
        $fam = Get-AvbBaselineFamily ([string]$Ssot.Supported[[string]$a.did])
        $fields = if ($fam -and $Ssot.Fields.ContainsKey($fam)) { $Ssot.Fields[$fam] } else { @{ TSAUXC_EN = [ordered]@{}; TXQCTL_PREEMPTABLE = $null; TQAVCTRL_PREEMPT_ENA = $null } }
        $ce = & $clockOf $State $a.luid
        $se = & $clockOf $Start $a.luid
        $caps = if ($null -ne $a.capabilities) { [Convert]::ToUInt32(([string]$a.capabilities).Substring(2), 16) } else { $null }
        $capSrc = "GET_ADAPTER_IDENTITY capabilities $(& $hex $caps)"
        $appl = { param([string]$Bit)
            if ($null -eq $caps) { return 'UNKNOWN' }
            if (-not $Ssot.Caps.ContainsKey($Bit)) { return 'UNKNOWN' }
            return [bool]($caps -band $Ssot.Caps[$Bit]) }
        $applSrc = { param([string]$Bit, $Ap) if ($Ap -is [bool]) { "$capSrc, $Bit $(if ($Ap) { 'set' } else { 'clear' })" } elseif ($null -eq $caps) { "capabilities not observed ($(if ($a.identityReason) { $a.identityReason } else { 'no driver entry' }))" } else { "$Bit not defined in the SSOT" } }
        $add = { param([string]$Id, $Ap, [hashtable]$Parts, [string]$Observed, [string]$Source)
            $r = Resolve-AvbBaselineParts @Parts
            $dv = if ($Parts.ContainsKey('Deviations')) { @($Parts.Deviations) } else { @() }
            $script:__pl += ,(New-AvbBaselinePredicate -Id $Id -Scope 'adapter' -Adapter $ref -Applicable $Ap -State $r.State -Cause $r.Cause -Observed $Observed -Source $Source -Deviations $dv) }
        $script:__pl = @()
        $noClock = if (-not $ce) { 'no driver entry for this adapter' } elseif (-not $ce.Ok) { "clock state not read: $($ce.Error)" } else { $null }

        # B1 adapter enabled (PnP, all adapters).
        $d = @(); $f = @()
        if (-not $a.instance) { $f += "no PnP instance ($($a.identityReason))" }
        else {
            if ([int]$a.problem -eq 22) { $d += 'disabled (problem 22)' }
            if ([string]$a.adminStatus -ceq 'Down') { $d += 'administratively down' }
            elseif ([string]$a.adminStatus -cne 'Up') { $f += "admin status $($a.adminStatus)" }
        }
        & $add 'B1-ENABLED' $true @{ Deviations = $d; Failed = $f } "problem=$($a.problem) admin=$($a.adminStatus) link=$($a.mediaStatus)" 'Get-PnpDevice, Get-NetAdapter'
        # B2 filter usable: enumerated by the driver and the binding enabled.
        $d = @(); $f = @()
        if ($a.enumeratedByDriver -eq $false) { $d += 'not enumerated by the driver' } elseif ($a.enumeratedByDriver -ne $true) { $f += "driver enumeration not observed ($($a.identityReason))" }
        if ([string]$a.filterBound -ceq 'False') { $d += 'IntelAvbFilter binding disabled' } elseif ([string]$a.filterBound -cne 'True') { $f += "binding $($a.filterBound)" }
        & $add 'B2-FILTER' $true @{ Deviations = $d; Failed = $f } "enumerated=$($a.enumeratedByDriver) binding=$($a.filterBound)" 'GET_ADAPTER_IDENTITY, Get-NetAdapterBinding'

        # B3 PTP test functions off: SSOT enable bits clear, target times as at the start (Q5, exact), the PHC running.
        $ap = & $appl 'INTEL_CAP_BASIC_1588'; $d = @(); $f = @(); $u = @(); $obs = @()
        if ($noClock) { $f += $noClock }
        else {
            $en = $fields.TSAUXC_EN
            if (@($en.Keys).Count -eq 0) { $u += "TSAUXC enable bits: no SSOT field for $fam" }
            else { foreach ($k in @($en.Keys)) { if ([uint32]$ce.Tsauxc -band [uint32]$en[$k]) { $d += "TSAUXC $k set" } } }
            $obs += "TSAUXC=$(& $hex $ce.Tsauxc)"
            $regs = & $field $ce 'Registers'; $sregs = & $field $se 'Registers'
            foreach ($r in 'TRGTTIML0', 'TRGTTIMH0', 'TRGTTIML1', 'TRGTTIMH1') {
                $cv = & $field $regs $r; $sv = & $field $sregs $r
                if ($null -eq $cv) { $m = & $regMiss $ce $r ''; if ($m.Unavailable) { $u += $m.Text } else { $f += $m.Text }; continue }
                if (-not $se) { $f += "${r}: no start observation"; continue }
                if ($null -eq $sv) { $m = & $regMiss $se $r ' at the start'; if ($m.Unavailable) { $u += $m.Text } else { $f += $m.Text }; continue }
                if ([uint32]$cv -ne [uint32]$sv) { $d += "$r $(& $hex $sv) -> $(& $hex $cv)" }
            }
            $ph = @(@(& $field $ce 'Samples') | Where-Object { $_ } | ForEach-Object { [long](& $field $_ 'phcNs') })
            if ($ph.Count -lt 2) { $u += 'PHC running: fewer than two PHC samples' } elseif ($ph[-1] -le $ph[0]) { $d += "PHC not advancing ($($ph[0]) -> $($ph[-1]) ns)" }
        }
        & $add 'B3-PTP-OUTPUTS' $ap @{ Deviations = $d; Failed = $f; Unavailable = $u } ((@($obs) + @($d) + @($f) + @($u)) -join '; ') (& $applSrc 'INTEL_CAP_BASIC_1588' $ap)

        # TAS_QUERY_HW state for B4 and B5a, selected by the capability (observer), never by the adapter model.
        $tas = & $field $ce 'Tas'; $stas = & $field $se 'Tas'
        $tasFail = { $x = @()
            if ($noClock) { $x += $noClock }
            elseif ($null -eq $tas) { $x += 'TAS_QUERY_HW not observed' }
            elseif (-not $tas.Ok) { $x += "TAS_QUERY_HW: $($tas.Error)" }
            elseif ($Ssot.TasHwRead.ContainsKey('READ') -and [int]$tas.HwRead -ne [int]$Ssot.TasHwRead['READ']) { $x += "TAS_QUERY_HW hw_read=$($tas.HwRead) (not a complete read)" }
            elseif (-not $Ssot.TasHwRead.ContainsKey('READ')) { $x += 'AVB_TAS_HWREAD_READ not in the SSOT' }
            return $x }   # the caller wraps it: @(& $tasFail)
        # B4 TAS off: hardware mode OFF and the schedule registers as at the start (exact).
        $ap = & $appl 'INTEL_CAP_TSN_TAS'; $d = @(); $f = @(& $tasFail); $obs = @()
        if ($f.Count -eq 0) {
            $mode = [int]$tas.HwMode
            $obs += "hw_mode=$(@($Ssot.TasHwMode.Keys | Where-Object { $Ssot.TasHwMode[$_] -eq $mode })[0])($mode)"
            if ($Ssot.TasHwMode.ContainsKey('TSN') -and $mode -eq $Ssot.TasHwMode['TSN']) { $d += 'TAS hardware mode TSN' }
            elseif (-not ($Ssot.TasHwMode.ContainsKey('OFF') -and $mode -eq $Ssot.TasHwMode['OFF'])) { $f += "TAS hardware mode $mode not readable as OFF or TSN" }
            if ($null -eq $stas -or -not $stas.Ok -or $null -eq $stas.Regs) { $f += 'TAS schedule registers: no start observation' }
            else {
                foreach ($r in 'qbvcyclet', 'qbvcyclet_s', 'stqt', 'endqt') {
                    $cv = @($tas.Regs.$r) -join ','; $sv = @($stas.Regs.$r) -join ','
                    if ($cv -cne $sv) { $d += "$r $sv -> $cv" }
                }
            }
        }
        & $add 'B4-TAS' $ap @{ Deviations = $d; Failed = $f } ((@($obs) + @($d) + @($f)) -join '; ') (& $applSrc 'INTEL_CAP_TSN_TAS' $ap)
        # B5a frame preemption off, documented bits: TQAVCTRL PREEMPT_ENA and every TXQCTL Preemptable bit clear (SSOT
        # fields, read by TAS_QUERY_HW; hw_read READ means every register valid). FP_CONFIG is B5b: B5a alone never shows
        # that frame preemption was cleaned up.
        $ap = & $appl 'INTEL_CAP_TSN_FP'; $d = @(); $f = @(& $tasFail); $u = @(); $obs = @()
        if ($f.Count -eq 0) {
            $pe = if ($fields.ContainsKey('TQAVCTRL_PREEMPT_ENA')) { $fields.TQAVCTRL_PREEMPT_ENA } else { $null }
            if ($null -eq $pe) { $u += "TQAVCTRL PREEMPT_ENA: no SSOT field for $fam" }
            elseif ([uint32]$tas.Regs.tqavctrl -band [uint32]$pe) { $d += "TQAVCTRL PREEMPT_ENA set (TQAVCTRL=$(& $hex $tas.Regs.tqavctrl))" }
            else { $obs += "TQAVCTRL PREEMPT_ENA clear (TQAVCTRL=$(& $hex $tas.Regs.tqavctrl))" }
            $pm = $fields.TXQCTL_PREEMPTABLE
            if ($null -eq $pm) { $u += "TXQCTL PREEMPTABLE: no SSOT field for $fam" }
            else {
                $q = 0; $set = @(foreach ($t in @($tas.Regs.txqctl)) { if ([uint32]$t -band [uint32]$pm) { "q$q" }; $q++ })
                if ($set.Count) { $d += "TXQCTL PREEMPTABLE set on $($set -join ',')" } else { $obs += 'TXQCTL PREEMPTABLE clear on every queue' }
            }
        }
        & $add 'B5a-FP-DOCUMENTED' $ap @{ Deviations = $d; Failed = $f; Unavailable = $u } ((@($obs) + @($d) + @($f) + @($u)) -join '; ') (& $applSrc 'INTEL_CAP_TSN_FP' $ap)
        # B5b, B7, B9: capability defined, no read-only query in the driver (design 7.2, 7.3).
        foreach ($p in @(@('B5b-FP-DRIVER', 'INTEL_CAP_TSN_FP', 'FP_CONFIG enable bit: no read-only driver query (Release; Debug raw read not used)'),
                         @('B7-PTM', 'INTEL_CAP_PCIe_PTM', 'PTM control bits in PCIe configuration space: no driver query'),
                         @('B9-EEE', 'INTEL_CAP_EEE', 'EEE configuration: no driver query (#406)'))) {
            $ap = & $appl $p[1]
            & $add $p[0] $ap @{ Unavailable = @($p[2]) } $p[2] (& $applSrc $p[1] $ap)
        }
        # B6, B10: no capability bit is defined for CBS, PFC or VLAN - applicability unknown, not unsupported (Q11).
        & $add 'B6-CBS' 'UNKNOWN' @{ Unavailable = @('queue shaping: only partly observable, no complete read-only query (#402)') } 'no complete read-only query (#402)' 'no capability bit defined for CBS'
        & $add 'B10-PFC-VLAN' 'UNKNOWN' @{ Unavailable = @('PFC and VLAN configuration: no driver query (#405, #407)') } 'no driver query (#405, #407)' 'no capability bit defined for PFC or VLAN'

        # B8 timestamp control: read registers as at the start (Q5, exact); neutral values undefined; SRRCTL1/2 not mapped.
        $ap = & $appl 'INTEL_CAP_BASIC_1588'; $d = @(); $f = @(); $n = @(); $u = @(); $obs = @()
        if ($noClock) { $f += $noClock }
        else {
            $regs = & $field $ce 'Registers'; $sregs = & $field $se 'Registers'; $seen = 0
            foreach ($r in 'TSYNCTXCTL', 'TSYNCRXCTL', 'RXPBSIZE', 'SRRCTL0', 'SRRCTL1', 'SRRCTL2', 'SRRCTL3') {
                $cv = & $field $regs $r; $sv = & $field $sregs $r
                if ($null -eq $cv -and $null -eq $sv) {
                    # Not in the snapshot request (SRRCTL1/2 have no AVB_HWREG id): skipped; a reported state is classified.
                    if ($null -ne (& $field (& $field $ce 'RegisterStates') $r)) { $m = & $regMiss $ce $r ''; if ($m.Unavailable) { $u += $m.Text } else { $f += $m.Text } }
                    continue
                }
                $seen++
                if ($null -eq $cv) { $m = & $regMiss $ce $r ''; if ($m.Unavailable) { $u += $m.Text } else { $f += $m.Text } }
                elseif (-not $se) { $f += "$r not read at the start" }
                elseif ($null -eq $sv) { $m = & $regMiss $se $r ' at the start'; if ($m.Unavailable) { $u += $m.Text } else { $f += $m.Text } }
                elseif ([uint32]$cv -ne [uint32]$sv) { $d += "$r $(& $hex $sv) -> $(& $hex $cv)" } else { $obs += "$r=$(& $hex $cv)" }
            }
            if ($seen -eq 0 -and @($u).Count -eq 0) { $f += "no timestamp control register read$(if ($ce.RegistersError) { ": $($ce.RegistersError)" })" }
            $n += 'neutral timestamp control values not defined (decision Q5)'
        }
        & $add 'B8-TS-CONTROL' $ap @{ Deviations = $d; Failed = $f; Unavailable = $u; Undefined = $n } ((@($obs) + @($d) + @($f) + @($u)) -join '; ') (& $applSrc 'INTEL_CAP_BASIC_1588' $ap)
        $out += $script:__pl
    }
    # Host predicates. B11: the test's process tree ended, the driver service runs; the driver's registry fault and hold values
    # (#461) have no readback here. B12: the network observer (#562) owns the management connection; not read at this boundary.
    $d = @(); $f = @(); $u = @('driver registry fault and hold values (#461): not read at this boundary')
    # A part the runner did not observe (no tree check after a normal exit, no service query in the sandbox) is missing readback.
    if ($HostState.ContainsKey('TreeEnded') -and $HostState.TreeEnded -eq $false) { $d += 'the test process tree did not end' } elseif (-not ($HostState.ContainsKey('TreeEnded') -and $HostState.TreeEnded -eq $true)) { $u += $(if ($HostState.ContainsKey('TreeWhy') -and $HostState.TreeWhy) { "process tree end not observed: $($HostState.TreeWhy)" } else { 'process tree end not observed' }) }
    if ($HostState.ContainsKey('ServiceRunning') -and $HostState.ServiceRunning -eq $false) { $d += 'driver service not running' } elseif (-not ($HostState.ContainsKey('ServiceRunning') -and $HostState.ServiceRunning -eq $true)) { $u += 'driver service state not observed' }
    $r = Resolve-AvbBaselineParts -Deviations $d -Failed $f -Unavailable $u
    $out += ,(New-AvbBaselinePredicate -Id 'B11-TEST-RESOURCES' -Scope 'host' -Adapter $null -Applicable $true -State $r.State -Cause $r.Cause -Observed ((@($d) + @($f) + @($u)) -join '; ') -Source 'runner process tree, Get-Service IntelAvbFilter' -Deviations @($d))
    $out += ,(New-AvbBaselinePredicate -Id 'B12-MANAGEMENT' -Scope 'host' -Adapter $null -Applicable $true -State 'NOT_VERIFIED' -Cause 'READBACK_UNAVAILABLE' `
                  -Observed 'management connection: observed by the network observer (#562), not read at this boundary' -Source 'design 7.4 B12')
    return $out
}

# What the reset rule (design 7.5, decision Q12) would do with one list of predicates: NOT_REQUIRED only when every predicate
# that is required (YES or UNKNOWN) is HEALTHY; otherwise REQUIRED, with confirmed deviations and missing verification named
# apart (id@adapter key). It decides nothing about the gate.
function Get-AvbRecoveryNeed {
    param([object[]]$Predicates = @())
    $req = @($Predicates | Where-Object { $_ -and [string]$_.required -cne 'NO' })
    $conf = @($req | Where-Object { $_.state -ceq 'UNHEALTHY' } | ForEach-Object { "$($_.id)@$(Get-AvbBaselineKey $_)" })
    $unv = @($req | Where-Object { $_.state -ceq 'NOT_VERIFIED' } | ForEach-Object { "$($_.id)@$(Get-AvbBaselineKey $_)" })
    if ($conf.Count -eq 0 -and $unv.Count -eq 0) { return [pscustomobject]@{ Decision = 'NOT_REQUIRED'; Confirmed = @(); Unverified = @(); Reason = "every required predicate healthy ($($req.Count))" } }
    $why = @(); if ($conf.Count) { $why += "confirmed deviation: $($conf -join ', ')" }; if ($unv.Count) { $why += "not verified: $($unv -join ', ')" }
    return [pscustomobject]@{ Decision = 'REQUIRED'; Confirmed = $conf; Unverified = $unv; Reason = ($why -join '; ') }
}

# Problems of the parts of one recovery decision (P-e): each names its predicate, is eligible true or false, and gives its reason.
function Get-AvbDecisionPartProblems {
    param([object[]]$Parts = @())
    $out = @()
    foreach ($pt in @($Parts | Where-Object { $null -ne $_ })) {
        $get = { param([string]$n) if ($pt -is [System.Collections.IDictionary]) { if ($pt.Contains($n)) { $pt[$n] } } elseif ($pt.PSObject.Properties[$n]) { $pt.$n } }
        $id = [string](& $get 'predicate')
        if (-not $id) { $out += 'decision part without a predicate'; continue }
        if ((& $get 'eligible') -isnot [bool]) { $out += "decision part '$id' eligible '$(& $get 'eligible')' is not true or false" }
        if (-not [string](& $get 'reason')) { $out += "decision part '$id' without a reason" }
    }
    return $out
}

# The deviation parts of one predicate entry (a live entry or one read back from a journal); empty when it has none.
function Get-AvbPredicateDeviations {
    param($P)
    if ($null -eq $P) { return @() }
    $has = if ($P -is [System.Collections.IDictionary]) { $P.Contains('deviations') } else { [bool]$P.PSObject.Properties['deviations'] }
    if (-not $has) { return @() }
    return @($P.deviations | Where-Object { $_ } | ForEach-Object { [string]$_ })
}

# Evidence of a recoverable condition for an adapter whose observation failed (design 7.5 P-b, decided 2026-12-31): the driver
# reports the adapter's hardware as not ready (STATUS_DEVICE_NOT_READY, read as Win32 21) while PnP shows the adapter present and
# administratively up, or PnP enumerates the adapter (present, up) but the driver does not. The evidence text, or $null. Reads
# only the observation it is given; never a model or adapter list.
function Get-AvbRecoverableEvidence {
    param($State, $Adapter)
    if ($null -eq $State -or $null -eq $Adapter) { return $null }
    $get = { param($o, [string]$n) if ($o -is [System.Collections.IDictionary]) { $o[$n] } elseif ($null -ne $o -and $o.PSObject.Properties[$n]) { $o.$n } else { $null } }
    $inst = [string](& $get $Adapter 'instance'); $luid = [string](& $get $Adapter 'luid')
    if (-not $inst) { return $null }
    $pnp = @(& $get $State 'Adapters') | Where-Object { $_ -and [string]$_.InstanceId -ceq $inst } | Select-Object -First 1
    if (-not $pnp -or [int]$pnp.Problem -ne 0 -or [string]$pnp.AdminStatus -cne 'Up') { return $null }
    $ce = if ($luid) { @(& $get $State 'Clock') | Where-Object { $_ -and [string]$_.Luid -ceq $luid } | Select-Object -First 1 } else { $null }
    if ($ce -and -not $ce.Ok -and [string]$ce.Error -match '\(Win32 21\)') { return "the driver reports the hardware not ready ($($ce.Error)) while PnP shows the adapter present and enabled" }
    $row = @((ConvertTo-AvbHardwareObservation -State $State -Phase 'end').adapters) | Where-Object { [string]$_.instance -ceq $inst } | Select-Object -First 1
    # Only with the filter binding enabled: without a binding the driver cannot enumerate the adapter, which is a missing
    # binding (its own operation, option A), not a driver-readiness condition (operator 2026-12-31).
    if ($row -and $row.enumeratedByDriver -eq $false -and [string]$pnp.FilterBound -ceq 'True') { return 'PnP enumerates the adapter (present, enabled, filter bound) but the driver does not' }
    return $null
}

# The reset rule for one boundary (design 7.5, Q12 revised by the operator 2026-12-31, P-a to P-e; 7.6). Pure: from the
# predicates of the observation (after the bounded repeat of P-b, done by the caller) and that observation's state.
#   Parts: one entry per deviation part of an UNHEALTHY required predicate and per NOT_VERIFIED required predicate, with
#     eligible true/false and the reason (P-e), apart from health: the decision never changes a predicate.
#   UNHEALTHY part of an adapter predicate: eligible, unless P-c suppresses that exact part (Suppressed["id@key|part"] = the
#     evidence of a settled, independently observed reset in this session that showed it again; another value is another
#     key) or the adapter carries the management connection (P-d, Conditions.ManagementKeys). A host predicate has no
#     adapter restoration.
#   NOT_VERIFIED: READBACK_UNAVAILABLE never (a reset cannot verify it), NEUTRAL_UNDEFINED never (P-a), OBSERVATION_FAILED
#     only with evidence of a recoverable condition (P-b, Get-AvbRecoverableEvidence).
#   Option A (operator 2026-12-31): an adapter whose B1 was already UNHEALTHY at the session start (disabled there) is never
#     enabled or bound by the runner: none of its parts is eligible; B1 stays UNHEALTHY. An adapter disabled during the tests
#     stays eligible. A B2 part (binding disabled, not enumerated) is never eligible: no supported operation restores a
#     binding here, and an adapter reset is not assumed to rebind.
#   B2: a disabled binding is never eligible; 'not enumerated by the driver' only with driver-readiness evidence (binding
#     enabled, adapter present and up; Get-AvbRecoverableEvidence). Option A covers B2 already UNHEALTHY at the start (unbound).
#   7.6 (Conditions.TreeEnded false, LockHeld false, Unsettled text, LiveOperation text) and P-d (ManagementUnresolved text):
#     no part is eligible.
#   Decision: REQUIRED when a part is eligible (Targets = its adapters); NOT_POSSIBLE when a restoration is needed (an
#   unhealthy part, or an evidenced observation failure) but none is eligible; NOT_REQUIRED otherwise, also when required
#   predicates stay NOT_VERIFIED: that is no verified healthy baseline, and the reason says so.
function Get-AvbRecoveryDecision {
    param([object[]]$Predicates = @(), $State, [hashtable]$Suppressed = @{}, [hashtable]$Conditions = @{})
    $req = @($Predicates | Where-Object { $_ -and [string]$_.required -cne 'NO' })
    $mgmt = if ($Conditions.ContainsKey('ManagementKeys')) { @($Conditions.ManagementKeys | Where-Object { $_ } | ForEach-Object { [string]$_ }) } else { @() }
    $parts = [System.Collections.Generic.List[object]]::new(); $needed = 0
    # Option A: B1 already UNHEALTHY at the start = disabled there; B2 UNHEALTHY at the start with its binding disabled there =
    # unbound. The runner leaves such an adapter as found. B2 UNHEALTHY at the start only because the driver did not enumerate a
    # bound, enabled adapter is driver readiness, a pre-existing deviation under P-c (PR #606 review r5116041415). Without
    # recorded start deviations the start binding is unknown: treated as unbound (fail-closed).
    $unboundAtStart = { param($B) $has = if ($B -is [System.Collections.IDictionary]) { $B.Contains('startDeviations') } else { [bool]$B.PSObject.Properties['startDeviations'] }
                        (-not $has) -or (@($B.startDeviations) -ccontains 'IntelAvbFilter binding disabled') }
    $offAtStart = @{}
    foreach ($b in @($req | Where-Object { [string]$_.startState -ceq 'UNHEALTHY' -and ([string]$_.id -ceq 'B1-ENABLED' -or ([string]$_.id -ceq 'B2-FILTER' -and (& $unboundAtStart $_))) } | Sort-Object { [string]$_.id } -Descending)) {
        $offAtStart[(Get-AvbBaselineKey $b)] = $(if ([string]$b.id -ceq 'B1-ENABLED') { 'the adapter was disabled at the session start: the runner never enables or binds an adapter it found disabled (option A)' }
                                                 else { 'the adapter was unbound at the session start (B2): the runner never binds or resets an adapter it found unbound (option A)' }) }
    # ... and only with that evidence (r5122977501): what was not read at the start may have been disabled or unbound there.
    foreach ($ak in @($req | Where-Object { [string]$_.scope -cne 'host' } | ForEach-Object { Get-AvbBaselineKey $_ } | Select-Object -Unique)) {
        if ($offAtStart.ContainsKey($ak)) { continue }
        $noEv = @(foreach ($q in @(@('B1-ENABLED', 'administrative state'), @('B2-FILTER', 'filter binding'))) {
            $b = @($req | Where-Object { [string]$_.id -ceq $q[0] -and (Get-AvbBaselineKey $_) -ceq $ak }) | Select-Object -First 1
            $ev = if ($b -is [System.Collections.IDictionary]) { [string]$b['startEvidence'] } elseif ($b -and $b.PSObject.Properties['startEvidence']) { [string]$b.startEvidence } else { '' }
            if ($ev -cnotin 'ENABLED', 'DISABLED') { $q[1] } })
        if ($noEv.Count) { $offAtStart[$ak] = "$($noEv -join ' and ') of the adapter at the session start not observed: it may have been disabled or unbound there, and the runner never enables or binds such an adapter (option A)" }
    }
    $bindWhy = 'filter binding: no supported operation restores it here, and an adapter reset is not assumed to rebind (option A)'
    $newPart = { param($P, [string]$Key, $Dev, [bool]$Eligible, [bool]$Need, [string]$Why)
        $parts.Add([ordered]@{ predicate = [string]$P.id; adapter = $Key; state = [string]$P.state; cause = $P.cause; deviation = $Dev; needed = $Need; eligible = $Eligible; reason = $Why }) }
    foreach ($p in $req) {
        $key = Get-AvbBaselineKey $p; $isHost = ([string]$p.scope -ceq 'host')
        if ($p.state -ceq 'UNHEALTHY') {
            $devs = @(Get-AvbPredicateDeviations $p); if ($devs.Count -eq 0) { $devs = @([string]$p.observed) }   # a step 3 record has no parts
            foreach ($dv in $devs) {
                $needed++
                if ($isHost) { & $newPart $p $key $dv $false $true 'host predicate: no adapter restoration applies'; continue }
                if ($offAtStart.ContainsKey($key)) { & $newPart $p $key $dv $false $true $offAtStart[$key]; continue }
                $sk = "$($p.id)@$key|$dv"
                if ($Suppressed.ContainsKey($sk)) { & $newPart $p $key $dv $false $true "P-c: the same deviation part came back after a settled, independently observed reset: $($Suppressed[$sk])"; continue }
                if ([string]$p.id -ceq 'B2-FILTER') {   # a missing binding is not a driver-readiness condition (operator 2026-12-31)
                    $ev = if ($dv -ceq 'not enumerated by the driver') { Get-AvbRecoverableEvidence -State $State -Adapter $p.adapter } else { $null }
                    if (-not $ev) { & $newPart $p $key $dv $false $true $bindWhy; continue }
                    if ($mgmt -ccontains $key) { & $newPart $p $key $dv $false $true "driver readiness: $ev; the adapter carries the management connection: no reset (P-d, pending Q3)"; continue }
                    & $newPart $p $key $dv $true $true "driver readiness: $ev (P-b)"; continue
                }
                if ($mgmt -ccontains $key) { & $newPart $p $key $dv $false $true 'the adapter carries the management connection: no reset (P-d, pending Q3)'; continue }
                & $newPart $p $key $dv $true $true 'confirmed deviation (Q12)'
            }
            continue
        }
        if ($p.state -cne 'NOT_VERIFIED') { continue }
        switch ([string]$p.cause) {
            'READBACK_UNAVAILABLE' { & $newPart $p $key $null $false $false 'readback unavailable: a reset cannot be shown to restore it (Q12); stays NOT_VERIFIED' }
            'NEUTRAL_UNDEFINED'    { & $newPart $p $key $null $false $false 'no neutral value defined (Q5): no reset on its own (P-a); stays NOT_VERIFIED' }
            default {
                $ev = if ($isHost) { $null } else { Get-AvbRecoverableEvidence -State $State -Adapter $p.adapter }
                if (-not $ev) { & $newPart $p $key $null $false $false 'observation failed, no evidence of a recoverable condition (P-b); stays NOT_VERIFIED'; break }
                $needed++
                if ($offAtStart.ContainsKey($key)) { & $newPart $p $key $null $false $true "observation failed, $ev; $($offAtStart[$key])"; break }
                if ($mgmt -ccontains $key) { & $newPart $p $key $null $false $true "observation failed, $ev; the adapter carries the management connection: no reset (P-d, pending Q3)"; break }
                & $newPart $p $key $null $true $true "observation failed after one repeat; evidence of a recoverable condition: $ev (P-b)"
            }
        }
    }
    $block = @()
    if ($Conditions.ContainsKey('TreeEnded') -and $Conditions.TreeEnded -eq $false) { $block += 'the test process tree has not ended (7.6)' }
    if ($Conditions.ContainsKey('LockHeld') -and $Conditions.LockHeld -eq $false) { $block += 'the HIL lock is no longer held by this run (7.6)' }
    if ($Conditions.ContainsKey('Unsettled') -and $Conditions.Unsettled) { $block += "an earlier disable or enable has not settled: $($Conditions.Unsettled) (7.6)" }
    if ($Conditions.ContainsKey('LiveOperation') -and $Conditions.LiveOperation) { $block += "$($Conditions.LiveOperation) (7.6, quiescence)" }
    if ($Conditions.ContainsKey('ManagementUnresolved') -and $Conditions.ManagementUnresolved) { $block += "management interface not resolved: $($Conditions.ManagementUnresolved) (P-d: no reset while it may be a test adapter)" }
    if ($block) { foreach ($pt in $parts) { if ($pt.eligible) { $pt.eligible = $false; $pt.reason = "$($pt.reason); not attempted: $($block -join '; ')" } } }
    $elig = @($parts | Where-Object { $_.eligible })
    $loc = { param($x) "$($x.predicate)@$($x.adapter)$(if ($x.deviation) { " ($($x.deviation))" })" }
    $conf = @($req | Where-Object { $_.state -ceq 'UNHEALTHY' } | ForEach-Object { "$($_.id)@$(Get-AvbBaselineKey $_)" })
    $unv = @($req | Where-Object { $_.state -ceq 'NOT_VERIFIED' } | ForEach-Object { "$($_.id)@$(Get-AvbBaselineKey $_)" })
    if ($elig.Count) {
        $targets = @($elig | ForEach-Object { [string]$_.adapter } | Select-Object -Unique)
        $why = "one bounded reset of $($targets -join ', '): $($elig.Count) eligible part(s): $((@($elig | ForEach-Object { & $loc $_ })) -join ', ')"
        $no = @($parts | Where-Object { -not $_.eligible -and $_.needed }); if ($no.Count) { $why += "; needed but not eligible: $((@($no | ForEach-Object { & $loc $_ })) -join ', ')" }
        return [pscustomobject]@{ Decision = 'REQUIRED'; Reason = $why; Parts = @($parts); Targets = $targets; Confirmed = $conf; Unverified = $unv }
    }
    if ($needed) {
        $no = @($parts | Where-Object { $_.needed })
        $why = "restoration needed, no eligible action: $((@($no | ForEach-Object { "$(& $loc $_): $($_.reason)" })) -join '; ')"
        return [pscustomobject]@{ Decision = 'NOT_POSSIBLE'; Reason = $why; Parts = @($parts); Targets = @(); Confirmed = $conf; Unverified = $unv }
    }
    $why = if ($unv.Count) { "no restoration: $($unv.Count) required predicate(s) not verified ($((@($parts | Group-Object { $_.cause } | ForEach-Object { "$($_.Name) $($_.Count)" })) -join ', ')); a reset cannot verify them, they stay NOT_VERIFIED" } else { "every required predicate healthy ($($req.Count))" }
    return [pscustomobject]@{ Decision = 'NOT_REQUIRED'; Reason = $why; Parts = @($parts); Targets = @(); Confirmed = $conf; Unverified = $unv }
}

# The restoration memory of a session (design 7.5 P-c, 7.6), shared by the live boundary (Invoke-AvbBaselineRestoration) and its
# rebuild from earlier journals of the same session (Restore-AvbRestorationMemory). Keys: "predicate@adapter|deviation part".
function Get-AvbPredicatePartKeys {
    param([object[]]$Preds = @())
    $h = @{}; foreach ($q in @($Preds | Where-Object { $_ })) { foreach ($d in @(Get-AvbPredicateDeviations $q)) { $h["$($q.id)@$(Get-AvbBaselineKey $q)|$d"] = $true } }; $h
}
# P-c: the memory of a part ends only where readback establishes that it cleared or changed (PR #606 review r5121722964): its
# predicate is HEALTHY (every part read, none deviating) or no longer applicable. A predicate that was not read (NOT_VERIFIED) or
# is missing shows nothing about the part; an UNHEALTHY one without it does not say that the part was read (a predicate keeps no
# per-part readback) - the memory stays. A different deviation of the part is a key of its own, not suppressed.
function Limit-AvbRestorationMemory {
    param([Parameter(Mandatory = $true)][hashtable]$Session, [object[]]$Preds = @())
    if (-not $Session.ContainsKey('Suppressed') -or $null -eq $Session['Suppressed']) { $Session['Suppressed'] = @{} }
    $clear = @{}
    foreach ($q in @($Preds | Where-Object { $_ })) {
        $ap = if ($q -is [System.Collections.IDictionary]) { $q['applicable'] } else { $q.applicable }
        if ([string]$q.state -ceq 'HEALTHY' -or ($ap -is [bool] -and -not $ap)) { $clear["$($q.id)@$(Get-AvbBaselineKey $q)"] = $true }
    }
    foreach ($k in @($Session['Suppressed'].Keys)) { if ($clear.ContainsKey(($k -split '\|', 2)[0])) { $Session['Suppressed'].Remove($k) } }
}
# P-c: an eligible part of a target whose reset completed and settled, shown again by the independent observation after it.
# Attempts: @{ Key; Ok; Settled; Seq }.
function Add-AvbRestorationMemory {
    param([Parameter(Mandatory = $true)][hashtable]$Session, [object[]]$Parts = @(), [object[]]$Attempts = @(), [object[]]$FinalPreds = @(), [string]$Boundary = '')
    if (-not $Session.ContainsKey('Suppressed') -or $null -eq $Session['Suppressed']) { $Session['Suppressed'] = @{} }
    $again = Get-AvbPredicatePartKeys -Preds $FinalPreds
    foreach ($pt in @($Parts | Where-Object { $_ -and $_.eligible -and $_.deviation })) {
        $a = @($Attempts | Where-Object { $_ -and [string]$_.Key -ceq [string]$pt.adapter }) | Select-Object -First 1
        $k = "$($pt.predicate)@$($pt.adapter)|$($pt.deviation)"
        if ($a -and $a.Ok -and $a.Settled -and $again.ContainsKey($k)) { $Session['Suppressed'][$k] = "reset of $($pt.adapter) at $Boundary (attempt record $($a.Seq)) completed, settled and was re-observed with the same deviation" }
    }
}

# The memory of the session's earlier suites (PR #606 review r5116041394): P-c and the unsettled stop hold for the whole session
# (design 7.5, 7.6), but each suite runs in its own process (hil.yml: HardwareUnit, then HardwareIntegration, one session id).
# Rebuilt by replaying, in the order of their records, the baseline records of every journal (*.journal_*.jsonl) under Dir whose
# posttest names this session (StartReference, "session <id>") and that was written before Before (this run's start): nothing of
# another session and nothing of this run. Per journal: its last posttest limits the memory; a REQUIRED decision's attempts map to
# its targets in order (the boundary writes one attempt per target, in that order); an attempt that did not settle sets Unsettled
# (the first one found), with or without its decision record; its baseline-final after the attempts teaches P-c - the same rules as the live boundary. The session
# record is never changed. Returns @{ Journals (replayed); Unsettled; Suppressed (count); Problems (unreadable journals) }.
function Restore-AvbRestorationMemory {
    param([Parameter(Mandatory = $true)][hashtable]$Session, [Parameter(Mandatory = $true)][string]$Dir, [Parameter(Mandatory = $true)][string]$StartReference,
          [string]$Before = '')
    if (-not $Session.ContainsKey('Suppressed') -or $null -eq $Session['Suppressed']) { $Session['Suppressed'] = @{} }
    $out = @{ Journals = 0; Unsettled = ''; Suppressed = 0; Problems = @(); Live = @() }
    if (-not (Test-Path -LiteralPath $Dir)) { return $out }
    $bUtc = if ($Before) { [datetime]::Parse($Before, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() } else { $null }
    $list = @(); $unknown = @(); $ends = @(); $lastBl = [datetime]::MinValue
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Recurse -File -ErrorAction Stop | Where-Object { $_.Name -like '*.journal_*.jsonl' })) {
        # Record by record: an interrupted write leaves the valid records before it (PR #606 review r5118331043); the rest is
        # reported as incomplete, never silently dropped.
        $lines = try { @(Get-Content -LiteralPath $f.FullName -ErrorAction Stop) } catch { $out.Problems += "$($f.Name): not readable: $($_.Exception.Message)"; continue }
        $recs = @(); $ln = 0
        foreach ($l in $lines) {
            $ln++; if (-not $l.Trim()) { continue }
            try { $recs += ($l | ConvertFrom-Json) } catch { $out.Problems += "$($f.Name): incomplete from line ${ln} of $($lines.Count) (not parsed: $($_.Exception.Message -replace '\s+', ' ')); the $($recs.Count) record(s) before it are used"; break }
        }
        # The suite-end record of an earlier suite (Add-AvbSuiteEndState), in the journal of the last test it started.
        foreach ($e in @($recs | Where-Object { $_.PSObject.Properties['kind'] -and [string]$_.kind -ceq 'hardware' -and $_.PSObject.Properties['phase'] -and [string]$_.phase -ceq 'end' -and
                                                $_.PSObject.Properties['startReference'] -and [string]$_.startReference -ceq $StartReference })) {
            $eu = [datetime]::MinValue
            if (-not [datetime]::TryParse([string]$e.utc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$eu)) { $out.Problems += "$($f.Name): suite-end record without a readable time, not used"; continue }
            if (-not $bUtc -or $eu.ToUniversalTime() -lt $bUtc) { $ends += [pscustomobject]@{ Utc = $eu.ToUniversalTime(); Name = $f.Name; Rec = $e } }
        }
        $bl = @($recs | Where-Object { $_.PSObject.Properties['origin'] -and $_.origin -and [string]$_.origin.type -ceq 'baseline' } | Sort-Object { [int]$_.seq })
        $pts = @($bl | Where-Object { [string]$_.kind -ceq 'posttest' })
        if ($pts.Count -eq 0 -or [string]$pts[0].startReference -cne $StartReference) { continue }
        # A journal of this session without a readable time (PR #606 review r5121722936): a replay problem, never an exception
        # that aborts the next suite's start. Its place in the session is unknown, so the restoration state is too (below).
        $utc0 = if ($bl[0].PSObject.Properties['utc']) { [string]$bl[0].utc } else { '' }
        $first = [datetime]::MinValue
        if (-not [datetime]::TryParse($utc0, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$first)) {
            $out.Problems += "$($f.Name): record utc '$utc0' is not a time, the journal's place in the session is unknown"; $unknown += $f.Name; continue
        }
        $first = $first.ToUniversalTime()
        if ($bUtc -and $first -ge $bUtc) { continue }
        $list += [pscustomobject]@{ First = $first; Name = $f.Name; Records = $bl }
        foreach ($b in $bl) { $bt = [datetime]::MinValue
            if ($b.PSObject.Properties['utc'] -and [datetime]::TryParse([string]$b.utc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$bt) -and $bt.ToUniversalTime() -gt $lastBl) { $lastBl = $bt.ToUniversalTime() } }
    }
    foreach ($j in @($list | Sort-Object First)) {
      # One journal's malformed records end its replay only (r5121722936): the history before it stays, the state becomes unknown.
      try {
        $bl = $j.Records; $out.Journals++
        $boundary = [string]$bl[0].program
        # Processes a test of the earlier suite left running after its normal exit (PR #606 review r5118434306): a live
        # operation for this suite while they run (Get-AvbHilLiveConflict re-checks PID + start time before each use).
        foreach ($p in @($bl | Where-Object { [string]$_.kind -ceq 'posttest' -and $_.PSObject.Properties['survivors'] })) {
            foreach ($s in @($p.survivors | Where-Object { $_ })) { $out.Live += ,([ordered]@{ pid = [int]$s.pid; name = [string]$s.name; startTimeUtc = [string]$s.startTimeUtc; notAfterUtc = ''; origin = "$boundary (earlier suite of this session, $(if ($s.PSObject.Properties['ownership'] -and [string]$s.ownership -cne 'invocation') { "a process of $($s.ownership) origin" } else { 'exited, process left running' }))" }) }
        }
        Limit-AvbRestorationMemory -Session $Session -Preds @(@($bl | Where-Object { [string]$_.kind -ceq 'posttest' })[-1].predicates)
        # An attempt that did not settle stops further resets whether or not its decision record was written (PR #606 review
        # r5118610278): a failed append of the decision must not hide it. Only the target mapping and P-c need the decision.
        $ar = @($bl | Where-Object { [string]$_.kind -ceq 'recovery-attempt' })
        foreach ($a in $ar) {
            if ($a.settled -ne $true -and -not $Session['Unsettled']) { $Session['Unsettled'] = "$($a.action) at $boundary did not settle: $($a.nativeResult) (earlier suite of this session, $($j.Name))" }
        }
        # An observation of that boundary that did not return (PR #606 review r5116041431): the same stop for the session.
        foreach ($b in @($bl | Where-Object { $_.PSObject.Properties['stalled'] -and [string]$_.stalled })) {
            if (-not $Session['Unsettled']) { $Session['Unsettled'] = "an observation at $boundary did not return: $($b.stalled) (earlier suite of this session, $($j.Name))" }
        }
        $dec = @($bl | Where-Object { [string]$_.kind -ceq 'recovery-decision' }) | Select-Object -First 1
        if (-not $dec -or [string]$dec.decision -cne 'REQUIRED') { continue }
        $tg = @($dec.targets); $atts = @()
        for ($i = 0; $i -lt $ar.Count; $i++) {
            $a = $ar[$i]
            $atts += [pscustomobject]@{ Key = $(if ($i -lt $tg.Count) { [string]$tg[$i] } else { '' }); Ok = ($a.ok -eq $true); Settled = ($a.settled -eq $true); Seq = $a.seq }
        }
        # The handover observation (a later baseline-final, PR #606 review r5121170830) teaches P-c nothing: the live boundary learns
        # from its own final observation only.
        $fin = @($bl | Where-Object { [string]$_.kind -ceq 'baseline-final' -and -not $_.PSObject.Properties['handover'] }) | Select-Object -Last 1
        # A target without its attempt record (PR #606 reviews r5118331076, r5118434336): the suite ended inside the boundary, or
        # the record was not written. An attempt is written when its reset returns, so that reset's outcome is unknown: not
        # settled (7.6) - also when a later baseline-final exists, which does not show the reset completed.
        if ($ar.Count -lt $tg.Count -and -not $Session['Unsettled']) {
            $Session['Unsettled'] = "reset of $($tg[$ar.Count]) at $boundary has no completion record: the suite ended or the journal was not written during the boundary, its outcome is unknown (earlier suite of this session, $($j.Name))"
        }
        if ($fin) { Add-AvbRestorationMemory -Session $Session -Parts @($dec.parts) -Attempts $atts -FinalPreds @($fin.predicates) -Boundary $boundary }
      } catch { $out.Problems += "$($j.Name): not replayable: $($_.Exception.Message -replace '\s+', ' ')"; $unknown += $j.Name }
    }
    if ($unknown.Count -and -not $Session['Unsettled']) {
        $Session['Unsettled'] = "the restoration state of the earlier suites of this session is unknown: $(@($unknown) -join ', ') could not be replayed"
    }
    # Process ownership across suites (7.6; PR #606 review r5121722943). A runner's job ends with its runner, so a process that a
    # left-over of the earlier suite starts later is in no job this runner can read. Only a suite-end record after every boundary
    # of the earlier suites that shows an empty job is evidence of quiescence; anything else blocks the resets of this session
    # (Session Quiescence, in the decision's conditions). It is no live operation by itself and blocks no test. The last record
    # decides: it carries what its suite had taken over as unknown.
    if ($list.Count -or $ends.Count) {
        $end = @($ends | Sort-Object Utc) | Select-Object -Last 1
        foreach ($e in @($ends | Where-Object { $_.Rec.PSObject.Properties['stalled'] -and [string]$_.Rec.stalled })) {
            if (-not $Session['Unsettled']) { $Session['Unsettled'] = "an observation of an earlier suite of this session did not return: $($e.Rec.stalled) ($($e.Name))" } }
        # The adapters that suite saw as management (Get-AvbSessionManagement) stay protected in the whole session.
        foreach ($m in @($ends | Where-Object { $_.Rec.PSObject.Properties['management'] } | ForEach-Object { @($_.Rec.management) } | Where-Object { $_ -and [string]$_.key })) {
            if ($null -eq $Session['Management']) { $Session['Management'] = @{} }
            if (-not $Session['Management'].ContainsKey([string]$m.key)) { $Session['Management'][[string]$m.key] = [string]$m.seen }
        }
        $qz = if ($end -and $end.Utc -ge $lastBl -and $end.Rec.PSObject.Properties['quiescence']) { $end.Rec.quiescence } else { $null }
        if (-not $qz) { $Session['Quiescence'] = 'no suite-end record of an earlier suite of this session after its last boundary (it ended early): whether a process it started still runs is unknown' }
        elseif (-not ($qz.PSObject.Properties['ok'] -and $qz.ok -is [bool] -and $qz.ok)) {
            $Session['Quiescence'] = "a process of an earlier suite of this session may still run, or one it started since: $($qz.detail)"
            foreach ($s in @($qz.running | Where-Object { $_ })) {
                if (@($out.Live | Where-Object { [int]$_.pid -eq [int]$s.pid -and [string]$_.startTimeUtc -ceq [string]$s.startTimeUtc }).Count) { continue }
                $out.Live += ,([ordered]@{ pid = [int]$s.pid; name = [string]$s.name; startTimeUtc = [string]$s.startTimeUtc; notAfterUtc = ''; origin = 'the end of an earlier suite of this session (process left running)' }) }
        }
    }
    $out.Unsettled = [string]$Session['Unsettled']; $out.Suppressed = $Session['Suppressed'].Count
    return $out
}

# One restoration boundary (design 7.5, 8; WP3 step 4, #593): observation, the reset rule's decision, at most one bounded reset per
# target adapter, and an independent observation after it. Injected, so the sequence is testable without hardware: Observe {} ->
# state; Classify { param($State) } -> predicates; Reset { param($Key, $Adapter, $State) } -> @{ Action; Ok; NativeResult; Settled;
# DurationMs; Detail } (the runner passes Get-AvbHilState and its bounded adapter reset). Session: the run's memory, Suppressed
# (P-c parts) and Unsettled (7.6). Records into the journal of the test that just ended (origin baseline): posttest (a second one
# with repeatOf when P-b repeats a failed observation once), recovery-decision, one recovery-attempt per reset, baseline-final.
#   - Only baseline-final after an attempt is a new observation (E2); without an attempt it names the posttest it repeats.
#   - A reset is never repeated in the boundary. A throwing reset is a failed, unsettled attempt. A reset that does not settle
#     (E6) blocks every further attempt in the session (7.6), the remaining targets of this boundary included: each gets a
#     recovery-attempt record with nothing sent and the reason (operator 2027-01-01); it teaches P-c nothing.
#   - P-c: a part of a target that the independent observation shows again after a completed, settled reset is remembered with
#     that evidence; the memory of a part ends at a posttest that no longer shows it. Nothing outlives the session.
# Changes no verdict, exit code or dispatch. Returns the decision, the final predicates, the attempts and FinalState: the
# observed state of baseline-final (after an attempt the new observation, the runner's next comparison reference).
function Invoke-AvbBaselineRestoration {
    param([Parameter(Mandatory = $true)]$Report, [Parameter(Mandatory = $true)][scriptblock]$Observe, [Parameter(Mandatory = $true)][scriptblock]$Classify,
          [Parameter(Mandatory = $true)][scriptblock]$Reset, [hashtable]$Session = @{}, [hashtable]$Conditions = @{}, [string]$Boundary = '',
          [System.Collections.IDictionary]$Extra = @{}, [object[]]$Survivors = @())
    if (-not $Session.ContainsKey('Suppressed') -or $null -eq $Session['Suppressed']) { $Session['Suppressed'] = @{} }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # An observation that did not return within its bound (the runner's is bounded, PR #606 review r5116041431) is recorded as
    # such (stalled), and no further reset follows in this session: a device query of this process may still be running (7.6).
    $look = { $t0 = $sw.ElapsedMilliseconds; $s = & $Observe; $t1 = $sw.ElapsedMilliseconds; $pl = @(& $Classify $s)
              $stl = if ($s -is [System.Collections.IDictionary]) { [string]$s['Stalled'] } elseif ($null -ne $s -and $s.PSObject.Properties['Stalled']) { [string]$s.Stalled } else { '' }
              if ($stl -and -not $Session['Unsettled']) { $Session['Unsettled'] = "an observation at $Boundary did not return: $stl; no further reset in this session" }
              [pscustomobject]@{ State = $s; Preds = $pl; ObsMs = [int]($t1 - $t0); ClsMs = [int]($sw.ElapsedMilliseconds - $t1); Stalled = $stl } }
    $ex = { param([System.Collections.IDictionary]$More) $x = [ordered]@{}; foreach ($k in @($Extra.Keys)) { $x[$k] = $Extra[$k] }; foreach ($k in @($More.Keys)) { $x[$k] = $More[$k] }; $x }
    $sx = { param($Obs, [System.Collections.IDictionary]$More) if ($Obs.Stalled) { $More.stalled = $Obs.Stalled }; $More }
    # baseline-final of a boundary whose journal missed a write (PR #606 review r5118434359): still written (the observation of
    # hardware a reset may have touched, E2), marked incomplete, so it never reads as a completed restoration.
    $fx = { param([System.Collections.IDictionary]$More)
        $x = & $ex $More
        if ($Report.WriteFailed) { $x.incomplete = "journal $($Report.Journal) not written completely during this boundary: a posttest, decision or attempt record may be missing; this observation shows the adapters' state, not a completed restoration" }
        $x }

    $o = & $look
    $px = & $sx $o ([ordered]@{ observationMs = $o.ObsMs; classificationMs = $o.ClsMs })
    # A condition query that did not return (the management observation, PR #606 review r5121170858): the same session stop, in
    # the posttest record for later suites.
    $cstl = if ($Conditions.ContainsKey('Stalled')) { [string]$Conditions['Stalled'] } else { '' }
    if ($cstl) {
        if (-not $Session['Unsettled']) { $Session['Unsettled'] = "$cstl at $Boundary; no further reset in this session" }
        $px.stalled = (@($(if ($px.Contains('stalled')) { $px.stalled }), $cstl) | Where-Object { $_ }) -join '; '
    }
    if (@($Survivors | Where-Object { $_ }).Count) { $px.survivors = @($Survivors | Where-Object { $_ }) }   # carried to later suites (r5118434306)
    # Not observed, and no observation of this session names an adapter: which adapter predicates apply is unknown - said so.
    $oOk = if ($o.State -is [System.Collections.IDictionary]) { $o.State['Ok'] -eq $true } else { $null -ne $o.State -and $o.State.Ok -eq $true }
    if (-not $oOk -and -not @($o.Preds | Where-Object { $_ -and [string]$_.scope -ceq 'adapter' }).Count) {
        $oe = if ($o.Stalled) { "did not return: $($o.Stalled)" } elseif ($o.State -is [System.Collections.IDictionary]) { [string]$o.State['Error'] } elseif ($o.State) { [string]$o.State.Error } else { 'no state' }
        $px.adaptersUnknown = "the adapter state was not observed ($oe) and no observation of this session names a test adapter: which adapter predicates apply is unknown"
    }
    Write-AvbBaselinePredicates -Report $Report -Kind 'posttest' -Predicates $o.Preds -Extra (& $ex $px)
    $postSeq = $Report.Seq
    $failed = @($o.Preds | Where-Object { [string]$_.required -cne 'NO' -and $_.state -ceq 'NOT_VERIFIED' -and [string]$_.cause -ceq 'OBSERVATION_FAILED' })
    # Not while an observation or a condition query is outstanding (stalled): no competing query beside it (operator 2027-01-02).
    if ($failed.Count -and -not $o.Stalled -and -not $cstl) {   # P-b: one bounded repeat with the same function; both observations are recorded
        $first = $postSeq
        $o = & $look
        Write-AvbBaselinePredicates -Report $Report -Kind 'posttest' -Predicates $o.Preds -Extra (& $ex (& $sx $o ([ordered]@{ observationMs = $o.ObsMs; classificationMs = $o.ClsMs; repeatOf = $first
            reason = "P-b: one repeat of a failed observation ($((@($failed | ForEach-Object { "$($_.id)@$(Get-AvbBaselineKey $_)" })) -join ', '))" })))
        $postSeq = $Report.Seq
    }
    Limit-AvbRestorationMemory -Session $Session -Preds $o.Preds   # materially different state

    $cond = @{}; foreach ($k in @($Conditions.Keys)) { $cond[$k] = $Conditions[$k] }
    if ($Session['Unsettled']) { $cond['Unsettled'] = $Session['Unsettled'] }
    $dec = Get-AvbRecoveryDecision -Predicates $o.Preds -State $o.State -Suppressed $Session['Suppressed'] -Conditions $cond
    Write-AvbRecoveryDecision -Report $Report -Decision $dec.Decision -Reason $dec.Reason -Parts $dec.Parts -Targets $dec.Targets
    if ($dec.Decision -cne 'REQUIRED') {
        Write-AvbBaselinePredicates -Report $Report -Kind 'baseline-final' -Predicates $o.Preds -Extra (& $fx ([ordered]@{ sameObservationAs = 'posttest'; observedSeq = $postSeq; reason = "no restoration attempted: $($dec.Decision)" }))
        return [pscustomobject]@{ Decision = $dec; Final = $o.Preds; Attempts = @(); FinalState = $o.State; Stopped = '' }
    }

    # A reset is sent only while the journal holds the decision and every earlier attempt (PR #606 review r5118434359): a later
    # suite rebuilds the unsettled stop from these records. Once a write failed, restoration of this boundary stops; a reset
    # already sent still gets its independent observation (E2), and the replay treats its missing record as not settled.
    $atts = @(); $stopped = ''; $sent = 0
    foreach ($key in @($dec.Targets)) {
        if ($Report.WriteFailed) {
            $stopped = "journal $($Report.Journal) not writable: $(if ($sent) { 'an attempt record' } else { 'the decision' }) is not persisted - no further reset in this boundary"
            $atts += [pscustomobject]@{ Key = $key; Ok = $false; Settled = $true; Seq = $Report.Seq; Detail = "not performed: $stopped" }
            continue
        }
        if ($Session['Unsettled']) {
            $nat = "not performed: $($Session['Unsettled']) (7.6: no further reset after one that did not settle)"
            Write-AvbRecoveryAttempt -Report $Report -Action "reset of $key" -Ok $false -NativeResult $nat -Settled $true -DurationMs 0 -Steps @([ordered]@{ step = 'unsettled'; ok = $false; detail = $nat })
            $atts += [pscustomobject]@{ Key = $key; Ok = $false; Settled = $true; Seq = $Report.Seq; Detail = 'not performed: an earlier reset did not settle' }
            continue
        }
        $ad = @($o.Preds | Where-Object { [string]$_.scope -ceq 'adapter' -and (Get-AvbBaselineKey $_) -ceq $key }) | Select-Object -First 1
        $t0 = $sw.ElapsedMilliseconds; $sent++
        try { $r = & $Reset $key $(if ($ad) { $ad.adapter }) $o.State }
        catch { $r = @{ Action = "reset of $key"; Ok = $false; NativeResult = "reset threw: $($_.Exception.Message)"; Settled = $false; DurationMs = [int]($sw.ElapsedMilliseconds - $t0); Detail = '' } }
        $get = { param([string]$n) if ($r -is [System.Collections.IDictionary]) { $r[$n] } elseif ($null -ne $r -and $r.PSObject.Properties[$n]) { $r.$n } }
        $act = [string](& $get 'Action'); if (-not $act) { $act = "reset of $key" }
        $nat = [string](& $get 'NativeResult'); if (-not $nat) { $nat = 'no native result reported' }
        $okv = ((& $get 'Ok') -eq $true); $setv = ((& $get 'Settled') -eq $true)
        $dms = & $get 'DurationMs'; if ($null -eq $dms) { $dms = $sw.ElapsedMilliseconds - $t0 }
        $stp = @(& $get 'Steps')
        Write-AvbRecoveryAttempt -Report $Report -Action $act -Ok $okv -NativeResult $nat -Settled $setv -DurationMs ([int]$dms) -Steps $stp
        $atts += [pscustomobject]@{ Key = $key; Ok = $okv; Settled = $setv; Seq = $Report.Seq; Detail = [string](& $get 'Detail') }
        if (-not $setv) { $Session['Unsettled'] = "$act at $Boundary did not settle: $nat" }
    }
    if ($sent -eq 0) {   # nothing was sent: the posttest observation stays the reference
        Write-AvbBaselinePredicates -Report $Report -Kind 'baseline-final' -Predicates $o.Preds -Extra (& $fx ([ordered]@{ sameObservationAs = 'posttest'; observedSeq = $postSeq; reason = "no restoration attempted: $stopped" }))
        return [pscustomobject]@{ Decision = $dec; Final = $o.Preds; Attempts = $atts; FinalState = $o.State; Stopped = $stopped }
    }
    $f = & $look
    Write-AvbBaselinePredicates -Report $Report -Kind 'baseline-final' -Predicates $f.Preds -Extra (& $fx (& $sx $f ([ordered]@{ observationMs = $f.ObsMs; classificationMs = $f.ClsMs; afterAttempt = $atts.Count
        reason = 'independent observation after the restoration attempt' })))
    Add-AvbRestorationMemory -Session $Session -Parts @($dec.Parts) -Attempts $atts -FinalPreds $f.Preds -Boundary $Boundary
    return [pscustomobject]@{ Decision = $dec; Final = $f.Preds; Attempts = $atts; FinalState = $f.State; Stopped = $stopped }
}

# One bounded reset of one adapter (reset rule Q12, design 7.5 and 7.8; WP3 step 4, pre-push review 2026-12-31), with injected
# actions so every path is testable offline (TC-ISOLATION-03-RESET); the runner passes the real ones (Invoke-AvbBaselineAdapterReset).
#   Before anything is sent: the adapter's name from the posttest observation (by PnP instance), that name still belongs to that
#   PnP instance (IdentityOf), the HIL lock is still held (LockHeld, checked last), and P-d again on the current observation (Management ->
#   @{ Keys; Unresolved }, operator 2027-01-01): an unresolved management interface, or the target's verified PnP instance or
#   NET_LUID among the management keys, or a failed query. A failed check sends nothing: not ok, settled.
#   Disable, then enable - the enable is sent whatever the disable returned or threw. AdminChange { param($Name, [bool]$Enabled) }
#   returns @{ Ok; Settled; Detail; ElapsedMs } (Invoke-AvbAdapterAdminChange, bounded per change); a throw is a failed,
#   unsettled step (its work may still run).
#   Settle: observations (Observe) until the adapter is back - present, problem 0, admin Up, its link Up when it was Up at the
#   start, and the driver entry of its NET_LUID readable - or SettleSeconds have passed.
#   Ok = both changes returned ok; Settled = both changes settled AND the adapter was observed back. Every step is recorded
#   with its own result in Steps: identity, lock, disable, enable, settle.
#   Total bound (T2; PR #606 review r5121722983): TotalSeconds for everything together. The enable keeps its full AdminSeconds,
#   whatever was used before it; a helper that times out needs up to HelperCleanupSeconds more for its own end. So before the
#   disable that time, and half the settle bound, are set aside: the disable gets what is left (at most AdminSeconds), and if
#   that is less than half of AdminSeconds nothing is sent - never a disable that leaves no time for its enable. The checks
#   before sending share the time up to that point (IdentityOf and Management get the rest of it in ms). AdminChange gets its
#   timeout in seconds. The settle ends at SettleSeconds or at the total bound, whichever is first.
function Invoke-AvbAdapterResetSequence {
    param([string]$Key, $Adapter, $State, $Start, [Parameter(Mandatory = $true)][scriptblock]$IdentityOf, [Parameter(Mandatory = $true)][scriptblock]$LockHeld,
          [Parameter(Mandatory = $true)][scriptblock]$Management, [Parameter(Mandatory = $true)][scriptblock]$AdminChange,
          [Parameter(Mandatory = $true)][scriptblock]$Observe, [int]$SettleSeconds = 60,
          [int]$AdminSeconds = 60, [int]$HelperCleanupSeconds = 5, [int]$TotalSeconds = 180,
          [scriptblock]$Sleep = { param([int]$Ms) Start-Sleep -Milliseconds $Ms })
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $get = { param($o, [string]$n) if ($o -is [System.Collections.IDictionary]) { $o[$n] } elseif ($null -ne $o -and $o.PSObject.Properties[$n]) { $o.$n } else { $null } }
    $steps = [System.Collections.Generic.List[object]]::new()
    $done = { param([string]$Action, [bool]$Ok, [bool]$Settled)
        [pscustomobject]@{ Action = $Action; Ok = $Ok; Settled = $Settled; NativeResult = ((@($steps) | ForEach-Object { "$($_.step): $($_.detail)" }) -join '; ')
                           DurationMs = [int]$sw.ElapsedMilliseconds; Detail = ((@($steps) | ForEach-Object { "$($_.step)=$(if ($_.ok) { 'ok' } else { 'FAILED' })" }) -join ' '); Steps = @($steps) } }
    $reserved = $AdminSeconds + 2 * $HelperCleanupSeconds + [int][Math]::Ceiling($SettleSeconds / 2.0)   # enable, both helpers' ends, settle
    $checkMs = ($TotalSeconds - $reserved - [int][Math]::Ceiling($AdminSeconds / 2.0)) * 1000
    $checkLeft = { [int][Math]::Max(1, $checkMs - $sw.ElapsedMilliseconds) }
    $inst = [string](& $get $Adapter 'instance'); $luid = [string](& $get $Adapter 'luid')
    $pnp = @(& $get $State 'Adapters') | Where-Object { $_ -and $inst -and [string]$_.InstanceId -ieq $inst } | Select-Object -First 1
    $name = if ($pnp) { [string]$pnp.Name } else { '' }
    if (-not $name) { $steps.Add([ordered]@{ step = 'resolve'; ok = $false; detail = "no adapter name for PnP instance '$inst' in the observation: nothing sent" }); return (& $done "reset of $Key" $false $true) }
    $action = "disable+enable of '$name' ($Key)"
    $now = try { & $IdentityOf $name (& $checkLeft) } catch { "identity query failed: $($_.Exception.Message)" }
    # An identity observation that did not return (Stalled; PR #606 review r5121170817): nothing is sent, and the reset is not
    # settled - a device query of this process is still outstanding - so the caller stops every further reset (7.6) and its
    # attempt record says not settled. The result names the stall.
    $stl = [string](& $get $now 'Stalled')
    if ($stl) {
        $steps.Add([ordered]@{ step = 'identity'; ok = $false; detail = "the identity observation did not return: $stl; nothing sent" })
        $r = & $done $action $false $false; $r | Add-Member -NotePropertyName Stalled -NotePropertyValue $stl; return $r }
    $now = [string]$now
    if ($now -ine $inst) { $steps.Add([ordered]@{ step = 'identity'; ok = $false; detail = "the name '$name' now belongs to '$now', not to '$inst': nothing sent" }); return (& $done $action $false $true) }
    $steps.Add([ordered]@{ step = 'identity'; ok = $true; detail = "'$name' is $inst" })
    $mg = try { & $Management (& $checkLeft) } catch { @{ Keys = @(); Unresolved = "management query failed: $($_.Exception.Message)" } }
    # A management observation that did not return (PR #606 review r5121170858): nothing sent, and not settled, as for the identity.
    $mstl = [string](& $get $mg 'Stalled')
    if ($mstl) {
        $steps.Add([ordered]@{ step = 'management'; ok = $false; detail = "the management observation did not return: $mstl; nothing sent (P-d)" })
        $r = & $done $action $false $false; $r | Add-Member -NotePropertyName Stalled -NotePropertyValue $mstl; return $r }
    $mu = [string](& $get $mg 'Unresolved')
    $hit = @(@(& $get $mg 'Keys') | Where-Object { $_ } | ForEach-Object { [string]$_ } | Where-Object { $_ -ieq $inst -or ($luid -and $_ -ieq $luid) })
    if ($mu) { $steps.Add([ordered]@{ step = 'management'; ok = $false; detail = "management interface not resolved: $mu; nothing sent (P-d)" }); return (& $done $action $false $true) }
    if ($hit.Count) { $steps.Add([ordered]@{ step = 'management'; ok = $false; detail = "the adapter carries a management interface, now or earlier in this session ($($hit -join ', ')); nothing sent (P-d)" }); return (& $done $action $false $true) }
    $steps.Add([ordered]@{ step = 'management'; ok = $true; detail = 'not a management interface in the current observation or earlier in this session' })
    # Last, directly before sending: the queries above may take their whole share, and the observer's recovery (#562) acts only under
    # this lock - a lock lost meanwhile may be its own (#587 TC-ISOLATION-05).
    $lk = try { & $LockHeld (& $checkLeft) } catch { @{ Ok = $false; Why = "lock check failed: $($_.Exception.Message)" } }
    $lstl = [string](& $get $lk 'Stalled')   # a process census that did not return: not settled, as for the identity
    if ($lstl) {
        $steps.Add([ordered]@{ step = 'lock'; ok = $false; detail = "exclusive hardware ownership not established: $(& $get $lk 'Why'); nothing sent" })
        $r = & $done $action $false $false; $r | Add-Member -NotePropertyName Stalled -NotePropertyValue $lstl; return $r }
    if (-not (& $get $lk 'Ok')) { $steps.Add([ordered]@{ step = 'lock'; ok = $false; detail = "exclusive hardware ownership not established: $(& $get $lk 'Why'); nothing sent" }); return (& $done $action $false $true) }
    if ($sw.ElapsedMilliseconds -gt $checkMs) {
        $steps.Add([ordered]@{ step = 'bound'; ok = $false; detail = "the checks before sending took $([Math]::Round($sw.ElapsedMilliseconds / 1000.0, 1)) s: too little of the total bound ($TotalSeconds s) is left for disable, enable and settle; nothing sent" })
        return (& $done $action $false $true) }
    $disSec = [int][Math]::Max(1, [Math]::Min($AdminSeconds, [Math]::Floor($TotalSeconds - $sw.ElapsedMilliseconds / 1000.0 - $reserved)))
    $change = { param([bool]$En)
        $r = try { & $AdminChange $name $En $(if ($En) { $AdminSeconds } else { $disSec }) } catch { @{ Ok = $false; Settled = $false; Detail = "threw: $($_.Exception.Message)"; ElapsedMs = $null } }
        [ordered]@{ step = $(if ($En) { 'enable' } else { 'disable' }); ok = ((& $get $r 'Ok') -eq $true); settled = ((& $get $r 'Settled') -eq $true); detail = [string](& $get $r 'Detail'); durationMs = (& $get $r 'ElapsedMs') } }
    $dis = & $change $false; $steps.Add($dis)
    $en = & $change $true; $steps.Add($en)
    $sa = if ($Start) { @(& $get $Start 'Adapters') | Where-Object { $_ -and [string]$_.InstanceId -ieq $inst } | Select-Object -First 1 } else { $null }
    $linkWas = [bool]($sa -and [string]$sa.MediaStatus -ceq 'Up')
    $t0 = $sw.ElapsedMilliseconds; $ready = $false; $why = 'not observed'
    $setMs = [int][Math]::Min($SettleSeconds * 1000, $TotalSeconds * 1000 - $t0)
    if ($setMs -lt 0) { $why = "the total bound of $TotalSeconds s was used up before the settle" }
    while ($setMs -ge 0) {
        # The observer gets the rest of the bound (PR #606 review r5116041431): the runner's returns control at it, with Stalled.
        $s = try { & $Observe ([int][Math]::Max(1, $setMs - ($sw.ElapsedMilliseconds - $t0))) } catch { $null }
        $stl = if ($s) { [string](& $get $s 'Stalled') } else { '' }
        if ($stl) { $why = "observation stalled: $stl"; break }
        $miss = @()
        $p = if ($s) { @(& $get $s 'Adapters') | Where-Object { $_ -and [string]$_.InstanceId -ieq $inst } | Select-Object -First 1 } else { $null }
        if (-not $s) { $miss += 'observation failed' }
        elseif (-not $p) { $miss += 'adapter not present' }
        else {
            if ([int]$p.Problem -ne 0) { $miss += "problem $($p.Problem)" }
            if ([string]$p.AdminStatus -cne 'Up') { $miss += "admin $($p.AdminStatus)" }
            if ($linkWas -and [string]$p.MediaStatus -cne 'Up') { $miss += "link $($p.MediaStatus)" }
            $c = @(@(& $get $s 'Clock') | Where-Object { $_ -and $(if ($luid) { [string](& $get $_ 'Luid') -ceq $luid } else { [string](& $get $_ 'InstanceId') -ieq $inst }) })
            if ($c.Count -ne 1 -or -not (& $get $c[0] 'Ok')) { $miss += "driver entry for $inst not uniquely readable" }
        }
        # Back only if this observation returned within the bound (PR #606 review r5116041431): a later one is no settle.
        $late = ($sw.ElapsedMilliseconds - $t0) -gt $setMs
        if ($miss.Count -eq 0 -and -not $late) { $ready = $true; break }
        $why = if ($miss.Count -eq 0) { 'observed back only after the bound' } else { $miss -join ', ' }
        if ($late -or ($sw.ElapsedMilliseconds - $t0) -ge $setMs) { break }
        # The pause ends with the remaining budget, and without one no observation is started (it could only be abandoned).
        & $Sleep ([int][Math]::Max(1, [Math]::Min(1000, $setMs - ($sw.ElapsedMilliseconds - $t0))))
        if (($setMs - ($sw.ElapsedMilliseconds - $t0)) -lt 20) { break }
    }
    $waitS = [Math]::Round(($sw.ElapsedMilliseconds - $t0) / 1000.0, 1)
    $steps.Add([ordered]@{ step = 'settle'; ok = $ready; detail = $(if ($ready) { "back after $waitS s" } else { "not back after $waitS s (bound $([Math]::Round([Math]::Max(0, $setMs) / 1000.0, 1)) s): $why" }); durationMs = [int]($sw.ElapsedMilliseconds - $t0) })
    # An overrun (a change that took longer than its timeout) is reported with the time it took; the enable was sent all the same.
    $took = [int]$sw.ElapsedMilliseconds
    if ($took -gt $TotalSeconds * 1000) { $steps.Add([ordered]@{ step = 'bound'; ok = $false; detail = "the reset took $took ms, longer than its total bound of $TotalSeconds s"; durationMs = $took }) }
    return (& $done $action ($dis.ok -and $en.ok) ($dis.settled -and $en.settled -and $ready))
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

# The present hardware at one point of a session (#444 AC6 first part, design 9.2): every Intel adapter the runner's
# observation (Get-AvbHilState) found - the driver's GET_ADAPTER_IDENTITY entries (NET_LUID, DID, capabilities) and the
# Intel PnP adapters - with the identity rule above.  It shows what was there; it judges nothing (no verdict, no coverage).
# A PnP adapter that no driver entry claims is NOT_ENUMERATED - only when every driver entry is placed; while an entry has
# no NET_LUID or no PnP match it is NOT_ASSIGNED.  One of several instances of one NET_LUID is AMBIGUOUS_CANDIDATE; without a
# readable driver enumeration it is ENUMERATION_NOT_OBSERVED.  Except for NOT_ENUMERATED, "enumerated" stays unknown.
# A capability mask the observation did not report stays $null: never guessed from the DID.
function ConvertTo-AvbHardwareObservation {
    param([Parameter(Mandatory = $true)]$State, [Parameter(Mandatory = $true)][ValidateSet('start', 'end')][string]$Phase)
    $get = { param($o, [string]$n) if ($o -is [System.Collections.IDictionary]) { $o[$n] } elseif ($null -ne $o -and $o.PSObject.Properties[$n]) { $o.$n } else { $null } }
    $didOf = { param([string]$Inst) if ($Inst -match 'DEV_([0-9A-Fa-f]{4})') { '0x' + $Matches[1].ToUpperInvariant() } else { $null } }
    # A state read back from JSON (the HIL session start in a later suite, Read-AvbHilSession) carries the NET_LUID map as an
    # object; Resolve-AvbReportAdapter takes a hashtable (HIL run 52953125282, Release HardwareIntegration, #593).
    $map = & $get $State 'InstancesByLuid'
    if ($null -eq $map) { $map = @{} }
    elseif ($map -isnot [System.Collections.IDictionary]) { $h = @{}; foreach ($pp in $map.PSObject.Properties) { $h[$pp.Name] = @($pp.Value) }; $map = $h }
    $pnp = @{}; foreach ($p in @(& $get $State 'Adapters')) { if ($p) { $pnp[[string]$p.InstanceId] = $p } }
    $clockOk = [bool](& $get $State 'ClockOk')
    $out = [System.Collections.Generic.List[object]]::new(); $claimed = @{}; $candidate = @{}; $unplaced = 0
    $pnpFields = { param($e, $p) foreach ($f in 'PnpStatus', 'Problem', 'AdminStatus', 'MediaStatus', 'FilterBound') { $e[$f.Substring(0, 1).ToLowerInvariant() + $f.Substring(1)] = $(if ($p) { $p.$f } else { $null }) } }
    if ($clockOk) {
        foreach ($c in @(& $get $State 'Clock' | Where-Object { $_ } | Sort-Object { [int]$_.Index })) {
            $id = [pscustomobject]@{ luid = [string](& $get $c 'Luid') }
            Resolve-AvbReportAdapter $id $map
            $caps = & $get $c 'Capabilities'
            $e = [ordered]@{ luid = $id.luid; did = [string](& $get $c 'Did'); capabilities = $(if ($null -ne $caps) { '0x{0:X8}' -f [uint32]$caps } else { $null })
                             instance = $id.instance; identity = $id.identity; identityReason = $id.identityReason; enumeratedByDriver = $true }
            & $pnpFields $e $(if ($id.instance) { $pnp[$id.instance] })
            $out.Add($e)
            if ($id.instance) { $claimed[$id.instance] = $true }
            elseif ([string]$id.identityReason -like 'AMBIGUOUS*') { foreach ($i in @($map[$id.luid])) { $candidate[[string]$i] = $id.luid } }
            else { $unplaced++ }   # NO_LUID / NOT_FOUND: this entry may be any unassigned PnP adapter
        }
    }
    $rest = [string[]]@($pnp.Keys | Where-Object { -not $claimed.ContainsKey($_) }); [Array]::Sort($rest, [StringComparer]::Ordinal)
    foreach ($inst in $rest) {
        $why = if (-not $clockOk) { 'ENUMERATION_NOT_OBSERVED' } elseif ($candidate.ContainsKey($inst)) { "AMBIGUOUS_CANDIDATE ($($candidate[$inst]))" }
               elseif ($unplaced -gt 0) { "NOT_ASSIGNED ($unplaced driver entr$(if ($unplaced -eq 1) { 'y' } else { 'ies' }) without a PnP instance)" } else { 'NOT_ENUMERATED' }
        $e = [ordered]@{ luid = $null; did = (& $didOf $inst); capabilities = $null; instance = $inst; identity = 'UNRESOLVED'; identityReason = $why
                         enumeratedByDriver = $(if ($why -eq 'NOT_ENUMERATED') { $false } else { $null }) }
        & $pnpFields $e $pnp[$inst]
        $out.Add($e)
    }
    return [ordered]@{ kind = 'hardware'; phase = $Phase; observedUtc = (Get-Date).ToUniversalTime().ToString('o')
                       pnpEnumeration = [ordered]@{ ok = [bool](& $get $State 'Ok'); error = [string](& $get $State 'Error') }
                       driverEnumeration = [ordered]@{ ok = $clockOk; error = [string](& $get $State 'ClockError') }
                       adapters = @($out) }
}

# The per-adapter view of one run (#444 AC1, AC2; design 9.2): one row per entry of a hardware observation
# (ConvertTo-AvbHardwareObservation), in its order and with its identity words, plus the family (the adapter type whose
# device list holds the DID in a resolved adapterTypes section, Get-AvbAdapterTypes; UNKNOWN when no type lists it), the run
# configuration and the testcase results of the row.  A result belongs to a row only through a VERIFIED identity naming the
# row's instance; every other result is unattributed with its reason: NO_ADAPTER, the identity reason of the case, or
# NOT_OBSERVED (<instance>) when its verified instance is not in the observation.  A case's further adapters (observer
# roles) are not the adapter under test and get no row result.  Report only: verdicts stay the tests' own; no priority
# class is read, nothing is judged or credited here.
function ConvertTo-AvbAdapterView {
    param([Parameter(Mandatory = $true)][object[]]$Invocations, [Parameter(Mandatory = $true)]$Hardware, [Parameter(Mandatory = $true)]$Policy,
          [string]$Configuration)
    $norm = { param([string]$Did) if ($Did -match '^(0[xX])?[0-9A-Fa-f]{1,4}$') { '0x' + ([Convert]::ToUInt16(($Did -replace '^0[xX]', ''), 16)).ToString('X4') } else { $null } }
    $family = @{}
    foreach ($t in @($Policy.Types)) { foreach ($d in @($t.Devices)) { if ($d) { $family[(& $norm ([string]$d.DeviceId))] = [string]$t.Id } } }
    $rows = [System.Collections.Generic.List[object]]::new(); $byInst = @{}
    foreach ($a in @($Hardware.adapters)) {
        $did = & $norm ([string]$a.did)
        $r = [ordered]@{ instance = $a.instance; did = $a.did; family = $(if (-not $did) { $null } elseif ($family.ContainsKey($did)) { $family[$did] } else { 'UNKNOWN' })
                         capabilities = $a.capabilities; identity = $a.identity; identityReason = $a.identityReason; configuration = $Configuration
                         testcases = [System.Collections.Generic.List[object]]::new() }
        $rows.Add($r)
        if ($a.identity -eq 'VERIFIED' -and $a.instance) { $byInst[[string]$a.instance] = $r }
    }
    $unattributed = [System.Collections.Generic.List[object]]::new()
    foreach ($i in $Invocations) {
        foreach ($c in @($i.Cases)) {
            $tc = [ordered]@{ invocation = $i.Entry; tc = $c.tc; repeat = $c.repeat; verdict = $c.verdict }
            if ($c.adapter -and $c.identity -eq 'VERIFIED' -and $byInst.ContainsKey([string]$c.instance)) { $byInst[[string]$c.instance].testcases.Add($tc); continue }
            $tc.reason = if (-not $c.adapter) { 'NO_ADAPTER' } elseif ($c.identity -eq 'VERIFIED') { "NOT_OBSERVED ($($c.instance))" } else { [string]$c.identityReason }
            $tc.did = $(if ($c.adapter) { $c.adapter.did } else { $null })
            $unattributed.Add($tc)
        }
    }
    foreach ($r in $rows) { $r.testcases = @($r.testcases) }
    return [ordered]@{ kind = 'adapter-view'; phase = $Hardware.phase; configuration = $Configuration; adapters = @($rows); unattributed = @($unattributed) }
}

# Family coverage of one adapter view (#444 AC6 reporting part, design 9.2): every family the adapterTypes section declares,
# in its order, then each family the view shows that it does not declare (UNKNOWN). Per family: adapters seen, adapters
# with a VERIFIED identity, the attributed results (rows of the view) and the unattributed ones whose DID belongs to the
# family. State: FAILED when any result of the family fails, attributed or not (a failure is never hidden); VERIFIED when
# none fails and an attributed result passed; otherwise NOT_VERIFIED with NOT_PRESENT (no adapter seen) or
# NO_ATTRIBUTED_PASS. A skip never verifies, an unattributed pass never credits. A report: no priority class is read, no
# gate or CI result is derived here.
function ConvertTo-AvbFamilyCoverage {
    param([Parameter(Mandatory = $true)]$View, [Parameter(Mandatory = $true)]$Policy)
    $norm = { param([string]$Did) if ($Did -match '^(0[xX])?[0-9A-Fa-f]{1,4}$') { '0x' + ([Convert]::ToUInt16(($Did -replace '^0[xX]', ''), 16)).ToString('X4') } else { $null } }
    $familyOfDid = @{}
    foreach ($t in @($Policy.Types)) { foreach ($d in @($t.Devices)) { if ($d) { $familyOfDid[(& $norm ([string]$d.DeviceId))] = [string]$t.Id } } }
    $fam = [ordered]@{}
    $entry = { param([string]$F) if (-not $fam.Contains($F)) {
        $fam[$F] = [ordered]@{ family = $F; state = $null; reason = $null; adapters = 0; verifiedAdapters = 0
                               attributed = [ordered]@{ passed = 0; failed = 0; skipped = 0 }; unattributed = [ordered]@{ passed = 0; failed = 0; skipped = 0 } } }
        $fam[$F] }
    $count = { param($bucket, [string]$Verdict) switch (Get-AvbVerdictClass $Verdict) { 'pass' { $bucket.passed++ } 'skipped' { $bucket.skipped++ } default { $bucket.failed++ } } }
    foreach ($t in @($Policy.Types)) { [void](& $entry ([string]$t.Id)) }
    foreach ($r in @($View.adapters)) {
        if (-not $r.family) { continue }
        $e = & $entry ([string]$r.family); $e.adapters++
        if ($r.identity -eq 'VERIFIED') { $e.verifiedAdapters++ }
        foreach ($tc in @($r.testcases)) { & $count $e.attributed $tc.verdict }
    }
    foreach ($tc in @($View.unattributed)) {
        $did = & $norm ([string]$tc.did); if (-not $did) { continue }
        $e = & $entry $(if ($familyOfDid.ContainsKey($did)) { $familyOfDid[$did] } else { 'UNKNOWN' })
        & $count $e.unattributed $tc.verdict
    }
    foreach ($e in $fam.Values) {
        if ($e.attributed.failed -or $e.unattributed.failed) { $e.state = 'FAILED' }
        elseif ($e.attributed.passed) { $e.state = 'VERIFIED' }
        else { $e.state = 'NOT_VERIFIED'; $e.reason = $(if ($e.adapters -eq 0) { 'NOT_PRESENT' } else { 'NO_ATTRIBUTED_PASS' }) }
    }
    return [ordered]@{ kind = 'family-coverage'; configuration = $View.configuration; families = @($fam.Values) }
}

# The hardware section of a results document (#444 AC1/AC6, #592 F3/F4): the observations at session start and end and the
# adapter view and family coverage of the session start. $null when the run made no hardware observation. The views need
# a resolved adapterTypes policy (Get-AvbAdapterTypes); when there is none, or it has problems, both views are $null and
# viewError names why - the observations are kept either way.
function ConvertTo-AvbHardwareSection {
    param($Start, $End, [object[]]$Invocations = @(), $Policy, [string]$PolicyError, [string]$Configuration)
    if (-not $Start) { return $null }
    $s = [ordered]@{ sessionStart = $Start; sessionEnd = $End; adapterView = $null; familyCoverage = $null; viewError = $null }
    if ($PolicyError -or -not $Policy) { $s.viewError = "adapterTypes policy not resolved: $(if ($PolicyError) { $PolicyError } else { 'no policy given' })"; return $s }
    if (-not $Policy.Present) { $s.viewError = 'the Registry declares no adapterTypes section'; return $s }
    if (@($Policy.Problems).Count) { $s.viewError = "adapterTypes policy not resolved: $(@($Policy.Problems) -join '; ')"; return $s }
    $s.adapterView = ConvertTo-AvbAdapterView -Invocations @($Invocations | Where-Object { $_ }) -Hardware $Start -Policy $Policy -Configuration $Configuration
    $s.familyCoverage = ConvertTo-AvbFamilyCoverage -View $s.adapterView -Policy $Policy
    return $s
}

# Reads one journal. Every defect of the evidence is named in Problems; Complete is true only if there is none. A defect
# never changes a reported verdict. NotRun lists the planned cases without a result.
# AdapterInstances is the runner's map NET_LUID -> PnP instance ids. A case's adapter is VERIFIED only when its NET_LUID maps
# to exactly one instance; otherwise it is UNRESOLVED and no view may assign it to a physical adapter.
function Read-AvbTestJournal {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][int]$ProcessId, [int]$RunnerProcessId,
          [string[]]$PlannedCases = @(), [Nullable[int]]$ExitCode, [hashtable]$AdapterInstances = @{})
    $j = [pscustomobject]@{ Program = $null; Init = @(); Cases = @(); Cleanup = @(); Observations = @(); NotRun = @(); Problems = @(); Complete = $false }
    $asserts = @(); $open = $null; $seq = 0; $ended = $false; $lineNo = 0; $models = @{}; $testRecords = 0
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
        $testRecords++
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
    # What the runner recorded itself: the planned cases (dispatch) and the exit code (process), unless the caller gave them.
    if (-not $PlannedCases) { $d = @($j.Observations | Where-Object { $_.kind -eq 'dispatch' -and $_.PSObject.Properties['planned'] }); if ($d) { $PlannedCases = @($d[-1].planned) } }
    if ($null -eq $ExitCode) { $pr = @($j.Observations | Where-Object { $_.kind -eq 'process' -and $_.PSObject.Properties['exitCode'] -and $null -ne $_.exitCode }); if ($pr) { $ExitCode = [int]$pr[-1].exitCode } }
    $done = @($j.Cases | ForEach-Object { $_.tc })
    $j.NotRun = @($PlannedCases | Where-Object { $done -notcontains $_ })
    foreach ($g in @($j.Cases | Group-Object { (Get-AvbCaseKey $_.tc $_.adapter) + " repeat $($_.repeat)" } | Where-Object { $_.Count -gt 1 })) {
        $v = @($g.Group | ForEach-Object { $_.verdict })
        $j.Problems += $(if (@($v | Sort-Object -Unique).Count -gt 1) { 'conflicting verdicts' } else { 'duplicate result' }) + " for $($g.Name): $($v -join ', ')"
    }
    if ($testRecords) {   # a program that writes no records is not migrated: its console text is its result (LEGACY_TEXT)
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


# --- Projections ----------------------------------------------------------------------------------------------------------
# One report per invocation; every view (JUnit, counts, results document) is derived from it, so a verdict is never
# overwritten, suppressed or counted twice. Shared by both entry points (design section 4.1).

# Dispositions of a selected invocation that was never started (dispatch NOT_DISPATCHED; operator decisions D2 and D4,
# 2026-12-22), a closed set, with the outcome of its report.  Only an invocation that does not belong to this run is skipped:
# NOT_APPLICABLE (registered for another execution context) and an optional artifact that is not built (its record is
# SKIPPED).  Every other one is an error of the execution - it could not start or was not started - never a functional
# failure.  Its acceptance stays with the runner records (WP2 item 6).
$script:AvbDispatchDispositions = [ordered]@{
    NOT_APPLICABLE            = 'NOT_APPLICABLE'   # registered for another execution context (DES-C-TEST-011 4.1)
    ARTIFACT_MISSING_OPTIONAL = 'SKIPPED'          # binary not built, not required in this suite (record SKIPPED)
    ARTIFACT_MISSING_REQUIRED = 'ERROR'            # binary not built, required (record FAILED(BUILD))
    BLOCKED_SAFETY            = 'ERROR'            # the safety gate did not start it (record BLOCKED(SAFETY))
    BLOCKED_PROVENANCE        = 'ERROR'            # the provenance gate did not start it (record BLOCKED(PROVENANCE))
    START_FAILED              = 'ERROR'            # the start was attempted and failed (record INFRA_FAILURE, TC-INFRA-START-001)
    COVERAGE_GAP              = 'ERROR'            # declared required coverage gap, not executed (record COVERAGE-GAP)
    RUN_STOPPED               = 'ERROR'            # the run stopped before it (-FailFast); no runner record
    RUN_INTERRUPTED           = 'ERROR'            # the run was interrupted before it (Ctrl+C, a runner error); no runner record
}

# The canonical report of one invocation. The journal holds the runner's dispatch and process records and, for a migrated
# program, the program's own records. A program that wrote none is LEGACY_TEXT: its cases come from the console lines
# (Get-AvbTestcaseVerdicts), never with an adapter identity. Outcome, worst first: ERROR (the process did not end by itself,
# or planned cases have no result), FAILED, SKIPPED (no PASS), PASSED. A nonzero exit code of any program is a failure,
# whatever its lines say (decision Q7); exit code 2 means only skipped. Init, cleanup and evidence stay separate fields and
# never change the outcome.
function Get-AvbInvocationReport {
    param([Parameter(Mandatory = $true)][string]$Entry, [Parameter(Mandatory = $true)][string]$JournalPath, [Parameter(Mandatory = $true)][int]$ProcessId,
          [int]$RunnerProcessId = $PID, [string[]]$ConsoleLines = @(), [hashtable]$AdapterInstances = @{}, [hashtable]$TestCaseIssues = $null)
    $j = Read-AvbTestJournal -Path $JournalPath -ProcessId $ProcessId -RunnerProcessId $RunnerProcessId -AdapterInstances $AdapterInstances
    $adv = Get-AvbAdvisoryRecords -Observations @($j.Observations)   # diagnostic and connectivity records: shown, never judged
    $bln = Get-AvbBaselineRecords -Observations @($j.Observations)   # posttest and baseline-final: kept for the #543 evaluator, never judged here
    $proc = @($j.Observations | Where-Object { $_.kind -eq 'process' })
    $process = if ($proc) { $proc[-1] } else { [pscustomobject]@{ state = $null; exitCode = $null; treeEnded = $null; budgetExceeded = $null } }
    # The executor's last dispatch record: STARTED, or NOT_DISPATCHED with the disposition and reason (operator decisions D2
    # and D4, 2026-12-22).  Execution disposition, functional verdict, coverage and acceptance stay apart: an invocation that
    # was never started has no process and no functional result, and that is no evidence problem.
    # The executor's hardware observations in this journal (design 6.3; operator decision 2026-12-25): kept per invocation, so
    # the journal alone names the hardware the test ran on, even when the run's finalization never happens. Changes nothing.
    $hwRec = @($j.Observations | Where-Object { $_.kind -eq 'hardware' })
    # The executor's failed driver health checks after this test (#328 sentinel, TC-INFRA-HEALTH-001; #592 W2, operator
    # decision 2026-12-26 option A): each one an error testcase of this invocation (Get-AvbReportTestcases), counted and
    # nonpassing, never a functional failure - the test's own verdicts and outcome stay unchanged.
    $hcRec = @($j.Observations | Where-Object { $_.kind -eq 'health' })
    $disp = @($j.Observations | Where-Object { $_.kind -eq 'dispatch' })
    $dispatch = [pscustomobject]@{ state = $null; disposition = $null; reason = $null }
    if ($disp) { $d = $disp[-1]; foreach ($f in 'state', 'disposition', 'reason') { if ($d.PSObject.Properties[$f]) { $dispatch.$f = $d.$f } } }
    $problems = @($j.Problems)
    if ($dispatch.state -eq 'NOT_DISPATCHED' -and -not $proc -and -not $j.Program) {
        $outcome = if (-not $dispatch.disposition) { $problems += 'NOT_DISPATCHED without a disposition'; 'ERROR' }
                   elseif (-not $script:AvbDispatchDispositions.Contains([string]$dispatch.disposition)) { $problems += "unknown dispatch disposition '$($dispatch.disposition)'"; 'ERROR' }
                   else { $script:AvbDispatchDispositions[[string]$dispatch.disposition] }
        return [pscustomobject]@{ Entry = $Entry; Program = $null; Model = $null; Outcome = $outcome; Dispatch = $dispatch; Process = $process; Cases = @(); NotRun = @()
                                  Init = @(); Cleanup = @(); Observations = @($j.Observations); Problems = $problems; EvidenceComplete = ($problems.Count -eq 0); Journal = $JournalPath
                                  Diagnostics = $adv.Diagnostics; Connectivity = $adv.Connectivity; AdvisoryProblems = $adv.Problems; Baseline = $bln; TestCaseIssues = $TestCaseIssues; Hardware = $hwRec; Health = $hcRec }
    }
    if (-not $proc) { $problems += 'no process record of the runner' }
    $migrated = ($null -ne $j.Program)
    $cases = @($j.Cases)
    $notRun = @($j.NotRun)
    if (-not $migrated) {
        $seen = @{}
        $lineVerdicts = Get-AvbTestcaseVerdicts -Lines $ConsoleLines   # returns its list as one object (unary comma)
        $cases = @(foreach ($l in $lineVerdicts) {
            $key = "$($l.Id)|$($l.AdapterIndex)"; $seen[$key] = 1 + [int]$seen[$key]
            $a = if ($null -ne $l.AdapterIndex) { [pscustomobject]@{ index = $l.AdapterIndex; did = $l.AdapterDid; luid = $null; identity = 'UNRESOLVED'; instance = $null; identityReason = 'LEGACY_TEXT' } } else { $null }
            [pscustomobject]@{ tc = $l.Id; adapter = $a; repeat = $seen[$key]; verdict = $l.Verdict; reason = $l.Detail
                               identity = $(if ($a) { 'UNRESOLVED' } else { $null }); instance = $null; identityReason = $(if ($a) { 'LEGACY_TEXT' } else { $null }) }
        })
        # The planned cases without a result are those without a console line: the journal has no case records of an
        # unmigrated program, so Read-AvbTestJournal names every planned case (CI run 50879362622 attempt 1, TC-REPORT-06:
        # an emitted PASS was also reported NOT_RUN).
        $lineIds = @($cases | ForEach-Object { $_.tc })
        $notRun = @($notRun | Where-Object { $lineIds -notcontains $_ })
        $problems = @($problems | Where-Object { $_ -notmatch '^planned cases without a result: ' })
        if ($notRun) { $problems += "planned cases without a result: $($notRun -join ', ')" }
    }
    $classes = @($cases | ForEach-Object { Get-AvbVerdictClass $_.verdict })
    $exitClass = if ($null -eq $process.exitCode) { $null } elseif ($process.exitCode -eq 0) { 'pass' } elseif ($process.exitCode -eq 2) { 'skipped' } else { 'failure' }
    if (-not $migrated -and $exitClass) {   # a migrated journal is checked against the exact exit code by Read-AvbTestJournal
        $linesClass = if ($classes -contains 'failure') { 'failure' } elseif ($classes -contains 'pass') { 'pass' } else { 'skipped' }
        if (($exitClass -eq 'failure') -ne ($linesClass -eq 'failure')) { $problems += "exit code $($process.exitCode) contradicts the case verdicts ($linesClass)" }
    }
    $outcome = if ($process.state -ne 'EXITED' -or $notRun.Count) { 'ERROR' }
               elseif ($classes -contains 'failure' -or $exitClass -eq 'failure') { 'FAILED' }
               elseif ($classes -notcontains 'pass') { 'SKIPPED' } else { 'PASSED' }
    return [pscustomobject]@{ Entry = $Entry; Program = $j.Program; Model = $(if ($migrated) { $script:AvbRecordSchema } else { 'LEGACY_TEXT' })
                              Outcome = $outcome; Dispatch = $dispatch; Process = $process; Cases = $cases; NotRun = $notRun; Init = @($j.Init); Cleanup = @($j.Cleanup)
                              Observations = @($j.Observations); Problems = $problems; EvidenceComplete = ($problems.Count -eq 0); Journal = $JournalPath
                              Diagnostics = $adv.Diagnostics; Connectivity = $adv.Connectivity; AdvisoryProblems = $adv.Problems; Baseline = $bln; TestCaseIssues = $TestCaseIssues; Hardware = $hwRec; Health = $hcRec }
}

# The testcases every view shows, from invocation reports: one per case report (TC-ID, adapter, repeat), one error per
# planned case without a result, one '(process)' testcase when the process did not end by itself (error) or its exit code
# contradicts the cases (failure), one '(evidence)' error for the other evidence problems. Class: pass, failure, error or
# skipped. Properties: reportModel, identity, init and cleanup outcomes - never a class of their own.
function Get-AvbReportTestcases {
    param([Parameter(Mandatory = $true)][object[]]$Invocations)
    foreach ($i in $Invocations) {
        $props = [ordered]@{ reportModel = $i.Model }
        if (@($i.Init).Count) { $props.init = @($i.Init | ForEach-Object { $_.outcome }) -join ',' }
        if (@($i.Cleanup).Count) { $props.cleanup = @($i.Cleanup | ForEach-Object { $_.outcome }) -join ',' }
        if ($i.PSObject.Properties['Diagnostics'] -and @($i.Diagnostics).Count) { $props.diagnostics = @($i.Diagnostics | ForEach-Object { "$($_.tool)=$($_.state)" }) -join ',' }
        if ($i.PSObject.Properties['Connectivity'] -and @($i.Connectivity).Count) { $props.connectivity = @($i.Connectivity | ForEach-Object { $_.path }) -join ',' }
        if ($i.PSObject.Properties['AdvisoryProblems'] -and @($i.AdvisoryProblems).Count) { $props.advisoryProblems = @($i.AdvisoryProblems) -join '; ' }
        # The Registry's case -> TEST issue map of the invocation (design 9.1, #585 interface part): each case carries only its
        # own TEST issue, or UNMAPPED with the reason. The requirement is not stored here (#443). Without a map: no attribution.
        $issues = if ($i.PSObject.Properties['TestCaseIssues']) { $i.TestCaseIssues } else { $null }
        foreach ($c in @($i.Cases)) {
            $p = [ordered]@{}; foreach ($k in $props.Keys) { $p[$k] = $props[$k] }
            if ($null -ne $issues) {   # a hashtable from the runner, or JSON data from a results document read back
                $id = [string]$c.tc
                $known = if ($issues -is [System.Collections.IDictionary]) { $issues.Contains($id) } else { $null -ne $issues.PSObject.Properties[$id] }
                $num = if (-not $known) { $null } elseif ($issues -is [System.Collections.IDictionary]) { $issues[$id] } else { $issues.PSObject.Properties[$id].Value }
                if (-not $known) { $p.testIssue = 'UNMAPPED'; $p.testIssueReason = 'NOT_IN_REGISTRY' }
                elseif ($null -eq $num) { $p.testIssue = 'UNMAPPED'; $p.testIssueReason = 'NO_TEST_ISSUE' }
                else { $p.testIssue = "#$num" }
            }
            $where = ''
            if ($c.adapter) {
                $p.identity = $c.identity
                $where = ' @' + $(if ($c.identity -eq 'VERIFIED') { $c.instance } elseif ($c.adapter.luid) { "luid $($c.adapter.luid)" } else { "unresolved index $($c.adapter.index)" })
            }
            $cls = Get-AvbVerdictClass $c.verdict
            [pscustomobject]@{ Invocation = $i.Entry; Name = "$($c.tc)$where #$($c.repeat)"; Class = $cls; Verdict = $c.verdict; Message = $c.reason; Properties = $p }
        }
        # A failed driver health check after this test (#592 W2): one error testcase each, beside the test's own cases.
        if ($i.PSObject.Properties['Health']) {
            foreach ($h in @($i.Health | Where-Object { $_ })) {
                $hc = if ($h.PSObject.Properties['check'] -and $h.check) { [string]$h.check } else { 'TC-INFRA-HEALTH-001' }
                [pscustomobject]@{ Invocation = $i.Entry; Name = "$hc (after $($i.Entry))"; Class = 'error'; Verdict = 'INFRA_FAILURE'
                                   Message = $(if ($h.PSObject.Properties['reason']) { $h.reason }); Properties = $props }
            }
        }
        # Not dispatched: one '(dispatch)' testcase with the disposition and reason; skipped for the dispositions whose outcome
        # is NOT_APPLICABLE or SKIPPED ($AvbDispatchDispositions), any other an error of the execution, never a functional
        # failure.  Only an evidence problem (unknown or missing disposition) follows.
        if ($i.PSObject.Properties['Dispatch'] -and $i.Dispatch.state -eq 'NOT_DISPATCHED' -and $null -eq $i.Process.state -and $null -eq $i.Model) {
            [pscustomobject]@{ Invocation = $i.Entry; Name = '(dispatch)'; Class = $(if ($i.Outcome -in @('NOT_APPLICABLE', 'SKIPPED')) { 'skipped' } else { 'error' }); Verdict = $(if ($i.Dispatch.disposition) { $i.Dispatch.disposition } else { 'NOT_DISPATCHED' })
                               Message = $i.Dispatch.reason; Properties = $props }
            if (@($i.Problems).Count) { [pscustomobject]@{ Invocation = $i.Entry; Name = '(evidence)'; Class = 'error'; Verdict = 'ERROR'; Message = (@($i.Problems) -join '; '); Properties = $props } }
            continue
        }
        foreach ($n in @($i.NotRun)) {
            [pscustomobject]@{ Invocation = $i.Entry; Name = $n; Class = 'error'; Verdict = 'NOT_RUN'; Message = "NOT_RUN: process $($i.Process.state)"; Properties = $props }
        }
        $exitProblems = @($i.Problems | Where-Object { $_ -match '^exit code -?\d+ contradicts' })
        if ($i.Process.state -ne 'EXITED') {
            [pscustomobject]@{ Invocation = $i.Entry; Name = '(process)'; Class = 'error'; Verdict = 'ERROR'; Message = "process $(if ($i.Process.state) { $i.Process.state } else { 'not recorded' })"; Properties = $props }
        } elseif ($exitProblems) {
            [pscustomobject]@{ Invocation = $i.Entry; Name = '(process)'; Class = 'failure'; Verdict = 'FAIL'; Message = ($exitProblems -join '; '); Properties = $props }
        } elseif ($i.Model -eq 'LEGACY_TEXT' -and -not @($i.Cases).Count -and -not @($i.NotRun).Count) {
            # An unmigrated program without a verdict line the runner recognises (design class P4): one skipped testcase, so
            # the invocation is visible in every view without coverage credit or a changed outcome (operator decision
            # 2026-12-24, option B; TC-REPORT-13).  A contradicting exit code is the '(process)' failure above instead.
            $p = [ordered]@{}; foreach ($k in $props.Keys) { $p[$k] = $props[$k] }; $p.exitCode = "$($i.Process.exitCode)"
            [pscustomobject]@{ Invocation = $i.Entry; Name = '(no recognized result)'; Class = 'skipped'; Verdict = 'NO_RESULT'
                               Message = "LEGACY_TEXT: no verdict line recognised; exit code $($i.Process.exitCode)"; Properties = $p }
        }
        $other = @($i.Problems | Where-Object { $_ -notmatch '^exit code -?\d+ contradicts' })
        if ($other) { [pscustomobject]@{ Invocation = $i.Entry; Name = '(evidence)'; Class = 'error'; Verdict = 'ERROR'; Message = ($other -join '; '); Properties = $props } }
    }
}

# Totals of the testcases of Get-AvbReportTestcases.
function Get-AvbReportCounts {
    param([Parameter(Mandatory = $true)][object[]]$Invocations)
    $t = @(Get-AvbReportTestcases -Invocations $Invocations)
    return [pscustomobject]@{ Tests = $t.Count; Failures = @($t | Where-Object { $_.Class -eq 'failure' }).Count; Errors = @($t | Where-Object { $_.Class -eq 'error' }).Count
                              Skipped = @($t | Where-Object { $_.Class -eq 'skipped' }).Count; Passed = @($t | Where-Object { $_.Class -eq 'pass' }).Count }
}

# JUnit XML of invocation reports: one testsuite, the testcases of Get-AvbReportTestcases, the evidence class of the run
# (local evidence is never shown as CI evidence) and any further run fields as testsuite properties.
function ConvertTo-AvbJUnitXml {
    param([Parameter(Mandatory = $true)][object[]]$Invocations, [Parameter(Mandatory = $true)][string]$Suite,
          [Parameter(Mandatory = $true)][string]$EvidenceClass, [System.Collections.IDictionary]$RunProperties = @{})
    $t = @(Get-AvbReportTestcases -Invocations $Invocations)
    $c = Get-AvbReportCounts -Invocations $Invocations
    $sb = New-Object System.Text.StringBuilder
    $set = New-Object System.Xml.XmlWriterSettings; $set.Indent = $true; $set.OmitXmlDeclaration = $true
    $w = [System.Xml.XmlWriter]::Create($sb, $set)
    $w.WriteStartElement('testsuites')
    $w.WriteStartElement('testsuite')
    foreach ($a in @(@('name', $Suite), @('tests', $c.Tests), @('failures', $c.Failures), @('errors', $c.Errors), @('skipped', $c.Skipped))) { $w.WriteAttributeString($a[0], [string]$a[1]) }
    $props = [ordered]@{ evidenceClass = $EvidenceClass; reportModel = 'avb-test-report/1' }
    foreach ($k in $RunProperties.Keys) { $props[$k] = $RunProperties[$k] }
    $writeProps = { param($p) $w.WriteStartElement('properties'); foreach ($k in $p.Keys) { $w.WriteStartElement('property'); $w.WriteAttributeString('name', [string]$k); $w.WriteAttributeString('value', [string]$p[$k]); $w.WriteEndElement() }; $w.WriteEndElement() }
    & $writeProps $props
    foreach ($x in $t) {
        $w.WriteStartElement('testcase'); $w.WriteAttributeString('classname', $x.Invocation); $w.WriteAttributeString('name', $x.Name)
        & $writeProps $x.Properties
        if ($x.Class -ne 'pass') {
            $w.WriteStartElement($(if ($x.Class -eq 'skipped') { 'skipped' } else { $x.Class }))
            $w.WriteAttributeString('message', "$($x.Verdict)$(if ($x.Message) { ": $($x.Message)" })"); $w.WriteEndElement()
        }
        $w.WriteEndElement()
    }
    $w.WriteEndElement(); $w.WriteEndElement(); $w.Flush(); $w.Dispose()
    return $sb.ToString()
}

# --- Run document ---------------------------------------------------------------------------------------------------------

# The acceptance rule in force: every required failure blocks. The priority policy of #444 (adapterTypes failureMakesCiRed)
# becomes effective only with the #444 implementation (design section 9.2); until then every run names this rule.
$script:AvbAcceptanceRule = 'ALL_REQUIRED_FAILURES_BLOCK'

# Provenance of one run, attached to every results document and projection (design 6.3 run fields, 6.5, #444 AC7). The CI
# block exists only for CI evidence, so local evidence can never pass for CI evidence; CI evidence without its GitHub run is
# refused. AdapterTypes: Get-AvbAdapterTypes of the Registry the run used.
# Driver identity by verification scope (operator 2026-12-22): a HARDWARE_INDEPENDENT run (normal CI, Unit, Integration)
# needs none - driver NOT_APPLICABLE, and a driver identity given for it is refused (no artificial driver dependency). A
# HARDWARE run names the staged driver (the deploy-staging manifest, HIL_STAGED_DRIVER_SHA256) and the installed one the
# runner hashed; what is unavailable stays null, never filled in. Upstream: the CI run and attempt a HIL run was authorized
# from (HIL_UPSTREAM_RUN_ID / _ATTEMPT), the relation Join-AvbRunEvidence checks.
function Get-AvbRunProvenance {
    param([Parameter(Mandatory = $true)][string]$EvidenceClass, [Parameter(Mandatory = $true)][ValidateSet('HARDWARE_INDEPENDENT', 'HARDWARE')][string]$Scope,
          [string]$SourceRevision, [Nullable[bool]]$SourceDirty, [string]$Configuration, [string]$Suite, [string]$RunnerHost, [System.Collections.IDictionary]$GitHub,
          [System.Collections.IDictionary]$Upstream, [string]$StagedDriverSha256, [string]$InstalledDriverSha256, $AdapterTypes, [Parameter(Mandatory = $true)][string]$RunId)
    $isCi = ($EvidenceClass -eq 'ci')
    if ($isCi -and (-not $GitHub -or -not $GitHub['runId'] -or -not $GitHub['runAttempt'])) { throw "Get-AvbRunProvenance: CI evidence needs its GitHub run id and attempt" }
    if ($Scope -eq 'HARDWARE_INDEPENDENT') {
        if ($StagedDriverSha256 -or $InstalledDriverSha256 -or $Upstream) { throw "Get-AvbRunProvenance: a hardware-independent run carries no driver identity and no HIL upstream run" }
        $driver = [ordered]@{ applicability = 'NOT_APPLICABLE'; reason = 'hardware-independent verification scope: no driver is tested'
                              stagedSha256 = $null; installedSha256 = $null; stagedEqualsInstalled = $null }
    } else {
        $st = if ($StagedDriverSha256) { $StagedDriverSha256.ToUpperInvariant() } else { $null }
        $in = if ($InstalledDriverSha256) { $InstalledDriverSha256.ToUpperInvariant() } else { $null }
        $driver = [ordered]@{ applicability = 'REQUIRED'; reason = 'hardware verification scope: the staged driver is the tested one'
                              stagedSha256 = $st; installedSha256 = $in; stagedEqualsInstalled = $(if ($st -and $in) { $st -ceq $in } else { $null }) }
    }
    return [ordered]@{
        runId = $RunId; evidenceClass = $EvidenceClass; scope = $Scope; sourceRevision = $SourceRevision; sourceDirty = $SourceDirty
        configuration = $Configuration; suite = $Suite; host = $RunnerHost; driver = $driver
        # job and matrixOs: which job of the run and which matrix OS produced the document (Option A, operator 2026-12-22),
        # so a consolidation can tell the legs of one configuration apart; empty where the run has no such value.
        ci = $(if ($isCi) { [ordered]@{ runId = [string]$GitHub['runId']; runAttempt = [string]$GitHub['runAttempt']; workflow = [string]$GitHub['workflow']
                                        job = [string]$GitHub['job']; matrixOs = [string]$GitHub['matrixOs'] } } else { $null })
        upstream = $(if ($Upstream) { [ordered]@{ runId = [string]$Upstream['runId']; runAttempt = [string]$Upstream['runAttempt'] } } else { $null })
        adapterTypes = [ordered]@{ present = [bool]($AdapterTypes -and $AdapterTypes.Present); sha256 = $(if ($AdapterTypes) { $AdapterTypes.Sha256 } else { $null }) }
        acceptanceRule = $script:AvbAcceptanceRule
    }
}

# The report part of a results document: model, status (IN_PROGRESS after each invocation, COMPLETE at the end), the run,
# every invocation report so far and the counts of the same testcases the JUnit view shows.
function ConvertTo-AvbReportSection {
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Run, [object[]]$Invocations = @(),
          [Parameter(Mandatory = $true)][ValidateSet('IN_PROGRESS', 'COMPLETE', 'INTERRUPTED')][string]$Status, [System.Collections.IDictionary]$InFlight = $null)
    $inv = @($Invocations | Where-Object { $_ })
    $section = [ordered]@{ reportModel = 'avb-test-report/1'; reportStatus = $Status; run = $Run; invocations = $inv
                           counts = $(if ($inv.Count) { Get-AvbReportCounts -Invocations $inv } else { [pscustomobject]@{ Tests = 0; Failures = 0; Errors = 0; Skipped = 0; Passed = 0 } }) }
    # The invocation started and not yet reported (IN_PROGRESS only): a runner that is killed leaves it named here, with its
    # journal (dispatch STARTED, no process record), so the incomplete execution is visible without a fabricated record.
    if ($null -ne $InFlight) { $section.inFlight = $InFlight }
    return $section
}

# Writes JSON so that the file is always either the previous or the new complete document: serialized and checked first,
# UTF-8 with BOM as the results document always was (Windows PowerShell reads a file without BOM as ANSI),
# written to a temporary file beside it, then swapped in. A reader holding the file open makes the swap fail for a moment;
# the swap is repeated a bounded number of times and the last error is thrown. Nothing else is retried.
function Save-AvbJsonAtomic {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Value)
    $text = $Value | ConvertTo-Json -Depth 16
    $null = $text | ConvertFrom-Json   # never replace a document with text that does not parse
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = "$Path.tmp-$PID-$([guid]::NewGuid().ToString('N'))"
    try {
        [System.IO.File]::WriteAllText($tmp, $text, (New-Object System.Text.UTF8Encoding($true)))
        for ($attempt = 1; ; $attempt++) {
            try {
                if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [System.IO.File]::Move($tmp, $Path) }
                break
            } catch [System.IO.IOException], [System.UnauthorizedAccessException] {
                if ($attempt -ge 50) { throw }
                Start-Sleep -Milliseconds 20
            }
        }
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue } }
}

# Provenance of one pair of normal CI and HIL-CI evidence of one authorized revision (#578 AC6, design 6.5 and 9.1; operator
# 2026-12-22). The CI leg is CI evidence of hardware-independent scope (no driver); the HIL leg is CI evidence of hardware
# scope from its own workflow run, whose upstream run and attempt are the CI leg's run and attempt, of the same source
# revision and configuration, with an identified staged driver that is the installed one. MATCHED keeps the two scopes apart
# (Scopes.HardwareIndependent, Scopes.Hardware); PRELIMINARY while the HIL leg is missing; otherwise INELIGIBLE with every
# reason. MATCHED is provenance only: Join-AvbRunEvidence decides whether the evidence is FINAL.
function Compare-AvbRunProvenance {
    param($Ci, $Hil)
    $no = { param([string[]]$Why) [pscustomobject]@{ Status = 'INELIGIBLE'; Reasons = $Why; Scopes = $null; Revision = $null } }
    if (-not $Ci) { return & $no @('CI leg missing') }
    $reasons = @()
    if ($Ci.evidenceClass -ne 'ci') { $reasons += 'CI leg is local evidence' }
    elseif ($Ci.scope -ne 'HARDWARE_INDEPENDENT') { $reasons += "CI leg scope $($Ci.scope) (expected HARDWARE_INDEPENDENT)" }
    if (-not $Hil) { if ($reasons) { return & $no $reasons }; return [pscustomobject]@{ Status = 'PRELIMINARY'; Reasons = @('HIL leg missing'); Scopes = $null; Revision = $null } }
    if ($Hil.evidenceClass -ne 'ci') { $reasons += 'HIL leg is local evidence' }
    elseif ($Hil.scope -ne 'HARDWARE') { $reasons += "HIL leg scope $($Hil.scope) (expected HARDWARE)" }
    if ($reasons) { return & $no $reasons }
    $pairs = [ordered]@{ sourceRevision = @($Ci.sourceRevision, $Hil.sourceRevision); configuration = @($Ci.configuration, $Hil.configuration)
                         'upstream run' = @($Ci.ci.runId, $(if ($Hil.upstream) { $Hil.upstream.runId })); 'upstream run attempt' = @($Ci.ci.runAttempt, $(if ($Hil.upstream) { $Hil.upstream.runAttempt })) }
    foreach ($k in $pairs.Keys) { if ([string]$pairs[$k][0] -cne [string]$pairs[$k][1] -or -not $pairs[$k][0]) { $reasons += "$k $($pairs[$k][0])/$($pairs[$k][1])" } }
    $d = $Hil.driver
    if (-not $d -or -not $d.stagedSha256) { $reasons += 'staged driver not identified' }
    elseif ($d.installedSha256 -cne $d.stagedSha256) { $reasons += "installed driver $(if ($d.installedSha256) { $d.installedSha256 } else { 'not identified' }) is not the staged $($d.stagedSha256)" }
    if ($reasons) { return & $no $reasons }
    $leg = { param($r) [pscustomobject]@{ runId = "$($r.ci.runId)/$($r.ci.runAttempt)"; suite = $r.suite; configuration = $r.configuration; driver = $r.driver } }
    return [pscustomobject]@{ Status = 'MATCHED'; Reasons = @(); Revision = $Ci.sourceRevision
                              Scopes = [pscustomobject]@{ HardwareIndependent = (& $leg $Ci); Hardware = (& $leg $Hil) } }
}

# What this consolidation evaluator interprets (#592, operator 2026-12-23): results document schema -> report models.  hil.yml
# runs the evaluator of the trusted workflow revision over the candidate's documents (data only); a document outside this set
# makes the consolidation NOT_VERIFIED with the returned reason - never a leg, never a guess.
$script:AvbInterpretedSchemas = [ordered]@{ 'avb-runner-results/1' = @('avb-test-report/1') }
function Get-AvbEvidenceSchemaProblem {
    param($Document)
    if ($null -eq $Document -or $Document -is [System.Array] -or $Document -is [string] -or $Document -is [System.ValueType]) { return 'not a results document object' }
    $prop = { param($o, [string]$n) if ($o -is [System.Collections.IDictionary]) { $o[$n] } elseif ($o.PSObject.Properties[$n]) { $o.$n } else { $null } }
    $schema = [string](& $prop $Document 'schema')
    if (-not $script:AvbInterpretedSchemas.Contains($schema)) { return "schema '$schema' is not interpreted by this evaluator ($(@($script:AvbInterpretedSchemas.Keys) -join ', '))" }
    $report = & $prop $Document 'report'
    if ($null -eq $report) { return 'no report section (written by a runner without the shared report)' }
    $model = [string](& $prop $report 'reportModel')
    if (@($script:AvbInterpretedSchemas[$schema]) -cnotcontains $model) { return "report model '$model' is not interpreted by this evaluator ($(@($script:AvbInterpretedSchemas[$schema]) -join ', '))" }
    return $null
}

# One leg of a consolidation: the run provenance (Get-AvbRunProvenance) and what the run itself observed - its overall verdict,
# report status, exit code and the number of executed items - from its results document (-Document), or given.
# Source names where the document was found (artifact/file), MatrixOs the matrix OS of a CI leg (run.ci.matrixOs), Cleanup
# the document's cleanupCounts (independent of every verdict; $null when the document has none).
function ConvertTo-AvbEvidenceLeg {
    param($Document, $Run, [string]$Overall, [string]$ReportStatus, $ExitCode, [int]$Executed, [string]$Source = '')
    $prop = { param($o, [string]$n) if ($null -eq $o) { $null } elseif ($o -is [System.Collections.IDictionary]) { $o[$n] } elseif ($o.PSObject.Properties[$n]) { $o.$n } else { $null } }
    if ($Document) {
        $rep = & $prop $Document 'report'
        $r = & $prop $rep 'run'
        return [pscustomobject]@{ Run = $r; Overall = [string](& $prop $Document 'overall'); ReportStatus = $(if ($rep) { [string](& $prop $rep 'reportStatus') } else { $null })
                                  ExitCode = (& $prop $Document 'exitCode'); Executed = [int](& $prop $Document 'executedCount'); Source = $Source
                                  MatrixOs = [string](& $prop (& $prop $r 'ci') 'matrixOs'); Cleanup = (& $prop $Document 'cleanupCounts') }
    }
    return [pscustomobject]@{ Run = $Run; Overall = $Overall; ReportStatus = $ReportStatus; ExitCode = $ExitCode; Executed = $Executed; Source = $Source
                              MatrixOs = [string](& $prop (& $prop $Run 'ci') 'matrixOs'); Cleanup = $null }
}

# Consolidation of normal CI and HIL-CI evidence of one authorized revision (operator 2026-12-22): FINAL only when every
# condition holds, never because provenance matches:
#   provenance     every HIL leg pairs with the CI leg of its configuration (Compare-AvbRunProvenance MATCHED);
#   completeness   every leg's report is COMPLETE, it has an exit code and executed at least one item;
#   configurations every required configuration has its CI leg and every required HIL suite;
#   verdicts       every leg's own overall verdict is PASSED; each stays listed apart (Verdicts), none is aggregated away.
# With -RequiredCiSuites (and -RequiredCiMatrix) every CI leg is required by configuration, suite and matrix OS (Option A,
# operator 2026-12-22): each must be one document of its own - never the first CI document of a configuration for all.
# With -Upstream @{ runId; runAttempt; revision } (the authorized CI run): a CI document of another run or attempt is
# unrelated (Unrelated; never counted, never fills a leg); one of the authorized run with another revision contradicts it.
# Evidence defects - two documents for one leg, a contradicting revision, an exit code that contradicts the document's own
# overall - make the association ambiguous: INELIGIBLE, and that leg's verdicts are not read.
# Status: INELIGIBLE (provenance or an evidence defect), INCOMPLETE (a leg, a configuration, an execution or a coverage gap
# missing), NOT_PASSING (a verdict), PRELIMINARY (no HIL leg yet, CI complete and passing), FINAL. Provenance: MATCHED,
# PRELIMINARY or INELIGIBLE. The verdicts stay apart: Functional (each leg's overall), Execution (completeness), Evidence
# (provenance and association), Cleanup (each HIL leg's cleanup results - reported, never a status: the cleanup gate is
# WP3). Every reason is kept. This is a report of the evidence: the acceptance decision stays with the workflow (hil.yml
# hil-acceptance), and no status here says VERIFIED for a requirement (#443).
function Join-AvbRunEvidence {
    param([object[]]$Ci = @(), [object[]]$Hil = @(), [string[]]$RequiredConfigurations = @('Debug', 'Release'),
          [string[]]$RequiredHilSuites = @('HardwareUnit', 'HardwareIntegration'), [string[]]$RequiredCiSuites = @(), [string[]]$RequiredCiMatrix = @(),
          [System.Collections.IDictionary]$Upstream = $null)
    $ciAll = @($Ci | Where-Object { $_ }); $hilAll = @($Hil | Where-Object { $_ })
    $out = { param([string]$Status, [string]$Prov, [string[]]$Why, $Cfgs = @(), $Verdicts = @(), $Rev = $null, $Execution = @(), $Evidence = @(), $Cleanup = @(), $Unrelated = @())
        [pscustomobject]@{ Status = $Status; Provenance = $Prov; Reasons = @($Why); Configurations = @($Cfgs); Verdicts = @($Verdicts); Functional = @($Verdicts)
                           Execution = @($Execution); Evidence = @($Evidence); Cleanup = @($Cleanup); Unrelated = @($Unrelated); Revision = $Rev } }
    if (-not $ciAll) { return & $out 'INELIGIBLE' 'INELIGIBLE' @('CI leg missing') -Evidence @('CI leg missing') }
    $name = { param([string]$Kind, $l) "$Kind $($l.Run.configuration) $($l.Run.suite)" + $(if ($l.MatrixOs) { " $($l.MatrixOs)" } else { '' }) }
    $evidence = @(); $unrelated = @(); $inel = @(); $incomplete = @(); $notPassing = @()
    # CI documents of the authorized run only; the rest is unrelated, a revision contradiction an evidence defect.
    $ciL = @()
    foreach ($l in $ciAll) {
        if ($Upstream) {
            $want = "$($Upstream['runId'])/$($Upstream['runAttempt'])"
            $rid = if ($l.Run -and $l.Run.ci) { "$($l.Run.ci.runId)/$($l.Run.ci.runAttempt)" } else { '' }
            if (-not $rid) { $unrelated += "$($l.Source): no CI run provenance"; continue }
            if ($rid -cne $want) { $unrelated += "$($l.Source): run $rid, not the authorized $want"; continue }
            if ($Upstream['revision'] -and [string]$l.Run.sourceRevision -cne [string]$Upstream['revision']) {
                $evidence += "$(& $name 'CI' $l): revision $($l.Run.sourceRevision) contradicts the authorized $($Upstream['revision']) of run $want"
                $l | Add-Member -NotePropertyName Defect -NotePropertyValue $true -Force
            }
        }
        $ciL += $l
    }
    # One document per leg; an exit code must agree with the document's own overall.
    $exitAgrees = { param($l)
        if ($null -eq $l.ExitCode) { return $true }
        if ($l.Overall -ceq 'IN_PROGRESS') { return $false }
        if ($l.Overall -notin @('PASSED', 'NO_TESTS', 'FAILED', 'INCOMPLETE', 'NOT_VERIFIED', 'INTERRUPTED')) { return $true }
        return (([int]$l.ExitCode -eq 0) -eq ($l.Overall -in @('PASSED', 'NO_TESTS'))) }
    $usable = @()
    foreach ($set in @(@('CI', $ciL), @('HIL', $hilAll))) {
        $kind = $set[0]
        foreach ($g in @(@($set[1]) | Where-Object { $_ } | Group-Object { & $name $kind $_ })) {
            if ($g.Count -gt 1) { $evidence += "$($g.Name): $($g.Count) documents ($(@($g.Group | ForEach-Object { $_.Source }) -join ', '))"; continue }
            $l = $g.Group[0]
            if ($l.PSObject.Properties['Defect']) { continue }
            if (-not (& $exitAgrees $l)) { $evidence += "$($g.Name): exit code $($l.ExitCode) contradicts overall $($l.Overall)"; continue }
            $usable += , @($kind, $l)
        }
    }
    # Every required leg: CI per configuration (and suite and matrix OS), HIL per configuration and suite once a HIL leg exists.
    $cfgs = @(); $rev = $null
    foreach ($cfg in $RequiredConfigurations) {
        $c = @($ciL | Where-Object { $_.Run.configuration -ceq $cfg })
        if ($RequiredCiSuites) {
            foreach ($su in $RequiredCiSuites) { foreach ($os in @($(if ($RequiredCiMatrix) { $RequiredCiMatrix } else { '' }))) {
                if (-not @($c | Where-Object { $_.Run.suite -ceq $su -and [string]$_.MatrixOs -ceq $os })) { $incomplete += "${cfg}: CI $su$(if ($os) { " $os" }) missing" }
            } }
        } elseif (-not $c) { $incomplete += "${cfg}: CI leg missing" }
        if (-not $hilAll) { continue }
        $h = @($hilAll | Where-Object { $_.Run.configuration -ceq $cfg })
        foreach ($s in $RequiredHilSuites) { if (-not @($h | Where-Object { $_.Run.suite -ceq $s })) { $incomplete += "${cfg}: HIL $s missing" } }
        $cu = @($usable | Where-Object { $_[0] -eq 'CI' -and $_[1].Run.configuration -ceq $cfg } | ForEach-Object { $_[1] })
        if (-not $cu) { continue }
        $hw = @(); $hi = $null
        foreach ($x in @($usable | Where-Object { $_[0] -eq 'HIL' -and $_[1].Run.configuration -ceq $cfg } | ForEach-Object { $_[1] })) {
            # Every CI leg of the configuration against this HIL leg (all share run, attempt, revision and configuration).
            $why = @(); $m = $null
            foreach ($cl in $cu) { $p = Compare-AvbRunProvenance -Ci $cl.Run -Hil $x.Run; if ($p.Status -ceq 'MATCHED') { if (-not $m) { $m = $p } } else { $why += $p.Reasons } }
            if ($why) { $inel += @($why | Select-Object -Unique | ForEach-Object { "$cfg $($x.Run.suite): $_" }) }
            elseif ($m) { $hw += $m.Scopes.Hardware; if (-not $hi) { $hi = $m.Scopes.HardwareIndependent }; $rev = $m.Revision }
        }
        if ($hw) { $cfgs += [pscustomobject]@{ Configuration = $cfg; Scopes = [pscustomobject]@{ HardwareIndependent = $hi; Hardware = $hw } } }
    }
    if (-not $hilAll) {   # CI provenance alone (local evidence, wrong scope) still disqualifies
        foreach ($cl in @($usable | Where-Object { $_[0] -eq 'CI' } | ForEach-Object { $_[1] })) {
            $p = Compare-AvbRunProvenance -Ci $cl.Run -Hil $null
            if ($p.Status -ceq 'INELIGIBLE') { $inel += @($p.Reasons) }
        }
        $inel = @($inel | Select-Object -Unique)
    }
    # Execution and functional verdicts of each usable leg; cleanup apart.
    $verdicts = @(); $cleanup = @()
    foreach ($u in $usable) {
        $l = $u[1]; $n = & $name $u[0] $l
        if ($l.ReportStatus -cne 'COMPLETE') { $incomplete += "$n report $(if ($l.ReportStatus) { $l.ReportStatus } else { 'missing' })" }
        if ($null -eq $l.ExitCode) { $incomplete += "$n exit code missing" }
        if ($l.Executed -le 0) { $incomplete += "$n no test executed" }
        $verdicts += "$n $(if ($l.Overall) { $l.Overall } else { 'missing' })"
        if ($l.Overall -cne 'PASSED') {
            if ($l.Overall -in @('INCOMPLETE', 'IN_PROGRESS', 'INTERRUPTED') -or -not $l.Overall) { $incomplete += "$n overall $(if ($l.Overall) { $l.Overall } else { 'missing' })" }
            else { $notPassing += "$n overall $($l.Overall)" }
        }
        if ($u[0] -eq 'HIL') {
            $cc = $l.Cleanup
            $cv = if ($null -eq $cc) { 'NOT_RECORDED' } elseif ([int]$cc.FAILED -gt 0) { 'FAILED' } elseif ([int]$cc.NOT_VERIFIED + [int]$cc.NOT_ATTEMPTED -gt 0) { 'NOT_VERIFIED' } elseif ([int]$cc.SUCCESS -gt 0) { 'SUCCESS' } else { 'NOT_REQUIRED' }
            $cleanup += "$n $cv"
        }
    }
    $why = @($evidence + $inel + $incomplete + $notPassing)
    if (-not $hilAll) { $why += 'HIL leg missing' }
    $prov = if ($inel) { 'INELIGIBLE' } elseif (-not $hilAll) { 'PRELIMINARY' } else { 'MATCHED' }
    $status = if ($evidence -or $inel) { 'INELIGIBLE' } elseif ($incomplete) { 'INCOMPLETE' } elseif ($notPassing) { 'NOT_PASSING' } elseif (-not $hilAll) { 'PRELIMINARY' } else { 'FINAL' }
    return & $out $status $prov $why $cfgs $verdicts $rev -Execution $incomplete -Evidence @($evidence + $inel) -Cleanup $cleanup -Unrelated $unrelated
}
