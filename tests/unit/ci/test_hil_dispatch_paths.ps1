# test_hil_dispatch_paths.ps1
# TEST-HILPATH-*: every route that executes test binaries on the HIL machine must pass through the authoritative
# authoritative dispatcher (HIL safety classification + build provenance), or be retired.
#
# Characterization test (offline, static).  NONE of the analyzed scripts is executed.  Comments are stripped
# (PowerShell tokenizer; `rem` / `::` lines in .bat) before matching.  RED results document bypass paths that
# require migration.  Registry-declared offline checks (Q 2026-10-29): it stays RED until every route is repaired.
#
# Discovery (TEST-HILPATH-010, Q decision 4 2026-10-29): every tracked PowerShell / batch script, makefile, VS Code
# task / launch file and GitHub workflow or action - not only tools/.  A launch is recognised from the PowerShell
# syntax tree (& / . call operator, Start-Process, Invoke-Expression, cmd, a bare *.exe command, .NET Process.Start /
# ProcessStartInfo.FileName) with variables resolved through their assignments and foreach sources, from batch
# lines (with set variables), makefile recipe lines (with macros) and task / launch string arguments.  A target is a
# test program when it names a Build-Tests artifact (.exe), the shared test directory (build\tools\avb_test, $testExeDir)
# or enumerates *.exe; artifacts classified Diagnostic in $TestArtifactClassification are not test programs.
# Delegation is a graph over all dispatch-capable files; a route is gated only if every path through it is.
#
# Residual blind spots (a static scan cannot prove runtime safety; Run-Tests-CI.ps1 enforces it at runtime):
#   - commands assembled at runtime from data the scan cannot resolve (files, registry, network, user input);
#   - copies or renames of test binaries outside build\tools\avb_test and outside the Build-Tests names;
#   - programs that start other programs (compiled tests: TEST-HILSUITE spawn checks), untracked or external files
#     (external/ submodules, user profiles, scheduled tasks), and commands typed by hand in a console.
#
# Classification of a dispatch-capable file:
#   supported       - the authoritative dispatcher (Run-Tests-CI.ps1)
#   gated           - active route: must execute test programs only through gated routes, on every path
#   Registry-declared archived class  - tools/archive/** kept for audit/reproduction; delegates only through gated routes
#   Registry-declared offline class    - Registry-declared offline source check; launch text is fixture data or a sandboxed runner copy
#   Registry-declared hosted-only class   - registry-declared hosted static check; may delegate only to registry-declared validation scripts

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent
$registryPath = Join-Path $RepoRoot 'tests\Registry.json'
$Registry = Get-Content -LiteralPath $registryPath -Raw | ConvertFrom-Json
$DispatchPolicy = $Registry.dispatchPathPolicy

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-HILPATH: test-binary dispatch paths vs. the authoritative HIL dispatcher (static)" -ForegroundColor Cyan

# Per-invocation caches (performance, 2026-10-29): each file is read, tokenized and parsed once per test run.  Files do
# not change during the run, so every check sees exactly the text / syntax tree it saw before the caches.
$script:CodeTextCache = @{}
$script:AstCache = @{}
function Get-ParsedAst([string]$Path) {
    if (-not $script:AstCache.ContainsKey($Path)) { $script:AstCache[$Path] = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null) }
    return $script:AstCache[$Path]
}
function Get-CodeText([string]$Path) {
    if ($script:CodeTextCache.ContainsKey($Path)) { return $script:CodeTextCache[$Path] }
    $raw = [System.IO.File]::ReadAllText($Path)
    if ($Path -match '\.(bat|cmd)$') {
        $text = ((($raw -split "`r?`n") | Where-Object { $_ -notmatch '^\s*(@?rem\b|::)' }) -join "`n")
    } else {
        $errs = $null
        $toks = [System.Management.Automation.PSParser]::Tokenize($raw, [ref]$errs)
        $sb = New-Object System.Text.StringBuilder
        foreach ($t in $toks) {
            if ($t.Type -eq 'Comment') { continue }
            if ($t.Type -eq 'Variable') { [void]$sb.Append('$') }   # tokenizer drops the sigil from variable tokens
            [void]$sb.Append($t.Content).Append(' ')
        }
        $text = $sb.ToString()
    }
    $script:CodeTextCache[$Path] = $text
    return $text
}

# Execution evidence (direct) and delegation (to other dispatch scripts)
# (Tokenized code text separates member access: "$test . FullName".)
$ExecRx = '&\s*\$testPath\b|&\s*\$testExe\b|&\s*\$\w+\s*\.\s*FullName\b|"%TEST_EXE%"|&\s*\$exePath\b|Start-Process\s+[^\r\n]*\$exePath'
# Enumerating every *.exe counts only together with executing enumerated items (listing them is harmless).
$EnumAllRx = '(?s)Get-ChildItem\s+[^\r\n]*-Filter\s+"?\*\.exe"?(?=[\s)]|$).*&\s*\$\w+\s*\.\s*FullName\b'
$DispatchScripts = @($DispatchPolicy.dispatchScripts | ForEach-Object { [System.IO.Path]::GetFileName([string]$_) })
# Delegation = a dispatch-script name inside an actual command (invocation, Join-Path, Start-Process, ...),
# not inside a message (Write-*/Out-*) or a throw statement.  .bat: any non-comment mention.
function Get-DelegationTargets([string]$Path) {
    if ($Path -match '\.(bat|cmd)$') {
        $c = Get-CodeText $Path
        return @($DispatchScripts | Where-Object { [regex]::IsMatch($c, '(?<![-\w])' + [regex]::Escape($_)) })
    }
    $ast = Get-ParsedAst $Path
    $cmds = $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true)
    $texts = @($cmds | Where-Object { $_.GetCommandName() -notmatch '^(Write-|Out-)' } | ForEach-Object { $_.Extent.Text })
    return @($DispatchScripts | Where-Object { $n = $_; @($texts | Where-Object { [regex]::IsMatch($_, '(?<![-\w])' + [regex]::Escape($n)) }).Count -gt 0 })
}

# ---------------------------------------------------------------------------------------------------------
# Test-program identity (Build-Tests names and outputs; Diagnostic artifacts are not test programs)
# ---------------------------------------------------------------------------------------------------------
$Diagnostic = @($Registry.artifactClassifications | Where-Object { ([string]$_.classification).StartsWith([string]$DispatchPolicy.roles.diagnosticArtifactPrefix, [StringComparison]::Ordinal) } | ForEach-Object { [string]$_.artifactId })
$TestBins = @()
foreach ($target in $Registry.buildTargets) {
    $properties = $target.properties
    if ($properties.Name) { $TestBins += [string]$properties.Name }
    if ($properties.Output) { $TestBins += [System.IO.Path]::GetFileNameWithoutExtension([string]$properties.Output) }
}
$TestBins = @($TestBins | Sort-Object -Unique | Where-Object { $Diagnostic -notcontains $_ })
$BinExeRx  = '(?i)(?<![\w-])(' + (($TestBins | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')\.exe\b'
$TestDirRx = '(?i)avb_test[\\/]|\$testExeDir\b|-Filter\s+["'']?\*\.exe'
# Built once (same patterns, same options as the static [regex]::IsMatch calls they replace - performance only).
$TestDirRegex = New-Object System.Text.RegularExpressions.Regex $TestDirRx
# $BinExeRx evaluated only around each ".exe" (performance, 2026-10-30, same result as [regex]::IsMatch($Text, $BinExeRx)): the
# lookbehind + ~100-name alternation is tried at every position, 29 s for the 46 MB that the 15 command targets of
# the trust-boundary checker expand to (0.2 s windowed; RegexOptions.Compiled measured 2x SLOWER on PowerShell 5.1).
# Every match contains a ".exe" found by the same (?i) semantics; for the one at index i the window [i-L-1, i+5) holds
# the name (<= L chars), the lookbehind character and the \b character.  The tail pattern ($BinExeRx + "(?:\W)?\z")
# accepts only a match ending at that ".exe" (optionally followed by the one non-word character that satisfied \b);
# a name starting at the window's first character would need L+1 chars, so the window edge never fakes the lookbehind.
$ExeTokenRegex = New-Object System.Text.RegularExpressions.Regex '(?i)\.exe'
$BinExeTailRegex = New-Object System.Text.RegularExpressions.Regex ($BinExeRx + '(?:\W)?\z')
$BinNameMax = [int](@($TestBins | ForEach-Object { $_.Length }) | Measure-Object -Maximum).Maximum
function Test-BinExeTarget([string]$Text) {
    foreach ($m in $ExeTokenRegex.Matches($Text)) {
        $a = [Math]::Max(0, $m.Index - $BinNameMax - 1); $b = [Math]::Min($Text.Length, $m.Index + 5)
        if ($BinExeTailRegex.IsMatch($Text.Substring($a, $b - $a))) { return $true }
    }
    return $false
}
function Test-TestTarget([string]$Text) { return ((Test-BinExeTarget $Text) -or $TestDirRegex.IsMatch($Text)) }

# ---------------------------------------------------------------------------------------------------------
# Launch detection per file type -> @{ Direct = [string[]] target texts; Refs = [string[]] command texts }
# ---------------------------------------------------------------------------------------------------------
function Get-PsLaunches([string]$Path) {
    $ast = Get-ParsedAst $Path
    # One walk of the tree, split by node type afterwards: each list keeps the traversal order of the per-type FindAll
    # it replaces, and assignments are still recorded before foreach sources (performance only).
    $all = $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -or $x -is [System.Management.Automation.Language.ForEachStatementAst] -or
                                   $x -is [System.Management.Automation.Language.CommandAst] -or $x -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)
    $asgNodes = @(); $forNodes = @(); $cmdNodes = @(); $invNodes = @()
    foreach ($x in $all) {
        if ($x -is [System.Management.Automation.Language.AssignmentStatementAst]) { $asgNodes += $x }
        if ($x -is [System.Management.Automation.Language.ForEachStatementAst]) { $forNodes += $x }
        if ($x -is [System.Management.Automation.Language.CommandAst]) { $cmdNodes += $x }
        if ($x -is [System.Management.Automation.Language.InvokeMemberExpressionAst]) { $invNodes += $x }
    }
    $defs = @{}
    foreach ($a in $asgNodes) {
        $k = $a.Left.Extent.Text.ToLowerInvariant() -replace '^\[[^\]]+\]\s*', ''
        if (-not $defs.ContainsKey($k)) { $defs[$k] = @() }; $defs[$k] += $a.Right.Extent.Text
    }
    foreach ($f in $forNodes) {
        $k = ('$' + $f.Variable.VariablePath.UserPath).ToLowerInvariant()
        if (-not $defs.ContainsKey($k)) { $defs[$k] = @() }; $defs[$k] += $f.Condition.Extent.Text
    }
    $expand = $null
    $expMemo = @{}   # (depth, text) -> expansion: a pure function of this file's assignments (performance, same result)
    # The expansion is appended in a StringBuilder: the same text, in the same order, as the former "$out += ' ' + ..."
    # (performance, 2026-10-30: that repeated copying was quadratic - 30 s for the trust-boundary checker, whose 15
    # command targets expand to 46 MB).
    $expand = { param([string]$t, [int]$d)
        if ($d -le 0) { return $t }
        $mk = "$d|$t"
        if ($expMemo.ContainsKey($mk)) { return $expMemo[$mk] }
        $sb = [System.Text.StringBuilder]::new([string]$t)
        foreach ($m in [regex]::Matches($t, '\$\{?(\w+)')) {
            $k = ('$' + $m.Groups[1].Value).ToLowerInvariant()
            if ($defs.ContainsKey($k)) { foreach ($v in $defs[$k]) { [void]$sb.Append(' ').Append([string](& $expand $v ($d - 1))) } }
        }
        $out = $sb.ToString()
        $expMemo[$mk] = $out
        return $out }
    $direct = @(); $refs = @()
    foreach ($c in $cmdNodes) {
        $n = [string]$c.GetCommandName()
        if ($n -match '^(Write-|Out-)') { continue }
        $refs += $c.Extent.Text
        $t = $null
        if ($c.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Unknown) { $t = $c.CommandElements[0].Extent.Text }
        elseif ($n -match '^(?i)(Start-Process|saps|start|Invoke-Expression|iex|Invoke-Item|ii|cmd|cmd\.exe)$') { $t = (@($c.CommandElements | Select-Object -Skip 1 | ForEach-Object { $_.Extent.Text }) -join ' ') }
        elseif ($n -match '(?i)\.exe$') { $t = $n }
        if ($null -ne $t) { $x = & $expand $t 4; if (Test-TestTarget $x) { $direct += $c.Extent.Text } }
    }
    foreach ($k in @($defs.Keys)) {   # .NET: $psi.FileName = ...; [Diagnostics.Process]::Start(...)
        if ($k -match '\.filename$') { foreach ($v in $defs[$k]) { if (Test-TestTarget (& $expand $v 4)) { $direct += "$k = $v" } } }
    }
    foreach ($m in $invNodes) {
        if ($m.Member.Extent.Text -eq 'Start' -and $m.Expression.Extent.Text -match '(?i)Diagnostics\.Process') {
            $refs += $m.Extent.Text
            if (Test-TestTarget (& $expand $m.Extent.Text 4)) { $direct += $m.Extent.Text }
        }
    }
    return @{ Direct = @($direct); Refs = @($refs) }
}
function Get-BatLaunches([string]$Path) {
    $vars = @{}; $direct = @(); $refs = @()
    foreach ($l in ((Get-CodeText $Path) -split "`n")) {
        if ($l -match '^\s*@?set\s+"?(\w+)=([^"]*)') { $vars[$Matches[1].ToLowerInvariant()] = $Matches[2]; continue }
        if ($l -match '^\s*@?(echo|if\s+(not\s+)?exist|goto|:)') { continue }
        $x = [regex]::Replace($l, '%(\w+)%', { param($m) $k = $m.Groups[1].Value.ToLowerInvariant(); if ($vars.ContainsKey($k)) { $vars[$k] } else { $m.Value } })
        if (-not $l.Trim()) { continue }
        $refs += $l
        # Build / file tools as the command (compiling or listing a test program is not running it); a script started
        # with -File is a delegation, resolved through the delegation graph.
        $first = (($x.Trim() -replace '^@', '' -replace '^(?i)call\s+', '') -split '\s+', 2)[0].Trim('"')
        if ($first.StartsWith('#')) { continue }   # not a command (cmd reports it as unknown; never starts a program)
        if ($first -match '^(?i)(.*[\\/])?(cl|link|lib|nmake|msbuild|copy|xcopy|move|ren|rename|del|erase|dir|md|mkdir|rd|rmdir|type|cd|pushd|popd|findstr|where|signtool|certutil|pnputil|bcdedit)(\.exe)?$') { continue }
        if ($first -match '^(?i)(powershell|pwsh)(\.exe)?$' -and $x -match '(?i)\s-File\s') { continue }
        if (Test-TestTarget $x) { $direct += $l.Trim() }
    }
    return @{ Direct = @($direct); Refs = @($refs) }
}
function Get-MakLaunches([string]$Path) {
    $raw = (([System.IO.File]::ReadAllText($Path)) -split "`r?`n")
    $macros = @{}; foreach ($l in $raw) { if ($l -match '^\s*(\w+)\s*=\s*(.*)$') { $macros[$Matches[1].ToUpperInvariant()] = $Matches[2].Trim() } }
    $direct = @(); $refs = @()
    foreach ($l in $raw) {
        if ($l -notmatch '^\t') { continue }
        $cmd = $l.Trim() -replace '^[@-]+', ''
        $refs += $cmd
        $first = ($cmd -split '\s+', 2)[0]
        if ($first -match '^(?i)(\$\((CC|LD|LINK|RC|MT|CPP|CXX)\)|cl|link|lib|del|erase|copy|xcopy|move|md|mkdir|rd|rmdir|if|echo|echo\.|nmake|rc|mt|signtool|type|cd|set)$') { continue }
        $x = $first; for ($i = 0; $i -lt 3; $i++) { $x = [regex]::Replace($x, '\$\((\w+)\)', { param($m) $k = $m.Groups[1].Value.ToUpperInvariant(); if ($macros.ContainsKey($k)) { $macros[$k] } else { $m.Value } }) }
        if (Test-TestTarget $x) { $direct += $cmd }
    }
    return @{ Direct = @($direct); Refs = @($refs) }
}
function Get-JsonLaunches([string]$Path) {
    $raw = [regex]::Replace([System.IO.File]::ReadAllText($Path), '(?m)^\s*//.*$', '')
    $strs = @([regex]::Matches($raw, '"((?:\\.|[^"\\])*)"') | ForEach-Object { $_.Groups[1].Value })
    return @{ Direct = @($strs | Where-Object { Test-TestTarget $_ }); Refs = @($strs) }
}
function Get-YmlLaunches([string]$Path) {
    $direct = @(); $refs = @()
    foreach ($l in (([System.IO.File]::ReadAllText($Path)) -split "`r?`n")) {
        $t = $l.Trim()
        if (-not $t -or $t.StartsWith('#') -or $t -match '^(-\s*)?(name|description|echo|Write-Host|Write-Output)\b' -or $t -match '^echo\s') { continue }
        $refs += $t
        if ([regex]::IsMatch($t, $BinExeRx) -and $t -match '^(&|\.\\|\./|Start-Process|cmd\s+/c|(run:\s*)?[\w.\\/-]+\.exe\b)') { $direct += $t }
    }
    return @{ Direct = @($direct); Refs = @($refs) }
}
function Get-FileLaunches([string]$Path) {
    switch -Regex ($Path) {
        '\.(ps1|psm1)$'                         { return Get-PsLaunches $Path }
        '\.(bat|cmd)$'                          { return Get-BatLaunches $Path }
        '(\.mak|[\\/]Makefile[^\\/]*)$'         { return Get-MakLaunches $Path }
        '\.json$'                               { return Get-JsonLaunches $Path }
        '\.ya?ml$'                              { return Get-YmlLaunches $Path }
    }
    return @{ Direct = @(); Refs = @() }
}

# ---------------------------------------------------------------------------------------------------------
# 011: the detector itself, against deliberate fixtures (RED fixtures: every launch form must be detected; benign
#      forms must not be).  Fixtures are written to %TEMP% and never executed.
# ---------------------------------------------------------------------------------------------------------
$FxDir = Join-Path $env:TEMP ("hilpath_fx_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $FxDir -Force | Out-Null
$fixtureTarget = @($Registry.buildTargets | Where-Object {
    $_.properties.Output -match '\\.exe$' -and $Diagnostic -notcontains [System.IO.Path]::GetFileNameWithoutExtension([string]$_.properties.Output)
} | Select-Object -First 1)
if ($fixtureTarget.Count -eq 0) { throw 'Registry has no non-diagnostic executable build target for detector fixtures' }
$fixtureExe = [System.IO.Path]::GetFileName([string]$fixtureTarget[0].properties.Output)
$fixtureStem = [System.IO.Path]::GetFileNameWithoutExtension($fixtureExe)
$diagnosticTarget = @($Registry.artifactClassifications | Where-Object { ([string]$_.classification).StartsWith([string]$DispatchPolicy.roles.diagnosticArtifactPrefix, [StringComparison]::Ordinal) } | Select-Object -First 1)
$diagnosticExe = if ($diagnosticTarget.Count -gt 0) { [string]$diagnosticTarget[0].artifactId + '.exe' } else { $fixtureExe }
$fixtureSuite = [string](@($Registry.suites | Where-Object { $_.sourceVariable } | Select-Object -First 1)[0].id)
$fixtureRunnerLeaf = [System.IO.Path]::GetFileName([string]$Registry.sourceOfTruth.localRunnerScript)
$fixtures = [ordered]@{
    'amp_var.ps1'        = @('direct', '$exe = Join-Path ''build\\tools\\avb_test\\x64\\Debug'' ''x.bin''; & $exe caps')
    'amp_literal.ps1'    = @('direct', ("& ''.\build\\tools\\avb_test\\x64\\Debug\\{0}'' caps" -f $fixtureExe))
    'amp_nested.ps1'     = @('direct', ('$d = Join-Path $PSScriptRoot ''..\build\\tools\\avb_test\\x64''; $exe = Join-Path $d ''Debug\\{0}''; & $exe' -f $fixtureExe))
    'bare_exe.ps1'       = @('direct', ('.\\{0} selftest' -f $fixtureExe))
    'start_proc.ps1'     = @('direct', ('$p = "C:\r\\{0}"; Start-Process -FilePath $p -Wait' -f $fixtureExe))
    'dotnet.ps1'         = @('direct', ('$psi = New-Object System.Diagnostics.ProcessStartInfo; $psi.FileName = "$dir\\{0}"; [System.Diagnostics.Process]::Start($psi)' -f $fixtureExe))
    'iex.ps1'            = @('direct', ('Invoke-Expression ".\build\\tools\\avb_test\\x64\\Debug\\{0}"' -f $fixtureExe))
    'loop_all.ps1'       = @('direct', 'foreach ($t in (Get-ChildItem ''C:\\x'' -Filter *.exe)) { & $t.FullName }')
    'cmd_c.ps1'          = @('direct', ('cmd /c "{0} caps"' -f $fixtureExe))
    'launch.bat'         = @('direct', ("@echo off`r`n""%~dp0build\\tools\\avb_test\\x64\\Debug\\{0}"" caps" -f $fixtureExe))
    'setvar.cmd'         = @('direct', "set T=build\\tools\\avb_test\\x64\\Debug\\x.bin`r`n%T% caps")
    'run.mak'            = @('direct', ("TARGET = {0}`r`nrun: `$(TARGET)`r`n`t.\\`$(TARGET)" -f $fixtureExe))
    'tasks.json'         = @('direct', ('{ "tasks": [ { "command": "powershell", "args": [ "-Command", "./{0}" ] } ] }' -f $fixtureExe))
    'wf.yml'             = @('direct', ("jobs:`r`n  t:`r`n    steps:`r`n      - run: |`r`n          & build\\tools\\avb_test\\x64\\Debug\\{0}" -f $fixtureExe))
    'deleg_frontend.ps1' = @('delegates', ("& (Join-Path $PSScriptRoot '..\\..\\..\\{0}') -Full" -f $Registry.sourceOfTruth.localRunnerScript))
    'benign_msg.ps1'     = @('none', ('Write-Host "run {0} manually"; $x = ''{0}''' -f $fixtureExe))
    'benign_link.mak'    = @('none', ("TARGET = {0}`r`nall: `$(TARGET)`r`n`tlink /OUT:`$(OUTDIR)\\`$(TARGET) a.obj`r`n`t@if exist `$(TARGET) del `$(TARGET)" -f $fixtureExe))
    'benign_diag.json'   = @('none', ('{ "tasks": [ { "args": [ "-Command", "./{0}" ] } ] }' -f $diagnosticExe))
    'benign_build.cmd'   = @('none', ("cl {0}.c /Fe:{0}.exe`r`nnmake -f tools\\avb_test\\avb_diagnostic.mak`r`ndir ""build\\tools\\avb_test\\x64\\Debug\\*.exe""" -f $fixtureStem))
    'bat_after_build.bat' = @('direct', ("cl {0}.c /Fe:{0}.exe`r`n{0}.exe" -f $fixtureStem))
    'benign_ci.ps1'      = @('none', ("& (Join-Path $PSScriptRoot '..\\..\\..\\{0}') -Suite {1} -Tests @(''{2}'')" -f $Registry.sourceOfTruth.suiteAndPolicyScript, $fixtureSuite, $fixtureStem))
}
$fxBad = @()
foreach ($k in $fixtures.Keys) {
    $p = Join-Path $FxDir $k
    [System.IO.File]::WriteAllText($p, $fixtures[$k][1])
    $f = Get-FileLaunches $p
    $dl = if ($p -match '\.(ps1|bat|cmd)$') { @(Get-DelegationTargets $p) } else { @() }
    $want = $fixtures[$k][0]
    if ($want -eq 'direct' -and @($f.Direct).Count -eq 0) { $fxBad += "${k}: launch not detected" }
    if ($want -ne 'direct' -and @($f.Direct).Count -gt 0) { $fxBad += "${k}: false launch: $(@($f.Direct) -join ' | ')" }
    if ($want -eq 'delegates' -and @($dl | Where-Object { $_ -eq $fixtureRunnerLeaf }).Count -eq 0) { $fxBad += "${k}: delegation not detected" }
}
Remove-Item -LiteralPath $FxDir -Recurse -Force -ErrorAction SilentlyContinue
tc_check 'TEST-HILPATH-011-launch-detector-recognises-every-fixture-form' ($fxBad.Count -eq 0) ($fxBad -join '; ')

# ---------------------------------------------------------------------------------------------------------
# 010: discovery over every tracked launcher file (fail closed without git)
# ---------------------------------------------------------------------------------------------------------
$tracked = @()
try { $tracked = @(& git -C $RepoRoot ls-files 2>$null) } catch { $tracked = @() }
$LauncherRx = '(?i)(\.(ps1|psm1|bat|cmd|mak)$|(^|/)Makefile[^/]*$|^\.vscode/[^/]+\.json$|^\.github/(workflows|actions)/.+\.ya?ml$)'
$Files = @($tracked | Where-Object { $_ -match $LauncherRx -and $_ -notmatch '^external/' })
tc_check 'TEST-HILPATH-010-discovery-covers-every-tracked-launcher-file' ($tracked.Count -gt 0 -and $Files.Count -gt 0 -and
    @($Files | Where-Object { $_ -notlike 'tools/*' }).Count -gt 0) ("git ls-files returned {0} file(s); launcher files={1} (discovery must not depend on tools/ only)" -f $tracked.Count, $Files.Count)

# Facts per discovered file.
$Facts = [ordered]@{}
foreach ($rel in $Files) {
    $p = Join-Path $RepoRoot ($rel -replace '/', '\')
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $f = @{ Exists = $true; Direct = @(); Refs = @(); DelegatesTo = @(); DirectExec = $false; EnumeratesAll = $false; Provenance = $false; Classification = $false; Error = '' }
    try {
        $l = Get-FileLaunches $p; $f.Direct = @($l.Direct); $f.Refs = @($l.Refs)
        if ($rel -match '\.(ps1|psm1|bat|cmd)$') {
            $c = Get-CodeText $p
            $f.DirectExec = [regex]::IsMatch($c, $ExecRx); $f.EnumeratesAll = [regex]::IsMatch($c, $EnumAllRx)
            $f.DelegatesTo = @(Get-DelegationTargets $p)
            $f.Provenance = [regex]::IsMatch($c, '\bGet-AvbHilProvenanceDecision\b'); $f.Classification = [regex]::IsMatch($c, '\bGet-AvbHilGateDecision\b')
        } else {
            $f.DelegatesTo = @($DispatchScripts | Where-Object { $n = $_; @($f.Refs | Where-Object { [regex]::IsMatch($_, '(?<![-\w])' + [regex]::Escape($n)) }).Count -gt 0 })
        }
    } catch { $f.Error = $_.Exception.Message }
    $Facts[$rel] = $f
}
# Delegation graph: a file delegating to any dispatch-capable file (by leaf name inside a command) is dispatch-capable.
$leaf = @{}; foreach ($k in $Facts.Keys) { $n = [System.IO.Path]::GetFileName($k).ToLowerInvariant(); if (-not $leaf.ContainsKey($n)) { $leaf[$n] = @() }; $leaf[$n] += $k }
function Test-Capable([string]$k) { $f = $Facts[$k]; return ($f.Error -or @($f.Direct).Count -gt 0 -or $f.DirectExec -or $f.EnumeratesAll -or @($f.DelegatesTo).Count -gt 0 -or @($f['Edges']).Count -gt 0) }
foreach ($k in @($Facts.Keys)) { $Facts[$k]['Edges'] = @() }
# Performance (2026-10-29; 124 s standalone -> see the evidence): each file's command texts are joined once with "\n",
# which acts as a string boundary for both look-arounds and occurs in no leaf name, so "the joined text matches" is
# exactly "one of the texts matches"; one compiled regex per leaf behind an ordinal (case-sensitive, like the regex)
# Contains prefilter; plain loops instead of nested pipelines.  A pass whose capable set equals the previous one
# recomputes identical edges, so stopping there gives the same result as running all 6 passes.
$refText = @{}; foreach ($k in @($Facts.Keys)) { $refText[$k] = (@($Facts[$k].Refs) -join "`n") }
$leafRx = New-Object 'System.Collections.Generic.Dictionary[string,System.Text.RegularExpressions.Regex]' ([System.StringComparer]::Ordinal); $prevCap = $null
for ($iter = 0; $iter -lt 6; $iter++) {
    $capLeaves = @($Facts.Keys | Where-Object { Test-Capable $_ } | ForEach-Object { [System.IO.Path]::GetFileName($_) } | Sort-Object -Unique)
    $capKey = $capLeaves -join '|'
    if ($null -ne $prevCap -and $capKey -ceq $prevCap) { break }
    $prevCap = $capKey
    foreach ($n in $capLeaves) { if (-not $leafRx.ContainsKey($n)) { $leafRx[$n] = New-Object System.Text.RegularExpressions.Regex ('(?<![-\w])' + [regex]::Escape($n) + '(?![\w.])') } }
    foreach ($k in @($Facts.Keys)) {
        $self = [System.IO.Path]::GetFileName($k); $txt = $refText[$k]
        $e = New-Object System.Collections.Generic.List[string]
        foreach ($n in $capLeaves) {
            if ($n -ne $self -and $txt.Contains($n) -and $leafRx[$n].IsMatch($txt)) { $e.Add($n) }
        }
        $Facts[$k]['Edges'] = @($e)
    }
}
$Gated = @{}
function Test-Gated([string]$Rel, [string[]]$Stack = @()) {
    if ($Gated.ContainsKey($Rel)) { return $Gated[$Rel] }
    if ($Stack -contains $Rel) { return $false }
    if (-not $Facts.Contains($Rel)) { $Gated[$Rel] = $true; return $true }   # absent: nothing to execute
    $f = $Facts[$Rel]
    if ($f.Error) { $Gated[$Rel] = $false; return $false }
    if ($f.Provenance -and $f.Classification) { $Gated[$Rel] = $true; return $true }
    if ($f.DirectExec -or $f.EnumeratesAll -or @($f.Direct).Count -gt 0) { $Gated[$Rel] = $false; return $false }
    $ok = $true
    $targets = @(@($f.DelegatesTo) + @($f.Edges) | Sort-Object -Unique)
    foreach ($d in $targets) {
        $dks = @(if ($leaf.ContainsKey($d.ToLowerInvariant())) { $leaf[$d.ToLowerInvariant()] })
        if ($dks.Count -eq 0) { $ok = $false; continue }
        foreach ($dk in $dks) { if (-not (Test-Gated $dk ($Stack + $Rel))) { $ok = $false } }
    }
    $Gated[$Rel] = $ok
    return $ok
}
function Show-Facts([string]$Rel) {
    if (-not $Facts.Contains($Rel)) { return "$Rel absent" }
    $f = $Facts[$Rel]
    return ("{0} [{1}]: launches=[{2}] direct-exec={3} enumerates-all-exe={4} delegates=[{5}] provenance={6} classification={7}{8}" -f $Rel,
            $(if ($Inventory.Contains($Rel)) { $Inventory[$Rel] } else { 'unclassified' }), ((@($f.Direct) | Select-Object -First 3) -join ' | '),
            $f.DirectExec, $f.EnumeratesAll, ((@(@($f.DelegatesTo) + @($f.Edges)) | Sort-Object -Unique) -join ','), $f.Provenance, $f.Classification,
            $(if ($f.Error) { " ERROR=$($f.Error)" } else { '' }))
}

# ---------------------------------------------------------------------------------------------------------
# Classification of every dispatch-capable file
# ---------------------------------------------------------------------------------------------------------
$Inventory = [ordered]@{}
foreach ($classification in $DispatchPolicy.classifications) {
    $Inventory[[string]$classification.path] = [string]$classification.classification
}
foreach ($check in $Registry.validationChecks) {
    if ($check.script -and $check.dispatchClassification) { $Inventory[[string]$check.script] = [string]$check.dispatchClassification }
    if ($check.workflow -and $check.workflowClassification) { $Inventory[[string]$check.workflow] = [string]$check.workflowClassification }
}
$registeredOfflineTests = @()
foreach ($testcase in $Registry.testcases) {
    if ($testcase.script -and @($testcase.suiteMemberships | Where-Object { $_.suiteId -ceq $DispatchPolicy.roles.offlineSuiteId }).Count -gt 0) {
        $registeredOfflineTests += [string]$testcase.script
    }
}
foreach ($check in $Registry.validationChecks) {
    if ($check.script) { $registeredOfflineTests += [string]$check.script }
}
foreach ($k in @($Facts.Keys)) {
    if ($Inventory.Contains($k)) { continue }
    if ($k -like 'tests/unit/*' -and (Test-Capable $k)) { $Inventory[$k] = [string]$DispatchPolicy.roles.offlineTest }
}

# Reachability (Q 2026-10-29): tools/archive holds historical artifacts kept for audit - never rewritten, redirected,
# renamed, quarantined, executed or deleted.  An archived script is a bypass only when an ACTIVE entry point reaches it,
# directly or through other scripts; an archived script without an active caller is historical and listed for audit.
# Active entry points: every tracked launcher outside tools/archive except Registry-classified offline tests (their launch text is
# fixture data), plus archived files that are documented supported operator entry points.
$ArchivedEntryPoints = @($DispatchPolicy.archivedEntryPoints)
function Get-AvbReachable([string[]]$Start, $FactTable, $LeafMap) {
    $seen = @{}; $queue = New-Object System.Collections.Generic.Queue[string]
    foreach ($s in $Start) { if ($FactTable.Contains($s) -and -not $seen.ContainsKey($s)) { $seen[$s] = $true; $queue.Enqueue($s) } }
    while ($queue.Count -gt 0) {
        $k = $queue.Dequeue(); $f = $FactTable[$k]
        foreach ($d in @(@($f.DelegatesTo) + @($f['Edges']) | Where-Object { $_ })) {
            $ln = ([string]$d).ToLowerInvariant()
            foreach ($t in @(if ($LeafMap.ContainsKey($ln)) { $LeafMap[$ln] })) {   # every file with that name: over-approximation, safe
                if (-not $seen.ContainsKey($t)) { $seen[$t] = $true; $queue.Enqueue($t) }
            }
        }
    }
    return @($seen.Keys)
}
$ActiveEntryPoints = @($Facts.Keys | Where-Object { ($_ -notlike 'tools/archive/*' -and -not ($Inventory.Contains($_) -and $Inventory[$_] -in @([string]$DispatchPolicy.roles.offlineTest, [string]$DispatchPolicy.roles.workflowOnly))) -or $ArchivedEntryPoints -contains $_ })
$Reachable = Get-AvbReachable $ActiveEntryPoints $Facts $leaf
$ArchivedUnreachable = @($Facts.Keys | Where-Object { $_ -like 'tools/archive/*' -and (Test-Capable $_) -and $Reachable -notcontains $_ })
foreach ($k in $ArchivedUnreachable) { Write-Host ("  [INFO] historical, no active caller (not a dispatch route): {0}" -f $k) -ForegroundColor DarkGray }

Write-Host ""
foreach ($k in $Inventory.Keys) { Write-Host ("  [INFO] {0}" -f (Show-Facts $k)) -ForegroundColor Yellow }
Write-Host ""

foreach ($route in $DispatchPolicy.requiredGates) { tc_check ([string]$route.testId) (Test-Gated ([string]$route.path)) (Show-Facts ([string]$route.path)) }
# 004: the deprecated quick-test launchers (archived, historical) are no dispatch route: no active entry point reaches
#      them, or every path through them is gated (Q 2026-10-29: reachability, never modification of the archive).
$bats = @($DispatchPolicy.historicalLaunchers)
$batBad = @(foreach ($b in $bats) { if ($Reachable -contains $b -and -not (Test-Gated $b)) { "reachable from an active entry point and not gated: $(Show-Facts $b)" } })
tc_check 'TEST-HILPATH-004-deprecated-quick-test-launchers-unreachable-or-gated' ($batBad.Count -eq 0) ($batBad -join ' || ')

tc_check 'TEST-HILPATH-006-no-full-suite-launcher-bat-reintroduced' (-not (Test-Path -LiteralPath (Join-Path $RepoRoot 'Run-Full-Tests.bat'))) 'Run-Full-Tests.bat exists at the repository root'

# 007: every dispatch-capable tracked launcher file that is an active entry point or reachable from one is classified
#      (a new bypass cannot appear silently); unreachable archived scripts are listed above as historical.
$unknown = @($Facts.Keys | Where-Object { (Test-Capable $_) -and -not $Inventory.Contains($_) -and $ArchivedUnreachable -notcontains $_ } | ForEach-Object { Show-Facts $_ })
tc_check 'TEST-HILPATH-007-every-active-test-binary-dispatch-path-is-classified' ($unknown.Count -eq 0) ("unclassified dispatch-capable files: {0}" -f ($unknown -join ' || '))

# 008 (refined, Q decision 2 2026-10-29): an archived dispatch-capable script is acceptable only if every path through
#      it is gated (delegation chain proven); direct ungated execution stays a violation.  The archive is scanned like every
#      other directory and never modified.
#      Refined 2026-10-29 (Q): only an archived script REACHABLE from an active entry point is a route; it must then be
#      gated on every path.  Unreachable ones are historical (listed above), never modified.
$archBad = @($Facts.Keys | Where-Object { $_ -like 'tools/archive/*' -and (Test-Capable $_) -and $Reachable -contains $_ -and -not (Test-Gated $_) } | ForEach-Object { Show-Facts $_ })
tc_check 'TEST-HILPATH-008-no-reachable-archived-script-dispatches-outside-the-gates' ($archBad.Count -eq 0) ("archived, reachable from an active entry point and not gated: {0}" -f ($archBad -join ' || '))

# 020: negative controls for the reachability rule (synthetic graph, nothing read from disk): an active entry point
#      calling an archived direct launcher - directly or through another archived script - is a violation; an archived
#      launcher nobody active calls is not; a gated archived delegator stays gated.
$fxF = [ordered]@{
    'tools/x/active.ps1'               = @{ DelegatesTo = @(); Edges = @('direct.bat') }
    'tools/x/active2.ps1'              = @{ DelegatesTo = @(); Edges = @('hop.ps1') }
    'tools/archive/deprecated/direct.bat' = @{ DelegatesTo = @(); Edges = @() }
    'tools/archive/deprecated/hop.ps1'    = @{ DelegatesTo = @(); Edges = @('deep.bat') }
    'tools/archive/deprecated/deep.bat'   = @{ DelegatesTo = @(); Edges = @() }
    'tools/archive/deprecated/lonely.bat' = @{ DelegatesTo = @(); Edges = @() }
}
$fxLeaf = @{}; foreach ($k in $fxF.Keys) { $n = [System.IO.Path]::GetFileName($k).ToLowerInvariant(); if (-not $fxLeaf.ContainsKey($n)) { $fxLeaf[$n] = @() }; $fxLeaf[$n] += $k }
$fxR = Get-AvbReachable @('tools/x/active.ps1', 'tools/x/active2.ps1') $fxF $fxLeaf
$rcBad = @()
foreach ($k in 'tools/archive/deprecated/direct.bat', 'tools/archive/deprecated/hop.ps1', 'tools/archive/deprecated/deep.bat') { if ($fxR -notcontains $k) { $rcBad += "$k not detected as reachable" } }
if ($fxR -contains 'tools/archive/deprecated/lonely.bat') { $rcBad += 'unreachable archived script reported as reachable' }
tc_check 'TEST-HILPATH-020-active-calls-into-archived-scripts-are-detected-directly-and-transitively' ($rcBad.Count -eq 0) ($rcBad -join '; ')

# 012-014: routes found by the repository-wide discovery (2026-10-29).


$mk = @('tests/integration/ndis_receive/Makefile.mak', 'tests/integration/tx_timestamp/Makefile.mak')
tc_check 'TEST-HILPATH-014-makefile-run-targets-route-through-the-gates' (@($mk | Where-Object { -not (Test-Gated $_) }).Count -eq 0) (($mk | ForEach-Object { Show-Facts $_ }) -join ' || ')
# 015: archived files are never renamed or quarantined (Q 2026-10-29: tools/archive is a historical record, kept as is).
$qTracked = @($tracked | Where-Object { $_ -match '\.quarantined$' })
tc_check 'TEST-HILPATH-015-archive-never-quarantined' ($qTracked.Count -eq 0) ("tracked *.quarantined files (archive files are never renamed): {0}" -f ($qTracked -join ', '))
# 019: Registry-declared hosted-only validation workflows may invoke only their registered static checker script;
#      they cannot dispatch test executables or enumerate and launch executables.
$workflowOnlyChecks = @($Registry.validationChecks | Where-Object { $_.workflowClassification -ceq $DispatchPolicy.roles.workflowOnly })
$allowedValidationLeaves = @($workflowOnlyChecks | ForEach-Object { [System.IO.Path]::GetFileName([string]$_.script) })
$workflowOnlyBad = @()
foreach ($check in $workflowOnlyChecks) {
    $path = [string]$check.workflow
    $facts = $Facts[$path]
    if (-not $facts -or $facts.DirectExec -or $facts.EnumeratesAll -or @($facts.Direct).Count -gt 0) { $workflowOnlyBad += (Show-Facts $path); continue }
    $unexpected = @($facts.DelegatesTo | Where-Object { $_ -notin $allowedValidationLeaves })
    if ($unexpected.Count -gt 0) { $workflowOnlyBad += ("{0}: unexpected delegates [{1}]" -f $path,($unexpected -join ',')) }
}
tc_check 'TEST-HILPATH-019-registry-declared-workflow-checks-never-dispatch-test-binaries' ($workflowOnlyChecks.Count -gt 0 -and $workflowOnlyBad.Count -eq 0) ($workflowOnlyBad -join ' || ')

# 016: every active (non-archive) route classified gated is gated on every path - including callers of archived scripts.
$actBad = @($Inventory.Keys | Where-Object { $Inventory[$_] -in @([string]$DispatchPolicy.roles.gated, [string]$DispatchPolicy.roles.supported) -and -not (Test-Gated $_) } | ForEach-Object { Show-Facts $_ })
tc_check 'TEST-HILPATH-016-every-active-route-is-gated-on-every-path' ($actBad.Count -eq 0) ($actBad -join ' || ')
# 017: offline tests are registered by suite metadata under tests/unit (their launch text is fixture data or a sandboxed
#      runner copy - accepted by registration and their own sandbox contracts, e.g. TEST-HILGATE-028, not proven here).
$offBad = @($Inventory.Keys | Where-Object { $Inventory[$_] -eq [string]$DispatchPolicy.roles.offlineTest -and $registeredOfflineTests -notcontains $_ })
tc_check 'TEST-HILPATH-017-Registry-declared offline class-launch-text-only-in-Registry' ($offBad.Count -eq 0) ("not registered in Registry: {0}" -f ($offBad -join ', '))

# 018 (STATIC source contract, not runtime evidence - the installer requires Administrator): an attended driver
#      installation (benchmark, LocalSuites, manual) changes what a HIL execution verifies, so it never runs beside an
#      execution it does not belong to.  The attended main path takes the build exclusion before any test-signing,
#      uninstall or install step, refuses when it is not granted, and releases what it acquired in a finally block.
#      (The unattended -NonInteractive path runs only inside tools\ci\Invoke-HilDeployment.ps1, which holds the lock.)
$instPath = Join-Path $RepoRoot 'tools\setup\Install-Driver.ps1'
$instBad = @()
$instAst = [System.Management.Automation.Language.Parser]::ParseFile($instPath, [ref]$null, [ref]$null)
$mainTry = @($instAst.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.TryStatementAst] }) | Select-Object -Last 1
if (-not $mainTry) { $instBad += 'no main try statement' }
else {
    $body = $mainTry.Body.Extent.Text
    $iEx  = $body.IndexOf('Enter-AvbHilBuildExclusion')
    $iAct = @(@('Enable-TestSigningMode', 'Uninstall-Driver', '= Install-Driver') | ForEach-Object { $body.IndexOf($_) } | Where-Object { $_ -ge 0 } | Sort-Object)[0]
    if ($iEx -lt 0) { $instBad += 'Enter-AvbHilBuildExclusion not called in the attended main path' }
    elseif ($iEx -gt $iAct) { $instBad += 'build exclusion taken only after a state-changing step' }
    if ($body -notmatch '(?s)Enter-AvbHilBuildExclusion.*?if\s*\(\s*-not\s+\$\w+\.Ok\s*\)\s*\{[^}]*exit\s+1') { $instBad += 'no refusal (exit 1) when the exclusion is not granted' }
    if (-not $mainTry.Finally -or $mainTry.Finally.Extent.Text -notmatch 'Exit-AvbHilLock') { $instBad += 'acquired lock not released in a finally block' }
}
tc_check 'TEST-HILPATH-018-attended-driver-installation-takes-the-machine-lock' ($instBad.Count -eq 0) ("STATIC tools/setup/Install-Driver.ps1: {0}" -f ($instBad -join '; '))

# 019: the Run-Tests.ps1 frontend (Q decision 1 2026-10-29) resolves a typed program to its registered runner entry
#      and suite, fails closed for anything unregistered, and its full run is the Registry-declared suite order.  Its own functions are loaded from its syntax tree and called offline (nothing executed
#      besides them; the dispatch itself is Run-Tests-CI.ps1, covered by TEST-HILGATE).
$feBad = @()
$fePath = Join-Path $RepoRoot $Registry.sourceOfTruth.localRunnerScript
$feAst = [System.Management.Automation.Language.Parser]::ParseFile($fePath, [ref]$null, [ref]$null)
$runCi = Join-Path $RepoRoot $Registry.sourceOfTruth.suiteAndPolicyScript; $repoRoot = $RepoRoot
foreach ($fn in 'ConvertTo-AvbEntryKey', 'Get-AvbRunnerRegistry', 'Resolve-AvbRunnerEntry') {
    $d = $feAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $fn }, $true)
    if ($d) { . ([scriptblock]::Create($d.Extent.Text)) } else { $feBad += "$fn missing" }
}
$feReg = Get-AvbRunnerRegistry
$ExecutableCases = @()
foreach ($candidate in $Registry.testcases) {
    if (-not $candidate.executable) { continue }
    $target = @($Registry.buildTargets | Where-Object { $_.id -ceq $candidate.buildTargetId -and $_.properties.Output -match '\\.exe
foreach ($executableCase in $ExecutableCases) {
    $testcase = $executableCase.Case
    if (@($testcase.arguments).Count -eq 0) { continue }
    foreach ($membership in $testcase.suiteMemberships) {
        $suite = [string]$membership.suiteId
        $exe = [string]$testcase.executable
        $matches = @($Registry.testcases | Where-Object {
            $_.executable -ceq $exe -and @($_.suiteMemberships | Where-Object { $_.suiteId -ceq $suite }).Count -gt 0
        } | ForEach-Object { [string]$_.runnerKey } | Sort-Object -Unique)
        if ($matches.Count -gt 1) { $modeGroups += [pscustomobject]@{ Suite = $suite; Executable = $exe; Entries = $matches } }
    }
}
$modeProbe = @($modeGroups | Sort-Object { $_.Entries.Count } -Descending | Select-Object -First 1)
$modeSuite = if ($modeProbe.Count) { [string]$modeProbe[0].Suite } else { '' }
$modeProgram = if ($modeProbe.Count) { [string]$modeProbe[0].Executable } else { '' }
$modeEntries = if ($modeProbe.Count) { @($modeProbe[0].Entries) } else { @() }
$modeCase = @($ExecutableCases | Where-Object { $_.Case.executable -ceq $modeProgram -and @($_.Case.arguments).Count -gt 0 -and @($_.Case.suiteMemberships | Where-Object { $_.suiteId -ceq $modeSuite }).Count -gt 0 } | Select-Object -First 1 | ForEach-Object { $_.Case })
$modeTarget = if ($modeCase.Count) { @($Registry.buildTargets | Where-Object { $_.id -ceq $modeCase[0].buildTargetId } | Select-Object -First 1) } else { @() }
$modeExe = if ($modeTarget.Count -and $modeTarget[0].properties.Output) { [System.IO.Path]::GetFileName([string]$modeTarget[0].properties.Output) } else { $modeProgram + '.exe' }
$bareCase = @($ExecutableCases | Where-Object {
    $_.Case.executable -and @($_.Case.arguments).Count -eq 0 -and @($_.Case.suiteMemberships | Where-Object { $feReg.ContainsKey([string]$_.suiteId) }).Count -gt 0
} | Select-Object -First 1 | ForEach-Object { $_.Case })
$bareSuite = if ($bareCase.Count) { [string]$bareCase[0].suiteMemberships[0].suiteId } else { '' }
$bareName = if ($bareCase.Count) { [string]$bareCase[0].executable } else { '' }
$bareTarget = if ($bareCase.Count) { @($Registry.buildTargets | Where-Object { $_.id -ceq $bareCase[0].buildTargetId } | Select-Object -First 1) } else { @() }
$bareExe = if ($bareTarget.Count -and $bareTarget[0].properties.Output) { [System.IO.Path]::GetFileName([string]$bareTarget[0].properties.Output) } else { $bareName + '.exe' }
$scriptCase = @($Registry.testcases | Where-Object { $_.script -and @($_.suiteMemberships | Where-Object { $feReg.ContainsKey([string]$_.suiteId) }).Count -gt 0 } | Select-Object -First 1)
$scriptSuite = if ($scriptCase.Count) { [string]$scriptCase[0].suiteMemberships[0].suiteId } else { '' }
$scriptEntry = if ($scriptCase.Count) { [string]$scriptCase[0].runnerKey } else { '' }
$diagnosticArtifact = @($Registry.artifactClassifications | Where-Object { ([string]$_.classification).StartsWith([string]$DispatchPolicy.roles.diagnosticArtifactPrefix, [StringComparison]::Ordinal) } | Select-Object -First 1)
$diagnosticName = if ($diagnosticArtifact.Count) { [string]$diagnosticArtifact[0].artifactId } else { '' }
$knownKeys = @($Registry.testcases | ForEach-Object { [string]$_.runnerKey })
$unregisteredName = '__unregistered_' + [string]$Registry.testcases[0].id
if ($feBad.Count -eq 0) {
    if (-not $modeProbe.Count) { $feBad += 'Registry has no multi-mode runner sample' }
    if (-not $bareCase.Count) { $feBad += 'Registry has no bare executable runner sample' }
    $cases = @()
    foreach ($executableCase in @($ExecutableCases | Where-Object { @($_.Case.suiteMemberships).Count -gt 0 } | Select-Object -First 3)) {
        $case = $executableCase.Case
        $membership = $case.suiteMemberships[0]
        $target = @($executableCase.Target)
        $exe = [System.IO.Path]::GetFileName([string]$target[0].properties.Output)
        $argText = @($case.arguments) -join ' '
        $expectedEntry = [string]$case.runnerKey
        $cases += ,@($exe, $argText, $expectedEntry, [string]$membership.suiteId)
    }
    foreach ($case in $cases) {
        $resolved = Resolve-AvbRunnerEntry -Name $case[0] -Arguments $case[1] -Registry $feReg
        if ($resolved.Entry -ne $case[2] -or $resolved.Suite -ne $case[3]) { $feBad += "$($case[0]) $($case[1]) -> '$($resolved.Entry)'/'$($resolved.Suite)', expected '$($case[2])'/'$($case[3])'" }
    }
    if ($diagnosticName) {
        $resolved = Resolve-AvbRunnerEntry -Name ($diagnosticName + '.exe') -Arguments '' -Registry $feReg
        if ($resolved.Entry -or $resolved.Suite) { $feBad += "diagnostic artifact resolved as runner '$($resolved.Entry)'/'$($resolved.Suite)'" }
    }
    $resolved = Resolve-AvbRunnerEntry -Name ($unregisteredName + '.exe') -Arguments '' -Registry $feReg
    if ($resolved.Entry -or $resolved.Suite) { $feBad += "unregistered artifact resolved as runner '$($resolved.Entry)'/'$($resolved.Suite)'" }
}
$orderAsg = $feAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$suiteOrder' }, $true) | Select-Object -First 1
$order = if ($orderAsg) { @($orderAsg.Right.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value }) } else { @() }
if (($order -join ',') -ne (@($DispatchPolicy.fullRunSuiteOrder) -join ',')) { $feBad += "full-run order [$($order -join ',')], Registry expects [$(@($DispatchPolicy.fullRunSuiteOrder) -join ',')]" }
$feText = [System.IO.File]::ReadAllText($fePath)
if ($feText -notmatch 'PARTIAL / SMOKE') { $feBad += '-Quick not labelled as a partial run' }
if ($feText -match 'Read-Host') { $feBad += 'interactive prompt still present' }
tc_check 'TEST-HILPATH-019-run-tests-frontend-resolves-registered-entries-fails-closed-and-runs-every-suite' ($feBad.Count -eq 0) ($feBad -join '; ')

# Runner-selection evidence is derived from Registry testcases and suite metadata.
$mdBad = @()
$ciTree = [System.Management.Automation.Language.Parser]::ParseFile($runCi, [ref]$null, [ref]$null)
$mdGroups = { param($r) if ($r.ContainsKey('Groups')) { @(foreach ($s in $r.Groups.Keys) { "$s=$(@($r.Groups[$s]) -join '|')" }) -join ';' } elseif ($r.Suite) { "$($r.Suite)=$($r.Entry)" } else { '' } }
$ciTables = @()
foreach ($suiteDef in @($Registry.suites | Where-Object { $_.sourceVariable })) {
    foreach ($tableName in @([string]$suiteDef.sourceVariable, ([string]$suiteDef.sourceVariable -replace 'Tests$', 'CoverageGaps'))) {
        $assignment = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $tableName) }, $true) | Select-Object -First 1
        if ($assignment) { $ciTables += $assignment.Extent.Text }
    }
}
foreach ($extraTable in @('HardwareIntegrationAttendedOnly', 'HilTestSafety')) {
    $assignment = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $extraTable) }, $true) | Select-Object -First 1
    if ($assignment) { $ciTables += $assignment.Extent.Text }
}
$ciFn = @($ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Expand-AvbBareProgram' }, $true) | ForEach-Object { $_.Extent.Text })
$ciResolution = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Tests.Count -gt 0' -and $x.Extent.Text -match '\$TestList' }, $true) | Select-Object -First 1
if ($ciResolution -and $ciTables.Count -gt 0) {
    $ciRun = [scriptblock]::Create('param($Suite, [string[]]$Tests)' + "`n" + (($ciTables + $ciFn + $ciResolution.Extent.Text) -join "`n") + "`n" + '@($TestList)')
} else { $mdBad += 'Registry suite tables or -Tests resolution block missing' }
if ($feBad.Count -eq 0 -and $modeProbe.Count -gt 0) {
    $suite = $modeSuite; $program = $modeProgram; $exe = $modeExe
    $modeArgs = @($modeEntries | Where-Object { $_ -match ('^' + [regex]::Escape($program) + '\s+') } | ForEach-Object { ($_ -split '\s+', 2)[1] })
    $want = @($modeEntries)
    foreach ($selector in $program, $exe) {
        $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $selector -Arguments '' -Registry $feReg)
        if ($got -ne "$suite=$($want -join '|')") { $mdBad += "$selector -> '$got', expected registered modes [$($want -join '|')]" }
    }
    foreach ($arg in $modeArgs) {
        $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $program -Arguments $arg -Registry $feReg)
        if ($got -ne "$suite=$program $arg") { $mdBad += "explicit mode $arg -> '$got'" }
    }
    $syntheticA = '__probe_' + [string]$Registry.testcases[0].id
    $syntheticB = '__probe_' + [string]$Registry.testcases[1].id
    $syntheticC = '__probe_' + [string]$Registry.testcases[2].id
    $syn = [ordered]@{}
    $syn[$modeSuite] = @("$syntheticA --a", "$syntheticA --b x", "$syntheticB --c", "$syntheticC", "$syntheticC --z")
    $synCases = @(
        @($syntheticA, "$modeSuite=$syntheticA --a;$modeSuite=$syntheticA --b x"),
        @($syntheticB, "$modeSuite=$syntheticB --c"),
        @($syntheticC, "$modeSuite=$syntheticC;$modeSuite=$syntheticC --z"),
        @(($syntheticA + '_suffix'), '')
    )
    foreach ($case in $synCases) {
        $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $case[0] -Arguments '' -Registry $syn)
        if ($got -ne $case[1]) { $mdBad += "synthetic selector $($case[0]) -> '$got', expected '$($case[1])'" }
    }
    $modeEntry = if ($modeArgs.Count) { "$program $($modeArgs[0])" } else { $program }
    $duplicateCases = @(
        ,@('program then mode', @($program, $modeEntry), $want),
        ,@('mode then program', @($modeEntry, $program), $want),
        ,@('program twice', @($program, $exe), $want),
        ,@('mode twice with executable suffix', @($modeEntry, ($exe + ' ' + $modeArgs[0])), @($modeEntry))
    )
    foreach ($case in $duplicateCases) {
        $got = @(& $ciRun $suite $case[1])
        if ((@($got | Sort-Object) -join '|') -ne (@($case[2] | Sort-Object) -join '|')) { $mdBad += "$($case[0]): [$($got -join '|')], expected [$($case[2] -join '|')]" }
    }
    $got = & $ciRun $suite @($modeEntry, $program)
    if ($got.Count -gt 0 -and $got[0] -ne $modeEntry) { $mdBad += "first selector position changed: [$($got -join '|')]" }
    $ciAst = $ciTree
    $tables = @()
    foreach ($suiteDef in @($Registry.suites | Where-Object { $_.sourceVariable })) {
        foreach ($tableName in @([string]$suiteDef.sourceVariable, ([string]$suiteDef.sourceVariable -replace 'Tests$', 'CoverageGaps'))) {
            $assignment = $ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $tableName) }, $true) | Select-Object -First 1
            if ($assignment) { $tables += $assignment.Extent.Text }
        }
    }
    foreach ($extraTable in @('HardwareIntegrationAttendedOnly', 'HilTestSafety')) {
        $assignment = $ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $extraTable) }, $true) | Select-Object -First 1
        if ($assignment) { $tables += $assignment.Extent.Text }
    }
    $fnText = @($ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Expand-AvbBareProgram' }, $true) | ForEach-Object { $_.Extent.Text })
    $tl = $ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Tests.Count -gt 0' -and $x.Extent.Text -match '\$TestList' }, $true) | Select-Object -First 1
    if (-not $tl -or $tables.Count -eq 0) { $mdBad += 'Registry suite tables or -Tests resolution block missing' }
    else {
        $ciRun = [scriptblock]::Create('param($Suite, [string[]]$Tests)' + "`n" + (($tables + $fnText + $tl.Extent.Text) -join "`n") + "`n" + '@($TestList)')
        foreach ($suiteDef in @($Registry.suites | Where-Object { $_.sourceVariable -and $feReg.ContainsKey([string]$_.id) })) {
            $suiteId = [string]$suiteDef.id
            $sample = @($Registry.testcases | Where-Object { @($_.suiteMemberships | Where-Object { $_.suiteId -ceq $suiteId }).Count -gt 0 } | Select-Object -First 1)
            if (-not $sample.Count) { continue }
            $output = @(& $ciRun $suiteId @([string]$sample[0].runnerKey))
            if ($output.Count -eq 0) { $mdBad += "$suiteId selector from Registry did not resolve" }
        }
        foreach ($case in @(@($scriptSuite, @($scriptEntry), $scriptEntry), @($bareSuite, @($bareName), $bareName))) {
            if ($case[0] -and $case[1].Count -gt 0) {
                $output = @(& $ciRun $case[0] $case[1])
                if (@($output | Where-Object { $_ -eq $case[2] }).Count -eq 0) { $mdBad += "$($case[0]) selector [$($case[1] -join ',')] did not preserve [$($case[2])]" }
            }
        }
        $duplicateScript = @(& $ciRun $scriptSuite @($scriptEntry, $scriptEntry))
        if ($scriptEntry -and (@($duplicateScript | Where-Object { $_ -eq $scriptEntry }).Count -ne 1)) { $mdBad += 'script selection did not deduplicate its Registry entry' }
        }
}
tc_check 'TEST-HILPATH-025-a-program-without-arguments-runs-all-its-registered-modes-once' ($mdBad.Count -eq 0) ($mdBad -join '; ')

# 026: compare embedded command-line case modes with the Registry-derived multi-mode runner.
$ccBad = @()
if ($modeCase.Count -gt 0 -and $modeTarget.Count -gt 0 -and $modeTarget[0].properties.Source) {
    $sourcePath = Join-Path $RepoRoot ([string]$modeTarget[0].properties.Source -replace '/', '\\')
    if (Test-Path -LiteralPath $sourcePath) {
        $source = [System.IO.File]::ReadAllText($sourcePath)
        $include = [regex]::Match($source, '(?m)^\s*#\s*include\s*["<]([^">]*cases\.h)[">]')
        if ($include.Success) {
            $caseHeaderPath = Join-Path (Split-Path -Parent $sourcePath) ($include.Groups[1].Value -replace '/', '\\')
            if (-not (Test-Path -LiteralPath $caseHeaderPath)) { $caseHeaderPath = Join-Path $RepoRoot ($include.Groups[1].Value -replace '/', '\\') }
            if (Test-Path -LiteralPath $caseHeaderPath) {
                $header = [System.IO.File]::ReadAllText($caseHeaderPath)
                $table = [regex]::Match($header, '(?s)\w+\s*\[\]\s*=\s*\{(.*?)\r?\n\};')
                $caseArgs = @([regex]::Matches($table.Groups[1].Value, '\{\s*"(--[a-z0-9-]+)"\s*,') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
                $registeredArgs = @($modeArgs | Sort-Object)
                if ($caseArgs.Count -eq 0 -or ($caseArgs -join '|') -ne ($registeredArgs -join '|')) { $ccBad += "embedded modes [$($caseArgs -join '|')], Registry modes [$($registeredArgs -join '|')]" }
            } else { $ccBad += 'embedded command-line case header referenced by the runner source is missing' }
        } else { $ccBad += 'multi-mode runner source does not include a cases header' }
    } else { $ccBad += 'Registry build source for the selected runner is missing' }
}
tc_check 'TEST-HILPATH-026-STATIC-embedded-runner-modes-equal-their-registered-entries' ($ccBad.Count -eq 0) ($ccBad -join '; ')

# --- #458 (comment 7008463710, Q 2026-11-19): earlier failures never stop later independent tests at any layer ---------
# Maintainer decision #458 comment 7010425296 (2026-11-19) narrows 7008463710 into two rules, both covered here:
#   (1) admission/promotion unchanged: a failed required test job prevents deploy-staging, and automated HIL
#       starts only after 'CI - Standards Compliance & Quality Gates' concludes success (TEST-HILPATH-023);
#   (2) inside an admitted run every independent test and suite executes after earlier failures (TEST-HILPATH-021; the
#       runner and LocalSuites/FullSuite behaviour: TEST-HILGATE-040/104/109/110, TEST-LOCALSUITES-033/034).
# The hosted test jobs keep their needs without a status override (Q 92c95ee): that is pipeline structure, not asserted.
function Get-YamlJobBlock([string]$Text, [string]$Job) {
    $m = [regex]::Match($Text, "(?ms)^  $([regex]::Escape($Job)):\s*\r?\n(.*?)(?=^  [A-Za-z0-9_-]+:\s*\r?\n|\z)")
    if ($m.Success) { return $m.Groups[1].Value } else { return $null }
}
function Get-YamlJobIf([string]$Block) {
    if ($null -eq $Block) { return $null }
    $m = [regex]::Match($Block, '(?m)^    if:\s*(.+?)\s*$')
    if ($m.Success) { return $m.Groups[1].Value } else { return $null }
}
function Get-YamlJobNeeds([string]$Block) {
    if ($null -eq $Block) { return @() }
    $m = [regex]::Match($Block, '(?ms)^    needs:\s*(\[.*?\]|\r?\n(?:\s+-[^\r\n]*\r?\n)+)')
    if ($m.Success) { return @([regex]::Matches($m.Groups[1].Value, '[A-Za-z0-9_-]+') | ForEach-Object { $_.Value }) } else { return @() }
}
# 021 STATIC (workflow text, not a GitHub Actions run), rule (2): within an admitted HIL run every hardware suite
#     execution runs after an earlier failure, provided the staged package was deployed (the essential input).  Since
#     master #447 hil.yml runs ONE job 'hil' as a [Debug, Release] matrix: its two suite step definitions expanded across
#     the two configurations are four executions (not four textual steps), and fail-fast: false keeps a failing leg from
#     cancelling its sibling.  The hosted test matrices never cancel their sibling legs either.
$HardwareSuites = @($Registry.suites | Where-Object { ([string]$_.id).StartsWith([string]$DispatchPolicy.roles.hardwareSuitePrefix, [StringComparison]::Ordinal) } | ForEach-Object { [string]$_.id })
function Get-AvbHilContinuationViolations([string]$HilText) {
    $bad = @()
    $hil = Get-YamlJobBlock $HilText 'hil'
    if ($null -eq $hil) { return @("hil.yml: hardware job missing") }
    if ($hil -notmatch '(?m)^      fail-fast:\s*false\s*$') { $bad += 'hil: matrix fail-fast is not false (a failing leg cancels its sibling)' }
    $cfg = [regex]::Match($hil, '(?m)^        configuration:\s*\[([^\]\r\n]*)\]\s*$')
    $cfgs = @(if ($cfg.Success) { $cfg.Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim("'", '"') } | Where-Object { $_ } })
    foreach ($c in 'Debug', 'Release') { if ($cfgs -cnotcontains $c) { $bad += "hil: matrix configuration $c missing (found [$($cfgs -join ', ')])" } }
    if ($hil -notmatch '(?m)^      HIL_CONFIGURATION:\s*\$\{\{\s*matrix\.configuration\s*\}\}\s*$') { $bad += 'hil: HIL_CONFIGURATION is not bound to matrix.configuration' }
    $steps = @([regex]::Split($hil, '(?m)^      - name:') | Select-Object -Skip 1)
    if (@($steps | Where-Object { $_ -match '(?m)^        id:\s*deploy\s*$' }).Count -ne 1) { $bad += "hil: no single deployment step" }
    foreach ($suite in $HardwareSuites) {
        $suiteRx = [regex]::Escape($suite)
        $def = @($steps | Where-Object { $_ -match ("-Suite " + $suiteRx + "\b") })
        if ($def.Count -ne 1) { $bad += "hil: expected one $suite step definition, found $($def.Count)"; continue }
        if ($def[0] -notmatch '(?m)^        if:\s*\$\{\{\s*!cancelled\(\)\s*&&\s*steps\.deploy\.outcome\s*==\s*''success''\s*\}\}\s*$') { $bad += "hil: the $suite step does not continue after an earlier failure following successful deployment" }
        if ($def[0] -notmatch '-Configuration \$env:HIL_CONFIGURATION\b') { $bad += "hil: the $suite step does not use its matrix configuration" }
    }
    $suiteRx = (($HardwareSuites | ForEach-Object { [regex]::Escape($_) }) -join '|')
    $exec = @($steps | Where-Object { $_ -match ("-Suite (" + $suiteRx + ")\b") }).Count * $cfgs.Count
    $expected = $HardwareSuites.Count * $cfgs.Count
    if ($exec -ne $expected) { $bad += "hil: expected $expected hardware suite executions, found $exec" }
    return $bad
}
$ciText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\ci-standards-compliance.yml'))
$hilText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\hil.yml'))
$ciBad = @()
foreach ($j in 'unit-tests', 'integration-tests') {
    $b = Get-YamlJobBlock $ciText $j
    if ($null -eq $b -or $b -notmatch '(?m)^      fail-fast:\s*false\s*$') { $ciBad += "${j}: matrix fail-fast is not false" }
}
$ciBad += @(Get-AvbHilContinuationViolations $hilText)
tc_check 'TEST-HILPATH-021-STATIC-admitted-hil-run-and-test-matrices-continue-after-earlier-failures' ($ciBad.Count -eq 0) ($ciBad -join '; ')

# 023 STATIC, rule (1): admission and promotion stay conditional on success.  deploy-staging needs the required test and
#     gate jobs and has no status function in its condition (GitHub adds the implicit success(): a failed or skipped need
#     skips staging); hil.yml is triggered by the completed CI workflow; authorize, the hardware job 'hil' and
#     hil-acceptance require workflow_run.conclusion == 'success', 'hil' and hil-acceptance also the authorization, and
#     no status function lets 'hil' run past a failed or skipped authorize.  hil-gate only reports: it must still run
#     (always()) for failed runs and never require a successful upstream.  The trust-boundary assertions in
#     the trust-boundary checker (REAL-008, FX-023) are retained unchanged.
function Get-AvbHilAdmissionViolations([string]$HilText, [string]$CiText) {
    $bad = @()
    $dep = Get-YamlJobBlock $CiText 'deploy-staging'
    if ($null -eq $dep) { $bad += 'deploy-staging missing' }
    else {
        $needList = Get-YamlJobNeeds $dep
        foreach ($n in 'code-quality', 'unit-tests', 'integration-tests', 'acceptance-tests', 'security-scan') { if ($needList -notcontains $n) { $bad += "deploy-staging does not need $n" } }
        $depIf = [regex]::Match($dep, '(?ms)^    if:\s*\|?\s*\r?\n?(.*?)(?=^    [A-Za-z_-]+:)')
        if (-not $depIf.Success) { $bad += 'deploy-staging has no job condition' }
        elseif ($depIf.Groups[1].Value -match 'always\(\)|cancelled\(\)|failure\(\)|success\(\)') { $bad += "deploy-staging condition overrides the status check: $($depIf.Groups[1].Value.Trim() -replace '\s+', ' ')" }
    }
    if ($HilText -notmatch "(?ms)workflow_run:\s*\r?\n\s+workflows:\s*\[\s*`"CI - Standards Compliance & Quality Gates`"\s*\]\s*\r?\n\s+types:\s*\[\s*completed\s*\]") { $bad += "hil.yml is not triggered by the completed 'CI - Standards Compliance & Quality Gates' workflow" }
    $concl = 'github\.event\.workflow_run\.conclusion\s*==\s*''success'''
    $authz = 'needs\.authorize\.outputs\.authorized\s*==\s*''true'''
    foreach ($j in 'authorize', 'hil', 'hil-acceptance') {
        $b = Get-YamlJobBlock $HilText $j
        $if = Get-YamlJobIf $b
        if ($null -eq $if -or $if -notmatch $concl) { $bad += "hil.yml ${j}: does not require workflow_run.conclusion == 'success'" }
        if ($j -ne 'authorize') {
            if ($null -eq $if -or $if -notmatch $authz) { $bad += "hil.yml ${j}: does not require needs.authorize.outputs.authorized == 'true'" }
            if ((Get-YamlJobNeeds $b) -notcontains 'authorize') { $bad += "hil.yml ${j}: does not need authorize" }
        }
    }
    $hilIf = Get-YamlJobIf (Get-YamlJobBlock $HilText 'hil')
    if ($hilIf -and $hilIf -match 'always\(\)|cancelled\(\)|failure\(\)') { $bad += "hil.yml hil: condition overrides the status of authorize: $hilIf" }
    $g = Get-YamlJobBlock $HilText 'hil-gate'
    if ($null -eq $g) { $bad += 'hil.yml: hil-gate missing' }
    else {
        $gIf = Get-YamlJobIf $g
        if ($null -eq $gIf -or $gIf -notmatch '^\$\{\{\s*always\(\)\s*&&') { $bad += 'hil-gate: does not run after failed or skipped needs (no leading always())' }
        if ($gIf -and $gIf -match $concl) { $bad += 'hil-gate: requires a successful upstream CI, so a failed run is never reported' }
        $gNeeds = Get-YamlJobNeeds $g
        foreach ($n in 'authorize', 'hil', 'hil-acceptance') { if ($gNeeds -notcontains $n) { $bad += "hil-gate: does not need $n (cannot report its result)" } }
        if ($g -notmatch '(?m)^    runs-on:\s*ubuntu-latest\s*$') { $bad += 'hil-gate: not GitHub-hosted (reporting only)' }
        if ($g -match 'actions/checkout') { $bad += 'hil-gate: checks out repository code (reporting only)' }
    }
    return $bad
}
$admBad = @(Get-AvbHilAdmissionViolations $hilText $ciText)
tc_check 'TEST-HILPATH-023-STATIC-failed-unit-or-integration-cannot-stage-or-start-automated-hil' ($admBad.Count -eq 0) ($admBad -join '; ')

# 024 negative controls for 021/023 (synthetic: each fixture is the real workflow text with ONE deliberate weakening of
#     one job; nothing is written to disk).  Every fixture must change the text and be rejected with the named violation.
function New-AvbJobMutation([string]$Text, [string]$Job, [string]$Pattern, [string]$To) {
    $b = Get-YamlJobBlock $Text $Job
    if ($null -eq $b) { return $null }
    $rx = [regex]::new($Pattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
    if (-not $rx.IsMatch($b)) { return $null }
    $nb = $rx.Replace($b, [System.Text.RegularExpressions.MatchEvaluator] { param($m) $To }.GetNewClosure(), 1)
    return $Text.Replace($b, $nb)
}
$ncBad = @()
$ifOk = '\$\{\{ !cancelled\(\) && steps\.deploy\.outcome == ''success'' \}\}'
$controls = @(
    @{ n = 'configuration Release missing';         k = 'C'; j = 'hil';       p = 'configuration: \[Debug, Release\]';                 t = 'configuration: [Debug]';      e = 'matrix configuration Release missing' }
    @{ n = 'configuration Debug missing';           k = 'C'; j = 'hil';       p = 'configuration: \[Debug, Release\]';                 t = 'configuration: [Release]';    e = 'matrix configuration Debug missing' }
    @{ n = 'fail-fast true cancels the sibling';    k = 'C'; j = 'hil';       p = 'fail-fast: false';                                  t = 'fail-fast: true';             e = 'fail-fast is not false' }
    @{ n = 'fail-fast absent (default cancels)';    k = 'C'; j = 'hil';       p = '^      fail-fast: false\s*\r?\n';                   t = '';                            e = 'fail-fast is not false' }
    @{ n = 'hil without the CI conclusion guard';   k = 'A'; j = 'hil';       p = "github\.event\.workflow_run\.conclusion == 'success' && "; t = '';                     e = "hil.yml hil: does not require workflow_run.conclusion" }
    @{ n = 'hil without the authorization guard';   k = 'A'; j = 'hil';       p = " && needs\.authorize\.outputs\.authorized == 'true'"; t = '';                          e = "hil.yml hil: does not require needs.authorize.outputs.authorized" }
    @{ n = 'hil runs past a failed authorize';      k = 'A'; j = 'hil';       p = '^    if: ';                                          t = '    if: always() && ';       e = 'hil.yml hil: condition overrides the status of authorize' }
    @{ n = 'authorize without the CI conclusion';   k = 'A'; j = 'authorize'; p = "github\.event\.workflow_run\.conclusion == 'success' && "; t = '';                     e = "hil.yml authorize: does not require workflow_run.conclusion" }
    @{ n = 'acceptance without the authorization';  k = 'A'; j = 'hil-acceptance'; p = " && needs\.authorize\.outputs\.authorized == 'true'"; t = '';                     e = "hil.yml hil-acceptance: does not require needs.authorize.outputs.authorized" }
    @{ n = 'hil-gate without always()';             k = 'A'; j = 'hil-gate';  p = 'always\(\) && ';                                   t = '';                            e = 'hil-gate: does not run after failed or skipped needs' }
    @{ n = 'hil-gate requires a successful CI';     k = 'A'; j = 'hil-gate';  p = "github\.event\.workflow_run\.event == 'pull_request'"; t = "github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.event == 'pull_request'"; e = 'hil-gate: requires a successful upstream CI' }
    @{ n = 'staging without unit-tests';            k = 'S'; j = 'deploy-staging'; p = '^\s+unit-tests,\r?\n';                          t = '';                            e = 'deploy-staging does not need unit-tests' }
    @{ n = 'staging past failed needs';             k = 'S'; j = 'deploy-staging'; p = '^    if: \|\r?\n';                               t = "    if: |`r`n      always() &&`r`n"; e = 'deploy-staging condition overrides the status check' }
)
foreach ($suite in $HardwareSuites) {
    $suiteRx = [regex]::Escape($suite)
    $controls += @{ n = "$suite without continuation condition"; k = 'C'; j = 'hil'; p = "(- name: Run $suiteRx\r?\n\s+if: )$ifOk"; t = $null; e = "the $suite step does not continue after an earlier failure" }
    $controls += @{ n = "$suite step removed"; k = 'C'; j = 'hil'; p = "(?s)^      - name: Run $suiteRx\r?\n.*?(?=^      - name:)"; t = ''; e = "expected one $suite step definition, found 0" }
}
foreach ($c in $controls) {
    $src = if ($c.k -eq 'S') { $ciText } else { $hilText }
    $to = $c.t
    if ($null -eq $to) {
        # keep the step header, replace only its condition: the hardware suite loses its deployment condition
        $to = $null; $m = [regex]::Match((Get-YamlJobBlock $src $c.j), $c.p)
        if ($m.Success) { $to = $m.Groups[1].Value + '${{ !cancelled() }}' }
    }
    $mut = if ($null -ne $to) { New-AvbJobMutation $src $c.j $c.p $to } else { $null }
    if ($null -eq $mut -or $mut -eq $src) { $ncBad += "$($c.n): fixture did not apply to the real workflow text"; continue }
    $v = switch ($c.k) {
        'C' { @(Get-AvbHilContinuationViolations $mut) }
        'A' { @(Get-AvbHilAdmissionViolations $mut $ciText) }
        'S' { @(Get-AvbHilAdmissionViolations $hilText $mut) }
    }
    if (@($v | Where-Object { $_ -like "*$($c.e)*" }).Count -eq 0) { $ncBad += "$($c.n): not rejected (violations: $($v -join ' | '))" }
}
tc_check 'TEST-HILPATH-024-negative-controls-reject-missing-configurations-sibling-cancellation-missing-continuation-weakened-admission' ($ncBad.Count -eq 0) ($ncBad -join '; ')

# 022 STATIC: Run-Tests.ps1 (needs elevation, so it is not executed offline) records a failed precondition check or a
#     missing/empty test directory and still dispatches every suite; the only exit before dispatch is the elevation check.
$rtAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot $Registry.sourceOfTruth.localRunnerScript), [ref]$null, [ref]$null)
$dispatchAt = $rtAst.Find({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$ReportDir' }, $true)
$earlyExits = @(if ($dispatchAt) { $rtAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.ExitStatementAst] -and $x.Extent.StartOffset -lt $dispatchAt.Extent.StartOffset }, $true) })
$rtBad = @()
if (-not $dispatchAt) { $rtBad += 'dispatch section ($ReportDir assignment) not found' }
foreach ($x in $earlyExits) {
    $p = $x.Parent; while ($p -and -not ($p -is [System.Management.Automation.Language.IfStatementAst])) { $p = $p.Parent }
    $cond = if ($p) { ($p.Clauses[0].Item1.Extent.Text -replace '\s+', ' ') } else { '(not inside an if)' }
    if ($cond -notmatch 'IsInRole\(\[Security\.Principal\.WindowsBuiltInRole\]::Administrator\)') { $rtBad += "line $($x.Extent.StartLineNumber): exit before dispatch ($cond)" }
}
tc_check 'TEST-HILPATH-022-STATIC-run-tests-frontend-records-precondition-and-binary-failures-and-still-dispatches' ($rtBad.Count -eq 0) ($rtBad -join '; ')

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-HILPATH: test binaries can be dispatched outside the authoritative HIL gates (characterization)" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-HILPATH: all test-binary dispatch routes pass the authoritative HIL gates" -ForegroundColor Green
exit 0
 } | Select-Object -First 1)
    if ($target.Count -gt 0) { $ExecutableCases += [pscustomobject]@{ Case = $candidate; Target = $target[0] } }
}
$modeGroups = @()
foreach ($testcase in $Registry.testcases) {
    if (-not $testcase.executable -or @($testcase.arguments).Count -eq 0) { continue }
    foreach ($membership in $testcase.suiteMemberships) {
        $suite = [string]$membership.suiteId
        $exe = [string]$testcase.executable
        $matches = @($Registry.testcases | Where-Object {
            $_.executable -ceq $exe -and @($_.suiteMemberships | Where-Object { $_.suiteId -ceq $suite }).Count -gt 0
        } | ForEach-Object { [string]$_.runnerKey } | Sort-Object -Unique)
        if ($matches.Count -gt 1) { $modeGroups += [pscustomobject]@{ Suite = $suite; Executable = $exe; Entries = $matches } }
    }
}
$modeProbe = @($modeGroups | Sort-Object { $_.Entries.Count } -Descending | Select-Object -First 1)
$modeSuite = if ($modeProbe.Count) { [string]$modeProbe[0].Suite } else { '' }
$modeProgram = if ($modeProbe.Count) { [string]$modeProbe[0].Executable } else { '' }
$modeEntries = if ($modeProbe.Count) { @($modeProbe[0].Entries) } else { @() }
$modeCase = @($Registry.testcases | Where-Object { $_.executable -ceq $modeProgram -and @($_.arguments).Count -gt 0 -and @($_.suiteMemberships | Where-Object { $_.suiteId -ceq $modeSuite }).Count -gt 0 } | Select-Object -First 1)
$modeTarget = if ($modeCase.Count) { @($Registry.buildTargets | Where-Object { $_.id -ceq $modeCase[0].buildTargetId } | Select-Object -First 1) } else { @() }
$modeExe = if ($modeTarget.Count -and $modeTarget[0].properties.Output) { [System.IO.Path]::GetFileName([string]$modeTarget[0].properties.Output) } else { $modeProgram + '.exe' }
$bareCase = @($Registry.testcases | Where-Object {
    $_.executable -and @($_.arguments).Count -eq 0 -and @($_.suiteMemberships | Where-Object { $feReg.ContainsKey([string]$_.suiteId) }).Count -gt 0
} | Select-Object -First 1)
$bareSuite = if ($bareCase.Count) { [string]$bareCase[0].suiteMemberships[0].suiteId } else { '' }
$bareName = if ($bareCase.Count) { [string]$bareCase[0].executable } else { '' }
$bareTarget = if ($bareCase.Count) { @($Registry.buildTargets | Where-Object { $_.id -ceq $bareCase[0].buildTargetId } | Select-Object -First 1) } else { @() }
$bareExe = if ($bareTarget.Count -and $bareTarget[0].properties.Output) { [System.IO.Path]::GetFileName([string]$bareTarget[0].properties.Output) } else { $bareName + '.exe' }
$scriptCase = @($Registry.testcases | Where-Object { $_.script -and @($_.suiteMemberships | Where-Object { $feReg.ContainsKey([string]$_.suiteId) }).Count -gt 0 } | Select-Object -First 1)
$scriptSuite = if ($scriptCase.Count) { [string]$scriptCase[0].suiteMemberships[0].suiteId } else { '' }
$scriptEntry = if ($scriptCase.Count) { [string]$scriptCase[0].runnerKey } else { '' }
$diagnosticArtifact = @($Registry.artifactClassifications | Where-Object { ([string]$_.classification).StartsWith([string]$DispatchPolicy.roles.diagnosticArtifactPrefix, [StringComparison]::Ordinal) } | Select-Object -First 1)
$diagnosticName = if ($diagnosticArtifact.Count) { [string]$diagnosticArtifact[0].artifactId } else { '' }
$knownKeys = @($Registry.testcases | ForEach-Object { [string]$_.runnerKey })
$unregisteredName = '__unregistered_' + [string]$Registry.testcases[0].id
if ($feBad.Count -eq 0) {
    if (-not $modeProbe.Count) { $feBad += 'Registry has no multi-mode runner sample' }
    if (-not $bareCase.Count) { $feBad += 'Registry has no bare executable runner sample' }
    $cases = @()
    foreach ($case in @($Registry.testcases | Where-Object { $_.executable -and @($_.suiteMemberships).Count -gt 0 } | Select-Object -First 3)) {
        $membership = $case.suiteMemberships[0]
        $target = @($Registry.buildTargets | Where-Object { $_.id -ceq $case.buildTargetId } | Select-Object -First 1)
        $exe = if ($target.Count -and $target[0].properties.Output) { [System.IO.Path]::GetFileName([string]$target[0].properties.Output) } else { [string]$case.executable + '.exe' }
        $argText = @($case.arguments) -join ' '
        $expectedEntry = [string]$case.runnerKey
        $cases += ,@($exe, $argText, $expectedEntry, [string]$membership.suiteId)
    }
    foreach ($case in $cases) {
        $resolved = Resolve-AvbRunnerEntry -Name $case[0] -Arguments $case[1] -Registry $feReg
        if ($resolved.Entry -ne $case[2] -or $resolved.Suite -ne $case[3]) { $feBad += "$($case[0]) $($case[1]) -> '$($resolved.Entry)'/'$($resolved.Suite)', expected '$($case[2])'/'$($case[3])'" }
    }
    if ($diagnosticName) {
        $resolved = Resolve-AvbRunnerEntry -Name ($diagnosticName + '.exe') -Arguments '' -Registry $feReg
        if ($resolved.Entry -or $resolved.Suite) { $feBad += "diagnostic artifact resolved as runner '$($resolved.Entry)'/'$($resolved.Suite)'" }
    }
    $resolved = Resolve-AvbRunnerEntry -Name ($unregisteredName + '.exe') -Arguments '' -Registry $feReg
    if ($resolved.Entry -or $resolved.Suite) { $feBad += "unregistered artifact resolved as runner '$($resolved.Entry)'/'$($resolved.Suite)'" }
}
$orderAsg = $feAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$suiteOrder' }, $true) | Select-Object -First 1
$order = if ($orderAsg) { @($orderAsg.Right.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value }) } else { @() }
if (($order -join ',') -ne (@($DispatchPolicy.fullRunSuiteOrder) -join ',')) { $feBad += "full-run order [$($order -join ',')], Registry expects [$(@($DispatchPolicy.fullRunSuiteOrder) -join ',')]" }
$feText = [System.IO.File]::ReadAllText($fePath)
if ($feText -notmatch 'PARTIAL / SMOKE') { $feBad += '-Quick not labelled as a partial run' }
if ($feText -match 'Read-Host') { $feBad += 'interactive prompt still present' }
tc_check 'TEST-HILPATH-019-run-tests-frontend-resolves-registered-entries-fails-closed-and-runs-every-suite' ($feBad.Count -eq 0) ($feBad -join '; ')

# Runner-selection evidence is derived from Registry testcases and suite metadata.
$mdBad = @()
$ciTree = [System.Management.Automation.Language.Parser]::ParseFile($runCi, [ref]$null, [ref]$null)
$mdGroups = { param($r) if ($r.ContainsKey('Groups')) { @(foreach ($s in $r.Groups.Keys) { "$s=$(@($r.Groups[$s]) -join '|')" }) -join ';' } elseif ($r.Suite) { "$($r.Suite)=$($r.Entry)" } else { '' } }
$ciTables = @()
foreach ($suiteDef in @($Registry.suites | Where-Object { $_.sourceVariable })) {
    foreach ($tableName in @([string]$suiteDef.sourceVariable, ([string]$suiteDef.sourceVariable -replace 'Tests$', 'CoverageGaps'))) {
        $assignment = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $tableName) }, $true) | Select-Object -First 1
        if ($assignment) { $ciTables += $assignment.Extent.Text }
    }
}
foreach ($extraTable in @('HardwareIntegrationAttendedOnly', 'HilTestSafety')) {
    $assignment = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $extraTable) }, $true) | Select-Object -First 1
    if ($assignment) { $ciTables += $assignment.Extent.Text }
}
$ciFn = @($ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Expand-AvbBareProgram' }, $true) | ForEach-Object { $_.Extent.Text })
$ciResolution = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Tests.Count -gt 0' -and $x.Extent.Text -match '\$TestList' }, $true) | Select-Object -First 1
if ($ciResolution -and $ciTables.Count -gt 0) {
    $ciRun = [scriptblock]::Create('param($Suite, [string[]]$Tests)' + "`n" + (($ciTables + $ciFn + $ciResolution.Extent.Text) -join "`n") + "`n" + '@($TestList)')
} else { $mdBad += 'Registry suite tables or -Tests resolution block missing' }
if ($feBad.Count -eq 0 -and $modeProbe.Count -gt 0) {
    $suite = $modeSuite; $program = $modeProgram; $exe = $modeExe
    $modeArgs = @($modeEntries | Where-Object { $_ -match ('^' + [regex]::Escape($program) + '\s+') } | ForEach-Object { ($_ -split '\s+', 2)[1] })
    $want = @($modeEntries)
    foreach ($selector in $program, $exe) {
        $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $selector -Arguments '' -Registry $feReg)
        if ($got -ne "$suite=$($want -join '|')") { $mdBad += "$selector -> '$got', expected registered modes [$($want -join '|')]" }
    }
    foreach ($arg in $modeArgs) {
        $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $program -Arguments $arg -Registry $feReg)
        if ($got -ne "$suite=$program $arg") { $mdBad += "explicit mode $arg -> '$got'" }
    }
    $syntheticA = '__probe_' + [string]$Registry.testcases[0].id
    $syntheticB = '__probe_' + [string]$Registry.testcases[1].id
    $syntheticC = '__probe_' + [string]$Registry.testcases[2].id
    $syn = [ordered]@{}
    $syn[$modeSuite] = @("$syntheticA --a", "$syntheticA --b x", "$syntheticB --c", "$syntheticC", "$syntheticC --z")
    $synCases = @(
        @($syntheticA, "$modeSuite=$syntheticA --a;$modeSuite=$syntheticA --b x"),
        @($syntheticB, "$modeSuite=$syntheticB --c"),
        @($syntheticC, "$modeSuite=$syntheticC;$modeSuite=$syntheticC --z"),
        @(($syntheticA + '_suffix'), '')
    )
    foreach ($case in $synCases) {
        $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $case[0] -Arguments '' -Registry $syn)
        if ($got -ne $case[1]) { $mdBad += "synthetic selector $($case[0]) -> '$got', expected '$($case[1])'" }
    }
    $modeEntry = if ($modeArgs.Count) { "$program $($modeArgs[0])" } else { $program }
    $duplicateCases = @(
        ,@('program then mode', @($program, $modeEntry), $want),
        ,@('mode then program', @($modeEntry, $program), $want),
        ,@('program twice', @($program, $exe), $want),
        ,@('mode twice with executable suffix', @($modeEntry, ($exe + ' ' + $modeArgs[0])), @($modeEntry))
    )
    foreach ($case in $duplicateCases) {
        $got = @(& $ciRun $suite $case[1])
        if ((@($got | Sort-Object) -join '|') -ne (@($case[2] | Sort-Object) -join '|')) { $mdBad += "$($case[0]): [$($got -join '|')], expected [$($case[2] -join '|')]" }
    }
    $got = & $ciRun $suite @($modeEntry, $program)
    if ($got.Count -gt 0 -and $got[0] -ne $modeEntry) { $mdBad += "first selector position changed: [$($got -join '|')]" }
    $ciAst = $ciTree
    $tables = @()
    foreach ($suiteDef in @($Registry.suites | Where-Object { $_.sourceVariable })) {
        foreach ($tableName in @([string]$suiteDef.sourceVariable, ([string]$suiteDef.sourceVariable -replace 'Tests$', 'CoverageGaps'))) {
            $assignment = $ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $tableName) }, $true) | Select-Object -First 1
            if ($assignment) { $tables += $assignment.Extent.Text }
        }
    }
    foreach ($extraTable in @('HardwareIntegrationAttendedOnly', 'HilTestSafety')) {
        $assignment = $ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq ('$' + $extraTable) }, $true) | Select-Object -First 1
        if ($assignment) { $tables += $assignment.Extent.Text }
    }
    $fnText = @($ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Expand-AvbBareProgram' }, $true) | ForEach-Object { $_.Extent.Text })
    $tl = $ciAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Tests.Count -gt 0' -and $x.Extent.Text -match '\$TestList' }, $true) | Select-Object -First 1
    if (-not $tl -or $tables.Count -eq 0) { $mdBad += 'Registry suite tables or -Tests resolution block missing' }
    else {
        $ciRun = [scriptblock]::Create('param($Suite, [string[]]$Tests)' + "`n" + (($tables + $fnText + $tl.Extent.Text) -join "`n") + "`n" + '@($TestList)')
        foreach ($suiteDef in @($Registry.suites | Where-Object { $_.sourceVariable -and $feReg.ContainsKey([string]$_.id) })) {
            $suiteId = [string]$suiteDef.id
            $sample = @($Registry.testcases | Where-Object { @($_.suiteMemberships | Where-Object { $_.suiteId -ceq $suiteId }).Count -gt 0 } | Select-Object -First 1)
            if (-not $sample.Count) { continue }
            $output = @(& $ciRun $suiteId @([string]$sample[0].runnerKey))
            if ($output.Count -eq 0) { $mdBad += "$suiteId selector from Registry did not resolve" }
        }
        foreach ($case in @(@($scriptSuite, @($scriptEntry), $scriptEntry), @($bareSuite, @($bareName), $bareName))) {
            if ($case[0] -and $case[1].Count -gt 0) {
                $output = @(& $ciRun $case[0] $case[1])
                if (@($output | Where-Object { $_ -eq $case[2] }).Count -eq 0) { $mdBad += "$($case[0]) selector [$($case[1] -join ',')] did not preserve [$($case[2])]" }
            }
        }
        $duplicateScript = @(& $ciRun $scriptSuite @($scriptEntry, $scriptEntry))
        if ($scriptEntry -and (@($duplicateScript | Where-Object { $_ -eq $scriptEntry }).Count -ne 1)) { $mdBad += 'script selection did not deduplicate its Registry entry' }
        }
}
tc_check 'TEST-HILPATH-025-a-program-without-arguments-runs-all-its-registered-modes-once' ($mdBad.Count -eq 0) ($mdBad -join '; ')

# 026: compare embedded command-line case modes with the Registry-derived multi-mode runner.
$ccBad = @()
if ($modeCase.Count -gt 0 -and $modeTarget.Count -gt 0 -and $modeTarget[0].properties.Source) {
    $sourcePath = Join-Path $RepoRoot ([string]$modeTarget[0].properties.Source -replace '/', '\\')
    if (Test-Path -LiteralPath $sourcePath) {
        $source = [System.IO.File]::ReadAllText($sourcePath)
        $include = [regex]::Match($source, '(?m)^\s*#\s*include\s*["<]([^">]*cases\.h)[">]')
        if ($include.Success) {
            $caseHeaderPath = Join-Path (Split-Path -Parent $sourcePath) ($include.Groups[1].Value -replace '/', '\\')
            if (-not (Test-Path -LiteralPath $caseHeaderPath)) { $caseHeaderPath = Join-Path $RepoRoot ($include.Groups[1].Value -replace '/', '\\') }
            if (Test-Path -LiteralPath $caseHeaderPath) {
                $header = [System.IO.File]::ReadAllText($caseHeaderPath)
                $table = [regex]::Match($header, '(?s)\w+\s*\[\]\s*=\s*\{(.*?)\r?\n\};')
                $caseArgs = @([regex]::Matches($table.Groups[1].Value, '\{\s*"(--[a-z0-9-]+)"\s*,') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
                $registeredArgs = @($modeArgs | Sort-Object)
                if ($caseArgs.Count -eq 0 -or ($caseArgs -join '|') -ne ($registeredArgs -join '|')) { $ccBad += "embedded modes [$($caseArgs -join '|')], Registry modes [$($registeredArgs -join '|')]" }
            } else { $ccBad += 'embedded command-line case header referenced by the runner source is missing' }
        } else { $ccBad += 'multi-mode runner source does not include a cases header' }
    } else { $ccBad += 'Registry build source for the selected runner is missing' }
}
tc_check 'TEST-HILPATH-026-STATIC-embedded-runner-modes-equal-their-registered-entries' ($ccBad.Count -eq 0) ($ccBad -join '; ')

# --- #458 (comment 7008463710, Q 2026-11-19): earlier failures never stop later independent tests at any layer ---------
# Maintainer decision #458 comment 7010425296 (2026-11-19) narrows 7008463710 into two rules, both covered here:
#   (1) admission/promotion unchanged: a failed required test job prevents deploy-staging, and automated HIL
#       starts only after 'CI - Standards Compliance & Quality Gates' concludes success (TEST-HILPATH-023);
#   (2) inside an admitted run every independent test and suite executes after earlier failures (TEST-HILPATH-021; the
#       runner and LocalSuites/FullSuite behaviour: TEST-HILGATE-040/104/109/110, TEST-LOCALSUITES-033/034).
# The hosted test jobs keep their needs without a status override (Q 92c95ee): that is pipeline structure, not asserted.
function Get-YamlJobBlock([string]$Text, [string]$Job) {
    $m = [regex]::Match($Text, "(?ms)^  $([regex]::Escape($Job)):\s*\r?\n(.*?)(?=^  [A-Za-z0-9_-]+:\s*\r?\n|\z)")
    if ($m.Success) { return $m.Groups[1].Value } else { return $null }
}
function Get-YamlJobIf([string]$Block) {
    if ($null -eq $Block) { return $null }
    $m = [regex]::Match($Block, '(?m)^    if:\s*(.+?)\s*$')
    if ($m.Success) { return $m.Groups[1].Value } else { return $null }
}
function Get-YamlJobNeeds([string]$Block) {
    if ($null -eq $Block) { return @() }
    $m = [regex]::Match($Block, '(?ms)^    needs:\s*(\[.*?\]|\r?\n(?:\s+-[^\r\n]*\r?\n)+)')
    if ($m.Success) { return @([regex]::Matches($m.Groups[1].Value, '[A-Za-z0-9_-]+') | ForEach-Object { $_.Value }) } else { return @() }
}
# 021 STATIC (workflow text, not a GitHub Actions run), rule (2): within an admitted HIL run every hardware suite
#     execution runs after an earlier failure, provided the staged package was deployed (the essential input).  Since
#     master #447 hil.yml runs ONE job 'hil' as a [Debug, Release] matrix: its two suite step definitions expanded across
#     the two configurations are four executions (not four textual steps), and fail-fast: false keeps a failing leg from
#     cancelling its sibling.  The hosted test matrices never cancel their sibling legs either.
$HardwareSuites = @($Registry.suites | Where-Object { ([string]$_.id).StartsWith([string]$DispatchPolicy.roles.hardwareSuitePrefix, [StringComparison]::Ordinal) } | ForEach-Object { [string]$_.id })
function Get-AvbHilContinuationViolations([string]$HilText) {
    $bad = @()
    $hil = Get-YamlJobBlock $HilText 'hil'
    if ($null -eq $hil) { return @("hil.yml: hardware job missing") }
    if ($hil -notmatch '(?m)^      fail-fast:\s*false\s*$') { $bad += 'hil: matrix fail-fast is not false (a failing leg cancels its sibling)' }
    $cfg = [regex]::Match($hil, '(?m)^        configuration:\s*\[([^\]\r\n]*)\]\s*$')
    $cfgs = @(if ($cfg.Success) { $cfg.Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim("'", '"') } | Where-Object { $_ } })
    foreach ($c in 'Debug', 'Release') { if ($cfgs -cnotcontains $c) { $bad += "hil: matrix configuration $c missing (found [$($cfgs -join ', ')])" } }
    if ($hil -notmatch '(?m)^      HIL_CONFIGURATION:\s*\$\{\{\s*matrix\.configuration\s*\}\}\s*$') { $bad += 'hil: HIL_CONFIGURATION is not bound to matrix.configuration' }
    $steps = @([regex]::Split($hil, '(?m)^      - name:') | Select-Object -Skip 1)
    if (@($steps | Where-Object { $_ -match '(?m)^        id:\s*deploy\s*$' }).Count -ne 1) { $bad += "hil: no single deployment step" }
    foreach ($suite in $HardwareSuites) {
        $suiteRx = [regex]::Escape($suite)
        $def = @($steps | Where-Object { $_ -match ("-Suite " + $suiteRx + "\b") })
        if ($def.Count -ne 1) { $bad += "hil: expected one $suite step definition, found $($def.Count)"; continue }
        if ($def[0] -notmatch '(?m)^        if:\s*\$\{\{\s*!cancelled\(\)\s*&&\s*steps\.deploy\.outcome\s*==\s*''success''\s*\}\}\s*$') { $bad += "hil: the $suite step does not continue after an earlier failure following successful deployment" }
        if ($def[0] -notmatch '-Configuration \$env:HIL_CONFIGURATION\b') { $bad += "hil: the $suite step does not use its matrix configuration" }
    }
    $suiteRx = (($HardwareSuites | ForEach-Object { [regex]::Escape($_) }) -join '|')
    $exec = @($steps | Where-Object { $_ -match ("-Suite (" + $suiteRx + ")\b") }).Count * $cfgs.Count
    $expected = $HardwareSuites.Count * $cfgs.Count
    if ($exec -ne $expected) { $bad += "hil: expected $expected hardware suite executions, found $exec" }
    return $bad
}
$ciText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\ci-standards-compliance.yml'))
$hilText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\hil.yml'))
$ciBad = @()
foreach ($j in 'unit-tests', 'integration-tests') {
    $b = Get-YamlJobBlock $ciText $j
    if ($null -eq $b -or $b -notmatch '(?m)^      fail-fast:\s*false\s*$') { $ciBad += "${j}: matrix fail-fast is not false" }
}
$ciBad += @(Get-AvbHilContinuationViolations $hilText)
tc_check 'TEST-HILPATH-021-STATIC-admitted-hil-run-and-test-matrices-continue-after-earlier-failures' ($ciBad.Count -eq 0) ($ciBad -join '; ')

# 023 STATIC, rule (1): admission and promotion stay conditional on success.  deploy-staging needs the required test and
#     gate jobs and has no status function in its condition (GitHub adds the implicit success(): a failed or skipped need
#     skips staging); hil.yml is triggered by the completed CI workflow; authorize, the hardware job 'hil' and
#     hil-acceptance require workflow_run.conclusion == 'success', 'hil' and hil-acceptance also the authorization, and
#     no status function lets 'hil' run past a failed or skipped authorize.  hil-gate only reports: it must still run
#     (always()) for failed runs and never require a successful upstream.  The trust-boundary assertions in
#     the trust-boundary checker (REAL-008, FX-023) are retained unchanged.
function Get-AvbHilAdmissionViolations([string]$HilText, [string]$CiText) {
    $bad = @()
    $dep = Get-YamlJobBlock $CiText 'deploy-staging'
    if ($null -eq $dep) { $bad += 'deploy-staging missing' }
    else {
        $needList = Get-YamlJobNeeds $dep
        foreach ($n in 'code-quality', 'unit-tests', 'integration-tests', 'acceptance-tests', 'security-scan') { if ($needList -notcontains $n) { $bad += "deploy-staging does not need $n" } }
        $depIf = [regex]::Match($dep, '(?ms)^    if:\s*\|?\s*\r?\n?(.*?)(?=^    [A-Za-z_-]+:)')
        if (-not $depIf.Success) { $bad += 'deploy-staging has no job condition' }
        elseif ($depIf.Groups[1].Value -match 'always\(\)|cancelled\(\)|failure\(\)|success\(\)') { $bad += "deploy-staging condition overrides the status check: $($depIf.Groups[1].Value.Trim() -replace '\s+', ' ')" }
    }
    if ($HilText -notmatch "(?ms)workflow_run:\s*\r?\n\s+workflows:\s*\[\s*`"CI - Standards Compliance & Quality Gates`"\s*\]\s*\r?\n\s+types:\s*\[\s*completed\s*\]") { $bad += "hil.yml is not triggered by the completed 'CI - Standards Compliance & Quality Gates' workflow" }
    $concl = 'github\.event\.workflow_run\.conclusion\s*==\s*''success'''
    $authz = 'needs\.authorize\.outputs\.authorized\s*==\s*''true'''
    foreach ($j in 'authorize', 'hil', 'hil-acceptance') {
        $b = Get-YamlJobBlock $HilText $j
        $if = Get-YamlJobIf $b
        if ($null -eq $if -or $if -notmatch $concl) { $bad += "hil.yml ${j}: does not require workflow_run.conclusion == 'success'" }
        if ($j -ne 'authorize') {
            if ($null -eq $if -or $if -notmatch $authz) { $bad += "hil.yml ${j}: does not require needs.authorize.outputs.authorized == 'true'" }
            if ((Get-YamlJobNeeds $b) -notcontains 'authorize') { $bad += "hil.yml ${j}: does not need authorize" }
        }
    }
    $hilIf = Get-YamlJobIf (Get-YamlJobBlock $HilText 'hil')
    if ($hilIf -and $hilIf -match 'always\(\)|cancelled\(\)|failure\(\)') { $bad += "hil.yml hil: condition overrides the status of authorize: $hilIf" }
    $g = Get-YamlJobBlock $HilText 'hil-gate'
    if ($null -eq $g) { $bad += 'hil.yml: hil-gate missing' }
    else {
        $gIf = Get-YamlJobIf $g
        if ($null -eq $gIf -or $gIf -notmatch '^\$\{\{\s*always\(\)\s*&&') { $bad += 'hil-gate: does not run after failed or skipped needs (no leading always())' }
        if ($gIf -and $gIf -match $concl) { $bad += 'hil-gate: requires a successful upstream CI, so a failed run is never reported' }
        $gNeeds = Get-YamlJobNeeds $g
        foreach ($n in 'authorize', 'hil', 'hil-acceptance') { if ($gNeeds -notcontains $n) { $bad += "hil-gate: does not need $n (cannot report its result)" } }
        if ($g -notmatch '(?m)^    runs-on:\s*ubuntu-latest\s*$') { $bad += 'hil-gate: not GitHub-hosted (reporting only)' }
        if ($g -match 'actions/checkout') { $bad += 'hil-gate: checks out repository code (reporting only)' }
    }
    return $bad
}
$admBad = @(Get-AvbHilAdmissionViolations $hilText $ciText)
tc_check 'TEST-HILPATH-023-STATIC-failed-unit-or-integration-cannot-stage-or-start-automated-hil' ($admBad.Count -eq 0) ($admBad -join '; ')

# 024 negative controls for 021/023 (synthetic: each fixture is the real workflow text with ONE deliberate weakening of
#     one job; nothing is written to disk).  Every fixture must change the text and be rejected with the named violation.
function New-AvbJobMutation([string]$Text, [string]$Job, [string]$Pattern, [string]$To) {
    $b = Get-YamlJobBlock $Text $Job
    if ($null -eq $b) { return $null }
    $rx = [regex]::new($Pattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
    if (-not $rx.IsMatch($b)) { return $null }
    $nb = $rx.Replace($b, [System.Text.RegularExpressions.MatchEvaluator] { param($m) $To }.GetNewClosure(), 1)
    return $Text.Replace($b, $nb)
}
$ncBad = @()
$ifOk = '\$\{\{ !cancelled\(\) && steps\.deploy\.outcome == ''success'' \}\}'
$controls = @(
    @{ n = 'configuration Release missing';         k = 'C'; j = 'hil';       p = 'configuration: \[Debug, Release\]';                 t = 'configuration: [Debug]';      e = 'matrix configuration Release missing' }
    @{ n = 'configuration Debug missing';           k = 'C'; j = 'hil';       p = 'configuration: \[Debug, Release\]';                 t = 'configuration: [Release]';    e = 'matrix configuration Debug missing' }
    @{ n = 'fail-fast true cancels the sibling';    k = 'C'; j = 'hil';       p = 'fail-fast: false';                                  t = 'fail-fast: true';             e = 'fail-fast is not false' }
    @{ n = 'fail-fast absent (default cancels)';    k = 'C'; j = 'hil';       p = '^      fail-fast: false\s*\r?\n';                   t = '';                            e = 'fail-fast is not false' }
    @{ n = 'hil without the CI conclusion guard';   k = 'A'; j = 'hil';       p = "github\.event\.workflow_run\.conclusion == 'success' && "; t = '';                     e = "hil.yml hil: does not require workflow_run.conclusion" }
    @{ n = 'hil without the authorization guard';   k = 'A'; j = 'hil';       p = " && needs\.authorize\.outputs\.authorized == 'true'"; t = '';                          e = "hil.yml hil: does not require needs.authorize.outputs.authorized" }
    @{ n = 'hil runs past a failed authorize';      k = 'A'; j = 'hil';       p = '^    if: ';                                          t = '    if: always() && ';       e = 'hil.yml hil: condition overrides the status of authorize' }
    @{ n = 'authorize without the CI conclusion';   k = 'A'; j = 'authorize'; p = "github\.event\.workflow_run\.conclusion == 'success' && "; t = '';                     e = "hil.yml authorize: does not require workflow_run.conclusion" }
    @{ n = 'acceptance without the authorization';  k = 'A'; j = 'hil-acceptance'; p = " && needs\.authorize\.outputs\.authorized == 'true'"; t = '';                     e = "hil.yml hil-acceptance: does not require needs.authorize.outputs.authorized" }
    @{ n = 'hil-gate without always()';             k = 'A'; j = 'hil-gate';  p = 'always\(\) && ';                                   t = '';                            e = 'hil-gate: does not run after failed or skipped needs' }
    @{ n = 'hil-gate requires a successful CI';     k = 'A'; j = 'hil-gate';  p = "github\.event\.workflow_run\.event == 'pull_request'"; t = "github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.event == 'pull_request'"; e = 'hil-gate: requires a successful upstream CI' }
    @{ n = 'staging without unit-tests';            k = 'S'; j = 'deploy-staging'; p = '^\s+unit-tests,\r?\n';                          t = '';                            e = 'deploy-staging does not need unit-tests' }
    @{ n = 'staging past failed needs';             k = 'S'; j = 'deploy-staging'; p = '^    if: \|\r?\n';                               t = "    if: |`r`n      always() &&`r`n"; e = 'deploy-staging condition overrides the status check' }
)
foreach ($suite in $HardwareSuites) {
    $suiteRx = [regex]::Escape($suite)
    $controls += @{ n = "$suite without continuation condition"; k = 'C'; j = 'hil'; p = "(- name: Run $suiteRx\r?\n\s+if: )$ifOk"; t = $null; e = "the $suite step does not continue after an earlier failure" }
    $controls += @{ n = "$suite step removed"; k = 'C'; j = 'hil'; p = "(?s)^      - name: Run $suiteRx\r?\n.*?(?=^      - name:)"; t = ''; e = "expected one $suite step definition, found 0" }
}
foreach ($c in $controls) {
    $src = if ($c.k -eq 'S') { $ciText } else { $hilText }
    $to = $c.t
    if ($null -eq $to) {
        # keep the step header, replace only its condition: the hardware suite loses its deployment condition
        $to = $null; $m = [regex]::Match((Get-YamlJobBlock $src $c.j), $c.p)
        if ($m.Success) { $to = $m.Groups[1].Value + '${{ !cancelled() }}' }
    }
    $mut = if ($null -ne $to) { New-AvbJobMutation $src $c.j $c.p $to } else { $null }
    if ($null -eq $mut -or $mut -eq $src) { $ncBad += "$($c.n): fixture did not apply to the real workflow text"; continue }
    $v = switch ($c.k) {
        'C' { @(Get-AvbHilContinuationViolations $mut) }
        'A' { @(Get-AvbHilAdmissionViolations $mut $ciText) }
        'S' { @(Get-AvbHilAdmissionViolations $hilText $mut) }
    }
    if (@($v | Where-Object { $_ -like "*$($c.e)*" }).Count -eq 0) { $ncBad += "$($c.n): not rejected (violations: $($v -join ' | '))" }
}
tc_check 'TEST-HILPATH-024-negative-controls-reject-missing-configurations-sibling-cancellation-missing-continuation-weakened-admission' ($ncBad.Count -eq 0) ($ncBad -join '; ')

# 022 STATIC: Run-Tests.ps1 (needs elevation, so it is not executed offline) records a failed precondition check or a
#     missing/empty test directory and still dispatches every suite; the only exit before dispatch is the elevation check.
$rtAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot $Registry.sourceOfTruth.localRunnerScript), [ref]$null, [ref]$null)
$dispatchAt = $rtAst.Find({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$ReportDir' }, $true)
$earlyExits = @(if ($dispatchAt) { $rtAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.ExitStatementAst] -and $x.Extent.StartOffset -lt $dispatchAt.Extent.StartOffset }, $true) })
$rtBad = @()
if (-not $dispatchAt) { $rtBad += 'dispatch section ($ReportDir assignment) not found' }
foreach ($x in $earlyExits) {
    $p = $x.Parent; while ($p -and -not ($p -is [System.Management.Automation.Language.IfStatementAst])) { $p = $p.Parent }
    $cond = if ($p) { ($p.Clauses[0].Item1.Extent.Text -replace '\s+', ' ') } else { '(not inside an if)' }
    if ($cond -notmatch 'IsInRole\(\[Security\.Principal\.WindowsBuiltInRole\]::Administrator\)') { $rtBad += "line $($x.Extent.StartLineNumber): exit before dispatch ($cond)" }
}
tc_check 'TEST-HILPATH-022-STATIC-run-tests-frontend-records-precondition-and-binary-failures-and-still-dispatches' ($rtBad.Count -eq 0) ($rtBad -join '; ')

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-HILPATH: test binaries can be dispatched outside the authoritative HIL gates (characterization)" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-HILPATH: all test-binary dispatch routes pass the authoritative HIL gates" -ForegroundColor Green
exit 0
