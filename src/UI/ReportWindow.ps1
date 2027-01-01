# The "What changed" window. After the restart (UDP.ps1 -AfterRestart) it first waits until Windows has
# settled, then measures the PC and compares it with the measurement taken when the run started. Closed
# before that, the report stays open and can be made from the welcome page, which also shows saved ones.
# Everything that asks Windows something is on background threads (src\Core\Report.ps1); a timer picks up
# what they have found, so this window never waits for Windows.

$script:UdpReport = $null

function New-UdpReportWindow {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$LastRun)

    $window = Import-UdpXaml -Path (Join-Path $Context.Root 'ui\Report.xaml')
    $controls = @{}
    foreach ($name in 'Logo', 'Subtitle', 'WaitPanel', 'WaitText', 'RestoreBox', 'TableCard', 'Table', 'Notes', 'MeasureAgainButton', 'OpenFolderButton', 'CloseButton') {
        $controls[$name] = $window.FindName($name)
    }

    Set-UdpWindowLogo -Window $window -Image $controls.Logo -Root $Context.Root
    Set-UdpWindowFit -Window $window
    $controls.Subtitle.Text = "Run of $(Format-UdpDate $LastRun.date) with UDP $($LastRun.version)"
    $controls.OpenFolderButton.Add_Click({
            $folder = Join-Path (Get-UdpDataFolder) 'reports'
            if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
            Start-Process -FilePath explorer.exe -ArgumentList "`"$folder`""
        })
    $controls.CloseButton.Add_Click({ $script:UdpReport.Window.Close() })
    $controls.MeasureAgainButton.Add_Click({ Start-UdpReportMeasureAgain })

    $timer = New-UdpTimer -Milliseconds 1000 -Action { Update-UdpReportWait }
    $window.Add_Closed({ Stop-UdpReportSampler })

    $script:UdpReport = @{
        Context = $Context; LastRun = $LastRun; Window = $window; Controls = $controls; Started = (Get-Date); Calm = 0; Timer = $timer
        RamSamples = (New-Object 'System.Collections.Generic.List[double]'); Sampler = $null; SeenCount = 0
        # Mode: wait (until Windows has settled), again (Measure again), measure (taking it), done.
        Mode = 'wait'; Job = $null
    }
    return $window
}

# Starts the readings of processor and RAM (Invoke-UdpReportSampler).
function Start-UdpReportSampler {
    $r = $script:UdpReport
    Stop-UdpReportSampler
    $readings = [hashtable]::Synchronized(@{ Count = 0; Cpu = $null; Ram = $null; UptimeMinutes = 0; Stop = $false; Error = $null; OwnPoints = -1 })
    $r.Sampler = @{ Shared = $readings; Job = (Start-UdpBackground -Context $r.Context -Function 'Invoke-UdpReportSampler' -Parameters @{ Readings = $readings }) }
    $r.SeenCount = 0
}

function Stop-UdpReportSampler {
    $r = $script:UdpReport
    if (-not $r -or -not $r.Sampler) { return }
    $r.Sampler.Shared.Stop = $true
    [void](Stop-UdpBackground -Job $r.Sampler.Job)
    $r.Sampler = $null
}

function Show-UdpReportTable {
    param($Before, $After)
    $c = $script:UdpReport.Controls
    $c.WaitPanel.Visibility = 'Collapsed'
    $c.TableCard.Visibility = 'Visible'

    $grid = $c.Table
    $grid.Children.Clear()
    $grid.RowDefinitions.Clear()
    $grid.ColumnDefinitions.Clear()
    foreach ($star in $true, $false, $false, $false) {
        $column = New-Object System.Windows.Controls.ColumnDefinition
        if ($star) { $column.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star) }
        else { $column.Width = [System.Windows.GridLength]::Auto }
        [void]$grid.ColumnDefinitions.Add($column)
    }

    $addCell = {
        param([string]$Text, [int]$Row, [int]$Column, [bool]$Header, [string]$Color)
        $block = New-Object System.Windows.Controls.TextBlock
        $block.Text = $Text
        $block.FontSize = 13
        $block.Margin = New-Object System.Windows.Thickness(0, 5, 18, 5)
        $block.TextWrapping = 'Wrap'
        if ($Column -gt 0) { $block.HorizontalAlignment = 'Right' }
        if ($Header) { $block.FontWeight = 'SemiBold'; $block.Foreground = New-UdpBrush '#6B7280' }
        elseif ($Color) { $block.Foreground = New-UdpBrush $Color }
        else { $block.Foreground = New-UdpBrush '#1F2937' }
        [System.Windows.Controls.Grid]::SetRow($block, $Row)
        [System.Windows.Controls.Grid]::SetColumn($block, $Column)
        [void]$grid.Children.Add($block)
    }

    $rows = @(Get-UdpReportRows -Before $Before -After $After)
    for ($i = 0; $i -le $rows.Count; $i++) { [void]$grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition)) }
    & $addCell 'What' 0 0 $true ''
    & $addCell 'Before' 0 1 $true ''
    & $addCell 'After' 0 2 $true ''
    & $addCell 'Change' 0 3 $true ''
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $row = $rows[$i]
        $color = '#6B7280'
        if ($row.Better -eq $true) { $color = '#15803D' }
        elseif ($row.Better -eq $false) { $color = '#B45309' }
        & $addCell $row.Label ($i + 1) 0 $false ''
        & $addCell $row.Before ($i + 1) 1 $false ''
        & $addCell $row.After ($i + 1) 2 $false ''
        & $addCell $row.Change ($i + 1) 3 $false $color
    }

    $c.Notes.Text = "$(Get-UdpReportNotes -Before $Before -After $After) Reports are saved in $(Join-Path (Get-UdpDataFolder) 'reports')."
}

# Called every second while measuring; acts on each new reading from the background thread (one
# every 5 seconds). The measurement uses the median of the last 6 RAM readings (30 seconds), so a
# short spike does not count.
# 'wait' (after the restart): measure once Windows has been up for 4 minutes and the processor has
# stayed below 25% for 30 seconds, or after 10 minutes in any case.
# 'again' (Measure again button): measure after 30 seconds of readings.
function Update-UdpReportWait {
    $r = $script:UdpReport
    if ($r.Mode -eq 'measure') { Complete-UdpReportMeasure; return }
    $waited = ((Get-Date) - $r.Started).TotalMinutes
    if ($r.Mode -eq 'wait' -and $waited -ge 10) { Start-UdpReportMeasure; return }
    if (-not $r.Sampler) { return }
    $shared = $r.Sampler.Shared
    # Windows does not say how busy it is: then only the time counts, and the report goes without RAM.
    if ($shared.Error -and $shared.Count -eq 0 -and ($r.Mode -eq 'again' -or $waited -ge 4)) { Start-UdpReportMeasure; return }
    if ($shared.OwnPoints -eq 0 -and $r.Controls.RestoreBox.Visibility -ne 'Visible' -and (Test-UdpRestorePointMade -LastRun $r.LastRun)) {
        $r.Controls.RestoreBox.Visibility = 'Visible'
        Write-UdpLog 'Windows has deleted UDP''s restore point.' -Level Warning
    }
    if ($shared.Count -eq $r.SeenCount) { return }
    $r.SeenCount = $shared.Count

    $cpu = $shared.Cpu
    $uptime = [double]$shared.UptimeMinutes
    if ($null -ne $shared.Ram) { $r.RamSamples.Add([double]$shared.Ram) }
    while ($r.RamSamples.Count -gt 6) { $r.RamSamples.RemoveAt(0) }
    $cpuText = 'being read'
    if ($null -ne $cpu) { $cpuText = "at $cpu%" }

    if ($r.Mode -eq 'again') {
        $r.Controls.WaitText.Text = "Measuring again: reading RAM for about 30 seconds (processor $cpuText)..."
        if ($r.RamSamples.Count -ge 6) { Start-UdpReportMeasure }
        return
    }

    if ($uptime -ge 4 -and $null -ne $cpu -and $cpu -lt 25) { $r.Calm++ } else { $r.Calm = 0 }
    $r.Controls.WaitText.Text = "Waiting for Windows to settle before measuring (processor $cpuText, PC on for $([int]$uptime) min). This takes 4 to 10 minutes. You can use the PC meanwhile, or close this window: UDP's first page then has a button to see what changed."
    if ($r.Calm -ge 6 -and $r.RamSamples.Count -ge 6) { Start-UdpReportMeasure }
}

# Takes the "after" measurement and saves the report, on a background thread (Invoke-UdpReportMeasure).
function Start-UdpReportMeasure {
    $r = $script:UdpReport
    $r.Mode = 'measure'
    Stop-UdpReportSampler
    $r.Controls.WaitText.Text = 'Measuring this PC...'
    $ram = -1
    if ($r.RamSamples.Count -gt 0) { $ram = Get-UdpMedian -Values $r.RamSamples.ToArray() }
    $r.Job = Start-UdpBackground -Context $r.Context -Function 'Invoke-UdpReportMeasure' -Parameters @{ LastRun = $r.LastRun; RamGB = $ram }
}

# Called by the timer until that is done: shows the table.
function Complete-UdpReportMeasure {
    $r = $script:UdpReport
    if (-not $r.Job.Shared.Done) { return }
    $r.Timer.Stop()
    $r.Mode = 'done'
    $after = @($r.Job.Shared.Result | Where-Object { $_ -is [System.Collections.IDictionary] })[0]
    $problem = $r.Job.Shared.Error
    [void](Stop-UdpBackground -Job $r.Job)
    $r.Job = $null
    $r.Controls.MeasureAgainButton.Visibility = 'Visible'
    $r.Controls.MeasureAgainButton.IsEnabled = $true
    if (-not $after) {
        if (-not $problem) { $problem = 'there was no result.' }
        $r.Controls.WaitText.Text = "The measurement failed: $problem You can try it once more with the button below."
        return
    }
    # The report is saved now (Set-UdpReportDone), so it is not waiting any more.
    $r.LastRun = (Get-UdpState).LastRun
    Show-UdpReportTable -Before $r.LastRun.before -After $after
}

# Measure again: 30 seconds of RAM readings, then a new "after" measurement (saved as a new report).
function Start-UdpReportMeasureAgain {
    $r = $script:UdpReport
    $r.Controls.MeasureAgainButton.IsEnabled = $false
    $r.Controls.WaitPanel.Visibility = 'Visible'
    $r.Controls.WaitText.Text = 'Measuring again: reading RAM for about 30 seconds...'
    $r.RamSamples.Clear()
    $r.Mode = 'again'
    Start-UdpReportSampler
    $r.Timer.Start()
}

# -Measure: wait, measure and save (after the restart). Otherwise: show the saved report.
function Show-UdpReportWindow {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$LastRun, [switch]$Measure, $Owner)

    $window = New-UdpReportWindow -Context $Context -LastRun $LastRun
    # After the restart, the "UDP is starting" window stays until this one is drawn.
    $window.Add_ContentRendered({ Close-UdpSplash -Context $script:UdpReport.Context })
    if ($Owner) {
        $window.Owner = $Owner
        $window.WindowStartupLocation = 'CenterOwner'
    }
    else { Start-UdpShowListener -Window $window -Context $Context }

    if ($Measure) {
        $script:UdpReport.Controls.WaitText.Text = 'Waiting for Windows to settle before measuring...'
        Start-UdpReportSampler
        $script:UdpReport.Timer.Start()
    }
    else {
        $before = $LastRun.before
        $after = $LastRun.after
        if ($LastRun.reportFile -and (Test-Path -LiteralPath $LastRun.reportFile)) {
            # UDP has the two measurements in its own memory too, should the file be damaged.
            try {
                $saved = [System.IO.File]::ReadAllText($LastRun.reportFile) | ConvertFrom-Json
                if ($saved.before -and $saved.after) { $before = $saved.before; $after = $saved.after }
            }
            catch { Write-UdpLog "The saved report $($LastRun.reportFile) cannot be read: $($_.Exception.Message)" -Level Warning }
        }
        if ($before -and $after) {
            Show-UdpReportTable -Before $before -After $after
            # Measuring again compares like with like only when this UDP version took the "before" measurement.
            if ([string]$LastRun.version -eq [string]$Context.Config.project.version) {
                $script:UdpReport.Controls.MeasureAgainButton.Visibility = 'Visible'
            }
        }
        else { $script:UdpReport.Controls.WaitText.Text = 'This run has no "after" measurement yet: it is taken after the next restart.' }
    }

    [void]$window.ShowDialog()
    $script:UdpReport.Timer.Stop()
    Stop-UdpReportSampler
    # Closed in the middle of the measurement: it only takes a moment and is saved then.
    if ($script:UdpReport.Job) { [void](Stop-UdpBackground -Job $script:UdpReport.Job -WaitSeconds 15) }
}

# UDP.ps1 -AfterRestart, after a finished run: started once by the scheduled task.
function Show-UdpReportMode {
    param([Parameter(Mandatory)][hashtable]$Context)

    try {
        $lastRun = (Get-UdpState).LastRun
        if (-not $lastRun -or -not $lastRun.before) {
            Write-UdpLog 'No "before" measurement was found; there is nothing to compare.' -Level Warning
            return
        }
        Initialize-UdpApplication -Root $Context.Root
        Show-UdpReportWindow -Context $Context -LastRun $lastRun -Measure:(Test-UdpReportPending -LastRun $lastRun)
    }
    finally {
        # Only now: if Windows restarts once more while the report is still waiting, UDP comes back. A window
        # that was closed before the measurement does not come back, but the welcome page still has the report.
        # Some apps only go with the restart or at the sign-in after it.
        [void](Save-UdpUninstalledApps -Context $Context -By 'the last run of UDP')
        Unregister-UdpRestartTask -Context $Context
    }
}
