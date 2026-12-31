<#
.SYNOPSIS
    Offline and online self-checks for UDP. Changes nothing on the system.

.DESCRIPTION
    Always: parses every .ps1 file, checks that source files are plain ASCII (Windows PowerShell 5.1
    reads files without a BOM as ANSI), validates config/tools.json and config/apps.json, loads every
    XAML page and runs small unit checks.
    -Online: also downloads the pinned UninstallEdge.ps1, the latest Win11Debloat release, BCU's
    settings code, Chromium's ApplicationLocaleValue policy definition and Microsoft's Office setup to
    check that UDP still understands them, and looks up every ID in config/apps.json. Nothing of it
    is started.
    -DryRunSteps: also runs every step in dry-run mode without the window (needs administrator
    rights because Win11Debloat -WhatIf does).
    What UDP does when something goes wrong is checked by Test-Failures.ps1.

    Run with Windows PowerShell 5.1:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File tests\Test-UDP.ps1 [-Online] [-DryRunSteps]
#>
param(
    [switch]$Online,
    [switch]$DryRunSteps
)

$ErrorActionPreference = 'Stop'
# As UDP.ps1 does: PowerShell 7's modules, inherited when it started this, do not work here.
$env:PSModulePath = (@($env:PSModulePath -split ';' | Where-Object { $_ -like '*WindowsPowerShell*' }) + (Join-Path $PSHOME 'Modules') | Select-Object -Unique) -join ';'
$root = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.ArrayList

function Assert-Udp {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { Write-Host "  ok    $Message" -ForegroundColor Green }
    else { Write-Host "  FAIL  $Message" -ForegroundColor Red; [void]$failures.Add($Message) }
}

Write-Host "UDP self-test ($($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion))" -ForegroundColor Cyan

# ------------------------------------------------------------------ syntax and encoding
Write-Host 'Syntax and encoding'
$sourceFiles = Get-ChildItem -Path $root -Recurse -File -Include '*.ps1', '*.bat', '*.xaml', '*.json', '*.yml' |
    Where-Object { $_.FullName -notmatch '\\\.git\\' -and -not $_.FullName.StartsWith((Join-Path $root 'work\')) }
foreach ($file in $sourceFiles) {
    $relative = $file.FullName.Substring($root.Length + 1)
    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    $nonAscii = @($bytes | Where-Object { $_ -gt 127 }).Count
    Assert-Udp ($nonAscii -eq 0) "$relative is ASCII"
    if ($file.Extension -eq '.ps1') {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        Assert-Udp ($errors.Count -eq 0) "$relative parses ($(@($errors | ForEach-Object { $_.Message }) -join '; '))"
    }
    if ($file.Extension -eq '.bat') {
        $text = [System.IO.File]::ReadAllText($file.FullName)
        $lfOnly = ([regex]::Matches($text, "(?<!`r)`n")).Count
        Assert-Udp ($lfOnly -eq 0) "$relative uses CRLF line endings"
    }
}

# ------------------------------------------------------------------ load UDP
foreach ($folder in 'src\Core', 'src\Steps') {
    foreach ($file in (Get-ChildItem -Path (Join-Path $root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
}

$workDir = Join-Path $env:TEMP 'UDP-test'
# Left behind by a test run that was cut off.
if (Test-Path -LiteralPath $workDir) { Remove-Item -LiteralPath $workDir -Recurse -Force }
$context = @{ Root = $root; DryRun = $true; WorkDir = $workDir; Sync = $null; Quiet = $true }
Set-UdpLogContext -Context $context
New-Item -ItemType Directory -Path $workDir -Force | Out-Null

# ------------------------------------------------------------------ config
Write-Host 'config/tools.json'
$context.Config = Import-UdpConfig -Path (Join-Path $root 'config\tools.json')
Assert-Udp $true 'tools.json loads'
$entries = @($context.Config.tools.PSObject.Properties | Where-Object { $_.Name -ne 'browser' })
$entries += @($context.Config.tools.browser.browsers.PSObject.Properties)
foreach ($property in $entries) {
    $tool = $property.Value
    Assert-Udp ([bool]$tool.name -and [bool]$tool.homepage -and [bool]$tool.license) "$($property.Name): name, homepage and license are set"
}
foreach ($id in 'shutup10', 'autoruns') {
    Assert-Udp ([bool]$context.Config.tools.$id.integrity.expectedSigner) "$id has an expected signer"
}
foreach ($browser in $context.Config.tools.browser.browsers.PSObject.Properties) {
    Assert-Udp ([bool]$browser.Value.integrity.expectedSigner) "browser $($browser.Name) has an expected signer"
    Assert-Udp ([bool]$browser.Value.winget) "browser $($browser.Name) has a winget id"
    Assert-Udp (@($browser.Value.extensions | Where-Object { -not $_.description }).Count -eq 0) "browser $($browser.Name): every extension has a description"
}
Assert-Udp ($context.Config.tools.edgeRemoval.sha256 -match '^[0-9a-f]{64}$') 'Edge removal has a pinned SHA256'
Assert-Udp ($context.Config.tools.edgeRemoval.revision -match '^[0-9a-f]{40}$' -and $context.Config.tools.edgeRemoval.url -like "*/raw/$($context.Config.tools.edgeRemoval.revision)/*") 'Edge removal URL is pinned to one gist revision'
Assert-Udp ([string]$context.Config.project.startCommand -like "irm $($context.Config.project.website)*| iex") 'The start command uses the website address'
$version = $context.Config.project.version
$changelog = [System.IO.File]::ReadAllText((Join-Path $root 'CHANGELOG.md'))
Assert-Udp ($changelog.Contains("## [$version]")) "CHANGELOG.md has a section for version $version"
$catalogIds = @(Get-UdpStepCatalog | ForEach-Object { $_.Id })
foreach ($step in Get-UdpStepCatalog) {
    foreach ($function in $step.Available, $step.Plan, $step.Invoke) {
        Assert-Udp ([bool](Get-Command $function -ErrorAction SilentlyContinue)) "$($step.Id): function $function exists"
    }
}
Assert-Udp (($catalogIds -join ',') -eq 'win11debloat,shutup10,bcu,browser,edge,nvcleanstall,autoruns') 'Steps are in the required order'

Write-Host 'config/apps.json'
$appsConfig = $context.Config.apps
$knownApps = @($appsConfig.apps)
Assert-Udp ($knownApps.Count -ge 20 -and @($knownApps | ForEach-Object { $_.name } | Select-Object -Unique).Count -eq $knownApps.Count) "apps.json lists $($knownApps.Count) apps, each name once"
$badApps = @($knownApps | Where-Object {
        $app = $_
        $ways = @('store', 'winget', 'office' | Where-Object { $app.$_ })
        -not $app.name -or $ways.Count -ne 1 -or
        ($app.store -and $app.store -notmatch '^(9[A-Z0-9]{11}|XP[A-Z0-9]{12})$') -or
        ($app.winget -and ($app.winget -notmatch '^\w+(\.[\w+]+)+$' -or -not $app.page)) -or
        # Without one of these UDP could not tell whether it is installed.
        -not ($app.packages -or $app.program -or $app.appPath) -or
        ($app.replaces -and -not $app.replacesNote) -or
        ($app.parts -and (-not $app.partNote -or @($app.parts.PSObject.Properties | Where-Object { $_.Value -notmatch '^9[A-Z0-9]{11}$' }).Count -gt 0)) -or
        @($app.offBy | Where-Object { $_ -and ($_.key -notmatch '^HK(LM|CU):\\SOFTWARE\\Policies\\' -or -not $_.name -or $null -eq $_.value) }).Count -gt 0
    } | ForEach-Object { $_.name })
Assert-Udp ($badApps.Count -eq 0) "Every app in apps.json has one source, a way to recognise it and what goes with that ($($badApps -join ', '))"
$badPatterns = @($knownApps | Where-Object { $_.program } | Where-Object { try { $null = [regex]::new($_.program); $false } catch { $true } })
Assert-Udp ($badPatterns.Count -eq 0) 'Every name pattern in apps.json is valid'
$redist = @($knownApps | Where-Object { $_.winget -eq 'Microsoft.VCRedist.2015+.x64' })[0].program
Assert-Udp ('Microsoft Visual C++ 2015-2022 Redistributable (x64) - 14.38.33135' -match $redist -and 'Microsoft Visual C++ v14 Redistributable (x64) - 14.52.37025' -match $redist -and
    'Microsoft Visual C++ 2015-2022 Redistributable (x86) - 14.38.33135' -notmatch $redist -and 'Microsoft Visual C++ 2013 Redistributable (x64) - 12.0.40664' -notmatch $redist) 'The Visual C++ runtime is recognised under its old and its new name, and not mixed up with others'
Assert-Udp ([bool]$appsConfig.officeSetup.integrity.expectedSigner -and [bool]$appsConfig.officeSetup.homepage) 'Microsoft''s Office setup has an expected signer'
$programs = @(Get-UdpInstalledPrograms)
# The list removes spaces around a name and the report does not, so a few names may count once more there.
$counted = Get-UdpDesktopProgramCount
Assert-Udp ($programs.Count -gt 0 -and [math]::Abs($counted - @($programs | ForEach-Object { $_.name } | Sort-Object -Unique).Count) -le 3) "The list of apps has the desktop programs the before/after report counts ($counted)"
$storeError = ''
try { $storeApps = @(Get-UdpInstalledStoreApps) } catch { $storeError = $_.Exception.Message }
if ($storeError -and $env:CI -eq 'true') { Write-Host "  skip  this Windows has no Store apps ($storeError)" -ForegroundColor Yellow }
else { Assert-Udp (-not $storeError -and @($storeApps | Where-Object { -not $_.name -or $_.id -notmatch '^Store\\.+_[a-z0-9]+$' }).Count -eq 0) "Windows lists its Store apps ($($storeApps.Count)) with a name and a package family name $storeError" }

# ------------------------------------------------------------------ unit checks
Write-Host 'Helpers'
$sums = "aaaa  other.zip`n" + ('b' * 64) + "  Win11Debloat.zip`n"
Assert-Udp ((Get-UdpHashFromSums -SumsText $sums -FileName 'Win11Debloat.zip') -eq ('b' * 64)) 'Get-UdpHashFromSums finds the right line'
Assert-Udp ($null -eq (Get-UdpHashFromSums -SumsText $sums -FileName 'missing.zip')) 'Get-UdpHashFromSums returns null for a missing file'
Assert-Udp ((Format-UdpArgument 'C:\Program Files\x.cfg') -eq '"C:\Program Files\x.cfg"') 'Format-UdpArgument quotes paths with spaces'
Assert-Udp ((Format-UdpArgument '/quiet') -eq '/quiet') 'Format-UdpArgument leaves simple arguments alone'
$hashFile = Join-Path $workDir 'sha256-test.txt'
[System.IO.File]::WriteAllText($hashFile, 'abc', (New-Object System.Text.ASCIIEncoding))
Assert-Udp ((Get-UdpFileSha256 -Path $hashFile) -eq 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad') 'Get-UdpFileSha256 gives the standard SHA256 of "abc"'
Assert-Udp (Test-UdpFileHash -Path $hashFile -ExpectedSha256 'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD') 'Test-UdpFileHash accepts an uppercase checksum'
$usesGetFileHash = @(Get-ChildItem -Path $root -Recurse -Filter '*.ps1' | Where-Object { $_.FullName -notmatch '\\tests\\' } |
        Select-String -Pattern 'Get-FileHash\s+-' | ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
Assert-Udp ($usesGetFileHash.Count -eq 0) "No script calls Get-FileHash, which is missing on some Windows builds ($($usesGetFileHash -join ', '))"
$esc = [char]27
Assert-Udp ((ConvertTo-UdpPlainText "$esc[40;32m EDGE REMOVED! $esc[97m-done") -eq ' EDGE REMOVED! -done') 'Terminal colour codes are removed from tool output'
Assert-Udp ((@(Get-UdpEdgeExePaths) | Where-Object { $_ -is [array] }).Count -eq 0) 'Get-UdpEdgeExePaths returns a flat list'
$layoutXml = [xml](New-UdpTaskbarLayoutXml -Pins @(
        [pscustomobject]@{ type = 'DesktopApp'; id = 'Microsoft.Windows.Explorer' },
        [pscustomobject]@{ type = 'DesktopLink'; id = 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\A & B.lnk' },
        [pscustomobject]@{ type = 'UWA'; id = 'Microsoft.WindowsStore_8wekyb3d8bbwe!App' }))
$pinNodes = @($layoutXml.LayoutModificationTemplate.CustomTaskbarLayoutCollection.TaskbarLayout.TaskbarPinList.ChildNodes)
Assert-Udp ($layoutXml.LayoutModificationTemplate.CustomTaskbarLayoutCollection.PinListPlacement -eq 'Replace') 'Taskbar layout replaces the default pins (Edge)'
Assert-Udp ($pinNodes.Count -eq 3 -and @($pinNodes | Where-Object { $_.PinGeneration -ne '1' }).Count -eq 0) 'Every taskbar pin can be unpinned for good (PinGeneration)'
Assert-Udp ($pinNodes[1].DesktopApplicationLinkPath -eq 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs\A & B.lnk') 'Taskbar layout escapes the shortcut path'
foreach ($case in @(@(26200, 1, $true), @(26100, 4484, $true), @(26100, 4483, $false), @(22631, 5549, $true), @(22000, 9999, $false), @(19045, 1, $false))) {
    $supported = Test-UdpTaskbarLayoutSupported -Context @{ System = @{ Build = $case[0]; UBR = $case[1] } }
    Assert-Udp ($supported -eq $case[2]) "Taskbar layout on build $($case[0]).$($case[1]): $($case[2])"
}
$associationsXml = [xml](New-UdpDefaultAssociationsXml -Version 3 -Associations ([pscustomobject]@{ ApplicationName = 'Firefox'; Associations = @(
                [pscustomobject]@{ Identifier = 'https'; ProgId = 'FirefoxURL-308046B0AF4A39CB' },
                [pscustomobject]@{ Identifier = '.pdf'; ProgId = 'FirefoxPDF-308046B0AF4A39CB' }) }))
$associationNodes = @($associationsXml.DefaultAssociations.Association)
Assert-Udp ($associationsXml.DefaultAssociations.Version -eq '3' -and $associationNodes.Count -eq 2) 'Default associations file has the Version and every type'
Assert-Udp (@($associationNodes | Where-Object { $_.Suggested -ne 'true' }).Count -eq 0) 'Every default association is applied once only (Suggested)'
Assert-Udp (-not (Test-UdpDefaultAssociationsSupported -Context @{ System = @{ EditionID = 'Core'; Build = 26200 } }).Available) 'Default associations policy is not offered on Windows Home'
Assert-Udp ((Test-UdpDefaultAssociationsSupported -Context @{ System = @{ EditionID = 'Professional'; Build = 26200; DomainJoined = $true } }).Available) 'Default associations policy is offered on a company PC (domain-joined)'
Assert-Udp (-not (Test-UdpDefaultAssociationsSupported -Context @{ System = @{ EditionID = 'Professional'; Build = 26200; DomainJoined = $false } }).Available) 'Default associations policy is not offered on a normal Pro PC, where Windows ignores it'
$firefoxConfig = $context.Config.tools.browser.browsers.firefox
if (Test-UdpBrowserInstalled -Browser $firefoxConfig) {
    $firefoxTypes = Get-UdpBrowserAssociations -Browser $firefoxConfig
    Assert-Udp ($firefoxTypes -and @($firefoxTypes.Associations | Where-Object { $_.Identifier -eq 'https' }).Count -eq 1) "Firefox's registered types are read ($(@($firefoxTypes.Associations).Count) types)"
}
Assert-Udp ((Format-UdpReportChange -Before 156 -After 126 -Decimals 0 -Unit '') -eq '-30 (-19%)') 'Report change: fewer processes'
Assert-Udp ((Format-UdpReportChange -Before 2.9 -After 2.3 -Decimals 1 -Unit ' GB') -eq '-0.6 GB (-21%)') 'Report change: less RAM'
Assert-Udp ((Format-UdpReportChange -Before 40 -After 40 -Decimals 0 -Unit '') -eq 'no change') 'Report change: no change'
Assert-Udp ((Format-UdpDate '2026-11-05T19:30:00') -eq '5 November 2026, 19:30') 'Dates are shown in English'
Assert-Udp ((Get-UdpMedian -Values @(3.1, 9.9, 2.8)) -eq 3.1 -and (Get-UdpMedian -Values @(2, 4, 3, 5)) -eq 3.5 -and (Get-UdpMedian -Values @()) -eq 0) 'Get-UdpMedian ignores a single spike'
$ramInUse = Get-UdpRamInUseGB
$ramTotal = (Get-CimInstance -ClassName Win32_OperatingSystem).TotalVisibleMemorySize / 1MB
Assert-Udp ($ramInUse -gt 0 -and $ramInUse -lt $ramTotal) ("RAM in use is read like Task Manager ({0} GB of {1:N1} GB)" -f $ramInUse, $ramTotal)
Assert-Udp ((Get-UdpSnapshot -RamGB 3.456).RamUsedGB -eq 3.46) 'Snapshot keeps a RAM figure measured beforehand'
$snapshot = Get-UdpSnapshot -RamSamples 2
Assert-Udp ($snapshot.Processes -gt 0 -and $snapshot.RamUsedGB -gt 0 -and $snapshot.DesktopPrograms -gt 0) "Snapshot measures this PC ($($snapshot.Processes) processes, $($snapshot.RamUsedGB) GB, $($snapshot.StartupEntries) startup entries, $($snapshot.StoreApps) Store apps)"
$rows = @(Get-UdpReportRows -Before $snapshot -After $snapshot)
Assert-Udp ($rows.Count -in 7, 8 -and @($rows | Where-Object { $_.Change -ne 'no change' }).Count -eq 0) 'Report rows compare every metric'
$edgeShortcuts = @(Get-UdpEdgeShortcuts)
Assert-Udp (@($edgeShortcuts | Where-Object { $_ -notlike '*.lnk' }).Count -eq 0) "Get-UdpEdgeShortcuts only returns shortcuts ($($edgeShortcuts.Count) found)"
Assert-Udp ((Test-UdpEdgeRedirectLeftover) -is [bool]) "Test-UdpEdgeRedirectLeftover returns true or false ($(Test-UdpEdgeRedirectLeftover))"
Assert-Udp ($null -eq (Get-UdpEdgeInstallerLog -Since (Get-Date).AddDays(1))) 'Get-UdpEdgeInstallerLog ignores logs written before the run'
$edgePlan = @(Get-UdpEdgeRemovalPlan -Context $context -Options @{ Enabled = $true })
Assert-Udp ($edgePlan.Count -ge 1 -and (-not (Test-UdpEdgeInstalled) -or ($edgePlan[0] -like "*$($context.Config.tools.edgeRemoval.revision.Substring(0, 7))*"))) "Edge removal plan names the pinned revision ($($edgePlan[0]))"
Assert-Udp ((Get-UdpSubjectOrganization 'CN="Brave Software, Inc.", O="Brave Software, Inc.", L=San Francisco') -eq 'Brave Software, Inc.') 'Quoted O= is parsed'
Assert-Udp ((Get-UdpSubjectOrganization 'CN=Google LLC, O=Google LLC, L=Mountain View') -eq 'Google LLC') 'Plain O= is parsed'
$browsers = @(Get-UdpInstalledBrowsers)
Assert-Udp (@($browsers | Where-Object { $_ -is [array] }).Count -eq 0) "Get-UdpInstalledBrowsers returns a flat list ($($browsers -join ', '))"

$context.System = @{ Build = 26200; Architecture = 'x64'; Internet = $true; NvidiaGpu = $false; EdgeInstalled = $true; TarSupports7z = $true; InstalledBrowsers = @('Mozilla Firefox') }
$dryBrowser = Invoke-UdpBrowser -Context $context -Options @{ Browser = 'brave'; Extensions = $true; ExtensionIds = @('ddkjiahejlhfcafbddmgiahcphecmpfh'); Taskbar = $true; SetDefault = $true }
Assert-Udp ($dryBrowser.Status -eq 'Success' -and $dryBrowser.Message -eq 'Dry run: nothing installed or changed for Brave.') "A dry run of the browser step does not claim that anything was installed ($($dryBrowser.Message))"
$defaults = Get-UdpWin11DebloatArguments -Context $context -Options @{ Mode = 'Defaults' }
Assert-Udp (($defaults -contains '-RunDefaults') -and ($defaults -contains '-Silent') -and ($defaults -contains '-WhatIf')) 'Win11Debloat defaults: -Silent -RunDefaults (-WhatIf in dry run)'
Assert-Udp (($defaults -join ' ') -match '-Language en-US') 'Win11Debloat defaults: in English (-Language en-US)'
$lite = Get-UdpWin11DebloatArguments -Context $context -Options @{ Mode = 'Defaults'; RemoveDefaultApps = $false }
Assert-Udp (($lite -contains '-RunDefaultsLite') -and ($lite -notcontains '-RunDefaults')) 'Win11Debloat defaults without the apps: -RunDefaultsLite'
$picked = @(Get-UdpWin11DebloatArguments -Context $context -Options @{ Mode = 'Defaults'; RemoveDefaultApps = $true } -AppIds 'A.One', 'B.Two')
Assert-Udp (($picked -join ' ') -eq '-Silent -RunDefaultsLite -RemoveApps -Apps A.One,B.Two -Language en-US -WhatIf') 'Win11Debloat defaults with the apps you ticked: -RunDefaultsLite -RemoveApps -Apps <ids>'
$context.System.Winget = $true
$own = @(Get-UdpWin11DebloatArguments -Context $context -Options @{ Mode = 'Window'; RemoveDefaultApps = $true })
Assert-Udp (($own -join ' ') -eq '-Language en-US -WhatIf') "Win11Debloat's own window: only control parameters (-Language, and -WhatIf in a dry run), so it opens its window and keeps its warnings"
$context.System.Winget = $false
$own = @(Get-UdpWin11DebloatArguments -Context $context -Options @{ Mode = 'Window' })
Assert-Udp (($own -join ' ') -eq '-Silent -Language en-US -WhatIf') "Win11Debloat's own window without winget on the PC: -Silent too, or it waits for a key press nobody sees"
$fakeScript = Join-Path $workDir 'FakeWin11Debloat.ps1'
[System.IO.File]::WriteAllText($fakeScript, "param([switch]`$Silent, [string]`$Language, [string]`$LogPath)`r`n")
$selected = @(Select-UdpKnownWin11DebloatArguments -ScriptPath $fakeScript -Arguments @('-Silent', '-Removed', '-Language', 'en-US', '-OldOption', 'x', '-LogPath', 'C:\logs', '-WhatIf'))
Assert-Udp (($selected -join ' ') -eq '-Silent -Language en-US -LogPath C:\logs -WhatIf') 'Win11Debloat options it does not know are dropped together with their value'
$ownPlan = @(Get-UdpWin11DebloatPlan -Context $context -Options @{ Mode = 'Window' }) -join ' '
Assert-Udp ($ownPlan -match 'own window' -and $ownPlan -notmatch '-RunDefaults') "Win11Debloat's own window: the plan says you choose there"
$briefing = Get-UdpWin11DebloatBriefing
Assert-Udp ($briefing -match 'Apply Changes' -and $briefing -match 'restore point' -and $briefing -match 'Edge') 'Win11Debloat guide covers Apply Changes, the restore point and Edge'

# Every tool opens in English, like UDP and its guides.
Assert-Udp ((@(Get-UdpShutUp10GuiArguments -Context $context) -join ' ') -eq '/lang:en') 'ShutUp10++ opens in English (/lang:en)'
Assert-Udp ((@(Get-UdpShutUp10Plan -Context $context -Options @{ Mode = 'Gui' }) -join ' ') -match 'in English') 'ShutUp10++ plan says it opens in English'
$bcuDir = Join-Path $workDir 'bcu'
New-Item -ItemType Directory -Path (Join-Path $bcuDir 'win-x64') -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $bcuDir 'BCUninstaller.exe'), '')
Assert-Udp ((Get-UdpBcuSettingsPath -ExePath (Join-Path $bcuDir 'win-x64\BCUninstaller.exe')) -eq (Join-Path $bcuDir 'BCUninstaller.settings')) 'BCU settings file sits next to its launcher, as BCU does'
Assert-Udp ((Get-UdpBcuSettingsPath -ExePath (Join-Path $workDir 'flat\BCUninstaller.exe')) -eq (Join-Path $workDir 'flat\BCUninstaller.settings')) 'BCU settings file sits next to BCUninstaller.exe without a launcher'
$bcuSettings = Join-Path $bcuDir 'BCUninstaller.settings'
$bcuPrevious = Set-UdpBcuLanguage -SettingsPath $bcuSettings -Value 'en-US'
$bcuXml = [xml][System.IO.File]::ReadAllText($bcuSettings)
Assert-Udp ($bcuPrevious -eq '' -and $bcuXml.Settings.Language -eq 'en-US' -and $null -ne $bcuXml.SelectSingleNode('/Settings/MiscVersion')) 'BCU: a new settings file has Language en-US and the MiscVersion element BCU requires'
[System.IO.File]::WriteAllText($bcuSettings, '<?xml version="1.0" encoding="utf-8"?><Settings><MiscVersion>6.3.0.0</MiscVersion><Language>fr-FR</Language><MiscUserId>42</MiscUserId></Settings>')
$bcuPrevious = Set-UdpBcuLanguage -SettingsPath $bcuSettings -Value 'en-US'
$bcuXml = [xml][System.IO.File]::ReadAllText($bcuSettings)
Assert-Udp ($bcuPrevious -eq 'fr-FR' -and $bcuXml.Settings.Language -eq 'en-US' -and $bcuXml.Settings.MiscUserId -eq '42' -and $bcuXml.Settings.MiscVersion -eq '6.3.0.0') 'BCU: an existing settings file keeps its other settings'
[System.IO.File]::WriteAllText($bcuSettings, 'not xml')
[void](Set-UdpBcuLanguage -SettingsPath $bcuSettings -Value 'en-US')
Assert-Udp (([xml][System.IO.File]::ReadAllText($bcuSettings)).Settings.Language -eq 'en-US') 'BCU: an unreadable settings file is replaced'
foreach ($id in 'chrome', 'brave') {
    $languagePolicy = $context.Config.tools.browser.browsers.$id.languagePolicy
    Assert-Udp ($languagePolicy.key -like 'HKLM:\SOFTWARE\Policies\*\Recommended' -and $languagePolicy.valueName -eq 'ApplicationLocaleValue' -and $languagePolicy.value -eq 'en-US') "browser $($id): English as the recommended language"
}
$firefoxDirect = $context.Config.tools.browser.browsers.firefox
Assert-Udp ($null -eq $firefoxDirect.languagePolicy -and $firefoxDirect.direct.url -like '*lang=en-US*') 'Firefox: the English build, no language policy needed'
Assert-Udp ((@(Get-UdpBrowserPlan -Context $context -Options @{ Browser = 'chrome' }) -join ' ') -match 'Language: English') 'Chrome plan says it opens in English'
$missingKeys = @(Get-UdpMissingRegistryKeys -Key 'HKCU:\Software\UDP-selftest-missing\A\B')
Assert-Udp ($missingKeys.Count -eq 3 -and $missingKeys[0] -eq 'HKCU:\Software\UDP-selftest-missing\A\B' -and $missingKeys[2] -eq 'HKCU:\Software\UDP-selftest-missing') 'Registry keys UDP would create are listed deepest first'

# Timings in the log: how long UDP and each tool took to open.
$durations = @(2.44, 37.4, 971, 59.6) | ForEach-Object { Format-UdpDuration ([TimeSpan]::FromSeconds($_)) }
Assert-Udp (($durations -join ' | ') -eq '2.4 s | 37 s | 16 min 11 s | 1 min 00 s') "Durations in the log read like '2.4 s', '37 s', '16 min 11 s' ($($durations -join ' | '))"
$t0 = Get-Date '2026-12-05T10:00:00'
$timing = @{ ProcessStart = $t0; ScriptStart = $t0.AddSeconds(0.9); Loaded = $t0.AddSeconds(2.1); Checked = $t0.AddSeconds(4.1); Shown = $t0.AddSeconds(4.5) }
$timingText = Get-UdpStartupTimingText -Timing $timing
Assert-Udp ($timingText -eq "UDP's window appeared 4.5 s after start: PowerShell start 0.9 s, loading UDP 1.2 s, checking this PC 2.0 s, opening the window 0.4 s") "Start-up timing line splits the time UDP took to show its window ($timingText)"
$timing.ProcessStart = $null
Assert-Udp ((Get-UdpStartupTimingText -Timing $timing) -like "UDP's window appeared 3.6 s after start: loading UDP 1.2 s,*") 'Start-up timing line without PowerShell''s own start'
$timing.Splash = $t0.AddSeconds(1.3)
Assert-Udp ((Get-UdpStartupTimingText -Timing $timing) -like "UDP's window appeared 3.6 s after start (the 'UDP is starting' window after 0.4 s):*") 'Start-up timing line says when the starting window appeared'

# Faster checks and readings.
$wmiCpu = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
$wmiArchitecture = if ($wmiCpu.Architecture -eq 12) { 'arm64' } elseif ([Environment]::Is64BitOperatingSystem) { 'x64' } else { 'x86' }
Assert-Udp ((Get-UdpArchitecture) -eq $wmiArchitecture) "Processor type from the registry matches WMI ($(Get-UdpArchitecture))"
$lastUpdate = Get-UdpLastWindowsUpdate
Assert-Udp ($lastUpdate -le (Get-Date) -and ($lastUpdate -eq [datetime]::MinValue -or $lastUpdate.Year -ge 2015) -and (Get-UdpWindowsUpdateState) -in 'busy', 'waiting', '') "Windows says when it last updated itself ($($lastUpdate.ToString('yyyy-MM-dd')))"
$cpuState = @{}
$firstLoad = Get-UdpCpuLoad -State $cpuState
Start-Sleep -Milliseconds 1200
$secondLoad = Get-UdpCpuLoad -State $cpuState
Assert-Udp ($null -eq $firstLoad -and $secondLoad -is [int] -and $secondLoad -ge 0 -and $secondLoad -le 100) "Processor load comes from two raw counter readings ($secondLoad%)"
. (Join-Path $root 'src\UI\Splash.ps1')
. (Join-Path $root 'src\UI\ReportWindow.ps1')
$script:UdpReport = @{ Context = @{ Root = $root }; Sampler = $null; SeenCount = 0 }
Start-UdpReportSampler
$sampler = $script:UdpReport.Sampler
$deadline = (Get-Date).AddSeconds(30)
while ($sampler.Shared.Count -lt 1 -and -not $sampler.Shared.Error -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
Assert-Udp ($sampler.Shared.Count -ge 1 -and $sampler.Shared.Ram -gt 0 -and $sampler.Shared.UptimeMinutes -gt 0) "The report reads RAM and uptime on a background thread ($($sampler.Shared.Ram) GB, up $([int]$sampler.Shared.UptimeMinutes) min$(if ($sampler.Shared.Error) { "; error: $($sampler.Shared.Error)" }))"
Stop-UdpReportSampler
Start-Sleep -Milliseconds 300
Assert-Udp ($null -eq $script:UdpReport.Sampler -and $sampler.Shared.Stop) 'The report''s background readings stop'
$script:UdpReport = $null

# Tools prepared ahead of time: folder fingerprints and how a step uses a prepared copy.
$prepDir = Join-Path $workDir 'prepared\tool'
New-Item -ItemType Directory -Path (Join-Path $prepDir 'sub') -Force | Out-Null
[System.IO.File]::WriteAllText((Join-Path $prepDir 'tool.exe'), 'program')
[System.IO.File]::WriteAllText((Join-Path $prepDir 'sub\data.bin'), 'data')
$prepManifest = Get-UdpFolderManifest -Folder $prepDir
Assert-Udp ($prepManifest.Count -eq 2 -and $prepManifest.ContainsKey('sub\data.bin') -and (Test-UdpFolderManifest -Folder $prepDir -Manifest $prepManifest)) 'Folder fingerprint covers every file and matches an unchanged folder'
[System.IO.File]::WriteAllText((Join-Path $prepDir 'version.dll'), 'planted')
$plantedSeen = -not (Test-UdpFolderManifest -Folder $prepDir -Manifest $prepManifest)
Remove-Item -LiteralPath (Join-Path $prepDir 'version.dll')
[System.IO.File]::WriteAllText((Join-Path $prepDir 'tool.exe'), 'changed')
$changeSeen = -not (Test-UdpFolderManifest -Folder $prepDir -Manifest $prepManifest)
Assert-Udp ($plantedSeen -and $changeSeen) 'Folder fingerprint catches an added DLL and a changed file'
[System.IO.File]::WriteAllText((Join-Path $prepDir 'tool.exe'), 'program')

$prepSelection = @{ shutup10 = @{ Enabled = $true; Mode = 'Gui' }; bcu = @{ Enabled = $true; Mode = 'RunOnce' }; autoruns = @{ Enabled = $true } }
$prepPlan = @(@{ Id = 'win11debloat' }, @{ Id = 'shutup10' }, @{ Id = 'bcu' }, @{ Id = 'browser' }, @{ Id = 'autoruns' })
$prepItems = @(Get-UdpPreparationItems -Context $context -Selection $prepSelection -Plan $prepPlan)
Assert-Udp ((($prepItems | ForEach-Object { $_.Id }) -join ',') -eq 'shutup10,bcu,autoruns') 'Prepared ahead: ShutUp10++, BCU and Autoruns, in run order'
$prepSelection.bcu.Mode = 'Install'
Assert-Udp ((@(Get-UdpPreparationItems -Context $context -Selection $prepSelection -Plan $prepPlan) | ForEach-Object { $_.Id }) -notcontains 'bcu') 'BCU kept installed (winget) is not prepared ahead'
Assert-Udp (@(Get-UdpPreparationItems -Context $context -Selection $prepSelection -Plan @(@{ Id = 'browser' }, @{ Id = 'nvcleanstall' })).Count -eq 0) 'Nothing that installs with winget is prepared ahead'

function New-UdpTestPreparation([string]$Status, [bool]$Security = $false) {
    $entry = [hashtable]::Synchronized(@{ Name = 'Test tool'; Status = $Status; Path = (Join-Path $prepDir 'tool.exe'); Folder = $prepDir; Manifest = $prepManifest; Error = 'test failure'; Security = $Security })
    return @{ Sync = @{ Aborted = $false }; Preparation = [hashtable]::Synchronized(@{ Lock = (New-Object object); Stop = $false; Runner = $null; Items = [hashtable]::Synchronized(@{ test = $entry }) }) }
}
Assert-Udp ((Get-UdpPreparedTool -Context (New-UdpTestPreparation 'Ready') -Id 'test') -eq (Join-Path $prepDir 'tool.exe')) 'A step uses a prepared tool whose files are unchanged'
$pendingContext = New-UdpTestPreparation 'Pending'
Assert-Udp ($null -eq (Get-UdpPreparedTool -Context $pendingContext -Id 'test') -and $pendingContext.Preparation.Items.test.Status -eq 'Taken') 'A tool not started in the background yet is fetched by its step'
Assert-Udp ($null -eq (Get-UdpPreparedTool -Context (New-UdpTestPreparation 'Failed') -Id 'test')) 'A step fetches its tool itself when preparing it failed'
Assert-Udp ($null -eq (Get-UdpPreparedTool -Context (New-UdpTestPreparation 'Failed' $true) -Id 'test')) 'A failed safety check while preparing: the step gets and checks a fresh copy'
[System.IO.File]::WriteAllText((Join-Path $prepDir 'tool.exe'), 'tampered')
Assert-Udp ($null -eq (Get-UdpPreparedTool -Context (New-UdpTestPreparation 'Ready') -Id 'test')) 'A prepared tool changed after its check is never used'
Assert-Udp ($null -eq (Get-UdpPreparedTool -Context @{ Sync = @{} } -Id 'shutup10')) 'Without background preparation, steps fetch their tools as before'

# ------------------------------------------------------------------ seeing a tool's window
# UI Automation needs a desktop session, so this is skipped in CI. A small "UDP self-test" window
# opens minimized and then normally. It waits for the test to say when: one look can take more than a
# second on a busy PC.
Write-Host 'Tool windows'
if ($env:CI -ne 'true' -and [Environment]::UserInteractive) {
    $signal = Join-Path $workDir 'window-signal.txt'
    $command = Join-Path $workDir 'window-command.txt'
    Remove-Item -LiteralPath $signal, $command -Force -ErrorAction SilentlyContinue
    $childScript = @'
Add-Type -AssemblyName PresentationFramework
$w = New-Object System.Windows.Window
$w.Title = 'UDP self-test'; $w.Width = 320; $w.Height = 160; $w.WindowState = 'Minimized'
$w.Add_Loaded({ [IO.File]::WriteAllText('SIGNAL', 'minimized') })
$watch = [Diagnostics.Stopwatch]::StartNew()
$t = New-Object System.Windows.Threading.DispatcherTimer
$t.Interval = [TimeSpan]::FromMilliseconds(100)
$t.Add_Tick({
        $command = ''
        try { $command = [IO.File]::ReadAllText('COMMAND') } catch { }
        if ($command -eq 'show' -and $w.WindowState -ne 'Normal') { $w.WindowState = 'Normal' }
        if ($command -eq 'close' -or $watch.Elapsed.TotalSeconds -gt 90) { $w.Close() }
    })
$t.Start()
[void]$w.ShowDialog()
'@.Replace('SIGNAL', $signal.Replace("'", "''")).Replace('COMMAND', $command.Replace("'", "''"))
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($childScript))
    $child = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList "-NoProfile -WindowStyle Hidden -EncodedCommand $encoded" -PassThru
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Test-Path -LiteralPath $signal) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
    Start-Sleep -Milliseconds 300
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    $childCondition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $child.Id)
    $childWindows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $childCondition).Count
    Assert-Udp ($childWindows -ge 1 -and (Test-UdpWindowShown -ProcessId $child.Id) -eq $false) 'A minimized tool window does not count as opened'
    [System.IO.File]::WriteAllText($command, 'show')
    $seen = $false
    $deadline = (Get-Date).AddSeconds(30)
    while (-not $seen -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200; $seen = ((Test-UdpWindowShown -ProcessId $child.Id) -eq $true) }
    Assert-Udp $seen 'A tool window on screen is seen as opened'
    [System.IO.File]::WriteAllText($command, 'close')
    if (-not $child.WaitForExit(15000)) { $child.Kill() }

    # The "UDP is starting" window (needs an STA thread, like UDP).
    if ([System.Threading.Thread]::CurrentThread.ApartmentState -eq 'STA') {
        $splashContext = @{ Splash = (Show-UdpSplash -Root $root -Text 'Self-test: starting...') }
        Set-UdpSplashText -Splash $splashContext.Splash -Text 'Self-test: checking...'
        $splashShown = $splashContext.Splash.IsVisible -and $splashContext.Splash.Tag.Text -eq 'Self-test: checking...'
        Close-UdpSplash -Context $splashContext
        Assert-Udp ($splashShown -and $null -eq $splashContext.Splash) 'The "UDP is starting" window shows, updates its text and closes'
    }
}
else {
    Write-Host '  skip  window checks need a desktop session (not run in CI)' -ForegroundColor Yellow
}

# ------------------------------------------------------------------ XAML
Write-Host 'XAML'
if ($PSVersionTable.PSEdition -eq 'Desktop' -and [System.Threading.Thread]::CurrentThread.ApartmentState -eq 'STA') {
    . (Join-Path $root 'src\UI\Wizard.ps1')
    Initialize-UdpApplication -Root $root
    foreach ($file in @(Get-ChildItem (Join-Path $root 'ui') -Recurse -Filter '*.xaml' | Where-Object { $_.Name -ne 'Styles.xaml' })) {
        try { $null = Import-UdpXaml -Path $file.FullName; Assert-Udp $true "$($file.Name) loads" }
        catch { Assert-Udp $false "$($file.Name) loads: $($_.Exception.InnerException.Message) $($_.Exception.Message)" }
    }
}
else {
    Write-Host '  skip  XAML checks need Windows PowerShell 5.1 started with -STA' -ForegroundColor Yellow
}

# ------------------------------------------------------------------ online checks
if ($Online) {
    Write-Host 'Online'
    Initialize-UdpNetwork
    $edge = $context.Config.tools.edgeRemoval
    $file = Join-Path $workDir $edge.name
    Invoke-UdpDownload -Uri $edge.url -OutFile $file | Out-Null
    Assert-Udp (Test-UdpFileHash -Path $file -ExpectedSha256 $edge.sha256) "$($edge.name) matches the pinned SHA256"
    $edgeBytes = [System.IO.File]::ReadAllBytes($file)
    Assert-Udp (@($edgeBytes | Where-Object { $_ -gt 127 }).Count -eq 0) "$($edge.name) is plain ASCII (read correctly by Windows PowerShell 5.1)"
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
    Assert-Udp ($errors.Count -eq 0) "$($edge.name) is valid PowerShell"
    $edgeText = [System.IO.File]::ReadAllText($file)
    Assert-Udp ($edgeText.Contains('Uninstall\Microsoft Edge') -and $edgeText.Contains('--force-uninstall')) "$($edge.name) runs the uninstall command of Edge's own Settings > Apps entry"
    Assert-Udp ($edgeText -notmatch 'WebView') "$($edge.name) does not mention WebView2 (it only uninstalls the Edge browser)"
    Assert-Udp ($edgeText -notmatch 'Read-Host|ReadKey|Pause') "$($edge.name) never waits for a key press"

    # The latest Win11Debloat, downloaded and checked the way the step does it.
    $tool = $context.Config.tools.win11debloat
    $release = Get-UdpWin11DebloatRelease -Context $context
    $script = Get-Item -LiteralPath $release.Script
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$errors)
    $known = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
    foreach ($argument in @($tool.baseArguments) + '-RunDefaults', '-RunDefaultsLite', '-RemoveApps', '-Apps', '-LogPath', $tool.language.argument) {
        Assert-Udp ($known -contains $argument.TrimStart('-')) "Win11Debloat $($release.Tag) knows $argument"
    }
    # Win11Debloat opens its own window only when every option it gets is a "control" parameter.
    $scriptText = [System.IO.File]::ReadAllText($script.FullName)
    $controlLine = [regex]::Match($scriptText, '\$script:ControlParams\s*=\s*([^\r\n]+)').Groups[1].Value
    $controlParams = @([regex]::Matches($controlLine, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
    Assert-Udp (@('Silent', 'Language', 'LogPath', 'WhatIf' | Where-Object { $controlParams -notcontains $_ }).Count -eq 0) "Win11Debloat $($release.Tag) still opens its own window with -Silent, -Language, -LogPath and -WhatIf"
    Assert-Udp ($scriptText -match 'Show-MainWindow') "Win11Debloat $($release.Tag) still has its own window"
    Assert-Udp (Test-Path -LiteralPath (Join-Path $script.DirectoryName "Config\Languages\$($tool.language.value)")) "Win11Debloat $($release.Tag) has its $($tool.language.value) language files"

    $recommended = @(Get-UdpWin11DebloatCatalog -Context $context -Release $release | Where-Object { $_.Recommended })
    Assert-Udp ($recommended.Count -ge 20 -and @($recommended | Where-Object { -not $_.Description }).Count -eq 0) "Win11Debloat $($release.Tag): UDP reads its $($recommended.Count) recommended apps and their names"
    # The question about the apps says that Copilot is not in the list and goes with the settings.
    Assert-Udp ((@($recommended | Where-Object { $_.Winget } | ForEach-Object { $_.Name }) -join ',') -eq 'Microsoft Copilot') "Win11Debloat $($release.Tag): of these, only Copilot is removed with winget"
    $chrome = [System.IO.File]::ReadAllText((Join-Path $release.Root 'Config\Languages\en-US\Chrome.json')) | ConvertFrom-Json
    $copilot = @($recommended | Where-Object { $_.Winget })[0]
    $outcome = & {
        function Get-UdpStoreAppNames { return @() }
        Get-UdpWin11DebloatOutcome -Context $context -Catalog $recommended -Lines @("Removing $($copilot.Ids[-1])", ($chrome.WingetAllUsersUninstallDeferred -f $copilot.Ids[-1])) -AppIds @()
    }
    Assert-Udp (($outcome.Later -join ',') -eq 'Microsoft Copilot' -and $outcome.Left.Count -eq 0) "Win11Debloat $($release.Tag): UDP notices an app that goes at the next sign-in"
    $presets = ([System.IO.File]::ReadAllText((Join-Path $release.Root 'Config\DefaultSettings.json')) | ConvertFrom-Json).Settings
    Assert-Udp (@($presets | Where-Object { $_.Value -and $_.Name -in 'DisableCopilot', 'DisableWidgets' }).Count -eq 2) "Win11Debloat $($release.Tag): Copilot and the widgets go with its recommended settings"

    # The BCU version UDP falls back to is still published, unchanged.
    $bcuRelease = $context.Config.tools.bcu.githubRelease
    $published = Invoke-RestMethod -Uri "https://api.github.com/repos/$($bcuRelease.repo)/releases/tags/$($bcuRelease.knownGood.tag)" -Headers @{ 'User-Agent' = 'UDP' } -UseBasicParsing
    $asset = Get-UdpGitHubAsset -Release $published -Name $bcuRelease.knownGood.asset
    Assert-Udp ((Get-UdpGitHubAssetSha256 -Asset $asset) -eq $bcuRelease.knownGood.sha256 -and $asset.name -like $bcuRelease.assetPattern) "BCU $($bcuRelease.knownGood.tag) is published with the SHA256 in tools.json"

    # BCU's settings file, as Set-UdpBcuLanguage writes it.
    $bcuSource = "https://raw.githubusercontent.com/$($context.Config.tools.bcu.githubRelease.repo)/master/source/BulkCrapUninstaller"
    $bcuSettingsFile = Join-Path $workDir 'Settings.settings'
    $bcuProgramFile = Join-Path $workDir 'Program.cs'
    Invoke-UdpDownload -Uri "$bcuSource/Properties/Settings.settings" -OutFile $bcuSettingsFile | Out-Null
    Invoke-UdpDownload -Uri "$bcuSource/Program.cs" -OutFile $bcuProgramFile | Out-Null
    $bcuSettingsText = [System.IO.File]::ReadAllText($bcuSettingsFile)
    $bcuProgramText = [System.IO.File]::ReadAllText($bcuProgramFile)
    Assert-Udp ($bcuSettingsText -match '<Setting Name="Language"[^>]*Roaming="true"') 'BCU still keeps Language at the top level of its settings file'
    Assert-Udp ($bcuProgramText.Contains('Element("MiscVersion")') -and $bcuProgramText.Contains('exeName + ".settings"') -and $bcuProgramText.Contains('StartsWith("win-")')) 'BCU still reads BCUninstaller.settings next to its launcher and requires MiscVersion'

    # Chrome and Brave: the language policy can still be set as recommended.
    $localeFile = Join-Path $workDir 'ApplicationLocaleValue.yaml'
    Invoke-UdpDownload -Uri 'https://raw.githubusercontent.com/chromium/chromium/main/components/policy/resources/templates/policy_definitions/Miscellaneous/ApplicationLocaleValue.yaml' -OutFile $localeFile | Out-Null
    $localeText = [System.IO.File]::ReadAllText($localeFile)
    Assert-Udp ($localeText -match 'can_be_recommended:\s*true' -and $localeText -match 'chrome\.win') 'Chromium policy ApplicationLocaleValue can still be set as recommended on Windows'
}

# ------------------------------------------------------------------ online checks: apps that can be put back
if ($Online) {
    Write-Host 'Online: apps that can be put back'
    # The last part of a package family name stands for the publisher. Microsoft's is always the same.
    $publishers = @{ 'Clipchamp.Clipchamp' = 'yxz26nhyzhsrt'; 'MicrosoftWindows.Client.WebExperience' = 'cw5n1h2txyewy' }
    # All questions at once: one after another they take ten times as long.
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(40)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('UDP')
    $questions = @(foreach ($app in $context.Config.apps.apps) {
            $package = ''
            if ($app.office) { continue }
            if ($app.store -like '9*') {
                $package = $app.packages[0]
                $publisher = '8wekyb3d8bbwe'
                if ($publishers[$package]) { $publisher = $publishers[$package] }
                $address = $context.Config.apps.storeCatalog.url -f "${package}_$publisher"
            }
            # Programs in the Store have no package name, so only their own page can be asked for.
            elseif ($app.store) { $address = "https://storeedgefd.dsx.mp.microsoft.com/v9.0/packageManifests/$($app.store)?market=US" }
            else { $address = "https://github.com/microsoft/winget-pkgs/tree/master/manifests/m/$($app.winget -replace '\.', '/')" }
            [pscustomobject]@{ App = $app; Package = $package; Answer = $client.GetAsync($address) }
        })
    # What winget may install is a list of its own: an app can be in the Store and still not be on it.
    $offers = @(foreach ($app in $context.Config.apps.apps) {
            $ids = @(@($app.store) + @($app.parts.PSObject.Properties | ForEach-Object { $_.Value }) | Where-Object { $_ })
            foreach ($id in $ids) { [pscustomobject]@{ App = $app; Id = $id; Answer = $client.GetAsync("https://storeedgefd.dsx.mp.microsoft.com/v9.0/packageManifests/${id}?market=US") } }
        })
    foreach ($offer in $offers) {
        try { $text = $offer.Answer.GetAwaiter().GetResult().Content.ReadAsStringAsync().Result } catch { $text = '' }
        $offered = $text -like '*"PackageIdentifier"*'
        Assert-Udp ($offered -eq (-not $offer.App.storeOnly)) "$($offer.App.name): what apps.json says about winget and $($offer.Id) is right (winget offers it: $offered)"
    }
    # The longer lists. Single apps come and go in the Store, so only a list that is out of date fails.
    foreach ($list in @(@('moreApps', $true, 6), @('withdrawn', $false, 3))) {
        $asked = @(foreach ($app in $context.Config.apps.($list[0])) { [pscustomobject]@{ App = $app; Answer = $client.GetAsync("https://storeedgefd.dsx.mp.microsoft.com/v9.0/packageManifests/$($app.store)?market=US") } })
        $wrong = @(foreach ($offer in $asked) {
                try { $text = $offer.Answer.GetAwaiter().GetResult().Content.ReadAsStringAsync().Result } catch { $text = '' }
                if (($text -like '*"PackageIdentifier"*') -ne ($list[1] -and -not $offer.App.storeOnly)) { $offer.App.name }
            })
        Assert-Udp ($asked.Count -ge 20 -and $wrong.Count -le $list[2]) "apps.json, $($list[0]): $($asked.Count) apps, changed in the Store since: $(if ($wrong) { $wrong -join ', ' } else { 'none' })"
    }
    foreach ($question in $questions) {
        $app = $question.App
        try { $answer = $question.Answer.GetAwaiter().GetResult(); $status = [int]$answer.StatusCode } catch { $status = $_.Exception.GetBaseException().Message }
        if ($question.Package -and $status -eq 200) {
            $id = @(($answer.Content.ReadAsStringAsync().Result | ConvertFrom-Json).Products | ForEach-Object { $_.ProductId })[0]
            Assert-Udp ($id -eq $app.store) "$($app.name): the Store has $($question.Package) as $id"
        }
        else { Assert-Udp ($status -eq 200) "$($app.name): $($app.store)$($app.winget) exists ($status)" }
    }
    $client.Dispose()
    Assert-Udp ((Find-UdpStoreId -Context $context -Family 'Microsoft.WindowsCalculator_8wekyb3d8bbwe') -eq '9WZDNCRFHVN5') 'UDP finds the Store ID of an app from its package family name'
    Assert-Udp ($null -eq (Find-UdpStoreId -Context $context -Family 'Udp.NoSuchApp_8wekyb3d8bbwe')) 'An app the Store does not have gives no ID'

    $setup = $context.Config.apps.officeSetup
    $setupFile = Join-Path $workDir $setup.fileName
    Get-UdpCheckedFile -Uri $setup.url -OutFile $setupFile -Label $setup.name -Signer $setup.integrity.expectedSigner | Out-Null
    Assert-Udp ((Get-Item -LiteralPath $setupFile).Length -gt 1MB) "$($setup.name) is signed by $($setup.integrity.expectedSigner)"
    $products = (Invoke-WebRequest -Uri 'https://learn.microsoft.com/en-us/troubleshoot/microsoft-365-apps/office-suite-issues/product-ids-supported-office-deployment-click-to-run' -UseBasicParsing -TimeoutSec 30 -UserAgent 'UDP').Content
    $office = @($context.Config.apps.apps | Where-Object { $_.office } | ForEach-Object { $_.office }) + 'OneNoteFreeRetail'
    Assert-Udp (@($office | Where-Object { -not $products.Contains($_) }).Count -eq 0) "Microsoft lists $($office -join ' and ') for its Office setup"
}

# ------------------------------------------------------------------ dry run of every step
if ($DryRunSteps) {
    Write-Host 'Dry run of all steps (no window)'
    $context.Remove('Quiet')
    $context.System = Get-UdpSystemInfo
    $context.LogDir = Join-Path $workDir 'logs'
    New-Item -ItemType Directory -Path $context.LogDir -Force | Out-Null
    $context.LogFile = Join-Path $context.LogDir 'dryrun.log'
    $context.Sync = New-UdpSync
    $context.Sync.AutoAnswer = $true
    $context.AppLock = New-Object object
    $context.OwnTools = New-Object System.Collections.ArrayList
    $selection = @{
        win11debloat = @{ Enabled = $true; Mode = 'Defaults' }
        shutup10     = @{ Enabled = $true; Mode = 'Gui' }
        bcu          = @{ Enabled = $true; Mode = 'RunOnce' }
        browser      = @{ Enabled = $true; Browser = 'firefox'; Extensions = $true; ExtensionIds = @('uBlock0@raymondhill.net', 'jid1-MnnxcxisBPnSXQ@jetpack'); Taskbar = $true; SetDefault = $true }
        edge         = @{ Enabled = $true }
        nvcleanstall = @{ Enabled = $true }
        autoruns     = @{ Enabled = $true }
        Report       = $true
    }
    Invoke-UdpRun -Context $context -Selection $selection
    $item = $null
    while ($context.Sync.LogQueue.TryDequeue([ref]$item)) { Write-Host "    $($item.Text)" -ForegroundColor DarkGray }
    foreach ($result in $context.Sync.Results) {
        Assert-Udp ($result.Status -ne 'Failed') "dry run: $($result.Name) -> $($result.Status). $($result.Message)"
    }
}

Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($failures.Count -gt 0) {
    Write-Host "$($failures.Count) check(s) failed." -ForegroundColor Red
    exit 1
}
Write-Host 'All checks passed.' -ForegroundColor Green
exit 0
