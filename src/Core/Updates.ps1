# What Windows Update has done since the last run, and what is different on the PC since then. Looked at
# in the background when UDP opens, and shown on the first page.

# The updates Windows installed after $Since, newest first: Title and Date. Without the ones that come
# all the time and change nothing here: Store apps (their titles start with a Store ID), Defender's
# definitions and platform, and the malicious software removal tool.
function Get-UdpInstalledUpdates {
    param([Parameter(Mandatory)][datetime]$Since)
    $searcher = (New-Object -ComObject 'Microsoft.Update.Session').CreateUpdateSearcher()
    $count = $searcher.GetTotalHistoryCount()
    if ($count -eq 0) { return }
    $seen = @{}
    foreach ($entry in $searcher.QueryHistory(0, [math]::Min($count, 500))) {
        # Operation 1: installed. ResultCode 2 and 3: it worked. Dates are in UTC.
        if ($entry.Operation -ne 1 -or $entry.ResultCode -notin 2, 3 -or -not $entry.Title) { continue }
        $date = [datetime]::SpecifyKind($entry.Date, 'Utc').ToLocalTime()
        if ($date -le $Since -or $entry.Title -match '^9[A-Z0-9]{11}-|KB(2267602|4052623|890830|5007651)' -or $seen[$entry.Title]) { continue }
        $seen[$entry.Title] = $true
        [pscustomobject]@{ Title = [string]$entry.Title; Date = $date }
    }
}

# Compares the PC with the measurement after the last run. Returns the text for the first page, or
# nothing when there was no update. UDP cannot prove which update changed what, so it only says which
# ones came in that time.
function Get-UdpUpdateReview {
    param($LastRun)
    if (-not $LastRun -or -not $LastRun.after -or -not $LastRun.after.Taken) { return '' }
    $updates = @(Get-UdpInstalledUpdates -Since ([datetime]$LastRun.after.Taken))
    if ($updates.Count -eq 0) { return '' }

    $now = @{ StartupEntries = Get-UdpStartupEntryCount; DesktopPrograms = Get-UdpDesktopProgramCount; StoreApps = Get-UdpStoreAppCount }
    $changes = @()
    foreach ($metric in $script:UdpReportMetrics) {
        if (-not $now.ContainsKey($metric.Key) -or $null -eq $LastRun.after.($metric.Key)) { continue }
        $before = [int]$LastRun.after.($metric.Key)
        if ($before -ne $now[$metric.Key]) { $changes += "- $($metric.Label): $before -> $($now[$metric.Key])" }
    }

    $lines = @("Windows has installed $($updates.Count) update(s) since your last report ($(Format-UdpDate $LastRun.after.Taken)):")
    $lines += @($updates | Select-Object -First 6 | ForEach-Object { "- $(Format-UdpDate $_.Date): $($_.Title)" })
    if ($updates.Count -gt 6) { $lines += "- and $($updates.Count - 6) more" }
    if ($changes.Count -eq 0) { $lines += 'The number of apps, programs and startup entries is the same as then.' }
    else {
        $lines += 'Different since then:'
        $lines += $changes
        $who = 'One of these updates possibly changed that.'
        if ($updates.Count -eq 1) { $who = 'This update possibly changed that.' }
        $lines += "$who It can also come from something you installed or removed yourself."
    }
    return ($lines -join "`r`n")
}
