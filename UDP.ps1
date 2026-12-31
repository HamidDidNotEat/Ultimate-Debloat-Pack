<#
.SYNOPSIS
    UDP (Ultimate Debloat Pack): one wizard that runs Win11Debloat, O&O ShutUp10++, Bulk Crap
    Uninstaller, an alternative browser, Edge removal, NVCleanstall and Autoruns, one after another.

.DESCRIPTION
    Every tool is downloaded at run time from its official source (listed in config\tools.json)
    and verified (Authenticode signature or published SHA256) before it runs.
    Requires Windows PowerShell 5.1 and administrator rights; UDP re-launches itself if needed.

.PARAMETER DryRun
    Show what would happen without changing anything (can also be ticked on the welcome page).

.PARAMETER RevertBrowserPolicies
    Remove the browser policies UDP created (extensions, taskbar, default apps), then exit.
    No wizard is shown.

.PARAMETER AfterRestart
    UDP starts itself with this switch once after a restart (a one-time task). After a finished run it
    waits until Windows has settled, measures the PC again and shows the before/after report. After a
    run that the restart interrupted, it opens the wizard and offers to continue.

.EXAMPLE
    .\UDP.ps1
.EXAMPLE
    .\UDP.ps1 -DryRun
.EXAMPLE
    .\UDP.ps1 -RevertBrowserPolicies
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$RevertBrowserPolicies,
    [Alias('Report')]
    [switch]$AfterRestart
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

# For the log: how long UDP takes to show its window (written once the window is first drawn).
$UdpTiming = @{ ScriptStart = [DateTime]::Now }

$UdpScript = $PSCommandPath
$UdpRoot = $PSScriptRoot
$WindowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Show-UdpStartupMessage {
    param([string]$Message, [string]$Icon = 'Error')
    try {
        Add-Type -AssemblyName PresentationFramework
        [System.Windows.MessageBox]::Show($Message, 'UDP', 'OK', $Icon) | Out-Null
    }
    catch {
        Write-Host $Message -ForegroundColor Red
    }
}

# ---------------------------------------------------------------- 1. Right host, elevated
# WPF needs an STA thread, and Checkpoint-Computer / the Appx cmdlets used by Win11Debloat only
# exist in Windows PowerShell 5.1, so UDP always runs in powershell.exe 5.1 as administrator.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$isDesktop = ($PSVersionTable.PSEdition -ne 'Core' -and $PSVersionTable.PSVersion.Major -eq 5)
$isSta = ([System.Threading.Thread]::CurrentThread.ApartmentState -eq 'STA')

if (-not ($isAdmin -and $isDesktop -and $isSta)) {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA')
    # The wizard has its own window, so the console is hidden. The revert action has no window:
    # keep its console open so the result can be read.
    if ($RevertBrowserPolicies) { $arguments += '-NoExit' } else { $arguments += @('-WindowStyle', 'Hidden') }
    $arguments += @('-File', "`"$UdpScript`"")
    if ($DryRun) { $arguments += '-DryRun' }
    if ($RevertBrowserPolicies) { $arguments += '-RevertBrowserPolicies' }
    if ($AfterRestart) { $arguments += '-AfterRestart' }
    try {
        Start-Process -FilePath $WindowsPowerShell -ArgumentList ($arguments -join ' ') -Verb RunAs -ErrorAction Stop
    }
    catch {
        Show-UdpStartupMessage "UDP needs administrator rights to run.`r`n`r`n$($_.Exception.Message)"
        exit 1
    }
    exit 0
}

# Started from PowerShell 7, Windows PowerShell inherits PowerShell 7's module folders and can load
# modules that do not work in it. Keep only the Windows PowerShell folders, as Win11Debloat's own
# launcher does; the tools UDP starts inherit the cleaned list.
$modulePaths = @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -like '*WindowsPowerShell*' })
$systemModules = Join-Path $PSHOME 'Modules'
if ($modulePaths -notcontains $systemModules) { $modulePaths += $systemModules }
$env:PSModulePath = $modulePaths -join ';'

# PowerShell's own start counts only when this process was started to run UDP (Get.ps1,
# Run-UDP.bat, UDP's own restart as administrator, the report task), not when UDP.ps1 is run in a
# console that was already open.
if ([Environment]::CommandLine -like '*UDP.ps1*') {
    try { $UdpTiming.ProcessStart = (Get-Process -Id $PID).StartTime } catch { }
}

# ---------------------------------------------------------------- 2. Only one UDP at a time
. (Join-Path $UdpRoot 'src\Core\Instance.ps1')
$UdpInstance = Enter-UdpInstance
if (-not $UdpInstance) {
    if ($RevertBrowserPolicies) {
        Write-Host 'UDP is open. Close it first, then run this again.' -ForegroundColor Yellow
        exit 1
    }
    Request-UdpInstanceWindow
    if (-not $AfterRestart) { Show-UdpStartupMessage "UDP is already open, so it was not started a second time.`r`n`r`nIts window should be in front now. If you do not see it, click UDP in the taskbar." -Icon 'Information' }
    exit 0
}

# ---------------------------------------------------------------- 3. Show that UDP is starting
# The console is hidden, and loading UDP and checking the PC take a few seconds (longer on a new or
# busy PC), so a small window says UDP is starting until its own window or the report appears.
$UdpSplash = $null
if (-not $RevertBrowserPolicies) {
    try {
        . (Join-Path $UdpRoot 'src\UI\Splash.ps1')
        $splashText = 'Starting... checking this PC'
        if ($AfterRestart) { $splashText = 'Welcome back...' }
        $UdpSplash = Show-UdpSplash -Root $UdpRoot -Text $splashText
        $UdpTiming.Splash = [DateTime]::Now
    }
    catch {
        $UdpSplash = $null
    }
}

# ---------------------------------------------------------------- 4. Load UDP
foreach ($folder in 'src\Core', 'src\Steps', 'src\UI') {
    foreach ($file in (Get-ChildItem -Path (Join-Path $UdpRoot $folder) -Filter '*.ps1' | Sort-Object Name)) {
        . $file.FullName
    }
}

$context = @{
    Root    = $UdpRoot
    DryRun  = [bool]$DryRun
    WorkDir = Join-Path $env:TEMP 'UDP\work'
    Sync    = $null
    Config  = $null
    System  = $null
    # Filled when the Win11Debloat step runs: the verified release.
    Win11DebloatRelease = $null
    # The "UDP is starting" window; closed when the wizard or the report window is first drawn.
    Splash  = $UdpSplash
    # The marks of this UDP (src\Core\Instance.ps1).
    Instance = $UdpInstance
    # The run as it is remembered in state.json, while one is in progress (src\Core\RunRecord.ps1).
    RunRecord = $null
    # The name of the restore point this UDP created (src\Core\RestorePoint.ps1).
    RestorePoint = $null
    # For the list of installed and uninstalled apps (src\Core\Apps.ps1): one thread at a time works
    # with it, and tools that UDP installs for one run only do not belong on it.
    AppLock  = New-Object object
    OwnTools = New-Object System.Collections.ArrayList
}

try {
    Initialize-UdpLog -Context $context
    Initialize-UdpNetwork
    $context.Config = Import-UdpConfig -Path (Join-Path $UdpRoot 'config\tools.json')
    $UdpTiming.Loaded = [DateTime]::Now
    Write-UdpLog "UDP $($context.Config.project.version) started from $UdpRoot" -Level Step

    if ($RevertBrowserPolicies) {
        Remove-UdpBrowserPolicies -Context $context | Out-Null
        Write-UdpLog "Log file: $($context.LogFile)" -Level Info
        exit 0
    }

    # This folder holds the files UDP starts from after a restart and what it needs to undo things.
    try { Protect-UdpFolder -Path (Join-Path $env:ProgramData 'UDP') }
    catch { Write-UdpLog "Could not protect UDP's data folder: $($_.Exception.Message)" -Level Warning }

    if (Test-UdpRunCutOff -LastRun (Get-UdpState).LastRun) {
        # The wizard offers to continue the run. It has come back, so the task has done its work.
        Unregister-UdpRestartTask -Context $context
    }
    elseif ($AfterRestart) {
        Show-UdpReportMode -Context $context
        exit 0
    }

    # From here on, log lines go to the window's log panel (and to the log file).
    $context.Sync = New-UdpSync
    # No other UDP is open, so anything in here was left by one that was cut off.
    if (Test-Path -LiteralPath $context.WorkDir) { Remove-Item -LiteralPath $context.WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $context.WorkDir -Force | Out-Null

    Write-UdpLog 'Checking this PC' -Level Info
    $context.System = Get-UdpSystemInfo
    foreach ($line in ((Format-UdpSystemInfo -System $context.System) -split "`r`n")) { Write-UdpLog $line -Level Detail }

    $UdpTiming.Checked = [DateTime]::Now
    $context.Timing = $UdpTiming
    Set-UdpSplashText -Splash $context.Splash -Text 'Opening UDP...'
    Show-UdpWizard -Context $context
}
catch {
    if ($context.Splash) { try { $context.Splash.Close() } catch { } }
    $message = "UDP stopped because of an unexpected error:`r`n`r`n$($_.Exception.Message)"
    if ($context.LogFile) {
        Write-UdpLog ($_ | Out-String).Trim() -Level Error
        $message += "`r`n`r`nLog file: $($context.LogFile)"
    }
    Show-UdpStartupMessage $message
    exit 1
}
finally {
    if ($context.Splash) { try { $context.Splash.Close() } catch { } }
    if ($context.WorkDir -and (Test-Path -LiteralPath $context.WorkDir)) {
        Remove-Item -LiteralPath $context.WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    # Started from the copy kept for the restart: it goes too, unless it is needed once more.
    if ($context.Config -and (Test-UdpRunsFromCopy -Context $context) -and -not (Test-UdpRestartTask)) { Remove-UdpAppCopy }
    Exit-UdpInstance -Instance $UdpInstance
}
exit 0
