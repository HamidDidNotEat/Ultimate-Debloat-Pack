# Logging: one timestamped log file per run in %ProgramData%\UDP\logs.
# While a run is in progress, every line is also queued for the log panel in the window.

function Initialize-UdpLog {
    param([Parameter(Mandatory)][hashtable]$Context)

    $logDir = Join-Path $env:ProgramData 'UDP\logs'
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
    $Context.LogDir = $logDir
    $Context.LogFile = Join-Path $logDir ('UDP_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Set-UdpLogContext -Context $Context
}

# The log functions need the context (log file path and UI queue). The background runspace loads
# these files again, so it calls this to point the functions at the same context.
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
    # The background preparation thread marks its lines, so they are not mistaken for the current step's.
    if ($ctx -and $ctx.LogPrefix) { $Message = "$($ctx.LogPrefix)$Message" }
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level.ToUpperInvariant(), $Message

    if ($ctx -and $ctx.LogFile) {
        $lock = $null
        if ($ctx.Sync) { $lock = $ctx.Sync.LogLock }
        if ($lock) { [System.Threading.Monitor]::Enter($lock) }
        try {
            # A second writer (for example an antivirus scan) can hold the file briefly, so retry a few times.
            for ($attempt = 1; $attempt -le 5; $attempt++) {
                try {
                    [System.IO.File]::AppendAllText($ctx.LogFile, $line + "`r`n", [System.Text.Encoding]::UTF8)
                    break
                }
                catch {
                    Start-Sleep -Milliseconds 50
                }
            }
        }
        finally {
            if ($lock) { [System.Threading.Monitor]::Exit($lock) }
        }
    }

    if ($ctx -and $ctx.Sync) {
        $ctx.Sync.LogQueue.Enqueue([pscustomobject]@{ Level = $Level; Text = $line })
    }
    elseif (-not $ctx -or -not $ctx.Quiet) {
        # No window yet (or a console-only action such as -RevertBrowserPolicies): print to the console.
        Write-Host $line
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
