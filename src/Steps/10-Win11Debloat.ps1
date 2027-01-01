# Step 1: Win11Debloat by Raphire (https://github.com/Raphire/Win11Debloat).
# Downloads the release that this version of UDP was tested with, checks it against the SHA256 in
# config/tools.json, then either:
# - Defaults: runs it hidden with its recommended settings (-Silent -RunDefaultsLite), its output
#   copied into UDP's log. Apps are only removed if you want that: UDP shows the ones Win11Debloat
#   recommends removing that are on this PC, and passes the ones you leave ticked (-RemoveApps -Apps);
# - Window: opens Win11Debloat's own window, where the user chooses every app and setting, and
#   waits until it is closed. Win11Debloat opens its window when it gets no options other than its
#   "control" parameters (-Language, -LogPath and -WhatIf are among them).
# Both modes pass -Language en-US: UDP and its guide are in English, and without it Win11Debloat
# follows the Windows display language.
# UDP never passes -RunDefaults (it removes all recommended apps without asking), -ForceRemoveEdge (Edge is
# handled by the Edge removal step) and -CreateRestorePoint (UDP has already created one).

function Test-UdpWin11DebloatAvailable {
    param([hashtable]$Context)
    if (-not $Context.System.Internet) { return New-UdpAvailability $false 'No internet connection.' }
    return New-UdpAvailability $true
}

# Downloads, verifies and extracts the release once per UDP session; later calls reuse it.
function Get-UdpWin11DebloatRelease {
    param([Parameter(Mandatory)][hashtable]$Context)

    $cached = $Context.Win11DebloatRelease
    if ($cached -and (Test-Path -LiteralPath $cached.Script)) { return $cached }

    $tool = Get-UdpToolConfig -Context $Context -Id 'win11debloat'
    $release = $tool.githubRelease
    $folder = New-UdpWorkFolder -Context $Context -Name 'win11debloat'
    $zip = Join-Path $folder $release.asset
    Get-UdpCheckedFile -Uri (Get-UdpGitHubFileUrl -Repo $release.repo -Tag $release.tag -Name $release.asset) -OutFile $zip -Label $tool.name -Sha256 $release.sha256 | Out-Null

    $extracted = Join-Path $folder 'extracted'
    Set-UdpStepText 'Unpacking Win11Debloat'
    Expand-UdpZip -Zip $zip -Destination $extracted
    $script = Get-ChildItem -LiteralPath $extracted -Recurse -File -Filter $tool.entryScript | Select-Object -First 1
    if (-not $script) { throw "$($tool.entryScript) was not found in the release archive." }

    $result = [pscustomobject]@{ Tag = $release.tag; Root = $script.DirectoryName; Script = $script.FullName }
    $Context.Win11DebloatRelease = $result
    return $result
}

# Options from the wizard: Mode 'Defaults' (with RemoveDefaultApps) or 'Window'. -AppIds: the apps to
# remove, once you have chosen them. Without them no app is removed, whatever else is chosen.
function Get-UdpWin11DebloatArguments {
    param([hashtable]$Context, [hashtable]$Options, [string[]]$AppIds)

    $tool = Get-UdpToolConfig -Context $Context -Id 'win11debloat'
    $arguments = @()
    if ($Options.Mode -ne 'Window') {
        $arguments += @($tool.defaultsArguments)
        if ($AppIds) { $arguments += @('-RemoveApps', '-Apps', ($AppIds -join ',')) }
    }
    # English, like UDP and its guide. A control parameter: the own-window mode still opens its window.
    if ($tool.language) { $arguments += @($tool.language.argument, $tool.language.value) }
    if ($Context.DryRun) { $arguments += '-WhatIf' }
    return $arguments
}

function Get-UdpWin11DebloatPlan {
    param([hashtable]$Context, [hashtable]$Options)

    $download = "Download Win11Debloat $((Get-UdpToolConfig -Context $Context -Id 'win11debloat').githubRelease.tag) from github.com/Raphire/Win11Debloat and check it against the SHA256 that UDP knows"
    if ($Options.Mode -eq 'Window') {
        return @(
            'Settings and apps: you choose them in Win11Debloat''s own window, in English',
            $download,
            'Show a short guide, then open Win11Debloat''s window and wait until you close it'
        )
    }

    $apps = 'Apps: UDP shows the ones Win11Debloat recommends removing that are on this PC, and you untick what you want to keep'
    $chosen = @('<the apps you leave ticked>')
    if ($Options.RemoveDefaultApps -eq $false) {
        $apps = 'Apps: none of the ones Win11Debloat recommends removing. The Copilot app and the widgets still go with its recommended settings'
        $chosen = @()
    }
    $arguments = @(Get-UdpWin11DebloatArguments -Context $Context -Options $Options -AppIds $chosen)
    return @(
        'Settings: Win11Debloat''s recommended settings',
        $apps,
        $download,
        "Run hidden: Win11Debloat.ps1 $($arguments -join ' ')"
    )
}

function Get-UdpWin11DebloatBriefing {
    return @'
## What you will see
Win11Debloat's own window, in English like this guide. It guides you through three pages: App Removal, System Tweaks and Deployment Settings. Point at an app or a setting to see what it does. A minimized PowerShell window also appears in the taskbar: it is Win11Debloat's console, which shows details while it works. Leave it open; it closes with Win11Debloat.

## Step by step
1. On the first page, leave "Current User" selected, then click "Default Mode" to start from Win11Debloat's recommended choices, or "Custom Mode" to choose everything yourself.
2. App Removal: tick the apps to remove. Leave Microsoft Edge alone: UDP's Edge removal step handles it.
3. System Tweaks: tick the settings to change. Do not tick "Forcefully uninstall Microsoft Edge".
4. Deployment Settings: untick "Create a system restore point", because UDP already created one. Leave "Create a registry backup" ticked.
5. Click "Apply Changes" and wait until Win11Debloat shows "Completed Successfully".
6. Close Win11Debloat's window with the X in the top-right corner.

## Do I need to save?
No. Nothing changes until you click "Apply Changes". If you close the window without applying, nothing is changed.

> Do not restart yet: UDP asks you to restart once at the end. UDP continues automatically when you close Win11Debloat.
'@
}

function Get-UdpWin11DebloatAppsText {
    param([int]$Count)
    return @"
Win11Debloat recommends removing these $Count apps. They are on this PC now. Untick the ones you want to keep.

If you miss one later, start UDP again and click "Put apps back" on the first page. The ones marked "cannot come back" are the exception, so they are not ticked. The Copilot app and the widgets are not in this list: they go with the recommended settings.
"@
}

# Every option UDP uses has to be one that this Win11Debloat.ps1 knows. Without its main options it would
# open its window in a run that nobody can see, or do something else than UDP says.
function Assert-UdpWin11DebloatOptions {
    param([Parameter(Mandatory)][string]$ScriptPath, [string[]]$Arguments)
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$errors)
    # -WhatIf is handled by PowerShell itself.
    $known = @('WhatIf')
    if ($ast.ParamBlock) { $known += @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) }
    $unknown = @($Arguments | Where-Object { $_.StartsWith('-') -and $known -notcontains $_.TrimStart('-') })
    if ($unknown.Count -gt 0) { throw "This version of Win11Debloat does not know $($unknown -join ', '), so UDP did not start it. Nothing was changed." }
}

# Win11Debloat's own list of apps: their names, whether it recommends removing them, and whether it
# removes them with winget. Throws when the list cannot be read.
function Get-UdpWin11DebloatCatalog {
    param([hashtable]$Context, $Release)

    $files = (Get-UdpToolConfig -Context $Context -Id 'win11debloat').appList
    $list = [System.IO.File]::ReadAllText((Join-Path $Release.Root $files.file)) | ConvertFrom-Json
    $texts = $null
    try { $texts = [System.IO.File]::ReadAllText((Join-Path $Release.Root $files.texts)) | ConvertFrom-Json }
    catch { Write-UdpLog "Win11Debloat's app names could not be read: $($_.Exception.Message)" -Level Detail }

    $catalog = @()
    foreach ($entry in @($list.Apps)) {
        $ids = @($entry.AppId | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
        if ($ids.Count -eq 0) { continue }
        $name = $ids[0]
        $description = ''
        $text = $null
        if ($texts) { $text = $texts.PSObject.Properties[$ids[0]] }
        if ($text -and $text.Value.FriendlyName) {
            $name = [string]$text.Value.FriendlyName
            $description = [string]$text.Value.Description
        }
        # Since 2026.12.28 it names the function that removes the app, before that the method.
        $winget = $entry.RemovalMethod -eq 'WinGet' -or ($entry.RemovalFunction -and $entry.RemovalFunction -ne 'Remove-AppxApp')
        $catalog += [pscustomobject]@{ Ids = $ids; Name = $name; Description = $description; Recommended = [bool]$entry.SelectedByDefault; Winget = $winget }
    }
    if (@($catalog | Where-Object { $_.Recommended }).Count -eq 0) { throw 'its app list has a format that UDP does not know' }
    return $catalog
}

# Win11Debloat finds an app by its ID anywhere in the package name.
function Test-UdpPackageThere {
    param([string[]]$Names, [Parameter(Mandatory)][string]$Id)
    foreach ($name in $Names) { if ($name -and $name.IndexOf($Id, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true } }
    return $false
}

# The names of the Store apps on this PC: installed for any user, or waiting for new ones (Windows
# installs "provisioned" apps for everyone who signs in for the first time). -Everybody: throws when Windows
# only lists the ones of this account, because that proves nothing about the others.
function Get-UdpStoreAppNames {
    param([switch]$Everybody)
    try { $packages = @(Get-AppxPackage -AllUsers -ErrorAction Stop) }
    catch {
        if ($Everybody) { throw "Windows did not list the apps of all users ($($_.Exception.Message))" }
        $packages = @(Get-AppxPackage -ErrorAction Stop)
    }
    # An app removed for a user who is not signed in stays listed as "Installed(pending removal)".
    $names = @($packages | Where-Object {
            -not $_.PackageUserInformation -or
            @($_.PackageUserInformation | Where-Object { $_.InstallState -like 'Installed*' -and $_.InstallState -notlike '*pending removal*' }).Count -gt 0
        } | ForEach-Object { $_.Name })
    try { $names += @(Get-AppxProvisionedPackage -Online -ErrorAction Stop | ForEach-Object { $_.DisplayName }) }
    catch {
        if ($Everybody) { throw "Windows did not list the apps it installs for new users ($($_.Exception.Message))" }
        Write-UdpLog "Windows did not list the apps it installs for new users: $($_.Exception.Message)" -Level Detail
    }
    return @($names | Where-Object { $_ } | Sort-Object -Unique)
}

# The apps Win11Debloat recommends removing that are on this PC, found the way it finds them itself
# (the id anywhere in the package name). Not the one it removes with winget, Copilot: that one goes
# with the recommended settings in any case, so there is nothing to choose.
# One that nobody could download again is not ticked.
function Get-UdpWin11DebloatFoundApps {
    param([object[]]$Catalog, [hashtable]$Context)
    $installed = @(Get-UdpStoreAppNames)
    foreach ($app in $Catalog) {
        if (-not $app.Recommended -or $app.Winget) { continue }
        $ids = @($app.Ids | Where-Object { Test-UdpPackageThere -Names $installed -Id $_ })
        if ($ids.Count -eq 0) { continue }
        $description = $app.Description
        $gone = $Context -and (Find-UdpWithdrawnApp -Context $Context -Packages $ids)
        if ($gone) { $description = "CANNOT COME BACK: the Microsoft Store does not offer it any more. $description".Trim() }
        [pscustomobject]@{ Ids = $ids; Name = $app.Name; Description = $description; Checked = (-not $gone) }
    }
}

# What came of it. Win11Debloat only counts its failures, so UDP looks itself which apps are still there:
# Settings: how many settings could not be applied. Left: the apps that are still on this PC. Later: apps
# that go at the next sign-in. Unknown: apps UDP cannot check, because they were removed for somebody else.
# Tried: all of them, by name. Failed: how many removals Win11Debloat itself calls failed.
# Throws when Windows does not list its apps.
function Get-UdpWin11DebloatOutcome {
    param([hashtable]$Context, [object[]]$Catalog, [System.Collections.IList]$Lines, [string[]]$AppIds)

    $outcome = @{ Settings = 0; Left = @(); Later = @(); Unknown = @(); Tried = @(); Failed = 0 }
    $later = @()
    # For whom each app goes. What UDP passes to it goes for everybody.
    $tried = [ordered]@{}
    foreach ($id in $AppIds) { if ($id) { $tried[$id] = 'all users' } }
    $who = 'all users'
    foreach ($line in $Lines) {
        if ($line -match '(\d+) feature change\(s\) failed') { $outcome.Settings = [int]$Matches[1] }
        elseif ($line -match '(\d+) app removal\(s\) failed') { $outcome.Failed = [int]$Matches[1] }
        # "> Removing selected apps for the current user...". Settings that remove apps too (Copilot, widgets)
        # do it for everybody.
        elseif ($line -match '^> ') {
            $who = 'all users'
            if ($line -match '^> Removing selected apps for (.+?)\.*$') { $who = $Matches[1] }
        }
        elseif ($line -match '^Removing (.+)$') {
            # An ID can have spaces, but then it has to be a known one ("Removing leftover files...").
            $id = $Matches[1]
            if (-not $id.Contains(' ') -or @($Catalog | Where-Object { $_.Ids -contains $id }).Count -gt 0) { $tried[$id] = $who }
        }
        # An administrator's program may not remove an app that winget installed for one user only, so
        # Win11Debloat has winget do it at the next sign-in.
        elseif ($line -match 'could not uninstall (.+?) while running as administrator') { $later += $Matches[1] }
    }
    if ($tried.Count -eq 0) { return $outcome }

    $everybody = @()
    if (@($tried.Values | Where-Object { $_ -eq 'all users' }).Count -gt 0) { $everybody = @(Get-UdpStoreAppNames -Everybody) }
    $mine = @()
    if (@($tried.Values | Where-Object { $_ -eq 'the current user' }).Count -gt 0) { $mine = @(Get-AppxPackage -ErrorAction Stop | ForEach-Object { $_.Name }) }
    $programs = $null
    foreach ($id in @($tried.Keys)) {
        $app = $Catalog | Where-Object { $_.Ids -contains $id } | Select-Object -First 1
        $name = $id
        if ($app) { $name = $app.Name }
        $outcome.Tried += $name
        if ($later -contains $id) { $outcome.Later += $name; continue }
        if ($tried[$id] -notin 'all users', 'the current user') { $outcome.Unknown += $name; continue }
        $there = Test-UdpPackageThere -Names $everybody -Id $id
        if ($tried[$id] -eq 'the current user') { $there = Test-UdpPackageThere -Names $mine -Id $id }
        # Copilot is a Store app on some PCs and a program on others.
        if (-not $there -and $app -and $app.Winget) {
            if ($null -eq $programs) { $programs = @(Get-UdpInstalledPrograms | ForEach-Object { $_.name }) }
            $there = $programs -contains $name
        }
        if ($there) { $outcome.Left += $name }
    }
    foreach ($list in 'Tried', 'Left', 'Later', 'Unknown') { $outcome[$list] = @($outcome[$list] | Select-Object -Unique) }
    # Its other IDs, of the same app, have nothing to add to that.
    $outcome.Left = @($outcome.Left | Where-Object { $outcome.Later -notcontains $_ })
    if ($outcome.Failed -gt 0 -and $outcome.Left.Count -eq 0) { Write-UdpLog "Win11Debloat counted $($outcome.Failed) failed app removal(s), but none of these apps is found on this PC any more." -Level Info }
    return $outcome
}

# The result of a finished run with the recommended settings. $Chosen: the names of the apps you wanted to
# go. $ExitCode: 0, or 2 when Win11Debloat says that something did not work.
function New-UdpWin11DebloatResult {
    param([string]$Tag, [hashtable]$Outcome, [string[]]$Chosen, [int]$ExitCode, [string]$LogFolder)

    $problems = @()
    if ($Outcome.Left.Count -gt 0) { $problems += "$($Outcome.Left.Count) app(s) could not be removed ($($Outcome.Left -join ', '))" }
    if ($Outcome.Settings -gt 0) { $problems += "$($Outcome.Settings) setting(s) could not be applied" }
    # It said so in words UDP does not know.
    if ($ExitCode -eq 2 -and $problems.Count -eq 0 -and $Outcome.Failed -eq 0) { $problems += 'it says that something did not work' }
    $later = ''
    if ($Outcome.Later.Count -gt 0) { $later = " $($Outcome.Later -join ', ') goes at your next sign-in." }
    if ($problems.Count -gt 0) {
        return New-UdpStepResult -Status Partial -Message "Win11Debloat $Tag finished, but $($problems -join ' and '). The log shows why.$later Its own log is in $LogFolder."
    }
    $gone = @($Chosen | Where-Object { $_ -and $Outcome.Later -notcontains $_ })
    $text = "Win11Debloat $Tag finished"
    if ($gone.Count -gt 0) { $text += " and removed $($gone.Count) app(s)" }
    return New-UdpStepResult -Status Success -Message "$text.$later Its own log is in $LogFolder."
}

# What a run in Win11Debloat's own window has written into its log.
function Read-UdpWin11DebloatLog {
    param([Parameter(Mandatory)][string]$Folder)
    $path = Join-Path $Folder 'Win11Debloat.log'
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $stream = Invoke-UdpFileRetry { [System.IO.File]::Open($path, 'Open', 'Read', 'ReadWrite') }
    try { $text = (New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)).ReadToEnd() }
    finally { $stream.Dispose() }
    return @($text -split "`r?`n")
}

# The result of a run in Win11Debloat's own window. You see there how it went, but not whether the apps
# are really gone, so UDP reads what it did and looks itself.
function New-UdpWin11DebloatWindowResult {
    param([hashtable]$Context, [object[]]$Catalog, [string]$Tag, [string[]]$Lines, [string]$LogFolder)

    $own = " Its own log is in $LogFolder."
    # Every change starts with "> ". The backup and the restore point change nothing.
    $changes = @($Lines | Where-Object { $_ -match '^> ' -and $_ -notmatch '^> (Creating|Restarting|Attempting)' })
    if ($changes.Count -eq 0) { return New-UdpStepResult -Status Skipped -Message "You closed Win11Debloat without applying anything, so it changed nothing.$own" }

    $outcome = Get-UdpWin11DebloatOutcome -Context $Context -Catalog $Catalog -Lines $Lines -AppIds @()
    $settings = @($changes | Where-Object { $_ -notmatch '^> Removing ' }).Count
    $done = @()
    if ($settings -gt 0) { $done += "$settings setting(s)" }
    # The apps you ticked. Settings such as "disable widgets" remove some more, whether they are there or not.
    $chosen = @()
    $inList = $false
    foreach ($line in $Lines) {
        if ($line -match '^> ') { $inList = $line -match '^> Removing selected apps' }
        elseif ($inList -and $line -match '^Removing (.+)$') {
            $id = $Matches[1]
            $app = $Catalog | Where-Object { $_.Ids -contains $id } | Select-Object -First 1
            if ($app) { $chosen += $app.Name } else { $chosen += $id }
        }
    }
    $chosen = @($chosen | Select-Object -Unique)
    if ($chosen.Count -gt 0) { $done += "the $($chosen.Count) app(s) you chose ($($chosen -join ', '))" }
    elseif ($outcome.Tried.Count -gt 0) { $done += 'the apps that go with them' }
    $problems = @()
    if (@($Lines | Where-Object { $_ -match 'execution was cancelled by the user' }).Count -gt 0) { $problems += 'you stopped it before it was finished' }
    if ($outcome.Left.Count -gt 0) { $problems += "$($outcome.Left.Count) app(s) are still there ($($outcome.Left -join ', '))" }
    if ($outcome.Settings -gt 0) { $problems += "$($outcome.Settings) setting(s) could not be applied" }
    $stopped = @($Lines | Where-Object { $_ -match '^Error: .' })[0]
    if ($stopped) { $problems += "it ended with an error ($($stopped.Substring(7).Trim().TrimEnd('.')))" }

    $later = ''
    if ($outcome.Later.Count -gt 0) { $later = " $($outcome.Later -join ', ') goes at your next sign-in." }
    if ($problems.Count -gt 0) { return New-UdpStepResult -Status Partial -Message "Win11Debloat $Tag was at work, but $($problems -join ' and ').$later$own" }
    $checked = ''
    if ($outcome.Unknown.Count -gt 0) { $checked = " UDP cannot check another person's apps: $($outcome.Unknown -join ', ')." }
    elseif ($outcome.Tried.Count -gt $outcome.Later.Count) { $checked = ' UDP checked: these apps are gone.' }
    return New-UdpStepResult -Status Success -Message "Win11Debloat $Tag took care of $($done -join ' and ').$checked$later$own"
}

# Win11Debloat restarts Explorer at the end, and Windows brings it back by itself. If not, the screen would
# stay empty.
function Restore-UdpExplorer {
    $session = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    foreach ($look in 1..20) {
        if (@(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }).Count -gt 0) { return }
        Start-Sleep -Milliseconds 250
    }
    Write-UdpLog 'Explorer did not come back by itself: starting it.' -Level Info
    Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe')
}

function Invoke-UdpWin11Debloat {
    param([hashtable]$Context, [hashtable]$Options)

    $release = Get-UdpWin11DebloatRelease -Context $Context

    # Win11Debloat writes its own transcript. Every run gets a folder of its own, next to UDP's logs.
    $logFolder = Join-Path $Context.LogDir "Win11Debloat\$(Format-UdpTime 'yyyyMMdd_HHmmss')"
    while (Test-Path -LiteralPath $logFolder) { $logFolder += '_' }
    New-Item -ItemType Directory -Path $logFolder -Force | Out-Null
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if ($Options.Mode -eq 'Window') { return Invoke-UdpWin11DebloatWindow -Context $Context -Options $Options -Release $release -LogFolder $logFolder -PowerShell $powershell }

    # Which apps go? Win11Debloat removes them without asking, so UDP asks first. When UDP cannot show them,
    # none goes.
    $catalog = @()
    $chosen = @()
    $noList = ''
    $wanted = $Options.RemoveDefaultApps -ne $false
    Start-UdpActivity
    Set-UdpActivity -Text 'Looking for the apps Win11Debloat recommends removing'
    Set-UdpStepText 'Looking for the apps Win11Debloat recommends removing'
    $found = @()
    try {
        $catalog = @(Get-UdpWin11DebloatCatalog -Context $Context -Release $release)
        if ($wanted) { $found = @(Get-UdpWin11DebloatFoundApps -Catalog $catalog -Context $Context) }
    }
    catch {
        $noList = $_.Exception.Message
        Write-UdpLog "UDP cannot show the apps Win11Debloat recommends removing ($noList)." -Level Warning
    }
    finally { Stop-UdpActivity }

    if ($wanted -and -not $noList) {
        if ($found.Count -eq 0) { Write-UdpLog 'None of the apps Win11Debloat recommends removing is on this PC.' -Level Info }
        elseif ($Context.DryRun) { Write-UdpLog "[dry run] would let you choose which of these $($found.Count) apps to remove: $(($found | ForEach-Object { $_.Name }) -join ', ')" -Level DryRun }
        else {
            $answer = Request-UdpDecision -Context $Context -Kind 'Confirm' -Title 'Which apps should go?' -Body (Get-UdpWin11DebloatAppsText -Count $found.Count) -Choices $found -Buttons @(
                (New-UdpButton 'remove' 'Remove the ticked apps' -Primary),
                (New-UdpButton 'keep' 'Keep all apps'))
            if ($answer -eq 'keep') { foreach ($app in $found) { $app.Checked = $false } }
            elseif ($answer -ne 'remove') { return New-UdpStepResult -Status Skipped -Message 'Not started: UDP was being closed.' }
            foreach ($group in @(@($true, 'You chose to remove'), @($false, 'You keep'))) {
                $names = @($found | Where-Object { $_.Checked -eq $group[0] } | ForEach-Object { $_.Name })
                if ($names.Count -gt 0) { Write-UdpLog "$($group[1]): $($names -join ', ')" -Level Info }
            }
        }
        $chosen = @($found | Where-Object { $_.Checked })
    }
    $appIds = @($chosen | ForEach-Object { $_.Ids })

    # @() keeps a list of one argument a list, so += adds items instead of joining text.
    $arguments = @(Get-UdpWin11DebloatArguments -Context $Context -Options $Options -AppIds $appIds) + @('-LogPath', $logFolder)
    Assert-UdpWin11DebloatOptions -ScriptPath $release.Script -Arguments $arguments

    $lines = New-Object System.Collections.ArrayList
    $doing = 'Changing settings'
    if ($chosen.Count -gt 0) { $doing = 'Removing apps and changing settings' }
    if ($Context.DryRun) { $doing = 'Asking Win11Debloat what it would change' }
    Set-UdpStepText $doing
    $exitCode = Invoke-UdpProcess -FilePath $powershell -Label 'Win11Debloat' -Lines $lines -WorkingDirectory $release.Root -ArgumentList (
        @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $release.Script) + $arguments)
    Restore-UdpExplorer

    if ($exitCode -eq $script:UdpStoppedCode) {
        return New-UdpStepResult -Status Failed -Message "You stopped Win11Debloat before it was finished, so only a part of its changes was made. Its own log is in $logFolder."
    }
    # 0: done. 2: done, but something did not work; the check below says what.
    if ($exitCode -notin 0, 2) {
        return New-UdpStepResult -Status Failed -Message "Win11Debloat ended with code $exitCode, so it did not finish. Its own log is in $logFolder."
    }
    if ($Context.DryRun) {
        return New-UdpStepResult -Status Success -Message "Win11Debloat $($release.Tag) ran in preview mode (-WhatIf); nothing was changed."
    }
    Set-UdpStepText 'Checking what Win11Debloat did'
    try { $outcome = Get-UdpWin11DebloatOutcome -Context $Context -Catalog $catalog -Lines $lines -AppIds $appIds }
    catch {
        Write-UdpLog ($_ | Out-String).Trim() -Level Warning
        return New-UdpStepResult -Status Partial -Message "Win11Debloat $($release.Tag) finished, but UDP could not check what it did: $($_.Exception.Message) Its own log is in $logFolder."
    }
    $result = New-UdpWin11DebloatResult -Tag $release.Tag -Outcome $outcome -Chosen @($chosen | ForEach-Object { $_.Name }) -ExitCode $exitCode -LogFolder $logFolder
    if ($wanted -and $noList) {
        return New-UdpStepResult -Status Partial -Message "UDP could not show you Win11Debloat's list of apps, so none of them was removed. (The Copilot app and the widgets still go with the recommended settings.) To remove some, run this step again and choose Win11Debloat's own window. $($result.Message)"
    }
    return $result
}

# The step with Win11Debloat's own window.
function Invoke-UdpWin11DebloatWindow {
    param([hashtable]$Context, [hashtable]$Options, $Release, [string]$LogFolder, [string]$PowerShell)

    $arguments = @(Get-UdpWin11DebloatArguments -Context $Context -Options $Options) + @('-LogPath', $LogFolder)
    Assert-UdpWin11DebloatOptions -ScriptPath $Release.Script -Arguments $arguments
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would show the Win11Debloat guide, then open its window: $PowerShell -NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$($Release.Script)`" $($arguments -join ' ')" -Level DryRun
        return New-UdpStepResult -Status Success -Message "Dry run: Win11Debloat $($Release.Tag) downloaded and checked; its window was not opened."
    }

    # Win11Debloat does not say which apps nobody could download again.
    $body = Get-UdpWin11DebloatBriefing
    try { $gone = @(Get-UdpInstalledStoreApps | ForEach-Object { (Find-UdpWithdrawnApp -Context $Context -Packages $_.package).name } | Where-Object { $_ } | Sort-Object -Unique) } catch { $gone = @() }
    if ($gone.Count -gt 0) { $body = "> Careful with these apps on this PC: $($gone -join ', '). The Microsoft Store does not offer them any more, so they cannot come back. Leave them unticked if you use them.`r`n`r`n$body" }
    $answer = Request-UdpDecision -Context $Context -Kind 'Briefing' -Title 'Win11Debloat' -Body $body -Buttons @(
        (New-UdpButton 'launch' 'Open Win11Debloat' -Primary),
        (New-UdpButton 'skip' 'Skip this step'))
    if ($answer -ne 'launch') { return New-UdpStepResult -Status Skipped -Message 'Skipped by you.' }

    # Win11Debloat's window belongs to this PowerShell process. Its console starts minimized,
    # as Win11Debloat's own launcher does, so its "see console for details" messages still work.
    $run = Invoke-UdpInteractiveProcess -FilePath $PowerShell -Label 'Win11Debloat' -WorkingDirectory $Release.Root -ArgumentList (
        @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Minimized', '-File', $Release.Script) + $arguments)
    Restore-UdpExplorer

    if ($run.ExitCode -ne 0) {
        return New-UdpStepResult -Status Failed -Message "Win11Debloat's window closed with exit code $($run.ExitCode). Its own log is in $LogFolder."
    }
    $result = New-UdpToolResult -Run $run -Name "Win11Debloat $($Release.Tag)"
    if ($result.Status -ne 'Success') { return $result }

    Start-UdpActivity
    Set-UdpActivity -Text 'Checking what Win11Debloat did'
    Set-UdpStepText 'Checking what Win11Debloat did'
    try {
        $lines = @(Read-UdpWin11DebloatLog -Folder $LogFolder)
        if (@($lines | Where-Object { $_ }).Count -eq 0) { throw 'it wrote no log.' }
        $catalog = @(Get-UdpWin11DebloatCatalog -Context $Context -Release $Release)
        return New-UdpWin11DebloatWindowResult -Context $Context -Catalog $catalog -Tag $Release.Tag -Lines $lines -LogFolder $LogFolder
    }
    catch {
        Write-UdpLog ($_ | Out-String).Trim() -Level Warning
        return New-UdpStepResult -Status Partial -Message "Win11Debloat $($Release.Tag) was opened and closed, but UDP could not check what it did: $($_.Exception.Message)"
    }
    finally { Stop-UdpActivity }
}
