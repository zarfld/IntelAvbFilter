# test_baseline_restoration.ps1
# TEST-TEST-ISOLATION-001 (#587): shared HIL baseline - predicates, observation and (from WP3 step 4) restoration.
#
# Verifies: #581 (REQ-NF-TEST-ISOLATION-001), AC3 baseline (design 7.1, 7.4)
# Design: 04-design/components/DES-C-TEST-011-ci-hil-reporting-lifecycle-cleanup-gate.md, sections 7 and 8
#
# TC-ISOLATION-02 (WP3 step 3, #593): the neutral-baseline predicates B1-B12 of one observation, per adapter and host. Logic only:
# synthetic observer states, plus the real SSOT headers for the field and capability definitions. Offline: no driver, no adapter,
# no service; a fixture result proves classification logic, never a hardware state (physical evidence: the HIL run of step 3).
# Operator decisions 2026-12-30: Q5 exact comparisons with the session start, no mask (#501, #513); Q11 capability-based
# applicability, unknown applicability and requiredness kept explicit, missing readback never unhealthy; R1 every applicable
# predicate required after every hardware invocation, whatever its safety class; the session start is not assumed healthy.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
. (Join-Path $RepoRoot 'tools\lib\AvbTestReport.ps1')

$script:failed = 0
$script:why = @()
function Expect { param([bool]$Ok, [string]$Why) if (-not $Ok) { $script:why += $Why } }
function Invoke-Case {
    param([string]$Id, [string]$Title, [scriptblock]$Body)
    $script:why = @()
    try { & $Body } catch { $script:why += "exception: $($_.Exception.Message) at $(($_.ScriptStackTrace -split "`n")[0])" }
    if ($script:why.Count -eq 0) { Write-Host "  [PASS] ${Id}: $Title" -ForegroundColor Green; return }
    $script:failed++
    Write-Host "  [FAIL] ${Id}: $Title" -ForegroundColor Red
    $script:why | ForEach-Object { Write-Host "         - $_" }
}

# --- Fixtures: the shape Get-AvbHilState returns (Adapters from PnP, Clock from the driver observer) ----------------------
$I226 = 'PCI\VEN_8086&DEV_125B&SUBSYS_00008086&REV_04\FX226'; $I210 = 'PCI\VEN_8086&DEV_1533&SUBSYS_00008086&REV_03\FX210'
$L226 = '0x0006008006000000'; $L210 = '0x0006008007000000'
$capsI226 = 0x1 -bor 0x2 -bor 0x4 -bor 0x8 -bor 0x10 -bor 0x20 -bor 0x80 -bor 0x100   # synthetic mask, names from $Ssot.Caps
$capsI210 = 0x1 -bor 0x2 -bor 0x80

# Synthetic SSOT, so the cases do not move with the generated headers. Case 'ssot' checks the loader on the real headers.
$Ssot = @{ Caps = @{ INTEL_CAP_BASIC_1588 = 0x1; INTEL_CAP_TSN_TAS = 0x4; INTEL_CAP_TSN_FP = 0x8; INTEL_CAP_PCIe_PTM = 0x10; INTEL_CAP_EEE = 0x100 }
           Supported = @{ '0x125B' = 'INTEL_DEV_I226_V'; '0x1533' = 'INTEL_DEV_I210_AT' }
           Fields = @{ I226 = @{ TSAUXC_EN = [ordered]@{ EN_TT0 = 0x1; EN_CLK0 = 0x4; EN_TT1 = 0x10 }; TXQCTL_PREEMPTABLE = 0x8; TQAVCTRL_PREEMPT_ENA = 0x2 }
                       I210 = @{ TSAUXC_EN = [ordered]@{}; TXQCTL_PREEMPTABLE = $null; TQAVCTRL_PREEMPT_ENA = $null } }
           TasHwRead = @{ READ = 1; NOT_RUNNING = 2; PARTIAL = 3; NO_MMIO = 4 }; TasHwMode = @{ OFF = 1; TSN = 2; UNREADABLE = 3 }
           HwRegState = @{ VALID = 1; NOT_IN_SSOT = 2; READ_FAILED = 3; NO_MMIO = 4; NO_HAL = 5 }; Error = '' }

function New-FxTas { param([int]$Mode = 1, [int]$HwRead = 1, [uint32[]]$Stqt = @(0, 0, 0, 0), [uint32[]]$Txqctl = @(0, 0, 0, 0), [string]$Error = '', [uint32]$Tqavctrl = 0)
    if ($Error) { return [pscustomobject]@{ Ok = $false; Error = $Error; HwRead = $null; HwMode = $null; Regs = $null } }
    return [pscustomobject]@{ Ok = $true; Error = ''; HwRead = $HwRead; HwMode = $Mode
                              Regs = [pscustomobject]@{ tqavctrl = $Tqavctrl; qbvcyclet = 1000000; qbvcyclet_s = 1000000; stqt = $Stqt; endqt = @(0, 0, 0, 0); txqctl = $Txqctl; readFailed = 0 } } }
function New-FxClock { param([string]$Luid, [string]$Did, [string]$Inst, $Caps, [uint32]$Tsauxc = 0, [hashtable]$Regs = @{}, $Tas = $null, [long[]]$Phc = @(1000, 2000), [bool]$Ok = $true, [hashtable]$States = @{})
    $r = [ordered]@{ TSYNCTXCTL = 0x10; TSYNCRXCTL = 0x1A; RXPBSIZE = 0xA2; SRRCTL0 = 0x02000402; TRGTTIML0 = 0; TRGTTIMH0 = 0; TRGTTIML1 = 0; TRGTTIMH1 = 0 }
    foreach ($k in $Regs.Keys) { $r[$k] = $Regs[$k] }
    foreach ($k in $States.Keys) { $r.Remove($k) }   # a register the driver reported not VALID has no value, only its AVB_HWREG_STATE
    return [pscustomobject]@{ Index = 0; Did = $Did; Luid = $Luid; InstanceId = $Inst; Ok = $Ok; Error = $(if ($Ok) { '' } else { 'GET_CLOCK_CONFIG failed (Win32 31)' })
                              Capabilities = $Caps; Timinca = 0x18000000; Tsauxc = $Tsauxc; Registers = $r; RegisterStates = $States; RegistersError = ''
                              Samples = @($Phc | ForEach-Object { [ordered]@{ phcNs = $_ } }); Tas = $Tas } }
function New-FxPnp { param([string]$Inst, [int]$Problem = 0, [string]$Admin = 'Up', [string]$Bound = 'True')
    return [pscustomobject]@{ InstanceId = $Inst; PnpStatus = $(if ($Problem) { 'Error' } else { 'OK' }); Problem = $Problem; AdminStatus = $Admin; MediaStatus = 'Up'; FilterBound = $Bound; Name = 'fx' } }
function New-FxState { param([object[]]$Pnp, [object[]]$Clock)
    $map = @{}; foreach ($c in $Clock) { if ($c.Luid) { $map[$c.Luid] = @($c.InstanceId) } }
    return [pscustomobject]@{ Ok = $true; Error = ''; Adapters = @($Pnp); ClockOk = $true; ClockError = ''; Clock = @($Clock); InstancesByLuid = $map } }
$HostOk = @{ TreeEnded = $true; ServiceRunning = $true }

function Get-Pred { param($List, [string]$Id, [string]$Luid) @($List | Where-Object { $_.id -ceq $Id -and ($null -eq $Luid -or ($_.adapter -and $_.adapter.luid -ceq $Luid)) }) }
function Show-Pred { param($P) if (-not $P) { return '(none)' }; "$($P.id) applicable=$($P.applicable) required=$($P.required) state=$($P.state) cause=$($P.cause) observed='$($P.observed)'" }

$healthy226 = { New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas) }
$start = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((& $healthy226), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))

Invoke-Case 'TC-ISOLATION-02' 'baseline predicates B1-B12: capability-based applicability, explicit requiredness, and deviation, missing readback and failed observation kept apart' {
    $cur = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((& $healthy226), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))
    $p = @(Get-AvbBaselinePredicates -State $cur -Start $start -Ssot $Ssot -HostState $HostOk)
    $bad = @(Get-AvbPredicateProblems -Predicates $p)
    Expect ($bad.Count -eq 0) "the predicates do not validate as a posttest record: $($bad -join '; ')"
    $ids = @('B1-ENABLED', 'B2-FILTER', 'B3-PTP-OUTPUTS', 'B4-TAS', 'B5a-FP-DOCUMENTED', 'B5b-FP-DRIVER', 'B6-CBS', 'B7-PTM', 'B8-TS-CONTROL', 'B9-EEE', 'B10-PFC-VLAN')
    foreach ($l in $L226, $L210) { foreach ($id in $ids) { $n = @(Get-Pred $p $id $l).Count; Expect ($n -eq 1) "$id on $l`: $n entries, expected 1 (no predicate dropped)" } }
    foreach ($id in 'B11-TEST-RESOURCES', 'B12-MANAGEMENT') { $n = @($p | Where-Object { $_.id -ceq $id -and $_.scope -ceq 'host' }).Count; Expect ($n -eq 1) "$id (host): $n entries, expected 1" }

    # Healthy I226 with every readable part neutral and unchanged since the start.
    foreach ($c in @(@('B1-ENABLED', 'HEALTHY'), @('B2-FILTER', 'HEALTHY'), @('B3-PTP-OUTPUTS', 'HEALTHY'), @('B4-TAS', 'HEALTHY'))) {
        $e = @(Get-Pred $p $c[0] $L226)[0]
        Expect ($e.state -ceq $c[1] -and $e.applicable -eq $true -and $e.required -ceq 'YES') "I226 $($c[0]): $(Show-Pred $e), expected $($c[1]), applicable, required YES (R1)"
    }
    # Capability present, no read-only interface: NOT_VERIFIED with its cause, still required - never dropped, never unhealthy.
    foreach ($id in 'B5b-FP-DRIVER', 'B7-PTM', 'B9-EEE') {
        $e = @(Get-Pred $p $id $L226)[0]
        Expect ($e.applicable -eq $true -and $e.required -ceq 'YES' -and $e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'READBACK_UNAVAILABLE') "I226 ${id}: $(Show-Pred $e), expected applicable, YES, NOT_VERIFIED READBACK_UNAVAILABLE"
    }
    # B5a: TQAVCTRL PREEMPT_ENA (SSOT field) and every TXQCTL Preemptable bit read and clear: healthy. B5b (FP_CONFIG)
    # stays separately NOT_VERIFIED: B5a alone never shows that frame preemption was cleaned up.
    $e = @(Get-Pred $p 'B5a-FP-DOCUMENTED' $L226)[0]
    Expect ($e.state -ceq 'HEALTHY' -and $e.observed -match 'PREEMPT_ENA clear' -and $e.observed -match 'PREEMPTABLE clear') "I226 B5a both parts clear: $(Show-Pred $e), expected HEALTHY naming PREEMPT_ENA and PREEMPTABLE clear"
    $e = @(Get-Pred $p 'B5b-FP-DRIVER' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'READBACK_UNAVAILABLE') "I226 B5b while B5a is healthy: $(Show-Pred $e), expected NOT_VERIFIED READBACK_UNAVAILABLE"
    $b5 = { param($Tas, $S = $Ssot) @(Get-Pred @(Get-AvbBaselinePredicates -State (New-FxState @((New-FxPnp $I226)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas $Tas))) -Start $start -Ssot $S -HostState $HostOk) 'B5a-FP-DOCUMENTED' $L226)[0] }
    $e = & $b5 (New-FxTas -Tqavctrl 0x2)
    Expect ($e.state -ceq 'UNHEALTHY' -and $e.observed -match 'PREEMPT_ENA set') "B5a PREEMPT_ENA set: $(Show-Pred $e), expected UNHEALTHY naming PREEMPT_ENA"
    $e = & $b5 (New-FxTas -Txqctl @(0, 0, 8, 0))
    Expect ($e.state -ceq 'UNHEALTHY' -and $e.observed -match 'q2') "B5a queue 2 Preemptable: $(Show-Pred $e), expected UNHEALTHY naming q2"
    $e = & $b5 (New-FxTas -HwRead 3)
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'OBSERVATION_FAILED') "B5a incomplete TAS read: $(Show-Pred $e), expected NOT_VERIFIED OBSERVATION_FAILED"
    $e = & $b5 (New-FxTas -Error 'TAS_QUERY_HW failed (Win32 50)')
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'OBSERVATION_FAILED') "B5a TAS query failed: $(Show-Pred $e), expected NOT_VERIFIED OBSERVATION_FAILED"
    $noPe = @{}; foreach ($k in $Ssot.Keys) { $noPe[$k] = $Ssot[$k] }
    $noPe.Fields = @{ I226 = @{ TSAUXC_EN = $Ssot.Fields.I226.TSAUXC_EN; TXQCTL_PREEMPTABLE = 0x8; TQAVCTRL_PREEMPT_ENA = $null }; I210 = $Ssot.Fields.I210 }
    $e = & $b5 (New-FxTas) $noPe
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'READBACK_UNAVAILABLE' -and $e.observed -match 'PREEMPT_ENA') "B5a without an SSOT PREEMPT_ENA field: $(Show-Pred $e), expected NOT_VERIFIED READBACK_UNAVAILABLE naming PREEMPT_ENA"
    # No capability bit is defined for CBS, PFC or VLAN: applicability and requiredness UNKNOWN, kept (Q11).
    foreach ($l in $L226, $L210) { foreach ($id in 'B6-CBS', 'B10-PFC-VLAN') {
        $e = @(Get-Pred $p $id $l)[0]
        Expect ($e.applicable -ceq 'UNKNOWN' -and $e.required -ceq 'UNKNOWN' -and $e.state -ceq 'NOT_VERIFIED') "$id on $l`: $(Show-Pred $e), expected applicable UNKNOWN, required UNKNOWN, NOT_VERIFIED"
    } }
    # Defined capability bit clear: not applicable, required NO, the mask and bit as its source.
    foreach ($id in 'B4-TAS', 'B5a-FP-DOCUMENTED', 'B7-PTM', 'B9-EEE') {
        $e = @(Get-Pred $p $id $L210)[0]
        Expect ($e.applicable -eq $false -and $e.required -ceq 'NO' -and [string]$e.source -match 'INTEL_CAP_' -and [string]$e.source -match '0x00000083') "I210 ${id}: $(Show-Pred $e) source '$($e.source)', expected not applicable by its capability bit"
    }
    # I210: TSAUXC has no SSOT enable-bit field, so B3 cannot be judged healthy; nothing changed since the start: not unhealthy.
    $e = @(Get-Pred $p 'B3-PTP-OUTPUTS' $L210)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'READBACK_UNAVAILABLE') "I210 B3: $(Show-Pred $e), expected NOT_VERIFIED READBACK_UNAVAILABLE (no SSOT enable bits)"
    # B8: read and unchanged, but the neutral value is undefined (Q5): NEUTRAL_UNDEFINED, not healthy, not unhealthy.
    $e = @(Get-Pred $p 'B8-TS-CONTROL' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'NEUTRAL_UNDEFINED') "I226 B8 unchanged: $(Show-Pred $e), expected NOT_VERIFIED NEUTRAL_UNDEFINED"

    # Confirmed deviations: enable bit set, target time changed (exact, no mask), TAS on, Preemptable bit set, TS control changed.
    $dev = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210 -Problem 22 -Admin 'Down')) @(
        (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tsauxc 0x1 -Regs @{ TRGTTIML1 = 1; TSYNCRXCTL = 0x1B } -Tas (New-FxTas -Mode 2 -Txqctl @(0, 8, 0, 0))))
    $q = @(Get-AvbBaselinePredicates -State $dev -Start $start -Ssot $Ssot -HostState $HostOk)
    foreach ($id in 'B3-PTP-OUTPUTS', 'B4-TAS', 'B5a-FP-DOCUMENTED', 'B8-TS-CONTROL') {
        $e = @(Get-Pred $q $id $L226)[0]; Expect ($e.state -ceq 'UNHEALTHY') "deviated I226 ${id}: $(Show-Pred $e), expected UNHEALTHY"
    }
    $e = @(Get-Pred $q 'B3-PTP-OUTPUTS' $L226)[0]; Expect ($e.observed -match 'EN_TT0' -and $e.observed -match 'TRGTTIML1') "B3 observed '$($e.observed)' does not name the set bit and the changed register"
    # A disabled I210 disappears from the driver's enumeration: B1 unhealthy from PnP, B2 unhealthy, its capabilities unknown.
    $b1 = @($q | Where-Object { $_.id -ceq 'B1-ENABLED' -and $_.adapter -and $_.adapter.instance -ceq $I210 })[0]
    Expect ($b1 -and $b1.state -ceq 'UNHEALTHY' -and $b1.required -ceq 'YES') "disabled I210 B1: $(Show-Pred $b1), expected UNHEALTHY, required YES"
    $b4 = @($q | Where-Object { $_.id -ceq 'B4-TAS' -and $_.adapter -and $_.adapter.instance -ceq $I210 })[0]
    Expect ($b4 -and $b4.applicable -ceq 'UNKNOWN' -and $b4.required -ceq 'UNKNOWN' -and $b4.state -ceq 'NOT_VERIFIED' -and $b4.cause -ceq 'OBSERVATION_FAILED') "disabled I210 B4: $(Show-Pred $b4), expected UNKNOWN/UNKNOWN NOT_VERIFIED OBSERVATION_FAILED (capabilities not observed)"

    # Failed observation attempts stay apart from missing readback: TAS query refused, clock read failed, TAS registers partial.
    $fail = New-FxState @((New-FxPnp $I226)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Error 'TAS_QUERY_HW failed (Win32 50)')))
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State $fail -Start $start -Ssot $Ssot -HostState $HostOk) 'B4-TAS' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'OBSERVATION_FAILED' -and $e.observed -match 'Win32 50') "TAS query failed B4: $(Show-Pred $e), expected NOT_VERIFIED OBSERVATION_FAILED with the error"
    $part = New-FxState @((New-FxPnp $I226)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -HwRead 3)))
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State $part -Start $start -Ssot $Ssot -HostState $HostOk) 'B4-TAS' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'OBSERVATION_FAILED') "TAS partial read B4: $(Show-Pred $e), expected NOT_VERIFIED OBSERVATION_FAILED"
    $ck = New-FxState @((New-FxPnp $I226)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas) -Ok $false))
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State $ck -Start $start -Ssot $Ssot -HostState $HostOk) 'B3-PTP-OUTPUTS' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'OBSERVATION_FAILED') "clock read failed B3: $(Show-Pred $e), expected NOT_VERIFIED OBSERVATION_FAILED"

    # The session start is not assumed healthy: an enable bit already set at the start stays UNHEALTHY and the start says so.
    $badStart = New-FxState @((New-FxPnp $I226)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tsauxc 0x4 -Tas (New-FxTas)))
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State $badStart -Start $badStart -Ssot $Ssot -HostState $HostOk) 'B3-PTP-OUTPUTS' $L226)[0]
    Expect ($e.state -ceq 'UNHEALTHY' -and $e.startState -ceq 'UNHEALTHY') "enable bit set at start and now: $(Show-Pred $e) startState=$($e.startState), expected UNHEALTHY and startState UNHEALTHY"
    # Without a start observation the comparisons with the start cannot be made: not verified, never healthy.
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State $cur -Start $null -Ssot $Ssot -HostState $HostOk) 'B4-TAS' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'OBSERVATION_FAILED') "no start observation B4: $(Show-Pred $e), expected NOT_VERIFIED OBSERVATION_FAILED"

    # A register the driver reports as not VALID: NOT_IN_SSOT, NO_MMIO and NO_HAL mean no readback exists (the I219 SSOT
    # defines no TRGTTIM register); READ_FAILED, an unknown state or no entry at all is a failed observation attempt.
    $trg = @{ TRGTTIML0 = 2; TRGTTIMH0 = 2; TRGTTIML1 = 2; TRGTTIMH1 = 2 }
    $nis = { param([hashtable]$St) New-FxState @((New-FxPnp $I226)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas) -States $St)) }
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State (& $nis $trg) -Start (& $nis $trg) -Ssot $Ssot -HostState $HostOk) 'B3-PTP-OUTPUTS' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'READBACK_UNAVAILABLE' -and $e.observed -match 'NOT_IN_SSOT') "TRGTTIM not in the SSOT B3: $(Show-Pred $e), expected NOT_VERIFIED READBACK_UNAVAILABLE naming NOT_IN_SSOT"
    $rf = @{ TRGTTIML0 = 3 }
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State (& $nis $rf) -Start $start -Ssot $Ssot -HostState $HostOk) 'B3-PTP-OUTPUTS' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'OBSERVATION_FAILED' -and $e.observed -match 'READ_FAILED') "TRGTTIML0 read failed B3: $(Show-Pred $e), expected NOT_VERIFIED OBSERVATION_FAILED naming READ_FAILED"
    $ts = @{ TSYNCTXCTL = 2; TSYNCRXCTL = 2; RXPBSIZE = 2; SRRCTL0 = 2 }
    $e = @(Get-Pred @(Get-AvbBaselinePredicates -State (& $nis $ts) -Start (& $nis $ts) -Ssot $Ssot -HostState $HostOk) 'B8-TS-CONTROL' $L226)[0]
    Expect ($e.state -ceq 'NOT_VERIFIED' -and $e.cause -ceq 'READBACK_UNAVAILABLE') "timestamp control registers not in the SSOT B8: $(Show-Pred $e), expected NOT_VERIFIED READBACK_UNAVAILABLE"

    # Host: a surviving test process tree is a confirmed deviation; the driver's registry values (#461) have no readback here.
    $h = @(@(Get-AvbBaselinePredicates -State $cur -Start $start -Ssot $Ssot -HostState @{ TreeEnded = $false; ServiceRunning = $true }) | Where-Object { $_.id -ceq 'B11-TEST-RESOURCES' })[0]
    Expect ($h.state -ceq 'UNHEALTHY' -and $h.required -ceq 'YES') "B11 with a surviving tree: $(Show-Pred $h), expected UNHEALTHY"
    $h = @($p | Where-Object { $_.id -ceq 'B11-TEST-RESOURCES' })[0]
    Expect ($h.state -ceq 'NOT_VERIFIED' -and $h.cause -ceq 'READBACK_UNAVAILABLE') "B11 tree ended, service running: $(Show-Pred $h), expected NOT_VERIFIED READBACK_UNAVAILABLE (registry part)"

    # What Q12 would do with these entries: confirmed deviations and missing verification are named apart.
    $d = Get-AvbRecoveryNeed -Predicates $q
    Expect ($d.Decision -ceq 'REQUIRED' -and @($d.Confirmed) -contains "B4-TAS@$L226" -and @($d.Unverified).Count -gt 0 -and $d.Reason -match 'confirmed' -and $d.Reason -match 'not verified') "recovery need of the deviated state: $($d.Decision) '$($d.Reason)'"
    $allHealthy = @($p | Where-Object { $_.required -cne 'NO' } | ForEach-Object { $c = [ordered]@{}; foreach ($k in $_.Keys) { $c[$k] = $_[$k] }; $c.state = 'HEALTHY'; $c.Remove('cause'); $c })
    $d = Get-AvbRecoveryNeed -Predicates $allHealthy
    Expect ($d.Decision -ceq 'NOT_REQUIRED' -and @($d.Confirmed).Count -eq 0 -and @($d.Unverified).Count -eq 0) "recovery need when every required predicate is healthy: $($d.Decision) '$($d.Reason)'"

    # The record validator: unknown applicability is accepted; a NOT_VERIFIED entry without its cause is not.
    $nv = [ordered]@{ id = 'B7-PTM'; applicable = $true; required = 'YES'; state = 'NOT_VERIFIED'; observed = ''; source = 'fx' }
    Expect (@(Get-AvbPredicateProblems -Predicates @($nv)) -match 'cause').Count -gt 0 "a NOT_VERIFIED predicate without a cause was accepted"

    # The SSOT loader on the real headers: capability bits from intel.h, field masks from the generated register headers.
    # The supported-device map comes from the runner (Get-AvbHilSupportedDids, from AvbGetIntelDeviceType); names as defined there.
    $real = Get-AvbBaselineSsot -RepoRoot $RepoRoot -Supported @{ '0x125B' = 'INTEL_DEV_I226_V'; '0x1533' = 'INTEL_DEV_I210_AT' }
    Expect (-not $real.Error) "SSOT loader error: $($real.Error)"
    Expect ($real.Caps['INTEL_CAP_TSN_TAS'] -eq 4 -and $real.Caps['INTEL_CAP_EEE'] -eq 256) "capability bits from intel.h: TSN_TAS $($real.Caps['INTEL_CAP_TSN_TAS']), EEE $($real.Caps['INTEL_CAP_EEE'])"
    $f = $real.Fields['I226']
    Expect ($f -and $f.TQAVCTRL_PREEMPT_ENA -eq 2) "I226 TQAVCTRL PREEMPT_ENA from i226_regs.h: $(if ($f) { $f.TQAVCTRL_PREEMPT_ENA }), expected 2 (bit 1)"
    Expect ($f -and $f.TSAUXC_EN['EN_TT0'] -eq 1 -and $f.TSAUXC_EN['EN_CLK0'] -eq 4 -and $f.TXQCTL_PREEMPTABLE -eq 8) "I226 fields from i226_regs.h: $(if ($f) { ($f.TSAUXC_EN.Keys -join ','), $f.TXQCTL_PREEMPTABLE })"
    $g = $real.Fields['I210']
    Expect ($g -and @($g.TSAUXC_EN.Keys).Count -eq 0 -and $null -eq $g.TXQCTL_PREEMPTABLE) "I210 fields from i210_regs.h: TSAUXC enable bits '$(if ($g) { $g.TSAUXC_EN.Keys -join ',' })', expected none defined"
    Expect ($real.TasHwMode['OFF'] -eq 1 -and $real.TasHwRead['READ'] -eq 1) "TAS query values from avb_ioctl.h: OFF $($real.TasHwMode['OFF']), READ $($real.TasHwRead['READ'])"
    $hs = $real.HwRegState
    Expect ($hs -and $hs['VALID'] -eq 1 -and $hs['NOT_IN_SSOT'] -eq 2 -and $hs['READ_FAILED'] -eq 3 -and $hs['NO_MMIO'] -eq 4 -and $hs['NO_HAL'] -eq 5) "snapshot register states from avb_ioctl.h: $(if ($hs) { ($hs.GetEnumerator() | Sort-Object Value | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ',' })"
}

Write-Host "TEST-TEST-ISOLATION-001: failed cases: $($script:failed)"
exit ([int]($script:failed -gt 0))
