# TEST-REGISTRY-JSON-001: tests/Registry.json characterizes the current build and runner registration tables.
# Verifies: #486 (REQ-F-TEST-REGISTRY-001)
# Architecture: #552 (ADR-TEST-REGISTRY-001), #132 (ADR-TEST-001, execution entry-point clarification).
#
# Offline, static characterization.  It executes no build recipe, test binary or HIL step, and it migrates no consumer:
# tools/build/Build-Tests.ps1 and tools/test/Run-Tests-CI.ps1 remain the authorities their callers read today.  The
# expected data is taken independently from the syntax trees of those two scripts (never from the registry itself):
# every Build-Tests target with every property and its order; every runner suite entry with its exact spelling, program,
# argument vector, suite, disposition (scheduled / coverage-gap / attended-only) and position; coverage-gap and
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
# mutated record.  A green run is characterization evidence only: no consumer reads the registry yet, so it proves no
# registry migration, no HIL behaviour and no #486 acceptance (#486 comment 7447767986, Finding 7).
#
# -BaselineRef <git revision> adds the preservation check (baseline-preserved): the same baseline is built from
# Build-Tests.ps1 and Run-Tests-CI.ps1 as committed at that revision (git object store, not the working tree), and every
# build target with its properties and order, artifact classification, variant, argument vector, suite assignment with
# disposition, reason and relative position, safety class, timeout, informational membership, issue reference and suite
# declaration of that revision must be in the registry unchanged.  A removal from runner and registry together is caught
# here, which the parity checks above cannot see.  Additions are allowed and listed one by one as DELTA lines.  The
# reference is the committed scripts, never a list kept in this test.
param([string]$RegistryPath, [string]$BaselineRef)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
$defaultRegistry = Join-Path $root 'tests\Registry.json'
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

# Baseline of one version of the two scripts, from their texts.  Both are passed as UTF-8 text (the repository encoding):
# Build-Tests.ps1 has no BOM, so Windows PowerShell's own ParseFile / Get-Content would decode its non-ASCII text (e.g. the
# section sign in Standard) as ANSI.  $Origin names the version in diagnostics.
function New-AvbRegistryBaseline([string]$BuildText, [string]$CiText, [string]$Origin) {
    $ciTokens = $null
    $ba = [System.Management.Automation.Language.Parser]::ParseInput($BuildText, "Build-Tests.ps1 ($Origin)", [ref]$null, [ref]$null)
    $ca = [System.Management.Automation.Language.Parser]::ParseInput($CiText, "Run-Tests-CI.ps1 ($Origin)", [ref]$ciTokens, [ref]$null)
    foreach ($def in @(Get-RunnerKeyFunctions $ca $Origin)) { . ([scriptblock]::Create($def)) }   # this version's own entry-key rule
    # Ordered entries of a list or hashtable table: Key (as written), Value, Line.
    function Get-TableEntries([string]$Name) {
        $a = Get-Assignment $ca $Name
        if (-not $a) { throw "Run-Tests-CI.ps1 ($Origin) has no `$$Name table" }
        $h = $a.Right.Find({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true)
        if ($h) { return @(foreach ($kv in $h.KeyValuePairs) { [pscustomobject]@{ Key = [string]$kv.Item1.Value; Value = (Get-AstValue $kv.Item2); Line = $kv.Item1.Extent.StartLineNumber } }) }
        return @($a.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { [pscustomobject]@{ Key = [string]$_.Value; Value = $null; Line = $_.Extent.StartLineNumber } })
    }
    # Issue references (#N) in the trailing comment of an entry's line.  Comment lines above an entry are not attributed.
    $commentByLine = @{}
    foreach ($t in $ciTokens) { if ($t.Kind -eq [System.Management.Automation.Language.TokenKind]::Comment) { $commentByLine[$t.Extent.StartLineNumber] = $t.Text } }
    function Get-LineRefs([int]$Line) {
        if (-not $commentByLine.ContainsKey($Line)) { return @() }
        return @([regex]::Matches($commentByLine[$Line], '#(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    }
    $B = @{ Members = @{}; Spelled = @{}; Safety = @{}; Fixed = @{}; PerAdapter = @{}; Info = @{}; Refs = @{}; Keys = [ordered]@{} }
    function Add-BaselineKey([string]$Key, [int]$Line) {
        if (-not $B.Keys.Contains($Key)) { $B.Keys[$Key] = $true; $B.Refs[$Key] = @() }
        $B.Refs[$Key] = @(@($B.Refs[$Key]) + @(Get-LineRefs $Line) | Sort-Object -Unique)
    }
    function Add-BaselineMember([string]$Key, [string]$Text) { if (-not $B.Members.ContainsKey($Key)) { $B.Members[$Key] = @() }; $B.Members[$Key] += $Text }
    foreach ($sid in $SuiteLists.Keys) {
        $i = 0
        foreach ($e in (Get-TableEntries $SuiteLists[$sid])) {
            $i++; $k = ConvertTo-AvbHilEntryKey $e.Key; Add-BaselineKey $k $e.Line
            $B.Spelled[$k] = $e.Key
            Add-BaselineMember $k ("{0}|scheduled|{1}|{2}|" -f $sid, $i, $(if ($e.Key -cne $k) { $e.Key } else { '' }))
        }
    }
    foreach ($pair in @(@($GapTables, 'coverage-gap'), @($AttTables, 'attended-only'))) {
        foreach ($sid in $pair[0].Keys) {
            $i = 0
            foreach ($e in (Get-TableEntries $pair[0][$sid])) {
                $i++; $k = ConvertTo-AvbHilEntryKey $e.Key; Add-BaselineKey $k $e.Line
                Add-BaselineMember $k ("{0}|{1}|{2}|{3}|{4}" -f $sid, $pair[1], $i, $(if ($e.Key -cne $k) { $e.Key } else { '' }), [string]$e.Value)
            }
        }
    }
    foreach ($e in (Get-TableEntries 'HilTestSafety'))            { Add-BaselineKey $e.Key $e.Line; $B.Safety[$e.Key] = [string]$e.Value }
    foreach ($e in (Get-TableEntries 'HilTestTimeoutSeconds'))    { Add-BaselineKey $e.Key $e.Line; $B.Fixed[$e.Key] = [int]$e.Value }
    foreach ($e in (Get-TableEntries 'HilTestTimeoutPerAdapter')) { Add-BaselineKey $e.Key $e.Line; $B.PerAdapter[$e.Key] = (@($e.Value.Keys | Sort-Object | ForEach-Object { "$_=$($e.Value[$_])" }) -join ';') }
    foreach ($set in $InfoSets.Keys) {
        $i = 0
        foreach ($e in (Get-TableEntries $InfoSets[$set])) { $i++; $k = ConvertTo-AvbHilEntryKey $e.Key; Add-BaselineKey $k $e.Line; if (-not $B.Info.ContainsKey($k)) { $B.Info[$k] = @() }; $B.Info[$k] += "$set|$i" }
    }
    $B.Classification = [ordered]@{}; foreach ($e in (Get-TableEntries 'TestArtifactClassification')) { $B.Classification[$e.Key] = [string]$e.Value }
    # Build-Tests targets, every authored property, in $AllTests order
    $B.Targets = @()
    $at = Get-Assignment $ba 'AllTests'
    if (-not $at) { throw "Build-Tests.ps1 ($Origin) has no `$AllTests table" }
    foreach ($h in @($at.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] }, $true))) {
        $p = [ordered]@{}; foreach ($kv in $h.KeyValuePairs) { $p[[string]$kv.Item1.Value] = Get-AstValue $kv.Item2 }
        if ($p.Contains('Name')) { $B.Targets += , $p }
    }
    # Suite defaults and the All derivation (the runner's default-timeout and TestList switches)
    $B.SuiteDefaults = [ordered]@{}
    foreach ($m in [regex]::Matches($CiText, '(?m)^\s*"(\w+)"\s*\{\s*(\d+)\s*\}')) { $B.SuiteDefaults[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
    $allMatch = [regex]::Match($CiText, '"All"\s*\{\s*\$(\w+)\s*\+\s*\$(\w+)\s*\}')
    $B.AllDerivedFrom = @()
    if ($allMatch.Success) { foreach ($g in 1, 2) { $v = $allMatch.Groups[$g].Value; $B.AllDerivedFrom += @($SuiteLists.Keys | Where-Object { $SuiteLists[$_] -eq $v }) } }
    return $B
}

$buildText = [System.IO.File]::ReadAllText($buildPath, [System.Text.Encoding]::UTF8)
$ciText    = [System.IO.File]::ReadAllText($ciPath, [System.Text.Encoding]::UTF8)
$B = New-AvbRegistryBaseline $buildText $ciText 'working tree'
# The checks below use the working tree's runner functions (Get-HilBinName).
foreach ($def in @(Get-RunnerKeyFunctions ([System.Management.Automation.Language.Parser]::ParseInput($ciText, $ciPath, [ref]$null, [ref]$null)) 'working tree')) { . ([scriptblock]::Create($def)) }

# ---------------------------------------------------------------------------------------------------------------------
# Checks over one registry object.  Returns ordered check id -> problems.
# ---------------------------------------------------------------------------------------------------------------------
$Schema = @{
    root = @('schemaVersion', 'suites', 'programs'); suite = @('id', 'defaultTimeoutSeconds', 'derivedFrom')
    executable = @('id', 'kind', 'artifact', 'build', 'invocations'); script = @('id', 'kind', 'script', 'invocations')
    artifact = @('id', 'fileName', 'buildTargetId', 'classification'); build = @('targets'); target = @('id', 'properties')
    invocation = @('id', 'runnerKey', 'arguments', 'suiteMemberships', 'executionPolicy', 'informationalMemberships', 'traceability')
    membership = @('suiteId', 'disposition', 'order', 'reason', 'spelling'); policy = @('safetyClass', 'fixedTimeoutSeconds', 'perAdapterTimeout')
    info = @('setId', 'order'); traceability = @('issueRefs')
}
$Dispositions = @('scheduled', 'coverage-gap', 'attended-only')
$DispatcherLeaves = @('Run-Tests.ps1', 'Run-Tests-Elevated.ps1', 'Run-Tests-CI.ps1')   # entry points, never registered test scripts (#132)

function Invoke-RegistryChecks($R) {
    $res = [ordered]@{}
    foreach ($id in 'registry-schema', 'registry-identities', 'registry-dispatch-paths', 'build-targets-parity', 'artifact-classification-parity',
                    'invocations-complete', 'invocation-arguments', 'suite-membership-parity', 'execution-policy-parity', 'informational-parity',
                    'traceability-parity', 'suite-declarations-parity') { $res[$id] = New-Object System.Collections.Generic.List[string] }
    # --- closed schema ---------------------------------------------------------------------------------------------
    function Test-Keys($o, [string]$kind, [string]$where, [string[]]$required) {
        if ($o -isnot [System.Management.Automation.PSCustomObject]) { $res['registry-schema'].Add("${where}: not an object"); return }
        foreach ($n in $o.PSObject.Properties.Name) { if ($Schema[$kind] -cnotcontains $n) { $res['registry-schema'].Add("${where}: property '$n' not allowed in a $kind record") } }
        foreach ($n in $required) { if (-not (Test-Has $o $n)) { $res['registry-schema'].Add("${where}: required property '$n' missing") } }
    }
    Test-Keys $R 'root' 'root' @('schemaVersion', 'suites', 'programs')
    if ((Get-P $R 'schemaVersion') -ne 1) { $res['registry-schema'].Add("root: schemaVersion must be 1") }
    $suites = @(Get-P $R 'suites' | Where-Object { $null -ne $_ }); $programs = @(Get-P $R 'programs' | Where-Object { $null -ne $_ })
    foreach ($s in $suites) { Test-Keys $s 'suite' "suite '$(Get-P $s 'id')'" @('id', 'defaultTimeoutSeconds') }
    $invs = @()
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id'); $kind = [string](Get-P $p 'kind')
        if ($kind -notin @('executable', 'script')) { $res['registry-schema'].Add("program '$pid_': kind '$kind' is neither executable nor script"); continue }
        Test-Keys $p $kind "program '$pid_'" $Schema[$kind]
        if ($kind -eq 'executable') {
            $art = Get-P $p 'artifact'; if ($null -ne $art) { Test-Keys $art 'artifact' "program '$pid_' artifact" $Schema['artifact'] }
            $bld = Get-P $p 'build'; Test-Keys $bld 'build' "program '$pid_' build" @('targets')
            foreach ($t in @(Get-P $bld 'targets')) { Test-Keys $t 'target' "program '$pid_' target" @('id', 'properties') }
        }
        foreach ($v in @(Get-P $p 'invocations')) {
            $w = "invocation '$(Get-P $v 'id')'"
            Test-Keys $v 'invocation' $w $Schema['invocation']
            foreach ($m in @(Get-P $v 'suiteMemberships')) { Test-Keys $m 'membership' "$w membership" @('suiteId', 'disposition', 'order') }
            Test-Keys (Get-P $v 'executionPolicy') 'policy' "$w executionPolicy" $Schema['policy']
            foreach ($m in @(Get-P $v 'informationalMemberships')) { Test-Keys $m 'info' "$w informational membership" $Schema['info'] }
            Test-Keys (Get-P $v 'traceability') 'traceability' "$w traceability" $Schema['traceability']
            $invs += [pscustomobject]@{ Program = $p; Inv = $v }
        }
    }
    # --- identities and references ----------------------------------------------------------------------------------
    $suiteIds = @($suites | ForEach-Object { [string](Get-P $_ 'id') })
    foreach ($spec in @(@('suite id', $suiteIds), @('program id', @($programs | ForEach-Object { [string](Get-P $_ 'id') })),
                        @('invocation id', @($invs | ForEach-Object { [string](Get-P $_.Inv 'id') })), @('runnerKey', @($invs | ForEach-Object { [string](Get-P $_.Inv 'runnerKey') })),
                        @('build target id', @($programs | ForEach-Object { @(Get-P (Get-P $_ 'build') 'targets') } | Where-Object { $_ } | ForEach-Object { [string](Get-P $_ 'id') })),
                        @('artifact id', @($programs | ForEach-Object { Get-P $_ 'artifact' } | Where-Object { $_ } | ForEach-Object { [string](Get-P $_ 'id') })),
                        @('artifact fileName', @($programs | ForEach-Object { Get-P $_ 'artifact' } | Where-Object { $_ } | ForEach-Object { [string](Get-P $_ 'fileName') })))) {
        foreach ($g in @($spec[1] | Group-Object | Where-Object { $_.Count -gt 1 })) { $res['registry-identities'].Add("duplicate $($spec[0]) '$($g.Name)'") }
    }
    foreach ($s in $suites) { foreach ($d in @(Get-P $s 'derivedFrom')) { if ($null -ne $d -and $suiteIds -cnotcontains [string]$d) { $res['registry-identities'].Add("suite '$(Get-P $s 'id')' derives from undefined suite '$d'") } } }
    foreach ($x in $invs) {
        $v = $x.Inv; $rk = [string](Get-P $v 'runnerKey')
        if ([string](Get-P $v 'id') -cne $rk) { $res['registry-identities'].Add("invocation '$(Get-P $v 'id')': id differs from runnerKey '$rk'") }
        $seen = @()
        foreach ($m in @(Get-P $v 'suiteMemberships')) {
            $sid = [string](Get-P $m 'suiteId'); $disp = [string](Get-P $m 'disposition')
            if ($suiteIds -cnotcontains $sid) { $res['registry-identities'].Add("${rk}: membership in undefined suite '$sid'") }
            if ($Dispositions -cnotcontains $disp) { $res['registry-identities'].Add("${rk}: unknown disposition '$disp' in suite '$sid'") }
            if ($seen -ccontains $sid) { $res['registry-identities'].Add("${rk}: more than one membership in suite '$sid'") }; $seen += $sid
            if ($disp -ne 'scheduled' -and -not [string](Get-P $m 'reason')) { $res['registry-identities'].Add("${rk}: $disp membership in '$sid' without a reason") }
        }
    }
    $ordered = @{}
    foreach ($x in $invs) { foreach ($m in @(Get-P $x.Inv 'suiteMemberships')) { $ok = "$(Get-P $m 'suiteId')|$(Get-P $m 'disposition')|$(Get-P $m 'order')"; if ($ordered.ContainsKey($ok)) { $res['registry-identities'].Add("order collision $ok between '$($ordered[$ok])' and '$(Get-P $x.Inv 'runnerKey')'") } else { $ordered[$ok] = [string](Get-P $x.Inv 'runnerKey') } } }
    foreach ($p in $programs) {
        if ([string](Get-P $p 'kind') -ne 'executable') { continue }
        $art = Get-P $p 'artifact'; $targets = @(Get-P (Get-P $p 'build') 'targets')
        $withOutput = @($targets | Where-Object { $_ -and (Test-Has (Get-P $_ 'properties') 'Output') })
        if ($null -eq $art) { if ($withOutput.Count -gt 0) { $res['registry-identities'].Add("program '$(Get-P $p 'id')': build target has an Output but the program has no artifact") }; continue }
        $t = @($targets | Where-Object { $_ -and [string](Get-P $_ 'id') -ceq [string](Get-P $art 'buildTargetId') })
        if ($t.Count -ne 1) { $res['registry-identities'].Add("program '$(Get-P $p 'id')': artifact buildTargetId '$(Get-P $art 'buildTargetId')' is no target of this program"); continue }
        $out = [string](Get-P (Get-P $t[0] 'properties') 'Output')
        if ([string](Get-P $art 'fileName') -cne $out) { $res['registry-identities'].Add("program '$(Get-P $p 'id')': artifact fileName '$(Get-P $art 'fileName')' differs from its target Output '$out'") }
        if ([string](Get-P $art 'id') -cne [System.IO.Path]::GetFileNameWithoutExtension($out)) { $res['registry-identities'].Add("program '$(Get-P $p 'id')': artifact id '$(Get-P $art 'id')' is not the Output stem") }
    }
    # --- admissible execution paths (rule of this test, not registry data) -------------------------------------------
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id')
        if ([string](Get-P $p 'kind') -eq 'script') {
            $sp = [string](Get-P $p 'script')
            if ($sp -cne $pid_) { $res['registry-dispatch-paths'].Add("script program '$pid_' names script '$sp'") }
            if (-not $sp.StartsWith('tests/') -or $sp -notmatch '\.ps1$' -or $sp.Contains('\') -or $sp -match '(^|/)\.\.(/|$)') { $res['registry-dispatch-paths'].Add("script '$sp' is no repository-relative tests/ PowerShell test") }
            elseif (-not (Test-Path -LiteralPath (Join-Path $root $sp))) { $res['registry-dispatch-paths'].Add("script '$sp' does not exist") }
            if ($DispatcherLeaves -contains [System.IO.Path]::GetFileName($sp)) { $res['registry-dispatch-paths'].Add("script '$sp' is a dispatcher entry point, never a registered test") }
            foreach ($v in @(Get-P $p 'invocations')) { if ([string](Get-P $v 'runnerKey') -cne "ps1:$sp") { $res['registry-dispatch-paths'].Add("invocation '$(Get-P $v 'runnerKey')' of script program '$sp' is not 'ps1:$sp'") } }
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
    # --- artifact classifications -------------------------------------------------------------------------------------
    $arts = @($programs | ForEach-Object { Get-P $_ 'artifact' } | Where-Object { $_ })
    foreach ($k in $B.Classification.Keys) {
        $a = @($arts | Where-Object { [string](Get-P $_ 'id') -ceq $k })
        if ($a.Count -ne 1) { $res['artifact-classification-parity'].Add("classified artifact '$k' has no artifact record") }
        elseif ([string](Get-P $a[0] 'classification') -cne $B.Classification[$k]) { $res['artifact-classification-parity'].Add("artifact '$k' classification differs") }
    }
    foreach ($a in $arts) { if ($null -ne (Get-P $a 'classification') -and -not $B.Classification.Contains([string](Get-P $a 'id'))) { $res['artifact-classification-parity'].Add("artifact '$(Get-P $a 'id')' is classified, the runner table is not") } }
    # --- invocations: completeness, arguments, memberships, policies, informational sets, issue references -----------
    $byKey = @{}; foreach ($x in $invs) { $byKey[[string](Get-P $x.Inv 'runnerKey')] = $x }
    foreach ($k in $B.Keys.Keys) { if (-not $byKey.ContainsKey($k)) { $res['invocations-complete'].Add("runner entry '$k' has no invocation record") } }
    foreach ($k in $byKey.Keys) { if (-not $B.Keys.Contains($k)) { $res['invocations-complete'].Add("invocation '$k' is in no runner table") } }
    foreach ($k in @($byKey.Keys | Where-Object { $B.Keys.Contains($_) })) {
        $x = $byKey[$k]; $v = $x.Inv
        $spell = if ($B.Spelled.ContainsKey($k)) { $B.Spelled[$k] } else { $k }
        $exp = @(Get-ArgVector $spell); $act = @(Get-P $v 'arguments')
        if ($act.Count -ne $exp.Count -or (@($act | ForEach-Object { "[$_]" }) -join '') -cne (@($exp | ForEach-Object { "[$_]" }) -join '')) {
            $res['invocation-arguments'].Add("${k}: arguments $(@($act | ForEach-Object { "[$_]" }) -join '') differ from the runner's $(@($exp | ForEach-Object { "[$_]" }) -join '')")
        }
        foreach ($a in $act) { if (-not [string]$a -or [string]$a -match '[\s"]') { $res['invocation-arguments'].Add("${k}: argument '$a' cannot be passed by the runner's command line") } }
        $actM = @(foreach ($m in @(Get-P $v 'suiteMemberships')) { if ($m) { "{0}|{1}|{2}|{3}|{4}" -f (Get-P $m 'suiteId'), (Get-P $m 'disposition'), (Get-P $m 'order'), (Get-P $m 'spelling'), (Get-P $m 'reason') } })
        $expM = @(if ($B.Members.ContainsKey($k)) { $B.Members[$k] })
        if ((@($actM | Sort-Object) -join "`n") -cne (@($expM | Sort-Object) -join "`n")) { $res['suite-membership-parity'].Add("${k}: memberships [$(@($actM | Sort-Object) -join '; ')] differ from the runner's [$(@($expM | Sort-Object) -join '; ')]") }
        $pol = Get-P $v 'executionPolicy'
        $es = if ($B.Safety.ContainsKey($k)) { $B.Safety[$k] } else { $null }
        if ([string](Get-P $pol 'safetyClass') -cne [string]$es -or ($null -eq $es) -ne ($null -eq (Get-P $pol 'safetyClass'))) { $res['execution-policy-parity'].Add("${k}: safety class '$(Get-P $pol 'safetyClass')' differs from the runner's '$es'") }
        $ef = if ($B.Fixed.ContainsKey($k)) { $B.Fixed[$k] } else { $null }; $af = Get-P $pol 'fixedTimeoutSeconds'
        if (($null -eq $ef) -ne ($null -eq $af) -or ($null -ne $ef -and [int]$af -ne $ef)) { $res['execution-policy-parity'].Add("${k}: fixed timeout '$af' differs from the runner's '$ef'") }
        $ep = if ($B.PerAdapter.ContainsKey($k)) { $B.PerAdapter[$k] } else { $null }; $ap = Get-P $pol 'perAdapterTimeout'
        $apText = if ($ap -is [System.Management.Automation.PSCustomObject]) { @($ap.PSObject.Properties | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ';' } else { $null }
        if ([string]$apText -cne [string]$ep -or ($null -eq $ep) -ne ($null -eq $ap)) { $res['execution-policy-parity'].Add("${k}: per-adapter timeout '$apText' differs from the runner's '$ep'") }
        $actI = @(foreach ($m in @(Get-P $v 'informationalMemberships')) { if ($m) { "$(Get-P $m 'setId')|$(Get-P $m 'order')" } }); $expI = @(if ($B.Info.ContainsKey($k)) { $B.Info[$k] })
        if ((@($actI | Sort-Object) -join ';') -cne (@($expI | Sort-Object) -join ';')) { $res['informational-parity'].Add("${k}: informational memberships [$($actI -join ';')] differ from [$($expI -join ';')]") }
        $actR = @(Get-P (Get-P $v 'traceability') 'issueRefs' | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ } | Sort-Object -Unique)
        if (($actR -join ',') -cne (@($B.Refs[$k]) -join ',')) { $res['traceability-parity'].Add("${k}: issue references [$($actR -join ',')] differ from the runner comment's [$(@($B.Refs[$k]) -join ',')]") }
    }
    # --- suite declarations ------------------------------------------------------------------------------------------
    foreach ($n in $B.SuiteDefaults.Keys) {
        $s = @($suites | Where-Object { [string](Get-P $_ 'id') -ceq $n })
        if ($s.Count -ne 1) { $res['suite-declarations-parity'].Add("suite '$n' not declared once") } elseif ([int](Get-P $s[0] 'defaultTimeoutSeconds') -ne $B.SuiteDefaults[$n]) { $res['suite-declarations-parity'].Add("suite '$n' default timeout differs") }
    }
    foreach ($s in $suites) { if (-not $B.SuiteDefaults.Contains([string](Get-P $s 'id'))) { $res['suite-declarations-parity'].Add("suite '$(Get-P $s 'id')' is no runner suite") } }
    $all = @($suites | Where-Object { [string](Get-P $_ 'id') -ceq 'All' }) | Select-Object -First 1
    if (-not $all -or ((@(Get-P $all 'derivedFrom') -join '+') -cne ($B.AllDerivedFrom -join '+'))) { $res['suite-declarations-parity'].Add("All must derive from $($B.AllDerivedFrom -join ' + ')") }
    foreach ($s in $suites) { if ([string](Get-P $s 'id') -cne 'All' -and (Test-Has $s 'derivedFrom')) { $res['suite-declarations-parity'].Add("suite '$(Get-P $s 'id')' is no derived runner suite") } }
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
    $regT = [ordered]@{}
    foreach ($p in $programs) { if ([string](Get-P $p 'kind') -eq 'executable') { foreach ($t in @(Get-P (Get-P $p 'build') 'targets')) { if ($t) { $regT[[string](Get-P $t 'id')] = $t } } } }
    $baseT = @($B0.Targets | ForEach-Object { [string]$_['Name'] })
    foreach ($e in $B0.Targets) {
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
if (-not (Test-Path -LiteralPath $RegistryPath)) { Write-Check 'registry-present' @("$RegistryPath not found"); Write-Host "Summary: $script:passed passed, $script:failed failed"; exit 1 }
$raw = [System.IO.File]::ReadAllText($RegistryPath, [System.Text.Encoding]::UTF8)
try { $R = $raw | ConvertFrom-Json; $parseError = $null } catch { $R = $null; $parseError = $_.Exception.Message }
Write-Check 'registry-json-parses' @(if ($parseError) { $parseError })
if ($parseError) { Write-Host "Summary: $script:passed passed, $script:failed failed"; exit 1 }
$results = Invoke-RegistryChecks $R
foreach ($id in $results.Keys) { Write-Check $id @($results[$id]) }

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
        @{ Name = 'dispatcher-as-test-script'; Expect = @('registry-dispatch-paths', 'invocations-complete'); Mutate = {
            param($r)   # register the local entry point as a Unit test script (both the path rule and the runner tables reject it)
            $k = 'ps1:tools/test/Run-Tests.ps1'
            $r.programs += ([pscustomobject]@{ id = 'tools/test/Run-Tests.ps1'; kind = 'script'; script = 'tools/test/Run-Tests.ps1'; invocations = @([pscustomobject]@{
                id = $k; runnerKey = $k; arguments = @(); suiteMemberships = @([pscustomobject]@{ suiteId = 'Unit'; disposition = 'scheduled'; order = 100000 })
                executionPolicy = [pscustomobject]@{ safetyClass = $null; fixedTimeoutSeconds = $null; perAdapterTimeout = $null }; informationalMemberships = @(); traceability = [pscustomobject]@{ issueRefs = @() } }) })
            return 'tools/test/Run-Tests.ps1' } },
        @{ Name = 'workflow-dispatch-data'; Expect = @('registry-schema'); Mutate = {
            param($r)   # workflow / dispatch-route data on a test program (#486 Finding 5)
            $p = @($r.programs | Where-Object { $_.kind -eq 'script' })[0]
            $p | Add-Member -NotePropertyName workflow -NotePropertyValue '.github/workflows/registry-completeness.yml'; return [string]$p.id } },
        @{ Name = 'second-catalogue'; Expect = @('registry-schema'); Mutate = {
            param($r)   # a parallel top-level collection beside programs[]
            $r | Add-Member -NotePropertyName dispatchPathPolicy -NotePropertyValue ([pscustomobject]@{ dispatchScripts = @('tools/test/Run-Tests.ps1') }); return 'dispatchPathPolicy' } }
    )
    $fxBad = @()
    foreach ($f in $fixtures) {
        $copy = $raw | ConvertFrom-Json
        $named = & $f.Mutate $copy
        $fr = Invoke-RegistryChecks $copy
        $failing = @($fr.Keys | Where-Object { $fr[$_].Count -gt 0 })
        if ((@($failing | Sort-Object) -join ',') -cne (@($f.Expect | Sort-Object) -join ',')) { $fxBad += "$($f.Name): failing [$($failing -join ',')], expected [$($f.Expect -join ',')]" ; continue }
        foreach ($id in $f.Expect) { if (-not @($fr[$id] | Where-Object { $_.Contains($named) })) { $fxBad += "$($f.Name): $id does not name '$named'" } }
        Write-Host ("  fixture {0}: {1} -> {2}" -f $f.Name, $named, (@($f.Expect | ForEach-Object { "$_ ($(@($fr[$_])[0]))" }) -join ' | '))
    }
    Write-Check 'fixtures-fail-exactly-their-check' $fxBad
} elseif ($selfCheck) {
    Write-Host '[SKIP] TEST-REGISTRY-JSON-001-fixtures-fail-exactly-their-check (not run: the registry under test already fails)'
}

# ---------------------------------------------------------------------------------------------------------------------
# Preservation against the committed scripts of -BaselineRef
# ---------------------------------------------------------------------------------------------------------------------
if ($BaselineRef) {
    try {
        $sha = (Invoke-GitText @('rev-parse', '--verify', '--quiet', "$BaselineRef^{commit}")).Trim()
        $B0 = New-AvbRegistryBaseline (Invoke-GitText @('show', "${sha}:tools/build/Build-Tests.ps1")) (Invoke-GitText @('show', "${sha}:tools/test/Run-Tests-CI.ps1")) "baseline $sha"
        Write-Host "baseline $BaselineRef = $sha (tools/build/Build-Tests.ps1 and tools/test/Run-Tests-CI.ps1 as committed)"
        $pr = Invoke-BaselinePreservation $R $B0
        foreach ($d in $pr.Deltas) { Write-Host "  DELTA $d" }
        Write-Check 'baseline-preserved' @($pr.Problems)
    } catch { Write-Check 'baseline-preserved' @("baseline '$BaselineRef' not evaluated: $($_.Exception.Message)") }
}

Write-Host ("Summary: {0} passed, {1} failed" -f $script:passed, $script:failed)
if ($script:failed) { exit 1 }
exit 0
