# Runs the selected steps one after another in a background runspace, so the window stays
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
            LogLock       = New-Object object
            Progress      = 0
            CurrentStep   = ''
            StepStates    = [hashtable]::Synchronized(@{})
            Request       = $null
            Response      = $null
            ResponseEvent = New-Object System.Threading.AutoResetEvent($false)
            Aborted       = $false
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
            # Windows deleted the restore point before the run was over.
            RestoreLost     = $false
            # Set by the first look at the PC: the restore points it has ($null when Windows does not
            # say) and, after a restore, whether that worked (RestorePoint.ps1).
            RestorePoints   = $null
            RestoreOutcome  = $null
            # Also from that look: Windows is installing updates, or one waits for a restart.
            WindowsUpdate   = ''
            # What Windows' updates since the last run have changed, as text (Updates.ps1).
            UpdateReview    = ''
            # The names behind Uninstalled, as "Put apps back" shows them: one that is there more than
            # once has several parts. EmptyApps: removed too, but nothing to put back (Apps.ps1).
            UninstalledNames = @()
            EmptyApps        = @()
        })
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
        # The window that has just been opened for this may lie under the instructions.
        if ($Beside -and -not $moved -and $watch.Elapsed.TotalSeconds -lt 30) { $moved = Move-UdpFrontWindowBeside -Area $sync.GuideArea }
        if (-not $Until) { continue }
        try { $done = [bool](& $Until) } catch { $Until = $null }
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

# Actions to run once all steps are done (for example: uninstall a tool installed for this run only).
$script:UdpCleanupActions = New-Object System.Collections.ArrayList

function Register-UdpCleanup {
    param(
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][scriptblock]$Action,
        [hashtable]$Data = @{}
    )
    [void]$script:UdpCleanupActions.Add([pscustomobject]@{ Description = $Description; Action = $Action; Data = $Data })
}

function Invoke-UdpCleanup {
    param([Parameter(Mandatory)][hashtable]$Context)

    for ($i = $script:UdpCleanupActions.Count - 1; $i -ge 0; $i--) {
        $item = $script:UdpCleanupActions[$i]
        Write-UdpLog "Cleanup: $($item.Description)" -Level Info
        try { & $item.Action $Context $item.Data }
        catch { Write-UdpLog "Cleanup failed: $($_.Exception.Message)" -Level Warning }
    }
    $script:UdpCleanupActions.Clear()

    if (Test-Path -LiteralPath $Context.WorkDir) {
        Write-UdpLog "Removing the temporary folder $($Context.WorkDir)" -Level Info
        Remove-Item -LiteralPath $Context.WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }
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

        # Remember the run and have UDP come back after a restart, whoever asks for that restart: at
        # the end for the report, in the middle to continue with the steps that are left.
        Start-UdpRunRecord -Context $Context -Selection $Selection -Plan $plan -Before $before -Earlier $earlier
        try {
            Register-UdpRestartTask -Context $Context
            $restartReady = $true
        }
        catch { Write-UdpLog "UDP will not open by itself after a restart: $($_.Exception.Message)" -Level Warning }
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

    # 1. Restore point
    $sync.CurrentStep = 'System Restore point'
    Write-UdpLog '=== System Restore point ===' -Level Step
    do {
        $answer = ''
        Set-UdpStepState -Context $Context -Id 'restorepoint' -Status 'Running' -Message 'Creating a restore point, so you can go back later. This can take a minute.'
        $restore = New-UdpRestorePoint -Context $Context
        Set-UdpStepState -Context $Context -Id 'restorepoint' -Status $restore.Status -Message $restore.Message
        Write-UdpLog $restore.Message -Level $(if ($restore.Status -eq 'Failed') { 'Error' } else { 'Success' })
        if ($restore.Status -eq 'Failed') {
            $answer = Request-UdpDecision -Context $Context -Kind 'Failure' -Title 'The restore point could not be created' -Body (
                "$($restore.Message)`r`n`r`n" +
                "The restore point is the safety net that lets you undo UDP's changes. " +
                "Without it, some changes (removed apps, uninstalled programs) are harder to undo.`r`n`r`n" +
                'Do you want to try again, or continue without a restore point?') -Buttons @(
                (New-UdpButton 'abort' 'Stop here' -Primary),
                (New-UdpButton 'retry' 'Try again'),
                (New-UdpButton 'continue' 'Continue without a restore point'))
            if ($answer -notin 'retry', 'continue') { $sync.Aborted = $true }
        }
    } while ($answer -eq 'retry')
    [void]$results.Add([pscustomobject]@{ Id = 'restorepoint'; Name = 'System Restore point'; Status = $restore.Status; Message = $restore.Message })
    Set-UdpRunRecordStep -Context $Context -Id 'restorepoint' -Status $restore.Status
    $done++
    $sync.Progress = [int](100 * $done / $total)

    # 2. Steps, strictly in order
    for ($index = 0; $index -lt $plan.Count; $index++) {
        $step = $plan[$index]
        # Some uninstallers finish a little later, during a step that uninstalls nothing itself.
        if ($step.Uninstalls -and -not $sync.Aborted) { $uninstaller = $step.Name }
        $result = New-UdpStepResult -Status Skipped -Message 'Not run: the run was stopped.'
        while (-not $sync.Aborted) {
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
        if ($uninstaller) {
            Set-UdpStepState -Context $Context -Id $step.Id -Status 'Running' -Message 'Checking what was uninstalled'
            $sync.Uninstalled += Save-UdpUninstalledApps -Context $Context -By $uninstaller
        }

        [void]$results.Add([pscustomobject]@{ Id = $step.Id; Name = $step.Name; Status = $result.Status; Message = $result.Message })
        Set-UdpStepState -Context $Context -Id $step.Id -Status $result.Status -Message $result.Message
        $done++
        $sync.Progress = [int](100 * $done / $total)
    }

    # 3. The run is over: UDP comes back after the restart only if there is a report to show.
    if ($Context.DryRun) {
        if ($Selection.Report) { Write-UdpLog '[dry run] would open UDP once more after the next sign-in, for the before/after report' -Level DryRun }
    }
    else {
        $didSomething = @($results | Where-Object { $_.Id -ne 'restorepoint' -and $_.Status -in 'Success', 'Partial', 'Failed' }).Count -gt 0
        $reportPending = [bool]($Selection.Report -and $before -and $restartReady -and ($didSomething -or $keptBefore))
        if ($reportPending) { Write-UdpLog 'The before/after report opens by itself after the next sign-in.' -Level Info }
        else { Unregister-UdpRestartTask -Context $Context }
        $sync.ReportScheduled = $reportPending
        Complete-UdpRunRecord -Context $Context -ReportPending $reportPending
    }

    # 4. Cleanup
    $sync.CurrentStep = 'Cleaning up'
    Stop-UdpPreparation -Context $Context
    Invoke-UdpCleanup -Context $Context
    if ($uninstaller) { $sync.Uninstalled += Save-UdpUninstalledApps -Context $Context -By $uninstaller }
    if ($emptyBefore.Count -gt 0) {
        try { $emptyNow = @(Get-UdpEmptyApps); $sync.EmptyApps = @($emptyBefore | Where-Object { $emptyNow -notcontains $_ } | Sort-Object -Unique) }
        catch { Write-UdpLog "Could not look for empty apps: $($_.Exception.Message)" -Level Detail }
    }
    if (-not $Context.DryRun) { $sync.RestoreLost = -not (Test-UdpRestorePointKept -Context $Context) }
    $sync.CurrentStep = 'Done'
    $sync.Progress = 100
    Write-UdpLog "UDP run finished. Log file: $($Context.LogFile)" -Level Step
    $sync.Results = $results.ToArray()
}

# Starts Invoke-UdpRun in a background runspace. The runspace loads the same source files.
function Start-UdpRunner {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][hashtable]$Selection
    )

    $sessionState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    try { $sessionState.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass } catch { }

    $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($sessionState)
    $runspace.ApartmentState = [System.Threading.ApartmentState]::STA
    $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
    $runspace.Open()

    $script = {
        param($Context, $Selection)
        $ProgressPreference = 'SilentlyContinue'
        foreach ($folder in 'src\Core', 'src\Steps') {
            foreach ($file in (Get-ChildItem -Path (Join-Path $Context.Root $folder) -Filter '*.ps1' | Sort-Object Name)) {
                . $file.FullName
            }
        }
        Set-UdpLogContext -Context $Context
        try {
            Invoke-UdpRun -Context $Context -Selection $Selection
        }
        catch {
            $Context.Sync.FatalError = ($_ | Out-String).Trim()
            Write-UdpLog "Unexpected error, the run stopped: $($Context.Sync.FatalError)" -Level Error
        }
        finally {
            try { Stop-UdpPreparation -Context $Context } catch { }
            $Context.Sync.Guide = $null
            $Context.Sync.Finished = $true
        }
    }

    $powershell = [System.Management.Automation.PowerShell]::Create()
    $powershell.Runspace = $runspace
    [void]$powershell.AddScript($script.ToString()).AddArgument($Context).AddArgument($Selection)
    $handle = $powershell.BeginInvoke()

    return [pscustomobject]@{ PowerShell = $powershell; Runspace = $runspace; Handle = $handle }
}
