# ArtifactProvenance.ps1 - build provenance of a test artifact: the test build manifest, the source identity of the
# checkout and the Run/Block decision before an artifact executes (dot-source, no side effects)
#
# Moved unchanged from tools/test/Run-Tests-CI.ps1 (#486, ADR #552) so that every entry point decides provenance the same
# way; tests/unit/ci/test_hil_binary_provenance.ps1 (TEST-HILPROV-077: decision and diagnostic per manifest state,
# TEST-HILPROV-078: this location).  Needs tools/lib/NativeExit.ps1 (exit codes) and tools/lib/SourceDigest.ps1
# (build-input digest), dot-sourced by the caller.  Get-AvbSourceIdentity and Test-AvbHilNeedsProvenance read
# $script:repoRoot and $script:IsSandbox of the dot-sourcing script.

# ---------------------------------------------------------------------------------------------------------
# Build provenance (#328 investigation F23: a stale 8-April binary of a Disabled build entry was executed as
# "ReadOnly" during a state-integrity HALT and changed I226 TSN state).
# In a Hardware* suite an artifact executes only if tools/build/Build-Tests.ps1's test-build-manifest.json for
# THIS configuration records it as `built` by an enabled entry and its SHA256 matches.  Checked after the
# artifact is found and BEFORE the safety class / HALT rules; the artifact is never executed to decide.
# Repository-tracked ps1 tests run from source and are exempt; every other artifact (test exe, ps1 outside the
# repository, sandbox fake) needs a manifest record.  This is a correctness/provenance check, not a security
# boundary against malicious repository code (runner trust boundary: investigations/hil-runner-trust-boundary).
# ---------------------------------------------------------------------------------------------------------
function Get-AvbManifestProp {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object.PSObject.Properties[$Name]) { return $Object.$Name }
    return $null
}

function Read-AvbBuildManifest {
    param([string]$Path, [string]$Configuration)
    $res = @{ Ok = $false; Error = ''; ByArtifact = @{}; ByName = @{}; Path = $Path; Revision = $null }
    if (-not (Test-Path -LiteralPath $Path)) {
        $res.Error = "test build manifest not found: $Path (build with tools/build/Build-Tests.ps1 -Configuration $Configuration)"
        return $res
    }
    try { $m = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json }
    catch { $res.Error = "test build manifest unreadable: $Path ($($_.Exception.Message))"; return $res }
    if ((Get-AvbManifestProp $m 'schemaVersion') -ne 1 -or $null -eq (Get-AvbManifestProp $m 'entries')) {
        $res.Error = "test build manifest has an unsupported schema: $Path"
        return $res
    }
    $mCfg = Get-AvbManifestProp $m 'configuration'
    if ($mCfg -ne $Configuration) {
        $res.Error = "test build manifest is for configuration '$mCfg' but this run is '$Configuration': $Path"
        return $res
    }
    $ambiguous = @()
    foreach ($e in @(Get-AvbManifestProp $m 'entries')) {
        $a = [string](Get-AvbManifestProp $e 'artifact')
        if (-not $a) { continue }
        $k = $a.ToLowerInvariant()
        if ($res.ByArtifact.ContainsKey($k)) { $ambiguous += $k } else { $res.ByArtifact[$k] = $e }
        $nm = [string](Get-AvbManifestProp $e 'name')
        if ($nm) { $res.ByName[$nm] = $e }   # entry name -> artifact (Resolve-AvbHilArtifactName); authorization stays ByArtifact
    }
    foreach ($k in $ambiguous) { $res.ByArtifact[$k] = $null }   # recorded by two entries -> never authorized
    $res.Ok = $true
    return $res
}

# Source identity of the checkout under test, computed once per suite: @{ Ok; Revision; Dirty; Mode; Digest; DigestError; Error }.
# Dirty = tracked modifications.  Mode 'ci' (GitHub Actions: clean authorized commit only) or 'local' (operator runs:
# the build-input digest, tools/lib/SourceDigest.ps1, also covers untracked inputs and attributes uncommitted builds).
# Sandbox runs take it from AVB_TEST_SANDBOX_SOURCE_REVISION / _DIRTY ('0' | '1') / _MODE (default 'ci') / _DIGEST;
# the variables are ignored otherwise.
function Get-AvbSourceIdentity {
    $res = @{ Ok = $false; Revision = $null; Dirty = $null; Mode = 'ci'; Digest = $null; DigestError = ''; Error = '' }
    if ($script:IsSandbox) {
        if (-not $env:AVB_TEST_SANDBOX_SOURCE_REVISION -or $env:AVB_TEST_SANDBOX_SOURCE_DIRTY -notmatch '^[01]$') {
            $res.Error = 'sandbox source identity not provided (AVB_TEST_SANDBOX_SOURCE_REVISION / _DIRTY)'
            return $res
        }
        $res.Revision = $env:AVB_TEST_SANDBOX_SOURCE_REVISION
        $res.Dirty = ($env:AVB_TEST_SANDBOX_SOURCE_DIRTY -eq '1')
        if ($env:AVB_TEST_SANDBOX_SOURCE_MODE -eq 'local') { $res.Mode = 'local' }
        if ($env:AVB_TEST_SANDBOX_SOURCE_DIGEST) { $res.Digest = $env:AVB_TEST_SANDBOX_SOURCE_DIGEST } else { $res.DigestError = 'sandbox digest not provided' }
        $res.Ok = $true
        return $res
    }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        Reset-AvbExitCode
        $rev = & git -C $script:repoRoot rev-parse HEAD 2>$null
        if (-not (Test-AvbExitSuccess (Get-AvbExitCode)) -or -not $rev) { $res.Error = 'git rev-parse HEAD failed'; return $res }
        Reset-AvbExitCode
        $st = & git -C $script:repoRoot status --porcelain --untracked-files=no 2>$null
        if (-not (Test-AvbExitSuccess (Get-AvbExitCode))) { $res.Error = 'git status failed'; return $res }
        $res.Revision = ([string]$rev).Trim()
        $res.Dirty = [bool]$st
        if ($env:GITHUB_ACTIONS -ne 'true') {
            $res.Mode = 'local'
            $d = Get-AvbBuildInputDigest -RepoRoot $script:repoRoot
            if ($d.Ok) { $res.Digest = $d.Digest } else { $res.DigestError = $d.Error }
        }
        # Under GitHub Actions the checkout must be exactly the authorized commit.  .github/workflows/hil.yml runs on
        # workflow_run, where GITHUB_SHA is the default-branch tip, not the CI run that was verified; it passes the
        # authorized upstream head_sha as AVB_HIL_EXPECTED_REVISION, and a workflow_run without it fails closed.
        if ($env:GITHUB_ACTIONS -eq 'true') {
            $expected = $env:GITHUB_SHA
            $what = 'GITHUB_SHA'
            if ($env:AVB_HIL_EXPECTED_REVISION -or $env:GITHUB_EVENT_NAME -eq 'workflow_run') {
                $expected = $env:AVB_HIL_EXPECTED_REVISION
                $what = 'AVB_HIL_EXPECTED_REVISION'
                if ([string]$expected -cnotmatch '^[0-9a-f]{40}$') {
                    $res.Error = "AVB_HIL_EXPECTED_REVISION '$expected' is not a 40-hex commit id (required for workflow_run)"
                    return $res
                }
            }
            if ($expected -and $res.Revision -cne $expected) {
                $res.Error = "checked-out HEAD $($res.Revision) is not the authorized commit $what=$expected"
                return $res
            }
        }
        $res.Ok = $true
    } catch {
        $res.Error = "git unavailable: $($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = $prevEap
    }
    return $res
}

# Pure decision on an existing artifact: 'Run' | 'Block' (+ Reason).
# A matching SHA256 is necessary but never sufficient.  CI (GitHub Actions, the default): the artifact must have been
# built from the clean, committed revision that is checked out now, and the checkout must still be clean.  Local
# operator runs ($Source.Mode 'local'): the artifact must have been built at the same HEAD from EXACTLY the current
# build inputs (build-input digest, tools/lib/SourceDigest.ps1) - uncommitted changes are allowed, any change after
# the build blocks.  Local evidence is never clean-commit CI evidence.
function Get-AvbHilProvenanceDecision {
    param([string]$ArtifactPath, $Manifest, $Source)
    if (-not $Manifest.Ok) { return @{ Action = 'Block'; Reason = $Manifest.Error } }
    if ($null -eq $Source -or -not $Source.Ok) {
        return @{ Action = 'Block'; Reason = "current source revision unavailable ($(if ($Source) { $Source.Error } else { 'not computed' })); artifacts cannot be attributed" }
    }
    $localMode = ($Source.ContainsKey('Mode') -and $Source.Mode -eq 'local')
    if ($Source.Dirty -and -not $localMode) {
        return @{ Action = 'Block'; Reason = "checkout $($Source.Revision) has uncommitted tracked changes; test binaries cannot be attributed to a source revision" }
    }
    $leaf = [System.IO.Path]::GetFileName($ArtifactPath)
    $k = $leaf.ToLowerInvariant()
    if (-not $Manifest.ByArtifact.ContainsKey($k)) {
        return @{ Action = 'Block'; Reason = "artifact '$leaf' is not recorded in the test build manifest (not produced by the current build)" }
    }
    $e = $Manifest.ByArtifact[$k]
    if ($null -eq $e) { return @{ Action = 'Block'; Reason = "artifact '$leaf' is recorded by more than one build entry (ambiguous)" } }
    $name   = Get-AvbManifestProp $e 'name'
    $reason = Get-AvbManifestProp $e 'reason'
    if ((Get-AvbManifestProp $e 'enabled') -ne $true) {
        return @{ Action = 'Block'; Reason = "build entry '$name' is Disabled ($reason); artifact '$leaf' is a leftover" }
    }
    $status = Get-AvbManifestProp $e 'status'
    if ($status -ne 'built') {
        return @{ Action = 'Block'; Reason = "build entry '$name' status is '$status' ($reason); artifact '$leaf' was not produced by the current build" }
    }
    $sha = [string](Get-AvbManifestProp $e 'sha256')
    if (-not $sha) { return @{ Action = 'Block'; Reason = "build entry '$name' records no SHA256 for '$leaf'" } }
    $bRev = [string](Get-AvbManifestProp $e 'sourceRevision')
    if ($localMode) {
        $bDigest = [string](Get-AvbManifestProp $e 'sourceDigest')
        if (-not $bDigest) {
            return @{ Action = 'Block'; Reason = "artifact '$leaf' has no build-input digest in the manifest (rebuild with tools/build/Build-Tests.ps1)" }
        }
        if (-not $Source.Digest) {
            return @{ Action = 'Block'; Reason = "current build-input digest unavailable ($($Source.DigestError)); artifact '$leaf' cannot be attributed" }
        }
        if ($bDigest -ne $Source.Digest) {
            return @{ Action = 'Block'; Reason = "build inputs changed after artifact '$leaf' was built (digest $bDigest at build, $($Source.Digest) now); rebuild before testing" }
        }
    } elseif ((Get-AvbManifestProp $e 'sourceDirty') -ne $false) {
        return @{ Action = 'Block'; Reason = "artifact '$leaf' was built from an uncommitted or unknown source state (revision '$bRev')" }
    }
    if (-not $bRev -or $bRev -ne $Source.Revision) {
        return @{ Action = 'Block'; Reason = "artifact '$leaf' was built from revision '$bRev' but the checkout is '$($Source.Revision)'" }
    }
    $actual = (Get-FileHash -LiteralPath $ArtifactPath -Algorithm SHA256).Hash
    if ($actual -ne $sha.ToUpperInvariant()) {
        return @{ Action = 'Block'; Reason = "SHA256 mismatch for '$leaf': artifact $actual, manifest $sha" }
    }
    return @{ Action = 'Run'; Reason = '' }
}

function Test-AvbHilNeedsProvenance {
    param([string]$Entry, [string]$ArtifactPath)
    if (-not $Entry.StartsWith('ps1:')) { return $true }
    $root = [System.IO.Path]::GetFullPath($script:repoRoot).TrimEnd('\') + '\'
    return (-not [System.IO.Path]::GetFullPath($ArtifactPath).StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase))
}
