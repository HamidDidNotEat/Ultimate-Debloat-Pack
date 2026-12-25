# Runs one of UDP's functions on a background thread that has loaded UDP's files itself, so the window
# stays responsive meanwhile. Its copy of the context shares every object in it (Sync, the locks)
# with the window, so it writes to the same log and can report how far it is.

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
    $runspace.Open()

    $shared = [hashtable]::Synchronized(@{ Done = $false; Result = $null; Error = $null })
    $script = {
        param($Context, $Function, $Parameters, $Shared)
        $ProgressPreference = 'SilentlyContinue'
        try {
            foreach ($folder in 'src\Core', 'src\Steps') {
                foreach ($file in (Get-ChildItem -Path (Join-Path $Context.Root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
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
    return @{ Shell = $shell; Runspace = $runspace; Handle = $shell.BeginInvoke(); Shared = $shared }
}

# Cleans up after a finished job. One that is still working is asked to stop, without waiting for it.
function Stop-UdpBackground {
    param($Job)
    if (-not $Job) { return }
    try {
        if ($Job.Handle.IsCompleted) { $Job.Shell.Dispose(); $Job.Runspace.Dispose() }
        else { [void]$Job.Shell.BeginStop($null, $null) }
    }
    catch { }
}
