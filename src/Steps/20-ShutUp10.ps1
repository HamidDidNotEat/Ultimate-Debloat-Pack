# Step 2: O&O ShutUp10++ (https://www.oo-software.com/en/shutup10).
# GUI mode: UDP opens ShutUp10++ in English (/lang:en, from its own command-line help, so it
# matches UDP's guide) and waits until it is closed.
# Silent mode: imports the user's own exported settings with "OOSU10.exe <file>.cfg /quiet", the
# syntax written by ShutUp10++ in the header of its exported files. UDP ships no .cfg, so no setting
# IDs are invented here.

# The settings file you chose in UDP. It is kept in UDP's data folder, so it is still there next time,
# whichever way UDP is started.
function Get-UdpShutUp10ChosenPath {
    param([hashtable]$Context)
    return (Join-Path (Get-UdpDataFolder) (Get-UdpToolConfig -Context $Context -Id 'shutup10').userConfigFile)
}

# The settings file UDP uses: the one you chose, or config\ooshutup10.cfg in UDP's own folder.
function Get-UdpShutUp10ConfigPath {
    param([hashtable]$Context)
    $chosen = Get-UdpShutUp10ChosenPath -Context $Context
    if (Test-Path -LiteralPath $chosen) { return $chosen }
    return (Join-Path $Context.Root "config\$((Get-UdpToolConfig -Context $Context -Id 'shutup10').userConfigFile)")
}

# Looks into a settings file. ShutUp10++ writes one line per setting: its number, then + for on or -
# for off. Problem: why it is not such a file, in plain words; empty when it is one.
function Read-UdpShutUp10Config {
    param([Parameter(Mandatory)][string]$Path)
    $info = @{ Settings = 0; On = 0; Problem = '' }
    try {
        $file = Get-Item -LiteralPath $Path -ErrorAction Stop
        if ($file.PSIsContainer) { $info.Problem = 'This is a folder, not a file.'; return $info }
        if ($file.Length -gt 1MB) { $info.Problem = 'This file is too large for a settings file of ShutUp10++.'; return $info }
        foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
            if ($line -notmatch '^[A-Za-z]\d{3}\s+([+-])') { continue }
            $info.Settings++
            if ($Matches[1] -eq '+') { $info.On++ }
        }
        if ($info.Settings -eq 0) { $info.Problem = 'This is not a settings file of ShutUp10++. In ShutUp10++, use File > Export settings to make one.' }
    }
    catch { $info.Problem = "The file could not be read: $($_.Exception.Message)" }
    return $info
}

# Keeps a copy of the file you chose. Throws, in plain words, when it is not a settings file.
function Save-UdpShutUp10Config {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Path)
    $info = Read-UdpShutUp10Config -Path $Path
    if ($info.Problem) { throw $info.Problem }
    $target = Get-UdpShutUp10ChosenPath -Context $Context
    $folder = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    if ([System.IO.Path]::GetFullPath($Path) -ne $target) { Copy-Item -LiteralPath $Path -Destination $target -Force -ErrorAction Stop }
    Write-UdpLog "Settings file for ShutUp10++: $(Split-Path -Leaf $Path) ($($info.Settings) settings, $($info.On) on), kept as $target" -Level Info
}

function Test-UdpShutUp10Available {
    param([hashtable]$Context)
    if (-not $Context.System.Internet) { return New-UdpAvailability $false 'No internet connection.' }
    return New-UdpAvailability $true
}

function Get-UdpShutUp10Plan {
    param([hashtable]$Context, [hashtable]$Options)
    $lines = @('Download OOSU10.exe from oo-software.com and check that it is signed by O&O Software GmbH')
    if ($Options.Mode -eq 'Silent') {
        $lines += "Apply your exported settings silently: OOSU10.exe `"$(Get-UdpShutUp10ConfigPath -Context $Context)`" /quiet"
    }
    else {
        $lines += 'Show a short guide, then open ShutUp10++ in English and wait until you close it'
    }
    return $lines
}

# Arguments for the interactive mode: the language switch (English, like UDP's guide).
function Get-UdpShutUp10GuiArguments {
    param([hashtable]$Context)
    $tool = Get-UdpToolConfig -Context $Context -Id 'shutup10'
    if ($tool.language) { return @($tool.language.argument) }
    return @()
}

function Get-UdpShutUp10Briefing {
    return @'
## What you will see
A list of Windows privacy settings. Each row has a switch: green means the protection is on. The icon next to it shows how safe it is: a green tick is recommended, a yellow sign is a limited recommendation, a red sign is not recommended.

## Step by step
1. Click the "Actions" menu at the top, then "Apply only recommended settings".
2. If ShutUp10++ asks to create a system restore point, click No: UDP already created one.
3. Optional: read the yellow items one by one and switch on the ones you understand. Leave the red ones alone.
4. Close ShutUp10++ with the X in the top-right corner. If it offers its Premium edition, click "No, thanks".
5. If it then says that a restart is needed, do NOT click "Restart Windows": close that message. UDP restarts once, at the end.

## Do I need to save?
No. Each switch is applied as soon as you click it. There is no Save button.

## The same settings next time?
Use "File > Export settings" and save the file, in your documents for example. Next time, choose that file on UDP's ShutUp10++ page and UDP applies it by itself.

> UDP continues automatically when you close ShutUp10++. To undo later: open it again and use "Actions > Undo all changes".
'@
}

function Invoke-UdpShutUp10 {
    param([hashtable]$Context, [hashtable]$Options)

    $tool = Get-UdpToolConfig -Context $Context -Id 'shutup10'

    if ($Options.Mode -eq 'Silent') {
        $configPath = Get-UdpShutUp10ConfigPath -Context $Context
        if (-not (Test-Path -LiteralPath $configPath)) { return New-UdpStepResult -Status Skipped -Message 'No settings file was chosen, so there was nothing to apply.' }
        $config = Read-UdpShutUp10Config -Path $configPath
        if ($config.Problem) { return New-UdpStepResult -Status Skipped -Message "Your settings file ($configPath) cannot be used. $($config.Problem)" }
    }

    $exe = Get-UdpPortableTool -Context $Context -ToolId 'shutup10' -ExeName $tool.exeName

    if ($Options.Mode -eq 'Silent') {
        if ($Context.DryRun) {
            Write-UdpLog "[dry run] would run: $exe `"$configPath`" /quiet" -Level DryRun
            return New-UdpStepResult -Status Success -Message 'Dry run: settings not applied.'
        }
        Set-UdpStepText 'Applying the settings from your file'
        $exitCode = Invoke-UdpProcess -FilePath $exe -ArgumentList @($configPath, '/quiet') -Label 'ShutUp10++'
        if ($exitCode -eq $script:UdpStoppedCode) { return New-UdpStepResult -Status Failed -Message 'You stopped ShutUp10++ before it was finished, so perhaps only a part of your settings was applied.' }
        if ($exitCode -ne 0) { return New-UdpStepResult -Status Failed -Message "ShutUp10++ ended with code $exitCode, so your settings were perhaps not applied." }
        return New-UdpStepResult -Status Success -Message "ShutUp10++ took the $($config.Settings) settings from your file and reported no error."
    }

    $arguments = @(Get-UdpShutUp10GuiArguments -Context $Context)
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would show the ShutUp10++ guide, open it ($(Split-Path -Leaf $exe) $($arguments -join ' ')) and wait until it is closed" -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: ShutUp10++ not opened.'
    }

    $answer = Request-UdpDecision -Context $Context -Kind 'Briefing' -Title 'O&O ShutUp10++' -Body (Get-UdpShutUp10Briefing) -Buttons @(
        (New-UdpButton 'launch' 'Open ShutUp10++' -Primary),
        (New-UdpButton 'skip' 'Skip this step'))
    if ($answer -ne 'launch') { return New-UdpStepResult -Status Skipped -Message 'Skipped by you.' }

    $run = Invoke-UdpInteractiveProcess -FilePath $exe -ArgumentList $arguments -Label 'ShutUp10++' -WaitForProcessName ([System.IO.Path]::GetFileNameWithoutExtension($exe))
    return New-UdpToolResult -Run $run -Name 'ShutUp10++'
}
