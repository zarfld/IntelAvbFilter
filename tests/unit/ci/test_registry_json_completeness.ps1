# TEST-REGISTRY-JSON-001: registry completeness and legacy script compatibility.
# Verifies: #486 (REQ-F-TEST-REGISTRY-001)
# Architecture context: #132 (ADR-TEST-001).
# Offline source-to-registry characterization; it does not execute build recipes, binaries, or HIL.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
$registryPath = Join-Path $root 'tests\Registry.json'
$relativeTestPath = $MyInvocation.MyCommand.Path.Substring($root.Length).TrimStart([char[]]@('\\','/')).Replace('\\','/')
$failed = 0; $passed = 0
function check([string]$id,[bool]$ok,[string]$why) {
    if ($ok) { $script:passed++; Write-Host "PASS $id" }
    else { $script:failed++; Write-Host "FAIL $id $why" -ForegroundColor Red }
}
function assignment($ast,[string]$name) {
    $left = '$' + $name
    $ast.FindAll({param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $left},$true) | Select-Object -First 1
}
function value($n) {
    if ($n -is [System.Management.Automation.Language.PipelineAst] -and $n.PipelineElements.Count -eq 1 -and $n.PipelineElements[0] -is [System.Management.Automation.Language.CommandExpressionAst]) {
        return value $n.PipelineElements[0].Expression
    }
    if ($n -is [System.Management.Automation.Language.StringConstantExpressionAst]) { return $n.Value }
    if ($n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { return ([string]$n.Value).Replace('$WdkKmDir',('$' + '{WdkKmDir}')) }
    if ($n -is [System.Management.Automation.Language.ConstantExpressionAst]) { return $n.Value }
    if ($n -is [System.Management.Automation.Language.VariableExpressionAst]) {
        if ($n.VariablePath.UserPath -ieq 'true') { return $true }
        if ($n.VariablePath.UserPath -ieq 'false') { return $false }
        return $n.Extent.Text
    }
    if ($n -is [System.Management.Automation.Language.HashtableAst]) {
        $h=[ordered]@{}; foreach($p in $n.KeyValuePairs){$h[[string]$p.Item1.Value]=value $p.Item2}; return $h
    }
    return $n.Extent.Text
}
function mapFrom($ast,[string]$name) {
    $a=assignment $ast $name
    if(!$a){return $null}
    $h=$a.Right.Find({param($n) $n -is [System.Management.Automation.Language.HashtableAst]},$true)
    if(!$h){return $null}
    $out=[ordered]@{}; foreach($p in $h.KeyValuePairs){$out[[string]$p.Item1.Value]=value $p.Item2}; return $out
}
function js($v) { ConvertTo-Json -InputObject $v -Depth 30 -Compress }
function getJsonProperty($object,[string]$name) {
    if ($null -eq $object) { return $null }
    $property = $object.PSObject.Properties[$name]
    if ($null -eq $property) { return $null }
    return $property.Value
}
if (!(Test-Path $registryPath)) { check 'registry-present' $false $registryPath; exit 1 }
try {$r=Get-Content $registryPath -Raw|ConvertFrom-Json;$parse=$true}catch{$parse=$false;$parseError=$_.Exception.Message}
check 'registry-json-parses' $parse $(if($parse){''}else{$parseError})
if(!$parse){exit 1}
$registryCheck = @($r.validationChecks | Where-Object { $_.id -ceq 'registry-completeness' })
$check = $registryCheck | Select-Object -First 1
$registeredPath = if ($check) { ([string]$check.script).Replace('\\','/') } else { '' }
check 'validation-check-has-one-registry-path' ($registryCheck.Count -eq 1 -and $registeredPath -ceq $relativeTestPath) ("expected one Registry path for this checker; found $($registryCheck.Count), path='$registeredPath'")
$buildPath = Join-Path $root ([string]$r.sourceOfTruth.buildScript)
$ciPath = Join-Path $root ([string]$r.sourceOfTruth.suiteAndPolicyScript)
$localPath = Join-Path $root ([string]$r.sourceOfTruth.localRunnerScript)
$workflowPath = if ($check) { Join-Path $root ([string]$check.workflow) } else { $null }
$workflowText = if ($workflowPath -and (Test-Path -LiteralPath $workflowPath)) { Get-Content -LiteralPath $workflowPath -Raw } else { '' }
$workflowUsesRegistryPath = $workflowText -match '\$check\.script' -and $workflowText -match '\$check\.arguments' -and
    $workflowText -match '\$registry\.validationChecks' -and $workflowText -notmatch [regex]::Escape($relativeTestPath)
check 'workflow-resolves-test-path-and-arguments-from-registry' $workflowUsesRegistryPath 'workflow must resolve the checker and arguments from Registry.json without a second path literal'
$ba=[System.Management.Automation.Language.Parser]::ParseFile($buildPath,[ref]$null,[ref]$null)
$ca=[System.Management.Automation.Language.Parser]::ParseFile($ciPath,[ref]$null,[ref]$null)

# TDD 1: every Build-Tests target and every authored target property/value survives.
$a=assignment $ba 'AllTests';$hashes=@($a.Right.FindAll({param($n)$n -is [System.Management.Automation.Language.HashtableAst]},$true));$diff=@();$expectedIds=@()
foreach($h in $hashes){
 $p=[ordered]@{};foreach($kv in $h.KeyValuePairs){$p[[string]$kv.Item1.Value]=value $kv.Item2}
 if(!$p.Contains('Name')){continue}
 $expectedIds+=([string]$p['Name'])
 $rec=$null;foreach($candidate in $r.buildTargets){if([string]$candidate.id -ceq [string]$p['Name']){$rec=$candidate;break}}
 if(!$rec){$sampleIds=@($r.buildTargets|Select-Object -First 3 -ExpandProperty id);$diff+=("$($p.Name): target missing (registry sample ids: $($sampleIds -join ', '))");continue}
 $expected=@($p.Keys|Sort-Object);$actual=@($rec.properties.PSObject.Properties.Name|Sort-Object)
 if(($expected -join '|') -cne ($actual -join '|')){$diff+=("$($p.Name): property set differs");continue}
 foreach($key in $expected){if((js $p[$key]) -cne (js $rec.properties.$key)){$diff+=("$($p.Name).$key differs")}}
}
$ids=@($r.buildTargets|ForEach-Object { [string]$_.id })
if(($ids|Group-Object|Where-Object Count -gt 1)){$diff+='duplicate build target id'}
if($ids.Count -ne $expectedIds.Count){$diff+=('build target count differs: source={0}, registry={1}' -f $expectedIds.Count,$ids.Count)}
if(@($ids|Where-Object {$_ -notin $expectedIds}).Count -gt 0){$diff+=('unexpected build target ids: '+(@($ids|Where-Object {$_ -notin $expectedIds}) -join ', '))}
check 'all-build-targets-and-all-properties-preserved' ($diff.Count -eq 0) ($diff -join '; ')

# TDD 2: exact runner identity, suite membership, order, and runner argument tails survive.
$suites=[ordered]@{Unit='UnitTests';Integration='IntegrationTests';HardwareUnit='HardwareUnitTests';HardwareIntegration='HardwareIntegrationTests'};$sd=@()
foreach($sid in $suites.Keys){
 $a=assignment $ca $suites[$sid];$expected=@($a.Right.FindAll({param($n)$n -is [System.Management.Automation.Language.StringConstantExpressionAst]},$true)|ForEach-Object Value)
 $actual=@($r.testcases|Where-Object {@($_.suiteMemberships|Where-Object { [string]$_.suiteId -ceq [string]$sid }).Count -gt 0}|Sort-Object {[int](@($_.suiteMemberships|Where-Object { [string]$_.suiteId -ceq [string]$sid }|Select-Object -First 1).order)}|ForEach-Object { [string]$_.runnerKey })
 if(($expected -join [Environment]::NewLine) -cne ($actual -join [Environment]::NewLine)){$sd+=("$sid suite/order differs")}
}
check 'all-ci-executors-remain-in-the-same-suites' ($sd.Count -eq 0) ($sd -join '; ')
$timeoutSource=Get-Content $ciPath -Raw;$timeoutDiff=@()
$timeoutDefaults=[ordered]@{Unit=60;Integration=120;All=120;HardwareUnit=300;HardwareIntegration=600}
foreach($name in $timeoutDefaults.Keys){$m=[regex]::Match($timeoutSource,('(?s)"'+[regex]::Escape($name)+'"\s*\{\s*(\d+)\s*\}'));$suite=@($r.suites|Where-Object { [string]$_.id -ceq [string]$name })|Select-Object -First 1;if(!$m.Success -or !$suite -or [int]$suite.defaultTimeoutSeconds -ne [int]$m.Groups[1].Value){$timeoutDiff+=("$name default timeout differs")}}
check 'suite-timeout-defaults-preserved' ($timeoutDiff.Count -eq 0) ($timeoutDiff -join '; ')
$argDiff=@()
foreach($tc in $r.testcases){$head=([string]$tc.runnerKey -split '\s+',2);$expected=@();if($head.Count -gt 1){$expected=@($head[1] -split '\s+')};if((@($tc.arguments)-join '|') -cne ($expected -join '|')){$argDiff+=("$($tc.runnerKey): argument tail differs")}}
check 'runner-arguments-preserved' ($argDiff.Count -eq 0) ($argDiff -join '; ')

# TDD 3: safety, timeout, coverage-gap, attended-only and artifact classification maps retain every key/value.
$pd=@();$safe=mapFrom $ca 'HilTestSafety';$fixed=mapFrom $ca 'HilTestTimeoutSeconds'
foreach($key in $safe.Keys){$x=$null;foreach($candidate in $r.executionPolicies){if([string]$candidate.runnerKey -ceq [string]$key){$x=$candidate;break}};if(!$x -or $x.safetyClass -cne $safe[$key]){$pd+=("$key safety (expected=$($safe[$key]); actual=$(if($x){$x.safetyClass}else{'missing'}))")}}
foreach($key in $fixed.Keys){$x=$null;foreach($candidate in $r.executionPolicies){if([string]$candidate.runnerKey -ceq [string]$key){$x=$candidate;break}};if(!$x -or [int]$x.fixedTimeoutSeconds -ne [int]$fixed[$key]){$pd+=("$key fixed timeout (expected=$($fixed[$key]); actual=$(if($x){$x.fixedTimeoutSeconds}else{'missing'}))")}}
$per=mapFrom $ca 'HilTestTimeoutPerAdapter'
foreach($key in $per.Keys){$x=$null;foreach($candidate in $r.executionPolicies){if([string]$candidate.runnerKey -ceq [string]$key){$x=$candidate;break}};if(!$x -or (js $x.perAdapterTimeout) -cne (js $per[$key])){$pd+=("$key per-adapter timeout")}}
foreach($spec in @(
 @{name='TestArtifactClassification';list=@($r.artifactClassifications);key='artifactId';val='classification'},
 @{name='HardwareIntegrationCoverageGaps';list=@(($r.suites|Where-Object { [string]$_.id -ceq 'HardwareIntegration' }).coverageGaps);key='runnerKey';val='reason'},
 @{name='HardwareIntegrationAttendedOnly';list=@(($r.suites|Where-Object { [string]$_.id -ceq 'HardwareIntegration' }).attendedOnly);key='runnerKey';val='reason'}
)){
 $baseline=mapFrom $ca $spec.name
 foreach($key in $baseline.Keys){$x=$null;foreach($candidate in $spec.list){if([string](getJsonProperty $candidate $spec.key) -ceq [string]$key){$x=$candidate;break}};if(!$x -or [string](getJsonProperty $x $spec.val) -cne [string]$baseline[$key]){$pd+=("$($spec.name): $key")}}
}
check 'execution-and-classification-properties-preserved' ($pd.Count -eq 0) ($pd -join '; ')

# TDD 4: script parameters, build responsibilities and runner dispatch remain available.
$ifd=@()
foreach($spec in @(
 @{path=$buildPath;names=@('Configuration','TestName','ShowDetails','BuildDiagnosticTools','RequireDriverSha256')},
 @{path=$ciPath;names=@('Configuration','Suite','Tests','FailFast','TestTimeoutSeconds','LogsDir','ResultsJson','PriorResultsDir','HilLockWaitSeconds','LocalDiagnostic')},
 @{path=$localPath;names=@('Configuration','Quick','Full','SkipHardwareCheck','CollectLogs','TestExecutable','TestArgs','HardwareOnly','SecureBootCheck')}
)){
 $tokens=$null;$parseErrors=$null
 $ast=[System.Management.Automation.Language.Parser]::ParseFile($spec.path,[ref]$tokens,[ref]$parseErrors)
 $declared=@($ast.ParamBlock.Parameters|ForEach-Object { [string]$_.Name.VariablePath.UserPath })
 foreach($n in $spec.names){if($n -notin $declared){$ifd+=("$($spec.path): parameter $n missing from param()")}}
}
$build=Get-Content $buildPath -Raw;$ci=Get-Content $ciPath -Raw;$local=Get-Content $localPath -Raw
if($build -notmatch '\$TestsToBuild\s*=\s*@\(\$AllTests\)' -or $build -notmatch '\$AllTests\s*\|\s*Where-Object\s*\{'){ $ifd+='Build all/single-target path changed' }
if($build -notmatch 'cl\.exe' -or $build -notmatch 'nmake'){$ifd+='cl/nmake build path changed'}
if($ci -notmatch '\$HardwareUnitTests' -or $ci -notmatch '\$HardwareIntegrationTests'){$ifd+='CI suite declarations missing'}
if($ci -notmatch '"All"\s*\{\s*\$UnitTests\s*\+\s*\$IntegrationTests\s*\}'){$ifd+='CI All suite union changed'}
if($local -notmatch 'Run-Tests-CI\.ps1' -or $local -notmatch '&\s*\$runCi\s+@ciArgs'){$ifd+='local runner CI dispatch changed'}
check 'three-script-interface-and-usage-preserved' ($ifd.Count -eq 0) ($ifd -join '; ')

Write-Host ("Summary: {0} passed, {1} failed" -f $passed,$failed)
if($failed){exit 1};exit 0
