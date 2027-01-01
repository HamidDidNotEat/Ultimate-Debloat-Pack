# What the current step is doing right now, for the Run page: a line of text, a percentage when it is
# known, and a button when you can skip or stop it. The window reads Sync.Activity several times a
# second and notes a click in Sync.ActivityClicked; the step looks at that while it waits.
# In the background preparation thread the text goes to the tool's own entry instead, and the step
# that is waiting for that tool shows it.

$script:UdpActivityId = $null

# Starts a new activity, so a click on the button of an earlier one is never taken for this one.
function Start-UdpActivity {
    $script:UdpActivityId = [guid]::NewGuid().ToString()
}

function Set-UdpActivity {
    param([Parameter(Mandatory)][string]$Text, [int]$Percent = -1, [string]$Button = '')
    $ctx = $script:UdpLogContext
    if (-not $ctx) { return }
    $activity = [pscustomobject]@{ Id = $script:UdpActivityId; Text = $Text; Percent = $Percent; Button = $Button }
    if ($ctx.PreparingEntry) { $ctx.PreparingEntry.Activity = $activity }
    elseif ($ctx.Sync) { $ctx.Sync.Activity = $activity }
}

function Stop-UdpActivity {
    $ctx = $script:UdpLogContext
    if (-not $ctx) { return }
    if ($ctx.PreparingEntry) { $ctx.PreparingEntry.Activity = $null }
    elseif ($ctx.Sync) { $ctx.Sync.Activity = $null }
}

# The line under the name of the running step: what it is doing right now, in a few words. $Waiting: it
# is your turn, so the line stands out (Update-UdpStepRow). The background thread that prepares the
# tools of later steps says nothing here.
function Set-UdpStepText {
    param([Parameter(Mandatory)][string]$Text, [switch]$Waiting)
    $ctx = $script:UdpLogContext
    if (-not $ctx -or $ctx.PreparingEntry -or -not $ctx.CurrentStepId) { return }
    Set-UdpStepState -Context $ctx -Id $ctx.CurrentStepId -Status 'Running' -Message $Text -Waiting:$Waiting
}

# True once the button of the current activity was clicked.
function Test-UdpActivityClicked {
    $ctx = $script:UdpLogContext
    if (-not $ctx -or -not $ctx.Sync -or $ctx.PreparingEntry -or -not $script:UdpActivityId) { return $false }
    return ($ctx.Sync.ActivityClicked -eq $script:UdpActivityId)
}

# True when you are closing UDP and do not want to wait until the current step is finished.
function Test-UdpStopNow {
    $ctx = $script:UdpLogContext
    return [bool]($ctx -and $ctx.Sync -and $ctx.Sync.StopNow)
}

# Called again and again while a step waits. Throws an OperationCanceledException, which makes the
# step "skipped", when you clicked the skip button or are closing UDP. In the background thread:
# when the step that waits for the tool was skipped, or the run is over.
function Assert-UdpNotStopped {
    $ctx = $script:UdpLogContext
    if (-not $ctx) { return }
    if ($ctx.PreparingEntry) {
        if ($ctx.PreparingEntry.Cancel -or $ctx.PreparationState.Stop) {
            throw (New-Object System.OperationCanceledException('Preparing it was stopped.'))
        }
        return
    }
    if (-not $ctx.Sync) { return }
    if ($ctx.Sync.Aborted) { throw (New-Object System.OperationCanceledException('Not finished: UDP was being closed.')) }
    if (Test-UdpActivityClicked) { throw (New-Object System.OperationCanceledException('Skipped by you.')) }
}

# Waits, but notices a skip or a stop at once.
function Wait-UdpSeconds {
    param([double]$Seconds)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $Seconds) {
        Assert-UdpNotStopped
        Start-Sleep -Milliseconds 100
    }
}
