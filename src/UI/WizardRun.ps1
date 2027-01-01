# The run as the wizard shows it: the list of steps, the questions and guides of the tools, and the last page.
# The run itself is on a background thread (src\Core\Runner.ps1); a timer moves what it reports to the window.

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
    $title = 'Running'
    if ($ctx.DryRun) { $title = 'Dry run in progress' }
    (Get-UdpPageControl 'run' 'RunTitle').Text = $title

    $w.Running = $true
    $w.Controls.RunProgress.Visibility = 'Visible'
    $w.Controls.RunProgress.Value = 0
    $w.Controls.LogExpander.IsExpanded = $true
    Write-UdpLog "Selection: $(ConvertTo-Json -InputObject $selection -Depth 4 -Compress)" -Level Detail
    if ($w.Continues -and -not $ctx.DryRun) { $selection.Continues = $w.Continues }

    Show-UdpPageById -Id 'run'
    $w.Runner = Start-UdpBackground -Context $ctx -Function 'Invoke-UdpRunThread' -Parameters @{ Selection = $selection }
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
        # The folder can be missing or moved to a drive that is not there; the window then opens somewhere else.
        try { $dialog.InitialDirectory = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path } catch { }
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

# The title and the first line of the last page, from how every step ended.
function Get-UdpFinishText {
    param([object[]]$Results, [hashtable]$Sync, [bool]$DryRun)
    $steps = @($Results | Where-Object { $_.Id -ne 'restorepoint' })
    $count = { param($Status) @($steps | Where-Object { $_.Status -eq $Status }).Count }
    $failed = & $count 'Failed'
    $partial = & $count 'Partial'
    $skipped = & $count 'Skipped'
    $restore = @($Results | Where-Object { $_.Id -eq 'restorepoint' -and $_.Status -eq 'Success' }).Count -gt 0 -and -not $Sync.RestoreLost
    $way = 'There is no restore point for this run, so changes can only be undone one by one.'
    if ($restore) { $way = 'With the restore point, Windows can put its settings and your desktop programs back: "Restore this PC" on the first page.' }
    if ($restore -and $Sync.RestoreLate) { $way = 'The restore point is from the middle of this run: going back to it keeps what the first part has changed, which can only be undone one by one.' }

    if ($DryRun) {
        if ($Sync.FatalError) { return @('The dry run stopped', 'Nothing was changed. An unexpected error ended it; the log has the details.') }
        if ($failed -gt 0) { return @('Dry run finished', "Nothing was changed. $failed step(s) would have failed; the lines below say why.") }
        return @('Dry run finished', 'Nothing was changed. The log shows every action UDP would have taken.')
    }
    if ($Sync.FatalError) { return @('The run stopped', "An unexpected error ended it. The list below has the steps that were finished before that; the others were not run. The log has the details. $way") }
    if ($failed -gt 0) { return @('Finished with problems', "$failed step(s) failed; the lines below say why. $way") }
    if ($partial -gt 0) { return @('Finished, with something to check', 'Not everything worked: look at the orange lines below.') }
    if ($skipped -eq $steps.Count) { return @('Nothing was done', 'No step was run to its end, so nothing was changed by the tools.') }
    if ($skipped -gt 0) { return @('Finished', "$skipped step(s) were skipped; the lines below say why. All others have finished.") }
    return @('All done', 'Every selected step has finished.')
}

function Show-UdpFinishPage {
    $w = $script:Wizard
    $ctx = $w.Context
    $sync = $ctx.Sync
    $results = @($sync.Results | Where-Object { $_ })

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

    $text = @(Get-UdpFinishText -Results $results -Sync $sync -DryRun $ctx.DryRun)
    (Get-UdpPageControl 'finish' 'FinishTitle').Text = $text[0]
    (Get-UdpPageControl 'finish' 'FinishSubtitle').Text = $text[1]
    $show = { param([string]$Name, [bool]$Visible) if ($Visible) { (Get-UdpPageControl 'finish' $Name).Visibility = 'Visible' } else { (Get-UdpPageControl 'finish' $Name).Visibility = 'Collapsed' } }
    # Without any change there is no reason to restart.
    $changed = @($results | Where-Object { $_.Id -ne 'restorepoint' -and $_.Status -in 'Success', 'Partial', 'Failed' }).Count -gt 0
    & $show 'RebootPanel' (-not $ctx.DryRun -and $changed)
    & $show 'RealRunPanel' ($ctx.DryRun -and -not $sync.FatalError)
    (Get-UdpPageControl 'finish' 'LogPathText').Text = $ctx.LogFile

    $who = ''
    if ($ctx.System.OtherAccount) { $who = " as $($ctx.System.OtherAccount.Own)" }
    $note = "After the restart, sign in$who and wait a couple of minutes: UDP opens once by itself, waits until Windows has settled, and shows what changed."
    if (-not $sync.RestartReady) { $note = 'Windows did not let UDP open by itself after the restart. To see what changed, start UDP again then and click "Show what changed" on its first page.' }
    (Get-UdpPageControl 'finish' 'ReportNote').Text = $note
    & $show 'ReportNote' ([bool]$sync.ReportScheduled)

    $warnings = @()
    if ($sync.RestoreLost) { $warnings += 'Windows has already deleted the restore point of this run, probably because its room was full. This PC cannot be put back in one step any more. Single parts can still be undone: open UDP again later and click "Restore this PC".' }
    $left = @($sync.LeftTools | Where-Object { $_ })
    if ($left.Count -gt 0) { $warnings += "$($left -join ', '): UDP had installed this for the run only, but could not remove it again. It tries once more at the end of its next run. You can also uninstall it yourself in Settings > Apps." }
    (Get-UdpPageControl 'finish' 'FinishWarningText').Text = ($warnings -join "`r`n`r`n")
    & $show 'FinishWarningBox' ($warnings.Count -gt 0)

    $line = Get-UdpUninstalledText -Sync $sync
    (Get-UdpPageControl 'finish' 'UninstalledText').Text = $line
    & $show 'UninstalledText' ([bool]$line)

    $w.Controls.RunProgress.Visibility = 'Collapsed'
    # Collapse the log so the results and the restart buttons are visible without scrolling.
    $w.Controls.LogExpander.IsExpanded = $false
    $w.Controls.FooterStatus.Text = 'Finished'
    $w.Controls.CancelButton.Content = 'Close'
    Show-UdpPageById -Id 'finish'
}

# What was uninstalled, for the last page. Counted by name, like the first page and "Put apps back": the
# widgets are one app there. Win11Debloat counts every part, so the parts are named: the two numbers then add up.
function Get-UdpUninstalledText {
    param([Parameter(Mandatory)][hashtable]$Sync)
    $text = ''
    if ($Sync.Uninstalled -gt 0) {
        $names = @($Sync.UninstalledNames | Where-Object { $_ } | Group-Object | Sort-Object -Property Name | ForEach-Object { if ($_.Count -gt 1) { "$($_.Name) ($($_.Count) parts)" } else { $_.Name } })
        $count = $names.Count
        if ($count -eq 0) { $count = $Sync.Uninstalled }
        $text = "$count apps were uninstalled. UDP noted them, so you can put them back"
        if ($count -eq 1) { $text = '1 app was uninstalled. UDP noted it, so you can put it back' }
        if ($names.Count -gt 25) { $names = @($names | Select-Object -First 25) + "and $($count - 25) more" }
        if ($names.Count -gt 0) { $text += ": $($names -join ', ')" }
        $text += '.'
    }
    $empty = @($Sync.EmptyApps | Where-Object { $_ })
    if ($empty.Count -gt 0) { $text = "$text Also removed: $($empty -join ', '), only an empty leftover in Windows, so there is nothing to put back.".Trim() }
    return $text
}

# After a dry run: the same choices, this time for real. You see the summary first.
function Start-UdpRealRun {
    $w = $script:Wizard
    Reset-UdpSync -Sync $w.Context.Sync
    [void](Stop-UdpBackground -Job $w.Runner)
    $w.Runner = $null
    $w.ShownRequestId = $null
    $w.Controls.CancelButton.Content = 'Close'
    $w.Controls.BackButton.Visibility = 'Visible'
    $w.Controls.NextButton.Visibility = 'Visible'
    (Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked = $false
    $w.Context.DryRun = $false
    Show-UdpPageById -Id 'summary'
}

# New lines of the log, at most 500 at a time. The panel follows them, unless you have scrolled up in it.
function Update-UdpLogPanel {
    $w = $script:Wizard
    $item = $null
    $count = 0
    $builder = New-Object System.Text.StringBuilder
    while ($count -lt 500 -and $w.Context.Sync.LogQueue.TryDequeue([ref]$item)) {
        [void]$builder.AppendLine($item.Text)
        $count++
    }
    if ($count -eq 0) { return }
    $box = $w.Controls.LogBox
    $atEnd = $box.VerticalOffset + $box.ViewportHeight -ge $box.ExtentHeight - 4
    # Counted here: asking the panel for its text copies all of it.
    $w.LogLength += $builder.Length
    if ($w.LogLength -gt 400000) { $box.Text = $box.Text.Substring([math]::Min($box.Text.Length, 200000)); $w.LogLength = $box.Text.Length + $builder.Length }
    $box.AppendText($builder.ToString())
    if ($atEnd) { $box.ScrollToEnd() }
}

# What the step is doing right now: a download's progress, or a tool that does not react.
function Update-UdpActivityBox {
    param($Activity)
    $w = $script:Wizard
    if ([object]::ReferenceEquals($w.ShownActivity, $Activity)) { return }
    $w.ShownActivity = $Activity
    $box = Get-UdpPageControl 'run' 'ActivityBox'
    if (-not $Activity) { $box.Visibility = 'Collapsed'; return }
    (Get-UdpPageControl 'run' 'ActivityText').Text = $Activity.Text
    $bar = Get-UdpPageControl 'run' 'ActivityProgress'
    if ($Activity.Percent -ge 0) { $bar.Value = $Activity.Percent; $bar.Visibility = 'Visible' } else { $bar.Visibility = 'Collapsed' }
    $button = Get-UdpPageControl 'run' 'ActivityButton'
    if ($Activity.Button) { $button.Content = $Activity.Button; $button.Tag = $Activity.Id; $button.Visibility = 'Visible' } else { $button.Visibility = 'Collapsed' }
    $box.Visibility = 'Visible'
}

# Called by the DispatcherTimer: moves log lines to the panel and mirrors the runner's state.
function Update-UdpFromSync {
    $w = $script:Wizard
    $c = $w.Controls
    $sync = $w.Context.Sync

    Update-UdpLogPanel
    if ($w.PcWatch -and $w.PcWatch.News.News -and -not $w.Running) { Complete-UdpPcNews }
    if ($w.AppWatch -and $w.AppWatch.Shared.Done) { Complete-UdpAppWatch }
    Update-UdpGuide

    if (-not $w.Running) { return }
    Write-UdpBackgroundErrors -Job $w.Runner
    # The thread of the run is gone without having finished: then nobody else says so.
    if ($w.Runner -and $w.Runner.Shared.Done -and -not $sync.Finished) {
        $sync.FatalError = [string]$w.Runner.Shared.Error
        $sync.Finished = $true
    }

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
    Update-UdpActivityBox -Activity $sync.Activity
    if (-not $sync.RestartReady) { (Get-UdpPageControl 'run' 'RestartNote').Text = 'If Windows restarts before the run is finished, start UDP again: it then offers to do the rest. (Windows did not let UDP open by itself.)' }

    $request = $sync.Request
    if ($request -and $request.Id -ne $w.ShownRequestId) { Show-UdpRequest -Request $request }
    # The run has answered its question itself (Request-UdpDecision -Until).
    if (-not $request -and $c.Overlay.Visibility -eq 'Visible') { Hide-UdpOverlay }

    if ($sync.Finished) {
        $w.Running = $false
        # The last lines of the run, and its instructions, if they are still there.
        Update-UdpLogPanel
        Update-UdpGuide
        if (-not $w.CloseWhenDone) { Show-UdpFinishPage }
        # While the window asks whether to close at once, WPF does not let anybody else close it. It sees then
        # that the run is over.
        elseif (-not $w.AskingToClose) { $w.Window.Close() }
    }
}
