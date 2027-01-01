# The pages of the wizard: what they show about this PC, and what you choose on them.

# ---------------------------------------------------------------- first page

# What UDP found out about this PC, and what is missing on it.
function Update-UdpWelcomeStatus {
    $system = $script:Wizard.Context.System
    (Get-UdpPageControl 'welcome' 'SystemInfo').Text = Format-UdpSystemInfo -System $system

    $warnings = @()
    if (-not $system.IsSupportedOS) { $warnings += 'UDP cannot run on this version of Windows. It needs Windows 11, or Windows 10 version 1809 or later (not Windows Server).' }
    if ($system.OtherAccount) { $warnings += "UDP works on the account of $($system.OtherAccount.Own), not on the one that is signed in ($($system.OtherAccount.Desktop))." }
    if (-not $system.Internet) { $warnings += 'No internet connection: the tools cannot be downloaded, so their steps are unavailable. UDP keeps checking and turns them on by itself as soon as this PC is online.' }
    if ($system.WingetTooOld) { $warnings += "winget on this PC is too old ($($system.WingetVersion)). Update ""App Installer"" with the button below. UDP notices it by itself; until then it uses official direct downloads where it can." }
    elseif (-not $system.Winget) { $warnings += 'winget was not found. Get "App Installer" with the button below. UDP notices it by itself; until then it uses official direct downloads where it can.' }
    if ($script:Wizard.Context.Sync.WindowsUpdate) { $warnings += 'Windows has not finished its updates. Better let it finish before you run UDP: look at Settings > Windows Update, then choose Start > Power > "Update and restart". An update that comes after UDP makes it harder to put this PC back.' }
    (Get-UdpPageControl 'welcome' 'PreflightWarningsText').Text = ($warnings -join "`r`n`r`n")
    $box = Get-UdpPageControl 'welcome' 'PreflightWarnings'
    if ($warnings.Count -gt 0) { $box.Visibility = 'Visible' } else { $box.Visibility = 'Collapsed' }
    $button = Get-UdpPageControl 'welcome' 'GetWingetButton'
    if ($system.Winget) { $button.Visibility = 'Collapsed' } else { $button.Visibility = 'Visible' }
}

function Initialize-UdpWelcomePage {
    $ctx = $script:Wizard.Context

    Update-UdpWelcomeStatus
    (Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked = [bool]$ctx.DryRun
    (Get-UdpPageControl 'welcome' 'DataFolderText').Text = "UDP keeps a few small files in $(Get-UdpDataFolder). Please do not delete them: UDP needs them to undo the browser policies it set, to continue a run that was cut off, to show your before/after report and to know which apps were uninstalled."
    (Get-UdpPageControl 'welcome' 'StartCommandText').Text = [string]$ctx.Config.project.startCommand
    Update-UdpReportCard
    Update-UdpPutBackCard

    (Get-UdpPageControl 'welcome' 'GetWingetButton').Add_Click({
            Invoke-UdpClick -Problem 'Windows could not open the Microsoft Store.' -Action { Open-UdpPage -Address ($script:Wizard.Context.Config.apps.storePages.product -f '9NBLGGH4NNS1') }
        })
    (Get-UdpPageControl 'welcome' 'OpenReportButton').Add_Click({ Open-UdpLastReport })
    (Get-UdpPageControl 'welcome' 'PutBackButton').Add_Click({
            $context = $script:Wizard.Context
            $context.DryRun = [bool](Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked
            Show-UdpPutBackWindow -Context $context -Owner $script:Wizard.Window
            try { Update-UdpPutBackCard -Items @(Get-UdpPutBackItems -Context $context) }
            catch { Write-UdpLog "Could not read the list of uninstalled apps: $($_.Exception.Message)" -Level Warning }
        })
    (Get-UdpPageControl 'welcome' 'OpenLogsButton').Add_Click({ Open-UdpLogFolder })
    (Get-UdpPageControl 'welcome' 'RestoreButton').Add_Click({
            $context = $script:Wizard.Context
            $context.DryRun = [bool](Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked
            Show-UdpRestoreWindow -Context $context -Owner $script:Wizard.Window
        })
    $agree = Get-UdpPageControl 'welcome' 'AgreeCheck'
    $agree.Add_Checked({ Update-UdpAgreeHint })
    $agree.Add_Unchecked({ Update-UdpAgreeHint })
    (Get-UdpPageControl 'welcome' 'RevertPoliciesButton').Add_Click({ Invoke-UdpRevertClick })
}

# "Next" on the first page without the tick at its end: the page goes there and says what is missing. A
# button that is only grey does not say why.
function Update-UdpAgreeHint {
    param([switch]$Show)
    $hint = Get-UdpPageControl 'welcome' 'AgreeHint'
    $hint.Visibility = 'Collapsed'
    if (-not $Show -or (Get-UdpPageControl 'welcome' 'AgreeCheck').IsChecked) { return }
    $hint.Visibility = 'Visible'
    $page = (Get-UdpPage -Id 'welcome').Root
    $page.UpdateLayout()
    $page.ScrollToBottom()
    [void](Get-UdpPageControl 'welcome' 'AgreeCheck').Focus()
}

# The button that takes UDP's policies away again.
function Invoke-UdpRevertClick {
    $context = $script:Wizard.Context
    $context.DryRun = [bool](Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked
    if (-not (Request-UdpYesNo -Text "Remove the policies that UDP has set?`r`n`r`nThese are the browser extensions that install themselves, the language of Chrome and Brave, and the layout of the taskbar. Policies of somebody else are not touched.")) { return }
    Invoke-UdpClick -Problem 'The policies could not be removed.' -Action {
        $result = Remove-UdpBrowserPolicies -Context $context
        $text = "$($result.Removed) removed. Restart the browser, and sign out of Windows and in again, to see it."
        if ($context.DryRun) { $text = "Dry run: nothing was removed. It would have been $($result.Removed)." }
        elseif ($result.Removed -eq 0) { $text = 'There was nothing to remove.' }
        $icon = 'Information'
        if ($result.Kept.Count -gt 0) { $icon = 'Warning'; $text += "`r`n`r`nLeft as it is:`r`n- $($result.Kept -join "`r`n- ")" }
        Show-UdpMessage -Text $text -Icon $icon
    }
}

# When UDP last ran, and the way to its before/after report. A report that is still to come can be opened as
# soon as Windows has been restarted since the run.
function Update-UdpReportCard {
    $w = $script:Wizard
    $last = (Get-UdpState).LastRun
    $box = Get-UdpPageControl 'welcome' 'LastRunBox'
    $button = Get-UdpPageControl 'welcome' 'OpenReportButton'
    $w.ReportAction = ''
    $button.Visibility = 'Collapsed'
    $box.Visibility = 'Collapsed'
    if (-not $last) { return }
    $failed = @($last.results | Where-Object { $_.status -eq 'Failed' }).Count
    $text = "UDP last ran on $(Format-UdpDate $last.date) (version $($last.version))."
    if ($failed -gt 0) { $text += " $failed step(s) failed that time." }
    if (Test-UdpReportPending -LastRun $last) {
        if ($w.Context.Sync.LastBoot -and $w.Context.Sync.LastBoot -gt [datetime]$last.date) {
            $w.ReportAction = 'measure'
            $button.Content = 'Show what changed'
        }
        else { $text += ' Its before/after report comes after the next restart.' }
    }
    elseif ($last.reportFile -and (Test-Path -LiteralPath $last.reportFile)) {
        $w.ReportAction = 'open'
        $button.Content = 'Open the before/after report'
    }
    if ($w.ReportAction) { $button.Visibility = 'Visible' }
    (Get-UdpPageControl 'welcome' 'LastRunText').Text = $text
    $box.Visibility = 'Visible'
}

function Open-UdpLastReport {
    $w = $script:Wizard
    $measure = $w.ReportAction -eq 'measure'
    Show-UdpReportWindow -Context $w.Context -LastRun (Get-UdpState).LastRun -Owner $w.Window -Measure:$measure
    # It has been shown, so UDP does not have to open once more for it.
    if ($measure -and -not (Test-UdpReportPending -LastRun (Get-UdpState).LastRun)) { Unregister-UdpRestartTask -Context $w.Context }
    Update-UdpReportCard
}

# The welcome page's line about uninstalled apps. $Items: see Get-UdpPutBackItems.
function Update-UdpPutBackCard {
    param([object[]]$Items)
    $count = @($Items | Where-Object { $_ -and -not $_.Known }).Count
    $text = 'UDP can put back common apps such as Microsoft 365, OneNote or the Microsoft Store. From now on, it also notes what gets uninstalled.'
    if ($count -eq 1) { $text = 'UDP noted 1 uninstalled app. You can put it back here, and also common apps such as Microsoft 365 or OneNote.' }
    elseif ($count -gt 1) { $text = "UDP noted $count uninstalled apps. You can put them back here, and also common apps such as Microsoft 365 or OneNote." }
    (Get-UdpPageControl 'welcome' 'PutBackText').Text = $text
}

# The welcome page's line about the restore point: after a restore, whether it worked; otherwise
# whether UDP's restore point is still there.
function Update-UdpRestoreCard {
    $sync = $script:Wizard.Context.Sync
    $text = ''
    if ($sync.RestoreOutcome) {
        $text = "Windows could not put this PC back to $(Format-UdpDate $sync.RestoreOutcome.Date). Nothing was changed."
        if ($sync.RestoreOutcome.Worked) { $text = "This PC was put back to how it was on $(Format-UdpDate $sync.RestoreOutcome.Date). If an app is missing now, use ""Put apps back"" above." }
    }
    elseif ($null -ne $sync.RestorePoints) {
        $own = @($sync.RestorePoints | Where-Object { $_.Own })
        if ($own.Count -gt 0) { $text = "There is a restore point of UDP: $(Format-UdpDate $own[0].Date)." }
        elseif (Test-UdpRestorePointMade -LastRun (Get-UdpState).LastRun) { $text = 'Windows has deleted UDP''s restore point meanwhile, so this PC cannot be put back in one step any more. Single parts can still be undone.' }
    }
    $line = Get-UdpPageControl 'welcome' 'RestoreText'
    $line.Text = $text
    if ($text) { $line.Visibility = 'Visible' } else { $line.Visibility = 'Collapsed' }
}

# The folder is hidden in Windows, so UDP opens it, with the log of this start selected.
function Open-UdpLogFolder {
    $log = $script:Wizard.Context.LogFile
    if ($log -and (Test-Path -LiteralPath $log)) { Start-Process -FilePath explorer.exe -ArgumentList "/select,`"$log`"" }
    else { Start-Process -FilePath explorer.exe -ArgumentList "`"$($script:Wizard.Context.LogDir)`"" }
}

# ---------------------------------------------------------------- while the window is open

# Looks at what is installed (src\Core\Apps.ps1) on a background thread, so UDP opens at once.
function Start-UdpAppWatch {
    $context = $script:Wizard.Context
    $by = ''
    if (Test-UdpRunCutOff -LastRun (Get-UdpState).LastRun) { $by = 'the run that was interrupted' }
    $context.Sync.LookingAtApps = $true
    $copy = $context.Clone()
    $copy.LogPrefix = '[background] '
    $script:Wizard.AppWatch = Start-UdpBackground -Context $copy -Function 'Invoke-UdpAppWatch' -Parameters @{ By = $by }
}

function Complete-UdpAppWatch {
    $job = $script:Wizard.AppWatch
    $script:Wizard.AppWatch = $null
    $script:Wizard.Context.Sync.LookingAtApps = $false
    Update-UdpPutBackCard -Items @($job.Shared.Result)
    Update-UdpRestoreCard
    Update-UdpReportCard
    Update-UdpWelcomeStatus
    $review = [string]$script:Wizard.Context.Sync.UpdateReview
    if ($review) {
        (Get-UdpPageControl 'welcome' 'UpdateText').Text = $review
        (Get-UdpPageControl 'welcome' 'UpdateBox').Visibility = 'Visible'
    }
    [void](Stop-UdpBackground -Job $job)
}

# The internet or winget is missing: a background thread keeps looking, so the window never waits for that.
function Start-UdpPcWatch {
    $news = [hashtable]::Synchronized(@{ Stop = $false; News = $false })
    $copy = $script:Wizard.Context.Clone()
    $copy.LogPrefix = '[background] '
    $script:Wizard.PcWatch = @{ News = $news; Job = (Start-UdpBackground -Context $copy -Function 'Invoke-UdpPcWatch' -Parameters @{ Watch = $news }) }
}

function Stop-UdpPcWatch {
    $watch = $script:Wizard.PcWatch
    if (-not $watch) { return }
    $script:Wizard.PcWatch = $null
    $watch.News.Stop = $true
    [void](Stop-UdpBackground -Job $watch.Job)
}

# Something that was missing is there now: every step that only waited for that can be chosen.
function Complete-UdpPcNews {
    $w = $script:Wizard
    $w.PcWatch.News.News = $false
    $system = $w.Context.System
    Write-UdpLog "Found meanwhile: internet $(if ($system.Internet) { 'connected' } else { 'not connected' }), winget $(if ($system.Winget) { $system.WingetVersion } else { 'missing' })." -Level Info
    if ($system.Internet -and $system.Winget) { Stop-UdpPcWatch }
    Update-UdpWelcomeStatus
    foreach ($step in Get-UdpStepCatalog) { Update-UdpToolAvailability -StepId $step.Id }
    Update-UdpEdgePage
    if ((Get-UdpVisiblePages)[$w.Index].Id -eq 'summary') { Show-UdpPage -Index $w.Index }
}

# ---------------------------------------------------------------- pages of the tools

# Common part of every tool page: switched off, with the reason, while the step cannot run on this PC.
# Called again when the PC comes online: the page then gets back the tick it had before (WantedTicks).
function Update-UdpToolAvailability {
    param([string]$StepId)
    $step = Get-UdpStepCatalog | Where-Object { $_.Id -eq $StepId }
    $availability = & $step.Available -Context $script:Wizard.Context
    $check = Get-UdpPageControl $StepId 'EnableCheck'
    $note = Get-UdpPageControl $StepId 'UnavailableNote'
    $wanted = $script:Wizard.WantedTicks
    if (-not $availability.Available) {
        if ($check.IsEnabled) { $wanted[$StepId] = [bool]$check.IsChecked }
        $check.IsChecked = $false
        $check.IsEnabled = $false
        $note.Text = "Not available on this PC: $($availability.Reason)"
        $note.Visibility = 'Visible'
    }
    elseif (-not $check.IsEnabled) {
        $check.IsEnabled = $true
        $check.IsChecked = $wanted[$StepId]
        $note.Visibility = 'Collapsed'
    }
}

# The steps you chose that are only switched off because this PC is not online yet.
function Get-UdpWaitingSteps {
    $ctx = $script:Wizard.Context
    if ($ctx.System.Internet) { return @() }
    $online = @{ Root = $ctx.Root; Config = $ctx.Config; System = $ctx.System.Clone() }
    $online.System.Internet = $true
    return @(Get-UdpStepCatalog | Where-Object { $script:Wizard.WantedTicks[$_.Id] -and (& $_.Available -Context $online).Available })
}

# "Also remove the recommended apps" only applies to the recommended settings: in Win11Debloat's
# own window the apps are chosen there, so the box is hidden (not greyed out while still ticked).
function Initialize-UdpWin11DebloatPage {
    $update = {
        $visibility = 'Collapsed'
        if ((Get-UdpPageControl 'win11debloat' 'ModeDefaults').IsChecked) { $visibility = 'Visible' }
        (Get-UdpPageControl 'win11debloat' 'RemoveDefaultAppsCheck').Visibility = $visibility
    }
    (Get-UdpPageControl 'win11debloat' 'ModeDefaults').Add_Checked($update)
    (Get-UdpPageControl 'win11debloat' 'ModeWindow').Add_Checked($update)
    & $update
}

# Your settings file and what is in it. The box only shows while UDP is to apply it.
function Update-UdpShutUp10Page {
    $context = $script:Wizard.Context
    $path = Get-UdpShutUp10ConfigPath -Context $context
    $text = 'No file chosen yet. Choose the settings file you exported from ShutUp10++ (its name ends in .cfg).'
    if (Test-Path -LiteralPath $path) {
        $info = Read-UdpShutUp10Config -Path $path
        $text = "Your settings file is ready: $($info.Settings) settings, $($info.On) of them switched on."
        if ($info.Problem) { $text = "The file $path cannot be used. $($info.Problem)" }
        elseif ($path -ne (Get-UdpShutUp10ChosenPath -Context $context)) { $text += " It comes from $path." }
    }
    (Get-UdpPageControl 'shutup10' 'FileText').Text = $text
    $forget = 'Collapsed'
    if (Test-Path -LiteralPath (Get-UdpShutUp10ChosenPath -Context $context)) { $forget = 'Visible' }
    (Get-UdpPageControl 'shutup10' 'ForgetFileButton').Visibility = $forget
    $box = 'Collapsed'
    if ((Get-UdpPageControl 'shutup10' 'ModeSilent').IsChecked) { $box = 'Visible' }
    (Get-UdpPageControl 'shutup10' 'FileBox').Visibility = $box
}

# Windows' own window for choosing a file. (Dropping one from Explorer cannot work: Windows blocks that
# for programs that run as administrator.)
function Select-UdpShutUp10File {
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title = 'Choose your ShutUp10++ settings file'
    $dialog.Filter = 'ShutUp10++ settings|*.cfg|All files|*.*'
    if (-not $dialog.ShowDialog($script:Wizard.Window)) { return }
    Set-UdpShutUp10File -Path $dialog.FileName
}

function Set-UdpShutUp10File {
    param([string]$Path)
    try { Save-UdpShutUp10Config -Context $script:Wizard.Context -Path $Path }
    catch { Show-UdpMessage -Text $_.Exception.Message -Icon 'Warning' }
    Update-UdpShutUp10Page
}

function Initialize-UdpShutUp10Page {
    foreach ($name in 'ModeGui', 'ModeSilent') { (Get-UdpPageControl 'shutup10' $name).Add_Checked({ Update-UdpShutUp10Page }) }
    (Get-UdpPageControl 'shutup10' 'ChooseFileButton').Add_Click({ Select-UdpShutUp10File })
    (Get-UdpPageControl 'shutup10' 'ForgetFileButton').Add_Click({
            Remove-Item -LiteralPath (Get-UdpShutUp10ChosenPath -Context $script:Wizard.Context) -Force -ErrorAction SilentlyContinue
            Update-UdpShutUp10Page
        })
    Update-UdpShutUp10Page
}

function Initialize-UdpBcuPage {
    $note = Get-UdpPageControl 'bcu' 'RunOnceNote'
    if ($script:Wizard.Context.System.TarSupports7z) {
        $note.Text = 'The portable build is downloaded from the official GitHub release and nothing is installed.'
    }
    else {
        $note.Text = 'This Windows cannot extract the portable .7z archive, so for "Run once" UDP installs BCU with winget and uninstalls it at the end.'
    }
}

function Get-UdpSelectedBrowserId {
    if ((Get-UdpPageControl 'browser' 'ChromeRadio').IsChecked) { return 'chrome' }
    if ((Get-UdpPageControl 'browser' 'BraveRadio').IsChecked) { return 'brave' }
    return 'firefox'
}

$script:ManagedNotes = @{
    firefox = 'Extensions are installed through Firefox''s enterprise policy (installation mode "normal_installed"): Firefox installs them by itself and you can still disable them. Firefox then shows "Your browser is being managed by your organization" in its settings. That only means a policy is set on this PC; nothing is sent anywhere.'
    chrome  = 'uBlock Origin no longer works in Chrome (Manifest V2 extensions were removed), so UDP installs uBlock Origin Lite instead. Extensions are installed through Chrome''s policy (installation mode "normal_installed"): Chrome installs them by itself and you can still disable them. Chrome then shows "Managed by your organization". That only means a policy is set on this PC; nothing is sent anywhere.'
    brave   = 'Brave already blocks ads and trackers with Shields, so extensions are optional and unticked. The full uBlock Origin still runs in Brave, but only as a copy hosted by Brave that you switch on yourself in Brave''s extension settings (Manifest V2 section); it cannot be installed by policy. UDP can add uBlock Origin Lite and Privacy Badger through Brave''s policy instead; Brave then shows "Managed by your organization".'
}

function Update-UdpBrowserPage {
    $w = $script:Wizard
    $ctx = $w.Context
    $id = Get-UdpSelectedBrowserId
    $browser = Get-UdpBrowserConfig -Context $ctx -BrowserId $id

    $installed = Get-UdpPageControl 'browser' 'InstalledNote'
    $way = "with winget ($($browser.winget))"
    if (-not $ctx.System.Winget) { $way = 'with its official setup' }
    $installed.Text = "$($browser.name) will be installed $way."
    if (Test-UdpBrowserInstalled -Browser $browser) { $installed.Text = "$($browser.name) is already installed: UDP skips the installation and only applies the options below." }

    # Your ticks for the browser that was shown before are kept: you may come back to it.
    $panel = Get-UdpPageControl 'browser' 'ExtensionsPanel'
    foreach ($box in $panel.Children) { $w.ExtensionTicks["$($w.ShownBrowser)|$($box.Tag)"] = [bool]$box.IsChecked }
    $w.ShownBrowser = $id
    $panel.Children.Clear()
    foreach ($extension in $browser.extensions) {
        $ticked = [bool]$extension.default
        if ($w.ExtensionTicks.ContainsKey("$id|$($extension.id)")) { $ticked = $w.ExtensionTicks["$id|$($extension.id)"] }
        $check = New-UdpChoiceBox -Name $extension.name -Description $extension.description -Checked $ticked
        # The store ID is what the policy uses: available on hover and in the log, not on the page.
        $check.ToolTip = "Extension ID: $($extension.id)"
        $check.Tag = $extension.id
        [void]$panel.Children.Add($check)
    }
    (Get-UdpPageControl 'browser' 'ManagedNote').Text = $script:ManagedNotes[$id]
    Update-UdpExtensionsVisibility

    $taskbarNote = Get-UdpPageControl 'browser' 'TaskbarNote'
    if (Test-UdpTaskbarLayoutSupported -Context $ctx) {
        $taskbarNote.Text = "Edge's pin is removed and $($browser.name) is pinned next to File Explorer; the Microsoft Store stays pinned. Applied at your next sign-in. If one of your own pins is missing then, pin it again."
    }
    else {
        $taskbarNote.Text = 'Not available on this PC: needs Windows 11 24H2 (or 22H2/23H2) with the June 2025 update or later. You can pin the browser yourself: right-click it in the Start menu > Pin to taskbar.'
    }
    (Get-UdpPageControl 'browser' 'DefaultsNote').Text = "Windows does not let programs change that, so UDP opens its Settings and shows you what to click. It notices by itself when $($browser.name) is the default."
}

# The extension list and its explanation only show while "Install privacy extensions" is ticked,
# so nothing on the page looks selected when no extension will be installed.
function Update-UdpExtensionsVisibility {
    $state = 'Collapsed'
    if ((Get-UdpPageControl 'browser' 'ExtensionsCheck').IsChecked) { $state = 'Visible' }
    (Get-UdpPageControl 'browser' 'ExtensionsPanel').Visibility = $state
    (Get-UdpPageControl 'browser' 'ManagedBox').Visibility = $state
}

function Initialize-UdpBrowserPage {
    foreach ($name in 'FirefoxRadio', 'ChromeRadio', 'BraveRadio') {
        (Get-UdpPageControl 'browser' $name).Add_Checked({ Update-UdpBrowserPage })
    }
    $extensions = Get-UdpPageControl 'browser' 'ExtensionsCheck'
    $extensions.Add_Checked({ Update-UdpExtensionsVisibility })
    $extensions.Add_Unchecked({ Update-UdpExtensionsVisibility })
    $taskbar = Get-UdpPageControl 'browser' 'TaskbarCheck'
    $warning = Get-UdpPageControl 'browser' 'PolicyWarning'
    if (-not (Test-UdpTaskbarLayoutSupported -Context $script:Wizard.Context)) {
        $taskbar.IsChecked = $false
        $taskbar.IsEnabled = $false
        $warning.Visibility = 'Collapsed'
    }
    # How the taskbar is changed is only explained while it will be.
    $taskbar.Add_Checked({ (Get-UdpPageControl 'browser' 'PolicyWarning').Visibility = 'Visible' })
    $taskbar.Add_Unchecked({ (Get-UdpPageControl 'browser' 'PolicyWarning').Visibility = 'Collapsed' })
    Update-UdpBrowserPage
}

# Edge removal needs another browser: warn when none is installed and none will be.
function Update-UdpEdgePage {
    $ctx = $script:Wizard.Context
    $edgeOn = [bool](Get-UdpPageControl 'edge' 'EnableCheck').IsChecked
    $browserOn = [bool](Get-UdpPageControl 'browser' 'EnableCheck').IsChecked
    $noBrowser = ($ctx.System.InstalledBrowsers.Count -eq 0 -and -not $browserOn)
    $warning = Get-UdpPageControl 'edge' 'NoBrowserWarning'
    if ($edgeOn -and $noBrowser) { $warning.Visibility = 'Visible' } else { $warning.Visibility = 'Collapsed' }
}

function Initialize-UdpEdgePage {
    if (-not (Test-UdpEdgeInstalled) -and @(Get-UdpEdgeShortcuts).Count -gt 0) {
        $note = Get-UdpPageControl 'edge' 'UnavailableNote'
        $note.Text = 'Edge is already removed. Tick the box to remove the Edge shortcuts it left on the desktop and in the Start menu.'
        $note.Visibility = 'Visible'
    }
    $check = Get-UdpPageControl 'edge' 'EnableCheck'
    $check.Add_Checked({ Update-UdpEdgePage })
    $check.Add_Unchecked({ Update-UdpEdgePage })
}

function Initialize-UdpNVCleanstallPage {
    $names = @($script:Wizard.Context.System.GpuNames | Where-Object { $_ -match 'NVIDIA' })
    (Get-UdpPageControl 'nvcleanstall' 'GpuNote').Text = "Detected: $($names -join ', ')"
}

# ---------------------------------------------------------------- your choices

function Get-UdpCheckedTags {
    param($Panel)
    return @($Panel.Children | Where-Object { $_ -is [System.Windows.Controls.CheckBox] -and $_.IsChecked } | ForEach-Object { [string]$_.Tag })
}

function Get-UdpWizardSelection {
    $enabled = {
        param($PageId)
        $page = Get-UdpPage -Id $PageId
        if (-not (& $page.Visible)) { return $false }
        return [bool]$page.Root.FindName('EnableCheck').IsChecked
    }

    $w11Mode = 'Defaults'
    if ((Get-UdpPageControl 'win11debloat' 'ModeWindow').IsChecked) { $w11Mode = 'Window' }
    $oosuMode = 'Gui'
    if ((Get-UdpPageControl 'shutup10' 'ModeSilent').IsChecked) { $oosuMode = 'Silent' }
    $bcuMode = 'RunOnce'
    if ((Get-UdpPageControl 'bcu' 'ModeInstall').IsChecked) { $bcuMode = 'Install' }

    return @{
        win11debloat = @{
            Enabled           = (& $enabled 'win11debloat')
            Mode              = $w11Mode
            RemoveDefaultApps = [bool](Get-UdpPageControl 'win11debloat' 'RemoveDefaultAppsCheck').IsChecked
        }
        shutup10     = @{ Enabled = (& $enabled 'shutup10'); Mode = $oosuMode }
        bcu          = @{ Enabled = (& $enabled 'bcu'); Mode = $bcuMode }
        browser      = @{
            Enabled      = (& $enabled 'browser')
            Browser      = (Get-UdpSelectedBrowserId)
            Extensions   = [bool](Get-UdpPageControl 'browser' 'ExtensionsCheck').IsChecked
            ExtensionIds = (Get-UdpCheckedTags (Get-UdpPageControl 'browser' 'ExtensionsPanel'))
            Taskbar      = [bool]((Get-UdpPageControl 'browser' 'TaskbarCheck').IsChecked -and (Get-UdpPageControl 'browser' 'TaskbarCheck').IsEnabled)
            SetDefault   = [bool](Get-UdpPageControl 'browser' 'DefaultsCheck').IsChecked
        }
        edge         = @{
            Enabled            = (& $enabled 'edge')
            # Only what was asked: the box is hidden while another browser is there or will be.
            ConfirmedNoBrowser = [bool]((Get-UdpPageControl 'edge' 'NoBrowserWarning').Visibility -eq 'Visible' -and (Get-UdpPageControl 'edge' 'ConfirmNoBrowserCheck').IsChecked)
        }
        nvcleanstall = @{ Enabled = (& $enabled 'nvcleanstall') }
        autoruns     = @{ Enabled = (& $enabled 'autoruns') }
    }
}

# Ticks only these steps and restores what was chosen for them in an earlier run (state.json).
function Set-UdpWizardSelection {
    param($Selection, [string[]]$StepIds)
    foreach ($id in 'win11debloat', 'shutup10', 'bcu', 'browser', 'edge', 'nvcleanstall', 'autoruns') {
        $check = Get-UdpPageControl $id 'EnableCheck'
        # A step that waits for the internet gets its tick once the PC is online.
        if ($check.IsEnabled) { $check.IsChecked = ($StepIds -contains $id) } else { $script:Wizard.WantedTicks[$id] = ($StepIds -contains $id) }
    }
    if ($Selection.win11debloat.Mode -eq 'Window') { (Get-UdpPageControl 'win11debloat' 'ModeWindow').IsChecked = $true }
    (Get-UdpPageControl 'win11debloat' 'RemoveDefaultAppsCheck').IsChecked = [bool]$Selection.win11debloat.RemoveDefaultApps
    if ($Selection.shutup10.Mode -eq 'Silent' -and (Test-Path -LiteralPath (Get-UdpShutUp10ConfigPath -Context $script:Wizard.Context))) { (Get-UdpPageControl 'shutup10' 'ModeSilent').IsChecked = $true }
    if ($Selection.bcu.Mode -eq 'Install') { (Get-UdpPageControl 'bcu' 'ModeInstall').IsChecked = $true }
    # Choosing the browser fills its list of extensions, so it comes before them.
    $radio = @{ firefox = 'FirefoxRadio'; chrome = 'ChromeRadio'; brave = 'BraveRadio' }[[string]$Selection.browser.Browser]
    if ($radio) { (Get-UdpPageControl 'browser' $radio).IsChecked = $true }
    (Get-UdpPageControl 'browser' 'ExtensionsCheck').IsChecked = [bool]$Selection.browser.Extensions
    foreach ($box in (Get-UdpPageControl 'browser' 'ExtensionsPanel').Children) { $box.IsChecked = (@($Selection.browser.ExtensionIds) -contains [string]$box.Tag) }
    foreach ($pair in @(@('TaskbarCheck', 'Taskbar'), @('DefaultsCheck', 'SetDefault'))) {
        $box = Get-UdpPageControl 'browser' $pair[0]
        if ($box.IsEnabled) { $box.IsChecked = [bool]$Selection.browser.($pair[1]) }
    }
    (Get-UdpPageControl 'edge' 'ConfirmNoBrowserCheck').IsChecked = [bool]$Selection.edge.ConfirmedNoBrowser
    if ($null -ne $Selection.Report) { (Get-UdpPageControl 'summary' 'ReportCheck').IsChecked = [bool]$Selection.Report }
}

# Offers to go on with a run that was cut off, by a restart for example. After a "No" it is not offered again.
function Request-UdpContinue {
    $last = (Get-UdpState).LastRun
    if (-not (Test-UdpRunCutOff -LastRun $last)) { return }
    $left = @(Get-UdpRemainingSteps -LastRun $last)
    $question = "The UDP run of $(Format-UdpDate $last.date) stopped before it was finished, for example because Windows restarted.`r`n`r`nStill to do:`r`n$(($left | ForEach-Object { "- $($_.name)" }) -join "`r`n")"
    $opened = @(Get-UdpOpenedSteps -LastRun $last)
    if ($opened.Count -gt 0) { $question += "`r`n`r`nAlready open when it stopped, so not in this list: $(($opened | ForEach-Object { $_.name }) -join ', '). If you were not done with that, go back to its page and tick it." }
    $question += "`r`n`r`nContinue with these steps? You see the summary first."
    if (-not (Request-UdpYesNo -Text $question -Owner $script:Wizard.Window)) {
        Write-UdpLog 'You chose not to continue the run that was cut off.' -Level Info
        Set-UdpRunDeclined
        # Tools it had installed for itself go now.
        if ((Get-UdpState).Cleanup.Count -gt 0) { $script:Wizard.Cleanup = Start-UdpBackground -Context $script:Wizard.Context -Function 'Remove-UdpRunTools' }
        Update-UdpReportCard
        return
    }
    Set-UdpWizardSelection -Selection $last.selection -StepIds @($left | ForEach-Object { $_.id })
    $script:Wizard.Continues = $last
    Show-UdpPageById -Id 'summary'
}

function Update-UdpSummaryPage {
    $ctx = $script:Wizard.Context
    $ctx.DryRun = [bool](Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked
    $selection = Get-UdpWizardSelection
    $script:Wizard.Selection = $selection

    $banner = Get-UdpPageControl 'summary' 'DryRunBanner'
    if ($ctx.DryRun) { $banner.Visibility = 'Visible' } else { $banner.Visibility = 'Collapsed' }

    $panel = Get-UdpPageControl 'summary' 'SummaryPanel'
    $panel.Children.Clear()

    $add = {
        param([string]$Title, [string[]]$Lines)
        $card = New-Object System.Windows.Controls.Border
        $card.Style = [System.Windows.Application]::Current.FindResource('Card')
        $stack = New-Object System.Windows.Controls.StackPanel
        [void]$stack.Children.Add((New-UdpTextBlock -Text $Title -Style 'SectionTitle' -Margin (New-Object System.Windows.Thickness(0, 0, 0, 2))))
        foreach ($line in $Lines) { [void]$stack.Children.Add((New-UdpTextBlock -Text "- $line" -Style 'Body' -Margin (New-Object System.Windows.Thickness(0, 0, 0, 1)))) }
        $card.Child = $stack
        [void]$panel.Children.Add($card)
    }

    $number = 1
    $restoreLines = @("Turn on System Protection for $env:SystemDrive if needed and create a restore point", 'Let restore points use up to 10% of the drive (20 to 50 GB, never more than half of what is free), so Windows does not delete this one too soon. This setting stays')
    if ($script:Wizard.Continues) { $restoreLines = @('Keep the restore point from the beginning of this run, or create one if Windows has deleted it') }
    & $add "$number. System Restore point" $restoreLines
    $plan = @(Get-UdpRunPlan -Context $ctx -Selection $selection)
    foreach ($step in $plan) {
        $number++
        $lines = @(& $step.Plan -Context $ctx -Options $selection[$step.Id])
        & $add "$number. $($step.Name)" $lines
    }
    $number++
    & $add "$number. Finish" @('Show the result of every step and the log file location', 'Ask you to restart Windows once')

    # The report compares with a PC that was just started.
    $fair = Get-UdpPageControl 'summary' 'FairText'
    $minutes = [System.Diagnostics.Stopwatch]::GetTimestamp() / [System.Diagnostics.Stopwatch]::Frequency / 60
    $fair.Visibility = 'Collapsed'
    if ($minutes -gt $script:UdpFairUptime -and -not $script:Wizard.Continues) {
        $fair.Text = "This PC has been on for $(Format-UdpUptime $minutes). A restart alone already frees RAM and ends processes, so the report can only say what UDP did to them if you restart this PC right before you click Start. Apps, programs and startup entries are compared in any case."
        $fair.Visibility = 'Visible'
    }

    $waiting = @(Get-UdpWaitingSteps)
    (Get-UdpPageControl 'summary' 'WaitingText').Text = "This PC is not online yet. These steps need the internet and are added here by themselves as soon as it is: $(($waiting | ForEach-Object { $_.Name }) -join ', ')."
    $box = Get-UdpPageControl 'summary' 'WaitingBox'
    if ($waiting.Count -gt 0) { $box.Visibility = 'Visible' } else { $box.Visibility = 'Collapsed' }
    # While everything you chose is waiting, Start would end the run without doing any of it.
    $script:Wizard.CanStart = ($plan.Count -gt 0 -or $waiting.Count -eq 0)

    $skipped = @(Get-UdpStepCatalog | Where-Object { $plan.Id -notcontains $_.Id -and $waiting.Id -notcontains $_.Id } | ForEach-Object { $_.Name })
    if ($skipped.Count -gt 0) {
        [void]$panel.Children.Add((New-UdpTextBlock -Text "Not run: $($skipped -join ', ')" -Style 'Muted'))
    }
}
