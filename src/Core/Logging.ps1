# Logging: one timestamped log file for every start of UDP, in %ProgramData%\UDP\logs.
# While UDP has a window, every line is also queued for the log panel in it.

# Dates in file names, logs and names of restore points: the same in every Windows language. Some languages
# have another calendar, where 2026 is 2569, or other signs between hours and minutes.
function Format-UdpTime {
    param([Parameter(Mandatory)][string]$Format, [datetime]$Time = (Get-Date))
    return $Time.ToString($Format, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Initialize-UdpLog {
    param([Parameter(Mandatory)][hashtable]$Context)

    $logDir = Join-Path (Get-UdpDataFolder) 'logs'
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    $Context.LogDir = $logDir
    $Context.LogFile = Join-Path $logDir "UDP_$(Format-UdpTime 'yyyyMMdd_HHmmss').log"
    $Context.Log = New-UdpLogWriter -Path $Context.LogFile
    Set-UdpLogContext -Context $Context
}

# The log file as all threads share it: opened once and kept open, so an antivirus that looks at it cannot
# lock UDP out. Waiting: text that could not be written yet, because the disk is full for example.
function New-UdpLogWriter {
    param([Parameter(Mandatory)][string]$Path)
    return @{ Path = $Path; Stream = $null; Waiting = (New-Object System.Text.StringBuilder); Lock = (New-Object object) }
}

function Add-UdpLogText {
    param([Parameter(Mandatory)][hashtable]$Log, [string]$Text)
    [System.Threading.Monitor]::Enter($Log.Lock)
    try {
        [void]$Log.Waiting.Append($Text)
        try {
            if (-not $Log.Stream) {
                # Append only: Windows then always writes at the end, whoever else has the file open.
                $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
                $Log.Stream = New-Object System.IO.FileStream($Log.Path, [System.IO.FileMode]::Append, [System.Security.AccessControl.FileSystemRights]::AppendData, $share, 4096, [System.IO.FileOptions]::None)
                if ((New-Object System.IO.FileInfo($Log.Path)).Length -eq 0) { $Log.Stream.Write([byte[]](0xEF, 0xBB, 0xBF), 0, 3) }
            }
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($Log.Waiting.ToString())
            $Log.Stream.Write($bytes, 0, $bytes.Length)
            $Log.Stream.Flush()
            [void]$Log.Waiting.Clear()
        }
        catch {
            # The next line brings this one along.
            if ($Log.Stream) { try { $Log.Stream.Dispose() } catch { } }
            $Log.Stream = $null
            # For a very long time: the oldest half goes, and the log says so.
            if ($Log.Waiting.Length -gt 8MB) { [void]$Log.Waiting.Remove(0, 4MB).Insert(0, "(Lines are missing here: this file could not be written for too long.)`r`n") }
        }
    }
    finally { [System.Threading.Monitor]::Exit($Log.Lock) }
}

function Close-UdpLog {
    param([Parameter(Mandatory)][hashtable]$Context)
    if (-not $Context.Log -or -not $Context.Log.Stream) { return }
    $Context.Log.Stream.Dispose()
    $Context.Log.Stream = $null
}

# The log functions need the context (the log and the UI queue). A background thread loads these files
# again, so it calls this to point the functions at the same log.
function Set-UdpLogContext {
    param([Parameter(Mandatory)][hashtable]$Context)
    $script:UdpLogContext = $Context
}

function Write-UdpLog {
    param(
        [Parameter(Mandatory, Position = 0)][AllowEmptyString()][string]$Message,
        [ValidateSet('Info', 'Step', 'Success', 'Warning', 'Error', 'Detail', 'DryRun')]
        [string]$Level = 'Info'
    )

    $ctx = $script:UdpLogContext
    # The background threads mark their lines, so they are not mistaken for the current step's.
    if ($ctx -and $ctx.LogPrefix) { $Message = "$($ctx.LogPrefix)$Message" }
    $line = '{0} [{1}] {2}' -f (Format-UdpTime 'yyyy-MM-dd HH:mm:ss'), $Level.ToUpperInvariant(), $Message

    if ($ctx -and $ctx.Log) { Add-UdpLogText -Log $ctx.Log -Text "$line`r`n" }

    if ($ctx -and $ctx.Sync) {
        $ctx.Sync.LogQueue.Enqueue([pscustomobject]@{ Level = $Level; Text = $line })
    }
    elseif (-not $ctx -or -not $ctx.Quiet) {
        # No window yet (or a console-only action such as -RevertBrowserPolicies): print to the console.
        Write-Host $line
    }
}

# Logs and reports of long ago go; the newest ones always stay. $Days: how old the others may be.
function Remove-UdpOldFiles {
    param([int]$Days = 90)
    $before = (Get-Date).AddDays(-$Days)
    foreach ($place in @(@('logs', 'UDP_*.log', 30), @('logs\Win11Debloat', '*', 10), @('reports', 'report_*', 30))) {
        $folder = Join-Path (Get-UdpDataFolder) $place[0]
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        $old = @(Get-ChildItem -LiteralPath $folder -Filter $place[1] | Sort-Object -Property LastWriteTime -Descending | Select-Object -Skip $place[2] | Where-Object { $_.LastWriteTime -lt $before })
        foreach ($item in $old) { Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# Durations in log lines, the same in every Windows language: "2.4 s", "37 s", "16 min 11 s".
function Format-UdpDuration {
    param([TimeSpan]$Duration)
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $seconds = $Duration.TotalSeconds
    if ($seconds -lt 9.95) { return [string]::Format($invariant, '{0:0.0} s', $seconds) }
    $whole = [int][math]::Round($seconds)
    if ($whole -lt 60) { return "$whole s" }
    return [string]::Format($invariant, '{0} min {1:00} s', [math]::Floor($whole / 60), $whole % 60)
}

# The log line written once UDP's window is first drawn: how long it took to appear, and where the
# time went. $Timing holds the moments UDP.ps1 noted (ScriptStart, Splash, Loaded, Checked, Shown,
# and ProcessStart when this PowerShell process was started to run UDP).
function Get-UdpStartupTimingText {
    param([Parameter(Mandatory)][hashtable]$Timing)
    $parts = @()
    $from = $Timing.ScriptStart
    if ($Timing.ProcessStart -and $Timing.ProcessStart -le $Timing.ScriptStart) {
        $parts += "PowerShell start $(Format-UdpDuration ($Timing.ScriptStart - $Timing.ProcessStart))"
        $from = $Timing.ProcessStart
    }
    $parts += "loading UDP $(Format-UdpDuration ($Timing.Loaded - $Timing.ScriptStart))"
    $parts += "checking this PC $(Format-UdpDuration ($Timing.Checked - $Timing.Loaded))"
    $parts += "opening the window $(Format-UdpDuration ($Timing.Shown - $Timing.Checked))"
    $starting = ''
    if ($Timing.Splash) { $starting = " (the 'UDP is starting' window after $(Format-UdpDuration ($Timing.Splash - $from)))" }
    return "UDP's window appeared $(Format-UdpDuration ($Timing.Shown - $from)) after start$($starting): $($parts -join ', ')"
}
