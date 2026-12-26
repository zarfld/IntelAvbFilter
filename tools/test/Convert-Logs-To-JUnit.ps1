# Convert-Logs-To-JUnit.ps1
#
# Converts local hardware test log files to JUnit XML for CI reporting.
# This allows local test results (requiring hardware + installed driver) to be
# committed as "test evidence" and surfaced in GitHub Actions test result UI.
#
# Usage:
#   .\Convert-Logs-To-JUnit.ps1                       # latest run, output to test-evidence/
#   .\Convert-Logs-To-JUnit.ps1 -RunDate "20260323"   # specific date
#   .\Convert-Logs-To-JUnit.ps1 -OutputFile "out.xml" # custom output path
#
# Implements: #265 (TEST-COVERAGE-001), #244 (TEST-BUILD-CI-001)
# Traces to:  #98 (REQ-NF-BUILD-CI-001)

param(
    [Parameter(Mandatory=$false)]
    [string]$LogsDir = "",

    [Parameter(Mandatory=$false)]
    [string]$RunDate = "",       # YYYYMMDD -- default: most recent date found

    [Parameter(Mandatory=$false)]
    [string]$OutputFile = "",    # default: test-evidence/hardware-results-YYYYMMDD.xml

    # When -OutputFile is explicitly supplied (isolated/sentinel runs) the caller
    # is responsible for its own output destination; skip writing the shared
    # hardware-results-latest.xml and traceability-summary-*.md so that
    # behavioral test runs cannot corrupt production HIL evidence.
    # Set this switch explicitly to force evidence-dir writes even when -OutputFile is set.
    [Parameter(Mandatory=$false)]
    [switch]$ForceEvidenceDir,

    [Parameter(Mandatory=$false)]
    [switch]$ShowDetails,

    # Build configuration / suite the logs were produced under; recorded as <property>
    # elements so Debug and Release results stay distinguishable in the JUnit evidence.
    [Parameter(Mandatory=$false)]
    [string]$Configuration = "",

    [Parameter(Mandatory=$false)]
    # NOTE: not named $Suite - PowerShell variables are case-insensitive and this script
    # uses $suite as a loop variable for parsed log suites.
    [string]$SuiteName = "",

    # Verification is MANDATORY unless this switch is given (fail-closed default):
    # INCONCLUSIVE -> <failure/>.  With the switch it keeps its label as <skipped/>.
    # SKIP_NOT_IMPLEMENTED is a labelled <skipped/> in both modes; the suite runner
    # decides whether it makes a mandatory run incomplete.  No suite uses it (the former HardwareMutation lane no longer exists).
    [Parameter(Mandatory=$false)]
    [switch]$OptionalVerification,

    # Exact log files of ONE runner execution (Run-Tests-CI.ps1 passes the logs of its own result records).  When
    # given, nothing is discovered by date: a same-date log of another suite, configuration or earlier run is never
    # included, a test executed twice keeps both logs, and a listed file that does not exist is an error.
    # (LocalSuites_20261029_065141: every suite JUnit reported "Found 160 test log(s)" from the shared logs directory.)
    [Parameter(Mandatory=$false)]
    [string[]]$LogFiles,

    # Identity of that execution, written as <property> elements on every testsuite (run, revision, driver, results
    # document) so each JUnit is attributable without the directory it was found in.
    [Parameter(Mandatory=$false)]
    [System.Collections.IDictionary]$RunIdentity,

    # The results document (avb-runner-results/1) of that execution (#592 D1, operator 2026-12-22).  When given, it is the
    # authority: the logs are the records' logs of the document, a log of an executed invocation gets its testcases from
    # the canonical report of that invocation (tools/lib/AvbTestReport.ps1 Get-AvbReportTestcases) - an execution error
    # (timeout, crash, interruption, planned case without a result, evidence problem) is an <error>, never a <failure> -
    # and an invocation that has no record (RUN_STOPPED, RUN_INTERRUPTED, interrupted while running) is a testsuite of its
    # own.  Only the runner's own record lines (gates, coverage gaps, checks) are still read as log text.  Without it every
    # log is read as text: LEGACY_TEXT, a compatibility input that cannot see execution errors.
    [Parameter(Mandatory=$false)]
    [string]$ResultsJson = "",

    # A directory of results documents (results-*.json, as every run writes them) for the evidence consumers
    # (pre-commit-update-evidence.ps1, Capture-RunEvidence.ps1; WP2, operator 2026-12-22).  The logs are selected as
    # without it (date-based latest per executable, or -LogFiles); each selected log that a document there reports gets
    # its testcases from that invocation report, a running item of a killed run (IN_PROGRESS document, report.inFlight)
    # is built from its journal, and a log no document reports is read as text, labelled LEGACY_TEXT.  Two documents
    # that report one selected invocation differently stop the conversion.  Not together with -ResultsJson.
    [Parameter(Mandatory=$false)]
    [string]$ResultsDir = ""
)

$ErrorActionPreference = 'Stop'
# Set only by date discovery (the historical evidence path, #533); the formal -LogFiles / -ResultsJson modes keep $false.
$script:HistoricalDiscovery = $false

# Canonical verdict vocabulary shared with Parse-TestResults.ps1 and Run-Tests-CI.ps1.
. (Join-Path $PSScriptRoot '..\lib\TestVerdict.ps1')   # shared verdict vocabulary (library; tools/lib)
$resultsDoc = $null
if ($ResultsJson -and $ResultsDir) { Write-Error "-ResultsJson and -ResultsDir exclude each other (one run's document, or the documents beside selected logs)"; exit 1 }
if ($ResultsDir) {
    . (Join-Path $PSScriptRoot '..\lib\AvbTestReport.ps1')
    if (-not (Test-Path -LiteralPath $ResultsDir -PathType Container)) { Write-Error "Results directory not found: $ResultsDir"; exit 1 }
}
if ($ResultsJson) {
    . (Join-Path $PSScriptRoot '..\lib\AvbTestReport.ps1')   # the shared report projections (Get-AvbReportTestcases)
    if (-not (Test-Path -LiteralPath $ResultsJson -PathType Leaf)) { Write-Error "Results document not found: $ResultsJson"; exit 1 }
    $resultsDoc = Get-Content -LiteralPath $ResultsJson -Raw | ConvertFrom-Json
    if (-not $resultsDoc.PSObject.Properties['report'] -or -not $resultsDoc.report) { Write-Error "Results document has no report section: $ResultsJson"; exit 1 }
}

# ------------------------------------------------------------------
# Paths
# ------------------------------------------------------------------
$scriptDir   = $PSScriptRoot
$repoRoot    = Split-Path (Split-Path $scriptDir -Parent) -Parent
$logsPath    = if ($LogsDir) { $LogsDir } else { Join-Path $repoRoot "logs" }
$evidenceDir = Join-Path $repoRoot "test-evidence"

# Write shared evidence-dir files (hardware-results-latest.xml, traceability MD)
# only when NOT running in isolated/sentinel mode.
# Isolated mode: -OutputFile is explicitly supplied and -ForceEvidenceDir is absent.
$writeEvidenceDir = $ForceEvidenceDir -or (-not $OutputFile)

if (-not (Test-Path $logsPath)) {
    Write-Error "Logs directory not found: $logsPath"
    exit 1
}

# ------------------------------------------------------------------
# Discover available test log files (individual per-test logs)
# Format: <testname>.exe_<YYYYMMDD>_<HHMMSS>.log
# ------------------------------------------------------------------
if ($resultsDoc) {
    # The logs of the document's records, in record order (a log shared by two records counts once).
    $recLogs = @(@($resultsDoc.records) | Where-Object { $_ -and $_.PSObject.Properties['logPath'] -and $_.logPath } | ForEach-Object { [string]$_.logPath } | Select-Object -Unique)
    $missingLogs = @($recLogs | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missingLogs.Count -gt 0) {
        Write-Error "Log file(s) of the results document's records not found: $($missingLogs -join ', ')"
        exit 1
    }
    $targetLogs = @($recLogs | ForEach-Object { Get-Item -LiteralPath $_ })
    if ($RunDate -eq "") { $RunDate = Get-Date -Format 'yyyyMMdd' }
    Write-Host "[INFO] Results document $ResultsJson ($(@($resultsDoc.report.invocations).Count) invocation report(s), $($targetLogs.Count) record log(s))" -ForegroundColor Cyan
} elseif ($PSBoundParameters.ContainsKey('LogFiles')) {
    $missingLogs = @($LogFiles | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missingLogs.Count -gt 0) {
        Write-Error "Listed log file(s) not found: $($missingLogs -join ', ')"
        exit 1
    }
    $targetLogs = @($LogFiles | Sort-Object -Unique | ForEach-Object { Get-Item -LiteralPath $_ })
    if ($RunDate -eq "") { $RunDate = Get-Date -Format 'yyyyMMdd' }
    Write-Host "[INFO] Using $($targetLogs.Count) listed log(s) of this run (no date discovery)" -ForegroundColor Cyan
} else {
# The historical evidence path (date discovery, #533): only actual results and recognized summaries become testcases.
$script:HistoricalDiscovery = $true
$allTestLogs = Get-ChildItem $logsPath -Filter "*.exe_*.log" |
    Where-Object { $_.Name -notmatch "^full_test_suite|^test_logs" } |
    Sort-Object Name

# #533: a DbgView capture is a diagnostic log, never a test result.  Run-Tests-Elevated -CaptureDbgView names it
# dbgview_<TestName>_<ts>.log (Get-AvbElevatedDbgViewLog) and writes <log>.capture.json beside it, so a capture of an .exe
# matches the pattern above.  It stays in logs/ for analysis and is named here; it gets no testsuite and no testcase.
$diagnosticLogs = @($allTestLogs | Where-Object { $_.Name -match '^dbgview_' -or (Test-Path -LiteralPath "$($_.FullName).capture.json") })
$diagnosticNames = @($diagnosticLogs | ForEach-Object { $_.FullName })
$allTestLogs = @($allTestLogs | Where-Object { $diagnosticNames -notcontains $_.FullName })

if ($allTestLogs.Count -eq 0) {
    Write-Warning "No test log files found in: $logsPath"
    exit 0
}

# Derive dates from filenames: testname.exe_YYYYMMDD_HHMMSS.log
$availableDates = $allTestLogs |
    ForEach-Object { if ($_.Name -match '\.exe_(\d{8})_\d{6}\.log$') { $Matches[1] } } |
    Sort-Object -Unique

if ($RunDate -eq "") {
    $RunDate = $availableDates | Select-Object -Last 1
    Write-Host "[INFO] Using most recent run date: $RunDate" -ForegroundColor Cyan
} elseif ($availableDates -notcontains $RunDate) {
    Write-Error "No test logs found for date: $RunDate. Available: $($availableDates -join ', ')"
    exit 1
}

# Filter to the target date -- take the LAST (most recent) log per test binary
$runLogs = $allTestLogs |
    Where-Object { $_.Name -match "\.exe_${RunDate}_\d{6}\.log$" } |
    Sort-Object LastWriteTime

# When multiple runs exist for same test on same date, keep the latest
$latestByTest = @{}
foreach ($log in $runLogs) {
    if ($log.Name -match '^(.+\.exe)_\d{8}_\d{6}\.log$') {
        $latestByTest[$Matches[1]] = $log
    }
}
$targetLogs = $latestByTest.Values | Sort-Object Name

Write-Host "[INFO] Found $($targetLogs.Count) test log(s) for date $RunDate" -ForegroundColor Cyan
foreach ($d in @($diagnosticLogs | Where-Object { $_.Name -match "_${RunDate}_\d{6}\.log$" })) {
    Write-Host "[INFO] Diagnostic log kept for analysis, not a test result (#533): $($d.Name)" -ForegroundColor Cyan
}
}

# ------------------------------------------------------------------
# Also find the full suite log for metadata
# ------------------------------------------------------------------
$machineName = $env:COMPUTERNAME
$osVersion   = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).Version
$timestamp   = Get-Date -Format "yyyy-MM-ddTHH:mm:ss"

$fullSuiteLog = Get-ChildItem $logsPath -Filter "full_test_suite_${RunDate}_*.log" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime | Select-Object -Last 1

if ($fullSuiteLog) {
    $hdrLines = Get-Content $fullSuiteLog.FullName -TotalCount 20
    foreach ($line in $hdrLines) {
        if ($line -match 'Machine:\s+(.+)') { $machineName = $Matches[1].Trim(); break }
    }
}

# ------------------------------------------------------------------
# XML escape helper (ASCII-safe -- avoids literal & in source)
# ------------------------------------------------------------------
function EscapeXml {
    param([string]$s)
    $s = $s.Replace('&',  'and')
    $s = $s.Replace('<',  '[')
    $s = $s.Replace('>',  ']')
    $s = $s.Replace('"',  "'")
    return $s
}

# ------------------------------------------------------------------
# Extract Verifies/Implements issue refs from log lines.
# Returns hashtable { VerifiesNums, ImplementsNums } — lists of issue-number strings.
# Supports formats:
#   "Verifies: #64 (REQ-F-...)"     "Implements: #273 (...)"
#   "Issue: #273 (...)"              "Requirement: #64 (...)"
#   "║ Verifies: #3   ║"             "Issue #238 | Verifies: #149 ..."
# ------------------------------------------------------------------
function Get-TraceabilityFromLines {
    param([string[]]$Lines)
    $verifies   = [System.Collections.Generic.List[string]]::new()
    $implements = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $Lines) {
        # Strip box-drawing chars from line boundaries
        $stripped = $line.Trim() -replace '^[║│┃=─\-]+\s*', '' -replace '\s*[║│┃=─\-]+$', ''
        # Split on pipe separators to prevent cross-contamination
        foreach ($seg in ($stripped -split '\|')) {
            $s = $seg.Trim()
            # Verifies / Requirement keyword → requirement issue refs
            if ($s -match '\b(?:Verifies?|Requirement)[:\s]') {
                [regex]::Matches($s, '#(\d+)') | ForEach-Object {
                    $n = $_.Groups[1].Value
                    if (-not $verifies.Contains($n)) { $verifies.Add($n) }
                }
            }
            # Implements / Issue keyword → test/implementation issue refs
            if ($s -match '\bImplements?\s*[:#]|\bImplements\s+#|\bIssue\s*[:#]\s*#|\bIssue\s+#\d') {
                [regex]::Matches($s, '#(\d+)') | ForEach-Object {
                    $n = $_.Groups[1].Value
                    if (-not $implements.Contains($n)) { $implements.Add($n) }
                }
            }
        }
    }
    return @{ VerifiesNums = $verifies; ImplementsNums = $implements }
}

# ------------------------------------------------------------------
# Parse a single test log file
# ------------------------------------------------------------------
function Parse-TestLog {
    param([System.IO.FileInfo]$LogFile)

    $lines = Get-Content $LogFile.FullName -ErrorAction SilentlyContinue
    if (-not $lines) { return $null }

    $testName = if ($LogFile.Name -match '^(.+)\.exe_\d{8}_\d{6}\.log$') { $Matches[1] } else { $LogFile.BaseName }

    # --- Extract individual named test cases ---
    # Patterns observed in logs:
    #   "[PASS] TC-HAL-001: description"
    #   "[FAIL] TC-HAL-001: description"
    #   "[SKIP] TC-HAL-001: description"
    #   "PASS: TC-SCRIPTS-001: description"
    #   "FAIL: TC-MAGIC-001: description"
    #   "[PASS] [Adapter0[VEN_8086:DEV_125B]] TC-LCY-001: description"  (adapter-prefixed)
    #   "[FAIL] [Adapter0[VEN_8086:DEV_125B]] TC-LCY-003: description"  (adapter-prefixed)
    #   "[SKIP] [Adapter0[VEN_8086:DEV_125B]] TC-LCY-006: description"  (adapter-prefixed)
    # The adapter prefix is included in the case name so each adapter×TC combination
    # is unique in the JUnit XML, giving correct per-adapter pass/fail granularity.

    $cases     = [System.Collections.Generic.List[hashtable]]::new()
    $caseNames = [System.Collections.Generic.HashSet[string]]::new()

    # Optional adapter prefix pattern: [AdapterN[VEN_XXXX:DEV_YYYY]]
    $adapterPrefix = '(?:\[Adapter\d+\[[^\]]*\]\]\s+)?'

    $caseBody = "($adapterPrefix(?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+.*)"
    # Legacy text form used by existing C tests:  [SKIP] TC-X/adapter:0: SKIP_UNSUPPORTED: reason
    $legacyRx = "^\[SKIP\]\s+$adapterPrefix(?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+(?:/adapter:\d+)?\s*:?\s*(SKIP_UNSUPPORTED|SKIP_NOT_IMPLEMENTED)\b"

    foreach ($line in $lines) {
        $stripped = $line.Trim()

        # Labelled non-pass/fail verdicts (shared vocabulary: tools/lib/TestVerdict.ps1).
        # Before this branch existed the converter silently ignored [SKIP_UNSUPPORTED].
        $labelled = $null; $labelledBody = $null
        if ($stripped -match "^\[(SKIP_UNSUPPORTED|SKIP_NOT_IMPLEMENTED|INCONCLUSIVE)\]\s+$caseBody") {
            $labelled = $Matches[1]; $labelledBody = $Matches[2]
        } elseif ($stripped -match $legacyRx) {
            $labelled = $Matches[1]
            [void]($stripped -match "^\[SKIP\]\s+$caseBody")
            $labelledBody = $Matches[1]
        }

        if ($labelled) {
            $caseName = ($labelledBody -replace '\s*\(.*\)\s*$', '').Trim()
            $class    = Get-AvbVerdictClass -Verdict $labelled -Optional:$OptionalVerification
            if ($caseNames.Add($caseName)) {
                # The exact verdict stays in the message; testcase id, adapter and any
                # ntstatus=/did= evidence printed by the test are part of the body text.
                $cases.Add(@{ Name = $caseName; Verdict = $labelled
                              Failed  = ($class -eq 'failure'); Skipped = ($class -eq 'skipped')
                              FailMsg = "[$labelled] $labelledBody" })
            }
        } elseif ($stripped -match "^\[PASS\]\s+($adapterPrefix(?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+.*)" -or
            $stripped -match '^PASS:\s+((?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+.*)') {
            $caseName = ($Matches[1] -replace '\s*\(.*\)\s*$', '').Trim()
            if ($caseNames.Add($caseName)) {
                $cases.Add(@{ Name = $caseName; Verdict = 'PASS'; Failed = $false; Skipped = $false; FailMsg = '' })
            }
        } elseif ($stripped -match "^\[FAIL\]\s+($adapterPrefix(?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+.*)" -or
                  $stripped -match '^FAIL:\s+((?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+.*)') {
            $caseName = ($Matches[1] -replace '\s*\(.*\)\s*$', '').Trim()
            if ($caseNames.Add($caseName)) {
                $cases.Add(@{ Name = $caseName; Verdict = 'FAIL'; Failed = $true; Skipped = $false; FailMsg = $stripped })
            }
        } elseif ($stripped -match "^\[(INFRA_FAILURE|BLOCKED|CLEANUP_FAILED|INCONCLUSIVE_RESTORATION|FAILED_SETUP)\]\s+($adapterPrefix(?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+.*)") {
            # INFRA_FAILURE, BLOCKED, CLEANUP_FAILED, INCONCLUSIVE_RESTORATION and FAILED_SETUP are all hard failures
            # in JUnit; the exact label stays in the message.
            # They must never appear as <skipped/> — doing so masks infrastructure breakage.
            $infStatus = $Matches[1].Trim()
            $caseName  = ($Matches[2] -replace '\s*\(.*\)\s*$', '').Trim()
            if ($caseNames.Add($caseName)) {
                $cases.Add(@{ Name = $caseName; Verdict = $infStatus; Failed = $true; Skipped = $false;
                              FailMsg = "[$infStatus] $($stripped -replace '^\[' + $infStatus + '\]\s*', '')" })
            }
        } elseif ($stripped -match "^\[SKIP\]\s+($adapterPrefix(?:TC|IT|VV|UT|REG|TEST)-[A-Z0-9_-]+.*)") {
            $caseName = ($Matches[1] -replace '\s*\(.*\)\s*$', '').Trim()
            if ($caseNames.Add($caseName)) {
                $cases.Add(@{ Name = $caseName; Verdict = 'SKIP'; Failed = $false; Skipped = $true; FailMsg = '' })
            }
        }
    }

    # --- Extract overall summary totals ---
    $totalTests = 0; $passedTests = 0; $failedTests = 0; $skippedTests = 0
    $allText = $lines -join "`n"

    # Form 1: "Total: 17  Passed: 11  Failed: 0  Skipped: 6"  (all on one line)
    if ($allText -match '(?m)Total:\s*(\d+)\s+Passed:\s*(\d+)\s+Failed:\s*(\d+)') {
        $totalTests   = [int]$Matches[1]
        $passedTests  = [int]$Matches[2]
        $failedTests  = [int]$Matches[3]
        if ($allText -match '(?m)Skipped:\s*(\d+)') { $skippedTests = [int]$Matches[1] }
    }
    # Form 2: multiline "Total:  345\n  Passed: 345\n  Failed: 0"
    if ($totalTests -eq 0 -and $allText -match '(?m)^\s*Total:\s*(\d+)') {
        $totalTests   = [int]$Matches[1]
        if ($allText -match '(?m)^\s*Passed:\s*(\d+)')  { $passedTests  = [int]$Matches[1] }
        if ($allText -match '(?m)^\s*Failed:\s*(\d+)')  { $failedTests  = [int]$Matches[1] }
        if ($allText -match '(?m)^\s*Skipped:\s*(\d+)') { $skippedTests = [int]$Matches[1] }
    }
    # Form 3: "Tests Passed: X" / "Tests Failed: Y"
    if ($totalTests -eq 0 -and $allText -match 'Tests Passed:\s*(\d+)') {
        $passedTests  = [int]$Matches[1]
        if ($allText -match 'Tests Failed:\s*(\d+)') { $failedTests = [int]$Matches[1] }
        $totalTests   = $passedTests + $failedTests
    }

    # --- Build final test case list ---
    $testCases = [System.Collections.Generic.List[hashtable]]::new()

    if ($cases.Count -gt 0) {
        foreach ($c in $cases) { $testCases.Add($c) }
    } else {
        # No named test cases -- emit one synthetic entry from the summary
        $overallFailed  = ($failedTests -gt 0) -or ($allText -match '(?i)TESTS?\s+FAILED(?![:\s]*\d)')
        $overallSkipped = ($totalTests -eq 0 -and $passedTests -eq 0 -and $failedTests -eq 0)
        $msg = if ($overallFailed) { "$failedTests test(s) failed - see $($LogFile.Name)" } else { '' }
        if ($overallSkipped -and -not $overallFailed -and $script:HistoricalDiscovery) {
            # #533 AC2 (operator decision B, 2026-12-23): no recognized verdict and no summary is neither a SKIP nor a PASS.
            # One error entry naming the log keeps the test visible; it is no functional failure.
            $testCases.Add(@{
                Name    = "${testName} (no recognized result)"
                Verdict = 'ERROR'
                Failed  = $false
                Skipped = $false
                Error   = $true
                FailMsg = "no recognized testcase verdict or test summary in $($LogFile.Name) (LEGACY_TEXT): not passed, not skipped"
            })
        } else {
        $testCases.Add(@{
            Name    = "${testName} (overall)"
            Verdict = if ($overallFailed) { 'FAIL' } elseif ($overallSkipped) { 'SKIP' } else { 'PASS' }
            Failed  = $overallFailed
            Skipped = $overallSkipped
            FailMsg = $msg
        })
        }
    }

    # Extract Verifies/Implements refs from the log content
    $tracing = Get-TraceabilityFromLines -Lines $lines

    # #533 AC6/AC7: historical metadata as observed in THIS log (forms printed by the tests, logs of 2026-12-16), never read
    # from the machine that converts it; a value missing from the log is simply absent.  Several values in one log are all
    # listed.  No source-revision form occurs in the test logs, so none is reported.
    $observed = [ordered]@{}
    if ($script:HistoricalDiscovery) {
        $uniq = { param([string[]]$Patterns) @(foreach ($rx in $Patterns) { foreach ($m in [regex]::Matches($allText, $rx)) { $m.Groups[1].Value } }) | Select-Object -Unique }
        if ($LogFile.Name -match '\.exe_(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})\.log$') {
            $observed['execution_started'] = '{0}-{1}-{2}T{3}:{4}:{5}' -f $Matches[1], $Matches[2], $Matches[3], $Matches[4], $Matches[5], $Matches[6]
        }
        $v = @(& $uniq @('(?i)\bdriver version\s*[:=]?\s*(\d+\.\d+(?:\.\d+){0,2})', '(?i)\bloaded driver (\d+\.\d+(?:\.\d+){0,2}) flags'))
        if ($v.Count) { $observed['observed_driver_version'] = $v -join ', ' }
        $v = @(& $uniq @('\((Debug|Release) build\)', '-> (Debug|Release) build'))
        if ($v.Count) { $observed['observed_build_configuration'] = $v -join ', ' }
        $v = @(& $uniq @('(?i)loaded driver image: [^\r\n]*?\bsha256=([0-9A-F]{64})\b'))
        if ($v.Count) { $observed['observed_driver_image_sha256'] = $v -join ', ' }
        $v = @(& $uniq @('VID=0x(8086 DID=0x[0-9A-Fa-f]{4})', '\[Adapter\d+\[VEN_(8086:DEV_[0-9A-Fa-f]{4})\]\]') | ForEach-Object { ($_ -replace ' DID=0x|:DEV_', ':').ToUpperInvariant() } | Select-Object -Unique)
        if ($v.Count) { $observed['observed_adapters'] = $v -join ', ' }
    }

    return @{
        Observed       = $observed
        Name           = $testName
        Total          = [Math]::Max($totalTests, $testCases.Count)
        Passed         = $passedTests
        Failed         = $failedTests
        Skipped        = $skippedTests
        LogFile        = $LogFile.Name
        TestCases      = $testCases
        RunTime        = [Math]::Max(0, (($LogFile.LastWriteTime) - ($LogFile.CreationTime)).TotalSeconds)
        VerifiesNums   = $tracing.VerifiesNums
        ImplementsNums = $tracing.ImplementsNums
    }
}

# ------------------------------------------------------------------
# Results document: testsuites from the canonical report (#592 D1)
# ------------------------------------------------------------------
# A testcase of the shared projection in this converter's form; the exact verdict leads the message, as in log text.
function ConvertFrom-AvbReportTestcase {
    param($X)
    $msg = '[{0}] {1}{2}' -f $X.Verdict, $X.Name, $(if ($X.Message) { ": $($X.Message)" } else { '' })
    # Props: the report testcase's properties (reportModel, testIssue, cleanup, ...; #592 F8 finding 3), written after the
    # result element of the testcase.
    return @{ Name = [string]$X.Name; Verdict = [string]$X.Verdict; Failed = ($X.Class -eq 'failure'); Skipped = ($X.Class -eq 'skipped')
              Error = ($X.Class -eq 'error'); FailMsg = $(if ($X.Class -eq 'pass') { '' } else { $msg }); Props = $X.Properties }
}

# The testsuite name of one invocation (#592 F8 finding 4): its log name plus the Registry entry's arguments, so two entries
# of one program (modes, cases) stay two testsuites; an entry without arguments keeps the log name alone.
function Get-AvbReportSuiteName {
    param([string]$Stem, $Invocation)
    $e = ([string]$Invocation.Entry).Trim(); $sp = $e.IndexOf(' ')
    if ($sp -lt 0) { return $Stem }
    return "$Stem $($e.Substring($sp + 1).Trim())"
}

# One testsuite of one invocation report: its testcases from Get-AvbReportTestcases (each case once, execution errors as
# their own testcases), Verifies/Implements from its log lines as traceability metadata only.
function New-AvbReportSuite {
    param([string]$Name, [string]$LogFile, [string[]]$Lines, $Invocation, [double]$RunTime)
    $cases = [System.Collections.Generic.List[hashtable]]::new()
    # A failed driver health check (#592 W2) is already one <failure> of this JUnit: the runner's own record and its
    # TC-INFRA-HEALTH log (TEST-SENTINEL-004). It is not counted a second time here; the report keeps it as an error.
    foreach ($x in @(Get-AvbReportTestcases -Invocations @($Invocation) | Where-Object { $_.Verdict -cne 'INFRA_FAILURE' })) { $cases.Add((ConvertFrom-AvbReportTestcase $x)) }
    $tracing = Get-TraceabilityFromLines -Lines $Lines
    return @{ Name = $Name; Total = $cases.Count; Passed = 0; Failed = 0; Skipped = 0; LogFile = $LogFile; TestCases = $cases; RunTime = $RunTime
              VerifiesNums = $tracing.VerifiesNums; ImplementsNums = $tracing.ImplementsNums
              Model = $(if ($Invocation.Model) { [string]$Invocation.Model } else { 'avb-test-report/1' }) }
}

$invByJournal = @{}; $extraInvocations = @(); $recordByLog = @{}; $docByJournal = @{}
# The invocations of one results document, by journal file name; $Selected (journal names of the selected logs) limits
# a directory of documents to what this conversion shows.  Returns the conflicts: one selected invocation that another
# document reports differently.
function Add-AvbDocumentInvocations {
    param($Doc, [string]$DocName, [hashtable]$Selected)
    $conflicts = @(); $covers = $false; $extra = @()
    foreach ($i in @($Doc.report.invocations)) {
        if (-not $i) { continue }
        $state = if ($i.PSObject.Properties['Process'] -and $i.Process) { $i.Process.state } else { $null }
        # An executed invocation: its record's log is <stem>.exe_<ts>.log beside its journal <stem>.journal_<ts>.jsonl.
        if ($state -and $i.Journal) {
            $jn = [System.IO.Path]::GetFileName([string]$i.Journal)
            if ($Selected -and -not $Selected.ContainsKey($jn)) { continue }
            $covers = $true
            if ($invByJournal.ContainsKey($jn) -and ($invByJournal[$jn] | ConvertTo-Json -Depth 20 -Compress) -cne ($i | ConvertTo-Json -Depth 20 -Compress)) {
                $conflicts += "$jn is reported differently by $($docByJournal[$jn]) and $DocName"; continue
            }
            if (-not $invByJournal.ContainsKey($jn)) { $invByJournal[$jn] = $i; $docByJournal[$jn] = $DocName }
        }
        # Invocations the runner keeps no record of: not started after a -FailFast stop or an interruption, or running when
        # the run was interrupted.  Every other one has a record whose log is converted below.
        $disp = if ($i.PSObject.Properties['Dispatch'] -and $i.Dispatch) { $i.Dispatch } else { $null }
        if (($disp -and $disp.state -eq 'NOT_DISPATCHED' -and $disp.disposition -in @('RUN_STOPPED', 'RUN_INTERRUPTED')) -or $state -eq 'INTERRUPTED') { $extra += $i }
    }
    # The item a killed runner left running (IN_PROGRESS document): no report in the document, so its own journal is
    # read - no process record, so an error of the execution, never a PASS from its log text.
    $fl = if ($Doc.report.PSObject.Properties['inFlight']) { $Doc.report.inFlight } else { $null }
    if ($Selected -and $fl -and $fl.journal) {
        $jn = [System.IO.Path]::GetFileName([string]$fl.journal)
        if ($Selected.ContainsKey($jn) -and -not $invByJournal.ContainsKey($jn)) {
            $covers = $true
            $jp = Join-Path $ResultsDir $jn
            $runnerPid = 0
            if (Test-Path -LiteralPath $jp) { foreach ($ln in [System.IO.File]::ReadAllLines($jp)) { try { $o = $ln | ConvertFrom-Json; if ($o.origin.type -eq 'executor') { $runnerPid = [int]$o.origin.pid; break } } catch { } } }
            $inv = Get-AvbInvocationReport -Entry ([string]$fl.entry) -JournalPath $jp -ProcessId 0 -RunnerProcessId $runnerPid -ConsoleLines @(Get-Content -LiteralPath $Selected[$jn] -ErrorAction SilentlyContinue)
            $invByJournal[$jn] = $inv; $docByJournal[$jn] = $DocName
        }
    }
    # Records only of a document that reports something shown here (or of the one document of the run).
    if ($covers -or -not $Selected) {
        foreach ($r in @($Doc.records)) { if ($r -and $r.PSObject.Properties['logPath'] -and $r.logPath -and -not $recordByLog.ContainsKey([string]$r.logPath)) { $recordByLog[[string]$r.logPath] = $r } }
        $script:extraInvocations += $extra
    }
    return $conflicts   # unrolled: none adds nothing to the caller's list
}
if ($resultsDoc) {
    $null = Add-AvbDocumentInvocations -Doc $resultsDoc -DocName ([System.IO.Path]::GetFileName($ResultsJson)) -Selected $null
} elseif ($ResultsDir) {
    # The journal names of the selected logs, and the documents beside them that have a report section.
    $sel = @{}
    foreach ($log in @($targetLogs)) { if ($log.Name -match '^(.+)\.exe_(\d{8}_\d{6})\.log$') { $sel["$($Matches[1]).journal_$($Matches[2]).jsonl"] = $log.FullName } }
    $noReport = @(); $unreadable = @(); $conflicts = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $ResultsDir -File -Filter 'results-*.json' | Sort-Object Name)) {
        $d = $null; try { $d = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { $unreadable += $f.Name; continue }
        if (-not $d -or -not $d.PSObject.Properties['report'] -or -not $d.report) { $noReport += $f.Name; continue }
        $conflicts += @(Add-AvbDocumentInvocations -Doc $d -DocName $f.Name -Selected $sel)
    }
    if ($conflicts.Count) { Write-Error "Results documents contradict each other for selected logs (no JUnit written): $($conflicts -join '; ')"; exit 1 }
    Write-Host ("[INFO] Results documents in {0}: {1} of {2} selected log(s) reported by a document{3}{4}" -f $ResultsDir, $invByJournal.Count, $sel.Count,
                $(if ($noReport.Count) { "; $($noReport.Count) document(s) without report section (before #592)" } else { '' }),
                $(if ($unreadable.Count) { "; unreadable: $($unreadable -join ', ')" } else { '' })) -ForegroundColor Cyan
    $textOnly = @($sel.Keys | Where-Object { -not $invByJournal.ContainsKey($_) } | ForEach-Object { [System.IO.Path]::GetFileName($sel[$_]) } | Sort-Object)
    if ($textOnly.Count) { Write-Host "[LEGACY_TEXT] No results document reports these logs: their testcases are read from log text, which cannot see execution errors: $($textOnly -join ', ')" -ForegroundColor Yellow }
} else {
    Write-Host "[LEGACY_TEXT] No results document: testcases are read from log text, a compatibility input for unmigrated producers. Execution errors (timeouts, crashes, missing planned results) are not visible in this view." -ForegroundColor Yellow
}

# ------------------------------------------------------------------
# Parse all target logs
# ------------------------------------------------------------------
Write-Host "[INFO] Parsing $($targetLogs.Count) test logs..." -ForegroundColor Cyan

$suites    = [System.Collections.Generic.List[hashtable]]::new()
$totalPass = 0; $totalFail = 0; $totalSkip = 0

$allSuites = @(foreach ($log in $targetLogs) {
    $suite = $null
    if (($resultsDoc -or $ResultsDir) -and $log.Name -match '^(.+)\.exe_(\d{8}_\d{6})\.log$') {
        $stem = $Matches[1]; $journalName = "$stem.journal_$($Matches[2]).jsonl"
        if ($invByJournal.ContainsKey($journalName)) {
            $lines = @(Get-Content -LiteralPath $log.FullName -ErrorAction SilentlyContinue)
            $suite = New-AvbReportSuite -Name (Get-AvbReportSuiteName -Stem $stem -Invocation $invByJournal[$journalName]) -LogFile $log.Name -Lines $lines -Invocation $invByJournal[$journalName] `
                         -RunTime ([Math]::Max(0, (($log.LastWriteTime) - ($log.CreationTime)).TotalSeconds))
            $suite.ResultsDocument = $docByJournal[$journalName]
        }
    }
    if (-not $suite) {
        $suite = Parse-TestLog -LogFile $log
        if ($suite) {
            # Log text: the runner's own record line (gate, coverage gap, check), or the output of a program without report.
            $rec = $recordByLog[$log.FullName]; if (-not $rec) { $rec = $recordByLog[[string]$log] }
            $suite.Model = if (($resultsDoc -and -not ($rec -and $rec.executed)) -or ($ResultsDir -and $rec -and -not $rec.executed)) { 'RUNNER_RECORD' } else { 'LEGACY_TEXT' }
        }
    }
    if ($suite) { $suite }
})
foreach ($i in $extraInvocations) {
    $allSuites += New-AvbReportSuite -Name ([string]$i.Entry) -LogFile ([System.IO.Path]::GetFileName([string]$i.Journal)) -Lines @() -Invocation $i -RunTime 0
}

foreach ($suite in $allSuites) {
    if ($suite) {
        $suites.Add($suite)
        $totalPass += $suite.Passed
        $totalFail += $suite.Failed
        $totalSkip += $suite.Skipped
        if ($ShowDetails) {
            # Use actual case counts (not summary-line counts, which fail for TC-* style logs)
            $tcTotal = $suite.TestCases.Count
            $tcPass  = @($suite.TestCases | Where-Object { -not $_.Failed -and -not $_.Skipped -and -not $_.Error }).Count
            $tcFail  = @($suite.TestCases | Where-Object { $_.Failed -or $_.Error }).Count
            $st  = if ($tcFail -gt 0) { "[FAIL]" } else { "[PASS]" }
            $clr = if ($tcFail -gt 0) { "Red" } else { "Green" }
            Write-Host "  $st $($suite.Name): $tcPass/$tcTotal passed  [$tcTotal cases]" -ForegroundColor $clr
        }
    }
}

$totalRun = $totalPass + $totalFail

# ------------------------------------------------------------------
# Build JUnit XML
# ------------------------------------------------------------------
$sb = [System.Text.StringBuilder]::new()
[void]$sb.AppendLine('<?xml version="1.0" encoding="UTF-8"?>')
[void]$sb.AppendLine("<!-- Generated: $timestamp -->")
[void]$sb.AppendLine("<!-- Machine: $machineName | Run date: $RunDate | OS: $osVersion -->")
[void]$sb.AppendLine("<!-- NOTE: Tests require Intel NIC hardware and installed driver -->")
[void]$sb.AppendLine($(if ($resultsDoc) { '<!-- Source: results document (canonical report, avb-test-report/1); record lines of the runner as log text -->' } else { '<!-- Source: LEGACY_TEXT - log text only, no results document: execution errors are not visible -->' }))

# Traceability source of truth lives in the test files themselves.
# Each test file prints "Verifies: #N" / "Implements: #N" lines which are
# captured in the log and parsed by Get-TraceabilityFromLines (above).
# No external mapping file is used or needed.
$ghBase = 'https://github.com/zarfld/IntelAvbFilter/issues/'

# Compute accurate root-level totals from parsed test cases (summary-line counts
# are unreliable when logs use TC-* style markers without a 'Total:' summary line)
$total   = ($suites | ForEach-Object { $_.TestCases.Count } | Measure-Object -Sum).Sum
$fail    = ($suites | ForEach-Object { @($_.TestCases | Where-Object { $_.Failed  }).Count } | Measure-Object -Sum).Sum
$skipped = ($suites | ForEach-Object { @($_.TestCases | Where-Object { $_.Skipped }).Count } | Measure-Object -Sum).Sum
# Execution errors (results document only): never failures, never passes (#592 D1).
$errors  = ($suites | ForEach-Object { @($_.TestCases | Where-Object { $_.Error }).Count } | Measure-Object -Sum).Sum
if ($null -eq $total) { $total = 0 }; if ($null -eq $fail) { $fail = 0 }; if ($null -eq $skipped) { $skipped = 0 }; if ($null -eq $errors) { $errors = 0 }
[void]$sb.AppendLine('<testsuites name="IntelAvbFilter Hardware Tests ' + $RunDate + '" tests="' + $total + '" failures="' + $fail + '" errors="' + $errors + '" skipped="' + $skipped + '" time="0">')

foreach ($suite in $suites) {
    $tcCount = $suite.TestCases.Count
    $tcFail  = @($suite.TestCases | Where-Object { $_.Failed }).Count
    $tcSkip  = @($suite.TestCases | Where-Object { $_.Skipped }).Count
    $tcErr   = @($suite.TestCases | Where-Object { $_.Error }).Count
    $rt      = [Math]::Round($suite.RunTime, 2)
    $sn      = EscapeXml $suite.Name

    [void]$sb.AppendLine('  <testsuite name="' + $sn + '" tests="' + $tcCount + '" failures="' + $tcFail + '" skipped="' + $tcSkip + '" errors="' + $tcErr + '" time="' + $rt + '" hostname="' + $machineName + '">')
    [void]$sb.AppendLine('    <properties>')
    [void]$sb.AppendLine('      <property name="log_file" value="' + (EscapeXml $suite.LogFile) + '"/>')
    # Where the testcases come from: the canonical report's model (avb-test-record/1, LEGACY_TEXT), RUNNER_RECORD (the
    # runner's own record line) or LEGACY_TEXT without a results document.
    if ($suite.Model) { [void]$sb.AppendLine('      <property name="reportModel" value="' + (EscapeXml $suite.Model) + '"/>') }
    if ($suite.ResultsDocument) { [void]$sb.AppendLine('      <property name="resultsDocument" value="' + (EscapeXml $suite.ResultsDocument) + '"/>') }
    [void]$sb.AppendLine('      <property name="run_date" value="' + $RunDate + '"/>')
    if ($Configuration) { [void]$sb.AppendLine('      <property name="configuration" value="' + (EscapeXml $Configuration) + '"/>') }
    if ($SuiteName)     { [void]$sb.AppendLine('      <property name="suite" value="' + (EscapeXml $SuiteName) + '"/>') }
    [void]$sb.AppendLine('      <property name="verification" value="' + $(if ($OptionalVerification) { 'optional' } else { 'mandatory' }) + '"/>')
    if ($RunIdentity) { foreach ($k in @($RunIdentity.Keys)) { [void]$sb.AppendLine('      <property name="' + (EscapeXml ([string]$k)) + '" value="' + (EscapeXml ([string]$RunIdentity[$k])) + '"/>') } }
    if ($suite.ContainsKey('Observed') -and $suite.Observed) { foreach ($k in @($suite.Observed.Keys)) { [void]$sb.AppendLine('      <property name="' + (EscapeXml ([string]$k)) + '" value="' + (EscapeXml ([string]$suite.Observed[$k])) + '"/>') } }
    foreach ($n in $suite.VerifiesNums) {
        [void]$sb.AppendLine('      <property name="verifies" value="' + $ghBase + $n + '"/>')
    }
    foreach ($n in $suite.ImplementsNums) {
        [void]$sb.AppendLine('      <property name="implements" value="' + $ghBase + $n + '"/>')
    }
    [void]$sb.AppendLine('    </properties>')

    foreach ($tc in $suite.TestCases) {
        $cn = EscapeXml $tc.Name
        $cl = EscapeXml $suite.Name
        # Inherit requirement/test issue refs from the suite's parsed Verifies:/Implements: log lines.
        # The test file is the SSOT — no external mapping file.
        $hasProps = ($suite.VerifiesNums.Count -gt 0) -or ($suite.ImplementsNums.Count -gt 0)
        $open = '    <testcase name="' + $cn + '" classname="' + $cl + '" time="0"'

        # Labelled skips (SKIP_UNSUPPORTED / SKIP_NOT_IMPLEMENTED / optional INCONCLUSIVE) keep
        # their exact verdict + evidence text; plain SKIP stays a bare <skipped/>.
        $skipEl = if ($tc.Skipped -and $tc.FailMsg) { '<skipped message="' + (EscapeXml $tc.FailMsg) + '"/>' } else { '<skipped/>' }
        $failTy = if ($tc.ContainsKey('Verdict') -and $tc.Verdict) { ' type="' + (EscapeXml $tc.Verdict) + '"' } else { '' }
        # The canonical report's testcase properties (#592 F8 finding 3): every non-empty one, as ConvertTo-AvbJUnitXml
        # writes them.  Without Verifies/Implements lines they follow the result element, so <testcase ...><failure stays
        # adjacent for the existing readers; with them they join that properties block.
        $repProps = @(if ($tc.ContainsKey('Props') -and $null -ne $tc.Props) {
            foreach ($k in @($tc.Props.Keys)) {
                $v = $tc.Props[$k]; $sv = if ($v -is [System.Array]) { @($v) -join '; ' } else { [string]$v }
                if ($sv -ne '') { '<property name="' + (EscapeXml ([string]$k)) + '" value="' + (EscapeXml $sv) + '"/>' }
            } })
        $rp = if ($repProps.Count) { '<properties>' + (-join $repProps) + '</properties>' } else { '' }

        if (-not $hasProps) {
            if ($tc.Skipped) {
                [void]$sb.AppendLine($open + '>' + $skipEl + $rp + '</testcase>')
            } elseif ($tc.Error) {
                $msg = EscapeXml $tc.FailMsg
                [void]$sb.AppendLine($open + '><error' + $failTy + ' message="' + $msg + '">' + $msg + '</error>' + $rp + '</testcase>')
            } elseif ($tc.Failed) {
                $msg = EscapeXml $tc.FailMsg
                [void]$sb.AppendLine($open + '><failure' + $failTy + ' message="' + $msg + '">' + $msg + '</failure>' + $rp + '</testcase>')
            } elseif ($rp) {
                [void]$sb.AppendLine($open + '>' + $rp + '</testcase>')
            } else {
                [void]$sb.AppendLine($open + '/>')
            }
        } else {
            [void]$sb.AppendLine($open + '>')
            [void]$sb.AppendLine('      <properties>')
            foreach ($n in $suite.VerifiesNums)   { [void]$sb.AppendLine('        <property name="verifies"   value="' + $ghBase + $n + '"/>') }
            foreach ($n in $suite.ImplementsNums) { [void]$sb.AppendLine('        <property name="implements" value="' + $ghBase + $n + '"/>') }
            foreach ($x in $repProps)             { [void]$sb.AppendLine('        ' + $x) }
            [void]$sb.AppendLine('      </properties>')
            if ($tc.Skipped) {
                [void]$sb.AppendLine('      ' + $skipEl)
            } elseif ($tc.Error) {
                $msg = EscapeXml $tc.FailMsg
                [void]$sb.AppendLine('      <error' + $failTy + ' message="' + $msg + '">' + $msg + '</error>')
            } elseif ($tc.Failed) {
                $msg = EscapeXml $tc.FailMsg
                [void]$sb.AppendLine('      <failure' + $failTy + ' message="' + $msg + '">' + $msg + '</failure>')
            }
            [void]$sb.AppendLine('    </testcase>')
        }
    }
    [void]$sb.AppendLine('  </testsuite>')
}
[void]$sb.AppendLine('</testsuites>')

# ------------------------------------------------------------------
# Write output files
# ------------------------------------------------------------------

$outPath = if ($OutputFile) {
    $OutputFile
} else {
    if (-not (Test-Path $evidenceDir)) { New-Item -ItemType Directory -Path $evidenceDir -Force | Out-Null }
    Join-Path $evidenceDir "hardware-results-${RunDate}.xml"
}

$outDir = Split-Path $outPath -Parent
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
$sb.ToString() | Set-Content -Path $outPath -Encoding UTF8

# Shared evidence-dir writes: hardware-results-latest.xml + traceability MD.
# Skipped when running in isolated/sentinel mode (-OutputFile supplied without -ForceEvidenceDir)
# to prevent behavioral test runs from corrupting production HIL evidence.
if ($writeEvidenceDir) {
    if (-not (Test-Path $evidenceDir)) { New-Item -ItemType Directory -Path $evidenceDir -Force | Out-Null }
    $latestPath = Join-Path $evidenceDir "hardware-results-latest.xml"
    Copy-Item $outPath $latestPath -Force
} else {
    $latestPath = $outPath   # point to isolated file for summary line
}

# ------------------------------------------------------------------
# Generate Markdown traceability summary
# Requirement-centric: one row per (requirement × test-suite) pair.
# PASS / FAIL / SKIP are explicit — skipped is never assumed pass or fail.
# Source of truth: Verifies:/Implements: lines printed by each test file.
# ------------------------------------------------------------------

$reqMap = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[hashtable]]]::new()
foreach ($suite in $suites) {
    # Matrix tallies: FAIL = genuine failure classes only; SKIP = everything that is neither a
    # pass nor a failure, which includes SKIP_NOT_IMPLEMENTED and INCONCLUSIVE (whatever JUnit
    # class INCONCLUSIVE got), so no reader can mistake them for a pure pass.
    $tcPass = @($suite.TestCases | Where-Object { -not $_.Failed -and -not $_.Skipped -and -not $_.Error }).Count
    $tcFail = @($suite.TestCases | Where-Object { $_.Failed -and $_.Verdict -ne 'INCONCLUSIVE' }).Count
    $tcSkip = @($suite.TestCases | Where-Object { $_.Skipped -or $_.Verdict -eq 'INCONCLUSIVE' }).Count
    # Exact-verdict subsets of SKIP.
    $tcNimpl = @($suite.TestCases | Where-Object { $_.Verdict -eq 'SKIP_NOT_IMPLEMENTED' }).Count
    $tcIncon = @($suite.TestCases | Where-Object { $_.Verdict -eq 'INCONCLUSIVE' }).Count
    # Execution errors (results document): neither pass nor functional failure, and never verified (#592 D1).
    $tcErr = @($suite.TestCases | Where-Object { $_.Error }).Count
    foreach ($n in $suite.VerifiesNums) {
        if (-not $reqMap.ContainsKey($n)) {
            $reqMap[$n] = [System.Collections.Generic.List[hashtable]]::new()
        }
        $reqMap[$n].Add(@{ Suite = $suite.Name; Implements = ($suite.ImplementsNums -join ', '); Pass = $tcPass; Fail = $tcFail; Skip = $tcSkip; NotImpl = $tcNimpl; Inconcl = $tcIncon; Err = $tcErr })
    }
}

$mdLines = [System.Collections.Generic.List[string]]::new()
$mdLines.Add("## Test Traceability Matrix - $RunDate")
$mdLines.Add("")
$mdLines.Add('> **Source of truth**: `Verifies: #N` / `Implements: #N` statements printed by each test file.')
$mdLines.Add('> SKIP is shown explicitly - skipped test cases are never assumed to pass or fail.')
$mdLines.Add('> FAIL = genuine failures. SKIP = neither pass nor failure, and includes NOT_IMPL and INCONCL. NOT_IMPL (SKIP_NOT_IMPLEMENTED)')
$mdLines.Add('> marks required work that is missing: the requirement is **incomplete**, not verified. INCONCL (INCONCLUSIVE) means the')
$mdLines.Add('> evidence was insufficient (a JUnit failure when mandatory); it is likewise not verified. ERROR (results document only) counts')
$mdLines.Add('> execution errors - a timeout, a crash, an interruption, a planned case without a result, a test not started - that are')
$mdLines.Add('> neither a pass nor a functional failure; a requirement with an ERROR is **not verified**, whatever its passes.')
$mdLines.Add("> A requirement may be covered by multiple test suites; each suite appears as a separate row.")
$mdLines.Add("")

if ($reqMap.Count -gt 0) {
    $mdLines.Add("| Requirement | Test Suite | Test Issue | :white_check_mark: PASS | :x: FAIL | :next_track_button: SKIP | NOT_IMPL | INCONCL | ERROR |")
    $mdLines.Add("|-------------|------------|:----------:|:-----------------------:|:--------:|:------------------------:|:--------:|:-------:|:-----:|")
    foreach ($reqNum in ($reqMap.Keys | Sort-Object { [int]$_ })) {
        $reqLink = "[#$reqNum]($ghBase$reqNum)"
        foreach ($entry in $reqMap[$reqNum]) {
            $implLinks = if ($entry.Implements) {
                ($entry.Implements -split ',\s*' | ForEach-Object { "[#$_]($ghBase$_)" }) -join ' '
            } else { '—' }
            $mdLines.Add("| $reqLink | $($entry.Suite) | $implLinks | $($entry.Pass) | $($entry.Fail) | $($entry.Skip) | $($entry.NotImpl) | $($entry.Inconcl) | $($entry.Err) |")
        }
    }
} else {
    $mdLines.Add('*No `Verifies: #N` lines found in any test log.*')
    $mdLines.Add("")
    $mdLines.Add('Add `printf("  Verifies: #N (REQ-...)")` to your test `main()` to enable this table.')
}

$unlinked = @($suites | Where-Object { $_.VerifiesNums.Count -eq 0 })
if ($unlinked.Count -gt 0) {
    $mdLines.Add("")
    $mdLines.Add("### Test Suites Without Requirement Links")
    $mdLines.Add("")
    $mdLines.Add('These logs contain no `Verifies: #N` lines and are **not** in the matrix above:')
    $mdLines.Add("")
    $mdLines.Add("| Test Suite | :white_check_mark: PASS | :x: FAIL | :next_track_button: SKIP | NOT_IMPL | INCONCL | ERROR |")
    $mdLines.Add("|------------|:-----------------------:|:--------:|:------------------------:|:--------:|:-------:|:-----:|")
    foreach ($suite in $unlinked) {
        $p = @($suite.TestCases | Where-Object { -not $_.Failed -and -not $_.Skipped -and -not $_.Error }).Count
        $f = @($suite.TestCases | Where-Object { $_.Failed -and $_.Verdict -ne 'INCONCLUSIVE' }).Count
        $s = @($suite.TestCases | Where-Object { $_.Skipped -or $_.Verdict -eq 'INCONCLUSIVE' }).Count
        $ni =@($suite.TestCases | Where-Object { $_.Verdict -eq 'SKIP_NOT_IMPLEMENTED' }).Count
        $ic = @($suite.TestCases | Where-Object { $_.Verdict -eq 'INCONCLUSIVE' }).Count
        $er = @($suite.TestCases | Where-Object { $_.Error }).Count
        $mdLines.Add("| $($suite.Name) | $p | $f | $s | $ni | $ic | $er |")
    }
}

$mdLines.Add("")
$mdLines.Add("> Run date: $RunDate | Machine: $machineName | Generated by ``Convert-Logs-To-JUnit.ps1``.")

if ($writeEvidenceDir) {
    if (-not (Test-Path $evidenceDir)) { New-Item -ItemType Directory -Path $evidenceDir -Force | Out-Null }
    $mdOut    = Join-Path $evidenceDir "traceability-summary-${RunDate}.md"
    $mdLatest = Join-Path $evidenceDir "traceability-summary-latest.md"
    $mdLines -join "`n" | Set-Content -Path $mdOut    -Encoding UTF8
    Copy-Item $mdOut $mdLatest -Force
    # Also write alongside the JUnit XML when the output dir differs from evidence dir
    $junitDir = Split-Path $outPath -Parent
    if ($junitDir -ne $evidenceDir) {
        $mdLines -join "`n" | Set-Content -Path (Join-Path $junitDir "traceability-summary-${RunDate}.md") -Encoding UTF8
    }
    Write-Host "[OK] Latest XML:      $latestPath" -ForegroundColor Green
    Write-Host "[OK] Traceability MD: $mdLatest" -ForegroundColor Green
} else {
    # Isolated run: write the traceability MD next to the JUnit only
    $junitDir = Split-Path $outPath -Parent
    $mdNear   = Join-Path $junitDir "traceability-summary-${RunDate}.md"
    $mdLines -join "`n" | Set-Content -Path $mdNear -Encoding UTF8
    Write-Host "[OK] Isolated JUnit:  $outPath" -ForegroundColor Green
    Write-Host "[NOTE] Evidence-dir writes skipped (isolated/sentinel run)" -ForegroundColor Yellow
}

Write-Host "[OK] JUnit XML:       $outPath" -ForegroundColor Green
# Every execution error by name (results document only): a timeout or a missing result is never only a number.
foreach ($suite in $suites) { foreach ($tc in @($suite.TestCases | Where-Object { $_.Error })) { Write-Host "[ERROR] $($suite.Name)/$($tc.Name): $($tc.FailMsg)" -ForegroundColor Red } }
$passed = $total - $fail - $errors - $skipped
Write-Host "[OK] Summary:   $($suites.Count) test suites | $total tests | $passed passed | $fail failed | $errors errors | $skipped skipped" -ForegroundColor Cyan
$nimplTotal = ($suites | ForEach-Object { @($_.TestCases | Where-Object { $_.Verdict -eq 'SKIP_NOT_IMPLEMENTED' }).Count } | Measure-Object -Sum).Sum
$inconTotal = ($suites | ForEach-Object { @($_.TestCases | Where-Object { $_.Verdict -eq 'INCONCLUSIVE' }).Count } | Measure-Object -Sum).Sum
if ($nimplTotal -gt 0 -or $inconTotal -gt 0) {
    Write-Host "[NOT VERIFIED] $nimplTotal SKIP_NOT_IMPLEMENTED (incomplete) | $inconTotal INCONCLUSIVE (insufficient evidence) - counted inside the skipped/failed totals above" -ForegroundColor Yellow
}

exit $(if ($fail -gt 0 -or $errors -gt 0) { 1 } else { 0 })
