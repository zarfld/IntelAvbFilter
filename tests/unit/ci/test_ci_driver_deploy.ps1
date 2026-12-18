# test_ci_driver_deploy.ps1
# TEST-CIDEPLOY-*: unattended staged-driver deployment for automatic HIL (offline; orchestration correctness only).
#
# Under test (real code, scripted fakes for every system effect):
#   tools/lib/DriverDeploy.ps1       Invoke-AvbCiDriverDeployment (Install-Driver.ps1 -NonInteractive)
#   tools/lib/DriverPackage.ps1      staged package manifest + verification (signer injected)
#   tools/lib/HilLock.ps1            machine-wide serialization
#   tools/lib/HilMachineHealth.ps1   automatic crash evidence (replaces HIL_BUGCHECK_ACK)
#   tools/ci/Invoke-HilDeployment.ps1  order: lock -> crash evidence -> package -> install -> pre-flight
# These fakes prove ORCHESTRATION only.  Driver installation, NDIS binding, unload/reload and #328 behaviour on the
# real machine are UNVERIFIED until the first controlled physical deployment.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RepoRoot  = Split-Path (Split-Path (Split-Path $ScriptDir -Parent) -Parent) -Parent

$total = 0; $passed = 0; $failed = 0
function tc_pass { param([string]$n) $script:total++; $script:passed++; Write-Host ("  [PASS] {0}" -f $n) -ForegroundColor Green }
function tc_fail { param([string]$n, [string]$why) $script:total++; $script:failed++; Write-Host ("  [FAIL] {0}: {1}" -f $n, $why) -ForegroundColor Red }
function tc_check { param([string]$n, [bool]$ok, [string]$why) if ($ok) { tc_pass $n } else { tc_fail $n $why } }
# Named predicates: on failure every false predicate is listed with its actual value (CI logs are the only evidence).
# $p: ordered @{ 'predicate' = @(<bool>, <actual value>) }
function tc_preds {
    param([string]$n, [System.Collections.Specialized.OrderedDictionary]$p)
    $bad = @(foreach ($k in $p.Keys) { if (-not [bool]$p[$k][0]) { "$k (actual: $($p[$k][1]))" } })
    tc_check $n ($bad.Count -eq 0) ("failed predicates: " + ($bad -join '; '))
}

Write-Host ""
Write-Host "TEST-CIDEPLOY: unattended staged-driver deployment (offline orchestration)" -ForegroundColor Cyan
$Tmp = Join-Path $env:TEMP ("cideploy_{0}" -f (Get-Random))
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null

$missing = ''
try {
    foreach ($lib in 'NativeExit.ps1', 'DriverDeploy.ps1', 'DriverPackage.ps1', 'HilLock.ps1', 'HilMachineHealth.ps1') { . (Join-Path $RepoRoot "tools\lib\$lib") }
} catch { $missing = $_.Exception.Message }
tc_check 'TEST-CIDEPLOY-000-libraries-present' ($missing -eq '') $missing
if ($missing) { Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total); exit 1 }

# ---------------------------------------------------------------------------------------------------------
# Synthetic package
# ---------------------------------------------------------------------------------------------------------
function New-Package([string]$Dir, [string]$SysContent = 'MZ staged driver') {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $Dir 'IntelAvbFilter.inf') -Value '[Version]' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $Dir 'IntelAvbFilter.sys') -Value $SysContent -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $Dir 'intelavbfilter.cat') -Value 'catalog' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $Dir 'IntelAvbFilter.man') -Value '<manifest/>' -Encoding ASCII
    return (Get-FileHash -LiteralPath (Join-Path $Dir 'IntelAvbFilter.sys')).Hash
}
$Pin = ('AB' * 20)
$sigPinned  = { param($p) @{ Status = 'Valid'; Thumbprint = ('AB' * 20); Subject = 'CN=IntelAvbFilter HIL Test Signing' } }
$sigOther   = { param($p) @{ Status = 'Valid'; Thumbprint = ('CD' * 20); Subject = 'CN="WDKTestCert runneradmin,1"' } }
$sigUntrust = { param($p) @{ Status = 'UnknownError'; Thumbprint = ('AB' * 20); Subject = 'CN=IntelAvbFilter HIL Test Signing' } }
$sigNone    = { param($p) @{ Status = 'NotSigned'; Thumbprint = $null; Subject = $null } }
$Rev = ('a' * 40)
function New-StagedPackage([string]$Name, [string]$Cfg = 'Debug', [string]$SysContent = 'MZ staged driver') {
    $d = Join-Path $Tmp $Name
    $sha = New-Package $d $SysContent
    $null = New-AvbDriverPackageManifest -PackageDir $d -Configuration $Cfg -SourceRevision $Rev -Repository 'zarfld/IntelAvbFilter' `
                -Workflow '.github/workflows/ci-standards-compliance.yml' -RunId '1234' -RunAttempt '1' -GetSignature $sigPinned
    return @{ Dir = $d; Sha = $sha }
}
function Test-Pkg($p, [hashtable]$Over = @{}, [scriptblock]$Sig = $sigPinned) {
    $a = @{ PackageDir = $p.Dir; Configuration = 'Debug'; ExpectedRevision = $Rev; ExpectedRepository = 'zarfld/IntelAvbFilter'; ExpectedRunId = '1234'
            ExpectedRunAttempt = '1'; ExpectedDriverSha256 = $p.Sha; PinnedThumbprint = $Pin; RequireTrusted = $true; GetSignature = $Sig }
    foreach ($k in $Over.Keys) { $a[$k] = $Over[$k] }
    return (Test-AvbDriverPackage @a)
}

# --- CI case 2/9/15: package identity ------------------------------------------------------------------------
$pOk = New-StagedPackage 'pkg_ok'
$v0 = Test-Pkg $pOk
tc_check 'TEST-CIDEPLOY-001-authorized-signed-package-of-the-exact-run-verifies' ($v0.Ok -and $v0.DriverSha256 -eq $pOk.Sha) ($v0.Reasons -join '; ')
$cases = [ordered]@{
    'other run id'        = @{ ExpectedRunId = '9999' }
    'other attempt'       = @{ ExpectedRunAttempt = '2' }
    'other revision'      = @{ ExpectedRevision = ('b' * 40) }
    'other configuration' = @{ Configuration = 'Release' }
    'other staged sha'    = @{ ExpectedDriverSha256 = ('0' * 64) }
    'no pinned signer'    = @{ PinnedThumbprint = '' }
}
$notRejected = @(foreach ($k in $cases.Keys) { $v = Test-Pkg $pOk $cases[$k]; if ($v.Ok) { $k } })
tc_check 'TEST-CIDEPLOY-002-package-from-another-run-attempt-revision-configuration-or-sha-is-rejected' ($notRejected.Count -eq 0) "accepted: $($notRejected -join ', ')"
$vSigOther = Test-Pkg $pOk @{} $sigOther; $vUntrust = Test-Pkg $pOk @{} $sigUntrust; $vNone = Test-Pkg $pOk @{} $sigNone
tc_check 'TEST-CIDEPLOY-003-wrong-signer-untrusted-or-unsigned-package-is-rejected' `
    ((-not $vSigOther.Ok) -and (($vSigOther.Reasons -join ' ') -match 'not the pinned HIL signer') -and (-not $vUntrust.Ok) -and (($vUntrust.Reasons -join ' ') -match 'never imported') -and
     (-not $vNone.Ok) -and (($vNone.Reasons -join ' ') -match 'not signed')) ("other={0} | untrusted={1} | none={2}" -f ($vSigOther.Reasons -join ';'), ($vUntrust.Reasons -join ';'), ($vNone.Reasons -join ';'))
$pTamper = New-StagedPackage 'pkg_tamper'; Add-Content -LiteralPath (Join-Path $pTamper.Dir 'IntelAvbFilter.inf') -Value '; tampered'
$pExtra = New-StagedPackage 'pkg_extra'; Set-Content -LiteralPath (Join-Path $pExtra.Dir 'evil.dll') -Value 'x'
$pNoMan = New-StagedPackage 'pkg_noman'; Remove-Item -LiteralPath (Join-Path $pNoMan.Dir 'avb-driver-package.json')
$vT = Test-Pkg $pTamper; $vE = Test-Pkg $pExtra; $vN = Test-Pkg $pNoMan
tc_check 'TEST-CIDEPLOY-004-tampered-extra-file-or-missing-manifest-package-is-rejected' ((-not $vT.Ok) -and (-not $vE.Ok) -and (-not $vN.Ok) -and (($vE.Reasons -join ' ') -match 'evil\.dll')) `
    ("tamper={0} | extra={1} | noman={2}" -f ($vT.Reasons -join ';'), ($vE.Reasons -join ';'), ($vN.Reasons -join ';'))
$cerDir = Join-Path $Tmp 'cer'; New-Item -ItemType Directory -Path $cerDir -Force | Out-Null
$pinMissing = Get-AvbPinnedSigner -CertificatePath (Join-Path $cerDir 'absent.cer')
tc_check 'TEST-CIDEPLOY-005-missing-pinned-certificate-fails-closed' ((-not $pinMissing.Ok) -and ($pinMissing.Error -match 'one-time setup')) $pinMissing.Error

# ---------------------------------------------------------------------------------------------------------
# Deployment engine with a scripted fake system
# ---------------------------------------------------------------------------------------------------------
function New-FakeSys([hashtable]$S) {
    # $S: Service, Bindings (names), InstalledSha, Pending, Mgmt, UninstallResult(@{Completed;ExitCode;Service}),
    #     InstallResult(@{Completed;ExitCode;Service}), LockedCopies, ImRc, GpRc, Log (List)
    #     Adapters (@(@{Name;Guid;AdminEnabled}); default: one administratively enabled adapter per initial binding),
    #     DisableFails / EnableFails (names whose administrative change is reported failed),
    #     EnableNoEffect (names whose enable is reported done but leaves the adapter disabled: unconfirmed restoration)
    #     DisableThrows / EnableThrows (names whose administrative call throws before any state change),
    #     DisableUnsettled / EnableUnsettled (names whose change takes effect but whose helper reports TIMEOUT with
    #     unconfirmed termination: administrative work may still be running), ManifestCopyThrows (the ETW manifest copy
    #     throws).  $S['State'] exposes the fake's own adapter state (an oracle independent of the library's record).
    #     #442 package store: Store (@(New-StoreEntry ...), default empty), TargetEntry (published by a successful netcfg -l
    #     when no entry with its content is present), InventoryFailsAt (1-based inventory calls that report UNAVAILABLE),
    #     DeleteFails / DeleteHangs / DeleteNoEffect (published names whose pnputil /delete-driver returns rc 5 / does not
    #     finish / returns 0 but leaves the package), AppearAfterInstall (an entry published concurrently with netcfg -l),
    #     RepublishAfterInventory (@{ At; Name; Identity }: after inventory call At, published name Name holds other content -
    #     Windows re-uses published names), TamperPackageOnDelete (a file appended to at the first package removal),
    #     InventoryHangsAt (1-based inventory calls whose pnputil did not finish: UNAVAILABLE, native.completed = $false),
    #     InstallProbe (scriptblock run when netcfg -l starts: what an interruption there would leave behind),
    #     Persist (passed to Invoke-AvbCiDriverDeployment -Persist by Invoke-Deploy),
    #     ThrowOnEtwQuery (wevtutil gp throws: an exception escaping the deployment after installation),
    #     Runner (scriptblock ($Sys, $Pkg) run by Invoke-Deploy in place of the direct deployment call),
    #     ExpectedInfSha256 / ExpectedCatSha256 / ExpectedManSha256 (the caller-verified identity, passed by Invoke-Deploy),
    #     AppearAtEtwRegister (an entry published while wevtutil im runs: after the pre-copy single-candidate check).
    $st = @{ Service = $S.Service; Bindings = @($S.Bindings); InstalledSha = $S.InstalledSha; Copies = 0; ImageSha = $S.InstalledSha
             Store = @($S['Store'] | Where-Object { $null -ne $_ }); Inventories = 0 }
    $S['State'] = $st
    $st.Adapters = @(if ($S['Adapters']) { $S['Adapters'] | ForEach-Object { @{ Name = $_.Name; Guid = $_.Guid; AdminEnabled = [bool]$_.AdminEnabled } } }
                     else { $S.Bindings | ForEach-Object { @{ Name = $_; Guid = "{$_}"; AdminEnabled = $true } } })
    $log = $S.Log; $drivers = Join-Path $Tmp ('drv_' + (Get-Random)); New-Item -ItemType Directory -Path $drivers -Force | Out-Null
    return @{
        DriversDir = $drivers
        Invoke = { param($File, $Arguments, $TimeoutSeconds, $WorkDir)
            $log.Add("$File $($Arguments -join ' ')")
            if ($File -eq 'netcfg.exe' -and $Arguments[0] -eq '-u') { $r = $S.UninstallResult; if ($r.Completed) { $st.Service = $r.Service; if ($r.ExitCode -eq 0) { $st.Bindings = @() } }; return @{ Completed = $r.Completed; ExitCode = $r.ExitCode; Output = '' } }
            if ($File -eq 'netcfg.exe' -and $Arguments[0] -eq '-l' -and $S['InstallProbe']) { & $S['InstallProbe'] }
            if ($File -eq 'netcfg.exe' -and $Arguments[0] -eq '-l') { $r = $S.InstallResult; if ($r.Completed -and $r.ExitCode -eq 0) { $st.Service = $r.Service; $st.Bindings = @('Ethernet I226', 'Ethernet Mgmt'); $st.ImageSha = $(if ($S['SelectedImageSha']) { $S['SelectedImageSha'] } else { $st.InstalledSha })
                    $t = $S['TargetEntry']
                    if ($t -and @($st.Store | Where-Object { $_.identity.infSha256 -eq $t.identity.infSha256 }).Count -eq 0) { $st.Store = @($st.Store) + $t }
                    if ($S['AppearAfterInstall']) { $st.Store = @($st.Store) + $S['AppearAfterInstall'] } }; return @{ Completed = $r.Completed; ExitCode = $r.ExitCode; Output = '' } }
            if ($File -eq 'pnputil.exe' -and $Arguments[0] -eq '/delete-driver') { $n = $Arguments[1]
                if ($S['TamperPackageOnDelete'] -and -not $st['Tampered']) { $st['Tampered'] = $true; Add-Content -LiteralPath $S['TamperPackageOnDelete'] -Value '; changed during the removals (scripted)' }
                if (@($S['DeleteHangs']) -contains $n) { return @{ Completed = $false; ExitCode = $null; Output = 'still running (scripted)' } }
                if (@($S['DeleteFails']) -contains $n) { return @{ Completed = $true; ExitCode = 5; Output = 'Failed to delete driver package: Access is denied. (scripted)' } }
                if (@($S['DeleteNoEffect']) -notcontains $n) { $st.Store = @($st.Store | Where-Object { $_.publishedName -ne $n }) }
                return @{ Completed = $true; ExitCode = 0; Output = 'Driver package deleted successfully. (scripted)' } }
            if ($File -eq 'wevtutil.exe' -and $Arguments[0] -eq 'im' -and $S['AppearAtEtwRegister']) { $st.Store = @($st.Store) + $S['AppearAtEtwRegister'] }
            if ($File -eq 'wevtutil.exe' -and $Arguments[0] -eq 'im') { return @{ Completed = $true; ExitCode = $S.ImRc; Output = '' } }
            if ($File -eq 'wevtutil.exe' -and $Arguments[0] -eq 'gp' -and $S['ThrowOnEtwQuery']) { throw 'wevtutil could not be started (scripted)' }
            if ($File -eq 'wevtutil.exe' -and $Arguments[0] -eq 'gp') { return @{ Completed = $true; ExitCode = $S.GpRc; Output = '' } }
            return @{ Completed = $true; ExitCode = 0; Output = '' } }.GetNewClosure()
        ServiceState = { $st.Service }.GetNewClosure()
        Bindings = { @($st.Bindings | ForEach-Object { @{ Name = $_; Enabled = $true } }) }.GetNewClosure()
        ManagementAdapter = { $S.Mgmt }.GetNewClosure()
        PendingRenames = { @($S.Pending) }.GetNewClosure()
        FileHash = { param($Path) if ($Path -like '*\drv_*\IntelAvbFilter.sys') { $st.InstalledSha } elseif (Test-Path -LiteralPath $Path) { (Get-FileHash -LiteralPath $Path).Hash } else { $null } }.GetNewClosure()
        CopyFile = { param($Source, $Destination) $log.Add("copy $([IO.Path]::GetFileName($Source))")
            if ($Destination -like '*IntelAvbFilter.man' -and $S['ManifestCopyThrows']) { throw 'scripted manifest copy failure' }
            if ($Destination -like '*IntelAvbFilter.sys') { $st.Copies++; if ($st.Copies -le $S.LockedCopies) { throw 'file in use' }; $st.InstalledSha = (Get-FileHash -LiteralPath $Source).Hash } }.GetNewClosure()
        TestPath = { param($Path) if ($Path -like '*\drv_*\IntelAvbFilter.man') { $st.Service -ne 'NOT_FOUND' } else { Test-Path -LiteralPath $Path } }.GetNewClosure()
        Sleep = { param($s) }
        AdapterStates = { @($st.Adapters | ForEach-Object { @{ Name = $_.Name; Guid = $_.Guid; AdminEnabled = $_.AdminEnabled } }) }.GetNewClosure()
        # #442 inventory (Get-AvbDriverPackageInventory shape): the scripted store, or UNAVAILABLE on the scripted calls.
        DriverPackages = { param($Invoke, $TimeoutSeconds) $st.Inventories++; $log.Add('inventory')
            if (@($S['InventoryFailsAt']) -contains $st.Inventories) { return [ordered]@{ status = 'UNAVAILABLE'; error = 'pnputil /enum-drivers rc 1 (scripted)'; packages = @(); notEligible = @() } }
            if (@($S['InventoryHangsAt']) -contains $st.Inventories) { return [ordered]@{ status = 'UNAVAILABLE'; error = 'pnputil /enum-drivers did not finish in 4s (scripted)'; packages = @(); notEligible = @()
                                                                                   native = [ordered]@{ completed = $false; exitCode = $null; output = 'still running after 4s (PID 4242, left running) (scripted)' } } }
            $snap = [ordered]@{ status = 'MEASURED'; error = $null; packages = @($st.Store); notEligible = @() }
            $rp = $S['RepublishAfterInventory']
            if ($rp -and $rp.At -eq $st.Inventories) { $st.Store = @($st.Store | ForEach-Object { if ($_.publishedName -eq $rp.Name) { New-StoreEntry $rp.Name $rp.Identity } else { $_ } }) }
            return $snap }.GetNewClosure()
        # Service ImagePath file (#510 identity postcondition): the staged image after netcfg -l, unless SelectedImageSha
        # scripts another store package being selected, or ImageUnobservable makes it unmeasurable.
        ServiceImage = { if ($S['ImageUnobservable']) { return @{ Path = $null; Sha256 = $null; Error = 'ImagePath not readable (scripted)' } }
            return @{ Path = 'C:\Windows\System32\DriverStore\FileRepository\intelavbfilter.inf_amd64_fake\IntelAvbFilter.sys'; Sha256 = $st.ImageSha; Error = $null } }.GetNewClosure()
        SetAdapterEnabled = { param($Name, $Enabled, $TimeoutSeconds)
            $verb = if ($Enabled) { 'enable' } else { 'disable' }
            $log.Add(('{0} {1}' -f $verb, $Name))
            $throws = if ($Enabled) { @($S['EnableThrows']) } else { @($S['DisableThrows']) }
            if ($throws -contains $Name) { throw "scripted exception from the $verb call for $Name" }
            $fails = if ($Enabled) { @($S['EnableFails']) } else { @($S['DisableFails']) }
            if ($fails -contains $Name) { return @{ Ok = $false; Settled = $true; Status = 'COMPLETED'; ExitCode = 2; Pid = 4242; Disposition = 'exited'; Detail = 'scripted failure'; ElapsedMs = 1 } }
            if (-not ($Enabled -and @($S['EnableNoEffect']) -contains $Name)) { foreach ($a in $st.Adapters) { if ($a.Name -eq $Name) { $a.AdminEnabled = [bool]$Enabled } } }
            $unsettled = if ($Enabled) { @($S['EnableUnsettled']) } else { @($S['DisableUnsettled']) }
            if ($unsettled -contains $Name) {
                return @{ Ok = $false; Settled = $false; Status = 'TIMEOUT'; ExitCode = $null; Pid = 4242; Disposition = 'termination unconfirmed after 5s (helper PID 4242 may still be running)'
                          Detail = "$verb status=TIMEOUT exit= helper=termination unconfirmed after 5s (helper PID 4242 may still be running) (scripted)"; ElapsedMs = 60000 } }
            return @{ Ok = $true; Settled = $true; Status = 'COMPLETED'; ExitCode = 0; Pid = 4242; Disposition = 'exited'; Detail = 'done'; ElapsedMs = 1 } }.GetNewClosure()
    }
}
# #442 test oracle, independent of the library: content identity of a package directory (SHA256 of its one .inf, its one
# .cat and IntelAvbFilter.sys).
function Get-OracleIdentity([string]$Dir) {
    $f = @(Get-ChildItem -LiteralPath $Dir -File)
    $h = { param($pat) (Get-FileHash -LiteralPath (@($f | Where-Object { $_.Name -like $pat })[0]).FullName -Algorithm SHA256).Hash }
    return [ordered]@{ dir = $Dir; infSha256 = (& $h '*.inf'); catSha256 = (& $h '*.cat'); sysSha256 = (& $h 'IntelAvbFilter.sys'); problems = @() }
}
# One inventory entry (Get-AvbDriverPackageInventory shape).  -Identity: content identity; -Problems: ownership not
# established (foreign, ambiguous or incomplete).
function New-StoreEntry([string]$Name, $Identity, [string[]]$Problems = @(), [string]$Original = 'intelavbfilter.inf') {
    return [ordered]@{ publishedName = $Name; originalName = $Original; providerName = 'Intel Corporation'; driverVersion = 'scripted'
                       storeDir = "C:\fake\store\$Name"; identity = $Identity; owned = ($Problems.Count -eq 0); problems = @($Problems) }
}
function New-OtherIdentity([string]$Digit) { return [ordered]@{ dir = 'C:\fake'; infSha256 = ($Digit * 64); catSha256 = ($Digit * 64); sysSha256 = ($Digit * 64); problems = @() } }
function Invoke-Deploy([hashtable]$Over = @{}, $Pkg = $pOk) {
    $log = [System.Collections.Generic.List[string]]::new()
    $S = @{ Service = 'RUNNING'; Bindings = @('Ethernet I226'); InstalledSha = ('1' * 64); Pending = @(); Mgmt = 'Ethernet Mgmt'
            UninstallResult = @{ Completed = $true; ExitCode = 0; Service = 'NOT_FOUND' }; InstallResult = @{ Completed = $true; ExitCode = 0; Service = 'RUNNING' }
            LockedCopies = 0; ImRc = 0; GpRc = 0; Log = $log
            Store = @(); TargetEntry = $(if (Test-Path -LiteralPath $Pkg.Dir) { New-StoreEntry 'oem90.inf' (Get-OracleIdentity $Pkg.Dir) } else { $null }) }
    foreach ($k in $Over.Keys) { $S[$k] = $Over[$k] }
    # An exception escaping the deployment is recorded as outcome THREW (so one regression cannot abort the whole file).
    $extra = @{}; if ($S['Persist']) { $extra.Persist = $S['Persist'] }
    foreach ($k in 'ExpectedInfSha256', 'ExpectedCatSha256', 'ExpectedManSha256') { if ($S[$k]) { $extra[$k] = $S[$k] } }
    try { $r = if ($S['Runner']) { & $S['Runner'] (New-FakeSys $S) $Pkg }
               else { Invoke-AvbCiDriverDeployment -Sys (New-FakeSys $S) -PackageDir $Pkg.Dir -ExpectedSysSha256 $Pkg.Sha -StepTimeoutSeconds 4 -CopyAttempts 3 @extra } }
    catch { $r = [ordered]@{ outcome = 'THREW'; exitCode = $null; reason = "deployment threw: $($_.Exception.Message)"; steps = @(); preState = $null; postState = $null
                             managementRisk = ''; adapters = [ordered]@{ targets = @(); disable = @(); enable = @(); final = @(); restored = $null; error = '' }; exception = $null; restoreError = $null
                             packages = $null } }
    $phys = @(if ($S['State']) { $S['State'].Adapters | ForEach-Object { '{0}={1}' -f $_.Name, $(if ($_.AdminEnabled) { 'up' } else { 'down' }) } })
    $store = @(if ($S['State']) { @($S['State'].Store) | ForEach-Object { $_.publishedName } })
    return @{ R = $r; Log = @($log); Phys = $phys; Store = $store }
}
function Show-D($d) { return ("{0} exit={1} reason={2} | calls: {3}" -f $d.R.outcome, $d.R.exitCode, $d.R.reason, ($d.Log -join ' ; ')) }

$dAbsent = Invoke-Deploy @{ Service = 'NOT_FOUND'; Bindings = @(); InstalledSha = $null }
tc_check 'TEST-CIDEPLOY-010-absent-driver-is-installed-not-a-failure' `
    (($dAbsent.R.outcome -eq 'DEPLOYED') -and ($dAbsent.R.exitCode -eq 0) -and (@($dAbsent.Log | Where-Object { $_ -match '^netcfg\.exe -u' }).Count -eq 0) -and
     (@($dAbsent.Log | Where-Object { $_ -match '^netcfg\.exe -l IntelAvbFilter\.inf -c s -i MS_IntelAvbFilter' }).Count -eq 1)) (Show-D $dAbsent)
$dWrong = Invoke-Deploy @{ InstalledSha = ('2' * 64) }
tc_check 'TEST-CIDEPLOY-011-wrong-installed-driver-is-replaced-by-the-staged-build' `
    (($dWrong.R.outcome -eq 'DEPLOYED') -and ($dWrong.R.preState.installedSysSha256 -eq ('2' * 64)) -and ($dWrong.R.postState.installedSysSha256 -eq $pOk.Sha)) (Show-D $dWrong)
$dFail = Invoke-Deploy @{ InstallResult = @{ Completed = $true; ExitCode = 1; Service = 'NOT_FOUND' } }
tc_check 'TEST-CIDEPLOY-012-failed-installation-is-an-infrastructure-failure-with-evidence' `
    (($dFail.R.outcome -eq 'FAILED') -and ($dFail.R.exitCode -eq 1) -and ($dFail.R.reason -match 'netcfg -l failed with rc 1') -and ($null -ne $dFail.R.preState) -and
     (@($dFail.R.steps | Where-Object { $_.step -eq 'netcfg-install' -and -not $_.ok }).Count -eq 1)) (Show-D $dFail)
$dSP = Invoke-Deploy @{ Service = 'STOP_PENDING' }
$dSP2 = Invoke-Deploy @{ UninstallResult = @{ Completed = $true; ExitCode = 0; Service = 'STOP_PENDING' } }
$dHang = Invoke-Deploy @{ UninstallResult = @{ Completed = $false; ExitCode = $null; Service = 'RUNNING' } }
$dLock = Invoke-Deploy @{ LockedCopies = 99 }
$dPend = Invoke-Deploy @{ Pending = @('\??\C:\Windows\System32\drivers\IntelAvbFilter.sys.new') }
tc_check 'TEST-CIDEPLOY-013-stop-pending-hang-locked-image-or-pending-reboot-fail-closed-without-reboot' `
    (($dSP.R.outcome -eq 'NEEDS_OPERATOR') -and (@($dSP.Log | Where-Object { $_ -match '^netcfg' }).Count -eq 0) -and
     ($dSP2.R.outcome -eq 'NEEDS_OPERATOR') -and ($dSP2.R.reason -match 'STOP_PENDING') -and (@($dSP2.Log | Where-Object { $_ -match '^netcfg\.exe -l' }).Count -eq 0) -and
     ($dHang.R.outcome -eq 'NEEDS_OPERATOR') -and ($dHang.R.reason -match 'left running') -and (@($dHang.Log | Where-Object { $_ -match '^copy|^netcfg\.exe -l' }).Count -eq 0) -and
     ($dLock.R.outcome -eq 'NEEDS_OPERATOR') -and ($dLock.R.reason -match 'no reboot-time replacement') -and (@($dLock.Log | Where-Object { $_ -eq 'copy IntelAvbFilter.sys' }).Count -eq 3) -and
     ($dPend.R.outcome -eq 'NEEDS_OPERATOR') -and (@($dSP.R.exitCode, $dSP2.R.exitCode, $dHang.R.exitCode, $dLock.R.exitCode, $dPend.R.exitCode) -join ',') -eq '3,3,3,3,3') `
    ("pre={0} | post-u={1} | hang={2} | locked={3} | pending={4}" -f (Show-D $dSP), (Show-D $dSP2), (Show-D $dHang), (Show-D $dLock), (Show-D $dPend))
$dNoRun = Invoke-Deploy @{ InstallResult = @{ Completed = $true; ExitCode = 0; Service = 'STOPPED' } }
$dEtw = Invoke-Deploy @{ GpRc = 15007 }
$pBad = @{ Dir = $pOk.Dir; Sha = ('3' * 64) }
$dBadPkg = Invoke-Deploy @{} $pBad
tc_check 'TEST-CIDEPLOY-014-success-requires-running-identity-and-etw-and-a-bad-package-touches-nothing' `
    (($dNoRun.R.outcome -eq 'FAILED') -and ($dNoRun.R.reason -match 'not RUNNING') -and ($dEtw.R.outcome -eq 'FAILED') -and ($dEtw.R.reason -match 'ETW provider') -and
     ($dBadPkg.R.outcome -eq 'FAILED') -and ($dBadPkg.Log.Count -eq 0)) ("stopped={0} | etw={1} | badpkg={2}" -f (Show-D $dNoRun), (Show-D $dEtw), (Show-D $dBadPkg))
$dMgmt = Invoke-Deploy @{ Bindings = @('Ethernet I226', 'Ethernet Mgmt') }
tc_check 'TEST-CIDEPLOY-015-management-connection-risk-is-reported' (($dMgmt.R.managementRisk -match "management adapter 'Ethernet Mgmt' is bound") -and ($dMgmt.R.outcome -eq 'DEPLOYED')) $dMgmt.R.managementRisk

# #510 design A: adapter quiescing before netcfg -u (offline orchestration only; hardware evidence is separate).
function Get-LogIndex($d, [string]$Pattern) { for ($i = 0; $i -lt $d.Log.Count; $i++) { if ($d.Log[$i] -match $Pattern) { return $i } }; return -1 }
function Get-LogLastIndex($d, [string]$Pattern) { $k = -1; for ($i = 0; $i -lt $d.Log.Count; $i++) { if ($d.Log[$i] -match $Pattern) { $k = $i } }; return $k }
$twoUp = @(@{ Name = 'Ethernet I226'; Guid = '{a}'; AdminEnabled = $true }, @{ Name = 'Ethernet Mgmt'; Guid = '{m}'; AdminEnabled = $true })
$dQ = Invoke-Deploy @{ Bindings = @('Ethernet I226', 'Ethernet Mgmt'); Adapters = $twoUp }
$iU = Get-LogIndex $dQ '^netcfg\.exe -u'; $iL = Get-LogIndex $dQ '^netcfg\.exe -l'
$dis = @($dQ.Log | Where-Object { $_ -match '^disable ' }); $ena = @($dQ.Log | Where-Object { $_ -match '^enable ' })
tc_check 'TEST-CIDEPLOY-070-bound-enabled-adapters-are-disabled-before-uninstall-and-re-enabled-after-install-with-confirmed-restoration' `
    (($dQ.R.outcome -eq 'DEPLOYED') -and (($dis -join ',') -eq 'disable Ethernet I226,disable Ethernet Mgmt') -and (($ena -join ',') -eq 'enable Ethernet I226,enable Ethernet Mgmt') -and
     ((Get-LogLastIndex $dQ '^disable ') -lt $iU) -and ((Get-LogIndex $dQ '^enable ') -gt $iL) -and ($null -ne $dQ.R.adapters) -and ($dQ.R.adapters.restored -eq $true) -and
     (@($dQ.R.adapters.targets).Count -eq 2) -and (@($dQ.R.adapters.targets | Where-Object { $_.originalAdminEnabled -ne $true }).Count -eq 0) -and
     (@($dQ.R.steps | Where-Object { $_.step -eq 'adapter-quiesce' -and $_.ok }).Count -eq 1) -and (@($dQ.R.steps | Where-Object { $_.step -eq 'adapter-restore' -and $_.ok }).Count -eq 1)) (Show-D $dQ)

$mixed = @(@{ Name = 'Ethernet I226'; Guid = '{a}'; AdminEnabled = $true }, @{ Name = 'Ethernet Off'; Guid = '{o}'; AdminEnabled = $false }, @{ Name = 'Ethernet Unbound'; Guid = '{u}'; AdminEnabled = $true })
$dMix = Invoke-Deploy @{ Bindings = @('Ethernet I226', 'Ethernet Off'); Adapters = $mixed }
tc_check 'TEST-CIDEPLOY-071-previously-disabled-and-unbound-adapters-are-never-touched' `
    (($dMix.R.outcome -eq 'DEPLOYED') -and (@($dMix.Log | Where-Object { $_ -match '^(disable|enable) Ethernet (Off|Unbound)$' }).Count -eq 0) -and
     (@($dMix.Log | Where-Object { $_ -match '^(disable|enable) Ethernet I226$' }).Count -eq 2) -and (@($dMix.R.adapters.targets).Count -eq 1)) (Show-D $dMix)

$dNone = Invoke-Deploy @{ Service = 'NOT_FOUND'; Bindings = @(); InstalledSha = $null }
tc_check 'TEST-CIDEPLOY-072-no-adapter-change-when-there-is-nothing-to-uninstall' `
    (($dNone.R.outcome -eq 'DEPLOYED') -and (@($dNone.Log | Where-Object { $_ -match '^(disable|enable) ' }).Count -eq 0)) (Show-D $dNone)

$dDisF = Invoke-Deploy @{ Bindings = @('Ethernet I226', 'Ethernet Mgmt'); Adapters = $twoUp; DisableFails = @('Ethernet Mgmt') }
$dDisF2 = Invoke-Deploy @{ Bindings = @('Ethernet I226', 'Ethernet Mgmt'); Adapters = $twoUp; DisableFails = @('Ethernet Mgmt'); EnableFails = @('Ethernet I226') }
tc_check 'TEST-CIDEPLOY-073-failed-disable-starts-no-uninstall-and-re-enables-what-was-disabled' `
    (($dDisF.R.outcome -eq 'FAILED') -and (@($dDisF.Log | Where-Object { $_ -match '^netcfg' }).Count -eq 0) -and ($dDisF.Log -contains 'enable Ethernet I226') -and
     ($dDisF.R.adapters.restored -eq $true) -and ($dDisF.R.reason -match 'Ethernet Mgmt') -and
     ($dDisF2.R.outcome -eq 'NEEDS_OPERATOR') -and (@($dDisF2.Log | Where-Object { $_ -match '^netcfg' }).Count -eq 0) -and ($dDisF2.R.adapters.restored -eq $false) -and ($dDisF2.R.reason -match 'Ethernet I226')) `
    ("disable-fail={0} | plus enable-fail={1}" -f (Show-D $dDisF), (Show-D $dDisF2))

$dQHang = Invoke-Deploy @{ Bindings = @('Ethernet I226', 'Ethernet Mgmt'); Adapters = $twoUp; UninstallResult = @{ Completed = $false; ExitCode = $null; Service = 'RUNNING' } }
tc_check 'TEST-CIDEPLOY-074-uninstall-left-running-still-attempts-every-re-enable-and-stays-needs-operator' `
    (($dQHang.R.outcome -eq 'NEEDS_OPERATOR') -and ($dQHang.R.reason -match 'left running') -and (@($dQHang.Log | Where-Object { $_ -match '^copy|^netcfg\.exe -l' }).Count -eq 0) -and
     ((@($dQHang.Log | Where-Object { $_ -match '^enable ' }) -join ',') -eq 'enable Ethernet I226,enable Ethernet Mgmt') -and ((Get-LogIndex $dQHang '^enable ') -gt (Get-LogIndex $dQHang '^netcfg\.exe -u'))) (Show-D $dQHang)

$dQInst = Invoke-Deploy @{ Bindings = @('Ethernet I226'); InstallResult = @{ Completed = $true; ExitCode = 1; Service = 'NOT_FOUND' } }
tc_check 'TEST-CIDEPLOY-075-failed-installation-re-enables-adapters-and-records-the-post-restore-state' `
    (($dQInst.R.outcome -eq 'FAILED') -and ($dQInst.Log -contains 'enable Ethernet I226') -and ($dQInst.R.adapters.restored -eq $true) -and ($null -ne $dQInst.R.postState) -and
     ((Get-LogIndex $dQInst '^enable ') -gt (Get-LogIndex $dQInst '^netcfg\.exe -l'))) (Show-D $dQInst)

$dNoRest = Invoke-Deploy @{ Bindings = @('Ethernet I226', 'Ethernet Mgmt'); Adapters = $twoUp; EnableNoEffect = @('Ethernet Mgmt') }
tc_check 'TEST-CIDEPLOY-076-unconfirmed-restoration-is-never-deployed' `
    (($dNoRest.R.outcome -eq 'NEEDS_OPERATOR') -and ($dNoRest.R.exitCode -eq 3) -and ($dNoRest.R.adapters.restored -eq $false) -and ($dNoRest.R.reason -match 'Ethernet Mgmt') -and
     (@($dNoRest.R.steps | Where-Object { $_.step -eq 'adapter-restore' -and -not $_.ok }).Count -eq 1)) (Show-D $dNoRest)

$dSel = Invoke-Deploy @{ SelectedImageSha = ('9' * 64) }
tc_check 'TEST-CIDEPLOY-078-a-service-image-other-than-the-staged-package-is-never-deployed' `
    (($dSel.R.outcome -eq 'FAILED') -and ($dSel.R.reason -match 'ImagePath') -and ($dSel.R.reason -match ('9' * 64)) -and ($dSel.R.postState.serviceImageSha256 -eq ('9' * 64)) -and
     (@($dSel.R.steps | Where-Object { $_.step -eq 'service-image' -and -not $_.ok }).Count -eq 1) -and ($dQ.R.postState.serviceImageSha256 -eq $pOk.Sha)) (Show-D $dSel)
$dImgU = Invoke-Deploy @{ ImageUnobservable = $true }
tc_check 'TEST-CIDEPLOY-079-an-unobservable-service-image-is-never-deployed' `
    (($dImgU.R.outcome -eq 'FAILED') -and ($dImgU.R.reason -match '(?i)service image') -and (@($dImgU.R.steps | Where-Object { $_.step -eq 'service-image' -and -not $_.ok }).Count -eq 1)) (Show-D $dImgU)

# PR #511 review (P1): restoration must survive exceptions, and a helper whose completion is not established must never
# count as restored.  Offline orchestration only; these paths are hardware-UNVERIFIED.
function Get-EnableLog($d) { return (@($d.Log | Where-Object { $_ -match '^enable ' }) -join ',') }
function Get-Entry($list, [string]$Name) { return (@($list | Where-Object { $_['name'] -eq $Name }) | Select-Object -First 1) }
function Show-R($d) { return ("{0} | phys: {1} | exception: {2} | restoreError: {3}" -f (Show-D $d), ($d.Phys -join ','), $d.R['exception'], $d.R['restoreError']) }
$twoUpQ = @{ Bindings = @('Ethernet I226', 'Ethernet Mgmt'); Adapters = $twoUp }
function Join-Over([hashtable]$A, [hashtable]$B) { $o = @{}; foreach ($k in $A.Keys) { $o[$k] = $A[$k] }; foreach ($k in $B.Keys) { $o[$k] = $B[$k] }; return $o }

$dX = Invoke-Deploy (Join-Over $twoUpQ @{ ManifestCopyThrows = $true })
tc_preds 'TEST-CIDEPLOY-080-an-exception-after-quiescing-still-re-enables-every-adapter-and-keeps-the-original-error' ([ordered]@{
    'outcome FAILED (as the caller reports a thrown deployment)' = @(($dX.R.outcome -eq 'FAILED' -and $dX.R.exitCode -eq 1), "$($dX.R.outcome)/$($dX.R.exitCode)")
    'both adapters re-enabled after the failing manifest copy'    = @(((Get-EnableLog $dX) -eq 'enable Ethernet I226,enable Ethernet Mgmt' -and (Get-LogIndex $dX '^enable ') -gt (Get-LogIndex $dX '^copy IntelAvbFilter\.man')), (Get-EnableLog $dX))
    'fake adapters are up again'                                  = @((($dX.Phys -join ',') -eq 'Ethernet I226=up,Ethernet Mgmt=up'), ($dX.Phys -join ','))
    'restoration confirmed, no restoration error'                 = @(($dX.R.adapters['restored'] -eq $true -and -not $dX.R['restoreError']), "$($dX.R.adapters['restored']) / $($dX.R['restoreError'])")
    'original exception preserved'                                = @(([string]$dX.R['exception'] -match 'scripted manifest copy failure'), $dX.R['exception'])
    'nothing installed after the exception'                       = @((@($dX.Log | Where-Object { $_ -match '^netcfg\.exe -l' }).Count -eq 0), (Show-D $dX))
    'post-failure state recorded after the restoration'           = @(($null -ne $dX.R.postState), $dX.R.postState) })

$dXq = Invoke-Deploy (Join-Over $twoUpQ @{ DisableThrows = @('Ethernet Mgmt') })
tc_preds 'TEST-CIDEPLOY-081-an-exception-inside-quiescing-keeps-every-sent-disable-and-re-enables-it' ([ordered]@{
    'no uninstall'                                       = @((@($dXq.Log | Where-Object { $_ -match '^netcfg' }).Count -eq 0), (Show-D $dXq))
    'record kept with both targets'                      = @((@($dXq.R.adapters['targets']).Count -eq 2), @($dXq.R.adapters['targets']).Count)
    're-enable attempted for both sent disables'         = @(((Get-EnableLog $dXq) -eq 'enable Ethernet I226,enable Ethernet Mgmt'), (Get-EnableLog $dXq))
    'fake adapters are up again'                         = @((($dXq.Phys -join ',') -eq 'Ethernet I226=up,Ethernet Mgmt=up'), ($dXq.Phys -join ','))
    'disable completion unknown -> NEEDS_OPERATOR'       = @(($dXq.R.outcome -eq 'NEEDS_OPERATOR' -and $dXq.R.exitCode -eq 3 -and $dXq.R.adapters['restored'] -eq $false), "$($dXq.R.outcome)/$($dXq.R.adapters['restored'])")
    'original exception preserved'                       = @(([string]$dXq.R['exception'] -match 'scripted exception from the disable call'), $dXq.R['exception'])
    'restoration error names the adapter'                = @(([string]$dXq.R['restoreError'] -match 'Ethernet Mgmt'), $dXq.R['restoreError']) })

$dXe = Invoke-Deploy (Join-Over $twoUpQ @{ EnableThrows = @('Ethernet I226') })
tc_preds 'TEST-CIDEPLOY-082-a-throwing-re-enable-does-not-stop-the-remaining-restorations' ([ordered]@{
    'the next adapter is still re-enabled'            = @(((Get-EnableLog $dXe) -eq 'enable Ethernet I226,enable Ethernet Mgmt'), (Get-EnableLog $dXe))
    'fake: Mgmt up, I226 still down'                  = @((($dXe.Phys -join ',') -eq 'Ethernet I226=down,Ethernet Mgmt=up'), ($dXe.Phys -join ','))
    'NEEDS_OPERATOR, never DEPLOYED'                  = @(($dXe.R.outcome -eq 'NEEDS_OPERATOR' -and $dXe.R.exitCode -eq 3 -and $dXe.R.adapters['restored'] -eq $false), "$($dXe.R.outcome)/$($dXe.R.adapters['restored'])")
    'enable record: thrown call is not settled'       = @(((Get-Entry $dXe.R.adapters['enable'] 'Ethernet I226') -ne $null -and (Get-Entry $dXe.R.adapters['enable'] 'Ethernet I226')['settled'] -eq $false), (Show-R $dXe))
    'restoration error names the adapter'             = @(([string]$dXe.R['restoreError'] -match 'Ethernet I226'), $dXe.R['restoreError'])
    'adapter-restore step reported failed'            = @((@($dXe.R.steps | Where-Object { $_.step -eq 'adapter-restore' -and -not $_.ok }).Count -eq 1), (Show-D $dXe)) })

$dX2 = Invoke-Deploy (Join-Over $twoUpQ @{ ManifestCopyThrows = $true; EnableFails = @('Ethernet Mgmt') })
tc_preds 'TEST-CIDEPLOY-083-the-original-error-and-the-restoration-error-are-kept-separately' ([ordered]@{
    'NEEDS_OPERATOR'                          = @(($dX2.R.outcome -eq 'NEEDS_OPERATOR' -and $dX2.R.exitCode -eq 3), "$($dX2.R.outcome)/$($dX2.R.exitCode)")
    'exception = only the original error'     = @(([string]$dX2.R['exception'] -match 'scripted manifest copy failure' -and [string]$dX2.R['exception'] -notmatch 'Ethernet Mgmt'), $dX2.R['exception'])
    'restoreError = only the cleanup error'   = @(([string]$dX2.R['restoreError'] -match 'Ethernet Mgmt' -and [string]$dX2.R['restoreError'] -notmatch 'manifest'), $dX2.R['restoreError'])
    'adapter record error = cleanup error'    = @(([string]$dX2.R.adapters['error'] -match 'Ethernet Mgmt'), $dX2.R.adapters['error']) })

$dU = Invoke-Deploy (Join-Over $twoUpQ @{ EnableUnsettled = @('Ethernet Mgmt') })
$uE = Get-Entry $dU.R.adapters['enable'] 'Ethernet Mgmt'; $uF = Get-Entry $dU.R.adapters['final'] 'Ethernet Mgmt'
tc_preds 'TEST-CIDEPLOY-084-an-enable-helper-timeout-with-unconfirmed-termination-is-not-restored-even-when-the-adapter-reads-up' ([ordered]@{
    'precondition: the adapter reads Up (unlike TEST-076)'   = @((($dU.Phys -join ',') -eq 'Ethernet I226=up,Ethernet Mgmt=up' -and $null -ne $uF -and $uF['adminEnabled'] -eq $true), "$($dU.Phys -join ',') / final $($uF | Out-String)")
    'NEEDS_OPERATOR, never DEPLOYED'                         = @(($dU.R.outcome -eq 'NEEDS_OPERATOR' -and $dU.R.exitCode -eq 3), "$($dU.R.outcome)/$($dU.R.exitCode)")
    'restored false'                                         = @(($dU.R.adapters['restored'] -eq $false), $dU.R.adapters['restored'])
    'helper evidence kept (TIMEOUT, unconfirmed, unsettled)' = @(($null -ne $uE -and $uE['status'] -eq 'TIMEOUT' -and [string]$uE['disposition'] -match 'unconfirmed' -and $uE['settled'] -eq $false), (Show-R $dU))
    'restoration error names adapter and open helper'        = @(([string]$dU.R['restoreError'] -match 'Ethernet Mgmt' -and [string]$dU.R['restoreError'] -match '(?i)may still'), $dU.R['restoreError']) })

$dUd = Invoke-Deploy (Join-Over $twoUpQ @{ DisableUnsettled = @('Ethernet Mgmt') })
tc_preds 'TEST-CIDEPLOY-085-an-unsettled-disable-helper-keeps-needs-operator-after-a-completed-re-enable' ([ordered]@{
    'no uninstall'                         = @((@($dUd.Log | Where-Object { $_ -match '^netcfg' }).Count -eq 0), (Show-D $dUd))
    'both re-enabled, fake reads Up'       = @(((Get-EnableLog $dUd) -eq 'enable Ethernet I226,enable Ethernet Mgmt' -and ($dUd.Phys -join ',') -eq 'Ethernet I226=up,Ethernet Mgmt=up'), "$(Get-EnableLog $dUd) / $($dUd.Phys -join ',')")
    'NEEDS_OPERATOR, restored false'       = @(($dUd.R.outcome -eq 'NEEDS_OPERATOR' -and $dUd.R.exitCode -eq 3 -and $dUd.R.adapters['restored'] -eq $false), "$($dUd.R.outcome)/$($dUd.R.adapters['restored'])")
    'disable record kept unsettled'        = @(((Get-Entry $dUd.R.adapters['disable'] 'Ethernet Mgmt') -ne $null -and (Get-Entry $dUd.R.adapters['disable'] 'Ethernet Mgmt')['settled'] -eq $false), (Show-R $dUd)) })

# The real helper-result mapping (the fake above bypasses it): only a helper that COMPLETED, or never started, is settled.
$mapCases = [ordered]@{
    'completed ok'            = @(@{ status = 'COMPLETED'; exitCode = 0; stdout = "AVBADMIN:done`n"; stderr = ''; pid = 11; disposition = 'exited'; elapsedMs = 5; error = $null }, $true, $true)
    'completed cmdlet error'  = @(@{ status = 'COMPLETED'; exitCode = 2; stdout = ''; stderr = 'access denied'; pid = 11; disposition = 'exited'; elapsedMs = 5; error = $null }, $false, $true)
    'timeout terminated'      = @(@{ status = 'TIMEOUT'; exitCode = $null; stdout = ''; stderr = ''; pid = 11; disposition = 'terminated'; elapsedMs = 60000; error = $null }, $false, $false)
    'timeout unconfirmed'     = @(@{ status = 'TIMEOUT'; exitCode = $null; stdout = ''; stderr = ''; pid = 11; disposition = 'termination unconfirmed after 5s (helper PID 11 may still be running)'; elapsedMs = 65000; error = $null }, $false, $false)
    'exited, output pending'  = @(@{ status = 'TIMEOUT'; exitCode = 0; stdout = ''; stderr = ''; pid = 11; disposition = 'exited'; elapsedMs = 60000; error = 'helper output not collected within 60s' }, $false, $false)
    'never started'           = @(@{ status = 'FAILED'; exitCode = $null; stdout = ''; stderr = ''; pid = $null; disposition = 'not started'; elapsedMs = 1; error = 'helper could not be run: x' }, $false, $true)
    'failed after start'      = @(@{ status = 'FAILED'; exitCode = $null; stdout = ''; stderr = ''; pid = 11; disposition = 'not started'; elapsedMs = 1; error = 'helper could not be run: y' }, $false, $false)
}
$mapBad = @(foreach ($k in $mapCases.Keys) {
    try { $m = ConvertTo-AvbAdapterAdminResult -Helper $mapCases[$k][0] -Enabled $true
          if (($m['Ok'] -ne $mapCases[$k][1]) -or ($m['Settled'] -ne $mapCases[$k][2]) -or ($m['Status'] -ne $mapCases[$k][0].status) -or ($m['Disposition'] -ne $mapCases[$k][0].disposition)) { "$k (Ok=$($m['Ok']) Settled=$($m['Settled']) Status=$($m['Status']))" } }
    catch { "$k (threw: $($_.Exception.Message))" } })
tc_check 'TEST-CIDEPLOY-086-helper-results-are-settled-only-when-the-helper-completed-or-never-started' ($mapBad.Count -eq 0) ("wrong: " + ($mapBad -join '; '))

tc_check 'TEST-CIDEPLOY-077-management-adapter-is-quiesced-and-the-risk-names-it' `
    ((@($dQ.R.adapters.targets | Where-Object { $_.name -eq 'Ethernet Mgmt' }).Count -eq 1) -and ($dQ.R.managementRisk -match "management adapter 'Ethernet Mgmt'") -and ($dQ.R.managementRisk -match '(?i)disabled')) $dQ.R.managementRisk

# Process-termination policy for the unattended deployment library (AST, not text).  Violations:
#   - Stop-Process / kill / spps, taskkill, tskill, wmic, and Invoke-CimMethod/Invoke-WmiMethod with Terminate;
#   - any .Kill() / .Terminate() member call, EXCEPT inside Invoke-AvbBoundedPowerShell on a variable that this function
#     assigns exactly once from [System.Diagnostics.Process]::Start(...) (an initial $null is allowed) before the call;
#   - a member call whose name is not a constant (cannot be verified).
# Returns violation strings (empty = compliant).
function Test-AvbTerminationPolicy {
    param([string]$Source)
    $tok = $null; $perr = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$tok, [ref]$perr)
    if (@($perr).Count -gt 0) { return "unparseable source: $(@($perr)[0].Message)" }
    $v = @()
    foreach ($c in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $n = [string]$c.GetCommandName()
        if ($n -match '^(?i)(Stop-Process|kill|spps|taskkill(\.exe)?|tskill(\.exe)?|wmic(\.exe)?)$') { $v += "line $($c.Extent.StartLineNumber): process termination command '$n'" }
        elseif ($n -match '^(?i)Invoke-(Cim|Wmi)Method$' -and $c.Extent.Text -match '(?i)Terminate') { $v += "line $($c.Extent.StartLineNumber): $n Terminate" }
    }
    foreach ($m in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
        if ($m.Member -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { $v += "line $($m.Extent.StartLineNumber): dynamic member call '$($m.Extent.Text)' cannot be verified"; continue }
        $name = [string]$m.Member.Value
        if ($name -notmatch '^(?i)(Kill|Terminate)$') { continue }
        $fn = $m.Parent; while ($null -ne $fn -and $fn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }
        if ($null -eq $fn -or $fn.Name -ne 'Invoke-AvbBoundedPowerShell') { $v += "line $($m.Extent.StartLineNumber): .$name() outside Invoke-AvbBoundedPowerShell"; continue }
        if ($m.Static -or $m.Expression -isnot [System.Management.Automation.Language.VariableExpressionAst]) { $v += "line $($m.Extent.StartLineNumber): .$name() target is not the helper's process variable"; continue }
        $var = $m.Expression.VariablePath.UserPath
        $assigns = @($fn.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                                   $x.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $x.Left.VariablePath.UserPath -ieq $var }, $true))
        $isStart = {
            param($a)
            # An expression right-hand side is a CommandExpressionAst; a pipeline form is accepted only with one element.
            $ce = $a.Right
            if ($ce -is [System.Management.Automation.Language.PipelineAst]) { if ($ce.PipelineElements.Count -ne 1) { return $false }; $ce = $ce.PipelineElements[0] }
            if ($ce -isnot [System.Management.Automation.Language.CommandExpressionAst]) { return $false }
            $e = $ce.Expression
            return ($e -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $e.Static -and
                    $e.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and [string]$e.Member.Value -ieq 'Start' -and
                    $e.Expression -is [System.Management.Automation.Language.TypeExpressionAst] -and
                    $e.Expression.TypeName.FullName -match '^(?i)(System\.)?Diagnostics\.Process$')
        }
        $starts = @($assigns | Where-Object { & $isStart $_ })
        $nulls = @($assigns | Where-Object { $_.Right.Extent.Text -eq '$null' })
        $paramUse = @($fn.FindAll({ param($x) $x -is [System.Management.Automation.Language.ParameterAst] -and $x.Name.VariablePath.UserPath -ieq $var }, $true))
        if ($starts.Count -ne 1 -or ($assigns.Count - $starts.Count - $nulls.Count) -ne 0 -or $paramUse.Count -gt 0) {
            $v += "line $($m.Extent.StartLineNumber): .$name() target `$$var is not solely the process started by this helper (starts=$($starts.Count) other assignments=$($assigns.Count - $starts.Count - $nulls.Count) parameter=$($paramUse.Count))"
        } elseif ($starts[0].Extent.EndOffset -gt $m.Extent.StartOffset) {
            $v += "line $($m.Extent.StartLineNumber): .$name() precedes the helper's process start"
        }
    }
    return $v   # callers collect with @(...)
}

# Adapter-administration policy for the unattended deployment library (#510 design A, AST/tokens, not text).  The only
# permitted Disable-NetAdapter / Enable-NetAdapter text is inside the ONE single-quoted here-string assigned to
# $AvbHilAdapterAdminScript, and that variable is read only inside Invoke-AvbAdapterAdminChange (the bounded helper the
# deployment calls for the recorded adapters).  Violations:
#   - a non-comment token containing Disable-NetAdapter / Enable-NetAdapter outside that here-string;
#   - none or more than one assignment of $AvbHilAdapterAdminScript, or one whose value is not a single-quoted here-string;
#   - a read of $AvbHilAdapterAdminScript outside Invoke-AvbAdapterAdminChange.
# Returns @{ Violations; AllowedExtent } (AllowedExtent: the here-string assignment's text, excluded from the text scan).
function Test-AvbAdapterAdminPolicy {
    param([string]$Source)
    $tok = $null; $perr = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$tok, [ref]$perr)
    if (@($perr).Count -gt 0) { return @{ Violations = @("unparseable source: $(@($perr)[0].Message)"); AllowedExtent = $null } }
    $v = @(); $allowed = $null
    $assigns = @($ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                                 $x.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $x.Left.VariablePath.UserPath -ieq 'AvbHilAdapterAdminScript' }, $true))
    if ($assigns.Count -ne 1) { $v += "expected exactly one assignment of `$AvbHilAdapterAdminScript, found $($assigns.Count)" }
    else {
        $rhs = $assigns[0].Right
        if ($rhs -is [System.Management.Automation.Language.CommandExpressionAst]) { $rhs = $rhs.Expression }
        if ($rhs -isnot [System.Management.Automation.Language.StringConstantExpressionAst] -or $rhs.StringConstantType -ne 'SingleQuotedHereString') {
            $v += "line $($assigns[0].Extent.StartLineNumber): `$AvbHilAdapterAdminScript is not a single-quoted here-string"
        } else { $allowed = $assigns[0].Extent }
    }
    foreach ($t in @($tok)) {
        if ($t.Kind -eq 'Comment') { continue }
        if ($t.Text -notmatch '(?i)(Disable|Enable)-NetAdapter') { continue }
        if ($null -ne $allowed -and $t.Extent.StartOffset -ge $allowed.StartOffset -and $t.Extent.EndOffset -le $allowed.EndOffset) { continue }
        $v += "line $($t.Extent.StartLineNumber): adapter administration outside `$AvbHilAdapterAdminScript"
    }
    foreach ($r in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.VariableExpressionAst] -and $x.VariablePath.UserPath -ieq 'AvbHilAdapterAdminScript' }, $true)) {
        if ($assigns.Count -ge 1 -and $r.Parent -eq $assigns[0]) { continue }
        $fn = $r.Parent; while ($null -ne $fn -and $fn -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }
        if ($null -eq $fn -or $fn.Name -ne 'Invoke-AvbAdapterAdminChange') { $v += "line $($r.Extent.StartLineNumber): `$AvbHilAdapterAdminScript read outside Invoke-AvbAdapterAdminChange" }
    }
    return @{ Violations = $v; AllowedExtent = $allowed }
}

$dd = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\lib\DriverDeploy.ps1'))
$adminPol = if (Get-Command Test-AvbAdapterAdminPolicy -ErrorAction SilentlyContinue) { Test-AvbAdapterAdminPolicy -Source $dd } else { @{ Violations = @('Test-AvbAdapterAdminPolicy missing'); AllowedExtent = $null } }
# The text scan covers everything except the one permitted here-string (whose content Test-AvbAdapterAdminPolicy pins).
$ddScan = if ($null -ne $adminPol.AllowedExtent) { $dd.Remove($adminPol.AllowedExtent.StartOffset, $adminPol.AllowedExtent.EndOffset - $adminPol.AllowedExtent.StartOffset) } else { $dd }
$code = ($ddScan -split "`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
# Process termination is checked STRUCTURALLY (Test-AvbTerminationPolicy below): netcfg, installers and unrelated
# processes are never terminated; the only permitted termination is the read-only query helper that
# Invoke-AvbBoundedPowerShell itself started (PR #494 review r4641317470, Q 2026-11-20).
# Package-store access (#442): the former bare word "DriverStore" here also rejected the read-only inventory; the store is
# now checked structurally by Test-AvbPackageStorePolicy (TEST-CIDEPLOY-016c, applied to this file at the end).
$forbiddenText = [regex]::Matches($code, '(?i)Read-Host|Restart-Computer|shutdown|Disable-NetAdapter|Enable-NetAdapter|Restart-Service|Stop-Service|PendingFileRenameOperations"\s*-Value|Set-ItemProperty') | ForEach-Object { $_.Value }
$termViol = @(if (Get-Command Test-AvbTerminationPolicy -ErrorAction SilentlyContinue) { Test-AvbTerminationPolicy -Source $dd } else { 'Test-AvbTerminationPolicy missing' })
tc_check 'TEST-CIDEPLOY-016-unattended-path-never-prompts-reboots-deletes-driverstore-or-restarts-eventlog-and-administers-adapters-only-in-the-510-helper' `
    (@($forbiddenText).Count -eq 0 -and $termViol.Count -eq 0 -and @($adminPol.Violations).Count -eq 0) `
    ("forbidden operation found in tools/lib/DriverDeploy.ps1: text=[{0}] termination=[{1}] adapter-admin=[{2}]" -f (@($forbiddenText) -join ', '), ($termViol -join '; '), (@($adminPol.Violations) -join '; '))

# Negative and positive controls for the adapter-administration policy itself (#510).
$adminOk = "`$AvbHilAdapterAdminScript = @'`nparam(`$n, `$e) if (`$e) { Enable-NetAdapter -Name `$n -Confirm:`$false } else { Disable-NetAdapter -Name `$n -Confirm:`$false }`n'@`n" +
           "function Invoke-AvbAdapterAdminChange { `$s = `$AvbHilAdapterAdminScript; `$s }"
$adminCases = [ordered]@{
    'cmdlet called directly in a function'      = "$adminOk`nfunction Invoke-Other { Disable-NetAdapter -Name x -Confirm:`$false }"
    'cmdlet hidden in another string'           = "$adminOk`n`$other = 'Enable-NetAdapter -Name x'"
    'second assignment of the script variable'  = "$adminOk`n`$AvbHilAdapterAdminScript = 'Disable-NetAdapter'"
    'script variable read outside the helper'   = "$adminOk`nfunction Invoke-Other { & ([scriptblock]::Create(`$AvbHilAdapterAdminScript)) }"
    'script variable is a double-quoted string' = "`$AvbHilAdapterAdminScript = `"Disable-NetAdapter`"`nfunction Invoke-AvbAdapterAdminChange { `$AvbHilAdapterAdminScript }"
}
$adminBad = @()
$okRes = Test-AvbAdapterAdminPolicy -Source $adminOk
if (@($okRes.Violations).Count -ne 0) { $adminBad += "compliant source rejected: $(@($okRes.Violations) -join '; ')" }
foreach ($k in $adminCases.Keys) { if (@((Test-AvbAdapterAdminPolicy -Source $adminCases[$k]).Violations).Count -eq 0) { $adminBad += "not rejected: $k" } }
tc_check 'TEST-CIDEPLOY-016b-adapter-administration-policy-accepts-only-the-single-helper-script' ($adminBad.Count -eq 0) ($adminBad -join '; ')

# Negative and positive controls for the termination policy itself: it must reject termination outside the helper,
# of a different process, of a reassigned variable, through an expression, by name, or dynamically - and accept the
# one permitted shape.
$helperOk = @'
function Invoke-AvbBoundedPowerShell {
    $p = $null
    $p = [System.Diagnostics.Process]::Start($psi)
    if (-not $p.WaitForExit(1000)) { $p.Kill() }
}
'@
$termCases = [ordered]@{
    'kill outside the helper function'      = @('function Invoke-Other { $p = [System.Diagnostics.Process]::Start($psi); $p.Kill() }', $true)
    'kill at script level'                  = @('$p = [System.Diagnostics.Process]::Start($psi); $p.Kill()', $true)
    'kill of a different process'           = @('function Invoke-AvbBoundedPowerShell { $p = [System.Diagnostics.Process]::Start($psi); $q = Get-Process -Name netcfg; $q.Kill() }', $true)
    'target reassigned to another process'  = @('function Invoke-AvbBoundedPowerShell { $p = [System.Diagnostics.Process]::Start($psi); $p = Get-Process -Name netcfg; $p.Kill() }', $true)
    'target is a parameter'                 = @('function Invoke-AvbBoundedPowerShell { param($p) $p.Kill() }', $true)
    'kill before the start'                 = @('function Invoke-AvbBoundedPowerShell { $p = $null; $p.Kill(); $p = [System.Diagnostics.Process]::Start($psi) }', $true)
    'kill through an expression'            = @('function Invoke-AvbBoundedPowerShell { [System.Diagnostics.Process]::GetProcessById(4242).Kill() }', $true)
    'Stop-Process netcfg'                   = @('Stop-Process -Name netcfg -Force', $true)
    'kill alias'                            = @('kill -Id 4242', $true)
    'taskkill'                              = @('taskkill.exe /F /IM netcfg.exe', $true)
    'CIM Terminate'                         = @('Get-CimInstance Win32_Process -Filter "Name=''netcfg.exe''" | Invoke-CimMethod -MethodName Terminate', $true)
    'WMI Terminate member'                  = @('function Invoke-AvbBoundedPowerShell { $w = Get-WmiObject Win32_Process; $w.Terminate() }', $true)
    'dynamic member call'                   = @('function Invoke-AvbBoundedPowerShell { $p = [System.Diagnostics.Process]::Start($psi); $m = ''Kill''; $p.$m() }', $true)
    'permitted helper shape'                = @($helperOk, $false)
    'no termination at all'                 = @('function Get-X { Get-Process -Name netcfg }', $false)
}
$termBad = @()
if (Get-Command Test-AvbTerminationPolicy -ErrorAction SilentlyContinue) {
    foreach ($k in $termCases.Keys) {
        $vv = @(Test-AvbTerminationPolicy -Source $termCases[$k][0])
        if (($vv.Count -gt 0) -ne $termCases[$k][1]) { $termBad += "$k -> violations=$($vv.Count) [$($vv -join ' | ')]" }
    }
} else { $termBad += 'Test-AvbTerminationPolicy missing' }
tc_check 'TEST-CIDEPLOY-016a-termination-policy-rejects-every-termination-except-the-helper-own-started-process' ($termBad.Count -eq 0) ($termBad -join '; ')

# --- Service state from codes, never from localized text (CI run 41500818916: German Windows prints
#     "OpenService FEHLER 1060", the old parser expected "FAILED 1060" and reported UNKNOWN instead of NOT_FOUND) ---
$haveSvc = [bool](Get-Command ConvertTo-AvbServiceState -ErrorAction SilentlyContinue) -and [bool](Get-Command Get-AvbServiceState -ErrorAction SilentlyContinue)
if ($haveSvc) {
    $map = [ordered]@{
        'absent (Win32 1060)'        = @(@{ Win32Error = 1060; Status = $null }, '^NOT_FOUND$')
        'RUNNING (4)'                = @(@{ Win32Error = $null; Status = 4 }, '^RUNNING$')
        'STOPPED (1)'                = @(@{ Win32Error = $null; Status = 1 }, '^STOPPED$')
        'STOP_PENDING (3)'           = @(@{ Win32Error = $null; Status = 3 }, '^STOP_PENDING$')
        'START_PENDING (2)'          = @(@{ Win32Error = $null; Status = 2 }, '^START_PENDING$')
        'access denied (Win32 5)'    = @(@{ Win32Error = 5; Status = $null }, '^UNKNOWN:ACCESS_DENIED')
        'other Win32 error'          = @(@{ Win32Error = 1062; Status = $null }, '^UNKNOWN:WIN32_ERROR_1062')
        'malformed status code'      = @(@{ Win32Error = $null; Status = 99 }, '^UNKNOWN:MALFORMED')
        'error and status together'  = @(@{ Win32Error = 1060; Status = 4 }, '^UNKNOWN:MALFORMED')
        'unresolved (no code at all)'= @(@{ Win32Error = $null; Status = $null }, '^UNKNOWN:UNRESOLVED')
    }
    $bad = @(foreach ($k in $map.Keys) { $s = ConvertTo-AvbServiceState -Probe $map[$k][0]; if ($s -notmatch $map[$k][1]) { "$k -> '$s'" } })
    tc_check 'TEST-CIDEPLOY-017-service-state-is-derived-from-scm-codes-for-every-case' ($bad.Count -eq 0) ($bad -join '; ')
    # Real, read-only probe on this machine (any UI language; the HIL runner is German).
    $absent = Get-AvbServiceState -Name ('AvbNoSuchService_' + (Get-Random))
    $evlog = Get-AvbServiceState -Name 'EventLog'
    $realSs = ([regex]::Match($dd, '(?s)ServiceState\s*=\s*\{.*?\n\s{8}\}')).Value
    tc_check 'TEST-CIDEPLOY-018-real-probe-reports-an-absent-service-as-not-found-without-parsing-localized-text' `
        (($absent -eq 'NOT_FOUND') -and ($evlog -eq 'RUNNING') -and ($realSs -match 'Get-AvbServiceState') -and ($code -notmatch 'FAILED 1060') -and ($code -notmatch 'sc\.exe')) `
        ("absent={0} EventLog={1} realServiceState={2}" -f $absent, $evlog, ($realSs -replace '\s+', ' '))
} else {
    tc_fail 'TEST-CIDEPLOY-017-service-state-is-derived-from-scm-codes-for-every-case' 'ConvertTo-AvbServiceState / Get-AvbServiceState missing in tools/lib/DriverDeploy.ps1'
    tc_fail 'TEST-CIDEPLOY-018-real-probe-reports-an-absent-service-as-not-found-without-parsing-localized-text' 'Get-AvbServiceState missing in tools/lib/DriverDeploy.ps1'
}

# --- netcfg -u must be confirmed (exit 0, service released, no binding) before the image is replaced; the state after a
#     failed deployment is recorded for the machine_ok decision ---
$dRc = Invoke-Deploy @{ Bindings = @(); UninstallResult = @{ Completed = $true; ExitCode = 1; Service = 'NOT_FOUND' } }
$dUnk = Invoke-Deploy @{ UninstallResult = @{ Completed = $true; ExitCode = 0; Service = 'UNKNOWN:UNRESOLVED (probe)' } }
$noTouch = { param($d) @($d.Log | Where-Object { $_ -match '^copy|^netcfg\.exe -l' }).Count -eq 0 }
tc_check 'TEST-CIDEPLOY-019-nonzero-netcfg-exit-or-unresolved-state-after-uninstall-never-reaches-installation-and-records-post-state' `
    (($dRc.R.outcome -eq 'FAILED') -and ($dRc.R.reason -match 'netcfg -u returned rc 1') -and (& $noTouch $dRc) -and ($null -ne $dRc.R.postState) -and ($dRc.R.postState.service -eq 'NOT_FOUND') -and
     ($dUnk.R.outcome -eq 'FAILED') -and ($dUnk.R.reason -match 'UNKNOWN') -and (& $noTouch $dUnk) -and ($null -ne $dUnk.R.postState) -and ($dUnk.R.postState.service -match '^UNKNOWN')) `
    ("rc1={0} post={1} | unknown={2} post={3}" -f (Show-D $dRc), $(if ($dRc.R.postState) { $dRc.R.postState.service }), (Show-D $dUnk), $(if ($dUnk.R.postState) { $dUnk.R.postState.service }))

# ---------------------------------------------------------------------------------------------------------
# Serialization (CI case 10)
# ---------------------------------------------------------------------------------------------------------
$lp = Join-Path $Tmp 'hil.lock'
$alive = { param($Id) $true }; $dead = { param($Id) $false }; $noSleep = { param($s) }
$env:GITHUB_RUN_ID = '500'; $env:GITHUB_RUN_ATTEMPT = '1'; $env:GITHUB_JOB = 'hil'; $env:HIL_CONFIGURATION = 'Debug'
$a = Enter-AvbHilLock -Kind 'ci' -Label 'hil Debug' -Path $lp -IsProcessAlive $alive -Sleep $noSleep
$env:GITHUB_RUN_ID = ''; $env:GITHUB_JOB = ''
$b = Enter-AvbHilLock -Kind 'local' -Label 'LocalSuites' -Path $lp -WaitSeconds 30 -IsProcessAlive $dead -IsCiJobActive { $true } -Sleep $noSleep
tc_check 'TEST-CIDEPLOY-020-operator-run-cannot-enter-while-a-ci-job-holds-the-machine' ($a.Ok -and -not $b.Ok -and $b.Why -match 'may still own this runner|is executing on this runner' -and $b.Waited -eq 30) ("ci={0} local={1} why={2} waited={3}" -f $a.Ok, $b.Ok, $b.Why, $b.Waited)

# RED regression: GitHub's matrix legs have the SAME GITHUB_JOB but must never share lock ownership.
# A live worker on a second runner instance is not a stale CI owner, even on the same physical host.
$env:GITHUB_RUN_ID = '500'; $env:GITHUB_JOB = 'hil'; $env:HIL_CONFIGURATION = 'Release'
$originalBytes = [IO.File]::ReadAllBytes($lp)
$live = Enter-AvbHilLock -Kind 'ci' -Label 'hil Release' -Path $lp -WaitSeconds 0 -IsProcessAlive $alive -IsCiJobActive { param($owner) $true } -Sleep $noSleep
$stillOwned = (Test-Path -LiteralPath $lp) -and
    ([Convert]::ToBase64String([IO.File]::ReadAllBytes($lp)) -eq [Convert]::ToBase64String($originalBytes))
tc_check 'TEST-CIDEPLOY-021a-live-matrix-leg-lock-cannot-be-stolen-by-another-leg' `
    ($a.Ok -and -not $live.Ok -and $stillOwned -and $null -eq $live.PreviousOwner) `
    ("acquired={0} stolen={1} unchanged={2} reason={3}" -f $a.Ok, $live.Ok, $stillOwned, $live.Why)
$alienCtx = Resolve-AvbHilLockContext -Path $lp -GitHub @{ runId = '500'; runAttempt = '1'; job = 'hil'; configuration = 'Release' } -Ancestors @()
tc_check 'TEST-CIDEPLOY-021b-matrix-legs-with-the-same-job-name-have-distinct-lock-ownership' `
    (-not $alienCtx.Owned) ("foreign lock owned={0} how={1}" -f $alienCtx.Owned, $alienCtx.How)

# Different workflow runs targeting the same physical host must also keep a live owner intact.
$env:GITHUB_RUN_ID = '501'
$crossRun = Enter-AvbHilLock -Kind 'ci' -Label 'hil Release in other run' -Path $lp -WaitSeconds 0 -IsProcessAlive $alive -IsCiJobActive { param($owner) $true } -Sleep $noSleep
tc_check 'TEST-CIDEPLOY-021d-a-second-workflow-run-cannot-steal-a-live-ci-lock' `
    (-not $crossRun.Ok -and (Test-Path -LiteralPath $lp) -and
     ([Convert]::ToBase64String([IO.File]::ReadAllBytes($lp)) -eq [Convert]::ToBase64String($originalBytes))) `
    ("stolen={0} reason={1}" -f $crossRun.Ok, $crossRun.Why)
$env:GITHUB_RUN_ID = '500'

# Proven interrupted owner: only a conclusive worker-exited check permits recorded stale takeover.
$c = Enter-AvbHilLock -Kind 'ci' -Label 'hil Release' -Path $lp -WaitSeconds 0 -IsProcessAlive $dead -IsCiJobActive { param($owner) $false } -Sleep $noSleep
tc_check 'TEST-CIDEPLOY-021c-confirmed-dead-ci-owner-can-be-replaced-with-incident-evidence' `
    ($c.Ok -and $null -ne $c.PreviousOwner -and $c.PreviousOwner.owner.job -eq 'hil' -and
     $c.PreviousOwner.why -match 'did not release|no longer running|confirmed') `
    ("ok={0} prev={1}" -f $c.Ok, $(if ($c.PreviousOwner) { $c.PreviousOwner.why }))
$x = Exit-AvbHilLock -Owner $a.Owner -Path $lp
$y = Exit-AvbHilLock -Owner $c.Owner -Path $lp
tc_check 'TEST-CIDEPLOY-022-only-the-owner-releases' ((-not $x.Ok) -and $y.Ok -and -not (Test-Path -LiteralPath $lp)) ("foreign={0} own={1}" -f $x.Why, $y.Ok)
$env:GITHUB_RUN_ID = ''; $env:GITHUB_RUN_ATTEMPT = ''; $env:GITHUB_JOB = ''; $env:HIL_CONFIGURATION = ''
$l1 = Enter-AvbHilLock -Kind 'local' -Label 'LocalSuites A' -Path $lp -IsProcessAlive $alive -Sleep $noSleep
$l2 = Enter-AvbHilLock -Kind 'local' -Label 'LocalSuites B' -Path $lp -WaitSeconds 0 -IsProcessAlive $alive -Sleep $noSleep
$l3 = Enter-AvbHilLock -Kind 'local' -Label 'LocalSuites C' -Path $lp -WaitSeconds 0 -IsProcessAlive $dead -Sleep $noSleep
tc_check 'TEST-CIDEPLOY-023-live-owner-blocks-dead-local-owner-is-stale' ($l1.Ok -and -not $l2.Ok -and $l3.Ok -and $l3.PreviousOwner.why -match 'no longer running') ("A={0} B={1} C={2}" -f $l1.Ok, $l2.Ok, $l3.Ok)
$null = Exit-AvbHilLock -Owner $l3.Owner -Path $lp
# Concurrency: two real processes race for the same lock; exactly one wins.
$race = Join-Path $Tmp 'race.lock'
$raceScript = Join-Path $Tmp 'race.ps1'
@"
. '$((Join-Path $RepoRoot 'tools\lib\HilLock.ps1').Replace("'", "''"))'
`$r = Enter-AvbHilLock -Kind 'local' -Label `$args[0] -Path '$($race.Replace("'", "''"))' -WaitSeconds 0
if (`$r.Ok) { Start-Sleep -Seconds 4; exit 0 } else { exit 7 }
"@ | Set-Content -LiteralPath $raceScript -Encoding UTF8
$procs = @(1..4 | ForEach-Object { Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $raceScript, "racer$_" -PassThru -WindowStyle Hidden })
foreach ($p in $procs) { $null = $p.Handle }
foreach ($p in $procs) { $p.WaitForExit(60000) | Out-Null }
$codes = @($procs | ForEach-Object { $_.ExitCode } | Sort-Object)
tc_check 'TEST-CIDEPLOY-024-concurrent-processes-exactly-one-acquires' (($codes -join ',') -eq '0,7,7,7') "exit codes: $($codes -join ',')"


# Every lock mutation (create, stale reclaim, release) must respect the same named mutex.
# These tests use a separate real process holding that mutex, not a simulated boolean.
$mutexWorker = Join-Path $Tmp 'hold-mutex.ps1'
@'
param([string]$Ready)
$gate = [System.Threading.Mutex]::new($false, 'Global\IntelAvbFilter-HIL-Lock-Recovery')
$held = $false
try {
    $held = $gate.WaitOne(10000)
    if (-not $held) { exit 2 }
    [IO.File]::WriteAllText($Ready, 'held')
    Start-Sleep -Milliseconds 2200
} finally {
    if ($held) { $gate.ReleaseMutex() }
    $gate.Dispose()
}
'@ | Set-Content -LiteralPath $mutexWorker -Encoding UTF8
$mutexFailures = @()
foreach ($operation in @('create', 'release')) {
    $mp = Join-Path $Tmp "mutex-$operation.lock"
    $ready = Join-Path $Tmp "mutex-$operation.ready"
    $owned = $null
    if ($operation -eq 'release') {
        $owned = Enter-AvbHilLock -Kind 'local' -Label 'release target' -Path $mp -WaitSeconds 0
        if (-not $owned.Ok) { $mutexFailures += 'could not establish release target' }
    }
    $child = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $mutexWorker, $ready -PassThru -WindowStyle Hidden
    try {
        $readySeen = $false
        for ($i = 0; $i -lt 200; $i++) {
            if (Test-Path -LiteralPath $ready) { $readySeen = $true; break }
            Start-Sleep -Milliseconds 50
        }
        if (-not $readySeen) { $mutexFailures += "${operation}: mutex not acquired by child" }
        else {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $result = if ($operation -eq 'create') {
                Enter-AvbHilLock -Kind 'local' -Label 'create target' -Path $mp -WaitSeconds 0
            } else {
                Exit-AvbHilLock -Owner $owned.Owner -Path $mp
            }
            $sw.Stop()
            if (-not $result.Ok -or $sw.ElapsedMilliseconds -lt 1100) {
                $mutexFailures += "${operation}: result=$($result.Ok) elapsed=$($sw.ElapsedMilliseconds)ms; did not wait for mutex"
            }
            if ($operation -eq 'create' -and $result.Ok) { $null = Exit-AvbHilLock -Owner $result.Owner -Path $mp }
        }
    } finally {
        $null = $child.WaitForExit(20000)
        if (-not $child.HasExited) { $child.Kill() }
        $child.Dispose()
        if (Test-Path -LiteralPath $mp) { Remove-Item -LiteralPath $mp -Force }
    }
}
tc_check 'TEST-CIDEPLOY-024a-create-and-release-share-the-stale-recovery-mutex' ($mutexFailures.Count -eq 0) ($mutexFailures -join '; ')
# Build exclusion: a build writes the artifacts a HIL run verifies and executes (LocalSuites_20261029_005219: a build
# outside the run overwrote them mid-run - 12 SHA256 mismatches, a failed relink of a running test).
$bl = Join-Path $Tmp 'build.lock'
$haveBx = [bool](Get-Command Enter-AvbHilBuildExclusion -ErrorAction SilentlyContinue)
tc_check 'TEST-CIDEPLOY-025a-build-exclusion-function-present' $haveBx 'Enter-AvbHilBuildExclusion missing in tools/lib/HilLock.ps1'
if ($haveBx) {
    $env:GITHUB_RUN_ID = ''; $env:GITHUB_RUN_ATTEMPT = ''; $env:GITHUB_JOB = ''
    $bx = Enter-AvbHilBuildExclusion -Label 'Build-Tests Debug' -Path $bl -Ancestors @()
    $held = Read-AvbHilLock -Path $bl
    $rel = Exit-AvbHilLock -Owner $bx.Owner -Path $bl
    tc_check 'TEST-CIDEPLOY-025b-attended-build-without-owner-context-holds-the-lock-for-its-duration' `
        ($bx.Ok -and $bx.How -eq 'acquired' -and $null -ne $held -and $held.kind -eq 'local' -and $held.label -eq 'Build-Tests Debug' -and $rel.Ok -and -not (Test-Path -LiteralPath $bl)) `
        ("ok={0} how={1} held={2} released={3}" -f $bx.Ok, $bx.How, $(if ($held) { $held.label }), $rel.Ok)

    # Foreign live owner (a LocalSuites run), stale owner and unreadable lock: refused, lock bytes untouched, no takeover.
    $refused = @()
    foreach ($case in @(
            @{ Name = 'foreign-live-local'; Json = '{"kind":"local","label":"LocalSuites Debug+Release","host":"' + $env:COMPUTERNAME + '","pid":4,"acquiredUtc":"2026-10-28T23:52:19Z"}' },
            @{ Name = 'stale-dead-local';   Json = '{"kind":"local","label":"LocalSuites Debug","host":"' + $env:COMPUTERNAME + '","pid":999999,"acquiredUtc":"2026-10-28T23:52:19Z"}' },
            @{ Name = 'foreign-ci-job';     Json = '{"kind":"ci","label":"hil Debug","host":"' + $env:COMPUTERNAME + '","pid":4,"runId":"77","runAttempt":"1","job":"hil-debug","acquiredUtc":"2026-10-28T23:52:19Z"}' },
            @{ Name = 'unreadable';         Json = '{not json' })) {
        Set-Content -LiteralPath $bl -Value $case.Json -Encoding UTF8 -NoNewline
        $before = [IO.File]::ReadAllBytes($bl)
        $r = Enter-AvbHilBuildExclusion -Label 'Build-Tests Debug' -Path $bl -Ancestors @(1234)
        $after = [IO.File]::ReadAllBytes($bl)
        if ($r.Ok -or $null -ne $r.Owner -or -not $r.Why -or ([Convert]::ToBase64String($before) -ne [Convert]::ToBase64String($after))) { $refused += "$($case.Name): ok=$($r.Ok) why=$($r.Why)" }
        Remove-Item -LiteralPath $bl -Force
    }
    tc_check 'TEST-CIDEPLOY-025c-build-refused-while-another-execution-or-a-stale-or-unreadable-lock-holds-the-machine-lock-untouched' ($refused.Count -eq 0) ($refused -join '; ')

    # Inside the owner's context (LocalSuites in-process = self, child of the owner = ancestor, the hil.yml job = ci-job):
    # the build proceeds and acquires nothing (the owner releases).
    $ownJson = '{"kind":"local","label":"LocalSuites Debug+Release","host":"' + $env:COMPUTERNAME + '","pid":4321,"acquiredUtc":"2026-10-28T23:52:19Z"}'
    Set-Content -LiteralPath $bl -Value $ownJson -Encoding UTF8 -NoNewline
    $self = Enter-AvbHilBuildExclusion -Label 'b' -Path $bl -ProcessId 4321 -Ancestors @()
    $anc  = Enter-AvbHilBuildExclusion -Label 'b' -Path $bl -ProcessId 99 -Ancestors @(55, 4321)
    $ownKept = ((Get-Content -LiteralPath $bl -Raw) -eq $ownJson)
    Set-Content -LiteralPath $bl -Value ('{"kind":"ci","label":"hil Debug","host":"' + $env:COMPUTERNAME + '","pid":4,"runId":"77","runAttempt":"1","job":"hil-debug","acquiredUtc":"2026-10-28T23:52:19Z"}') -Encoding UTF8 -NoNewline
    $job   = Enter-AvbHilBuildExclusion -Label 'b' -Path $bl -GitHub @{ runId = '77'; runAttempt = '1'; job = 'hil-debug' }
    $other = Enter-AvbHilBuildExclusion -Label 'b' -Path $bl -GitHub @{ runId = '77'; runAttempt = '1'; job = 'hil-release' }
    Remove-Item -LiteralPath $bl -Force
    $hosted = Enter-AvbHilBuildExclusion -Label 'b' -Path $bl -GitHub @{ runId = '78'; runAttempt = '1'; job = 'unit-tests' }
    tc_check 'TEST-CIDEPLOY-025d-build-inside-the-owner-context-proceeds-without-acquiring-hosted-ci-writes-no-lock' `
        ($self.Ok -and $self.How -eq 'self' -and $null -eq $self.Owner -and $anc.Ok -and $anc.How -eq 'ancestor' -and $ownKept -and
         $job.Ok -and $job.How -eq 'ci-job' -and -not $other.Ok -and $hosted.Ok -and $null -eq $hosted.Owner -and -not (Test-Path -LiteralPath $bl)) `
        ("self={0}/{1} anc={2}/{3} kept={4} job={5}/{6} other={7} hosted={8} lockfile={9}" -f $self.Ok, $self.How, $anc.Ok, $anc.How, $ownKept, $job.Ok, $job.How, $other.Ok, $hosted.Ok, (Test-Path -LiteralPath $bl))
}
# STATIC (source order, not runtime evidence): both build scripts take the exclusion before any build step and release
# a lock they acquired in a finally block (every exit path, including exit inside the body).
$staticBx = @()
foreach ($bs in 'Build-Tests.ps1', 'Build-Driver.ps1') {
    $src = Get-Content -LiteralPath (Join-Path $RepoRoot "tools\build\$bs") -Raw
    $iBx = $src.IndexOf('Enter-AvbHilBuildExclusion'); $iTry = $src.IndexOf("`ntry {", [Math]::Max(0, $iBx))
    $iWork = [regex]::Match($src, '(?m)^# =+\s*\r?\n# (Build Diagnostic Tools|STEP 1: Find MSBuild)').Index
    $iFin = $src.LastIndexOf('} finally {'); $iExit = $src.IndexOf('Exit-AvbHilLock', [Math]::Max(0, $iFin))
    if ($iBx -lt 0 -or $iTry -lt 0 -or $iWork -le 0 -or $iBx -gt $iWork -or $iTry -gt $iWork -or $iFin -lt $iWork -or $iExit -lt 0) { $staticBx += "${bs}: exclusion=$iBx try=$iTry firstStep=$iWork finally=$iFin release=$iExit" }
}
tc_check 'TEST-CIDEPLOY-025e-STATIC-build-scripts-take-the-exclusion-before-building-and-release-in-finally' ($staticBx.Count -eq 0) ($staticBx -join '; ')

# ---------------------------------------------------------------------------------------------------------
# Crash evidence (CI cases 12, 13)
# ---------------------------------------------------------------------------------------------------------
$now = [datetime]::UtcNow
function New-Health([object[]]$Events, [datetime]$Boot, [object[]]$Dumps = @()) {
    return @{ Events = { param($s) $Events }.GetNewClosure(); Dumps = { $Dumps }.GetNewClosure(); LastBootUtc = { $Boot }.GetNewClosure(); CopyFile = { param($a, $b) Set-Content -LiteralPath $b -Value 'dump' } }
}
$old = @{ TimeUtc = $now.AddDays(-5); Provider = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; Message = 'bugcheck 0x0000009f' }
$h1 = Get-AvbCrashEvidence -Source (New-Health @($old) $now.AddDays(-1)) -PreviousOwner $null -RunStartUtc $now
tc_check 'TEST-CIDEPLOY-030-historical-bugcheck-is-recorded-and-needs-no-acknowledgement' (($h1.classification -eq 'HISTORICAL') -and (@($h1.events).Count -eq 1)) $h1.classification
$prev = [ordered]@{ owner = [pscustomobject]@{ kind = 'ci'; runId = '499'; job = 'hil-release'; acquiredUtc = $now.AddHours(-3).ToString('o') }; why = 'did not release' }
$crash = @{ TimeUtc = $now.AddHours(-2); Provider = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; Message = 'bugcheck 0x000000d1' }
$ev = Join-Path $Tmp 'evidence'; New-Item -ItemType Directory -Path $ev -Force | Out-Null
$h2 = Get-AvbCrashEvidence -Source (New-Health @($old, $crash) $now.AddHours(-1) @(@{ Path = 'C:\Windows\Minidump\102126-01.dmp'; TimeUtc = $now.AddHours(-2); Bytes = 1024; Mini = $true })) -PreviousOwner $prev -RunStartUtc $now -EvidenceDir $ev
tc_check 'TEST-CIDEPLOY-031-crash-during-an-unfinished-hil-run-is-attributed-and-its-minidump-retained' `
    (($h2.classification -eq 'PREVIOUS_RUN_CRASHED') -and (Test-Path -LiteralPath (Join-Path $ev '102126-01.dmp')) -and (($h2.summary -join ' ') -match 'run 499')) ("{0}: {1}" -f $h2.classification, ($h2.summary -join ' '))
$h3 = Get-AvbCrashEvidence -Source (New-Health @() $now.AddMinutes(5)) -PreviousOwner $null -RunStartUtc $now
tc_check 'TEST-CIDEPLOY-032-reboot-during-the-current-run-quarantines-it' ($h3.classification -eq 'CURRENT_RUN_INTERRUPTED') $h3.classification

# ---------------------------------------------------------------------------------------------------------
# Orchestrator order (real Invoke-HilDeployment.ps1, recording fake installer / pre-flight)
# ---------------------------------------------------------------------------------------------------------
$calls = Join-Path $Tmp 'calls.log'
$fakeInstall = Join-Path $Tmp 'fake_install.ps1'; $fakePre = Join-Path $Tmp 'fake_preflight.ps1'
@"
param([string]`$Configuration, [switch]`$Reinstall, [switch]`$NonInteractive, [string]`$PackageDir, [string]`$ExpectedSysSha256, [int]`$StepTimeoutSeconds, [string]`$ResultJson)
Add-Content -LiteralPath '$calls' -Value "install `$Configuration `$ExpectedSysSha256 nonint=`$NonInteractive"
`$o = if (`$env:FAKE_INSTALL_RC -eq '0') { 'DEPLOYED' } elseif (`$env:FAKE_INSTALL_RC -eq '3') { 'NEEDS_OPERATOR' } else { 'FAILED' }
(@{ outcome = `$o; exitCode = [int]`$env:FAKE_INSTALL_RC; reason = 'fake' } | ConvertTo-Json) | Set-Content -LiteralPath `$ResultJson
exit ([int]`$env:FAKE_INSTALL_RC)
"@ | Set-Content -LiteralPath $fakeInstall -Encoding UTF8
@"
Add-Content -LiteralPath '$calls' -Value "preflight `$env:BUILD_DRIVER_SHA256 require=`$env:HIL_REQUIRE_DEPLOYED_SHA"
exit ([int]`$env:FAKE_PRE_RC)
"@ | Set-Content -LiteralPath $fakePre -Encoding UTF8
$orch = Join-Path $RepoRoot 'tools\ci\Invoke-HilDeployment.ps1'
$pinCer = Join-Path $Tmp 'pin.cer'
# The orchestrator runs as an OFFLINE child (-SkipTrustCheck seam) whatever environment this test runs in: under GitHub
# Actions the child would otherwise inherit GITHUB_ACTIONS=true and be refused by the seam guard before any scenario
# (CI run 40824241990: abort at CIDEPLOY-040).  -GitHubActions 'true' exercises that guard itself (CIDEPLOY-046).
# Recovery observations (#493): -ProbeJson replaces ONLY the machine observation (tools/lib/DriverDeploy.ps1
# Get-AvbHilRecoveryObservation) through the -ProbeScript seam; the readiness decision, incident preservation and the
# deployment gate are the real code.  Without -ProbeJson no seam is passed.
$probeCalls = Join-Path $Tmp 'probe_calls.log'
$fakeProbe = Join-Path $Tmp 'fake_probe.ps1'
@"
param([int[]]`$WatchPids)
Add-Content -LiteralPath '$probeCalls' -Value "probe watch=`$(@(`$WatchPids) -join ',')"
Get-Content -LiteralPath `$env:FAKE_PROBE_JSON -Raw -ErrorAction Stop | ConvertFrom-Json
"@ | Set-Content -LiteralPath $fakeProbe -Encoding UTF8
function Invoke-Orch([string]$Name, $Pkg, [string]$InstallRc = '0', [string]$PreRc = '0', [string]$Sha = $null, [string]$LockFile = (Join-Path $Tmp "$Name.lock"), [string]$GitHubActions = '',
                     [string]$ProbeJson = '', [string]$Action = 'Deploy', [string]$EvdName = '') {
    if (Test-Path $calls) { Remove-Item $calls -Force }
    if (Test-Path $probeCalls) { Remove-Item $probeCalls -Force }
    # -Action Release reuses the Deploy's evidence directory (its hil-lock-owner.json), as the hil.yml always() step does.
    $evd = Join-Path $Tmp ("ev_{0}" -f $(if ($EvdName) { $EvdName } else { $Name }))
    $env:FAKE_INSTALL_RC = $InstallRc; $env:FAKE_PRE_RC = $PreRc; $env:FAKE_PROBE_JSON = $ProbeJson
    $env:GITHUB_RUN_ID = '600'; $env:GITHUB_RUN_ATTEMPT = '1'; $env:GITHUB_JOB = "job-$Name"
    $ghPrev = $env:GITHUB_ACTIONS; $env:GITHUB_ACTIONS = $GitHubActions
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $orch, '-Action', $Action, '-EvidenceDir', $evd, '-LockWaitSeconds', '0', '-LockPath', $LockFile)
    if ($Action -eq 'Deploy') {
        $a += @('-Configuration', 'Debug', '-PackageDir', $Pkg.Dir, '-ExpectedRevision', $Rev, '-ExpectedRepository', 'zarfld/IntelAvbFilter', '-ExpectedRunId', '1234',
                '-ExpectedRunAttempt', '1', '-ExpectedDriverSha256', $(if ($Sha) { $Sha } else { $Pkg.Sha }), '-PinnedCertificate', $pinCer,
                '-InstallScript', $fakeInstall, '-PreFlightScript', $fakePre, '-SkipTrustCheck')
    }
    if ($ProbeJson) { $a += @('-ProbeScript', $fakeProbe) }
    # PS 5.1 wraps redirected native stderr in ErrorRecords; under this script's 'Stop' preference a child's error text
    # would abort the whole test instead of becoming that scenario's verdict.
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        $out = & powershell.exe @a 2>&1 | Out-String
        $rc = $LASTEXITCODE
    } finally { $env:GITHUB_ACTIONS = $ghPrev; $ErrorActionPreference = $eap }
    $env:GITHUB_RUN_ID = ''; $env:GITHUB_RUN_ATTEMPT = ''; $env:GITHUB_JOB = ''; $env:FAKE_PROBE_JSON = ''
    $dep = $null; $dj = Join-Path $evd 'deployment.json'; if (Test-Path $dj) { $dep = Get-Content $dj -Raw | ConvertFrom-Json }
    # Deploy: <EvidenceDir>\recovery.json.  Recover: the attempt directory THIS run reports ("[HIL-RECOVER] evidence: <dir>").
    $attempt = $null; $lockRel = $null
    if ($Action -eq 'Recover' -and $out -match '\[HIL-RECOVER\] evidence: ([^\r\n]+)') { $attempt = $Matches[1].Trim() }
    $rj = if ($attempt) { Join-Path $attempt 'recovery.json' } else { Join-Path $evd 'recovery.json' }
    $rcv = $null; if (Test-Path $rj) { $rcv = Get-Content $rj -Raw | ConvertFrom-Json }
    if ($attempt -and (Test-Path (Join-Path $attempt 'lock-release.json'))) { $lockRel = Get-Content (Join-Path $attempt 'lock-release.json') -Raw | ConvertFrom-Json }
    $cl = @(); if (Test-Path $calls) { $cl = @(Get-Content $calls) }
    $pc = @(); if (Test-Path $probeCalls) { $pc = @(Get-Content $probeCalls) }
    return @{ Exit = $rc; Dep = $dep; Recovery = $rcv; LockRelease = $lockRel; Attempt = $attempt; Calls = $cl; ProbeCalls = $pc; Out = $out; Evd = $evd; Lock = $LockFile }
}
# Observation document as the real probe returns it; $Over replaces individual fields.
function New-Obs([hashtable]$Over = @{}) {
    $o = [ordered]@{
        observedUtc = '2026-11-20T10:00:00.0000000Z'
        processes = @(); processError = $null; watchedPids = @()
        service = 'RUNNING'
        imagePath = '\SystemRoot\System32\DriverStore\FileRepository\intelavbfilter.inf_amd64_x\IntelAvbFilter.sys'
        imageFile = 'C:\Windows\System32\DriverStore\FileRepository\intelavbfilter.inf_amd64_x\IntelAvbFilter.sys'
        imageSha256 = ('C0' * 32); imageError = $null; system32Sha256 = ('C0' * 32)
        pendingRenames = @(); pendingError = $null
        bindings = @([ordered]@{ name = 'Ethernet'; enabled = $true }); bindingsError = $null
        bindingsStatus = 'MEASURED'; bindingsHelper = [ordered]@{ pid = 4711; disposition = 'exited'; timeoutSeconds = 60; elapsedMs = 900; exitCode = 0 }
    }
    foreach ($k in $Over.Keys) { $o[$k] = $Over[$k] }
    $p = Join-Path $Tmp ("obs_{0}.json" -f (Get-Random))
    [IO.File]::WriteAllText($p, ($o | ConvertTo-Json -Depth 6))
    return $p
}
# The retained 2026-11-17 incident shape (run 44052954003): netcfg -u left running, no post-state.
$incidentBody = [ordered]@{
    schema = 'avb-hil-deployment/1'; configuration = 'Release'; verdict = 'NEEDS_OPERATOR'
    reason = 'installation stopped in a state only a reboot or the operator can resolve (no reboot performed): netcfg -u did not finish in 180s (left running; #328 hang signature)'
    authorized = [ordered]@{ revision = ('2' * 40); repository = 'zarfld/IntelAvbFilter'; runId = '44052954003'; runAttempt = '1'; driverSha256 = ('A9' * 32) }
    install = [ordered]@{ outcome = 'NEEDS_OPERATOR'; exitCode = 3; reason = 'netcfg -u did not finish in 180s (left running; #328 hang signature)'
                          steps = @([ordered]@{ step = 'etw-unregister'; ok = $true; detail = 'completed=True rc=0' },
                                    [ordered]@{ step = 'netcfg-uninstall'; ok = $false; detail = 'completed=False rc= still running after 180s (PID 16216, left running)' })
                          postState = $null }
    machineOk = $false; machineOkReason = "deployment verdict 'NEEDS_OPERATOR' needs the operator or left the machine in an unknown state"
} | ConvertTo-Json -Depth 6
$liveNetcfg = @([ordered]@{ pid = 16216; name = 'netcfg.exe'; startedUtc = '2026-11-17T10:31:40.0000000Z'; commandLine = 'netcfg.exe -u MS_IntelAvbFilter'; why = 'driver-installation tool' })
# StrictMode-safe property read: $null for an absent property or object (never a throw that hides the real verdict).
function Get-P($o, [string]$n) {
    if ($null -eq $o) { return $null }
    if ($o -is [System.Collections.IDictionary]) { if ($o.Contains($n)) { return $o[$n] } else { return $null } }   # in-process results
    if ($o.PSObject.Properties[$n]) { return $o.PSObject.Properties[$n].Value }                                       # deserialized JSON
    return $null
}
# Unary comma: an empty result stays an empty array (StrictMode: $null.Count would throw).
function Get-Archives([string]$Lock) { return ,@(Get-ChildItem -Path (Split-Path $Lock) -Filter ((Split-Path $Lock -Leaf) + '.incident-*.json') -ErrorAction SilentlyContinue) }
function Get-RecoveryRecords([string]$Lock) { return ,@(Get-ChildItem -Path (Split-Path $Lock) -Filter ((Split-Path $Lock -Leaf) + '.recovery-*.json') -ErrorAction SilentlyContinue) }
# The pinned certificate: a throw-away self-signed certificate created in memory (never in a store) and exported
# public-only; the synthetic package is "signed" by its thumbprint through the manifest signer injection above, so
# the orchestrator (real signature reader) is exercised with -SkipTrustCheck plus a matching-thumbprint check below.
$rsa = [System.Security.Cryptography.RSA]::Create(2048)
$req = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest -ArgumentList 'CN=avb-test-pin', $rsa, ([System.Security.Cryptography.HashAlgorithmName]::SHA256), ([System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
$cert = $req.CreateSelfSigned([datetimeoffset]::UtcNow.AddDays(-1), [datetimeoffset]::UtcNow.AddDays(1))
[System.IO.File]::WriteAllBytes($pinCer, $cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
$oUnsigned = Invoke-Orch 'unsigned' $pOk
tc_check 'TEST-CIDEPLOY-040-unsigned-package-is-rejected-before-the-installer-runs' `
    (($oUnsigned.Exit -eq 1) -and ($oUnsigned.Dep.verdict -eq 'REJECTED_PACKAGE') -and ($oUnsigned.Calls.Count -eq 0) -and ($oUnsigned.Dep.reason -match 'not signed')) `
    ("exit={0} verdict={1} calls={2} reason={3}" -f $oUnsigned.Exit, $(if ($oUnsigned.Dep) { $oUnsigned.Dep.verdict }), ($oUnsigned.Calls -join '|'), $(if ($oUnsigned.Dep) { $oUnsigned.Dep.reason }))
$oWrongSha = Invoke-Orch 'wrongsha' $pOk -Sha ('4' * 64)
tc_check 'TEST-CIDEPLOY-041-package-not-matching-the-authorized-sha-never-reaches-the-installer' `
    (($oWrongSha.Dep.verdict -eq 'REJECTED_PACKAGE') -and ($oWrongSha.Calls.Count -eq 0)) ("verdict={0} calls={1}" -f $(if ($oWrongSha.Dep) { $oWrongSha.Dep.verdict }), ($oWrongSha.Calls -join '|'))
$busy = Join-Path $Tmp 'busy.lock'
$env:GITHUB_RUN_ID = ''; $env:GITHUB_JOB = ''
$hold = Enter-AvbHilLock -Kind 'local' -Label 'operator session' -Path $busy -IsProcessAlive $alive -Sleep $noSleep
$oBusy = Invoke-Orch 'busy' $pOk -LockFile $busy
$null = Exit-AvbHilLock -Owner $hold.Owner -Path $busy
tc_check 'TEST-CIDEPLOY-042-busy-machine-is-hil-not-executed-and-touches-nothing' `
    (($oBusy.Exit -eq 1) -and ($oBusy.Dep.verdict -eq 'NOT_EXECUTED_BUSY') -and ($oBusy.Calls.Count -eq 0)) ("verdict={0} calls={1}" -f $(if ($oBusy.Dep) { $oBusy.Dep.verdict }), ($oBusy.Calls -join '|'))
$oSeam = Invoke-Orch 'seam' $pOk -GitHubActions 'true'
tc_check 'TEST-CIDEPLOY-046-skiptrustcheck-seam-is-refused-under-github-actions-before-anything-runs' `
    (($oSeam.Exit -eq 1) -and ($null -eq $oSeam.Dep) -and ($oSeam.Calls.Count -eq 0) -and ($oSeam.Out -match 'SkipTrustCheck is an offline-test seam and is refused under GitHub Actions')) `
    ("exit={0} deployment.json={1} calls={2} out={3}" -f $oSeam.Exit, ($null -ne $oSeam.Dep), ($oSeam.Calls -join '|'), (($oSeam.Out -split "`n" | Select-Object -Last 3) -join ' | '))

# A job lost during installation (runner connection interrupted by netcfg, #328): its lock and IN_FLIGHT record stay
# on the machine (RUNNER_TEMP does not survive the next job); the next deployment attributes both.  #493: the record
# alone no longer decides - the CURRENT machine state does.  Here the lost job's netcfg is still running (genuinely
# unrecovered), so the deployment must still block and preserve everything.
$lostLock = Join-Path $Tmp 'lost.lock'
[System.IO.File]::WriteAllText($lostLock, ([ordered]@{ kind = 'ci'; label = 'hil Debug'; host = $env:COMPUTERNAME; pid = 1; runId = '590'; runAttempt = '1'; job = 'hil'; configuration = 'Debug'; runnerWorkerPid = 999999; runnerWorkerStartedUtc = '2026-10-28T23:52:19.0000000Z'; acquiredUtc = (Get-Date).AddHours(-1).ToUniversalTime().ToString('o') } | ConvertTo-Json))
[System.IO.File]::WriteAllText("$lostLock.inflight.json", ([ordered]@{ schema = 'avb-hil-deployment/1'; configuration = 'Debug'; verdict = 'IN_FLIGHT'; reason = 'installation started' } | ConvertTo-Json))
$oLost = Invoke-Orch 'afterlost' $pOk -LockFile $lostLock -ProbeJson (New-Obs @{ processes = $liveNetcfg })
$after = Get-Content -LiteralPath "$lostLock.inflight.json" -Raw | ConvertFrom-Json
tc_check 'TEST-CIDEPLOY-044-lost-job-in-flight-record-blocks-new-install-and-is-preserved' (
    $null -ne $oLost.Dep -and $oLost.Exit -eq 3 -and $oLost.Dep.verdict -eq 'NEEDS_OPERATOR' -and
    $oLost.Dep.previousDeployment.verdict -eq 'IN_FLIGHT' -and $oLost.Dep.lock.previousOwner.owner.runId -eq '590' -and
    $oLost.Dep.lock.previousOwner.owner.runnerWorkerPid -eq 999999 -and $after.verdict -eq 'IN_FLIGHT' -and
    $oLost.Calls.Count -eq 0 -and $oLost.Dep.machineOk -eq $false -and $oLost.ProbeCalls.Count -eq 1 -and
    $oLost.Dep.reason -match 'netcfg\.exe' -and (Get-Archives $lostLock).Count -eq 0
) ("exit={0} current={1} prev={2} persisted={3} calls={4} probe={5} archives={6} reason={7}" -f $oLost.Exit, $(if ($oLost.Dep) { $oLost.Dep.verdict }), (Get-P (Get-P $oLost.Dep 'previousDeployment') 'verdict'), $after.verdict, $oLost.Calls.Count, $oLost.ProbeCalls.Count, (Get-Archives $lostLock).Count, $(if ($oLost.Dep) { $oLost.Dep.reason }))

# A previous unsafe/unreadable record remains untouched and blocks deployment before package verification while the
# machine is genuinely unrecovered (#493: a live netcfg); the recovery attempt is recorded separately.
$unsafePrevious = @(
    @{ Name = 'prior_needs_operator'; Body = '{"schema":"avb-hil-deployment/1","configuration":"Debug","verdict":"NEEDS_OPERATOR","machineOk":false,"reason":"native installer still running"}' },
    @{ Name = 'prior_unreadable'; Body = '{ invalid json' }
)
$unsafeFailures = @()
foreach ($case in $unsafePrevious) {
    $lpPrevious = Join-Path $Tmp "$($case.Name).lock"
    [IO.File]::WriteAllText("$lpPrevious.inflight.json", $case.Body)
    $o = Invoke-Orch $case.Name $pOk -LockFile $lpPrevious -ProbeJson (New-Obs @{ processes = $liveNetcfg })
    $persisted = [IO.File]::ReadAllText("$lpPrevious.inflight.json")
    $recs = Get-RecoveryRecords $lpPrevious
    if ($o.Exit -ne 3 -or $null -eq $o.Dep -or $o.Dep.verdict -ne 'NEEDS_OPERATOR' -or $o.Calls.Count -ne 0 -or
        $persisted -cne $case.Body -or $o.Dep.machineOk -ne $false -or (Get-Archives $lpPrevious).Count -ne 0 -or
        $recs.Count -ne 1 -or (Get-Content $recs[0].FullName -Raw | ConvertFrom-Json).decision -ne 'NOT_READY') {
        $unsafeFailures += "$($case.Name): exit=$($o.Exit) verdict=$(if ($o.Dep) { $o.Dep.verdict }) calls=$($o.Calls.Count) preserved=$($persisted -ceq $case.Body) archives=$((Get-Archives $lpPrevious).Count) recoveryRecords=$($recs.Count)"
    }
}
tc_check 'TEST-CIDEPLOY-044a-needs-operator-and-unreadable-predecessors-block-without-erasing-evidence' ($unsafeFailures.Count -eq 0) ($unsafeFailures -join '; ')

# #493: the retained incident (netcfg -u left running, run 44052954003) no longer vetoes forever.  The deployment
# re-establishes readiness under ITS OWN lock from current observations; when ready it preserves the incident
# byte-for-byte, records the recovery separately and continues to the normal package verification (here: the
# synthetic package is unsigned, so the normal path rejects it - recovery never produces DEPLOYED by itself).
$recLock = Join-Path $Tmp 'recovered.lock'
[IO.File]::WriteAllText("$recLock.inflight.json", $incidentBody)
$incSha = (Get-FileHash -LiteralPath "$recLock.inflight.json" -Algorithm SHA256).Hash
$oRec = Invoke-Orch 'recovered' $pOk -LockFile $recLock -ProbeJson (New-Obs)
$recArch = Get-Archives $recLock; $recRecs = Get-RecoveryRecords $recLock
$recDoc = if ($recRecs.Count -eq 1) { Get-Content $recRecs[0].FullName -Raw | ConvertFrom-Json } else { $null }
$depRecovery = Get-P $oRec.Dep 'recovery'
$recArch0 = if ($recArch.Count -ge 1) { $recArch[0].FullName } else { $null }
$recArchSha = if ($recArch0) { (Get-FileHash -LiteralPath $recArch0 -Algorithm SHA256).Hash } else { $null }
$recInc = Get-P $recDoc 'incident'
tc_preds 'TEST-CIDEPLOY-049-verified-recovery-preserves-the-incident-and-reaches-normal-package-verification' ([ordered]@{
    'deployment.json present'                  = @(($null -ne $oRec.Dep), ($null -ne $oRec.Dep))
    'exit == 1'                                = @(($oRec.Exit -eq 1), $oRec.Exit)
    'verdict == REJECTED_PACKAGE'              = @(((Get-P $oRec.Dep 'verdict') -eq 'REJECTED_PACKAGE'), (Get-P $oRec.Dep 'verdict'))
    'installer not called'                     = @(($oRec.Calls.Count -eq 0), ($oRec.Calls -join '|'))
    'probe called once with watch=16216'       = @(($oRec.ProbeCalls.Count -eq 1 -and $oRec.ProbeCalls[0] -eq 'probe watch=16216'), ($oRec.ProbeCalls -join '|'))
    'previousDeployment.verdict NEEDS_OPERATOR' = @(((Get-P (Get-P $oRec.Dep 'previousDeployment') 'verdict') -eq 'NEEDS_OPERATOR'), (Get-P (Get-P $oRec.Dep 'previousDeployment') 'verdict'))
    'deployment.recovery READY/automatic'      = @(((Get-P $depRecovery 'decision') -eq 'READY' -and (Get-P $depRecovery 'mode') -eq 'automatic'), ("{0}/{1}" -f (Get-P $depRecovery 'decision'), (Get-P $depRecovery 'mode')))
    'exactly one archive'                      = @(($recArch.Count -eq 1), $recArch.Count)
    'archive SHA256 == incident'               = @(($recArchSha -eq $incSha), $recArchSha)
    'exactly one recovery record'              = @(($recRecs.Count -eq 1), $recRecs.Count)
    'record schema avb-hil-recovery/1'         = @(((Get-P $recDoc 'schema') -eq 'avb-hil-recovery/1'), (Get-P $recDoc 'schema'))
    'record decision READY'                    = @(((Get-P $recDoc 'decision') -eq 'READY'), (Get-P $recDoc 'decision'))
    'record incident.sha256 == incident'       = @(((Get-P $recInc 'sha256') -eq $incSha), (Get-P $recInc 'sha256'))
    'record incident verdict/runId'            = @(((Get-P $recInc 'verdict') -eq 'NEEDS_OPERATOR' -and (Get-P $recInc 'runId') -eq '44052954003'), ("{0}/{1}" -f (Get-P $recInc 'verdict'), (Get-P $recInc 'runId')))
    # Path IDENTITY, not string equality: on GitHub runners TEMP is an 8.3 short path (C:\Users\RUNNER~1\...), so the
    # record holds the short form while Get-ChildItem lists the long form (CI run 44718917485, reproduced offline).
    'record incident.archivePath is the archive' = @(([string](Get-P $recInc 'archivePath') -ne '' -and (Test-Path -LiteralPath ([string](Get-P $recInc 'archivePath'))) -and $recArch0 -and
                                                    (Split-Path ([string](Get-P $recInc 'archivePath')) -Leaf) -eq (Split-Path $recArch0 -Leaf) -and
                                                    (Get-FileHash -LiteralPath ([string](Get-P $recInc 'archivePath'))).Hash -eq $recArchSha), ("record='{0}' listed='{1}'" -f (Get-P $recInc 'archivePath'), $recArch0))
    'evidence recovery.json READY'             = @(((Get-P $oRec.Recovery 'decision') -eq 'READY'), (Get-P $oRec.Recovery 'decision'))
})

# #493 negative cases: a CURRENT condition keeps the machine unrecovered.  Each must block before package verification,
# leave the incident byte-for-byte in place (no archive), record a NOT_READY recovery attempt and name the condition.
$notReadyCases = [ordered]@{
    'TEST-CIDEPLOY-051-recorded-hung-netcfg-still-alive-blocks-and-is-named' = @{
        Obs = @{ processes = $liveNetcfg; watchedPids = @([ordered]@{ pid = 16216; alive = $true; name = 'netcfg.exe' }) }; Want = 'netcfg\.exe.*16216' }
    'TEST-CIDEPLOY-052-surviving-installer-process-blocks-and-is-named' = @{
        Obs = @{ processes = @([ordered]@{ pid = 5150; name = 'powershell.exe'; startedUtc = '2026-11-20T09:45:36.0000000Z'; commandLine = 'powershell.exe -NoProfile -File C:\r\tools\setup\Install-Driver.ps1 -Reinstall -NonInteractive'; why = 'deployment script' }) }; Want = 'powershell\.exe.*5150.*Install-Driver\.ps1' }
    'TEST-CIDEPLOY-053-pending-driver-replacement-blocks-and-is-named' = @{
        Obs = @{ pendingRenames = @('\??\C:\Windows\System32\drivers\IntelAvbFilter.sys') }; Want = 'replacement.*IntelAvbFilter\.sys' }
}
foreach ($tc in $notReadyCases.Keys) {
    $c = $notReadyCases[$tc]
    $lk = Join-Path $Tmp ("nr_{0}.lock" -f $tc.Substring(14, 3))
    [IO.File]::WriteAllText("$lk.inflight.json", $incidentBody)
    $o = Invoke-Orch ("nr_{0}" -f $tc.Substring(14, 3)) $pOk -LockFile $lk -ProbeJson (New-Obs $c.Obs)
    $persisted = [IO.File]::ReadAllText("$lk.inflight.json")
    $recs = Get-RecoveryRecords $lk
    $doc = if ($recs.Count -eq 1) { Get-Content $recs[0].FullName -Raw | ConvertFrom-Json } else { $null }
    $reasons = if ($doc) { (@($doc.reasons) -join ' | ') } else { '' }
    tc_check $tc (
        $o.Exit -eq 3 -and $null -ne $o.Dep -and $o.Dep.verdict -eq 'NEEDS_OPERATOR' -and $o.Calls.Count -eq 0 -and $o.Dep.machineOk -eq $false -and
        $persisted -ceq $incidentBody -and (Get-Archives $lk).Count -eq 0 -and $null -ne $doc -and $doc.decision -eq 'NOT_READY' -and
        $reasons -match $c.Want -and $o.Dep.reason -match $c.Want -and $null -ne $o.Recovery -and $o.Recovery.decision -eq 'NOT_READY'
    ) ("exit={0} verdict={1} calls={2} preserved={3} archives={4} records={5} decision={6} reasons={7}" -f $o.Exit, $(if ($o.Dep) { $o.Dep.verdict }), $o.Calls.Count,
        ($persisted -ceq $incidentBody), (Get-Archives $lk).Count, $recs.Count, $(if ($doc) { $doc.decision }), $reasons)
}

# Unavailable observations, incomplete installed-driver identity and failed verification never establish readiness
# (function level: the real decision over the observation document).  A reused PID of the incident is not a conflict.
if (Get-Command Get-AvbHilReadiness -ErrorAction SilentlyContinue) {
    $rd = [ordered]@{
        'ready baseline'                          = @(@{}, 'READY', '')
        'driver absent (service NOT_FOUND)'       = @(@{ service = 'NOT_FOUND'; imagePath = $null; imageFile = $null; imageSha256 = $null }, 'READY', '')
        'incident PID reused by another image'    = @(@{ watchedPids = @([ordered]@{ pid = 16216; alive = $true; name = 'svchost.exe' }) }, 'READY', '')
        'process list unavailable'                = @(@{ processError = 'Zugriff verweigert' }, 'NOT_READY', 'process')
        'service state unknown'                   = @(@{ service = 'UNKNOWN:ACCESS_DENIED (Win32 error 5)' }, 'NOT_READY', 'service')
        'service STOP_PENDING'                    = @(@{ service = 'STOP_PENDING' }, 'NOT_READY', 'service')
        'image identity unavailable'              = @(@{ imageSha256 = $null; imageError = "image file 'C:\x\IntelAvbFilter.sys' not found" }, 'NOT_READY', 'identity')
        'image identity missing without error'    = @(@{ service = 'STOPPED'; imageSha256 = $null }, 'NOT_READY', 'identity')
        'pending-rename query failed'             = @(@{ pendingError = 'registry read failed' }, 'NOT_READY', 'replacement')
        'binding query failed'                    = @(@{ bindingsError = 'INetCfg busy' }, 'NOT_READY', 'binding')
        'binding query timed out'                 = @(@{ bindingsStatus = 'TIMEOUT'; bindings = @(); bindingsError = 'MS_IntelAvbFilter binding query exceeded 60s' }, 'NOT_READY', 'binding.*TIMEOUT')
        'binding query not attempted'             = @(@{ bindingsStatus = 'NOT_ATTEMPTED'; bindings = @(); bindingsError = 'not attempted: conflict' }, 'NOT_READY', 'binding.*NOT_ATTEMPTED')
        'binding status missing'                  = @(@{ bindingsStatus = $null }, 'NOT_READY', 'binding')
    }
    $bad = @(foreach ($k in $rd.Keys) {
        $obs = Get-Content -LiteralPath (New-Obs $rd[$k][0]) -Raw | ConvertFrom-Json
        $r = Get-AvbHilReadiness -Observation $obs
        $txt = (@($r.Reasons) -join ' | ')
        if ($r.Decision -ne $rd[$k][1] -or ($rd[$k][1] -eq 'NOT_READY' -and $txt -notmatch $rd[$k][2]) -or ($rd[$k][1] -eq 'READY' -and @($r.Reasons).Count -ne 0)) { "$k -> $($r.Decision) [$txt]" }
    })
    $rNull = Get-AvbHilReadiness -Observation $null
    if ($rNull.Decision -ne 'NOT_READY') { $bad += "no observation -> $($rNull.Decision)" }
    tc_check 'TEST-CIDEPLOY-054-unavailable-observation-or-incomplete-identity-never-establishes-readiness' ($bad.Count -eq 0) ($bad -join '; ')
} else {
    tc_fail 'TEST-CIDEPLOY-054-unavailable-observation-or-incomplete-identity-never-establishes-readiness' 'Get-AvbHilReadiness missing in tools/lib/DriverDeploy.ps1'
}
# Failed verification at orchestration level: the observation itself fails (probe throws) -> blocked, preserved, named.
$failLock = Join-Path $Tmp 'probefail.lock'
[IO.File]::WriteAllText("$failLock.inflight.json", $incidentBody)
$oPF = Invoke-Orch 'probefail' $pOk -LockFile $failLock -ProbeJson (Join-Path $Tmp 'no-such-observation.json')
$pfRecs = Get-RecoveryRecords $failLock
$pfDoc = if ($pfRecs.Count -eq 1) { Get-Content $pfRecs[0].FullName -Raw | ConvertFrom-Json } else { $null }
tc_check 'TEST-CIDEPLOY-054a-failed-observation-blocks-and-preserves-the-incident' (
    $oPF.Exit -eq 3 -and $null -ne $oPF.Dep -and $oPF.Dep.verdict -eq 'NEEDS_OPERATOR' -and $oPF.Calls.Count -eq 0 -and
    [IO.File]::ReadAllText("$failLock.inflight.json") -ceq $incidentBody -and (Get-Archives $failLock).Count -eq 0 -and
    $null -ne $pfDoc -and $pfDoc.decision -eq 'NOT_READY' -and ((@($pfDoc.reasons) -join ' ') -match 'observation')
) ("exit={0} verdict={1} archives={2} records={3} reasons={4}" -f $oPF.Exit, $(if ($oPF.Dep) { $oPF.Dep.verdict }), (Get-Archives $failLock).Count, $pfRecs.Count, $(if ($pfDoc) { @($pfDoc.reasons) -join ' | ' }))

# Repeated recovery: the operator interface (-Action Recover) observes and records under the lock but never rewrites the
# incident; each later deployment re-establishes readiness under its own lock.  A second, later incident is preserved
# separately and the first archive stays byte-for-byte unchanged.
$repLock = Join-Path $Tmp 'repeat.lock'
[IO.File]::WriteAllText("$repLock.inflight.json", $incidentBody)
$incSha1 = (Get-FileHash -LiteralPath "$repLock.inflight.json").Hash
$r1 = Invoke-Orch 'rep_op1' $null -LockFile $repLock -ProbeJson (New-Obs) -Action Recover
$r2 = Invoke-Orch 'rep_op2' $null -LockFile $repLock -ProbeJson (New-Obs) -Action Recover
$afterOps = [IO.File]::ReadAllText("$repLock.inflight.json")
$opRecs = (Get-RecoveryRecords $repLock).Count; $opArch = (Get-Archives $repLock).Count; $lockAfterOps = Test-Path -LiteralPath $repLock
# Real lifecycle: every Deploy keeps the lock until hil.yml's always() step runs -Action Release with that job's owner
# evidence.  Under GitHub Actions the recorded Runner.Worker is alive for the whole test, so an unreleased CI lock is
# (correctly) live and the next Deploy is NOT_EXECUTED_BUSY (CI run 44718917485, reproduced offline).
$d1 = Invoke-Orch 'rep_dep1' $pOk -LockFile $repLock -ProbeJson (New-Obs)
$rel1 = Invoke-Orch 'rep_rel1' $null -LockFile $repLock -Action Release -EvdName 'rep_dep1'
$lockAfterRel1 = Test-Path -LiteralPath $repLock
$arch1 = Get-Archives $repLock
$incident2 = ([ordered]@{ schema = 'avb-hil-deployment/1'; configuration = 'Debug'; verdict = 'IN_FLIGHT'; reason = 'installation started; second incident'; machineOk = $false } | ConvertTo-Json)
Start-Sleep -Milliseconds 50
[IO.File]::WriteAllText("$repLock.inflight.json", $incident2)
$incSha2 = (Get-FileHash -LiteralPath "$repLock.inflight.json").Hash
$d2 = Invoke-Orch 'rep_dep2' $pOk -LockFile $repLock -ProbeJson (New-Obs)
$rel2 = Invoke-Orch 'rep_rel2' $null -LockFile $repLock -Action Release -EvdName 'rep_dep2'
$lockAfterRel2 = Test-Path -LiteralPath $repLock
$arch2 = Get-Archives $repLock; $arch2 = @($arch2 | Sort-Object Name)
$archShas = @($arch2 | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName).Hash })
$arch1Sha = if ($arch1.Count -ge 1) { (Get-FileHash -LiteralPath $arch1[0].FullName).Hash } else { $null }
tc_preds 'TEST-CIDEPLOY-050-repeated-recovery-keeps-every-incident-and-never-rewrites-an-archive' ([ordered]@{
    'recover exits 0,0'                     = @(($r1.Exit -eq 0 -and $r2.Exit -eq 0), "$($r1.Exit),$($r2.Exit)")
    'recover READY/operator'                = @(((Get-P $r1.Recovery 'decision') -eq 'READY' -and (Get-P $r1.Recovery 'mode') -eq 'operator'), ("{0}/{1}" -f (Get-P $r1.Recovery 'decision'), (Get-P $r1.Recovery 'mode')))
    'incident untouched by Recover'         = @(($afterOps -ceq $incidentBody), ($afterOps -ceq $incidentBody))
    'two operator records, no archive'      = @(($opRecs -eq 2 -and $opArch -eq 0), "records=$opRecs archives=$opArch")
    'lock released after Recover'           = @((-not $lockAfterOps), $lockAfterOps)
    'deploy 1 REJECTED_PACKAGE'             = @(((Get-P $d1.Dep 'verdict') -eq 'REJECTED_PACKAGE'), ("{0}: {1}" -f (Get-P $d1.Dep 'verdict'), (Get-P $d1.Dep 'reason')))
    'release 1 with deploy 1 owner'         = @(($rel1.Exit -eq 0 -and -not $lockAfterRel1), "exit=$($rel1.Exit) lockLeft=$lockAfterRel1 out=$(($rel1.Out -replace '\s+', ' ').Trim())")
    'one archive after deploy 1'            = @(($arch1.Count -eq 1), $arch1.Count)
    'deploy 2 REJECTED_PACKAGE'             = @(((Get-P $d2.Dep 'verdict') -eq 'REJECTED_PACKAGE'), ("{0}: {1}" -f (Get-P $d2.Dep 'verdict'), (Get-P $d2.Dep 'reason')))
    'release 2 with deploy 2 owner'         = @(($rel2.Exit -eq 0 -and -not $lockAfterRel2), "exit=$($rel2.Exit) lockLeft=$lockAfterRel2 out=$(($rel2.Out -replace '\s+', ' ').Trim())")
    'two archives after deploy 2'           = @(($arch2.Count -eq 2), $arch2.Count)
    'first archive unchanged'               = @(($arch1Sha -eq $incSha1), $arch1Sha)
    'archives hold incident 1 and 2'        = @((($archShas -contains $incSha1) -and ($archShas -contains $incSha2)), ($archShas -join ','))
    'four recovery records'                 = @(((Get-RecoveryRecords $repLock).Count -eq 4), (Get-RecoveryRecords $repLock).Count)
})

# The operator interface: NOT_READY exits 3 and names the condition; a busy machine is not observed and writes nothing
# machine-local; it is refused under GitHub Actions (CI reconciles inside Deploy), and the observation seam is refused
# there before anything runs.
$opFail = @()
$opLock = Join-Path $Tmp 'op.lock'
[IO.File]::WriteAllText("$opLock.inflight.json", $incidentBody)
$oNr = Invoke-Orch 'op_notready' $null -LockFile $opLock -ProbeJson (New-Obs @{ processes = $liveNetcfg }) -Action Recover
if ($oNr.Exit -ne 3 -or $null -eq $oNr.Recovery -or $oNr.Recovery.decision -ne 'NOT_READY' -or ((@($oNr.Recovery.reasons) -join ' ') -notmatch 'netcfg\.exe') -or
    [IO.File]::ReadAllText("$opLock.inflight.json") -cne $incidentBody -or (Test-Path -LiteralPath $opLock)) {
    $opFail += "not-ready: exit=$($oNr.Exit) decision=$(if ($oNr.Recovery) { $oNr.Recovery.decision }) lockLeft=$(Test-Path -LiteralPath $opLock)"
}
$opBusy = Join-Path $Tmp 'opbusy.lock'
[IO.File]::WriteAllText("$opBusy.inflight.json", $incidentBody)
$holdOp = Enter-AvbHilLock -Kind 'local' -Label 'operator session' -Path $opBusy -IsProcessAlive $alive -Sleep $noSleep
$oOb = Invoke-Orch 'op_busy' $null -LockFile $opBusy -ProbeJson (New-Obs) -Action Recover
$null = Exit-AvbHilLock -Owner $holdOp.Owner -Path $opBusy
if ($oOb.Exit -ne 1 -or $oOb.Out -notmatch 'NOT_EXECUTED_BUSY' -or $oOb.ProbeCalls.Count -ne 0 -or (Get-RecoveryRecords $opBusy).Count -ne 0 -or
    [IO.File]::ReadAllText("$opBusy.inflight.json") -cne $incidentBody -or $null -eq $oOb.Recovery -or $oOb.Recovery.decision -ne 'NOT_EXECUTED_BUSY') {
    $opFail += "busy: exit=$($oOb.Exit) probe=$($oOb.ProbeCalls.Count) records=$((Get-RecoveryRecords $opBusy).Count) evidence=$(if ($oOb.Recovery) { $oOb.Recovery.decision })"
}
$oGh = Invoke-Orch 'op_gha' $null -LockFile $opLock -Action Recover -GitHubActions 'true'
if ($oGh.Exit -ne 1 -or $oGh.Out -notmatch 'operator interface' -or (Get-RecoveryRecords $opLock).Count -ne 1) {
    $opFail += "gha: exit=$($oGh.Exit) records=$((Get-RecoveryRecords $opLock).Count) out=$(($oGh.Out -replace '\s+', ' ').Trim())"
}
$oGhSeam = Invoke-Orch 'op_gha_seam' $null -LockFile $opLock -ProbeJson (New-Obs) -Action Recover -GitHubActions 'true'
if ($oGhSeam.Exit -ne 1 -or $oGhSeam.ProbeCalls.Count -ne 0 -or $oGhSeam.Out -notmatch 'ProbeScript is an offline-test seam') {
    $opFail += "gha-seam: exit=$($oGhSeam.Exit) probe=$($oGhSeam.ProbeCalls.Count) out=$(($oGhSeam.Out -replace '\s+', ' ').Trim())"
}
tc_check 'TEST-CIDEPLOY-055-operator-recover-reports-conditions-respects-the-lock-and-is-refused-in-ci' ($opFail.Count -eq 0) ($opFail -join '; ')

# What counts as a surviving deployment operation (real classifier) and what the incident record yields (real parser).
if ((Get-Command Test-AvbHilConflictProcess -ErrorAction SilentlyContinue) -and (Get-Command Get-AvbHilIncident -ErrorAction SilentlyContinue)) {
    $cls = @(
        @('netcfg.exe', 'netcfg.exe -u MS_IntelAvbFilter', $true), @('NETCFG.EXE', $null, $true), @('pnputil.exe', 'pnputil /enum-drivers', $true),
        @('wevtutil.exe', 'wevtutil um x.man', $true),
        @('powershell.exe', 'powershell.exe -NoProfile -File C:\r\tools\setup\Install-Driver.ps1 -Reinstall', $true),
        @('powershell.exe', '"powershell.exe" -File C:\r\tools\setup\Install-Driver-Elevated.ps1 -Configuration Debug', $true),
        @('pwsh.exe', 'pwsh -File C:\r\tools\ci\Invoke-HilDeployment.ps1 -Action Deploy', $true),
        @('powershell.exe', $null, $true),
        @('powershell.exe', 'powershell.exe -File C:\r\tools\test\Run-Tests-CI.ps1', $false),
        @('Code.exe', 'Code.exe C:\r\tools\setup\Install-Driver.ps1', $false), @('notepad.exe', 'notepad.exe', $false)
    )
    $clsBad = @(foreach ($c in $cls) { $w = Test-AvbHilConflictProcess -Name $c[0] -CommandLine $c[1]; if ([bool]$w -ne $c[2]) { "$($c[0]) '$($c[1])' -> '$w'" } })
    $incP = Join-Path $Tmp 'parse.lock.inflight.json'; [IO.File]::WriteAllText($incP, $incidentBody)
    $i1 = Get-AvbHilIncident -Path $incP
    if (-not $i1.present -or -not $i1.readable -or $i1.verdict -ne 'NEEDS_OPERATOR' -or $i1.runId -ne '44052954003' -or (@($i1.hungPids) -join ',') -ne '16216' -or
        $i1.sha256 -ne (Get-FileHash -LiteralPath $incP).Hash -or $i1.configuration -ne 'Release') { $clsBad += "incident parse: $(($i1 | ConvertTo-Json -Compress))" }
    [IO.File]::WriteAllText($incP, '{ invalid json'); $i2 = Get-AvbHilIncident -Path $incP
    if (-not $i2.present -or $i2.readable -or -not $i2.sha256 -or @($i2.hungPids).Count -ne 0) { $clsBad += "unreadable parse: $(($i2 | ConvertTo-Json -Compress))" }
    $i3 = Get-AvbHilIncident -Path (Join-Path $Tmp 'absent.inflight.json')
    if ($i3.present) { $clsBad += 'absent record reported present' }
    tc_check 'TEST-CIDEPLOY-056-conflicting-operations-and-incident-identity-are-classified' ($clsBad.Count -eq 0) ($clsBad -join '; ')
} else {
    tc_fail 'TEST-CIDEPLOY-056-conflicting-operations-and-incident-identity-are-classified' 'Test-AvbHilConflictProcess / Get-AvbHilIncident missing in tools/lib/DriverDeploy.ps1'
}

# LOCAL SMOKE (structure only, read-only): the real probe returns every observation field on this host and never lists
# itself.  Its values are host-dependent and are NOT asserted; hardware readiness is verified only on the HIL runner.
if (Get-Command Get-AvbHilRecoveryObservation -ErrorAction SilentlyContinue) {
    $real = Get-AvbHilRecoveryObservation -WatchPids @($PID)
    $keys = 'observedUtc', 'processes', 'processError', 'watchedPids', 'service', 'imagePath', 'imageFile', 'imageSha256', 'imageError', 'system32Sha256', 'pendingRenames', 'pendingError', 'bindings', 'bindingsError', 'bindingsStatus', 'bindingsHelper'
    $missingKeys = @($keys | Where-Object { -not $real.Contains($_) })
    $selfListed = @(@($real.processes) | Where-Object { $_ -and [int]$_.pid -eq $PID }).Count
    $watchedSelf = @(@($real.watchedPids) | Where-Object { $_ -and [int]$_.pid -eq $PID -and $_.alive }).Count
    # The real binding query itself (the probe above may legitimately skip it when this host shows a conflict).
    $realBind = if (Get-Command Get-AvbHilBindingObservation -ErrorAction SilentlyContinue) { Get-AvbHilBindingObservation } else { $null }
    tc_check 'TEST-CIDEPLOY-057-LOCALSMOKE-real-observation-probe-returns-every-field-and-excludes-itself' (
        $missingKeys.Count -eq 0 -and $selfListed -eq 0 -and $watchedSelf -eq 1 -and $null -ne $realBind -and $realBind.status -eq 'MEASURED' -and
        $realBind.helper.disposition -eq 'exited'
    ) ("missing={0} selfListed={1} watchedSelf={2} realBinding={3} helper={4} error={5}" -f ($missingKeys -join ','), $selfListed, $watchedSelf,
        $(if ($realBind) { $realBind.status }), $(if ($realBind) { $realBind.helper.disposition }), $(if ($realBind) { $realBind.error }))
} else {
    tc_fail 'TEST-CIDEPLOY-057-LOCALSMOKE-real-observation-probe-returns-every-field-and-excludes-itself' 'Get-AvbHilRecoveryObservation missing in tools/lib/DriverDeploy.ps1'
}

# STATIC: reconciliation runs under the deployment's own lock, before crash evidence and package verification (no
# unlocked gap), and recovery can never produce DEPLOYED (only the verified installation path does).
$orchSrc = [IO.File]::ReadAllText($orch)
$iL = $orchSrc.IndexOf('Enter-AvbHilLock -Kind ''ci'''); $iR = $orchSrc.IndexOf('Invoke-AvbHilReconciliation -Mode ''automatic'''); $iC = $orchSrc.IndexOf('Get-AvbCrashEvidence -Source'); $iP = $orchSrc.IndexOf('Test-AvbDriverPackage -PackageDir')
$ddAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\lib\DriverDeploy.ps1'), [ref]$null, [ref]$null)
$recFns = @($ddAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -match '^(Invoke-AvbHilReconciliation|Get-AvbHilReadiness|Get-AvbHilRecoveryObservation|Get-AvbHilIncident|Get-AvbHilBindingObservation|Invoke-AvbBoundedPowerShell)$' }, $true))
$recDeployed = @($recFns | Where-Object { $_.Extent.Text -match 'DEPLOYED' })
tc_check 'TEST-CIDEPLOY-058-STATIC-reconciliation-is-locked-precedes-package-checks-and-never-yields-deployed' (
    $iL -gt 0 -and $iR -gt $iL -and $iC -gt $iR -and $iP -gt $iC -and $recFns.Count -eq 6 -and $recDeployed.Count -eq 0 -and
    ([regex]::Matches($orchSrc, "Complete-Deployment 'DEPLOYED'")).Count -eq 1
) ("lock@{0} reconcile@{1} crash@{2} pkg@{3} recoveryFunctions={4} mentionDEPLOYED={5}" -f $iL, $iR, $iC, $iP, $recFns.Count, (($recDeployed | ForEach-Object Name) -join ','))

# ---------------------------------------------------------------------------------------------------------
# PR #494 review r4641317470: the binding query (Get-NetAdapterBinding -> INetCfg) can block while a conflicting
# netcfg holds the network configuration.  It is never attempted after a conflict or a failed process enumeration,
# and an attempted query runs in a helper process with an enforced time limit (including output collection).  Only
# that helper is terminated on timeout; installer / netcfg processes are never touched.
# ---------------------------------------------------------------------------------------------------------
$haveBound = [bool]((Get-Command Get-AvbHilBindingObservation -ErrorAction SilentlyContinue) -and (Get-Command Invoke-AvbBoundedPowerShell -ErrorAction SilentlyContinue) -and
                    (Get-Command Get-AvbHilRecoveryObservation -ErrorAction SilentlyContinue) -and (Get-Command Get-AvbHilRecoveryObservation).Parameters.ContainsKey('ProcessQuery') -and
                    (Get-Command Get-AvbHilRecoveryObservation).Parameters.ContainsKey('BindingObservation'))
$script:bindCalls = 0
$countingBinding = { $script:bindCalls++; [ordered]@{ status = 'MEASURED'; bindings = @(); error = $null; helper = $null } }
$fakeNetcfg = { @([pscustomobject]@{ ProcessId = 16216; ParentProcessId = 4; Name = 'netcfg.exe'; CommandLine = 'netcfg.exe -u MS_IntelAvbFilter'; CreationDate = [datetime]'2026-11-17T11:31:40' }) }
if ($haveBound) {
    $script:bindCalls = 0
    $oc = Get-AvbHilRecoveryObservation -WatchPids @(16216) -ProcessQuery $fakeNetcfg -BindingObservation $countingBinding
    $rc059 = Get-AvbHilReadiness -Observation $oc
    tc_check 'TEST-CIDEPLOY-059-detected-conflict-prevents-the-binding-query' (
        $script:bindCalls -eq 0 -and $oc.bindingsStatus -eq 'NOT_ATTEMPTED' -and [string]$oc.bindingsError -match '16216' -and @($oc.processes).Count -eq 1 -and
        $rc059.Decision -eq 'NOT_READY' -and ((@($rc059.Reasons) -join ' | ') -match 'netcfg\.exe PID 16216') -and ((@($rc059.Reasons) -join ' | ') -match 'binding.*NOT_ATTEMPTED')
    ) ("calls={0} status={1} error={2} decision={3} reasons={4}" -f $script:bindCalls, $oc.bindingsStatus, $oc.bindingsError, $rc059.Decision, (@($rc059.Reasons) -join ' | '))

    $script:bindCalls = 0
    $of = Get-AvbHilRecoveryObservation -ProcessQuery { throw 'Win32_Process query denied (fault injection)' } -BindingObservation $countingBinding
    $rc060 = Get-AvbHilReadiness -Observation $of
    tc_check 'TEST-CIDEPLOY-060-failed-process-enumeration-prevents-the-binding-query' (
        $script:bindCalls -eq 0 -and $of.bindingsStatus -eq 'NOT_ATTEMPTED' -and [string]$of.processError -match 'fault injection' -and
        [string]$of.bindingsError -match 'process' -and $rc060.Decision -eq 'NOT_READY'
    ) ("calls={0} status={1} processError={2} bindingsError={3} decision={4}" -f $script:bindCalls, $of.bindingsStatus, $of.processError, $of.bindingsError, $rc060.Decision)

    # Controlled offline stall: the helper sleeps far beyond the limit.  Declared bound = timeout + cleanup.
    $tT = 2; $tC = 5
    # An unrelated sentinel process (started by this test) must survive the helper's termination.
    $sentinel = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList '-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 120' -WindowStyle Hidden -PassThru
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $stall = Get-AvbHilBindingObservation -TimeoutSeconds $tT -CleanupSeconds $tC -Script 'Start-Sleep -Seconds 120'
    $sw.Stop()
    $stallPid = if ($stall.helper) { [int]$stall.helper.pid } else { 0 }
    $stallAlive = ($stallPid -gt 0) -and [bool](Get-Process -Id $stallPid -ErrorAction SilentlyContinue)
    $sentinel.Refresh(); $sentinelAlive = -not $sentinel.HasExited
    tc_preds 'TEST-CIDEPLOY-061-stalled-binding-query-returns-within-the-declared-bound-and-terminates-only-its-helper' ([ordered]@{
        'status TIMEOUT'                         = @(($stall.status -eq 'TIMEOUT'), $stall.status)
        'returned within timeout + cleanup'      = @(($sw.ElapsedMilliseconds -lt (($tT + $tC) * 1000)), "$($sw.ElapsedMilliseconds) ms (bound $(($tT + $tC) * 1000) ms)")
        'helper termination confirmed'           = @(((Get-P $stall.helper 'disposition') -eq 'terminated' -and -not $stallAlive), "disposition='$(Get-P $stall.helper 'disposition')' pid=$stallPid alive=$stallAlive")
        'declared limit recorded'                = @(([int](Get-P $stall.helper 'timeoutSeconds') -eq $tT -and [string]$stall.error -match "exceeded ${tT}s"), "timeoutSeconds=$(Get-P $stall.helper 'timeoutSeconds') error=$($stall.error)")
        'unrelated sentinel still alive'         = @($sentinelAlive, "sentinel PID $($sentinel.Id) alive=$sentinelAlive")
    })
    if (-not $sentinel.HasExited) { Stop-Process -Id $sentinel.Id -Force -ErrorAction SilentlyContinue }   # the test's own sentinel

    # The same stall inside the real reconciliation: evidence persisted, NOT_READY, incident untouched, no archive.
    $toLock = Join-Path $Tmp 'bindtimeout.lock'; $toEv = Join-Path $Tmp 'ev_bindtimeout'; New-Item -ItemType Directory -Path $toEv -Force | Out-Null
    [IO.File]::WriteAllText("$toLock.inflight.json", $incidentBody)
    $obsStall = { param([int[]]$WatchPids) Get-AvbHilRecoveryObservation -WatchPids $WatchPids -ProcessQuery { @() } -BindingObservation { Get-AvbHilBindingObservation -TimeoutSeconds 2 -CleanupSeconds 5 -Script 'Start-Sleep -Seconds 120' } }
    $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
    $rcT = Invoke-AvbHilReconciliation -LockPath $toLock -Mode 'automatic' -LockOwner ([ordered]@{ kind = 'ci'; pid = $PID }) -PreviousLockOwner $null -Observe $obsStall -EvidenceDir $toEv -ArchiveIncident
    $sw2.Stop()
    $toRecs = Get-RecoveryRecords $toLock
    $toDoc = if ($toRecs.Count -eq 1) { Get-Content $toRecs[0].FullName -Raw | ConvertFrom-Json } else { $null }
    tc_check 'TEST-CIDEPLOY-061a-binding-timeout-persists-evidence-returns-not-ready-and-preserves-the-incident' (
        $rcT.decision -eq 'NOT_READY' -and $sw2.ElapsedMilliseconds -lt 30000 -and ((@($rcT.reasons) -join ' ') -match 'binding.*TIMEOUT') -and
        $null -ne $toDoc -and $toDoc.observations.bindingsStatus -eq 'TIMEOUT' -and $toDoc.observations.bindingsHelper.disposition -eq 'terminated' -and
        [IO.File]::ReadAllText("$toLock.inflight.json") -ceq $incidentBody -and (Get-Archives $toLock).Count -eq 0 -and (Test-Path -LiteralPath (Join-Path $toEv 'recovery.json'))
    ) ("decision={0} elapsedMs={1} records={2} status={3} helper={4} archives={5} reasons={6}" -f $rcT.decision, $sw2.ElapsedMilliseconds, $toRecs.Count,
        $(if ($toDoc) { $toDoc.observations.bindingsStatus }), $(if ($toDoc) { $toDoc.observations.bindingsHelper.disposition }), (Get-Archives $toLock).Count, (@($rcT.reasons) -join ' | '))

    # A completing query keeps the normal readiness behaviour (controlled helper output, real parser and decision).
    $okB = Get-AvbHilBindingObservation -TimeoutSeconds 30 -CleanupSeconds 5 -Script "'AVBBIND:[{""name"":""Ethernet"",""enabled"":true},{""name"":""Ethernet 2"",""enabled"":true}]'"
    $okDoc = Get-Content -LiteralPath (New-Obs @{ bindings = @($okB.bindings); bindingsStatus = $okB.status; bindingsError = $okB.error; bindingsHelper = $okB.helper }) -Raw | ConvertFrom-Json
    $rc062 = Get-AvbHilReadiness -Observation $okDoc
    $script:bindCalls = 0
    $ocClean = Get-AvbHilRecoveryObservation -ProcessQuery { @() } -BindingObservation $countingBinding
    tc_check 'TEST-CIDEPLOY-062-successful-binding-query-keeps-normal-readiness' (
        $okB.status -eq 'MEASURED' -and @($okB.bindings).Count -eq 2 -and $okB.helper.disposition -eq 'exited' -and [int]$okB.helper.exitCode -eq 0 -and
        $rc062.Decision -eq 'READY' -and $script:bindCalls -eq 1 -and $ocClean.bindingsStatus -eq 'MEASURED'
    ) ("status={0} bindings={1} helper={2} exit={3} decision={4} [{5}] cleanProbeCalls={6} cleanStatus={7}" -f $okB.status, @($okB.bindings).Count, $(if ($okB.helper) { $okB.helper.disposition }),
        $(if ($okB.helper) { $okB.helper.exitCode }), $rc062.Decision, (@($rc062.Reasons) -join ' | '), $script:bindCalls, $ocClean.bindingsStatus)
} else {
    foreach ($n in 'TEST-CIDEPLOY-059-detected-conflict-prevents-the-binding-query', 'TEST-CIDEPLOY-060-failed-process-enumeration-prevents-the-binding-query',
                   'TEST-CIDEPLOY-061-stalled-binding-query-returns-within-the-declared-bound-and-terminates-only-its-helper',
                   'TEST-CIDEPLOY-061a-binding-timeout-persists-evidence-returns-not-ready-and-preserves-the-incident', 'TEST-CIDEPLOY-062-successful-binding-query-keeps-normal-readiness') {
        tc_fail $n 'bounded binding observation missing (Get-AvbHilBindingObservation / Invoke-AvbBoundedPowerShell / -ProcessQuery / -BindingObservation)'
    }
}

# Helper and lock disposition reach the records: Recover (lock taken and released, release recorded in the evidence
# copy) and Deploy (lock held for the deployment, released only by -Action Release) after a binding timeout.
$dispFail = @()
$tmoObs = @{ bindingsStatus = 'TIMEOUT'; bindings = @(); bindingsError = 'MS_IntelAvbFilter binding query exceeded 60s (helper PID 5555 terminated)'
             bindingsHelper = [ordered]@{ pid = 5555; disposition = 'terminated'; timeoutSeconds = 60; elapsedMs = 60012; exitCode = $null } }
$dLock = Join-Path $Tmp 'disp.lock'
[IO.File]::WriteAllText("$dLock.inflight.json", $incidentBody)
$oRt = Invoke-Orch 'disp_recover' $null -LockFile $dLock -ProbeJson (New-Obs $tmoObs) -Action Recover
$dRecs = Get-RecoveryRecords $dLock
$dDoc = if ($dRecs.Count -eq 1) { Get-Content $dRecs[0].FullName -Raw | ConvertFrom-Json } else { $null }
$rel = $oRt.LockRelease
if ($oRt.Exit -ne 3 -or $null -eq $dDoc -or $dDoc.decision -ne 'NOT_READY' -or $dDoc.observations.bindingsHelper.disposition -ne 'terminated' -or
    $null -eq $rel -or $rel.ok -ne $true -or (Test-Path -LiteralPath $dLock) -or [IO.File]::ReadAllText("$dLock.inflight.json") -cne $incidentBody) {
    $dispFail += "recover: exit=$($oRt.Exit) records=$($dRecs.Count) helper=$(if ($dDoc) { $dDoc.observations.bindingsHelper.disposition }) lockRelease=$(if ($rel) { $rel | ConvertTo-Json -Compress }) lockLeft=$(Test-Path -LiteralPath $dLock)"
}
$rOk = Invoke-Orch 'disp_recover_ok' $null -LockFile $dLock -ProbeJson (New-Obs) -Action Recover
$relOk = $rOk.LockRelease
if ($rOk.Exit -ne 0 -or $null -eq $relOk -or $relOk.ok -ne $true -or (Test-Path -LiteralPath $dLock)) { $dispFail += "recover-ready: exit=$($rOk.Exit) lockRelease=$(if ($relOk) { $relOk | ConvertTo-Json -Compress })" }
$oDt = Invoke-Orch 'disp_deploy' $pOk -LockFile $dLock -ProbeJson (New-Obs $tmoObs)
$depRec = Get-P $oDt.Dep 'recovery'
if ($oDt.Exit -ne 3 -or $null -eq $oDt.Dep -or $oDt.Dep.verdict -ne 'NEEDS_OPERATOR' -or $oDt.Dep.reason -notmatch 'binding.*TIMEOUT' -or $null -eq $depRec -or
    $depRec.observations.bindingsHelper.disposition -ne 'terminated' -or -not $oDt.Dep.lock.ok -or -not (Test-Path -LiteralPath (Join-Path $oDt.Evd 'hil-lock-owner.json')) -or
    [IO.File]::ReadAllText("$dLock.inflight.json") -cne $incidentBody -or (Get-Archives $dLock).Count -ne 0) {
    $dispFail += "deploy: exit=$($oDt.Exit) verdict=$(if ($oDt.Dep) { $oDt.Dep.verdict }) helper=$(if ($depRec) { $depRec.observations.bindingsHelper.disposition }) lockOk=$(if ($oDt.Dep) { $oDt.Dep.lock.ok }) ownerFile=$(Test-Path -LiteralPath (Join-Path $oDt.Evd 'hil-lock-owner.json'))"
}
# The Deploy kept the lock (held for installation and pre-flight); the always() step releases it with the job's owner.
$dRel = Invoke-Orch 'disp_release' $null -LockFile $dLock -Action Release -EvdName 'disp_deploy'
if ($dRel.Exit -ne 0 -or (Test-Path -LiteralPath $dLock) -or $dRel.Out -notmatch '\[LOCK\] released') { $dispFail += "deploy-release: exit=$($dRel.Exit) lockLeft=$(Test-Path -LiteralPath $dLock)" }
tc_check 'TEST-CIDEPLOY-063-helper-and-lock-disposition-are-recorded' ($dispFail.Count -eq 0) ($dispFail -join '; ')

# Repeated -Action Recover into the SAME requested evidence directory (2026-11-20: a later run overwrote the 11:43Z
# attempt's recovery.json).  Every attempt writes its own directory (recovery.json, lock-release.json, SHA256SUMS -
# each written once), reports where, and never replaces an earlier attempt's files or a pre-existing file.
$shLock = Join-Path $Tmp 'shared.lock'
[IO.File]::WriteAllText("$shLock.inflight.json", $incidentBody)
$shEvd = Join-Path $Tmp 'ev_shared'; New-Item -ItemType Directory -Path $shEvd -Force | Out-Null
$legacy = Join-Path $shEvd 'recovery.json'; [IO.File]::WriteAllText($legacy, '{"legacy":"evidence from an earlier layout"}'); $legacySha = (Get-FileHash -LiteralPath $legacy).Hash
function Get-AttemptHashes([string]$Dir) { $h = [ordered]@{}; if ($Dir -and (Test-Path -LiteralPath $Dir)) { foreach ($f in @(Get-ChildItem -LiteralPath $Dir -File | Sort-Object Name)) { $h[$f.Name] = (Get-FileHash -LiteralPath $f.FullName).Hash } }; return $h }
function Test-AttemptManifest([string]$Dir) {
    if (-not $Dir) { return 'no attempt directory reported' }
    $m = Join-Path $Dir 'SHA256SUMS'; if (-not (Test-Path -LiteralPath $m)) { return 'manifest missing' }
    $bad = @(); $listed = @()
    foreach ($l in @(Get-Content -LiteralPath $m)) { if ($l -match '^([0-9A-F]{64})\s+(\S+)') { $listed += $Matches[2]; $f = Join-Path $Dir $Matches[2]; if (-not (Test-Path -LiteralPath $f) -or (Get-FileHash -LiteralPath $f).Hash -ne $Matches[1]) { $bad += "$($Matches[2]) mismatch" } } }
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -File | Where-Object Name -ne 'SHA256SUMS')) { if ($listed -notcontains $f.Name) { $bad += "$($f.Name) not listed" } }
    return ($bad -join ', ')
}
$a1 = Invoke-Orch 'sh1' $null -LockFile $shLock -ProbeJson (New-Obs) -Action Recover -EvdName 'shared'
$a1Hashes = Get-AttemptHashes $a1.Attempt
$a2 = Invoke-Orch 'sh2' $null -LockFile $shLock -ProbeJson (New-Obs) -Action Recover -EvdName 'shared'
$holdSh = Enter-AvbHilLock -Kind 'local' -Label 'operator session' -Path $shLock -IsProcessAlive $alive -Sleep $noSleep
$a3 = Invoke-Orch 'sh3' $null -LockFile $shLock -ProbeJson (New-Obs) -Action Recover -EvdName 'shared'
$null = Exit-AvbHilLock -Owner $holdSh.Owner -Path $shLock
$a1After = Get-AttemptHashes $a1.Attempt
$attemptDirs = @(Get-ChildItem -LiteralPath $shEvd -Directory -Filter 'recover-*' -ErrorAction SilentlyContinue)
$rp1 = [string](Get-P $a1.Recovery 'recordPath'); $rp2 = [string](Get-P $a2.Recovery 'recordPath')
tc_preds 'TEST-CIDEPLOY-064-repeated-recover-keeps-every-attempt-and-reports-its-own-evidence' ([ordered]@{
    'exits 0 / 0 / 1 (READY, READY, busy)'      = @(($a1.Exit -eq 0 -and $a2.Exit -eq 0 -and $a3.Exit -eq 1), "$($a1.Exit)/$($a2.Exit)/$($a3.Exit)")
    'three distinct reported attempts'          = @(($a1.Attempt -and $a2.Attempt -and $a3.Attempt -and $a1.Attempt -ne $a2.Attempt -and $a2.Attempt -ne $a3.Attempt -and $a1.Attempt -ne $a3.Attempt), "'$($a1.Attempt)' '$($a2.Attempt)' '$($a3.Attempt)'")
    'attempts inside the requested directory'   = @(($attemptDirs.Count -eq 3 -and @($a1.Attempt, $a2.Attempt, $a3.Attempt | Where-Object { $_ -and (Split-Path $_ -Parent) -eq $shEvd }).Count -eq 3), "dirs=$($attemptDirs.Count)")
    'first attempt files unchanged'             = @(($a1Hashes.Count -eq 3 -and (($a1Hashes | ConvertTo-Json -Compress) -ceq ($a1After | ConvertTo-Json -Compress))), "before=$($a1Hashes | ConvertTo-Json -Compress) after=$($a1After | ConvertTo-Json -Compress)")
    'first attempt manifest verifies'           = @(((Test-AttemptManifest $a1.Attempt) -eq ''), (Test-AttemptManifest $a1.Attempt))
    'second attempt manifest verifies'          = @(((Test-AttemptManifest $a2.Attempt) -eq ''), (Test-AttemptManifest $a2.Attempt))
    'busy attempt manifest verifies'            = @(((Test-AttemptManifest $a3.Attempt) -eq ''), (Test-AttemptManifest $a3.Attempt))
    'each READY record names its own record'    = @(($rp1 -and $rp2 -and $rp1 -ne $rp2 -and (Test-Path -LiteralPath $rp1) -and (Test-Path -LiteralPath $rp2)), "'$rp1' '$rp2'")
    'lock release recorded per READY attempt'   = @(((Get-P $a1.LockRelease 'ok') -eq $true -and (Get-P $a2.LockRelease 'ok') -eq $true -and $null -eq $a3.LockRelease), "$((Get-P $a1.LockRelease 'ok'))/$((Get-P $a2.LockRelease 'ok'))/$($null -ne $a3.LockRelease)")
    'busy attempt recorded as NOT_EXECUTED_BUSY' = @(((Get-P $a3.Recovery 'decision') -eq 'NOT_EXECUTED_BUSY'), (Get-P $a3.Recovery 'decision'))
    'pre-existing evidence file untouched'      = @(((Get-FileHash -LiteralPath $legacy).Hash -eq $legacySha), (Get-FileHash -LiteralPath $legacy).Hash)
    'incident untouched'                        = @(([IO.File]::ReadAllText("$shLock.inflight.json") -ceq $incidentBody), ([IO.File]::ReadAllText("$shLock.inflight.json") -ceq $incidentBody))
})

# Do not impose a permanent hold after a completed previous deployment with affirmative machineOk.
$priorSafeLock = Join-Path $Tmp 'prior_safe.lock'
[IO.File]::WriteAllText("$priorSafeLock.inflight.json", '{"schema":"avb-hil-deployment/1","configuration":"Debug","verdict":"DEPLOYED","machineOk":true,"reason":"verified"}')
$oPriorSafe = Invoke-Orch 'prior_safe' $pOk -LockFile $priorSafeLock
tc_check 'TEST-CIDEPLOY-044b-previous-verified-deployment-still-reaches-package-checks' (
    $oPriorSafe.Dep.previousDeployment.verdict -eq 'DEPLOYED' -and $oPriorSafe.Dep.verdict -eq 'REJECTED_PACKAGE' -and $oPriorSafe.Exit -eq 1
) ("previous={0} current={1} exit={2}" -f $oPriorSafe.Dep.previousDeployment.verdict, $oPriorSafe.Dep.verdict, $oPriorSafe.Exit)
$hilSrc = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\hil.yml'))
# Each Debug/Release matrix leg reads the machine state of ITS OWN assigned runner.
# One physical job definition expands into two legs; a remote leg's machine_ok must never govern this leg.
# IN_FLIGHT / NEEDS_OPERATOR / NOT_EXECUTED_BUSY must not become machineOk=true from verdict names alone.
$hilLf = $hilSrc -replace "`r`n", "`n"
$hilStart = $hilLf.IndexOf("`n  hil:`n")
$hilEnd = $hilLf.IndexOf("`n  hil-acceptance:`n")
$hilPhysical = if ($hilStart -ge 0 -and $hilEnd -gt $hilStart) { $hilLf.Substring($hilStart, $hilEnd - $hilStart) } else { '' }
$mokLine = "elseif (`$d.PSObject.Properties['machineOk'] -and `$d.machineOk -eq `$true) { 'true' } else { 'false' }"
$mokStates = @(if (Get-Command Get-AvbMachineOk -ErrorAction SilentlyContinue) { foreach ($v in 'NEEDS_OPERATOR', 'NOT_EXECUTED_BUSY', 'IN_FLIGHT') { if ((Get-AvbMachineOk -Record ([pscustomobject]@{ verdict = $v })).Ok) { $v } } } else { 'Get-AvbMachineOk missing' })
$matrixLocalMachine = (
    $hilPhysical -match '(?m)^      matrix:\s*\r?\n        configuration: \[Debug, Release\]' -and
    $hilPhysical -match '(?m)^    needs: \[authorize\]$' -and
    $hilPhysical -match '(?m)^        id: machine\s*\r?\n        if: always\(\)' -and
    $hilPhysical.Contains("Join-Path `$env:RUNNER_TEMP 'hil-evidence\deployment.json'") -and
    $hilPhysical.Contains("`$d.PSObject.Properties['machineOk']") -and
    $hilPhysical.Contains('Invoke-HilDeployment.ps1 -Action Deploy') -and
    $hilPhysical.Contains('Invoke-HilDeployment.ps1 -Action Release') -and
    $hilPhysical -notmatch 'needs\.hil-(debug|release)\.' -and
    $hilPhysical -notmatch 'needs\.hil\.outputs\.machine_ok'
)
tc_check 'TEST-CIDEPLOY-045-in-flight-or-operator-states-remain-unsafe-per-independent-matrix-leg' `
    (($hilPhysical.Length -gt 0) -and ([regex]::Matches($hilPhysical, [regex]::Escape($mokLine)).Count -eq 1) -and
     ([regex]::Matches($hilLf, [regex]::Escape($mokLine)).Count -eq 1) -and
     $matrixLocalMachine -and ($hilLf -notmatch [regex]::Escape("`$v -in 'NEEDS_OPERATOR'")) -and ($mokStates.Count -eq 0)) `
    "matrix-local machine_ok contract missing, bypassed, or unsafe record accepted: $($mokStates -join ', ')"

# machine_ok after a partially completed deployment: a failed deployment leaves the machine usable for the next
# configuration only when the state recorded after the failure is settled and known (CI run 41500818916 recorded
# DEPLOY_FAILED -> machine_ok=true without looking at the state netcfg -u had left).
if (Get-Command Get-AvbMachineOk -ErrorAction SilentlyContinue) {
    $st = { param([string]$Svc, [object[]]$Pend = @()) [pscustomobject]@{ verdict = 'DEPLOY_FAILED'; install = [pscustomobject]@{ outcome = 'FAILED'; postState = [pscustomobject]@{ service = $Svc; bindings = @(); pendingRenames = $Pend } } } }
    $mo = [ordered]@{
        'DEPLOYED'                           = @([pscustomobject]@{ verdict = 'DEPLOYED' }, $true)
        'REJECTED_PACKAGE (untouched)'       = @([pscustomobject]@{ verdict = 'REJECTED_PACKAGE' }, $true)
        'NOT_EXECUTED_BUSY'                  = @([pscustomobject]@{ verdict = 'NOT_EXECUTED_BUSY' }, $false)
        'NEEDS_OPERATOR'                     = @([pscustomobject]@{ verdict = 'NEEDS_OPERATOR' }, $false)
        'IN_FLIGHT (job lost)'               = @([pscustomobject]@{ verdict = 'IN_FLIGHT' }, $false)
        'no record'                          = @($null, $false)
        'DEPLOY_FAILED, no install record'   = @([pscustomobject]@{ verdict = 'DEPLOY_FAILED'; install = $null }, $false)
        'DEPLOY_FAILED, post NOT_FOUND'      = @((& $st 'NOT_FOUND'), $true)
        'DEPLOY_FAILED, post RUNNING'        = @((& $st 'RUNNING'), $true)
        'DEPLOY_FAILED, post UNKNOWN'        = @((& $st 'UNKNOWN:UNRESOLVED (probe)'), $false)
        'DEPLOY_FAILED, post STOP_PENDING'   = @((& $st 'STOP_PENDING'), $false)
        'DEPLOY_FAILED, reboot rename'       = @((& $st 'NOT_FOUND' @('\??\C:\x\IntelAvbFilter.sys')), $false)
    }
    $wrong = @(foreach ($k in $mo.Keys) { $m = Get-AvbMachineOk -Record $mo[$k][0]; if ([bool]$m.Ok -ne $mo[$k][1] -or -not $m.Reason) { "$k -> ok=$($m.Ok) reason='$($m.Reason)'" } })
    tc_check 'TEST-CIDEPLOY-047-machine-ok-after-a-failed-deployment-requires-a-recorded-settled-known-state' ($wrong.Count -eq 0) ($wrong -join '; ')
} else {
    tc_fail 'TEST-CIDEPLOY-047-machine-ok-after-a-failed-deployment-requires-a-recorded-settled-known-state' 'Get-AvbMachineOk missing in tools/lib/DriverDeploy.ps1'
}
$pv = { param($o, [string]$n) if ($o -and $o.PSObject.Properties[$n]) { $o.PSObject.Properties[$n].Value } else { '<absent>' } }
tc_check 'TEST-CIDEPLOY-048-deployment-record-carries-the-machine-ok-decision' `
    (((& $pv $oUnsigned.Dep 'machineOk') -eq $true) -and [bool](& $pv $oUnsigned.Dep 'machineOkReason') -and ((& $pv $oBusy.Dep 'machineOk') -eq $false)) `
    ("rejected: machineOk={0} ({1}) | busy: machineOk={2}" -f (& $pv $oUnsigned.Dep 'machineOk'), (& $pv $oUnsigned.Dep 'machineOkReason'), (& $pv $oBusy.Dep 'machineOk'))

# Signed-path orchestration: replace the real signature reader through a package signed by the pinned thumbprint is
# not possible offline without a trusted test root; the deployment/pre-flight ordering is exercised with a package
# whose manifest and files are valid and a pinned certificate whose thumbprint the orchestrator reads - signature
# checks are covered by TEST-CIDEPLOY-003 (function level) and rejected here (TEST-CIDEPLOY-040) as they must be.
$ordSrc = [System.IO.File]::ReadAllText($orch)
$iLock = $ordSrc.IndexOf('Enter-AvbHilLock'); $iCrash = $ordSrc.IndexOf('Get-AvbCrashEvidence -Source'); $iPkg = $ordSrc.IndexOf('Test-AvbDriverPackage -PackageDir')
$iInst = $ordSrc.IndexOf('-File $InstallScript'); $iPre = $ordSrc.IndexOf('-File $PreFlightScript')
tc_check 'TEST-CIDEPLOY-043-order-lock-crash-evidence-package-install-preflight' `
    (($iLock -gt 0) -and ($iCrash -gt $iLock) -and ($iPkg -gt $iCrash) -and ($iInst -gt $iPkg) -and ($iPre -gt $iInst) -and ($ordSrc -match "HIL_REQUIRE_DEPLOYED_SHA = '1'") -and
     ($ordSrc -match '-RequireTrusted:\(-not \$SkipTrustCheck\)')) ("lock@{0} crash@{1} pkg@{2} install@{3} preflight@{4}" -f $iLock, $iCrash, $iPkg, $iInst, $iPre)

# ---------------------------------------------------------------------------------------------------------
# #442 controlled clean reinstall with a single eligible package (Q 2026-12-17).  netcfg -l lets Windows choose among
# every published package that declares MS_IntelAvbFilter (HIL run 50022807289: the imported Release package lost to the
# earlier Debug package).  The deployment removes every verified competing own package and verifies the invariant (no
# eligible package, or only the authorized one) immediately before installing; nothing here ranks or compares versions.
# Offline orchestration only: physical removal and installation are hardware-UNVERIFIED until a controlled HIL run.
# ---------------------------------------------------------------------------------------------------------
$have442 = [bool](Get-Command Get-AvbDriverPackageInventory -ErrorAction SilentlyContinue) -and [bool](Get-Command ConvertFrom-AvbPnpUtilDriverXml -ErrorAction SilentlyContinue) -and
           [bool](Get-Command Get-AvbDriverPackageIdentity -ErrorAction SilentlyContinue) -and [bool](Get-Command Get-AvbPackageCandidates -ErrorAction SilentlyContinue)
$fixtureXml = [System.IO.File]::ReadAllText((Join-Path $ScriptDir 'fixtures\pnputil-enum-netservice-20261217.xml'))
$fixtureOems = @('oem8.inf', 'oem63.inf', 'oem55.inf', 'oem53.inf', 'oem57.inf', 'oem64.inf', 'oem5.inf', 'oem26.inf')
$ownOems = @('oem63.inf', 'oem55.inf', 'oem53.inf', 'oem57.inf', 'oem64.inf', 'oem5.inf')
if ($have442) {
    $px = ConvertFrom-AvbPnpUtilDriverXml -Text $fixtureXml
    $own = @($px.drivers | Where-Object { $_.originalName -eq 'intelavbfilter.inf' } | ForEach-Object { $_.publishedName })
    $bad = [ordered]@{ 'not xml' = 'Microsoft PnP Utility: error'; 'other root' = '<?xml version="1.0"?><Other><Driver DriverName="oem1.inf"><OriginalName>a.inf</OriginalName></Driver></Other>'
                       'entry without published name' = '<?xml version="1.0"?><PnpUtil><Driver><OriginalName>intelavbfilter.inf</OriginalName></Driver></PnpUtil>'
                       'published name not oemN.inf' = '<?xml version="1.0"?><PnpUtil><Driver DriverName="..\x.inf"><OriginalName>intelavbfilter.inf</OriginalName></Driver></PnpUtil>' }
    $accepted = @(foreach ($k in $bad.Keys) { if (-not (ConvertFrom-AvbPnpUtilDriverXml -Text $bad[$k]).error) { $k } })
    tc_preds 'TEST-CIDEPLOY-090-pnputil-xml-inventory-parses-the-recorded-hil-output-and-rejects-malformed-output' ([ordered]@{
        'fixture parsed without error'      = @((-not $px.error), $px.error)
        'all 8 published packages in order' = @(((@($px.drivers | ForEach-Object { $_.publishedName }) -join ',') -eq ($fixtureOems -join ',')), (@($px.drivers | ForEach-Object { $_.publishedName }) -join ','))
        'own original INF on the 6 packages' = @((($own -join ',') -eq ($ownOems -join ',')), ($own -join ','))
        'malformed output never parses'     = @(($accepted.Count -eq 0), ($accepted -join ', ')) })

    # Synthetic SystemRoot mirroring the fixture: published INF copies under INF\, store directories with the same INF.
    function New-FakeRoot([string]$Name, [scriptblock]$Mutate = {}) {
        $root = Join-Path $Tmp "root_$Name"; $inf = Join-Path $root 'INF'; $repo = Join-Path $root 'System32\DriverStore\FileRepository'
        New-Item -ItemType Directory -Path $inf, $repo -Force | Out-Null
        foreach ($o in $fixtureOems) {
            $text = if ($ownOems -contains $o) { "[Version]`r`nDriverVer = 12/17/2026,1.0.0.$($o -replace '\D')`r`n[Intel.NTamd64]`r`n%IntelAvbFilter_Desc%=Install, MS_IntelAvbFilter`r`n; $o" } else { "[Version]`r`n; unrelated $o" }
            [System.IO.File]::WriteAllText((Join-Path $inf $o), $text)
            if ($ownOems -contains $o) {
                $d = Join-Path $repo "intelavbfilter.inf_amd64_$($o -replace '\.inf')"; New-Item -ItemType Directory -Path $d -Force | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $d 'intelavbfilter.inf'), $text)
                [System.IO.File]::WriteAllText((Join-Path $d 'intelavbfilter.cat'), "cat $o"); [System.IO.File]::WriteAllText((Join-Path $d 'IntelAvbFilter.sys'), "sys $o")
            }
        }
        & $Mutate $root
        return $root
    }
    $okInvoke = { param($File, $Arguments, $TimeoutSeconds, $WorkDir) $script:invCalls += ,("$File $($Arguments -join ' ')"); return @{ Completed = $true; ExitCode = 0; Output = $fixtureXml } }
    $script:invCalls = @()
    $iFull = Get-AvbDriverPackageInventory -Invoke $okInvoke -TimeoutSeconds 7 -SystemRoot (New-FakeRoot 'full')
    $ownedFull = @($iFull.packages | Where-Object { $_.owned } | ForEach-Object { $_.publishedName })
    $p63 = @($iFull.packages | Where-Object { $_.publishedName -eq 'oem63.inf' }) | Select-Object -First 1
    $p63Dir = if ($p63) { [string]$p63.storeDir } else { '' }
    tc_preds 'TEST-CIDEPLOY-091-inventory-identifies-every-eligible-package-by-content-in-its-unique-store-directory' ([ordered]@{
        'MEASURED'                            = @(($iFull.status -eq 'MEASURED'), "$($iFull.status) $($iFull.error)")
        'exactly the read-only enum command'  = @((($script:invCalls -join ' | ') -eq 'pnputil.exe /enum-drivers /class NetService /format xml'), ($script:invCalls -join ' | '))
        'six own packages owned'              = @((($ownedFull -join ',') -eq ($ownOems -join ',')), ($ownedFull -join ','))
        'two packages not eligible'           = @(((@($iFull.notEligible) -join ',') -eq 'oem8.inf,oem26.inf'), (@($iFull.notEligible) -join ','))
        'oem63 mapped to its directory'       = @(($p63Dir -like '*\intelavbfilter.inf_amd64_oem63'), $p63Dir)
        'identity is the store content'       = @(($p63 -and $p63.identity.sysSha256 -eq (Get-FileHash -LiteralPath (Join-Path $p63Dir 'IntelAvbFilter.sys')).Hash), $(if ($p63) { $p63.identity.sysSha256 })) })

    $unavail = [ordered]@{
        'pnputil rc 1'           = @({ param($F, $A, $T, $W) @{ Completed = $true; ExitCode = 1; Output = 'error' } }, (New-FakeRoot 'rc'))
        'pnputil left running'   = @({ param($F, $A, $T, $W) @{ Completed = $false; ExitCode = $null; Output = 'still running' } }, (New-FakeRoot 'hang'))
        'output not xml'         = @({ param($F, $A, $T, $W) @{ Completed = $true; ExitCode = 0; Output = 'Microsoft PnP Utility' } }, (New-FakeRoot 'text'))
        'published INF missing'  = @($okInvoke, (New-FakeRoot 'noinf' { param($r) Remove-Item -LiteralPath (Join-Path $r 'INF\oem63.inf') }))
        'store unreadable'       = @($okInvoke, (New-FakeRoot 'norepo' { param($r) Remove-Item -LiteralPath (Join-Path $r 'System32\DriverStore\FileRepository') -Recurse }))
    }
    $notUnavail = @(foreach ($k in $unavail.Keys) { $i = Get-AvbDriverPackageInventory -Invoke $unavail[$k][0] -TimeoutSeconds 7 -SystemRoot $unavail[$k][1]
        if ($i.status -ne 'UNAVAILABLE' -or @($i.packages).Count -ne 0 -or -not $i.error) { "$k -> $($i.status) packages=$(@($i.packages).Count) error=$($i.error)" } })
    tc_check 'TEST-CIDEPLOY-092-an-inventory-that-cannot-be-taken-is-unavailable-never-an-empty-store' ($notUnavail.Count -eq 0) ($notUnavail -join '; ')

    $rDup = New-FakeRoot 'dup' { param($r) $s = Join-Path $r 'System32\DriverStore\FileRepository\intelavbfilter.inf_amd64_oem53'; Copy-Item -LiteralPath $s -Destination ($s + '_copy') -Recurse }
    $rNoSys = New-FakeRoot 'nosys' { param($r) Remove-Item -LiteralPath (Join-Path $r 'System32\DriverStore\FileRepository\intelavbfilter.inf_amd64_oem55\IntelAvbFilter.sys') }
    $rForeign = New-FakeRoot 'foreign' { param($r) [System.IO.File]::WriteAllText((Join-Path $r 'INF\oem26.inf'), "[Version]`r`n[M.NTamd64]`r`n%X%=Install, MS_IntelAvbFilter") }
    $get = { param($root, $n) $i = Get-AvbDriverPackageInventory -Invoke $okInvoke -TimeoutSeconds 7 -SystemRoot $root; @($i.packages | Where-Object { $_.publishedName -eq $n }) | Select-Object -First 1 }
    $eDup = & $get $rDup 'oem53.inf'; $eNoSys = & $get $rNoSys 'oem55.inf'; $eFor = & $get $rForeign 'oem26.inf'; $eOther = & $get $rDup 'oem63.inf'
    tc_preds 'TEST-CIDEPLOY-093-ambiguous-incomplete-or-foreign-eligible-packages-are-never-owned' ([ordered]@{
        'two store directories: not owned'   = @(($eDup -and -not $eDup.owned -and ((@($eDup.problems) -join ' ') -match 'not unique')), $(if ($eDup) { @($eDup.problems) -join '; ' } else { 'absent' }))
        'missing sys: not owned'             = @(($eNoSys -and -not $eNoSys.owned -and ((@($eNoSys.problems) -join ' ') -match 'IntelAvbFilter\.sys')), $(if ($eNoSys) { @($eNoSys.problems) -join '; ' } else { 'absent' }))
        'foreign INF declaring the component: eligible, not owned' = @(($eFor -and -not $eFor.owned -and ((@($eFor.problems) -join ' ') -match 'npcap\.inf')), $(if ($eFor) { @($eFor.problems) -join '; ' } else { 'absent' }))
        'other packages unaffected'          = @(($eOther -and $eOther.owned), $(if ($eOther) { $eOther.owned } else { 'absent' })) })

    $tId = Get-AvbDriverPackageIdentity -Dir $pOk.Dir
    $sameSys = [ordered]@{ dir = 'x'; infSha256 = ('E' * 64); catSha256 = $tId.catSha256; sysSha256 = $tId.sysSha256; problems = @() }
    $inv = [ordered]@{ status = 'MEASURED'; error = $null; notEligible = @(); packages = @((New-StoreEntry 'oem64.inf' $tId), (New-StoreEntry 'oem63.inf' (New-OtherIdentity '7')), (New-StoreEntry 'oem70.inf' $sameSys)) }
    $cA = Get-AvbPackageCandidates -Inventory $inv -Target $tId
    $cU = Get-AvbPackageCandidates -Inventory ([ordered]@{ status = 'UNAVAILABLE'; error = 'scripted'; packages = @(); notEligible = @() }) -Target $tId
    $cF = Get-AvbPackageCandidates -Inventory ([ordered]@{ status = 'MEASURED'; error = $null; notEligible = @(); packages = @((New-StoreEntry 'oem26.inf' (New-OtherIdentity '5') @('foreign') 'npcap.inf')) }) -Target $tId
    $cE = Get-AvbPackageCandidates -Inventory ([ordered]@{ status = 'MEASURED'; error = $null; notEligible = @(); packages = @() }) -Target $tId
    $cT = Get-AvbPackageCandidates -Inventory ([ordered]@{ status = 'MEASURED'; error = $null; notEligible = @(); packages = @((New-StoreEntry 'oem64.inf' $tId)) }) -Target $tId
    tc_preds 'TEST-CIDEPLOY-094-ownership-classification-and-the-single-candidate-invariant-use-package-content-only' ([ordered]@{
        'target recognised by content'                 = @(((@($cA.target) -join ',') -eq 'oem64.inf'), (@($cA.target) -join ','))
        'same SYS but other INF is a competitor'       = @(((@($cA.competitors) -join ',') -eq 'oem63.inf,oem70.inf'), (@($cA.competitors) -join ','))
        'competitors: classified, invariant not held'  = @(($cA.ok -and -not $cA.invariant), "ok=$($cA.ok) invariant=$($cA.invariant)")
        'unavailable inventory blocks'                 = @(((-not $cU.ok) -and (-not $cU.invariant) -and ((@($cU.blocking) -join ' ') -match 'scripted')), (@($cU.blocking) -join '; '))
        'foreign package blocks'                       = @(((-not $cF.ok) -and ((@($cF.blocking) -join ' ') -match 'oem26')), (@($cF.blocking) -join '; '))
        'empty store holds the invariant'              = @(($cE.ok -and $cE.invariant), "ok=$($cE.ok) invariant=$($cE.invariant)")
        'only the target holds the invariant'          = @(($cT.ok -and $cT.invariant), "ok=$($cT.ok) invariant=$($cT.invariant)") })
} else {
    foreach ($n in 'TEST-CIDEPLOY-090-pnputil-xml-inventory-parses-the-recorded-hil-output-and-rejects-malformed-output', 'TEST-CIDEPLOY-091-inventory-identifies-every-eligible-package-by-content-in-its-unique-store-directory',
                   'TEST-CIDEPLOY-092-an-inventory-that-cannot-be-taken-is-unavailable-never-an-empty-store', 'TEST-CIDEPLOY-093-ambiguous-incomplete-or-foreign-eligible-packages-are-never-owned',
                   'TEST-CIDEPLOY-094-ownership-classification-and-the-single-candidate-invariant-use-package-content-only') {
        tc_fail $n 'Get-AvbDriverPackageInventory / ConvertFrom-AvbPnpUtilDriverXml / Get-AvbDriverPackageIdentity / Get-AvbPackageCandidates missing in tools/lib/DriverDeploy.ps1'
    }
}

# Deployment sequence.  The scripted store reproduces the RED shape: the authorized package is not yet published, other
# own packages (any configuration, date or version - the fake carries none) are.
$tEntry = New-StoreEntry 'oem90.inf' (Get-OracleIdentity $pOk.Dir)
$redStore = @((New-StoreEntry 'oem63.inf' (New-OtherIdentity '7')), (New-StoreEntry 'oem53.inf' (New-OtherIdentity '8')), (New-StoreEntry 'oem5.inf' (New-OtherIdentity '6')))
function Get-Deletes($d) { return (@($d.Log | Where-Object { $_ -match '^pnputil\.exe /delete-driver ' } | ForEach-Object { ($_ -split ' ')[2] }) -join ',') }
$dC = Invoke-Deploy @{ Store = $redStore }
$iDelFirst = Get-LogIndex $dC '^pnputil\.exe /delete-driver'; $iDelLast = Get-LogLastIndex $dC '^pnputil\.exe /delete-driver'
tc_preds 'TEST-CIDEPLOY-095-competing-own-packages-are-removed-after-uninstall-and-the-invariant-holds-before-install' ([ordered]@{
    'DEPLOYED'                                 = @(($dC.R.outcome -eq 'DEPLOYED'), (Show-D $dC))
    'every competitor removed, nothing else'   = @(((Get-Deletes $dC) -eq 'oem63.inf,oem53.inf,oem5.inf'), (Get-Deletes $dC))
    'removal after netcfg -u, before netcfg -l' = @((($iDelFirst -gt (Get-LogIndex $dC '^netcfg\.exe -u')) -and ($iDelLast -lt (Get-LogIndex $dC '^netcfg\.exe -l'))), "u@$(Get-LogIndex $dC '^netcfg\.exe -u') del@$iDelFirst..$iDelLast l@$(Get-LogIndex $dC '^netcfg\.exe -l')")
    'no force, uninstall or reboot option'     = @((@($dC.Log | Where-Object { $_ -match '^pnputil' -and $_ -match '(?i)/(force|uninstall|reboot)\b' }).Count -eq 0), (($dC.Log | Where-Object { $_ -match '^pnputil' }) -join ' ; '))
    'store holds only the authorized package'  = @((($dC.Store -join ',') -eq 'oem90.inf'), ($dC.Store -join ','))
    'invariant recorded before install'        = @(($dC.R['packages'] -and $dC.R.packages.beforeInstall.candidates.invariant -eq $true), $(if ($dC.R['packages']) { $dC.R.packages.beforeInstall.candidates | ConvertTo-Json -Compress -Depth 4 } else { 'no packages record' }))
    'installed package recorded'               = @(($dC.R['packages'] -and (@($dC.R.packages.afterInstall.candidates.target) -join ',') -eq 'oem90.inf'), $(if ($dC.R['packages']) { $dC.R.packages.afterInstall.candidates | ConvertTo-Json -Compress -Depth 4 } else { 'no packages record' }))
    'recovery source verified before removal'  = @((@($dC.R.steps | Where-Object { $_.step -eq 'recovery-source' -and $_.ok }).Count -eq 1), (($dC.R.steps | ForEach-Object { "$($_.step)=$($_.ok)" }) -join ',')) })

$dFirst = Invoke-Deploy @{ Service = 'NOT_FOUND'; Bindings = @(); InstalledSha = $null }
$dRerun = Invoke-Deploy @{ Store = @($tEntry, (New-StoreEntry 'oem63.inf' (New-OtherIdentity '7'))) }
$dAbsentC = Invoke-Deploy @{ Service = 'NOT_FOUND'; Bindings = @(); InstalledSha = $null; Store = $redStore }
$dSameSys = Invoke-Deploy @{ Store = @((New-StoreEntry 'oem70.inf' ([ordered]@{ dir = 'x'; infSha256 = ('E' * 64); catSha256 = $tEntry.identity.catSha256; sysSha256 = $tEntry.identity.sysSha256; problems = @() }))) }
tc_preds 'TEST-CIDEPLOY-096-one-algorithm-for-every-transition-first-install-rerun-absent-driver-and-identical-sys' ([ordered]@{
    'first install: nothing removed'           = @((($dFirst.R.outcome -eq 'DEPLOYED') -and (Get-Deletes $dFirst) -eq '' -and ($dFirst.Store -join ',') -eq 'oem90.inf'), (Show-D $dFirst))
    'rerun: the published target is kept'      = @((($dRerun.R.outcome -eq 'DEPLOYED') -and (Get-Deletes $dRerun) -eq 'oem63.inf' -and ($dRerun.Store -join ',') -eq 'oem90.inf'), (Show-D $dRerun))
    'absent driver: competitors still removed' = @((($dAbsentC.R.outcome -eq 'DEPLOYED') -and (Get-Deletes $dAbsentC) -eq 'oem63.inf,oem53.inf,oem5.inf' -and (@($dAbsentC.Log | Where-Object { $_ -match '^netcfg\.exe -u' }).Count -eq 0)), (Show-D $dAbsentC))
    'identical SYS, other package: removed'    = @((($dSameSys.R.outcome -eq 'DEPLOYED') -and (Get-Deletes $dSameSys) -eq 'oem70.inf'), (Show-D $dSameSys)) })

$noMutation = { param($d) @($d.Log | Where-Object { $_ -notmatch '^inventory$' }).Count -eq 0 }
$dInvU = Invoke-Deploy @{ Store = $redStore; InventoryFailsAt = @(1) }
$dFor = Invoke-Deploy @{ Store = @($redStore) + (New-StoreEntry 'oem26.inf' (New-OtherIdentity '5') @("declares MS_IntelAvbFilter but original INF 'npcap.inf' is not intelavbfilter.inf") 'npcap.inf') }
$dAmb = Invoke-Deploy @{ Store = @((New-StoreEntry 'oem53.inf' (New-OtherIdentity '8') @('store directory not unique: 2 directories hold this INF'))) }
tc_preds 'TEST-CIDEPLOY-097-unavailable-foreign-or-ambiguous-inventory-fails-before-any-change' ([ordered]@{
    'unavailable: FAILED, nothing changed'  = @((($dInvU.R.outcome -eq 'FAILED') -and (& $noMutation $dInvU) -and ($dInvU.R.reason -match 'untouched')), (Show-D $dInvU))
    'foreign: FAILED, nothing changed'      = @((($dFor.R.outcome -eq 'FAILED') -and (& $noMutation $dFor) -and ($dFor.R.reason -match 'oem26')), (Show-D $dFor))
    'ambiguous: FAILED, nothing changed'    = @((($dAmb.R.outcome -eq 'FAILED') -and (& $noMutation $dAmb) -and ($dAmb.R.reason -match 'not unique')), (Show-D $dAmb))
    'machine stays usable for the next job' = @(((Get-AvbMachineOk ([pscustomobject]@{ verdict = 'DEPLOY_FAILED'; install = $dInvU.R })).Ok), (Get-AvbMachineOk ([pscustomobject]@{ verdict = 'DEPLOY_FAILED'; install = $dInvU.R })).Reason) })

$dDelF = Invoke-Deploy @{ Store = $redStore; DeleteFails = @('oem53.inf') }
$dDelH = Invoke-Deploy @{ Store = $redStore; DeleteHangs = @('oem63.inf') }
$dNoEff = Invoke-Deploy @{ Store = $redStore; DeleteNoEffect = @('oem5.inf') }
$dReInvU = Invoke-Deploy @{ Store = $redStore; InventoryFailsAt = @(2) }
# Inventory calls: 1 before any change, 2 before removal, then one revalidation per competitor (CR-04), then the inventory
# before installation and the one after it - the scripted failures address those last two by number.
$invBeforeInstall = 3 + @($redStore).Count; $invAfterInstall = 5 + @($redStore).Count   # after: the final check before netcfg -l (CR-04) precedes it
$dPostInvU = Invoke-Deploy @{ Store = $redStore; InventoryFailsAt = @($invBeforeInstall) }
$noInstall = { param($d) @($d.Log | Where-Object { $_ -match '^netcfg\.exe -l|^copy IntelAvbFilter\.sys' }).Count -eq 0 }
tc_preds 'TEST-CIDEPLOY-098-failed-removal-or-unverified-invariant-never-installs-and-restores-the-adapters' ([ordered]@{
    'removal rc != 0: FAILED, not installed'      = @((($dDelF.R.outcome -eq 'FAILED') -and (& $noInstall $dDelF) -and ($dDelF.R.reason -match 'oem53') -and ($dDelF.R.adapters.restored -eq $true)), (Show-D $dDelF))
    'removal left running: NEEDS_OPERATOR'        = @((($dDelH.R.outcome -eq 'NEEDS_OPERATOR') -and (& $noInstall $dDelH) -and ($dDelH.R.reason -match 'left running') -and ((Get-Deletes $dDelH) -eq 'oem63.inf')), (Show-D $dDelH))
    'package still present: invariant fails'      = @((($dNoEff.R.outcome -eq 'FAILED') -and (& $noInstall $dNoEff) -and ($dNoEff.R.reason -match 'oem5\.inf')), (Show-D $dNoEff))
    're-enumeration unavailable: nothing removed' = @((($dReInvU.R.outcome -eq 'FAILED') -and (& $noInstall $dReInvU) -and (Get-Deletes $dReInvU) -eq ''), (Show-D $dReInvU))
    'invariant unverifiable: not installed'       = @((($dPostInvU.R.outcome -eq 'FAILED') -and (& $noInstall $dPostInvU)), (Show-D $dPostInvU)) })

$dAppear = Invoke-Deploy @{ Store = $redStore; AppearAfterInstall = (New-StoreEntry 'oem91.inf' (New-OtherIdentity '4')) }
$dLastU = Invoke-Deploy @{ Store = $redStore; InventoryFailsAt = @($invAfterInstall) }
tc_preds 'TEST-CIDEPLOY-099-after-installation-the-authorized-package-must-be-the-only-eligible-package' ([ordered]@{
    'competitor published concurrently: FAILED' = @((($dAppear.R.outcome -eq 'FAILED') -and ($dAppear.R.reason -match 'oem91')), (Show-D $dAppear))
    'final inventory unavailable: FAILED'       = @((($dLastU.R.outcome -eq 'FAILED') -and ($dLastU.R.reason -match '(?i)inventory')), (Show-D $dLastU)) })

# PR #567 review CR-01: a pnputil XML structure other than the documented <PnpUtil><Driver DriverName=...> is an error, never
# an empty or partial driver list (an unrecognised schema would otherwise read as "no competing package").  The documented
# empty result (a PnpUtil element without Driver entries) still means: no published NetService package.
$unsupportedXml = [ordered]@{
    'unknown element instead of Driver' = '<?xml version="1.0"?><PnpUtil Version="1" Command="/enum-drivers"><DriverPackage DriverName="oem63.inf"><OriginalName>intelavbfilter.inf</OriginalName></DriverPackage></PnpUtil>'
    'unknown element next to Driver'    = '<?xml version="1.0"?><PnpUtil><Driver DriverName="oem63.inf"><OriginalName>intelavbfilter.inf</OriginalName></Driver><Error>Access is denied.</Error></PnpUtil>'
    'text content under PnpUtil'        = '<?xml version="1.0"?><PnpUtil>Access is denied.</PnpUtil>' }
$unsupAccepted = @(foreach ($k in $unsupportedXml.Keys) { $u = ConvertFrom-AvbPnpUtilDriverXml -Text $unsupportedXml[$k]; if (-not $u.error) { "$k -> $(@($u.drivers).Count) driver(s)" } })
$emptyXml = ConvertFrom-AvbPnpUtilDriverXml -Text '<?xml version="1.0"?><PnpUtil Version="1" Command="/enum-drivers" />'
$unsupInvoke = { param($F, $A, $T, $W) @{ Completed = $true; ExitCode = 0; Output = $unsupportedXml['unknown element instead of Driver'] } }
$unsupInv = Get-AvbDriverPackageInventory -Invoke $unsupInvoke -TimeoutSeconds 7 -SystemRoot (New-FakeRoot 'unsup')
tc_preds 'TEST-CIDEPLOY-100-unsupported-pnputil-xml-structure-is-rejected-never-an-empty-store' ([ordered]@{
    'unsupported structures rejected'          = @(($unsupAccepted.Count -eq 0), ($unsupAccepted -join '; '))
    'documented empty result still parses'     = @(((-not $emptyXml.error) -and @($emptyXml.drivers).Count -eq 0), "error=$($emptyXml.error)")
    'inventory of an unsupported structure is UNAVAILABLE' = @((($unsupInv.status -eq 'UNAVAILABLE') -and @($unsupInv.packages).Count -eq 0 -and $unsupInv.error), "$($unsupInv.status) $($unsupInv.error)") })

# PR #567 review CR-02: INF eligibility.  A model line may continue over several lines (INF line continuation "\") or quote
# the hardware id; both declare MS_IntelAvbFilter.  A non-comment mention outside a recognised model line is uncertain and
# fails closed (eligible, never owned); a mention in a comment only is not a declaration.
$setInf = { param([string]$Root, [string]$Oem, [string]$Text, [switch]$Store)
    [System.IO.File]::WriteAllText((Join-Path $Root "INF\$Oem"), $Text)
    if ($Store) { [System.IO.File]::WriteAllText((Join-Path $Root "System32\DriverStore\FileRepository\intelavbfilter.inf_amd64_$($Oem -replace '\.inf')\intelavbfilter.inf"), $Text) } }
$rCont  = New-FakeRoot 'cont'  { param($r) & $setInf $r 'oem26.inf' "[Version]`r`n[M.NTamd64]`r`n%X% = Install, \`r`n    MS_IntelAvbFilter`r`n" }
$rQuote = New-FakeRoot 'quote' { param($r) & $setInf $r 'oem26.inf' "[Version]`r`n[M.NTamd64]`r`n%X%=Install, `"MS_IntelAvbFilter`"`r`n" }
$rUnc   = New-FakeRoot 'unc'   { param($r) & $setInf $r 'oem8.inf' "[Version]`r`n[Inst_Ndi]`r`nHKR, Ndi, ComponentId,, MS_IntelAvbFilter`r`n" }
$rCmt   = New-FakeRoot 'cmt'   { param($r) & $setInf $r 'oem8.inf' "[Version]`r`n; replaces MS_IntelAvbFilter in a later release`r`n" }
$rOwnC  = New-FakeRoot 'ownc'  { param($r) & $setInf $r 'oem63.inf' "[Version]`r`nDriverVer = 12/17/2026,1.0.0.63`r`n[Intel.NTamd64]`r`n%IntelAvbFilter_Desc%=Install, \`r`n MS_IntelAvbFilter`r`n" -Store }
$eCont = & $get $rCont 'oem26.inf'; $eQuote = & $get $rQuote 'oem26.inf'; $eUnc = & $get $rUnc 'oem8.inf'; $eOwnC = & $get $rOwnC 'oem63.inf'
$iCmt = Get-AvbDriverPackageInventory -Invoke $okInvoke -TimeoutSeconds 7 -SystemRoot $rCmt
$show = { param($e) if ($e) { "owned=$($e.owned) problems=$(@($e.problems) -join '; ')" } else { 'not eligible' } }
tc_preds 'TEST-CIDEPLOY-101-inf-eligibility-recognises-multiline-and-quoted-models-and-fails-closed-when-uncertain' ([ordered]@{
    'continued model line: eligible, foreign, not owned' = @(($eCont -and -not $eCont.owned), (& $show $eCont))
    'quoted hardware id: eligible, foreign, not owned'   = @(($eQuote -and -not $eQuote.owned), (& $show $eQuote))
    'mention outside a model line: uncertain, not owned' = @(($eUnc -and -not $eUnc.owned -and ((@($eUnc.problems) -join ' ') -match 'uncertain')), (& $show $eUnc))
    'mention in a comment only: not eligible'            = @(((@($iCmt.notEligible) -contains 'oem8.inf') -and -not @($iCmt.packages | Where-Object { $_.publishedName -eq 'oem8.inf' }).Count), "notEligible=$(@($iCmt.notEligible) -join ',')")
    'own package with a continued model line: owned'     = @(($eOwnC -and $eOwnC.owned), (& $show $eOwnC)) })

# PR #567 review CR-03: a hash that cannot be calculated is a recorded problem, never a missing value that compares equal.
# Production execution environment: Invoke-HilDeployment.ps1 starts tools/setup/Install-Driver.ps1 as
# "powershell.exe -NoProfile -ExecutionPolicy Bypass -NonInteractive -File", which sets no StrictMode and no
# $ErrorActionPreference.  An in-process child scope does not reproduce it (measured 2026-12-17: Get-FileHash still threw
# there, while a separate process returned a silent $null), so sub-cases 1-2 run Get-AvbDriverPackageIdentity in exactly
# that invocation: a probe script in this test's temporary folder, stdout (JSON after a marker), stderr and the exit code
# captured separately, bounded, with IntelAvbFilter.sys held open without sharing by this process for the whole child run.
# A probe that cannot deliver its result is PROBE-INFRA (test infrastructure), not a statement about the library.
# Sub-cases 3-5 run in-process under this file's StrictMode Latest / 'Stop', each with its own try/catch (an exception is a
# failed assertion of that case, never an abort); sub-case 5 is the StrictMode caller, where the failure must be handled.
$pLocked = New-StagedPackage 'pkg_locked'
$probe102 = Join-Path $Tmp 'probe102.ps1'
[System.IO.File]::WriteAllText($probe102, @"
param([string]`$Lib, [string]`$Dir)
. `$Lib
try { `$id = Get-AvbDriverPackageIdentity -Dir `$Dir; `$r = [ordered]@{ threw = `$null; identity = `$id } }
catch { `$r = [ordered]@{ threw = "`$(`$_.Exception.GetType().Name): `$(`$_.Exception.Message)"; identity = `$null } }
'PROBE102-JSON:' + (ConvertTo-Json -InputObject `$r -Compress -Depth 4)
exit 0
"@)
$runProbe102 = {
    $o = @{ Infra = $null; Json = $null; Stderr = ''; ExitCode = $null }
    $fs = [System.IO.File]::Open((Join-Path $pLocked.Dir 'IntelAvbFilter.sys'), 'Open', 'Read', 'None')
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'
        $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -NonInteractive -File `"$probe102`" -Lib `"$(Join-Path $RepoRoot 'tools\lib\DriverDeploy.ps1')`" -Dir `"$($pLocked.Dir)`""
        $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $so = $proc.StandardOutput.ReadToEndAsync(); $se = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit(60000)) { try { $proc.Kill() } catch { }; $o.Infra = 'probe did not finish in 60 s'; return $o }
        $o.ExitCode = $proc.ExitCode; $o.Stderr = $se.Result.Trim()
        $line = @($so.Result -split "`r?`n" | Where-Object { $_ -like 'PROBE102-JSON:*' }) | Select-Object -Last 1
        if ($o.ExitCode -ne 0) { $o.Infra = "probe exit code $($o.ExitCode)" }
        elseif (-not $line) { $o.Infra = "probe printed no result (stdout: $($so.Result.Trim()))" }
        else { try { $o.Json = $line.Substring('PROBE102-JSON:'.Length) | ConvertFrom-Json } catch { $o.Infra = "probe result is not JSON: $($_.Exception.Message)" } }
    } catch { $o.Infra = "probe could not run: $($_.Exception.Message)" } finally { $fs.Dispose() }
    return $o }
$pr102 = & $runProbe102
$pid102 = if ($pr102.Json) { $pr102.Json.identity } else { $null }
$infra102 = if ($pr102.Infra) { "PROBE-INFRA: $($pr102.Infra) (stderr: $($pr102.Stderr))" } elseif ($pr102.Json.threw) { "threw in the production environment: $($pr102.Json.threw)" } else { $null }
$guard102 = { param([scriptblock]$Case) try { @{ Value = (& $Case); Error = $null } } catch { @{ Value = $null; Error = "$($_.Exception.GetType().Name): $($_.Exception.Message)" } } }
$tOk = Get-AvbDriverPackageIdentity -Dir $pOk.Dir
$noHash = [ordered]@{ dir = 'x'; infSha256 = $tOk.infSha256; catSha256 = $tOk.catSha256; sysSha256 = $null; problems = @() }   # incomplete, no problem recorded
$r102c = & $guard102 { Get-AvbPackageCandidates -Inventory ([ordered]@{ status = 'MEASURED'; error = $null; notEligible = @(); packages = @((New-StoreEntry 'oem64.inf' $noHash)) }) -Target $noHash }
$r102d = & $guard102 { Get-AvbPackageCandidates -Inventory ([ordered]@{ status = 'MEASURED'; error = $null; notEligible = @(); packages = @((New-StoreEntry 'oem63.inf' $noHash)) }) -Target $tOk }
$fs102 = [System.IO.File]::Open((Join-Path $pLocked.Dir 'IntelAvbFilter.sys'), 'Open', 'Read', 'None')
try { $r102e = & $guard102 { Get-AvbDriverPackageIdentity -Dir $pLocked.Dir } } finally { $fs102.Dispose() }
$cC = $r102c.Value; $cD = $r102d.Value; $idE = $r102e.Value
$preds102 = [ordered]@{
    '1 production process: locked sys is a recorded problem' = @(((-not $infra102) -and $pid102 -and ((@($pid102.problems) -join ' ') -match 'IntelAvbFilter\.sys') -and -not $pid102.sysSha256), $(if ($infra102) { $infra102 } else { "sys=[$($pid102.sysSha256)] problems=[$(@($pid102.problems) -join '; ')] exit=$($pr102.ExitCode) stderr=[$($pr102.Stderr -replace '\s+', ' ')]" }))
    '2 production process: other hashes still calculated'    = @(((-not $infra102) -and $pid102 -and $pid102.infSha256 -match '^[0-9A-F]{64}$' -and $pid102.catSha256 -match '^[0-9A-F]{64}$'), $(if ($infra102) { $infra102 } else { "inf=[$($pid102.infSha256)] cat=[$($pid102.catSha256)]" }))
    '3 incomplete authorized identity blocks'                = @(((-not $r102c.Error) -and $cC -and (-not $cC.ok) -and (-not $cC.invariant) -and @($cC.target).Count -eq 0), $(if ($r102c.Error) { "threw $($r102c.Error)" } else { "ok=$($cC.ok) invariant=$($cC.invariant) target=[$(@($cC.target) -join ',')] blocking=[$(@($cC.blocking) -join '; ')]" }))
    '4 incomplete store identity blocks'                     = @(((-not $r102d.Error) -and $cD -and (-not $cD.ok) -and ((@($cD.blocking) -join ' ') -match 'oem63')), $(if ($r102d.Error) { "threw $($r102d.Error)" } else { "ok=$($cD.ok) competitors=[$(@($cD.competitors) -join ',')] blocking=[$(@($cD.blocking) -join '; ')]" }))
    '5 StrictMode caller: handled, no exception'             = @(((-not $r102e.Error) -and $idE -and ((@($idE.problems) -join ' ') -match 'IntelAvbFilter\.sys')), $(if ($r102e.Error) { "threw $($r102e.Error)" } else { "problems=[$(@($idE.problems) -join '; ')]" })) }
foreach ($k in $preds102.Keys) { Write-Host ("    [102] {0}: {1} -- {2}" -f $k, $(if ($preds102[$k][0]) { 'holds' } else { 'FAILS' }), $preds102[$k][1]) }
tc_preds 'TEST-CIDEPLOY-102-a-hash-that-cannot-be-calculated-is-an-incomplete-identity-never-a-match' $preds102
# PR #567 review CR-04: the authorized identity holds throughout.  Each removal candidate is revalidated against a fresh
# inventory immediately before its deletion - still published, still a competitor and still the content identity that
# was inventoried (Windows re-uses published names: on the HIL host oem5.inf named a local build, later the HIL package) -
# and the authorized package directory is verified again immediately before netcfg -l publishes it.
$isRevalidated = { param($d) $ix = @(for ($i = 0; $i -lt $d.Log.Count; $i++) { if ($d.Log[$i] -match '^pnputil\.exe /delete-driver ') { $i } })
    ($ix.Count -gt 0) -and -not @($ix | Where-Object { $_ -lt 1 -or $d.Log[$_ - 1] -ne 'inventory' }).Count }
$dReuse   = Invoke-Deploy @{ Store = $redStore; RepublishAfterInventory = @{ At = 2; Name = 'oem53.inf'; Identity = $tEntry.identity } }   # the name now holds the authorized content
$dChanged = Invoke-Deploy @{ Store = $redStore; RepublishAfterInventory = @{ At = 2; Name = 'oem5.inf'; Identity = (New-OtherIdentity '9') } }
$pLate = New-StagedPackage 'pkg_late_change'
$dLate = Invoke-Deploy @{ Store = $redStore; TamperPackageOnDelete = (Join-Path $pLate.Dir 'IntelAvbFilter.inf') } $pLate
tc_preds 'TEST-CIDEPLOY-103-removal-candidates-and-the-authorized-package-are-revalidated-immediately-before-use' ([ordered]@{
    'each deletion follows a fresh inventory'              = @(((& $isRevalidated $dC) -and $dC.R.outcome -eq 'DEPLOYED'), (($dC.Log | Where-Object { $_ -match '^inventory$|^pnputil' }) -join ' > '))
    'name now holds the authorized package: not removed'   = @((($dReuse.R.outcome -eq 'FAILED') -and ((Get-Deletes $dReuse) -notmatch 'oem53') -and (& $noInstall $dReuse) -and ($dReuse.R.reason -match 'oem53')), "deletes=$(Get-Deletes $dReuse) | $(Show-D $dReuse)")
    'content changed since the inventory: not removed'     = @((($dChanged.R.outcome -eq 'FAILED') -and ((Get-Deletes $dChanged) -notmatch 'oem5\.inf') -and (& $noInstall $dChanged) -and ($dChanged.R.reason -match 'oem5\.inf')), "deletes=$(Get-Deletes $dChanged) | $(Show-D $dChanged)")
    'authorized package changed before netcfg -l: not installed' = @((($dLate.R.outcome -eq 'FAILED') -and (@($dLate.Log | Where-Object { $_ -match '^netcfg\.exe -l' }).Count -eq 0) -and ($dLate.R.reason -match '(?i)authorized package')), (Show-D $dLate)) })

# PR #567 review CR-05: an inventory whose pnputil did not finish keeps that native status (the process is left running,
# as every bounded native call here) and the deployment is an operator case (NEEDS_OPERATOR, exit 3), like a netcfg or
# wevtutil left running - never FAILED with a "settled" machine that the next configuration may use.  A pnputil that
# finished with an error stays FAILED and machine-usable (TEST-CIDEPLOY-097).
$hangInvoke = { param($F, $A, $T, $W) @{ Completed = $false; ExitCode = $null; Output = "still running after ${T}s (PID 4242, left running)" } }
$iHang = Get-AvbDriverPackageInventory -Invoke $hangInvoke -TimeoutSeconds 7 -SystemRoot (New-FakeRoot 'hang104')
$nat = if ($iHang.Contains('native')) { $iHang.native } else { $null }
$dHang0 = Invoke-Deploy @{ Store = $redStore; InventoryHangsAt = @(1) }
$dHangR = Invoke-Deploy @{ Store = $redStore; InventoryHangsAt = @(3) }                  # the first revalidation
$dHangA = Invoke-Deploy @{ Store = $redStore; InventoryHangsAt = @($invAfterInstall) }
$opCase = { param($d) ($d.R.outcome -eq 'NEEDS_OPERATOR') -and ($d.R.exitCode -eq 3) -and ($d.R.reason -match 'left running') -and
                      -not (Get-AvbMachineOk ([pscustomobject]@{ verdict = 'NEEDS_OPERATOR'; install = $d.R })).Ok }
tc_preds 'TEST-CIDEPLOY-104-an-inventory-left-running-keeps-its-native-status-and-makes-the-machine-an-operator-case' ([ordered]@{
    'native status preserved'                 = @((($iHang.status -eq 'UNAVAILABLE') -and $nat -and $nat.completed -eq $false -and ([string]$nat.output -match 'PID 4242')), $(if ($nat) { $nat | ConvertTo-Json -Compress } else { "no native status (keys: $(@($iHang.Keys) -join ','))" }))
    'before any change: operator case, untouched' = @(((& $opCase $dHang0) -and (& $noMutation $dHang0)), (Show-D $dHang0))
    'at revalidation: operator case, not installed' = @(((& $opCase $dHangR) -and (& $noInstall $dHangR) -and (Get-Deletes $dHangR) -eq ''), "deletes=$(Get-Deletes $dHangR) | $(Show-D $dHangR)")
    'after installation: operator case'       = @((& $opCase $dHangA), (Show-D $dHangA)) })

# PR #567 review CR-06: the deployment record is written incrementally, after every recorded step, by the same writer that
# writes the final install.json (Save-AvbDeploymentRecord), so an interruption keeps every completed observation.  The
# interruption point is netcfg -l (the #328 hang signature): what is on disk when it starts is what a killed installer
# leaves behind.  A failing write never changes the deployment; it is recorded.
$rec105 = Join-Path $Tmp 'install105.json'
$script:onDisk105 = $null
$persist105 = { param($r) Save-AvbDeploymentRecord -Path $rec105 -Record $r }
$probe105 = { $script:onDisk105 = if (Test-Path -LiteralPath $rec105) { try { Get-Content -LiteralPath $rec105 -Raw | ConvertFrom-Json } catch { "unreadable: $($_.Exception.Message)" } } else { $null } }
$d105 = Invoke-Deploy @{ Store = $redStore; Persist = $persist105; InstallProbe = $probe105 }
$disk = $script:onDisk105
$diskSteps = if ($disk -and $disk -isnot [string]) { @($disk.steps | ForEach-Object { $_.step }) } else { @() }
$d105f = Invoke-Deploy @{ Store = $redStore; Persist = { param($r) throw 'disk full (scripted)' } }
$finalOnDisk = if (Test-Path -LiteralPath $rec105) { Get-Content -LiteralPath $rec105 -Raw | ConvertFrom-Json } else { $null }
$instAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\setup\Install-Driver.ps1'), [ref]$null, [ref]$null)
$deployCall = $instAst.Find({ param($x) $x -is [System.Management.Automation.Language.CommandAst] -and $x.GetCommandName() -eq 'Invoke-AvbCiDriverDeployment' }, $true)
$saveCalls = @($instAst.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] -and $x.GetCommandName() -eq 'Save-AvbDeploymentRecord' }, $true))
tc_preds 'TEST-CIDEPLOY-105-the-deployment-record-is-persisted-incrementally-and-survives-an-interruption' ([ordered]@{
    'deployed with incremental persistence'          = @(($d105.R.outcome -eq 'DEPLOYED'), (Show-D $d105))
    'on disk when netcfg -l starts: steps so far'    = @(((@($diskSteps) -contains 'package-revalidate') -and ((@($diskSteps | Select-Object -Last 2) -join ',') -eq 'authorized-package,single-candidate-at-install') -and (@($diskSteps) -notcontains 'netcfg-install')), "steps on disk: $(@($diskSteps) -join ',') $(if ($disk -is [string]) { $disk })")
    'on disk when netcfg -l starts: package evidence' = @(($disk -and $disk -isnot [string] -and @($disk.packages.removals).Count -eq 3 -and $disk.packages.beforeInstall.candidates.invariant -eq $true -and $disk.packages.removals[0].identity.sysSha256 -match '^[0-9A-F]{64}$'), $(if ($disk -and $disk -isnot [string]) { "removals=$(@($disk.packages.removals).Count) invariant=$($disk.packages.beforeInstall.candidates.invariant)" } else { 'no record on disk' }))
    'final record = returned record'                 = @(($finalOnDisk -and $finalOnDisk.outcome -eq 'DEPLOYED' -and @($finalOnDisk.steps).Count -eq @($d105.R.steps).Count), $(if ($finalOnDisk) { "outcome=$($finalOnDisk.outcome) steps=$(@($finalOnDisk.steps).Count)/$(@($d105.R.steps).Count)" } else { 'absent' }))
    'failing write: deployment unchanged, recorded'  = @((($d105f.R.outcome -eq 'DEPLOYED') -and ([string]$d105f.R['persistError'] -match 'disk full')), "$(Show-D $d105f) persistError=$(if ($d105f.R -is [System.Collections.IDictionary] -and $d105f.R.Contains('persistError')) { $d105f.R.persistError } else { '<none>' })")
    'Install-Driver persists through the same writer' = @(($deployCall -and @($deployCall.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'Persist' }).Count -eq 1 -and $saveCalls.Count -ge 2), "Persist on the call: $(if ($deployCall) { $deployCall.Extent.Text -match '-Persist' } else { 'no call' }); Save-AvbDeploymentRecord calls: $($saveCalls.Count)") })

# PR #567 review CR-06 (outer exception): an exception escaping Invoke-AvbCiDriverDeployment is caught by
# Install-Driver.ps1, whose record then replaces install.json.  That record must keep every observation already persisted
# (steps, package inventories and removals) and add the exception and the FAILED outcome.  Runs Install-Driver.ps1's own
# code - from its outer try to its final record write, taken from the file's syntax tree - with production error handling
# (StrictMode off, $ErrorActionPreference Continue); only the precondition script call (powershell.exe), New-AvbRealSystem
# (the scripted fake) and console output are replaced.
$instText = [IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\setup\Install-Driver.ps1'))
$instAst106 = [System.Management.Automation.Language.Parser]::ParseInput($instText, [ref]$null, [ref]$null)
$call106 = $instAst106.Find({ param($x) $x -is [System.Management.Automation.Language.CommandAst] -and $x.GetCommandName() -eq 'Invoke-AvbCiDriverDeployment' }, $true)
$try106 = $call106; while ($try106 -and $try106 -isnot [System.Management.Automation.Language.TryStatementAst]) { $try106 = $try106.Parent }
$write106 = $instAst106.Find({ param($x) $x -is [System.Management.Automation.Language.IfStatementAst] -and $x.Clauses[0].Item1.Extent.Text -eq '$ResultJson' -and $x.Extent.StartOffset -gt $try106.Extent.EndOffset }, $true)
$rec106 = Join-Path $Tmp 'install106.json'
$installer106 = [scriptblock]::Create("Set-StrictMode -Off; `$ErrorActionPreference = 'Continue'`n" +
    "function powershell.exe { `$global:LASTEXITCODE = 0 }`nfunction New-AvbRealSystem { if (`$null -eq `$sys106) { throw 'real system unavailable (scripted)' }; `$sys106 }`n" +
    "function Write-Host { }`nfunction Write-Info { }`n" +
    # $PSScriptRoot is empty in a created script block: the installer's own value (tools\setup) is substituted.
    $instText.Substring($try106.Extent.StartOffset, $write106.Extent.EndOffset - $try106.Extent.StartOffset).Replace('$PSScriptRoot', "'$((Join-Path $RepoRoot 'tools\setup').Replace("'", "''"))'") + "`n`$result")
$run106 = { param($Sys, $Pkg) $ResultJson = $rec106; $PackageDir = $Pkg.Dir; $ExpectedSysSha256 = $Pkg.Sha; $StepTimeoutSeconds = 4; $sys106 = $Sys
            if (Test-Path -LiteralPath $rec106) { Remove-Item -LiteralPath $rec106 -Force }
            & $installer106 }
$read106 = { if (Test-Path -LiteralPath $rec106) { Get-Content -LiteralPath $rec106 -Raw | ConvertFrom-Json } else { $null } }
$d106 = Invoke-Deploy @{ Store = $redStore; ThrowOnEtwQuery = $true; Runner = $run106 }
$j106 = & $read106
$s106 = if ($j106) { @($j106.steps | ForEach-Object { $_.step }) } else { @() }
$pk106 = if ($j106 -and $j106.PSObject.Properties['packages']) { $j106.packages } else { $null }
$noSys106 = { param($Sys, $Pkg) & $run106 $null $Pkg }
$d106n = Invoke-Deploy @{ Runner = $noSys106 }
$j106n = & $read106
tc_preds 'TEST-CIDEPLOY-106-an-outer-installer-exception-keeps-the-persisted-deployment-evidence' ([ordered]@{
    'installer code located'                  = @(($null -ne $try106 -and $null -ne $write106), "try=$($null -ne $try106) write=$($null -ne $write106)")
    'FAILED, exit 1, reason names the throw'   = @(($d106.R.outcome -eq 'FAILED' -and $d106.R.exitCode -eq 1 -and [string]$d106.R.reason -match 'deployment threw: .*scripted' -and $j106 -and $j106.outcome -eq 'FAILED' -and $j106.exitCode -eq 1), "$(Show-D $d106) | on disk: $(if ($j106) { "$($j106.outcome) exit=$($j106.exitCode)" } else { 'absent' })")
    'completed steps kept'                     = @(((@($s106) -contains 'package-revalidate') -and (@($s106) -contains 'netcfg-install') -and (@($s106) -contains 'installed-package')), "steps on disk: $(@($s106) -join ',')")
    'package evidence kept'                    = @(($pk106 -and @($pk106.removals).Count -eq 3 -and $pk106.afterInstall.candidates.invariant -eq $true), $(if ($pk106) { "removals=$(@($pk106.removals).Count) afterInstall.invariant=$($pk106.afterInstall.candidates.invariant)" } else { 'no package evidence on disk' }))
    'exception recorded'                       = @(($j106 -and $j106.PSObject.Properties['exception'] -and [string]$j106.exception -match 'scripted'), "exception=$(if ($j106 -and $j106.PSObject.Properties['exception']) { $j106.exception } else { '<none>' })")
    # Nothing persisted: FAILED with no deployment observation - its only step is the exception (as the deployment records one).
    'nothing persisted: FAILED, only the exception' = @(($d106n.R.outcome -eq 'FAILED' -and $j106n -and $j106n.outcome -eq 'FAILED' -and [string]$j106n.reason -match 'real system unavailable' -and (@($j106n.steps | ForEach-Object { $_.step }) -join ',') -eq 'exception' -and $j106n.PSObject.Properties['exception'] -and [string]$j106n.exception -match 'real system unavailable'), "$(Show-D $d106n) | on disk: $(if ($j106n) { "$($j106n.outcome) steps=$(@($j106n.steps | ForEach-Object { $_.step }) -join ',') exception=$(if ($j106n.PSObject.Properties['exception']) { $j106n.exception } else { '<none>' })" } else { 'absent' })") })

# PR #567 review CR-04 (identity propagation): the authorized identity is the one Invoke-HilDeployment.ps1 verified
# (Test-AvbDriverPackage: every package file against the manifest), not one measured later by the installer.  Before:
# only the .sys SHA256 reached the installer, which measured the .inf/.cat itself at its start, so a package changed
# after verification became the "authorized" one; the .man was never identity-checked.  Each file of the verified
# identity is changed after verification; the deployment must refuse before any change.  A change to the .man during
# the removals must stop the deployment before netcfg -l.  Install-Driver.ps1's own code (TEST-CIDEPLOY-106 harness)
# must pass the identity through; Invoke-HilDeployment.ps1 must pass the verified values (STATIC: no offline orchestrator
# scenario reaches the installer - the real signature reader rejects the synthetic package).
$verified107 = { param($p) $v = Test-Pkg $p; [ordered]@{ ok = $v.Ok; ExpectedInfSha256 = [string]$v.Manifest.files.'IntelAvbFilter.inf'; ExpectedCatSha256 = [string]$v.Manifest.files.'intelavbfilter.cat'; ExpectedManSha256 = [string]$v.Manifest.files.'IntelAvbFilter.man' } }
$with107 = { param($id, [hashtable]$Over = @{}) $o = @{ ExpectedInfSha256 = $id.ExpectedInfSha256; ExpectedCatSha256 = $id.ExpectedCatSha256; ExpectedManSha256 = $id.ExpectedManSha256 }; foreach ($k in $Over.Keys) { $o[$k] = $Over[$k] }; $o }
$p107 = New-StagedPackage 'pkg_verified107'; $id107 = & $verified107 $p107
$changed107 = [ordered]@{}
foreach ($f in 'IntelAvbFilter.inf', 'intelavbfilter.cat', 'IntelAvbFilter.man') {
    $pc = New-StagedPackage ("pkg_after107_" + $f.Replace('.', '_')); $idc = & $verified107 $pc
    Add-Content -LiteralPath (Join-Path $pc.Dir $f) -Value '; changed after verification (scripted)'
    $changed107[$f] = Invoke-Deploy (& $with107 $idc @{ Store = $redStore }) $pc }
$dV107 = Invoke-Deploy (& $with107 $id107 @{ Store = $redStore }) $p107
$dPart107 = Invoke-Deploy @{ ExpectedInfSha256 = $id107.ExpectedInfSha256; Store = $redStore } $p107
$pMan107 = New-StagedPackage 'pkg_man_late107'; $idMan107 = & $verified107 $pMan107
$dManLate107 = Invoke-Deploy (& $with107 $idMan107 @{ Store = $redStore; TamperPackageOnDelete = (Join-Path $pMan107.Dir 'IntelAvbFilter.man') }) $pMan107
$pkgOf107 = { param($d) $pk = $d.R['packages']; if ($pk -is [System.Collections.IDictionary] -and $pk.Contains('verified')) { $pk.verified } else { $null } }
$refused107 = { param($d) ($d.R.outcome -eq 'FAILED') -and (& $noMutation $d) -and @($d.R.steps | Where-Object { $_.step -eq 'package' -and -not $_.ok }).Count -eq 1 }
# Install-Driver.ps1's own code with the verified identity in its parameters ($installer106: try/catch/final write).
$script:exp107 = $null
$run107 = { param($Sys, $Pkg) $ExpectedInfSha256 = $script:exp107.ExpectedInfSha256; $ExpectedCatSha256 = $script:exp107.ExpectedCatSha256; $ExpectedManSha256 = $script:exp107.ExpectedManSha256; & $run106 $Sys $Pkg }
$pInst107 = New-StagedPackage 'pkg_inst107'; $script:exp107 = & $verified107 $pInst107
Add-Content -LiteralPath (Join-Path $pInst107.Dir 'IntelAvbFilter.inf') -Value '; changed after verification (scripted)'
$dInst107 = Invoke-Deploy @{ Runner = $run107 } $pInst107
$script:exp107 = $id107
$dInstOk107 = Invoke-Deploy @{ Runner = $run107 } $p107
# STATIC: the orchestrator's installer call passes the verified identity of the package verification ($pv).
$orchAst107 = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot 'tools\ci\Invoke-HilDeployment.ps1'), [ref]$null, [ref]$null)
$instCall107 = $orchAst107.Find({ param($x) $x -is [System.Management.Automation.Language.CommandAst] -and @($x.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'ExpectedSysSha256' }).Count -eq 1 }, $true)
$argOf107 = { param([string]$n) if (-not $instCall107) { return $null }; $e = @($instCall107.CommandElements); for ($i = 0; $i -lt $e.Count - 1; $i++) { if ($e[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $e[$i].ParameterName -eq $n) { return $e[$i + 1].Extent.Text } }; return $null }
$orchArgs107 = [ordered]@{ ExpectedInfSha256 = (& $argOf107 'ExpectedInfSha256'); ExpectedCatSha256 = (& $argOf107 'ExpectedCatSha256'); ExpectedManSha256 = (& $argOf107 'ExpectedManSha256') }
tc_preds 'TEST-CIDEPLOY-107-the-identity-verified-by-the-orchestrator-is-the-authorized-identity-throughout-installation' ([ordered]@{
    'verification of the fixtures'               = @(($id107.ok -and $script:exp107.ok), "verified=$($id107.ok)")
    'verified identity: deployed, recorded'      = @(($dV107.R.outcome -eq 'DEPLOYED' -and (& $pkgOf107 $dV107) -and (& $pkgOf107 $dV107).source -eq 'caller' -and (& $pkgOf107 $dV107).infSha256 -eq $id107.ExpectedInfSha256 -and (& $pkgOf107 $dV107).catSha256 -eq $id107.ExpectedCatSha256 -and (& $pkgOf107 $dV107).manSha256 -eq $id107.ExpectedManSha256), "$(Show-D $dV107) verified=$(if (& $pkgOf107 $dV107) { (& $pkgOf107 $dV107) | ConvertTo-Json -Compress } else { '<none>' })")
    '.inf changed after verification: refused'   = @((& $refused107 $changed107['IntelAvbFilter.inf']), (Show-D $changed107['IntelAvbFilter.inf']))
    '.cat changed after verification: refused'   = @((& $refused107 $changed107['intelavbfilter.cat']), (Show-D $changed107['intelavbfilter.cat']))
    '.man changed after verification: refused'   = @((& $refused107 $changed107['IntelAvbFilter.man']), (Show-D $changed107['IntelAvbFilter.man']))
    'incomplete verified identity: refused'      = @(((& $refused107 $dPart107) -and [string]$dPart107.R.reason -match 'incomplete'), (Show-D $dPart107))
    '.man changed during removals: not installed' = @(($dManLate107.R.outcome -eq 'FAILED' -and @($dManLate107.Log | Where-Object { $_ -match '^netcfg\.exe -l' }).Count -eq 0 -and [string]$dManLate107.R.reason -match 'before netcfg -l'), (Show-D $dManLate107))
    'Install-Driver passes it: changed refused'  = @((& $refused107 $dInst107), (Show-D $dInst107))
    'Install-Driver passes it: verified deploys' = @(($dInstOk107.R.outcome -eq 'DEPLOYED'), (Show-D $dInstOk107))
    'STATIC orchestrator passes the verified identity' = @((@($orchArgs107.Values | Where-Object { $_ -match '^\$pv\.Manifest\.files\.' }).Count -eq 3), ($orchArgs107 | ConvertTo-Json -Compress)) })

# PR #567 review CR-04 (single-candidate interval): the driver image copy (bounded retries) and the ETW manifest steps
# (each bounded by StepTimeoutSeconds) lie between the pre-copy single-candidate check and netcfg -l, and nothing there
# prevents another publication of an eligible package.  The pre-copy check stays (an invariant failure leaves the image
# uncopied: $noInstall); a final single-candidate check is the last operation before netcfg -l.
$dOrder108 = Invoke-Deploy @{ Store = $redStore }
$log108 = @($dOrder108.Log); $iL108 = [array]::IndexOf($log108, ($log108 | Where-Object { $_ -match '^netcfg\.exe -l' } | Select-Object -First 1))
$st108 = @($dOrder108.R.steps | ForEach-Object { $_.step }); $iN108 = [array]::IndexOf($st108, 'netcfg-install')
$late108 = New-StoreEntry 'oem77.inf' (New-OtherIdentity '5')
$dLate108 = Invoke-Deploy @{ Store = $redStore; AppearAtEtwRegister = $late108 }
$dPre108 = Invoke-Deploy @{ Store = $redStore; DeleteNoEffect = @('oem53.inf') }
tc_preds 'TEST-CIDEPLOY-108-the-single-candidate-invariant-is-verified-immediately-before-netcfg-l' ([ordered]@{
    'deployed'                                         = @(($dOrder108.R.outcome -eq 'DEPLOYED'), (Show-D $dOrder108))
    'inventory is the last call before netcfg -l'      = @(($iL108 -gt 0 -and $log108[$iL108 - 1] -eq 'inventory'), "before netcfg -l: $(if ($iL108 -gt 0) { $log108[$iL108 - 1] } else { '<no netcfg -l>' })")
    'final check is the last step before netcfg-install' = @(($iN108 -gt 0 -and $st108[$iN108 - 1] -eq 'single-candidate-at-install' -and $dOrder108.R.packages.Contains('atInstall') -and $dOrder108.R.packages.atInstall.candidates.invariant -eq $true), "steps: $($st108 -join ',')")
    'published during ETW registration: not installed' = @(($dLate108.R.outcome -eq 'FAILED' -and @($dLate108.Log | Where-Object { $_ -match '^netcfg\.exe -l' }).Count -eq 0 -and [string]$dLate108.R.reason -match 'oem77'), (Show-D $dLate108))
    'pre-copy check kept: image not copied'            = @(($dPre108.R.outcome -ne 'DEPLOYED' -and (& $noInstall $dPre108) -and @($dPre108.R.steps | Where-Object { $_.step -eq 'single-candidate' -and -not $_.ok }).Count -eq 1), (Show-D $dPre108)) })

# TEST-CIDEPLOY-016c: package-store policy (replaces the bare word "DriverStore" of TEST-CIDEPLOY-016, which also
# rejected the read-only inventory).  Store paths only in the read-only inventory function, which writes nothing;
# '/delete-driver' exactly once, inside Remove-AvbCompetingDriverPackage; no force/uninstall/reboot option and no other
# deletion mechanism anywhere.
function Test-AvbPackageStorePolicy {
    param([string]$Source)
    $tok = $null; $perr = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$tok, [ref]$perr)
    if (@($perr).Count -gt 0) { return @("unparseable source: $(@($perr)[0].Message)") }
    $fnOf = { param($node) $f = $node; while ($null -ne $f -and $f -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $f = $f.Parent }; if ($f) { $f.Name } else { '' } }
    $fnAt = { param([int]$off) $hit = @($ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | Where-Object { $_.Extent.StartOffset -le $off -and $_.Extent.EndOffset -ge $off } | Sort-Object { $_.Extent.EndOffset - $_.Extent.StartOffset }); if ($hit.Count) { $hit[0].Name } else { '' } }
    $v = @(); $deletes = 0
    foreach ($t in @($tok)) {
        if ($t.Kind -eq 'Comment') { continue }
        if ($t.Text -match '(?i)DriverStore|FileRepository' -and (& $fnAt $t.Extent.StartOffset) -ne 'Get-AvbDriverPackageInventory') { $v += "line $($t.Extent.StartLineNumber): package store path outside Get-AvbDriverPackageInventory" }
        if ($t.Text -match '(?i)DiUninstallDriver|SetupUninstallOEMInf|DriverStoreDelete') { $v += "line $($t.Extent.StartLineNumber): package deletion API '$($t.Text)'" }
        if ($t -is [System.Management.Automation.Language.StringToken]) {
            if ($t.Value -match '^(?i)[/-](force|f|uninstall|reboot|d)$|^(?i)/(remove|delete)-device$') { $v += "line $($t.Extent.StartLineNumber): forbidden pnputil option '$($t.Value)'" }
            if ($t.Value -match '(?i)delete-driver') { $deletes++; if ((& $fnAt $t.Extent.StartOffset) -ne 'Remove-AvbCompetingDriverPackage') { $v += "line $($t.Extent.StartLineNumber): '/delete-driver' outside Remove-AvbCompetingDriverPackage" } }
        }
    }
    if ($deletes -gt 1) { $v += "'/delete-driver' appears $deletes times (one call site only)" }
    foreach ($c in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $n = [string]$c.GetCommandName()
        if ($n -match '^(?i)(Remove-Item|ri|rm|rmdir|rd|del|erase|Clear-Content|clc)$') { $v += "line $($c.Extent.StartLineNumber): deletion command '$n'" }
        elseif ((& $fnOf $c) -eq 'Get-AvbDriverPackageInventory' -and $n -match '^(?i)(Copy-Item|cpi|copy|cp|Move-Item|mi|move|mv|Rename-Item|rni|ren|New-Item|ni|Set-Content|sc|Add-Content|ac|Out-File|Set-ItemProperty|sp)$') { $v += "line $($c.Extent.StartLineNumber): write command '$n' in the read-only inventory" }
    }
    foreach ($m in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
        $name = if ($m.Member -is [System.Management.Automation.Language.StringConstantExpressionAst]) { [string]$m.Member.Value } else { '?' }
        if ($name -match '^(?i)Delete$') { $v += "line $($m.Extent.StartLineNumber): .Delete() call" }
        elseif ((& $fnOf $m) -eq 'Get-AvbDriverPackageInventory' -and ($name -eq '?' -or $name -match '^(?i)(Move|Copy|Replace|Write\w*|Create\w*|Append\w*|Open\w*|SetAttributes|Encrypt|Decrypt)$')) { $v += "line $($m.Extent.StartLineNumber): .$name() in the read-only inventory" }
    }
    return $v
}
$storeOk = @'
function Get-AvbDriverPackageInventory { $repo = Join-Path $r 'System32\DriverStore\FileRepository'; Get-ChildItem -LiteralPath $repo -Directory; [System.IO.File]::ReadAllText($p); Get-FileHash -LiteralPath $p }
function Remove-AvbCompetingDriverPackage { param($Sys, $n) & $Sys.Invoke 'pnputil.exe' @('/delete-driver', $n) 60 '' }
'@
$storeCases = [ordered]@{
    'store path in another function'     = "$storeOk`nfunction Get-Other { Join-Path `$r 'System32\DriverStore\FileRepository' }"
    'Remove-Item on the store'           = "$storeOk`nfunction Get-Other { Remove-Item -LiteralPath `$d -Recurse }"
    'IO Directory Delete'                = "$storeOk`nfunction Get-Other { [System.IO.Directory]::Delete(`$d, `$true) }"
    'write inside the inventory'         = $storeOk.Replace('Get-FileHash -LiteralPath $p }', 'Get-FileHash -LiteralPath $p; Copy-Item -LiteralPath $a -Destination $repo }')
    'delete-driver outside the helper'   = "$storeOk`nfunction Get-Other { pnputil.exe '/delete-driver' 'oem5.inf' }"
    'second delete-driver call site'     = $storeOk.Replace("@('/delete-driver', `$n)", "@('/delete-driver', `$n); & `$Sys.Invoke 'pnputil.exe' @('/delete-driver', `$m) 60 ''")
    'force option'                       = $storeOk.Replace("@('/delete-driver', `$n)", "@('/delete-driver', `$n, '/force')")
    'uninstall option'                   = $storeOk.Replace("@('/delete-driver', `$n)", "@('/delete-driver', `$n, '/uninstall')")
    'legacy -d syntax'                   = "$storeOk`nfunction Get-Other { pnputil.exe '-d' 'oem5.inf' }"
    'SetupUninstallOEMInf'               = "$storeOk`n`$sig = 'public static extern bool SetupUninstallOEMInf(string f, int g, IntPtr r);'"
}
$storeBad = @()
$okV = @(Test-AvbPackageStorePolicy -Source $storeOk)
if ($okV.Count -ne 0) { $storeBad += "compliant source rejected: $($okV -join '; ')" }
if (-not ([regex]::IsMatch(($storeOk -split "`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n", '(?i)DriverStore'))) { $storeBad += 'control: the former word rule would not have rejected the read-only inventory (premise of the refinement)' }
foreach ($k in $storeCases.Keys) { if (@(Test-AvbPackageStorePolicy -Source $storeCases[$k]).Count -eq 0) { $storeBad += "not rejected: $k" } }
tc_check 'TEST-CIDEPLOY-016c-package-store-policy-accepts-read-only-inventory-and-one-unforced-delete-driver-site-only' ($storeBad.Count -eq 0) ($storeBad -join '; ')
$storeViol = @(Test-AvbPackageStorePolicy -Source $dd)
tc_check 'TEST-CIDEPLOY-016d-unattended-path-accesses-the-package-store-only-through-the-read-only-inventory-and-the-single-removal-site' ($storeViol.Count -eq 0) ("tools/lib/DriverDeploy.ps1: $($storeViol -join '; ')")

Remove-Item Env:FAKE_INSTALL_RC, Env:FAKE_PRE_RC -ErrorAction SilentlyContinue
Remove-Item $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ""
Write-Host ("  Summary: {0} passed, {1} failed of {2} tests" -f $passed, $failed, $total) -ForegroundColor Cyan
if ($failed -gt 0) { Write-Host "[FAIL] TEST-CIDEPLOY: unattended deployment contract violated" -ForegroundColor Red; exit 1 }
Write-Host "[PASS] TEST-CIDEPLOY: unattended deployment orchestration holds (offline; hardware UNVERIFIED)" -ForegroundColor Green
exit 0
