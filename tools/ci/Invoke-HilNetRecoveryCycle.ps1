# Invoke-HilNetRecoveryCycle.ps1 - private one-adapter worker (#562).
# Only a durable ATTEMPTING record and its live recovery lock authorize mutation.
# The parent watches a deadline but never kills this worker; no process-exit inference of provider settlement.
param([string]$LockPath, [string]$Marker, [int]$ExpectedOwnerPid)

function Resolve-HilRecNativeAdapter([guid]$TargetId) {
    $items = @(Get-NetAdapter -ErrorAction Stop | Where-Object { [guid]$_.InterfaceGuid -eq $TargetId })
    if ($items.Count -ne 1) { throw 'adapter identity absent or ambiguous' }
    return $items[0]
}

function Invoke-HilRecNativeCycle {
    param([string]$TargetId)
    $ErrorActionPreference = 'Stop'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $a = [ordered]@{ Ok = $false; Settled = $true; Why = ''; Disabled = $null; Enabled = $null; seconds = 0.0 }
    try {
        $guid = [guid]$TargetId
        if ($guid -eq [guid]::Empty) { throw 'invalid adapter identity' }
        $target = Resolve-HilRecNativeAdapter $guid
        if ([string]$target.AdminStatus -ne 'Up' -or [string]$target.Status -ne 'Up' -or [string]$target.MediaConnectionState -ne 'Connected') {
            throw 'target no longer enabled and connected' }
        # A throwing or blocked provider call is not proof of settlement.
        $a.Settled = $false
        Disable-NetAdapter -InputObject $target -Confirm:$false -ErrorAction Stop | Out-Null
        $a.Disabled = $true
        $target = Resolve-HilRecNativeAdapter $guid
        Enable-NetAdapter -InputObject $target -Confirm:$false -ErrorAction Stop | Out-Null
        $a.Enabled = $true
        $after = Resolve-HilRecNativeAdapter $guid
        if ([string]$after.AdminStatus -ne 'Up') { throw 'adapter administrative state not restored' }
        $a.Settled = $true; $a.Ok = $true
    } catch { $a.Why = $_.Exception.Message }
    $a.seconds = $watch.Elapsed.TotalSeconds
    return $a
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $trusted = $false; $mayRun = $false
    # Never use a caller-supplied adapter name/index. Read the verified attempt target under the same lock.
    try {
        if (-not $Marker -or -not $LockPath -or $ExpectedOwnerPid -le 0) { throw 'missing recovery ownership context' }
        $dir = Split-Path -Parent $Marker
        $incident = Split-Path -Leaf $dir
        if ((Split-Path -Leaf $Marker) -cne 'recovery-attempt.json' -or $incident -cnotmatch '^\d{8}T\d{9}Z-\d+$') { throw 'invalid attempt identity' }
        $root = Split-Path -Parent (Split-Path -Parent $dir)
        . (Join-Path $PSScriptRoot 'Invoke-HilNetRecovery.ps1') -OutDir $root -LockPath $LockPath
        $intent = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Marker)) -ErrorAction Stop
        if ($intent.schema -cne 'avb-hil-netrec-decision/1' -or $intent.host -ne $env:COMPUTERNAME -or
            $intent.incident -cne $incident -or $intent.mode -cne 'execute' -or $intent.decision -cne 'ATTEMPTING' -or
            $intent.lockOwner.kind -cne 'recovery' -or $intent.lockOwner.pid -ne $ExpectedOwnerPid -or
            -not (Get-Process -Id $ExpectedOwnerPid -ErrorAction SilentlyContinue) -or
            -not (Test-AvbHilLockHeld -Owner $intent.lockOwner -Path $LockPath).Ok) { throw 'recovery ownership not verified' }
        $trusted = $true
        $snap = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $dir 'incident.json'))) -ErrorAction Stop
        if ($snap.context.incident -cne $incident -or $snap.host -ne $env:COMPUTERNAME) { throw 'snapshot identity changed' }
        $current = Get-HilNetSample
        Assert-HilRecInventory $current
        if (-not (Get-HilNetAssessment $snap.context.baseline $current).Anomalies.Contains('management-lost|host')) { throw 'management loss no longer confirmed' }
        $eligible = @(Get-HilRecoveryCandidates $snap.context.baseline $current | ForEach-Object { $_ })
        if (@($eligible | Where-Object { $_.id -ceq $intent.target.id }).Count -ne 1) { throw 'target no longer eligible' }
        if (-not (Test-AvbHilLockHeld -Owner $intent.lockOwner -Path $LockPath).Ok) { throw 'recovery lock lost before action' }
        # Exclusive, durable marker prevents duplicate worker execution, even if the invoking process is interrupted.
        $mayRun = $true
        $started = [IO.File]::Open((Join-Path $dir 'recovery-cycle-started.json'), 'CreateNew', 'Write', 'None')
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes((@{ utc = [DateTime]::UtcNow.ToString('o'); pid = $PID; targetId = $intent.target.id } | ConvertTo-Json -Compress))
            $started.Write($bytes, 0, $bytes.Length); $started.Flush($true)
        } finally { $started.Dispose() }
        $r = Invoke-HilRecNativeCycle -TargetId $intent.target.id
        $r.targetId = $intent.target.id; $r.ownerPid = $ExpectedOwnerPid
        Save-HilRecJson (Join-Path $dir 'recovery-cycle.json') $r
        if ($r.Ok -and $r.Settled) { exit 0 } else { exit 2 }
    } catch {
        $why = $_.Exception.Message
        if ($trusted -and -not $mayRun) {
            try { Save-HilRecJson (Join-Path $dir 'recovery-cycle.json') ([ordered]@{
                Ok = $false; Settled = $true; Why = $why; Disabled = $false; Enabled = $false
                targetId = $intent.target.id; ownerPid = $ExpectedOwnerPid; seconds = 0 }) } catch { }
        }
        Write-Error "recovery cycle refused or interrupted: $why" -ErrorAction Continue; exit 3
    }
}
