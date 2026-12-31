# Step 1: Win11Debloat by Raphire (https://github.com/Raphire/Win11Debloat).
# Downloads the latest release, checks it against the release's SHA256SUMS, then either:
# - Defaults: runs it hidden with its recommended settings (-Silent -RunDefaultsLite), its output
#   copied into UDP's log. Apps are only removed if you want that: UDP shows the ones Win11Debloat
#   recommends removing that are on this PC, and passes the ones you leave ticked (-RemoveApps -Apps);
# - Window: opens Win11Debloat's own window, where the user chooses every app and setting, and
#   waits until it is closed. Win11Debloat opens its window when it gets no options other than its
#   "control" parameters (-Language, -LogPath and -WhatIf are among them).
# Both modes pass -Language en-US: UDP and its guide are in English, and without it Win11Debloat
# follows the Windows display language.
# UDP never passes -ForceRemoveEdge (Edge is handled by the Edge removal step) and never passes
# -CreateRestorePoint (UDP has already created one).

function Test-UdpWin11DebloatAvailable {
    param([hashtable]$Context)
    if (-not $Context.System.Internet) { return New-UdpAvailability $false 'No internet connection.' }
    return New-UdpAvailability $true
}

# Downloads, verifies and extracts the latest release once per UDP session; later calls reuse it.
# A failed checksum throws a SecurityException so the step is skipped, not retried elsewhere.
function Get-UdpWin11DebloatRelease {
    param([Parameter(Mandatory)][hashtable]$Context)

    $cached = $Context.Win11DebloatRelease
    if ($cached -and (Test-Path -LiteralPath $cached.Script)) { return $cached }

    $tool = Get-UdpToolConfig -Context $Context -Id 'win11debloat'
    $folder = New-UdpWorkFolder -Context $Context -Name 'win11debloat'

    $repo = $tool.githubRelease.repo
    $tag = Get-UdpGitHubLatestTag -Repo $repo
    Write-UdpLog "Win11Debloat release: $tag" -Level Info
    $zipName = $tool.githubRelease.asset
    $sumsName = $tool.githubRelease.checksumsAsset
    $zipPath = Join-Path $folder $zipName
    $sumsPath = Join-Path $folder $sumsName
    Invoke-UdpDownload -Uri (Get-UdpGitHubFileUrl -Repo $repo -Tag $tag -Name $sumsName) -OutFile $sumsPath -Label 'Win11Debloat' | Out-Null
    $expected = Get-UdpHashFromSums -SumsText ([System.IO.File]::ReadAllText($sumsPath)) -FileName $zipName
    if (-not $expected) {
        throw (New-Object System.Security.SecurityException("$sumsName does not list $zipName; skipped for safety."))
    }
    Get-UdpCheckedFile -Uri (Get-UdpGitHubFileUrl -Repo $repo -Tag $tag -Name $zipName) -OutFile $zipPath -Label 'Win11Debloat' -Sha256 $expected | Out-Null

    $extracted = Join-Path $folder 'extracted'
    Set-UdpStepText 'Unpacking Win11Debloat'
    Expand-Archive -LiteralPath $zipPath -DestinationPath $extracted -Force
    $script = Get-ChildItem -LiteralPath $extracted -Recurse -File -Filter $tool.entryScript | Select-Object -First 1
    if (-not $script) { throw "$($tool.entryScript) was not found in the release archive." }

    $result = [pscustomobject]@{ Tag = $tag; Root = $script.DirectoryName; Script = $script.FullName }
    $Context.Win11DebloatRelease = $result
    return $result
}

# Options from the wizard: Mode 'Defaults' (with RemoveDefaultApps) or 'Window'. -AppIds: the apps to
# remove, once you have chosen them.
function Get-UdpWin11DebloatArguments {
    param([hashtable]$Context, [hashtable]$Options, [string[]]$AppIds)

    $tool = Get-UdpToolConfig -Context $Context -Id 'win11debloat'
    $arguments = @()
    if ($Options.Mode -eq 'Window') {
        # Without winget on the PC, Win11Debloat first waits for a key press in its minimized console,
        # and its window never appears. -Silent skips that. Only then: -Silent also turns off its
        # warnings before it removes the Microsoft Store or Windows Terminal.
        if (-not $Context.System.Winget) { $arguments += @($tool.baseArguments) }
    }
    else {
        $arguments += @($tool.baseArguments)
        # -RunDefaultsLite applies the recommended settings without removing any app, -RunDefaults also
        # removes every app it recommends removing.
        if ($AppIds) { $arguments += @('-RunDefaultsLite', '-RemoveApps', '-Apps', ($AppIds -join ',')) }
        elseif ($Options.RemoveDefaultApps -eq $false) { $arguments += '-RunDefaultsLite' }
        else { $arguments += '-RunDefaults' }
    }
    # English, like UDP and its guide. A control parameter: the own-window mode still opens its window.
    if ($tool.language) { $arguments += @($tool.language.argument, $tool.language.value) }
    if ($Context.DryRun) { $arguments += '-WhatIf' }
    return $arguments
}

function Get-UdpWin11DebloatPlan {
    param([hashtable]$Context, [hashtable]$Options)

    $download = 'Download the latest release from github.com/Raphire/Win11Debloat and check it against its SHA256SUMS'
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
        $apps = 'Apps: none removed'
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
1. On the first page, leave "Current User" selected, then click "Default Mode" to start from Win11Debloat's recommended choices, or "Custom Setup" to choose everything yourself.
2. App Removal: tick the apps to remove. Leave Microsoft Edge alone: UDP's Edge removal step handles it.
3. System Tweaks: tick the settings to change. Do not tick "Forcefully uninstall Microsoft Edge".
4. Deployment Settings: untick "Create a system restore point", because UDP already created one. Leave "Create a registry backup" ticked.
5. Click "Apply Changes" and wait until Win11Debloat shows "Changes Applied".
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

# Keeps only options that the downloaded Win11Debloat.ps1 really declares, so a renamed option
# in a future Win11Debloat release is dropped with a warning instead of breaking the run. The value
# that follows an option (-Language en-US, -LogPath <folder>) is kept or dropped with it.
function Select-UdpKnownWin11DebloatArguments {
    param([string]$ScriptPath, [string[]]$Arguments)

    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$errors)
    if (-not $ast.ParamBlock) { return $Arguments }
    $known = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
    # Common parameters such as -WhatIf are handled by PowerShell itself.
    $known += 'WhatIf'

    $kept = @()
    $skipping = $false
    foreach ($argument in $Arguments) {
        if (-not $argument.StartsWith('-')) {
            if (-not $skipping) { $kept += $argument }
            continue
        }
        $name = $argument.TrimStart('-')
        $skipping = $known -notcontains $name
        if ($skipping) {
            Write-UdpLog "Win11Debloat does not know -$name any more; this option is skipped." -Level Warning
            continue
        }
        $kept += $argument
    }
    return $kept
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

# The names of the Store apps on this PC: installed for any user, or waiting for new ones (Windows
# installs "provisioned" apps for everyone who signs in for the first time).
function Get-UdpStoreAppNames {
    try { $packages = @(Get-AppxPackage -AllUsers -ErrorAction Stop) }
    catch { $packages = @(Get-AppxPackage -ErrorAction Stop) }
    # An app removed for a user who is not signed in stays listed as "Installed(pending removal)".
    $names = @($packages | Where-Object {
            -not $_.PackageUserInformation -or
            @($_.PackageUserInformation | Where-Object { $_.InstallState -like 'Installed*' -and $_.InstallState -notlike '*pending removal*' }).Count -gt 0
        } | ForEach-Object { $_.Name })
    try { $names += @(Get-AppxProvisionedPackage -Online -ErrorAction Stop | ForEach-Object { $_.DisplayName }) }
    catch { Write-UdpLog "Windows did not list the apps it installs for new users: $($_.Exception.Message)" -Level Detail }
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
        $ids = @($app.Ids | Where-Object { @($installed -like "*$_*").Count -gt 0 })
        if ($ids.Count -eq 0) { continue }
        $description = $app.Description
        $gone = $Context -and (Find-UdpWithdrawnApp -Context $Context -Packages $ids)
        if ($gone) { $description = "CANNOT COME BACK: the Microsoft Store does not offer it any more. $description".Trim() }
        [pscustomobject]@{ Ids = $ids; Name = $app.Name; Description = $description; Checked = (-not $gone) }
    }
}

# What did not work. Win11Debloat always ends with exit code 0 and only counts its failures in its
# closing lines, so UDP looks itself which apps are still there. Settings: how many settings could
# not be applied. Left: the apps that are still on this PC. Later: apps that go at the next sign-in.
# Unknown: apps nobody could check.
function Get-UdpWin11DebloatOutcome {
    param([hashtable]$Context, [object[]]$Catalog, [System.Collections.IList]$Lines, [string[]]$AppIds)

    $outcome = @{ Settings = 0; Left = @(); Later = @(); Unknown = @() }
    $failed = 0
    $later = @()
    $tried = @($AppIds)
    foreach ($line in $Lines) {
        if ($line -match '(\d+) feature change\(s\) failed') { $outcome.Settings = [int]$Matches[1] }
        elseif ($line -match '(\d+) app removal\(s\) failed') { $failed = [int]$Matches[1] }
        # Some settings remove apps too (Copilot, widgets, Bing search).
        elseif ($line -match '^Removing (.+)$') {
            # An ID can have spaces, but then it has to be a known one ("Removing leftover files...").
            $id = $Matches[1]
            if (-not $id.Contains(' ') -or @($Catalog | Where-Object { $_.Ids -contains $id }).Count -gt 0) { $tried += $id }
        }
        # An administrator's program may not remove an app that winget installed for one user only, so
        # Win11Debloat has winget do it at the next sign-in.
        elseif ($line -match 'could not uninstall (.+?) while running as administrator') { $later += $Matches[1] }
    }

    $installed = @(Get-UdpStoreAppNames)
    foreach ($id in @($tried | Where-Object { $_ } | Select-Object -Unique)) {
        $app = $Catalog | Where-Object { $_.Ids -contains $id } | Select-Object -First 1
        $name = $id
        if ($app) { $name = $app.Name }
        if ($later -contains $id) { $outcome.Later += $name }
        elseif ($app -and $app.Winget) {
            # Copilot is a Store app on some PCs and a program on others.
            if (@($installed -like "*$id*").Count -gt 0) { $outcome.Left += $name; continue }
            # Win11Debloat gives winget 10 seconds to say that the app is gone and counts no answer, or
            # no winget, as a failure. Ask again without a rush before calling it one.
            if ($failed -eq 0) { continue }
            $state = Get-UdpWingetPackageState -Id $id
            if ($state -eq 'Unknown') { $outcome.Unknown += $name }
            elseif ($state -eq 'Installed') { $outcome.Left += $name }
        }
        elseif (@($installed -like "*$id*").Count -gt 0) { $outcome.Left += $name }
    }
    $outcome.Left = @($outcome.Left | Select-Object -Unique)
    $outcome.Later = @($outcome.Later | Select-Object -Unique)
    # Its other IDs, of the same app, have nothing to add to that.
    $outcome.Left = @($outcome.Left | Where-Object { $outcome.Later -notcontains $_ })
    if ($failed -gt 0 -and $outcome.Left.Count -eq 0) { Write-UdpLog "Win11Debloat counted $failed failed app removal(s), but none of these apps is found on this PC any more." -Level Info }
    return $outcome
}

# The result of a finished run with the recommended settings.
function New-UdpWin11DebloatResult {
    param([string]$Tag, [hashtable]$Outcome, [int]$Removed, [string]$LogFolder)

    $problems = @()
    if ($Outcome.Left.Count -gt 0) { $problems += "$($Outcome.Left.Count) app(s) could not be removed ($($Outcome.Left -join ', '))" }
    if ($Outcome.Settings -gt 0) { $problems += "$($Outcome.Settings) setting(s) could not be applied" }
    $later = ''
    if ($Outcome.Later.Count -gt 0) { $later = " $($Outcome.Later -join ', ') goes at your next sign-in." }
    if ($problems.Count -gt 0) {
        return New-UdpStepResult -Status Partial -Message "Win11Debloat $Tag finished, but $($problems -join ' and '). The log shows why.$later Its own log is in $LogFolder."
    }
    $text = "Win11Debloat $Tag finished"
    if ($Removed -gt 0) { $text += " and removed $Removed app(s)" }
    $text += '.'
    if ($Outcome.Unknown.Count -gt 0) { $text += " UDP could not check whether $($Outcome.Unknown -join ', ') is gone, because winget is missing on this PC." }
    return New-UdpStepResult -Status Success -Message "$text$later Its own log is in $LogFolder."
}

# The lines Win11Debloat added to its own log since it was opened. It writes every run into the same
# file, so $From says how long the file was before.
function Read-UdpWin11DebloatLog {
    param([Parameter(Mandatory)][string]$Path, [long]$From)
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $stream = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        if ($stream.Length -lt $From) { $From = 0 }
        [void]$stream.Seek($From, 'Begin')
        $text = (New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)).ReadToEnd()
    }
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

    $names = @($Lines | Where-Object { $_ -match '^Removing \S+$' })
    $outcome = Get-UdpWin11DebloatOutcome -Context $Context -Catalog $Catalog -Lines $Lines -AppIds @()
    # Removed for one user only, the apps are still there for the others: that is no failure.
    if (@($Lines | Where-Object { $_ -match '^> Removing selected apps for ' -and $_ -notmatch 'for all users' }).Count -gt 0) { $outcome.Left = @() }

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
    elseif ($names.Count -gt 0) { $done += 'the apps that go with them' }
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
    if ($names.Count -gt 0) { $checked = ' UDP checked: these apps are gone.' }
    return New-UdpStepResult -Status Success -Message "Win11Debloat $Tag took care of $($done -join ' and ').$checked$later$own"
}

function Invoke-UdpWin11Debloat {
    param([hashtable]$Context, [hashtable]$Options)

    try {
        $release = Get-UdpWin11DebloatRelease -Context $Context
    }
    catch [System.Security.SecurityException] {
        return New-UdpStepResult -Status Skipped -Message $_.Exception.Message
    }

    # Win11Debloat writes its own transcript; keep it next to the UDP logs.
    $logFolder = Join-Path $Context.LogDir 'Win11Debloat'
    if (-not (Test-Path -LiteralPath $logFolder)) { New-Item -ItemType Directory -Path $logFolder -Force | Out-Null }

    # Which apps go? Win11Debloat removes them without asking, so UDP asks first.
    $settings = $Options.Clone()
    $catalog = @()
    $appIds = @()
    $appCount = 0
    if ($Options.Mode -ne 'Window') {
        Start-UdpActivity
        Set-UdpActivity -Text 'Looking for the apps Win11Debloat recommends removing'
        Set-UdpStepText 'Looking for the apps Win11Debloat recommends removing'
        try {
            $catalog = @(Get-UdpWin11DebloatCatalog -Context $Context -Release $release)
            $found = @()
            if ($Options.RemoveDefaultApps -ne $false) { $found = @(Get-UdpWin11DebloatFoundApps -Catalog $catalog -Context $Context) }
        }
        catch {
            $catalog = @()
            Write-UdpLog "UDP cannot show Win11Debloat's recommended apps ($($_.Exception.Message)), so the choice is left to Win11Debloat." -Level Warning
        }
        finally { Stop-UdpActivity }

        if ($catalog.Count -gt 0 -and $Options.RemoveDefaultApps -ne $false) {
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
            $appCount = $chosen.Count
            $appIds = @($chosen | ForEach-Object { $_.Ids })
            $settings.RemoveDefaultApps = $false
        }
    }

    # @() keeps a list of one argument a list, so += adds items instead of joining text.
    $arguments = @(Get-UdpWin11DebloatArguments -Context $Context -Options $settings -AppIds $appIds) + @('-LogPath', $logFolder)
    $arguments = @(Select-UdpKnownWin11DebloatArguments -ScriptPath $release.Script -Arguments $arguments)
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

    if ($Options.Mode -eq 'Window') {
        if ($Context.DryRun) {
            Write-UdpLog "[dry run] would show the Win11Debloat guide, then open its window: $powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$($release.Script)`" $($arguments -join ' ')" -Level DryRun
            return New-UdpStepResult -Status Success -Message "Dry run: Win11Debloat $($release.Tag) downloaded and checked; its window was not opened."
        }

        # Win11Debloat does not say which apps nobody could download again.
        $body = Get-UdpWin11DebloatBriefing
        try { $gone = @(Get-UdpInstalledStoreApps | ForEach-Object { (Find-UdpWithdrawnApp -Context $Context -Packages $_.package).name } | Where-Object { $_ } | Sort-Object -Unique) } catch { $gone = @() }
        if ($gone.Count -gt 0) { $body = "> Careful with these apps on this PC: $($gone -join ', '). The Microsoft Store does not offer them any more, so they cannot come back. Leave them unticked if you use them.`r`n`r`n$body" }
        $answer = Request-UdpDecision -Context $Context -Kind 'Briefing' -Title 'Win11Debloat' -Body $body -Buttons @(
            (New-UdpButton 'launch' 'Open Win11Debloat' -Primary),
            (New-UdpButton 'skip' 'Skip this step'))
        if ($answer -ne 'launch') { return New-UdpStepResult -Status Skipped -Message 'Skipped by you.' }

        $log = Join-Path $logFolder 'Win11Debloat.log'
        $logLength = 0
        if (Test-Path -LiteralPath $log) { $logLength = (Get-Item -LiteralPath $log).Length }

        # Win11Debloat's window belongs to this PowerShell process. Its console starts minimized,
        # as Win11Debloat's own launcher does, so its "see console for details" messages still work.
        $run = Invoke-UdpInteractiveProcess -FilePath $powershell -Label 'Win11Debloat' -WorkingDirectory $release.Root -ArgumentList (
            @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Minimized', '-File', $release.Script) + $arguments)
        if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }

        if ($run.ExitCode -ne 0) {
            return New-UdpStepResult -Status Failed -Message "Win11Debloat's window closed with exit code $($run.ExitCode). Its own log is in $logFolder."
        }
        $result = New-UdpToolResult -Run $run -Name "Win11Debloat $($release.Tag)" -Note " What you applied is in its own log, in $logFolder."
        if ($result.Status -ne 'Success') { return $result }

        Start-UdpActivity
        Set-UdpActivity -Text 'Checking what Win11Debloat did'
        Set-UdpStepText 'Checking what Win11Debloat did'
        try {
            $catalog = @(Get-UdpWin11DebloatCatalog -Context $Context -Release $release)
            $lines = @(Read-UdpWin11DebloatLog -Path $log -From $logLength)
            # Without a word in its log there is nothing to check.
            if (@($lines | Where-Object { $_ }).Count -gt 0) { $result = New-UdpWin11DebloatWindowResult -Context $Context -Catalog $catalog -Tag $release.Tag -Lines $lines -LogFolder $logFolder }
        }
        catch { Write-UdpLog "UDP could not check what Win11Debloat did: $($_.Exception.Message)" -Level Warning }
        finally { Stop-UdpActivity }
        return $result
    }

    $lines = New-Object System.Collections.ArrayList
    $doing = 'Changing settings'
    if ($appCount -gt 0 -or $settings.RemoveDefaultApps) { $doing = 'Removing apps and changing settings' }
    if ($Context.DryRun) { $doing = 'Asking Win11Debloat what it would change' }
    Set-UdpStepText $doing
    $exitCode = Invoke-UdpProcess -FilePath $powershell -Label 'Win11Debloat' -Lines $lines -WorkingDirectory $release.Root -ArgumentList (
        @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $release.Script) + $arguments)

    # Win11Debloat restarts Explorer at the end; make sure it is running again.
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }

    if ($exitCode -ne 0) {
        return New-UdpStepResult -Status Failed -Message "Win11Debloat exited with code $exitCode. Its own log is in $logFolder."
    }
    if ($Context.DryRun) {
        return New-UdpStepResult -Status Success -Message "Win11Debloat $($release.Tag) ran in preview mode (-WhatIf); nothing was changed."
    }
    Set-UdpStepText 'Checking what Win11Debloat did'
    try { $outcome = Get-UdpWin11DebloatOutcome -Context $Context -Catalog $catalog -Lines $lines -AppIds $appIds }
    catch {
        Write-UdpLog "UDP could not check which apps are left: $($_.Exception.Message)" -Level Warning
        $outcome = @{ Settings = 0; Left = @(); Later = @(); Unknown = @() }
    }
    return New-UdpWin11DebloatResult -Tag $release.Tag -Outcome $outcome -Removed $appCount -LogFolder $logFolder
}
