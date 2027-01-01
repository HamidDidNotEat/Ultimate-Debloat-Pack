# Before/after report. UDP measures the PC when a run starts, then opens once more after the
# restart (a one-time scheduled task at the next sign-in), waits until Windows has settled,
# measures again and shows what changed. Reports are saved in %ProgramData%\UDP\reports.
# The same task brings UDP back when Windows restarts in the middle of a run, so the run can be
# continued.

$script:UdpTaskPath = '\UDP\'
$script:UdpTaskName = 'Open UDP after the restart'
# The task of UDP 0.1.8 to 0.1.19.
$script:UdpOldTaskNames = @('Before and after report')

# What the report compares. LowerIsBetter decides whether a change is shown as an improvement. Live: it
# grows while a PC is in use, and a restart alone makes it smaller (Test-UdpFairMeasure).
$script:UdpReportMetrics = @(
    @{ Key = 'DesktopPrograms'; Label = 'Desktop programs installed'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'StoreApps'; Label = 'Store apps installed'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'StartupEntries'; Label = 'Startup entries (Run keys and Startup folders)'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'Processes'; Label = 'Running processes'; LowerIsBetter = $true; Decimals = 0; Unit = ''; Live = $true }
    @{ Key = 'ServicesRunning'; Label = 'Running services'; LowerIsBetter = $true; Decimals = 0; Unit = ''; Live = $true }
    @{ Key = 'RamUsedGB'; Label = 'RAM in use'; LowerIsBetter = $true; Decimals = 1; Unit = ' GB'; Live = $true }
    @{ Key = 'FreeDiskGB'; Label = 'Free space on the system drive'; LowerIsBetter = $false; Decimals = 1; Unit = ' GB' }
    # Explains why there can be less free space after a run. No better or worse: it is your way back.
    @{ Key = 'RestorePointsGB'; Label = 'Of that drive, used by restore points'; LowerIsBetter = $null; Decimals = 1; Unit = ' GB' }
)

# How long a PC may have been on for a fair measurement of what is running, in minutes. The measurement
# after the restart is taken 4 to 15 minutes after the start.
$script:UdpFairUptime = 30

# Was the PC freshly started both times, and restarted in between? Only then does the report say that fewer
# processes or less RAM are an improvement.
function Test-UdpFairMeasure {
    param($Before, $After)
    foreach ($measure in $Before, $After) { if ($null -eq $measure.UptimeMinutes -or [double]$measure.UptimeMinutes -gt $script:UdpFairUptime) { return $false } }
    return (Test-UdpRestarted -Before $Before -After $After)
}

# Has Windows started anew between the two? Signing out does not do that, nor does switching the PC off and on
# while Windows' fast startup is on.
function Test-UdpRestarted {
    param($Before, $After)
    if (-not $Before.Taken -or -not $After.Taken -or $null -eq $After.UptimeMinutes) { return $true }
    return (([datetime]$After.Taken).AddMinutes(-[double]$After.UptimeMinutes) -gt [datetime]$Before.Taken)
}

# The space all restore points take on the system drive. Nothing when Windows does not say.
function Get-UdpRestorePointsGB {
    try {
        $volume = Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter = '$env:SystemDrive'" -ErrorAction Stop
        $bytes = [double]0
        foreach ($storage in @(Get-CimInstance -ClassName Win32_ShadowStorage -ErrorAction Stop)) {
            if ($storage.DiffVolume.DeviceID -eq $volume.DeviceID) { $bytes += [double]$storage.AllocatedSpace }
        }
        return [math]::Round($bytes / 1GB, 2)
    }
    catch { return $null }
}

# What starts with Windows, by name.
function Get-UdpStartupEntryNames {
    $skip = @('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider')
    foreach ($key in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run') {
        $values = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        if ($values) { $values.PSObject.Properties | Where-Object { $skip -notcontains $_.Name } | ForEach-Object { $_.Name } }
    }
    foreach ($folder in [Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup')) {
        if ($folder) { Get-ChildItem -LiteralPath $folder -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | ForEach-Object { $_.BaseName } }
    }
}

function Get-UdpStartupEntryCount {
    return @(Get-UdpStartupEntryNames).Count
}

# The same lists as "Put apps back" uses (Apps.ps1). Nothing when Windows does not give a list.
function Get-UdpDesktopProgramCount {
    try { return @(Get-UdpInstalledPrograms | ForEach-Object { $_.name } | Sort-Object -Unique).Count } catch { return $null }
}

function Get-UdpStoreAppCount {
    # Without the empty package 0.0.0.0 that Windows keeps in the place of some discontinued apps.
    try { return @(Get-UdpInstalledStoreApps | Where-Object { $_.version -ne '0.0.0.0' } | ForEach-Object { $_.id } | Sort-Object -Unique).Count } catch { return $null }
}

# RAM in use as Task Manager shows it: total memory minus available memory (free and standby)
# minus the modified list (memory waiting to be written to disk, which Task Manager shows apart).
# The performance class has the same names in every Windows language; if it is missing, fall back
# to total minus available.
function Get-UdpRamInUseGB {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $total = [double]$os.TotalVisibleMemorySize * 1KB
    $memory = Get-CimInstance -ClassName Win32_PerfRawData_PerfOS_Memory -ErrorAction SilentlyContinue
    if ($memory -and $memory.AvailableBytes) { $used = $total - [double]$memory.AvailableBytes - [double]$memory.ModifiedPageListBytes }
    else { $used = $total - [double]$os.FreePhysicalMemory * 1KB }
    return [math]::Round($used / 1GB, 2)
}

# Processor load in percent since the previous call, from the raw performance counters (a few
# milliseconds; Win32_Processor's LoadPercentage takes about a second per call). $State keeps the
# previous reading between calls; the first call returns $null, because a load needs two readings.
function Get-UdpCpuLoad {
    param([Parameter(Mandatory)][hashtable]$State)
    $sample = Get-CimInstance -ClassName Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction SilentlyContinue
    if (-not $sample) { return $null }
    $idle = [double]$sample.PercentProcessorTime
    $time = [double]$sample.Timestamp_Sys100NS
    $load = $null
    if ($State.ContainsKey('Time') -and $time -gt $State.Time) {
        # "% Processor Time" counts idle time: load = 1 - idle time / elapsed time.
        $percent = 100 * (1 - (($idle - $State.Idle) / ($time - $State.Time)))
        $load = [int][math]::Round([math]::Max(0.0, [math]::Min(100.0, $percent)))
    }
    $State.Idle = $idle
    $State.Time = $time
    return $load
}

function Get-UdpMedian {
    param([double[]]$Values)
    $sorted = @($Values | Sort-Object)
    if ($sorted.Count -eq 0) { return 0 }
    $middle = [int][math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { return $sorted[$middle] }
    return ($sorted[$middle - 1] + $sorted[$middle]) / 2
}

# -RamGB: a RAM figure measured beforehand (the report window takes the median of the readings of
# the last 30 seconds). Otherwise -RamSamples readings 2 seconds apart, and their median is used.
# What Windows does not say stays empty: the report leaves it out instead of showing a zero.
function Get-UdpSnapshot {
    param([double]$RamGB = -1, [int]$RamSamples = 1)
    $ram = $null
    if ($RamGB -ge 0) { $ram = $RamGB }
    else {
        $readings = @()
        for ($i = 0; $i -lt [math]::Max(1, $RamSamples); $i++) {
            if ($i -gt 0) { Start-Sleep -Seconds 2 }
            try { $readings += Get-UdpRamInUseGB } catch { Write-UdpLog "RAM could not be read: $($_.Exception.Message)" -Level Detail }
        }
        if ($readings.Count -gt 0) { $ram = Get-UdpMedian -Values $readings }
    }
    if ($null -ne $ram) { $ram = [math]::Round($ram, 2) }
    $uptime = $null
    try { $uptime = [int]((Get-Date) - (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime).TotalMinutes } catch { }
    $free = $null
    try { $free = [math]::Round((New-Object System.IO.DriveInfo($env:SystemDrive)).TotalFreeSpace / 1GB, 2) } catch { }
    return [ordered]@{
        Taken           = (Get-Date).ToString('s')
        UptimeMinutes   = $uptime
        Processes       = @(Get-Process).Count
        RamUsedGB       = $ram
        ServicesRunning = @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Running' }).Count
        StartupEntries  = Get-UdpStartupEntryCount
        DesktopPrograms = Get-UdpDesktopProgramCount
        StoreApps       = Get-UdpStoreAppCount
        FreeDiskGB      = $free
        RestorePointsGB = Get-UdpRestorePointsGB
    }
}

# "5 November 2026, 19:30" whatever the Windows display language (UDP's text is English).
function Format-UdpDate {
    param($Date)
    return ([datetime]$Date).ToString('d MMMM yyyy, HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
}

# "-30 (-19%)", "+1.2 GB (+3%)" or "no change".
function Format-UdpReportChange {
    param([double]$Before, [double]$After, [int]$Decimals, [string]$Unit)
    $difference = [math]::Round($After - $Before, $Decimals)
    if ($difference -eq 0) { return 'no change' }
    $number = $difference.ToString("N$Decimals", [System.Globalization.CultureInfo]::InvariantCulture)
    if ($difference -gt 0) { $number = "+$number" }
    $text = "$number$Unit"
    if ($Before -ne 0) {
        $percent = [math]::Round(100 * ($After - $Before) / $Before)
        if ($percent -ne 0) {
            $sign = ''
            if ($percent -gt 0) { $sign = '+' }
            $text += " ($sign$percent%)"
        }
    }
    return $text
}

function Format-UdpReportValue {
    param($Value, [int]$Decimals, [string]$Unit)
    return (([double]$Value).ToString("N$Decimals", [System.Globalization.CultureInfo]::InvariantCulture) + $Unit)
}

# One row per metric: Label, Before, After, Change, and whether it improved.
function Get-UdpReportRows {
    param($Before, $After)
    $rows = @()
    $fair = Test-UdpFairMeasure -Before $Before -After $After
    foreach ($metric in $script:UdpReportMetrics) {
        # Not measured, for example by an older version of UDP.
        if ($null -eq $Before.($metric.Key) -or $null -eq $After.($metric.Key)) { continue }
        $b = [double]$Before.($metric.Key)
        $a = [double]$After.($metric.Key)
        $better = $null
        if ([math]::Round($a - $b, $metric.Decimals) -ne 0 -and $null -ne $metric.LowerIsBetter -and ($fair -or -not $metric.Live)) { $better = (($a -lt $b) -eq $metric.LowerIsBetter) }
        $rows += [pscustomobject]@{
            Label  = $metric.Label
            Before = Format-UdpReportValue -Value $b -Decimals $metric.Decimals -Unit $metric.Unit
            After  = Format-UdpReportValue -Value $a -Decimals $metric.Decimals -Unit $metric.Unit
            Change = Format-UdpReportChange -Before $b -After $a -Decimals $metric.Decimals -Unit $metric.Unit
            Better = $better
        }
    }
    return $rows
}

# How the numbers were measured and what they mean, for the window and the saved text.
function Get-UdpReportNotes {
    param($Before, $After)
    $notes = @("Before: measured when you clicked Start, $(Format-UdpUptime $Before.UptimeMinutes) after Windows had started. After: $(Format-UdpUptime $After.UptimeMinutes) after the last start.")
    if (-not (Test-UdpRestarted -Before $Before -After $After)) { $notes += 'Windows has not been restarted since the run (switching the PC off and on does not count while its fast startup is on). Some changes are not active yet, and processes, services and RAM cannot be compared, so they have no colour. Restart Windows, then click Measure again.' }
    elseif (Test-UdpFairMeasure -Before $Before -After $After) { $notes += 'Processes, services and RAM were measured shortly after a start both times, so they can be compared.' }
    elseif ($null -ne $Before.UptimeMinutes -and [double]$Before.UptimeMinutes -le $script:UdpFairUptime) { $notes += 'This PC had been on for a while before the second measurement, so processes, services and RAM also show what you have done since. They have no colour.' }
    else { $notes += 'A restart alone already ends many processes and services and frees RAM. This PC had been on for a while before, so these three do not show what UDP did, and they have no colour. For a fair comparison, restart the PC right before you run UDP.' }
    $notes += 'RAM is read the way Task Manager shows it, as the middle value of several readings, and depends on what is open. Right after the changes, Windows keeps working in the background for a while and that holds RAM: if the PC was still busy, click Measure again in a few minutes.'
    $notes += 'Programs, apps and startup entries can also change because of Windows itself or something you did meanwhile.'
    return ($notes -join ' ')
}

# "9 hours", "12 minutes"
function Format-UdpUptime {
    param($Minutes)
    if ($null -eq $Minutes) { return 'some time' }
    $minutes = [int]$Minutes
    if ($minutes -lt 120) { return "$minutes minutes" }
    if ($minutes -lt 2880) { return "$([int][math]::Round($minutes / 60)) hours" }
    return "$([int][math]::Round($minutes / 1440)) days"
}

# Where UDP keeps a copy of itself for the restart: the one-liner deletes its own copy when UDP closes.
function Get-UdpAppCopyPath {
    return (Join-Path (Get-UdpDataFolder) 'app')
}

function Test-UdpRunsFromCopy {
    param([Parameter(Mandatory)][hashtable]$Context)
    $root = (Resolve-Path -LiteralPath $Context.Root).ProviderPath.TrimEnd('\')
    return ($root -eq (Get-UdpAppCopyPath))
}

# Into UDP's data folder, which only administrators can change. Checked once more: the task below starts
# this copy with administrator rights.
function Copy-UdpApp {
    param([Parameter(Mandatory)][hashtable]$Context)
    $target = Get-UdpAppCopyPath
    if (Test-UdpRunsFromCopy -Context $Context) { return $target }
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop }
    [void][System.IO.Directory]::CreateDirectory($target, (New-UdpFolderRights))
    if (-not (Test-UdpProtectedFolder -Path $target)) { throw "others can change $target" }
    foreach ($item in 'UDP.ps1', 'src', 'ui', 'config') {
        Copy-Item -LiteralPath (Join-Path $Context.Root $item) -Destination $target -Recurse -Force -ErrorAction Stop
    }
    return $target
}

function Remove-UdpAppCopy {
    $copy = Get-UdpAppCopyPath
    if (Test-Path -LiteralPath $copy) { Remove-Item -LiteralPath $copy -Recurse -Force -ErrorAction SilentlyContinue }
}

# One-time task: 10 seconds after the next sign-in of the user who ran UDP, with administrator
# rights and no prompt. Registered when a run begins to change things and removed by UDP when nothing is
# left to do after a restart. The report window itself waits until Windows has settled before it measures, so
# it does not need to start later.
function Register-UdpRestartTask {
    param([Parameter(Mandatory)][hashtable]$Context)
    $app = Copy-UdpApp -Context $Context
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$(Join-Path $app 'UDP.ps1')`" -AfterRestart"

    $action = New-ScheduledTaskAction -Execute $powershell -Argument $arguments
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $trigger.Delay = 'PT10S'
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    # No time limit (0): a continued run can take hours, and Windows ends a task that is over its
    # limit. Priority 5 is the normal one; tasks get a lower one by default.
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Seconds 0) -Priority 5
    Register-ScheduledTask -TaskPath $script:UdpTaskPath -TaskName $script:UdpTaskName -Action $action -Trigger $trigger `
        -Principal $principal -Settings $settings -Description 'Ultimate Debloat Pack: opens UDP once after the restart, to show the before/after report or to continue a run that was interrupted. UDP removes it by itself.' -Force -ErrorAction Stop | Out-Null
    Write-UdpLog "If Windows restarts, UDP opens again after the next sign-in of $user (task $($script:UdpTaskPath)$($script:UdpTaskName))." -Level Info
}

function Test-UdpRestartTask {
    $ErrorActionPreference = 'Continue'
    $null = & (Join-Path $env:SystemRoot 'System32\schtasks.exe') /Query /TN "$($script:UdpTaskPath)$($script:UdpTaskName)" 2>$null
    return ($LASTEXITCODE -eq 0)
}

# Uses schtasks.exe, which answers at once: the ScheduledTasks module can take several seconds to
# load right after sign-in. The copy of UDP goes with the task, unless this UDP runs from it.
function Unregister-UdpRestartTask {
    param([Parameter(Mandatory)][hashtable]$Context)
    $ErrorActionPreference = 'Continue'
    $schtasks = Join-Path $env:SystemRoot 'System32\schtasks.exe'
    foreach ($task in @($script:UdpTaskName) + $script:UdpOldTaskNames) {
        $name = "$($script:UdpTaskPath)$task"
        $null = & $schtasks /Query /TN $name 2>$null
        if ($LASTEXITCODE -ne 0) { continue }
        $null = & $schtasks /Delete /TN $name /F 2>$null
        if ($LASTEXITCODE -eq 0) { Write-UdpLog "Removed the one-time task $name." -Level Info }
        else { Write-UdpLog "Could not remove the one-time task $name (schtasks exit code $LASTEXITCODE)." -Level Warning }
    }
    if (-not (Test-UdpRunsFromCopy -Context $Context)) { Remove-UdpAppCopy }
}

# Saves the finished report (JSON for UDP, text for people) and marks it done in state.json.
function Save-UdpReport {
    param($LastRun, $After)
    $folder = Join-Path (Get-UdpDataFolder) 'reports'
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $stamp = Format-UdpTime 'yyyyMMdd_HHmmss'
    $json = Join-Path $folder "report_$stamp.json"
    $text = Join-Path $folder "report_$stamp.txt"

    $document = [ordered]@{ run = $LastRun.date; version = $LastRun.version; before = $LastRun.before; after = $After }
    [System.IO.File]::WriteAllText($json, (ConvertTo-Json -InputObject $document -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

    $lines = @("Ultimate Debloat Pack - before/after report", "Run: $($LastRun.date) (UDP $($LastRun.version))", '')
    foreach ($row in (Get-UdpReportRows -Before $LastRun.before -After $After)) {
        $lines += ('{0,-48} {1,12} -> {2,12}   {3}' -f $row.Label, $row.Before, $row.After, $row.Change)
    }
    $lines += @('', (Get-UdpReportNotes -Before $LastRun.before -After $After))
    [System.IO.File]::WriteAllText($text, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

    Set-UdpReportDone -After $After -File $json
    Write-UdpLog "Report saved: $text" -Level Info
    return $json
}

# The measurement after the restart, on a background thread: Windows can need a few seconds for it.
# $RamGB: the middle of the readings the window has collected, or -1. Returns the measurement.
function Invoke-UdpReportMeasure {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$LastRun, [double]$RamGB = -1)
    $after = Get-UdpSnapshot -RamGB $RamGB
    [void](Save-UdpReport -LastRun $LastRun -After $after)
    Save-UdpReviewList -Context $Context
    return $after
}

# Reads the processor load, the RAM in use and how long the PC has been on, every 5 seconds, until
# $Readings.Stop. Right after a restart, Windows' first performance query can take several seconds.
# OwnPoints: how many restore points of UDP there are, -1 while that is not known.
function Invoke-UdpReportSampler {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$Readings)
    try { $Readings.OwnPoints = @(Get-UdpRestorePoints | Where-Object { $_.Own }).Count } catch { }
    $boot = $null
    $cpuState = @{}
    while (-not $Readings.Stop) {
        try {
            if (-not $boot) { $boot = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime }
            $cpu = Get-UdpCpuLoad -State $cpuState
            $ram = Get-UdpRamInUseGB
            $Readings.Cpu = $cpu
            $Readings.Ram = $ram
            $Readings.UptimeMinutes = ((Get-Date) - $boot).TotalMinutes
            $Readings.Error = $null
            $Readings.Count++
        }
        catch {
            if (-not $Readings.Error) { Write-UdpLog "Windows does not say how busy it is: $($_.Exception.Message)" -Level Warning }
            $Readings.Error = $_.Exception.Message
        }
        for ($i = 0; $i -lt 50 -and -not $Readings.Stop; $i++) { Start-Sleep -Milliseconds 100 }
    }
}
