# test_hil_dispatch_paths.ps1
# TEST-HILPATH-*: every route that executes test binaries on the HIL machine must pass through the authoritative
# dispatcher (tools/test/Run-Tests-CI.ps1: HIL safety classification + build provenance), or be retired.
#
# Characterization test (offline, static).  NONE of the analyzed scripts is executed.  Comments are stripped
# (PowerShell tokenizer; `rem` / `::` lines in .bat) before matching.  RED results document bypass paths that
# require migration.  Registered in Unit (Q 2026-10-29): it stays RED until every route is repaired.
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
#   archived-gated  - tools/archive/** kept for audit/reproduction; delegates only through gated routes
#   offline-test    - tests/unit/** registered Unit test; the launch text is fixture data or a sandboxed runner copy

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent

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
$DispatchScripts = @('Run-Tests.ps1', 'Run-Tests-Elevated.ps1', 'Run-Tests-CI.ps1')
# Delegation = a dispatch-script name inside an actual command (invocation, Join-Path, Start-Process, ...),
# not inside a message (Write-*/Out-*) or a throw statement.  .bat: any non-comment mention.
# A call of a local message callback is no command of its own (#486): '& $v ...' / '. $v ...' where the file binds $v
# only by assignments of script block literals whose commands are all Write-*/Out-* (the commands this scan treats as
# output) and never as a parameter or loop variable.  Its arguments are text for that output.  Any other binding, or a
# callback body with another command or an invocation operator, keeps the call scanned like every other command.
$script:CallbackCache = @{}
function Get-MessageCallbackNames($Ast) {
    # Keyed by the syntax tree object itself (reference identity; Get-ParsedAst returns one tree per file).
    if ($script:CallbackCache.ContainsKey($Ast)) { return $script:CallbackCache[$Ast] }
    $ok = @{}; $bad = @{}
    $nodes = $Ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -or
                                      $x -is [System.Management.Automation.Language.ParameterAst] -or $x -is [System.Management.Automation.Language.ForEachStatementAst] }, $true)
    foreach ($x in $nodes) {
        if ($x -is [System.Management.Automation.Language.ParameterAst]) { $bad[$x.Name.VariablePath.UserPath.ToLowerInvariant()] = $true; continue }
        if ($x -is [System.Management.Automation.Language.ForEachStatementAst]) { $bad[$x.Variable.VariablePath.UserPath.ToLowerInvariant()] = $true; continue }
        $left = $x.Left; if ($left -is [System.Management.Automation.Language.ConvertExpressionAst]) { $left = $left.Child }
        if ($left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
        $n = $left.VariablePath.UserPath.ToLowerInvariant()
        # The value: a script block literal, written as '$v = { }' (CommandExpressionAst) or inside a one-element pipeline.
        $r = $x.Right
        if ($r -is [System.Management.Automation.Language.PipelineAst] -and $r.PipelineElements.Count -eq 1) { $r = $r.PipelineElements[0] }
        $sb = if ($x.Operator -eq [System.Management.Automation.Language.TokenKind]::Equals -and $r -is [System.Management.Automation.Language.CommandExpressionAst] -and
                  $r.Expression -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { $r.Expression.ScriptBlock } else { $null }
        $pure = ($null -ne $sb)
        if ($pure) {
            foreach ($c in @($sb.FindAll({ param($y) $y -is [System.Management.Automation.Language.CommandAst] }, $true))) {
                if ([string]$c.GetCommandName() -notmatch '^(Write-|Out-)') { $pure = $false; break }
            }
        }
        if ($pure) { $ok[$n] = $true } else { $bad[$n] = $true }
    }
    $names = @{}; foreach ($n in $ok.Keys) { if (-not $bad.ContainsKey($n)) { $names[$n] = $true } }
    $script:CallbackCache[$Ast] = $names
    return $names
}
function Test-MessageCallbackCall($Cmd, $Ast) {
    if ($Cmd.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Ampersand -and
        $Cmd.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Dot) { return $false }
    $e0 = $Cmd.CommandElements[0]
    if ($e0 -isnot [System.Management.Automation.Language.VariableExpressionAst]) { return $false }
    return (Get-MessageCallbackNames $Ast).ContainsKey($e0.VariablePath.UserPath.ToLowerInvariant())
}
function Get-DelegationTargets([string]$Path) {
    if ($Path -match '\.(bat|cmd)$') {
        $c = Get-CodeText $Path
        return @($DispatchScripts | Where-Object { [regex]::IsMatch($c, '(?<![-\w])' + [regex]::Escape($_)) })
    }
    $ast = Get-ParsedAst $Path
    $cmds = $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true)
    $texts = @($cmds | Where-Object { $_.GetCommandName() -notmatch '^(Write-|Out-)' -and -not (Test-MessageCallbackCall $_ $ast) } | ForEach-Object { $_.Extent.Text })
    return @($DispatchScripts | Where-Object { $n = $_; @($texts | Where-Object { [regex]::IsMatch($_, '(?<![-\w])' + [regex]::Escape($n)) }).Count -gt 0 })
}

# ---------------------------------------------------------------------------------------------------------
# Test-program identity (Build-Tests names and outputs; Diagnostic artifacts are not test programs)
# ---------------------------------------------------------------------------------------------------------
. (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
$RegistryRead = Read-AvbTestRegistry
$regProblems = @(foreach ($k in @($RegistryRead.Problems.Keys)) { foreach ($m in @($RegistryRead.Problems[$k])) { "${k}: $m" } })
if ($regProblems.Count -gt 0) { Write-Host "[FAIL] TEST-HILPATH: test registry $($RegistryRead.Path) is invalid: $($regProblems -join '; ')" -ForegroundColor Red; exit 1 }
# Artifact classifications: artifact.classification in the registry, through the shared reader (#486, ADR #552; the runner
# keeps no table of its own), keyed by artifact id.
$cls = [ordered]@{}
foreach ($p in @($RegistryRead.Registry.programs)) { $pa = $p.PSObject.Properties['artifact']; if ($null -eq $pa -or $null -eq $pa.Value -or $null -eq $pa.Value.classification) { continue }; $cls[[string]$pa.Value.id] = [string]$pa.Value.classification }
$Diagnostic = @($cls.Keys | Where-Object { [string]$cls[$_] -match '^Diagnostic:' })
$TestBins = @()
# Build target names and output names from the registry build definitions Build-Tests.ps1 builds (#486, ADR #552).
foreach ($p in @($RegistryRead.Registry.programs)) {
    if ([string]$p.kind -cne 'executable') { continue }
    foreach ($t in @($p.build.targets)) {
        $TestBins += [string]$t.properties.Name
        $o = $t.properties.PSObject.Properties['Output']
        if ($o) { $TestBins += [System.IO.Path]::GetFileNameWithoutExtension([string]$o.Value) }
    }
}
$TestBins = @($TestBins | Sort-Object -Unique | Where-Object { $Diagnostic -notcontains $_ })
$BinExeRx  = '(?i)(?<![\w-])(' + (($TestBins | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')\.exe\b'
$TestDirRx = '(?i)avb_test[\\/]|\$testExeDir\b|-Filter\s+["'']?\*\.exe'
# Built once (same patterns, same options as the static [regex]::IsMatch calls they replace - performance only).
$TestDirRegex = New-Object System.Text.RegularExpressions.Regex $TestDirRx
# $BinExeRx evaluated only around each ".exe" (performance, 2026-10-30, same result as [regex]::IsMatch($Text, $BinExeRx)): the
# lookbehind + ~100-name alternation is tried at every position, 29 s for the 46 MB that the 15 command targets of
# test_hil_trust_boundary.ps1 expand to (0.2 s windowed; RegexOptions.Compiled measured 2x SLOWER on PowerShell 5.1).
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
    # (performance, 2026-10-30: that repeated copying was quadratic - 30 s for test_hil_trust_boundary.ps1, whose 15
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
        if (Test-MessageCallbackCall $c $ast) { continue }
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
$fixtures = [ordered]@{
    'amp_var.ps1'      = @('direct', '$exe = Join-Path ''build\tools\avb_test\x64\Debug'' ''x.bin''; & $exe caps')
    'amp_literal.ps1'  = @('direct', "& '.\build\tools\avb_test\x64\Debug\avb_test_i226.exe' caps")
    'amp_nested.ps1'   = @('direct', '$d = Join-Path $PSScriptRoot ''..\build\tools\avb_test\x64''; $exe = Join-Path $d ''Debug\test_ptp_freq.exe''; & $exe')
    'bare_exe.ps1'     = @('direct', '.\avb_test_i226.exe selftest')
    'start_proc.ps1'   = @('direct', '$p = "C:\r\test_ioctl_tas.exe"; Start-Process -FilePath $p -Wait')
    'dotnet.ps1'       = @('direct', '$psi = New-Object System.Diagnostics.ProcessStartInfo; $psi.FileName = "$dir\test_ioctl_tas.exe"; [System.Diagnostics.Process]::Start($psi)')
    'iex.ps1'          = @('direct', 'Invoke-Expression ".\build\tools\avb_test\x64\Debug\test_ioctl_tas.exe"')
    'loop_all.ps1'     = @('direct', 'foreach ($t in (Get-ChildItem ''C:\x'' -Filter *.exe)) { & $t.FullName }')
    'cmd_c.ps1'        = @('direct', 'cmd /c "avb_test_i226.exe caps"')
    'launch.bat'       = @('direct', "@echo off`r`n""%~dp0build\tools\avb_test\x64\Debug\avb_test_i226.exe"" caps")
    'setvar.cmd'       = @('direct', "set T=build\tools\avb_test\x64\Debug\x.bin`r`n%T% caps")
    'run.mak'          = @('direct', "TARGET = test_ptp_freq.exe`r`nrun: `$(TARGET)`r`n`t.\`$(TARGET)")
    'tasks.json'       = @('direct', '{ "tasks": [ { "command": "powershell", "args": [ "-Command", "./avb_test_i226.exe" ] } ] }')
    'wf.yml'           = @('direct', "jobs:`r`n  t:`r`n    steps:`r`n      - run: |`r`n          & build\tools\avb_test\x64\Debug\test_ioctl_tas.exe")
    'deleg_frontend.ps1' = @('delegates', '& (Join-Path $PSScriptRoot ''Run-Tests.ps1'') -Full')
    'benign_msg.ps1'   = @('none', 'Write-Host "run avb_test_i226.exe manually"; $x = ''avb_test_i226.exe''')
    'benign_link.mak'  = @('none', "TARGET = test_ptp_freq.exe`r`nall: `$(TARGET)`r`n`tlink /OUT:`$(OUTDIR)\`$(TARGET) a.obj`r`n`t@if exist `$(TARGET) del `$(TARGET)")
    'benign_diag.json' = @('none', '{ "tasks": [ { "args": [ "-Command", "./quick_diagnostics.exe" ] } ] }')
    'benign_build.cmd' = @('none', "cl avb_test_i219.c /Fe:avb_test_i219.exe`r`nnmake -f tools\avb_test\avb_diagnostic.mak`r`ndir ""build\tools\avb_test\x64\Debug\*.exe""")
    'bat_after_build.bat' = @('direct', "cl avb_test_i219.c /Fe:avb_test_i219.exe`r`navb_test_i219.exe")
    'benign_ci.ps1'    = @('none', '& (Join-Path $PSScriptRoot ''Run-Tests-CI.ps1'') -Suite HardwareUnit -Tests @(''test_ptp_freq'')')
    # #486: a local message callback handed the wrapper name as text is no delegation; the same name invoked, directly
    # or through a callback that starts what it is given (or calls anything besides Write-*/Out-*), is one.
    'callback_msg.ps1'    = @('nodelegation', '$blocked = { param([string]$Why) Write-Host "blocked: $Why" }; & $blocked ''run through tools\test\Run-Tests-Elevated.ps1''')
    'wrapper_call.ps1'    = @('delegates', '& ''.\tools\test\Run-Tests-Elevated.ps1'' -TestName x')
    'callback_launch.ps1' = @('delegates', '$run = { param([string]$P) & $P -TestName x }; & $run ''.\tools\test\Run-Tests-Elevated.ps1''')
    'callback_fn.ps1'     = @('delegates', '$cb = { param([string]$P) Invoke-Thing $P }; & $cb ''.\tools\test\Run-Tests-Elevated.ps1''')
    'callback_rebound.ps1' = @('delegates', '$cb = { param([string]$M) Write-Host $M }; $cb = { param([string]$P) & $P }; & $cb ''.\tools\test\Run-Tests-Elevated.ps1''')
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
    if ($want -eq 'delegates' -and @($dl | Where-Object { $_ -ne 'Run-Tests-CI.ps1' }).Count -eq 0) { $fxBad += "${k}: delegation not detected" }
    if ($want -eq 'delegates' -and @($f.Refs | Where-Object { $_ -match 'Run-Tests(-Elevated)?\.ps1' }).Count -eq 0) { $fxBad += "${k}: delegating command missing from the delegation-graph references" }
    # Delegation reaches the result through both channels: Get-DelegationTargets and the reference texts of the graph.
    if ($want -eq 'nodelegation') {
        if (@($dl).Count -gt 0) { $fxBad += "${k}: false delegation: $(@($dl) -join ',')" }
        $nameRefs = @($f.Refs | Where-Object { $r = $_; @($DispatchScripts | Where-Object { $r.Contains($_) }).Count -gt 0 })
        if ($nameRefs.Count -gt 0) { $fxBad += "${k}: false delegation-graph reference: $($nameRefs -join ' | ')" }
    }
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
$Inventory = [ordered]@{
    'tools/test/Run-Tests-CI.ps1'                                     = 'supported'
    'tools/test/Run-Tests.ps1'                                        = 'gated'
    'tools/test/Run-Tests-Elevated.ps1'                               = 'gated'
    'tools/benchmark/Run-DriverBenchmark.ps1'                         = 'gated'
    'tools/development/Check-System.ps1'                              = 'gated'
    'scripts/build_and_test.ps1'                                      = 'gated'
    'tests/integration/ioctl/Test-ISSUE328-TAS-CaseSelection.ps1'     = 'gated'
    '.vscode/tasks.json'                                              = 'gated'
    '.vscode/settings.json'                                           = 'gated'   # terminal auto-approval patterns name Run-Tests-Elevated.ps1
    '.github/workflows/ci-standards-compliance.yml'                   = 'gated'
    '.github/workflows/hil.yml'                                       = 'gated'
    'tests/integration/ndis_receive/Makefile.mak'                     = 'gated'
    'tests/integration/tx_timestamp/Makefile.mak'                     = 'gated'
    'tools/test/Invoke-AvbTxTimestampProbe.ps1'                       = 'gated'
    'tools/test/New-AvbHilBaselineEvidence.ps1'                       = 'gated'
    'tools/archive/deprecated/LocalSuites.ps1'                        = 'archived-gated'   # actively used manual orchestrator
    'tools/archive/deprecated/FullSuite.ps1'                          = 'archived-gated'
    'tools/archive/deprecated/328_diagnostic_run.ps1'                 = 'archived-gated'
    'tools/archive/deprecated/issue_328repro.ps1'                     = 'archived-gated'
    'tools/archive/deprecated/run-check-elevated.ps1'                 = 'archived-gated'
    'tools/archive/deprecated/test/investigation_proc_issue328.ps1'   = 'archived-gated'
    'tools/archive/deprecated/test/issue328_tescase_selections.ps1'   = 'archived-gated'
}
$unitEntries = @((Get-AvbTestSuiteSelection -Registry $RegistryRead.Registry -Suite 'Unit').Scheduled | Where-Object { $_ -match '^ps1:' } | ForEach-Object { $_.Substring(4) })
foreach ($k in @($Facts.Keys)) {
    if ($Inventory.Contains($k)) { continue }
    if ($k -like 'tests/unit/*' -and (Test-Capable $k)) { $Inventory[$k] = 'offline-test' }
}

# Reachability (Q 2026-10-29): tools/archive holds historical artifacts kept for audit - never rewritten, redirected,
# renamed, quarantined, executed or deleted.  An archived script is a bypass only when an ACTIVE entry point reaches it,
# directly or through other scripts; an archived script without an active caller is historical and listed for audit.
# Active entry points: every tracked launcher outside tools/archive except offline Unit tests (their launch text is
# fixture data), plus archived files that are documented supported operator entry points.
$ArchivedEntryPoints = @('tools/archive/deprecated/LocalSuites.ps1')   # .github/skills/run-tests/SKILL.md: the current operator-driven complete local run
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
$ActiveEntryPoints = @($Facts.Keys | Where-Object { ($_ -notlike 'tools/archive/*' -and -not ($Inventory.Contains($_) -and $Inventory[$_] -eq 'offline-test')) -or $ArchivedEntryPoints -contains $_ })
$Reachable = Get-AvbReachable $ActiveEntryPoints $Facts $leaf
$ArchivedUnreachable = @($Facts.Keys | Where-Object { $_ -like 'tools/archive/*' -and (Test-Capable $_) -and $Reachable -notcontains $_ })
foreach ($k in $ArchivedUnreachable) { Write-Host ("  [INFO] historical, no active caller (not a dispatch route): {0}" -f $k) -ForegroundColor DarkGray }

Write-Host ""
foreach ($k in $Inventory.Keys) { Write-Host ("  [INFO] {0}" -f (Show-Facts $k)) -ForegroundColor Yellow }
Write-Host ""

tc_check 'TEST-HILPATH-000-authoritative-dispatcher-enforces-provenance-and-classification' (Test-Gated 'tools/test/Run-Tests-CI.ps1') (Show-Facts 'tools/test/Run-Tests-CI.ps1')
tc_check 'TEST-HILPATH-001-run-tests-ps1-routes-through-the-gates' (Test-Gated 'tools/test/Run-Tests.ps1') (Show-Facts 'tools/test/Run-Tests.ps1')
tc_check 'TEST-HILPATH-002-run-tests-elevated-routes-through-the-gates' (Test-Gated 'tools/test/Run-Tests-Elevated.ps1') (Show-Facts 'tools/test/Run-Tests-Elevated.ps1')
tc_check 'TEST-HILPATH-003-driver-benchmark-routes-through-the-gates' (Test-Gated 'tools/benchmark/Run-DriverBenchmark.ps1') (Show-Facts 'tools/benchmark/Run-DriverBenchmark.ps1')
tc_check 'TEST-HILPATH-009-check-system-does-not-execute-test-binaries' (Test-Gated 'tools/development/Check-System.ps1') (Show-Facts 'tools/development/Check-System.ps1')
# 004: the deprecated quick-test launchers (archived, historical) are no dispatch route: no active entry point reaches
#      them, or every path through them is gated (Q 2026-10-29: reachability, never modification of the archive).
$bats = @('tools/archive/deprecated/test/Quick-Test-Debug.bat', 'tools/archive/deprecated/test/Quick-Test-Release.bat')
$batBad = @(foreach ($b in $bats) { if ($Reachable -contains $b -and -not (Test-Gated $b)) { "reachable from an active entry point and not gated: $(Show-Facts $b)" } })
tc_check 'TEST-HILPATH-004-deprecated-quick-test-launchers-unreachable-or-gated' ($batBad.Count -eq 0) ($batBad -join ' || ')
tc_check 'TEST-HILPATH-005-deprecated-fullsuite-routes-through-the-gates' (Test-Gated 'tools/archive/deprecated/FullSuite.ps1') (Show-Facts 'tools/archive/deprecated/FullSuite.ps1')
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
tc_check 'TEST-HILPATH-012-build-and-test-script-routes-through-the-gates' (Test-Gated 'scripts/build_and_test.ps1') (Show-Facts 'scripts/build_and_test.ps1')
tc_check 'TEST-HILPATH-013-vscode-tasks-launch-tests-only-through-the-gates' (Test-Gated '.vscode/tasks.json') (Show-Facts '.vscode/tasks.json')
$mk = @('tests/integration/ndis_receive/Makefile.mak', 'tests/integration/tx_timestamp/Makefile.mak')
tc_check 'TEST-HILPATH-014-makefile-run-targets-route-through-the-gates' (@($mk | Where-Object { -not (Test-Gated $_) }).Count -eq 0) (($mk | ForEach-Object { Show-Facts $_ }) -join ' || ')
# 015: archived files are never renamed or quarantined (Q 2026-10-29: tools/archive is a historical record, kept as is).
$qTracked = @($tracked | Where-Object { $_ -match '\.quarantined$' })
tc_check 'TEST-HILPATH-015-archive-never-quarantined' ($qTracked.Count -eq 0) ("tracked *.quarantined files (archive files are never renamed): {0}" -f ($qTracked -join ', '))
# 016: every active (non-archive) route classified gated is gated on every path - including callers of archived scripts.
$actBad = @($Inventory.Keys | Where-Object { $Inventory[$_] -in 'gated', 'supported' -and -not (Test-Gated $_) } | ForEach-Object { Show-Facts $_ })
tc_check 'TEST-HILPATH-016-every-active-route-is-gated-on-every-path' ($actBad.Count -eq 0) ($actBad -join ' || ')
# 017: offline tests are registered Unit tests under tests/unit (their launch text is fixture data or a sandboxed
#      runner copy - accepted by registration and their own sandbox contracts, e.g. TEST-HILGATE-028, not proven here).
$offBad = @($Inventory.Keys | Where-Object { $Inventory[$_] -eq 'offline-test' -and $unitEntries -notcontains $_ })
tc_check 'TEST-HILPATH-017-offline-test-launch-text-only-in-registered-unit-tests' ($offBad.Count -eq 0) ("not registered in UnitTests: {0}" -f ($offBad -join ', '))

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
#      and suite, fails closed for anything unregistered, and its full run is Unit + both hardware suites
#      (HardwareUnit, HardwareIntegration - the only ones, Q 2026-11-03).  Its own functions are loaded from its syntax tree and called offline (nothing executed
#      besides them; the dispatch itself is the shared executor tools/lib/AvbTestExecution.ps1 (#486), covered by TEST-HILGATE).
$feBad = @()
$fePath = Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'
$feAst = [System.Management.Automation.Language.Parser]::ParseFile($fePath, [ref]$null, [ref]$null)
$runCi = Join-Path $RepoRoot 'tools\test\Run-Tests-CI.ps1'; $repoRoot = $RepoRoot
foreach ($fn in 'ConvertTo-AvbEntryKey', 'Get-AvbRunnerRegistry', 'Resolve-AvbRunnerEntry') {
    $d = $feAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $fn }, $true)
    if ($d) { . ([scriptblock]::Create($d.Extent.Text)) } else { $feBad += "$fn missing" }
}
if ($feBad.Count -eq 0) {
    $feReg = Get-AvbRunnerRegistry
    # One representative case per resolution rule, selected from the registry model itself (#486 Increment 3; spec
    # 7447888822: no production test name or suite in this expected catalogue): the first qualifying invocation in
    # registry order.  Its expected entry and suite follow from the model and the front end's suite preference
    # HardwareUnit, HardwareIntegration, Unit, Integration (resolution policy of Run-Tests.ps1, not registry data).  A
    # program is named by its .exe output, as typed (a compile-only .obj artifact is no program name).  A rule
    # without a qualifying invocation is a finding, never a silent pass.  Unregistered names are synthetic.
    $pref = @('HardwareUnit', 'HardwareIntegration', 'Unit', 'Integration')
    $model = $script:AvbTestRegistryRead.Registry
    $rows = @(foreach ($p in @($model.programs)) { foreach ($v in @($p.invocations)) { if ($null -eq $v) { continue }
        $ms = @(@($v.suiteMemberships) | Where-Object { $null -ne $_ -and $pref -contains [string]$_.suiteId })
        [pscustomobject]@{ P = $p; V = $v; Suites = @($ms | ForEach-Object { [string]$_.suiteId } | Select-Object -Unique); Dispositions = @($ms | ForEach-Object { [string]$_.disposition })
                           Exe = ([string]$p.kind -ceq 'executable' -and $null -ne $p.artifact -and [string]$p.artifact.fileName -like '*.exe'); NoArgs = (@($v.arguments).Count -eq 0) } } })
    $rules = [ordered]@{
        'output file name differs from its build target' = { param($r) $r.Exe -and $r.NoArgs -and $r.Suites.Count -and [System.IO.Path]::GetFileNameWithoutExtension([string]$r.P.artifact.fileName) -cne [string]$r.V.runnerKey }
        'output file name equals its build target'       = { param($r) $r.Exe -and $r.NoArgs -and $r.Suites.Count -and [System.IO.Path]::GetFileNameWithoutExtension([string]$r.P.artifact.fileName) -ceq [string]$r.V.runnerKey }
        'registered argument variant'                    = { param($r) $r.Exe -and -not $r.NoArgs -and $r.Suites.Count -and -not @(@($r.V.arguments) | Where-Object { $_ -match '[\s"]' }).Count }
        'entry in two suites (the preferred one)'        = { param($r) ($r.Exe -or [string]$r.P.kind -ceq 'script') -and $r.NoArgs -and $r.Suites.Count -gt 1 }
        'declared coverage gap only'                     = { param($r) ($r.Exe -or [string]$r.P.kind -ceq 'script') -and $r.NoArgs -and $r.Suites.Count -and -not @($r.Dispositions | Where-Object { $_ -cne 'coverage-gap' }).Count }
        'Unit entry'                                     = { param($r) ($r.Exe -or [string]$r.P.kind -ceq 'script') -and $r.NoArgs -and $r.Suites.Count -eq 1 -and $r.Suites[0] -ceq 'Unit' }
        'registered script without a suite'              = { param($r) [string]$r.P.kind -ceq 'script' -and $r.NoArgs -and -not @($r.V.suiteMemberships).Count }
    }
    $cases = @()
    foreach ($n in $rules.Keys) {
        $r = @($rows | Where-Object { & $rules[$n] $_ })[0]
        if ($null -eq $r) { $feBad += "no registered invocation for the resolution rule '$n'"; continue }
        $name = if ([string]$r.P.kind -ceq 'script') { [System.IO.Path]::GetFileName([string]$r.P.script) } else { [string]$r.P.artifact.fileName }
        $cases += ,@($name, (@($r.V.arguments) -join ' '), (ConvertTo-AvbEntryKey ([string]$r.V.runnerKey)), $(if ($r.Suites.Count) { @($pref | Where-Object { $r.Suites -contains $_ })[0] } else { $null }))
    }
    # A classified non-test program (no invocation) resolves to no suite: it is never run.
    $cl = @(@($model.programs) | Where-Object { [string]$_.kind -ceq 'executable' -and $null -ne $_.artifact -and $_.artifact.classification -and [string]$_.artifact.fileName -like '*.exe' -and -not @($_.invocations).Count })[0]
    if ($cl) { $cases += ,@([string]$cl.artifact.fileName, '', [string]$cl.artifact.buildTargetId, $null) } else { $feBad += 'no classified program without invocations' }
    $cases += ,@('not_a_registered_program.exe', '', 'not_a_registered_program', $null)
    $cases += ,@('not_a_registered_script.ps1', '', 'ps1:not_a_registered_script.ps1', $null)
    Write-Host "  019 cases: $(@($cases | ForEach-Object { "$($_[0]) $($_[1]) -> $($_[2])/$($_[3])".Trim() }) -join '; ')"
    foreach ($c in $cases) {
        $r = Resolve-AvbRunnerEntry -Name $c[0] -Arguments $c[1] -Registry $feReg
        if ($r.Entry -ne $c[2] -or $r.Suite -ne $c[3]) { $feBad += "$($c[0]) $($c[1]) -> '$($r.Entry)'/'$($r.Suite)', expected '$($c[2])'/'$($c[3])'" }
    }
}
# The suite order of the full run is no literal list of this front end (#486 Increment 3, Q 2026-12-15): it is
# suites[].fullRunOrder of tests/Registry.json; TEST-HILPATH-027 evaluates it against the pre-migration reference.
$selRef = ConvertFrom-Json ([System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tests\unit\ci\fixtures\run-tests-selection-pre-migration.json'), [System.Text.Encoding]::UTF8))
$orderAsg = $feAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -eq '$suiteOrder' }, $true) | Select-Object -First 1
$orderLit = @()   # assigned in the branch: an empty if-value is $null in Windows PowerShell 5.1
if ($orderAsg) { $orderLit = @($orderAsg.Right.FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | Where-Object { @($selRef.suiteOrder) -ccontains $_.Value } | ForEach-Object { $_.Value }) }
# Its own finding list: $feBad gates the evaluations of 025/026 (front-end functions present), an order finding must not.
$feOrderBad = @()
if (-not $orderAsg) { $feOrderBad += 'no $suiteOrder assignment (full-run order)' }
elseif ($orderLit.Count) { $feOrderBad += "full-run order is a literal suite list [$($orderLit -join ',')]: $($orderAsg.Right.Extent.Text)" }
$feText = [System.IO.File]::ReadAllText($fePath)
if ($feText -notmatch 'PARTIAL / SMOKE') { $feBad += '-Quick not labelled as a partial run' }
if ($feText -match 'Read-Host') { $feBad += 'interactive prompt still present' }
tc_check 'TEST-HILPATH-019-run-tests-frontend-resolves-registered-entries-fails-closed-and-runs-every-suite' (($feBad.Count + $feOrderBad.Count) -eq 0) (@($feBad + $feOrderBad) -join '; ')

# 025 (#473): a program selected without arguments stands for all its registered modes, each once, in every local route
#      (Run-Tests.ps1 -TestExecutable and -Suite, the target of Run-Tests-Elevated.ps1 with and without -Suite, and the -Tests
#      selection of the shared executor that Run-Tests.ps1 and Run-Tests-CI.ps1 load, #486);
#      an explicit argument selects that mode only, an exact bare entry is run once, anything else fails closed.  The real
#      functions and dispatch statements are taken from the syntax trees; the runner calls are recorded, nothing is executed.
$mdBad = @()
# The case selection of 019, 025 and 027 comes from the registry model (#486 Increment 3; spec 7447888822: no production
# test name in the expected catalogue of this test).  STATIC source check of this file's own text: no string constant
# between the header comment and the verdict of 019, 025 or 027 names a registered program - a runner key or its program
# part, an artifact file name with or without .exe, a script path (/ or \) or a script file name.  Independent oracles
# elsewhere in this file (026: the case table of a test's own header) are outside these three sections.
$selfLines = [System.IO.File]::ReadAllLines($PSCommandPath)
$selRegions = @(foreach ($id in '019', '025', '027') {
    $a = -1; $b = -1
    for ($i = 0; $i -lt $selfLines.Count; $i++) { if ($a -lt 0) { if ($selfLines[$i].StartsWith("# $id")) { $a = $i + 1 } } elseif ($selfLines[$i].StartsWith("tc_check 'TEST-HILPATH-$id-")) { $b = $i + 1; break } }
    if ($a -lt 0 -or $b -lt 0) { $mdBad += "case selection of $id not found in this file" } else { ,@($id, $a, $b) } })
if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue) -or $null -eq $script:AvbTestRegistryRead.Registry) { $mdBad += 'registry not read: production names cannot be checked' }
else {
    $prodNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in @($script:AvbTestRegistryRead.Registry.programs)) {
        if ($p.PSObject.Properties['script'] -and $p.script) { $sp = [string]$p.script; foreach ($x in $sp, $sp.Replace('/', '\'), [System.IO.Path]::GetFileName($sp)) { [void]$prodNames.Add($x) } }
        if ($p.PSObject.Properties['artifact'] -and $p.artifact -and $p.artifact.PSObject.Properties['fileName'] -and $p.artifact.fileName) { $fnm = [string]$p.artifact.fileName; [void]$prodNames.Add($fnm); [void]$prodNames.Add([System.IO.Path]::GetFileNameWithoutExtension($fnm)) }
        if ($p.PSObject.Properties['invocations']) { foreach ($v in @($p.invocations)) { if ($v) { $k = [string]$v.runnerKey; [void]$prodNames.Add($k); [void]$prodNames.Add(($k -split '\s+', 2)[0]) } } }
    }
    $selfAst = [System.Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$null, [ref]$null)
    foreach ($s in @($selfAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true))) {
        $ln = $s.Extent.StartLineNumber
        foreach ($r in $selRegions) { if ($ln -ge $r[1] -and $ln -le $r[2] -and $prodNames.Contains([string]$s.Value)) { $mdBad += "$($r[0]) line ${ln}: '$($s.Value)' names a registered program" } }
    }
}
# The selection statements live in the shared executor (#486); its run state is module script scope, so the extracted
# statements are evaluated with '$script:' removed (local to the recording script block).
$ciTree = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1'), [ref]$null, [ref]$null)
$mdGroups = { param($r) if ($r.ContainsKey('Groups')) { @(foreach ($s in $r.Groups.Keys) { "$s=$(@($r.Groups[$s]) -join '|')" }) -join ';' } elseif ($r.Suite) { "$($r.Suite)=$($r.Entry)" } else { '' } }
# The representative records of 025 come from the registry model (#486 Increment 3, spec 7447888822), never from a list
# kept here: a program with two or more registered modes - all in one suite other than Unit, no bare entry of its own in
# any suite, built as <program>.exe by its own build target, so that the typed .exe name resolves to it - with the most
# modes (then ordinal name); two exact bare entries of that suite whose program also has registered modes - the exact
# entry runs once and never stands for those modes - nearest to the program's name first (longest common prefix, then
# ordinal: a sibling name must not pick up the program's modes either); and
# the first script entry of Unit.  A record that cannot be found is a finding (coverage not established), never a pass.
$sel025 = {
    param($Reg, $Programs)
    $o = [pscustomobject]@{ Problems = @(); Head = $null; Suite = $null; Want = @(); Bare = @(); Script = $null }
    $all = @(foreach ($s in @($Reg.Keys)) { @($Reg[$s]) })
    $heads = @($all | Where-Object { -not $_.StartsWith('ps1:') } | ForEach-Object { ($_ -split '\s+', 2)[0] } | Sort-Object -Unique -CaseSensitive)
    $cand = @(foreach ($h in $heads) {
        if ($all -ccontains $h) { continue }
        $in = @(foreach ($s in @($Reg.Keys)) { $m = @(@($Reg[$s]) | Where-Object { ($_ -split '\s+', 2)[0] -ceq $h }); if ($m.Count) { [pscustomobject]@{ Suite = $s; Modes = $m } } })
        if ($in.Count -ne 1 -or $in[0].Suite -ceq 'Unit' -or @($in[0].Modes).Count -lt 2) { continue }
        $exe = @($Programs | Where-Object { [string]$_.kind -ceq 'executable' -and $_.PSObject.Properties['artifact'] -and $_.artifact -and [string]$_.artifact.fileName -ceq "$h.exe" -and [string]$_.artifact.buildTargetId -ceq $h })
        if ($exe.Count -ne 1) { continue }
        [pscustomobject]@{ Head = $h; Suite = $in[0].Suite; Modes = @($in[0].Modes); N = @($in[0].Modes).Count } })
    $pick = @($cand | Sort-Object -Property @{ Expression = 'N'; Descending = $true }, @{ Expression = 'Head'; Descending = $false } -CaseSensitive) | Select-Object -First 1
    if (-not $pick) { $o.Problems += 'coverage not established: no registered program with two or more modes in one suite other than Unit, without a bare entry, built as <program>.exe'; return $o }
    $o.Head = $pick.Head; $o.Suite = $pick.Suite; $o.Want = @($pick.Modes)
    $lcp = { param($x, $y) $k = 0; while ($k -lt $x.Length -and $k -lt $y.Length -and $x[$k] -ceq $y[$k]) { $k++ }; $k }
    $bares = @(@($Reg[$pick.Suite]) | Where-Object { $_ -notmatch '\s' -and -not $_.StartsWith('ps1:') -and $_ -cne $pick.Head } | Where-Object { $b = $_; @($all | Where-Object { ($_ -split '\s+', 2)[0] -ceq $b -and $_ -cne $b }).Count -gt 0 } |
               ForEach-Object { [pscustomobject]@{ Name = $_; P = (& $lcp $_ $pick.Head) } } | Sort-Object -Property @{ Expression = 'P'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } -CaseSensitive | Select-Object -First 2 | ForEach-Object { $_.Name })
    if ($bares.Count -lt 2) { $o.Problems += "coverage not established: fewer than two exact bare entries with registered modes in suite $($pick.Suite) [$($bares -join ', ')]" }
    $o.Bare = $bares
    $o.Script = @(@($Reg['Unit']) | Where-Object { $_.StartsWith('ps1:') } | Sort-Object -CaseSensitive) | Select-Object -First 1
    if (-not $o.Script) { $o.Problems += 'coverage not established: no script entry in suite Unit' }
    return $o
}
if ($feBad.Count -eq 0) {
    $c25 = & $sel025 $feReg @($script:AvbTestRegistryRead.Registry.programs)
    $mdBad += @($c25.Problems)
    Write-Host "  025 cases: program $($c25.Head) ($(@($c25.Want).Count) modes in $($c25.Suite)), exact bare entries [$(@($c25.Bare) -join ', ')], script entry $($c25.Script)"
    if (@($c25.Problems).Count -eq 0) {
    $H = $c25.Head; $S = $c25.Suite; $want = @($c25.Want); $mA = $want[$want.Count - 1]; $mB = $want[0]; $aA = ($mA -split '\s+', 2)[1]; $aB = ($mB -split '\s+', 2)[1]; $bare = @($c25.Bare); $scr = $c25.Script
    foreach ($nm in $H, "$H.exe") {
        $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $nm -Arguments '' -Registry $feReg)
        if ($got -ne "$S=$($want -join '|')") { $mdBad += "$nm -> '$got', expected every registered mode [$($want -join '|')]" }
    }
    foreach ($m in $want) { $a = ($m -split '\s+', 2)[1]; $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $H -Arguments $a -Registry $feReg); if ($got -ne "$S=$m") { $mdBad += "explicit $a -> '$got'" } }
    foreach ($x in $bare) { $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $x -Arguments '' -Registry $feReg); if ($got -ne "$S=$x") { $mdBad += "exact bare entry $x -> '$got'" } }
    $syn = [ordered]@{ HardwareUnit = @('foo --a'); HardwareIntegration = @('foo --a', 'foo --b x', 'foo_extra --c', 'bar', 'bar --z'); Unit = @(); Integration = @() }
    # The selection fails explicitly when the model lacks a record: the synthetic registry has no program with modes in one
    # suite only and no built program, no bare entries without modes in pairs and no script entry.
    $p25 = & $sel025 $syn @()
    if (@($p25.Problems).Count -eq 0 -or @($p25.Problems)[0] -notmatch '^coverage not established') { $mdBad += "selection on a registry without the required records reported [$(@($p25.Problems) -join '; ')], expected 'coverage not established'" }
    $synCases = [ordered]@{ 'foo' = 'HardwareUnit=foo --a;HardwareIntegration=foo --b x'; 'foo_extra' = 'HardwareIntegration=foo_extra --c'; 'foo_ext' = ''; 'fo' = ''; 'bar' = 'HardwareIntegration=bar'; 'nothing' = '' }
    foreach ($k in $synCases.Keys) { $got = & $mdGroups (Resolve-AvbRunnerEntry -Name $k -Arguments '' -Registry $syn); if ($got -ne $synCases[$k]) { $mdBad += "synthetic $k -> '$got', expected '$($synCases[$k])'" } }
    $got = & $mdGroups (Resolve-AvbRunnerEntry -Name 'foo' -Arguments '--c' -Registry $syn); if ($got -ne '') { $mdBad += "unregistered explicit mode -> '$got'" }
    # the front end's own dispatch statement
    # The selection statement: -Suite S [-TestExecutable E], else -TestExecutable E, else -Quick, else the full run (#486).
    $disp = $feAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Suite' -and
                                       @($x.Clauses | Where-Object { $_.Item1.Extent.Text -eq '$TestExecutable' }).Count -eq 1 -and $x.Extent.Text -match 'Invoke-AvbLocalRun' }, $true) | Select-Object -First 1
    if (-not $disp) { $mdBad += 'Run-Tests.ps1: no dispatch statement' }
    else {
        $run = [scriptblock]::Create('param($TestExecutable, $TestArgs, $runnerRegistry, $ReportDir, $Suite = '''', $ResultsJson = '''') $rec = New-Object System.Collections.ArrayList; $Quick = $false; $suiteOrder = @()' + "`n" +
            'function Invoke-AvbLocalRun { param([string]$Label, [string]$Suite, [string[]]$Entries = @(), [string]$ReportDir, [string]$ResultsDocument) [void]$rec.Add("$Suite=$($Entries -join ''|'')") }' + "`n" +
            'function Add-AvbUnregistered([string]$Entry) { [void]$rec.Add("UNREGISTERED=$Entry") }' + "`n" + 'function Write-Step { }; function Write-Info { }; function Invoke-AvbStaticVerification { }' + "`n" +
            $disp.Extent.Text + "`n" + '$rec')
        $o = @(& $run "$H.exe" '' $feReg 'C:\r') -join ';'
        if ($o -ne "$S=$($want -join '|')") { $mdBad += "front-end dispatch of the bare program: '$o'" }
        $o = @(& $run "$H.exe" $aA $feReg 'C:\r') -join ';'
        if ($o -ne "$S=$mA") { $mdBad += "front-end dispatch of ${aA}: '$o'" }
        $o = @(& $run 'not_a_registered_program.exe' '' $feReg 'C:\r') -join ';'
        if ($o -ne 'UNREGISTERED=not_a_registered_program') { $mdBad += "front-end dispatch of an unregistered program: '$o'" }
        # -Suite: one run of that suite with the entry as given (the executor resolves it against the suite, cases below).
        $o = @(& $run "$H.exe" '' $feReg 'C:\r' $S) -join ';'
        if ($o -ne "$S=$H.exe") { $mdBad += "front-end -Suite dispatch of the bare program: '$o'" }
        $o = @(& $run "$H.exe" $aA $feReg 'C:\r' $S) -join ';'
        if ($o -ne "$S=$H.exe $aA") { $mdBad += "front-end -Suite dispatch of ${aA}: '$o'" }
        $o = @(& $run '' '' $feReg 'C:\r' 'HardwareUnit') -join ';'
        if ($o -ne 'HardwareUnit=') { $mdBad += "front-end -Suite dispatch without an entry: '$o'" }
    }
    # The executor's -Tests <program> list resolution with its own tables (Run-Tests.ps1 and Run-Tests-CI.ps1, #486)
    $tl = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Tests.Count -gt 0' -and $x.Extent.Text -match '\$(script:)?TestList' }, $true) | Select-Object -First 1
    # The runner selects from tests/Registry.json through the shared reader (#486, ADR #552): that reader, then the runner's
    # own registry and selection statements and its safety table.
    $tables = @((". '{0}'" -f (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1').Replace("'", "''"))) + @(foreach ($n in 'RegistryRead', 'SuiteSelection', 'NonHardwareSuiteEntries', 'HilTestSafety') {
        $a = $ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and $x.Left.Extent.Text -in @("`$$n", "`$script:$n") }, $true) | Select-Object -First 1
        if ($a) { $a.Extent.Text -replace '\$script:', '$' } else { $mdBad += "executor library: table $n missing" } })
    $fnText = @($ciTree.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq 'Expand-AvbBareProgram' }, $true) | ForEach-Object { $_.Extent.Text })
    if (-not $tl) { $mdBad += 'executor library: no -Tests resolution statement' }
    else {
        # NamedInvocations: the executor's default @() - no CI run passes one (a local -TestExecutable option, #486).
        $ciRun = [scriptblock]::Create('param($Suite, [string[]]$Tests, [string[]]$NamedInvocations = @())' + "`n" + (($tables + $fnText + ($tl.Extent.Text -replace '\$script:', '$')) -join "`n") + "`n" + '@($TestList)')
        $ciCases = @(
            @($S, @($H), ($want -join '|')),
            @($S, @("$H.exe"), ($want -join '|')),
            @($S, @($mA), $mA),
            @($S, @($mA, $H), ((@($mA) + @($want | Where-Object { $_ -ne $mA })) -join '|')),
            @($S, @($bare[0]), $bare[0]),
            @($S, @('not_a_registered_program'), 'not_a_registered_program'),
            @('Unit', @($H), $H),
            @('Unit', @($scr), $scr))
        foreach ($c in $ciCases) { $o = @(& $ciRun $c[0] $c[1]); if ((@($o | Sort-Object) -join '|') -ne (@($c[2] -split '\|' | Sort-Object) -join '|')) { $mdBad += "Run-Tests-CI -Suite $($c[0]) -Tests $($c[1] -join ',') -> [$($o -join '|')], expected [$($c[2])]" } }
        # PR #518 review: an entry is dispatched once whichever selector supplied it, in both orders; the first mention keeps its place.
        $onceCases = [ordered]@{
            'program, then mode'            = @($S, @($H, $mA), ($want -join '|'))
            'mode, then program'            = @($S, @($mA, $H), ($want -join '|'))
            'program twice'                 = @($S, @($H, "$H.exe"), ($want -join '|'))
            'mode between two programs'     = @($S, @($H, $mA, $H), ($want -join '|'))
            'mode twice, one with .exe'     = @($S, @($mA, "$H.exe $aA"), $mA)
            'mode with other spacing'       = @($S, @($H, " $H   $aA "), ($want -join '|'))
            'script entry twice'            = @('Unit', @($scr, $scr), $scr)
            'different modes stay'          = @($S, @($mA, $mB), "$mA|$mB") }
        foreach ($k in $onceCases.Keys) { $c = $onceCases[$k]; $o = @(& $ciRun $c[0] $c[1]); if ((@($o | Sort-Object) -join '|') -ne (@($c[2] -split '\|' | Sort-Object) -join '|')) { $mdBad += "once per mode, ${k}: [$($o -join '|')], expected [$($c[2])]" } }
        $o = @(& $ciRun $S @($mA, $H)); if ($o[0] -ne $mA) { $mdBad += "the first mention does not keep its place: [$($o -join '|')]" }
        if (@(& $ciRun 'HardwareUnit' @()).Count -lt 10) { $mdBad += 'an empty -Tests no longer selects the suite list' }
    }
    }
}
tc_check 'TEST-HILPATH-025-a-program-without-arguments-runs-all-its-registered-modes-once' ($mdBad.Count -eq 0) ($mdBad -join '; ')

# 027 (#486 Increment 3, AC-01/AC-04): the -Quick, -HardwareOnly and full runs of Run-Tests.ps1 select from
#      tests/Registry.json - the informational sets Quick, StaticVerification and HardwareOnly and suites[].fullRunOrder,
#      through the shared reader - and dispatch exactly as before the migration.  The reference is
#      tests/unit/ci/fixtures/run-tests-selection-pre-migration.json (Run-Tests.ps1 at 9bf1b03, extracted once from its git
#      blob), never a list kept here.  The front end's own functions and statements are taken from its syntax tree and
#      run against the registry; suite runs, static script starts and unregistered reports are recorded, nothing is
#      executed.  Authorized difference (Q 2026-12-15): a static script that received -Configuration starts with its
#      registered arguments (none); its configuration is the run context AVB_DRIVER_BUILD (TEST-REGS-CFG-011).
#      Authorized difference (#486 Increment 4; Q 2026-12-10: "Eine leere Liste von Suite-Mitgliedschaften darf weder
#      BLOCKED(UNREGISTERED) ausloesen noch den Eintrag still aus der Auswahl entfernen", Q 2026-12-11: DebugLevel keeps
#      its -Quick position): a reference member reported unregistered that the registry now knows as an invocation
#      without a membership in the front end's runner suites starts by its exact name (NamedInvocations, the
#      -TestExecutable mechanism) after the suite runs, in set order - on the hardware path when it declares a safety
#      class, else on the hardware-independent one.  A member the registry does not know stays reported unregistered.
$sqBad = @()
$sqFns = @(foreach ($fn in 'ConvertTo-AvbEntryKey', 'Get-AvbRunnerRegistry', 'Resolve-AvbRunnerEntry', 'Get-AvbRunnerSet', 'Get-AvbRunnerSuiteOrder', 'Invoke-AvbSetRun', 'Invoke-AvbStaticVerification') {
    $d = $feAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $fn }, $true)
    if ($d) { $d.Extent.Text } else { $sqBad += "Run-Tests.ps1: function $fn missing" } })
$hoStmt = $feAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$HardwareOnly' -and $x.Extent.Text -match 'Invoke-Avb(LocalRun|SetRun)' }, $true) | Select-Object -First 1
$sqDisp = $feAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$Suite' -and
                                     @($x.Clauses | Where-Object { $_.Item1.Extent.Text -eq '$TestExecutable' }).Count -eq 1 -and $x.Extent.Text -match 'Invoke-AvbLocalRun' }, $true) | Select-Object -First 1
if (-not $orderAsg) { $sqBad += 'Run-Tests.ps1: no $suiteOrder assignment' }
if (-not $hoStmt) { $sqBad += 'Run-Tests.ps1: no -HardwareOnly run statement' }
if (-not $sqDisp) { $sqBad += 'Run-Tests.ps1: no dispatch statement' }
if ($sqBad.Count -eq 0) {
    $sqRun = [scriptblock]::Create('param([bool]$Quick, [bool]$HardwareOnly) $TestExecutable = ''''; $TestArgs = ''''; $Suite = ''''; $ResultsJson = ''''; $ReportDir = ''C:\r''' + "`n" +
        '$rec = New-Object System.Collections.ArrayList; $script:totalTests = 0; $script:passedTests = 0; $script:failedTests = 0; $script:testResults = @(); $logsDir = [System.IO.Path]::GetTempPath()' + "`n" +
        'function Invoke-AvbLocalRun { param([string]$Label, [string]$Suite, [string[]]$Entries = @(), [string]$ReportDir, [string]$ResultsDocument, [string[]]$NamedInvocations) [void]$rec.Add("RUN=$Label|$Suite|$($Entries -join ''|'')$(if ($NamedInvocations) { ''|NAMED='' + (@($NamedInvocations) -join ''|'') })") }' + "`n" +
        'function Add-AvbUnregistered([string]$Entry) { [void]$rec.Add("UNREGISTERED=$Entry") }' + "`n" +
        'function Invoke-AvbStaticScript { param([string]$Label, [string]$Path, [string[]]$Arguments = @(), [string]$LogFile) [void]$rec.Add("STATIC=$Label|$($Path.Substring($repoRoot.Length).TrimStart(''\'', ''/'').Replace(''\'', ''/''))|$($Arguments -join '' '')"); $global:LASTEXITCODE = 0 }' + "`n" +
        'function Write-Step { }; function Write-Info { }; function Write-Success { }; function Write-Failure { }' + "`n" +
        ($sqFns -join "`n") + "`n" + '$runnerRegistry = Get-AvbRunnerRegistry' + "`n" + $orderAsg.Extent.Text + "`n" + $hoStmt.Extent.Text + "`n" + $sqDisp.Extent.Text + "`n" + '@($rec)')
    # The expected dispatch, from the reference only.
    $stLine = { param($sid) $sv = $selRef.staticVerification.$sid; "STATIC=$sid|$([string]$sv.path)|" }
    if (-not (Get-Command Get-AvbTestInvocation -ErrorAction SilentlyContinue)) { . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1') }
    if (-not (Get-Variable -Name AvbTestRegistryRead -Scope Script -ErrorAction SilentlyContinue)) { $script:AvbTestRegistryRead = Read-AvbTestRegistry }
    $runnerSuites = @('HardwareUnit', 'HardwareIntegration', 'Unit', 'Integration')   # the suites Get-AvbRunnerRegistry resolves
    # the named start of a registered invocation without a runner suite (authorized difference above), or $null
    $namedLine = { param($Label, $Entry)
        $iv = Get-AvbTestInvocation -Registry $script:AvbTestRegistryRead.Registry -RunnerKey $Entry
        if ($null -eq $iv -or @($iv.Suites | Where-Object { $runnerSuites -ccontains $_ }).Count) { return $null }
        "RUN=$Label|$(if ($null -ne $iv.SafetyClass) { 'HardwareUnit' } else { 'Unit' })|$Entry|NAMED=$Entry" }
    $wQuickOf = { $un = @(foreach ($q in @($selRef.quick.programs)) { if ($null -ne $q.unresolvedEntry) { [string]$q.unresolvedEntry } })
        $nm = @(foreach ($u in $un) { & $namedLine 'quick (partial)' $u })
        @(@($selRef.quick.staticIds | ForEach-Object { & $stLine $_ }) +
          @(foreach ($u in $un) { if ($null -eq (& $namedLine 'quick (partial)' $u)) { "UNREGISTERED=$u" } }) +
          @(foreach ($s in @($selRef.suiteOrder)) { $es = @(foreach ($q in @($selRef.quick.programs)) { foreach ($e in @($q.entries)) { if ([string]$e.suite -ceq $s) { [string]$e.entry } } })
              if ($es.Count) { "RUN=quick (partial)|$s|$($es -join '|')" } }) + $nm) }
    $wQuick = @(& $wQuickOf)
    foreach ($w in @($wQuick | Where-Object { $_ -match '\|NAMED=' })) { Write-Host "  AUTHORIZED (#486 Increment 4, Q 2026-12-10/2026-12-11): -Quick starts by its exact name, no longer BLOCKED(UNREGISTERED): $w" }
    $wFull = @(@($selRef.full.staticIds | ForEach-Object { & $stLine $_ }) + @($selRef.suiteOrder | ForEach-Object { "RUN=full|$_|" }))
    $wHo = @("RUN=hardware-only|$($selRef.hardwareOnly.suite)|$(@($selRef.hardwareOnly.entries) -join '|')")
    foreach ($c in @(@('-Quick', $true, $false, $wQuick), @('full run', $false, $false, $wFull), @('-HardwareOnly -Quick', $true, $true, @($wHo + $wQuick)), @('-HardwareOnly (full run)', $false, $true, @($wHo + $wFull)))) {
        try { $got = @(& $sqRun $c[1] $c[2]) } catch { $sqBad += "$($c[0]): not evaluated: $($_.Exception.Message)"; continue }
        if (($got -join "`n") -cne (@($c[3]) -join "`n")) { $sqBad += "$($c[0]): dispatched [$($got -join ' ; ')], expected [$(@($c[3]) -join ' ; ')]" }
    }
    $auth = @(foreach ($sid in @($selRef.staticVerification.PSObject.Properties.Name)) { if ($selRef.staticVerification.$sid.passesConfiguration) { $sid } })
    if ($auth.Count) { Write-Host "  AUTHORIZED (Q 2026-12-15): $($auth -join ', ') start with their registered arguments; configuration from AVB_DRIVER_BUILD" }
    # Quick membership is the only selector of -Quick (#486 Increment 3, Q 2026-12-15): a new registered mode of a Quick
    # program, scheduled in the same suite, stays out of -Quick - a member never stands for its program's other modes -
    # until it has its own Quick membership; then it runs once, at its set position.  Probed on a copy of the registry
    # (written to TEMP, read by the shared reader, which must find it valid) with a synthetic mode added to the first
    # executable Quick member scheduled in exactly one suite; the original read is restored afterwards.
    if (-not (Get-Command Read-AvbTestRegistry -ErrorAction SilentlyContinue)) { . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1') }
    $gp = { param($o, $n) if ($null -ne $o -and $o.PSObject.Properties[$n]) { $o.$n } }
    $qpRead = $script:AvbTestRegistryRead
    $qpFile = Join-Path ([System.IO.Path]::GetTempPath()) ('hilpath027_quick_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
    try {
        $qpBase = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tests\Registry.json'), [System.Text.Encoding]::UTF8)
        foreach ($variant in 'no-quick', 'quick-member', 'quick-only') {
            $rj = $qpBase | ConvertFrom-Json
            $qm = @(foreach ($p in @($rj.programs)) { if ([string](& $gp $p 'kind') -ceq 'executable') { foreach ($v in @(& $gp $p 'invocations')) { if ($v) {
                      $qo = @(@(& $gp $v 'informationalMemberships') | Where-Object { $_ -and [string]$_.setId -ceq 'Quick' })
                      $sm = @(@(& $gp $v 'suiteMemberships') | Where-Object { $_ -and [string]$_.disposition -ceq 'scheduled' })
                      if ($qo.Count -eq 1 -and $sm.Count -eq 1) { [pscustomobject]@{ P = $p; V = $v; QOrder = [long]$qo[0].order; Suite = [string]$sm[0].suiteId } } } } } }) |
                  Sort-Object -Property QOrder | Select-Object -First 1
            if (-not $qm) { $sqBad += 'quick membership probe: no executable Quick member scheduled in exactly one suite (coverage not established)'; break }
            $newKey = (([string]$qm.V.runnerKey -split '\s+', 2)[0]) + $(if ($variant -ceq 'quick-only') { ' --zz-quick-only' } else { ' --zz-quick-probe' })
            $allInv = @(foreach ($p in @($rj.programs)) { foreach ($v in @(& $gp $p 'invocations')) { if ($v) { $v } } })
            $maxSuite = [long](@(foreach ($v in $allInv) { foreach ($m in @(& $gp $v 'suiteMemberships')) { if ($m -and [string]$m.suiteId -ceq $qm.Suite) { [long]$m.order } } }) | Measure-Object -Maximum).Maximum
            $maxQuick = [long](@(foreach ($v in $allInv) { foreach ($m in @(& $gp $v 'informationalMemberships')) { if ($m -and [string]$m.setId -ceq 'Quick') { [long]$m.order } } }) | Measure-Object -Maximum).Maximum
            $nv = ($qm.V | ConvertTo-Json -Depth 32) | ConvertFrom-Json
            $nv.id = $newKey; $nv.runnerKey = $newKey; $nv.arguments = @(($newKey -split '\s+', 2)[1])
            $nv.suiteMemberships = @([pscustomobject]@{ suiteId = $qm.Suite; disposition = 'scheduled'; order = $maxSuite + 1 })
            if ($variant -ceq 'quick-only') { $nv.suiteMemberships = @() }
            $nv.informationalMemberships = @()
            if ($variant -cne 'no-quick') { $nv.informationalMemberships = @([pscustomobject]@{ setId = 'Quick'; order = $maxQuick + 1 }) }
            $qm.P.invocations = @(@($qm.P.invocations) + $nv)
            [System.IO.File]::WriteAllText($qpFile, ($rj | ConvertTo-Json -Depth 64), (New-Object System.Text.UTF8Encoding $false))
            $pr = Read-AvbTestRegistry -Path $qpFile
            $pp = @(foreach ($k in @($pr.Problems.Keys)) { foreach ($m in @($pr.Problems[$k])) { "${k}: $m" } })
            if ($pp.Count) { $sqBad += "quick membership probe: the probe registry is invalid: $($pp -join '; ')"; break }
            $script:AvbTestRegistryRead = $pr
            $got = @(& $sqRun $true $false)
            $exp = @(& $wQuickOf); $how = 'new mode without Quick membership'
            if ($variant -ceq 'quick-member') { $how = 'new mode with its own Quick membership'; $line = "RUN=quick (partial)|$($qm.Suite)|"; $exp = @(foreach ($w in $exp) { if ($w.StartsWith($line) -and $w -notmatch '\|NAMED=') { "$w|$newKey" } else { $w } }) }
            # a registered variant selected only through Quick (no suite membership) starts by its exact name, with its
            # argument vector, after the members already named - never BLOCKED(UNREGISTERED), never dropped (Q 2026-12-10)
            if ($variant -ceq 'quick-only') { $how = 'registered variant with Quick membership and no suite'; $exp = @($exp + "RUN=quick (partial)|$(if ($null -ne $qm.V.executionPolicy.safetyClass) { 'HardwareUnit' } else { 'Unit' })|$newKey|NAMED=$newKey") }
            if (($got -join "`n") -cne ($exp -join "`n")) { $sqBad += "quick membership probe, ${how} ($newKey): dispatched [$($got -join ' ; ')], expected [$($exp -join ' ; ')]" }
            else { Write-Host "  027 quick membership probe, ${how}: $newKey ($($qm.Suite)) as expected" }
        }
    } catch { $sqBad += "quick membership probe: not evaluated: $($_.Exception.Message)" }
    finally { $script:AvbTestRegistryRead = $qpRead; if (Test-Path -LiteralPath $qpFile) { Remove-Item -LiteralPath $qpFile -Force -ErrorAction SilentlyContinue } }
}
# The real start of a static verification member (no recording stand-in): a synthetic script in TEMP started by the front
# end's own Invoke-AvbStaticVerification / Invoke-AvbStaticScript receives its registered arguments with their boundaries,
# its output stays the caller's output and is written to the log, and its exit code decides the result.
$svFns = @(foreach ($fn in 'Invoke-AvbStaticVerification', 'Invoke-AvbStaticScript') { $d = $feAst.Find({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $fn }, $true); if ($d) { $d.Extent.Text } else { $sqBad += "Run-Tests.ps1: function $fn missing" } })
if ($svFns.Count -eq 2) {
    $svRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("hilpath027_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        New-Item -ItemType Directory -Path (Join-Path $svRoot 'tests\fx') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $svRoot 'tests\fx\Test-ZZ-027-Probe.ps1') -Encoding ASCII -Value 'param([string]$Mode, [string]$Text) Write-Output "probe mode=[$Mode] text=[$Text]"; exit 3'
        $svRun = [scriptblock]::Create('param($Members) $repoRoot = ''' + $svRoot.Replace("'", "''") + '''; $logsDir = Join-Path $repoRoot ''logs''; $script:totalTests = 0; $script:passedTests = 0; $script:failedTests = 0; $script:testResults = @()' + "`n" +
            'function Write-Success { }; function Write-Failure { }' + "`n" + ($svFns -join "`n") + "`n" + '$out = @(Invoke-AvbStaticVerification -Members $Members 6>$null)' + "`n" + '[pscustomobject]@{ Out = $out; Results = @($script:testResults); Failed = $script:failedTests }')
        $sv = & $svRun @([pscustomobject]@{ Script = 'tests/fx/Test-ZZ-027-Probe.ps1'; Arguments = [string[]]@('-Mode', 'a', '-Text', 'two words') })
        $svLog = @(Get-ChildItem -LiteralPath (Join-Path $svRoot 'logs') -Filter 'TEST-ZZ-027_*.log' -ErrorAction SilentlyContinue)
        $svLine = 'probe mode=[a] text=[two words]'
        if (@($sv.Out | ForEach-Object { "$_" }) -notcontains $svLine) { $sqBad += "static start: output [$(@($sv.Out) -join ' | ')] lacks '$svLine'" }
        if ($svLog.Count -ne 1 -or ([System.IO.File]::ReadAllText($svLog[0].FullName) -notmatch [regex]::Escape($svLine))) { $sqBad += "static start: log TEST-ZZ-027_*.log missing or without the output ($($svLog.Count) file(s))" }
        if (@($sv.Results).Count -ne 1 -or [string]$sv.Results[0].Name -cne 'TEST-ZZ-027' -or [string]$sv.Results[0].Status -cne 'FAILED' -or [string]$sv.Results[0].ExitCode -cne '3' -or $sv.Failed -ne 1) {
            $sqBad += "static start: result [$(@($sv.Results | ForEach-Object { "$($_.Name) $($_.Status) $($_.ExitCode)" }) -join '; ')], expected TEST-ZZ-027 FAILED 3" }
    } catch { $sqBad += "static start: not evaluated: $($_.Exception.Message)" }
    finally { if (Test-Path -LiteralPath $svRoot) { Remove-Item -LiteralPath $svRoot -Recurse -Force -ErrorAction SilentlyContinue } }
}
tc_check 'TEST-HILPATH-027-run-tests-quick-hardware-only-and-full-runs-select-from-the-registry-as-before-the-migration' ($sqBad.Count -eq 0) ($sqBad -join '; ')

# 028 (#486 Increment 4; Q 2026-12-11: DebugLevel reachable by name and through the manual suite, absent from the
#      automatic plans; comment 7349333655): every invocation whose only suite is HardwareManualExecution, selected from
#      the registry model (no test name here) - (a) resolves by its exact name to the named start of Run-Tests.ps1
#      (Resolve-AvbRunnerEntry: no runner suite, Named = that invocation), (b) is selected by the shared executor for
#      -Suite HardwareManualExecution -Tests <its key> (the -Tests resolution of 025, against the suite's own
#      memberships), and (c) is in no suite of the full run (suites[].fullRunOrder), no derived suite and no runner suite
#      of the front end.  Coverage needs at least one executable and one script invocation; otherwise a finding.
$msBad = @()
try {
    if (-not (Get-Command Resolve-AvbRunnerEntry -ErrorAction SilentlyContinue) -or $null -eq $feReg) { $msBad += 'front-end functions of 019 not loaded' }
    elseif (-not (Get-Variable -Name ciRun -ErrorAction SilentlyContinue) -or $null -eq $ciRun) { $msBad += 'executor -Tests resolution of 025 not loaded' }
    else {
        $msReg = $script:AvbTestRegistryRead.Registry
        $msOnly = @(foreach ($p in @($msReg.programs)) { foreach ($v in @($p.invocations)) { if ($null -eq $v) { continue }
            $sids = @(@($v.suiteMemberships) | Where-Object { $_ } | ForEach-Object { [string]$_.suiteId } | Select-Object -Unique)
            if ($sids.Count -eq 1 -and $sids[0] -ceq 'HardwareManualExecution') { [pscustomobject]@{ Key = [string]$v.runnerKey; Kind = [string]$p.kind
                File = $(if ([string]$p.kind -ceq 'executable' -and $p.PSObject.Properties['artifact'] -and $null -ne $p.artifact) { [string]$p.artifact.fileName } else { $null }) } } } })
        foreach ($kd in 'executable', 'script') { if (-not @($msOnly | Where-Object { $_.Kind -ceq $kd }).Count) { $msBad += "coverage not established: no $kd invocation whose only suite is HardwareManualExecution" } }
        # (a) by exact name: a program as typed, by its .exe output (019), a script by its registry path
        foreach ($m in $msOnly) {
            $nm = if ($m.File) { $m.File } else { ($m.Key -split '\s+', 2)[0] }; $ag = if ($m.Key -match '\s') { ($m.Key -split '\s+', 2)[1] } else { '' }
            $r = Resolve-AvbRunnerEntry -Name $nm -Arguments $ag -Registry $feReg
            $rn = $r['Named']
            if ($r['Suite'] -or $null -eq $rn -or [string]$rn.RunnerKey -cne $m.Key) { $msBad += "(a) '$nm $ag' by name: suite '$($r['Suite'])', named '$(if ($rn) { $rn.RunnerKey })', expected the named start of '$($m.Key)'" }
        }
        # (b) through the manual suite
        $keys = [string[]]@($msOnly | ForEach-Object { $_.Key })
        $sel = @(& $ciRun 'HardwareManualExecution' $keys)
        if (($sel -join "`n") -cne ($keys -join "`n")) { $msBad += "(b) -Suite HardwareManualExecution -Tests <keys> selected [$(@($sel | Where-Object { $keys -cnotcontains $_ }) -join ', ')] instead of [$(@($keys | Where-Object { $sel -cnotcontains $_ }) -join ', ')]" }
        # (c) in no automatic plan
        $auto = @(@(Get-AvbTestFullRunOrder -Registry $msReg) + @($msReg.suites | Where-Object { $_.PSObject.Properties['derivedFrom'] -and $null -ne $_.derivedFrom } | ForEach-Object { [string]$_.id }) + @($feReg.Keys) | Select-Object -Unique)
        foreach ($s in $auto) {
            $ss = Get-AvbTestSuiteSelection -Registry $msReg -Suite $s
            $in = @(@(@($ss.Scheduled) + @($ss.CoverageGaps.Keys) + @($ss.AttendedOnly.Keys) + @($feReg[$s])) | Where-Object { $keys -ccontains $_ })
            if ($in.Count) { $msBad += "(c) suite $s selects manual-only invocations [$($in -join ', ')]" }
        }
        if (-not $msBad.Count) { Write-Host "  028 manual-only invocations: $($keys.Count) ($(@($msOnly | Where-Object { $_.Kind -ceq 'script' }).Count) script(s)), by name and through -Suite HardwareManualExecution; in none of [$($auto -join ', ')]" }
    }
} catch { $msBad += "not evaluated: $($_.Exception.Message)" }
tc_check 'TEST-HILPATH-028-a-manual-suite-invocation-is-reachable-by-name-and-through-its-suite-and-in-no-automatic-plan' ($msBad.Count -eq 0) ($msBad -join '; ')

# 026 STATIC (#487/#473): the cases contained in test_tas_activate.exe (tests/ioctl/tas_activate_cases.h) and its registered runner
#      entries are the same set - a mode cannot be added to only one of them.  That the program runs them is TC-MOCK-064 and
#      the hardware run, not this check.
$ccBad = @()
$caseHdr = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tests\ioctl\tas_activate_cases.h'))
$caseTable = [regex]::Match($caseHdr, '(?s)g_tas_act_cases\[\]\s*=\s*\{(.*?)\r?\n\};')
$caseArgs = @([regex]::Matches($caseTable.Groups[1].Value, '\{\s*"(--[a-z-]+)"\s*,') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
$regArgs = @(@(if ($feBad.Count -eq 0) { $feReg['HardwareIntegration'] | Where-Object { $_ -match '^test_tas_activate\s' } | ForEach-Object { ($_ -split '\s+', 2)[1] } }) | Sort-Object)
if ($caseArgs.Count -eq 0 -or ($caseArgs -join '|') -ne ($regArgs -join '|')) { $ccBad += "contained [$($caseArgs -join '|')], registered [$($regArgs -join '|')]" }
tc_check 'TEST-HILPATH-026-STATIC-contained-cases-of-test-tas-activate-equal-its-registered-entries' ($ccBad.Count -eq 0) ($ccBad -join '; ')

# --- #458 (comment 7008463710, Q 2026-11-19): earlier failures never stop later independent tests at any layer ---------
# Maintainer decision #458 comment 7010425296 (2026-11-19) narrows 7008463710 into two rules, both covered here:
#   (1) admission/promotion unchanged: a failed required Unit or Integration job prevents deploy-staging, and automated HIL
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
function Get-AvbHilContinuationViolations([string]$HilText) {
    $bad = @()
    $hil = Get-YamlJobBlock $HilText 'hil'
    if ($null -eq $hil) { return @("hil.yml: job 'hil' missing") }
    if ($hil -notmatch '(?m)^      fail-fast:\s*false\s*$') { $bad += 'hil: matrix fail-fast is not false (a failing leg cancels its sibling)' }
    $cfg = [regex]::Match($hil, '(?m)^        configuration:\s*\[([^\]\r\n]*)\]\s*$')
    $cfgs = @(if ($cfg.Success) { $cfg.Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim("'", '"') } | Where-Object { $_ } })
    foreach ($c in 'Debug', 'Release') { if ($cfgs -cnotcontains $c) { $bad += "hil: matrix configuration $c missing (found [$($cfgs -join ', ')])" } }
    if ($hil -notmatch '(?m)^      HIL_CONFIGURATION:\s*\$\{\{\s*matrix\.configuration\s*\}\}\s*$') { $bad += 'hil: HIL_CONFIGURATION is not bound to matrix.configuration' }
    # Steps are split at their '- name:' lines (a step block may end in blank lines).
    $steps = @([regex]::Split($hil, '(?m)^      - name:') | Select-Object -Skip 1)
    if (@($steps | Where-Object { $_ -match '(?m)^        id:\s*deploy\s*$' }).Count -ne 1) { $bad += "hil: no single step with id 'deploy'" }
    foreach ($suite in 'HardwareUnit', 'HardwareIntegration') {
        $def = @($steps | Where-Object { $_ -match "-Suite $suite\b" })
        if ($def.Count -ne 1) { $bad += "hil: expected one $suite step definition, found $($def.Count)"; continue }
        if ($def[0] -notmatch '(?m)^        if:\s*\$\{\{\s*!cancelled\(\)\s*&&\s*steps\.deploy\.outcome\s*==\s*''success''\s*\}\}\s*$') { $bad += "hil: the $suite step does not run after an earlier failure following a successful deployment" }
        if ($def[0] -notmatch '-Configuration \$env:HIL_CONFIGURATION\b') { $bad += "hil: the $suite step does not run the leg's own configuration" }
    }
    $exec = @($steps | Where-Object { $_ -match '-Suite Hardware(Unit|Integration)\b' }).Count * $cfgs.Count
    if ($exec -ne 4) { $bad += "hil: expected 4 hardware suite executions (2 suites x 2 configurations), found $exec" }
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
#     tests/unit/ci/test_hil_trust_boundary.ps1 (REAL-008, FX-023) are retained unchanged.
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
    @{ n = 'Integration without !cancelled()';      k = 'C'; j = 'hil';       p = "(- name: Run HardwareIntegration\r?\n\s+if: )$ifOk"; t = $null;                        e = 'HardwareIntegration step does not run after an earlier failure' }
    @{ n = 'Unit without the deployment condition'; k = 'C'; j = 'hil';       p = "(- name: Run HardwareUnit\r?\n\s+if: )$ifOk";        t = $null;                        e = 'HardwareUnit step does not run after an earlier failure' }
    @{ n = 'Integration step removed';              k = 'C'; j = 'hil';       p = '(?s)^      - name: Run HardwareIntegration\r?\n.*?(?=^      - name:)'; t = '';      e = 'expected one HardwareIntegration step definition, found 0' }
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
foreach ($c in $controls) {
    $src = if ($c.k -eq 'S') { $ciText } else { $hilText }
    $to = $c.t
    if ($null -eq $to) {
        # keep the step header, replace only its condition: Integration loses !cancelled(), Unit loses the deployment
        $to = $null; $m = [regex]::Match((Get-YamlJobBlock $src $c.j), $c.p)
        if ($m.Success) { $to = $m.Groups[1].Value + $(if ($c.n -like 'Integration*') { "`${{ steps.deploy.outcome == 'success' }}" } else { '${{ !cancelled() }}' }) }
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
$rtAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\test\Run-Tests.ps1'), [ref]$null, [ref]$null)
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
