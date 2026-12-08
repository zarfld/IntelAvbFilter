# test_artifact_completeness.ps1
# TEST-COMPLETE-*: every declared test artifact is accounted for (Q, P0 full HIL coverage, 2026-10-21).
#
# Reconciles, offline and from the sources:
#   declared build targets (tests/Registry.json build definitions through tools/lib/AvbTestRegistry.ps1, the source
#   Build-Tests.ps1 builds from; keyed by OUTPUT executable name - the runner resolves an entry to <testExeDir>\<entry>.exe)
#   ->  runner registry / suite lists / coverage-gap tables (tools/test/Run-Tests-CI.ps1)
#   ->  explicit classification of everything that is not a runner entry ($TestArtifactClassification).
# Categories for a non-runner artifact: Diagnostic (utility, justified), Supporting (names its consumer), Obsolete
# (evidence required before removal).  Anything else is Unknown and FAILS - an artifact must never disappear silently.
# Executing every .exe because it exists is NOT the remedy: diagnostic tools may be deliberately disruptive.
# Execution records -> final verdicts (per run) are reconciled by the runner's results document, not here.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$Runner    = Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'
$BuildTests = Join-Path $RepoRoot 'tools\build\Build-Tests.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_check { param([string]$n, [bool]$ok, [string]$why)
    $script:total++; if ($ok) { $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green } else { $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red } }
Write-Host ""
Write-Host "TEST-COMPLETE: build targets / test scripts vs runner registry and classification (offline)" -ForegroundColor Cyan

$ast = [System.Management.Automation.Language.Parser]::ParseFile($Runner, [ref]$null, [ref]$null)
function Get-Assign([string]$n) { $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq "`$$n" }, $true) | Select-Object -First 1 }
function Get-Strings([string]$n) { $a = Get-Assign $n; if (-not $a) { return @() }; @($a.Right.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value }) }
function Get-Keys([string]$n) { $a = Get-Assign $n; if (-not $a) { return $null }; $h = $a.Right.Find({ param($x) $x -is [System.Management.Automation.Language.HashtableAst] }, $true); if (-not $h) { return @() }; @($h.KeyValuePairs | ForEach-Object { $_.Item1.Value }) }
function Get-Table([string]$n) { $a = Get-Assign $n; $t = [ordered]@{}; if (-not $a) { return $null }; $h = $a.Right.Find({ param($x) $x -is [System.Management.Automation.Language.HashtableAst] }, $true)
    if ($h) { foreach ($kv in $h.KeyValuePairs) { $v = $kv.Item2.Find({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true); $t[$kv.Item1.Value] = if ($v) { $v.Value } else { '' } } }; return $t }

# Runner entries (executables: first token without .exe; ps1 tests: repository-relative path).
$listNames = 'UnitTests', 'IntegrationTests', 'HardwareUnitTests', 'HardwareIntegrationTests', 'HardwareMutationTests', 'HardwareMandatoryTests'
$gapNames  = 'HardwareUnitCoverageGaps', 'HardwareIntegrationCoverageGaps', 'HardwareMandatoryCoverageGaps', 'HardwareMutationAttendedOnly'
$entries = @(); foreach ($n in $listNames) { $entries += Get-Strings $n }; foreach ($n in $gapNames) { $k = Get-Keys $n; if ($k) { $entries += $k } }
$exeEntries = @($entries | Where-Object { $_ -notmatch '^ps1:' } | ForEach-Object { ($_ -split '\s+')[0] -replace '\.exe$', '' } | Sort-Object -Unique)
$ps1Entries = @($entries | Where-Object { $_ -match '^ps1:' } | ForEach-Object { ($_.Substring(4) -replace '\\', '/').ToLowerInvariant() } | Sort-Object -Unique)

# Build targets: Name + Output (the runner's key), from the registry build definitions Build-Tests.ps1 builds
# (#486, ADR #552).  An invalid registry fails this test: no target list can be trusted.
. (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
function Get-ProblemList($Read) { @(foreach ($k in @($Read.Problems.Keys)) { foreach ($m in @($Read.Problems[$k])) { "${k}: $m" } }) }
$RegistryRead = Read-AvbTestRegistry
$regProblems = @(Get-ProblemList $RegistryRead)
if ($regProblems.Count) { Write-Host "[FAIL] TEST-COMPLETE: test registry $($RegistryRead.Path) is invalid: $($regProblems -join '; ')" -ForegroundColor Red; exit 1 }
$targets = @()
foreach ($p in @($RegistryRead.Registry.programs)) {
    if ([string]$p.kind -cne 'executable') { continue }
    foreach ($t in @($p.build.targets)) {
        $o = $t.properties.PSObject.Properties['Output']
        $targets += [pscustomobject]@{ Name = [string]$t.properties.Name; Out = $(if ($o) { [System.IO.Path]::GetFileNameWithoutExtension([string]$o.Value) } else { [string]$t.properties.Name }) }
    }
}
$outs = @($targets | ForEach-Object { $_.Out })

# 000: the classification table exists and uses the allowed categories with a justification.
$cls = Get-Table 'TestArtifactClassification'
$clsBad = @()
if ($null -eq $cls) { $clsBad += '$TestArtifactClassification missing in tools/test/Run-Tests-CI.ps1' }
else {
    foreach ($k in @($cls.Keys)) {
        $v = [string]$cls[$k]
        if ($v -notmatch '^(Diagnostic|Supporting|Obsolete): \S') { $clsBad += "${k}: '$v' (must start with Diagnostic: / Supporting: / Obsolete: and a justification)" }
        elseif ($v -match '^Supporting:' -and $v -notmatch '(?i)consumer') { $clsBad += "${k}: Supporting without its consumer" }
        elseif ($v -match '^Obsolete:' -and $v -notmatch '(?i)evidence') { $clsBad += "${k}: Obsolete without evidence" }
        if ($exeEntries -contains $k -or $ps1Entries -contains $k.ToLowerInvariant()) { $clsBad += "${k}: classified AND a runner entry (one or the other)" }
    }
}
tc_check 'TEST-COMPLETE-000-classification-table-valid' ($clsBad.Count -eq 0) ($clsBad -join '; ')
$clsKeys = if ($cls) { @($cls.Keys) } else { @() }

# Runner resolution (Resolve-AvbHilArtifactName, Build-Tests Name -> Output): the artifact a runner entry executes.
$resFn = $ast.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Resolve-AvbHilArtifactName' }, $true)
if ($resFn) { . ([scriptblock]::Create($resFn.Extent.Text)) }
$byNameMan = @{ ByName = @{} }
foreach ($t in $targets) { $byNameMan.ByName[$t.Name] = [pscustomobject]@{ name = $t.Name; artifact = "$($t.Out).exe" } }
function Get-EntryOut([string]$e) { if ($resFn) { return [System.IO.Path]::GetFileNameWithoutExtension((Resolve-AvbHilArtifactName -BinName $e -Manifest $byNameMan)) }; return $e }
$entryOuts = @($exeEntries | ForEach-Object { Get-EntryOut $_ })

# 001: every build target is a runner entry (active test, in a suite or declared gap) or explicitly classified.
$unknown = @($targets | Where-Object { $entryOuts -notcontains $_.Out -and $clsKeys -notcontains $_.Out } |
             ForEach-Object { if ($_.Name -ne $_.Out) { "$($_.Out) (Build-Tests Name '$($_.Name)')" } else { $_.Out } })
tc_check 'TEST-COMPLETE-001-every-build-target-is-a-runner-entry-or-classified' ($unknown.Count -eq 0) `
    ("{0} of {1} build target(s) Unknown - neither executed, nor a declared gap, nor classified: {2}" -f $unknown.Count, $targets.Count, ($unknown -join ', '))

# 002: every registered executable entry resolves (runner resolution above) to an artifact a build target produces.
$unbuilt = @($exeEntries | Where-Object { $outs -notcontains (Get-EntryOut $_) } | ForEach-Object {
    $e = $_; $byName = @($targets | Where-Object { $_.Name -eq $e })
    if ($byName.Count) { "$e (Build-Tests Name '$e' outputs '$($byName[0].Out).exe')" } else { "$e (no build target)" } })
tc_check 'TEST-COMPLETE-002-every-registered-executable-is-built-under-its-entry-name' ($unbuilt.Count -eq 0) `
    ("{0} registered entr(y/ies) the runner would report as binary missing: {1}" -f $unbuilt.Count, ($unbuilt -join ', '))

# 003: every unit-layer PowerShell test script is a runner entry or classified.
$scripts = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot 'tests\unit') -Recurse -File -Filter 'test_*.ps1' |
             ForEach-Object { $_.FullName.Substring($RepoRoot.Length + 1) -replace '\\', '/' })
$orphan = @($scripts | Where-Object { $ps1Entries -notcontains $_.ToLowerInvariant() -and $clsKeys -notcontains $_ })
tc_check 'TEST-COMPLETE-003-every-unit-test-script-is-registered-or-classified' ($orphan.Count -eq 0) `
    ("{0} of {1} test script(s) never executed by any runner list: {2}" -f $orphan.Count, $scripts.Count, ($orphan -join ', '))

# 004: one build target per output executable.  Two targets linking the same <Output>.exe into the shared test
#      directory make the executed program depend on build order (avb_test_project's avb_test_um.c vs.
#      avb_test_i210_device's device_specific/i210 source, 2026-10-29) - the runner and its provenance cannot tell
#      which source a result belongs to.
$dupOut = @($targets | Group-Object Out | Where-Object { $_.Count -gt 1 } |
            ForEach-Object { "$($_.Name).exe <- $((@($_.Group | ForEach-Object { $_.Name })) -join ' + ')" })
tc_check 'TEST-COMPLETE-004-every-output-executable-has-exactly-one-build-target' ($dupOut.Count -eq 0) `
    ("{0} output(s) produced by more than one build target: {1}" -f $dupOut.Count, ($dupOut -join '; '))

# 005-007: Build-Tests.ps1 takes its build definitions and its suite selection from the registry (#486, ADR #552), proven
#          through the real build entry point: -ListOnly prints the resolved selection and exits before the machine lock,
#          the compiler and the manifest.  The expected lists come from the registry model read here (oracle below).
function Invoke-BuildTests([string[]]$BuildArgs) {
    $ErrorActionPreference = 'Continue'   # a native stderr line must become output, not a terminating error
    $lines = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File $BuildTests @BuildArgs 2>&1 | ForEach-Object { [string]$_ })
    $exit = $LASTEXITCODE
    $sel = @(foreach ($l in $lines) { if ($l -match '^\[BUILD-TARGET\] (\S+) -> ') { $Matches[1] } })
    return [pscustomobject]@{ Args = ($BuildArgs -join ' '); Exit = $exit; Lines = $lines; Targets = $sel }
}
# Oracle: the build target ids of every executable program with a scheduled membership in the suite (a derived suite
# stands for its derivedFrom suites), each once, in registry order.
function Get-ExpectedBuildSelection($Model, [string]$SuiteId) {
    $set = @($SuiteId); $i = 0
    while ($i -lt $set.Count) {
        $d = @($Model.suites | Where-Object { [string]$_.id -ceq $set[$i] })
        if ($d.Count -and $d[0].PSObject.Properties['derivedFrom']) { foreach ($x in @($d[0].derivedFrom)) { if ($null -ne $x -and $set -cnotcontains [string]$x) { $set += [string]$x } } }
        $i++
    }
    $ids = @()
    foreach ($p in @($Model.programs)) {
        if ([string]$p.kind -cne 'executable') { continue }
        $hit = $false
        foreach ($v in @($p.invocations)) { foreach ($m in @($v.suiteMemberships)) { if ($set -ccontains [string]$m.suiteId -and [string]$m.disposition -ceq 'scheduled') { $hit = $true } } }
        if ($hit) { foreach ($t in @($p.build.targets)) { if ($ids -cnotcontains [string]$t.id) { $ids += [string]$t.id } } }
    }
    return , $ids
}
function Test-Selection($Run, [string[]]$Expected, [string]$What) {
    $why = @()
    if ($Run.Exit -ne 0) { $why += "$What ($($Run.Args)): exit $($Run.Exit): $((@($Run.Lines) | Select-Object -Last 5) -join ' | ')" }
    elseif ((@($Run.Targets) -join ',') -cne (@($Expected) -join ',')) { $why += "$What ($($Run.Args)): selected [$(@($Run.Targets) -join ', ')] expected [$(@($Expected) -join ', ')]" }
    $dup = @($Run.Targets | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($dup.Count) { $why += "$What ($($Run.Args)): built more than once per call: $($dup -join ', ')" }
    return , $why
}
function Write-IsolatedRegistry($Model) {
    $p = Join-Path ([System.IO.Path]::GetTempPath()) ("avb-registry-isolated-{0}-{1}.json" -f $PID, [guid]::NewGuid().ToString('N'))
    [System.IO.File]::WriteAllText($p, (ConvertTo-Json -InputObject $Model -Depth 40), (New-Object System.Text.UTF8Encoding($false)))
    $script:IsolatedRegistries += $p
    return $p
}
$IsolatedRegistries = @()
try {
    # Isolated registry: program X's scheduled memberships move from suite A to suite B.  B is the first plain suite in
    # which one executable schedules two invocations (overlap: its artifact must still be built once per call); X is
    # an executable scheduled in another plain suite A and without any membership in B.
    $why5 = @(); $why6 = @()
    $iso = Read-AvbTestRegistry
    $plain = @($iso.Registry.suites | Where-Object { -not $_.PSObject.Properties['derivedFrom'] } | ForEach-Object { [string]$_.id })
    $exe = @($iso.Registry.programs | Where-Object { [string]$_.kind -ceq 'executable' })
    function Get-Scheduled($p, [string]$s) { @(foreach ($v in @($p.invocations)) { foreach ($m in @($v.suiteMemberships)) { if ([string]$m.suiteId -ceq $s -and [string]$m.disposition -ceq 'scheduled') { $m } } }) }
    function Test-AnyMembership($p, [string]$s) { foreach ($v in @($p.invocations)) { foreach ($m in @($v.suiteMemberships)) { if ([string]$m.suiteId -ceq $s) { return $true } } }; return $false }
    $suiteB = @($plain | Where-Object { $s = $_; @($exe | Where-Object { @(Get-Scheduled $_ $s).Count -ge 2 }).Count -gt 0 }) | Select-Object -First 1
    $pick = $null
    if ($suiteB) { foreach ($s in $plain) { if ($s -ceq $suiteB -or $pick) { continue }; foreach ($p in $exe) { if (@(Get-Scheduled $p $s).Count -and -not (Test-AnyMembership $p $suiteB)) { $pick = [pscustomobject]@{ A = $s; X = $p }; break } } } }
    if (-not $pick -or @(Get-ProblemList $iso).Count) {
        $why5 += "setup: no suite pair found in the canonical registry or it is invalid: $((Get-ProblemList $iso) -join '; ')"
    } else {
        $suiteA = $pick.A; $xTargets = @(@($pick.X.build.targets) | ForEach-Object { [string]$_.id })
        $maxB = 0; foreach ($p in $exe) { foreach ($m in (Get-Scheduled $p $suiteB)) { if ([int]$m.order -gt $maxB) { $maxB = [int]$m.order } } }
        $k = 0; foreach ($m in (Get-Scheduled $pick.X $suiteA)) { $k++; $m.suiteId = $suiteB; $m.order = $maxB + $k }
        $isoPath = Write-IsolatedRegistry $iso.Registry
        $isoRead = Read-AvbTestRegistry -Path $isoPath
        $canon = Read-AvbTestRegistry
        if (@(Get-ProblemList $isoRead).Count) { $why5 += "setup: the isolated registry is not valid: $((Get-ProblemList $isoRead) -join '; ')" }
        else {
            $rA = Invoke-BuildTests @('-RegistryPath', $isoPath, '-Suite', $suiteA, '-ListOnly')
            $rB = Invoke-BuildTests @('-RegistryPath', $isoPath, '-Suite', $suiteB, '-ListOnly')
            $rC = Invoke-BuildTests @('-Suite', $suiteB, '-ListOnly')
            $why5 += Test-Selection $rA (Get-ExpectedBuildSelection $isoRead.Registry $suiteA) "isolated $suiteA"
            $why5 += Test-Selection $rB (Get-ExpectedBuildSelection $isoRead.Registry $suiteB) "isolated $suiteB"
            $why5 += Test-Selection $rC (Get-ExpectedBuildSelection $canon.Registry $suiteB) "canonical $suiteB"
            foreach ($t in $xTargets) {
                if (@($rB.Targets) -cnotcontains $t) { $why5 += "moved target '$t' missing from the isolated $suiteB selection" }
                if (@($rA.Targets) -ccontains $t) { $why5 += "moved target '$t' still in the isolated $suiteA selection" }
                if (@($rC.Targets) -ccontains $t) { $why5 += "target '$t' in the canonical $suiteB selection (the change must come from the isolated registry)" }
            }
            # Every other declared suite of the canonical registry (derived suites, coverage-gap and attended-only
            # memberships, which are not built) and the call without -Suite (all build targets, as before the migration).
            foreach ($s in @($canon.Registry.suites | ForEach-Object { [string]$_.id })) {
                if ($s -ceq $suiteB) { continue }
                $why6 += Test-Selection (Invoke-BuildTests @('-Suite', $s, '-ListOnly')) (Get-ExpectedBuildSelection $canon.Registry $s) "canonical $s"
            }
            $all = @(foreach ($p in @($canon.Registry.programs)) { if ([string]$p.kind -ceq 'executable') { foreach ($t in @($p.build.targets)) { [string]$t.id } } })
            $why6 += Test-Selection (Invoke-BuildTests @('-ListOnly')) $all 'no -Suite'
            $overlap = @($exe | Where-Object { @(Get-Scheduled $_ $suiteB).Count -ge 2 } | ForEach-Object { [string]$_.id })
            if (-not $why5.Count) { Write-Host ("  [INFO] moved '{0}' {1} -> {2}; overlap in {2}: {3}" -f $pick.X.id, $suiteA, $suiteB, ($overlap -join ', ')) -ForegroundColor DarkGray }
        }
    }
    tc_check 'TEST-COMPLETE-005-build-selection-follows-the-registry-suite-membership' ($why5.Count -eq 0) ($why5 -join '; ')
    tc_check 'TEST-COMPLETE-006-every-declared-suite-and-the-full-build-select-each-scheduled-target-once' ($why6.Count -eq 0 -and $why5.Count -eq 0) ($(if ($why5.Count) { 'not evaluated: 005 failed' } else { $why6 -join '; ' }))

    # 007: an invalid registry is refused before the machine lock, the toolchain and any compiler call, with the finding.
    #      The nonexistent -TestName keeps a script that ignores the registry from building anything.
    $why7 = @()
    $bad = Read-AvbTestRegistry
    $v0 = @(@($bad.Registry.programs | Where-Object { [string]$_.kind -ceq 'executable' })[0].invocations)[0]
    $v0.suiteMemberships = @(@($v0.suiteMemberships) + [pscustomobject]@{ suiteId = 'UndeclaredSuite'; disposition = 'scheduled'; order = 1 })
    $badPath = Write-IsolatedRegistry $bad.Registry
    $r7 = Invoke-BuildTests @('-RegistryPath', $badPath, '-TestName', 'registry-guard-not-a-build-target')
    $out7 = @($r7.Lines) -join "`n"
    if ($r7.Exit -ne 1) { $why7 += "exit $($r7.Exit), expected 1" }
    if ($out7 -notmatch '\[BLOCKED\] Build-Tests:') { $why7 += 'no [BLOCKED] Build-Tests line' }
    if ($out7 -notmatch [regex]::Escape("membership in undefined suite 'UndeclaredSuite'")) { $why7 += 'the registry finding (undefined suite UndeclaredSuite) is not reported' }
    foreach ($late in 'Machine lock held', 'Locating Visual Studio', 'Building: ', "Test 'registry-guard-not-a-build-target' not found") {
        if ($out7 -match [regex]::Escape($late)) { $why7 += "reached '$late' before refusing" }
    }
    if ($why7.Count) { $why7 += "output: $((@($r7.Lines) | Select-Object -Last 6) -join ' | ')" }
    tc_check 'TEST-COMPLETE-007-invalid-registry-is-refused-before-any-compiler-call' ($why7.Count -eq 0) ($why7 -join '; ')
} finally {
    foreach ($p in $IsolatedRegistries) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
}

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-COMPLETE: artifacts disappear from verification" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-COMPLETE: every artifact is accounted for" -ForegroundColor Green
exit 0
