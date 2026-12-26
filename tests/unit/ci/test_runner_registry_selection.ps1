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
# before the first test starts, with a diagnostic.  Cases 008-016 select registered invocations with a safety class
# through free, explicit (-Tests) and derived selections in the runner's sandbox mode (AVB_TEST_SANDBOX=1: adapter state
# from a JSON file, harmless fake scripts outside the checkout); they prove the runner's dispatch decisions, and nothing
# here is hardware evidence.  Cases 018-019 prove that the runner's per-test policy (safety class, fixed and per-adapter
# timeouts) is the registry's executionPolicy through the shared reader and no table of its own (#486; #132).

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
    foreach ($f in 'TestVerdict.ps1', 'NativeExit.ps1', 'SourceDigest.ps1', 'ArtifactProvenance.ps1', 'HilLock.ps1', 'PhcRestoration.ps1', 'AvbTestRegistry.ps1', 'AvbTestExecution.ps1', 'AvbTestReport.ps1') {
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
    # 017: a suite declared only in the registry runs with its declared defaultTimeoutSeconds (45 s, not the runner's former
    # 120 s fallback; PR #551 review r4854548256): the runner logs the effective per-test timeout in its banner.
    $varC = [ordered]@{}; foreach ($k in $varB.Keys) { $varC[$k] = $varB[$k] }
    $varC.suiteMemberships = @(@($varB.suiteMemberships) + [ordered]@{ suiteId = 'OptProbe'; disposition = 'scheduled'; order = 1 })
    Write-IsoRegistry @($varA, $varC) @([ordered]@{ id = 'OptProbe'; defaultTimeoutSeconds = 45 })
    $r17 = Invoke-IsoRunner 'OptProbe' 'optprobe'
    $to17 = [regex]::Match($r17.Out, 'Timeout/test\s*:\s*(\d+)s').Groups[1].Value
    tc_check 'TEST-RUNNER-REGISTRY-017-registry-only-suite-runs-its-probe-with-the-declared-default-timeout' `
        (($r17.Exit -eq 0) -and ((Format-Calls $r17.Calls) -ceq "['--label', 'plain']") -and $to17 -eq '45') `
        ("exit {0}; calls {1}; effective timeout '{2}' s (expected 45); {3}" -f $r17.Exit, (Format-Calls $r17.Calls), $to17, (Tail $r17.Out))

    # 018: the per-test timeouts of a registered invocation come from its executionPolicy in the registry, through the
    # shared reader (#486, ADR #552; #132: no per-test table in an executor).  Two argument variants of one script, declared
    # only in this checkout's registry: 'two words' with fixedTimeoutSeconds 97, 'plain' with perAdapterTimeout Seconds 83
    # (an offline suite enumerates no adapter: one unit).  Observed through the real -Suite entry point: both variants run in
    # registry order with their argument vectors, and the runner logs each effective per-test timeout against the suite's 45 s.
    $polA = [ordered]@{}; foreach ($k in $varA.Keys) { $polA[$k] = $varA[$k] }
    $polA.suiteMemberships = @([ordered]@{ suiteId = 'PolProbe'; disposition = 'scheduled'; order = 2 })
    $polA.executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = 97; perAdapterTimeout = $null }
    $polB = [ordered]@{}; foreach ($k in $varB.Keys) { $polB[$k] = $varB[$k] }
    $polB.suiteMemberships = @([ordered]@{ suiteId = 'PolProbe'; disposition = 'scheduled'; order = 1 })
    $polB.executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = [ordered]@{ Seconds = 83 } }
    Write-IsoRegistry @($polA, $polB) @([ordered]@{ id = 'PolProbe'; defaultTimeoutSeconds = 45 })
    $r18 = Invoke-IsoRunner 'PolProbe' 'polprobe'
    $exp18 = "['--label', 'plain'] ['--label', 'two words']"
    # The runner names the script, not the variant, in its timeout notes; each note is bound to its item through the item
    # banner '=> <program> <argument text>' that opens every item (Run-Tests-CI.ps1) - the notes of an item follow it before
    # the next banner.  Expected per started variant, in run order: its own effective timeout, the per-adapter note only for
    # 'plain'.
    $blk18 = [ordered]@{}; $cur18 = $null
    foreach ($ln in ($r18.Out -split "`r?`n")) {
        if ($ln -match '^\s*=> probe_logger\.ps1 (.+?)\s*$') { $cur18 = $Matches[1]; $blk18[$cur18] = @(); continue }
        if ($null -ne $cur18 -and $ln -match 'probe_logger\.ps1 (per-test timeout \d+s \(suite 45s\)|timeout budget per adapter)') { $blk18[$cur18] += $Matches[1] }
    }
    $got18 = (@($blk18.Keys | ForEach-Object { "[$_] $($blk18[$_] -join ' + ')" }) -join ' | ')
    $want18 = '[--label plain] per-test timeout 83s (suite 45s) + timeout budget per adapter | [--label "two words"] per-test timeout 97s (suite 45s)'
    $fix18 = $got18 -ceq $want18
    tc_check 'TEST-RUNNER-REGISTRY-018-per-test-timeouts-of-argument-variants-come-from-the-registry' `
        (($r18.Exit -eq 0) -and ((Format-Calls $r18.Calls) -ceq $exp18) -and $fix18) `
        ("exit {0}; calls {1} (expected {2}); notes per item {3} (expected {4}); timeout lines: {5}" -f $r18.Exit, (Format-Calls $r18.Calls), $exp18, $got18, $want18,
         ((@($r18.Out -split "`n" | Where-Object { $_ -match '(?i)timeout' }) | ForEach-Object { $_.Trim() }) -join ' | '))

    # 019: the runner's policy tables are the registry's executionPolicy and nothing else (#486; #132: no mirrored table).
    # The runner's own top-level statements for $RegistryRead, $HilTestSafety, $HilTestTimeoutSeconds and
    # $HilTestTimeoutPerAdapter are taken from its syntax tree and evaluated in a separate process with this checkout's reader
    # and registry, in which the safety class (Unsafe), the fixed timeout (97 s) and the per-adapter timeout (83 s, at most
    # 2 adapters) exist only here.  Each table must hold exactly the registered entry with its value: a table kept in the
    # runner shows as a missing value or as an entry the registry does not have.
    $polA.executionPolicy = [ordered]@{ safetyClass = 'Unsafe'; fixedTimeoutSeconds = 97; perAdapterTimeout = $null }
    $polB.executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = [ordered]@{ Seconds = 83; MaxAdapters = 2 } }
    Write-IsoRegistry @($polA, $polB) @([ordered]@{ id = 'PolProbe'; defaultTimeoutSeconds = 45 })
    # The statements are direct statements of the run start (Start-AvbTestRun) of the shared executor both runners load
    # (#486); there they set the run's module script scope, in the probe below its script scope.
    $ciAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Tree 'tools\lib\AvbTestExecution.ps1'), [ref]$null, [ref]$null)
    $startFn = $ciAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -ceq 'Start-AvbTestRun' }, $true)
    $stm = @(if ($startFn) { foreach ($n in 'RegistryRead', 'HilTestSafety', 'HilTestTimeoutSeconds', 'HilTestTimeoutPerAdapter') {
        @($startFn.Body.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -ceq "`$script:$n" }) | ForEach-Object { $_.Extent.Text } } })
    $probe19 = Join-Path $Tmp 'policy19.ps1'
    $out19 = Join-Path $Tmp 'policy19.json'
    @('$ErrorActionPreference = ''Stop''', ('. ''{0}''' -f (Join-Path $Tree 'tools\lib\AvbTestRegistry.ps1').Replace("'", "''"))) + $stm + @(
      '$pa = [ordered]@{}; foreach ($k in @($HilTestTimeoutPerAdapter.Keys)) { $v = $HilTestTimeoutPerAdapter[$k]; $pa[[string]$k] = (@(@($v.Keys) | Sort-Object | ForEach-Object { "$_=$($v[$_])" }) -join '';'') }',
      '$o = [ordered]@{ Safety = [ordered]@{}; Fixed = [ordered]@{}; PerAdapter = $pa }',
      'foreach ($k in @($HilTestSafety.Keys | Sort-Object)) { $o.Safety[[string]$k] = [string]$HilTestSafety[$k] }',
      'foreach ($k in @($HilTestTimeoutSeconds.Keys)) { $o.Fixed[[string]$k] = [int]$HilTestTimeoutSeconds[$k] }',
      ('[System.IO.File]::WriteAllText(''{0}'', (ConvertTo-Json -InputObject $o -Depth 5 -Compress))' -f $out19.Replace("'", "''"))) |
        Set-Content -LiteralPath $probe19 -Encoding UTF8
    $e19 = & powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File $probe19 2>&1 | Out-String
    $got19 = if (Test-Path -LiteralPath $out19) { [System.IO.File]::ReadAllText($out19) } else { "(no result: $($e19.Trim()))" }
    $keyA = "ps1:$script two-words"; $keyB = "ps1:$script plain"
    $exp19 = ConvertTo-Json -Compress -Depth 5 -InputObject ([ordered]@{ Safety = [ordered]@{ $keyA = 'Unsafe' }; Fixed = [ordered]@{ $keyA = 97 }; PerAdapter = [ordered]@{ $keyB = 'MaxAdapters=2;Seconds=83' } })
    tc_check 'TEST-RUNNER-REGISTRY-019-runner-policy-tables-are-the-registry-execution-policy' `
        (($stm.Count -eq 4) -and ($got19 -ceq $exp19)) `
        ("{0} of 4 runner statements found; tables {1} (expected {2})" -f $stm.Count, $(if ($got19.Length -gt 400) { $got19.Substring(0, 400) + '...' } else { $got19 }), $exp19)

    # 020: the shared reader selects the members of an informational set (informationalMemberships.setId) in set order,
    #      independent of suite membership (#486: Run-Tests.ps1 -Quick; registration is not suite membership).  The model
    #      exists only here and is valid: set Quick holds, in registry order, 'two words' (order 2, also in a suite),
    #      'plain' (order 1, NO suite), 'unsafe' (order 3, Unsafe, no suite) and 'tie' (order 3, after 'unsafe' in the
    #      registry).  Expected: plain, two-words, unsafe, tie - equal orders keep registry order, every argument boundary
    #      kept, the safety class reported and never a filter; the set id is matched exactly ('quick' selects nothing), an
    #      absent set selects nothing, set Other selects only its member.
    . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
    $mk20 = { param([string]$Key, [string[]]$A, [object[]]$Suites, [object[]]$Sets, $Class)
        [ordered]@{ id = $Key; runnerKey = $Key; arguments = @($A); suiteMemberships = @($Suites)
                    executionPolicy = [ordered]@{ safetyClass = $Class; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @($Sets); traceability = [ordered]@{ issueRefs = @(486) } } }
    $k20 = @{ two = "ps1:$script two-words"; plain = "ps1:$script plain"; unsafe = "ps1:$script unsafe"; tie = "ps1:$script tie"; other = "ps1:$script other" }
    $m20 = [ordered]@{ schemaVersion = 1; suites = @([ordered]@{ id = 'ProbeOrdered'; defaultTimeoutSeconds = 60 })
        programs = @([ordered]@{ id = $script; kind = 'script'; script = $script; invocations = @(
            (& $mk20 $k20.two @('--label', 'two words') @([ordered]@{ suiteId = 'ProbeOrdered'; disposition = 'scheduled'; order = 1 }) @([ordered]@{ setId = 'Quick'; order = 2 }) $null),
            (& $mk20 $k20.plain @('--label', 'plain') @() @([ordered]@{ setId = 'Quick'; order = 1 }) $null),
            (& $mk20 $k20.unsafe @('--label', 'unsafe') @() @([ordered]@{ setId = 'Quick'; order = 3 }) 'Unsafe'),
            (& $mk20 $k20.tie @('--label', 'tie') @() @([ordered]@{ setId = 'Quick'; order = 3 }) $null),
            (& $mk20 $k20.other @('--label', 'other') @() @([ordered]@{ setId = 'Other'; order = 1 }) $null)) }) }
    $model20 = ConvertTo-Json -InputObject $m20 -Depth 20 | ConvertFrom-Json
    $w20 = @()
    $v20 = Test-AvbTestRegistry $model20
    foreach ($k in @($v20.Keys)) { foreach ($f in @($v20[$k])) { $w20 += "fixture model invalid: ${k}: $f" } }
    if (-not (Get-Command Get-AvbTestSetSelection -ErrorAction SilentlyContinue)) { $w20 += 'Get-AvbTestSetSelection is not defined by the shared reader' }
    else {
        $q = Get-AvbTestSetSelection -Registry $model20 -Set 'Quick'
        $got = (@($q.Members) | ForEach-Object { $_.RunnerKey }) -join ','
        $want = ($k20.plain, $k20.two, $k20.unsafe, $k20.tie) -join ','
        if ($got -cne $want) { $w20 += "Quick members [$got], expected [$want]" }
        $two = @($q.Members | Where-Object { $_.RunnerKey -ceq $k20.two })
        if ($two.Count -ne 1 -or (@($two[0].Arguments) -join '|') -cne '--label|two words' -or @($two[0].Suites) -join ',' -cne 'ProbeOrdered') { $w20 += "two-words row: $(if ($two.Count) { "args [$(@($two[0].Arguments) -join '|')] suites [$(@($two[0].Suites) -join ',')]" } else { 'missing' })" }
        $uns = @($q.Members | Where-Object { $_.RunnerKey -ceq $k20.unsafe })
        if ($uns.Count -ne 1 -or $uns[0].SafetyClass -cne 'Unsafe' -or @($uns[0].Suites).Count -ne 0 -or $uns[0].Kind -cne 'script' -or $uns[0].Script -cne $script) { $w20 += 'unsafe row: class/suites/kind/script not as registered' }
        if (@((Get-AvbTestSetSelection -Registry $model20 -Set 'quick').Members).Count -ne 0) { $w20 += "set 'quick' selected members (the set id is matched exactly)" }
        if (@((Get-AvbTestSetSelection -Registry $model20 -Set 'Absent').Members).Count -ne 0) { $w20 += 'an absent set selected members' }
        $oth = (@((Get-AvbTestSetSelection -Registry $model20 -Set 'Other').Members) | ForEach-Object { $_.RunnerKey }) -join ','
        if ($oth -cne $k20.other) { $w20 += "Other members [$oth]" }
    }
    tc_check 'TEST-RUNNER-REGISTRY-020-informational-set-members-in-set-order-independent-of-suite-membership' ($w20.Count -eq 0) ($w20 -join '; ')

    # --- 008-016: hardware execution path from validated metadata (PR #551 review r4854548116, r4854548502) ----------
    # A registered invocation with a safety class needs hardware wherever it is selected: a free suite name, an explicit
    # -Tests list or a derived suite takes the hardware path (provenance, safety class, ownership, target selection, state
    # check, mandatory verdicts) for it, and an additional suite membership neither stops it nor makes it optional.  The
    # documented offline exception stays: an invocation scheduled in Unit or Integration (test_ioctl_abi) runs offline when
    # selected through them, and a hardware invocation requested through Unit -Tests stays BLOCKED (TEST-HILGATE-029).
    # Sandboxed runner (AVB_TEST_SANDBOX=1): the adapter state is a JSON file, the driver health check and lifecycle
    # snapshots are stubbed, and only the harmless fake scripts below (outside the checkout) may start; each writes one start
    # marker line (name, AVB_HIL_TARGET_DID) and exits with its code.  No device, driver, adapter or service is touched: this
    # proves the runner's dispatch decisions, it is no hardware evidence.
    $Fakes = Join-Path $Tmp 'fakes'; New-Item -ItemType Directory -Path $Fakes -Force | Out-Null
    $RanLog = Join-Path $Tmp 'ran.log'
    function New-SbxFake([string]$Name, [int]$Exit = 0) {
        $p = Join-Path $Fakes "$Name.ps1"
        ("Add-Content -LiteralPath '{0}' -Value ('RAN {1} target=' + `$env:AVB_HIL_TARGET_DID)`r`n" -f $RanLog.Replace("'", "''"), $Name) +
            $(if ($Exit -eq 2) { "Write-Host '  [SKIP] TC-SBX-001: $Name skipped'`r`n" } else { "Write-Host '  [PASS] TC-SBX-001: $Name ok'`r`n" }) + "exit $Exit" |
            Set-Content -LiteralPath $p -Encoding UTF8
        return $p.Replace('\', '/')
    }
    $sbx = [ordered]@{}
    foreach ($n in 'sbx_offline', 'sbx_unsafe', 'sbx_offline2', 'sbx_tgt', 'sbx_tamper', 'sbx_roabi') { $sbx[$n] = New-SbxFake $n }
    $sbx['sbx_skiponly'] = New-SbxFake 'sbx_skiponly' 2
    $sbx['sbx_missing'] = (Join-Path $Fakes 'sbx_missing.ps1').Replace('\', '/')   # registered, never created: missing binary
    $sbxClass = [ordered]@{ sbx_offline = $null; sbx_offline2 = $null; sbx_unsafe = 'Unsafe'; sbx_tgt = 'Mutating:Target'; sbx_tamper = 'ReadOnly'
                            sbx_roabi = 'ReadOnly'; sbx_skiponly = 'ReadOnly'; sbx_missing = 'ReadOnly' }
    $sbxMembers = [ordered]@{
        sbx_offline  = @(@('TasProbe', 1), @('TasProv', 2), @('TasMissing', 2))
        sbx_unsafe   = @(@('HardwareUnit', 1), @('TasProbe', 2))
        sbx_offline2 = @(, @('TasProbe', 3))
        sbx_tgt      = @(, @('TasTarget', 1))
        sbx_tamper   = @(, @('TasProv', 1))
        sbx_missing  = @(, @('TasMissing', 1))
        sbx_skiponly = @(, @('TasSkip', 1))
        sbx_roabi    = @(, @('Unit', 1))
    }
    $sbxKey = @{}; foreach ($n in $sbx.Keys) { $sbxKey[$n] = "ps1:$($sbx[$n])" }
    $sbxReg = [ordered]@{ schemaVersion = 1
        suites = @([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'HardwareUnit'; defaultTimeoutSeconds = 300 },
                   [ordered]@{ id = 'TasProbe'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'TasTarget'; defaultTimeoutSeconds = 60 },
                   [ordered]@{ id = 'TasProv'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'TasMissing'; defaultTimeoutSeconds = 60 },
                   [ordered]@{ id = 'TasSkip'; defaultTimeoutSeconds = 60 }, [ordered]@{ id = 'TasMix'; defaultTimeoutSeconds = 60; derivedFrom = @('TasProbe', 'HardwareUnit') })
        programs = @(foreach ($n in $sbx.Keys) {
            [ordered]@{ id = $n; kind = 'script'; script = $sbx[$n]; invocations = @([ordered]@{ id = $sbxKey[$n]; runnerKey = $sbxKey[$n]; arguments = @()
                suiteMemberships = @(foreach ($m in $sbxMembers[$n]) { [ordered]@{ suiteId = $m[0]; disposition = 'scheduled'; order = $m[1] } })
                executionPolicy = [ordered]@{ safetyClass = $sbxClass[$n]; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }
                informationalMemberships = @(); traceability = [ordered]@{ issueRefs = @(486) } }) } }) }
    # Build manifest of the fakes (the hardware path dispatches only manifest-authorized artifacts); sbx_tamper is recorded
    # with a wrong SHA-256: a violated provenance prerequisite.
    $mEntries = @(foreach ($n in $sbx.Keys) { $fp = $sbx[$n].Replace('/', '\'); if (-not (Test-Path -LiteralPath $fp)) { continue }
        [ordered]@{ name = $n; type = 'sandbox-fake'; enabled = $true; status = 'built'; reason = ''; artifact = "$n.ps1"
                    sha256 = $(if ($n -eq 'sbx_tamper') { '0' * 64 } else { (Get-FileHash -LiteralPath $fp -Algorithm SHA256).Hash })
                    sourceRevision = 'sandbox-rev'; sourceDirty = $false } })
    $mDir = Join-Path $Tree 'build\tools\avb_test\x64\Debug'; New-Item -ItemType Directory -Path $mDir -Force | Out-Null
    ([ordered]@{ schemaVersion = 1; producer = 'test_runner_registry_selection.ps1'; configuration = 'Debug'; platform = 'x64'; entries = $mEntries } |
        ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $mDir 'test-build-manifest.json') -Encoding UTF8
    $sbxClasses = (@($sbxClass.Keys | Where-Object { $sbxClass[$_] } | ForEach-Object { "$_=$($sbxClass[$_])" }) -join ';')
    function Invoke-SbxRunner([string]$Suite, [string]$Name, [string[]]$Tests = @()) {
        [System.IO.File]::WriteAllText((Join-Path $Tree 'tests\Registry.json'), (ConvertTo-Json -InputObject $sbxReg -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $RanLog) { Remove-Item -LiteralPath $RanLog -Force }
        $dir = Join-Path $Tmp $Name; New-Item -ItemType Directory -Path (Join-Path $dir 'logs') -Force | Out-Null
        # I226 and I210 supported and enabled, I211 unsupported (no binding): the targets of a Mutating:Target entry are 0x125B, 0x1533.
        $state = [ordered]@{
            adapters = @([ordered]@{ InstanceId = 'PCI\VEN_8086&DEV_125B&SUBSYS_00008086&REV_04\SB01'; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = 'SB I226' },
                         [ordered]@{ InstanceId = 'PCI\VEN_8086&DEV_1533&SUBSYS_00008086&REV_03\SB02'; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = 'SB I210' },
                         [ordered]@{ InstanceId = 'PCI\VEN_8086&DEV_1539&SUBSYS_00008086&REV_03\SB04'; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'False'; Name = 'SB I211' })
            clock = @([ordered]@{ Index = 0; Did = '0x125B'; Ok = $true; Timinca = 0x08000000; Tsauxc = 0 }, [ordered]@{ Index = 1; Did = '0x1533'; Ok = $true; Timinca = 0; Tsauxc = 0 }) }
        $stateFile = Join-Path $dir 'state.json'; ($state | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $stateFile -Encoding UTF8
        $envs = [ordered]@{ AVB_TEST_SANDBOX = '1'; AVB_TEST_ADAPTER_STATE_FILE = $stateFile; AVB_TEST_SANDBOX_CLASSES = $sbxClasses; AVB_TEST_SANDBOX_MUTATES = ''
            AVB_TEST_STATE_SETTLE_SECONDS = '1'; AVB_TEST_SANDBOX_SOURCE_REVISION = 'sandbox-rev'; AVB_TEST_SANDBOX_SOURCE_DIRTY = '0' }
        $lines = @('foreach ($k in ''GITHUB_ACTIONS'', ''GITHUB_ENV'', ''GITHUB_RUN_ID'', ''GITHUB_RUN_ATTEMPT'', ''GITHUB_JOB'', ''AVB_HIL_EXPECTED_REVISION'', ''AVB_HIL_TARGET_DID'', ''AVB_HIL_AUTHORIZE_UNSAFE'', ''AVB_TEST_HIL_SAFETY_FILE'', ''AVB_TEST_HIL_LOCK_FILE'', ''AVB_TEST_HIL_SESSION_FILE'', ''AVB_TEST_HEALTH_FAIL_AFTER'', ''AVB_TEST_SANDBOX_TIMEOUTS'', ''AVB_TEST_SANDBOX_LEAVE_RUNNING'') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }')
        foreach ($k in $envs.Keys) { if ($envs[$k]) { $lines += ("`$env:{0} = '{1}'" -f $k, $envs[$k].Replace("'", "''")) } else { $lines += "Remove-Item Env:$k -ErrorAction SilentlyContinue" } }
        $testsArg = if ($Tests.Count) { ' -Tests @(' + (($Tests | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', ') + ')' } else { '' }
        $lines += '$ErrorActionPreference = ''Stop''; $global:LASTEXITCODE = $null'
        # -EnforceProvenance: build provenance enforced as in the HIL / CI path (a local run is otherwise LOCAL_DIAGNOSTIC: the
        # provenance decision is reported per item but not enforced).
        $lines += ("try {{ & '{0}' -Suite '{1}'{2} -Configuration Debug -EnforceProvenance -LogsDir '{3}' -ResultsJson '{4}' }} catch {{ Write-Host ""[WRAPPER] runner call failed: `$_""; exit 98 }}" -f (Join-Path $Tree 'tools\test\Run-Tests-CI.ps1'), $Suite, $testsArg, (Join-Path $dir 'logs'), (Join-Path $dir 'results.json'))
        $lines += 'if ($null -eq $global:LASTEXITCODE) { exit 97 }; exit $global:LASTEXITCODE'
        $wrapper = Join-Path $dir 'wrapper.ps1'; $lines | Set-Content -LiteralPath $wrapper -Encoding UTF8
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'; $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$wrapper`""
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false; $psi.WorkingDirectory = $dir
        $p = [System.Diagnostics.Process]::Start($psi)
        $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit(180000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT'; Ran = @(); Rec = @{}; Overall = '' } }
        $ran = @(if (Test-Path -LiteralPath $RanLog) { Get-Content -LiteralPath $RanLog | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim() } })
        $rec = @{}; $overall = ''
        $rj = Join-Path $dir 'results.json'
        if (Test-Path -LiteralPath $rj) { $doc = Get-Content -LiteralPath $rj -Raw | ConvertFrom-Json; $overall = [string]$doc.overall; foreach ($r in @($doc.records)) { if ($r) { $rec[[string]$r.name] = $r } } }
        return @{ Exit = $p.ExitCode; Out = ($o.Result + "`n" + $e.Result); Ran = $ran; Rec = $rec; Overall = $overall }
    }
    # Hardware path of one executed item: started under its safety class, provenance verified, the runner's state check ran.
    function Test-HwItem($r, [string]$Name, [string]$Class) {
        $why = @(); $x = if ($r.Rec.ContainsKey("$Name.ps1")) { $r.Rec["$Name.ps1"] } else { $null }
        if ($r.Out -notmatch ('(?m)^\s*=> ' + [regex]::Escape("$Name.ps1") + '\s+\[' + [regex]::Escape($Class) + '\]')) { $why += "$Name not started under its class [$Class]" }
        if (-not $x) { $why += "$Name has no result record" }
        else {
            if (-not $x.executed) { $why += "$Name record not executed" }
            if ([string]$x.safetyClass -cne $Class) { $why += "$Name record safetyClass '$($x.safetyClass)'" }
            if (-not ($x.provenance -and $x.provenance.verified)) { $why += "$Name provenance not verified" }
            if (-not ($x.PSObject.Properties['cleanup'] -and $x.cleanup)) { $why += "$Name has no cleanup record (state check not run)" }
        }
        return $why
    }
    function Test-OfflineItem($r, [string]$Name) {
        $why = @(); $x = if ($r.Rec.ContainsKey("$Name.ps1")) { $r.Rec["$Name.ps1"] } else { $null }
        if (-not $x) { return @("$Name has no result record") }
        if ([string]$x.status -cne 'PASSED') { $why += "$Name status $($x.status)" }
        if ([string]$x.safetyClass) { $why += "$Name gated as '$($x.safetyClass)'" }
        return $why
    }
    function Format-Ran($r) { return ($r.Ran -join ' / ') }

    # 008: free suite, mixed: offline, Unsafe, offline start in the declared order; the Unsafe case on the hardware path.
    $r8 = Invoke-SbxRunner 'TasProbe' 'sbx-free'
    $w8 = @(Test-HwItem $r8 'sbx_unsafe' 'Unsafe') + @(Test-OfflineItem $r8 'sbx_offline') + @(Test-OfflineItem $r8 'sbx_offline2')
    if ((Format-Ran $r8) -cne 'RAN sbx_offline target= / RAN sbx_unsafe target= / RAN sbx_offline2 target=') { $w8 += "start order [$(Format-Ran $r8)]" }
    tc_check 'TEST-RUNNER-REGISTRY-008-free-suite-runs-offline-and-unsafe-cases-in-order-the-unsafe-case-on-the-hardware-path' ($w8.Count -eq 0) ("{0}; exit {1}; {2}" -f ($w8 -join '; '), $r8.Exit, (Tail $r8.Out))
    # 009: the same Unsafe invocation through -Tests of the free suite.
    $r9 = Invoke-SbxRunner 'TasProbe' 'sbx-tests' @($sbxKey['sbx_unsafe'])
    $w9 = @(Test-HwItem $r9 'sbx_unsafe' 'Unsafe'); if ((Format-Ran $r9) -cne 'RAN sbx_unsafe target=') { $w9 += "starts [$(Format-Ran $r9)]" }
    tc_check 'TEST-RUNNER-REGISTRY-009-explicit-tests-of-a-free-suite-run-the-unsafe-case-on-the-hardware-path' ($w9.Count -eq 0) ("{0}; exit {1}; {2}" -f ($w9 -join '; '), $r9.Exit, (Tail $r9.Out))
    # 010: Unit -Tests with the hardware invocation (it also belongs to the free suite): BLOCKED, never started offline.
    $r10 = Invoke-SbxRunner 'Unit' 'sbx-unit-tests' @($sbxKey['sbx_unsafe'])
    tc_check 'TEST-RUNNER-REGISTRY-010-unit-tests-with-a-hardware-invocation-of-another-suite-stays-blocked' `
        (($r10.Ran.Count -eq 0) -and $r10.Out -match 'sbx_unsafe[^\r\n]*hardware test requested outside a Hardware\* suite' -and $r10.Exit -ne 0) `
        ("starts [{0}]; exit {1}; {2}" -f (Format-Ran $r10), $r10.Exit, (Tail $r10.Out))
    # 011: documented offline exception: a classified invocation scheduled in Unit runs offline through Unit, ungated.
    $r11 = Invoke-SbxRunner 'Unit' 'sbx-unit'
    $w11 = @(Test-OfflineItem $r11 'sbx_roabi'); if ((Format-Ran $r11) -cne 'RAN sbx_roabi target=') { $w11 += "starts [$(Format-Ran $r11)]" }
    if ($r11.Exit -ne 0) { $w11 += "exit $($r11.Exit)" }
    tc_check 'TEST-RUNNER-REGISTRY-011-offline-exception-classified-unit-invocation-runs-offline-through-unit' ($w11.Count -eq 0) ("{0}; {1}" -f ($w11 -join '; '), (Tail $r11.Out))
    # 012: target selection kept: a Mutating:Target invocation of a free suite starts once per supported, enabled adapter.
    $r12 = Invoke-SbxRunner 'TasTarget' 'sbx-target'
    $t12 = @($r12.Ran | ForEach-Object { ($_ -split 'target=')[1] } | Sort-Object) -join ','
    tc_check 'TEST-RUNNER-REGISTRY-012-free-suite-mutating-target-case-fans-out-per-supported-enabled-adapter' `
        ((@($r12.Ran | Where-Object { $_ -notmatch '^RAN sbx_tgt ' }).Count -eq 0) -and $t12 -ceq '0x125B,0x1533') ("targets [{0}]; exit {1}; {2}" -f $t12, $r12.Exit, (Tail $r12.Out))
    # 013: a violated prerequisite (artifact SHA-256 differs from the build manifest) stops only that hardware start, with
    # the provenance diagnostic; the offline case of the suite still starts.
    $r13 = Invoke-SbxRunner 'TasProv' 'sbx-prov'
    tc_check 'TEST-RUNNER-REGISTRY-013-violated-provenance-stops-the-hardware-start-with-diagnostic-offline-case-runs' `
        (((Format-Ran $r13) -ceq 'RAN sbx_offline target=') -and $r13.Out -match 'TC-SAFETY-GATE-002: [^\r\n]*sbx_tamper[^\r\n]*provenance' -and $r13.Exit -ne 0) `
        ("starts [{0}]; exit {1}; {2}" -f (Format-Ran $r13), $r13.Exit, ((@($r13.Out -split "`n" | Where-Object { $_ -match 'sbx_tamper|Hardware tests|provenance|PROVENANCE|manifest' } | ForEach-Object { $_.Trim() }) -join ' | ')))
    # 014: a missing binary of a required hardware case in a free suite is FAILED(BUILD) and fails the run.
    $r14 = Invoke-SbxRunner 'TasMissing' 'sbx-missing'
    $s14 = if ($r14.Rec.ContainsKey('sbx_missing.ps1')) { [string]$r14.Rec['sbx_missing.ps1'].status } else { '<none>' }
    tc_check 'TEST-RUNNER-REGISTRY-014-missing-binary-of-a-required-hardware-case-in-a-free-suite-fails-the-run' `
        ($s14 -ceq 'FAILED(BUILD)' -and $r14.Overall -ceq 'FAILED' -and $r14.Exit -ne 0) ("status {0}; overall {1}; exit {2}; {3}" -f $s14, $r14.Overall, $r14.Exit, (Tail $r14.Out))
    # 015: exit 2 (SKIP_ONLY) of a required hardware case in a free suite is FAILED(SKIP_ONLY) and fails the run.
    $r15 = Invoke-SbxRunner 'TasSkip' 'sbx-skip'
    $s15 = if ($r15.Rec.ContainsKey('sbx_skiponly.ps1')) { [string]$r15.Rec['sbx_skiponly.ps1'].status } else { '<none>' }
    tc_check 'TEST-RUNNER-REGISTRY-015-skip-only-of-a-required-hardware-case-in-a-free-suite-fails-the-run' `
        ($s15 -ceq 'FAILED(SKIP_ONLY)' -and $r15.Overall -ceq 'FAILED' -and $r15.Exit -ne 0) ("status {0}; overall {1}; exit {2}; {3}" -f $s15, $r15.Overall, $r15.Exit, (Tail $r15.Out))
    # 016: derived suite (TasProbe + HardwareUnit, overlapping in the Unsafe invocation): started once, on the hardware path.
    $r16 = Invoke-SbxRunner 'TasMix' 'sbx-derived'
    $w16 = @(Test-HwItem $r16 'sbx_unsafe' 'Unsafe') + @(Test-OfflineItem $r16 'sbx_offline')
    if ((Format-Ran $r16) -cne 'RAN sbx_offline target= / RAN sbx_unsafe target= / RAN sbx_offline2 target=') { $w16 += "start order [$(Format-Ran $r16)]" }
    tc_check 'TEST-RUNNER-REGISTRY-016-derived-suite-runs-the-overlapping-unsafe-case-once-on-the-hardware-path' ($w16.Count -eq 0) ("{0}; exit {1}; {2}" -f ($w16 -join '; '), $r16.Exit, (Tail $r16.Out))
} finally {
    Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-RUNNER-REGISTRY: the runner's suite selection does not follow tests/Registry.json" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-RUNNER-REGISTRY: the runner selects suite entries from tests/Registry.json" -ForegroundColor Green
exit 0
