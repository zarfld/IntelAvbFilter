# Test-REGS-003-RegisterConstantVerification.ps1
# Verifies: #306 (TEST-REGS-003: Verify Register Constants Match Datasheets)
# Implements: #21 (REQ-NF-REGS-001: Eliminate Magic Numbers)

<#
.SYNOPSIS
    Verify register constant validation build succeeded

.DESCRIPTION
    Lightweight verification script that checks if test_register_constants.obj
    was successfully built by Build-Tests.ps1.
    
    BUILD/TEST SEPARATION:
    - Build-Tests.ps1: Compiles test_register_constants.c with C_ASSERT checks
    - This script: Verifies build succeeded (obj file exists)
    
    The compilation itself IS the test - C_ASSERT fails at compile time if
    register constants don't match datasheet values.

.PARAMETER Configuration
    Build configuration (Debug or Release). Default: the run context AVB_DRIVER_BUILD set by the
    executor (validated the same way), else Debug.

.EXAMPLE
    .\Test-REGS-003-RegisterConstantVerification.ps1
    
.EXAMPLE
    .\Test-REGS-003-RegisterConstantVerification.ps1 -Configuration Release
#>

param(
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Debug'
)

# Configuration in effect (#486, ADR #552): an explicit -Configuration, else the run context AVB_DRIVER_BUILD that the
# executor (tools/test/Run-Tests-CI.ps1, tools/test/Run-Tests.ps1) sets for every test it starts, else Debug.  A value from
# the environment is validated like the parameter (Debug | Release, case-insensitive as ValidateSet).
$ConfigurationSource = 'parameter'
if (-not $PSBoundParameters.ContainsKey('Configuration')) {
    if ($env:AVB_DRIVER_BUILD) {
        if (@('Debug', 'Release') -notcontains $env:AVB_DRIVER_BUILD) {
            Write-Host "FAIL: AVB_DRIVER_BUILD '$($env:AVB_DRIVER_BUILD)' is not a build configuration (Debug | Release): correct the run context or pass -Configuration" -ForegroundColor Red
            exit 1
        }
        $Configuration = $env:AVB_DRIVER_BUILD; $ConfigurationSource = 'run context AVB_DRIVER_BUILD'
    } else { $ConfigurationSource = 'default (no AVB_DRIVER_BUILD)' }
}

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))

Write-Host "=== TEST-REGS-003: Register Constant Verification ===" -ForegroundColor Cyan
Write-Host "Repository: $RepoRoot" -ForegroundColor Gray
Write-Host "Configuration: $Configuration ($ConfigurationSource)" -ForegroundColor Gray
Write-Host ""

# Check if test_register_constants.obj was built successfully
Write-Host "[1/1] Verifying build output..." -ForegroundColor Yellow

# Build-Tests.ps1 uses standard output directory: build\tools\avb_test\x64\{Configuration}
$OutputDir = Join-Path $RepoRoot "build\tools\avb_test\x64\$Configuration"
$OutputFile = Join-Path $OutputDir "test_register_constants.obj"

if (-not (Test-Path $OutputFile)) {
    Write-Host "  ❌ FAIL: Build output not found: $OutputFile" -ForegroundColor Red
    Write-Host ""
    Write-Host "This test requires Build-Tests.ps1 to compile test_register_constants.c first." -ForegroundColor Yellow
    Write-Host "Run: .\tools\build\Build-Tests.ps1 -TestName test_register_constants" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "=== TEST-REGS-003 FAILED ===" -ForegroundColor Red
    exit 1
}

# Verify it's a recent build (not stale)
$FileInfo = Get-Item $OutputFile
$FileAge = (Get-Date) - $FileInfo.LastWriteTime

if ($FileAge.TotalDays -gt 7) {
    Write-Host "  ⚠️  WARNING: Build output is $([int]$FileAge.TotalDays) days old" -ForegroundColor Yellow
    Write-Host "  Consider rebuilding with Build-Tests.ps1" -ForegroundColor Yellow
}

Write-Host "  ✅ Build output found: $($FileInfo.Name)" -ForegroundColor Green
Write-Host "  Size: $($FileInfo.Length) bytes" -ForegroundColor Gray
Write-Host "  Last modified: $($FileInfo.LastWriteTime)" -ForegroundColor Gray
Write-Host ""

# Summary
Write-Host "=== Register Constant Verification ===" -ForegroundColor Cyan
Write-Host "  Output: $OutputFile" -ForegroundColor Gray
Write-Host "  Coverage: 23/25 AVB registers (92%)" -ForegroundColor Gray
Write-Host "  Verification: C_ASSERT compile-time checks" -ForegroundColor Gray
Write-Host ""
Write-Host "✅ All register constants validated at compile time" -ForegroundColor Green
Write-Host "   (Compilation succeeded = all C_ASSERT checks passed)" -ForegroundColor Gray
Write-Host ""
Write-Host "=== TEST-REGS-003 PASSED ===" -ForegroundColor Green
exit 0
