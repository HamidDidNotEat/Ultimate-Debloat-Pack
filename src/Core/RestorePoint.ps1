# System Restore: the restore point UDP creates before it changes anything, whether it is still there
# later, and going back to one. This is the main safety net of a UDP run.

$script:RestorePointKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
$script:RestorePointFrequencyValue = 'SystemRestorePointCreationFrequency'
$script:RestorePointName = 'UDP (Ultimate Debloat Pack)'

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
# 10 GB, but never more than half of what is free. 0 when the present limit is enough.
function Get-UdpWantedRestoreSpace {
    param([Parameter(Mandatory)][hashtable]$Space)
    if ($Space.Limit -lt 0) { return 0 }
    $wanted = [math]::Min([math]::Max(10GB, $Space.Size * 0.1), $Space.Used + $Space.Free / 2)
    if ($wanted -le $Space.Limit) { return 0 }
    return [long]([math]::Floor($wanted / 1MB) * 1MB)
}

# Windows 11's own "point-in-time restore" uses the same room. With 20 GB or less free, it removes
# restore points, the oldest first: https://learn.microsoft.com/windows/configuration/point-in-time-restore/
function Get-UdpRestoreSpaceNote {
    param([hashtable]$Space)
    if (-not $Space -or $Space.Free -gt 20GB) { return '' }
    return " Only $([math]::Floor($Space.Free / 1GB)) GB are free on $env:SystemDrive, so Windows may delete it soon. More than 20 GB is safer."
}

# Windows deletes every restore point at once when their room is full, and often it is only 2% of the
# drive: removing apps and one Windows update can fill that. The room is only a limit, so making it
# larger takes no space by itself. Never fails: the restore point was made in any case.
function Expand-UdpRestoreSpace {
    param([hashtable]$Space)
    if (-not $Space) { return }
    $wanted = Get-UdpWantedRestoreSpace -Space $space
    if ($wanted -eq 0) {
        $limit = 'no limit'
        if ($space.Limit -ge 0) { $limit = 'up to {0:n1} GB' -f ($space.Limit / 1GB) }
        Write-UdpLog ('Room for restore points: {0}, {1:n1} GB used' -f $limit, ($space.Used / 1GB)) -Level Detail
        return
    }
    $vssadmin = Join-Path $env:SystemRoot 'System32\vssadmin.exe'
    $code = Invoke-UdpProcess -FilePath $vssadmin -ArgumentList @('resize', 'shadowstorage', "/for=$env:SystemDrive", "/on=$env:SystemDrive", "/maxsize=$([long]($wanted / 1MB))MB") -Label 'vssadmin'
    if ($code -eq 0) { Write-UdpLog ('Room for restore points: raised from {0:n1} to {1:n1} GB, so Windows does not delete this one too soon' -f ($space.Limit / 1GB), ($wanted / 1GB)) -Level Info }
    else { Write-UdpLog ('Room for restore points: still {0:n1} GB, Windows did not allow more. If it fills up, Windows deletes the restore point.' -f ($space.Limit / 1GB)) -Level Warning }
}

function New-UdpRestorePoint {
    param([Parameter(Mandatory)][hashtable]$Context)

    $drive = "$env:SystemDrive\"
    $description = "$script:RestorePointName {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm')

    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would enable System Protection on $drive, give it enough room and create the restore point '$description'" -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: no restore point created.'
    }

    Write-UdpLog "Enabling System Protection on $drive (no change if it is already on)" -Level Info
    try {
        Enable-ComputerRestore -Drive $drive -ErrorAction Stop
    }
    catch {
        return New-UdpStepResult -Status Failed -Message "Could not enable System Protection on ${drive}: $($_.Exception.Message). It may be disabled by a group policy."
    }

    # Windows allows one restore point every 24 hours by default (value in minutes, 1440).
    # Set it to 0 for this one call and put the previous value back afterwards.
    $previous = $null
    $hadValue = $false
    $item = Get-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -ErrorAction SilentlyContinue
    if ($item) {
        $hadValue = $true
        $previous = $item.($script:RestorePointFrequencyValue)
    }

    try {
        Set-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -Value 0 -Type DWord -ErrorAction Stop
        Write-UdpLog "Creating restore point '$description' (this can take a minute)" -Level Info
        Checkpoint-Computer -Description $description -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
    }
    catch {
        return New-UdpStepResult -Status Failed -Message "Restore point creation failed: $($_.Exception.Message)"
    }
    finally {
        if ($hadValue) {
            Set-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -Value $previous -Type DWord -ErrorAction SilentlyContinue
        }
        else {
            Remove-ItemProperty -Path $script:RestorePointKey -Name $script:RestorePointFrequencyValue -ErrorAction SilentlyContinue
        }
    }

    # After the restore point: on a PC that never had one, Windows has no room to enlarge before.
    $space = Get-UdpRestoreSpace
    Expand-UdpRestoreSpace -Space $space

    $latest = Get-ComputerRestorePoint -ErrorAction SilentlyContinue | Sort-Object SequenceNumber | Select-Object -Last 1
    if ($latest -and $latest.Description -eq $description) {
        $Context.RestorePoint = $description
        return New-UdpStepResult -Status Success -Message "Restore point created: '$description'.$(Get-UdpRestoreSpaceNote -Space $space)"
    }
    return New-UdpStepResult -Status Failed -Message 'Windows did not report the new restore point.'
}

# ---------------------------------------------------------------- is it still there?

# The restore points Windows has right now, newest first. Own: made by UDP. Throws when Windows does
# not say, so "none" always means none.
function Get-UdpRestorePoints {
    param([hashtable]$Context)
    foreach ($point in @(Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object -Property SequenceNumber -Descending)) {
        [pscustomobject]@{
            Number = [int]$point.SequenceNumber
            Name   = [string]$point.Description
            Date   = [System.Management.ManagementDateTimeConverter]::ToDateTime([string]$point.CreationTime)
            Own    = ([string]$point.Description).StartsWith($script:RestorePointName)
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
    return (Join-Path $env:ProgramData 'UDP\restore.json')
}

# Tells Windows to go back to a restore point, on a background thread. Windows does it during the
# restart that this starts, as in Microsoft's example for the class:
# https://learn.microsoft.com/windows/win32/sr/restore-systemrestore
function Invoke-UdpSystemRestore {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Point)

    Write-UdpLog "=== Restoring this PC to '$($Point.Name)' ===" -Level Step
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would restore Windows to the restore point $($Point.Number) and restart" -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: nothing was restored.'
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
    # nothing any more.
    try {
        Set-UdpReportDone
        Unregister-UdpRestartTask -Context $Context
        $note = [ordered]@{ started = (Get-Date).ToString('s'); number = $Point.Number; name = $Point.Name; date = $Point.Date.ToString('s') }
        Write-UdpFileSafely -Path (Get-UdpRestoreNotePath) -Text (ConvertTo-Json -InputObject $note)
    }
    catch { Write-UdpLog "Could not note the restore: $($_.Exception.Message)" -Level Warning }
    Write-UdpLog 'Windows restarts now and restores this PC.' -Level Success
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\shutdown.exe') -ArgumentList '/r /t 15 /c "UDP: Windows restarts and restores this PC. Do not switch it off."' -WindowStyle Hidden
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
        # 0 failed, 1 successful, 2 interrupted
        $status = [int](Invoke-CimMethod -Namespace 'root/default' -ClassName 'SystemRestore' -MethodName 'GetLastRestoreStatus' -ErrorAction Stop).ReturnValue
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        $level = 'Error'
        if ($status -eq 1) { $level = 'Success' }
        Write-UdpLog "Windows about the restore to '$($note.name)': $(@('it failed', 'it worked', 'it was interrupted')[$status])" -Level $level
        return [pscustomobject]@{ Worked = ($status -eq 1); Date = [datetime]$note.date }
    }
    catch {
        Write-UdpLog "Windows does not say whether the restore worked: $($_.Exception.Message)" -Level Warning
        return $null
    }
}
