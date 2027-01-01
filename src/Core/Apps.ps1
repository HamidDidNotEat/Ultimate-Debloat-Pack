# What is installed on this PC, and what was uninstalled. UDP looks when it opens, before a run and
# after every step, and compares with the look before that. What is missing was uninstalled,
# whichever tool did it, and stays on the list until it is back. The window "Put apps back" shows
# that list (PutBack.ps1). Nothing in here installs or removes anything.
#
# The list is kept in %ProgramData%\UDP\apps, one file per Windows user: Store apps and some programs
# belong to one user only.
# Id of an app: HKLM64\<key>, HKLM32\<key> or HKCU\<key> for a program (its key under Uninstall), and
# Store\<package family name> for a Store app.

function Get-UdpAppListPath {
    $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    return (Join-Path (Get-UdpDataFolder) "apps\$user.json")
}

function Test-UdpStoreApp {
    param($App)
    return ([string]$App.id).StartsWith('Store\')
}

# An address from the registry or a file, if it is a web address; otherwise nothing.
function Get-UdpWebAddress {
    param([string]$Text)
    $uri = $null
    if ([Uri]::TryCreate(([string]$Text).Trim(), [UriKind]::Absolute, [ref]$uri) -and $uri.Scheme -in 'http', 'https') { return $uri.AbsoluteUri }
    return $null
}

# Windows' list of desktop programs with everything in it, also hidden components and updates. Read with
# .NET: about 20 times faster than Get-ItemProperty, and that one gives up on a single damaged entry.
function Get-UdpUninstallEntries {
    $places = @(
        @{ Id = 'HKLM64'; Hive = 'LocalMachine'; View = 'Registry64' }
        @{ Id = 'HKLM32'; Hive = 'LocalMachine'; View = 'Registry32' }
        @{ Id = 'HKCU'; Hive = 'CurrentUser'; View = 'Registry64' }
    )
    # A 32-bit Windows has one list only.
    if (-not [Environment]::Is64BitOperatingSystem) { $places = @($places | Where-Object { $_.Id -ne 'HKLM64' }) }
    foreach ($place in $places) {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$place.Hive, [Microsoft.Win32.RegistryView]$place.View)
        $list = $null
        try {
            $list = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
            if (-not $list) { continue }
            foreach ($key in $list.GetSubKeyNames()) {
                $entry = $null
                # Damaged, or taken away at this very moment: the others still count.
                try {
                    $entry = $list.OpenSubKey($key)
                    if (-not $entry) { continue }
                    $name = ([string]$entry.GetValue('DisplayName')).Trim()
                    if (-not $name) { continue }
                    [pscustomobject]@{
                        Id        = "$($place.Id)\$key"
                        Name      = $name
                        Version   = [string]$entry.GetValue('DisplayVersion')
                        Publisher = ([string]$entry.GetValue('Publisher')).Trim()
                        Location  = ([string]$entry.GetValue('InstallLocation')).Trim()
                        Sites     = @(foreach ($value in 'URLInfoAbout', 'HelpLink', 'URLUpdateInfo') { [string]$entry.GetValue($value) })
                        Hidden    = [bool]([string]$entry.GetValue('SystemComponent') -eq '1' -or $entry.GetValue('ParentKeyName') -or $entry.GetValue('ReleaseType'))
                    }
                }
                catch { }
                finally { if ($entry) { $entry.Dispose() } }
            }
        }
        finally {
            if ($list) { $list.Dispose() }
            $base.Dispose()
        }
    }
}

# Desktop programs as Settings > Apps lists them: without hidden components and updates.
function Get-UdpInstalledPrograms {
    $entries = @(Get-UdpUninstallEntries)
    # Even a new Windows has some. None at all means that the list could not be read.
    if ($entries.Count -eq 0) { throw 'the list is empty' }
    foreach ($entry in $entries) {
        if ($entry.Hidden) { continue }
        [pscustomobject]@{
            id        = $entry.Id
            name      = $entry.Name
            version   = $entry.Version
            publisher = $entry.Publisher
            site      = @($entry.Sites | ForEach-Object { Get-UdpWebAddress $_ } | Where-Object { $_ })[0]
            # winget's ID for it; '' when winget does not have it, nothing while that is not known.
            winget    = $null
        }
    }
}

# Store apps of the user who runs UDP, with the names Windows shows. Not the ones that are part of
# Windows itself, nor the parts that apps share: Windows manages both on its own.
function Get-UdpInstalledStoreApps {
    $null = [Windows.Management.Deployment.PackageManager,Windows.Management.Deployment,ContentType=WindowsRuntime]
    $manager = New-Object Windows.Management.Deployment.PackageManager
    $packages = @($manager.FindPackagesForUser(''))
    # Every Windows has parts of itself in there. None at all means that the list could not be read.
    if ($packages.Count -eq 0) { throw 'the list is empty' }
    foreach ($package in $packages) {
        $kind = [string]$package.SignatureKind
        if ($package.IsFramework -or $package.IsResourcePackage -or $kind -eq 'System') { continue }
        # A program such as Edge or OneDrive brings a package of its own that is no app: the program
        # itself is on the list already. (Windows 10 before version 2004 cannot tell.)
        if ($kind -ne 'Store') {
            $entries = 0
            try { $entries = @($package.GetAppListEntries()).Count } catch { }
            if ($entries -eq 0) { continue }
        }
        # The name can be missing when the files of the app are damaged.
        $name = $null
        $publisher = $null
        try { $name = $package.DisplayName; $publisher = $package.PublisherDisplayName } catch { }
        if (-not $name -or $name -like 'ms-resource:*') { $name = $package.Id.Name }
        $version = $package.Id.Version
        [pscustomobject]@{
            id        = "Store\$($package.Id.FamilyName)"
            name      = [string]$name
            version   = "$($version.Major).$($version.Minor).$($version.Build).$($version.Revision)"
            publisher = [string]$publisher
            package   = [string]$package.Id.Name
        }
    }
}

# Without what is no app of yours: parts of Windows that come and go by themselves (config/apps.json),
# tools that UDP installed for this run only, and the empty package with version 0.0.0.0 that Windows
# keeps in the place of some discontinued apps. Dev Home's even carries the name "Power Automate".
function Select-UdpCountedApps {
    param([Parameter(Mandatory)][hashtable]$Context, [object[]]$Apps)
    $ignore = @($Context.Config.apps.ignore) + @($Context.OwnTools) | Where-Object { $_ }
    foreach ($app in $Apps) {
        if (-not $app -or ((Test-UdpStoreApp $app) -and $app.version -eq '0.0.0.0')) { continue }
        if (@($ignore | Where-Object { $app.id -like $_ -or $app.name -like $_ }).Count -eq 0) { $app }
    }
}

# The empty packages with version 0.0.0.0 that Windows keeps in the place of some discontinued apps. They
# can be removed, but there is nothing to put back. Their own names can be wrong, so the name comes from
# the package: Microsoft.Windows.DevHome is "Dev Home".
function Get-UdpEmptyApps {
    foreach ($app in @(Get-UdpInstalledStoreApps)) {
        if ($app.version -eq '0.0.0.0') { ([string]$app.package -replace '^.*\.', '') -creplace '([a-z])([A-Z])', '$1 $2' }
    }
}

# The name people know: the widgets, for example, are three packages with other names.
function Get-UdpShownAppName {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$App)
    foreach ($known in $Context.Config.apps.apps) {
        if (-not $known.showName -or -not $App.package) { continue }
        if (@($known.packages) -contains $App.package -or ($known.parts -and $known.parts.PSObject.Properties[[string]$App.package])) { return [string]$known.name }
    }
    return [string]$App.name
}

# Both lists. A list that could not be read is $null, never empty: an empty one would mean that
# everything was uninstalled.
function Get-UdpInstalledApps {
    param([Parameter(Mandatory)][hashtable]$Context)

    $found = @{ Programs = $null; Store = $null }
    foreach ($part in @(@('Programs', 'Get-UdpInstalledPrograms', 'programs'), @('Store', 'Get-UdpInstalledStoreApps', 'Store apps'))) {
        try { $found[$part[0]] = @(& $part[1]) }
        catch { Write-UdpLog "Windows did not list its $($part[2]): $($_.Exception.Message)" -Level Warning }
    }
    foreach ($part in 'Programs', 'Store') {
        if ($null -ne $found[$part]) { $found[$part] = @(Select-UdpCountedApps -Context $Context -Apps $found[$part]) }
    }
    return $found
}

# The name without its version, to recognise an update: "Python 3.12.1 (64-bit)" and "Python 3.12.2
# (64-bit)" are the same program, "(x64)" and "(x86)" are not.
function Get-UdpPlainAppName {
    param([string]$Name)
    $plain = $Name.ToLowerInvariant() -replace '(?<![\w.])v?\d+(\.\d+)+[\w.+-]*', ' ' -replace '\bupdate \d+\b', ' '
    $plain = (($plain -replace '\s+', ' ') -replace '[\s-]+$', '').Trim()
    if (-not $plain) { return $Name.ToLowerInvariant() }
    return $plain
}

# Which of the apps in $Gone was updated to $New, if any. Several versions of a program can be
# installed side by side (Python 3.9 and 3.12), so it is the one whose version is the most alike.
# Two programs of the same name by different makers are never one.
function Find-UdpReplacedApp {
    param([object[]]$Gone, $New)
    $plain = Get-UdpPlainAppName $New.name
    $maker = Get-UdpPlainPublisher -Name $New.publisher
    $parts = @([string]$New.version -split '\.')
    $found = $null
    $most = -1
    foreach ($app in $Gone) {
        if ((Get-UdpPlainAppName $app.name) -ne $plain) { continue }
        $other = Get-UdpPlainPublisher -Name $app.publisher
        if ($maker -and $other -and $maker -ne $other) { continue }
        $old = @([string]$app.version -split '\.')
        $alike = 0
        while ($alike -lt $parts.Count -and $alike -lt $old.Count -and $parts[$alike] -eq $old[$alike]) { $alike++ }
        if ($alike -gt $most) { $found = $app; $most = $alike }
    }
    return $found
}

# Compares two looks. Uninstalled: what is missing now. Back: which of the apps in $Removed are here
# again. An update often removes the entry of the old version and adds a new one, so a missing app
# with a new one of the same name next to it was updated, not uninstalled.
function Compare-UdpApps {
    param([object[]]$Before, [object[]]$Now, [object[]]$Removed)

    $ids = @{}
    foreach ($app in $Now) { $ids[$app.id] = $true }
    $old = @{}
    foreach ($app in $Before) { $old[$app.id] = $true }

    $gone = New-Object System.Collections.ArrayList
    foreach ($app in $Before) { if (-not $ids.ContainsKey($app.id)) { [void]$gone.Add($app) } }
    $away = New-Object System.Collections.ArrayList
    $back = New-Object System.Collections.ArrayList
    foreach ($app in $Removed) { if ($ids.ContainsKey($app.id)) { [void]$back.Add($app) } else { [void]$away.Add($app) } }

    foreach ($new in $Now) {
        if ($old.ContainsKey($new.id)) { continue }
        $match = Find-UdpReplacedApp -Gone $gone.ToArray() -New $new
        if ($match) { $gone.Remove($match); continue }
        $match = Find-UdpReplacedApp -Gone $away.ToArray() -New $new
        if ($match) { $away.Remove($match); [void]$back.Add($match) }
    }
    return @{ Uninstalled = $gone.ToArray(); Back = $back.ToArray() }
}

# Updated is empty when UDP has never looked before.
function Read-UdpAppList {
    $list = @{ Updated = ''; Installed = @(); Removed = @() }
    $saved = Read-UdpJsonFile -Path (Get-UdpAppListPath) -Valid { param($Content) [bool]$Content.updated }
    if ($saved) {
        $list.Installed = @($saved.installed | Where-Object { $_.id })
        $list.Removed = @($saved.removed | Where-Object { $_.id })
        $list.Updated = [string]$saved.updated
    }
    return $list
}

function Save-UdpAppList {
    param([Parameter(Mandatory)][hashtable]$List)
    $document = [ordered]@{
        version   = 1
        updated   = (Get-Date).ToString('s')
        removed   = @($List.Removed)
        installed = @($List.Installed)
    }
    Write-UdpFileSafely -Path (Get-UdpAppListPath) -Text (ConvertTo-Json -InputObject $document -Depth 5)
}

# Runs an action while no other thread of UDP works with the list.
function Invoke-UdpWithAppList {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][scriptblock]$Action)
    $lock = $Context.AppLock
    if ($lock) { [System.Threading.Monitor]::Enter($lock) }
    try { & $Action }
    finally { if ($lock) { [System.Threading.Monitor]::Exit($lock) } }
}

# Looks at what is installed now, notes what was uninstalled since the last look and returns that.
# $By: what was running meanwhile (a step's name). Empty when it was not a run of UDP.
function Update-UdpAppList {
    param([Parameter(Mandatory)][hashtable]$Context, [string]$By = '')

    $changes = Invoke-UdpWithAppList -Context $Context -Action {
        $list = Read-UdpAppList
        # Also what an earlier version of UDP noted: something that does not count is not uninstalled.
        $list.Installed = @(Select-UdpCountedApps -Context $Context -Apps $list.Installed)
        $list.Removed = @(Select-UdpCountedApps -Context $Context -Apps $list.Removed)
        $found = Get-UdpInstalledApps -Context $Context
        # What could not be read this time counts as unchanged.
        if ($null -eq $found.Programs) { $found.Programs = @($list.Installed | Where-Object { -not (Test-UdpStoreApp $_) }) }
        if ($null -eq $found.Store) { $found.Store = @($list.Installed | Where-Object { Test-UdpStoreApp $_ }) }

        $known = @{}
        foreach ($app in $list.Installed) { $known[$app.id] = $app }
        foreach ($app in $found.Programs) { if ($known.ContainsKey($app.id)) { $app.winget = $known[$app.id].winget } }

        $now = @($found.Programs) + @($found.Store) | Where-Object { $_ }
        $changes = @{ Uninstalled = @(); Back = @() }
        if ($list.Updated) { $changes = Compare-UdpApps -Before $list.Installed -Now $now -Removed $list.Removed }

        $uninstalled = @($changes.Uninstalled | ForEach-Object {
                $entry = $_ | Select-Object -Property *
                $entry | Add-Member -NotePropertyName removed -NotePropertyValue (Get-Date).ToString('s') -Force
                $entry | Add-Member -NotePropertyName by -NotePropertyValue $By -Force
                $entry
            })
        $here = @($changes.Back | ForEach-Object { $_.id })
        $again = @($uninstalled | ForEach-Object { $_.id })
        $list.Removed = @($list.Removed | Where-Object { $here -notcontains $_.id -and $again -notcontains $_.id }) + $uninstalled
        $list.Installed = @($now)
        Save-UdpAppList -List $list
        return @{ Uninstalled = $uninstalled; Back = @($changes.Back) }
    }

    if ($changes.Uninstalled.Count -gt 0) {
        $who = 'outside a run of UDP'
        if ($By) { $who = "by $By" }
        Write-UdpLog "Uninstalled ${who}: $((@($changes.Uninstalled) | ForEach-Object { $_.name }) -join ', '). Noted for ""Put apps back""." -Level Info
    }
    if ($changes.Back.Count -gt 0) { Write-UdpLog "On this PC again: $((@($changes.Back) | ForEach-Object { $_.name }) -join ', ')" -Level Info }
    return @($changes.Uninstalled)
}

# Takes apps off the list of uninstalled ones, once they are back.
function Remove-UdpAppsFromList {
    param([Parameter(Mandatory)][hashtable]$Context, [string[]]$Ids)
    Invoke-UdpWithAppList -Context $Context -Action {
        $list = Read-UdpAppList
        $list.Removed = @($list.Removed | Where-Object { $Ids -notcontains $_.id })
        Save-UdpAppList -List $list
    }
}

# winget's ID for every installed program it can install, by the program's key: Machine\<key> or
# User\<key>. $Text is what "winget list --details" prints. Its labels follow the language of
# Windows, so only the values are read:
#   (1/98) 7-Zip 26.02 (x64) [7zip.7zip]
#   Local Identifier: ARP\Machine\X64\7-Zip
function ConvertFrom-UdpWingetDetails {
    param([string]$Text)
    $ids = @{}
    $id = $null
    foreach ($line in ($Text -split "`r`n|`n|`r")) {
        if ($line -match '^\(\d+/\d+\) .*\[([^\[\]\s]+)\]\s*$') { $id = $Matches[1] }
        elseif ($id -and $line -match 'ARP\\(Machine|User)\\[^\\]+\\(.+?)\s*$') {
            $ids["$($Matches[1])\$($Matches[2])"] = $id
            $id = $null
        }
    }
    return $ids
}

# Asks winget which installed programs it has. An uninstalled program cannot be asked about any more,
# so this is done ahead. Returns nothing when winget cannot tell (it is missing, or older than 1.28, as
# on a new PC); UDP then looks a program up by its name when it is put back.
function Get-UdpWingetIds {
    param([Parameter(Mandatory)][hashtable]$Context, [string]$Version)
    # The answers are kept with the programs, so only a new program is a reason to ask again.
    $list = Invoke-UdpWithAppList -Context $Context -Action { Read-UdpAppList }
    if (@($list.Installed | Where-Object { -not (Test-UdpStoreApp $_) -and $null -eq $_.winget }).Count -eq 0) { return $null }
    $winget = Get-UdpWingetPath
    if (-not $winget) { return $null }
    if ($Version -match '^v?(\d+)\.(\d+)' -and ([int]$Matches[1] -lt 1 -or ([int]$Matches[1] -eq 1 -and [int]$Matches[2] -lt 28))) {
        Write-UdpLog "winget $Version is too old to say which programs it has. UDP looks a program up when you put it back." -Level Detail
        return $null
    }
    $text = Get-UdpProcessText -FilePath $winget -ArgumentList @('list', '--source', 'winget', '--details', '--accept-source-agreements', '--disable-interactivity') -RetryCode $script:WingetCodes.InternalError
    if (-not $text) { return $null }
    $ids = ConvertFrom-UdpWingetDetails -Text $text
    if ($ids.Count -eq 0) { return $null }
    return $ids
}

# Adds that to the programs on the list. A program that was uninstalled while winget was answering
# gets its ID too.
function Set-UdpAppWingetIds {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$Ids)
    Invoke-UdpWithAppList -Context $Context -Action {
        $list = Read-UdpAppList
        foreach ($app in @($list.Installed) + @($list.Removed)) {
            if (Test-UdpStoreApp $app) { continue }
            $id = [string]$Ids[($app.id -replace '^HKLM\d+', 'Machine' -replace '^HKCU', 'User')]
            # winget says nothing about programs that were gone already.
            if ($id -or -not $app.removed) { $app.winget = $id }
        }
        Save-UdpAppList -List $list
    }
}

# When UDP opens, on a background thread: looks at the restore points, brings the list up to date and
# asks winget about the programs. Returns what can be put back.
function Invoke-UdpAppWatch {
    param([Parameter(Mandatory)][hashtable]$Context, [string]$By = '')
    try { Remove-UdpOldRunFolders -Own $Context.Root; Remove-UdpOldFiles }
    catch { Write-UdpLog "Old files could not be removed: $($_.Exception.Message)" -Level Detail }
    if ($Context.Sync) {
        $Context.Sync.RestoreOutcome = Get-UdpRestoreOutcome
        $Context.Sync.WindowsUpdate = Get-UdpWindowsUpdateState
        try { $Context.Sync.LastBoot = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime }
        catch { Write-UdpLog "Windows does not say when it was started: $($_.Exception.Message)" -Level Detail }
        try { $Context.Sync.RestorePoints = @(Get-UdpRestorePoints) }
        catch { Write-UdpLog "Windows does not list its restore points: $($_.Exception.Message)" -Level Detail }
    }
    Update-UdpAppList -Context $Context -By $By | Out-Null
    if ($Context.Sync) {
        try { $Context.Sync.UpdateReview = Get-UdpUpdateReview -Context $Context -LastRun (Get-UdpState).LastRun }
        catch { Write-UdpLog "UDP could not compare the PC with the last report: $($_.Exception.Message)" -Level Detail }
        if ($Context.Sync.UpdateReview) { Write-UdpLog $Context.Sync.UpdateReview -Level Info }
    }
    # After the look, because winget can take a while the first time it runs on a PC.
    $ids = Get-UdpWingetIds -Context $Context -Version ([string]$Context.System.WingetVersion)
    if ($ids) { Set-UdpAppWingetIds -Context $Context -Ids $ids }
    $list = Invoke-UdpWithAppList -Context $Context -Action { Read-UdpAppList }
    $known = 'nothing new to ask winget about'
    if ($ids) { $known = "winget has $($ids.Count) of the programs" }
    Write-UdpLog "Installed now: $($list.Installed.Count) apps and programs ($known). Uninstalled earlier and not back: $($list.Removed.Count)." -Level Detail
    return @(Get-UdpPutBackItems -Context $Context)
}
