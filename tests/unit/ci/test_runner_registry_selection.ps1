# test_runner_registry_selection.ps1
# TEST-RUNNER-REGISTRY-*: tools/test/Run-Tests-CI.ps1 -Suite selects its entries from tests/Registry.json through the shared
# reader (tools/lib/AvbTestRegistry.ps1).
# Verifies: #486 (REQ-F-TEST-REGISTRY-001)
# Architecture: #552 (ADR-TEST-REGISTRY-001: one shared reader for every registry consumer)
#
# Behavioral, through the real -Suite entry point of a copy of the runner in an isolated checkout under %TEMP%.  The
# checkout holds the runner, its libraries and its own tests/Registry.json; that registry alone declares two suites the
# repository does not have.  Their entries are two ordered variants of one harmless logging script (writes its argument
# vector to a file inside the checkout and exits 0; no driver, no device, no service, no adapter).  One argument contains
# a space; one variant is also a member of the second suite.  Observed per suite: the calls of the script, in order, with
# their argument vectors.  A suite the registry does not declare, and a registry with a reader finding, must stop the run
# before the first test starts, with a diagnostic.  Hardware-independent suite only: nothing here reaches a Hardware*
# path, so this is no hardware evidence.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-RUNNER-REGISTRY: Run-Tests-CI.ps1 -Suite selects from tests/Registry.json" -ForegroundColor Cyan

$Tmp  = Join-Path $env:TEMP ("avb-runner-registry-{0}" -f (Get-Random))
$Tree = Join-Path $Tmp 'checkout'
try {
    foreach ($d in 'tools\test', 'tools\lib', 'tests\probe', 'src', 'include') { New-Item -ItemType Directory -Path (Join-Path $Tree $d) -Force | Out-Null }
    foreach ($f in 'Run-Tests-CI.ps1', 'Convert-Logs-To-JUnit.ps1') { Copy-Item (Join-Path $RepoRoot "tools\test\$f") (Join-Path $Tree "tools\test\$f") }
    foreach ($f in 'TestVerdict.ps1', 'NativeExit.ps1', 'SourceDigest.ps1', 'HilLock.ps1', 'PhcRestoration.ps1', 'AvbTestRegistry.ps1') {
        Copy-Item (Join-Path $RepoRoot "tools\lib\$f") (Join-Path $Tree "tools\lib\$f")
    }
    # The lifecycle snapshot queries the installed driver; the isolated checkout has none to observe.
    "function Get-AvbLifecycleSnapshot { return `$null }`r`nfunction Write-LifecycleDiff { param(`$Before, `$After, `$Label) return `$false }" |
        Set-Content (Join-Path $Tree 'tools\lib\Lib-AvbLifecycle.ps1') -Encoding UTF8
    Copy-Item (Join-Path $RepoRoot 'src\avb_integration_fixed.c') (Join-Path $Tree 'src\avb_integration_fixed.c')
    Copy-Item (Join-Path $RepoRoot 'include\intel_pci_ids.h')     (Join-Path $Tree 'include\intel_pci_ids.h')
    $CallLog = Join-Path $Tree 'probe-calls.jsonl'
    # The harmless test script: one JSON line per call with its argument vector.
    "`$line = ConvertTo-Json -Compress -InputObject @{ args = @(`$args) }`r`nAdd-Content -LiteralPath (Join-Path (Split-Path (Split-Path `$PSScriptRoot -Parent) -Parent) 'probe-calls.jsonl') -Value `$line -Encoding UTF8`r`nWrite-Host '  [PASS] TEST-PROBE-001: called'`r`nexit 0" |
        Set-Content (Join-Path $Tree 'tests\probe\probe_logger.ps1') -Encoding UTF8

    $script = 'tests/probe/probe_logger.ps1'
    # Variant A is listed first in the file but ordered second in ProbeOrdered; it is also the only member of ProbeSecond.
    $varA = [ordered]@{ id = "ps1:$script two-words"; runnerKey = "ps1:$script two-words"; arguments = @('--label', 'two words')
                        suiteMemberships = @([ordered]@{ suiteId = 'ProbeOrdered'; disposition = 'scheduled'; order = 2 }, [ordered]@{ suiteId = 'ProbeSecond'; disposition = 'scheduled'; order = 1 })
                        executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [ordered]@{ issueRefs = @(486) } }
    $varB = [ordered]@{ id = "ps1:$script plain"; runnerKey = "ps1:$script plain"; arguments = @('--label', 'plain')
                        suiteMemberships = @([ordered]@{ suiteId = 'ProbeOrdered'; disposition = 'scheduled'; order = 1 })
                        executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [ordered]@{ issueRefs = @(486) } }
    function Write-IsoRegistry([object[]]$Invocations, [object[]]$ExtraSuites = @()) {
        $reg = [ordered]@{ schemaVersion = 1
            suites = @(@([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'ProbeOrdered'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'ProbeSecond'; defaultTimeoutSeconds = 60 }) + @($ExtraSuites))
            programs = @([ordered]@{ id = $script; kind = 'script'; script = $script; invocations = @($Invocations) }) }
        [System.IO.File]::WriteAllText((Join-Path $Tree 'tests\Registry.json'), (ConvertTo-Json -InputObject $reg -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    }
    function Invoke-IsoRunner([string]$Suite, [string]$Name) {
        if (Test-Path -LiteralPath $CallLog) { Remove-Item -LiteralPath $CallLog -Force }
        $dir = Join-Path $Tmp $Name; New-Item -ItemType Directory -Path (Join-Path $dir 'logs') -Force | Out-Null
        $wrapper = Join-Path $dir 'wrapper.ps1'
        @('foreach ($k in ''GITHUB_ACTIONS'', ''GITHUB_ENV'', ''AVB_HIL_EXPECTED_REVISION'', ''AVB_TEST_SANDBOX'', ''AVB_HIL_TARGET_DID'') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }',
          '$ErrorActionPreference = ''Stop''; $global:LASTEXITCODE = $null',
          # A parameter binding error is no runner exit code: 98.  A runner that ends without one: 97 (never success).
          ("try {{ & '{0}' -Suite '{1}' -Configuration Debug -LogsDir '{2}' -ResultsJson '{3}' }} catch {{ Write-Host ""[WRAPPER] runner call failed: `$_""; exit 98 }}" -f (Join-Path $Tree 'tools\test\Run-Tests-CI.ps1'), $Suite, (Join-Path $dir 'logs'), (Join-Path $dir 'results.json')),
          'if ($null -eq $global:LASTEXITCODE) { exit 97 }; exit $global:LASTEXITCODE') | Set-Content -LiteralPath $wrapper -Encoding UTF8
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'; $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$wrapper`""
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false; $psi.WorkingDirectory = $dir
        $p = [System.Diagnostics.Process]::Start($psi)
        $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit(120000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT'; Calls = @(); Started = 0 } }
        $out = $o.Result + "`n" + $e.Result
        $calls = @(if (Test-Path -LiteralPath $CallLog) { Get-Content -LiteralPath $CallLog -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { ,[string[]]@((ConvertFrom-Json $_).args) } })
        $started = @($out -split "`n" | Where-Object { $_ -match '^\s*=> ' }).Count
        return @{ Exit = $p.ExitCode; Out = $out; Calls = $calls; Started = $started }
    }
    function Format-Calls($Calls) { return ((@($Calls) | ForEach-Object { '[' + ((@($_) | ForEach-Object { "'$_'" }) -join ', ') + ']' }) -join ' ') }
    function Tail([string]$Out) { return ((($Out -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 6) -join ' | ') }

    # --- 001/002: the suites declared only in the isolated registry ------------------------------------------------
    Write-IsoRegistry @($varA, $varB)
    $r1 = Invoke-IsoRunner 'ProbeOrdered' 'ordered'
    $exp1 = "['--label', 'plain'] ['--label', 'two words']"
    tc_check 'TEST-RUNNER-REGISTRY-001-registry-suite-runs-its-variants-in-order-once-each-with-argument-boundaries' `
        (($r1.Exit -eq 0) -and ((Format-Calls $r1.Calls) -ceq $exp1)) `
        ("exit {0}; calls {1} (expected {2}); {3}" -f $r1.Exit, (Format-Calls $r1.Calls), $exp1, (Tail $r1.Out))
    $r2 = Invoke-IsoRunner 'ProbeSecond' 'second'
    $exp2 = "['--label', 'two words']"
    tc_check 'TEST-RUNNER-REGISTRY-002-second-membership-selects-only-its-variant' `
        (($r2.Exit -eq 0) -and ((Format-Calls $r2.Calls) -ceq $exp2)) `
        ("exit {0}; calls {1} (expected {2}); {3}" -f $r2.Exit, (Format-Calls $r2.Calls), $exp2, (Tail $r2.Out))

    # --- 003: a suite the registry does not declare ----------------------------------------------------------------
    $r3 = Invoke-IsoRunner 'ProbeUndeclared' 'undeclared'
    tc_check 'TEST-RUNNER-REGISTRY-003-undeclared-suite-stops-before-the-first-test-with-diagnostic' `
        (($r3.Exit -ne 0) -and $r3.Calls.Count -eq 0 -and $r3.Started -eq 0 -and $r3.Out -match "ProbeUndeclared" -and $r3.Out -match 'Registry\.json') `
        ("exit {0}; calls {1}; started {2}; {3}" -f $r3.Exit, $r3.Calls.Count, $r3.Started, (Tail $r3.Out))

    # --- 004: a registry with a reader finding (membership in an undeclared suite) ------------------------------------
    $bad = [ordered]@{}; foreach ($k in $varB.Keys) { $bad[$k] = $varB[$k] }
    $bad.suiteMemberships = @([ordered]@{ suiteId = 'ProbeOrdered'; disposition = 'scheduled'; order = 1 }, [ordered]@{ suiteId = 'NoSuchSuite'; disposition = 'scheduled'; order = 1 })
    Write-IsoRegistry @($varA, $bad)
    $r4 = Invoke-IsoRunner 'ProbeOrdered' 'invalid'
    tc_check 'TEST-RUNNER-REGISTRY-004-invalid-registry-stops-before-the-first-test-with-the-finding' `
        (($r4.Exit -ne 0) -and $r4.Calls.Count -eq 0 -and $r4.Started -eq 0 -and $r4.Out -match "membership in undefined suite 'NoSuchSuite'") `
        ("exit {0}; calls {1}; started {2}; {3}" -f $r4.Exit, $r4.Calls.Count, $r4.Started, (Tail $r4.Out))
    # --- 005-007: PR #551 review (r4854548332, r4854548396, r4854548458) ----------------------------------------------
    # 005: arguments that are no array of strings (here null) are a reader finding: the run stops before the first test, so
    # the script is never started without its registered mode.
    $nul = [ordered]@{}; foreach ($k in $varB.Keys) { $nul[$k] = $varB[$k] }
    $nul.arguments = $null
    Write-IsoRegistry @($varA, $nul)
    $r5 = Invoke-IsoRunner 'ProbeOrdered' 'nullargs'
    tc_check 'TEST-RUNNER-REGISTRY-005-arguments-not-an-array-of-strings-stops-before-the-first-test' `
        (($r5.Exit -ne 0) -and $r5.Calls.Count -eq 0 -and $r5.Started -eq 0 -and $r5.Out -match "invocation 'ps1:tests/probe/probe_logger\.ps1 plain'[^
]*arguments") `
        ("exit {0}; calls {1}; started {2}; {3}" -f $r5.Exit, (Format-Calls $r5.Calls), $r5.Started, (Tail $r5.Out))
    # 006: -Suite is matched case-insensitively, as before the registry (ValidateSet, suite switch).
    Write-IsoRegistry @($varA, $varB)
    $r6 = Invoke-IsoRunner 'probeordered' 'casefold'
    tc_check 'TEST-RUNNER-REGISTRY-006-suite-name-is-matched-case-insensitively' `
        (($r6.Exit -eq 0) -and ((Format-Calls $r6.Calls) -ceq $exp1)) `
        ("exit {0}; calls {1} (expected {2}); {3}" -f $r6.Exit, (Format-Calls $r6.Calls), $exp1, (Tail $r6.Out))
    # 007: a derived suite whose parts overlap runs the shared invocation once, at its first position; the two variants of the
    # one script stay two entries.
    Write-IsoRegistry @($varA, $varB) @([ordered]@{ id = 'ProbeBoth'; defaultTimeoutSeconds = 60; derivedFrom = @('ProbeOrdered', 'ProbeSecond') })
    $r7 = Invoke-IsoRunner 'ProbeBoth' 'derived'
    tc_check 'TEST-RUNNER-REGISTRY-007-derived-suite-runs-an-overlapping-invocation-once-at-its-first-position' `
        (($r7.Exit -eq 0) -and ((Format-Calls $r7.Calls) -ceq $exp1)) `
        ("exit {0}; calls {1} (expected {2}); {3}" -f $r7.Exit, (Format-Calls $r7.Calls), $exp1, (Tail $r7.Out))
} finally {
    Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-RUNNER-REGISTRY: the runner's suite selection does not follow tests/Registry.json" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-RUNNER-REGISTRY: the runner selects suite entries from tests/Registry.json" -ForegroundColor Green
exit 0
