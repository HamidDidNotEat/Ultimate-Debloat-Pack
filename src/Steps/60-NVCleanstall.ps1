# Step 6: NVCleanstall by TechPowerUp. Only offered when an NVIDIA GPU is detected.
# Installed with winget. If winget fails, UDP opens the official download page, lets you pick the
# installer you downloaded and checks that it is signed by TechPowerUp before running it.

function Test-UdpNVCleanstallAvailable {
    param([hashtable]$Context)
    if (-not $Context.System.NvidiaGpu) { return New-UdpAvailability $false 'No NVIDIA graphics card detected.' }
    if (-not $Context.System.Internet) { return New-UdpAvailability $false 'No internet connection.' }
    return New-UdpAvailability $true
}

function Get-UdpNVCleanstallPlan {
    param([hashtable]$Context, [hashtable]$Options)
    return @(
        'Install NVCleanstall with winget (TechPowerUp.NVCleanstall)',
        'Show a short guide, then open NVCleanstall and wait until you close it'
    )
}

function Get-UdpNVCleanstallBriefing {
    return @'
## What you will see
A wizard that downloads the official NVIDIA driver and builds a lighter installer with only the parts you choose. The exact labels can differ slightly between versions.

## Step by step
1. On the first page, choose to install the best driver for your hardware, then click Next.
2. Components: keep "Display Driver" (always needed). Add PhysX, and HD Audio only if your sound goes through HDMI or DisplayPort (TV or monitor speakers). Click Next.
3. Tweaks: tick "Disable Installer Telemetry & Advertising" and "Perform a Clean Installation". Click Next.
4. NVCleanstall downloads the driver and builds the installer, which takes a few minutes. Then click Install and follow the NVIDIA installer.
5. The screen may go black for a moment during the installation. That is normal.
6. When the installation has finished, close NVCleanstall with the X.

## Trade-off
Without the NVIDIA App you lose DLSS Override, ShadowPlay (Instant Replay and recording) and Smooth Motion. Alternatives: NVIDIA Profile Inspector for per-game driver settings, OBS Studio for recording.

> UDP continues automatically when you close NVCleanstall. It stays installed so you can use it for the next driver update.
'@
}

function Find-UdpNVCleanstallExe {
    param($Tool)
    return (Find-UdpInstalledExe -DisplayNamePattern $Tool.uninstallDisplayName -Folder 'NVCleanstall' -ExeName $Tool.exeName)
}

# Fallback when winget is missing or fails: the user downloads the installer from TechPowerUp. Returns '' when
# its setup was open, otherwise why not. What others can change is only used as a copy in UDP's own folder.
function Install-UdpNVCleanstallManually {
    param([hashtable]$Context, $Tool)

    $answer = Request-UdpDecision -Context $Context -Kind 'Confirm' -Title 'Download NVCleanstall manually' -Body (
        "winget could not install NVCleanstall.`r`n`r`n" +
        "UDP can open the official TechPowerUp download page. Download the installer there, then come back and select the downloaded file. " +
        'UDP checks that it is signed by TechPowerUp before running it.') -Buttons @(
        (New-UdpButton 'open' 'Open the download page' -Primary),
        (New-UdpButton 'skip' 'Skip NVCleanstall'))
    if ($answer -ne 'open') { return 'you did not want to download it yourself' }

    # Through Explorer, so the browser does not start with UDP's administrator rights.
    Open-UdpPage -Address $Tool.downloadPage
    $file = ''
    while (-not $file) {
        $answer = Request-UdpDecision -Context $Context -Kind 'Confirm' -Beside -Title 'Download NVCleanstall' -Body (
            "1. On the TechPowerUp page, click Download and choose any server.`r`n" +
            "2. Wait until the download is finished.`r`n" +
            '3. Click "Choose the file" here and select the file you downloaded.') -Buttons @(
            (New-UdpButton 'choose' 'Choose the file' -Primary),
            (New-UdpButton 'skip' 'Skip'))
        if ($answer -ne 'choose') { return 'you skipped the download' }
        $file = Request-UdpDecision -Context $Context -Kind 'PickFile' -Title 'Select the NVCleanstall installer' -Body 'Select the NVCleanstall installer you just downloaded.' -FileFilter 'NVCleanstall installer|NVCleanstall*.exe|Programs|*.exe'
        # You are closing UDP: no further question.
        if (-not $file -and $Context.Sync.Aborted) { return 'UDP was being closed' }
        if ($file -and -not (Test-Path -LiteralPath $file)) { $file = '' }
    }

    $copy = Join-Path (New-UdpWorkFolder -Context $Context -Name 'nvcleanstall') 'NVCleanstall-setup.exe'
    Copy-Item -LiteralPath $file -Destination $copy -ErrorAction Stop
    Assert-UdpSignature -Path $copy -Tool $Tool
    $run = Invoke-UdpInteractiveProcess -FilePath $copy -Label 'The NVCleanstall installer'
    if ($run.ExitCode -ne 0) { Write-UdpLog "The NVCleanstall installer ended with code $($run.ExitCode)." -Level Warning; return "its setup ended with code $($run.ExitCode)" }
    return ''
}

function Invoke-UdpNVCleanstall {
    param([hashtable]$Context, [hashtable]$Options)

    $tool = Get-UdpToolConfig -Context $Context -Id 'nvcleanstall'

    if ($Context.DryRun) {
        Install-UdpWingetPackage -Context $Context -Id $tool.winget | Out-Null
        Write-UdpLog '[dry run] would show the NVCleanstall guide, open NVCleanstall and wait until it is closed' -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: NVCleanstall not installed or opened.'
    }

    $exe = Find-UdpNVCleanstallExe -Tool $tool
    if ($exe) {
        Write-UdpLog 'NVCleanstall is already installed.' -Level Info
    }
    else {
        $install = Install-UdpWingetPackage -Context $Context -Id $tool.winget -Label $tool.name
        $exe = Find-UdpNVCleanstallExe -Tool $tool
        if (-not $exe -and $install.ExitCode -eq $script:UdpStoppedCode) { return New-UdpStepResult -Status Failed -Message 'You stopped the installation of NVCleanstall.' }
        if (-not $exe) {
            $problem = Install-UdpNVCleanstallManually -Context $Context -Tool $tool
            $exe = Find-UdpNVCleanstallExe -Tool $tool
            $reason = 'winget says that it is installed, but UDP cannot find it.'
            if (-not $install.Success) { $reason = Get-UdpWingetProblem -Code $install.ExitCode }
            if (-not $exe -and $problem) { return New-UdpStepResult -Status Skipped -Message "NVCleanstall is not installed: $reason Then $problem." }
            if (-not $exe) { return New-UdpStepResult -Status Failed -Message 'After the installation, NVCleanstall.exe was not found in a folder that only administrators can change.' }
        }
    }

    $answer = Request-UdpDecision -Context $Context -Kind 'Briefing' -Title 'NVCleanstall' -Body (Get-UdpNVCleanstallBriefing) -Buttons @(
        (New-UdpButton 'launch' 'Open NVCleanstall' -Primary),
        (New-UdpButton 'skip' 'Skip this step'))
    if ($answer -ne 'launch') { return New-UdpStepResult -Status Skipped -Message 'Skipped by you. NVCleanstall stays installed for later driver updates.' }

    $run = Invoke-UdpInteractiveProcess -FilePath $exe -Label 'NVCleanstall' -WorkingDirectory (Split-Path -Parent $exe) -WaitForProcessName $tool.processName -WaitForChildName $tool.childProcessName
    return New-UdpToolResult -Run $run -Name 'NVCleanstall' -Note ' It stays installed so you can use it for future driver updates.'
}
