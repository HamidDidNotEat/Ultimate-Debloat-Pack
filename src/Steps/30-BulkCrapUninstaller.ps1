# Step 3: Bulk Crap Uninstaller (https://github.com/BCUninstaller/Bulk-Crap-Uninstaller).
# Interactive only: UDP never uninstalls anything itself and ships no uninstall list.
# "Run once": portable build from the official release, removed with the temp folder at the end.
# "Keep it installed": installed with winget.
# BCU binaries are not Authenticode-signed; see the "integrity" notes in config/tools.json.
# BCU opens in English (its Language setting), like UDP's guide.

function Test-UdpBcuAvailable {
    param([hashtable]$Context)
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
        $lines += 'Download the portable release from GitHub, check its SHA256 digest, use it once and delete it at the end'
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
# empty MiscVersion, which BCU accepts.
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

# The release to use, with the SHA256 GitHub publishes for it. The pinned one (tools.json) needs no
# question to GitHub's API; it is also the fallback when a newer one cannot be verified.
function Get-UdpBcuRelease {
    param($Tool)
    $known = $Tool.githubRelease.knownGood
    $release = [pscustomobject]@{ Tag = $known.tag; Name = $known.asset; Sha256 = $known.sha256 }
    try {
        if ((Get-UdpGitHubLatestTag -Repo $Tool.githubRelease.repo) -eq $known.tag) { return $release }
        $latest = Get-UdpGitHubLatestRelease -Repo $Tool.githubRelease.repo
        $asset = Get-UdpGitHubAsset -Release $latest -Pattern $Tool.githubRelease.assetPattern
        $digest = Get-UdpGitHubAssetSha256 -Asset $asset
        if ($digest) { return [pscustomobject]@{ Tag = $latest.tag_name; Name = $asset.name; Sha256 = $digest } }
        Write-UdpLog "GitHub publishes no SHA256 for $($asset.name); using BCU $($known.tag) instead." -Level Warning
    }
    catch [System.OperationCanceledException] { throw }
    catch { Write-UdpLog "$($_.Exception.Message) Using BCU $($known.tag) instead." -Level Warning }
    return $release
}

function Get-UdpBcuPortable {
    param([hashtable]$Context, $Tool)

    # Prepared in the background while an earlier step ran (and checked again just now)?
    $prepared = Get-UdpPreparedTool -Context $Context -Id 'bcu'
    if ($prepared) { return $prepared }

    $release = Get-UdpBcuRelease -Tool $Tool
    $folder = New-UdpWorkFolder -Context $Context -Name 'bcu'
    $archive = Join-Path $folder $release.Name
    Get-UdpCheckedFile -Uri (Get-UdpGitHubFileUrl -Repo $Tool.githubRelease.repo -Tag $release.Tag -Name $release.Name) -OutFile $archive -Label $Tool.name -Sha256 $release.Sha256 | Out-Null

    $extracted = Join-Path $folder 'extracted'
    New-Item -ItemType Directory -Path $extracted -Force | Out-Null
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    Set-UdpStepText "Unpacking $($Tool.name)"
    # Relative names: tar.exe cannot open a full path with letters outside the PC's own code page (a
    # Cyrillic or Japanese user name on a Western Windows, for example).
    $code = Invoke-UdpProcess -FilePath $tar -WorkingDirectory $folder -ArgumentList @('-xf', $release.Name, '-C', 'extracted') -Label 'tar'
    if ($code -ne 0) { throw "Extracting $($release.Name) failed (tar exit code $code)." }

    # The archive has one build per architecture plus a launcher at the top; start the matching build directly.
    $archFolder = 'win-x64'
    if ($Context.System.Architecture -eq 'arm64') { $archFolder = 'win-arm64' }
    foreach ($candidate in @((Join-Path $extracted "$archFolder\$($Tool.exeName)"), (Join-Path $extracted $Tool.exeName))) {
        if (Test-Path -LiteralPath $candidate) {
            Write-UdpLog "Using BCU $($release.Tag) (portable)" -Level Info
            return $candidate
        }
    }
    $found = Get-ChildItem -LiteralPath $extracted -Recurse -File -Filter $Tool.exeName | Select-Object -First 1
    if ($found) { return $found.FullName }
    throw "$($Tool.exeName) was not found in $($release.Name)."
}

function Get-UdpBcuInstalled {
    param([hashtable]$Context, $Tool, [switch]$RemoveAtEnd)

    $before = Get-UdpWingetPackageState -Id $Tool.winget
    $install = Install-UdpWingetPackage -Context $Context -Id $Tool.winget -Label $Tool.name
    if (-not $install.Success) { throw "winget could not install BCU (exit code $($install.ExitCode))." }
    if ($Context.DryRun) { return $null }
    if ($RemoveAtEnd -and $before -eq 'Missing') {
        # Surely not one of your programs: it comes and goes with this run.
        if ($null -ne $Context.OwnTools) { [void]$Context.OwnTools.Add($Tool.uninstallDisplayName) }
        Register-UdpCleanup -Description 'Uninstall Bulk Crap Uninstaller (installed for this run only)' -Data @{ Id = $Tool.winget } -Action {
            param($Context, $Data)
            Uninstall-UdpWingetPackage -Context $Context -Id $Data.Id | Out-Null
        }
    }

    $location = Get-UdpInstallLocation -DisplayNamePattern $Tool.uninstallDisplayName
    $candidates = @()
    if ($location) { $candidates += (Join-Path $location $Tool.exeName) }
    $candidates += (Join-Path $env:ProgramFiles "BCUninstaller\$($Tool.exeName)")
    $candidates += (Join-Path ${env:ProgramFiles(x86)} "BCUninstaller\$($Tool.exeName)")

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    throw 'BCU was installed but BCUninstaller.exe was not found.'
}

function Invoke-UdpBcu {
    param([hashtable]$Context, [hashtable]$Options)

    $tool = Get-UdpToolConfig -Context $Context -Id 'bcu'

    try {
        if ($Options.Mode -eq 'Install') {
            $exe = Get-UdpBcuInstalled -Context $Context -Tool $tool
        }
        elseif ($Context.System.TarSupports7z) {
            $exe = Get-UdpBcuPortable -Context $Context -Tool $tool
        }
        else {
            Write-UdpLog 'The built-in tar.exe cannot extract .7z here (older Windows); using winget for this run instead.' -Level Warning
            if (-not (Get-UdpWingetPath)) {
                return New-UdpStepResult -Status Skipped -Message 'Neither the portable build (needs a newer tar.exe) nor winget is available.'
            }
            $exe = Get-UdpBcuInstalled -Context $Context -Tool $tool -RemoveAtEnd
        }
    }
    catch [System.Security.SecurityException] {
        return New-UdpStepResult -Status Skipped -Message $_.Exception.Message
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

    if ($settingsPath) {
        try {
            $previous = Set-UdpBcuLanguage -SettingsPath $settingsPath -Setting $language.setting -Value $language.value
            if ($previous -and $previous -ne $language.value) {
                Write-UdpLog "BCU's language was '$previous'; set to English ($($language.value)) in $settingsPath. You can change it in BCU's settings." -Level Info
            }
            else { Write-UdpLog "BCU opens in English ($settingsPath)" -Level Detail }
        }
        catch { Write-UdpLog "Could not set BCU's language in $settingsPath ($($_.Exception.Message)); it opens in the Windows language." -Level Warning }
    }

    $run = Invoke-UdpInteractiveProcess -FilePath $exe -Label 'Bulk Crap Uninstaller' -WorkingDirectory (Split-Path -Parent $exe) -WaitForProcessName $tool.processName
    return New-UdpToolResult -Run $run -Name 'BCU'
}
