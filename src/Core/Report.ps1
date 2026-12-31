# Before/after report. UDP measures the PC when a run starts, then opens once more after the
# restart (a one-time scheduled task at the next sign-in), waits until Windows has settled,
# measures again and shows what changed. Reports are saved in %ProgramData%\UDP\reports.
# The same task brings UDP back when Windows restarts in the middle of a run, so the run can be
# continued.

$script:UdpTaskPath = '\UDP\'
$script:UdpTaskName = 'Open UDP after the restart'
# The task of UDP 0.1.8 to 0.1.19.
$script:UdpOldTaskNames = @('Before and after report')

# What the report compares. LowerIsBetter decides whether a change is shown as an improvement.
$script:UdpReportMetrics = @(
    @{ Key = 'Processes'; Label = 'Running processes'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'RamUsedGB'; Label = 'RAM in use'; LowerIsBetter = $true; Decimals = 1; Unit = ' GB' }
    @{ Key = 'ServicesRunning'; Label = 'Running services'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'StartupEntries'; Label = 'Startup entries (Run keys and Startup folders)'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'DesktopPrograms'; Label = 'Desktop programs installed'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'StoreApps'; Label = 'Store apps installed'; LowerIsBetter = $true; Decimals = 0; Unit = '' }
    @{ Key = 'FreeDiskGB'; Label = 'Free space on the system drive'; LowerIsBetter = $false; Decimals = 1; Unit = ' GB' }
    # Explains why there can be less free space after a run. No better or worse: it is your way back.
    @{ Key = 'RestorePointsGB'; Label = 'Of that drive, used by restore points'; LowerIsBetter = $null; Decimals = 1; Unit = ' GB' }
)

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

function Get-UdpDesktopProgramCount {
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    # Programs as Settings > Apps lists them: named entries that are not hidden components or updates.
    $names = @(Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and $_.SystemComponent -ne 1 -and -not $_.ParentKeyName -and -not $_.ReleaseType } |
            ForEach-Object { $_.DisplayName } | Sort-Object -Unique)
    return $names.Count
}

function Get-UdpStoreAppCount {
    # Apps from the Store (not frameworks, Windows system components or the empty package 0.0.0.0 that
    # Windows keeps in the place of some discontinued apps), for all users when allowed.
    try { $packages = @(Get-AppxPackage -AllUsers -PackageTypeFilter Main -ErrorAction Stop) }
    catch { $packages = @(Get-AppxPackage -PackageTypeFilter Main -ErrorAction SilentlyContinue) }
    return @($packages | Where-Object { -not $_.IsFramework -and [string]$_.SignatureKind -eq 'Store' -and [string]$_.Version -ne '0.0.0.0' } | ForEach-Object { $_.Name } | Sort-Object -Unique).Count
}

# RAM in use as Task Manager shows it: total memory minus available memory (free and standby)
# minus the modified list (memory waiting to be written to disk, which Task Manager shows apart).
# The performance class has the same names in every Windows language; if it is missing, fall back
# to total minus available.
function Get-UdpRamInUseGB {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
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
function Get-UdpSnapshot {
    param([double]$RamGB = -1, [int]$RamSamples = 1)
    if ($RamGB -lt 0) {
        $readings = @()
        for ($i = 0; $i -lt [math]::Max(1, $RamSamples); $i++) {
            if ($i -gt 0) { Start-Sleep -Seconds 2 }
            $readings += Get-UdpRamInUseGB
        }
        $RamGB = Get-UdpMedian -Values $readings
    }
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $drive = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction SilentlyContinue
    return [ordered]@{
        Taken           = (Get-Date).ToString('s')
        UptimeMinutes   = [int]((Get-Date) - $os.LastBootUpTime).TotalMinutes
        Processes       = @(Get-Process).Count
        RamUsedGB       = [math]::Round($RamGB, 2)
        ServicesRunning = @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Running' }).Count
        StartupEntries  = Get-UdpStartupEntryCount
        DesktopPrograms = Get-UdpDesktopProgramCount
        StoreApps       = Get-UdpStoreAppCount
        FreeDiskGB      = [math]::Round([double]$drive.FreeSpace / 1GB, 2)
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
        $percent = [math]::Round(100 * $difference / $Before)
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
    foreach ($metric in $script:UdpReportMetrics) {
        # Not measured, for example by an older version of UDP.
        if ($null -eq $Before.($metric.Key) -or $null -eq $After.($metric.Key)) { continue }
        $b = [double]$Before.($metric.Key)
        $a = [double]$After.($metric.Key)
        $better = $null
        if ([math]::Round($a - $b, $metric.Decimals) -ne 0 -and $null -ne $metric.LowerIsBetter) { $better = (($a -lt $b) -eq $metric.LowerIsBetter) }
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

# Where UDP keeps a copy of itself for the restart: the one-liner deletes its own copy when UDP closes.
function Get-UdpAppCopyPath {
    return (Join-Path $env:ProgramData 'UDP\app')
}

function Test-UdpRunsFromCopy {
    param([Parameter(Mandatory)][hashtable]$Context)
    $root = (Resolve-Path -LiteralPath $Context.Root).ProviderPath.TrimEnd('\')
    return ($root -eq (Get-UdpAppCopyPath))
}

# Only administrators may change this folder, everybody may read it. By default any program can add
# files to a folder in %ProgramData%, and what is in here is started with administrator rights.
function Protect-UdpFolder {
    param([Parameter(Mandatory)][string]$Path)
    # A link would hand these rights to whatever it points at.
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint) { throw "$Path is a link to another folder." }
    $system = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
    $administrators = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $users = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-545')
    $security = New-Object System.Security.AccessControl.DirectorySecurity
    $security.SetAccessRuleProtection($true, $false)
    $security.SetOwner($administrators)
    foreach ($rule in @(@($system, 'FullControl'), @($administrators, 'FullControl'), @($users, 'ReadAndExecute'))) {
        $security.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($rule[0], $rule[1], 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
    }
    [System.IO.Directory]::SetAccessControl($Path, $security)
}

function Copy-UdpApp {
    param([Parameter(Mandatory)][hashtable]$Context)
    $target = Get-UdpAppCopyPath
    if (Test-UdpRunsFromCopy -Context $Context) { return $target }
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop }
    New-Item -ItemType Directory -Path $target -ErrorAction Stop | Out-Null
    # Before anything is copied into it.
    Protect-UdpFolder -Path $target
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
# rights and no prompt. Registered when a run starts and removed by UDP when nothing is left to do
# after a restart. The report window itself waits until Windows has settled before it measures, so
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
    $folder = Join-Path $env:ProgramData 'UDP\reports'
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $json = Join-Path $folder "report_$stamp.json"
    $text = Join-Path $folder "report_$stamp.txt"

    $document = [ordered]@{ run = $LastRun.date; version = $LastRun.version; before = $LastRun.before; after = $After }
    [System.IO.File]::WriteAllText($json, (ConvertTo-Json -InputObject $document -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

    $lines = @("Ultimate Debloat Pack - before/after report", "Run: $($LastRun.date) (UDP $($LastRun.version))", '')
    foreach ($row in (Get-UdpReportRows -Before $LastRun.before -After $After)) {
        $lines += ('{0,-48} {1,12} -> {2,12}   {3}' -f $row.Label, $row.Before, $row.After, $row.Change)
    }
    [System.IO.File]::WriteAllText($text, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

    Set-UdpReportDone -After $After -File $json
    Write-UdpLog "Report saved: $text" -Level Info
    return $json
}
