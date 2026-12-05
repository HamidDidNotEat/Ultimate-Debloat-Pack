# Starting external programs. UDP runs them strictly one at a time:
# - Invoke-UdpProcess: non-interactive tools, no visible window, output copied into the UDP log.
# - Invoke-UdpInteractiveProcess: tools the user works with; UDP waits until they are closed and
#   logs how long each one took to show its window and how long it stayed open.

# Quotes one command-line argument so the target program receives it unchanged.
function Format-UdpArgument {
    param([AllowEmptyString()][string]$Value)
    if ($Value -eq '') { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Join-UdpArguments {
    param([string[]]$ArgumentList)
    if (-not $ArgumentList) { return '' }
    return (($ArgumentList | ForEach-Object { Format-UdpArgument $_ }) -join ' ')
}

# Block characters U+2580..U+259F, which winget uses to draw progress bars.
$script:UdpBlockCharPattern = '[' + [char]0x2580 + '-' + [char]0x259F + ']'

# Removes terminal colour and cursor codes (ESC [ ...) that some scripts print, so the log stays readable.
function ConvertTo-UdpPlainText {
    param([AllowEmptyString()][string]$Text)
    return ($Text -replace '\x1b\[[0-9;?]*[ -/]*[@-~]', '')
}

# Reads what was appended to a redirected output file since the last call and logs complete lines.
function Read-UdpProcessOutput {
    param(
        [Parameter(Mandatory)][hashtable]$Reader,
        [switch]$Final
    )

    if (-not (Test-Path -LiteralPath $Reader.Path)) { return }

    $stream = $null
    try {
        $stream = New-Object System.IO.FileStream($Reader.Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        if ($stream.Length -le $Reader.Position) { return }
        [void]$stream.Seek($Reader.Position, [System.IO.SeekOrigin]::Begin)
        $buffer = New-Object byte[] ($stream.Length - $Reader.Position)
        $read = $stream.Read($buffer, 0, $buffer.Length)
        $Reader.Position += $read
    }
    finally {
        if ($stream) { $stream.Dispose() }
    }

    # Tools write either UTF-8 or the console code page; try UTF-8 first.
    $text = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read)
    if ($text.IndexOf([char]0xFFFD) -ge 0) {
        $text = [Console]::OutputEncoding.GetString($buffer, 0, $read)
    }

    $text = $Reader.Pending + $text
    $parts = @($text -split "`r`n|`n|`r")
    if ($Final) { $Reader.Pending = '' }
    else {
        # The last part may be an unfinished line; keep it for the next read.
        $Reader.Pending = $parts[-1]
        if ($parts.Count -gt 1) { $parts = $parts[0..($parts.Count - 2)] }
        else { $parts = @() }
    }

    foreach ($part in $parts) {
        $clean = (ConvertTo-UdpPlainText $part).Trim()
        if ($clean -eq '') { continue }
        # Skip spinner and progress-bar lines (winget draws them with block characters).
        if ($clean -match '^[\-\\|/\s]+$') { continue }
        if ($clean -match $script:UdpBlockCharPattern) { continue }
        Write-UdpLog "  $clean" -Level Detail
    }
}

function Invoke-UdpProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        [string]$Label
    )

    if (-not $Label) { $Label = Split-Path -Leaf $FilePath }
    $arguments = Join-UdpArguments -ArgumentList $ArgumentList
    Write-UdpLog "Running: $FilePath $arguments" -Level Detail

    $workDir = $script:UdpLogContext.WorkDir
    if (-not (Test-Path -LiteralPath $workDir)) { New-Item -ItemType Directory -Path $workDir -Force | Out-Null }
    $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $outFile = Join-Path $workDir "process_$id.out.txt"
    $errFile = Join-Path $workDir "process_$id.err.txt"
    # Input comes from an empty file: a tool that unexpectedly waits for a key press then fails
    # (and shows up in the log) instead of waiting forever in a window nobody can see.
    $inFile = Join-Path $workDir "process_$id.in.txt"
    [System.IO.File]::WriteAllText($inFile, '')

    $startParams = @{
        FilePath               = $FilePath
        WindowStyle            = 'Hidden'
        PassThru               = $true
        RedirectStandardInput  = $inFile
        RedirectStandardOutput = $outFile
        RedirectStandardError  = $errFile
        ErrorAction            = 'Stop'
    }
    if ($arguments) { $startParams.ArgumentList = $arguments }
    if ($WorkingDirectory) { $startParams.WorkingDirectory = $WorkingDirectory }

    $process = Start-Process @startParams
    # Reading Handle once makes ExitCode available after the process ends (known PowerShell quirk).
    $null = $process.Handle
    $watch = [System.Diagnostics.Stopwatch]::StartNew()

    $readers = @(
        @{ Path = $outFile; Position = 0; Pending = '' },
        @{ Path = $errFile; Position = 0; Pending = '' }
    )
    while (-not $process.HasExited) {
        foreach ($reader in $readers) { Read-UdpProcessOutput -Reader $reader }
        Start-Sleep -Milliseconds 300
    }
    $process.WaitForExit()
    foreach ($reader in $readers) { Read-UdpProcessOutput -Reader $reader -Final }

    Remove-Item -LiteralPath $outFile, $errFile, $inFile -Force -ErrorAction SilentlyContinue

    $exitCode = $process.ExitCode
    Write-UdpLog "$Label finished with exit code $exitCode after $(Format-UdpDuration $watch.Elapsed)" -Level Detail
    return $exitCode
}

function Invoke-UdpInteractiveProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        # Some programs hand over to a second copy of themselves and exit; keep waiting while any
        # process with this name is still running.
        [string]$WaitForProcessName
    )

    $arguments = Join-UdpArguments -ArgumentList $ArgumentList
    Write-UdpLog "Starting: $FilePath $arguments" -Level Detail
    $name = Split-Path -Leaf $FilePath

    $startParams = @{ FilePath = $FilePath; PassThru = $true; ErrorAction = 'Stop' }
    if ($arguments) { $startParams.ArgumentList = $arguments }
    if ($WorkingDirectory) { $startParams.WorkingDirectory = $WorkingDirectory }

    $process = Start-Process @startParams
    $null = $process.Handle
    $watch = [System.Diagnostics.Stopwatch]::StartNew()

    # Until the tool shows a window, look twice a second, so the log says how long it took to open.
    $shown = $false
    $longWaitLogged = $false
    while ($true) {
        $others = @()
        if ($WaitForProcessName) { $others = @(Get-Process -Name $WaitForProcessName -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }) }
        if ($process.HasExited -and $others.Count -eq 0) { break }
        $seen = Test-UdpWindowShown -ProcessId (@($process.Id) + $others)
        if ($null -eq $seen) {
            Write-UdpLog "UDP cannot see the windows of $name here, so the log has no opening time for it." -Level Detail
            break
        }
        if ($seen) {
            $shown = $true
            Write-UdpLog "$name showed its window after $(Format-UdpDuration $watch.Elapsed)" -Level Detail
            break
        }
        if (-not $longWaitLogged -and $watch.Elapsed.TotalSeconds -ge 30) {
            $longWaitLogged = $true
            Write-UdpLog "$name has not shown a window after 30 seconds; UDP keeps waiting for it." -Level Info
        }
        Start-Sleep -Milliseconds 500
    }

    $process.WaitForExit()
    if ($WaitForProcessName) {
        while (Get-Process -Name $WaitForProcessName -ErrorAction SilentlyContinue) {
            Start-Sleep -Seconds 1
        }
    }

    $open = Format-UdpDuration $watch.Elapsed
    if ($shown) { Write-UdpLog "$name was closed; it was open for $open" -Level Detail }
    else { Write-UdpLog "$name was closed after $open (no window was seen)" -Level Detail }

    # Bring UDP's window back in front, so the next guide or step is not hidden behind other windows.
    $sync = $script:UdpLogContext.Sync
    if ($sync) { $sync.BringToFront = $true }
    return $process.ExitCode
}

# True when one of these processes shows a window a person can see: a top-level window on screen
# (not hidden, not minimized, not empty) with a title, and not a console window. Uses Windows UI
# Automation, which is part of .NET like WPF, so nothing is compiled at run time. Returns $null
# when UI Automation cannot be used, so the caller stops asking.
function Test-UdpWindowShown {
    param([int[]]$ProcessId)
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $root = [System.Windows.Automation.AutomationElement]::RootElement
        foreach ($id in @($ProcessId | Select-Object -Unique)) {
            $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $id)
            foreach ($element in $root.FindAll([System.Windows.Automation.TreeScope]::Children, $condition)) {
                try {
                    $current = $element.Current
                    if ($current.IsOffscreen -or -not $current.Name -or $current.ClassName -eq 'ConsoleWindowClass') { continue }
                    $rect = $current.BoundingRectangle
                    if ($rect.IsEmpty -or $rect.Width -le 0 -or $rect.Height -le 0) { continue }
                    # UI Automation reports a minimized window as on screen; its window state says otherwise.
                    $pattern = $null
                    if ($element.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern, [ref]$pattern) -and
                        $pattern.Current.WindowVisualState -eq [System.Windows.Automation.WindowVisualState]::Minimized) { continue }
                    return $true
                }
                catch {
                    # The window closed while it was being read.
                }
            }
        }
        return $false
    }
    catch {
        return $null
    }
}
