<#
.SYNOPSIS
    UDP (Ultimate Debloat Pack): one wizard that runs Win11Debloat, O&O ShutUp10++, Bulk Crap
    Uninstaller, an alternative browser, Edge removal, NVCleanstall and Autoruns, one after another.

.DESCRIPTION
    Every tool is downloaded at run time from its official source (listed in config\tools.json)
    and verified (Authenticode signature or SHA256) before it runs.
    Requires Windows PowerShell 5.1 and administrator rights; UDP asks for them itself. Before that, it
    moves into a folder that only administrators can change (src\Core\Start.ps1).

.PARAMETER DryRun
    Show what would happen without changing anything (can also be ticked on the welcome page).

.PARAMETER RevertBrowserPolicies
    Remove the policies UDP created (browser extensions and language, taskbar), then exit.
    No wizard is shown. Together with -DryRun it only says what it would remove.

.PARAMETER AfterRestart
    UDP starts itself with this switch once after a restart (a one-time task). After a finished run it
    waits until Windows has settled, measures the PC again and shows the before/after report. After a
    run that the restart interrupted, it opens the wizard and offers to continue.

.PARAMETER StartedBy
    Only for src\Start\Loader.ps1: the account (SID) of the person who started UDP.

.PARAMETER Signal
    Only for src\Start\Loader.ps1: the event to set as soon as there is something of UDP to see.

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
    [switch]$AfterRestart,
    [string]$StartedBy,
    [string]$Signal
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

# For the log: how long UDP takes to show its window (written once the window is first drawn).
$UdpTiming = @{ ScriptStart = [DateTime]::Now }
$UdpRoot = $PSScriptRoot

function Show-UdpStartupMessage {
    param([string]$Message, [string]$Icon = 'Error')
    if (Get-Command Send-UdpStartSignal -ErrorAction SilentlyContinue) { Send-UdpStartSignal -Name $Signal }
    try {
        Add-Type -AssemblyName PresentationFramework
        [System.Windows.MessageBox]::Show($Message, 'UDP', 'OK', $Icon) | Out-Null
    }
    catch {
        Write-Host $Message -ForegroundColor Red
    }
}

# ---------------------------------------------------------------- 1. Right host, elevated, in a safe folder
# Smart App Control, or a rule of a company or school: nothing below would work, nor would the tools.
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    Write-Host 'UDP cannot run on this PC: Windows only lets PowerShell work in a restricted mode here (Smart App Control, or a rule of a company or school).' -ForegroundColor Red
    exit 1
}
. (Join-Path $UdpRoot 'src\Core\Start.ps1')

# WPF needs an STA thread, and Checkpoint-Computer / the Appx cmdlets used by Win11Debloat only
# exist in Windows PowerShell 5.1, so UDP always runs in powershell.exe 5.1 as administrator.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$isDesktop = ($PSVersionTable.PSEdition -ne 'Core' -and $PSVersionTable.PSVersion.Major -eq 5)
$isSta = ([System.Threading.Thread]::CurrentThread.ApartmentState -eq 'STA')
# The loader has just made UDP's folder. The copy that opens after a restart has a safe one of its own.
$isSafe = $StartedBy -or (Test-UdpProtectedFolder -Path $UdpRoot)
$switches = @('DryRun', 'RevertBrowserPolicies', 'AfterRestart' | Where-Object { [bool](Get-Variable -Name $_ -ValueOnly) })

if (-not ($isAdmin -and $isDesktop -and $isSta -and $isSafe)) {
    $problem = 'Windows did not give it administrator rights. Sign in with an administrator account, or switch User Account Control on again.'
    if (-not $StartedBy) {
        if (-not $isAdmin) { Write-Host 'Starting UDP: please answer the question of Windows with Yes.' }
        try { $problem = Start-UdpElevated -Zip (Get-UdpOwnZip -Root $UdpRoot) -Switches $switches -ShowConsole:$RevertBrowserPolicies }
        catch { $problem = $_.Exception.Message }
    }
    if (-not $problem) { exit 0 }
    Show-UdpStartupMessage "UDP could not start.`r`n`r`n$problem"
    exit 1
}

# "Windows PowerShell (x86)" sees another System32 folder and another part of the registry.
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA')
    if (-not $RevertBrowserPolicies) { $arguments += @('-WindowStyle', 'Hidden') }
    $arguments += @('-File', $PSCommandPath) + @($switches | ForEach-Object { "-$_" })
    if ($StartedBy) { $arguments += @('-StartedBy', $StartedBy) }
    if ($Signal) { $arguments += @('-Signal', $Signal) }
    & (Join-Path ([Environment]::GetFolderPath('Windows')) 'Sysnative\WindowsPowerShell\v1.0\powershell.exe') $arguments
    exit $LASTEXITCODE
}
Reset-UdpEnvironment

# PowerShell's own start counts only when this process was started to run UDP (the loader or the task
# after a restart), not when UDP.ps1 is run in a console that was already open.
if ([Environment]::CommandLine -like '*UDP.ps1*') {
    try { $UdpTiming.ProcessStart = (Get-Process -Id $PID).StartTime } catch { }
}

# ---------------------------------------------------------------- 2. Only one UDP at a time
. (Join-Path $UdpRoot 'src\Core\Instance.ps1')
$UdpInstance = Enter-UdpInstance
if (-not $UdpInstance) {
    if ($RevertBrowserPolicies) {
        Write-Host 'UDP is open. Close it first, then run this again.' -ForegroundColor Yellow
        if ($StartedBy) { [void](Read-Host 'Press Enter to close this window') }
        exit 1
    }
    Request-UdpInstanceWindow
    if (-not $AfterRestart) { Show-UdpStartupMessage "UDP is already open, so it was not started a second time.`r`n`r`nIts window should be in front now. If you do not see it, click UDP in the taskbar. If somebody else is signed in on this PC too, it may be open there: close it there first." -Icon 'Information' }
    exit 0
}

# ---------------------------------------------------------------- 3. Show that UDP is starting
# The console is hidden, and loading UDP and checking the PC take a few seconds (longer on a new or
# busy PC), so a small window says UDP is starting until its own window or the report appears.
$UdpSplash = $null
if (-not $RevertBrowserPolicies) {
    try {
        . (Join-Path $UdpRoot 'src\UI\Splash.ps1')
        $splashText = 'Starting...'
        if ($AfterRestart) { $splashText = 'Welcome back...' }
        $UdpSplash = Show-UdpSplash -Root $UdpRoot -Text $splashText
        $UdpTiming.Splash = [DateTime]::Now
    }
    catch {
        $UdpSplash = $null
    }
}
Send-UdpStartSignal -Name $Signal

# ---------------------------------------------------------------- 4. Load UDP
$context = @{
    Root    = $UdpRoot
    DryRun  = [bool]$DryRun
    WorkDir = $null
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
    # The name of the restore point of this run (src\Core\RestorePoint.ps1).
    RestorePoint = $null
    # For the list of installed and uninstalled apps (src\Core\Apps.ps1): one thread at a time works
    # with it, and tools that UDP installs for one run only do not belong on it.
    AppLock  = New-Object object
    OwnTools = New-Object System.Collections.ArrayList
}
$exitCode = 0

try {
    foreach ($folder in 'src\Core', 'src\Steps', 'src\UI') {
        foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $UdpRoot $folder) -Filter '*.ps1' | Sort-Object Name)) {
            . $file.FullName
        }
    }

    # Everything UDP keeps is in here: nobody else may change it, and nothing of somebody else is used.
    $folderNotes = @(Initialize-UdpDataFolder -Path (Get-UdpDataFolder))
    Set-UdpTempFolder
    $context.WorkDir = Join-Path (Get-UdpDataFolder) 'work'
    Initialize-UdpLog -Context $context
    Initialize-UdpNetwork
    $context.Config = Import-UdpConfig -Path (Join-Path $UdpRoot 'config\tools.json')
    $UdpTiming.Loaded = [DateTime]::Now
    Write-UdpLog "UDP $($context.Config.project.version) started from $UdpRoot" -Level Step
    foreach ($note in $folderNotes) { Write-UdpLog $note -Level Warning }

    if ($RevertBrowserPolicies) {
        [void](Remove-UdpBrowserPolicies -Context $context)
        Write-UdpLog "Log file: $($context.LogFile)" -Level Info
    }
    else {
        $cutOff = Test-UdpRunCutOff -LastRun (Get-UdpState).LastRun
        # The wizard offers to continue the run. It has come back, so the task has done its work.
        if ($cutOff) { Unregister-UdpRestartTask -Context $context }

        # From here on, log lines go to the window's log panel (and to the log file).
        $context.Sync = New-UdpSync
        # No other UDP is open, so anything in here was left by one that was cut off.
        New-UdpSafeFolder -Path $context.WorkDir

        if ($AfterRestart -and -not $cutOff) { Show-UdpReportMode -Context $context }
        else {
            Write-UdpLog 'Checking this PC' -Level Info
            $context.System = Get-UdpCheckedSystem -Context $context -StartedBy $StartedBy
            foreach ($line in ((Format-UdpSystemInfo -System $context.System) -split "`r`n")) { Write-UdpLog $line -Level Detail }
            $UdpTiming.Checked = [DateTime]::Now
            $context.Timing = $UdpTiming
            if (Confirm-UdpAccount -Context $context) {
                Set-UdpSplashText -Splash $context.Splash -Text 'Opening UDP...'
                Show-UdpWizard -Context $context
            }
        }
    }
}
catch {
    Close-UdpSplash -Context $context
    $message = "UDP stopped because of an unexpected error:`r`n`r`n$($_.Exception.Message)"
    if ($context.LogFile) {
        Write-UdpLog ($_ | Out-String).Trim() -Level Error
        $message += "`r`n`r`nLog file: $($context.LogFile)"
    }
    Show-UdpStartupMessage $message
    $exitCode = 1
}
finally {
    # Whatever goes wrong in here must not hide what happened above, nor keep the next UDP from starting.
    try { Close-UdpSplash -Context $context } catch { }
    try {
        if ($context.WorkDir -and (Test-Path -LiteralPath $context.WorkDir)) {
            Remove-Item -LiteralPath $context.WorkDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        if ($context.WorkDir) { Remove-UdpTempFolder }
        # Started from the copy kept for the restart: it goes too, unless it is needed once more.
        if ($context.Config -and (Test-UdpRunsFromCopy -Context $context) -and -not (Test-UdpRestartTask)) { Remove-UdpAppCopy }
    }
    catch { Write-UdpLog "Could not clean up: $($_.Exception.Message)" -Level Warning }
    try { Close-UdpLog -Context $context } catch { }
    Exit-UdpInstance -Instance $UdpInstance
}
# The revert has a console of its own when UDP had to start as administrator first.
if ($RevertBrowserPolicies -and $StartedBy) { [void](Read-Host 'Press Enter to close this window') }
# "exit" waits for every thread, also for one whose question Windows never answers: this PowerShell would stay
# open, invisible. Only when it was started for UDP alone. The loader still has to delete UDP's folder.
if ([Environment]::CommandLine -like '*-File*UDP.ps1*') { [Environment]::Exit($exitCode) }
exit $exitCode
