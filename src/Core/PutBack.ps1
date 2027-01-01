# Putting uninstalled apps back: where each one comes from, and installing it again. Only official
# sources, listed in config/apps.json:
#   store    the Microsoft Store, through winget
#   winget   winget's own catalogue; winget checks every file against the checksum in it
#   office   Microsoft's own setup for Office programs, checked by its signature
#   page     UDP cannot install it by itself and only opens its page
# The apps come from the list of what was uninstalled (Apps.ps1). config/apps.json adds the ones many
# people miss, for a PC where they were uninstalled before UDP kept a list.

# The Microsoft Store itself (its Store ID in config/apps.json): it can come back without winget.
$script:UdpStoreAppId = '9WZDNCRFJBMP'

# ---------------------------------------------------------------- what can be put back

# Office programs have one entry per language, named after Microsoft's product ID, for example
# "O365HomePremRetail - en-us". Returns nothing for every other program.
function Get-UdpOfficeProduct {
    param($App)
    if ([string]$App.id -match '^HKLM\d+\\(\w+(?:Retail|Volume)) - ([A-Za-z]{2,3}(?:-[A-Za-z0-9]+)*)$') {
        return @{ Product = $Matches[1]; Language = $Matches[2] }
    }
    return $null
}

# The entry of config/apps.json for an app, if it has one.
function Find-UdpKnownApp {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$App)
    $office = Get-UdpOfficeProduct -App $App
    foreach ($known in $Context.Config.apps.apps) {
        if (Test-UdpStoreApp $App) {
            if ((@($known.packages) + @($known.replaces)) -contains $App.package) { return $known }
        }
        elseif ($office -and $known.office -eq $office.Product) { return $known }
        elseif ($known.program -and $App.name -match $known.program) { return $known }
    }
    return $null
}

# An app the Store does not offer any more, by one of its package names or a part of it. Once it is
# removed, nobody can download it again.
function Find-UdpWithdrawnApp {
    param([Parameter(Mandatory)][hashtable]$Context, [string[]]$Packages)
    foreach ($app in $Context.Config.apps.withdrawn) {
        foreach ($package in $Packages) { if ($package -and $app.package -like "*$package*") { return $app } }
    }
    return $null
}

# Is an app of config/apps.json on this PC? $Installed: the installed apps of the list.
function Test-UdpKnownAppInstalled {
    param([Parameter(Mandatory)]$Known, [object[]]$Installed)
    if ($Known.appPath) {
        # The entry can stay behind after an uninstall, so the program itself has to be there.
        $program = (Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$($Known.appPath)" -ErrorAction SilentlyContinue).'(default)'
        if ($program -and (Test-Path -LiteralPath ([string]$program).Trim('"'))) { return $true }
    }
    if ($Known.folder -and (Test-Path -LiteralPath (Expand-UdpPath $Known.folder))) { return $true }
    foreach ($app in $Installed) {
        if (Test-UdpStoreApp $app) { if (@($Known.packages) -contains $app.package) { return $true } }
        elseif ($Known.program -and $app.name -match $Known.program) { return $true }
    }
    return $false
}

# How an app comes back. Id can still be empty for the methods store and winget: it is then looked up
# when the app is put back. Page: what UDP opens when it cannot install the app by itself.
function Get-UdpPutBackWay {
    param([Parameter(Mandatory)][hashtable]$Context, $App, $Known, [string[]]$Languages)

    $way = @{ Method = 'page'; Id = ''; Also = @(); Languages = @($Languages); Family = ''; Publisher = ''; Page = ''; PageLabel = 'Open its website' }
    $pages = $Context.Config.apps.storePages
    $office = $null
    if ($App) {
        $office = Get-UdpOfficeProduct -App $App
        $way.Page = [string](Get-UdpWebAddress ([string]$App.site))
        $way.Publisher = [string]$App.publisher
    }

    if ($Known -and $Known.page) { $way.Page = [string]$Known.page }

    if ($office -or ($Known -and $Known.office)) {
        $way.Id = [string]$Known.office
        if ($office) { $way.Id = $office.Product }
        $way.Page = [string]$Context.Config.apps.officeSetup.page
        # The license of a volume edition comes from a company or school, which installs it too.
        if ($way.Id -notlike '*Volume') { $way.Method = 'office' }
    }
    elseif ($App -and $App.winget) { $way.Method = 'winget'; $way.Id = [string]$App.winget }
    elseif ($Known -and $Known.store) { $way.Method = 'store'; $way.Id = [string]$Known.store }
    elseif ($Known -and $Known.winget) { $way.Method = 'winget'; $way.Id = [string]$Known.winget }
    elseif (Test-UdpStoreApp $App) {
        $way.Method = 'store'
        $way.Family = ([string]$App.id).Substring(6)
        $more = $Context.Config.apps.moreApps | Where-Object { $_.package -eq $App.package } | Select-Object -First 1
        if ($more) { $way.Id = [string]$more.store; if ($more.storeOnly) { $Known = $more } }
    }
    elseif ([string]$App.id -match '\\Steam App (\d+)$') { $way.Page = "steam://install/$($Matches[1])"; $way.PageLabel = 'Open Steam' }
    elseif ($null -eq $App.winget) { $way.Method = 'winget' }

    if ($way.Method -eq 'store') {
        $way.PageLabel = 'Open the Store'
        if ($way.Id) { $way.Page = $pages.product -f $way.Id } else { $way.Page = $pages.search -f [Uri]::EscapeDataString([string]$App.name) }
    }
    if ($way.Method -in 'store', 'winget' -and -not $Context.System.Winget -and $way.Id -ne $script:UdpStoreAppId) { $way.Method = 'page' }
    if ($Known -and $Known.storeOnly) { $way.Method = 'page' }
    if (-not $Known -and (Test-UdpStoreApp $App) -and (Find-UdpWithdrawnApp -Context $Context -Packages $App.package)) {
        $way.Method = 'page'
        $way.Page = $pages.search -f [Uri]::EscapeDataString([string]$App.name)
        $way.PageLabel = 'Look for something similar'
    }
    return $way
}

# The Store IDs of the parts of a known app that are not on this PC.
function Get-UdpMissingParts {
    param($Known, [object[]]$Installed)
    if (-not $Known -or -not $Known.parts) { return }
    foreach ($part in $Known.parts.PSObject.Properties) {
        if (@($Installed | Where-Object { $_.package -eq $part.Name }).Count -eq 0) { [string]$part.Value }
    }
}

function Format-UdpDay {
    param($Date)
    return ([datetime]$Date).ToString('d MMMM yyyy', [System.Globalization.CultureInfo]::InvariantCulture)
}

# Everything the window "Put apps back" shows. First the uninstalled apps (Known is $false), by name,
# with the ones UDP cannot install by itself at the end; then the apps of config/apps.json that are
# not on this PC. Ids: the entries of the list that an app stands for. Label: what is installed.
function Get-UdpPutBackItems {
    param([Parameter(Mandatory)][hashtable]$Context)

    $list = Invoke-UdpWithAppList -Context $Context -Action { Read-UdpAppList }
    $removed = @(Select-UdpCountedApps -Context $Context -Apps $list.Removed)
    $items = @()
    $shown = @()

    # What a known app needs besides itself (the widgets are three packages), by package name.
    $partOf = @{}
    foreach ($known in $Context.Config.apps.apps) { if ($known.parts) { foreach ($part in $known.parts.PSObject.Properties) { $partOf[$part.Name] = $known } } }

    # One line per app: Office has an entry for every language, some programs have two entries, and a
    # part goes with its app if both are gone. Two Store apps are never one, whatever their names say.
    $groups = @($removed | Group-Object -Property {
            $entry = $_
            $office = Get-UdpOfficeProduct -App $entry
            if ($office) { $office.Product }
            elseif (Test-UdpStoreApp $entry) {
                $whole = $partOf[[string]$entry.package]
                if ($whole) { $main = @($removed | Where-Object { @($whole.packages) -contains $_.package })[0]; if ($main) { $entry = $main } }
                $entry.id
            }
            else { ([string]$entry.name).ToLowerInvariant() }
        })
    foreach ($group in $groups) {
        # The entry that says most about how it comes back (never just a part), then the newest one.
        $app = @($group.Group | Sort-Object -Descending -Property { -not $partOf.ContainsKey([string]$_.package) }, { [bool]$_.winget }, { [string]$_.removed })[0]
        $known = Find-UdpKnownApp -Context $Context -App $app
        $office = Get-UdpOfficeProduct -App $app
        $name = [string]$app.name
        $languages = @()
        if ($office) {
            $languages = @($group.Group | ForEach-Object { (Get-UdpOfficeProduct -App $_).Language } | Select-Object -Unique)
            $name = $name -replace "\s+-\s+$([regex]::Escape($office.Language))$", ''
            # Only some of its languages were uninstalled.
            if (@($list.Installed | Where-Object { $_.id -like "HKLM*\$($office.Product) - *" }).Count -gt 0) { $name += " ($($languages -join ', '))" }
        }
        # Put back in another way, or with another program.
        elseif ($known -and (Test-UdpKnownAppInstalled -Known $known -Installed $list.Installed)) { continue }
        if ($known.showName) { $name = [string]$known.name }

        $label = $name
        $text = "Uninstalled outside UDP, noticed on $(Format-UdpDay $app.removed)."
        if ($app.by) { $text = "Uninstalled on $(Format-UdpDay $app.removed) by $($app.by)." }
        if ($known) {
            $shown += $known.name
            if (@($known.replaces) -contains $app.package) { $text += " $($known.replacesNote)"; $label = [string]$known.name }
            elseif ($known.note) { $text += " $($known.note)" }
            elseif ($known.showName) { $text += " $($known.text)" }
        }
        elseif ($partOf[[string]$app.package]) { $text += " $($partOf[[string]$app.package].partNote)" }
        $way = Get-UdpPutBackWay -Context $Context -App $app -Known $known -Languages $languages
        $way.Also = @(Get-UdpMissingParts -Known $known -Installed $list.Installed)
        if ($way.PageLabel -eq 'Look for something similar') { $text += ' The Microsoft Store does not offer it any more, so nobody can download it again.' }
        elseif ($way.Method -eq 'page') { $text += ' UDP cannot install it by itself.' }
        $items += [pscustomobject]@{
            Key = [string]$app.id; Ids = @($group.Group | ForEach-Object { [string]$_.id }); Name = $name; Label = $label; Text = $text.Trim(); After = [string]$known.after
            Way = $way; Known = $false; Entry = $known; App = $app
        }
    }
    $items = @($items | Sort-Object -Property @{ Expression = { $_.Way.Method -eq 'page' } }, Name)

    # The common apps, then all others Win11Debloat can remove (More: the window shows them on demand).
    $noted = @($removed | ForEach-Object { $_.package })
    $others = @($Context.Config.apps.moreApps | Where-Object { $_ -and $noted -notcontains $_.package } | ForEach-Object {
            [pscustomobject]@{ name = $_.name; text = ''; store = $_.store; storeOnly = $_.storeOnly; packages = @($_.package); more = $true } })
    foreach ($known in @($Context.Config.apps.apps) + $others) {
        if ($known.suggest -eq $false -or $shown -contains $known.name) { continue }
        if ($known.windows11 -and -not $Context.System.IsWindows11) { continue }
        if (Test-UdpKnownAppInstalled -Known $known -Installed $list.Installed) { continue }
        $way = Get-UdpPutBackWay -Context $Context -Known $known
        $way.Also = @(Get-UdpMissingParts -Known $known -Installed $list.Installed)
        $items += [pscustomobject]@{
            Key = "Known\$($known.name)"; Ids = @(); Name = [string]$known.name; Label = [string]$known.name; Text = [string]$known.text; After = [string]$known.after
            Way = $way; Known = $true; Entry = $known; App = $null; More = [bool]$known.more
        }
    }
    return $items
}

# ---------------------------------------------------------------- installing

# The Store's ID of an app, from its package family name. Returns nothing when the Store does not
# have the app any more, and throws when it could not be asked.
function Find-UdpStoreId {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Family)
    $url = $Context.Config.apps.storeCatalog.url -f [Uri]::EscapeDataString($Family)
    foreach ($attempt in 1, 2) {
        try {
            $answer = Invoke-RestMethod -Uri $url -UseBasicParsing -TimeoutSec 20 -UserAgent 'UDP' -ErrorAction Stop
            return @($answer.Products | Where-Object { $_.ProductId -match '^\w{12,14}$' } | ForEach-Object { [string]$_.ProductId })[0]
        }
        catch {
            if ((Get-UdpHttpStatus $_.Exception) -eq 404) { return $null }
            if ($attempt -eq 2) { throw "The Microsoft Store could not be asked about it: $($_.Exception.Message)" }
            Wait-UdpSeconds 3
        }
    }
}

# "Mozilla Corporation" and "Mozilla" are the same maker.
function Get-UdpPlainPublisher {
    param([string]$Name)
    $plain = $Name.ToLowerInvariant() -replace '[^\p{L}\p{Nd}]+', ' ' -replace '\b(inc|incorporated|llc|ltd|limited|gmbh|corp|corporation|co|company|sa|sas|srl|bv|ab|ag|the)\b', ' '
    return ($plain -replace '\s+', '')
}

# winget's ID of a program that was uninstalled before winget could be asked about it. Taken only when
# both the name and the maker fit, so nobody gets another program with a similar name.
function Find-UdpWingetId {
    param([Parameter(Mandatory)][string]$Name, [string]$Publisher)
    $winget = Get-UdpWingetPath
    $maker = Get-UdpPlainPublisher -Name $Publisher
    if (-not $winget -or -not $maker) { return $null }

    # "Notepad++ (64-bit x64)" is "Notepad++" in winget, "VLC media player 3.0.21" is "VLC media player".
    $plain = $Name -replace '\s*\((?=[^)]*(x64|x86|arm64|64-bit|32-bit|[a-z]{2}-[A-Z]{2}|User|Machine))[^)]*\)', '' -replace '(?<![\w.])v?\d+(\.\d+)+[\w.+-]*', ''
    $plain = (($plain -replace '\s+', ' ') -replace '[\s-]+$', '').Trim()
    foreach ($try in @($plain, $Name | Where-Object { $_ } | Select-Object -Unique)) {
        $text = Get-UdpProcessText -FilePath $winget -ArgumentList @('show', '--name', $try, '--exact', '--source', 'winget', '--accept-source-agreements', '--disable-interactivity') -RetryCode $script:WingetCodes.InternalError -CanStop
        if ($text -notmatch '(?m)^\S.*\[([^\[\]\s]+)\]\s*$') { continue }
        $id = $Matches[1]
        # The labels follow the language of Windows, so any line may be the one with the maker.
        foreach ($line in ($text -split "`r`n|`n|`r")) {
            if ($line -match '^\S[^:]*:\s+(.+)$' -and (Get-UdpPlainPublisher -Name $Matches[1]) -eq $maker) { return $id }
        }
    }
    return $null
}

# What went wrong, in plain words. Codes: see Winget.ps1.
function Get-UdpWingetProblem {
    param($Code)
    switch ($Code) {
        -1978335212 { return 'It is not offered any more.' }                                      # 0x8A150014
        -1978335216 { return 'There is no version of it for this PC.' }                           # 0x8A150010
        -1978335146 { return 'Its setup does not work with administrator rights, which UDP has. Get it from its own page.' }  # 0x8A150056
        -1978334971 { return 'There is not enough free space on this PC.' }                       # 0x8A150105
        -1978334966 { return 'Restart Windows first, then try again.' }                           # 0x8A15010A
        -1978334974 { return 'Windows is installing something else. Try again in a few minutes.' } # 0x8A150102
        -1978334964 { return 'The installation was cancelled.' }                                  # 0x8A15010C
        -1978334957 { return 'It does not work on this version of Windows.' }                     # 0x8A150113
        -2147023838 { return 'A Windows service that is needed to install apps is switched off.' } # 0x80070422
        $script:UdpStoppedCode { return 'You stopped the installation.' }
        { $_ -in -1978335174, -1978334961, -1978335205, -1978335204 } { return 'A policy on this PC does not allow it.' }  # 0x8A15003A, 0x8A15010F, 0x8A15001B, 0x8A15001C
    }
    if ($null -eq $Code) { return 'winget is missing on this PC.' }
    return ('winget could not install it (code 0x{0:X8}). The log has the details.' -f $Code)
}

# What Microsoft's Office setup is to install (its configuration.xml). Without a language it takes the
# ones of Windows. It shows no window, as when winget runs it: UDP starts it hidden, and a window of
# its own could then wait unseen for a click. Office shows its license terms when it is first opened.
function New-UdpOfficeConfiguration {
    param([Parameter(Mandatory)][string]$Product, [string[]]$Languages, [string[]]$ExcludeApps)
    $xml = New-Object System.Xml.XmlDocument
    $root = $xml.AppendChild($xml.CreateElement('Configuration'))
    $node = $root.AppendChild($xml.CreateElement('Add')).AppendChild($xml.CreateElement('Product'))
    $node.SetAttribute('ID', $Product)
    if (@($Languages | Where-Object { $_ }).Count -eq 0) {
        $language = $node.AppendChild($xml.CreateElement('Language'))
        $language.SetAttribute('ID', 'MatchOS')
        $language.SetAttribute('Fallback', 'en-us')
    }
    foreach ($id in @($Languages | Where-Object { $_ })) { $node.AppendChild($xml.CreateElement('Language')).SetAttribute('ID', $id) }
    # OneNote alone has nothing to leave out.
    if ($Product -notlike 'OneNote*') { foreach ($id in $ExcludeApps) { $node.AppendChild($xml.CreateElement('ExcludeApp')).SetAttribute('ID', $id) } }
    $display = $root.AppendChild($xml.CreateElement('Display'))
    $display.SetAttribute('Level', 'None')
    $display.SetAttribute('AcceptEULA', 'FALSE')
    return $xml.OuterXml
}

function Install-UdpOfficeProduct {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][string]$Product, [string[]]$Languages, [string]$Label)

    $setup = $Context.Config.apps.officeSetup
    $configuration = New-UdpOfficeConfiguration -Product $Product -Languages $Languages -ExcludeApps $setup.excludeApps
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would run $($setup.url) /configure with: $configuration" -Level DryRun
        return New-UdpStepResult -Status Success -Message 'Dry run: nothing was installed.'
    }

    $folder = New-UdpWorkFolder -Context $Context -Name 'office'
    $exe = Join-Path $folder $setup.fileName
    try { Get-UdpCheckedFile -Uri $setup.url -OutFile $exe -Label $setup.name -Signer $setup.integrity.expectedSigner | Out-Null }
    catch [System.Security.SecurityException] { return New-UdpStepResult -Status Failed -Message $_.Exception.Message }
    $file = Join-Path $folder 'configuration.xml'
    [System.IO.File]::WriteAllText($file, $configuration, (New-Object System.Text.UTF8Encoding($false)))
    Write-UdpLog "Configuration for $($setup.name): $configuration" -Level Detail

    # Its entries in Windows' list, one for each language.
    $entries = { Get-UdpInstalledPrograms | Where-Object { $_.id -like "HKLM*\$Product - *" } | ForEach-Object { ($_.id -split ' - ')[-1] } }
    $before = @(& $entries)
    # It downloads a few GB and prints nothing meanwhile, so it may be silent for longer than others.
    Set-UdpStepText "Installing $Label"
    $code = Invoke-UdpProcess -FilePath $exe -ArgumentList @('/configure', $file) -WorkingDirectory $folder -Label $setup.name -Name "The installation of $Label" -StopText 'Stop the installation' -QuietSeconds 2700 -LongSeconds 2700 -Activity (
        "Installing $Label with $($setup.name). It downloads a lot and does not say how far it is. This can take 10 to 30 minutes, longer with a slow connection.")
    if ($code -eq $script:UdpStoppedCode) { return New-UdpStepResult -Status Failed -Message (Get-UdpWingetProblem -Code $code) }
    $there = @(& $entries)
    $wanted = @($Languages | Where-Object { $_ })
    $missing = @($wanted | Where-Object { $there -notcontains $_ })
    if ($there.Count -gt 0 -and $missing.Count -eq 0 -and ($wanted.Count -gt 0 -or $there.Count -gt $before.Count)) { return New-UdpStepResult -Status Success -Message 'It is back.' }
    $what = 'it'
    if ($there.Count -gt 0 -and $missing.Count -gt 0) { $what = "the language $($missing -join ', ')" }
    return New-UdpStepResult -Status Failed -Message "Microsoft's setup ended without installing $what (code $code). Close all Office programs and try again. You can also get it from your Microsoft account."
}

# The Store can be missing itself. Windows has a program of its own that installs it again.
function Repair-UdpStore {
    param([Parameter(Mandatory)][hashtable]$Context)
    $test = { @(Get-UdpInstalledStoreApps | Where-Object { $_.package -eq 'Microsoft.WindowsStore' }).Count -gt 0 }
    if (& $test) { return $true }
    Write-UdpLog 'The Store is still missing: asking Windows itself to install it (wsreset -i).' -Level Info
    [void](Invoke-UdpProcess -FilePath (Join-Path $env:SystemRoot 'System32\WSReset.exe') -ArgumentList @('-i') -Label 'WSReset')
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Start-UdpActivity
    Set-UdpStepText 'Windows is installing the Microsoft Store'
    try {
        while ($watch.Elapsed.TotalMinutes -lt 5) {
            Set-UdpActivity -Text 'Windows is installing the Microsoft Store. This can take a few minutes.' -Button 'Stop waiting'
            if (& $test) { return $true }
            Wait-UdpSeconds 5
        }
    }
    finally { Stop-UdpActivity }
    return $false
}

# Is an app really here again? winget's word is not enough: an installer can end without an error and
# leave nothing behind. $true, $false, or nothing when UDP cannot tell this app by its name.
# $Before: the IDs of the programs that were here before it was installed. A new one is it, whatever its
# name is now.
function Test-UdpAppIsBack {
    param([Parameter(Mandatory)]$Item, [string[]]$Before)
    $entry = $Item.Entry
    $family = [string]$Item.Way.Family
    if ($family) { return (@(Get-UdpInstalledStoreApps | Where-Object { $_.id -eq "Store\$family" }).Count -gt 0) }
    if ($entry -and ($entry.packages -or $entry.program -or $entry.appPath -or $entry.folder)) {
        return (Test-UdpKnownAppInstalled -Known $entry -Installed (@(Get-UdpInstalledPrograms) + @(Get-UdpInstalledStoreApps)))
    }
    if (-not $Item.App) { return $null }
    $plain = Get-UdpPlainAppName $Item.App.name
    $programs = @(Get-UdpInstalledPrograms)
    if (@($programs | Where-Object { $_.id -eq $Item.App.id -or (Get-UdpPlainAppName $_.name) -eq $plain }).Count -gt 0) { return $true }
    $new = @($programs | Where-Object { $Before -and $Before -notcontains $_.id })
    if ($new.Count -gt 0) {
        Write-UdpLog "$($Item.Name) is back as $(($new | ForEach-Object { $_.name }) -join ', ')" -Level Info
        return $true
    }
    return $null
}

# The Windows setting that keeps a known app switched off although it is installed, if there is one.
function Get-UdpAppSwitchedOff {
    param($Known)
    if (-not $Known) { return $null }
    foreach ($setting in $Known.offBy) {
        if (-not $setting) { continue }
        $value = (Get-ItemProperty -Path $setting.key -Name $setting.name -ErrorAction SilentlyContinue).($setting.name)
        if ($null -ne $value -and [string]$value -eq [string]$setting.value) { return "$($setting.key)\$($setting.name)" }
    }
    return $null
}

# Puts one app back. Returns a step result; its message is shown next to the app.
function Restore-UdpApp {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Item)

    $way = $Item.Way
    if ($way.Method -eq 'office') { return Install-UdpOfficeProduct -Context $Context -Product $way.Id -Languages $way.Languages -Label $Item.Label }
    if ($way.Method -notin 'store', 'winget') { throw "UDP cannot install $($Item.Name) by itself." }

    $id = $way.Id
    if (-not $id) {
        Start-UdpActivity
        Set-UdpActivity -Text "Looking for $($Item.Name)" -Button "Skip $($Item.Name)"
        try {
            if ($way.Method -eq 'store') { $id = Find-UdpStoreId -Context $Context -Family $way.Family }
            else { $id = Find-UdpWingetId -Name $Item.Name -Publisher $way.Publisher }
        }
        finally { Stop-UdpActivity }
        if (-not $id) {
            $where = @{ store = 'The Microsoft Store does not offer it any more.'; winget = 'winget does not have it. Get it from its maker.' }[$way.Method]
            return New-UdpStepResult -Status Failed -Message $where
        }
        Write-UdpLog "$($Item.Name) is $id" -Level Info
    }

    $before = @()
    try { $before = @(Get-UdpInstalledPrograms | ForEach-Object { $_.id }) } catch { }
    $source = @{ store = 'msstore'; winget = 'winget' }[$way.Method]
    $install = Install-UdpWingetPackage -Context $Context -Id $id -Source $source -Label $Item.Label
    if ($Context.DryRun) { return New-UdpStepResult -Status Success -Message 'Dry run: nothing was installed.' }
    if ($id -eq $script:UdpStoreAppId) {
        if (Repair-UdpStore -Context $Context) { return New-UdpStepResult -Status Success -Message 'It is back.' }
        return New-UdpStepResult -Status Failed -Message 'Windows did not install it. Restart Windows and try once more.'
    }
    if (-not $install.Success) {
        # 0x8A150014: Microsoft takes apps out of what winget may install, but they stay in the Store.
        if ($way.Method -eq 'store' -and $install.ExitCode -eq -1978335212) { return New-UdpStepResult -Status Failed -Message 'winget cannot install this app. Get it from its page in the Microsoft Store.' }
        return New-UdpStepResult -Status Failed -Message (Get-UdpWingetProblem -Code $install.ExitCode)
    }
    $missing = 0
    foreach ($part in $way.Also) { if (-not (Install-UdpWingetPackage -Context $Context -Id $part -Source 'msstore' -Label $Item.Label).Success) { $missing++ } }

    $back = $null
    Set-UdpStepText 'Checking that it is back'
    foreach ($attempt in 1..5) {
        try { $back = Test-UdpAppIsBack -Item $Item -Before $before } catch { Write-UdpLog "UDP could not check whether $($Item.Name) is back: $($_.Exception.Message)" -Level Detail; break }
        if ($back) { break }
        # Some installers go on for a moment after they have ended.
        Wait-UdpSeconds 3
    }
    if (-not $back -and $install.RebootRequired) { return New-UdpStepResult -Status Partial -Message 'Windows has to restart to finish the installation. Look for the app after that; if it is not there, try again.' }
    if ($back -eq $false) {
        Write-UdpLog "winget reported success, but Windows does not list $($Item.Name)." -Level Warning
        return New-UdpStepResult -Status Partial -Message 'winget says that it is installed, but Windows does not list it. Look for it in the Start menu; if it is not there, try again.'
    }
    $off = Get-UdpAppSwitchedOff -Known $Item.Entry
    if ($off) {
        Write-UdpLog "$($Item.Name) is switched off by the Windows setting $off." -Level Warning
        return New-UdpStepResult -Status Partial -Message 'It is back, but a Windows setting keeps it switched off. A tool such as ShutUp10++ or Win11Debloat has set that: undo it there.'
    }
    # winget knows the program, but Windows' list has nothing that UDP recognizes. It stays on the list.
    if ($null -eq $back) { return New-UdpStepResult -Status Partial -Message 'winget says that it is installed, but UDP could not check it: Windows lists nothing under this name. Look for it in the Start menu.' }
    if ($missing -gt 0) { return New-UdpStepResult -Status Partial -Message "It is back, but $missing of its parts could not be installed. Try again later." }
    if ($install.RebootRequired) { return New-UdpStepResult -Status Success -Message 'It is back. Restart Windows once to finish the installation.' }
    if ($install.AlreadyInstalled) { return New-UdpStepResult -Status Success -Message 'It is already on this PC.' }
    return New-UdpStepResult -Status Success -Message 'It is back.'
}

# Puts the chosen apps back, one after another, on a background thread (Start-UdpBackground). One that
# fails does not stop the others. Returns the results; the window follows Sync.StepStates.
function Invoke-UdpPutBack {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][object[]]$Items)

    $sync = $Context.Sync
    $results = @()
    $number = 0
    foreach ($item in $Items) {
        $number++
        $result = New-UdpStepResult -Status Skipped -Message 'Not started: you stopped UDP.'
        if (-not $sync.Aborted) {
            $sync.CurrentStep = "$($item.Name) ($number of $($Items.Count))"
            $Context.CurrentStepId = $item.Key
            Set-UdpStepText 'Looking for it'
            Write-UdpLog "=== Putting back $($item.Name) ===" -Level Step
            try {
                # Only the result object counts, never stray output of a command in there.
                $result = Restore-UdpApp -Context $Context -Item $item | Where-Object { $_ -and $_.PSObject.TypeNames -contains 'UDP.StepResult' } | Select-Object -Last 1
                if (-not $result) { throw 'There was no result.' }
            }
            catch [System.OperationCanceledException] { $result = New-UdpStepResult -Status Skipped -Message $_.Exception.Message }
            catch {
                $result = New-UdpStepResult -Status Failed -Message $_.Exception.Message
                Write-UdpLog ($_ | Out-String).Trim() -Level Error
            }
            if ($result.Status -eq 'Success' -and -not $Context.DryRun) {
                if ($item.After) { $result.Message += " $($item.After)" }
                if ($item.Ids.Count -gt 0) { Remove-UdpAppsFromList -Context $Context -Ids $item.Ids }
            }
            $level = @{ Success = 'Success'; Partial = 'Warning'; Skipped = 'Warning'; Failed = 'Error' }[$result.Status]
            Write-UdpLog "$($item.Name): $($result.Status). $($result.Message)" -Level $level
        }
        $Context.CurrentStepId = $null
        Set-UdpStepState -Context $Context -Id $item.Key -Status $result.Status -Message $result.Message
        $sync.Progress = [int](100 * $number / $Items.Count)
        $results += [pscustomobject]@{ Key = $item.Key; Name = $item.Name; Status = $result.Status; Message = $result.Message; Way = $item.Way }
    }

    # What is installed now belongs on the list, so a later uninstall is noticed.
    if (-not $Context.DryRun) {
        try { Update-UdpAppList -Context $Context | Out-Null }
        catch { Write-UdpLog "Could not update the list of apps: $($_.Exception.Message)" -Level Warning }
    }
    return $results
}

# Opens a web address, a page of the Microsoft Store or a Steam link. Through Explorer, so the browser
# does not start with UDP's administrator rights.
function Open-UdpPage {
    param([Parameter(Mandatory)][string]$Address)
    if ($Address -notmatch '^(https?|ms-windows-store|steam)://[^\s"]+$') { throw "Not an address UDP opens: $Address" }
    Write-UdpLog "Opening $Address" -Level Info
    Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList "`"$Address`""
}
