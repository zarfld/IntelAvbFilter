# test_debuglevel_reload_lifecycle.ps1
# TEST-DBGLVL-LC-*: driver-reload lifecycle of tests/integration/registry_diag/Test-DebugLevelVerbosity.ps1 (#486; #247, #95).
#
# Contract under test (offline; every system access of the reload case goes through the script's $Sys adapter, which this
# test replaces by a scripted fake - no registry write, no netcfg, no installer, no DebugView):
#   - before any mutation the case establishes: elevation, the identity of the ACTIVE driver, a verified restoration
#     package for exactly that identity (a build package whose IntelAvbFilter.sys has the active SHA-256 and that holds
#     .inf/.sys/.man), the test package of the run configuration, and a started capture; a missing one is reported as
#     [BLOCKED] TC-... with the concrete precondition, and NOTHING is changed (no DebugLevel write, no uninstall);
#   - the reload is the canonical unattended deployment (Install-Driver.ps1 -NonInteractive -Reinstall -PackageDir
#     -ExpectedSysSha256): its outcome (DEPLOYED / FAILED / NEEDS_OPERATOR) and the netcfg steps it recorded decide;
#     a failed reload is a functional [FAIL] TC-... with that diagnosis, never a SKIP;
#   - cleanup always runs: the original DebugLevel (value or absence) is restored, the restoration package is deployed
#     again (not after NEEDS_OPERATOR: netcfg may still hold the INetCfg lock), and the ACTIVE identity afterwards is
#     compared with the one found; the outcome is a separate cleanup report ([POST] ... restoration verified |
#     [CLEANUP:FAILED] TC-... | [CLEANUP:NOT_VERIFIED] TC-...) that never changes the functional verdict;
#   - exit code contract of a test program: 1 when a testcase FAILED, is BLOCKED or INCONCLUSIVE, 2 when nothing passed
#     and something was skipped (SKIP_ONLY), else 0.
#   - DebugView of the run (#486): with the run capture handed over by the wrapper (AVB_DBGVIEW_LOG) the reload case
#     starts no capture of its own; it delimits its section of the run log with BEGIN/END markers carrying a nonce and
#     evaluates the driver output of that section only.  Markers not found never block the reload: the case is executed,
#     the bytes appended during it are saved, the unattributed section is named, and the verdict is [INCONCLUSIVE].
#     TC-001 reads -DbgViewLogFile, else the run capture, never the newest log of an earlier run.
#   - reading a growing run log with the library (019): every read state before END - empty file, exactly one line,
#     BEGIN without END - is evaluated without throwing under StrictMode, and the marker probe
#     (tests/integration/dbgview/Test-DbgViewMarkerProbe.ps1) keeps polling until END arrives; it passes only with BEGIN,
#     its payload line and END of the same nonce in this order.
# The functions are extracted by syntax tree from the real script and run in this process against the fake; the marker
# library tools/lib/DbgViewSection.ps1 is loaded as the script loads it.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$Target    = Join-Path $RepoRoot 'tests\integration\registry_diag\Test-DebugLevelVerbosity.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-DBGLVL-LC: Test-DebugLevelVerbosity.ps1 reload lifecycle" -ForegroundColor Cyan
Write-Host "  target: $Target"

# ---- load the script's functions and constants (never its main body) ------------------------------------------------
# The script is started by powershell.exe (Windows PowerShell 5.1), which reads a file without byte order mark in the
# ANSI code page: it must parse there (2026-12-09: the former version had 4 parse errors - UTF-8 em dashes read as
# cp1252 contain U+201D, a string delimiter - so it never ran under the runners).
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Target, [ref]$null, [ref]$parseErrors)
$parseErrors = @($parseErrors)
$missing = @()
if ($parseErrors.Count -eq 0) {
    foreach ($f in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
        . ([scriptblock]::Create($f.Extent.Text))
    }
    # The libraries exactly as the script loads them: its top-level dot-source statements (with $repoRoot = this
    # repository), so the real-adapter case 017 proves the script's own loading, not one this test supplies.  Loaded
    # before the constants: the script reads its test parameters through the shared registry reader (#486 AC-16, G0b).
    $repoRoot = $RepoRoot
    foreach ($s in @($ast.EndBlock.Statements)) {
        if ($s -is [System.Management.Automation.Language.PipelineAst] -and @($s.PipelineElements).Count -eq 1 -and
            $s.PipelineElements[0] -is [System.Management.Automation.Language.CommandAst] -and
            $s.PipelineElements[0].InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot) {
            . ([scriptblock]::Create($s.Extent.Text))
        }
    }
    foreach ($s in @($ast.EndBlock.Statements)) {
        if ($s -is [System.Management.Automation.Language.AssignmentStatementAst] -and $s.Left.Extent.Text -match '^\$(DL_[A-Z]+|SENTINEL_PATTERN|DL_INFO_PATTERN|DEBUG_REG_KEY|DEBUG_REG_VALUE|TEST_PARAMETERS|DEPLOY_TIMEOUT_SECONDS|MARKER_WAIT_SECONDS|CAPTURE_START_MS|SETTLE_SECONDS)$') {
            . ([scriptblock]::Create($s.Extent.Text))
        }
    }
    $required = 'Invoke-VerbReloadCase', 'Get-VerbExitCode', 'Test-VerbTC001'
    $missing = @($required | Where-Object { -not (Get-Command $_ -CommandType Function -ErrorAction SilentlyContinue) })
}

# ---- the fake system ---------------------------------------------------------------------------------------------
# Files: a virtual file system path -> SHA-256 (any value; presence is what TestPath sees).  Packages under the fake
# repository root $FakeRoot (a path that does not exist).  Deploy results are taken from a queue; a DEPLOYED result makes its package the active driver,
# a FAILED result whose netcfg-uninstall step succeeded leaves no active driver.
$FakeRoot = Join-Path $env:TEMP ('avb_dbglvl_fake_repo_{0}' -f (Get-Random))   # never created: the fake answers every path query
function New-Pkg([hashtable]$Files, [string]$Cfg, [string]$Sha) {
    $d = "$FakeRoot\build\x64\$Cfg\IntelAvbFilter\IntelAvbFilter"
    $Files["$d\IntelAvbFilter.inf"] = 'inf'; $Files["$d\IntelAvbFilter.sys"] = $Sha; $Files["$d\IntelAvbFilter.man"] = 'man'
    return $d
}
function New-FakeSys {
    param([string]$Active, [hashtable]$Files, [object[]]$DeployQueue = @(), [object[]]$NetcfgQueue = @(), $Level = 5, [bool]$Elevated = $true,
          [bool]$CaptureOk = $true, [string[]]$LogLines = @(), [bool]$MarkersCaptured = $true, [string[]]$DeployLines = @())
    # The log is one list: the lines already there, a marker line per captured marker, the driver lines of a DEPLOYED
    # test package (the reload).  Offsets are character counts of the lines before (the fake log has no line ends).
    $log = [System.Collections.Generic.List[string]]::new(); foreach ($l in $LogLines) { $log.Add($l) }
    $st = @{ Calls = [System.Collections.Generic.List[string]]::new(); Active = $Active; Files = $Files; Level = $Level
             Deploy = [System.Collections.Generic.Queue[object]]::new(); Netcfg = [System.Collections.Generic.Queue[object]]::new(); LogLines = $log }
    # The repository files every variant of the script may require: installer, DebugView start/stop scripts, repository INF.
    foreach ($p in "$FakeRoot\tools\setup\Install-Driver.ps1", "$FakeRoot\.github\skills\DbgView\Start-DbgViewCapture.ps1", "$FakeRoot\.github\skills\DbgView\Stop-DbgViewCapture.ps1", "$FakeRoot\IntelAvbFilter.inf") {
        if (-not $st.Files.ContainsKey($p)) { $st.Files[$p] = 'file' }
    }
    foreach ($d in $DeployQueue) { $st.Deploy.Enqueue($d) }
    foreach ($n in $NetcfgQueue) { $st.Netcfg.Enqueue($n) }
    $sys = @{
        State        = $st
        IsElevated   = { $Elevated }.GetNewClosure()
        GetLevel     = { $st.Calls.Add('GETLEVEL'); return $st.Level }.GetNewClosure()
        SetLevel     = { param([int]$L) $st.Calls.Add("SETLEVEL $L"); $st.Level = $L }.GetNewClosure()
        RemoveLevel  = { $st.Calls.Add('REMOVELEVEL'); $st.Level = $null }.GetNewClosure()
        TestPath     = { param([string]$P) return $st.Files.ContainsKey($P) }.GetNewClosure()
        FileSha256   = { param([string]$P) if ($st.Files.ContainsKey($P)) { return [string]$st.Files[$P] } return $null }.GetNewClosure()
        ActiveDriver = { $st.Calls.Add('IDENTITY'); if ($st.Active) { return @{ Ok = $true; Sha256 = $st.Active; Detail = "active $($st.Active)" } } return @{ Ok = $false; Sha256 = $null; Detail = 'running module not found (IntelAvbFilter.sys not loaded)' } }.GetNewClosure()
        Deploy       = { param([string]$Dir, [string]$Sha, [string]$Label)
                         $st.Calls.Add("DEPLOY $Dir $Sha")
                         $r = if ($st.Deploy.Count -gt 0) { $st.Deploy.Dequeue() } else { @{ ExitCode = 1; Outcome = 'FAILED'; Reason = 'fake: no scripted result'; Steps = @() } }
                         if ($r.Outcome -eq 'DEPLOYED') { $st.Active = $Sha; if ($Label -eq 'test') { foreach ($l in $DeployLines) { $st.LogLines.Add($l) } } }
                         elseif (@($r.Steps | Where-Object { $_.step -eq 'netcfg-uninstall' -and $_.ok }).Count -gt 0) { $st.Active = $null }
                         return $r }.GetNewClosure()
        Netcfg       = { param([string[]]$A)
                         $st.Calls.Add("NETCFG $($A -join ' ')")
                         $r = if ($st.Netcfg.Count -gt 0) { $st.Netcfg.Dequeue() } else { @{ ExitCode = 0; Output = '' } }
                         if ($A[0] -eq '-u' -and $r.ExitCode -eq 0) { $st.Active = $null }
                         return $r }.GetNewClosure()
        StartCapture = { param([string]$Stem) $st.Calls.Add("CAPTURE-START $Stem"); if ($CaptureOk) { return @{ Ok = $true; Handle = 4242; Log = "R:\logs\${Stem}.log"; Error = '' } } return @{ Ok = $false; Handle = $null; Log = $null; Error = 'fake: Dbgview.exe not found' } }.GetNewClosure()
        StopCapture  = { param($Handle) $st.Calls.Add("CAPTURE-STOP $Handle") }.GetNewClosure()
        ReadLog      = { param([string]$P) return @($st.LogLines) }.GetNewClosure()
        EmitMarker   = { param([string]$T) $st.Calls.Add("MARKER $T"); if ($MarkersCaptured) { $st.LogLines.Add(("{0}`t0.0`t[4711] {1}" -f ($st.LogLines.Count + 1), $T)) } }.GetNewClosure()
        LogLength    = { param([string]$P) $n = 0; foreach ($l in $st.LogLines) { $n += $l.Length }; return [long]$n }.GetNewClosure()
        SaveRange    = { param([string]$P, [long]$From, [string]$Dest)
                         $st.Calls.Add("SAVE $P $From $Dest")
                         $at = 0; $kept = @(foreach ($l in $st.LogLines) { if ($at -ge $From) { $l }; $at += $l.Length })
                         return @{ Ok = $true; Bytes = [long]($at - $From); From = $From; Lines = $kept; Error = '' } }.GetNewClosure()   # shape of Save-AvbDbgLogRange
        Sleep        = { param([int]$S) }
    }
    return $sys
}
function Step([string]$Name, [bool]$Ok, [string]$Detail = '') { return [ordered]@{ step = $Name; ok = $Ok; detail = $Detail } }
$deployed  = @{ ExitCode = 0; Outcome = 'DEPLOYED'; Reason = 'service RUNNING, filter bound, installed .sys = expected'; Steps = @((Step 'netcfg-uninstall' $true 'rc=0'), (Step 'netcfg-install' $true 'rc=0')) }
$installKo = @{ ExitCode = 1; Outcome = 'FAILED'; Reason = 'netcfg -l returned rc -2147467259 (0x80004005)'; Steps = @((Step 'netcfg-uninstall' $true 'rc=0'), (Step 'netcfg-install' $false 'rc=-2147467259')) }
$restoreKo = @{ ExitCode = 1; Outcome = 'FAILED'; Reason = 'netcfg -l returned rc 1'; Steps = @((Step 'netcfg-install' $false 'rc=1')) }
$operator  = @{ ExitCode = 3; Outcome = 'NEEDS_OPERATOR'; Reason = 'netcfg -u did not finish in 180s (left running; #328 hang signature)'; Steps = @((Step 'netcfg-uninstall' $false 'completed=False')) }
$loudLog   = @('1	0.0	IntelAvbFilter: DebugLevel loaded from registry: 8 (path: \Registry\Machine\...)', '2	0.1	IntelAvbFilter: AvbIsSupportedIntelController: Checking adapter: VID=0x8086')

# One reload case against a fake: output lines, the fake's state and the returned record.
function Invoke-Case($Sys, [string]$Cfg = 'Debug', [string]$RunLog = '') {
    $script:PassCount = 0; $script:FailCount = 0; $script:SkipCount = 0; $script:InconclusiveCount = 0
    $rec = $null
    $a = @{ Sys = $Sys; Id = 'TC-DEBUG-REG-VERB-002'; Level = 8; Expect = 'present'; RepoRoot = $FakeRoot; Configuration = $Cfg }
    if ($RunLog) { $a.RunCaptureLog = $RunLog }
    # -Width: a verdict line is one line however long (Out-String wraps at the console width otherwise).
    $out = & { try { $script:rec = Invoke-VerbReloadCase @a } catch { Write-Host "  [THREW] $($_.Exception.Message)" } } 6>&1 2>&1 | Out-String -Width 8192
    return @{ Out = $out; St = $Sys.State; Rec = $script:rec; Pass = $script:PassCount; Fail = $script:FailCount; Skip = $script:SkipCount; Inc = $script:InconclusiveCount }
}
function Show($r) { return ("calls [{0}]; level {1}; active {2}; output: {3}" -f ($r.St.Calls -join ' | '), $(if ($null -eq $r.St.Level) { '<absent>' } else { $r.St.Level }), $r.St.Active, (($r.Out -split "`r?`n" | Where-Object { $_ -match '\[(PASS|FAIL|BLOCKED|INCONCLUSIVE|SKIP|POST|CLEANUP:[A-Z_]+|THREW)\]' }) -join ' || ')) }
function CallIndex($r, [string]$Like) { for ($i = 0; $i -lt $r.St.Calls.Count; $i++) { if ($r.St.Calls[$i] -like $Like) { return $i } }; return -1 }
function Mutated($r) { return @($r.St.Calls | Where-Object { $_ -match '^(SETLEVEL|REMOVELEVEL|DEPLOY|NETCFG)' }).Count -gt 0 }

if ($parseErrors.Count -gt 0) {
    tc_fail 'TEST-DBGLVL-LC-000-script-parses-under-windows-powershell-and-has-reload-case' ("{0} parse error(s) under PowerShell {1}: {2}" -f $parseErrors.Count, $PSVersionTable.PSVersion,
        ((@($parseErrors) | Select-Object -First 3 | ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.Message)" }) -join '; '))
} elseif ($missing.Count -gt 0) {
    tc_fail 'TEST-DBGLVL-LC-000-script-parses-under-windows-powershell-and-has-reload-case' ("functions not found in {0}: {1}" -f $Target, ($missing -join ', '))
} else {
    tc_pass 'TEST-DBGLVL-LC-000-script-parses-under-windows-powershell-and-has-reload-case'

    # 001: the active driver matches no build package -> no verified restoration package -> nothing changed.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'; $null = New-Pkg $f 'Release' 'RRR'
    $r = Invoke-Case (New-FakeSys -Active 'AAA' -Files $f -DeployQueue @($deployed, $deployed) -NetcfgQueue @(@{ ExitCode = 0; Output = '' }, @{ ExitCode = 0; Output = '' }))
    tc_check 'TEST-DBGLVL-LC-001-no-verified-restoration-package-blocks-before-any-change' `
        ((-not (Mutated $r)) -and ($r.Out -match '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-002\b.*restor') -and $r.St.Active -eq 'AAA' -and $r.St.Level -eq 5) (Show $r)

    # 002: no active driver identity at all -> blocked, nothing changed.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active $null -Files $f -DeployQueue @($deployed))
    tc_check 'TEST-DBGLVL-LC-002-active-identity-not-established-blocks-before-any-change' `
        ((-not (Mutated $r)) -and ($r.Out -match '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-002\b.*(identity|active driver)')) (Show $r)

    # 003: the test package of the run configuration is incomplete (no .man) -> blocked, nothing changed.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'; $d = New-Pkg $f 'Release' 'RRR'; $f.Remove("$d\IntelAvbFilter.man")
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($deployed, $deployed)) 'Release'
    tc_check 'TEST-DBGLVL-LC-003-incomplete-test-package-blocks-before-any-change' `
        ((-not (Mutated $r)) -and ($r.Out -match '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-002\b.*(package|IntelAvbFilter\.man)')) (Show $r)

    # 004: the capture does not start -> blocked, nothing changed.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($deployed, $deployed) -CaptureOk $false)
    tc_check 'TEST-DBGLVL-LC-004-capture-not-started-blocks-before-any-change' `
        ((-not (Mutated $r)) -and ($r.Out -match '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-002\b.*captur')) (Show $r)

    # 005: not elevated -> blocked with the concrete precondition, nothing changed (never a SKIP).
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($deployed, $deployed) -Elevated $false)
    tc_check 'TEST-DBGLVL-LC-005-not-elevated-blocks-not-skips' `
        ((-not (Mutated $r)) -and ($r.Out -match '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-002\b.*(Administrator|elevat)') -and $r.Skip -eq 0 -and $r.Fail -ge 1) (Show $r)

    # 006: the installation fails AFTER a successful uninstall -> functional FAIL with the netcfg diagnosis; the restoration
    #      path runs (restoration package, found SHA), DebugLevel restored, active identity verified.
    $f = @{}; $dbg = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($installKo, $deployed) -Level 5)
    $deploys = @($r.St.Calls | Where-Object { $_ -like 'DEPLOY *' })
    tc_check 'TEST-DBGLVL-LC-006-install-failure-after-uninstall-runs-restoration-and-reports-it' `
        ($deploys.Count -eq 2 -and $deploys[1] -eq "DEPLOY $dbg DDD" -and $r.St.Active -eq 'DDD' -and $r.St.Level -eq 5 -and
         ($r.Out -match '(?m)^\s*\[FAIL\] TC-DEBUG-REG-VERB-002\b.*(netcfg|0x80004005)') -and
         ($r.Out -match '(?m)^\s*\[POST\] TC-DEBUG-REG-VERB-002\b.*restor.*verified') -and ($r.Out -notmatch '\[CLEANUP:(FAILED|NOT_VERIFIED)\]') -and
         ($r.Out -notmatch '(?m)^\s*\[SKIP\]')) (Show $r)

    # 007: the restoration fails too -> [CLEANUP:FAILED] with the identity found and the identity now; functional FAIL stays.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($installKo, $restoreKo) -Level 5)
    tc_check 'TEST-DBGLVL-LC-007-failed-restoration-is-cleanup-failed-separate-from-functional-verdict' `
        (($r.Out -match '(?m)^\s*\[CLEANUP:FAILED\] TC-DEBUG-REG-VERB-002\b.*DDD') -and ($r.Out -match '(?m)^\s*\[FAIL\] TC-DEBUG-REG-VERB-002\b') -and
         $r.St.Level -eq 5 -and $null -ne $r.Rec -and $r.Rec.Cleanup -eq 'FAILED' -and $r.Rec.Functional -eq 'FAIL') (Show $r)

    # 008: NEEDS_OPERATOR -> no second deployment (netcfg may hold the INetCfg lock); DebugLevel still restored; cleanup
    #      NOT_VERIFIED naming the operator condition.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($operator, $deployed) -Level 5)
    $deploys = @($r.St.Calls | Where-Object { $_ -like 'DEPLOY *' })
    tc_check 'TEST-DBGLVL-LC-008-needs-operator-no-second-deployment-cleanup-not-verified' `
        ($deploys.Count -eq 1 -and $r.St.Level -eq 5 -and ($r.Out -match '(?m)^\s*\[CLEANUP:NOT_VERIFIED\] TC-DEBUG-REG-VERB-002\b.*(operator|NEEDS_OPERATOR)') -and
         ($r.Out -match '(?m)^\s*\[FAIL\] TC-DEBUG-REG-VERB-002\b')) (Show $r)

    # 009: success path, original DebugLevel absent -> PASS; test package deployed, then the restoration package; the
    #      value is removed again; identity verified.  Test package (Release) differs from the active driver (Debug).
    $f = @{}; $dbg = New-Pkg $f 'Debug' 'DDD'; $rel = New-Pkg $f 'Release' 'RRR'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($deployed, $deployed) -Level $null -LogLines $loudLog) 'Release'
    $deploys = @($r.St.Calls | Where-Object { $_ -like 'DEPLOY *' })
    tc_check 'TEST-DBGLVL-LC-009-success-deploys-test-package-then-restores-found-package-and-absent-level' `
        ($deploys.Count -eq 2 -and $deploys[0] -eq "DEPLOY $rel RRR" -and $deploys[1] -eq "DEPLOY $dbg DDD" -and $r.St.Active -eq 'DDD' -and $null -eq $r.St.Level -and
         ($r.St.Calls -contains 'REMOVELEVEL') -and ($r.Out -match '(?m)^\s*\[PASS\] TC-DEBUG-REG-VERB-002\b') -and
         ($r.Out -match '(?m)^\s*\[POST\] TC-DEBUG-REG-VERB-002\b.*verified') -and $r.Rec.Functional -eq 'PASS' -and $r.Rec.Cleanup -eq 'VERIFIED') (Show $r)

    # 010: the capture is stopped on every path once it was started (here: failed reload).
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($installKo, $deployed))
    tc_check 'TEST-DBGLVL-LC-010-capture-stopped-on-failure-path' ((@($r.St.Calls | Where-Object { $_ -like 'CAPTURE-STOP *' }).Count -eq 1)) (Show $r)

    # 011: exit code contract.
    $codes = @((Get-VerbExitCode -Pass 0 -Fail 0 -Skip 2), (Get-VerbExitCode -Pass 0 -Fail 1 -Skip 0), (Get-VerbExitCode -Pass 1 -Fail 0 -Skip 1), (Get-VerbExitCode -Pass 2 -Fail 0 -Skip 0))
    tc_check 'TEST-DBGLVL-LC-011-exit-code-skip-only-is-2-failure-is-1' (($codes -join ',') -eq '2,1,0,0') ("got {0} (expected 2,1,0,0)" -f ($codes -join ','))

    # ---- DebugView of the run (#486) ----------------------------------------------------------------------------------
    $runLog = 'R:\logs\dbgview_Test-DebugLevelVerbosity.ps1_20261210_070000.log'
    # An earlier driver load in the same run capture, before the case: its sentinel 4 must not decide the case.
    $stale  = @('1	0.0	IntelAvbFilter: DebugLevel loaded from registry: 4 (path: \Registry\Machine\...)')

    # 012: run capture handed over, markers captured -> no own capture; BEGIN before the DebugLevel write, END after the
    #      reload and before the restoration; only the section between them is evaluated (the stale 4 before BEGIN is not).
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'; $f[$runLog] = 'log'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($deployed, $deployed) -Level 5 -LogLines $stale -DeployLines $loudLog) -RunLog $runLog
    $iBegin = CallIndex $r 'MARKER *BEGIN*TC-DEBUG-REG-VERB-002*'; $iEnd = CallIndex $r 'MARKER *END*TC-DEBUG-REG-VERB-002*'
    $iSet = CallIndex $r 'SETLEVEL 8'; $deploys = @(for ($i = 0; $i -lt $r.St.Calls.Count; $i++) { if ($r.St.Calls[$i] -like 'DEPLOY *') { $i } })
    tc_check 'TEST-DBGLVL-LC-012-run-capture-section-between-markers-decides-no-own-capture' `
        ((CallIndex $r 'CAPTURE-START *') -lt 0 -and $iBegin -ge 0 -and $iBegin -lt $iSet -and $deploys.Count -eq 2 -and $iEnd -gt $deploys[0] -and $iEnd -lt $deploys[1] -and
         ($r.Out -match '(?m)^\s*\[PASS\] TC-DEBUG-REG-VERB-002\b.*sentinel 8') -and $null -ne $r.Rec -and $r.Rec.Functional -eq 'PASS' -and $r.Rec.Section -eq 'ATTRIBUTED' -and
         ($r.Out -match '(?m)^\s*\[POST\] TC-DEBUG-REG-VERB-002\b.*verified')) (Show $r)

    # 013: run capture handed over, markers NOT captured (DebugView did not log this process's OutputDebugString) -> the
    #      reload is still executed and restored; the bytes appended since BEGIN are saved; the unattributed section is
    #      named; verdict INCONCLUSIVE (not PASS, not FAIL, not BLOCKED); the driver output in the saved bytes is reported
    #      separately as information.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'; $f[$runLog] = 'log'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($deployed, $deployed) -Level 5 -LogLines $stale -DeployLines $loudLog -MarkersCaptured $false) -RunLog $runLog
    $save = @($r.St.Calls | Where-Object { $_ -like 'SAVE *' })
    $deploys = @($r.St.Calls | Where-Object { $_ -like 'DEPLOY *' })
    tc_check 'TEST-DBGLVL-LC-013-markers-missing-executes-saves-section-and-is-inconclusive' `
        ($deploys.Count -eq 2 -and $save.Count -eq 1 -and $save[0] -like ("SAVE {0} {1} *" -f $runLog, $stale[0].Length) -and
         ($r.Out -match '(?m)^\s*\[INCONCLUSIVE\] TC-DEBUG-REG-VERB-002\b.*not attributed.*BEGIN.*END') -and
         ($r.Out -match '(?m)\[INFO\].*unattributed.*sentinel 8') -and ($r.Out -notmatch '(?m)^\s*\[(PASS|FAIL|BLOCKED)\] TC-DEBUG-REG-VERB-002\b') -and
         $null -ne $r.Rec -and $r.Rec.Functional -eq 'INCONCLUSIVE' -and $r.Rec.Section -eq 'NOT_ATTRIBUTED' -and $r.Inc -eq 1 -and
         ($r.Out -match '(?m)^\s*\[POST\] TC-DEBUG-REG-VERB-002\b.*verified')) (Show $r)

    # 014: run capture named but its log does not exist -> blocked before any change, no own capture started.
    $f = @{}; $null = New-Pkg $f 'Debug' 'DDD'
    $r = Invoke-Case (New-FakeSys -Active 'DDD' -Files $f -DeployQueue @($deployed, $deployed) -Level 5) -RunLog $runLog
    tc_check 'TEST-DBGLVL-LC-014-run-capture-log-missing-blocks-before-any-change' `
        ((-not (Mutated $r)) -and (CallIndex $r 'CAPTURE-START *') -lt 0 -and ($r.Out -match '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-002\b.*(AVB_DBGVIEW_LOG|run capture)')) (Show $r)

    # 015: an INCONCLUSIVE testcase makes the program non-passing (exit 1).
    $code = 'not called'; try { $code = Get-VerbExitCode -Pass 1 -Fail 0 -Skip 0 -Inconclusive 1 } catch { $code = "threw: $($_.Exception.Message)" }
    tc_check 'TEST-DBGLVL-LC-015-exit-code-inconclusive-is-1' ("$code" -eq '1') "got $code (expected 1)"

    # 016: TC-001 reads -DbgViewLogFile, else the run capture; without either it is BLOCKED - never the newest
    #      logs\dbgview_*.log of an earlier run (planted here under the repository root the script would search).
    $tmp = Join-Path $env:TEMP ('avb_dbglvl_tc001_{0}' -f (Get-Random)); $null = New-Item -ItemType Directory -Path (Join-Path $tmp 'logs') -Force
    $sent = { param([int]$N) "1`t0.0`tIntelAvbFilter: DebugLevel loaded from registry: $N (path: x)" }
    Set-Content -LiteralPath (Join-Path $tmp 'logs\dbgview_earlier_run.log') -Value (& $sent 6) -Encoding UTF8
    $tc1Run = Join-Path $tmp 'run.log'; Set-Content -LiteralPath $tc1Run -Value (& $sent 8) -Encoding UTF8
    $tc1Exp = Join-Path $tmp 'explicit.log'; Set-Content -LiteralPath $tc1Exp -Value (& $sent 4) -Encoding UTF8
    # The script's own state when started without -DbgViewLogFile: repository root and an empty parameter.
    $savedRoot = Get-Variable -Name repoRoot -Scope Script -ValueOnly -ErrorAction SilentlyContinue; $script:repoRoot = $tmp; $script:DbgViewLogFile = ''
    $tc1 = { param([string]$L, [string]$R) $script:PassCount = 0; $script:FailCount = 0; $script:SkipCount = 0
             & { try { Test-VerbTC001 -LogFile $L -RunCaptureLog $R } catch { Write-Host "  [THREW] $($_.Exception.Message)" } } 6>&1 2>&1 | Out-String }
    $o1 = & $tc1 '' ''; $o2 = & $tc1 '' $tc1Run; $o3 = & $tc1 $tc1Exp $tc1Run; $o4 = & $tc1 '' (Join-Path $tmp 'missing.log')
    $script:repoRoot = $savedRoot
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    $tc1Why = @()
    if ($o1 -notmatch '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-001\b.*(AVB_DBGVIEW_LOG|DbgViewLogFile)' -or $o1 -match 'registry: 6') { $tc1Why += "no log: $($o1.Trim())" }
    if ($o2 -notmatch '(?m)^\s*\[PASS\] TC-DEBUG-REG-VERB-001\b.*registry: 8') { $tc1Why += "run capture: $($o2.Trim())" }
    if ($o3 -notmatch '(?m)^\s*\[PASS\] TC-DEBUG-REG-VERB-001\b.*registry: 4') { $tc1Why += "explicit file: $($o3.Trim())" }
    if ($o4 -notmatch '(?m)^\s*\[BLOCKED\] TC-DEBUG-REG-VERB-001\b.*(not found|does not exist)') { $tc1Why += "missing run log: $($o4.Trim())" }
    tc_check 'TEST-DBGLVL-LC-016-tc001-reads-the-given-or-run-log-never-the-newest' ($tc1Why.Count -eq 0) ($tc1Why -join ' || ')

    # 017: the REAL system adapter (not the fake): its members are called after New-VerbSystem has returned, as the reload
    #      case calls them, and must still resolve the library functions they use.  Only members without a system change
    #      are called: the active driver identity (registry read, module list, file hashes), the log length / read / save
    #      on a temporary file, and one marker through OutputDebugString.
    $realWhy = @(); $sysReal = $null
    try { $sysReal = New-VerbSystem -RepoRoot $RepoRoot } catch { $realWhy += "New-VerbSystem threw: $($_.Exception.Message)" }
    if ($null -ne $sysReal) {
        foreach ($m in 'ActiveDriver', 'ReadLog', 'LogLength', 'SaveRange', 'EmitMarker') { if (-not $sysReal.ContainsKey($m) -or $sysReal[$m] -isnot [scriptblock]) { $realWhy += "member $m missing" } }
        if ($sysReal.ContainsKey('ActiveDriver')) {
            try { $id = & $sysReal.ActiveDriver; if ($null -eq $id -or -not ($id -is [hashtable]) -or -not $id.ContainsKey('Ok')) { $realWhy += 'ActiveDriver returned no identity record' } } catch { $realWhy += "ActiveDriver threw: $($_.Exception.Message)" }
        }
        $tl = Join-Path $env:TEMP ('avb_dbglvl_real_{0}.log' -f (Get-Random)); Set-Content -LiteralPath $tl -Value @('line one', 'line two') -Encoding UTF8
        if ($sysReal.ContainsKey('LogLength')) { try { $n = & $sysReal.LogLength $tl; if ([long]$n -le 0) { $realWhy += "LogLength returned $n" } } catch { $realWhy += "LogLength threw: $($_.Exception.Message)" } }
        if ($sysReal.ContainsKey('ReadLog')) { try { $rl = @(& $sysReal.ReadLog $tl); if ($rl.Count -ne 2) { $realWhy += "ReadLog returned $($rl.Count) lines" } } catch { $realWhy += "ReadLog threw: $($_.Exception.Message)" } }
        if ($sysReal.ContainsKey('SaveRange')) { try { $sv = & $sysReal.SaveRange $tl 0 "$tl.saved"; if (-not $sv.Ok -or @($sv.Lines).Count -ne 2) { $realWhy += "SaveRange: ok=$($sv.Ok) lines=$(@($sv.Lines).Count) $($sv.Error)" } } catch { $realWhy += "SaveRange threw: $($_.Exception.Message)" } }
        if ($sysReal.ContainsKey('EmitMarker')) { try { & $sysReal.EmitMarker 'AVB-DBGVIEW-SECTION BEGIN TEST-DBGLVL-LC-017 nonce=0000000000000017' } catch { $realWhy += "EmitMarker threw: $($_.Exception.Message)" } }
        Remove-Item -LiteralPath $tl, "$tl.saved" -Force -ErrorAction SilentlyContinue
    }
    tc_check 'TEST-DBGLVL-LC-017-real-system-members-resolve-their-library-functions' ($realWhy.Count -eq 0) ($realWhy -join '; ')

    # 018: the registered time budget covers the longest path's bounded waits, taken from the script's own constants:
    #      2 cases x (2 deployments x DEPLOY_TIMEOUT_SECONDS + CAPTURE_START_MS + SETTLE_SECONDS + MARKER_WAIT_SECONDS) + 60 s
    #      for the unbounded short steps.  Read through the shared reader, as an executor reads it.
    $bWhy = @()
    $regLib = Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1'; . $regLib
    $rr = Read-AvbTestRegistry -Path (Join-Path $RepoRoot 'tests\Registry.json')
    $rk = 'ps1:tests/integration/registry_diag/Test-DebugLevelVerbosity.ps1'
    $fixed = if ($null -ne $rr.Registry) { (Get-AvbTestPolicyTable -Registry $rr.Registry -Table FixedTimeout)[$rk] } else { $null }
    $need = 2 * (2 * [int]$DEPLOY_TIMEOUT_SECONDS + [int][Math]::Ceiling($CAPTURE_START_MS / 1000) + [int]$SETTLE_SECONDS + [int]$MARKER_WAIT_SECONDS) + 60
    if ($null -eq $fixed) { $bWhy += "no executionPolicy.fixedTimeoutSeconds registered for $rk" }
    elseif ([int]$fixed -lt $need) { $bWhy += "registered $fixed s < $need s (DEPLOY_TIMEOUT_SECONDS $DEPLOY_TIMEOUT_SECONDS, CAPTURE_START_MS $CAPTURE_START_MS, SETTLE_SECONDS $SETTLE_SECONDS, MARKER_WAIT_SECONDS $MARKER_WAIT_SECONDS)" }
    tc_check 'TEST-DBGLVL-LC-018-registered-budget-covers-the-longest-bounded-path' ($bWhy.Count -eq 0) ($bWhy -join '; ')

    # 019: the marker probe's own polling loop and success condition (taken by syntax tree from
    #      tests\integration\dbgview\Test-DbgViewMarkerProbe.ps1) run against the real library under StrictMode on a run log
    #      that grows between polls: empty file -> exactly one line (the DebugView header) -> header + BEGIN -> complete
    #      section, in the shape of the RED run 20261210_212712 (the probe threw PropertyNotFoundStrict at
    #      DbgViewSection.ps1:48 on its first poll of the still empty log, although DebugView logged BEGIN, payload and END
    #      of nonce 98bf5cd26917439c).  Start-Sleep is replaced in the loop's scope by the step to the next read state, so no
    #      time passes; it records the END count the probe saw before each pause.
    #      Every poll before END returns without throwing and keeps polling; with BEGIN, payload and END of one nonce in
    #      this order the probe passes.  Counter-checks: an END of another nonce keeps it polling to its wait limit and it
    #      does not pass; END before BEGIN does not pass; a payload line of another nonce does not pass.
    $pWhy = @()
    $probePath = Join-Path $RepoRoot 'tests\integration\dbgview\Test-DbgViewMarkerProbe.ps1'
    $pErr = $null; $pAst = [System.Management.Automation.Language.Parser]::ParseFile($probePath, [ref]$null, [ref]$pErr)
    $pTop = @($pAst.EndBlock.Statements); $pAssign = @{}
    foreach ($s in $pTop) {
        if ($s -is [System.Management.Automation.Language.AssignmentStatementAst] -and $s.Left.Extent.Text -match '^\$(ID|MARKER_WAIT_SECONDS|payload|payloadHits)$') { $pAssign[$Matches[1]] = $s.Extent.Text }
    }
    $pLoop = @($pTop | Where-Object { $_ -is [System.Management.Automation.Language.ForStatementAst] -and $_.Extent.Text -match 'Get-AvbDbgSection' })
    $pIf   = @($pTop | Where-Object { $_ -is [System.Management.Automation.Language.IfStatementAst] -and $_.Clauses[0].Item1.Extent.Text -match 'payloadHits' })
    foreach ($k in 'ID', 'MARKER_WAIT_SECONDS', 'payload', 'payloadHits') { if (-not $pAssign.ContainsKey($k)) { $pWhy += "probe assignment `$$k not found" } }
    if (@($pErr).Count -ne 0 -or $pLoop.Count -ne 1 -or $pIf.Count -ne 1) { $pWhy += "probe: $(@($pErr).Count) parse error(s), $($pLoop.Count) polling loop(s), $($pIf.Count) success condition(s) (1 each required)" }
    if ($pWhy.Count -eq 0) {
        $pDir = Join-Path $env:TEMP ('avb_dbglvl_probe_{0}' -f (Get-Random)); $null = New-Item -ItemType Directory -Path $pDir -Force
        $probeRun = { param([string]$Kind)
            $log = Join-Path $pDir "$Kind.log"; [System.IO.File]::WriteAllText($log, '')
            $nonce = '98bf5cd26917439c'; $other = '0123456789abcdef'
            . ([scriptblock]::Create($pAssign['ID'])); . ([scriptblock]::Create($pAssign['MARKER_WAIT_SECONDS'])); . ([scriptblock]::Create($pAssign['payload']))
            $begin = Get-AvbDbgMarkerText -Kind BEGIN -Section $ID -Nonce $nonce
            $end   = Get-AvbDbgMarkerText -Kind END -Section $ID -Nonce $(if ($Kind -eq 'end-other-nonce') { $other } else { $nonce })
            $pl    = if ($Kind -eq 'payload-other-nonce') { $payload.Replace($nonce, $other) } else { $payload }
            $body  = if ($Kind -eq 'end-first') { @($end, $pl, $begin) } else { @($begin, $pl, $end) }
            $line  = @('[\\DESKTOP-RSUO2LV]'); for ($n = 0; $n -lt 3; $n++) { $line += ("{0:D8}`t21:27:27.17{1}`t{2}`t{3}" -f ($n + 1), $n, $PID, $body[$n]) }
            $stages = @('', ($line[0] + "`r`n"), (($line[0..1] -join "`r`n") + "`r`n"), (($line -join "`r`n") + "`r`n"))
            $st = @{ Stage = 0; Seen = @() }
            function Start-Sleep { param([int]$Seconds)
                $st.Seen += $(if ($null -ne $sec) { [string]$sec.EndCount } else { 'none' })
                if ($st.Stage -lt $stages.Count - 1) { $st.Stage++ }
                [System.IO.File]::WriteAllText($log, $stages[$st.Stage]) }
            $read = $null; $sec = $null; $payloadHits = $null; $ok = $false; $threw = ''
            try {
                . ([scriptblock]::Create($pLoop[0].Extent.Text))
                . ([scriptblock]::Create($pAssign['payloadHits']))
                $ok = [bool](. ([scriptblock]::Create($pIf[0].Clauses[0].Item1.Extent.Text)))
            } catch { $threw = "{0} (line {1} of {2})" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber, (Split-Path -Leaf ([string]$_.InvocationInfo.ScriptName)) }
            return @{ Ok = $ok; Threw = $threw; Seen = @($st.Seen); Sec = $sec; Hits = $payloadHits; Wait = $MARKER_WAIT_SECONDS; Payload = $payload }
        }
        $pr = $null; try { $pr = & $probeRun 'section' } catch { $pWhy += "section: harness threw $($_.Exception.Message)" }
        if ($null -ne $pr) {
            if ($pr.Threw) { $pWhy += "section: a read state threw: $($pr.Threw); END counts seen before each pause [$($pr.Seen -join ',')]" }
            elseif (-not $pr.Ok -or ($pr.Seen -join ',') -ne '0,0,0' -or -not $pr.Sec.Attributed -or $pr.Sec.BeginLine -ne 2 -or $pr.Sec.EndLine -ne 4 -or
                    @($pr.Sec.Lines).Count -ne 1 -or -not ([string]@($pr.Sec.Lines)[0]).EndsWith($pr.Payload)) {
                $pWhy += "section: pass $($pr.Ok), END counts seen before each pause [$($pr.Seen -join ',')] (0,0,0 expected), $($pr.Sec.Detail)" }
        }
        foreach ($k in 'end-other-nonce', 'end-first', 'payload-other-nonce') {
            $cr = $null; try { $cr = & $probeRun $k } catch { $pWhy += "${k}: harness threw $($_.Exception.Message)" }
            if ($null -eq $cr) { continue }
            if ($cr.Threw) { $pWhy += "${k}: threw: $($cr.Threw)" }
            elseif ($cr.Ok) { $pWhy += "${k}: the probe passed ($($cr.Sec.Detail))" }
            elseif ($k -eq 'end-other-nonce' -and ($cr.Seen.Count -ne $cr.Wait -or @($cr.Seen | Where-Object { $_ -ne '0' }).Count)) { $pWhy += "${k}: END counts seen before each pause [$($cr.Seen -join ',')] (polling to the limit of $($cr.Wait) pauses expected)" }
            elseif ($k -eq 'payload-other-nonce' -and (-not $cr.Sec.Attributed -or $cr.Hits -ne 0)) { $pWhy += "${k}: attributed $($cr.Sec.Attributed), payload hits $($cr.Hits) (the payload check must refuse)" }
        }
        Remove-Item -LiteralPath $pDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    tc_check 'TEST-DBGLVL-LC-019-probe-polls-through-empty-one-line-and-begin-only-reads-and-passes-only-on-its-ordered-section' ($pWhy.Count -eq 0) ($pWhy -join ' || ')
}

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { exit 1 }
exit 0
