# System Restore: the restore point UDP creates before it changes anything, whether it is still there
# later, and going back to one. This is the main safety net of a UDP run.

$script:RestorePointKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
$script:RestorePointFrequencyValue = 'SystemRestorePointCreationFrequency'
$script:RestorePointName = 'UDP (Ultimate Debloat Pack)'
# At the end of the name when a run was cut off before and its first restore point is gone: what the first
# part of the run has changed is in this one already.
$script:RestorePointLate = ' (continued)'
# Windows 11's own "point-in-time restore": the value, in MB, behind the slider "Maximum usage limit" in
# Settings > System > Recovery.
$script:PointInTimeKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\Recovery\PITR\Settings'
$script:PointInTimeValue = 'MaxGlobalSize_UX'

# ---------------------------------------------------------------- creating one

# How much room Windows may use for restore points on the system drive, in bytes. Limit is -1 when
# there is none. Returns nothing when Windows does not say.
function Get-UdpRestoreSpace {
    try {
        $volume = Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter = '$env:SystemDrive'" -ErrorAction Stop
        $storage = @(Get-CimInstance -ClassName Win32_ShadowStorage -ErrorAction Stop | Where-Object { $_.Volume.DeviceID -eq $volume.DeviceID })[0]
        if (-not $storage) { return $null }
        $limit = [double]$storage.MaxSpace
        if ($limit -ge [double][long]::MaxValue) { $limit = -1 }
        return @{ Limit = $limit; Used = [double]$storage.UsedSpace; Size = [double]$volume.Capacity; Free = [double]$volume.FreeSpace }
    }
    catch {
        Write-UdpLog "Windows does not say how much room it keeps for restore points: $($_.Exception.Message)" -Level Detail
        return $null
    }
}

# The room a restore point needs to survive a run and the days after it: 10% of the drive, at least
# 20 GB (one monthly Windows update filled 4 GB within minutes) and at most 50 GB (the most that Windows'
# own settings allow), but never more than half of what is free.
function Get-UdpWantedRestoreSpace {
    param([Parameter(Mandatory)][hashtable]$Space)
    $wanted = [math]::Min([math]::Min(50GB, [math]::Max(20GB, $Space.Size * 0.1)), $Space.Used + $Space.Free / 2)
    return [long]([math]::Floor($wanted / 1MB) * 1MB)
}

# With less free space than this, there is not enough room for a large Windows update either.
function Get-UdpRestoreSpaceNote {
    param([hashtable]$Space)
    if (-not $Space -or $Space.Free -gt 20GB) { return '' }
    return " Only $([math]::Floor($Space.Free / 1GB)) GB are free on $env:SystemDrive, so Windows may delete it soon. More than 20 GB is safer."
}

# Point-in-time restore shares the room. Half an hour after every start it sets the limit back to its own
# maximum, which is 2% of the drive unless somebody changed it, so that has to be raised as well.
# Size and range: https://learn.microsoft.com/windows/client-management/mdm/recovery-csp
function Set-UdpPointInTimeLimit {
    param([Parameter(Mandatory)][hashtable]$Space, [Parameter(Mandatory)][long]$Wanted)
    if (-not (Test-Path -Path $script:PointInTimeKey)) { return }
    try {
        $megabytes = [int]($Wanted / 1MB)
        $present = (Get-ItemProperty -Path $script:PointInTimeKey -ErrorAction Stop).($script:PointInTimeValue)
        if ($null -eq $present) { $present = [math]::Max(2048, $Space.Size * 0.02 / 1MB) }
        if ($megabytes -le $present) { return }
        Set-ItemProperty -Path $script:PointInTimeKey -Name $script:PointInTimeValue -Value $megabytes -Type DWord -ErrorAction Stop
        Write-UdpLog ('Point-in-time restore (Settings > System > Recovery) uses the same room: its maximum is now {0:n1} GB, so it does not take the room back' -f ($megabytes / 1024)) -Level Info
    }
    catch { Write-UdpLog "Could not raise the maximum of point-in-time restore. Windows may take the room back and delete the restore point: $($_.Exception.Message)" -Level Warning }
}

# Windows deletes every restore point at once when their room is full, and often it is only 2 to 5% of
# the drive: removing apps and one Windows update can fill that. The room is only a limit, so making it
# larger takes no space by itself. Never fails: the restore point was made in any case. Returns what has
# changed, for the result of the step: this setting stays after the run.
function Expand-UdpRestoreSpace {
    param([hashtable]$Space)
    if (-not $Space) { return '' }
    $wanted = Get-UdpWantedRestoreSpace -Space $space
    Set-UdpPointInTimeLimit -Space $space -Wanted $wanted
    if ($space.Limit -lt 0 -or $space.Limit -ge $wanted) {
        $limit = 'no limit'
        if ($space.Limit -ge 0) { $limit = 'up to {0:n1} GB' -f ($space.Limit / 1GB) }
        Write-UdpLog ('Room for restore points: {0}, {1:n1} GB used' -f $limit, ($space.Used / 1GB)) -Level Detail
        return ''
    }
    $vssadmin = Join-Path $env:SystemRoot 'System32\vssadmin.exe'
    $code = Invoke-UdpProcess -FilePath $vssadmin -ArgumentList @('resize', 'shadowstorage', "/for=$env:SystemDrive", "/on=$env:SystemDrive", "/maxsize=$([long]($wanted / 1MB))MB") -Label 'vssadmin'
    if ($code -ne 0) {
        Write-UdpLog ('Room for restore points: still {0:n1} GB, Windows did not allow more. If it fills up, Windows deletes the restore point.' -f ($space.Limit / 1GB)) -Level Warning
        return ''
    }
    Write-UdpLog ('Room for restore points: raised from {0:n1} to {1:n1} GB, so Windows does not delete this one too soon' -f ($space.Limit / 1GB), ($wanted / 1GB)) -Level Info
    return (' Restore points may use up to {0:n0} GB of {1} from now on (before: {2:n0} GB), so Windows does not delete this one too soon.' -f ($wanted / 1GB), $env:SystemDrive, ($space.Limit / 1GB))
}

# Creates one before the run changes anything. $Continued: a run that was cut off goes on.
# Windows needs up to a few minutes for it and sometimes gets stuck. It works on a thread of its own, so the
# Run page can offer a way out.
function New-UdpRestorePoint {
    param([Parameter(Mandatory)][hashtable]$Context, [switch]$Continued, [int]$OfferSeconds = 240)

    # With the seconds: UDP finds its new point by this name.
    $description = "$script:RestorePointName $(Format-UdpTime 'yyyy-MM-dd HH:mm:ss')"
    if ($Continued) { $description += $script:RestorePointLate }
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would enable System Protection on $env:SystemDrive\, give it enough room and create the restore point '$description'" -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: no restore point created.'
    }

    # As it was before the first try: one that hangs still has Windows' limit lifted.
    if (-not $Context.RestoreLimit) { $Context.RestoreLimit = @{ Value = (Get-UdpRestorePointLimit) } }
    $job = Start-UdpBackground -Context $Context -Function 'Invoke-UdpRestorePointCreation' -Parameters @{ Description = $description }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Start-UdpActivity
    try {
        while (-not $job.Shared.Done) {
            if (Test-UdpStopNow) { throw (New-Object System.OperationCanceledException('Not finished: UDP was being closed.')) }
            if ($watch.Elapsed.TotalSeconds -ge $OfferSeconds) {
                Set-UdpActivity -Text "Windows has been creating the restore point for $([int][math]::Floor($watch.Elapsed.TotalMinutes)) minutes. It may still be working. If you think it is stuck, stop waiting: UDP then asks how to go on." -Button 'Stop waiting'
                if (Test-UdpActivityClicked) { return New-UdpStepResult -Status Failed -Message 'You stopped waiting for Windows, so UDP does not know whether there is a restore point.' }
            }
            Start-Sleep -Milliseconds 200
        }
    }
    finally {
        Stop-UdpActivity
        [void](Stop-UdpBackground -Job $job)
    }
    if ($job.Shared.Error) { return New-UdpStepResult -Status Failed -Message "Windows could not create a restore point: $($job.Shared.Error)" }

    # After the restore point: on a PC that never had one, Windows has no room to enlarge before.
    $space = Get-UdpRestoreSpace
    $room = Expand-UdpRestoreSpace -Space $space
    $Context.RestorePoint = $description
    $late = ''
    if ($Continued) { $late = ' It is from the middle of the run: going back to it keeps what the first part has changed.' }
    return New-UdpStepResult -Status Success -Message "Restore point created: '$description'.$late$room$(Get-UdpRestoreSpaceNote -Space $space)"
}

# How many minutes Windows wants between two restore points; nothing when that was never set.
function Get-UdpRestorePointLimit {
    $item = Get-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -ErrorAction SilentlyContinue
    if ($item) { return $item.($script:RestorePointFrequencyValue) }
}

# On the background thread. Throws the reason when there is no new restore point in the end.
function Invoke-UdpRestorePointCreation {
    param([hashtable]$Context, [Parameter(Mandatory)][string]$Description)

    $drive = "$env:SystemDrive\"
    Write-UdpLog "Enabling System Protection on $drive (no change if it is already on)" -Level Info
    try { Enable-ComputerRestore -Drive $drive -ErrorAction Stop }
    catch { throw "System Protection could not be switched on for ${drive}: $($_.Exception.Message). It may be disabled by a group policy." }

    # Windows allows one restore point every 24 hours by default (value in minutes, 1440).
    # Set it to 0 for this one call and put the previous value back afterwards.
    if ($Context.RestoreLimit) { $previous = $Context.RestoreLimit.Value } else { $previous = Get-UdpRestorePointLimit }
    try {
        Set-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -Value 0 -Type DWord -ErrorAction Stop
        Write-UdpLog "Creating restore point '$Description' (this can take a minute)" -Level Info
        Checkpoint-Computer -Description $Description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
    }
    finally {
        if ($null -ne $previous) { Set-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -Value $previous -Type DWord -ErrorAction SilentlyContinue }
        else { Remove-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -ErrorAction SilentlyContinue }
    }
    # Checkpoint-Computer is silent when Windows did not make one.
    if (@(Get-ComputerRestorePoint -ErrorAction Stop | Where-Object { $_.Description -eq $Description }).Count -eq 0) { throw 'Windows did not report the new restore point.' }
}

# The restore point from the beginning of a run that goes on now: a step result when it is still there,
# otherwise nothing, and a new one is made.
function Get-UdpKeptRestorePoint {
    param([Parameter(Mandatory)][hashtable]$Context, [string]$Name)
    if (-not $Name) { return $null }
    try { if (@(Get-UdpRestorePoints | Where-Object { $_.Name -eq $Name }).Count -eq 0) { return $null } }
    catch {
        Write-UdpLog "Windows does not say whether the restore point '$Name' still exists: $($_.Exception.Message)" -Level Detail
        return $null
    }
    $Context.RestorePoint = $Name
    return New-UdpStepResult -Status Success -Message "The restore point from the beginning of this run is kept: '$Name'."
}

# ---------------------------------------------------------------- Windows' own updates

# 'busy' while Windows installs an update, 'waiting' when one needs a restart to finish, otherwise ''.
# Windows can stay 'waiting' for weeks and many restarts, until somebody chooses "Update and restart".
# https://learn.microsoft.com/windows/win32/api/wuapi/nn-wuapi-iupdateinstaller
function Get-UdpWindowsUpdateState {
    try {
        if ((New-Object -ComObject 'Microsoft.Update.Session').CreateUpdateInstaller().IsBusy) { return 'busy' }
        if ((New-Object -ComObject 'Microsoft.Update.SystemInfo').RebootRequired) { return 'waiting' }
    }
    catch { }
    return ''
}

# When Windows last changed itself with a monthly update, also with one that still waits for its restart.
# Now, while it is installing one. The earliest possible date when Windows does not say.
function Get-UdpLastWindowsUpdate {
    if ((Get-UdpWindowsUpdateState) -eq 'busy') { return (Get-Date) }
    $last = [datetime]::MinValue
    try {
        # Windows' own list of its parts: thousands of keys, which PowerShell's own commands read slowly.
        $packages = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\Packages')
        foreach ($name in $packages.GetSubKeyNames()) {
            if (-not $name.StartsWith('Package_for_RollupFix~')) { continue }
            $package = $packages.OpenSubKey($name)
            $high = $package.GetValue('InstallTimeHigh')
            $low = $package.GetValue('InstallTimeLow')
            $package.Close()
            if ($null -eq $high -or $null -eq $low) { continue }
            $time = [datetime]::FromFileTime(([long]$high -shl 32) -bor ([long]$low -band 0xFFFFFFFFL))
            if ($time -gt $last) { $last = $time }
        }
        $packages.Close()
    }
    catch { }
    return $last
}

# ---------------------------------------------------------------- is it still there?

# The restore points Windows has right now, newest first. Own: made by UDP; Late: in the middle of a run, so
# the first part of that run is in it. Updated: Windows has updated itself since then, see
# Restart-UdpToRecovery. Throws when Windows does not say, so "none" always means none.
function Get-UdpRestorePoints {
    param([hashtable]$Context)
    $points = @(Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object -Property SequenceNumber -Descending)
    if ($points.Count -eq 0) { return }
    $update = Get-UdpLastWindowsUpdate
    foreach ($point in $points) {
        $date = [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$point.CreationTime)
        [pscustomobject]@{
            Number  = [int]$point.SequenceNumber
            Name    = [string]$point.Description
            Date    = $date
            Own     = ([string]$point.Description).StartsWith($script:RestorePointName)
            Late    = ([string]$point.Description).StartsWith($script:RestorePointName) -and ([string]$point.Description).EndsWith($script:RestorePointLate)
            Updated = ($update -gt $date)
        }
    }
}

# At the end of a run: does the restore point from its start still exist? $true when nobody can say.
function Test-UdpRestorePointKept {
    param([Parameter(Mandatory)][hashtable]$Context)
    if (-not $Context.RestorePoint) { return $true }
    try { $kept = @(Get-UdpRestorePoints | Where-Object { $_.Name -eq $Context.RestorePoint }).Count -gt 0 }
    catch {
        Write-UdpLog "Windows does not say whether the restore point still exists: $($_.Exception.Message)" -Level Detail
        return $true
    }
    if ($kept) { Write-UdpLog "The restore point '$($Context.RestorePoint)' is still there." -Level Info }
    else { Write-UdpLog "Windows has deleted the restore point '$($Context.RestorePoint)' already. This usually means that its room was full." -Level Warning }
    return $kept
}

# ---------------------------------------------------------------- going back to one

function Get-UdpRestoreNotePath {
    return (Join-Path (Get-UdpDataFolder) 'restore.json')
}

# When Windows has updated itself after the restore point, a restore that is started from inside Windows
# can end in a blue screen (0xc000021a). Microsoft says to start it from the recovery menu then:
# https://learn.microsoft.com/windows/win32/sr/restore-points
# So this only restarts the PC into that menu. The window has shown the steps to do there.
# Not with "shutdown /r /o": Windows refuses that with code 87 in a remote session, and the usual window
# of a Hyper-V VM is one. REAgentC, Microsoft's own tool for this menu, works in both:
# https://learn.microsoft.com/windows-hardware/manufacture/desktop/reagentc-command-line-options
function Restart-UdpToRecovery {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Point)

    Write-UdpLog "=== Restarting into Windows' recovery menu, to restore '$($Point.Name)' there ===" -Level Step
    if ($Context.DryRun) {
        Write-UdpLog '[dry run] would restart this PC into the recovery menu' -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: this PC does not restart.'
    }
    $reagentc = Join-Path $env:SystemRoot 'System32\ReAgentc.exe'
    $code = Invoke-UdpProcess -FilePath $reagentc -ArgumentList @('/boottore') -Label 'reagentc'
    if ($code -ne 0) {
        # On some PCs it is switched off, although Windows comes with it switched on.
        Write-UdpLog "Windows' recovery menu is not available (code $code): trying to switch it on." -Level Warning
        [void](Invoke-UdpProcess -FilePath $reagentc -ArgumentList @('/enable') -Label 'reagentc')
        $code = Invoke-UdpProcess -FilePath $reagentc -ArgumentList @('/boottore') -Label 'reagentc'
    }
    if ($code -ne 0) { return New-UdpStepResult -Status Failed -Message "Windows cannot open its recovery menu on this PC (code $code). Nothing was changed. You can try to get there by hand: in the Start menu, hold the Shift key while you click Restart." }

    $shutdown = Join-Path $env:SystemRoot 'System32\shutdown.exe'
    $code = Invoke-UdpProcess -FilePath $shutdown -ArgumentList @('/r', '/t', '15', '/c', 'UDP: Windows restarts into its recovery menu.') -Label 'shutdown'
    if ($code -ne 0) { return New-UdpStepResult -Status Failed -Message "This PC did not restart by itself (code $code). Restart it in the Start menu: the recovery menu then opens on its own." }
    return New-UdpStepResult -Status Success -Message 'This PC restarts into the recovery menu in a few seconds.'
}

# Tells Windows to go back to a restore point, on a background thread. Windows does it during the
# restart that this starts, as in Microsoft's example for the class:
# https://learn.microsoft.com/windows/win32/sr/restore-systemrestore
# Skipped when an update has started since the window looked: then Restart-UdpToRecovery is the way.
function Invoke-UdpSystemRestore {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Point)

    Write-UdpLog "=== Restoring this PC to '$($Point.Name)' ===" -Level Step
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would restore Windows to the restore point $($Point.Number) and restart" -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: nothing was restored.'
    }
    if ((Get-UdpLastWindowsUpdate) -gt $Point.Date) {
        Write-UdpLog 'Windows has begun to install an update meanwhile, so nothing was restored.' -Level Warning
        return New-UdpStepResult -Status Skipped -Message 'Windows has just begun to install an update. Nothing was restored yet.'
    }
    try {
        $answer = Invoke-CimMethod -Namespace 'root/default' -ClassName 'SystemRestore' -MethodName 'Restore' -Arguments @{ SequenceNumber = [uint32]$Point.Number } -ErrorAction Stop
    }
    catch {
        Write-UdpLog ($_ | Out-String).Trim() -Level Error
        return New-UdpStepResult -Status Failed -Message "Windows did not start the restore: $($_.Exception.Message)"
    }
    if ([long]$answer.ReturnValue -ne 0) {
        $message = 'Windows did not start the restore (code 0x{0:X8}).' -f [long]$answer.ReturnValue
        Write-UdpLog $message -Level Error
        return New-UdpStepResult -Status Failed -Message $message
    }

    # From here on Windows restores at the next restart. The report of the last run would compare
    # nothing any more, and there is nothing left to continue.
    try {
        Set-UdpReportDone
        Unregister-UdpRestartTask -Context $Context
        $note = [ordered]@{ started = (Get-Date).ToString('s'); number = $Point.Number; name = $Point.Name; date = $Point.Date.ToString('s') }
        Write-UdpFileSafely -Path (Get-UdpRestoreNotePath) -Text (ConvertTo-Json -InputObject $note)
    }
    catch { Write-UdpLog "Could not note the restore: $($_.Exception.Message)" -Level Warning }
    $code = Invoke-UdpProcess -FilePath (Join-Path $env:SystemRoot 'System32\shutdown.exe') -ArgumentList @('/r', '/t', '15', '/c', 'UDP: Windows restarts and restores this PC. Do not switch it off.') -Label 'shutdown'
    if ($code -ne 0) {
        Write-UdpLog "This PC did not restart by itself (code $code)." -Level Warning
        return New-UdpStepResult -Status Success -Message 'Windows is ready to restore this PC, but it did not restart by itself. Save your work and restart it now in the Start menu: it is restored during that restart.'
    }
    Write-UdpLog 'Windows restarts now and restores this PC.' -Level Success
    return New-UdpStepResult -Status Success -Message 'Windows restarts in a few seconds and restores this PC.'
}

# After a restore that UDP started: Windows' own word on whether it worked. Returns nothing when there
# was none, or when the PC has not been restarted since.
function Get-UdpRestoreOutcome {
    $path = Get-UdpRestoreNotePath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $note = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        if ((Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime -lt [datetime]$note.started) { return $null }
        $status = [int](Invoke-CimMethod -Namespace 'root/default' -ClassName 'SystemRestore' -MethodName 'GetLastRestoreStatus' -ErrorAction Stop).ReturnValue
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        $level = 'Error'
        switch ($status) {
            0 { $word = 'it failed' }
            1 { $word = 'it worked'; $level = 'Success' }
            2 { $word = 'it was interrupted' }
            default { $word = "an answer UDP does not know ($status)" }
        }
        Write-UdpLog "Windows about the restore to '$($note.name)': $word" -Level $level
        return [pscustomobject]@{ Worked = ($status -eq 1); Date = [datetime]$note.date }
    }
    catch {
        Write-UdpLog "Windows does not say whether the restore worked: $($_.Exception.Message)" -Level Warning
        return $null
    }
}
