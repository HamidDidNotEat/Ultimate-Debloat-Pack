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

.PARAMETER Report
    Show the before/after report. UDP starts itself with this switch once after the restart (a
    one-time task); it then waits until Windows has settled and measures the PC again.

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
    [switch]$Report
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

# For the log: how long UDP takes to show its window (written once the window is first drawn).
$UdpTiming = @{ ScriptStart = [DateTime]::Now }

$UdpScript = $PSCommandPath
$UdpRoot = $PSScriptRoot
$WindowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Show-UdpStartupError {
    param([string]$Message)
    try {
        Add-Type -AssemblyName PresentationFramework
        [System.Windows.MessageBox]::Show($Message, 'UDP', 'OK', 'Error') | Out-Null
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
    if ($Report) { $arguments += '-Report' }
    try {
        Start-Process -FilePath $WindowsPowerShell -ArgumentList ($arguments -join ' ') -Verb RunAs -ErrorAction Stop
    }
    catch {
        Show-UdpStartupError "UDP needs administrator rights to run.`r`n`r`n$($_.Exception.Message)"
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

# ---------------------------------------------------------------- 2. Show that UDP is starting
# The console is hidden, and loading UDP and checking the PC take a few seconds (longer on a new or
# busy PC), so a small window says UDP is starting until its own window or the report appears.
$UdpSplash = $null
if (-not $RevertBrowserPolicies) {
    try {
        . (Join-Path $UdpRoot 'src\UI\Splash.ps1')
        $splashText = 'Starting... checking this PC'
        if ($Report) { $splashText = 'Preparing your before/after report...' }
        $UdpSplash = Show-UdpSplash -Root $UdpRoot -Text $splashText
        $UdpTiming.Splash = [DateTime]::Now
    }
    catch {
        $UdpSplash = $null
    }
}

# ---------------------------------------------------------------- 3. Load UDP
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

    if ($Report) {
        Show-UdpReportMode -Context $context
        exit 0
    }

    # From here on, log lines go to the window's log panel (and to the log file).
    $context.Sync = New-UdpSync
    if (-not (Test-Path -LiteralPath $context.WorkDir)) { New-Item -ItemType Directory -Path $context.WorkDir -Force | Out-Null }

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
    Show-UdpStartupError $message
    exit 1
}
finally {
    if ($context.Splash) { try { $context.Splash.Close() } catch { } }
    if ($context.WorkDir -and (Test-Path -LiteralPath $context.WorkDir)) {
        Remove-Item -LiteralPath $context.WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit 0
