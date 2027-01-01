# The "Restore this PC" window, opened from the welcome page. It lists the restore points Windows has
# right now and goes back to the chosen one, or restarts into Windows' recovery menu to do it there
# (src\Core\RestorePoint.ps1). Asking Windows can take a few seconds and starting a restore up to a
# minute, so both happen on a background thread, which a timer looks at several times a second.

$script:UdpRestore = $null

function New-UdpRestoreWindow {
    param([Parameter(Mandatory)][hashtable]$Context)

    $window = Import-UdpXaml -Path (Join-Path $Context.Root 'ui\Restore.xaml')
    $controls = @{}
    foreach ($name in 'Logo', 'StatusText', 'CloseButton', 'RestoreButton', 'WaitBox', 'WaitText', 'WarningBox', 'WarningText', 'WindowsButton', 'PointCard', 'PointList', 'RecoveryCard', 'RecoveryPointText', 'WhatCard') {
        $controls[$name] = $window.FindName($name)
    }
    Set-UdpWindowLogo -Window $window -Image $controls.Logo -Root $Context.Root
    Set-UdpWindowFit -Window $window

    $timer = New-UdpTimer -Milliseconds 200 -Action { Update-UdpRestoreWindow }

    # Mode: look (asking Windows), list, restore, restart (Windows is about to restart).
    # LastRun: when UDP last began to change this PC.
    # RunPoint: the restore point from the beginning of that run.
    $script:UdpRestore = @{ Context = $Context; Window = $window; Controls = $controls; Timer = $timer; Mode = 'look'; Job = $null; LastRun = [datetime]::MaxValue; RunPoint = '' }
    $lastRun = (Get-UdpState).LastRun
    if ($lastRun -and $lastRun.date) { $script:UdpRestore.LastRun = [datetime](@($lastRun.started, $lastRun.date | Where-Object { $_ })[0]) }
    if ($lastRun -and $lastRun.restorePoint) { $script:UdpRestore.RunPoint = [string]$lastRun.restorePoint }

    $controls.CloseButton.Add_Click({ $script:UdpRestore.Window.Close() })
    $controls.RestoreButton.Add_Click({ Start-UdpRestore })
    $controls.WindowsButton.Add_Click({
            Invoke-UdpClick -Problem "Windows' own System Restore could not be opened. You can start it yourself: press the Windows key and R, type rstrui and press Enter." -Action {
                Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\rstrui.exe') -ErrorAction Stop
            }
        })
    # Once Windows has been told to restore, closing the window would not stop it.
    $window.Add_Closing({ param($sender, $eventArgs) $eventArgs.Cancel = ($script:UdpRestore.Mode -eq 'restore') })
    Start-UdpRestoreLook
    return $window
}

function Start-UdpRestoreLook {
    $r = $script:UdpRestore
    $c = $r.Controls
    $r.Mode = 'look'
    foreach ($name in 'WarningBox', 'PointCard', 'RecoveryCard', 'WhatCard') { $c[$name].Visibility = 'Collapsed' }
    $c.RestoreButton.IsEnabled = $false
    $c.WaitText.Text = 'Asking Windows for its restore points...'
    $c.WaitBox.Visibility = 'Visible'
    $r.Job = Start-UdpBackground -Context $r.Context -Function 'Get-UdpRestorePoints'
}

function Show-UdpRestoreWarning {
    param([string]$Text, [switch]$OfferWindows)
    $c = $script:UdpRestore.Controls
    $c.WarningText.Text = $Text
    $c.WarningBox.Visibility = 'Visible'
    if ($OfferWindows) { $c.WindowsButton.Visibility = 'Visible' } else { $c.WindowsButton.Visibility = 'Collapsed' }
}

function Show-UdpRestoreList {
    param([object[]]$Points)
    $r = $script:UdpRestore
    $c = $r.Controls
    $r.Mode = 'list'
    $c.WaitBox.Visibility = 'Collapsed'
    $c.PointList.Children.Clear()
    if ($Points.Count -eq 0) {
        Show-UdpRestoreWarning -Text ('Windows has no restore point on this PC, so it cannot be put back in one step. UDP creates one before every run, but Windows deletes them by itself when their room is full or when they get old.' +
            "`r`n`r`nYou can still undo single parts, see below.")
        return
    }

    # UDP's own come first: that is what most people are looking for. Chosen is the newest one that undoes the
    # whole last run. Windows also makes some later, and going back to those would undo nothing.
    $own = @($Points | Where-Object { $_.Own })
    $chosen = $false
    foreach ($point in $own + @($Points | Where-Object { -not $_.Own })) {
        $helps = -not $point.Late
        if (-not $point.Own -and $point.Date -gt $r.LastRun) { $helps = $false }
        $choice = New-Object System.Windows.Controls.RadioButton
        $choice.GroupName = 'RestorePoint'
        $choice.Content = New-UdpTextBlock -Text (Get-UdpRestorePointText -Point $point -Own $own -LastRun $r.LastRun -RunPoint $r.RunPoint) -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
        $choice.Tag = $point
        $choice.ToolTip = $point.Name
        $choice.IsChecked = (-not $chosen -and $helps)
        if ($helps) { $chosen = $true }
        $choice.Add_Checked({ Update-UdpRestoreChoice })
        [void]$c.PointList.Children.Add($choice)
    }
    if (@($Points | Where-Object { $_.Own }).Count -eq 0) {
        $text = 'None of these was made by UDP: Windows has deleted UDP''s own restore point, or UDP has not run on this PC yet.'
        if (-not $chosen) { $text = 'UDP''s own restore point is gone: Windows deletes them by itself when their room is full. What is left was made after UDP''s changes, so it does not undo them. You can still undo single parts, see below.' }
        Show-UdpRestoreWarning -Text $text
    }
    $c.PointCard.Visibility = 'Visible'
    $c.WhatCard.Visibility = 'Visible'
    if ($r.Context.DryRun) { $c.StatusText.Text = 'Dry run: nothing will be restored.' }
    Update-UdpRestoreChoice
}

# What a restore point undoes, in a few words. $Own: all of UDP's, newest first. $RunPoint: the name of the one
# from the last run, which can be gone or never have been made. Versions before 0.1.21 did not note it.
function Get-UdpRestorePointText {
    param([Parameter(Mandatory)]$Point, [object[]]$Own, [datetime]$LastRun, [string]$RunPoint)
    $date = Format-UdpDate $Point.Date
    if (-not $Point.Own) {
        if ($Point.Date -gt $LastRun) { return "${date}: $($Point.Name) (made after UDP's changes, so it does not undo them)" }
        return "${date}: $($Point.Name)"
    }
    if ($Point.Late) { return "${date}: in the middle of a run of UDP that was cut off (keeps what its first part had changed)" }
    $newest = @($Own | Where-Object { -not $_.Late })[0]
    $older = @($Own | Where-Object { $_.Date -lt $Point.Date })
    $isLast = -not $newest -or $newest.Number -eq $Point.Number
    if ($RunPoint) { $isLast = $Point.Name -eq $RunPoint }
    # A run without a restore point: this one is older than the last run.
    elseif ($Point.Date -lt $LastRun.AddHours(-1)) { $isLast = $false }
    if (-not $isLast) { return "${date}: before an earlier run of UDP (undoes all runs since then)" }
    if ($older.Count -gt 0) { return "${date}: before the last run of UDP (keeps what earlier runs had changed)" }
    return "${date}: before UDP changed this PC"
}

# The chosen moment decides the way: from inside Windows, or from the recovery menu.
function Update-UdpRestoreChoice {
    $c = $script:UdpRestore.Controls
    $point = Get-UdpRestoreChoice
    $c.RestoreButton.IsEnabled = [bool]$point
    $c.RestoreButton.Content = 'Restore...'
    $c.RecoveryCard.Visibility = 'Collapsed'
    if (-not $point -or -not $point.Updated) { return }
    $name = "`"$($point.Name)`""
    if (-not $point.Own) { $name += " of $(Format-UdpDate $point.Date) (the menu can show the time a few hours off)" }
    $c.RecoveryPointText.Text = "4. Click Next, choose $name, then click Next and Finish."
    $c.RestoreButton.Content = 'Restart into the recovery menu...'
    $c.RecoveryCard.Visibility = 'Visible'
}

function Get-UdpRestoreChoice {
    return @($script:UdpRestore.Controls.PointList.Children | Where-Object { $_.IsChecked } | ForEach-Object { $_.Tag })[0]
}

function Request-UdpRestoreConsent {
    param([Parameter(Mandatory)]$Point)
    $question = "Put Windows back to how it was on $(Format-UdpDate $Point.Date)?`r`n`r`nSave your work in other programs first. Windows restarts by itself, and this takes 10 to 30 minutes. It cannot be stopped once it has started."
    if ($Point.Updated) { $question = "Restart this PC into Windows' recovery menu now?`r`n`r`nSave your work in other programs first, and take a photo of the steps in this window: UDP cannot show them there." }
    return (Request-UdpYesNo -Text $question -Icon 'Warning' -Default 'No' -Owner $script:UdpRestore.Window)
}

function Start-UdpRestore {
    $r = $script:UdpRestore
    $c = $r.Controls
    $point = Get-UdpRestoreChoice
    if ($r.Mode -ne 'list' -or -not $point) { return }
    if (-not (Request-UdpRestoreConsent -Point $point)) { return }
    $r.Mode = 'restore'
    $function = 'Invoke-UdpSystemRestore'
    $c.WaitText.Text = 'Windows is preparing the restore. This can take a few minutes, then it restarts by itself.'
    if ($point.Updated) {
        $function = 'Restart-UdpToRecovery'
        $c.WaitText.Text = 'Asking Windows to restart into its recovery menu...'
    }
    $c.StatusText.Text = ''
    $c.WarningBox.Visibility = 'Collapsed'
    $c.WaitBox.Visibility = 'Visible'
    foreach ($name in 'RestoreButton', 'CloseButton', 'PointCard') { $c[$name].IsEnabled = $false }
    $r.Job = Start-UdpBackground -Context $r.Context -Function $function -Parameters @{ Point = $point }
}

# Called by the timer.
function Update-UdpRestoreWindow {
    $r = $script:UdpRestore
    if (-not $r.Job -or -not $r.Job.Shared.Done) { return }
    $c = $r.Controls
    $result = @($r.Job.Shared.Result | Where-Object { $_ })
    $problem = $r.Job.Shared.Error
    [void](Stop-UdpBackground -Job $r.Job)
    $r.Job = $null

    if ($r.Mode -eq 'look') {
        if ($problem) {
            $r.Mode = 'list'
            $c.WaitBox.Visibility = 'Collapsed'
            Show-UdpRestoreWarning -Text "UDP could not ask Windows for its restore points: $problem" -OfferWindows
        }
        else { Show-UdpRestoreList -Points $result }
        return
    }

    $end = $result | Where-Object { $_.PSObject.TypeNames -contains 'UDP.StepResult' } | Select-Object -Last 1
    $c.WaitBox.Visibility = 'Collapsed'
    $c.CloseButton.IsEnabled = $true
    if ($end -and $end.Status -eq 'Success') {
        $r.Mode = 'restart'
        $c.StatusText.Text = $end.Message
        return
    }
    foreach ($name in 'RestoreButton', 'PointCard') { $c[$name].IsEnabled = $true }
    if ($end -and $end.Status -eq 'Skipped') {
        # An update has begun meanwhile. The new look then offers the way through the recovery menu.
        $c.StatusText.Text = $end.Message
        Start-UdpRestoreLook
        return
    }
    $r.Mode = 'list'
    if ($end) { $problem = $end.Message }
    # Not Windows' own System Restore here: started from inside Windows, it can end in a blue screen.
    if ((Get-UdpRestoreChoice).Updated) { Show-UdpRestoreWarning -Text $problem }
    else { Show-UdpRestoreWarning -Text "$problem Nothing was changed. You can try Windows' own System Restore instead: it uses the same restore points." -OfferWindows }
}

function Show-UdpRestoreWindow {
    param([Parameter(Mandatory)][hashtable]$Context, $Owner)
    $window = New-UdpRestoreWindow -Context $Context
    if ($Owner) {
        $window.Owner = $Owner
        $window.WindowStartupLocation = 'CenterOwner'
    }
    $script:UdpRestore.Timer.Start()
    [void]$window.ShowDialog()
    $script:UdpRestore.Timer.Stop()
    [void](Stop-UdpBackground -Job $script:UdpRestore.Job)
}
