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
#   - exit code contract of a test program: 1 when a testcase FAILED or is BLOCKED, 2 when nothing passed and something
#     was skipped (SKIP_ONLY), else 0.
# The functions are extracted by syntax tree from the real script and run in this process against the fake.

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
    foreach ($s in @($ast.EndBlock.Statements)) {
        if ($s -is [System.Management.Automation.Language.AssignmentStatementAst] -and $s.Left.Extent.Text -match '^\$(DL_[A-Z]+|SENTINEL_PATTERN|DL_INFO_PATTERN)$') {
            . ([scriptblock]::Create($s.Extent.Text))
        }
    }
    $required = 'Invoke-VerbReloadCase', 'Get-VerbExitCode'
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
          [bool]$CaptureOk = $true, [string[]]$LogLines = @())
    $st = @{ Calls = [System.Collections.Generic.List[string]]::new(); Active = $Active; Files = $Files; Level = $Level
             Deploy = [System.Collections.Generic.Queue[object]]::new(); Netcfg = [System.Collections.Generic.Queue[object]]::new(); LogLines = $LogLines }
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
                         if ($r.Outcome -eq 'DEPLOYED') { $st.Active = $Sha }
                         elseif (@($r.Steps | Where-Object { $_.step -eq 'netcfg-uninstall' -and $_.ok }).Count -gt 0) { $st.Active = $null }
                         return $r }.GetNewClosure()
        Netcfg       = { param([string[]]$A)
                         $st.Calls.Add("NETCFG $($A -join ' ')")
                         $r = if ($st.Netcfg.Count -gt 0) { $st.Netcfg.Dequeue() } else { @{ ExitCode = 0; Output = '' } }
                         if ($A[0] -eq '-u' -and $r.ExitCode -eq 0) { $st.Active = $null }
                         return $r }.GetNewClosure()
        StartCapture = { param([string]$Stem) $st.Calls.Add("CAPTURE-START $Stem"); if ($CaptureOk) { return @{ Ok = $true; Handle = 4242; Log = "R:\logs\${Stem}.log"; Error = '' } } return @{ Ok = $false; Handle = $null; Log = $null; Error = 'fake: Dbgview.exe not found' } }.GetNewClosure()
        StopCapture  = { param($Handle) $st.Calls.Add("CAPTURE-STOP $Handle") }.GetNewClosure()
        ReadLog      = { param([string]$P) return $st.LogLines }.GetNewClosure()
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
function Invoke-Case($Sys, [string]$Cfg = 'Debug') {
    $script:PassCount = 0; $script:FailCount = 0; $script:SkipCount = 0
    $rec = $null
    $out = & { $script:rec = Invoke-VerbReloadCase -Sys $Sys -Id 'TC-DEBUG-REG-VERB-002' -Level 8 -Expect 'present' -RepoRoot $FakeRoot -Configuration $Cfg } 6>&1 2>&1 | Out-String
    return @{ Out = $out; St = $Sys.State; Rec = $script:rec; Pass = $script:PassCount; Fail = $script:FailCount; Skip = $script:SkipCount }
}
function Show($r) { return ("calls [{0}]; level {1}; active {2}; output: {3}" -f ($r.St.Calls -join ' | '), $(if ($null -eq $r.St.Level) { '<absent>' } else { $r.St.Level }), $r.St.Active, (($r.Out -split "`r?`n" | Where-Object { $_ -match '\[(PASS|FAIL|BLOCKED|SKIP|POST|CLEANUP:[A-Z_]+)\]' }) -join ' || ')) }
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
}

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { exit 1 }
exit 0
