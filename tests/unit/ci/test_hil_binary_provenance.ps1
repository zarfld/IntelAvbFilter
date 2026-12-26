# test_hil_binary_provenance.ps1
# TEST-HILPROV-*: Run-Tests-CI.ps1 must dispatch only artifacts produced and authorized by the CURRENT build,
# and Build-Tests.ps1 must record that authorization truthfully (#328 investigation F23).
#
# Incident (2026-10-20 09:14:39): build\tools\avb_test\x64\Debug\test_tsn_ioctl_handlers.exe was an 8-April
# binary whose Build-Tests entry is `Disabled = $true`; the runner found it with Test-Path only, classified it
# ReadOnly and executed it during a state-integrity HALT, where it issued SETUP_TAS / SETUP_FP / SETUP_PTM.
#
# Contract under test:
#   Build-Tests.ps1 writes build\tools\avb_test\x64\<Config>\test-build-manifest.json (schemaVersion 1):
#     one entry per build entry, sorted by name: enabled + prerequisites, the outcome of this run
#     (built | disabled | skipped | failed | not-built), the artifact name and - only for artifacts this run
#     produced - their SHA256; written atomically; deterministic.
#   Run-Tests-CI.ps1, in Hardware* suites, executes an artifact (test exe, ps1 outside the repository, sandbox
#     fake) only if the manifest exists for this configuration, records the artifact as `built` by an enabled
#     entry, the artifact's SHA256 matches, the entry was built from a clean committed revision equal to the
#     checked-out HEAD and the checkout has no tracked changes (no carry-over of earlier build records; a matching
#     hash is never sufficient on its own); otherwise BLOCKED (TC-SAFETY-GATE-002), a failure in JUnit and a
#     nonzero suite result.  Checked before the safety class and HALT rules.  Modification time is never used.
#     Repository-tracked ps1 tests (run from source) and hosted Unit/Integration suites are not affected.
#
# Layers: static checks of the real repository; unit tests of the real functions (extracted from the scripts
# by AST, run against synthetic .exe files that are never executed); behavioral runs of a sandboxed runner copy
# (AVB_TEST_SANDBOX=1: adapter state from JSON, device health stubbed, only ps1 fakes outside the repository
# may execute - the same technique as tests/unit/ioctl/test_hil_safety_gate.ps1).  Nothing here opens
# \\.\IntelAvbFilter, queries PnP, touches services/adapters, or writes repository logs.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$RunCIPath = Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'
$ExecLibPath = Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1'   # the executor of both runners (#486)
$BuildPath = Join-Path $RepoRoot 'tools\build\Build-Tests.ps1'

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-HILPROV: HIL dispatch requires current-build artifact provenance" -ForegroundColor Cyan

$Tmp = Join-Path $env:TEMP ("hilprov_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

# ---------------------------------------------------------------------------------------------------------
# Static (real repository)
# ---------------------------------------------------------------------------------------------------------
$ast = [System.Management.Automation.Language.Parser]::ParseFile($ExecLibPath, [ref]$null, [ref]$null)   # the runners' code (#486)
# Suite entries: tests/Registry.json through the shared reader and its suite selection (#486, ADR #552), per declared
# suite (a derived suite such as All adds nothing); the documentation-only HardwareDependentTests set from the registry's
# informationalMemberships, in its order (#486: the runner keeps no copy).
. (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
$SuiteRegistryRead = Read-AvbTestRegistry
$suiteRegProblems = @(foreach ($k in @($SuiteRegistryRead.Problems.Keys)) { foreach ($m in @($SuiteRegistryRead.Problems[$k])) { "${k}: $m" } })
if ($suiteRegProblems.Count) { Write-Host "[FAIL] TEST-HILPROV: test registry $($SuiteRegistryRead.Path) is invalid: $($suiteRegProblems -join '; ')" -ForegroundColor Red; exit 1 }
$hdtRows = @(foreach ($p in @($SuiteRegistryRead.Registry.programs)) { foreach ($v in @($p.invocations)) { foreach ($m in @($v.informationalMemberships)) {
    if ($null -ne $m -and [string]$m.setId -ceq 'HardwareDependentTests') { [pscustomobject]@{ Order = [long]$m.order; Entry = [string]$v.runnerKey } } } } })
$suiteLists = [ordered]@{ HardwareDependentTests = @($hdtRows | Sort-Object Order | ForEach-Object { $_.Entry }) }
foreach ($s in @($SuiteRegistryRead.Registry.suites)) {
    if ($s.PSObject.Properties['derivedFrom'] -and $null -ne $s.derivedFrom) { continue }
    $suiteLists[[string]$s.id] = @((Get-AvbTestSuiteSelection -Registry $SuiteRegistryRead.Registry -Suite ([string]$s.id)).Scheduled)
}
$suiteEntries = @{}
foreach ($n in $suiteLists.Keys) {
    foreach ($e in $suiteLists[$n]) {
        if ($e.StartsWith('ps1:')) { continue }
        $bin = ($e -split '\s+', 2)[0] -replace '\.exe$', ''
        if (-not $suiteEntries.ContainsKey($bin)) { $suiteEntries[$bin] = @() }
        $suiteEntries[$bin] += $n
    }
}
# Safety classes: executionPolicy.safetyClass through the shared reader - the table the runner applies (#486).
$registry = Get-AvbTestPolicyTable -Registry $SuiteRegistryRead.Registry -Table SafetyClass

# Statically disabled build targets (output name -> build target), from the registry build definitions Build-Tests.ps1
# builds (#486, ADR #552).
. (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
$RegistryRead = Read-AvbTestRegistry
$regProblems = @(foreach ($k in @($RegistryRead.Problems.Keys)) { foreach ($m in @($RegistryRead.Problems[$k])) { "${k}: $m" } })
if ($regProblems.Count -gt 0) { Write-Host "[FAIL] TEST-HILPROV: test registry $($RegistryRead.Path) is invalid: $($regProblems -join '; ')" -ForegroundColor Red; exit 1 }
$staticDisabled = @{}
foreach ($p in @($RegistryRead.Registry.programs)) {
    if ([string]$p.kind -cne 'executable') { continue }
    foreach ($t in @($p.build.targets)) {
        $bp = $t.properties; $nm = [string]$bp.Name; $out = $nm
        $o = $bp.PSObject.Properties['Output']; if ($o) { $out = [System.IO.Path]::GetFileNameWithoutExtension([string]$o.Value) }
        $d = $bp.PSObject.Properties['Disabled']
        if ($d -and $d.Value -eq $true) { $staticDisabled[$out] = $nm }
    }
}
$disabledListed = @($staticDisabled.Keys | Where-Object { $suiteEntries.ContainsKey($_) } | Sort-Object |
                    ForEach-Object { "{0} (listed in {1})" -f $_, (($suiteEntries[$_] | Sort-Object -Unique) -join ',') })
tc_check 'TEST-HILPROV-010-no-suite-entry-resolves-to-a-disabled-build-entry' ($staticDisabled.Count -gt 0 -and $disabledListed.Count -eq 0) `
    ("statically Disabled yet dispatchable: {0}" -f ($disabledListed -join '; '))
# 011 (lists authoritative, Q 2026-10-22): the listed test_tsn_ioctl_handlers is classified (HILGATE-001) but never again
# as ReadOnly/Init/Mutating:Target - #328 F23: as ReadOnly its stale binary issued SETUP_TAS/FP/PTM; the UM variant stays
# Mutating.  No hazard hold (Q 2026-11-22): the runner keeps no hold table, so a listed entry is never held at dispatch.
$hhLine = [regex]::Match([System.IO.File]::ReadAllText($RunCIPath) + [System.IO.File]::ReadAllText($ExecLibPath), '(?m)^\s*\$(script:)?(HilHazardHolds|Hold\d+\w*)\s*=')
tc_check 'TEST-HILPROV-011-tsn-placeholder-never-readonly-class-no-hazard-hold-um-variant-stays-mutating' `
    (($registry.ContainsKey('test_tsn_ioctl_handlers') -and $registry['test_tsn_ioctl_handlers'] -notin @('ReadOnly', 'Init', 'Mutating:Target')) -and -not $hhLine.Success -and
     ($registry['test_tsn_ioctl_handlers_um'] -eq 'Mutating')) `
    ("registry: test_tsn_ioctl_handlers={0}; test_tsn_ioctl_handlers_um={1}; hazard-hold table in the runner: {2}" -f $(if ($registry.ContainsKey('test_tsn_ioctl_handlers')) { $registry['test_tsn_ioctl_handlers'] } else { '<absent>' }), $registry['test_tsn_ioctl_handlers_um'], $(if ($hhLine.Success) { "present (line text '$($hhLine.Value.Trim())')" } else { 'absent' }))
$self = 'ps1:tests/unit/ci/test_hil_binary_provenance.ps1'
tc_check 'TEST-HILPROV-012-registered-in-hosted-unit-suite' ((@((Get-AvbTestSuiteSelection -Registry $SuiteRegistryRead.Registry -Suite 'Unit').Scheduled) -contains $self) -and (Test-Path -LiteralPath (Join-Path $RepoRoot 'tests\unit\ci\test_hil_binary_provenance.ps1'))) `
    "$self not scheduled in the Unit suite of tests/Registry.json"

# Informational only (machine state, not a verdict): disabled-entry binaries present in local build output
foreach ($cfg in 'Debug', 'Release') {
    $dir = Join-Path $RepoRoot "build\tools\avb_test\x64\$cfg"
    foreach ($stem in $staticDisabled.Keys) {
        $p = Join-Path $dir "$stem.exe"
        if (Test-Path -LiteralPath $p) {
            $fi = Get-Item -LiteralPath $p
            Write-Host ("  [INFO] local leftover of Disabled entry: {0} ({1} B, written {2:yyyy-MM-dd HH:mm}) - not dispatchable without a manifest record" -f $p, $fi.Length, $fi.LastWriteTime) -ForegroundColor Yellow
        }
    }
}

# ---------------------------------------------------------------------------------------------------------
# Unit: real functions extracted by AST, the runner's provenance functions from their library tools/lib/ArtifactProvenance.ps1
# (never executes Build-Tests.ps1 or Run-Tests-CI.ps1 of this checkout; the
# isolated-checkout cases TEST-HILPROV-073..075 run a byte copy of Build-Tests.ps1 in a throw-away repository)
# ---------------------------------------------------------------------------------------------------------
function Get-FunctionText([string]$Path, [string[]]$Names) {
    $a = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
    $txt = ''
    foreach ($n in $Names) {
        $f = $a.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n }, $false)
        if ($null -eq $f) { throw "function $n not found in $Path" }
        $txt += $f.Extent.Text + "`n"
    }
    return $txt
}
$fnMissing = ''
try {
    . ([scriptblock]::Create((Get-FunctionText $BuildPath @('Get-TestBuildArtifactName', 'New-TestBuildManifest', 'Write-TestBuildManifest'))))
    . (Join-Path $RepoRoot 'tools\lib\NativeExit.ps1')   # the runner's exit-code library (used by Get-AvbSourceIdentity)
    . (Join-Path $RepoRoot 'tools\lib\SourceDigest.ps1') # build-input digest (local pre-commit provenance)
    . (Join-Path $RepoRoot 'tools\lib\ArtifactProvenance.ps1')   # the runner's provenance library (#486; was extracted from Run-Tests-CI.ps1)
} catch { $fnMissing = $_.Exception.Message }
tc_check 'TEST-HILPROV-019-provenance-functions-present' ($fnMissing -eq '') $fnMissing
# 078 (#486, ADR #552): one provenance implementation for every entry point - tools/lib/ArtifactProvenance.ps1 defines the
# five functions; the executor of both runners (tools/lib/AvbTestExecution.ps1) dot-sources that library, and neither it
# nor Run-Tests-CI.ps1 defines any of them (static: syntax trees).
$provFns = @('Get-AvbManifestProp', 'Read-AvbBuildManifest', 'Get-AvbHilProvenanceDecision', 'Test-AvbHilNeedsProvenance', 'Get-AvbSourceIdentity')
$provLib = Join-Path $RepoRoot 'tools\lib\ArtifactProvenance.ps1'
$provLibDefs = if (Test-Path -LiteralPath $provLib) {
    @(([System.Management.Automation.Language.Parser]::ParseFile($provLib, [ref]$null, [ref]$null)).FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false) | ForEach-Object { $_.Name })
} else { @() }
$ciRunnerAst = [System.Management.Automation.Language.Parser]::ParseFile($RunCIPath, [ref]$null, [ref]$null)
$provCiDefs = @(@($ast, $ciRunnerAst) | ForEach-Object { $_.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $provFns -contains $x.Name }, $true) } | ForEach-Object { $_.Name })
$provCiDot = [regex]::IsMatch([System.IO.File]::ReadAllText($ExecLibPath), "(?m)^\.\s*\(Join-Path \`$PSScriptRoot 'ArtifactProvenance\.ps1'\)")
$provLibMissing = @($provFns | Where-Object { $provLibDefs -notcontains $_ })
tc_check 'TEST-HILPROV-078-provenance-functions-live-in-the-shared-library-and-nowhere-in-the-ci-runner' `
    ($provLibMissing.Count -eq 0 -and $provCiDefs.Count -eq 0 -and $provCiDot) `
    ("missing in tools/lib/ArtifactProvenance.ps1: [{0}]; defined in the executor or Run-Tests-CI.ps1: [{1}]; executor dot-sources the library: {2}" -f ($provLibMissing -join ','), ($provCiDefs -join ','), $provCiDot)

if ($fnMissing -eq '') {
    $U = Join-Path $Tmp 'unit'; New-Item -ItemType Directory -Path $U -Force | Out-Null
    function New-SynthExe([string]$Name, [string]$Content) { $p = Join-Path $U $Name; Set-Content -LiteralPath $p -Value $Content -Encoding ASCII; return $p }
    $exeBuilt   = New-SynthExe 't_built.exe'   'MZ synthetic built'
    $exeStaleF  = New-SynthExe 't_failed.exe'  'MZ stale leftover of a failed entry'
    $exeStaleD  = New-SynthExe 't_disabled.exe' 'MZ stale leftover of a disabled entry'
    $tests = @(
        @{ Name = 't_disabled'; Type = 'cl'; Output = 't_disabled.exe'; Disabled = $true },
        @{ Name = 't_built';    Type = 'cl'; Output = 't_built.exe' },
        @{ Name = 't_failed';   Type = 'cl'; Output = 't_failed.exe' },
        @{ Name = 't_prereq';   Type = 'cl'; Output = 't_prereq.exe'; Disabled = $true; DisabledReason = 'prerequisite missing: Npcap SDK not found at C:\npcap-sdk-1.16' },
        @{ Name = 't_skipped';  Type = 'nmake'; Makefile = 'x.mak' },
        @{ Name = 't_nmake';    Type = 'nmake'; Makefile = 'y.mak' },
        @{ Name = 't_vanished'; Type = 'cl'; Output = 't_vanished.exe' },
        @{ Name = 't_carry';    Type = 'cl'; Output = 't_carry.exe' },
        @{ Name = 't_nowdis';   Type = 'cl'; Output = 't_nowdis.exe'; Disabled = $true }
    )
    $outcomes = @{
        't_disabled' = @{ Status = 'disabled'; Reason = 'entry is Disabled in Build-Tests.ps1'; OutputPath = $null }
        't_built'    = @{ Status = 'built';  Reason = ''; OutputPath = $exeBuilt }
        't_failed'   = @{ Status = 'failed'; Reason = 'compiler exit code 2 or output missing'; OutputPath = $null }
        't_prereq'   = @{ Status = 'disabled'; Reason = 'prerequisite missing: Npcap SDK not found at C:\npcap-sdk-1.16'; OutputPath = $null }
        't_skipped'  = @{ Status = 'skipped'; Reason = 'VS dev shell not initialized (nmake not invoked)'; OutputPath = $null }
        't_nmake'    = @{ Status = 'built'; Reason = ''; OutputPath = $null }
        't_vanished' = @{ Status = 'built'; Reason = ''; OutputPath = (Join-Path $U 't_vanished.exe') }
    }   # t_carry, t_nowdis: not selected in this run (-TestName) although an earlier run built them
    $m = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $tests -Outcomes $outcomes -SourceRevision 'rev-now' -SourceDirty $false
    $byName = @{}; foreach ($e in @($m.entries)) { $byName[$e.name] = $e }
    function Show-E($e) { return ("status={0} enabled={1} artifact={2} sha={3} reason={4}" -f $e.status, $e.enabled, $e.artifact, $e.sha256, $e.reason) }

    $eb = $byName['t_built']
    tc_check 'TEST-HILPROV-020-built-entry-records-artifact-and-sha256' `
        (($eb.status -eq 'built') -and $eb.enabled -and ($eb.artifact -eq 't_built.exe') -and ($eb.sha256 -eq (Get-FileHash -LiteralPath $exeBuilt -Algorithm SHA256).Hash) -and ($eb.sourceRevision -eq 'rev-now')) (Show-E $eb)
    $ef = $byName['t_failed']
    tc_check 'TEST-HILPROV-021-failed-build-never-hashes-a-leftover-executable' (($ef.status -eq 'failed') -and ($null -eq $ef.sha256) -and ($ef.artifact -eq 't_failed.exe')) (Show-E $ef)
    $ed = $byName['t_disabled']
    tc_check 'TEST-HILPROV-022-disabled-entry-with-stale-exe-is-recorded-disabled-without-sha' (($ed.status -eq 'disabled') -and (-not $ed.enabled) -and ($null -eq $ed.sha256)) (Show-E $ed)
    $ep = $byName['t_prereq']
    tc_check 'TEST-HILPROV-023-runtime-prerequisite-is-recorded' (($ep.status -eq 'disabled') -and ($ep.prerequisites -match 'Npcap SDK') -and (-not $ep.enabled)) (Show-E $ep)
    $es = $byName['t_skipped']
    tc_check 'TEST-HILPROV-024-skipped-build-claims-nothing' (($es.status -eq 'skipped') -and ($null -eq $es.sha256)) (Show-E $es)
    $en = $byName['t_nmake']
    tc_check 'TEST-HILPROV-025-build-without-declared-artifact-is-not-dispatchable' (($en.status -eq 'built') -and ($null -eq $en.artifact) -and ($null -eq $en.sha256)) (Show-E $en)
    $ev = $byName['t_vanished']
    tc_check 'TEST-HILPROV-026-reported-success-without-artifact-is-failed' (($ev.status -eq 'failed') -and ($null -eq $ev.sha256)) (Show-E $ev)
    $ec = $byName['t_carry']; $ew = $byName['t_nowdis']
    $bmParams = @((Get-Command New-TestBuildManifest).Parameters.Keys)
    tc_check 'TEST-HILPROV-027-records-of-earlier-runs-are-never-carried-over' `
        (($ec.status -eq 'not-built') -and ($null -eq $ec.sha256) -and ($ec.reason -match 'never carried over') -and
         ($ew.status -eq 'disabled') -and ($null -eq $ew.sha256) -and ($bmParams -notcontains 'Previous')) `
        ("not-selected: {0} | disabled: {1} | params: {2}" -f (Show-E $ec), (Show-E $ew), ($bmParams -join ','))
    $rev = @($tests[($tests.Count - 1)..0])
    $m2 = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $rev -Outcomes $outcomes -SourceRevision 'rev-now' -SourceDirty $false
    $j1 = $m | ConvertTo-Json -Depth 6; $j2 = $m2 | ConvertTo-Json -Depth 6
    $names = @($m.entries | ForEach-Object { $_.name })
    tc_check 'TEST-HILPROV-028-manifest-is-deterministic-and-sorted' (($j1 -ceq $j2) -and (($names -join ',') -eq ((@($names | Sort-Object)) -join ','))) `
        ("equal={0}; order={1}" -f ($j1 -ceq $j2), ($names -join ','))
    $mp = Join-Path $U 'test-build-manifest.json'
    Set-Content -LiteralPath $mp -Value '{"old":true}' -Encoding ASCII
    Write-TestBuildManifest -Manifest $m -Path $mp
    $back = Get-Content -LiteralPath $mp -Raw | ConvertFrom-Json
    $left = @(Get-ChildItem -LiteralPath $U -Filter 'test-build-manifest.json.tmp-*')
    Remove-Item -LiteralPath $mp -Force
    Write-TestBuildManifest -Manifest $m -Path $mp
    tc_check 'TEST-HILPROV-029-atomic-write-replaces-and-creates-without-temp-leftovers' `
        (($back.schemaVersion -eq 1) -and (@($back.entries).Count -eq $tests.Count) -and ($left.Count -eq 0) -and (Test-Path -LiteralPath $mp) -and
         (@(Get-ChildItem -LiteralPath $U -Filter 'test-build-manifest.json.tmp-*').Count -eq 0)) ("tmp leftovers={0}" -f $left.Count)

    # Runner decision functions on synthetic artifacts
    $script:repoRoot = $RepoRoot
    Write-TestBuildManifest -Manifest $m -Path $mp
    $rm = Read-AvbBuildManifest -Path $mp -Configuration 'Debug'
    $srcOk = @{ Ok = $true; Revision = 'rev-now'; Dirty = $false; Error = '' }
    $d1 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rm -Source $srcOk
    $d2 = Get-AvbHilProvenanceDecision -ArtifactPath $exeStaleD -Manifest $rm -Source $srcOk
    $d3 = Get-AvbHilProvenanceDecision -ArtifactPath $exeStaleF -Manifest $rm -Source $srcOk
    $dupM = [ordered]@{ schemaVersion = 1; configuration = 'Debug'; platform = 'x64'; entries = @(
        [ordered]@{ name = 'a'; enabled = $true; status = 'built'; artifact = 't_built.exe'; sha256 = (Get-FileHash -LiteralPath $exeBuilt).Hash },
        [ordered]@{ name = 'b'; enabled = $true; status = 'built'; artifact = 't_built.exe'; sha256 = (Get-FileHash -LiteralPath $exeBuilt).Hash }) }
    $dupP = Join-Path $U 'dup.json'; ($dupM | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $dupP -Encoding UTF8
    $d4 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest (Read-AvbBuildManifest -Path $dupP -Configuration 'Debug') -Source $srcOk
    $repoPs1 = Join-Path $RepoRoot 'tests\unit\ioctl\test_hil_safety_gate.ps1'
    tc_check 'TEST-HILPROV-030-runner-decisions-on-synthetic-artifacts' `
        (($d1.Action -eq 'Run') -and ($d2.Action -eq 'Block') -and ($d2.Reason -match 'Disabled') -and ($d3.Action -eq 'Block') -and ($d3.Reason -match "status is 'failed'") -and
         ($d4.Action -eq 'Block') -and ($d4.Reason -match 'ambiguous')) ("built={0} disabled={1}:{2} failed={3}:{4} dup={5}:{6}" -f $d1.Action, $d2.Action, $d2.Reason, $d3.Action, $d3.Reason, $d4.Action, $d4.Reason)
    tc_check 'TEST-HILPROV-031-scope-repository-ps1-exempt-everything-else-checked' `
        ((-not (Test-AvbHilNeedsProvenance -Entry 'ps1:tests/unit/ioctl/test_hil_safety_gate.ps1' -ArtifactPath $repoPs1)) -and
         (Test-AvbHilNeedsProvenance -Entry 'ps1:C:/elsewhere/x.ps1' -ArtifactPath 'C:\elsewhere\x.ps1') -and
         (Test-AvbHilNeedsProvenance -Entry 'test_ioctl_version' -ArtifactPath (Join-Path $RepoRoot 'build\tools\avb_test\x64\Debug\test_ioctl_version.exe'))) 'scope decision wrong'

    # Source identity: a matching SHA256 is never sufficient on its own
    $mOldRev = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $tests -Outcomes $outcomes -SourceRevision 'rev-old' -SourceDirty $false
    $pOld = Join-Path $U 'm_oldrev.json'; Write-TestBuildManifest -Manifest $mOldRev -Path $pOld
    $mDirty = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $tests -Outcomes $outcomes -SourceRevision 'rev-now' -SourceDirty $true
    $pDirty = Join-Path $U 'm_dirty.json'; Write-TestBuildManifest -Manifest $mDirty -Path $pDirty
    $mUnknown = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $tests -Outcomes $outcomes -SourceRevision $null -SourceDirty $null
    $pUnknown = Join-Path $U 'm_unknown.json'; Write-TestBuildManifest -Manifest $mUnknown -Path $pUnknown
    $d5 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest (Read-AvbBuildManifest -Path $pOld -Configuration 'Debug') -Source $srcOk
    tc_check 'TEST-HILPROV-032-artifact-built-at-another-commit-is-blocked-despite-matching-sha' `
        (($d5.Action -eq 'Block') -and ($d5.Reason -match "built from revision 'rev-old' but the checkout is 'rev-now'")) ("{0}: {1}" -f $d5.Action, $d5.Reason)
    $d6 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest (Read-AvbBuildManifest -Path $pDirty -Configuration 'Debug') -Source $srcOk
    tc_check 'TEST-HILPROV-033-artifact-built-from-uncommitted-sources-is-blocked' `
        (($d6.Action -eq 'Block') -and ($d6.Reason -match 'uncommitted or unknown source state')) ("{0}: {1}" -f $d6.Action, $d6.Reason)
    $d7 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rm -Source @{ Ok = $true; Revision = 'rev-now'; Dirty = $true; Error = '' }
    tc_check 'TEST-HILPROV-034-sources-edited-after-the-build-at-same-head-block' `
        (($d7.Action -eq 'Block') -and ($d7.Reason -match 'uncommitted tracked changes')) ("{0}: {1}" -f $d7.Action, $d7.Reason)
    $d8 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rm -Source @{ Ok = $false; Revision = $null; Dirty = $null; Error = 'git rev-parse HEAD failed' }
    $d9 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest (Read-AvbBuildManifest -Path $pUnknown -Configuration 'Debug') -Source $srcOk
    tc_check 'TEST-HILPROV-035-unknown-source-identity-fails-closed' `
        (($d8.Action -eq 'Block') -and ($d8.Reason -match 'source revision unavailable') -and ($d9.Action -eq 'Block')) ("current={0}: {1} | build={2}: {3}" -f $d8.Action, $d8.Reason, $d9.Action, $d9.Reason)
    # Under GitHub Actions the checked-out HEAD must equal the dispatched GITHUB_SHA (read-only git on this checkout).
    $script:IsSandbox = $false; $script:repoRoot = $RepoRoot
    $saveGa = $env:GITHUB_ACTIONS; $saveSha = $env:GITHUB_SHA; $saveEv = $env:GITHUB_EVENT_NAME; $saveExp = $env:AVB_HIL_EXPECTED_REVISION
    try {
        Remove-Item Env:GITHUB_EVENT_NAME, Env:AVB_HIL_EXPECTED_REVISION -ErrorAction SilentlyContinue
        $env:GITHUB_ACTIONS = 'true'; $env:GITHUB_SHA = ('0' * 40)
        $sMis = Get-AvbSourceIdentity
        $head = (& git -C $RepoRoot rev-parse HEAD).Trim()
        $env:GITHUB_SHA = $head
        $sOk = Get-AvbSourceIdentity
        # workflow_run (.github/workflows/hil.yml): GITHUB_SHA is the default-branch tip; the authorized upstream
        # head_sha arrives as AVB_HIL_EXPECTED_REVISION and is mandatory.
        $env:GITHUB_EVENT_NAME = 'workflow_run'; $env:GITHUB_SHA = ('f' * 40)
        $wNone = Get-AvbSourceIdentity
        $env:AVB_HIL_EXPECTED_REVISION = $head
        $wOk = Get-AvbSourceIdentity
        $env:AVB_HIL_EXPECTED_REVISION = ('0' * 40)
        $wMis = Get-AvbSourceIdentity
        $env:AVB_HIL_EXPECTED_REVISION = 'master'
        $wBad = Get-AvbSourceIdentity
    } finally {
        $env:GITHUB_ACTIONS = $saveGa; $env:GITHUB_SHA = $saveSha; $env:GITHUB_EVENT_NAME = $saveEv; $env:AVB_HIL_EXPECTED_REVISION = $saveExp
    }
    tc_check 'TEST-HILPROV-040-github-actions-checkout-must-equal-authorized-sha' `
        ((-not $sMis.Ok) -and ($sMis.Error -match 'not the authorized commit GITHUB_SHA') -and $sOk.Ok -and ($sOk.Revision -eq $head)) ("mismatch: ok={0} '{1}' | match: ok={2}" -f $sMis.Ok, $sMis.Error, $sOk.Ok)
    tc_check 'TEST-HILPROV-041-workflow-run-binds-head-to-the-authorized-upstream-sha-not-github-sha' `
        ((-not $wNone.Ok) -and ($wNone.Error -match 'required for workflow_run') -and $wOk.Ok -and ($wOk.Revision -eq $head) -and
         (-not $wMis.Ok) -and ($wMis.Error -match 'AVB_HIL_EXPECTED_REVISION') -and (-not $wBad.Ok)) `
        ("none: {0} '{1}' | ok: {2} | mismatch: {3} '{4}' | malformed: {5}" -f $wNone.Ok, $wNone.Error, $wOk.Ok, $wMis.Ok, $wMis.Error, $wBad.Ok)
    $outcomesReenable = @{ 't_built' = @{ Status = 'failed'; Reason = 'compiler exit code 2 or output missing'; OutputPath = $null } }
    $testsReenable = @(@{ Name = 't_built'; Type = 'cl'; Output = 't_built.exe' }, @{ Name = 't_reenabled'; Type = 'cl'; Output = 't_reenabled.exe' })
    $mPartial = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $testsReenable -Outcomes $outcomesReenable -SourceRevision 'rev-now' -SourceDirty $false
    $pb = @($mPartial.entries | Where-Object { $_.name -eq 't_built' })[0]; $pr = @($mPartial.entries | Where-Object { $_.name -eq 't_reenabled' })[0]
    tc_check 'TEST-HILPROV-036-failed-partial-rebuild-and-reenabled-entry-authorize-nothing' `
        (($pb.status -eq 'failed') -and ($null -eq $pb.sha256) -and ($pr.status -eq 'not-built') -and ($null -eq $pr.sha256)) ("failed: {0} | re-enabled: {1}" -f (Show-E $pb), (Show-E $pr))

    # --- Local pre-commit provenance (tools/lib/SourceDigest.ps1): uncommitted builds are attributable by build-input digest;
    # CI keeps the strict clean-commit rule. -------------------------------------------------------------------------
    $dg = ('A' * 64); $dgOther = ('B' * 64)
    $mL = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $tests -Outcomes $outcomes -SourceRevision 'rev-now' -SourceDirty $true -SourceDigest $dg -SourceDigestFiles 7 -BuiltUtc '2026-10-21T08:00:00.0000000Z'
    $mpL = Join-Path $U 'manifest-local.json'; Write-TestBuildManifest -Manifest $mL -Path $mpL
    $rmL = Read-AvbBuildManifest -Path $mpL -Configuration 'Debug'
    $mN = New-TestBuildManifest -Configuration 'Debug' -Platform 'x64' -Tests $tests -Outcomes $outcomes -SourceRevision 'rev-now' -SourceDirty $true
    $mpN = Join-Path $U 'manifest-nodigest.json'; Write-TestBuildManifest -Manifest $mN -Path $mpN
    $rmN = Read-AvbBuildManifest -Path $mpN -Configuration 'Debug'
    $srcLocal = @{ Ok = $true; Revision = 'rev-now'; Dirty = $true; Mode = 'local'; Digest = $dg; DigestError = ''; Error = '' }
    $l1 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rmL -Source $srcLocal
    tc_check 'TEST-HILPROV-042-local-dirty-build-runs-when-build-inputs-are-unchanged' ($l1.Action -eq 'Run') ("{0}: {1}" -f $l1.Action, $l1.Reason)
    $l2 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rmL -Source ($srcLocal.Clone() | ForEach-Object { $_.Digest = $dgOther; $_ })
    tc_check 'TEST-HILPROV-043-source-change-after-build-invalidates-local-provenance' (($l2.Action -eq 'Block') -and ($l2.Reason -match 'build inputs changed after')) ("{0}: {1}" -f $l2.Action, $l2.Reason)
    $l3 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rmN -Source $srcLocal
    tc_check 'TEST-HILPROV-044-local-build-without-digest-is-blocked' (($l3.Action -eq 'Block') -and ($l3.Reason -match 'no build-input digest')) ("{0}: {1}" -f $l3.Action, $l3.Reason)
    $srcLocalNoDg = @{ Ok = $true; Revision = 'rev-now'; Dirty = $true; Mode = 'local'; Digest = $null; DigestError = 'git ls-files failed'; Error = '' }
    $l4 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rmL -Source $srcLocalNoDg
    tc_check 'TEST-HILPROV-045-unavailable-current-digest-fails-closed' (($l4.Action -eq 'Block') -and ($l4.Reason -match 'digest unavailable')) ("{0}: {1}" -f $l4.Action, $l4.Reason)
    $srcCiDirty = @{ Ok = $true; Revision = 'rev-now'; Dirty = $true; Mode = 'ci'; Digest = $dg; DigestError = ''; Error = '' }
    $srcCiClean = @{ Ok = $true; Revision = 'rev-now'; Dirty = $false; Mode = 'ci'; Digest = $dg; DigestError = ''; Error = '' }
    $c1 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rmL -Source $srcCiDirty
    $c2 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rmL -Source $srcCiClean
    $c3 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rm -Source $srcOk
    tc_check 'TEST-HILPROV-046-ci-strict-provenance-unchanged-dirty-tree-or-dirty-build-blocks-even-with-matching-digest' `
        (($c1.Action -eq 'Block') -and ($c1.Reason -match 'uncommitted tracked changes') -and ($c2.Action -eq 'Block') -and ($c2.Reason -match 'uncommitted or unknown source state') -and ($c3.Action -eq 'Run')) `
        ("dirty tree: {0} {1} | dirty build: {2} {3} | clean: {4}" -f $c1.Action, $c1.Reason, $c2.Action, $c2.Reason, $c3.Action)
    $srcLocalRev = @{ Ok = $true; Revision = 'rev-next'; Dirty = $true; Mode = 'local'; Digest = $dg; DigestError = ''; Error = '' }
    $l5 = Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rmL -Source $srcLocalRev
    $l6 = Get-AvbHilProvenanceDecision -ArtifactPath $exeStaleD -Manifest $rmL -Source $srcLocal
    tc_check 'TEST-HILPROV-047-local-mode-still-requires-same-head-and-a-current-enabled-build-entry' `
        (($l5.Action -eq 'Block') -and ($l5.Reason -match "built from revision 'rev-now'") -and ($l6.Action -eq 'Block')) ("rev: {0} {1} | stale/disabled: {2} {3}" -f $l5.Action, $l5.Reason, $l6.Action, $l6.Reason)

    # 077 (#486, characterization before and after moving the provenance functions into a library): the exact decision
    # and diagnostic of each manifest state - missing, unreadable, unsupported schema, other configuration, artifact not
    # recorded, artifact SHA256 different from the manifest, and verified (Run, no reason).  Exact text (-ceq): the
    # BLOCKED(PROVENANCE) line and the results document carry this reason verbatim.
    $cU = Join-Path $U 'char077'; New-Item -ItemType Directory -Path $cU -Force | Out-Null
    $cMissing = Join-Path $cU 'absent\test-build-manifest.json'
    $cBadJson = Join-Path $cU 'unreadable.json'; Set-Content -LiteralPath $cBadJson -Value '{not json' -Encoding ASCII
    $cSchema  = Join-Path $cU 'schema2.json';    Set-Content -LiteralPath $cSchema -Value '{"schemaVersion":2,"configuration":"Debug","entries":[]}' -Encoding ASCII
    $cTamper  = Join-Path $cU 't_built.exe';     Set-Content -LiteralPath $cTamper -Value 'MZ synthetic built, changed after the build' -Encoding ASCII
    $cUnknown = Join-Path $cU 'zz_unrecorded.exe'; Set-Content -LiteralPath $cUnknown -Value 'MZ never built' -Encoding ASCII
    $cRows = [ordered]@{}
    $rMiss = Read-AvbBuildManifest -Path $cMissing -Configuration 'Debug'
    $cRows['missing']  = @{ D = (Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rMiss -Source $srcOk)
                            Want = "test build manifest not found: $cMissing (build with tools/build/Build-Tests.ps1 -Configuration Debug)" }
    $rBad = Read-AvbBuildManifest -Path $cBadJson -Configuration 'Debug'
    $cRows['unreadable'] = @{ D = (Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rBad -Source $srcOk)
                              # the parser message ends with the offending input, here including the file's line break
                              WantRx = '(?s)^' + [regex]::Escape("test build manifest unreadable: $cBadJson (") + '.+\)$' }
    $cRows['schema']   = @{ D = (Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest (Read-AvbBuildManifest -Path $cSchema -Configuration 'Debug') -Source $srcOk)
                            Want = "test build manifest has an unsupported schema: $cSchema" }
    $cRows['config']   = @{ D = (Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest (Read-AvbBuildManifest -Path $mp -Configuration 'Release') -Source $srcOk)
                            Want = "test build manifest is for configuration 'Debug' but this run is 'Release': $mp" }
    $cRows['unrecorded'] = @{ D = (Get-AvbHilProvenanceDecision -ArtifactPath $cUnknown -Manifest $rm -Source $srcOk)
                              Want = "artifact 'zz_unrecorded.exe' is not recorded in the test build manifest (not produced by the current build)" }
    $cRows['mismatch'] = @{ D = (Get-AvbHilProvenanceDecision -ArtifactPath $cTamper -Manifest $rm -Source $srcOk)
                            Want = ("SHA256 mismatch for 't_built.exe': artifact {0}, manifest {1}" -f (Get-FileHash -LiteralPath $cTamper -Algorithm SHA256).Hash, $rm.ByArtifact['t_built.exe'].sha256) }
    $cRows['verified'] = @{ D = (Get-AvbHilProvenanceDecision -ArtifactPath $exeBuilt -Manifest $rm -Source $srcOk); Want = ''; Action = 'Run' }
    $cBad = @(foreach ($k in $cRows.Keys) {
        $row = $cRows[$k]; $wantAction = if ($row.ContainsKey('Action')) { $row.Action } else { 'Block' }
        $okReason = if ($row.ContainsKey('WantRx')) { [string]$row.D.Reason -cmatch $row.WantRx } else { [string]$row.D.Reason -ceq $row.Want }
        if ($row.D.Action -cne $wantAction -or -not $okReason) { "${k}: $($row.D.Action) '$($row.D.Reason)'" }
    })
    tc_check 'TEST-HILPROV-077-decision-and-diagnostic-per-manifest-state-missing-unreadable-schema-config-unrecorded-mismatch-verified' `
        ($cBad.Count -eq 0 -and -not $rMiss.Ok -and -not $rBad.Ok -and $rm.Ok) ($cBad -join ' | ')
    tc_check 'TEST-HILPROV-048-manifest-records-provenance-mode-digest-and-build-time' `
        (($mL.provenanceMode -eq 'local-worktree') -and ($mL.sourceDigest -eq $dg) -and ($mL.sourceDigestFiles -eq 7) -and ($mL.builtUtc -eq '2026-10-21T08:00:00.0000000Z') -and ((Get-Content -LiteralPath $BuildPath -Raw) -match '-BuiltUtc \(\(Get-Date\)\.ToUniversalTime\(\)') -and
         (@($mL.entries | Where-Object { $_.sourceDigest -ne $dg }).Count -eq 0) -and ($m.provenanceMode -eq 'clean-commit') -and ($mN.provenanceMode -eq 'unattributable')) `
        ("modes: local={0} clean={1} nodigest={2}" -f $mL.provenanceMode, $m.provenanceMode, $mN.provenanceMode)

    # Real digest function on a throw-away git repository (no repository files touched).
    $G = Join-Path $U 'digest_repo'
    New-Item -ItemType Directory -Path (Join-Path $G 'include'), (Join-Path $G 'tests'), (Join-Path $G 'docs') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $G 'include\a.h') -Value '#define A 1' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $G 'tests\t.c') -Value 'int main(void){return 0;}' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $G 'docs\readme.md') -Value 'docs' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $G '.gitignore') -Value '*.obj' -Encoding ASCII
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & git -C $G init -q 2>$null | Out-Null; & git -C $G -c user.email=t@t -c user.name=t add -A 2>$null | Out-Null
    & git -C $G -c user.email=t@t -c user.name=t -c core.autocrlf=false commit -q -m init 2>$null | Out-Null
    $ErrorActionPreference = $prevEap
    function DG { return (Get-AvbBuildInputDigest -RepoRoot $G -Roots @('include', 'tests') -Submodules @()) }
    $g0 = DG
    Set-Content -LiteralPath (Join-Path $G 'tests\t.c') -Value 'int main(void){return 1;}' -Encoding ASCII; $g1 = DG
    Set-Content -LiteralPath (Join-Path $G 'tests\t.c') -Value 'int main(void){return 0;}' -Encoding ASCII; $g2 = DG
    Set-Content -LiteralPath (Join-Path $G 'tests\new_helper.h') -Value '#define NEW 1' -Encoding ASCII; $g3 = DG
    Remove-Item -LiteralPath (Join-Path $G 'tests\new_helper.h'); Set-Content -LiteralPath (Join-Path $G 'tests\x.obj') -Value 'obj' -Encoding ASCII; $g4 = DG
    Set-Content -LiteralPath (Join-Path $G 'docs\readme.md') -Value 'docs changed' -Encoding ASCII; $g5 = DG
    Remove-Item -LiteralPath (Join-Path $G 'include\a.h'); $g6 = DG
    $gSub = Get-AvbBuildInputDigest -RepoRoot $G -Roots @('include', 'tests') -Submodules @('missing_submodule')
    tc_check 'TEST-HILPROV-049-build-input-digest-tracks-edits-new-and-deleted-inputs-and-is-deterministic' `
        ($g0.Ok -and ($g1.Digest -ne $g0.Digest) -and ($g2.Digest -eq $g0.Digest) -and ($g3.Digest -ne $g0.Digest) -and ($g4.Digest -eq $g0.Digest) -and
         ($g5.Digest -eq $g0.Digest) -and ($g6.Digest -ne $g0.Digest) -and -not $gSub.Ok) `
        ("ok={0} edit={1} revert={2} new={3} ignored={4} outside={5} deleted={6} missingSubmodule.Ok={7} {8}" -f $g0.Ok, ($g1.Digest -ne $g0.Digest), ($g2.Digest -eq $g0.Digest),
         ($g3.Digest -ne $g0.Digest), ($g4.Digest -eq $g0.Digest), ($g5.Digest -eq $g0.Digest), ($g6.Digest -ne $g0.Digest), $gSub.Ok, $g0.Error)

    # #426: the digest must not depend on the session's console output encoding.  A tracked input whose name holds a
    # non-ASCII character ("(R)", UTF-8 C2 AE, as in the submodules' spec file names) must be hashed under code page 850
    # as under 65001, never recorded as deleted.  The name is built from its code point so this file stays ASCII.
    # Hashed vs deleted is observable: a content change alters the digest only for a hashed input.
    $naName = 'spec_' + [char]0x00AE + '.h'
    Set-Content -LiteralPath (Join-Path $G "tests\$naName") -Value '#define NA 1' -Encoding ASCII
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & git -C $G -c user.email=t@t -c user.name=t add -A 2>$null | Out-Null
    & git -C $G -c user.email=t@t -c user.name=t -c core.autocrlf=false commit -q -m non-ascii 2>$null | Out-Null
    $ErrorActionPreference = $prevEap
    $naPath = Join-Path $G "tests\$naName"
    $encPrev = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(65001); $gUtf = DG
        Set-Content -LiteralPath $naPath -Value '#define NA 2' -Encoding ASCII;    $gUtfEdit = DG
        [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(850);   $gOemEdit = DG
        Set-Content -LiteralPath $naPath -Value '#define NA 1' -Encoding ASCII;    $gOem = DG
    } finally { [Console]::OutputEncoding = $encPrev }
    tc_check 'TEST-HILPROV-072-build-input-digest-independent-of-console-encoding-non-ascii-input-hashed' `
        ($gUtf.Ok -and $gUtfEdit.Ok -and $gOem.Ok -and $gOemEdit.Ok -and ($gOem.Digest -eq $gUtf.Digest) -and ($gOemEdit.Digest -eq $gUtfEdit.Digest) -and
         ($gUtfEdit.Digest -ne $gUtf.Digest) -and ($gOemEdit.Digest -ne $gOem.Digest)) `
        ("ok={0}/{1}/{2}/{3} cp850==cp65001={4} edited:cp850==cp65001={5} content-edit-changes-digest:cp65001={6} cp850={7} {8}{9}" -f
         $gUtf.Ok, $gUtfEdit.Ok, $gOem.Ok, $gOemEdit.Ok, ($gOem.Digest -eq $gUtf.Digest), ($gOemEdit.Digest -eq $gUtfEdit.Digest),
         ($gUtfEdit.Digest -ne $gUtf.Digest), ($gOemEdit.Digest -ne $gOem.Digest), $gUtf.Error, $gOem.Error)

    # #486: the build-input digest must cover every file that decides what Build-Tests.ps1 compiles.  The build
    # definitions live in tests/Registry.json and reach the compiler only through the shared reader
    # tools/lib/AvbTestRegistry.ps1, so a change of either one is a change of the build.
    # Isolated checkout: a throw-away git repository holding byte copies of the real build entry point, its libraries and
    # the real compiler wrapper (nested repositories stand in for the two submodules; nothing of this checkout is built or
    # written).  The real Build-Tests.ps1 builds one tiny target and writes the manifest; the runner's real provenance
    # path (Get-AvbSourceIdentity in local mode -> Read-AvbBuildManifest -> Get-AvbHilProvenanceDecision) then judges
    # that artifact after exactly one build-effective input changed.  The executable returns VARIANT, so the rebuild shows
    # that the change reached the compiled binary.  Build-Tests.ps1 takes the machine lock (tools/lib/HilLock.ps1) for
    # its build unless an ancestor process (the runner) holds it.
    $I = Join-Path $U 'iso_checkout'
    foreach ($rel in 'tools\build\Build-Tests.ps1', 'tools\vs_compile.ps1', 'tools\lib\NativeExit.ps1', 'tools\lib\SourceDigest.ps1',
                     'tools\lib\AvbTestRegistry.ps1', 'tools\lib\HilLock.ps1') {
        New-Item -ItemType Directory -Path (Split-Path (Join-Path $I $rel) -Parent) -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoRoot $rel) -Destination (Join-Path $I $rel)
    }
    New-Item -ItemType Directory -Path (Join-Path $I 'tests\iso') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $I 'tests\iso\iso_variant.c') -Encoding ASCII -Value @('#ifndef VARIANT', '#define VARIANT 0', '#endif', 'int main(void) { return VARIANT; }')
    Set-Content -LiteralPath (Join-Path $I '.gitignore') -Encoding ASCII -Value @('build/', '*.obj', '*.pdb', '*.ilk', 'external/', 'intel-ethernet-regs/')
    $isoRegistryTemplate = @'
{
  "schemaVersion": 1,
  "suites": [ { "id": "Unit", "defaultTimeoutSeconds": 60 } ],
  "programs": [
    {
      "id": "iso_variant", "kind": "executable",
      "artifact": { "id": "iso_variant", "fileName": "iso_variant.exe", "buildTargetId": "iso_variant", "classification": null },
      "build": { "targets": [ { "id": "iso_variant", "properties": { "Name": "iso_variant", "Type": "cl", "Source": "tests/iso/iso_variant.c", "Output": "iso_variant.exe", "Includes": "@INCLUDES@", "Description": "TEST-HILPROV-073 isolated build target" } } ] },
      "invocations": [ { "id": "iso_variant", "runnerKey": "iso_variant", "arguments": [],
                         "suiteMemberships": [ { "suiteId": "Unit", "disposition": "scheduled", "order": 1 } ],
                         "executionPolicy": { "safetyClass": null, "fixedTimeoutSeconds": null, "perAdapterTimeout": null },
                         "informationalMemberships": [], "traceability": { "issueRefs": [ 486 ] } } ]
    }
  ]
}
'@
    function Write-IsoRegistry([string]$Includes) { Set-Content -LiteralPath (Join-Path $I 'tests\Registry.json') -Encoding ASCII -Value $isoRegistryTemplate.Replace('@INCLUDES@', $Includes) }
    function Invoke-IsoGit([string]$Dir, [string[]]$GitArgs) {
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try { & git -C $Dir -c user.email=t@t -c user.name=t -c core.autocrlf=false @GitArgs 2>$null | Out-Null } finally { $ErrorActionPreference = $prevEap }
    }
    Write-IsoRegistry ''
    foreach ($sm in 'external\intel_avb', 'intel-ethernet-regs') {
        $smDir = Join-Path $I $sm; New-Item -ItemType Directory -Path $smDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $smDir 'stand-in.txt') -Encoding ASCII -Value 'submodule stand-in'
        Invoke-IsoGit $smDir @('init', '-q'); Invoke-IsoGit $smDir @('add', '-A'); Invoke-IsoGit $smDir @('commit', '-q', '-m', 'stand-in')
    }
    Invoke-IsoGit $I @('init', '-q'); Invoke-IsoGit $I @('add', '-A'); Invoke-IsoGit $I @('commit', '-q', '-m', 'isolated checkout')
    $isoOut = Join-Path $I 'build\tools\avb_test\x64\Debug'
    $isoExe = Join-Path $isoOut 'iso_variant.exe'; $isoMan = Join-Path $isoOut 'test-build-manifest.json'
    function Invoke-IsoBuild {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        try {
            Reset-AvbExitCode
            $out = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $I 'tools\build\Build-Tests.ps1') -Configuration Debug -TestName iso_variant 2>&1 | ForEach-Object { [string]$_ })
            $code = Get-AvbExitCode
        } finally { $ErrorActionPreference = $prevEap }
        return @{ Exit = $code; Out = ($out -join "`n"); Seconds = $sw.Elapsed.TotalSeconds }
    }
    function Get-IsoExitCode([string]$Exe) { Reset-AvbExitCode; & $Exe | Out-Null; return (Get-AvbExitCode) }
    function Get-IsoDecision([string]$Exe, [string]$Manifest) {
        # The runner's identity of the isolated checkout, in local mode (outside GitHub Actions).
        $saveRoot = $script:repoRoot; $saveSb = $script:IsSandbox; $saveGa = $env:GITHUB_ACTIONS
        try {
            $script:repoRoot = $I; $script:IsSandbox = $false; Remove-Item Env:GITHUB_ACTIONS -ErrorAction SilentlyContinue
            $src = Get-AvbSourceIdentity
        } finally { $script:repoRoot = $saveRoot; $script:IsSandbox = $saveSb; $env:GITHUB_ACTIONS = $saveGa }
        return (Get-AvbHilProvenanceDecision -ArtifactPath $Exe -Manifest (Read-AvbBuildManifest -Path $Manifest -Configuration 'Debug') -Source $src)
    }
    function Show-D($d) { return ("{0} '{1}'" -f $d.Action, $d.Reason) }
    $why73 = @(); $why74 = @(); $why75 = @()
    $b1 = Invoke-IsoBuild
    if ($b1.Exit -ne 0 -or -not (Test-Path -LiteralPath $isoExe) -or -not (Test-Path -LiteralPath $isoMan)) {
        $why73 = $why74 = $why75 = @("baseline build in the isolated checkout: exit $($b1.Exit), artifact $(Test-Path -LiteralPath $isoExe), manifest $(Test-Path -LiteralPath $isoMan) | $((($b1.Out -split "`n") | Select-Object -Last 12) -join ' | ')")
    } else {
        $old = Join-Path $U 'iso_old_artifact'; New-Item -ItemType Directory -Path $old -Force | Out-Null
        Copy-Item -LiteralPath $isoExe, $isoMan -Destination $old
        $oldExe = Join-Path $old 'iso_variant.exe'; $oldMan = Join-Path $old 'test-build-manifest.json'
        $v0 = Get-IsoExitCode $oldExe
        $d0 = Get-IsoDecision $oldExe $oldMan
        # Control: the registry build definition (tests/ digest root).
        Write-IsoRegistry '/DVARIANT=2'; $dReg = Get-IsoDecision $oldExe $oldMan
        Write-IsoRegistry '';            $dRegBack = Get-IsoDecision $oldExe $oldMan
        if ($v0 -ne 0 -or $d0.Action -ne 'Run') { $why73 += "baseline: exit code $v0 (expected 0), decision $(Show-D $d0) (expected Run)" }
        if ($dReg.Action -ne 'Block' -or $dReg.Reason -notmatch 'build inputs changed after') { $why73 += "registry Includes edited after the build: $(Show-D $dReg) (expected Block: build inputs changed)" }
        if ($dRegBack.Action -ne 'Run') { $why73 += "registry edit reverted: $(Show-D $dRegBack) (expected Run)" }
        # The one build-effective change under test: the reader hands the build a different definition.
        $readerPath = Join-Path $I 'tools\lib\AvbTestRegistry.ps1'
        $readerText = [System.IO.File]::ReadAllText($readerPath)
        $anchor = '    $result.Registry = $model'
        $inject = '; foreach ($p in @($model.programs)) { foreach ($t in @($p.build.targets)) { $t.properties.Includes = ([string]$t.properties.Includes + '' /DVARIANT=1'').Trim() } }   # TEST-HILPROV-074'
        if ($readerText.IndexOf($anchor) -lt 0 -or $readerText.IndexOf($anchor) -ne $readerText.LastIndexOf($anchor)) {
            $why74 += "reader anchor '$anchor' not found exactly once in tools/lib/AvbTestRegistry.ps1 (test needs repair)"
        } else {
            [System.IO.File]::WriteAllText($readerPath, $readerText.Replace($anchor, $anchor + $inject), (New-Object System.Text.UTF8Encoding($false)))
            $dReader = Get-IsoDecision $oldExe $oldMan
            if ($dReader.Action -ne 'Block' -or $dReader.Reason -notmatch 'build inputs changed after') { $why74 += "tools/lib/AvbTestRegistry.ps1 edited after the build: $(Show-D $dReader) (expected Block: build inputs changed)" }
            $b2 = Invoke-IsoBuild
            if ($b2.Exit -ne 0 -or -not (Test-Path -LiteralPath $isoExe)) {
                $why75 += "rebuild after the reader change: exit $($b2.Exit) | $((($b2.Out -split "`n") | Select-Object -Last 12) -join ' | ')"
            } else {
                $v1 = Get-IsoExitCode $isoExe
                $dNew = Get-IsoDecision $isoExe $isoMan
                $dOld = Get-IsoDecision $oldExe $isoMan
                if ($v1 -ne 1) { $why75 += "fresh artifact exit code $v1 (expected 1: the reader change reaches the compiled binary)" }
                if ($dNew.Action -ne 'Run') { $why75 += "fresh artifact: $(Show-D $dNew) (expected Run)" }
                if ($dOld.Action -ne 'Block' -or $dOld.Reason -notmatch 'SHA256 mismatch') { $why75 += "old artifact against the fresh manifest: $(Show-D $dOld) (expected Block: SHA256 mismatch)" }
            }
            Write-Host ("  [INFO] isolated checkout: baseline build {0:N1} s, rebuild {1:N1} s" -f $b1.Seconds, $(if ($b2) { $b2.Seconds } else { 0 })) -ForegroundColor DarkGray
        }
    }
    tc_check 'TEST-HILPROV-073-registry-build-definition-change-after-build-blocks-the-old-artifact' ($why73.Count -eq 0) ($why73 -join '; ')
    tc_check 'TEST-HILPROV-074-registry-reader-change-after-build-blocks-the-old-artifact' ($why74.Count -eq 0) ($why74 -join '; ')
    tc_check 'TEST-HILPROV-075-rebuild-after-reader-change-runs-the-fresh-artifact-and-blocks-the-old-one' ($why75.Count -eq 0) ($why75 -join '; ')

    # STATIC (reads tests/Registry.json and tools/lib/SourceDigest.ps1, builds nothing): every file a registry build
    # definition compiles (Source, ExtraSources, Makefile) lies under a build-input root or a submodule, so editing it
    # after a build invalidates the artifact (073..075 prove the mechanism for one root).
    $outside76 = @()
    $inputRoots = @(@($AvbBuildInputRoots) + @($AvbBuildInputSubmodules) | ForEach-Object { ([string]$_).Replace('\', '/').TrimEnd('/') })
    foreach ($p in @($RegistryRead.Registry.programs)) {
        if ([string]$p.kind -cne 'executable') { continue }
        foreach ($t in @($p.build.targets)) {
            foreach ($k in 'Source', 'ExtraSources', 'Makefile') {
                if (-not $t.properties.PSObject.Properties[$k]) { continue }
                foreach ($f in @(([string]$t.properties.$k) -split '\s+' | Where-Object { $_ })) {
                    $rel = $f.Replace('\', '/')
                    if (-not @($inputRoots | Where-Object { $rel -ceq $_ -or $rel.StartsWith($_ + '/') }).Count) { $outside76 += "$($t.id) $k $f" }
                }
            }
        }
    }
    tc_check 'TEST-HILPROV-076-static-every-registry-build-source-is-a-build-input' ($outside76.Count -eq 0) ("outside the build-input roots ($($inputRoots -join ', ')): $($outside76 -join '; ')")
}

# ---------------------------------------------------------------------------------------------------------
# Behavioral: sandbox copy of the runner with synthetic build manifests
# ---------------------------------------------------------------------------------------------------------
$Tree   = Join-Path $Tmp 'tree'
$Fakes  = Join-Path $Tmp 'fakes'
$RanLog = Join-Path $Tmp 'ran.log'
foreach ($d in (Join-Path $Tree 'tools\test'), (Join-Path $Tree 'src'), (Join-Path $Tree 'include'), $Fakes) {
    New-Item -ItemType Directory -Path $d -Force | Out-Null
}
foreach ($f in 'Run-Tests-CI.ps1', 'Convert-Logs-To-JUnit.ps1') {
    Copy-Item (Join-Path $RepoRoot "tools\test\$f") (Join-Path $Tree "tools\test\$f")
}
New-Item -ItemType Directory -Path (Join-Path $Tree 'tools\lib') -Force | Out-Null
Copy-Item (Join-Path $RepoRoot 'tools\lib\TestVerdict.ps1') (Join-Path $Tree 'tools\lib\TestVerdict.ps1')
Copy-Item (Join-Path $RepoRoot 'tools\lib\NativeExit.ps1') (Join-Path $Tree 'tools\lib\NativeExit.ps1')
Copy-Item (Join-Path $RepoRoot 'tools\lib\SourceDigest.ps1') (Join-Path $Tree 'tools\lib\SourceDigest.ps1')
Copy-Item (Join-Path $RepoRoot 'tools\lib\ArtifactProvenance.ps1') (Join-Path $Tree 'tools\lib\ArtifactProvenance.ps1')   # build provenance (Run-Tests-CI dot-sources it, #486)
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1') (Join-Path $Tree 'tools\lib\AvbTestExecution.ps1')   # the executor the runner loads (#486)
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestReport.ps1') (Join-Path $Tree 'tools\lib\AvbTestReport.ps1')   # records and report projections (the executor dot-sources it, #592)
Copy-Item (Join-Path $RepoRoot 'tools\lib\HilLock.ps1') (Join-Path $Tree 'tools\lib\HilLock.ps1')   # machine safety record (Run-Tests-CI dot-sources it)
Copy-Item (Join-Path $RepoRoot 'tools\lib\PhcRestoration.ps1') (Join-Path $Tree 'tools\lib\PhcRestoration.ps1')   # PHC evaluator (Run-Tests-CI dot-sources it)
# Suite selection: the registry reader and the registry (Run-Tests-CI dot-sources the reader and refuses to start without a
# valid registry, #486)
Copy-Item (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1') (Join-Path $Tree 'tools\lib\AvbTestRegistry.ps1')
New-Item -ItemType Directory -Path (Join-Path $Tree 'tests') -Force | Out-Null
Copy-Item (Join-Path $RepoRoot 'tests\Registry.json') (Join-Path $Tree 'tests\Registry.json')
@'
function Get-AvbLifecycleSnapshot { return $null }
function Write-LifecycleDiff { param($Before, $After, $Label) return $false }
'@ | Set-Content (Join-Path $Tree 'tools\lib\Lib-AvbLifecycle.ps1') -Encoding UTF8
Copy-Item (Join-Path $RepoRoot 'src\avb_integration_fixed.c') (Join-Path $Tree 'src\avb_integration_fixed.c')
Copy-Item (Join-Path $RepoRoot 'include\intel_pci_ids.h')     (Join-Path $Tree 'include\intel_pci_ids.h')
$TreeRunner   = Join-Path $Tree 'tools\test\Run-Tests-CI.ps1'
$ManifestDir  = Join-Path $Tree 'build\tools\avb_test\x64\Debug'
$ManifestPath = Join-Path $ManifestDir 'test-build-manifest.json'
New-Item -ItemType Directory -Path $ManifestDir -Force | Out-Null

$Classes = 'test_sbprov_halter=Init;test_sbprov_disabled=ReadOnly;test_sbprov_current=ReadOnly;test_sbprov_stale=ReadOnly;' +
           'test_sbprov_mismatch=ReadOnly;test_sbprov_newmtime=ReadOnly;test_sbprov_oldmtime=ReadOnly;test_sbprov_missing=ReadOnly;' +
           'test_sbprov_failed=ReadOnly;test_sbprov_skipped=ReadOnly;test_sbprov_nomanifest=ReadOnly;test_sbprov_wrongcfg=ReadOnly;' +
           'test_sbprov_diag_rev=ReadOnly;test_sbprov_diag_stale=ReadOnly;test_sbprov_diag_mismatch=ReadOnly;test_sbprov_diag_failed=ReadOnly;' +
           'test_sbprov_diag_disabled=ReadOnly;test_sbprov_diag_init=Init'

function New-Fake([string]$Name, [string]$Action = '') {
    $p = Join-Path $Fakes "$Name.ps1"
    $ran = $RanLog.Replace("'", "''")
    $body = "Add-Content -LiteralPath '$ran' -Value ('RAN $Name')`r`n$Action`r`nWrite-Host '  [PASS] TC-SBPROV-001: $Name ok'`r`nexit 0`r`n"
    Set-Content -LiteralPath $p -Value $body -Encoding UTF8
    return $p
}
function Get-Entry([string]$Path) { return ('ps1:' + $Path.Replace('\', '/')) }
function Get-Sha([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Get-ShaOfText([string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text)) | ForEach-Object { $_.ToString('X2') }) -join '') } finally { $sha.Dispose() }
}
function New-MEntry([string]$Name, [string]$Status, [bool]$Enabled = $true, [string]$Sha = $null, [string]$Reason = '', $Dirty = $false, $Digest = $null) {
    return [ordered]@{ name = $Name; type = 'sandbox-fake'; enabled = $Enabled; status = $Status; reason = $Reason; artifact = "$Name.ps1"; sha256 = $Sha
                       sourceRevision = 'sandbox-rev'; sourceDirty = $Dirty; sourceDigest = $Digest }
}
function Write-Manifest([object[]]$Entries, [string]$Configuration = 'Debug') {
    $m = [ordered]@{ schemaVersion = 1; producer = 'test_hil_binary_provenance.ps1'; configuration = $Configuration; platform = 'x64'; entries = $Entries }
    ($m | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $ManifestPath -Encoding UTF8
}

function New-StateFile([string]$Path) {
    $state = [ordered]@{
        adapters = @(
            [ordered]@{ InstanceId = 'PCI\VEN_8086&DEV_125B&SUBSYS_00008086&REV_04\SB01'; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = 'SB I226' },
            [ordered]@{ InstanceId = 'PCI\VEN_8086&DEV_1533&SUBSYS_00008086&REV_03\SB02'; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = 'SB I210' }
        )
        clock = @(
            [ordered]@{ Index = 0; Did = '0x125B'; Ok = $true; Timinca = 0x18000000; Tsauxc = 0 },
            [ordered]@{ Index = 1; Did = '0x1533'; Ok = $true; Timinca = 0;          Tsauxc = 0 }
        )
    }
    ($state | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $Path -Encoding UTF8
}
function Edit-StateSnippet([string]$Edit) {
    return "`$sf = `$env:AVB_TEST_ADAPTER_STATE_FILE; `$s = Get-Content -LiteralPath `$sf -Raw | ConvertFrom-Json; $Edit; " +
           "(`$s | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath `$sf -Encoding UTF8"
}

function Invoke-Sandbox {
    param([string]$Name, [string[]]$Tests, [string]$Suite = 'HardwareUnit', [string]$SourceRevision = 'sandbox-rev', [string]$SourceDirty = '0',
          [string]$SourceMode = '', [string]$SourceDigest = '', [string]$RunnerArgs = '', [hashtable]$ExtraEnv = @{}, [switch]$DefaultMode)
    # The sandbox clears GITHUB_ACTIONS / AVB_HIL_EXPECTED_REVISION (CI provenance is emulated by the SOURCE_* variables), so
    # a bare call is a manual local run, which reports provenance without enforcing it (Q 2026-11-03).  Every rule test
    # here asks for enforcement explicitly; -DefaultMode runs the bare call (TEST-HILPROV-069/070).
    if (-not $DefaultMode -and $RunnerArgs -notmatch '-LocalDiagnostic|-EnforceProvenance') { $RunnerArgs = "$RunnerArgs -EnforceProvenance" }
    $dir  = Join-Path $Tmp $Name
    $logs = Join-Path $dir 'logs'
    New-Item -ItemType Directory -Path $logs -Force | Out-Null
    $stateFile = Join-Path $dir 'state.json'
    New-StateFile $stateFile
    if (Test-Path $RanLog) { Remove-Item $RanLog -Force }
    $envs = [ordered]@{
        AVB_TEST_SANDBOX = '1'; AVB_TEST_ADAPTER_STATE_FILE = $stateFile; AVB_TEST_SANDBOX_CLASSES = $Classes
        AVB_TEST_STATE_SETTLE_SECONDS = '1'; GITHUB_ACTIONS = ''; GITHUB_ENV = ''; AVB_HIL_TARGET_DID = ''
        AVB_HIL_AUTHORIZE_UNSAFE = ''; AVB_TEST_HEALTH_FAIL_AFTER = ''
        AVB_TEST_SANDBOX_SOURCE_REVISION = $SourceRevision; AVB_TEST_SANDBOX_SOURCE_DIRTY = $SourceDirty
        AVB_TEST_SANDBOX_SOURCE_MODE = $SourceMode; AVB_TEST_SANDBOX_SOURCE_DIGEST = $SourceDigest; AVB_HIL_EXPECTED_REVISION = ''
    }
    foreach ($k in $ExtraEnv.Keys) { $envs[$k] = $ExtraEnv[$k] }
    $lines = @()
    foreach ($k in $envs.Keys) {
        if ($envs[$k] -eq '') { $lines += "Remove-Item Env:$k -ErrorAction SilentlyContinue" }
        else { $lines += ("`$env:{0} = '{1}'" -f $k, $envs[$k].Replace("'", "''")) }
    }
    $testsLit = ($Tests | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', '
    $lines += "& '$TreeRunner' -Suite $Suite -Tests @($testsLit) -TestTimeoutSeconds 60 -Configuration Debug -LogsDir '$logs' $RunnerArgs"
    $lines += 'exit $LASTEXITCODE'
    $wrapper = Join-Path $dir 'wrapper.ps1'
    $lines | Set-Content -LiteralPath $wrapper -Encoding UTF8
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$wrapper`""
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $dir
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(300000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT'; Xml = ''; Ran = @() } }
    $xml = (Get-ChildItem $logs -Filter 'junit-*.xml' -ErrorAction SilentlyContinue | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n"
    $ran = @(); if (Test-Path $RanLog) { $ran = @(Get-Content $RanLog) }
    $docs = @(Get-ChildItem $logs -Filter 'results-*.json' -ErrorAction SilentlyContinue)
    $doc = if ($docs.Count -eq 1) { Get-Content -LiteralPath $docs[0].FullName -Raw | ConvertFrom-Json } else { $null }
    return @{ Exit = $p.ExitCode; Out = ($o.Result + "`n" + $e.Result); Xml = $xml; Ran = $ran; Doc = $doc; DocCount = $docs.Count }
}
function Get-Rec($r, [string]$Name) { if ($null -eq $r.Doc) { return $null }; return @($r.Doc.records | Where-Object { $_.name -match [regex]::Escape($Name) -and -not $_.check })[0] }
function Tail($r) { return (($r.Out -split "`n" | Select-Object -Last 20) -join ' | ') }
function Get-RanCount($r, [string]$Name) { return @($r.Ran | Where-Object { $_ -eq "RAN $Name" }).Count }
function Test-ProvBlocked($r, [string]$Name, [string]$ReasonRx = '.') {
    return ((Get-RanCount $r $Name) -eq 0) -and
           ($r.Out -match ("\[BLOCKED\] TC-SAFETY-GATE-002: [^\r\n]*{0}[^\r\n]*provenance: [^\r\n]*{1}" -f [regex]::Escape($Name), $ReasonRx))
}
function Show-Prov($r, [string]$Name) {
    $l = @($r.Out -split "`n" | Where-Object { $_ -match [regex]::Escape($Name) -and $_ -match 'BLOCKED|RAN|SKIP' } | Select-Object -First 1)
    return ("ran={0}; line={1}" -f (Get-RanCount $r $Name), $(if ($l.Count) { $l[0].Trim() } else { '<none>' }))
}

if (([System.IO.File]::ReadAllText($TreeRunner) + [System.IO.File]::ReadAllText((Join-Path $Tree 'tools\lib\AvbTestExecution.ps1'))) -notmatch '\$env:AVB_TEST_SANDBOX\b') {   # runner + its executor (#486)
    tc_fail 'TEST-HILPROV-000-runner-sandbox-available' 'runner has no sandbox mode - behavioral cases NOT executed (they would open the real device)'
    Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
    exit 1
}

# --- Run A: exact replica of 09:14:39 - HALT, then a ReadOnly item whose build entry is Disabled ----------
$pHalter   = New-Fake 'test_sbprov_halter' (Edit-StateSnippet "`$a = @(`$s.adapters | Where-Object { `$_.InstanceId -match 'DEV_1533' })[0]; `$a.AdminStatus = 'Down'")
$pDisabled = New-Fake 'test_sbprov_disabled' "Write-Host 'stale binary: would issue SETUP_TAS/SETUP_FP/SETUP_PTM'"
Write-Manifest @(
    (New-MEntry 'test_sbprov_halter' 'built' $true (Get-Sha $pHalter)),
    (New-MEntry 'test_sbprov_disabled' 'disabled' $false $null 'KM placeholder only (mirrors Build-Tests.ps1 test_tsn_ioctl_handlers)')
)
# Q 2026-10-28: a cleanup difference (the halter's adapter change) no longer halts.  #458 (comment 7008463710,
# 2026-11-19): a machine record HALTED by an EARLIER run's loss of control is history, no halt either (was the source of
# this replica's halt).  The active halt now comes from a current run-level condition the runner still halts for: a
# non-elevated token (AVB_TEST_SANDBOX_ELEVATED = '0').  What 001 tests is unchanged: provenance blocks first.
$rA = Invoke-Sandbox 'runA' @((Get-Entry $pHalter), (Get-Entry $pDisabled)) -ExtraEnv @{ AVB_TEST_SANDBOX_ELEVATED = '0' }
tc_check 'TEST-HILPROV-000-fixture-reproduces-halt-before-readonly-item' ($rA.Out -match '\[HALT\] state-integrity halt') (Tail $rA)
tc_check 'TEST-HILPROV-001-disabled-build-entry-blocks-dispatch-even-readonly-during-halt' (Test-ProvBlocked $rA 'test_sbprov_disabled' 'Disabled') (Show-Prov $rA 'test_sbprov_disabled')

# --- Run B: provenance matrix ---------------------------------------------------------------------------
$pCurrent  = New-Fake 'test_sbprov_current'
$pStale    = New-Fake 'test_sbprov_stale'
$pMismatch = New-Fake 'test_sbprov_mismatch'
$pNewMtime = New-Fake 'test_sbprov_newmtime'
$pOldMtime = New-Fake 'test_sbprov_oldmtime'
$pFailed   = New-Fake 'test_sbprov_failed'
$pSkipped  = New-Fake 'test_sbprov_skipped'
$pMissing  = Join-Path $Fakes 'test_sbprov_missing.ps1'      # listed as built but the artifact is absent
(Get-Item -LiteralPath $pNewMtime).LastWriteTime = (Get-Date).AddDays(1)
(Get-Item -LiteralPath $pOldMtime).LastWriteTime = Get-Date '2020-01-01'
Write-Manifest @(
    (New-MEntry 'test_sbprov_current'  'built' $true (Get-Sha $pCurrent)),
    (New-MEntry 'test_sbprov_mismatch' 'built' $true (Get-ShaOfText 'content produced by the current build')),
    (New-MEntry 'test_sbprov_newmtime' 'built' $true (Get-ShaOfText 'content produced by the current build (newmtime)')),
    (New-MEntry 'test_sbprov_oldmtime' 'built' $true (Get-Sha $pOldMtime)),
    (New-MEntry 'test_sbprov_missing'  'built' $true (Get-ShaOfText 'missing')),
    (New-MEntry 'test_sbprov_failed'   'failed' $true $null 'compiler exit code 2 or output missing'),
    (New-MEntry 'test_sbprov_skipped'  'skipped' $true $null 'VS dev shell not initialized (nmake not invoked)')
)   # test_sbprov_stale deliberately absent: not produced by the current build
$rB = Invoke-Sandbox 'runB' @((Get-Entry $pCurrent), (Get-Entry $pStale), (Get-Entry $pMismatch), (Get-Entry $pNewMtime), (Get-Entry $pOldMtime),
                              (Get-Entry $pMissing), (Get-Entry $pFailed), (Get-Entry $pSkipped))

tc_check 'TEST-HILPROV-002-artifact-absent-from-current-build-manifest-is-blocked' (Test-ProvBlocked $rB 'test_sbprov_stale' 'not recorded') (Show-Prov $rB 'test_sbprov_stale')
tc_check 'TEST-HILPROV-003-artifact-sha256-mismatch-is-blocked' (Test-ProvBlocked $rB 'test_sbprov_mismatch' 'SHA256 mismatch') (Show-Prov $rB 'test_sbprov_mismatch')
tc_check 'TEST-HILPROV-004-newer-mtime-does-not-authorize-a-mismatched-artifact' (Test-ProvBlocked $rB 'test_sbprov_newmtime' 'SHA256 mismatch') (Show-Prov $rB 'test_sbprov_newmtime')
tc_check 'TEST-HILPROV-005-authorized-current-build-artifact-runs' ((Get-RanCount $rB 'test_sbprov_current') -eq 1) (Show-Prov $rB 'test_sbprov_current')
tc_check 'TEST-HILPROV-006-old-mtime-does-not-block-an-authorized-artifact' ((Get-RanCount $rB 'test_sbprov_oldmtime') -eq 1) (Show-Prov $rB 'test_sbprov_oldmtime')
# Hardware suites are mandatory verification (Q 2026-11-03): a missing binary is [BUILD-FAIL], no longer a skip.
tc_check 'TEST-HILPROV-007-missing-artifact-is-not-executed' `
    (((Get-RanCount $rB 'test_sbprov_missing') -eq 0) -and ($rB.Out -match 'test_sbprov_missing\.ps1 \[BUILD-FAIL\] binary not found|TC-SAFETY-GATE-00[12]: [^\r\n]*test_sbprov_missing')) (Show-Prov $rB 'test_sbprov_missing')
tc_check 'TEST-HILPROV-008-provenance-blocks-fail-the-suite' ($rB.Exit -eq 1) ("expected exit 1; observed exit {0}" -f $rB.Exit)
tc_check 'TEST-HILPROV-015-failed-build-entry-is-blocked' (Test-ProvBlocked $rB 'test_sbprov_failed' "status is 'failed'") (Show-Prov $rB 'test_sbprov_failed')
tc_check 'TEST-HILPROV-016-skipped-build-entry-is-blocked' (Test-ProvBlocked $rB 'test_sbprov_skipped' "status is 'skipped'") (Show-Prov $rB 'test_sbprov_skipped')
tc_check 'TEST-HILPROV-018-provenance-block-is-a-junit-failure' `
    ($rB.Xml -match '<testcase name="TC-SAFETY-GATE-002: [^"]*test_sbprov_stale[^"]*"[^>]*><failure') ("junit length={0}" -f $rB.Xml.Length)

# --- Run C: no manifest at all -> every non-repository artifact blocked ----------------------------------
$pNoMan = New-Fake 'test_sbprov_nomanifest'
Remove-Item -LiteralPath $ManifestPath -Force
$rC = Invoke-Sandbox 'runC' @((Get-Entry $pNoMan))
tc_check 'TEST-HILPROV-013-missing-manifest-blocks-and-fails-the-suite' ((Test-ProvBlocked $rC 'test_sbprov_nomanifest' 'manifest not found') -and $rC.Exit -eq 1) (Show-Prov $rC 'test_sbprov_nomanifest')

# --- Run D: manifest of another configuration -------------------------------------------------------------
$pWrongCfg = New-Fake 'test_sbprov_wrongcfg'
Write-Manifest @((New-MEntry 'test_sbprov_wrongcfg' 'built' $true (Get-Sha $pWrongCfg))) -Configuration 'Release'
$rD = Invoke-Sandbox 'runD' @((Get-Entry $pWrongCfg))
tc_check 'TEST-HILPROV-014-manifest-of-another-configuration-is-rejected' (Test-ProvBlocked $rD 'test_sbprov_wrongcfg' "configuration 'Release'") (Show-Prov $rD 'test_sbprov_wrongcfg')

# --- Run F/G: checkout moved to another commit / tracked sources edited after the build -------------------
$pRev = New-Fake 'test_sbprov_wrongcfg'
Write-Manifest @((New-MEntry 'test_sbprov_wrongcfg' 'built' $true (Get-Sha $pRev)))
$rF = Invoke-Sandbox 'runF' @((Get-Entry $pRev)) -SourceRevision 'sandbox-rev-NEXT'
tc_check 'TEST-HILPROV-037-checkout-at-new-commit-without-rebuild-is-blocked' `
    ((Test-ProvBlocked $rF 'test_sbprov_wrongcfg' "built from revision 'sandbox-rev' but the checkout is 'sandbox-rev-NEXT'") -and $rF.Exit -eq 1) (Show-Prov $rF 'test_sbprov_wrongcfg')
$rG = Invoke-Sandbox 'runG' @((Get-Entry $pRev)) -SourceDirty '1'
tc_check 'TEST-HILPROV-038-dirty-checkout-at-same-head-is-blocked' `
    ((Test-ProvBlocked $rG 'test_sbprov_wrongcfg' 'uncommitted tracked changes') -and $rG.Exit -eq 1) (Show-Prov $rG 'test_sbprov_wrongcfg')
$rH = Invoke-Sandbox 'runH' @((Get-Entry $pRev))
tc_check 'TEST-HILPROV-039-same-clean-revision-control-runs' ((Get-RanCount $rH 'test_sbprov_wrongcfg') -eq 1) (Show-Prov $rH 'test_sbprov_wrongcfg')

# --- Run L: local pre-commit provenance end to end (uncommitted working tree, build-input digest) -----------
$dgL = ('C' * 64)
$pLoc = New-Fake 'test_sbprov_wrongcfg'
Write-Manifest @((New-MEntry 'test_sbprov_wrongcfg' 'built' $true (Get-Sha $pLoc) '' $true $dgL))
$rL1 = Invoke-Sandbox 'runL1' @((Get-Entry $pLoc)) -SourceDirty '1' -SourceMode 'local' -SourceDigest $dgL
tc_check 'TEST-HILPROV-050-local-uncommitted-build-runs-and-is-labelled-local-evidence' `
    (((Get-RanCount $rL1 'test_sbprov_wrongcfg') -eq 1) -and ($rL1.Out -match '\[LOCAL-EVIDENCE\]') -and ($rL1.Out -match "provenance mode: local; build-input digest: $dgL")) (Show-Prov $rL1 'test_sbprov_wrongcfg')
$rL2 = Invoke-Sandbox 'runL2' @((Get-Entry $pLoc)) -SourceDirty '1' -SourceMode 'local' -SourceDigest ('D' * 64)
tc_check 'TEST-HILPROV-051-local-edit-after-build-blocks-the-binary-and-fails-the-suite' `
    ((Test-ProvBlocked $rL2 'test_sbprov_wrongcfg' 'build inputs changed after') -and $rL2.Exit -eq 1) (Show-Prov $rL2 'test_sbprov_wrongcfg')
$rL3 = Invoke-Sandbox 'runL3' @((Get-Entry $pLoc)) -SourceDigest $dgL
tc_check 'TEST-HILPROV-052-ci-mode-rejects-a-local-worktree-build-despite-matching-digest' `
    ((Test-ProvBlocked $rL3 'test_sbprov_wrongcfg' 'uncommitted or unknown source state') -and $rL3.Exit -eq 1 -and ($rL3.Out -notmatch '\[LOCAL-EVIDENCE\]')) (Show-Prov $rL3 'test_sbprov_wrongcfg')
# --- Run M..S: manual LOCAL_DIAGNOSTIC mode (Run-Tests-CI.ps1 -LocalDiagnostic) vs. trusted CI -------------------------
# Incident 2026-11-02 (logs\FullSuite_20261102_195810.log): Debug test binaries built at e6f7326 (another branch) were
# BLOCKED(PROVENANCE) after the checkout moved to 9c2f228 - 21 manually started runs, nothing executed.  Q 2026-11-02:
# manually initiated local runs are diagnostic; they execute existing binaries whatever their revision, build-input digest
# or manifest record, report the unverified provenance per item and are evidence class LOCAL_DIAGNOSTIC.  Without the
# switch nothing changes; under CI the switch is refused before anything runs.
function P($o, [string]$n) { if ($null -ne $o -and $o.PSObject.Properties[$n]) { return $o.$n }; return $null }
$pDRev = New-Fake 'test_sbprov_diag_rev'; $pDStale = New-Fake 'test_sbprov_diag_stale'; $pDMis = New-Fake 'test_sbprov_diag_mismatch'
$pDFail = New-Fake 'test_sbprov_diag_failed'; $pDDis = New-Fake 'test_sbprov_diag_disabled'
$diagManifest = @(
    (New-MEntry 'test_sbprov_diag_rev'      'built' $true (Get-Sha $pDRev)),
    (New-MEntry 'test_sbprov_diag_mismatch' 'built' $true (Get-ShaOfText 'content produced by another build')),
    (New-MEntry 'test_sbprov_diag_failed'   'failed' $true $null 'compiler exit code 2 or output missing'),
    (New-MEntry 'test_sbprov_diag_disabled' 'disabled' $false $null 'entry is Disabled in Build-Tests.ps1')
)   # test_sbprov_diag_stale deliberately absent from the manifest
$diagEntries = @((Get-Entry $pDRev), (Get-Entry $pDStale), (Get-Entry $pDMis), (Get-Entry $pDFail), (Get-Entry $pDDis))
$diagNames = @('test_sbprov_diag_rev', 'test_sbprov_diag_stale', 'test_sbprov_diag_mismatch', 'test_sbprov_diag_failed', 'test_sbprov_diag_disabled')
Write-Manifest $diagManifest
# Checkout moved (other revision), tracked edits, different build-input digest: every provenance rule is violated.
$rM = Invoke-Sandbox 'runM' $diagEntries -SourceRevision 'sandbox-rev-NEXT' -SourceDirty '1' -SourceMode 'local' -SourceDigest ('E' * 64) -RunnerArgs '-LocalDiagnostic'
$mBad = @()
foreach ($n in $diagNames) {
    if ((Get-RanCount $rM $n) -ne 1) { $mBad += "$n ran $(Get-RanCount $rM $n)x" }
    $rec = Get-Rec $rM $n
    if ($null -eq $rec) { $mBad += "${n}: no results record"; continue }
    $pv = P $rec 'provenance'
    if (-not $rec.executed -or $rec.verdict -ne 'PASSED') { $mBad += "${n}: executed=$($rec.executed) verdict=$($rec.verdict)" }
    if ((P $pv 'verified') -ne $false -or -not (P $pv 'reason')) { $mBad += "${n}: provenance=$(if ($pv) { $pv | ConvertTo-Json -Compress } else { '<none>' })" }
}
tc_check 'TEST-HILPROV-060-local-diagnostic-executes-existing-binaries-of-another-revision-digest-or-build' `
    (($mBad.Count -eq 0) -and ($rM.Out -notmatch '\[BLOCKED\] TC-SAFETY-GATE-002') -and ($rM.Exit -eq 0)) ("exit={0}; {1}" -f $rM.Exit, ($mBad -join '; '))
# Exact replica of the 2026-11-02 block: local mode, clean checkout, build-input digest unchanged, only the revision moved
# (log: "provenance mode: local; build-input digest: 49E13..." = manifest digest; built at e6f7326, checkout 9c2f228).
$dgR = ('F' * 64)
Write-Manifest @((New-MEntry 'test_sbprov_diag_rev' 'built' $true (Get-Sha $pDRev) '' $false $dgR))
$rR = Invoke-Sandbox 'runR' @((Get-Entry $pDRev)) -SourceRevision 'sandbox-rev-NEXT' -SourceDirty '0' -SourceMode 'local' -SourceDigest $dgR -RunnerArgs '-LocalDiagnostic'
$recRev = Get-Rec $rR 'test_sbprov_diag_rev'
tc_check 'TEST-HILPROV-061-local-diagnostic-reports-why-provenance-is-unverified-per-item' `
    (((Get-RanCount $rR 'test_sbprov_diag_rev') -eq 1) -and ($rR.Exit -eq 0) -and
     ((P (P $recRev 'provenance') 'reason') -match "built from revision 'sandbox-rev' but the checkout is 'sandbox-rev-NEXT'") -and
     ($rR.Out -match "\[LOCAL_DIAGNOSTIC\] TC-SAFETY-GATE-002: [^\r\n]*test_sbprov_diag_rev[^\r\n]*provenance NOT verified: [^\r\n]*built from revision")) `
    ("ran={0} exit={1} recorded reason='{2}' | line={3}" -f (Get-RanCount $rR 'test_sbprov_diag_rev'), $rR.Exit, (P (P $recRev 'provenance') 'reason'),
     ((($rR.Out -split "`n") | Where-Object { $_ -match 'LOCAL_DIAGNOSTIC\] TC-SAFETY-GATE-002[^\r\n]*diag_rev' } | Select-Object -First 1)))
Write-Manifest $diagManifest
# Evidence class: the real decision function (outside the sandbox a diagnostic run is LOCAL_DIAGNOSTIC, never ci/local);
# a sandbox run stays 'sandbox' whatever it requested, and its document records that provenance was not enforced.
$ecErr = ''; $ec = @{}
try {
    . ([scriptblock]::Create((Get-FunctionText $ExecLibPath @('Get-AvbEvidenceClass'))))
    $srcClean = @{ Mode = 'local'; Dirty = $false }; $srcDirty = @{ Mode = 'local'; Dirty = $true }
    $ec.diagClean = Get-AvbEvidenceClass -UnderGitHubActions $false -IsSandbox $false -LocalDiagnostic $true -Source $srcClean
    $ec.diagDirty = Get-AvbEvidenceClass -UnderGitHubActions $false -IsSandbox $false -LocalDiagnostic $true -Source $srcDirty
    $ec.diagSandbox = Get-AvbEvidenceClass -UnderGitHubActions $false -IsSandbox $true -LocalDiagnostic $true -Source $srcDirty
    $ec.strictDirty = Get-AvbEvidenceClass -UnderGitHubActions $false -IsSandbox $false -LocalDiagnostic $false -Source $srcDirty
    $ec.strictClean = Get-AvbEvidenceClass -UnderGitHubActions $false -IsSandbox $false -LocalDiagnostic $false -Source $srcClean
    $ec.ci = Get-AvbEvidenceClass -UnderGitHubActions $true -IsSandbox $false -LocalDiagnostic $false -Source @{ Mode = 'ci'; Dirty = $false }
} catch { $ecErr = $_.Exception.Message }
tc_check 'TEST-HILPROV-062-local-diagnostic-evidence-class-is-never-ci-or-local' `
    (($ecErr -eq '') -and $ec.diagClean -eq 'LOCAL_DIAGNOSTIC' -and $ec.diagDirty -eq 'LOCAL_DIAGNOSTIC' -and $ec.diagSandbox -eq 'sandbox' -and
     $ec.strictDirty -eq 'local-pre-commit' -and $ec.strictClean -eq 'local' -and $ec.ci -eq 'ci' -and
     ((P $rM.Doc 'evidenceClass') -eq 'sandbox') -and ((P $rM.Doc 'provenanceEnforced') -eq $false)) `
    ("err={0} classes={1} | sandbox doc: docs={2} evidenceClass={3} provenanceEnforced={4}" -f $ecErr, (($ec.Keys | Sort-Object | ForEach-Object { "$_=$($ec[$_])" }) -join ','),
     $rM.DocCount, (P $rM.Doc 'evidenceClass'), (P $rM.Doc 'provenanceEnforced'))

# Verified artifact in diagnostic mode: provenance recorded as verified, evidence still LOCAL_DIAGNOSTIC.
$rN = Invoke-Sandbox 'runN' @((Get-Entry $pDRev)) -RunnerArgs '-LocalDiagnostic'
$recN = Get-Rec $rN 'test_sbprov_diag_rev'
tc_check 'TEST-HILPROV-063-local-diagnostic-records-verified-provenance-without-upgrading-the-evidence' `
    (((Get-RanCount $rN 'test_sbprov_diag_rev') -eq 1) -and ((P (P $recN 'provenance') 'verified') -eq $true) -and ((P $rN.Doc 'provenanceEnforced') -eq $false) -and
     ($rN.Out -notmatch 'provenance NOT verified')) ("ran={0} verified={1} provenanceEnforced={2}" -f (Get-RanCount $rN 'test_sbprov_diag_rev'), (P (P $recN 'provenance') 'verified'), (P $rN.Doc 'provenanceEnforced'))

# Hardware safety is not relaxed: during a halt an Init item of unverified provenance stays BLOCKED(SAFETY); ReadOnly runs.
$pDInit = New-Fake 'test_sbprov_diag_init'
# The halt is a current run-level condition (non-elevated token); since #458 an earlier run's HALTED record is no halt.
$rS = Invoke-Sandbox 'runS' @((Get-Entry $pDInit), (Get-Entry $pDStale)) -SourceRevision 'sandbox-rev-NEXT' -RunnerArgs '-LocalDiagnostic' -ExtraEnv @{ AVB_TEST_SANDBOX_ELEVATED = '0' }
$recSI = Get-Rec $rS 'test_sbprov_diag_init'
tc_check 'TEST-HILPROV-064-local-diagnostic-keeps-safety-class-and-halt-rules' `
    (((Get-RanCount $rS 'test_sbprov_diag_init') -eq 0) -and ((P $recSI 'verdict') -eq 'BLOCKED(SAFETY)') -and ((Get-RanCount $rS 'test_sbprov_diag_stale') -eq 1) -and ($rS.Exit -ne 0)) `
    ("init: ran={0} verdict={1} | readonly ran={2} | exit={3}" -f (Get-RanCount $rS 'test_sbprov_diag_init'), (P $recSI 'verdict'), (Get-RanCount $rS 'test_sbprov_diag_stale'), $rS.Exit)

# Trusted CI: the switch is refused before anything runs (no item, no results document).
$rCiG = Invoke-Sandbox 'runCiG' @((Get-Entry $pDRev)) -SourceRevision 'sandbox-rev-NEXT' -RunnerArgs '-LocalDiagnostic' -ExtraEnv @{ GITHUB_ACTIONS = 'true' }
$rCiE = Invoke-Sandbox 'runCiE' @((Get-Entry $pDRev)) -SourceRevision 'sandbox-rev-NEXT' -RunnerArgs '-LocalDiagnostic' -ExtraEnv @{ AVB_HIL_EXPECTED_REVISION = ('a' * 40) }
tc_check 'TEST-HILPROV-065-local-diagnostic-requested-under-ci-fails-closed' `
    (($rCiG.Exit -eq 1) -and ($rCiG.Ran.Count -eq 0) -and ($rCiG.DocCount -eq 0) -and ($rCiG.Out -match '\[FAIL\] -LocalDiagnostic is refused') -and
     ($rCiE.Exit -eq 1) -and ($rCiE.Ran.Count -eq 0) -and ($rCiE.DocCount -eq 0) -and ($rCiE.Out -match '\[FAIL\] -LocalDiagnostic is refused')) `
    ("GITHUB_ACTIONS: exit={0} ran={1} docs={2} | AVB_HIL_EXPECTED_REVISION: exit={3} ran={4} docs={5} | {6}" -f $rCiG.Exit, $rCiG.Ran.Count, $rCiG.DocCount, $rCiE.Exit, $rCiE.Ran.Count, $rCiE.DocCount, (Tail $rCiG))

# Without the switch the same binaries stay blocked: CI (default) and the strict local mode, unchanged.
$rP = Invoke-Sandbox 'runP' $diagEntries -SourceRevision 'sandbox-rev-NEXT'
$rO = Invoke-Sandbox 'runO' $diagEntries -SourceRevision 'sandbox-rev-NEXT' -SourceDirty '1' -SourceMode 'local' -SourceDigest ('E' * 64)
$pBad = @()
foreach ($r in @(@{ N = 'ci'; R = $rP }, @{ N = 'local'; R = $rO })) {
    foreach ($n in $diagNames) { if (-not (Test-ProvBlocked $r.R $n)) { $pBad += "$($r.N): $(Show-Prov $r.R $n)" } }
    if ($r.R.Exit -ne 1 -or (P $r.R.Doc 'provenanceEnforced') -ne $true) {
        $pBad += "$($r.N): exit=$($r.R.Exit) provenanceEnforced=$(P $r.R.Doc 'provenanceEnforced')" }
}
tc_check 'TEST-HILPROV-066-without-local-diagnostic-the-same-binaries-stay-blocked-ci-and-strict-local' ($pBad.Count -eq 0) ($pBad -join '; ')

# A test that was never started is reported as not started, never as a run test or an executed functional failure.
tc_check 'TEST-HILPROV-067-summary-separates-not-started-items-from-executed-failures' `
    (($rP.Out -match 'Total\s+: 5 \(0 executed, 5 not started\)') -and ($rP.Out -match 'OVERALL: 5 item\(s\) NOT STARTED') -and
     ($rP.Out -notmatch 'OVERALL: \d+ test\(s\) FAILED') -and ($rP.Out -notmatch '\b5 ran\b') -and
     ($rM.Out -match 'Total\s+: 5 \(5 executed, 0 not started\)')) `
    ("ci: {0}" -f ((($rP.Out -split "`n") | Where-Object { $_ -match 'Total|OVERALL' }) -join ' | '))

# STATIC: every manually initiated entry point requests LOCAL_DIAGNOSTIC; no workflow does.
$sBad = @()
$rtTxt   = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'))
$lsTxt   = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\archive\deprecated\LocalSuites.ps1'))
try {
    . ([scriptblock]::Create((Get-FunctionText (Join-Path $RepoRoot 'tools\test\Run-Tests-Elevated.ps1') @('ConvertTo-AvbPsLiteral', 'New-AvbElevatedCommand'))))
    foreach ($rj in '', 'C:\r\x.json') {
        $cmdE = New-AvbElevatedCommand -Configuration 'Debug' -TestName 'test_x' -TestArgs '' -TestExecutable '' -Full $false -LogFile '' `
                    -Suite 'HardwareUnit' -ResultsJson $rj -RunTestsScript 'C:\t\Run-Tests.ps1'
        # -Suite runs through Run-Tests.ps1 too (#486), whose every run requests LOCAL_DIAGNOSTIC (checked below)
        if ($cmdE -notmatch "& 'C:\\t\\Run-Tests\.ps1' [^;]*-Suite HardwareUnit" -or $cmdE -match 'Run-Tests-CI') { $sBad += "Run-Tests-Elevated -Suite command does not run Run-Tests.ps1 (ResultsJson '$rj'): $cmdE" }
    }
} catch { $sBad += "Run-Tests-Elevated functions: $($_.Exception.Message)" }
if ($rtTxt -notmatch '\$options = @\{[^}]*LocalDiagnostic = \$true') { $sBad += 'Run-Tests.ps1 Invoke-AvbLocalRun does not request LocalDiagnostic' }
if ($lsTxt -notmatch '& \$RunCI -Suite \$Suite -Configuration \$Configuration -ResultsJson \$json -PriorResultsDir \$ReportDir -LocalDiagnostic') { $sBad += 'LocalSuites does not pass -LocalDiagnostic' }
foreach ($wf in @(Get-ChildItem (Join-Path $RepoRoot '.github\workflows') -Filter '*.yml')) {
    if ([System.IO.File]::ReadAllText($wf.FullName) -match 'LocalDiagnostic') { $sBad += "workflow $($wf.Name) mentions LocalDiagnostic" }
}
tc_check 'TEST-HILPROV-068-static-manual-entry-points-request-local-diagnostic-no-workflow-does' ($sBad.Count -eq 0) ($sBad -join '; ')

# Direct dispatcher invocation (Q 2026-11-03): outside CI a bare Run-Tests-CI.ps1 call (Check-System.ps1,
# Run-DriverBenchmark.ps1, scripts/build_and_test.ps1, an operator) is a manual local run - provenance reported, not enforced.
$rDef = Invoke-Sandbox 'runDef' $diagEntries -SourceRevision 'sandbox-rev-NEXT' -SourceDirty '1' -SourceMode 'local' -SourceDigest ('E' * 64) -DefaultMode
$dBad = @()
foreach ($n in $diagNames) {
    $rec = Get-Rec $rDef $n
    if ((Get-RanCount $rDef $n) -ne 1 -or $null -eq $rec -or (P (P $rec 'provenance') 'verified') -ne $false) { $dBad += "${n}: ran=$(Get-RanCount $rDef $n) $(Show-Prov $rDef $n)" }
}
tc_check 'TEST-HILPROV-069-bare-local-runner-call-reports-provenance-and-executes-without-blocking' `
    (($dBad.Count -eq 0) -and ($rDef.Exit -eq 0) -and ((P $rDef.Doc 'provenanceEnforced') -eq $false) -and ($rDef.Out -notmatch '\[BLOCKED\] TC-SAFETY-GATE-002')) `
    ("exit={0} provenanceEnforced={1}; {2}" -f $rDef.Exit, (P $rDef.Doc 'provenanceEnforced'), ($dBad -join '; '))

# The same bare call under CI (GITHUB_ACTIONS=true or an authorized HIL revision) stays enforced: no CI-accessible bypass.
$rDefCi = Invoke-Sandbox 'runDefCi' $diagEntries -SourceRevision 'sandbox-rev-NEXT' -DefaultMode -ExtraEnv @{ AVB_HIL_EXPECTED_REVISION = ('a' * 40) }
$ciBad = @(foreach ($n in $diagNames) { if (-not (Test-ProvBlocked $rDefCi $n)) { "${n}: $(Show-Prov $rDefCi $n)" } })
tc_check 'TEST-HILPROV-070-bare-runner-call-under-ci-enforces-provenance' `
    (($ciBad.Count -eq 0) -and ($rDefCi.Exit -eq 1) -and ((P $rDefCi.Doc 'provenanceEnforced') -eq $true)) `
    ("exit={0} provenanceEnforced={1}; {2} | {3}" -f $rDefCi.Exit, (P $rDefCi.Doc 'provenanceEnforced'), ($ciBad -join '; '), (Tail $rDefCi))

# Contradictory request: refused before anything runs.
$rBoth = Invoke-Sandbox 'runBoth' @((Get-Entry $pDRev)) -RunnerArgs '-LocalDiagnostic -EnforceProvenance'
tc_check 'TEST-HILPROV-071-local-diagnostic-together-with-enforce-provenance-is-refused' `
    (($rBoth.Exit -eq 1) -and ($rBoth.Ran.Count -eq 0) -and ($rBoth.DocCount -eq 0) -and ($rBoth.Out -match '\[FAIL\] -LocalDiagnostic and -EnforceProvenance')) `
    ("exit={0} ran={1} docs={2} | {3}" -f $rBoth.Exit, $rBoth.Ran.Count, $rBoth.DocCount, (Tail $rBoth))

# --- Run E: hosted Unit suite is not subject to the HIL provenance gate -----------------------------------
$pHosted = New-Fake 'test_sbprov_hosted'
Remove-Item -LiteralPath $ManifestPath -Force
$rE = Invoke-Sandbox 'runE' @((Get-Entry $pHosted)) -Suite 'Unit'
tc_check 'TEST-HILPROV-017-hosted-unit-suite-not-gated-by-hil-provenance' `
    (((Get-RanCount $rE 'test_sbprov_hosted') -eq 1) -and ($rE.Out -notmatch 'TC-SAFETY-GATE-002') -and $rE.Exit -eq 0) (Show-Prov $rE 'test_sbprov_hosted')

Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-HILPROV: dispatch does not enforce artifact provenance" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-HILPROV: dispatch enforces current-build artifact provenance" -ForegroundColor Green
exit 0
