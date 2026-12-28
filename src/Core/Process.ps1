# Starting external programs. UDP runs them strictly one at a time:
# - Invoke-UdpProcess: non-interactive tools, no visible window, output copied into the UDP log.
# - Invoke-UdpInteractiveProcess: tools the user works with; UDP waits until they are closed and
#   logs how long each one took to show its window and how long it stayed open.
# UDP never waits in silence: when a program shows no sign of life for too long, the Run page says
# so and offers to stop waiting.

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
        [switch]$Final,
        # Collects the lines, for a step that looks for something in them.
        [System.Collections.ArrayList]$Lines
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
    catch {
        # Another program (an antivirus) holds the file for a moment. The program that writes it is
        # fine, so this must not fail the step: the next look reads everything from here on.
        return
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
        if ($null -ne $Lines) { [void]$Lines.Add($clean) }
    }
}

function Invoke-UdpProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        [string]$Label,
        # Text for the Run page while the program works.
        [string]$Activity,
        # Receives the lines the program prints.
        [System.Collections.ArrayList]$Lines,
        # After this long without any output, UDP offers to stop the program.
        [int]$QuietSeconds = 420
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
    Start-UdpActivity
    if ($Activity) { Set-UdpActivity -Text $Activity }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()

    $readers = @(
        @{ Path = $outFile; Position = 0; Pending = '' },
        @{ Path = $errFile; Position = 0; Pending = '' }
    )
    $quiet = [System.Diagnostics.Stopwatch]::StartNew()
    $offered = $false
    try {
        while (-not $process.HasExited) {
            $seen = $readers[0].Position + $readers[1].Position
            foreach ($reader in $readers) { Read-UdpProcessOutput -Reader $reader -Lines $Lines }
            if ($readers[0].Position + $readers[1].Position -ne $seen) {
                $quiet.Restart()
                if ($offered) {
                    $offered = $false
                    if ($Activity) { Set-UdpActivity -Text $Activity } else { Stop-UdpActivity }
                }
            }
            if ($quiet.Elapsed.TotalSeconds -ge $QuietSeconds) {
                if (-not $offered) { Write-UdpLog "$Label has shown no sign of life for $(Format-UdpDuration $quiet.Elapsed); UDP keeps waiting unless you stop it." -Level Warning }
                $offered = $true
                Set-UdpActivity -Text "$Label has shown no sign of life for $([int][math]::Floor($quiet.Elapsed.TotalMinutes)) minutes. It may still be working. If you think it is stuck, stop it: UDP then goes on." -Button "Stop $Label"
                if (Test-UdpActivityClicked) {
                    Write-UdpLog "$Label was stopped by you." -Level Warning
                    $process.Kill()
                    [void]$process.WaitForExit(5000)
                    break
                }
            }
            Start-Sleep -Milliseconds 300
        }
        $process.WaitForExit()
    }
    finally { Stop-UdpActivity }
    foreach ($reader in $readers) { Read-UdpProcessOutput -Reader $reader -Final -Lines $Lines }

    Remove-Item -LiteralPath $outFile, $errFile, $inFile -Force -ErrorAction SilentlyContinue

    $exitCode = $process.ExitCode
    Write-UdpLog "$Label finished with exit code $exitCode after $(Format-UdpDuration $watch.Elapsed)" -Level Detail
    return $exitCode
}

# Asks a console program something and returns the text it prints, or nothing when it fails or takes
# too long. Without a line in the log or on the Run page: for questions in the background, whose
# answer can be long and is nobody else's business (a list of installed programs, for example).
# $RetryCode: an exit code that passes by itself. The program is then asked again, up to $Retries times.
function Get-UdpProcessText {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList, [int]$TimeoutSeconds = 90, [int]$RetryCode = 0, [int]$Retries = 2)

    $start = New-Object System.Diagnostics.ProcessStartInfo($FilePath, (Join-UdpArguments -ArgumentList $ArgumentList))
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $process = $null
    try {
        $process = [System.Diagnostics.Process]::Start($start)
        $text = $process.StandardOutput.ReadToEndAsync()
        if (-not $text.Wait($TimeoutSeconds * 1000) -or -not $process.WaitForExit(5000)) {
            $process.Kill()
            Write-UdpLog "$(Split-Path -Leaf $FilePath) $($ArgumentList[0]) did not answer within $TimeoutSeconds seconds." -Level Detail
            return $null
        }
        if ($process.ExitCode -ne 0 -and $process.ExitCode -eq $RetryCode -and $Retries -gt 0) {
            Start-Sleep -Milliseconds 700
            return (Get-UdpProcessText -FilePath $FilePath -ArgumentList $ArgumentList -TimeoutSeconds $TimeoutSeconds -RetryCode $RetryCode -Retries ($Retries - 1))
        }
        if ($process.ExitCode -ne 0) {
            Write-UdpLog ("$(Split-Path -Leaf $FilePath) $($ArgumentList[0]) had no answer (code 0x{0:X8})." -f $process.ExitCode) -Level Detail
            return $null
        }
        return $text.Result
    }
    catch {
        Write-UdpLog "Could not ask $(Split-Path -Leaf $FilePath): $($_.Exception.Message)" -Level Detail
        return $null
    }
    finally { if ($process) { $process.Dispose() } }
}

# Returns ExitCode, Shown (its window was seen) and Seconds (how long it was open).
# $Label: the tool's name in messages; the program's file name if not given.
# $OpenSeconds: how long the tool may take to show a window before UDP offers to stop waiting.
# $GoneSeconds: the same for a tool whose window has gone while it keeps running.
function Invoke-UdpInteractiveProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        # Some programs hand over to a second copy of themselves and exit; keep waiting while any
        # process with this name is still running.
        [string]$WaitForProcessName,
        [string]$Label,
        [int]$OpenSeconds = 30,
        [int]$GoneSeconds = 20
    )

    $arguments = Join-UdpArguments -ArgumentList $ArgumentList
    Write-UdpLog "Starting: $FilePath $arguments" -Level Detail
    $name = Split-Path -Leaf $FilePath
    if (-not $Label) { $Label = $name }

    $startParams = @{ FilePath = $FilePath; PassThru = $true; ErrorAction = 'Stop' }
    if ($arguments) { $startParams.ArgumentList = $arguments }
    if ($WorkingDirectory) { $startParams.WorkingDirectory = $WorkingDirectory }

    $started = Get-Date
    $process = Start-Process @startParams
    $null = $process.Handle
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Start-UdpActivity
    Set-UdpStepText "Opening $Label"

    $shown = $false
    $hadWindow = $false
    $empty = 0
    try {
        # 1. Until the tool shows a window: look twice a second, so the log says how long it took to
        #    open, and offer a way out if nothing appears.
        $offered = $false
        while ($true) {
            $ids = @(Get-UdpOtherProcessIds -Name $WaitForProcessName)
            if (-not $process.HasExited) { $ids += $process.Id }
            if ($ids.Count -eq 0) {
                # A tool that restarts itself is gone for a moment between its two copies.
                $empty++
                if (-not $WaitForProcessName -or $empty -ge 4) { break }
                Start-Sleep -Milliseconds 400
                continue
            }
            $empty = 0
            if (-not $hadWindow) { $hadWindow = Test-UdpProcessWindow -ProcessId $ids }
            $seen = Test-UdpWindowShown -ProcessId $ids
            # UI Automation did not answer: a process that has a window is good enough.
            if ($null -eq $seen) { $seen = $hadWindow }
            if ($seen) {
                $shown = $true
                Write-UdpLog "$name showed its window after $(Format-UdpDuration $watch.Elapsed)" -Level Detail
                break
            }
            if ($watch.Elapsed.TotalSeconds -ge $OpenSeconds) {
                if (-not $offered) { Write-UdpLog "$name has not shown a window after $OpenSeconds seconds; UDP keeps waiting for it unless you stop it." -Level Info }
                $offered = $true
                Set-UdpActivity -Text "$Label has not opened its window yet. It may still be starting. If nothing appears, stop waiting: UDP closes it and goes on with the next step." -Button 'Stop waiting'
            }
            $closing = $script:UdpLogContext.Sync.Aborted
            if ((Test-UdpActivityClicked) -or $closing) {
                Stop-UdpStartedProcess -Process $process -Name $WaitForProcessName -Since $started
                if ($closing) { throw (New-Object System.OperationCanceledException('Not finished: UDP was being closed.')) }
                throw "$Label did not open a window and was closed."
            }
            Start-Sleep -Milliseconds 500
        }
        Stop-UdpActivity
        if ($shown) { Set-UdpStepText "$Label is open. UDP goes on when you close it." -Waiting }

        # If the PC restarts from here on, this tool was in your hands: a continued run leaves it out.
        if ($shown -and $script:UdpLogContext.CurrentStepId) { Set-UdpRunRecordStep -Context $script:UdpLogContext -Id $script:UdpLogContext.CurrentStepId -Status 'Opened' }

        # 2. Until it is closed. A tool can also close its window and stay behind without one (in the
        #    notification area, for example), and UDP must not wait for that forever.
        $gone = [System.Diagnostics.Stopwatch]::StartNew()
        # How often each of its windows was seen. A new window first gets a second to find its size.
        $looks = @{}
        while ($true) {
            $ids = @(Get-UdpOtherProcessIds -Name $WaitForProcessName)
            if (-not $process.HasExited) { $ids += $process.Id }
            if ($ids.Count -eq 0) {
                $empty++
                if (-not $WaitForProcessName -or $empty -ge 4) { break }
                Start-Sleep -Milliseconds 400
                continue
            }
            $empty = 0
            $windows = @(Get-UdpProcessWindow -ProcessId $ids)
            if ($windows.Count -gt 0) {
                if ($gone.Elapsed.TotalSeconds -ge $GoneSeconds) { Stop-UdpActivity }
                $gone.Restart()
                $area = $script:UdpLogContext.Sync.GuideArea
                foreach ($window in $windows) {
                    if (-not $area -or $looks["$window"] -gt 2) { continue }
                    $looks["$window"]++
                    if ($looks["$window"] -eq 3) { [void](Move-UdpWindowBeside -Window $window -Area $area) }
                }
            }
            elseif ($gone.Elapsed.TotalSeconds -ge $GoneSeconds) {
                Set-UdpActivity -Text "$Label has no window any more but is still running. If you are done with it, go on with the next step." -Button 'Go on'
                if (Test-UdpActivityClicked) {
                    Write-UdpLog "$name was still running without a window; you chose to go on." -Level Info
                    break
                }
            }
            Start-Sleep -Milliseconds 500
        }
    }
    finally {
        Stop-UdpActivity
        # The tool is closed, so its instructions go too.
        if ($script:UdpLogContext.Sync) { $script:UdpLogContext.Sync.Guide = $null }
    }

    $open = Format-UdpDuration $watch.Elapsed
    if ($shown) { Write-UdpLog "$name was closed; it was open for $open" -Level Detail }
    else { Write-UdpLog "$name was closed after $open (no window was seen)" -Level Detail }

    # Bring UDP's window back in front, so the next guide or step is not hidden behind other windows.
    $sync = $script:UdpLogContext.Sync
    if ($sync) { $sync.BringToFront = $true }
    $exitCode = 0
    if ($process.HasExited) { $exitCode = $process.ExitCode }
    return [pscustomobject]@{ ExitCode = $exitCode; Shown = ($shown -or $hadWindow); Seconds = $watch.Elapsed.TotalSeconds }
}

# The result of a step whose tool you used yourself. A tool that ended at once without ever showing
# a window did not work, whatever its exit code says.
function New-UdpToolResult {
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Name, [string]$Note = '')
    if (-not $Run.Shown -and $Run.Seconds -lt 15) {
        return New-UdpStepResult -Status Failed -Message "$Name ended after $([int][math]::Ceiling($Run.Seconds)) seconds without showing a window (exit code $($Run.ExitCode)). Your antivirus may have blocked it: look at its messages, then try this step again."
    }
    return New-UdpStepResult -Status Success -Message "$Name was opened and closed.$Note"
}

function Get-UdpOtherProcessIds {
    param([string]$Name)
    if (-not $Name) { return @() }
    return @(Get-Process -Name $Name -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
}

# Closes a program UDP started, and the copies of it that appeared since. A copy that was already
# open before is yours and stays.
function Stop-UdpStartedProcess {
    param($Process, [string]$Name, [datetime]$Since)
    try { if (-not $Process.HasExited) { $Process.Kill() } }
    catch { Write-UdpLog "Could not close process $($Process.Id): $($_.Exception.Message)" -Level Warning }
    if (-not $Name) { return }
    foreach ($copy in @(Get-Process -Name $Name -ErrorAction SilentlyContinue)) {
        try { if ($copy.StartTime -ge $Since) { $copy.Kill() } } catch { }
    }
}

# The main window of each of these processes that has one, minimized or not. Much lighter than
# Test-UdpWindowShown, so it can be asked the whole time a tool is open.
function Get-UdpProcessWindow {
    param([int[]]$ProcessId)
    foreach ($process in @(Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)) {
        if ($process.MainWindowHandle -ne [IntPtr]::Zero) { $process.MainWindowHandle }
    }
}

function Test-UdpProcessWindow {
    param([int[]]$ProcessId)
    return (@(Get-UdpProcessWindow -ProcessId $ProcessId).Count -gt 0)
}

# Moves a tool's window out from under UDP's instructions, which are at the right edge of the screen
# ($Area, in pixels). Only when the two overlap; it is made narrower only when there is not enough room
# next to them. Returns whether it was moved. With UI Automation, like Test-UdpWindowShown below.
function Move-UdpWindowBeside {
    param([Parameter(Mandatory)][IntPtr]$Window, [Parameter(Mandatory)]$Area)
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
        $element = [System.Windows.Automation.AutomationElement]::FromHandle($Window)
        $tool = $element.Current.BoundingRectangle
        if ($tool.IsEmpty -or -not $tool.IntersectsWith($Area)) { return $false }
        $pattern = $null
        if (-not $element.TryGetCurrentPattern([System.Windows.Automation.TransformPattern]::Pattern, [ref]$pattern) -or -not $pattern.Current.CanMove) { return $false }
        $middle = New-Object System.Drawing.Point([int]($Area.Left + $Area.Width / 2), [int]($Area.Top + $Area.Height / 2))
        $left = [System.Windows.Forms.Screen]::FromPoint($middle).WorkingArea.Left
        $room = $Area.Left - $left
        # You moved the instructions to the left side, or the screen is small: both windows stay as they are.
        if ($room -lt 600) { return $false }
        if ($tool.Width -gt $room) {
            if (-not $pattern.Current.CanResize) { return $false }
            $pattern.Resize($room, $tool.Height)
            $tool = $element.Current.BoundingRectangle
        }
        $pattern.Move([math]::Max($left, $left + ($room - $tool.Width) / 2), $tool.Top)
        return $true
    }
    catch {
        # It stays where it is: the instructions can be moved too.
        return $false
    }
}

# The same for a window UDP did not start as a program of its own, such as Windows' settings or a page in
# your browser: the one in front, unless it is UDP's own or the desktop.
function Move-UdpFrontWindowBeside {
    param($Area)
    if (-not $Area) { return $false }
    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
        $desktop = [System.Windows.Automation.AutomationElement]::RootElement
        # What has the keyboard, and from there up to its window.
        $window = [System.Windows.Automation.AutomationElement]::FocusedElement
        while ($window) {
            $parent = $walker.GetParent($window)
            if (-not $parent -or $parent -eq $desktop) { break }
            $window = $parent
        }
        if (-not $window -or $window.Current.ProcessId -eq $PID -or $window.Current.ClassName -in 'Progman', 'WorkerW', 'Shell_TrayWnd') { return $false }
        return (Move-UdpWindowBeside -Window ([IntPtr]$window.Current.NativeWindowHandle) -Area $Area)
    }
    catch { return $false }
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
