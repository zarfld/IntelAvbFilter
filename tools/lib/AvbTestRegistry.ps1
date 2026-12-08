# AvbTestRegistry.ps1 - the shared reader of the canonical test registry tests/Registry.json.
# Implements: #486 (REQ-F-TEST-REGISTRY-001), reader contract of #486 comment 7447283608.
# Architecture: #552 (ADR-TEST-REGISTRY-001: one shared reader for every registry consumer), #132.
#
# Dot-source this file.  It defines functions only (no script-level variables), so it can be loaded into any consumer.
#
#   Get-AvbTestRegistryPath          the canonical registry file of this checkout (tests/Registry.json)
#   Read-AvbTestRegistry [-Path]     loads, parses and validates one registry file
#   Test-AvbTestRegistry $Registry   validates one parsed registry model (for example a fixture mutated in memory)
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
    $validation = Test-AvbTestRegistry $model
    foreach ($id in $validation.Keys) { foreach ($m in $validation[$id]) { $problems[$id].Add($m) } }
    return $result
}

# Validates one parsed registry model.  Returns an ordered map: registry-schema, registry-identities -> finding lists.
function Test-AvbTestRegistry($Registry) {
    $res = [ordered]@{ 'registry-schema' = (New-Object System.Collections.Generic.List[string]); 'registry-identities' = (New-Object System.Collections.Generic.List[string]) }
    $schema = @{
        root = @('schemaVersion', 'suites', 'programs'); suite = @('id', 'defaultTimeoutSeconds', 'derivedFrom')
        executable = @('id', 'kind', 'artifact', 'build', 'invocations'); script = @('id', 'kind', 'script', 'invocations')
        artifact = @('id', 'fileName', 'buildTargetId', 'classification'); build = @('targets'); target = @('id', 'properties')
        invocation = @('id', 'runnerKey', 'arguments', 'suiteMemberships', 'executionPolicy', 'informationalMemberships', 'traceability')
        membership = @('suiteId', 'disposition', 'order', 'reason', 'spelling'); policy = @('safetyClass', 'fixedTimeoutSeconds', 'perAdapterTimeout')
        info = @('setId', 'order'); traceability = @('issueRefs')
    }
    $dispositions = @('scheduled', 'coverage-gap', 'attended-only')
    function Get-P($Object, [string]$Name) {
        if ($null -eq $Object -or $Object -isnot [System.Management.Automation.PSCustomObject]) { return $null }
        $p = $Object.PSObject.Properties[$Name]; if ($null -eq $p) { return $null }; return $p.Value
    }
    function Test-Has($Object, [string]$Name) { return ($Object -is [System.Management.Automation.PSCustomObject] -and $null -ne $Object.PSObject.Properties[$Name]) }
    # --- closed schema ---------------------------------------------------------------------------------------------
    function Test-Keys($o, [string]$kind, [string]$where, [string[]]$required) {
        if ($o -isnot [System.Management.Automation.PSCustomObject]) { $res['registry-schema'].Add("${where}: not an object"); return }
        foreach ($n in $o.PSObject.Properties.Name) { if ($schema[$kind] -cnotcontains $n) { $res['registry-schema'].Add("${where}: property '$n' not allowed in a $kind record") } }
        foreach ($n in $required) { if (-not (Test-Has $o $n)) { $res['registry-schema'].Add("${where}: required property '$n' missing") } }
    }
    Test-Keys $Registry 'root' 'root' @('schemaVersion', 'suites', 'programs')
    if ((Get-P $Registry 'schemaVersion') -ne 1) { $res['registry-schema'].Add("root: schemaVersion must be 1") }
    $suites = @(Get-P $Registry 'suites' | Where-Object { $null -ne $_ }); $programs = @(Get-P $Registry 'programs' | Where-Object { $null -ne $_ })
    foreach ($s in $suites) { Test-Keys $s 'suite' "suite '$(Get-P $s 'id')'" @('id', 'defaultTimeoutSeconds') }
    $invs = @()
    foreach ($p in $programs) {
        $pid_ = [string](Get-P $p 'id'); $kind = [string](Get-P $p 'kind')
        if ($kind -notin @('executable', 'script')) { $res['registry-schema'].Add("program '$pid_': kind '$kind' is neither executable nor script"); continue }
        Test-Keys $p $kind "program '$pid_'" $schema[$kind]
        if ($kind -eq 'executable') {
            $art = Get-P $p 'artifact'; if ($null -ne $art) { Test-Keys $art 'artifact' "program '$pid_' artifact" $schema['artifact'] }
            $bld = Get-P $p 'build'; Test-Keys $bld 'build' "program '$pid_' build" @('targets')
            foreach ($t in @(Get-P $bld 'targets')) { Test-Keys $t 'target' "program '$pid_' target" @('id', 'properties') }
        }
        foreach ($v in @(Get-P $p 'invocations')) {
            $w = "invocation '$(Get-P $v 'id')'"
            Test-Keys $v 'invocation' $w $schema['invocation']
            foreach ($m in @(Get-P $v 'suiteMemberships')) { Test-Keys $m 'membership' "$w membership" @('suiteId', 'disposition', 'order') }
            Test-Keys (Get-P $v 'executionPolicy') 'policy' "$w executionPolicy" $schema['policy']
            foreach ($m in @(Get-P $v 'informationalMemberships')) { Test-Keys $m 'info' "$w informational membership" $schema['info'] }
            Test-Keys (Get-P $v 'traceability') 'traceability' "$w traceability" $schema['traceability']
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
            if ($dispositions -cnotcontains $disp) { $res['registry-identities'].Add("${rk}: unknown disposition '$disp' in suite '$sid'") }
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
    return $res
}
