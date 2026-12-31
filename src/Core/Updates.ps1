# What Windows Update has done since the last report, and which apps came or went since then. Looked at
# in the background when UDP opens, and shown on the first page.

function Get-UdpReviewPath {
    $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    return (Join-Path $env:ProgramData "UDP\apps\report-$user.json")
}

function Get-UdpWindowsBuild {
    $windows = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    return "$($windows.CurrentBuild).$($windows.UBR)"
}

# The apps, programs and startup entries of this moment. Nothing when a list could not be read: a
# comparison with half a list would call the other half new or gone.
function Get-UdpReviewList {
    param([Parameter(Mandatory)][hashtable]$Context)
    $found = Get-UdpInstalledApps -Context $Context
    if ($null -eq $found.Programs -or $null -eq $found.Store) { return $null }
    return [ordered]@{
        taken   = (Get-Date).ToString('s')
        build   = Get-UdpWindowsBuild
        apps    = @(@($found.Programs) + @($found.Store) | ForEach-Object { [ordered]@{ id = [string]$_.id; name = Get-UdpShownAppName -Context $Context -App $_ } })
        startup = @(Get-UdpStartupEntryNames)
    }
}

# Together with the report after a run. A problem in here must not cost the report.
function Save-UdpReviewList {
    param([Parameter(Mandatory)][hashtable]$Context)
    try {
        $list = Get-UdpReviewList -Context $Context
        if ($list) { Write-UdpFileSafely -Path (Get-UdpReviewPath) -Text (ConvertTo-Json -InputObject $list -Depth 4 -Compress) }
    }
    catch { Write-UdpLog "Could not keep the list for a later comparison: $($_.Exception.Message)" -Level Warning }
}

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

# When Windows installed a Store app for this user; nothing for a program or when it does not say.
function Get-UdpStoreAppDate {
    param([string]$Id)
    if (-not $Id.StartsWith('Store\')) { return $null }
    try {
        $null = [Windows.Management.Deployment.PackageManager,Windows.Management.Deployment,ContentType=WindowsRuntime]
        $manager = New-Object Windows.Management.Deployment.PackageManager
        $package = @($manager.FindPackagesForUser('', $Id.Substring(6)))[0]
        if ($package) { return $package.InstalledDate.LocalDateTime }
    }
    catch { }
    return $null
}

# "A, B, C and 2 more"
function Format-UdpNameList {
    param([string[]]$Names)
    $names = @($Names | Where-Object { $_ } | Sort-Object -Unique)
    $text = @($names | Select-Object -First 12) -join ', '
    if ($names.Count -gt 12) { $text += " and $($names.Count - 12) more" }
    return $text
}

# Compares the PC with the list kept after the last report. Returns the text for the first page, or
# nothing when Windows has not been updated since. UDP cannot prove which update changed what. It names
# one only for a Store app that arrived within a day after it.
function Get-UdpUpdateReview {
    param([Parameter(Mandatory)][hashtable]$Context, $LastRun)
    if (-not $LastRun -or -not $LastRun.after -or -not $LastRun.after.Taken) { return '' }
    $since = [datetime]$LastRun.after.Taken
    $updates = @(Get-UdpInstalledUpdates -Since $since)

    $before = $null
    $path = Get-UdpReviewPath
    if (Test-Path -LiteralPath $path) {
        try { $before = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json } catch { }
        # Of another report.
        if ($before -and [math]::Abs(([datetime]$before.taken - $since).TotalMinutes) -gt 10) { $before = $null }
    }
    # An update that was waiting for its restart during the report has an older date in Windows' list.
    $build = Get-UdpWindowsBuild
    $newBuild = $before -and $before.build -and $before.build -ne $build
    if ($updates.Count -eq 0 -and -not $newBuild) { return '' }

    $lines = @("Windows has been updated since your last report ($(Format-UdpDate $since)):")
    $lines += @($updates | Select-Object -First 6 | ForEach-Object { "- $(Format-UdpDate $_.Date): $($_.Title)" })
    if ($updates.Count -gt 6) { $lines += "- and $($updates.Count - 6) more" }
    if ($newBuild) { $lines += "- Windows went from build $($before.build) to $build" }

    $now = $null
    if ($before) { $now = Get-UdpReviewList -Context $Context }
    if (-not $now) {
        $lines += 'From your next report on, UDP can also say which apps came or went since then.'
        return ($lines -join "`r`n")
    }

    # By name without the version, so an updated program is neither new nor gone.
    $was = @{}
    foreach ($app in $before.apps) { $was[(Get-UdpPlainAppName $app.name)] = $true }
    $is = @{}
    foreach ($app in $now.apps) { $is[(Get-UdpPlainAppName $app.name)] = $true }
    $came = @($now.apps | Where-Object { -not $was[(Get-UdpPlainAppName $_.name)] })
    $went = @($before.apps | Where-Object { -not $is[(Get-UdpPlainAppName $_.name)] })
    $starts = @($now.startup | Where-Object { @($before.startup) -notcontains $_ })

    if ($came.Count + $went.Count + $starts.Count -eq 0) {
        $lines += 'No app, program or startup entry came or went since then.'
        return ($lines -join "`r`n")
    }
    $names = foreach ($app in $came) {
        $name = $app.name
        $date = Get-UdpStoreAppDate -Id $app.id
        $update = $null
        if ($date) { $update = $updates | Where-Object { $_.Date -le $date -and ($date - $_.Date).TotalHours -le 24 } | Select-Object -First 1 }
        if ($update) { $name += " (possibly from $($update.Title))" }
        $name
    }
    if ($came.Count -gt 0) { $lines += "New since then: $(Format-UdpNameList $names)" }
    if ($went.Count -gt 0) { $lines += "Gone since then: $(Format-UdpNameList @($went | ForEach-Object { $_.name }))" }
    if ($starts.Count -gt 0) { $lines += "Starts with Windows since then: $(Format-UdpNameList $starts)" }
    $lines += 'The updates possibly did this, unless you installed or removed something yourself.'
    return ($lines -join "`r`n")
}
