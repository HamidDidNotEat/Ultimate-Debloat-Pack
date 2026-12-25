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

    $way = @{ Method = 'page'; Id = ''; Languages = @($Languages); Family = ''; Publisher = ''; Page = ''; PageLabel = 'Open its website' }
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
    elseif (Test-UdpStoreApp $App) { $way.Method = 'store'; $way.Family = ([string]$App.id).Substring(6) }
    elseif ([string]$App.id -match '\\Steam App (\d+)$') { $way.Page = "steam://install/$($Matches[1])"; $way.PageLabel = 'Open Steam' }
    elseif ($null -eq $App.winget) { $way.Method = 'winget' }

    if ($way.Method -eq 'store') {
        $way.PageLabel = 'Open the Store'
        if ($way.Id) { $way.Page = $pages.product -f $way.Id } else { $way.Page = $pages.search -f [Uri]::EscapeDataString([string]$App.name) }
    }
    if ($way.Method -in 'store', 'winget' -and -not $Context.System.Winget -and $way.Id -ne $script:UdpStoreAppId) { $way.Method = 'page' }
    return $way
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
    $items = @()
    $shown = @()

    # One line per app: Office has an entry for every language, and some programs have two entries.
    $groups = @($list.Removed | Group-Object -Property {
            $office = Get-UdpOfficeProduct -App $_
            if ($office) { $office.Product } else { ([string]$_.name).ToLowerInvariant() }
        })
    foreach ($group in $groups) {
        # The entry that says most about how it comes back, then the newest one.
        $app = @($group.Group | Sort-Object -Descending -Property { [bool]$_.winget }, { [string]$_.removed })[0]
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

        $label = $name
        $text = "Uninstalled outside UDP, noticed on $(Format-UdpDay $app.removed)."
        if ($app.by) { $text = "Uninstalled on $(Format-UdpDay $app.removed) by $($app.by)." }
        if ($known) {
            $shown += $known.name
            if (@($known.replaces) -contains $app.package) { $text += " $($known.replacesNote)"; $label = [string]$known.name }
            elseif ($known.note) { $text += " $($known.note)" }
        }
        $way = Get-UdpPutBackWay -Context $Context -App $app -Known $known -Languages $languages
        if ($way.Method -eq 'page') { $text += ' UDP cannot install it by itself.' }
        $items += [pscustomobject]@{
            Key = [string]$app.id; Ids = @($group.Group | ForEach-Object { [string]$_.id }); Name = $name; Label = $label; Text = $text.Trim(); After = [string]$known.after
            Way = $way; Known = $false
        }
    }
    $items = @($items | Sort-Object -Property @{ Expression = { $_.Way.Method -eq 'page' } }, Name)

    foreach ($known in $Context.Config.apps.apps) {
        if ($known.suggest -eq $false -or $shown -contains $known.name) { continue }
        if ($known.windows11 -and -not $Context.System.IsWindows11) { continue }
        if (Test-UdpKnownAppInstalled -Known $known -Installed $list.Installed) { continue }
        $items += [pscustomobject]@{
            Key = "Known\$($known.name)"; Ids = @(); Name = [string]$known.name; Label = [string]$known.name; Text = [string]$known.text; After = [string]$known.after
            Way = (Get-UdpPutBackWay -Context $Context -Known $known); Known = $true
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
        $text = Get-UdpProcessText -FilePath $winget -ArgumentList @('show', '--name', $try, '--exact', '--source', 'winget', '--accept-source-agreements', '--disable-interactivity')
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

    # It downloads a few GB and prints nothing meanwhile, so it may be silent for longer than others.
    $code = Invoke-UdpProcess -FilePath $exe -ArgumentList @('/configure', $file) -WorkingDirectory $folder -Label $setup.name -QuietSeconds 2700 -Activity (
        "Installing $Label with $($setup.name). It downloads a lot and does not say how far it is. This can take 10 to 30 minutes, longer with a slow connection.")
    if (@(Get-UdpInstalledPrograms | Where-Object { $_.id -like "HKLM*\$Product - *" }).Count -gt 0) { return New-UdpStepResult -Status Success -Message 'It is back.' }
    return New-UdpStepResult -Status Failed -Message "Microsoft's setup ended without installing it (code $code). Close all Office programs and try again. You can also get it from your Microsoft account."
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

# Puts one app back. Returns a step result; its message is shown next to the app.
function Restore-UdpApp {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)]$Item)

    $way = $Item.Way
    if ($way.Method -eq 'office') { return Install-UdpOfficeProduct -Context $Context -Product $way.Id -Languages $way.Languages -Label $Item.Label }
    if ($way.Method -notin 'store', 'winget') { throw "UDP cannot install $($Item.Name) by itself." }

    $id = $way.Id
    if (-not $id) {
        Start-UdpActivity
        Set-UdpActivity -Text "Looking for $($Item.Name)"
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

    $source = @{ store = 'msstore'; winget = 'winget' }[$way.Method]
    $install = Install-UdpWingetPackage -Context $Context -Id $id -Source $source -Label $Item.Label
    if ($Context.DryRun) { return New-UdpStepResult -Status Success -Message 'Dry run: nothing was installed.' }
    if ($id -eq $script:UdpStoreAppId) {
        if (Repair-UdpStore -Context $Context) { return New-UdpStepResult -Status Success -Message 'It is back.' }
        return New-UdpStepResult -Status Failed -Message 'Windows did not install it. Restart Windows and try once more.'
    }
    if (-not $install.Success) { return New-UdpStepResult -Status Failed -Message (Get-UdpWingetProblem -Code $install.ExitCode) }
    if ($install.RebootRequired) { return New-UdpStepResult -Status Success -Message 'It is back after the next restart.' }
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
            Set-UdpStepState -Context $Context -Id $item.Key -Status 'Running'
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
            $level = @{ Success = 'Success'; Skipped = 'Warning'; Failed = 'Error' }[$result.Status]
            Write-UdpLog "$($item.Name): $($result.Status). $($result.Message)" -Level $level
        }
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
