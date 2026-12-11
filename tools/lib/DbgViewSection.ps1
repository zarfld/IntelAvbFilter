# DbgViewSection.ps1 - sections of a shared DebugView capture, delimited by OutputDebugString markers (#486).
# Dot-source; no side effects until a function is called.
#
# A test that shares the DebugView capture of its run (tools\test\Run-Tests-Elevated.ps1 -CaptureDbgView owns that
# capture and hands its log path to the child as AVB_DBGVIEW_LOG) delimits its own part of the log: it sends a BEGIN
# marker before its stimulus and an END marker after it, both carrying the section name and a nonce of this execution,
# and evaluates only the lines between them.  Byte offsets of the log taken at BEGIN locate the part appended since then
# when the markers are not found.
#
# UNVERIFIED (2026-12-10): that the DebugView instance of .github\skills\DbgView\Start-DbgViewCapture.ps1 (arguments
# /f /t /k /l <log> [/a], started with -Verb RunAs; Win32 capture is not set on the command line, it is whatever
# DebugView's persisted settings hold) logs OutputDebugString of the elevated test process.  A caller therefore treats
# markers not found as "section not attributed" - the test was executed, the appended bytes are saved, the verdict is
# INCONCLUSIVE - and never as a reason not to execute.  The harmless probe is
# tests\integration\dbgview\Test-DbgViewMarkerProbe.ps1.

$script:AvbDbgMarkerTag = 'AVB-DBGVIEW-SECTION'

function New-AvbDbgMarkerNonce {
    return [guid]::NewGuid().ToString('N').Substring(0, 16)
}

function Get-AvbDbgMarkerText {
    param([ValidateSet('BEGIN', 'END')][string]$Kind, [string]$Section, [string]$Nonce)
    if ($Section -notmatch '^[\w.\-]+$') { throw "marker section '$Section': only letters, digits, '_', '.' and '-' are allowed" }
    if ($Nonce -notmatch '^[0-9a-f]{8,}$') { throw "marker nonce '$Nonce': at least 8 lower-case hex digits required" }
    return ('{0} {1} {2} nonce={3}' -f $script:AvbDbgMarkerTag, $Kind, $Section, $Nonce)
}

# Sends one marker through OutputDebugStringW (kernel32).  DebugView logs it with the sender's process id; whether the
# run's DebugView instance captures it is the UNVERIFIED point above.
function Send-AvbDbgMarker {
    param([string]$Text)
    if (-not ('AvbDbgViewSection.Native' -as [type])) {
        Add-Type -Namespace AvbDbgViewSection -Name Native -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern void OutputDebugStringW(string lpOutputString);'
    }
    [AvbDbgViewSection.Native]::OutputDebugStringW($Text)
}

# The section of one execution: exactly one BEGIN and one END marker with this section name and nonce, BEGIN first.
# Anything else is "not attributed" with the counts found; the lines are then empty.
function Get-AvbDbgSection {
    param([string[]]$Lines, [string]$Section, [string]$Nonce)
    # No line read yet is an empty log.  Windows PowerShell 5.1 passes a [string[]] $null through @() unchanged, and .Count of
    # $null throws under StrictMode (run 20261210_212712: the probe's first poll of the still empty run log).
    $all = [string[]]@()
    if ($null -ne $Lines) { $all = $Lines }
    $rxBegin = [regex]::Escape((Get-AvbDbgMarkerText -Kind BEGIN -Section $Section -Nonce $Nonce)) + '(\s|$)'
    $rxEnd   = [regex]::Escape((Get-AvbDbgMarkerText -Kind END -Section $Section -Nonce $Nonce)) + '(\s|$)'
    $bi = @(); $ei = @()
    for ($i = 0; $i -lt $all.Count; $i++) {
        $l = [string]$all[$i]
        if ($l -match $rxBegin) { $bi += $i } elseif ($l -match $rxEnd) { $ei += $i }
    }
    $r = @{ Attributed = $false; BeginCount = $bi.Count; EndCount = $ei.Count; BeginLine = 0; EndLine = 0; Lines = @(); LineCount = $all.Count; Detail = '' }
    if ($bi.Count -eq 1 -and $ei.Count -eq 1 -and $bi[0] -lt $ei[0]) {
        $r.Attributed = $true; $r.BeginLine = $bi[0] + 1; $r.EndLine = $ei[0] + 1
        if ($ei[0] - $bi[0] -gt 1) { $r.Lines = @($all[($bi[0] + 1)..($ei[0] - 1)]) }   # assigned, not an if value: one line stays an array
        $r.Detail = ('section {0} nonce={1}: log lines {2}..{3} ({4} lines between the markers)' -f $Section, $Nonce, $r.BeginLine, $r.EndLine, $r.Lines.Count)
    } else {
        $order = if ($bi.Count -eq 1 -and $ei.Count -eq 1) { '; END precedes BEGIN' } else { '' }
        $r.Detail = ('section {0} nonce={1} not attributed: BEGIN marker found {2} time(s), END marker found {3} time(s) in {4} log lines (exactly one of each, BEGIN first, required){5}' -f $Section, $Nonce, $bi.Count, $ei.Count, $all.Count, $order)
    }
    return $r
}

# Reads the log while DebugView may still write it (shared read/write/delete access).  Lines are decoded as UTF-8
# (a byte order mark, if any, decides); every line is kept, so a line index + 1 is the line number in the file.
function Read-AvbDbgLog {
    param([string]$Path)
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
        try { $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $true); $text = $sr.ReadToEnd() } finally { $fs.Dispose() }
        $ls = @($text -split "\r?\n")
        # Text after the last line end.  Assigned in the branches, not as the value of an if statement: that value is
        # enumerated, so an empty array became $null and a single line a string (no .Count under StrictMode in 5.1).
        if ($ls.Count -gt 0 -and $ls[$ls.Count - 1] -eq '') { if ($ls.Count -gt 1) { $ls = @($ls[0..($ls.Count - 2)]) } else { $ls = @() } }
        return @{ Ok = $true; Lines = $ls; Error = '' }
    } catch {
        return @{ Ok = $false; Lines = @(); Error = "cannot read ${Path}: $($_.Exception.Message)" }
    }
}

function Get-AvbDbgLogLength {
    param([string]$Path)
    try { return [long](New-Object System.IO.FileInfo($Path)).Length } catch { return [long]-1 }
}

# Saves the bytes of the log from offset $From to its current end into $Destination (evidence of a section that could not
# be attributed); returns the saved lines as well.
function Save-AvbDbgLogRange {
    param([string]$Path, [long]$From, [string]$Destination)
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
        try {
            $start = [Math]::Max([long]0, [Math]::Min($From, $fs.Length))
            $null = $fs.Seek($start, [System.IO.SeekOrigin]::Begin)
            $out = [System.IO.File]::Create($Destination)
            try { $fs.CopyTo($out); $bytes = $out.Length } finally { $out.Dispose() }
        } finally { $fs.Dispose() }
        $read = Read-AvbDbgLog -Path $Destination
        return @{ Ok = $true; Bytes = [long]$bytes; From = $start; Lines = $read.Lines; Error = $read.Error }
    } catch {
        return @{ Ok = $false; Bytes = [long]0; From = $From; Lines = @(); Error = "cannot save ${Path} from byte ${From} to ${Destination}: $($_.Exception.Message)" }
    }
}
