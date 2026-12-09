# test_regs_configuration_context.ps1
# TEST-REGS-CFG-*: the build configuration of the REGS verification scripts comes from the run context (#486, ADR #552).
#
# Contract under test (offline; nothing is built, installed or executed against hardware):
#   - an executor states the configuration of its run in the environment variable AVB_DRIVER_BUILD for every test process
#     it starts (tools/test/Run-Tests-CI.ps1 already does; tools/test/Run-Tests.ps1 does it before its first test start);
#   - Test-REGS-001-BuildVerification.ps1 and Test-REGS-003-RegisterConstantVerification.ps1 use, in this precedence:
#     an explicit -Configuration, else AVB_DRIVER_BUILD, else Debug (the former fixed default);
#   - a configuration from the environment is validated like the parameter (Debug | Release): any other value is refused
#     with exit 1 and a diagnostic that names AVB_DRIVER_BUILD - REGS-001 then never starts the build;
#   - an explicit invalid -Configuration is still refused by the parameter validation.
# Each script runs as a copy in an isolated fixture tree: REGS-001 against a stub tools\build\Build-Driver.ps1 that
# records the configuration it was started with; REGS-003 against a build output that exists for Release only, so the
# configuration in effect decides the verdict.  The Run-Tests.ps1 check is a static syntax-tree check.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$Regs001   = Join-Path $RepoRoot 'tests\verification\regs\Test-REGS-001-BuildVerification.ps1'
$Regs003   = Join-Path $RepoRoot 'tests\verification\regs\Test-REGS-003-RegisterConstantVerification.ps1'
$RunTests  = Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-REGS-CFG: REGS verification configuration from the run context" -ForegroundColor Cyan

$Tmp = Join-Path $env:TEMP ("regs_cfg_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

# Fixture tree: <tree>\tests\verification\regs\<script> (the script's repository root is three levels up).
function New-RegsTree([string]$Name, [string]$Script) {
    $tree = Join-Path $Tmp $Name
    $dir = Join-Path $tree 'tests\verification\regs'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Copy-Item -LiteralPath $Script -Destination $dir
    return $tree
}

# One run in its own process.  $EnvValue $null = AVB_DRIVER_BUILD absent.  Returns exit code and output.
function Invoke-Regs([string]$Path, [string[]]$ArgList, $EnvValue) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $q = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Path`"") + @($ArgList)
    $psi.Arguments = $q -join ' '
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    if ($psi.EnvironmentVariables.ContainsKey('AVB_DRIVER_BUILD')) { $psi.EnvironmentVariables.Remove('AVB_DRIVER_BUILD') }
    if ($null -ne $EnvValue) { $psi.EnvironmentVariables['AVB_DRIVER_BUILD'] = [string]$EnvValue }
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    return @{ Exit = $p.ExitCode; Out = ($out + $errTask.Result) }
}

function Get-CfgLine([string]$Out) { $m = [regex]::Match($Out, '(?m)^Configuration: (\S+)'); if ($m.Success) { return $m.Groups[1].Value } return '<none>' }

try {
    # ---- REGS-001: the configuration handed to the build ----------------------------------------------------------
    $t1 = New-RegsTree 'regs001' $Regs001
    $calls = Join-Path $t1 'build-calls.txt'
    New-Item -ItemType Directory -Path (Join-Path $t1 'tools\build') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $t1 'tools\build\Build-Driver.ps1') -Encoding ASCII -Value @"
param([string]`$Configuration)
Add-Content -LiteralPath '$calls' -Value "build `$Configuration"
exit 0
"@
    $s1 = Join-Path $t1 'tests\verification\regs\Test-REGS-001-BuildVerification.ps1'
    $cases1 = @(
        @{ Id = 'TEST-REGS-CFG-001-regs001-release-from-environment';          Args = @();                          Env = 'Release'; Want = 'Release' },
        @{ Id = 'TEST-REGS-CFG-002-regs001-explicit-parameter-wins';            Args = @('-Configuration', 'Debug'); Env = 'Release'; Want = 'Debug' },
        @{ Id = 'TEST-REGS-CFG-003-regs001-debug-fallback-without-context';     Args = @();                          Env = $null;     Want = 'Debug' }
    )
    foreach ($c in $cases1) {
        Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
        $r = Invoke-Regs $s1 $c.Args $c.Env
        $built = if (Test-Path -LiteralPath $calls) { (@(Get-Content -LiteralPath $calls) -join ' / ') } else { '<no build started>' }
        tc_check $c.Id ((Get-CfgLine $r.Out) -ceq $c.Want -and $built -ceq "build $($c.Want)") ("configuration line '{0}', build calls '{1}' (expected {2}); exit {3}" -f (Get-CfgLine $r.Out), $built, $c.Want, $r.Exit)
    }
    Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
    $r = Invoke-Regs $s1 @() 'Bogus'
    $built = Test-Path -LiteralPath $calls
    tc_check 'TEST-REGS-CFG-004-regs001-invalid-context-refused-before-build' (($r.Exit -eq 1) -and -not $built -and ($r.Out -match 'AVB_DRIVER_BUILD') -and ($r.Out -match "'Bogus'")) ("exit {0}, build started {1}; output tail: {2}" -f $r.Exit, $built, (($r.Out -split "`n" | Select-Object -Last 4) -join ' | '))
    Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
    $r = Invoke-Regs $s1 @('-Configuration', 'Bogus') 'Release'
    $built = Test-Path -LiteralPath $calls
    tc_check 'TEST-REGS-CFG-005-regs001-invalid-parameter-still-refused' (($r.Exit -ne 0) -and -not $built) ("exit {0}, build started {1}" -f $r.Exit, $built)

    # ---- REGS-003: the configuration decides which build output is verified ----------------------------------------
    $t3 = New-RegsTree 'regs003' $Regs003
    $rel = Join-Path $t3 'build\tools\avb_test\x64\Release'
    New-Item -ItemType Directory -Path $rel -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $rel 'test_register_constants.obj') -Value 'marker' -Encoding ASCII
    $s3 = Join-Path $t3 'tests\verification\regs\Test-REGS-003-RegisterConstantVerification.ps1'
    $cases3 = @(
        @{ Id = 'TEST-REGS-CFG-006-regs003-release-from-environment';      Args = @();                          Env = 'Release'; Want = 'Release'; Exit = 0 },
        @{ Id = 'TEST-REGS-CFG-007-regs003-explicit-parameter-wins';        Args = @('-Configuration', 'Debug'); Env = 'Release'; Want = 'Debug';   Exit = 1 },
        @{ Id = 'TEST-REGS-CFG-008-regs003-debug-fallback-without-context'; Args = @();                          Env = $null;     Want = 'Debug';   Exit = 1 }
    )
    foreach ($c in $cases3) {
        $r = Invoke-Regs $s3 $c.Args $c.Env
        $verified = [regex]::Match($r.Out, 'avb_test\\x64\\(Debug|Release)\\test_register_constants\.obj').Groups[1].Value
        tc_check $c.Id ((Get-CfgLine $r.Out) -ceq $c.Want -and $r.Exit -eq $c.Exit -and $verified -ceq $c.Want) ("configuration line '{0}', verified output '{1}', exit {2} (expected {3}, exit {4})" -f (Get-CfgLine $r.Out), $verified, $r.Exit, $c.Want, $c.Exit)
    }
    $r = Invoke-Regs $s3 @() 'Bogus'
    tc_check 'TEST-REGS-CFG-009-regs003-invalid-context-refused' (($r.Exit -eq 1) -and ($r.Out -match 'AVB_DRIVER_BUILD') -and ($r.Out -match "'Bogus'") -and ($r.Out -notmatch 'Verifying build output')) ("exit {0}; output tail: {1}" -f $r.Exit, (($r.Out -split "`n" | Select-Object -Last 4) -join ' | '))
    $r = Invoke-Regs $s3 @('-Configuration', 'Bogus') 'Release'
    tc_check 'TEST-REGS-CFG-010-regs003-invalid-parameter-still-refused' (($r.Exit -ne 0) -and ($r.Out -notmatch 'Verifying build output')) ("exit {0}" -f $r.Exit)

    # ---- Run-Tests.ps1 states its configuration before its first test start (static syntax-tree check) -------------
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($RunTests, [ref]$null, [ref]$null)
    $top = @($ast.EndBlock.Statements)
    $set = -1; $first = -1
    for ($i = 0; $i -lt $top.Count; $i++) {
        $s = $top[$i]
        if ($set -lt 0 -and $s -is [System.Management.Automation.Language.AssignmentStatementAst] -and $s.Left.Extent.Text -ceq '$env:AVB_DRIVER_BUILD' -and $s.Right.Extent.Text -ceq '$Configuration') { $set = $i }
        if ($first -lt 0 -and $s.Extent.Text -match '(?m)^\s*(if|foreach|elseif)?.*\b(Invoke-AvbDispatch|Invoke-AvbStaticVerification)\b' -and $s -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $first = $i }
    }
    tc_check 'TEST-REGS-CFG-011-run-tests-states-configuration-before-first-test (static)' ($set -ge 0 -and $first -ge 0 -and $set -lt $first) ("top-level assignment `$env:AVB_DRIVER_BUILD = `$Configuration at statement {0}, first test start at statement {1}" -f $set, $first)
} finally {
    Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { exit 1 }
exit 0
