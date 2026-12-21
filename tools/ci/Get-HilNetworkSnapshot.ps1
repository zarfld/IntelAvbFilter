# Get-HilNetworkSnapshot.ps1 - local network diagnostic snapshot of the HIL host (#561, ADR #563).
#
# One snapshot = one folder <OutDir>\incidents\<UTC> with:
#   incident.json  reason, UTC, host, context given by the caller, raw HIL lock content (if a lock file exists), current sample
#   history.json   recent samples (observer only; empty for a manual snapshot)
#   *.txt          adapters + counters + bindings, ipconfig /all, routes, processes (PID, parent, start time, command line),
#                  driver service, recent System events, newest runner and test logs
#   probes.json    status of every probe: OK | FAILED: <why> | TIMEOUT (partial output kept) | NOT_STARTED: <why>
# The probes start first, in parallel jobs bounded together by -ProbeTimeoutSeconds; the summary files are written while they
# run.  A hung or failing probe or summary never prevents the others from being saved.
#
# Manual capture is local and read-only: no network traffic, no IntelAvbFilter device access, no change to adapters, addresses,
# routes, services or the lock.  Works without a HIL lock, without a CI run and without network connectivity.
#
# Manual snapshot (elevated PowerShell shows the command lines of all processes):
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\ci\Get-HilNetworkSnapshot.ps1 -Reason 'manual: <why>'
# The observer (tools/ci/Watch-HilNetwork.ps1) dot-sources this file and calls Save-HilNetSnapshot.

param(
    [string]$OutDir = (Join-Path $env:ProgramData 'IntelAvbFilter-hil-netmon'),
    [string]$Reason = 'manual',
    [string]$LockPath = (Join-Path $env:ProgramData 'IntelAvbFilter-hil.lock'),
    [string]$RunnerRoot = 'C:\actions-runner',
    [int]$ProbeTimeoutSeconds = 45
)

function Get-HilUtc { return (Get-Date).ToUniversalTime().ToString('o') }

# One cheap sample of the local network state (no traffic is sent).
#   adapters[].id        InterfaceGuid: the stable interface identity (ifIndex and name are diagnostic attributes)
#   connectivity         per-interface IPv4Connectivity of the connection profiles (Disconnected, NoTraffic, Subnet,
#                        LocalNetwork, Internet): the state Windows NLA/NCSI maintains itself; reading it sends nothing.
#                        $null with connectivityError set when it could not be measured.  ~50 ms (HIL host, 2026-12-18).
#   measurementErrors    query -> error message for every query that failed.  A failed query leaves its field $null
#                        (unmeasured); a query that found nothing gives an empty list or 'absent' (measured).
function Test-HilTransportLoss([Exception]$Failure) {
    if ($Failure -is [Net.WebException]) {
        return $Failure.Status -in 'NameResolutionFailure','ProxyNameResolutionFailure','Timeout','ConnectFailure'
    }
    if ($Failure -is [Net.Sockets.SocketException]) {
        return $Failure.SocketErrorCode -in 'HostNotFound','TryAgain','TimedOut','NetworkDown','NetworkUnreachable','HostUnreachable','NoData'
    }
    return $Failure -is [OperationCanceledException]
}

# Probe only the configured HTTPS origins. Never send credentials, follow redirects,
# or issue a job request. A 401/404/405 still proves DNS, TCP and authenticated TLS.
function Get-HilManagementPath([string]$Root) {
    $result = [ordered]@{ reachable = $null; endpoints = @(); error = '' }
    $client = $null
    $requests = @()
    try {
        $ErrorActionPreference = 'Stop'
        $runner = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $Root '.runner')))
        $auth = (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $Root '.credentials')))).data.authorizationUrl
        $broker = if ($runner.useV2Flow) { $runner.serverUrlV2 } else { $runner.serverUrl }
        Add-Type -AssemblyName System.Net.Http
        $handler = [Net.Http.HttpClientHandler]::new()
        $handler.AllowAutoRedirect = $false
        $client = [Net.Http.HttpClient]::new($handler)
        $client.Timeout = [timespan]::FromSeconds(3)
        foreach ($url in $broker, $auth) {
            $uri = [uri]$url
            if ($uri.Scheme -ne 'https' -or -not $uri.IsDefaultPort -or $uri.UserInfo -or -not $uri.Host) {
                throw 'invalid runner HTTPS origin'
            }
            $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Head, $uri.GetLeftPart('Authority'))
            $requests += @{ message = $request; task = $client.SendAsync($request) }
        }
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        foreach ($item in $requests) {
            $entry = [ordered]@{ host = $item.message.RequestUri.Host; outcome = ''; reachable = $null }
            try {
                if ($item.task.Wait([Math]::Max(0, 3200 - [int]$deadline.ElapsedMilliseconds))) {
                    $reply = $item.task.Result
                    $entry.outcome = [string]$reply.StatusCode
                    $entry.reachable = $true
                    $reply.Dispose()
                } else { $entry.outcome = 'Timeout'; $entry.reachable = $false }
            } catch {
                $ex = $_.Exception.GetBaseException()
                $entry.outcome = if ($ex -is [Net.Sockets.SocketException]) { [string]$ex.SocketErrorCode }
                    elseif ($ex -is [Net.WebException]) { [string]$ex.Status }
                    else { $ex.GetType().Name }
                if (Test-HilTransportLoss $ex) { $entry.reachable = $false }
            }
            $result.endpoints += $entry
        }
        if (@($result.endpoints | Where-Object { $_.reachable -isnot [bool] }).Count -eq 0) {
            $result.reachable = @($result.endpoints | Where-Object { -not $_.reachable }).Count -eq 0
        }
    } catch { $result.error = $_.Exception.GetType().Name }
    finally {
        if ($client) { $client.Dispose() }
        foreach ($item in $requests) { $item.message.Dispose() }
    }
    return $result
}

function Get-HilNetSample {
    param([string]$ManagementRoot)
    $err = [ordered]@{}
    $routes = Invoke-HilNetQuery 'defaultRoutes' $err { Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
                ForEach-Object { [ordered]@{ ifIndex = $_.ifIndex; ifAlias = $_.InterfaceAlias; nextHop = $_.NextHop; metric = $_.RouteMetric } } }
    $ips = Invoke-HilNetQuery 'ipv4' $err { Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notlike '127.*' } |
             ForEach-Object { [ordered]@{ ifIndex = $_.ifIndex; ifAlias = $_.InterfaceAlias; ip = $_.IPAddress; origin = [string]$_.PrefixOrigin } } }
    $adapters = Invoke-HilNetQuery 'adapters' $err { Get-NetAdapter -ErrorAction Stop |
                  ForEach-Object { [ordered]@{ ifIndex = $_.ifIndex; id = [string]$_.InterfaceGuid; name = $_.Name; status = [string]$_.Status
                                               admin = [string]$_.AdminStatus; media = [string]$_.MediaConnectionState; speed = $_.LinkSpeed } } }
    # No profile at all (every interface down) is a measured empty list.  ObjectNotFound was observed for a filtered query on a
    # disconnected interface (HIL host, 2026-12-18); the unfiltered case with zero profiles is UNVERIFIED.
    $conn = Invoke-HilNetQuery 'connectivity' $err { Get-NetConnectionProfile -ErrorAction Stop |
              ForEach-Object { [ordered]@{ ifIndex = $_.InterfaceIndex; ifAlias = $_.InterfaceAlias; ipv4 = [string]$_.IPv4Connectivity } } }
    $svc = Invoke-HilNetQuery 'filterService' $err { Get-Service -Name IntelAvbFilter -ErrorAction Stop }
    $s = [ordered]@{ utc = (Get-HilUtc); defaultRoutes = $routes; ipv4 = $ips; adapters = $adapters; connectivity = $conn
                     connectivityError = $(if ($err.Contains('connectivity')) { $err['connectivity'] } else { '' })
                     filterService = $(if ($null -eq $svc) { $null } elseif (@($svc).Count -eq 0) { 'absent' } else { [string]@($svc)[0].Status })
                     measurementErrors = $err }
    if ($ManagementRoot) { $s.management = Get-HilManagementPath $ManagementRoot; $s.utc = Get-HilUtc }
    return $s
}

# Runs one read-only query.  Returns its results as one array; an empty array when the query reports ObjectNotFound (every
# query used here reports "nothing found" that way, observed on the HIL host 2026-12-18); $null after any other failure, which
# is recorded in $Errors[$Name].
function Invoke-HilNetQuery {
    param([string]$Name, [System.Collections.IDictionary]$Errors, [scriptblock]$Query)
    try { return ,@(& $Query) }
    catch {
        if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { return ,@() }
        $Errors[$Name] = $_.Exception.Message; return $null
    }
}

# Diagnostic probes: file name -> scriptblock(runnerRoot) returning text.  Each runs as a separate job.
$script:HilNetProbes = [ordered]@{
    'adapters.txt'  = { Get-NetAdapter | Format-Table -AutoSize Name, InterfaceDescription, ifIndex, Status, AdminStatus, MediaConnectionState, LinkSpeed | Out-String -Width 300
                        Get-NetAdapterStatistics -ErrorAction SilentlyContinue | Format-Table -AutoSize Name, ReceivedBytes, SentBytes, ReceivedUnicastPackets, SentUnicastPackets, ReceivedDiscardedPackets, ReceivedPacketErrors, OutboundDiscardedPackets, OutboundPacketErrors | Out-String -Width 300
                        Get-NetAdapterBinding -ErrorAction SilentlyContinue | Where-Object { $_.ComponentID -match 'avb' -or $_.DisplayName -match 'avb' } | Format-Table -AutoSize Name, DisplayName, ComponentID, Enabled | Out-String -Width 300 }
    'ipconfig.txt'  = { ipconfig /all | Out-String
                        Get-NetIPInterface -AddressFamily IPv4 -ErrorAction SilentlyContinue | Format-Table -AutoSize InterfaceAlias, ifIndex, Dhcp, ConnectionState, InterfaceMetric | Out-String -Width 300 }
    'routes.txt'    = { route print | Out-String
                        Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue | Format-Table -AutoSize | Out-String -Width 300 }
    'processes.txt' = { Get-CimInstance Win32_Process | Sort-Object CreationDate |
                        Format-Table -AutoSize -Wrap ProcessId, ParentProcessId, CreationDate, Name, CommandLine | Out-String -Width 400 }
    'service.txt'   = { sc.exe query IntelAvbFilter | Out-String; sc.exe qc IntelAvbFilter | Out-String
                        Get-Service IntelAvbFilter, Dhcp, Dnscache, NlaSvc, netprofm -ErrorAction SilentlyContinue | Format-Table -AutoSize Name, Status, StartType | Out-String }
    'events.txt'    = { Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = (Get-Date).AddMinutes(-30) } -MaxEvents 2000 -ErrorAction SilentlyContinue |
                        Where-Object { $_.Level -le 3 -or $_.ProviderName -match 'Dhcp|Tcpip|NDIS|NetAdapter|IntelAvb|e2f|Kernel-PnP|NetworkProfile' } |
                        Select-Object -First 400 | Format-List TimeCreated, ProviderName, Id, LevelDisplayName, Message | Out-String -Width 300
                        # NCSI capability changes per interface GUID with their reason (e.g. SuspectArpProbeFailed, #562 2026-12-17).
                        "===== Microsoft-Windows-NCSI/Operational (last 30 min)"
                        Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-NCSI/Operational'; StartTime = (Get-Date).AddMinutes(-30) } -MaxEvents 400 -ErrorAction SilentlyContinue |
                        Format-Table -AutoSize -Wrap TimeCreated, Id, Message | Out-String -Width 300
                        Get-NetConnectionProfile -ErrorAction SilentlyContinue | Format-Table -AutoSize InterfaceIndex, InterfaceAlias, NetworkCategory, IPv4Connectivity, IPv6Connectivity | Out-String -Width 300 }
    'runner-and-test-logs.txt' = { param($RunnerRoot)
                        foreach ($pat in 'Worker_*.log', 'Runner_*.log') {
                            $f = Get-ChildItem (Join-Path $RunnerRoot '_diag') -Filter $pat -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
                            # | Out-String: one plain string; raw Get-Content lines carry PSPath/PSDrive/PSProvider, which the job
                            # boundary serializes per line (measured 19 s instead of 0.2 s for this probe, 2026-12-17).
                            if ($f) { "===== $($f.FullName) (last 200 lines)"; Get-Content -LiteralPath $f.FullName -Tail 200 -ErrorAction SilentlyContinue | Out-String } }
                        $ev = Join-Path $RunnerRoot '_work\_temp\hil-evidence'
                        $recent = @(Get-ChildItem $ev -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 10)
                        "===== newest files under $ev"; $recent | Format-Table -AutoSize LastWriteTime, Length, FullName | Out-String -Width 400
                        $log = $recent | Where-Object { $_.Extension -eq '.log' } | Select-Object -Last 1
                        if ($log) { "===== $($log.FullName) (last 80 lines)"; Get-Content -LiteralPath $log.FullName -Tail 80 -ErrorAction SilentlyContinue | Out-String } }
}

# Saves one snapshot folder and returns its path.  -Context: anything the caller wants in incident.json (the observer
# passes its lock state, baseline and anomalies).  The raw lock file is copied as text when it exists (read only).
function Save-HilNetSnapshot {
    param([string]$IncidentsDir, [string]$Reason, $Context = $null, [object[]]$History = @(), $Current = $null,
          [string]$LockPath = '', [System.Collections.IDictionary]$Probes = $script:HilNetProbes, [int]$TimeoutSeconds = 45,
          [string]$RunnerRoot = 'C:\actions-runner', [string]$Dir = '')
    $detected = Get-HilUtc
    # -Dir: a folder name chosen by the caller (the observer creates it before the snapshot job starts).
    $dir = if ($Dir) { $Dir } else { Join-Path $IncidentsDir ((Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssfffZ')) }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    # Probes first: they capture the state at detection time.  The summary is written while they run and can never delay them
    # (2026-12-16 20:43Z: a summary serialization that ran ~2 h delayed every probe and was then lost).
    $jobs = [ordered]@{}
    foreach ($name in $Probes.Keys) {
        try { $jobs[$name] = Start-Job -ScriptBlock $Probes[$name] -ArgumentList $RunnerRoot }
        catch { $jobs[$name] = $_.Exception.Message }
    }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $status = [ordered]@{}
    $lockText = $null
    # A plain string: Get-Content output carries PSPath/PSDrive/PSProvider properties that ConvertTo-Json would walk for minutes.
    if ($LockPath -and (Test-Path -LiteralPath $LockPath)) { try { $lockText = [System.IO.File]::ReadAllText($LockPath) } catch { $lockText = "unreadable: $($_.Exception.Message)" } }
    if ($null -eq $Current) { try { $Current = Get-HilNetSample } catch { $Current = "sample failed: $($_.Exception.Message)" } }
    try {
        [ordered]@{ schema = 'avb-hil-netmon-incident/1'; host = $env:COMPUTERNAME; detectedUtc = $detected; reason = $Reason
                    lockFile = $lockText; context = $Context; current = $Current } |
            ConvertTo-Json -Depth 8 -ErrorAction Stop | Set-Content -LiteralPath (Join-Path $dir 'incident.json') -Encoding UTF8
    } catch {
        $status['incident.json'] = "FAILED: $($_.Exception.Message)"
        # Keep the essentials as plain text when the structured summary cannot be written.
        try { "detectedUtc: $detected`r`nreason: $Reason`r`nlockFile: $lockText`r`nerror: $($_.Exception.Message)" |
              Set-Content -LiteralPath (Join-Path $dir 'incident.txt') -Encoding UTF8 } catch { }
    }
    try { ConvertTo-Json -InputObject @($History) -Depth 6 -ErrorAction Stop | Set-Content -LiteralPath (Join-Path $dir 'history.json') -Encoding UTF8 }
    catch { $status['history.json'] = "FAILED: $($_.Exception.Message)" }
    foreach ($name in $jobs.Keys) {
        $j = $jobs[$name]
        if ($j -is [string]) { $status[$name] = "NOT_STARTED: $j"; continue }
        $left = [Math]::Max(0, [int]($deadline - (Get-Date)).TotalSeconds)
        $done = Wait-Job -Job $j -Timeout $left
        $text = try { (Receive-Job -Job $j -ErrorAction SilentlyContinue | Out-String) } catch { "receive failed: $($_.Exception.Message)" }
        $status[$name] = if (-not $done) { "TIMEOUT after ${TimeoutSeconds}s (partial output kept)" } elseif ($j.State -eq 'Failed') { "FAILED: $($j.ChildJobs[0].JobStateInfo.Reason.Message)" } else { 'OK' }
        try { Set-Content -LiteralPath (Join-Path $dir $name) -Value $text -Encoding UTF8 } catch { $status[$name] += "; write failed: $($_.Exception.Message)" }
        Stop-Job -Job $j -ErrorAction SilentlyContinue; Remove-Job -Job $j -Force -ErrorAction SilentlyContinue
    }
    $status | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'probes.json') -Encoding UTF8
    return $dir
}

if ($MyInvocation.InvocationName -ne '.') {
    $d = Save-HilNetSnapshot -IncidentsDir (Join-Path $OutDir 'incidents') -Reason $Reason -LockPath $LockPath -TimeoutSeconds $ProbeTimeoutSeconds -RunnerRoot $RunnerRoot
    Write-Host "snapshot saved: $d"
    Get-Content -LiteralPath (Join-Path $d 'probes.json')
}
