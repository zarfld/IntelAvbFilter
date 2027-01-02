# test_baseline_restoration.ps1
# TEST-TEST-ISOLATION-001 (#587): shared HIL baseline - predicates, observation and (from WP3 step 4) restoration.
#
# Verifies: #581 (REQ-NF-TEST-ISOLATION-001), AC3 to AC6 (design 5, 7), offline part
# Design: 04-design/components/DES-C-TEST-011-ci-hil-reporting-lifecycle-cleanup-gate.md, sections 7 and 8
#
# Case IDs: #587 specifies TC-ISOLATION-01 to -05. A suffix names the part of that testcase a case here checks; the text before
# it is the #587 testcase, and Registry.json maps every ID of this file to #587. Everything here is offline verification. The
# physical part of each testcase (#587, disposable HIL state) belongs to tests/hardware/test_baseline_isolation.c (WP4).
#
# TC-ISOLATION-01 (offline part): one init and one cleanup per executable, no runner action between its cases.
#
# TC-ISOLATION-02 (WP3 step 3, #593): the neutral-baseline predicates B1-B12 of one observation, per adapter and host. Logic only:
# synthetic observer states, plus the real SSOT headers for the field and capability definitions. Offline: no driver, no adapter,
# no service; a fixture result proves classification logic, never a hardware state (physical evidence: the HIL run of step 3).
# Operator decisions 2026-12-30: Q5 exact comparisons with the session start, no mask (#501, #513); Q11 capability-based
# applicability, unknown applicability and requiredness kept explicit, missing readback never unhealthy; R1 every applicable
# predicate required after every hardware invocation, whatever its safety class; the session start is not assumed healthy.
#
# TC-ISOLATION-02-SESSION, session round trip (#593 prerequisite of step 4, found in HIL run 52953125282 Release): the session start that
# HardwareUnit writes with New-AvbHilSession and HardwareIntegration reads back with Read-AvbHilSession (ConvertFrom-Json, so
# objects, not hashtables) must give the same predicates as the start kept in memory. Real session writer and reader on a temp
# path; offline, no lock, no hardware.
#
# TC-ISOLATION-03-DECISION (WP3 step 4, #593): the recovery decision per boundary from the predicates (design 7.5, Q12 revised by the
# operator 2026-12-31; P-a to P-e; 7.6). Logic only, on predicates the real predicate code builds from fixture states: no reset
# is performed or simulated here, and a GREEN result says nothing about whether a reset restores real hardware.
#
# TC-ISOLATION-03-SEQUENCE (WP3 step 4, #593): the restoration sequence of one boundary (design 7.5, 8; E2, E6; P-b, P-c) with injected
# observe, classify and reset functions: the record order, an independent baseline-final after every attempt, a reset that does
# not settle, P-c across boundaries of one session, the bounded repeat of P-b and a reset that throws. The reset is a fixture:
# what a real disable and enable does to an adapter is measured on hardware only.
#
# TC-ISOLATION-03-RESET (WP3 step 4, #593; pre-push review 2026-12-31): one bounded adapter reset sequence with injected actions:
# identity, lock and name are checked before anything is sent; disable and enable are separate steps (the enable always sent);
# settle within one bound; every failure path recorded per step. The settle needs exactly one readable driver entry of the
# target: by its NET_LUID, or without one by its verified PnP instance (de9412a, PR #606 review r5116041452). Fixture actions
# only: no adapter is administered, and a
# GREEN result says nothing about real hardware.
#
# TC-ISOLATION-04-OUTCOMES (WP3 step 4, #593; E5): restoration never touches a test result. The same test journal with and without a full
# restoration boundary appended gives the same outcome, case verdicts, counts, exit code and JUnit.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) -Parent
. (Join-Path $RepoRoot 'tools\lib\AvbTestReport.ps1')
. (Join-Path $RepoRoot 'tools\lib\HilLock.ps1')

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
function New-FxClock { param([string]$Luid, [string]$Did, [string]$Inst, $Caps, [uint32]$Tsauxc = 0, [hashtable]$Regs = @{}, $Tas = $null, [long[]]$Phc = @(1000, 2000), [bool]$Ok = $true, [hashtable]$States = @{}, [string]$ErrorText = 'GET_CLOCK_CONFIG failed (Win32 31)')
    $r = [ordered]@{ TSYNCTXCTL = 0x10; TSYNCRXCTL = 0x1A; RXPBSIZE = 0xA2; SRRCTL0 = 0x02000402; TRGTTIML0 = 0; TRGTTIMH0 = 0; TRGTTIML1 = 0; TRGTTIMH1 = 0 }
    foreach ($k in $Regs.Keys) { $r[$k] = $Regs[$k] }
    foreach ($k in $States.Keys) { $r.Remove($k) }   # a register the driver reported not VALID has no value, only its AVB_HWREG_STATE
    return [pscustomobject]@{ Index = 0; Did = $Did; Luid = $Luid; InstanceId = $Inst; Ok = $Ok; Error = $(if ($Ok) { '' } else { $ErrorText })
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

    # (u1)/(u2) the current state was not observed at all (operator 2027-01-02): no required adapter predicate is dropped. Every
    #      adapter of the start observation keeps its predicates - the start's identity, applicability and requiredness -
    #      NOT_VERIFIED with the observation failure (OBSERVATION_FAILED, the reason in observed): never healthy, nothing invented.
    $sl = @(Get-AvbBaselinePredicates -State $start -Start $start -Ssot $Ssot -HostState $HostOk)
    foreach ($un in @(@{ Ok = $false; Error = 'Get-PnpDevice failed: iso02'; Adapters = @(); ClockOk = $false; ClockError = 'x'; Clock = @() },
                      @{ Ok = $false; Error = 'stalled'; Adapters = @(); ClockOk = $false; ClockError = 'stalled'; Clock = @(); Stalled = 'the observation did not return within 60000 ms' })) {
        $why = if ($un['Stalled']) { 'did not return' } else { 'Get-PnpDevice failed: iso02' }
        $p = @(Get-AvbBaselinePredicates -State $un -Start $start -Ssot $Ssot -HostState $HostOk)
        $bad = @(Get-AvbPredicateProblems -Predicates $p)
        Expect ($bad.Count -eq 0) "unobserved state ($why): the predicates do not validate: $($bad -join '; ')"
        foreach ($l in $L226, $L210) { foreach ($id in $ids) {
            $e = @(Get-Pred $p $id $l); $s0 = @(Get-Pred $sl $id $l)[0]
            $good = $e.Count -eq 1 -and $e[0].state -ceq 'NOT_VERIFIED' -and "$($e[0].applicable)" -ceq "$($s0.applicable)" -and $e[0].required -ceq $s0.required -and
                    $e[0].observed -match [regex]::Escape($why) -and $e[0].source -match 'start observation' -and $e[0].startState -and $e[0].startState -cne 'NOT_OBSERVED' -and
                    ($s0.required -ceq 'NO' -or $e[0].cause -ceq 'OBSERVATION_FAILED')
            Expect $good "unobserved state ($why) $id on $l`: $(if ($e.Count) { Show-Pred $e[0] } else { '(none)' }); start $(Show-Pred $s0)" } }
    }
    # (u3) an observation that succeeded but no longer lists an adapter of the start (PR #606 review r5121722919): State.Ok says the
    #      enumeration ran, not that every session adapter was found. The I210, gone from PnP and from the driver, keeps every
    #      predicate of the start - NOT_VERIFIED, OBSERVATION_FAILED, "missing from this observation" - never dropped, never healthy.
    $gone = New-FxState @((New-FxPnp $I226)) @((& $healthy226))
    $p = @(Get-AvbBaselinePredicates -State $gone -Start $start -Ssot $Ssot -HostState $HostOk)
    $bad = @(Get-AvbPredicateProblems -Predicates $p)
    Expect ($bad.Count -eq 0) "(u3) the predicates do not validate: $($bad -join '; ')"
    foreach ($id in $ids) {
        $e = @(Get-Pred $p $id $L210); $s0 = @(Get-Pred $sl $id $L210)[0]
        Expect ($e.Count -eq 1 -and $e[0].state -ceq 'NOT_VERIFIED' -and $e[0].observed -match 'missing from this observation' -and $e[0].required -ceq $s0.required -and
                "$($e[0].applicable)" -ceq "$($s0.applicable)" -and ($s0.required -ceq 'NO' -or $e[0].cause -ceq 'OBSERVATION_FAILED')) "(u3) missing I210 $id`: $(if ($e.Count) { Show-Pred $e[0] } else { '(none)' })"
        $n = @(Get-Pred $p $id $L226).Count; Expect ($n -eq 1) "(u3) present I226 $id`: $n entries, expected 1"
    }
    # (u4) an adapter disabled now (PnP lists it, the driver does not; keyed by its PnP instance, no NET_LUID) is present, not
    #      missing: its own predicates (B1 UNHEALTHY), no second set from the start.
    $dis = New-FxState @((New-FxPnp $I226 -Problem 22 -Admin 'Disabled'), (New-FxPnp $I210)) @((New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))
    $p = @(Get-AvbBaselinePredicates -State $dis -Start $start -Ssot $Ssot -HostState $HostOk)
    $b1 = @($p | Where-Object { $_.id -ceq 'B1-ENABLED' -and $_.adapter -and ([string]$_.adapter.instance -ieq $I226 -or [string]$_.adapter.luid -ceq $L226) })
    Expect ($b1.Count -eq 1 -and $b1[0].state -ceq 'UNHEALTHY' -and $b1[0].observed -notmatch 'missing from this observation') "(u4) disabled I226 B1: $(@($b1 | ForEach-Object { Show-Pred $_ }) -join ' | ')"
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

Invoke-Case 'TC-ISOLATION-02-SESSION' 'session start read back from the session file gives the same predicates as the start in memory (HardwareUnit -> HardwareIntegration)' {
    $dir = Join-Path $env:TEMP ("avbiso02_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $p = Join-Path $dir 'session.json'
        # The current state differs from the start: I226 EN_CLK0 set and TAS in TSN mode; the I210 as at the start.
        $cur = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tsauxc 0x4 -Tas (New-FxTas -Mode 2)),
                                                                     (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))
        $null = New-AvbHilSession -Path $p -SessionId 'ci:1:1' -Owner ([ordered]@{ host = $env:COMPUTERNAME; pid = 1 }) -Baseline $start -Provenance ([ordered]@{ suite = 'HardwareUnit' })
        $rs = Read-AvbHilSession -Path $p
        Expect ($rs.State -ceq 'OK') "session file not read back: $($rs.State) $($rs.Why)"
        $back = $rs.Session.baseline
        Expect ($back.InstancesByLuid -isnot [System.Collections.IDictionary]) "premise: the map read back is $($back.InstancesByLuid.GetType().Name), expected an object from ConvertFrom-Json"
        $mem = @(Get-AvbBaselinePredicates -State $cur -Start $start -Ssot $Ssot -HostState $HostOk)
        $got = @(Get-AvbBaselinePredicates -State $cur -Start $back -Ssot $Ssot -HostState $HostOk)
        $sig = { param($e) "$($e.id)|$(Get-AvbBaselineKey $e)|$($e.applicable)|$($e.required)|$($e.state)|$(if ($e.Contains('cause')) { $e.cause })|$($e.startState)|$(if ($e.adapter) { "$($e.adapter.luid)/$($e.adapter.instance)" })" }
        $a = @($mem | ForEach-Object { & $sig $_ }); $b = @($got | ForEach-Object { & $sig $_ })
        Expect ($a.Count -gt 0 -and $a.Count -eq $b.Count) "predicate count: in memory $($a.Count), read back $($b.Count)"
        foreach ($i in 0..([Math]::Min($a.Count, $b.Count) - 1)) { Expect ($a[$i] -ceq $b[$i]) "predicate $i differs: in memory '$($a[$i])', read back '$($b[$i])'" }
        $e = @(Get-Pred $got 'B4-TAS' $L226)[0]
        Expect ($e -and $e.state -ceq 'UNHEALTHY' -and $e.startState -ceq 'HEALTHY') "B4 on the I226 against the read-back start: $(Show-Pred $e) startState=$(if ($e) { $e.startState }), expected UNHEALTHY with startState HEALTHY"
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Case 'TC-ISOLATION-03-DECISION' 'recovery decision per adapter: only confirmed deviations and evidenced observation failures are eligible; eligibility kept apart from health (Q12 revised, P-a to P-e, 7.6)' {
    $both = { param($c226) New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @($c226, (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
    $predsOf = { param($st, [hashtable]$hs = $HostOk) @(Get-AvbBaselinePredicates -State $st -Start $start -Ssot $Ssot -HostState $hs) }
    $partOf = { param($dec, [string]$Id, [string]$Key) @(@($dec.Parts) | Where-Object { $_.predicate -ceq $Id -and $_.adapter -ceq $Key }) }
    $show = { param($dec) "$($dec.Decision) targets=[$(@($dec.Targets) -join ',')] '$($dec.Reason)' parts=$(ConvertTo-Json @($dec.Parts) -Compress -Depth 4)" }

    # (a) Every required predicate healthy: nothing to do, no part.
    $allHealthy = @(& $predsOf (& $both (& $healthy226)) | ForEach-Object { $c = [ordered]@{}; foreach ($k in $_.Keys) { $c[$k] = $_[$k] }; if ($c.required -cne 'NO') { $c.state = 'HEALTHY'; $c.cause = $null; $c.deviations = @() }; $c })
    $d = Get-AvbRecoveryDecision -Predicates $allHealthy -State (& $both (& $healthy226))
    Expect ($d.Decision -ceq 'NOT_REQUIRED' -and @($d.Parts).Count -eq 0 -and @($d.Targets).Count -eq 0) "all healthy: $(& $show $d)"

    # (b) The healthy fixture: only missing readback and undefined neutral values remain. No reset solely because verification is
    #     unavailable (Q12) or a neutral value is undefined (P-a); every such part is listed, not eligible, with its reason.
    $st = & $both (& $healthy226); $p = & $predsOf $st
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st
    $ru = @(@($d.Parts) | Where-Object { $_.cause -ceq 'READBACK_UNAVAILABLE' }); $nu = @(@($d.Parts) | Where-Object { $_.cause -ceq 'NEUTRAL_UNDEFINED' })
    Expect ($d.Decision -ceq 'NOT_REQUIRED' -and @($d.Targets).Count -eq 0) "only unverified predicates: $(& $show $d), expected NOT_REQUIRED without a target"
    Expect ($ru.Count -gt 0 -and @($ru | Where-Object { $_.eligible -ne $false -or -not $_.reason }).Count -eq 0) "readback-unavailable parts: $(ConvertTo-Json $ru -Compress -Depth 4)"
    Expect ($nu.Count -gt 0 -and @($nu | Where-Object { $_.eligible -ne $false -or [string]$_.reason -notmatch 'P-a' }).Count -eq 0) "neutral-undefined parts: $(ConvertTo-Json $nu -Compress -Depth 4)"
    Expect ($d.Reason -match 'not verified') "reason of the unverified-only decision: '$($d.Reason)'"
    $b4 = @($p | Where-Object { $_.id -ceq 'B4-TAS' -and $_.adapter.luid -ceq $L226 })[0]
    Expect ($b4 -and $b4.Contains('deviations') -and @($b4.deviations).Count -eq 0) "B4 of the healthy I226 carries an empty deviations list: $(ConvertTo-Json $b4 -Compress -Depth 4)"

    # (c) A confirmed deviation (TAS left in TSN mode): REQUIRED, the I226 is the target, the deviation part is eligible.
    $st = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2)); $p = & $predsOf $st
    $b4 = @($p | Where-Object { $_.id -ceq 'B4-TAS' -and $_.adapter.luid -ceq $L226 })[0]
    Expect ($b4.state -ceq 'UNHEALTHY' -and @($b4.deviations) -ccontains 'TAS hardware mode TSN') "B4 deviations as parts: $(ConvertTo-Json $b4 -Compress -Depth 4)"
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st
    $pt = @(& $partOf $d 'B4-TAS' $L226)
    Expect ($d.Decision -ceq 'REQUIRED' -and (@($d.Targets) -join ',') -ceq $L226) "TSN left on: $(& $show $d), expected REQUIRED for $L226 only"
    Expect ($pt.Count -eq 1 -and $pt[0].eligible -eq $true -and $pt[0].deviation -ceq 'TAS hardware mode TSN' -and $pt[0].state -ceq 'UNHEALTHY' -and $pt[0].reason) "B4 part: $(ConvertTo-Json $pt -Compress -Depth 4)"

    # (d) P-c: the same part came back after a settled, independently observed reset of this adapter in this session: not eligible,
    #     with the evidence; the predicate itself stays UNHEALTHY (the decision never changes a predicate).
    $sup = @{ "B4-TAS@$L226|TAS hardware mode TSN" = "reset of $L226 at boundary 3, settled and re-observed, showed it again" }
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st -Suppressed $sup
    $pt = @(& $partOf $d 'B4-TAS' $L226)
    Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and @($d.Targets).Count -eq 0) "P-c suppressed part: $(& $show $d), expected NOT_POSSIBLE"
    Expect ($pt.Count -eq 1 -and $pt[0].eligible -eq $false -and [string]$pt[0].reason -match 'P-c' -and [string]$pt[0].reason -match 'boundary 3') "P-c part: $(ConvertTo-Json $pt -Compress -Depth 4)"
    Expect ($b4.state -ceq 'UNHEALTHY') "the decision changed the predicate: $($b4.state)"
    # (e) P-c: another value of that part is materially different state: eligible again.
    $sup2 = @{ "B4-TAS@$L226|TAS hardware mode OFF" = 'other value' }
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st -Suppressed $sup2
    Expect ($d.Decision -ceq 'REQUIRED') "P-c with another recorded value: $(& $show $d), expected REQUIRED"
    # (f) P-c suppresses one part only: another deviation of the same adapter stays eligible.
    $st2 = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tsauxc 0x4 -Tas (New-FxTas -Mode 2)); $p2 = & $predsOf $st2
    $d = Get-AvbRecoveryDecision -Predicates $p2 -State $st2 -Suppressed $sup
    $b3 = @(& $partOf $d 'B3-PTP-OUTPUTS' $L226)
    Expect ($d.Decision -ceq 'REQUIRED' -and $b3.Count -ge 1 -and @($b3 | Where-Object { $_.deviation -ceq 'TSAUXC EN_CLK0 set' -and $_.eligible -eq $true }).Count -eq 1) "P-c with a second deviation: $(& $show $d)"

    # (g) An observation failure without evidence of a recoverable condition (P-b): no reset, the predicates stay NOT_VERIFIED.
    $st = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Ok $false); $p = & $predsOf $st
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st
    $of = @(@($d.Parts) | Where-Object { $_.cause -ceq 'OBSERVATION_FAILED' })
    Expect ($d.Decision -ceq 'NOT_REQUIRED' -and $of.Count -gt 0 -and @($of | Where-Object { $_.eligible -ne $false -or [string]$_.reason -notmatch 'P-b' }).Count -eq 0) "failed read (Win32 31): $(& $show $d)"
    # (h) The same failure with evidence: the driver reports the hardware not ready (Win32 21) while PnP shows it present and enabled.
    $st = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Ok $false -ErrorText 'GET_CLOCK_CONFIG failed (Win32 21)'); $p = & $predsOf $st
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st
    $of = @(@($d.Parts) | Where-Object { $_.cause -ceq 'OBSERVATION_FAILED' -and $_.adapter -ceq $L226 })
    Expect ($d.Decision -ceq 'REQUIRED' -and (@($d.Targets) -join ',') -ceq $L226 -and $of.Count -gt 0 -and @($of | Where-Object { $_.eligible -ne $true -or [string]$_.reason -notmatch 'not ready' }).Count -eq 0) "not-ready read (Win32 21): $(& $show $d)"
    # ... but not when PnP does not show the adapter enabled: then the evidence of P-b is missing.
    $st = New-FxState @((New-FxPnp $I226 -Admin 'Down'), (New-FxPnp $I210)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Ok $false -ErrorText 'GET_CLOCK_CONFIG failed (Win32 21)'), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)); $p = & $predsOf $st
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st
    $of = @(@($d.Parts) | Where-Object { $_.cause -ceq 'OBSERVATION_FAILED' -and $_.adapter -ceq $L226 })
    Expect ($of.Count -gt 0 -and @($of | Where-Object { $_.eligible -ne $false }).Count -eq 0) "not-ready read on an administratively down adapter, observation-failed parts: $(ConvertTo-Json $of -Compress -Depth 4)"
    Expect ($d.Decision -ceq 'REQUIRED' -and @(& $partOf $d 'B1-ENABLED' $L226 | Where-Object { $_.eligible -eq $true }).Count -eq 1) "the administratively down adapter itself (B1 deviation) stays eligible: $(& $show $d)"

    # (i) P-d: the adapter that carries the management connection is not reset (pending Q3): NOT_POSSIBLE with the reason.
    $st = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2)); $p = & $predsOf $st
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st -Conditions @{ ManagementKeys = @($L226) }
    $pt = @(& $partOf $d 'B4-TAS' $L226)
    Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and $pt.Count -eq 1 -and $pt[0].eligible -eq $false -and [string]$pt[0].reason -match 'management') "management adapter: $(& $show $d)"
    # (j) 7.6: no repair while the test's process tree runs, after the HIL lock was lost, or while an earlier change has not settled.
    foreach ($c in @(@{ TreeEnded = $false }, @{ LockHeld = $false }, @{ Unsettled = "enable of $L226 not settled" })) {
        $d = Get-AvbRecoveryDecision -Predicates $p -State $st -Conditions $c
        $pt = @(& $partOf $d 'B4-TAS' $L226)
        Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and @($d.Targets).Count -eq 0 -and $pt.Count -eq 1 -and $pt[0].eligible -eq $false -and [string]$pt[0].reason -match '7\.6') "7.6 condition $(ConvertTo-Json $c -Compress): $(& $show $d)"
    }
    # (k) A host deviation alone (driver service stopped): restoration needed, no adapter reset applies -> NOT_POSSIBLE.
    $st = & $both (& $healthy226); $p = & $predsOf $st @{ TreeEnded = $true; ServiceRunning = $false }
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st
    $pt = @(& $partOf $d 'B11-TEST-RESOURCES' 'host')
    Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and $pt.Count -ge 1 -and @($pt | Where-Object { $_.eligible -ne $false }).Count -eq 0) "host deviation only: $(& $show $d)"
    # (l) Predicates with required NO (not applicable) never become parts.
    Expect (@(@($d.Parts) | Where-Object { $_.adapter -ceq $L210 -and $_.predicate -ceq 'B4-TAS' }).Count -eq 0) "a not-applicable predicate became a part: $(& $show $d)"

    # Option A (operator 2026-12-31): an adapter disabled at the session start is never enabled or bound by the runner. Its B1 stays
    # UNHEALTHY and none of its parts is eligible; the decision says why. An adapter disabled during the tests stays eligible.
    # A lost filter binding needs its own supported operation: an adapter reset is not assumed to restore it.
    $offStart = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210 -Problem 22 -Admin 'Down')) @((& $healthy226))
    $predsFrom = { param($st, $from) @(Get-AvbBaselinePredicates -State $st -Start $from -Ssot $Ssot -HostState $HostOk) }
    # (n) Disabled at the start and now: B1 UNHEALTHY, not eligible (option A), the decision NOT_POSSIBLE with that reason.
    $p = & $predsFrom $offStart $offStart
    $b1 = @($p | Where-Object { $_.id -ceq 'B1-ENABLED' -and $_.adapter.instance -ceq $I210 })[0]
    Expect ($b1 -and $b1.state -ceq 'UNHEALTHY' -and $b1.startState -ceq 'UNHEALTHY') "B1 of the I210 disabled at the start: $(Show-Pred $b1) startState=$(if ($b1) { $b1.startState })"
    $d = Get-AvbRecoveryDecision -Predicates $p -State $offStart
    $pt = @(@($d.Parts) | Where-Object { $_.adapter -ceq $I210 -and $_.needed })
    Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and @($d.Targets).Count -eq 0) "disabled at the start: $(& $show $d), expected NOT_POSSIBLE without a target"
    Expect ($pt.Count -ge 1 -and @($pt | Where-Object { $_.eligible -ne $false -or [string]$_.reason -notmatch 'option A' }).Count -eq 0) "parts of the adapter disabled at the start: $(ConvertTo-Json $pt -Compress -Depth 4)"
    Expect ($d.Reason -match 'disabled at the session start') "decision reason names the start state: '$($d.Reason)'"
    Expect ($b1.state -ceq 'UNHEALTHY') "the decision changed B1: $($b1.state)"
    # (o) Enabled at the start, disabled during the tests: the B1 part stays eligible (Q12), the adapter is a target.
    $offNow = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210 -Problem 22 -Admin 'Down')) @((& $healthy226))
    $p = & $predsFrom $offNow $start
    $d = Get-AvbRecoveryDecision -Predicates $p -State $offNow
    $pt = @(& $partOf $d 'B1-ENABLED' $I210)
    Expect ($d.Decision -ceq 'REQUIRED' -and @($d.Targets) -ccontains $I210) "disabled during the tests: $(& $show $d), expected REQUIRED with target $I210"
    Expect ($pt.Count -ge 1 -and @($pt | Where-Object { $_.eligible -ne $true }).Count -eq 0) "B1 part of the adapter disabled during the tests: $(ConvertTo-Json $pt -Compress -Depth 4)"
    # (p) A disabled filter binding alone: needed, not eligible for an adapter reset, NOT_POSSIBLE.
    $unb = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210 -Bound 'False')) @((& $healthy226), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))
    $p = & $predsFrom $unb $start
    $d = Get-AvbRecoveryDecision -Predicates $p -State $unb
    $pt = @(& $partOf $d 'B2-FILTER' $L210)
    Expect ($pt.Count -eq 1 -and $pt[0].eligible -eq $false -and $pt[0].needed -eq $true -and [string]$pt[0].reason -match 'binding') "B2 part of a disabled binding: $(ConvertTo-Json $pt -Compress -Depth 4)"
    Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and @($d.Targets).Count -eq 0) "disabled binding only: $(& $show $d), expected NOT_POSSIBLE"
    # (q) Disabled at the start, enabled since and now with a confirmed deviation: still not eligible (option A), never a target.
    $i226Off = New-FxState @((New-FxPnp $I226 -Problem 22 -Admin 'Down'), (New-FxPnp $I210)) @((New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))
    $st = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2))
    $p = & $predsFrom $st $i226Off
    $d = Get-AvbRecoveryDecision -Predicates $p -State $st
    $pt = @(& $partOf $d 'B4-TAS' $L226)
    Expect ($pt.Count -eq 1 -and $pt[0].eligible -eq $false -and [string]$pt[0].reason -match 'option A' -and @($d.Targets) -notcontains $L226) "TSN on an adapter disabled at the start: $(& $show $d)"

    # Pre-push review (operator 2026-12-31). (r) Unbound at the start and still unbound (no driver entry): preserved like a disabled
    #     adapter (option A) - no part eligible, also not through the P-b evidence "the driver does not enumerate it".
    $unbS = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210 -Bound 'False')) @((& $healthy226))
    $p = & $predsFrom $unbS $unbS
    $d = Get-AvbRecoveryDecision -Predicates $p -State $unbS
    $pt = @(@($d.Parts) | Where-Object { $_.adapter -ceq $I210 -and $_.needed })
    Expect (@($d.Targets) -notcontains $I210 -and $pt.Count -ge 1 -and @($pt | Where-Object { $_.eligible -ne $false -or [string]$_.reason -notmatch 'option A' }).Count -eq 0) "unbound at the start: $(& $show $d)"
    # (r2) Unbound at the start and disabled during the run: the B1 deviation that would be eligible for an adapter bound at the
    #      start is not, because the adapter was found unbound (option A covers B2 at the start, not only B1).
    $unbOff = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210 -Bound 'False' -Problem 22 -Admin 'Down')) @((& $healthy226))
    $p = & $predsFrom $unbOff $unbS
    $d = Get-AvbRecoveryDecision -Predicates $p -State $unbOff
    $pt = @(& $partOf $d 'B1-ENABLED' $I210)
    Expect (@($d.Targets) -notcontains $I210 -and $pt.Count -ge 1 -and @($pt | Where-Object { $_.eligible -ne $false -or [string]$_.reason -notmatch 'unbound at the session start' }).Count -eq 0) "unbound at the start, disabled now: $(& $show $d)"
    # (s) Bound at the start, binding disabled now (so no driver entry): a missing binding is no driver-readiness evidence (P-b);
    #     nothing of the I210 is eligible.
    $unbN = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210 -Bound 'False')) @((& $healthy226))
    $p = & $predsFrom $unbN $start
    $d = Get-AvbRecoveryDecision -Predicates $p -State $unbN
    $pt = @(@($d.Parts) | Where-Object { $_.adapter -ceq $I210 })
    Expect (@($d.Targets) -notcontains $I210 -and @($pt | Where-Object { $_.eligible -ne $false }).Count -eq 0 -and $d.Decision -ceq 'NOT_POSSIBLE') "binding disabled during the run: $(& $show $d)"
    Expect ($null -eq (Get-AvbRecoverableEvidence -State $unbN -Adapter ([ordered]@{ luid = ''; instance = $I210 }))) 'a disabled binding counted as evidence of a recoverable driver-readiness condition'
    # (t) Bound and enabled, but the driver does not enumerate the adapter (driver readiness): the B2 part is eligible with that
    #     evidence - distinct from a missing binding.
    $notEn = New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((& $healthy226))
    $p = & $predsFrom $notEn $start
    $d = Get-AvbRecoveryDecision -Predicates $p -State $notEn
    $pt = @(@($d.Parts) | Where-Object { $_.predicate -ceq 'B2-FILTER' -and $_.adapter -ceq $I210 -and $_.deviation -ceq 'not enumerated by the driver' })
    Expect ($pt.Count -eq 1 -and $pt[0].eligible -eq $true -and [string]$pt[0].reason -match 'driver does not' -and @($d.Targets) -ccontains $I210) "bound, enabled, not enumerated: $(& $show $d)"
    # (t2) Bound and enabled at the session start, but not enumerated by the driver already there (PR #606 review r5116041415):
    #      B2 was UNHEALTHY at the start for driver readiness, not for a missing binding. Option A covers only an adapter found
    #      disabled or unbound; this pre-existing recoverable deviation stays eligible (P-c), with the start evidence kept.
    $p = & $predsFrom $notEn $notEn
    $b2 = @($p | Where-Object { $_.id -ceq 'B2-FILTER' -and $_.adapter.instance -ceq $I210 })[0]
    Expect ($b2 -and $b2.startState -ceq 'UNHEALTHY' -and @($b2.startDeviations) -ccontains 'not enumerated by the driver' -and @($b2.startDeviations) -cnotcontains 'IntelAvbFilter binding disabled') "start evidence of B2 not kept: $(Show-Pred $b2) startDeviations=$(if ($b2) { ConvertTo-Json @($b2.startDeviations) -Compress })"
    $d = Get-AvbRecoveryDecision -Predicates $p -State $notEn
    $pt = @(@($d.Parts) | Where-Object { $_.predicate -ceq 'B2-FILTER' -and $_.adapter -ceq $I210 -and $_.deviation -ceq 'not enumerated by the driver' })
    Expect ($pt.Count -eq 1 -and $pt[0].eligible -eq $true -and [string]$pt[0].reason -notmatch 'option A' -and @($d.Targets) -ccontains $I210) "not enumerated already at the start, bound and enabled: $(& $show $d)"
    # (t3) A B2 start state without recorded start deviations (a record from before they were kept): the start binding is
    #      unknown, so the adapter is treated as found unbound (fail-closed, option A): nothing of it is eligible.
    $p = @(& $predsFrom $notEn $notEn | ForEach-Object { if ($_.id -ceq 'B2-FILTER' -and $_.adapter.instance -ceq $I210) { $_.Remove('startDeviations') }; $_ })
    $d = Get-AvbRecoveryDecision -Predicates $p -State $notEn
    $pt = @(@($d.Parts) | Where-Object { $_.adapter -ceq $I210 -and $_.needed })
    Expect (@($d.Targets) -notcontains $I210 -and $pt.Count -ge 1 -and @($pt | Where-Object { $_.eligible -ne $false -or [string]$_.reason -notmatch 'option A' }).Count -eq 0) "B2 start binding unknown: $(& $show $d)"
    # (u) P-d and quiescence: an unresolved management interface or a live competing operation blocks every reset, with the reason.
    $st = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2)); $p = & $predsOf $st
    foreach ($c in @(@{ ManagementUnresolved = 'no adapter for interface index 7' }, @{ LiveOperation = 'pid 4711 from test_x timed out is still running' })) {
        $d = Get-AvbRecoveryDecision -Predicates $p -State $st -Conditions $c
        $k = @($c.Keys)[0]; $txt = [string]$c[$k]
        $pt = @(& $partOf $d 'B4-TAS' $L226)
        Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and $pt.Count -eq 1 -and $pt[0].eligible -eq $false -and [string]$pt[0].reason -match [regex]::Escape($txt)) "${k}: $(& $show $d)"
    }

    # (m) The decision record keeps its parts and targets; a part without a reason or eligibility is a record problem.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("avbiso03_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $st = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2)); $p = & $predsOf $st
        $d = Get-AvbRecoveryDecision -Predicates $p -State $st
        $rep = New-AvbTestReport -Program 'fx' -JournalPath (Join-Path $tmp 'fx.journal.jsonl') -Origin 'baseline'
        Write-AvbRecoveryDecision -Report $rep -Decision $d.Decision -Reason $d.Reason -Parts $d.Parts -Targets $d.Targets
        $obs = @(Get-Content -LiteralPath (Join-Path $tmp 'fx.journal.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
        $r = Get-AvbBaselineRecords -Observations $obs
        Expect (@($r.Problems).Count -eq 0 -and @($r.Decisions).Count -eq 1 -and @($r.Decisions[0].parts).Count -eq @($d.Parts).Count -and (@($r.Decisions[0].targets) -join ',') -ceq $L226) "decision record round trip: problems [$(@($r.Problems) -join '; ')] $(ConvertTo-Json @($r.Decisions) -Compress -Depth 5)"
        $bad = [pscustomobject]@{ kind = 'recovery-decision'; seq = 9; origin = [pscustomobject]@{ type = 'baseline' }; decision = 'REQUIRED'; reason = 'x'; targets = @($L226); parts = @([pscustomobject]@{ predicate = 'B4-TAS'; adapter = $L226; eligible = 'yes'; reason = '' }) }
        $r = Get-AvbBaselineRecords -Observations @($bad)
        Expect (@($r.Problems | Where-Object { $_ -match 'part' }).Count -gt 0) "a part without eligibility and reason was accepted: $(ConvertTo-Json @($r.Decisions) -Compress -Depth 5)"
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

    # (x1)-(x7) Option A needs evidence of the start (PR #606 review r5122977501): an adapter whose administrative state or filter
    #      binding at the session start was not read may have been disabled or unbound there. Nothing of it is eligible; the reason
    #      names what is missing, apart from the deviation. Each start state below is followed by the same current deviation.
    $tsnX = & $both (New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2))
    $offX = New-FxState @((New-FxPnp $I226 -Problem 22 -Admin 'Down'), (New-FxPnp $I210)) @((New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))
    $stX = { param($Pnp226) New-FxState @(@($Pnp226) + @((New-FxPnp $I210)) | Where-Object { $_ }) @((& $healthy226), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
    $failX = [pscustomobject]@{ Ok = $false; Error = 'iso: PnP query failed'; Adapters = @(); ClockOk = $false; ClockError = 'iso'; Clock = @(); InstancesByLuid = @{} }
    $part = New-FxState @((New-FxPnp $I226 -Bound 'Unknown'), (New-FxPnp $I210)) @((New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210))   # not enumerated and the binding not read
    foreach ($xc in @(
        @{ N = 'x1 start observation failed'; S = $failX; Why = 'administrative state' }, @{ N = 'x2 admin state unreadable'; S = (& $stX (New-FxPnp $I226 -Admin 'Unknown')); Why = 'administrative state' },
        @{ N = 'x3 binding unreadable'; S = (& $stX (New-FxPnp $I226 -Bound 'Unknown')); Why = 'filter binding' }, @{ N = 'x4 adapter missing at the start'; S = (& $stX $null); Why = 'administrative state' },
        @{ N = 'x5 no start observation'; S = $null; Why = 'administrative state' }, @{ N = 'x6 not enumerated and binding unreadable'; S = $part; Why = 'filter binding' })) {
        foreach ($cur in @(@{ St = $tsnX; Id = 'B4-TAS' }, @{ St = $offX; Id = 'B1-ENABLED' })) {
            $p = @(Get-AvbBaselinePredicates -State $cur.St -Start $xc.S -Ssot $Ssot -HostState $HostOk); $d = Get-AvbRecoveryDecision -Predicates $p -State $cur.St
            $pt = @(@($d.Parts) | Where-Object { $_.predicate -ceq $cur.Id -and $_.adapter -in $L226, $I226 })
            Expect ($d.Decision -ceq 'NOT_POSSIBLE' -and @($d.Targets).Count -eq 0 -and $pt.Count -ge 1 -and @($pt | Where-Object { $_.eligible -ne $false -or [string]$_.reason -notmatch 'option A' -or [string]$_.reason -notmatch "$($xc.Why).*session start.*not observed" -or -not $_.deviation }).Count -eq 0) "($($xc.N), $($cur.Id)) $(& $show $d)"
        }
    }
    # (x7) Control: both read as enabled at the start, also through the session file's JSON: eligible as before.
    foreach ($s7 in @($start, ($start | ConvertTo-Json -Depth 12 | ConvertFrom-Json))) {
        $d = Get-AvbRecoveryDecision -Predicates @(Get-AvbBaselinePredicates -State $offX -Start $s7 -Ssot $Ssot -HostState $HostOk) -State $offX
        Expect ($d.Decision -ceq 'REQUIRED' -and (@($d.Targets) -join ',') -ceq $I226) "(x7) start evidence complete: $(& $show $d)"
    }
}

Invoke-Case 'TC-ISOLATION-03-SEQUENCE' 'restoration sequence: posttest, decision, one bounded attempt per target and an independent baseline-final; unsettled, persisting and failed resets recorded, never retried' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("avbiso04_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $tsn = { New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2)), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
        $ok = { New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((& $healthy226), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
        $fail31 = { New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Ok $false), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
        $classify = { param($st) @(Get-AvbBaselinePredicates -State $st -Start $start -Ssot $Ssot -HostState $HostOk) }
        # One boundary: Observe hands out the given states in order (an exhausted queue is a test error); Reset returns $res or throws.
        $run = { param([string]$Name, [object[]]$States, $Res, [hashtable]$Session, [hashtable]$Cond = @{})
            $q = [System.Collections.Generic.Queue[object]]::new(); foreach ($s in $States) { $q.Enqueue($s) }
            $calls = [System.Collections.Generic.List[string]]::new()
            $obs = { if ($q.Count -eq 0) { throw 'fixture: observation queue exhausted' }; $calls.Add('observe'); return $q.Dequeue() }.GetNewClosure()
            $rst = { param([string]$Key, $Adapter) $calls.Add("reset $Key"); if ($Res -is [string]) { throw $Res }; return $Res }.GetNewClosure()
            $jp = Join-Path $tmp "$Name.journal.jsonl"
            $rep = New-AvbTestReport -Program $Name -JournalPath $jp -Origin 'baseline'
            $out = Invoke-AvbBaselineRestoration -Report $rep -Observe $obs -Classify $classify -Reset $rst -Session $Session -Conditions $Cond -Boundary $Name -Extra ([ordered]@{ boundary = 'invocation'; startReference = 'fx' })
            $lines = @(Get-Content -LiteralPath $jp | ForEach-Object { $_ | ConvertFrom-Json })
            return [pscustomobject]@{ Out = $out; Calls = @($calls); Kinds = @($lines | ForEach-Object { [string]$_.kind }); Lines = $lines; Rec = (Get-AvbBaselineRecords -Observations $lines); Left = $q.Count } }
        $b4Of = { param($preds) @(@($preds) | Where-Object { $_.id -ceq 'B4-TAS' -and $_.adapter.luid -ceq $L226 }) | Select-Object -First 1 }
        $good = @{ Action = "disable+enable 'fx226'"; Ok = $true; NativeResult = 'disable status=COMPLETED exit=0; enable status=COMPLETED exit=0'; Settled = $true; DurationMs = 4200; Detail = 'ready after 3.1 s' }

        # (1) TSN left on, the reset clears it: posttest, decision REQUIRED, one attempt, baseline-final from a NEW observation.
        $ses = @{}
        $r = & $run 'b1' @((& $tsn), (& $ok)) $good $ses
        Expect ((($r.Kinds) -join ',') -ceq 'posttest,recovery-decision,recovery-attempt,baseline-final') "record order: $($r.Kinds -join ',')"
        Expect ((($r.Calls) -join ',') -ceq "observe,reset $L226,observe" -and $r.Left -eq 0) "calls: $($r.Calls -join ','), left $($r.Left)"
        $fin = $r.Lines | Where-Object { $_.kind -ceq 'baseline-final' } | Select-Object -First 1
        Expect ($fin -and -not $fin.PSObject.Properties['sameObservationAs'] -and $fin.PSObject.Properties['observationMs'] -and $fin.afterAttempt -eq 1) "baseline-final after a reset is its own observation: $(ConvertTo-Json $fin -Compress -Depth 3)"
        Expect ((& $b4Of $fin.predicates).state -ceq 'HEALTHY' -and (& $b4Of ($r.Lines | Where-Object { $_.kind -ceq 'posttest' } | Select-Object -First 1).predicates).state -ceq 'UNHEALTHY') 'posttest keeps the unhealthy B4, baseline-final shows the healthy one'
        $at = @($r.Rec.Attempts); Expect ($at.Count -eq 1 -and $at[0].ok -eq $true -and $at[0].settled -eq $true -and $at[0].durationMs -eq 4200 -and @($r.Rec.Problems).Count -eq 0) "attempt record: $(ConvertTo-Json $at -Compress) problems [$(@($r.Rec.Problems) -join '; ')]"
        Expect ($ses.Count -eq 0 -or -not $ses['Suppressed'] -or $ses['Suppressed'].Count -eq 0) "a cleared deviation was suppressed: $(ConvertTo-Json $ses -Compress -Depth 4)"

        # (1b) The reset gets the posttest's observed state (the runner finds the adapter's name in it); the result carries the
        #      observation after the attempt - the next invocation's comparison reference in the runner - or, without an attempt,
        #      the posttest's.
        $sA = & $tsn; $sB = & $ok; $seen = [System.Collections.Generic.List[object]]::new()
        $qq = [System.Collections.Generic.Queue[object]]::new(); $qq.Enqueue($sA); $qq.Enqueue($sB)
        $o1 = { $qq.Dequeue() }.GetNewClosure()
        $r1 = { param([string]$Key, $Adapter, $State) $seen.Add($State); return $good }.GetNewClosure()
        $rep = New-AvbTestReport -Program 'b1b' -JournalPath (Join-Path $tmp 'b1b.journal.jsonl') -Origin 'baseline'
        $out = Invoke-AvbBaselineRestoration -Report $rep -Observe $o1 -Classify $classify -Reset $r1 -Session @{} -Boundary 'b1b'
        Expect ($seen.Count -eq 1 -and [object]::ReferenceEquals($seen[0], $sA)) "the reset did not get the posttest state: $($seen.Count) call(s)"
        Expect ($out.PSObject.Properties['FinalState'] -and [object]::ReferenceEquals($out.FinalState, $sB)) 'the result does not carry the observation after the attempt as FinalState'
        $qq.Enqueue($sB)
        $rep = New-AvbTestReport -Program 'b1c' -JournalPath (Join-Path $tmp 'b1c.journal.jsonl') -Origin 'baseline'
        $out = Invoke-AvbBaselineRestoration -Report $rep -Observe $o1 -Classify $classify -Reset $r1 -Session @{} -Boundary 'b1c'
        Expect ($out.PSObject.Properties['FinalState'] -and [object]::ReferenceEquals($out.FinalState, $sB) -and @($out.Attempts).Count -eq 0) 'without an attempt FinalState is not the posttest state'

        # (2) P-c: the reset completes and settles, the independent observation shows the same part again -> remembered; at the next
        #     boundary the same part is not eligible (NOT_POSSIBLE, no reset call), and baseline-final still shows it UNHEALTHY.
        $ses = @{}
        $r = & $run 'b2' @((& $tsn), (& $tsn)) $good $ses
        Expect ($ses['Suppressed'] -and $ses['Suppressed'].ContainsKey("B4-TAS@$L226|TAS hardware mode TSN") -and [string]$ses['Suppressed']["B4-TAS@$L226|TAS hardware mode TSN"] -match 'b2') "P-c memory after a persisting deviation: $(ConvertTo-Json $ses -Compress -Depth 4)"
        $r = & $run 'b3' @((& $tsn)) $good $ses
        $dc = @($r.Rec.Decisions)
        Expect ($dc.Count -eq 1 -and $dc[0].decision -ceq 'NOT_POSSIBLE' -and @($r.Calls | Where-Object { $_ -like 'reset*' }).Count -eq 0) "next boundary with the same part: $(ConvertTo-Json $dc -Compress -Depth 5) calls $($r.Calls -join ',')"
        $fin = $r.Lines | Where-Object { $_.kind -ceq 'baseline-final' } | Select-Object -First 1
        Expect ($fin -and $fin.sameObservationAs -ceq 'posttest' -and (& $b4Of $fin.predicates).state -ceq 'UNHEALTHY') "the suppressed deviation stays UNHEALTHY in baseline-final: $(ConvertTo-Json $fin -Compress -Depth 2)"
        # ... and when the part is gone at a later posttest, the memory of it ends (materially different state).
        $r = & $run 'b4' @((& $ok)) $good $ses
        Expect (-not $ses['Suppressed'].ContainsKey("B4-TAS@$L226|TAS hardware mode TSN")) "P-c memory kept after the part disappeared: $(ConvertTo-Json $ses -Compress -Depth 4)"

        # (3) E6: a reset that does not settle is recorded (settled false), followed by a new observation, never retried; the session
        #     then blocks further attempts (7.6) and P-c learns nothing from it.
        $ses = @{}
        $uns = @{ Action = "disable+enable 'fx226'"; Ok = $false; NativeResult = 'disable status=TIMEOUT exit= helper=terminated'; Settled = $false; DurationMs = 60000; Detail = 'disable timed out' }
        $r = & $run 'b5' @((& $tsn), (& $tsn)) $uns $ses
        $at = @($r.Rec.Attempts)
        Expect ($at.Count -eq 1 -and $at[0].settled -eq $false -and (($r.Kinds) -join ',') -ceq 'posttest,recovery-decision,recovery-attempt,baseline-final' -and @($r.Calls | Where-Object { $_ -like 'reset*' }).Count -eq 1) "unsettled reset: kinds $($r.Kinds -join ','), calls $($r.Calls -join ',')"
        Expect ($ses['Unsettled'] -and -not ($ses['Suppressed'] -and $ses['Suppressed'].Count)) "session after an unsettled reset: $(ConvertTo-Json $ses -Compress -Depth 4)"
        $r = & $run 'b6' @((& $tsn)) $good $ses
        $dc = @($r.Rec.Decisions)
        Expect ($dc.Count -eq 1 -and $dc[0].decision -ceq 'NOT_POSSIBLE' -and [string]$dc[0].reason -match '7\.6' -and @($r.Calls | Where-Object { $_ -like 'reset*' }).Count -eq 0) "boundary after an unsettled reset: $(ConvertTo-Json $dc -Compress -Depth 5)"

        # (4) A reset that throws: recorded as a failed, unsettled attempt with the exception; baseline-final still observed.
        $ses = @{}
        $r = & $run 'b7' @((& $tsn), (& $tsn)) 'helper could not start' $ses
        $at = @($r.Rec.Attempts)
        Expect ($at.Count -eq 1 -and $at[0].ok -eq $false -and $at[0].settled -eq $false -and [string]$at[0].nativeResult -match 'helper could not start' -and ($r.Kinds -contains 'baseline-final')) "throwing reset: $(ConvertTo-Json $at -Compress) kinds $($r.Kinds -join ',')"

        # (5) P-b: a failed observation is repeated once; both are posttest records; the decision is taken on the repeat.
        $ses = @{}
        $r = & $run 'b8' @((& $fail31), (& $ok)) $good $ses
        $pts = @($r.Lines | Where-Object { $_.kind -ceq 'posttest' })
        Expect ($pts.Count -eq 2 -and $pts[1].repeatOf -eq $pts[0].seq -and @($r.Calls | Where-Object { $_ -like 'reset*' }).Count -eq 0 -and $r.Left -eq 0) "P-b repeat: posttest $($pts.Count), calls $($r.Calls -join ',')"
        $rp = @($r.Rec.Posttest)
        Expect ($rp.Count -eq 2 -and -not $rp[0].PSObject.Properties['repeatOf'] -and $rp[1].PSObject.Properties['repeatOf'] -and $rp[1].repeatOf -eq $rp[0].seq -and [string]$rp[1].reason -match 'P-b') "the report projection keeps the repeat: $(ConvertTo-Json $rp -Compress -Depth 2)"
        $dc = @($r.Rec.Decisions); Expect ($dc.Count -eq 1 -and $dc[0].decision -ceq 'NOT_REQUIRED') "decision after a successful repeat: $(ConvertTo-Json $dc -Compress -Depth 3)"
        $fin = $r.Lines | Where-Object { $_.kind -ceq 'baseline-final' } | Select-Object -First 1
        Expect ($fin -and $fin.sameObservationAs -ceq 'posttest' -and $fin.observedSeq -eq $pts[1].seq) "baseline-final names the repeated observation: $(ConvertTo-Json $fin -Compress -Depth 2)"

        # (6) Nothing to restore: no reset call, one observation, baseline-final is the posttest observation (as in step 3).
        $r = & $run 'b9' @((& $ok)) $good @{}
        Expect ((($r.Calls) -join ',') -ceq 'observe' -and (($r.Kinds) -join ',') -ceq 'posttest,recovery-decision,baseline-final') "nothing to restore: calls $($r.Calls -join ','), kinds $($r.Kinds -join ',')"

        # (7) The attempt record cannot be written; the journal is writable again for the final observation (PR #606 review
        #     r5118434359; injected by an exclusive handle on the journal file, closed by the next observation). The observation
        #     after the reset is still taken and written (E2), marked incomplete, and the projection names the missing attempt
        #     record: the journal never reads as a completed restoration - also without the marker.
        $jp7 = Join-Path $tmp 'b10.journal.jsonl'; $h7 = @{ H = $null }
        $q7 = [System.Collections.Generic.Queue[object]]::new(); $q7.Enqueue((& $tsn)); $q7.Enqueue((& $ok))
        $o7 = { if ($h7.H) { $h7.H.Dispose(); $h7.H = $null }; $q7.Dequeue() }.GetNewClosure()
        $r7 = { param([string]$Key, $Adapter, $State) $h7.H = [IO.File]::Open($jp7, 'Open', 'ReadWrite', 'None'); return $good }.GetNewClosure()
        $rep = New-AvbTestReport -Program 'b10' -JournalPath $jp7 -Origin 'baseline'
        try { $out7 = Invoke-AvbBaselineRestoration -Report $rep -Observe $o7 -Classify $classify -Reset $r7 -Session @{} -Boundary 'b10' -Extra ([ordered]@{ boundary = 'invocation'; startReference = 'fx' }) 6>$null }
        finally { if ($h7.H) { $h7.H.Dispose() } }
        $l7 = @(Get-Content -LiteralPath $jp7 | ForEach-Object { $_ | ConvertFrom-Json })
        $f7 = $l7 | Where-Object { $_.kind -ceq 'baseline-final' } | Select-Object -First 1
        Expect (((@($l7) | ForEach-Object { [string]$_.kind }) -join ',') -ceq 'posttest,recovery-decision,baseline-final' -and $f7 -and $f7.afterAttempt -eq 1 -and -not $f7.PSObject.Properties['sameObservationAs'] -and
                $f7.PSObject.Properties['incomplete'] -and [string]$f7.incomplete -match 'not written') "attempt record lost, final observed and marked: $(ConvertTo-Json @($l7) -Compress -Depth 2)"
        $pr7 = @((Get-AvbBaselineRecords -Observations $l7).Problems)
        Expect (@($pr7 | Where-Object { $_ -match 'incomplete' }).Count -ge 1) "projection of the incomplete boundary: problems [$($pr7 -join '; ')]"
        $l7b = @($l7 | ForEach-Object { if ($_.kind -ceq 'baseline-final' -and $_.PSObject.Properties['incomplete']) { $_.PSObject.Properties.Remove('incomplete') }; $_ })
        $pr7b = @((Get-AvbBaselineRecords -Observations $l7b).Problems)
        Expect (@($pr7b | Where-Object { $_ -match 'attempt record' }).Count -ge 1) "projection without the marker: problems [$($pr7b -join '; ')]"

        # (8) The observation at the boundary did not return within its bound (PR #606 review r5116041431; the runner's observer
        #     returns a state with Stalled): recorded as such, no reset, and no further reset in the session - a device query of
        #     this process may still run (7.6). Its adapter predicates are the start's, NOT_VERIFIED (OBSERVATION_FAILED); no P-b
        #     repeat is started beside the outstanding observation (operator 2027-01-02: no competing retry).
        $stl = { @{ Ok = $false; Error = 'stalled'; Adapters = @(); ClockOk = $false; ClockError = 'stalled'; Clock = @(); Stalled = 'the observation did not return within 60000 ms' } }
        $ses8 = @{}
        $r = & $run 'b11' @((& $stl), (& $stl)) $good $ses8
        $pt8 = @($r.Lines | Where-Object { $_.kind -ceq 'posttest' })
        Expect ($r.Calls -notcontains "reset $L226" -and $pt8.Count -ge 1 -and @($pt8 | Where-Object { $_.PSObject.Properties['stalled'] -and [string]$_.stalled -match 'did not return' }).Count -eq $pt8.Count -and
                [string]$ses8['Unsettled'] -match 'did not return' -and $r.Out.Decision.Decision -cne 'REQUIRED') "stalled observation: calls $($r.Calls -join ','), decision $($r.Out.Decision.Decision), session '$($ses8['Unsettled'])', posttest $(ConvertTo-Json @($pt8 | ForEach-Object { $_.PSObject.Properties['stalled'] }) -Compress -Depth 2)"
        $ad8 = @(@($pt8[0].predicates) | Where-Object { $_.scope -ceq 'adapter' })
        Expect ($pt8.Count -eq 1 -and $r.Left -eq 1 -and $ad8.Count -ge 2 -and @($ad8 | Where-Object { $_.state -cne 'NOT_VERIFIED' }).Count -eq 0 -and
                @($ad8 | Where-Object { $_.required -cne 'NO' -and ($_.cause -cne 'OBSERVATION_FAILED' -or $_.observed -notmatch 'did not return') }).Count -eq 0) `
               "stalled observation: $($pt8.Count) posttest(s), $($r.Left) observation(s) left (no repeat beside the outstanding one); adapter predicates $($ad8.Count): $(($ad8 | ForEach-Object { Show-Pred $_ }) -join ' | ')"
        # ... and the final observation after a reset: recorded, the session stops further resets.
        $ses8 = @{}
        $r = & $run 'b12' @((& $tsn), (& $stl)) $good $ses8
        $f8 = $r.Lines | Where-Object { $_.kind -ceq 'baseline-final' } | Select-Object -First 1
        Expect ($r.Calls -contains "reset $L226" -and $f8 -and $f8.PSObject.Properties['stalled'] -and [string]$ses8['Unsettled'] -match 'did not return') "stalled final observation: final $(ConvertTo-Json $f8 -Compress -Depth 2) session '$($ses8['Unsettled'])'"
        # (9) a completed observation that failed (not stalled): its adapter predicates are NOT_VERIFIED (OBSERVATION_FAILED), so
        #     P-b repeats it once (the approved repeat for completed but failed observations); the repeated observation decides.
        $unobs = { @{ Ok = $false; Error = 'Get-PnpDevice failed: iso04'; Adapters = @(); ClockOk = $false; ClockError = 'x'; Clock = @() } }
        $r = & $run 'b13' @((& $unobs), (& $ok)) $good @{}
        $pt9 = @($r.Lines | Where-Object { $_.kind -ceq 'posttest' })
        $ad9 = @(if ($pt9.Count) { @($pt9[0].predicates) | Where-Object { $_.scope -ceq 'adapter' -and $_.cause -ceq 'OBSERVATION_FAILED' -and $_.observed -match 'iso04' } })
        Expect ($pt9.Count -eq 2 -and $r.Left -eq 0 -and $r.Calls -notcontains "reset $L226" -and $r.Out.Decision.Decision -ceq 'NOT_REQUIRED' -and $ad9.Count -ge 2) `
               "failed observation repeated: $($pt9.Count) posttest(s), $($r.Left) left, decision $($r.Out.Decision.Decision), first posttest's failed adapter predicates $($ad9.Count)"
        # (10) no observation of this session names an adapter (the start was not observable either): the uncertainty is in the
        #      posttest record (adaptersUnknown), not hidden behind an empty adapter list.
        $jp10 = Join-Path $tmp 'b14.journal.jsonl'; $rep10 = New-AvbTestReport -Program 'b14' -JournalPath $jp10 -Origin 'baseline'; $u0 = & $unobs
        $null = Invoke-AvbBaselineRestoration -Report $rep10 -Observe { & $unobs } -Classify { param($st) @(Get-AvbBaselinePredicates -State $st -Start $u0 -Ssot $Ssot -HostState $HostOk) } `
                    -Reset { throw 'iso04: no reset expected' } -Session @{} -Boundary 'b14'
        $pt10 = @(Get-Content -LiteralPath $jp10 | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.kind -ceq 'posttest' })
        $au = if ($pt10.Count -and $pt10[0].PSObject.Properties['adaptersUnknown']) { [string]$pt10[0].adaptersUnknown } else { '' }
        Expect ($au -match 'unknown' -and $au -match 'iso04') "no adapter known: adaptersUnknown '$au'"
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Case 'TC-ISOLATION-04-OUTCOMES' 'restoration records change no outcome, case verdict, count, exit code or JUnit of the test they follow (E5)' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("avbiso05_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $oldJ = $env:AVB_TEST_JOURNAL
    try {
        $ja = Join-Path $tmp 'plain.journal.jsonl'; $jb = Join-Path $tmp 'restored.journal.jsonl'
        $ad = New-AvbReportAdapter -Index 0 -VendorId 0x8086 -DeviceId 0x125B -Capabilities 0x1C3 -NetLuid ([uint64]$L226)
        $tr = New-AvbTestReport -Program 'fx_iso05' -JournalPath $ja -Origin 'test'
        Write-AvbReportInit $tr -Outcome SUCCESS
        # The fixture's verdict lines go to the information stream (6>$null): the runner that starts this test reads its
        # console, and a fixture line such as '[FAIL] TC-FX05-002' would be counted as a case of this test (CI 53125071000).
        Start-AvbReportCase $tr -Tc 'TC-FX05-001' -Adapter $ad; Write-AvbReportAssert $tr -Ok $true -What 'a' -Expected 1 -Actual 1; Complete-AvbReportCase $tr -Verdict PASS -NtStatus 0 -Win32Error 0 6>$null
        Start-AvbReportCase $tr -Tc 'TC-FX05-002' -Adapter $ad; Write-AvbReportAssert $tr -Ok $false -What 'b' -Expected 1 -Actual 2; Complete-AvbReportCase $tr -Verdict FAIL -NtStatus 0 -Reason 'mismatch' 6>$null
        Write-AvbReportCleanup $tr -Outcome FAILED -Required YES -Detail 'TAS left on'
        $exit = Complete-AvbTestReport $tr
        $er = New-AvbTestReport -Program 'fx_iso05' -JournalPath $ja -Origin 'executor'
        Write-AvbObservation -Report $er -Kind 'process' -Fields ([ordered]@{ state = 'EXITED'; exitCode = $exit; treeEnded = $null; budgetExceeded = $false; durationSeconds = 1.5 })
        Copy-Item -LiteralPath $ja -Destination $jb
        # The full boundary on the copy: TSN left on, REQUIRED, a reset that does not settle, an independent final observation.
        $q = [System.Collections.Generic.Queue[object]]::new()
        foreach ($m in 2, 2) { $q.Enqueue((New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode $m)), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)))) }
        $bl = New-AvbTestReport -Program 'fx_iso05' -JournalPath $jb -Origin 'baseline'
        $res = Invoke-AvbBaselineRestoration -Report $bl -Observe { $q.Dequeue() }.GetNewClosure() -Classify { param($st) @(Get-AvbBaselinePredicates -State $st -Start $start -Ssot $Ssot -HostState $HostOk) } `
                   -Reset { param($k, $a) @{ Action = 'disable+enable fx'; Ok = $false; NativeResult = 'enable status=TIMEOUT'; Settled = $false; DurationMs = 61000 } } -Session @{} -Boundary 'iso05'
        Expect ($res.Decision.Decision -ceq 'REQUIRED' -and @($res.Attempts).Count -eq 1) "the copy did not get a restoration attempt: $($res.Decision.Decision) attempts $(@($res.Attempts).Count)"
        $ra = Get-AvbInvocationReport -Entry 'fx_iso05' -JournalPath $ja -ProcessId $PID -RunnerProcessId $PID
        $rb = Get-AvbInvocationReport -Entry 'fx_iso05' -JournalPath $jb -ProcessId $PID -RunnerProcessId $PID
        Expect (@($rb.Baseline.Attempts).Count -eq 1 -and @($rb.Baseline.Final).Count -eq 1 -and @($rb.Baseline.Problems).Count -eq 0) "baseline records of the restored journal: $(ConvertTo-Json $rb.Baseline -Compress -Depth 3)"
        $sig = { param($r) "outcome=$($r.Outcome) evidence=$($r.EvidenceComplete) problems=[$(@($r.Problems) -join '; ')] cases=$((@($r.Cases | ForEach-Object { "$($_.tc):$($_.verdict)" })) -join ',') cleanup=$((@($r.Cleanup | ForEach-Object { $_.outcome })) -join ',') exit=$($r.Process.exitCode)" }
        Expect ((& $sig $ra) -ceq (& $sig $rb)) "invocation results differ:`n             plain    $(& $sig $ra)`n             restored $(& $sig $rb)"
        $ca = Get-AvbReportCounts -Invocations @($ra); $cb = Get-AvbReportCounts -Invocations @($rb)
        Expect ((ConvertTo-Json $ca -Compress) -ceq (ConvertTo-Json $cb -Compress)) "counts differ: $(ConvertTo-Json $ca -Compress) / $(ConvertTo-Json $cb -Compress)"
        $xa = ConvertTo-AvbJUnitXml -Invocations @($ra) -Suite 'fx' -EvidenceClass 'OFFLINE'; $xb = ConvertTo-AvbJUnitXml -Invocations @($rb) -Suite 'fx' -EvidenceClass 'OFFLINE'
        $xb = $xb.Replace($jb, $ja).Replace('restored.journal.jsonl', 'plain.journal.jsonl')
        Expect ($xa -ceq $xb) "JUnit differs:`n$xa`n---`n$xb"
        Expect ($exit -eq 1 -and $ra.Outcome -cne 'PASSED') "fixture sanity: exit $exit, outcome $($ra.Outcome) (one FAIL case expected)"
    } finally { $env:AVB_TEST_JOURNAL = $oldJ; Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Case 'TC-ISOLATION-03-RESET' 'reset sequence: identity, lock and name checked before sending; disable and enable recorded apart, the enable always sent; one settle bound; every failure path recorded' {
    $inst = $I210; $name = 'fx210'
    $pnpUp = [pscustomobject]@{ InstanceId = $inst; PnpStatus = 'OK'; Problem = 0; AdminStatus = 'Up'; MediaStatus = 'Up'; FilterBound = 'True'; Name = $name }
    $pnpDn = [pscustomobject]@{ InstanceId = $inst; PnpStatus = 'Error'; Problem = 22; AdminStatus = 'Down'; MediaStatus = 'Disconnected'; FilterBound = 'True'; Name = $name }
    $clk = [pscustomobject]@{ Luid = $L210; InstanceId = $inst; Ok = $true; Error = '' }
    $stUp = [pscustomobject]@{ Ok = $true; Adapters = @($pnpUp); Clock = @($clk) }
    $stDn = [pscustomobject]@{ Ok = $true; Adapters = @($pnpDn); Clock = @() }
    $stNoClk = [pscustomobject]@{ Ok = $true; Adapters = @($pnpUp); Clock = @() }
    $ad = [ordered]@{ luid = $L210; instance = $inst }
    $ok = @{ Ok = $true; Settled = $true; Detail = 'COMPLETED exit=0'; ElapsedMs = 900 }
    $run = { param($Dis, $En, [object[]]$Obs, $Ident = $inst, [bool]$Lock = $true, $State = $stUp, [int]$Settle = 2, $Mgmt = @{ Keys = @(); Unresolved = '' }, [int]$ObsDelayMs = 0, $Ad = $ad)
        $calls = [System.Collections.Generic.List[string]]::new(); $q = [System.Collections.Generic.Queue[object]]::new(); foreach ($o in $Obs) { $q.Enqueue($o) }
        $adm = { param([string]$N, [bool]$E) $calls.Add("$(if ($E) { 'enable' } else { 'disable' }) $N"); $x = if ($E) { $En } else { $Dis }; if ($x -is [string]) { throw $x }; $x }.GetNewClosure()
        $obsSb = { $calls.Add('observe'); if ($ObsDelayMs -gt 0) { Start-Sleep -Milliseconds $ObsDelayMs }; if ($q.Count -gt 1) { $q.Dequeue() } else { $q.Peek() } }.GetNewClosure()
        $idf = { param([string]$N) $calls.Add("identity $N"); $Ident }.GetNewClosure()
        $lk = { @{ Ok = $Lock; Why = $(if ($Lock) { '' } else { 'owner changed' }) } }.GetNewClosure()
        $mg = { $calls.Add('management'); if ($Mgmt -is [string]) { throw $Mgmt }; $Mgmt }.GetNewClosure()
        $r = Invoke-AvbAdapterResetSequence -Key $L210 -Adapter $Ad -State $State -Start $stUp -IdentityOf $idf -LockHeld $lk -Management $mg -AdminChange $adm -Observe $obsSb -SettleSeconds $Settle -Sleep { }
        [pscustomobject]@{ R = $r; Calls = @($calls) } }
    $stepOf = { param($r, [string]$S) @(@($r.Steps) | Where-Object { $_.step -ceq $S }) | Select-Object -First 1 }
    # (a) disable and enable complete, the adapter is back at the second observation: ok, settled, three steps.
    $x = & $run $ok $ok @($stDn, $stUp)
    Expect ($x.R.Ok -eq $true -and $x.R.Settled -eq $true -and ((@($x.R.Steps) | ForEach-Object { $_.step }) -join ',') -ceq 'identity,management,disable,enable,settle') "happy path: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    Expect ((($x.Calls | Where-Object { $_ -match '^(disable|enable)' }) -join ',') -ceq "disable $name,enable $name") "calls: $($x.Calls -join ',')"
    # (b) the disable fails: the enable is still sent; not ok; both steps recorded with their own result.
    $x = & $run @{ Ok = $false; Settled = $true; Detail = 'FAILED exit=2 err=access denied'; ElapsedMs = 300 } $ok @($stUp)
    Expect ($x.R.Ok -eq $false -and @($x.Calls | Where-Object { $_ -like 'enable*' }).Count -eq 1 -and (& $stepOf $x.R 'disable').ok -eq $false -and (& $stepOf $x.R 'enable').ok -eq $true -and [string](& $stepOf $x.R 'disable').detail -match 'access denied') "failed disable: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (c) the enable fails and the adapter stays down: not ok, not settled, the settle step names why.
    $x = & $run $ok @{ Ok = $false; Settled = $true; Detail = 'FAILED exit=2'; ElapsedMs = 300 } @($stDn) -Settle 0
    Expect ($x.R.Ok -eq $false -and $x.R.Settled -eq $false -and (& $stepOf $x.R 'enable').ok -eq $false -and (& $stepOf $x.R 'settle').ok -eq $false -and [string](& $stepOf $x.R 'settle').detail -match 'problem 22') "failed enable: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (d) the disable times out (its work may still run): the enable is sent, the reset is never settled even if the adapter is back.
    $x = & $run @{ Ok = $false; Settled = $false; Detail = 'TIMEOUT'; ElapsedMs = 60000 } $ok @($stUp)
    Expect ($x.R.Settled -eq $false -and @($x.Calls | Where-Object { $_ -like 'enable*' }).Count -eq 1 -and (& $stepOf $x.R 'disable').settled -eq $false) "timed-out disable: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (e) the disable throws: recorded as failed and unsettled, the enable is still sent.
    $x = & $run 'helper could not start' $ok @($stUp)
    Expect ($x.R.Ok -eq $false -and $x.R.Settled -eq $false -and @($x.Calls | Where-Object { $_ -like 'enable*' }).Count -eq 1 -and [string](& $stepOf $x.R 'disable').detail -match 'could not start') "throwing disable: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (f) the name now belongs to another device: nothing is sent; not ok, settled (no work requested).
    $x = & $run $ok $ok @($stUp) -Ident 'PCI\VEN_8086&DEV_15BB\OTHER'
    Expect ($x.R.Ok -eq $false -and $x.R.Settled -eq $true -and @($x.Calls | Where-Object { $_ -match '^(disable|enable)' }).Count -eq 0 -and (& $stepOf $x.R 'identity').ok -eq $false) "identity mismatch: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    # (g) the lock is no longer held: nothing is sent.
    $x = & $run $ok $ok @($stUp) -Lock $false
    Expect ($x.R.Ok -eq $false -and $x.R.Settled -eq $true -and @($x.Calls | Where-Object { $_ -match '^(disable|enable)' }).Count -eq 0 -and [string]$x.R.NativeResult -match 'owner changed') "lock lost: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (g2) the lock is checked last, directly before sending (#587 TC-ISOLATION-05): the queries before it can take their whole share,
    #      and a lock lost meanwhile may already be the observer recovery's.
    $seq2 = [System.Collections.Generic.List[string]]::new()
    $null = Invoke-AvbAdapterResetSequence -Key $L210 -Adapter $ad -State $stUp -Start $stUp -IdentityOf { $seq2.Add('identity'); $inst }.GetNewClosure() -LockHeld { $seq2.Add('lock'); @{ Ok = $true; Why = '' } }.GetNewClosure() `
                -Management { $seq2.Add('management'); @{ Keys = @(); Unresolved = '' } }.GetNewClosure() -AdminChange { param($N, $E) $seq2.Add("$E"); $ok }.GetNewClosure() -Observe { $stUp }.GetNewClosure()
    Expect (($seq2 -join ',') -ceq 'identity,management,lock,False,True') "order of the checks: $($seq2 -join ',')"
    # (h) the observation has no adapter of that instance: no name, nothing sent.
    $x = & $run $ok $ok @($stUp) -State ([pscustomobject]@{ Ok = $true; Adapters = @(); Clock = @() })
    Expect ($x.R.Ok -eq $false -and $x.R.Settled -eq $true -and @($x.Calls | Where-Object { $_ -match '^(identity|disable|enable)' }).Count -eq 0) "no name: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (i) back in PnP, but the driver entry of its NET_LUID does not return within the bound: not settled, named.
    $x = & $run $ok $ok @($stNoClk) -Settle 0
    Expect ($x.R.Ok -eq $true -and $x.R.Settled -eq $false -and [string](& $stepOf $x.R 'settle').detail -match 'driver entry') "no driver entry after the reset: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (p) the observation that finds the adapter back returns only after the settle bound (PR #606 review r5116041431): the
    #     adapter was not observed back within the bound, so the reset is not settled and the settle step says so.
    $x = & $run $ok $ok @($stUp) -Settle 1 -ObsDelayMs 1300
    Expect ($x.R.Ok -eq $true -and $x.R.Settled -eq $false -and (& $stepOf $x.R 'settle').ok -eq $false -and [string](& $stepOf $x.R 'settle').detail -match 'after the bound') "observation returned after the settle bound: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (s)-(w) a target without a NET_LUID (an adapter the driver did not enumerate at the posttest; de9412a, PR #606 review
    #     r5116041452): settled only with exactly one readable driver entry whose verified PnP instance is the target's.
    #     The production observer gives each entry the instance its NET_LUID maps to uniquely (Get-AvbHilLiveState).
    $adNo = [ordered]@{ luid = ''; instance = $inst }
    $ent = { param([string]$Luid, [string]$Inst, [bool]$Ok = $true) [pscustomobject]@{ Luid = $Luid; InstanceId = $Inst; Ok = $Ok; Error = $(if ($Ok) { '' } else { 'read failed' }) } }
    $stWith = { param([object[]]$Clock) [pscustomobject]@{ Ok = $true; Adapters = @($pnpUp); Clock = @($Clock) } }
    $notBack = { param($x) $x.R.Ok -eq $true -and $x.R.Settled -eq $false -and (& $stepOf $x.R 'settle').ok -eq $false -and [string](& $stepOf $x.R 'settle').detail -match 'driver entry' }
    # (s) exactly one readable entry of the verified instance: settled.
    $x = & $run $ok $ok @($stDn, (& $stWith @((& $ent '0x0000000000000099' $inst)))) -Ad $adNo
    Expect ($x.R.Ok -eq $true -and $x.R.Settled -eq $true -and (& $stepOf $x.R 'settle').ok -eq $true) "no LUID, one readable entry of the instance: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (t) no driver entry at all: not settled.
    $x = & $run $ok $ok @((& $stWith @())) -Ad $adNo -Settle 0
    Expect (& $notBack $x) "no LUID, no driver entry: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (u) the only entry belongs to another instance, or carries none (its NET_LUID not uniquely mapped): not settled.
    $x = & $run $ok $ok @((& $stWith @((& $ent '0x0000000000000099' 'PCI\VEN_8086&DEV_1533&SUBSYS_0000&REV_03\OTHER')))) -Ad $adNo -Settle 0
    Expect (& $notBack $x) "no LUID, entry of another instance: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    $x = & $run $ok $ok @((& $stWith @((& $ent '0x0000000000000099' '')))) -Ad $adNo -Settle 0
    Expect (& $notBack $x) "no LUID, entry without a verified instance: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (v) two entries name the instance: ambiguous, not settled.
    $x = & $run $ok $ok @((& $stWith @((& $ent '0x0000000000000099' $inst), (& $ent '0x0000000000000098' $inst)))) -Ad $adNo -Settle 0
    Expect (& $notBack $x) "no LUID, two entries of the instance: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (w) the one entry of the instance is not readable: not settled.
    $x = & $run $ok $ok @((& $stWith @((& $ent '0x0000000000000099' $inst $false)))) -Ad $adNo -Settle 0
    Expect (& $notBack $x) "no LUID, unreadable entry: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (y) with a NET_LUID the entry is found by it alone: an entry of that NET_LUID without an instance settles; an entry of the
    #     instance under another NET_LUID does not (no fall-back to the instance when the NET_LUID is known).
    $x = & $run $ok $ok @($stDn, (& $stWith @((& $ent $L210 '')))) 
    Expect ($x.R.Ok -eq $true -and $x.R.Settled -eq $true) "LUID path, entry without an instance: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    $x = & $run $ok $ok @((& $stWith @((& $ent '0x0000000000000099' $inst)))) -Settle 0
    Expect (& $notBack $x) "LUID path, the instance's entry under another NET_LUID: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    $x = & $run $ok $ok @((& $stWith @((& $ent $L210 $inst), (& $ent $L210 $inst)))) -Settle 0
    Expect (& $notBack $x) "LUID path, two entries of the NET_LUID: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (z) a settle observation that did not return within its bound (PR #606 review r5116041431; the runner's observer returns
    #     a state with Stalled): not settled at once - no further observation in this sequence - and the settle step says so.
    #     The observer gets the remaining bound in ms.
    $stl = @{ Ok = $false; Error = 'stalled'; Adapters = @(); ClockOk = $false; ClockError = 'stalled'; Clock = @(); Stalled = 'the observation did not return within 1800 ms' }
    $x = & $run $ok $ok @($stl) -Settle 30
    Expect ($x.R.Ok -eq $true -and $x.R.Settled -eq $false -and [string](& $stepOf $x.R 'settle').detail -match 'did not return' -and @($x.Calls | Where-Object { $_ -eq 'observe' }).Count -eq 1) "stalled settle observation: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    # (z2) the identity observation did not return within its bound (PR #606 review r5121170817; the runner's identity callback
    #      passes its Stalled on): nothing sent, and the reset is NOT settled - a device query of this process is still outstanding,
    #      so the restoration stops every further reset (7.6) and its attempt record says not settled (replayed by later suites).
    $x = & $run $ok $ok @($stUp) -Ident @{ Stalled = 'the observation did not return within 60000 ms' }
    Expect ($x.R.Ok -eq $false -and $x.R.Settled -eq $false -and [string]$x.R.Stalled -match 'did not return' -and (& $stepOf $x.R 'identity').ok -eq $false -and
            [string](& $stepOf $x.R 'identity').detail -match 'did not return' -and @($x.Calls | Where-Object { $_ -match '^(disable|enable|management)' }).Count -eq 0) "stalled identity observation: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    # (z3) the management observation before sending did not return (PR #606 review r5121170858; the runner's bounded management
    #      query passes its Stalled on): nothing sent (P-d unresolved), and the reset is NOT settled, as for the identity (z2).
    $x = & $run $ok $ok @($stUp) -Mgmt @{ Keys = @(); Unresolved = 'management interfaces not observable: did not return'; Stalled = 'the observation did not return within 60000 ms' }
    Expect ($x.R.Ok -eq $false -and $x.R.Settled -eq $false -and [string]$x.R.Stalled -match 'did not return' -and (& $stepOf $x.R 'management').ok -eq $false -and
            [string](& $stepOf $x.R 'management').detail -match 'did not return' -and @($x.Calls | Where-Object { $_ -match '^(disable|enable)' }).Count -eq 0) "stalled management observation: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    $bArg = [System.Collections.Generic.List[object]]::new()
    $rArg = Invoke-AvbAdapterResetSequence -Key $L210 -Adapter $ad -State $stUp -Start $stUp -IdentityOf { param($N) $inst } -LockHeld { @{ Ok = $true; Why = '' } } -Management { @{ Keys = @(); Unresolved = '' } } `
               -AdminChange { param($N, $E) $ok } -Observe { param($TimeoutMs) $bArg.Add($TimeoutMs); $stUp }.GetNewClosure() -SettleSeconds 5 -Sleep { }
    Expect ($rArg.Settled -and $bArg.Count -ge 1 -and [int]$bArg[0] -gt 0 -and [int]$bArg[0] -le 5000) "the observer's bound: $(@($bArg) -join ',') ms"
    # (q1)-(q4) the total bound of one reset (design 7.5 T2, 180 s; PR #606 review r5121722983), scaled to 6 s: 2 s per change, 2 s
    #     settle. Checks before sending, disable, enable and settle share it; the enable keeps its full bound whatever was used
    #     before it; when too little is left for disable, enable and settle, nothing is sent - never a disable without its enable.
    $timed = { param([int]$IdMs, [bool]$Use)
        $inst = $inst; $ok = $ok; $stDn = $stDn; $stUp = $stUp   # GetNewClosure captures this scope only
        $log = [System.Collections.Generic.List[object]]::new()
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-AvbAdapterResetSequence -Key $L210 -Adapter $ad -State $stUp -Start $stUp -TotalSeconds 6 -AdminSeconds 2 -HelperCleanupSeconds 0 -SettleSeconds 2 `
                -IdentityOf { param($N, $Ms) $log.Add(@{ S = 'identity'; T = $Ms }); Start-Sleep -Milliseconds $IdMs; $inst }.GetNewClosure() -LockHeld { @{ Ok = $true; Why = '' } } `
                -Management { param($Ms) $log.Add(@{ S = 'management'; T = $Ms }); @{ Keys = @(); Unresolved = '' } }.GetNewClosure() `
                -AdminChange { param($N, $E, $Sec) $log.Add(@{ S = $(if ($E) { 'enable' } else { 'disable' }); T = $Sec }); if ($Use) { Start-Sleep -Seconds $Sec; @{ Ok = $false; Settled = $false; Detail = 'TIMEOUT'; ElapsedMs = $Sec * 1000 } } else { $ok } }.GetNewClosure() `
                -Observe { param($Ms) $log.Add(@{ S = 'observe'; T = $Ms }); if ($Use) { $stDn } else { $stUp } }.GetNewClosure() -Sleep { Start-Sleep -Milliseconds 200 }
        [pscustomobject]@{ R = $r; Log = @($log); Ms = $sw.ElapsedMilliseconds } }
    $arg = { param($t, [string]$S) $e = @($t.Log | Where-Object { $_.S -ceq $S }) | Select-Object -First 1; if ($e) { $e.T } }
    # (q1) the checks before sending get what is left of their share (2 s here), the later one less than the first.
    $t = & $timed 300 $false
    Expect ($t.R.Ok -and $t.R.Settled -and (& $arg $t 'identity') -le 2000 -and (& $arg $t 'identity') -gt 1000 -and (& $arg $t 'management') -le ((& $arg $t 'identity') - 250)) "share of the checks: $(ConvertTo-Json $t.Log -Compress)"
    # (q2) every step uses its bound: disable and enable both sent, the enable with its full 2 s, the whole reset within 6 s.
    $t = & $timed 1300 $true
    Expect ((& $arg $t 'disable') -eq 1 -and (& $arg $t 'enable') -eq 2 -and -not $t.R.Settled -and $t.Ms -le 6400 -and (& $stepOf $t.R 'settle').ok -eq $false) "worst case: $($t.Ms) ms $(ConvertTo-Json $t.Log -Compress) $($t.R.NativeResult)"
    # (q3) the checks used up their share: nothing sent, settled (no work requested), the reason recorded.
    $t = & $timed 2300 $false
    Expect (-not $t.R.Ok -and $t.R.Settled -and $null -eq (& $arg $t 'disable') -and $null -eq (& $arg $t 'enable') -and [string]$t.R.NativeResult -match 'nothing sent' -and [string]$t.R.NativeResult -match 'bound') "share used up: $(ConvertTo-Json $t.Log -Compress) $($t.R.NativeResult)"
    # (q4) a disable that overruns everything: the enable is still sent with its full bound, and the reset is not settled.
    $log4 = [System.Collections.Generic.List[string]]::new()
    $r4 = Invoke-AvbAdapterResetSequence -Key $L210 -Adapter $ad -State $stUp -Start $stUp -TotalSeconds 4 -AdminSeconds 1 -HelperCleanupSeconds 0 -SettleSeconds 1 -IdentityOf { $inst }.GetNewClosure() `
              -LockHeld { @{ Ok = $true; Why = '' } } -Management { @{ Keys = @(); Unresolved = '' } } -AdminChange { param($N, $E, $Sec) $log4.Add("$E/$Sec"); if (-not $E) { Start-Sleep -Milliseconds 4200 }; $ok }.GetNewClosure() -Observe { $stUp }.GetNewClosure()
    Expect (($log4 -join ',') -ceq 'False/1,True/1' -and -not $r4.Settled -and [string](& $stepOf $r4 'settle').detail -match 'total bound') "overrunning disable: $($log4 -join ',') $($r4.NativeResult)"
    # (q5) the pause between two settle observations ends with the remaining budget, and no observation is started without one
    #      (a query given 1 ms would only be abandoned). (q6) a reset that took longer than its total bound says so, with the time.
    $slp = [System.Collections.Generic.List[int]]::new(); $ob5 = [System.Collections.Generic.List[int]]::new(); $sw5 = [Diagnostics.Stopwatch]::StartNew()
    $r5 = Invoke-AvbAdapterResetSequence -Key $L210 -Adapter $ad -State $stUp -Start $stUp -SettleSeconds 1 -IdentityOf { $inst }.GetNewClosure() -LockHeld { @{ Ok = $true; Why = '' } } -Management { @{ Keys = @(); Unresolved = '' } } `
              -AdminChange { $ok }.GetNewClosure() -Observe { param($Ms) $ob5.Add($Ms); Start-Sleep -Milliseconds 300; $stDn }.GetNewClosure() -Sleep { param($Ms) $slp.Add([int]$Ms); Start-Sleep -Milliseconds $Ms }.GetNewClosure()
    $ms5 = $sw5.ElapsedMilliseconds
    Expect ($slp.Count -ge 1 -and $slp[0] -gt 0 -and $slp[0] -le 720 -and @($ob5 | Where-Object { $_ -lt 20 }).Count -eq 0 -and $ms5 -lt 1250 -and -not $r5.Settled) "final pause: sleeps $($slp -join ',') observer budgets $($ob5 -join ',') total $ms5 ms"
    $ov = & $stepOf $r4 'bound'; $ovOk = & $stepOf $r5 'bound'
    Expect ($ov -and $ov.ok -eq $false -and [string]$ov.detail -match 'total bound of 4 s' -and [int]$ov.durationMs -gt 4000 -and $r4.DurationMs -gt 4000 -and $null -eq $ovOk) "overrun reported: $(ConvertTo-Json $ov -Compress) in time: $(ConvertTo-Json $ovOk -Compress)"
    # (k)-(o) P-d again immediately before sending (operator 2027-01-01): the current management observation. Unresolved, the
    #     target's PnP instance or its NET_LUID among the management keys, or a failed query: nothing sent, recorded.
    $noSend = { param($x, [string]$Why) $x.R.Ok -eq $false -and $x.R.Settled -eq $true -and @($x.Calls | Where-Object { $_ -match '^(disable|enable)' }).Count -eq 0 -and
                (& $stepOf $x.R 'management').ok -eq $false -and [string](& $stepOf $x.R 'management').detail -match $Why }
    $x = & $run $ok $ok @($stUp) -Mgmt @{ Keys = @(); Unresolved = "interface 14 (default route ::/0): 'SWD\X' is not a hardware interface" }
    Expect (& $noSend $x 'not resolved') "management unresolved before sending: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    $x = & $run $ok $ok @($stUp) -Mgmt @{ Keys = @($inst.ToLowerInvariant()); Unresolved = '' }
    Expect (& $noSend $x 'management') "target instance is management now: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    $x = & $run $ok $ok @($stUp) -Mgmt @{ Keys = @($L210); Unresolved = '' }
    Expect (& $noSend $x 'management') "target NET_LUID is management now: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    $x = & $run $ok $ok @($stUp) -Mgmt 'route table unreadable'
    Expect (& $noSend $x 'route table unreadable') "management query throws: $(ConvertTo-Json $x.R -Compress -Depth 4) calls $($x.Calls -join ',')"
    $x = & $run $ok $ok @($stDn, $stUp) -Mgmt @{ Keys = @('PCI\VEN_8086&DEV_1533&SUBSYS_0000&REV_03\OTHER', '0x0009'); Unresolved = '' }
    Expect ($x.R.Ok -and $x.R.Settled -and (& $stepOf $x.R 'management').ok -eq $true -and @($x.Calls | Where-Object { $_ -match '^(disable|enable)' }).Count -eq 2) "another adapter is management: $(ConvertTo-Json $x.R -Compress -Depth 4)"
    # (j) the attempt record keeps its steps; a step without ok true/false is a record problem.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("avbiso06_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $x = & $run @{ Ok = $false; Settled = $true; Detail = 'FAILED'; ElapsedMs = 1 } $ok @($stUp)
        $rep = New-AvbTestReport -Program 'fx' -JournalPath (Join-Path $tmp 'fx.journal.jsonl') -Origin 'baseline'
        Write-AvbRecoveryAttempt -Report $rep -Action $x.R.Action -Ok $x.R.Ok -NativeResult $x.R.NativeResult -Settled $x.R.Settled -DurationMs $x.R.DurationMs -Steps $x.R.Steps
        $obsL = @(Get-Content -LiteralPath (Join-Path $tmp 'fx.journal.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
        $rr = Get-AvbBaselineRecords -Observations $obsL
        Expect (@($rr.Problems).Count -eq 0 -and @($rr.Attempts).Count -eq 1 -and ((@($rr.Attempts[0].steps) | ForEach-Object { "$($_.step)=$($_.ok)" }) -join ',') -ceq 'identity=True,management=True,disable=False,enable=True,settle=True') "attempt steps round trip: $(ConvertTo-Json @($rr.Attempts) -Compress -Depth 4) problems [$(@($rr.Problems) -join '; ')]"
        $bad = [pscustomobject]@{ kind = 'recovery-attempt'; seq = 4; origin = [pscustomobject]@{ type = 'baseline' }; action = 'x'; ok = $false; nativeResult = 'x'; settled = $true; durationMs = 1; steps = @([pscustomobject]@{ step = 'disable'; ok = 'no' }) }
        Expect (@((Get-AvbBaselineRecords -Observations @($bad)).Problems | Where-Object { $_ -match 'step' }).Count -gt 0) 'a step without ok true/false was accepted'
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

# TC-ISOLATION-05-RUNNER (runner integration, operator 2026-12-31): the runner's own functions (tools/lib/AvbTestExecution.ps1,
# loaded as a module exactly as Run-Tests-CI.ps1 loads it, in sandbox mode: adapters from a state file, no adapter
# administered) - the reset goes only through the tested sequence (identity, lock, disable/enable apart, settle), the
# decision conditions carry fail-closed P-d, the lock and a live operation, and after a reset the next test's comparison
# reference is the observation after it (no false cleanup attribution). (g) is static: no other reset path in the runner.
# The runner's own functions in a module of their own, in sandbox mode on a temporary adapter state file; dot-sourced by the
# cases that use it, each with its own module and folder.
$IsoRunnerSetup = {
    $lib = Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1'
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("avbiso07_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $oldSf = $env:AVB_TEST_ADAPTER_STATE_FILE
    $sf = Join-Path $tmp 'state.json'; $env:AVB_TEST_ADAPTER_STATE_FILE = $sf
    $iA = 'PCI\VEN_8086&DEV_125B&SUBSYS_0000&REV_04\ISO07A'; $iB = 'PCI\VEN_8086&DEV_125B&SUBSYS_0000&REV_04\ISO07B'
    $write = { param([int]$Problem, [string]$Inst = $iA, $Mgmt = $null)
        $o = [ordered]@{ adapters = @([ordered]@{ InstanceId = $Inst; PnpStatus = $(if ($Problem) { 'Error' } else { 'OK' }); Problem = $Problem; AdminStatus = $(if ($Problem) { 'Down' } else { 'Up' })
                                                  MediaStatus = 'Disconnected'; FilterBound = 'True'; Name = 'SB I226' })
                         clock = @([ordered]@{ Index = 0; Did = '0x125B'; Ok = $true; Timinca = 0; Tsauxc = 0; Luid = '0x0007'; InstanceId = $Inst }) }
        if ($null -ne $Mgmt) { $o.management = @($Mgmt) }
        ($o | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $sf -Encoding UTF8 }
    $sfProblem = { [int](@((Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json).adapters)[0].Problem) }
    $mod = New-Module -Name AvbIso07 -ArgumentList $lib -ScriptBlock { param([string]$Lib) $ErrorActionPreference = 'Stop'; . $Lib; Export-ModuleMember -Function @() }
    & $mod { param($R) $script:IsSandbox = $true; $script:repoRoot = $R; $script:HilSupported = Get-AvbHilSupportedDids   # as the run start sets them
             $script:HilLiveOps = @(); $script:HilBaselineMissing = ''; $script:Iso07Lock = @{ Ok = $true; Why = '' }
             function script:Test-AvbHilLockStillOwned { $script:Iso07Lock } } $RepoRoot
    $ad = @{ instance = $iA; luid = '0x0007' }
    $steps = { param($R) (@($R.Steps) | ForEach-Object { "$($_.step)=$($_.ok)" }) -join ',' }
}

Invoke-Case 'TC-ISOLATION-05-RUNNER' 'runner integration: reset only through the sequence, fail-closed management, lock and live operation in the conditions, reference handed over after a reset' {
    . $IsoRunnerSetup
    try {

        # (a) a reset through the runner: the sequence's steps, the adapter back (state file edited, no adapter administered).
        & $write 22
        $st = & $mod { Get-AvbHilState }
        $r = & $mod { param($K, $A, $S) Invoke-AvbBaselineAdapterReset -Key $K -Adapter $A -State $S -Start $S } '0x0007' $ad $st
        Expect ($r.Ok -and $r.Settled -and (& $steps $r) -ceq 'identity=True,management=True,disable=True,enable=True,settle=True' -and (& $sfProblem) -eq 0) "runner reset: ok=$($r.Ok) settled=$($r.Settled) steps $(& $steps $r) problem $(& $sfProblem)"
        # (b) the lock is no longer held: nothing sent, the adapter stays as it is.
        & $write 22; $st = & $mod { Get-AvbHilState }
        & $mod { $script:Iso07Lock = @{ Ok = $false; Why = 'owner changed (iso07)' } }
        $r = & $mod { param($K, $A, $S) Invoke-AvbBaselineAdapterReset -Key $K -Adapter $A -State $S -Start $S } '0x0007' $ad $st
        & $mod { $script:Iso07Lock = @{ Ok = $true; Why = '' } }
        Expect (-not $r.Ok -and (& $steps $r) -ceq 'identity=True,management=True,lock=False' -and (& $sfProblem) -eq 22) "lock lost: ok=$($r.Ok) steps $(& $steps $r) problem $(& $sfProblem)"
        # (c) the name now names another PnP instance: nothing sent.
        & $write 22; $st = & $mod { Get-AvbHilState }
        & $write 22 $iB
        $r = & $mod { param($K, $A, $S) Invoke-AvbBaselineAdapterReset -Key $K -Adapter $A -State $S -Start $S } '0x0007' $ad $st
        Expect (-not $r.Ok -and (& $steps $r) -ceq 'identity=False' -and (& $sfProblem) -eq 22) "identity changed: ok=$($r.Ok) steps $(& $steps $r) problem $(& $sfProblem)"

        # (d) management resolution, fail-closed.
        & $write 0; $st = & $mod { Get-AvbHilState }
        $res = { param($I, $E = @()) & $mod { param($S, $I, $E) Resolve-AvbBaselineManagement -State $S -Interfaces $I -Errors $E } $st $I $E }
        $m = & $res @(@{ Index = 8; Source = 'default route 0.0.0.0/0'; Pnp = $iA.ToLowerInvariant(); Hardware = $true })
        Expect ((@($m.Keys) -contains $iA.ToLowerInvariant()) -and (@($m.Keys) -contains '0x0007') -and -not $m.Unresolved) "hardware interface: keys $(@($m.Keys) -join ',') unresolved '$($m.Unresolved)'"
        $m = & $res @(@{ Index = 14; Source = 'default route ::/0'; Pnp = 'SWD\MSRRAS\MS_NDISWANIP'; Hardware = $false })
        Expect ([string]$m.Unresolved -match 'not a hardware interface') "virtual interface not unresolved: '$($m.Unresolved)'"
        $m = & $res @(@{ Index = 20; Source = 'established connection'; Pnp = ''; Hardware = $false })
        Expect ([string]$m.Unresolved -match 'no adapter found') "interface without adapter not unresolved: '$($m.Unresolved)'"
        $m = & $res @() @('connections not readable: iso07')
        Expect ([string]$m.Unresolved -match 'connections not readable' -and @($m.Keys).Count -eq 0) "query error not unresolved: '$($m.Unresolved)'"
        $m = & $res @()
        Expect (@($m.Keys).Count -eq 0 -and -not $m.Unresolved) "no management interface: keys $(@($m.Keys) -join ',') unresolved '$($m.Unresolved)'"

        # (d2) the host query behind it (PR #606 review r5121722907), the network cmdlets replaced by fixture functions in a module of
        #      its own (not the sandbox): an address on several interfaces - a link-local fe80:: repeats per interface - never names
        #      one of them by chance. A connection with the address's scope id names its interface; one candidate names it; several
        #      candidates are all management interfaces and the query is unresolved (ambiguous): no reset.
        $mm = New-Module -Name AvbIso07m -ArgumentList $lib -ScriptBlock { param([string]$Lib) $ErrorActionPreference = 'Stop'; . $Lib; Export-ModuleMember -Function @() }
        try {
            $mgq = { param([object[]]$Conn)
                & $mm { param($C) $script:IsSandbox = $false; $script:Iso07Conn = @($C)
                    function script:Get-NetRoute { @() }
                    function script:Get-NetIPAddress { @([pscustomobject]@{ IPAddress = 'fe80::1%12'; InterfaceIndex = 12 }, [pscustomobject]@{ IPAddress = 'fe80::1%15'; InterfaceIndex = 15 },
                                                        [pscustomobject]@{ IPAddress = '192.168.7.5'; InterfaceIndex = 12 }) }
                    function script:Get-NetTCPConnection { @($script:Iso07Conn | ForEach-Object { [pscustomobject]@{ LocalAddress = $_; State = 'Established' } }) }
                    function script:Get-NetAdapter { param([int]$InterfaceIndex, [switch]$IncludeHidden) [pscustomobject]@{ PnPDeviceID = "PCI\FX$InterfaceIndex"; HardwareInterface = $true } }
                    $q = Get-AvbBaselineManagementInterfaces
                    [pscustomobject]@{ Ix = @($q.Interfaces | ForEach-Object { $_.Index } | Sort-Object); Err = (@($q.Errors) -join '; ') } } $Conn }
            $q1 = & $mgq @('fe80::1')
            Expect ((@($q1.Ix) -join ',') -ceq '12,15' -and $q1.Err -match 'ambiguous' -and $q1.Err -match '12' -and $q1.Err -match '15') "(d2) ambiguous link-local: interfaces $(@($q1.Ix) -join ',') errors '$($q1.Err)'"
            $q2 = & $mgq @('fe80::1%12')
            Expect ((@($q2.Ix) -join ',') -ceq '12' -and -not $q2.Err) "(d2) scoped link-local: interfaces $(@($q2.Ix) -join ',') errors '$($q2.Err)'"
            $q3 = & $mgq @('192.168.7.5')
            Expect ((@($q3.Ix) -join ',') -ceq '12' -and -not $q3.Err) "(d2) unique address: interfaces $(@($q3.Ix) -join ',') errors '$($q3.Err)'"
        } finally { Remove-Module -Name AvbIso07m -Force -ErrorAction SilentlyContinue }

        # A session of its own for the sub-cases below: an adapter once seen as management stays protected in its session, (o3).
        $newSession = { & $mod { $script:AvbRestorationSession = @{} } }
        # (e) the conditions the boundary passes to the decision.
        $cond = { param($H = @{}) & $mod { param($S, $H) Get-AvbBaselineConditions -State $S -HostState $H } $st $H }
        & $write 0
        $c = & $cond
        Expect ($c.LockHeld -eq $true -and @($c.ManagementKeys).Count -eq 0 -and -not $c.ContainsKey('ManagementUnresolved') -and -not $c.ContainsKey('LiveOperation') -and -not $c.ContainsKey('TreeEnded')) "plain conditions: $(ConvertTo-Json $c -Compress)"
        & $write 0 $iA @(@{ Index = 8; Source = 'default route 0.0.0.0/0'; Pnp = $iA; Hardware = $true })
        $c = & $cond
        Expect ((@($c.ManagementKeys) -contains $iA) -and (@($c.ManagementKeys) -contains '0x0007') -and -not $c.ContainsKey('ManagementUnresolved')) "management adapter: $(ConvertTo-Json $c -Compress)"
        & $newSession
        & $write 0 $iA @(@{ Index = 14; Source = 'default route ::/0'; Pnp = 'SWD\MSRRAS\MS_NDISWANIP'; Hardware = $false })
        $c = & $cond
        Expect ($c.ContainsKey('ManagementUnresolved') -and [string]$c.ManagementUnresolved -match 'not a hardware interface') "unresolved management: $(ConvertTo-Json $c -Compress)"
        # The real classification (healthy at the start, disabled now) with these conditions: no reset while a management
        # interface is unresolved; the same predicates with the plain conditions are REQUIRED (the adapter is the target).
        $startOk = & $mod { Get-AvbHilState }; & $write 22; $stDis = & $mod { Get-AvbHilState }
        $pr = & $mod { param($S, $B) @(Get-AvbBaselinePredicates -State $S -Start $B -Ssot (Get-AvbHilBaselineSsot) -HostState @{ ServiceRunning = $true }) } $stDis $startOk
        $dec = Get-AvbRecoveryDecision -Predicates $pr -State $stDis -Conditions $c
        $decOk = Get-AvbRecoveryDecision -Predicates $pr -State $stDis -Conditions @{ ManagementKeys = @(); LockHeld = $true }
        Expect ($decOk.Decision -ceq 'REQUIRED' -and $dec.Decision -cne 'REQUIRED' -and @($dec.Targets).Count -eq 0 -and [string]$dec.Reason -match 'management interface not resolved') "decision with an unresolved management interface: $($dec.Decision) '$($dec.Reason)' (plain conditions: $($decOk.Decision))"
        & $write 0
        & $mod { $p = Get-Process -Id $PID; $script:HilLiveOps = @(@{ pid = $PID; origin = 'iso07'; startTimeUtc = $p.StartTime.ToUniversalTime().ToString('o') }) }
        $c = & $cond @{ TreeEnded = $false }
        & $mod { $script:HilLiveOps = @() }
        Expect ([string]$c.LiveOperation -match 'live competing operation' -and $c.TreeEnded -eq $false) "live operation / tree: $(ConvertTo-Json $c -Compress)"
        & $mod { $script:Iso07Lock = @{ Ok = $false; Why = 'x' } }
        $c = & $cond
        & $mod { $script:Iso07Lock = @{ Ok = $true; Why = '' } }
        Expect ($c.LockHeld -eq $false) "lock not held: $(ConvertTo-Json $c -Compress)"

        # (f)/(h) attribution: after a reset the observation after it is the next test's reference, so the next comparison
        # shows no difference; without an attempt the reference is unchanged; an unobservable state becomes NOT_VERIFIED.
        & $write 22; $before = & $mod { Get-AvbHilState }
        & $mod { param($B) $script:HilBaseline = $B } $before
        $r = & $mod { param($K, $A, $S) Invoke-AvbBaselineAdapterReset -Key $K -Adapter $A -State $S -Start $S } '0x0007' $ad $before
        $after = & $mod { Get-AvbHilState }
        & $mod { param($F) Set-AvbBaselineReferenceAfterRestoration -Result ([pscustomobject]@{ Attempts = @(@{ Key = 'x' }); FinalState = $F }) -Display 'fx_reset' } $after
        $diff = & $mod { @((Compare-AvbHilState $script:HilBaseline (Get-AvbHilState)).Diffs) }
        Expect (@($diff).Count -eq 0) "next test's comparison after a runner reset shows: $(@($diff) -join '; ')"
        & $mod { param($B) $script:HilBaseline = $B } $before
        & $mod { Set-AvbBaselineReferenceAfterRestoration -Result ([pscustomobject]@{ Attempts = @(); FinalState = $null }) -Display 'fx_none' }
        $same = & $mod { param($B) [object]::ReferenceEquals($script:HilBaseline, $B) } $before
        Expect ($same) 'the reference changed without a reset attempt'
        Remove-Item -LiteralPath $sf -Force
        & $mod { Set-AvbBaselineReferenceAfterRestoration -Result ([pscustomobject]@{ Attempts = @(@{ Key = 'x' }); FinalState = [pscustomobject]@{ Ok = $false; Error = 'x' } }) -Display 'fx_lost' }
        $nv = & $mod { @{ Ok = [bool]$script:HilBaseline.Ok; Missing = [string]$script:HilBaselineMissing } }
        Expect (-not $nv.Ok -and $nv.Missing -match "after the runner's reset after fx_lost") "unobservable after a reset: ok=$($nv.Ok) missing '$($nv.Missing)'"

        # (p)-(r) two adapters disabled during the run, through the real restoration sequence with the runner's reset
        #     (operator 2027-01-01): an unsettled first reset stops every further reset of the boundary; a management role
        #     that appears after the decision, or a management interface that becomes unresolved, stops that reset.
        $iC = 'PCI\VEN_8086&DEV_1533&SUBSYS_0000&REV_03\ISO07C'
        $w2 = { param([int]$PA, [int]$PC, [string]$MA = 'Up', [string]$MC = 'Up', $Mgmt = $null)
            $one = { param($I, $P, $Med, $N) [ordered]@{ InstanceId = $I; PnpStatus = $(if ($P) { 'Error' } else { 'OK' }); Problem = $P; AdminStatus = $(if ($P) { 'Down' } else { 'Up' }); MediaStatus = $Med; FilterBound = 'True'; Name = $N } }
            $o = [ordered]@{ adapters = @((& $one $iA $PA $MA 'SB I226'), (& $one $iC $PC $MC 'SB I210'))
                             clock = @([ordered]@{ Index = 0; Did = '0x125B'; Ok = $true; Timinca = 0; Tsauxc = 0; Luid = '0x0007'; InstanceId = $iA }, [ordered]@{ Index = 1; Did = '0x1533'; Ok = $true; Timinca = 0; Tsauxc = 0; Luid = '0x0008'; InstanceId = $iC }) }
            if ($null -ne $Mgmt) { $o.management = @($Mgmt) }
            ($o | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $sf -Encoding UTF8 }
        $setMgmt = { param($Mgmt) $j = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json; $j | Add-Member -NotePropertyName management -NotePropertyValue @($Mgmt) -Force; ($j | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $sf -Encoding UTF8 }
        $probs = { $j = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json; @{ A = [int](@($j.adapters | Where-Object { $_.InstanceId -eq $iA })[0].Problem); C = [int](@($j.adapters | Where-Object { $_.InstanceId -eq $iC })[0].Problem) } }
        $restore = { param($Start, $Cond, $Hook, [string]$Jp)
            & $mod { param($Start, $Cond, $Hook, $Jp)
                $rep = New-AvbTestReport -Program 'fx07' -JournalPath $Jp -Origin 'baseline'; $ssot = Get-AvbHilBaselineSsot
                $rs = { param([string]$K, $A, $S) $r = Invoke-AvbBaselineAdapterReset -Key $K -Adapter $A -State $S -Start $Start; & $Hook $K; $r }
                Invoke-AvbBaselineRestoration -Report $rep -Observe { Get-AvbHilState } -Classify { param($S) @(Get-AvbBaselinePredicates -State $S -Start $Start -Ssot $ssot -HostState @{ ServiceRunning = $true }) } `
                    -Reset $rs -Session @{} -Conditions $Cond -Boundary 'fx07' } $Start $Cond $Hook $Jp }
        $attOf = { param([string]$Jp) @((Get-AvbBaselineRecords -Observations @(Get-Content -LiteralPath $Jp | ForEach-Object { $_ | ConvertFrom-Json })).Attempts) }
        $stp = { param($A) (@($A.steps) | ForEach-Object { "$($_.step)=$($_.ok)" }) -join ',' }
        $noHook = { param($K) }
        # (p) the first reset does not settle (its link stays down, bound 0 s): the second adapter is not reset, the reason recorded.
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22 'Disconnected' 'Disconnected'
        & $mod { $script:AvbResetSettleSeconds = 0 }
        $jp = Join-Path $tmp 'p.journal.jsonl'
        $res = & $restore $st0 (& $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }) $noHook $jp
        & $mod { $script:AvbResetSettleSeconds = 60 }
        $at = @(& $attOf $jp); $pb = & $probs
        Expect ($res.Decision.Decision -ceq 'REQUIRED' -and @($res.Decision.Targets).Count -eq 2 -and $at.Count -eq 2 -and $at[0].settled -eq $false -and (& $stp $at[0]) -match 'disable=True,enable=True,settle=False' -and
                (& $stp $at[1]) -ceq 'unsettled=False' -and $at[1].ok -eq $false -and $at[1].settled -eq $true -and [string]$at[1].nativeResult -match 'did not settle' -and ($pb.A + $pb.C) -eq 22) `
               "unsettled first reset: decision $($res.Decision.Decision) ($($res.Decision.Reason)) targets $(@($res.Decision.Targets).Count); attempts $(($at | ForEach-Object { "[$(& $stp $_) ok=$($_.ok) settled=$($_.settled) $($_.nativeResult)]" }) -join ' ') problems A=$($pb.A) C=$($pb.C)"
        # An abandoned observation worker that has not returned blocks every new observation (p3): cases after an injected stall
        # wait for it first (the injected call returns after a few seconds; nothing is stopped).
        $drainObs = { & $mod { $a = Get-Variable -Name AvbObserveAbandoned -Scope Script -ValueOnly -ErrorAction SilentlyContinue; if ($a) { $null = $a.Handle.AsyncWaitHandle.WaitOne(60000) } } }
        # (p2) the runner's settle observation does not return (PR #606 review r5116041431): it runs in a worker runspace with a
        #      real bound, so control comes back at the settle bound; the reset is not settled, the second adapter is not reset.
        #      Injected: the worker's call sleeps once the state file shows the first adapter enabled again (sandbox; no adapter).
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        $stallCall = 'param($PhcReads, $Tas) if ((Get-Content -LiteralPath $env:AVB_TEST_ADAPTER_STATE_FILE -Raw) -match ''"Problem":\s*0\b'') { Start-Sleep -Seconds 8 }; Get-AvbHilState -PhcReads $PhcReads -Tas:$Tas'
        & $mod { param($C) $script:AvbResetSettleSeconds = 3; $script:AvbObserveScript = $C } $stallCall
        $jp = Join-Path $tmp 'p2.journal.jsonl'; $swp = [Diagnostics.Stopwatch]::StartNew()
        try { $res = & $restore $st0 (& $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }) $noHook $jp }
        finally { & $mod { $script:AvbResetSettleSeconds = 60; $script:AvbObserveScript = $script:AvbObserveScriptDefault } }
        $el = $swp.Elapsed.TotalSeconds; & $drainObs; $at = @(& $attOf $jp); $pb = & $probs
        $sd = if ($at.Count) { [string](@($at[0].steps) | Where-Object { $_.step -ceq 'settle' } | Select-Object -First 1).detail } else { '' }
        Expect ($at.Count -eq 2 -and $at[0].settled -eq $false -and $sd -match 'did not return' -and (& $stp $at[1]) -ceq 'unsettled=False' -and $pb.A -eq 0 -and $pb.C -eq 22 -and $el -lt 25) `
               "stalled settle observation: $([Math]::Round($el, 1)) s; attempts $(($at | ForEach-Object { "[$(& $stp $_) settled=$($_.settled) $($_.nativeResult)]" }) -join ' ') problems A=$($pb.A) C=$($pb.C)"
        # (p4) the runner's identity observation before sending does not return (PR #606 review r5121170817): nothing is sent to
        #      either adapter, the first attempt is recorded NOT settled with the stall, and the second adapter is not reset (7.6).
        #      Injected: the worker's call sleeps for the observations without TAS (identity, settle); the posttest runs in-process.
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        & $mod { $script:AvbObserveSeconds = 2; $script:AvbObserveScript = 'param($PhcReads, $Tas) if (-not $Tas) { Start-Sleep -Seconds 6 }; Get-AvbHilState -PhcReads $PhcReads -Tas:$Tas' }
        $jp = Join-Path $tmp 'p4.journal.jsonl'; $swp = [Diagnostics.Stopwatch]::StartNew()
        try { $res = & $restore $st0 (& $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }) $noHook $jp }
        finally { & $mod { $script:AvbObserveSeconds = 60; $script:AvbObserveScript = $script:AvbObserveScriptDefault } }
        $el = $swp.Elapsed.TotalSeconds; & $drainObs; $at = @(& $attOf $jp); $pb = & $probs
        $idd = if ($at.Count) { [string](@($at[0].steps) | Where-Object { $_.step -ceq 'identity' } | Select-Object -First 1).detail } else { '' }
        Expect ($at.Count -eq 2 -and $at[0].ok -eq $false -and $at[0].settled -eq $false -and (& $stp $at[0]) -ceq 'identity=False' -and $idd -match 'did not return' -and
                (& $stp $at[1]) -ceq 'unsettled=False' -and $pb.A -eq 22 -and $pb.C -eq 22 -and $el -lt 25) `
               "stalled identity observation: $([Math]::Round($el, 1)) s; attempts $(($at | ForEach-Object { "[$(& $stp $_) ok=$($_.ok) settled=$($_.settled) $($_.nativeResult)]" }) -join ' ') problems A=$($pb.A) C=$($pb.C)"
        # (p3) the bounded observation itself: the same state as Get-AvbHilState when it returns; control back at the bound when it
        #      does not (Stalled, not observable). While that worker has not returned, no second one is started (operator 2027-01-02:
        #      no competing query, no accumulating workers): the next call returns at once, stalled, naming the outstanding one, and
        #      creates no runspace. Once the worker has returned, the next call observes again. Nothing is stopped.
        & $w2 0 0
        $bo = & $mod { $d = Get-AvbHilState; $b = Invoke-AvbBoundedObservation -TimeoutMs 30000; @{ D = $d; B = $b } }
        Expect ($bo.B.Ok -and -not $bo.B['Stalled'] -and @($bo.B.Adapters).Count -eq @($bo.D.Adapters).Count -and @($bo.B.Clock).Count -eq @($bo.D.Clock).Count -and [string]@($bo.B.Clock)[1].InstanceId -ceq $iC) "bounded observation: $(ConvertTo-Json $bo.B -Compress -Depth 3)"
        $bs = & $mod { $script:AvbObserveScript = 'param($PhcReads, $Tas) Start-Sleep -Seconds 5'; $sw = [Diagnostics.Stopwatch]::StartNew()
                       $b = Invoke-AvbBoundedObservation -TimeoutMs 1500; $ms = $sw.ElapsedMilliseconds
                       $script:AvbObserveScript = $script:AvbObserveScriptDefault
                       $r0 = @(Get-Runspace).Count; $sw.Restart(); $c = Invoke-AvbBoundedObservation -TimeoutMs 30000; $cms = $sw.ElapsedMilliseconds; $r1 = @(Get-Runspace).Count
                       Start-Sleep -Seconds 5; $n = Invoke-AvbBoundedObservation -TimeoutMs 30000
                       @{ B = $b; Ms = $ms; C = $c; CMs = $cms; R0 = $r0; R1 = $r1; N = $n } }
        Expect (-not $bs.B.Ok -and [string]$bs.B['Stalled'] -match 'did not return within 1500 ms' -and $bs.Ms -lt 6000) "stalled bounded observation: $($bs.Ms) ms $(ConvertTo-Json $bs.B -Compress -Depth 2)"
        Expect (-not $bs.C.Ok -and [string]$bs.C['Stalled'] -match 'has not returned' -and $bs.CMs -lt 1000 -and $bs.R1 -eq $bs.R0) "call while the first is outstanding: $($bs.CMs) ms, runspaces $($bs.R0) -> $($bs.R1), $(ConvertTo-Json $bs.C -Compress -Depth 2)"
        Expect ($bs.N.Ok -and -not $bs.N['Stalled']) "call after the outstanding worker returned: $(ConvertTo-Json $bs.N -Compress -Depth 2)"
        # (q) the first reset makes the other adapter a management interface: that adapter is not reset.
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        $hk = @{ n = 0 }
        $hook = { param($K) $hk.n++; if ($hk.n -eq 1) { $other = if ($K -ieq $iA) { $iC } else { $iA }; & $setMgmt @(@{ Index = 30; Source = 'default route 0.0.0.0/0'; Pnp = $other; Hardware = $true }) } }.GetNewClosure()
        $jp = Join-Path $tmp 'q.journal.jsonl'
        $res = & $restore $st0 (& $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }) $hook $jp
        $at = @(& $attOf $jp); $pb = & $probs
        Expect ($at.Count -eq 2 -and $at[0].ok -and $at[0].settled -and (& $stp $at[1]) -ceq 'identity=True,management=False' -and [string]$at[1].nativeResult -match 'management' -and ($pb.A + $pb.C) -eq 22) `
               "management role after the first reset: attempts $(($at | ForEach-Object { "[$(& $stp $_) ok=$($_.ok) $($_.nativeResult)]" }) -join ' ') problems A=$($pb.A) C=$($pb.C)"
        # (r) management resolved at the decision, unresolved before sending (no adapter for the interface): no reset at all.
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        $cnd = & $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }
        & $setMgmt @(@{ Index = 31; Source = 'established connection'; Pnp = ''; Hardware = $false })
        $jp = Join-Path $tmp 'r.journal.jsonl'
        $res = & $restore $st0 $cnd $noHook $jp
        $at = @(& $attOf $jp); $pb = & $probs
        Expect ($res.Decision.Decision -ceq 'REQUIRED' -and $at.Count -eq 2 -and @($at | Where-Object { (& $stp $_) -cne 'identity=True,management=False' -or [string]$_.nativeResult -notmatch 'not resolved' }).Count -eq 0 -and $pb.A -eq 22 -and $pb.C -eq 22) `
               "management unresolved before sending: decision $($res.Decision.Decision); attempts $(($at | ForEach-Object { "[$(& $stp $_) $($_.nativeResult)]" }) -join ' ') problems A=$($pb.A) C=$($pb.C)"

        # (r2) the management observation of the decision's conditions does not return (PR #606 review r5121170858): it runs in the
        #      bounded worker, so control comes back at the bound; the management interfaces are unresolved (P-d: no reset), the
        #      stall stops every further reset of the session, and the posttest record carries it for later suites (replay).
        #      Injected: the worker's management call sleeps longer than the bound.
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        $dR = Join-Path $tmp 'r2'; New-Item -ItemType Directory -Path $dR -Force | Out-Null; $jpR = Join-Path $dR 'fx_r2.journal_20270102_000000.jsonl'
        $r2 = & $mod { param($Start, $Jp)
            $script:AvbObserveSeconds = 2; $script:AvbManagementScript = 'Start-Sleep -Seconds 6; Get-AvbBaselineManagementInterfaces'
            try { $sw = [Diagnostics.Stopwatch]::StartNew(); $c = Get-AvbBaselineConditions -State (Get-AvbHilState); $ms = $sw.ElapsedMilliseconds }
            finally { $script:AvbObserveSeconds = 60; $script:AvbManagementScript = 'Get-AvbBaselineManagementInterfaces' }
            $rep = New-AvbTestReport -Program 'fx_r2' -JournalPath $Jp -Origin 'baseline'; $ssot = Get-AvbHilBaselineSsot; $ses = @{}
            $res = Invoke-AvbBaselineRestoration -Report $rep -Observe { Get-AvbHilState } -Classify { param($S) @(Get-AvbBaselinePredicates -State $S -Start $Start -Ssot $ssot -HostState @{ ServiceRunning = $true }) } `
                       -Reset { param($K, $A, $S) throw 'iso07: no reset expected' } -Session $ses -Conditions $c -Boundary 'fx_r2' -Extra ([ordered]@{ startReference = 'session iso07r2' })
            @{ C = $c; Ms = $ms; Dec = [string]$res.Decision.Decision; Att = @($res.Attempts).Count; Ses = [string]$ses['Unsettled'] } } $st0 $jpR
        & $drainObs
        $ptR = @(Get-Content -LiteralPath $jpR | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.kind -eq 'posttest' })[0]
        $ptRs = if ($ptR -and $ptR.PSObject.Properties['stalled']) { [string]$ptR.stalled } else { '' }
        $rmR = Restore-AvbRestorationMemory -Session @{} -Dir $dR -StartReference 'session iso07r2' -Before (Get-Date).ToUniversalTime().AddSeconds(1).ToString('o')
        Expect ([string]$r2.C['ManagementUnresolved'] -match 'did not return' -and [string]$r2.C['Stalled'] -match 'did not return' -and $r2.Ms -lt 5000 -and $r2.Dec -cne 'REQUIRED' -and $r2.Att -eq 0 -and
                $r2.Ses -match 'management' -and $ptRs -match 'management' -and [string]$rmR.Unsettled -match 'management') `
               "stalled management observation (conditions): $($r2.Ms) ms, unresolved '$($r2.C['ManagementUnresolved'])' stalled '$($r2.C['Stalled'])' decision $($r2.Dec) attempts $($r2.Att) session '$($r2.Ses)' posttest '$ptRs' replay '$($rmR.Unsettled)'"
        # (r3) the management observation immediately before sending does not return: the first adapter is not reset and its
        #      attempt is NOT settled; the second adapter is not reset either (7.6).
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        $cnd = & $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }
        & $mod { $script:AvbObserveSeconds = 2; $script:AvbManagementScript = 'Start-Sleep -Seconds 6; Get-AvbBaselineManagementInterfaces' }
        $jp = Join-Path $tmp 'r3.journal.jsonl'
        try { $res = & $restore $st0 $cnd $noHook $jp }
        finally { & $mod { $script:AvbObserveSeconds = 60; $script:AvbManagementScript = 'Get-AvbBaselineManagementInterfaces' } }
        & $drainObs; $at = @(& $attOf $jp); $pb = & $probs
        $md = if ($at.Count) { [string](@($at[0].steps) | Where-Object { $_.step -ceq 'management' } | Select-Object -First 1).detail } else { '' }
        Expect ($at.Count -eq 2 -and $at[0].settled -eq $false -and (& $stp $at[0]) -ceq 'identity=True,management=False' -and $md -match 'did not return' -and (& $stp $at[1]) -ceq 'unsettled=False' -and $pb.A -eq 22 -and $pb.C -eq 22) `
               "stalled management observation before sending: attempts $(($at | ForEach-Object { "[$(& $stp $_) settled=$($_.settled) $($_.nativeResult)]" }) -join ' ') problems A=$($pb.A) C=$($pb.C)"
        # (s) the boundary itself (Invoke-AvbBaselineBoundary) throws after a reset changed the adapter (PR #606 review
        #     r5116041574): here the classification of the final observation. The next test's reference must still be the
        #     state after the runner's reset, never the reference from before it (no false cleanup attribution).
        & $newSession; & $write 0; $st0 = & $mod { Get-AvbHilState }
        & $write 22; $stDis = & $mod { Get-AvbHilState }
        $jp = Join-Path $tmp 's.journal.jsonl'
        & $mod { param($S0, $SD, $Jp) $script:Suite = 'HardwareUnit'; $script:Configuration = 'Debug'; $script:HilSession = $null
                 $script:AvbBaselineSuiteStart = $S0; $script:HilBaseline = $SD; $script:journalFile = $Jp
                 $script:Iso07Pred = ${function:Get-AvbBaselinePredicates}; $script:Iso07PredCalls = 0
                 # Throws only once the reset has enabled the adapter again (state file), so the posttest and its P-b repeat pass.
                 function script:Get-AvbBaselinePredicates { $script:Iso07PredCalls++
                     if ([int](@((Get-Content -LiteralPath $env:AVB_TEST_ADAPTER_STATE_FILE -Raw | ConvertFrom-Json).adapters)[0].Problem) -eq 0) { throw 'iso07: classification of the final observation failed' }
                     & $script:Iso07Pred @args } } $st0 $stDis $jp
        $null = & $mod { Invoke-AvbBaselineBoundary -Display 'fx_throw' -TimedOut $false } 6>&1
        $sr = & $mod { param($SD) @{ Same = [object]::ReferenceEquals($script:HilBaseline, $SD); Ok = [bool]($script:HilBaseline -and $script:HilBaseline.Ok)
                                     Problem = [int](@($script:HilBaseline.Adapters)[0].Problem); Calls = $script:Iso07PredCalls } } $stDis
        & $mod { Set-Item -Path function:script:Get-AvbBaselinePredicates -Value $script:Iso07Pred; $script:journalFile = $null }
        Expect ($sr.Calls -ge 2 -and (& $sfProblem) -eq 0 -and -not $sr.Same -and $sr.Ok -and $sr.Problem -eq 0) "boundary threw after the reset: reference unchanged=$($sr.Same) ok=$($sr.Ok) problem=$($sr.Problem) (state file $(& $sfProblem)), classify calls $($sr.Calls)"

        # (s2) the same failure, and the handover observation of the finally does not return (PR #606 review r5121170830): the
        #      reference stays unobservable (the next check NOT_VERIFIED), the session stops every further reset, and the journal
        #      holds a baseline-final (handover, incomplete, stalled) that later suites replay. Injected: the classification of the
        #      final observation throws and sets a flag; with the flag the worker's call does not return within the bound.
        & $newSession; & $write 0; $st0 = & $mod { Get-AvbHilState }
        & $write 22; $stDis = & $mod { Get-AvbHilState }
        $dS = Join-Path $tmp 's2'; New-Item -ItemType Directory -Path $dS -Force | Out-Null; $jpS = Join-Path $dS 'fx_s2.journal_20270102_000000.jsonl'
        $flag = Join-Path $tmp 's2.stall'
        & $mod { param($S0, $SD, $Jp, $Fl) $script:Suite = 'HardwareUnit'; $script:Configuration = 'Debug'; $script:HilSession = $null
                 $script:AvbBaselineSuiteStart = $S0; $script:HilBaseline = $SD; $script:journalFile = $Jp; $script:HilBaselineMissing = ''
                 $script:AvbRestorationSession = @{}; $script:AvbObserveSeconds = 2; $script:Iso07Flag = $Fl
                 $script:AvbObserveScript = "param(`$PhcReads, `$Tas) if (Test-Path -LiteralPath '$Fl') { Start-Sleep -Seconds 6 }; Get-AvbHilState -PhcReads `$PhcReads -Tas:`$Tas"
                 $script:Iso07Pred = ${function:Get-AvbBaselinePredicates}
                 function script:Get-AvbBaselinePredicates {
                     if ([int](@((Get-Content -LiteralPath $env:AVB_TEST_ADAPTER_STATE_FILE -Raw | ConvertFrom-Json).adapters)[0].Problem) -eq 0) { [IO.File]::WriteAllText($script:Iso07Flag, ''); throw 'iso07: classification of the final observation failed' }
                     & $script:Iso07Pred @args } } $st0 $stDis $jpS $flag
        try { $null = & $mod { Invoke-AvbBaselineBoundary -Display 'fx_s2' -TimedOut $false } 6>&1 }
        finally { & $mod { Set-Item -Path function:script:Get-AvbBaselinePredicates -Value $script:Iso07Pred; $script:journalFile = $null; $script:AvbObserveSeconds = 60; $script:AvbObserveScript = $script:AvbObserveScriptDefault } }
        & $drainObs; Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue
        $s2 = & $mod { @{ Ses = [string]$script:AvbRestorationSession['Unsettled']; Ok = [bool]($script:HilBaseline -and $script:HilBaseline.Ok); Missing = [string]$script:HilBaselineMissing } }
        & $mod { $script:AvbRestorationSession = @{} }   # the session stop is meant to last the session: later cases start a new one
        $rS = @(Get-Content -LiteralPath $jpS | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
        $hoS = @($rS | Where-Object { $_.kind -eq 'baseline-final' -and $_.PSObject.Properties['handover'] })
        $ptS = @($rS | Where-Object { $_.kind -eq 'posttest' })[0]
        $rmS = Restore-AvbRestorationMemory -Session @{} -Dir $dS -StartReference ([string]$ptS.startReference) -Before (Get-Date).ToUniversalTime().AddSeconds(1).ToString('o')
        Expect ($s2.Ses -match 'handover observation after fx_s2 did not return' -and -not $s2.Ok -and $s2.Missing -match "after the runner's reset after fx_s2" -and $hoS.Count -eq 1 -and
                [string]$hoS[0].stalled -match 'did not return' -and [string]$hoS[0].incomplete -match 'boundary failed after a reset' -and [string]$hoS[0].classificationError -match 'classification' -and
                [string]$rmS.Unsettled -match 'did not return') "stalled handover after a failed boundary: session '$($s2.Ses)' ok=$($s2.Ok) missing '$($s2.Missing)' handover $($hoS.Count) $(ConvertTo-Json $hoS -Compress -Depth 2) replay '$($rmS.Unsettled)'"
        # (f2)/(f3) the handover observation (PR #606 review r5121170830): after an attempt whose final observation is not usable,
        #      the runner observes once more for the next test's reference. That observation is journaled (baseline-final, handover)
        #      and, when it does not return, stops every further reset of the session - live and, through the record, for later
        #      suites. After a final observation that itself did not return, no second one is started (its stall is recorded).
        & $write 0; $stF = & $mod { Get-AvbHilState }
        $dF = Join-Path $tmp 'f2'; New-Item -ItemType Directory -Path $dF -Force | Out-Null; $jpF = Join-Path $dF 'fx_f2.journal_20270102_000000.jsonl'
        $f2 = & $mod { param($S0, $Jp)
            $rep = New-AvbTestReport -Program 'fx_f2' -JournalPath $Jp -Origin 'baseline'; $ssot = Get-AvbHilBaselineSsot
            $cls = { param($S) @(Get-AvbBaselinePredicates -State $S -Start $S0 -Ssot $ssot -HostState @{ ServiceRunning = $true }) }
            Write-AvbBaselinePredicates -Report $rep -Kind 'posttest' -Predicates (& $cls $S0) -Extra ([ordered]@{ startReference = 'session iso07f2' })
            $ses = @{}; $script:HilBaselineMissing = ''; $script:AvbObserveSeconds = 2; $script:AvbObserveScript = 'param($PhcReads, $Tas) Start-Sleep -Seconds 6'
            try { Set-AvbBaselineReferenceAfterRestoration -Result ([pscustomobject]@{ Attempts = @(@{ Key = 'x' }); FinalState = @{ Ok = $false; Error = 'iso07: final not readable' } }) -Display 'fx_f2' -Report $rep -Session $ses -Classify $cls }
            finally { $script:AvbObserveSeconds = 60; $script:AvbObserveScript = $script:AvbObserveScriptDefault }
            @{ Ses = [string]$ses['Unsettled']; RefStalled = [string]$script:HilBaseline.Stalled; Missing = [string]$script:HilBaselineMissing } } $stF $jpF
        & $drainObs
        $rF = @(Get-Content -LiteralPath $jpF | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
        $hoF = @($rF | Where-Object { $_.kind -eq 'baseline-final' -and $_.PSObject.Properties['handover'] })
        $rmF = Restore-AvbRestorationMemory -Session @{} -Dir $dF -StartReference 'session iso07f2' -Before (Get-Date).ToUniversalTime().AddSeconds(1).ToString('o')
        Expect ($f2.Ses -match 'handover observation after fx_f2 did not return' -and $f2.RefStalled -and $f2.Missing -match "after the runner's reset after fx_f2" -and
                $hoF.Count -eq 1 -and [string]$hoF[0].stalled -match 'did not return' -and @($hoF[0].predicates).Count -ge 1 -and [string]$rmF.Unsettled -match 'did not return') `
               "stalled handover observation: session '$($f2.Ses)' ref stalled '$($f2.RefStalled)' missing '$($f2.Missing)' handover $($hoF.Count) $(ConvertTo-Json $hoF -Compress -Depth 2) replay '$($rmF.Unsettled)'"
        $jp3 = Join-Path $tmp 'fx_f3.journal.jsonl'
        $f3 = & $mod { param($Jp)
            $rep = New-AvbTestReport -Program 'fx_f3' -JournalPath $Jp -Origin 'baseline'; $ses = @{}
            $fs = @{ Ok = $false; Error = 'stalled'; Adapters = @(); ClockOk = $false; ClockError = 'stalled'; Clock = @(); Stalled = 'the observation did not return within 60000 ms' }
            Set-AvbBaselineReferenceAfterRestoration -Result ([pscustomobject]@{ Attempts = @(@{ Key = 'x' }); FinalState = $fs }) -Display 'fx_f3' -Report $rep -Session $ses -Classify { param($S) @() }
            @{ Same = [object]::ReferenceEquals($script:HilBaseline, $fs); Missing = [string]$script:HilBaselineMissing } } $jp3
        $n3 = if (Test-Path -LiteralPath $jp3) { @(Get-Content -LiteralPath $jp3 | Where-Object { $_.Trim() }).Count } else { 0 }
        Expect ($f3.Same -and $n3 -eq 0 -and $f3.Missing -match 'fx_f3') "after a stalled final: reference is the final state=$($f3.Same), records $n3, missing '$($f3.Missing)'"
        # (x)/(y) the journal cannot be written (PR #606 review r5118434359; injected by an exclusive handle on the journal file):
        #     before the decision is persisted no reset is sent; after a reset whose attempt was not persisted no further reset.
        #     Restoration stops with the reason; the observation after the reset that was sent is still taken.
        $lockJ = { param([string]$P) if (-not (Test-Path -LiteralPath $P)) { [IO.File]::WriteAllText($P, '') }; [IO.File]::Open($P, 'Open', 'ReadWrite', 'None') }
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        $jp = Join-Path $tmp 'x.journal.jsonl'; $h = & $lockJ $jp
        try { $res = & $restore $st0 (& $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }) $noHook $jp 6>$null } finally { $h.Dispose() }
        $pb = & $probs
        Expect ($pb.A -eq 22 -and $pb.C -eq 22 -and $res.PSObject.Properties['Stopped'] -and [string]$res.Stopped -match 'journal') "journal not writable from the start: problems A=$($pb.A) C=$($pb.C) stopped '$(if ($res.PSObject.Properties['Stopped']) { $res.Stopped })'"
        & $newSession; & $w2 0 0; $st0 = & $mod { Get-AvbHilState }
        & $w2 22 22
        $jp = Join-Path $tmp 'y.journal.jsonl'; $hy = @{ H = $null }
        $lockHook = { param($K) if (-not $hy.H) { $hy.H = & $lockJ $jp } }.GetNewClosure()
        try { $res = & $restore $st0 (& $mod { Get-AvbBaselineConditions -State (Get-AvbHilState) }) $lockHook $jp 6>$null } finally { if ($hy.H) { $hy.H.Dispose() } }
        $pb = & $probs
        Expect (($pb.A + $pb.C) -eq 22 -and @($res.Attempts).Count -ge 1 -and $res.PSObject.Properties['Stopped'] -and [string]$res.Stopped -match 'journal' -and $null -ne $res.FinalState) "journal not writable after the first reset: problems A=$($pb.A) C=$($pb.C) attempts $(@($res.Attempts).Count) stopped '$(if ($res.PSObject.Properties['Stopped']) { $res.Stopped })' final $($null -ne $res.FinalState)"

        # (q) the runner gives its bounded helper the timeout the sequence computed (total bound, r5121722983). The helper is
        #     replaced here (an edit of the state file); the observation worker is loaded before the sandbox flag is off.
        & $write 22; $st = & $mod { Get-AvbHilState }
        $fq = & $mod { param($K, $A, $S)
            $null = Invoke-AvbBoundedObservation -TimeoutMs 30000
            $script:Iso07Adm = [System.Collections.Generic.List[string]]::new()
            function script:Invoke-AvbAdapterAdminChange { param([string]$Name, [bool]$Enabled, [int]$TimeoutSeconds) $script:Iso07Adm.Add("$Enabled/$TimeoutSeconds"); Set-AvbSandboxAdapterAdmin -Name $Name -Enabled $Enabled }
            $script:IsSandbox = $false; $script:AvbResetTotalSeconds = 140   # 140 - (60 + 5) - 5 - 30: less than 60 s left for the disable
            try { $r = Invoke-AvbBaselineAdapterReset -Key $K -Adapter $A -State $S -Start $S } finally { $script:IsSandbox = $true; $script:AvbResetTotalSeconds = 180; Remove-Item Function:\Invoke-AvbAdapterAdminChange }
            @{ R = $r; Adm = @($script:Iso07Adm) } } '0x0007' $ad $st
        Expect ($fq.R.Ok -and @($fq.Adm).Count -eq 2 -and $fq.Adm[0] -match '^False/(3\d|40)$' -and $fq.Adm[1] -ceq 'True/60') "timeouts given to the helper: $(@($fq.Adm) -join ', ') $($fq.R.NativeResult)"

        # (t1)-(t3) the runner's own observations have the same bound (PR #606 review r5121722874): the #343 check after a test, the
        #     state before it, suite start and suite end. One that does not return gives control back at the bound; the item's cleanup
        #     is NOT_VERIFIED (nothing was compared, so no test is blamed), the reference stays, no further reset in the session, and
        #     the next boundary's posttest carries the stall to later suites. Tests are neither skipped nor bounded by this.
        $astT = [System.Management.Automation.Language.Parser]::ParseFile($lib, [ref]$null, [ref]$null)
        $direct = @($astT.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ieq 'Get-AvbHilState' }, $true) | ForEach-Object { $_.Extent.StartLineNumber })
        Expect ($direct.Count -eq 0) "unbounded observer calls in the runner, lines $($direct -join ', ')"
        & $write 0
        $t = & $mod {
            $script:Iso07Cl = [System.Collections.Generic.List[object]]::new(); $script:Iso07Fr = [System.Collections.Generic.List[string]]::new()
            function script:Add-AvbCleanupResult { param($Display, $Class, $Required, $Outcome, $Reason, $Observations, $Testcase, $Subject, [switch]$NoItem, $Incidents) $script:Iso07Cl.Add(@{ Outcome = $Outcome; Reason = $Reason; Observations = @($Observations) }) }
            function script:Add-HilFailureRecord { param($Display, $Status, $Stem, $Line) $script:Iso07Fr.Add($Line) }
            $script:HilBaseline = Get-AvbHilState; $ref = $script:HilBaseline
            $script:HilSettleSeconds = 10; $script:HilPhcReads = 1; $script:HilPhcTolerance = @{}; $script:HilPreTest = $null; $script:AvbItem = $null
            $script:AvbRestorationSession = @{}; $script:AvbObserveSeconds = 2; $script:AvbObserveScript = 'param($PhcReads, $Tas) Start-Sleep -Seconds 6'
            try {
                $sw = [Diagnostics.Stopwatch]::StartNew(); Invoke-HilPostTestCheck -Display 'fx_t2' -Class 'Mutating' -TimedOut $false -Output '' 6>$null; $ms = $sw.ElapsedMilliseconds
                $u2 = [string]$script:AvbRestorationSession['Unsettled']; $same = [object]::ReferenceEquals($script:HilBaseline, $ref)
                $cl = @($script:Iso07Cl); $script:Iso07Cl.Clear()
                Invoke-HilPostTestCheck -Display 'fx_t2r' -Class 'ReadOnly' -TimedOut $false -Output '' 6>$null; $clR = @($script:Iso07Cl)
            } finally { $script:AvbObserveSeconds = 60; $script:AvbObserveScript = $script:AvbObserveScriptDefault }
            @{ Ms = $ms; Unsettled = $u2; Same = $same; Cl = $cl; ClR = $clR } }
        Expect ($t.Ms -lt 5000 -and $t.Same -and $t.Unsettled -match 'fx_t2' -and $t.Unsettled -match 'did not return' -and @($t.Cl).Count -eq 1 -and @($t.Cl)[0].Outcome -ceq 'NOT_VERIFIED' -and
                [string]@($t.Cl)[0].Reason -match 'did not return' -and @($t.ClR).Count -eq 1 -and @($t.ClR)[0].Outcome -ceq 'NOT_VERIFIED') "stalled post-test check: $(ConvertTo-Json $t -Compress -Depth 4)"
        & $drainObs
        $jpT = Join-Path $tmp 'fx_t2b.journal.jsonl'; & $write 22
        & $mod { param($J, $S) $script:journalFile = $J; $script:AvbBaselineSuiteStart = $S; $script:HilSession = $null
                 try { Invoke-AvbBaselineBoundary -Display 'fx_t2b' -TimedOut $false 6>$null } finally { $script:journalFile = $null } } $jpT (& $mod { $script:HilBaseline })
        $recT = @(if (Test-Path -LiteralPath $jpT) { Get-Content -LiteralPath $jpT | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } })
        $ptT = @($recT | Where-Object { $_.kind -ceq 'posttest' }); $dcT = @($recT | Where-Object { $_.kind -ceq 'recovery-decision' })
        Expect ($ptT.Count -ge 1 -and $ptT[0].PSObject.Properties['stalled'] -and [string]$ptT[0].stalled -match 'fx_t2' -and $dcT.Count -eq 1 -and $dcT[0].decision -ceq 'NOT_POSSIBLE' -and (& $sfProblem) -eq 22) `
               "the stall in the next boundary: posttest stalled '$(if ($ptT.Count -and $ptT[0].PSObject.Properties['stalled']) { $ptT[0].stalled })' decision $(ConvertTo-Json $dcT -Compress -Depth 3) problem $(& $sfProblem)"
        & $write 0
        $t3 = & $mod {
            $script:Iso07Fr.Clear(); $script:AvbRestorationSession = @{}; $script:AvbObserveSeconds = 2; $script:AvbObserveScript = 'param($PhcReads, $Tas) Start-Sleep -Seconds 6'
            try { $sw = [Diagnostics.Stopwatch]::StartNew(); Invoke-HilBaseline 6>$null; $ms = $sw.ElapsedMilliseconds } finally { $script:AvbObserveSeconds = 60; $script:AvbObserveScript = $script:AvbObserveScriptDefault }
            @{ Ms = $ms; Unsettled = [string]$script:AvbRestorationSession['Unsettled']; Rows = @($script:Iso07Fr) } }
        & $drainObs
        Expect ($t3.Ms -lt 5000 -and $t3.Unsettled -match 'suite start' -and @($t3.Rows | Where-Object { $_ -match 'TC-INFRA-STATE-000' -and $_ -match 'did not return' }).Count -ge 1) "stalled suite start: $(ConvertTo-Json $t3 -Compress -Depth 4)"
        # (t4)-(t5) the first comparison shows a difference, a later settle observation does not return (PR #606 review r5122977519):
        #     the difference is kept in the cleanup record and, through the stall, in the next posttest; NOT_VERIFIED, not "never
        #     compared". (t5) the next item finds the same difference: it was there before it, so it is no cleanup failure of it.
        & $write 0; $fl4 = Join-Path $tmp 't4.flag'; Remove-Item -LiteralPath $fl4 -Force -ErrorAction SilentlyContinue
        $b4 = & $mod { Get-AvbHilState }; & $write 22
        $t4 = & $mod { param($B, $Fl)
            function script:Register-HilIncidents { param($Items, $Check, $Record, $Outcome) @() }
            $script:Iso07Cl.Clear(); $script:AvbRestorationSession = @{}; $script:AvbRunnerStalls = @(); $script:HilBaseline = $B; $script:HilSettleSeconds = 10; $script:AvbItem = $null; $script:HilPreTest = $null
            $script:AvbObserveSeconds = 2; $script:AvbObserveScript = "param(`$PhcReads, `$Tas) if (Test-Path -LiteralPath '$Fl') { Start-Sleep -Seconds 6 }; Set-Content -LiteralPath '$Fl' -Value x; Get-AvbHilState -PhcReads `$PhcReads -Tas:`$Tas"
            try { Invoke-HilPostTestCheck -Display 'fx_t4' -Class 'Mutating' -TimedOut $false -Output '' 6>$null } finally { $script:AvbObserveSeconds = 60; $script:AvbObserveScript = $script:AvbObserveScriptDefault }
            @{ Cl = @($script:Iso07Cl); Stalls = @($script:AvbRunnerStalls) } } $b4 $fl4
        & $drainObs
        $c4 = @($t4.Cl)[0]
        Expect (@($t4.Cl).Count -eq 1 -and $c4.Outcome -ceq 'NOT_VERIFIED' -and (@($c4.Observations) -join ';') -match 'Problem 0 -> 22' -and (@($c4.Observations) -join ';') -match 'AdminStatus Up -> Down' -and $c4.Reason -notmatch 'was not compared' -and
                (@($t4.Stalls) -join ';') -match 'Problem 0 -> 22') "difference before the stall: $(ConvertTo-Json $t4 -Compress -Depth 5)"
        $t5 = & $mod { $script:Iso07Cl.Clear(); $script:AvbRunnerStalls = @(); $script:HilSettleSeconds = 1
            Invoke-HilPostTestCheck -Display 'fx_t5' -Class 'Mutating' -TimedOut $false -Output '' 6>$null; $a = @($script:Iso07Cl); $script:Iso07Cl.Clear()
            $same = [int]@($script:HilBaseline.Adapters)[0].Problem; @{ Cl = $a; Ref = $same } }
        Expect (@($t5.Cl).Count -eq 1 -and @($t5.Cl)[0].Outcome -ceq 'NOT_VERIFIED' -and [string]@($t5.Cl)[0].Reason -match 'fx_t4' -and (@(@($t5.Cl)[0].Observations) -join ';') -match 'Problem 0 -> 22' -and $t5.Ref -eq 22) "the same difference at the next item: $(ConvertTo-Json $t5 -Compress -Depth 5)"
        # (t6) a difference of the next item itself is its own, as always.
        $b6 = & $mod { param($B) $script:HilBaseline = $B; $script:HilSettleSeconds = 1; $script:HilCarriedDiffs = @{ After = 'fx_t4'; Diffs = @('another difference') }; $script:Iso07Cl.Clear()
            Invoke-HilPostTestCheck -Display 'fx_t6' -Class 'Mutating' -TimedOut $false -Output '' 6>$null; $a = @($script:Iso07Cl); $script:Iso07Cl.Clear(); $script:HilCarriedDiffs = $null; $a } $b4
        # (t7) old and new together: FAILED for the new one, the old one named as not this item's. (t8) only old ones, but the test
        #     reported its own cleanup as failed: that report is not hidden.
        $b7 = & $mod { param($B) $script:HilSettleSeconds = 1; $script:Iso07Cl.Clear(); $d = @((Compare-AvbHilState $B (Get-AvbHilState)).Diffs); $old = @($d | Where-Object { $_ -match 'Problem' })
            $script:HilBaseline = $B; $script:HilCarriedDiffs = @{ After = 'fx_t4'; Diffs = $old }; Invoke-HilPostTestCheck -Display 'fx_t7' -Class 'Mutating' -TimedOut $false -Output '' 6>$null
            $script:HilBaseline = $B; $script:HilCarriedDiffs = @{ After = 'fx_t4'; Diffs = $d }; Invoke-HilPostTestCheck -Display 'fx_t8' -Class 'Mutating' -TimedOut $false -Output '[CLEANUP:FAILED] own report' 6>$null
            $a = @($script:Iso07Cl); $script:Iso07Cl.Clear(); $script:HilCarriedDiffs = $null; $a } $b4
        Expect (@($b7).Count -eq 2 -and $b7[0].Outcome -ceq 'FAILED' -and $b7[0].Reason -match 'already observed after fx_t4, not attributed to this item: [^;]*Problem 0 -> 22$' -and
                $b7[1].Outcome -ceq 'FAILED' -and $b7[1].Reason -match 'reported its own cleanup as failed' -and (@($b7[1].Observations) -join ';') -match 'own report') "old and new differences: $(ConvertTo-Json @($b7) -Compress -Depth 4)"
        Expect (@($b6).Count -eq 1 -and @($b6)[0].Outcome -ceq 'FAILED') "a new difference after a stall: $(ConvertTo-Json @($b6) -Compress -Depth 4)"
        & $mod { $script:AvbRestorationSession = @{}; $script:HilBaseline = $null; $script:HilBaselineMissing = '' }

        # (o1)-(o5) coordination with the #562 observer's recovery (#587 TC-ISOLATION-05, #583). It acts only under the same HIL
        #     machine lock, kind recovery. The real lock functions on a temporary lock file; no recovery is run, no network changed.
        $lkF = Join-Path $tmp 'hil.lock'
        & $write 22; $stO = & $mod { Get-AvbHilState }
        $o = & $mod { param($P, $A, $S)
            $script:AvbRestorationSession = @{}
            $fake = ${function:Test-AvbHilLockStillOwned}
            Set-Item -Path function:script:Test-AvbHilLockStillOwned -Value { Test-AvbHilLockHeld -Owner $script:HilLockAcquired -Path $script:HilLockPath }
            $script:HilLockPath = $P
            try {
                # (o1) the observer's recovery holds the lock: the decision is NOT_POSSIBLE and a reset sends nothing.
                $rec = Enter-AvbHilLock -Kind 'recovery' -Label 'iso07 observer recovery' -Path $P
                $script:HilLockAcquired = New-AvbHilLockOwner -Kind 'local' -Label 'iso07 suite'
                $c1 = Get-AvbBaselineConditions -State $S; $r1 = Invoke-AvbBaselineAdapterReset -Key '0x0007' -Adapter $A -State $S -Start $S
                $null = Exit-AvbHilLock -Owner $rec.Owner -Path $P
                # (o2) the suite holds it: the recovery cannot take it, and the reset is sent.
                $own = Enter-AvbHilLock -Kind 'local' -Label 'iso07 suite' -Path $P; $script:HilLockAcquired = $own.Owner
                $rec2 = Enter-AvbHilLock -Kind 'recovery' -Label 'iso07 observer recovery' -Path $P
                $c2 = Get-AvbBaselineConditions -State $S; $r2 = Invoke-AvbBaselineAdapterReset -Key '0x0007' -Adapter $A -State $S -Start $S
                $null = Exit-AvbHilLock -Owner $own.Owner -Path $P
            } finally { Set-Item -Path function:script:Test-AvbHilLockStillOwned -Value $fake; $script:HilLockAcquired = $null; Remove-Item -LiteralPath $P -Force -ErrorAction SilentlyContinue }
            @{ Rec = $rec.Ok; C1 = $c1.LockHeld; R1 = $r1; Own = $own.Ok; Rec2 = $rec2.Ok; C2 = $c2.LockHeld; R2 = $r2 } } $lkF $ad $stO
        $sent = { param($r) @(@($r.Steps) | Where-Object { $_.step -in 'disable', 'enable' }).Count }
        Expect ($o.Rec -and -not $o.C1 -and (& $sent $o.R1) -eq 0 -and -not $o.R1.Ok -and [string]$o.R1.NativeResult -match 'another owner \(recovery') "recovery holds the lock: held $($o.C1) $(ConvertTo-Json $o.R1 -Compress -Depth 4)"
        Expect ($o.Own -and -not $o.Rec2 -and $o.C2 -and (& $sent $o.R2) -eq 2 -and $o.R2.Ok) "the suite holds the lock: recovery acquired $($o.Rec2), held $($o.C2) $(ConvertTo-Json $o.R2 -Compress -Depth 4)"
        # (o3) the management adapter loses its role for a while (its route and connections are gone while it is down): it stays
        #      protected for the session, in the decision and immediately before sending. Another session starts without it.
        $lostM = @(@{ Index = 8; Source = 'default route 0.0.0.0/0'; Pnp = $iA; Hardware = $true })
        & $write 0 $iA $lostM
        $o3 = & $mod { $script:AvbRestorationSession = @{}; $c = Get-AvbBaselineConditions -State (Get-AvbHilState); @($c.ManagementKeys) }
        & $write 22 $iA @()
        $o3b = & $mod { param($A) $s = Get-AvbHilState; $c = Get-AvbBaselineConditions -State $s; @{ Keys = @($c.ManagementKeys); R = (Invoke-AvbBaselineAdapterReset -Key '0x0007' -Adapter $A -State $s -Start $s) } } $ad
        Expect ($o3 -contains $iA -and $o3b.Keys -contains $iA -and $o3b.Keys -contains '0x0007' -and (& $sent $o3b.R) -eq 0 -and [string]$o3b.R.NativeResult -match 'P-d' -and (& $sfProblem) -eq 22) "role lost: before $($o3 -join ',') after $($o3b.Keys -join ',') $($o3b.R.NativeResult)"
        # (o4) ... and for the next suite of the session: the suite-end record carries it, the replay restores it.
        $dO = Join-Path $tmp 'o4'; New-Item -ItemType Directory -Path $dO | Out-Null
        $o4 = & $mod { param($J, $D)
            $script:HilSession = [pscustomobject]@{ sessionId = 'O' }
            Write-AvbObservation -Report (New-AvbTestReport -Program 'last' -JournalPath $J -Origin 'executor') -Kind 'hardware' -Fields (Add-AvbSuiteEndState -Fields ([ordered]@{ kind = 'hardware'; phase = 'end'; adapters = @() }))
            $script:AvbRestorationSession = @{}; Start-Sleep -Milliseconds 30; $script:AvbRunStartedUtc = [datetime]::UtcNow.ToString('o')
            $n = @((Get-AvbBaselineConditions -State (Get-AvbHilState)).ManagementKeys)
            $null = Restore-AvbSessionRestorationMemory -Dir $D 6>&1
            $k = @((Get-AvbBaselineConditions -State (Get-AvbHilState)).ManagementKeys); $script:HilSession = $null; $script:AvbRestorationSession = @{}
            @{ New = $n; Replayed = $k } } (Join-Path $dO 'last.journal_20270101_000000.jsonl') $dO
        Expect (@($o4.New).Count -eq 0 -and $o4.Replayed -contains $iA) "next suite: without the session $(@($o4.New) -join ','), with it $(@($o4.Replayed) -join ',')"
        # (o5) the role at the suite start counts too, before any boundary.
        & $write 0 $iA $lostM
        $null = & $mod { $script:AvbRestorationSession = @{}; Get-AvbSessionManagement -State (Get-AvbHilState) -When 'the suite start' }
        & $write 22 $iA @()
        $o5 = & $mod { $k = @((Get-AvbBaselineConditions -State (Get-AvbHilState)).ManagementKeys); $script:AvbRestorationSession = @{}; $k }
        $init = @($astT.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -ieq 'Get-AvbSessionManagement' -and $n.Extent.Text -match 'the suite start' }, $true))
        Expect ($o5 -contains $iA -and $init.Count -eq 1) "role at the suite start: $(@($o5) -join ','), start query in the runner: $($init.Count)"

        # (g) static: the runner has no other reset path.
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($lib, [ref]$null, [ref]$null)
        $cmds = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
        $fnOf = { param($n) $p = $n.Parent; while ($p -and $p -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $p = $p.Parent }; if ($p) { $p.Name } else { '' } }
        $at = { param([string]$Name) @($cmds | Where-Object { $_.GetCommandName() -ieq $Name } | ForEach-Object { & $fnOf $_ }) }
        $adm = & $at 'Invoke-AvbAdapterAdminChange'; $rst = & $at 'Invoke-AvbBaselineAdapterReset'; $seq = & $at 'Invoke-AvbAdapterResetSequence'
        $raw = @($cmds | Where-Object { $_.GetCommandName() -match '^(Disable|Enable|Restart|Set)-NetAdapter' })
        $old = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-AvbBaselineManagementKeys' }, $true))
        Expect ((($adm | Select-Object -Unique) -join ',') -ceq 'Invoke-AvbBaselineAdapterReset' -and (($rst | Select-Object -Unique) -join ',') -ceq 'Invoke-AvbBaselineBoundary' -and
                (($seq | Select-Object -Unique) -join ',') -ceq 'Invoke-AvbBaselineAdapterReset' -and $raw.Count -eq 0 -and $old.Count -eq 0) `
               "reset paths (static): admin change in [$($adm -join ',')], reset in [$($rst -join ',')], sequence in [$($seq -join ',')], adapter cmdlets $($raw.Count), old management lookup $($old.Count)"
    } finally {
        $env:AVB_TEST_ADAPTER_STATE_FILE = $oldSf
        Remove-Module -Name AvbIso07 -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# TC-ISOLATION-04-PROCESS-TREE: the end of a test's process tree at the boundary, with the runner's own functions (setup as in
# TC-ISOLATION-05-RUNNER).
Invoke-Case 'TC-ISOLATION-04-PROCESS-TREE' 'process tree after a normal exit, a timeout and an exited launcher: survivors, ownership and attribution; no reset while quiescence is not established; the service state read per classification' {
    . $IsoRunnerSetup
    try {
        # (v)/(w)/(v2)/(v3)/(v4) process ownership (PR #606 reviews r5116041401, r5118331111; design 7.6): the test process starts
        #     through the runner's executor (Invoke-AvbTestProcess), in the job the runner joined before its first test, so every
        #     process it creates is the job's from its creation - also a worker whose launcher exited before it (test -> launcher
        #     -> worker). After a normal exit the boundary asks the job, not the parent chain: a surviving process means the tree
        #     has not ended (7.6, B11), no reset, nothing killed; it is a live operation for later items and, through the posttest
        #     record, for the next suite (replayed, re-checked by PID and start time). Ownership not established, or the job not
        #     readable: quiescence unknown, no reset, the reason recorded. The test: cmd.exe; the survivor: ping.exe (killed here).
        & $mod { if (Get-Command Initialize-AvbProcessOwnership -ErrorAction SilentlyContinue) { $null = Initialize-AvbProcessOwnership } }
        $tree = { param([string]$Mode, [string]$Name, $Job = $null, [switch]$BreakQuery, [switch]$Foreign)
            & $write 0; $s0 = & $mod { Get-AvbHilState }; & $write 22
            $t0 = (Get-Date).ToUniversalTime()
            # PR #606 review r5121722952: a ping.exe of someone else, started during the case and outside the fixture's job (WMI
            # creates it, not this process), is neither evidence of the case nor the fixture's to kill.
            $fpid = 0
            if ($Foreign) { $fc = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = 'ping.exe -n 60 127.0.0.1' }
                            if ($fc.ReturnValue -ne 0) { throw "foreign ping not started: $($fc.ReturnValue)" }; $fpid = [int]$fc.ProcessId }
            $arg = switch ($Mode) { 'child' { '/c start "" /b ping.exe -n 40 127.0.0.1' } 'chain' { '/c start "" /b cmd.exe /c start "" /b ping.exe -n 40 127.0.0.1' } default { '/c exit 0' } }
            $dT = Join-Path $tmp $Name; New-Item -ItemType Directory -Path $dT -Force | Out-Null
            $jpT = Join-Path $dT "$Name.journal_20270101_000000.jsonl"
            $saved = & $mod { $script:AvbProcJob }
            if ($Job) { & $mod { param($J) $script:AvbProcJob = $J } $Job }
            $rv = & $mod { param($A) Invoke-AvbTestProcess -Path 'cmd.exe' -ArgumentText $A -TimeoutSeconds 30 -OutEofMs 1500 -ErrEofMs 500 } $arg
            Start-Sleep -Milliseconds 1500   # 'chain': the launcher has started the worker and exited
            if ($BreakQuery) { & $mod { $script:AvbProcJob = @{ Ok = $true; Handle = [IntPtr]::Zero; Error = '' } } }
            & $mod { param($S0, $Jp, $R, [string]$T) $script:AvbBaselineSuiteStart = $S0; $script:HilBaseline = $S0; $script:journalFile = $Jp
                     $script:run = $R; $script:AvbItem = @{ StartedUtc = $T } } $s0 $jpT $rv $t0.ToString('o')
            $null = & $mod { param($N) Invoke-AvbBaselineBoundary -Display $N -TimedOut $false } $Name 6>&1
            & $mod { param($J) $script:AvbProcJob = $J } $saved
            # Later items (PR #606 review r5118331011): the surviving process is a live operation for them while it runs.
            $live = & $mod { $script:journalFile = $null; $script:run = $null; $script:AvbItem = $null; $c = Get-AvbHilLiveConflict 6>$null; [pscustomobject]@{ Ops = @($script:HilLiveOps).Count; Conflict = [string]$c } }
            & $mod { $script:HilLiveOps = @() }
            $recs = @(Get-Content -LiteralPath $jpT | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
            $pt0 = @($recs | Where-Object { $_.kind -eq 'posttest' })[0]
            # The next suite (PR #606 review r5118434306): the replay of this journal gives the survivors back; re-checked while they run.
            $rm = Restore-AvbRestorationMemory -Session @{} -Dir $dT -StartReference ([string]$pt0.startReference) -Before (Get-Date).ToUniversalTime().AddSeconds(1).ToString('o')
            $re = & $mod { param($L) $script:HilLiveOps = @($L); $c = Get-AvbHilLiveConflict 6>$null; [string]$c } @($rm.Live)
            # Only the fixture's own processes (PR #606 review r5121722952): members of the job this test process joined, so
            # every one is a descendant of this test; a ping.exe of anyone else is neither counted nor killed.
            $own7 = @(& $mod { $j = $script:AvbProcJob; if ($j -and $j.Ok -and $j.Handle -ne [IntPtr]::Zero) { @([AvbProcessJob]::Members($j.Handle)) } else { throw "fixture job not available: $($j.Error)" } })
            $pings = @(Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" -ErrorAction SilentlyContinue | Where-Object { $own7 -contains [int]$_.ProcessId -and $_.CreationDate -and $_.CreationDate.ToUniversalTime() -ge $t0 })
            foreach ($k in $pings) { Stop-Process -Id ([int]$k.ProcessId) -Force -ErrorAction SilentlyContinue }
            # The waiting process object is disposed: an exited process with an open handle stays listed without a readable start
            # time, which the live-operation check rightly reports as still running (seen 2027-01-02 as a timing failure of (v)).
            foreach ($k in $pings) { try { $gp = Get-Process -Id ([int]$k.ProcessId) -ErrorAction Stop; try { $null = $gp.WaitForExit(5000) } finally { $gp.Dispose() } } catch { } }
            $after = & $mod { $c = Get-AvbHilLiveConflict 6>$null; $script:HilLiveOps = @(); [string]$c }
            $fAlive = $false; $fCounted = $false
            if ($fpid) { $fp = Get-Process -Id $fpid -ErrorAction SilentlyContinue; $fAlive = [bool]$fp; $fCounted = @($pings | Where-Object { [int]$_.ProcessId -eq $fpid }).Count -gt 0
                         if ($fp) { Stop-Process -Id $fpid -Force -ErrorAction SilentlyContinue; try { $null = $fp.WaitForExit(5000) } finally { $fp.Dispose() } } }
            $dec = @($recs | Where-Object { $_.kind -eq 'recovery-decision' })[0]
            $ptSv = @(if ($pt0.PSObject.Properties['survivors']) { @($pt0.survivors) })
            $b11 = @(@(@($recs | Where-Object { $_.kind -eq 'posttest' })[-1].predicates) | Where-Object { $_.id -eq 'B11-TEST-RESOURCES' })[0]
            $own = if ($rv.PSObject.Properties['Ownership']) { $rv.Ownership } else { $null }
            [pscustomobject]@{ Problem = (& $sfProblem); Kids = $pings.Count; Own = $own; Live = $live; PtSurvivors = @($ptSv | ForEach-Object { "$($_.name) $($_.pid) $($_.startTimeUtc)" })
                               Replayed = @($rm.Live).Count; Recheck = $re; After = $after; Decision = [string]$dec.decision; Reason = [string]$dec.reason; B11 = [string]$b11.observed
                               ForeignPid = $fpid; ForeignAlive = $fAlive; ForeignCounted = $fCounted } }
        $tx = { param($x) "kids $($x.Kids) problem $($x.Problem) decision $($x.Decision) ($($x.Reason)) B11 '$($x.B11)' own $(ConvertTo-Json $x.Own -Compress) live $($x.Live.Ops) '$($x.Live.Conflict)' survivors '$(@($x.PtSurvivors) -join '; ')' replayed $($x.Replayed) recheck '$($x.Recheck)' after '$($x.After)'" }
        & $mod { $script:HilLiveOps = @() }
        # (w) no process left: ownership established for the test from its creation, the tree end observed, the reset goes ahead.
        $w = & $tree 'none' 'fx_nochild'
        Expect ($w.Own -and $w.Own.Ok -eq $true -and $w.Kids -eq 0 -and $w.Problem -eq 0 -and $w.Decision -ceq 'REQUIRED' -and $w.B11 -notmatch 'process tree end not observed|did not end' -and
                @($w.PtSurvivors).Count -eq 0 -and $w.Live.Ops -eq 0 -and -not $w.Live.Conflict) "no child after a normal exit: $(& $tx $w)"
        # (v) a child still running after the test's normal exit.
        $v = & $tree 'child' 'fx_child' -Foreign
        Expect ($v.ForeignPid -gt 0 -and $v.ForeignAlive -and -not $v.ForeignCounted) "(v) a foreign ping outside the fixture's job: pid $($v.ForeignPid) alive after the fixture's clean-up $($v.ForeignAlive), counted $($v.ForeignCounted)"
        Expect ($v.Kids -ge 1 -and $v.Problem -eq 22 -and $v.Decision -ceq 'NOT_POSSIBLE' -and $v.Reason -match 'process tree has not ended' -and $v.B11 -match 'did not end' -and
                $v.Live.Conflict -match 'ping' -and $v.Live.Conflict -match 'fx_child' -and -not $v.After -and @($v.PtSurvivors | Where-Object { $_ -match '^PING\.EXE \d+ \d{4}-' }).Count -ge 1) "child still running after a normal exit: $(& $tx $v)"
        # (v2) test -> launcher -> worker, both ancestors exited before the worker: the worker's parent chain no longer reaches the
        #      test, so its invocation is uncertain (operator 2027-01-02: never attributed by its creation time alone). It is a live
        #      competing operation all the same - no reset - and the test's tree end is not verified (B11 "process tree end not
        #      observed" with the reason), not "did not end". The next suite gets it back from the posttest record, re-checked while
        #      it runs and dropped once it has ended.
        $v2 = & $tree 'chain' 'fx_chain' -Foreign
        Expect ($v2.ForeignPid -gt 0 -and $v2.ForeignAlive -and -not $v2.ForeignCounted) "(v2) a foreign ping outside the fixture's job: pid $($v2.ForeignPid) alive after the fixture's clean-up $($v2.ForeignAlive), counted $($v2.ForeignCounted)"
        Expect ($v2.Kids -ge 1 -and $v2.Problem -eq 22 -and $v2.Decision -ceq 'NOT_POSSIBLE' -and $v2.Reason -match 'live competing operation' -and $v2.Reason -notmatch 'process tree has not ended' -and
                $v2.B11 -match 'process tree end not observed' -and $v2.B11 -match 'not traceable' -and $v2.B11 -notmatch 'did not end' -and $v2.Live.Conflict -match 'uncertain' -and
                $v2.Live.Conflict -match 'ping' -and @($v2.PtSurvivors | Where-Object { $_ -match '^PING\.EXE \d+ \d{4}-' }).Count -ge 1 -and
                $v2.Replayed -ge 1 -and $v2.Recheck -match 'ping' -and -not $v2.After) "worker of an exited launcher: $(& $tx $v2)"
        # (v5) a survivor of an earlier test starts a new process during the next test (operator 2027-01-02): that process's chain
        #      leads to the earlier survivor, so it is not the next test's - a live competing operation of the earlier operation (no
        #      reset), never the next test's unfinished tree. fx_seed leaves a cmd.exe that runs one ping and then a second one;
        #      fx_next runs while the second ping starts. Killed here afterwards (the job's members started by this case).
        & $mod { $script:HilLiveOps = @() }
        & $write 0; $s5 = & $mod { Get-AvbHilState }
        $d5 = Join-Path $tmp 'v5'; New-Item -ItemType Directory -Path $d5 -Force | Out-Null
        $t5 = (Get-Date).ToUniversalTime()
        $one = { param([string]$N, [string]$A)
            $jpN = Join-Path $d5 "$N.journal_20270102_000000.jsonl"; $tN = (Get-Date).ToUniversalTime().ToString('o')
            $rvN = & $mod { param($A) Invoke-AvbTestProcess -Path 'cmd.exe' -ArgumentText $A -TimeoutSeconds 30 -OutEofMs 1000 -ErrEofMs 300 } $A
            & $mod { param($S0, $Jp, $R, [string]$T) $script:AvbBaselineSuiteStart = $S0; $script:HilBaseline = $S0; $script:journalFile = $Jp; $script:run = $R; $script:AvbItem = @{ StartedUtc = $T } } $s5 $jpN $rvN $tN
            $null = & $mod { param($N) Invoke-AvbBaselineBoundary -Display $N -TimedOut $false } $N 6>&1
            & $mod { $script:journalFile = $null; $script:run = $null; $script:AvbItem = $null }
            $rr = @(Get-Content -LiteralPath $jpN | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
            $ptN = @($rr | Where-Object { $_.kind -eq 'posttest' })[0]
            [pscustomobject]@{ B11 = [string](@(@($ptN.predicates) | Where-Object { $_.id -eq 'B11-TEST-RESOURCES' })[0]).observed
                               Surv = @(if ($ptN.PSObject.Properties['survivors']) { @($ptN.survivors | ForEach-Object { "$($_.name)/$(if ($_.PSObject.Properties['ownership']) { $_.ownership })" }) }) } }
        try {
            $seed = & $one 'fx_seed' '/c start "" /b cmd.exe /c "ping.exe -n 6 127.0.0.1 >nul & ping.exe -n 40 127.0.0.1 >nul"'
            $next = & $one 'fx_next' '/c ping.exe -n 7 127.0.0.1 >nul'
            $lc = & $mod { [string](Get-AvbHilLiveConflict 6>$null) }
        } finally {
            & $mod { param($T) $j = $script:AvbProcJob
                     if ($j -and $j.Ok -and $j.Handle -ne [IntPtr]::Zero) { foreach ($m in @([AvbProcessJob]::Members($j.Handle) | Where-Object { $_ -ne $PID })) {
                         $p = Get-Process -Id $m -ErrorAction SilentlyContinue; if ($p -and $p.StartTime.ToUniversalTime() -ge $T) { Stop-Process -Id $m -Force -ErrorAction SilentlyContinue } } }
                     $script:HilLiveOps = @() } $t5 }
        Expect ($seed.B11 -match 'did not end' -and @($seed.Surv | Where-Object { $_ -match '^cmd\.exe/invocation$' }).Count -ge 1) "the seed's own survivor: B11 '$($seed.B11)' survivors $(@($seed.Surv) -join ', ')"
        Expect ($next.B11 -notmatch 'did not end|process tree end not observed' -and @($next.Surv | Where-Object { $_ -match '^PING\.EXE/earlier$' }).Count -eq 1 -and $lc -match 'PING' -and $lc -match 'earlier') `
               "a process of the seed's survivor started during the next test: B11 '$($next.B11)' survivors $(@($next.Surv) -join ', ') conflict '$lc'"
        # (v3) ownership not established (the job could not be joined): quiescence unknown, no reset, the reason recorded.
        $v3 = & $tree 'none' 'fx_noown' @{ Ok = $false; Handle = [IntPtr]::Zero; Error = 'injected: AssignProcessToJobObject failed' }
        Expect ($v3.Own -and $v3.Own.Ok -eq $false -and $v3.Problem -eq 22 -and $v3.Decision -ceq 'NOT_POSSIBLE' -and $v3.Reason -match 'not owned' -and $v3.Reason -match 'injected') "ownership not established: $(& $tx $v3)"
        # (v4) the job cannot be read at the boundary: the tree end is not observable, no reset.
        $v4 = & $tree 'none' 'fx_noquery' -BreakQuery
        Expect ($v4.Problem -eq 22 -and $v4.Decision -ceq 'NOT_POSSIBLE' -and $v4.Reason -match 'not observable') "job not readable: $(& $tx $v4)"
        # (m1)-(m3) the job's membership during the census (PR #606 review r5121170842): the members are read before and after the
        #      process census. A member that appeared between the two reads (a launcher of the first read created a worker and
        #      exited), or a member without process metadata, means quiescence is not verified; a member that merely exited between
        #      the reads is a normal census. Injected: both reads and the census (AvbJobMembersProbe, AvbProcessCensus).
        $census = { param([int[]]$First, [int[]]$Second, [object[]]$Rows)
            & $mod { param($F, $S2, $R)
                $sv = @{ J = $script:AvbProcJob; M = $script:AvbJobMembersProbe; C = $script:AvbProcessCensus }
                $q = [System.Collections.Generic.Queue[object]]::new(); $q.Enqueue(@($F)); $q.Enqueue(@($S2))
                $script:AvbProcJob = @{ Ok = $true; Handle = [IntPtr]1; Error = '' }
                $script:AvbJobMembersProbe = { param($H) if ($q.Count) { $q.Dequeue() } else { @() } }.GetNewClosure()
                $script:AvbProcessCensus = { $R }.GetNewClosure()
                try { Get-AvbOwnedSurvivors -NotBefore ([datetime]::UtcNow.AddMinutes(-5)) -RootPid 1 }
                finally { $script:AvbProcJob = $sv.J; $script:AvbJobMembersProbe = $sv.M; $script:AvbProcessCensus = $sv.C } } $First $Second $Rows }
        $now = [datetime]::Now
        $row = { param([int]$Id, [int]$Parent, [string]$N) [pscustomobject]@{ ProcessId = $Id; ParentProcessId = $Parent; CreationDate = $now; Name = $N } }
        $m1 = & $census @(101) @(202) @((& $row 202 101 'worker.exe'))
        Expect ($m1.Ok -eq $false -and [string]$m1.Error -match 'membership changed' -and [string]$m1.Error -match '202') "worker of a launcher that exited during the census: $(ConvertTo-Json $m1 -Compress -Depth 3)"
        $m2 = & $census @(101) @(101) @()
        Expect ($m2.Ok -eq $false -and [string]$m2.Error -match 'without process metadata' -and [string]$m2.Error -match '101') "member without metadata: $(ConvertTo-Json $m2 -Compress -Depth 3)"
        $m3 = & $census @(101, 102) @(101) @((& $row 101 1 'child.exe'))
        Expect ($m3.Ok -eq $true -and @($m3.Alive).Count -eq 1 -and @($m3.Alive)[0] -eq 101) "member that exited between the reads: $(ConvertTo-Json $m3 -Compress -Depth 3)"
        # (y1)-(y4) current job membership right before an operation that needs exclusive hardware (PR #606 review r5122977466): the
        #      helper the boundary recorded starts a worker and exits; no record names the worker. The dispatch check of the next
        #      non-ReadOnly item and the last check before a reset read the job again and find it. #458: only a process that runs NOW
        #      is a conflict - with the worker gone nothing blocks, and a census that fails blocks no test (it does block a reset).
        $t0y = (Get-Date).ToUniversalTime(); & $write 0; $s0 = & $mod { Get-AvbHilState }; & $write 22; $stY = & $mod { Get-AvbHilState }
        $jy = Join-Path $tmp 'fx_y.journal.jsonl'
        $y = & $mod { param($J, $S0, $A, $S)
            $script:AvbRestorationSession = @{}; $script:HilLiveOps = @(); $script:HilBaseline = $S0; $script:AvbBaselineSuiteStart = $S0; $script:HilSession = $null
            $script:AvbItem = [pscustomobject]@{ StartedUtc = [datetime]::UtcNow.ToString('o'); Termination = $null }
            $script:run = Invoke-AvbTestProcess -Path 'cmd.exe' -ArgumentText '/c start "" /b cmd.exe /c "ping.exe -n 4 127.0.0.1 >nul & start "" /b ping.exe -n 80 127.0.0.1"' -TimeoutSeconds 30 -OutEofMs 1000 -ErrEofMs 300
            $script:journalFile = $J
            try { Invoke-AvbBaselineBoundary -Display 'fx_y' -TimedOut $false 6>$null } finally { $script:journalFile = $null }
            $script:run = $null; $script:AvbItem = $null
            $rec = @($script:HilLiveOps | ForEach-Object { [int]$_.pid }); Start-Sleep -Milliseconds 4500
            $c = [string](Get-AvbHilLiveConflict 6>$null); $now = @($script:HilLiveOps | ForEach-Object { [int]$_.pid })
            $script:HilLiveOps = @(); $r = Invoke-AvbBaselineAdapterReset -Key '0x0007' -Adapter $A -State $S -Start $S
            @{ Rec = $rec; Conflict = $c; New = @($now | Where-Object { $rec -notcontains $_ }); R = $r } } $jy $s0 $ad $stY
        Expect (@($y.Rec).Count -ge 1 -and @($y.New).Count -ge 1 -and $y.Conflict -match 'PING' -and $y.Conflict -match 'still running') "(y1) worker of a recorded helper, dispatch check: $(ConvertTo-Json @{ Rec = $y.Rec; New = $y.New; C = $y.Conflict } -Compress)"
        Expect (-not $y.R.Ok -and @(@($y.R.Steps) | Where-Object { $_.step -in 'disable', 'enable' }).Count -eq 0 -and [string]$y.R.NativeResult -match 'PING' -and (& $sfProblem) -eq 22) "(y2) the same before a reset: $($y.R.NativeResult)"
        # (y6)-(y7) the process census of that check has the bound of the other observations. (y6) before a reset: what is left of the
        #      checks' share (here 5 s in total); a census that does not return sends nothing and is a stall, so the session stops
        #      further resets, as for the identity and the management query. (y7) before a test: no block (#458), no hang.
        $drainObs = { & $mod { $a = Get-Variable -Name AvbObserveAbandoned -Scope Script -ValueOnly -ErrorAction SilentlyContinue; if ($a) { $null = $a.Handle.AsyncWaitHandle.WaitOne(60000) } } }
        $y6 = & $mod { param($A, $S) $sv = $script:AvbProcessCensus; $tt = $script:AvbResetTotalSeconds; $script:AvbResetTotalSeconds = 135; $script:AvbProcessCensus = { Start-Sleep -Seconds 12; @() }
            try { $sw = [Diagnostics.Stopwatch]::StartNew(); $r = Invoke-AvbBaselineAdapterReset -Key '0x0007' -Adapter $A -State $S -Start $S; @{ R = $r; Ms = $sw.ElapsedMilliseconds } } finally { $script:AvbProcessCensus = $sv; $script:AvbResetTotalSeconds = $tt } } $ad $stY
        & $drainObs
        Expect ($y6.Ms -lt 8000 -and -not $y6.R.Ok -and -not $y6.R.Settled -and [string]$y6.R.Stalled -match 'did not return within' -and @(@($y6.R.Steps) | Where-Object { $_.step -in 'disable', 'enable' }).Count -eq 0 -and (& $sfProblem) -eq 22) "(y6) census without return before a reset: $($y6.Ms) ms, settled=$($y6.R.Settled), $($y6.R.NativeResult)"
        $y7 = & $mod { $sv = $script:AvbProcessCensus; $script:AvbProcessCensus = { Start-Sleep -Seconds 7; @() }; $script:AvbObserveSeconds = 2; $script:HilLiveOps = @()
            try { $sw = [Diagnostics.Stopwatch]::StartNew(); $c = [string](Get-AvbHilLiveConflict 6>$null); @{ C = $c; Ms = $sw.ElapsedMilliseconds } } finally { $script:AvbProcessCensus = $sv; $script:AvbObserveSeconds = 60 } }
        & $drainObs
        Expect (-not $y7.C -and $y7.Ms -lt 4500) "(y7) census without return before a test: '$($y7.C)' $($y7.Ms) ms"
        & $mod { param($T) foreach ($m in @([AvbProcessJob]::Members($script:AvbProcJob.Handle) | Where-Object { $_ -ne $PID })) {
                     $p = Get-Process -Id $m -ErrorAction SilentlyContinue; if ($p) { try { if ($p.StartTime.ToUniversalTime() -ge $T) { Stop-Process -Id $m -Force -ErrorAction SilentlyContinue; $null = $p.WaitForExit(5000) } } finally { $p.Dispose() } } } } $t0y
        # (y5) the lock is still read after the job: nothing can be lost between it and the disable.
        $src = & $mod { ${function:Invoke-AvbBaselineAdapterReset}.ToString() }; $ex = [regex]::Match($src, '(?s)\$exclusive = \{.*?Test-AvbHilLockStillOwned \}').Value
        Expect ($ex -and $ex.IndexOf('Update-AvbHilLiveOps') -lt $ex.IndexOf('Test-AvbHilLockStillOwned')) "(y5) order of the last checks: $ex"
        $y3 = & $mod { $script:AvbCleanup = @(@{ outcome = 'FAILED' }); [string](Get-AvbHilLiveConflict 6>$null) }
        Expect (-not $y3) "(y3) no process left, an earlier cleanup failed: '$y3'"
        $y4 = & $mod { param($A, $S) $sv = $script:AvbJobMembersProbe; $script:AvbJobMembersProbe = { throw 'injected: members not readable' }
            try { @{ C = [string](Get-AvbHilLiveConflict 6>$null); R = (Invoke-AvbBaselineAdapterReset -Key '0x0007' -Adapter $A -State $S -Start $S) } } finally { $script:AvbJobMembersProbe = $sv; $script:HilLiveOps = @() } } $ad $stY
        Expect (-not $y4.C -and -not $y4.R.Ok -and [string]$y4.R.NativeResult -match 'not readable' -and (& $sfProblem) -eq 22) "(y4) census failed: dispatch '$($y4.C)' reset $($y4.R.NativeResult)"

        # (w1)-(w4) the suite-end census (PR #606 review r5121722943): a test leaves a helper running, its boundary records it; the
        #      helper then starts a worker and exits. The suite end reads the runner's job once more and finds the worker, which no
        #      posttest names; the next suite (a new runner, another job) sends no reset. With an empty job it does.
        $suite = { param([string]$Name, [string]$A, [int]$WaitMs)
            $d = Join-Path $tmp $Name; New-Item -ItemType Directory -Path $d | Out-Null; $t0 = (Get-Date).ToUniversalTime()
            & $write 0; $s0 = & $mod { Get-AvbHilState }
            $o = & $mod { param($A, $J, $S0, $N, $W)
                $script:AvbRestorationSession = @{}; $script:HilLiveOps = @(); $script:HilBaseline = $S0; $script:HilSession = [pscustomobject]@{ sessionId = 'W'; baseline = $S0 }; $script:AvbBaselineSuiteStart = $S0
                $script:AvbItem = [pscustomobject]@{ StartedUtc = [datetime]::UtcNow.ToString('o'); Termination = $null }
                $script:run = Invoke-AvbTestProcess -Path 'cmd.exe' -ArgumentText $A -TimeoutSeconds 30 -OutEofMs 1000 -ErrEofMs 300
                $script:journalFile = $J
                try { Invoke-AvbBaselineBoundary -Display $N -TimedOut $false 6>$null } finally { $script:journalFile = $null }
                $rep = New-AvbTestReport -Program $N -JournalPath $J -Origin 'executor'
                Start-Sleep -Milliseconds $W
                $f = Add-AvbSuiteEndState -Fields ([ordered]@{ kind = 'hardware'; phase = 'end'; adapters = @() }); Write-AvbObservation -Report $rep -Kind 'hardware' -Fields $f
                $f } $A (Join-Path $d "$Name.journal_20270101_000000.jsonl") $s0 $Name $WaitMs
            Start-Sleep -Milliseconds 50; & $write 22
            $n = & $mod { param($D, $J)
                $script:AvbRunStartedUtc = [datetime]::UtcNow.ToString('o'); $script:AvbRestorationSession = @{}; $script:HilLiveOps = @(); $script:AvbItem = $null; $script:run = $null
                $null = Restore-AvbSessionRestorationMemory -Dir $D 6>&1
                $script:HilLiveOps = @()   # as if every recorded process had ended: only the quiescence evidence decides
                $script:journalFile = $J
                try { Invoke-AvbBaselineBoundary -Display 'fx_next' -TimedOut $false 6>$null } finally { $script:journalFile = $null }
                [string]$script:AvbRestorationSession['Quiescence'] } $d (Join-Path $tmp "$Name.next.jsonl")
            $dc = @(Get-Content -LiteralPath (Join-Path $tmp "$Name.next.jsonl") | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.kind -ceq 'recovery-decision' }) | Select-Object -First 1
            $r = [pscustomobject]@{ Fields = $o; Quiescence = $n; Decision = [string]$dc.decision; Reason = [string]$dc.reason; Problem = (& $sfProblem) }
            & $mod { param($T) foreach ($m in @([AvbProcessJob]::Members($script:AvbProcJob.Handle) | Where-Object { $_ -ne $PID })) {
                         $p = Get-Process -Id $m -ErrorAction SilentlyContinue; if ($p -and $p.StartTime.ToUniversalTime() -ge $T) { Stop-Process -Id $m -Force -ErrorAction SilentlyContinue } }
                     $script:HilLiveOps = @(); $script:HilSession = $null; $script:AvbRestorationSession = @{} } $t0
            $r }
        $w1 = & $suite 'fx_w1' '/c start "" /b cmd.exe /c "ping.exe -n 3 127.0.0.1 >nul & start "" /b ping.exe -n 40 127.0.0.1"' 3500
        $run1 = @($w1.Fields.quiescence.running | ForEach-Object { "$($_.name)" })
        Expect ($w1.Fields.quiescence.ok -eq $false -and $run1 -contains 'PING.EXE' -and $w1.Fields.startReference -ceq 'session W' -and $w1.Quiescence -match 'PING' -and $w1.Decision -ceq 'NOT_POSSIBLE' -and $w1.Reason -match 'earlier suite' -and $w1.Problem -eq 22) `
               "a worker started after the last boundary: $(ConvertTo-Json $w1 -Compress -Depth 5)"
        $w2 = & $suite 'fx_w2' '/c exit 0' 0
        Expect ($w2.Fields.quiescence.ok -eq $true -and -not $w2.Quiescence -and $w2.Decision -ceq 'REQUIRED' -and $w2.Problem -eq 0) "an empty job at the suite end: $(ConvertTo-Json $w2 -Compress -Depth 5)"
        # (w3) what this suite took over as unknown stays unknown for the next one, whatever its own job shows; (w4) pending stalls
        #      of the runner's own observations are in the record too.
        $w3 = & $mod { $script:AvbRestorationSession = @{ Quiescence = 'suite one has no suite-end record' }; $script:AvbRunnerStalls = @('the post-test check after z did not return: x')
                       $f = Add-AvbSuiteEndState -Fields ([ordered]@{ kind = 'hardware' }); $script:AvbRestorationSession = @{}; $script:AvbRunnerStalls = @(); $f }
        Expect ($w3.quiescence.ok -eq $false -and $w3.quiescence.detail -match 'suite one' -and [string]$w3.stalled -match 'after z') "taken over: $(ConvertTo-Json $w3 -Compress -Depth 4)"

        # (s1) the driver service state is read for every classification of the boundary (PR #606 review r5120972235): a service
        #      that stops during the restoration shows in baseline-final, not the state captured before it. Injected: the
        #      service query (the sandbox has no service) answers running, running, then stopped.
        $svcOrig = & $mod { ${function:Get-AvbBaselineServiceState} }
        & $mod { $script:Iso07Svc = [System.Collections.Generic.Queue[bool]]::new([bool[]]@($true, $true, $false))
                 Set-Item -Path function:script:Get-AvbBaselineServiceState -Value { if ($script:Iso07Svc.Count -gt 1) { $script:Iso07Svc.Dequeue() } else { $script:Iso07Svc.Peek() } } }
        try { $s1 = & $tree 'none' 'fx_svc' }
        finally { & $mod { param($O) if ($O) { Set-Item -Path function:script:Get-AvbBaselineServiceState -Value $O } else { Remove-Item -Path function:script:Get-AvbBaselineServiceState -ErrorAction SilentlyContinue } } $svcOrig }
        $rs1 = @(Get-Content -LiteralPath (Join-Path (Join-Path $tmp 'fx_svc') 'fx_svc.journal_20270101_000000.jsonl') | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
        $b11Of = { param($rec) [string](@(@($rec.predicates) | Where-Object { $_.id -eq 'B11-TEST-RESOURCES' })[0].observed) }
        $b11P = & $b11Of (@($rs1 | Where-Object { $_.kind -eq 'posttest' })[0]); $b11F = & $b11Of (@($rs1 | Where-Object { $_.kind -eq 'baseline-final' })[0])
        Expect ($s1.Decision -ceq 'REQUIRED' -and $b11P -notmatch 'service' -and $b11F -match 'driver service not running') "service state per classification: decision $($s1.Decision); posttest B11 '$b11P'; final B11 '$b11F'"
    } finally {
        $env:AVB_TEST_ADAPTER_STATE_FILE = $oldSf
        Remove-Module -Name AvbIso07 -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# TC-ISOLATION-01, offline part (#587; design 5 and 11.5): the initialization and the cleanup belong to the executable, and the runner
# does nothing between its cases. A real child process, started by the runner's executor, runs three cases of one executable with
# one init and one cleanup; its first case leaves the sandbox adapter disabled. The physical part (real prerequisites and
# capability-specific setup on an adapter) is tests/hardware/test_baseline_isolation.c (WP4).
Invoke-Case 'TC-ISOLATION-01' 'one initialization and one cleanup owned by the executable: no runner reset or observation between its cases, one boundary after its end; a failed initialization separately visible' {
    . $IsoRunnerSetup
    try {
        $rl = Join-Path $RepoRoot 'tools\lib\AvbTestReport.ps1'
        $prod = { param([string]$Name, [string]$Body)
            & $mod { $script:AvbRestorationSession = @{}; $script:HilSession = $null; $script:HilLiveOps = @() }
            & $write 0; $s0 = & $mod { Get-AvbHilState }
            $ps1 = Join-Path $tmp "$Name.ps1"; $jp = Join-Path $tmp "$Name.journal_20270101_000000.jsonl"
            ("`$ErrorActionPreference = 'Stop'; . '$rl'; `$sf = '$sf'`n`$problem = { [int](@((Get-Content -LiteralPath `$sf -Raw | ConvertFrom-Json).adapters)[0].Problem) }`n`$r = New-AvbTestReport -Program '$Name'`n" + $Body) | Set-Content -LiteralPath $ps1 -Encoding UTF8
            $ex = & $mod { param($A, $J, $S0, $N)
                $script:HilBaseline = $S0; $script:AvbBaselineSuiteStart = $S0
                $script:AvbItem = [pscustomobject]@{ StartedUtc = [datetime]::UtcNow.ToString('o'); Termination = $null }
                $script:run = Invoke-AvbTestProcess -Path 'powershell.exe' -ArgumentText $A -TimeoutSeconds 60 -Journal $J -OutEofMs 2000 -ErrEofMs 1000
                $script:journalFile = $J
                try { Invoke-AvbBaselineBoundary -Display $N -TimedOut $false 6>$null } finally { $script:journalFile = $null }
                @{ Exit = $script:run.ExitCode; Pid = [int]$script:run.ProcessId } } "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`"" $jp $s0 $Name
            [pscustomobject]@{ Exit = $ex.Exit; Pid = $ex.Pid; Recs = @(Get-Content -LiteralPath $jp | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json }); Journal = $jp } }
        $runnerKinds = 'posttest', 'recovery-decision', 'recovery-attempt', 'baseline-final'
        $order = { param([object[]]$Recs)   # '' when every runner record follows the executable's last one
            $last = -1; for ($i = 0; $i -lt $Recs.Count; $i++) { if ([string]$Recs[$i].origin.type -ceq 'test') { $last = $i } }
            $early = @(for ($i = 0; $i -lt $last; $i++) { if ($runnerKinds -contains [string]$Recs[$i].kind) { "$($Recs[$i].kind)@$i" } }); $early -join ',' }
        $x = & $prod 'fx_iso01' @'
Write-AvbReportInit $r -Outcome SUCCESS
Start-AvbReportCase $r -Tc 'TC-FX-001'
$o = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json; $o.adapters[0].Problem = 22; $o.adapters[0].PnpStatus = 'Error'; $o.adapters[0].AdminStatus = 'Down'
($o | ConvertTo-Json -Depth 10) | Set-Content -LiteralPath $sf -Encoding UTF8
Complete-AvbReportCase $r -Verdict PASS
foreach ($n in 2, 3) { Start-AvbReportCase $r -Tc "TC-FX-00$n"; $p = & $problem; Write-AvbReportAssert $r ($p -eq 22) 'the state the executable left' 22 $p; Complete-AvbReportCase $r -Verdict $(if ($p -eq 22) { 'PASS' } else { 'FAIL' }) }
Write-AvbReportCleanup $r -Outcome FAILED -Required YES -Detail 'adapter left disabled'
exit (Complete-AvbTestReport $r)
'@
        $k = { param([string]$K) @($x.Recs | Where-Object { $_.kind -ceq $K }) }
        $bnd = { @((& $k 'posttest') | Where-Object { -not $_.PSObject.Properties['repeatOf'] }).Count }   # boundaries: a posttest that repeats (P-b) belongs to the one it repeats
        $ends = @(& $k 'case-end')
        Expect (((@($ends | ForEach-Object { "$($_.tc)=$($_.verdict)" }) -join ',') -ceq 'TC-FX-001=PASS,TC-FX-002=PASS,TC-FX-003=PASS')) "cases: $(@($ends | ForEach-Object { "$($_.tc)=$($_.verdict) $($_.reason)" }) -join ', ')"
        Expect (@(& $k 'init').Count -eq 1 -and @(& $k 'cleanup').Count -eq 1 -and @(& $k 'cleanup')[0].outcome -ceq 'FAILED') "one init and one cleanup: $(@(& $k 'init').Count)/$(@(& $k 'cleanup').Count)"
        Expect ((& $order $x.Recs) -ceq '' -and (& $bnd) -eq 1 -and @(& $k 'recovery-decision').Count -eq 1 -and @(& $k 'recovery-attempt').Count -eq 1 -and @(& $k 'baseline-final').Count -eq 1 -and (& $sfProblem) -eq 0) `
               "one boundary after the end: early '$(& $order $x.Recs)' posttest $(& $bnd) decision $(@(& $k 'recovery-decision').Count) attempts $(@(& $k 'recovery-attempt').Count) final $(@(& $k 'baseline-final').Count) problem $(& $sfProblem)"
        # Control of the order check: the same records with the posttest moved before the last case are rejected.
        $pt = @(& $k 'posttest')[0]; $mv = @($x.Recs | Where-Object { $_ -ne $pt }); $mv = @($mv[0..2]) + @($pt) + @($mv[3..($mv.Count - 1)])
        Expect ((& $order $mv) -match 'posttest') 'the order check accepts a boundary between two cases'
        # The executable's init fails: visible as its own record with the reason; its cases are BLOCKED, never PASS or FAIL.
        $x = & $prod 'fx_iso01i' @'
Write-AvbReportInit $r -Outcome FAILED -Reason 'PTP clock not running after the initialization'
foreach ($n in 1, 2) { Start-AvbReportCase $r -Tc "TC-FX-00$n"; Complete-AvbReportCase $r -Verdict BLOCKED -Reason 'INIT_FAILED' }
Write-AvbReportCleanup $r -Outcome NOT_REQUIRED -Required NO -Detail 'nothing changed'
exit (Complete-AvbTestReport $r)
'@
        $rep = Get-AvbInvocationReport -Entry 'fx_iso01i' -JournalPath $x.Journal -ProcessId $x.Pid
        Expect (@(& $k 'init').Count -eq 1 -and @(& $k 'init')[0].outcome -ceq 'FAILED' -and [string]@(& $k 'init')[0].reason -match 'PTP clock' -and @($rep.Cases | Where-Object { $_.verdict -cne 'BLOCKED' }).Count -eq 0 -and @($rep.Cases).Count -eq 2 -and
                @($rep.Init)[0].outcome -ceq 'FAILED' -and (& $bnd) -eq 1 -and @(& $k 'recovery-attempt').Count -eq 0) "failed init: $(ConvertTo-Json @(& $k 'init') -Compress) cases $(@($rep.Cases | ForEach-Object { "$($_.tc)=$($_.verdict)" }) -join ',') posttest $(& $bnd)"
        # Static: the runner has one place that starts a boundary, in the function of one invocation, after the process has ended.
        $ast1 = [System.Management.Automation.Language.Parser]::ParseFile($lib, [ref]$null, [ref]$null)
        $calls = { param([string]$N) @($ast1.FindAll({ param($a) $a -is [System.Management.Automation.Language.CommandAst] -and $a.GetCommandName() -ieq $N }.GetNewClosure(), $true) | ForEach-Object { $_.Extent.StartLineNumber }) }
        $cb = @(& $calls 'Invoke-AvbBaselineBoundary'); $cp = @(& $calls 'Invoke-AvbTestProcess')
        Expect ($cb.Count -eq 1 -and $cp.Count -ge 1 -and $cb[0] -gt ($cp | Measure-Object -Maximum).Maximum) "boundary calls at lines $($cb -join ','), process starts at $($cp -join ',')"
    } finally {
        $env:AVB_TEST_ADAPTER_STATE_FILE = $oldSf
        Remove-Module -Name AvbIso07 -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# TC-ISOLATION-05-SESSION (PR #606 review r5116041394; operator 2027-01-01, option a): P-c and the unsettled stop hold for the whole session
# (design 7.5, 7.6), but each suite runs in its own process (hil.yml: HardwareUnit, then HardwareIntegration with one session id).
# The next suite rebuilds the memory from the earlier suites' journals of the same session (Restore-AvbRestorationMemory) - nothing
# of another session and nothing of this run - and the runner does so at its start (Restore-AvbSessionRestorationMemory).
Invoke-Case 'TC-ISOLATION-05-SESSION' 'restoration memory of the session rebuilt from the earlier suites'' journals: unsettled stop and P-c carry over; another session, this run and a cleared part do not' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("avbiso08_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $lib = Join-Path $RepoRoot 'tools\lib\AvbTestExecution.ps1'
    try {
        $tsn = { New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Tas (New-FxTas -Mode 2)), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
        $ok = { New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((& $healthy226), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
        $classify = { param($st) @(Get-AvbBaselinePredicates -State $st -Start $start -Ssot $Ssot -HostState $HostOk) }
        $good = @{ Action = "disable+enable 'fx226'"; Ok = $true; NativeResult = 'disable COMPLETED; enable COMPLETED'; Settled = $true; DurationMs = 4000; Detail = '' }
        $unset = @{ Action = "disable+enable 'fx226'"; Ok = $true; NativeResult = 'settle: link not back after 60 s'; Settled = $false; DurationMs = 64000; Detail = '' }
        # One boundary of one suite, its journal named as the runner names it, under Dir.
        $bound = { param([string]$Dir, [string]$Name, [string]$Ref, [object[]]$States, $Res, [hashtable]$Session, [object[]]$Survivors = @())
            if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Path $Dir | Out-Null }
            $q = [System.Collections.Generic.Queue[object]]::new(); foreach ($s in $States) { $q.Enqueue($s) }
            $calls = [System.Collections.Generic.List[string]]::new()
            $obs = { if ($q.Count -eq 0) { throw 'fixture: observation queue exhausted' }; $q.Dequeue() }.GetNewClosure()
            $rst = { param([string]$Key, $Adapter) $calls.Add("reset $Key"); $Res }.GetNewClosure()
            $jp = Join-Path $Dir "$Name.journal_20270101_000000.jsonl"
            $rep = New-AvbTestReport -Program $Name -JournalPath $jp -Origin 'baseline'
            $sx = @{}; if ($Survivors.Count) { $sx.Survivors = $Survivors }
            $out = Invoke-AvbBaselineRestoration -Report $rep -Observe $obs -Classify $classify -Reset $rst -Session $Session -Boundary $Name @sx -Extra ([ordered]@{ boundary = 'invocation'; startReference = $Ref })
            [pscustomobject]@{ Out = $out; Calls = @($calls); Lines = @(Get-Content -LiteralPath $jp | ForEach-Object { $_ | ConvertFrom-Json }) } }
        $now = { (Get-Date).ToUniversalTime().AddSeconds(1).ToString('o') }
        $pc = "B4-TAS@$L226|TAS hardware mode TSN"

        # (a) Suite 1 of session S: a reset that did not settle. Suite 2 (a new process, empty memory) rebuilds it: no reset is sent.
        $dA = Join-Path $tmp 'a'
        $null = & $bound (Join-Path $dA 'HardwareUnit') 'u1' 'session S' @((& $tsn), (& $tsn)) $unset @{}
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dA -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 1 -and [string]$mem['Unsettled'] -match 'did not settle' -and [string]$mem['Unsettled'] -match 'u1' -and [string]$mem['Unsettled'] -match 'earlier suite') "unsettled not rebuilt: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        $x = & $bound (Join-Path $dA 'HardwareIntegration') 'i1' 'session S' @((& $tsn), (& $tsn)) $good $mem
        # An unsettled reset of an earlier boundary enters the decision as the 7.6 condition: NOT_POSSIBLE, named, nothing sent.
        $at = @($x.Lines | Where-Object { $_.kind -ceq 'recovery-attempt' })
        Expect ($x.Calls.Count -eq 0 -and $at.Count -eq 0 -and $x.Out.Decision.Decision -ceq 'NOT_POSSIBLE' -and [string]$x.Out.Decision.Reason -match 'did not settle' -and [string]$x.Out.Decision.Reason -match 'u1') "suite 2 after an unsettled reset in suite 1: calls $($x.Calls -join ','); decision $($x.Out.Decision.Decision) '$($x.Out.Decision.Reason)'"

        # (b) Suite 1: a settled reset, the same deviation again (P-c learned). Suite 2 rebuilds it: that part is not eligible, no reset.
        $dB = Join-Path $tmp 'b'
        $null = & $bound (Join-Path $dB 'HardwareUnit') 'u1' 'session S' @((& $tsn), (& $tsn)) $good @{}
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dB -StartReference 'session S' -Before (& $now)
        Expect ($r.Suppressed -eq 1 -and $mem['Suppressed'].ContainsKey($pc) -and -not $mem['Unsettled']) "P-c not rebuilt: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        $x = & $bound (Join-Path $dB 'HardwareIntegration') 'i1' 'session S' @((& $tsn)) $good $mem
        $pt = @(@($x.Out.Decision.Parts) | Where-Object { $_.predicate -ceq 'B4-TAS' -and $_.adapter -ceq $L226 })
        Expect ($x.Calls.Count -eq 0 -and $pt.Count -eq 1 -and $pt[0].eligible -eq $false -and [string]$pt[0].reason -match 'P-c') "suite 2 after P-c in suite 1: calls $($x.Calls -join ','); parts $(ConvertTo-Json $pt -Compress -Depth 3)"

        # (c) Another session: nothing replayed. (d) A journal written after this run's start: not replayed.
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dA -StartReference 'session T' -Before (& $now)
        Expect ($r.Journals -eq 0 -and -not $mem['Unsettled'] -and $mem['Suppressed'].Count -eq 0) "another session replayed: $(ConvertTo-Json $r -Compress)"
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dA -StartReference 'session S' -Before '2026-01-01T00:00:00.0000000Z'
        Expect ($r.Journals -eq 0 -and -not $mem['Unsettled']) "a journal of this run replayed: $(ConvertTo-Json $r -Compress)"

        # (e) A later boundary of suite 1 no longer shows the part: the rebuilt memory of it ends there, as in the live boundary.
        $dE = Join-Path $tmp 'e'
        $s1 = @{}
        $null = & $bound (Join-Path $dE 'HardwareUnit') 'u1' 'session S' @((& $tsn), (& $tsn)) $good $s1
        Start-Sleep -Milliseconds 50
        $null = & $bound (Join-Path $dE 'HardwareUnit') 'u2' 'session S' @((& $ok)) $good $s1
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dE -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 2 -and $mem['Suppressed'].Count -eq 0 -and $s1['Suppressed'].Count -eq 0) "cleared part kept: rebuilt $(ConvertTo-Json $mem -Compress -Depth 4), live $(ConvertTo-Json $s1 -Compress -Depth 4)"

        # (k) Readback that fails does not end P-c (PR #606 review r5121722964): after the learned part (as (b)), a boundary whose
        #     I226 clock state is not readable (twice: the P-b repeat) shows nothing about the part - the memory stays, and the next
        #     readable boundary with the same deviation sends no reset. Only a readback that establishes the part cleared (HEALTHY)
        #     or no longer applicable ends it ((e)). The replay of the same journals keeps it too.
        $dK = Join-Path $tmp 'k'
        $unread = { New-FxState @((New-FxPnp $I226), (New-FxPnp $I210)) @((New-FxClock -Luid $L226 -Did '0x125B' -Inst $I226 -Caps $capsI226 -Ok $false), (New-FxClock -Luid $L210 -Did '0x1533' -Inst $I210 -Caps $capsI210)) }
        $sK = @{}
        $null = & $bound (Join-Path $dK 'HardwareUnit') 'u1' 'session S' @((& $tsn), (& $tsn)) $good $sK
        Start-Sleep -Milliseconds 50
        $k2 = & $bound (Join-Path $dK 'HardwareUnit') 'u2' 'session S' @((& $unread), (& $unread)) $good $sK
        $b4k = @(@(@($k2.Lines | Where-Object { $_.kind -ceq 'posttest' })[-1].predicates) | Where-Object { $_.id -ceq 'B4-TAS' -and $_.adapter.luid -ceq $L226 })
        Expect ($b4k.Count -eq 1 -and [string]$b4k[0].state -ceq 'NOT_VERIFIED' -and $sK['Suppressed'].ContainsKey($pc)) "(k) unreadable boundary: B4 $(ConvertTo-Json $b4k -Compress -Depth 3); memory $(ConvertTo-Json $sK -Compress -Depth 4)"
        Start-Sleep -Milliseconds 50
        $k3 = & $bound (Join-Path $dK 'HardwareUnit') 'u3' 'session S' @((& $tsn)) $good $sK
        $ptk = @(@($k3.Out.Decision.Parts) | Where-Object { $_.predicate -ceq 'B4-TAS' -and $_.adapter -ceq $L226 })
        Expect ($k3.Calls.Count -eq 0 -and $ptk.Count -eq 1 -and $ptk[0].eligible -eq $false -and [string]$ptk[0].reason -match 'P-c') "(k) readable again, same deviation: calls $($k3.Calls -join ','); parts $(ConvertTo-Json $ptk -Compress -Depth 3)"
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dK -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 3 -and $mem['Suppressed'].ContainsKey($pc)) "(k) replay kept the part: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"

        # (g) The journal of (a) cut inside its last record (an interrupted write; PR #606 review r5118331043): the valid records
        #     before it still count - the unsettled attempt is kept - and the incomplete rest is reported.
        $dG = Join-Path $tmp 'g'; New-Item -ItemType Directory -Path $dG | Out-Null
        $src = @(Get-ChildItem -LiteralPath (Join-Path $dA 'HardwareUnit') -Filter '*.journal_*.jsonl')[0]
        $ln = @(Get-Content -LiteralPath $src.FullName | Where-Object { $_.Trim() })
        Set-Content -LiteralPath (Join-Path $dG $src.Name) -Value (@($ln[0..($ln.Count - 2)]) + @($ln[-1].Substring(0, [int]($ln[-1].Length / 2)))) -Encoding UTF8
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dG -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 1 -and [string]$mem['Unsettled'] -match 'did not settle' -and @($r.Problems).Count -eq 1 -and [string]@($r.Problems)[0] -match 'incomplete') "truncated journal: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        # (h) The suite ended during a reset (PR #606 review r5118331076): its journal has the REQUIRED decision with its target
        #     but no recovery-attempt and no baseline-final. The action's outcome is unknown: treated as not settled.
        $dH = Join-Path $tmp 'h'; New-Item -ItemType Directory -Path $dH | Out-Null
        $srcB = @(Get-ChildItem -LiteralPath (Join-Path $dB 'HardwareUnit') -Filter '*.journal_*.jsonl')[0]
        $lb = @(Get-Content -LiteralPath $srcB.FullName | Where-Object { $_.Trim() })
        $cut = @(); foreach ($l in $lb) { $cut += $l; if (($l | ConvertFrom-Json).kind -eq 'recovery-decision') { break } }
        Set-Content -LiteralPath (Join-Path $dH $srcB.Name) -Value $cut -Encoding UTF8
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dH -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 1 -and [string]$mem['Unsettled'] -match 'no completion record' -and [string]$mem['Unsettled'] -match [regex]::Escape($L226) -and $mem['Suppressed'].Count -eq 0) "suite ended during a reset: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        # (h2) The attempt record was lost but a later baseline-final was written (PR #606 review r5118434336): the final
        #      observation does not show that the reset settled - still no completion record, still the unsettled stop.
        $dH2 = Join-Path $tmp 'h2'; New-Item -ItemType Directory -Path $dH2 | Out-Null
        Set-Content -LiteralPath (Join-Path $dH2 $srcB.Name) -Value @($lb | Where-Object { ($_ | ConvertFrom-Json).kind -ne 'recovery-attempt' }) -Encoding UTF8
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dH2 -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 1 -and [string]$mem['Unsettled'] -match 'no completion record' -and $mem['Suppressed'].Count -eq 0) "lost attempt record before a final: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        # (h3) The decision record was lost but the unsettled attempt was written (PR #606 review r5118610278): the explicit
        #      unsettled attempt still stops further resets; only the target mapping and P-c need the decision.
        $dH3 = Join-Path $tmp 'h3'; New-Item -ItemType Directory -Path $dH3 | Out-Null
        $srcA = @(Get-ChildItem -LiteralPath (Join-Path $dA 'HardwareUnit') -Filter '*.journal_*.jsonl')[0]
        $la = @(Get-Content -LiteralPath $srcA.FullName | Where-Object { $_.Trim() })
        $noDec = @($la | Where-Object { ($_ | ConvertFrom-Json).kind -ne 'recovery-decision' })
        Expect ($noDec.Count -eq ($la.Count - 1) -and @($noDec | Where-Object { $o = $_ | ConvertFrom-Json; $o.kind -eq 'recovery-attempt' -and $o.settled -eq $false }).Count -eq 1) "fixture (h3): $($la.Count) records, $($noDec.Count) without the decision"
        Set-Content -LiteralPath (Join-Path $dH3 $srcA.Name) -Value $noDec -Encoding UTF8
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dH3 -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 1 -and [string]$mem['Unsettled'] -match 'did not settle' -and [string]$mem['Unsettled'] -match 'u1' -and $mem['Suppressed'].Count -eq 0) "lost decision, unsettled attempt kept: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        # (h4) An observation of the earlier suite's boundary that did not return (PR #606 review r5116041431): its record says so
        #      (stalled); the replay keeps the stop of further resets for the session.
        $dH4 = Join-Path $tmp 'h4'; New-Item -ItemType Directory -Path $dH4 | Out-Null
        $srcB4 = @(Get-ChildItem -LiteralPath (Join-Path $dB 'HardwareUnit') -Filter '*.journal_*.jsonl')[0]
        $l4 = @(Get-Content -LiteralPath $srcB4.FullName | Where-Object { $_.Trim() } | ForEach-Object { $o = $_ | ConvertFrom-Json; if ($o.kind -eq 'baseline-final') { $o | Add-Member -NotePropertyName stalled -NotePropertyValue 'the observation did not return within 60000 ms' }; $o | ConvertTo-Json -Depth 10 -Compress })
        Set-Content -LiteralPath (Join-Path $dH4 $srcB4.Name) -Value $l4 -Encoding UTF8
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dH4 -StartReference 'session S' -Before (& $now)
        Expect ($r.Journals -eq 1 -and [string]$mem['Unsettled'] -match 'did not return') "stalled observation of an earlier suite: $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        # (i) A process that a test of the earlier suite left running after its normal exit (PR #606 review r5118434306): the
        #     posttest records it (PID, name, start time); the replay returns it as a live operation for the next suite.
        $dI = Join-Path $tmp 'i'
        $sv = @([ordered]@{ pid = 4242; name = 'worker.exe'; startTimeUtc = '2027-01-01T10:00:00.0000000Z' })
        $null = & $bound (Join-Path $dI 'HardwareUnit') 'u9' 'session S' @((& $ok)) $good @{} $sv
        $pt = @(@(Get-ChildItem -LiteralPath (Join-Path $dI 'HardwareUnit') -Filter '*.jsonl' | ForEach-Object { Get-Content -LiteralPath $_.FullName } | ForEach-Object { $_ | ConvertFrom-Json }) | Where-Object { $_.kind -eq 'posttest' })[0]
        $mem = @{}
        $r = Restore-AvbRestorationMemory -Session $mem -Dir $dI -StartReference 'session S' -Before (& $now)
        $lv = @(if ($r.Contains('Live')) { $r.Live })
        Expect ($pt.PSObject.Properties['survivors'] -and @($pt.survivors)[0].pid -eq 4242 -and $lv.Count -eq 1 -and $lv[0].pid -eq 4242 -and [string]$lv[0].startTimeUtc -match '2027-01-01T10:00' -and [string]$lv[0].origin -match 'u9') "survivor not carried to the next suite: posttest $(ConvertTo-Json $pt.survivors -Compress), live $(ConvertTo-Json $lv -Compress)"

        # (j) A journal of this session with an invalid or a missing utc (PR #606 review r5121722936): a replay problem, never an
        #     exception. Its place in the session is unknown, so the restoration state is unknown: further resets stop. A valid
        #     journal beside it (the P-c of (b)) is still replayed.
        $bad = { param([string]$Dir, [string]$Utc, [switch]$Drop)
            New-Item -ItemType Directory -Path $Dir | Out-Null
            Copy-Item -LiteralPath $srcB.FullName -Destination (Join-Path $Dir $srcB.Name)
            $lx = @(Get-Content -LiteralPath $srcA.FullName | Where-Object { $_.Trim() } | ForEach-Object { $o = $_ | ConvertFrom-Json
                    if ($Drop) { $o.PSObject.Properties.Remove('utc') } else { $o.utc = $Utc }; $o | ConvertTo-Json -Compress -Depth 20 })
            Set-Content -LiteralPath (Join-Path $Dir ($srcA.Name -replace '^u1', 'ux')) -Value $lx -Encoding UTF8 }
        foreach ($jc in @(@{ N = 'j1'; Utc = 'not-a-time'; Drop = $false }, @{ N = 'j2'; Utc = ''; Drop = $true })) {
            $dJ = Join-Path $tmp $jc.N
            & $bad $dJ $jc.Utc -Drop:$jc.Drop
            $mem = @{}; $thrown = ''
            $r = try { Restore-AvbRestorationMemory -Session $mem -Dir $dJ -StartReference 'session S' -Before (& $now) } catch { $thrown = $_.Exception.Message; $null }
            Expect (-not $thrown -and $r -and $r.Journals -eq 1 -and $mem['Suppressed'].ContainsKey($pc) -and [string]$mem['Unsettled'] -match 'unknown' -and
                    @($r.Problems | Where-Object { $_ -match 'ux' -and $_ -match 'utc' }).Count -eq 1) "($($jc.N)) journal with utc '$($jc.Utc)' drop $($jc.Drop): thrown '$thrown' result $(ConvertTo-Json $r -Compress) memory $(ConvertTo-Json $mem -Compress -Depth 4)"
        }

        # (l1)-(l7) process ownership across suites (design 7.6; PR #606 review r5121722943): each runner's job ends with its runner,
        #     so a process the earlier suite's left-over starts later is in no job the next runner can read. The suite-end record
        #     (kind hardware, phase end) says whether the earlier runner's job was empty. Only then are resets possible; anything
        #     else - still running processes, a census that failed, no record (the suite ended early), a boundary after it, or the
        #     unknown state that suite itself had taken over - blocks the reset for this session, with the reason.
        $sEnd = { param([string]$Dir, $Q, [string]$Ref = 'session S', [string]$Stalled = '')
            $rep = New-AvbTestReport -Program 'last' -JournalPath (Join-Path $Dir 'last.journal_20270101_000000.jsonl') -Origin 'executor'
            $f = [ordered]@{ phase = 'end'; startReference = $Ref; adapters = @() }; if ($null -ne $Q) { $f.quiescence = $Q }; if ($Stalled) { $f.stalled = $Stalled }
            Write-AvbObservation $rep 'hardware' $f }
        $empty = [ordered]@{ ok = $true; detail = 'no process left in the runner''s job'; running = @() }
        $left = [ordered]@{ ok = $false; detail = 'still running at the suite end: worker.exe pid 4243'; running = @([ordered]@{ pid = 4243; name = 'worker.exe'; startTimeUtc = '2027-01-01T10:00:00.0000000Z'; ownership = 'uncertain' }) }
        foreach ($lc in @(
            @{ N = 'l1'; Q = $empty; Why = '' }, @{ N = 'l2'; Q = $left; Why = 'worker.exe pid 4243' }, @{ N = 'l3'; Q = [ordered]@{ ok = $false; detail = 'job members not readable: injected'; running = @() }; Why = 'not readable' },
            @{ N = 'l4'; None = $true; Why = 'no suite-end record' }, @{ N = 'l5'; Q = $empty; Ref = 'session other'; Why = 'no suite-end record' }, @{ N = 'l6'; Q = $empty; After = $true; Why = 'no suite-end record' })) {
            $dL = Join-Path $tmp $lc.N
            $null = & $bound $dL 'u1' 'session S' @((& $ok)) $good @{}; Start-Sleep -Milliseconds 30
            if (-not $lc['None']) { & $sEnd $dL $lc.Q $(if ($lc['Ref']) { $lc.Ref } else { 'session S' }); Start-Sleep -Milliseconds 30 }
            if ($lc['After']) { $null = & $bound $dL 'u2' 'session S' @((& $ok)) $good @{} }
            $mem = @{}; $r = Restore-AvbRestorationMemory -Session $mem -Dir $dL -StartReference 'session S' -Before (& $now)
            $q = [string]$mem['Quiescence']
            Expect ($(if ($lc.Why) { $q -match $lc.Why } else { -not $q }) -and -not $mem['Unsettled'] -and @($r.Live | Where-Object { [int]$_.pid -eq 4243 }).Count -eq [int]($lc.N -ceq 'l2')) "($($lc.N)) quiescence '$q' unsettled '$($mem['Unsettled'])' live $(ConvertTo-Json @($r.Live) -Compress)"
        }
        # (l7) a stall the suite end recorded is the session's stop, as one of a boundary; no earlier suite: nothing unknown.
        $dL = Join-Path $tmp 'l7'; $null = & $bound $dL 'u1' 'session S' @((& $ok)) $good @{}; Start-Sleep -Milliseconds 30
        & $sEnd $dL $empty 'session S' 'the observation at the suite end did not return: x'
        $mem = @{}; $null = Restore-AvbRestorationMemory -Session $mem -Dir $dL -StartReference 'session S' -Before (& $now)
        $memN = @{}; $null = Restore-AvbRestorationMemory -Session $memN -Dir (Join-Path $tmp 'l-none') -StartReference 'session S' -Before (& $now)
        Expect ([string]$mem['Unsettled'] -match 'suite end' -and -not $mem['Quiescence'] -and -not $memN['Quiescence']) "suite-end stall: $(ConvertTo-Json $mem -Compress -Depth 3); no earlier suite: $(ConvertTo-Json $memN -Compress)"

        # (f) The runner at its start: its memory is rebuilt from -PriorResultsDir for its own session; without a session nothing.
        $mod = New-Module -Name AvbIso08 -ArgumentList $lib -ScriptBlock { param([string]$Lib) $ErrorActionPreference = 'Stop'; . $Lib; Export-ModuleMember -Function @() }
        $f = & $mod { param($D, $T) $script:HilSession = [pscustomobject]@{ sessionId = 'S' }; $script:AvbRunStartedUtc = $T; $script:AvbRestorationSession = @{}
                      $null = Restore-AvbSessionRestorationMemory -Dir $D 6>&1
                      $a = [string]$script:AvbRestorationSession['Unsettled']
                      $script:HilSession = $null; $script:AvbRestorationSession = @{}
                      $null = Restore-AvbSessionRestorationMemory -Dir $D 6>&1
                      @{ WithSession = $a; Without = [string]$script:AvbRestorationSession['Unsettled'] } } $dA (& $now)
        Expect ($f.WithSession -match 'did not settle' -and -not $f.Without) "runner start: with session '$($f.WithSession)', without session '$($f.Without)'"
        # ... and the processes of (i) become live operations of the new runner (r5118434306).
        $fl = & $mod { param($D, $T) $script:HilSession = [pscustomobject]@{ sessionId = 'S' }; $script:AvbRunStartedUtc = $T; $script:AvbRestorationSession = @{}; $script:HilLiveOps = @()
                       $null = Restore-AvbSessionRestorationMemory -Dir $D 6>&1
                       $l = @($script:HilLiveOps); $script:HilSession = $null; $script:HilLiveOps = @(); $l } $dI (& $now)
        Expect (@($fl).Count -eq 1 -and @($fl)[0].pid -eq 4242 -and [string]@($fl)[0].origin -match 'u9') "runner start: live operations $(ConvertTo-Json @($fl) -Compress)"
        # (j3) ... and a malformed journal (j1) does not abort the runner's start (r5121722936): the run goes on to its tests with
        #      the restoration state unknown, whatever the replay throws.
        $fj = & $mod { param($D, $T) $script:HilSession = [pscustomobject]@{ sessionId = 'S' }; $script:AvbRunStartedUtc = $T; $script:AvbRestorationSession = @{}; $script:HilLiveOps = @()
                       $e = ''; try { $null = Restore-AvbSessionRestorationMemory -Dir $D 6>&1 } catch { $e = $_.Exception.Message }
                       $u = [string]$script:AvbRestorationSession['Unsettled']; $script:HilSession = $null; $script:AvbRestorationSession = @{}; @{ Thrown = $e; Unsettled = $u } } (Join-Path $tmp 'j1') (& $now)
        Expect (-not $fj.Thrown -and $fj.Unsettled -match 'unknown') "runner start with a malformed journal: thrown '$($fj.Thrown)', unsettled '$($fj.Unsettled)'"
        # (j4) whatever the replay throws (injected), the runner's start records it and stops resets instead of aborting.
        $fk = & $mod { param($D, $T) $script:HilSession = [pscustomobject]@{ sessionId = 'S' }; $script:AvbRunStartedUtc = 'not-a-time'; $script:AvbRestorationSession = @{}; $script:HilLiveOps = @()
                       $e = ''; try { $null = Restore-AvbSessionRestorationMemory -Dir $D 6>&1 } catch { $e = $_.Exception.Message }
                       $u = [string]$script:AvbRestorationSession['Unsettled']; $script:HilSession = $null; $script:AvbRestorationSession = @{}; $script:AvbRunStartedUtc = $T; @{ Thrown = $e; Unsettled = $u } } $dA (& $now)
        Expect (-not $fk.Thrown -and $fk.Unsettled -match 'replay' -and $fk.Unsettled -match 'unknown') "runner start with a failing replay: thrown '$($fk.Thrown)', unsettled '$($fk.Unsettled)'"
    } finally {
        Remove-Module -Name AvbIso08 -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "TEST-TEST-ISOLATION-001: failed cases: $($script:failed)"
exit ([int]($script:failed -gt 0))
