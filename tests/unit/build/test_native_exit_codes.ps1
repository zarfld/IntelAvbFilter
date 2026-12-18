# test_native_exit_codes.ps1
# TEST-NATIVE-EXIT-*: native and child-script exit codes survive PowerShell scope boundaries (offline; no driver).
#
# Root cause reproduced (FullSuite_20261021_095005.log): LocalSuites.ps1 assigned an unqualified `$LASTEXITCODE = $null`.
# Invoked with `& LocalSuites.ps1 *>&1 | Tee-Object` (its documented usage), that creates a script-scope variable which
# shadows the automatic variable for every script it calls (dynamic scoping); PowerShell writes native exit codes only
# to $global:LASTEXITCODE.  Build-Driver.ps1 then read $null after a successful MSBuild ("Exit code: " blank), vs_compile
# reported every compile as failed with a blank code, Build-Tests.ps1 lost the source revision, and `exit $null` could
# end a failed step with 0.  Contract enforced here: 0 = verified success, nonzero = failure, no observed exit code =
# failure; native exit codes are read from $global:LASTEXITCODE (tools/lib/NativeExit.ps1) everywhere in the chain.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$LibPath   = Join-Path $RepoRoot 'tools\lib\NativeExit.ps1'
$VsCompile = Join-Path $RepoRoot 'tools\vs_compile.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-NATIVE-EXIT: exit codes across nested PowerShell / native execution (offline)" -ForegroundColor Cyan

$Tmp = Join-Path $env:TEMP ("nativeexit_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

# Runs $Body as a script invoked exactly like LocalSuites.ps1 (`& script *>&1 | Tee-Object`) in a fresh powershell.exe.
function Invoke-Shadowed([string]$Name, [string]$Body, [hashtable]$Env = @{}) {
    $caller = Join-Path $Tmp "$Name.ps1"
    Set-Content -LiteralPath $caller -Value $Body -Encoding UTF8
    $teeLog = Join-Path $Tmp "$Name.tee.log"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command `"& '$caller' *>&1 | Tee-Object -FilePath '$teeLog'; exit `$global:LASTEXITCODE`""
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = [string]$Env[$k] }
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(180000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT' } }
    return @{ Exit = $p.ExitCode; Out = ($o.Result + "`n" + $e.Result) }
}
function Get-Result($r) { if ($r.Out -match 'NEC-RESULT=\[(-?\d*)\]') { return $Matches[1] } return '<missing>' }

# ---------------------------------------------------------------------------------------------------------
# 001: the shadowing mechanism itself (proves the harness reproduces the LocalSuites invocation shape)
# ---------------------------------------------------------------------------------------------------------
$inner = Join-Path $Tmp 'inner.ps1'
Set-Content -LiteralPath $inner -Encoding UTF8 -Value "cmd /c exit 7`r`n`"NEC-INNER=[`$LASTEXITCODE] GLOBAL=[`$global:LASTEXITCODE]`""
$r = Invoke-Shadowed 'mech' "`$LASTEXITCODE = `$null`r`n& '$inner'"
tc_check 'TEST-NATIVE-EXIT-001-harness-reproduces-unqualified-lastexitcode-shadowing' ($r.Out -match 'NEC-INNER=\[\] GLOBAL=\[7\]') ($r.Out -replace '\s+', ' ')

# ---------------------------------------------------------------------------------------------------------
# 002-005: the shared library contract
# ---------------------------------------------------------------------------------------------------------
if (-not (Test-Path -LiteralPath $LibPath)) {
    foreach ($id in '002-library-success-only-for-observed-zero', '003-library-failure-exit-code-never-zero', '004-library-reads-global-despite-caller-shadow', '005-library-reset-prevents-stale-codes') {
        tc_fail "TEST-NATIVE-EXIT-$id" "tools/lib/NativeExit.ps1 missing"
    }
} else {
    . $LibPath
    tc_check 'TEST-NATIVE-EXIT-002-library-success-only-for-observed-zero' `
        ((Test-AvbExitSuccess 0) -and -not (Test-AvbExitSuccess $null) -and -not (Test-AvbExitSuccess 3) -and -not (Test-AvbExitSuccess -1)) 'success must require an observed 0'
    tc_check 'TEST-NATIVE-EXIT-003-library-failure-exit-code-never-zero' `
        (((Get-AvbFailureExitCode $null) -eq 1) -and ((Get-AvbFailureExitCode 0) -eq 1) -and ((Get-AvbFailureExitCode 7) -eq 7) -and ((Get-AvbFailureExitCode -5) -eq -5) -and
         ((Format-AvbExitCode $null) -match 'none')) 'failure exit code must be nonzero; unknown must be printed as such'
    $r = Invoke-Shadowed 'lib' ("`$LASTEXITCODE = `$null`r`n. '$LibPath'`r`n& { Reset-AvbExitCode; cmd /c exit 9; `"NEC-RESULT=[`$(Get-AvbExitCode)]`" }")
    tc_check 'TEST-NATIVE-EXIT-004-library-reads-global-despite-caller-shadow' ((Get-Result $r) -eq '9') ($r.Out -replace '\s+', ' ')
    $r = Invoke-Shadowed 'reset' ("cmd /c exit 4`r`n. '$LibPath'`r`nReset-AvbExitCode`r`n`$x = Get-Process -Id `$PID`r`n`"NEC-RESULT=[`$(Get-AvbExitCode)]`"")
    tc_check 'TEST-NATIVE-EXIT-005-library-reset-prevents-stale-codes' ((Get-Result $r) -eq '') ("stale code read after reset: " + ($r.Out -replace '\s+', ' '))
}

# ---------------------------------------------------------------------------------------------------------
# 006-008: the real tools\vs_compile.ps1 called through the LocalSuites shape (3 nested PowerShell levels + native)
# VSCMD_VER skips the VS dev-shell initialisation; the commands are plain cmd.exe, so no compiler is needed.
# ---------------------------------------------------------------------------------------------------------
$vsEnv = @{ VSCMD_VER = 'native-exit-test' }
$r0 = Invoke-Shadowed 'vs_ok' ("`$LASTEXITCODE = `$null`r`n& '$VsCompile' -BuildCmd 'cmd /c exit 0'`r`n`"NEC-RESULT=[`$global:LASTEXITCODE]`"") $vsEnv
tc_check 'TEST-NATIVE-EXIT-006-successful-native-build-reports-zero-through-nested-scripts' `
    (((Get-Result $r0) -eq '0') -and ($r0.Out -notmatch 'Command failed')) ($r0.Out -replace '\s+', ' ')
$r7 = Invoke-Shadowed 'vs_fail' ("`$LASTEXITCODE = `$null`r`n& '$VsCompile' -BuildCmd 'cmd /c exit 7'`r`n`"NEC-RESULT=[`$global:LASTEXITCODE]`"") $vsEnv
tc_check 'TEST-NATIVE-EXIT-007-failing-native-build-preserves-exact-nonzero-code' `
    (((Get-Result $r7) -eq '7') -and ($r7.Out -match 'Command failed with exit code 7\b')) ($r7.Out -replace '\s+', ' ')
$rNone = Invoke-Shadowed 'vs_none' ("`$LASTEXITCODE = `$null`r`n& '$VsCompile' -BuildCmd 'Write-Output no-native-command-ran'`r`n`"NEC-RESULT=[`$global:LASTEXITCODE]`"") $vsEnv
tc_check 'TEST-NATIVE-EXIT-008-missing-native-exit-code-is-failure-not-success' `
    (((Get-Result $rNone) -notin '0', '', '<missing>') -and ($rNone.Out -match 'no exit code observed')) ($rNone.Out -replace '\s+', ' ')

# ---------------------------------------------------------------------------------------------------------
# 009: vs_compile temp files are unique per invocation (no collision between concurrent / stale compiles)
# ---------------------------------------------------------------------------------------------------------
$vsText = [System.IO.File]::ReadAllText($VsCompile)
tc_check 'TEST-NATIVE-EXIT-009-vs-compile-temp-files-unique-per-invocation' `
    (($vsText -notmatch "Join-Path \`$env:TEMP 'vc\.(ps1|cmd)'") -and ($vsText -match 'GetRandomFileName|NewGuid')) 'fixed %TEMP%\vc.ps1 / vc.cmd paths'

# ---------------------------------------------------------------------------------------------------------
# 010-011: static -- no script in the build/install/test chain reads the unqualified, shadowable $LASTEXITCODE,
# assigns it unqualified, or ends with an exit code that may be $null.
# ---------------------------------------------------------------------------------------------------------
$chain = @('tools\archive\deprecated\LocalSuites.ps1', 'tools\build\Build-Driver.ps1', 'tools\build\Build-Tests.ps1', 'tools\vs_compile.ps1',
           'tools\setup\Install-Driver.ps1', 'tools\setup\Install-Driver-Elevated.ps1', 'tools\test\Run-Tests-CI.ps1', 'tools\test\Run-Tests-Elevated.ps1',
           'tools\test\Test-DriverPreFlight.ps1')
$unq = @(); $nullExit = @()
foreach ($rel in $chain) {
    $path = Join-Path $RepoRoot $rel
    if (-not (Test-Path -LiteralPath $path)) { $unq += "${rel}: missing"; continue }
    $tk = $null; $pe = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tk, [ref]$pe)
    foreach ($v in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.VariableExpressionAst] -and $x.VariablePath.UserPath -ieq 'LASTEXITCODE' }, $true)) {
        $unq += ("{0}:{1}" -f $rel, $v.Extent.StartLineNumber)
    }
    foreach ($x in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.ExitStatementAst] -and $null -ne $x.Pipeline }, $true)) {
        $t = $x.Pipeline.Extent.Text
        if ($t -match '^\$(global:)?LASTEXITCODE$|^\$ec$|^\$null$') { $nullExit += ("{0}:{1} exit {2}" -f $rel, $x.Extent.StartLineNumber, $t) }
    }
    # Generated child scripts (here-strings, single-quoted lines, escaped `$) must read the global variable too.
    foreach ($s in $ast.FindAll({ param($x) ($x -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -or $x -is [System.Management.Automation.Language.StringConstantExpressionAst]) -and
                                  $x.Parent -isnot [System.Management.Automation.Language.CommandAst] -or $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)) {
        if ($s.Extent.Text -match '(?<![\w:])`?\$LASTEXITCODE\b') { $unq += ("{0}:{1} (generated script)" -f $rel, $s.Extent.StartLineNumber) }
    }
}
tc_check 'TEST-NATIVE-EXIT-010-no-unqualified-lastexitcode-in-the-build-install-test-chain' ($unq.Count -eq 0) ("{0} site(s): {1}" -f $unq.Count, (($unq | Select-Object -First 25) -join ', '))
tc_check 'TEST-NATIVE-EXIT-011-no-exit-with-a-possibly-null-code' ($nullExit.Count -eq 0) ($nullExit -join ', ')

# ---------------------------------------------------------------------------------------------------------
# 012: every ENTRY script run as a step (LocalSuites Invoke-AvbStep, hil.yml, Invoke-HilDeployment) ends every top-level
# path in an explicit exit.  Root cause of LocalSuite_20261021_143840.log: Install-Driver-Elevated.ps1 fell off the end
# after a successful install; the caller had reset $global:LASTEXITCODE, so success read as "no exit code observed".
# Build-Driver.ps1 had the same defect hidden by the last native command's code.  Not applied to helper libraries that
# are dot-sourced or return objects (tools\lib\*, .github\skills\DbgView\Start-/Stop-DbgViewCapture.ps1).
# A path ends in exit: exit / throw; if-elseif-else and try-catch whose every branch ends in exit; or a call to a
# function of the same script whose body ends in exit (Complete-AvbRun, Complete-Deployment).
# ---------------------------------------------------------------------------------------------------------
$entryScripts = @('tools\archive\deprecated\LocalSuites.ps1', 'tools\build\Build-Driver.ps1', 'tools\build\Build-Tests.ps1',
                  'tools\setup\Install-Driver.ps1', 'tools\setup\Install-Driver-Elevated.ps1', 'tools\test\Run-Tests-CI.ps1',
                  'tools\test\Run-Tests-Elevated.ps1', 'tools\test\Test-DriverPreFlight.ps1', 'tools\ci\Invoke-HilDeployment.ps1')
function Test-EndsInExit($Statements, [string[]]$ExitFunctions) {
    $s = @($Statements)
    if ($s.Count -eq 0) { return $false }
    $last = $s[$s.Count - 1]
    if ($last -is [System.Management.Automation.Language.ExitStatementAst] -or $last -is [System.Management.Automation.Language.ThrowStatementAst]) { return $true }
    if ($last -is [System.Management.Automation.Language.IfStatementAst]) {
        if ($null -eq $last.ElseClause) { return $false }
        foreach ($c in $last.Clauses) { if (-not (Test-EndsInExit $c.Item2.Statements $ExitFunctions)) { return $false } }
        return (Test-EndsInExit $last.ElseClause.Statements $ExitFunctions)
    }
    if ($last -is [System.Management.Automation.Language.TryStatementAst]) {
        if (-not (Test-EndsInExit $last.Body.Statements $ExitFunctions)) { return $false }
        foreach ($c in $last.CatchClauses) { if (-not (Test-EndsInExit $c.Body.Statements $ExitFunctions)) { return $false } }
        return $true
    }
    if ($last -is [System.Management.Automation.Language.PipelineAst] -and $last.PipelineElements.Count -eq 1 -and
        $last.PipelineElements[0] -is [System.Management.Automation.Language.CommandAst]) {
        return ($last.PipelineElements[0].GetCommandName() -in $ExitFunctions)
    }
    return $false
}
$noExit = @()
foreach ($rel in $entryScripts) {
    $path = Join-Path $RepoRoot $rel
    if (-not (Test-Path -LiteralPath $path)) { $noExit += "${rel}: missing"; continue }
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
    $exitFns = @($ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) |
                 Where-Object { Test-EndsInExit $_.Body.EndBlock.Statements @() } | ForEach-Object { $_.Name })
    if (-not (Test-EndsInExit $ast.EndBlock.Statements $exitFns)) {
        $s = @($ast.EndBlock.Statements); $ln = if ($s.Count) { $s[$s.Count - 1].Extent.StartLineNumber } else { 0 }
        $noExit += ("{0} (last top-level statement at line {1} can fall off the end)" -f $rel, $ln)
    }
}
tc_check 'TEST-NATIVE-EXIT-012-every-step-entry-script-ends-every-path-in-an-explicit-exit' ($noExit.Count -eq 0) ($noExit -join '; ')

# ---------------------------------------------------------------------------------------------------------
# 013: the real Install-Driver-Elevated.ps1 (byte-identical copy) run by LocalSuites' real Invoke-AvbStep (AST-extracted)
# inside `& script *>&1 | Tee-Object` (LocalSuites' documented usage).  Synthetic: elevation (a Start-Process function
# shadows the cmdlet for the in-process call and runs the generated wrapper non-elevated; NEC_LAUNCH=cancel|throw
# simulates UAC cancel / launch failure) and the installer (stub Install-Driver.ps1 next to the copy; NEC_STUB selects
# exit 0 | exit 5 | throw | no exit).  Nothing is installed; no UAC prompt.
# ---------------------------------------------------------------------------------------------------------
$elevDir = Join-Path $Tmp 'setup'
New-Item -ItemType Directory -Path $elevDir -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $RepoRoot 'tools\setup\Install-Driver-Elevated.ps1') -Destination $elevDir
Set-Content -LiteralPath (Join-Path $elevDir 'Install-Driver.ps1') -Encoding UTF8 -Value @'
param([string]$Configuration, [switch]$Reinstall, [switch]$InstallDriver, [switch]$UninstallDriver)
"STUB-INSTALL cfg=$Configuration reinstall=$Reinstall mode=$env:NEC_STUB"
switch ($env:NEC_STUB) { 'fail' { exit 5 } 'throw' { throw 'synthetic installer exception' } 'noexit' { return } default { exit 0 } }
'@
$lsAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\archive\deprecated\LocalSuites.ps1'), [ref]$null, [ref]$null)
$stepFn = $lsAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Invoke-AvbStep' }, $true)
$elevCaller = @"
`$ErrorActionPreference = 'Stop'
. '$LibPath'
function Start-Process { [CmdletBinding()] param([Parameter(Position = 0)][string]`$FilePath, [string[]]`$ArgumentList, [string]`$Verb, [switch]`$Wait, [switch]`$PassThru)
    if (`$env:NEC_LAUNCH -eq 'cancel') { return `$null }
    if (`$env:NEC_LAUNCH -eq 'throw') { throw 'synthetic elevated launch failure' }
    Microsoft.PowerShell.Management\Start-Process -FilePath `$FilePath -ArgumentList `$ArgumentList -NoNewWindow -Wait -PassThru }
$($stepFn.Extent.Text)
`$rc = Invoke-AvbStep 'Install-Driver-Elevated Debug -Action Reinstall' { & '$(Join-Path $elevDir 'Install-Driver-Elevated.ps1')' -Configuration Debug -Action Reinstall }
"NEC-RESULT=[`$rc]"
"@
function Invoke-Elevated([string]$Name, [string]$Stub, [string]$Launch = '') {
    return (Invoke-Shadowed $Name $elevCaller @{ NEC_STUB = $Stub; NEC_LAUNCH = $Launch; TEMP = $Tmp; TMP = $Tmp })
}
$e0 = Invoke-Elevated 'elev_ok' 'ok'
tc_check 'TEST-NATIVE-EXIT-013-install-elevated-success-reports-zero-through-the-localsuites-step' `
    (((Get-Result $e0) -eq '0') -and ($e0.Out -match 'STUB-INSTALL cfg=Debug reinstall=True') -and ($e0.Out -notmatch '\[FAIL\]')) ($e0.Out -replace '\s+', ' ')
# 014-018: every failure stays nonzero (fail closed) - the success exit must not be reachable from a failure path.
$eFail   = Invoke-Elevated 'elev_fail' 'fail'
$eThrow  = Invoke-Elevated 'elev_throw' 'throw'
$eNoExit = Invoke-Elevated 'elev_noexit' 'noexit'
$eCancel = Invoke-Elevated 'elev_cancel' 'ok' 'cancel'
$eLaunch = Invoke-Elevated 'elev_launch' 'ok' 'throw'
tc_check 'TEST-NATIVE-EXIT-014-install-elevated-installer-failure-is-nonzero' `
    (((Get-Result $eFail) -eq '1') -and ($eFail.Out -match 'Install-Driver\.ps1 exited with code 5')) ($eFail.Out -replace '\s+', ' ')
tc_check 'TEST-NATIVE-EXIT-015-install-elevated-installer-exception-is-nonzero' `
    (((Get-Result $eThrow) -eq '1') -and ($eThrow.Out -match 'EXCEPTION during Install-Driver\.ps1')) ($eThrow.Out -replace '\s+', ' ')
tc_check 'TEST-NATIVE-EXIT-016-install-elevated-installer-without-exit-code-fails-closed' `
    (((Get-Result $eNoExit) -eq '1') -and ($eNoExit.Out -match 'ended without an exit code - treated as failure')) ($eNoExit.Out -replace '\s+', ' ')
tc_check 'TEST-NATIVE-EXIT-017-install-elevated-uac-cancelled-is-nonzero' `
    (((Get-Result $eCancel) -eq '1') -and ($eCancel.Out -match 'UAC cancelled or launch failed') -and ($eCancel.Out -notmatch 'STUB-INSTALL')) ($eCancel.Out -replace '\s+', ' ')
tc_check 'TEST-NATIVE-EXIT-018-install-elevated-launch-exception-is-nonzero' `
    (((Get-Result $eLaunch) -eq '1') -and ($eLaunch.Out -match 'Failed to launch elevated install script') -and ($eLaunch.Out -notmatch 'STUB-INSTALL')) ($eLaunch.Out -replace '\s+', ' ')

# 019: Build-Driver.ps1 -BuildTests counts makefile failures without exiting; before its explicit success exit (012)
# the count must end the script nonzero, otherwise a failed test build falls through to success.  (Static: running
# the makefiles needs vcvars/nmake.)
$bdAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\build\Build-Driver.ps1'), [ref]$null, [ref]$null)
$bdGuard = @($bdAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses.Count -ge 1 -and
                              $x.Clauses[0].Item1.Extent.Text -match '^\$failCount\s+-gt\s+0$' }, $true) |
             Where-Object { $b = @($_.Clauses[0].Item2.Statements); $b.Count -and $b[$b.Count - 1] -is [System.Management.Automation.Language.ExitStatementAst] -and
                            $b[$b.Count - 1].Pipeline.Extent.Text -match '^[1-9]\d*$' })
tc_check 'TEST-NATIVE-EXIT-019-build-driver-test-build-failure-exits-nonzero' ($bdGuard.Count -ge 1) 'no `if ($failCount -gt 0) { ... exit <nonzero> }` in tools\build\Build-Driver.ps1'

# ---------------------------------------------------------------------------------------------------------
# 020-027: Invoke-AvbTestProcess (tools/lib/NativeExit.ps1, #486) - the start of one registered test program, extracted
# from Run-Tests-CI.ps1 so a local executor starts tests exactly like CI: a script through powershell.exe -File, an exe
# directly, stdout/stderr redirected and captured incrementally, AVB_HIL_TARGET_DID only for the named target, a
# per-item timeout with verified termination (or the caller's OnTimeout disposition), bounded EOF waits.  Real child
# processes (powershell.exe once, cmd.exe/ping otherwise, for the 60 s Unit budget); nothing is installed.
# 028 (#486): -TimeoutSeconds [double]::PositiveInfinity, the local executor's value, sets no time limit at all.
# 029-030 (#486 Increment 4, Q 2026-12-15: Python tests run in the shared executor): a registered script starts with the
# interpreter of its file extension - .ps1 through powershell.exe -File, .py through the python.exe on PATH (-B: no
# bytecode cache in the checkout; -X utf8 with UTF-8 decoding: any output text, never an encoding failure on a redirected
# console) with the same argument boundaries, exit code and stdout/stderr capture; any other extension refuses to start.
# ---------------------------------------------------------------------------------------------------------
$tpIds = '020-script-runs-through-powershell-file-with-argument-boundaries-stderr-after-stdout',
         '021-target-did-is-never-inherited-and-set-only-when-named',
         '022-exe-starts-directly-with-its-argument-text-and-exit-code',
         '023-timeout-terminates-the-whole-tree-and-keeps-the-output-received',
         '024-timeout-disposition-of-the-caller-leaves-the-tree-running-with-bounded-eof-waits',
         '025-child-holding-the-pipe-after-exit-keeps-output-and-notes-the-missing-eof',
         '026-default-eof-waits-are-the-runner-values-30000-5000-and-3000-1000',
         '027-run-tests-ci-starts-tests-only-through-the-shared-library',
         '028-unbounded-wait-runs-the-test-to-its-own-end',
         '029-python-script-runs-through-python-with-argument-boundaries-exit-code-and-utf8-output',
         '030-script-without-a-known-interpreter-refuses-to-start'
if (-not (Get-Command -Name 'Invoke-AvbTestProcess' -CommandType Function -ErrorAction SilentlyContinue)) {
    foreach ($id in $tpIds) { tc_fail "TEST-NATIVE-EXIT-$id" 'Invoke-AvbTestProcess missing in tools/lib/NativeExit.ps1' }
} else {
    $cmdExe = $env:ComSpec
    $tpScript = Join-Path $Tmp 'tp args.ps1'
    Set-Content -LiteralPath $tpScript -Encoding UTF8 -Value @'
param([string]$A, [string]$B)
"TP-ARGS A=[$A] B=[$B] TARGET=[$env:AVB_HIL_TARGET_DID]"
[Console]::Error.WriteLine('TP-STDERR line')
exit 7
'@
    $tpStarts = [System.Collections.Generic.List[object]]::new()
    $prevDid = $env:AVB_HIL_TARGET_DID
    $env:AVB_HIL_TARGET_DID = 'INHERITED-DID'
    try {
        $t0 = Invoke-AvbTestProcess -Path $tpScript -Script -ArgumentText '-A "x y" -B z' -TimeoutSeconds 60 `
                  -OnStarted { param($p) $tpStarts.Add(@{ Id = $p.Id; File = $p.StartInfo.FileName; Args = $p.StartInfo.Arguments }) }
        $t1 = Invoke-AvbTestProcess -Path $tpScript -Script -ArgumentText '-A one' -TimeoutSeconds 60 -TargetDid 'DID-1234'
    } finally { $env:AVB_HIL_TARGET_DID = $prevDid }
    $why = "exit=$($t0.ExitCode) pexit=$($t0.ProcessExit) to=$($t0.TimedOut) starts=$($tpStarts.Count) out=$($t0.Output -replace '\s+', ' ')"
    tc_check "TEST-NATIVE-EXIT-$($tpIds[0])" ($t0.ExitCode -eq 7 -and $t0.ProcessExit -eq 7 -and -not $t0.TimedOut -and $null -eq $t0.Termination -and
        $t0.Output -match 'TP-ARGS A=\[x y\] B=\[z\]' -and $t0.Output -match '(?s)TP-ARGS[^\n]*\r?\n.*TP-STDERR line' -and $t0.OutEof -and $t0.ErrEof -and
        $tpStarts.Count -eq 1 -and $tpStarts[0].Id -eq $t0.ProcessId -and $tpStarts[0].File -eq 'powershell.exe' -and
        $tpStarts[0].Args -ceq ('-NoProfile -ExecutionPolicy Bypass -NonInteractive -File "{0}" -A "x y" -B z' -f $tpScript) -and $t0.DurationSeconds -gt 0) $why
    tc_check "TEST-NATIVE-EXIT-$($tpIds[1])" ($t0.Output -match 'TARGET=\[\]' -and $t1.Output -match 'TP-ARGS A=\[one\] B=\[\] TARGET=\[DID-1234\]' -and $t1.ExitCode -eq 7) `
        ("inherited: $($t0.Output -replace '\s+', ' ') / named: $($t1.Output -replace '\s+', ' ')")

    $tpExe = [System.Collections.Generic.List[object]]::new()
    $t2 = Invoke-AvbTestProcess -Path $cmdExe -ArgumentText '/d /c "echo TP-EXE & exit 3"' -TimeoutSeconds 60 `
              -OnStarted { param($p) $tpExe.Add(@{ File = $p.StartInfo.FileName; Args = $p.StartInfo.Arguments }) }
    tc_check "TEST-NATIVE-EXIT-$($tpIds[2])" ($t2.ExitCode -eq 3 -and $t2.ProcessExit -eq 3 -and -not $t2.TimedOut -and $t2.Output -match 'TP-EXE' -and
        $tpExe.Count -eq 1 -and $tpExe[0].File -eq $cmdExe -and $tpExe[0].Args -ceq '/d /c "echo TP-EXE & exit 3"') `
        ("exit=$($t2.ExitCode) out=$($t2.Output -replace '\s+', ' ')")

    # A test that hangs: cmd.exe (root) waits for its ping child (~29 s) - a two-process tree.
    $hang = '/d /c "echo TP-STARTED & ping -n 30 -w 1000 127.0.0.1 >nul"'
    $t3 = Invoke-AvbTestProcess -Path $cmdExe -ArgumentText $hang -TimeoutSeconds 1
    $t3Gone = $t3.Termination -is [hashtable] -and @($t3.Termination.Alive).Count -eq 0
    tc_check "TEST-NATIVE-EXIT-$($tpIds[3])" ($t3.TimedOut -and $t3.ExitCode -eq -999 -and $null -eq $t3.ProcessExit -and $t3Gone -and $t3.Termination.Ok -and
        $t3.Termination.Detail -match 'root pid \d+ exited; descendants: \d+ terminated' -and $t3.Output -match 'TP-STARTED' -and
        $t3.Output -notmatch 'output capture incomplete' -and $t3.DurationSeconds -ge 1) `
        ("to=$($t3.TimedOut) exit=$($t3.ExitCode) term=$(if ($t3.Termination) { $t3.Termination.Detail }) out=$($t3.Output -replace '\s+', ' ')")

    $t4 = Invoke-AvbTestProcess -Path $cmdExe -ArgumentText $hang -TimeoutSeconds 1 -TimedOutOutEofMs 200 -TimedOutErrEofMs 200 `
              -OnTimeout { param($p) @{ Ok = $false; Detail = "test: left running (root pid $($p.Id))"; Alive = @($p.Id) } }
    $t4Alive = $null -ne (Get-Process -Id $t4.ProcessId -ErrorAction SilentlyContinue)
    $t4Stop = if ($t4Alive) { Stop-AvbProcessTree -Process (Get-Process -Id $t4.ProcessId) } else { @{ Ok = $true; Detail = 'already gone' } }
    tc_check "TEST-NATIVE-EXIT-$($tpIds[4])" ($t4.TimedOut -and $t4.ExitCode -eq -999 -and $t4Alive -and $t4Stop.Ok -and
        $t4.Termination.Detail -ceq "test: left running (root pid $($t4.ProcessId))" -and $t4.Output -match 'TP-STARTED' -and
        $t4.Output.Contains("[runner] output capture incomplete: stdout and stderr still held open by the timed-out process tree (test: left running (root pid $($t4.ProcessId))); everything received until now is kept above") -and
        $t4.DurationSeconds -lt 10) ("alive=$t4Alive cleanup=$($t4Stop.Detail) dur=$($t4.DurationSeconds) out=$($t4.Output -replace '\s+', ' ')")

    # The test exits at once; its ping child inherited the pipes (start /b) and holds them open.
    $t5 = Invoke-AvbTestProcess -Path $cmdExe -ArgumentText '/d /c "start "" /b ping -n 30 -w 1000 127.0.0.1 & echo TP-PARENT-DONE & exit 0"' -TimeoutSeconds 60 -OutEofMs 500 -ErrEofMs 300
    $t5Kids = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($t5.ProcessId)" -ErrorAction SilentlyContinue)
    foreach ($k in $t5Kids) { Stop-Process -Id ([int]$k.ProcessId) -Force -ErrorAction SilentlyContinue }
    tc_check "TEST-NATIVE-EXIT-$($tpIds[5])" (-not $t5.TimedOut -and $t5.ExitCode -eq 0 -and $t5.ProcessExit -eq 0 -and $t5Kids.Count -ge 1 -and -not $t5.OutEof -and
        $t5.Output -match 'TP-PARENT-DONE' -and
        $t5.Output -match '\[runner\] output capture incomplete: stdout( and stderr)? still held open after the test process exited \(a child holds the pipe\); everything received until now is kept above' -and
        $t5.DurationSeconds -lt 10) ("kids=$($t5Kids.Count) outEof=$($t5.OutEof) dur=$($t5.DurationSeconds) out=$($t5.Output -replace '\s+', ' ')")

    $tpParams = @{}
    foreach ($pa in (Get-Command Invoke-AvbTestProcess).ScriptBlock.Ast.Body.ParamBlock.Parameters) {
        $tpParams[$pa.Name.VariablePath.UserPath] = if ($pa.DefaultValue) { $pa.DefaultValue.Extent.Text } else { '' }
    }
    tc_check "TEST-NATIVE-EXIT-$($tpIds[6])" ($tpParams['OutEofMs'] -eq '30000' -and $tpParams['ErrEofMs'] -eq '5000' -and
        $tpParams['TimedOutOutEofMs'] -eq '3000' -and $tpParams['TimedOutErrEofMs'] -eq '1000') (($tpParams.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ' ')

    # Static (AST): one start implementation - the CI runner (Run-Tests-CI.ps1), the local executor (Run-Tests.ps1) and the
    # shared executor library both load (#486) define no stream capture of their own and start no process themselves;
    # the library calls the shared Invoke-AvbTestProcess.
    $ciOwn = @(); $ciStart = @(); $ciCalls = 0
    foreach ($rel in 'tools\test\Run-Tests-CI.ps1', 'tools\test\Run-Tests.ps1', 'tools\lib\AvbTestExecution.ps1') {
        $ciAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot $rel), [ref]$null, [ref]$null)
        $ciOwn += @($ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -match '^(New|Update|Wait)-AvbStreamCapture$|^Invoke-AvbTestProcess$' }, $true) | ForEach-Object { "${rel}: $($_.Name)" })
        $ciStart += @($ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $x.Member.Extent.Text -eq 'Start' -and
                                       $x.Expression.Extent.Text -match 'System\.Diagnostics\.Process\]$' }, $true) | ForEach-Object { "$rel line $($_.Extent.StartLineNumber)" })
        if ($rel -like 'tools\lib\*') { $ciCalls = @($ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] -and $x.GetCommandName() -eq 'Invoke-AvbTestProcess' }, $true)).Count }
    }
    tc_check "TEST-NATIVE-EXIT-$($tpIds[7])" ($ciOwn.Count -eq 0 -and $ciStart.Count -eq 0 -and $ciCalls -ge 1) `
        ("own definitions: [$($ciOwn -join ',')] Process.Start calls: [$($ciStart -join ',')] Invoke-AvbTestProcess calls in the executor library: $ciCalls")

    # 028: no time limit - a real ~3 s cmd.exe/ping tree runs to its own end, exit code and output intact, nothing terminated.
    $t6 = Invoke-AvbTestProcess -Path $cmdExe -ArgumentText '/d /c "ping -n 4 -w 1000 127.0.0.1 >nul & echo TP-UNBOUNDED-END & exit 5"' -TimeoutSeconds ([double]::PositiveInfinity)
    tc_check "TEST-NATIVE-EXIT-$($tpIds[8])" (-not $t6.TimedOut -and $null -eq $t6.Termination -and $t6.ExitCode -eq 5 -and $t6.ProcessExit -eq 5 -and
        $t6.Output -match 'TP-UNBOUNDED-END' -and $t6.OutEof -and $t6.DurationSeconds -ge 2.5) `
        ("to=$($t6.TimedOut) exit=$($t6.ExitCode) dur=$($t6.DurationSeconds) out=$($t6.Output -replace '\s+', ' ')")

    $pyScript = Join-Path $Tmp 'tp args.py'
    [System.IO.File]::WriteAllText($pyScript, "import sys`nprint('TP-PY ARGS=' + '|'.join(sys.argv[1:]) + ' TEXT=' + '\u2705')`nsys.stderr.write('TP-PY-STDERR line\n')`nsys.exit(7)`n")
    $pyStarts = [System.Collections.Generic.List[object]]::new()
    $t7 = $null; $t7Err = ''
    try { $t7 = Invoke-AvbTestProcess -Path $pyScript -Script -ArgumentText '"x y" z' -TimeoutSeconds 60 -OnStarted { param($p) $pyStarts.Add(@{ File = $p.StartInfo.FileName; Args = $p.StartInfo.Arguments }) } }
    catch { $t7Err = $_.Exception.Message }
    $pyExe = @(Get-Command -Name 'python.exe' -CommandType Application -ErrorAction SilentlyContinue) | Select-Object -First 1
    tc_check "TEST-NATIVE-EXIT-$($tpIds[9])" ($null -ne $t7 -and $t7.ExitCode -eq 7 -and $t7.ProcessExit -eq 7 -and -not $t7.TimedOut -and
        $t7.Output -match 'TP-PY ARGS=x y\|z TEXT=' -and $t7.Output.Contains([string][char]0x2705) -and $t7.Output -match 'TP-PY-STDERR line' -and
        $pyStarts.Count -eq 1 -and $null -ne $pyExe -and $pyStarts[0].File -eq $pyExe.Source -and
        $pyStarts[0].Args -ceq ('-B -X utf8 "{0}" "x y" z' -f $pyScript)) `
        ("error=[$t7Err] python=[$(if ($pyExe) { $pyExe.Source })] start=[$(if ($pyStarts.Count) { "$($pyStarts[0].File) $($pyStarts[0].Args)" })] exit=$(if ($t7) { $t7.ExitCode }) out=$(if ($t7) { $t7.Output -replace '\s+', ' ' })")

    $txtScript = Join-Path $Tmp 'tp.txt'; [System.IO.File]::WriteAllText($txtScript, "exit 0`n")
    $t8 = $null; $t8Err = ''; $t8Starts = [System.Collections.Generic.List[int]]::new()
    try { $t8 = Invoke-AvbTestProcess -Path $txtScript -Script -TimeoutSeconds 60 -OnStarted { param($p) $t8Starts.Add($p.Id) } } catch { $t8Err = $_.Exception.Message }
    tc_check "TEST-NATIVE-EXIT-$($tpIds[10])" ($null -eq $t8 -and $t8Starts.Count -eq 0 -and $t8Err -match 'no interpreter' -and $t8Err -match '\.txt') `
        ("started=$($t8Starts.Count) error=[$t8Err] result=$(if ($t8) { "exit $($t8.ExitCode)" })")
}

Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-NATIVE-EXIT: exit codes are lost or misreported across script boundaries" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-NATIVE-EXIT: exit codes survive nested PowerShell / native execution" -ForegroundColor Green
exit 0
