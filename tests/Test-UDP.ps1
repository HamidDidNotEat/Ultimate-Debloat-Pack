<#
.SYNOPSIS
    Checks UDP's files, its settings and its small helpers, and that UDP can read this PC. Changes nothing.

.DESCRIPTION
    Always: every .ps1 file parses and is plain ASCII (Windows PowerShell 5.1 reads files without a BOM as
    ANSI), every function and every control of a window that the code names exists, config/tools.json and
    config/apps.json are complete, every XAML page loads, and the helpers do what they should.
    -Online: also downloads the pinned UninstallEdge.ps1 and Win11Debloat, BCU's settings code, Chromium's
    ApplicationLocaleValue policy definition and Microsoft's Office setup to check that UDP still understands
    them, and looks up every ID in config/apps.json. Nothing of it is started.
    -DryRunSteps: also runs every step in dry-run mode without the window (needs administrator rights because
    Win11Debloat -WhatIf does).
    -Part runs one group only; the groups do not depend on each other and can run side by side. Naming
    Tools, Apps or DryRun is enough, without the switch for it.
    -Culture runs them as on a Windows in another language, for example tr-TR or th-TH.
    What UDP does when something goes wrong is checked by Test-Failures.ps1, and what could do harm by
    Test-Safety.ps1.

    Run with Windows PowerShell 5.1:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File tests\Test-UDP.ps1 [-Online] [-DryRunSteps]
#>
param(
    [switch]$Online,
    [switch]$DryRunSteps,
    [ValidateSet('All', 'Source', 'Config', 'Helpers', 'PC', 'Tools', 'Apps', 'DryRun')][string]$Part = 'All',
    [string]$Culture
)

. (Join-Path $PSScriptRoot 'Common.ps1')
Set-UdpTestCulture -Name $Culture

Write-Host "UDP self-test ($($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion), $([System.Globalization.CultureInfo]::CurrentCulture.Name))" -ForegroundColor Cyan
$isSta = [System.Threading.Thread]::CurrentThread.ApartmentState -eq 'STA'
try {
    Initialize-UdpTestFolders
    foreach ($folder in 'src\Core', 'src\Steps', 'src\UI') {
        foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
    }
    $config = Import-UdpConfig -Path (Join-Path $root 'config\tools.json')
    $own = { param([string[]]$Include) Get-ChildItem -Path $root -Recurse -File -Include $Include | Where-Object { $_.FullName -notmatch '\\\.git\\' -and -not $_.FullName.StartsWith((Join-Path $root 'work\')) } }
    $short = { param($File) $File.FullName.Substring($root.Length + 1) }

    # ------------------------------------------------------------------ files
    Test-UdpGroup 'Source' 'Files' {
        $files = @(& $own @('*.ps1', '*.bat', '*.xaml', '*.json', '*.yml'))
        $odd = @($files | Where-Object { @([System.IO.File]::ReadAllBytes($_.FullName) | Where-Object { $_ -gt 127 }).Count -gt 0 } | ForEach-Object { & $short $_ })
        Assert-Udp ($files.Count -gt 60 -and $odd.Count -eq 0) "All $($files.Count) source files are plain ASCII ($($odd -join ', '))"
        $broken = @(foreach ($file in ($files | Where-Object { $_.Extension -eq '.ps1' })) {
                $errors = $null
                [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$errors)
                foreach ($problem in $errors) { "$(& $short $file), line $($problem.Extent.StartLineNumber): $($problem.Message)" }
            })
        Assert-Udp ($broken.Count -eq 0) "Every script parses ($($broken -join '; '))"
        $lf = @($files | Where-Object { $_.Extension -eq '.bat' -and [System.IO.File]::ReadAllText($_.FullName) -match "(?<!`r)`n" } | ForEach-Object { & $short $_ })
        Assert-Udp ($lf.Count -eq 0) "Batch files have the line ends that cmd.exe needs ($($lf -join ', '))"
        $uses = @(& $own @('*.ps1') | Where-Object { $_.FullName -notmatch '\\tests\\' } | Select-String -Pattern 'Get-FileHash\s+-' | ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
        Assert-Udp ($uses.Count -eq 0) "No script calls Get-FileHash, which is missing on some Windows builds ($($uses -join ', '))"
    }

    Test-UdpGroup 'Source' 'Names in the code' {
        # A wrong name in a part of UDP that rarely runs would otherwise only show on somebody's PC.
        $language = [System.Management.Automation.Language.Ast].Assembly
        $isFunction = { param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] }
        $isCommand = { param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }
        $defined = @{}
        $calls = @()
        $named = @{}
        foreach ($file in (& $own @('*.ps1') | Where-Object { $_.FullName -notmatch '\\tests\\' })) {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            foreach ($function in $ast.FindAll($isFunction, $true)) {
                $parameters = @()
                if ($function.Body.ParamBlock) { $parameters = @($function.Body.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) }
                $defined[$function.Name] = $parameters
            }
            foreach ($command in $ast.FindAll($isCommand, $true)) {
                if ($command.GetCommandName() -notlike '*-Udp*') { continue }
                $given = @($command.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } | ForEach-Object { $_.ParameterName })
                $calls += [pscustomobject]@{ Name = $command.GetCommandName(); Given = $given; Where = "$($file.Name):$($command.Extent.StartLineNumber)" }
            }
            # Functions that are called by their name: the steps, and everything on a thread.
            foreach ($match in [regex]::Matches([System.IO.File]::ReadAllText($file.FullName), "'([A-Z][a-z]+-Udp\w+)'")) { $named[$match.Groups[1].Value] = $file.Name }
        }
        $used = @($calls | ForEach-Object { $_.Name }) + @($named.Keys)
        $missing = @(@($calls | Where-Object { -not $defined.ContainsKey($_.Name) } | ForEach-Object { "$($_.Name) ($($_.Where))" }) + @($named.Keys | Where-Object { -not $defined.ContainsKey($_) }) | Select-Object -Unique)
        Assert-Udp ($language -and $defined.Count -gt 300 -and $missing.Count -eq 0) "Every function that UDP calls exists ($($missing -join ', '))"
        $wrong = @(foreach ($call in ($calls | Where-Object { $defined.ContainsKey($_.Name) })) {
                foreach ($name in $call.Given) { if ($name -ne 'ErrorAction' -and @($defined[$call.Name] | Where-Object { $_ -like "$name*" }).Count -eq 0) { "$($call.Name) -$name ($($call.Where))" } }
            })
        Assert-Udp ($wrong.Count -eq 0) "and knows the parameters it gets ($($wrong -join ', '))"
        $unused = @($defined.Keys | Where-Object { $used -notcontains $_ } | Sort-Object)
        Assert-Udp ($unused.Count -eq 0) "No function is left over ($($unused -join ', '))"

        # The controls of the windows and pages.
        $names = { param($Xaml) @([regex]::Matches([System.IO.File]::ReadAllText((Join-Path $root "ui\$Xaml")), 'x:Name="(\w+)"') | ForEach-Object { $_.Groups[1].Value }) }
        $code = @{}
        foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $root 'src\UI') -Filter '*.ps1')) { $code[$file.Name] = [System.IO.File]::ReadAllText($file.FullName) }
        $pages = @{}
        foreach ($match in [regex]::Matches($code['Wizard.ps1'], "Id = '(\w+)'; Title = '[^']+'; File = '([\w.]+)'")) { $pages[$match.Groups[1].Value] = @(& $names "Pages\$($match.Groups[2].Value)") }
        $wanted = 0
        $missing = @(foreach ($name in $code.Keys) {
                foreach ($match in [regex]::Matches($code[$name], "Get-UdpPageControl '(\w+)' '(\w+)'")) {
                    $wanted++
                    if ($pages[$match.Groups[1].Value] -notcontains $match.Groups[2].Value) { "$($match.Groups[2].Value) on the page $($match.Groups[1].Value) ($name)" }
                }
            })
        foreach ($step in Get-UdpStepCatalog) { foreach ($name in 'EnableCheck', 'UnavailableNote') { if ($pages[$step.Id] -notcontains $name) { $missing += "$name on the page $($step.Id)" } } }
        Assert-Udp ($pages.Count -eq 11 -and $wanted -gt 80 -and $missing.Count -eq 0) "Every control of a page that the code names exists ($(($missing | Select-Object -Unique) -join ', '))"
        $windows = @(
            @('Guide.xaml', @('GuideWindow.ps1')), @('PutBack.xaml', @('PutBackWindow.ps1')), @('Report.xaml', @('ReportWindow.ps1')),
            @('Restore.xaml', @('RestoreWindow.ps1')), @('MainWindow.xaml', @('Wizard.ps1', 'WizardPages.ps1', 'WizardRun.ps1')))
        $missing = @(foreach ($window in $windows) {
                $there = @(& $names $window[0])
                $text = ($window[1] | ForEach-Object { $code[$_] }) -join "`n"
                # The list of controls that the code fetches from the window, and the ones it then uses.
                $fetched = @([regex]::Matches(([regex]::Match($text, '(?s)foreach \(\$name in ([^)]+)\)\s*\{\s*\$controls\[\$name\]').Groups[1].Value), "'(\w+)'") | ForEach-Object { $_.Groups[1].Value })
                if ($fetched.Count -eq 0) { "the list of $($window[0])" }
                foreach ($name in $fetched) { if ($there -notcontains $name) { "$name in $($window[0])" } }
                foreach ($match in [regex]::Matches($text, '(?<!System\.Windows)\.Controls\.(\w+)|\$c\.(\w+)')) {
                    $name = $match.Groups[1].Value + $match.Groups[2].Value
                    if ($fetched -notcontains $name) { "$name in the list of $($window[1] -join ', ')" }
                }
            })
        Assert-Udp ($missing.Count -eq 0) "and every control of a window too ($(($missing | Select-Object -Unique) -join ', '))"
    }

    Test-UdpGroup 'Source' 'Pages and windows' {
        if (-not $isSta) { Write-Host '  skip  these checks need Windows PowerShell started with -STA' -ForegroundColor Yellow; return }
        Initialize-UdpApplication -Root $root
        foreach ($file in @(Get-ChildItem (Join-Path $root 'ui') -Recurse -Filter '*.xaml' | Where-Object { $_.Name -ne 'Styles.xaml' })) {
            $problem = Get-UdpTestError { Import-UdpXaml -Path $file.FullName }
            Assert-Udp (-not $problem.Message) "$($file.Name) loads $($problem.Message)"
        }
    }

    # ------------------------------------------------------------------ config
    Test-UdpGroup 'Config' 'config/tools.json' {
        $tools = $config.tools
        $entries = @($tools.PSObject.Properties | Where-Object { $_.Name -ne 'browser' }) + @($tools.browser.browsers.PSObject.Properties)
        $bad = @($entries | Where-Object { -not $_.Value.name -or -not $_.Value.homepage -or -not $_.Value.license } | ForEach-Object { $_.Name })
        Assert-Udp ($entries.Count -ge 9 -and $bad.Count -eq 0) "All $($entries.Count) tools have a name, a homepage and a license ($($bad -join ', '))"

        # Nothing that UDP starts may go unchecked: either a signer, or the SHA256 of one exact file.
        $unchecked = @($entries | Where-Object { -not $_.Value.integrity.expectedSigner -and $_.Value.githubRelease.sha256 -notmatch '^[0-9a-f]{64}$' -and $_.Value.sha256 -notmatch '^[0-9a-f]{64}$' } | ForEach-Object { $_.Name })
        Assert-Udp ($unchecked.Count -eq 0) "UDP knows the signer or the SHA256 of each of them ($($unchecked -join ', '))"
        $loose = @(foreach ($id in 'win11debloat', 'bcu') { $release = $tools.$id.githubRelease; if (-not $release.tag -or $release.tag -eq 'latest' -or -not $release.asset -or $release.asset -match '\*') { $id } })
        Assert-Udp ($loose.Count -eq 0) "Tools without a signature are pinned to one release ($($loose -join ', '))"
        Assert-Udp ($tools.edgeRemoval.revision -match '^[0-9a-f]{40}$' -and $tools.edgeRemoval.url -like "*/raw/$($tools.edgeRemoval.revision)/*") 'The Edge removal script is pinned to one revision'
        $plain = @([regex]::Matches([System.IO.File]::ReadAllText((Join-Path $root 'config\tools.json')) + [System.IO.File]::ReadAllText((Join-Path $root 'config\apps.json')), 'http://[^"\s]+') | ForEach-Object { $_.Value })
        Assert-Udp ($plain.Count -eq 0) "Every address is https ($($plain -join ', '))"
        foreach ($browser in $tools.browser.browsers.PSObject.Properties) {
            $b = $browser.Value
            Assert-Udp ($b.winget -and $b.startMenuInternet -and @($b.exePaths).Count -ge 2 -and @($b.extensions).Count -gt 0 -and @($b.extensions | Where-Object { -not $_.id -or -not $_.name -or -not $_.description }).Count -eq 0) "$($b.name): winget ID, places and extensions are complete"
        }
        foreach ($id in 'chrome', 'brave') {
            $policy = $tools.browser.browsers.$id.languagePolicy
            Assert-Udp ($policy.key -like 'HKLM:\SOFTWARE\Policies\*\Recommended' -and $policy.valueName -eq 'ApplicationLocaleValue' -and $policy.value -eq 'en-US') "$($tools.browser.browsers.$id.name): English as the recommended language"
        }
        Assert-Udp ($null -eq $tools.browser.browsers.firefox.languagePolicy -and $tools.browser.browsers.firefox.direct.url -like '*lang=en-US*') 'Firefox: the English build, no language policy needed'

        $version = $config.project.version
        Assert-Udp ([System.IO.File]::ReadAllText((Join-Path $root 'CHANGELOG.md')).Contains("## [$version]")) "CHANGELOG.md has a section for version $version"
        Assert-Udp ([string]$config.project.startCommand -like "irm $($config.project.website)*| iex") 'The start command uses the website address'
        $order = @(Get-UdpStepCatalog | ForEach-Object { $_.Id }) -join ','
        Assert-Udp ($order -eq 'win11debloat,shutup10,bcu,browser,edge,nvcleanstall,autoruns') 'The steps are in the required order'
    }

    Test-UdpGroup 'Config' 'config/apps.json' {
        $known = @($config.apps.apps)
        Assert-Udp ($known.Count -ge 20 -and @($known | ForEach-Object { $_.name } | Select-Object -Unique).Count -eq $known.Count) "It lists $($known.Count) apps, each name once"
        $bad = @($known | Where-Object {
                $app = $_
                $ways = @('store', 'winget', 'office' | Where-Object { $app.$_ })
                -not $app.name -or $ways.Count -ne 1 -or
                ($app.store -and $app.store -notmatch '^(9[A-Z0-9]{11}|XP[A-Z0-9]{12})$') -or
                ($app.winget -and ($app.winget -notmatch '^\w+(\.[\w+]+)+$' -or -not $app.page)) -or
                # Without one of these UDP could not tell whether it is installed.
                -not ($app.packages -or $app.program -or $app.appPath) -or
                ($app.replaces -and -not $app.replacesNote) -or
                ($app.parts -and (-not $app.partNote -or @($app.parts.PSObject.Properties | Where-Object { $_.Value -notmatch '^9[A-Z0-9]{11}$' }).Count -gt 0)) -or
                @($app.offBy | Where-Object { $_ -and ($_.key -notmatch '^HK(LM|CU):\\SOFTWARE\\Policies\\' -or -not $_.name -or $null -eq $_.value) }).Count -gt 0
            } | ForEach-Object { $_.name })
        Assert-Udp ($bad.Count -eq 0) "Every app has one source, a way to recognise it and what goes with that ($($bad -join ', '))"
        $bad = @($known | Where-Object { $_.program } | Where-Object { try { $null = [regex]::new($_.program); $false } catch { $true } } | ForEach-Object { $_.name })
        Assert-Udp ($bad.Count -eq 0) "Every name pattern is valid ($($bad -join ', '))"
        $redist = @($known | Where-Object { $_.winget -eq 'Microsoft.VCRedist.2015+.x64' })[0].program
        Assert-Udp ('Microsoft Visual C++ 2015-2022 Redistributable (x64) - 14.38.33135' -match $redist -and 'Microsoft Visual C++ v14 Redistributable (x64) - 14.52.37025' -match $redist -and
            'Microsoft Visual C++ 2015-2022 Redistributable (x86) - 14.38.33135' -notmatch $redist -and 'Microsoft Visual C++ 2013 Redistributable (x64) - 12.0.40664' -notmatch $redist) 'The Visual C++ runtime is recognised under its old and its new name, and not mixed up with others'
        Assert-Udp ([bool]$config.apps.officeSetup.integrity.expectedSigner -and [bool]$config.apps.officeSetup.homepage) 'Microsoft''s Office setup has an expected signer'
    }

    # ------------------------------------------------------------------ helpers
    Test-UdpGroup 'Helpers' 'Small helpers' {
        $context = New-UdpTestContext
        Assert-Udp ((Format-UdpArgument 'C:\Program Files\x.cfg') -eq '"C:\Program Files\x.cfg"' -and (Format-UdpArgument '/quiet') -eq '/quiet') 'Arguments with spaces get quotes, others stay as they are'
        $file = Join-Path $context.WorkDir 'abc.txt'
        [System.IO.File]::WriteAllText($file, 'abc', (New-Object System.Text.ASCIIEncoding))
        Assert-Udp ((Get-UdpFileSha256 -Path $file) -eq 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad') 'The SHA256 of "abc" is the one in the standard'
        Assert-Udp ((Test-UdpFileHash -Path $file -ExpectedSha256 'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD') -and -not (Test-UdpFileHash -Path $file -ExpectedSha256 ('0' * 64))) 'A checksum may be in capital letters, but has to be the right one'
        $esc = [char]27
        Assert-Udp ((ConvertTo-UdpPlainText "$esc[40;32m EDGE REMOVED! $esc[97m-done") -eq ' EDGE REMOVED! -done') 'Terminal colour codes are removed from tool output'
        Assert-Udp ((Get-UdpSubjectOrganization 'CN="Brave Software, Inc.", O="Brave Software, Inc.", L=San Francisco') -eq 'Brave Software, Inc.' -and (Get-UdpSubjectOrganization 'CN=Google LLC, O=Google LLC, L=Mountain View') -eq 'Google LLC') 'The name of a signer is read, with and without quotes'
        $missing = @(Get-UdpMissingRegistryKeys -Key 'HKCU:\Software\UDP-selftest-missing\A\B')
        Assert-Udp ($missing.Count -eq 3 -and $missing[0] -eq 'HKCU:\Software\UDP-selftest-missing\A\B' -and $missing[2] -eq 'HKCU:\Software\UDP-selftest-missing') 'Registry keys UDP would create are listed deepest first'

        $durations = @(2.44, 37.4, 971, 59.6) | ForEach-Object { Format-UdpDuration ([TimeSpan]::FromSeconds($_)) }
        Assert-Udp (($durations -join ' | ') -eq '2.4 s | 37 s | 16 min 11 s | 1 min 00 s') "Durations read well ($($durations -join ' | '))"
        $start = [datetime]'2026-12-05T10:00:00'
        $timing = @{ ProcessStart = $start; ScriptStart = $start.AddSeconds(0.9); Loaded = $start.AddSeconds(2.1); Checked = $start.AddSeconds(4.1); Shown = $start.AddSeconds(4.5) }
        $texts = @(Get-UdpStartupTimingText -Timing $timing)
        $timing.ProcessStart = $null
        $texts += Get-UdpStartupTimingText -Timing $timing
        $timing.Splash = $start.AddSeconds(1.3)
        $texts += Get-UdpStartupTimingText -Timing $timing
        Assert-Udp ($texts[0] -eq "UDP's window appeared 4.5 s after start: PowerShell start 0.9 s, loading UDP 1.2 s, checking this PC 2.0 s, opening the window 0.4 s" -and $texts[1] -like "UDP's window appeared 3.6 s after start: loading UDP 1.2 s,*" -and $texts[2] -like "UDP's window appeared 3.6 s after start (the 'UDP is starting' window after 0.4 s):*") 'The log says where the time of the start went'
        Assert-Udp ((Format-UdpReportChange -Before 156 -After 126 -Decimals 0 -Unit '') -eq '-30 (-19%)' -and (Format-UdpReportChange -Before 2.9 -After 2.3 -Decimals 1 -Unit ' GB') -eq '-0.6 GB (-21%)' -and (Format-UdpReportChange -Before 40 -After 40 -Decimals 0 -Unit '') -eq 'no change') 'The report says how much changed'
        Assert-Udp ((Format-UdpDate '2026-11-05T19:30:00') -eq '5 November 2026, 19:30') 'Dates are shown in English'
        Assert-Udp ((Get-UdpMedian -Values @(3.1, 9.9, 2.8)) -eq 3.1 -and (Get-UdpMedian -Values @(2, 4, 3, 5)) -eq 3.5 -and (Get-UdpMedian -Values @()) -eq 0) 'A single spike does not change a measurement'
    }

    Test-UdpGroup 'Helpers' 'Plans and options of the steps' {
        $context = New-UdpTestContext
        $arguments = { param($Options, $Ids) (@(Get-UdpWin11DebloatArguments -Context $context -Options $Options -AppIds $Ids) -join ' ') }
        Assert-Udp ((& $arguments @{ Mode = 'Defaults'; RemoveDefaultApps = $true } @('A.One', 'B.Two')) -eq '-Silent -RunDefaultsLite -RemoveApps -Apps A.One,B.Two -Language en-US') 'Win11Debloat: its recommended settings, in English, and the apps you ticked'
        Assert-Udp ((& $arguments @{ Mode = 'Defaults'; RemoveDefaultApps = $true }) -eq '-Silent -RunDefaultsLite -Language en-US') 'Win11Debloat: without a list of apps none is removed'
        $context.DryRun = $true
        Assert-Udp ((& $arguments @{ Mode = 'Window' }) -eq '-Language en-US -WhatIf' -and (& $arguments @{ Mode = 'Defaults' }) -like '* -WhatIf') 'Win11Debloat: its own window gets nothing that would keep it closed, and a dry run changes nothing'
        $script = Join-Path $context.WorkDir 'Win11Debloat.ps1'
        [System.IO.File]::WriteAllText($script, "param([switch]`$Silent, [string]`$Language, [string]`$LogPath)`r`n")
        $good = Get-UdpTestError { Assert-UdpWin11DebloatOptions -ScriptPath $script -Arguments '-Silent', '-Language', 'en-US', '-LogPath', 'C:\logs', '-WhatIf' }
        $bad = Get-UdpTestError { Assert-UdpWin11DebloatOptions -ScriptPath $script -Arguments '-Silent', '-RunDefaultsLite', '-Language', 'en-US' }
        Assert-Udp (-not $good.Message -and $bad.Message -like '*does not know -RunDefaultsLite*Nothing was changed.') 'Win11Debloat: with an option that it does not know it is not started'
        $plan = @(Get-UdpWin11DebloatPlan -Context $context -Options @{ Mode = 'Window' }) -join ' '
        Assert-Udp ($plan -match 'own window' -and $plan -notmatch '-RunDefaults' -and $plan -like "*$($config.tools.win11debloat.githubRelease.tag)*") 'Win11Debloat: the plan says that you choose there, and which release it is'

        Assert-Udp ((@(Get-UdpShutUp10GuiArguments -Context $context) -join ' ') -eq '/lang:en' -and (@(Get-UdpShutUp10Plan -Context $context -Options @{ Mode = 'Gui' }) -join ' ') -match 'in English') 'ShutUp10++ opens in English'
        Assert-Udp ((@(Get-UdpBrowserPlan -Context $context -Options @{ Browser = 'chrome' }) -join ' ') -match 'Language: English') 'Chrome''s plan says that it is in English'
        $dry = Invoke-UdpBrowser -Context $context -Options @{ Browser = 'brave'; Extensions = $true; ExtensionIds = @('ddkjiahejlhfcafbddmgiahcphecmpfh'); Taskbar = $true; SetDefault = $true }
        Assert-Udp ($dry.Status -eq 'Success' -and $dry.Message -eq 'Dry run: nothing installed or changed for Brave.') "A dry run of the browser step does not claim that anything was installed ($($dry.Message))"
        $plan = @(Get-UdpEdgeRemovalPlan -Context $context -Options @{ Enabled = $true })
        Assert-Udp ($plan.Count -ge 1 -and (-not (Test-UdpEdgeInstalled) -or ($plan[0] -like "*$($config.tools.edgeRemoval.revision.Substring(0, 7))*"))) "The plan of the Edge removal names the pinned revision ($($plan[0]))"
        foreach ($guide in @((Get-UdpWin11DebloatBriefing), 'Apply Changes', 'restore point', 'Edge'), @((Get-UdpShutUp10Briefing), 'recommended'), @((Get-UdpBcuBriefing), 'Uninstall'), @((Get-UdpNVCleanstallBriefing), 'driver'), @((Get-UdpAutorunsBriefing), 'untick')) {
            $lacks = @($guide[1..($guide.Count - 1)] | Where-Object { $guide[0] -notmatch $_ })
            Assert-Udp ($lacks.Count -eq 0 -and $guide[0] -match '(?m)^## ') "A guide says what matters ($($guide[1..($guide.Count - 1)] -join ', '))"
        }

        $xml = [xml](New-UdpTaskbarLayoutXml -Pins @(
                [pscustomobject]@{ type = 'DesktopApp'; id = 'Microsoft.Windows.Explorer' },
                [pscustomobject]@{ type = 'DesktopLink'; id = '%ALLUSERSPROFILE%\Microsoft\Windows\Start Menu\Programs\A & B.lnk' },
                [pscustomobject]@{ type = 'UWA'; id = 'Microsoft.WindowsStore_8wekyb3d8bbwe!App' }))
        $pins = @($xml.LayoutModificationTemplate.CustomTaskbarLayoutCollection.TaskbarLayout.TaskbarPinList.ChildNodes)
        Assert-Udp ($xml.LayoutModificationTemplate.CustomTaskbarLayoutCollection.PinListPlacement -eq 'Replace' -and $pins.Count -eq 3 -and @($pins | Where-Object { $_.PinGeneration -ne '1' }).Count -eq 0) 'The taskbar layout replaces Windows'' own pins, and every pin can be unpinned for good'
        Assert-Udp ($pins[1].DesktopApplicationLinkPath -eq '%ALLUSERSPROFILE%\Microsoft\Windows\Start Menu\Programs\A & B.lnk') 'and can have any name'
        $builds = @(@(26200, 1, $true), @(26100, 4484, $true), @(26100, 4483, $false), @(22631, 5549, $true), @(22000, 9999, $false), @(19045, 1, $false))
        $wrong = @($builds | Where-Object { (Test-UdpTaskbarLayoutSupported -Context @{ System = @{ Build = $_[0]; UBR = $_[1] } }) -ne $_[2] } | ForEach-Object { "$($_[0]).$($_[1])" })
        Assert-Udp ($wrong.Count -eq 0) "UDP knows which builds of Windows have that policy ($($wrong -join ', '))"
    }

    Test-UdpGroup 'Helpers' 'The settings file of BCU' {
        $folder = Join-Path (New-UdpTestContext).WorkDir 'bcu'
        New-Item -ItemType Directory -Path (Join-Path $folder 'win-x64') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $folder 'BCUninstaller.exe'), '')
        $settings = Join-Path $folder 'BCUninstaller.settings'
        Assert-Udp ((Get-UdpBcuSettingsPath -ExePath (Join-Path $folder 'win-x64\BCUninstaller.exe')) -eq $settings -and (Get-UdpBcuSettingsPath -ExePath (Join-Path $folder 'flat\BCUninstaller.exe')) -eq (Join-Path $folder 'flat\BCUninstaller.settings')) 'It is next to BCU''s launcher, or next to BCU when there is none'
        $read = { ([xml][System.IO.File]::ReadAllText($settings)).Settings }
        $before = Set-UdpBcuLanguage -SettingsPath $settings -Value 'en-US'
        $new = & $read
        Assert-Udp ($before -eq '' -and $new.Language -eq 'en-US' -and $null -ne $new.SelectSingleNode('MiscVersion')) 'A new one has the language, and the MiscVersion without which BCU throws it away'
        [System.IO.File]::WriteAllText($settings, '<?xml version="1.0" encoding="utf-8"?><Settings><MiscVersion>6.3.0.0</MiscVersion><Language>fr-FR</Language><MiscUserId>42</MiscUserId></Settings>')
        $before = Set-UdpBcuLanguage -SettingsPath $settings -Value 'en-US'
        $new = & $read
        Assert-Udp ($before -eq 'fr-FR' -and $new.Language -eq 'en-US' -and $new.MiscUserId -eq '42' -and $new.MiscVersion -eq '6.3.0.0') 'One that is there keeps its other settings'
        [System.IO.File]::WriteAllText($settings, 'not xml')
        [void](Set-UdpBcuLanguage -SettingsPath $settings -Value 'en-US')
        Assert-Udp ((& $read).Language -eq 'en-US') 'One that cannot be read is replaced'
    }

    Test-UdpGroup 'Helpers' 'Tools prepared ahead' {
        $context = New-UdpTestContext
        $folder = Join-Path $context.WorkDir 'prepared\tool'
        New-Item -ItemType Directory -Path (Join-Path $folder 'sub') -Force | Out-Null
        $exe = Join-Path $folder 'tool.exe'
        [System.IO.File]::WriteAllText($exe, 'program')
        [System.IO.File]::WriteAllText((Join-Path $folder 'sub\data.bin'), 'data')
        $manifest = Get-UdpFolderManifest -Folder $folder
        $same = Test-UdpFolderManifest -Folder $folder -Manifest $manifest
        [System.IO.File]::WriteAllText((Join-Path $folder 'version.dll'), 'planted')
        $planted = Test-UdpFolderManifest -Folder $folder -Manifest $manifest
        Remove-Item -LiteralPath (Join-Path $folder 'version.dll')
        [System.IO.File]::WriteAllText($exe, 'changed')
        $changed = Test-UdpFolderManifest -Folder $folder -Manifest $manifest
        [System.IO.File]::WriteAllText($exe, 'program')
        Assert-Udp ($manifest.Count -eq 2 -and $manifest.ContainsKey('sub\data.bin') -and $same -and -not $planted -and -not $changed) 'The fingerprint of a folder catches an added DLL and a changed file'

        $selection = @{ shutup10 = @{ Enabled = $true; Mode = 'Gui' }; bcu = @{ Enabled = $true; Mode = 'RunOnce' }; autoruns = @{ Enabled = $true } }
        $plan = @(@{ Id = 'win11debloat' }, @{ Id = 'shutup10' }, @{ Id = 'bcu' }, @{ Id = 'browser' }, @{ Id = 'autoruns' })
        $items = { (@(Get-UdpPreparationItems -Context $context -Selection $selection -Plan $plan) | ForEach-Object { $_.Id }) -join ',' }
        $first = & $items
        $selection.bcu.Mode = 'Install'
        Assert-Udp ($first -eq 'shutup10,bcu,autoruns' -and (& $items) -eq 'shutup10,autoruns') 'ShutUp10++, BCU and Autoruns are prepared, but nothing that winget installs'

        $prepared = {
            param([string]$Status, [bool]$Security = $false)
            $entry = [hashtable]::Synchronized(@{ Name = 'Test tool'; Status = $Status; Path = $exe; Folder = $folder; Manifest = $manifest; Error = 'test failure'; Security = $Security })
            return @{ Sync = (New-UdpSync); Preparation = [hashtable]::Synchronized(@{ Lock = (New-Object object); Stop = $false; Runner = $null; Items = [hashtable]::Synchronized(@{ test = $entry }) }) }
        }
        Assert-Udp ((Get-UdpPreparedTool -Context (& $prepared 'Ready') -Id 'test') -eq $exe) 'A step uses a prepared tool whose files are unchanged'
        $pending = & $prepared 'Pending'
        Assert-Udp ($null -eq (Get-UdpPreparedTool -Context $pending -Id 'test') -and $pending.Preparation.Items.test.Status -eq 'Taken') 'A tool not started in the background yet is fetched by its step'
        Assert-Udp ($null -eq (Get-UdpPreparedTool -Context (& $prepared 'Failed') -Id 'test') -and $null -eq (Get-UdpPreparedTool -Context (& $prepared 'Failed' $true) -Id 'test')) 'So is one whose preparation or safety check failed'
        [System.IO.File]::WriteAllText($exe, 'tampered')
        Assert-Udp ($null -eq (Get-UdpPreparedTool -Context (& $prepared 'Ready') -Id 'test')) 'A prepared tool changed after its check is never used'
        Assert-Udp ($null -eq (Get-UdpPreparedTool -Context @{ Sync = (New-UdpSync) } -Id 'shutup10')) 'Without background preparation, steps fetch their tools themselves'
    }

    # ------------------------------------------------------------------ this PC
    Test-UdpGroup 'PC' 'Reading this PC' {
        $context = New-UdpTestContext
        $programs = @(Get-UdpInstalledPrograms)
        # The list removes spaces around a name and the report does not, so a few names may count once more there.
        $counted = Get-UdpDesktopProgramCount
        Assert-Udp ($programs.Count -gt 0 -and [math]::Abs($counted - @($programs | ForEach-Object { $_.name } | Sort-Object -Unique).Count) -le 3) "The list of apps has the desktop programs the report counts ($counted)"
        $problem = ''
        $apps = @()
        try { $apps = @(Get-UdpInstalledStoreApps) } catch { $problem = $_.Exception.Message }
        if ($problem -and $env:CI -eq 'true') { Write-Host "  skip  this Windows has no Store apps ($problem)" -ForegroundColor Yellow }
        else { Assert-Udp (-not $problem -and @($apps | Where-Object { -not $_.name -or $_.id -notmatch '^Store\\.+_[a-z0-9]+$' }).Count -eq 0) "Windows lists its Store apps ($($apps.Count)) with a name and a package family name $problem" }
        $browsers = @(Get-UdpInstalledBrowsers)
        Assert-Udp (@($browsers | Where-Object { $_ -is [array] -or -not $_ }).Count -eq 0 -and @(Get-UdpEdgeExePaths | Where-Object { $_ -is [array] }).Count -eq 0) "The installed browsers are a flat list ($($browsers -join ', '))"
        Assert-Udp (@(Get-UdpEdgeShortcuts | Where-Object { $_ -notlike '*.lnk' }).Count -eq 0 -and (Test-UdpEdgeRedirectLeftover) -is [bool] -and $null -eq (Get-UdpEdgeInstallerLog -Since (Get-Date).AddDays(1))) 'Edge''s shortcuts, leftovers and log are found without changing anything'
        $firefox = $config.tools.browser.browsers.firefox
        if (Test-UdpBrowserInstalled -Browser $firefox) {
            $types = Get-UdpBrowserAssociations -Browser $firefox
            Assert-Udp ($types -and @($types.Associations | Where-Object { $_.Identifier -eq 'https' }).Count -eq 1) "The file types of Firefox are read ($(@($types.Associations).Count))"
        }

        $ram = Get-UdpRamInUseGB
        $total = (Get-CimInstance -ClassName Win32_OperatingSystem).TotalVisibleMemorySize / 1MB
        Assert-Udp ($ram -gt 0 -and $ram -lt $total) ("RAM in use is read like Task Manager ({0} GB of {1:N1} GB)" -f $ram, $total)
        $snapshot = Get-UdpSnapshot -RamSamples 2
        $rows = @(Get-UdpReportRows -Before $snapshot -After $snapshot)
        Assert-Udp ($snapshot.Processes -gt 0 -and $snapshot.RamUsedGB -gt 0 -and $snapshot.DesktopPrograms -gt 0 -and $rows.Count -in 7, 8 -and @($rows | Where-Object { $_.Change -ne 'no change' }).Count -eq 0) "This PC can be measured and compared ($($snapshot.Processes) processes, $($snapshot.RamUsedGB) GB, $($snapshot.StartupEntries) startup entries, $($snapshot.StoreApps) Store apps)"
        Assert-Udp ((Get-UdpSnapshot -RamGB 3.456).RamUsedGB -eq 3.46) 'RAM measured beforehand is kept'
        $state = @{}
        $first = Get-UdpCpuLoad -State $state
        Start-Sleep -Milliseconds 1200
        $second = Get-UdpCpuLoad -State $state
        Assert-Udp ($null -eq $first -and $second -is [int] -and $second -ge 0 -and $second -le 100) "How busy the processor is comes from two readings ($second%)"

        # On a thread of its own, as the report does it: this also loads all of UDP there.
        $readings = [hashtable]::Synchronized(@{ Count = 0; Cpu = $null; Ram = $null; UptimeMinutes = 0; Stop = $false; Error = $null; OwnPoints = -1 })
        $job = Start-UdpBackground -Context $context -Function 'Invoke-UdpReportSampler' -Parameters @{ Readings = $readings }
        for ($i = 0; $i -lt 300 -and $readings.Count -lt 1 -and -not $readings.Error -and -not $job.Shared.Done; $i++) { Start-Sleep -Milliseconds 100 }
        $readings.Stop = $true
        $ended = Stop-UdpBackground -Job $job -WaitSeconds 15
        Assert-Udp ($ended -and $readings.Count -ge 1 -and $readings.Ram -gt 0 -and $readings.UptimeMinutes -gt 0 -and -not $job.Shared.Error) "RAM and uptime are read on a thread, which then ends ($($readings.Ram) GB, up $([int]$readings.UptimeMinutes) min$(if ($readings.Error) { "; $($readings.Error)" })$(if ($job.Shared.Error) { "; $($job.Shared.Error)" }))"

        $cpu = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1
        $type = 'x86'
        if ($cpu.Architecture -eq 12) { $type = 'arm64' } elseif ([Environment]::Is64BitOperatingSystem) { $type = 'x64' }
        Assert-Udp ((Get-UdpArchitecture) -eq $type) "The type of the processor from the registry is the one WMI says ($type)"
        $last = Get-UdpLastWindowsUpdate
        Assert-Udp ($last -le (Get-Date) -and ($last -eq [datetime]::MinValue -or $last.Year -ge 2015) -and (Get-UdpWindowsUpdateState) -in 'busy', 'waiting', '') "Windows says when it last updated itself ($(Format-UdpTime -Format 'yyyy-MM-dd' -Time $last))"
        $system = Get-UdpCheckedSystem -Context $context
        $text = Format-UdpSystemInfo -System $system
        Assert-Udp ($system.Open.Count -eq 0 -and $system.Build -eq (Get-UdpWindowsInfo).Build -and $text -like '*Windows*') "All questions about this PC have an answer (still open: $($system.Open -join ', '))"
    }

    # UI Automation needs a desktop session, so this is skipped in CI. A small "UDP self-test" window opens
    # minimized and then normally. It waits for the test to say when: one look can take more than a second on
    # a busy PC.
    Test-UdpGroup 'PC' 'Windows of tools' {
        if ($env:CI -eq 'true' -or -not [Environment]::UserInteractive) { Write-Host '  skip  these checks need a desktop session (not run in CI)' -ForegroundColor Yellow; return }
        $context = New-UdpTestContext
        $signal = Join-Path $context.WorkDir 'window-signal.txt'
        $command = Join-Path $context.WorkDir 'window-command.txt'
        $childScript = @'
Add-Type -AssemblyName PresentationFramework
$w = New-Object System.Windows.Window
$w.Title = 'UDP self-test'; $w.Width = 320; $w.Height = 160; $w.WindowState = 'Minimized'
$w.Add_Loaded({ [IO.File]::WriteAllText('SIGNAL', 'minimized') })
$watch = [Diagnostics.Stopwatch]::StartNew()
$t = New-Object System.Windows.Threading.DispatcherTimer
$t.Interval = [TimeSpan]::FromMilliseconds(100)
$t.Add_Tick({
        $command = ''
        try { $command = [IO.File]::ReadAllText('COMMAND') } catch { }
        if ($command -eq 'show' -and $w.WindowState -ne 'Normal') { $w.WindowState = 'Normal' }
        if ($command -eq 'close' -or $watch.Elapsed.TotalSeconds -gt 90) { $w.Close() }
    })
$t.Start()
[void]$w.ShowDialog()
'@.Replace('SIGNAL', $signal.Replace("'", "''")).Replace('COMMAND', $command.Replace("'", "''"))
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($childScript))
        $child = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList "-NoProfile -WindowStyle Hidden -EncodedCommand $encoded" -PassThru
        for ($i = 0; $i -lt 300 -and -not (Test-Path -LiteralPath $signal); $i++) { Start-Sleep -Milliseconds 100 }
        Start-Sleep -Milliseconds 300
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $child.Id)
        $windows = [System.Windows.Automation.AutomationElement]::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $condition).Count
        Assert-Udp ($windows -ge 1 -and (Test-UdpWindowShown -ProcessId $child.Id) -eq $false) 'A minimized window of a tool does not count as opened'
        [System.IO.File]::WriteAllText($command, 'show')
        $seen = $false
        for ($i = 0; $i -lt 100 -and -not $seen; $i++) { Start-Sleep -Milliseconds 200; $seen = ((Test-UdpWindowShown -ProcessId $child.Id) -eq $true) }
        Assert-Udp $seen 'One on screen does'
        [System.IO.File]::WriteAllText($command, 'close')
        if (-not $child.WaitForExit(15000)) { $child.Kill() }

        if ($isSta) {
            $context.Splash = Show-UdpSplash -Root $root -Text 'Self-test: starting...'
            Set-UdpSplashText -Splash $context.Splash -Text 'Self-test: checking...'
            $shown = $context.Splash.IsVisible -and $context.Splash.Tag.Text -eq 'Self-test: checking...'
            Close-UdpSplash -Context $context
            Assert-Udp ($shown -and $null -eq $context.Splash) 'The "UDP is starting" window shows, updates its text and closes'
        }
    }

    # ------------------------------------------------------------------ online
    # What has changed since this version of UDP was tested. No failure: UDP goes on using what it knows.
    $newer = {
        param($Tool)
        try {
            $request = [System.Net.WebRequest]::CreateHttp("https://github.com/$($Tool.githubRelease.repo)/releases/latest")
            $request.AllowAutoRedirect = $false
            $request.UserAgent = 'UDP'
            $request.Timeout = 20000
            $answer = $request.GetResponse()
            $tag = ($answer.Headers['Location'] -split '/')[-1]
            $answer.Close()
            if ($tag -and $tag -ne $Tool.githubRelease.tag) {
                Write-Host "  note  $($Tool.name) $tag is out. This version of UDP uses $($Tool.githubRelease.tag); see integrity.notes in config/tools.json." -ForegroundColor Yellow
                if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host "::notice title=$($Tool.name) $tag is out::UDP uses $($Tool.githubRelease.tag)" }
            }
        }
        catch { Write-Host "  note  GitHub does not say which release of $($Tool.name) is the latest: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    if ($Online -or $Part -eq 'Tools') {
        Test-UdpGroup 'Tools' 'Online: the Edge removal script' {
            $context = New-UdpTestContext
            Initialize-UdpNetwork
            $edge = $config.tools.edgeRemoval
            $file = Join-Path $context.WorkDir $edge.name
            Invoke-UdpDownload -Uri $edge.url -OutFile $file | Out-Null
            Assert-Udp (Test-UdpFileHash -Path $file -ExpectedSha256 $edge.sha256) "$($edge.name) matches the pinned SHA256"
            Assert-Udp (@([System.IO.File]::ReadAllBytes($file) | Where-Object { $_ -gt 127 }).Count -eq 0) 'It is plain ASCII, so Windows PowerShell 5.1 reads it correctly'
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
            $text = [System.IO.File]::ReadAllText($file)
            Assert-Udp ($errors.Count -eq 0 -and $text.Contains('Uninstall\Microsoft Edge') -and $text.Contains('--force-uninstall')) 'It runs the uninstall command of Edge''s own entry in Settings > Apps'
            Assert-Udp ($text -notmatch 'WebView' -and $text -notmatch 'Read-Host|ReadKey|Pause') 'It does not mention WebView2 and never waits for a key press'
        }

        Test-UdpGroup 'Tools' 'Online: Win11Debloat' {
            $context = New-UdpTestContext
            Initialize-UdpNetwork
            $tool = $config.tools.win11debloat
            # Downloaded and checked the way the step does it.
            $release = Get-UdpWin11DebloatRelease -Context $context
            $problems = @(foreach ($options in @{ Mode = 'Defaults' }, @{ Mode = 'Window' }) {
                    $arguments = @(Get-UdpWin11DebloatArguments -Context $context -Options $options -AppIds 'A.One') + @('-LogPath', 'C:\logs')
                    (Get-UdpTestError { Assert-UdpWin11DebloatOptions -ScriptPath $release.Script -Arguments $arguments }).Message
                })
            Assert-Udp (($problems -join '') -eq '') "Win11Debloat $($release.Tag) matches its pinned SHA256 and knows every option UDP uses $($problems -join ' ')"
            # It opens its own window only when every option it gets is a "control" parameter.
            $text = [System.IO.File]::ReadAllText($release.Script)
            $control = @([regex]::Matches([regex]::Match($text, '\$script:ControlParams\s*=\s*([^\r\n]+)').Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
            Assert-Udp (@('Language', 'LogPath', 'WhatIf' | Where-Object { $control -notcontains $_ }).Count -eq 0 -and $text -match 'Show-MainWindow') 'It opens its own window with the options UDP gives it'
            Assert-Udp ($text -match '(?m)^# Exit codes: 0 = completed, 1 = could not run[^\r\n]*, 2 = one or more changes failed, 3 = cancelled') 'Its exit codes mean what UDP thinks'

            # The lines of its output and its log that UDP reads, and the names in UDP's guide.
            $code = (Get-ChildItem -LiteralPath $release.Root -Recurse -Filter '*.ps1' | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
            $texts = (Get-ChildItem -LiteralPath (Join-Path $release.Root "Config\Languages\$($tool.language.value)") -Filter '*.json' | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
            $missing = @(@('feature change(s) failed', 'app removal(s) failed' | Where-Object { -not $code.Contains($_) }) + @('Removing selected apps', 'execution was cancelled by the user', 'while running as administrator' | Where-Object { -not $texts.Contains($_) }))
            Assert-Udp ($missing.Count -eq 0) "UDP understands what it writes ($($missing -join ', '))"
            $labels = @([regex]::Matches((Get-UdpWin11DebloatBriefing), '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
            $missing = @($labels | Where-Object { -not $texts.Contains($_) })
            Assert-Udp ($labels.Count -ge 8 -and $missing.Count -eq 0) "Everything that UDP's guide tells you to click is there ($($missing -join ', '))"

            $catalog = @(Get-UdpWin11DebloatCatalog -Context $context -Release $release)
            $recommended = @($catalog | Where-Object { $_.Recommended })
            Assert-Udp ($recommended.Count -ge 20 -and @($recommended | Where-Object { -not $_.Description }).Count -eq 0) "UDP reads its $($recommended.Count) recommended apps and their names"
            # The question about the apps says that Copilot is not in the list and goes with the settings.
            Assert-Udp ((@($recommended | Where-Object { $_.Winget } | ForEach-Object { $_.Name }) -join ',') -eq 'Microsoft Copilot') 'Of these, only Copilot is removed with winget'
            $chrome = [System.IO.File]::ReadAllText((Join-Path $release.Root 'Config\Languages\en-US\Chrome.json')) | ConvertFrom-Json
            $copilot = @($recommended | Where-Object { $_.Winget })[0]
            $outcome = & {
                function Get-UdpStoreAppNames { return @() }
                Get-UdpWin11DebloatOutcome -Context $context -Catalog $recommended -Lines @("Removing $($copilot.Ids[-1])", ($chrome.WingetAllUsersUninstallDeferred -f $copilot.Ids[-1])) -AppIds @()
            }
            Assert-Udp (($outcome.Later -join ',') -eq 'Microsoft Copilot' -and $outcome.Left.Count -eq 0) 'UDP notices an app that goes at the next sign-in'
            $presets = ([System.IO.File]::ReadAllText((Join-Path $release.Root 'Config\DefaultSettings.json')) | ConvertFrom-Json).Settings
            Assert-Udp (@($presets | Where-Object { $_.Value -and $_.Name -in 'DisableCopilot', 'DisableWidgets' }).Count -eq 2) 'Copilot and the widgets go with its recommended settings'
            & $newer $tool
        }

        Test-UdpGroup 'Tools' 'Online: BCU and the browsers' {
            $context = New-UdpTestContext
            Initialize-UdpNetwork
            $release = $config.tools.bcu.githubRelease
            # GitHub's API allows few questions per hour and address, so its silence is no failure.
            try {
                $published = Invoke-RestMethod -Uri "https://api.github.com/repos/$($release.repo)/releases/tags/$($release.tag)" -Headers @{ 'User-Agent' = 'UDP' } -UseBasicParsing -TimeoutSec 30
                $asset = @($published.assets | Where-Object { $_.name -eq $release.asset })[0]
                Assert-Udp ($asset.digest -eq "sha256:$($release.sha256)") "BCU $($release.tag) is published with the SHA256 in tools.json"
            }
            catch { Write-Host "  skip  GitHub did not answer the question about BCU: $($_.Exception.Message)" -ForegroundColor Yellow }
            & $newer $config.tools.bcu

            # BCU's settings file, as Set-UdpBcuLanguage writes it.
            $source = "https://raw.githubusercontent.com/$($release.repo)/$($release.tag)/source/BulkCrapUninstaller"
            $text = @{}
            foreach ($name in 'Properties/Settings.settings', 'Program.cs') {
                $file = Join-Path $context.WorkDir (Split-Path -Leaf $name)
                Invoke-UdpDownload -Uri "$source/$name" -OutFile $file | Out-Null
                $text[$name] = [System.IO.File]::ReadAllText($file)
            }
            Assert-Udp ($text['Properties/Settings.settings'] -match '<Setting Name="Language"[^>]*Roaming="true"') 'It keeps its language at the top level of its settings file'
            $program = $text['Program.cs']
            Assert-Udp ($program.Contains('Element("MiscVersion")') -and $program.Contains('exeName + ".settings"') -and $program.Contains('StartsWith("win-")')) 'It reads BCUninstaller.settings next to its launcher and requires MiscVersion'

            $file = Join-Path $context.WorkDir 'ApplicationLocaleValue.yaml'
            Invoke-UdpDownload -Uri 'https://raw.githubusercontent.com/chromium/chromium/main/components/policy/resources/templates/policy_definitions/Miscellaneous/ApplicationLocaleValue.yaml' -OutFile $file | Out-Null
            $policy = [System.IO.File]::ReadAllText($file)
            Assert-Udp ($policy -match 'can_be_recommended:\s*true' -and $policy -match 'chrome\.win') 'Chrome''s language can still be set as recommended on Windows'

            # Only the first bytes of each: these files are large, and the steps check their signers.
            Add-Type -AssemblyName System.Net.Http
            $client = New-Object System.Net.Http.HttpClient
            $client.Timeout = [TimeSpan]::FromSeconds(40)
            $client.DefaultRequestHeaders.UserAgent.ParseAdd('UDP')
            $direct = @(@($config.tools.PSObject.Properties) + @($config.tools.browser.browsers.PSObject.Properties) | Where-Object { $_.Value.direct.url } | ForEach-Object { [pscustomobject]@{ Name = $_.Value.name; Answer = $client.GetAsync([string]$_.Value.direct.url, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead) } })
            $gone = @(foreach ($one in $direct) { try { $answer = $one.Answer.GetAwaiter().GetResult(); if ([int]$answer.StatusCode -ne 200) { "$($one.Name): $([int]$answer.StatusCode)" }; $answer.Dispose() } catch { "$($one.Name): $($_.Exception.GetBaseException().Message)" } })
            $client.Dispose()
            Assert-Udp ($direct.Count -ge 5 -and $gone.Count -eq 0) "The official downloads that UDP falls back to are there ($($gone -join ', '))"
        }
    }

    if ($Online -or $Part -eq 'Apps') {
        Test-UdpGroup 'Apps' 'Online: apps that can be put back' {
            $context = New-UdpTestContext
            Initialize-UdpNetwork
            # The last part of a package family name stands for the publisher. Microsoft's is always the same.
            $publishers = @{ 'Clipchamp.Clipchamp' = 'yxz26nhyzhsrt'; 'MicrosoftWindows.Client.WebExperience' = 'cw5n1h2txyewy' }
            # All questions at once: one after another they take ten times as long.
            Add-Type -AssemblyName System.Net.Http
            $client = New-Object System.Net.Http.HttpClient
            $client.Timeout = [TimeSpan]::FromSeconds(40)
            $client.DefaultRequestHeaders.UserAgent.ParseAdd('UDP')
            $store = { param($Id) $client.GetAsync("https://storeedgefd.dsx.mp.microsoft.com/v9.0/packageManifests/${Id}?market=US") }
            $questions = @(foreach ($app in $config.apps.apps) {
                    $package = ''
                    if ($app.office) { continue }
                    if ($app.store -like '9*') {
                        $package = $app.packages[0]
                        $publisher = '8wekyb3d8bbwe'
                        if ($publishers[$package]) { $publisher = $publishers[$package] }
                        $answer = $client.GetAsync(($config.apps.storeCatalog.url -f "${package}_$publisher"))
                    }
                    # Programs in the Store have no package name, so only their own page can be asked for.
                    elseif ($app.store) { $answer = & $store $app.store }
                    else { $answer = $client.GetAsync("https://github.com/microsoft/winget-pkgs/tree/master/manifests/m/$($app.winget -replace '\.', '/')") }
                    [pscustomobject]@{ App = $app; Package = $package; Answer = $answer }
                })
            # What winget may install is a list of its own: an app can be in the Store and still not be on it.
            $offers = @(foreach ($app in $config.apps.apps) {
                    $ids = @(@($app.store) + @($app.parts.PSObject.Properties | ForEach-Object { $_.Value }) | Where-Object { $_ })
                    foreach ($id in $ids) { [pscustomobject]@{ App = $app; Id = $id; Answer = (& $store $id) } }
                })
            foreach ($offer in $offers) {
                try { $text = $offer.Answer.GetAwaiter().GetResult().Content.ReadAsStringAsync().Result } catch { $text = '' }
                $offered = $text -like '*"PackageIdentifier"*'
                Assert-Udp ($offered -eq (-not $offer.App.storeOnly)) "$($offer.App.name): what apps.json says about winget and $($offer.Id) is right (winget offers it: $offered)"
            }
            # The longer lists. Single apps come and go in the Store, so only a list that is out of date fails.
            foreach ($list in @(@('moreApps', $true, 6), @('withdrawn', $false, 3))) {
                $asked = @(foreach ($app in $config.apps.($list[0])) { [pscustomobject]@{ App = $app; Answer = (& $store $app.store) } })
                $wrong = @(foreach ($offer in $asked) {
                        try { $text = $offer.Answer.GetAwaiter().GetResult().Content.ReadAsStringAsync().Result } catch { $text = '' }
                        if (($text -like '*"PackageIdentifier"*') -ne ($list[1] -and -not $offer.App.storeOnly)) { $offer.App.name }
                    })
                Assert-Udp ($asked.Count -ge 20 -and $wrong.Count -le $list[2]) "apps.json, $($list[0]): $($asked.Count) apps, changed in the Store since: $(if ($wrong) { $wrong -join ', ' } else { 'none' })"
            }
            foreach ($question in $questions) {
                $app = $question.App
                try { $answer = $question.Answer.GetAwaiter().GetResult(); $status = [int]$answer.StatusCode } catch { $status = $_.Exception.GetBaseException().Message }
                if ($question.Package -and $status -eq 200) {
                    $id = @(($answer.Content.ReadAsStringAsync().Result | ConvertFrom-Json).Products | ForEach-Object { $_.ProductId })[0]
                    Assert-Udp ($id -eq $app.store) "$($app.name): the Store has $($question.Package) as $id"
                }
                else { Assert-Udp ($status -eq 200) "$($app.name): $($app.store)$($app.winget) exists ($status)" }
            }
            $client.Dispose()
            Assert-Udp ((Find-UdpStoreId -Context $context -Family 'Microsoft.WindowsCalculator_8wekyb3d8bbwe') -eq '9WZDNCRFHVN5' -and $null -eq (Find-UdpStoreId -Context $context -Family 'Udp.NoSuchApp_8wekyb3d8bbwe')) 'UDP finds the Store ID of an app from its package family name, and none for an app that does not exist'

            $setup = $config.apps.officeSetup
            $file = Join-Path $context.WorkDir $setup.fileName
            Get-UdpCheckedFile -Uri $setup.url -OutFile $file -Label $setup.name -Signer $setup.integrity.expectedSigner | Out-Null
            Assert-Udp ((Get-Item -LiteralPath $file).Length -gt 1MB) "$($setup.name) is signed by $($setup.integrity.expectedSigner)"
            $products = (Invoke-WebRequest -Uri 'https://learn.microsoft.com/en-us/troubleshoot/microsoft-365-apps/office-suite-issues/product-ids-supported-office-deployment-click-to-run' -UseBasicParsing -TimeoutSec 30 -UserAgent 'UDP').Content
            $office = @($config.apps.apps | Where-Object { $_.office } | ForEach-Object { $_.office }) + 'OneNoteFreeRetail'
            Assert-Udp (@($office | Where-Object { -not $products.Contains($_) }).Count -eq 0) "Microsoft lists $($office -join ' and ') for its Office setup"
        }
    }

    # ------------------------------------------------------------------ dry run of every step
    if ($DryRunSteps -or $Part -eq 'DryRun') {
        Test-UdpGroup 'DryRun' 'Dry run of all steps (no window)' {
            $context = New-UdpTestContext
            Initialize-UdpNetwork
            $context.DryRun = $true
            $context.System = Get-UdpCheckedSystem -Context $context
            $context.Sync.AutoAnswer = $true
            $selection = @{
                win11debloat = @{ Enabled = $true; Mode = 'Defaults' }
                shutup10     = @{ Enabled = $true; Mode = 'Gui' }
                bcu          = @{ Enabled = $true; Mode = 'RunOnce' }
                browser      = @{ Enabled = $true; Browser = 'firefox'; Extensions = $true; ExtensionIds = @('uBlock0@raymondhill.net', 'jid1-MnnxcxisBPnSXQ@jetpack'); Taskbar = $true; SetDefault = $true }
                edge         = @{ Enabled = $true }
                nvcleanstall = @{ Enabled = $true }
                autoruns     = @{ Enabled = $true }
                Report       = $true
            }
            Invoke-UdpRun -Context $context -Selection $selection
            $item = $null
            while ($context.Sync.LogQueue.TryDequeue([ref]$item)) { Write-Host "    $($item.Text)" -ForegroundColor DarkGray }
            Assert-Udp (@($context.Sync.Results).Count -ge 7) "Every step has a result ($(@($context.Sync.Results).Count))"
            foreach ($result in $context.Sync.Results) { Assert-Udp ($result.Status -ne 'Failed') "$($result.Name): $($result.Status). $($result.Message)" }
        }
    }
}
finally { $code = Complete-UdpTest }
exit $code
