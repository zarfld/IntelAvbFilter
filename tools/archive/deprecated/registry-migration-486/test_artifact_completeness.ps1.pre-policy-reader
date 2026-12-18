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
function Get-Table([string]$n) { $a = Get-Assign $n; $t = [ordered]@{}; if (-not $a) { return $null }; $h = $a.Right.Find({ param($x) $x -is [System.Management.Automation.Language.HashtableAst] }, $true)
    if ($h) { foreach ($kv in $h.KeyValuePairs) { $v = $kv.Item2.Find({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true); $t[$kv.Item1.Value] = if ($v) { $v.Value } else { '' } } }; return $t }

# The test registry, read once through the shared reader (#486, ADR #552).  An invalid registry fails this test: no
# entry or target list can be trusted.
. (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
function Get-ProblemList($Read) { @(foreach ($k in @($Read.Problems.Keys)) { foreach ($m in @($Read.Problems[$k])) { "${k}: $m" } }) }
$RegistryRead = Read-AvbTestRegistry
$regProblems = @(Get-ProblemList $RegistryRead)
if ($regProblems.Count) { Write-Host "[FAIL] TEST-COMPLETE: test registry $($RegistryRead.Path) is invalid: $($regProblems -join '; ')" -ForegroundColor Red; exit 1 }

# Runner entries (executables: first token without .exe; ps1 tests: repository-relative path): every entry of every
# registry suite - scheduled, coverage gap or attended-only - as the runner's suite selection returns it.
$entries = @(foreach ($s in @($RegistryRead.Registry.suites)) {
    $sel = Get-AvbTestSuiteSelection -Registry $RegistryRead.Registry -Suite ([string]$s.id)
    @($sel.Scheduled) + @($sel.CoverageGaps.Keys) + @($sel.AttendedOnly.Keys) })
$exeEntries = @($entries | Where-Object { $_ -notmatch '^ps1:' } | ForEach-Object { ($_ -split '\s+')[0] -replace '\.exe$', '' } | Sort-Object -Unique)
$ps1Entries = @($entries | Where-Object { $_ -match '^ps1:' } | ForEach-Object { ($_.Substring(4) -replace '\\', '/').ToLowerInvariant() } | Sort-Object -Unique)

# Build targets: Name + Output (the runner's key), from the registry build definitions Build-Tests.ps1 builds
# (#486, ADR #552).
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
# Isolated checkout for a real build call: byte copies of the build entry point and its libraries in a temporary directory
# and the given model as its canonical tests/Registry.json (its build output and manifest stay there).  A real build reads
# only that registry; an external registry file (-RegistryPath) is accepted with -ListOnly only (PR #551 review r4854548051).
function New-IsolatedBuildCheckout([string]$Name, $Model) {
    $iso = Join-Path ([System.IO.Path]::GetTempPath()) ("{0}-{1}-{2}" -f $Name, $PID, [guid]::NewGuid().ToString('N'))
    $script:IsolatedRegistries += $iso
    foreach ($rel in 'tools\build\Build-Tests.ps1', 'tools\vs_compile.ps1', 'tools\lib\NativeExit.ps1', 'tools\lib\SourceDigest.ps1',
                     'tools\lib\AvbTestRegistry.ps1', 'tools\lib\HilLock.ps1') {
        New-Item -ItemType Directory -Path (Split-Path (Join-Path $iso $rel) -Parent) -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoRoot $rel) -Destination (Join-Path $iso $rel)
    }
    New-Item -ItemType Directory -Path (Join-Path $iso 'tests') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $iso 'tests\Registry.json'), (ConvertTo-Json -InputObject $Model -Depth 40), (New-Object System.Text.UTF8Encoding($false)))
    return $iso
}
function Invoke-IsolatedBuild([string]$Checkout, [string[]]$BuildArgs) {
    $ErrorActionPreference = 'Continue'
    $lines = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File (Join-Path $Checkout 'tools\build\Build-Tests.ps1') @BuildArgs 2>&1 | ForEach-Object { [string]$_ })
    return [pscustomobject]@{ Args = ($BuildArgs -join ' '); Exit = $LASTEXITCODE; Lines = $lines }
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
    #      The nonexistent -TestName keeps a script that ignores the registry from building anything.  A real build call:
    #      the invalid registry is the canonical tests/Registry.json of an isolated checkout.
    $why7 = @()
    $bad = Read-AvbTestRegistry
    $v0 = @(@($bad.Registry.programs | Where-Object { [string]$_.kind -ceq 'executable' })[0].invocations)[0]
    $v0.suiteMemberships = @(@($v0.suiteMemberships) + [pscustomobject]@{ suiteId = 'UndeclaredSuite'; disposition = 'scheduled'; order = 1 })
    $iso7 = New-IsolatedBuildCheckout 'avb-invalid-registry' $bad.Registry
    $r7 = Invoke-IsolatedBuild $iso7 @('-TestName', 'registry-guard-not-a-build-target')
    $out7 = @($r7.Lines) -join "`n"
    if ($r7.Exit -ne 1) { $why7 += "exit $($r7.Exit), expected 1" }
    if ($out7 -notmatch '\[BLOCKED\] Build-Tests:') { $why7 += 'no [BLOCKED] Build-Tests line' }
    if ($out7 -notmatch [regex]::Escape("membership in undefined suite 'UndeclaredSuite'")) { $why7 += 'the registry finding (undefined suite UndeclaredSuite) is not reported' }
    foreach ($late in 'Machine lock held', 'Locating Visual Studio', 'Building: ', "Test 'registry-guard-not-a-build-target' not found") {
        if ($out7 -match [regex]::Escape($late)) { $why7 += "reached '$late' before refusing" }
    }
    if ($why7.Count) { $why7 += "output: $((@($r7.Lines) | Select-Object -Last 6) -join ' | ')" }
    tc_check 'TEST-COMPLETE-007-invalid-registry-is-refused-before-any-compiler-call' ($why7.Count -eq 0) ($why7 -join '; ')

    # 008: which toolchain component a build target needs is build definition (#486 AC-02 "disabled prerequisites"): the
    #      target declares it in its registry build definition (properties.Prerequisites) and Build-Tests.ps1 evaluates
    #      the declaration whatever the target is called; how a component is found stays in the script.
    #      Isolated checkout: byte copies of the build entry point and its libraries in a temporary directory (its build
    #      output and manifest stay there).  ProgramFiles(x86) of the build process names an empty directory and
    #      TAEF_INCLUDE is unset, so the WDK km headers and the TAEF SDK are missing; the Npcap SDK location is fixed in the
    #      script (C:\npcap-sdk-1.16), so its expected outcome follows this machine.  Three targets with new names declare
    #      one prerequisite each; one target carries the name of a former name-bound check and declares none.  Every
    #      source is missing, so no compiler runs: a skipped target is disabled, an enabled one fails before the compiler.
    $why8 = @()
    $iso8 = Join-Path ([System.IO.Path]::GetTempPath()) ("avb-prereq-isolated-{0}-{1}" -f $PID, [guid]::NewGuid().ToString('N'))
    $script:IsolatedRegistries += $iso8
    foreach ($rel in 'tools\build\Build-Tests.ps1', 'tools\vs_compile.ps1', 'tools\lib\NativeExit.ps1', 'tools\lib\SourceDigest.ps1',
                     'tools\lib\AvbTestRegistry.ps1', 'tools\lib\HilLock.ps1') {
        New-Item -ItemType Directory -Path (Split-Path (Join-Path $iso8 $rel) -Parent) -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoRoot $rel) -Destination (Join-Path $iso8 $rel)
    }
    function New-IsoProgram([string]$Id, [int]$Order, [string]$Prerequisite) {
        $props = [ordered]@{ Name = $Id; Type = 'cl'; Source = "tests/iso/$Id.c"; Output = "$Id.exe"; Description = 'TEST-COMPLETE-008 isolated build target' }
        if ($Prerequisite) { $props['Prerequisites'] = @($Prerequisite) }
        return [ordered]@{ id = $Id; kind = 'executable'; artifact = [ordered]@{ id = $Id; fileName = "$Id.exe"; buildTargetId = $Id; classification = $null }
            build = [ordered]@{ targets = @([ordered]@{ id = $Id; properties = $props }) }
            invocations = @([ordered]@{ id = $Id; runnerKey = $Id; arguments = @(); suiteMemberships = @([ordered]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = $Order })
                executionPolicy = [ordered]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [ordered]@{ issueRefs = @(486) } }) }
    }
    $model8 = [ordered]@{ schemaVersion = 1; suites = @([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 })
        programs = @((New-IsoProgram 'iso_tool_km' 1 'wdk-km-headers'), (New-IsoProgram 'iso_tool_taef' 2 'taef-sdk'), (New-IsoProgram 'iso_tool_pcap' 3 'npcap-sdk'), (New-IsoProgram 'test_register_constants' 4 '')) }
    New-Item -ItemType Directory -Path (Join-Path $iso8 'tests') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $iso8 'tests\Registry.json'), (ConvertTo-Json -InputObject $model8 -Depth 40), (New-Object System.Text.UTF8Encoding($false)))
    $read8 = Read-AvbTestRegistry -Path (Join-Path $iso8 'tests\Registry.json')
    $fakePf86 = Join-Path $iso8 'empty-program-files-x86'; New-Item -ItemType Directory -Path $fakePf86 -Force | Out-Null
    $fakeKits = Join-Path $fakePf86 'Windows Kits\10\Include'
    $npcapSdk = 'C:\npcap-sdk-1.16'; $npcapPresent = Test-Path $npcapSdk
    if (@(Get-ProblemList $read8).Count) { $why8 += "setup: the isolated registry is not valid: $((Get-ProblemList $read8) -join '; ')" }
    else {
        $savePf86 = ${env:ProgramFiles(x86)}; $saveTaef = $env:TAEF_INCLUDE
        try {
            ${env:ProgramFiles(x86)} = $fakePf86; Remove-Item Env:TAEF_INCLUDE -ErrorAction SilentlyContinue
            $ErrorActionPreference = 'Continue'
            $lines8 = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File (Join-Path $iso8 'tools\build\Build-Tests.ps1') -Configuration Debug 2>&1 | ForEach-Object { [string]$_ })
            $exit8 = $LASTEXITCODE
        } finally { ${env:ProgramFiles(x86)} = $savePf86; $env:TAEF_INCLUDE = $saveTaef; $ErrorActionPreference = 'Stop' }
        $manifest8 = Join-Path $iso8 'build\tools\avb_test\x64\Debug\test-build-manifest.json'
        $entries8 = @{}
        if (Test-Path -LiteralPath $manifest8) { foreach ($e in @((Get-Content -LiteralPath $manifest8 -Raw | ConvertFrom-Json).entries)) { $entries8[[string]$e.name] = $e } }
        else { $why8 += "no manifest written ($manifest8)" }
        $reasonKm = "prerequisite missing: WDK km headers not found under $fakeKits"
        $reasonTaef = 'prerequisite missing: TAEF/WEX SDK not found (TAEF_INCLUDE / WDK Testing component)'
        $reasonPcap = "prerequisite missing: Npcap SDK not found at $npcapSdk"
        # name -> expected skip line ($null: none) and manifest (enabled, prerequisites, status, reason pattern)
        $expect8 = [ordered]@{
            'iso_tool_km'   = @{ Info = "INFO: iso_tool_km skipped (WDK km headers not found under $fakeKits)"; Enabled = $false; Prereq = $reasonKm; Status = 'disabled'; Reason = [regex]::Escape($reasonKm) }
            'iso_tool_taef' = @{ Info = 'INFO: iso_tool_taef skipped (TAEF/WEX SDK not found; set TAEF_INCLUDE env var or install WDK with TAEF Testing component)'; Enabled = $false; Prereq = $reasonTaef; Status = 'disabled'; Reason = [regex]::Escape($reasonTaef) }
            'iso_tool_pcap' = $(if ($npcapPresent) { @{ Info = $null; Enabled = $true; Prereq = ''; Status = 'failed'; Reason = '^source file not found: .*\(compiler not invoked\)$' } }
                                else { @{ Info = "INFO: iso_tool_pcap skipped (Npcap SDK not found at $npcapSdk)"; Enabled = $false; Prereq = $reasonPcap; Status = 'disabled'; Reason = [regex]::Escape($reasonPcap) } })
            'test_register_constants' = @{ Info = $null; Enabled = $true; Prereq = ''; Status = 'failed'; Reason = '^source file not found: .*\(compiler not invoked\)$' }
        }
        foreach ($n in $expect8.Keys) {
            $x = $expect8[$n]
            $infoLines = @($lines8 | Where-Object { $_ -like "INFO: $n *" })
            if ($x.Info) { if (@($infoLines | Where-Object { $_ -ceq $x.Info }).Count -ne 1) { $why8 += "${n}: skip diagnostic '$($x.Info)' not printed once (INFO lines: [$($infoLines -join ' | ')])" } }
            elseif ($infoLines.Count) { $why8 += "${n}: unexpected prerequisite diagnostic [$($infoLines -join ' | ')]" }
            if (-not $entries8.ContainsKey($n)) { $why8 += "${n}: no manifest entry"; continue }
            $e = $entries8[$n]
            if ($e.enabled -ne $x.Enabled -or [string]$e.prerequisites -cne $x.Prereq -or [string]$e.status -cne $x.Status -or [string]$e.reason -cnotmatch $x.Reason) {
                $why8 += "${n}: manifest enabled=$($e.enabled) prerequisites='$($e.prerequisites)' status=$($e.status) reason='$($e.reason)' (expected enabled=$($x.Enabled) prerequisites='$($x.Prereq)' status=$($x.Status) reason ~ $($x.Reason))"
            }
        }
        $skipped8 = @($lines8 | Where-Object { $_ -match 'SKIPPED: Test is disabled \(needs repair\)' }).Count
        $disabled8 = @($expect8.Values | Where-Object { -not $_.Enabled }).Count
        if ($skipped8 -ne $disabled8) { $why8 += "build loop printed $skipped8 'SKIPPED: Test is disabled' lines, expected $disabled8" }
        if ($exit8 -ne 1) { $why8 += "exit $exit8, expected 1 (the enabled targets fail on their missing sources)" }
        if ($why8.Count) { $why8 += "output: $((@($lines8) | Where-Object { $_ -match 'INFO:|SKIPPED|FAILED|ERROR|BLOCKED' }) -join ' | ')" }
    }
    tc_check 'TEST-COMPLETE-008-declared-build-prerequisite-is-evaluated-whatever-the-target-name' ($why8.Count -eq 0) ($why8 -join '; ')

    # 009: a prerequisite the build script cannot evaluate is a registry finding, refused before the lock and the compiler.
    $why9 = @()
    $unk = Read-AvbTestRegistry
    $t9 = @(@($unk.Registry.programs | Where-Object { [string]$_.kind -ceq 'executable' })[0].build.targets)[0]
    $t9.properties | Add-Member -NotePropertyName Prerequisites -NotePropertyValue @('no-such-component') -Force
    $r9 = Invoke-BuildTests @('-RegistryPath', (Write-IsolatedRegistry $unk.Registry), '-ListOnly')
    $out9 = @($r9.Lines) -join "`n"
    if ($r9.Exit -ne 1) { $why9 += "exit $($r9.Exit), expected 1" }
    if ($out9 -notmatch '\[BLOCKED\] Build-Tests:') { $why9 += 'no [BLOCKED] Build-Tests line' }
    if ($out9 -notmatch [regex]::Escape("build target '$($t9.id)': unknown prerequisite 'no-such-component'")) { $why9 += "the finding (unknown prerequisite of '$($t9.id)') is not reported" }
    if ($out9 -match '\[BUILD-SELECTION\]|Machine lock held|Locating Visual Studio') { $why9 += 'the selection or the build went on' }
    if ($why9.Count) { $why9 += "output: $((@($r9.Lines) | Select-Object -Last 6) -join ' | ')" }
    tc_check 'TEST-COMPLETE-009-unknown-build-prerequisite-is-refused-before-the-build' ($why9.Count -eq 0) ($why9 -join '; ')

    # 010: -BuildDiagnosticTools builds the diagnostic tools (#486 AC-01: no build definition outside the registry).  The
    #      registry marks them (properties.DiagnosticTool = true) - the two tools the switch has always meant
    #      (intel_avb_diagnostics, device_interface_test) - and the switch adds them to the selection, each target once:
    #      with -TestName the named target plus the tools, without a selection every target (the tools included) once,
    #      without the switch no tool beyond the selection.  A DiagnosticTool value other than true is refused.
    $why10 = @()
    $canon10 = Read-AvbTestRegistry
    $tools10 = @(foreach ($p in @($canon10.Registry.programs)) { if ([string]$p.kind -ceq 'executable') { foreach ($t in @($p.build.targets)) { if ($t.properties.PSObject.Properties['DiagnosticTool'] -and $t.properties.DiagnosticTool -eq $true) { [string]$t.id } } } })
    foreach ($meant in 'intel_avb_diagnostics', 'device_interface_test') { if ($tools10 -cnotcontains $meant) { $why10 += "the registry does not mark '$meant' as a diagnostic tool (properties.DiagnosticTool = true)" } }
    $all10 = @(foreach ($p in @($canon10.Registry.programs)) { if ([string]$p.kind -ceq 'executable') { foreach ($t in @($p.build.targets)) { [string]$t.id } } })
    $why10 += Test-Selection (Invoke-BuildTests @('-TestName', 'test_magic_numbers', '-BuildDiagnosticTools', '-ListOnly')) (@('test_magic_numbers') + @($tools10 | Where-Object { $_ -cne 'test_magic_numbers' })) '-TestName with the switch'
    $why10 += Test-Selection (Invoke-BuildTests @('-BuildDiagnosticTools', '-ListOnly')) $all10 'the switch without a selection'
    $why10 += Test-Selection (Invoke-BuildTests @('-TestName', 'test_magic_numbers', '-ListOnly')) @('test_magic_numbers') '-TestName without the switch'
    $badTool = Read-AvbTestRegistry
    $tb = @(@($badTool.Registry.programs | Where-Object { [string]$_.kind -ceq 'executable' })[0].build.targets)[0]
    $tb.properties | Add-Member -NotePropertyName DiagnosticTool -NotePropertyValue 'yes' -Force
    $r10 = Invoke-BuildTests @('-RegistryPath', (Write-IsolatedRegistry $badTool.Registry), '-BuildDiagnosticTools', '-ListOnly')
    if ($r10.Exit -ne 1 -or (@($r10.Lines) -join "`n") -notmatch [regex]::Escape("build target '$($tb.id)': DiagnosticTool must be true")) { $why10 += "DiagnosticTool 'yes' not refused: exit $($r10.Exit) | $((@($r10.Lines) | Select-Object -Last 4) -join ' | ')" }
    tc_check 'TEST-COMPLETE-010-diagnostic-tools-switch-selects-the-registry-diagnostic-tools-once' ($why10.Count -eq 0) ($why10 -join '; ')

    # 011: the switch builds a diagnostic tool from its registry definition, once per call, and the manifest records the
    #      artifact that is in the output directory when the whole build ends.  Isolated checkout as in 008 (normal
    #      shell, the way the switch is documented and called, e.g. .vscode/tasks.json): the registry gives the tool a
    #      build property the binary reveals (Includes /DVARIANT=3: exit code 3) and names another target with -TestName.
    $why11 = @()
    $iso11 = Join-Path ([System.IO.Path]::GetTempPath()) ("avb-diagtools-isolated-{0}-{1}" -f $PID, [guid]::NewGuid().ToString('N'))
    $script:IsolatedRegistries += $iso11
    foreach ($rel in 'tools\build\Build-Tests.ps1', 'tools\vs_compile.ps1', 'tools\lib\NativeExit.ps1', 'tools\lib\SourceDigest.ps1',
                     'tools\lib\AvbTestRegistry.ps1', 'tools\lib\HilLock.ps1') {
        New-Item -ItemType Directory -Path (Split-Path (Join-Path $iso11 $rel) -Parent) -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoRoot $rel) -Destination (Join-Path $iso11 $rel)
    }
    foreach ($src in 'tests\diagnostic\intel_avb_diagnostics.c', 'tests\iso\iso_other.c') {
        New-Item -ItemType Directory -Path (Split-Path (Join-Path $iso11 $src) -Parent) -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $iso11 $src) -Encoding ASCII -Value @('#ifndef VARIANT', '#define VARIANT 0', '#endif', 'int main(void) { return VARIANT; }')
    }
    $prog11 = New-IsoProgram 'iso_other' 1 ''
    $diag11 = New-IsoProgram 'intel_avb_diagnostics' 2 ''
    $diag11.build.targets[0].properties['Source'] = 'tests/diagnostic/intel_avb_diagnostics.c'
    $diag11.build.targets[0].properties['Includes'] = '/DVARIANT=3'
    $diag11.build.targets[0].properties['DiagnosticTool'] = $true
    $diag11.artifact.classification = 'Diagnostic: TEST-COMPLETE-011 isolated diagnostic tool'
    $diag11.invocations = @()
    $model11 = [ordered]@{ schemaVersion = 1; suites = @([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 }); programs = @($prog11, $diag11) }
    New-Item -ItemType Directory -Path (Join-Path $iso11 'tests') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $iso11 'tests\Registry.json'), (ConvertTo-Json -InputObject $model11 -Depth 40), (New-Object System.Text.UTF8Encoding($false)))
    $read11 = Read-AvbTestRegistry -Path (Join-Path $iso11 'tests\Registry.json')
    if (@(Get-ProblemList $read11).Count) { $why11 += "setup: the isolated registry is not valid: $((Get-ProblemList $read11) -join '; ')" }
    else {
        $ErrorActionPreference = 'Continue'
        try {
            $lines11 = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File (Join-Path $iso11 'tools\build\Build-Tests.ps1') -Configuration Debug -TestName iso_other -BuildDiagnosticTools -ShowDetails 2>&1 | ForEach-Object { [string]$_ })
            $exit11 = $LASTEXITCODE
        } finally { $ErrorActionPreference = 'Stop' }
        $out11 = Join-Path $iso11 'build\tools\avb_test\x64\Debug'
        $exe11 = Join-Path $out11 'intel_avb_diagnostics.exe'
        $diagBuilds = @($lines11 | Where-Object { $_ -match '^Building: intel_avb_diagnostics$|Building intel_avb_diagnostics\.exe' }).Count
        if ($exit11 -ne 0) { $why11 += "exit $exit11 (expected 0)" }
        if ($diagBuilds -ne 1) { $why11 += "intel_avb_diagnostics built $diagBuilds time(s) in one call (expected 1)" }
        if (@($lines11 | Where-Object { $_ -match 'Command: cl .*/DVARIANT=3 .*tests/diagnostic/intel_avb_diagnostics\.c' }).Count -ne 1) { $why11 += 'no compiler command from the registry definition (Includes /DVARIANT=3) for the tool' }
        if (-not (Test-Path -LiteralPath $exe11)) { $why11 += "no artifact $exe11" }
        else {
            $ErrorActionPreference = 'Continue'; & $exe11 | Out-Null; $code11 = $LASTEXITCODE; $ErrorActionPreference = 'Stop'
            if ($code11 -ne 3) { $why11 += "the final artifact returns $code11, not 3: it was not built from the registry definition" }
        }
        $man11 = Join-Path $out11 'test-build-manifest.json'
        if (-not (Test-Path -LiteralPath $man11)) { $why11 += 'no manifest written' }
        else {
            $e11 = @((Get-Content -LiteralPath $man11 -Raw | ConvertFrom-Json).entries | Where-Object { $_.name -ceq 'intel_avb_diagnostics' })
            if ($e11.Count -ne 1 -or [string]$e11[0].status -cne 'built') { $why11 += "manifest entry intel_avb_diagnostics: $(if ($e11.Count) { "status $($e11[0].status) ($($e11[0].reason))" } else { 'missing' }) (expected built)" }
            elseif ((Test-Path -LiteralPath $exe11) -and [string]$e11[0].sha256 -cne (Get-FileHash -LiteralPath $exe11 -Algorithm SHA256).Hash) { $why11 += "manifest SHA256 $($e11[0].sha256) is not the artifact's after the build ($((Get-FileHash -LiteralPath $exe11 -Algorithm SHA256).Hash))" }
        }
        if (@($lines11 | Where-Object { $_ -match '=> Checking System Capabilities' }).Count -ne 1) { $why11 += 'the system capability checks of the switch did not run' }
        if ($why11.Count) { $why11 += "output: $((@($lines11) | Where-Object { $_ -match 'Building|Command:|FAIL|ERROR|SKIP|BLOCKED|Visual Studio|intel_avb_diagnostics' }) -join ' | ')" }
    }
    tc_check 'TEST-COMPLETE-011-diagnostic-tool-is-built-once-from-its-registry-definition-and-recorded' ($why11.Count -eq 0) ($why11 -join '; ')

    # 012 (PR #551 review r4854548051): the build manifest attests the canonical checkout (its build-input digest); an external
    #      registry file must not drive a real build.  Isolated checkout whose canonical registry builds iso_variant with
    #      Includes /DVARIANT=4 (the binary returns 4); an external registry file differs only in /DVARIANT=5.
    #      (b) the real build from the canonical registry: exit 0, the artifact returns 4, its manifest entry is built with
    #          the artifact's SHA-256;
    #      (a) the same call with -RegistryPath <external file>: refused before the machine lock, the toolchain and the
    #          compiler, naming -ListOnly; the artifact and the manifest of (b) are unchanged.
    $why12 = @()
    $p12 = New-IsoProgram 'iso_variant' 1 ''
    $p12.build.targets[0].properties['Includes'] = '/DVARIANT=4'
    $m12 = [ordered]@{ schemaVersion = 1; suites = @([ordered]@{ id = 'Unit'; defaultTimeoutSeconds = 60 }); programs = @($p12) }
    $iso12 = New-IsolatedBuildCheckout 'avb-registrypath' $m12
    New-Item -ItemType Directory -Path (Join-Path $iso12 'tests\iso') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $iso12 'tests\iso\iso_variant.c') -Encoding ASCII -Value @('#ifndef VARIANT', '#define VARIANT 0', '#endif', 'int main(void) { return VARIANT; }')
    $p12.build.targets[0].properties['Includes'] = '/DVARIANT=5'
    $ext12 = Write-IsolatedRegistry $m12
    $exe12 = Join-Path $iso12 'build\tools\avb_test\x64\Debug\iso_variant.exe'
    $man12 = Join-Path $iso12 'build\tools\avb_test\x64\Debug\test-build-manifest.json'
    $run12 = { if (Test-Path -LiteralPath $exe12) { $ErrorActionPreference = 'Continue'; & $exe12 | Out-Null; $LASTEXITCODE } else { '<none>' } }
    $hash12 = { param($f) if (Test-Path -LiteralPath $f) { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash } else { '<none>' } }
    $rb = Invoke-IsolatedBuild $iso12 @('-Configuration', 'Debug', '-TestName', 'iso_variant')
    $codeB = & $run12; $exeB = & $hash12 $exe12; $manB = & $hash12 $man12
    if ($rb.Exit -ne 0) { $why12 += "(b) canonical build exit $($rb.Exit) (expected 0): $((@($rb.Lines) | Where-Object { $_ -match 'FAIL|ERROR|BLOCKED' }) -join ' | ')" }
    if ([string]$codeB -ne '4') { $why12 += "(b) the artifact returns $codeB, not 4 (canonical /DVARIANT=4)" }
    $eB = @(if (Test-Path -LiteralPath $man12) { (Get-Content -LiteralPath $man12 -Raw | ConvertFrom-Json).entries | Where-Object { $_.name -ceq 'iso_variant' } })
    if ($eB.Count -ne 1 -or [string]$eB[0].status -cne 'built' -or [string]$eB[0].sha256 -cne $exeB) { $why12 += "(b) manifest entry iso_variant: $(if ($eB.Count) { "status $($eB[0].status), sha256 $($eB[0].sha256)" } else { 'missing' }) (expected built, $exeB)" }
    $ra = Invoke-IsolatedBuild $iso12 @('-RegistryPath', $ext12, '-Configuration', 'Debug', '-TestName', 'iso_variant')
    $outA = @($ra.Lines) -join "`n"
    if ($ra.Exit -ne 1) { $why12 += "(a) -RegistryPath real build exit $($ra.Exit), expected 1" }
    if ($outA -notmatch '\[BLOCKED\] Build-Tests:[^\r\n]*-RegistryPath[^\r\n]*-ListOnly') { $why12 += '(a) no [BLOCKED] Build-Tests line naming -RegistryPath and -ListOnly' }
    foreach ($late in 'Machine lock held', 'Locating Visual Studio', 'Building: ') { if ($outA -match [regex]::Escape($late)) { $why12 += "(a) reached '$late' before refusing" } }
    $codeA = & $run12
    if ((& $hash12 $exe12) -cne $exeB -or [string]$codeA -ne '4') { $why12 += "(a) the artifact changed (returns $codeA; SHA-256 $(& $hash12 $exe12), was $exeB)" }
    if ((& $hash12 $man12) -cne $manB) { $why12 += '(a) the manifest changed' }
    if ($why12.Count) { $why12 += "(a) output: $((@($ra.Lines) | Where-Object { $_ -match 'Building|Command:|FAIL|ERROR|BLOCKED|MANIFEST' } | Select-Object -First 8) -join ' | ')" }
    tc_check 'TEST-COMPLETE-012-real-build-reads-only-the-canonical-registry-external-registry-is-list-only' ($why12.Count -eq 0) ($why12 -join '; ')
} finally {
    foreach ($p in $IsolatedRegistries) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-COMPLETE: artifacts disappear from verification" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-COMPLETE: every artifact is accounted for" -ForegroundColor Green
exit 0
