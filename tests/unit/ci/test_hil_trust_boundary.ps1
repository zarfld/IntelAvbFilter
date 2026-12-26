# test_hil_trust_boundary.ps1
# TEST-HILTRUST-*: the physical HIL workstation (self-hosted runner) must not be reachable from untrusted
# GitHub events, and no repository-controlled code may run on it before a trusted HIL preflight.
#
# Characterization test (iteration 1, offline).  It does NOT change CI behaviour and is not listed in any
# Run-Tests-CI suite.  It runs in two layers:
#   FX-*   synthetic workflow fixtures in an isolated temp directory prove the analyzer itself (safe and
#          unsafe cases, matrix expansion, job-level conditions, local reusable-workflow references);
#   REAL-* the same analyzer applied to .github/workflows of this repository.
#
# Model (fail closed):
#   - every trigger event is evaluated in explicit contexts:
#       pull_request(_target/_review/_review_comment): a FORK PR and a SAME-REPOSITORY PR  -> Reachable;
#       issue_comment                                                                     -> Reachable;
#       workflow_run, by triggering run: push to master of zarfld/IntelAvbFilter that succeeded (Authorized,
#             informational - post-merge confirmation); same-repository PR that succeeded (AuthorizedPR,
#             informational - the mandatory pre-merge gate; only hil.yml's physical stages, behind authorize, whose PR
#             checks REAL-012 executes); fork PR (Reachable); failed upstream (UpstreamFailed); feature branch / tag
#             (UnauthorizedRef); fork repository (ForeignRepo);
#       workflow_dispatch on any ref                                    -> Dispatch (no manual HIL path);
#       any other event (push, schedule, release, ...) on master and on a feature branch  -> Automatic (a direct
#             push would bypass the CI + deploy-staging gate).
#   - every self-hosted job needs explicit read-only permissions, an environment, parallel-eligible matrix legs
#     (no global serialization), no cancelling concurrency group, no continue-on-error, and checkout without
#     persisted credentials (Governance); missing = violation.
#   - REAL-011 simulates the job graph (GitHub needs/skip semantics); REAL-012 executes hil.yml's authorization
#     script against a localhost fixture API and its acceptance script against fixture evidence, so a failed CI, a
#     skipped deploy-staging, a fork / non-OWNER / stale / closed / out-of-date PR, a foreign repository, a wrong
#     ref/SHA or stale evidence cannot pass; REAL-017 executes the pre-merge gate's verdict and status scripts, so
#     only a PASSED acceptance of both configurations for exactly the authorized PR head posts 'success'.
#   - a job leg is "self-hosted" if any runs-on label is 'self-hosted' or is not a GitHub-hosted image label,
#     or if runs-on cannot be evaluated.
#   - a job is reachable unless its job-level `if:` evaluates to false for that context; an expression the
#     evaluator cannot decide counts as reachable.  Step-level `if:` never protects the runner (the job is
#     still scheduled on it).
#   - the trusted HIL preflight is the step with `id: hil-trusted-preflight`.  Every `uses: ./...` step and
#     every `run:` step that references workspace files (scripts, build tools, relative paths) before it is
#     repository-controlled.
#   - YAML is parsed by PyYAML BaseLoader (all scalars are strings; `on:` stays 'on') via `python -I`; no
#     network, no repository execution.
#
# Limitation (documented, not testable here): for pull_request events GitHub takes the workflow file from the
# PR merge ref, so a malicious fork PR can rewrite these files.  This test enforces declared intent only; the
# fork-PR approval setting and runner restrictions must be enforced in GitHub settings.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }

Write-Host ""
Write-Host "TEST-HILTRUST: self-hosted HIL runner trust boundary (offline characterization)" -ForegroundColor Cyan

# ---------------------------------------------------------------------------------------------------------
# YAML loading (PyYAML BaseLoader through an isolated Python)
# ---------------------------------------------------------------------------------------------------------
$Python = $null
foreach ($c in 'python', 'python3', 'py') { $cmd = Get-Command $c -ErrorAction SilentlyContinue; if ($cmd) { $Python = $cmd.Source; break } }
$PyCode = 'import json,sys,yaml' + [Environment]::NewLine +
          'd=yaml.load(open(sys.argv[1],encoding="utf-8-sig"),Loader=yaml.BaseLoader)' + [Environment]::NewLine +
          'sys.stdout.write(json.dumps(d))'

function ConvertTo-Plain($o) {
    if ($null -eq $o) { return $null }
    if ($o -is [System.Management.Automation.PSCustomObject]) {
        $h = [ordered]@{}
        foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = ConvertTo-Plain $p.Value }
        return $h
    }
    if ($o -is [System.Collections.IEnumerable] -and -not ($o -is [string])) { return ,@($o | ForEach-Object { ConvertTo-Plain $_ }) }
    return $o
}

$script:PyScriptFile = $null
function Read-Yaml([string]$Path) {
    if (-not $script:PyScriptFile) {
        $script:PyScriptFile = Join-Path $script:Tmp 'yaml2json.py'
        Set-Content -LiteralPath $script:PyScriptFile -Value $PyCode -Encoding ASCII
    }
    $json = & $Python -I $script:PyScriptFile $Path
    if ($LASTEXITCODE -ne 0) { throw "YAML parse failed for $Path" }
    return ConvertTo-Plain ((($json -join "`n")) | ConvertFrom-Json)
}

# ---------------------------------------------------------------------------------------------------------
# Three-valued GitHub expression evaluator (subset).  $UNK = cannot decide.
# ---------------------------------------------------------------------------------------------------------
$script:UNK = New-Object psobject
function Test-Unk($v) { return [object]::ReferenceEquals($v, $script:UNK) }
function Test-Truthy($v) {
    if ($null -eq $v) { return $false }
    if ($v -is [bool]) { return $v }
    if ($v -is [string]) { return ($v -ne '') }
    if ($v -is [double] -or $v -is [int]) { return ($v -ne 0) }
    return $true
}

function Get-Tokens([string]$Text) {
    $rx = '\G\s*(?:(?<s>''(?:[^'']|'''')*'')|(?<op>==|!=|&&|\|\||<=|>=|[!()<>,\[\]])|(?<n>-?\d+(?:\.\d+)?)|(?<id>[A-Za-z_][A-Za-z0-9_\-]*(?:\.[A-Za-z_*][A-Za-z0-9_\-]*)*))'
    $toks = New-Object System.Collections.Generic.List[object]
    $pos = 0
    while ($pos -lt $Text.Length) {
        if ($Text.Substring($pos).Trim() -eq '') { break }
        $m = [regex]::Match($Text.Substring($pos), $rx)
        if (-not $m.Success -or $m.Length -eq 0) { return $null }
        if ($m.Groups['s'].Success)  { $toks.Add(@{ T = 'str'; V = $m.Groups['s'].Value.Substring(1, $m.Groups['s'].Value.Length - 2).Replace("''", "'") }) }
        elseif ($m.Groups['op'].Success) { $toks.Add(@{ T = 'op'; V = $m.Groups['op'].Value }) }
        elseif ($m.Groups['n'].Success)  { $toks.Add(@{ T = 'num'; V = [double]$m.Groups['n'].Value }) }
        else { $toks.Add(@{ T = 'id'; V = $m.Groups['id'].Value }) }
        $pos += $m.Length
    }
    return ,$toks
}

function Resolve-Id([string]$Id, $Ctx) {
    switch -Regex ($Id) {
        '^(true)$'  { return $true }
        '^(false)$' { return $false }
        '^(null)$'  { return $null }
    }
    if ($Id.StartsWith('matrix.')) {
        if (Test-Unk $Ctx.Leg) { return $script:UNK }
        $k = $Id.Substring(7)
        if ($Ctx.Leg.Contains($k)) { return $Ctx.Leg[$k] }
        return $null
    }
    if ($Ctx.Vars.Contains($Id)) { return $Ctx.Vars[$Id] }
    return $script:UNK
}

function Invoke-Func([string]$Name, [object[]]$A) {
    switch ($Name.ToLowerInvariant()) {
        # Job-graph simulation (REAL-011) supplies the needs outcome; elsewhere: the run is not failing.
        'success'   { if ($null -ne $script:ex_ctx -and $script:ex_ctx.Vars.Contains('__success')) { return $script:ex_ctx.Vars['__success'] }; return $true }
        'always'    { return $true }
        'failure'   { if ($null -ne $script:ex_ctx -and $script:ex_ctx.Vars.Contains('__failure')) { return $script:ex_ctx.Vars['__failure'] }; return $false }
        'cancelled' { return $false }
        { $_ -in 'startswith', 'endswith', 'contains' } {
            if ($A.Count -ne 2 -or (Test-Unk $A[0]) -or (Test-Unk $A[1])) { return $script:UNK }
            if ($_ -eq 'contains' -and $A[0] -is [System.Collections.IList] -and -not ($A[0] -is [string])) {
                return [bool](@($A[0] | Where-Object { "$_" -ieq "$($A[1])" }).Count)
            }
            $s = "$($A[0])"; $t = "$($A[1])"
            if ($_ -eq 'startswith') { return $s.StartsWith($t, [System.StringComparison]::OrdinalIgnoreCase) }
            if ($_ -eq 'endswith')   { return $s.EndsWith($t, [System.StringComparison]::OrdinalIgnoreCase) }
            return ($s.IndexOf($t, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
        }
        default { return $script:UNK }
    }
}

function Invoke-Expr([string]$Text, $Ctx) {
    $t = $Text.Trim()
    if ($t -match '^\$\{\{(.*)\}\}$') { $t = $Matches[1] }
    $toks = Get-Tokens $t
    if ($null -eq $toks -or $toks.Count -eq 0) { return $script:UNK }
    $script:ex_t = $toks; $script:ex_i = 0; $script:ex_ctx = $Ctx; $script:ex_bad = $false
    $v = Read-Or
    if ($script:ex_bad -or $script:ex_i -ne $toks.Count) { return $script:UNK }
    return $v
}
function Peek([string]$op) { return ($script:ex_i -lt $script:ex_t.Count -and $script:ex_t[$script:ex_i].T -eq 'op' -and $script:ex_t[$script:ex_i].V -eq $op) }
function Read-Or {
    $l = Read-And
    while (Peek '||') { $script:ex_i++; $r = Read-And
        if (Test-Unk $l) { $l = $script:UNK } elseif (Test-Truthy $l) { } else { $l = $r } }
    return $l
}
function Read-And {
    $l = Read-Cmp
    while (Peek '&&') { $script:ex_i++; $r = Read-Cmp
        if (Test-Unk $l) { if ((-not (Test-Unk $r)) -and -not (Test-Truthy $r)) { $l = $r } else { $l = $script:UNK } }
        elseif (-not (Test-Truthy $l)) { } else { $l = $r } }
    return $l
}
function Read-Cmp {
    $l = Read-Unary
    foreach ($op in '==', '!=') {
        if (Peek $op) {
            $script:ex_i++; $r = Read-Unary
            if ((Test-Unk $l) -or (Test-Unk $r)) { return $script:UNK }
            $eq = ("$l" -ieq "$r")
            if ($op -eq '==') { return $eq } else { return (-not $eq) }
        }
    }
    foreach ($op in '<', '>', '<=', '>=') { if (Peek $op) { $script:ex_i++; [void](Read-Unary); return $script:UNK } }
    return $l
}
function Read-Unary {
    if (Peek '!') { $script:ex_i++; $v = Read-Unary; if (Test-Unk $v) { return $script:UNK }; return (-not (Test-Truthy $v)) }
    return (Read-Primary)
}
function Read-Primary {
    if ($script:ex_i -ge $script:ex_t.Count) { $script:ex_bad = $true; return $script:UNK }
    $tk = $script:ex_t[$script:ex_i]
    if ($tk.T -eq 'op' -and $tk.V -eq '(') {
        $script:ex_i++; $v = Read-Or
        if (Peek ')') { $script:ex_i++ } else { $script:ex_bad = $true }
        return $v
    }
    $script:ex_i++
    if ($tk.T -eq 'str' -or $tk.T -eq 'num') { return $tk.V }
    if ($tk.T -eq 'id') {
        if (Peek '(') {
            $script:ex_i++; $args2 = @()
            if (-not (Peek ')')) { $args2 += ,(Read-Or); while (Peek ',') { $script:ex_i++; $args2 += ,(Read-Or) } }
            if (Peek ')') { $script:ex_i++ } else { $script:ex_bad = $true }
            return (Invoke-Func $tk.V $args2)
        }
        if (Peek '[') { $script:ex_bad = $true; return $script:UNK }
        return (Resolve-Id $tk.V $script:ex_ctx)
    }
    $script:ex_bad = $true; return $script:UNK
}

# Interpolated string value ('${{ x }}' or 'a-${{ x }}' or literal)
function Resolve-Value($Val, $Ctx) {
    if ($null -eq $Val) { return $null }
    if ($Val -is [string]) {
        if ($Val -match '^\s*\$\{\{.*\}\}\s*$' -and ([regex]::Matches($Val, '\$\{\{')).Count -eq 1) { return (Invoke-Expr $Val $Ctx) }
        if ($Val -notmatch '\$\{\{') { return $Val }
        $out = $Val; $unk = $false
        foreach ($m in [regex]::Matches($Val, '\$\{\{(.*?)\}\}')) {
            $r = Invoke-Expr $m.Groups[1].Value $Ctx
            if (Test-Unk $r) { $unk = $true; break }
            $out = $out.Replace($m.Value, "$r")
        }
        if ($unk) { return $script:UNK }
        return $out
    }
    if ($Val -is [System.Collections.IList]) {
        $items = @()
        foreach ($x in $Val) { $r = Resolve-Value $x $Ctx; if (Test-Unk $r) { return $script:UNK }; $items += ,$r }
        return ,$items
    }
    return $Val
}

# ---------------------------------------------------------------------------------------------------------
# Matrix expansion (GitHub semantics: product of base keys, exclude, then include)
# ---------------------------------------------------------------------------------------------------------
function Expand-Matrix($Matrix) {
    if ($null -eq $Matrix) { return ,@([ordered]@{}) }
    if ($Matrix -is [string]) { return ,@($script:UNK) }
    $base = @($Matrix.Keys | Where-Object { $_ -ne 'include' -and $_ -ne 'exclude' })
    $legs = @([ordered]@{})
    foreach ($k in $base) {
        $vals = $Matrix[$k]
        if ($vals -is [string]) { if ($vals -match '\$\{\{') { return ,@($script:UNK) }; $vals = @($vals) }
        $next = @()
        foreach ($leg in $legs) { foreach ($v in @($vals)) { $n = [ordered]@{}; foreach ($kk in $leg.Keys) { $n[$kk] = $leg[$kk] }; $n[$k] = $v; $next += ,$n } }
        $legs = $next
    }
    if ($base.Count -eq 0) { $legs = @() }
    if ($Matrix.Contains('exclude')) {
        foreach ($ex in @($Matrix['exclude'])) {
            $legs = @($legs | Where-Object { $l = $_; @($ex.Keys | Where-Object { "$($l[$_])" -ne "$($ex[$_])" }).Count -gt 0 })
        }
    }
    $origCount = $legs.Count
    if ($Matrix.Contains('include')) {
        foreach ($inc in @($Matrix['include'])) {
            if ($inc -is [string]) { return ,@($script:UNK) }
            $merged = $false
            for ($i = 0; $i -lt $origCount; $i++) {
                $conflict = @($inc.Keys | Where-Object { ($base -contains $_) -and ("$($legs[$i][$_])" -ne "$($inc[$_])") }).Count -gt 0
                if (-not $conflict) { foreach ($k in $inc.Keys) { $legs[$i][$k] = $inc[$k] }; $merged = $true }
            }
            if (-not $merged) { $n = [ordered]@{}; foreach ($k in $inc.Keys) { $n[$k] = $inc[$k] }; $legs += ,$n }
        }
    }
    if ($legs.Count -eq 0) { $legs = @([ordered]@{}) }
    return ,$legs
}

# ---------------------------------------------------------------------------------------------------------
# Workflow analysis
# ---------------------------------------------------------------------------------------------------------
$PullRequestEvents = @('pull_request', 'pull_request_target', 'pull_request_review', 'pull_request_review_comment')
$UntrustedEvents = $PullRequestEvents + @('issue_comment', 'workflow_run')
$OwnRepo = 'zarfld/IntelAvbFilter'
$AuthorizedRef = 'refs/heads/master'
$HostedLabelRx = '^(ubuntu|windows|macos)-[A-Za-z0-9.\-]+$'
# Repository-controlled: relative/workspace script paths, repository directories, or build tools run on the tree.
$RepoCodeRx = '(^|[\s''"(&;|])\.{1,2}[\\/]|(^|[\s''"(&;|])(tools|tests|scripts|src|build)[\\/]|\b(msbuild|nmake|cmake|make|cl|devenv|vstest\.console)(\.exe)?\s'

function Get-Events($Wf) {
    $on = $Wf['on']
    if ($null -eq $on) { return @() }
    if ($on -is [string]) { return @($on) }
    if ($on -is [System.Collections.IList]) { return @($on) }
    return @($on.Keys)
}

# Context variants: 'fork' / 'same-repo' (pull requests), or a trusted-looking context with explicit repo + ref.
function New-Ctx([string]$EventName, $Leg, [string]$Variant = 'fork', [string]$Ref = '', [string]$Repository = '') {
    $v = @{
        'github.event_name' = $EventName; 'github.repository' = $OwnRepo; 'github.repository_owner' = 'zarfld'
        'github.actor' = 'untrusted-fork'; 'github.triggering_actor' = 'untrusted-fork'
        'github.event.pull_request.head.repo.full_name' = 'untrusted-fork/IntelAvbFilter'
        'github.event.pull_request.head.repo.fork' = 'true'; 'github.ref' = 'refs/pull/1/merge'
        'github.head_ref' = 'untrusted-branch'; 'github.base_ref' = 'master'
        'runner.os' = 'Windows'
    }
    if ($Variant -eq 'same-repo') {
        $v['github.event.pull_request.head.repo.full_name'] = $OwnRepo; $v['github.event.pull_request.head.repo.fork'] = 'false'
        $v['github.actor'] = 'collaborator'; $v['github.triggering_actor'] = 'collaborator'
    }
    if ($Variant -eq 'trusted') {
        foreach ($k in 'github.event.pull_request.head.repo.full_name', 'github.event.pull_request.head.repo.fork', 'github.head_ref', 'github.base_ref') { $v.Remove($k) }
        $v['github.actor'] = 'zarfld'; $v['github.triggering_actor'] = 'zarfld'
    }
    if ($Ref) { $v['github.ref'] = $Ref }
    if ($Repository) { $v['github.repository'] = $Repository; $v['github.repository_owner'] = ($Repository -split '/')[0] }
    return @{ Vars = $v; Leg = $Leg }
}

# workflow_run context: this repository runs the workflow on its default branch; the TRIGGERING run is described by
# github.event.workflow_run.* (event, head_branch, conclusion, head_repository).  needs.* outputs stay undecidable.
function New-WrCtx($Leg, [string]$UpEvent, [string]$UpBranch, [string]$UpConclusion, [string]$HeadRepo = $OwnRepo, [string]$Repository = $OwnRepo) {
    $x = New-Ctx 'workflow_run' $Leg 'trusted' $AuthorizedRef $Repository
    $x.Vars['github.event.workflow_run.event'] = $UpEvent
    $x.Vars['github.event.workflow_run.head_branch'] = $UpBranch
    $x.Vars['github.event.workflow_run.conclusion'] = $UpConclusion
    $x.Vars['github.event.workflow_run.head_repository.full_name'] = $HeadRepo
    $x.Vars['github.event.workflow_run.repository.full_name'] = $Repository
    return $x
}

# Contexts to evaluate per trigger event; Kind = finding kind if the self-hosted job is reachable in it.
function Get-EventContexts([string]$EventName, $Leg) {
    $c = @()
    $fork = 'untrusted-fork/IntelAvbFilter'
    if ($PullRequestEvents -contains $EventName) {
        $c += @{ Kind = 'Reachable'; Label = 'fork-pr';      Ctx = (New-Ctx $EventName $Leg 'fork') }
        $c += @{ Kind = 'Reachable'; Label = 'same-repo-pr'; Ctx = (New-Ctx $EventName $Leg 'same-repo') }
    } elseif ($EventName -eq 'workflow_run') {
        # The two HIL paths: the upstream CI completed successfully (a) for a push to master of this repository
        # (post-merge confirmation) or (b) for a same-repository pull request (mandatory pre-merge gate; owner
        # requirement 2026-10-30).  The deploy-staging, PR (open, base master, head == CI head, OWNER author, up to date)
        # and staged-package checks live in the authorize job and are exercised by REAL-012.
        $c += @{ Kind = 'Authorized';      Label = 'upstream-master-push-success'; Ctx = (New-WrCtx $Leg 'push' 'master' 'success') }
        $c += @{ Kind = 'Reachable';       Label = 'upstream-fork-pr';             Ctx = (New-WrCtx $Leg 'pull_request' 'master' 'success' $fork) }
        $c += @{ Kind = 'Reachable';       Label = 'upstream-fork-pr-feature';     Ctx = (New-WrCtx $Leg 'pull_request' 'feature/x' 'success' $fork) }
        $c += @{ Kind = 'AuthorizedPR';    Label = 'upstream-same-repo-pr';        Ctx = (New-WrCtx $Leg 'pull_request' 'feature/x' 'success') }
        # A same-repository PR FROM master (e.g. master -> develop) has head_branch 'master' and this head repository;
        # only authorize (base must be master) separates it from (a).
        $c += @{ Kind = 'AuthorizedPR';    Label = 'upstream-same-repo-pr-from-master'; Ctx = (New-WrCtx $Leg 'pull_request' 'master' 'success') }
        $c += @{ Kind = 'UpstreamFailed';  Label = 'upstream-master-push-failure'; Ctx = (New-WrCtx $Leg 'push' 'master' 'failure') }
        $c += @{ Kind = 'UpstreamFailed';  Label = 'upstream-same-repo-pr-failure'; Ctx = (New-WrCtx $Leg 'pull_request' 'feature/x' 'failure') }
        $c += @{ Kind = 'UnauthorizedRef'; Label = 'upstream-feature-push';        Ctx = (New-WrCtx $Leg 'push' 'feature/x' 'success') }
        $c += @{ Kind = 'UnauthorizedRef'; Label = 'upstream-tag-push';            Ctx = (New-WrCtx $Leg 'push' 'v1.0.0' 'success') }
        $c += @{ Kind = 'ForeignRepo';     Label = 'fork-repository';              Ctx = (New-WrCtx $Leg 'push' 'master' 'success' $fork $fork) }
    } elseif ($UntrustedEvents -contains $EventName) {
        $c += @{ Kind = 'Reachable'; Label = 'untrusted';    Ctx = (New-Ctx $EventName $Leg 'fork') }
    } elseif ($EventName -eq 'workflow_dispatch') {
        # No manual HIL path: a dispatch must never reach the physical runner, on any ref.
        $c += @{ Kind = 'Dispatch'; Label = 'master';          Ctx = (New-Ctx $EventName $Leg 'trusted' $AuthorizedRef) }
        $c += @{ Kind = 'Dispatch'; Label = 'feature-branch';  Ctx = (New-Ctx $EventName $Leg 'trusted' 'refs/heads/feature/x') }
        $c += @{ Kind = 'Dispatch'; Label = 'tag';             Ctx = (New-Ctx $EventName $Leg 'trusted' 'refs/tags/v1.0.0') }
        $c += @{ Kind = 'Dispatch'; Label = 'fork-repository'; Ctx = (New-Ctx $EventName $Leg 'trusted' $AuthorizedRef 'untrusted-fork/IntelAvbFilter') }
    } else {
        # schedule, release, repository_dispatch, merge_group, ...: never a trusted-revision decision
        $c += @{ Kind = 'Automatic'; Label = 'master';         Ctx = (New-Ctx $EventName $Leg 'trusted' $AuthorizedRef) }
        $c += @{ Kind = 'Automatic'; Label = 'feature-branch'; Ctx = (New-Ctx $EventName $Leg 'trusted' 'refs/heads/feature/x') }
    }
    return ,$c
}

# Governance of a self-hosted job: explicit read-only token, an environment (deployment-branch policy),
# independent parallel-eligible legs, failures never masked, no persisted git credentials.
# A job-level concurrency group can CANCEL pending matrix legs; any concurrency group must not cancel.
# Cross-host matrix parallelism is required by #441; same-host exclusivity is enforced in HilLock.ps1.
function Get-GovernanceIssues($Wf, $Job) {
    $issues = @()
    $perm = if ($Job.Contains('permissions')) { $Job['permissions'] } elseif ($Wf.Contains('permissions')) { $Wf['permissions'] } else { $null }
    if ($null -eq $perm) { $issues += 'no explicit token permissions (repository default applies)' }
    elseif (-not ($perm -is [System.Collections.IDictionary])) { $issues += "permissions '$perm' is not an explicit least-privilege map" }
    else { foreach ($k in $perm.Keys) { if (@('read', 'none') -notcontains "$($perm[$k])") { $issues += "permission ${k}: $($perm[$k])" } } }
    if (-not $Job.Contains('environment')) { $issues += 'no environment (no deployment-branch policy)' }
    $conc = if ($Job.Contains('concurrency')) { $Job['concurrency'] } elseif ($Wf.Contains('concurrency')) { $Wf['concurrency'] } else { $null }
    if ($null -ne $conc -and -not ($conc -is [System.Collections.IDictionary] -and "$($conc['cancel-in-progress'])" -eq 'false')) { $issues += "concurrency cancel-in-progress is not 'false' (must never cancel a HIL job)" }
    $strat = if ($Job.Contains('strategy') -and $Job['strategy'] -is [System.Collections.IDictionary]) { $Job['strategy'] } else { $null }
    $legCount = 1
    if ($null -ne $strat -and $strat.Contains('matrix')) { $mLegs = Expand-Matrix $strat['matrix']; $legCount = @($mLegs).Count }   # Expand-Matrix returns ,$legs
    if ($legCount -gt 1 -and $null -ne $strat -and $strat.Contains('max-parallel') -and
        "$($strat['max-parallel'])" -notmatch '^[2-9][0-9]*$') {
        $issues += "matrix legs globally serialized or concurrency limit unverifiable ($legCount legs; strategy.max-parallel must permit at least 2)"
    }
    if ($Job.Contains('continue-on-error') -and "$($Job['continue-on-error'])" -ne 'false') { $issues += "job continue-on-error '$($Job['continue-on-error'])' masks HIL failures" }
    if ($Job.Contains('steps')) {
        foreach ($s in @($Job['steps'])) {
            if ($s -is [System.Collections.IDictionary] -and $s.Contains('continue-on-error') -and "$($s['continue-on-error'])" -ne 'false') { $issues += "step continue-on-error masks a HIL failure ($(if ($s.Contains('name')) { $s['name'] } elseif ($s.Contains('uses')) { $s['uses'] } else { "$($s['run'])".Trim() }))" }
            if ($s -is [System.Collections.IDictionary] -and $s.Contains('uses') -and "$($s['uses'])" -match '^actions/checkout@') {
                $w = if ($s.Contains('with')) { $s['with'] } else { $null }
                if (-not ($w -is [System.Collections.IDictionary] -and "$($w['persist-credentials'])" -eq 'false')) { $issues += "checkout persists git credentials ($($s['uses']))" }
            }
        }
    }
    return ,$issues
}

function Get-LegLabels($Job, $Ctx) {
    if (-not $Job.Contains('runs-on')) { return $script:UNK }
    $ro = $Job['runs-on']
    if ($ro -is [System.Collections.IDictionary]) {
        if ($ro.Contains('group')) { return ,@('runner-group:' + "$($ro['group'])") }
        if ($ro.Contains('labels')) { $ro = $ro['labels'] } else { return $script:UNK }
    }
    $r = Resolve-Value $ro $Ctx
    if (Test-Unk $r) { return $script:UNK }
    $labels = @(@($r) | Where-Object { $null -ne $_ -and "$_" -ne '' } | ForEach-Object { "$_" })
    if ($labels.Count -eq 0) { return $script:UNK }
    return ,$labels
}
function Test-SelfHostedLabels($Labels) {
    if (Test-Unk $Labels) { return $true }
    foreach ($l in $Labels) { if ($l -ieq 'self-hosted' -or $l -notmatch $HostedLabelRx) { return $true } }
    return $false
}

function Get-StepOrderFinding($Steps, $Ctx) {
    # Steps whose step-level `if:` is false on this leg never run there; undecidable counts as running.
    $steps = @(@($Steps) | Where-Object {
        if (-not ($_ -is [System.Collections.IDictionary]) -or -not $_.Contains('if')) { return $true }
        $g = Invoke-Expr "$($_['if'])" $Ctx
        return ((Test-Unk $g) -or (Test-Truthy $g)) })
    $pre = -1
    for ($i = 0; $i -lt $steps.Count; $i++) { if ($steps[$i] -is [System.Collections.IDictionary] -and $steps[$i].Contains('id') -and $steps[$i]['id'] -eq 'hil-trusted-preflight') { $pre = $i; break } }
    $limit = if ($pre -ge 0) { $pre } else { $steps.Count }
    $repo = @()
    for ($i = 0; $i -lt $limit; $i++) {
        $s = $steps[$i]
        $nm = if ($s.Contains('name')) { $s['name'] } elseif ($s.Contains('uses')) { $s['uses'] } else { "step[$i]" }
        if ($s.Contains('uses') -and "$($s['uses'])" -match '^\./') { $repo += "$nm (local action)"; continue }
        if ($s.Contains('run') -and [regex]::IsMatch("$($s['run'])", $RepoCodeRx)) { $repo += "$nm" }
    }
    return @{ HasPreflight = ($pre -ge 0); RepoBefore = $repo }
}

# Returns findings.  Kind: Reachable (untrusted/PR event or PR-triggered upstream) | Automatic (push/schedule/...) |
# UpstreamFailed | UnauthorizedRef (non-master upstream) | ForeignRepo | Dispatch (manual dispatch) | Order |
# Governance | External | Authorized (informational: workflow_run after a successful master push; not a violation).
function Get-WorkflowFindings([string]$Root, [string]$Rel, [string[]]$InheritedEvents = $null, [string]$Via = '', $CallerJob = $null) {
    $wf = Read-Yaml (Join-Path $Root $Rel)
    $events = if ($InheritedEvents) { $InheritedEvents } else { @(Get-Events $wf) }
    $findings = @()
    if (-not $wf.Contains('jobs')) { return $findings }
    foreach ($jobId in $wf['jobs'].Keys) {
        $job = $wf['jobs'][$jobId]
        $jobName = if ($Via) { "$Via -> $Rel/$jobId" } else { "$Rel/$jobId" }
        if ($job.Contains('uses')) {
            $u = "$($job['uses'])"
            foreach ($ev in $events) {
                $anyCtx = @(Get-EventContexts $ev ([ordered]@{}) | Where-Object {
                    if (-not $job.Contains('if')) { return $true }
                    $g = Invoke-Expr "$($job['if'])" $_.Ctx; return ((Test-Unk $g) -or (Test-Truthy $g)) })
                if ($anyCtx.Count -eq 0) { continue }
                if ($u -match '^\./(.+)$') {
                    $findings += @(Get-WorkflowFindings $Root ($Matches[1]) @($ev) $jobName $job)
                } elseif ($ev -ne 'workflow_dispatch') {
                    $findings += [pscustomobject]@{ Kind = 'External'; Job = $jobName; Leg = ''; Event = $ev; Detail = "external reusable workflow $u cannot be verified" }
                }
            }
            continue
        }
        $legs = Expand-Matrix $(if ($job.Contains('strategy') -and $job['strategy'] -is [System.Collections.IDictionary] -and $job['strategy'].Contains('matrix')) { $job['strategy']['matrix'] } else { $null })
        $jobSelfHosted = $false
        foreach ($leg in $legs) {
            $legDesc = if (Test-Unk $leg) { '<unevaluable matrix>' } else { (@($leg.Keys | ForEach-Object { "$_=$($leg[$_])" }) -join ',') }
            $selfHostedAny = $false
            foreach ($ev in $events) {
                $byKind = [ordered]@{}
                $lbl = ''
                foreach ($c in (Get-EventContexts $ev $leg)) {
                    $labels = Get-LegLabels $job $c.Ctx
                    if (-not (Test-SelfHostedLabels $labels)) { continue }
                    $selfHostedAny = $true
                    $lbl = if (Test-Unk $labels) { '<unevaluable runs-on>' } else { ($labels -join ',') }
                    $reach = $true
                    foreach ($g0 in @($CallerJob, $job)) {
                        if ($null -ne $g0 -and $g0.Contains('if')) { $g = Invoke-Expr "$($g0['if'])" $c.Ctx; if (-not ((Test-Unk $g) -or (Test-Truthy $g))) { $reach = $false } }
                    }
                    $kind = $c.Kind
                    if ($reach -and $kind -eq 'AuthorizedPR') {
                        # A same-repository PR is authorized only BEHIND authorize: with authorize denying
                        # (authorized == '') the job must provably not run; otherwise the PR reaches the runner directly.
                        $deny = @{ Vars = @{}; Leg = $c.Ctx.Leg }; foreach ($k in $c.Ctx.Vars.Keys) { $deny.Vars[$k] = $c.Ctx.Vars[$k] }
                        $deny.Vars['needs.authorize.outputs.authorized'] = ''
                        foreach ($g0 in @($CallerJob, $job)) {
                            if ($null -ne $g0 -and $g0.Contains('if')) { $g = Invoke-Expr "$($g0['if'])" $deny; if (-not ((Test-Unk $g) -or (Test-Truthy $g))) { $kind = $null } }
                        }
                        $kind = if ($null -eq $kind) { 'AuthorizedPR' } else { 'Reachable' }
                    }
                    if ($reach) { if (-not $byKind.Contains($kind)) { $byKind[$kind] = @() }; $byKind[$kind] += $c.Label }
                }
                foreach ($k in $byKind.Keys) {
                    $findings += [pscustomobject]@{ Kind = $k; Job = $jobName; Leg = $legDesc; Event = ("{0}[{1}]" -f $ev, ($byKind[$k] -join ',')); Detail = "runs-on [$lbl]" }
                }
            }
            if ($selfHostedAny) { $jobSelfHosted = $true }
            if ($selfHostedAny -and $job.Contains('steps')) {
                $o = Get-StepOrderFinding $job['steps'] (New-Ctx 'push' $leg)
                if ((-not $o.HasPreflight) -or $o.RepoBefore.Count -gt 0) {
                    $pf = if ($o.HasPreflight) { 'before hil-trusted-preflight' } else { 'no hil-trusted-preflight step; all repo steps unguarded' }
                    $findings += [pscustomobject]@{ Kind = 'Order'; Job = $jobName; Leg = $legDesc; Event = '*'; Detail = ("{0}: {1}" -f $pf, ($o.RepoBefore -join ' | ')) }
                }
            }
        }
        if ($jobSelfHosted) {
            $gi = Get-GovernanceIssues $wf $job
            if ($gi.Count -gt 0) { $findings += [pscustomobject]@{ Kind = 'Governance'; Job = $jobName; Leg = ''; Event = '*'; Detail = ($gi -join ' | ') } }
        }
    }
    return $findings
}

function Show-Findings($F) { return (@(@($F) | Where-Object { $null -ne $_ } | ForEach-Object { "[{0}] {1} {{{2}}} @{3}: {4}" -f $_.Kind, $_.Job, $_.Leg, $_.Event, $_.Detail }) -join ' || ') }

# ---------------------------------------------------------------------------------------------------------
# Preconditions
# ---------------------------------------------------------------------------------------------------------
$script:Tmp = Join-Path $env:TEMP ("hiltrust_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $script:Tmp -Force | Out-Null
# The fixture directory is removed however the run ends (exception, exit, Ctrl+C) - not only after the last check.
try {
$pyOk = $false; $pyWhy = 'no python on PATH'
# The probe's stderr (ModuleNotFoundError) must not terminate the script under 'Stop' (PS 5.1 wraps native stderr in an
# ErrorRecord): the missing parser is reported as the named failing case below, never as an unlabelled crash.
if ($Python) {
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $null = & $Python -I -c 'import yaml' 2>&1; $pyOk = ($LASTEXITCODE -eq 0) } finally { $ErrorActionPreference = $eap }
    $pyWhy = "'$Python' cannot import yaml (PyYAML not installed for this interpreter)"
}
if (-not $pyOk) {
    tc_fail 'TEST-HILTRUST-000-yaml-parser-available' "python with PyYAML is required (no silent pass): $pyWhy"
    Remove-Item $script:Tmp -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
    exit 1
}
tc_pass 'TEST-HILTRUST-000-yaml-parser-available'

# ---------------------------------------------------------------------------------------------------------
# FX: synthetic fixtures (prove the analyzer)
# ---------------------------------------------------------------------------------------------------------
$Fx = Join-Path $script:Tmp 'fx'
$FxWf = Join-Path $Fx '.github\workflows'
New-Item -ItemType Directory -Path $FxWf -Force | Out-Null
function New-Fx([string]$Name, [string]$Yaml) { Set-Content -LiteralPath (Join-Path $FxWf $Name) -Value $Yaml -Encoding UTF8; return ".github/workflows/$Name" }

$preflightStep = @"
      - id: hil-trusted-preflight
        run: C:\hil-trusted\Invoke-HilPreflight.ps1
"@

$wrGuard = "github.repository == 'zarfld/IntelAvbFilter' && github.event_name == 'workflow_run' && github.event.workflow_run.event == 'push' && github.event.workflow_run.head_branch == 'master' && github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.head_repository.full_name == 'zarfld/IntelAvbFilter'"
$fx01 = New-Fx 'fx01_safe.yml' @"
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
permissions:
  contents: read
jobs:
  hil:
    if: $wrGuard && needs.authorize.outputs.authorized == 'true'
    runs-on: [self-hosted, Windows, i226]
    environment: hil
    steps:
$preflightStep
      - uses: actions/checkout@v5
        with:
          persist-credentials: false
      - run: .\tools\build\Build-Tests.ps1
"@
$fx20 = New-Fx 'fx20_matrix_unserialized_masked.yml' @"
on: [push]
permissions:
  contents: read
concurrency:
  group: hil
  cancel-in-progress: false
jobs:
  hil:
    if: github.repository == 'zarfld/IntelAvbFilter' && github.event_name == 'push' && github.ref == 'refs/heads/master'
    runs-on: [self-hosted, Windows, i226]
    environment: hil
    continue-on-error: true
    strategy:
      max-parallel: 1
      matrix:
        config: [Debug, Release]
    steps:
$preflightStep
      - uses: actions/checkout@v5
        with:
          persist-credentials: false
      - run: .\tools\test\Run-Tests-CI.ps1
        continue-on-error: true
"@
$fx22 = New-Fx 'fx22_workflow_run_branch_guard_without_event_guard.yml' @"
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
jobs:
  hil:
    if: github.repository == 'zarfld/IntelAvbFilter' && github.event.workflow_run.head_branch == 'master' && github.event.workflow_run.conclusion == 'success'
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx23 = New-Fx 'fx23_workflow_run_without_conclusion_guard.yml' @"
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
jobs:
  hil:
    if: github.repository == 'zarfld/IntelAvbFilter' && github.event.workflow_run.event == 'push' && github.event.workflow_run.head_branch == 'master' && github.event.workflow_run.head_repository.full_name == 'zarfld/IntelAvbFilter'
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$wrGuardPr = "github.repository == 'zarfld/IntelAvbFilter' && github.event_name == 'workflow_run' && github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.head_repository.full_name == 'zarfld/IntelAvbFilter' && ((github.event.workflow_run.event == 'push' && github.event.workflow_run.head_branch == 'master') || github.event.workflow_run.event == 'pull_request')"
$fx24 = New-Fx 'fx24_workflow_run_same_repo_pr_behind_authorize.yml' @"
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
permissions:
  contents: read
jobs:
  hil:
    if: $wrGuardPr && needs.authorize.outputs.authorized == 'true'
    runs-on: [self-hosted, Windows, i226]
    environment: hil
    steps:
$preflightStep
"@
$fx25 = New-Fx 'fx25_workflow_run_pr_without_head_repository_guard.yml' @"
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
permissions:
  contents: read
jobs:
  hil:
    if: github.repository == 'zarfld/IntelAvbFilter' && github.event_name == 'workflow_run' && github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.event == 'pull_request' && needs.authorize.outputs.authorized == 'true'
    runs-on: [self-hosted, Windows, i226]
    environment: hil
    steps:
$preflightStep
"@
$fx26 = New-Fx 'fx26_workflow_run_same_repo_pr_not_behind_authorize.yml' @"
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
permissions:
  contents: read
jobs:
  hil:
    if: $wrGuardPr || needs.authorize.outputs.authorized == 'true'
    runs-on: [self-hosted, Windows, i226]
    environment: hil
    steps:
$preflightStep
"@
$fx21 = New-Fx 'fx21_matrix_parallel_eligible.yml' @"
on:
  workflow_run:
    workflows: [CI]
    types: [completed]
jobs:
  hil:
    if: $wrGuard
    runs-on: [self-hosted, Windows, i226]
    environment: hil
    permissions:
      contents: read
    strategy:
      fail-fast: false
      matrix:
        config: [Debug, Release]
    steps:
$preflightStep
      - uses: actions/checkout@v5
        with:
          persist-credentials: false
"@
$fx15 = New-Fx 'fx15_push.yml' @"
on:
  push:
    branches: [master]
jobs:
  hil:
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx16 = New-Fx 'fx16_schedule_guarded_by_repo_only.yml' @"
on:
  schedule:
    - cron: '0 2 * * 0'
jobs:
  hil:
    if: github.repository == 'zarfld/IntelAvbFilter'
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx17 = New-Fx 'fx17_dispatch_without_ref_guard.yml' @"
on: [workflow_dispatch]
jobs:
  hil:
    if: github.event_name == 'workflow_dispatch'
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx18 = New-Fx 'fx18_governance_missing.yml' @"
on: [workflow_dispatch]
jobs:
  hil:
    if: github.repository == 'zarfld/IntelAvbFilter' && github.ref == 'refs/heads/master'
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
      - uses: actions/checkout@v5
"@
$fx19 = New-Fx 'fx19_governance_weak.yml' @"
on: [workflow_dispatch]
permissions: write-all
concurrency:
  group: hil
  cancel-in-progress: true
jobs:
  hil:
    if: github.repository == 'zarfld/IntelAvbFilter' && github.ref == 'refs/heads/master'
    runs-on: [self-hosted, Windows, i226]
    environment: hil
    permissions:
      contents: write
    steps:
$preflightStep
"@
$fx02 = New-Fx 'fx02_pr_direct.yml' @"
on: [pull_request]
jobs:
  hil:
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx03 = New-Fx 'fx03_pr_matrix.yml' @"
on:
  pull_request:
    branches: [master]
jobs:
  unit:
    runs-on: `${{ matrix.runner || matrix.os }}
    strategy:
      matrix:
        os: [windows-latest, windows-2022]
        config: [Debug, Release]
        include:
          - os: self-hosted-hardware
            runner: [self-hosted, Windows, i226]
            config: Debug
    steps:
$preflightStep
"@
$fx04 = New-Fx 'fx04_pr_guarded.yml' @"
on: [pull_request, workflow_dispatch]
jobs:
  hil:
    if: github.event_name == 'workflow_dispatch'
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx05 = New-Fx 'fx05_pr_weak_guard.yml' @"
on: [pull_request, schedule]
jobs:
  hil:
    if: `${{ github.event_name != 'schedule' }}
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx06 = New-Fx 'fx06_pr_same_repo_guard.yml' @"
on: [pull_request]
jobs:
  hil:
    if: github.event.pull_request.head.repo.full_name == github.repository
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
$fx07 = New-Fx 'fx07_pr_unknown_guard.yml' @"
on: [pull_request]
jobs:
  hil:
    if: contains(fromJSON(vars.HIL_ACTORS), github.actor)
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@
New-Fx 'fx08_callee.yml' @"
on:
  workflow_call:
jobs:
  inner:
    runs-on: [self-hosted, Windows, i226]
    steps:
$preflightStep
"@ | Out-Null
$fx08 = New-Fx 'fx08_caller.yml' @"
on: [pull_request]
jobs:
  call:
    uses: ./.github/workflows/fx08_callee.yml
"@
$fx09 = New-Fx 'fx09_order.yml' @"
on: [workflow_dispatch]
jobs:
  hil:
    runs-on: [self-hosted, Windows, i226]
    steps:
      - uses: actions/checkout@v5
      - name: Build tests
        run: .\tools\build\Build-Tests.ps1 -Configuration Debug
$preflightStep
"@
$fx10 = New-Fx 'fx10_unevaluable.yml' @"
on: [pull_request]
jobs:
  hil:
    runs-on: `${{ fromJSON(inputs.labels) }}
    steps:
$preflightStep
"@
$fx11 = New-Fx 'fx11_pr_target.yml' @"
on:
  pull_request_target:
jobs:
  hil:
    runs-on: [self-hosted, Windows]
    steps:
$preflightStep
"@
$fx12 = New-Fx 'fx12_custom_label.yml' @"
on: [pull_request]
jobs:
  hil:
    runs-on: hil-box
    steps:
$preflightStep
"@
$fx13 = New-Fx 'fx13_hosted_only_pr.yml' @"
on: [pull_request]
jobs:
  build:
    runs-on: `${{ matrix.os }}
    strategy:
      matrix:
        os: [windows-latest, ubuntu-latest]
    steps:
      - run: .\tools\build\Build-Tests.ps1
"@

$fx14 = New-Fx 'fx14_step_if_and_system_tool.yml' @"
on: [workflow_dispatch]
jobs:
  hil:
    runs-on: `${{ matrix.runner }}
    strategy:
      matrix:
        include:
          - runner: [self-hosted, Windows, i226]
            hardware: true
    steps:
      - uses: actions/checkout@v5
      - name: Linux-only build
        if: runner.os == 'Linux'
        run: ./tools/build/build.sh
      - name: Hosted-only build
        if: matrix.hardware != true
        run: .\tools\build\Build-Tests.ps1
      - name: System tool probe
        run: '& "`${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest'
$preflightStep
"@

function Get-Kind($F, [string]$Kind) { return ,@(@($F) | Where-Object { $null -ne $_ -and $_.Kind -eq $Kind }) }

function Get-Violations($F) { return ,@(@($F) | Where-Object { $null -ne $_ -and $_.Kind -notin 'Authorized', 'AuthorizedPR' }) }

$f = Get-WorkflowFindings $Fx $fx01
tc_check 'TEST-HILTRUST-FX-001-guarded-governed-workflow-run-with-trusted-preflight-first-has-no-violations' `
    (((Get-Violations $f).Count -eq 0) -and ((Get-Kind $f 'Authorized').Count -eq 1) -and ((Get-Kind $f 'Authorized')[0].Event -eq 'workflow_run[upstream-master-push-success]')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx02
tc_check 'TEST-HILTRUST-FX-002-pull-request-to-self-hosted-is-reachable' ((Get-Kind $f 'Reachable').Count -eq 1) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx03
$r3 = Get-Kind $f 'Reachable'
tc_check 'TEST-HILTRUST-FX-003-matrix-include-self-hosted-leg-is-reachable-hosted-legs-are-not' `
    (($r3.Count -eq 1) -and ($r3[0].Leg -match 'os=self-hosted-hardware') -and ($r3[0].Detail -match 'self-hosted,Windows,i226')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx04
tc_check 'TEST-HILTRUST-FX-004-job-if-event-equals-dispatch-excludes-pull-request' ((Get-Kind $f 'Reachable').Count -eq 0) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx05
tc_check 'TEST-HILTRUST-FX-005-job-if-not-equal-schedule-does-not-exclude-pull-request' ((Get-Kind $f 'Reachable').Count -eq 1) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx06
$r6 = Get-Kind $f 'Reachable'
tc_check 'TEST-HILTRUST-FX-006-same-repo-head-guard-excludes-fork-pr-but-not-same-repository-pr' `
    (($r6.Count -eq 1) -and ($r6[0].Event -match 'same-repo-pr') -and ($r6[0].Event -notmatch 'fork-pr')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx07
tc_check 'TEST-HILTRUST-FX-007-undecidable-guard-fails-closed-as-reachable' ((Get-Kind $f 'Reachable').Count -eq 1) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx08
$r8 = Get-Kind $f 'Reachable'
tc_check 'TEST-HILTRUST-FX-008-local-reusable-workflow-reference-inherits-pull-request' `
    (($r8.Count -eq 1) -and ($r8[0].Job -match 'fx08_caller\.yml/call -> .*fx08_callee\.yml/inner')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx09
$o9 = Get-Kind $f 'Order'
tc_check 'TEST-HILTRUST-FX-009-repo-script-before-trusted-preflight-is-an-order-finding' `
    (($o9.Count -eq 1) -and ($o9[0].Detail -match 'Build tests') -and (Get-Kind $f 'Reachable').Count -eq 0) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx10
$r10 = Get-Kind $f 'Reachable'
tc_check 'TEST-HILTRUST-FX-010-unevaluable-runs-on-fails-closed' (($r10.Count -eq 1) -and ($r10[0].Detail -match 'unevaluable')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx11
tc_check 'TEST-HILTRUST-FX-011-pull-request-target-to-self-hosted-is-reachable' ((Get-Kind $f 'Reachable').Count -eq 1) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx12
tc_check 'TEST-HILTRUST-FX-012-non-hosted-custom-label-treated-as-self-hosted' ((Get-Kind $f 'Reachable').Count -eq 1) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx13
tc_check 'TEST-HILTRUST-FX-013-github-hosted-only-pull-request-job-has-no-findings' (@($f).Count -eq 0) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx14
tc_check 'TEST-HILTRUST-FX-014-steps-excluded-by-step-if-and-system-tools-are-not-repo-code' ((Get-Kind $f 'Order').Count -eq 0) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx15
tc_check 'TEST-HILTRUST-FX-015-push-to-self-hosted-is-an-automatic-execution-bypassing-ci-and-deploy-staging' ((Get-Kind $f 'Automatic').Count -eq 1) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx22
$r22 = Get-Kind $f 'Reachable'
tc_check 'TEST-HILTRUST-FX-022-workflow-run-branch-guard-without-event-guard-is-reachable-from-a-fork-pr-of-its-master' `
    (($r22.Count -eq 1) -and ($r22[0].Event -eq 'workflow_run[upstream-fork-pr,upstream-same-repo-pr-from-master]') -and ((Get-Kind $f 'ForeignRepo').Count -eq 0)) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx23
tc_check 'TEST-HILTRUST-FX-023-workflow-run-without-conclusion-guard-runs-after-failed-ci' `
    (((Get-Kind $f 'UpstreamFailed').Count -eq 1) -and ((Get-Kind $f 'Reachable').Count -eq 0)) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx24
$a24 = Get-Kind $f 'AuthorizedPR'
tc_check 'TEST-HILTRUST-FX-024-same-repo-pr-behind-authorize-is-authorized-pr-fork-and-failed-ci-excluded' `
    (((Get-Violations $f).Count -eq 0) -and ($a24.Count -eq 1) -and ($a24[0].Event -eq 'workflow_run[upstream-same-repo-pr,upstream-same-repo-pr-from-master]') -and
     ((Get-Kind $f 'Authorized').Count -eq 1)) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx25
$r25 = Get-Kind $f 'Reachable'
tc_check 'TEST-HILTRUST-FX-025-pr-guard-without-head-repository-guard-is-reachable-from-fork-prs' `
    (($r25.Count -eq 1) -and ($r25[0].Event -eq 'workflow_run[upstream-fork-pr,upstream-fork-pr-feature]')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx26
$r26 = Get-Kind $f 'Reachable'
tc_check 'TEST-HILTRUST-FX-026-same-repo-pr-not-behind-authorize-is-reachable' `
    (($r26.Count -eq 1) -and ($r26[0].Event -match 'upstream-same-repo-pr\b') -and ((Get-Kind $f 'AuthorizedPR').Count -eq 0)) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx16
tc_check 'TEST-HILTRUST-FX-016-schedule-guarded-only-by-repository-is-still-automatic' ((Get-Kind $f 'Automatic').Count -eq 1) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx17
$d17 = Get-Kind $f 'Dispatch'
tc_check 'TEST-HILTRUST-FX-017-manual-dispatch-to-self-hosted-is-a-violation-on-every-ref' `
    (($d17.Count -eq 1) -and ($d17[0].Event -match 'master') -and ($d17[0].Event -match 'feature-branch') -and ($d17[0].Event -match 'tag') -and
     ($d17[0].Event -match 'fork-repository') -and ((Get-Kind $f 'Authorized').Count -eq 0)) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx18
$g18 = Get-Kind $f 'Governance'
tc_check 'TEST-HILTRUST-FX-018-missing-permissions-environment-and-persisted-credentials-fail-closed' `
    (($g18.Count -eq 1) -and ($g18[0].Detail -match 'no explicit token permissions') -and ($g18[0].Detail -match 'no environment') -and
     ($g18[0].Detail -match 'persists git credentials') -and ((Get-Kind $f 'UnauthorizedRef').Count -eq 0)) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx19
$g19 = Get-Kind $f 'Governance'
tc_check 'TEST-HILTRUST-FX-019-write-permission-and-cancelling-concurrency-are-violations' `
    (($g19.Count -eq 1) -and ($g19[0].Detail -match 'permission contents: write') -and ($g19[0].Detail -match 'cancel-in-progress')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx20
$g20 = Get-Kind $f 'Governance'
tc_check 'TEST-HILTRUST-FX-020-serialized-matrix-and-continue-on-error-are-violations' `
    (($g20.Count -eq 1) -and ($g20[0].Detail -match 'max-parallel must permit at least 2') -and ($g20[0].Detail -match 'job continue-on-error') -and
     ($g20[0].Detail -match 'step continue-on-error')) (Show-Findings $f)
$f = Get-WorkflowFindings $Fx $fx21
$a21 = Get-Kind $f 'Authorized'
tc_check 'TEST-HILTRUST-FX-021-parallel-eligible-guarded-workflow-run-matrix-is-authorized-per-leg-without-violations' `
    (((Get-Violations $f).Count -eq 0) -and ($a21.Count -eq 2) -and (@($a21 | Where-Object { $_.Event -ne 'workflow_run[upstream-master-push-success]' }).Count -eq 0)) (Show-Findings $f)

# ---------------------------------------------------------------------------------------------------------
# REAL: this repository's workflows (must be GREEN: physical HIL only in hil.yml, after CI + deploy-staging)
# ---------------------------------------------------------------------------------------------------------
$realFindings = @()
$wfDir = Join-Path $RepoRoot '.github\workflows'
foreach ($wfFile in @(Get-ChildItem $wfDir -File | Where-Object { $_.Extension -in '.yml', '.yaml' } | Sort-Object Name)) {
    $wfData = Read-Yaml $wfFile.FullName
    $evs = @(Get-Events $wfData)
    if ($evs -contains 'workflow_call' -and $evs.Count -eq 1) { continue }   # analyzed through its callers
    $realFindings += @(Get-WorkflowFindings $RepoRoot ".github/workflows/$($wfFile.Name)")
}
$realReach  = Get-Kind $realFindings 'Reachable'
$realOrder  = Get-Kind $realFindings 'Order'
$realExt    = Get-Kind $realFindings 'External'
$realAuto   = Get-Kind $realFindings 'Automatic'
$realRef    = @((Get-Kind $realFindings 'UnauthorizedRef') + (Get-Kind $realFindings 'ForeignRepo'))
$realGov    = Get-Kind $realFindings 'Governance'
$realAuth   = Get-Kind $realFindings 'Authorized'
$realAuthPr = Get-Kind $realFindings 'AuthorizedPR'
$realDisp   = Get-Kind $realFindings 'Dispatch'
$realUpFail = Get-Kind $realFindings 'UpstreamFailed'

Write-Host ""
Write-Host "  REAL findings (repository .github/workflows):" -ForegroundColor Yellow
foreach ($x in $realFindings) { Write-Host ("    [{0}] {1} {{{2}}} @{3}: {4}" -f $x.Kind, $x.Job, $x.Leg, $x.Event, $x.Detail) -ForegroundColor Yellow }

tc_check 'TEST-HILTRUST-REAL-001-no-self-hosted-leg-reachable-from-untrusted-events' ($realReach.Count -eq 0) `
    ("{0} reachable self-hosted leg(s): {1}" -f $realReach.Count, (Show-Findings $realReach))
tc_check 'TEST-HILTRUST-REAL-002-no-repository-code-before-trusted-hil-preflight' ($realOrder.Count -eq 0) `
    ("{0} self-hosted leg(s) run repository code without/before a trusted preflight: {1}" -f $realOrder.Count, (Show-Findings $realOrder))
tc_check 'TEST-HILTRUST-REAL-003-no-unverifiable-external-workflow-on-untrusted-events' ($realExt.Count -eq 0) `
    ("{0} external reusable workflow reference(s)" -f $realExt.Count)
tc_check 'TEST-HILTRUST-REAL-004-no-direct-push-schedule-or-other-automatic-event-reaches-the-hil-runner' ($realAuto.Count -eq 0) (Show-Findings $realAuto)
tc_check 'TEST-HILTRUST-REAL-005-non-master-upstreams-and-foreign-repositories-cannot-reach-hil' ($realRef.Count -eq 0) (Show-Findings $realRef)
tc_check 'TEST-HILTRUST-REAL-006-self-hosted-jobs-least-privilege-environment-parallel-eligible-never-masked' ($realGov.Count -eq 0) (Show-Findings $realGov)
tc_check 'TEST-HILTRUST-REAL-014-no-manual-dispatch-reaches-the-hil-runner' ($realDisp.Count -eq 0) (Show-Findings $realDisp)
tc_check 'TEST-HILTRUST-REAL-015-failed-upstream-ci-cannot-reach-the-hil-runner' ($realUpFail.Count -eq 0) (Show-Findings $realUpFail)

# Only hil.yml's two physical matrix legs reach the self-hosted runner, each only after authorized CI.
# (post-merge confirmation) or a successful same-repository PR CI behind authorize (mandatory pre-merge gate).
$ciRel  = '.github/workflows/ci-standards-compliance.yml'
$hilRel = '.github/workflows/hil.yml'
# One atomic physical matrix job with exactly Debug and Release configuration legs.
$hilJobIds = @('hil')
$authIssues = @()
foreach ($jid in $hilJobIds) {
    $a = @($realAuth | Where-Object { $_.Job -eq "$hilRel/$jid" })
    if ($a.Count -ne 2 -or (@($a | ForEach-Object { $_.Leg } | Sort-Object) -join ',') -ne 'configuration=Debug,configuration=Release') { $authIssues += "${jid}: expected exactly two authorized physical matrix legs, found $($a.Count): $(@($a | ForEach-Object { $_.Leg }) -join ',')" }
    if (@($a | Where-Object { $_.Event -ne 'workflow_run[upstream-master-push-success]' }).Count -gt 0) { $authIssues += "${jid}: unexpected authorized event" }
    $ap = @($realAuthPr | Where-Object { $_.Job -eq "$hilRel/$jid" })
    if ($ap.Count -ne 2 -or (@($ap | ForEach-Object { $_.Leg } | Sort-Object) -join ',') -ne 'configuration=Debug,configuration=Release' -or @($ap | Where-Object { $_.Event -ne 'workflow_run[upstream-same-repo-pr,upstream-same-repo-pr-from-master]' }).Count -gt 0) { $authIssues += "${jid}: two independently authorized PR matrix legs required" }
}
$selfHostedJobs = @($realFindings | Where-Object { $_.Kind -in 'Authorized', 'AuthorizedPR', 'Reachable', 'Automatic', 'UpstreamFailed', 'UnauthorizedRef', 'ForeignRepo', 'Dispatch', 'Order', 'Governance' } | ForEach-Object { ($_.Job -split ' -> ')[0] } | Sort-Object -Unique)
$expectedSelfHosted = @($hilJobIds | ForEach-Object { "$hilRel/$_" } | Sort-Object)
if (($selfHostedJobs -join ',') -ne ($expectedSelfHosted -join ',')) { $authIssues += "self-hosted jobs: [$($selfHostedJobs -join ',')] (expected [$($expectedSelfHosted -join ',')])" }
tc_check 'TEST-HILTRUST-REAL-007-only-hil-yml-stages-reach-the-hil-runner-and-only-after-successful-master-push-or-authorized-same-repo-pr-ci' ($authIssues.Count -eq 0) `
    ("{0} || authorized: {1} || pre-merge: {2}" -f ($authIssues -join '; '), (Show-Findings $realAuth), (Show-Findings $realAuthPr))

# Hosted CI lanes, triggers and deploy-staging preserved; the upstream workflow knows nothing about HIL.
$ci = Read-Yaml (Join-Path $RepoRoot '.github\workflows\ci-standards-compliance.yml')
$ciEvents = @(Get-Events $ci)
$ciJobs = $ci['jobs']
$laneIssues = @()
foreach ($j in 'unit-tests', 'integration-tests') {
    if (-not $ciJobs.Contains($j)) { $laneIssues += "$j missing"; continue }
    $legs = Expand-Matrix $ciJobs[$j]['strategy']['matrix']
    $hosted = @($legs | Where-Object { -not (Test-Unk $_) -and -not (Test-SelfHostedLabels (Get-LegLabels $ciJobs[$j] (New-Ctx 'push' $_ 'trusted' $AuthorizedRef))) })
    $combos = @($hosted | ForEach-Object { "$($_['os'])/$($_['config'])" } | Sort-Object)
    if (($combos -join ',') -ne 'windows-2022/Debug,windows-2022/Release,windows-latest/Debug,windows-latest/Release') { $laneIssues += "$j hosted legs: $($combos -join ',')" }
    if (@($legs).Count -ne $hosted.Count) { $laneIssues += "$j still has non-hosted legs" }
}
foreach ($ev in 'push', 'pull_request', 'workflow_dispatch') { if ($ciEvents -notcontains $ev) { $laneIssues += "ci-standards-compliance lost trigger $ev" } }
$dep = $ciJobs['deploy-staging']
$DeployName = 'Deploy to Staging (Phase 08 - Transition)'
if ($null -eq $dep) { $laneIssues += 'deploy-staging missing' }
else {
    if ("$($dep['name'])" -cne "$DeployName (`${{ matrix.config }})") { $laneIssues += "deploy-staging name '$($dep['name'])' (hil.yml authorize looks up '$DeployName (Debug|Release)')" }
    $depCfgs = if ($dep.Contains('strategy') -and $dep['strategy'] -is [System.Collections.IDictionary] -and $dep['strategy'].Contains('matrix')) { @($dep['strategy']['matrix']['config']) } else { @() }
    if (($depCfgs -join ',') -ne 'Debug,Release') { $laneIssues += "deploy-staging configurations [$($depCfgs -join ',')] (Debug,Release required)" }
    $signStep = @(@($dep['steps']) | Where-Object { "$($_['run'])" -match 'Build-Driver\.ps1 -Configuration \$\{\{ matrix\.config \}\} -SigningPfx' })
    if ($signStep.Count -ne 1 -or "$($signStep[0]['env']['AVB_SIGNING_PFX_BASE64'])" -ne '${{ secrets.HIL_TEST_SIGNING_PFX_BASE64 }}' -or "$($signStep[0]['run'])" -notmatch 'Stable signer not configured') { $laneIssues += 'deploy-staging does not sign with the stable signer from secrets (fail-closed when absent)' }
    if (@(@($dep['steps']) | Where-Object { "$($_['run'])" -match 'Test-AvbDriverPackage' -and "$($_['run'])" -match 'hil-test-signer\.cer' }).Count -ne 1) { $laneIssues += 'deploy-staging does not self-check the package manifest against the pinned signer' }
    if (@($dep['needs']) -notcontains 'acceptance-tests' -or @($dep['needs']) -notcontains 'unit-tests' -or @($dep['needs']) -notcontains 'integration-tests') { $laneIssues += "deploy-staging needs [$(@($dep['needs']) -join ',')]" }
    # Staged: master pushes and v* tags (post-merge) and same-repository OWNER PRs into master (pre-merge candidate).
    $depIfWant = "(github.event_name == 'push' && (github.ref == 'refs/heads/master' || startsWith(github.ref, 'refs/tags/v'))) || (github.event_name == 'pull_request' && github.base_ref == 'master' && github.event.pull_request.head.repo.full_name == github.repository && github.event.pull_request.author_association == 'OWNER')"
    if ((("$($dep['if'])" -replace '\s+', ' ').Trim()) -cne $depIfWant) { $laneIssues += "deploy-staging condition is not '$depIfWant': $($dep['if'])" }
    # The package is built from, and stamped with, exactly the candidate revision: the PR HEAD commit (never the
    # synthetic refs/pull/N/merge commit that GITHUB_SHA names on pull_request), verified after checkout.
    $depSteps = @($dep['steps'])
    $depCo = @($depSteps | Where-Object { "$($_['uses'])" -match '^actions/checkout@' })
    $revWant = "`${{ github.event_name == 'pull_request' && github.event.pull_request.head.sha || github.sha }}"
    if ($depCo.Count -ne 1 -or "$($depCo[0]['with']['ref'])" -ne $revWant) { $laneIssues += "deploy-staging checkout ref is not $revWant" }
    $revStep = @($depSteps | Where-Object { "$($_['id'])" -eq 'staged-revision' })
    if ($revStep.Count -ne 1 -or "$($revStep[0]['env']['AVB_EXPECTED_STAGED_REVISION'])" -ne $revWant -or "$($revStep[0]['run'])" -notmatch 'git rev-parse HEAD' -or
        "$($revStep[0]['run'])" -notmatch 'AVB_STAGED_REVISION=' -or "$($revStep[0]['run'])" -notmatch 'exit 1' -or
        [array]::IndexOf($depSteps, $revStep[0]) -lt [array]::IndexOf($depSteps, $depCo[0])) { $laneIssues += 'deploy-staging has no staged-revision step after checkout that verifies HEAD == the candidate revision and exports AVB_STAGED_REVISION' }
    $manStep = @($depSteps | Where-Object { "$($_['run'])" -match 'New-AvbDriverPackageManifest' })
    if ($manStep.Count -ne 1 -or "$($manStep[0]['run'])" -match 'GITHUB_SHA' -or "$($manStep[0]['run'])" -notmatch '-SourceRevision \$env:AVB_STAGED_REVISION' -or
        "$($manStep[0]['run'])" -notmatch '-ExpectedRevision \$env:AVB_STAGED_REVISION') { $laneIssues += 'deploy-staging manifest is not stamped and self-checked with AVB_STAGED_REVISION (GITHUB_SHA is the merge commit on pull_request)' }
    foreach ($s in $depSteps) { if ($s -is [System.Collections.IDictionary] -and $s.Contains('run') -and "$($s['run'])" -match '\$\{\{\s*github\.(event|head_ref)') { $laneIssues += "deploy-staging run script interpolates $($Matches[0])... (script injection; use env)" } }
    $up = @(@($dep['steps']) | Where-Object { "$($_['uses'])" -match '^actions/upload-artifact@' })
    if ($up.Count -ne 1 -or "$($up[0]['with']['name'])" -ne "intel-avb-filter-driver-`${{ matrix.config == 'Debug' && 'debug' || 'release' }}" -or
        "$($up[0]['with']['path'])" -ne 'build\x64\${{ matrix.config }}\IntelAvbFilter\IntelAvbFilter\' -or "$($up[0]['with']['if-no-files-found'])" -ne 'error') {
        $laneIssues += 'deploy-staging does not upload exactly the package directory as intel-avb-filter-driver-debug/-release (hil.yml staged-package identity)'
    }
}
foreach ($jid in $ciJobs.Keys) { if (@(if ($ciJobs[$jid].Contains('needs')) { @($ciJobs[$jid]['needs']) }) | Where-Object { $_ -like 'hil*' -or $_ -like '*-hil' }) { $laneIssues += "ci-standards job $jid depends on a HIL job" } }
tc_check 'TEST-HILTRUST-REAL-008-hosted-ci-lanes-triggers-and-deploy-staging-preserved' ($laneIssues.Count -eq 0) ($laneIssues -join '; ')

# hil.yml authorization structure.
$hil = Read-Yaml (Join-Path $RepoRoot '.github\workflows\hil.yml')
$hilJobs = $hil['jobs']
# Successful upstream CI of this repository: a master push (post-merge) or a same-repository PR (pre-merge; the PR
# itself - open, base master, head == CI head, OWNER, up to date - is verified by authorize against the API).
$wrGuardReal = "github.repository == 'zarfld/IntelAvbFilter' && github.event_name == 'workflow_run' && github.event.workflow_run.conclusion == 'success' && github.event.workflow_run.head_repository.full_name == 'zarfld/IntelAvbFilter' && ((github.event.workflow_run.event == 'push' && github.event.workflow_run.head_branch == 'master') || github.event.workflow_run.event == 'pull_request')"
$azIssues = @()
$hilEvents = @(Get-Events $hil)
if (($hilEvents -join ',') -ne 'workflow_run') { $azIssues += "hil.yml triggers [$($hilEvents -join ',')] (exactly workflow_run; no dispatch, push or workflow_call)" }
else {
    $wrOn = $hil['on']['workflow_run']
    if ((@($wrOn['workflows']) -join '|') -cne "$($ci['name'])") { $azIssues += "workflow_run.workflows [$(@($wrOn['workflows']) -join '|')] is not exactly '$($ci['name'])'" }
    if ((@($wrOn['types']) -join ',') -ne 'completed') { $azIssues += "workflow_run.types [$(@($wrOn['types']) -join ',')]" }
    if ($wrOn.Contains('branches') -or $wrOn.Contains('branches-ignore')) { $azIssues += 'workflow_run branch filter present (the authorize job decides)' }
}
$az = $hilJobs['authorize']
if ($null -eq $az) { $azIssues += 'authorize job missing' }
else {
    if ("$($az['runs-on'])" -ne 'ubuntu-latest') { $azIssues += "authorize runs on '$($az['runs-on'])' (must be GitHub-hosted)" }
    $p = $az['permissions']
    if (-not ($p -is [System.Collections.IDictionary]) -or (@($p.Keys | Sort-Object) -join ',') -ne 'actions,contents,pull-requests' -or "$($p['actions'])" -ne 'read' -or "$($p['contents'])" -ne 'read' -or "$($p['pull-requests'])" -ne 'read') { $azIssues += 'authorize permissions must be exactly actions: read, contents: read, pull-requests: read' }
    if ("$($az['if'])".Trim() -cne $wrGuardReal) { $azIssues += "authorize if is not the workflow_run guard: $($az['if'])" }
    foreach ($o in 'head_sha', 'upstream_run_id', 'upstream_run_attempt', 'mode', 'pr_number') { if ("$($az['outputs'][$o])" -ne "`${{ steps.authz.outputs.$o }}") { $azIssues += "authorize output $o" } }
    if ("$($az['outputs']['deny_reasons'])" -ne '${{ steps.authz.outputs.deny_reasons }}${{ steps.staged.outputs.deny_reasons }}') { $azIssues += 'authorize output deny_reasons does not carry both denial sources (the pre-merge gate reports it)' }
    foreach ($o in 'authorized', 'staged_debug_sha256', 'staged_release_sha256') { if ("$($az['outputs'][$o])" -ne "`${{ steps.staged.outputs.$o }}") { $azIssues += "authorize output $o is not set by the staged-package step" } }
    $azRun = "$(@($az['steps'])[0]['run'])"
    if ($azRun -notmatch [regex]::Escape("DEPLOY_JOBS = ['$DeployName (Debug)', '$DeployName (Release)']")) { $azIssues += 'authorize script does not look up both deploy-staging legs by their exact names' }
    if ($azRun -notmatch [regex]::Escape("CI_PATH = '$ciRel'")) { $azIssues += 'authorize script does not pin the CI workflow path' }
    if ($azRun -notmatch [regex]::Escape("METADATA_PATHS = {'README.md'}")) { $azIssues += 'authorize metadata allow-list is not exactly README.md' }
    # Owner decision 2026-10-30: automatic pre-merge HIL only for OWNER-authored pull requests (never broader).
    if ($azRun -notmatch [regex]::Escape("PR_AUTHOR_ASSOCIATIONS = {'OWNER'}")) { $azIssues += 'authorize does not pin the pre-merge PR author association to exactly OWNER' }
    $rb = Join-Path $RepoRoot '.github\workflows\update-readme-status.yml'
    if (Test-Path -LiteralPath $rb) { $adds = @([regex]::Matches([IO.File]::ReadAllText($rb), '(?m)^\s*git add\s+(.+?)\s*$') | ForEach-Object { $_.Groups[1].Value }); if (($adds -join ',') -ne 'README.md') { $azIssues += "update-readme-status.yml commits [$($adds -join ',')], not only README.md (metadata allow-list coupling)" } }
}
$expectedIf = @{ 'hil' = "$wrGuardReal && needs.authorize.outputs.authorized == 'true'" }
$expectedNeeds = @{ 'hil' = 'authorize' }
foreach ($jid in $hilJobIds) {
    $j = $hilJobs[$jid]
    if ($null -eq $j) { $azIssues += "$jid missing"; continue }
    if ((@($j['needs']) -join ',') -ne $expectedNeeds[$jid]) { $azIssues += "$jid needs [$(@($j['needs']) -join ',')] (expected [$($expectedNeeds[$jid])]; physical matrix depends on authorization only)" }
    if ("$($j['if'])".Trim() -cne $expectedIf[$jid]) { $azIssues += "$jid if is not the expected guard: $($j['if'])" }
    $strat = $j['strategy']; if (-not ($strat -is [System.Collections.IDictionary]) -or "$($strat['fail-fast'])" -ne 'false' -or $strat.Contains('max-parallel') -or -not ($strat['matrix'] -is [System.Collections.IDictionary]) -or (@($strat['matrix']['configuration']) -join ',') -cne 'Debug,Release' -or (@($strat['matrix'].Keys) -join ',') -ne 'configuration') { $azIssues += "${jid}: expected exact parallel-eligible Debug/Release matrix with fail-fast=false and no max-parallel cap" }
    $first = @($j['steps'])[0]
    $fr = "$($first['run'])"
    if ("$($first['id'])" -ne 'hil-trusted-preflight' -or $first.Contains('if') -or $first.Contains('continue-on-error')) { $azIssues += "${jid}: first step is not an unconditional hil-trusted-preflight" }
    foreach ($m in "GITHUB_WORKFLOW_REF -cne 'zarfld/IntelAvbFilter/.github/workflows/hil.yml@refs/heads/master'", "HIL_AUTHORIZED -cne 'true'",
                   'WindowsBuiltInRole]::Administrator', 'Get-Service -Name IntelAvbFilter', "Status -eq 'StopPending'", 'PendingFileRenameOperations',
                   'exit 1', "GITHUB_RUN_ATTEMPT -cne '1'", 'HIL_STAGED_DRIVER_SHA256 -cnotmatch', "HIL_CONFIGURATION -cnotmatch") {
        if ($fr.IndexOf($m) -lt 0) { $azIssues += "${jid}: preflight lacks '$m'" }
    }
    if ("$($first['env']['HIL_AUTHORIZED'])" -ne '${{ needs.authorize.outputs.authorized }}') { $azIssues += "${jid}: preflight HIL_AUTHORIZED is not the authorize output" }
}
# Fully automatic: no operator-maintained variable (per-build SHA256, halt switch, bugcheck acknowledgement) anywhere.
$hilText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\hil.yml'))
foreach ($v in @([regex]::Matches($hilText, '\bvars\.\w+') | ForEach-Object { $_.Value } | Sort-Object -Unique)) { $azIssues += "hil.yml reads operator variable $v" }
foreach ($v in 'HIL_AUTHORIZED_DRIVER_SHA256', 'HIL_BUGCHECK_ACK', 'HIL_HALT') { if ($hilText -match "\b$v\b") { $azIssues += "hil.yml still references $v" } }
if ($hilJobs.Contains('hil-debug') -or $hilJobs.Contains('hil-release')) { $azIssues += 'legacy duplicate physical HIL jobs still present' }
$h = $hilJobs['hil']
$expectedDriverHash = "`${{ matrix.configuration == 'Debug' && needs.authorize.outputs.staged_debug_sha256 || needs.authorize.outputs.staged_release_sha256 }}"
if ($null -eq $h -or -not $h.Contains('env')) { $azIssues += 'hil: matrix environment missing' }
else {
    $e = $h['env']
    if ("$($e['HIL_CONFIGURATION'])" -cne '${{ matrix.configuration }}' -or "$($e['HIL_STAGED_DRIVER_SHA256'])" -cne $expectedDriverHash) { $azIssues += 'hil: configuration and signed staged SHA must be bound per matrix leg' }
}
$acc = $hilJobs['hil-acceptance']
if ($null -eq $acc) { $azIssues += 'hil-acceptance missing' }
else {
    if ("$($acc['runs-on'])" -ne 'ubuntu-latest') { $azIssues += 'hil-acceptance must be GitHub-hosted' }
    if ((@($acc['needs']) -join ',') -ne 'authorize,hil') { $azIssues += "hil-acceptance needs [$(@($acc['needs']) -join ',')]" }
    if ("$($acc['if'])" -notmatch '!cancelled\(\)' -or "$($acc['if'])" -notmatch "needs\.authorize\.outputs\.authorized == 'true'") { $azIssues += 'hil-acceptance condition' }
    if (-not ($acc['outputs'] -is [System.Collections.IDictionary]) -or "$($acc['outputs']['verdict'])" -ne '${{ steps.verdict.outputs.verdict }}') { $azIssues += 'hil-acceptance does not publish its verdict as output (the pre-merge gate requires it)' }
}
# Pre-merge gate: GitHub-hosted, never checks out or runs repository code, writes only a commit status.
$gate = $hilJobs['hil-gate']
if ($null -eq $gate) { $azIssues += 'hil-gate missing' }
else {
    if ("$($gate['runs-on'])" -ne 'ubuntu-latest') { $azIssues += 'hil-gate must be GitHub-hosted' }
    if ((@($gate['needs']) -join ',') -ne 'authorize,hil,hil-acceptance') { $azIssues += "hil-gate needs [$(@($gate['needs']) -join ',')]" }
    $gIf = "github.repository == 'zarfld/IntelAvbFilter' && github.event_name == 'workflow_run' && github.event.workflow_run.event == 'pull_request'"
    if ("$($gate['if'])".Trim() -cne "`${{ always() && $gIf }}") { $azIssues += "hil-gate if is not always() && $gIf (it must report every PR CI outcome, including skips): $($gate['if'])" }
    $gp = $gate['permissions']
    if (-not ($gp -is [System.Collections.IDictionary]) -or (@($gp.Keys) -join ',') -ne 'statuses' -or "$($gp['statuses'])" -ne 'write') { $azIssues += 'hil-gate permissions must be exactly statuses: write' }
    $gSteps = @($gate['steps'])
    if (@($gSteps | Where-Object { $_.Contains('uses') -and "$($_['uses'])" -notmatch '^actions/upload-artifact@' }).Count -gt 0) { $azIssues += 'hil-gate uses actions other than upload-artifact (no checkout: never runs repository code)' }
    $gv = @($gSteps | Where-Object { "$($_['id'])" -eq 'gate' }); $gs = @($gSteps | Where-Object { "$($_['id'])" -eq 'post' })
    if ($gv.Count -ne 1 -or $gs.Count -ne 1 -or [array]::IndexOf($gSteps, $gv[0]) -gt [array]::IndexOf($gSteps, $gs[0])) { $azIssues += 'hil-gate needs a verdict step (id gate) followed by a status step (id post)' }
    elseif ("$($gs[0]['run'])" -notmatch [regex]::Escape("CONTEXT = 'HIL / pre-merge gate'")) { $azIssues += "hil-gate status context is not 'HIL / pre-merge gate'" }
}
foreach ($jid in $hilJobs.Keys) {
    foreach ($s in @($hilJobs[$jid]['steps'])) {
        if ($s -is [System.Collections.IDictionary] -and $s.Contains('run') -and "$($s['run'])" -match '\$\{\{\s*github\.(event|head_ref)') { $azIssues += "${jid}: a run script interpolates $($Matches[0])... (script injection; use env)" }
    }
}
tc_check 'TEST-HILTRUST-REAL-009-hil-starts-only-via-workflow-run-and-hosted-authorization-before-any-physical-job' ($azIssues.Count -eq 0) ($azIssues -join ' || ')

# Each physical stage builds and tests exactly the authorized upstream commit, in order, with isolated evidence.
# Q 2026-11-03: exactly the two hardware suites, in the LocalSuites order.
$expectedSuites = @{ 'hil' = 'HardwareUnit,HardwareIntegration' }
$idIssues = @()
foreach ($jid in $hilJobIds) {
    if (-not $hilJobs.Contains($jid)) { $idIssues += "$jid missing"; continue }
    $hSteps = @($hilJobs[$jid]['steps'])
    if ("$($hilJobs[$jid]['env']['AVB_HIL_EXPECTED_REVISION'])" -ne '${{ needs.authorize.outputs.head_sha }}') { $idIssues += "${jid}: AVB_HIL_EXPECTED_REVISION is not the authorized head_sha" }
    $co = @($hSteps | Where-Object { $_ -is [System.Collections.IDictionary] -and $_.Contains('uses') -and "$($_['uses'])" -match '^actions/checkout@' })
    if ($co.Count -ne 1) { $idIssues += "${jid}: expected exactly one checkout step, found $($co.Count)" }
    else {
        $w = $co[0]['with']
        if ("$($w['ref'])" -ne '${{ needs.authorize.outputs.head_sha }}') { $idIssues += "${jid}: checkout ref is '$($w['ref'])', not the authorized upstream head_sha" }
        if ("$($w['clean'])" -ne 'true') { $idIssues += "${jid}: checkout does not clean the workspace" }
    }
    $thirdParty = @($hSteps | Where-Object { $_ -is [System.Collections.IDictionary] -and $_.Contains('uses') -and "$($_['uses'])" -notmatch '^actions/(checkout|upload-artifact|download-artifact)@' } | ForEach-Object { "$($_['uses'])" })
    if ($thirdParty.Count -gt 0) { $idIssues += "${jid}: actions other than checkout/upload-artifact/download-artifact run on the HIL machine: $($thirdParty -join ', ')" }
    # The package comes only from this run's authorize hand-over (no run-id / token: never another run's artifact).
    $dl = @($hSteps | Where-Object { $_ -is [System.Collections.IDictionary] -and "$($_['uses'])" -match '^actions/download-artifact@' })
    $cfgName = "$($hilJobs[$jid]['env']['HIL_CONFIGURATION'])"
    if ($cfgName -cne '${{ matrix.configuration }}') { $idIssues += "${jid}: configuration is not matrix-bound" }; if ($dl.Count -ne 1 -or "$($dl[0]['with']['name'])" -cne "hil-staged-$cfgName" -or $dl[0]['with'].Contains('run-id') -or $dl[0]['with'].Contains('github-token')) { $idIssues += "${jid}: must retrieve only this run's per-configuration staged package" }
    $up = @($hSteps | Where-Object { $_ -is [System.Collections.IDictionary] -and "$($_['uses'])" -match '^actions/upload-artifact@' })
    if ($up.Count -ne 1 -or "$($up[0]['with']['name'])" -cne "hil-evidence-$cfgName") { $idIssues += "${jid}: upload must be unique per matrix configuration" }
    $runs = @($hSteps | ForEach-Object { if ($_ -is [System.Collections.IDictionary] -and $_.Contains('run')) { "$($_['run'])" } else { '' } })
    $idx = [ordered]@{}
    foreach ($k in 'git rev-parse HEAD\)\)\.Trim\(\)\s*\r?\n\s*if \(\$head -cne \$env:AVB_HIL_EXPECTED_REVISION\)', 'Invoke-HilDeployment\.ps1 -Action Deploy', 'Build-Tests\.ps1', 'Test-DriverPreFlight\.ps1', 'hil-run-identity\.json', 'Run-Tests-CI\.ps1') { $idx[$k] = [array]::FindIndex([string[]]$runs, [Predicate[string]]{ param($x) $x -match $k }) }
    $iCo = if ($co.Count -eq 1) { [array]::IndexOf($hSteps, $co[0]) } else { -1 }
    $seq = @($iCo) + @($idx.Values)
    $ordered = ($iCo -ge 1); for ($q = 1; $q -lt $seq.Count; $q++) { if ($seq[$q] -le $seq[$q - 1]) { $ordered = $false } }
    if (-not $ordered) { $idIssues += "${jid}: order must be preflight -> checkout -> HEAD check -> deploy staged package -> Build-Tests -> Test-DriverPreFlight -> run identity -> Run-Tests-CI (found $($seq -join ','))" }
    $dep = @($hSteps | Where-Object { $_ -is [System.Collections.IDictionary] -and "$($_['id'])" -eq 'deploy' })
    if ($dep.Count -ne 1 -or $dep[0].Contains('if') -or $dep[0].Contains('continue-on-error') -or "$($dep[0]['run'])" -notmatch '-ExpectedDriverSha256 \$env:HIL_STAGED_DRIVER_SHA256' -or "$($dep[0]['run'])" -notmatch 'exit \$LASTEXITCODE') { $idIssues += "${jid}: deploy step (id deploy) must be unconditional, bound to the staged SHA256 and propagate its exit code" }
    # No suite runs without a successful deployment of the staged package (a failed deployment executes zero tests).
    foreach ($s in @($hSteps | Where-Object { $_ -is [System.Collections.IDictionary] -and "$($_['run'])" -match 'Run-Tests-CI\.ps1' })) {
        $sif = if ($s.Contains('if')) { "$($s['if'])" } else { '' }
        # Explicit if: required - the implicit success() would silently skip later suites (Mandatory last) after any failure.
        if ($sif -notmatch "steps\.deploy\.outcome == 'success'" -or $sif -notmatch '!cancelled\(\)') { $idIssues += "${jid}: suite step '$($s['name'])' must run exactly when the deployment succeeded (if: '$sif')" }
        if ($sif -match '\balways\(\)') { $idIssues += "${jid}: suite step '$($s['name'])' uses always()" }
        # A halt of an earlier suite of this job must carry over (Run-Tests-CI -PriorResultsDir, TEST-HILGATE-040).
        if ("$($s['run'])" -notmatch "-PriorResultsDir \(Join-Path \`$env:RUNNER_TEMP 'hil-evidence'\)") { $idIssues += "${jid}: suite step '$($s['name'])' does not pass -PriorResultsDir (Join-Path `$env:RUNNER_TEMP 'hil-evidence')" }
    }
    foreach ($s in @($hSteps | Where-Object { $_ -is [System.Collections.IDictionary] -and "$($_['name'])" -match '^Release the HIL machine lock' })) { if ("$($s['if'])" -ne 'always()') { $idIssues += "${jid}: lock release is not always()" } }
    $suiteRuns = @($runs | Where-Object { $_ -match 'Run-Tests-CI\.ps1' })
    $suites = @($suiteRuns | ForEach-Object { if ($_ -match '-Suite\s+(\S+)') { $Matches[1] } else { '<none>' } })
    if (($suites -join ',') -cne $expectedSuites[$jid]) { $idIssues += "${jid}: suites [$($suites -join ',')] (expected [$($expectedSuites[$jid])])" }
    foreach ($r in $suiteRuns) {
        if ($r -notmatch "-LogsDir \(Join-Path \`$env:RUNNER_TEMP 'hil-evidence\\(\w+)'\)" -or $r -notmatch "-Suite $($Matches[1])\b") { $idIssues += "${jid}: Run-Tests-CI without a per-suite -LogsDir under RUNNER_TEMP: $($r.Trim())" }
        if ($r -notmatch 'exit \$LASTEXITCODE') { $idIssues += "${jid}: Run-Tests-CI exit code not propagated" }
    }
    $perm = $hilJobs[$jid]['permissions']
    if (-not ($perm -is [System.Collections.IDictionary]) -or (@($perm.Keys) -join ',') -ne 'contents' -or "$($perm['contents'])" -ne 'read') { $idIssues += "${jid}: permissions must be exactly contents: read" }
    if ("$($hilJobs[$jid]['environment'])" -ne 'hil') { $idIssues += "${jid}: environment is '$($hilJobs[$jid]['environment'])', not hil" }
}
tc_check 'TEST-HILTRUST-REAL-010-physical-stages-test-exactly-the-authorized-upstream-commit-in-order-with-isolated-evidence' ($idIssues.Count -eq 0) ($idIssues -join ' || ')

# ---------------------------------------------------------------------------------------------------------
# REAL-011: job graphs under GitHub needs/skip semantics (a job runs iff its `if` holds; without a status function
# the implicit success() requires every need to be 'success'; a skipped or failed need skips the job).
# ---------------------------------------------------------------------------------------------------------
function Get-SimulatedResults($Jobs, [hashtable]$Vars, [hashtable]$Outcome) {
    $res = [ordered]@{}
    $pending = [System.Collections.Generic.List[string]]::new(); foreach ($k in $Jobs.Keys) { $pending.Add($k) }
    while ($pending.Count -gt 0) {
        $progress = $false
        foreach ($jid in @($pending)) {
            $job = $Jobs[$jid]
            $needs = @(if ($job.Contains('needs')) { @($job['needs']) })
            if (@($needs | Where-Object { -not $res.Contains($_) }).Count -gt 0) { continue }
            $v = @{}; foreach ($k in $Vars.Keys) { $v[$k] = $Vars[$k] }
            foreach ($n in $needs) { $v["needs.$n.result"] = $res[$n] }
            $allOk = (@($needs | Where-Object { $res[$_] -ne 'success' }).Count -eq 0)
            $v['__success'] = $allOk; $v['__failure'] = (@($needs | Where-Object { $res[$_] -eq 'failure' }).Count -gt 0)
            $run = $allOk
            if ($job.Contains('if')) {
                $txt = "$($job['if'])"
                $g = Invoke-Expr $txt @{ Vars = $v; Leg = [ordered]@{} }
                if (Test-Unk $g) { throw "undecidable if of ${jid}: $txt" }
                $run = if ($txt -match '\b(success|always|failure|cancelled)\s*\(') { Test-Truthy $g } else { $allOk -and (Test-Truthy $g) }
            }
            if ($jid -eq 'hil' -and $job.Contains('strategy') -and $job['strategy'].Contains('matrix')) {
                $legResults = @()
                foreach ($cfg in @($job['strategy']['matrix']['configuration'])) {
                    $key = "hil[$cfg]"
                    $r = if (-not $run) { 'skipped' } elseif ($Outcome.ContainsKey($key)) { $Outcome[$key] } else { 'success' }
                    $res[$key] = $r
                    $legResults += $r
                }
                $res[$jid] = if (-not $run) { 'skipped' } elseif ($legResults -contains 'failure') { 'failure' } elseif ($legResults -contains 'cancelled') { 'cancelled' } elseif ($legResults -contains 'skipped') { 'failure' } else { 'success' }
            } else {
                $res[$jid] = if ($run) { if ($Outcome.ContainsKey($jid)) { $Outcome[$jid] } else { 'success' } } else { 'skipped' }
            }
            [void]$pending.Remove($jid); $progress = $true
        }
        if (-not $progress) { throw "needs cycle or unknown need among: $($pending -join ',')" }
    }
    return $res
}
function New-RunVars([string]$EventName, [string]$Ref, [string]$Repo = 'zarfld/IntelAvbFilter') {
    return @{ 'github.event_name' = $EventName; 'github.ref' = $Ref; 'github.repository' = $Repo; 'github.repository_owner' = ($Repo -split '/')[0]; 'runner.os' = 'Linux' }
}
function New-WrVars([string]$UpEvent, [string]$UpBranch, [string]$UpConclusion, [string]$Authorized, [string]$HeadRepo = 'zarfld/IntelAvbFilter', [string]$Repo = 'zarfld/IntelAvbFilter') {
    $v = New-RunVars 'workflow_run' 'refs/heads/master' $Repo
    $v['github.event.workflow_run.event'] = $UpEvent; $v['github.event.workflow_run.head_branch'] = $UpBranch
    $v['github.event.workflow_run.conclusion'] = $UpConclusion; $v['github.event.workflow_run.head_repository.full_name'] = $HeadRepo
    $v['needs.authorize.outputs.authorized'] = $Authorized
    return $v
}
function New-PrRunVars([string]$Base, [string]$HeadRepo, [string]$Association) {
    $v = New-RunVars 'pull_request' 'refs/pull/1/merge'
    $v['github.base_ref'] = $Base; $v['github.event.pull_request.head.repo.full_name'] = $HeadRepo
    $v['github.event.pull_request.author_association'] = $Association
    return $v
}
function Set-Var([hashtable]$V, [string]$K, [string]$X) { $V[$K] = $X; return $V }
$forkR = 'untrusted-fork/IntelAvbFilter'
$allSkipped = @{ 'authorize' = 'skipped'; 'hil[Debug]' = 'skipped'; 'hil[Release]' = 'skipped'; 'hil' = 'skipped'; 'hil-acceptance' = 'skipped'; 'hil-gate' = 'skipped' }
# Every PR CI completion is reported by the pre-merge gate (always), whether or not anything reached the HIL runner.
$prNotRun = @{ 'authorize' = 'skipped'; 'hil[Debug]' = 'skipped'; 'hil[Release]' = 'skipped'; 'hil' = 'skipped'; 'hil-acceptance' = 'skipped'; 'hil-gate' = 'success' }
$hilScen = [ordered]@{
    'authorized master push CI' = @{ Vars = (New-WrVars 'push' 'master' 'success' 'true'); Out = @{}
        Expect = @{ 'hil' = 'success'; 'authorize' = 'success'; 'hil[Debug]' = 'success'; 'hil[Release]' = 'success'; 'hil-acceptance' = 'success'; 'hil-gate' = 'skipped' } }
    'authorized OWNER same-repository PR CI' = @{ Vars = (New-WrVars 'pull_request' 'feature/x' 'success' 'true'); Out = @{}
        Expect = @{ 'hil' = 'success'; 'authorize' = 'success'; 'hil[Debug]' = 'success'; 'hil[Release]' = 'success'; 'hil-acceptance' = 'success'; 'hil-gate' = 'success' } }
    'same-repository PR, authorization denied (non-OWNER, stale head, closed, behind master, staging skipped)' = @{ Vars = (New-WrVars 'pull_request' 'feature/x' 'success' ''); Out = @{ 'authorize' = 'failure' }
        Expect = @{ 'hil' = 'skipped'; 'authorize' = 'failure'; 'hil[Debug]' = 'skipped'; 'hil[Release]' = 'skipped'; 'hil-acceptance' = 'skipped'; 'hil-gate' = 'success' } }
    'authorized PR, Release fails: acceptance runs and fails, gate reports' = @{ Vars = (New-WrVars 'pull_request' 'feature/x' 'success' 'true'); Out = @{ 'hil[Release]' = 'failure'; 'hil-acceptance' = 'failure' }
        Expect = @{ 'hil[Debug]' = 'success'; 'hil-acceptance' = 'failure'; 'hil-gate' = 'success' } }
    'upstream same-repository PR CI failed' = @{ Vars = (New-WrVars 'pull_request' 'feature/x' 'failure' ''); Out = @{}; Expect = $prNotRun }
    'eligible, authorization denied (deploy-staging skipped, wrong SHA, stale, unprotected)' = @{ Vars = (New-WrVars 'push' 'master' 'success' ''); Out = @{ 'authorize' = 'failure' }
        Expect = @{ 'hil' = 'skipped'; 'authorize' = 'failure'; 'hil[Debug]' = 'skipped'; 'hil[Release]' = 'skipped'; 'hil-acceptance' = 'skipped' } }
    'Debug tests fail: Release still independently deployed and tested' = @{ Vars = (New-WrVars 'push' 'master' 'success' 'true'); Out = @{ 'hil[Debug]' = 'failure'; 'hil-acceptance' = 'failure' }
        Expect = @{ 'hil[Release]' = 'success'; 'hil-acceptance' = 'failure' } }
    'Debug deployment left its runner needing operator: Release independently executes' = @{ Vars = (New-WrVars 'push' 'master' 'success' 'true'); Out = @{ 'hil[Debug]' = 'failure'; 'hil-acceptance' = 'failure' }
        Expect = @{ 'hil' = 'failure'; 'hil[Debug]' = 'failure'; 'hil[Release]' = 'success'; 'hil-acceptance' = 'failure' } }
    'Debug matrix leg skipped: Release still independently executes; acceptance fails' = @{ Vars = (New-WrVars 'push' 'master' 'success' 'true'); Out = @{ 'hil[Debug]' = 'skipped'; 'hil-acceptance' = 'failure' }
        Expect = @{ 'hil' = 'failure'; 'hil[Debug]' = 'skipped'; 'hil[Release]' = 'success'; 'hil-acceptance' = 'failure' } }
    'Both configurations fail: acceptance still fails' = @{ Vars = (New-WrVars 'push' 'master' 'success' 'true'); Out = @{ 'hil[Debug]' = 'failure'; 'hil[Release]' = 'failure'; 'hil-acceptance' = 'failure' }
        Expect = @{ 'hil' = 'failure'; 'hil[Debug]' = 'failure'; 'hil[Release]' = 'failure'; 'hil-acceptance' = 'failure' } }
    'upstream fork PR from its master' = @{ Vars = (New-WrVars 'pull_request' 'master' 'success' '' $forkR); Out = @{}; Expect = $prNotRun }
    'upstream fork PR, authorize output forged true' = @{ Vars = (New-WrVars 'pull_request' 'feature/x' 'success' 'true' $forkR); Out = @{}; Expect = $prNotRun }
    'upstream CI failed on master'     = @{ Vars = (New-WrVars 'push' 'master' 'failure' ''); Out = @{}; Expect = $allSkipped }
    'upstream CI cancelled on master'  = @{ Vars = (New-WrVars 'push' 'master' 'cancelled' ''); Out = @{}; Expect = $allSkipped }
    'upstream feature push'            = @{ Vars = (New-WrVars 'push' 'feature/x' 'success' ''); Out = @{}; Expect = $allSkipped }
    'upstream tag push'                = @{ Vars = (New-WrVars 'push' 'v1.0.0' 'success' ''); Out = @{}; Expect = $allSkipped }
    'foreign repository'               = @{ Vars = (New-WrVars 'push' 'master' 'success' 'true' $forkR $forkR); Out = @{}; Expect = $allSkipped }
    'HIL Release fails' = @{ Vars = (New-WrVars 'push' 'master' 'success' 'true'); Out = @{ 'hil[Release]' = 'failure'; 'hil-acceptance' = 'failure' }
        Expect = @{ 'hil[Debug]' = 'success'; 'hil-acceptance' = 'failure' } }
}
$simIssues = @()
foreach ($sn in $hilScen.Keys) {
    try { $r = Get-SimulatedResults $hilJobs $hilScen[$sn].Vars $hilScen[$sn].Out }
    catch { $simIssues += "hil.yml ${sn}: $($_.Exception.Message)"; continue }
    foreach ($j in $hilScen[$sn].Expect.Keys) { if ($r[$j] -ne $hilScen[$sn].Expect[$j]) { $simIssues += "hil.yml ${sn}: $j=$($r[$j]) (expected $($hilScen[$sn].Expect[$j]))" } }
}
$ciScen = [ordered]@{
    'master push, all pass'      = @{ Vars = (New-RunVars 'push' 'refs/heads/master'); Out = @{}; Expect = @{ 'acceptance-tests' = 'success'; 'deploy-staging' = 'success' } }
    'master push, unit fails'    = @{ Vars = (New-RunVars 'push' 'refs/heads/master'); Out = @{ 'unit-tests' = 'failure' }; Expect = @{ 'deploy-staging' = 'skipped' } }
    'master push, accept. fails' = @{ Vars = (New-RunVars 'push' 'refs/heads/master'); Out = @{ 'acceptance-tests' = 'failure' }; Expect = @{ 'deploy-staging' = 'skipped' } }
    'OWNER same-repo PR to master' = @{ Vars = (New-PrRunVars 'master' 'zarfld/IntelAvbFilter' 'OWNER'); Out = @{}; Expect = @{ 'acceptance-tests' = 'success'; 'deploy-staging' = 'success' } }
    'OWNER PR, unit fails'       = @{ Vars = (New-PrRunVars 'master' 'zarfld/IntelAvbFilter' 'OWNER'); Out = @{ 'unit-tests' = 'failure' }; Expect = @{ 'deploy-staging' = 'skipped' } }
    'collaborator same-repo PR'  = @{ Vars = (New-PrRunVars 'master' 'zarfld/IntelAvbFilter' 'COLLABORATOR'); Out = @{}; Expect = @{ 'acceptance-tests' = 'success'; 'deploy-staging' = 'skipped' } }
    'fork PR'                    = @{ Vars = (New-PrRunVars 'master' 'untrusted-fork/IntelAvbFilter' 'OWNER'); Out = @{}; Expect = @{ 'acceptance-tests' = 'success'; 'deploy-staging' = 'skipped' } }
    'OWNER PR to develop'        = @{ Vars = (New-PrRunVars 'develop' 'zarfld/IntelAvbFilter' 'OWNER'); Out = @{}; Expect = @{ 'deploy-staging' = 'skipped' } }
    'feature push'               = @{ Vars = (New-RunVars 'push' 'refs/heads/feature/x'); Out = @{}; Expect = @{ 'deploy-staging' = 'skipped' } }
}
foreach ($sn in $ciScen.Keys) {
    try { $r = Get-SimulatedResults $ciJobs $ciScen[$sn].Vars $ciScen[$sn].Out }
    catch { $simIssues += "ci ${sn}: $($_.Exception.Message)"; continue }
    foreach ($j in $ciScen[$sn].Expect.Keys) { if ($r[$j] -ne $ciScen[$sn].Expect[$j]) { $simIssues += "ci ${sn}: $j=$($r[$j]) (expected $($ciScen[$sn].Expect[$j]))" } }
}
tc_check 'TEST-HILTRUST-REAL-011-unit-integration-acceptance-chain-starts-only-after-authorized-ci-with-deploy-staging' ($simIssues.Count -eq 0) ($simIssues -join ' || ')

# ---------------------------------------------------------------------------------------------------------
# REAL-012: execute hil.yml's own scripts.  (a) authorize: python -I against a localhost fixture GitHub API (no
# network); (b) hil-acceptance verdict: python -I against fixture evidence directories.
# ---------------------------------------------------------------------------------------------------------
function Invoke-Py([string]$Script, [hashtable]$Env) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Python; $psi.Arguments = "-I `"$Script`""
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    foreach ($k in @($psi.EnvironmentVariables.Keys)) { if ($k -like 'GITHUB_*' -or $k -like 'HIL_*' -or $k -match '^(?i)(https?|all|no)_proxy$') { $psi.EnvironmentVariables.Remove($k) } }
    $psi.EnvironmentVariables['NO_PROXY'] = '*'
    foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = [string]$Env[$k] }
    $p = [System.Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(60000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT' } }
    return @{ Exit = $p.ExitCode; Out = ($o.Result + "`n" + $e.Result) }
}
$azRunText = if ($null -ne $hilJobs['authorize']) { "$(@($hilJobs['authorize']['steps'])[0]['run'])" } else { '' }
$accStep = @(if ($null -ne $hilJobs['hil-acceptance']) { @($hilJobs['hil-acceptance']['steps']) | Where-Object { "$($_['name'])" -like 'Hardware acceptance verdict*' } })
$x12 = @()
$srv = $null
try {
    # (a) authorization
    $azPy = Join-Path $script:Tmp 'authz.py'; [System.IO.File]::WriteAllText($azPy, ($azRunText -replace "`r`n", "`n"))
    $srvPy = Join-Path $script:Tmp 'fixture_api.py'
    $routesFile = Join-Path $script:Tmp 'routes.json'
    [System.IO.File]::WriteAllText($routesFile, '{}')
    [System.IO.File]::WriteAllText($srvPy, @'
import json, sys, http.server
ROUTES = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(ROUTES, encoding='utf-8') as fh:
            routes = json.load(fh)
        r = routes.get(self.path)
        if r is None:
            r = routes.get(self.path.split('?')[0])
        code, body = (404, {'message': 'Not Found'}) if r is None else (r.get('status', 200), r.get('body'))
        data = json.dumps(body).encode('utf-8')
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def log_message(self, *a):
        pass
srv = http.server.HTTPServer(('127.0.0.1', 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
'@)
    $spsi = New-Object System.Diagnostics.ProcessStartInfo
    $spsi.FileName = $Python; $spsi.Arguments = "-I `"$srvPy`" `"$routesFile`""
    $spsi.UseShellExecute = $false; $spsi.RedirectStandardOutput = $true; $spsi.RedirectStandardError = $true
    $srv = [System.Diagnostics.Process]::Start($spsi)
    $port = $srv.StandardOutput.ReadLine()
    if ($port -notmatch '^\d+$') { throw "fixture API did not start: $port" }
    $api = "http://127.0.0.1:$port"
    $sha = '0123456789abcdef0123456789abcdef01234567'; $rid = 4242; $RepoName = 'zarfld/IntelAvbFilter'
    function New-AzState {
        $wr = [ordered]@{ id = $rid; run_attempt = 1; head_sha = $sha; event = 'push'; head_branch = 'master'; status = 'completed'; conclusion = 'success'
                          path = $ciRel; name = 'CI - Standards Compliance & Quality Gates'; repository = [ordered]@{ full_name = $RepoName }; head_repository = [ordered]@{ full_name = $RepoName } }
        $run = [ordered]@{}; foreach ($k in $wr.Keys) { $run[$k] = $wr[$k] }
        $run['repository'] = [ordered]@{ full_name = $RepoName }; $run['head_repository'] = [ordered]@{ full_name = $RepoName }
        return @{ Action = 'completed'; Wr = $wr; Run = $run; RunStatus = 200; Protected = $true; Tip = $sha; Compare = $null; Paged = $false
                  Jobs = @([ordered]@{ name = 'Unit Tests (windows-latest, Debug)'; status = 'completed'; conclusion = 'success'; head_sha = $sha; run_id = $rid; run_attempt = 1 },
                           [ordered]@{ name = "$DeployName (Debug)"; status = 'completed'; conclusion = 'success'; head_sha = $sha; run_id = $rid; run_attempt = 1 },
                           [ordered]@{ name = "$DeployName (Release)"; status = 'completed'; conclusion = 'success'; head_sha = $sha; run_id = $rid; run_attempt = 1 })
                  Env = @{ GITHUB_REPOSITORY = $RepoName; GITHUB_EVENT_NAME = 'workflow_run'; GITHUB_RUN_ATTEMPT = '1' } }
    }
    # Pre-merge: CI of the same-repository PR #344 (head feature/x at $sha), OWNER-authored, open, into master; the
    # master tip is an ancestor of the head (compare head...tip 'behind': nothing on master the PR lacks).
    $prNo = 344; $prTip = ('a1' * 20)
    function New-PrAzState {
        $s = New-AzState
        foreach ($o in $s.Wr, $s.Run) { $o['event'] = 'pull_request'; $o['head_branch'] = 'feature/x'; $o['pull_requests'] = @([ordered]@{ number = $prNo; head = [ordered]@{ sha = $sha; ref = 'feature/x' }; base = [ordered]@{ ref = 'master' } }) }
        $s.Pr = [ordered]@{ number = $prNo; state = 'open'; author_association = 'OWNER'
                            head = [ordered]@{ sha = $sha; ref = 'feature/x'; repo = [ordered]@{ full_name = $RepoName } }
                            base = [ordered]@{ ref = 'master'; repo = [ordered]@{ full_name = $RepoName } } }
        $s.PrStatus = 200; $s.Tip = $prTip
        $s.Compare = @{ status = 'behind'; ahead_by = 0; behind_by = 3; commits = @(); files = @() }
        return $s
    }
    $both = { param($s, $k, $v) $s.Wr[$k] = $v; $s.Run[$k] = $v }
    $azCases = [ordered]@{
        'all checks pass'                 = @{ Mod = {}; Allow = $true }
        'deploy-staging on jobs page 2'   = @{ Mod = { param($s) $s.Paged = $true }; Allow = $true }
        'upstream CI failed'              = @{ Mod = { param($s) & $both $s 'conclusion' 'failure' }; Why = "conclusion is 'failure'" }
        'deploy-staging skipped'          = @{ Mod = { param($s) $s.Jobs[1].conclusion = 'skipped' }; Why = 'skipped is not enough' }
        'deploy-staging failed'           = @{ Mod = { param($s) $s.Jobs[1].conclusion = 'failure' }; Why = "conclusion='failure'" }
        'deploy-staging still running'    = @{ Mod = { param($s) $s.Jobs[1].status = 'in_progress'; $s.Jobs[1].conclusion = $null }; Why = "status='in_progress'" }
        'deploy-staging absent'           = @{ Mod = { param($s) $s.Jobs = @($s.Jobs[0]) }; Why = '0 jobs named' }
        'deploy-staging of another SHA'   = @{ Mod = { param($s) $s.Jobs[1].head_sha = ('e' * 40) }; Why = '(Debug) belongs to' }
        'only the Debug staging leg ran'  = @{ Mod = { param($s) $s.Jobs = @($s.Jobs[0], $s.Jobs[1]) }; Why = "0 jobs named '$DeployName (Release)'" }
        'Release staging leg failed'      = @{ Mod = { param($s) $s.Jobs[2].conclusion = 'failure' }; Why = "(Release) status='completed' conclusion='failure'" }
        'unsuffixed legacy staging job'   = @{ Mod = { param($s) $s.Jobs = @($s.Jobs[0], [ordered]@{ name = $DeployName; status = 'completed'; conclusion = 'success'; head_sha = $sha; run_id = $rid; run_attempt = 1 }) }; Why = '0 jobs named' }
        'upstream pull request without PR linkage' = @{ Mod = { param($s) & $both $s 'event' 'pull_request' }; Why = 'exactly 1 required' }
        # ---- pre-merge: same-repository pull request CI ----
        'PR: OWNER, open, into master, up to date' = @{ Pr = $true; Mod = {}; Allow = $true; Mode = 'pull_request' }
        'PR: staging legs on jobs page 2'          = @{ Pr = $true; Mod = { param($s) $s.Paged = $true }; Allow = $true; Mode = 'pull_request' }
        'PR: master ahead only by README bot commits' = @{ Pr = $true; Mod = { param($s) $s.Compare = @{ status = 'diverged'; ahead_by = 1; behind_by = 3; commits = @(@{ sha = ('b0' * 20) }); files = @(@{ filename = 'README.md'; status = 'modified' }) } }; Allow = $true; Mode = 'pull_request' }
        'PR: master tip is the PR head'            = @{ Pr = $true; Mod = { param($s) $s.Tip = $sha; $s.Compare = $null }; Allow = $true; Mode = 'pull_request' }
        'PR: CI failed'                            = @{ Pr = $true; Mod = { param($s) & $both $s 'conclusion' 'failure' }; Why = "conclusion is 'failure'" }
        'PR: Debug staging skipped'                = @{ Pr = $true; Mod = { param($s) $s.Jobs[1].conclusion = 'skipped' }; Why = 'skipped is not enough' }
        'PR: Release staging failed'               = @{ Pr = $true; Mod = { param($s) $s.Jobs[2].conclusion = 'failure' }; Why = "(Release) status='completed' conclusion='failure'" }
        'PR: staging absent'                       = @{ Pr = $true; Mod = { param($s) $s.Jobs = @($s.Jobs[0]) }; Why = '0 jobs named' }
        'PR: staging built another commit (merge ref)' = @{ Pr = $true; Mod = { param($s) $s.Jobs[1].head_sha = ('e' * 40) }; Why = '(Debug) belongs to' }
        'PR: fork head repository (event)'         = @{ Pr = $true; Mod = { param($s) $s.Wr.head_repository.full_name = 'untrusted-fork/IntelAvbFilter' }; Why = 'head_repository.full_name' }
        'PR: fork head repository (API PR)'        = @{ Pr = $true; Mod = { param($s) $s.Pr.head.repo.full_name = 'untrusted-fork/IntelAvbFilter' }; Why = 'head repository' }
        'PR: COLLABORATOR author'                  = @{ Pr = $true; Mod = { param($s) $s.Pr.author_association = 'COLLABORATOR' }; Why = 'OWNER-only' }
        'PR: MEMBER author'                        = @{ Pr = $true; Mod = { param($s) $s.Pr.author_association = 'MEMBER' }; Why = 'OWNER-only' }
        'PR: author association missing'           = @{ Pr = $true; Mod = { param($s) $s.Pr.Remove('author_association') }; Why = 'OWNER-only' }
        'PR: head moved after CI (stale head)'     = @{ Pr = $true; Mod = { param($s) $s.Pr.head.sha = ('e' * 40) }; Why = 'is not the CI run head' }
        'PR: head branch differs from CI run'      = @{ Pr = $true; Mod = { param($s) $s.Pr.head.ref = 'feature/y' }; Why = 'head branch' }
        'PR: closed'                               = @{ Pr = $true; Mod = { param($s) $s.Pr.state = 'closed' }; Why = "state 'closed'" }
        'PR: targets develop'                      = @{ Pr = $true; Mod = { param($s) $s.Pr.base.ref = 'develop' }; Why = 'not zarfld/IntelAvbFilter:master' }
        'PR: base in another repository'           = @{ Pr = $true; Mod = { param($s) $s.Pr.base.repo.full_name = 'untrusted-fork/IntelAvbFilter' }; Why = 'not zarfld/IntelAvbFilter:master' }
        'PR: two linked pull requests'             = @{ Pr = $true; Mod = { param($s) foreach ($o in $s.Wr, $s.Run) { $o['pull_requests'] = @($o['pull_requests'][0], [ordered]@{ number = 345 }) } }; Why = 'exactly 1 required' }
        'PR: API run links another pull request'   = @{ Pr = $true; Mod = { param($s) $s.Run['pull_requests'] = @([ordered]@{ number = 345 }) }; Why = 'API run pull_requests' }
        'PR: behind master by a code change'       = @{ Pr = $true; Mod = { param($s) $s.Compare = @{ status = 'diverged'; ahead_by = 2; behind_by = 3; commits = @(@{ sha = ('c' * 40) }, @{ sha = ('d' * 40) }); files = @(@{ filename = 'README.md' }, @{ filename = 'src/filter.c' }) } }; Why = 'is not up to date with master' }
        'PR: behind master, README renamed from code' = @{ Pr = $true; Mod = { param($s) $s.Compare = @{ status = 'ahead'; ahead_by = 1; behind_by = 0; commits = @(@{ sha = ('d' * 40) }); files = @(@{ filename = 'README.md'; previous_filename = 'src/filter.c' }) } }; Why = 'src/filter.c' }
        'PR: behind master, incomplete compare'    = @{ Pr = $true; Mod = { param($s) $s.Compare = @{ status = 'diverged'; ahead_by = 3; behind_by = 1; commits = @(@{ sha = ('d' * 40) }); files = @(@{ filename = 'README.md' }) } }; Why = 'incomplete compare' }
        'PR: master tip unreadable'                = @{ Pr = $true; Mod = { param($s) $s.Tip = $null; $s.Compare = $null }; Why = 'is unreadable' }
        'PR: master not protected'                 = @{ Pr = $true; Mod = { param($s) $s.Protected = $false }; Why = 'not a protected branch' }
        'PR: pulls API error'                      = @{ Pr = $true; Mod = { param($s) $s.PrStatus = 500 }; Why = 'authorization error' }
        'PR: API head_sha differs (wrong SHA)'     = @{ Pr = $true; Mod = { param($s) $s.Run.head_sha = ('f' * 40) }; Why = 'API run head_sha' }
        'PR: HIL re-run (attempt 2)'               = @{ Pr = $true; Mod = { param($s) $s.Env.GITHUB_RUN_ATTEMPT = '2' }; Why = 'HIL re-run' }
        'fork PR from its master'         = @{ Mod = { param($s) & $both $s 'event' 'pull_request'; $s.Wr.head_repository.full_name = 'untrusted-fork/IntelAvbFilter' }; Why = 'head_repository.full_name' }
        'feature branch push'             = @{ Mod = { param($s) & $both $s 'head_branch' 'feature/x' }; Why = "head_branch is 'feature/x'" }
        'tag push'                        = @{ Mod = { param($s) & $both $s 'head_branch' 'v1.0.0' }; Why = "head_branch is 'v1.0.0'" }
        'foreign repository'              = @{ Mod = { param($s) $s.Env.GITHUB_REPOSITORY = 'untrusted-fork/IntelAvbFilter'; $s.Wr.repository.full_name = 'untrusted-fork/IntelAvbFilter' }; Why = "repository 'untrusted-fork/IntelAvbFilter'" }
        'other workflow with the CI name' = @{ Mod = { param($s) & $both $s 'path' '.github/workflows/evil.yml' }; Why = "path is '.github/workflows/evil.yml'" }
        'API head_sha differs (wrong SHA)' = @{ Mod = { param($s) $s.Run.head_sha = ('f' * 40) }; Why = 'API run head_sha' }
        'stale attempt (CI re-run)'       = @{ Mod = { param($s) $s.Run.run_attempt = 2 }; Why = 'API run run_attempt' }
        'master not protected'            = @{ Mod = { param($s) $s.Protected = $false }; Why = 'not a protected branch' }
        'interleaving 1: README bot commit landed before authorize' = @{ Mod = { param($s) $s.Tip = ('b0' * 20); $s.Compare = @{ status = 'ahead'; ahead_by = 1; commits = @(@{ sha = ('b0' * 20) }); files = @(@{ filename = 'README.md'; status = 'modified' }) } }; Allow = $true }
        'interleaving 2: README bot commit lands after authorize' = @{ Mod = { param($s) $s.Tip = $sha }; Allow = $true }
        'two metadata-only commits on top' = @{ Mod = { param($s) $s.Tip = ('b1' * 20); $s.Compare = @{ status = 'ahead'; ahead_by = 2; commits = @(@{ sha = ('b0' * 20) }, @{ sha = ('b1' * 20) }); files = @(@{ filename = 'README.md'; status = 'modified' }) } }; Allow = $true }
        'superseded by unauthorized code'  = @{ Mod = { param($s) $s.Tip = ('d' * 40); $s.Compare = @{ status = 'ahead'; ahead_by = 2; commits = @(@{ sha = ('c' * 40) }, @{ sha = ('d' * 40) }); files = @(@{ filename = 'README.md'; status = 'modified' }, @{ filename = 'src/filter.c'; status = 'modified' }) } }; Why = 'superseded on master by a non-metadata change' }
        'bot-authored workflow change'     = @{ Mod = { param($s) $s.Tip = ('d' * 40); $s.Compare = @{ status = 'ahead'; ahead_by = 1; commits = @(@{ sha = ('d' * 40); author = @{ login = 'github-actions[bot]' } }); files = @(@{ filename = '.github/workflows/hil.yml'; status = 'modified' }) } }; Why = '.github/workflows/hil.yml' }
        'README renamed from a code file'  = @{ Mod = { param($s) $s.Tip = ('d' * 40); $s.Compare = @{ status = 'ahead'; ahead_by = 1; commits = @(@{ sha = ('d' * 40) }); files = @(@{ filename = 'README.md'; previous_filename = 'src/filter.c'; status = 'renamed' }) } }; Why = 'src/filter.c' }
        'head_sha not an ancestor of the tip (force push)' = @{ Mod = { param($s) $s.Tip = ('d' * 40); $s.Compare = @{ status = 'diverged'; ahead_by = 1; commits = @(@{ sha = ('d' * 40) }); files = @() } }; Why = 'is not an ancestor of the master tip' }
        'incomplete compare'               = @{ Mod = { param($s) $s.Tip = ('d' * 40); $s.Compare = @{ status = 'ahead'; ahead_by = 3; commits = @(@{ sha = ('d' * 40) }); files = @(@{ filename = 'README.md' }) } }; Why = 'incomplete compare' }
        'master tip unreadable'            = @{ Mod = { param($s) $s.Tip = $null }; Why = 'is unreadable' }
        'staging success carried over from attempt 1 into attempt 2' = @{ Mod = { param($s) & $both $s 'run_attempt' 2 }; Why = '0 jobs named' }
        'attempt 2 with its own staging jobs' = @{ Mod = { param($s) & $both $s 'run_attempt' 2; $s.Jobs[1].run_attempt = 2; $s.Jobs[2].run_attempt = 2 }; Allow = $true }
        'attempt 2 lists a failed attempt-1 staging and a successful attempt-2 staging' = @{ Mod = { param($s) & $both $s 'run_attempt' 2; $s.Jobs[0] = [ordered]@{ name = "$DeployName (Debug)"; status = 'completed'; conclusion = 'failure'; head_sha = $sha; run_id = $rid; run_attempt = 1 }; $s.Jobs[1].run_attempt = 2; $s.Jobs[2].run_attempt = 2 }; Allow = $true }
        'staging job without run_attempt' = @{ Mod = { param($s) $s.Jobs[1].Remove('run_attempt') }; Why = '0 jobs named' }
        'HIL re-run (attempt 2)'          = @{ Mod = { param($s) $s.Env.GITHUB_RUN_ATTEMPT = '2' }; Why = 'HIL re-run' }
        'API error'                       = @{ Mod = { param($s) $s.RunStatus = 500 }; Why = 'authorization error' }
        'malformed head_sha'              = @{ Mod = { param($s) & $both $s 'head_sha' 'master' }; Why = '40-hex' }
        'workflow_run requested'          = @{ Mod = { param($s) $s.Action = 'requested' }; Why = "action 'requested'" }
        'not a workflow_run event'        = @{ Mod = { param($s) $s.Env.GITHUB_EVENT_NAME = 'workflow_dispatch' }; Why = 'is not workflow_run' }
    }
    $i = 0
    foreach ($n in $azCases.Keys) {
        $i++
        $s = if ($azCases[$n].ContainsKey('Pr')) { New-PrAzState } else { New-AzState }
        & $azCases[$n].Mod $s
        $base = "/repos/$RepoName/actions/runs/$rid"
        $routes = [ordered]@{}
        $routes[$base] = @{ status = $s.RunStatus; body = $s.Run }
        if ($s.Paged) {
            $filler = @(1..100 | ForEach-Object { [ordered]@{ name = "filler $_"; status = 'completed'; conclusion = 'success'; head_sha = $sha; run_id = $rid } })
            $routes["$base/attempts/$($s.Wr.run_attempt)/jobs?per_page=100&page=1"] = @{ body = [ordered]@{ total_count = 102; jobs = $filler } }
            $routes["$base/attempts/$($s.Wr.run_attempt)/jobs?per_page=100&page=2"] = @{ body = [ordered]@{ total_count = 102; jobs = @($s.Jobs[1], $s.Jobs[2]) } }
        } else {
            $routes["$base/attempts/$($s.Wr.run_attempt)/jobs?per_page=100&page=1"] = @{ body = [ordered]@{ total_count = @($s.Jobs).Count; jobs = @($s.Jobs) } }
        }
        $routes["/repos/$RepoName/branches/master"] = @{ body = @{ protected = $s.Protected; commit = @{ sha = $s.Tip } } }
        if ($null -ne $s.Compare) { $routes["/repos/$RepoName/compare/$sha...$($s.Tip)"] = @{ body = $s.Compare } }
        if ($s.ContainsKey('Pr')) { $routes["/repos/$RepoName/pulls/$prNo"] = @{ status = $s.PrStatus; body = $s.Pr } }
        [System.IO.File]::WriteAllText($routesFile, ($routes | ConvertTo-Json -Depth 12))
        $evFile = Join-Path $script:Tmp "event_$i.json"; $outFile = Join-Path $script:Tmp "out_$i.txt"; $sumFile = Join-Path $script:Tmp "sum_$i.md"
        [System.IO.File]::WriteAllText($evFile, ([ordered]@{ action = $s.Action; workflow_run = $s.Wr } | ConvertTo-Json -Depth 12))
        $envs = @{ GITHUB_API_URL = $api; GITHUB_EVENT_PATH = $evFile; GITHUB_OUTPUT = $outFile; GITHUB_STEP_SUMMARY = $sumFile; GH_TOKEN = 'offline-test-token' }
        foreach ($k in $s.Env.Keys) { $envs[$k] = $s.Env[$k] }
        $r = Invoke-Py $azPy $envs
        $outTxt = if (Test-Path -LiteralPath $outFile) { Get-Content -LiteralPath $outFile -Raw } else { '' }
        if ($azCases[$n].ContainsKey('Allow')) {
            $wantMode = if ($azCases[$n].ContainsKey('Mode')) { $azCases[$n].Mode } else { 'push' }
            $wantPr = if ($wantMode -eq 'pull_request') { "$prNo" } else { '' }
            if ($r.Exit -ne 0 -or $outTxt -notmatch 'authorized=true' -or $outTxt -notmatch "head_sha=$sha" -or $outTxt -notmatch "upstream_run_id=$rid" -or
                $outTxt -notmatch "(?m)^mode=$wantMode\r?$" -or $outTxt -notmatch "(?m)^pr_number=$wantPr\r?$" -or $outTxt -notmatch '(?m)^deny_reasons=\r?$') { $x12 += "authorize '$n': expected GRANTED ($wantMode $wantPr), exit $($r.Exit): $(($r.Out + $outTxt) -replace '\s+', ' ')" }
        } else {
            if ($r.Exit -ne 1 -or $outTxt -notmatch 'authorized=false' -or $outTxt -match 'head_sha=[0-9a-f]' -or $outTxt -notmatch '(?m)^mode=\r?$' -or
                $outTxt -notmatch '(?m)^deny_reasons=\S' -or $r.Out.IndexOf($azCases[$n].Why) -lt 0) { $x12 += "authorize '$n': expected DENIED with '$($azCases[$n].Why)', exit $($r.Exit): $(($r.Out + $outTxt) -replace '\s+', ' ')" }
        }
    }

    # (a2) staged-package identification: both packages of exactly the authorized upstream run, identity from the
    # package manifests, staged SHA256 computed from each .sys.
    $stStep = @(@($hilJobs['authorize']['steps']) | Where-Object { "$($_['id'])" -eq 'staged' })
    $dlSteps = @(@($hilJobs['authorize']['steps']) | Where-Object { "$($_['uses'])" -match '^actions/download-artifact@' })
    $dlNames = @($dlSteps | ForEach-Object { "$($_['with']['name'])" } | Sort-Object)
    if (($dlNames -join ',') -ne 'intel-avb-filter-driver-debug,intel-avb-filter-driver-release' -or
        @($dlSteps | Where-Object { "$($_['with']['run-id'])" -ne '${{ steps.authz.outputs.upstream_run_id }}' }).Count -gt 0) { $x12 += 'authorize does not download both staging packages of exactly the authorized upstream run' }
    $upSteps = @(@($hilJobs['authorize']['steps']) | Where-Object { "$($_['uses'])" -match '^actions/upload-artifact@' })
    if ((@($upSteps | ForEach-Object { "$($_['with']['name'])" } | Sort-Object) -join ',') -ne 'hil-staged-Debug,hil-staged-Release' -or
        [array]::IndexOf(@($hilJobs['authorize']['steps']), $stStep[0]) -gt [array]::IndexOf(@($hilJobs['authorize']['steps']), $upSteps[0])) { $x12 += 'authorize must hand over hil-staged-Debug/-Release only after the identification step' }
    if ($stStep.Count -ne 1) { $x12 += 'authorize has no staged-package identification step' }
    else {
        $stPy = Join-Path $script:Tmp 'staged.py'; [System.IO.File]::WriteAllText($stPy, ("$($stStep[0]['run'])" -replace "`r`n", "`n"))
        function New-StagedDir([string]$Root, [string]$Cfg, [hashtable]$Over = @{}, [string[]]$Extra = @()) {
            $d = Join-Path $Root "staged-$Cfg"; New-Item -ItemType Directory -Path $d -Force | Out-Null
            foreach ($f in 'IntelAvbFilter.inf', 'IntelAvbFilter.sys', 'intelavbfilter.cat', 'IntelAvbFilter.man') { [System.IO.File]::WriteAllText((Join-Path $d $f), "$Cfg-$f") }
            foreach ($f in $Extra) { [System.IO.File]::WriteAllText((Join-Path $d $f), 'x') }
            $h = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes("$Cfg-IntelAvbFilter.sys"))).Replace('-', '')
            $m = [ordered]@{ schema = 'avb-driver-package/1'; configuration = $Cfg; sourceRevision = $sha; repository = 'zarfld/IntelAvbFilter'; runId = "$rid"; runAttempt = '1'; driverSha256 = $h }
            foreach ($k in $Over.Keys) { $m[$k] = $Over[$k] }
            [System.IO.File]::WriteAllText((Join-Path $d 'avb-driver-package.json'), ($m | ConvertTo-Json))
            return $h
        }
        $stCases = [ordered]@{
            'both packages of the authorized run'   = @{ D = @{}; R = @{}; Allow = $true }
            'Debug package of another run'          = @{ D = @{ runId = '4241' }; R = @{}; Why = "Debug manifest runId='4241'" }
            'Release package of another attempt'    = @{ D = @{}; R = @{ runAttempt = '2' }; Why = "Release manifest runAttempt='2'" }
            'package of another revision'           = @{ D = @{ sourceRevision = ('b' * 40) }; R = @{}; Why = 'Debug manifest sourceRevision=' }
            'configurations swapped'                = @{ D = @{ configuration = 'Release' }; R = @{}; Why = "Debug manifest configuration='Release'" }
            'foreign repository'                    = @{ D = @{}; R = @{ repository = 'untrusted-fork/IntelAvbFilter' }; Why = 'Release manifest repository=' }
            'driver differs from its manifest'      = @{ D = @{ driverSha256 = ('E' * 64) }; R = @{}; Why = 'Debug driver SHA256' }
            'extra file smuggled into the package'  = @{ D = @{}; R = @{}; RExtra = @('evil.dll'); Why = 'Release package content' }
            'Release package missing'               = @{ D = @{}; R = $null; Why = 'Release package content' }
            'authorization step denied'             = @{ D = @{}; R = @{}; Pre = ''; Why = 'did not grant' }
        }
        $q = 0
        foreach ($n in $stCases.Keys) {
            $q++; $rt = Join-Path $script:Tmp "stagedroot_$q"; New-Item -ItemType Directory -Path $rt -Force | Out-Null
            $c = $stCases[$n]
            $hd = New-StagedDir $rt 'Debug' $c.D
            $hr = if ($null -ne $c.R) { New-StagedDir $rt 'Release' $c.R $(if ($c.ContainsKey('RExtra')) { $c.RExtra } else { @() }) } else { '' }
            $outFile = Join-Path $script:Tmp "staged_out_$q.txt"
            $r = Invoke-Py $stPy @{ PRE_AUTHORIZED = $(if ($c.ContainsKey('Pre')) { $c.Pre } else { 'true' }); HEAD_SHA = $sha; UP_RUN = "$rid"; UP_ATTEMPT = '1'; RUNNER_TEMP = $rt; GITHUB_OUTPUT = $outFile }
            $outTxt = if (Test-Path -LiteralPath $outFile) { (Get-Content -LiteralPath $outFile -Raw) -replace "`r", '' } else { '' }
            if ($c.ContainsKey('Allow')) {
                if ($r.Exit -ne 0 -or $outTxt -ne "authorized=true`nstaged_debug_sha256=$hd`nstaged_release_sha256=$hr`ndeny_reasons=`n") { $x12 += "staged '$n': expected GRANTED, exit $($r.Exit), output '$($outTxt -replace '\s+', ' ')' $($r.Out -replace '\s+', ' ')" }
            } elseif ($r.Exit -ne 1 -or $outTxt -notmatch "^authorized=false`nstaged_debug_sha256=`nstaged_release_sha256=`ndeny_reasons=\S[^`n]*`n$" -or $outTxt.IndexOf($c.Why) -lt 0 -or $r.Out.IndexOf($c.Why) -lt 0) {
                $x12 += "staged '$n': expected DENIED '$($c.Why)', exit $($r.Exit), output '$($outTxt -replace '\s+', ' ')' $($r.Out -replace '\s+', ' ')"
            }
        }
    }

    # (b) acceptance verdict over fixture evidence (per configuration: deployment + identity + 3 suites)
    if ($accStep.Count -ne 1) { $x12 += "hil-acceptance has $($accStep.Count) verdict step(s)" }
    else {
        $accPy = Join-Path $script:Tmp 'accept.py'; [System.IO.File]::WriteAllText($accPy, ("$($accStep[0]['run'])" -replace "`r`n", "`n"))
        $junitPass = '<?xml version="1.0" encoding="utf-8"?><testsuites><testsuite name="s"><testcase name="TC-A-001: ok"/><testcase name="TC-S-001: link down"><skipped/></testcase></testsuite></testsuites>'
        $junitFail = '<?xml version="1.0" encoding="utf-8"?><testsuites><testsuite name="s"><testcase name="TC-A-001: ok"/><testcase name="TC-B-001: bad"><failure message="x"/></testcase></testsuite></testsuites>'
        $junitSkip = '<?xml version="1.0" encoding="utf-8"?><testsuites><testsuite name="s"><testcase name="TC-S-001: link down"><skipped/></testcase></testsuite></testsuites>'
        # Runner output for a declared coverage gap (required test NOT executed): a failing BLOCKED case, overall INCOMPLETE.
        $junitGap  = '<?xml version="1.0" encoding="utf-8"?><testsuites><testsuite name="s"><testcase name="TC-A-001: ok"/><testcase name="TC-HIL-COVERAGE-GAP-001: test_x NOT EXECUTED by automatic HIL"><failure message="x"/></testcase></testsuite></testsuites>'
        $junitOldGap = '<?xml version="1.0" encoding="utf-8"?><testsuites><testsuite name="s"><testcase name="TC-A-001: ok"/><testcase name="TC-HIL-COVERAGE-GAP-001: test_x excluded"><skipped/></testcase></testsuite></testsuites>'
        $bom = New-Object System.Text.UTF8Encoding($true)
        $stagedOf = @{ Debug = ('A' * 64); Release = ('B' * 64) }
        function Write-J([string]$F, $O) { [System.IO.File]::WriteAllText($F, ($O | ConvertTo-Json -Depth 6), $bom) }
        function New-Evidence([string]$Root) {
            foreach ($cfg in 'Debug', 'Release') {
                $b = Join-Path $Root "hil-evidence-$cfg"; New-Item -ItemType Directory -Path $b -Force | Out-Null
                Write-J (Join-Path $b 'deployment.json') ([ordered]@{ schema = 'avb-hil-deployment/1'; configuration = $cfg; verdict = 'DEPLOYED'; reason = 'ok'; crashEvidence = [ordered]@{ classification = 'NONE' } })
                Write-J (Join-Path $b 'hil-run-identity.json') ([ordered]@{ runId = '777'; runAttempt = '1'; sha = $sha; headRevision = $sha; upstreamRunId = "$rid"; upstreamRunAttempt = '1'
                    job = 'hil'; configuration = $cfg; deploymentVerdict = 'DEPLOYED'; stagedDriverSha256 = $stagedOf[$cfg]; installedDriverSha256 = $stagedOf[$cfg]
                    imagePathSha256 = $stagedOf[$cfg]; runningImageEvidence = 'reloaded during this deployment' })
                foreach ($su in 'HardwareUnit', 'HardwareIntegration') {
                    $sd = Join-Path $b $su; New-Item -ItemType Directory -Path $sd -Force | Out-Null
                    [System.IO.File]::WriteAllText((Join-Path $sd "junit-$su-$cfg-20261021.xml"), $junitPass)
                    [System.IO.File]::WriteAllText((Join-Path $sd 'traceability-summary-20261021.md'), '| Requirement |')
                    Write-J (Join-Path $sd "results-$su-$cfg-20261021_120000_000.json") ([ordered]@{ schema = 'avb-runner-results/1'; evidenceClass = 'ci'; provenanceEnforced = $true; executedCount = 3; overall = 'PASSED'; counts = @{ PASSED = 3 } })
                }
            }
        }
        function Set-J([string]$Root, [string]$Rel, [string]$Key, $Value) { $f = Join-Path $Root $Rel; $o = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json; $o.$Key = $Value; Write-J $f $o }
        $acCases = [ordered]@{
            'complete current-run evidence, both configurations' = @{ Mod = {}; Exit = 0 }
            'previous run crashed (reported, attributed, not gated)' = @{ Mod = { param($r) Set-J $r 'hil-evidence-Debug\deployment.json' 'crashEvidence' ([ordered]@{ classification = 'PREVIOUS_RUN_CRASHED' }) }; Exit = 0; Out = 'previous HIL run crashed the machine' }
            'matrix failed despite complete bundles'                   = @{ Mod = {}; Matrix = 'failure'; Exit = 1; Why = "hil matrix result is 'failure'" }
            'matrix skipped despite complete bundles'                = @{ Mod = {}; Matrix = 'skipped'; Exit = 1; Why = "hil matrix result is 'skipped'" }
            'deployment failed: zero tests, not executed' = @{ Mod = { param($r) Set-J $r 'hil-evidence-Release\deployment.json' 'verdict' 'DEPLOY_FAILED' }; Exit = 1; Why = 'HIL acceptance: HIL_NOT_EXECUTED' }
            'machine needed the operator'        = @{ Mod = { param($r) Set-J $r 'hil-evidence-Debug\deployment.json' 'verdict' 'NEEDS_OPERATOR' }; Exit = 1; Why = 'Debug: deployment NEEDS_OPERATOR' }
            'no deployment record'               = @{ Mod = { param($r) Remove-Item (Join-Path $r 'hil-evidence-Debug\deployment.json') -Force }; Exit = 1; Why = 'no deployment record' }
            'bundle missing'                     = @{ Mod = { param($r) Remove-Item (Join-Path $r 'hil-evidence-Release') -Recurse -Force }; Exit = 1; Why = 'HIL acceptance: HIL_NOT_EXECUTED' }
            # HIL run 51272118695: the Release runner lost communication during HardwareUnit after a verified deployment, so its
            # upload never ran.  A missing bundle says nothing about the deployment: the reason names the missing evidence and
            # never claims the staged driver was not deployed.  The verdict stays HIL_NOT_EXECUTED (#592 F1).
            'leg lost before its upload'         = @{ Mod = { param($r) Remove-Item (Join-Path $r 'hil-evidence-Release') -Recurse -Force }; Matrix = 'failure'; Exit = 1
                                                      Why = 'Release: no HIL evidence uploaded'; NotOut = 'never deployed'; Verdict = 'HIL_NOT_EXECUTED' }
            'suite never completed'              = @{ Mod = { param($r) Remove-Item (Join-Path $r 'hil-evidence-Debug\HardwareIntegration\results-HardwareIntegration-Debug-20261021_120000_000.json') -Force }; Exit = 1; Why = 'suite not executed to completion' }
            'suite executed nothing'             = @{ Mod = { param($r) Set-J $r 'hil-evidence-Release\HardwareUnit\results-HardwareUnit-Release-20261021_120000_000.json' 'executedCount' 0 }; Exit = 1; Why = 'no test executed' }
            'failing JUnit'                      = @{ Mod = { param($r) [System.IO.File]::WriteAllText((Join-Path $r 'hil-evidence-Release\HardwareUnit\junit-HardwareUnit-Release-20261021.xml'), $junitFail) }; Exit = 1; Why = '1 failed' }
            'skip-only JUnit'                    = @{ Mod = { param($r) [System.IO.File]::WriteAllText((Join-Path $r 'hil-evidence-Debug\HardwareIntegration\junit-HardwareIntegration-Debug-20261021.xml'), $junitSkip) }; Exit = 1; Why = '0 passed' }
            'coverage gap: required test not executed' = @{ Mod = { param($r) [System.IO.File]::WriteAllText((Join-Path $r 'hil-evidence-Debug\HardwareUnit\junit-HardwareUnit-Debug-20261021.xml'), $junitGap)
                                                                   $f = 'hil-evidence-Debug\HardwareUnit\results-HardwareUnit-Debug-20261021_120000_000.json'
                                                                   Set-J $r $f 'overall' 'INCOMPLETE'; Set-J $r $f 'counts' @{ PASSED = 3; 'COVERAGE-GAP' = 1 } }; Exit = 1; Why = 'HIL acceptance: INCOMPLETE' }
            'coverage gap reported as a skip (pre-P0 runner)' = @{ Mod = { param($r) [System.IO.File]::WriteAllText((Join-Path $r 'hil-evidence-Release\HardwareIntegration\junit-HardwareIntegration-Release-20261021.xml'), $junitOldGap) }; Exit = 1; Why = 'required test(s) NOT EXECUTED' }
            'HardwareIntegration never ran'      = @{ Mod = { param($r) Remove-Item (Join-Path $r 'hil-evidence-Release\HardwareIntegration') -Recurse -Force }; Exit = 1; Why = 'Release HardwareIntegration: 0 JUnit' }
            'runner overall not PASSED'          = @{ Mod = { param($r) Set-J $r 'hil-evidence-Debug\HardwareIntegration\results-HardwareIntegration-Debug-20261021_120000_000.json' 'overall' 'NOT_VERIFIED' }; Exit = 1; Why = 'overall NOT_VERIFIED' }
            'leftover evidence of another run'   = @{ Mod = { param($r) Set-J $r 'hil-evidence-Debug\hil-run-identity.json' 'runId' '776' }; Exit = 1; Why = "runId='776'" }
            'evidence of another revision'       = @{ Mod = { param($r) Set-J $r 'hil-evidence-Release\hil-run-identity.json' 'sha' ('b' * 40) }; Exit = 1; Why = 'identity sha=' }
            'evidence of another CI run'         = @{ Mod = { param($r) Set-J $r 'hil-evidence-Debug\hil-run-identity.json' 'upstreamRunId' '4241' }; Exit = 1; Why = "upstreamRunId='4241'" }
            'Release bundle tested the Debug build' = @{ Mod = { param($r) Set-J $r 'hil-evidence-Release\hil-run-identity.json' 'stagedDriverSha256' $stagedOf['Debug'] }; Exit = 1; Why = 'stagedDriverSha256=' }
            'installed driver is not the staged build' = @{ Mod = { param($r) Set-J $r 'hil-evidence-Debug\hil-run-identity.json' 'installedDriverSha256' ('E' * 64) }; Exit = 1; Why = 'STAGED_BUILD_NOT_TESTED' }
            'service ImagePath file differs'     = @{ Mod = { param($r) Set-J $r 'hil-evidence-Release\hil-run-identity.json' 'imagePathSha256' ('D' * 64) }; Exit = 1; Why = 'ImagePath file=DDDD' }
            'machine rebooted during this run'   = @{ Mod = { param($r) Set-J $r 'hil-evidence-Release\deployment.json' 'crashEvidence' ([ordered]@{ classification = 'CURRENT_RUN_INTERRUPTED' }) }; Exit = 1; Why = 'results of this run are void' }
            'acceptance in a HIL re-run'         = @{ Mod = {}; Attempt = '2'; Exit = 1; Why = 'HIL re-run attempt' }
            # CI-HIL evidence only: a manual local diagnostic document (provenance reported, not enforced) is never acceptance.
            'results of a local diagnostic run'  = @{ Mod = { param($r) $f = 'hil-evidence-Release\HardwareIntegration\results-HardwareIntegration-Release-20261021_120000_000.json'
                                                                   Set-J $r $f 'evidenceClass' 'LOCAL_DIAGNOSTIC'; Set-J $r $f 'provenanceEnforced' $false }; Exit = 1; Why = "evidenceClass='LOCAL_DIAGNOSTIC'" }
            'provenance not enforced'            = @{ Mod = { param($r) Set-J $r 'hil-evidence-Debug\HardwareUnit\results-HardwareUnit-Debug-20261021_120000_000.json' 'provenanceEnforced' $false }; Exit = 1; Why = 'provenanceEnforced=False' }
            'traceability summary missing'       = @{ Mod = { param($r) Remove-Item (Join-Path $r 'hil-evidence-Debug\HardwareIntegration\traceability-summary-20261021.md') -Force }; Exit = 1; Why = '0 traceability summary file(s) for HardwareIntegration' }
            'stray JUnit outside a bundle'       = @{ Mod = { param($r) New-Item -ItemType Directory -Path (Join-Path $r 'stale\HardwareUnit') -Force | Out-Null; [System.IO.File]::WriteAllText((Join-Path $r 'stale\HardwareUnit\junit-HardwareUnit-Debug-20250101.xml'), $junitPass) }; Exit = 1; Why = 'outside an identified bundle' }
        }
        $k = 0
        foreach ($n in $acCases.Keys) {
            $k++
            $root = Join-Path $script:Tmp "evidence_$k"
            New-Evidence $root
            & $acCases[$n].Mod $root
            $c = $acCases[$n]
            $r = Invoke-Py $accPy @{ GITHUB_RUN_ID = '777'; HIL_HEAD_SHA = $sha; HIL_UPSTREAM_RUN_ID = "$rid"
                                    HIL_MATRIX = $(if ($c.ContainsKey('Matrix')) { $c.Matrix } else { 'success' })
                                    HIL_STAGED_DEBUG = $stagedOf['Debug']; HIL_STAGED_RELEASE = $stagedOf['Release']
                                    HIL_EVIDENCE_DIR = $root; GITHUB_STEP_SUMMARY = (Join-Path $script:Tmp "acc_$k.md"); GITHUB_OUTPUT = (Join-Path $script:Tmp "acc_out_$k.txt")
                                    GITHUB_RUN_ATTEMPT = $(if ($c.ContainsKey('Attempt')) { $c.Attempt } else { '1' }) }
            # The verdict is published as the job output the pre-merge gate consumes, identical to the summary verdict.
            $accOut = if (Test-Path -LiteralPath (Join-Path $script:Tmp "acc_out_$k.txt")) { (Get-Content -LiteralPath (Join-Path $script:Tmp "acc_out_$k.txt") -Raw) -replace "`r", '' } else { '' }
            $shown = if ($r.Out -match 'HIL acceptance: (\w+)') { $Matches[1] } else { '<none>' }
            if ($accOut -ne "verdict=$shown`n" -or ($c.Exit -eq 0) -ne ($shown -eq 'PASSED')) { $x12 += "acceptance '$n': output '$($accOut -replace '\s+', ' ')' does not publish exactly the verdict '$shown' (exit $($r.Exit))" }
            if ($r.Exit -ne $c.Exit -or ($c.Exit -ne 0 -and $r.Out.IndexOf($c.Why) -lt 0) -or ($c.Exit -eq 0 -and ($r.Out -notmatch 'HIL acceptance: PASSED' -or $r.Out.IndexOf('staged == installed == ImagePath file') -lt 0 -or ($c.ContainsKey('Out') -and $r.Out.IndexOf($c.Out) -lt 0)))) {
                $x12 += "acceptance '$n': exit $($r.Exit) (expected $($c.Exit)$(if ($c.Exit) { ", '$($c.Why)'" })): $($r.Out -replace '\s+', ' ')"
            }
            if ($c.ContainsKey('NotOut') -and $r.Out.IndexOf($c.NotOut) -ge 0) { $x12 += "acceptance '$n': output claims '$($c.NotOut)': $($r.Out -replace '\s+', ' ')" }
            if ($c.ContainsKey('Verdict') -and $shown -ne $c.Verdict) { $x12 += "acceptance '$n': verdict '$shown', expected '$($c.Verdict)'" }
        }
    }
} catch {
    $x12 += "REAL-012 harness error: $($_.Exception.Message)"
} finally {
    if ($null -ne $srv -and -not $srv.HasExited) { $srv.Kill() }
}
tc_check 'TEST-HILTRUST-REAL-012-authorization-requires-successful-master-or-owner-pr-ci-with-deploy-staging-and-acceptance-requires-current-run-evidence' ($x12.Count -eq 0) ($x12 -join ' || ')

# ---------------------------------------------------------------------------------------------------------
# REAL-017: the pre-merge gate (hil-gate).  (a) verdict: python -I against fixture job results; only a PASSED
# acceptance of both configurations for exactly the authorized PR head yields 'success', everything else 'failure'
# with a machine-readable reason (hil-gate-verdict.json).  (b) status: python -I against a localhost API that records
# the POST - the commit status 'HIL / pre-merge gate' is written on exactly that SHA; an invalid verdict posts nothing.
# ---------------------------------------------------------------------------------------------------------
$x17 = @()
$psrv = $null
try {
    $gateJob = $hilJobs['hil-gate']
    $gvStep = @(if ($null -ne $gateJob) { @($gateJob['steps']) | Where-Object { "$($_['id'])" -eq 'gate' } })
    $gsStep = @(if ($null -ne $gateJob) { @($gateJob['steps']) | Where-Object { "$($_['id'])" -eq 'post' } })
    if ($gvStep.Count -ne 1 -or $gsStep.Count -ne 1) { throw 'hil-gate has no verdict step (id gate) and status step (id post)' }
    $gPy = Join-Path $script:Tmp 'gate.py'; [System.IO.File]::WriteAllText($gPy, ("$($gvStep[0]['run'])" -replace "`r`n", "`n"))
    $pPy = Join-Path $script:Tmp 'post.py'; [System.IO.File]::WriteAllText($pPy, ("$($gsStep[0]['run'])" -replace "`r`n", "`n"))
    $gSha = '0123456789abcdef0123456789abcdef01234567'
    # The verdict step's inputs are exactly the job results and authorize/acceptance outputs named in its env.
    $gEnvWant = [ordered]@{ AZ_RESULT = '${{ needs.authorize.result }}'; AZ_AUTHORIZED = '${{ needs.authorize.outputs.authorized }}'; AZ_MODE = '${{ needs.authorize.outputs.mode }}'
        AZ_HEAD_SHA = '${{ needs.authorize.outputs.head_sha }}'; AZ_PR = '${{ needs.authorize.outputs.pr_number }}'; AZ_DENY = '${{ needs.authorize.outputs.deny_reasons }}'
        HIL_MATRIX_RESULT = '${{ needs.hil.result }}'; ACC_RESULT = '${{ needs.hil-acceptance.result }}'; ACC_VERDICT = '${{ needs.hil-acceptance.outputs.verdict }}' }
    if (-not ($gvStep[0]['env'] -is [System.Collections.IDictionary]) -or -not ($gsStep[0]['env'] -is [System.Collections.IDictionary])) { throw 'hil-gate verdict/status steps have no env map' }
    foreach ($k in $gEnvWant.Keys) { if ("$($gvStep[0]['env'][$k])" -ne $gEnvWant[$k]) { $x17 += "gate env $k is '$($gvStep[0]['env'][$k])', not '$($gEnvWant[$k])'" } }
    function New-GateEvent([string]$Conclusion = 'success', [string]$HeadRepo = 'zarfld/IntelAvbFilter', [string]$UpEvent = 'pull_request', [string]$HeadSha = $gSha) {
        return [ordered]@{ action = 'completed'; workflow_run = [ordered]@{ id = 4242; run_attempt = 1; head_sha = $HeadSha; event = $UpEvent; conclusion = $Conclusion; head_branch = 'feature/x'
            head_repository = [ordered]@{ full_name = $HeadRepo }; pull_requests = @([ordered]@{ number = 344 }) } }
    }
    $okEnv = @{ AZ_RESULT = 'success'; AZ_AUTHORIZED = 'true'; AZ_MODE = 'pull_request'; AZ_HEAD_SHA = $gSha; AZ_PR = '344'; AZ_DENY = ''
                HIL_MATRIX_RESULT = 'success'; ACC_RESULT = 'success'; ACC_VERDICT = 'PASSED' }
    $gCases = [ordered]@{
        'both configurations PASSED for the authorized head' = @{ Env = @{}; State = 'success'; Verdict = 'PASSED' }
        'acceptance INCOMPLETE (coverage gap)'     = @{ Env = @{ ACC_RESULT = 'failure'; ACC_VERDICT = 'INCOMPLETE' }; State = 'failure'; Verdict = 'INCOMPLETE' }
        'acceptance FAILED'                        = @{ Env = @{ ACC_RESULT = 'failure'; ACC_VERDICT = 'FAILED'; HIL_MATRIX_RESULT = 'failure' }; State = 'failure'; Verdict = 'FAILED' }
        'acceptance HIL_NOT_EXECUTED'              = @{ Env = @{ ACC_RESULT = 'failure'; ACC_VERDICT = 'HIL_NOT_EXECUTED' }; State = 'failure'; Verdict = 'HIL_NOT_EXECUTED' }
        'staged build not tested'                  = @{ Env = @{ ACC_RESULT = 'failure'; ACC_VERDICT = 'STAGED_BUILD_NOT_TESTED' }; State = 'failure'; Verdict = 'STAGED_BUILD_NOT_TESTED' }
        'acceptance skipped'                       = @{ Env = @{ ACC_RESULT = 'skipped'; ACC_VERDICT = '' }; State = 'failure'; Verdict = 'HIL_NOT_EXECUTED' }
        'acceptance success without a verdict'     = @{ Env = @{ ACC_VERDICT = '' }; State = 'failure'; Verdict = 'HIL_NOT_EXECUTED' }
        # The verdict alone decides as well (defence in depth against a mis-propagated job result).
        'acceptance job success, verdict INCOMPLETE' = @{ Env = @{ ACC_VERDICT = 'INCOMPLETE' }; State = 'failure'; Verdict = 'INCOMPLETE' }
        'acceptance job success, verdict FAILED'   = @{ Env = @{ ACC_VERDICT = 'FAILED' }; State = 'failure'; Verdict = 'FAILED' }
        'acceptance job success, verdict passed (wrong case)' = @{ Env = @{ ACC_VERDICT = 'passed' }; State = 'failure'; Verdict = 'INCONSISTENT' }
        'acceptance verdict outside the vocabulary' = @{ Env = @{ ACC_RESULT = 'failure'; ACC_VERDICT = 'MOSTLY_OK' }; State = 'failure'; Verdict = 'INCONSISTENT' }
        'verdict PASSED but acceptance job failed' = @{ Env = @{ ACC_RESULT = 'failure' }; State = 'failure'; Verdict = 'HIL_NOT_EXECUTED' }
        'matrix skipped (PASSED forged)'           = @{ Env = @{ HIL_MATRIX_RESULT = 'skipped' }; State = 'failure'; Verdict = 'HIL_NOT_EXECUTED'; Why = "hil matrix 'skipped'" }
        'matrix cancelled (PASSED forged)'         = @{ Env = @{ HIL_MATRIX_RESULT = 'cancelled' }; State = 'failure'; Verdict = 'HIL_NOT_EXECUTED'; Why = "hil matrix 'cancelled'" }
        'matrix failed (PASSED forged)'            = @{ Env = @{ HIL_MATRIX_RESULT = 'failure' }; State = 'failure'; Verdict = 'HIL_NOT_EXECUTED'; Why = "hil matrix 'failure'" }
        'authorize denied (stale head)'            = @{ Env = @{ AZ_RESULT = 'failure'; AZ_AUTHORIZED = ''; AZ_DENY = 'pull request #344 head eeee is not the CI run head'; ACC_RESULT = 'skipped'; ACC_VERDICT = ''; HIL_MATRIX_RESULT = 'skipped' }; State = 'failure'; Verdict = 'NOT_AUTHORIZED'; Why = 'is not the CI run head' }
        'authorize success but not authorized'     = @{ Env = @{ AZ_AUTHORIZED = '' }; State = 'failure'; Verdict = 'NOT_AUTHORIZED' }
        'authorized output true but job failed'    = @{ Env = @{ AZ_RESULT = 'failure' }; State = 'failure'; Verdict = 'NOT_AUTHORIZED' }
        'fork pull request'                        = @{ Event = (New-GateEvent -HeadRepo 'untrusted-fork/IntelAvbFilter'); Env = @{ AZ_RESULT = 'skipped'; AZ_AUTHORIZED = ''; HIL_MATRIX_RESULT = 'skipped'; ACC_RESULT = 'skipped'; ACC_VERDICT = '' }; State = 'failure'; Verdict = 'NOT_ELIGIBLE'; Why = 'fork' }
        'upstream CI failed'                       = @{ Event = (New-GateEvent -Conclusion 'failure'); Env = @{ AZ_RESULT = 'skipped'; AZ_AUTHORIZED = ''; HIL_MATRIX_RESULT = 'skipped'; ACC_RESULT = 'skipped'; ACC_VERDICT = '' }; State = 'failure'; Verdict = 'CI_NOT_SUCCESSFUL'; Why = "'failure'" }
        'authorized head is not the CI head'       = @{ Env = @{ AZ_HEAD_SHA = ('e' * 40) }; State = 'failure'; Verdict = 'INCONSISTENT' }
        'authorized as a master push'              = @{ Env = @{ AZ_MODE = 'push'; AZ_PR = '' }; State = 'failure'; Verdict = 'INCONSISTENT' }
        'authorized another pull request'          = @{ Env = @{ AZ_PR = '345' }; State = 'failure'; Verdict = 'INCONSISTENT' }
        'upstream is a master push'                = @{ Event = (New-GateEvent -UpEvent 'push'); State = 'failure'; Verdict = 'INCONSISTENT' }
    }
    $q = 0
    foreach ($n in $gCases.Keys) {
        $q++; $c = $gCases[$n]
        $tmpG = Join-Path $script:Tmp "gate_$q"; New-Item -ItemType Directory -Path $tmpG -Force | Out-Null
        $evF = Join-Path $tmpG 'event.json'; $outF = Join-Path $tmpG 'out.txt'
        [System.IO.File]::WriteAllText($evF, ($(if ($c.ContainsKey('Event')) { $c.Event } else { New-GateEvent }) | ConvertTo-Json -Depth 8))
        $e = @{}; foreach ($k in $okEnv.Keys) { $e[$k] = $okEnv[$k] }; if ($c.ContainsKey('Env')) { foreach ($k in $c.Env.Keys) { $e[$k] = $c.Env[$k] } }
        $e['GITHUB_EVENT_PATH'] = $evF; $e['GITHUB_OUTPUT'] = $outF; $e['RUNNER_TEMP'] = $tmpG; $e['GITHUB_STEP_SUMMARY'] = (Join-Path $tmpG 'sum.md')
        $e['GITHUB_REPOSITORY'] = 'zarfld/IntelAvbFilter'; $e['GITHUB_RUN_ID'] = '777'; $e['GITHUB_RUN_ATTEMPT'] = '1'; $e['GITHUB_SERVER_URL'] = 'https://github.com'
        $r = Invoke-Py $gPy $e
        $o = @{}; if (Test-Path -LiteralPath $outF) { foreach ($l in (Get-Content -LiteralPath $outF)) { if ($l -match '^(\w+)=(.*)$') { $o[$Matches[1]] = $Matches[2] } } }
        $jf = Join-Path $tmpG 'hil-evidence\hil-gate-verdict.json'
        $j = if (Test-Path -LiteralPath $jf) { Get-Content -LiteralPath $jf -Raw | ConvertFrom-Json } else { $null }
        $why = if ($c.ContainsKey('Why')) { $c.Why } else { '' }
        if ($r.Exit -ne 0 -or $o['state'] -cne $c.State -or $o['verdict'] -cne $c.Verdict -or $o['sha'] -cne $gSha -or -not $o['description'] -or $o['description'].Length -gt 140 -or
            ($c.State -eq 'success') -ne ($o['description'] -clike 'PASSED*') -or $o['description'].IndexOf($why) -lt 0 -or
            $null -eq $j -or $j.schema -ne 'avb-hil-gate/1' -or $j.state -cne $c.State -or $j.verdict -cne $c.Verdict -or $j.headSha -cne $gSha -or $j.evidenceClass -ne 'ci' -or
            ($c.State -eq 'failure' -and @($j.reasons).Count -eq 0)) {
            $x17 += "gate '$n': expected $($c.State)/$($c.Verdict)$(if ($why) { " ('$why')" }), exit $($r.Exit), outputs $(($o.Keys | Sort-Object | ForEach-Object { "$_=$($o[$_])" }) -join '; ') $($r.Out -replace '\s+', ' ')"
        }
    }

    # (b) status post against a recording localhost API.
    $postSrv = Join-Path $script:Tmp 'post_api.py'; $postLog = Join-Path $script:Tmp 'posts.jsonl'; $postCfg = Join-Path $script:Tmp 'post_cfg.json'
    [System.IO.File]::WriteAllText($postSrv, @'
import json, sys, http.server
LOG, CFG = sys.argv[1], sys.argv[2]
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0)).decode('utf-8')
        with open(LOG, 'a', encoding='utf-8') as fh:
            fh.write(json.dumps({'path': self.path, 'auth': self.headers.get('Authorization'), 'body': json.loads(body)}) + '\n')
        with open(CFG, encoding='utf-8') as fh:
            code = json.load(fh).get('status', 201)
        data = json.dumps({'state': 'ok'}).encode('utf-8')
        self.send_response(code); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)
    def log_message(self, *a):
        pass
srv = http.server.HTTPServer(('127.0.0.1', 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
'@)
    [System.IO.File]::WriteAllText($postCfg, '{"status": 201}')
    $ppsi = New-Object System.Diagnostics.ProcessStartInfo
    $ppsi.FileName = $Python; $ppsi.Arguments = "-I `"$postSrv`" `"$postLog`" `"$postCfg`""
    $ppsi.UseShellExecute = $false; $ppsi.RedirectStandardOutput = $true; $ppsi.RedirectStandardError = $true
    $psrv = [System.Diagnostics.Process]::Start($ppsi)
    $pport = $psrv.StandardOutput.ReadLine()
    if ($pport -notmatch '^\d+$') { throw "status fixture API did not start: $pport" }
    $pEnvWant = @{ STATE = '${{ steps.gate.outputs.state }}'; SHA = '${{ steps.gate.outputs.sha }}'; DESCRIPTION = '${{ steps.gate.outputs.description }}'; GH_TOKEN = '${{ github.token }}' }
    foreach ($k in $pEnvWant.Keys) { if ("$($gsStep[0]['env'][$k])" -ne $pEnvWant[$k]) { $x17 += "post env $k is '$($gsStep[0]['env'][$k])', not '$($pEnvWant[$k])'" } }
    $pCases = [ordered]@{
        'success is posted on exactly the head SHA' = @{ State = 'success'; Sha = $gSha; Api = 201; Exit = 0; Posted = $true }
        'failure is posted and fails the job'       = @{ State = 'failure'; Sha = $gSha; Api = 201; Exit = 1; Posted = $true }
        'status API error fails the job'            = @{ State = 'success'; Sha = $gSha; Api = 500; Exit = 1; Posted = $true }
        'pending is never posted'                   = @{ State = 'pending'; Sha = $gSha; Api = 201; Exit = 1; Posted = $false }
        'empty verdict is never posted'             = @{ State = ''; Sha = $gSha; Api = 201; Exit = 1; Posted = $false }
        'malformed SHA is never posted'             = @{ State = 'success'; Sha = 'master'; Api = 201; Exit = 1; Posted = $false }
    }
    foreach ($n in $pCases.Keys) {
        $c = $pCases[$n]
        if (Test-Path -LiteralPath $postLog) { Remove-Item -LiteralPath $postLog -Force }
        [System.IO.File]::WriteAllText($postCfg, "{`"status`": $($c.Api)}")
        $r = Invoke-Py $pPy @{ STATE = $c.State; SHA = $c.Sha; DESCRIPTION = 'PASSED: test'; GH_TOKEN = 'offline-test-token'; GITHUB_API_URL = "http://127.0.0.1:$pport"
                                GITHUB_REPOSITORY = 'zarfld/IntelAvbFilter'; GITHUB_RUN_ID = '777'; GITHUB_SERVER_URL = 'https://github.com' }
        $posts = @(if (Test-Path -LiteralPath $postLog) { Get-Content -LiteralPath $postLog | ForEach-Object { $_ | ConvertFrom-Json } })
        $ok = ($r.Exit -eq $c.Exit)
        if ($c.Posted) {
            $ok = $ok -and $posts.Count -eq 1 -and $posts[0].path -eq "/repos/zarfld/IntelAvbFilter/statuses/$gSha" -and $posts[0].body.state -ceq $c.State -and
                  $posts[0].body.context -ceq 'HIL / pre-merge gate' -and $posts[0].body.target_url -eq 'https://github.com/zarfld/IntelAvbFilter/actions/runs/777' -and $posts[0].auth -eq 'Bearer offline-test-token'
        } else { $ok = $ok -and $posts.Count -eq 0 }
        if (-not $ok) { $x17 += "post '$n': exit $($r.Exit) (expected $($c.Exit)), $($posts.Count) POST(s): $(($posts | ConvertTo-Json -Compress -Depth 5)) $($r.Out -replace '\s+', ' ')" }
    }
} catch {
    $x17 += "REAL-017 harness error: $($_.Exception.Message)"
} finally {
    if ($null -ne $psrv -and -not $psrv.HasExited) { $psrv.Kill() }
}
tc_check 'TEST-HILTRUST-REAL-017-pre-merge-gate-posts-success-only-for-passed-debug-and-release-hil-of-the-authorized-pr-head' ($x17.Count -eq 0) ($x17 -join ' || ')

# ---------------------------------------------------------------------------------------------------------
# REAL-016: physical jobs' inline preflight, executed with stubbed read-only cmdlets (no machine query).
# Adapter inventory and link state do not determine whether an authorized runner proceeds.
# Authorization, elevation, STOP_PENDING and pending driver replacement remain enforced.
# ---------------------------------------------------------------------------------------------------------
$x16 = @()
$pfRun = if ($null -ne $hilJobs['hil']) { "$(@($hilJobs['hil']['steps'])[0]['run'])" } else { '' }
$isAdmin = (New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)

# Synthetic adapter fixtures vary inventory and state without prescribing any supported DID, model or adapter count.
$pfPnpErrorInventory = @(
    [ordered]@{
        InstanceId = "SYNTHETIC\NET\$([guid]::NewGuid().ToString('N'))"
        PnpStatus = 'Error'
        LinkStatus = 'Up'
    }
) | ConvertTo-Json -Compress -Depth 4

$pfLinkDownInventory = @(
    [ordered]@{
        InstanceId = "SYNTHETIC\NET\$([guid]::NewGuid().ToString('N'))"
        PnpStatus = 'OK'
        LinkStatus = 'Disconnected'
    }
) | ConvertTo-Json -Compress -Depth 4

$pfStubs = @'
# Load modules first so later autoload cannot replace these stubs with real machine queries.
Import-Module Microsoft.PowerShell.Utility, Microsoft.PowerShell.Management, Microsoft.PowerShell.Diagnostics, PnpDevice, NetAdapter -ErrorAction Stop
function Get-Service { param($Name, $ErrorAction) if ($env:T_SVC -eq 'throw') { throw 'service not found' }; if ($env:T_SVC -eq 'absent') { return $null }; [pscustomobject]@{ Status = $env:T_SVC } }
function Get-ItemProperty { param($Path, $Name, $ErrorAction) if ($env:T_PEND) { [pscustomobject]@{ PendingFileRenameOperations = @('\??\C:\Windows\System32\drivers\other.sys', $env:T_PEND) } } }
function Get-FileHash { param($LiteralPath, $Algorithm, $ErrorAction) [pscustomobject]@{ Hash = $env:T_DRV } }
function Get-WinEvent { param($FilterHashtable, $ErrorAction)
    if ($env:T_BC -eq 'error') { throw 'event log unavailable' }
    $n = [int]$env:T_BC
    if ($n -gt 0 -and [datetime]::Parse($env:T_BC_TIME, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) -lt $FilterHashtable.StartTime) { $n = 0 }
    if ($n -eq 0) { throw (New-Object System.Management.Automation.ErrorRecord((New-Object Exception 'No events were found'), 'NoMatchingEventsFound', 'ObjectNotFound', $null)) }
    1..$n | ForEach-Object { [pscustomobject]@{ Id = 1001 } } }

function Get-PfAdapterFixture {
    if ([string]::IsNullOrWhiteSpace($env:T_ADAPTERS_JSON)) { return }
    foreach ($adapter in @(ConvertFrom-Json -InputObject $env:T_ADAPTERS_JSON)) { Write-Output $adapter }
}
function Get-PnpDevice { param($Class, $ErrorAction)
    Get-PfAdapterFixture | ForEach-Object {
        [pscustomobject]@{ InstanceId = [string]$_.InstanceId; Status = [string]$_.PnpStatus }
    }
}
function Get-NetAdapter { param($ErrorAction)
    Get-PfAdapterFixture | ForEach-Object {
        [pscustomobject]@{ PnPDeviceID = [string]$_.InstanceId; Status = [string]$_.LinkStatus }
    }
}

foreach ($c in 'Get-Service', 'Get-ItemProperty', 'Get-FileHash', 'Get-WinEvent', 'Get-PnpDevice', 'Get-NetAdapter') {
    $g = Get-Command $c
    if ($g.CommandType -ne 'Function' -or $g.ScriptBlock.File -ne $PSCommandPath) { Write-Host "STUB-INACTIVE $c"; exit 99 }
}
$null = New-Object System.Object
foreach ($c in 'Get-Service', 'Get-ItemProperty', 'Get-FileHash', 'Get-WinEvent', 'Get-PnpDevice', 'Get-NetAdapter') {
    if ((Get-Command $c).ScriptBlock.File -ne $PSCommandPath) { Write-Host "STUB-INACTIVE-AFTER-AUTOLOAD $c"; exit 99 }
}
'@

$pfBase = @{
    GITHUB_REPOSITORY = 'zarfld/IntelAvbFilter'
    GITHUB_EVENT_NAME = 'workflow_run'
    GITHUB_WORKFLOW_REF = 'zarfld/IntelAvbFilter/.github/workflows/hil.yml@refs/heads/master'
    GITHUB_RUN_ATTEMPT = '1'
    HIL_AUTHORIZED = 'true'
    AVB_HIL_EXPECTED_REVISION = ('0123456789abcdef' * 2 + '01234567')
    HIL_UPSTREAM_RUN_ID = '4242'
    HIL_UPSTREAM_RUN_ATTEMPT = '1'
    HIL_STAGED_DRIVER_SHA256 = ('A' * 64)
    HIL_CONFIGURATION = 'Debug'
    T_SVC = 'Running'
    T_DRV = ('B' * 64)
    T_BC = '0'
    T_BC_TIME = '2026-10-20T10:00:00.0000000+02:00'
    T_PEND = ''
    T_ADAPTERS_JSON = '[]'
}

$pfCases = [ordered]@{
    'all checks pass'                         = @{ Set = @{}; Allow = $true }
    'no adapters discovered'                  = @{ Set = @{ T_ADAPTERS_JSON = '[]' }; Allow = $true }
    'adapter PnP error does not block HIL'     = @{ Set = @{ T_ADAPTERS_JSON = $pfPnpErrorInventory }; Allow = $true }
    'adapter link down does not block HIL'     = @{ Set = @{ T_ADAPTERS_JSON = $pfLinkDownInventory }; Allow = $true }
    'driver absent before deployment'          = @{ Set = @{ T_SVC = 'absent' }; Allow = $true }
    'driver stopped before deployment'         = @{ Set = @{ T_SVC = 'Stopped' }; Allow = $true }
    'wrong driver installed (replaced later)'  = @{ Set = @{ T_DRV = ('C' * 64) }; Allow = $true }
    'historical bugcheck: no acknowledgement needed' = @{ Set = @{ T_BC = '3'; T_BC_TIME = '2026-10-21T08:00:00.0000000+02:00' }; Allow = $true }
    'former operator variables are ignored'    = @{ Set = @{ HIL_HALT = 'true'; HIL_BUGCHECK_ACK = 'garbage'; HIL_AUTHORIZED_DRIVER_SHA256 = ('F' * 64) }; Allow = $true }
    'service STOP_PENDING'                     = @{ Set = @{ T_SVC = 'StopPending' }; Why = 'STOP_PENDING: reboot required' }
    'reboot-time driver replacement pending'   = @{ Set = @{ T_PEND = '\??\C:\Windows\System32\drivers\IntelAvbFilter.sys.new' }; Why = 'reboot-time replacement of IntelAvbFilter pending' }
    'unrelated pending rename'                 = @{ Set = @{ T_PEND = '\??\C:\Windows\Temp\x.tmp' }; Allow = $true }
    'staged driver unidentified'               = @{ Set = @{ HIL_STAGED_DRIVER_SHA256 = $null }; Why = 'did not identify the staged driver' }
    'configuration not bound'                  = @{ Set = @{ HIL_CONFIGURATION = 'Checked' }; Why = "configuration 'Checked'" }
    'authorize did not grant'                  = @{ Set = @{ HIL_AUTHORIZED = $null }; Why = 'authorize job did not grant' }
    'other workflow'                           = @{ Set = @{ GITHUB_WORKFLOW_REF = 'zarfld/IntelAvbFilter/.github/workflows/ci-standards-compliance.yml@refs/heads/master' }; Why = 'is not hil.yml on master' }
    'HIL re-run'                               = @{ Set = @{ GITHUB_RUN_ATTEMPT = '2' }; Why = 'HIL re-run' }
    'not workflow_run'                         = @{ Set = @{ GITHUB_EVENT_NAME = 'push' }; Why = 'is not workflow_run' }
    'malformed revision'                       = @{ Set = @{ AVB_HIL_EXPECTED_REVISION = 'master' }; Why = 'is not a 40-hex commit id' }
}

if (-not $pfRun) { $x16 += 'hil matrix preflight missing' }
else {
    $pfFile = Join-Path $script:Tmp 'preflight.ps1'
    [System.IO.File]::WriteAllText($pfFile, $pfStubs + "`r`n" + ($pfRun -replace "`r?`n", "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
    foreach ($n in $pfCases.Keys) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'
        $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$pfFile`""
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        foreach ($k in @($psi.EnvironmentVariables.Keys)) {
            if ($k -like 'GITHUB_*' -or $k -like 'HIL_*' -or $k -like 'T_*' -or $k -like 'AVB_*') { $psi.EnvironmentVariables.Remove($k) }
        }
        $envs = @{}
        foreach ($k in $pfBase.Keys) { $envs[$k] = $pfBase[$k] }
        foreach ($k in $pfCases[$n].Set.Keys) { $envs[$k] = $pfCases[$n].Set[$k] }
        foreach ($k in $envs.Keys) {
            if ($null -ne $envs[$k] -and "$($envs[$k])" -ne '') { $psi.EnvironmentVariables[$k] = [string]$envs[$k] }
        }
        $pr = [System.Diagnostics.Process]::Start($psi)
        $o = $pr.StandardOutput.ReadToEndAsync()
        $e = $pr.StandardError.ReadToEndAsync()
        if (-not $pr.WaitForExit(60000)) { $pr.Kill(); $x16 += "${n}: timeout"; continue }
        $out = $o.Result + $e.Result
        if ($pr.ExitCode -eq 99) { $x16 += "${n}: harness stub inactive (would query the machine): $($out -replace '\s+', ' ')"; continue }
        $blocked = @(($out -split "`r?`n") | Where-Object { $_ -match '^\[HIL-PREFLIGHT\] BLOCKED: ' })
        if ($pfCases[$n].ContainsKey('Allow')) {
            $ok = if ($isAdmin) {
                $pr.ExitCode -eq 0 -and $out -match '\[HIL-PREFLIGHT\] AUTHORIZED'
            } else {
                $pr.ExitCode -eq 1 -and $blocked.Count -eq 1 -and $blocked[0] -match 'runner is not elevated'
            }
            if (-not $ok) { $x16 += "${n}: expected only the elevation outcome (admin=$isAdmin); exit $($pr.ExitCode): $($blocked -join ' / ')" }
        } elseif ($pr.ExitCode -ne 1 -or $out -match '\[HIL-PREFLIGHT\] AUTHORIZED' -or $out.IndexOf($pfCases[$n].Why) -lt 0) {
            $x16 += "${n}: expected BLOCKED '$($pfCases[$n].Why)', exit $($pr.ExitCode): $($out -replace '\s+', ' ')"
        }
    }
}
tc_check 'TEST-HILTRUST-REAL-016-inline-preflight-preserves-authorization-and-safety-without-adapter-inventory-or-link-vetoes' ($x16.Count -eq 0) ($x16 -join ' || ')

# ---------------------------------------------------------------------------------------------------------
# REAL-013: evidence is this run's only (no committed test-evidence/ upload, HIL from RUNNER_TEMP) and each
# Hardware* suite has exactly one dispatch site, inside hil.yml's physical stages.
# ---------------------------------------------------------------------------------------------------------
$evIssues = @()
# The CI Unit/Integration traceability artifacts carry exactly this run's files from the gitignored logs/: the traceability
# summary and (#592 Option A, operator 2026-12-23) the runner's results documents - an exact set of path lines, nothing else.
$ciTracePaths = @('logs/results-*.json', 'logs/traceability-summary-*.md')
$ciTraceOk = { param([string]$Path) (@(($Path -split "`r?`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique) -join '|') -ceq ($ciTracePaths -join '|') }
foreach ($bad in @('logs/traceability-summary-*.md', "logs/traceability-summary-*.md`nlogs/**", "logs/traceability-summary-*.md`nlogs/results-*.json`ntest-evidence/results-*.json",
                   "logs/traceability-summary-*.md`n../logs/results-*.json", "logs/traceability-summary-*.md`nlogs/*.json", 'logs/')) {
    if (& $ciTraceOk $bad) { $evIssues += "self-check: the CI traceability path rule accepts '$($bad -replace "`n", ' + ')'" } }
if (-not (& $ciTraceOk "logs/traceability-summary-*.md`nlogs/results-*.json")) { $evIssues += 'self-check: the CI traceability path rule rejects the two current-run paths' }
foreach ($pair in @(@{ Rel = $ciRel; Jobs = $ciJobs }, @{ Rel = $hilRel; Jobs = $hilJobs })) {
    foreach ($jid in $pair.Jobs.Keys) {
        foreach ($s in @(if ($pair.Jobs[$jid].Contains('steps')) { @($pair.Jobs[$jid]['steps']) })) {
            if (-not ($s -is [System.Collections.IDictionary]) -or -not $s.Contains('uses') -or "$($s['uses'])" -notmatch '^actions/upload-artifact@') { continue }
            $path = "$($s['with']['path'])"
            if ($path -match 'test-evidence') { $evIssues += "$($pair.Rel)/${jid}: uploads committed evidence ($path)" }
            $handOver = ($pair.Rel -eq $hilRel -and $jid -eq 'authorize' -and $path -match '^\$\{\{ runner\.temp \}\}/staged-(Debug|Release)/$' -and "$($s['with']['name'])" -eq "hil-staged-$($Matches[1])")
            if ($pair.Rel -eq $hilRel -and -not $handOver -and $path -notmatch '^\$\{\{ runner\.temp \}\}/hil-evidence/') { $evIssues += "hil.yml/${jid}: uploads from outside RUNNER_TEMP ($path)" }
            if ($pair.Rel -eq $ciRel -and @('unit-tests', 'integration-tests') -contains $jid -and "$($s['with']['name'])" -like 'traceability-*' -and -not (& $ciTraceOk $path)) { $evIssues += "${jid}: traceability upload path $($path -replace '\r?\n', ' + ') (exactly $($ciTracePaths -join ' + '))" }
        }
    }
}
$hte = $ciJobs['hardware-test-evidence']
if ($null -ne $hte -and "$($hte['name'])" -notmatch 'HISTORICAL') { $evIssues += 'hardware-test-evidence is not labelled HISTORICAL (committed evidence could read as this run)' }
$sites = @{}
foreach ($wfFile in @(Get-ChildItem $wfDir -File | Where-Object { $_.Extension -in '.yml', '.yaml' })) {
    $wfd = Read-Yaml $wfFile.FullName
    if (-not $wfd.Contains('jobs')) { continue }
    foreach ($jid in $wfd['jobs'].Keys) {
        foreach ($s in @(if ($wfd['jobs'][$jid].Contains('steps')) { @($wfd['jobs'][$jid]['steps']) })) {
            if ($s -is [System.Collections.IDictionary] -and $s.Contains('run') -and "$($s['run'])" -match 'Run-Tests-CI\.ps1[^\r\n]*-Suite\s+(Hardware\w+)') {
                $kk = $Matches[1]; if (-not $sites.ContainsKey($kk)) { $sites[$kk] = @() }; $sites[$kk] += "$($wfFile.Name)/$jid"
            }
        }
    }
}
# One physical dispatch site per suite shared by both matrix configurations: hil.yml/hil.
$wantSites = (@($hilJobIds | ForEach-Object { "hil.yml/$_" } | Sort-Object) -join ',')
foreach ($kk in $sites.Keys) {
    if ((@($sites[$kk] | Sort-Object) -join ',') -ne $wantSites) { $evIssues += "suite $kk dispatched from [$($sites[$kk] -join ', ')] (expected exactly [$wantSites])" }
}
# Q 2026-11-03: HardwareUnit and HardwareIntegration are the only hardware suites - both dispatched, nothing else.
foreach ($kk in 'HardwareUnit', 'HardwareIntegration') { if (-not $sites.ContainsKey($kk)) { $evIssues += "suite $kk is not dispatched by any workflow" } }
foreach ($kk in @($sites.Keys | Where-Object { $_ -notin 'HardwareUnit', 'HardwareIntegration' })) { $evIssues += "unauthorized hardware suite $kk dispatched from [$($sites[$kk] -join ', ')]" }
tc_check 'TEST-HILTRUST-REAL-013-current-run-evidence-only-and-one-dispatch-site-per-hardware-suite-and-configuration' ($evIssues.Count -eq 0) ($evIssues -join ' || ')

# ---------------------------------------------------------------------------------------------------------
# REAL-018 (#592 Option A, operator 2026-12-22): the CI Unit and Integration jobs upload their results documents with
# their traceability summaries (existing artifacts, completed and partial: if always()), each recording its job and matrix
# OS; hil-acceptance downloads only the authorized upstream run's artifacts and reports the consolidation of every
# required CI and HIL leg (Join-AvbRunEvidence) - report only: the acceptance verdict, its output and the pre-merge gate stay
# unchanged.  Operator 2026-12-23: the evaluator is loaded from the exact trusted workflow revision (github.workflow_sha,
# its own checkout into a run-unique directory the candidate cannot pre-populate, used only after that checkout succeeded);
# the candidate's checkout and documents are data - candidate-controlled evaluator code never runs in this privileged job.
# No trusted evaluator, or a document it cannot interpret (Get-AvbEvidenceSchemaProblem) -> NOT_VERIFIED with the reason.
# (a)(b) static; (c) the step's script against fixture documents beside a poisoned candidate library.  It runs here under
# Windows PowerShell; on the hosted runner under pwsh (Linux) - confirmed only by the first workflow run after the merge.
# ---------------------------------------------------------------------------------------------------------
$x18 = @()
$acc = $hilJobs['hil-acceptance']
$accSteps = @(if ($null -ne $acc) { @($acc['steps']) })
$dl18 = @($accSteps | Where-Object { "$($_['name'])" -eq 'Download CI results documents of the authorized upstream run' })
$tc18 = @($accSteps | Where-Object { "$($_['name'])" -eq 'Checkout the trusted consolidation evaluator (workflow revision)' })
$cs18 = @($accSteps | Where-Object { "$($_['name'])" -eq 'CI and HIL evidence consolidation (report only)' })
$trustedDir18 = 'trusted-evaluator-${{ github.run_id }}'
if ($null -eq $acc) { $x18 += 'hil-acceptance job missing' }
else {
    $p18 = $acc['permissions']
    if ((@($p18.Keys | Sort-Object) -join ',') -ne 'actions,checks,contents' -or "$($p18['actions'])" -ne 'read' -or "$($p18['contents'])" -ne 'read' -or "$($p18['checks'])" -ne 'write') { $x18 += "hil-acceptance permissions [$(@($p18.Keys | ForEach-Object { "$_=$($p18[$_])" }) -join ',')] (expected actions read, contents read, checks write)" }
    if ((@($acc['outputs'].Keys) -join ',') -ne 'verdict' -or "$($acc['outputs']['verdict'])" -ne '${{ steps.verdict.outputs.verdict }}') { $x18 += 'hil-acceptance outputs are no longer exactly the verdict of the acceptance step' }
    if ($dl18.Count -ne 1) { $x18 += "$($dl18.Count) download step(s) for the upstream CI results documents" }
    else {
        $w = $dl18[0]['with']
        if ("$($dl18[0]['uses'])" -notmatch '^actions/download-artifact@' -or "$($w['run-id'])" -ne '${{ needs.authorize.outputs.upstream_run_id }}' -or "$($w['pattern'])" -ne 'traceability-*' -or
            "$($w['github-token'])" -ne '${{ github.token }}' -or "$($w['path'])" -ne 'ci-evidence') { $x18 += 'the download step does not take traceability-* of exactly the authorized upstream run into ci-evidence' }
    }
    if ($cs18.Count -ne 1) { $x18 += "$($cs18.Count) consolidation step(s)" }
    else {
        $c = $cs18[0]
        if ("$($c['continue-on-error'])" -ne 'true' -or "$($c['if'])" -notmatch 'always\(\)' -or "$($c['shell'])" -ne 'pwsh' -or $c.Contains('id')) { $x18 += 'the consolidation step is not report-only (continue-on-error true, if always(), shell pwsh, no id)' }
        if ("$($c['run'])" -match 'GITHUB_OUTPUT' -or "$($c['run'])" -notmatch '(?m)^exit 0\s*$') { $x18 += 'the consolidation step writes a step output or does not end with exit 0' }
        foreach ($k in 'UP_RUN', 'UP_ATTEMPT', 'HEAD_SHA') { if ("$($c['env'][$k])" -notmatch "needs\.authorize\.outputs\.(upstream_run_id|upstream_run_attempt|head_sha)") { $x18 += "consolidation env $k is not the authorize output" } }
        if ("$($c['env']['TRUSTED_LIB_DIR'])" -cne "$trustedDir18/tools/lib") { $x18 += "consolidation env TRUSTED_LIB_DIR '$($c['env']['TRUSTED_LIB_DIR'])' is not $trustedDir18/tools/lib" }
        if ($tc18.Count -eq 1 -and "$($c['env']['TRUSTED_CHECKOUT'])" -cne "`${{ steps.$($tc18[0]['id']).outcome }}") { $x18 += 'consolidation env TRUSTED_CHECKOUT is not the outcome of the trusted checkout' }
        if ("$($c['run'])" -match 'Get-Location|\$PWD|\$PSScriptRoot' -or "$($c['run'])" -notmatch '\$env:TRUSTED_LIB_DIR' -or "$($c['run'])" -notmatch '\$env:TRUSTED_CHECKOUT') { $x18 += 'the consolidation step does not load the evaluator only from TRUSTED_LIB_DIR after TRUSTED_CHECKOUT' }
        if ($tc18.Count -eq 1 -and $accSteps.IndexOf($tc18[0]) -gt $accSteps.IndexOf($c)) { $x18 += 'the trusted checkout runs after the consolidation step' }
    }
    if ($tc18.Count -ne 1) { $x18 += "$($tc18.Count) trusted evaluator checkout step(s)" }
    else {
        $t = $tc18[0]; $w = $t['with']
        if ("$($t['uses'])" -notmatch '^actions/checkout@' -or "$($w['ref'])" -cne '${{ github.workflow_sha }}' -or "$($w['path'])" -cne $trustedDir18 -or
            "$($w['persist-credentials'])" -ne 'false' -or "$($w['sparse-checkout'])".Trim() -cne 'tools/lib' -or -not $t.Contains('id') -or $w.Contains('repository')) {
            $x18 += "the trusted checkout is not the workflow revision's tools/lib in $trustedDir18 without persisted credentials (ref '$($w['ref'])', path '$($w['path'])')" }
        if ("$($t['continue-on-error'])" -ne 'true' -or "$($t['if'])" -notmatch 'always\(\)') { $x18 += 'the trusted checkout is not report-only (continue-on-error true, if always())' }
    }
    # The acceptance verdict and everything before it is untouched: the new steps follow the verdict step.
    $vIdx = -1; for ($i = 0; $i -lt $accSteps.Count; $i++) { if ("$($accSteps[$i]['id'])" -eq 'verdict') { $vIdx = $i } }
    foreach ($ns in @($dl18 + $tc18 + $cs18)) { if ($accSteps.IndexOf($ns) -le $vIdx) { $x18 += "step '$($ns['name'])' runs before the acceptance verdict" } }
}
# (b) the CI side: the existing artifacts carry the documents; job and matrix OS identity; the required matrix in hil.yml
# is the CI matrix.
$req18 = if ($cs18.Count -eq 1 -and "$($cs18[0]['run'])" -match "-RequiredCiMatrix\s+([^\r\n]+?)\s+-Upstream") { @($Matches[1] -split ',' | ForEach-Object { $_.Trim().Trim("'") }) } else { @() }
foreach ($jn in 'unit-tests', 'integration-tests') {
    $j = $ci['jobs'][$jn]
    if ($null -eq $j) { $x18 += "CI job $jn missing"; continue }
    if ($null -eq $j['env'] -or "$($j['env']['AVB_CI_MATRIX_OS'])" -ne '${{ matrix.os }}') { $x18 += "CI job $jn does not set AVB_CI_MATRIX_OS from matrix.os" }
    $up = @(@($j['steps']) | Where-Object { "$($_['uses'])" -match '^actions/upload-artifact@' -and "$($_['with']['name'])" -like 'traceability-*' })
    if ($up.Count -ne 1 -or "$($up[0]['with']['path'])" -notmatch '(?m)^\s*logs/results-\*\.json\s*$' -or "$($up[0]['with']['path'])" -notmatch 'logs/traceability-summary-\*\.md' -or "$($up[0]['if'])" -notmatch 'always\(\)') {
        $x18 += "CI job ${jn}: the traceability artifact does not also carry logs/results-*.json under if always()" }
    $os = @($j['strategy']['matrix']['os'])
    if ((@($os | Sort-Object) -join ',') -cne (@($req18 | Sort-Object) -join ',')) { $x18 += "CI job $jn matrix os [$($os -join ',')] differs from the consolidation's required matrix [$($req18 -join ',')]" }
}
# (c) the step's script against fixture documents, in a workspace like the checkout of the authorized revision.
if ($cs18.Count -eq 1) {
    $ws = Join-Path $script:Tmp 'r18'
    $rev18 = '0123456789abcdef0123456789abcdef01234567'; $S18 = 'A' * 64
    $trustedLib18 = "$($cs18[0]['env']['TRUSTED_LIB_DIR'])" -replace '\$\{\{ github\.run_id \}\}', '666'
    $mk = { param([string]$Dir, [hashtable]$Change = @{}, [string]$Trusted = 'current')
        if (Test-Path -LiteralPath $Dir) { Remove-Item -LiteralPath $Dir -Recurse -Force }
        # The candidate checkout (workspace root): its library is candidate-controlled code and must never run here.
        New-Item -ItemType Directory -Path (Join-Path $Dir 'tools\lib') -Force | Out-Null
        $poison = "Set-Content -LiteralPath (Join-Path `$PSScriptRoot 'CANDIDATE_CODE_RAN') 'x'`r`nfunction Join-AvbRunEvidence { param(`$Ci, `$Hil, `$RequiredCiSuites, `$RequiredCiMatrix, `$Upstream) [pscustomobject]@{ Status = 'POISONED' } }`r`nfunction Get-AvbEvidenceSchemaProblem { param(`$Document) }`r`nfunction ConvertTo-AvbEvidenceLeg { param(`$Document, `$Source) }`r`n"
        foreach ($f in 'AvbTestReport.ps1', 'TestVerdict.ps1') { [IO.File]::WriteAllText((Join-Path $Dir "tools\lib\$f"), $poison) }
        # The trusted workflow revision's library: current, missing (checkout failed) or older than the consolidation.
        if ($trustedLib18) {
            $td = Join-Path $Dir ($trustedLib18 -replace '/', '\')
            if ($Trusted -ne 'none') { New-Item -ItemType Directory -Path $td -Force | Out-Null }
            if ($Trusted -eq 'current') { foreach ($f in 'AvbTestReport.ps1', 'TestVerdict.ps1') { Copy-Item (Join-Path $RepoRoot "tools\lib\$f") (Join-Path $td $f) } }
            if ($Trusted -eq 'old') { [IO.File]::WriteAllText((Join-Path $td 'AvbTestReport.ps1'), "function Join-AvbRunEvidence { param(`$Ci, `$Hil) }`r`nfunction ConvertTo-AvbEvidenceLeg { param(`$Document, `$Source) }`r`n") }
            if ($Trusted -eq 'poisoned-planted') { foreach ($f in 'AvbTestReport.ps1', 'TestVerdict.ps1') { [IO.File]::WriteAllText((Join-Path $td $f), $poison) } }
        }
        & {
            . (Join-Path $RepoRoot 'tools\lib\AvbTestReport.ps1'); . (Join-Path $RepoRoot 'tools\lib\AvbTestRegistry.ps1')
            $pol = Get-AvbAdapterTypesDigest -Registry (Read-AvbTestRegistry).Registry
            $put = { param([string]$Path, $Run, [string]$Overall = 'PASSED', $Exit = 0)
                New-Item -ItemType Directory -Path (Split-Path $Path) -Force | Out-Null
                ([ordered]@{ schema = 'avb-runner-results/1'; overall = $Overall; exitCode = $Exit; executedCount = 2; cleanupCounts = [ordered]@{ SUCCESS = 1; FAILED = 0; NOT_VERIFIED = 0; NOT_ATTEMPTED = 0; NOT_REQUIRED = 0 }
                             report = [ordered]@{ reportModel = 'avb-test-report/1'; reportStatus = 'COMPLETE'; run = $Run } } | ConvertTo-Json -Depth 20) | Set-Content -LiteralPath $Path -Encoding UTF8 }
            foreach ($cf in 'Debug', 'Release') { foreach ($su in 'Unit', 'Integration') { foreach ($os in 'windows-latest', 'windows-2022') {
                $k = "$cf $su $os"; if ($Change.ContainsKey($k) -and $null -eq $Change[$k]) { continue }
                $att = if ($Change.ContainsKey($k)) { $Change[$k] } else { '1' }
                $run = Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision $rev18 -Configuration $cf -Suite $su -RunnerHost 'gh' -AdapterTypes $pol -RunId "555/$att" `
                           -GitHub ([ordered]@{ runId = '555'; runAttempt = $att; workflow = 'ci'; job = "$($su.ToLower())-tests"; matrixOs = $os })
                & $put (Join-Path $Dir "ci-evidence\traceability-$($su.ToLower())-$os-$cf\results-$su-$cf-20261222_100000_000.json") $run
            } } }
            if ($Change.ContainsKey('badschema')) { New-Item -ItemType Directory -Path (Join-Path $Dir 'ci-evidence\traceability-unit-next') -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $Dir 'ci-evidence\traceability-unit-next\results-Unit-Debug-20261222_080000_000.json') -Encoding UTF8 -Value '{"schema":"avb-runner-results/2","overall":"PASSED","exitCode":0}' }
            if ($Change.ContainsKey('extra')) { & $put (Join-Path $Dir "ci-evidence\$($Change['extra'][0])\results-Unit-Debug-20261222_090000_000.json") (Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE_INDEPENDENT' -SourceRevision $rev18 -Configuration 'Debug' -Suite 'Unit' -RunnerHost 'gh' -AdapterTypes $pol -RunId "555/$($Change['extra'][1])" -GitHub ([ordered]@{ runId = '555'; runAttempt = $Change['extra'][1]; workflow = 'ci'; job = 'unit-tests'; matrixOs = 'windows-latest' })) }
            foreach ($cf in 'Debug', 'Release') { foreach ($su in 'HardwareUnit', 'HardwareIntegration') {
                $run = Get-AvbRunProvenance -EvidenceClass 'ci' -Scope 'HARDWARE' -SourceRevision $rev18 -Configuration $cf -Suite $su -RunnerHost 'hil' -AdapterTypes $pol -RunId '666/1' -GitHub ([ordered]@{ runId = '666'; runAttempt = '1'; workflow = 'hil'; job = 'hil' }) `
                           -Upstream ([ordered]@{ runId = '555'; runAttempt = '1' }) -StagedDriverSha256 $S18 -InstalledDriverSha256 $S18
                & $put (Join-Path $Dir "hil-evidence\hil-evidence-$cf\$su\results-$su-$cf-20261222_110000_000.json") $run
            } }
        }
        [System.IO.File]::WriteAllText((Join-Path $Dir 'step.ps1'), "$($cs18[0]['run'])", (New-Object System.Text.UTF8Encoding($true)))
    }
    $run18 = { param([string]$Dir, [string]$Checkout = 'success')
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'; $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$(Join-Path $Dir 'step.ps1')`""
        $psi.WorkingDirectory = $Dir; $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        foreach ($k in @($psi.EnvironmentVariables.Keys)) { if ($k -like 'GITHUB_*') { $psi.EnvironmentVariables.Remove($k) } }
        $env18 = @{ UP_RUN = '555'; UP_ATTEMPT = '1'; HEAD_SHA = $rev18; CI_EVIDENCE_DIR = 'ci-evidence'; HIL_EVIDENCE_DIR = 'hil-evidence'; GITHUB_STEP_SUMMARY = (Join-Path $Dir 'summary.md')
                    TRUSTED_LIB_DIR = $trustedLib18; TRUSTED_CHECKOUT = $Checkout }
        foreach ($k in $env18.Keys) { $psi.EnvironmentVariables[$k] = [string]$env18[$k] }
        $p = [System.Diagnostics.Process]::Start($psi); $o = $p.StandardOutput.ReadToEndAsync(); $e = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit(120000)) { $p.Kill(); return @{ Exit = -999; Out = 'TIMEOUT'; Summary = '' } }
        @{ Exit = $p.ExitCode; Out = ($o.Result + "`n" + $e.Result); Summary = $(if (Test-Path -LiteralPath (Join-Path $Dir 'summary.md')) { [IO.File]::ReadAllText((Join-Path $Dir 'summary.md')) } else { '' }) } }
    $cases18 = [ordered]@{
        'every leg present and passing'       = @{ Change = @{}; Want = @('Status: FINAL', '8 CI and 4 HIL document') }
        'a CI Integration leg missing'        = @{ Change = @{ 'Release Integration windows-2022' = $null }; Want = @('Status: INCOMPLETE', 'Release: CI Integration windows-2022 missing') }
        'an unrelated document of attempt 2'  = @{ Change = @{ 'extra' = @('traceability-unit-windows-latest-Debug-old', '2') }; Want = @('Status: FINAL', 'traceability-unit-windows-latest-Debug-old', 'not the authorized 555/1') }
        'a duplicate document for one leg'    = @{ Change = @{ 'extra' = @('traceability-copy', '1') }; Want = @('Status: INELIGIBLE', 'CI Debug Unit windows-latest: 2 documents') }
        'trusted evaluator missing'           = @{ Change = @{}; Trusted = 'none'; Want = @('Status: NOT_VERIFIED', 'no trusted consolidation evaluator') }
        'trusted evaluator too old'           = @{ Change = @{}; Trusted = 'old'; Want = @('Status: NOT_VERIFIED', 'cannot judge') }
        'trusted checkout failed, planted lib' = @{ Change = @{}; Trusted = 'poisoned-planted'; Checkout = 'failure'; Want = @('Status: NOT_VERIFIED', 'trusted evaluator checkout failure') }
        'a document of an unknown schema'     = @{ Change = @{ 'badschema' = $true }; Want = @('Status: NOT_VERIFIED', "schema 'avb-runner-results/2' is not interpreted by this evaluator") }
    }
    foreach ($ck in $cases18.Keys) {
        $cc = $cases18[$ck]
        & $mk $ws $cc.Change -Trusted $(if ($cc['Trusted']) { $cc['Trusted'] } else { 'current' })
        $r = & $run18 $ws $(if ($cc['Checkout']) { $cc['Checkout'] } else { 'success' })
        $miss = @($cc.Want | Where-Object { $r.Summary -notmatch [regex]::Escape($_) })
        if ($r.Exit -ne 0 -or $miss.Count) { $x18 += "step script, ${ck}: exit $($r.Exit) (always 0), missing [$($miss -join ' | ')] in the summary: $(($r.Summary + ' ' + $r.Out) -replace '\s+', ' ')" }
        $ran = @(Get-ChildItem -LiteralPath $ws -Recurse -Filter 'CANDIDATE_CODE_RAN' -ErrorAction SilentlyContinue)
        if ($ran.Count -or $r.Summary -match 'POISONED') { $x18 += "step script, ${ck}: candidate-controlled library code ran ($(@($ran | ForEach-Object { $_.DirectoryName }) -join ', '))" }
    }
}
tc_check 'TEST-HILTRUST-REAL-018-acceptance-reports-the-consolidation-of-every-required-ci-and-hil-leg-of-the-authorized-run-without-changing-the-verdict' ($x18.Count -eq 0) ($x18 -join ' || ')

} finally { Remove-Item $script:Tmp -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-HILTRUST: HIL trust boundary violations" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-HILTRUST: HIL trust boundary holds" -ForegroundColor Green
exit 0
