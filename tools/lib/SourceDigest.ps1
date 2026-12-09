# SourceDigest.ps1 - deterministic digest of the build inputs of the test executables (dot-source, no side effects)
#
# Local pre-commit hardware TDD: a test binary built from an UNCOMMITTED working tree is attributable only to exactly
# that working-tree content.  Build-Tests.ps1 records this digest in test-build-manifest.json; Run-Tests-CI.ps1
# recomputes it before a Hardware* artifact runs and blocks the artifact when any build input changed after the build
# (edited, created or deleted file, different submodule revision or submodule working tree).
# GitHub Actions keeps the strict clean-commit rule; a local digest match is LOCAL evidence, never CI evidence.
#
# Inputs (relative to the repository root): tracked AND untracked-not-ignored files under $AvbBuildInputRoots, plus
# each submodule's HEAD and its tracked/untracked-not-ignored files.  File contents are hashed with `git hash-object`
# (the same clean/line-ending filters git applies), so the digest does not depend on checkout line endings.
# The build definitions are tests/Registry.json (under tests) read through tools/lib/AvbTestRegistry.ps1 (#486): the
# reader decides what Build-Tests.ps1 compiles, so it is a build input like the build script itself
# (tests/unit/ci/test_hil_binary_provenance.ps1 TEST-HILPROV-073..075).  Libraries that only lock, report exit codes or
# compute this digest do not shape a compiler command and are not inputs.  tools/diagnostics holds the source of a
# registry diagnostic tool (device_interface_test); TEST-HILPROV-076 checks that every registry build source lies under
# a root.

$AvbBuildInputRoots      = @('include', 'src', 'devices', 'tests', 'tools/build/Build-Tests.ps1', 'tools/vs_compile.ps1', 'tools/lib/AvbTestRegistry.ps1', 'tools/diagnostics')
$AvbBuildInputSubmodules = @('external/intel_avb', 'intel-ethernet-regs')

# File names are read with core.quotepath=on: git then prints every path holding a byte outside printable ASCII as a
# C-style quoted string whose non-ASCII bytes are octal escapes of the UTF-8 name, so the captured text is ASCII and
# its meaning does not depend on the session's console output encoding (#426: under code page 850 raw UTF-8 names
# were decoded wrongly and recorded as deleted).  This decodes one such line back to the file name; an unquoted line
# is returned unchanged.  Malformed quoting throws (the digest then fails closed).
function ConvertFrom-AvbGitQuotedPath {
    param([string]$Line)
    if ($Line.Length -lt 2 -or $Line[0] -ne '"' -or $Line[$Line.Length - 1] -ne '"') { return $Line }
    $s = $Line.Substring(1, $Line.Length - 2)
    $bytes = [System.Collections.Generic.List[byte]]::new()
    for ($i = 0; $i -lt $s.Length; $i++) {
        $c = [int][char]$s[$i]
        if ($c -gt 0x7E -or $c -lt 0x20) { throw "unexpected character U+$($c.ToString('X4')) in quoted git path: $Line" }
        if ($c -ne 0x5C) { $bytes.Add([byte]$c); continue }
        if (++$i -ge $s.Length) { throw "dangling escape in quoted git path: $Line" }
        $e = [string]$s[$i]
        switch -CaseSensitive ($e) {
            'a' { $bytes.Add(7) } 'b' { $bytes.Add(8) } 't' { $bytes.Add(9) } 'n' { $bytes.Add(10) }
            'v' { $bytes.Add(11) } 'f' { $bytes.Add(12) } 'r' { $bytes.Add(13) } '"' { $bytes.Add(34) } '\' { $bytes.Add(92) }
            default {
                if ($i + 2 -ge $s.Length -or $s.Substring($i, 3) -notmatch '^[0-7]{3}$') { throw "invalid escape in quoted git path: $Line" }
                $bytes.Add([Convert]::ToByte($s.Substring($i, 3), 8)); $i += 2
            }
        }
    }
    return (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes.ToArray())
}

# @{ Ok; Digest (64 hex, upper); Files; Error }.  Any git failure or missing root fails closed (Ok = $false).
function Get-AvbBuildInputDigest {
    param([string]$RepoRoot, [string[]]$Roots = $AvbBuildInputRoots, [string[]]$Submodules = $AvbBuildInputSubmodules)
    $res = @{ Ok = $false; Digest = $null; Files = 0; Error = '' }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $records = [System.Collections.Generic.List[string]]::new()
        $sets = @(@{ Root = $RepoRoot; Prefix = ''; Paths = @($Roots) })
        foreach ($sm in @($Submodules)) { $sets += @{ Root = (Join-Path $RepoRoot $sm); Prefix = ($sm.TrimEnd('/') + '/'); Paths = @('.') } }
        foreach ($s in $sets) {
            if (-not (Test-Path -LiteralPath $s.Root)) { $res.Error = "build input root missing: '$($s.Prefix)'"; return $res }
            if ($s.Prefix) {
                $global:LASTEXITCODE = $null
                $h = @(& git -C $s.Root rev-parse HEAD 2>$null)
                if ($global:LASTEXITCODE -ne 0 -or $h.Count -ne 1) { $res.Error = "submodule '$($s.Prefix)' revision unavailable"; return $res }
                $records.Add(("submodule`t{0}`t{1}" -f $s.Prefix, ([string]$h[0]).Trim()))
            }
            $global:LASTEXITCODE = $null
            $files = @(& git -C $s.Root -c core.quotepath=on ls-files -co --exclude-standard -- @($s.Paths) 2>$null)
            if ($global:LASTEXITCODE -ne 0) { $res.Error = "git ls-files failed in '$($s.Prefix)'"; return $res }
            $files = @($files | Where-Object { $_ } | ForEach-Object { ConvertFrom-AvbGitQuotedPath $_ } | Sort-Object -Unique -CaseSensitive)
            $present = [System.Collections.Generic.List[string]]::new()
            foreach ($f in $files) {
                if (Test-Path -LiteralPath (Join-Path $s.Root $f) -PathType Leaf) { $present.Add($f) }
                else { $records.Add(("{0}{1}`tdeleted" -f $s.Prefix, $f)) }
            }
            # Paths go as arguments in chunks, never via stdin: PowerShell may prepend a BOM to piped native input
            # (session $OutputEncoding), which corrupts the first path.
            for ($c = 0; $c -lt $present.Count; $c += 100) {
                $chunk = @($present.GetRange($c, [Math]::Min(100, $present.Count - $c)))
                $global:LASTEXITCODE = $null
                $hashes = @(& git -C $s.Root hash-object -- @chunk 2>$null)
                if ($global:LASTEXITCODE -ne 0 -or $hashes.Count -ne $chunk.Count) {
                    $res.Error = "git hash-object failed in '$($s.Prefix)' ($($hashes.Count) of $($chunk.Count) files)"; return $res
                }
                for ($i = 0; $i -lt $chunk.Count; $i++) { $records.Add(("{0}{1}`t{2}" -f $s.Prefix, $chunk[$i], ([string]$hashes[$i]).Trim())) }
            }
        }
        $sorted = [string[]]$records.ToArray()
        [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($sorted -join "`n"))
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { $res.Digest = ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '') } finally { $sha.Dispose() }
        $res.Files = $sorted.Count
        $res.Ok = $true
    } catch {
        $res.Error = "build input digest failed: $($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = $prevEap
    }
    return $res
}
