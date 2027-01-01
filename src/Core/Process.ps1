# Starting external programs, and ending them. UDP runs them strictly one at a time:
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

# One line of a tool's output. $Raw has one character per byte. Tools write either UTF-8 or the code page
# of the console, and what is no correct UTF-8 is the other one.
$script:UdpRawText = [System.Text.Encoding]::GetEncoding(28591)
$script:UdpStrictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)
function ConvertFrom-UdpRawLine {
    param([AllowEmptyString()][string]$Raw)
    $bytes = $script:UdpRawText.GetBytes($Raw)
    try { return $script:UdpStrictUtf8.GetString($bytes) } catch { return [Console]::OutputEncoding.GetString($bytes) }
}

# Reads what was appended to a redirected output file since the last call and logs complete lines.
# $Reader: Path, Position (what was read already), Pending (the beginning of a line that is not finished).
function Read-UdpProcessOutput {
    param(
        [Parameter(Mandatory)][hashtable]$Reader,
        [switch]$Final,
        # Collects the lines, for a step that looks for something in them.
        [System.Collections.ArrayList]$Lines
    )

    $text = New-Object System.Text.StringBuilder
    [void]$text.Append([string]$Reader.Pending)
    $stream = $null
    try {
        if (Test-Path -LiteralPath $Reader.Path) {
            $stream = New-Object System.IO.FileStream($Reader.Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            [void]$stream.Seek($Reader.Position, [System.IO.SeekOrigin]::Begin)
            $buffer = New-Object byte[] 65536
            while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $Reader.Position += $read
                [void]$text.Append($script:UdpRawText.GetString($buffer, 0, $read))
            }
        }
    }
    catch {
        # Another program (an antivirus) holds the file for a moment. The program that writes it is
        # fine, so this must not fail the step: the next look reads everything from here on.
    }
    finally {
        if ($stream) { $stream.Dispose() }
    }

    $parts = @($text.ToString() -split "`r`n|`n|`r")
    $Reader.Pending = ''
    if (-not $Final) {
        # The last part may be an unfinished line; keep it for the next read.
        $Reader.Pending = $parts[-1]
        if ($parts.Count -gt 1) { $parts = $parts[0..($parts.Count - 2)] }
        else { $parts = @() }
    }

    foreach ($part in $parts) {
        $clean = (ConvertTo-UdpPlainText (ConvertFrom-UdpRawLine $part)).Trim()
        if ($clean -eq '') { continue }
        # Skip spinner and progress-bar lines (winget draws them with block characters).
        if ($clean -match '^[\-\\|/\s]+$') { continue }
        if ($clean -match $script:UdpBlockCharPattern) { continue }
        Write-UdpLog "  $clean" -Level Detail
        if ($null -ne $Lines) { [void]$Lines.Add($clean) }
    }
}

# ---------------------------------------------------------------- ending programs

# What Invoke-UdpProcess returns when you stopped the program. No program ends with this code.
$script:UdpStoppedCode = -2000000001

# A program and everything it has started, and what those have started. Windows remembers who started a
# program, also after that one has ended. $Since: it gives the numbers of ended programs to new ones, so
# nothing older counts. Each entry has ProcessId and Name.
function Get-UdpProcessTree {
    param([Parameter(Mandatory)][int[]]$ProcessId, [datetime]$Since = [datetime]::MinValue)
    $all = @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, ParentProcessId, CreationDate, Name -OperationTimeoutSec 10 -ErrorAction Stop)
    $tree = @{}
    foreach ($id in $ProcessId) { $tree[$id] = $true }
    do {
        $count = $tree.Count
        foreach ($entry in $all) { if ($tree.ContainsKey([int]$entry.ParentProcessId) -and $entry.CreationDate -ge $Since) { $tree[[int]$entry.ProcessId] = $true } }
    } while ($tree.Count -gt $count)
    foreach ($entry in $all) { if ($tree.ContainsKey([int]$entry.ProcessId)) { [pscustomobject]@{ ProcessId = [int]$entry.ProcessId; Name = [string]$entry.Name } } }
}

# Ends a program together with everything it has started. Without that, the setup that winget is running,
# for example, would go on. Returns whether the program has ended.
function Stop-UdpProcessTree {
    param([Parameter(Mandatory)]$Process)
    $known = @($Process.Id)
    # Twice: something can have been started just before the first time.
    foreach ($round in 1, 2) {
        try { $known = @(@($known) + @(Get-UdpProcessTree -ProcessId $known -Since $Process.StartTime.AddSeconds(-1) | ForEach-Object { $_.ProcessId }) | Select-Object -Unique) }
        catch { Write-UdpLog "Windows does not say what process $($Process.Id) has started: $($_.Exception.Message)" -Level Detail }
        foreach ($id in $known) { try { [System.Diagnostics.Process]::GetProcessById($id).Kill() } catch { } }
    }
    $ended = $true
    try { $ended = $Process.WaitForExit(5000) } catch { }
    if (-not $ended) { Write-UdpLog "Process $($Process.Id) could not be ended." -Level Warning }
    return $ended
}

# ---------------------------------------------------------------- hidden programs

function Invoke-UdpProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        # Its name in the log; Name: what the window calls it; StopText: the button that ends it.
        [string]$Label,
        [string]$Name,
        [string]$StopText,
        # Text for the Run page while the program works.
        [string]$Activity,
        # Receives the lines the program prints.
        [System.Collections.ArrayList]$Lines,
        # After this long without any output, or after this long altogether, UDP offers to stop the program.
        [int]$QuietSeconds = 420,
        [int]$LongSeconds = 2700
    )

    if (-not $Label) { $Label = Split-Path -Leaf $FilePath }
    if (-not $Name) { $Name = $Label }
    if (-not $StopText) { $StopText = "Stop $Name" }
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

    $readers = @(
        @{ Path = $outFile; Position = 0; Pending = '' },
        @{ Path = $errFile; Position = 0; Pending = '' }
    )
    $process = $null
    $stopped = $false
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $process = Start-Process @startParams
        # Reading Handle once makes ExitCode available after the process ends (known PowerShell quirk).
        $null = $process.Handle
        Start-UdpActivity
        if ($Activity) { Set-UdpActivity -Text $Activity }
        $quiet = [System.Diagnostics.Stopwatch]::StartNew()
        $offered = $false
        while (-not $process.HasExited) {
            $seen = $readers[0].Position + $readers[1].Position
            foreach ($reader in $readers) { Read-UdpProcessOutput -Reader $reader -Lines $Lines }
            if ($readers[0].Position + $readers[1].Position -ne $seen) { $quiet.Restart() }
            # You are closing UDP and do not want to wait for this step any more.
            if (Test-UdpStopNow) {
                [void](Stop-UdpProcessTree -Process $process)
                throw (New-Object System.OperationCanceledException('Not finished: UDP was being closed.'))
            }

            $isQuiet = $quiet.Elapsed.TotalSeconds -ge $QuietSeconds
            if ($isQuiet -or $watch.Elapsed.TotalSeconds -ge $LongSeconds) {
                $text = "$Name has been working for $([int][math]::Floor($watch.Elapsed.TotalMinutes)) minutes, which is unusually long."
                if ($isQuiet) { $text = "$Name has shown no sign of life for $([int][math]::Floor($quiet.Elapsed.TotalMinutes)) minutes. It may still be working, on a slow internet connection for example." }
                if (-not $offered) { Write-UdpLog "$text UDP keeps waiting unless you stop it." -Level Warning }
                $offered = $true
                Set-UdpActivity -Text "$text If you think it is stuck, stop it: UDP then goes on." -Button $StopText
                if (Test-UdpActivityClicked) {
                    Write-UdpLog "$Name was stopped by you." -Level Warning
                    $stopped = $true
                    [void](Stop-UdpProcessTree -Process $process)
                    break
                }
            }
            elseif ($offered) {
                $offered = $false
                if ($Activity) { Set-UdpActivity -Text $Activity } else { Stop-UdpActivity }
            }
            Start-Sleep -Milliseconds 300
        }
        if (-not $stopped) { $process.WaitForExit() }
    }
    finally {
        # Something went wrong in here: nobody would be left to stop a program that no one can see.
        if ($process -and -not $stopped -and -not $process.HasExited) { [void](Stop-UdpProcessTree -Process $process) }
        Stop-UdpActivity
        foreach ($reader in $readers) { Read-UdpProcessOutput -Reader $reader -Final -Lines $Lines }
        Remove-Item -LiteralPath $outFile, $errFile, $inFile -Force -ErrorAction SilentlyContinue
    }

    if ($stopped) { return $script:UdpStoppedCode }
    Write-UdpLog "$Label finished with exit code $($process.ExitCode) after $(Format-UdpDuration $watch.Elapsed)" -Level Detail
    return $process.ExitCode
}

# Asks a console program something and returns the text it prints, or nothing when it fails or takes
# too long. Without a line in the log or on the Run page: for questions in the background, whose
# answer can be long and is nobody else's business (a list of installed programs, for example).
# $RetryCode: an exit code that passes by itself. The program is then asked again, up to $Retries times.
# $CanStop: the skip button of the step that asks counts while it waits.
function Get-UdpProcessText {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList, [int]$TimeoutSeconds = 90, [int]$RetryCode = 0, [int]$Retries = 2, [switch]$CanStop)

    $start = New-Object System.Diagnostics.ProcessStartInfo($FilePath, (Join-UdpArguments -ArgumentList $ArgumentList))
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $process = $null
    try {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $process = [System.Diagnostics.Process]::Start($start)
        $text = $process.StandardOutput.ReadToEndAsync()
        while (-not $text.Wait(200)) {
            if ($CanStop) { Assert-UdpNotStopped }
            if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) { break }
        }
        if (-not $text.IsCompleted -or -not $process.WaitForExit(5000)) {
            Write-UdpLog "$(Split-Path -Leaf $FilePath) $($ArgumentList[0]) did not answer within $TimeoutSeconds seconds." -Level Detail
            return $null
        }
        if ($process.ExitCode -ne 0 -and $process.ExitCode -eq $RetryCode -and $Retries -gt 0) {
            Start-Sleep -Milliseconds 700
            return (Get-UdpProcessText -FilePath $FilePath -ArgumentList $ArgumentList -TimeoutSeconds $TimeoutSeconds -RetryCode $RetryCode -Retries ($Retries - 1) -CanStop:$CanStop)
        }
        if ($process.ExitCode -ne 0) {
            Write-UdpLog ("$(Split-Path -Leaf $FilePath) $($ArgumentList[0]) had no answer (code 0x{0:X8})." -f $process.ExitCode) -Level Detail
            return $null
        }
        return $text.Result
    }
    catch [System.OperationCanceledException] { throw }
    catch {
        Write-UdpLog "Could not ask $(Split-Path -Leaf $FilePath): $($_.Exception.Message)" -Level Detail
        return $null
    }
    finally {
        if ($process) {
            try { if (-not $process.HasExited) { [void](Stop-UdpProcessTree -Process $process) } } catch { }
            $process.Dispose()
        }
    }
}

# ---------------------------------------------------------------- tools you work with

# Returns ExitCode, Shown (its window was seen) and Seconds (how long it was open).
# $Label: the tool's name in messages; the program's file name if not given.
# $OpenSeconds: how long the tool may take to show a window before UDP offers to stop waiting.
# $GoneSeconds: the same for a tool whose window has gone while it keeps running.
function Invoke-UdpInteractiveProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList,
        [string]$WorkingDirectory,
        # Some programs hand over to a second copy of themselves and exit; keep waiting while such a
        # copy is still running.
        [string]$WaitForProcessName,
        # A setup that the tool starts and that goes on after the tool is closed.
        [string]$WaitForChildName,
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

    # A copy that is open already is yours: UDP does not wait for it.
    $yours = @(Get-UdpOtherProcessIds -Name $WaitForProcessName)
    $started = Get-Date
    $process = Start-Process @startParams
    $null = $process.Handle
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Start-UdpActivity
    Set-UdpStepText "Opening $Label"

    $shown = $false
    $hadWindow = $false
    $empty = 0
    $known = @{ $process.Id = $true }
    try {
        # 1. Until the tool shows a window: look twice a second, so the log says how long it took to
        #    open, and offer a way out if nothing appears.
        $offered = $false
        while ($true) {
            $ids = @(Get-UdpOtherProcessIds -Name $WaitForProcessName -Except $yours)
            if (-not $process.HasExited) { $ids += $process.Id }
            foreach ($id in $ids) { $known[$id] = $true }
            if ($ids.Count -eq 0) {
                # A tool that restarts itself is gone for a moment between its two copies.
                $empty++
                if (-not $WaitForProcessName -or $empty -ge 4) {
                    if ($yours.Count -eq 0 -or -not (Test-UdpProcessWindow -ProcessId $yours)) { break }
                    Write-UdpLog "$name was open already, and the new one has handed over to it." -Level Info
                    $yours = @()
                    $empty = 0
                }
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
            $ids = @(Get-UdpOtherProcessIds -Name $WaitForProcessName -Except $yours)
            if (-not $process.HasExited) { $ids += $process.Id }
            foreach ($id in $ids) { $known[$id] = $true }
            if ($ids.Count -eq 0) {
                $empty++
                if (-not $WaitForProcessName -or $empty -ge 4) { break }
                Start-Sleep -Milliseconds 400
                continue
            }
            $empty = 0
            if (Test-UdpStopNow) {
                Stop-UdpStartedProcess -Process $process -Name $WaitForProcessName -Since $started
                throw (New-Object System.OperationCanceledException('Not finished: UDP was being closed.'))
            }
            $windows = @(Get-UdpProcessWindow -ProcessId $ids)
            if ($windows.Count -gt 0) {
                if ($gone.Elapsed.TotalSeconds -ge $GoneSeconds) { Stop-UdpActivity }
                $gone.Restart()
                $sync = $script:UdpLogContext.Sync
                foreach ($window in $windows) {
                    if (-not $sync.GuideArea -or $looks["$window"] -gt 2) { continue }
                    $looks["$window"]++
                    if ($looks["$window"] -eq 3) { [void](Move-UdpWindowBeside -Window $window -Area $sync.GuideArea -Scale $sync.GuideScale) }
                }
            }
            elseif ($gone.Elapsed.TotalSeconds -ge $GoneSeconds) {
                Set-UdpActivity -Text "$Label has no window any more but is still running. If you are done with it, UDP closes it and goes on with the next step." -Button 'Close it and go on'
                if (Test-UdpActivityClicked) {
                    Write-UdpLog "$name was still running without a window; you chose to close it and go on." -Level Info
                    Stop-UdpStartedProcess -Process $process -Name $WaitForProcessName -Since $started
                    break
                }
            }
            Start-Sleep -Milliseconds 500
        }

        # 3. Until the setup it has started is done too.
        if ($WaitForChildName) { Wait-UdpChildProcess -ProcessId @($known.Keys) -Since $started.AddSeconds(-1) -Name $WaitForChildName -Label $Label }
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

# NVIDIA's setup, for example, goes on after NVCleanstall is closed, and two setups at once get in each
# other's way. $ProcessId: the tool, and every copy of it that was seen.
function Wait-UdpChildProcess {
    param([Parameter(Mandatory)][int[]]$ProcessId, [Parameter(Mandatory)][datetime]$Since, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Label)
    $known = @($ProcessId)
    $announced = $false
    try {
        while ($true) {
            try { $tree = @(Get-UdpProcessTree -ProcessId $known -Since $Since) }
            catch { Write-UdpLog "Windows does not say what $Label has started: $($_.Exception.Message)" -Level Detail; return }
            $known = @(@($known) + @($tree | ForEach-Object { $_.ProcessId }) | Select-Object -Unique)
            if (@($tree | Where-Object { $_.Name -like "$Name*" }).Count -eq 0) { return }
            if (-not $announced) {
                $announced = $true
                Write-UdpLog "$Label is closed, but the setup it has started is still working; UDP waits for that." -Level Info
                Start-UdpActivity
                Set-UdpStepText "Waiting for the setup that $Label has started"
                Set-UdpActivity -Text "$Label is closed, but the setup it has started is still working. UDP goes on by itself as soon as that is finished." -Button 'Go on now'
            }
            for ($i = 0; $i -lt 10; $i++) {
                if (Test-UdpActivityClicked) { Write-UdpLog 'You chose not to wait for it.' -Level Info; return }
                # Never ended by UDP: it may be changing a driver right now.
                if (Test-UdpStopNow) { throw (New-Object System.OperationCanceledException('Not finished: UDP was being closed.')) }
                Start-Sleep -Milliseconds 200
            }
        }
    }
    finally { Stop-UdpActivity }
}

# The result of a step whose tool you used yourself. A tool that ended at once without ever showing
# a window did not work, whatever its exit code says.
function New-UdpToolResult {
    param([Parameter(Mandatory)]$Run, [Parameter(Mandatory)][string]$Name, [string]$Note = '')
    if (-not $Run.Shown -and $Run.Seconds -lt 15) {
        return New-UdpStepResult -Status Failed -Message "$Name ended after $([int][math]::Ceiling($Run.Seconds)) seconds without showing a window (exit code $($Run.ExitCode)). Your antivirus may have blocked it: look at its messages, then try this step again."
    }
    if (-not $Run.Shown) {
        return New-UdpStepResult -Status Partial -Message "$Name was running for $(Format-UdpDuration ([TimeSpan]::FromSeconds($Run.Seconds))), but UDP never saw a window of it. If you did not see one either, run this step again later."
    }
    return New-UdpStepResult -Status Success -Message "$Name was opened and closed.$Note"
}

# The processes with this name, without the ones in $Except.
function Get-UdpOtherProcessIds {
    param([string]$Name, [int[]]$Except)
    if (-not $Name) { return @() }
    return @(Get-Process -Name $Name -ErrorAction SilentlyContinue | Where-Object { $Except -notcontains $_.Id } | ForEach-Object { $_.Id })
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

# ---------------------------------------------------------------- windows of other programs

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
# next to them. $Scale: how much Windows enlarges everything on that screen (1.5 for 150%).
# Returns whether it was moved. With UI Automation, like Test-UdpWindowShown below.
function Move-UdpWindowBeside {
    param([Parameter(Mandatory)][IntPtr]$Window, [Parameter(Mandatory)]$Area, [double]$Scale = 1)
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
        if ($room -lt 600 * [math]::Max(1, $Scale)) { return $false }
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
    param($Area, [double]$Scale = 1)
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
        return (Move-UdpWindowBeside -Window ([IntPtr]$window.Current.NativeWindowHandle) -Area $Area -Scale $Scale)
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
