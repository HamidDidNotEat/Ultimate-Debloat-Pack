# Step 3: Bulk Crap Uninstaller (https://github.com/BCUninstaller/Bulk-Crap-Uninstaller).
# Interactive only: UDP never uninstalls anything itself and ships no uninstall list.
# "Run once": portable build from the official release, removed with UDP's work folder at the end.
# "Keep it installed": installed with winget.
# BCU binaries are not Authenticode-signed; see the "integrity" notes in config/tools.json.
# BCU opens in English (its Language setting), like UDP's guide.

function Test-UdpBcuAvailable {
    param([hashtable]$Context)
    if ($Context.System.Architecture -eq 'x86') { return New-UdpAvailability $false 'BCU needs a 64-bit Windows.' }
    if (-not $Context.System.Internet) { return New-UdpAvailability $false 'No internet connection.' }
    return New-UdpAvailability $true
}

function Get-UdpBcuPlan {
    param([hashtable]$Context, [hashtable]$Options)
    $lines = @()
    if ($Options.Mode -eq 'Install') {
        $lines += 'Install Bulk Crap Uninstaller with winget (Klocman.BulkCrapUninstaller) and keep it installed'
    }
    elseif ($Context.System.TarSupports7z) {
        $lines += 'Download the portable release from GitHub, check it against the SHA256 that UDP knows, use it once and delete it at the end'
    }
    else {
        $lines += 'This Windows cannot extract the portable .7z archive, so BCU is installed with winget and uninstalled at the end'
    }
    $lines += 'Show a short guide, then open BCU in English and wait until you close it'
    return $lines
}

# BCU keeps its settings in BCUninstaller.settings next to BCUninstaller.exe, or next to its
# launcher when the exe is one of the win-x64 / win-arm64 builds below it: the same rule as
# Program.PrepareSettings in BCU's source.
function Get-UdpBcuSettingsPath {
    param([Parameter(Mandatory)][string]$ExePath, [string]$FileName = 'BCUninstaller.settings')
    $folder = Split-Path -Parent $ExePath
    $parent = Split-Path -Parent $folder
    if ($parent -and (Split-Path -Leaf $folder) -clike 'win-*' -and (Test-Path -LiteralPath (Join-Path $parent 'BCUninstaller.exe'))) { $folder = $parent }
    return (Join-Path $folder $FileName)
}

# Sets BCU's interface language in its settings file before BCU starts and returns the value it
# replaces ('' if none). An existing file keeps every other setting. A missing file, or one BCU
# would throw away itself (unreadable, or without MiscVersion), is replaced by a new file with an
# empty MiscVersion, which BCU accepts; the old one stays next to it as .old.
function Set-UdpBcuLanguage {
    param([Parameter(Mandatory)][string]$SettingsPath, [string]$Setting = 'Language', [Parameter(Mandatory)][string]$Value)

    $xml = $null
    if (Test-Path -LiteralPath $SettingsPath) {
        try {
            $existing = New-Object System.Xml.XmlDocument
            $existing.Load($SettingsPath)
            if ($existing.SelectSingleNode('/Settings/MiscVersion')) { $xml = $existing }
        }
        catch { $xml = $null }
    }
    if (-not $xml) {
        if (Test-Path -LiteralPath $SettingsPath) { Copy-Item -LiteralPath $SettingsPath -Destination "$SettingsPath.old" -Force }
        $xml = New-Object System.Xml.XmlDocument
        [void]$xml.AppendChild($xml.CreateXmlDeclaration('1.0', 'utf-8', ''))
        $root = $xml.AppendChild($xml.CreateElement('Settings'))
        [void]$root.AppendChild($xml.CreateElement('MiscVersion'))
    }

    $previous = ''
    $node = $xml.SelectSingleNode("/Settings/$Setting")
    if ($node) { $previous = $node.InnerText }
    else { $node = $xml.DocumentElement.AppendChild($xml.CreateElement($Setting)) }
    $node.InnerText = $Value
    $xml.Save($SettingsPath)
    return $previous
}

function Get-UdpBcuBriefing {
    return @'
## What you will see
A list of every desktop program on this PC. The first time, BCU asks a few setup questions: keep the suggested answers.

## Step by step
1. Tick the box next to each program you want to remove. You can tick several.
2. Click "Uninstall" in the toolbar, check the list and confirm.
3. Some programs open their own uninstaller: answer its questions (usually Yes, Remove or Next).
4. When BCU offers to look for leftovers, accept. Remove only the items rated "Very good", check "Good" ones yourself, and leave "Questionable" and "Bad" ones alone. Then click "Delete selected".
5. If a program asks to restart the PC, choose No or Later: UDP restarts once, at the end.
6. Close BCU with the X when you are done.

## Do NOT uninstall
- GPU, chipset, audio or network drivers
- Microsoft Visual C++ Redistributables, .NET and DirectX runtimes
- Microsoft Edge WebView2 Runtime (many apps need it)
- Microsoft Edge itself (UDP removes it in a later step and keeps WebView2)
- Microsoft 365 or Office, if you use Word, Excel, Outlook or OneNote
- Game anti-cheat services (Easy Anti-Cheat, BattlEye, Riot Vanguard, ...), or games stop launching

## Do I need to save?
No. Each uninstall happens right away. UDP notes what you uninstall: if you miss a program later, start UDP again and click "Put apps back" on the first page. It comes back like new, without its old settings.

> Keep "Show system components" and "Show protected items" switched off in the filters on the left (they are off by default). You do not need BCU's startup manager: Autoruns comes later.
'@
}

# The portable release that this version of UDP was tested with (config/tools.json).
function Get-UdpBcuPortable {
    param([hashtable]$Context, $Tool)

    # Prepared in the background while an earlier step ran (and checked again just now)?
    $prepared = Get-UdpPreparedTool -Context $Context -Id 'bcu'
    if ($prepared) { return $prepared }

    $release = $Tool.githubRelease
    $folder = New-UdpWorkFolder -Context $Context -Name 'bcu'
    $archive = Join-Path $folder $release.asset
    Get-UdpCheckedFile -Uri (Get-UdpGitHubFileUrl -Repo $release.repo -Tag $release.tag -Name $release.asset) -OutFile $archive -Label $Tool.name -Sha256 $release.sha256 | Out-Null

    $extracted = Join-Path $folder 'extracted'
    New-Item -ItemType Directory -Path $extracted -Force | Out-Null
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    Set-UdpStepText "Unpacking $($Tool.name)"
    # Relative names: tar.exe cannot open a full path with letters outside the PC's own code page.
    $code = Invoke-UdpProcess -FilePath $tar -WorkingDirectory $folder -ArgumentList @('-xf', $release.asset, '-C', 'extracted') -Label 'tar' -Name "Unpacking $($Tool.name)" -StopText 'Stop unpacking'
    if ($code -ne 0) { throw "Unpacking $($release.asset) failed (tar exit code $code)." }

    # The archive has one build per architecture plus a launcher at the top; start the matching build directly.
    $archFolder = 'win-x64'
    if ($Context.System.Architecture -eq 'arm64') { $archFolder = 'win-arm64' }
    foreach ($candidate in @((Join-Path $extracted "$archFolder\$($Tool.exeName)"), (Join-Path $extracted $Tool.exeName))) {
        if (Test-Path -LiteralPath $candidate) {
            Write-UdpLog "Using BCU $($release.tag) (portable)" -Level Info
            return $candidate
        }
    }
    throw "$($Tool.exeName) was not found in $($release.asset)."
}

function Get-UdpBcuInstalled {
    param([hashtable]$Context, $Tool, [switch]$RemoveAtEnd)

    # Is it one of your programs already? winget may not know; Windows' own list tells it too.
    $there = Get-UdpWingetPackageState -Id $Tool.winget
    if ($there -eq 'Unknown' -and @(Get-UdpUninstallEntries | Where-Object { $_.Name -like $Tool.uninstallDisplayName }).Count -eq 0) { $there = 'Missing' }
    $install = Install-UdpWingetPackage -Context $Context -Id $Tool.winget -Label $Tool.name
    if ($Context.DryRun) { return $null }
    if (-not $install.Success) { throw "winget could not install BCU. $(Get-UdpWingetProblem -Code $install.ExitCode)" }
    # You want to keep it now, although an earlier run could not remove the one it had installed.
    if (-not $RemoveAtEnd) { Unregister-UdpCleanup -Id $Tool.winget }
    elseif ($there -eq 'Missing') { Register-UdpCleanup -Context $Context -Id $Tool.winget -Name $Tool.name -Entry $Tool.uninstallDisplayName }

    $exe = Find-UdpInstalledExe -DisplayNamePattern $Tool.uninstallDisplayName -Folder 'BCUninstaller' -ExeName $Tool.exeName
    if (-not $exe) { throw 'BCU is installed, but BCUninstaller.exe was not found in a folder that only administrators can change. Choose "Run once" on its page instead.' }
    return $exe
}

function Invoke-UdpBcu {
    param([hashtable]$Context, [hashtable]$Options)

    $tool = Get-UdpToolConfig -Context $Context -Id 'bcu'

    if ($Options.Mode -eq 'Install') {
        $exe = Get-UdpBcuInstalled -Context $Context -Tool $tool
    }
    elseif ($Context.System.TarSupports7z) {
        $exe = Get-UdpBcuPortable -Context $Context -Tool $tool
    }
    else {
        Write-UdpLog 'The built-in tar.exe cannot extract .7z here (older Windows); using winget for this run instead.' -Level Warning
        if (-not (Get-UdpWingetPath)) {
            return New-UdpStepResult -Status Failed -Message 'This Windows cannot unpack BCU by itself, and winget, which could install it, is missing or too old. Install "App Installer" from the Microsoft Store, then try again.'
        }
        $exe = Get-UdpBcuInstalled -Context $Context -Tool $tool -RemoveAtEnd
    }

    $language = $tool.language
    $settingsPath = $null
    if ($language -and $exe) { $settingsPath = Get-UdpBcuSettingsPath -ExePath $exe -FileName $language.settingsFile }

    if ($Context.DryRun) {
        if ($settingsPath) { Write-UdpLog "[dry run] would set $($language.setting) = $($language.value) in $settingsPath, so BCU opens in English" -Level DryRun }
        Write-UdpLog '[dry run] would show the BCU guide, open BCU and wait until it is closed' -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: BCU not opened.'
    }

    $answer = Request-UdpDecision -Context $Context -Kind 'Briefing' -Title 'Bulk Crap Uninstaller' -Body (Get-UdpBcuBriefing) -Buttons @(
        (New-UdpButton 'launch' 'Open Bulk Crap Uninstaller' -Primary),
        (New-UdpButton 'skip' 'Skip this step'))
    if ($answer -ne 'launch') { return New-UdpStepResult -Status Skipped -Message 'Skipped by you.' }

    $previous = ''
    if ($settingsPath) {
        try {
            $previous = Set-UdpBcuLanguage -SettingsPath $settingsPath -Setting $language.setting -Value $language.value
            Write-UdpLog "BCU opens in English ($settingsPath)" -Level Detail
        }
        catch { Write-UdpLog "Could not set BCU's language in $settingsPath ($($_.Exception.Message)); it opens in the Windows language." -Level Warning }
    }

    try { $run = Invoke-UdpInteractiveProcess -FilePath $exe -Label 'Bulk Crap Uninstaller' -WorkingDirectory (Split-Path -Parent $exe) -WaitForProcessName $tool.processName }
    finally {
        # A BCU of your own gets the language back that you had chosen in it.
        if ($previous -and $previous -ne $language.value) {
            try { [void](Set-UdpBcuLanguage -SettingsPath $settingsPath -Setting $language.setting -Value $previous) }
            catch { Write-UdpLog "BCU stays in English: its language ($previous) could not be set again. You can change it in its settings." -Level Warning }
        }
    }
    return New-UdpToolResult -Run $run -Name 'BCU'
}
