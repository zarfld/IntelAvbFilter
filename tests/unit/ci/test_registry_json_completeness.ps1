# TEST-REGISTRY-JSON-001: canonical JSON registry completeness and compatibility.
# Scope: #486, governed by the test-layer architecture in #132.
# RED-first migration characterization: compare tests/Registry.json with the current
# Build-Tests.ps1 / Run-Tests-CI.ps1 declarations. Once those authored catalogs move
# into JSON, replace source extraction below with a reviewed immutable baseline snapshot;
# do not make the registry its own oracle.
#
# Offline only. This test does not execute build recipes, test executables, or HIL.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
$RegistryPath = Join-Path $RepoRoot 'tests\Registry.json'
$BuildPath = Join-Path $RepoRoot 'tools\build\Build-Tests.ps1'
$CiRunnerPath = Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'
$LocalRunnerPath = Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'

$total = 0
$passed = 0
$failed = 0

function tc_check {
    param([string]$Name, [bool]$Passed, [string]$Reason)
    $script:total++
    if ($Passed) {
        $script:passed++
        Write-Host ("  [PASS] {0}" -f $Name) -ForegroundColor Green
    } else {
        $script:failed++
        Write-Host ("  [FAIL] {0}: {1}" -f $Name, $Reason) -ForegroundColor Red
    }
}

function Get-AstAssignment {
    param([System.Management.Automation.Language.ScriptBlockAst]$Ast, [string]$Name)
    $left = '$' + $Name
    return $Ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq $left
    }, $true) | Select-Object -First 1
}

function Get-AstStrings {
    param($Node)
    if ($null -eq $Node) { return @() }
    return @($Node.FindAll({
        param($child)
        $child -is [System.Management.Automation.Language.StringConstantExpressionAst]
    }, $true) | ForEach-Object { $_.Value })
}

function Get-JsonProperty {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-HashValue {
    param([System.Management.Automation.Language.HashtableAst]$Hash, [string]$Key)
    $pair = $Hash.KeyValuePairs | Where-Object { $_.Item1.Value -eq $Key } | Select-Object -First 1
    if ($null -eq $pair) { return $null }
    $v = $pair.Item2.Find({
        param($child)
        $child -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
        $child -is [System.Management.Automation.Language.ConstantExpressionAst] -or
        $child -is [System.Management.Automation.Language.VariableExpressionAst]
    }, $true)
    if ($null -eq $v) { return $pair.Item2.Extent.Text }
    if ($v -is [System.Management.Automation.Language.VariableExpressionAst]) { return $v.Extent.Text }
    return $v.Value
}

function Get-HashtableBaseline {
    param([System.Management.Automation.Language.ScriptBlockAst]$Ast, [string]$Name)
    $assignment = Get-AstAssignment $Ast $Name
    if ($null -eq $assignment) { return $null }
    $hash = $assignment.Right.Find({
        param($node)
        $node -is [System.Management.Automation.Language.HashtableAst]
    }, $true)
    if ($null -eq $hash) { return $null }
    $result = [ordered]@{}
    foreach ($pair in $hash.KeyValuePairs) {
        $result[[string]$pair.Item1.Value] = Get-HashValue $hash ([string]$pair.Item1.Value)
    }
    return $result
}

Write-Host ''
Write-Host 'TEST-REGISTRY-JSON-001: build, suite, safety and invocation completeness (offline)' -ForegroundColor Cyan

foreach ($path in @($BuildPath, $CiRunnerPath, $LocalRunnerPath)) {
    tc_check ("TEST-REGISTRY-JSON-ENTRYPOINT-" + [IO.Path]::GetFileName($path)) (Test-Path -LiteralPath $path) "required script is missing: $path"
}

if (-not (Test-Path -LiteralPath $RegistryPath)) {
    tc_check 'TEST-REGISTRY-JSON-PRESENT' $false "canonical registry is missing: $RegistryPath"
    Write-Host ("Summary: {0} failed; registry parsing and parity checks not started" -f $script:failed) -ForegroundColor Red
    exit 1
}

try {
    $Registry = Get-Content -LiteralPath $RegistryPath -Raw | ConvertFrom-Json
    $jsonError = ''
} catch {
    $Registry = $null
    $jsonError = $_.Exception.Message
}
tc_check 'TEST-REGISTRY-JSON-PARSE' ($null -ne $Registry) $jsonError
if ($null -eq $Registry) { exit 1 }

tc_check 'TEST-REGISTRY-JSON-SCHEMA-VERSION' ((Get-JsonProperty $Registry 'schemaVersion') -eq 1) 'schemaVersion must be 1'
$suiteTimeoutsProperty = $Registry.PSObject.Properties['suiteTimeoutSeconds']
tc_check 'TEST-REGISTRY-JSON-SUITE-TIMEOUTS' ($null -ne $suiteTimeoutsProperty) 'suite timeout defaults must be represented in the registry'
$collectionsValid = $true
foreach ($property in @('buildTargets', 'artifacts', 'testcases', 'suites', 'nonRunnerArtifacts')) {
    $present = $null -ne $Registry.PSObject.Properties[$property] -and $Registry.$property -is [array]
    tc_check ("TEST-REGISTRY-JSON-COLLECTION-" + $property) $present "required JSON array '$property' is absent or has the wrong type"
    if (-not $present) { $collectionsValid = $false }
}
if (-not $collectionsValid) { exit 1 }

$buildAst = [System.Management.Automation.Language.Parser]::ParseFile($BuildPath, [ref]$null, [ref]$null)
$ciAst = [System.Management.Automation.Language.Parser]::ParseFile($CiRunnerPath, [ref]$null, [ref]$null)

# Build-Tests.ps1 is the RED migration baseline. Compare target identity, output,
# build-system selection and disabled state without running the build.
$buildAssignment = Get-AstAssignment $buildAst 'AllTests'
$buildHashes = @()
if ($buildAssignment) {
    $buildHashes = @($buildAssignment.Right.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.HashtableAst]
    }, $true))
}
$expectedBuilds = @()
foreach ($hash in $buildHashes) {
    $name = [string](Get-HashValue $hash 'Name')
    if (-not $name) { continue }
    $extraSourcePair = $hash.KeyValuePairs | Where-Object { $_.Item1.Value -eq 'ExtraSources' } | Select-Object -First 1
    $extraSources = @()
    if ($extraSourcePair) { $extraSources = @(Get-AstStrings $extraSourcePair.Item2) }
    $expectedBuilds += [pscustomobject]@{
        name = $name
        output = [string](Get-HashValue $hash 'Output')
        buildSystem = [string](Get-HashValue $hash 'Type')
        source = [string](Get-HashValue $hash 'Source')
        makefile = [string](Get-HashValue $hash 'Makefile')
        includes = [string](Get-HashValue $hash 'Includes')
        extraSources = $extraSources
        disabled = ((Get-HashValue $hash 'Disabled') -eq $true -or (Get-HashValue $hash 'Disabled') -eq '$true')
    }
}
$actualBuilds = @(Get-JsonProperty $Registry 'buildTargets')
$buildNames = @($actualBuilds | ForEach-Object { [string](Get-JsonProperty $_ 'name') })
$duplicateBuildNames = @($buildNames | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name)
$missingBuilds = @($expectedBuilds | Where-Object { $buildNames -notcontains $_.name } | ForEach-Object name)
$unexpectedBuilds = @($actualBuilds | Where-Object { @($expectedBuilds.name) -notcontains [string](Get-JsonProperty $_ 'name') } | ForEach-Object { Get-JsonProperty $_ 'name' })
tc_check 'TEST-REGISTRY-JSON-ALL-BUILD-TARGETS' ($missingBuilds.Count -eq 0 -and $unexpectedBuilds.Count -eq 0 -and $duplicateBuildNames.Count -eq 0) ("missing=[$($missingBuilds -join ', ')]; unexpected=[$($unexpectedBuilds -join ', ')]; duplicate=[$($duplicateBuildNames -join ', ')]")

$buildDifferences = @()
foreach ($expected in $expectedBuilds) {
    $actual = @($actualBuilds | Where-Object { [string](Get-JsonProperty $_ 'name') -eq $expected.name }) | Select-Object -First 1
    if ($null -eq $actual) { continue }
    if ([string](Get-JsonProperty $actual 'output') -ne $expected.output) { $buildDifferences += "$($expected.name): output mismatch" }
    if ([string](Get-JsonProperty $actual 'buildSystem') -ne $expected.buildSystem) { $buildDifferences += "$($expected.name): buildSystem mismatch" }
    if ([bool](Get-JsonProperty $actual 'disabled') -ne [bool]$expected.disabled) { $buildDifferences += "$($expected.name): disabled state mismatch" }
    if ([string](Get-JsonProperty $actual 'source') -cne $expected.source) { $buildDifferences += "$($expected.name): source mismatch" }
    if ([string](Get-JsonProperty $actual 'makefile') -cne $expected.makefile) { $buildDifferences += "$($expected.name): makefile mismatch" }
    if ([string](Get-JsonProperty $actual 'includes') -cne $expected.includes) { $buildDifferences += "$($expected.name): includes mismatch" }
    if ((@(Get-JsonProperty $actual 'extraSources' | ForEach-Object { [string]$_ }) -join '|') -cne (@($expected.extraSources) -join '|')) { $buildDifferences += "$($expected.name): extraSources mismatch" }
}
tc_check 'TEST-REGISTRY-JSON-BUILD-IDENTITY-AND-OPTIONS' ($buildDifferences.Count -eq 0) ($buildDifferences -join '; ')

# Preserve the existing suite declarations, exact suite keys, and order, including empty Integration.
$declaredSuites = @(Get-JsonProperty $Registry 'suites')
$declaredSuiteIds = @($declaredSuites | ForEach-Object { [string](Get-JsonProperty $_ 'id') })
$requiredSuiteIds = @('Unit', 'Integration', 'HardwareUnit', 'HardwareIntegration')
$missingSuiteIds = @($requiredSuiteIds | Where-Object { $declaredSuiteIds -notcontains $_ })
$duplicateSuiteIds = @($declaredSuiteIds | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name)
tc_check 'TEST-REGISTRY-JSON-EXISTING-SUITE-DECLARATIONS' ($missingSuiteIds.Count -eq 0 -and $duplicateSuiteIds.Count -eq 0) ("missing=[$($missingSuiteIds -join ', ')]; duplicate=[$($duplicateSuiteIds -join ', ')]")

$suiteVariables = [ordered]@{
    Unit = 'UnitTests'
    Integration = 'IntegrationTests'
    HardwareUnit = 'HardwareUnitTests'
    HardwareIntegration = 'HardwareIntegrationTests'
}
$expectedEntriesBySuite = [ordered]@{}
foreach ($suite in $suiteVariables.Keys) {
    $assignment = Get-AstAssignment $ciAst $suiteVariables[$suite]
    $expectedEntriesBySuite[$suite] = @(Get-AstStrings $assignment.Right)
}
$actualCases = @(Get-JsonProperty $Registry 'testcases')
$caseIds = @($actualCases | ForEach-Object { [string](Get-JsonProperty $_ 'id') })
$duplicateCaseIds = @($caseIds | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name)
tc_check 'TEST-REGISTRY-JSON-UNIQUE-TESTCASE-IDS' ($duplicateCaseIds.Count -eq 0 -and @($caseIds | Where-Object { -not $_ }).Count -eq 0) ("duplicate or empty testcase IDs: $($duplicateCaseIds -join ', ')")

$suiteDifferences = @()
foreach ($suite in $suiteVariables.Keys) {
    $expected = @($expectedEntriesBySuite[$suite])
    $members = @($actualCases | Where-Object {
        @(Get-JsonProperty $_ 'suiteMemberships' | ForEach-Object { [string](Get-JsonProperty $_ 'suiteId') }) -contains $suite
    } | Sort-Object { [int](@(Get-JsonProperty $_ 'suiteMemberships' | Where-Object { [string](Get-JsonProperty $_ 'suiteId') -eq $suite } | Select-Object -First 1 | ForEach-Object { Get-JsonProperty $_ 'order' })) })
    $actual = @($members | ForEach-Object { [string](Get-JsonProperty $_ 'runnerKey') })
    if (($actual -join [Environment]::NewLine) -cne ($expected -join [Environment]::NewLine)) {
        $suiteDifferences += "$suite expected [$($expected -join ' | ')] got [$($actual -join ' | ')]"
    }
}
tc_check 'TEST-REGISTRY-JSON-EXISTING-SUITE-PARITY' ($suiteDifferences.Count -eq 0) ($suiteDifferences -join '; ')

# A flattened runner key is retained only as a parity key. The JSON arguments
# remain a token array and must reproduce the registered argument tail exactly.
$argumentDifferences = @()
foreach ($entry in @($expectedEntriesBySuite.Values | ForEach-Object { $_ })) {
    $tokens = $entry -split '\s+', 2
    $entryName = $tokens[0]
    $expectedArgs = @()
    if ($tokens.Count -gt 1) { $expectedArgs = @($tokens[1] -split '\s+') }
    $cases = @($actualCases | Where-Object { [string](Get-JsonProperty $_ 'runnerKey') -ceq $entry })
    if ($cases.Count -ne 1) {
        $argumentDifferences += "${entry}: expected one canonical testcase, found $($cases.Count)"
        continue
    }
    $actualArgs = @(Get-JsonProperty $cases[0] 'arguments' | ForEach-Object { [string]$_ })
    if (($actualArgs -join '|') -cne ($expectedArgs -join '|')) {
        $argumentDifferences += "${entry}: arguments [$($actualArgs -join '|')] != [$($expectedArgs -join '|')]"
    }
}
tc_check 'TEST-REGISTRY-JSON-ARGUMENT-BOUNDARIES' ($argumentDifferences.Count -eq 0) ($argumentDifferences -join '; ')


# Preserve suite timeout defaults and both per-entry timeout mechanisms.
$timeoutDifferences = @()
$expectedSuiteTimeouts = [ordered]@{
    Unit = 60
    Integration = 120
    All = 120
    HardwareUnit = 300
    HardwareIntegration = 600
}
$suiteTimeoutMap = if ($suiteTimeoutsProperty) { $suiteTimeoutsProperty.Value } else { $null }
foreach ($suite in $expectedSuiteTimeouts.Keys) {
    $actual = if ($suiteTimeoutMap) { $suiteTimeoutMap.PSObject.Properties[$suite] } else { $null }
    if ($null -eq $actual -or [int]$actual.Value -ne [int]$expectedSuiteTimeouts[$suite]) {
        $timeoutDifferences += "$suite suite timeout mismatch"
    }
}
$fixedTimeouts = Get-HashtableBaseline $ciAst 'HilTestTimeoutSeconds'
foreach ($key in $fixedTimeouts.Keys) {
    $case = @($actualCases | Where-Object { [string](Get-JsonProperty $_ 'runnerKey') -ceq [string]$key }) | Select-Object -First 1
    if ($null -eq $case) {
        $timeoutDifferences += "${key}: fixed-timeout testcase missing"
    } elseif ($null -eq (Get-JsonProperty (Get-JsonProperty $case 'timeout') 'fixedSeconds') -or
        [int](Get-JsonProperty (Get-JsonProperty $case 'timeout') 'fixedSeconds') -ne [int]$fixedTimeouts[$key]) {
        $timeoutDifferences += "${key}: fixed timeout mismatch"
    }
}
$perAdapterAssignment = Get-AstAssignment $ciAst 'HilTestTimeoutPerAdapter'
$perAdapterHash = if ($perAdapterAssignment) {
    $perAdapterAssignment.Right.Find({ param($node) $node -is [System.Management.Automation.Language.HashtableAst] }, $true)
} else { $null }
if ($null -eq $perAdapterHash) {
    $timeoutDifferences += 'could not read $HilTestTimeoutPerAdapter'
} else {
    foreach ($pair in $perAdapterHash.KeyValuePairs) {
        $key = [string]$pair.Item1.Value
        $budget = $pair.Item2.Find({ param($node) $node -is [System.Management.Automation.Language.HashtableAst] }, $true)
        $case = @($actualCases | Where-Object { [string](Get-JsonProperty $_ 'runnerKey') -ceq $key }) | Select-Object -First 1
        if ($null -eq $budget -or $null -eq $case) {
            $timeoutDifferences += "${key}: per-adapter timeout testcase or budget missing"
            continue
        }
        $timeout = Get-JsonProperty $case 'timeout'
        $perAdapter = Get-JsonProperty $timeout 'perAdapter'
        foreach ($field in @('Seconds', 'PerOtherAdapterSeconds', 'MaxAdapters')) {
            $expectedValue = Get-HashValue $budget $field
            if ($null -eq $expectedValue) { continue }
            $jsonField = switch ($field) {
                'Seconds' { 'seconds' }
                'PerOtherAdapterSeconds' { 'perOtherAdapterSeconds' }
                'MaxAdapters' { 'maxAdapters' }
            }
            $actualValue = Get-JsonProperty $perAdapter $jsonField
            if ($null -eq $actualValue -or [int]$actualValue -ne [int]$expectedValue) {
                $timeoutDifferences += "${key}: perAdapter.$jsonField mismatch"
            }
        }
    }
}
tc_check 'TEST-REGISTRY-JSON-TIMEOUT-PARITY' ($timeoutDifferences.Count -eq 0) ($timeoutDifferences -join '; ')


# Coverage gaps and attended-only entries are required metadata, not suite passes.
$coverageDifferences = @()
$coverageVariables = [ordered]@{
    HardwareUnit = 'HardwareUnitCoverageGaps'
    HardwareIntegration = 'HardwareIntegrationCoverageGaps'
}
$attendedVariables = [ordered]@{
    HardwareIntegration = 'HardwareIntegrationAttendedOnly'
}
foreach ($suite in $requiredSuiteIds) {
    $suiteRecord = @($declaredSuites | Where-Object { [string](Get-JsonProperty $_ 'id') -eq $suite }) | Select-Object -First 1
    if ($null -eq $suiteRecord) { continue }
    foreach ($kind in @('coverageGaps', 'attendedOnly')) {
        $variableMap = if ($kind -eq 'coverageGaps') { $coverageVariables } else { $attendedVariables }
        $baselineName = $variableMap[$suite]
        $baseline = if ($baselineName) { Get-HashtableBaseline $ciAst $baselineName } else { [ordered]@{} }
        if ($null -eq $baseline) {
            $coverageDifferences += ('{0}: could not read {1}' -f $suite, $baselineName)
            continue
        }
        $actualRows = @(Get-JsonProperty $suiteRecord $kind)
        $actualKeys = @($actualRows | ForEach-Object { [string](Get-JsonProperty $_ 'runnerKey') })
        $expectedKeys = @($baseline.Keys)
        if (($actualKeys -join [Environment]::NewLine) -cne ($expectedKeys -join [Environment]::NewLine)) {
            $coverageDifferences += "${suite}.${kind} keys/order mismatch"
            continue
        }
        foreach ($key in $expectedKeys) {
            $row = @($actualRows | Where-Object { [string](Get-JsonProperty $_ 'runnerKey') -ceq [string]$key }) | Select-Object -First 1
            if ([string](Get-JsonProperty $row 'reason') -cne [string]$baseline[$key]) {
                $coverageDifferences += "${suite}.${kind} $key reason mismatch"
            }
        }
    }
}
tc_check 'TEST-REGISTRY-JSON-COVERAGE-GAP-AND-ATTENDED-PARITY' ($coverageDifferences.Count -eq 0) ($coverageDifferences -join '; ')

# Preserve the attached safety table one entry at a time, independently of suite membership.
$safetyBaseline = Get-HashtableBaseline $ciAst 'HilTestSafety'
$safetyDifferences = @()
if ($null -eq $safetyBaseline) {
    $safetyDifferences += 'could not read the current $HilTestSafety baseline'
} else {
    foreach ($key in $safetyBaseline.Keys) {
        $matches = @($actualCases | Where-Object { [string](Get-JsonProperty $_ 'runnerKey') -ceq [string]$key })
        if ($matches.Count -ne 1) {
            $safetyDifferences += "${key}: expected exactly one testcase, found $($matches.Count)"
        } elseif ([string]$matches[0].safetyClass -cne [string]$safetyBaseline[$key]) {
            $safetyDifferences += "${key}: safetyClass mismatch"
        }
    }
}
tc_check 'TEST-REGISTRY-JSON-SAFETY-METADATA-PARITY' ($safetyDifferences.Count -eq 0) ($safetyDifferences -join '; ')

# Public parameter checks are a compatibility tripwire; this test does not execute
# or replace any of the established script entry points.
$parameterContracts = @(
    [pscustomobject]@{ Path = $BuildPath; Names = @('Configuration', 'TestName', 'ShowDetails', 'BuildDiagnosticTools', 'RequireDriverSha256') },
    [pscustomobject]@{ Path = $CiRunnerPath; Names = @('Suite', 'Tests', 'FailFast', 'TestTimeoutSeconds', 'LogsDir', 'ResultsJson', 'PriorResultsDir', 'HilLockWaitSeconds', 'LocalDiagnostic') },
    [pscustomobject]@{ Path = $LocalRunnerPath; Names = @('Configuration', 'Quick', 'Full', 'SkipHardwareCheck', 'CollectLogs', 'TestExecutable', 'TestArgs', 'HardwareOnly', 'SecureBootCheck') }
)
$parameterDifferences = @()
foreach ($contract in $parameterContracts) {
    $text = Get-Content -LiteralPath $contract.Path -Raw
    foreach ($parameter in $contract.Names) {
        if ($text -notmatch ('(?im)^\s*\$' + [regex]::Escape($parameter) + '\s*(?:=|,)')) {
            $parameterDifferences += "$(Split-Path -Leaf $contract.Path): missing established parameter $parameter"
        }
    }
}
tc_check 'TEST-REGISTRY-JSON-SCRIPT-INTERFACES-PRESERVED' ($parameterDifferences.Count -eq 0) ($parameterDifferences -join '; ')


# Guard the established responsibilities and dispatch path, not only parameter names.
$buildText = Get-Content -LiteralPath $BuildPath -Raw
$ciText = Get-Content -LiteralPath $CiRunnerPath -Raw
$localText = Get-Content -LiteralPath $LocalRunnerPath -Raw
$responsibilityDifferences = @()
if ($buildText -notmatch '\$TestsToBuild\s*=\s*@\(\$AllTests\)') {
    $responsibilityDifferences += 'Build-Tests no longer has the full-build path'
}
if ($buildText -notmatch '\$AllTests\s*\|\s*Where-Object\s*\{\s*\$_\.Name\s*-eq\s*\$TestName') {
    $responsibilityDifferences += 'Build-Tests no longer supports single-target selection'
}
if ($ciText -notmatch '\$HardwareUnitTests' -or $ciText -notmatch '\$HardwareIntegrationTests') {
    $responsibilityDifferences += 'Run-Tests-CI lost a baseline hardware suite dispatch table'
}
if ($localText -notmatch 'Run-Tests-CI\.ps1' -or $localText -notmatch '&\s*\$runCi\s+@ciArgs') {
    $responsibilityDifferences += 'Run-Tests no longer dispatches through Run-Tests-CI.ps1'
}
if ($buildText -notmatch 'nmake' -or $buildText -notmatch 'cl\.exe') {
    $responsibilityDifferences += 'Build-Tests lost one of its existing build-system paths'
}
tc_check 'TEST-REGISTRY-JSON-ENTRYPOINT-RESPONSIBILITIES-PRESERVED' ($responsibilityDifferences.Count -eq 0) ($responsibilityDifferences -join '; ')

Write-Host ''
Write-Host ("Summary: {0} passed, {1} failed of {2} checks" -f $script:passed, $script:failed, $script:total) -ForegroundColor $(if ($script:failed) { 'Red' } else { 'Green' })
if ($script:failed) { exit 1 }
exit 0
