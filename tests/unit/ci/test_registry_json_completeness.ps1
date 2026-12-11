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
    } else { throw "$Origin holds neither tables{} nor programs[]" }
    return @{ Tables = $t; All = $all }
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
            if (-not $sp.StartsWith('tests/') -or $sp -notmatch '\.ps1$' -or $sp.Contains('\') -or $sp -match '(^|/)\.\.(/|$)') { $res['registry-dispatch-paths'].Add("script '$sp' is no repository-relative tests/ PowerShell test") }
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
        if (-not $B.PolicyExact -and $null -eq $ep -and $null -ne $ap) { $script:PolicyDeltas += "${k}: per-adapter timeout '$apText' added" }
        elseif ([string]$apText -cne [string]$ep -or ($null -eq $ep) -ne ($null -eq $ap)) { $res['execution-policy-parity'].Add("${k}: per-adapter timeout '$apText' differs from '$ep' in $($B.PolicySource)") }
        $actI = @(foreach ($m in @(Get-P $v 'informationalMemberships')) { if ($m) { "$(Get-P $m 'setId')|$(Get-P $m 'order')" } }); $expI = @(if ($B.Info.ContainsKey($k)) { $B.Info[$k] })
        if (-not $B.PolicyExact) {
            $lostI = @($expI | Where-Object { $actI -cnotcontains $_ }); foreach ($m in @($actI | Where-Object { $expI -cnotcontains $_ })) { $script:PolicyDeltas += "${k}: informational membership $m added" }
            if ($lostI.Count) { $res['informational-parity'].Add("${k}: informational memberships [$($actI -join ';')] lost or changed [$($lostI -join ';')] (reference: $($B.PolicySource))") }
        } elseif ((@($actI | Sort-Object) -join ';') -cne (@($expI | Sort-Object) -join ';')) { $res['informational-parity'].Add("${k}: informational memberships [$($actI -join ';')] differ from [$($expI -join ';')]") }
        $actR = @(Get-P (Get-P $v 'traceability') 'issueRefs' | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ } | Sort-Object -Unique)
        if (($actR -join ',') -cne (@($B.Refs[$k]) -join ',')) { $res['traceability-parity'].Add("${k}: issue references [$($actR -join ',')] differ from the runner comment's [$(@($B.Refs[$k]) -join ',')]") }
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

# ---------------------------------------------------------------------------------------------------------------------
# Fixture self-check: each defect class fails exactly its own check, naming the mutated record
# ---------------------------------------------------------------------------------------------------------------------
if ($selfCheck -and $script:failed -eq 0) {
    $fixtures = @(
        @{ Name = 'missing-variant'; Expect = @('invocations-complete'); Mutate = {
            param($r)   # drop the last invocation of the first program with more than one hardware-suite variant
            $p = @($r.programs | Where-Object { @($_.invocations | Where-Object { @($_.suiteMemberships | Where-Object { $_.suiteId -like 'Hardware*' }).Count -gt 0 }).Count -gt 1 })[0]
            $gone = $p.invocations[-1]; $p.invocations = @($p.invocations | Select-Object -First ($p.invocations.Count - 1)); return [string]$gone.runnerKey } },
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
            $v = @($r.programs | ForEach-Object { @($_.invocations) } | Where-Object { @($_.informationalMemberships).Count -gt 0 })[0]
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
            $v.executionPolicy.fixedTimeoutSeconds = $null; return [string]$v.runnerKey } }
    )
    $fxBad = @()
    foreach ($f in $fixtures) {
        $copy = (Read-AvbTestRegistry -Path $RegistryPath).Registry   # a fresh model from the shared reader, mutated in memory
        $named = & $f.Mutate $copy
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
