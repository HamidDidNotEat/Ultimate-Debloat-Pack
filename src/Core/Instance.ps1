# Only one UDP at a time. Two of them would share UDP's work folder and state.json, and the first one to
# close would delete the files the other one still needs. A named mutex marks the open UDP; a named
# event lets a second start ask it to come to the front.
# UDP.ps1 loads this file before all others, so it uses nothing from them.

$script:UdpInstanceName = 'Global\UltimateDebloatPack'

# Returns the marks of this UDP (keep them until it closes), or $null when another one is open.
function Enter-UdpInstance {
    param([string]$Name = $script:UdpInstanceName)
    $created = $false
    $mutex = $null
    try { $mutex = New-Object System.Threading.Mutex($true, $Name, [ref]$created) }
    catch {
        # It exists and belongs to another administrator of this PC.
        if ($_.Exception.GetBaseException() -is [System.UnauthorizedAccessException]) { return $null }
        # Windows does not allow a mark for the whole PC: then one for everything this person has open.
        if ($Name -like 'Global\*') { return (Enter-UdpInstance -Name ($Name -replace '^Global', 'Local')) }
        # Not even that: better two UDPs than none.
        return @{ Mutex = $null; Show = $null }
    }
    if (-not $created) {
        # Held by an open UDP, or by one that is closing at this very moment.
        $mine = $false
        try { $mine = $mutex.WaitOne(1500) }
        catch { $mine = ($_.Exception.GetBaseException() -is [System.Threading.AbandonedMutexException]) }
        if (-not $mine) {
            $mutex.Dispose()
            return $null
        }
    }
    $show = $null
    try { $show = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, "$Name-Show") } catch { }
    return @{ Mutex = $mutex; Show = $show }
}

function Exit-UdpInstance {
    param($Instance)
    if (-not $Instance) { return }
    if ($Instance.Mutex) {
        try { $Instance.Mutex.ReleaseMutex() } catch { }
        $Instance.Mutex.Dispose()
    }
    if ($Instance.Show) { $Instance.Show.Dispose() }
}

# Asks the UDP that is already open to show its window.
function Request-UdpInstanceWindow {
    param([string]$Name = $script:UdpInstanceName)
    try {
        $show = [System.Threading.EventWaitHandle]::OpenExisting("$Name-Show")
        [void]$show.Set()
        $show.Dispose()
    }
    catch { }
}
