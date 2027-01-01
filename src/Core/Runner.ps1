# Runs the selected steps one after another on a background thread, so the window stays
# responsive. The runner and the window share one synchronized hashtable ($Context.Sync):
# - LogQueue / Progress / CurrentStep / StepStates: read by a DispatcherTimer in the window.
# - Request / Response / ResponseEvent: the runner asks a question and waits for the click.
# - Activity / ActivityClicked: what the step is doing right now, and its skip button (Activity.ps1).

# Partial: the step ran to the end, but some of its changes did not work.
function New-UdpStepResult {
    param(
        [Parameter(Mandatory)][ValidateSet('Success', 'Partial', 'Skipped', 'Failed')][string]$Status,
        [string]$Message = ''
    )
    $result = [pscustomobject]@{ Status = $Status; Message = $Message }
    $result.PSObject.TypeNames.Insert(0, 'UDP.StepResult')
    return $result
}

function New-UdpButton {
    param(
        [Parameter(Mandatory, Position = 0)][string]$Id,
        [Parameter(Mandatory, Position = 1)][string]$Label,
        [switch]$Primary
    )
    return [pscustomobject]@{ Id = $Id; Label = $Label; Primary = [bool]$Primary }
}

function New-UdpSync {
    return [hashtable]::Synchronized(@{
            LogQueue      = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
            Progress      = 0
            CurrentStep   = ''
            StepStates    = [hashtable]::Synchronized(@{})
            Request       = $null
            Response      = $null
            ResponseEvent = New-Object System.Threading.AutoResetEvent($false)
            # Aborted: no further step ("Stop here", or you are closing UDP). StopNow: not even the end of
            # the current one, so a hidden program is ended too.
            Aborted       = $false
            StopNow       = $false
            Finished      = $false
            Results       = $null
            FatalError    = $null
            # Set when a tool you worked in closes: the window comes back in front.
            BringToFront    = $false
            Activity        = $null
            ActivityClicked = $null
            # How many apps this run uninstalled, and whether UDP is still looking at what is installed.
            Uninstalled     = 0
            LookingAtApps   = $false
            # The instructions that stay on screen while you work in a tool, and the part of the screen
            # their window takes, so the tool can be moved out from under it (src\UI\GuideWindow.ps1).
            Guide           = $null
            GuideArea       = $null
            GuideScale      = 1
            # Windows deleted the restore point before the run was over.
            RestoreLost     = $false
            # The only restore point of this run is from its middle.
            RestoreLate     = $false
            # UDP comes back by itself after a restart. Not when Windows did not let it make its task.
            RestartReady    = $true
            # The before/after report opens after the next restart.
            ReportScheduled = $false
            # Tools that UDP installed for this run only and could not remove again.
            LeftTools       = @()
            # Set by the first look at the PC: the restore points it has ($null when Windows does not
            # say) and, after a restore, whether that worked (RestorePoint.ps1).
            RestorePoints   = $null
            RestoreOutcome  = $null
            # Also from that look: Windows is installing updates, or one waits for a restart. And since when
            # Windows is on, because a before/after report can only be made after a restart.
            WindowsUpdate   = ''
            LastBoot        = $null
            # What Windows' updates since the last run have changed, as text (Updates.ps1).
            UpdateReview    = ''
            # The names behind Uninstalled, as "Put apps back" shows them: one that is there more than
            # once has several parts. EmptyApps: removed too, but nothing to put back (Apps.ps1).
            UninstalledNames = @()
            EmptyApps        = @()
        })
}

# Puts everything that belongs to one run back to its beginning, for a second run in the same window. The
# rest (the log, what was found out about this PC) stays.
function Reset-UdpSync {
    param([Parameter(Mandatory)][hashtable]$Sync)
    $new = New-UdpSync
    foreach ($key in @($new.Keys)) {
        if ($key -notin 'LogQueue', 'RestorePoints', 'RestoreOutcome', 'WindowsUpdate', 'LastBoot', 'UpdateReview', 'LookingAtApps') { $Sync[$key] = $new[$key] }
    }
}

# Shows a page in the window (briefing, failure question, confirmation, file picker) and blocks
# the runner until the user answers. Returns the Id of the clicked button (or a file path).
# $Choices: objects with Name, Description and Checked, shown as tick boxes below the text. What the
# user ticks is written to their Checked.
# $Beside: you do what the text says in another window (Windows' settings, a website). The text then
# stays next to that window instead of inside UDP's own.
# $Until: looked at about once a second. As soon as it says yes, nobody has to click any more: the
# question closes and the answer is 'done'.
function Request-UdpDecision {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][ValidateSet('Briefing', 'Failure', 'Confirm', 'Info', 'PickFile')][string]$Kind,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Body,
        [object[]]$Buttons,
        [object[]]$Choices,
        [string]$FileFilter,
        [switch]$Beside,
        [scriptblock]$Until
    )

    $sync = $Context.Sync
    if (-not $sync -or $sync.AutoAnswer) {
        # No window (tests/Test-UDP.ps1): take the primary answer.
        $primary = @($Buttons | Where-Object { $_.Primary }) | Select-Object -First 1
        if ($primary) { return $primary.Id }
        return ''
    }
    # You are closing UDP: nothing new is asked, and every step takes this answer for a "no".
    if ($sync.Aborted) { return 'abort' }

    Write-UdpLog "Waiting for you: $Title" -Level Info
    $doing = ''
    if ($Context.CurrentStepId) { $doing = $sync.StepStates[$Context.CurrentStepId].Message }
    Set-UdpStepText "Waiting for you: $Title" -Waiting
    # Only an answer to this question counts, never a second click on the previous one.
    [void]$sync.ResponseEvent.Reset()
    $sync.Response = $null
    $sync.Request = [pscustomobject]@{
        Id         = [guid]::NewGuid().ToString()
        Kind       = $Kind
        Title      = $Title
        Body       = $Body
        Buttons    = @($Buttons)
        Choices    = @($Choices | Where-Object { $_ })
        FileFilter = $FileFilter
        Beside     = [bool]$Beside
    }
    $done = $false
    $moved = $false
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while (-not $sync.ResponseEvent.WaitOne(1000)) {
        # The window is gone, and nobody can answer any more.
        if ($sync.StopNow) { $sync.Response = 'abort'; break }
        # The window that has just been opened for this may lie under the instructions.
        if ($Beside -and -not $moved -and $watch.Elapsed.TotalSeconds -lt 30) { $moved = Move-UdpFrontWindowBeside -Area $sync.GuideArea -Scale $sync.GuideScale }
        if (-not $Until) { continue }
        try { $done = [bool](& $Until) }
        catch {
            Write-UdpLog "UDP cannot tell by itself when this is done, so it waits for the button: $($_.Exception.Message)" -Level Detail
            $Until = $null
        }
        if ($done) { break }
    }
    $answer = 'done'
    if (-not $done) { $answer = [string]$sync.Response }
    # The guide of a tool stays on screen until the tool is closed (Process.ps1).
    if ($Kind -eq 'Briefing' -and $answer -eq 'launch') { $sync.Guide = [pscustomobject]@{ Id = $sync.Request.Id; Title = $Title; Body = $Body } }
    $sync.Request = $null
    if ($doing) { Set-UdpStepText $doing }
    Write-UdpLog "Answer: $answer" -Level Detail
    return $answer
}

# How a step ended and why, or what it is doing while it runs (Set-UdpStepText).
function Set-UdpStepState {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Status,
        [string]$Message = '',
        [switch]$Waiting
    )
    if ($Context.Sync) {
        $Context.Sync.StepStates[$Id] = [pscustomobject]@{ Status = $Status; Message = $Message; Waiting = [bool]$Waiting; Since = (Get-Date) }
    }
}

# Notes a tool that UDP installs with winget for this run only. It is kept in state.json until it is gone,
# so a run that is cut off does not leave it behind. $Entry: how it looks in Windows' list of programs; it is
# none of yours, so it does not belong on the list of uninstalled apps either (Select-UdpCountedApps).
function Register-UdpCleanup {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Entry)
    if ($null -ne $Context.OwnTools) { [void]$Context.OwnTools.Add($Entry) }
    $state = Get-UdpState
    $state.Cleanup = @($state.Cleanup | Where-Object { $_.Id -ne $Id }) + @{ Id = $Id; Name = $Name; Entry = $Entry }
    Save-UdpState -State $state
}

function Unregister-UdpCleanup {
    param([Parameter(Mandatory)][string]$Id)
    $state = Get-UdpState
    if (@($state.Cleanup | Where-Object { $_.Id -eq $Id }).Count -eq 0) { return }
    $state.Cleanup = @($state.Cleanup | Where-Object { $_.Id -ne $Id })
    Save-UdpState -State $state
}

# Uninstalls those tools, also the ones an earlier run has left. Returns the names of tools that are still
# there; the next run tries again. Only tools that UDP does install for one run, whatever state.json says.
function Remove-UdpRunTools {
    param([Parameter(Mandatory)][hashtable]$Context)
    if ($Context.DryRun) { return }
    $known = @('shutup10', 'bcu', 'autoruns' | ForEach-Object { [string]$Context.Config.tools.$_.winget })
    foreach ($tool in @((Get-UdpState).Cleanup)) {
        if ($known -notcontains $tool.Id) {
            Write-UdpLog "state.json says that $($tool.Id) was installed for a run of UDP only. UDP never does that, so it stays." -Level Warning
            Unregister-UdpCleanup -Id $tool.Id
            continue
        }
        Write-UdpLog "Cleanup: uninstalling $($tool.Name), which was installed for a run of UDP only" -Level Info
        if ($null -ne $Context.OwnTools -and $Context.OwnTools -notcontains $tool.Entry) { [void]$Context.OwnTools.Add($tool.Entry) }
        $gone = $false
        try { $gone = (Uninstall-UdpWingetPackage -Context $Context -Id $tool.Id) -or (Get-UdpWingetPackageState -Id $tool.Id) -eq 'Missing' }
        catch { Write-UdpLog "Cleanup failed: $($_.Exception.Message)" -Level Warning }
        if ($gone) { Unregister-UdpCleanup -Id $tool.Id }
        else {
            Write-UdpLog "$($tool.Name) could not be uninstalled. UDP tries again at the end of its next run." -Level Warning
            $tool.Name
        }
    }
}

# Once all steps are done: those tools go, and UDP's work folder is emptied.
function Invoke-UdpCleanup {
    param([Parameter(Mandatory)][hashtable]$Context)
    $left = @()
    try { $left = @(Remove-UdpRunTools -Context $Context) }
    catch { Write-UdpLog "Cleanup failed: $($_.Exception.Message)" -Level Warning }
    if (Test-Path -LiteralPath $Context.WorkDir) {
        Write-UdpLog "Emptying UDP's work folder $($Context.WorkDir)" -Level Info
        Remove-Item -LiteralPath $Context.WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    return $left
}

# The ordered list of steps that will run for this selection (enabled and available on this PC).
function Get-UdpRunPlan {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][hashtable]$Selection
    )
    $plan = @()
    foreach ($step in (Get-UdpStepCatalog | Sort-Object Order)) {
        $options = $Selection[$step.Id]
        if (-not $options -or -not $options.Enabled) { continue }
        $availability = & $step.Available -Context $Context
        if (-not $availability.Available) { continue }
        $plan += $step
    }
    return $plan
}

# Runs a step function and keeps only its result object, so stray pipeline output from a
# command inside the step cannot be mistaken for the result.
function Invoke-UdpStepFunction {
    param([string]$FunctionName, [hashtable]$Context, [hashtable]$Options)
    $output = @(& $FunctionName -Context $Context -Options $Options)
    $result = $output | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'UDP.StepResult' } | Select-Object -Last 1
    if (-not $result) { $result = New-UdpStepResult -Status Failed -Message 'The step returned no result.' }
    return $result
}

# Notes what was uninstalled since the last look (Apps.ps1). $By: the step that did it. Returns how
# many apps. A problem in here must never stop the run.
function Save-UdpUninstalledApps {
    param([Parameter(Mandatory)][hashtable]$Context, [string]$By)
    if ($Context.DryRun) { return 0 }
    try {
        $gone = @(Update-UdpAppList -Context $Context -By $By)
        # The report after the restart notes apps too, without a run.
        if ($By -and $Context.Sync) { $Context.Sync.UninstalledNames = @($Context.Sync.UninstalledNames) + @($gone | ForEach-Object { Get-UdpShownAppName -Context $Context -App $_ }) }
        return $gone.Count
    }
    catch {
        Write-UdpLog "Could not note what was uninstalled: $($_.Exception.Message)" -Level Warning
        return 0
    }
}

# Runs one step once, whatever happens in it, and remembers how it ended.
function Invoke-UdpStep {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Step, [hashtable]$Options)

    $sync = $Context.Sync
    $sync.CurrentStep = $Step.Name
    $Context.CurrentStepId = $Step.Id
    Set-UdpStepState -Context $Context -Id $Step.Id -Status 'Running' -Message 'Getting ready'
    Set-UdpRunRecordStep -Context $Context -Id $Step.Id -Status 'Running'
    Write-UdpLog "=== $($Step.Name) ===" -Level Step
    try {
        $result = Invoke-UdpStepFunction -FunctionName $Step.Invoke -Context $Context -Options $Options
    }
    catch [System.OperationCanceledException] {
        $result = New-UdpStepResult -Status Skipped -Message $_.Exception.Message
    }
    catch {
        # Also a file that did not pass its safety check: nothing of it was run, and the step was not done.
        $result = New-UdpStepResult -Status Failed -Message $_.Exception.Message
        Write-UdpLog ($_ | Out-String).Trim() -Level Error
    }
    finally {
        $Context.CurrentStepId = $null
        $sync.Guide = $null
    }

    $level = @{ Success = 'Success'; Partial = 'Warning'; Skipped = 'Warning'; Failed = 'Error' }[$result.Status]
    Write-UdpLog "$($Step.Name): $($result.Status). $($result.Message)" -Level $level
    # Cut short because you are closing UDP: still to be done, not skipped.
    $recorded = $result.Status
    if ($sync.Aborted -and $recorded -eq 'Skipped') { $recorded = 'NotRun' }
    Set-UdpRunRecordStep -Context $Context -Id $Step.Id -Status $recorded
    return $result
}

function Invoke-UdpRun {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][hashtable]$Selection
    )

    $sync = $Context.Sync
    # The interrupted run this one continues, if any (see RunRecord.ps1).
    $earlier = $Selection.Continues
    $plan = @(Get-UdpRunPlan -Context $Context -Selection $Selection)
    $total = $plan.Count + 1
    $done = 0
    $results = New-Object System.Collections.ArrayList

    $mode = ''
    if ($Context.DryRun) { $mode = ' (DRY RUN: nothing will be changed)' }
    Write-UdpLog "UDP run started$mode" -Level Step
    Write-UdpLog ('Order: Restore point -> {0}' -f (($plan | ForEach-Object { $_.Name }) -join ' -> ')) -Level Info

    # 0. Measure the PC before any change, for the before/after report. An earlier measurement is kept,
    #    unless it is more than two days old, when this run continues an interrupted one or follows one
    #    whose report is still to come: the report then shows what both changed.
    $before = $null
    $keptBefore = $false
    $restartReady = $false
    if (-not $Context.DryRun) {
        $measured = $earlier
        if (-not $measured) {
            try { $last = (Get-UdpState).LastRun; if (Test-UdpReportPending -LastRun $last) { $measured = $last } }
            catch { Write-UdpLog "Could not read the last run: $($_.Exception.Message)" -Level Warning }
        }
        if ($measured -and $measured.before -and ((Get-Date) - [datetime]$measured.date).TotalDays -lt 2) {
            $before = $measured.before
            $keptBefore = $true
            Write-UdpLog "The measurement of this PC from the run of $($measured.date) is kept for the before/after report" -Level Info
        }
        else {
            $sync.CurrentStep = 'Measuring this PC before any change'
            Write-UdpLog 'Measuring this PC before any change (for the before/after report)' -Level Info
            try { $before = Get-UdpSnapshot -RamSamples 3 }
            catch { Write-UdpLog "Could not measure this PC: $($_.Exception.Message)" -Level Warning }
        }

        # Remember the run, so it can be continued if it is cut off.
        Start-UdpRunRecord -Context $Context -Selection $Selection -Plan $plan -Before $before -Earlier $earlier
    }

    # What is installed right before the first change.
    [void](Save-UdpUninstalledApps -Context $Context)
    $sync.Uninstalled = 0
    $sync.UninstalledNames = @()
    $sync.EmptyApps = @()
    $emptyBefore = @()
    if (-not $Context.DryRun) { try { $emptyBefore = @(Get-UdpEmptyApps) } catch { Write-UdpLog "Could not look for empty apps: $($_.Exception.Message)" -Level Detail } }
    $uninstaller = ''

    # Prepare the downloadable tools of later steps in the background. Started after the "before"
    # measurement, so the extra thread does not count in it.
    try { Start-UdpPreparation -Context $Context -Selection $Selection -Plan $plan }
    catch { Write-UdpLog "Preparing tools ahead is not available: $($_.Exception.Message)" -Level Detail }

    # 1. Restore point. A continued run keeps the one from its beginning: a new one now would already have
    #    in it what the first part has changed.
    $sync.CurrentStep = 'System Restore point'
    Write-UdpLog '=== System Restore point ===' -Level Step
    do {
        $answer = ''
        Set-UdpStepState -Context $Context -Id 'restorepoint' -Status 'Running' -Message 'Creating a restore point, so you can go back later. This can take a minute.'
        $restore = $null
        if ($earlier -and -not $Context.DryRun) { $restore = Get-UdpKeptRestorePoint -Context $Context -Name ([string]$earlier.restorePoint) }
        if (-not $restore) {
            $restore = New-UdpRestorePoint -Context $Context -Continued:([bool]$earlier)
            $sync.RestoreLate = [bool]$earlier
        }
        Set-UdpStepState -Context $Context -Id 'restorepoint' -Status $restore.Status -Message $restore.Message
        Write-UdpLog $restore.Message -Level $(if ($restore.Status -eq 'Failed') { 'Error' } else { 'Success' })
        if ($restore.Status -eq 'Failed') {
            $answer = Request-UdpDecision -Context $Context -Kind 'Failure' -Title 'The restore point could not be created' -Body (
                "$($restore.Message)`r`n`r`n" +
                "The restore point is the safety net: with it, Windows can put its settings and your desktop programs back in one step. " +
                "Without it, changes can only be undone one by one, and some not at all.`r`n`r`n" +
                'Do you want to try again, or continue without a restore point?') -Buttons @(
                (New-UdpButton 'abort' 'Stop here' -Primary),
                (New-UdpButton 'retry' 'Try again'),
                (New-UdpButton 'continue' 'Continue without a restore point'))
            if ($answer -notin 'retry', 'continue') { $sync.Aborted = $true }
        }
    } while ($answer -eq 'retry')
    if ($Context.RunRecord -and $Context.RestorePoint -and -not $Context.RunRecord.restorePoint) { $Context.RunRecord.restorePoint = $Context.RestorePoint }
    [void]$results.Add([pscustomobject]@{ Id = 'restorepoint'; Name = 'System Restore point'; Status = $restore.Status; Message = $restore.Message })
    $sync.Results = $results.ToArray()
    Set-UdpRunRecordStep -Context $Context -Id 'restorepoint' -Status $restore.Status
    $done++
    $sync.Progress = [int](100 * $done / $total)

    # Have UDP come back after a restart, whoever asks for that restart: at the end for the report, in the
    # middle to continue with the steps that are left. After the restore point, so going back to that does
    # not bring this task back.
    if (-not $Context.DryRun -and -not $sync.Aborted) {
        try {
            Register-UdpRestartTask -Context $Context
            $restartReady = $true
        }
        catch { Write-UdpLog "UDP will not open by itself after a restart: $($_.Exception.Message)" -Level Warning }
        $sync.RestartReady = $restartReady
    }

    # 2. Steps, strictly in order
    for ($index = 0; $index -lt $plan.Count; $index++) {
        $step = $plan[$index]
        # Some uninstallers finish a little later, during a step that uninstalls nothing itself.
        if ($step.Uninstalls -and -not $sync.Aborted) { $uninstaller = $step.Name }
        $result = New-UdpStepResult -Status Skipped -Message 'Not run: the run was stopped.'
        $ran = $false
        while (-not $sync.Aborted) {
            $ran = $true
            $result = Invoke-UdpStep -Context $Context -Step $step -Options $Selection[$step.Id]
            if ($result.Status -ne 'Failed' -or $sync.Aborted) { break }

            # Many failures pass by themselves (a server that does not answer, an antivirus that holds a
            # file), and every step can be repeated.
            $question = 'Try this step again, or finish the run?'
            $buttons = @((New-UdpButton 'continue' 'Finish' -Primary), (New-UdpButton 'retry' 'Try again'))
            if ($index -lt $plan.Count - 1) {
                $question = "Try this step again, continue with the next one ($($plan[$index + 1].Name)), or stop here?"
                $buttons = @((New-UdpButton 'continue' 'Continue' -Primary), (New-UdpButton 'abort' 'Stop here'), (New-UdpButton 'retry' 'Try again'))
            }
            $answer = Request-UdpDecision -Context $Context -Kind 'Failure' -Title "$($step.Name) failed" -Body (
                "$($result.Message)`r`n`r`nThe details are in the log below and in $($Context.LogFile).`r`n`r`n$question") -Buttons $buttons
            if ($answer -notin 'retry', 'continue') { $sync.Aborted = $true }
            if ($answer -ne 'retry') { break }
        }
        if ($uninstaller -and $ran -and -not $sync.StopNow) {
            Set-UdpStepState -Context $Context -Id $step.Id -Status 'Running' -Message 'Checking what was uninstalled'
            $sync.Uninstalled += Save-UdpUninstalledApps -Context $Context -By $uninstaller
        }

        [void]$results.Add([pscustomobject]@{ Id = $step.Id; Name = $step.Name; Status = $result.Status; Message = $result.Message })
        # After every step: should the run stop because of an error, the last page still has them.
        $sync.Results = $results.ToArray()
        Set-UdpStepState -Context $Context -Id $step.Id -Status $result.Status -Message $result.Message
        $done++
        $sync.Progress = [int](100 * $done / $total)
    }

    # You are closing UDP without waiting: the run stays unfinished, and UDP offers to continue it.
    if ($sync.StopNow) {
        Stop-UdpPreparation -Context $Context
        Unregister-UdpRestartTask -Context $Context
        Write-UdpLog 'UDP was closed before the run was finished.' -Level Warning
        return
    }

    # 3. Cleanup
    $sync.CurrentStep = 'Cleaning up'
    Stop-UdpPreparation -Context $Context
    $sync.LeftTools = @(Invoke-UdpCleanup -Context $Context)
    if ($uninstaller) { $sync.Uninstalled += Save-UdpUninstalledApps -Context $Context -By $uninstaller }
    if ($emptyBefore.Count -gt 0) {
        try { $emptyNow = @(Get-UdpEmptyApps); $sync.EmptyApps = @($emptyBefore | Where-Object { $emptyNow -notcontains $_ } | Sort-Object -Unique) }
        catch { Write-UdpLog "Could not look for empty apps: $($_.Exception.Message)" -Level Detail }
    }
    if (-not $Context.DryRun) { $sync.RestoreLost = -not (Test-UdpRestorePointKept -Context $Context) }

    # 4. The run is over: UDP comes back after the restart only if there is a report to show.
    if ($Context.DryRun) {
        if ($Selection.Report) { Write-UdpLog '[dry run] would open UDP once more after the next sign-in, for the before/after report' -Level DryRun }
    }
    else {
        $didSomething = @($results | Where-Object { $_.Id -ne 'restorepoint' -and $_.Status -in 'Success', 'Partial', 'Failed' }).Count -gt 0
        # A report from an earlier run is still to come: this one belongs to it.
        $reportPending = [bool]($Selection.Report -and $before -and ($didSomething -or $keptBefore))
        if ($reportPending -and $restartReady) { Write-UdpLog 'The before/after report opens by itself after the next sign-in.' -Level Info }
        elseif ($reportPending) { Write-UdpLog 'The before/after report can be opened on the first page of UDP after the next restart.' -Level Info }
        else { Unregister-UdpRestartTask -Context $Context }
        $sync.ReportScheduled = $reportPending
        Complete-UdpRunRecord -Context $Context -ReportPending $reportPending
    }
    $sync.CurrentStep = 'Done'
    $sync.Progress = 100
    Write-UdpLog "UDP run finished. Log file: $($Context.LogFile)" -Level Step
}

# The run on its background thread (Start-UdpBackground).
function Invoke-UdpRunThread {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$Selection)
    try {
        Invoke-UdpRun -Context $Context -Selection $Selection
    }
    catch {
        $Context.Sync.FatalError = $_.Exception.Message
        Write-UdpLog "Unexpected error, the run stopped: $(($_ | Out-String).Trim())" -Level Error
    }
    finally {
        try { Stop-UdpPreparation -Context $Context } catch { }
        $Context.Sync.Guide = $null
        $Context.Sync.Finished = $true
    }
}
