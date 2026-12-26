# AvbTestRegistry.ps1 - the shared reader of the canonical test registry tests/Registry.json.
# Implements: #486 (REQ-F-TEST-REGISTRY-001), reader contract of #486 comment 7447283608.
# Architecture: #552 (ADR-TEST-REGISTRY-001: one shared reader for every registry consumer), #132.
#
# Dot-source this file.  It defines functions only, so it can be loaded into any consumer; its one piece of state is the
# process-wide validation cache of Read-AvbTestRegistry ($global:AvbTestRegistryValidationCache: SHA-256 of a registry
# text -> its findings).  Validation is a pure function of the text and the slowest part of a read; the file is still
# read and parsed on every call, so every caller receives its own model and may change it without affecting another.
#
#   Get-AvbTestRegistryPath          the canonical registry file of this checkout (tests/Registry.json)
#   Read-AvbTestRegistry [-Path]     loads, parses and validates one registry file
#   Test-AvbTestRegistry $Registry   validates one parsed registry model (for example a fixture mutated in memory)
#   Get-AvbTestSuiteSelection        one suite of a valid model: its entries in run order, coverage gaps, attended-only
#                                    entries and the argument vector of every registered entry
#   Get-AvbTestSetSelection          one informational set of a valid model: its members in set order, each with its
#                                    argument vector, safety class and suite memberships
#   Get-AvbTestInvocation            one invocation of a valid model by its exact runnerKey, with its argument vector,
#                                    safety class and suite memberships ($null when none has that key)
#   Get-AvbTestFullRunOrder          the suites of the full local run of a valid model, in run order (suites[].fullRunOrder)
#   Get-AvbTestDerivedBudget         the derived execution budget of one invocation in one suite from its canonical test
#                                    parameters, the adapter count and the selected modes, each value with its origin
#
# The model is the parsed JSON exactly as written: every program, invocation, suite and property, the order of every
# array and every argument boundary.  The reader never repairs, omits, defaults, sorts or merges data, and it carries no
# test name, suite membership, classification, timeout or issue mapping of its own.
#
# Validation is the registry's own consistency (#486 comment 7447888822): the closed record schema (root schemaVersion /
# suites[] / programs[] only, no workflow or dispatch-policy data, #486 Findings 5 and 6), unique identities, defined
# suite and build-target references, known membership dispositions with their reasons, and artifact identities derived
# from the build target's Output.  Every finding names the record it concerns.  Whether the registry matches the build
# and runner scripts is not the reader's question: completeness tests compare it with independently discovered sources.
#
# Files without a program of their own (#486 decision E1, Q 2026-12-14).  A file a registered program needs but no build
# input or run definition expresses is a supportingFiles entry of that program ({ path, reason }).  A file whose only
# consumer is outside the registry (IntelAvbFilter.vcxproj) or whose role is historical, documentation, or a test the
# runners cannot start yet is a program of kind source: { id, kind, path, role (build-input | documentation |
# historical | test), consumer ({ path, relation (ClCompile | ClInclude | None) } or null), reason, traceability,
# invocations (always empty: a source starts nothing) }.  Whether the file and its consumer relation exist is checked
# against the checkout by tests/unit/ci/test_registry_json_completeness.ps1, not here.
#
# Options of a diagnostic program that are no test variant (#486 decision E3, Q 2026-12-14: no blanket exemption by
# classification).  An executable whose artifact is classified Diagnostic may account for such an option with a
# diagnosticOptions entry { argument, usage, reason, traceability }: argument as the program's source compares it, usage
# the exact command form with its free values as placeholders (none is invented), reason what the option does.  It is
# no invocation: nothing starts it.  Whether the source selects the argument, and that no invocation has it as well, is
# checked by tests/unit/ci/test_registry_json_completeness.ps1.
#
# The suites of the full local run (#486 Increment 3, Q 2026-12-15).  suites[].fullRunOrder is a suite-wide property: the
# position of the suite in a full run of tools/test/Run-Tests.ps1 (and the order in which its list selections group their
# entries by suite).  A suite without it is not part of that run.  It is a positive integer, each value on one suite only,
# and never on a derived suite (a derived suite runs its parts; it has no position of its own).
#
# Read-AvbTestRegistry reports problems; it does not stop the caller.  A build or dispatch consumer must refuse to work
# from a result with any problem (#486: "actionable validation failure before affected build or dispatch work").

function Get-AvbTestRegistryPath {
    return (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'tests\Registry.json')
}

# Result: Path, Registry (the parsed model, $null when the file is missing or no JSON) and Problems, an ordered map of
# finding lists in evaluation order: registry-present, registry-json-parses, registry-schema, registry-identities.
# Schema and identities are evaluated only for a parsed model.
function Read-AvbTestRegistry {
    param([string]$Path = (Get-AvbTestRegistryPath))
    $problems = [ordered]@{}
    foreach ($id in 'registry-present', 'registry-json-parses', 'registry-schema', 'registry-identities') { $problems[$id] = New-Object System.Collections.Generic.List[string] }
    $result = [pscustomobject]@{ Path = $Path; Registry = $null; Problems = $problems }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { $problems['registry-present'].Add("$Path not found"); return $result }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    try { $model = $text | ConvertFrom-Json } catch { $problems['registry-json-parses'].Add($_.Exception.Message); return $result }
    $result.Registry = $model
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $key = [System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text))) } finally { $sha.Dispose() }
    if (-not (Test-Path -LiteralPath 'variable:global:AvbTestRegistryValidationCache')) { $global:AvbTestRegistryValidationCache = @{} }
    if (-not $global:AvbTestRegistryValidationCache.ContainsKey($key)) {
        $validation = Test-AvbTestRegistry $model
        $global:AvbTestRegistryValidationCache[$key] = @{ 'registry-schema' = [string[]]@($validation['registry-schema']); 'registry-identities' = [string[]]@($validation['registry-identities']) }
    }
    $cached = $global:AvbTestRegistryValidationCache[$key]
    foreach ($id in 'registry-schema', 'registry-identities') { foreach ($m in $cached[$id]) { $problems[$id].Add($m) } }
    return $result
}

# Validates one parsed registry model.  Returns an ordered map: registry-schema, registry-identities -> finding lists.
#
# Runtime (#486): every runner process validates the registry before its first test.  One traversal reads every record
# property once, inline (a PowerShell function call costs about 0.1 ms and the registry has more than a thousand records),
# and collects the findings of each rule group in its own list; the lists are joined in the rule order below, so every
# finding keeps its position.  Each inline read keeps the semantics of the helper Get-P exactly:
#   $q = $null; if ($o -is [...PSCustomObject]) { $q = $o.PSObject.Properties['n'] }    the property, if any
#   $x = if ($null -ne $q) { $q.Value } else { $null }    is Get-P $o 'n' (one array level unrolled, $null when missing)
#   @(if ($null -ne $q) { $q.Value } else { $null })      is @(Get-P $o 'n')
# The closed-schema checks of all records are queued in traversal order and evaluated in one loop.  Duplicates are counted
# with the comparison Group-Object uses (current culture, case-insensitive) and reported in order of first appearance under
# the first spelling, as Group-Object names its groups.
function Test-AvbTestRegistry($Registry) {
    $res = [ordered]@{ 'registry-schema' = [System.Collections.Generic.List[string]]::new(); 'registry-identities' = [System.Collections.Generic.List[string]]::new() }
    $schema = @{
        root = @('schemaVersion', 'suites', 'programs', 'adapterTypes'); suite = @('id', 'defaultTimeoutSeconds', 'derivedFrom', 'fullRunOrder', 'budgetReservePercent')
        executable = @('id', 'kind', 'artifact', 'build', 'invocations', 'supportingFiles', 'diagnosticOptions', 'traceability'); script = @('id', 'kind', 'script', 'invocations', 'supportingFiles', 'operatorInputs', 'testParameters', 'traceability')
        diagnostic = @('argument', 'usage', 'reason', 'traceability')
        source = @('id', 'kind', 'path', 'role', 'consumer', 'reason', 'traceability', 'invocations', 'operatorInputs', 'testParameters'); consumer = @('path', 'relation'); supporting = @('path', 'reason')
        operator = @('input', 'class', 'reason', 'traceability')
        parameter = @('name', 'value', 'minimum', 'maximum', 'unit', 'override', 'budget', 'reason', 'traceability'); budget = @('scope', 'group', 'times', 'repeat', 'invocations')
        artifact = @('id', 'fileName', 'buildTargetId', 'classification'); build = @('targets'); target = @('id', 'properties')
        invocation = @('id', 'runnerKey', 'arguments', 'suiteMemberships', 'executionPolicy', 'informationalMemberships', 'traceability')
        membership = @('suiteId', 'disposition', 'order', 'reason', 'spelling'); policy = @('safetyClass', 'fixedTimeoutSeconds', 'perAdapterTimeout', 'executionContexts')
        info = @('setId', 'order'); traceability = @('issueRefs')
        programTraceability = @('issueRefs', 'testCases'); testCase = @('id', 'testIssue'); invocationTraceability = @('issueRefs', 'testCaseIds')
        adapterTypes = @('priorityClasses', 'types'); priorityClass = @('id', 'failureMakesCiRed'); adapterType = @('id', 'priority', 'devices')
    }
    $dispositions = @('scheduled', 'coverage-gap', 'attended-only')
    $operatorClasses = @('OperatorInput', 'LabEquipment', 'HardwareRegisterInput', 'FixtureInput')
    # Canonical defaults of configurable iteration counts and test stimuli (#486 AC-16/17): testParameters of a
    # program-source record, each { name, value, unit, reason, traceability } and optionally minimum/maximum (the range an
    # operator override may take), override (one of the record's operator inputs) and budget { scope adapter|run, group,
    # times, repeat, invocations } (how a duration adds to the run time: per adapter or per run, the longer of one group,
    # times a fixed count, times a count parameter; invocations: runnerKey -> count, the mode-specific count that replaces
    # times - 0 states that the invocation does not run the wait, an invocation it does not name is not accounted for;
    # #486 AC-17 Increment 9).  Build-Tests.ps1 compiles them through Get-AvbTestParameterHeader.
    $checkTestParameters = {
        param($Value, [string]$Owner, [string[]]$Inputs)
        if ($Value -isnot [System.Array] -or $Value.Count -eq 0) { $queue.Add("${Owner}: testParameters must be a non-empty array"); return }
        $tpNames = @{}; foreach ($tp in $Value) { if ($tp -is $pso -and $null -ne $tp.PSObject.Properties['name']) { $tpNames[[string]$tp.name] = $tp } }
        $seenTp = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        foreach ($tp in $Value) {
            $queue.Add([object[]]@($tp, 'parameter', "$Owner test parameter", [string[]]@('name', 'value', 'unit', 'reason', 'traceability')))
            if ($tp -isnot $pso) { continue }
            $tr = $tp.PSObject.Properties
            $nm = if ($null -ne $tr['name']) { [string]$tr['name'].Value } else { '' }; $w = "$Owner test parameter '$nm'"
            if ($nm -cnotmatch '^[A-Z][A-Z0-9_]*$') { $queue.Add("${w}: name is no upper-case C identifier") }
            elseif (-not $seenTp.Add($nm)) { $queue.Add("${w}: declared twice") }
            $num = { param($x) $x -is [int] -or $x -is [long] }
            foreach ($n in 'value', 'minimum', 'maximum') { if ($null -ne $tr[$n] -and -not (& $num $tr[$n].Value)) { $queue.Add("${w}: $n must be an integer") } }
            $val = if ($null -ne $tr['value'] -and (& $num $tr['value'].Value)) { [long]$tr['value'].Value } else { $null }
            $lo = if ($null -ne $tr['minimum'] -and (& $num $tr['minimum'].Value)) { [long]$tr['minimum'].Value } else { $null }
            $hi = if ($null -ne $tr['maximum'] -and (& $num $tr['maximum'].Value)) { [long]$tr['maximum'].Value } else { $null }
            if ($null -ne $val -and (($null -ne $lo -and $val -lt $lo) -or ($null -ne $hi -and $val -gt $hi))) { $queue.Add("${w}: value $val is outside $(if ($null -ne $lo) { $lo } else { '' })..$(if ($null -ne $hi) { $hi } else { '' })") }
            $unit = if ($null -ne $tr['unit']) { [string]$tr['unit'].Value } else { '' }
            if ($null -ne $tr['unit'] -and @('count', 'ms', 's') -cnotcontains $unit) { $queue.Add("${w}: unit '$unit' is none of count, ms, s") }
            if ($null -ne $tr['reason'] -and ($tr['reason'].Value -isnot [string] -or -not ([string]$tr['reason'].Value).Trim())) { $queue.Add("${w}: reason must be a non-empty string") }
            if ($null -ne $tr['override'] -and @($Inputs) -cnotcontains [string]$tr['override'].Value) { $queue.Add("${w}: override '$($tr['override'].Value)' names no operator input of the record") }
            if ($null -ne $tr['traceability']) { $queue.Add([object[]]@($tr['traceability'].Value, 'traceability', "$w traceability", [string[]]$schema['traceability'])) }
            if ($null -ne $tr['budget']) {
                $bv = $tr['budget'].Value
                $queue.Add([object[]]@($bv, 'budget', "$w budget", [string[]]@('scope')))
                if ($unit -ceq 'count') { $queue.Add("${w}: a count has no duration budget") }
                if ($bv -is $pso) {
                    $br = $bv.PSObject.Properties
                    if ($null -ne $br['scope'] -and @('adapter', 'run') -cnotcontains [string]$br['scope'].Value) { $queue.Add("${w}: budget scope '$($br['scope'].Value)' is none of adapter, run") }
                    if ($null -ne $br['times'] -and (-not (& $num $br['times'].Value) -or [long]$br['times'].Value -lt 1)) { $queue.Add("${w}: budget times must be a positive integer") }
                    if ($null -ne $br['invocations']) {
                        $bi = $br['invocations'].Value
                        if ($bi -isnot $pso -or @($bi.PSObject.Properties).Count -eq 0) { $queue.Add("${w}: budget invocations must be a non-empty object of runnerKey -> count") }
                        else {
                            if ($null -ne $br['times']) { $queue.Add("${w}: budget invocations replace times") }
                            foreach ($bp in $bi.PSObject.Properties) {
                                if (-not $allRunnerKeys.Contains([string]$bp.Name)) { $queue.Add("${w}: budget invocations name '$($bp.Name)', which is no invocation of the test registry") }
                                if (-not (& $num $bp.Value) -or [long]$bp.Value -lt 0) { $queue.Add("${w}: budget invocations count of '$($bp.Name)' must be a non-negative integer") }
                            }
                        }
                    }
                    if ($null -ne $br['group'] -and ($br['group'].Value -isnot [string] -or -not $br['group'].Value)) { $queue.Add("${w}: budget group must be a non-empty string") }
                    if ($null -ne $br['repeat']) { $rp = [string]$br['repeat'].Value; if (-not $tpNames.ContainsKey($rp) -or [string]$tpNames[$rp].unit -cne 'count') { $queue.Add("${w}: repeat '$rp' names no count parameter of the record") } }
                    # an overridden duration is an alternative its override selects: one of a budget group (#486 Increment 7)
                    if ($null -ne $tr['override'] -and $unit -cne 'count' -and $null -eq $br['group']) { $queue.Add("${w}: an overridden duration is an alternative of a budget group, but its budget has no group") }
                }
            }
        }
    }
    # Inputs a source file reads that no registered invocation, runner or diagnostic option gives (#486 AC-16/17 group C):
    # declared once, in the record of that file - a script's own record or a program-source record - each closed
    # { input, class, reason, traceability }; no value and no default (the source keeps its defaults).
    $checkOperatorInputs = {
        param($Value, [string]$Owner)
        if ($Value -isnot [System.Array]) { $queue.Add("${Owner}: operatorInputs must be an array"); return }
        $seenIn = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($oi in $Value) {
            $queue.Add([object[]]@($oi, 'operator', "$Owner operator input", [string[]]$schema['operator']))
            if ($oi -isnot $pso) { continue }
            foreach ($n in 'input', 'reason') { $op = $oi.PSObject.Properties[$n]; if ($null -ne $op -and ($op.Value -isnot [string] -or -not ([string]$op.Value).Trim())) { $queue.Add("$Owner operator input: $n must be a non-empty string") } }
            $op = $oi.PSObject.Properties['input']; $inName = if ($null -ne $op) { [string]$op.Value } else { '' }
            if ($inName -match '\s') { $queue.Add("$Owner operator input '$inName': an input name has no blank") }
            if ($inName -and -not $seenIn.Add($inName)) { $queue.Add("$Owner operator input '$inName' declared twice") }
            $op = $oi.PSObject.Properties['class']; if ($null -ne $op -and $operatorClasses -cnotcontains [string]$op.Value) { $queue.Add("$Owner operator input '$inName': class '$($op.Value)' is none of $($operatorClasses -join ', ')") }
            $op = $oi.PSObject.Properties['traceability']; if ($null -ne $op) { $queue.Add([object[]]@($op.Value, 'traceability', "$Owner operator input traceability", [string[]]$schema['traceability'])) }
        }
    }
    function Get-P($Object, [string]$Name) {
        if ($null -eq $Object -or $Object -isnot [System.Management.Automation.PSCustomObject]) { return $null }
        $p = $Object.PSObject.Properties[$Name]; if ($null -eq $p) { return $null }; return $p.Value
    }
    $pso = [System.Management.Automation.PSCustomObject]
    # Queue entries: @(record, kind, where, required properties) for a record check, or the text of another schema finding.
    $queue = [System.Collections.Generic.List[object]]::new()
    $queue.Add([object[]]@($Registry, 'root', 'root', [string[]]@('schemaVersion', 'suites', 'programs')))
    if ((Get-P $Registry 'schemaVersion') -ne 1) { $queue.Add('root: schemaVersion must be 1') }
    $suites = @(Get-P $Registry 'suites' | Where-Object { $null -ne $_ }); $programs = @(Get-P $Registry 'programs' | Where-Object { $null -ne $_ })
    foreach ($s in $suites) { $queue.Add([object[]]@($s, 'suite', "suite '$(Get-P $s 'id')'", [string[]]@('id', 'defaultTimeoutSeconds'))) }
    $suiteIds = @($suites | ForEach-Object { [string](Get-P $_ 'id') })
    # every registered runnerKey (ordinal): the keys budget.invocations of a test parameter may name
    $allRunnerKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($rkP in $programs) { foreach ($rkV in @(Get-P $rkP 'invocations')) { $rkK = Get-P $rkV 'runnerKey'; if ($rkK -is [string] -and $rkK) { [void]$allRunnerKeys.Add($rkK) } } }
    # suites[].fullRunOrder (#486 Increment 3): a positive integer, never on a derived suite (schema); each value once (identities).
    $fullRunFindings = [System.Collections.Generic.List[string]]::new(); $fullRun = @{}
    foreach ($s in $suites) {
        if ($s -isnot $pso -or $null -eq $s.PSObject.Properties['fullRunOrder']) { continue }
        $fo = $s.fullRunOrder; $fsid = [string](Get-P $s 'id')
        if (-not ($fo -is [int] -or $fo -is [long]) -or $fo -lt 1) { $queue.Add("suite '$fsid': fullRunOrder must be a positive integer, not '$fo'"); continue }
        if ($null -ne (Get-P $s 'derivedFrom')) { $queue.Add("suite '$fsid': fullRunOrder on a derived suite (it runs its parts and has no position of its own)"); continue }
        if ($fullRun.ContainsKey([long]$fo)) { $fullRunFindings.Add("suite '$fsid': fullRunOrder $fo is also the position of suite '$($fullRun[[long]$fo])'") } else { $fullRun[[long]$fo] = $fsid }
    }
    # suites[].budgetReservePercent (#486 Increment 7, Q 2026-12-15): the reserve a derived execution budget adds to the
    # canonical durations of a test of the suite (Get-AvbTestDerivedBudget), a non-negative integer.
    foreach ($s in $suites) {
        if ($s -isnot $pso -or $null -eq $s.PSObject.Properties['budgetReservePercent']) { continue }
        $rv = $s.budgetReservePercent
        if (-not ($rv -is [int] -or $rv -is [long]) -or $rv -lt 0) { $queue.Add("suite '$(if ($null -ne $s.PSObject.Properties['id']) { [string]$s.id })': budgetReservePercent must be a non-negative integer, not '$rv'") }
    }
    # one generated test-parameter header per file (#486 Increment 8): <stem>_params.h of two program-source records with
    # test parameters (tests/x/foo.c and tests/y/foo.h) would overwrite each other on the shared include path
    $hdrOwner = @{}
    foreach ($p in $programs) {
        if ($p -isnot $pso -or $null -eq $p.PSObject.Properties['testParameters'] -or $null -eq $p.PSObject.Properties['path']) { continue }
        $hn = [System.IO.Path]::GetFileNameWithoutExtension(([string]$p.path).Replace('\', '/')) + '_params.h'
        $hid = if ($null -ne $p.PSObject.Properties['id']) { [string]$p.id } else { '' }
        if ($hdrOwner.ContainsKey($hn)) { $queue.Add("program '$hid': its generated header $hn is also the header of '$($hdrOwner[$hn])'") } else { $hdrOwner[$hn] = $hid }
    }
    $ids = [ordered]@{}
    foreach ($n in 'program id', 'invocation id', 'runnerKey', 'build target id', 'artifact id', 'artifact fileName') { $ids[$n] = [System.Collections.Generic.List[string]]::new() }
    $memberFindings = [System.Collections.Generic.List[string]]::new(); $collisionFindings = [System.Collections.Generic.List[string]]::new()
    $artifactFindings = [System.Collections.Generic.List[string]]::new(); $ordered = @{}
    foreach ($p in $programs) {
        $isObj = $p -is $pso
        $pr = $null; if ($isObj) { $pr = $p.PSObject.Properties }
        $q = $null; if ($isObj) { $q = $pr['id'] }; $pidv = if ($null -ne $q) { $q.Value } else { $null }; $pid_ = [string]$pidv
        $ids['program id'].Add($pid_)
        $q = $null; if ($isObj) { $q = $pr['kind'] }; $x = if ($null -ne $q) { $q.Value } else { $null }; $kind = [string]$x
        $qa = $null; if ($isObj) { $qa = $pr['artifact'] }; $art = if ($null -ne $qa) { $qa.Value } else { $null }
        $q = $null; if ($isObj) { $q = $pr['build'] }; $bld = if ($null -ne $q) { $q.Value } else { $null }
        $kindBad = $kind -notin @('executable', 'script', 'source')
        if ($kindBad) { $queue.Add("program '$pid_': kind '$kind' is neither executable, script nor source") }
        elseif ($kind -eq 'source') {
            # a file without a program of its own (#486 E1): every property required; it starts nothing
            $queue.Add([object[]]@($p, 'source', "program '$pid_'", [string[]]@($schema['source'] | Where-Object { $_ -cnotin @('operatorInputs', 'testParameters') })))
            $q = $null; if ($isObj) { $q = $pr['path'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
            if ($null -ne $q -and ($x -isnot [string] -or -not $x)) { $queue.Add("program '$pid_': path must be a non-empty string") }
            $q = $null; if ($isObj) { $q = $pr['role'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
            if ($null -ne $q -and @('build-input', 'documentation', 'historical', 'test', 'program-source') -cnotcontains [string]$x) { $queue.Add("program '$pid_': role '$x' is none of build-input, documentation, historical, test, program-source") }
            $role = [string]$x
            # a program-source record (#486 AC-16/17 group C) holds the inputs of a C/C++ source that registered programs
            # build; the build definitions relate it, so it names no consumer, and it exists only for its inputs
            $q = $null; if ($isObj) { $q = $pr['operatorInputs'] }
            if ($role -ceq 'program-source') {
                # operator inputs or test parameters (#486 Increment 8: a shared header may hold only test parameters)
                $tq0 = $null; if ($isObj) { $tq0 = $pr['testParameters'] }
                $hasQ = ($null -ne $q -and $q.Value -is [System.Array] -and $q.Value.Count -gt 0); $hasT = ($null -ne $tq0 -and $tq0.Value -is [System.Array] -and $tq0.Value.Count -gt 0)
                if (-not $hasQ -and -not $hasT) { $queue.Add("program '$pid_': a program-source record declares the inputs of its source, at least one") }
                if ($null -ne $q -and -not $hasQ) { $queue.Add("program '$pid_': operatorInputs must be a non-empty array when present") }
                $cq = $null; if ($isObj) { $cq = $pr['consumer'] }; if ($null -ne $cq -and $null -ne $cq.Value) { $queue.Add("program '$pid_': a program-source record names no consumer (the build definitions of its programs relate it)") }
            } elseif ($null -ne $q) { $queue.Add("program '$pid_': operator inputs belong to a script or a program-source record, not to a $role source") }
            if ($null -ne $q -and $role -ceq 'program-source' -and $q.Value -is [System.Array]) { & $checkOperatorInputs $q.Value "program '$pid_'" }
            # canonical defaults of configurable iteration counts and stimuli (#486 AC-16/17): a program-source record only
            $tq = $null; if ($isObj) { $tq = $pr['testParameters'] }
            if ($null -ne $tq) {
                if ($role -cne 'program-source') { $queue.Add("program '$pid_': test parameters belong to a program-source record, not to a $role source") }
                else {
                    $ins = @(if ($null -ne $q -and $q.Value -is [System.Array]) { foreach ($oi in $q.Value) { if ($oi -is $pso -and $null -ne $oi.PSObject.Properties['input']) { [string]$oi.input } } })
                    & $checkTestParameters $tq.Value "program '$pid_'" $ins
                }
            }
            $q = $null; if ($isObj) { $q = $pr['reason'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
            if ($null -ne $q -and ($x -isnot [string] -or -not $x.Trim())) { $queue.Add("program '$pid_': reason must be a non-empty string") }
            $q = $null; if ($isObj) { $q = $pr['consumer'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
            if ($null -ne $x) {
                $queue.Add([object[]]@($x, 'consumer', "program '$pid_' consumer", [string[]]$schema['consumer']))
                if ($x -is $pso) {
                    $cr = $x.PSObject.Properties['relation']; $crv = if ($null -ne $cr) { $cr.Value } else { $null }
                    if ($null -ne $cr -and @('ClCompile', 'ClInclude', 'None') -cnotcontains [string]$crv) { $queue.Add("program '$pid_' consumer: relation '$crv' is none of ClCompile, ClInclude, None") }
                    $cp = $x.PSObject.Properties['path']; $cpv = if ($null -ne $cp) { $cp.Value } else { $null }
                    if ($null -ne $cp -and ($cpv -isnot [string] -or -not $cpv)) { $queue.Add("program '$pid_' consumer: path must be a non-empty string") }
                }
            } elseif ($null -ne $q -and $role -ceq 'build-input') { $queue.Add("program '$pid_': a build-input source needs its consumer") }
            $q = $null; if ($isObj) { $q = $pr['traceability'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
            if ($null -ne $q) { $queue.Add([object[]]@($x, 'traceability', "program '$pid_' traceability", [string[]]$schema['traceability'])) }
            $q = $null; if ($isObj) { $q = $pr['invocations'] }
            if ($null -ne $q -and ($q.Value -isnot [System.Array] -or $q.Value.Count -ne 0)) { $queue.Add("program '$pid_': a source starts nothing, its invocations must be an empty array") }
            continue
        }
        else {
            $queue.Add([object[]]@($p, $kind, "program '$pid_'", [string[]]@($schema[$kind] | Where-Object { $_ -cnotin @('supportingFiles', 'diagnosticOptions', 'operatorInputs', 'testParameters', 'traceability') })))
            $q = $null; if ($isObj -and $kind -eq 'script') { $q = $pr['operatorInputs'] }
            if ($null -ne $q) { & $checkOperatorInputs $q.Value "program '$pid_'" }
            # a PowerShell test script's own test parameters (#486 Increment 8, G0b): the rules of a program-source record's;
            # the script reads them through Get-AvbTestScriptParameters
            $tq = $null; if ($isObj -and $kind -eq 'script') { $tq = $pr['testParameters'] }
            if ($null -ne $tq) {
                $ins = @(if ($null -ne $q -and $q.Value -is [System.Array]) { foreach ($oi in $q.Value) { if ($oi -is $pso -and $null -ne $oi.PSObject.Properties['input']) { [string]$oi.input } } })
                & $checkTestParameters $tq.Value "program '$pid_'" $ins
            }
            # files the program needs that no build input or run definition names (#486 E1): optional, each { path, reason }
            $q = $null; if ($isObj) { $q = $pr['supportingFiles'] }
            if ($null -ne $q) {
                if ($q.Value -isnot [System.Array]) { $queue.Add("program '$pid_': supportingFiles must be an array") }
                else {
                    foreach ($sf in $q.Value) {
                        $queue.Add([object[]]@($sf, 'supporting', "program '$pid_' supporting file", [string[]]$schema['supporting']))
                        if ($sf -is $pso) { foreach ($n in 'path', 'reason') { $sp = $sf.PSObject.Properties[$n]; if ($null -ne $sp -and ($sp.Value -isnot [string] -or -not ([string]$sp.Value).Trim())) { $queue.Add("program '$pid_' supporting file: $n must be a non-empty string") } } }
                    }
                }
            }
            # options of a diagnostic program that are no test variant (#486 E3): optional, executables only, each
            # { argument, usage, reason, traceability }, and only for an artifact classified Diagnostic
            $q = $null; if ($isObj -and $kind -eq 'executable') { $q = $pr['diagnosticOptions'] }
            if ($null -ne $q) {
                $ac = $null; if ($art -is $pso) { $acp = $art.PSObject.Properties['classification']; if ($null -ne $acp) { $ac = $acp.Value } }
                if (-not ($ac -is [string] -and $ac.StartsWith('Diagnostic:'))) { $queue.Add("program '$pid_': diagnosticOptions need an artifact classified Diagnostic") }
                if ($q.Value -isnot [System.Array]) { $queue.Add("program '$pid_': diagnosticOptions must be an array") }
                else {
                    $seenOpt = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
                    foreach ($do in $q.Value) {
                        $queue.Add([object[]]@($do, 'diagnostic', "program '$pid_' diagnostic option", [string[]]$schema['diagnostic']))
                        if ($do -isnot $pso) { continue }
                        foreach ($n in 'argument', 'usage', 'reason') { $dp = $do.PSObject.Properties[$n]; if ($null -ne $dp -and ($dp.Value -isnot [string] -or -not ([string]$dp.Value).Trim())) { $queue.Add("program '$pid_' diagnostic option: $n must be a non-empty string") } }
                        $dp = $do.PSObject.Properties['argument']; if ($null -ne $dp -and $dp.Value -is [string] -and $dp.Value -and -not $seenOpt.Add($dp.Value)) { $queue.Add("program '$pid_': diagnostic option '$($dp.Value)' recorded twice") }
                        $dp = $do.PSObject.Properties['traceability']; if ($null -ne $dp) { $queue.Add([object[]]@($dp.Value, 'traceability', "program '$pid_' diagnostic option traceability", [string[]]$schema['traceability'])) }
                    }
                }
            }
            if ($kind -eq 'executable') {
                if ($null -ne $art) { $queue.Add([object[]]@($art, 'artifact', "program '$pid_' artifact", [string[]]$schema['artifact'])) }
                $queue.Add([object[]]@($bld, 'build', "program '$pid_' build", [string[]]@('targets')))
            }
        }
        $isExe = (-not $kindBad) -and $kind -eq 'executable'
        # artifact checks need the artifact's buildTargetId before the targets are scanned
        $aObj = $art -is $pso; $ar = $null; if ($aObj) { $ar = $art.PSObject.Properties }
        $q = $null; if ($aObj) { $q = $ar['buildTargetId'] }; $btid = if ($null -ne $q) { $q.Value } else { $null }; $btids = [string]$btid
        $withOutput = 0; $matchCount = 0; $match = $null
        $q = $null; if ($bld -is $pso) { $q = $bld.PSObject.Properties['targets'] }
        foreach ($t in @(if ($null -ne $q) { $q.Value } else { $null })) {
            if ($isExe) { $queue.Add([object[]]@($t, 'target', "program '$pid_' target", [string[]]@('id', 'properties'))) }
            if (-not $t) { continue }
            $tObj = $t -is $pso; $tr = $null; if ($tObj) { $tr = $t.PSObject.Properties }
            $qt = $null; if ($tObj) { $qt = $tr['id'] }; $x = if ($null -ne $qt) { $qt.Value } else { $null }; $tid = [string]$x
            $ids['build target id'].Add($tid)
            if ($isExe) {
                $qt = $null; if ($tObj) { $qt = $tr['properties'] }; $props = if ($null -ne $qt) { $qt.Value } else { $null }
                if ($props -is $pso -and $null -ne $props.PSObject.Properties['Output']) { $withOutput++ }
                if ($tid -ceq $btids) { if ($matchCount -eq 0) { $match = $t }; $matchCount++ }
            }
        }
        foreach ($a in @(if ($null -ne $qa) { $qa.Value } else { $null })) {
            if (-not $a) { continue }
            $q = $null; if ($a -is $pso) { $q = $a.PSObject.Properties['id'] }; $x = if ($null -ne $q) { $q.Value } else { $null }; $ids['artifact id'].Add([string]$x)
            $q = $null; if ($a -is $pso) { $q = $a.PSObject.Properties['fileName'] }; $x = if ($null -ne $q) { $q.Value } else { $null }; $ids['artifact fileName'].Add([string]$x)
        }
        # artifact identity of every program whose kind is executable
        if ($kind -ne 'executable') { }
        elseif ($null -eq $art) { if ($withOutput -gt 0) { $artifactFindings.Add("program '$pidv': build target has an Output but the program has no artifact") } }
        elseif ($matchCount -ne 1) { $artifactFindings.Add("program '$pidv': artifact buildTargetId '$btid' is no target of this program") }
        else {
            $q = $null; if ($match -is $pso) { $q = $match.PSObject.Properties['properties'] }; $props = if ($null -ne $q) { $q.Value } else { $null }
            $q = $null; if ($props -is $pso) { $q = $props.PSObject.Properties['Output'] }; $x = if ($null -ne $q) { $q.Value } else { $null }; $out = [string]$x
            $q = $null; if ($aObj) { $q = $ar['fileName'] }; $afn = if ($null -ne $q) { $q.Value } else { $null }
            if ([string]$afn -cne $out) { $artifactFindings.Add("program '$pidv': artifact fileName '$afn' differs from its target Output '$out'") }
            $q = $null; if ($aObj) { $q = $ar['id'] }; $aid = if ($null -ne $q) { $q.Value } else { $null }
            if ([string]$aid -cne [System.IO.Path]::GetFileNameWithoutExtension($out)) { $artifactFindings.Add("program '$pidv': artifact id '$aid' is not the Output stem") }
        }
        if ($kindBad) { continue }
        $q = $null; if ($isObj) { $q = $pr['invocations'] }
        foreach ($v in @(if ($null -ne $q) { $q.Value } else { $null })) {
            $vObj = $v -is $pso; $vr = $null; if ($vObj) { $vr = $v.PSObject.Properties }
            $q = $null; if ($vObj) { $q = $vr['id'] }; $vid = if ($null -ne $q) { $q.Value } else { $null }
            $q = $null; if ($vObj) { $q = $vr['runnerKey'] }; $rkv = if ($null -ne $q) { $q.Value } else { $null }; $rk = [string]$rkv
            $ids['invocation id'].Add([string]$vid); $ids['runnerKey'].Add($rk)
            $w = "invocation '$vid'"
            $queue.Add([object[]]@($v, 'invocation', $w, [string[]]$schema['invocation']))
            # arguments is the argument vector exactly as started: an array of strings, an empty one included (#486 AC-10; PR #551
            # review r4854548332).  Null, a scalar or any element that is no string is a finding, never converted or dropped.  A
            # plain assignment keeps the array as parsed (an if-expression would unroll a one-element or empty array).
            $q = $null; if ($vObj) { $q = $vr['arguments'] }
            if ($null -ne $q) {
                $av = $q.Value
                if ($null -eq $av) { $queue.Add("${w}: arguments must be an array of strings, not null") }
                elseif ($av -isnot [System.Array]) { $queue.Add("${w}: arguments must be an array of strings, not a single $($av.GetType().Name)") }
                else {
                    for ($ai = 0; $ai -lt $av.Count; $ai++) {
                        if ($av[$ai] -isnot [string]) { $queue.Add("${w}: arguments[$ai] must be a string, not $(if ($null -eq $av[$ai]) { 'null' } else { "a $($av[$ai].GetType().Name)" })") }
                    }
                }
            }
            if ([string]$vid -cne $rk) { $memberFindings.Add("invocation '$vid': id differs from runnerKey '$rk'") }
            $seen = @()
            $q = $null; if ($vObj) { $q = $vr['suiteMemberships'] }
            foreach ($m in @(if ($null -ne $q) { $q.Value } else { $null })) {
                $queue.Add([object[]]@($m, 'membership', "$w membership", [string[]]@('suiteId', 'disposition', 'order')))
                $mObj = $m -is $pso; $mr = $null; if ($mObj) { $mr = $m.PSObject.Properties }
                $q = $null; if ($mObj) { $q = $mr['suiteId'] }; $msid = if ($null -ne $q) { $q.Value } else { $null }; $sid = [string]$msid
                $q = $null; if ($mObj) { $q = $mr['disposition'] }; $mdisp = if ($null -ne $q) { $q.Value } else { $null }; $disp = [string]$mdisp
                $q = $null; if ($mObj) { $q = $mr['order'] }; $mord = if ($null -ne $q) { $q.Value } else { $null }
                $q = $null; if ($mObj) { $q = $mr['reason'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
                if ($suiteIds -cnotcontains $sid) { $memberFindings.Add("${rk}: membership in undefined suite '$sid'") }
                if ($dispositions -cnotcontains $disp) { $memberFindings.Add("${rk}: unknown disposition '$disp' in suite '$sid'") }
                if ($seen -ccontains $sid) { $memberFindings.Add("${rk}: more than one membership in suite '$sid'") }; $seen += $sid
                if ($disp -ne 'scheduled' -and -not [string]$x) { $memberFindings.Add("${rk}: $disp membership in '$sid' without a reason") }
                $ok = "$msid|$mdisp|$mord"
                if ($ordered.ContainsKey($ok)) { $collisionFindings.Add("order collision $ok between '$($ordered[$ok])' and '$rkv'") } else { $ordered[$ok] = $rk }
            }
            $q = $null; if ($vObj) { $q = $vr['executionPolicy'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
            $queue.Add([object[]]@($x, 'policy', "$w executionPolicy", [string[]]@('safetyClass', 'fixedTimeoutSeconds', 'perAdapterTimeout')))
            # executionContexts (optional; DES-C-TEST-011 4.1, operator decision D4 2026-12-22): the execution contexts the
            # invocation may run in, a non-empty array of distinct 'ci' / 'local'.  Absent: every context.  Membership, order and
            # traceability stay as registered; a runner outside the list reports the invocation not applicable, never runs it.
            $q = $null; if ($x -is $pso) { $q = $x.PSObject.Properties['executionContexts'] }
            if ($null -ne $q) {
                $ec = $q.Value
                if ($ec -isnot [System.Array] -or $ec.Count -eq 0) { $queue.Add("$w executionPolicy: executionContexts must be a non-empty array of 'ci' / 'local'") }
                else {
                    $ecSeen = @()
                    foreach ($e in $ec) {
                        if ($e -isnot [string] -or @('ci', 'local') -cnotcontains $e) { $queue.Add("$w executionPolicy: executionContexts entry '$e' is no execution context ('ci', 'local')") }
                        elseif ($ecSeen -ccontains $e) { $queue.Add("$w executionPolicy: executionContexts lists '$e' twice") }
                        $ecSeen += $e
                    }
                }
            }
            $q = $null; if ($vObj) { $q = $vr['informationalMemberships'] }
            foreach ($m in @(if ($null -ne $q) { $q.Value } else { $null })) { $queue.Add([object[]]@($m, 'info', "$w informational membership", [string[]]$schema['info'])) }
            $q = $null; if ($vObj) { $q = $vr['traceability'] }; $x = if ($null -ne $q) { $q.Value } else { $null }
            $queue.Add([object[]]@($x, 'invocationTraceability', "$w traceability", [string[]]@('issueRefs')))
        }
    }
    # --- test cases (DES-C-TEST-011 section 9.1, decision Q6) ---------------------------------------------------------
    # traceability.testCases of an executable or script record: each { id, testIssue } once, testIssue the one TEST issue
    # of the case or null (unmapped).  An invocation that runs only some cases lists their ids in traceability.testCaseIds.
    # issueRefs keep defects and other links and never repeat a TEST issue of testCases.  The requirement is not stored: it
    # is the Verifies line of the TEST issue.
    $caseFindings = [System.Collections.Generic.List[string]]::new()
    foreach ($p in $programs) {
        if ($p -isnot $pso -or [string](Get-P $p 'kind') -notin @('executable', 'script')) { continue }
        $w = "program '$(Get-P $p 'id')'"
        $known = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal); $testIssues = @()
        $tr = $p.PSObject.Properties['traceability']
        if ($null -ne $tr) {
            $queue.Add([object[]]@($tr.Value, 'programTraceability', "$w traceability", [string[]]@('testCases')))
            $tcp = $null; if ($tr.Value -is $pso) { $tcp = $tr.Value.PSObject.Properties['testCases'] }
            if ($null -ne $tcp -and ($tcp.Value -isnot [System.Array] -or $tcp.Value.Count -eq 0)) { $queue.Add("$w traceability: testCases must be a non-empty array") }
            elseif ($null -ne $tcp) {
                foreach ($c in $tcp.Value) {
                    $queue.Add([object[]]@($c, 'testCase', "$w test case", [string[]]$schema['testCase']))
                    if ($c -isnot $pso) { continue }
                    $cq = $c.PSObject.Properties['id']; $cid = if ($null -ne $cq) { $cq.Value } else { $null }
                    if ($cid -isnot [string] -or -not $cid.Trim()) { $queue.Add("$w test case: id must be a non-empty string") }
                    elseif (-not $known.Add($cid)) { $caseFindings.Add("${w}: test case '$cid' listed twice") }
                    $iq = $c.PSObject.Properties['testIssue']; $iv = if ($null -ne $iq) { $iq.Value } else { $null }
                    if ($null -ne $iv -and -not (($iv -is [int] -or $iv -is [long]) -and $iv -gt 0)) { $queue.Add("$w test case '$cid': testIssue must be an issue number or null, not '$iv'") }
                    elseif ($null -ne $iv) { $testIssues += [string]$iv }
                }
            }
            $rq = $null; if ($tr.Value -is $pso) { $rq = $tr.Value.PSObject.Properties['issueRefs'] }
            # an issue reference is a number or '#N'
            foreach ($ref in @(if ($null -ne $rq) { $rq.Value })) { if ($testIssues -contains ([string]$ref).TrimStart('#')) { $caseFindings.Add("${w}: issueRefs repeat TEST issue $ref of its testCases") } }
        }
        foreach ($v in @(Get-P $p 'invocations')) {
            if ($v -isnot $pso) { continue }
            $vt = Get-P $v 'traceability'; if ($vt -isnot $pso) { continue }
            $wv = "invocation '$(Get-P $v 'id')'"
            $idq = $vt.PSObject.Properties['testCaseIds']
            if ($null -ne $idq -and ($idq.Value -isnot [System.Array] -or $idq.Value.Count -eq 0)) { $queue.Add("$wv traceability: testCaseIds must be a non-empty array") }
            elseif ($null -ne $idq) {
                foreach ($i in $idq.Value) { if ($i -isnot [string] -or -not $known.Contains($i)) { $caseFindings.Add("${wv}: testCaseIds names '$i', which is no test case of $w") } }
            }
            $rq = $vt.PSObject.Properties['issueRefs']
            foreach ($ref in @(if ($null -ne $rq) { $rq.Value })) { if ($testIssues -contains ([string]$ref).TrimStart('#')) { $caseFindings.Add("${wv}: issueRefs repeat TEST issue $ref of the testCases of $w") } }
        }
    }
    # --- adapter types (DES-C-TEST-011 section 9.2, #444) -------------------------------------------------------------
    # Optional root section adapterTypes { priorityClasses [ { id, failureMakesCiRed } ], types [ { id, priority, devices } ] }:
    # classes listed from the highest to the lowest, each type with one known class and device symbols of
    # include/intel_pci_ids.h (resolved by Get-AvbAdapterTypes), no device under two types.  Reporting data only: it selects
    # no test and changes no verdict.
    $typeFindings = [System.Collections.Generic.List[string]]::new()
    $atq = $null; if ($Registry -is $pso) { $atq = $Registry.PSObject.Properties['adapterTypes'] }
    if ($null -ne $atq) {
        $at = $atq.Value
        $queue.Add([object[]]@($at, 'adapterTypes', 'adapterTypes', [string[]]$schema['adapterTypes']))
        $classIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        $pcq = $null; $tyq = $null; if ($at -is $pso) { $pcq = $at.PSObject.Properties['priorityClasses']; $tyq = $at.PSObject.Properties['types'] }
        if ($null -ne $pcq -and ($pcq.Value -isnot [System.Array] -or $pcq.Value.Count -eq 0)) { $queue.Add('adapterTypes: priorityClasses must be a non-empty array') }
        elseif ($null -ne $pcq) {
            foreach ($c in $pcq.Value) {
                $queue.Add([object[]]@($c, 'priorityClass', 'adapterTypes priority class', [string[]]$schema['priorityClass']))
                if ($c -isnot $pso) { continue }
                $cid = Get-P $c 'id'
                if ($cid -isnot [string] -or -not $cid.Trim()) { $queue.Add('adapterTypes priority class: id must be a non-empty string') }
                elseif (-not $classIds.Add($cid)) { $typeFindings.Add("adapterTypes: priority class '$cid' declared twice") }
                $fq = $c.PSObject.Properties['failureMakesCiRed']
                if ($null -ne $fq -and $fq.Value -isnot [bool]) { $queue.Add("adapterTypes priority class '$cid': failureMakesCiRed must be true or false, not '$($fq.Value)'") }
            }
        }
        if ($null -ne $tyq -and $tyq.Value -isnot [System.Array]) { $queue.Add('adapterTypes: types must be an array') }
        elseif ($null -ne $tyq) {
            $typeIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal); $owner = @{}
            foreach ($t in $tyq.Value) {
                $queue.Add([object[]]@($t, 'adapterType', 'adapterTypes type', [string[]]$schema['adapterType']))
                if ($t -isnot $pso) { continue }
                $tid = Get-P $t 'id'
                if ($tid -isnot [string] -or -not $tid.Trim()) { $queue.Add('adapterTypes type: id must be a non-empty string'); $tid = '' }
                elseif (-not $typeIds.Add($tid)) { $typeFindings.Add("adapterTypes: type '$tid' declared twice") }
                $prq = $t.PSObject.Properties['priority']
                if ($null -ne $prq -and -not $classIds.Contains([string]$prq.Value)) { $typeFindings.Add("adapterTypes type '$tid': priority '$($prq.Value)' is no priority class") }
                $dq = $t.PSObject.Properties['devices']
                if ($null -ne $dq -and $dq.Value -isnot [System.Array]) { $queue.Add("adapterTypes type '$tid': devices must be an array of device symbols") }
                elseif ($null -ne $dq) {
                    foreach ($d in $dq.Value) {
                        if ($d -isnot [string] -or $d -cnotmatch '^INTEL_DEV_[A-Z0-9_]+$') { $queue.Add("adapterTypes type '$tid': device '$d' is no INTEL_DEV_ symbol of include/intel_pci_ids.h"); continue }
                        if ($owner.ContainsKey($d)) { $typeFindings.Add("adapterTypes: device '$d' is listed under type '$($owner[$d])' and type '$tid'") } else { $owner[$d] = $tid }
                    }
                }
            }
        }
    }
    # --- closed schema ---------------------------------------------------------------------------------------------
    foreach ($c in $queue) {
        if ($c -is [string]) { $res['registry-schema'].Add($c); continue }
        $o = $c[0]; $ck = $c[1]; $where = $c[2]
        if ($o -isnot $pso) { $res['registry-schema'].Add("${where}: not an object"); continue }
        $allowed = $schema[$ck]; $or = $o.PSObject.Properties
        foreach ($n in $or.Name) { if ($allowed -cnotcontains $n) { $res['registry-schema'].Add("${where}: property '$n' not allowed in a $ck record") } }
        foreach ($n in $c[3]) { if ($null -eq $or[$n]) { $res['registry-schema'].Add("${where}: required property '$n' missing") } }
    }
    # --- identities and references, in rule order ------------------------------------------------------------------
    $groupComparer = [System.StringComparer]::Create([System.Globalization.CultureInfo]::CurrentCulture, $true)
    foreach ($spec in @(@('suite id', $suiteIds), @('program id', $ids['program id']), @('invocation id', $ids['invocation id']), @('runnerKey', $ids['runnerKey']),
                        @('build target id', $ids['build target id']), @('artifact id', $ids['artifact id']), @('artifact fileName', $ids['artifact fileName']))) {
        $count = [System.Collections.Generic.Dictionary[string,int]]::new($groupComparer); $firstSeen = [System.Collections.Generic.List[string]]::new()
        foreach ($id in $spec[1]) { if ($count.ContainsKey($id)) { $count[$id]++ } else { $count[$id] = 1; $firstSeen.Add($id) } }
        foreach ($id in $firstSeen) { if ($count[$id] -gt 1) { $res['registry-identities'].Add("duplicate $($spec[0]) '$id'") } }
    }
    foreach ($s in $suites) { foreach ($d in @(Get-P $s 'derivedFrom')) { if ($null -ne $d -and $suiteIds -cnotcontains [string]$d) { $res['registry-identities'].Add("suite '$(Get-P $s 'id')' derives from undefined suite '$d'") } } }
    foreach ($list in $fullRunFindings, $memberFindings, $collisionFindings, $artifactFindings, $caseFindings, $typeFindings) { foreach ($f in $list) { $res['registry-identities'].Add($f) } }
    return $res
}

# The adapter type section of a VALID parsed model (DES-C-TEST-011 section 9.2, #444), resolved against the device
# symbols of include/intel_pci_ids.h, the single source of device IDs.  Result:
#   Present     $false when the model has no adapterTypes section (then nothing else is set)
#   Sha256      hash of the section as parsed (compact JSON), recorded by every run (#444 AC7)
#   Classes     priority classes in their order, highest first: @{ Id; FailureMakesCiRed }
#   Types       @{ Id; Priority; Devices (@{ Symbol; DeviceId '0x125C' }) } in their order
#   Problems    device symbols the header does not define
# Reporting data only: no test selection and no verdict reads it.
# Present and Sha256 alone (Get-AvbAdapterTypesDigest): what every run records in its provenance (#444 AC7, #592), from the
# parsed section only.  The device header is read only to resolve the types; a run's provenance never depends on it, so a
# results document is never lost to a file the recorded fields do not use (CI run 51137189500, TEST-VERDICT-008).
function Get-AvbAdapterTypesDigest {
    param([Parameter(Mandatory)]$Registry)
    $q = $Registry.PSObject.Properties['adapterTypes']
    if ($null -eq $q) { return [pscustomobject]@{ Present = $false; Sha256 = $null } }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes(($q.Value | ConvertTo-Json -Depth 10 -Compress))) } finally { $sha.Dispose() }
    return [pscustomobject]@{ Present = $true; Sha256 = (-join ($bytes | ForEach-Object { $_.ToString('x2') })) }
}
function Get-AvbAdapterTypes {
    param([Parameter(Mandatory)]$Registry, [string]$PciIdsPath = (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'include\intel_pci_ids.h'))
    $r = [pscustomobject]@{ Present = $false; Sha256 = $null; Classes = @(); Types = @(); Problems = @() }
    $dg = Get-AvbAdapterTypesDigest -Registry $Registry
    if (-not $dg.Present) { return $r }
    $section = $Registry.adapterTypes
    $symbols = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($PciIdsPath)) {
        if ($line -cmatch '^\s*#define\s+(INTEL_DEV_[A-Z0-9_]+)\s+0x([0-9A-Fa-f]{4})U?\b') { $symbols[$Matches[1]] = '0x' + $Matches[2].ToUpperInvariant() }
    }
    $r.Present = $true
    $r.Sha256 = $dg.Sha256
    $r.Classes = @(foreach ($c in @($section.priorityClasses)) { [pscustomobject]@{ Id = [string]$c.id; FailureMakesCiRed = [bool]$c.failureMakesCiRed } })
    $problems = @()
    $r.Types = @(foreach ($t in @($section.types)) {
        $devs = @(foreach ($d in @($t.devices)) {
            if ($symbols.ContainsKey([string]$d)) { [pscustomobject]@{ Symbol = [string]$d; DeviceId = $symbols[[string]$d] } }
            else { $problems += "adapterTypes type '$($t.id)': device symbol '$d' is not defined in $PciIdsPath" }
        })
        [pscustomobject]@{ Id = [string]$t.id; Priority = [string]$t.priority; Devices = $devs }
    })
    $r.Problems = $problems
    return $r
}

# The adapter type of one PCI device ID ('0x125C') under a resolved section (Get-AvbAdapterTypes).  Known $false: no type
# lists the device; it is reported as an unknown type and treated like the first (highest) priority class, as is every
# device when there is no section.
function Get-AvbAdapterTypeOf {
    param([Parameter(Mandatory)]$Policy, [Parameter(Mandatory)][string]$DeviceId)
    $did = '0x' + ([Convert]::ToUInt16(($DeviceId -replace '^0[xX]', ''), 16)).ToString('X4')
    $top = @($Policy.Classes)[0]
    foreach ($t in @($Policy.Types)) {
        if (@($t.Devices | Where-Object { $_.DeviceId -ceq $did }).Count) {
            $c = @($Policy.Classes | Where-Object { $_.Id -ceq $t.Priority })[0]
            return [pscustomobject]@{ DeviceId = $did; Type = $t.Id; Known = $true; Priority = $t.Priority; FailureMakesCiRed = $c.FailureMakesCiRed }
        }
    }
    return [pscustomobject]@{ DeviceId = $did; Type = $null; Known = $false; Priority = $(if ($top) { $top.Id } else { $null }); FailureMakesCiRed = $(if ($top) { $top.FailureMakesCiRed } else { $true }) }
}

# The selection of one suite from a VALID parsed model (Read-AvbTestRegistry without problems; the caller refuses an
# invalid one).  A suite with derivedFrom is the concatenation of the suites it derives from, in that order.  Within one
# suite every membership disposition is ordered by its own order value.  An entry is written as the runner names it: the
# membership's spelling when there is one, else the invocation's runnerKey.  Pure query of registry data: no test name,
# suite or disposition of its own.
#   Id            the declared spelling of the suite (-Suite is matched case-insensitively); $null when not declared
#   Known         $false when the model declares no suite with this id (everything else is then empty)
#   Scheduled     entries with disposition scheduled, in run order
#   CoverageGaps  ordered map entry -> reason (disposition coverage-gap)
#   AttendedOnly  ordered map entry -> reason (disposition attended-only)
#   Index         every registered invocation of the model by entry text (runnerKey and every spelling):
#                 @{ RunnerKey; Kind (executable | script); Program (program id); Script (repository-relative script path, scripts
#                 only); Arguments (string[], the argument vector exactly as registered); SafetyClass (executionPolicy.safetyClass,
#                 $null for an invocation that needs no hardware); TestCaseIds (string[], traceability.testCaseIds);
#                 TestCases (hashtable case id -> TEST issue number or $null, the program's traceability.testCases);
#                 ExecutionContexts (string[], executionPolicy.executionContexts; empty when it may run in every context) }
# Runtime (#486): one pass over the programs builds the index and, per part of the suite, the membership rows of each
# disposition in registry order; each disposition is then sorted by order (Sort-Object, as before).
function Get-AvbTestSuiteSelection {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$Suite)
    $suites = @($Registry.suites | Where-Object { $null -ne $_ })
    $result = [pscustomobject]@{ Suite = $Suite; Id = $null; Known = $false; Scheduled = @(); CoverageGaps = [ordered]@{}; AttendedOnly = [ordered]@{}; Index = @{} }
    # The suite name is matched case-insensitively, as the runner's former ValidateSet and suite switch did (PR #551 review
    # r4854548396); memberships are resolved under the declared spelling (Id).  A valid model declares no two ids that differ
    # only in case (registry-identities).
    $record = @($suites | Where-Object { [string]$_.id -eq $Suite })
    $parts = @()
    if ($record.Count -eq 1) {
        $result.Id = [string]$record[0].id
        $parts = @(if ($record[0].PSObject.Properties['derivedFrom'] -and $null -ne $record[0].derivedFrom) { @($record[0].derivedFrom | ForEach-Object { [string]$_ }) } else { $result.Id })
    }
    # rows[part] = scheduled, coverage-gap and attended-only rows of that part
    $rows = @(foreach ($part in $parts) { ,@([System.Collections.Generic.List[object]]::new(), [System.Collections.Generic.List[object]]::new(), [System.Collections.Generic.List[object]]::new()) })
    $index = $result.Index
    foreach ($p in @($Registry.programs)) {
        # The program's case -> TEST issue map (traceability.testCases, section 9.1; #585 interface part, #592 F6): one entry
        # per case, the issue number or $null (unmapped). Empty when the program declares none.
        $caseIssues = @{}
        if ($p.PSObject.Properties['traceability'] -and $null -ne $p.traceability -and $p.traceability.PSObject.Properties['testCases']) {
            foreach ($c in @($p.traceability.testCases)) { if ($null -ne $c -and $c.PSObject.Properties['id']) { $caseIssues[[string]$c.id] = $(if ($c.PSObject.Properties['testIssue']) { $c.testIssue } else { $null }) } }
        }
        foreach ($v in @($p.invocations)) {
            if (-not ($null -ne $v)) { continue }
            $info = @{ RunnerKey = [string]$v.runnerKey; Kind = [string]$p.kind; Program = [string]$p.id; Script = $(if ([string]$p.kind -ceq 'script') { [string]$p.script } else { $null })
                       TestCases = $caseIssues
                       Arguments = [string[]]@(foreach ($a in @($v.arguments)) { if ($null -ne $a) { ,$a } })
                       SafetyClass = $(if ($null -ne $v.executionPolicy -and $null -ne $v.executionPolicy.safetyClass) { [string]$v.executionPolicy.safetyClass } else { $null })
                       # The planned cases of this invocation (traceability.testCaseIds, #592): the dispatch record names them.
                       TestCaseIds = [string[]]@(if ($v.PSObject.Properties['traceability'] -and $null -ne $v.traceability -and $v.traceability.PSObject.Properties['testCaseIds']) { @($v.traceability.testCaseIds) | Where-Object { $null -ne $_ } })
                       # The execution contexts it may run in (executionPolicy.executionContexts, D4); empty: every context.
                       ExecutionContexts = [string[]]@(if ($null -ne $v.executionPolicy -and $v.executionPolicy.PSObject.Properties['executionContexts']) { @($v.executionPolicy.executionContexts) | Where-Object { $null -ne $_ } }) }
            $index[[string]$v.runnerKey] = $info
            foreach ($m in @($v.suiteMemberships)) {
                if (-not ($null -ne $m)) { continue }
                if ($m.PSObject.Properties['spelling'] -and [string]$m.spelling) { $index[[string]$m.spelling] = $info }
                for ($i = 0; $i -lt $parts.Count; $i++) {
                    if ([string]$m.suiteId -cne $parts[$i]) { continue }
                    $row = [pscustomobject]@{ Disposition = [string]$m.disposition; Order = [long]$m.order; Reason = $(if ($m.PSObject.Properties['reason']) { [string]$m.reason } else { '' }); RunnerKey = [string]$v.runnerKey
                                              Entry = $(if ($m.PSObject.Properties['spelling'] -and [string]$m.spelling) { [string]$m.spelling } else { [string]$v.runnerKey }) }
                    if ($row.Disposition -ceq 'scheduled') { $rows[$i][0].Add($row) } elseif ($row.Disposition -ceq 'coverage-gap') { $rows[$i][1].Add($row) } elseif ($row.Disposition -ceq 'attended-only') { $rows[$i][2].Add($row) }
                }
            }
        }
    }
    if ($record.Count -ne 1) { return $result }
    $result.Known = $true
    # A derived suite whose parts overlap selects each invocation once per disposition, at its first position and under that
    # position's spelling (#486 Clause 3; PR #551 review r4854548458): identity is the invocation's runnerKey, so two
    # spellings of one invocation are one entry and two variants of one executable stay two.
    $scheduled = [System.Collections.Generic.List[string]]::new()
    $seen = @([System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal), [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal),
              [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal))
    for ($i = 0; $i -lt $parts.Count; $i++) {
        foreach ($r in @($rows[$i][0] | Sort-Object Order)) { if ($seen[0].Add($r.RunnerKey)) { $scheduled.Add($r.Entry) } }
        foreach ($r in @($rows[$i][1] | Sort-Object Order)) { if ($seen[1].Add($r.RunnerKey)) { $result.CoverageGaps[$r.Entry] = $r.Reason } }
        foreach ($r in @($rows[$i][2] | Sort-Object Order)) { if ($seen[2].Add($r.RunnerKey)) { $result.AttendedOnly[$r.Entry] = $r.Reason } }
    }
    $result.Scheduled = [string[]]$scheduled.ToArray()
    return $result
}

# The members of one informational set (informationalMemberships[].setId) of a VALID parsed model, in set order: by
# order value, equal values in registry order.  Set membership is independent of suite membership - a member may belong
# to no suite - and the safety class is reported, never used to filter.  The set id is matched exactly (sets are not
# declared in the model; there is no spelling to resolve).  Pure query of registry data: no set, test name or order of
# its own.
#   Set      the requested set id
#   Members  rows @{ RunnerKey; Kind (executable | script); Program (program id); Script (repository-relative script path,
#            scripts only); Arguments (string[], exactly as registered); SafetyClass ($null when none); Suites (string[],
#            the suite ids of its memberships, informational); Order (the set order value) }
function Get-AvbTestSetSelection {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$Set)
    $rows = [System.Collections.Generic.List[object]]::new(); $pos = 0
    foreach ($p in @($Registry.programs)) {
        foreach ($v in @($p.invocations)) {
            if ($null -eq $v) { continue }
            foreach ($m in @($v.informationalMemberships)) {
                if ($null -eq $m -or [string]$m.setId -cne $Set) { continue }
                $rows.Add([pscustomobject]@{ RunnerKey = [string]$v.runnerKey; Kind = [string]$p.kind; Program = [string]$p.id
                    Script = $(if ([string]$p.kind -ceq 'script') { [string]$p.script } else { $null })
                    Arguments = [string[]]@(foreach ($a in @($v.arguments)) { if ($null -ne $a) { ,$a } })
                    SafetyClass = $(if ($null -ne $v.executionPolicy -and $null -ne $v.executionPolicy.safetyClass) { [string]$v.executionPolicy.safetyClass } else { $null })
                    Suites = [string[]]@(foreach ($s in @($v.suiteMemberships)) { if ($null -ne $s) { [string]$s.suiteId } })
                    Order = [long]$m.order; Position = $pos })
                $pos++
            }
        }
    }
    $members = @($rows | Sort-Object -Property Order, Position | Select-Object -Property RunnerKey, Kind, Program, Script, Arguments, SafetyClass, Suites, Order)
    return [pscustomobject]@{ Set = $Set; Members = $members }
}

# The suites of the full local run of a VALID parsed model, in run order: every suite with fullRunOrder (suites[], #486
# Increment 3, Q 2026-12-15), ascending.  Pure query of registry data: no suite name or order of its own.
function Get-AvbTestFullRunOrder {
    param([Parameter(Mandatory)]$Registry)
    $rows = @(foreach ($s in @($Registry.suites)) { if ($null -ne $s -and $null -ne $s.PSObject.Properties['fullRunOrder']) { [pscustomobject]@{ Id = [string]$s.id; Order = [long]$s.fullRunOrder } } })
    return [string[]]@($rows | Sort-Object -Property Order | ForEach-Object { $_.Id })
}

# The default per-test timeout of a declared suite of a VALID parsed model (suites[].defaultTimeoutSeconds, #486 AC-16,
# Increment 6), the suite matched as Get-AvbTestSuiteSelection matches it (case-insensitive).  The only source of a suite
# default: no entry point or library keeps a value of its own.  Throws for a suite that is not declared exactly once.
function Get-AvbTestSuiteDefaultTimeoutSeconds {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$Suite)
    $r = @($Registry.suites | Where-Object { $null -ne $_ -and [string]$_.id -eq $Suite })
    if ($r.Count -ne 1) { throw "suite '$Suite' is not declared exactly once in the test registry (suites[].id)" }
    return [int]$r[0].defaultTimeoutSeconds
}

# The compiled closure of sources (#486 Increment 8: test parameters of a shared header): every repository file the given
# sources reach through quoted #include directives, transitively, the sources included.  A name resolves against the
# directory of the including file, then against each -I / /I directory of -Includes (repository-relative).  Conditional
# includes count (an over-approximation: a header the preprocessor skips still gets its generated header); angle-bracket
# includes are system headers and are not followed.  Text from -Files (repository-relative path -> text) or from disk
# under -RepoRoot.  Returns repository-relative paths with forward slashes, sources first, in discovery order.
function Get-AvbTestSourceClosure {
    param([string[]]$Sources, [string]$Includes = '', [string]$RepoRoot, [System.Collections.IDictionary]$Files)
    if (-not $RepoRoot -and $null -eq $Files) { throw 'Get-AvbTestSourceClosure: give -RepoRoot or -Files' }
    $norm = { param([string]$P)   # repository-relative, forward slashes, '.' and '..' resolved
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($x in ($P.Replace('\', '/') -split '/')) { if (-not $x -or $x -eq '.') { continue }; if ($x -eq '..') { if ($parts.Count) { $parts.RemoveAt($parts.Count - 1) } ; continue }; $parts.Add($x) }
        $parts -join '/' }
    $idx = @{}   # case-insensitive, as Windows paths
    if ($null -ne $Files) { foreach ($k in $Files.Keys) { $idx[(& $norm ([string]$k))] = [string]$k } }
    $exists = { param([string]$P) if ($null -ne $Files) { return $idx.ContainsKey($P) }; return [System.IO.File]::Exists((Join-Path $RepoRoot $P)) }
    $text = { param([string]$P) if ($null -ne $Files) { return [string]$Files[$idx[$P]] }; return [System.IO.File]::ReadAllText((Join-Path $RepoRoot $P)) }
    $incDirs = @(foreach ($m in [regex]::Matches($Includes, '(?:^|\s)[-/]I\s*"?([^"\s]+)"?')) { & $norm $m.Groups[1].Value })
    $out = New-Object System.Collections.Generic.List[string]; $seen = @{}
    $queue = New-Object System.Collections.Generic.Queue[string]
    foreach ($s in @($Sources | Where-Object { $_ })) { $n = & $norm $s; if (-not $seen.ContainsKey($n)) { $seen[$n] = $true; $queue.Enqueue($n) } }
    while ($queue.Count) {
        $f = $queue.Dequeue()
        if (-not (& $exists $f)) { continue }
        $out.Add($(if ($null -ne $Files) { (& $norm $idx[$f]) } else { $f }))
        $dir = if ($f.Contains('/')) { $f.Substring(0, $f.LastIndexOf('/')) } else { '' }
        foreach ($m in [regex]::Matches((& $text $f), '(?m)^[ \t]*#[ \t]*include[ \t]*"([^"]+)"')) {
            $name = $m.Groups[1].Value; $hit = $null
            foreach ($base in @(@($dir) + $incDirs)) { $c = & $norm $(if ($base) { "$base/$name" } else { $name }); if (& $exists $c) { $hit = $c; break } }
            if ($hit -and -not $seen.ContainsKey($hit)) { $seen[$hit] = $true; $queue.Enqueue($hit) }
        }
    }
    return , $out.ToArray()
}

# The test parameters of a registered PowerShell test script (#486 AC-16, Increment 8, G0b): the testParameters of the
# script's own record (kind script, field script), as an ordered dictionary name -> integer value in declaration order.
# The script reads its parameters only through this function: tests/Registry.json is their one authored location.
#   -Registry: a parsed model (the caller validated it); otherwise the file (-Path, or tests\Registry.json under -RepoRoot,
#   or the default path) is read and validated here, and an invalid registry throws.  Throws when no script record names
#   -Script or the record declares no test parameters, and for a declared override: no script resolves one, so a declared
#   override would silently not apply.
function Get-AvbTestScriptParameters {
    param([Parameter(Mandatory)][string]$Script, $Registry, [string]$RepoRoot, [string]$Path)
    $model = $Registry
    if ($null -eq $model) {
        $rp = if ($Path) { $Path } elseif ($RepoRoot) { Join-Path $RepoRoot 'tests\Registry.json' } else { Get-AvbTestRegistryPath }
        $rd = Read-AvbTestRegistry -Path $rp
        $bad = @(foreach ($k in @($rd.Problems.Keys)) { foreach ($m in @($rd.Problems[$k])) { "${k}: $m" } })
        if ($bad.Count) { throw "Get-AvbTestScriptParameters: the test registry $rp is invalid: $($bad -join ' | ')" }
        $model = $rd.Registry
    }
    $key = $Script.Replace('\', '/')
    $rec = @(foreach ($p in @($model.programs)) { if ($null -ne $p -and [string]$p.kind -ceq 'script' -and $null -ne $p.PSObject.Properties['script'] -and ([string]$p.script).Replace('\', '/') -ieq $key) { $p } })
    if ($rec.Count -ne 1) { throw "Get-AvbTestScriptParameters: no script record '$key' in the test registry" }
    if ($null -eq $rec[0].PSObject.Properties['testParameters']) { throw "Get-AvbTestScriptParameters: the record of '$key' declares no test parameters" }
    $out = [ordered]@{}
    foreach ($tp in @($rec[0].testParameters | Where-Object { $null -ne $_ })) {
        if ($null -ne $tp.PSObject.Properties['override']) { throw "Get-AvbTestScriptParameters: test parameter '$($tp.name)' of '$key' declares the override '$($tp.override)'; a script resolves no override" }
        $out[[string]$tp.name] = [long]$tp.value
    }
    return $out
}

# The compile inputs of an nmake target's makefile (#486 AC-16: the test parameters of the sources it compiles reach the
# makefile build too).  The makefile stays the authority of its build; this reads it: its own NAME=value macro definitions
# (a later one replaces an earlier one), $(NAME) expanded (an undefined macro stays unexpanded), then every .c/.cpp token
# is a source and every /I or -I directory an include directory, both relative to the makefile's folder (an absolute path
# or one with an unexpanded macro is outside the repository and is skipped).  Text from -Files (repository-relative path ->
# text) or from disk under -RepoRoot.  Throws when the makefile is no file: its build inputs cannot be known.
# Returns @{ Sources = repository-relative paths (forward slashes, in order, unique); Includes = '-I <dir> ...' for
# Get-AvbTestSourceClosure }.
function Get-AvbTestMakefileInputs {
    param([Parameter(Mandatory)][string]$Makefile, [string]$RepoRoot, [System.Collections.IDictionary]$Files)
    if (-not $RepoRoot -and $null -eq $Files) { throw 'Get-AvbTestMakefileInputs: give -RepoRoot or -Files' }
    $mk = $Makefile.Replace('\', '/'); $text = $null
    if ($null -ne $Files) { foreach ($k in $Files.Keys) { if (([string]$k).Replace('\', '/') -ieq $mk) { $text = [string]$Files[$k]; break } } }
    elseif ([System.IO.File]::Exists((Join-Path $RepoRoot $mk))) { $text = [System.IO.File]::ReadAllText((Join-Path $RepoRoot $mk)) }
    if ($null -eq $text) { throw "Get-AvbTestMakefileInputs: the makefile '$mk' is no file; the build inputs of its nmake target cannot be known" }
    $dir = if ($mk.Contains('/')) { $mk.Substring(0, $mk.LastIndexOf('/')) } else { '' }
    $rel = { param([string]$P)   # makefile-relative -> repository-relative; $null outside the repository
        if ($P -match '\$\(' -or $P -match '^[A-Za-z]:' -or $P.StartsWith('/') -or $P.StartsWith('\')) { return $null }
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($x in (("$dir/$P").Replace('\', '/') -split '/')) { if (-not $x -or $x -eq '.') { continue }; if ($x -eq '..') { if (-not $parts.Count) { return $null }; $parts.RemoveAt($parts.Count - 1); continue }; $parts.Add($x) }
        $parts -join '/' }
    # definitions in file order, each value expanded when it is defined (so CFLAGS=$(CFLAGS) /MDd appends, as in nmake);
    # CRLF files: the value ends before the line break
    $macros = @{}
    $sub = { param([string]$S) [regex]::Replace($S, '\$\(([A-Za-z_][A-Za-z0-9_]*)\)', { param($x) $n = $x.Groups[1].Value; if ($macros.ContainsKey($n)) { $macros[$n] } else { $x.Value } }) }
    foreach ($m in [regex]::Matches($text, '(?m)^[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*([^\r\n]*?)[ \t]*\r?$')) { $macros[$m.Groups[1].Value] = & $sub $m.Groups[2].Value }
    $expanded = & $sub $text
    $src = New-Object System.Collections.Generic.List[string]; $inc = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($expanded, '(?<![\w.$/\\-])([\w./\\-]+\.(?:c|cpp))(?![\w.])')) { $r = & $rel $m.Groups[1].Value; if ($null -ne $r -and -not $src.Contains($r)) { $src.Add($r) } }
    foreach ($m in [regex]::Matches($expanded, '(?:^|\s)[-/]I[ \t]*"?([^"\s]+)"?')) { $r = & $rel $m.Groups[1].Value; if ($null -ne $r) { $d = if ($r) { $r } else { '.' }; if (-not $inc.Contains($d)) { $inc.Add($d) } } }
    return @{ Sources = [string[]]$src.ToArray(); Includes = (@($inc | ForEach-Object { "-I $_" }) -join ' ') }
}

# The compiled closure of every build target of one program record (Get-AvbTestSourceClosure over each target's Source,
# ExtraSources and Includes; for an nmake target over the sources and include directories its makefile names,
# Get-AvbTestMakefileInputs), without duplicates.
function Get-AvbTestProgramClosure {
    param([Parameter(Mandatory)]$Program, [string]$RepoRoot, [System.Collections.IDictionary]$Files)
    $all = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Program.PSObject.Properties['build'] -or $null -eq $Program.build -or $null -eq $Program.build.PSObject.Properties['targets']) { return , $all.ToArray() }
    foreach ($t in @($Program.build.targets)) {
        if ($null -eq $t -or $null -eq $t.PSObject.Properties['properties'] -or $null -eq $t.properties) { continue }
        $pr = $t.properties
        $src = @(foreach ($n in 'Source', 'ExtraSources') { if ($null -ne $pr.PSObject.Properties[$n]) { ([string]$pr.$n) -split '\s+' | Where-Object { $_ } } })
        $inc = if ($null -ne $pr.PSObject.Properties['Includes']) { [string]$pr.Includes } else { '' }
        if ($null -ne $pr.PSObject.Properties['Makefile'] -and [string]$pr.Makefile) {
            $mi = Get-AvbTestMakefileInputs -Makefile ([string]$pr.Makefile) -RepoRoot $RepoRoot -Files $Files
            $src = @($src) + @($mi.Sources); $inc = "$inc $($mi.Includes)".Trim()
        }
        foreach ($x in (Get-AvbTestSourceClosure -Sources $src -Includes $inc -RepoRoot $RepoRoot -Files $Files)) { if (-not $all.Contains($x)) { $all.Add($x) } }
    }
    return , $all.ToArray()
}

# The header Build-Tests.ps1 compiles into the programs that build $Source (#486 AC-16/17: generated headers are derived
# consumers): the testParameters of the program-source record of that file, as AVB_PARAM_<NAME> (and _MIN/_MAX when the
# range is declared).  Pure function of a VALID parsed model; $null when the file has no record with test parameters.
# Returns @{ FileName = '<stem>_params.h'; Text }.
function Get-AvbTestParameterHeader {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$Source)
    $norm = $Source.Replace('\', '/')
    $rec = @($Registry.programs | Where-Object { $null -ne $_ -and [string]$_.kind -eq 'source' -and [string]$_.role -ceq 'program-source' -and ([string]$_.path).Replace('\', '/') -ieq $norm })
    if ($rec.Count -ne 1 -or $null -eq $rec[0].PSObject.Properties['testParameters']) { return $null }
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($norm)
    $guard = 'AVB_TEST_PARAMS_' + ($stem.ToUpperInvariant() -replace '[^A-Z0-9]', '_') + '_H'
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("/* Generated by tools/build/Build-Tests.ps1 from tests/Registry.json, program-source '$([string]$rec[0].path)'.")
    $lines.Add(' * Do not edit: the registry is the only authored source of these values (#486 AC-16). */')
    $lines.Add("#ifndef $guard"); $lines.Add("#define $guard")
    foreach ($tp in @($rec[0].testParameters)) {
        $ov = if ($null -ne $tp.PSObject.Properties['override']) { ", override $($tp.override)" } else { '' }
        $lines.Add("/* $($tp.name): $($tp.unit)$ov */")
        $lines.Add("#define AVB_PARAM_$($tp.name) $([long]$tp.value)")
        if ($null -ne $tp.PSObject.Properties['minimum']) { $lines.Add("#define AVB_PARAM_$($tp.name)_MIN $([long]$tp.minimum)") }
        if ($null -ne $tp.PSObject.Properties['maximum']) { $lines.Add("#define AVB_PARAM_$($tp.name)_MAX $([long]$tp.maximum)") }
    }
    $lines.Add("#endif"); $lines.Add('')
    return [pscustomobject]@{ FileName = "${stem}_params.h"; Text = ($lines -join "`r`n") }
}

# The derived execution budget of one invocation in one suite of a VALID parsed model (#486 AC-16: "Derived execution
# budgets SHALL use those canonical inputs through one shared calculation mechanism.  Runtime adapter counts and explicit
# operator overrides remain distinguishable from the canonical defaults; the effective configuration and its origin SHALL
# be recorded"; AC-17: budget checks cover the selected testcase modes and the adapter scaling).  The one calculation: the
# executor reports it for every test it starts, the completeness test compares it at the worst case with the authored
# budget of every scheduled invocation.  Pure function of registry data and its arguments.
#   Inputs: the testParameters of the program-source records of the sources the invocation's build targets compile
#   (Source, ExtraSources).  A duration parameter with a budget adds to the run time per adapter (scope adapter) or once
#   (scope run), times its fixed count (times), times the value of its count parameter (repeat); of one group only the
#   selected alternative counts (the longest one at the worst case).  A budget with invocations counts only for the
#   invocations it names (ordinal runnerKey) with a count above 0, times that count; for any other invocation the
#   duration does not count (#486 AC-17 Increment 9).
#   -Environment (the environment the test inherits; the test source applies the same rules): an env: override of a
#   count applies when the variable exists and its integer prefix (C atoi) lies inside the count's range, otherwise the
#   canonical value stays; an env: override of a duration selects that alternative of its group when the variable is set
#   and not empty, otherwise the group's alternatives without an override count.  An override that is no environment
#   variable cannot be resolved by an executor: it throws.
#   -WorstCase: a count with an override at its maximum, the longest alternative of every group.
#   -AdapterCount: the observed adapter count (at least 1, at most the invocation's perAdapterTimeout.MaxAdapters); -1
#   (not observed) counts MaxAdapters, or 1 without one - the rule of the authored per-adapter budget.
#   Reserve: suites[Suite].budgetReservePercent p; DerivedSeconds = ceiling(NeedSeconds x (100 + p) / 100).  Throws when
#   a duration counts and the suite declares no reserve.  DerivedSeconds is $null when no duration counts.
# Returns [pscustomobject] RunnerKey, Suite, Sources, AdapterCount, AdapterOrigin, Parameters (one row per test parameter:
# Source, Name, Value, Unit, Origin 'registry' | the override that applied | 'registry (<override>=<value> outside lo..hi
# ignored)' | 'worst case: maximum of <override>', Counted), PerAdapterSeconds, PerRunSeconds, NeedSeconds,
# ReservePercent, ReserveOrigin, DerivedSeconds.
function Get-AvbTestDerivedBudget {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$RunnerKey, [Parameter(Mandatory)][string]$Suite,
          [int]$AdapterCount = -1, [System.Collections.IDictionary]$Environment, [switch]$WorstCase, [string]$RepoRoot, [System.Collections.IDictionary]$Files, [string[]]$Closure)
    if (-not $WorstCase -and $null -eq $Environment) { throw 'Get-AvbTestDerivedBudget: give -Environment (the test''s environment) or -WorstCase' }
    if (-not $RepoRoot -and $null -eq $Files -and $null -eq $Closure) { throw 'Get-AvbTestDerivedBudget: give -RepoRoot or -Files (the compiled closure of the sources decides which test parameters count), or -Closure (Get-AvbTestProgramClosure of the program)' }
    $prog = $null; $inv = $null
    foreach ($p in @($Registry.programs)) { if ($null -eq $p -or $null -eq $p.PSObject.Properties['invocations']) { continue }
        foreach ($v in @($p.invocations)) { if ($null -ne $v -and [string]$v.runnerKey -ceq $RunnerKey) { $prog = $p; $inv = $v } } }
    if ($null -eq $inv) { throw "Get-AvbTestDerivedBudget: no invocation '$RunnerKey' in the test registry" }
    $suiteRec = @($Registry.suites | Where-Object { $null -ne $_ -and [string]$_.id -eq $Suite })
    if ($suiteRec.Count -ne 1) { throw "Get-AvbTestDerivedBudget: suite '$Suite' is not declared exactly once in the test registry" }
    # the compiled closure of the program's build targets: their sources and every file they #include (Get-AvbTestSourceClosure)
    $srcs = if ($null -ne $Closure) { $Closure } else { [string[]](Get-AvbTestProgramClosure -Program $prog -RepoRoot $RepoRoot -Files $Files) }   # never @(): the function returns its array as one object (unary comma)
    $recs = @(foreach ($p in @($Registry.programs)) {
        if ($null -eq $p -or [string]$p.kind -cne 'source' -or [string]$p.role -cne 'program-source' -or $null -eq $p.PSObject.Properties['testParameters']) { continue }
        $pp = ([string]$p.path).Replace('\', '/'); foreach ($s in $srcs) { if ($pp -ieq $s) { $p; break } } })
    # a script program's own test parameters (#486 Increment 8, G0b): its record is the file's record
    if ([string]$prog.kind -ceq 'script' -and $null -ne $prog.PSObject.Properties['testParameters']) { $recs = @($recs) + @($prog) }
    # adapters (the authored per-adapter budget's rule)
    $pa = $null; if ($null -ne $inv.PSObject.Properties['executionPolicy'] -and $null -ne $inv.executionPolicy -and $null -ne $inv.executionPolicy.PSObject.Properties['perAdapterTimeout']) { $pa = $inv.executionPolicy.perAdapterTimeout }
    $maxA = if ($null -ne $pa -and $null -ne $pa.PSObject.Properties['MaxAdapters']) { [int]$pa.MaxAdapters } else { $null }
    if ($AdapterCount -lt 0) { if ($null -ne $maxA) { $nA = $maxA; $aOrigin = "not observed: MaxAdapters $maxA" } else { $nA = 1; $aOrigin = 'not observed: 1' } }
    else { $nA = [Math]::Max(1, $AdapterCount); $aOrigin = "enumerated $AdapterCount"; if ($null -ne $maxA -and $nA -gt $maxA) { $nA = $maxA; $aOrigin = "enumerated $AdapterCount, at most MaxAdapters $maxA" } }
    $rows = New-Object System.Collections.Generic.List[object]
    $perAdapterMs = [decimal]0; $perRunMs = [decimal]0; $counted = $false
    foreach ($rec in $recs) {
        $src = $(if ($null -ne $rec.PSObject.Properties['path']) { [string]$rec.path } else { [string]$rec.script }).Replace('\', '/'); $tps = @($rec.testParameters | Where-Object { $null -ne $_ })
        $val = @{}; $org = @{}; $sel = @{}
        foreach ($tp in $tps) {
            $nm = [string]$tp.name; $v = [long]$tp.value; $o = 'registry'; $isCount = [string]$tp.unit -ceq 'count'
            $ov = if ($null -ne $tp.PSObject.Properties['override']) { [string]$tp.override } else { $null }
            $lo = if ($null -ne $tp.PSObject.Properties['minimum']) { [long]$tp.minimum } else { $null }
            $hi = if ($null -ne $tp.PSObject.Properties['maximum']) { [long]$tp.maximum } else { $null }
            if ($ov -and $WorstCase) { if ($isCount -and $null -ne $hi) { $v = $hi; $o = "worst case: maximum of $ov" } }
            elseif ($ov) {
                if (-not $ov.StartsWith('env:')) { throw "Get-AvbTestDerivedBudget: override '$ov' of test parameter '$nm' ($src) is no environment variable; an executor cannot resolve it" }
                $en = $ov.Substring(4); $has = $Environment.Contains($en); $ev = if ($has) { [string]$Environment[$en] } else { '' }
                if ($isCount) {
                    if ($has) {
                        $iv = if ($ev -match '^\s*([+-]?\d{1,18})') { [long]$Matches[1] } else { [long]0 }   # C atoi: the integer prefix, 0 without one
                        if (($null -eq $lo -or $iv -ge $lo) -and ($null -eq $hi -or $iv -le $hi)) { $v = $iv; $o = $ov }
                        else { $o = "registry ($ov=$ev outside $(if ($null -ne $lo) { $lo })..$(if ($null -ne $hi) { $hi }) ignored)" }
                    }
                } else { $sel[$nm] = [bool]$ev; if ($ev) { $o = $ov } }
            }
            $val[$nm] = $v; $org[$nm] = $o
        }
        # durations: groups keep the selected (environment) or the longest (worst case) alternative
        $groups = [ordered]@{}; $cnt = @{}
        foreach ($tp in $tps) {
            $nm = [string]$tp.name; $cnt[$nm] = $false
            if ($null -eq $tp.PSObject.Properties['budget'] -or $null -eq $tp.budget -or [string]$tp.unit -ceq 'count') { continue }
            $b = $tp.budget; $ms = [decimal]$val[$nm]; if ([string]$tp.unit -ceq 's') { $ms *= 1000 }
            if ($null -ne $b.PSObject.Properties['times']) { $ms *= [long]$b.times }
            if ($null -ne $b.PSObject.Properties['invocations']) {   # never .Properties[$RunnerKey]: that lookup ignores case
                $ic = $null; foreach ($ip in $b.invocations.PSObject.Properties) { if ([string]$ip.Name -ceq $RunnerKey) { $ic = [long]$ip.Value } }
                if ($null -eq $ic -or $ic -eq 0) { continue }   # 0: the invocation does not run this wait
                $ms *= $ic
            }
            if ($null -ne $b.PSObject.Properties['repeat']) { $ms *= [long]$val[[string]$b.repeat] }
            $scope = [string]$b.scope; $g = if ($null -ne $b.PSObject.Properties['group']) { [string]$b.group } else { '' }
            if (-not $g) { $cnt[$nm] = $true; if ($scope -ceq 'adapter') { $perAdapterMs += $ms } else { $perRunMs += $ms }; continue }
            $gk = "$scope|$g"; if (-not $groups.Contains($gk)) { $groups[$gk] = New-Object System.Collections.Generic.List[object] }
            $groups[$gk].Add(@{ Name = $nm; Ms = $ms; Override = ($null -ne $tp.PSObject.Properties['override']) })
        }
        foreach ($gk in $groups.Keys) {
            $mem = $groups[$gk]
            $cand = if ($WorstCase) { $mem.ToArray() } else {   # never @($mem): Windows PowerShell 5.1 throws ArgumentTypesDoNotMatch on @() of a List taken from an ordered dictionary
                 $on = @($mem | Where-Object { $_.Override -and $sel[$_.Name] }); if ($on.Count) { $on } else { @($mem | Where-Object { -not $_.Override }) } }
            $best = $null; foreach ($m in $cand) { if ($null -eq $best -or $m.Ms -gt $best.Ms) { $best = $m } }
            if ($null -eq $best) { continue }
            $cnt[$best.Name] = $true
            if ($gk.StartsWith('adapter|')) { $perAdapterMs += $best.Ms } else { $perRunMs += $best.Ms }
        }
        foreach ($tp in $tps) { $nm = [string]$tp.name; if ($cnt[$nm]) { $counted = $true }
            $rows.Add([pscustomobject]@{ Source = $src; Name = $nm; Value = $val[$nm]; Unit = [string]$tp.unit; Origin = $org[$nm]; Counted = $cnt[$nm] }) }
    }
    $needMs = $nA * $perAdapterMs + $perRunMs
    $rp = $null; $rOrigin = $null; $derived = $null
    if ($counted) {
        if ($null -eq $suiteRec[0].PSObject.Properties['budgetReservePercent']) { throw "Get-AvbTestDerivedBudget: suite '$Suite' declares no budgetReservePercent; the derived budget of '$RunnerKey' needs one (#486 Increment 7)" }
        $rp = [int]$suiteRec[0].budgetReservePercent; $rOrigin = "suites[$([string]$suiteRec[0].id)].budgetReservePercent"
        $derived = [int][Math]::Ceiling($needMs * (100 + $rp) / [decimal]100000)
    }
    return [pscustomobject]@{ RunnerKey = $RunnerKey; Suite = [string]$suiteRec[0].id; Sources = [string[]]@($recs | ForEach-Object { $(if ($null -ne $_.PSObject.Properties['path']) { [string]$_.path } else { [string]$_.script }).Replace('\', '/') })
        AdapterCount = $nA; AdapterOrigin = $aOrigin; Parameters = $rows.ToArray()
        PerAdapterSeconds = $perAdapterMs / 1000; PerRunSeconds = $perRunMs / 1000; NeedSeconds = $needMs / 1000
        ReservePercent = $rp; ReserveOrigin = $rOrigin; DerivedSeconds = $derived }
}

# One invocation of a VALID parsed model by its exact runnerKey (ordinal; a membership spelling is no key here), or $null.
# Pure query of registry data (#486, Q 2026-12-10: a local entry point that names an invocation without a suite membership
# starts it from this validated record).
#   RunnerKey; Kind (executable | script); Program (program id); Script (repository-relative script path, scripts only);
#   Arguments (string[], exactly as registered); SafetyClass ($null when none); Suites (string[], its membership suite ids)
function Get-AvbTestInvocation {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][string]$RunnerKey)
    foreach ($p in @($Registry.programs)) {
        foreach ($v in @($p.invocations)) {
            if ($null -eq $v -or [string]$v.runnerKey -cne $RunnerKey) { continue }
            return [pscustomobject]@{ RunnerKey = [string]$v.runnerKey; Kind = [string]$p.kind; Program = [string]$p.id
                Script = $(if ([string]$p.kind -ceq 'script') { [string]$p.script } else { $null })
                Arguments = [string[]]@(foreach ($a in @($v.arguments)) { if ($null -ne $a) { ,$a } })
                SafetyClass = $(if ($null -ne $v.executionPolicy -and $null -ne $v.executionPolicy.safetyClass) { [string]$v.executionPolicy.safetyClass } else { $null })
                Suites = [string[]]@(foreach ($s in @($v.suiteMemberships)) { if ($null -ne $s) { [string]$s.suiteId } }) }
        }
    }
    return $null
}

# One execution-policy table of a VALID parsed model, keyed by the invocation's runnerKey, in registry order (#486, ADR
# #552; #132: an executor keeps no per-test table of its own).  Pure query of registry data: no test name of its own.
#   SafetyClass         hashtable    runnerKey -> executionPolicy.safetyClass          (invocations that declare one)
#   FixedTimeout        ordered map  runnerKey -> executionPolicy.fixedTimeoutSeconds  (int)
#   PerAdapterTimeout   ordered map  runnerKey -> ordered map of executionPolicy.perAdapterTimeout (Seconds, and
#                                    PerOtherAdapterSeconds / MaxAdapters when declared; int values)
function Get-AvbTestPolicyTable {
    param([Parameter(Mandatory)]$Registry, [Parameter(Mandatory)][ValidateSet('SafetyClass', 'FixedTimeout', 'PerAdapterTimeout')][string]$Table)
    $t = if ($Table -ceq 'SafetyClass') { @{} } else { [ordered]@{} }
    foreach ($p in @($Registry.programs)) {
        foreach ($v in @($p.invocations)) {
            if ($null -eq $v -or $null -eq $v.executionPolicy) { continue }
            $pol = $v.executionPolicy
            switch ($Table) {
                'SafetyClass'  { if ($null -ne $pol.safetyClass) { $t[[string]$v.runnerKey] = [string]$pol.safetyClass } }
                'FixedTimeout' { if ($null -ne $pol.fixedTimeoutSeconds) { $t[[string]$v.runnerKey] = [int]$pol.fixedTimeoutSeconds } }
                'PerAdapterTimeout' {
                    if ($null -ne $pol.perAdapterTimeout) {
                        $m = [ordered]@{}; foreach ($q in @($pol.perAdapterTimeout.PSObject.Properties)) { $m[[string]$q.Name] = [int]$q.Value }
                        $t[[string]$v.runnerKey] = $m
                    }
                }
            }
        }
    }
    return $t
}

# ---------------------------------------------------------------------------------------------------------------------
# Registry authoring/editor contract (#486 addendum 7447283608: "Registry maintenance SHALL use the same shared
# implementation for read, validate, and controlled update operations.  The update operation SHALL contain no test names,
# suite memberships, parameters, classifications, or issue mappings of its own.  Updates SHALL target a canonical
# program/invocation record, preserve every unrelated value and ordering, validate all cross-references and required
# metadata, serialize deterministically, write atomically, and re-read/validate the resulting file before reporting
# success.  Invalid updates SHALL fail without replacing the prior valid file.")
# ---------------------------------------------------------------------------------------------------------------------

# Deterministic serialization of a registry model: the canonical form of tests/Registry.json - two-space indentation, one
# member or element per line, ": " between name and value, empty arrays and objects as [] and {}, other characters as they
# are (UTF-8) except \" \\ and control characters (\b \f \n \r \t, else \u00xx), integers only, a final line break.  Members keep their order.  -NewLine is the line break of the file (the working copy's CRLF or LF).
function ConvertTo-AvbTestRegistryJson {
    param([Parameter(Mandatory)]$Model, [string]$NewLine = "`n")
    $sb = New-Object System.Text.StringBuilder (524288)
    Write-AvbTestRegistryJsonValue -Sb $sb -Value $Model -Indent '' -NewLine $NewLine
    [void]$sb.Append($NewLine)
    return $sb.ToString()
}

function Write-AvbTestRegistryJsonValue {
    # Iterative (an explicit stack, one PowerShell call per document): a call per node would cost seconds on the registry.
    param([System.Text.StringBuilder]$Sb, $Value, [string]$Indent, [string]$NewLine)
    $needsEscape = [regex]'[\x00-\x1f"\\]'
    $stack = New-Object System.Collections.Generic.List[object]
    $pending = $Value; $pendingIndent = $Indent; $havePending = $true
    while ($true) {
        if ($havePending) {
            $v = $pending; $ind = $pendingIndent; $havePending = $false
            if ($null -eq $v) { [void]$Sb.Append('null') }
            elseif ($v -is [bool]) { [void]$Sb.Append($(if ($v) { 'true' } else { 'false' })) }
            elseif ($v -is [int] -or $v -is [long] -or $v -is [int16] -or $v -is [byte] -or $v -is [uint32] -or $v -is [uint64]) { [void]$Sb.Append(([long]$v).ToString([System.Globalization.CultureInfo]::InvariantCulture)) }
            elseif ($v -is [double] -or $v -is [decimal] -or $v -is [single]) { throw "ConvertTo-AvbTestRegistryJson: '$v' is no integer; the registry format holds integers only" }
            elseif ($v -is [string] -or $v -is [char]) {
                $str = [string]$v
                if (-not $needsEscape.IsMatch($str)) { [void]$Sb.Append('"').Append($str).Append('"') }
                else {
                    [void]$Sb.Append('"')
                    foreach ($c in $str.ToCharArray()) {
                        $n = [int]$c
                        switch ($n) {
                            34 { [void]$Sb.Append('\"') } 92 { [void]$Sb.Append('\\') } 8 { [void]$Sb.Append('\b') } 12 { [void]$Sb.Append('\f') }
                            10 { [void]$Sb.Append('\n') } 13 { [void]$Sb.Append('\r') } 9 { [void]$Sb.Append('\t') }
                            default { if ($n -lt 32) { [void]$Sb.Append('\u' + $n.ToString('x4')) } else { [void]$Sb.Append($c) } }
                        }
                    }
                    [void]$Sb.Append('"')
                }
            }
            elseif ($v -is [System.Collections.IDictionary] -or $v -is [System.Management.Automation.PSCustomObject]) {
                $names = New-Object System.Collections.Generic.List[string]; $vals = New-Object System.Collections.Generic.List[object]   # never @(): one member would unroll
                if ($v -is [System.Collections.IDictionary]) { foreach ($k in $v.Keys) { $names.Add([string]$k); $vals.Add($v[$k]) } }
                else { foreach ($p in $v.PSObject.Properties) { $names.Add($p.Name); $vals.Add($p.Value) } }
                if (-not $names.Count) { [void]$Sb.Append('{}') } else { [void]$Sb.Append('{'); $stack.Add(@{ Obj = $true; Names = $names; Vals = $vals; I = 0; Ind = $ind }) }
            }
            elseif ($v -is [System.Collections.IEnumerable]) {
                $items = New-Object System.Collections.Generic.List[object]; foreach ($x in $v) { $items.Add($x) }
                if (-not $items.Count) { [void]$Sb.Append('[]') } else { [void]$Sb.Append('['); $stack.Add(@{ Obj = $false; Vals = $items; I = 0; Ind = $ind }) }
            }
            else { throw "ConvertTo-AvbTestRegistryJson: a value of type $($v.GetType().FullName) has no registry form" }
        }
        if ($stack.Count -eq 0) { break }
        $f = $stack[$stack.Count - 1]
        if ($f.I -lt $f.Vals.Count) {
            if ($f.I -gt 0) { [void]$Sb.Append(',') }
            $inner = $f.Ind + '  '
            [void]$Sb.Append($NewLine).Append($inner)
            if ($f.Obj) {
                $key = $f.Names[$f.I]
                if ($needsEscape.IsMatch($key)) { $ksb = New-Object System.Text.StringBuilder; Write-AvbTestRegistryJsonValue -Sb $ksb -Value $key -Indent '' -NewLine $NewLine; [void]$Sb.Append($ksb.ToString()) }
                else { [void]$Sb.Append('"').Append($key).Append('"') }
                [void]$Sb.Append(': ')
            }
            $pending = $f.Vals[$f.I]; $pendingIndent = $inner; $havePending = $true; $f.I++
        } else {
            [void]$Sb.Append($NewLine).Append($f.Ind).Append($(if ($f.Obj) { '}' } else { ']' }))
            $stack.RemoveAt($stack.Count - 1)
        }
    }
}

# One controlled update of the registry file.  The target is one canonical record: -ProgramId (a program record, by its
# id, ordinal) and optionally -RunnerKey (one invocation of that program).  -Update receives that record only and changes
# it in place: no other record is reachable from it, so every unrelated value and the order of all records are preserved
# by construction (and checked: the same record objects, in the same order).  -NewProgram adds one program record instead
# (the target), after the program -AfterProgramId or at the end.  -AdapterTypes sets the root section adapterTypes as a
# whole (DES-C-TEST-011 section 9.2); no program or suite is reachable from it.  The update carries no registration data of its own:
# every value comes from the caller.  Sequence: read and validate the current file (an invalid file is never edited);
# apply; validate the whole model with the reader's validator (cross-references, required metadata); serialize
# deterministically (ConvertTo-AvbTestRegistryJson, the file's own line break); write a temporary file beside it, re-read
# and validate it and compare its bytes; replace the file atomically ([System.IO.File]::Replace); re-read and validate the
# result.  Any failure throws with the findings and leaves the prior file unchanged.  An update that changes nothing
# writes nothing.  Returns Path, Target, Changed.
function Update-AvbTestRegistry {
    param([string]$Path = (Get-AvbTestRegistryPath), [string]$ProgramId, [string]$RunnerKey, [scriptblock]$Update, $NewProgram, [string]$AfterProgramId, $AdapterTypes)
    $fail = { param([string]$Why) throw "Update-AvbTestRegistry: $Why (the registry file $Path is unchanged)" }
    $flat = { param($Problems) @(foreach ($k in @($Problems.Keys)) { foreach ($m in @($Problems[$k])) { "${k}: $m" } }) }
    if ([int]($null -ne $NewProgram) + [int][bool]$ProgramId + [int]($null -ne $AdapterTypes) -ne 1) { & $fail 'give exactly one target: -ProgramId (with -Update), -NewProgram or -AdapterTypes' }
    if ($ProgramId -and $null -eq $Update) { & $fail '-ProgramId needs -Update' }
    $before = Read-AvbTestRegistry -Path $Path
    $bp = @(& $flat $before.Problems)
    if ($bp.Count) { & $fail "the current file is invalid and is not edited: $($bp -join ' | ')" }
    $oldText = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $nl = if ($oldText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $model = $before.Registry
    $programs = @($model.programs); $suitesRef = $model.suites
    if ($null -ne $AdapterTypes) {
        $target = 'adapterTypes'; $expect = $programs
        if ($null -ne $model.PSObject.Properties['adapterTypes']) { $model.adapterTypes = $AdapterTypes }
        else { $model | Add-Member -NotePropertyName adapterTypes -NotePropertyValue $AdapterTypes }
    } elseif ($null -ne $NewProgram) {
        $np = if ($NewProgram -is [System.Collections.IDictionary]) { [pscustomobject]$NewProgram } else { $NewProgram }
        $tid = [string]$np.id; $target = "program '$tid' (new)"
        if (@($programs | Where-Object { [string]$_.id -ceq $tid }).Count) { & $fail "program '$tid' exists already" }
        $pos = $programs.Count
        if ($AfterProgramId) { $ai = -1; for ($i = 0; $i -lt $programs.Count; $i++) { if ([string]$programs[$i].id -ceq $AfterProgramId) { $ai = $i } }; if ($ai -lt 0) { & $fail "no program '$AfterProgramId' to insert after" }; $pos = $ai + 1 }
        $list = New-Object System.Collections.Generic.List[object]; foreach ($p in $programs) { $list.Add($p) }; $list.Insert($pos, $np)
        $model.programs = $list.ToArray(); $expect = $list.ToArray()
    } else {
        $tIdx = -1; for ($i = 0; $i -lt $programs.Count; $i++) { if ([string]$programs[$i].id -ceq $ProgramId) { if ($tIdx -ge 0) { & $fail "program id '$ProgramId' is not unique" }; $tIdx = $i } }
        if ($tIdx -lt 0) { & $fail "no program '$ProgramId'" }
        $rec = $programs[$tIdx]; $target = "program '$ProgramId'"
        if ($RunnerKey) {
            $iv = @(@($rec.invocations) | Where-Object { $null -ne $_ -and [string]$_.runnerKey -ceq $RunnerKey })
            if ($iv.Count -ne 1) { & $fail "program '$ProgramId' has no single invocation '$RunnerKey'" }
            $invBefore = @($rec.invocations); $rec = $iv[0]; $target = "invocation '$RunnerKey' of program '$ProgramId'"
        }
        & $Update $rec
        $expect = $programs
        if ($RunnerKey) {
            $invAfter = @($programs[$tIdx].invocations)
            if ($invAfter.Count -ne $invBefore.Count) { & $fail "the update changed the invocation list of program '$ProgramId'" }
            for ($i = 0; $i -lt $invAfter.Count; $i++) { if (-not [object]::ReferenceEquals($invAfter[$i], $invBefore[$i])) { & $fail "the update replaced an invocation of program '$ProgramId'" } }
        }
    }
    # the same record objects in the same order, the same suites: nothing outside the target was replaced or moved
    $after = @($model.programs)
    if ($after.Count -ne $expect.Count) { & $fail "the update changed the number of program records" }
    for ($i = 0; $i -lt $after.Count; $i++) { if (-not [object]::ReferenceEquals($after[$i], $expect[$i])) { & $fail "the update replaced or moved a record outside its target ($target)" } }
    if (-not [object]::ReferenceEquals($model.suites, $suitesRef)) { & $fail "the update replaced the suites ($target)" }
    # validation of the whole model with the reader's own validator, on exactly what the file will hold (the serialized
    # text parsed again, as every reader sees it)
    $newText = ConvertTo-AvbTestRegistryJson -Model $model -NewLine $nl
    $val = Test-AvbTestRegistry ($newText | ConvertFrom-Json)
    $vp = @(foreach ($k in @($val.Keys)) { foreach ($m in @($val[$k])) { "${k}: $m" } })
    if ($vp.Count) { & $fail "the updated registry is invalid: $($vp -join ' | ')" }
    if ($newText -ceq $oldText) { return [pscustomobject]@{ Path = $Path; Target = $target; Changed = $false } }
    $tmp = "$Path.tmp-$([guid]::NewGuid().ToString('N'))"
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    try {
        [System.IO.File]::WriteAllText($tmp, $newText, $utf8)
        $chk = Read-AvbTestRegistry -Path $tmp; $cp = @(& $flat $chk.Problems)
        if ($cp.Count) { & $fail "the written file does not validate: $($cp -join ' | ')" }
        if ([System.IO.File]::ReadAllText($tmp, [System.Text.Encoding]::UTF8) -cne $newText) { & $fail 'the written file does not read back to what was written' }
        [System.IO.File]::Replace($tmp, $Path, [NullString]::Value)   # no backup file; $null would be passed as '' (invalid path)
    } finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
    $final = Read-AvbTestRegistry -Path $Path; $fp = @(& $flat $final.Problems)
    if ($fp.Count -or [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) -cne $newText) { throw "Update-AvbTestRegistry: $Path does not re-read and validate after the replacement: $($fp -join ' | ')" }
    return [pscustomobject]@{ Path = $Path; Target = $target; Changed = $true }
}
