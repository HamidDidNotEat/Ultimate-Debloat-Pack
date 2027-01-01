# Runs one of UDP's functions on a background thread, so the window stays responsive meanwhile. Every
# thread of UDP starts here: the run itself, preparing tools ahead, the first look at the PC, the report.
# A thread loads UDP's files itself. Its copy of the context shares every object in it (Sync, the locks,
# the log) with the window, so it writes to the same log and can report how far it is.

# Threads that were asked to stop and were still busy then. They are cleaned up once they have ended.
$script:UdpEndingJobs = New-Object System.Collections.ArrayList

# $Function is called as: <Function> -Context <the copy> <Parameters>
# The result is a hashtable: Shared.Done, Shared.Result and Shared.Error say how it ended.
function Start-UdpBackground {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$Function,
        [hashtable]$Parameters = @{}
    )

    $sessionState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    try { $sessionState.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass } catch { }
    $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($sessionState)
    $runspace.ApartmentState = [System.Threading.ApartmentState]::STA
    $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
    $runspace.Open()

    $shared = [hashtable]::Synchronized(@{ Done = $false; Result = $null; Error = $null })
    $script = {
        param($Context, $Function, $Parameters, $Shared)
        $ProgressPreference = 'SilentlyContinue'
        try {
            foreach ($folder in 'src\Core', 'src\Steps') {
                foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $Context.Root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
            }
            Set-UdpLogContext -Context $Context
            $Shared.Result = & $Function -Context $Context @Parameters
        }
        catch {
            $Shared.Error = $_.Exception.Message
            try { Write-UdpLog "$Function stopped: $(($_ | Out-String).Trim())" -Level Error } catch { }
        }
        finally { $Shared.Done = $true }
    }

    $shell = [System.Management.Automation.PowerShell]::Create()
    $shell.Runspace = $runspace
    [void]$shell.AddScript($script.ToString()).AddArgument($Context.Clone()).AddArgument($Function).AddArgument($Parameters).AddArgument($shared)
    return @{ Shell = $shell; Runspace = $runspace; Handle = $shell.BeginInvoke(); Shared = $shared; Function = $Function; ErrorsSeen = 0 }
}

# Errors that did not stop the thread (PowerShell only writes them down) belong in the log too: they say why
# something did not work later. Called now and then while the thread runs, and at its end.
function Write-UdpBackgroundErrors {
    param($Job)
    if (-not $Job -or -not $Job.Shell -or -not $Job.Shell.Streams) { return }
    $errors = $Job.Shell.Streams.Error
    while ($Job.ErrorsSeen -lt $errors.Count) {
        $record = $errors[$Job.ErrorsSeen]
        $Job.ErrorsSeen++
        $place = ''
        if ([string]$record.ScriptStackTrace -match '([^\\/]+\.ps1): \S+ (\d+)') { $place = " ($($Matches[1]), line $($Matches[2]))" }
        Write-UdpLog "Went on after an error: $("$record".Trim())$place" -Level Detail
    }
}

# Cleans up after a finished job. One that is still working is asked to stop, without waiting for it, unless
# $WaitSeconds says so. Returns whether it has ended.
function Stop-UdpBackground {
    param($Job, [double]$WaitSeconds = 0)
    if ($Job) {
        try { Write-UdpBackgroundErrors -Job $Job } catch { }
        if (-not $Job.Handle.IsCompleted) {
            try { [void]$Job.Shell.BeginStop($null, $null) } catch { }
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not $Job.Handle.IsCompleted -and $watch.Elapsed.TotalSeconds -lt $WaitSeconds) { Start-Sleep -Milliseconds 100 }
        }
        [void]$script:UdpEndingJobs.Add($Job)
    }
    foreach ($ended in @($script:UdpEndingJobs | Where-Object { $_.Handle.IsCompleted })) {
        $script:UdpEndingJobs.Remove($ended)
        try { Write-UdpBackgroundErrors -Job $ended } catch { }
        try { $ended.Shell.Dispose(); $ended.Runspace.Dispose() } catch { }
    }
    return (-not $Job -or [bool]$Job.Handle.IsCompleted)
}

# Gives a thread time to come to its own end, for example to end its program because of StopNow, before it is
# stopped. Returns whether it has ended.
function Close-UdpBackground {
    param([Parameter(Mandatory)]$Job, [double]$Seconds = 20)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $Job.Handle.IsCompleted -and $watch.Elapsed.TotalSeconds -lt $Seconds) { Start-Sleep -Milliseconds 100 }
    return (Stop-UdpBackground -Job $Job -WaitSeconds 5)
}
