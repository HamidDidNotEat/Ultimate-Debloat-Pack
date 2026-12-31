# Preparing tools ahead of time. While a step runs (for example while you work in ShutUp10++), a
# background thread downloads, checks and unpacks the tools of later steps, so each one is ready
# when its step starts. Only work that changes nothing on the PC is done ahead: direct downloads of
# portable tools into UDP's temporary folder, never a winget install.
# A step uses a prepared copy only if the files of its program folder are exactly as they were
# when they were checked (Test-UdpFolderManifest). In every other case (preparing failed or has not
# started yet, or a file changed) the step gets a fresh copy itself and checks that one.

# The tools that can be prepared for this run, in run order.
function Get-UdpPreparationItems {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$Selection, [object[]]$Plan)

    $ids = @($Plan | ForEach-Object { $_.Id })
    $items = @()
    foreach ($id in 'shutup10', 'bcu', 'autoruns') {
        if ($ids -notcontains $id) { continue }
        $tool = Get-UdpToolConfig -Context $Context -Id $id
        $options = $Selection[$id]
        $prepare = $false
        switch ($id) {
            'shutup10' {
                # Silent mode without your exported settings skips the step before any download.
                $silentWithoutFile = ($options.Mode -eq 'Silent') -and -not (Test-Path -LiteralPath (Get-UdpShutUp10ConfigPath -Context $Context))
                $prepare = [bool]$tool.direct -and $tool.preferredSource -ne 'winget' -and -not $silentWithoutFile
            }
            'bcu' { $prepare = ($options.Mode -ne 'Install') -and [bool]$Context.System.TarSupports7z }
            'autoruns' { $prepare = [bool]$tool.direct -and $tool.preferredSource -ne 'winget' }
        }
        if ($prepare) { $items += [pscustomobject]@{ Id = $id; Name = $tool.name } }
    }
    return $items
}

# Runs in the background thread: gets one tool ready and returns the path of its program file.
function Invoke-UdpPreparationItem {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Id)
    $tool = Get-UdpToolConfig -Context $Context -Id $Id
    switch ($Id) {
        'shutup10' { return (Get-UdpPortableFromDirect -Context $Context -ToolId $Id -Tool $tool -ExeName $tool.exeName) }
        'autoruns' { return (Get-UdpPortableFromDirect -Context $Context -ToolId $Id -Tool $tool -ExeName (Get-UdpAutorunsExeName -Context $Context)) }
        'bcu' { return (Get-UdpBcuPortable -Context $Context -Tool $tool) }
    }
    throw "Nothing to prepare for $Id."
}

function Start-UdpPreparation {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$Selection, [object[]]$Plan)

    $items = @(Get-UdpPreparationItems -Context $Context -Selection $Selection -Plan $Plan)
    if ($items.Count -eq 0) { return }

    $state = [hashtable]::Synchronized(@{ Lock = (New-Object object); Stop = $false; Items = [hashtable]::Synchronized(@{}); Runner = $null })
    foreach ($item in $items) {
        $state.Items[$item.Id] = [hashtable]::Synchronized(@{ Name = $item.Name; Status = 'Pending'; Path = $null; Folder = $null; Manifest = $null; Error = $null; Activity = $null; Cancel = $false })
    }
    $Context.Preparation = $state
    Write-UdpLog "Preparing ahead, in the background while the steps run: $(($items | ForEach-Object { $_.Name }) -join ', ')" -Level Info

    # The background thread writes to the same log, its lines marked "[background]". Its copy of the
    # context has no Preparation, so the functions it calls never wait for themselves.
    $copy = @{}
    foreach ($key in @($Context.Keys)) { $copy[$key] = $Context[$key] }
    $copy.Preparation = $null
    $copy.PreparationState = $state
    $copy.LogPrefix = '[background] '

    $sessionState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    try { $sessionState.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass } catch { }
    $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($sessionState)
    $runspace.Open()

    $script = {
        param($Context, $State, $Ids)
        $ProgressPreference = 'SilentlyContinue'
        foreach ($folder in 'src\Core', 'src\Steps') {
            foreach ($file in (Get-ChildItem -Path (Join-Path $Context.Root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
        }
        Set-UdpLogContext -Context $Context
        foreach ($id in $Ids) {
            $entry = $State.Items[$id]
            $take = $false
            [System.Threading.Monitor]::Enter($State.Lock)
            try {
                if (-not $State.Stop -and $entry.Status -eq 'Pending') { $entry.Status = 'Running'; $take = $true }
            }
            finally { [System.Threading.Monitor]::Exit($State.Lock) }
            if (-not $take) { continue }
            # Its progress goes to this entry, for the step that may be waiting for it (Activity.ps1).
            $Context.PreparingEntry = $entry

            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                $exe = Invoke-UdpPreparationItem -Context $Context -Id $id
                if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { throw 'the program file was not found after preparing it.' }
                $folder = Split-Path -Parent $exe
                $entry.Manifest = Get-UdpFolderManifest -Folder $folder
                $entry.Folder = $folder
                $entry.Path = $exe
                $entry.Status = 'Ready'
                Write-UdpLog "$($entry.Name) is ready (downloaded and checked in $(Format-UdpDuration $watch.Elapsed))." -Level Detail
            }
            catch {
                $entry.Error = $_.Exception.Message
                $entry.Status = 'Failed'
                Write-UdpLog "Could not prepare $($entry.Name) ahead: $($_.Exception.Message)" -Level Detail
            }
        }
    }

    $shell = [System.Management.Automation.PowerShell]::Create()
    $shell.Runspace = $runspace
    [void]$shell.AddScript($script.ToString()).AddArgument($copy).AddArgument($state).AddArgument([string[]]@($items | ForEach-Object { $_.Id }))
    $state.Runner = @{ Shell = $shell; Runspace = $runspace; Handle = $shell.BeginInvoke() }
}

# Called by a step before it downloads its tool. Returns the path of the prepared program file, or
# $null when the step should get the tool itself.
function Get-UdpPreparedTool {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Id)

    $state = $Context.Preparation
    if (-not $state -or -not $state.Items.ContainsKey($Id)) { return $null }
    $entry = $state.Items[$Id]

    # Not started yet (the background thread is busy with an earlier tool): get it here instead.
    [System.Threading.Monitor]::Enter($state.Lock)
    try { if ($entry.Status -eq 'Pending') { $entry.Status = 'Taken' } }
    finally { [System.Threading.Monitor]::Exit($state.Lock) }
    if ($entry.Status -eq 'Taken') { return $null }

    if ($entry.Status -eq 'Running') {
        Write-UdpLog "$($entry.Name) is still being prepared in the background; waiting for it." -Level Info
        $runner = $state.Runner
        Start-UdpActivity
        Set-UdpStepText "Getting $($entry.Name) ready"
        try {
            while ($entry.Status -eq 'Running' -and $runner -and -not $runner.Handle.IsCompleted) {
                Assert-UdpNotStopped
                $progress = $entry.Activity
                if ($progress) { Set-UdpActivity -Text $progress.Text -Percent $progress.Percent -Button "Skip $($entry.Name)" }
                else { Set-UdpActivity -Text "Getting $($entry.Name) ready" -Button "Skip $($entry.Name)" }
                Start-Sleep -Milliseconds 200
            }
        }
        catch {
            # Skipped or stopped: the background thread goes on with the next tool.
            $entry.Cancel = $true
            throw
        }
        finally { Stop-UdpActivity }
    }
    if ($entry.Status -ne 'Ready') { return $null }

    # Prepared minutes ago: check again that nothing in its program folder changed or was added.
    if (-not (Test-UdpFolderManifest -Folder $entry.Folder -Manifest $entry.Manifest)) {
        Write-UdpLog "The files of $($entry.Name) changed after they were checked in the background, so they are not used. Getting a fresh copy." -Level Warning
        return $null
    }
    Write-UdpLog "Using $($entry.Name) prepared in the background; its files were checked again just now." -Level Detail
    return $entry.Path
}

# At the end of the run. The background thread has normally finished long before; otherwise it is
# stopped and given a few seconds, so the temporary folder can be deleted afterwards.
function Stop-UdpPreparation {
    param([Parameter(Mandatory)][hashtable]$Context)
    $state = $Context.Preparation
    if (-not $state -or -not $state.Runner) { return }
    $state.Stop = $true
    $runner = $state.Runner
    $state.Runner = $null
    if (-not $runner.Handle.IsCompleted) {
        try { [void]$runner.Shell.BeginStop($null, $null) } catch { }
        $deadline = (Get-Date).AddSeconds(15)
        while (-not $runner.Handle.IsCompleted -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
    }
    try { $runner.Shell.Dispose(); $runner.Runspace.Dispose() } catch { }
}
