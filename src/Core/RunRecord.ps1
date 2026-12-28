# The current run as state.json remembers it (lastRun): what you chose, how each step ended and the
# "before" measurement. It is saved as the run goes on, so a run that is cut off (Windows was
# restarted, UDP was closed, the PC lost power) can be continued with the steps that are left.
#
# Status of a step in the record:
#   NotRun    not started
#   Running   started; cut off in the middle if the run never finished
#   Opened    its tool was open on screen: you had it in your hands, so it is not repeated
#   Success, Partial, Skipped, Failed   how it ended

# $Earlier: the lastRun this run continues, if any. Its finished steps stay in the record.
function Start-UdpRunRecord {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$Selection, [object[]]$Plan, $Before, $Earlier)

    $choices = [ordered]@{}
    foreach ($key in ($Selection.Keys | Sort-Object)) { if ($key -ne 'Continues') { $choices[$key] = $Selection[$key] } }

    $planned = @($Plan | ForEach-Object { $_.Id })
    $steps = @()
    if ($Earlier) {
        $steps += @($Earlier.results | Where-Object { $_.id -and $_.id -ne 'restorepoint' -and $planned -notcontains $_.id -and $_.status -ne 'NotRun' } |
                ForEach-Object { [ordered]@{ id = [string]$_.id; name = [string]$_.name; status = [string]$_.status } })
    }
    $steps += [ordered]@{ id = 'restorepoint'; name = 'System Restore point'; status = 'NotRun' }
    $steps += @($Plan | ForEach-Object { [ordered]@{ id = $_.Id; name = $_.Name; status = 'NotRun' } })

    $Context.RunRecord = [ordered]@{
        date          = (Get-Date).ToString('s')
        version       = $Context.Config.project.version
        logFile       = $Context.LogFile
        finished      = $false
        selection     = $choices
        results       = $steps
        before        = $Before
        after         = $null
        reportPending = $false
        reportFile    = $null
    }
    Save-UdpRunRecord -Context $Context
}

# Remembering the run must never stop it: a problem is only logged.
function Save-UdpRunRecord {
    param([Parameter(Mandatory)][hashtable]$Context)
    if (-not $Context.RunRecord) { return }
    try {
        $state = Get-UdpState
        $state.LastRun = $Context.RunRecord
        Save-UdpState -State $state
    }
    catch { Write-UdpLog "Could not save how far the run is: $($_.Exception.Message)" -Level Warning }
}

function Set-UdpRunRecordStep {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][string]$Status)
    if (-not $Context.RunRecord) { return }
    foreach ($step in $Context.RunRecord.results) { if ($step.id -eq $Id) { $step.status = $Status } }
    Save-UdpRunRecord -Context $Context
}

function Complete-UdpRunRecord {
    param([Parameter(Mandatory)][hashtable]$Context, [bool]$ReportPending)
    if (-not $Context.RunRecord) { return }
    $Context.RunRecord.finished = $true
    $Context.RunRecord.reportPending = $ReportPending
    Save-UdpRunRecord -Context $Context
}

# The steps of a run that were cut off or never started, in run order; with -Failed also the ones
# that failed. None for runs of UDP 0.1.19 and older, which did not record what was chosen.
function Get-UdpRemainingSteps {
    param($LastRun, [switch]$Failed)
    if (-not $LastRun -or -not $LastRun.selection) { return @() }
    $wanted = @('NotRun', 'Running')
    if ($Failed) { $wanted += 'Failed' }
    return @($LastRun.results | Where-Object { $_.id -and $_.id -ne 'restorepoint' -and $wanted -contains $_.status })
}

# True when a run was cut off (by a restart, for example) while there were still steps to do. A run
# that you stopped yourself is finished, even if steps are left.
function Test-UdpRunCutOff {
    param($LastRun)
    return [bool]($LastRun -and -not $LastRun.finished -and @(Get-UdpRemainingSteps -LastRun $LastRun).Count -gt 0)
}

# True when the before/after report of this run is still to be shown: it was planned, or the run was
# cut off after its last step.
function Test-UdpReportPending {
    param($LastRun)
    if (-not $LastRun -or -not $LastRun.before) { return $false }
    if ($LastRun.reportPending) { return $true }
    return [bool]($LastRun.selection -and -not $LastRun.finished -and $LastRun.selection.Report -and @(Get-UdpRemainingSteps -LastRun $LastRun).Count -eq 0)
}

# True when this run created a restore point. Only then can Windows have deleted it.
function Test-UdpRestorePointMade {
    param($LastRun)
    return (@($LastRun.results | Where-Object { $_.id -eq 'restorepoint' -and $_.status -eq 'Success' }).Count -gt 0)
}

# Notes in the record that the report is done or was closed early, so nothing waits for it any more.
function Set-UdpReportDone {
    param($After, [string]$File)
    $state = Get-UdpState
    if (-not $state.LastRun) { return }
    if ($After) { $state.LastRun.after = $After }
    if ($File) { $state.LastRun.reportFile = $File }
    $state.LastRun.reportPending = $false
    if ($state.LastRun.selection) { $state.LastRun.finished = $true }
    Save-UdpState -State $state
}
