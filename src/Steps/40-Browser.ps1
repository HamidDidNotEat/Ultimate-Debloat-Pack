# Step 4: alternative browser (Firefox, Chrome or Brave) and optional privacy extensions.
# Extensions are added through the browser's own enterprise policy "ExtensionSettings" with
# installation_mode "normal_installed": installed automatically, and you can still disable them.
# UDP records every extension it adds in state.json, so "Revert browser policies" removes
# exactly those and nothing that was configured before.
# Chrome and Brave get English as their recommended language (you can still change it), like UDP;
# Firefox is installed in English already.
# Windows does not let programs change the default browser: UDP opens Settings and shows what to click.

function Test-UdpBrowserAvailable {
    param([hashtable]$Context)
    if (-not $Context.System.Internet) { return New-UdpAvailability $false 'No internet connection.' }
    return New-UdpAvailability $true
}

function Get-UdpBrowserConfig {
    param([hashtable]$Context, [string]$BrowserId)
    $tool = Get-UdpToolConfig -Context $Context -Id 'browser'
    $browser = $tool.browsers.$BrowserId
    if (-not $browser) { throw "Unknown browser '$BrowserId'." }
    return $browser
}

function Get-UdpSelectedExtensions {
    param($Browser, [hashtable]$Options)
    if (-not $Options.Extensions) { return @() }
    return @($Browser.extensions | Where-Object { @($Options.ExtensionIds) -contains $_.id })
}

function Get-UdpBrowserPlan {
    param([hashtable]$Context, [hashtable]$Options)
    $browser = Get-UdpBrowserConfig -Context $Context -BrowserId $Options.Browser
    $lines = @("Install $($browser.name) with winget ($($browser.winget)), or skip if it is already installed")
    $extensions = @(Get-UdpSelectedExtensions -Browser $browser -Options $Options)
    if ($extensions.Count -gt 0) {
        $lines += "Add extensions through the $($browser.name) ExtensionSettings policy ($($browser.policy.installationMode)): $(($extensions | ForEach-Object { $_.name }) -join ', ')"
        $lines += "Registry: $($browser.policy.key)\$($browser.policy.valueName)"
    }
    if ($browser.languagePolicy) {
        $lines += "Language: English, recommended through the $($browser.name) policy $($browser.languagePolicy.valueName), so you can still change it in $($browser.name)'s settings"
    }
    if ($Options.Taskbar) {
        $lines += "Taskbar: replace Edge with $($browser.name) through the taskbar layout policy, applied at the next sign-in (you can still unpin anything later)"
    }
    if ($Options.SetDefault) { $lines += "Open Settings > Default apps and show you the click that makes $($browser.name) your default browser" }
    return $lines
}

# For everybody, for you only, or in a folder of its own: then it is found where browsers register
# themselves with Windows. A test version (Beta, Nightly...) is another browser.
function Test-UdpBrowserInstalled {
    param($Browser)
    foreach ($path in @($Browser.exePaths)) {
        if (Test-Path -LiteralPath (Expand-UdpPath $path)) { return $true }
    }
    return (@(Get-UdpRegisteredBrowsers | Where-Object { $_.Key -like $Browser.startMenuInternet -and "$($_.Key) $($_.Name)" -notmatch '\b(Beta|Dev|Developer|Nightly|Canary|SxS)\b' }).Count -gt 0)
}

# With winget, and if that does not work with the browser's own setup. Returns '' once it is installed,
# otherwise why not, in plain words.
function Install-UdpBrowser {
    param([hashtable]$Context, $Browser)

    $reasons = @()
    if (Get-UdpWingetPath) {
        $install = Install-UdpWingetPackage -Context $Context -Id $Browser.winget -Label $Browser.name
        if ($Context.DryRun) { return '' }
        if (Test-UdpBrowserInstalled -Browser $Browser) { return '' }
        if ($install.ExitCode -eq $script:UdpStoppedCode) { return 'You stopped the installation.' }
        if ($install.Success) { $reasons += 'winget says that it is installed, but it is not on this PC.' }
        else { $reasons += Get-UdpWingetProblem -Code $install.ExitCode }
        Write-UdpLog "winget could not install $($Browser.name): $($reasons[0]) Trying its official setup." -Level Warning
    }
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would download and install $($Browser.name) from $($Browser.direct.url)" -Level DryRun
        return ''
    }
    if ($Context.System.Architecture -eq 'x86') { return ((@($reasons) + 'Its official setup needs a 64-bit Windows.') -join ' ') }
    $code = Install-UdpBrowserDirect -Context $Context -Browser $Browser
    if (Test-UdpBrowserInstalled -Browser $Browser) { return '' }
    if ($code -eq $script:UdpStoppedCode) { $reasons += 'You stopped its official setup.' }
    else { $reasons += "Its official setup ended with code $code." }
    return ($reasons -join ' ')
}

# Downloads, checks and runs the browser's own setup. Returns its exit code.
function Install-UdpBrowserDirect {
    param([hashtable]$Context, $Browser)

    $folder = New-UdpWorkFolder -Context $Context -Name 'browser'
    $installer = Join-Path $folder $Browser.direct.fileName
    Get-UdpCheckedFile -Uri $Browser.direct.url -OutFile $installer -Label $Browser.name -Signer $Browser.integrity.expectedSigner | Out-Null

    Set-UdpStepText "Installing $($Browser.name)"
    $program = $installer
    $arguments = @($Browser.direct.silentArguments)
    if ($installer -like '*.msi') {
        $program = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        $arguments = @('/i', $installer) + $arguments
    }
    return (Invoke-UdpProcess -FilePath $program -ArgumentList $arguments -Label "$($Browser.name) installer" -Name "The installation of $($Browser.name)" -StopText 'Stop the installation' -Activity "Installing $($Browser.name)")
}

# ---------------------------------------------------------------- policies

# Reads an ExtensionSettings policy value as an object (empty object if the value is not set).
function Read-UdpExtensionPolicy {
    param([string]$Key, [string]$ValueName)
    $item = Get-ItemProperty -Path $Key -Name $ValueName -ErrorAction SilentlyContinue
    if (-not $item) { return $null }
    $raw = $item.$ValueName
    if ($raw -is [array]) { $raw = $raw -join "`n" }
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return ($raw | ConvertFrom-Json)
}

function Write-UdpExtensionPolicy {
    param([string]$Key, [string]$ValueName, [string]$ValueType, $Policy)
    $json = ConvertTo-Json -InputObject $Policy -Depth 6 -Compress
    if (-not (Test-Path -LiteralPath $Key)) { New-Item -Path $Key -Force -ErrorAction Stop | Out-Null }
    if ($ValueType -eq 'MultiString') {
        New-ItemProperty -Path $Key -Name $ValueName -PropertyType MultiString -Value @($json) -Force -ErrorAction Stop | Out-Null
    }
    else {
        New-ItemProperty -Path $Key -Name $ValueName -PropertyType String -Value $json -Force -ErrorAction Stop | Out-Null
    }
}

# What UDP writes for one extension.
function Get-UdpExtensionSettings {
    param($Policy, $Extension)
    $settings = [ordered]@{ installation_mode = $Policy.installationMode }
    if ($Policy.flavor -eq 'firefox') { $settings.install_url = $Extension.installUrl }
    else { $settings.update_url = $Policy.updateUrl }
    return $settings
}

# Returns the names of the extensions: Added (UDP's policy is set) and Theirs (somebody else has a policy for
# it already, and that one stays). Throws when Windows does not take the policy.
function Set-UdpBrowserExtensionPolicy {
    param([hashtable]$Context, [string]$BrowserId, $Browser, [object[]]$Extensions)

    $policy = $Browser.policy
    $state = Get-UdpState
    $entry = $state.BrowserPolicies | Where-Object { $_.Browser -eq $BrowserId -and $_.Key -eq $policy.key -and $_.ValueName -eq $policy.valueName } | Select-Object -First 1
    $ownedBefore = @()
    if ($entry) { $ownedBefore = @($entry.ExtensionIds) }

    $createdKeys = @(Get-UdpMissingRegistryKeys -Key $policy.key)
    $current = Read-UdpExtensionPolicy -Key $policy.key -ValueName $policy.valueName
    $valueExisted = [bool]$current
    if (-not $current) { $current = New-Object psobject }

    $result = @{ Added = @(); Theirs = @() }
    $added = @()
    foreach ($extension in $Extensions) {
        $existing = $current.PSObject.Properties[$extension.id]
        if ($existing -and $ownedBefore -notcontains $extension.id) {
            Write-UdpLog "$($extension.name) is already configured by an existing policy; UDP leaves it unchanged." -Level Info
            $result.Theirs += $extension.name
            continue
        }
        $settings = Get-UdpExtensionSettings -Policy $policy -Extension $extension
        $current | Add-Member -NotePropertyName $extension.id -NotePropertyValue ([pscustomobject]$settings) -Force
        $added += $extension.id
        $result.Added += $extension.name
        Write-UdpLog "Policy: $($extension.name) ($($extension.id)) -> $($policy.installationMode)" -Level Info
    }

    if ($added.Count -eq 0) { return $result }

    if ($Context.DryRun) {
        $json = ConvertTo-Json -InputObject $current -Depth 6 -Compress
        Write-UdpLog "[dry run] would write $($policy.key)\$($policy.valueName) = $json" -Level DryRun
        return $result
    }

    # Noted first: should something go wrong in between, the revert still knows about it.
    if ($entry) {
        $entry.ExtensionIds = @(@($entry.ExtensionIds) + $added | Select-Object -Unique)
    }
    else {
        $state.BrowserPolicies += @{
            Browser      = $BrowserId
            Key          = $policy.key
            ValueName    = $policy.valueName
            ValueType    = $policy.valueType
            ExtensionIds = $added
            CreatedValue = (-not $valueExisted)
            CreatedKey   = ($createdKeys.Count -gt 0)
            CreatedKeys  = $createdKeys
        }
    }
    Save-UdpState -State $state

    Write-UdpExtensionPolicy -Key $policy.key -ValueName $policy.valueName -ValueType $policy.valueType -Policy $current
    $written = Read-UdpExtensionPolicy -Key $policy.key -ValueName $policy.valueName
    if (@($added | Where-Object { -not $written -or -not $written.PSObject.Properties[$_] }).Count -gt 0) { throw "Windows did not keep the policy for the extensions of $($Browser.name)." }
    return $result
}

# The places in the registry where UDP writes a policy of Windows or of a browser's language, by the name it
# has in state.json: Key, Values (name and what UDP writes) and File. Nothing else is ever reverted, whatever
# state.json says.
function Get-UdpPolicyPlaces {
    param([hashtable]$Context)
    $tool = Get-UdpToolConfig -Context $Context -Id 'browser'
    $file = Join-Path (Get-UdpDataFolder) $tool.taskbarLayout.fileName
    $places = @{ TaskbarLayout = @{ Key = [string]$tool.taskbarLayout.policyKey; Values = @{ StartLayoutFile = $file; LockedStartLayout = 1 }; File = $file } }
    foreach ($browser in $tool.browsers.PSObject.Properties) {
        $policy = $browser.Value.languagePolicy
        if ($policy) { $places["BrowserLanguage-$($browser.Name)"] = @{ Key = [string]$policy.key; Values = @{ [string]$policy.valueName = [string]$policy.value }; File = '' } }
    }
    # Set by earlier versions of UDP only.
    foreach ($old in $tool.retiredPolicies.PSObject.Properties) {
        if (-not $old.Value.policyKey) { continue }
        $file = Join-Path (Get-UdpDataFolder) $old.Value.fileName
        $values = @{}
        foreach ($name in $old.Value.values) { $values[[string]$name] = $file }
        $places[$old.Name] = @{ Key = [string]$old.Value.policyKey; Values = $values; File = $file }
    }
    return $places
}

function Get-UdpRegistryValue {
    param([string]$Key, [string]$Name)
    $item = Get-ItemProperty -LiteralPath $Key -Name $Name -ErrorAction SilentlyContinue
    if ($item) { return $item.$Name }
    return $null
}

# Empty keys that UDP had created, the deepest first: only the key of the policy itself and the ones above it.
function Remove-UdpEmptyKeys {
    param([string[]]$Keys, [string[]]$PolicyKeys)
    # The deepest ones first: a key is only empty once the ones below it are gone.
    foreach ($key in ($Keys | Where-Object { $_ } | Select-Object -Unique | Sort-Object -Property Length -Descending)) {
        if (@($PolicyKeys | Where-Object { "$_\".StartsWith("$key\", [StringComparison]::OrdinalIgnoreCase) }).Count -eq 0 -or -not (Test-Path -LiteralPath $key)) { continue }
        $item = Get-Item -LiteralPath $key -ErrorAction SilentlyContinue
        if (-not $item -or $item.ValueCount -gt 0 -or $item.SubKeyCount -gt 0) { continue }
        Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $key)) { Write-UdpLog "Removed the empty key $key" -Level Info }
    }
}

# Removes the policies UDP created: extensions, browser language and taskbar layout, and the one for the
# default apps of earlier versions (used by the welcome page button and -RevertBrowserPolicies).
# Returns Removed (how many), and Kept: what is still there and why, in plain words. What could not be removed
# stays in state.json, so it can be tried again. In a dry run nothing is removed, only said.
function Remove-UdpBrowserPolicies {
    param([hashtable]$Context)

    $result = @{ Removed = 0; Kept = @() }
    $state = Get-UdpState
    if ($state.BrowserPolicies.Count -eq 0 -and $state.SystemPolicies.Count -eq 0) {
        Write-UdpLog 'No policies created by UDP were found.' -Level Info
        return $result
    }
    $would = ''
    if ($Context.DryRun) { $would = '[dry run] would have ' }
    $places = Get-UdpPolicyPlaces -Context $Context
    $tool = Get-UdpToolConfig -Context $Context -Id 'browser'
    $later = @{ System = @(); Browser = @() }
    # Keys that UDP had made for its policies, and the keys of those policies.
    $created = @()
    $policyKeys = @()

    # Windows policies and browser language policies.
    foreach ($entry in $state.SystemPolicies) {
        $place = $places[$entry.Name]
        if (-not $place -or $place.Key -ne $entry.Key) {
            $result.Kept += "$($entry.Name): UDP does not set such a policy in $($entry.Key), so it does not touch it"
            continue
        }
        $there = @($place.Values.Keys | Where-Object { $null -ne (Get-UdpRegistryValue -Key $place.Key -Name $_) })
        $changed = @($there | Where-Object { [string](Get-UdpRegistryValue -Key $place.Key -Name $_) -ne [string]$place.Values[$_] })
        if ($changed.Count -gt 0) {
            # Values that belong together: half of somebody else's policy would be worse than all of it.
            $result.Kept += "$($entry.Name): somebody has changed it since ($($changed -join ', ') in $($place.Key))"
            continue
        }
        $left = @()
        foreach ($name in $there) {
            if (-not $Context.DryRun) {
                Remove-ItemProperty -LiteralPath $place.Key -Name $name -Force -ErrorAction SilentlyContinue
                if ($null -ne (Get-UdpRegistryValue -Key $place.Key -Name $name)) { $left += $name; continue }
            }
            $result.Removed++
            Write-UdpLog "$($would)removed the policy value $name from $($place.Key) ($($entry.Name))" -Level Info
        }
        if ($left.Count -gt 0) {
            $result.Kept += "$($entry.Name): Windows did not let UDP remove $($left -join ', ') from $($place.Key)"
            $later.System += $entry
            continue
        }
        if ($Context.DryRun) { continue }
        if ($place.File -and (Test-Path -LiteralPath $place.File)) { Remove-Item -LiteralPath $place.File -Force -ErrorAction SilentlyContinue }
        $created += @($entry.CreatedKeys)
        $policyKeys += $place.Key
    }

    foreach ($entry in $state.BrowserPolicies) {
        $browser = $null
        if ($entry.Browser) { $browser = $tool.browsers.($entry.Browser) }
        if (-not $browser -or $browser.policy.key -ne $entry.Key -or $browser.policy.valueName -ne $entry.ValueName) {
            $result.Kept += "Extensions: UDP does not set such a policy in $($entry.Key), so it does not touch it"
            continue
        }
        $policy = $browser.policy
        $current = Read-UdpExtensionPolicy -Key $policy.key -ValueName $policy.valueName
        $gone = @()
        foreach ($id in $entry.ExtensionIds) {
            $present = $null
            if ($current) { $present = $current.PSObject.Properties[$id] }
            if (-not $present) { continue }
            $extension = $browser.extensions | Where-Object { $_.id -eq $id } | Select-Object -First 1
            $name = $id
            if ($extension) { $name = $extension.name }
            # Exactly what UDP writes, or it is somebody else's by now.
            $own = $extension -and (ConvertTo-Json -InputObject $present.Value -Compress) -eq (ConvertTo-Json -InputObject ([pscustomobject](Get-UdpExtensionSettings -Policy $policy -Extension $extension)) -Compress)
            if (-not $own) { $result.Kept += "$name in $($browser.name): somebody has changed its policy since"; continue }
            $gone += $id
        }
        if ($gone.Count -gt 0) {
            if (-not $Context.DryRun) {
                foreach ($id in $gone) { $current.PSObject.Properties.Remove($id) }
                try {
                    if (@($current.PSObject.Properties).Count -eq 0 -and $entry.CreatedValue) { Remove-ItemProperty -LiteralPath $policy.key -Name $policy.valueName -Force -ErrorAction Stop }
                    else { Write-UdpExtensionPolicy -Key $policy.key -ValueName $policy.valueName -ValueType $policy.valueType -Policy $current }
                }
                catch { Write-UdpLog "$($policy.key)\$($policy.valueName): $($_.Exception.Message)" -Level Warning }
                $current = Read-UdpExtensionPolicy -Key $policy.key -ValueName $policy.valueName
                $left = @($gone | Where-Object { $current -and $current.PSObject.Properties[$_] })
                if ($left.Count -gt 0) {
                    $result.Kept += "Extensions of $($browser.name): Windows did not let UDP change $($policy.key)"
                    $later.Browser += $entry
                    continue
                }
            }
            $result.Removed += $gone.Count
            Write-UdpLog "$($would)removed the policy for $($gone -join ', ') from $($policy.key)\$($policy.valueName)" -Level Info
        }
        # Before version 0.1.21 only the key of the policy itself was noted.
        if ($entry.CreatedKey) { $created += @($policy.key) + @($entry.CreatedKeys) }
        $policyKeys += $policy.key
    }

    foreach ($text in $result.Kept) { Write-UdpLog "Left as it is. $text." -Level Warning }
    if ($Context.DryRun) { return $result }
    Remove-UdpEmptyKeys -Keys $created -PolicyKeys $policyKeys
    $state.BrowserPolicies = $later.Browser
    $state.SystemPolicies = $later.System
    Save-UdpState -State $state
    Write-UdpLog "Policy revert finished: $($result.Removed) removed, $($result.Kept.Count) left as they are. Restart the browser, and sign out and in again, to apply." -Level Success
    return $result
}

# Sets a Windows policy value for UDP and looks whether Windows has kept it. If the value already holds
# something else (set by an administrator or another tool), nothing is changed. Returns whether it is set.
function Set-UdpPolicyValue {
    param([string]$Key, [string]$Name, $Value, [ValidateSet('String', 'ExpandString', 'DWord')][string]$Type)
    $current = Get-UdpRegistryValue -Key $Key -Name $Name
    if ($null -ne $current -and [string]$current -ne [string]$Value) {
        Write-UdpLog "$Name in $Key is already set to '$current' by someone else; UDP leaves it alone." -Level Warning
        return $false
    }
    try {
        if (-not (Test-Path -LiteralPath $Key)) { New-Item -Path $Key -Force -ErrorAction Stop | Out-Null }
        New-ItemProperty -Path $Key -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
    }
    catch { Write-UdpLog "Windows did not let UDP set $Name in $($Key): $($_.Exception.Message)" -Level Warning }
    if ([string](Get-UdpRegistryValue -Key $Key -Name $Name) -ne [string]$Value) { return $false }
    Write-UdpLog "Policy: $Name = $Value in $Key" -Level Info
    return $true
}

# Records (or updates) a Windows policy UDP set, so the revert can remove it.
function Add-UdpSystemPolicyState {
    param([hashtable]$Entry)
    $state = Get-UdpState
    $state.SystemPolicies = @($state.SystemPolicies | Where-Object { $_.Name -ne $Entry.Name }) + @($Entry)
    Save-UdpState -State $state
}

# The registry keys that New-Item -Force would create for $Key: the key and its missing parents,
# deepest first, so the revert can remove them in that order.
function Get-UdpMissingRegistryKeys {
    param([string]$Key)
    $missing = @()
    $current = $Key
    while ($current -and -not (Test-Path -LiteralPath $current)) {
        $missing += $current
        $current = Split-Path -Parent $current
    }
    return $missing
}

# ---------------------------------------------------------------- language

# Chrome and Brave: English as the *recommended* interface language (Chromium policy
# ApplicationLocaleValue under ...\Recommended), so the browser opens in English like UDP and you
# can still choose another language in its settings. Firefox has no languagePolicy: UDP installs
# its en-US build. A value set by someone else is left alone (Set-UdpPolicyValue).
# Returns Note (for the result of the step) and Ok.
function Set-UdpBrowserLanguagePolicy {
    param([hashtable]$Context, [string]$BrowserId, $Browser)

    $policy = $Browser.languagePolicy
    if (-not $policy) { return @{ Note = ''; Ok = $true } }
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would set $($policy.valueName) = $($policy.value) in $($policy.key) (recommended: $($Browser.name) opens in English, and you can still change it)" -Level DryRun
        return @{ Note = ''; Ok = $true }
    }

    $name = "BrowserLanguage-$BrowserId"
    $previous = (Get-UdpState).SystemPolicies | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    $current = Get-UdpRegistryValue -Key $policy.key -Name $policy.valueName
    # Somebody else has chosen a language for it, before UDP or since: that is how it is supposed to be.
    if ($null -ne $current -and (-not $previous -or [string]$current -ne [string]$policy.value)) { return @{ Note = ''; Ok = $true } }

    # Recorded only if UDP writes it, now or in an earlier run, so the revert never removes a value that
    # someone else had set already. Before it is written: see Set-UdpBrowserExtensionPolicy.
    $createdKeys = @(Get-UdpMissingRegistryKeys -Key $policy.key)
    if ($previous -and $previous.CreatedKeys) { $createdKeys = @($previous.CreatedKeys) }
    Add-UdpSystemPolicyState -Entry @{ Name = $name; Key = $policy.key; Values = @($policy.valueName); CreatedKeys = $createdKeys; Browser = $BrowserId }
    if (Set-UdpPolicyValue -Key $policy.key -Name $policy.valueName -Value $policy.value -Type String) { return @{ Note = "$($Browser.name) opens in English (you can change its language in its settings)."; Ok = $true } }
    return @{ Note = "$($Browser.name) opens in the language of Windows: its language could not be set."; Ok = $true }
}

# ---------------------------------------------------------------- taskbar

# Windows 11 builds where pins set by the taskbar layout policy can be unpinned for good
# (PinGeneration): 24H2 with KB5060829 (26100.4484), 22H2/23H2 with KB5060826 (22621/22631.5549),
# and every later version. Older builds would put the pins back at every policy refresh.
function Test-UdpTaskbarLayoutSupported {
    param([hashtable]$Context)
    $build = [int]$Context.System.Build
    $ubr = [int]$Context.System.UBR
    if ($build -ge 26200) { return $true }
    if ($build -eq 26100) { return ($ubr -ge 4484) }
    if ($build -eq 22621 -or $build -eq 22631) { return ($ubr -ge 5549) }
    return $false
}

# The browser's own Start menu shortcut: the taskbar layout pins desktop apps by their shortcut.
function Get-UdpBrowserShortcut {
    param($Browser)
    $targets = @($Browser.exePaths | ForEach-Object { (Expand-UdpPath $_).ToLowerInvariant() })
    # It can be in any folder.
    $targets += @(Get-UdpRegisteredBrowsers | Where-Object { $_.Key -like $Browser.startMenuInternet } | ForEach-Object { ([string]$_.Path).ToLowerInvariant() })
    $shell = New-Object -ComObject WScript.Shell
    foreach ($folder in @([Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('Programs')) | Where-Object { $_ }) {
        foreach ($file in (Get-ChildItem -LiteralPath $folder -Filter '*.lnk' -File -ErrorAction SilentlyContinue)) {
            $target = [string]$shell.CreateShortcut($file.FullName).TargetPath
            if ($targets -contains $target.ToLowerInvariant()) { return $file.FullName }
        }
    }
    return $null
}

# As in Windows' own description of this file: the layout counts for everybody on the PC, so a path in it
# begins with a variable. https://learn.microsoft.com/windows/configuration/taskbar/pinned-apps
function ConvertTo-UdpLayoutPath {
    param([Parameter(Mandatory)][string]$Path)
    foreach ($pair in @(@('%ALLUSERSPROFILE%', $env:ProgramData), @('%APPDATA%', $env:APPDATA))) {
        if ($pair[1] -and $Path.StartsWith("$($pair[1])\", [StringComparison]::OrdinalIgnoreCase)) { return ($pair[0] + $Path.Substring($pair[1].Length)) }
    }
    return $Path
}

function New-UdpTaskbarLayoutXml {
    param([object[]]$Pins)
    $lines = @(
        '<?xml version="1.0" encoding="utf-8"?>',
        '<!-- Written by Ultimate Debloat Pack (UDP). Remove it with "Revert browser policies created by UDP". -->',
        '<LayoutModificationTemplate',
        '    xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification"',
        '    xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout"',
        '    xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout"',
        '    xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout"',
        '    Version="1">',
        '  <CustomTaskbarLayoutCollection PinListPlacement="Replace">',
        '    <defaultlayout:TaskbarLayout>',
        '      <taskbar:TaskbarPinList>'
    )
    foreach ($pin in $Pins) {
        $id = [System.Security.SecurityElement]::Escape([string]$pin.id)
        switch ($pin.type) {
            'DesktopApp' { $lines += "        <taskbar:DesktopApp DesktopApplicationID=`"$id`" PinGeneration=`"1`"/>" }
            'DesktopLink' { $lines += "        <taskbar:DesktopApp DesktopApplicationLinkPath=`"$id`" PinGeneration=`"1`"/>" }
            'UWA' { $lines += "        <taskbar:UWA AppUserModelID=`"$id`" PinGeneration=`"1`"/>" }
        }
    }
    $lines += @('      </taskbar:TaskbarPinList>', '    </defaultlayout:TaskbarLayout>', '  </CustomTaskbarLayoutCollection>', '</LayoutModificationTemplate>')
    return ($lines -join "`r`n")
}

# Replaces Edge with the new browser on the taskbar through the taskbar layout policy, the method
# documented for organisations. Windows applies it at the next sign-in. Every pin carries
# PinGeneration="1", so you can unpin anything later and Windows does not put it back.
# Returns Note (for the result of the step) and Ok.
function Set-UdpTaskbarLayout {
    param([hashtable]$Context, [string]$BrowserId, $Browser)

    $layout = (Get-UdpToolConfig -Context $Context -Id 'browser').taskbarLayout
    if (-not (Test-UdpTaskbarLayoutSupported -Context $Context)) {
        Write-UdpLog 'Taskbar: this Windows version cannot apply a taskbar layout that you can change later; the taskbar is left as it is.' -Level Warning
        return @{ Note = 'The taskbar was not changed: that needs a newer Windows 11.'; Ok = $false }
    }

    $shortcut = Get-UdpBrowserShortcut -Browser $Browser
    if (-not $shortcut) {
        if (-not $Context.DryRun) {
            Write-UdpLog "Taskbar: no Start menu shortcut of $($Browser.name) was found to pin; the taskbar is left as it is." -Level Warning
            return @{ Note = "The taskbar was not changed: $($Browser.name) has no shortcut in the Start menu."; Ok = $false }
        }
        $shortcut = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) "$($Browser.name).lnk"
    }

    $pins = @()
    foreach ($pin in $layout.pins) {
        if ($pin.type -eq 'Browser') { $pins += [pscustomobject]@{ type = 'DesktopLink'; id = (ConvertTo-UdpLayoutPath -Path $shortcut) } }
        else { $pins += $pin }
    }
    $xml = New-UdpTaskbarLayoutXml -Pins $pins
    $file = Join-Path (Get-UdpDataFolder) $layout.fileName
    $values = @(
        @{ Name = 'StartLayoutFile'; Value = $file; Type = 'ExpandString' },
        @{ Name = 'LockedStartLayout'; Value = 1; Type = 'DWord' }
    )

    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would write $file and set StartLayoutFile and LockedStartLayout in $($layout.policyKey):`r`n$xml" -Level DryRun
        return @{ Note = ''; Ok = $true }
    }

    # Respect a taskbar layout set by an administrator or another tool.
    foreach ($value in $values) {
        $current = Get-UdpRegistryValue -Key $layout.policyKey -Name $value.Name
        if ($null -ne $current -and [string]$current -ne [string]$value.Value) {
            Write-UdpLog "Taskbar: $($value.Name) is already set to '$current' by someone else; UDP leaves the taskbar alone." -Level Warning
            return @{ Note = 'The taskbar was not changed: somebody else has set a layout for it.'; Ok = $false }
        }
    }

    # Recorded first, see Set-UdpBrowserExtensionPolicy.
    $createdKeys = @(Get-UdpMissingRegistryKeys -Key $layout.policyKey)
    $previous = (Get-UdpState).SystemPolicies | Where-Object { $_.Name -eq 'TaskbarLayout' } | Select-Object -First 1
    if ($previous -and $previous.CreatedKeys) { $createdKeys = @($previous.CreatedKeys) }
    Add-UdpSystemPolicyState -Entry @{ Name = 'TaskbarLayout'; Key = $layout.policyKey; Values = @('StartLayoutFile', 'LockedStartLayout'); CreatedKeys = $createdKeys; File = $file; Version = 1; Browser = $BrowserId }
    Write-UdpFileSafely -Path $file -Text $xml
    foreach ($value in $values) {
        if (Set-UdpPolicyValue -Key $layout.policyKey -Name $value.Name -Value $value.Value -Type $value.Type) { continue }
        # Both or none: one of them alone means something else to Windows.
        foreach ($set in $values) { Remove-ItemProperty -LiteralPath $layout.policyKey -Name $set.Name -Force -ErrorAction SilentlyContinue }
        return @{ Note = 'The taskbar was not changed: Windows did not take the layout for it.'; Ok = $false }
    }
    return @{ Note = "Taskbar: Edge is replaced by $($Browser.name) at the next sign-in. If one of your own pins is missing then, pin it again."; Ok = $true }
}

# ---------------------------------------------------------------- default browser

# The link and file types the browser registers with Windows (its Capabilities key), which are the
# rows Settings > Default apps shows for it.
function Get-UdpBrowserAssociations {
    param($Browser)
    $roots = @('HKLM:\SOFTWARE\Clients\StartMenuInternet', 'HKLM:\SOFTWARE\WOW6432Node\Clients\StartMenuInternet', 'HKCU:\SOFTWARE\Clients\StartMenuInternet')
    $skip = @('PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider')
    foreach ($root in $roots) {
        foreach ($key in (Get-ChildItem -Path $root -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like $Browser.startMenuInternet })) {
            $capabilities = Join-Path $key.PSPath 'Capabilities'
            if (-not (Test-Path -LiteralPath $capabilities)) { continue }
            $name = [string](Get-ItemProperty -LiteralPath $capabilities -ErrorAction SilentlyContinue).ApplicationName
            if (-not $name -or $name.StartsWith('@')) { $name = $Browser.name }
            $list = @()
            foreach ($subKey in 'URLAssociations', 'FileAssociations') {
                $values = Get-ItemProperty -LiteralPath (Join-Path $capabilities $subKey) -ErrorAction SilentlyContinue
                if (-not $values) { continue }
                foreach ($property in $values.PSObject.Properties) {
                    if ($skip -contains $property.Name -or -not $property.Value) { continue }
                    $list += [pscustomobject]@{ Identifier = $property.Name; ProgId = [string]$property.Value }
                }
            }
            if ($list.Count -gt 0) { return [pscustomobject]@{ ApplicationName = $name; Associations = $list } }
        }
    }
    return $null
}

# Where you choose the default browser: the name Settings has for it ("Firefox", not "Mozilla
# Firefox") and the address to open. Direct: it leads to the browser's own page.
function Get-UdpDefaultAppsPage {
    param([hashtable]$Context, $Browser)

    $page = @{ Name = [string]$Browser.settingsName; Uri = [string](Get-UdpToolConfig -Context $Context -Id 'browser').defaultAppsUri; Direct = $false }
    $associations = Get-UdpBrowserAssociations -Browser $Browser
    if ($associations) { $page.Name = [string]$associations.ApplicationName }

    $build = [int]$Context.System.Build
    $ubr = [int]$Context.System.UBR
    if ($build -lt 22000 -or ($build -eq 22000 -and $ubr -lt 1817) -or ($build -eq 22621 -and $ubr -lt 1555)) { return $page }
    foreach ($place in @(@('HKLM:', 'registeredAppMachine'), @('HKCU:', 'registeredAppUser'))) {
        $list = Get-ItemProperty -Path "$($place[0])\SOFTWARE\RegisteredApplications" -ErrorAction SilentlyContinue
        if (-not $list) { continue }
        foreach ($entry in $list.PSObject.Properties) {
            if ([string]$entry.Value -notlike "*\StartMenuInternet\$($Browser.startMenuInternet)\Capabilities") { continue }
            $page.Uri += "?$($place[1])=$([Uri]::EscapeDataString($entry.Name))"
            $page.Direct = $true
            return $page
        }
    }
    return $page
}

# True when web links open in this browser, $false when they open in another one, nothing when
# Windows does not say.
function Test-UdpBrowserIsDefault {
    param($Browser)
    $associations = Get-UdpBrowserAssociations -Browser $Browser
    if (-not $associations) { return $null }
    $own = @($associations.Associations | Where-Object { $_.Identifier -eq 'https' } | ForEach-Object { $_.ProgId })
    $choice = 'HKCU:\SOFTWARE\Microsoft\Windows\Shell\Associations\UrlAssociations\https'
    # Newer versions of Windows 11 keep the choice in the first place.
    foreach ($key in "$choice\UserChoiceLatest\ProgId", "$choice\UserChoice") {
        $current = [string](Get-ItemProperty -Path $key -Name 'ProgId' -ErrorAction SilentlyContinue).ProgId
        if ($current -and $own.Count -gt 0) { return ($own -contains $current) }
    }
    return $null
}

function Get-UdpDefaultBrowserBriefing {
    param([hashtable]$Page, [bool]$Windows11 = $true)
    $name = $Page.Name
    if (-not $Windows11) {
        $steps = @("Under ""Web browser"", click the browser that is there now.", "Click ""$name"" in the list.")
        $hint = "If $name is not in the list, close Settings and open it again."
    }
    elseif ($Page.Direct) {
        $steps = @('Click the button "Set default" at the top of the page.')
        $hint = "Do you see a list of all apps instead? Type ""$name"" in the search box at the top and click it."
    }
    else {
        $steps = @("In the search box at the top, type ""$name"" and click it.", 'Click the button "Set default" at the top of the page.')
        $hint = "If $name is not in the list, close Settings and open it again."
    }
    $steps += 'That is all: UDP notices it and goes on by itself. If it does not, click Continue.'
    $number = 0
    $lines = @('Windows does not let programs set the default browser for you (on purpose), so you do this in its Settings.')
    foreach ($step in $steps) { $number++; $lines += "$number. $step" }
    $lines += "> $hint The buttons in Settings are in the language of your Windows."
    return ($lines -join "`r`n")
}

# Windows does not let a program choose the default browser, so you do it in its Settings, and UDP shows how.
# Returns Note (for the result of the step) and Ok.
function Request-UdpDefaultBrowser {
    param([hashtable]$Context, $Browser)
    $page = Get-UdpDefaultAppsPage -Context $Context -Browser $Browser
    if (-not (Test-UdpBrowserIsDefault -Browser $Browser)) {
        $title = "Make $($page.Name) your default browser"
        $steps = Get-UdpDefaultBrowserBriefing -Page $page -Windows11 ([bool]$Context.System.IsWindows11)
        # First in UDP's own window, like the guide of every tool, so nobody has to look for them.
        $answer = Request-UdpDecision -Context $Context -Kind 'Briefing' -Title $title -Body $steps -Buttons @(
            (New-UdpButton 'open' 'Open Settings' -Primary),
            (New-UdpButton 'skip' 'Not now'))
        if ($answer -eq 'open') {
            Write-UdpLog "Opening $($page.Uri)" -Level Detail
            Start-Process $page.Uri
            $answer = Request-UdpDecision -Context $Context -Kind 'Info' -Beside -Title $title -Body $steps -Until { Test-UdpBrowserIsDefault -Browser $Browser } -Buttons @((New-UdpButton 'continue' 'Continue' -Primary))
            # Settings is still in front.
            if ($Context.Sync) { $Context.Sync.BringToFront = $true }
        }
    }
    # UDP looks itself: the button is easy to miss.
    $how = 'you can still change that in Settings > Apps > Default apps.'
    switch (Test-UdpBrowserIsDefault -Browser $Browser) {
        $true { return @{ Note = "$($page.Name) is your default browser."; Ok = $true } }
        $false { return @{ Note = "$($page.Name) is not your default browser yet: $how"; Ok = $true } }
    }
    return @{ Note = "UDP could not see whether $($page.Name) is your default browser; $how"; Ok = $true }
}

function Invoke-UdpBrowser {
    param([hashtable]$Context, [hashtable]$Options)

    $browser = Get-UdpBrowserConfig -Context $Context -BrowserId $Options.Browser
    $notes = @()
    $allDone = $true

    # 1. Install
    if (Test-UdpBrowserInstalled -Browser $browser) {
        Write-UdpLog "$($browser.name) is already installed; installation skipped." -Level Info
        $notes += "$($browser.name) was already installed."
    }
    else {
        $problem = Install-UdpBrowser -Context $Context -Browser $browser
        if ($problem) { return New-UdpStepResult -Status Failed -Message "$($browser.name) could not be installed. $problem" }
        $notes += "$($browser.name) installed."
    }
    Set-UdpStepText "Setting up $($browser.name)"

    # 2. Extensions
    $extensions = @(Get-UdpSelectedExtensions -Browser $browser -Options $Options)
    if ($extensions.Count -gt 0) {
        try {
            $set = Set-UdpBrowserExtensionPolicy -Context $Context -BrowserId $Options.Browser -Browser $browser -Extensions $extensions
            if ($set.Added.Count -gt 0) { $notes += "Extensions that $($browser.name) installs by itself: $($set.Added -join ', ')." }
            if ($set.Theirs.Count -gt 0) { $notes += "Left as they are, because a policy for them exists already: $($set.Theirs -join ', ')." }
        }
        catch {
            Write-UdpLog ($_ | Out-String).Trim() -Level Warning
            $notes += "The extensions could not be added: $($_.Exception.Message)"
            $allDone = $false
        }
    }

    # 3. Language: English, like UDP (Chrome and Brave; Firefox is installed in English)
    # 4. Taskbar: Edge's pin replaced by the new browser (applied at the next sign-in)
    $settings = @({ Set-UdpBrowserLanguagePolicy -Context $Context -BrowserId $Options.Browser -Browser $browser })
    if ($Options.Taskbar) { $settings += { Set-UdpTaskbarLayout -Context $Context -BrowserId $Options.Browser -Browser $browser } }
    # 5. Default browser
    if ($Options.SetDefault -and -not $Context.DryRun) { $settings += { Request-UdpDefaultBrowser -Context $Context -Browser $browser } }
    foreach ($setting in $settings) {
        try { $done = & $setting }
        catch [System.OperationCanceledException] { throw }
        catch {
            Write-UdpLog ($_ | Out-String).Trim() -Level Warning
            $done = @{ Note = "Something else did not work: $($_.Exception.Message)"; Ok = $false }
        }
        if ($done.Note) { $notes += $done.Note }
        if (-not $done.Ok) { $allDone = $false }
    }

    if ($Context.DryRun) {
        if ($Options.SetDefault) { Write-UdpLog '[dry run] would open Settings > Default apps with instructions' -Level DryRun }
        return New-UdpStepResult -Status Success -Message "Dry run: nothing installed or changed for $($browser.name)."
    }
    $status = 'Success'
    if (-not $allDone) { $status = 'Partial' }
    return New-UdpStepResult -Status $status -Message ($notes -join ' ')
}
