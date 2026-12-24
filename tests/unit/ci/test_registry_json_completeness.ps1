# TEST-REGISTRY-JSON-001: tests/Registry.json characterizes the current build and runner registration tables.
# Verifies: #486 (REQ-F-TEST-REGISTRY-001)
# Architecture: #552 (ADR-TEST-REGISTRY-001), #132 (ADR-TEST-001, execution entry-point clarification).
#
# Offline, static characterization.  It executes no build recipe, test binary or HIL step.  The registry is read and
# validated (closed schema, identities, references) only through the shared reader tools/lib/AvbTestRegistry.ps1 (#486
# comment 7447283608, reader contract); this test is its first consumer.  tools/build/Build-Tests.ps1 builds from the
# registry through the same reader (#486 build migration); tools/test/Run-Tests-CI.ps1 remains the authority for test
# execution, and Run-Tests-CI.ps1 selects its suite entries from it through the same reader (#486 suite migration).
# The expected data is taken independently, never from the registry itself: the build targets from
# tests/unit/ci/fixtures/build-targets-pre-migration.json - the $AllTests catalogue of Build-Tests.ps1 at 68e74d5, the
# last revision that kept one, extracted once from its git blob - as a preservation reference (every target and property
# unchanged and in order, additions reported as DELTA lines); the suite entries likewise from
# tests/unit/ci/fixtures/runner-suites-pre-migration.json - the suite lists of Run-Tests-CI.ps1 at 4edc941, the last
# revision that kept them, extracted once from its git blob - as a preservation reference (every membership unchanged,
# additions reported as DELTA lines); the per-test policy (safety classes, fixed and per-adapter timeouts, artifact
# classifications, the informational hardware list, each entry's issue references) likewise from
# tests/unit/ci/fixtures/runner-policy-pre-migration.json - the tables of Run-Tests-CI.ps1 at e21acaf, the last revision
# that kept them, extracted once from its git blob - as a preservation reference (a changed or lost policy fails, an added
# one is a DELTA line, a change listed with its approval in $AuthorizedPolicyChanges is an AUTHORIZED line; the runner
# reads its policy from the registry through the shared reader since #486); and, for a
# runner that still keeps lists or tables, from the syntax tree of Run-Tests-CI.ps1 every runner
# suite entry with its exact spelling, program, argument vector, suite, disposition (scheduled / coverage-gap / attended-only) and position; coverage-gap and
# attended-only reasons; safety class; fixed and per-adapter timeouts; artifact classifications; the informational
# hardware list; suite default timeouts and the All derivation; and the issue references written in the trailing comment
# of each entry line.  Entry keys and program names use the runner's own functions (ConvertTo-AvbHilEntryKey,
# Get-HilBinName), loaded from its syntax tree.  The argument vector is the Windows command-line split of the text the
# runner passes as ProcessStartInfo.Arguments; a quoted argument fails closed until this model is extended.
#
# The registry shape follows #486 comment 7447888822: root schemaVersion / suites[] / programs[] only; one program record
# per executable or script with its artifact, build definition and all invocations.  Rules about which execution paths are
# admissible stay in this test and in tests/unit/ci/test_hil_dispatch_paths.ps1; they are no registry data.
#
# The table comparisons above cannot see what never was in a frozen table: an unregistered .c probe passed them at
# 3f35b02.  Independently of the tables (#486 AC-08/09, Q 2026-12-11), source-inventory and program-modes derive from the
# checkout itself which files below tests/ and which directly selectable arguments must be registered (section "Source
# inventory and selectable arguments"); source-accounting-fixtures (synthetic, one per reach rule and parser form) and
# source-accounting-real-tree (on a copy of the checkout: a new test source with main(), a new row of the
# test_ioctl_tas case table, a new mode in tas_gate_investigation, a program classified Diagnostic, and a --help
# alternative added to a registered program, which must stay without finding)
# prove that what is introduced after the snapshots is named by them while every table comparison stays green;
# parameter-registration-real-tree (#486 AC-16/17 class 1a) changes, removes and corrupts the registered value of the
# first registered parameter on a copy of the registry and follows it through the source accounting and the runner's
# argument resolution; runner-environment-derivation (synthetic runner tree) and runner-environment-real-tree (each
# variable the runner provides, its assignments removed) prove the group A rule below.
# A parameter that takes a value in a program classified Diagnostic is accounted for by that program's diagnosticOptions
# record of the same argument (#486 AC-16/17 group B): the record's usage shows one <placeholder> after the argument for
# each value position the parameter's branch reads - fewer is a program-modes finding; no value is registered, and a
# parameter without a record stays an open AC-16/17 line.  diagnostic-option-real-tree removes the record with the most
# value positions (its lines must open again) and cuts its usage to one placeholder (program-modes must name it).
# An input that no registered invocation, runner or diagnostic option gives - an environment variable, a parameter that
# takes a value, a free script parameter, a lone positional value - is accounted for by an operatorInputs declaration
# (#486 AC-16/17 group C) in the record of the file that reads it: a script's own record, or the program-source record
# of a C/C++ source that registered executables build (one per file, no consumer, no value).  The declaration is looked
# up by that file's path, so it covers every program building the file whatever the record order; a declaration no
# program's reading of its file matches is stale, one also given by an invocation, the runner or a diagnostic option is
# a second authority (program-modes); a second program-source record of a file, one of a script, or one of a file no
# registered executable builds is a source-inventory finding.  operator-input-real-tree reverses programs[] (same
# result), removes the declaration shared by the most programs (exactly its lines open again) and adds a second
# program-source record of its file (source-inventory names it).
# suite-placement (#486 comment 7349333655) refuses a hardware test - a safety class, or an executable whose own sources
# open \\.\IntelAvbFilter - without a membership in HardwareUnit, HardwareIntegration or HardwareManualExecution, and in
# Unit or Integration, where the executor runs a classified member offline: accepted only when the executable's compiled
# sources are found and use no device token (OFFLINE-EXCEPTION lines).  suite-placement-real-tree opens the device in the
# source of a Unit executable on a copy of the checkout and must name exactly that program.
#
# Run-Tests.ps1 selects from the registry too (#486 Increment 3, AC-01): runner-no-catalogue-static finds any string in
# it that names a registered program; runner-selection-parity compares the registry's sets Quick, StaticVerification and
# HardwareOnly and its suites[].fullRunOrder with tests/unit/ci/fixtures/run-tests-selection-pre-migration.json - the
# selection lists of Run-Tests.ps1 at 9bf1b03, the last revision that kept them, extracted once from its git blob - and
# runner-selection-parity-probes proves on mutated copies that a lost member, a changed order and a lost position fail.
#
# -RegistryPath checks another file (fixture runs).  Without it, the registry under tests/ is checked and then mutated in
# memory into one fixture per defect class; each fixture must fail exactly its own check with a diagnostic that names the
# mutated record.  A green run is characterization evidence only: the test runners do not read the registry yet, so it
# proves no runner migration, no HIL behaviour and no #486 acceptance (#486 comment 7447767986, Finding 7).  The build
# selection from the registry is exercised by tests/unit/ci/test_artifact_completeness.ps1.
# In the same mode, reader-contract checks the shared reader itself on a synthetic registry: the model it returns must
# equal an independently parsed model in every property, value, array order and argument boundary.
#
# -BaselineRef <git revision> adds the preservation check (baseline-preserved): the same baseline is built from
# Build-Tests.ps1 and Run-Tests-CI.ps1 as committed at that revision (git object store, not the working tree; for a
# revision whose Build-Tests.ps1 has no $AllTests, the build targets of its committed tests/Registry.json), and every
# build target with its properties and order, artifact classification, variant, argument vector, suite assignment with
# disposition, reason and relative position, safety class, timeout, informational membership, issue reference and suite
# declaration of that revision must be in the registry unchanged.  A removal from runner and registry together is caught
# here, which the parity checks above cannot see.  Additions are allowed and listed one by one as DELTA lines.  The
# reference is the committed scripts, never a list kept in this test.
param([string]$RegistryPath, [string]$BaselineRef)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
. (Join-Path $root 'tools\lib\AvbTestRegistry.ps1')
$defaultRegistry = Get-AvbTestRegistryPath
if (-not $RegistryPath) { $RegistryPath = $defaultRegistry }
$selfCheck = ([System.IO.Path]::GetFullPath($RegistryPath) -eq [System.IO.Path]::GetFullPath($defaultRegistry))
$buildPath = Join-Path $root 'tools\build\Build-Tests.ps1'
$ciPath    = Join-Path $root 'tools\test\Run-Tests-CI.ps1'
$localPath = Join-Path $root 'tools\test\Run-Tests.ps1'
$elevPath  = Join-Path $root 'tools\test\Run-Tests-Elevated.ps1'

$script:passed = 0; $script:failed = 0
# One line per check in the case form tools/test/Convert-Logs-To-JUnit.ps1 records: "[PASS] <case id>" or
# "[FAIL] <case id> (<every problem, one line>)".  The converter names the case by the text before the trailing
# parenthesis, so the id stays stable and the diagnostics travel in the failure message.
function Write-Check([string]$Id, [string[]]$Problems) {
    $case = "TEST-REGISTRY-JSON-001-$Id"
    if (@($Problems).Count -eq 0) { $script:passed++; Write-Host "[PASS] $case" }
    else { $script:failed++; Write-Host ("[FAIL] {0} ({1})" -f $case, ((@($Problems) -join '; ') -replace '\s*[\r\n]+\s*', ' ')) -ForegroundColor Red }
}
function Get-P($Object, [string]$Name) {
    if ($null -eq $Object -or $Object -isnot [System.Management.Automation.PSCustomObject]) { return $null }
    $p = $Object.PSObject.Properties[$Name]; if ($null -eq $p) { return $null }; return $p.Value
}
function Test-Has($Object, [string]$Name) { return ($Object -is [System.Management.Automation.PSCustomObject] -and $null -ne $Object.PSObject.Properties[$Name]) }
function ConvertTo-Js($v) { ConvertTo-Json -InputObject $v -Depth 30 -Compress }

# ---------------------------------------------------------------------------------------------------------------------
# Independent baseline from the scripts' syntax trees
# ---------------------------------------------------------------------------------------------------------------------
# The runner's own entry-key rule (ConvertTo-AvbHilEntryKey, Get-HilBinName) as written in one version of Run-Tests-CI.ps1.
# Returns the definitions; the caller dot-sources them into its own scope.
function Get-RunnerKeyFunctions($CiAst, [string]$Origin) {
    foreach ($fn in 'ConvertTo-AvbHilEntryKey', 'Get-HilBinName') {
        $def = $CiAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fn }, $true)
        if (-not $def) { throw "Run-Tests-CI.ps1 ($Origin) defines no $fn (characterization needs the runner's own entry-key rule)" }
        $def.Extent.Text
    }
}
function Get-Assignment($Ast, [string]$Name) {
    $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq ('$' + $Name) }, $true) | Select-Object -First 1
}
function Get-AstValue($n) {
    if ($n -is [System.Management.Automation.Language.PipelineAst] -and $n.PipelineElements.Count -eq 1 -and $n.PipelineElements[0] -is [System.Management.Automation.Language.CommandExpressionAst]) { return Get-AstValue $n.PipelineElements[0].Expression }
    if ($n -is [System.Management.Automation.Language.StringConstantExpressionAst]) { return $n.Value }
    if ($n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { return ([string]$n.Value).Replace('$WdkKmDir', ('$' + '{WdkKmDir}')) }
    if ($n -is [System.Management.Automation.Language.ConstantExpressionAst]) { return $n.Value }
    if ($n -is [System.Management.Automation.Language.VariableExpressionAst]) {
        if ($n.VariablePath.UserPath -ieq 'true') { return $true }
        if ($n.VariablePath.UserPath -ieq 'false') { return $false }
        return $n.Extent.Text
    }
    if ($n -is [System.Management.Automation.Language.HashtableAst]) { $h = [ordered]@{}; foreach ($p in $n.KeyValuePairs) { $h[[string]$p.Item1.Value] = Get-AstValue $p.Item2 }; return $h }
    return $n.Extent.Text
}
# Windows command-line split of the argument text the runner passes as ProcessStartInfo.Arguments (quote-free texts only).
function Get-ArgVector([string]$Entry) {
    if ($Entry.StartsWith('ps1:')) { return @() }
    $p = $Entry -split '\s+', 2
    if ($p.Count -lt 2 -or -not $p[1].Trim()) { return @() }
    if ($p[1].Contains('"')) { throw "runner entry '$Entry' quotes an argument: extend the argument-vector model before characterizing it" }
    return @($p[1].Trim() -split '\s+')
}

$SuiteLists = [ordered]@{ Unit = 'UnitTests'; Integration = 'IntegrationTests'; HardwareUnit = 'HardwareUnitTests'; HardwareIntegration = 'HardwareIntegrationTests' }
$GapTables  = [ordered]@{ HardwareUnit = 'HardwareUnitCoverageGaps'; HardwareIntegration = 'HardwareIntegrationCoverageGaps' }
$AttTables  = [ordered]@{ HardwareIntegration = 'HardwareIntegrationAttendedOnly' }
$InfoSets   = [ordered]@{ HardwareDependentTests = 'HardwareDependentTests' }

# Suite reference after the #486 suite migration, as table entries (Key as written, Value = reason or $null, Line 0, Refs):
# from the runner-suite fixture (tables{}: the lists of the last runner that kept them, with the issue references of each
# entry line) or from the registry of an earlier revision (programs[]: its suite selection through the shared reader, with
# its traceability references).  All = the suites the All suite derives from.
function ConvertTo-AvbSuiteReference($Doc, [string]$Origin) {
    $t = @{}; $all = $null
    # The runner's suite default timeouts at the fixture's revision (suiteDefaultTimeouts, added once from the same git blob,
    # #486 Increment 6): the reference once no entry point keeps them (executor-no-suite-defaults-static).
    $defaults = [ordered]@{}
    if (Test-Has $Doc 'suiteDefaultTimeouts') { foreach ($q in @($Doc.suiteDefaultTimeouts.PSObject.Properties)) { $defaults[$q.Name] = [int]$q.Value } }
    if (Test-Has $Doc 'tables') {
        foreach ($q in @($Doc.tables.PSObject.Properties)) {
            $t[$q.Name] = @(foreach ($e in @($q.Value)) { if ($null -ne $e) {
                [pscustomobject]@{ Key = [string](Get-P $e 'entry'); Value = $(if (Test-Has $e 'reason') { [string](Get-P $e 'reason') } else { $null }); Line = 0
                                   Refs = @(@(Get-P $e 'issueRefs') | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ }) } } })
        }
        $a = @(@($Doc.suites) | Where-Object { [string](Get-P $_ 'id') -ceq 'All' }) | Select-Object -First 1
        if ($a) { $all = @(foreach ($ln in @(Get-P $a 'derivedFromLists')) { @($SuiteLists.Keys | Where-Object { $SuiteLists[$_] -eq [string]$ln }) }) }
    } elseif (Test-Has $Doc 'programs') {
        $refs = @{}
        foreach ($pr in @($Doc.programs)) { foreach ($v in @(Get-P $pr 'invocations')) { if ($null -eq $v) { continue }
            $r = @(@(Get-P (Get-P $v 'traceability') 'issueRefs') | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
            $refs[[string](Get-P $v 'runnerKey')] = $r
            foreach ($m in @(Get-P $v 'suiteMemberships')) { if ($m -and [string](Get-P $m 'spelling')) { $refs[[string](Get-P $m 'spelling')] = $r } } } }
        $row = { param([string]$e, $reason) [pscustomobject]@{ Key = $e; Value = $reason; Line = 0; Refs = @(if ($refs.ContainsKey($e)) { $refs[$e] }) } }
        foreach ($sid in $SuiteLists.Keys) { $sel = Get-AvbTestSuiteSelection -Registry $Doc -Suite $sid; $t[$SuiteLists[$sid]] = @(foreach ($e in @($sel.Scheduled)) { & $row $e $null }) }
        foreach ($pair in @(@($GapTables, 'CoverageGaps'), @($AttTables, 'AttendedOnly'))) {
            foreach ($sid in $pair[0].Keys) { $map = (Get-AvbTestSuiteSelection -Registry $Doc -Suite $sid).($pair[1]); $t[$pair[0][$sid]] = @(foreach ($e in @($map.Keys)) { & $row $e $map[$e] }) }
        }
        $a = @(@($Doc.suites) | Where-Object { [string](Get-P $_ 'id') -ceq 'All' }) | Select-Object -First 1
        if ($a) { $all = @(@(Get-P $a 'derivedFrom') | ForEach-Object { [string]$_ }) }
        # A registry of an earlier revision (-BaselineRef): its declared suite defaults are the reference.
        foreach ($sd in @($Doc.suites)) { if ($sd -and $null -ne (Get-P $sd 'defaultTimeoutSeconds')) { $defaults[[string](Get-P $sd 'id')] = [int](Get-P $sd 'defaultTimeoutSeconds') } }
    } else { throw "$Origin holds neither tables{} nor programs[]" }
    return @{ Tables = $t; All = $all; Defaults = $defaults }
}

# Per-test policy reference after the #486 policy migration, as table entries (Key as written, Value, Line 0, Refs): from the
# runner-policy fixture (tables{}: the five tables of the last runner that kept them, with the issue references of each entry
# line) or from the registry of an earlier revision (programs[]: executionPolicy, informationalMemberships and
# artifact.classification, with its traceability references).
$PolicyTables = @('HardwareDependentTests', 'TestArtifactClassification', 'HilTestSafety', 'HilTestTimeoutSeconds', 'HilTestTimeoutPerAdapter')
function ConvertTo-AvbPolicyReference($Doc, [string]$Origin) {
    $t = @{}
    $toMap = { param($v) if ($v -is [System.Management.Automation.PSCustomObject]) { $m = [ordered]@{}; foreach ($x in @($v.PSObject.Properties)) { $m[$x.Name] = $x.Value }; return $m }; return $v }
    if (Test-Has $Doc 'tables') {
        foreach ($q in @($Doc.tables.PSObject.Properties)) {
            $t[$q.Name] = @(foreach ($e in @($q.Value)) { if ($null -ne $e) {
                [pscustomobject]@{ Key = [string](Get-P $e 'entry'); Value = $(if (Test-Has $e 'value') { & $toMap (Get-P $e 'value') } else { $null }); Line = 0
                                   Refs = @(@(Get-P $e 'issueRefs') | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ }) } } })
        }
    } elseif (Test-Has $Doc 'programs') {
        foreach ($n in $PolicyTables) { $t[$n] = @() }
        $info = @()
        foreach ($pr in @($Doc.programs)) {
            $a = Get-P $pr 'artifact'
            if ($a -and $null -ne (Get-P $a 'classification')) { $t['TestArtifactClassification'] += [pscustomobject]@{ Key = [string](Get-P $a 'id'); Value = [string](Get-P $a 'classification'); Line = 0; Refs = @() } }
            foreach ($v in @(Get-P $pr 'invocations')) { if ($null -eq $v) { continue }
                $k = [string](Get-P $v 'runnerKey')
                $r = @(@(Get-P (Get-P $v 'traceability') 'issueRefs') | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
                $pol = Get-P $v 'executionPolicy'
                if ($pol -and $null -ne (Get-P $pol 'safetyClass')) { $t['HilTestSafety'] += [pscustomobject]@{ Key = $k; Value = [string](Get-P $pol 'safetyClass'); Line = 0; Refs = $r } }
                if ($pol -and $null -ne (Get-P $pol 'fixedTimeoutSeconds')) { $t['HilTestTimeoutSeconds'] += [pscustomobject]@{ Key = $k; Value = [int](Get-P $pol 'fixedTimeoutSeconds'); Line = 0; Refs = $r } }
                if ($pol -and $null -ne (Get-P $pol 'perAdapterTimeout')) { $t['HilTestTimeoutPerAdapter'] += [pscustomobject]@{ Key = $k; Value = (& $toMap (Get-P $pol 'perAdapterTimeout')); Line = 0; Refs = $r } }
                foreach ($m in @(Get-P $v 'informationalMemberships')) { if ($m -and [string](Get-P $m 'setId') -ceq 'HardwareDependentTests') { $info += [pscustomobject]@{ Order = [long](Get-P $m 'order'); Row = [pscustomobject]@{ Key = $k; Value = $null; Line = 0; Refs = $r } } } }
            }
        }
        $t['HardwareDependentTests'] = @($info | Sort-Object Order | ForEach-Object { $_.Row })
    } else { throw "$Origin holds neither tables{} nor programs[]" }
    foreach ($n in $PolicyTables) { if (-not $t.ContainsKey($n)) { throw "$Origin holds no $n table" } }
    return $t
}

# Baseline of one version of the two scripts, from their texts.  Both are passed as UTF-8 text (the repository encoding):
# Build-Tests.ps1 has no BOM, so Windows PowerShell's own ParseFile / Get-Content would decode its non-ASCII text (e.g. the
# section sign in Standard) as ANSI.  $Origin names the version in diagnostics.
function New-AvbRegistryBaseline([string]$BuildText, [string]$CiText, [string]$Origin, [string]$TargetsText, [string]$TargetsOrigin, [string]$SuitesText, [string]$SuitesOrigin, [string]$PolicyText, [string]$PolicyOrigin) {
    $ciTokens = $null
    $ba = [System.Management.Automation.Language.Parser]::ParseInput($BuildText, "Build-Tests.ps1 ($Origin)", [ref]$null, [ref]$null)
    $ca = [System.Management.Automation.Language.Parser]::ParseInput($CiText, "Run-Tests-CI.ps1 ($Origin)", [ref]$ciTokens, [ref]$null)
    foreach ($def in @(Get-RunnerKeyFunctions $ca $Origin)) { . ([scriptblock]::Create($def)) }   # this version's own entry-key rule
    # Suite lists: the runner's own while it keeps them (exact parity).  After the #486 suite migration Run-Tests-CI.ps1
    # selects from the registry and keeps none; the reference is then $SuitesText - the runner-suite fixture (working tree)
    # or the registry of an earlier revision (-BaselineRef) - a preservation reference (additions are deltas).
    $suiteRef = $null
    if (-not (Get-Assignment $ca 'UnitTests')) {
        if (-not $SuitesText) { throw "Run-Tests-CI.ps1 ($Origin) keeps no suite lists and no suite reference was given" }
        $suiteRef = ConvertTo-AvbSuiteReference (ConvertFrom-Json $SuitesText) $SuitesOrigin
    }
    # Per-test policy tables: the runner's own while it keeps them as literals (exact parity).  After the #486 policy
    # migration Run-Tests-CI.ps1 reads them from the registry through the shared reader and keeps none; the reference is then
    # $PolicyText - the runner-policy fixture (working tree) or the registry of an earlier revision (-BaselineRef) - a
    # preservation reference (an added policy is a delta; a changed or lost one is a finding).
    $policyRef = $null
    $sa = Get-Assignment $ca 'HilTestSafety'
    if (-not $sa -or -not $sa.Right.Find({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)) {
        if (-not $PolicyText) { throw "Run-Tests-CI.ps1 ($Origin) keeps no policy tables and no policy reference was given" }
        $policyRef = ConvertTo-AvbPolicyReference (ConvertFrom-Json $PolicyText) $PolicyOrigin
    }
    # Ordered entries of a list or hashtable table: Key (as written), Value, Line.
    function Get-TableEntries([string]$Name) {
        if ($null -ne $suiteRef -and $suiteRef.Tables.ContainsKey($Name)) { return @($suiteRef.Tables[$Name]) }
        if ($null -ne $policyRef -and $policyRef.ContainsKey($Name)) { return @($policyRef[$Name]) }
        $a = Get-Assignment $ca $Name
        if (-not $a) { throw "Run-Tests-CI.ps1 ($Origin) has no `$$Name table" }
        $h = $a.Right.Find({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)
        if ($h) { return @(foreach ($kv in $h.KeyValuePairs) { [pscustomobject]@{ Key = [string]$kv.Item1.Value; Value = (Get-AstValue $kv.Item2); Line = $kv.Item1.Extent.StartLineNumber; Refs = @() } }) }
        return @($a.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { [pscustomobject]@{ Key = [string]$_.Value; Value = $null; Line = $_.Extent.StartLineNumber; Refs = @() } })
    }
    # Issue references (#N) in the trailing comment of an entry's line.  Comment lines above an entry are not attributed.
    $commentByLine = @{}
    foreach ($t in $ciTokens) { if ($t.Kind -eq [System.Management.Automation.Language.TokenKind]::Comment) { $commentByLine[$t.Extent.StartLineNumber] = $t.Text } }
    function Get-LineRefs([int]$Line) {
        if (-not $commentByLine.ContainsKey($Line)) { return @() }
        return @([regex]::Matches($commentByLine[$Line], '#(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    }
    $B = @{ Members = @{}; Spelled = @{}; Safety = @{}; Fixed = @{}; PerAdapter = @{}; Info = @{}; Refs = @{}; Keys = [ordered]@{} }
    function Add-BaselineKey([string]$Key, [int]$Line, [int[]]$Refs = @()) {
        if (-not $B.Keys.Contains($Key)) { $B.Keys[$Key] = $true; $B.Refs[$Key] = @() }
        $B.Refs[$Key] = @(@($B.Refs[$Key]) + @(Get-LineRefs $Line) + @($Refs) | Sort-Object -Unique)
    }
    function Add-BaselineMember([string]$Key, [string]$Text) { if (-not $B.Members.ContainsKey($Key)) { $B.Members[$Key] = @() }; $B.Members[$Key] += $Text }
    foreach ($sid in $SuiteLists.Keys) {
        $i = 0
        foreach ($e in (Get-TableEntries $SuiteLists[$sid])) {
            $i++; $k = ConvertTo-AvbHilEntryKey $e.Key; Add-BaselineKey $k $e.Line $e.Refs
            $B.Spelled[$k] = $e.Key
            Add-BaselineMember $k ("{0}|scheduled|{1}|{2}|" -f $sid, $i, $(if ($e.Key -cne $k) { $e.Key } else { '' }))
        }
    }
    foreach ($pair in @(@($GapTables, 'coverage-gap'), @($AttTables, 'attended-only'))) {
        foreach ($sid in $pair[0].Keys) {
            $i = 0
            foreach ($e in (Get-TableEntries $pair[0][$sid])) {
                $i++; $k = ConvertTo-AvbHilEntryKey $e.Key; Add-BaselineKey $k $e.Line $e.Refs
                Add-BaselineMember $k ("{0}|{1}|{2}|{3}|{4}" -f $sid, $pair[1], $i, $(if ($e.Key -cne $k) { $e.Key } else { '' }), [string]$e.Value)
            }
        }
    }
    foreach ($e in (Get-TableEntries 'HilTestSafety'))            { Add-BaselineKey $e.Key $e.Line $e.Refs; $B.Safety[$e.Key] = [string]$e.Value }
    foreach ($e in (Get-TableEntries 'HilTestTimeoutSeconds'))    { Add-BaselineKey $e.Key $e.Line $e.Refs; $B.Fixed[$e.Key] = [int]$e.Value }
    foreach ($e in (Get-TableEntries 'HilTestTimeoutPerAdapter')) { Add-BaselineKey $e.Key $e.Line $e.Refs; $B.PerAdapter[$e.Key] = (@($e.Value.Keys | Sort-Object | ForEach-Object { "$_=$($e.Value[$_])" }) -join ';') }
    foreach ($set in $InfoSets.Keys) {
        $i = 0
        foreach ($e in (Get-TableEntries $InfoSets[$set])) { $i++; $k = ConvertTo-AvbHilEntryKey $e.Key; Add-BaselineKey $k $e.Line $e.Refs; if (-not $B.Info.ContainsKey($k)) { $B.Info[$k] = @() }; $B.Info[$k] += "$set|$i" }
    }
    $B.Classification = [ordered]@{}; foreach ($e in (Get-TableEntries 'TestArtifactClassification')) { $B.Classification[$e.Key] = [string]$e.Value }
    # Build targets, every authored property, in their order.  A Build-Tests.ps1 that still keeps its $AllTests catalogue
    # is the reference (exact parity).  After the #486 migration Build-Tests.ps1 builds from the registry and keeps no
    # catalogue; the reference is then $TargetsText: the build-target fixture (working tree) or the registry of an
    # earlier revision (-BaselineRef), both preservation references (existing targets unchanged, additions are deltas).
    $B.Targets = @()
    $at = Get-Assignment $ba 'AllTests'
    if ($at) {
        $B.TargetsSource = "Build-Tests.ps1 `$AllTests ($Origin)"; $B.TargetsExact = $true
        foreach ($h in @($at.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true))) {
            $p = [ordered]@{}; foreach ($kv in $h.KeyValuePairs) { $p[[string]$kv.Item1.Value] = Get-AstValue $kv.Item2 }
            if ($p.Contains('Name')) { $B.Targets += , $p }
        }
    } elseif ($TargetsText) {
        $B.TargetsSource = $TargetsOrigin; $B.TargetsExact = $false
        $doc = ConvertFrom-Json $TargetsText
        $list = if (Test-Has $doc 'targets') { @($doc.targets) }   # build-target fixture
                elseif (Test-Has $doc 'programs') { @(foreach ($p in @($doc.programs)) { if ([string](Get-P $p 'kind') -ceq 'executable') { foreach ($t in @(Get-P (Get-P $p 'build') 'targets')) { if ($t) { Get-P $t 'properties' } } } }) }   # a registry
                else { throw "$TargetsOrigin holds neither targets[] nor programs[]" }
        foreach ($t in $list) { $p = [ordered]@{}; foreach ($q in @($t.PSObject.Properties)) { $p[$q.Name] = $q.Value }; $B.Targets += , $p }
        if ($B.Targets.Count -eq 0) { throw "$TargetsOrigin holds no build target" }
    } else { throw "Build-Tests.ps1 ($Origin) has no `$AllTests table and no build-target reference was given" }
    # Suite defaults and the All derivation (the runner's default-timeout and TestList switches)
    $B.SuiteDefaults = [ordered]@{}
    foreach ($m in [regex]::Matches($CiText, '(?m)^\s*"(\w+)"\s*\{\s*(\d+)\s*\}')) { $B.SuiteDefaults[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
    # Since #486 Increment 6 no entry point keeps suite defaults: then the frozen values of the suite reference apply.
    if ($B.SuiteDefaults.Count -eq 0 -and $null -ne $suiteRef -and $suiteRef.Defaults.Count -gt 0) { foreach ($n in $suiteRef.Defaults.Keys) { $B.SuiteDefaults[$n] = $suiteRef.Defaults[$n] } }
    $allMatch = [regex]::Match($CiText, '"All"\s*\{\s*\$(\w+)\s*\+\s*\$(\w+)\s*\}')
    $B.AllDerivedFrom = @()
    if ($allMatch.Success) { foreach ($g in 1, 2) { $v = $allMatch.Groups[$g].Value; $B.AllDerivedFrom += @($SuiteLists.Keys | Where-Object { $SuiteLists[$_] -eq $v }) } }
    elseif ($null -ne $suiteRef -and $null -ne $suiteRef.All) { $B.AllDerivedFrom = @($suiteRef.All) }
    $B.SuitesExact = ($null -eq $suiteRef); $B.SuitesSource = $(if ($null -eq $suiteRef) { "Run-Tests-CI.ps1 suite lists ($Origin)" } else { $SuitesOrigin })
    $B.PolicyExact = ($null -eq $policyRef); $B.PolicySource = $(if ($null -eq $policyRef) { "Run-Tests-CI.ps1 policy tables ($Origin)" } else { $PolicyOrigin })
    return $B
}

$buildText = [System.IO.File]::ReadAllText($buildPath, [System.Text.Encoding]::UTF8)
# The CI runner's code: Run-Tests-CI.ps1 and the shared executor it loads (tools/lib/AvbTestExecution.ps1, #486), which holds
# the entry-key rule and the argument quoting.
$ciText    = [System.IO.File]::ReadAllText($ciPath, [System.Text.Encoding]::UTF8) + "`n" + [System.IO.File]::ReadAllText((Join-Path $root 'tools\lib\AvbTestExecution.ps1'), [System.Text.Encoding]::UTF8)
# Build-target preservation reference after the #486 migration: the effective build definitions of Build-Tests.ps1 at
# 68e74d5 (last revision with $AllTests), extracted once from the git blob named in the file; never regenerated.
$targetsFixture = Join-Path $PSScriptRoot 'fixtures\build-targets-pre-migration.json'
$fixtureText = if (Test-Path -LiteralPath $targetsFixture) { [System.IO.File]::ReadAllText($targetsFixture, [System.Text.Encoding]::UTF8) } else { '' }
$fixtureOrigin = 'tests/unit/ci/fixtures/build-targets-pre-migration.json'
if ($fixtureText) { $fx = ConvertFrom-Json $fixtureText; $fixtureOrigin += " (Build-Tests.ps1 $($fx.source.revision.Substring(0, 7)), blob $($fx.source.gitBlob.Substring(0, 8)))" }
# Suite preservation reference after the #486 suite migration: the effective suite lists of Run-Tests-CI.ps1 at 4edc941
# (last revision with them), extracted once from the git blob named in the file; never regenerated.
$suitesFixture = Join-Path $PSScriptRoot 'fixtures\runner-suites-pre-migration.json'
$suitesText = if (Test-Path -LiteralPath $suitesFixture) { [System.IO.File]::ReadAllText($suitesFixture, [System.Text.Encoding]::UTF8) } else { '' }
$suitesOrigin = 'tests/unit/ci/fixtures/runner-suites-pre-migration.json'
if ($suitesText) { $sx = ConvertFrom-Json $suitesText; $suitesOrigin += " (Run-Tests-CI.ps1 $($sx.source.revision.Substring(0, 7)), blob $($sx.source.gitBlob.Substring(0, 8)))" }
# Policy preservation reference after the #486 policy migration: the per-test tables of Run-Tests-CI.ps1 at e21acaf (last
# revision with them), extracted once from the git blob named in the file; never regenerated.
$policyFixture = Join-Path $PSScriptRoot 'fixtures\runner-policy-pre-migration.json'
$policyText = if (Test-Path -LiteralPath $policyFixture) { [System.IO.File]::ReadAllText($policyFixture, [System.Text.Encoding]::UTF8) } else { '' }
$policyOrigin = 'tests/unit/ci/fixtures/runner-policy-pre-migration.json'
if ($policyText) { $px = ConvertFrom-Json $policyText; $policyOrigin += " (Run-Tests-CI.ps1 $($px.source.revision.Substring(0, 7)), blob $($px.source.gitBlob.Substring(0, 8)))" }
# Authorized changes of a preserved policy value (#486).  The reference stays the historical fixture above; a preserved
# value may differ from it only by a transition listed here - entry, field, the reference value it replaces and the
# approved value.  Any other value, a lost policy or a change of another entry stays an execution-policy-parity finding.
# An authorized transition is reported as an AUTHORIZED line, like a DELTA.
$AuthorizedPolicyChanges = @(
    @{ Key = 'ps1:tests/unit/ioctl/test_hil_safety_gate.ps1'; Field = 'fixedTimeoutSeconds'; From = '1200'; To = '1800'
       Authority = 'Q 2026-12-10, #486: standalone runtimes 1086 s, 1200 s, 1305 s' }
    @{ Key = 'ps1:tests/unit/ci/test_runner_registry_selection.ps1'; Field = 'fixedTimeoutSeconds'; From = '120'; To = '180'
       Authority = 'Q 2026-12-15, #486 Increment 3: CI-only watchdog, local sequential runtimes 55 s to 70.7 s' }
    # Q 2026-12-16 (#486 AC-17, items 3/4): per adapter the counted need + the non-parameter bounded waits, rounded up to 10 s
    # (logs/i486-final/mode-counts.md, group C); per other adapter one observer trial per adapter run (9.35 s)
    @{ Key = 'test_tas_activate --metadata-events'; Field = 'perAdapterTimeout'; From = 'PerOtherAdapterSeconds=35;Seconds=1430'; To = 'PerOtherAdapterSeconds=66;Seconds=5940'
       Authority = 'Q 2026-12-16, #486 AC-17: 7 adapter runs, need 5849 s + 84 s bounded waits; 7 observer trials per other adapter' }
    @{ Key = 'test_tas_activate --phc-hold-control'; Field = 'perAdapterTimeout'; From = 'Seconds=1610'; To = 'Seconds=1840'
       Authority = 'Q 2026-12-16, #486 AC-17: need 1759 s (PAUSE cases included) + 80 s bounded waits' }
    @{ Key = 'test_tas_query_clean --link-speed'; Field = 'perAdapterTimeout'; From = 'Seconds=560'; To = 'Seconds=730'
       Authority = 'Q 2026-12-16, #486 AC-17: need 716 s (EVENT phase and its recovery included) + 13.5 s bounded waits' }
)
function Get-AvbAuthorizedPolicyChange([string]$Key, [string]$Field) {
    return @($AuthorizedPolicyChanges | Where-Object { $_.Key -ceq $Key -and $_.Field -ceq $Field })
}
$B = New-AvbRegistryBaseline $buildText $ciText 'working tree' $fixtureText $fixtureOrigin $suitesText $suitesOrigin $policyText $policyOrigin
Write-Host "suite reference: $($B.SuitesSource), $(if ($B.SuitesExact) { 'exact parity' } else { 'preservation (additions are DELTA)' })"
Write-Host "policy reference: $($B.PolicySource), $(if ($B.PolicyExact) { 'exact parity' } else { 'preservation (additions are DELTA)' })"
# Run-Tests-CI.ps1 passes registered argument vectors with their boundaries (ConvertTo-AvbArgumentText, #486): any argument
# text is passable then.  Without that function the runner passes the text after the program unquoted.
$RunnerQuotesArguments = $null -ne ([System.Management.Automation.Language.Parser]::ParseInput($ciText, $ciPath, [ref]$null, [ref]$null)).Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertTo-AvbArgumentText' }, $true)
Write-Host "build-target reference: $($B.TargetsSource), $($B.Targets.Count) target(s), $(if ($B.TargetsExact) { 'exact parity' } else { 'preservation (additions are DELTA)' })"
# The checks below use the working tree's runner functions (Get-HilBinName, ConvertTo-AvbArgumentText).
$wtRunnerAst = [System.Management.Automation.Language.Parser]::ParseInput($ciText, $ciPath, [ref]$null, [ref]$null)
foreach ($def in @(Get-RunnerKeyFunctions $wtRunnerAst 'working tree')) { . ([scriptblock]::Create($def)) }
$argTextDef = $wtRunnerAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertTo-AvbArgumentText' }, $true)
if (-not $argTextDef) { throw 'the working tree runner defines no ConvertTo-AvbArgumentText (the canonical runner key needs the argument text rule the runner starts tests with)' }
. ([scriptblock]::Create($argTextDef.Extent.Text))
# Environment the runner provides to every test it starts (#486 AC-16/17 group A, Q 2026-12-15), derived from the runner's
# own code: the files its entry points load - dot-source (. <path>), & <path> and New-Module -ArgumentList <path>, the path
# a .ps1 string literal of that argument or of the variable assigned to it, from the loading file's folder or one of its
# parents - and in them every assignment of a value to the process environment the started test inherits:
# $env:NAME = <value>, or <psi>.EnvironmentVariables['NAME'] = <value> (the start information of the test process).
# Not a producer: an assignment of '' or $null (clears the variable), text inside a string, a file only named as data,
# and a script started as a process of its own (powershell -File: its environment never returns to the runner).
# Returns Names (case-insensitive, as Windows treats environment names), Producers (name, path, line, offsets) and Files.
function Get-AvbRunnerEnvironment([string[]]$Entries, [scriptblock]$ReadText) {
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $producers = New-Object System.Collections.Generic.List[object]; $files = New-Object System.Collections.Generic.List[string]
    $queue = New-Object System.Collections.Generic.Queue[string]; $seen = @{}
    foreach ($e in $Entries) { $queue.Enqueue(($e -replace '\\', '/')) }
    $ps1Of = { param($x) if ($null -eq $x) { return }; @($x.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $n.Value -match '\.ps1$' }, $true) | ForEach-Object { $_.Value }) }
    while ($queue.Count) {
        $rel = $queue.Dequeue(); if ($seen.ContainsKey($rel)) { continue }; $seen[$rel] = $true
        $text = & $ReadText $rel; if ($null -eq $text) { continue }
        $files.Add($rel)
        $ast = [System.Management.Automation.Language.Parser]::ParseInput([string]$text, $rel, [ref]$null, [ref]$null)
        $vars = @{}
        foreach ($a in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))) {
            $vn = ($a.Left.VariablePath.UserPath -replace '^script:', ''); if (-not $vars.ContainsKey($vn)) { $vars[$vn] = @() }; $vars[$vn] += @(& $ps1Of $a.Right)
        }
        $refOf = { param($x) if ($x -is [System.Management.Automation.Language.VariableExpressionAst]) { $vn = ($x.VariablePath.UserPath -replace '^script:', ''); if ($vars.ContainsKey($vn)) { $vars[$vn] } } else { & $ps1Of $x } }
        $loads = @()
        foreach ($c in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))) {
            if ($c.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -or $c.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand) { $loads += @(& $refOf $c.CommandElements[0]) }
            elseif ($c.GetCommandName() -eq 'New-Module') {
                for ($i = 1; $i -lt $c.CommandElements.Count - 1; $i++) { if ($c.CommandElements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $c.CommandElements[$i].ParameterName -eq 'ArgumentList') { $loads += @(& $refOf $c.CommandElements[$i + 1]) } }
            }
        }
        $dir = if ($rel -match '/') { $rel -replace '/[^/]*$', '' } else { '' }
        foreach ($l in $loads) {
            # resolved from the loading file's folder, then from each parent folder up to the repository root
            $base = $dir; $hit = $null
            while ($true) {
                $parts = New-Object System.Collections.Generic.List[string]
                foreach ($seg in ((@($base, ($l -replace '\\', '/')) | Where-Object { $_ }) -join '/') -split '/') { if (-not $seg -or $seg -eq '.') { continue }; if ($seg -eq '..') { if ($parts.Count) { $parts.RemoveAt($parts.Count - 1) } } else { $parts.Add($seg) } }
                $cand = $parts -join '/'
                if ($null -ne (& $ReadText $cand)) { $hit = $cand; break }
                if (-not $base) { break }
                $base = if ($base -match '/') { $base -replace '/[^/]*$', '' } else { '' }
            }
            if ($hit) { $queue.Enqueue($hit) }
        }
        foreach ($a in @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))) {
            $name = $null
            if ($a.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $a.Left.VariablePath.DriveName -eq 'env') { $name = $a.Left.VariablePath.UserPath -replace '^env:', '' }
            elseif ($a.Left -is [System.Management.Automation.Language.IndexExpressionAst] -and $a.Left.Target -is [System.Management.Automation.Language.MemberExpressionAst] -and
                    [string]$a.Left.Target.Member.Extent.Text -eq 'EnvironmentVariables' -and $a.Left.Index -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $name = $a.Left.Index.Value }
            if (-not $name) { continue }
            if ($a.Right.Extent.Text.Trim() -in "''", '""', '$null') { continue }   # clears the variable
            [void]$names.Add($name); $producers.Add(@{ Name = $name; Path = $rel; Line = $a.Extent.StartLineNumber; Start = $a.Extent.StartOffset; End = $a.Extent.EndOffset })
        }
    }
    return @{ Names = $names; Producers = $producers.ToArray(); Files = $files.ToArray() }
}

# Canonical runnerKey of a script variant (#486, Q 2026-12-10), formed like the key of an executable variant ('<program>
# <arguments>', checked for executables by invocation-arguments): 'ps1:<script>', then - when the argument vector is not
# empty - one space and that vector's command-line text as the runner passes it (ConvertTo-AvbArgumentText).  The key names
# the vector; the vector the runner starts the test with stays the registry's arguments, read through the shared reader.
function Get-AvbCanonicalRunnerKey([string]$Program, [object[]]$Arguments) {
    $a = [string[]]@(foreach ($x in @($Arguments)) { if ($null -ne $x) { [string]$x } })
    if ($a.Count -eq 0) { return $Program }
    return "$Program $(ConvertTo-AvbArgumentText -Arguments $a)"
}

# ---------------------------------------------------------------------------------------------------------------------
# Source inventory and selectable arguments from the checkout, independent of the registry tables (#486 AC-08/09)
# ---------------------------------------------------------------------------------------------------------------------
# The parity checks compare the registry with frozen runner and build tables; a source or an argument that never was in
# those tables passes them unseen (#486: an unregistered .c probe passed this test at 3f35b02).  These two checks derive
# what has to be registered from the checkout itself - git ls-files --cached --others --exclude-standard -- tests, the
# committed and new files git does not ignore (a tracked file deleted from the working tree is no part of the checkout) -
# never from a list kept in this test.
#
# source-inventory: a file below tests/ is accounted for when the build or run definition of a registered program reaches
#   it: the build inputs of a registered executable (Source, ExtraSources, Makefile, and every .c/.cpp/.h/.rc/.def file
#   its makefile names, after the makefile's own NAME = value macros, from the makefile's folder); the script of a
#   registered script program; and, from a reached file, what that file names - a C/C++ file its #include "..." (from its
#   folder, then the -I folders of the registered build targets) and every repository path in its string literals, a
#   script every repository path in its strings, a makefile every source it names (paths from the file's folder, then the
#   repository root).  Comments account for nothing.  A file reached from nothing is a finding that names it and its kind
#   (C/C++ source with main(), C/C++ source without main(), header, script, makefile, other file); a build input of a
#   registered executable that does not exist is a finding naming the program.
#   Two registry records account for a file no build or run definition names (#486 E1, Q 2026-12-14), each checked here
#   and each only for a file not reached otherwise (no double record of one relation): a supportingFiles entry of a
#   registered program (a makefile or helper script that names one of the program's own leaves - a build input, its
#   script or its artifact file name), and a kind:source record - a build input of an external consumer (a
#   <ClCompile|ClInclude|None Include="..."> item of that file; ClCompile must not be ExcludedFromBuild, and a None item
#   accounts for no build input), a documentation file, or a historical file whose role the reason names.  A source of
#   role test names a test the executor cannot start (no .exe or .ps1 program); it is listed as an OPEN-TEST line: an
#   open test registration of AC-08, never a pass of it.
# program-modes: every argument a registered program makes directly selectable must be one of the arguments of one of its
#   registered invocations.  Executables: the C/C++ files reached through #include from its own build inputs, scanned for
#   the comparisons main() selects with (strcmp, strncmp, _stricmp, _strnicmp, wcscmp, _wcsicmp, _wcsnicmp and their
#   variants, either operand order) of an argv element, or of a variable assigned from an argv element (a selector such as
#   selected_case), with a string literal, a #define'd string constant, or the field of a case table (TABLE[k].field: the
#   field's value in every row).  Comparisons joined by ||  (A == 0 || B == 0) are alternatives of one argument; any of them
#   registers it.  An argument whose condition or branch takes a further command-line value is named a parameter, a
#   compared selector value a selector value, the others a mode; each must be registered (exactly; case-insensitively for
#   the i-variants; as a prefix for the n-variants).  Scripts: every [switch] parameter (-Name) and ValidateSet value of
#   the param() block (case-insensitively).  A comparison of an argument with anything else is a finding (form not
#   recognized).  Further argument forms are listed as ARGFORM lines and not judged, because the registry has no record
#   for them yet (#486 AC-16/17): a numeric conversion of an argv element (positional value), a script parameter that takes
#   a free value, and an environment variable read with getenv / GetEnvironmentVariable.
#   A parameter - an argument that takes a free value (duration, interval, adapter, register address or data) - is
#   accounted for when a registered invocation of the same program gives it, exactly as the program compares it (case
#   and prefix rule of its comparison), followed by a value, and every numeric conversion in the parameter's branch (its
#   condition line through the end of its branch: argv[N] = the invocation's argument N, any other index = the argument
#   after the parameter) converts that value completely (atoi: decimal; strtoul base 10 / 16 / 0; sscanf not judged);
#   a registered value that does not convert is a program-modes finding (#486 AC-16/17 class 1a, Q 2026-12-15).
#   An environment variable a program reads (a string literal or a #define'd one) is accounted for when the runner
#   provides it to every test it starts: assigned a value ($env:NAME = ..., <psi>.EnvironmentVariables['NAME'] = ...) in
#   a file the two test runners load (Get-AvbRunnerEnvironment; #486 AC-16/17 group A, Q 2026-12-15).
#   Not judged, each listed as a NOT-JUDGED line with its reason (#486 E2-E5, Q 2026-12-14): a parameter that no
#   registered invocation gives, with the numeric conversions of its branch, is an open AC-16/17 parameter, for
#   which no invented value is registered; a help word (--help, -h, /?, ...; with the case sensitivity of its
#   comparison), which prints the command-line help - only the help word itself: another alternative of the same
#   comparison and another row of the same case table stay judged, so a help word conceals no test mode;
#   the argument of a default branch (argc < 2 || ...) of a program registered without arguments, because that call runs
#   it already; the -Configuration parameter of a script (build configuration of the run); and a script [switch] that is
#   unused, or whose every use is an if condition with only output commands in its branches (no exit, throw, return,
#   mutating member or variable read afterwards).  A free script parameter compared with -eq / -ieq / -ceq against a
#   string makes that string a selectable value (except its default value), which must be registered as
#   -Name value.  A selector value of a free argument (--case TC-...) is a selector value as above, never a parameter.
#   A Diagnostic classification accounts for no argument (#486 E3, Q 2026-12-14: blanket exemption rejected): an option of
#   a diagnostic program that is no test variant is accounted for by a diagnosticOptions record of that program in the
#   registry, matched like an invocation argument.  A record whose argument no comparison of the program's source
#   selects is a finding (no stale record), and so is a record whose argument a registered invocation has as well (one
#   record per argument).
function Read-AvbTextFile([string]$Path) {
    $head = New-Object byte[] 8000; $fsx = [System.IO.File]::OpenRead($Path)
    try { $n = $fsx.Read($head, 0, $head.Length) } finally { $fsx.Dispose() }
    if ($n -ge 2 -and (($head[0] -eq 0xFF -and $head[1] -eq 0xFE) -or ($head[0] -eq 0xFE -and $head[1] -eq 0xFF))) { return [System.IO.File]::ReadAllText($Path) }
    if ([Array]::IndexOf($head, [byte]0, 0, $n) -ge 0) { return $null }   # binary: a NUL byte in the first 8000 bytes
    $t = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($Path)); if ($t.Length -gt 0 -and $t[0] -eq [char]0xFEFF) { $t = $t.Substring(1) }
    return $t
}
# Ordered map repository path (as git writes it) -> text ($null for a binary file) of the checkout below tests/.
function Get-AvbCheckoutTestFiles {
    $out = [ordered]@{}
    $names = @((Invoke-GitText @('ls-files', '--cached', '--others', '--exclude-standard', '-z', '--', 'tests')) -split "`0" | Where-Object { $_ } | Sort-Object -Unique)
    foreach ($n in $names) {
        $full = Join-Path $root $n
        if (Test-Path -LiteralPath $full -PathType Leaf) { $out[$n] = Read-AvbTextFile $full }
    }
    return $out
}
# Repository-relative path with '/' of $Rel seen from folder $Base ('' = repository root); $null outside the repository.
function Resolve-AvbTreePath([string]$Base, [string]$Rel) {
    $p = $Rel.Trim().Trim('"').Replace('\', '/')
    if (-not $p -or $p -match '^[A-Za-z]:' -or $p.StartsWith('/') -or $p.Contains('$') -or $p.Contains('*')) { return $null }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($s in @(@($Base.Split('/')) + @($p.Split('/')))) {
        if ($s -eq '' -or $s -eq '.') { continue }
        if ($s -eq '..') { if ($parts.Count -eq 0) { return $null }; $parts.RemoveAt($parts.Count - 1) } else { $parts.Add($s) }
    }
    return ($parts -join '/')
}
function Get-AvbTreeDir([string]$Path) { $i = $Path.LastIndexOf('/'); if ($i -lt 0) { return '' }; return $Path.Substring(0, $i) }
$script:CStripRx = [regex]'"(?:\\.|[^"\\\r\n])*"|''(?:\\.|[^''\\\r\n])*''|//[^\r\n]*|/\*[\s\S]*?\*/'
$script:CStringRx = [regex]'L?"((?:\\.|[^"\\\r\n])*)"'
$script:PathTokenRx = [regex]'[\w.\-]+(?:[\\/]+[\w.\-]+)*\.[A-Za-z0-9]{1,8}'
$script:CmpRx = [regex]'\b(_?str(?:n)?i?cmpi?|_?wcs(?:n)?i?cmp|lstrcmpi?[AW]?)\s*\('
$script:MainRx = [regex]'(?m)^[ \t]*(?:(?:static|extern)\s+)?(?:int|void|INT|DWORD)\s+(?:__cdecl\s+|WINAPI\s+|APIENTRY\s+)?(?:main|wmain|_tmain|WinMain|wWinMain|_tWinMain)\s*\('
$script:SourceCache = @{}
$script:HelpArgs = @('--help', '-help', '-h', '/h', '/?', '-?', 'help', '/help', '--usage')
# The C text without comments, every line kept (string and character literals unchanged).
function Remove-AvbCComments([string]$Text) {
    return $script:CStripRx.Replace($Text, [System.Text.RegularExpressions.MatchEvaluator]{ param($m)
        $v = $m.Value; if ($v[0] -eq '"' -or $v[0] -eq "'") { $v } elseif ($v.StartsWith('//')) { '' } else { $v -replace '[^\n]', '' } })
}
# Arguments of the call whose '(' is at $Open: @{ Args (top-level comma split, trimmed); End (index after ')') }, or $null.
function Split-AvbCCall([string]$S, [int]$Open) {
    $depth = 0; $list = New-Object System.Collections.Generic.List[string]; $start = $Open + 1; $inStr = $false; $q = [char]0
    for ($i = $Open; $i -lt $S.Length; $i++) {
        $c = $S[$i]
        if ($inStr) { if ($c -eq [char]'\') { $i++ } elseif ($c -eq $q) { $inStr = $false }; continue }
        if ($c -eq [char]'"' -or $c -eq [char]"'") { $inStr = $true; $q = $c; continue }
        if ($c -eq [char]'(' -or $c -eq [char]'[' -or $c -eq [char]'{') { $depth++; continue }
        if ($c -eq [char]')' -or $c -eq [char]']' -or $c -eq [char]'}') {
            $depth--; if ($depth -eq 0) { $list.Add($S.Substring($start, $i - $start).Trim()); return @{ Args = $list.ToArray(); End = $i + 1 } }; continue
        }
        if ($c -eq [char]',' -and $depth -eq 1) { $list.Add($S.Substring($start, $i - $start).Trim()); $start = $i + 1 }
    }
    return $null
}
$script:NewlineRx = [regex]'\n'
function Get-AvbCLine([string]$S, [int]$Index) { return $script:NewlineRx.Matches($S.Substring(0, $Index)).Count + 1 }
# The analysis of one C/C++ file, cached for the same text: main(), includes, string literals, defines, selector variables,
# argument comparisons (grouped into alternatives, with a value-taking flag), numeric argv conversions, environment reads.
function Get-AvbCAnalysis([string]$Path, [string]$Text) {
    $c = $script:SourceCache[$Path]
    if ($c -and [object]::ReferenceEquals($c.Text, $Text)) { return $c }
    $s = Remove-AvbCComments $Text
    $st = $s
    $mm = $script:MainRx.Match($s); $mainArgs = $false
    if ($mm.Success) { $sp = Split-AvbCCall $s ($mm.Index + $mm.Length - 1); $mainArgs = ($null -ne $sp -and $sp.Args.Count -ge 1 -and $sp.Args[0] -and $sp.Args[0] -ne 'void') }
    $a = @{ Text = $Text; Stripped = $s; HasMain = $mm.Success; MainArgs = $mainArgs
            Includes = @([regex]::Matches($s, '(?m)^[ \t]*#[ \t]*include[ \t]*(["<])([^">]+)[">]') | ForEach-Object { @{ Angle = ($_.Groups[1].Value -eq '<'); Name = $_.Groups[2].Value } })
            StringText = ''
            Defines = @{}; Selectors = @(); Groups = @(); NumArgv = @(); Env = @() }
    $sb = New-Object System.Text.StringBuilder
    foreach ($m in $script:CStringRx.Matches($s)) { [void]$sb.Append($m.Groups[1].Value).Append("`n") }
    $a.StringText = $sb.ToString().Replace('\\', '\')
    foreach ($m in [regex]::Matches($s, '(?m)^[ \t]*#[ \t]*define[ \t]+(\w+)[ \t]+(L?"(?:\\.|[^"\\\r\n])*")[ \t\r]*$')) { $a.Defines[$m.Groups[1].Value] = $m.Groups[2].Value }
    # selector variables: the variable a statement assigns when its right-hand side reads an argv element
    $selSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($m in [regex]::Matches($s, '\b\w*argv\s*\[')) {
        $b0 = $s.LastIndexOfAny([char[]]@([char]';', [char]'{', [char]'}'), [Math]::Max(0, $m.Index - 1)) + 1
        $sm = [regex]::Match($s.Substring($b0, $m.Index - $b0), '\b([A-Za-z_]\w*)\s*=(?!=)')
        if ($sm.Success -and $sm.Groups[1].Value -notin 'argv', 'argc') { [void]$selSet.Add($sm.Groups[1].Value) }
    }
    $a.Selectors = @($selSet)
    $a.NumArgv = @([regex]::Matches($s, '\b(atoi|atol|_atoi64|strtoul|strtol|strtoull|strtoll|_wtoi|sscanf)\s*\(\s*\w*argv\s*\[([^\]]*)\](?:\s*,\s*[^,()]*,\s*(\d+)\s*\))?') | ForEach-Object { @{ Line = (Get-AvbCLine $st $_.Index); Form = "$($_.Groups[1].Value)(argv[$($_.Groups[2].Value)])"; Index = $_.Index; Fn = $_.Groups[1].Value; Arg = $_.Groups[2].Value; Base = $(if ($_.Groups[3].Success) { [int]$_.Groups[3].Value } else { $null }) } })
    $a.Env = @([regex]::Matches($s, '\b(getenv|_wgetenv|GetEnvironmentVariable[AW]?)\s*\(\s*(L?"[^"]*"|\w+)') | ForEach-Object { @{ Line = (Get-AvbCLine $st $_.Index); Name = $_.Groups[2].Value } })
    # comparisons in text order; a comparison joined to the previous one by "== 0 ||" is its alternative
    $calls = New-Object System.Collections.Generic.List[object]
    foreach ($m in $script:CmpRx.Matches($s)) {
        $sp = Split-AvbCCall $s ($m.Index + $m.Length - 1)
        if ($null -eq $sp -or $sp.Args.Count -lt 2) { continue }
        $fn = $m.Groups[1].Value
        $calls.Add(@{ Index = $m.Index; End = $sp.End; A = $sp.Args[0]; B = $sp.Args[1]; Insensitive = ($fn -match 'icmp|cmpi'); Prefix = ($fn -match '^_?(str|wcs)n'); Line = (Get-AvbCLine $st $m.Index) })
    }
    $groups = New-Object System.Collections.Generic.List[object]
    for ($k = 0; $k -lt $calls.Count; $k++) {
        $cl = $calls[$k]
        if ($k -gt 0 -and $cl.Index -ge $calls[$k - 1].End -and $s.Substring($calls[$k - 1].End, $cl.Index - $calls[$k - 1].End) -match '^\s*==\s*0\s*\)*\s*\|\|\s*\(*\s*$') { $groups[$groups.Count - 1].Calls += $cl }
        else { $groups.Add(@{ Calls = @($cl) }) }
    }
    foreach ($g in $groups) {
        $g.Need = 0; $g.Next = $false; $g.Default = $false
        if (-not @($g.Calls | Where-Object { $_.A.Contains('argv') -or $_.B.Contains('argv') }).Count) { continue }   # only an argv comparison uses them
        $first = $g.Calls[0]; $last = $g.Calls[-1]
        $ls = $s.LastIndexOf("`n", [Math]::Max(0, $first.Index - 1)) + 1
        $d = $s.IndexOfAny([char[]]@([char]'{', [char]';'), $last.End); if ($d -lt 0) { $d = $s.Length }
        $win = $s.Substring($ls, $d - $ls); $body = ''
        if ($d -lt $s.Length -and $s[$d] -eq [char]'{') { $sp = Split-AvbCCall $s $d; $body = if ($sp) { $s.Substring($d, $sp.End - $d) } else { $s.Substring($d, [Math]::Min(2000, $s.Length - $d)) } }
        $need = 0
        foreach ($m in [regex]::Matches($win, '\bargc\s*(==|>=|>)\s*(\d+)')) { $n = [int]$m.Groups[2].Value + $(if ($m.Groups[1].Value -eq '>') { 1 } else { 0 }); if ($n -gt $need) { $need = $n } }
        $g.Need = $need
        # the branch the program takes without any argument as well (if (argc < 2 || strcmp(argv[1], "all") == 0)): the
        # registered call without arguments starts it (#486 E4: registering the name again would reinterpret nothing)
        $g.Default = $s.Substring($ls, $first.Index - $ls) -match '\bargc\s*(?:<\s*2|<=\s*1|==\s*1)\s*\|\|\s*\(*\s*$'
        $g.Window = $win; $g.Body = $body
        $g.SpanStart = $ls; $g.SpanEnd = $(if ($body) { $d + $body.Length } else { $d })   # condition line through the end of its branch
        $g.Next = ($win -match '\b\w+\s*\+\s*1\s*<\s*argc\b|\bargc\s*>\s*\w+\s*\+\s*1\b') -or ($body -match '\bargv\s*\[\s*\+\+\s*\w+\s*\]|\bargv\s*\[\s*\w+\s*\+\s*1\s*\]')
    }
    $a.Groups = $groups.ToArray()
    $script:SourceCache[$Path] = $a
    return $a
}
# Device use of one executable from its own code files (#486 comment 7349333655: hardware tests never in Unit or
# Integration), independent of the registry: the filter device is opened through its path \\.\IntelAvbFilter.  A device
# token is that path as a C string literal or a name #defined to it.  A compiled file (.c, .cpp) uses the device when it
# has a token outside its #define lines, or calls a function that an included header defines with a token in its body
# (or that calls such a function).  DeviceIoControl alone is no device use (test_verdict_contract calls it on \\.\NUL),
# nor is a header helper the program never calls (test_i210_device_ops includes avb_test_common.h).
# Returns @{ Known (a compiled file exists); Uses (file:line and how, first per file); Compiled (count) }.
$script:DevicePathRx = [regex]::new('L?' + [regex]::Escape('"\\\\.\\IntelAvbFilter"'), 'IgnoreCase')
$script:DefineLineRx = [regex]'(?m)^[ \t]*#[ \t]*define\b[^\n]*$'
$script:CFunctionRx = [regex]'(?m)^[ \t]*[A-Za-z_][\w \t\*]*?\b([A-Za-z_]\w*)[ \t]*\((?:[^;{}()]|\([^()]*\))*\)[ \t\r\n]*\{'
$script:DeviceCache = @{}
function Get-AvbDeviceUse([string[]]$Paths, $Files) {
    $ck = $Paths -join '|'; $c = $script:DeviceCache[$ck]
    if ($c -and $c.Texts.Count -eq $Paths.Count) { $ok = $true; for ($i = 0; $ok -and $i -lt $Paths.Count; $i++) { $ok = [object]::ReferenceEquals($c.Texts[$i], $Files[$Paths[$i]]) }; if ($ok) { return $c.Result } }
    $an = @(foreach ($x in $Paths) { if ($null -ne $Files[$x]) { @{ Path = $x; A = (Get-AvbCAnalysis $x ([string]$Files[$x])) } } })
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($f in $an) { foreach ($k in $f.A.Defines.Keys) { if ($script:DevicePathRx.Match($f.A.Defines[$k]).Value -eq $f.A.Defines[$k]) { if (-not $names.Contains($k)) { $names.Add($k) } } } }
    $tokRx = [regex]('(?i:L?' + [regex]::Escape('"\\\\.\\IntelAvbFilter"') + ')' + $(if ($names.Count) { '|\b(?:' + (@($names | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')\b' }))
    $body = @{}   # file -> text without #define lines (line numbers kept)
    foreach ($f in $an) { $body[$f.Path] = $script:DefineLineRx.Replace($f.A.Stripped, '') }
    $fn = @{}     # header function -> @{ Body; Where }
    foreach ($f in $an) {
        if ([System.IO.Path]::GetExtension($f.Path).ToLowerInvariant() -notin '.h', '.hpp', '.inl') { continue }
        $s = $body[$f.Path]
        foreach ($m in $script:CFunctionRx.Matches($s)) {
            $n = $m.Groups[1].Value; if ($n -in 'if', 'for', 'while', 'switch', 'return', 'sizeof') { continue }
            $sp = Split-AvbCCall $s ($m.Index + $m.Length - 1)
            $fn[$n] = @{ Body = $(if ($sp) { $s.Substring($m.Index, $sp.End - $m.Index) } else { '' }); Where = "$($f.Path):$(Get-AvbCLine $s $m.Index)" }
        }
    }
    $open = @{}
    foreach ($n in $fn.Keys) { if ($tokRx.IsMatch($fn[$n].Body)) { $open[$n] = $fn[$n].Where } }
    do {
        $added = 0
        foreach ($n in @($fn.Keys)) {
            if ($open.ContainsKey($n)) { continue }
            foreach ($o in @($open.Keys)) { if ([regex]::IsMatch($fn[$n].Body, '\b' + [regex]::Escape($o) + '\s*\(')) { $open[$n] = $fn[$n].Where; $added++; break } }
        }
    } while ($added)
    $uses = New-Object System.Collections.Generic.List[string]; $compiled = 0
    foreach ($f in $an) {
        if ([System.IO.Path]::GetExtension($f.Path).ToLowerInvariant() -notin '.c', '.cpp') { continue }
        $compiled++; $s = $body[$f.Path]
        $m = $tokRx.Match($s)
        if ($m.Success) { $uses.Add("$($f.Path):$(Get-AvbCLine $s $m.Index) uses $($m.Value)"); continue }
        foreach ($o in @($open.Keys | Sort-Object)) {
            $m = [regex]::Match($s, '\b' + [regex]::Escape($o) + '\s*\(')
            if ($m.Success) { $uses.Add("$($f.Path):$(Get-AvbCLine $s $m.Index) calls $o() ($($open[$o]) opens the device)"); break }
        }
    }
    $r = @{ Known = ($compiled -gt 0); Uses = $uses.ToArray(); Compiled = $compiled }
    $script:DeviceCache[$ck] = @{ Texts = @(foreach ($x in $Paths) { $Files[$x] }); Result = $r }
    return $r
}
# The value(s) one comparison operand stands for: @{ Kind = argv|selector|literal|tokens|other; Index; Values; Form }.
function Get-AvbCOperand([string]$E, $Prog) {
    $x = $E.Trim()
    while ($x -match '^\(\s*(?:const\s+)?(?:unsigned\s+)?\w+\s*\**\s*\)\s*(\S.*)$') { $x = $Matches[1].Trim() }
    if ($x -match '^\((.*)\)$' -and $x.Substring(1, $x.Length - 2) -notmatch '[()]') { $x = $Matches[1].Trim() }
    if ($x -match '^\w*argv\s*\[\s*([^\]]*?)\s*\]$') { $ixText = $Matches[1]; $ix = $null; if ($ixText -match '^\d+$') { $ix = [int]$ixText }; return @{ Kind = 'argv'; Index = $ix } }
    if ($Prog.Selectors -ccontains $x) { return @{ Kind = 'selector'; Name = $x } }
    if ($x -match '^L?"((?:\\.|[^"\\])*)"$') { return @{ Kind = 'tokens'; Values = @($Matches[1]); Form = 'literal' } }
    if ($x -match '^[A-Za-z_]\w*$' -and $Prog.Defines.ContainsKey($x) -and $Prog.Defines[$x] -match '^L?"((?:\\.|[^"\\])*)"$') { return @{ Kind = 'tokens'; Values = @($Matches[1]); Form = "constant $x" } }
    if ($x -match '^([A-Za-z_]\w*)\s*\[[^\]]*\]\s*(?:\.|->)\s*([A-Za-z_]\w*)$') {
        $t = Get-AvbCaseTable $Prog $Matches[1] $Matches[2]
        return @{ Kind = $(if ($null -ne $t.Values) { 'tokens' } else { 'other' }); Values = $t.Values; Form = "case table $($Matches[1]).$($Matches[2]) ($($t.Where))" }
    }
    return @{ Kind = 'other'; Form = $x }
}
# The values of field $Field in every row of the static table $Table of one program; Values $null when the form is not one
# of: rows { v0, v1, ... } of a struct declared as "struct tag { ... }" or "typedef struct { ... } T;" with a string literal
# in the field's position.
function Get-AvbCaseTable($Prog, [string]$Table, [string]$Field) {
    foreach ($f in $Prog.Files) {
        $s = $f.A.Stripped
        $m = [regex]::Match($s, "(?:struct\s+(\w+)|\b(\w+))\s+$Table\s*\[\s*\w*\s*\]\s*=\s*\{")
        if (-not $m.Success) { continue }
        $where = "$($f.Path):$(Get-AvbCLine $f.A.Stripped $m.Index)"
        $body = $null
        foreach ($g in $Prog.Files) {
            $ts = $g.A.Stripped
            $sm = if ($m.Groups[1].Success) { [regex]::Match($ts, "struct\s+$($m.Groups[1].Value)\s*\{([^{}]*)\}") } else { [regex]::Match($ts, "typedef\s+struct\s*\w*\s*\{([^{}]*)\}\s*$($m.Groups[2].Value)\s*;") }
            if ($sm.Success) { $body = $sm.Groups[1].Value; break }
        }
        if ($null -eq $body) { return @{ Values = $null; Where = "$where, member list not found" } }
        $names = @($body.Split(';') | ForEach-Object { $_.Trim() } | Where-Object { $_ } | ForEach-Object { if ($_ -match '\(\s*\*\s*(\w+)\s*\)') { $Matches[1] } elseif ($_ -match '(\w+)\s*(\[[^\]]*\])?\s*$') { $Matches[1] } })
        $pos = [array]::IndexOf([string[]]$names, $Field)
        if ($pos -lt 0) { return @{ Values = $null; Where = "$where, no field $Field" } }
        $outer = Split-AvbCCall $s ($m.Index + $m.Length - 1)
        if ($null -eq $outer) { return @{ Values = $null; Where = "$where, rows not parsed" } }
        $vals = @()
        foreach ($row in $outer.Args) {
            if (-not $row) { continue }
            $r = $row.Trim(); if (-not $r.StartsWith('{')) { return @{ Values = $null; Where = "$where, row '$r' is no { ... } initializer" } }
            $cells = (Split-AvbCCall $r 0).Args
            if ($pos -ge $cells.Count -or $cells[$pos] -notmatch '^L?"((?:\\.|[^"\\])*)"$') { return @{ Values = $null; Where = "$where, row '$r' has no string literal as $Field" } }
            $vals += $Matches[1]
        }
        return @{ Values = $vals; Where = $where }
    }
    return @{ Values = $null; Where = "table $Table not found in the program's sources" }
}
$script:RefCache = @{}
# The hardware suites: the suite placement rule (a hardware test needs a membership in one of them) and the hardcoded
# test-configuration detector (its scope) read this one list.
$script:HardwareSuiteIds = @('HardwareUnit', 'HardwareIntegration', 'HardwareManualExecution')
$script:KindByExt = @{ '.c' = 'code'; '.cpp' = 'code'; '.h' = 'code'; '.hpp' = 'code'; '.inl' = 'code'; '.rc' = 'code'; '.def' = 'code'; '.ps1' = 'script'; '.psm1' = 'script'; '.mak' = 'makefile' }
# Kind of a file for the reach rules: code (.c/.cpp/.h/.hpp/.inl/.rc/.def), script (.ps1/.psm1), makefile, other.
function Get-AvbFileKind([string]$Path) {
    $k = $script:KindByExt[[System.IO.Path]::GetExtension($Path).ToLowerInvariant()]
    if ($k) { return $k }; if ([System.IO.Path]::GetFileName($Path) -ieq 'makefile') { return 'makefile' }; return 'other'
}
function Get-AvbLeaf([string]$Name) { $n = $Name.Replace('\', '/'); $i = $n.LastIndexOf('/'); if ($i -ge 0) { return $n.Substring($i + 1) }; return $n }
# What one file names, cached for the same text, unresolved: Includes (@{ Name; Angle }, C/C++), DotSourced (paths in
# the first element of a dot-source and in the arguments of Import-Module, scripts), MakeSources (.c/.cpp/.h/.rc/.def
# names after the makefile's own macros), Mentions (path tokens in string literals, each @(token, leaf), unique), Params
# (param() block of a script: @{ Name; Switch; Set; Line }).
function Get-AvbFileRefs([string]$Path, [string]$Text) {
    $c = $script:RefCache[$Path]
    if ($c -and [object]::ReferenceEquals($c.Text, $Text)) { return $c }
    $kind = Get-AvbFileKind $Path
    $r = @{ Text = $Text; Includes = @(); DotSourced = @(); MakeSources = @(); Mentions = @(); Params = @(); Compares = @(); SwitchUse = @{}; Delegations = @() }
    $raw = New-Object System.Collections.Generic.List[string]
    if ($kind -eq 'code') {
        $a = Get-AvbCAnalysis $Path $Text; $r.Includes = $a.Includes
        foreach ($m in $script:PathTokenRx.Matches($a.StringText)) { $raw.Add($m.Value) }
    } elseif ($kind -eq 'script') {
        $tok = $null; $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tok, [ref]$null)
        # one pass over the token stream: the text of every string and bare-word token (for named paths), and separately
        # that of a dot-source or Import-Module statement (a statement that starts with the dot operator, or the command
        # Import-Module, up to the end of its line); comments are tokens of their own and contribute nothing
        $kNl = [System.Management.Automation.Language.TokenKind]::NewLine; $kSemi = [System.Management.Automation.Language.TokenKind]::Semi
        $kEnd = [System.Management.Automation.Language.TokenKind]::EndOfInput; $kDot = [System.Management.Automation.Language.TokenKind]::Dot
        $kLc = [System.Management.Automation.Language.TokenKind]::LCurly; $kGen = [System.Management.Automation.Language.TokenKind]::Generic
        $sbp = New-Object System.Text.StringBuilder; $sbd = New-Object System.Text.StringBuilder
        $prev = $kNl; $inDot = $false
        foreach ($k in $tok) {
            $kk = $k.Kind
            if ($kk -eq $kNl -or $kk -eq $kSemi -or $kk -eq $kEnd) { $inDot = $false; $prev = $kk; continue }
            if ($kk -eq $kDot) { if ($prev -eq $kNl -or $prev -eq $kSemi -or $prev -eq $kLc) { $inDot = $true } }
            elseif ($kk -eq $kGen -and $k.Text -eq 'Import-Module') { $inDot = $true }
            $prev = $kk
            if ($k -is [System.Management.Automation.Language.StringToken]) { $v = $k.Value } elseif ($kk -eq $kGen) { $v = $k.Text } else { continue }
            [void]$sbp.Append($v).Append("`n"); if ($inDot) { [void]$sbd.Append($v).Append("`n") }
        }
        $r.DotSourced = @(foreach ($m in $script:PathTokenRx.Matches(($sbd.ToString() -replace '\$\{[^}\n]*\}|\$\([^)\n]*\)|\$[\w:]+', '|'))) { $m.Value })
        foreach ($m in $script:PathTokenRx.Matches(($sbp.ToString() -replace '\$\{[^}\n]*\}|\$\([^)\n]*\)|\$[\w:]+', '|'))) { $raw.Add($m.Value) }
        $r.Params = @(foreach ($prm in @(if ($ast.ParamBlock) { $ast.ParamBlock.Parameters })) {
            @{ Name = [string]$prm.Name.VariablePath.UserPath; Switch = ($prm.StaticType -eq [System.Management.Automation.SwitchParameter]); Line = $prm.Extent.StartLineNumber
               Set = @($prm.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' } | ForEach-Object { $_.PositionalArguments } | ForEach-Object { [string]$_.Value })
               Pattern = @($prm.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidatePattern' } | ForEach-Object { @($_.PositionalArguments)[0] } | ForEach-Object { [string]$_.Value }) | Select-Object -First 1
               Default = $(if ($prm.DefaultValue -is [System.Management.Automation.Language.StringConstantExpressionAst]) { [string]$prm.DefaultValue.Value } else { $null }) } })
        # a parameter compared with a string: $P -eq 'v' / -ieq / -ceq, either operand order (#486: TEST-SCRIPTS-CONSOLIDATE-001
        # selects TC-SCRIPTS-nnn so); @{ Var; Value; Sensitive; Line }
        $kIeq = [System.Management.Automation.Language.TokenKind]::Ieq; $kCeq = [System.Management.Automation.Language.TokenKind]::Ceq
        $cmp = New-Object System.Collections.Generic.List[object]
        for ($i = 1; $i -lt $tok.Count - 1; $i++) {
            $op = $tok[$i]; if ($op.Kind -ne $kIeq -and $op.Kind -ne $kCeq) { continue }
            $l = $tok[$i - 1]; $rt = $tok[$i + 1]; $var = $null; $str = $null
            if ($l -is [System.Management.Automation.Language.VariableToken] -and $rt -is [System.Management.Automation.Language.StringToken] -and $rt -isnot [System.Management.Automation.Language.StringExpandableToken]) { $var = $l; $str = $rt }
            elseif ($rt -is [System.Management.Automation.Language.VariableToken] -and $l -is [System.Management.Automation.Language.StringToken] -and $l -isnot [System.Management.Automation.Language.StringExpandableToken]) { $var = $rt; $str = $l }
            elseif ($l -is [System.Management.Automation.Language.VariableToken] -and $rt -is [System.Management.Automation.Language.StringExpandableToken] -and -not $rt.NestedTokens) { $var = $l; $str = $rt }
            if ($null -eq $var) { continue }
            $cmp.Add(@{ Var = [string]$var.Name; Value = [string]$str.Value; Sensitive = ($op.Kind -eq $kCeq); Line = $op.Extent.StartLineNumber })
        }
        $r.Compares = $cmp.ToArray()
        # a script parameter handed to a repository test runner as the value of a program's selector (#486 Increment 4,
        # Q 2026-12-15: -SelectedCase is a testcase selection): Run-Tests.ps1 / Run-Tests-Elevated.ps1 - the command, or a
        # variable every assignment of which names one - with a literal -TestName / -TestExecutable and -TestArgs
        # "<selector> $Param"; @{ Program; Selector; Var; Line }
        $runRx = '(?i)(^|[\\/''"\s(])Run-Tests(-Elevated)?\.ps1\b'
        $asg = @{}
        foreach ($a in @($ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))) {
            $lv = $a.Left; if ($lv -is [System.Management.Automation.Language.ConvertExpressionAst]) { $lv = $lv.Child }
            if ($lv -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
            $vk = $lv.VariablePath.UserPath.ToLowerInvariant(); if (-not $asg.ContainsKey($vk)) { $asg[$vk] = @() }; $asg[$vk] += $a.Right.Extent.Text
        }
        $dl = New-Object System.Collections.Generic.List[object]
        foreach ($c in @($ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true))) {
            $h = $c.CommandElements[0]
            $isRun = if ($h -is [System.Management.Automation.Language.VariableExpressionAst]) {
                $hk = $h.VariablePath.UserPath.ToLowerInvariant(); $asg.ContainsKey($hk) -and @($asg[$hk] | Where-Object { $_ -notmatch $runRx }).Count -eq 0
            } else { $h.Extent.Text -match $runRx }
            if (-not $isRun) { continue }
            $els = @($c.CommandElements); $dProg = $null; $dArgs = $null
            for ($i = 1; $i -lt $els.Count; $i++) {
                if ($els[$i] -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
                $v = if ($null -ne $els[$i].Argument) { $els[$i].Argument } elseif ($i + 1 -lt $els.Count) { $els[$i + 1] } else { $null }
                if ($els[$i].ParameterName -in 'TestName', 'TestExecutable' -and $v -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $dProg = $v.Value }
                if ($els[$i].ParameterName -eq 'TestArgs' -and $v -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { $dArgs = $v.Value }
            }
            if (-not $dProg -or -not $dArgs) { continue }
            foreach ($m in [regex]::Matches($dArgs, '(?:^|\s)(\S+)\s+\$\{?(\w+)\}?(?=\s|$)')) { $dl.Add(@{ Program = $dProg; Selector = $m.Groups[1].Value; Var = $m.Groups[2].Value; Line = $c.Extent.StartLineNumber }) }
        }
        $r.Delegations = $dl.ToArray()
        # what each switch does (#486 E5): 'output' when every use is the condition of an if statement all of whose branches
        # only write output (Write-*, Out-*, Format-*, Select-/Sort-/Where-/ForEach-Object; no assignment, call of a method,
        # exit, throw, return, break or continue, no call of another command, no state-changing method such as Add / Remove /
        # Set* / Write*, and assignments only to plain variables read nowhere outside that if statement); 'unused' when
        # nothing reads it (neither $Name nor $PSBoundParameters); 'effect' otherwise
        $r.SwitchUse = @{}
        $sw = @($r.Params | Where-Object { $_.Switch } | ForEach-Object { $_.Name })
        if ($sw.Count) {
            $pb = $ast.ParamBlock
            $vars = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | Where-Object { -not ($pb -and $_.Extent.StartOffset -ge $pb.Extent.StartOffset -and $_.Extent.EndOffset -le $pb.Extent.EndOffset) })
            $bound = $Text -match 'PSBoundParameters|BoundParameters'
            $outCmd = '^(Write-(Host|Verbose|Output|Information|Debug)|Out-(Host|String|Default|Null)|Format-\w+|(Select|Sort|Where|ForEach|Group|Measure)-Object)$'
            $mutMember = '^(Add|AddRange|Remove|RemoveAt|RemoveAll|Clear|Insert|Push|Pop|Enqueue|Dequeue|Set\w*|Delete|Kill|Start|Stop|Write\w*|Append\w*|Dispose|Close)$'
            foreach ($n in $sw) {
                $uses = @($vars | Where-Object { $_.VariablePath.UserPath -ieq $n })
                if ($uses.Count -eq 0) { $r.SwitchUse[$n] = $(if ($bound) { 'effect' } else { 'unused' }); continue }
                $kind_ = 'output'
                foreach ($u in $uses) {
                    $ifs = $null; $x = $u.Parent
                    while ($x) {
                        if ($x -is [System.Management.Automation.Language.IfStatementAst] -and @($x.Clauses | Where-Object { $u.Extent.StartOffset -ge $_.Item1.Extent.StartOffset -and $u.Extent.EndOffset -le $_.Item1.Extent.EndOffset }).Count) { $ifs = $x; break }
                        $x = $x.Parent
                    }
                    if ($null -eq $ifs) { $kind_ = 'effect'; break }
                    $bodies = @(@($ifs.Clauses | ForEach-Object { $_.Item2 }) + @($ifs.ElseClause) | Where-Object { $_ })
                    foreach ($bd in $bodies) {
                        $bad = $false
                        foreach ($m in $bd.FindAll({ param($q) $q -is [System.Management.Automation.Language.StatementAst] -or $q -is [System.Management.Automation.Language.CommandAst] -or $q -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
                            $bad = $false
                            if ($m -is [System.Management.Automation.Language.ExitStatementAst] -or $m -is [System.Management.Automation.Language.ThrowStatementAst] -or $m -is [System.Management.Automation.Language.ReturnStatementAst] -or
                                $m -is [System.Management.Automation.Language.BreakStatementAst] -or $m -is [System.Management.Automation.Language.ContinueStatementAst]) { $bad = $true }
                            elseif ($m -is [System.Management.Automation.Language.CommandAst]) { $bad = [string]$m.GetCommandName() -notmatch $outCmd }
                            elseif ($m -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) { $bad = [string]$m.Member.Extent.Text -match $mutMember }
                            elseif ($m -is [System.Management.Automation.Language.AssignmentStatementAst]) {
                                # a plain variable no later code reads leaves no state behind: read nowhere after this if
                                # statement, nor anywhere outside it when the statement can run again (in a loop or function)
                                $lv = $m.Left; if ($lv -is [System.Management.Automation.Language.ConvertExpressionAst]) { $lv = $lv.Child }
                                if ($lv -isnot [System.Management.Automation.Language.VariableExpressionAst] -or -not $lv.VariablePath.IsUnqualified) { $bad = $true }
                                else {
                                    $again = $false; $y = $ifs.Parent
                                    while ($y) { if ($y -is [System.Management.Automation.Language.LoopStatementAst] -or $y -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $again = $true; break }; $y = $y.Parent }
                                    $vn = $lv.VariablePath.UserPath
                                    $bad = @($vars | Where-Object { $_.VariablePath.UserPath -ieq $vn -and ($_.Extent.StartOffset -gt $ifs.Extent.EndOffset -or ($again -and $_.Extent.EndOffset -lt $ifs.Extent.StartOffset)) }).Count -gt 0
                                }
                            }
                            if ($bad) { break }
                        }
                        if ($bad) { $kind_ = 'effect'; break }
                    }
                    if ($kind_ -ne 'output') { break }
                }
                $r.SwitchUse[$n] = $kind_
            }
        }
    } elseif ($kind -eq 'makefile') {
        $mt = ($Text -split "`r?`n" | ForEach-Object { $_ -replace '#.*$', '' }) -join "`n"
        $macros = @{}; foreach ($m in [regex]::Matches($mt, '(?m)^[ \t]*(\w+)[ \t]*=[ \t]*(.*?)[ \t\r]*$')) { $macros[$m.Groups[1].Value] = $m.Groups[2].Value }
        for ($n = 0; $n -lt 5 -and $mt -match '\$\((\w+)\)'; $n++) { $mt = [regex]::Replace($mt, '\$\((\w+)\)', { param($m) if ($macros.ContainsKey($m.Groups[1].Value)) { $macros[$m.Groups[1].Value] } else { '|' } }) }
        $r.MakeSources = @([regex]::Matches($mt, '[\w.\-]+(?:[\\/]+[\w.\-]+)*\.(?:c|cpp|h|rc|def)\b') | ForEach-Object { $_.Value })
    }
    $uniq = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $ml = New-Object System.Collections.Generic.List[object]
    foreach ($v in $raw) { if ($uniq.Add($v)) { $n = $v.Replace('\', '/'); $i = $n.LastIndexOf('/'); $ml.Add([object[]]@($v, $(if ($i -ge 0) { $n.Substring($i + 1) } else { $n }))) } }
    $r.Mentions = $ml.ToArray()
    $script:RefCache[$Path] = $r
    return $r
}
# The checkout file $Name names, seen from the folders $Bases in order; $null when it names none.
function Find-AvbTreeFile($Idx, [string[]]$Bases, [string]$Name) {
    foreach ($b in $Bases) { $rp = Resolve-AvbTreePath $b $Name; if ($rp -and $Idx.ContainsKey($rp)) { return $Idx[$rp] } }
    return $null
}
# Both checks over one registry object and one checkout map.  Returns @{ Inventory; Modes; Info; Consumers }.
# Runtime: the fixture runs call this once per fixture with the same checkout map; what depends only on the map (file
# index, what each file names) and what depends only on a program's own source texts (its selectable arguments) is kept
# for the same map object and the same texts (reference identity), so only the registry-dependent part is recomputed.
$script:FileState = $null; $script:EdgeState = $null; $script:ModeCache = @{}
function Get-AvbSourceAccounting($R, $Files, $RunnerEnv = $script:RunnerEnv) {
    $inv = New-Object System.Collections.Generic.List[string]; $modes = New-Object System.Collections.Generic.List[string]; $info = New-Object System.Collections.Generic.List[string]; $paramsAcc = New-Object System.Collections.Generic.List[object]; $envAcc = New-Object System.Collections.Generic.List[object]; $diagAcc = New-Object System.Collections.Generic.List[object]; $opAcc = New-Object System.Collections.Generic.List[object]
    $cons = New-Object System.Collections.Generic.List[string]; $openTests = New-Object System.Collections.Generic.List[string]
    $fs = $script:FileState
    if (-not ($fs -and [object]::ReferenceEquals($fs.Files, $Files) -and $fs.Count -eq $Files.Count)) {
        $fs = @{ Files = $Files; Count = $Files.Count; Idx = @{}; Leaves = @{}; Kinds = @{}; Targets = @{}; Outside = @{} }   # case-insensitive, as the file system
        foreach ($k in $Files.Keys) { $fs.Idx[$k] = $k; $fs.Leaves[(Get-AvbLeaf $k)] = $true; $fs.Kinds[$k] = Get-AvbFileKind $k }
        $script:FileState = $fs
    }
    $idx = $fs.Idx; $leaves = $fs.Leaves; $kinds = $fs.Kinds
    $programs = @(Get-P $R 'programs' | Where-Object { $null -ne $_ })
    $incDirs = New-Object System.Collections.Generic.List[string]
    $seeds = New-Object System.Collections.Generic.List[object]   # @(path, program id)
    $byProg = @{}; $progLeaves = @{}
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id'); $kind = [string](Get-P $p 'kind'); $mine = New-Object System.Collections.Generic.List[string]; $byProg[$pid_] = $mine; $progLeaves[$pid_] = @()
        if ($kind -eq 'script') { $sp = Resolve-AvbTreePath '' ([string](Get-P $p 'script')); $progLeaves[$pid_] += @(Get-AvbLeaf ([string](Get-P $p 'script'))); if ($sp -and $idx.ContainsKey($sp)) { $seeds.Add(@($idx[$sp], $pid_)); $mine.Add($idx[$sp]) }; continue }
        if ($kind -ne 'executable') { continue }
        foreach ($t in @(Get-P (Get-P $p 'build') 'targets')) {
            $pr = Get-P $t 'properties'; if ($null -eq $pr) { continue }
            $incl = [string](Get-P $pr 'Includes'); $tv = @{ Source = (Get-P $pr 'Source'); ExtraSources = (Get-P $pr 'ExtraSources'); Makefile = (Get-P $pr 'Makefile') }
            # the resolution of one target's build inputs depends only on their text and the checkout: kept per checkout map
            $tkey = "$incl`n$(@($tv.Source) -join '|')`n$(@($tv.ExtraSources) -join '|')`n$(@($tv.Makefile) -join '|')"
            $tr = $fs.Targets[$tkey]
            if ($null -eq $tr) {
                $tr = @{ Inc = New-Object System.Collections.Generic.List[string]; Found = New-Object System.Collections.Generic.List[string]; Missing = New-Object System.Collections.Generic.List[string]
                         Outside = New-Object System.Collections.Generic.List[string]; Leaves = New-Object System.Collections.Generic.List[string] }
                if ($incl) { foreach ($m in [regex]::Matches($incl, '-I\s*(?:"([^"]+)"|(\S+))')) { $d = Resolve-AvbTreePath '' ($m.Groups[1].Value + $m.Groups[2].Value); if ($null -ne $d) { $tr.Inc.Add($d) } } }
                foreach ($prop in 'Source', 'ExtraSources', 'Makefile') {
                    if ($null -eq $tv[$prop]) { continue }
                    foreach ($one in @($tv[$prop])) {
                        foreach ($v in ([string]$one -split '[,;\s]+')) {
                            if (-not $v) { continue }
                            $tr.Leaves.Add((Get-AvbLeaf $v))
                            $rp = Resolve-AvbTreePath '' $v
                            if ($rp -and $idx.ContainsKey($rp)) { $tr.Found.Add($idx[$rp]) }
                            elseif (-not $rp -or -not (Test-Path -LiteralPath (Join-Path $root $rp) -PathType Leaf)) { $tr.Missing.Add("$prop '$v' does not exist") }
                            else {
                                # a build input outside tests/ (devices/intel_i210_impl.c): no inventory file, but what it
                                # #includes from tests/ through the target's -I folders is reached (tests/unit/host_shim)
                                $tr.Outside.Add($rp); if (-not $fs.Outside.ContainsKey($rp)) { $fs.Outside[$rp] = Read-AvbTextFile (Join-Path $root $rp) }
                            }
                        }
                    }
                }
                $fs.Targets[$tkey] = $tr
            }
            foreach ($d in $tr.Inc) { if (-not $incDirs.Contains($d)) { $incDirs.Add($d) } }
            foreach ($x in $tr.Found) { $seeds.Add(@($x, $pid_)); $mine.Add($x) }
            foreach ($x in $tr.Outside) { $seeds.Add(@($x, $pid_)) }
            foreach ($x in $tr.Leaves) { $progLeaves[$pid_] += @($x) }
            $o = [string](Get-P (Get-P $p 'artifact') 'fileName'); if ($o) { $progLeaves[$pid_] += @($o) }
            foreach ($m in $tr.Missing) { $inv.Add("program '$pid_' build target '$(Get-P $t 'id')': $m") }
        }
    }
    $incBases = $incDirs.ToArray(); $incKey = $incBases -join '|'
    $es = $script:EdgeState
    if (-not ($es -and [object]::ReferenceEquals($es.Files, $Files) -and $es.Count -eq $Files.Count -and $es.IncKey -ceq $incKey)) { $es = @{ Files = $Files; Count = $Files.Count; IncKey = $incKey; Edges = @{}; Closures = @{} }; $script:EdgeState = $es }
    $edges = $es.Edges
    # What one reached file accounts for, as @(path, how).  A path written in a string accounts only for an 'other' file:
    # a source, header, script or makefile is accounted for only by a build definition, an #include, a makefile or a
    # dot-source (a test script another script merely names or starts is a program of its own).
    function Get-Edges([string]$Path) {
        if ($edges.ContainsKey($Path)) { return ,$edges[$Path] }
        $out = New-Object System.Collections.Generic.List[object]; $t = $Files[$Path]
        if ($null -eq $t -and $fs.Outside.ContainsKey($Path)) { $t = $fs.Outside[$Path] }
        if ($null -ne $t) {
            $refs = Get-AvbFileRefs $Path $t; $dir = Get-AvbTreeDir $Path
            $own = [string[]]@($dir, ''); $withInc = [string[]](@($dir, '') + $incBases)
            foreach ($i in $refs.Includes) { if ($leaves.ContainsKey((Get-AvbLeaf $i.Name))) { $f = Find-AvbTreeFile $idx $withInc $i.Name; if ($f) { $out.Add(@($f, "#include in $Path")) } } }
            foreach ($n in $refs.MakeSources) { if ($leaves.ContainsKey((Get-AvbLeaf $n))) { $f = Find-AvbTreeFile $idx $withInc $n; if ($f) { $out.Add(@($f, "named in makefile $Path")) } } }
            foreach ($n in $refs.DotSourced) { if ($leaves.ContainsKey((Get-AvbLeaf $n))) { $f = Find-AvbTreeFile $idx $own $n; if ($f) { $out.Add(@($f, "dot-sourced by $Path")) } } }
            foreach ($m in $refs.Mentions) { if ($leaves.ContainsKey($m[1])) { $f = Find-AvbTreeFile $idx $own $m[0]; if ($f -and $kinds[$f] -eq 'other') { $out.Add(@($f, "named in $Path")) } } }
        }
        $edges[$Path] = $out
        return ,$out
    }
    $reached = @{}; $queue = New-Object System.Collections.Generic.Queue[string]
    foreach ($sd in $seeds) { if (-not $reached.ContainsKey($sd[0])) { $reached[$sd[0]] = "build or run definition of program '$($sd[1])'"; $queue.Enqueue($sd[0]) } }
    while ($queue.Count -gt 0) { foreach ($e in (Get-Edges $queue.Dequeue())) { if (-not $reached.ContainsKey($e[0])) { $reached[$e[0]] = $e[1]; $queue.Enqueue($e[0]) } } }
    # Files without a program of their own (#486 E1, Q 2026-12-14).  One relation is recorded once: a supporting file or
    # source the build and run definitions already reach is a finding.  A supporting file must name one of its program's
    # build inputs or its output (a makefile building its source, a helper starting its makefile).  A source needs the
    # checkout file it names; a consumer relation must exist in the consumer project as that item type (ClCompile not
    # excluded from build; a None item compiles nothing, so it does not carry a build-input).  Recorded files are reached,
    # with what they include or name.
    $pending = New-Object System.Collections.Generic.List[object]
    $psPaths = @{}   # checkout path -> id of its program-source record (#486 AC-16/17 group C)
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id'); $kind = [string](Get-P $p 'kind')
        foreach ($sf in @(Get-P $p 'supportingFiles' | Where-Object { $null -ne $_ })) {
            $v = [string](Get-P $sf 'path'); $rp = Resolve-AvbTreePath '' $v
            if (-not $rp -or -not $idx.ContainsKey($rp)) { $inv.Add("program '$pid_': supporting file '$v' is no file of the checkout below tests/"); continue }
            $rp = $idx[$rp]
            if ($reached.ContainsKey($rp)) { $inv.Add("program '$pid_': supporting file '$rp' is already reached ($($reached[$rp])): one relation is recorded once"); continue }
            $txt = [string]$Files[$rp]; $named = @($progLeaves[$pid_] | Where-Object { $_ -and $txt.IndexOf($_, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
            if (-not $named.Count) { $inv.Add("program '$pid_': supporting file '$rp' names none of the program's build inputs or its output ($((@($progLeaves[$pid_]) | Sort-Object -Unique) -join ', '))"); continue }
            $pending.Add(@($rp, "supporting file of program '$pid_' (names $($named[0]))"))
        }
        if ($kind -ne 'source') { continue }
        $v = [string](Get-P $p 'path'); $rp = Resolve-AvbTreePath '' $v
        if (-not $rp -or -not $idx.ContainsKey($rp)) { $inv.Add("source '$pid_': path '$v' is no file of the checkout below tests/"); continue }
        $rp = $idx[$rp]
        # A program-source record declares the inputs of a C/C++ source that registered executables build (#486 AC-16/17
        # group C): it relates nothing (their build definitions do), there is one per source file, and the file must be
        # one a registered executable builds - checked below, after the program closures.
        if ([string](Get-P $p 'role') -ceq 'program-source') {
            if ($psPaths.ContainsKey($rp)) { $inv.Add("source '$pid_': '$rp' has a second program-source record ('$($psPaths[$rp])'): the inputs of a source are declared once"); continue }
            $psPaths[$rp] = $pid_; continue
        }
        if ($reached.ContainsKey($rp)) { $inv.Add("source '$pid_': '$rp' is already reached ($($reached[$rp])): one relation is recorded once"); continue }
        $role = [string](Get-P $p 'role'); $c = Get-P $p 'consumer'
        if ($null -ne $c) {
            $cp = [string](Get-P $c 'path'); $rel = [string](Get-P $c 'relation'); $cfull = Join-Path $root $cp
            if (-not $cp -or -not (Test-Path -LiteralPath $cfull -PathType Leaf)) { $inv.Add("source '$pid_': consumer '$cp' does not exist"); continue }
            if (-not $fs.Outside.ContainsKey($cp)) { $fs.Outside[$cp] = [System.IO.File]::ReadAllText($cfull) }
            $item = [regex]::Match($fs.Outside[$cp], '<' + $rel + '\s+Include="' + [regex]::Escape($rp.Replace('/', '\')) + '"\s*(/>|>([\s\S]*?)</' + $rel + '>)', 'IgnoreCase')
            if (-not $item.Success) { $inv.Add("source '$pid_': $cp has no <$rel Include=`"$($rp.Replace('/', '\'))`"> item"); continue }
            if ($rel -eq 'ClCompile' -and $item.Groups[2].Value -match '<ExcludedFromBuild[^>]*>\s*true\s*<') { $inv.Add("source '$pid_': $cp excludes $rp from the build, so it is not compiled"); continue }
            if ($role -eq 'build-input' -and $rel -eq 'None') { $inv.Add("source '$pid_': a None item of $cp compiles nothing, it is no build-input"); continue }
        }
        if ($role -eq 'test') { $openTests.Add("${rp}: $([string](Get-P $p 'reason'))") }
        $pending.Add(@($rp, "source record '$pid_' ($role$(if ($null -ne $c) { ", $([string](Get-P $c 'relation')) item of $([string](Get-P $c 'path'))" }))"))
    }
    foreach ($x in $pending) { if (-not $reached.ContainsKey($x[0])) { $reached[$x[0]] = $x[1]; $queue.Enqueue($x[0]) } }
    while ($queue.Count -gt 0) { foreach ($e in (Get-Edges $queue.Dequeue())) { if (-not $reached.ContainsKey($e[0])) { $reached[$e[0]] = $e[1]; $queue.Enqueue($e[0]) } } }
    foreach ($k in $Files.Keys) {
        if ($reached.ContainsKey($k)) { if ([System.IO.Path]::GetExtension($k) -in '.h', '.hpp', '.inl') { $cons.Add("$k <- $($reached[$k])") }; continue }
        $ext = [System.IO.Path]::GetExtension($k).ToLowerInvariant(); $t = $Files[$k]; $kd = $kinds[$k]
        $what = if ($ext -in '.c', '.cpp') { if ($null -ne $t -and (Get-AvbCAnalysis $k $t).HasMain) { 'C/C++ source with main()' } else { 'C/C++ source without main()' } }
                elseif ($kd -eq 'code') { 'header' } elseif ($kd -eq 'script') { 'script' } elseif ($kd -eq 'makefile') { 'makefile' } else { 'other file' }
        $inv.Add("${k}: $what reached from no registered program")
    }
    # selectable arguments per registered program
    $closureOf = @{}   # program id -> its own code files (the closure below), for the suite placement rule
    # Operator inputs (#486 AC-16/17 group C): declared in the record of the source file that reads them - a script's own
    # record, or the program-source record of a C/C++ source - and looked up by that file's path, so the declaration
    # accounts for the input in every program that builds the file, whatever the order of the records.
    $opDecl = @{}   # checkout path -> declarations @{ Owner; Path; Input; Used }
    foreach ($p in $programs) {
        $k = [string](Get-P $p 'kind'); $dp = if ($k -eq 'script') { [string](Get-P $p 'script') } elseif ($k -eq 'source' -and [string](Get-P $p 'role') -ceq 'program-source') { [string](Get-P $p 'path') } else { $null }
        if (-not $dp) { continue }
        $rp = Resolve-AvbTreePath '' $dp; $rp = if ($rp -and $idx.ContainsKey($rp)) { $idx[$rp] } else { $dp }
        foreach ($oi in @(Get-P $p 'operatorInputs')) {
            if ($null -eq $oi) { continue }
            if (-not $opDecl.ContainsKey($rp)) { $opDecl[$rp] = New-Object System.Collections.Generic.List[object] }
            $opDecl[$rp].Add(@{ Owner = [string](Get-P $p 'id'); Path = $rp; Input = [string](Get-P $oi 'input'); Used = $false })
        }
    }
    $opFind = { param([string]$Path, [string[]]$Cands, [bool]$Ins)
        if (-not $opDecl.ContainsKey($Path)) { return $null }
        foreach ($d in $opDecl[$Path]) { foreach ($c in $Cands) { if (($Ins -and [string]::Equals($d.Input, $c, [System.StringComparison]::OrdinalIgnoreCase)) -or ((-not $Ins) -and [string]::Equals($d.Input, $c, [System.StringComparison]::Ordinal))) { return $d } } }
        return $null }
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id'); $kind = [string](Get-P $p 'kind')
        $mine = $byProg[$pid_]; if ($null -eq $mine -or $mine.Count -eq 0) { continue }
        # the program's own files: a script, or its build inputs, the sources its makefile names, and what they #include
        $ckey = "$kind`n$($mine -join '|')"; $pf = $es.Closures[$ckey]
        if ($null -eq $pf) {
        $pf = New-Object System.Collections.Generic.List[string]; $seen = @{}; $q2 = New-Object System.Collections.Generic.Queue[string]
        foreach ($x in $mine) { if (-not $seen.ContainsKey($x)) { $seen[$x] = $true; $q2.Enqueue($x) } }
        while ($q2.Count -gt 0) {
            $x = $q2.Dequeue(); $kd = $kinds[$x]
            if ($null -eq $Files[$x]) { continue }
            if ($kind -eq 'script') { if ($kd -eq 'script') { $pf.Add($x) }; continue }
            if ($kd -notin 'code', 'makefile') { continue }
            if ($kd -eq 'code') { $pf.Add($x) }
            foreach ($e in (Get-Edges $x)) { if (($e[1].StartsWith('#include') -or $e[1].StartsWith('named in makefile')) -and $kinds[$e[0]] -eq 'code' -and -not $seen.ContainsKey($e[0])) { $seen[$e[0]] = $true; $q2.Enqueue($e[0]) } }
        }
        $es.Closures[$ckey] = $pf
        }
        $closureOf[$pid_] = $pf
        $mc = $script:ModeCache[$pid_]; $valid = $mc -and $mc.Paths.Count -eq $pf.Count -and $mc.Kind -eq $kind -and -not $mc.Delegated   # delegated values come from the registry
        for ($i = 0; $valid -and $i -lt $pf.Count; $i++) { $valid = $mc.Paths[$i] -ceq $pf[$i] -and [object]::ReferenceEquals($mc.Texts[$i], $Files[$pf[$i]]) }
        if (-not $valid) {
            $found = [ordered]@{}; $pinfo = New-Object System.Collections.Generic.List[string]; $unrec = New-Object System.Collections.Generic.List[string]
            $pinputs = New-Object System.Collections.Generic.List[object]   # free script parameters and lone positional values: @{ Text; Path; Cands; Ins }
            $params = New-Object System.Collections.Generic.List[object]   # parameters that take a value, judged against the invocations below
            $envReads = New-Object System.Collections.Generic.List[object]   # environment reads, judged against the runner's environment below
            $allowed = @{}; $delegFlag = $false   # -Name -> the values a delegated selector accepts (cases of the model + default)
            if ($kind -eq 'script') {
                foreach ($sp in $pf) {
                    $sr = Get-AvbFileRefs $sp ([string]$Files[$sp])
                    foreach ($prm in $sr.Params) {
                        $n = $prm.Name; $where = "${sp}:$($prm.Line)"
                        if ($n -ieq 'Configuration') { $pinfo.Add("${pid_}: script parameter -$n is the build configuration of the run (run context AVB_DRIVER_BUILD, ADR #552), no test variant ($where)"); continue }
                        if ($prm.Switch) {
                            $use = $sr.SwitchUse[$n]
                            if ($use -eq 'output') { $pinfo.Add("${pid_}: switch -$n only selects output, no test variant (#486 E5) ($where)"); continue }
                            if ($use -eq 'unused') { $pinfo.Add("${pid_}: switch -$n is read nowhere, no test variant ($where)"); continue }
                            $found["-$n"] = @{ Kind = 'switch'; Alternatives = @("-$n"); Where = $where; Insensitive = $true; Prefix = $false }
                        }
                        elseif (@($prm.Set).Count) { foreach ($x in $prm.Set) { $found["-$n $x"] = @{ Kind = "value of -$n"; Alternatives = @($x); Where = $where; Insensitive = $true; Prefix = $false } } }
                        else {
                            # a testcase selection handed to a registered program (#486 Inc 4): its selectable values are that
                            # program's registered '<selector> <case>' invocations (the canonical testcase model) that the
                            # parameter's ValidatePattern admits; the default value is the call without arguments
                            $dsel = @($sr.Delegations | Where-Object { $_.Var -ieq $n })
                            if ($dsel.Count) {
                                $delegFlag = $true
                                foreach ($d in $dsel) {
                                    $dBase = [System.IO.Path]::GetFileName($d.Program) -replace '(?i)\.exe$', ''
                                    $dExe = @(@($R.programs) | Where-Object { [string](Get-P $_ 'kind') -ceq 'executable' })
                                    $dp = @($dExe | Where-Object { $art = Get-P $_ 'artifact'; $art -and [string](Get-P $art 'fileName') -ieq "$dBase.exe" }) | Select-Object -First 1
                                    if ($null -eq $dp) { $dp = @($dExe | Where-Object { @(@(Get-P $_ 'invocations') | Where-Object { $_ -and (([string](Get-P $_ 'runnerKey')) -split '\s+', 2)[0] -ceq $dBase }).Count }) | Select-Object -First 1 }
                                    $cases = @(if ($dp) { foreach ($v in @(Get-P $dp 'invocations')) {
                                        $a = @(@(Get-P $v 'arguments') | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
                                        if ($a.Count -eq 2 -and $a[0] -ceq $d.Selector -and (-not $prm.Pattern -or $a[1] -match $prm.Pattern)) { $a[1] } } })
                                    if (-not $cases.Count) { $unrec.Add("program '$pid_': script parameter -$n is passed as '$($d.Selector) <value>' to $($d.Program) (${sp}:$($d.Line)), which registers no '$($d.Selector) <case>' invocation: an unresolved selector (#486 AC-08)"); continue }
                                    if (-not $allowed.ContainsKey("-$n")) { $allowed["-$n"] = @{ Values = @(); Default = $prm.Default; Program = $d.Program } }
                                    $allowed["-$n"].Values += $cases
                                    foreach ($cv in $cases) {
                                        if ($null -ne $prm.Default -and $cv -ceq $prm.Default) { continue }   # the call without arguments selects it
                                        if (-not $found.Contains("-$n $cv")) { $found["-$n $cv"] = @{ Kind = "case of -$n (registered '$($d.Program) $($d.Selector) $cv')"; Alternatives = @($cv); Where = "${sp}:$($d.Line)"; Insensitive = $false; Prefix = $false } }
                                    }
                                }
                                continue
                            }
                            $vals = @($sr.Compares | Where-Object { $_.Var -ieq $n })
                            if (-not $vals.Count) { $pinputs.Add(@{ Text = "${pid_}: script parameter -$n takes a free value ($where): open AC-16/17 parameter"; Path = $sp; Cands = @("-$n"); Ins = $true }); continue }
                            foreach ($c in $vals) {
                                if ($null -ne $prm.Default -and $c.Value -ieq $prm.Default) { continue }   # the default: the call without -Name selects it
                                if (-not $found.Contains("-$n $($c.Value)")) { $found["-$n $($c.Value)"] = @{ Kind = "value of -$n"; Alternatives = @($c.Value); Where = "${sp}:$($c.Line)"; Insensitive = (-not $c.Sensitive); Prefix = $false } }
                            }
                        }
                    }
                }
            } else {
                $prog = @{ Files = @(foreach ($x in $pf) { @{ Path = $x; A = (Get-AvbCAnalysis $x $Files[$x]) } }); Defines = @{}; Selectors = @() }
                $cli = $false
                foreach ($f in $prog.Files) { foreach ($k in $f.A.Defines.Keys) { $prog.Defines[$k] = $f.A.Defines[$k] }; $prog.Selectors += $f.A.Selectors; if ($f.A.MainArgs) { $cli = $true } }   # main() without parameters selects nothing
                foreach ($f in $prog.Files) {
                    $fParams = New-Object System.Collections.Generic.List[object]
                    foreach ($n in $f.A.Env) {
                        # the name read: a string literal, or a #define'd one of the program's files; otherwise unresolved (never provided)
                        $raw = [string]$n.Name; $res = $null
                        if ($raw -match '^L?"(.*)"$') { $res = $Matches[1] } elseif ($prog.Defines.ContainsKey($raw) -and [string]$prog.Defines[$raw] -match '^L?"(.*)"$') { $res = $Matches[1] }
                        $envReads.Add(@{ Text = "${pid_}: environment variable $raw ($($f.Path):$($n.Line)): open AC-16/17 parameter"; Name = $res; Where = "$($f.Path):$($n.Line)" })
                    }
                    if (-not $cli) { foreach ($n in $f.A.NumArgv) { $pinputs.Add(@{ Text = "${pid_}: positional value $($n.Form) ($($f.Path):$($n.Line)): open AC-16/17 parameter"; Path = $f.Path; Cands = @([regex]::Match($n.Form, 'argv\[[^\]]*\]').Value); Ins = $false }) }; continue }
                    foreach ($g in $f.A.Groups) {
                        $alts = @(); $helpVals = @(); $gk = $null; $gIns = $false; $gPre = $false; $line = $g.Calls[0].Line; $form = 'literal'
                        foreach ($cl in $g.Calls) {
                            $oa = Get-AvbCOperand $cl.A $prog; $ob = Get-AvbCOperand $cl.B $prog
                            $sel = $null; $val = $null
                            if ($oa.Kind -in 'argv', 'selector') { $sel = $oa; $val = $ob } elseif ($ob.Kind -in 'argv', 'selector') { $sel = $ob; $val = $oa }
                            if ($null -eq $sel -or $val.Kind -in 'argv', 'selector') { continue }
                            if ($val.Kind -ne 'tokens') { $unrec.Add("program '$pid_': comparison of an argument with '$($val.Form)' not recognized ($($f.Path):$($cl.Line))"); continue }
                            $form = $val.Form; $alts += $val.Values; $gIns = $gIns -or $cl.Insensitive; $gPre = $gPre -or $cl.Prefix
                            # a help word with the case sensitivity of this comparison (strcmp "-H" is no -h)
                            $helpVals += @($val.Values | Where-Object { if ($cl.Insensitive) { $_ -in $script:HelpArgs } else { $_ -cin $script:HelpArgs } })
                            $gk = if ($sel.Kind -eq 'selector') { 'selector value' }
                                  elseif ($g.Next -or ($null -ne $sel.Index -and $g.Need -gt $sel.Index + 1)) { 'parameter' } else { 'mode' }
                        }
                        if (-not $alts.Count) { continue }
                        $altText = (@($alts) | ForEach-Object { "'$_'" }) -join ', '
                        # Only the help words themselves are CLI functions (#486 E5); every other alternative of the same
                        # comparison and every other row of the same case table stays judged (Q 2026-12-14: help
                        # recognition must not conceal a genuine test mode).
                        $helpAlts = @($alts | Where-Object { $helpVals -ccontains $_ })
                        if ($helpAlts.Count) {
                            $pinfo.Add("${pid_}: $((@($helpAlts) | ForEach-Object { "'$_'" }) -join ', ') ($($f.Path):$line) prints the command-line help, no test variant (#486 E5)")
                            $alts = @($alts | Where-Object { $helpVals -cnotcontains $_ })
                            if (-not $alts.Count) { continue }
                            $altText = (@($alts) | ForEach-Object { "'$_'" }) -join ', '
                        }
                        if ($gk -eq 'parameter') {
                            $fParams.Add(@{ Text = "${pid_}: parameter $altText ($($f.Path):$line) takes a value: open AC-16/17 parameter (#486 E2; no invented value is registered)"
                                            Name = $altText; Where = "$($f.Path):$line"; Alternatives = @($alts); Insensitive = $gIns; Prefix = $gPre; Start = $g.SpanStart; End = $g.SpanEnd
                                            Values = (New-Object System.Collections.Generic.List[object]) }); continue
                        }
                        if ($form -like 'case table*') { foreach ($x in $alts) { if (-not $found.Contains($x)) { $found[$x] = @{ Kind = $gk; Alternatives = @($x); Where = "$($f.Path):$line, $form"; Insensitive = $gIns; Prefix = $gPre } } } }
                        elseif (-not $found.Contains($alts[0])) { $found[$alts[0]] = @{ Kind = $gk; Alternatives = $alts; Where = "$($f.Path):$line"; Insensitive = $gIns; Prefix = $gPre; Default = $g.Default } }
                    }
                    # a numeric conversion inside a parameter's branch (its condition line through the end of its branch) is
                    # that parameter's value; any other one stays an open AC-16/17 parameter of its own
                    foreach ($n in $f.A.NumArgv) {
                        $own = @($fParams | Where-Object { $n.Index -ge $_.Start -and $n.Index -lt $_.End } | Sort-Object { $_.Start } -Descending)
                        $nt = "${pid_}: positional value $($n.Form) ($($f.Path):$($n.Line)): open AC-16/17 parameter"
                        if ($own.Count) { $own[0].Values.Add(@{ Text = $nt; Form = $n.Form; Where = "$($f.Path):$($n.Line)"; Fn = $n.Fn; Arg = $n.Arg; Base = $n.Base }) } else { $pinputs.Add(@{ Text = $nt; Path = $f.Path; Cands = @([regex]::Match($n.Form, 'argv\[[^\]]*\]').Value); Ins = $false }) }
                    }
                    foreach ($x in $fParams) { $params.Add($x) }
                }
            }
            $mc = @{ Kind = $kind; Paths = $pf.ToArray(); Texts = @(foreach ($x in $pf) { $Files[$x] }); Found = $found; Info = $pinfo.ToArray(); Inputs = $pinputs.ToArray(); Params = $params.ToArray(); EnvReads = $envReads.ToArray(); Unrecognized = $unrec.ToArray(); Allowed = $allowed; Delegated = $delegFlag }
            $script:ModeCache[$pid_] = $mc
        }
        foreach ($m in $mc.Info) { $info.Add($m) }
        foreach ($oi in @($mc.Inputs)) {
            $d = & $opFind $oi.Path $oi.Cands $oi.Ins
            if ($d) { $d.Used = $true; $opAcc.Add(@{ Program = $pid_; Key = "$($d.Path)|$($d.Input)"; Texts = @($oi.Text) }) } else { $info.Add($oi.Text) }
        }
        foreach ($m in $mc.Unrecognized) { $modes.Add($m) }
        $invs = @(Get-P $p 'invocations' | Where-Object { $null -ne $_ })
        # a registered value of a delegated testcase selection must be a case of the model, and never its default (the call
        # without arguments already runs that case: a second registration would run it twice)
        foreach ($v in $invs) {
            $a = @(@(Get-P $v 'arguments') | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
            if ($a.Count -ne 2 -or -not $mc.Allowed.ContainsKey($a[0])) { continue }
            $al = $mc.Allowed[$a[0]]; $rk = [string](Get-P $v 'runnerKey')
            if ($null -ne $al.Default -and $a[1] -ceq $al.Default) { $modes.Add("program '$pid_': invocation '$rk' selects the default value '$($a[1])' of $($a[0]), which duplicates the call without arguments") }
            elseif ($al.Values -cnotcontains $a[1]) { $modes.Add("program '$pid_': invocation '$rk' selects '$($a[1])' through $($a[0]), which is no registered case of $($al.Program) (the canonical testcase model)") }
        }
        $invArgs = @(foreach ($v in $invs) { foreach ($x in @(Get-P $v 'arguments')) { if ($null -ne $x) { [string]$x } } })
        # options of a diagnostic program that are no test variant: diagnosticOptions records of the registry (#486 E3)
        $dOpts = @(foreach ($d in @(Get-P $p 'diagnosticOptions')) { if ($null -ne $d) { [string](Get-P $d 'argument') } })
        foreach ($d in $dOpts) {
            if ($invArgs -ccontains $d) { $modes.Add("program '$pid_': diagnostic option '$d' is also an argument of a registered invocation (one record per argument)") }
            $sel = $false
            foreach ($key in $mc.Found.Keys) {
                $e = $mc.Found[$key]; $cmpT = if ($e.Insensitive) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
                foreach ($alt in $e.Alternatives) { if (($e.Prefix -and $d.StartsWith($alt, $cmpT)) -or ((-not $e.Prefix) -and $d.Equals($alt, $cmpT))) { $sel = $true; break } }
                if ($sel) { break }
            }
            # a parameter that takes a value is selected by its comparison as well (group B, Q 2026-12-15)
            foreach ($pm in @($mc.Params)) {
                if ($sel) { break }
                $cmpT = if ($pm.Insensitive) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
                foreach ($alt in $pm.Alternatives) { if (($pm.Prefix -and $d.StartsWith($alt, $cmpT)) -or ((-not $pm.Prefix) -and $d.Equals($alt, $cmpT))) { $sel = $true; break } }
            }
            if (-not $sel) { $modes.Add("program '$pid_': diagnostic option '$d' is selected by no comparison in the program's source (a stale record)") }
        }
        # A parameter that takes a value (#486 AC-16/17 class 1a, Q 2026-12-15) is accounted for when a registered invocation
        # of this program gives it - the argument exactly as the program compares it, followed by a value - and every
        # numeric conversion of its branch converts that registered value completely: argv[N] the invocation's argument
        # N, any other index (argv[++i], argv[i + 1]) the argument after the parameter.  Otherwise the parameter and its
        # values stay listed as open AC-16/17 parameters; a registered value that does not convert is a finding.
        # An environment variable the runner provides to the started test (Get-AvbRunnerEnvironment) is a runtime input of
        # the runner's contract, accounted for; any other one stays an open AC-16/17 parameter (#486 group A, Q 2026-12-15).
        # An environment variable declared as an operator input of the file that reads it is accounted for as well (group
        # C); declared and provided by the runner at once is a finding (one authority per input).
        foreach ($er in @($mc.EnvReads)) {
            $ep = $er.Where -replace ':\d+$', ''
            $d = if ($er.Name) { & $opFind $ep @("env:$($er.Name)") $true } else { $null }
            if ($d) { $d.Used = $true }
            if ($er.Name -and $null -ne $RunnerEnv -and $RunnerEnv.Contains($er.Name)) {
                $envAcc.Add(@{ Program = $pid_; Name = $er.Name; Text = $er.Text })
                if ($d) { $modes.Add("program '$pid_': operator input 'env:$($er.Name)' of '$ep' is also provided by the runner (one authority per input)") }
            }
            elseif ($d) { $opAcc.Add(@{ Program = $pid_; Key = "$($d.Path)|$($d.Input)"; Texts = @($er.Text) }) }
            else { $info.Add($er.Text) }
        }
        foreach ($pm in @($mc.Params)) {
            $cmpT = if ($pm.Insensitive) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
            $pmPath = $pm.Where -replace ':\d+$', ''; $od = & $opFind $pmPath ([string[]]@($pm.Alternatives)) ([bool]$pm.Insensitive)
            if ($od) { $od.Used = $true }
            $hits = @()
            foreach ($v in $invs) {
                $a = @(@(Get-P $v 'arguments') | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
                for ($q = 0; $q -lt $a.Count - 1; $q++) {
                    $ok = $false; foreach ($alt in $pm.Alternatives) { if (($pm.Prefix -and $a[$q].StartsWith($alt, $cmpT)) -or ((-not $pm.Prefix) -and $a[$q].Equals($alt, $cmpT))) { $ok = $true; break } }
                    if ($ok) { $hits += ,@{ Key = [string](Get-P $v 'runnerKey'); Args = $a; Pos = $q }; break }
                }
            }
            if (-not $hits.Count) {
                # A parameter of a program classified Diagnostic is accounted for by its diagnosticOptions record (#486 group
                # B, Q 2026-12-15; the schema allows the records only there): the record's usage shows a <placeholder> after
                # the argument for each value position its branch reads, at least one - no value is registered.
                $drec = @(foreach ($d in @(Get-P $p 'diagnosticOptions')) { if ($null -eq $d) { continue }; $da = [string](Get-P $d 'argument')
                          foreach ($alt in $pm.Alternatives) { if (($pm.Prefix -and $da.StartsWith($alt, $cmpT)) -or ((-not $pm.Prefix) -and $da.Equals($alt, $cmpT))) { $d; break } } })
                if ($drec.Count) {
                    $need = [Math]::Max(1, @($pm['Values'].ToArray() | ForEach-Object { if ($_.Arg -match '^\s*(\d+)\s*$') { "abs$($Matches[1])" } else { 'next' } } | Sort-Object -Unique).Count)
                    $usage = [string](Get-P $drec[0] 'usage'); $tok = @($usage -split '\s+' | Where-Object { $_ }); $da = [string](Get-P $drec[0] 'argument'); $shown = 0
                    $at = [Array]::IndexOf([string[]]$tok, $da)
                    if ($at -ge 0) { for ($q = $at + 1; $q -lt $tok.Count -and $tok[$q] -match '^<[^<>]+>$'; $q++) { $shown++ } }
                    if ($shown -lt $need) { $modes.Add("program '$pid_': diagnostic option '$da' takes $need value(s), its usage '$usage' shows $shown ($($pm.Where))") }
                    $diagAcc.Add(@{ Program = $pid_; Argument = $da; Need = $need; Texts = @(@($pm.Text) + @($pm['Values'].ToArray() | ForEach-Object { $_.Text })) })
                    if ($od) { $modes.Add("program '$pid_': operator input '$($od.Input)' of '$pmPath' is also a diagnostic option (one authority per input)") }
                    continue
                }
                if ($od) { $opAcc.Add(@{ Program = $pid_; Key = "$($od.Path)|$($od.Input)"; Texts = @(@($pm.Text) + @($pm['Values'].ToArray() | ForEach-Object { $_.Text })) }); continue }
                $info.Add($pm.Text); foreach ($n in $pm.Values) { $info.Add($n.Text) }; continue
            }
            if ($od) { $modes.Add("program '$pid_': operator input '$($od.Input)' of '$pmPath' is also given by a registered invocation ('$($hits[0].Key)'): one authority per input") }
            $paramsAcc.Add(@{ Program = $pid_; Kind = $kind; Script = [string](Get-P $p 'script'); Name = $pm.Name; Text = $pm.Text; Values = $pm['Values'].ToArray(); Hits = $hits })   # @() of a List value fails in Windows PowerShell 5.1
            foreach ($n in $pm.Values) {
                $rx = switch -Regex ($n.Fn) {
                    '^(atoi|atol|_atoi64|_wtoi)$' { '^[+-]?\d+$' }
                    '^strto' { if ($n.Base -eq 10) { '^[+-]?\d+$' } elseif ($n.Base -eq 16) { '^[+-]?(0[xX])?[0-9a-fA-F]+$' } elseif ($null -eq $n.Base -or $n.Base -eq 0) { '^[+-]?(0[xX][0-9a-fA-F]+|0[0-7]*|[1-9]\d*)$' } else { $null } }
                    default { $null }   # sscanf: the format decides; not judged
                }
                if ($null -eq $rx) { $info.Add($n.Text); continue }
                foreach ($h in $hits) {
                    $k = if ($n.Arg -match '^\s*(\d+)\s*$') { [int]$Matches[1] - 1 } else { $h.Pos + 1 }
                    if ($k -lt 0 -or $k -ge $h.Args.Count) { $modes.Add("program '$pid_': invocation '$($h.Key)' gives parameter $($pm.Name) no argument at the position $($n.Form) ($($n.Where)) converts"); continue }
                    if ($h.Args[$k] -cnotmatch $rx) { $modes.Add("program '$pid_': invocation '$($h.Key)' gives '$($h.Args[$k])' to $($n.Form) ($($n.Where)) of parameter $($pm.Name), which that conversion does not convert completely") }
                }
            }
        }
        if ($mc.Found.Count -eq 0) { continue }
        $args_ = @($invArgs + $dOpts)
        $noArgCall = @($invs | Where-Object { @(Get-P $_ 'arguments' | Where-Object { $null -ne $_ }).Count -eq 0 }).Count -gt 0
        foreach ($key in $mc.Found.Keys) {
            $e = $mc.Found[$key]; $hit = $false
            if ($e['Default'] -and $noArgCall) { $info.Add("${pid_}: $($e.Kind) '$key' ($($e.Where)) is also taken without any argument (argc < 2): started by the registered call without arguments (#486 E4)"); continue }
            $cmpT = if ($e.Insensitive) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
            foreach ($alt in $e.Alternatives) { foreach ($x in $args_) { if (($e.Prefix -and $x.StartsWith($alt, $cmpT)) -or ((-not $e.Prefix) -and $x.Equals($alt, $cmpT))) { $hit = $true; break } }; if ($hit) { break } }
            if (-not $hit) {
                $alt = if (@($e.Alternatives).Count -gt 1) { " (alternatives $((@($e.Alternatives) | ForEach-Object { "'$_'" }) -join ', '))" } else { '' }
                $modes.Add("program '$pid_': $($e.Kind) '$key'$alt ($($e.Where)) is selectable but no registered invocation or diagnostic option has it")
            }
        }
    }
    # Operator inputs (#486 AC-16/17 group C): a declaration that no registered program's reading of its file matches is
    # stale; a program-source record belongs to a C/C++ file that a registered executable builds - a script declares its
    # inputs in its own record.
    $exeFiles = @{}; $scriptFiles = @{}; $psBad = @{}
    foreach ($p in $programs) {
        $k = [string](Get-P $p 'kind'); $pid_ = [string](Get-P $p 'id')
        if ($k -eq 'executable' -and $null -ne $closureOf[$pid_]) { foreach ($x in $closureOf[$pid_]) { $exeFiles[$x] = $true } }
        elseif ($k -eq 'script') { $sp = Resolve-AvbTreePath '' ([string](Get-P $p 'script')); if ($sp -and $idx.ContainsKey($sp)) { $scriptFiles[$idx[$sp]] = $true } }
    }
    foreach ($rp in @($psPaths.Keys | Sort-Object)) {
        if ($scriptFiles.ContainsKey($rp)) { $inv.Add("source '$($psPaths[$rp])': '$rp' is a registered script: its own record declares its inputs"); $psBad[$psPaths[$rp]] = $true }
        elseif (-not $exeFiles.ContainsKey($rp)) { $inv.Add("source '$($psPaths[$rp])': '$rp' is built by no registered executable: a program-source record declares the inputs of a built source only"); $psBad[$psPaths[$rp]] = $true }
    }
    # one finding per defect: a misplaced program-source record is already named above
    foreach ($key in @($opDecl.Keys | Sort-Object)) { foreach ($d in $opDecl[$key]) { if (-not $d.Used -and -not $psBad.ContainsKey($d.Owner)) { $modes.Add("record '$($d.Owner)': operator input '$($d.Input)' of '$($d.Path)' is read by no registered program that reaches that file (a stale declaration)") } } }
    # Suite placement (#486 comment 7349333655: "Hardware tests must be registered in HardwareUnit or HardwareIntegration
    # or HardwareManualExecution", "Hardware Tests must not be registered in -Suite Unit or Integration").  A registered
    # invocation is a hardware test when it declares a safety class (the executor's hardware need, AvbTestExecution.ps1
    # Get-AvbRegisteredHardwareNeed) or when its executable's own sources open the device (Get-AvbDeviceUse, from the
    # checkout).  Other suites (feature suites, AC-05/06) are neither required nor refused.  The executor runs a classified
    # member of Unit or Integration offline there (its offline exception, test_ioctl_abi): that is accepted only for an
    # executable whose compiled sources are found and use no device token; a script's offline run is not established
    # from its source, so a classified script in Unit or Integration is a finding.
    $place = New-Object System.Collections.Generic.List[string]; $offEx = New-Object System.Collections.Generic.List[string]
    $offSuites = @('Unit', 'Integration'); $hwSuites = $script:HardwareSuiteIds
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id'); $kind = [string](Get-P $p 'kind')
        $invs = @(Get-P $p 'invocations' | Where-Object { $null -ne $_ }); if (-not $invs.Count) { continue }
        $dev = $null
        if ($kind -eq 'executable') { $pf = $closureOf[$pid_]; $dev = if ($null -ne $pf) { Get-AvbDeviceUse ([string[]]@($pf)) $Files } else { @{ Known = $false; Uses = @(); Compiled = 0 } } }
        foreach ($v in $invs) {
            $k = [string](Get-P $v 'runnerKey'); $cls = Get-P (Get-P $v 'executionPolicy') 'safetyClass'
            $sids = @(@(Get-P $v 'suiteMemberships') | Where-Object { $null -ne $_ } | ForEach-Object { [string](Get-P $_ 'suiteId') })
            $inOff = @($sids | Where-Object { $offSuites -ccontains $_ } | Select-Object -Unique); $inHw = @($sids | Where-Object { $hwSuites -ccontains $_ })
            $why = @(); if ($null -ne $cls) { $why += "safety class $cls" }; if ($dev -and @($dev.Uses).Count) { $why += "opens the device: $(@($dev.Uses)[0])" }
            if (-not $why.Count) { continue }
            if (-not $inHw.Count) { $place.Add("invocation '$k' is a hardware test ($($why -join '; ')) without a membership in $($hwSuites -join ', ') (#486 comment 7349333655)") }
            if (-not $inOff.Count) { continue }
            if ($dev -and @($dev.Uses).Count) { $place.Add("invocation '$k' opens the device ($(@($dev.Uses)[0])) but is a member of $($inOff -join ', '): a hardware test is never registered in Unit or Integration (#486 comment 7349333655)") }
            elseif ($kind -eq 'executable' -and $dev.Known) { $offEx.Add("${k}: member of $($inOff -join ', ') with safety class ${cls}: offline there, its $($dev.Compiled) compiled source(s) use no device token") }
            elseif ($kind -eq 'executable') { $place.Add("invocation '$k' ($($why -join '; ')) is a member of $($inOff -join ', '), but no compiled source of program '$pid_' was found: its offline run cannot be established") }
            else { $place.Add("invocation '$k' ($($why -join '; ')) is a member of $($inOff -join ', '): a classified script would run offline there, and a script's offline run cannot be established from its source (#486 comment 7349333655)") }
        }
    }
    return @{ Inventory = $inv; Modes = $modes; Info = @($info | Sort-Object -Unique); Consumers = @($cons | Sort-Object); OpenTests = @($openTests | Sort-Object)
              Closures = $closureOf; Placement = $place.ToArray(); OfflineExceptions = $offEx.ToArray(); ParamsAccounted = $paramsAcc.ToArray(); EnvAccounted = $envAcc.ToArray(); DiagnosticAccounted = $diagAcc.ToArray(); OperatorAccounted = $opAcc.ToArray() }
}

# ---------------------------------------------------------------------------------------------------------------------
# Checks over one registry object.  $Validation is the shared reader's validation of that object (Read-AvbTestRegistry
# or Test-AvbTestRegistry): its closed-schema and identity/reference findings are reported unchanged as registry-schema
# and registry-identities.  Returns ordered check id -> problems.
# ---------------------------------------------------------------------------------------------------------------------
$DispatcherLeaves = @('Run-Tests.ps1', 'Run-Tests-Elevated.ps1', 'Run-Tests-CI.ps1')   # entry points, never registered test scripts (#132)

# Preservation of reference build targets (ordered property tables) in the registry's executable programs: every
# reference target present, every reference property unchanged, the reference targets in their order.  Added targets and
# properties are returned as deltas.
function Compare-BuildTargetPreservation($Programs, $Targets) {
    $bad = New-Object System.Collections.Generic.List[string]; $delta = New-Object System.Collections.Generic.List[string]
    $regT = [ordered]@{}
    foreach ($p in $Programs) { if ([string](Get-P $p 'kind') -eq 'executable') { foreach ($t in @(Get-P (Get-P $p 'build') 'targets')) { if ($t) { $regT[[string](Get-P $t 'id')] = $t } } } }
    $baseT = @($Targets | ForEach-Object { [string]$_['Name'] })
    foreach ($e in $Targets) {
        $n = [string]$e['Name']
        if (-not $regT.Contains($n)) { $bad.Add("build target '$n' removed"); continue }
        $props = Get-P $regT[$n] 'properties'
        $names = @(if ($props -is [System.Management.Automation.PSCustomObject]) { $props.PSObject.Properties.Name })
        foreach ($k in $e.Keys) {
            if ($names -cnotcontains $k) { $bad.Add("build target '$n': property $k removed") }
            elseif ((ConvertTo-Js $e[$k]) -cne (ConvertTo-Js (Get-P $props $k))) { $bad.Add("build target '$n': property $k changed from $(ConvertTo-Js $e[$k]) to $(ConvertTo-Js (Get-P $props $k))") }
        }
        foreach ($k in $names) { if (-not $e.Contains($k)) { $delta.Add("build target '$n': property $k added") } }
    }
    if ((@($regT.Keys | Where-Object { $baseT -ccontains $_ }) -join '|') -cne (@($baseT | Where-Object { $regT.Contains($_) }) -join '|')) { $bad.Add('the existing build targets changed their order') }
    foreach ($n in $regT.Keys) { if ($baseT -cnotcontains $n) { $delta.Add("build target '$n' added") } }
    return @{ Problems = $bad; Deltas = $delta }
}

function Invoke-RegistryChecks($R, $Validation) {
    $res = [ordered]@{}
    foreach ($id in 'registry-schema', 'registry-identities', 'registry-dispatch-paths', 'build-targets-parity', 'artifact-classification-parity',
                    'invocations-complete', 'invocation-arguments', 'suite-membership-parity', 'execution-policy-parity', 'informational-parity',
                    'traceability-parity', 'suite-declarations-parity') { $res[$id] = New-Object System.Collections.Generic.List[string] }
    # --- closed schema, identities and references: the shared reader's validation -----------------------------------
    foreach ($id in 'registry-schema', 'registry-identities') { foreach ($m in @($Validation[$id])) { if ($null -ne $m) { $res[$id].Add($m) } } }
    $suites = @(Get-P $R 'suites' | Where-Object { $null -ne $_ }); $programs = @(Get-P $R 'programs' | Where-Object { $null -ne $_ })
    $invs = @(foreach ($p in $programs) { if (@('executable', 'script') -contains [string](Get-P $p 'kind')) { foreach ($v in @(Get-P $p 'invocations')) { [pscustomobject]@{ Program = $p; Inv = $v } } } })
    # --- admissible execution paths (rule of this test, not registry data) -------------------------------------------
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id')
        if ([string](Get-P $p 'kind') -eq 'script') {
            $sp = [string](Get-P $p 'script')
            if ($sp -cne $pid_) { $res['registry-dispatch-paths'].Add("script program '$pid_' names script '$sp'") }
            # a script runs through the interpreter of its extension (tools/lib/NativeExit.ps1 Invoke-AvbTestProcess -Script:
            # .ps1 powershell.exe, .py python.exe; #486 Increment 4, Q 2026-12-15); any other file cannot start
            if (-not $sp.StartsWith('tests/') -or $sp -notmatch '\.(ps1|py)$' -or $sp.Contains('\') -or $sp -match '(^|/)\.\.(/|$)') { $res['registry-dispatch-paths'].Add("script '$sp' is no repository-relative tests/ PowerShell or Python test") }
            elseif (-not (Test-Path -LiteralPath (Join-Path $root $sp))) { $res['registry-dispatch-paths'].Add("script '$sp' does not exist") }
            if ($DispatcherLeaves -contains [System.IO.Path]::GetFileName($sp)) { $res['registry-dispatch-paths'].Add("script '$sp' is a dispatcher entry point, never a registered test") }
            foreach ($v in @(Get-P $p 'invocations')) {
                $rk = [string](Get-P $v 'runnerKey'); $ck = Get-AvbCanonicalRunnerKey "ps1:$sp" @(Get-P $v 'arguments')
                if ($rk -cne $ck) { $res['registry-dispatch-paths'].Add("invocation '$rk' of script program '$sp' is not its canonical key '$ck' (script and arguments)") }
            }
        } else {
            $art = Get-P $p 'artifact'
            if ($art -and [string](Get-P $art 'fileName') -match '[\\/:]') { $res['registry-dispatch-paths'].Add("program '$pid_': artifact fileName '$(Get-P $art 'fileName')' is not a bare file name in the test output directory") }
            foreach ($v in @(Get-P $p 'invocations')) {
                $rk = [string](Get-P $v 'runnerKey')
                if ($rk.StartsWith('ps1:') -or (Get-HilBinName $rk) -cne $pid_) { $res['registry-dispatch-paths'].Add("invocation '$rk' does not dispatch program '$pid_'") }
            }
        }
    }
    # --- build targets ------------------------------------------------------------------------------------------------
    $script:BuildTargetDeltas = @()
    if (-not $B.TargetsExact) {
        # Preservation reference (Build-Tests.ps1 builds from the registry): every reference target unchanged and in
        # order; additions are deltas.
        $bp = Compare-BuildTargetPreservation $programs $B.Targets
        foreach ($m in $bp.Problems) { $res['build-targets-parity'].Add("$m (reference: $($B.TargetsSource))") }
        $script:BuildTargetDeltas = @($bp.Deltas)
    } else {
        # Exact parity with a Build-Tests.ps1 $AllTests catalogue.
        $regTargets = @($programs | Where-Object { [string](Get-P $_ 'kind') -eq 'executable' } | ForEach-Object { @(Get-P (Get-P $_ 'build') 'targets') } | Where-Object { $_ })
        $expIds = @($B.Targets | ForEach-Object { [string]$_['Name'] }); $actIds = @($regTargets | ForEach-Object { [string](Get-P $_ 'id') })
        foreach ($n in $expIds) { if ($actIds -cnotcontains $n) { $res['build-targets-parity'].Add("build target '$n' missing") } }
        foreach ($n in $actIds) { if ($expIds -cnotcontains $n) { $res['build-targets-parity'].Add("build target '$n' is not in Build-Tests.ps1") } }
        $common = @($actIds | Where-Object { $expIds -ccontains $_ })
        if (($common -join '|') -cne (@($expIds | Where-Object { $actIds -ccontains $_ }) -join '|')) { $res['build-targets-parity'].Add('build target order differs from $AllTests') }
        foreach ($e in $B.Targets) {
            $t = @($regTargets | Where-Object { [string](Get-P $_ 'id') -ceq [string]$e['Name'] }) | Select-Object -First 1
            if (-not $t) { continue }
            $props = Get-P $t 'properties'
            $act = @(@(if ($props -is [System.Management.Automation.PSCustomObject]) { $props.PSObject.Properties.Name }) | Sort-Object)
            if ((@($e.Keys | Sort-Object) -join '|') -cne ($act -join '|')) { $res['build-targets-parity'].Add("$($e['Name']): property set differs"); continue }
            foreach ($k in $e.Keys) { if ((ConvertTo-Js $e[$k]) -cne (ConvertTo-Js (Get-P $props $k))) { $res['build-targets-parity'].Add("$($e['Name']).$k differs") } }
        }
    }
    # --- artifact classifications -------------------------------------------------------------------------------------
    $arts = @($programs | ForEach-Object { Get-P $_ 'artifact' } | Where-Object { $_ })
    foreach ($k in $B.Classification.Keys) {
        $a = @($arts | Where-Object { [string](Get-P $_ 'id') -ceq $k })
        if ($a.Count -ne 1) { $res['artifact-classification-parity'].Add("classified artifact '$k' has no artifact record") }
        elseif ([string](Get-P $a[0] 'classification') -cne $B.Classification[$k]) { $res['artifact-classification-parity'].Add("artifact '$k' classification differs") }
    }
    $script:PolicyDeltas = @(); $script:PolicyAuthorized = @()
    foreach ($a in $arts) { if ($null -ne (Get-P $a 'classification') -and -not $B.Classification.Contains([string](Get-P $a 'id'))) {
        if ($B.PolicyExact) { $res['artifact-classification-parity'].Add("artifact '$(Get-P $a 'id')' is classified, the runner table is not") } else { $script:PolicyDeltas += "artifact '$(Get-P $a 'id')': classification added" } } }
    # --- invocations: completeness, arguments, memberships, policies, informational sets, issue references -----------
    $byKey = @{}; foreach ($x in $invs) { $byKey[[string](Get-P $x.Inv 'runnerKey')] = $x }
    foreach ($k in $B.Keys.Keys) { if (-not $byKey.ContainsKey($k)) { $res['invocations-complete'].Add("runner entry '$k' has no invocation record") } }
    $script:SuiteDeltas = @()
    foreach ($k in $byKey.Keys) { if (-not $B.Keys.Contains($k)) {
        if ($B.SuitesExact) { $res['invocations-complete'].Add("invocation '$k' is in no runner table") } else { $script:SuiteDeltas += "invocation '$k' added" } } }
    foreach ($k in @($byKey.Keys | Where-Object { $B.Keys.Contains($_) })) {
        $x = $byKey[$k]; $v = $x.Inv
        $spell = if ($B.Spelled.ContainsKey($k)) { $B.Spelled[$k] } else { $k }
        $exp = @(Get-ArgVector $spell); $act = @(Get-P $v 'arguments')
        if ($act.Count -ne $exp.Count -or (@($act | ForEach-Object { "[$_]" }) -join '') -cne (@($exp | ForEach-Object { "[$_]" }) -join '')) {
            $res['invocation-arguments'].Add("${k}: arguments $(@($act | ForEach-Object { "[$_]" }) -join '') differ from the runner's $(@($exp | ForEach-Object { "[$_]" }) -join '')")
        }
        if (-not $RunnerQuotesArguments) { foreach ($a in $act) { if (-not [string]$a -or [string]$a -match '[\s"]') { $res['invocation-arguments'].Add("${k}: argument '$a' cannot be passed by the runner's command line") } } }
        $actM = @(foreach ($m in @(Get-P $v 'suiteMemberships')) { if ($m) { "{0}|{1}|{2}|{3}|{4}" -f (Get-P $m 'suiteId'), (Get-P $m 'disposition'), (Get-P $m 'order'), (Get-P $m 'spelling'), (Get-P $m 'reason') } })
        $expM = @(if ($B.Members.ContainsKey($k)) { $B.Members[$k] })
        if (-not $B.SuitesExact) {
            # Preservation: every reference membership unchanged; an added membership is a delta.
            $lost = @($expM | Where-Object { $actM -cnotcontains $_ }); $added = @($actM | Where-Object { $expM -cnotcontains $_ })
            if ($lost.Count) { $res['suite-membership-parity'].Add("${k}: memberships [$(@($actM | Sort-Object) -join '; ')] lost or changed [$($lost -join '; ')] (reference: $($B.SuitesSource))") }
            foreach ($m in $added) { $script:SuiteDeltas += "${k}: membership $m added" }
        } elseif ((@($actM | Sort-Object) -join "`n") -cne (@($expM | Sort-Object) -join "`n")) { $res['suite-membership-parity'].Add("${k}: memberships [$(@($actM | Sort-Object) -join '; ')] differ from the runner's [$(@($expM | Sort-Object) -join '; ')]") }
        $pol = Get-P $v 'executionPolicy'
        $es = if ($B.Safety.ContainsKey($k)) { $B.Safety[$k] } else { $null }
        if (-not $B.PolicyExact -and $null -eq $es -and $null -ne (Get-P $pol 'safetyClass')) { $script:PolicyDeltas += "${k}: safety class '$(Get-P $pol 'safetyClass')' added" }
        elseif ([string](Get-P $pol 'safetyClass') -cne [string]$es -or ($null -eq $es) -ne ($null -eq (Get-P $pol 'safetyClass'))) { $res['execution-policy-parity'].Add("${k}: safety class '$(Get-P $pol 'safetyClass')' differs from '$es' in $($B.PolicySource)") }
        $ef = if ($B.Fixed.ContainsKey($k)) { $B.Fixed[$k] } else { $null }; $af = Get-P $pol 'fixedTimeoutSeconds'
        $authF = @(if (-not $B.PolicyExact) { Get-AvbAuthorizedPolicyChange $k 'fixedTimeoutSeconds' })
        $authFOk = @($authF | Where-Object { $null -ne $ef -and $null -ne $af -and $_.From -ceq [string]$ef -and $_.To -ceq [string]$af })
        if (-not $B.PolicyExact -and $null -eq $ef -and $null -ne $af) { $script:PolicyDeltas += "${k}: fixed timeout $af added" }
        elseif ($authFOk.Count) { $script:PolicyAuthorized += "${k}: fixed timeout $ef -> $af ($($authFOk[0].Authority))" }
        elseif (($null -eq $ef) -ne ($null -eq $af) -or ($null -ne $ef -and [int]$af -ne $ef)) {
            $res['execution-policy-parity'].Add(("${k}: fixed timeout '$af' differs from '$ef' in $($B.PolicySource)" +
                $(if ($authF.Count) { "; authorized is only $(@($authF | ForEach-Object { "$($_.From) -> $($_.To) ($($_.Authority))" }) -join ', ')" } else { '' })))
        }
        $ep = if ($B.PerAdapter.ContainsKey($k)) { $B.PerAdapter[$k] } else { $null }; $ap = Get-P $pol 'perAdapterTimeout'
        $apText = if ($ap -is [System.Management.Automation.PSCustomObject]) { @($ap.PSObject.Properties | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ';' } else { $null }
        $authP = @(if (-not $B.PolicyExact) { Get-AvbAuthorizedPolicyChange $k 'perAdapterTimeout' })
        $authPOk = @($authP | Where-Object { $null -ne $ep -and $null -ne $apText -and $_.From -ceq [string]$ep -and $_.To -ceq [string]$apText })
        if (-not $B.PolicyExact -and $null -eq $ep -and $null -ne $ap) { $script:PolicyDeltas += "${k}: per-adapter timeout '$apText' added" }
        elseif ($authPOk.Count) { $script:PolicyAuthorized += "${k}: per-adapter timeout '$ep' -> '$apText' ($($authPOk[0].Authority))" }
        elseif ([string]$apText -cne [string]$ep -or ($null -eq $ep) -ne ($null -eq $ap)) {
            $res['execution-policy-parity'].Add(("${k}: per-adapter timeout '$apText' differs from '$ep' in $($B.PolicySource)" +
                $(if ($authP.Count) { "; authorized is only $(@($authP | ForEach-Object { "'$($_.From)' -> '$($_.To)' ($($_.Authority))" }) -join ', ')" } else { '' })))
        }
        $actI = @(foreach ($m in @(Get-P $v 'informationalMemberships')) { if ($m) { "$(Get-P $m 'setId')|$(Get-P $m 'order')" } }); $expI = @(if ($B.Info.ContainsKey($k)) { $B.Info[$k] })
        if (-not $B.PolicyExact) {
            $lostI = @($expI | Where-Object { $actI -cnotcontains $_ }); foreach ($m in @($actI | Where-Object { $expI -cnotcontains $_ })) { $script:PolicyDeltas += "${k}: informational membership $m added" }
            if ($lostI.Count) { $res['informational-parity'].Add("${k}: informational memberships [$($actI -join ';')] lost or changed [$($lostI -join ';')] (reference: $($B.PolicySource))") }
        } elseif ((@($actI | Sort-Object) -join ';') -cne (@($expI | Sort-Object) -join ';')) { $res['informational-parity'].Add("${k}: informational memberships [$($actI -join ';')] differ from [$($expI -join ';')]") }
        $actR = @(Get-P (Get-P $v 'traceability') 'issueRefs' | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ } | Sort-Object -Unique)
        $expR = @($B.Refs[$k])
        if ($B.SuitesExact -and $B.PolicyExact) {
            # The runner still keeps its own tables: the references in its entry comments are the exact reference.
            if (($actR -join ',') -cne ($expR -join ',')) { $res['traceability-parity'].Add("${k}: issue references [$($actR -join ',')] differ from the runner comment's [$($expR -join ',')]") }
        } else {
            # Preservation (header; as Invoke-BaselinePreservation): every historical reference kept, an added one is a delta.
            $lostR = @($expR | Where-Object { $actR -notcontains $_ })
            if ($lostR.Count) { $res['traceability-parity'].Add("${k}: issue references [$($actR -join ',')] lost historical reference(s) [$($lostR -join ',')] (reference: $($B.PolicySource))") }
            foreach ($n in @($actR | Where-Object { $expR -notcontains $_ })) { $script:PolicyDeltas += "${k}: issue reference #$n added" }
        }
    }
    # --- suite declarations ------------------------------------------------------------------------------------------
    foreach ($n in $B.SuiteDefaults.Keys) {
        $s = @($suites | Where-Object { [string](Get-P $_ 'id') -ceq $n })
        if ($s.Count -ne 1) { $res['suite-declarations-parity'].Add("suite '$n' not declared once") } elseif ([int](Get-P $s[0] 'defaultTimeoutSeconds') -ne $B.SuiteDefaults[$n]) { $res['suite-declarations-parity'].Add("suite '$n' default timeout differs") }
    }
    $all = @($suites | Where-Object { [string](Get-P $_ 'id') -ceq 'All' }) | Select-Object -First 1
    if (-not $all -or ((@(Get-P $all 'derivedFrom') -join '+') -cne ($B.AllDerivedFrom -join '+'))) { $res['suite-declarations-parity'].Add("All must derive from $($B.AllDerivedFrom -join ' + ')") }
    # An additional suite (PR #551 review r4854548256) is a delta, not a finding, when it is valid: a positive whole number of
    # seconds as its default (the runner applies it), and, when derived, only simple suites as its parts (the selection reads
    # memberships of the parts; a derived part has none).  Undeclared parts are registry-identities findings of the reader.
    foreach ($s in $suites) {
        $id = [string](Get-P $s 'id'); if ($B.SuiteDefaults.Contains($id)) { continue }
        $d = Get-P $s 'defaultTimeoutSeconds'
        if (-not ($d -is [int] -or $d -is [long]) -or [long]$d -le 0) { $res['suite-declarations-parity'].Add("suite '$id': defaultTimeoutSeconds '$d' is no positive whole number of seconds") }
        $parts = @(if ((Test-Has $s 'derivedFrom') -and $null -ne (Get-P $s 'derivedFrom')) { @(Get-P $s 'derivedFrom') | ForEach-Object { [string]$_ } })
        foreach ($pt in $parts) {
            $ps = @($suites | Where-Object { [string](Get-P $_ 'id') -ceq $pt })
            if ($ps.Count -eq 1 -and (Test-Has $ps[0] 'derivedFrom') -and $null -ne (Get-P $ps[0] 'derivedFrom')) { $res['suite-declarations-parity'].Add("suite '$id' derives from the derived suite '$pt'") }
        }
        $script:SuiteDeltas += "suite '$id' added ($(if ($parts.Count) { "derived from $($parts -join ' + ')" } else { 'simple' }), default $d s)"
    }
    return $res
}

# ---------------------------------------------------------------------------------------------------------------------
# Preservation against a committed baseline (-BaselineRef)
# ---------------------------------------------------------------------------------------------------------------------
# Standard output of one git command in this repository, as UTF-8 text without BOM (blob bytes are not re-encoded by a
# console code page).  A failing command throws with git's own message.
function Invoke-GitText([string[]]$GitArgs) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'; $psi.Arguments = (@('-C', ('"' + $root + '"')) + $GitArgs) -join ' '
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $err = $proc.StandardError.ReadToEndAsync()
    $buf = New-Object System.IO.MemoryStream
    $proc.StandardOutput.BaseStream.CopyTo($buf); $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) { throw "git $($GitArgs -join ' ') exited $($proc.ExitCode): $($err.Result.Trim())" }
    $text = [System.Text.Encoding]::UTF8.GetString($buf.ToArray())
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    return $text
}
# Every element of the baseline $B0 must be in the registry unchanged; additions are returned as deltas.
function Invoke-BaselinePreservation($R, $B0) {
    $bad = New-Object System.Collections.Generic.List[string]; $delta = New-Object System.Collections.Generic.List[string]
    $suites = @(Get-P $R 'suites' | Where-Object { $null -ne $_ }); $programs = @(Get-P $R 'programs' | Where-Object { $null -ne $_ })
    function Format-Argv($a) { @($a | ForEach-Object { "[$_]" }) -join '' }
    # build targets: properties unchanged, existing targets in their order
    $bt = Compare-BuildTargetPreservation $programs $B0.Targets
    foreach ($m in $bt.Problems) { $bad.Add($m) }; foreach ($m in $bt.Deltas) { $delta.Add($m) }
    # artifact classifications
    $arts = @{}; foreach ($p in $programs) { $a = Get-P $p 'artifact'; if ($a) { $arts[[string](Get-P $a 'id')] = $a } }
    foreach ($k in $B0.Classification.Keys) {
        if (-not $arts.ContainsKey($k)) { $bad.Add("classified artifact '$k' removed") }
        elseif ([string](Get-P $arts[$k] 'classification') -cne $B0.Classification[$k]) { $bad.Add("artifact '$k': classification changed from '$($B0.Classification[$k])' to '$(Get-P $arts[$k] 'classification')'") }
    }
    foreach ($k in $arts.Keys) { if ($null -ne (Get-P $arts[$k] 'classification') -and -not $B0.Classification.Contains($k)) { $delta.Add("artifact '$k': classification '$(Get-P $arts[$k] 'classification')' added") } }
    # variants: argument vector, memberships, policies, informational sets, issue references
    $byKey = [ordered]@{}; foreach ($p in $programs) { foreach ($v in @(Get-P $p 'invocations')) { if ($v) { $byKey[[string](Get-P $v 'runnerKey')] = $v } } }
    foreach ($k in $B0.Keys.Keys) {
        if (-not $byKey.Contains($k)) { $bad.Add("variant '$k' removed"); continue }
        $v = $byKey[$k]
        $exp = @(Get-ArgVector $(if ($B0.Spelled.ContainsKey($k)) { $B0.Spelled[$k] } else { $k })); $act = @(Get-P $v 'arguments')
        if ($act.Count -ne $exp.Count -or (Format-Argv $act) -cne (Format-Argv $exp)) { $bad.Add("${k}: arguments changed from $(Format-Argv $exp) to $(Format-Argv $act)") }
        $regM = @{}; foreach ($m in @(Get-P $v 'suiteMemberships')) { if ($m) { $regM["$(Get-P $m 'suiteId')|$(Get-P $m 'disposition')"] = $m } }
        $baseM = @{}
        foreach ($s in @(if ($B0.Members.ContainsKey($k)) { $B0.Members[$k] })) {
            $f = $s -split '\|', 5; $g = "$($f[0])|$($f[1])"; $baseM[$g] = $true
            if (-not $regM.ContainsKey($g)) { $bad.Add("${k}: $($f[1]) membership in suite $($f[0]) removed"); continue }
            if ([string](Get-P $regM[$g] 'spelling') -cne $f[3]) { $bad.Add("${k}: spelling in suite $($f[0]) changed from '$($f[3])' to '$(Get-P $regM[$g] 'spelling')'") }
            if ([string](Get-P $regM[$g] 'reason') -cne $f[4]) { $bad.Add("${k}: $($f[1]) reason in suite $($f[0]) changed from '$($f[4])' to '$(Get-P $regM[$g] 'reason')'") }
        }
        foreach ($g in $regM.Keys) { if (-not $baseM.ContainsKey($g)) { $delta.Add("${k}: membership $g added") } }
        $pol = Get-P $v 'executionPolicy'; $ap = Get-P $pol 'perAdapterTimeout'
        $apText = if ($ap -is [System.Management.Automation.PSCustomObject]) { @($ap.PSObject.Properties | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ';' } else { $null }
        foreach ($spec in @(@('safety class', $B0.Safety, (Get-P $pol 'safetyClass')), @('fixed timeout', $B0.Fixed, (Get-P $pol 'fixedTimeoutSeconds')), @('per-adapter timeout', $B0.PerAdapter, $apText))) {
            $was = if ($spec[1].ContainsKey($k)) { [string]$spec[1][$k] } else { $null }
            $now = if ($null -ne $spec[2]) { [string]$spec[2] } else { $null }
            if ($null -ne $was -and $now -cne $was) { $bad.Add("${k}: $($spec[0]) changed from '$was' to '$now'") }
            elseif ($null -eq $was -and $null -ne $now) { $delta.Add("${k}: $($spec[0]) '$now' added") }
        }
        $regI = @(foreach ($m in @(Get-P $v 'informationalMemberships')) { if ($m) { [string](Get-P $m 'setId') } })
        $baseI = @(foreach ($s in @(if ($B0.Info.ContainsKey($k)) { $B0.Info[$k] })) { ($s -split '\|')[0] })
        foreach ($s in $baseI) { if ($regI -cnotcontains $s) { $bad.Add("${k}: informational membership in $s removed") } }
        foreach ($s in $regI) { if ($baseI -cnotcontains $s) { $delta.Add("${k}: informational membership in $s added") } }
        $regR = @(Get-P (Get-P $v 'traceability') 'issueRefs' | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ })
        foreach ($n in @($B0.Refs[$k])) { if ($regR -notcontains $n) { $bad.Add("${k}: issue reference #$n removed") } }
        foreach ($n in $regR) { if (@($B0.Refs[$k]) -notcontains $n) { $delta.Add("${k}: issue reference #$n added") } }
    }
    foreach ($k in $byKey.Keys) {
        if ($B0.Keys.Contains($k)) { continue }
        $where = @(foreach ($m in @(Get-P $byKey[$k] 'suiteMemberships')) { if ($m) { "$(Get-P $m 'suiteId') $(Get-P $m 'disposition') #$(Get-P $m 'order')" } }) -join ', '
        $delta.Add("variant '$k' added ($where)")
    }
    # relative positions: the existing entries keep their order in every suite, gap and attended-only list and informational set
    $baseG = [ordered]@{}; $regG = @{}
    foreach ($k in $B0.Members.Keys) { foreach ($s in $B0.Members[$k]) { $f = $s -split '\|', 5; $g = "$($f[0])|$($f[1])"; if (-not $baseG.Contains($g)) { $baseG[$g] = @() }; $baseG[$g] += [pscustomobject]@{ O = [int]$f[2]; K = $k } } }
    foreach ($k in $B0.Info.Keys) { foreach ($s in $B0.Info[$k]) { $f = $s -split '\|'; $g = "info:$($f[0])"; if (-not $baseG.Contains($g)) { $baseG[$g] = @() }; $baseG[$g] += [pscustomobject]@{ O = [int]$f[1]; K = $k } } }
    foreach ($k in $byKey.Keys) {
        foreach ($m in @(Get-P $byKey[$k] 'suiteMemberships')) { if ($m) { $g = "$(Get-P $m 'suiteId')|$(Get-P $m 'disposition')"; if (-not $regG.ContainsKey($g)) { $regG[$g] = @() }; $regG[$g] += [pscustomobject]@{ O = [int](Get-P $m 'order'); K = $k } } }
        foreach ($m in @(Get-P $byKey[$k] 'informationalMemberships')) { if ($m) { $g = "info:$(Get-P $m 'setId')"; if (-not $regG.ContainsKey($g)) { $regG[$g] = @() }; $regG[$g] += [pscustomobject]@{ O = [int](Get-P $m 'order'); K = $k } } }
    }
    foreach ($g in $baseG.Keys) {
        $baseSeq = @($baseG[$g] | Sort-Object O | ForEach-Object { $_.K })
        $regSeq = @(@(if ($regG.ContainsKey($g)) { $regG[$g] }) | Sort-Object O | ForEach-Object { $_.K } | Where-Object { $baseSeq -ccontains $_ })
        if (($regSeq -join "`n") -cne (@($baseSeq | Where-Object { $regSeq -ccontains $_ }) -join "`n")) { $bad.Add("${g}: the existing entries changed their relative order") }
    }
    # suite declarations
    foreach ($n in $B0.SuiteDefaults.Keys) {
        $s = @($suites | Where-Object { [string](Get-P $_ 'id') -ceq $n })
        if ($s.Count -ne 1) { $bad.Add("suite '$n' removed") }
        elseif ([int](Get-P $s[0] 'defaultTimeoutSeconds') -ne $B0.SuiteDefaults[$n]) { $bad.Add("suite '$n': default timeout changed from $($B0.SuiteDefaults[$n]) s to $(Get-P $s[0] 'defaultTimeoutSeconds') s") }
    }
    foreach ($s in $suites) { if (-not $B0.SuiteDefaults.Contains([string](Get-P $s 'id'))) { $delta.Add("suite '$(Get-P $s 'id')' added") } }
    $all = @($suites | Where-Object { [string](Get-P $_ 'id') -ceq 'All' }) | Select-Object -First 1
    $allNow = if ($all) { @(Get-P $all 'derivedFrom') -join ' + ' } else { '' }
    if ($allNow -cne ($B0.AllDerivedFrom -join ' + ')) { $bad.Add("All derivation changed from '$($B0.AllDerivedFrom -join ' + ')' to '$allNow'") }
    return @{ Problems = $bad; Deltas = $delta }
}

# ---------------------------------------------------------------------------------------------------------------------
# Main: the registry under test
# ---------------------------------------------------------------------------------------------------------------------
$read = Read-AvbTestRegistry -Path $RegistryPath
if ($read.Problems['registry-present'].Count -gt 0) { Write-Check 'registry-present' @($read.Problems['registry-present']); Write-Host "Summary: $script:passed passed, $script:failed failed"; exit 1 }
Write-Check 'registry-json-parses' @($read.Problems['registry-json-parses'])
if ($null -eq $read.Registry) { Write-Host "Summary: $script:passed passed, $script:failed failed"; exit 1 }
$R = $read.Registry
$results = Invoke-RegistryChecks $R $read.Problems
foreach ($id in $results.Keys) { Write-Check $id @($results[$id]) }
foreach ($d in $script:BuildTargetDeltas) { Write-Host "  DELTA $d (against $($B.TargetsSource))" }
foreach ($d in $script:SuiteDeltas) { Write-Host "  DELTA $d (against $($B.SuitesSource))" }
foreach ($d in @(if (Get-Variable -Name PolicyDeltas -Scope Script -ErrorAction SilentlyContinue) { $script:PolicyDeltas })) { Write-Host "  DELTA $d (against $($B.PolicySource))" }
foreach ($d in @(if (Get-Variable -Name PolicyAuthorized -Scope Script -ErrorAction SilentlyContinue) { $script:PolicyAuthorized })) { Write-Host "  AUTHORIZED $d (against $($B.PolicySource))" }

# Build-Tests.ps1 keeps no build-target catalogue of its own (#486, ADR #552): it takes its build definitions from the
# registry through the shared reader.  STATIC source check (the selection itself is exercised through the real build
# entry point by tests/unit/ci/test_artifact_completeness.ps1, TEST-COMPLETE-005..007): no $AllTests assignment, no
# hashtable literal with two or more build-definition keys, and the reader is dot-sourced.
$bnc = @()
$bAst = [System.Management.Automation.Language.Parser]::ParseInput($buildText, $buildPath, [ref]$null, [ref]$null)
if (Get-Assignment $bAst 'AllTests') { $bnc += 'Build-Tests.ps1 assigns $AllTests' }
foreach ($h in @($bAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] -and @($n.KeyValuePairs | Where-Object { [string]$_.Item1.Extent.Text -cmatch '^(Name|Type|Source|ExtraSources|Makefile|Output|Includes)$' }).Count -ge 2 }, $true))) {
    $bnc += "Build-Tests.ps1 line $($h.Extent.StartLineNumber): build-definition hashtable literal"
}
if (-not $bAst.Find({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -and $n.Extent.Text -match 'AvbTestRegistry\.ps1' }, $true)) { $bnc += 'Build-Tests.ps1 does not dot-source tools/lib/AvbTestRegistry.ps1' }
Write-Check 'build-no-catalogue-static' $bnc

# Existing entry points keep their parameters (AC-04).  Implementation text is not asserted: #486 replaces the catalogues,
# and #132 requires the local-to-CI dispatch to be removed.
$ifd = @()
foreach ($spec in @(
    @{ path = $buildPath; names = @('Configuration', 'TestName', 'ShowDetails', 'BuildDiagnosticTools', 'RequireDriverSha256') },
    @{ path = $ciPath;    names = @('Configuration', 'Suite', 'Tests', 'FailFast', 'TestTimeoutSeconds', 'LogsDir', 'ResultsJson', 'PriorResultsDir', 'HilLockWaitSeconds', 'LocalDiagnostic') },
    @{ path = $localPath; names = @('Configuration', 'Quick', 'Full', 'SkipHardwareCheck', 'CollectLogs', 'TestExecutable', 'TestArgs', 'HardwareOnly', 'SecureBootCheck') },
    @{ path = $elevPath;  names = @('Configuration', 'Full', 'TestName', 'TestExecutable', 'TestArgs', 'LogFile', 'CaptureDbgView', 'Suite', 'ResultsJson', 'PriorResultsDir', 'TimeoutSeconds') })) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($spec.path, [ref]$null, [ref]$null)
    $declared = @($ast.ParamBlock.Parameters | ForEach-Object { [string]$_.Name.VariablePath.UserPath })
    foreach ($n in $spec.names) { if ($declared -notcontains $n) { $ifd += "$($spec.path): parameter $n missing from param()" } }
}
Write-Check 'entry-point-parameters-preserved' $ifd

# Run-Tests.ps1 keeps no selection catalogue of its own (#486 Increment 3, AC-01): its -Quick list, its static
# verification scripts and its -HardwareOnly entry come from tests/Registry.json through the shared reader.  STATIC
# source check over the registry under test: no string in Run-Tests.ps1 names a registered program - a runner key or its
# program part, an artifact file name with or without .exe, a script path (/ or \) or a script file name.  Suite ids are
# not program names: the suite order of the full run is checked by runner-selection-parity below and by
# tests/unit/ci/test_hil_dispatch_paths.ps1 (TEST-HILPATH-027, the dispatch itself).
$rnc = @()
$regNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($p in @($R.programs)) {
    if ([string](Get-P $p 'kind') -ceq 'script') { $sp = [string](Get-P $p 'script'); foreach ($x in $sp, $sp.Replace('/', '\'), [System.IO.Path]::GetFileName($sp)) { [void]$regNames.Add($x) } }
    $pa = Get-P $p 'artifact'
    if ($pa) { $fnm = [string](Get-P $pa 'fileName'); if ($fnm) { [void]$regNames.Add($fnm); [void]$regNames.Add([System.IO.Path]::GetFileNameWithoutExtension($fnm)) } }
    foreach ($v in @(Get-P $p 'invocations')) { if ($v) { $k = [string](Get-P $v 'runnerKey'); [void]$regNames.Add($k); [void]$regNames.Add(($k -split '\s+', 2)[0]) } }
}
$lAst = [System.Management.Automation.Language.Parser]::ParseFile($localPath, [ref]$null, [ref]$null)
foreach ($s in @($lAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true))) {
    if ($regNames.Contains([string]$s.Value)) { $rnc += "Run-Tests.ps1 line $($s.Extent.StartLineNumber): '$($s.Value)' names a registered program" }
}
Write-Check 'runner-no-catalogue-static' $rnc

# No entry point and no shared library keeps its own suite default timeouts (#486 AC-16/17, Increment 6, Q 2026-12-15):
# suites[].defaultTimeoutSeconds is read through the shared reader only.  STATIC source check over the syntax trees of
# Run-Tests-CI.ps1, the shared executor, Run-Tests.ps1, Run-Tests-Elevated.ps1 and Build-Tests.ps1: no switch clause and
# no hashtable entry maps a suite id of the registry under test to a number literal.  The check proves it can see: a
# synthetic switch and a synthetic hashtable naming a declared suite (controlled input, not production text) must each
# be found, or the check reports itself blind.
$nsd = @()
$suiteIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($s in @($R.suites)) { if ($s) { [void]$suiteIds.Add([string](Get-P $s 'id')) } }
$findSuiteDefaults = {
    param($Ast)
    $hits = @()
    foreach ($sw in @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.SwitchStatementAst] }, $true))) {
        foreach ($c in @($sw.Clauses)) {
            $cond = $c.Item1; $body = @($c.Item2.Statements)
            if ($cond -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $suiteIds.Contains([string]$cond.Value) -and
                $body.Count -eq 1 -and $body[0].Extent.Text.Trim() -match '^\d+$') { $hits += "line $($cond.Extent.StartLineNumber): switch clause '$($cond.Value)' { $($body[0].Extent.Text.Trim()) }" }
        }
    }
    foreach ($h in @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true))) {
        foreach ($kv in @($h.KeyValuePairs)) {
            $k = $kv.Item1; $v = $kv.Item2.Extent.Text.Trim()
            $kn = if ($k -is [System.Management.Automation.Language.StringConstantExpressionAst]) { [string]$k.Value } else { '' }
            if ($kn -and $suiteIds.Contains($kn) -and $v -match '^\d+$') { $hits += "line $($k.Extent.StartLineNumber): hashtable entry $kn = $v" }
        }
    }
    return @($hits)
}
foreach ($f in @($ciPath, (Join-Path $root 'tools\lib\AvbTestExecution.ps1'), $localPath, $elevPath, $buildPath)) {
    $fAst = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$null, [ref]$null)
    foreach ($hit in @(& $findSuiteDefaults $fAst)) { $nsd += "$([System.IO.Path]::GetFileName($f)) ${hit}: a suite default timeout of its own (registry: suites[].defaultTimeoutSeconds)" }
}
$probeSuite = @($suiteIds)[0]
$probeAst = [System.Management.Automation.Language.Parser]::ParseInput(("`$t = switch (`$Suite) {{ ""{0}"" {{ 77 }} default {{ 1 }} }}`n`$m = @{{ {0} = 78 }}" -f $probeSuite), [ref]$null, [ref]$null)
$probeHits = @(& $findSuiteDefaults $probeAst)
if (@($probeHits | Where-Object { $_ -match 'switch clause' }).Count -ne 1 -or @($probeHits | Where-Object { $_ -match 'hashtable entry' }).Count -ne 1) { $nsd += "blind: the synthetic switch and hashtable for suite '$probeSuite' gave [$($probeHits -join ' | ')]" }
Write-Check 'executor-no-suite-defaults-static' $nsd

# Runner-provided environment (#486 AC-16/17 group A, Q 2026-12-15: "Derive runner-provided runtime variables generically
# from actual assignment and consumption paths.  No hardcoded environment-variable allowlists.  Avoid false positives from
# unrelated assignments.").  A synthetic runner tree: only what its entry point loads (dot-source, & or New-Module
# -ArgumentList, also through a variable) counts, and only a real assignment of a value to the process environment
# ($env:NAME = ..., <psi>.EnvironmentVariables['NAME'] = ...).  Not a producer: an assignment inside a string, a cleared
# variable ('' or $null), a file named only as data, a file started in a process of its own.
$red = @()
if (-not (Get-Command Get-AvbRunnerEnvironment -ErrorAction SilentlyContinue)) { $red += 'Get-AvbRunnerEnvironment is not defined' }
else {
    $synth = @{
        'tools/test/R.ps1' = @'
param([string]$Configuration = 'Debug')
. (Join-Path $PSScriptRoot '..\lib\L.ps1')
$lib2 = Join-Path $PSScriptRoot '..\lib\M.ps1'
$m = New-Module -Name M -ArgumentList $lib2 -ScriptBlock { param($p) . $p }
$env:ZZ_ENTRY = $Configuration
$cmd = "`$env:ZZ_IN_STRING = 1"
$env:ZZ_CLEARED = ''
$env:ZZ_NULLED = $null
$inputs = @('tools/lib/U.ps1')
& powershell.exe -NoProfile -File (Join-Path $PSScriptRoot 'Child.ps1')
'@
        'tools/lib/L.ps1' = "function Start-Zz { param(`$did) `$psi = New-Object System.Diagnostics.ProcessStartInfo; `$psi.EnvironmentVariables['ZZ_PSI'] = `$did }`n"
        'tools/lib/M.ps1' = "`$env:ZZ_MODULE = 'x'`n"
        'tools/lib/U.ps1' = "`$env:ZZ_UNLOADED = 'x'`n"
        'tools/test/Child.ps1' = "`$env:ZZ_CHILD = 'x'`n"
    }
    $env0 = Get-AvbRunnerEnvironment -Entries @('tools/test/R.ps1') -ReadText { param($rel) $synth[$rel] }
    $got = @($env0.Names | Sort-Object) -join ','
    if ($got -cne 'ZZ_ENTRY,ZZ_MODULE,ZZ_PSI') { $red += "synthetic runner: provided [$got], expected [ZZ_ENTRY,ZZ_MODULE,ZZ_PSI]" }
    if ((@($env0.Files | Sort-Object) -join ',') -cne 'tools/lib/L.ps1,tools/lib/M.ps1,tools/test/R.ps1') { $red += "synthetic runner: load path [$(@($env0.Files | Sort-Object) -join ',')], expected [tools/lib/L.ps1,tools/lib/M.ps1,tools/test/R.ps1]" }
}
Write-Check 'runner-environment-derivation' $red

# The selection of Run-Tests.ps1 from the registry equals its lists before the migration (#486 Increment 3, AC-01/AC-04):
# tests/unit/ci/fixtures/run-tests-selection-pre-migration.json - the -Quick list (each name as that revision resolved
# it), the static verification map, the static ids of -Quick and of the full run, the -HardwareOnly run and the suite
# order of the full run of Run-Tests.ps1 at 9bf1b03, extracted once from its git blob.  The registry's informational
# sets Quick, StaticVerification and HardwareOnly (in set order) and its suites[].fullRunOrder must reproduce them; a
# Quick entry keeps the suite it was resolved to.  One authorized difference: a static script that received
# -Configuration now receives its registered arguments (none) and takes the configuration from the run context
# AVB_DRIVER_BUILD that Run-Tests.ps1 sets before its first test start (Q 2026-12-15; TEST-REGS-CFG-006/011); it is an
# AUTHORIZED line.  Counter-probes on copies of the registry prove that a lost member, a changed order and a lost suite
# position are found.
$selectionFixture = Join-Path $PSScriptRoot 'fixtures\run-tests-selection-pre-migration.json'
function Test-AvbRunnerSelectionParity($Registry, $Ref) {
    $bad = [System.Collections.Generic.List[string]]::new(); $auth = [System.Collections.Generic.List[string]]::new()
    try {
        $members = { param($id) @((Get-AvbTestSetSelection -Registry $Registry -Set $id).Members) }
        $keyOf = { param($sid) 'ps1:' + [string]$Ref.staticVerification.$sid.path }
        $static = @(& $members 'StaticVerification'); $staticKeys = @($static | ForEach-Object { $_.RunnerKey })
        $want = @($Ref.full.staticIds | ForEach-Object { & $keyOf $_ })
        if (($staticKeys -join '|') -cne ($want -join '|')) { $bad.Add("set StaticVerification [$($staticKeys -join ', ')] differs from the static verification of the full run [$($want -join ', ')]") }
        foreach ($sid in @($Ref.staticVerification.PSObject.Properties.Name)) {
            $m = @($static | Where-Object { $_.RunnerKey -ceq (& $keyOf $sid) }); if (-not $m.Count) { continue }
            $va = @($m[0].Arguments)
            if ($va.Count) { $bad.Add("$(& $keyOf $sid) ($sid): registered arguments [$($va -join '][')], expected none") }
            elseif ($Ref.staticVerification.$sid.passesConfiguration) { $auth.Add("$(& $keyOf $sid) ($sid): -Configuration <configuration> replaced by its registered arguments (none) and the run context AVB_DRIVER_BUILD (Q 2026-12-15, #486 Increment 3)") }
        }
        $quick = @(& $members 'Quick')
        $got = @($quick | Where-Object { $staticKeys -ccontains $_.RunnerKey } | ForEach-Object { $_.RunnerKey }); $want = @($Ref.quick.staticIds | ForEach-Object { & $keyOf $_ })
        if (($got -join '|') -cne ($want -join '|')) { $bad.Add("set Quick: static verification [$($got -join ', ')] differs from [$($want -join ', ')]") }
        $got = @($quick | Where-Object { $staticKeys -cnotcontains $_.RunnerKey } | ForEach-Object { $_.RunnerKey })
        $want = @(foreach ($q in @($Ref.quick.programs)) { if ($null -ne $q.unresolvedEntry) { [string]$q.unresolvedEntry } else { foreach ($e in @($q.entries)) { [string]$e.entry } } })
        if (($got -join '|') -cne ($want -join '|')) { $bad.Add("set Quick: entries [$($got -join ', ')] differ from the resolved quick list [$($want -join ', ')]") }
        foreach ($q in @($Ref.quick.programs)) { foreach ($e in @($q.entries)) {
            $m = @($quick | Where-Object { $_.RunnerKey -ceq [string]$e.entry })
            if ($m.Count -and @($m[0].Suites) -cnotcontains [string]$e.suite) { $bad.Add("set Quick: $($e.entry) ($($q.name)) is no longer in suite $($e.suite) [$(@($m[0].Suites) -join ', ')]") }
        } }
        $ho = @(& $members 'HardwareOnly'); $got = @($ho | ForEach-Object { $_.RunnerKey })
        if (($got -join '|') -cne (@($Ref.hardwareOnly.entries) -join '|')) { $bad.Add("set HardwareOnly [$($got -join ', ')] differs from [$(@($Ref.hardwareOnly.entries) -join ', ')]") }
        foreach ($m in $ho) { if (@($m.Suites) -cnotcontains [string]$Ref.hardwareOnly.suite) { $bad.Add("set HardwareOnly: $($m.RunnerKey) is not in suite $($Ref.hardwareOnly.suite) [$(@($m.Suites) -join ', ')]") } }
        $got = @(Get-AvbTestFullRunOrder -Registry $Registry)
        if (($got -join '|') -cne (@($Ref.suiteOrder) -join '|')) { $bad.Add("full-run suites (suites[].fullRunOrder) [$($got -join ', ')] differ from [$(@($Ref.suiteOrder) -join ', ')]") }
    } catch { $bad.Add("not evaluated: $($_.Exception.Message)") }
    return @{ Problems = @($bad); Authorized = @($auth) }
}
$selRef = if (Test-Path -LiteralPath $selectionFixture) { [System.IO.File]::ReadAllText($selectionFixture, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } else { $null }
if ($null -eq $selRef) { Write-Check 'runner-selection-parity' @("reference $selectionFixture missing") }
else {
    Write-Host "selection reference: tests/unit/ci/fixtures/run-tests-selection-pre-migration.json (Run-Tests.ps1 $($selRef.source.revision.Substring(0, 7)), blob $($selRef.source.gitBlob.Substring(0, 8)))"
    $sp = Test-AvbRunnerSelectionParity $R $selRef
    foreach ($d in $sp.Authorized) { Write-Host "  AUTHORIZED $d" }
    Write-Check 'runner-selection-parity' $sp.Problems
    $spBad = @()
    $spProbes = [ordered]@{
        'quick-member-lost' = { param($r) $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.informationalMemberships | Where-Object { $_.setId -ceq 'Quick' }).Count -and @($_.suiteMemberships).Count })[1]
                                $v.informationalMemberships = @($v.informationalMemberships | Where-Object { $_.setId -cne 'Quick' }); [string]$v.runnerKey }
        'static-order-changed' = { param($r) $vs = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.informationalMemberships | Where-Object { $_.setId -ceq 'StaticVerification' }).Count } | Sort-Object { [long]@($_.informationalMemberships | Where-Object { $_.setId -ceq 'StaticVerification' })[0].order })
                                   $a = @($vs[0].informationalMemberships | Where-Object { $_.setId -ceq 'StaticVerification' })[0]; $b = @($vs[-1].informationalMemberships | Where-Object { $_.setId -ceq 'StaticVerification' })[0]
                                   $o = $a.order; $a.order = $b.order; $b.order = $o; [string]$vs[0].runnerKey }
        'suite-position-lost' = { param($r) $s = @($r.suites | Where-Object { $_.PSObject.Properties['fullRunOrder'] } | Sort-Object { [long]$_.fullRunOrder })[1]; $s.PSObject.Properties.Remove('fullRunOrder'); [string]$s.id }
    }
    foreach ($n in $spProbes.Keys) {
        try {
            $copy = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $named = & $spProbes[$n] $copy
            $pp = @((Test-AvbRunnerSelectionParity $copy $selRef).Problems)
            if (-not @($pp | Where-Object { $_.Contains($named) -and $_ -notlike 'not evaluated*' }).Count) { $spBad += "${n}: '$named' not found [$($pp -join ' | ')]" }
            else { Write-Host "  probe ${n}: $named -> $(@($pp | Where-Object { $_.Contains($named) })[0])" }
        } catch { $spBad += "${n}: probe not evaluated: $($_.Exception.Message)" }
    }
    Write-Check 'runner-selection-parity-probes' $spBad
}

# ---------------------------------------------------------------------------------------------------------------------
# Fixture self-check: each defect class fails exactly its own check, naming the mutated record
# ---------------------------------------------------------------------------------------------------------------------
if ($selfCheck -and $script:failed -eq 0) {
    $fixtures = @(
        @{ Name = 'missing-variant'; Expect = @('invocations-complete'); Mutate = {
            param($r)   # drop the last runner-table variant of the first program with more than one hardware-suite variant in the
                        # runner tables (an invocation added after the snapshot, #486 Inc 2, is in no table: dropping it is no gap)
            $inTables = { param($v) $B.Keys.Contains([string]$v.runnerKey) -and @($v.suiteMemberships | Where-Object { $_.suiteId -like 'Hardware*' }).Count -gt 0 }
            $p = @($r.programs | Where-Object { $pp = $_; @(@($pp.invocations) | Where-Object { & $inTables $_ }).Count -gt 1 })[0]
            $gone = @(@($p.invocations) | Where-Object { & $inTables $_ })[-1]; $p.invocations = @($p.invocations | Where-Object { -not [object]::ReferenceEquals($_, $gone) }); return [string]$gone.runnerKey } },
        @{ Name = 'argument-boundaries'; Expect = @('invocation-arguments'); Mutate = {
            param($r)   # join the first invocation that has two or more arguments into one argument
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.arguments).Count -ge 2 })[0]
            $v.arguments = @((@($v.arguments) -join ' ')); return [string]$v.runnerKey } },
        @{ Name = 'hardware-suite-assignment'; Expect = @('suite-membership-parity'); Mutate = {
            param($r)   # move the first scheduled HardwareIntegration invocation into HardwareUnit, after its last entry
            $last = @($r.programs | ForEach-Object { @($_.invocations) } | ForEach-Object { @($_.suiteMemberships) } | Where-Object { $_.suiteId -eq 'HardwareUnit' -and $_.disposition -eq 'scheduled' } | ForEach-Object { [int]$_.order } | Measure-Object -Maximum).Maximum
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.suiteMemberships | Where-Object { $_.suiteId -eq 'HardwareIntegration' -and $_.disposition -eq 'scheduled' }).Count -eq 1 -and @($_.suiteMemberships).Count -eq 1 })[0]
            $v.suiteMemberships[0].suiteId = 'HardwareUnit'; $v.suiteMemberships[0].order = $last + 1; return [string]$v.runnerKey } },
        # Against a suite preservation reference an added invocation is a delta, so only the path rule rejects it there.
        @{ Name = 'dispatcher-as-test-script'; Expect = @(@('registry-dispatch-paths') + @(if ($B.SuitesExact) { 'invocations-complete' })); Mutate = {
            param($r)   # register the local entry point as a Unit test script (the path rule and exact runner tables reject it)
            $k = 'ps1:tools/test/Run-Tests.ps1'
            $r.programs += ([pscustomobject]@{ id = 'tools/test/Run-Tests.ps1'; kind = 'script'; script = 'tools/test/Run-Tests.ps1'; invocations = @([pscustomobject]@{
                id = $k; runnerKey = $k; arguments = @(); suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 100000 })
                executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }) })
            return 'tools/test/Run-Tests.ps1' } },
        @{ Name = 'script-without-an-interpreter'; Expect = @(@('registry-dispatch-paths') + @(if ($B.SuitesExact) { 'invocations-complete' })); Mutate = {
            param($r)   # an existing tests/ file that is neither .ps1 nor .py registered as a script: nothing can start it
            $k = 'ps1:tests/Registry.json'
            $r.programs += ([pscustomobject]@{ id = 'tests/Registry.json'; kind = 'script'; script = 'tests/Registry.json'; invocations = @([pscustomobject]@{
                id = $k; runnerKey = $k; arguments = @(); suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 100000 })
                executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }) })
            return 'tests/Registry.json' } },
        # Script variants (#486, Q 2026-12-10): the canonical key of the script and its argument vector, as for executables.
        @{ Name = 'script-variant-argument-with-space'; Expect = @(if ($B.SuitesExact) { 'invocations-complete' }); Mutate = {
            param($r)   # a valid variant of the first script program: arguments [-Label][two words], key with the quoted text
            $p = @($r.programs | Where-Object { $_.kind -eq 'script' })[0]; $k = "ps1:$($p.script) -Label ""two words"""
            $p.invocations = @(@($p.invocations) + [pscustomobject]@{ id = $k; runnerKey = $k; arguments = @('-Label', 'two words'); suiteMemberships = @()
                executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } })
            return $k } },
        @{ Name = 'script-variant-key-arguments-mismatch'; Expect = @(@('registry-dispatch-paths') + @(if ($B.SuitesExact) { 'invocations-complete' })); Mutate = {
            param($r)   # the same key with the vector split at the space: [-Label][two][words] is not the vector the key names
            $p = @($r.programs | Where-Object { $_.kind -eq 'script' })[0]; $k = "ps1:$($p.script) -Label ""two words"""
            $p.invocations = @(@($p.invocations) + [pscustomobject]@{ id = $k; runnerKey = $k; arguments = @('-Label', 'two', 'words'); suiteMemberships = @()
                executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } })
            return $k } },
        @{ Name = 'workflow-dispatch-data'; Expect = @('registry-schema'); Mutate = {
            param($r)   # workflow / dispatch-route data on a test program (#486 Finding 5)
            $p = @($r.programs | Where-Object { $_.kind -eq 'script' })[0]
            $p | Add-Member -NotePropertyName workflow -NotePropertyValue '.github/workflows/registry-completeness.yml'; return [string]$p.id } },
        @{ Name = 'second-catalogue'; Expect = @('registry-schema'); Mutate = {
            param($r)   # a parallel top-level collection beside programs[]
            $r | Add-Member -NotePropertyName dispatchPathPolicy -NotePropertyValue ([pscustomobject]@{ dispatchScripts = @('tools/test/Run-Tests.ps1') }); return 'dispatchPathPolicy' } },
        # suites[].fullRunOrder (#486 Increment 3, Q 2026-12-15): a positive integer, once per value, never on a derived suite.
        @{ Name = 'full-run-order-twice'; Expect = @('registry-identities'); Mutate = {
            param($r)   # the second full-run suite takes the position of the first
            $s = @($r.suites | Where-Object { $_.PSObject.Properties['fullRunOrder'] } | Sort-Object { [long]$_.fullRunOrder })
            $s[1].fullRunOrder = $s[0].fullRunOrder; return "suite '$($s[1].id)'" } },
        @{ Name = 'full-run-order-on-derived-suite'; Expect = @('registry-schema'); Mutate = {
            param($r)   # a composite suite placed into the full run
            $s = @($r.suites | Where-Object { $_.PSObject.Properties['derivedFrom'] -and $null -ne $_.derivedFrom })[0]
            $s | Add-Member -NotePropertyName fullRunOrder -NotePropertyValue 99; return "suite '$($s.id)'" } },
        @{ Name = 'full-run-order-not-a-positive-integer'; Expect = @('registry-schema'); Mutate = {
            param($r)   # a position written as text
            $s = @($r.suites | Where-Object { $_.PSObject.Properties['fullRunOrder'] })[0]; $s.fullRunOrder = '1'; return "suite '$($s.id)'" } },
        # suites[].budgetReservePercent (#486 Increment 7, Q 2026-12-15): a non-negative integer.
        @{ Name = 'budget-reserve-not-an-integer'; Expect = @('registry-schema'); Mutate = {
            param($r)   # a reserve written as text
            $s = @($r.suites | Where-Object { $_.PSObject.Properties['budgetReservePercent'] }); if (-not $s.Count) { throw 'no suite declares budgetReservePercent (fixture coverage not established)' }; $s = $s[0]; $s.budgetReservePercent = '30'; return "suite '$($s.id)': budgetReservePercent must be a non-negative integer" } },
        @{ Name = 'budget-reserve-negative'; Expect = @('registry-schema'); Mutate = {
            param($r)   # a reserve that would shorten the derived budget
            $s = @($r.suites | Where-Object { $_.PSObject.Properties['budgetReservePercent'] }); if (-not $s.Count) { throw 'no suite declares budgetReservePercent (fixture coverage not established)' }; $s = $s[0]; $s.budgetReservePercent = -1; return "suite '$($s.id)': budgetReservePercent must be a non-negative integer" } },
        # testParameters of a PowerShell test script's own record (#486 Increment 8, G0b): accepted with the rules of a
        # program-source record's test parameters
        @{ Name = 'script-test-parameters-accepted'; Expect = @(); Mutate = {
            param($r)   # a valid count on the first script record without test parameters
            $sp = @($r.programs | Where-Object { [string]$_.kind -ceq 'script' -and $null -eq $_.PSObject.Properties['testParameters'] })[0]
            $sp | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject][ordered]@{ name = 'ZZ_COUNT'; value = 3; unit = 'count'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @(486) } })
            return [string]$sp.id } },
        @{ Name = 'script-test-parameter-bad-unit'; Expect = @('registry-schema'); Mutate = {
            param($r)   # a unit outside count, ms, s on a script record
            $sp = @($r.programs | Where-Object { [string]$_.kind -ceq 'script' -and $null -eq $_.PSObject.Properties['testParameters'] })[0]
            $sp | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject][ordered]@{ name = 'ZZ_WAIT'; value = 3; unit = 'min'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @(486) } })
            return "program '$([string]$sp.id)' test parameter 'ZZ_WAIT': unit 'min'" } },
        @{ Name = 'diagnostic-options-on-a-test-program'; Expect = @('registry-schema'); Mutate = {
            param($r)   # #486 E3 (Q 2026-12-14): an option record accounts only for an option of a program classified Diagnostic
            $p = @($r.programs | Where-Object { $_.kind -eq 'executable' -and $null -ne $_.artifact -and ($null -eq $_.artifact.PSObject.Properties['classification'] -or $null -eq $_.artifact.classification) })[0]
            $p | Add-Member -NotePropertyName diagnosticOptions -NotePropertyValue @([pscustomobject]@{ argument = '--zz'; usage = 'x --zz'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "program '$($p.id)': diagnosticOptions need an artifact classified Diagnostic" } },
        # operator inputs (#486 AC-16/17 group C): only in the record of their source file - a script, or a program-source
        # record - closed { input, class, reason, traceability }, never a value
        @{ Name = 'operator-inputs-on-an-executable'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'executable' })[0]
            $p | Add-Member -NotePropertyName operatorInputs -NotePropertyValue @([pscustomobject]@{ input = '--zz'; class = 'OperatorInput'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "program '$($p.id)': property 'operatorInputs' not allowed" } },
        @{ Name = 'operator-input-unknown-class'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'script' })[0]
            $p | Add-Member -NotePropertyName operatorInputs -NotePropertyValue @([pscustomobject]@{ input = '-Zz'; class = 'Default'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "operator input '-Zz': class 'Default' is none of" } },
        @{ Name = 'operator-input-with-a-value'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'script' })[0]
            $p | Add-Member -NotePropertyName operatorInputs -NotePropertyValue @([pscustomobject]@{ input = '-Zz'; class = 'OperatorInput'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; value = '5' })
            return "property 'value' not allowed in a operator record" } },
        @{ Name = 'operator-input-declared-twice-in-a-record'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'script' })[0]; $o = { [pscustomobject]@{ input = '-Zz'; class = 'OperatorInput'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } } }
            $p | Add-Member -NotePropertyName operatorInputs -NotePropertyValue @((& $o), (& $o))
            return "operator input '-Zz' declared twice" } },
        @{ Name = 'program-source-without-inputs'; Expect = @('registry-schema'); Mutate = {
            param($r) $r.programs += [pscustomobject]@{ id = 'zz-ps'; kind = 'source'; path = 'tests/zz.c'; role = 'program-source'; consumer = $null; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @(); operatorInputs = @() }
            return "program 'zz-ps': a program-source record declares the inputs of its source, at least one" } },
        @{ Name = 'operator-inputs-on-a-historical-source'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -ne 'program-source' })[0]
            $p | Add-Member -NotePropertyName operatorInputs -NotePropertyValue @([pscustomobject]@{ input = '-Zz'; class = 'OperatorInput'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "program '$($p.id)': operator inputs belong to a script or a program-source record" } },
        # test parameters (#486 AC-16/17): on a program-source record or a script's own record (#486 Increment 8, G0b: the
        # script reads them through the shared reader), never on an executable record (its sources' records hold them); name
        # an upper-case C identifier, value inside its range, override one of the record's operator inputs, a duration budget
        # never on a count
        @{ Name = 'test-parameters-on-an-executable'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'executable' })[0]
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ'; value = 1; unit = 'count'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "property 'testParameters' not allowed in a executable record" } },
        @{ Name = 'test-parameter-out-of-range'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_N'; value = 12; minimum = 1; maximum = 10; unit = 'count'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_N': value 12 is outside 1..10" } },
        @{ Name = 'test-parameter-override-unknown'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_N'; value = 1; unit = 'count'; override = 'env:ZZ_NONE'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_N': override 'env:ZZ_NONE' names no operator input of the record" } },
        @{ Name = 'test-parameter-budget-on-a-count'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_N'; value = 1; unit = 'count'; budget = [pscustomobject]@{ scope = 'run' }; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_N': a count has no duration budget" } },
        @{ Name = 'test-parameter-name-not-an-identifier'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'zz-n'; value = 1; unit = 'count'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'zz-n': name is no upper-case C identifier" } },
        @{ Name = 'test-parameter-repeat-unknown'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_W'; value = 1; unit = 's'; budget = [pscustomobject]@{ scope = 'run'; repeat = 'ZZ_X' }; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_W': repeat 'ZZ_X' names no count parameter of the record" } },
        @{ Name = 'test-parameter-overridden-duration-without-group'; Expect = @('registry-schema'); Mutate = {
            param($r)   # an operator-selectable duration whose budget names no group of alternatives (#486 Increment 7)
            $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' -and $_.PSObject.Properties['operatorInputs'] -and -not $_.PSObject.Properties['testParameters'] }); $p = if ($p.Count) { $p[0] } else { $null }
            if ($null -eq $p) { throw 'no program-source record with operator inputs and without test parameters (fixture coverage not established)' }
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_W'; value = 1; unit = 's'; override = [string]@($p.operatorInputs)[0].input; budget = [pscustomobject]@{ scope = 'run' }; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_W': an overridden duration is an alternative of a budget group, but its budget has no group" } },
        # mode-specific counts (#486 AC-17, Increment 9: budget checks cover the selected testcase modes): budget.invocations
        # names registered runnerKeys, each with a non-negative count (0: that mode does not run the wait), and replaces times
        @{ Name = 'test-parameter-budget-invocation-unknown'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_W'; value = 1; unit = 's'; budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'zz_none.exe --zz' = 1 } }; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_W': budget invocations name 'zz_none.exe --zz', which is no invocation of the test registry" } },
        @{ Name = 'test-parameter-budget-invocations-with-times'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $rk = [string]@($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $null -ne $_ })[0].runnerKey
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_W'; value = 1; unit = 's'; budget = [pscustomobject]@{ scope = 'run'; times = 2; invocations = [pscustomobject]@{ $rk = 1 } }; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_W': budget invocations replace times" } },
        @{ Name = 'test-parameter-budget-invocation-count-negative'; Expect = @('registry-schema'); Mutate = {
            param($r) $p = @($r.programs | Where-Object { $_.kind -eq 'source' -and $_.role -eq 'program-source' })[0]
            $rk = [string]@($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $null -ne $_ })[0].runnerKey
            $p | Add-Member -NotePropertyName testParameters -NotePropertyValue @([pscustomobject]@{ name = 'ZZ_W'; value = 1; unit = 's'; budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ $rk = -1 } }; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            return "test parameter 'ZZ_W': budget invocations count of '$rk' must be a non-negative integer" } },
        @{ Name = 'build-definition-changed'; Expect = @('build-targets-parity'); Mutate = {
            param($r)   # an effective build parameter of the first build target with include paths changes
            $t = @($r.programs | Where-Object { $_.kind -eq 'executable' } | ForEach-Object { @($_.build.targets) } | Where-Object { $_.properties.PSObject.Properties['Includes'] })[0]
            $t.properties.Includes = "$($t.properties.Includes) -I mutated"; return "build target '$($t.id)'" } },
        # Suite declarations (PR #551 review r4854548256): the baseline suites with their default timeouts and the exact All
        # derivation are protected; an additional valid simple or derived suite is a delta, never a finding.
        @{ Name = 'optional-suite-added'; Expect = @(); Delta = "suite 'OptProbe' added"; Mutate = {
            param($r)   # declare OptProbe (45 s) and schedule the first Unit invocation in it
            $r.suites += [pscustomobject]@{ id = 'OptProbe'; defaultTimeoutSeconds = 45 }
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.suiteMemberships | Where-Object { $_.suiteId -eq 'Unit' -and $_.disposition -eq 'scheduled' }).Count -gt 0 })[0]
            $v.suiteMemberships = @(@($v.suiteMemberships) + [pscustomobject]@{ suiteId = 'OptProbe'; disposition = 'scheduled'; order = 1 }); return 'OptProbe' } },
        @{ Name = 'derived-suite-added'; Expect = @(); Delta = "suite 'OptMix' added"; Mutate = {
            param($r)   # OptProbe as above and OptMix derived from Unit + OptProbe
            $r.suites += [pscustomobject]@{ id = 'OptProbe'; defaultTimeoutSeconds = 45 }
            $r.suites += [pscustomobject]@{ id = 'OptMix'; defaultTimeoutSeconds = 45; derivedFrom = @('Unit', 'OptProbe') }
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.suiteMemberships | Where-Object { $_.suiteId -eq 'Unit' -and $_.disposition -eq 'scheduled' }).Count -gt 0 })[0]
            $v.suiteMemberships = @(@($v.suiteMemberships) + [pscustomobject]@{ suiteId = 'OptProbe'; disposition = 'scheduled'; order = 1 }); return 'OptMix' } },
        @{ Name = 'mandatory-suite-removed'; Expect = @('suite-declarations-parity', 'suite-membership-parity'); Mutate = {
            param($r)   # drop the HardwareIntegration declaration and every membership in it
            $r.suites = @($r.suites | Where-Object { $_.id -ne 'HardwareIntegration' })
            foreach ($v in @($r.programs | ForEach-Object { @($_.invocations) })) { $v.suiteMemberships = @($v.suiteMemberships | Where-Object { $_.suiteId -ne 'HardwareIntegration' }) }
            return 'HardwareIntegration' } },
        @{ Name = 'all-derivation-changed'; Expect = @('suite-declarations-parity'); Mutate = {
            param($r)   # All derives from Integration + Unit (order swapped)
            $a = @($r.suites | Where-Object { $_.id -eq 'All' })[0]; $a.derivedFrom = @(@($a.derivedFrom)[1], @($a.derivedFrom)[0]); return 'All' } },
        @{ Name = 'derived-suite-of-a-derived-suite'; Expect = @('suite-declarations-parity'); Mutate = {
            param($r)   # a new suite derived from the derived All
            $r.suites += [pscustomobject]@{ id = 'OptNested'; defaultTimeoutSeconds = 45; derivedFrom = @('All', 'Unit') }; return 'OptNested' } },
        @{ Name = 'suite-default-timeout-not-positive'; Expect = @('suite-declarations-parity'); Mutate = {
            param($r)   # a new suite with defaultTimeoutSeconds 0
            $r.suites += [pscustomobject]@{ id = 'OptZero'; defaultTimeoutSeconds = 0 }; return 'OptZero' } },
        @{ Name = 'suite-default-timeout-changed'; Expect = @('suite-declarations-parity'); Mutate = {
            param($r)   # the canonical default of Unit changed by one second: a difference from the frozen reference (#486 Increment 6)
            $u = @($r.suites | Where-Object { $_.id -ceq 'Unit' })[0]; $u.defaultTimeoutSeconds = [int]$u.defaultTimeoutSeconds + 1; return 'Unit' } },
        # Per-test policy (#486: registry data, the runner keeps no table): against the policy reference a changed or lost
        # safety class, timeout, classification or informational membership is a finding; an added policy is a delta.
        @{ Name = 'safety-class-changed'; Expect = @('execution-policy-parity'); Mutate = {
            param($r)   # the first ReadOnly invocation becomes Mutating
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $_.executionPolicy -and [string]$_.executionPolicy.safetyClass -ceq 'ReadOnly' })[0]
            $v.executionPolicy.safetyClass = 'Mutating'; return [string]$v.runnerKey } },
        @{ Name = 'fixed-timeout-changed'; Expect = @('execution-policy-parity'); Mutate = {
            param($r)   # the first fixed timeout one second longer
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $_.executionPolicy -and $null -ne $_.executionPolicy.fixedTimeoutSeconds })[0]
            $v.executionPolicy.fixedTimeoutSeconds = [int]$v.executionPolicy.fixedTimeoutSeconds + 1; return [string]$v.runnerKey } },
        @{ Name = 'per-adapter-timeout-lost'; Expect = @('execution-policy-parity'); Mutate = {
            param($r)   # the first per-adapter timeout removed
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $_.executionPolicy -and $null -ne $_.executionPolicy.perAdapterTimeout })[0]
            $v.executionPolicy.perAdapterTimeout = $null; return [string]$v.runnerKey } },
        @{ Name = 'classification-changed'; Expect = @('artifact-classification-parity'); Mutate = {
            param($r)   # the first classified artifact gets another classification text
            $a = @($r.programs | Where-Object { $_.PSObject.Properties['artifact'] -and $_.artifact -and $null -ne $_.artifact.classification } | ForEach-Object { $_.artifact })[0]
            $a.classification = 'Obsolete: mutated'; return [string]$a.id } },
        @{ Name = 'informational-membership-lost'; Expect = @('informational-parity'); Mutate = {
            param($r)   # the first HardwareDependentTests membership removed
            # (selected by set: since #486 Increment 3 other sets - Quick, StaticVerification - precede it in registry order)
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.informationalMemberships | Where-Object { $_.setId -ceq 'HardwareDependentTests' }).Count -gt 0 })[0]
            $v.informationalMemberships = @(); return [string]$v.runnerKey } },
        @{ Name = 'fixed-timeout-added'; Expect = @(); Delta = 'fixed timeout 77 added'; Mutate = {
            param($r)   # an invocation without any timeout policy gets a fixed timeout
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $_.executionPolicy -and $null -eq $_.executionPolicy.fixedTimeoutSeconds -and $null -eq $_.executionPolicy.perAdapterTimeout -and $null -ne $_.executionPolicy.safetyClass })[0]
            $v.executionPolicy.fixedTimeoutSeconds = 77; return [string]$v.runnerKey } },
        # Authorized change (Q 2026-12-10, #486): only the listed transition 1200 -> 1800 of the safety gate test passes,
        # reported as AUTHORIZED; another value or a removed policy of the same entry stays a finding naming the entry.
        @{ Name = 'authorized-timeout-change'; Expect = @(); Authorized = 'ps1:tests/unit/ioctl/test_hil_safety_gate.ps1: fixed timeout 1200 -> 1800'; Mutate = {
            param($r)   # unchanged registry: the approved value 1800 against the fixture's 1200
            return 'ps1:tests/unit/ioctl/test_hil_safety_gate.ps1' } },
        @{ Name = 'authorized-timeout-other-value'; Expect = @('execution-policy-parity'); Mutate = {
            param($r)   # the safety gate test with a value that was not approved
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { [string]$_.runnerKey -ceq 'ps1:tests/unit/ioctl/test_hil_safety_gate.ps1' })[0]
            $v.executionPolicy.fixedTimeoutSeconds = 2000; return [string]$v.runnerKey } },
        @{ Name = 'authorized-timeout-removed'; Expect = @('execution-policy-parity'); Mutate = {
            param($r)   # the safety gate test without its fixed timeout
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { [string]$_.runnerKey -ceq 'ps1:tests/unit/ioctl/test_hil_safety_gate.ps1' })[0]
            $v.executionPolicy.fixedTimeoutSeconds = $null; return [string]$v.runnerKey } },
        # Authorized per-adapter budget (Q 2026-12-16, #486 AC-17): only the listed transition passes, reported as AUTHORIZED;
        # another value of the same entry stays a finding naming the entry.
        @{ Name = 'authorized-per-adapter-change'; Expect = @(); Authorized = "test_tas_activate --metadata-events: per-adapter timeout 'PerOtherAdapterSeconds=35;Seconds=1430' -> 'PerOtherAdapterSeconds=66;Seconds=5940'"; Mutate = {
            param($r)   # the approved budget against the fixture's 1430 s + 35 s
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { [string]$_.runnerKey -ceq 'test_tas_activate --metadata-events' })[0]
            $v.executionPolicy.perAdapterTimeout = [pscustomobject][ordered]@{ Seconds = 5940; PerOtherAdapterSeconds = 66 }; return [string]$v.runnerKey } },
        @{ Name = 'authorized-per-adapter-other-value'; Expect = @('execution-policy-parity'); Mutate = {
            param($r)   # a per-adapter budget that was not approved
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { [string]$_.runnerKey -ceq 'test_tas_activate --metadata-events' })[0]
            $v.executionPolicy.perAdapterTimeout = [pscustomobject][ordered]@{ Seconds = 6000; PerOtherAdapterSeconds = 66 }; return [string]$v.runnerKey } },
        # Issue references (#486 header: part of the per-test policy reference, preservation): a lost historical reference
        # is a finding naming the entry; an added reference (e.g. #442 on test_ci_driver_deploy.ps1) is a delta.
        @{ Name = 'issue-reference-lost'; Expect = @('traceability-parity'); Mutate = {
            param($r)   # the first invocation with issue references loses its first one
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $_.traceability -and @($_.traceability.issueRefs | Where-Object { $null -ne $_ }).Count -gt 0 })[0]
            $v.traceability.issueRefs = @(@($v.traceability.issueRefs) | Select-Object -Skip 1); return [string]$v.runnerKey } },
        @{ Name = 'issue-reference-added'; Expect = @(); Delta = 'issue reference #552 added'; Mutate = {
            param($r)   # an invocation without issue references gets one
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { $_.traceability -and @($_.traceability.issueRefs | Where-Object { $null -ne $_ }).Count -eq 0 })[0]
            $v.traceability.issueRefs = @(552); return [string]$v.runnerKey } }
    )
    $fxBad = @()
    foreach ($f in $fixtures) {
        $copy = (Read-AvbTestRegistry -Path $RegistryPath).Registry   # a fresh model from the shared reader, mutated in memory
        try { $named = & $f.Mutate $copy } catch { $fxBad += "$($f.Name): the mutation cannot be applied: $($_.Exception.Message)"; continue }
        $fr = Invoke-RegistryChecks $copy (Test-AvbTestRegistry $copy)
        $failing = @($fr.Keys | Where-Object { $fr[$_].Count -gt 0 })
        if ((@($failing | Sort-Object) -join ',') -cne (@($f.Expect | Sort-Object) -join ',')) { $fxBad += "$($f.Name): failing [$($failing -join ',')], expected [$($f.Expect -join ',')]" ; continue }
        foreach ($id in $f.Expect) { if (-not @($fr[$id] | Where-Object { $_.Contains($named) })) { $fxBad += "$($f.Name): $id does not name '$named'" } }
        $allDeltas = @(@($script:SuiteDeltas) + @(if (Get-Variable -Name PolicyDeltas -Scope Script -ErrorAction SilentlyContinue) { $script:PolicyDeltas }))
        if ($f.ContainsKey('Delta') -and -not @($allDeltas | Where-Object { $_.Contains($f.Delta) })) { $fxBad += "$($f.Name): no delta '$($f.Delta)' (deltas: $(@($allDeltas | Where-Object { $_ -like 'suite *' -or $_ -like '*added' }) -join '; '))"; continue }
        $allAuthorized = @(if (Get-Variable -Name PolicyAuthorized -Scope Script -ErrorAction SilentlyContinue) { $script:PolicyAuthorized })
        if ($f.ContainsKey('Authorized') -and -not @($allAuthorized | Where-Object { $_.StartsWith($f.Authorized) })) { $fxBad += "$($f.Name): no authorized change '$($f.Authorized)' (authorized: $($allAuthorized -join '; '))"; continue }
        if (-not $f.ContainsKey('Authorized') -and @($allAuthorized | Where-Object { $_.StartsWith("$named`:") }).Count) { $fxBad += "$($f.Name): '$named' reported as an authorized change: $($allAuthorized -join '; ')"; continue }
        Write-Host ("  fixture {0}: {1} -> {2}" -f $f.Name, $named, (@($f.Expect | ForEach-Object { "$_ ($(@($fr[$_])[0]))" }) -join ' | '))
    }
    Write-Check 'fixtures-fail-exactly-their-check' $fxBad
} elseif ($selfCheck) {
    Write-Host '[SKIP] TEST-REGISTRY-JSON-001-fixtures-fail-exactly-their-check (not run: the registry under test already fails)'
}

# ---------------------------------------------------------------------------------------------------------------------
# Source inventory and selectable arguments from the checkout (independent of the registry tables, #486 AC-08/09).  They
# run here, after the registry fixtures (whose gate counts the registry checks only, as before), and in their own fixtures
# below - not in every registry fixture: they do not read the tables those fixtures mutate, and one accounting per
# registry fixture would cost the Unit budget about 10 s.
# ---------------------------------------------------------------------------------------------------------------------
$script:CheckoutFiles = Get-AvbCheckoutTestFiles
# the environment the two test runners provide to every test they start, from their own code (#486 group A)
$script:RunnerEntries = @('tools/test/Run-Tests.ps1', 'tools/test/Run-Tests-CI.ps1')
$script:ReadRepoText = { param($rel) $fp = Join-Path $root ($rel -replace '/', '\'); if (Test-Path -LiteralPath $fp -PathType Leaf) { [System.IO.File]::ReadAllText($fp) } else { $null } }
$script:RunnerEnvInfo = Get-AvbRunnerEnvironment -Entries $script:RunnerEntries -ReadText $script:ReadRepoText
$script:RunnerEnv = $script:RunnerEnvInfo.Names
Write-Host ("  runner environment: {0} (from {1})" -f ((@($script:RunnerEnvInfo.Producers | ForEach-Object { "$($_.Name) $($_.Path):$($_.Line)" }) -join ', '), (@($script:RunnerEnvInfo.Files) -join ', ')))
$mainAccounting = Get-AvbSourceAccounting $R $script:CheckoutFiles
Write-Check 'source-inventory' @($mainAccounting.Inventory)
Write-Check 'program-modes' @($mainAccounting.Modes)
Write-Check 'suite-placement' @($mainAccounting.Placement)
foreach ($d in @($mainAccounting.OfflineExceptions)) { Write-Host "  OFFLINE-EXCEPTION $d" }
foreach ($d in @($mainAccounting.Consumers)) { Write-Host "  CONSUMER $d" }
foreach ($d in @($mainAccounting.Info)) { Write-Host "  NOT-JUDGED $d" }
foreach ($d in @($mainAccounting.OpenTests)) { Write-Host "  OPEN-TEST $d" }

# ---------------------------------------------------------------------------------------------------------------------
# Source accounting fixtures (#486 AC-08/09): a synthetic registry and checkout in which every parser form, reach rule and
# registration is present once and accounted for (no finding).  Each fixture changes the checkout or the registry in
# memory and must fail exactly its own check (source-inventory or program-modes) with a diagnostic naming the source or
# argument it introduced; a fixture with Expect @() must stay free of findings.  Independent of the real registry's state.
# ---------------------------------------------------------------------------------------------------------------------
if ($selfCheck) {
    function New-FxSourceBase {
        $files = [ordered]@{}
        $files['tests/fx/app.c'] = @'
#include <string.h>
#include "fx_cases.h"
#define FX_ID "TC-FX-002"
/* strcmp(argv[i], "--in-a-comment") == 0 is no argument */
int main(int argc, char *argv[])
{
    const char *selected = NULL;
    int i;
    unsigned k;
    for (i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--flag") == 0 || strcmp(argv[i], "-f") == 0) { }
        else if (strcmp(argv[i], "--case") == 0 && i + 1 < argc) { selected = argv[++i]; }
        else if (_stricmp(argv[i], "sub") == 0) { }
        for (k = 0; k < 1; k++) { if (strcmp(argv[i], g_fx_cases[k].arg) == 0) { } }
    }
    if (selected && strcmp(selected, "TC-FX-001") == 0) { }
    if (argc == 3 && strcmp(argv[1], "--id") == 0 && strcmp(argv[2], FX_ID) == 0) { }
    return 0;
}
'@
        $files['tests/fx/fx_cases.h'] = @'
typedef struct {
    const char *arg;
    int mode;
} FX_CASE;
static const FX_CASE g_fx_cases[] = {
    { "--table-a", 1 },
};
'@
        $files['tests/fx/Test-Fx.ps1'] = @'
param([switch]$Deep, [ValidateSet('A', 'B')][string]$Mode, [string]$Free)
. (Join-Path $PSScriptRoot 'lib\fx_lib.ps1')
$data = Get-Content (Join-Path $PSScriptRoot 'data\fx.json') -Raw
'@
        $files['tests/fx/lib/fx_lib.ps1'] = "function Get-Fx { 1 }`n"
        $files['tests/fx/data/fx.json'] = "{}`n"
        $pol = { [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null } }
        $inv = { param([string]$Key, [string[]]$A) [pscustomobject]@{ id = $Key; runnerKey = $Key; arguments = $A; suiteMemberships = @(); executionPolicy = (& $pol); informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } } }
        $reg = [pscustomobject]@{ schemaVersion = 1; suites = @(); programs = @(
            [pscustomobject]@{ id = 'fx_app'; kind = 'executable'; artifact = [pscustomobject]@{ id = 'fx_app'; fileName = 'fx_app.exe'; buildTargetId = 'fx_app' }
                build = [pscustomobject]@{ targets = @([pscustomobject]@{ id = 'fx_app'; properties = [pscustomobject]@{ Name = 'fx_app'; Type = 'cl'; Source = 'tests/fx/app.c'; Includes = '-I include' } }) }
                invocations = @((& $inv 'fx_app.exe' @()), (& $inv 'fx_app.exe --flag' @('--flag')), (& $inv 'fx_app.exe --case TC-FX-001' @('--case', 'TC-FX-001')),
                                (& $inv 'fx_app.exe sub' @('sub')), (& $inv 'fx_app.exe --id TC-FX-002' @('--id', 'TC-FX-002')), (& $inv 'fx_app.exe --table-a' @('--table-a'))) },
            [pscustomobject]@{ id = 'tests/fx/Test-Fx.ps1'; kind = 'script'; script = 'tests/fx/Test-Fx.ps1'
                invocations = @((& $inv 'ps1:tests/fx/Test-Fx.ps1' @()), (& $inv 'ps1:tests/fx/Test-Fx.ps1 -Deep' @('-Deep')), (& $inv 'ps1:tests/fx/Test-Fx.ps1 -Mode A' @('-Mode', 'A')), (& $inv 'ps1:tests/fx/Test-Fx.ps1 -Mode B' @('-Mode', 'B'))) }) }
        return @{ R = $reg; F = $files }
    }
    # tests/fx/Test-FxSel.ps1: hands -Case to Run-Tests-Elevated as '<selector> $Case' of fx_app.exe; registered without
    # arguments and with -Case <v> for each of $Variants
    $fxSel = { param($r, $f, [string]$Default, [string]$Selector, [string[]]$Variants)
        $f['tests/fx/Test-FxSel.ps1'] = "param([ValidatePattern('^TC-FX-\d{3}$')][string]`$Case = '$Default')`n`$runner = Join-Path `$root 'tools\test\Run-Tests-Elevated.ps1'`n& `$runner -TestName 'fx_app.exe' -TestArgs `"$Selector `$Case`"`nexit `$LASTEXITCODE`n"
        $mk = { param([string]$Key, [string[]]$A) [pscustomobject]@{ id = $Key; runnerKey = $Key; arguments = $A; suiteMemberships = @(); executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @(486) } } }
        $r.programs += [pscustomobject]@{ id = 'tests/fx/Test-FxSel.ps1'; kind = 'script'; script = 'tests/fx/Test-FxSel.ps1'
            invocations = @(@(& $mk 'ps1:tests/fx/Test-FxSel.ps1' @()) + @(foreach ($v in $Variants) { & $mk "ps1:tests/fx/Test-FxSel.ps1 -Case $v" @('-Case', $v) })) }
    }
    function Edit-FxText($F, [string]$Path, [string]$Old, [string]$New) { if (-not $F[$Path].Contains($Old)) { throw "fixture text '$Old' not in $Path" }; $F[$Path] = $F[$Path].Replace($Old, $New) }
    # operator inputs (#486 AC-16/17 group C): a program-source record of a source file, and one declared input
    $srcRec = { param([string]$Path, $Inputs, [string]$Id = $Path) [pscustomobject]@{ id = $Id; kind = 'source'; path = $Path; role = 'program-source'; consumer = $null; reason = 'fixture: the inputs of a program source'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @(); operatorInputs = @($Inputs) } }
    $opIn = { param([string]$In, [string]$Cls = 'OperatorInput') [pscustomobject]@{ input = $In; class = $Cls; reason = 'fixture: operator input'; traceability = [pscustomobject]@{ issueRefs = @() } } }
    # a second executable built from the same source as fx_app, with fx_app's invocations under its own key
    $fxTwin = { param($r) $t = (ConvertTo-Json -InputObject $r.programs[0] -Depth 20 | ConvertFrom-Json); $t.id = 'fx_app2'; $t.artifact.id = 'fx_app2'; $t.artifact.fileName = 'fx_app2.exe'; $t.artifact.buildTargetId = 'fx_app2'
        $t.build.targets[0].id = 'fx_app2'; $t.build.targets[0].properties.Name = 'fx_app2'
        foreach ($v in @($t.invocations)) { $v.id = ([string]$v.id).Replace('fx_app.exe', 'fx_app2.exe'); $v.runnerKey = ([string]$v.runnerKey).Replace('fx_app.exe', 'fx_app2.exe') }
        $r.programs += $t }
    $sfx = @(
        @{ Name = 'base'; Expect = @(); Mutate = { param($r, $f) 'base' } },
        @{ Name = 'c-source-with-main-unregistered'; Expect = @('source-inventory'); Mutate = { param($r, $f)   # the .c probe that passed at 3f35b02
            $f['tests/fx/zz_probe/test_zz_unregistered.c'] = "int main(int argc, char *argv[]) { (void)argc; (void)argv; return 0; }`n"; 'tests/fx/zz_probe/test_zz_unregistered.c' } },
        @{ Name = 'c-source-without-main-unreached'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/zz_helper.c'] = "int zz(void) { return 0; }`n"; 'tests/fx/zz_helper.c: C/C++ source without main()' } },
        @{ Name = 'header-not-included'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/zz.h'] = "#define ZZ 1`n"; 'tests/fx/zz.h: header' } },
        @{ Name = 'header-included'; Expect = @(); Mutate = { param($r, $f) $f['tests/fx/zz.h'] = "#define ZZ 1`n"; Edit-FxText $f 'tests/fx/app.c' '#include "fx_cases.h"' "#include `"fx_cases.h`"`n#include `"zz.h`""; 'zz.h' } },
        @{ Name = 'header-named-only-in-a-comment'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/zz.h'] = "#define ZZ 1`n"; Edit-FxText $f 'tests/fx/app.c' '#include "fx_cases.h"' "#include `"fx_cases.h`"`n/* #include `"zz.h`" */"; 'tests/fx/zz.h' } },
        @{ Name = 'script-unregistered'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/Test-Zz.ps1'] = "'zz'`n"; 'tests/fx/Test-Zz.ps1: script' } },
        @{ Name = 'script-started-by-a-registered-script'; Expect = @('source-inventory'); Mutate = { param($r, $f)   # a started test script is a program of its own
            $f['tests/fx/Test-Zz.ps1'] = "'zz'`n"; $f['tests/fx/Test-Fx.ps1'] += "`n& (Join-Path `$PSScriptRoot 'Test-Zz.ps1')`n"; 'tests/fx/Test-Zz.ps1' } },
        @{ Name = 'script-dot-sourced'; Expect = @(); Mutate = { param($r, $f) $f['tests/fx/lib/zz_lib.ps1'] = "function Get-Zz { 1 }`n"; $f['tests/fx/Test-Fx.ps1'] += "`n. (Join-Path `$PSScriptRoot 'lib\zz_lib.ps1')`n"; 'zz_lib.ps1' } },
        @{ Name = 'other-file-unnamed'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/data/zz.txt'] = "zz`n"; 'tests/fx/data/zz.txt: other file' } },
        @{ Name = 'other-file-named'; Expect = @(); Mutate = { param($r, $f) $f['tests/fx/data/zz.txt'] = "zz`n"; $f['tests/fx/Test-Fx.ps1'] += "`n`$zz = Join-Path `$PSScriptRoot 'data\zz.txt'`n"; 'zz.txt' } },
        @{ Name = 'makefile-unreferenced'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/zz.mak'] = "SOURCES = app.c`n"; 'tests/fx/zz.mak: makefile' } },
        @{ Name = 'build-input-missing'; Expect = @('source-inventory'); Mutate = { param($r, $f) $r.programs[0].build.targets[0].properties.Source = 'tests/fx/zz_missing.c'; "program 'fx_app' build target 'fx_app': Source 'tests/fx/zz_missing.c' does not exist" } },
        # a newly introduced, directly selectable argument in each parser form; none is in any runner snapshot
        @{ Name = 'new-option'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-new") == 0) { }'; "program 'fx_app': mode '--zz-new'" } },
        # a free value (count, duration, address) is an open AC-16/17 parameter, listed and not judged (#486 E2)
        @{ Name = 'new-option-taking-a-value'; Expect = @(); Info = "parameter '--zz-count'"; Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-count") == 0 && i + 1 < argc) { i++; }'; '--zz-count' } },
        # a parameter that takes a value is accounted for when a registered invocation of the same program gives it with a
        # value (#486 AC-16/17 class 1a, Q 2026-12-15): the argument exactly as the program compares it (case and prefix rule of
        # its comparison), followed by the value; a numeric conversion of that value in the parameter's branch must convert the
        # registered value completely.  An unregistered parameter stays a visible open AC-16/17 parameter.
        # an environment variable the program reads is accounted for when the runner provides it to the started test (#486
        # AC-16/17 group A, Q 2026-12-15): the name read (a literal, or a #define'd literal) is assigned on the runner's own
        # load path (runner-environment-derivation); every other variable stays an open AC-16/17 parameter
        @{ Name = 'env-read-provided-by-runner'; Expect = @(); RunnerEnv = @('ZZ_RUN'); NoInfo = @('"ZZ_RUN"'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_RUN`")) { }`n    return 0;"; 'ZZ_RUN' } },
        @{ Name = 'env-read-through-define-provided'; Expect = @(); RunnerEnv = @('ZZ_RUN'); NoInfo = @('ZZ_ENV'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(ZZ_ENV)) { }`n    return 0;"; Edit-FxText $f 'tests/fx/app.c' '#define FX_ID "TC-FX-002"' "#define FX_ID `"TC-FX-002`"`n#define ZZ_ENV `"ZZ_RUN`""; 'ZZ_ENV' } },
        @{ Name = 'env-read-not-provided'; Expect = @(); RunnerEnv = @('ZZ_OTHER'); Info = @('environment variable "ZZ_RUN"'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_RUN`")) { }`n    return 0;"; 'ZZ_RUN' } },
        @{ Name = 'option-value-registered'; Expect = @(); NoInfo = @("'--zz-count'", 'atoi(argv[++i])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-count") == 0 && i + 1 < argc) { k = atoi(argv[++i]); }'
            $r.programs[0].invocations += [pscustomobject]@{ id = 'fx_app.exe --zz-count 5'; runnerKey = 'fx_app.exe --zz-count 5'; arguments = @('--zz-count', '5'); suiteMemberships = @(); executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }; '--zz-count' } },
        @{ Name = 'option-value-unregistered'; Expect = @(); Info = @("parameter '--zz-count'", 'positional value atoi(argv[++i])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-count") == 0 && i + 1 < argc) { k = atoi(argv[++i]); }'; '--zz-count' } },
        @{ Name = 'option-value-other-case'; Expect = @(); Info = @("parameter '--zz-count'", 'positional value atoi(argv[++i])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-count") == 0 && i + 1 < argc) { k = atoi(argv[++i]); }'
            $r.programs[0].invocations += [pscustomobject]@{ id = 'fx_app.exe --ZZ-COUNT 5'; runnerKey = 'fx_app.exe --ZZ-COUNT 5'; arguments = @('--ZZ-COUNT', '5'); suiteMemberships = @(); executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }; '--zz-count' } },
        @{ Name = 'option-value-not-convertible'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-count") == 0 && i + 1 < argc) { k = atoi(argv[++i]); }'
            $r.programs[0].invocations += [pscustomobject]@{ id = 'fx_app.exe --zz-count five'; runnerKey = 'fx_app.exe --zz-count five'; arguments = @('--zz-count', 'five'); suiteMemberships = @(); executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }; "'five'" } },
        @{ Name = 'positional-value-registered'; Expect = @(); NoInfo = @("'--zz-period'", 'strtoul(argv[2])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 3 && strcmp(argv[1], `"--zz-period`") == 0) { k = strtoul(argv[2], NULL, 10); }`n    return 0;"
            $r.programs[0].invocations += [pscustomobject]@{ id = 'fx_app.exe --zz-period 200'; runnerKey = 'fx_app.exe --zz-period 200'; arguments = @('--zz-period', '200'); suiteMemberships = @(); executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }; '--zz-period' } },
        @{ Name = 'positional-value-without-value'; Expect = @(); Info = @("parameter '--zz-period'", 'positional value strtoul(argv[2])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 3 && strcmp(argv[1], `"--zz-period`") == 0) { k = strtoul(argv[2], NULL, 10); }`n    return 0;"
            $r.programs[0].invocations += [pscustomobject]@{ id = 'fx_app.exe --zz-period'; runnerKey = 'fx_app.exe --zz-period'; arguments = @('--zz-period'); suiteMemberships = @(); executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }; '--zz-period' } },
        # the command-line help is no test variant (#486 E5): the negative probe of the mode rule
        @{ Name = 'help-option'; Expect = @(); Info = "'--help', '-h', '/?'"; Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "/?") == 0) { return 0; }'; '--help' } },
        # a help word conceals no other alternative of its comparison and no other row of its case table (#486 E5, Q
        # 2026-12-14: help recognition must not hide a genuine test mode)
        @{ Name = 'help-word-beside-a-mode'; Expect = @('program-modes'); Info = "'--help'"; Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-run") == 0 || strcmp(argv[i], "--help") == 0) { }'; "program 'fx_app': mode '--zz-run'" } },
        @{ Name = 'help-row-in-a-case-table'; Expect = @('program-modes'); Info = "'help'"; Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/fx_cases.h' '    { "--table-a", 1 },' "    { `"--table-a`", 1 },`n    { `"help`", 0 },`n    { `"--table-zz`", 2 },"; "program 'fx_app': mode '--table-zz'" } },
        # a help word is matched with the case sensitivity of its comparison: strcmp with "-H" is no -h
        @{ Name = 'help-word-other-case'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "-H") == 0) { }'; "program 'fx_app': mode '-H'" } },
        # a branch also taken without arguments (argc < 2 || "all") is started by the registered call without arguments (#486 E4)
        @{ Name = 'default-branch'; Expect = @(); Info = "mode 'zz-all'"; Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc < 2 || strcmp(argv[1], `"zz-all`") == 0) { }`n    return 0;"; 'zz-all' } },
        @{ Name = 'default-branch-without-call-without-arguments'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc < 2 || strcmp(argv[1], `"zz-all`") == 0) { }`n    return 0;"
            $r.programs[0].invocations = @($r.programs[0].invocations | Select-Object -Skip 1); "program 'fx_app': mode 'zz-all'" } },
        # #486 E3 (Q 2026-12-14, blanket exemption rejected): the Diagnostic classification accounts for no argument; a mode
        # added to a diagnostic program is a finding until an invocation or a diagnosticOptions record of the registry names it
        @{ Name = 'diagnostic-program-option'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-diag") == 0) { }'
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force; $r.programs[0].invocations = @(); "program 'fx_app': mode '--zz-diag' (tests/fx/app.c:" } },
        @{ Name = 'new-diagnostic-program-option'; Expect = @('program-modes'); Mutate = { param($r, $f)   # a new program classified Diagnostic is no way around AC-08
            $f['tests/fx/diag.c'] = "#include <string.h>`nint main(int argc, char *argv[]) { if (argc == 2 && strcmp(argv[1], `"--zz-new-mode`") == 0) { return 1; } return 0; }`n"
            $r.programs += [pscustomobject]@{ id = 'fx_diag'; kind = 'executable'; artifact = [pscustomobject]@{ id = 'fx_diag'; fileName = 'fx_diag.exe'; buildTargetId = 'fx_diag'; classification = 'Diagnostic: fixture' }
                build = [pscustomobject]@{ targets = @([pscustomobject]@{ id = 'fx_diag'; properties = [pscustomobject]@{ Name = 'fx_diag'; Type = 'cl'; Source = 'tests/fx/diag.c'; Includes = '-I include' } }) }; invocations = @() }
            "program 'fx_diag': mode '--zz-new-mode' (tests/fx/diag.c:" } },
        @{ Name = 'diagnostic-option-recorded'; Expect = @(); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-diag") == 0) { }'
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force
            $r.programs[0] | Add-Member -NotePropertyName diagnosticOptions -NotePropertyValue @([pscustomobject]@{ argument = '--zz-diag'; usage = 'fx_app --zz-diag'; reason = 'fixture: prints'; traceability = [pscustomobject]@{ issueRefs = @() } }); 'no finding' } },
        # a parameter of a program classified Diagnostic is accounted for by its diagnosticOptions record (#486 AC-16/17 group
        # B, Q 2026-12-15): the record's argument names the parameter, and its usage shows one <placeholder> after it for each
        # value position the parameter's branch reads (at least one); missing values in the usage are a finding, an
        # unrecorded parameter stays open, a record naming nothing stays a stale record (diagnostic-option-record-names-nothing)
        @{ Name = 'diagnostic-parameter-recorded'; Expect = @(); NoInfo = @("'--zz-win'", 'strtoul(argv[2])', 'strtoul(argv[3])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 4 && strcmp(argv[1], `"--zz-win`") == 0) { k = strtoul(argv[2], NULL, 10); k = strtoul(argv[3], NULL, 10); }`n    return 0;"
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force
            $r.programs[0] | Add-Member -NotePropertyName diagnosticOptions -NotePropertyValue @([pscustomobject]@{ argument = '--zz-win'; usage = 'fx_app --zz-win <startMs> <endMs>'; reason = 'fixture: diagnostic parameter'; traceability = [pscustomobject]@{ issueRefs = @() } }); '--zz-win' } },
        @{ Name = 'diagnostic-parameter-not-recorded'; Expect = @(); Info = @("parameter '--zz-win'", 'positional value strtoul(argv[2])', 'positional value strtoul(argv[3])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 4 && strcmp(argv[1], `"--zz-win`") == 0) { k = strtoul(argv[2], NULL, 10); k = strtoul(argv[3], NULL, 10); }`n    return 0;"
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force; '--zz-win' } },
        @{ Name = 'diagnostic-parameter-usage-misses-a-value'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 4 && strcmp(argv[1], `"--zz-win`") == 0) { k = strtoul(argv[2], NULL, 10); k = strtoul(argv[3], NULL, 10); }`n    return 0;"
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force
            $r.programs[0] | Add-Member -NotePropertyName diagnosticOptions -NotePropertyValue @([pscustomobject]@{ argument = '--zz-win'; usage = 'fx_app --zz-win <startMs>'; reason = 'fixture: diagnostic parameter'; traceability = [pscustomobject]@{ issueRefs = @() } }); "diagnostic option '--zz-win' takes 2 value(s)" } },
        @{ Name = 'diagnostic-option-record-names-nothing'; Expect = @('program-modes'); Mutate = { param($r, $f)
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force
            $r.programs[0] | Add-Member -NotePropertyName diagnosticOptions -NotePropertyValue @([pscustomobject]@{ argument = '--zz-gone'; usage = 'fx_app --zz-gone'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            "program 'fx_app': diagnostic option '--zz-gone' is selected by no comparison in the program's source" } },
        @{ Name = 'diagnostic-option-also-an-invocation'; Expect = @('program-modes'); Mutate = { param($r, $f)
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force
            $r.programs[0] | Add-Member -NotePropertyName diagnosticOptions -NotePropertyValue @([pscustomobject]@{ argument = '--flag'; usage = 'fx_app --flag'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } })
            "program 'fx_app': diagnostic option '--flag' is also an argument of a registered invocation" } },
        @{ Name = 'diagnostic-classification-with-invocations'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' 'else if (_stricmp(argv[i], "sub") == 0) { }' 'else if (_stricmp(argv[i], "sub") == 0) { } else if (strcmp(argv[i], "--zz-diag") == 0) { }'
            $r.programs[0].artifact | Add-Member -NotePropertyName classification -NotePropertyValue 'Diagnostic: fixture' -Force; "program 'fx_app': mode '--zz-diag'" } },
        @{ Name = 'new-subcommand'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 2 && _stricmp(argv[1], `"zz-sub`") == 0) { }`n    return 0;"; "program 'fx_app': mode 'zz-sub'" } },
        @{ Name = 'new-selector-value'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (selected && strncmp(selected, `"TC-FX-ZZ`", 8) == 0) { }`n    return 0;"; "program 'fx_app': selector value 'TC-FX-ZZ'" } },
        @{ Name = 'new-constant'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 3 && strcmp(argv[1], `"--id`") == 0 && strcmp(argv[2], FX_ZZ) == 0) { }`n    return 0;"
            Edit-FxText $f 'tests/fx/app.c' '#define FX_ID "TC-FX-002"' "#define FX_ID `"TC-FX-002`"`r`n#define FX_ZZ `"TC-FX-ZZC`""; "program 'fx_app': mode 'TC-FX-ZZC'" } },
        @{ Name = 'new-case-table-row'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/fx_cases.h' '    { "--table-a", 1 },' "    { `"--table-a`", 1 },`n    { `"--table-zz`", 2 },"; "program 'fx_app': mode '--table-zz'" } },
        @{ Name = 'new-script-switch'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/Test-Fx.ps1' 'param([switch]$Deep,' 'param([switch]$Deep, [switch]$ZzNew,'; $f['tests/fx/Test-Fx.ps1'] += "`nif (`$ZzNew) { exit 3 }`n"; "switch '-ZzNew'" } },
        @{ Name = 'script-output-switch'; Expect = @(); Info = 'switch -ZzLoud only selects output'; Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/Test-Fx.ps1' 'param([switch]$Deep,' 'param([switch]$Deep, [switch]$ZzLoud,'; $f['tests/fx/Test-Fx.ps1'] += "`nif (`$ZzLoud -and `$data) { Write-Host `$data } else { Write-Verbose 'quiet' }`n"; '-ZzLoud' } },
        @{ Name = 'script-switch-unused'; Expect = @(); Info = 'switch -ZzIdle is read nowhere'; Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/Test-Fx.ps1' 'param([switch]$Deep,' 'param([switch]$Deep, [switch]$ZzIdle,'; '-ZzIdle' } },
        @{ Name = 'script-compared-value'; Expect = @('program-modes'); Mutate = { param($r, $f) $f['tests/fx/Test-Fx.ps1'] += "`nif (`$Free -eq 'TC-ZZ-001') { exit 4 }`n"; "value of -Free '-Free TC-ZZ-001'" } },
        @{ Name = 'script-compared-default-value'; Expect = @(); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/Test-Fx.ps1' '[string]$Free)' "[string]`$Free = 'All')"; $f['tests/fx/Test-Fx.ps1'] += "`nif (`$Free -eq 'All') { exit 4 }`n"; 'All' } },
        # files without a program of their own (#486 E1)
        @{ Name = 'supporting-file'; Expect = @(); Mutate = { param($r, $f) $f['tests/fx/zz.mak'] = "SOURCES = app.c`n"; $r.programs[0] | Add-Member -NotePropertyName supportingFiles -NotePropertyValue @([pscustomobject]@{ path = 'tests/fx/zz.mak'; reason = 'fixture' }); 'zz.mak' } },
        @{ Name = 'supporting-file-names-nothing-of-its-program'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/zz.mak'] = "SOURCES = other.c`n"; $r.programs[0] | Add-Member -NotePropertyName supportingFiles -NotePropertyValue @([pscustomobject]@{ path = 'tests/fx/zz.mak'; reason = 'fixture' }); "supporting file 'tests/fx/zz.mak' names none" } },
        @{ Name = 'supporting-file-already-reached'; Expect = @('source-inventory'); Mutate = { param($r, $f) $r.programs[0] | Add-Member -NotePropertyName supportingFiles -NotePropertyValue @([pscustomobject]@{ path = 'tests/fx/fx_cases.h'; reason = 'fixture' }); "supporting file 'tests/fx/fx_cases.h' is already reached" } },
        @{ Name = 'source-documentation'; Expect = @(); Mutate = { param($r, $f) $f['tests/fx/README.md'] = "fx`n"; $r.programs += [pscustomobject]@{ id = 'tests/fx/README.md'; kind = 'source'; path = 'tests/fx/README.md'; role = 'documentation'; consumer = $null; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @() }; 'README.md' } },
        @{ Name = 'source-path-missing'; Expect = @('source-inventory'); Mutate = { param($r, $f) $r.programs += [pscustomobject]@{ id = 'zz-gone'; kind = 'source'; path = 'tests/fx/zz_gone.c'; role = 'historical'; consumer = $null; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @() }; "source 'zz-gone': path 'tests/fx/zz_gone.c'" } },
        @{ Name = 'source-consumer-item-missing'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/zz_km.c'] = "void zz(void) {}`n"; $r.programs += [pscustomobject]@{ id = 'tests/fx/zz_km.c'; kind = 'source'; path = 'tests/fx/zz_km.c'; role = 'build-input'; consumer = [pscustomobject]@{ path = 'IntelAvbFilter.vcxproj'; relation = 'ClCompile' }; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @() }; 'has no <ClCompile Include="tests\fx\zz_km.c"> item' } },
        @{ Name = 'source-already-reached'; Expect = @('source-inventory'); Mutate = { param($r, $f) $r.programs += [pscustomobject]@{ id = 'tests/fx/fx_cases.h'; kind = 'source'; path = 'tests/fx/fx_cases.h'; role = 'historical'; consumer = $null; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @() }; "source 'tests/fx/fx_cases.h': 'tests/fx/fx_cases.h' is already reached" } },
        @{ Name = 'source-test-without-runner-path'; Expect = @(); OpenTest = 'tests/fx/test_zz.py'; Mutate = { param($r, $f) $f['tests/fx/test_zz.py'] = "def test_zz(): pass`n"; $r.programs += [pscustomobject]@{ id = 'tests/fx/test_zz.py'; kind = 'source'; path = 'tests/fx/test_zz.py'; role = 'test'; consumer = $null; reason = 'fixture: no runner path'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @() }; 'test_zz.py' } },
        @{ Name = 'new-script-set-value'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/Test-Fx.ps1' "ValidateSet('A', 'B')" "ValidateSet('A', 'B', 'Zz')"; "value of -Mode '-Mode Zz'" } },
        @{ Name = 'comparison-form-not-recognized'; Expect = @('program-modes'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (strcmp(argv[1], zz_name()) == 0) { }`n    return 0;"; "comparison of an argument with 'zz_name()' not recognized" } },
        @{ Name = 'registered-variant-removed'; Expect = @('program-modes'); Mutate = { param($r, $f) $r.programs[0].invocations = @($r.programs[0].invocations | Where-Object { $_.runnerKey -ne 'fx_app.exe --case TC-FX-001' }); "selector value 'TC-FX-001'" } },
        @{ Name = 'alternative-registers-the-argument'; Expect = @(); Mutate = { param($r, $f) $r.programs[0].invocations[1].arguments = @('-f'); '-f' } },
        @{ Name = 'main-without-command-line'; Expect = @(); Mutate = { param($r, $f)   # the case table's comparison in a helper is no command line of a main(void)
            Edit-FxText $f 'tests/fx/app.c' 'int main(int argc, char *argv[])' "static int zz_helper(int argc, char *argv[]) { return argc > 1 && strcmp(argv[1], `"--zz-helper`") == 0; }`nint main(void)"
            Edit-FxText $f 'tests/fx/app.c' '    const char *selected = NULL;' "    int argc = 0; char *argv[1] = { 0 };`n    const char *selected = NULL;"; '--zz-helper' } },
        # Suite placement (#486 comment 7349333655): the device use is read from the sources, the hardware need from the
        # safety class; Unit/Integration refuse a hardware test, and a hardware test needs a hardware suite.
        @{ Name = 'device-open-in-unit'; Expect = @('suite-placement'); Mutate = { param($r, $f)
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 })
            Edit-FxText $f 'tests/fx/app.c' '    return 0;' ('    { HANDLE h = CreateFileA("\\\\.\\IntelAvbFilter", 0, 0, 0, 3, 0, 0); (void)h; }' + "`n    return 0;"); "invocation 'fx_app.exe' opens the device (tests/fx/app.c:" } },
        @{ Name = 'device-open-in-integration'; Expect = @('suite-placement'); Mutate = { param($r, $f)
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Integration'; disposition = 'scheduled'; order = 1 }, [pscustomobject]@{ suiteId = 'HardwareUnit'; disposition = 'scheduled'; order = 1 })
            Edit-FxText $f 'tests/fx/app.c' '    return 0;' ('    { HANDLE h = CreateFileW(L"\\\\.\\IntelAvbFilter", 0, 0, 0, 3, 0, 0); (void)h; }' + "`n    return 0;"); 'but is a member of Integration' } },
        @{ Name = 'device-helper-called-from-header'; Expect = @('suite-placement'); Mutate = { param($r, $f)
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 })
            $f['tests/fx/fx_cases.h'] += "`n" + '#define ZZ_DEV "\\\\.\\IntelAvbFilter"' + "`nstatic int zz_open_dev(void)`n{`n    return CreateFileA(ZZ_DEV, 0, 0, 0, 3, 0, 0) != 0;`n}`nstatic int zz_open(void) { return zz_open_dev(); }`n"
            Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    (void)zz_open();`n    return 0;"; 'calls zz_open() (tests/fx/fx_cases.h:' } },
        @{ Name = 'device-helper-never-called'; Expect = @(); Mutate = { param($r, $f)   # an included helper the program never calls (test_i210_device_ops)
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 })
            $f['tests/fx/fx_cases.h'] += "`n" + '#define ZZ_DEV "\\\\.\\IntelAvbFilter"' + "`nstatic int zz_open(void)`n{`n    return CreateFileA(ZZ_DEV, 0, 0, 0, 3, 0, 0) != 0;`n}`n"; 'zz_open' } },
        @{ Name = 'deviceiocontrol-on-another-device'; Expect = @(); Mutate = { param($r, $f)   # DeviceIoControl alone is no device use (test_verdict_contract: \\.\NUL)
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 })
            Edit-FxText $f 'tests/fx/app.c' '    return 0;' ('    { DWORD n; HANDLE h = CreateFileW(L"\\\\.\\NUL", 0, 0, 0, 3, 0, 0); DeviceIoControl(h, 0, 0, 0, 0, 0, &n, 0); } /* not \\.\IntelAvbFilter */' + "`n    return 0;"); 'NUL' } },
        @{ Name = 'device-path-only-in-a-comment'; Expect = @(); Mutate = { param($r, $f)
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 })
            Edit-FxText $f 'tests/fx/app.c' '    return 0;' ('    /* CreateFileA("\\\\.\\IntelAvbFilter", ...) is never called here */' + "`n    return 0;"); 'comment' } },
        @{ Name = 'classified-without-hardware-suite'; Expect = @('suite-placement'); Mutate = { param($r, $f)   # a Quick-only Unsafe script (DebugLevel before #486 Inc 4)
            $r.programs[1].invocations[0].executionPolicy.safetyClass = 'Unsafe'; "invocation 'ps1:tests/fx/Test-Fx.ps1' is a hardware test (safety class Unsafe) without a membership in HardwareUnit, HardwareIntegration, HardwareManualExecution" } },
        @{ Name = 'classified-in-manual-suite'; Expect = @(); Mutate = { param($r, $f)
            $r.programs[1].invocations[0].executionPolicy.safetyClass = 'Unsafe'
            $r.programs[1].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'HardwareManualExecution'; disposition = 'scheduled'; order = 1 }); 'HardwareManualExecution' } },
        @{ Name = 'classified-script-in-unit'; Expect = @('suite-placement'); Mutate = { param($r, $f)
            $r.programs[1].invocations[0].executionPolicy.safetyClass = 'ReadOnly'
            $r.programs[1].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 }, [pscustomobject]@{ suiteId = 'HardwareUnit'; disposition = 'scheduled'; order = 1 })
            "invocation 'ps1:tests/fx/Test-Fx.ps1' (safety class ReadOnly) is a member of Unit: a classified script" } },
        @{ Name = 'offline-exception-proven-by-source'; Expect = @(); OfflineException = 'fx_app.exe: member of Unit with safety class ReadOnly'; Mutate = { param($r, $f)   # test_ioctl_abi
            $r.programs[0].invocations[0].executionPolicy.safetyClass = 'ReadOnly'
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 }, [pscustomobject]@{ suiteId = 'HardwareUnit'; disposition = 'scheduled'; order = 1 }); 'fx_app.exe' } },
        @{ Name = 'offline-exception-without-source'; Expect = @('source-inventory', 'suite-placement'); Mutate = { param($r, $f)
            $r.programs[0].invocations[0].executionPolicy.safetyClass = 'ReadOnly'
            $r.programs[0].invocations[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 1 }, [pscustomobject]@{ suiteId = 'HardwareUnit'; disposition = 'scheduled'; order = 1 })
            $r.programs[0].build.targets[0].properties.Source = 'tests/fx/zz_missing.c'; 'fx_app' } },
        # a script parameter handed to a test runner as a case selector of a registered program (#486 Inc 4, Q 2026-12-15:
        # SelectedCase is a testcase selection, derived from the canonical testcase model - the delegated program's
        # registered '--case <case>' invocations; the default value is the call without arguments)
        @{ Name = 'delegated-selector-variant-missing'; Expect = @('program-modes'); Mutate = { param($r, $f) & $fxSel $r $f 'TC-FX-009' '--case' @(); "-Case TC-FX-001" } },
        @{ Name = 'delegated-selector-variants-registered'; Expect = @(); Mutate = { param($r, $f) & $fxSel $r $f 'TC-FX-009' '--case' @('TC-FX-001'); 'Test-FxSel' } },
        @{ Name = 'delegated-selector-case-not-in-model'; Expect = @('program-modes'); Mutate = { param($r, $f) & $fxSel $r $f 'TC-FX-009' '--case' @('TC-FX-001', 'TC-FX-002'); "'TC-FX-002'" } },
        @{ Name = 'delegated-selector-default-duplicated'; Expect = @('program-modes'); Mutate = { param($r, $f) & $fxSel $r $f 'TC-FX-001' '--case' @('TC-FX-001'); "duplicates the call without arguments" } },
        @{ Name = 'delegated-selector-unresolved'; Expect = @('program-modes'); Mutate = { param($r, $f) & $fxSel $r $f 'TC-FX-009' '--zz' @(); "unresolved selector" } },
        # Operator inputs (#486 AC-16/17 group C, Q 2026-12-15: "stable source-based ownership ... Register shared input
        # definitions exactly once ... Reject duplicate, stale and inconsistent declarations"): an input a source reads is
        # declared once, in the record of that source file - the script's own record, or a program-source record of a C/C++
        # source - and accounts for that input in every program that builds the source; no value is registered.
        @{ Name = 'operator-input-env-declared'; Expect = @(); NoInfo = @('"ZZ_LAB"'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_LAB`")) { }`n    return 0;"
            $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn 'env:ZZ_LAB' 'LabEquipment')); 'ZZ_LAB' } },
        @{ Name = 'operator-input-env-not-declared'; Expect = @(); Info = @('environment variable "ZZ_LAB"'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_LAB`")) { }`n    return 0;"; 'ZZ_LAB' } },
        @{ Name = 'operator-input-parameter-declared'; Expect = @(); NoInfo = @("'--zz-win'", 'strtoul(argv[2])', 'strtoul(argv[3])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (argc == 4 && strcmp(argv[1], `"--zz-win`") == 0) { k = strtoul(argv[2], NULL, 10); k = strtoul(argv[3], NULL, 10); }`n    return 0;"
            $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn '--zz-win' 'HardwareRegisterInput')); '--zz-win' } },
        @{ Name = 'operator-input-positional-declared'; Expect = @(); NoInfo = @('atoi(argv[1])'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    k = atoi(argv[1]);`n    return 0;"
            $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn 'argv[1]')); 'argv[1]' } },
        @{ Name = 'operator-input-script-parameter-declared'; Expect = @(); NoInfo = @('-Free takes a free value'); Mutate = { param($r, $f)
            $s = @($r.programs | Where-Object { $_.id -eq 'tests/fx/Test-Fx.ps1' })[0]; $s | Add-Member -NotePropertyName operatorInputs -NotePropertyValue @(& $opIn '-Free'); '-Free' } },
        @{ Name = 'operator-input-shared-source-declared-once'; Expect = @(); NoInfo = @('"ZZ_LAB"'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_LAB`")) { }`n    return 0;"
            & $fxTwin $r; $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn 'env:ZZ_LAB' 'LabEquipment')); 'ZZ_LAB' } },
        @{ Name = 'operator-input-source-recorded-twice'; Expect = @('source-inventory'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_LAB`")) { if (getenv(`"ZZ_LAB2`")) { } }`n    return 0;"
            $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn 'env:ZZ_LAB' 'LabEquipment')); $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn 'env:ZZ_LAB2' 'LabEquipment') 'zz-second-record'); "'tests/fx/app.c' has a second program-source record" } },
        @{ Name = 'operator-input-stale'; Expect = @('program-modes'); Mutate = { param($r, $f) $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn 'env:ZZ_NONE' 'LabEquipment')); "operator input 'env:ZZ_NONE'" } },
        @{ Name = 'operator-input-declared-in-another-source'; Expect = @('program-modes'); Info = @('environment variable "ZZ_LAB"'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_LAB`")) { }`n    return 0;"
            $r.programs += (& $srcRec 'tests/fx/fx_cases.h' @(& $opIn 'env:ZZ_LAB' 'LabEquipment')); "operator input 'env:ZZ_LAB' of 'tests/fx/fx_cases.h'" } },
        @{ Name = 'operator-input-also-registered'; Expect = @('program-modes'); Mutate = { param($r, $f) $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn '--case')); "operator input '--case' of 'tests/fx/app.c' is also given by a registered invocation" } },
        @{ Name = 'operator-input-also-provided-by-runner'; Expect = @('program-modes'); RunnerEnv = @('ZZ_RUN'); Mutate = { param($r, $f) Edit-FxText $f 'tests/fx/app.c' '    return 0;' "    if (getenv(`"ZZ_RUN`")) { }`n    return 0;"
            $r.programs += (& $srcRec 'tests/fx/app.c' @(& $opIn 'env:ZZ_RUN')); "operator input 'env:ZZ_RUN' of 'tests/fx/app.c' is also provided by the runner" } },
        @{ Name = 'program-source-of-a-file-no-program-builds'; Expect = @('source-inventory'); Mutate = { param($r, $f) $f['tests/fx/zz_other.c'] = "int zz(void) { return getenv(`"ZZ_X`") != 0; }`n"
            $r.programs += (& $srcRec 'tests/fx/zz_other.c' @(& $opIn 'env:ZZ_X')); "'tests/fx/zz_other.c' is built by no registered executable" } },
        @{ Name = 'program-source-of-a-script'; Expect = @('source-inventory'); Mutate = { param($r, $f) $r.programs += (& $srcRec 'tests/fx/Test-Fx.ps1' @(& $opIn '-Free') 'zz-script-source'); "'tests/fx/Test-Fx.ps1' is a registered script: its own record declares its inputs" } }
    )
    $sfBad = @()
    foreach ($fx in $sfx) {
        $fxb = New-FxSourceBase   # never $b: variable names are case-insensitive and $B is the runner-table baseline
        $named = & $fx.Mutate $fxb.R $fxb.F
        $sa = if ($fx['RunnerEnv']) { $re = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase); foreach ($x in $fx['RunnerEnv']) { [void]$re.Add($x) }; Get-AvbSourceAccounting $fxb.R $fxb.F $re } else { Get-AvbSourceAccounting $fxb.R $fxb.F }
        $got = [ordered]@{ 'source-inventory' = @($sa.Inventory); 'program-modes' = @($sa.Modes); 'suite-placement' = @($sa.Placement) }
        $failing = @($got.Keys | Where-Object { $got[$_].Count -gt 0 })
        if ((@($failing | Sort-Object) -join ',') -cne (@($fx.Expect | Sort-Object) -join ',')) { $sfBad += "$($fx.Name): failing [$($failing -join ',')], expected [$($fx.Expect -join ',')]: $((@($got['source-inventory']) + @($got['program-modes']) + @($got['suite-placement'])) -join ' | ')"; continue }
        if ($fx['OfflineException'] -and -not @($sa.OfflineExceptions | Where-Object { $_.Contains($fx['OfflineException']) })) { $sfBad += "$($fx.Name): no offline exception names '$($fx['OfflineException'])': $(@($sa.OfflineExceptions) -join ' | ')" }
        foreach ($id in $fx.Expect) { if (-not @($got[$id] | Where-Object { $_.Contains($named) })) { $sfBad += "$($fx.Name): $id does not name '$named': $($got[$id] -join ' | ')" } }
        foreach ($want in @($fx['Info'] | Where-Object { $_ })) { if (-not @($sa.Info | Where-Object { $_.Contains($want) })) { $sfBad += "$($fx.Name): no not-judged line names '$want': $(@($sa.Info) -join ' | ')" } }
        foreach ($not in @($fx['NoInfo'] | Where-Object { $_ })) { if (@($sa.Info | Where-Object { $_.Contains($not) -and $_.Contains('open AC-16/17') })) { $sfBad += "$($fx.Name): '$not' is still listed as an open AC-16/17 parameter: $(@($sa.Info | Where-Object { $_.Contains($not) }) -join ' | ')" } }
        if ($fx['OpenTest'] -and -not @($sa.OpenTests | Where-Object { $_.StartsWith($fx['OpenTest']) })) { $sfBad += "$($fx.Name): no open test names '$($fx['OpenTest'])': $(@($sa.OpenTests) -join ' | ')" }
        Write-Host ("  source fixture {0}: {1}" -f $fx.Name, $(if ($fx.Expect.Count) { @($fx.Expect | ForEach-Object { "$_ ($(@($got[$_])[0]))" }) -join ' | ' } else { 'no finding' }))
    }
    Write-Check 'source-accounting-fixtures' $sfBad
    # Real tree (#486, Q 2026-12-11 / 2026-12-14): three additions to a copy of this checkout, none of them in a runner
    # snapshot or a registered invocation, must pass every registry check (they compare tables and cannot see them):
    #   a new test source with main()                          -> source-inventory names it, and nothing else
    #   a new row of test_ioctl_tas's case table (--case <name> runs that row's test function, so the name selects a test
    #   case)                                                  -> program-modes names that selector value, and nothing else
    #   a new comparison with only help words (/?, -h) in the source of a registered executable -> no finding: listed as
    #   command-line help (negative probe: the mode rule does not demand a registration for a CLI function)
    #   a new mode beside --help in one comparison of the same source -> program-modes names that mode (the help word
    #   conceals nothing)
    #   a new mode in tas_gate_investigation, a program classified Diagnostic (#486 E3, Q 2026-12-14: no blanket exemption)
    #                                                          -> program-modes names that mode
    # Needs a checkout without source findings.
    if (@($mainAccounting.Inventory).Count -eq 0 -and @($mainAccounting.Modes).Count -eq 0) {
        $rt = @(); $probeSrc = 'tests/integration/zz_ac08_real/test_zz_ac08_real.c'; $probeCase = 'TC-TAS-ZZ1'; $probeHelp = '--zz-ac09-run'
        $copy = (Read-AvbTestRegistry -Path $RegistryPath).Registry
        $tas = @($copy.programs | Where-Object { [string]$_.id -ceq 'test_ioctl_tas' })[0]
        $tasSrc = if ($tas) { Resolve-AvbTreePath '' ([string](Get-P (Get-P (@($tas.build.targets)[0]) 'properties') 'Source')) } else { $null }
        $anchor = '{ "TC-TAS-010", test_buffer_too_small }'
        $probeDiag = '--zz-ac08-diag-mode'; $diagSrc = 'tests/diagnostic/tas_gate_investigation.c'
        $diagAnchor = '    } else if (argc == 2 && strcmp(argv[1], "--disarm") == 0) {'
        $helpSrc = $null; $helpProg = $null
        foreach ($p in @($copy.programs | Where-Object { $_.kind -eq 'executable' })) {
            $sp = Resolve-AvbTreePath '' ([string](Get-P (Get-P (@($p.build.targets)[0]) 'properties') 'Source'))
            if ($sp -and $sp -cne $tasSrc -and $script:CheckoutFiles.Contains($sp) -and [string]$script:CheckoutFiles[$sp] -match '\bint\s+main\s*\(\s*int\s+argc') { $helpSrc = $sp; $helpProg = [string]$p.id; break }
        }
        $snapshot = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\runner-suites-pre-migration.json'))
        $usedArgs = @($copy.programs | ForEach-Object { @($_.invocations) } | ForEach-Object { @($_.arguments) })
        if (-not $tasSrc -or -not $script:CheckoutFiles.Contains($tasSrc) -or -not ([string]$script:CheckoutFiles[$tasSrc]).Contains($anchor)) { $rt += "test_ioctl_tas source with the case-table row $anchor not found" }
        elseif ($null -eq $helpSrc) { $rt += 'no other registered executable with main(int argc, ...) in its Source' }
        elseif ($script:CheckoutFiles.Contains($probeSrc)) { $rt += "probe source $probeSrc exists already" }
        elseif (-not $script:CheckoutFiles.Contains($diagSrc) -or -not ([string]$script:CheckoutFiles[$diagSrc]).Contains($diagAnchor)) { $rt += "$diagSrc with the branch $diagAnchor not found" }
        elseif (@($probeCase, $probeHelp, $probeDiag | Where-Object { $snapshot.Contains($_) -or $usedArgs -contains $_ -or ([string]$script:CheckoutFiles[$diagSrc]).Contains($_) }).Count) { $rt += "probe argument $probeCase, $probeHelp or $probeDiag is not new" }
        else {
            $fc = [ordered]@{}; foreach ($k in $script:CheckoutFiles.Keys) { $fc[$k] = $script:CheckoutFiles[$k] }
            $fc[$probeSrc] = "#include <stdio.h>`nint main(int argc, char *argv[]) { (void)argc; (void)argv; printf(`"[PASS] TC-ZZ-AC08`\n`"); return 0; }`n"
            $fc[$tasSrc] = ([string]$fc[$tasSrc]).Replace($anchor, "$anchor,`n        { `"$probeCase`", test_null_buffer }")
            $fc[$helpSrc] = [string]$fc[$helpSrc] + "`nstatic int zz_ac09_help(int argc, char *argv[]) { return argc > 1 && (strcmp(argv[1], `"/?`") == 0 || strcmp(argv[1], `"-h`") == 0); }`n" +
                "static int zz_ac09_run(int argc, char *argv[]) { return argc > 1 && (strcmp(argv[1], `"$probeHelp`") == 0 || strcmp(argv[1], `"--help`") == 0); }`n"
            $fc[$diagSrc] =([string]$fc[$diagSrc]).Replace($diagAnchor, "    } else if (argc == 2 && strcmp(argv[1], `"$probeDiag`") == 0) {`n        g_disarm = TRUE;`n        letters = `"wsb`";`n$diagAnchor")
            $rr = Invoke-RegistryChecks $copy (Test-AvbTestRegistry $copy)
            foreach ($id in $rr.Keys) { if ($rr[$id].Count) { $rt += "registry check $id fails: $($rr[$id] -join ' | ')" } }
            $sa = Get-AvbSourceAccounting $copy $fc
            if (@($sa.Inventory).Count -ne 1 -or -not @($sa.Inventory)[0].StartsWith("${probeSrc}: C/C++ source with main()")) { $rt += "source-inventory does not name exactly $probeSrc : $(@($sa.Inventory) -join ' | ')" }
            $mTas = @($sa.Modes | Where-Object { $_.Contains("program 'test_ioctl_tas': selector value '$probeCase'") })
            $mDiag = @($sa.Modes | Where-Object { $_.Contains("program 'tas_gate_investigation': mode '$probeDiag' (${diagSrc}:") })
            # every program built from the help probe's source names the mode beside --help (the source may be shared)
            $mRunAll = @($sa.Modes | Where-Object { $_ -match "^program '[^']+': mode '$([regex]::Escape($probeHelp))' \($([regex]::Escape($helpSrc)):" })
            $mRun = @($mRunAll | Where-Object { $_.StartsWith("program '$helpProg': ") })
            if (@($sa.Modes).Count -ne 2 + $mRunAll.Count -or $mTas.Count -ne 1 -or $mDiag.Count -ne 1 -or $mRun.Count -ne 1) { $rt += "program-modes does not name exactly test_ioctl_tas selector value $probeCase, tas_gate_investigation mode $probeDiag and $helpProg mode $probeHelp beside --help : $(@($sa.Modes) -join ' | ')" }
            if (@($sa.Modes | Where-Object { $_ -match "'(/\?|-h|--help)'" }).Count) { $rt += "program-modes demands a help word: $(@($sa.Modes) -join ' | ')" }
            $iHelp = @($sa.Info | Where-Object { $_.Contains("${helpProg}: '/?', '-h' (${helpSrc}:") -and $_.Contains('command-line help') })
            $iBeside = @($sa.Info | Where-Object { $_.Contains("${helpProg}: '--help' (${helpSrc}:") -and $_.Contains('command-line help') })
            if ($iHelp.Count -ne 1) { $rt += "the help-only comparison '/?', '-h' in $helpSrc is not listed as command-line help" }
            if ($iBeside.Count -ne 1) { $rt += "the help word '--help' beside $probeHelp in $helpSrc is not listed as command-line help" }
            if (-not $rt.Count) {
                Write-Host "  real-tree fixture new-test-source: $(@($sa.Inventory)[0])"
                Write-Host "  real-tree fixture new-test-case: $($mTas[0])"
                Write-Host "  real-tree fixture new-diagnostic-mode: $($mDiag[0])"
                Write-Host "  real-tree fixture help-option ($helpProg): no finding; $($iHelp[0])"
                Write-Host "  real-tree fixture help-beside-mode: $($mRun[0]); $($iBeside[0])"
            }
        }
        Write-Check 'source-accounting-real-tree' $rt
    } else {
        Write-Host '[SKIP] TEST-REGISTRY-JSON-001-source-accounting-real-tree (not run: the checkout already has source findings)'
    }
    # Suite placement on the real tree (#486 comment 7349333655): on a copy of the checkout the primary source of the
    # first executable scheduled in Unit (registry order; its sources use no device token today) gains a function that
    # opens \\.\IntelAvbFilter.  suite-placement must then name that program's invocations - opening the device while
    # a member of Unit - and nothing else beyond the findings the unchanged checkout already has.
    $pr = @()
    $unitExe = @($R.programs | Where-Object { [string]$_.kind -ceq 'executable' } | ForEach-Object { $p = $_; foreach ($v in @($p.invocations)) {
        foreach ($m in @($v.suiteMemberships)) { if ([string]$m.suiteId -ceq 'Unit' -and [string]$m.disposition -ceq 'scheduled') { [pscustomobject]@{ P = $p; Order = [long]$m.order } } } } } | Sort-Object -Property Order)
    $pick = $null
    foreach ($u in $unitExe) {
        $sp = Resolve-AvbTreePath '' ([string](Get-P (Get-P (@($u.P.build.targets)[0]) 'properties') 'Source'))
        if ($sp -and $sp -match '\.(c|cpp)$' -and $script:CheckoutFiles.Contains($sp) -and -not @($mainAccounting.Placement | Where-Object { $_.Contains("'$([string]$u.P.id)") }).Count) { $pick = @{ P = $u.P; Src = $sp }; break }
    }
    if ($null -eq $pick) { $pr += 'no executable scheduled in Unit with a C/C++ Source in the checkout (coverage not established)' }
    else {
        $fc = [ordered]@{}; foreach ($k in $script:CheckoutFiles.Keys) { $fc[$k] = $script:CheckoutFiles[$k] }
        $fc[$pick.Src] = [string]$fc[$pick.Src] + "`nstatic void zz_ac486_open_device(void) { CloseHandle(CreateFileA(" + '"\\\\.\\IntelAvbFilter"' + ", 0, 0, NULL, OPEN_EXISTING, 0, NULL)); }`n"
        $sa = Get-AvbSourceAccounting $R $fc
        $new = @(@($sa.Placement) | Where-Object { @($mainAccounting.Placement) -cnotcontains $_ })
        $pid_ = [string]$pick.P.id
        $keys = @(@($pick.P.invocations) | ForEach-Object { [string]$_.runnerKey })
        $mine = @($new | Where-Object { $l = $_; @($keys | Where-Object { $l.StartsWith("invocation '$_' ") }).Count })
        $inUnit = @($mine | Where-Object { $_.Contains("opens the device ($($pick.Src):") -and $_.Contains('but is a member of Unit') })
        if (-not $inUnit.Count) { $pr += "no finding names program '$pid_' opening the device in $($pick.Src) while a member of Unit: $($new -join ' | ')" }
        if ($mine.Count -ne $new.Count) { $pr += "findings beyond program '$pid_': $(@($new | Where-Object { $mine -cnotcontains $_ }) -join ' | ')" }
        if (-not $pr.Count) { Write-Host "  real-tree placement fixture ($pid_): $($inUnit[0])" }
    }
    Write-Check 'suite-placement-real-tree' $pr
    # Registered parameter values on the real tree (#486 AC-16/17 class 1a, Q 2026-12-15: "Verify propagation through a
    # synthetic registry mutation and actual runner argument resolution.  Preserve detection of unregistered variants.").
    # The first parameter of the checkout, in registry order, accounted for by a registered value that a numeric conversion
    # reads; three changes to a copy of the registry, nothing else:
    #   (a) that value + 1 in the invocation's arguments (runnerKey and id the canonical key of the new vector): the shared
    #       reader's validation passes, the source accounting is unchanged, and every suite of the invocation resolves its
    #       key to exactly the new vector through Get-AvbTestSuiteSelection and the runner's ConvertTo-AvbArgumentText;
    #       the old key resolves no longer;
    #   (b) every invocation giving the parameter removed: the parameter and its values are listed again as open AC-16/17
    #       parameters, and nothing else changes;
    #   (c) the value replaced by 'zz': program-modes names that value.
    $pv = @()
    $pc = @($mainAccounting.ParamsAccounted | Where-Object { @($_.Values | Where-Object { $_.Fn -match '^(ato|_ato|_wto|strto)' }).Count -gt 0 } | Select-Object -First 1)
    if (@($mainAccounting.Modes).Count) { $pv += 'not run: the checkout has program-modes findings' }
    elseif (-not $pc.Count) { $pv += 'no parameter of the checkout is accounted for by a registered value that a numeric conversion reads (coverage not established)' }
    else {
        $pc = $pc[0]; $h = $pc.Hits[0]; $n = @($pc.Values | Where-Object { $_.Fn -match '^(ato|_ato|_wto|strto)' })[0]
        $k = if ($n.Arg -match '^\s*(\d+)\s*$') { [int]$Matches[1] - 1 } else { $h.Pos + 1 }
        $prefix = if ($pc.Kind -eq 'script') { "ps1:$($pc.Script)" } else { $pc.Program }
        $oldVal = $h.Args[$k]; $num = 0L
        if ((Get-AvbCanonicalRunnerKey $prefix $h.Args) -cne $h.Key) { $pv += "the key '$($h.Key)' is not the canonical key of its vector (coverage not established)" }
        elseif (-not [long]::TryParse($oldVal, [ref]$num)) { $pv += "registered value '$oldVal' of $($pc.Name) is no decimal number (coverage not established)" }
        else {
            $progArgs = @(foreach ($x in $mainAccounting.ParamsAccounted) { if ($x.Program -ceq $pc.Program) { foreach ($y in $x.Hits) { $y.Args } } })
            do { $num++ } while ($progArgs -ccontains "$num")
            $newArgs = [string[]]@($h.Args); $newArgs[$k] = "$num"; $newKey = Get-AvbCanonicalRunnerKey $prefix $newArgs
            $find = { param($Reg, [string]$Key) foreach ($p in @($Reg.programs)) { if ([string]$p.id -cne $pc.Program) { continue }; foreach ($v in @($p.invocations)) { if ([string]$v.runnerKey -ceq $Key) { return $v } } } }
            # (a) the value changed
            $cA = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $vA = & $find $cA $h.Key
            if ([string]$vA.id -ceq [string]$vA.runnerKey) { $vA.id = $newKey }; $vA.runnerKey = $newKey; $vA.arguments = $newArgs
            # a consistent rename also moves the mode-specific budget counts that name the key (#486 AC-17 Increment 9: the
            # reader refuses a budget.invocations key that names no registered invocation)
            foreach ($p in @($cA.programs)) { foreach ($tp in @(Get-P $p 'testParameters' | Where-Object { $null -ne $_ })) {
                $bi = Get-P (Get-P $tp 'budget') 'invocations'; if ($bi -isnot [System.Management.Automation.PSCustomObject]) { continue }
                $old = @($bi.PSObject.Properties | Where-Object { [string]$_.Name -ceq $h.Key }); if (-not $old.Count) { continue }
                $cnt0 = $old[0].Value; $bi.PSObject.Properties.Remove($old[0].Name); $bi | Add-Member -NotePropertyName $newKey -NotePropertyValue $cnt0 } }
            $valA = Test-AvbTestRegistry $cA
            foreach ($id in @($valA.Keys)) { if (@($valA[$id] | Where-Object { $null -ne $_ }).Count) { $pv += "(a) registry validation $id fails: $(@($valA[$id]) -join ' | ')" } }
            $saA = Get-AvbSourceAccounting $cA $script:CheckoutFiles
            if (@($saA.Modes).Count -or (@($saA.Info) -join "`n") -cne (@($mainAccounting.Info) -join "`n")) { $pv += "(a) source accounting changed: modes [$(@($saA.Modes) -join ' | ')], new not-judged [$(@($saA.Info | Where-Object { @($mainAccounting.Info) -cnotcontains $_ }) -join ' | ')]" }
            foreach ($sid in @(@($vA.suiteMemberships) | ForEach-Object { [string]$_.suiteId } | Select-Object -Unique)) {
                $sel = Get-AvbTestSuiteSelection -Registry $cA -Suite $sid
                if (-not $sel.Index.ContainsKey($newKey)) { $pv += "(a) suite ${sid}: '$newKey' does not resolve"; continue }
                $got = [string[]]@($sel.Index[$newKey].Arguments)
                if (($got -join "`0") -cne ($newArgs -join "`0")) { $pv += "(a) suite ${sid}: '$newKey' resolves to [$($got -join '|')], expected [$($newArgs -join '|')]" }
                if ((ConvertTo-AvbArgumentText -Arguments $got) -cne (ConvertTo-AvbArgumentText -Arguments $newArgs)) { $pv += "(a) suite ${sid}: the runner's command line differs" }
                if ($sel.Index.ContainsKey($h.Key)) { $pv += "(a) suite ${sid}: the old key '$($h.Key)' still resolves" }
            }
            # (b) every invocation giving the parameter removed
            $cB = (Read-AvbTestRegistry -Path $RegistryPath).Registry
            $gone = @($pc.Hits | ForEach-Object { $_.Key })
            foreach ($p in @($cB.programs)) { if ([string]$p.id -ceq $pc.Program) { $p.invocations = @(@($p.invocations) | Where-Object { $gone -cnotcontains [string]$_.runnerKey }) } }
            $saB = Get-AvbSourceAccounting $cB $script:CheckoutFiles
            $newB = @(@($saB.Info) | Where-Object { @($mainAccounting.Info) -cnotcontains $_ }); $wantB = @(@($pc.Text) + @($pc.Values | ForEach-Object { $_.Text }) | Sort-Object -Unique)
            if ((@($newB | Sort-Object) -join "`n") -cne ($wantB -join "`n")) { $pv += "(b) open AC-16/17 lines after removing the invocations: [$($newB -join ' | ')], expected [$($wantB -join ' | ')]" }
            if (@(@($saB.Modes) | Where-Object { @($mainAccounting.Modes) -cnotcontains $_ }).Count) { $pv += "(b) program-modes changed: $(@($saB.Modes) -join ' | ')" }
            # (c) a value the conversion cannot read
            $cC = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $vC = & $find $cC $h.Key; $badArgs = [string[]]@($h.Args); $badArgs[$k] = 'zz'; $vC.arguments = $badArgs
            $saC = Get-AvbSourceAccounting $cC $script:CheckoutFiles
            if (-not @($saC.Modes | Where-Object { $_.Contains("program '$($pc.Program)'") -and $_.Contains("gives 'zz' to $($n.Form)") }).Count) { $pv += "(c) program-modes does not name the value 'zz': $(@($saC.Modes) -join ' | ')" }
            if (-not $pv.Count) { Write-Host "  real-tree parameter fixture ($($pc.Program) $($pc.Name)): '$($h.Key)' -> '$newKey' resolves to [$($newArgs -join '|')]; removed -> $($wantB.Count) open line(s); 'zz' -> program-modes" }
        }
    }
    Write-Check 'parameter-registration-real-tree' $pv
    # Runner environment on the real tree (#486 group A, Q 2026-12-15: "Verify that removing the producer restores the
    # finding"): for every variable the runner provides and a test reads, the runner's code with each assignment of that
    # variable removed (nothing else) - the variable is provided no longer, and exactly the reads it accounted for are
    # listed again as open AC-16/17 parameters.
    $ev = @()
    $byName = @{}; foreach ($x in @($mainAccounting.EnvAccounted)) { if (-not $byName.ContainsKey($x.Name)) { $byName[$x.Name] = @() }; $byName[$x.Name] += $x.Text }
    $provided = @($script:RunnerEnvInfo.Names | Where-Object { $byName.ContainsKey($_) } | Sort-Object)
    if (-not $provided.Count) { $ev += 'no variable the runner provides is read by a registered test (coverage not established)' }
    foreach ($nm in $provided) {
        $cut = @{}
        foreach ($pr0 in @($script:RunnerEnvInfo.Producers | Where-Object { $_.Name -eq $nm })) { if (-not $cut.ContainsKey($pr0.Path)) { $cut[$pr0.Path] = @() }; $cut[$pr0.Path] += $pr0 }
        $texts = @{}
        foreach ($path in $cut.Keys) {
            $t = [string](& $script:ReadRepoText $path)
            foreach ($pr0 in @($cut[$path] | Sort-Object { $_.Start } -Descending)) { $t = $t.Substring(0, $pr0.Start) + $t.Substring($pr0.End) }
            $texts[$path] = $t
        }
        $envX = Get-AvbRunnerEnvironment -Entries $script:RunnerEntries -ReadText { param($rel) if ($texts.ContainsKey($rel)) { $texts[$rel] } else { & $script:ReadRepoText $rel } }   # dynamic scope: $texts of this block
        if ($envX.Names.Contains($nm)) { $ev += "${nm}: still provided after removing its $(@($script:RunnerEnvInfo.Producers | Where-Object { $_.Name -eq $nm }).Count) assignment(s)" ; continue }
        $saX = Get-AvbSourceAccounting $R $script:CheckoutFiles $envX.Names
        $newX = @(@($saX.Info) | Where-Object { @($mainAccounting.Info) -cnotcontains $_ } | Sort-Object)
        $wantX = @($byName[$nm] | Sort-Object -Unique)
        if (($newX -join "`n") -cne ($wantX -join "`n")) { $ev += "${nm}: reopened [$($newX.Count)] differ from the $($wantX.Count) reads it accounted for: $(@($newX | Where-Object { $wantX -cnotcontains $_ }) -join ' | ') / missing $(@($wantX | Where-Object { $newX -cnotcontains $_ }) -join ' | ')" }
        if (@($saX.Modes).Count -ne @($mainAccounting.Modes).Count) { $ev += "${nm}: program-modes changed" }
        if (-not $ev.Count) { Write-Host "  real-tree runner-environment fixture ${nm}: $(@($cut.Keys | Sort-Object) -join ', ') without its assignment(s) -> $($newX.Count) read(s) open again" }
    }
    Write-Check 'runner-environment-real-tree' $ev
    # diagnosticOptions records on the real tree (#486 group B, Q 2026-12-15: "Preserve detection of new, missing and stale
    # options"): the record, in registry order, that accounts for the most value positions; on a copy of the registry
    #   (b) the record removed: exactly the parameter and its values are listed again as open AC-16/17 parameters;
    #   (c) its usage cut after the first placeholder (one value position shown): program-modes names the missing values.
    # A new mode of a diagnostic program stays a finding (source-accounting-real-tree, new-diagnostic-mode); a record naming
    # nothing stays a stale record (diagnostic-option-record-names-nothing).
    $dv = @()
    $dc = @(); foreach ($x in @($mainAccounting.DiagnosticAccounted)) { if (-not $dc.Count -or $x.Need -gt $dc[0].Need) { $dc = @($x) } }   # first in registry order with the most value positions
    if (@($mainAccounting.Modes).Count) { $dv += 'not run: the checkout has program-modes findings' }
    elseif (-not $dc.Count) { $dv += 'no parameter of the checkout is accounted for by a diagnosticOptions record (coverage not established)' }
    elseif ($dc[0].Need -lt 2) { $dv += "no diagnosticOptions record accounts for more than one value position (coverage of (c) not established)" }
    else {
        $dc = $dc[0]
        $cutRec = { param($Reg) foreach ($p in @($Reg.programs)) { if ([string]$p.id -cne $dc.Program) { continue }; foreach ($d in @($p.diagnosticOptions)) { if ([string]$d.argument -ceq $dc.Argument) { return @($p, $d) } } } }
        # (b) the record removed
        $cB = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $pd = & $cutRec $cB
        $pd[0].diagnosticOptions = @(@($pd[0].diagnosticOptions) | Where-Object { [string]$_.argument -cne $dc.Argument })
        $saB = Get-AvbSourceAccounting $cB $script:CheckoutFiles
        $newB = @(@($saB.Info) | Where-Object { @($mainAccounting.Info) -cnotcontains $_ } | Sort-Object); $wantB = @($dc.Texts | Sort-Object -Unique)
        if (($newB -join "`n") -cne ($wantB -join "`n")) { $dv += "(b) open AC-16/17 lines after removing the record: [$($newB -join ' | ')], expected [$($wantB -join ' | ')]" }
        if (@(@($saB.Modes) | Where-Object { @($mainAccounting.Modes) -cnotcontains $_ }).Count) { $dv += "(b) program-modes changed: $(@($saB.Modes) -join ' | ')" }
        # (c) one value position shown
        $cC = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $pd = & $cutRec $cC
        $tok = @(([string]$pd[1].usage) -split '\s+' | Where-Object { $_ }); $at = [Array]::IndexOf([string[]]$tok, $dc.Argument)
        if ($at -lt 0 -or $at + 1 -ge $tok.Count) { $dv += "(c) usage '$($pd[1].usage)' shows no placeholder after '$($dc.Argument)'" }
        else {
            $pd[1].usage = ($tok[0..($at + 1)] -join ' ')
            $saC = Get-AvbSourceAccounting $cC $script:CheckoutFiles
            if (-not @($saC.Modes | Where-Object { $_.Contains("program '$($dc.Program)'") -and $_.Contains("diagnostic option '$($dc.Argument)' takes $($dc.Need) value(s)") -and $_.Contains('shows 1') }).Count) { $dv += "(c) program-modes does not name the missing values: $(@($saC.Modes) -join ' | ')" }
        }
        if (-not $dv.Count) { Write-Host "  real-tree diagnostic-option fixture ($($dc.Program) $($dc.Argument), $($dc.Need) value(s)): record removed -> $($wantB.Count) open line(s); usage '$($pd[1].usage)' -> program-modes" }
    }
    Write-Check 'diagnostic-option-real-tree' $dv
    # Operator inputs on the real tree (#486 group C, Q 2026-12-15: "Verify that reordering programs does not change
    # semantics ... Register shared input definitions exactly once ... Reject duplicate, stale and inconsistent
    # declarations"), on copies of the registry:
    #   (a) programs[] in reverse order: inventory, program-modes, open lines and accounted inputs are the same;
    #   (b) the declaration that accounts for an input in the most programs removed: exactly its lines open again;
    #   (c) a second program-source record of that declaration's file: source-inventory names it.
    $ov = @()
    $byKey = [ordered]@{}; foreach ($x in @($mainAccounting.OperatorAccounted)) { if (-not $byKey.Contains($x.Key)) { $byKey[$x.Key] = @{ Programs = @{}; Texts = @() } }; $byKey[$x.Key].Programs[$x.Program] = $true; $byKey[$x.Key].Texts += @($x.Texts) }
    $top = $null; foreach ($k in @($byKey.Keys | Sort-Object)) { if ($null -eq $top -or $byKey[$k].Programs.Count -gt $byKey[$top].Programs.Count) { $top = $k } }
    $sig = { param($sa) @(@($sa.Inventory | Sort-Object) -join "`n"; @($sa.Modes | Sort-Object) -join "`n"; @($sa.Info | Sort-Object) -join "`n"; @(@($sa.OperatorAccounted) | ForEach-Object { "$($_.Program)|$($_.Key)|$(@($_.Texts) -join '+')" } | Sort-Object) -join "`n") }
    if (@($mainAccounting.Modes).Count -or @($mainAccounting.Inventory).Count) { $ov += 'not run: the checkout has source findings' }
    elseif ($null -eq $top -or $byKey[$top].Programs.Count -lt 2) { $ov += 'no operator input is accounted for in two programs that build the same source (coverage of shared ownership not established)' }
    else {
        $tPath, $tIn = $top -split '\|', 2
        # (a) reverse order
        $cA = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $arr = @($cA.programs); [Array]::Reverse($arr); $cA.programs = $arr
        $sA = & $sig (Get-AvbSourceAccounting $cA $script:CheckoutFiles); $s0 = & $sig $mainAccounting
        for ($i = 0; $i -lt 4; $i++) { if ($sA[$i] -cne $s0[$i]) { $ov += "(a) reversed programs[]: $(@('inventory', 'program-modes', 'open lines', 'accounted inputs')[$i]) differ" } }
        # (b) that declaration removed
        $cB = (Read-AvbTestRegistry -Path $RegistryPath).Registry
        foreach ($p in @($cB.programs)) {
            $own = if ($p.kind -eq 'script') { [string]$p.script } elseif ($p.kind -eq 'source' -and [string]$p.role -ceq 'program-source') { [string]$p.path } else { $null }
            if ($own -and $own -ieq $tPath) { $p.operatorInputs = @(@($p.operatorInputs) | Where-Object { [string]$_.input -cne $tIn }) }
        }
        $saB = Get-AvbSourceAccounting $cB $script:CheckoutFiles
        $newB = @(@($saB.Info) | Where-Object { @($mainAccounting.Info) -cnotcontains $_ } | Sort-Object); $wantB = @($byKey[$top].Texts | Sort-Object -Unique)
        if (($newB -join "`n") -cne ($wantB -join "`n")) { $ov += "(b) open lines after removing '$tIn' of '$tPath': [$($newB -join ' | ')], expected [$($wantB -join ' | ')]" }
        if (@(@($saB.Modes) + @($saB.Inventory)).Count) { $ov += "(b) findings after removing the declaration: $(@(@($saB.Modes) + @($saB.Inventory)) -join ' | ')" }
        # (c) a second record of the same file
        $cC = (Read-AvbTestRegistry -Path $RegistryPath).Registry
        $cC.programs = @(@($cC.programs) + @([pscustomobject]@{ id = 'zz-second-program-source'; kind = 'source'; path = $tPath; role = 'program-source'; consumer = $null; reason = 'probe'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @(); operatorInputs = @([pscustomobject]@{ input = $tIn; class = 'OperatorInput'; reason = 'probe'; traceability = [pscustomobject]@{ issueRefs = @() } }) }))
        $saC = Get-AvbSourceAccounting $cC $script:CheckoutFiles
        if (-not @($saC.Inventory | Where-Object { $_.Contains("'$tPath' has a second program-source record") }).Count) { $ov += "(c) source-inventory does not name the second record of '$tPath': $(@($saC.Inventory) -join ' | ')" }
        if (-not $ov.Count) { Write-Host "  real-tree operator-input fixture ($tIn of $tPath, $($byKey[$top].Programs.Count) programs): reversed programs[] -> same result; removed -> $($wantB.Count) open line(s); second record -> source-inventory" }
    }
    Write-Check 'operator-input-real-tree' $ov
}

# ---------------------------------------------------------------------------------------------------------------------
# Test parameters (#486 AC-16/17, Q 2026-12-15: "the smallest registry-derived mechanism for configurable iteration counts
# and test stimuli. Generated headers are explicitly permitted by AC-16"): the canonical default of a configurable
# iteration count or stimulus is authored once, as testParameters of the program-source record of the file that uses it;
# Build-Tests.ps1 writes the header Get-AvbTestParameterHeader (shared reader) generates from it, and the source uses its
# AVB_PARAM_<NAME> macros only.  test-parameters checks the real tree:
#   the source #includes the generated header; every declared macro (and its _MIN/_MAX) is used; the source defines no
#   AVB_PARAM_ macro itself (a competing default) and uses none that its record does not declare;
#   budget consistency (AC-17): the durations the record declares, at their supported worst case (an operator-overridable
#   value at its maximum, the longer of alternatives in one group, times a repeating count at its worst case), per adapter
#   for every adapter count up to the invocation's MaxAdapters plus per run, fit the budget the executor's own
#   calculation (Get-AvbTestTimeoutSeconds, read from AvbTestExecution.ps1, not copied) gives every scheduled invocation of
#   every program whose build target compiles the file.  The declared durations are a lower bound of the run time.
# ---------------------------------------------------------------------------------------------------------------------
$script:IsSandbox = $false   # Get-AvbTestTimeoutSeconds reads it: the checker never runs in the HIL sandbox
$execAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'tools\lib\AvbTestExecution.ps1'), [ref]$null, [ref]$null)
$tmoAst = $execAst.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Get-AvbTestTimeoutSeconds' }, $true)
if ($null -eq $tmoAst) { throw 'Get-AvbTestTimeoutSeconds not found in tools/lib/AvbTestExecution.ps1' }
. ([scriptblock]::Create($tmoAst.Extent.Text))
function ConvertTo-AvbParamSeconds([long]$Value, [string]$Unit) { if ($Unit -ceq 'ms') { return $Value / 1000.0 }; if ($Unit -ceq 's') { return [double]$Value }; return $null }
$script:TpClosureCache = @{}
function Get-AvbTestParameterFindings($R, $Files) {
    $script:TpReserveShortfalls = New-Object 'System.Collections.Generic.List[string]'   # this call's separate report (see below)
    $script:TpBudgetUncovered = New-Object 'System.Collections.Generic.List[string]'     # this call's second separate report (#486 Increment 9)
    $out = New-Object System.Collections.Generic.List[string]
    if (-not (Get-Command Get-AvbTestParameterHeader -ErrorAction SilentlyContinue)) { $out.Add('the shared reader (tools/lib/AvbTestRegistry.ps1) has no Get-AvbTestParameterHeader'); return $out.ToArray() }
    foreach ($fn in 'Get-AvbTestProgramClosure', 'Get-AvbTestSourceClosure', 'Get-AvbTestDerivedBudget') { if (-not (Get-Command $fn -ErrorAction SilentlyContinue)) { $out.Add("the shared reader (tools/lib/AvbTestRegistry.ps1) has no $fn") } }
    if ($out.Count) { return $out.ToArray() }
    $programs = @(Get-P $R 'programs' | Where-Object { $null -ne $_ })
    $HilTestTimeoutPerAdapter = Get-AvbTestPolicyTable -Registry $R -Table PerAdapterTimeout   # read by Get-AvbTestTimeoutSeconds
    $HilTestTimeoutSeconds = Get-AvbTestPolicyTable -Registry $R -Table FixedTimeout
    foreach ($rec in $programs) {
        if ([string](Get-P $rec 'kind') -ne 'source' -or [string](Get-P $rec 'role') -cne 'program-source') { continue }
        $tps = @(Get-P $rec 'testParameters' | Where-Object { $null -ne $_ }); if (-not $tps.Count) { continue }
        $path = ([string](Get-P $rec 'path')).Replace('\', '/'); $rid = [string](Get-P $rec 'id')
        $text = $null; foreach ($k in $Files.Keys) { if ($k -ieq $path) { $text = [string]$Files[$k]; break } }
        if ($null -eq $text) { $out.Add("record '$rid': '$path' is no file of the checkout"); continue }
        $code = [regex]::Replace($text, '/\*[\s\S]*?\*/|//[^\r\n]*', ' ')
        $hdr = Get-AvbTestParameterHeader -Registry $R -Source $path
        if ($null -eq $hdr) { $out.Add("record '$rid': no header is generated for '$path'"); continue }
        if ($code -notmatch ('#\s*include\s*"' + [regex]::Escape($hdr.FileName) + '"')) { $out.Add("record '$rid': $path does not #include `"$($hdr.FileName)`", the header generated from its test parameters") }
        $declared = @(foreach ($tp in $tps) { "AVB_PARAM_$($tp.name)"; if ($null -ne (Get-P $tp 'minimum')) { "AVB_PARAM_$($tp.name)_MIN" }; if ($null -ne (Get-P $tp 'maximum')) { "AVB_PARAM_$($tp.name)_MAX" } })
        foreach ($m in $declared) { if ($code -cnotmatch "\b$m\b") { $out.Add("record '$rid': test parameter macro $m is used nowhere in $path (a stale declaration)") } }
        foreach ($mm in [regex]::Matches($code, '#\s*define\s+(AVB_PARAM_\w+)')) { $out.Add("record '$rid': $path defines $($mm.Groups[1].Value) itself, a competing default (#486 AC-16: only the generated header defines it)") }
        foreach ($u in @([regex]::Matches($code, '\bAVB_PARAM_\w+\b') | ForEach-Object { $_.Value } | Sort-Object -Unique)) { if ($declared -cnotcontains $u) { $out.Add("record '$rid': $path uses $u, which no test parameter of its record declares") } }
    }
    # a PowerShell test script's own test parameters (#486 Increment 8, G0b): read through the shared reader
    # (Get-AvbTestScriptParameters), every declared name used, no name read that the record does not declare
    foreach ($rec in $programs) {
        if ([string](Get-P $rec 'kind') -ne 'script') { continue }
        $tps = @(Get-P $rec 'testParameters' | Where-Object { $null -ne $_ }); if (-not $tps.Count) { continue }
        $path = ([string](Get-P $rec 'script')).Replace('\', '/'); $rid = [string](Get-P $rec 'id')
        $text = $null; foreach ($k in $Files.Keys) { if ($k -ieq $path) { $text = [string]$Files[$k]; break } }
        if ($null -eq $text) { $out.Add("record '$rid': '$path' is no file of the checkout"); continue }
        $code = [regex]::Replace($text, '(?m)#[^\r\n]*|<#[\s\S]*?#>', ' ')
        if ($code -notmatch '\bGet-AvbTestScriptParameters\b') { $out.Add("record '$rid': $path does not read its test parameters through Get-AvbTestScriptParameters"); continue }
        $names = @($tps | ForEach-Object { [string](Get-P $_ 'name') })
        foreach ($n in $names) { if ($code -cnotmatch "['`"]$n['`"]") { $out.Add("record '$rid': test parameter $n is used nowhere in $path (a stale declaration)") } }
        foreach ($u in @([regex]::Matches($code, "\[\s*['`"]([A-Z][A-Z0-9_]*)['`"]\s*\]") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)) { if ($names -cnotcontains $u) { $out.Add("record '$rid': $path reads test parameter $u, which its record does not declare") } }
    }
    # budget consistency (#486 AC-16/17, Increment 7): the one shared calculation (Get-AvbTestDerivedBudget, shared reader)
    # at the supported worst case, for every scheduled invocation of every program whose build compiles a file with test
    # parameters and every adapter count up to its MaxAdapters, against the executor's own authored budget.
    $tpPaths = @(foreach ($rec in $programs) { if ([string](Get-P $rec 'kind') -eq 'source' -and [string](Get-P $rec 'role') -ceq 'program-source' -and @(Get-P $rec 'testParameters' | Where-Object { $null -ne $_ }).Count) { ([string](Get-P $rec 'path')).Replace('\', '/') } })
    # the compiled closure of a program, once per program and file set (the checkout is read for the real tree and both of
    # its mutations); keyed by the build definition, so a fixture's changed target never reuses another closure
    $closureOf = { param($p)
        $ck = "$([System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($Files))|$([string](Get-P $p 'id'))|$((Get-P $p 'build') | ConvertTo-Json -Depth 6 -Compress)"
        if (-not $script:TpClosureCache.ContainsKey($ck)) { $script:TpClosureCache[$ck] = [string[]](Get-AvbTestProgramClosure -Program $p -Files $Files) }
        , $script:TpClosureCache[$ck] }
    # mode-specific counts (#486 AC-17, Increment 9): budget.invocations of a duration names invocations (the reader checks
    # that they are registered) of the program that compiles the record's file - for a script's own record, of that script
    $rkOwner = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
    foreach ($p in $programs) { foreach ($v in @(Get-P $p 'invocations' | Where-Object { $null -ne $_ })) { $rkOwner[[string](Get-P $v 'runnerKey')] = $p } }
    $modeRecs = New-Object System.Collections.Generic.List[object]   # Path, Id, RunnerKeys of every record with mode-specific counts
    foreach ($rec in $programs) {
        $isSrc = [string](Get-P $rec 'kind') -eq 'source' -and [string](Get-P $rec 'role') -ceq 'program-source'
        if (-not $isSrc -and [string](Get-P $rec 'kind') -ne 'script') { continue }
        $path = ([string]$(if ($isSrc) { Get-P $rec 'path' } else { Get-P $rec 'script' })).Replace('\', '/'); $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        foreach ($tp in @(Get-P $rec 'testParameters' | Where-Object { $null -ne $_ })) {
            $bi = Get-P (Get-P $tp 'budget') 'invocations'; if ($null -eq $bi -or $bi -isnot [System.Management.Automation.PSCustomObject]) { continue }
            foreach ($bp in $bi.PSObject.Properties) {
                [void]$keys.Add([string]$bp.Name)
                if (-not $rkOwner.ContainsKey([string]$bp.Name)) { continue }
                $op = $rkOwner[[string]$bp.Name]; $compiles = $false
                if ([string](Get-P $op 'kind') -eq 'script') { $compiles = -not $isSrc -and [string](Get-P $op 'id') -ceq [string](Get-P $rec 'id') }
                elseif ([string](Get-P $op 'kind') -eq 'executable') { foreach ($sx in (& $closureOf $op)) { if ($sx -ieq $path) { $compiles = $true } } }
                if (-not $compiles) { $out.Add("record '$([string](Get-P $rec 'id'))': test parameter $($tp.name): budget invocations name '$($bp.Name)', an invocation of program '$([string](Get-P $op 'id'))', which does not compile $path") }
            }
        }
        if ($keys.Count) { $modeRecs.Add([pscustomobject]@{ Path = $path; Id = [string](Get-P $rec 'id'); RunnerKeys = $keys }) }
    }
    foreach ($p in $programs) {
        $isScript = [string](Get-P $p 'kind') -eq 'script' -and @(Get-P $p 'testParameters' | Where-Object { $null -ne $_ }).Count -gt 0
        if ([string](Get-P $p 'kind') -ne 'executable' -and -not $isScript) { continue }
        $builds = $false   # only programs whose compiled closure holds a file with test parameters have a derived budget
        $pClosure = & $closureOf $p   # once per program and file set, given to every calculation below
        foreach ($sx in $pClosure) { foreach ($tpx0 in $tpPaths) { if ($sx -ieq $tpx0) { $builds = $true } } }
        if ($isScript) { $builds = $true }   # a script's own record holds its test parameters (#486 Increment 8, G0b)
        if (-not $builds) { continue }
        # the records of this program with mode-specific counts: a scheduled invocation none of them names runs waits that no
        # budget counts - reported separately, no verdict (#486 AC-17 Increment 9: modes whose budget is a decision of Q)
        $pModes = @(foreach ($mr in $modeRecs) { if ($isScript) { if ($mr.Id -ceq [string](Get-P $p 'id')) { $mr } } else { foreach ($sx in $pClosure) { if ($sx -ieq $mr.Path) { $mr; break } } } })
        foreach ($v in @(Get-P $p 'invocations' | Where-Object { $null -ne $_ })) {
            $rk = [string](Get-P $v 'runnerKey')
            $unnamed = @($pModes | Where-Object { -not $_.RunnerKeys.Contains($rk) })
            foreach ($m in @(Get-P $v 'suiteMemberships' | Where-Object { $null -ne $_ -and [string]$_.disposition -ceq 'scheduled' })) {
                $sid = [string]$m.suiteId; $suiteS = Get-AvbTestSuiteDefaultTimeoutSeconds -Registry $R -Suite $sid
                if ($unnamed.Count) { $script:TpBudgetUncovered.Add("invocation '$rk' (suite $sid): no mode-specific budget of $(@($unnamed | ForEach-Object { $_.Path }) -join ', ') names it; the waits of those test parameters are not counted for it") }
                $maxN = if ($HilTestTimeoutPerAdapter.Contains($rk) -and $HilTestTimeoutPerAdapter[$rk].Contains('MaxAdapters')) { [int]$HilTestTimeoutPerAdapter[$rk].MaxAdapters } else { 1 }
                for ($n = 1; $n -le $maxN; $n++) {
                    try { $d = Get-AvbTestDerivedBudget -Registry $R -RunnerKey $rk -Suite $sid -AdapterCount $n -WorstCase -Closure $pClosure }
                    catch { $out.Add("invocation '$rk' (suite $sid): no derived budget: $($_.Exception.Message)"); break }
                    if ($null -eq $d.DerivedSeconds) { break }
                    $have = Get-AvbTestTimeoutSeconds -Entry $rk -SuiteSeconds $suiteS -AdapterCount $n
                    # the reserve is no acceptance limit (#486 Increment 8, Q 2026-12-15): a need above the authorized budget is
                    # a finding; a derived budget above it while the need fits is a reserve shortfall, reported separately
                    $txt = "invocation '$rk' (suite $sid): the test parameters of $($d.Sources -join ', ') need $($d.NeedSeconds) s for $n adapter(s) at their supported worst case, $($d.DerivedSeconds) s with the $($d.ReservePercent) % reserve of $($d.ReserveOrigin); its budget is $have s"
                    if ($d.NeedSeconds -gt $have) { $out.Add($txt); break }
                    if ($d.DerivedSeconds -gt $have) { $script:TpReserveShortfalls.Add($txt); break }
                }
            }
        }
    }
    return $out.ToArray()
}
$tpMain = @(Get-AvbTestParameterFindings $R $script:CheckoutFiles)   # @(): an empty result is no $null (Write-Check, StrictMode)
Write-Check 'test-parameters' $tpMain
# reserve shortfalls of the real tree: reported, no verdict (#486 Increment 8, Q 2026-12-15: "Bestehende Budgets erhalten,
# technisch nachweisbare Unterdeckungen separat ausweisen")
$tpShortMain = @($script:TpReserveShortfalls)
Write-Host "  RESERVE-SHORTFALL count $($tpShortMain.Count) (derived budget with the suite reserve above the authorized budget, need within it)"
foreach ($x in $tpShortMain) { Write-Host "  RESERVE-SHORTFALL $x" }
# scheduled invocations no mode-specific budget names: reported, no verdict (#486 AC-17 Increment 9)
$tpUncMain = @($script:TpBudgetUncovered)
Write-Host "  BUDGET-UNCOVERED count $($tpUncMain.Count) (scheduled invocation of a program with mode-specific budgets that none of them names)"
foreach ($x in $tpUncMain) { Write-Host "  BUDGET-UNCOVERED $x" }
# Synthetic: fx_app (tests/fx/app.c) scheduled in suite FxSuite (60 s, budgetReservePercent 0 unless given), a
# program-source record of app.c with the operator input env:ZZ_N and the given test parameters; app.c #includes
# app_params.h and uses the given macros.
$tpBad = @()
$tpFx = { param([object[]]$Params, [string]$Use, [switch]$NoInclude, $PerAdapter, [int]$Reserve = 0, [switch]$NoReserve, [object[]]$HeaderParams, [string]$HeaderUse, [string[]]$Schedule)
    $fxb = New-FxSourceBase; $r = $fxb.R; $f = $fxb.F
    $r.suites = @([pscustomobject]@{ id = 'FxSuite'; defaultTimeoutSeconds = 60 })
    if (-not $NoReserve) { $r.suites[0] | Add-Member -NotePropertyName budgetReservePercent -NotePropertyValue $Reserve }
    $v0 = $r.programs[0].invocations[0]; $v0.suiteMemberships = @([pscustomobject]@{ suiteId = 'FxSuite'; disposition = 'scheduled'; order = 1 })
    if ($PerAdapter) { $v0.executionPolicy.perAdapterTimeout = $PerAdapter }
    foreach ($sk in @($Schedule)) { if (-not $sk) { continue }   # further fx_app invocations scheduled in FxSuite (#486 Increment 9)
        $vs = @($r.programs[0].invocations | Where-Object { [string]$_.runnerKey -ceq $sk }); if ($vs.Count -ne 1) { throw "fixture: no invocation '$sk' of fx_app" }
        $vs[0].suiteMemberships = @([pscustomobject]@{ suiteId = 'FxSuite'; disposition = 'scheduled'; order = 2 }) }
    $r.programs += [pscustomobject]@{ id = 'tests/fx/app.c'; kind = 'source'; path = 'tests/fx/app.c'; role = 'program-source'; consumer = $null; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @()
        operatorInputs = @([pscustomobject]@{ input = 'env:ZZ_N'; class = 'OperatorInput'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } }); testParameters = @($Params) }
    $inc = if ($NoInclude) { '' } else { "#include `"app_params.h`"`n" }
    $f['tests/fx/app.c'] = $inc + $f['tests/fx/app.c'].Replace('    return 0;', "    k = (unsigned)($Use);`n    return 0;")
    if ($HeaderParams) {   # test parameters of the shared header fx_cases.h, which app.c #includes (#486 Increment 8)
        $r.programs += [pscustomobject]@{ id = 'tests/fx/fx_cases.h'; kind = 'source'; path = 'tests/fx/fx_cases.h'; role = 'program-source'; consumer = $null; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @(); testParameters = @($HeaderParams) }
        $f['tests/fx/fx_cases.h'] = "#include `"fx_cases_params.h`"`nstatic const unsigned fx_header_use = (unsigned)($HeaderUse);`n" + $f['tests/fx/fx_cases.h']
    }
    return @{ R = $r; F = $f } }
$tpP = { param([string]$Name, [long]$Value, [string]$Unit, $Extra) $o = [ordered]@{ name = $Name; value = $Value; unit = $Unit }; if ($Extra) { foreach ($k in $Extra.Keys) { $o[$k] = $Extra[$k] } }; $o['reason'] = 'fixture'; $o['traceability'] = [pscustomobject]@{ issueRefs = @() }; [pscustomobject]$o }
$cnt = { param([long]$Max) & $tpP 'N' 3 'count' @{ minimum = 1; maximum = $Max; override = 'env:ZZ_N' } }
$useAll = 'AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX + AVB_PARAM_W'
$tpx = @(
    @{ Name = 'parameters-used'; Named = $null; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 2000 'ms' @{ budget = [pscustomobject]@{ scope = 'run'; repeat = 'N' } })) $useAll) },
    @{ Name = 'parameter-unused'; Named = 'AVB_PARAM_W is used nowhere'; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 2000 'ms' @{ budget = [pscustomobject]@{ scope = 'run'; repeat = 'N' } })) 'AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX') },
    @{ Name = 'header-not-included'; Named = 'does not #include "app_params.h"'; Fx = (& $tpFx @((& $cnt 5)) 'AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX' -NoInclude) },
    @{ Name = 'competing-define'; Named = 'defines AVB_PARAM_N itself'; Fx = (& $tpFx @((& $cnt 5)) "AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX);`n#define AVB_PARAM_N 3`n    k = (0") },
    @{ Name = 'undeclared-macro'; Named = 'uses AVB_PARAM_ZZ, which no test parameter'; Fx = (& $tpFx @((& $cnt 5)) 'AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX + AVB_PARAM_ZZ') },
    @{ Name = 'budget-override-maximum-exceeds'; Named = 'need 80 s for 1 adapter(s)'; Fx = (& $tpFx @((& $cnt 40), (& $tpP 'W' 2000 'ms' @{ budget = [pscustomobject]@{ scope = 'run'; repeat = 'N' } })) $useAll) },
    @{ Name = 'budget-alternatives-take-the-longer'; Named = $null; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 55000 'ms' @{ budget = [pscustomobject]@{ scope = 'run'; group = 'stim' } }), (& $tpP 'WQ' 10000 'ms' @{ override = 'env:ZZ_N'; budget = [pscustomobject]@{ scope = 'run'; group = 'stim' } })) "$useAll + AVB_PARAM_WQ") },
    @{ Name = 'budget-scales-per-adapter'; Named = 'need 70 s for 2 adapter(s)'; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 35000 'ms' @{ budget = [pscustomobject]@{ scope = 'adapter' } })) $useAll ([pscustomobject]@{ Seconds = 30; MaxAdapters = 4 })) },
    @{ Name = 'budget-per-adapter-fits'; Named = $null; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 25000 'ms' @{ budget = [pscustomobject]@{ scope = 'adapter' } })) $useAll ([pscustomobject]@{ Seconds = 30; MaxAdapters = 4 })) },
    # the suite's reserve (#486 Increment 7, Q 2026-12-15: 30 %): 50 s need + 30 % = 65 s > 60 s; 46 s + 30 % = 59.8 s -> 60 s fits.
    # The reserve is no acceptance limit (#486 Increment 8, Q 2026-12-15: "Die 30-%-Reserve ist keine autorisierte
    # Abnahmegrenze"): only a need above the authorized budget is a finding; a derived budget above it is a reserve
    # shortfall, reported separately.  61 s need > 60 s is a finding with or without the reserve.
    @{ Name = 'budget-reserve-shortfall-reported'; Named = $null; Shortfall = 'need 50 s for 1 adapter(s) at their supported worst case, 65 s with the 30 % reserve'; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 50000 'ms' @{ budget = [pscustomobject]@{ scope = 'run' } })) $useAll -Reserve 30) },
    @{ Name = 'budget-need-exceeds-with-reserve'; Named = 'need 61 s for 1 adapter(s)'; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 61000 'ms' @{ budget = [pscustomobject]@{ scope = 'run' } })) $useAll -Reserve 30) },
    @{ Name = 'budget-reserve-fits-rounded-up'; Named = $null; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 46000 'ms' @{ budget = [pscustomobject]@{ scope = 'run' } })) $useAll -Reserve 30) },
    # a shared header's test parameters count for every program that #includes it (#486 Increment 8)
    @{ Name = 'header-parameters-count'; Named = 'tests/fx/fx_cases.h need 70 s for 1 adapter(s)'; Fx = (& $tpFx @((& $cnt 5)) 'AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX' -HeaderParams @((& $tpP 'HW' 70000 'ms' @{ budget = [pscustomobject]@{ scope = 'run' } })) -HeaderUse 'AVB_PARAM_HW') },
    @{ Name = 'header-parameters-fit'; Named = $null; Fx = (& $tpFx @((& $cnt 5)) 'AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX' -HeaderParams @((& $tpP 'HW' 50000 'ms' @{ budget = [pscustomobject]@{ scope = 'run' } })) -HeaderUse 'AVB_PARAM_HW') },
    @{ Name = 'header-parameter-header-not-included'; Named = 'tests/fx/fx_cases.h does not #include "fx_cases_params.h"'; Fx = (& { $x = & $tpFx @((& $cnt 5)) 'AVB_PARAM_N + AVB_PARAM_N_MIN + AVB_PARAM_N_MAX' -HeaderParams @((& $tpP 'HW' 1000 'ms' @{})) -HeaderUse 'AVB_PARAM_HW'; $x.F['tests/fx/fx_cases.h'] = $x.F['tests/fx/fx_cases.h'].Replace('#include "fx_cases_params.h"', ''); $x }) },
    @{ Name = 'budget-reserve-missing'; Named = "suite 'FxSuite' declares no budgetReservePercent"; Fx = (& $tpFx @((& $cnt 5), (& $tpP 'W' 2000 'ms' @{ budget = [pscustomobject]@{ scope = 'run' } })) $useAll -NoReserve) },
    # mode-specific counts (#486 AC-17, Increment 9: the budget check covers each selected testcase mode): a duration with
    # budget.invocations counts only for the invocations it names, times their count.  W 20 s x {fx_app.exe 2, --flag 1},
    # V 30 s x {fx_app.exe 1}: fx_app.exe needs 70 s > 60 s (one finding), fx_app.exe --flag 20 s fits.
    @{ Name = 'budget-mode-counts-only-its-invocations'; Named = "invocation 'fx_app.exe' (suite FxSuite): the test parameters of tests/fx/app.c need 70 s for 1 adapter(s)"; Fx = (& $tpFx @((& $cnt 5),
        (& $tpP 'W' 20 's' @{ budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'fx_app.exe' = 2; 'fx_app.exe --flag' = 1 } } }),
        (& $tpP 'V' 30 's' @{ budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'fx_app.exe' = 1 } } })) "$useAll + AVB_PARAM_V" -Schedule 'fx_app.exe --flag') },
    # a scheduled invocation that no mode-specific budget names: its waits are not counted - reported, no verdict
    @{ Name = 'budget-mode-uncovered-reported'; Named = $null; Uncovered = "invocation 'fx_app.exe' (suite FxSuite): no mode-specific budget of tests/fx/app.c names it"; Fx = (& $tpFx @((& $cnt 5),
        (& $tpP 'W' 20 's' @{ budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'fx_app.exe --flag' = 1 } } })) $useAll) },
    # count 0: the invocation is accounted for and does not run the wait - neither counted nor uncovered
    @{ Name = 'budget-mode-zero-accounts-for-it'; Named = $null; Fx = (& $tpFx @((& $cnt 5),
        (& $tpP 'W' 90 's' @{ budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'fx_app.exe' = 0; 'fx_app.exe --flag' = 1 } } })) $useAll) },
    # a mode-specific count of an invocation whose program does not compile the record's file
    @{ Name = 'budget-mode-of-a-foreign-program'; Named = "test parameter W: budget invocations name 'ps1:tests/fx/Test-Fx.ps1', an invocation of program 'tests/fx/Test-Fx.ps1', which does not compile tests/fx/app.c"; Uncovered = "invocation 'fx_app.exe' (suite FxSuite): no mode-specific budget of tests/fx/app.c names it"; Fx = (& $tpFx @((& $cnt 5),
        (& $tpP 'W' 20 's' @{ budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'ps1:tests/fx/Test-Fx.ps1' = 1 } } })) $useAll) }
)
foreach ($x in $tpx) {
    $got = @(Get-AvbTestParameterFindings $x.Fx.R $x.Fx.F)
    if ($null -eq $x.Named) { if ($got.Count) { $tpBad += "$($x.Name): expected no finding, got: $($got -join ' | ')" } }
    elseif (@($got | Where-Object { $_.Contains($x.Named) }).Count -ne 1 -or $got.Count -ne 1) { $tpBad += "$($x.Name): expected exactly one finding naming '$($x.Named)', got: [$($got -join ' | ')]" }
    $sfVar = Get-Variable -Scope Script -Name TpReserveShortfalls -ErrorAction SilentlyContinue   # the separate report of the same call (none expected unless the fixture names one)
    if ($null -eq $sfVar) { $tpBad += "$($x.Name): the checker keeps no reserve-shortfall report"; $sfGot = @() } else { $sfGot = @($sfVar.Value) }
    if (-not $x.Contains('Shortfall')) { if ($sfGot.Count) { $tpBad += "$($x.Name): expected no reserve shortfall, got: $($sfGot -join ' | ')" } }
    elseif (@($sfGot | Where-Object { $_.Contains($x.Shortfall) }).Count -ne 1 -or $sfGot.Count -ne 1) { $tpBad += "$($x.Name): expected exactly one reserve shortfall naming '$($x.Shortfall)', got: [$($sfGot -join ' | ')]" }
    $unVar = Get-Variable -Scope Script -Name TpBudgetUncovered -ErrorAction SilentlyContinue   # the second separate report (#486 Increment 9)
    if ($null -eq $unVar) { $tpBad += "$($x.Name): the checker keeps no budget-uncovered report"; $unGot = @() } else { $unGot = @($unVar.Value) }
    if (-not $x.Contains('Uncovered')) { if ($unGot.Count) { $tpBad += "$($x.Name): expected no uncovered invocation, got: $($unGot -join ' | ')" } }
    elseif (@($unGot | Where-Object { $_.Contains($x.Uncovered) }).Count -ne 1 -or $unGot.Count -ne 1) { $tpBad += "$($x.Name): expected exactly one uncovered invocation naming '$($x.Uncovered)', got: [$($unGot -join ' | ')]" }
    Write-Host ("  test-parameter fixture {0}: {1}" -f $x.Name, $(if ($got.Count) { $got[0] } else { 'no finding' }))
}
# The shared calculation itself (#486 AC-17: "Independent algorithm verification SHALL use controlled synthetic inputs and
# independently calculated expectations"): N count 3 (1..5, env:ZZ_N), W 2 s per run repeated N times, the alternatives
# S 7 s (canonical) and SQ 1.5 s (selected by env:ZZ_Q) per adapter, MaxAdapters 4, reserve 30 %.  Expectations by hand.
if (Get-Command Get-AvbTestDerivedBudget -ErrorAction SilentlyContinue) {
    $dbFx = & $tpFx @((& $cnt 5), (& $tpP 'W' 2000 'ms' @{ budget = [pscustomobject]@{ scope = 'run'; repeat = 'N' } }),
        (& $tpP 'S' 7000 'ms' @{ budget = [pscustomobject]@{ scope = 'adapter'; group = 'stim' } }),
        (& $tpP 'SQ' 1500 'ms' @{ override = 'env:ZZ_Q'; budget = [pscustomobject]@{ scope = 'adapter'; group = 'stim' } })) $useAll ([pscustomobject]@{ Seconds = 30; MaxAdapters = 4 }) -Reserve 30
    $dbR = $dbFx.R; $dbK = [string]$dbR.programs[0].invocations[0].runnerKey
    $dbCases = @(
        @{ Name = 'canonical, 2 adapters'; Env = @{}; N = 2; Need = 20; Derived = 26; Count = 3; COrigin = 'registry'; AOrigin = 'enumerated 2'; S = $true; SQ = $false },
        @{ Name = 'count override in range'; Env = @{ ZZ_N = '4' }; N = 1; Need = 15; Derived = 20; Count = 4; COrigin = 'env:ZZ_N'; AOrigin = 'enumerated 1'; S = $true; SQ = $false },
        @{ Name = 'count override outside its range'; Env = @{ ZZ_N = '9' }; N = 1; Need = 13; Derived = 17; Count = 3; COrigin = 'registry (env:ZZ_N=9 outside 1..5 ignored)'; AOrigin = 'enumerated 1'; S = $true; SQ = $false },
        @{ Name = 'atoi prefix, quick alternative, adapters capped'; Env = @{ ZZ_N = '2x'; ZZ_Q = '1' }; N = 6; Need = 10; Derived = 13; Count = 2; COrigin = 'env:ZZ_N'; AOrigin = 'enumerated 6, at most MaxAdapters 4'; S = $false; SQ = $true },
        @{ Name = 'empty selector, adapters not observed'; Env = @{ ZZ_Q = '' }; N = -1; Need = 34; Derived = 45; Count = 3; COrigin = 'registry'; AOrigin = 'not observed: MaxAdapters 4'; S = $true; SQ = $false },
        @{ Name = 'worst case'; Env = $null; N = 1; Need = 17; Derived = 23; Count = 5; COrigin = 'worst case: maximum of env:ZZ_N'; AOrigin = 'enumerated 1'; S = $true; SQ = $false }
    )
    foreach ($c in $dbCases) {
        try {
            $d = if ($null -eq $c.Env) { Get-AvbTestDerivedBudget -Registry $dbR -RunnerKey $dbK -Suite FxSuite -AdapterCount $c.N -WorstCase -Files $dbFx.F }
                 else { Get-AvbTestDerivedBudget -Registry $dbR -RunnerKey $dbK -Suite FxSuite -AdapterCount $c.N -Environment $c.Env -Files $dbFx.F }
            $row = @{}; foreach ($x in @($d.Parameters)) { $row[$x.Name] = $x }
            $got = "need $($d.NeedSeconds) derived $($d.DerivedSeconds) N $($row['N'].Value) [$($row['N'].Origin)] adapters [$($d.AdapterOrigin)] S $($row['S'].Counted) SQ $($row['SQ'].Counted) reserve $($d.ReservePercent)"
            $want = "need $($c.Need) derived $($c.Derived) N $($c.Count) [$($c.COrigin)] adapters [$($c.AOrigin)] S $($c.S) SQ $($c.SQ) reserve 30"
            if ($got -cne $want) { $tpBad += "derived budget '$($c.Name)': got <$got>, expected <$want>" }
            Write-Host "  derived-budget fixture $($c.Name): $got"
        } catch { $tpBad += "derived budget '$($c.Name)': threw $($_.Exception.Message)" }
    }
    # refusals: neither environment nor worst case; an override no executor can resolve; no reserve; no duration -> no budget
    $refuse = @(
        @{ Name = 'no mode'; Want = 'give -Environment'; Do = { Get-AvbTestDerivedBudget -Registry $dbR -RunnerKey $dbK -Suite FxSuite } },
        @{ Name = 'non-environment override'; Want = 'is no environment variable'; Do = { $c2 = & $tpFx @((& $tpP 'N' 3 'count' @{ minimum = 1; maximum = 5; override = 'arg:--n' }), (& $tpP 'W' 2000 'ms' @{ budget = [pscustomobject]@{ scope = 'run'; repeat = 'N' } })) $useAll -Reserve 30; Get-AvbTestDerivedBudget -Registry $c2.R -RunnerKey $dbK -Suite FxSuite -Environment @{} -Files $c2.F } },
        @{ Name = 'no closure input'; Want = 'give -RepoRoot or -Files'; Do = { Get-AvbTestDerivedBudget -Registry $dbR -RunnerKey $dbK -Suite FxSuite -WorstCase } },
        @{ Name = 'unknown invocation'; Want = "no invocation 'zz_none.exe'"; Do = { Get-AvbTestDerivedBudget -Registry $dbR -RunnerKey 'zz_none.exe' -Suite FxSuite -WorstCase -Files $dbFx.F } }
    )
    foreach ($c in $refuse) { $msg = $null; try { $null = & $c.Do } catch { $msg = $_.Exception.Message }; if ($null -eq $msg -or -not $msg.Contains($c.Want)) { $tpBad += "derived budget refusal '$($c.Name)': expected a refusal naming '$($c.Want)', got '$msg'" } }
    try {
        $dnFx = & $tpFx @((& $cnt 5)) $useAll -NoReserve; $dn = Get-AvbTestDerivedBudget -Registry $dnFx.R -RunnerKey $dbK -Suite FxSuite -WorstCase -Files $dnFx.F
        if ($null -ne $dn.DerivedSeconds -or $dn.NeedSeconds -ne 0) { $tpBad += "derived budget without durations: need $($dn.NeedSeconds), derived '$($dn.DerivedSeconds)', expected 0 and none" }
    } catch { $tpBad += "derived budget without durations: threw $($_.Exception.Message)" }
    # mode-specific counts (#486 AC-17 Increment 9), expectations by hand: W 20 s run {fx_app.exe 2, fx_app.exe --flag 1, sub 0},
    # S 5 s per adapter {fx_app.exe 1}, X 9 s run {'FX_APP.EXE sub' 1} (another spelling: no runnerKey, counts for nothing),
    # P 4 s per adapter without invocations (every mode); 3 adapters, reserve 30 %.
    try {
        $mFx = & $tpFx @((& $cnt 5), (& $tpP 'W' 20 's' @{ budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'fx_app.exe' = 2; 'fx_app.exe --flag' = 1; 'fx_app.exe sub' = 0 } } }),
            (& $tpP 'S' 5 's' @{ budget = [pscustomobject]@{ scope = 'adapter'; invocations = [pscustomobject]@{ 'fx_app.exe' = 1 } } }),
            (& $tpP 'X' 9 's' @{ budget = [pscustomobject]@{ scope = 'run'; invocations = [pscustomobject]@{ 'FX_APP.EXE sub' = 1 } } }),
            (& $tpP 'P' 4 's' @{ budget = [pscustomobject]@{ scope = 'adapter' } })) $useAll ([pscustomobject]@{ Seconds = 30; MaxAdapters = 4 }) -Reserve 30
        foreach ($mc in @(@{ K = 'fx_app.exe'; Want = 'need 67 derived 88 W True S True X False P True' }, @{ K = 'fx_app.exe --flag'; Want = 'need 32 derived 42 W True S False X False P True' },
                          @{ K = 'fx_app.exe sub'; Want = 'need 12 derived 16 W False S False X False P True' })) {
            $d = Get-AvbTestDerivedBudget -Registry $mFx.R -RunnerKey $mc.K -Suite FxSuite -AdapterCount 3 -WorstCase -Files $mFx.F
            $row = @{}; foreach ($x in @($d.Parameters)) { $row[$x.Name] = $x }
            $got = "need $($d.NeedSeconds) derived $($d.DerivedSeconds) W $($row['W'].Counted) S $($row['S'].Counted) X $($row['X'].Counted) P $($row['P'].Counted)"
            if ($got -cne $mc.Want) { $tpBad += "derived budget mode '$($mc.K)': got <$got>, expected <$($mc.Want)>" }
            Write-Host "  derived-budget mode fixture $($mc.K): $got"
        }
    } catch { $tpBad += "derived budget modes: threw $($_.Exception.Message)" }
} else { $tpBad += 'derived budget: Get-AvbTestDerivedBudget missing in the shared reader' }
# A PowerShell test script's own test parameters (#486 Increment 8, G0b): the script reads them through the shared reader
# (Get-AvbTestScriptParameters) and uses every declared name; controlled files, expectations written by hand.
$spFx = { param([string]$Text, [string[]]$Names)
    $fxb = New-FxSourceBase; $r = $fxb.R; $f = $fxb.F
    $r.programs += [pscustomobject]@{ id = 'tests/fx/run.ps1'; kind = 'script'; script = 'tests/fx/run.ps1'; invocations = @()
        testParameters = @(foreach ($n in $Names) { [pscustomobject][ordered]@{ name = $n; value = 7; unit = 's'; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() } } }) }
    $f['tests/fx/run.ps1'] = $Text
    return @{ R = $r; F = $f } }
$spRead = "`$tp = Get-AvbTestScriptParameters -Script 'tests/fx/run.ps1' -RepoRoot `$repoRoot`n"
$spx = @(
    @{ Name = 'script-parameters-used'; Named = $null; Fx = (& $spFx ($spRead + "`$a = `$tp['ZZ_A']`n`$b = `$tp['ZZ_B']`n") @('ZZ_A', 'ZZ_B')) },
    @{ Name = 'script-parameter-unused'; Named = "test parameter ZZ_B is used nowhere in tests/fx/run.ps1"; Fx = (& $spFx ($spRead + "`$a = `$tp['ZZ_A']`n") @('ZZ_A', 'ZZ_B')) },
    @{ Name = 'script-without-reader'; Named = 'tests/fx/run.ps1 does not read its test parameters through Get-AvbTestScriptParameters'; Fx = (& $spFx "`$a = 7 # ZZ_A`n" @('ZZ_A')) },
    @{ Name = 'script-undeclared-name'; Named = "tests/fx/run.ps1 reads test parameter ZZ_C, which its record does not declare"; Fx = (& $spFx ($spRead + "`$a = `$tp['ZZ_A']`n`$c = `$tp['ZZ_C']`n") @('ZZ_A')) }
)
foreach ($x in $spx) {
    try { $got = @(Get-AvbTestParameterFindings $x.Fx.R $x.Fx.F) } catch { $tpBad += "$($x.Name): threw $($_.Exception.Message)"; continue }
    if ($null -eq $x.Named) { if ($got.Count) { $tpBad += "$($x.Name): expected no finding, got: $($got -join ' | ')" } }
    elseif (@($got | Where-Object { $_.Contains($x.Named) }).Count -ne 1 -or $got.Count -ne 1) { $tpBad += "$($x.Name): expected exactly one finding naming '$($x.Named)', got: [$($got -join ' | ')]" }
    Write-Host ("  script-parameter fixture {0}: {1}" -f $x.Name, $(if ($got.Count) { $got[0] } else { 'no finding' }))
}
# the reader itself on a controlled model: the values of the script's own record; refusals name their reason
if (Get-Command Get-AvbTestScriptParameters -ErrorAction SilentlyContinue) {
    $sr = (& $spFx '' @('ZZ_A', 'ZZ_B')).R; $sr.programs[-1].testParameters[1].value = 11
    try { $sv = Get-AvbTestScriptParameters -Script 'tests\fx\run.ps1' -Registry $sr; $svt = (@($sv.Keys | ForEach-Object { "$_=$($sv[$_])" }) -join ',')
          if ($svt -cne 'ZZ_A=7,ZZ_B=11') { $tpBad += "script reader: got <$svt>, expected <ZZ_A=7,ZZ_B=11>" } } catch { $tpBad += "script reader: threw $($_.Exception.Message)" }
    foreach ($c in @(@{ S = 'tests/fx/none.ps1'; Want = "no script record 'tests/fx/none.ps1'" }, @{ S = 'tests/fx/app.c'; Want = "no script record 'tests/fx/app.c'" })) {
        $msg = $null; try { $null = Get-AvbTestScriptParameters -Script $c.S -Registry $sr } catch { $msg = $_.Exception.Message }
        if ($null -eq $msg -or -not $msg.Contains($c.Want)) { $tpBad += "script reader refusal: expected '$($c.Want)', got '$msg'" } }
    $sr2 = (& $spFx '' @('ZZ_A')).R; $sr2.programs[-1].testParameters[0] | Add-Member -NotePropertyName override -NotePropertyValue 'env:ZZ'
    $msg = $null; try { $null = Get-AvbTestScriptParameters -Script 'tests/fx/run.ps1' -Registry $sr2 } catch { $msg = $_.Exception.Message }
    if ($null -eq $msg -or -not $msg.Contains("override")) { $tpBad += "script reader refusal: an override is not resolved for scripts and must be refused, got '$msg'" }
    # the shared budget calculation for a script program (its own record, no compiled closure): 20 s per run, reserve 30 %
    # -> need 20 s, derived ceiling(26) = 26 s, source the script (by hand)
    try {
        $sb = (& $spFx '' @('ZZ_A')).R; $sb.suites = @([pscustomobject]@{ id = 'FxSuite'; defaultTimeoutSeconds = 60; budgetReservePercent = 30 })
        $sbp = $sb.programs[-1]; $sbp.testParameters[0].value = 20; $sbp.testParameters[0] | Add-Member -NotePropertyName budget -NotePropertyValue ([pscustomobject]@{ scope = 'run' })
        $sbp.invocations = @([pscustomobject]@{ id = 'ps1:tests/fx/run.ps1'; runnerKey = 'ps1:tests/fx/run.ps1'; arguments = @(); suiteMemberships = @([pscustomobject]@{ suiteId = 'FxSuite'; disposition = 'scheduled'; order = 1 }); executionPolicy = [pscustomobject]@{ safetyClass = 'Safe'; fixedTimeoutSeconds = $null; perAdapterTimeout = $null } })
        $sd = Get-AvbTestDerivedBudget -Registry $sb -RunnerKey 'ps1:tests/fx/run.ps1' -Suite FxSuite -WorstCase -Closure ([string[]]@())
        $sdt = "need $($sd.NeedSeconds) derived $($sd.DerivedSeconds) sources $(@($sd.Sources) -join ',')"
        if ($sdt -cne 'need 20 derived 26 sources tests/fx/run.ps1') { $tpBad += "script derived budget: got <$sdt>, expected <need 20 derived 26 sources tests/fx/run.ps1>" }
        Write-Host "  script derived-budget fixture: $sdt"
    } catch { $tpBad += "script derived budget: threw $($_.Exception.Message)" }
} else { $tpBad += 'script reader: Get-AvbTestScriptParameters missing in the shared reader' }
# The compiled closure (Get-AvbTestSourceClosure, #486 Increment 8) on controlled files, expectation written by hand:
# a.c includes "sub/b.h" (its own directory) and "c.h" (found through -I inc); b.h includes "../d.h" (relative to sub/);
# an angle-bracket include, an include inside no directive position and a missing file are not followed.
if (Get-Command Get-AvbTestSourceClosure -ErrorAction SilentlyContinue) {
    $clF = [ordered]@{
        'tests/zz/a.c' = "#include <windows.h>`n#include `"sub/b.h`"`n  #  include `"c.h`"`nint x; /* x #include `"never.h`" */`n#include `"missing.h`"`n"
        'tests/zz/sub/b.h' = "#include `"../d.h`"`n"; 'tests/zz/inc/c.h' = "/* c */`n"; 'tests/zz/d.h' = "#include `"sub/b.h`"`n"; 'tests/zz/never.h' = ''; 'tests/zz/other.c' = '' }
    $clGot = [string[]](Get-AvbTestSourceClosure -Sources @('tests\zz\a.c') -Includes '-I tests/zz/inc' -Files $clF)   # the array is returned as one object
    $clWant = @('tests/zz/a.c', 'tests/zz/sub/b.h', 'tests/zz/inc/c.h', 'tests/zz/d.h')
    if (($clGot -join '|') -cne ($clWant -join '|')) { $tpBad += "closure: [$($clGot -join ', ')], expected [$($clWant -join ', ')]" }
    $clNo = [string[]](Get-AvbTestSourceClosure -Sources @('tests/zz/a.c') -Files $clF)   # without -I inc: c.h is not reached
    if ($clNo -contains 'tests/zz/inc/c.h') { $tpBad += "closure: c.h reached without its -I directory: [$($clNo -join ', ')]" }
} else { $tpBad += 'closure: Get-AvbTestSourceClosure missing in the shared reader' }
# The compiled closure of an nmake target (#486 AC-16: its test parameters reach the makefile build too): the sources its
# makefile compiles - every .c/.cpp token after the makefile's own NAME=value macros, from the makefile's folder - and
# what they #include, also through the makefile's /I directories.  Expectation written by hand: CRLF lines (as the
# repository's makefiles), CFLAGS appended by a second definition that names itself; SRC names main.cpp and helper.c;
# main.cpp includes "loc.h" (its folder) and "inc/r.h" (found through /I$(ROOT), ROOT = the repository root three
# folders up); the .obj is no source; other.c is named nowhere.
if (Get-Command Get-AvbTestProgramClosure -ErrorAction SilentlyContinue) {
    $mkF = [ordered]@{
        'tests/zz/mk/Makefile.mak' = "ROOT=..\..\..`r`nOUTDIR=`$(ROOT)\build\x`r`nCFLAGS=/nologo /I`$(ROOT)`r`nCFLAGS=`$(CFLAGS) /I.`r`nSRC=main.cpp helper.c`r`nOBJS=`$(OUTDIR)\main.obj`r`n`$(OUTDIR)\main.obj: `$(SRC)`r`n`t`$(CC) `$(CFLAGS) /c `$(SRC)`r`n"
        'tests/zz/mk/main.cpp' = "#include `"loc.h`"`n#include `"inc/r.h`"`n"; 'tests/zz/mk/loc.h' = ''; 'tests/zz/mk/helper.c' = ''; 'tests/zz/mk/other.c' = ''; 'inc/r.h' = '' }
    $mkProg = [pscustomobject]@{ id = 'zz_mk'; build = [pscustomobject]@{ targets = @([pscustomobject]@{ id = 'zz_mk'; properties = [pscustomobject]@{ Name = 'zz_mk'; Type = 'nmake'; Makefile = 'tests/zz/mk/Makefile.mak' } }) } }
    try {
        $mkGot = [string[]](Get-AvbTestProgramClosure -Program $mkProg -Files $mkF)
        $mkWant = @('tests/zz/mk/main.cpp', 'tests/zz/mk/helper.c', 'tests/zz/mk/loc.h', 'inc/r.h')
        if (($mkGot -join '|') -cne ($mkWant -join '|')) { $tpBad += "nmake closure: [$($mkGot -join ', ')], expected [$($mkWant -join ', ')]" }
    } catch { $tpBad += "nmake closure: threw $($_.Exception.Message)" }
    # a makefile that is no file of the checkout: the closure cannot be known, the call throws (no silent empty closure)
    $mkGone = [pscustomobject]@{ id = 'zz_gone'; build = [pscustomobject]@{ targets = @([pscustomobject]@{ id = 'zz_gone'; properties = [pscustomobject]@{ Name = 'zz_gone'; Type = 'nmake'; Makefile = 'tests/zz/none/Makefile.mak' } }) } }
    $mkThrew = $false; try { $null = Get-AvbTestProgramClosure -Program $mkGone -Files $mkF } catch { $mkThrew = $_.Exception.Message -match 'tests/zz/none/Makefile\.mak' }
    if (-not $mkThrew) { $tpBad += 'nmake closure: a missing makefile did not throw with its path' }
} else { $tpBad += 'nmake closure: Get-AvbTestProgramClosure missing in the shared reader' }
# One generated header per file: two program-source records with test parameters and one stem are refused (registry-schema).
$dupR = (Read-AvbTestRegistry -Path $RegistryPath).Registry
$dupSrc = @($dupR.programs | Where-Object { $_.kind -eq 'source' -and [string]$_.role -ceq 'program-source' -and $_.PSObject.Properties['testParameters'] })
if (-not $dupSrc.Count) { $tpBad += 'duplicate header: no program-source record with test parameters (coverage not established)' }
else {
    $dupPath = 'tests/zz_other_dir/' + [System.IO.Path]::GetFileName(([string]$dupSrc[0].path).Replace('\', '/'))
    $dupR.programs += [pscustomobject]@{ id = $dupPath; kind = 'source'; path = $dupPath; role = 'program-source'; consumer = $null; reason = 'fixture'; traceability = [pscustomobject]@{ issueRefs = @() }; invocations = @(); testParameters = @($dupSrc[0].testParameters) }
    $dupRes = Test-AvbTestRegistry $dupR
    if (-not @($dupRes['registry-schema'] | Where-Object { $_.Contains("program '$dupPath': its generated header") -and $_.Contains("is also the header of '$([string]$dupSrc[0].id)'") }).Count) { $tpBad += "duplicate header: not refused: [$(@($dupRes['registry-schema']) -join ' | ')]" }
}
# the generated header of parameters-used, against an independently written expectation
if (Get-Command Get-AvbTestParameterHeader -ErrorAction SilentlyContinue) {
    $h = Get-AvbTestParameterHeader -Registry $tpx[0].Fx.R -Source 'tests/fx/app.c'
    $wantLines = @('#define AVB_PARAM_N 3', '#define AVB_PARAM_N_MIN 1', '#define AVB_PARAM_N_MAX 5', '#define AVB_PARAM_W 2000')
    if ($null -eq $h -or $h.FileName -cne 'app_params.h') { $tpBad += "generator: header of tests/fx/app.c is '$($h.FileName)', expected 'app_params.h'" }
    else { $gotLines = @(($h.Text -split "`r?`n") | Where-Object { $_ -like '#define AVB_PARAM_*' }); if (($gotLines -join '|') -cne ($wantLines -join '|')) { $tpBad += "generator: [$($gotLines -join ' | ')], expected [$($wantLines -join ' | ')]" } }
    if ($null -ne (Get-AvbTestParameterHeader -Registry $tpx[0].Fx.R -Source 'tests/fx/zz_none.c')) { $tpBad += 'generator: a header for a file without test parameters' }
} else { $tpBad += 'generator: Get-AvbTestParameterHeader missing in the shared reader' }
Write-Check 'test-parameters-fixtures' $tpBad
# Real tree (#486 AC-17: "Changing a canonical test parameter SHALL propagate to every affected consumer"; Q 2026-12-15:
# "Verify propagation through registry mutation tests ... budget consistency for supported overrides, including
# TC_CYCLES"): the first record (by path) with an operator-overridable count that repeats declared durations, on copies of
# the registry -
#   (a) its value + 1 (inside its range): the generated header defines the new value, the old one no longer, and
#       test-parameters stays clean;
#   (b) its maximum 1000: test-parameters names the budget of every scheduled invocation building the file, with the need
#       calculated here independently: ceil(1000 x the sum of the durations that repeat with it, in seconds).
$tpr = @()
$tpRec = $null; $tpCnt = $null
foreach ($rec in @($R.programs | Where-Object { $_.kind -eq 'source' -and [string]$_.role -ceq 'program-source' -and $null -ne $_.PSObject.Properties['testParameters'] } | Sort-Object { [string]$_.path })) {
    foreach ($c in @($rec.testParameters | Where-Object { [string]$_.unit -ceq 'count' -and $null -ne $_.PSObject.Properties['override'] -and $null -ne $_.PSObject.Properties['maximum'] })) {
        if (@($rec.testParameters | Where-Object { $null -ne $_.PSObject.Properties['budget'] -and [string]$_.budget.PSObject.Properties['repeat'].Value -ceq [string]$c.name }).Count) { $tpRec = $rec; $tpCnt = $c; break }
    }
    if ($tpRec) { break }
}
if ($tpMain.Count) { $tpr += 'not run: test-parameters has findings on the checkout' }
elseif ($null -eq $tpRec) { $tpr += 'no program-source record declares an operator-overridable count that repeats declared durations (coverage not established)' }
else {
    $path = [string]$tpRec.path; $nm = [string]$tpCnt.name; $v0 = [long]$tpCnt.value
    $pick = { param($Reg) $x = @($Reg.programs | Where-Object { $_.kind -eq 'source' -and [string]$_.path -ceq $path })[0]; @($x.testParameters | Where-Object { [string]$_.name -ceq $nm })[0] }
    # (a)
    $cA = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $tA = & $pick $cA
    $v1 = if ($v0 + 1 -le [long]$tpCnt.maximum) { $v0 + 1 } else { $v0 - 1 }; $tA.value = $v1
    $h0 = (Get-AvbTestParameterHeader -Registry $R -Source $path).Text; $h1 = (Get-AvbTestParameterHeader -Registry $cA -Source $path).Text
    if ($h0 -cnotmatch "(?m)^#define AVB_PARAM_$nm $v0\r?$") { $tpr += "(a) the checkout's header does not define AVB_PARAM_$nm $v0" }
    if ($h1 -cnotmatch "(?m)^#define AVB_PARAM_$nm $v1\r?$" -or $h1 -cmatch "(?m)^#define AVB_PARAM_$nm $v0\r?$") { $tpr += "(a) after value $v0 -> $v1 the header does not define AVB_PARAM_$nm $v1 alone" }
    $fA = @(Get-AvbTestParameterFindings $cA $script:CheckoutFiles); if ($fA.Count) { $tpr += "(a) findings: $($fA -join ' | ')" }
    # (b)
    $cB = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $tB = & $pick $cB; $tB.maximum = 1000
    $perUnit = 0.0; foreach ($d in @($tpRec.testParameters | Where-Object { $null -ne $_.PSObject.Properties['budget'] -and [string]$_.budget.PSObject.Properties['repeat'].Value -ceq $nm })) { $perUnit += $(if ([string]$d.unit -ceq 'ms') { [long]$d.value / 1000.0 } else { [double][long]$d.value }) }
    $needB = [int][Math]::Ceiling(1000 * $perUnit)   # the durations that repeat at the maximum 1000, in whole seconds (they are whole on the tree)
    $fB = @(Get-AvbTestParameterFindings $cB $script:CheckoutFiles)
    $hitB = @($fB | Where-Object { $_.Contains("the test parameters of $path need $needB s") })
    if (-not $hitB.Count) { $tpr += "(b) maximum 1000: no finding names a need of $needB s: [$($fB -join ' | ')]" }
    foreach ($h in $hitB) {   # the reserve of the finding's suite, applied here independently: ceiling(need x (100 + p) / 100)
        if ($h -notmatch '\(suite (\w+)\)') { $tpr += "(b) finding names no suite: $h"; continue }
        $sx = @($R.suites | Where-Object { [string]$_.id -ceq $Matches[1] })[0]; $px = [int]$sx.budgetReservePercent
        $dx = [int][Math]::Ceiling([decimal]$needB * (100 + $px) / 100)
        if (-not $h.Contains(", $dx s with the $px % reserve")) { $tpr += "(b) finding does not name the derived $dx s ($px % reserve of suite $($sx.id)): $h" }
    }
    if (-not $tpr.Count) { Write-Host "  real-tree test-parameter fixture ($nm of $path): value $v0 -> $v1 propagates to the generated header; maximum 1000 -> need $needB s (+ reserve) exceeds the budget ($($fB.Count) invocation(s))" }
}
Write-Check 'test-parameters-real-tree' $tpr

# ---------------------------------------------------------------------------------------------------------------------
# Registry editor contract (#486 addendum 7447283608, "Registry authoring/editor contract"; regression acceptance:
# "editor round-trip/idempotence/error behavior").  The shared implementation (ConvertTo-AvbTestRegistryJson,
# Update-AvbTestRegistry in tools/lib/AvbTestRegistry.ps1) on copies of the registry in a temporary directory; unrelated
# records are compared with PowerShell's own ConvertTo-Json (independent of the editor's serializer).
# ---------------------------------------------------------------------------------------------------------------------
$edBad = @()
if (-not (Get-Command Update-AvbTestRegistry -ErrorAction SilentlyContinue) -or -not (Get-Command ConvertTo-AvbTestRegistryJson -ErrorAction SilentlyContinue)) {
    $edBad += 'the shared reader (tools/lib/AvbTestRegistry.ps1) has no Update-AvbTestRegistry / ConvertTo-AvbTestRegistryJson'
} else {
    $edDir = Join-Path $env:TEMP ("avb_registry_editor_{0}" -f [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Force -Path $edDir | Out-Null
    try {
        $origText = [System.IO.File]::ReadAllText($RegistryPath, [System.Text.Encoding]::UTF8)
        $edNl = if ($origText.Contains("`r`n")) { "`r`n" } else { "`n" }
        $newCopy = { param([string]$Name) $pth = Join-Path $edDir $Name; [System.IO.File]::WriteAllText($pth, $origText, (New-Object System.Text.UTF8Encoding($false))); $pth }
        $same = { param([string]$Pth) [System.IO.File]::ReadAllText($Pth, [System.Text.Encoding]::UTF8) -ceq $origText }
        $leftovers = { @(Get-ChildItem -LiteralPath $edDir -Filter '*.tmp-*' -ErrorAction SilentlyContinue).Count }
        $cjs = { param($o) $o | ConvertTo-Json -Depth 30 -Compress }
        $throws = { param([scriptblock]$Do, [string]$Want) $m = $null; try { $null = & $Do } catch { $m = $_.Exception.Message }; if ($null -eq $m) { 'no refusal' } elseif (-not $m.Contains($Want)) { "refusal without '$Want': $m" } else { $null } }
        # E1 deterministic serialization: the checkout's file is its own canonical form
        if ((ConvertTo-AvbTestRegistryJson -Model $R -NewLine $edNl) -cne $origText) { $edBad += 'E1 round trip: ConvertTo-AvbTestRegistryJson of the checkout registry differs from the file' }
        # pick the first program-source record (generic) as target
        $tgt = @($R.programs | Where-Object { $_.kind -eq 'source' -and [string]$_.role -ceq 'program-source' })[0]
        $tid = [string]$tgt.id
        # E2 no-op update: nothing written, bytes unchanged
        $c2 = & $newCopy 'e2.json'; $u2 = Update-AvbTestRegistry -Path $c2 -ProgramId $tid -Update { param($rec) }
        if ($u2.Changed -or -not (& $same $c2)) { $edBad += "E2 no-op update: changed=$($u2.Changed), bytes unchanged=$(& $same $c2)" }
        # E3 targeted update: only the target changes; every other program and the suites are unchanged (independent serializer)
        $c3 = & $newCopy 'e3.json'
        $u3 = Update-AvbTestRegistry -Path $c3 -ProgramId $tid -Update { param($rec) $rec.reason = "$($rec.reason) (editor fixture)" }
        $m3 = (Read-AvbTestRegistry -Path $c3).Registry
        if (-not $u3.Changed) { $edBad += 'E3 targeted update: reported unchanged' }
        $diffIds = @(for ($i = 0; $i -lt @($R.programs).Count; $i++) { if ((& $cjs @($R.programs)[$i]) -cne (& $cjs @($m3.programs)[$i])) { [string]@($R.programs)[$i].id } })
        if (($diffIds -join '|') -cne $tid) { $edBad += "E3 targeted update: changed records [$($diffIds -join ', ')], expected only '$tid'" }
        if ((& $cjs $R.suites) -cne (& $cjs $m3.suites)) { $edBad += 'E3 targeted update: the suites changed' }
        if ([string](@($m3.programs | Where-Object { [string]$_.id -ceq $tid })[0].reason) -cne "$($tgt.reason) (editor fixture)") { $edBad += 'E3 targeted update: the new value was not written' }
        # E4 idempotence: the same update again on its result changes nothing (the value is already set)
        $u4 = Update-AvbTestRegistry -Path $c3 -ProgramId $tid -Update { param($rec) $rec.reason = "$($tgt.reason) (editor fixture)" }
        if ($u4.Changed) { $edBad += 'E4 idempotence: a repeated update rewrote the file' }
        # E5 invalid update (an unknown suite): refused, prior file unchanged, no temporary file left
        $c5 = & $newCopy 'e5.json'
        $vk = @($R.programs | ForEach-Object { @($_.invocations) } | Where-Object { $null -ne $_ -and @($_.suiteMemberships).Count })[0]
        $vp = @($R.programs | Where-Object { @($_.invocations | Where-Object { $null -ne $_ -and [string]$_.runnerKey -ceq [string]$vk.runnerKey }).Count })[0]
        $w5 = & $throws { Update-AvbTestRegistry -Path $c5 -ProgramId ([string]$vp.id) -RunnerKey ([string]$vk.runnerKey) -Update { param($rec) @($rec.suiteMemberships)[0].suiteId = 'ZzNoSuite' } } 'is invalid'
        if ($w5) { $edBad += "E5 invalid update: $w5" }
        if (-not (& $same $c5)) { $edBad += 'E5 invalid update: the prior file was replaced' }
        # E6 the update receives its target only (no other record is reachable); a target that takes another program's id
        # is a cross-reference violation and refused, the file unchanged
        $c6 = & $newCopy 'e6.json'; $otherId = [string]@($R.programs | Where-Object { [string]$_.id -cne $tid })[0].id
        $argc = -1; $null = Update-AvbTestRegistry -Path $c6 -ProgramId $tid -Update { $script:edArgc = $args.Count }
        if ($script:edArgc -ne 1) { $edBad += "E6 the update received $($script:edArgc) arguments, expected its target only" }
        $w6 = & $throws { Update-AvbTestRegistry -Path $c6 -ProgramId $tid -Update { param($rec) $rec.id = $otherId } } 'is invalid'
        if ($w6) { $edBad += "E6 duplicate id: $w6" }
        if (-not (& $same $c6)) { $edBad += 'E6 duplicate id: the prior file was replaced' }
        # E8 unknown target and an ambiguous call: refused
        $c8 = & $newCopy 'e8.json'
        foreach ($w8 in @((& $throws { Update-AvbTestRegistry -Path $c8 -ProgramId 'zz/no-such-program' -Update { param($rec) } } "no program 'zz/no-such-program'"),
                          (& $throws { Update-AvbTestRegistry -Path $c8 -Update { param($rec) } } 'give exactly one target'))) { if ($w8) { $edBad += "E8 target: $w8" } }
        # E9 a new record after a given program, then its duplicate (refused)
        $c9 = & $newCopy 'e9.json'
        $np = [ordered]@{ id = 'tests/zz_editor_fixture.md'; kind = 'source'; path = 'tests/zz_editor_fixture.md'; role = 'documentation'; consumer = $null; reason = 'editor fixture'; traceability = [ordered]@{ issueRefs = @('#486') }; invocations = @() }
        $u9 = $null; try { $u9 = Update-AvbTestRegistry -Path $c9 -NewProgram $np -AfterProgramId $tid } catch { $edBad += "E9 new record: refused: $($_.Exception.Message)" }
        if ($u9) {
            $m9 = (Read-AvbTestRegistry -Path $c9).Registry; $ids9 = @($m9.programs | ForEach-Object { [string]$_.id }); $at = [array]::IndexOf($ids9, $tid)
            if ($at -lt 0 -or $ids9[$at + 1] -cne 'tests/zz_editor_fixture.md' -or $ids9.Count -ne @($R.programs).Count + 1) { $edBad += "E9 new record: not inserted after '$tid'" }
            $w9 = & $throws { Update-AvbTestRegistry -Path $c9 -NewProgram $np } 'exists already'; if ($w9) { $edBad += "E9 duplicate record: $w9" }
        }
        # E10 an invalid current file is never edited
        $c10 = Join-Path $edDir 'e10.json'; [System.IO.File]::WriteAllText($c10, $origText.Substring(0, $origText.Length - 3), (New-Object System.Text.UTF8Encoding($false)))
        $b10 = [System.IO.File]::ReadAllBytes($c10)
        $w10 = & $throws { Update-AvbTestRegistry -Path $c10 -ProgramId $tid -Update { param($rec) $rec.reason = 'x' } } 'is invalid and is not edited'
        if ($w10) { $edBad += "E10 invalid file: $w10" }
        if ([Convert]::ToBase64String([System.IO.File]::ReadAllBytes($c10)) -cne [Convert]::ToBase64String($b10)) { $edBad += 'E10 invalid file: it was changed' }
        # E12 the root section adapterTypes (DES-C-TEST-011 section 9.2) is set as a whole: programs and suites stay unchanged;
        # an invalid section is refused and the file stays unchanged
        # both paths: a copy that has the section (replaced) and one without it (added)
        $sec = [ordered]@{ priorityClasses = @([ordered]@{ id = 'HI'; failureMakesCiRed = $true }); types = @([ordered]@{ id = 'TA'; priority = 'HI'; devices = @('INTEL_DEV_I226_V') }) }
        $bare = (Read-AvbTestRegistry -Path $RegistryPath).Registry; $null = $bare.PSObject.Properties.Remove('adapterTypes')
        $c12n = Join-Path $edDir 'e12n.json'; [System.IO.File]::WriteAllText($c12n, (ConvertTo-AvbTestRegistryJson -Model $bare -NewLine $edNl), (New-Object System.Text.UTF8Encoding($false)))
        foreach ($c12 in @((& $newCopy 'e12.json'), $c12n)) {
            $u12 = $null; try { $u12 = Update-AvbTestRegistry -Path $c12 -AdapterTypes $sec } catch { $edBad += "E12 adapterTypes ($(Split-Path -Leaf $c12)): refused: $($_.Exception.Message)" }
            if (-not $u12) { continue }
            $m12 = (Read-AvbTestRegistry -Path $c12).Registry
            if (-not $u12.Changed -or $null -eq $m12.PSObject.Properties['adapterTypes'] -or (& $cjs $m12.adapterTypes) -cne (& $cjs $sec)) { $edBad += "E12 adapterTypes ($(Split-Path -Leaf $c12)): section not written as given (changed=$($u12.Changed))" }
            if ((& $cjs $m12.programs) -cne (& $cjs $R.programs) -or (& $cjs $m12.suites) -cne (& $cjs $R.suites)) { $edBad += "E12 adapterTypes ($(Split-Path -Leaf $c12)): programs or suites changed" }
        }
        $c12b = & $newCopy 'e12b.json'
        $bad = [ordered]@{ priorityClasses = $sec.priorityClasses; types = @($sec.types[0], [ordered]@{ id = 'TB'; priority = 'HI'; devices = @('INTEL_DEV_I226_V') }) }
        $w12 = & $throws { Update-AvbTestRegistry -Path $c12b -AdapterTypes $bad } 'is invalid'
        if ($w12) { $edBad += "E12 invalid adapterTypes: $w12" }
        if (-not (& $same $c12b)) { $edBad += 'E12 invalid adapterTypes: the prior file was replaced' }
        if ((& $leftovers) -ne 0) { $edBad += "temporary files left behind: $(& $leftovers)" }
        # E11 the update operation carries no registration data of its own: no program id, runnerKey or suite id of the
        # registry appears as a string literal in the editor functions
        $edAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'tools\lib\AvbTestRegistry.ps1'), [ref]$null, [ref]$null)
        $edLits = @(foreach ($fn in 'Update-AvbTestRegistry', 'ConvertTo-AvbTestRegistryJson', 'Write-AvbTestRegistryJsonValue') {
            $fa = $edAst.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $fn }, $true)
            if ($null -eq $fa) { "missing:$fn" } else { foreach ($sa in $fa.FindAll({ param($a) $a -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)) { $sa.Value } } })
        $regNames = @{}; foreach ($x in @($R.suites)) { $regNames[[string]$x.id] = $true }
        foreach ($x in @($R.programs)) { $regNames[[string]$x.id] = $true; foreach ($v in @($x.invocations)) { if ($null -ne $v) { $regNames[[string]$v.runnerKey] = $true } } }
        $hits = @($edLits | Where-Object { $_ -and $regNames.ContainsKey($_) } | Sort-Object -Unique)
        if ($hits.Count -or @($edLits | Where-Object { $_ -like 'missing:*' }).Count) { $edBad += "E11 editor names registry data itself: [$($hits -join ', ')]" }
        if (-not $edBad.Count) { Write-Host "  registry editor: round trip identical; no-op, targeted update, idempotence, insertion after '$tid' and the refusals behave; no temporary file left" }
    } finally { Remove-Item -LiteralPath $edDir -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Check 'registry-editor' $edBad

# ---------------------------------------------------------------------------------------------------------------------
# Hardcoded test configuration (#486 AC-17: "Validation SHALL detect missing, inconsistent, duplicated or hardcoded
# competing test configuration"; Q 2026-12-15, Increment 7 step 1).  Synthetic fixtures with independently written
# expectations: every expected finding is marked in its fixture source by a comment @<marker>, so the expected file and
# line come from the fixture text, not from the detector.  Programs: fx_hc (HardwareUnit, with an authored per-adapter
# budget), fx_man (HardwareManualExecution), fx_off (Unit only, out of scope), fx_ps (PowerShell, HardwareIntegration),
# fx_py (Python, HardwareUnit).  Not findings: a registry-owned AVB_PARAM_ value, INFINITE, a zero wait, an array dimension,
# a literal loop that does no test work (it only assigns, prints or copies), text in a string or a comment, a variable
# derived from a tick source in another function (ns), a threshold if that does not leave its loop (lat > 1500), a comparison
# with a variable the loop does not count (status < 3), a loop that only reads a tick source (it measures, it does not wait),
# the condition of a conditional stimulus (KIND_HOLD), a member that carries no duration or count (sequence_id), a comparison
# with a stimulus member (an oracle reads it, it does not configure it).
#
# Detector Get-AvbHardcodedParameterFindings: in scope are the code files of every program with a membership in a hardware
# suite ($script:HardwareSuiteIds; a script program's own file included).  A finding is a constant value - a literal, or the
# definition of a #define, a const or an initialized scalar it resolves to - that a test uses as
#   wait        the duration of a wait call (Win32 wait functions, EvtNext; Start-Sleep, WaitForExit/WaitOne/Wait, a waiting
#               script block & $X.Sleep / & $Wait; time.sleep);
#   poll        the same inside a loop bounded by a tick comparison: the polling period (G0c; that loop's bound is a deadline);
#   deadline    a bound added to or compared with a tick source (GetTickCount, GetTickCount64, timeGetTime, a function that
#               returns one, a variable derived from one or from QueryPerformanceCounter; Get-Date, Stopwatch elapsed);
#   wait-count  the constant bound of a count loop that waits (a wait call, a tick comparison or a waiting function in it);
#   stimulus    a value written to a request member that carries a duration or a count (..._ms, ..._100ns, a timeout, lifetime,
#               interval or period, iterations/samples/repeats/rounds/retries): only the value branches of a conditional and
#               the additive terms without a member access count (expiry = now + LIFE_S * 10^7: LIFE_S);
#   helper      the argument of a function parameter that the function uses in one of these roles (transitively, also through
#               its local variables: left = left_of(t0, ms); WaitForSingleObject(e, left) makes ms a wait parameter);
#   iterations  a named constant bounding a count loop without a wait, never used inside [ ] (an array dimension); a literal
#               bound of a count loop that calls a function other than output, memory, string or math functions; a named
#               start value of a count loop (the samples or tries it skips).
# Values reach a use through local variables: a local initialized from one named constant is a copy, reported at that
# constant; a local computed from other values is followed into its initializer (two levels).  PowerShell copies ($b = $a)
# carry the values of $a.  Known limit: a literal loop that only reads samples another loop produced (averaging sub_ns[0..9])
# is no finding; the value is found at the producing loop, and its consumers are coupled uses migrated with it.
# The value is reported at its definition (a named constant) or at its use (a literal).  Registry-owned values (an
# expression naming an AVB_PARAM_ macro of a generated header) are no findings, nor are 0 and 0xFFFFFFFF (INFINITE), a
# literal next to a named value (a unit factor), or an unresolved name.  Each finding names the programs and the authored
# budgets (executionPolicy fixedTimeoutSeconds / perAdapterTimeout) that depend on it.  The real tree's findings are listed
# as OPEN-HARDCODED lines below: open AC-16/17 work, not judged (Increment 7 detects; migration is later work).
# ---------------------------------------------------------------------------------------------------------------------
$script:HcWaitArg = @{ Sleep = 0; SleepEx = 0; WaitForSingleObject = 1; WaitForSingleObjectEx = 1; WaitForMultipleObjects = 3; WaitForMultipleObjectsEx = 3
                       MsgWaitForMultipleObjects = 3; MsgWaitForMultipleObjectsEx = 2; SignalObjectAndWait = 2; GetOverlappedResultEx = 3
                       SleepConditionVariableCS = 2; SleepConditionVariableSRW = 2; WaitOnAddress = 3; EvtNext = 3 }
$script:HcWaitRx = [regex]('\b(' + (@($script:HcWaitArg.Keys) -join '|') + ')\s*\(')
$script:HcTickRx = [regex]'\b(?:GetTickCount64|GetTickCount|timeGetTime)\s*\('
$script:HcCKeywords = @('if', 'for', 'while', 'switch', 'return', 'sizeof', 'do', 'else', 'case', 'catch', 'defined', '__declspec', '__attribute__')
$script:HcScalarRx = '(?:(?:unsigned|signed)\s+)?(?:long\s+long|long|int|short|char|DWORD|DWORD64|ULONG|ULONG64|ULONGLONG|LONG|LONGLONG|UINT|UINT16|UINT32|UINT64|INT|INT32|INT64|uint16_t|uint32_t|uint64_t|int32_t|int64_t|size_t|double|float|BOOL)'
# a member that carries a duration or a count into a request (G0c): ..._ms/_us/_ns/_s/_sec/_100ns, ...Ms, a timeout, lifetime,
# interval or period, an iteration, sample, repeat, round or retry count
$script:HcStimRx = [regex]'^(?:\w*_(?:ms|us|ns|s|sec|secs|seconds|100ns)|\w*[a-z0-9](?:Ms|Us|Ns|Sec|Secs|Seconds)|\w*(?i:timeout|lifetime|interval|period)\w*|(?i:iterations?|samples?|repeats?|rounds?|retries))$'
$script:HcCountMemberRx = [regex]'^(?i:iterations?|samples?|repeats?|rounds?|retries)$'
# calls that do no test work: a literal loop that only calls these walks a buffer or prints, it does not repeat the test
$script:HcPlainCalls = @('printf', 'fprintf', 'sprintf', 'sprintf_s', 'snprintf', '_snprintf', '_snprintf_s', 'swprintf', 'swprintf_s', 'wprintf', 'puts', 'putchar', 'fputs', 'fflush'
                         'memset', 'memcpy', 'memmove', 'memcmp', 'strlen', 'strcmp', 'strncmp', 'strcpy', 'strncpy', 'strcat', 'strcpy_s', 'strcat_s', 'strncpy_s'
                         'ZeroMemory', 'CopyMemory', 'RtlZeroMemory', 'RtlCopyMemory', 'abs', 'labs', 'llabs', 'fabs', 'sqrt', 'pow', 'min', 'max')
$script:HcCCache = @{}
$script:HcFnTailRx = [regex]'\G\s*(?:(?:const|noexcept|override)\b\s*)*\{'   # after a parameter list: a function body follows
$script:HcFnPrevRx = [regex]'[=,(.>]\s*$'                                       # ... unless the name is an operand or a call argument
# The value of a C constant expression after names are substituted ($Resolve: name -> expression or $null), or $null.
function Get-AvbHcCValue([string]$Expr, [scriptblock]$Resolve, [int]$Depth = 0) {
    if ($Depth -gt 8) { return $null }
    $e = [regex]::Replace($Expr, '\(\s*(?:const\s+)?(?:(?:unsigned|signed)\s+)?[A-Za-z_]\w*\s*\**\s*\)(?=\s*[\w(])', ' ')   # casts
    $bad = $false
    $e = [regex]::Replace($e, '\b[A-Za-z_]\w*\b', [System.Text.RegularExpressions.MatchEvaluator]{ param($m)
        $x = & $Resolve $m.Value; if ($null -eq $x) { $script:HcEvalBad = $true; return '0' }
        $v = Get-AvbHcCValue $x $Resolve ($Depth + 1); if ($null -eq $v) { $script:HcEvalBad = $true; return '0' }; return "($v)" })
    if ($script:HcEvalBad) { $script:HcEvalBad = $false; return $null }
    $e = [regex]::Replace($e, '\b0[xX]([0-9A-Fa-f]+)(?:[uU]?[lL]{0,2}|[lL]{1,2}[uU])\b', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) [string][Convert]::ToUInt64($m.Groups[1].Value, 16) })
    $e = [regex]::Replace($e, '(?<=\d)(?:[uU][lL]{0,2}|[lL]{1,2}[uU]?)\b', '')
    if ($e -notmatch '^[\d\s+\-*/().]+$' -or $e -notmatch '\d') { return $null }
    try { $v = Invoke-Expression $e } catch { return $null }
    if ($v -isnot [ValueType]) { return $null }
    return [double]$v
}
$script:HcEvalBad = $false
# One C/C++ file, analysed once per text (independent of the program): code without comments and with string contents
# blanked, line starts, brace pairs, functions (name, parameters, body), other calls, loops (condition, body, innermost
# enclosing loop), ifs (condition, then-branch, innermost loop), wait calls, assignments, constant definitions.
function Get-AvbHcCFile([string]$Path, [string]$Text) {
    $c = $script:HcCCache[$Path]; if ($c -and [object]::ReferenceEquals($c.Text, $Text)) { return $c }
    $s = Remove-AvbCComments $Text
    $s = [regex]::Replace($s, '"(?:\\.|[^"\\\r\n])*"|''(?:\\.|[^''\\\r\n])*''', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Value[0] + (' ' * ($m.Value.Length - 2)) + $m.Value[0] })
    $ls = New-Object System.Collections.Generic.List[int]; $ls.Add(0); foreach ($m in $script:NewlineRx.Matches($s)) { $ls.Add($m.Index + 1) }
    $pair = @{}; $par = @{}; $st = New-Object System.Collections.Generic.Stack[int]; $sp2 = New-Object System.Collections.Generic.Stack[int]; $br = [char[]]'{}()'
    $i = $s.IndexOfAny($br)
    while ($i -ge 0) { $ch = $s[$i]
        if ($ch -eq [char]'{') { $st.Push($i) } elseif ($ch -eq [char]'}') { if ($st.Count) { $o = $st.Pop(); $pair[$o] = $i; $pair[-1 - $i] = $o } }
        elseif ($ch -eq [char]'(') { $sp2.Push($i) } elseif ($sp2.Count) { $par[$sp2.Pop()] = $i }
        $i = if ($i + 1 -lt $s.Length) { $s.IndexOfAny($br, $i + 1) } else { -1 } }
    $nextNonWs = { param([int]$j) while ($j -lt $s.Length -and [char]::IsWhiteSpace($s[$j])) { $j++ }; $j }
    $prevNonWs = { param([int]$j) while ($j -ge 0 -and [char]::IsWhiteSpace($s[$j])) { $j-- }; $j }
    $funcs = New-Object System.Collections.Generic.List[object]; $calls = New-Object System.Collections.Generic.List[object]
    foreach ($m in [regex]::Matches($s, '\b([A-Za-z_]\w*)\s*\(')) {
        $nm = $m.Groups[1].Value; if ($script:HcCKeywords -ccontains $nm) { continue }
        $op = $m.Index + $m.Length - 1; if (-not $par.ContainsKey($op)) { continue }; $cl = $par[$op]
        $tm = $script:HcFnTailRx.Match($s, $cl + 1); $j = if ($tm.Success) { $tm.Index + $tm.Length - 1 } else { -1 }
        if ($j -ge 0 -and $pair.ContainsKey($j) -and -not $script:HcFnPrevRx.IsMatch($s.Substring([Math]::Max(0, $m.Index - 24), [Math]::Min(24, $m.Index)))) {
            $sp = Split-AvbCCall $s $op; if ($null -eq $sp) { continue }
            $ps = @(foreach ($a in $sp.Args) { if ($a -match '(\w+)\s*(?:\[[^\]]*\])*\s*$' -and $Matches[1] -cne 'void') { $Matches[1] } else { '' } })
            $funcs.Add(@{ Name = $nm; Params = $ps; Index = $m.Index; Start = $j; End = $pair[$j] })
        } else { $calls.Add(@{ Name = $nm; Index = $m.Index; Open = $op; End = $cl + 1 }) }
    }
    $loops = New-Object System.Collections.Generic.List[object]
    foreach ($m in [regex]::Matches($s, '\b(for|while)\s*\(')) {
        $open = $m.Index + $m.Length - 1; if (-not $par.ContainsKey($open)) { continue }; $sp = @{ End = $par[$open] + 1 }
        $inner = $s.Substring($open + 1, $sp.End - 2 - $open); $cond = $inner; $cabs = $open + 1; $init = ''
        if ($m.Groups[1].Value -ceq 'for') { $parts = $inner.Split(';'); if ($parts.Count -ge 2) { $cond = $parts[1]; $cabs = $open + 2 + $parts[0].Length; $init = $parts[0] } else { $cond = '' } }
        $j = & $nextNonWs $sp.End; $bs = -1; $be = -1
        if ($j -lt $s.Length -and $s[$j] -eq [char]'{' -and $pair.ContainsKey($j)) { $bs = $j; $be = $pair[$j] }
        elseif ($j -lt $s.Length -and $s[$j] -eq [char]';') {
            $k = & $prevNonWs ($m.Index - 1)
            if ($k -ge 0 -and $s[$k] -eq [char]'}' -and $pair.ContainsKey(-1 - $k)) { $o = $pair[-1 - $k]; $d = & $prevNonWs ($o - 1); if ($d -ge 1 -and $s.Substring($d - 1, 2) -ceq 'do') { $bs = $o; $be = $k } }
        } else { $e = $s.IndexOf(';', $j); if ($e -gt 0) { $bs = $j; $be = $e } }
        $loops.Add(@{ Index = $m.Index; Cond = $cond; CondAbs = $cabs; Init = $init; InitAbs = $open + 1; Start = $(if ($bs -ge 0) { [Math]::Min($bs, $m.Index) } else { $m.Index }); End = $(if ($be -ge 0) { $be } else { $sp.End }); Tick = $false })
    }
    $byStart = @($loops | Sort-Object { $_.Start }, { - $_.End }); $lstarts = [int[]]@($byStart | ForEach-Object { $_.Start })
    $enclosing = { param([int]$Index) $k = [Array]::BinarySearch($lstarts, $Index); if ($k -lt 0) { $k = (-bnot $k) - 1 }
        $r = New-Object System.Collections.Generic.List[object]; for (; $k -ge 0; $k--) { $l = $byStart[$k]; if ($Index -le $l.End) { $r.Add($l) } }; , $r }   # innermost first
    $innermost = { param([int]$Index) $r = & $enclosing $Index; if ($r.Count) { $r[0] } else { $null } }
    $ifs = New-Object System.Collections.Generic.List[object]
    foreach ($m in [regex]::Matches($s, '\bif\s*\(')) {
        $open = $m.Index + $m.Length - 1; if (-not $par.ContainsKey($open)) { continue }; $sp = @{ End = $par[$open] + 1 }
        $j = & $nextNonWs $sp.End; $te = if ($j -lt $s.Length -and $s[$j] -eq [char]'{' -and $pair.ContainsKey($j)) { $pair[$j] } else { $s.IndexOf(';', $j) }
        $then = if ($te -gt $j) { $s.Substring($j, $te - $j + 1) } else { '' }
        $ifs.Add(@{ Cond = $s.Substring($open + 1, $sp.End - 2 - $open); CondAbs = $open + 1; Exits = ($then -match '\b(?:break|return|goto)\b'); Loop = (& $innermost $m.Index) })
    }
    $waits = New-Object System.Collections.Generic.List[object]
    foreach ($m in $script:HcWaitRx.Matches($s)) { $sp = Split-AvbCCall $s ($m.Index + $m.Length - 1); $ai = $script:HcWaitArg[$m.Groups[1].Value]
        if ($sp -and $sp.Args.Count -gt $ai) { $waits.Add(@{ Index = $m.Index; Arg = $sp.Args[$ai]; Loops = (& $enclosing $m.Index) }) } }
    # assignments to a member that carries a duration or a count (G0c): the value up to ';', or ',' / '}' of an initializer
    $members = New-Object System.Collections.Generic.List[object]
    foreach ($m in [regex]::Matches($s, '(?:\.|->)\s*([A-Za-z_]\w*)\s*=(?!=)')) {
        if (-not $script:HcStimRx.IsMatch($m.Groups[1].Value)) { continue }
        $j = $m.Index + $m.Length; $k = $j; $d = 0
        while ($k -lt $s.Length) { $ch = $s[$k]; if ($ch -eq [char]'(' -or $ch -eq [char]'[') { $d++ } elseif ($ch -eq [char]')' -or $ch -eq [char]']') { if ($d -eq 0) { break }; $d-- } elseif ($d -eq 0 -and ($ch -eq [char]';' -or $ch -eq [char]',' -or $ch -eq [char]'}' -or $ch -eq [char]'{')) { break }; $k++ }
        if ($k -gt $j) { $members.Add(@{ Name = $m.Groups[1].Value; Index = $m.Index; Rhs = $s.Substring($j, $k - $j) }) }
    }
    $defs = New-Object System.Collections.Generic.List[object]
    foreach ($m in [regex]::Matches($s, '(?m)^[ \t]*#[ \t]*define[ \t]+([A-Za-z_]\w*)[ \t]+([^\r\n]+?)[ \t]*\r?$')) { $defs.Add(@{ Name = $m.Groups[1].Value; Expr = $m.Groups[2].Value; Index = $m.Index }) }
    foreach ($m in [regex]::Matches($s, "(?<![\w.>])(?:(?:static|const|volatile|constexpr)\s+)*$($script:HcScalarRx)\s+(?:const\s+)?([A-Za-z_]\w*)\s*=\s*([^;,{}]+?)\s*[;,]")) { $defs.Add(@{ Name = $m.Groups[1].Value; Expr = $m.Groups[2].Value; Index = $m.Groups[1].Index }) }
    $c = @{ Text = $Text; S = $s; LineStarts = $ls.ToArray(); Funcs = $funcs; FuncStarts = [int[]]@($funcs | ForEach-Object { $_.Start }); Calls = $calls; CallIdx = [int[]]@($calls | ForEach-Object { $_.Index })
            Loops = $loops; Ifs = $ifs; Waits = $waits; WaitIdx = [int[]]@($waits | ForEach-Object { $_.Index }); Defs = $defs; Members = $members
            TickCalls = [int[]]@($script:HcTickRx.Matches($s) | ForEach-Object { $_.Index })
            Qpc = @([regex]::Matches($s, '\bQueryPerformanceCounter\s*\(\s*&\s*(\w+)') | ForEach-Object { @{ Name = $_.Groups[1].Value; Index = $_.Index } })
            Assign = @([regex]::Matches($s, '\b([A-Za-z_]\w*)\s*(?<![=!<>])=(?!=)\s*([^;]+);') | ForEach-Object { @{ Name = $_.Groups[1].Value; Index = $_.Index; Rhs = $_.Groups[2].Value } })
            Brackets = (@([regex]::Matches($s, '\[[^\[\]\r\n]*\]') | ForEach-Object { $_.Value }) -join "`n") }
    $script:HcCCache[$Path] = $c
    return $c
}
function Get-AvbHcLine($A, [int]$Index) { $k = [Array]::BinarySearch($A.LineStarts, $Index); if ($k -lt 0) { $k = (-bnot $k) - 1 }; return $k + 1 }
function Test-AvbHcAnyIn([int[]]$Arr, [int]$S0, [int]$E0) { if ($null -eq $Arr -or -not $Arr.Length) { return $false }; $k = [Array]::BinarySearch($Arr, $S0); if ($k -lt 0) { $k = -bnot $k }; return ($k -lt $Arr.Length -and $Arr[$k] -le $E0) }
function Get-AvbHcFuncAt($A, [int]$Index) {
    $k = [Array]::BinarySearch($A.FuncStarts, $Index); if ($k -lt 0) { $k = (-bnot $k) - 1 }
    for (; $k -ge 0; $k--) { $f = $A.Funcs[$k]; if ($Index -gt $f.Start -and $Index -lt $f.End) { return $f } }
    return $null
}
# The findings of one set of C/C++ files (a program's closure): @{ Path; Line; Rule; Name; Value; Use }.
function Get-AvbHcClosureFindings($CFiles) {
    $out = New-Object System.Collections.Generic.List[object]
    $cmp = [System.StringComparer]::Ordinal
    # definitions: file scope (closure-wide), and local ones resolved inside their function first
    $gdefs = New-Object System.Collections.Hashtable ($cmp); $ldefs = New-Object System.Collections.Hashtable ($cmp)
    foreach ($cf in $CFiles) { foreach ($d in $cf.A.Defs) {
        $fn = Get-AvbHcFuncAt $cf.A $d.Index; $tab = if ($fn) { $ldefs } else { $gdefs }
        if (-not $tab.ContainsKey($d.Name)) { $tab[$d.Name] = New-Object System.Collections.Generic.List[object] }
        $tab[$d.Name].Add(@{ Path = $cf.Path; A = $cf.A; Def = $d; Fn = $fn }) } }
    $resolveGlobal = { param([string]$n) if ($gdefs.ContainsKey($n) -and $gdefs[$n].Count -eq 1) { $gdefs[$n][0].Def.Expr } else { $null } }
    $defsAt = { param([string]$Path, [int]$Index, [string]$Name)
        if ($ldefs.ContainsKey($Name)) { $best = $null; foreach ($x in $ldefs[$Name]) { if ($x.Path -ceq $Path -and $Index -gt $x.Fn.Start -and $Index -lt $x.Fn.End -and $x.Def.Index -lt $Index) { $best = $x } }; if ($best) { return , @($best) } }
        if ($gdefs.ContainsKey($Name)) { return , @($gdefs[$Name].ToArray()) }; return , @() }
    $allBrackets = (@($CFiles | ForEach-Object { $_.A.Brackets }) -join "`n")
    # tick sources: calls, functions that return one; per function the variables assigned from one (transitively, inside
    # that function only) - every position where they occur is a tick position
    $tickFns = New-Object 'System.Collections.Generic.HashSet[string]' ($cmp)
    foreach ($cf in $CFiles) { foreach ($f in $cf.A.Funcs) { $b = $cf.A.S.Substring($f.Start, $f.End - $f.Start); if (($script:HcTickRx.IsMatch($b) -or $b.Contains('QueryPerformanceCounter')) -and $b -match '\breturn\b') { [void]$tickFns.Add($f.Name) } } }
    $tfRx = if ($tickFns.Count) { [regex]('\b(?:' + (@($tickFns) -join '|') + ')\s*\(') } else { $null }
    $tickPos = @{}; $tickIdPos = @{}
    foreach ($cf in $CFiles) {
        $A = $cf.A; $pos = New-Object System.Collections.Generic.List[int]; $idp = New-Object 'System.Collections.Generic.HashSet[int]'
        foreach ($i in $A.TickCalls) { $pos.Add($i) }
        if ($tfRx) { foreach ($c in $A.Calls) { if ($tickFns.Contains($c.Name)) { $pos.Add($c.Index) } } }
        $asgBy = @{}; foreach ($asg in $A.Assign) { $f = Get-AvbHcFuncAt $A $asg.Index; if ($f) { if (-not $asgBy.ContainsKey($f.Start)) { $asgBy[$f.Start] = New-Object System.Collections.Generic.List[object] }; $asgBy[$f.Start].Add($asg) } }
        foreach ($f in $A.Funcs) {
            $ids = New-Object 'System.Collections.Generic.HashSet[string]' ($cmp)
            foreach ($q in $A.Qpc) { if ($q.Index -gt $f.Start -and $q.Index -lt $f.End) { [void]$ids.Add($q.Name) } }
            $fa = if ($asgBy.ContainsKey($f.Start)) { $asgBy[$f.Start] } else { @() }
            foreach ($asg in $fa) { if ($script:HcTickRx.IsMatch($asg.Rhs) -or ($tfRx -and $tfRx.IsMatch($asg.Rhs))) { [void]$ids.Add($asg.Name) } }
            for ($pass = 0; $pass -lt 3 -and $ids.Count; $pass++) { $rx = [regex]('\b(?:' + (@($ids) -join '|') + ')\b'); $grew = $false
                foreach ($asg in $fa) { if (-not $ids.Contains($asg.Name) -and $rx.IsMatch($asg.Rhs)) { [void]$ids.Add($asg.Name); $grew = $true } }; if (-not $grew) { break } }
            if ($ids.Count) { $rx = [regex]('(?<![\w.>])(?:' + (@($ids) -join '|') + ')\b'); foreach ($m in $rx.Matches($A.S.Substring($f.Start, $f.End - $f.Start))) { $pos.Add($f.Start + $m.Index); [void]$idp.Add($f.Start + $m.Index) } }
        }
        $arr = $pos.ToArray(); [Array]::Sort($arr); $tickPos[$cf.Path] = $arr; $tickIdPos[$cf.Path] = $idp
    }
    $tickIn = { param([string]$Path, [int]$S0, [int]$E0) Test-AvbHcAnyIn $tickPos[$Path] $S0 $E0 }
    # relational parts of a condition text at $Base: @{ L; LS; LE; R; RS; RE }
    $relParts = { param([string]$T, [int]$Base)
        $segs = New-Object System.Collections.Generic.List[int[]]; $st = 0
        foreach ($m in [regex]::Matches($T, '&&|\|\||,')) { $segs.Add([int[]]@($st, $m.Index)); $st = $m.Index + $m.Length }; $segs.Add([int[]]@($st, $T.Length))
        foreach ($sg in $segs) { $part = $T.Substring($sg[0], $sg[1] - $sg[0])
            $ms = @([regex]::Matches($part, '(?<![<>=!\-])(<=|>=|<|>)(?![<>=])')); if ($ms.Count -ne 1) { continue }
            @{ L = $part.Substring(0, $ms[0].Index); LS = $Base + $sg[0]; LE = $Base + $sg[0] + $ms[0].Index
               R = $part.Substring($ms[0].Index + $ms[0].Length); RS = $Base + $sg[0] + $ms[0].Index + $ms[0].Length; RE = $Base + $sg[1] } } }
    # a counter: a plain variable the loop increments or decrements
    $counterCache = @{}
    $counterOf = { param($A, [string]$T, $Loop)
        $ck = "$($Loop.Index)|$T"; if ($counterCache.ContainsKey($ck)) { return $counterCache[$ck] }; $counterCache[$ck] = & $counterRaw $A $T $Loop; return $counterCache[$ck] }
    $counterRaw = { param($A, [string]$T, $Loop)
        if ($null -eq $Loop -or $T -notmatch '^[\s(!]*(?:\+\+|--)?\s*([A-Za-z_]\w*)\s*(?:\+\+|--)?[\s)]*$') { return $null }
        $n = [regex]::Escape($Matches[1]); $body = $A.S.Substring($Loop.Start, $Loop.End - $Loop.Start + 1)
        if ($body -cmatch "(?:\+\+|--)\s*$n\b|\b$n\s*(?:\+\+|--|[+-]=)") { return $Matches[0] }; return $null }
    # constant parts of an expression used at $Index: @{ Path; Line; Name; Value }.  A local initialized from one named constant
    # is a copy: the value is reported at that constant.  A local computed from other values is followed into its initializer
    # (two levels, G0c): the constants it is computed from are the parts
    $constParts = { param($CF, [int]$Index, [string]$Expr, [int]$Depth = 0)
        if ($Expr -match '\bAVB_PARAM_\w+') { return }
        $encl = Get-AvbHcFuncAt $CF.A $Index
        $e = [regex]::Replace($Expr, '\(\s*(?:const\s+)?(?:(?:unsigned|signed)\s+)?[A-Za-z_]\w*\s*\**\s*\)(?=\s*[\w(])', ' ')
        if ($e -match '\bsizeof\b|\.\s*[A-Za-z_]|->') { return }   # a member access (a decimal point is none, G0c)
        $all = New-Object System.Collections.Generic.List[string]; foreach ($m in [regex]::Matches($e, '\b[A-Za-z_]\w*\b')) { if (-not $all.Contains($m.Value)) { $all.Add($m.Value) } }
        $names = New-Object System.Collections.Generic.List[string]; foreach ($n in $all) { if (-not ($encl -and $encl.Params -ccontains $n)) { $names.Add($n) } }
        if ($all.Count -and -not $names.Count) { return }   # only parameters of the enclosing function: its callers' values count
        if (-not $names.Count) { $v = Get-AvbHcCValue $e { param($n) $null }; if ($null -ne $v) { @{ Path = $CF.Path; Line = (Get-AvbHcLine $CF.A $Index); Name = ''; Value = $v } }; return }
        foreach ($n in $names) { foreach ($d in (& $defsAt $CF.Path $Index $n)) {
            $v = Get-AvbHcCValue $d.Def.Expr $resolveGlobal
            if ($null -ne $v) {
                $src = $d; $sn = $n
                if ($d.Fn -and $d.Def.Expr -cmatch '^[\s(]*([A-Za-z_]\w*)[\s)]*$' -and $gdefs.ContainsKey($Matches[1]) -and $gdefs[$Matches[1]].Count -eq 1) { $sn = $Matches[1]; $src = $gdefs[$sn][0] }
                @{ Path = $src.Path; Line = (Get-AvbHcLine $src.A $src.Def.Index); Name = $sn; Value = $v } }
            elseif ($d.Fn -and $Depth -lt 2) { & $constParts @{ Path = $d.Path; A = $d.A } $d.Def.Index $d.Def.Expr ($Depth + 1) } } } }
    # the value branches of a conditional, then its additive terms (a member access or a call term is no constant part)
    $stimTerms = { param([string]$Rhs)
        $t = $Rhs.Trim()
        while ($t.Length -ge 2 -and $t[0] -eq [char]'(') { $d = 0; $end = -1; for ($k = 0; $k -lt $t.Length; $k++) { if ($t[$k] -eq [char]'(') { $d++ } elseif ($t[$k] -eq [char]')') { $d--; if ($d -eq 0) { $end = $k; break } } }; if ($end -ne $t.Length - 1) { break }; $t = $t.Substring(1, $t.Length - 2).Trim() }
        $cuts = { param([string]$T, [char[]]$At) $r = New-Object System.Collections.Generic.List[string]; $d = 0; $st = 0
            for ($k = 0; $k -lt $T.Length; $k++) { $ch = $T[$k]; if ($ch -eq [char]'(' -or $ch -eq [char]'[') { $d++ } elseif ($ch -eq [char]')' -or $ch -eq [char]']') { $d-- }
                elseif ($d -eq 0 -and $At -contains $ch) { $p = $k - 1; while ($p -ge 0 -and [char]::IsWhiteSpace($T[$p])) { $p-- }
                    if ($ch -eq [char]'?' -or $ch -eq [char]':' -or ($p -ge 0 -and ([char]::IsLetterOrDigit($T[$p]) -or $T[$p] -eq [char]'_' -or $T[$p] -eq [char]')'))) { $r.Add($T.Substring($st, $k - $st)); $st = $k + 1 } } }
            $r.Add($T.Substring($st)); , $r }
        $q = & $cuts $t ([char[]]'?'); $branches = if ($q.Count -gt 1) { & $cuts ($t.Substring($q[0].Length + 1)) ([char[]]':') } else { @($t) }
        foreach ($b in $branches) { foreach ($x in (& $cuts $b ([char[]]'+-'))) { if ($x.Trim()) { $x } } } }
    $argsOf = { param($A, $C) if ($null -eq $C['Args']) { $sp = Split-AvbCCall $A.S $C.Open; if ($sp) { $C['Args'] = [string[]]$sp.Args } else { $C['Args'] = [string[]]@() } }; , ([string[]]$C['Args']) }
    $paramsIn = { param($F, [string]$Expr) @(for ($i = 0; $i -lt $F.Params.Count; $i++) { if ($F.Params[$i] -and $Expr -cmatch "\b$([regex]::Escape($F.Params[$i]))\b") { $i } }) }
    # time-bounded loops: their condition compares with a tick source, or an exiting if whose innermost loop they are does
    foreach ($cf in $CFiles) {
        foreach ($l in $cf.A.Loops) { $l.Tick = (& $tickIn $cf.Path $l.CondAbs ($l.CondAbs + $l.Cond.Length)) }
        foreach ($if in $cf.A.Ifs) { if ($if.Loop -and $if.Exits -and (& $tickIn $cf.Path $if.CondAbs ($if.CondAbs + $if.Cond.Length))) { $if.Loop.Tick = $true } }
    }
    # waiting functions (fixpoint): a wait call, a time-bounded loop or a call of a waiting function in the body (reading a
    # tick source only measures time)
    $waitFns = New-Object 'System.Collections.Generic.HashSet[string]' ($cmp)
    $tickLoops = @{}; foreach ($cf in $CFiles) { $arr = [int[]]@($cf.A.Loops | Where-Object { $_.Tick } | ForEach-Object { $_.Index }); [Array]::Sort($arr); $tickLoops[$cf.Path] = $arr }
    $rangeWaits = { param($CF, [int]$S0, [int]$E0)
        if ((Test-AvbHcAnyIn $CF.A.WaitIdx $S0 $E0) -or (Test-AvbHcAnyIn $tickLoops[$CF.Path] $S0 $E0)) { return $true }
        $k = [Array]::BinarySearch($CF.A.CallIdx, $S0); if ($k -lt 0) { $k = -bnot $k }
        for (; $k -lt $CF.A.CallIdx.Length -and $CF.A.CallIdx[$k] -le $E0; $k++) { if ($waitFns.Contains($CF.A.Calls[$k].Name)) { return $true } }
        return $false }
    $workCallIn = { param($CF, [int]$S0, [int]$E0)
        $k = [Array]::BinarySearch($CF.A.CallIdx, $S0); if ($k -lt 0) { $k = -bnot $k }
        for (; $k -lt $CF.A.CallIdx.Length -and $CF.A.CallIdx[$k] -le $E0; $k++) { if ($script:HcPlainCalls -cnotcontains $CF.A.Calls[$k].Name) { return $true } }
        return $false }
    for ($pass = 0; $pass -lt 6; $pass++) { $grew = $false; foreach ($cf in $CFiles) { foreach ($f in $cf.A.Funcs) { if (-not $waitFns.Contains($f.Name) -and (& $rangeWaits $cf $f.Start $f.End)) { [void]$waitFns.Add($f.Name); $grew = $true } } }; if (-not $grew) { break } }
    # the conditions that bound a wait: every loop condition; an if inside a loop when its branch leaves the loop
    $condList = New-Object System.Collections.Generic.List[object]
    foreach ($cf in $CFiles) {
        foreach ($l in $cf.A.Loops) { $condList.Add(@{ CF = $cf; T = $l.Cond; Base = $l.CondAbs; Loop = $l; IsLoop = $true }) }
        foreach ($if in $cf.A.Ifs) { if ($if.Loop -and $if.Exits) { $condList.Add(@{ CF = $cf; T = $if.Cond; Base = $if.CondAbs; Loop = $if.Loop; IsLoop = $false }) } }
    }
    foreach ($cd in $condList) { $cd.Waits = (& $rangeWaits $cd.CF $cd.Loop.Start $cd.Loop.End); $cd.Parts = @(& $relParts $cd.T $cd.Base) }
    # helper parameters used as a duration, deadline or wait count (fixpoint through calls)
    $helper = New-Object System.Collections.Hashtable ($cmp)
    # a function's local values: name -> initializers and assigned expressions (G0c: a parameter reaches a wait through them)
    $rhsOf = { param($A, $F)
        if (-not $A.ContainsKey('RhsDone')) {
            foreach ($x in @(@($A.Assign | ForEach-Object { @{ Name = $_.Name; Index = $_.Index; Rhs = $_.Rhs } }) + @($A.Defs | ForEach-Object { @{ Name = $_.Name; Index = $_.Index; Rhs = $_.Expr } }))) {
                $g = Get-AvbHcFuncAt $A $x.Index; if (-not $g) { continue }
                if ($null -eq $g['Rhs']) { $g['Rhs'] = New-Object System.Collections.Hashtable ($cmp) }
                if (-not $g['Rhs'].ContainsKey($x.Name)) { $g['Rhs'][$x.Name] = New-Object System.Collections.Generic.List[string] }; $g['Rhs'][$x.Name].Add($x.Rhs) }
            $A['RhsDone'] = $true }
        $F['Rhs'] }
    $expand = { param($A, $F, [string]$Expr)
        $map = & $rhsOf $A $F; if ($null -eq $map -or -not $map.Count) { return $Expr }
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ($cmp); $all = $Expr; $todo = $Expr
        for ($k = 0; $k -lt 3; $k++) { $more = ''
            foreach ($m in [regex]::Matches($todo, '\b[A-Za-z_]\w*\b')) { if ($map.ContainsKey($m.Value) -and $seen.Add($m.Value)) { $more += ' ' + ($map[$m.Value] -join ' ') } }
            if (-not $more) { break }; $all += $more; $todo = $more }
        $all }
    $markParams = { param($A, $F, [string]$Expr) $Expr = & $expand $A $F $Expr; foreach ($i in (& $paramsIn $F $Expr)) { if (-not $helper.ContainsKey($F.Name)) { $helper[$F.Name] = New-Object 'System.Collections.Generic.HashSet[int]' }; if ($helper[$F.Name].Add($i)) { $script:HcGrew = $true } } }
    for ($pass = 0; $pass -lt 6; $pass++) {
        $script:HcGrew = $false
        foreach ($cf in $CFiles) {
            $A = $cf.A
            foreach ($w in $A.Waits) { $f = Get-AvbHcFuncAt $A $w.Index; if ($f) { & $markParams $A $f $w.Arg } }
            foreach ($mb in $A.Members) { $f = Get-AvbHcFuncAt $A $mb.Index; if ($f) { & $markParams $A $f $mb.Rhs } }
            foreach ($c in $A.Calls) { if (-not $helper.ContainsKey($c.Name)) { continue }; $f = Get-AvbHcFuncAt $A $c.Index; if (-not $f) { continue }
                $ca = & $argsOf $A $c; foreach ($i in $helper[$c.Name]) { if ($i -lt $ca.Count) { & $markParams $A $f $ca[$i] } } }
        }
        foreach ($cd in $condList) { $f = Get-AvbHcFuncAt $cd.CF.A $cd.Base; if (-not $f) { continue }
            foreach ($rp in $cd.Parts) { $tl = & $tickIn $cd.CF.Path $rp.LS $rp.LE; $tr = & $tickIn $cd.CF.Path $rp.RS $rp.RE
                if ($tl -xor $tr) { & $markParams $cd.CF.A $f $(if ($tl) { $rp.R } else { $rp.L }) }
                elseif (-not $tl -and $cd.Waits) { if (& $counterOf $cd.CF.A $rp.L $cd.Loop) { & $markParams $cd.CF.A $f $rp.R } elseif (& $counterOf $cd.CF.A $rp.R $cd.Loop) { & $markParams $cd.CF.A $f $rp.L } } } }
        if (-not $script:HcGrew) { break }
    }
    $emit = { param($CP, [string]$Rule, $CF, [int]$UseIndex) $out.Add(@{ Path = $CP.Path; Line = $CP.Line; Rule = $Rule; Name = $CP.Name; Value = $CP.Value; Use = "$($CF.Path):$(Get-AvbHcLine $CF.A $UseIndex)" }) }
    foreach ($cf in $CFiles) {
        $A = $cf.A
        foreach ($w in $A.Waits) {
            $polled = $false; foreach ($l in $w.Loops) { if ($l.Tick) { $polled = $true; break } }   # polling period of a time-bounded loop (G0c: reported as poll)
            foreach ($cp in (& $constParts $cf $w.Index $w.Arg)) { & $emit $cp $(if ($polled) { 'poll' } else { 'wait' }) $cf $w.Index }
        }
        foreach ($mb in $A.Members) {
            $isCount = $script:HcCountMemberRx.IsMatch($mb.Name)
            foreach ($term in (& $stimTerms $mb.Rhs)) { foreach ($cp in (& $constParts $cf $mb.Index $term)) { if ($isCount -and $cp.Value -lt 2) { continue }; & $emit $cp 'stimulus' $cf $mb.Index } }
        }
        # deadlines: a value added to a tick source
        foreach ($m in [regex]::Matches($A.S, '(?:\)|\b[A-Za-z_]\w*)\s*\+(?![+=])\s*')) {
            $lt = $false
            if ($A.S[$m.Index] -eq [char]')') { $o = $m.Index; $d = 0; while ($o -ge 0) { if ($A.S[$o] -eq [char]')') { $d++ } elseif ($A.S[$o] -eq [char]'(') { $d--; if ($d -eq 0) { break } }; $o-- }
                if ($o -gt 0) { $e1 = $o - 1; while ($e1 -ge 0 -and [char]::IsWhiteSpace($A.S[$e1])) { $e1-- }; $b1 = $e1; while ($b1 -ge 0 -and ([char]::IsLetterOrDigit($A.S[$b1]) -or $A.S[$b1] -eq [char]'_')) { $b1-- }; $b1++
                    if ($b1 -le $e1) { $lt = [Array]::BinarySearch($tickPos[$cf.Path], $b1) -ge 0 } } }
            else { $lt = $tickIdPos[$cf.Path].Contains($m.Index) }
            if (-not $lt) { continue }
            $j = $m.Index + $m.Length; $d = 0; $k = $j
            while ($k -lt $A.S.Length) { $ch = $A.S[$k]; if ($ch -eq [char]'(') { $d++ } elseif ($ch -eq [char]')') { if ($d -eq 0) { break }; $d-- } elseif ($d -eq 0 -and $ch -in [char]'+', [char]'-', [char]';', [char]',', [char]'<', [char]'>', [char]'=', [char]'?', [char]':', [char]'&', [char]'|', [char]'{', [char]'}') { break }; $k++ }
            foreach ($cp in (& $constParts $cf $m.Index $A.S.Substring($j, $k - $j))) { & $emit $cp 'deadline' $cf $m.Index }
        }
        foreach ($c in $A.Calls) {
            if (-not $helper.ContainsKey($c.Name)) { continue }
            $ca = & $argsOf $A $c; foreach ($i in $helper[$c.Name]) { if ($i -lt $ca.Count) { foreach ($cp in (& $constParts $cf $c.Index $ca[$i])) { & $emit $cp 'helper' $cf $c.Index } } }
        }
    }
    foreach ($cd in $condList) {
        $cf = $cd.CF
        foreach ($rp in $cd.Parts) {
            $tl = & $tickIn $cf.Path $rp.LS $rp.LE; $tr = & $tickIn $cf.Path $rp.RS $rp.RE
            if ($tl -xor $tr) { foreach ($cp in (& $constParts $cf $cd.Base $(if ($tl) { $rp.R } else { $rp.L }))) { & $emit $cp 'deadline' $cf $cd.Base }; continue }
            if ($tl) { continue }
            $side = if (& $counterOf $cf.A $rp.L $cd.Loop) { $rp.R } elseif (& $counterOf $cf.A $rp.R $cd.Loop) { $rp.L } else { $null }; if ($null -eq $side) { continue }
            foreach ($cp in (& $constParts $cf $cd.Base $side)) {
                if ($cp.Value -lt 2) { continue }
                if ($cd.Waits) { & $emit $cp 'wait-count' $cf $cd.Base; continue }
                if (-not $cd.IsLoop) { continue }
                if (-not $cp.Name) { if (& $workCallIn $cf ($cd.Base + $cd.T.Length + 1) $cd.Loop.End) { & $emit $cp 'iterations' $cf $cd.Base }; continue }   # G0c: a literal count of a loop that does test work
                # a named constant bounding a count loop without a wait: an iteration count when the loop calls a function,
                # or when the name is no array dimension anywhere (otherwise it is the capacity the loop walks)
                $callsIn = Test-AvbHcAnyIn $cf.A.CallIdx ($cd.Base + $cd.T.Length + 1) $cd.Loop.End
                if ($callsIn -or $allBrackets -cnotmatch "\b$([regex]::Escape($cp.Name))\b") { & $emit $cp 'iterations' $cf $cd.Base }
            }
        }
    }
    # G0c: a named start value of a count loop (the samples or tries it skips): as its bound
    foreach ($cf in $CFiles) { foreach ($l in $cf.A.Loops) {
        if (-not $l.Init -or $l.Init -notmatch '^\s*(?:[A-Za-z_][\w\s\*]*\s)?([A-Za-z_]\w*)\s*=\s*([^=].*)$') { continue }
        $ie = $Matches[2]; if (-not (& $counterOf $cf.A $Matches[1] $l)) { continue }
        $lw = & $rangeWaits $cf $l.Start $l.End
        foreach ($cp in (& $constParts $cf $l.InitAbs $ie)) {
            if (-not $cp.Name -or $cp.Value -lt 2) { continue }
            if ($lw) { & $emit $cp 'wait-count' $cf $l.Index }
            elseif ((Test-AvbHcAnyIn $cf.A.CallIdx $l.Start $l.End) -or $allBrackets -cnotmatch "\b$([regex]::Escape($cp.Name))\b") { & $emit $cp 'iterations' $cf $l.Index }
        } } }
    return , $out
}
function Get-AvbHardcodedParameterFindings {
    param($Registry, $Files, $Closures)
    $found = [ordered]@{}; $byClosure = @{}
    $add = { param($H, [string]$Prog, [string[]]$Coupled)
        $Value = $H.Value; if ($null -eq $Value -or $Value -eq 0 -or $Value -eq 4294967295) { return }
        $vt = ([decimal]$Value).ToString([System.Globalization.CultureInfo]::InvariantCulture)
        $key = "$($H.Path)|$($H.Line)|$($H.Name)|$vt"
        if (-not $found.Contains($key)) { $found[$key] = @{ Path = $H.Path; Line = $H.Line; Name = $H.Name; Value = $vt; Use = $H.Use; Rules = @{}; Programs = @{}; Coupled = @{} } }
        $f = $found[$key]; $f.Rules[$H.Rule] = $true; $f.Programs[$Prog] = $true; foreach ($c in $Coupled) { $f.Coupled[$c] = $true } }
    foreach ($p in @(Get-P $Registry 'programs' | Where-Object { $null -ne $_ })) {
        $pid_ = [string](Get-P $p 'id'); $invs = @(Get-P $p 'invocations' | Where-Object { $null -ne $_ })
        $inHw = @($invs | ForEach-Object { @(Get-P $_ 'suiteMemberships') } | Where-Object { $null -ne $_ -and $script:HardwareSuiteIds -ccontains [string](Get-P $_ 'suiteId') }).Count
        if (-not $inHw) { continue }
        $coupled = [string[]]@($invs | Where-Object { $ep = Get-P $_ 'executionPolicy'; $null -ne (Get-P $ep 'fixedTimeoutSeconds') -or $null -ne (Get-P $ep 'perAdapterTimeout') } | ForEach-Object { [string](Get-P $_ 'runnerKey') } | Sort-Object -Unique)
        $paths = New-Object System.Collections.Generic.List[string]
        foreach ($x in @($Closures[$pid_])) { if ($x -and -not $paths.Contains([string]$x)) { $paths.Add([string]$x) } }
        $own = [string](Get-P $p 'script'); if ($own) { $own = $own.Replace('\', '/'); foreach ($k in $Files.Keys) { if ($k -ieq $own -and -not $paths.Contains($k)) { $paths.Add($k) } } }
        $cPaths = @($paths | Where-Object { [System.IO.Path]::GetExtension($_).ToLowerInvariant() -in '.c', '.cpp', '.h', '.hpp', '.inl' -and $null -ne $Files[$_] } | Sort-Object)
        if ($cPaths.Count) {
            $ck = $cPaths -join '|'
            if (-not $byClosure.ContainsKey($ck)) { $byClosure[$ck] = Get-AvbHcClosureFindings @(foreach ($x in $cPaths) { @{ Path = $x; A = (Get-AvbHcCFile $x ([string]$Files[$x])) } }) }
            foreach ($h in $byClosure[$ck]) { & $add $h $pid_ $coupled }
        }
        foreach ($x in $paths) {
            $ext = [System.IO.Path]::GetExtension($x).ToLowerInvariant(); $t = [string]$Files[$x]; if (-not $t) { continue }
            $hs = if ($ext -in '.ps1', '.psm1') { @(Get-AvbHcPsFindings $t) } elseif ($ext -eq '.py') { @(Get-AvbHcPyFindings $t) } else { @() }
            foreach ($h in $hs) { & $add @{ Path = $x; Line = $h.Line; Rule = $h.Rule; Name = $h.Name; Value = $h.Value; Use = "${x}:$($h.Use)" } $pid_ $coupled }
        }
    }
    return @(foreach ($f in $found.Values) { [pscustomobject]@{ Path = $f.Path; Line = $f.Line; Rule = ((@($f.Rules.Keys) | Sort-Object) -join '+'); Name = $f.Name; Value = $f.Value; Use = $f.Use
        Programs = [string[]]@($f.Programs.Keys | Sort-Object); Coupled = [string[]]@($f.Coupled.Keys | Sort-Object) } })
}
# PowerShell: wait durations, deadlines and waiting count loops of one script, from its syntax tree.
function Get-AvbHcPsFindings([string]$Text) {
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$null)
    $defs = @{}
    foreach ($a in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.Operator -eq 'Equals' }, $true)) {
        $v = $null; try { $v = $a.Right.Expression.SafeGetValue() } catch { }; if ($v -is [ValueType] -and $v -isnot [bool]) { $n = $a.Left.VariablePath.UserPath.ToLowerInvariant(); if (-not $defs.ContainsKey($n)) { $defs[$n] = @() }; $defs[$n] += @{ Line = $a.Extent.StartLineNumber; Value = [double]$v; Name = $a.Left.VariablePath.UserPath } } }
    foreach ($pa in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.ParameterAst] -and $null -ne $n.DefaultValue }, $true)) {
        $v = $null; try { $v = $pa.DefaultValue.SafeGetValue() } catch { }; if ($v -is [ValueType] -and $v -isnot [bool]) { $n = $pa.Name.VariablePath.UserPath.ToLowerInvariant(); if (-not $defs.ContainsKey($n)) { $defs[$n] = @() }; $defs[$n] += @{ Line = $pa.Extent.StartLineNumber; Value = [double]$v; Name = $pa.Name.VariablePath.UserPath } } }
    # copies ($b = $a, G0c): $b carries the values of $a, reported where $a got them
    $copies = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.Operator -eq 'Equals' -and $n.Right -is [System.Management.Automation.Language.CommandExpressionAst] -and $n.Right.Expression -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))
    for ($pass = 0; $pass -lt 3; $pass++) { $grew = $false
        foreach ($a in $copies) { $src = $a.Right.Expression.VariablePath.UserPath.ToLowerInvariant(); $dst = $a.Left.VariablePath.UserPath.ToLowerInvariant(); if ($src -eq $dst -or -not $defs.ContainsKey($src)) { continue }
            foreach ($d in @($defs[$src])) { if (-not $defs.ContainsKey($dst)) { $defs[$dst] = @() }; if (-not @($defs[$dst] | Where-Object { $_.Line -eq $d.Line -and $_.Value -eq $d.Value }).Count) { $defs[$dst] += $d; $grew = $true } } }
        if (-not $grew) { break } }
    $parts = { param($E, [string]$Rule)
        $vars = @($E.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))
        if ($vars.Count) { foreach ($vx in $vars) { $n = $vx.VariablePath.UserPath.ToLowerInvariant(); if ($defs.ContainsKey($n)) { foreach ($d in $defs[$n]) { @{ Line = $d.Line; Rule = $Rule; Name = $d.Name; Value = $d.Value; Use = $E.Extent.StartLineNumber } } } }; return }
        $v = $null; try { $v = $E.SafeGetValue() } catch { }; if ($v -is [ValueType] -and $v -isnot [bool]) { @{ Line = $E.Extent.StartLineNumber; Rule = $Rule; Name = ''; Value = [double]$v; Use = $E.Extent.StartLineNumber } } }
    $isDeadlineSide = { param($E) $E.Extent.Text -match '\bElapsed\w*|\bTotal(?:Seconds|Milliseconds|Minutes)\b|Get-Date|\[DateTime\]::(?:Utc)?Now' }
    $loops = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.LoopStatementAst] }, $true))
    $loopTick = { param($L) $c = $L.Condition; $null -ne $c -and @($c.FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and $n.Operator -in 'Ilt', 'Ile', 'Igt', 'Ige' -and ((& $isDeadlineSide $n.Left) -or (& $isDeadlineSide $n.Right)) }, $true)).Count }
    $sinks = New-Object System.Collections.Generic.List[object]
    foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in 'Start-Sleep', 'sleep' }, $true)) {
        $arg = $null; $els = $c.CommandElements
        for ($i = 1; $i -lt $els.Count; $i++) { $e = $els[$i]
            if ($e -is [System.Management.Automation.Language.CommandParameterAst]) { if ($e.ParameterName -match '^(?:s|se|sec|seco|secon|second|seconds|m|mi|mil|milliseconds|milli\w*|duration)$') { $arg = if ($e.Argument) { $e.Argument } elseif ($i + 1 -lt $els.Count) { $els[$i + 1] } else { $null }; break } }
            elseif ($null -eq $arg) { $arg = $e; break } }
        if ($arg) { $sinks.Add(@{ Node = $c; Arg = $arg; Rule = 'wait' }) } }
    $isWaitBlock = { param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand -and $n.CommandElements.Count -ge 2 -and $n.CommandElements[0].Extent.Text -match '(?i)(?:^\$|\.)\w*(?:Sleep|Wait)\w*$' }
    foreach ($c in $ast.FindAll($isWaitBlock, $true)) { if ($c.CommandElements[1] -isnot [System.Management.Automation.Language.CommandParameterAst]) { $sinks.Add(@{ Node = $c; Arg = $c.CommandElements[1]; Rule = 'wait' }) } }   # G0c: a waiting script block (& $Sys.Sleep 1)
    foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Member.Extent.Text -in 'WaitForExit', 'WaitOne', 'Wait' -and $n.Arguments.Count -ge 1 }, $true)) { $sinks.Add(@{ Node = $c; Arg = $c.Arguments[0]; Rule = 'wait' }) }
    foreach ($c in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Member.Extent.Text -in 'AddSeconds', 'AddMilliseconds', 'AddMinutes', 'FromSeconds', 'FromMilliseconds', 'FromMinutes' -and $n.Arguments.Count -ge 1 }, $true)) { $sinks.Add(@{ Node = $c; Arg = $c.Arguments[0]; Rule = 'deadline' }) }
    foreach ($b in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.BinaryExpressionAst] -and $n.Operator -in 'Ilt', 'Ile', 'Igt', 'Ige' }, $true)) {
        $dl = & $isDeadlineSide $b.Left; $dr = & $isDeadlineSide $b.Right
        if ($dl -xor $dr) { $sinks.Add(@{ Node = $b; Arg = $(if ($dl) { $b.Right } else { $b.Left }); Rule = 'deadline' }); continue }
        $lp = @($loops | Where-Object { $null -ne $_.Condition -and $_.Condition.Extent.StartOffset -le $b.Extent.StartOffset -and $_.Condition.Extent.EndOffset -ge $b.Extent.EndOffset })
        if ($lp.Count -and -not $dl -and -not $dr) {
            $body = $lp[0].Body; $waits = @($body.FindAll({ param($n) ($n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in 'Start-Sleep', 'sleep') -or ($n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Member.Extent.Text -in 'WaitForExit', 'WaitOne', 'Wait') -or (& $isWaitBlock $n) }, $true)).Count
            $side = if ($b.Left -is [System.Management.Automation.Language.VariableExpressionAst]) { $b.Right } elseif ($b.Right -is [System.Management.Automation.Language.VariableExpressionAst]) { $b.Left } else { $null }
            if ($waits -and $side) { $sinks.Add(@{ Node = $b; Arg = $side; Rule = 'wait-count' }) } } }
    foreach ($s in $sinks) {
        if ($s.Rule -eq 'wait') { $polled = @($loops | Where-Object { $_.Body.Extent.StartOffset -le $s.Node.Extent.StartOffset -and $_.Body.Extent.EndOffset -ge $s.Node.Extent.EndOffset -and (& $loopTick $_) }).Count; if ($polled) { continue } }
        foreach ($h in (& $parts $s.Arg $s.Rule)) { if ($s.Rule -eq 'wait-count' -and $h.Value -lt 2) { continue }; $h.Use = $s.Node.Extent.StartLineNumber; $h } }
}
# Python: time.sleep durations of one script (literal, or a module-level NAME = number).
function Get-AvbHcPyFindings([string]$Text) {
    $s = [regex]::Replace($Text, '"(?:\\.|[^"\\\n])*"|''(?:\\.|[^''\\\n])*''|#[^\n]*', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) if ($m.Value[0] -eq '#') { '' } else { $m.Value[0] + (' ' * ($m.Value.Length - 2)) + $m.Value[0] } })
    $defs = @{}; foreach ($m in [regex]::Matches($s, '(?m)^([A-Za-z_]\w*)[ \t]*=[ \t]*([0-9][0-9_]*(?:\.[0-9]+)?)[ \t]*\r?$')) { $defs[$m.Groups[1].Value] = @{ Line = (Get-AvbCLine $s $m.Index); Value = [double]($m.Groups[2].Value -replace '_', '') } }
    foreach ($m in [regex]::Matches($s, '\btime\.sleep\s*\(')) {
        $sp = Split-AvbCCall $s ($m.Index + $m.Length - 1); if (-not $sp -or -not $sp.Args.Count) { continue }; $a = $sp.Args[0].Trim(); $use = Get-AvbCLine $s $m.Index
        if ($a -match '^[0-9][0-9_]*(?:\.[0-9]+)?$') { @{ Line = $use; Rule = 'wait'; Name = ''; Value = [double]($a -replace '_', ''); Use = $use } }
        elseif ($defs.ContainsKey($a)) { @{ Line = $defs[$a].Line; Rule = 'wait'; Name = $a; Value = $defs[$a].Value; Use = $use } } }
}
$hcBad = @()
$hcFiles = [ordered]@{
    'tests/fx/hc.h' = @'
#pragma once
#define HDR_WAIT_MS 1500 /*@hdr*/
#define HDR_CAP 32
'@
    'tests/fx/hc.c' = @'
#include "hc.h"
#include "hc_params.h"
#define SETTLE_MS 5000 /*@settle*/
#define BUF_N 64
#define ITER_N 200 /*@iter*/
#define BOUND_MS (60u * 1000u) /*@bound*/
static const DWORD kPollMs = 250; /*@poll*/
static DWORD g_dl = GetTickCount() + 9000; /*@filescope*/
static void wait_link(HANDLE h, DWORD bound_ms) { DWORD t0 = GetTickCount(); while (GetTickCount() - t0 < bound_ms) { Sleep(10); } } /*@wpoll*/
static void ioctl_once(HANDLE h) { (void)h; }
static void pause_ms(DWORD ms) { Sleep(ms); }
#define SAMPLES_N 100 /*@samples*/
static long long qpc_elapsed(void) { LARGE_INTEGER t0, now; long long ns; QueryPerformanceCounter(&t0); QueryPerformanceCounter(&now); ns = now.QuadPart - t0.QuadPart; return ns; }
static int count_ok(const int *v) { int ns = 0; int k; for (k = 0; k < 4; k++) { if (ns > 2) break; if (v[k] > 0) ns++; } return ns; }
static void measure(HANDLE h) {
    int r;
    for (r = 0; r < 5; r++) { /*@mloop*/
        DWORD t0 = GetTickCount();
        WaitForSingleObject(h, 2000); /*@mwait*/
        DWORD lat = GetTickCount() - t0;
        if (lat > 1500) { printf("slow\n"); }
    }
}
static void settle(int status) {
    for (;;) {
        if (status < 3) break;
        Sleep(100); /*@spoll*/
    }
}
#define EVT_WAIT_MS 4500 /*@evt*/
#define HOLD_STIM_MS 400 /*@stim*/
#define TERN_MS 4000 /*@tern*/
#define KIND_HOLD 2
#define LIFE_S 300 /*@life*/
#define ARM_MS 5000 /*@arm*/
#define ARG_ITER 50 /*@argiter*/
#define ABORT_MS 3000 /*@abort*/
#define DEF_INTERVAL_S 10 /*@interval*/
#define WARM_N 5 /*@warm*/
static LONG hctl(HANDLE h, DWORD hold_ms, DWORD arm_ms, REQ *out) { out->hold_ms = hold_ms; out->arm_timeout_ms = arm_ms; (void)h; return 0; }
static DWORD left_of(DWORD t0, DWORD ms) { DWORD e = GetTickCount() - t0; return e >= ms ? 0 : ms - e; }
static BOOL wait_left(HANDLE ev, DWORD t0, DWORD ms) { DWORD left = left_of(t0, ms); return WaitForSingleObject(ev, left) == 0; }
static void stimuli(HANDLE h, int k) {
    REQ r; ARGS a; FILETIME t; LONG acc = 0; int i;
    r.hold_ms = HOLD_STIM_MS;
    r.hold_ms = (k == KIND_HOLD) ? TERN_MS : 0u;
    r.expiry_100ns = t.QuadPart + (unsigned __int64)LIFE_S * 10000000ULL;
    r.sequence_id = 0xD100;
    a.iterations = ARG_ITER;
    if (r.hold_ms == HOLD_STIM_MS) { acc++; }
    (void)hctl(h, 0, ARM_MS, &r);
    (void)wait_left(h, GetTickCount(), ABORT_MS);
    EvtNext(h, 1, &r, EVT_WAIT_MS, 0, &acc);
    for (i = 0; i < 12; i++) { ioctl_once(h); } /*@lititer*/
    for (i = 0; i < 7; i++) { printf("x\n"); }
    for (i = WARM_N; i < 30; i++) { acc += i; }
}
static void sampler(int argc) {
    int interval_s = DEF_INTERVAL_S; DWORD t0 = GetTickCount();
    if (argc > 1) interval_s = 5;
    int elapsed_ms = (int)(GetTickCount() - t0);
    int sleep_ms = interval_s * 1000 - elapsed_ms;
    if (sleep_ms > 0) Sleep((DWORD)sleep_ms);
}
int main(void) {
    unsigned char buf[BUF_N]; int cap[HDR_CAP]; int i; HANDLE h = 0; DWORD dl;
    Sleep(SETTLE_MS);
    Sleep(HDR_WAIT_MS);
    Sleep(AVB_PARAM_FX_WAIT_MS);
    WaitForSingleObject(h, 3000); /*@lit*/
    WaitForSingleObject(h, INFINITE);
    Sleep(0);
    for (i = 0; i < 40; i++) { Sleep(kPollMs); } /*@loop*/
    for (i = 0; i < BUF_N; i++) { buf[i] = 0; }
    for (i = 0; i < HDR_CAP; i++) { cap[i] = 0; }
    for (i = 0; i < 6; i++) { buf[i] = 1; }
    for (i = 0; i < ITER_N; i++) { ioctl_once(h); }
    { long long samples[SAMPLES_N]; for (i = 0; i < SAMPLES_N; i++) { samples[i] = qpc_elapsed(); } }
    for (i = 0; i < 3; i++) { wait_link(h, AVB_PARAM_FX_WAIT_MS); } /*@helperloop*/
    wait_link(h, BOUND_MS);
    wait_link(h, 7000); /*@helper*/
    pause_ms(1200); /*@onearg*/
    dl = GetTickCount() + 8000; /*@deadline*/
    printf("Sleep(5000)\n");
    /* Sleep(7000); */
    return 0;
}
'@
    'tests/fx/off.c' = @'
int main(void) { Sleep(2000); return 0; }
'@
    'tests/fx/man.c' = @'
int main(void) {
    Sleep(2500); /*@man*/
    return 0;
}
'@
    'tests/fx/hc.ps1' = @'
param([int]$DeployTimeoutSeconds = 600) #@psparam
$MarkerWait = 10 #@psvar
Start-Sleep -Seconds $MarkerWait
Start-Sleep -Milliseconds 1500 #@pslit
$p = Start-Process -FilePath 'cmd.exe' -PassThru
$null = $p.WaitForExit($DeployTimeoutSeconds * 1000)
$deadline = (Get-Date).AddSeconds(45) #@psdl
for ($i = 0; $i -lt 5; $i++) { #@psloop
    Start-Sleep -Milliseconds 200 #@psloopwait
}
$Wait2 = 12 #@pscopy
$w = $Wait2
$null = $p.WaitForExit($w * 1000)
& $Sys.Sleep 3 #@pssys
Write-Host 'Start-Sleep -Seconds 99'
# Start-Sleep -Seconds 77
Start-Sleep -Seconds 0
'@
    'tests/fx/hc.py' = @'
import time
WAIT_S = 4  #@pyvar
time.sleep(WAIT_S)
time.sleep(3)  #@pylit
print("time.sleep(9)")
# time.sleep(8)
'@
}
# marker -> expected rule and value (the file and line come from the marker's position)
$hcWant = [ordered]@{ hdr = 'wait=1500'; settle = 'wait=5000'; iter = 'iterations=200'; bound = 'helper=60000'; poll = 'wait=250'; lit = 'wait=3000'
                      loop = 'wait-count=40'; helperloop = 'wait-count=3'; helper = 'helper=7000'; onearg = 'helper=1200'; deadline = 'deadline=8000'; filescope = 'deadline=9000'; samples = 'iterations=100'; mloop = 'wait-count=5'; mwait = 'wait=2000'; spoll = 'wait=100'; man = 'wait=2500'
                      psparam = 'wait=600'; psvar = 'wait=10'; pslit = 'wait=1500'; psdl = 'deadline=45'; psloop = 'wait-count=5'; psloopwait = 'wait=200'
                      pyvar = 'wait=4'; pylit = 'wait=3'
                      # #486 AC-16/17 G0c: polling periods, literal and start-value iteration counts, stimuli written to a time or count
                      # member of a request (also through a helper), values reaching a wait through local variables, EvtNext,
                      # PowerShell copies and a waiting script block
                      wpoll = 'poll=10'; evt = 'wait=4500'; stim = 'stimulus=400'; tern = 'stimulus=4000'; life = 'stimulus=300'; arm = 'helper=5000'
                      argiter = 'stimulus=50'; abort = 'helper=3000'; interval = 'wait=10'; warm = 'iterations=5'; lititer = 'iterations=12'
                      pscopy = 'wait=12'; pssys = 'wait=3' }
$hcMark = @{}
foreach ($fp in $hcFiles.Keys) { $ln = 0; foreach ($l in ($hcFiles[$fp] -split "`r?`n")) { $ln++; foreach ($mm in [regex]::Matches($l, '[/#]\*?@(\w+)')) { $hcMark[$mm.Groups[1].Value] = "${fp}:$ln" } } }
foreach ($k in $hcWant.Keys) { if (-not $hcMark.ContainsKey($k)) { $hcBad += "fixture: marker @$k not found" } }
$hcProg = { param([string]$Id, [string]$Kind, [string]$Suite, $Policy, [string]$Script)
    $p = [ordered]@{ id = $Id; kind = $Kind }; if ($Script) { $p['script'] = $Script }
    $p['invocations'] = @([pscustomobject]@{ runnerKey = $Id; arguments = @(); executionPolicy = $(if ($Policy) { $Policy } else { [pscustomobject]@{ safetyClass = 'ReadOnly'; fixedTimeoutSeconds = $null; perAdapterTimeout = $null } })
                                             suiteMemberships = @([pscustomobject]@{ suiteId = $Suite; disposition = 'scheduled'; order = 1 }) })
    [pscustomobject]$p }
$hcReg = { param([string]$HcSuite = 'HardwareUnit') [pscustomobject]@{ programs = @(
    (& $hcProg 'fx_hc' 'executable' $HcSuite ([pscustomobject]@{ safetyClass = 'ReadOnly'; fixedTimeoutSeconds = $null; perAdapterTimeout = [pscustomobject]@{ Seconds = 90 } })),
    (& $hcProg 'fx_off' 'executable' 'Unit'), (& $hcProg 'fx_man' 'executable' 'HardwareManualExecution'),
    (& $hcProg 'fx_ps' 'script' 'HardwareIntegration' $null 'tests/fx/hc.ps1'), (& $hcProg 'fx_py' 'script' 'HardwareUnit' $null 'tests/fx/hc.py')) } }
$hcClosures = @{ fx_hc = @('tests/fx/hc.c', 'tests/fx/hc.h'); fx_off = @('tests/fx/off.c'); fx_man = @('tests/fx/man.c'); fx_ps = @('tests/fx/hc.ps1'); fx_py = @('tests/fx/hc.py') }
$hcKey = { param($f) "$($f.Path):$($f.Line) $($f.Rule)=$($f.Value)" }
if (-not (Get-Command Get-AvbHardcodedParameterFindings -ErrorAction SilentlyContinue)) { $hcBad += 'no detector: Get-AvbHardcodedParameterFindings is not defined in this checker' }
else {
    $got = @(Get-AvbHardcodedParameterFindings -Registry (& $hcReg) -Files $hcFiles -Closures $hcClosures)
    $gotKeys = @($got | ForEach-Object { & $hcKey $_ } | Sort-Object)
    $wantKeys = @(foreach ($k in $hcWant.Keys) { if ($hcMark.ContainsKey($k)) { "$($hcMark[$k]) $($hcWant[$k])" } }) | Sort-Object
    foreach ($w in $wantKeys) { if ($gotKeys -cnotcontains $w) { $hcBad += "missed: $w" } }
    foreach ($g in $gotKeys) { if ($wantKeys -cnotcontains $g) { $hcBad += "not expected: $g" } }
    # budget coupling: a finding of fx_hc names its authored budget, fx_man has none
    $lit = @($got | Where-Object { "$($_.Path):$($_.Line)" -ceq $hcMark['lit'] })
    if ($lit.Count -ne 1 -or (@($lit[0].Coupled) -join ',') -cne 'fx_hc') { $hcBad += "coupling: the finding at $($hcMark['lit']) names budget [$(@($lit | ForEach-Object { $_.Coupled }) -join ',')], expected [fx_hc]" }
    $man = @($got | Where-Object { "$($_.Path):$($_.Line)" -ceq $hcMark['man'] })
    if ($man.Count -ne 1 -or @($man[0].Coupled).Count -ne 0) { $hcBad += "coupling: the finding at $($hcMark['man']) names an authored budget, expected none" }
    # counter-checks: the wait made registry-owned is no finding any more; fx_hc moved to Unit only takes its files out of scope
    $f2 = [ordered]@{}; foreach ($k in $hcFiles.Keys) { $f2[$k] = $hcFiles[$k] }; $f2['tests/fx/hc.c'] = $f2['tests/fx/hc.c'].Replace('Sleep(SETTLE_MS);', 'Sleep(AVB_PARAM_FX_SETTLE_MS);')
    $g2 = @(Get-AvbHardcodedParameterFindings -Registry (& $hcReg) -Files $f2 -Closures $hcClosures | ForEach-Object { & $hcKey $_ })
    if ($g2 -ccontains "$($hcMark['settle']) wait=5000") { $hcBad += 'counter-check: SETTLE_MS is still a finding after its only wait uses a registry-owned AVB_PARAM_ value' }
    if ($g2.Count -ne $gotKeys.Count - 1) { $hcBad += "counter-check: registry-owned wait changed $($gotKeys.Count) findings to $($g2.Count), expected one fewer" }
    $g3 = @(Get-AvbHardcodedParameterFindings -Registry (& $hcReg 'Unit') -Files $hcFiles -Closures $hcClosures | ForEach-Object { & $hcKey $_ })
    if (@($g3 | Where-Object { $_ -like 'tests/fx/hc.c:*' -or $_ -like 'tests/fx/hc.h:*' }).Count) { $hcBad += "counter-check: fx_hc in Unit only still yields [$(@($g3 | Where-Object { $_ -like 'tests/fx/hc.[ch]:*' }) -join ' | ')]" }
    Write-Host ("  hardcoded-parameter fixtures: {0} finding(s), {1} expected; registry-owned counter-check {2}; offline-scope counter-check {3}" -f $gotKeys.Count, $wantKeys.Count, $g2.Count, $g3.Count)
}
Write-Check 'hardcoded-parameters-fixtures' $hcBad
# Real tree: every finding is open AC-16/17 work (a value to migrate into the registry, or to classify there), listed and
# not judged - the same treatment as the open AC-16/17 parameters above.  The summary separates the values an authored
# budget depends on (#486 Q 2026-12-15: those first).
$hcSw = [System.Diagnostics.Stopwatch]::StartNew()
$hcReal = @(Get-AvbHardcodedParameterFindings -Registry $R -Files $script:CheckoutFiles -Closures $mainAccounting.Closures | Sort-Object Path, Line, Name)
foreach ($f in $hcReal) {
    Write-Host ("  OPEN-HARDCODED {0}:{1} {2}{3} [{4}] used {5}; programs {6}{7}" -f $f.Path, $f.Line, $(if ($f.Name) { "$($f.Name)=" } else { '' }), $f.Value, $f.Rule, $f.Use, ($f.Programs -join ','), $(if ($f.Coupled.Count) { "; authored budget $($f.Coupled -join ',')" } else { '' }))
}
$hcCoupled = @($hcReal | Where-Object { $_.Coupled.Count })
Write-Host ("  hardcoded test configuration (real tree): {0} finding(s) in {1} file(s); {2} in {3} file(s) under an authored budget; {4:N1} s" -f $hcReal.Count, @($hcReal | ForEach-Object { $_.Path } | Sort-Object -Unique).Count, $hcCoupled.Count, @($hcCoupled | ForEach-Object { $_.Path } | Sort-Object -Unique).Count, $hcSw.Elapsed.TotalSeconds)

# ---------------------------------------------------------------------------------------------------------------------
# Reader contract (#486 comment 7447283608): Read-AvbTestRegistry returns the file's model complete and unchanged
# ---------------------------------------------------------------------------------------------------------------------
# A valid synthetic registry with deliberately unsorted programs[], invocations[] and issueRefs, argument vectors of three,
# one and no elements, object keys in another order than the schema, and a non-ASCII character (UTF-8 decoding) is
# written to a temporary file and read through the reader.  The expected model is read independently with .NET's
# JavaScriptSerializer.  Both are flattened into 'path = value' lines: object keys are compared as a set (their order is
# no registry data), array elements by index with the array length, scalars with their JSON type.  Control mutations of
# the reader's model must be reported by the comparison, a mere key reordering must not.
function ConvertTo-ContractLines($Node, [string]$Path, $Out) {
    if ($null -eq $Node) { $Out.Add("$Path = null"); return }
    $keys = $null
    if ($Node -is [System.Management.Automation.PSCustomObject]) { $keys = [string[]]@($Node.PSObject.Properties | ForEach-Object { $_.Name }) }
    elseif ($Node -is [System.Collections.IDictionary]) { $keys = [string[]]@($Node.Keys) }
    if ($null -ne $keys) {
        [System.Array]::Sort($keys, [System.StringComparer]::Ordinal)
        $Out.Add("$Path = {$($keys -join ',')}")
        foreach ($k in $keys) {
            # Plain assignments: an if-expression would pass the value through the pipeline, which unrolls a one-element
            # array into its element and an empty array into $null, so neither argument boundary could be compared.
            if ($Node -is [System.Collections.IDictionary]) { $v = $Node[$k] } else { $v = $Node.PSObject.Properties[$k].Value }
            ConvertTo-ContractLines $v "$Path.$k" $Out
        }
        return
    }
    if ($Node -is [string]) { $Out.Add("$Path = string:$Node"); return }
    if ($Node -is [bool]) { $Out.Add("$Path = bool:$Node"); return }
    if ($Node -is [System.Collections.IList]) { $Out.Add("$Path = array[$($Node.Count)]"); for ($i = 0; $i -lt $Node.Count; $i++) { ConvertTo-ContractLines $Node[$i] "$Path[$i]" $Out }; return }
    $Out.Add("$Path = number:$(([decimal]$Node).ToString([System.Globalization.CultureInfo]::InvariantCulture))")
}
function Compare-ContractModel($Expected, $Actual) {
    $e = New-Object System.Collections.Generic.List[string]; ConvertTo-ContractLines $Expected '$' $e
    $a = New-Object System.Collections.Generic.List[string]; ConvertTo-ContractLines $Actual '$' $a
    $diff = @(); $n = [Math]::Max($e.Count, $a.Count)
    for ($i = 0; $i -lt $n -and $diff.Count -lt 3; $i++) {
        $x = if ($i -lt $e.Count) { $e[$i] } else { '<none>' }; $y = if ($i -lt $a.Count) { $a[$i] } else { '<none>' }
        if ($x -cne $y) { $diff += "expected '$x', reader '$y'" }
    }
    return $diff
}
if ($selfCheck) {
    $rc = @()
    $sect = [string][char]0x00A7
    $contractJson = @'
{
  "programs": [
    { "kind": "script", "id": "tests/unit/ci/contract_zeta.ps1", "script": "tests/unit/ci/contract_zeta.ps1",
      "invocations": [
        { "runnerKey": "ps1:tests/unit/ci/contract_zeta.ps1", "id": "ps1:tests/unit/ci/contract_zeta.ps1", "arguments": [],
          "suiteMemberships": [ { "order": 2, "suiteId": "ContractB", "disposition": "scheduled" } ],
          "executionPolicy": { "perAdapterTimeout": null, "safetyClass": null, "fixedTimeoutSeconds": null },
          "informationalMemberships": [], "traceability": { "issueRefs": [552, 132, 486] } } ] },
    { "id": "contract_alpha", "kind": "executable",
      "artifact": { "fileName": "contract_alpha.exe", "id": "contract_alpha", "classification": null, "buildTargetId": "contract_alpha_target" },
      "build": { "targets": [ { "properties": { "Standard": "IEEE 802.1Q SECT 8.6.8.4", "Name": "contract_alpha_target", "Output": "contract_alpha.exe", "Enabled": true, "Libs": ["b.lib", "a.lib"] }, "id": "contract_alpha_target" } ] },
      "invocations": [
        { "id": "contract_alpha --case TC-B --verbose", "runnerKey": "contract_alpha --case TC-B --verbose", "arguments": ["--case", "TC-B", "--verbose"],
          "suiteMemberships": [ { "suiteId": "ContractB", "disposition": "scheduled", "order": 1 },
                                { "suiteId": "ContractA", "disposition": "coverage-gap", "order": 1, "reason": "UNVERIFIED synthetic gap", "spelling": "contract_alpha.exe --case TC-B --verbose" } ],
          "executionPolicy": { "safetyClass": "ReadOnly", "fixedTimeoutSeconds": null, "perAdapterTimeout": { "Seconds": 1610 } },
          "informationalMemberships": [ { "setId": "ContractInfo", "order": 1 } ], "traceability": { "issueRefs": [486] } },
        { "id": "contract_alpha --solo", "runnerKey": "contract_alpha --solo", "arguments": ["--solo"],
          "suiteMemberships": [ { "suiteId": "ContractA", "disposition": "scheduled", "order": 1 } ],
          "executionPolicy": { "safetyClass": "Unsafe", "fixedTimeoutSeconds": 300, "perAdapterTimeout": null },
          "informationalMemberships": [], "traceability": { "issueRefs": [] } } ] }
  ],
  "suites": [ { "id": "ContractB", "defaultTimeoutSeconds": 60 }, { "defaultTimeoutSeconds": 900, "id": "ContractA" }, { "id": "ContractAll", "defaultTimeoutSeconds": 60, "derivedFrom": ["ContractB", "ContractA"] } ],
  "schemaVersion": 1
}
'@
    $contractJson = $contractJson.Replace('SECT', $sect)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("avb-registry-contract-{0}.json" -f [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($tmp, $contractJson, (New-Object System.Text.UTF8Encoding($false)))
        Add-Type -AssemblyName System.Web.Extensions
        $jss = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $expected = $jss.DeserializeObject([System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($tmp)))
        $got = Read-AvbTestRegistry -Path $tmp
        foreach ($id in $got.Problems.Keys) { foreach ($m in $got.Problems[$id]) { $rc += "valid contract fixture: $id $m" } }
        if ($null -eq $got.Registry) { $rc += 'valid contract fixture: the reader returned no model' }
        else {
            $rc += @(Compare-ContractModel $expected $got.Registry | ForEach-Object { "reader model differs: $_" })
            # Controls: the comparison sees each defect class in the reader's model, and ignores a key reordering.
            $controls = @(
                @{ Name = 'programs[] order'; Mutate = { param($r) $r.programs = @($r.programs[1], $r.programs[0]) } },
                @{ Name = 'invocations[] order'; Mutate = { param($r) $p = $r.programs[1]; $p.invocations = @($p.invocations[1], $p.invocations[0]) } },
                @{ Name = 'issueRefs order'; Mutate = { param($r) $t = $r.programs[0].invocations[0].traceability; $t.issueRefs = @($t.issueRefs[2], $t.issueRefs[1], $t.issueRefs[0]) } },
                @{ Name = 'argument boundaries'; Mutate = { param($r) $v = $r.programs[1].invocations[0]; $v.arguments = @('--case TC-B', '--verbose') } },
                @{ Name = 'one-element array as scalar'; Mutate = { param($r) $r.programs[1].invocations[1].arguments = '--solo' } },
                @{ Name = 'empty array as null'; Mutate = { param($r) $r.programs[1].invocations[1].traceability.issueRefs = $null } },
                @{ Name = 'missing property'; Mutate = { param($r) $r.programs[1].invocations[0].suiteMemberships[1].PSObject.Properties.Remove('reason') } },
                @{ Name = 'changed value'; Mutate = { param($r) $r.programs[1].invocations[0].executionPolicy.perAdapterTimeout.Seconds = 1611 } }
            )
            foreach ($c in $controls) {
                $m = (Read-AvbTestRegistry -Path $tmp).Registry; & $c.Mutate $m
                if (@(Compare-ContractModel $expected $m).Count -eq 0) { $rc += "control '$($c.Name)': the comparison did not report the mutated model" }
            }
            $m = (Read-AvbTestRegistry -Path $tmp).Registry
            $reordered = New-Object psobject
            $rootProps = @($m.PSObject.Properties | ForEach-Object { $_ }); [System.Array]::Reverse($rootProps)
            foreach ($p in $rootProps) { $reordered | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }
            $keyDiff = @(Compare-ContractModel $expected $reordered)
            if ($keyDiff.Count -gt 0) { $rc += "control 'key order': a reordering of object keys was reported: $($keyDiff[0])" }
        }
    } catch { $rc += "reader contract not evaluated: $($_.Exception.Message)" }
    finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
    Write-Check 'reader-contract' $rc

    # PR #551 review (r4854548332, r4854548396, r4854548458), on the same synthetic registry, every case from a fresh read:
    # reader-arguments        arguments is an array of strings (an empty array included); missing, null, a scalar and any
    #                         element that is no string are reader findings, so no consumer builds or starts from them.
    # reader-suite-name-case  -Suite is matched case-insensitively (as the former ValidateSet and suite switch did), and the
    #                         memberships are resolved under the declared spelling of the suite.
    # reader-derived-once     a derived suite selects an invocation that belongs to several of its parts once, at its first
    #                         position under that position's spelling; two variants of one executable stay two entries.
    $ra = @(); $rs = @(); $rd = @()
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("avb-registry-contract-{0}.json" -f [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($tmp, $contractJson, (New-Object System.Text.UTF8Encoding($false)))
        $argCases = @(
            @{ Name = 'missing'; Mutate = { param($v) $v.PSObject.Properties.Remove('arguments') } },
            @{ Name = 'null'; Mutate = { param($v) $v.arguments = $null } },
            @{ Name = 'scalar'; Mutate = { param($v) $v.arguments = '--solo' } },
            @{ Name = 'null element'; Mutate = { param($v) $v.arguments = @('--solo', $null) } },
            @{ Name = 'number element'; Mutate = { param($v) $v.arguments = @('--solo', 1) } },
            @{ Name = 'object element'; Mutate = { param($v) $v.arguments = @([pscustomobject]@{ value = '--solo' }) } }
        )
        foreach ($c in $argCases) {
            $m = (Read-AvbTestRegistry -Path $tmp).Registry; & $c.Mutate $m.programs[1].invocations[1]
            $t = Test-AvbTestRegistry $m; $f = @(@($t['registry-schema']) + @($t['registry-identities']))
            if (-not @($f | Where-Object { $_ -match "invocation 'contract_alpha --solo'" -and $_ -match 'arguments' })) {
                $ra += "arguments $($c.Name): no reader finding names invocation 'contract_alpha --solo' and its arguments (findings: $(if ($f.Count) { $f -join ' | ' } else { 'none' }))"
            }
        }
        $m = (Read-AvbTestRegistry -Path $tmp).Registry; $m.programs[1].invocations[1].arguments = @()
        $t = Test-AvbTestRegistry $m; $f = @(@($t['registry-schema']) + @($t['registry-identities']))
        if ($f.Count) { $ra += "arguments empty array: reported ($($f -join ' | ')); an empty vector is valid" }

        $m = (Read-AvbTestRegistry -Path $tmp).Registry
        foreach ($pair in @(@('ContractAll', 'contractall'), @('ContractAll', 'CONTRACTALL'), @('ContractB', 'contractb'))) {
            $want = Get-AvbTestSuiteSelection -Registry $m -Suite $pair[0]; $got = Get-AvbTestSuiteSelection -Registry $m -Suite $pair[1]
            if (-not $got.Known) { $rs += "-Suite '$($pair[1])': not declared (the registry declares '$($pair[0])')" }
            elseif ((@($got.Scheduled) -join '|') -cne (@($want.Scheduled) -join '|') -or (@($got.CoverageGaps.Keys) -join '|') -cne (@($want.CoverageGaps.Keys) -join '|') -or
                    (@($got.AttendedOnly.Keys) -join '|') -cne (@($want.AttendedOnly.Keys) -join '|')) {
                $rs += "-Suite '$($pair[1])': '$(@($got.Scheduled) -join '|')' differs from '$($pair[0])': '$(@($want.Scheduled) -join '|')'"
            }
        }
        if ((Get-AvbTestSuiteSelection -Registry $m -Suite 'ContractC').Known) { $rs += "-Suite 'ContractC' resolved although no suite of that name is declared" }

        $m = (Read-AvbTestRegistry -Path $tmp).Registry; $solo = $m.programs[1].invocations[1]
        $solo.suiteMemberships = @(@($solo.suiteMemberships) + @([pscustomobject]@{ suiteId = 'ContractB'; disposition = 'scheduled'; order = 3; spelling = 'contract_alpha.exe --solo' }))
        $t = Test-AvbTestRegistry $m; $f = @(@($t['registry-schema']) + @($t['registry-identities']))
        if ($f.Count) { $rd += "overlap fixture invalid: $($f -join ' | ')" }
        $got = @((Get-AvbTestSuiteSelection -Registry $m -Suite 'ContractAll').Scheduled) -join '|'
        $exp = 'contract_alpha --case TC-B --verbose|ps1:tests/unit/ci/contract_zeta.ps1|contract_alpha.exe --solo'
        if ($got -cne $exp) { $rd += "ContractAll with contract_alpha --solo scheduled in ContractB and ContractA: '$got', expected '$exp'" }
    } catch { $ra += "not evaluated: $($_.Exception.Message)" }
    finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
    Write-Check 'reader-arguments' $ra
    Write-Check 'reader-suite-name-case' $rs
    Write-Check 'reader-derived-once' $rd

    # DES-C-TEST-011 (#591), on the same synthetic registry, every case from a fresh read:
    # reader-test-cases     traceability.testCases of a program (section 9.1, decision Q6): each { id, testIssue } once per
    #                       program, testIssue an issue number or null; an invocation's testCaseIds name only those ids; no
    #                       issueRefs repeat a TEST issue of testCases.  Valid data gives no finding, each defect one naming
    #                       its record.
    # reader-adapter-types  the root section adapterTypes (section 9.2): priority classes with failureMakesCiRed, types with
    #                       a known priority and device symbols, no device under two types; resolved against
    #                       include/intel_pci_ids.h with the section hash every run records (#444 AC7); an unknown device is
    #                       an unknown type, treated like the first (highest) priority class.
    $rt = @(); $ry = @()
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("avb-registry-contract-{0}.json" -f [guid]::NewGuid().ToString('N'))
    $findings = { param($m) $t = Test-AvbTestRegistry $m; @(@($t['registry-schema']) + @($t['registry-identities'])) }
    $part = 'cases'   # an exception fails the check whose part was running
    try {
        [System.IO.File]::WriteAllText($tmp, $contractJson, (New-Object System.Text.UTF8Encoding($false)))
        $withCases = { param($m)
            $p = $m.programs[1]
            $p | Add-Member -NotePropertyName traceability -NotePropertyValue ([pscustomobject]@{ testCases = @([pscustomobject]@{ id = 'TC-B-001'; testIssue = 588 }, [pscustomobject]@{ id = 'TC-B-002'; testIssue = $null }) })
            $p.invocations[0].traceability | Add-Member -NotePropertyName testCaseIds -NotePropertyValue @('TC-B-001')
            $m }
        $m = & $withCases (Read-AvbTestRegistry -Path $tmp).Registry
        $f = @(& $findings $m)
        if ($f.Count) { $rt += "valid testCases reported: $($f -join ' | ')" }
        # The selection index carries the program's case -> TEST issue map for each of its invocations (#585 interface part,
        # #592 F6): the runner hands it to the report; a case with testIssue null stays in the map as null (unmapped).
        $ixc = (Get-AvbTestSuiteSelection -Registry $m -Suite 'Unit').Index
        $ia = $ixc['contract_alpha --case TC-B --verbose']
        $got = if ($null -eq $ia -or $null -eq $ia['TestCases']) { '<none>' } else { @($ia.TestCases.Keys | Sort-Object | ForEach-Object { "$_=$(if ($null -eq $ia.TestCases[$_]) { 'null' } else { $ia.TestCases[$_] })" }) -join ',' }
        if ($got -cne 'TC-B-001=588,TC-B-002=null') { $rt += "index TestCases of contract_alpha: $got, expected TC-B-001=588,TC-B-002=null" }
        $iz = $ixc['ps1:tests/unit/ci/contract_zeta.ps1']
        if ($null -ne $iz -and ($null -eq $iz['TestCases'] -or $iz.TestCases.Count)) { $rt += "a program without testCases: index TestCases $(if ($null -eq $iz['TestCases']) { 'missing' } else { 'not empty' }), expected an empty map" }
        $caseDefects = [ordered]@{
            'duplicate id'          = @({ param($m) $m.programs[1].traceability.testCases[1].id = 'TC-B-001' }, "program 'contract_alpha'", 'TC-B-001')
            'unknown testCaseIds'   = @({ param($m) $m.programs[1].invocations[0].traceability.testCaseIds = @('TC-B-009') }, "invocation 'contract_alpha --case TC-B --verbose'", 'TC-B-009')
            'issueRefs repeats'     = @({ param($m) $m.programs[1].invocations[0].traceability.issueRefs = @(486, 588) }, "invocation 'contract_alpha --case TC-B --verbose'", '588')
            'issueRefs repeats #N'  = @({ param($m) $m.programs[1].traceability | Add-Member -NotePropertyName issueRefs -NotePropertyValue @('#588') }, "program 'contract_alpha'", '#588')
            'testIssue no number'   = @({ param($m) $m.programs[1].traceability.testCases[0].testIssue = '588' }, "program 'contract_alpha'", 'testIssue')
            'extra property'        = @({ param($m) $m.programs[1].traceability.testCases[0] | Add-Member -NotePropertyName requirement -NotePropertyValue 578 }, "program 'contract_alpha'", 'requirement')
            'testCases not array'   = @({ param($m) $m.programs[1].traceability.testCases = 'TC-B-001' }, "program 'contract_alpha'", 'testCases')
            'testCaseIds no cases'  = @({ param($m) $m.programs[0].invocations[0].traceability | Add-Member -NotePropertyName testCaseIds -NotePropertyValue @('TC-Z-001') }, "invocation 'ps1:tests/unit/ci/contract_zeta.ps1'", 'TC-Z-001')
        }
        foreach ($k in $caseDefects.Keys) {
            $m = & $withCases (Read-AvbTestRegistry -Path $tmp).Registry; & $caseDefects[$k][0] $m
            $f = @(& $findings $m)
            if (-not @($f | Where-Object { $_.Contains($caseDefects[$k][1]) -and $_.Contains($caseDefects[$k][2]) })) { $rt += "${k}: no finding names $($caseDefects[$k][1]) and '$($caseDefects[$k][2])' (findings: $(if ($f.Count) { $f -join ' | ' } else { 'none' }))" }
        }

        $part = 'types'
        $withTypes = { param($m)
            $m | Add-Member -NotePropertyName adapterTypes -NotePropertyValue ([pscustomobject]@{
                priorityClasses = @([pscustomobject]@{ id = 'HI'; failureMakesCiRed = $true }, [pscustomobject]@{ id = 'LO'; failureMakesCiRed = $false })
                types = @([pscustomobject]@{ id = 'TA'; priority = 'HI'; devices = @('INTEL_DEV_I226_V', 'INTEL_DEV_I226_LM') },
                          [pscustomobject]@{ id = 'TB'; priority = 'LO'; devices = @('INTEL_DEV_I219_V') },
                          [pscustomobject]@{ id = 'TC'; priority = 'LO'; devices = @() }) })
            $m }
        $m = & $withTypes (Read-AvbTestRegistry -Path $tmp).Registry
        $f = @(& $findings $m)
        if ($f.Count) { $ry += "valid adapterTypes reported: $($f -join ' | ')" }
        $pol = Get-AvbAdapterTypes -Registry $m
        if (@($pol.Problems).Count) { $ry += "valid adapterTypes not resolved: $($pol.Problems -join ' | ')" }
        if ($pol.Sha256 -notmatch '^[0-9a-f]{64}$') { $ry += "section hash '$($pol.Sha256)'" }
        $look = { param($did) $t = Get-AvbAdapterTypeOf -Policy $pol -DeviceId $did; "$did=$($t.Type)/$($t.Priority)/$($t.Known)/$($t.FailureMakesCiRed)" }
        $got = @('0x125C', '0x125B', '0x15B8', '0x1539' | ForEach-Object { & $look $_ }) -join ' '
        $want = '0x125C=TA/HI/True/True 0x125B=TA/HI/True/True 0x15B8=TB/LO/True/False 0x1539=/HI/False/True'
        if ($got -cne $want) { $ry += "device lookup: '$got', expected '$want'" }
        if ((@($pol.Types | ForEach-Object { "$($_.Id):$(@($_.Devices).Count)" }) -join ' ') -cne 'TA:2 TB:1 TC:0') { $ry += "types: $(@($pol.Types | ForEach-Object { "$($_.Id):$(@($_.Devices).Count)" }) -join ' ')" }
        # The hash follows the data: a moved priority, an added and a removed type each give another hash; a reread the same.
        $h0 = $pol.Sha256
        if ((Get-AvbAdapterTypes -Registry (& $withTypes (Read-AvbTestRegistry -Path $tmp).Registry)).Sha256 -cne $h0) { $ry += 'the same section gives another hash' }
        foreach ($change in @({ param($m) $m.adapterTypes.types[1].priority = 'HI' }, { param($m) $m.adapterTypes.types = @($m.adapterTypes.types[0], $m.adapterTypes.types[1]) },
                              { param($m) $m.adapterTypes.types += [pscustomobject]@{ id = 'TD'; priority = 'LO'; devices = @('INTEL_DEV_I217_V') } })) {
            $m = & $withTypes (Read-AvbTestRegistry -Path $tmp).Registry; & $change $m
            if ((Get-AvbAdapterTypes -Registry $m).Sha256 -ceq $h0) { $ry += "changed section kept the hash: $change" }
        }
        $typeDefects = [ordered]@{
            'device under two types'  = @({ param($m) $m.adapterTypes.types[1].devices = @('INTEL_DEV_I226_V') }, 'INTEL_DEV_I226_V')
            'unknown priority'        = @({ param($m) $m.adapterTypes.types[1].priority = 'P9' }, 'P9')
            'duplicate type'          = @({ param($m) $m.adapterTypes.types[1].id = 'TA' }, "'TA'")
            'duplicate class'         = @({ param($m) $m.adapterTypes.priorityClasses[1].id = 'HI' }, "'HI'")
            'flag no boolean'         = @({ param($m) $m.adapterTypes.priorityClasses[0].failureMakesCiRed = 'yes' }, 'failureMakesCiRed')
            'device no symbol'        = @({ param($m) $m.adapterTypes.types[0].devices = @('0x125C') }, '0x125C')
            'extra property'          = @({ param($m) $m.adapterTypes | Add-Member -NotePropertyName adapters -NotePropertyValue @() }, "'adapters'")
        }
        foreach ($k in $typeDefects.Keys) {
            $m = & $withTypes (Read-AvbTestRegistry -Path $tmp).Registry; & $typeDefects[$k][0] $m
            $f = @(& $findings $m)
            if (-not @($f | Where-Object { $_.Contains('adapterTypes') -and $_.Contains($typeDefects[$k][1]) })) { $ry += "${k}: no finding names adapterTypes and $($typeDefects[$k][1]) (findings: $(if ($f.Count) { $f -join ' | ' } else { 'none' }))" }
        }
        $m = & $withTypes (Read-AvbTestRegistry -Path $tmp).Registry; $m.adapterTypes.types[2].devices = @('INTEL_DEV_NO_SUCH')
        $pol = Get-AvbAdapterTypes -Registry $m
        if (-not @($pol.Problems | Where-Object { $_.Contains('INTEL_DEV_NO_SUCH') })) { $ry += "unknown symbol not reported: $($pol.Problems -join ' | ')" }
    } catch {
        $why = "not evaluated: $($_.Exception.Message) at $(($_.ScriptStackTrace -split "`n")[0])"
        if ($part -eq 'types') { $ry += $why } else { $rt += $why }
    }
    finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
    Write-Check 'reader-test-cases' $rt
    Write-Check 'reader-adapter-types' $ry

    # registry-adapter-types: the section of tests/Registry.json itself resolves against include/intel_pci_ids.h.  Which
    # types and priorities it holds is the operator's data (#444 comment 7215474575); no test repeats it.
    $rr = @()
    try {
        $real = Read-AvbTestRegistry
        if ($null -eq $real.Registry -or $null -eq $real.Registry.PSObject.Properties['adapterTypes']) { $rr += 'tests/Registry.json has no adapterTypes section' }
        else { $pol = Get-AvbAdapterTypes -Registry $real.Registry; $rr += @($pol.Problems) }
    } catch { $rr += "not evaluated: $($_.Exception.Message)" }
    Write-Check 'registry-adapter-types' $rr

    # reader-execution-contexts (DES-C-TEST-011 4.1 point 5; operator decision D4, 2026-12-22): executionPolicy.executionContexts
    #   of an invocation is optional; when present, a non-empty list of distinct execution contexts 'ci' and 'local'.  The
    #   selection index carries it (empty: every context).  Valid data gives no finding, each defect one naming the invocation.
    # registry-ci-entry-point-tests: the registered tests that start a copy of Run-Tests-CI.ps1 (design 4.1 table) run only in
    #   CI: executionContexts ['ci'], their Unit membership, disposition and order unchanged.
    $rx = @(); $rc = @()
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("avb-registry-contexts-{0}.json" -f [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($tmp, $contractJson, (New-Object System.Text.UTF8Encoding($false)))
        $inv = "invocation 'contract_alpha --case TC-B --verbose'"
        $withCtx = { param($m, $v) $m.programs[1].invocations[0].executionPolicy | Add-Member -NotePropertyName executionContexts -NotePropertyValue $v -Force; $m }
        foreach ($ok in @(, @('ci')), @(, @('local')), @(, @('ci', 'local'))) {
            $m = & $withCtx (Read-AvbTestRegistry -Path $tmp).Registry $ok[0]
            $f = @(& $findings $m)
            if ($f.Count) { $rx += "valid executionContexts [$($ok[0] -join ',')] reported: $($f -join ' | ')" }
        }
        $m = & $withCtx (Read-AvbTestRegistry -Path $tmp).Registry @('ci')
        $sel = Get-AvbTestSuiteSelection -Registry $m -Suite 'Unit'
        $ix = $sel.Index['contract_alpha --case TC-B --verbose']
        if ($null -eq $ix -or (@($ix.ExecutionContexts) -join ',') -cne 'ci') { $rx += "index ExecutionContexts [$(if ($ix) { @($ix.ExecutionContexts) -join ',' })], expected [ci]" }
        $iz = $sel.Index['ps1:tests/unit/ci/contract_zeta.ps1']
        if ($null -ne $iz -and @($iz.ExecutionContexts).Count) { $rx += "an invocation without executionContexts got [$(@($iz.ExecutionContexts) -join ',')], expected none (every context)" }
        foreach ($bad in @(@('empty', @()), @('unknown context', @('cloud')), @('twice', @('ci', 'ci')), @('no array', 'ci'), @('no string', @(1)))) {
            $m = & $withCtx (Read-AvbTestRegistry -Path $tmp).Registry $bad[1]
            $f = @(& $findings $m)
            if (-not @($f | Where-Object { $_.Contains($inv) -and $_.Contains('executionContexts') })) { $rx += "$($bad[0]): no finding names $inv and executionContexts (findings: $(if ($f.Count) { $f -join ' | ' } else { 'none' }))" }
        }
    } catch { $rx += "not evaluated: $($_.Exception.Message) at $(($_.ScriptStackTrace -split "`n")[0])" }
    finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
    Write-Check 'reader-execution-contexts' $rx
    try {
        $real = (Read-AvbTestRegistry).Registry
        $want = [ordered]@{ 'tests/unit/ci/test_hil_binary_provenance.ps1' = 21; 'tests/unit/ci/test_runner_registry_selection.ps1' = 41; 'tests/unit/ci/test_runner_results_json.ps1' = 22
                            'tests/unit/ioctl/test_health_sentinel.ps1' = 19; 'tests/unit/ioctl/test_hil_safety_gate.ps1' = 20
                            'tests/unit/ioctl/test_junit_verdict_normalization.ps1' = 16 }   # TEST-VERDICT-007..009 start a sandboxed copy
        foreach ($sp in $want.Keys) {
            $pr = @($real.programs | Where-Object { [string]$_.kind -ceq 'script' -and [string]$_.script -ceq $sp })
            $v = @(if ($pr.Count -eq 1) { @($pr[0].invocations) })
            if ($v.Count -ne 1) { $rc += "${sp}: $($v.Count) invocation(s), expected 1"; continue }
            $ctx = if ($v[0].executionPolicy.PSObject.Properties['executionContexts']) { @($v[0].executionPolicy.executionContexts) -join ',' } else { '<every context>' }
            $mem = @($v[0].suiteMemberships | ForEach-Object { "$($_.suiteId)/$($_.disposition)/$($_.order)" }) -join ','
            if ($ctx -cne 'ci' -or $mem -cne "Unit/scheduled/$($want[$sp])") { $rc += "${sp}: contexts [$ctx], memberships [$mem]; expected [ci], [Unit/scheduled/$($want[$sp])]" }
        }
    } catch { $rc += "not evaluated: $($_.Exception.Message)" }
    Write-Check 'registry-ci-entry-point-tests' $rc
}

# ---------------------------------------------------------------------------------------------------------------------
# Preservation against the committed scripts of -BaselineRef
# ---------------------------------------------------------------------------------------------------------------------
if ($BaselineRef) {
    try {
        $sha = (Invoke-GitText @('rev-parse', '--verify', '--quiet', "$BaselineRef^{commit}")).Trim()
        $bt0 = Invoke-GitText @('show', "${sha}:tools/build/Build-Tests.ps1")
        # A revision whose Build-Tests.ps1 builds from the registry (#486) has its build definitions in its tests/Registry.json.
        $reg0 = if ($bt0 -notmatch '(?m)^\s*\$AllTests\s*=') { Invoke-GitText @('show', "${sha}:tests/Registry.json") } else { '' }
        $ci0 = Invoke-GitText @('show', "${sha}:tools/test/Run-Tests-CI.ps1")
        # From #486 the runner loads the shared executor; a revision before it has none (its runner holds everything).
        $ci0 += "`n" + $(try { Invoke-GitText @('show', "${sha}:tools/lib/AvbTestExecution.ps1") } catch { '' })
        # A revision whose Run-Tests-CI.ps1 selects from the registry (#486) has its suite entries in its tests/Registry.json.
        $suites0 = if ($ci0 -notmatch '(?m)^\$UnitTests\s*=') { Invoke-GitText @('show', "${sha}:tests/Registry.json") } else { '' }
        # A revision whose Run-Tests-CI.ps1 reads its policy from the registry (#486) has it in its tests/Registry.json.
        $policy0 = if ($ci0 -notmatch '(?m)^\$HilTestSafety\s*=\s*@\{') { Invoke-GitText @('show', "${sha}:tests/Registry.json") } else { '' }
        $B0 = New-AvbRegistryBaseline $bt0 $ci0 "baseline $sha" $reg0 "tests/Registry.json at $sha" $suites0 "tests/Registry.json suites at $sha" $policy0 "tests/Registry.json policy at $sha"
        Write-Host "baseline $BaselineRef = $sha (tools/test/Run-Tests-CI.ps1 as committed; build targets: $($B0.TargetsSource))"
        $pr = Invoke-BaselinePreservation $R $B0
        foreach ($d in $pr.Deltas) { Write-Host "  DELTA $d" }
        Write-Check 'baseline-preserved' @($pr.Problems)
    } catch { Write-Check 'baseline-preserved' @("baseline '$BaselineRef' not evaluated: $($_.Exception.Message)") }
}

Write-Host ("Summary: {0} passed, {1} failed" -f $script:passed, $script:failed)
if ($script:failed) { exit 1 }
exit 0
