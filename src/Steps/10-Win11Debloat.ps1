# Step 1: Win11Debloat by Raphire (https://github.com/Raphire/Win11Debloat).
# Downloads the latest release, checks it against the release's SHA256SUMS, then either:
# - Defaults: runs it hidden with its recommended settings (-Silent -RunDefaults, or
#   -RunDefaultsLite to keep the apps), its output copied into UDP's log;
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

    $release = Get-UdpGitHubLatestRelease -Repo $tool.githubRelease.repo
    Write-UdpLog "Win11Debloat release: $($release.tag_name)" -Level Info
    $zipAsset = Get-UdpGitHubAsset -Release $release -Name $tool.githubRelease.asset
    $sumsAsset = Get-UdpGitHubAsset -Release $release -Name $tool.githubRelease.checksumsAsset

    $zipPath = Join-Path $folder $zipAsset.name
    $sumsPath = Join-Path $folder $sumsAsset.name
    Invoke-UdpDownload -Uri $sumsAsset.browser_download_url -OutFile $sumsPath | Out-Null
    Invoke-UdpDownload -Uri $zipAsset.browser_download_url -OutFile $zipPath | Out-Null

    $expected = Get-UdpHashFromSums -SumsText ([System.IO.File]::ReadAllText($sumsPath)) -FileName $zipAsset.name
    if (-not $expected) {
        throw (New-Object System.Security.SecurityException("$($sumsAsset.name) does not list $($zipAsset.name); skipped for safety."))
    }
    if (-not (Test-UdpFileHash -Path $zipPath -ExpectedSha256 $expected)) {
        throw (New-Object System.Security.SecurityException('The downloaded Win11Debloat archive does not match the published SHA256; skipped for safety.'))
    }

    $extracted = Join-Path $folder 'extracted'
    Expand-Archive -LiteralPath $zipPath -DestinationPath $extracted -Force
    $script = Get-ChildItem -LiteralPath $extracted -Recurse -File -Filter $tool.entryScript | Select-Object -First 1
    if (-not $script) { throw "$($tool.entryScript) was not found in the release archive." }

    $result = [pscustomobject]@{ Tag = $release.tag_name; Root = $script.DirectoryName; Script = $script.FullName }
    $Context.Win11DebloatRelease = $result
    return $result
}

# Options from the wizard: Mode 'Defaults' (with RemoveDefaultApps) or 'Window'.
function Get-UdpWin11DebloatArguments {
    param([hashtable]$Context, [hashtable]$Options)

    $tool = Get-UdpToolConfig -Context $Context -Id 'win11debloat'
    $arguments = @()
    if ($Options.Mode -ne 'Window') {
        $arguments += @($tool.baseArguments)
        # -RunDefaultsLite applies the same recommended settings without removing any app.
        if ($Options.RemoveDefaultApps -eq $false) { $arguments += '-RunDefaultsLite' }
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

    $apps = 'Apps: Win11Debloat''s recommended selection'
    if ($Options.RemoveDefaultApps -eq $false) { $apps = 'Apps: none removed' }
    $arguments = @(Get-UdpWin11DebloatArguments -Context $Context -Options $Options)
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

    # @() keeps a list of one argument a list, so += adds items instead of joining text.
    $arguments = @(Get-UdpWin11DebloatArguments -Context $Context -Options $Options) + @('-LogPath', $logFolder)
    $arguments = @(Select-UdpKnownWin11DebloatArguments -ScriptPath $release.Script -Arguments $arguments)
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

    if ($Options.Mode -eq 'Window') {
        if ($Context.DryRun) {
            Write-UdpLog "[dry run] would show the Win11Debloat guide, then open its window: $powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$($release.Script)`" $($arguments -join ' ')" -Level DryRun
            return New-UdpStepResult -Status Success -Message "Dry run: Win11Debloat $($release.Tag) downloaded and checked; its window was not opened."
        }

        $answer = Request-UdpDecision -Context $Context -Kind 'Briefing' -Title 'Win11Debloat' -Body (Get-UdpWin11DebloatBriefing) -Buttons @(
            (New-UdpButton 'launch' 'Open Win11Debloat' -Primary),
            (New-UdpButton 'skip' 'Skip this step'))
        if ($answer -ne 'launch') { return New-UdpStepResult -Status Skipped -Message 'Skipped by you.' }

        # Win11Debloat's window belongs to this PowerShell process. Its console starts minimized,
        # as Win11Debloat's own launcher does, so its "see console for details" messages still work.
        $exitCode = Invoke-UdpInteractiveProcess -FilePath $powershell -WorkingDirectory $release.Root -ArgumentList (
            @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Minimized', '-File', $release.Script) + $arguments)
        if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }

        if ($exitCode -ne 0) {
            return New-UdpStepResult -Status Failed -Message "Win11Debloat's window closed with exit code $exitCode. Its own log is in $logFolder."
        }
        return New-UdpStepResult -Status Success -Message "Win11Debloat $($release.Tag) was opened and closed. What you applied is in its own log, in $logFolder."
    }

    $exitCode = Invoke-UdpProcess -FilePath $powershell -Label 'Win11Debloat' -WorkingDirectory $release.Root -ArgumentList (
        @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $release.Script) + $arguments)

    # Win11Debloat restarts Explorer at the end; make sure it is running again.
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }

    if ($exitCode -ne 0) {
        return New-UdpStepResult -Status Failed -Message "Win11Debloat exited with code $exitCode. Its own log is in $logFolder."
    }
    $note = "Win11Debloat $($release.Tag) finished. Its own log is in $logFolder."
    if ($Context.DryRun) { $note = "Win11Debloat $($release.Tag) ran in preview mode (-WhatIf); nothing was changed." }
    return New-UdpStepResult -Status Success -Message $note
}
