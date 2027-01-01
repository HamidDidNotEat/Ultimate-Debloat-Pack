# The "Put apps back" window, opened from the welcome page. It lists the apps that were uninstalled
# and common ones that are not on this PC, and installs the ticked ones again. The installing happens
# on a background thread (Invoke-UdpPutBack in src\Core\PutBack.ps1) with a Sync of its own, which a
# timer reads several times a second.

$script:UdpPutBack = $null

function New-UdpPutBackWindow {
    param([Parameter(Mandatory)][hashtable]$Context)

    $window = Import-UdpXaml -Path (Join-Path $Context.Root 'ui\PutBack.xaml')
    $controls = @{}
    foreach ($name in 'Logo', 'TitleText', 'Subtitle', 'StatusText', 'CloseButton', 'ListButton', 'PutBackButton', 'ActivityBox', 'ActivityText',
        'ActivityProgress', 'ActivityButton', 'FindPanel', 'FindBox', 'Scroll', 'WarningBox', 'WarningText', 'WarningButton', 'WaitBox', 'ListPanel',
        'RemovedCard', 'RemovedNote', 'RemovedList', 'KnownCard', 'KnownList', 'MoreButton', 'RunCard', 'RunList') {
        $controls[$name] = $window.FindName($name)
    }
    Set-UdpWindowLogo -Window $window -Image $controls.Logo -Root $Context.Root
    Set-UdpWindowFit -Window $window

    $timer = New-UdpTimer -Milliseconds 200 -Action { Update-UdpPutBackWindow }

    # Mode: wait (UDP is still looking at the PC), list, run, done.
    # Rows: the rows of the list. StepRows: the ones shown while the apps are installed.
    $script:UdpPutBack = @{
        Context = $Context; Window = $window; Controls = $controls; Timer = $timer; Mode = 'wait'
        Rows = @(); StepRows = @{}; Job = $null; Ending = $null; Sync = $null; CloseWhenDone = $false; AskingToClose = $false; Problem = ''; Offline = $false
        Step = ''; Watch = $null
    }

    $controls.CloseButton.Add_Click({ $script:UdpPutBack.Window.Close() })
    $controls.PutBackButton.Add_Click({ Start-UdpPutBack })
    $controls.ListButton.Add_Click({ Show-UdpPutBackList })
    $controls.FindBox.Add_TextChanged({ Update-UdpPutBackFind })
    $controls.MoreButton.Add_Click({ $script:UdpPutBack.ShowAll = $true; Update-UdpPutBackFind })
    $controls.WarningButton.Add_Click({ Open-UdpPutBackPage -Address ($script:UdpPutBack.Context.Config.apps.storePages.product -f '9NBLGGH4NNS1') })
    $controls.ActivityButton.Add_Click({ $script:UdpPutBack.Sync.ActivityClicked = [string]$this.Tag })
    $window.Add_Closing({ param($sender, $eventArgs) $eventArgs.Cancel = -not (Test-UdpPutBackCanClose) })
    return $window
}

# Opening a page can fail, for example without a browser: that is said, and changes nothing else.
function Open-UdpPutBackPage {
    param([string]$Address)
    Invoke-UdpClick -Problem "Windows could not open this page: $Address" -Action { Open-UdpPage -Address $Address }
}

function New-UdpPageButton {
    param([Parameter(Mandatory)]$Way, [double]$Left = 0)
    $button = New-Object System.Windows.Controls.Button
    $button.Style = [System.Windows.Application]::Current.FindResource('SecondaryButton')
    $button.Content = $Way.PageLabel
    $button.Tag = $Way.Page
    $button.FontSize = 12
    $button.Padding = New-Object System.Windows.Thickness(10, 3, 10, 3)
    $button.Margin = New-Object System.Windows.Thickness($Left, 3, 0, 5)
    $button.HorizontalAlignment = 'Left'
    $button.Add_Click({ Open-UdpPutBackPage -Address ([string]$this.Tag) })
    return $button
}

# One app: its name and a line about it. With a tick box when UDP can install it, otherwise with a
# button that opens its page.
function New-UdpPutBackRow {
    param([Parameter(Mandatory)]$Item)
    $none = New-Object System.Windows.Thickness(0)
    $text = New-Object System.Windows.Controls.StackPanel
    $name = New-UdpTextBlock -Text $Item.Name -Style 'Body' -Margin $none
    $name.FontWeight = 'SemiBold'
    [void]$text.Children.Add($name)
    if ($Item.Text) { [void]$text.Children.Add((New-UdpTextBlock -Text $Item.Text -Style 'Muted' -Margin $none)) }

    $check = $null
    if ($Item.Way.Method -eq 'page') {
        $text.Margin = New-Object System.Windows.Thickness(20, 4, 0, 4)
        if ($Item.Way.Page) { [void]$text.Children.Add((New-UdpPageButton -Way $Item.Way)) }
        $root = $text
    }
    else {
        $check = New-Object System.Windows.Controls.CheckBox
        $check.Content = $text
        $check.VerticalContentAlignment = 'Top'
        $check.Margin = New-Object System.Windows.Thickness(0, 4, 0, 4)
        [System.Windows.Automation.AutomationProperties]::SetName($check, $Item.Name)
        $check.Add_Checked({ Update-UdpPutBackButton })
        $check.Add_Unchecked({ Update-UdpPutBackButton })
        $root = $check
    }
    return [pscustomobject]@{ Item = $Item; Root = $root; Check = $check }
}

function Show-UdpPutBackList {
    $p = $script:UdpPutBack
    $c = $p.Controls
    $p.Mode = 'list'
    $p.ShowAll = $false
    $p.Problem = ''
    $items = @()
    try { $items = @(Get-UdpPutBackItems -Context $p.Context) }
    catch {
        $p.Problem = "UDP could not read its list of apps: $($_.Exception.Message)"
        Write-UdpLog ($_ | Out-String).Trim() -Level Error
    }
    $p.Rows = @($items | ForEach-Object { New-UdpPutBackRow -Item $_ })

    foreach ($list in @(@($c.RemovedList, $false), @($c.KnownList, $true))) {
        $list[0].Children.Clear()
        foreach ($row in $p.Rows) { if ($row.Item.Known -eq $list[1]) { [void]$list[0].Children.Add($row.Root) } }
    }
    $c.RemovedNote.Text = 'An app comes back like new: its settings, and files that were only kept inside it, are not restored.'
    if ($c.RemovedList.Children.Count -eq 0) { $c.RemovedNote.Text = 'Nothing yet. From now on, UDP notes here what gets uninstalled, by its own tools or in another way.' }

    $c.TitleText.Text = 'Put apps back'
    $c.Subtitle.Text = 'Tick what you want back. UDP installs it again from its official source.'
    $c.FindBox.Text = ''
    # A few rows are found without help.
    if ($p.Rows.Count -gt 8) { $c.FindPanel.Visibility = 'Visible' } else { $c.FindPanel.Visibility = 'Collapsed' }
    foreach ($name in 'WaitBox', 'RunCard', 'ActivityBox', 'ListButton') { $c[$name].Visibility = 'Collapsed' }
    $c.ListPanel.Visibility = 'Visible'
    $c.PutBackButton.Visibility = 'Visible'
    $c.Scroll.ScrollToTop()
    Update-UdpPutBackFind
    Update-UdpPutBackButton
}

# Shows only the apps whose name or text has what was typed. The less common ones appear after "Show
# all apps" or in a search.
function Update-UdpPutBackFind {
    $p = $script:UdpPutBack
    $c = $p.Controls
    $find = $c.FindBox.Text.Trim()
    $seen = @{ $false = 0; $true = 0 }
    foreach ($row in $p.Rows) {
        $wanted = -not $row.Item.More -or $p.ShowAll -or $find
        $fits = $wanted -and (-not $find -or "$($row.Item.Name) $($row.Item.Text)".IndexOf($find, [StringComparison]::CurrentCultureIgnoreCase) -ge 0)
        if ($fits) { $row.Root.Visibility = 'Visible'; $seen[[bool]$row.Item.Known]++ } else { $row.Root.Visibility = 'Collapsed' }
    }
    $more = @($p.Rows | Where-Object { $_.Item.More }).Count
    $c.MoreButton.Content = "Show all apps ($more more)"
    if ($more -gt 0 -and -not $p.ShowAll -and -not $find) { $c.MoreButton.Visibility = 'Visible' } else { $c.MoreButton.Visibility = 'Collapsed' }
    # The first card also says when there is nothing in it, but not in the middle of a search.
    if ($seen[$false] -gt 0 -or -not $find) { $c.RemovedCard.Visibility = 'Visible' } else { $c.RemovedCard.Visibility = 'Collapsed' }
    if ($seen[$true] -gt 0) { $c.KnownCard.Visibility = 'Visible' } else { $c.KnownCard.Visibility = 'Collapsed' }
}

# The ticked apps, also the ones a search hides right now.
function Get-UdpPutBackChoice {
    return @($script:UdpPutBack.Rows | Where-Object { $_.Check -and $_.Check.IsChecked } | ForEach-Object { $_.Item })
}

function Update-UdpPutBackButton {
    $p = $script:UdpPutBack
    $c = $p.Controls
    if ($p.Mode -ne 'list') { return }
    $chosen = @(Get-UdpPutBackChoice)
    $c.PutBackButton.Content = 'Put back'
    if ($chosen.Count -eq 1) { $c.PutBackButton.Content = 'Put back 1 app' }
    elseif ($chosen.Count -gt 1) { $c.PutBackButton.Content = "Put back $($chosen.Count) apps" }
    $p.Offline = -not $p.Context.System.Internet
    $c.PutBackButton.IsEnabled = ($chosen.Count -gt 0 -and -not $p.Offline)
    $c.StatusText.Text = ''
    if ($p.Context.DryRun) { $c.StatusText.Text = 'Dry run: nothing will be installed.' }

    $warning = $p.Problem
    $c.WarningButton.Visibility = 'Collapsed'
    if ($warning) { }
    elseif ($p.Offline) { $warning = 'This PC is not online. UDP needs the internet to put apps back.' }
    elseif (-not $p.Context.System.Winget) {
        $warning = 'winget is missing on this PC or too old, and UDP needs it to install most apps by itself. Get "App Installer" from the Microsoft Store, then close this window and open it again.'
        $c.WarningButton.Visibility = 'Visible'
    }
    $c.WarningText.Text = $warning
    if ($warning) { $c.WarningBox.Visibility = 'Visible' } else { $c.WarningBox.Visibility = 'Collapsed' }
}

function Start-UdpPutBack {
    $p = $script:UdpPutBack
    $c = $p.Controls
    $chosen = @(Get-UdpPutBackChoice)
    if ($p.Mode -ne 'list' -or $p.Offline -or $chosen.Count -eq 0) { return }
    # The connection can be gone since UDP was opened.
    if (-not (Test-UdpNetwork)) { Show-UdpMessage -Text 'This PC is not connected to the internet right now. Connect it, then try again.' -Icon 'Warning'; return }

    $p.Mode = 'run'
    $p.Step = ''
    $p.StepRows = @{}
    $c.RunList.Children.Clear()
    foreach ($item in $chosen) {
        $row = New-UdpStepRow -Id $item.Key -Name $item.Name
        $p.StepRows[$item.Key] = $row
        [void]$c.RunList.Children.Add($row.Root)
    }
    foreach ($name in 'ListPanel', 'FindPanel', 'WarningBox', 'PutBackButton') { $c[$name].Visibility = 'Collapsed' }
    $c.RunCard.Visibility = 'Visible'
    $c.TitleText.Text = 'Putting apps back'
    $c.Subtitle.Text = 'You can keep using the PC. Some apps open a window of their own while they are installed.'
    $c.Scroll.ScrollToTop()

    # The same log, but questions, progress and "stop" of its own.
    $worker = $p.Context.Clone()
    $p.Sync = New-UdpSync
    $p.Sync.LogQueue = $p.Context.Sync.LogQueue
    $worker.Sync = $p.Sync
    Write-UdpLog "Chosen to put back: $(($chosen | ForEach-Object { $_.Name }) -join ', ')" -Level Step
    $p.Job = Start-UdpBackground -Context $worker -Function 'Invoke-UdpPutBack' -Parameters @{ Items = $chosen }
}

# Called by the timer.
function Update-UdpPutBackWindow {
    $p = $script:UdpPutBack
    $c = $p.Controls
    if ($p.Mode -eq 'wait') {
        if (-not $p.Context.Sync.LookingAtApps) { Show-UdpPutBackList }
        return
    }
    if ($p.Mode -eq 'list') {
        # The PC came online meanwhile.
        if ($p.Offline -and $p.Context.System.Internet) { Update-UdpPutBackButton }
        return
    }
    if ($p.Mode -ne 'run') { return }

    foreach ($key in @($p.StepRows.Keys)) { Update-UdpStepRow -Row $p.StepRows[$key] -State $p.Sync.StepStates[$key] }
    # Large apps take a while without saying how far they are, so UDP says how long it has been.
    if ($p.Step -ne $p.Sync.CurrentStep) { $p.Step = $p.Sync.CurrentStep; $p.Watch = [System.Diagnostics.Stopwatch]::StartNew() }
    $status = "Now: $($p.Step)"
    if ($p.CloseWhenDone) { $status = "Closing after $($p.Step)" }
    if ($p.Watch -and $p.Watch.Elapsed.TotalMinutes -ge 1) { $status += ", $([int][math]::Floor($p.Watch.Elapsed.TotalMinutes)) min so far" }
    $c.StatusText.Text = $status

    $activity = $p.Sync.Activity
    if ($activity) {
        $c.ActivityText.Text = $activity.Text
        $c.ActivityProgress.IsIndeterminate = ($activity.Percent -lt 0)
        if ($activity.Percent -ge 0) { $c.ActivityProgress.Value = $activity.Percent }
        if ($activity.Button) { $c.ActivityButton.Content = $activity.Button; $c.ActivityButton.Tag = $activity.Id; $c.ActivityButton.Visibility = 'Visible' }
        else { $c.ActivityButton.Visibility = 'Collapsed' }
        $c.ActivityBox.Visibility = 'Visible'
    }
    else { $c.ActivityBox.Visibility = 'Collapsed' }

    if ($p.Job.Shared.Done) { Complete-UdpPutBack }
}

function Complete-UdpPutBack {
    $p = $script:UdpPutBack
    $c = $p.Controls
    $results = @($p.Job.Shared.Result | Where-Object { $_ })
    $problem = $p.Job.Shared.Error
    [void](Stop-UdpBackground -Job $p.Job)
    $p.Job = $null
    $p.Mode = 'done'
    $c.ActivityBox.Visibility = 'Collapsed'
    # Not while the window asks whether to close at once: it sees then that everything is over.
    if ($p.CloseWhenDone) { if (-not $p.AskingToClose) { $p.Window.Close() }; return }

    foreach ($result in $results) {
        $row = $p.StepRows[$result.Key]
        Set-UdpStepRowState -Row $row -Status $result.Status -Message $result.Message
        # The way out when UDP could not install it.
        if ($result.Status -in 'Failed', 'Partial' -and $result.Way.Page) { [void]$c.RunList.Children.Insert($c.RunList.Children.IndexOf($row.Root) + 1, (New-UdpPageButton -Way $result.Way -Left 28)) }
    }
    $back = @($results | Where-Object { $_.Status -eq 'Success' }).Count
    $c.TitleText.Text = 'Done'
    $c.Subtitle.Text = "$back of $($p.StepRows.Count) apps are back."
    if ($p.StepRows.Count -eq 1 -and $back -eq 1) { $c.Subtitle.Text = 'The app is back.' }
    if (@($results | Where-Object { $_.Status -eq 'Partial' }).Count -gt 0) { $c.Subtitle.Text = 'Look at the orange notes: something there needs your attention.' }
    if ($p.Context.DryRun) { $c.Subtitle.Text = 'Dry run: nothing was installed. The log shows what UDP would have done.' }
    if ($problem) { $c.Subtitle.Text = "UDP stopped because of an unexpected error: $problem" }
    $c.StatusText.Text = ''
    $c.ListButton.Visibility = 'Visible'
    Show-UdpWindowInFront -Window $p.Window
}

# True when the window may close. While an app is being installed, UDP asks first and lets it finish.
function Test-UdpPutBackCanClose {
    $p = $script:UdpPutBack
    if ($p.Mode -ne 'run' -or -not $p.Job) { return $true }
    if ($p.CloseWhenDone) {
        $p.AskingToClose = $true
        $now = Request-UdpYesNo -Text 'UDP is still finishing the current app. Close the window right now anyway? UDP then ends this installation in the middle.' -Icon 'Warning' -Default 'No' -Owner $p.Window
        $p.AskingToClose = $false
        if (-not $now -and $p.Mode -eq 'run') { return $false }
        # The thread ends its program and then itself; Show-UdpPutBackWindow waits for it.
        $p.Sync.StopNow = $true
        $p.Ending = $p.Job
        $p.Job = $null
        return $true
    }
    $stop = Request-UdpYesNo -Text "Stop after the current app ($($p.Sync.CurrentStep))?`r`n`r`nUDP lets this one finish and then closes the window. The others are not installed." -Owner $p.Window
    # Everything can have finished while the question was on screen.
    if ($p.Mode -ne 'run') { return $stop }
    if ($stop) {
        $p.CloseWhenDone = $true
        $p.Sync.Aborted = $true
    }
    return $false
}

function Show-UdpPutBackWindow {
    param([Parameter(Mandatory)][hashtable]$Context, $Owner)

    $window = New-UdpPutBackWindow -Context $Context
    if ($Owner) {
        $window.Owner = $Owner
        $window.WindowStartupLocation = 'CenterOwner'
    }
    # Right after UDP started, the first look at the PC can still be going on.
    if ($Context.Sync.LookingAtApps) {
        $script:UdpPutBack.Controls.WaitBox.Visibility = 'Visible'
        $script:UdpPutBack.Controls.PutBackButton.IsEnabled = $false
    }
    else { Show-UdpPutBackList }
    $script:UdpPutBack.Timer.Start()
    [void]$window.ShowDialog()
    $script:UdpPutBack.Timer.Stop()
    if ($script:UdpPutBack.Ending -and -not (Close-UdpBackground -Job $script:UdpPutBack.Ending)) { Write-UdpLog 'The installation did not end in time.' -Level Warning }
}
