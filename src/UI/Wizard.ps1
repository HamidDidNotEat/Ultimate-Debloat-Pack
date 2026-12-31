# The wizard window. It loads the XAML pages, collects your choices, starts the runner and shows
# its progress. All UI work happens on this thread; the background runner talks to it only through
# $Context.Sync (see src\Core\Runner.ps1), which a DispatcherTimer reads several times a second.

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$script:Wizard = $null

$script:StatusGlyphs = @{
    Pending = @{ Glyph = [string][char]0xEA3A; Color = '#9CA3AF' }
    Running = @{ Glyph = [string][char]0xE768; Color = '#2563EB' }
    Success = @{ Glyph = [string][char]0xE73E; Color = '#16A34A' }
    Partial = @{ Glyph = [string][char]0xE7BA; Color = '#D97706' }
    Skipped = @{ Glyph = [string][char]0xE738; Color = '#D97706' }
    Failed  = @{ Glyph = [string][char]0xE711; Color = '#DC2626' }
}

function Import-UdpXaml {
    param([Parameter(Mandatory)][string]$Path)
    $xml = New-Object System.Xml.XmlDocument
    $xml.Load($Path)
    $reader = New-Object System.Xml.XmlNodeReader($xml)
    return [System.Windows.Markup.XamlReader]::Load($reader)
}

# Styles are added to the application resources so every page can use them while it is loaded.
function Initialize-UdpApplication {
    param([Parameter(Mandatory)][string]$Root)
    $app = [System.Windows.Application]::Current
    if (-not $app) {
        $app = New-Object System.Windows.Application
        $app.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown
    }
    $app.Resources.MergedDictionaries.Add((Import-UdpXaml -Path (Join-Path $Root 'ui\Styles.xaml')))
}

function New-UdpBrush {
    param([string]$Color)
    return (New-Object System.Windows.Media.BrushConverter).ConvertFromString($Color)
}

function New-UdpTextBlock {
    param([string]$Text, [string]$Style = 'Body', [System.Windows.Thickness]$Margin)
    $block = New-Object System.Windows.Controls.TextBlock
    $block.Text = $Text
    $block.Style = [System.Windows.Application]::Current.FindResource($Style)
    if ($Margin) { $block.Margin = $Margin }
    return $block
}

# A tick box with a bold name and a short description.
function New-UdpChoiceBox {
    param([string]$Name, [string]$Description, [bool]$Checked)
    $label = New-Object System.Windows.Controls.TextBlock
    $label.TextWrapping = 'Wrap'
    $nameRun = New-Object System.Windows.Documents.Run($Name)
    $nameRun.FontWeight = 'SemiBold'
    [void]$label.Inlines.Add($nameRun)
    if ($Description) {
        $descriptionRun = New-Object System.Windows.Documents.Run(": $Description")
        $descriptionRun.Foreground = New-UdpBrush '#4B5563'
        [void]$label.Inlines.Add($descriptionRun)
    }
    $check = New-Object System.Windows.Controls.CheckBox
    $check.Content = $label
    $check.IsChecked = $Checked
    return $check
}

function Get-UdpPage {
    param([string]$Id)
    return ($script:Wizard.Pages | Where-Object { $_.Id -eq $Id } | Select-Object -First 1)
}

function Get-UdpPageControl {
    param([string]$PageId, [string]$Name)
    return (Get-UdpPage -Id $PageId).Root.FindName($Name)
}

function Get-UdpVisiblePages {
    return @($script:Wizard.Pages | Where-Object { & $_.Visible })
}

# Shrinks a window that is larger than the screen's usable area, so its title bar and its buttons
# stay in reach: a 1080p laptop at 150% scaling is only 672 units high.
function Set-UdpWindowFit {
    param([Parameter(Mandatory)]$Window, $Area = [System.Windows.SystemParameters]::WorkArea)
    foreach ($side in 'Width', 'Height') {
        if ($Window."Min$side" -gt $Area.$side) { $Window."Min$side" = $Area.$side }
        if ($Window.$side -gt $Area.$side) { $Window.$side = $Area.$side }
    }
}

# UDP's logo in the title bar and on the window itself.
function Set-UdpWindowLogo {
    param([Parameter(Mandatory)]$Window, [Parameter(Mandatory)]$Image, [Parameter(Mandatory)][string]$Root)
    $path = Join-Path $Root 'ui\logo.png'
    if (-not (Test-Path -LiteralPath $path)) { return }
    $logo = New-Object System.Windows.Media.Imaging.BitmapImage
    $logo.BeginInit()
    $logo.UriSource = New-Object System.Uri($path)
    $logo.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $logo.EndInit()
    $Window.Icon = $logo
    $Image.Source = $logo
}

# Brings the window to the front when UDP is started a second time (src\Core\Instance.ps1).
$script:UdpShowListener = $null
function Start-UdpShowListener {
    param($Window, [hashtable]$Context)
    if (-not $Context.Instance -or -not $Context.Instance.Show) { return }
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $script:UdpShowListener = @{ Window = $Window; Event = $Context.Instance.Show; Timer = $timer }
    $timer.Add_Tick({ if ($script:UdpShowListener.Event.WaitOne(0)) { Show-UdpWindowInFront -Window $script:UdpShowListener.Window } })
    $timer.Start()
}

# ---------------------------------------------------------------- page setup

# What UDP found out about this PC, and what is missing on it.
function Update-UdpWelcomeStatus {
    $system = $script:Wizard.Context.System
    (Get-UdpPageControl 'welcome' 'SystemInfo').Text = Format-UdpSystemInfo -System $system

    $warnings = @()
    if (-not $system.IsSupportedOS) { $warnings += 'This version of Windows is not supported. UDP targets Windows 11 and Windows 10.' }
    if (-not $system.Internet) { $warnings += 'No internet connection: the tools cannot be downloaded, so their steps are unavailable. UDP keeps checking and turns them on by itself as soon as this PC is online.' }
    if (-not $system.Winget) { $warnings += 'winget was not found. Install "App Installer" from the Microsoft Store for the best results; UDP uses official direct downloads where it can.' }
    if (-not $system.IsWindows11 -and $system.IsSupportedOS) { $warnings += 'Windows 10 detected: options that only exist on Windows 11 are hidden.' }
    if ($script:Wizard.Context.Sync.WindowsUpdate) { $warnings += 'Windows has not finished its updates. Better let it finish before you run UDP: look at Settings > Windows Update, then choose Start > Power > "Update and restart". An update that comes after UDP makes it harder to put this PC back.' }
    $box = Get-UdpPageControl 'welcome' 'PreflightWarnings'
    (Get-UdpPageControl 'welcome' 'PreflightWarningsText').Text = ($warnings -join "`r`n")
    if ($warnings.Count -gt 0) { $box.Visibility = 'Visible' } else { $box.Visibility = 'Collapsed' }
}

function Initialize-UdpWelcomePage {
    $ctx = $script:Wizard.Context

    Update-UdpWelcomeStatus
    (Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked = [bool]$ctx.DryRun

    # Last run, from state.json.
    $lastRun = (Get-UdpState).LastRun
    if ($lastRun) {
        $failed = @($lastRun.results | Where-Object { $_.status -eq 'Failed' }).Count
        $text = "UDP last ran on $(Format-UdpDate $lastRun.date) (version $($lastRun.version))."
        if ($failed -gt 0) { $text += " $failed step(s) failed that time." }
        if ($lastRun.reportPending) { $text += ' Its before/after report appears after the next restart.' }
        (Get-UdpPageControl 'welcome' 'LastRunText').Text = $text
        (Get-UdpPageControl 'welcome' 'LastRunBox').Visibility = 'Visible'
        if ($lastRun.reportFile -and (Test-Path -LiteralPath $lastRun.reportFile)) {
            $open = Get-UdpPageControl 'welcome' 'OpenReportButton'
            $open.Visibility = 'Visible'
            $open.Add_Click({ Show-UdpReportWindow -Context $script:Wizard.Context -LastRun (Get-UdpState).LastRun -Owner $script:Wizard.Window })
        }
    }

    Update-UdpPutBackCard
    (Get-UdpPageControl 'welcome' 'PutBackButton').Add_Click({
            $context = $script:Wizard.Context
            $context.DryRun = [bool](Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked
            Show-UdpPutBackWindow -Context $context -Owner $script:Wizard.Window
            try { Update-UdpPutBackCard -Items @(Get-UdpPutBackItems -Context $context) }
            catch { Write-UdpLog "Could not read the list of uninstalled apps: $($_.Exception.Message)" -Level Warning }
        })

    (Get-UdpPageControl 'welcome' 'StartCommandText').Text = [string]$ctx.Config.project.startCommand
    (Get-UdpPageControl 'welcome' 'OpenLogsButton').Add_Click({ Open-UdpLogFolder })
    (Get-UdpPageControl 'welcome' 'RestoreButton').Add_Click({
            $context = $script:Wizard.Context
            $context.DryRun = [bool](Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked
            Show-UdpRestoreWindow -Context $context -Owner $script:Wizard.Window
        })

    $agree = Get-UdpPageControl 'welcome' 'AgreeCheck'
    $agree.Add_Checked({ Update-UdpNavigation })
    $agree.Add_Unchecked({ Update-UdpNavigation })

    (Get-UdpPageControl 'welcome' 'RevertPoliciesButton').Add_Click({
            $question = 'Remove the browser extension policies that UDP created? Policies that existed before UDP are not touched.'
            $answer = [System.Windows.MessageBox]::Show($question, 'UDP', 'YesNo', 'Question')
            if ($answer -ne 'Yes') { return }
            try {
                $count = Remove-UdpBrowserPolicies -Context $script:Wizard.Context
                [System.Windows.MessageBox]::Show("Done. $count extension entries removed. Restart the browser to apply.", 'UDP', 'OK', 'Information') | Out-Null
            }
            catch {
                [System.Windows.MessageBox]::Show("Revert failed: $($_.Exception.Message)", 'UDP', 'OK', 'Error') | Out-Null
            }
        })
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
        if ($own.Count -gt 0) { $text = "There is a restore point from before UDP's changes: $(Format-UdpDate $own[0].Date)." }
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
    Update-UdpWelcomeStatus
    $review = [string]$script:Wizard.Context.Sync.UpdateReview
    if ($review) {
        (Get-UdpPageControl 'welcome' 'UpdateText').Text = $review
        (Get-UdpPageControl 'welcome' 'UpdateBox').Visibility = 'Visible'
    }
    Stop-UdpBackground -Job $job
}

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

# UDP started without internet: right after a restart, for example, Wi-Fi can need a few seconds more.
# A background thread keeps looking, so the window never waits for the network.
function Start-UdpInternetWatch {
    $shared = [hashtable]::Synchronized(@{ Online = $false; Stop = $false })
    $shell = [System.Management.Automation.PowerShell]::Create()
    [void]$shell.AddScript({
            param($File, $Shared)
            $ProgressPreference = 'SilentlyContinue'
            . $File
            while (-not $Shared.Stop) {
                if (Test-UdpInternet) { $Shared.Online = $true; return }
                for ($i = 0; $i -lt 15 -and -not $Shared.Stop; $i++) { Start-Sleep -Milliseconds 200 }
            }
        }).AddArgument((Join-Path $script:Wizard.Context.Root 'src\Core\Preflight.ps1')).AddArgument($shared)
    $script:Wizard.InternetWatch = @{ Shared = $shared; Shell = $shell; Handle = $shell.BeginInvoke() }
}

function Stop-UdpInternetWatch {
    $watch = $script:Wizard.InternetWatch
    if (-not $watch) { return }
    $script:Wizard.InternetWatch = $null
    $watch.Shared.Stop = $true
    if ($watch.Handle.IsCompleted) { $watch.Shell.Dispose() }
    else { try { [void]$watch.Shell.BeginStop($null, $null) } catch { } }
}

# The PC is online now: every step that only waited for that can be chosen.
function Complete-UdpInternetWatch {
    Stop-UdpInternetWatch
    $script:Wizard.Context.System.Internet = $true
    Write-UdpLog 'This PC is online now: the steps that need the internet are available.' -Level Info
    Update-UdpWelcomeStatus
    foreach ($step in Get-UdpStepCatalog) { Update-UdpToolAvailability -StepId $step.Id }
    Update-UdpEdgePage
    if ((Get-UdpVisiblePages)[$script:Wizard.Index].Id -eq 'summary') { Show-UdpPage -Index $script:Wizard.Index }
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
    catch { [System.Windows.MessageBox]::Show($_.Exception.Message, 'UDP', 'OK', 'Warning') | Out-Null }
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
    $ctx = $script:Wizard.Context
    $id = Get-UdpSelectedBrowserId
    $browser = Get-UdpBrowserConfig -Context $ctx -BrowserId $id

    $installed = Get-UdpPageControl 'browser' 'InstalledNote'
    if (Test-UdpBrowserInstalled -Browser $browser) { $installed.Text = "$($browser.name) is already installed: UDP skips the installation and only applies the options below." }
    else { $installed.Text = "$($browser.name) will be installed with winget ($($browser.winget))." }

    $panel = Get-UdpPageControl 'browser' 'ExtensionsPanel'
    $panel.Children.Clear()
    foreach ($extension in $browser.extensions) {
        $check = New-UdpChoiceBox -Name $extension.name -Description $extension.description -Checked ([bool]$extension.default)
        # The store ID is what the policy uses: available on hover and in the log, not on the page.
        $check.ToolTip = "Extension ID: $($extension.id)"
        $check.Tag = $extension.id
        [void]$panel.Children.Add($check)
    }
    (Get-UdpPageControl 'browser' 'ManagedNote').Text = $script:ManagedNotes[$id]
    Update-UdpExtensionsVisibility

    $taskbarNote = Get-UdpPageControl 'browser' 'TaskbarNote'
    if (Test-UdpTaskbarLayoutSupported -Context $ctx) {
        $taskbarNote.Text = "Edge's pin is removed and $($browser.name) is pinned next to File Explorer; the Microsoft Store stays pinned. Applied at your next sign-in."
    }
    else {
        $taskbarNote.Text = 'Not available on this PC: needs Windows 11 24H2 (or 22H2/23H2) with the June 2025 update or later. You can pin the browser yourself: right-click it in the Start menu > Pin to taskbar.'
    }
    $defaultsNote = Get-UdpPageControl 'browser' 'DefaultsNote'
    $support = Test-UdpDefaultAssociationsSupported -Context $ctx
    if ($support.Available) {
        $defaultsNote.Text = "Every link and file type $($browser.name) registers with Windows (for example http, https, .html, .pdf, .svg) opens in $($browser.name). Applied once, at your next sign-in."
    }
    else {
        $defaultsNote.Text = "Not available on this PC: the policy $($support.Reason). UDP opens Settings > Default apps instead and shows you the two clicks needed."
    }
    Update-UdpPolicyWarning
}

# The extension list and its explanation only show while "Install privacy extensions" is ticked,
# so nothing on the page looks selected when no extension will be installed.
function Update-UdpExtensionsVisibility {
    $state = 'Collapsed'
    if ((Get-UdpPageControl 'browser' 'ExtensionsCheck').IsChecked) { $state = 'Visible' }
    (Get-UdpPageControl 'browser' 'ExtensionsPanel').Visibility = $state
    (Get-UdpPageControl 'browser' 'ManagedBox').Visibility = $state
}

# The policy explanation is shown while an option that uses a Windows policy is ticked.
function Update-UdpPolicyWarning {
    $warning = Get-UdpPageControl 'browser' 'PolicyWarning'
    $visible = $false
    foreach ($name in 'TaskbarCheck', 'DefaultsCheck') {
        $check = Get-UdpPageControl 'browser' $name
        if ($check.IsChecked -and $check.IsEnabled) { $visible = $true }
    }
    if ($visible) { $warning.Visibility = 'Visible' } else { $warning.Visibility = 'Collapsed' }
}

function Initialize-UdpBrowserPage {
    foreach ($name in 'FirefoxRadio', 'ChromeRadio', 'BraveRadio') {
        (Get-UdpPageControl 'browser' $name).Add_Checked({ Update-UdpBrowserPage })
    }
    $extensions = Get-UdpPageControl 'browser' 'ExtensionsCheck'
    $extensions.Add_Checked({ Update-UdpExtensionsVisibility })
    $extensions.Add_Unchecked({ Update-UdpExtensionsVisibility })
    $taskbar = Get-UdpPageControl 'browser' 'TaskbarCheck'
    if (-not (Test-UdpTaskbarLayoutSupported -Context $script:Wizard.Context)) {
        $taskbar.IsChecked = $false
        $taskbar.IsEnabled = $false
    }
    $taskbar.Add_Checked({ Update-UdpPolicyWarning })
    $taskbar.Add_Unchecked({ Update-UdpPolicyWarning })
    $defaults = Get-UdpPageControl 'browser' 'DefaultsCheck'
    if (-not (Test-UdpDefaultAssociationsSupported -Context $script:Wizard.Context).Available) {
        $defaults.IsChecked = $false
        $defaults.IsEnabled = $false
    }
    $defaults.Add_Checked({ Update-UdpPolicyWarning })
    $defaults.Add_Unchecked({ Update-UdpPolicyWarning })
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

# ---------------------------------------------------------------- selection and summary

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
            SetDefault   = [bool]((Get-UdpPageControl 'browser' 'DefaultsCheck').IsChecked -and (Get-UdpPageControl 'browser' 'DefaultsCheck').IsEnabled)
        }
        edge         = @{
            Enabled            = (& $enabled 'edge')
            ConfirmedNoBrowser = [bool](Get-UdpPageControl 'edge' 'ConfirmNoBrowserCheck').IsChecked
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

# Offers to go on with a run that was cut off, by a restart for example.
function Request-UdpContinue {
    $last = (Get-UdpState).LastRun
    if (-not (Test-UdpRunCutOff -LastRun $last)) { return }
    $left = @(Get-UdpRemainingSteps -LastRun $last)
    $names = ($left | ForEach-Object { "- $($_.name)" }) -join "`r`n"
    $question = "The UDP run of $(Format-UdpDate $last.date) stopped before it was finished, for example because Windows restarted.`r`n`r`nStill to do:`r`n$names`r`n`r`nContinue with these steps? You see the summary first."
    if ([System.Windows.MessageBox]::Show($script:Wizard.Window, $question, 'UDP', 'YesNo', 'Question') -ne 'Yes') { return }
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
    & $add "$number. System Restore point" @("Turn on System Protection for $env:SystemDrive if needed and create a restore point")
    $plan = @(Get-UdpRunPlan -Context $ctx -Selection $selection)
    foreach ($step in $plan) {
        $number++
        $lines = @(& $step.Plan -Context $ctx -Options $selection[$step.Id])
        & $add "$number. $($step.Name)" $lines
    }
    $number++
    & $add "$number. Finish" @('Show the result of every step and the log file location', 'Ask you to restart Windows once')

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

# ---------------------------------------------------------------- navigation

function Update-UdpNavigation {
    $w = $script:Wizard
    $c = $w.Controls
    $visible = Get-UdpVisiblePages
    $page = $visible[$w.Index]

    # Sidebar
    $c.NavList.Children.Clear()
    for ($i = 0; $i -lt $visible.Count; $i++) {
        $item = New-Object System.Windows.Controls.Border
        $item.Padding = New-Object System.Windows.Thickness(18, 7, 12, 7)
        $text = New-Object System.Windows.Controls.TextBlock
        $text.Text = $visible[$i].Title
        $text.FontSize = 13
        if ($i -eq $w.Index) {
            $item.Background = New-UdpBrush '#374151'
            $text.Foreground = New-UdpBrush '#FFFFFF'
            $text.FontWeight = 'SemiBold'
        }
        elseif ($i -lt $w.Index) { $text.Foreground = New-UdpBrush '#D1D5DB' }
        else { $text.Foreground = New-UdpBrush '#9CA3AF' }
        $item.Child = $text
        [void]$c.NavList.Children.Add($item)
    }

    # Footer buttons
    switch ($page.Id) {
        'welcome' {
            $c.BackButton.IsEnabled = $false
            $c.NextButton.Visibility = 'Visible'
            $c.NextButton.IsEnabled = [bool](Get-UdpPageControl 'welcome' 'AgreeCheck').IsChecked
            $c.NextButton.Content = 'Next'
        }
        'summary' {
            $c.BackButton.IsEnabled = $true
            $c.NextButton.IsEnabled = $w.CanStart
            if ($w.Context.DryRun) { $c.NextButton.Content = 'Start dry run' } else { $c.NextButton.Content = 'Start' }
        }
        'run' {
            $c.BackButton.IsEnabled = $false
            $c.NextButton.IsEnabled = $false
            $c.NextButton.Content = 'Next'
        }
        'finish' {
            $c.BackButton.Visibility = 'Collapsed'
            $c.NextButton.Visibility = 'Collapsed'
        }
        default {
            $c.BackButton.IsEnabled = $true
            $c.NextButton.IsEnabled = $true
            $c.NextButton.Content = 'Next'
        }
    }
    if (-not $w.Running) { $c.FooterStatus.Text = "Step $($w.Index + 1) of $($visible.Count): $($page.Title)" }
}

function Show-UdpPage {
    param([int]$Index)
    $w = $script:Wizard
    $visible = Get-UdpVisiblePages
    $w.Index = [Math]::Max(0, [Math]::Min($Index, $visible.Count - 1))
    $page = $visible[$w.Index]

    switch ($page.Id) {
        'edge' { Update-UdpEdgePage }
        'summary' { Update-UdpSummaryPage }
    }
    $w.PageWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $w.Controls.PageHost.Content = $page.Root
    $page.Root.ScrollToTop()
    Update-UdpNavigation
}

function Show-UdpPageById {
    param([string]$Id)
    $visible = Get-UdpVisiblePages
    for ($i = 0; $i -lt $visible.Count; $i++) {
        if ($visible[$i].Id -eq $Id) { Show-UdpPage -Index $i; return }
    }
}

# Checks done when leaving a page with Next. Returns $false to stay on the page.
function Test-UdpPageCanLeave {
    param($Page)
    switch ($Page.Id) {
        'shutup10' {
            if (-not (Get-UdpPageControl 'shutup10' 'EnableCheck').IsChecked -or -not (Get-UdpPageControl 'shutup10' 'ModeSilent').IsChecked) { return $true }
            if ((Read-UdpShutUp10Config -Path (Get-UdpShutUp10ConfigPath -Context $script:Wizard.Context)).Problem) {
                [System.Windows.MessageBox]::Show('Please choose your settings file first, or let UDP open ShutUp10++ so you can choose the settings yourself.', 'UDP', 'OK', 'Information') | Out-Null
                return $false
            }
        }
        'edge' {
            $warning = Get-UdpPageControl 'edge' 'NoBrowserWarning'
            if ($warning.Visibility -eq 'Visible' -and -not (Get-UdpPageControl 'edge' 'ConfirmNoBrowserCheck').IsChecked) {
                [System.Windows.MessageBox]::Show('Please confirm that you want to remove Edge without another browser, untick Edge removal, or go back and enable the browser step.', 'UDP', 'OK', 'Warning') | Out-Null
                return $false
            }
        }
    }
    return $true
}

# A double-click must not count twice: on the last tool page the second click would land on Start.
function Test-UdpPageJustOpened {
    return ($script:Wizard.PageWatch -and $script:Wizard.PageWatch.ElapsedMilliseconds -lt 700)
}

function Invoke-UdpNext {
    $w = $script:Wizard
    if (Test-UdpPageJustOpened) { return }
    $visible = Get-UdpVisiblePages
    $page = $visible[$w.Index]
    if (-not (Test-UdpPageCanLeave -Page $page)) { return }
    if ($page.Id -eq 'summary') { Start-UdpWizardRun; return }
    Show-UdpPage -Index ($w.Index + 1)
}

function Invoke-UdpBack {
    if (Test-UdpPageJustOpened) { return }
    Show-UdpPage -Index ($script:Wizard.Index - 1)
}

# ---------------------------------------------------------------- run

function New-UdpStepRow {
    param([string]$Id, [string]$Name)
    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness(0, 4, 0, 4)
    $col1 = New-Object System.Windows.Controls.ColumnDefinition
    $col1.Width = New-Object System.Windows.GridLength(28)
    $col2 = New-Object System.Windows.Controls.ColumnDefinition
    [void]$grid.ColumnDefinitions.Add($col1)
    [void]$grid.ColumnDefinitions.Add($col2)

    $glyph = New-Object System.Windows.Controls.TextBlock
    $glyph.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe MDL2 Assets')
    $glyph.FontSize = 14
    $glyph.VerticalAlignment = 'Center'
    $glyph.Text = $script:StatusGlyphs.Pending.Glyph
    $glyph.Foreground = New-UdpBrush $script:StatusGlyphs.Pending.Color

    $stack = New-Object System.Windows.Controls.StackPanel
    $label = New-UdpTextBlock -Text $Name -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
    $label.FontWeight = 'SemiBold'
    $message = New-UdpTextBlock -Text '' -Style 'Muted' -Margin (New-Object System.Windows.Thickness(0))
    [void]$stack.Children.Add($label)
    [void]$stack.Children.Add($message)

    [System.Windows.Controls.Grid]::SetColumn($stack, 1)
    [void]$grid.Children.Add($glyph)
    [void]$grid.Children.Add($stack)
    return [pscustomobject]@{ Id = $Id; Root = $grid; Glyph = $glyph; Message = $message }
}

# $Waiting: it is your turn, so the line under the name is blue instead of grey.
function Set-UdpStepRowState {
    param($Row, [string]$Status, [string]$Message, [switch]$Waiting)
    $style = $script:StatusGlyphs[$Status]
    if (-not $style) { $style = $script:StatusGlyphs.Pending }
    $Row.Glyph.Text = $style.Glyph
    $Row.Glyph.Foreground = New-UdpBrush $style.Color
    $Row.Message.Text = $Message
    $color = 'MutedBrush'
    if ($Waiting) { $color = 'AccentBrush' }
    $Row.Message.Foreground = [System.Windows.Application]::Current.FindResource($color)
}

# Shows what the run says about a step (Set-UdpStepState). While UDP works on something for longer, the
# line also has a clock, so you see that it is not stuck.
function Update-UdpStepRow {
    param($Row, $State)
    if (-not $State) { return }
    $text = [string]$State.Message
    if ($State.Status -eq 'Running' -and $text -and -not $State.Waiting) {
        $time = (Get-Date) - $State.Since
        if ($time.TotalSeconds -ge 10) { $text += ' ({0}:{1:00})' -f [math]::Floor($time.TotalMinutes), $time.Seconds }
    }
    Set-UdpStepRowState -Row $Row -Status $State.Status -Message $text -Waiting:([bool]$State.Waiting)
}

function Start-UdpWizardRun {
    $w = $script:Wizard
    $ctx = $w.Context
    $selection = $w.Selection
    $plan = @(Get-UdpRunPlan -Context $ctx -Selection $selection)
    $selection.Report = [bool](Get-UdpPageControl 'summary' 'ReportCheck').IsChecked

    $list = Get-UdpPageControl 'run' 'StepList'
    $list.Children.Clear()
    $w.StepRows = @{}
    $rows = @(@{ Id = 'restorepoint'; Name = 'System Restore point' }) + @($plan | ForEach-Object { @{ Id = $_.Id; Name = $_.Name } })
    foreach ($entry in $rows) {
        $row = New-UdpStepRow -Id $entry.Id -Name $entry.Name
        $w.StepRows[$entry.Id] = $row
        [void]$list.Children.Add($row.Root)
    }
    if ($ctx.DryRun) { (Get-UdpPageControl 'run' 'RunTitle').Text = 'Dry run in progress' }

    $w.Running = $true
    $w.Controls.RunProgress.Visibility = 'Visible'
    $w.Controls.RunProgress.Value = 0
    $w.Controls.LogExpander.IsExpanded = $true
    Write-UdpLog "Selection: $(ConvertTo-Json -InputObject $selection -Depth 4 -Compress)" -Level Detail
    if ($w.Continues -and -not $ctx.DryRun) { $selection.Continues = $w.Continues }

    Show-UdpPageById -Id 'run'
    $w.Runner = Start-UdpRunner -Context $ctx -Selection $selection
}

function Hide-UdpOverlay {
    $w = $script:Wizard
    $w.Controls.Overlay.Visibility = 'Collapsed'
    # The buttons go with their question, so a key that is held down cannot press one again.
    $w.Controls.OverlayButtons.Children.Clear()
    if ($w.LogWasExpanded) { $w.Controls.LogExpander.IsExpanded = $true }
    $w.LogWasExpanded = $false
}

function Complete-UdpRequest {
    param([string]$Answer)
    $sync = $script:Wizard.Context.Sync
    Hide-UdpOverlay
    if ($script:UdpGuide -and $sync.Request -and $script:UdpGuide.Guide.Id -eq $sync.Request.Id) { Close-UdpGuideWindow }
    # The step that asked reads what you ticked from the objects it sent (Request-UdpDecision).
    foreach ($box in $script:Wizard.ChoiceBoxes) { $box.Tag.Checked = [bool]$box.IsChecked }
    $script:Wizard.ChoiceBoxes = @()
    $sync.Response = $Answer
    [void]$sync.ResponseEvent.Set()
}

# One line of a list: a marker column (bullet or step number) and wrapped text with a hanging indent.
function New-UdpListItem {
    param([string]$Marker, [string]$Text)
    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness(4, 0, 0, 4)
    $markerColumn = New-Object System.Windows.Controls.ColumnDefinition
    $markerColumn.Width = New-Object System.Windows.GridLength(22)
    [void]$grid.ColumnDefinitions.Add($markerColumn)
    [void]$grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
    $markerBlock = New-UdpTextBlock -Text $Marker -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
    $markerBlock.Foreground = New-UdpBrush '#2563EB'
    $markerBlock.FontWeight = 'SemiBold'
    $textBlock = New-UdpTextBlock -Text $Text -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
    [System.Windows.Controls.Grid]::SetColumn($textBlock, 1)
    [void]$grid.Children.Add($markerBlock)
    [void]$grid.Children.Add($textBlock)
    return $grid
}

# Shows the guides written in the step files. They use a few simple markers:
#   "## Title" heading, "- item" bullet, "1. step" numbered step, "> text" highlighted note.
# Any other line is a paragraph; text without markers (questions, errors) shows as plain paragraphs.
function Add-UdpFormattedText {
    param($Panel, [string]$Text)
    $Panel.Children.Clear()
    foreach ($line in ($Text -split "`r?`n")) {
        $trimmed = $line.Trim()
        if ($trimmed -eq '') { continue }
        if ($trimmed.StartsWith('## ')) {
            $top = 10
            if ($Panel.Children.Count -eq 0) { $top = 0 }
            [void]$Panel.Children.Add((New-UdpTextBlock -Text $trimmed.Substring(3) -Style 'SectionTitle' -Margin (New-Object System.Windows.Thickness(0, $top, 0, 4))))
        }
        elseif ($trimmed.StartsWith('- ')) {
            [void]$Panel.Children.Add((New-UdpListItem -Marker ([string][char]0x2022) -Text $trimmed.Substring(2)))
        }
        elseif ($trimmed -match '^(\d+)\.\s+(.+)$') {
            [void]$Panel.Children.Add((New-UdpListItem -Marker "$($Matches[1])." -Text $Matches[2]))
        }
        elseif ($trimmed.StartsWith('> ')) {
            $box = New-Object System.Windows.Controls.Border
            $box.Style = [System.Windows.Application]::Current.FindResource('InfoBox')
            $box.Margin = New-Object System.Windows.Thickness(0, 10, 0, 2)
            $box.Child = New-UdpTextBlock -Text $trimmed.Substring(2) -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
            [void]$Panel.Children.Add($box)
        }
        else {
            [void]$Panel.Children.Add((New-UdpTextBlock -Text $trimmed -Style 'Body'))
        }
    }
}

# The buttons of a question, the main one last.
function Add-UdpRequestButtons {
    param([Parameter(Mandatory)]$Panel, [object[]]$Buttons)
    $Panel.Children.Clear()
    $ordered = @($Buttons | Where-Object { -not $_.Primary }) + @($Buttons | Where-Object { $_.Primary })
    foreach ($definition in $ordered) {
        $button = New-Object System.Windows.Controls.Button
        $button.Content = $definition.Label
        $button.Tag = $definition.Id
        $styleName = 'SecondaryButton'
        if ($definition.Primary) { $styleName = 'PrimaryButton' }
        $button.Style = [System.Windows.Application]::Current.FindResource($styleName)
        $button.Add_Click({ Complete-UdpRequest -Answer ([string]$this.Tag) })
        [void]$Panel.Children.Add($button)
    }
}

function Show-UdpRequest {
    param($Request)
    $w = $script:Wizard
    $w.ShownRequestId = $Request.Id
    $w.ChoiceBoxes = @()

    # Shown next to the window you work in (GuideWindow.ps1).
    if ($Request.Beside) { return }

    if ($Request.Kind -eq 'PickFile') {
        $dialog = New-Object Microsoft.Win32.OpenFileDialog
        $dialog.Title = $Request.Title
        if ($Request.FileFilter) { $dialog.Filter = $Request.FileFilter }
        $dialog.InitialDirectory = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
        $answer = ''
        if ($dialog.ShowDialog($w.Window)) { $answer = $dialog.FileName }
        Complete-UdpRequest -Answer $answer
        return
    }
    Show-UdpOverlay -Request $Request
}

# Shows a guide or question inside UDP's own window.
function Show-UdpOverlay {
    param([Parameter(Mandatory)]$Request)
    $w = $script:Wizard
    $c = $w.Controls

    # Fold the log away while a guide or question is shown, so it has room; it comes back afterwards.
    $w.LogWasExpanded = [bool]$c.LogExpander.IsExpanded
    $c.LogExpander.IsExpanded = $false
    $c.OverlayTitle.Text = $Request.Title
    Add-UdpFormattedText -Panel $c.OverlayBody -Text $Request.Body
    foreach ($choice in $Request.Choices) {
        $box = New-UdpChoiceBox -Name $choice.Name -Description $choice.Description -Checked ([bool]$choice.Checked)
        $box.Tag = $choice
        $w.ChoiceBoxes += $box
        [void]$c.OverlayBody.Children.Add($box)
    }
    $c.OverlayHint.Text = ''
    if ($Request.Kind -eq 'Briefing') { $c.OverlayHint.Text = 'No need to remember this: the instructions stay on screen, in a blue window on the right.' }
    $c.OverlayScroll.ScrollToTop()
    Add-UdpRequestButtons -Panel $c.OverlayButtons -Buttons $Request.Buttons
    $c.Overlay.Visibility = 'Visible'
    Show-UdpWindowInFront -Window $w.Window
}

# Brings UDP's window in front when you need to see it (a guide, a question, a tool just closed):
# restores it if it was minimized and puts it above other windows. Activate() alone is often
# ignored by Windows while another program has the focus, and never restores a minimized window.
# $Stay: it stays above the others.
function Show-UdpWindowInFront {
    param($Window, [switch]$Stay)
    if (-not $Window) { return }
    if ($Window.WindowState -eq 'Minimized') { $Window.WindowState = 'Normal' }
    $Window.Topmost = $false
    $Window.Topmost = $true
    $Window.Topmost = [bool]$Stay
    [void]$Window.Activate()
}

function Show-UdpFinishPage {
    $w = $script:Wizard
    $ctx = $w.Context
    $sync = $ctx.Sync
    $results = @($sync.Results)

    $panel = Get-UdpPageControl 'finish' 'ResultsPanel'
    $panel.Children.Clear()
    foreach ($result in $results) {
        $row = New-UdpStepRow -Id $result.Id -Name $result.Name
        Set-UdpStepRowState -Row $row -Status $result.Status -Message "$($result.Status): $($result.Message)"
        [void]$panel.Children.Add($row.Root)
    }
    if ($sync.FatalError) {
        [void]$panel.Children.Add((New-UdpTextBlock -Text "The run stopped because of an unexpected error: $($sync.FatalError)" -Style 'Body'))
    }

    $failed = @($results | Where-Object { $_.Status -eq 'Failed' }).Count
    $partial = @($results | Where-Object { $_.Status -eq 'Partial' }).Count
    $title = Get-UdpPageControl 'finish' 'FinishTitle'
    $subtitle = Get-UdpPageControl 'finish' 'FinishSubtitle'
    if ($ctx.DryRun) {
        $title.Text = 'Dry run finished'
        $subtitle.Text = 'Nothing was changed. The log shows every action UDP would have taken.'
        (Get-UdpPageControl 'finish' 'RebootPanel').Visibility = 'Collapsed'
    }
    elseif ($failed -gt 0 -or $sync.FatalError) {
        $title.Text = 'Finished with problems'
        $subtitle.Text = "$failed step(s) failed. The log has the details. The restore point lets you undo everything if needed."
    }
    elseif ($partial -gt 0) {
        $title.Text = 'Finished, with something to check'
        $subtitle.Text = 'Every selected step has finished, but not everything in it worked. See the orange step below.'
    }
    else {
        $title.Text = 'All done'
        $subtitle.Text = 'Every selected step has finished.'
    }
    (Get-UdpPageControl 'finish' 'LogPathText').Text = $ctx.LogFile
    if ($sync.ReportScheduled) { (Get-UdpPageControl 'finish' 'ReportNote').Visibility = 'Visible' }
    if ($sync.RestoreLost) {
        (Get-UdpPageControl 'finish' 'RestoreLostText').Text = 'Windows has already deleted the restore point of this run, probably because its room was full. This PC cannot be put back in one step any more. Single parts can still be undone: open UDP again later and click "Restore this PC".'
        (Get-UdpPageControl 'finish' 'RestoreLostBox').Visibility = 'Visible'
    }
    $empty = @($sync.EmptyApps | Where-Object { $_ })
    if ($sync.Uninstalled -gt 0 -or $empty.Count -gt 0) {
        $line = Get-UdpPageControl 'finish' 'UninstalledText'
        # Counted by name, like the first page and "Put apps back": the widgets are one app there.
        # Win11Debloat counts every part, so the parts are named: the two numbers then add up.
        $names = @($sync.UninstalledNames | Where-Object { $_ } | Group-Object | Sort-Object -Property Name | ForEach-Object { if ($_.Count -gt 1) { "$($_.Name) ($($_.Count) parts)" } else { $_.Name } })
        $count = $names.Count
        if ($count -eq 0) { $count = $sync.Uninstalled }
        $line.Text = "$count apps were uninstalled. UDP noted them, so you can put them back"
        if ($count -eq 1) { $line.Text = '1 app was uninstalled. UDP noted it, so you can put it back' }
        if ($names.Count -gt 25) { $names = @($names | Select-Object -First 25) + "and $($count - 25) more" }
        if ($names.Count -gt 0) { $line.Text += ": $($names -join ', ')" }
        $line.Text += '.'
        if ($sync.Uninstalled -eq 0) { $line.Text = '' }
        if ($empty.Count -gt 0) { $line.Text = "$($line.Text) Also removed: $($empty -join ', '), only an empty leftover in Windows, so there is nothing to put back.".Trim() }
        $line.Visibility = 'Visible'
    }

    $w.Controls.RunProgress.Visibility = 'Collapsed'
    # Collapse the log so the results and the restart buttons are visible without scrolling.
    $w.Controls.LogExpander.IsExpanded = $false
    $w.Controls.FooterStatus.Text = 'Finished'
    $w.Controls.CancelButton.Content = 'Close'
    Show-UdpPageById -Id 'finish'
}

# Called by the DispatcherTimer: moves log lines to the panel and mirrors the runner's state.
function Update-UdpFromSync {
    $w = $script:Wizard
    $c = $w.Controls
    $sync = $w.Context.Sync

    $item = $null
    $count = 0
    $builder = New-Object System.Text.StringBuilder
    while ($count -lt 500 -and $sync.LogQueue.TryDequeue([ref]$item)) {
        [void]$builder.AppendLine($item.Text)
        $count++
    }
    if ($builder.Length -gt 0) {
        if ($c.LogBox.Text.Length -gt 400000) { $c.LogBox.Text = $c.LogBox.Text.Substring(200000) }
        $c.LogBox.AppendText($builder.ToString())
        $c.LogBox.ScrollToEnd()
    }

    if ($w.InternetWatch -and $w.InternetWatch.Shared.Online -and -not $w.Running) { Complete-UdpInternetWatch }
    if ($w.AppWatch -and $w.AppWatch.Shared.Done) { Complete-UdpAppWatch }
    Update-UdpGuide

    if (-not $w.Running) { return }

    # A tool you worked in was just closed: show UDP again, so you see what comes next.
    if ($sync.BringToFront) {
        $sync.BringToFront = $false
        Show-UdpWindowInFront -Window $w.Window
    }

    $c.RunProgress.Value = $sync.Progress
    $current = [string]$sync.CurrentStep
    (Get-UdpPageControl 'run' 'CurrentStepText').Text = $current
    if ($w.CloseWhenDone) { $c.FooterStatus.Text = "Closing after this step: $current" } else { $c.FooterStatus.Text = "Running: $current" }
    foreach ($id in @($w.StepRows.Keys)) { Update-UdpStepRow -Row $w.StepRows[$id] -State $sync.StepStates[$id] }

    # What the step is doing right now: a download's progress, or a tool that does not react.
    $activity = $sync.Activity
    $box = Get-UdpPageControl 'run' 'ActivityBox'
    if ($activity) {
        (Get-UdpPageControl 'run' 'ActivityText').Text = $activity.Text
        $bar = Get-UdpPageControl 'run' 'ActivityProgress'
        if ($activity.Percent -ge 0) { $bar.Value = $activity.Percent; $bar.Visibility = 'Visible' } else { $bar.Visibility = 'Collapsed' }
        $button = Get-UdpPageControl 'run' 'ActivityButton'
        if ($activity.Button) { $button.Content = $activity.Button; $button.Tag = $activity.Id; $button.Visibility = 'Visible' } else { $button.Visibility = 'Collapsed' }
        $box.Visibility = 'Visible'
    }
    else { $box.Visibility = 'Collapsed' }

    $request = $sync.Request
    if ($request -and $request.Id -ne $w.ShownRequestId) { Show-UdpRequest -Request $request }
    # The run has answered its question itself (Request-UdpDecision -Until).
    if (-not $request -and $c.Overlay.Visibility -eq 'Visible') { Hide-UdpOverlay }

    if ($sync.Finished) {
        $w.Running = $false
        Update-UdpFromSync
        if ($w.CloseWhenDone) { $w.Window.Close() } else { Show-UdpFinishPage }
    }
}

# ---------------------------------------------------------------- window

# Builds the window and wires every event. Returns the window without showing it.
function Initialize-UdpWizard {
    param([Parameter(Mandatory)][hashtable]$Context)

    $root = $Context.Root
    Initialize-UdpApplication -Root $root
    $window = Import-UdpXaml -Path (Join-Path $root 'ui\MainWindow.xaml')

    $controls = @{}
    foreach ($name in 'NavList', 'VersionText', 'PageHost', 'Overlay', 'OverlayTitle', 'OverlayBody', 'OverlayScroll', 'OverlayButtons', 'OverlayHint',
        'LogExpander', 'LogBox', 'FooterStatus', 'RunProgress', 'CancelButton', 'BackButton', 'NextButton') {
        $controls[$name] = $window.FindName($name)
    }
    $controls.VersionText.Text = "Version $($Context.Config.project.version)"
    Set-UdpWindowFit -Window $window

    Set-UdpWindowLogo -Window $window -Image $window.FindName('SidebarLogo') -Root $root

    $pageDefinitions = @(
        @{ Id = 'welcome'; Title = 'Welcome'; File = 'Welcome.xaml'; Visible = { $true } }
        @{ Id = 'win11debloat'; Title = 'Win11Debloat'; File = 'Win11Debloat.xaml'; Visible = { $true } }
        @{ Id = 'shutup10'; Title = 'O&O ShutUp10++'; File = 'ShutUp10.xaml'; Visible = { $true } }
        @{ Id = 'bcu'; Title = 'Bulk Crap Uninstaller'; File = 'Bcu.xaml'; Visible = { $true } }
        @{ Id = 'browser'; Title = 'Browser'; File = 'Browser.xaml'; Visible = { $true } }
        @{ Id = 'edge'; Title = 'Edge removal'; File = 'EdgeRemoval.xaml'; Visible = { $true } }
        @{ Id = 'nvcleanstall'; Title = 'NVCleanstall'; File = 'NVCleanstall.xaml'; Visible = { [bool]$script:Wizard.Context.System.NvidiaGpu } }
        @{ Id = 'autoruns'; Title = 'Autoruns'; File = 'Autoruns.xaml'; Visible = { $true } }
        @{ Id = 'summary'; Title = 'Summary'; File = 'Summary.xaml'; Visible = { $true } }
        @{ Id = 'run'; Title = 'Run'; File = 'Run.xaml'; Visible = { $true } }
        @{ Id = 'finish'; Title = 'Finish'; File = 'Finish.xaml'; Visible = { $true } }
    )
    $pages = @()
    foreach ($definition in $pageDefinitions) {
        $pages += [pscustomobject]@{
            Id      = $definition.Id
            Title   = $definition.Title
            Visible = $definition.Visible
            Root    = Import-UdpXaml -Path (Join-Path $root "ui\Pages\$($definition.File)")
        }
    }

    $script:Wizard = @{
        Context        = $Context
        Window         = $window
        Controls       = $controls
        Pages          = $pages
        Index          = 0
        Selection      = $null
        Runner         = $null
        Running        = $false
        StepRows       = @{}
        ShownRequestId = $null
        PageWatch      = $null
        Continues      = $null
        CloseWhenDone  = $false
        ChoiceBoxes    = @()
        CanStart       = $true
        WantedTicks    = @{}
        InternetWatch  = $null
        AppWatch       = $null
        GuideId        = $null
    }

    Initialize-UdpWelcomePage
    # Each tool page has the Id of its step.
    foreach ($step in Get-UdpStepCatalog) { Update-UdpToolAvailability -StepId $step.Id }
    Initialize-UdpWin11DebloatPage
    Initialize-UdpShutUp10Page
    Initialize-UdpBcuPage
    Initialize-UdpBrowserPage
    Initialize-UdpEdgePage
    Initialize-UdpNVCleanstallPage

    $controls.NextButton.Add_Click({ Invoke-UdpNext })
    $controls.BackButton.Add_Click({ Invoke-UdpBack })
    $controls.CancelButton.Add_Click({ $script:Wizard.Window.Close() })
    (Get-UdpPageControl 'run' 'ActivityButton').Add_Click({ $script:Wizard.Context.Sync.ActivityClicked = [string]$this.Tag })
    (Get-UdpPageControl 'run' 'GuideButton').Add_Click({ Show-UdpGuideAgain })

    (Get-UdpPageControl 'finish' 'OpenLogButton').Add_Click({ Open-UdpLogFolder })
    $window.FindName('LogsButton').Add_Click({ Open-UdpLogFolder })
    (Get-UdpPageControl 'finish' 'RebootLaterButton').Add_Click({ $script:Wizard.Window.Close() })
    (Get-UdpPageControl 'finish' 'RebootNowButton').Add_Click({
            $answer = [System.Windows.MessageBox]::Show('Restart Windows now? Save your work in other programs first.', 'UDP', 'YesNo', 'Question')
            if ($answer -ne 'Yes') { return }
            Write-UdpLog 'Restart requested by the user.' -Level Info
            Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\shutdown.exe') -ArgumentList '/r /t 10 /c "UDP: restarting to finish. Run shutdown /a to cancel."' -WindowStyle Hidden
            $script:Wizard.Window.Close()
        })

    $window.Add_Closing({
            param($sender, $eventArgs)
            $w = $script:Wizard
            if (-not $w.Running) { return }
            if ($w.CloseWhenDone) {
                $answer = [System.Windows.MessageBox]::Show('UDP is still finishing the current step. Close it right now anyway? The step is then cut off in the middle.', 'UDP', 'YesNo', 'Warning', 'No')
                if ($answer -ne 'Yes' -and $w.Running) { $eventArgs.Cancel = $true }
                return
            }
            $answer = [System.Windows.MessageBox]::Show("Stop UDP after the current step ($($w.Context.Sync.CurrentStep))?`r`n`r`nUDP lets this step finish, cleans up and then closes by itself. If a tool's window is open, close it when you are done with it. The steps that are left are not run.", 'UDP', 'YesNo', 'Question')
            # The run can have finished while the question was on screen: "No" then leaves the results open.
            if (-not $w.Running) { $eventArgs.Cancel = ($answer -ne 'Yes'); return }
            $eventArgs.Cancel = $true
            if ($answer -ne 'Yes') { return }
            $w.CloseWhenDone = $true
            $w.Context.Sync.Aborted = $true
            if ($w.Context.Sync.Request) { Complete-UdpRequest -Answer 'abort' }
        })

    # Once, when the window is first drawn: close the "UDP is starting" window and log how long UDP
    # took to show its own (moments noted by UDP.ps1).
    $window.Add_ContentRendered({
            $timing = $script:Wizard.Context.Timing
            if ($timing -and -not $timing.Shown) {
                $timing.Shown = [DateTime]::Now
                Write-UdpLog (Get-UdpStartupTimingText -Timing $timing) -Level Detail
            }
            Close-UdpSplash -Context $script:Wizard.Context
            if (-not $script:Wizard.ContinueAsked) {
                $script:Wizard.ContinueAsked = $true
                # Not before the window is on screen: it would make UDP open more slowly.
                Start-UdpAppWatch
                Request-UdpContinue
            }
        })

    Show-UdpPage -Index 0
    return $window
}

function Show-UdpWizard {
    param([Parameter(Mandatory)][hashtable]$Context)

    $window = Initialize-UdpWizard -Context $Context

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $timer.Add_Tick({ Update-UdpFromSync })
    $timer.Start()
    Start-UdpShowListener -Window $window -Context $Context
    if (-not $Context.System.Internet) { Start-UdpInternetWatch }

    [void]$window.ShowDialog()
    $timer.Stop()
    Close-UdpGuideWindow
    Stop-UdpInternetWatch
    Stop-UdpBackground -Job $script:Wizard.AppWatch

    if ($script:Wizard.Runner) {
        $runner = $script:Wizard.Runner
        if (-not $runner.Handle.IsCompleted) {
            Write-UdpLog 'Window closed while a step was running; the run was stopped.' -Level Warning
            try { [void]$runner.PowerShell.BeginStop($null, $null) } catch { }
        }
        else {
            $runner.PowerShell.Dispose()
            $runner.Runspace.Dispose()
        }
    }
}
