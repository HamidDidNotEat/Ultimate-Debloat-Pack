# The wizard window: its pages one after another, opening and closing. What is on the pages is in
# WizardPages.ps1, the run in WizardRun.ps1, and what all windows share in Window.ps1. All UI work happens on
# this thread; the background runner talks to it only through $Context.Sync (see src\Core\Runner.ps1), which a
# DispatcherTimer reads several times a second.

$script:Wizard = $null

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
            # Without the tick at the end of the page, Next says what is missing (Update-UdpAgreeHint).
            $c.NextButton.IsEnabled = [bool]$w.Context.System.IsSupportedOS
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
        'welcome' {
            if ((Get-UdpPageControl 'welcome' 'AgreeCheck').IsChecked) { return $true }
            Update-UdpAgreeHint -Show
            return $false
        }
        'shutup10' {
            if (-not (Get-UdpPageControl 'shutup10' 'EnableCheck').IsChecked -or -not (Get-UdpPageControl 'shutup10' 'ModeSilent').IsChecked) { return $true }
            if ((Read-UdpShutUp10Config -Path (Get-UdpShutUp10ConfigPath -Context $script:Wizard.Context)).Problem) {
                Show-UdpMessage -Text 'Please choose your settings file first, or let UDP open ShutUp10++ so you can choose the settings yourself.'
                return $false
            }
        }
        'edge' {
            $warning = Get-UdpPageControl 'edge' 'NoBrowserWarning'
            if ($warning.Visibility -eq 'Visible' -and -not (Get-UdpPageControl 'edge' 'ConfirmNoBrowserCheck').IsChecked) {
                Show-UdpMessage -Text 'Please confirm that you want to remove Edge without another browser, untick Edge removal, or go back and enable the browser step.' -Icon 'Warning'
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
        ContinueAsked  = $false
        CloseWhenDone  = $false
        AskingToClose  = $false
        ChoiceBoxes    = @()
        CanStart       = $true
        WantedTicks    = @{}
        PcWatch        = $null
        AppWatch       = $null
        Cleanup        = $null
        GuideId        = $null
        ReportAction   = ''
        ExtensionTicks = @{}
        ShownBrowser   = ''
        ShownActivity  = $null
        LogLength      = 0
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
    (Get-UdpPageControl 'finish' 'RealRunButton').Add_Click({ Start-UdpRealRun })
    (Get-UdpPageControl 'finish' 'RebootNowButton').Add_Click({
            if (-not (Request-UdpYesNo -Text 'Restart Windows now? Save your work in other programs first.')) { return }
            Write-UdpLog 'Restart requested by the user.' -Level Info
            Invoke-UdpClick -Problem 'This PC could not be restarted. Please restart it in the Start menu.' -Action {
                Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\shutdown.exe') -ArgumentList '/r /t 10 /c "UDP: restarting to finish. Run shutdown /a to cancel."' -WindowStyle Hidden -ErrorAction Stop
                $script:Wizard.Window.Close()
            }
        })

    $window.Add_Closing({
            param($sender, $eventArgs)
            $w = $script:Wizard
            if (-not $w.Running) { return }
            if ($w.CloseWhenDone) {
                $w.AskingToClose = $true
                $now = Request-UdpYesNo -Text 'UDP is still finishing the current step. Close it right now anyway? UDP then ends the tool that is working, in the middle of what it does.' -Icon 'Warning' -Default 'No'
                $w.AskingToClose = $false
                if (-not $w.Running) { return }
                $eventArgs.Cancel = -not $now
                # The run sees that and ends the tool (Invoke-UdpProcess); Show-UdpWizard waits for it.
                if ($now) { $w.Context.Sync.StopNow = $true }
                return
            }
            $stop = Request-UdpYesNo -Text "Stop UDP after the current step ($($w.Context.Sync.CurrentStep))?`r`n`r`nUDP lets this step finish, cleans up and then closes by itself. If a tool's window is open, close it when you are done with it. The steps that are left are not run."
            # The run can have finished while the question was on screen: "No" then leaves the results open.
            if (-not $w.Running) { $eventArgs.Cancel = -not $stop; return }
            $eventArgs.Cancel = $true
            if (-not $stop) { return }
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
    $w = $script:Wizard

    $timer = New-UdpTimer -Milliseconds 200 -Action { Update-UdpFromSync }
    $timer.Start()
    Start-UdpShowListener -Window $window -Context $Context
    if (-not ($Context.System.Internet -and $Context.System.Winget)) { Start-UdpPcWatch }

    [void]$window.ShowDialog()
    $timer.Stop()
    Close-UdpGuideWindow
    Stop-UdpPcWatch
    foreach ($job in $w.AppWatch, $w.Cleanup) { if ($job) { [void](Stop-UdpBackground -Job $job) } }

    # A run that is cut off needs a moment to end its tool, and its files go next.
    if ($w.Runner -and -not (Close-UdpBackground -Job $w.Runner)) { Write-UdpLog 'The run did not end in time.' -Level Warning }
}
