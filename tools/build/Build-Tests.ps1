<#
.SYNOPSIS
    Build all test executables for Intel AVB Filter Driver

.DESCRIPTION
    Canonical test build script. Builds user-mode test tools using Visual Studio compiler.
    Replaces: build_i226_test.bat, Build-AllTests-Honest.ps1, Build-AllTests-TrulyHonest.ps1

.PARAMETER Configuration
    Build configuration (Debug or Release)

.PARAMETER TestName
    Optional: Build specific test only. If omitted, builds all tests.

.PARAMETER ShowDetails
    Show detailed build output

.PARAMETER Suite
    Optional: a suite declared in tests/Registry.json (e.g. Unit, HardwareUnit, All).  Builds only the build targets of
    the programs the suite schedules, each once.  Not together with -TestName.

.PARAMETER RegistryPath
    Optional, only together with -ListOnly: the test registry to read (default: tests/Registry.json).  For offline
    selection tests with an isolated registry.  A real build reads only tests/Registry.json of this checkout - the file
    the manifest's build-input digest attests - so -RegistryPath without -ListOnly is refused before the machine lock and
    any compiler call (PR #551 review r4854548051).

.PARAMETER ListOnly
    Print the resolved build selection and exit 0: no machine lock, no compiler, no manifest.

.EXAMPLE
    .\Build-Tests.ps1
    Build all tests in Debug configuration

.EXAMPLE
    .\Build-Tests.ps1 -Configuration Release -TestName avb_test_i226
    Build only avb_test_i226.exe in Release mode

.EXAMPLE
    .\Build-Tests.ps1 -Suite HardwareUnit
    Build the artifacts the HardwareUnit suite runs (Debug)

.NOTES
    Requires: Visual Studio 2022 with C++ Build Tools
    Issue: #27 (REQ-NF-SCRIPTS-001: Canonical script consolidation)
    Build definitions: tests/Registry.json through tools/lib/AvbTestRegistry.ps1 (#486 REQ-F-TEST-REGISTRY-001,
    ADR #552).  The script keeps no target catalogue; its last catalogue version is archived in
    tools/archive/deprecated/registry-migration-486/ (historical evidence only).
#>

param(
    [Parameter(Mandatory=$false)]
    [ValidateSet("Debug", "Release")]
    [string]$Configuration = "Debug",
    
    [Parameter(Mandatory=$false)]
    [string]$TestName,
    
    [Parameter(Mandatory=$false)]
    [switch]$ShowDetails,
    
    [Parameter(Mandatory=$false)]
    [switch]$BuildDiagnosticTools,  # Also build the registry's diagnostic tools (DiagnosticTool = true) and check system capabilities (was Run-Tests.ps1 -CompileDiagnostics)

    # When set, a missing IntelAvbFilter.sys artifact is a hard CI failure rather
    # than a warning.  Pass this flag from the HIL build step so that the SHA256
    # identity gate is fail-closed when the driver SYS must have been produced.
    [Parameter(Mandatory=$false)]
    [switch]$RequireDriverSha256,

    # Registry suite to build (tests/Registry.json suites[].id); see .PARAMETER Suite.
    [Parameter(Mandatory=$false)]
    [string]$Suite,

    # Registry file to read instead of tests/Registry.json; only with -ListOnly (offline selection tests).
    [Parameter(Mandatory=$false)]
    [string]$RegistryPath,

    # Print the build selection and exit before the lock, the compiler and the manifest.
    [Parameter(Mandatory=$false)]
    [switch]$ListOnly
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot '..\lib\NativeExit.ps1')   # exit codes via $global:LASTEXITCODE (immune to caller shadowing)
. (Join-Path $PSScriptRoot '..\lib\SourceDigest.ps1') # build-input digest (local pre-commit provenance)

# Calculate repository root from script location
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
if ($ScriptDir -match '\\tools\\build$') {
    $RepoRoot = Split-Path (Split-Path $ScriptDir -Parent) -Parent
} else {
    $RepoRoot = $ScriptDir
}

# Dynamically discover WDK kernel-mode include directory (works with any installed WDK version)
$WdkKmDir = Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\Include" -Directory `
    -ErrorAction SilentlyContinue |
    Sort-Object Name -Descending |
    Where-Object { Test-Path (Join-Path $_.FullName "km\ntddk.h") } |
    Select-Object -First 1 -ExpandProperty FullName
if ($WdkKmDir) {
    $WdkKmDir = Join-Path $WdkKmDir "km"
} else {
    # Fallback: well-known path for WDK 10.0.26100.0 (keep existing hardcoded path as last resort)
    $WdkKmDir = "C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\km"
}

# =============================================================================
# Build definitions and selection: tests/Registry.json through the shared reader (#486, ADR #552)
# =============================================================================
# Every build target is the build definition of an executable program record (programs[].build.targets[].properties,
# with the property names this script has always used; Type "cl" = cl.exe build, "nmake" = nmake build with a .mak
# file).  This script keeps no target catalogue of its own.  The registry is read and validated first: an invalid
# registry, an unresolvable value or an invalid selection stops the run here - before the machine lock, the diagnostic
# tools, any compiler and the manifest.
. (Join-Path $PSScriptRoot '..\lib\AvbTestRegistry.ps1')
# The manifest attests the canonical checkout (revision, dirty flag, build-input digest of the tracked tests/Registry.json);
# a build from another registry file would produce artifacts that record does not describe.  -RegistryPath is therefore
# a selection-listing input only.
if ($RegistryPath -and -not $ListOnly) {
    Write-Host "[BLOCKED] Build-Tests: -RegistryPath '$RegistryPath' is accepted with -ListOnly only; a real build reads tests/Registry.json of this checkout, the registry its manifest attests.  Nothing was built." -ForegroundColor Red
    exit 1
}
$RegistryRead = if ($RegistryPath) { Read-AvbTestRegistry -Path $RegistryPath } else { Read-AvbTestRegistry }
$SelectionProblems = @(foreach ($id in $RegistryRead.Problems.Keys) { foreach ($m in $RegistryRead.Problems[$id]) { "${id}: $m" } })
# Toolchain paths discovered by this script that registry build values reference as ${Name}.
$BuildTemplateValues = @{ WdkKmDir = $WdkKmDir }
# Build prerequisites (#486 AC-02 "disabled prerequisites"): a build target declares the toolchain components it needs in
# its registry build definition (properties.Prerequisites, ids of this table); how a component is found is toolchain logic
# and stays here.  A check returns Met; an unmet one also the disabled reason (manifest) and the diagnostic printed after
# the target name; a met one may print a diagnostic.  Evaluated for the selected targets before the build loop (below).
$BuildPrerequisiteChecks = [ordered]@{
    'wdk-km-headers' = {
        if ($WdkKmInclude) { @{ Met = $true; Info = "WDK km path resolved to: $WdkKmInclude" } }
        else { @{ Met = $false; Reason = "prerequisite missing: WDK km headers not found under $WdkKitsInclude"; Info = "skipped (WDK km headers not found under $WdkKitsInclude)" } }
    }
    'npcap-sdk' = {
        $NpcapSdk = 'C:\npcap-sdk-1.16'
        if (Test-Path $NpcapSdk) { @{ Met = $true; Info = $null } }
        else { @{ Met = $false; Reason = "prerequisite missing: Npcap SDK not found at $NpcapSdk"; Info = "skipped (Npcap SDK not found at $NpcapSdk)" } }
    }
    'taef-sdk' = {
        $taefStdHeader = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Testing\Development\inc\WexTestClass.h'
        $taefEnvHeader = if ($env:TAEF_INCLUDE) { Join-Path $env:TAEF_INCLUDE 'WexTestClass.h' } else { $null }
        if ((Test-Path $taefStdHeader) -or ($taefEnvHeader -and (Test-Path $taefEnvHeader))) { @{ Met = $true; Info = $null } }
        else { @{ Met = $false; Reason = 'prerequisite missing: TAEF/WEX SDK not found (TAEF_INCLUDE / WDK Testing component)'; Info = 'skipped (TAEF/WEX SDK not found; set TAEF_INCLUDE env var or install WDK with TAEF Testing component)' } }
    }
}
$RegistryBuildTargets = @()
if ($SelectionProblems.Count -eq 0) {
    foreach ($p in @($RegistryRead.Registry.programs)) {
        if ([string]$p.kind -cne 'executable') { continue }
        foreach ($t in @($p.build.targets)) {
            # A copy per build target: the prerequisite checks below may adjust or disable it, the registry model stays as read.
            $h = @{}
            foreach ($prop in @($t.properties.PSObject.Properties)) {
                $v = $prop.Value
                if ($v -is [string]) {
                    foreach ($m in [regex]::Matches($v, '\$\{(\w+)\}')) {
                        if (-not $BuildTemplateValues.ContainsKey($m.Groups[1].Value)) { $SelectionProblems += "build target '$($t.id)': $($prop.Name) references the unknown template variable $($m.Value)" }
                    }
                    foreach ($n in @($BuildTemplateValues.Keys)) { $v = $v.Replace('${' + $n + '}', [string]$BuildTemplateValues[$n]) }
                }
                $h[$prop.Name] = $v
            }
            if ([string]$h['Name'] -cne [string]$t.id) { $SelectionProblems += "build target '$($t.id)': properties.Name '$($h['Name'])' differs from the target id" }
            if ($h.ContainsKey('DiagnosticTool') -and -not ($h['DiagnosticTool'] -is [bool] -and $h['DiagnosticTool'])) { $SelectionProblems += "build target '$($t.id)': DiagnosticTool must be true (or absent), not '$($h['DiagnosticTool'])'" }
            foreach ($req in @($h['Prerequisites'])) {
                if ($null -eq $req) { continue }
                if ($req -isnot [string] -or -not $BuildPrerequisiteChecks.Contains($req)) { $SelectionProblems += "build target '$($t.id)': unknown prerequisite '$req' (known: $(@($BuildPrerequisiteChecks.Keys) -join ', '))" }
            }
            $RegistryBuildTargets += , $h
        }
    }
}
$TestsToBuild = @()
$SelectionLabel = ''
$TestNameMissing = $false
if ($SelectionProblems.Count -eq 0) {
    if ($Suite -and $TestName) {
        $SelectionProblems += "-Suite '$Suite' and -TestName '$TestName' given: select either a registry suite or one build target"
    } elseif ($Suite) {
        $declared = @($RegistryRead.Registry.suites | ForEach-Object { [string]$_.id })
        $match = @($declared | Where-Object { $_ -eq $Suite })
        if ($match.Count -ne 1) {
            $SelectionProblems += "suite '$Suite' is not declared in $($RegistryRead.Path) (declared: $($declared -join ', '))"
        } else {
            # A derived suite (derivedFrom, e.g. All) stands for its member suites.
            $suiteSet = New-Object System.Collections.Generic.List[string]
            $queue = New-Object System.Collections.Generic.Queue[string]; $queue.Enqueue($match[0])
            while ($queue.Count -gt 0) {
                $s = $queue.Dequeue(); if ($suiteSet.Contains($s)) { continue }; $suiteSet.Add($s)
                $decl = @($RegistryRead.Registry.suites | Where-Object { [string]$_.id -ceq $s })[0]
                if ($decl.PSObject.Properties['derivedFrom']) { foreach ($d in @($decl.derivedFrom)) { if ($null -ne $d) { $queue.Enqueue([string]$d) } } }
            }
            # Every build target of a program with a scheduled invocation in the suite, once, in registry order.
            $wanted = @{}
            foreach ($p in @($RegistryRead.Registry.programs)) {
                if ([string]$p.kind -cne 'executable') { continue }
                $scheduled = @(foreach ($v in @($p.invocations)) { foreach ($m in @($v.suiteMemberships)) { if ($suiteSet.Contains([string]$m.suiteId) -and [string]$m.disposition -ceq 'scheduled') { $m } } })
                if ($scheduled.Count -gt 0) { foreach ($t in @($p.build.targets)) { $wanted[[string]$t.id] = $true } }
            }
            $TestsToBuild = @($RegistryBuildTargets | Where-Object { $wanted.ContainsKey([string]$_['Name']) })
            $SelectionLabel = "suite $($match[0])$(if ($suiteSet.Count -gt 1) { ' (' + (@($suiteSet | Select-Object -Skip 1) -join ' + ') + ')' }): $($TestsToBuild.Count) of $($RegistryBuildTargets.Count) build target(s)"
        }
    } elseif ($TestName) {
        $TestsToBuild = @($RegistryBuildTargets | Where-Object { $_.Name -eq $TestName })
        if (-not $TestsToBuild) { $TestNameMissing = $true }
        $SelectionLabel = "build target ${TestName}: $($TestsToBuild.Count) of $($RegistryBuildTargets.Count) build target(s)"
    } else {
        $TestsToBuild = @($RegistryBuildTargets)
        $SelectionLabel = "all $($TestsToBuild.Count) build target(s)"
    }
    # -BuildDiagnosticTools adds the diagnostic tools (registry build definitions with DiagnosticTool = true) to the
    # selection; a tool already selected is not added again, so every artifact is built once per call.
    if ($BuildDiagnosticTools -and -not $TestNameMissing) {
        $selected = @{}; foreach ($t in $TestsToBuild) { $selected[[string]$t['Name']] = $true }
        $added = @($RegistryBuildTargets | Where-Object { $_['DiagnosticTool'] -eq $true -and -not $selected.ContainsKey([string]$_['Name']) })
        $TestsToBuild = @($TestsToBuild) + $added
        $SelectionLabel += " + $($added.Count) diagnostic tool(s) (-BuildDiagnosticTools)"
    }
}
if ($SelectionProblems.Count -gt 0) {
    Write-Host "[BLOCKED] Build-Tests: $($SelectionProblems.Count) problem(s) with the test registry $($RegistryRead.Path) or the selection; nothing was built:" -ForegroundColor Red
    $SelectionProblems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}
if ($TestNameMissing) {
    Write-Host "ERROR: Test '$TestName' not found" -ForegroundColor Red
    Write-Host ""
    Write-Host "Available tests:" -ForegroundColor Yellow
    $RegistryBuildTargets | ForEach-Object { Write-Host "  - $($_.Name)" -ForegroundColor Gray }
    exit 1
}
if ($ListOnly) {
    Write-Host "[BUILD-SELECTION] $SelectionLabel ($($RegistryRead.Path))"
    foreach ($t in $TestsToBuild) { Write-Host ("[BUILD-TARGET] {0} -> {1}" -f $t['Name'], $(if ($t['Output']) { $t['Output'] } else { '(makefile-defined output)' })) }
    exit 0
}

Write-Host "Intel AVB Filter - Build Tests" -ForegroundColor Cyan
Write-Host "==============================" -ForegroundColor Cyan
Write-Host "Configuration: $Configuration" -ForegroundColor Yellow
if ($Suite -or $BuildDiagnosticTools) {
    Write-Host "Test: $SelectionLabel" -ForegroundColor Yellow
} elseif ($TestName) {
    Write-Host "Test: $TestName (single)" -ForegroundColor Yellow
} else {
    Write-Host "Test: ALL tests" -ForegroundColor Yellow
}
Write-Host ""

# Build exclusion (tools/lib/HilLock.ps1): never overwrite artifacts a HIL run of another execution verifies and runs.
. (Join-Path $PSScriptRoot '..\lib\HilLock.ps1')
$BuildLockCtx = Enter-AvbHilBuildExclusion -Label "Build-Tests $Configuration" -GitHub $(if ($env:GITHUB_ACTIONS -eq 'true') { @{ runId = $env:GITHUB_RUN_ID; runAttempt = $env:GITHUB_RUN_ATTEMPT; job = $env:GITHUB_JOB } } else { $null })
if (-not $BuildLockCtx.Ok) {
    Write-Host "[BLOCKED] Build-Tests: $($BuildLockCtx.Why)" -ForegroundColor Red
    exit 1
}
if ($BuildLockCtx.Owner) { Write-Host "Machine lock held by this build until it finishes ($(Get-AvbHilLockPath))" -ForegroundColor DarkGray }
try {   # body not re-indented; the finally block at the end of this file releases a lock this build acquired

# =============================================================================
# Build Diagnostic Tools (Moved from Run-Tests.ps1 -CompileDiagnostics)
# Separation of Concerns: BUILD logic belongs in Build-Tests.ps1
# =============================================================================
if ($BuildDiagnosticTools) {
    # The diagnostic tools themselves are registry build targets (DiagnosticTool = true): the switch added them to the
    # selection above and the build loop below builds them like every target - one definition, once per call, recorded
    # in the manifest (#486 AC-01; the former compile commands of this block are in
    # tools/archive/deprecated/registry-migration-486/Build-Tests.ps1.pre-migration).
    Write-Host "=> Diagnostic tools: $(@($TestsToBuild | Where-Object { $_['DiagnosticTool'] -eq $true } | ForEach-Object { $_['Name'] }) -join ', ') (built with the selected targets)" -ForegroundColor Cyan

    # Check system capabilities
    Write-Host ""
    Write-Host "=> Checking System Capabilities" -ForegroundColor Cyan
    
    # Check Hyper-V
    Write-Host "   Checking Hyper-V status..." -ForegroundColor Yellow
    try {
        $HyperVFeature = dism /online /get-featureinfo /featurename:Microsoft-Hyper-V 2>&1 | Select-String "State : Enabled"
        if ($HyperVFeature) {
            Write-Host "   [OK] Hyper-V is enabled" -ForegroundColor Green
        } else {
            Write-Host "   [INFO] Hyper-V is not enabled" -ForegroundColor Yellow
        }
    } catch {
        Write-Host "   [INFO] Could not check Hyper-V status" -ForegroundColor Yellow
    }
    
    # Check for SignTool (WDK)
    $SignTool = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($SignTool) {
        Write-Host "   [OK] SignTool found: $($SignTool.Source)" -ForegroundColor Green
    } else {
        Write-Host "   [INFO] SignTool (WDK) not found in PATH" -ForegroundColor Yellow
    }
    
    # Check for Inf2Cat (WDK)
    $Inf2Cat = Get-Command inf2cat.exe -ErrorAction SilentlyContinue
    if ($Inf2Cat) {
        Write-Host "   [OK] Inf2Cat found: $($Inf2Cat.Source)" -ForegroundColor Green
    } else {
        Write-Host "   [INFO] Inf2Cat (WDK) not found in PATH" -ForegroundColor Yellow
    }
    
    Write-Host ""
    Write-Host "Diagnostic tools build complete." -ForegroundColor Cyan
    Write-Host ""
}

# Build inputs BEFORE compiling; compared again when the manifest is written (inputs edited during the build make the
# artifacts unattributable).
$BuildInputDigestBefore = Get-AvbBuildInputDigest -RepoRoot $RepoRoot

# Change to repository root
Push-Location $RepoRoot

# Build targets and the selection ($RegistryBuildTargets, $TestsToBuild): registry block above.

# ---------------------------------------------------------------------------------------------------------
# Test build manifest (HIL binary provenance; #328 investigation F23)
# ---------------------------------------------------------------------------------------------------------
# After every build run, <OutputDir>\test-build-manifest.json records each build entry: enabled/disabled with
# the unmet prerequisite, the actual outcome of THIS run (built | disabled | skipped | failed | not-built),
# the artifact file name the runner will execute and, only for artifacts this run produced, their SHA256.
# Run-Tests-CI.ps1 executes a test binary in a Hardware* suite only if its artifact is recorded as `built`
# by an enabled entry and the SHA256 matches.  Leftover files of disabled/failed/skipped entries are never
# hashed, and `built` is never claimed when the compiler was not invoked or failed.
# This is a correctness/provenance record, NOT a security boundary against malicious repository code.
function Get-TestBuildArtifactName {
    param($Test)
    # Indexers (not dot access): a missing key is $null in any StrictMode.
    if ($Test['Output']) { return [System.IO.Path]::GetFileName([string]$Test['Output']) }
    if ($Test['Type'] -eq 'cl') { return "$($Test['Name']).exe" }
    return $null   # nmake: outputs are defined by the makefile, not declared by the build entry
}

function New-TestBuildManifest {
    param([string]$Configuration, [string]$Platform, [object[]]$Tests, [hashtable]$Outcomes,
          $SourceRevision, $SourceDirty, $SourceDigest = $null, $SourceDigestFiles = $null, $BuiltUtc = $null)
    # sourceDigest (tools/lib/SourceDigest.ps1): the build inputs this run compiled - the only attribution a binary
    # built from an uncommitted working tree has (local pre-commit evidence; Run-Tests-CI.ps1 re-verifies it).
    # BuiltUtc is passed in by the caller so the function stays a pure function of its inputs (deterministic manifest).
    # No carry-over: a record from an earlier run cannot be attributed to the current source without ambiguity
    # (new commit, edited sources/headers, toolchain).  Entries not built by THIS run are `not-built`.
    $entries = @()
    foreach ($t in @($Tests | Sort-Object { [string]$_['Name'] })) {
        $tName = [string]$t['Name']
        $artifact = Get-TestBuildArtifactName $t
        $prereq = if ($t['DisabledReason']) { [string]$t['DisabledReason'] } else { '' }
        $e = [ordered]@{
            name = $tName; type = [string]$t['Type']; enabled = (-not $t['Disabled']); prerequisites = $prereq
            status = 'not-built'; reason = ''; artifact = $artifact; sha256 = $null
            sourceRevision = $SourceRevision; sourceDirty = $SourceDirty; sourceDigest = $SourceDigest
        }
        if ($Outcomes.ContainsKey($tName)) {
            $o = $Outcomes[$tName]
            $e.status = [string]$o['Status']
            $e.reason = [string]$o['Reason']
            $outPath = $o['OutputPath']
            if ($o['Status'] -eq 'built') {
                if (-not $outPath) {
                    $e.reason = 'build succeeded; the entry declares no artifact (makefile-defined outputs are not authorized for dispatch)'
                } elseif (Test-Path -LiteralPath $outPath) {
                    $e.artifact = [System.IO.Path]::GetFileName([string]$outPath)
                    $e.sha256 = (Get-FileHash -LiteralPath $outPath -Algorithm SHA256).Hash
                } else {
                    $e.status = 'failed'; $e.reason = "build reported success but the artifact is missing: $outPath"
                }
            }
        } elseif ($t['Disabled']) {
            $e.status = 'disabled'
            $e.reason = if ($prereq) { $prereq } else { 'build target is Disabled in tests/Registry.json' }
        } else {
            $e.reason = 'not built in this run (records of earlier runs are never carried over)'
        }
        $entries += ,$e
    }
    $mode = if ($SourceDirty -eq $false) { 'clean-commit' } elseif ($SourceDigest) { 'local-worktree' } else { 'unattributable' }
    return [ordered]@{ schemaVersion = 1; producer = 'tools/build/Build-Tests.ps1'; configuration = $Configuration
                       platform = $Platform; builtUtc = $BuiltUtc
                       provenanceMode = $mode; sourceRevision = $SourceRevision; sourceDirty = $SourceDirty
                       sourceDigest = $SourceDigest; sourceDigestFiles = $SourceDigestFiles; entries = $entries }
}

# Atomic write: complete file in the same directory, then rename over the previous manifest.
function Write-TestBuildManifest {
    param($Manifest, [string]$Path)
    $json = ($Manifest | ConvertTo-Json -Depth 6) + "`r`n"
    $tmp = "$Path.tmp-$PID"
    try {
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        # [NullString]::Value: PowerShell would pass $null as "" (invalid backup path) to File.Replace.
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) }
        else { [System.IO.File]::Move($tmp, $Path) }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
}

# Build tracking
$SucceededTests = @()
$SkippedTests = @()
$FailedTests = @()
$BuildOutcomes = @{}   # Name -> @{ Status; Reason; OutputPath } (test build manifest)

# Find VS environment once and initialize a VS dev shell in THIS process.
# This avoids calling vcvars64.bat later (which can fail with cmd.exe "The input line is too long" once PATH is large).
$VsDevShellInitialized = $false
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"

Write-Host "Locating Visual Studio environment..." -ForegroundColor Yellow
if (Test-Path $vswhere) {
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($vs) {
        $launchVsDevShell = Join-Path $vs 'Common7\Tools\Launch-VsDevShell.ps1'
        if (Test-Path $launchVsDevShell) {
            & $launchVsDevShell -Arch amd64 -SkipAutomaticLocation | Out-Null
            $VsDevShellInitialized = $true
            Write-Host "  VS environment found" -ForegroundColor Green
        }
    }
}

if (-not $VsDevShellInitialized) {
    Write-Host "  ERROR: VS environment not found (cl/nmake builds will fail)." -ForegroundColor Red
    Write-Host "  Hint: Install Visual Studio Build Tools (Desktop development with C++)." -ForegroundColor DarkYellow
    Write-Host ""
} else {
    Write-Host ""
}

# Set up output directory (matching Build-Driver.ps1 structure)
$Platform = "x64"
$OutputDir = Join-Path $RepoRoot "build\tools\avb_test\$Platform\$Configuration"
if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
    Write-Host "Created output directory: $OutputDir" -ForegroundColor Gray
    Write-Host ""
}

# Resolve dynamic system-dependent paths in test definitions before building
# 1. WDK km includes (prerequisite wdk-km-headers) - find installed WDK version dynamically
$WdkKitsInclude = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Include'
$WdkKmInclude = $null
if (Test-Path $WdkKitsInclude) {
    $WdkKmInclude = Get-ChildItem $WdkKitsInclude -Directory |
        Where-Object { Test-Path (Join-Path $_.FullName 'km\wdm.h') } |
        Sort-Object Name -Descending |
        Select-Object -First 1 -ExpandProperty FullName
    if ($WdkKmInclude) { $WdkKmInclude = Join-Path $WdkKmInclude 'km' }
}
# 2. Evaluate the prerequisites each selected target declares (properties.Prerequisites, $BuildPrerequisiteChecks): an
#    unmet one disables the target for this run - SKIPPED below, `disabled` with the reason in the manifest.  The WDK km
#    include path itself reaches the compiler through ${WdkKmDir} (the former name-bound -replace of a hard-coded 8.3 path
#    matched nothing since edbfc80 put $WdkKmDir into the definition).
foreach ($t in $TestsToBuild) {
    foreach ($req in @($t['Prerequisites'])) {
        if ($null -eq $req) { continue }
        $check = & $BuildPrerequisiteChecks[$req]
        if ($check.Met) {
            if ($check.Info) { Write-Host "INFO: $($t.Name) $($check.Info)" -ForegroundColor Cyan }
        } else {
            $t.Disabled = $true
            $t.DisabledReason = $check.Reason
            Write-Host "INFO: $($t.Name) $($check.Info)" -ForegroundColor Yellow
            break   # the first unmet prerequisite names the reason
        }
    }
}
Write-Host ""

# Build each test
foreach ($Test in $TestsToBuild) {
    Write-Host "Building: $($Test.Name)" -ForegroundColor Yellow
    Write-Host "  Description: $($Test.Description)" -ForegroundColor Gray
    
    # Skip disabled tests
    if ($Test.Disabled) {
        Write-Host "  SKIPPED: Test is disabled (needs repair)" -ForegroundColor DarkYellow
        $SkippedTests += $Test.Name
        $BuildOutcomes[$Test.Name] = @{ Status = 'disabled'; Reason = $(if ($Test.DisabledReason) { $Test.DisabledReason } else { 'build target is Disabled in tests/Registry.json' }); OutputPath = $null }
        Write-Host ""
        continue
    }
    
    if ($Test.Type -eq "cl") {
        # cl.exe build
        Write-Host "  Type: cl.exe" -ForegroundColor Gray
        Write-Host "  Source: $($Test.Source)" -ForegroundColor Gray
        
        # Set full output path
        $OutputPath = Join-Path $OutputDir $Test.Output
        Write-Host "  Output: $OutputPath" -ForegroundColor Gray
        Write-Host ""
        
        # Verify source file exists
        if (-not (Test-Path $Test.Source)) {
            Write-Host "  ERROR: Source file not found: $($Test.Source)" -ForegroundColor Red
            $FailedTests += $Test.Name
            $BuildOutcomes[$Test.Name] = @{ Status = 'failed'; Reason = "source file not found: $($Test.Source) (compiler not invoked)"; OutputPath = $null }
            Write-Host ""
            continue
        }
        
        # Test parameters (#486 AC-16/17): the canonical defaults of a source's configurable iteration counts and stimuli
        # are authored only in tests/Registry.json; the header generated from them (Get-AvbTestParameterHeader) is written
        # under build\generated\test-params and put on the include path.  A target without test parameters is unchanged.
        $ParamInclude = ''
        # (Get-AvbTestParameterHeader returns $null for a file without test parameters: never a header to write)
        # every program-source record of the target's compiled closure: its sources and the files they #include (a shared
        # header may hold test parameters too; Get-AvbTestSourceClosure, shared reader)
        $ParamSources = Get-AvbTestSourceClosure -Sources @(@($Test.Source) + @(([string]$Test.ExtraSources) -split '\s+') | Where-Object { $_ }) -Includes ([string]$Test.Includes) -RepoRoot $RepoRoot
        $ParamHeaders = @(@(foreach ($src in $ParamSources) { Get-AvbTestParameterHeader -Registry $RegistryRead.Registry -Source $src }) | Where-Object { $null -ne $_ })
        if ($ParamHeaders.Count) {
            $ParamDir = Join-Path $RepoRoot 'build\generated\test-params'
            New-Item -ItemType Directory -Force -Path $ParamDir | Out-Null
            foreach ($ph in $ParamHeaders) {
                [System.IO.File]::WriteAllText((Join-Path $ParamDir $ph.FileName), $ph.Text, (New-Object System.Text.UTF8Encoding($false)))
                Write-Host "  Test parameters: $(Join-Path $ParamDir $ph.FileName) (from $($RegistryRead.Path))" -ForegroundColor Gray
            }
            $ParamInclude = " -I `"$ParamDir`""
        }

        # Build command with full output path
        # Check if compile-only (produces .obj) or executable (produces .exe)
        $ExtraSrc = if ($Test.ExtraSources) { " $($Test.ExtraSources)" } else { "" }
        if ($Test.CompileOnly) {
            # Compile-only: use /Fo for object file output
            $CompilerFlags = if ($Test.CompilerFlags) { $Test.CompilerFlags } else { "/c" }
            $BuildCmd = "cl /nologo /W4 /Zi $CompilerFlags $($Test.Includes)$ParamInclude $($Test.Source)$ExtraSrc /Fo:`"$OutputPath`""
        } else {
            # Executable: use /Fe for executable output
            $BuildCmd = "cl /nologo /W4 /Zi $($Test.Includes)$ParamInclude $($Test.Source)$ExtraSrc /Fe:`"$OutputPath`""
            if ($Test.Libs) {
                $BuildCmd += " /link $($Test.Libs)"
            }
        }
        
        if ($ShowDetails) {
            Write-Host "  Command: $BuildCmd" -ForegroundColor Gray
            Write-Host ""
        }
        
        # Use vs_compile.ps1 to set up environment
        $BuildScript = Join-Path $RepoRoot "tools\vs_compile.ps1"
        if (-not (Test-Path $BuildScript)) {
            Write-Host "  ERROR: vs_compile.ps1 not found" -ForegroundColor Red
            $FailedTests += $Test.Name
            $BuildOutcomes[$Test.Name] = @{ Status = 'failed'; Reason = 'tools\vs_compile.ps1 not found (compiler not invoked)'; OutputPath = $null }
            Write-Host ""
            continue
        }
        
        # Execute build
        Reset-AvbExitCode
        $result = & $BuildScript -BuildCmd $BuildCmd 2>&1
        
        $compileExit = Get-AvbExitCode
        if ((Test-AvbExitSuccess $compileExit) -and (Test-Path $OutputPath)) {
            Write-Host "  SUCCESS: $OutputPath created" -ForegroundColor Green
            $SucceededTests += $Test.Name
            $BuildOutcomes[$Test.Name] = @{ Status = 'built'; Reason = ''; OutputPath = $OutputPath }
        } else {
            Write-Host "  FAILED: Compiler returned error code $(Format-AvbExitCode $compileExit)" -ForegroundColor Red
            # Print compiler output so CI logs show the actual errors
            $result | Where-Object { $_ -match "error|warning" } | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
            $FailedTests += $Test.Name
            $BuildOutcomes[$Test.Name] = @{ Status = 'failed'; Reason = "compiler exit code $(Format-AvbExitCode $compileExit) or output missing"; OutputPath = $null }
        }
        
    } elseif ($Test.Type -eq "nmake") {
        # nmake build
        Write-Host "  Type: nmake" -ForegroundColor Gray
        Write-Host "  Makefile: $($Test.Makefile)" -ForegroundColor Gray
        Write-Host ""
        
        if (-not $VsDevShellInitialized) {
            Write-Host "  SKIPPED: VS dev shell not initialized" -ForegroundColor Yellow
            $SkippedTests += $Test.Name
            $BuildOutcomes[$Test.Name] = @{ Status = 'skipped'; Reason = 'VS dev shell not initialized (nmake not invoked)'; OutputPath = $null }
            Write-Host ""
            continue
        }
        
        # Verify makefile exists
        $MakeFileAbs = Join-Path $RepoRoot $Test.Makefile
        if (-not (Test-Path $MakeFileAbs)) {
            Write-Host "  ERROR: Makefile not found: $MakeFileAbs" -ForegroundColor Red
            $FailedTests += $Test.Name
            $BuildOutcomes[$Test.Name] = @{ Status = 'failed'; Reason = "makefile not found: $MakeFileAbs (nmake not invoked)"; OutputPath = $null }
            Write-Host ""
            continue
        }
        
        # Get absolute directory and filename
        $MakeDir = Split-Path $MakeFileAbs -Parent
        $MakeFile = Split-Path $MakeFileAbs -Leaf
        
        if ($ShowDetails) {
            Write-Host "  Working Directory: $MakeDir" -ForegroundColor Gray
            Write-Host "  Makefile: $MakeFile" -ForegroundColor Gray
            Write-Host ""
        }

        # Test parameters (#486 AC-16): the sources this makefile compiles and what they #include (Get-AvbTestMakefileInputs,
        # Get-AvbTestSourceClosure, shared reader) get their generated headers as a cl target does; the makefile is not
        # changed: cl.exe takes the include directory from the CL environment variable of this one nmake call.
        $NmakeParamInclude = $null
        $mkIn = Get-AvbTestMakefileInputs -Makefile ([string]$Test.Makefile) -RepoRoot $RepoRoot
        $ParamSources = Get-AvbTestSourceClosure -Sources $mkIn.Sources -Includes $mkIn.Includes -RepoRoot $RepoRoot
        $ParamHeaders = @(@(foreach ($src in $ParamSources) { Get-AvbTestParameterHeader -Registry $RegistryRead.Registry -Source $src }) | Where-Object { $null -ne $_ })
        if ($ParamHeaders.Count) {
            $ParamDir = Join-Path $RepoRoot 'build\generated\test-params'
            New-Item -ItemType Directory -Force -Path $ParamDir | Out-Null
            foreach ($ph in $ParamHeaders) {
                [System.IO.File]::WriteAllText((Join-Path $ParamDir $ph.FileName), $ph.Text, (New-Object System.Text.UTF8Encoding($false)))
                Write-Host "  Test parameters: $(Join-Path $ParamDir $ph.FileName) (from $($RegistryRead.Path))" -ForegroundColor Gray
            }
            $NmakeParamInclude = "/I`"$ParamDir`""
        }

        # Execute nmake with Visual Studio Developer environment
        Push-Location $MakeDir
        try {
            # A target that declares the taef-sdk prerequisite gets the TAEF include/lib variables its makefile requires.
            $isTaef = (@($Test['Prerequisites']) -contains 'taef-sdk')

            if ($isTaef) {
                if (-not $env:TAEF_INCLUDE -or $env:TAEF_INCLUDE.Trim().Length -eq 0) {
                    $taefInc = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Testing\Development\inc'
                    if (Test-Path (Join-Path $taefInc 'WexTestClass.h')) {
                        $env:TAEF_INCLUDE = $taefInc
                    }
                }
                if (-not $env:TAEF_LIB -or $env:TAEF_LIB.Trim().Length -eq 0) {
                    $taefLib = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Testing\Development\lib\x64'
                    if (Test-Path (Join-Path $taefLib 'Wex.Common.lib')) {
                        $env:TAEF_LIB = $taefLib
                    }
                }
            }

            # Declared artifact (Output): the build must WRITE it in this run.  The makefiles list only their .c file as a
            # dependency, so after a header change (e.g. include/avb_ioctl.h) nmake reported "up to date" and exit 0 while
            # build\tools\avb_test\x64\Debug kept 2026-04 binaries (FullSuite_20261027_091718 executed them); and without
            # CFG/PLATFORM every makefile built into ...\Debug even for a Release build.  /A rebuilds unconditionally.
            # A previous file is never deleted: it is logged (stale evidence) and only a file written now counts as built.
            $declared = if ($Test.Output) { Join-Path $OutputDir ([System.IO.Path]::GetFileName([string]$Test.Output)) } else { $null }
            $previous = $null
            if ($declared -and (Test-Path -LiteralPath $declared)) {
                $pi = Get-Item -LiteralPath $declared
                $previous = "{0} ({1:yyyy-MM-dd HH:mm:ss}, SHA256 {2})" -f $pi.Name, $pi.LastWriteTime, (Get-FileHash -LiteralPath $declared -Algorithm SHA256).Hash
                Write-Host "  Previous artifact (evidence, replaced only by a successful build): $previous" -ForegroundColor Gray
            }
            $buildStartUtc = (Get-Date).ToUniversalTime().AddSeconds(-2)   # file-time granularity

            $prevErrorPref = $ErrorActionPreference
            $ErrorActionPreference = 'SilentlyContinue'
            $output = @()
            $prevCl = $env:CL
            try {
                if ($NmakeParamInclude) { $env:CL = "$NmakeParamInclude $prevCl".Trim() }
                Reset-AvbExitCode
                $output = @(nmake /A /f $MakeFile "CFG=$Configuration" "PLATFORM=$Platform" 2>&1)
                $buildExitCode = Get-AvbExitCode
            } finally {
                $env:CL = $prevCl
                $ErrorActionPreference = $prevErrorPref
            }

            if ($ShowDetails -and $output.Count -gt 0) {
                $output | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }
            }

            $produced = $declared -and (Test-Path -LiteralPath $declared) -and ((Get-Item -LiteralPath $declared).LastWriteTimeUtc -ge $buildStartUtc)
            if ((Test-AvbExitSuccess $buildExitCode) -and $declared -and -not $produced) {
                $why = "nmake exit 0 but $([System.IO.Path]::GetFileName($declared)) was not written by this build" +
                       $(if ($previous) { "; existing file $previous is stale and not used" } else { '; the file does not exist' })
                Write-Host "  FAILED: $why" -ForegroundColor Red
                $FailedTests += $Test.Name
                $BuildOutcomes[$Test.Name] = @{ Status = 'failed'; Reason = $why; OutputPath = $null }
            } elseif (Test-AvbExitSuccess $buildExitCode) {
                Write-Host "  SUCCESS: nmake build completed$(if ($declared) { " -> $declared" })" -ForegroundColor Green
                $SucceededTests += $Test.Name
                $BuildOutcomes[$Test.Name] = @{ Status = 'built'; Reason = ''; OutputPath = $declared }
            } else {
                Write-Host "  FAILED: nmake returned error code $(Format-AvbExitCode $buildExitCode)" -ForegroundColor Red
                if (-not $ShowDetails -and $output -and $output.Count -gt 0) {
                    Write-Host "  nmake output (tail):" -ForegroundColor DarkYellow
                    $tailStart = [Math]::Max(0, $output.Count - 30)
                    $output[$tailStart..($output.Count - 1)] | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkYellow }
                }
                $FailedTests += $Test.Name
                $BuildOutcomes[$Test.Name] = @{ Status = 'failed'; Reason = "nmake exit code $(Format-AvbExitCode $buildExitCode)"; OutputPath = $null }
            }
        } finally {
            Pop-Location
        }
        
    } else {
        Write-Host "  ERROR: Unknown build type: $($Test.Type)" -ForegroundColor Red
        $FailedTests += $Test.Name
        $BuildOutcomes[$Test.Name] = @{ Status = 'failed'; Reason = "unknown build type '$($Test.Type)' (nothing invoked)"; OutputPath = $null }
    }
    
    Write-Host ""
}

# Summary
$SuccessCount = $SucceededTests.Count
$SkipCount = $SkippedTests.Count
$FailCount = $FailedTests.Count

Write-Host "==============================" -ForegroundColor Cyan
Write-Host "Build Summary" -ForegroundColor Cyan
Write-Host "==============================" -ForegroundColor Cyan
Write-Host "Total Tests: $($TestsToBuild.Count)" -ForegroundColor White
Write-Host "Successful: $SuccessCount" -ForegroundColor Green
Write-Host "Skipped: $SkipCount (disabled, need repair)" -ForegroundColor DarkYellow
Write-Host "Failed: $FailCount" -ForegroundColor $(if ($FailCount -gt 0) { "Red" } else { "Green" })

$accounted = $SuccessCount + $SkipCount + $FailCount
$unaccounted = $TestsToBuild.Count - $accounted
if ($unaccounted -ne 0) {
    Write-Host "" 
    Write-Host "WARNING: Count mismatch (unaccounted: $unaccounted)" -ForegroundColor Yellow
    $accountedSet = @{}
    $SucceededTests | ForEach-Object { $accountedSet[$_] = $true }
    $SkippedTests | ForEach-Object { $accountedSet[$_] = $true }
    $FailedTests | ForEach-Object { $accountedSet[$_] = $true }
    $unaccountedNames = $TestsToBuild | Where-Object { -not $accountedSet.ContainsKey($_.Name) } | ForEach-Object { $_.Name }
    if ($unaccountedNames) {
        Write-Host "Unaccounted Tests:" -ForegroundColor Yellow
        $unaccountedNames | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    }
}

if ($FailCount -gt 0) {
    Write-Host ""
    Write-Host "Failed Tests:" -ForegroundColor Red
    $FailedTests | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
}

Write-Host ""

# --- Test build manifest (consumed by Run-Tests-CI.ps1 before dispatching Hardware* test binaries) ---
$TestManifestPath = Join-Path $OutputDir 'test-build-manifest.json'
$srcRevision = $null; $srcDirty = $null
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    Reset-AvbExitCode
    $rev = & git -C $RepoRoot rev-parse HEAD 2>$null
    if ((Test-AvbExitSuccess (Get-AvbExitCode)) -and $rev) {
        $srcRevision = ([string]$rev).Trim()
        Reset-AvbExitCode
        $dirty = & git -C $RepoRoot status --porcelain --untracked-files=no 2>$null
        if (Test-AvbExitSuccess (Get-AvbExitCode)) { $srcDirty = [bool]$dirty }
    } else {
        Write-Host "[MANIFEST] WARNING: git revision unavailable -- sourceRevision recorded as null" -ForegroundColor Yellow
    }
} finally {
    $ErrorActionPreference = $prevEap
}
$srcDigest = $null; $srcDigestFiles = $null
$BuildInputDigestAfter = Get-AvbBuildInputDigest -RepoRoot $RepoRoot
if (-not $BuildInputDigestBefore.Ok -or -not $BuildInputDigestAfter.Ok) {
    Write-Host "[MANIFEST] WARNING: build-input digest unavailable ($($BuildInputDigestBefore.Error)$($BuildInputDigestAfter.Error)) -- sourceDigest recorded as null" -ForegroundColor Yellow
} elseif ($BuildInputDigestBefore.Digest -ne $BuildInputDigestAfter.Digest) {
    Write-Host "[MANIFEST] WARNING: build inputs changed DURING the build -- sourceDigest recorded as null; rebuild before testing" -ForegroundColor Yellow
} else {
    $srcDigest = $BuildInputDigestAfter.Digest; $srcDigestFiles = $BuildInputDigestAfter.Files
}
$testManifest = New-TestBuildManifest -Configuration $Configuration -Platform $Platform -Tests $RegistryBuildTargets -Outcomes $BuildOutcomes `
                    -SourceRevision $srcRevision -SourceDirty $srcDirty -SourceDigest $srcDigest -SourceDigestFiles $srcDigestFiles `
                    -BuiltUtc ((Get-Date).ToUniversalTime().ToString('o'))
if ($srcDirty -ne $false) {
    if ($srcDigest) {
        Write-Host "[MANIFEST] LOCAL PRE-COMMIT BUILD: uncommitted working tree, build-input digest $srcDigest ($srcDigestFiles inputs) -- Run-Tests-CI.ps1 authorizes these artifacts for LOCAL Hardware* runs only while the inputs are unchanged; never as clean-commit CI evidence" -ForegroundColor Yellow
    } else {
        Write-Host "[MANIFEST] NOTE: built from an uncommitted or unknown source state without a build-input digest -- Run-Tests-CI.ps1 will not authorize these artifacts" -ForegroundColor Yellow
    }
}
Write-TestBuildManifest -Manifest $testManifest -Path $TestManifestPath
Write-Host ("[MANIFEST] {0} ({1} entries, {2} built with SHA256)" -f $TestManifestPath, @($testManifest.entries).Count,
            @($testManifest.entries | Where-Object { $_.status -eq 'built' -and $_.sha256 }).Count) -ForegroundColor Cyan
Write-Host ""

# Return to original directory
Pop-Location

# --- Compute SHA256 of built driver SYS for HIL identity verification ---
# Written to build\driver-sha256.txt so the HIL job can pass it via
# HIL_EXPECTED_DRIVER_SHA256 env var to Test-DriverPreFlight.ps1.
$sysPaths = @(
    (Join-Path -Path $RepoRoot -ChildPath "build\x64\$Configuration\IntelAvbFilter\IntelAvbFilter.sys")
    (Join-Path -Path $RepoRoot -ChildPath "build\x64\$Configuration\IntelAvbFilter\IntelAvbFilter\IntelAvbFilter.sys")
)
$sysSha256 = $null
foreach ($sysPath in $sysPaths) {
    if (Test-Path $sysPath) {
        $sysSha256 = (Get-FileHash $sysPath -Algorithm SHA256).Hash
        Write-Host ""
        Write-Host "[SHA256] $sysPath" -ForegroundColor Cyan
        Write-Host "         $sysSha256" -ForegroundColor Cyan
        $sha256File = Join-Path $RepoRoot "build\driver-sha256.txt"
        "$sysSha256  $sysPath" | Set-Content -Path $sha256File -Encoding ASCII
        Write-Host "[SHA256] Written to $sha256File" -ForegroundColor Cyan
        if ($env:GITHUB_ACTIONS -eq 'true') {
            "BUILD_DRIVER_SHA256=$sysSha256" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
        }
        break
    }
}
if (-not $sysSha256) {
    if ($RequireDriverSha256) {
        Write-Host "[SHA256] ERROR: IntelAvbFilter.sys not found -- mandatory HIL build requires a built driver artifact." -ForegroundColor Red
        Write-Host "[SHA256]        Build the driver (MSBuild IntelAvbFilter.vcxproj) before calling Build-Tests.ps1 -RequireDriverSha256." -ForegroundColor Red
        exit 1
    }
    Write-Host "[SHA256] WARNING: IntelAvbFilter.sys not found in build output (driver not built in this run?)" -ForegroundColor Yellow
}

# Exit with error code if any builds failed
if ($FailCount -gt 0) {
    exit 1
}

exit 0
} finally {
    if ($BuildLockCtx.Owner) { $null = Exit-AvbHilLock -Owner $BuildLockCtx.Owner }
}
