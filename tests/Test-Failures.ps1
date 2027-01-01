<#
.SYNOPSIS
    Checks what UDP does when something goes wrong: downloads that break off, servers that fall silent,
    errors from GitHub or winget, tools that never open, steps that fail, a restart in the middle of a
    run, a second start, apps that cannot be put back. Changes nothing on the system and needs no internet.

.DESCRIPTION
    Runs UDP's real functions against a small web server on this PC that misbehaves on purpose, and
    with stand-ins for everything that would change the PC. Files go to a folder of its own in %TEMP%,
    also the ones UDP keeps in %ProgramData%.

    Run with Windows PowerShell 5.1:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File tests\Test-Failures.ps1
    -Part runs one group only; the groups do not depend on each other and can run side by side.
    -Culture runs them as on a Windows in another language, for example tr-TR or th-TH.
#>
param([ValidateSet('All', 'Downloads', 'Runs', 'Apps', 'Tools', 'Window')][string]$Part = 'All', [string]$Culture)

. (Join-Path $PSScriptRoot 'Common.ps1')
Set-UdpTestCulture -Name $Culture

Write-Host "UDP failure tests ($($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion), $([System.Globalization.CultureInfo]::CurrentCulture.Name))" -ForegroundColor Cyan
try {
    Initialize-UdpTestFolders
    foreach ($folder in 'src\Core', 'src\Steps', 'src\UI') {
        foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
    }
    $config = Import-UdpConfig -Path (Join-Path $root 'config\tools.json')
    # Messages and questions of UDP's windows never open a real window here. A test that expects one answers it.
    $said = New-Object System.Collections.ArrayList
    $answers = New-Object System.Collections.Queue
    function Show-UdpMessage { param($Text, $Icon) [void]$said.Add($Text) }
    function Request-UdpYesNo { param($Text, $Icon, $Default, $Owner) [void]$said.Add($Text); if ($answers.Count -eq 0) { throw "Nobody answers: $Text" } return $answers.Dequeue() }

    # ------------------------------------------------------------------ downloads
    Test-UdpGroup 'Downloads' 'Downloads that go wrong' {
        # No pause between two tries.
        function Wait-UdpSeconds { param([double]$Seconds) Assert-UdpNotStopped }
        $context = New-UdpTestContext
        $file = Join-Path $context.WorkDir 'file.bin'
        $random = New-Object System.Random(1)
        $content = New-Object byte[] 3000000
        $random.NextBytes($content)
        $newContent = New-Object byte[] 2500000
        $random.NextBytes($newContent)
        $reference = Join-Path $context.WorkDir 'reference.bin'
        [System.IO.File]::WriteAllBytes($reference, $content)
        $sha = Get-UdpFileSha256 -Path $reference
        [System.IO.File]::WriteAllBytes($reference, $newContent)
        $newSha = Get-UdpFileSha256 -Path $reference

        $server = Start-UdpTestServer -Answers 'cut', 'full' -Content $content
        Invoke-UdpDownload -Uri $server.Url -OutFile $file | Out-Null
        Assert-Udp ((Get-UdpFileSha256 -Path $file) -eq $sha -and $server.Requests.Count -eq 2 -and $server.Requests[1] -match 'Range: bytes=[1-9]') 'A download that breaks off continues where it stopped'

        $server = Start-UdpTestServer -Answers 'stall', 'silent', 'full' -Content $content
        Invoke-UdpDownload -Uri $server.Url -OutFile $file -SilenceSeconds 1 | Out-Null
        Assert-Udp ((Get-UdpFileSha256 -Path $file) -eq $sha -and $server.Requests.Count -eq 3) 'A server that falls silent is asked again'

        $server = Start-UdpTestServer -Answers 'cut', 'new' -Content $content -NewContent $newContent
        Invoke-UdpDownload -Uri $server.Url -OutFile $file | Out-Null
        Assert-Udp ((Get-UdpFileSha256 -Path $file) -eq $newSha) 'A file that changes on the server is downloaded from the start, never mixed'

        $server = Start-UdpTestServer -Answers 'cut', '416', 'full' -Content $content
        Invoke-UdpDownload -Uri $server.Url -OutFile $file | Out-Null
        Assert-Udp ((Get-UdpFileSha256 -Path $file) -eq $sha -and $server.Requests.Count -eq 3 -and $server.Requests[2] -notmatch 'Range:') 'A download that the server cannot continue starts over'

        $server = Start-UdpTestServer -Answers 'cut' -Content $content
        $result = Get-UdpTestError { Invoke-UdpDownload -Uri $server.Url -OutFile $file -Retries 2 }
        Assert-Udp ($result.Message -like 'Download failed:*' -and @(Get-ChildItem -LiteralPath $context.WorkDir -Filter 'file.bin*').Count -eq 0) 'A download that never completes fails and leaves no file behind'

        $server = Start-UdpTestServer -Answers 'silent' -Content $content
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Get-UdpTestError { Invoke-UdpDownload -Uri $server.Url -OutFile $file -Retries 2 -SilenceSeconds 1 }
        Assert-Udp ($result.Message -like '*did not answer*' -and $watch.Elapsed.TotalSeconds -lt 30) 'A server that never answers is given up'

        $server = Start-UdpTestServer -Answers '404' -Content $content
        $result = Get-UdpTestError { Invoke-UdpDownload -Uri $server.Url -OutFile $file }
        Assert-Udp ($result.Message -like '*404*' -and $server.Requests.Count -eq 2) 'A missing file is asked for once more, not again and again'

        $server = Start-UdpTestServer -Answers 'damaged', 'full' -Content $content
        Get-UdpCheckedFile -Uri $server.Url -OutFile $file -Label 'Test tool' -Sha256 $sha | Out-Null
        Assert-Udp ((Get-UdpFileSha256 -Path $file) -eq $sha -and $server.Requests.Count -eq 2) 'A damaged file is downloaded once more'

        $server = Start-UdpTestServer -Answers 'damaged' -Content $content
        $result = Get-UdpTestError { Get-UdpCheckedFile -Uri $server.Url -OutFile $file -Label 'Test tool' -Sha256 $sha }
        Assert-Udp ($result.Type -eq 'SecurityException' -and -not (Test-Path -LiteralPath $file) -and $server.Requests.Count -eq 2) 'A file that fails its check twice is deleted and never used'

        $server = Start-UdpTestServer -Answers 'stall' -Content $content
        Start-UdpTestClick -Context $context
        $watch.Restart()
        $result = Get-UdpTestError { Invoke-UdpDownload -Uri $server.Url -OutFile $file }
        Assert-Udp ($result.Type -eq 'OperationCanceledException' -and $watch.Elapsed.TotalSeconds -lt 25 -and $null -eq $context.Sync.Activity) 'The Skip button stops a download at once'

        $context.Sync.Aborted = $true
        $server = Start-UdpTestServer -Answers 'stall' -Content $content
        $result = Get-UdpTestError { Invoke-UdpDownload -Uri $server.Url -OutFile $file }
        Assert-Udp ($result.Type -eq 'OperationCanceledException') 'Closing UDP stops a download at once'
        Assert-Udp ((Format-UdpDownloadProgress -Received 45088768 -Total 104857600 -BytesPerSecond 2202010) -eq '43 of 100 MB (2.1 MB/s)') 'Progress reads like "43 of 100 MB (2.1 MB/s)"'
    }

    Test-UdpGroup 'Downloads' 'Errors from GitHub and winget' {
        function Wait-UdpSeconds { param([double]$Seconds) }
        function Get-UdpWingetPath { return 'winget.exe' }
        $counter = @{ Installs = 0 }
        function Invoke-UdpProcess {
            param($FilePath, $ArgumentList, $Label, $Activity)
            if ($ArgumentList[0] -ne 'install') { return 0 }
            $counter.Installs++
            return $codes[$counter.Installs - 1]
        }
        $context = New-UdpTestContext
        $codes = @(-2145844844, 0)
        Assert-Udp ((Install-UdpWingetPackage -Context $context -Id 'Test').Success -and $counter.Installs -eq 2) 'winget: an error that passes by itself (0x80190194) is tried once more'
        $codes = @(-1978334964, 0)
        $counter.Installs = 0
        Assert-Udp (-not (Install-UdpWingetPackage -Context $context -Id 'Test').Success -and $counter.Installs -eq 1) 'winget: a cancelled installation is not started again'

        # "Internal error" (0x8A150001): another program used winget at the same moment.
        & {
            $asked = @{ Count = 0; Codes = @() }
            function Invoke-UdpProcess { param($FilePath, $ArgumentList, $Label) $asked.Count++; return $asked.Codes[$asked.Count - 1] }
            $state = { param([int[]]$Codes) $asked.Count = 0; $asked.Codes = $Codes; Get-UdpWingetPackageState -Id 'Test' }
            Assert-Udp ((& $state @(-1978335231, 0)) -eq 'Installed' -and $asked.Count -eq 2 -and (& $state @(-1978335231, -1978335212)) -eq 'Missing' -and $asked.Count -eq 2) 'winget: its internal error passes, so UDP asks again'
            Assert-Udp ((& $state @(-1978335231, -1978335231, -1978335231, 0)) -eq 'Unknown' -and $asked.Count -eq 3) 'winget: when it does not pass, the answer is "unknown", not "not installed"'
        }
        # You stopped it: neither is it started again, nor is winget's package list refreshed.
        & {
            $asked = New-Object System.Collections.ArrayList
            function Invoke-UdpProcess { param($FilePath, $ArgumentList, $Label, $Name, $StopText, $Activity, $QuietSeconds) [void]$asked.Add("$($ArgumentList[0])|$StopText"); return $script:UdpStoppedCode }
            $result = Install-UdpWingetPackage -Context $context -Id 'Test' -Label 'Player'
            Assert-Udp (-not $result.Success -and ($asked -join ',') -eq 'install|Stop the installation' -and (Get-UdpWingetProblem -Code $result.ExitCode) -eq 'You stopped the installation.') 'winget: an installation that you stop is not started a second time'
        }
        # A tool that UDP gets with winget for one run is removed afterwards, but never one of yours.
        & {
            $tool = [pscustomobject]@{ name = 'Tool'; winget = 'Test.Tool' }
            $installed = Join-Path $context.WorkDir 'tool.exe'
            [System.IO.File]::WriteAllText($installed, 'program')
            $now = @{ State = ''; Cleanup = 0; Folder = $true; Checked = '' }
            function Get-UdpWingetPackageState { param($Id) return $now.State }
            function Register-UdpCleanup { param($Context, $Id, $Name, $Entry) $now.Cleanup++ }
            # Before the installation it is only there when it is yours.
            function Find-UdpWingetPortableFile { param($Id, $Filter) if ($Filter -eq '*.exe' -and -not $now.Folder) { return } return (Get-Item -LiteralPath $installed) }
            function Assert-UdpSignature { param($Path, $Tool) $now.Checked = $Path }
            $codes = @(0, 0, 0, 0)
            $counter.Installs = 0
            $counts = foreach ($answer in @(@('Installed', $true), @('Unknown', $true), @('Unknown', $false), @('Missing', $false))) { $now.State = $answer[0]; $now.Folder = $answer[1]; $exe = Get-UdpPortableFromWinget -Context $context -Tool $tool -ExeName 'tool.exe'; $now.Cleanup }
            Assert-Udp (($counts -join ',') -eq '0,0,1,2') 'winget: a tool is removed after the run only when it surely was not yours'
            Assert-Udp ($exe -ne $installed -and $exe -eq $now.Checked -and $exe.StartsWith($context.WorkDir) -and (Test-Path -LiteralPath $exe)) 'winget: what is checked and started is a copy that nobody else can change'
        }
        $fake = Join-Path $context.WorkDir 'winget-test.cmd'
        [System.IO.File]::WriteAllText($fake, "@if exist `"%~dp0asked.txt`" (echo v1.30.320& exit /b 0)`r`n@echo x>`"%~dp0asked.txt`"`r`n@exit /b -1978335231`r`n")
        $mark = Join-Path $context.WorkDir 'asked.txt'
        $version = & { function Get-UdpWingetPath { return $fake }; Get-UdpWingetVersion }
        $first = Test-Path -LiteralPath $mark
        Remove-Item -LiteralPath $mark
        $text = Get-UdpProcessText -FilePath $fake -ArgumentList @('list') -RetryCode -1978335231
        Remove-Item -LiteralPath $mark
        Assert-Udp ($first -and $version -eq 'v1.30.320' -and $text -like 'v1.30.320*' -and $null -eq (Get-UdpProcessText -FilePath $fake -ArgumentList @('list'))) 'winget: one failed answer at the start does not mean "no winget"'

        Assert-Udp ((Test-UdpWingetVersion 'v1.4.1') -and (Test-UdpWingetVersion 'v2.0') -and (Test-UdpWingetVersion 'preview') -and -not (Test-UdpWingetVersion 'v1.3.2691') -and -not (Test-UdpWingetVersion 'v0.9')) 'winget: a version from before 1.4 is too old'
        & {
            function Get-UdpWingetPath { return $now.Path }
            function Get-UdpWingetVersion { return $now.Version }
            $now = @{ Path = 'winget.exe'; Version = 'v1.2.10691' }
            $system = New-UdpSystem
            Update-UdpSystemWinget -System $system
            $old = "$($system.Winget) $($system.WingetTooOld)"
            $now.Version = 'v1.30.320'
            Update-UdpSystemWinget -System $system
            Assert-Udp ($old -eq 'False True' -and $system.Winget -and -not $system.WingetTooOld) 'winget: one that is too old counts as missing until it is updated'
        }
    }

    # ------------------------------------------------------------------ runs
    Test-UdpGroup 'Runs' "Win11Debloat's recommended apps" {
        $context = New-UdpTestContext
        $release = Join-Path $context.WorkDir 'w11d'
        New-Item -ItemType Directory -Path (Join-Path $release 'Config\Languages\en-US') -Force | Out-Null
        $script = Join-Path $release 'Win11Debloat.ps1'
        [System.IO.File]::WriteAllText($script, 'param([switch]$Silent, [switch]$RunDefaults, [switch]$RunDefaultsLite, [switch]$RemoveApps, [string]$Apps, [string]$Language, [string]$LogPath)')
        [System.IO.File]::WriteAllText((Join-Path $release 'Config\Apps.json'), (@{ Apps = @(
                        @{ AppId = 'Test.Clock'; SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = @('Test.Manager', 'Test.OldManager'); SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = 'Test.Notes'; SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = 'Test.NotHere'; SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = 'Test.Store'; SelectedByDefault = $false; RemovalMethod = 'Appx' },
                        @{ AppId = 'XPTEST'; SelectedByDefault = $true; RemovalMethod = 'WinGet' }) } | ConvertTo-Json -Depth 5))
        [System.IO.File]::WriteAllText((Join-Path $release 'Config\Languages\en-US\Apps.json'), '{ "Test.Clock": { "FriendlyName": "Clock", "Description": "Alarms" }, "Test.Notes": { "FriendlyName": "Notes" }, "XPTEST": { "FriendlyName": "Copilot" } }')
        $context.Win11DebloatRelease = [pscustomobject]@{ Tag = 'test'; Root = $release; Script = (Join-Path $release 'Win11Debloat.ps1') }

        $seen = @{ Installed = @('Test.Clock', 'Vendor.Test.OldManager', 'Test.Notes', 'Test.Store'); After = @(); Arguments = @(); Output = @(); Choices = @(); Answer = 'remove'; Untick = ''; Copilot = $false; Code = 0; Broken = '' }
        function Get-UdpStoreAppNames { if ($seen.Broken) { throw $seen.Broken } return $seen.Installed }
        function Get-UdpInstalledPrograms { if ($seen.Copilot) { [pscustomobject]@{ id = 'HKLM32\Microsoft Copilot'; name = 'Copilot' } } }
        function Restore-UdpExplorer { }
        function Invoke-UdpProcess {
            param($FilePath, $Label, $Lines, $WorkingDirectory, $ArgumentList)
            $seen.Arguments = $ArgumentList
            foreach ($line in $seen.Output) { [void]$Lines.Add($line) }
            $seen.Installed = $seen.After
            if ($seen.Later) { $seen.Broken = $seen.Later }
            return $seen.Code
        }
        function Request-UdpDecision {
            param($Context, $Kind, $Title, $Body, $Buttons, $Choices, $FileFilter)
            $seen.Choices = @($Choices | ForEach-Object { $_.Name })
            foreach ($choice in $Choices) { if ($choice.Name -eq $seen.Untick) { $choice.Checked = $false } }
            return $seen.Answer
        }

        $seen.Untick = 'Notes'
        $seen.After = @('Test.Notes', 'Test.Store')
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults'; RemoveDefaultApps = $true }
        Assert-Udp (($seen.Choices -join ',') -eq 'Clock,Test.Manager,Notes') 'Only recommended apps that are on this PC are listed, by name'
        Assert-Udp (($seen.Arguments -join ' ') -like '* -Silent -RunDefaultsLite -RemoveApps -Apps Test.Clock,Test.OldManager -Language en-US *') 'Only the ticked apps are passed on, with the ids that are really there'
        Assert-Udp ($result.Status -eq 'Success' -and $result.Message -like '*removed 2 app(s)*') "The result says how many apps are gone ($($result.Message))"

        $seen.Installed = @('Test.Clock', 'Test.Notes')
        $seen.After = $seen.Installed
        $seen.Untick = ''
        # It ends with code 2 when something did not work.
        $seen.Output = @('Removing Test.Clock', 'Removing Test.Notes', 'Removing XPTEST', 'WARNING: 3 app removal(s) failed:', '  - Clock', 'WARNING: 2 feature change(s) failed. See output above for details.')
        $seen.Code = 2
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp ($result.Status -eq 'Partial' -and $result.Message -like '*2 app(s) could not be removed (Clock, Notes) and 2 setting(s) could not be applied*') "What did not work is named ($($result.Message))"

        $seen.Installed = @('Test.Clock')
        $seen.After = @()
        $seen.Output = @('Removing Test.Clock', 'Removing XPTEST', 'WARNING: 1 app removal(s) failed. See output above for details.')
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp ($result.Status -eq 'Success') 'A removal that Win11Debloat could not confirm in time is not called a failure when the app is gone'
        $seen.Installed = @('Test.Clock')
        $seen.After = $seen.Installed
        $seen.Copilot = $true
        $seen.Output = @('Removing Test.Clock', 'Removing XPTEST', 'WinGet could not uninstall XPTEST while running as administrator because it is installed for user scope. The uninstall is scheduled to run at sign-in.', 'WARNING: 1 app removal(s) failed. See output above for details.')
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp ($result.Status -eq 'Partial' -and $result.Message -like '*1 app(s) could not be removed (Clock)*Copilot goes at your next sign-in*') 'An app that winget removes at the next sign-in is not called a failure'
        $seen.After = @()
        $seen.Installed = @('Test.Clock')
        $seen.Output = @('Removing Test.Clock', 'Removing XPTEST')
        $still = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        $seen.Installed = @('Test.Clock')
        $seen.Copilot = $false
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp ($still.Status -eq 'Partial' -and $still.Message -like '*(Copilot)*' -and $result.Status -eq 'Partial' -and $result.Message -like '*it says that something did not work*') 'Copilot is looked for in Windows'' own list, and a failure that it does not explain is not hidden'
        $seen.Code = 0

        # UDP could not look afterwards, or the run did not get to its end.
        $seen.Installed = @('Test.Clock')
        $seen.Later = 'the service is stopped'
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp ($result.Status -eq 'Partial' -and $result.Message -like '*UDP could not check what it did: the service is stopped*' -and $result.Message -notlike '*removed*') 'When UDP cannot look afterwards, it does not say that the apps are gone'
        $seen.Later = ''
        $seen.Broken = ''
        $texts = foreach ($code in 1, $script:UdpStoppedCode) { $seen.Installed = @('Test.Clock'); $seen.Code = $code; $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }; "$($result.Status) $($result.Message)" }
        Assert-Udp ($texts[0] -like 'Failed Win11Debloat ended with code 1, so it did not finish.*' -and $texts[1] -like 'Failed You stopped Win11Debloat before it was finished*') 'A run that did not finish, or that you stopped, has failed'
        $seen.Code = 0

        $seen.Output = @()
        $seen.Installed = @('Test.Clock')
        $seen.Answer = 'keep'
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp (($seen.Arguments -contains '-RunDefaultsLite') -and ($seen.Arguments -notcontains '-RemoveApps') -and ($seen.Arguments -notcontains '-RunDefaults')) '"Keep all apps" applies the settings and removes no app'
        $seen.Arguments = @()
        $seen.Installed = @('Test.Clock')
        $seen.Answer = 'abort'
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp ($result.Status -eq 'Skipped' -and $seen.Arguments.Count -eq 0) 'Closing UDP at that question starts nothing'

        # Without its list nobody could be asked, so no app goes.
        $seen.Answer = 'remove'
        $never = @()
        foreach ($problem in 'format', 'appx') {
            if ($problem -eq 'format') { [System.IO.File]::WriteAllText((Join-Path $release 'Config\Apps.json'), '{ "Other": 1 }') }
            else { [System.IO.File]::WriteAllText((Join-Path $release 'Config\Apps.json'), '{ "Apps": [ { "AppId": "Test.Clock", "SelectedByDefault": true } ] }'); $seen.Broken = 'no answer' }
            $seen.Choices = @()
            $seen.Installed = @('Test.Clock')
            $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults'; RemoveDefaultApps = $true }
            $never += "$($result.Status) $($seen.Choices.Count) $(@($seen.Arguments | Where-Object { $_ -in '-RunDefaults', '-RemoveApps' }).Count) $($seen.Arguments -contains '-RunDefaultsLite') $($result.Message -like '*so none of them was removed*')"
            $seen.Broken = ''
        }
        Assert-Udp (($never -join ', ') -eq 'Partial 0 0 True True, Partial 0 0 True True') "If its list of apps cannot be read, no app is removed, and UDP says so ($($never -join ', '))"

        # An option that it does not know any more.
        [System.IO.File]::WriteAllText($script, 'param([switch]$Silent, [switch]$Defaults, [string]$Language, [string]$LogPath)')
        $seen.Arguments = @()
        $result = Get-UdpTestError { Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults'; RemoveDefaultApps = $false } }
        Assert-Udp ($result.Message -like '*does not know -RunDefaultsLite*Nothing was changed.' -and $seen.Arguments.Count -eq 0) 'A Win11Debloat that does not know UDP''s options is not started, least of all without a window'
    }

    Test-UdpGroup 'Runs' 'What Win11Debloat did in its own window' {
        $context = New-UdpTestContext
        $context.Win11DebloatRelease = [pscustomobject]@{ Tag = 'test'; Root = $context.WorkDir; Script = (Join-Path $context.WorkDir 'Win11Debloat.ps1') }
        [System.IO.File]::WriteAllText($context.Win11DebloatRelease.Script, 'param([string]$Language, [string]$LogPath)')
        $seen = @{ Installed = @(); Lines = @(); Mine = @() }
        function Get-UdpStoreAppNames { return $seen.Installed }
        function Get-AppxPackage { param($ErrorAction) foreach ($name in $seen.Mine) { [pscustomobject]@{ Name = $name } } }
        function Get-UdpInstalledStoreApps { foreach ($name in $seen.Mine) { [pscustomobject]@{ id = "Store\${name}_x"; name = $name; package = $name; version = '1' } } }
        function Restore-UdpExplorer { }
        function Get-UdpWin11DebloatCatalog { param($Context, $Release) return @([pscustomobject]@{ Ids = @('Test.Clock'); Name = 'Clock'; Description = ''; Recommended = $true; Winget = $false }) }
        function Request-UdpDecision { param($Context, $Kind, $Title, $Body, $Buttons) return 'launch' }
        function Invoke-UdpInteractiveProcess {
            param($FilePath, $ArgumentList, $WorkingDirectory, $Label)
            $folder = $ArgumentList[[array]::IndexOf($ArgumentList, '-LogPath') + 1]
            [System.IO.File]::AppendAllText((Join-Path $folder 'Win11Debloat.log'), (@("D$([char]0xE9)but de la transcription") + $seen.Lines + '' -join "`r`n"), [System.Text.Encoding]::UTF8)
            return [pscustomobject]@{ ExitCode = 0; Shown = $true; Seconds = 60 }
        }
        $run = { param([string[]]$Lines, [string[]]$Installed) $seen.Lines = $Lines; $seen.Installed = $Installed; Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Window' } }

        $result = & $run @('> Removing selected apps for all users...', 'Removing Test.Clock', '> Disabling Bing...', "L'op$([char]0xE9)ration a r$([char]0xE9)ussi.", "AVERTISSEMENT : 1 feature change(s) failed. See output above for details.") @()
        Assert-Udp ($result.Status -eq 'Partial' -and $result.Message -like '*1 setting(s) could not be applied*') "A setting that failed is said ($($result.Message))"
        $result = & $run @('> Creating registry backup...', '> Removing selected apps for all users...', 'Removing Test.Clock', '> Disabling Bing...', '> Disabling tips...', 'All changes have been applied successfully!') @('Test.Other')
        Assert-Udp ($result.Status -eq 'Success' -and $result.Message -like '*took care of 2 setting(s) and the * app(s) you chose (*). UDP checked: these apps are gone.*') 'and only the last run in its log counts'
        $result = & $run @('> Removing selected apps for all users...', 'Removing Test.Clock', 'All changes have been applied successfully!') @('Test.Clock')
        Assert-Udp ($result.Status -eq 'Partial' -and $result.Message -like '*1 app(s) are still there (Clock)*') 'An app that is still there is named, even when Win11Debloat reports success'
        # Removed for one person: for the others it may well be there.
        $lines = @('> Removing selected apps for the current user...', 'Removing Test.Clock', 'All changes have been applied successfully!')
        $seen.Mine = @('Test.Clock')
        $still = & $run $lines @('Test.Clock')
        $seen.Mine = @('Test.Other')
        $gone = & $run $lines @('Test.Clock')
        $other = & $run @('> Removing selected apps for user Anna...', 'Removing Test.Clock') @('Test.Clock')
        Assert-Udp ($still.Status -eq 'Partial' -and $still.Message -like '*still there (Clock)*' -and $gone.Status -eq 'Success' -and $gone.Message -like '*UDP checked: these apps are gone.*') 'When it was only to go for you, UDP looks at your apps'
        Assert-Udp ($other.Status -eq 'Success' -and $other.Message -like '*UDP cannot check another person''s apps: Clock.*' -and $other.Message -notlike '*are gone*') 'and for somebody else it does not claim to know'
        $result = & $run @('> Disabling Bing...', 'AVERTISSEMENT : Script execution was cancelled by the user. Any remaining changes were not applied.') @()
        Assert-Udp ($result.Status -eq 'Partial' -and $result.Message -like '*you stopped it before it was finished*') 'A run that was cancelled is not called done'
        $result = & $run @('> Creating registry backup...', 'Error: Registry backup failed before applying changes.', '> Disabling Bing...') @()
        Assert-Udp ($result.Status -eq 'Partial' -and $result.Message -like '*it ended with an error (Registry backup failed before applying changes)*') 'An error that stopped it is said'
        $result = & $run @('') @()
        Assert-Udp ($result.Status -eq 'Skipped' -and $result.Message -like '*without applying anything*') 'Closing it without applying anything is not called done either'
    }

    Test-UdpGroup 'Runs' 'The restore point, and going back to it' {
        $context = New-UdpTestContext
        $seen = @{ Runs = @(); Points = @(); Code = 0; Started = @(); Task = $true; Boot = (Get-Date).AddDays(-1); Last = 1; Exit = 0; Update = [datetime]::MinValue }
        # Exits: the exit codes of the next programs, then Exit.
        function Invoke-UdpProcess {
            param($FilePath, $ArgumentList, $Label)
            $seen.Runs += "$(Split-Path -Leaf $FilePath) $($ArgumentList -join ' ')"
            if ($seen.Exits.Count -eq 0) { return $seen.Exit }
            $code, $seen.Exits = $seen.Exits
            return $code
        }
        function Get-UdpLastWindowsUpdate { return $seen.Update }
        function Invoke-CimMethod { param($Namespace, $ClassName, $MethodName, $Arguments, $ErrorAction) $seen.Runs += "$ClassName.$MethodName $($Arguments.SequenceNumber)"; if ($MethodName -eq 'Restore') { return @{ ReturnValue = $seen.Code } } return @{ ReturnValue = $seen.Last } }
        function Get-CimInstance { param($ClassName, $ErrorAction) return @{ LastBootUpTime = $seen.Boot } }
        function Start-Process { param($FilePath, $ArgumentList, $WindowStyle) $seen.Started += "$(Split-Path -Leaf $FilePath) $ArgumentList" }
        function Unregister-UdpRestartTask { param($Context) $seen.Task = $false }
        $space = { param($Limit, $Used, $Size, $Free) @{ Limit = $Limit * 1GB; Used = $Used * 1GB; Size = $Size * 1GB; Free = $Free * 1GB } }

        # Point-in-time restore's own maximum. Value: $null while nobody has changed it.
        $setting = @{ There = $false; Value = $null; Set = @() }
        function Test-Path { param($Path, $LiteralPath, $PathType, $ErrorAction) if ($Path -like '*\PITR\Settings') { return $setting.There } Microsoft.PowerShell.Management\Test-Path @PSBoundParameters }
        function Get-ItemProperty { param($Path, $ErrorAction) if ($null -ne $setting.Value) { return [pscustomobject]@{ MaxGlobalSize_UX = $setting.Value } } }
        function Set-ItemProperty { param($Path, $Name, $Value, $Type, $ErrorAction) if ($setting.Broken) { throw 'access denied' } $setting.Set += "$Name=$Value"; $setting.Value = $Value }

        # The first one is the test PC whose restore point was gone after 46 minutes.
        Assert-Udp ((Get-UdpWantedRestoreSpace -Space (& $space 3.94 0.46 78.9 43.6)) -eq 20GB -and (Get-UdpWantedRestoreSpace -Space (& $space 6 1 400 200)) -eq 40GB -and (Get-UdpWantedRestoreSpace -Space (& $space 19 1 2000 1500)) -eq 50GB) 'A restore point gets 10% of the drive, between 20 and 50 GB'
        Assert-Udp ((Get-UdpWantedRestoreSpace -Space (& $space 1.3 1 64 6)) -eq 4GB) 'but never more than half of what is free'
        $said = Expand-UdpRestoreSpace -Space (& $space 3.94 0.46 78.9 43.6)
        Assert-Udp ($seen.Runs.Count -eq 1 -and $seen.Runs[0] -eq "vssadmin.exe resize shadowstorage /for=$env:SystemDrive /on=$env:SystemDrive /maxsize=20480MB" -and $setting.Set.Count -eq 0 -and $said -like '*up to 20 GB*(before: 4 GB)*') 'Windows'' own tool makes the room larger, and UDP says so'
        $said = (Expand-UdpRestoreSpace -Space @{ Limit = -1; Used = 0; Size = 64GB; Free = 60GB }) + (Expand-UdpRestoreSpace -Space (& $space 75 1 500 200))
        Assert-Udp ($seen.Runs.Count -eq 1 -and $said -eq '') 'and never smaller'

        $setting.There = $true
        Expand-UdpRestoreSpace -Space (& $space 75 1 500 200)
        Assert-Udp ($seen.Runs.Count -eq 1 -and ($setting.Set -join ',') -eq 'MaxGlobalSize_UX=51200') 'Point-in-time restore gets the same maximum, or it would take the room back after the next start'
        Expand-UdpRestoreSpace -Space (& $space 75 1 500 200)
        $setting.Value = $null
        Expand-UdpRestoreSpace -Space (& $space 40 1 2000 30)
        Assert-Udp ($setting.Set.Count -eq 1) 'which also never becomes smaller, not even than Windows'' own 2%'
        $setting.Broken = $true
        [void](Expand-UdpRestoreSpace -Space (& $space 9.3 1 464 117))
        Assert-Udp ($seen.Runs.Count -eq 2 -and $seen.Runs[1] -like '*/maxsize=47513MB') 'If that setting cannot be changed, the room still gets larger'

        Assert-Udp ((Get-UdpRestoreSpaceNote -Space (& $space 10 1 64 12.5)) -like ' Only 12 GB are free*' -and (Get-UdpRestoreSpaceNote -Space (& $space 10 1 64 30)) -eq '' -and (Get-UdpRestoreSpaceNote -Space $null) -eq '') 'UDP warns when so little is free that Windows may delete it'

        # As Windows reported it on the test PC: this one was made after UDP's own had been deleted.
        function Get-ComputerRestorePoint { param($ErrorAction) return [pscustomobject]@{ SequenceNumber = 2; Description = 'Scheduled Checkpoint'; CreationTime = '20261227155007.413807-000' } }
        $local = [datetime]'2026-12-27T15:50:07Z'
        $before = Get-UdpRestorePoints
        $seen.Update = $local.AddMinutes(20)
        $after = Get-UdpRestorePoints
        $seen.Update = [datetime]::MinValue
        Assert-Udp ($before.Number -eq 2 -and -not $before.Own -and [math]::Abs(($before.Date - $local).TotalSeconds) -lt 1) 'A restore point is read with its local time'
        Assert-Udp (-not $before.Updated -and $after.Updated) 'and UDP knows whether Windows has updated itself since'

        function Get-UdpRestorePoints { param($Context) if ($seen.Points -is [string]) { throw $seen.Points } $seen.Points }
        $point = [pscustomobject]@{ Number = 7; Name = 'UDP (Ultimate Debloat Pack) 2026-12-27 15:30'; Date = [datetime]'2026-12-27T15:30:31'; Own = $true }
        $context.RestorePoint = $point.Name
        $seen.Points = @($point)
        $kept = Test-UdpRestorePointKept -Context $context
        $seen.Points = @()
        Assert-Udp ($kept -and -not (Test-UdpRestorePointKept -Context $context)) 'A restore point that Windows deleted during the run is noticed'
        $seen.Points = 'access denied'
        Assert-Udp (Test-UdpRestorePointKept -Context $context) 'When Windows does not say, UDP does not raise an alarm'

        $note = Join-Path $env:ProgramData 'UDP\restore.json'
        $seen.Runs = @()
        $seen.Code = 2147943458
        $result = Invoke-UdpSystemRestore -Context $context -Point $point
        Assert-Udp ($result.Status -eq 'Failed' -and $result.Message -like '*0x80070422*' -and $seen.Started.Count -eq 0 -and -not (Test-Path -LiteralPath $note)) 'When Windows refuses a restore, the PC is not restarted'
        $context.DryRun = $true
        $before = $seen.Runs.Count
        [void](Invoke-UdpSystemRestore -Context $context -Point $point)
        Assert-Udp ($seen.Runs.Count -eq $before -and $seen.Started.Count -eq 0) 'A dry run restores nothing'
        $context.DryRun = $false
        $seen.Code = 0
        $result = Invoke-UdpSystemRestore -Context $context -Point $point
        Assert-Udp ($result.Status -eq 'Success' -and $seen.Runs[-2] -eq 'SystemRestore.Restore 7' -and $seen.Runs[-1] -like 'shutdown.exe /r *' -and @($seen.Runs -like 'shutdown*').Count -eq 1 -and -not $seen.Task) 'A restore tells Windows which point, then restarts the PC once'
        $seen.Exit = 1190
        $result = Invoke-UdpSystemRestore -Context $context -Point $point
        $seen.Exit = 0
        Assert-Udp ($result.Status -eq 'Success' -and $result.Message -like '*did not restart by itself*restart it now*') 'If that restart is refused, UDP asks for it'
        Assert-Udp ($null -eq (Get-UdpRestoreOutcome) -and (Test-Path -LiteralPath $note)) 'Before that restart there is nothing to report'
        $seen.Boot = (Get-Date).AddMinutes(5)
        $outcome = Get-UdpRestoreOutcome
        Assert-Udp ($outcome.Worked -and $outcome.Date -eq $point.Date -and $null -eq (Get-UdpRestoreOutcome)) 'After it, UDP says once whether Windows could do it'
        [void](Invoke-UdpSystemRestore -Context $context -Point $point)
        $seen.Last = 0
        $failed = (Get-UdpRestoreOutcome).Worked
        [void](Invoke-UdpSystemRestore -Context $context -Point $point)
        $seen.Last = 7
        $unknown = (Get-UdpRestoreOutcome).Worked
        Assert-Udp ($failed -eq $false -and $unknown -eq $false -and -not (Test-Path -LiteralPath $note)) 'also when it failed, or when Windows says something new'

        # Windows has updated itself after the restore point.
        $seen.Runs = @()
        $seen.Started = @()
        $seen.Update = $point.Date.AddMinutes(38)
        $result = Invoke-UdpSystemRestore -Context $context -Point $point
        Assert-Udp ($result.Status -eq 'Skipped' -and $seen.Runs.Count -eq 0 -and $seen.Started.Count -eq 0) 'After a Windows update, nothing is restored from inside Windows'
        $recovery = { param([int[]]$Codes) $seen.Runs = @(); $seen.Exits = @($Codes); Restart-UdpToRecovery -Context $context -Point $point }
        $result = & $recovery @(0, 0)
        # Not "shutdown /r /o": Windows refuses that in a remote session (code 87).
        Assert-Udp ($result.Status -eq 'Success' -and $seen.Runs.Count -eq 2 -and $seen.Runs[0] -eq 'ReAgentc.exe /boottore' -and $seen.Runs[1] -like 'shutdown.exe /r /t 15 /c *' -and -not (Test-Path -LiteralPath $note)) 'but the PC restarts into Windows'' recovery menu'
        $result = & $recovery @(2, 0, 0, 0)
        Assert-Udp ($result.Status -eq 'Success' -and (($seen.Runs | Select-Object -First 3) -join ', ') -eq 'ReAgentc.exe /boottore, ReAgentc.exe /enable, ReAgentc.exe /boottore') 'When that menu is switched off, UDP switches it on'
        $result = & $recovery @(2, 2, 2)
        Assert-Udp ($result.Status -eq 'Failed' -and $result.Message -like '*(code 2). Nothing was changed.*' -and @($seen.Runs -like 'shutdown*').Count -eq 0) 'Without that menu, the PC is not restarted and UDP says so'
        $result = & $recovery @(0, 1190)
        Assert-Udp ($result.Status -eq 'Failed' -and $result.Message -like '*1190*Restart it in the Start menu*') 'When only the restart does not work, UDP asks for it'
        $context.DryRun = $true
        [void](& $recovery @())
        Assert-Udp ($seen.Runs.Count -eq 0) 'A dry run does not restart the PC either'
    }

    Test-UdpGroup 'Runs' 'The report, and Windows updates after it' {
        $before = @{ Processes = 5; FreeDiskGB = 159.6; RestorePointsGB = 0.5 }
        $rows = @(Get-UdpReportRows -Before $before -After @{ Processes = 5; FreeDiskGB = 157.1; RestorePointsGB = 2.9 })
        Assert-Udp ($rows.Count -eq 3 -and $rows[2].Change -like '+2.4 GB*' -and $null -eq $rows[2].Better) 'The report shows what restore points take, neither good nor bad'
        Assert-Udp (@(Get-UdpReportRows -Before @{ Processes = 5 } -After $before).Count -eq 1) 'What an older UDP did not measure is left out'

        & {
            function Update-UdpAppList { [pscustomobject]@{ name = 'Player' } }
            $context = New-UdpTestContext
            $context.Sync = $null
            $alone = Save-UdpUninstalledApps -Context $context -By 'the restart'
            $context.Sync = New-UdpSync
            [void](Save-UdpUninstalledApps -Context $context -By 'Win11Debloat')
            Assert-Udp ($alone -eq 1 -and ($context.Sync.UninstalledNames -join ',') -eq 'Player') 'Uninstalled apps are counted and named, also without a run'
        }

        $context = New-UdpTestContext
        $app = { param($Id, $Name, $Package) [pscustomobject]@{ id = $Id; name = $Name; version = '1.0'; publisher = 'Maker'; package = $Package } }
        $seen = @{ Updates = @(); Build = '26300.1'; Startup = @('OneDrive'); Date = $null
            Programs = @((& $app 'HKLM64\Tool' 'Tool 1.0'), (& $app 'HKLM64\Old' 'Old program')); Store = @((& $app 'Store\Test.Notes_x' 'Notes' 'Test.Notes')) }
        function Get-UdpInstalledUpdates { param($Since) $seen.Updates }
        function Get-UdpWindowsBuild { $seen.Build }
        function Get-UdpStartupEntryNames { $seen.Startup }
        function Get-UdpInstalledPrograms { $seen.Programs }
        function Get-UdpInstalledStoreApps { if ($seen.Store -is [string]) { throw $seen.Store } $seen.Store }
        function Get-UdpStoreAppDate { param($Id) $seen.Date }
        $last = [pscustomobject]@{ after = [pscustomobject]@{ Taken = (Get-Date).ToString('s') } }
        $review = { Get-UdpUpdateReview -Context $context -LastRun $last }
        $update = @([pscustomobject]@{ Title = '2027-01 Security Update (KB1)'; Date = (Get-Date).AddDays(10) })
        Remove-Item -LiteralPath (Get-UdpReviewPath) -Force -ErrorAction SilentlyContinue
        $seen.Updates = $update
        $old = & $review
        Save-UdpReviewList -Context $context
        $same = & $review
        $seen.Updates = @()
        $none = & $review
        Assert-Udp ($none -eq '' -and (Get-UdpUpdateReview -Context $context -LastRun $null) -eq '' -and $old -like '*(KB1)*From your next report on*' -and $same -like '*(KB1)*No app, program or startup entry came or went*') 'Updates since the last report are listed'
        $seen.Build = '26300.2'
        Assert-Udp ((& $review) -like '*from build 26300.1 to 26300.2*') 'also one that only had to wait for its restart'

        $seen.Updates = $update
        $seen.Date = $update[0].Date.AddHours(1)
        $seen.Startup = @('OneDrive', 'Teams')
        $seen.Programs = @((& $app 'HKLM64\Tool' 'Tool 1.2'))
        $seen.Store += (& $app 'Store\MicrosoftWindows.Client.WebExperience_x' 'Windows Web Experience Pack' 'MicrosoftWindows.Client.WebExperience')
        $seen.Store += (& $app 'Store\Microsoft.StartExperiencesApp_x' 'Start Experiences App' 'Microsoft.StartExperiencesApp')
        $text = & $review
        Assert-Udp ($text -like '*New since then: Widgets (possibly from 2027-01 Security Update (KB1))*Gone since then: Old program*Starts with Windows since then: Teams*' -and $text -notlike '*Tool*') 'with the names of what came and went, and the update it possibly came from'
        $seen.Store = 'the service is stopped'
        Assert-Udp ((& $review) -notlike '*Gone since then*') 'When Windows does not list its apps, nothing is called gone'
        Remove-Item -LiteralPath (Get-UdpReviewPath) -Force -ErrorAction SilentlyContinue
    }

    Test-UdpGroup 'Apps' 'Every app Win11Debloat can remove' {
        $context = New-UdpTestContext
        $context.Sync = New-UdpSync
        $store = { param($Name, $Package) [pscustomobject]@{ id = "Store\${Package}_x"; name = $Name; version = '1.0'; publisher = 'Maker'; package = $Package; removed = '2026-12-31T10:00:00'; by = 'Win11Debloat' } }
        $list = @{ Installed = @((& $store 'Calculator' 'Microsoft.WindowsCalculator')); Updated = '2026-12-31T10:00:00'
            Removed = @((& $store 'Spotify Music' 'SpotifyAB.SpotifyMusic'), (& $store 'Candy Crush Saga' 'king.com.CandyCrushSaga'), (& $store 'Maps' 'Microsoft.WindowsMaps'), (& $store 'Something else' 'Vendor.Else')) }
        function Read-UdpAppList { return $list }
        function Get-UdpWingetPath { return 'winget.exe' }
        $items = @(Get-UdpPutBackItems -Context $context)
        $item = { param($Name) @($items | Where-Object { $_.Name -eq $Name })[0] }
        Assert-Udp ((& $item 'Spotify Music').Way.Method -eq 'store' -and (& $item 'Spotify Music').Way.Id -eq '9NCBCSZSJRSB' -and (& $item 'Something else').Way.Family -eq 'Vendor.Else_x') 'A Store app of the list has its ID already, any other is looked up when it is put back'
        Assert-Udp ((& $item 'Candy Crush Saga').Way.Method -eq 'page' -and (& $item 'Candy Crush Saga').Way.Page -like 'ms-windows-store://pdp/*') 'One that winget may not install opens its page in the Store'
        Assert-Udp ((& $item 'Maps').Way.Method -eq 'page' -and (& $item 'Maps').Text -like '*does not offer it any more*' -and (& $item 'Maps').Way.PageLabel -eq 'Look for something similar') 'One the Store does not have any more says so'
        $more = @($items | Where-Object { $_.More })
        $names = @($items | ForEach-Object { $_.Name })
        Assert-Udp ($more.Count -ge 50 -and @($more | Where-Object { $_.Name -in 'Spotify', 'Calculator' }).Count -eq 0 -and @($names | Group-Object | Where-Object { $_.Count -gt 1 }).Count -eq 0) "All others that are not on this PC are offered too, once each ($($more.Count))"

        function Get-UdpStoreAppNames { return @('Microsoft.WindowsMaps', 'SpotifyAB.SpotifyMusic') }
        $catalog = @([pscustomobject]@{ Ids = @('Microsoft.WindowsMaps'); Name = 'Maps'; Description = 'Maps'; Recommended = $true; Winget = $false }, [pscustomobject]@{ Ids = @('SpotifyAB.SpotifyMusic'); Name = 'Spotify'; Description = 'Music'; Recommended = $true; Winget = $false })
        $found = @(Get-UdpWin11DebloatFoundApps -Catalog $catalog -Context $context)
        Assert-Udp (-not $found[0].Checked -and $found[0].Description -like 'CANNOT COME BACK*' -and $found[1].Checked -and $found[1].Description -eq 'Music') 'Before the removal, an app that cannot come back is marked and not ticked'
    }

    Test-UdpGroup 'Runs' 'What a step is doing' {
        $context = New-UdpTestContext
        $state = { $context.Sync.StepStates['browser'] }
        Set-UdpStepText 'Nobody is running'
        $context.CurrentStepId = 'browser'
        $context.PreparingEntry = @{ Cancel = $false }
        Set-UdpStepText 'A later step is being prepared'
        $context.Remove('PreparingEntry')
        Assert-Udp ($context.Sync.StepStates.Count -eq 0) 'Only the running step says what it is doing'

        # A question nobody answers: the run looks by itself whether it is done.
        Set-UdpStepText 'Setting up Mozilla Firefox'
        $seen = @{ Text = ''; Waiting = $false; Looks = 0; Request = $null }
        $answer = Request-UdpDecision -Context $context -Kind 'Info' -Title 'Make Firefox your default browser' -Body 'Steps' -Buttons @((New-UdpButton 'continue' 'Continue' -Primary)) -Until {
            $seen.Text = (& $state).Message
            $seen.Waiting = (& $state).Waiting
            $seen.Request = $context.Sync.Request
            $seen.Looks++
            $seen.Looks -eq 2
        }
        Assert-Udp ($answer -eq 'done' -and $seen.Looks -eq 2 -and $seen.Request.Title -like 'Make Firefox*' -and $null -eq $context.Sync.Request) 'A question can answer itself as soon as it is done'
        Assert-Udp ($seen.Text -eq 'Waiting for you: Make Firefox your default browser' -and $seen.Waiting -and (& $state).Message -eq 'Setting up Mozilla Firefox' -and -not (& $state).Waiting) 'Meanwhile the step says that it waits for you'

        function Wait-UdpSeconds { param([double]$Seconds) }
        function Get-UdpWingetPath { return 'winget.exe' }
        function Invoke-UdpProcess { param($FilePath, $ArgumentList, $Label, $Activity) $seen.Text = (& $state).Message; return 0 }
        [void](Install-UdpWingetPackage -Context $context -Id 'Mozilla.Firefox' -Label 'Mozilla Firefox')
        Assert-Udp ($seen.Text -eq 'Installing Mozilla Firefox') 'and while it installs something, what that is'
    }

    Test-UdpGroup 'Runs' 'Steps that fail, and runs that are cut off' {
        $context = New-UdpTestContext
        $seen = @{ Restore = 0; Measured = 0; Task = $false; Calls = @(); Asked = @(); Answers = @(); Do = @{} }
        function New-UdpRestorePoint {
            param($Context)
            $seen.Restore++
            if ($seen.Restore -eq 1) { return New-UdpStepResult -Status Failed -Message 'busy' }
            return New-UdpStepResult -Status Success -Message 'created'
        }
        function Get-UdpSnapshot { param($RamGB, $RamSamples) $seen.Measured++; return [ordered]@{ Processes = 100 + $seen.Measured } }
        # Checked in the group of the apps.
        function Update-UdpAppList { param($Context, $By) }
        function Register-UdpRestartTask { param($Context) $seen.Task = $true }
        function Unregister-UdpRestartTask { param($Context) $seen.Task = $false }
        function Get-UdpStepCatalog { foreach ($n in 1, 2, 3) { [pscustomobject]@{ Id = "step$n"; Order = $n; Name = "Step $n"; Available = 'Test-UdpFakeStep'; Plan = ''; Invoke = 'Invoke-UdpFakeStep' } } }
        function Test-UdpFakeStep { param($Context) return New-UdpAvailability $true }
        function Invoke-UdpFakeStep {
            param($Context, $Options)
            $id = $Context.CurrentStepId
            $seen.Calls += $id
            if ($seen.Do[$id]) { return (& $seen.Do[$id]) }
            return New-UdpStepResult -Status Success -Message 'done'
        }
        function Request-UdpDecision {
            param($Context, $Kind, $Title, $Body, $Buttons, $Choices, $FileFilter)
            $seen.Asked += $Title
            $answer, $seen.Answers = $seen.Answers
            return $answer
        }
        $selection = { @{ step1 = @{ Enabled = $true }; step2 = @{ Enabled = $true }; step3 = @{ Enabled = $true }; Report = $true } }
        $statuses = { (@($context.Sync.Results) | ForEach-Object { $_.Status }) -join ',' }
        $recorded = { (@((Get-UdpState).LastRun.results) | ForEach-Object { $_.status }) -join ',' }

        $seen.Do.step2 = { if (@($seen.Calls -eq 'step2').Count -eq 1) { throw 'a server did not answer' }; New-UdpStepResult -Status Success -Message 'done' }
        $seen.Answers = @('retry', 'retry')
        Invoke-UdpRun -Context $context -Selection (& $selection)
        Assert-Udp ($seen.Restore -eq 2 -and ($seen.Asked -join ',') -eq 'The restore point could not be created,Step 2 failed') 'A restore point or a step that fails can be tried again'
        Assert-Udp (($seen.Calls -join ',') -eq 'step1,step2,step2,step3' -and (& $statuses) -eq 'Success,Success,Success,Success') 'After "Try again" the run goes on as if nothing had happened'
        Assert-Udp ($seen.Task -and (Get-UdpState).LastRun.finished -and (Get-UdpState).LastRun.reportPending) 'After a finished run, UDP comes back once for the report'

        $context.Sync = New-UdpSync
        $seen.Calls = @()
        $seen.Do.step2 = { New-UdpStepResult -Status Failed -Message 'broken' }
        $seen.Answers = @('abort')
        Invoke-UdpRun -Context $context -Selection (& $selection)
        Assert-Udp (($seen.Calls -join ',') -eq 'step1,step2' -and (& $statuses) -eq 'Success,Success,Failed,Skipped' -and (& $recorded) -eq 'Success,Success,Failed,NotRun') '"Stop here" leaves the later steps alone'
        Assert-Udp (-not (Test-UdpRunCutOff -LastRun (Get-UdpState).LastRun)) 'A run you stopped yourself is not offered again'
        Assert-Udp ($seen.Measured -eq 1 -and (Get-UdpState).LastRun.before.Processes -eq 101) 'A second run before the restart keeps the first measurement, so the report shows what both changed'

        $context.Sync = New-UdpSync
        $seen.Do = @{ step1 = { $context.Sync.Aborted = $true; Assert-UdpNotStopped } }
        Invoke-UdpRun -Context $context -Selection (& $selection)
        Assert-Udp ($seen.Task -and (Get-UdpState).LastRun.reportPending) 'Closing it at once does not lose the report of the first run'

        # The same on a PC that has no report to come.
        Clear-UdpTestState
        $context.Sync = New-UdpSync
        Invoke-UdpRun -Context $context -Selection (& $selection)
        Assert-Udp ((& $recorded) -eq 'Success,NotRun,NotRun,NotRun' -and -not $seen.Task) 'A step cut short by closing UDP counts as not done, and nothing is left to start later'

        # Windows restarts while step 2 runs: nothing after that moment is written.
        $context.Sync = New-UdpSync
        $plan = @(Get-UdpStepCatalog)
        Start-UdpRunRecord -Context $context -Selection (& $selection) -Plan $plan -Before @{ Processes = 77 }
        foreach ($pair in @(@('restorepoint', 'Success'), @('step1', 'Success'), @('step2', 'Running'))) { Set-UdpRunRecordStep -Context $context -Id $pair[0] -Status $pair[1] }
        $last = (Get-UdpState).LastRun
        Assert-Udp ((Test-UdpRunCutOff -LastRun $last) -and ((@(Get-UdpRemainingSteps -LastRun $last) | ForEach-Object { $_.id }) -join ',') -eq 'step2,step3') 'After a restart in the middle, UDP knows which steps are left'
        Set-UdpRunRecordStep -Context $context -Id 'step2' -Status 'Opened'
        Assert-Udp (((@(Get-UdpRemainingSteps -LastRun (Get-UdpState).LastRun) | ForEach-Object { $_.id }) -join ',') -eq 'step3') 'A tool that was already open on screen is not opened again'

        $seen.Do = @{}
        $seen.Calls = @()
        $continued = @{ step2 = @{ Enabled = $true }; step3 = @{ Enabled = $true }; Report = $true; Continues = $last }
        Invoke-UdpRun -Context $context -Selection $continued
        $last = (Get-UdpState).LastRun
        Assert-Udp (($seen.Calls -join ',') -eq 'step2,step3' -and $last.before.Processes -eq 77 -and @($last.results | Where-Object { $_.id -eq 'step1' -and $_.status -eq 'Success' }).Count -eq 1) 'The continued run does the rest and keeps the first measurement'
    }

    Test-UdpGroup 'Runs' 'What UDP remembers' {
        $context = New-UdpTestContext
        $path = Get-UdpStatePath
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        Add-UdpSystemPolicyState -Entry @{ Name = 'A'; Key = 'HKLM:\Test\A'; Values = @('v'); CreatedKeys = @('HKLM:\Test\A', 'HKLM:\Test'); Browser = 'chrome' }
        Add-UdpSystemPolicyState -Entry @{ Name = 'B'; Key = 'HKLM:\Test\B'; Values = @('v'); Browser = 'chrome' }
        $entry = (Get-UdpState).SystemPolicies | Where-Object { $_.Name -eq 'A' }
        Assert-Udp (($entry.CreatedKeys -join ',') -eq 'HKLM:\Test\A,HKLM:\Test') 'The registry keys UDP created are remembered for the revert'

        # Another program holds the file for a second, as an antivirus does.
        $shell = [System.Management.Automation.PowerShell]::Create()
        [void]$shell.AddScript({ param($Path) $s = [System.IO.File]::Open($Path, 'Open', 'ReadWrite', 'None'); 'held'; Start-Sleep -Milliseconds 1200; $s.Dispose() }).AddArgument($path)
        $output = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
        [void]$shell.BeginInvoke((New-Object 'System.Management.Automation.PSDataCollection[psobject]'), $output)
        while ($output.Count -eq 0) { Start-Sleep -Milliseconds 20 }
        Assert-Udp (@((Get-UdpState).SystemPolicies).Count -eq 2) 'A state.json that is locked for a moment is waited for, not taken for an empty one'

        # A power failure in the middle of writing it, in an older version of UDP for example.
        [System.IO.File]::WriteAllText($path, '{ "version": 1, "browserPol')
        $state = Get-UdpState
        Assert-Udp (@($state.SystemPolicies).Count -eq 1 -and $state.SystemPolicies[0].Name -eq 'A' -and @(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Filter 'state.json.damaged-*').Count -eq 1) 'A damaged state.json is kept as a copy, and the one before it is used'
        Save-UdpState -State $state
        Save-UdpState -State $state
        Remove-Item -LiteralPath $path
        Assert-Udp (@((Get-UdpState).SystemPolicies).Count -eq 1) 'So it is when UDP was cut off in the middle of saving'
        [System.IO.File]::WriteAllText("$path.bak", '')
        Assert-Udp (@((Get-UdpState).SystemPolicies).Count -eq 0) 'If that is damaged too, UDP starts with an empty one'
        Save-UdpState -State @{ BrowserPolicies = @(); SystemPolicies = @(); Cleanup = @(@{ Id = 'Test.Tool'; Name = 'Tool'; Entry = 'Tool*' }); LastRun = $null }
        $state = Get-UdpState
        Assert-Udp ($state.Cleanup.Count -eq 1 -and $state.Cleanup[0].Entry -eq 'Tool*' -and @(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Filter '*.new').Count -eq 0) 'Tools that still have to go are remembered, and no half-written file is left'
        Remove-Item -LiteralPath $path, "$path.bak" -Force

        $name = "Local\udp-test-$PID"
        $first = Enter-UdpInstance -Name $name
        $shell = [System.Management.Automation.PowerShell]::Create()
        [void]$shell.AddScript({
                param($File, $Name)
                . $File
                $second = Enter-UdpInstance -Name $Name
                Request-UdpInstanceWindow -Name $Name
                $null -eq $second
            }).AddArgument((Join-Path $root 'src\Core\Instance.ps1')).AddArgument($name)
        Assert-Udp ($shell.Invoke()[0] -and $first.Show.WaitOne(0)) 'A second UDP notices the first one and asks it to show its window'
        Exit-UdpInstance -Instance $first
        $again = Enter-UdpInstance -Name $name
        Assert-Udp ([bool]$again) 'Once the first UDP is closed, the next one starts'
        Exit-UdpInstance -Instance $again

        $work = New-UdpWorkFolder -Context $context -Name 'tool'
        $lock = [System.IO.File]::Open((Join-Path $work 'tool.exe'), 'Create', 'ReadWrite', 'None')
        $second = New-UdpWorkFolder -Context $context -Name 'tool'
        $lock.Dispose()
        Assert-Udp ($second -ne $work -and @(Get-ChildItem -LiteralPath $second).Count -eq 0) 'A tool that is still running does not get its files mixed with a new copy'
    }

    # ------------------------------------------------------------------ putting apps back
    Test-UdpGroup 'Apps' 'What was uninstalled' {
        $context = New-UdpTestContext
        $program = { param($Id, $Name, $Version = '1.0', $Site = $null) [pscustomobject]@{ id = $Id; name = $Name; version = $Version; publisher = 'Maker'; site = $Site; winget = $null } }
        $store = { param($Package, $Name) [pscustomobject]@{ id = "Store\${Package}_8wekyb3d8bbwe"; name = $Name; version = '1.0'; publisher = 'Microsoft'; package = $Package } }
        $pc = @{
            Programs = @((& $program 'HKLM64\Player' 'Media Player Classic'), (& $program 'HKLM64\{111}' 'Tool 1.2.3 (x64)' '1.2.3'), (& $program 'HKLM64\{39}' 'Python 3.9.1 (64-bit)' '3.9.1'), (& $program 'HKLM64\{312}' 'Python 3.12.1 (64-bit)' '3.12.1'))
            Store    = @((& $store 'Test.Notes' 'Notes'), (& $store 'Test.Clock' 'Clock'))
        }
        function Get-UdpInstalledPrograms { if ($pc.Programs) { $pc.Programs } else { throw 'not now' } }
        function Get-UdpInstalledStoreApps { if ($null -eq $pc.Store) { throw 'the service is stopped' } $pc.Store }
        $names = { param($Apps) (@($Apps | Where-Object { $_ }) | ForEach-Object { $_.name } | Sort-Object) -join ',' }
        $noted = { & $names (Read-UdpAppList).Removed }

        Assert-Udp (@(Update-UdpAppList -Context $context).Count -eq 0 -and (Read-UdpAppList).Installed.Count -eq 6) 'The first look only notes what is installed'
        $all = $pc.Clone()

        $pc.Programs = @($pc.Programs | Where-Object { $_.id -ne 'HKLM64\Player' })
        $pc.Store = @($pc.Store[1])
        $gone = @(Update-UdpAppList -Context $context -By 'Bulk Crap Uninstaller')
        $entry = @((Read-UdpAppList).Removed | Where-Object { $_.name -eq 'Notes' })[0]
        Assert-Udp ((& $names $gone) -eq 'Media Player Classic,Notes' -and $entry.by -eq 'Bulk Crap Uninstaller' -and $entry.package -eq 'Test.Notes' -and ((Get-Date) - [datetime]$entry.removed).TotalMinutes -lt 5) 'An uninstalled program and an uninstalled Store app are noted, with who did it and when'

        # Tool is updated (its entry has another key and name), Python 3.9 goes while 3.12 is updated.
        $pc.Programs = @((& $program 'HKLM64\{222}' 'Tool 1.3.0 (x64)' '1.3.0'), (& $program 'HKLM64\{313}' 'Python 3.12.2 (64-bit)' '3.12.2'))
        $gone = @(Update-UdpAppList -Context $context -By 'Test')
        Assert-Udp ((& $names $gone) -eq 'Python 3.9.1 (64-bit)') 'An update is not an uninstall, and of two versions side by side only the uninstalled one is noted'

        $before = & $noted
        $pc.Store = $null
        Assert-Udp (@(Update-UdpAppList -Context $context).Count -eq 0 -and (& $noted) -eq $before -and @((Read-UdpAppList).Installed | Where-Object { Test-UdpStoreApp $_ }).Count -eq 1) 'When Windows cannot list the Store apps, they do not count as uninstalled'
        $pc.Store = @()
        Assert-Udp ((& $names @(Update-UdpAppList -Context $context)) -eq 'Clock') 'but when the last one is gone, that is noted'

        $pc.Store = $all.Store
        $pc.Programs += (& $program 'HKCU\Player2' 'Media Player Classic 2.0' '2.0')
        [void](Update-UdpAppList -Context $context)
        Assert-Udp ((& $noted) -eq 'Python 3.9.1 (64-bit)') 'An app that is back, also as a newer version, leaves the list'

        # What winget says, in English and in French.
        $english = "(1/2) Player [Test.Player]`r`nVersion: 2.0`r`nLocal Identifier: ARP\User\X64\Player2`r`nProduct Code: player2`r`n(2/2) Tool (x64) [Test.Tool+]`r`nLocal Identifier: ARP\Machine\X64\{222}`r`nOrigin Source: winget"
        $french = "(1/1) Notes [Test.Notes]`r`nIdentifiant local : MSIX\Test.Notes_1.0_x64__8wekyb3d8bbwe`r`n(2/2) Python [Python.Python.3.9]`r`nVersion : 3.9.1`r`nIdentifiant local : ARP\Machine\X64\{39}"
        $ids = ConvertFrom-UdpWingetDetails -Text $english
        Assert-Udp ($ids.Count -eq 2 -and $ids['User\Player2'] -eq 'Test.Player' -and $ids['Machine\{222}'] -eq 'Test.Tool+' -and (ConvertFrom-UdpWingetDetails -Text $french)['Machine\{39}'] -eq 'Python.Python.3.9') 'winget''s list is understood in every language of Windows'
        Set-UdpAppWingetIds -Context $context -Ids $ids
        $list = Read-UdpAppList
        $winget = { param($Id) @(@($list.Installed) + @($list.Removed) | Where-Object { $_.id -eq $Id })[0].winget }
        Assert-Udp ((& $winget 'HKCU\Player2') -eq 'Test.Player' -and (& $winget 'HKLM64\{313}') -eq '' -and $null -eq (& $winget 'HKLM64\{39}')) 'Each program gets its winget ID, or a note that winget does not have it'
        $pc.Programs = @($pc.Programs | Where-Object { $_.id -ne 'HKCU\Player2' })
        $gone = @(Update-UdpAppList -Context $context)
        Assert-Udp ($gone.Count -eq 1 -and $gone[0].winget -eq 'Test.Player' -and $gone[0].by -eq '') 'and keeps it when it is uninstalled, also when that happens outside UDP'

        # A tool that UDP installs with winget for one run only.
        [void]$context.OwnTools.Add('BCUninstaller*')
        $pc.Programs += (& $program 'HKLM64\{BCU}' 'BCUninstaller 6.3')
        [void](Update-UdpAppList -Context $context)
        $pc.Programs = @($pc.Programs | Where-Object { $_.id -ne 'HKLM64\{BCU}' })
        Assert-Udp (@(Update-UdpAppList -Context $context).Count -eq 0) 'A tool that UDP installed for the run is not noted when UDP removes it'

        $path = Get-UdpAppListPath
        $before = & $noted
        [System.IO.File]::WriteAllText($path, '{ "version": 1, "updated": "2026-12-25T10:00:00", "remov')
        Assert-Udp (@(Update-UdpAppList -Context $context).Count -eq 0 -and @(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Filter "$(Split-Path -Leaf $path).damaged-*").Count -eq 1 -and (& $noted) -eq $before -and (Read-UdpAppList).Installed.Count -eq 4) 'A damaged list is kept as a copy, and nothing on it is lost'

        # Two programs with the same name by different makers.
        $mine = & $program 'HKLM64\Player' 'Player' '1.0'
        $theirs = & $program 'HKLM64\{9}' 'Player' '2.0'
        $theirs.publisher = 'Somebody else'
        Assert-Udp ($null -eq (Find-UdpReplacedApp -Gone @($mine) -New $theirs) -and (Find-UdpReplacedApp -Gone @($mine) -New (& $program 'HKLM64\{9}' 'Player' '2.0')).id -eq 'HKLM64\Player') 'A program of another maker is no update'
    }

    Test-UdpGroup 'Apps' 'A run that uninstalls something' {
        $context = New-UdpTestContext
        Remove-Item -LiteralPath (Get-UdpAppListPath) -Force -ErrorAction SilentlyContinue
        $pc = @{ Names = @('Kept', 'From the first look', 'Win app', 'Late app', 'Program', 'After the cleanup') }
        function Get-UdpInstalledPrograms { foreach ($name in $pc.Names) { [pscustomobject]@{ id = "HKLM64\$name"; name = $name; version = '1'; publisher = ''; site = $null; winget = $null } } }
        function Get-UdpInstalledStoreApps { [pscustomobject]@{ id = 'Store\Test.Store_x'; name = 'Store'; version = '1'; publisher = ''; package = 'Test.Store' } }
        function New-UdpRestorePoint { param($Context) return New-UdpStepResult -Status Success -Message 'created' }
        function Get-UdpSnapshot { param($RamGB, $RamSamples) return [ordered]@{ Processes = 1 } }
        function Register-UdpRestartTask { param($Context) }
        function Unregister-UdpRestartTask { param($Context) }
        function Get-UdpStepCatalog {
            foreach ($step in @(@('win11debloat', 10, 'Win11Debloat', $true), @('shutup10', 20, 'O&O ShutUp10++', $false), @('bcu', 30, 'Bulk Crap Uninstaller', $true))) {
                [pscustomobject]@{ Id = $step[0]; Order = $step[1]; Name = $step[2]; Uninstalls = $step[3]; Available = 'Test-UdpFakeStep'; Plan = ''; Invoke = 'Invoke-UdpFakeStep' }
            }
        }
        function Test-UdpFakeStep { param($Context) return New-UdpAvailability $true }
        function Start-UdpPreparation { param($Context, $Selection, $Plan) }
        $remove = { param($Name) $pc.Names = @($pc.Names | Where-Object { $_ -ne $Name }) }
        function Invoke-UdpFakeStep {
            param($Context, $Options)
            if ($Context.CurrentStepId -eq 'win11debloat') { & $remove 'Win app' }
            # Its uninstaller needed a moment longer.
            if ($Context.CurrentStepId -eq 'shutup10') { & $remove 'Late app' }
            if ($Context.CurrentStepId -eq 'bcu') { & $remove 'Program' }
            return New-UdpStepResult -Status Success -Message 'done'
        }
        function Invoke-UdpCleanup { param($Context) & $remove 'After the cleanup' }

        [void](Update-UdpAppList -Context $context)
        & $remove 'From the first look'
        $selection = @{ win11debloat = @{ Enabled = $true }; shutup10 = @{ Enabled = $true }; bcu = @{ Enabled = $true }; Report = $true }
        Invoke-UdpRun -Context $context -Selection $selection
        $by = (@((Read-UdpAppList).Removed) | ForEach-Object { "$($_.name)=$($_.by)" }) -join ', '
        Assert-Udp ($by -eq 'From the first look=, Win app=Win11Debloat, Late app=Win11Debloat, Program=Bulk Crap Uninstaller, After the cleanup=Bulk Crap Uninstaller') "Every uninstalled app is noted under the step that did it ($by)"
        Assert-Udp ($context.Sync.Uninstalled -eq 4) 'The last page counts what the run uninstalled, and nothing from before it'

        $pc.Names = @('Kept')
        $context.Sync = New-UdpSync
        $context.DryRun = $true
        $before = (Read-UdpAppList).Updated
        Invoke-UdpRun -Context $context -Selection $selection
        Assert-Udp ((Read-UdpAppList).Updated -eq $before -and $context.Sync.Uninstalled -eq 0) 'A dry run notes nothing'

        $context.Sync = New-UdpSync
        $context.DryRun = $false
        function Read-UdpAppList { throw 'the disk is full' }
        Invoke-UdpRun -Context $context -Selection $selection
        Assert-Udp ((@($context.Sync.Results) | Where-Object { $_.Status -ne 'Success' }).Count -eq 0) 'When the list cannot be saved, the run goes on all the same'
    }

    Test-UdpGroup 'Apps' 'Where uninstalled apps come from' {
        $context = New-UdpTestContext
        $app = {
            param($Id, $Name, $Extra = @{})
            $entry = [ordered]@{ id = $Id; name = $Name; version = '1'; publisher = 'Maker'; removed = '2026-12-21T20:15:00'; by = 'Win11Debloat' }
            if ($Id -like 'Store\*') { $entry.package = $Id.Substring(6) -replace '_[^_]+$', '' } else { $entry.site = $null; $entry.winget = '' }
            foreach ($key in $Extra.Keys) { $entry[$key] = $Extra[$key] }
            [pscustomobject]$entry
        }
        $storeApp = & $app 'Store\Microsoft.WindowsStore_8wekyb3d8bbwe' 'Microsoft Store'
        $installed = @((& $app 'HKLM64\Edge' 'Microsoft Edge'), $storeApp, (& $app 'HKLM64\ProjectProRetail - de-de' 'Microsoft Project - de-de'))
        $removed = @(
            (& $app 'Store\Microsoft.Office.OneNote_8wekyb3d8bbwe' 'OneNote for Windows 10'),
            (& $app 'HKLM64\O365HomePremRetail - en-us' 'Microsoft 365 - en-us'), (& $app 'HKLM64\O365HomePremRetail - fr-fr' 'Microsoft 365 - fr-fr'),
            (& $app 'HKLM64\ProjectProRetail - fr-fr' 'Microsoft Project - fr-fr'), (& $app 'HKLM64\ProPlus2021Volume - en-us' 'Microsoft Office LTSC 2021 - en-us'),
            (& $app 'Store\Vendor.App_abc123' 'Vendor App'), (& $app 'HKLM64\Player' 'Player' @{ winget = 'Test.Player' }), (& $app 'HKLM64\Asked' 'Never asked' @{ winget = $null }),
            (& $app 'HKLM64\Site' 'With a website' @{ site = 'https://example.com/app' }), (& $app 'HKLM64\Bad' 'With a bad address' @{ site = 'file:///C:/Windows/System32/calc.exe' }),
            (& $app 'HKLM64\Steam App 244210' 'Some game' @{ site = 'http://help.example.com' }), (& $app 'HKLM32\Twice' 'player'),
            (& $app 'Store\Microsoft.Windows.DevHome_8wekyb3d8bbwe' 'Vendor App' @{ version = '0.0.0.0' }), (& $app 'Store\Twin.One_abc123' 'Twin'), (& $app 'Store\Twin.Two_abc123' 'Twin'),
            (& $app 'Store\Microsoft.WidgetsPlatformRuntime_8wekyb3d8bbwe' 'Widgets Platform Runtime'), (& $app 'Store\MicrosoftWindows.Client.WebExperience_cw5n1h2txyewy' 'Windows Web Experience Pack'),
            (& $app 'Store\Microsoft.MicrosoftSolitaireCollection_8wekyb3d8bbwe' 'Solitaire & Casual Games')
        )
        Save-UdpAppList -List @{ Installed = $installed; Removed = $removed }
        # Whether Office or WebView2 is on the PC that runs this must not matter.
        function Test-Path { param($LiteralPath) if ($LiteralPath -match 'WINWORD|ONENOTE|EdgeWebView') { return $false } Microsoft.PowerShell.Management\Test-Path -LiteralPath $LiteralPath }
        $items = @(Get-UdpPutBackItems -Context $context)
        $item = { param($Name) @($items | Where-Object { $_.Name -eq $Name })[0] }
        $way = { param($Name) $i = & $item $Name; "$($i.Way.Method):$($i.Way.Id)" }

        Assert-Udp ((& $way 'OneNote for Windows 10') -eq 'store:XPFFZHVGQWWLHB' -and (& $item 'OneNote for Windows 10').Text -like "*You get today's OneNote*" -and (& $item 'OneNote for Windows 10').Label -eq 'OneNote') 'The old OneNote, which can only show notes, comes back as today''s OneNote'
        $office = & $item 'Microsoft 365'
        Assert-Udp ((& $way 'Microsoft 365') -eq 'office:O365HomePremRetail' -and ($office.Way.Languages -join ',') -eq 'en-us,fr-fr' -and $office.Ids.Count -eq 2) 'Microsoft 365 is one line, whatever its number of languages'
        Assert-Udp ((& $way 'Microsoft Project (fr-fr)') -eq 'office:ProjectProRetail') 'An Office program that lost only one language says which one'
        Assert-Udp ((& $item 'Microsoft Office LTSC 2021').Way.Method -eq 'page') 'A volume edition of Office is left to the company that owns its license'
        Assert-Udp ((& $way 'Vendor App') -eq 'store:' -and (& $item 'Vendor App').Way.Family -eq 'Vendor.App_abc123' -and (& $way 'Never asked') -eq 'winget:') 'What is not known yet is looked up when the app is put back'
        Assert-Udp ((& $way 'Player') -eq 'winget:Test.Player' -and (& $item 'Player').Ids.Count -eq 2) 'Two entries with the same name are one line'
        $twins = @($items | Where-Object { $_.Name -eq 'Twin' })
        Assert-Udp ((@($twins | ForEach-Object { $_.Way.Family } | Sort-Object) -join ',') -eq 'Twin.One_abc123,Twin.Two_abc123' -and @($items | Where-Object { $_.Name -eq 'Vendor App' }).Count -eq 1) 'Two Store apps with the same name stay two, and the empty package Windows keeps for a discontinued app is none'
        $widgets = & $item 'Widgets'
        Assert-Udp ($widgets.Ids.Count -eq 2 -and $widgets.Way.Id -eq '9MSSGKG348SP' -and ($widgets.Way.Also -join ',') -eq '9N3RK8ZV2ZR8,9PC1H9VN18CM' -and -not (& $item 'Widgets Platform Runtime')) 'The widgets are one line, and all their parts come back'
        Assert-Udp ((& $item 'Solitaire & Casual Games').Way.Method -eq 'page' -and (& $item 'Solitaire & Casual Games').Way.Page -eq 'ms-windows-store://pdp/?ProductId=9WZDNCRFHWD2') 'An app that winget may not install comes from its page in the Store'
        Assert-Udp ((& $item 'With a website').Way.Page -eq 'https://example.com/app' -and (& $item 'With a website').Way.Method -eq 'page' -and (& $item 'With a bad address').Way.Page -eq '' -and (& $item 'Some game').Way.Page -eq 'steam://install/244210') 'For the others UDP only opens a website or Steam, never a file'
        $shown = @($items | Where-Object { $_.Known } | ForEach-Object { $_.Name })
        Assert-Udp ($shown -contains 'Calculator' -and $shown -contains 'Microsoft Edge WebView2 Runtime' -and $shown -notcontains 'Microsoft 365' -and $shown -notcontains 'OneNote' -and $shown -notcontains 'Microsoft Edge' -and $shown -notcontains 'Microsoft Store' -and $shown -notcontains 'Windows App') 'Common apps are offered too, but not the ones that are installed or on the list already'

        Save-UdpAppList -List @{ Installed = $installed + (& $app 'Store\MicrosoftWindows.Client.WebExperience_cw5n1h2txyewy' 'Windows Web Experience Pack'); Removed = @($removed | Where-Object { $_.name -eq 'Widgets Platform Runtime' }) }
        $part = @(Get-UdpPutBackItems -Context $context | Where-Object { -not $_.Known })
        Assert-Udp ($part.Count -eq 1 -and $part[0].Text -like '*A part of the widgets*' -and $part[0].Way.Family -eq 'Microsoft.WidgetsPlatformRuntime_8wekyb3d8bbwe') 'A single part of the widgets says what it is'

        Save-UdpAppList -List @{ Installed = $installed + (& $app 'HKLM64\OneNoteFreeRetail - en-us' 'Microsoft OneNote - en-us'); Removed = $removed }
        Assert-Udp (@(Get-UdpPutBackItems -Context $context | Where-Object { $_.Name -like '*OneNote*' -and $_.Name -notlike '*365*' }).Count -eq 0) 'Once today''s OneNote is installed, the old one is no longer on the list'

        $context.System.Winget = $false
        $items = @(Get-UdpPutBackItems -Context $context)
        Assert-Udp ((& $item 'Vendor App').Way.Method -eq 'page' -and (& $item 'Vendor App').Way.Page -eq 'ms-windows-store://search/?query=Vendor%20App' -and (& $item 'Calculator').Way.Page -eq 'ms-windows-store://pdp/?ProductId=9WZDNCRFHVN5' -and (& $way 'Microsoft 365') -eq 'office:O365HomePremRetail') 'Without winget, UDP opens the pages in the Store instead'
        Save-UdpAppList -List @{ Installed = @(); Removed = @($storeApp) }
        Assert-Udp ((Get-UdpPutBackItems -Context $context | Where-Object { $_.Name -eq 'Microsoft Store' }).Way.Method -eq 'store') 'but the Store itself still comes back, because Windows can install it'

        $xml = [xml](New-UdpOfficeConfiguration -Product 'O365HomePremRetail' -Languages 'en-us', 'fr-fr' -ExcludeApps 'Groove', 'Teams')
        $product = $xml.Configuration.Add.Product
        $plain = [xml](New-UdpOfficeConfiguration -Product 'OneNoteFreeRetail' -ExcludeApps 'Groove')
        Assert-Udp ($product.ID -eq 'O365HomePremRetail' -and (@($product.Language.ID) -join ',') -eq 'en-us,fr-fr' -and (@($product.ExcludeApp.ID) -join ',') -eq 'Groove,Teams' -and $xml.Configuration.Display.Level -eq 'None' -and $plain.Configuration.Add.Product.Language.ID -eq 'MatchOS' -and -not $plain.Configuration.Add.Product.ExcludeApp) 'Microsoft''s Office setup is told which program and which languages'
    }

    Test-UdpGroup 'Apps' 'Putting apps back when something goes wrong' {
        $context = New-UdpTestContext
        $seen = @{ Runs = @(); Codes = @{}; Programs = @(); Apps = @('Microsoft.WindowsStore_8wekyb3d8bbwe', 'Vendor.App_abc123'); Do = $null; Catalog = @{ 'Vendor.App_abc123' = '9VENDORAPP12' }; Text = $null }
        function Get-UdpWingetPath { return 'winget.exe' }
        function Invoke-UdpProcess {
            param($FilePath, $ArgumentList, $WorkingDirectory, $Label, $Activity, $Lines, $QuietSeconds)
            $seen.Runs += "$(Split-Path -Leaf $FilePath) $($ArgumentList -join ' ')"
            if ($seen.Do) { & $seen.Do }
            $id = [string]$ArgumentList[2]
            if ($seen.Codes.ContainsKey($id)) { return $seen.Codes[$id] }
            # What winget installs is on Windows' list afterwards, sometimes under another name.
            if ($id -like 'Test.*' -and $id -notlike 'Test.Silent*') { $seen.Programs = @($seen.Programs | Where-Object { $_.id -ne "HKLM64\new $id" }) + [pscustomobject]@{ id = "HKLM64\new $id"; name = ($id -replace '^Test\.'); version = '1'; publisher = ''; site = $null; winget = $null } }
            return 0
        }
        function Wait-UdpSeconds { param($Seconds) }
        function Invoke-RestMethod {
            param($Uri, [switch]$UseBasicParsing, $TimeoutSec, $UserAgent, $ErrorAction)
            $family = [regex]::Match($Uri, 'value=([^&]+)').Groups[1].Value
            if ($family -eq 'Offline.App_x') { throw 'no connection' }
            return [pscustomobject]@{ Products = @(if ($seen.Catalog[$family]) { [pscustomobject]@{ ProductId = $seen.Catalog[$family] } }) }
        }
        function Get-UdpProcessText { param($FilePath, $ArgumentList, $TimeoutSeconds) $seen.Runs += "ask $($ArgumentList -join ' ')"; return $seen.Text }
        function Get-UdpInstalledPrograms { $seen.Programs }
        function Get-UdpInstalledStoreApps { foreach ($family in $seen.Apps) { [pscustomobject]@{ id = "Store\$family"; name = $family; version = '1'; publisher = ''; package = ($family -replace '_[^_]+$', '') } } }
        $item = {
            param($Name, $Method, $Id = '', $Extra = @{})
            $way = @{ Method = $Method; Id = $Id; Languages = @(); Family = ''; Publisher = ''; Page = ''; PageLabel = '' }
            foreach ($key in $Extra.Keys) { $way[$key] = $Extra[$key] }
            [pscustomobject]@{ Key = "Key $Name"; Ids = @("HKLM64\$Name"); Name = $Name; Label = $Name; Text = ''; After = ''; Way = $way; Known = $false; Entry = $null; App = [pscustomobject]@{ id = "HKLM64\$Name"; name = $Name } }
        }
        $list = { param([string[]]$Names) Save-UdpAppList -List @{ Installed = @(); Removed = @($Names | ForEach-Object { [pscustomobject]@{ id = "HKLM64\$_"; name = $_; removed = '2026-12-21T20:15:00'; by = ''; winget = '' } }) } }
        $left = { (@((Read-UdpAppList).Removed) | ForEach-Object { $_.name }) -join ',' }

        & $list 'One', 'Two', 'Three'
        $seen.Codes['Test.Two'] = -1978334974
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'One' 'winget' 'Test.One'), (& $item 'Two' 'winget' 'Test.Two'), (& $item 'Three' 'store' '' @{ Family = 'Vendor.App_abc123' })))
        Assert-Udp ((($results | ForEach-Object { $_.Status }) -join ',') -eq 'Success,Failed,Success' -and (& $left) -eq 'Two') 'One app that fails does not stop the others, and only that one stays on the list'
        Assert-Udp ($results[1].Message -eq 'Windows is installing something else. Try again in a few minutes.' -and $context.Sync.StepStates['Key Two'].Status -eq 'Failed') "The reason is said in plain words ($($results[1].Message))"
        Assert-Udp (@($seen.Runs | Where-Object { $_ -like 'winget.exe install --id 9VENDORAPP12 --exact --source msstore *' }).Count -eq 1 -and @($seen.Runs | Where-Object { $_ -like 'winget.exe install --id Test.One --exact --source winget *' }).Count -eq 1) 'Store apps come from the Store, under the ID its catalogue gives for them'

        # Nothing on Windows' list that fits: UDP does not know, and says so.
        & $list 'Silent', 'Renamed'
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'Silent' 'winget' 'Test.Silent'), (& $item 'Renamed' 'winget' 'Test.NewName')))
        Assert-Udp ($results[0].Status -eq 'Partial' -and $results[0].Message -like '*UDP could not check it*' -and $results[1].Status -eq 'Success' -and (& $left) -eq 'Silent') 'An app that UDP cannot find again is not called back, one with a new name is'

        # winget's word is not enough: UDP looks whether the app is there.
        $seen.Apps = @('Microsoft.WindowsStore_8wekyb3d8bbwe')
        & $list 'Ghost'
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'Ghost' 'store' '9GHOST' @{ Family = 'Vendor.App_abc123' })))
        Assert-Udp ($results[0].Status -eq 'Partial' -and $results[0].Message -like '*Windows does not list it*' -and (& $left) -eq 'Ghost') 'An app that winget reports as installed, but that is not there, stays on the list'
        $seen.Codes['9LOCKED'] = -1978335212
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'Locked' 'store' '9LOCKED')))
        Assert-Udp ($results[0].Status -eq 'Failed' -and $results[0].Message -like '*page in the Microsoft Store*') 'An app that only the Store itself may install is not called gone'

        $widgets = & $item 'Widgets' 'store' '9MAIN' @{ Also = @('9PARTONE', '9PARTTWO') }
        $widgets.Entry = [pscustomobject]@{ packages = @('Test.Widgets'); offBy = @([pscustomobject]@{ key = 'HKLM:\SOFTWARE\Policies\Test'; name = 'AllowWidgets'; value = 0 }) }
        $seen.Apps = @('Microsoft.WindowsStore_8wekyb3d8bbwe', 'Test.Widgets_x')
        $seen.Runs = @()
        $results = @(Invoke-UdpPutBack -Context $context -Items @($widgets))
        Assert-Udp ($results[0].Status -eq 'Success' -and @($seen.Runs | Where-Object { $_ -match '9MAIN|9PARTONE|9PARTTWO' }).Count -eq 3) 'All parts of an app are installed'
        function Get-ItemProperty { param($Path, $Name, $LiteralPath, $ErrorAction) if ($Path -eq 'HKLM:\SOFTWARE\Policies\Test') { return [pscustomobject]@{ AllowWidgets = 0 } } Microsoft.PowerShell.Management\Get-ItemProperty @PSBoundParameters }
        $results = @(Invoke-UdpPutBack -Context $context -Items @($widgets))
        Assert-Udp ($results[0].Status -eq 'Partial' -and $results[0].Message -like 'It is back, but a Windows setting keeps it switched off.*') 'An app that is back but switched off by a setting is not called fine'
        Remove-Item -Path function:Get-ItemProperty

        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'Gone' 'store' '' @{ Family = 'Old.App_x' }), (& $item 'Offline' 'store' '' @{ Family = 'Offline.App_x' })))
        Assert-Udp ($results[0].Message -eq 'The Microsoft Store does not offer it any more.' -and $results[1].Status -eq 'Failed' -and $results[1].Message -like '*could not be asked*no connection*') 'An app the Store no longer has, and a Store that does not answer, are two different messages'

        # Looked up in winget by its name: the maker has to fit.
        $seen.Text = "Gefunden Notes++ [Test.Notes]`r`nVersion: 8.0`r`nHerausgeber: Notes++ Team"
        Assert-Udp ((Find-UdpWingetId -Name 'Notes++ (64-bit x64) 8.7.1' -Publisher 'Notes++ team') -eq 'Test.Notes' -and $seen.Runs[-1] -like 'ask show --name Notes++ --exact *') 'A program without an ID is found in winget by its name'
        Assert-Udp ($null -eq (Find-UdpWingetId -Name 'Notes++' -Publisher 'Somebody else') -and $null -eq (Find-UdpWingetId -Name 'Notes++' -Publisher '')) 'but never one from another maker'

        # Microsoft's Office setup.
        function Get-UdpCheckedFile { param($Uri, $OutFile, $Label, $Sha256, $Signer) $seen.Signer = $Signer; [System.IO.File]::WriteAllText($OutFile, 'setup'); return $OutFile }
        & $list 'Microsoft 365'
        $office = & $item 'Microsoft 365' 'office' 'O365HomePremRetail' @{ Languages = @('en-us') }
        $results = @(Invoke-UdpPutBack -Context $context -Items @($office))
        Assert-Udp ($seen.Signer -eq 'Microsoft Corporation' -and $results[0].Status -eq 'Failed' -and $results[0].Message -like '*without installing it (code 0)*' -and (& $left) -eq 'Microsoft 365') 'An Office setup that ends without installing anything is not taken for a success'
        $seen.Do = { $seen.Programs = @($seen.Programs) + @([pscustomobject]@{ id = 'HKLM64\O365HomePremRetail - en-us'; name = 'Microsoft 365 - en-us'; version = '16'; publisher = 'Microsoft Corporation'; site = $null; winget = $null }) }
        $results = @(Invoke-UdpPutBack -Context $context -Items @($office))
        Assert-Udp ($results[0].Status -eq 'Success' -and (& $left) -eq '' -and $seen.Runs[-1] -like 'setup.exe /configure *configuration.xml') 'One that worked is'
        function Get-UdpCheckedFile { throw (New-Object System.Security.SecurityException('failed its safety check twice')) }
        $seen.Runs = @()
        $results = @(Invoke-UdpPutBack -Context $context -Items @($office))
        Assert-Udp ($results[0].Status -eq 'Failed' -and $seen.Runs.Count -eq 0) 'A setup that Microsoft did not sign is never started'

        # The Store is missing too: winget cannot help, Windows itself does.
        $seen.Store = $false
        function Get-UdpInstalledStoreApps { if ($seen.Store) { [pscustomobject]@{ id = 'Store\Microsoft.WindowsStore_8wekyb3d8bbwe'; name = 'Store'; version = '1'; publisher = ''; package = 'Microsoft.WindowsStore' } } }
        $seen.Codes['9WZDNCRFJBMP'] = -1978335202
        $seen.Do = { if ($seen.Runs[-1] -eq 'WSReset.exe -i') { $seen.Store = $true } }
        $seen.Runs = @()
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'Microsoft Store' 'store' '9WZDNCRFJBMP')))
        Assert-Udp ($results[0].Status -eq 'Success' -and $seen.Runs[-1] -eq 'WSReset.exe -i') 'When winget cannot install the Store, Windows is asked to do it'

        & $list 'One', 'Two'
        $seen.Codes = @{}
        $seen.Do = { $context.Sync.Aborted = $true }
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'One' 'winget' 'Test.One'), (& $item 'Two' 'winget' 'Test.Two')))
        Assert-Udp ((($results | ForEach-Object { $_.Status }) -join ',') -eq 'Success,Skipped' -and (& $left) -eq 'Two') 'Closing UDP lets the current app finish and starts no other one'

        $context.Sync = New-UdpSync
        $context.DryRun = $true
        $seen.Do = $null
        $seen.Runs = @()
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'Two' 'winget' 'Test.Two'), $office))
        Assert-Udp ($seen.Runs.Count -eq 0 -and (& $left) -eq 'Two' -and $results[1].Message -like 'Dry run:*') 'A dry run installs nothing and changes nothing on the list'
        Assert-Udp ((Get-UdpTestError { Open-UdpPage -Address 'C:\Windows\System32\calc.exe' }).Message -like 'Not an address*' -and (Get-UdpTestError { Open-UdpPage -Address 'https://example.com" /select' }).Message -like 'Not an address*') 'Only web, Store and Steam addresses are opened'
    }

    # ------------------------------------------------------------------ tools
    Test-UdpGroup 'Tools' 'Tools that do not open, or do not end' {
        $context = New-UdpTestContext
        $wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $quit = Join-Path $context.WorkDir 'quit.vbs'
        [System.IO.File]::WriteAllText($quit, 'WScript.Quit 3')
        $stay = Join-Path $context.WorkDir 'stay.vbs'
        [System.IO.File]::WriteAllText($stay, 'WScript.Sleep 60000')

        $run = Invoke-UdpInteractiveProcess -FilePath $wscript -ArgumentList '//B', $quit -Label 'Test tool'
        $result = New-UdpToolResult -Run $run -Name 'Test tool'
        Assert-Udp ($run.ExitCode -eq 3 -and $result.Status -eq 'Failed' -and $result.Message -like '*without showing a window*') "A tool that ends at once without a window is a failure ($($result.Message))"

        Start-UdpTestClick -Context $context
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Get-UdpTestError { Invoke-UdpInteractiveProcess -FilePath $wscript -ArgumentList '//B', $stay -Label 'Test tool' -OpenSeconds 1 }
        Assert-Udp ($result.Message -eq 'Test tool did not open a window and was closed.' -and $watch.Elapsed.TotalSeconds -lt 50) '"Stop waiting" closes a tool that never opens a window'

        $context.Sync.ActivityClicked = $null
        Start-UdpTestClick -Context $context
        $watch.Restart()
        $lines = New-Object System.Collections.ArrayList
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        [void](Invoke-UdpProcess -FilePath $powershell -ArgumentList '-NoProfile', '-Command', "'first line'; Start-Sleep -Seconds 60" -Label 'Test tool' -QuietSeconds 3 -Lines $lines)
        Assert-Udp ($watch.Elapsed.TotalSeconds -lt 50 -and $null -eq $context.Sync.Activity) 'A hidden tool that shows no sign of life can be stopped'

        $lines.Clear()
        $code = Invoke-UdpProcess -FilePath $powershell -ArgumentList '-NoProfile', '-Command', "'one'; 'two'; exit 4" -Label 'Test tool' -Lines $lines
        Assert-Udp ($code -eq 4 -and ($lines -join ',') -eq 'one,two') 'The exit code and the lines of a hidden tool arrive complete'
        $context.Sync.Guide = [pscustomobject]@{ Id = 'g'; Title = 'Test tool'; Body = '' }
        $result = Get-UdpTestError { Invoke-UdpInteractiveProcess -FilePath (Join-Path $context.WorkDir 'missing.exe') -Label 'Test tool' }
        Assert-Udp ($result.Message -ne '') 'A tool whose file is gone fails with a message'
        [void](Invoke-UdpInteractiveProcess -FilePath $wscript -ArgumentList '//B', $quit -Label 'Test tool')
        Assert-Udp ($null -eq $context.Sync.Guide) 'The instructions of a tool go when it is closed'
    }

    Test-UdpGroup 'Tools' 'Choosing the default browser' {
        $context = New-UdpTestContext
        $firefox = Get-UdpBrowserConfig -Context $context -BrowserId 'firefox'
        $seen = @{ Machine = $true; Current = ''; Opened = @(); Asked = $null; Then = '' }
        function Get-UdpBrowserAssociations { param($Browser) return [pscustomobject]@{ ApplicationName = 'Firefox'; Associations = @([pscustomobject]@{ Identifier = 'https'; ProgId = 'FirefoxURL-1A2B' }) } }
        function Get-ItemProperty {
            param($Path, $Name, $LiteralPath, $ErrorAction)
            if ($Path -like '*\RegisteredApplications') {
                if (($Path -like 'HKLM:*') -ne $seen.Machine) { return $null }
                return [pscustomobject]@{ 'Paint' = 'SOFTWARE\Paint\Capabilities'; 'Firefox-1A 2B' = 'Software\Clients\StartMenuInternet\Firefox-1A 2B\Capabilities'; PSPath = $Path }
            }
            if ($Path -like '*\https\UserChoice' -and $seen.Current) { return [pscustomobject]@{ ProgId = $seen.Current } }
        }
        $page = Get-UdpDefaultAppsPage -Context $context -Browser $firefox
        Assert-Udp ($page.Name -eq 'Firefox' -and $page.Uri -eq 'ms-settings:defaultapps?registeredAppMachine=Firefox-1A%202B') 'Settings opens on the browser''s own page, under the name it has there'
        $seen.Machine = $false
        Assert-Udp ((Get-UdpDefaultAppsPage -Context $context -Browser $firefox).Uri -like '*?registeredAppUser=Firefox-1A%202B') 'also when it is installed for one user only'
        $steps = Get-UdpDefaultBrowserBriefing -Page $page
        $context.System.Build = 19045
        $old = Get-UdpDefaultAppsPage -Context $context -Browser $firefox
        $oldSteps = Get-UdpDefaultBrowserBriefing -Page $old -Windows11 $false
        Assert-Udp (-not $old.Direct -and $old.Uri -eq 'ms-settings:defaultapps' -and $oldSteps -like '*Under "Web browser"*' -and $steps -like '*1. Click the button "Set default"*' -and "$steps$oldSteps" -notlike '*Mozilla*') 'The steps fit the version of Windows, and call the browser what Windows calls it'
        $context.System.Build = 26200

        function Test-UdpBrowserInstalled { param($Browser) return $true }
        function Start-Process { param($FilePath) $seen.Opened += $FilePath }
        # Then: the browser you choose in Settings.
        function Request-UdpDecision {
            param($Context, $Kind, $Title, $Body, $Buttons, [switch]$Beside, $Until)
            $seen.Asked += "$Title|$Beside|$($seen.Opened.Count)"
            if (-not $Beside) { return $seen.First }
            $early = & $Until
            $seen.Current = $seen.Then
            $seen.Noticed = -not $early -and (& $Until)
            return 'done'
        }
        $seen.Asked = @()
        $seen.First = 'open'
        $seen.Current = 'MSEdgeHTM'
        $seen.Then = 'FirefoxURL-1A2B'
        $result = Invoke-UdpBrowser -Context $context -Options @{ Browser = 'firefox'; Extensions = $false; SetDefault = $true }
        Assert-Udp (($seen.Asked -join ', ') -eq 'Make Firefox your default browser|False|0, Make Firefox your default browser|True|1') 'The steps are shown in UDP''s own window first, then next to Settings'
        Assert-Udp ($seen.Noticed -and $context.Sync.BringToFront -and $result.Message -like '*Firefox is your default browser.*') 'UDP notices the new default browser by itself and comes back in front'
        $result = Invoke-UdpBrowser -Context $context -Options @{ Browser = 'firefox'; Extensions = $false; SetDefault = $true }
        Assert-Udp ($seen.Opened.Count -eq 1) 'Nothing is asked when the browser is the default already'
        $seen.Current = 'MSEdgeHTM'
        $seen.Then = 'MSEdgeHTM'
        $result = Invoke-UdpBrowser -Context $context -Options @{ Browser = 'firefox'; Extensions = $false; SetDefault = $true }
        Assert-Udp ($result.Message -like '*Firefox is not your default browser yet*') 'If it is still another one, the result says so'
        $seen.First = 'skip'
        $opened = $seen.Opened.Count
        $result = Invoke-UdpBrowser -Context $context -Options @{ Browser = 'firefox'; Extensions = $false; SetDefault = $true }
        Assert-Udp ($seen.Opened.Count -eq $opened -and $result.Status -eq 'Success' -and $result.Message -like '*Firefox is not your default browser yet*') '"Not now" opens nothing'
        $asked = $seen.Asked.Count
        $result = Invoke-UdpBrowser -Context $context -Options @{ Browser = 'firefox'; Extensions = $false; SetDefault = $false }
        Assert-Udp ($seen.Asked.Count -eq $asked -and $result.Message -eq 'Mozilla Firefox was already installed.') 'Without the tick on the page, nobody is asked'
    }

    Test-UdpGroup 'Tools' 'Your own settings file for ShutUp10++' {
        $context = New-UdpTestContext
        $file = Join-Path $context.WorkDir 'my settings.cfg'
        [System.IO.File]::WriteAllText($file, "# O&O ShutUp10++`r`nP001`t+`t# Disable sharing`r`nP002`t-`r`nW012`t+`r`n")
        $other = Join-Path $context.WorkDir 'other.cfg'
        [System.IO.File]::WriteAllText($other, 'color = blue')
        $info = Read-UdpShutUp10Config -Path $file
        Assert-Udp ($info.Settings -eq 3 -and $info.On -eq 2 -and $info.Problem -eq '') 'UDP reads how many settings are in it'
        $result = Get-UdpTestError { Save-UdpShutUp10Config -Context $context -Path $other }
        Assert-Udp ($result.Message -like 'This is not a settings file of ShutUp10++.*' -and -not (Test-Path -LiteralPath (Get-UdpShutUp10ChosenPath -Context $context))) 'Another file is refused, with a reason'
        Assert-Udp ((Read-UdpShutUp10Config -Path $context.WorkDir).Problem -ne '' -and (Read-UdpShutUp10Config -Path (Join-Path $context.WorkDir 'none.cfg')).Problem -ne '') 'also a folder, or a file that is gone'
        Save-UdpShutUp10Config -Context $context -Path $file
        Remove-Item -LiteralPath $file
        $kept = Get-UdpShutUp10ConfigPath -Context $context
        Assert-Udp ($kept -like "$env:ProgramData\UDP\*" -and (Read-UdpShutUp10Config -Path $kept).Settings -eq 3) 'UDP keeps a copy, so it is there next time'

        $seen = @{ Arguments = @() }
        function Get-UdpPortableTool { param($Context, $ToolId, $ExeName) return 'OOSU10.exe' }
        function Invoke-UdpProcess { param($FilePath, $ArgumentList, $Label) $seen.Arguments = $ArgumentList; return 0 }
        $result = Invoke-UdpShutUp10 -Context $context -Options @{ Mode = 'Silent' }
        Assert-Udp ($result.Status -eq 'Success' -and ($seen.Arguments -join '|') -eq "$kept|/quiet" -and $result.Message -like '*3 settings*') 'and ShutUp10++ gets that copy'
        [System.IO.File]::WriteAllText($kept, 'damaged')
        $seen.Arguments = @()
        Assert-Udp ((Invoke-UdpShutUp10 -Context $context -Options @{ Mode = 'Silent' }).Status -eq 'Skipped' -and $seen.Arguments.Count -eq 0) 'A file that got damaged is not handed over'
        Remove-Item -LiteralPath $kept
        Assert-Udp ((Invoke-UdpShutUp10 -Context $context -Options @{ Mode = 'Silent' }).Message -like 'No settings file was chosen*') 'Without a file, the result says so in plain words'
    }

    # ------------------------------------------------------------------ window
    if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        if ($Part -in 'All', 'Window') { Write-Host '  skip  the window checks need Windows PowerShell started with -STA' -ForegroundColor Yellow }
    }
    else {
        Test-UdpGroup 'Window' 'The window' {
            $seen = @{ Started = @() }
            # No thread is started here; the test says what it would have found.
            function Start-UdpBackground { param($Context, $Function, $Parameters) $seen.Started += $Function; $seen.Parameters = $Parameters; return @{ Shell = $null; Runspace = $null; Handle = @{ IsCompleted = $true }; Shared = @{ Done = $false; Result = $null; Error = $null }; Function = $Function; ErrorsSeen = 0 } }
            $online = { $script:Wizard.Context.System.Internet = $true; $script:Wizard.PcWatch.News.News = $true }
            $press = { param($Button) $Button.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }

            # UDP starts without internet.
            $context = New-UdpTestContext
            $context.System.Internet = $false
            [void](Initialize-UdpWizard -Context $context)
            $check = Get-UdpPageControl 'bcu' 'EnableCheck'
            $edgeCheck = Get-UdpPageControl 'edge' 'EnableCheck'
            $wasOff = -not $check.IsEnabled -and -not $check.IsChecked -and -not $edgeCheck.IsEnabled -and (Get-UdpPageControl 'welcome' 'PreflightWarnings').Visibility -eq 'Visible'
            Start-UdpPcWatch
            Update-UdpFromSync
            Assert-Udp ($wasOff -and -not $check.IsEnabled -and $seen.Started[-1] -eq 'Invoke-UdpPcWatch') 'Without internet the steps are switched off'
            & $online
            Update-UdpFromSync
            Assert-Udp ($check.IsEnabled -and $check.IsChecked -and (Get-UdpPageControl 'bcu' 'UnavailableNote').Visibility -eq 'Collapsed' -and $null -eq $script:Wizard.PcWatch) 'They come back by themselves, ticked as before, once the PC is online'

            # winget is missing or too old, and comes while UDP is open.
            $context.System.Winget = $false
            $context.System.WingetTooOld = $true
            $context.System.WingetVersion = 'v1.2.10691'
            Update-UdpWelcomeStatus
            $old = (Get-UdpPageControl 'welcome' 'PreflightWarningsText').Text -like '*too old (v1.2.10691)*' -and (Get-UdpPageControl 'welcome' 'GetWingetButton').Visibility -eq 'Visible'
            Start-UdpPcWatch
            $context.System.Winget = $true
            $context.System.WingetTooOld = $false
            $script:Wizard.PcWatch.News.News = $true
            Update-UdpFromSync
            Assert-Udp ($old -and (Get-UdpPageControl 'welcome' 'PreflightWarnings').Visibility -eq 'Collapsed' -and $null -eq $script:Wizard.PcWatch) 'UDP says what to do about an old winget, and notices a new one'

            # A run that was cut off, continued while Wi-Fi is still connecting.
            $context = New-UdpTestContext
            $context.System.Internet = $false
            [void](Initialize-UdpWizard -Context $context)
            Start-UdpPcWatch
            $earlier = [pscustomobject]@{
                win11debloat = [pscustomobject]@{ Mode = 'Window'; RemoveDefaultApps = $true }; shutup10 = [pscustomobject]@{ Mode = 'Gui' }; bcu = [pscustomobject]@{ Mode = 'Install' }
                browser = [pscustomobject]@{ Browser = 'brave'; Extensions = $true; ExtensionIds = @('pkehgijcmpdhfbdbbnkijodmdjhbjlgp') }; edge = [pscustomobject]@{ ConfirmedNoBrowser = $false }
                Report = $false
            }
            Set-UdpWizardSelection -Selection $earlier -StepIds @('bcu', 'autoruns')
            Show-UdpPageById -Id 'summary'
            $start = $script:Wizard.Controls.NextButton
            $waitingBox = Get-UdpPageControl 'summary' 'WaitingBox'
            Assert-Udp (-not $start.IsEnabled -and $waitingBox.Visibility -eq 'Visible' -and (Get-UdpPageControl 'summary' 'WaitingText').Text -like '*: Bulk Crap Uninstaller, Autoruns.') 'While everything waits for the internet, the summary names the steps and Start is off'
            & $online
            Update-UdpFromSync
            Assert-Udp ($start.IsEnabled -and $waitingBox.Visibility -eq 'Collapsed') 'Start is on again once the PC is online'
            $selection = $script:Wizard.Selection
            Assert-Udp ($selection.bcu.Enabled -and $selection.autoruns.Enabled -and -not $selection.win11debloat.Enabled -and -not $selection.shutup10.Enabled) 'Continuing a run ticks only the steps that are left, also when the PC comes online later'
            Assert-Udp ($selection.bcu.Mode -eq 'Install' -and $selection.browser.Browser -eq 'brave' -and ($selection.browser.ExtensionIds -join ',') -eq 'pkehgijcmpdhfbdbbnkijodmdjhbjlgp' -and -not (Get-UdpPageControl 'summary' 'ReportCheck').IsChecked) 'and brings back what was chosen for them'

            # Double-click on Next, on the page before the summary.
            Show-UdpPageById -Id 'autoruns'
            $script:Wizard.PageWatch = $null
            & $press $script:Wizard.Controls.NextButton
            & $press $script:Wizard.Controls.NextButton
            Assert-Udp ($seen.Started -notcontains 'Invoke-UdpRunThread' -and (Get-UdpVisiblePages)[$script:Wizard.Index].Id -eq 'summary') 'A double-click on Next does not start the run'
            $script:Wizard.PageWatch = $null
            & $press $script:Wizard.Controls.NextButton
            Assert-Udp ($seen.Started[-1] -eq 'Invoke-UdpRunThread' -and $seen.Parameters.Selection.bcu.Enabled) 'A click on Start does'

            Start-UdpActivity
            Set-UdpActivity -Text 'Downloading Test: 43 of 100 MB' -Percent 43 -Button 'Skip Test'
            Update-UdpFromSync
            $shows = (Get-UdpPageControl 'run' 'ActivityBox').Visibility -eq 'Visible' -and (Get-UdpPageControl 'run' 'ActivityProgress').Value -eq 43
            & $press (Get-UdpPageControl 'run' 'ActivityButton')
            Assert-Udp ($shows -and (Test-UdpActivityClicked)) 'The Run page shows a download, and its Skip button reaches the step'
            Stop-UdpActivity
            Update-UdpFromSync
            Assert-Udp ((Get-UdpPageControl 'run' 'ActivityBox').Visibility -eq 'Collapsed') 'and hides it when it is done'

            # A question with tick boxes.
            $choices = @([pscustomobject]@{ Name = 'Clock'; Description = 'Alarms'; Checked = $true }, [pscustomobject]@{ Name = 'Notes'; Description = ''; Checked = $true })
            $context.Sync.Request = [pscustomobject]@{ Id = 'q1'; Kind = 'Confirm'; Title = 'Which apps?'; Body = 'Text'; Buttons = @((New-UdpButton 'remove' 'Remove' -Primary), (New-UdpButton 'keep' 'Keep')); Choices = $choices; FileFilter = '' }
            Update-UdpFromSync
            $boxes = @($script:Wizard.Controls.OverlayBody.Children | Where-Object { $_ -is [System.Windows.Controls.CheckBox] })
            $boxes[1].IsChecked = $false
            & $press $script:Wizard.Controls.OverlayButtons.Children[1]
            Assert-Udp ($boxes.Count -eq 2 -and $context.Sync.Response -eq 'remove' -and $choices[0].Checked -and -not $choices[1].Checked) 'A question can have tick boxes, and the step gets what you ticked'
            Assert-Udp ($script:Wizard.Controls.OverlayButtons.Children.Count -eq 0) 'Its buttons are gone once it is answered'

            # The answer above still waits to be picked up, like a second click. The next question gets its own.
            $context.Sync.Request = $null
            $shell = [System.Management.Automation.PowerShell]::Create()
            [void]$shell.AddScript({
                    param($Sync)
                    while (-not $Sync.Request) { Start-Sleep -Milliseconds 20 }
                    Start-Sleep -Milliseconds 300
                    $Sync.Response = 'launch'
                    [void]$Sync.ResponseEvent.Set()
                }).AddArgument($context.Sync)
            [void]$shell.BeginInvoke()
            $answer = Request-UdpDecision -Context $context -Kind 'Briefing' -Title 'Next tool' -Body 'Text' -Buttons @((New-UdpButton 'launch' 'Open' -Primary))
            Assert-Udp ($answer -eq 'launch') 'A second click on one question never answers the next one'
            Assert-Udp ($context.Sync.Guide.Title -eq 'Next tool') 'The guide of a tool that is opened stays'
            $context.Sync.Guide = $null

            $context.Sync.Results = @([pscustomobject]@{ Id = 'bcu'; Name = 'BCU'; Status = 'Partial'; Message = 'one thing is missing' })
            $context.Sync.Finished = $true
            Update-UdpFromSync
            Assert-Udp ((Get-UdpPageControl 'finish' 'FinishTitle').Text -eq 'Finished, with something to check') 'A step that only worked in part is not called done'

            $small = New-Object System.Windows.Window
            $small.Width = 1000
            $small.Height = 740
            $small.MinHeight = 600
            Set-UdpWindowFit -Window $small -Area ([pscustomobject]@{ Width = 1280; Height = 560 })
            Assert-Udp ($small.Height -eq 560 -and $small.Width -eq 1000) 'The window never gets larger than the screen'
        }

        Test-UdpGroup 'Window' 'The instructions stay while you work' {
            $press = { param($Button) $Button.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
            # Builds the real window but keeps it off the screen.
            function Show-UdpGuideWindow { param($Guide) [void](New-UdpGuideWindow -Guide $Guide) }
            $context = New-UdpTestContext
            [void](Initialize-UdpWizard -Context $context)
            $w = $script:Wizard
            $w.Running = $true
            $box = Get-UdpPageControl 'run' 'GuideBox'
            $sync = $context.Sync

            $sync.Request = [pscustomobject]@{ Id = 'r1'; Kind = 'Briefing'; Title = 'Autoruns'; Body = (Get-UdpAutorunsBriefing); Buttons = @((New-UdpButton 'launch' 'Open Autoruns' -Primary), (New-UdpButton 'skip' 'Skip')); Choices = @(); FileFilter = ''; Beside = $false }
            Update-UdpFromSync
            $inside = $w.Controls.Overlay.Visibility -eq 'Visible' -and -not $script:UdpGuide
            & $press $w.Controls.OverlayButtons.Children[1]
            # What the run does with that answer (Request-UdpDecision).
            $sync.Guide = [pscustomobject]@{ Id = 'r1'; Title = 'Autoruns'; Body = $sync.Request.Body }
            $sync.Request = $null
            Update-UdpFromSync
            $lines = $script:UdpGuide.Controls.BodyPanel.Children.Count
            Assert-Udp ($inside -and $sync.Response -eq 'launch' -and $w.Controls.Overlay.Visibility -eq 'Collapsed' -and $lines -gt 20 -and $script:UdpGuide.Window.Topmost) 'When the tool opens, its instructions move into a window in front of it'
            Assert-Udp ($box.Visibility -eq 'Visible' -and (Get-UdpPageControl 'run' 'GuideBoxText').Text -like 'Autoruns has a window of its own*') 'and UDP''s own window says so'
            $script:UdpGuide.Controls.FrontCheck.IsChecked = $false
            $behind = -not $script:UdpGuide.Window.Topmost
            $script:UdpGuide.Window.Close()
            Update-UdpFromSync
            $closed = -not $script:UdpGuide -and $w.Controls.Overlay.Visibility -eq 'Collapsed'
            & $press (Get-UdpPageControl 'run' 'GuideButton')
            Assert-Udp ($behind -and $closed -and $script:UdpGuide.Guide.Title -eq 'Autoruns') 'You can put it behind the tool or close it, and open it again'
            $sync.Guide = $null
            Update-UdpFromSync
            Assert-Udp (-not $script:UdpGuide -and $box.Visibility -eq 'Collapsed') 'It goes together with the tool'

            $question = { param($Id) [pscustomobject]@{ Id = $Id; Kind = 'Info'; Title = 'Make Firefox your default browser'; Body = '1. Click the button.'; Buttons = @((New-UdpButton 'continue' 'Continue' -Primary)); Choices = @(); FileFilter = ''; Beside = $true } }
            $sync.Response = $null
            $sync.Request = & $question 'q1'
            Update-UdpFromSync
            $beside = $script:UdpGuide -and $w.Controls.Overlay.Visibility -eq 'Collapsed'
            & $press $script:UdpGuide.Controls.ButtonPanel.Children[0]
            Assert-Udp ($beside -and $sync.Response -eq 'continue' -and -not $script:UdpGuide) 'Steps you do in Settings are shown the same way, with their button'
            $sync.Request = & $question 'q2'
            Update-UdpFromSync
            $sync.Response = $null
            $script:UdpGuide.Window.Close()
            Update-UdpFromSync
            Assert-Udp ($w.Controls.Overlay.Visibility -eq 'Visible' -and $w.Controls.OverlayButtons.Children.Count -eq 1 -and $null -eq $sync.Response) 'Closing such a window answers nothing: the question goes on in UDP''s own window'
            & $press $w.Controls.OverlayButtons.Children[0]
            Assert-Udp ($sync.Response -eq 'continue') 'and can be answered there'
            $sync.Request = $null
            Update-UdpFromSync
            Assert-Udp ((Get-UdpGuideWidth -ScreenWidth 1024) -eq 340 -and (Get-UdpGuideWidth -ScreenWidth 2560) -eq 480) 'The window leaves room for the tool on every screen'
            $area = New-Object System.Windows.Rect(0, 20, 1920, 1040)
            Assert-Udp ((Get-UdpGuideTop -Area $area -Height 340) -eq 370 -and (Get-UdpGuideTop -Area $area -Height 1040) -eq 20) 'It is at eye level, not in the corner'

            $sync.Request = & $question 'q3'
            Update-UdpFromSync
            Start-UdpGuideBlink
            $c = $script:UdpGuide.Controls
            Assert-Udp ($c.TitleText.Text -eq 'Make Firefox your default browser' -and $c.Frame.BorderBrush.HasAnimatedProperties -eq [System.Windows.SystemParameters]::ClientAreaAnimation) 'Its frame blinks when it appears'
            # The run has seen by itself that it is done, while the question was in UDP's own window.
            $script:UdpGuide.Window.Close()
            $open = $w.Controls.Overlay.Visibility
            $sync.Request = $null
            Update-UdpFromSync
            Assert-Udp ($open -eq 'Visible' -and $w.Controls.Overlay.Visibility -eq 'Collapsed') 'A question that answers itself closes by itself'
        }

        Test-UdpGroup 'Window' 'The line under a running step' {
            $context = New-UdpTestContext
            [void](Initialize-UdpWizard -Context $context)
            $row = New-UdpStepRow -Id 'browser' -Name 'Alternative browser'
            $color = { param($Name) [System.Windows.Application]::Current.FindResource($Name).Color }
            $state = { $context.Sync.StepStates['browser'] }

            $context.CurrentStepId = 'browser'
            Set-UdpStepText 'Installing Mozilla Firefox'
            Update-UdpStepRow -Row $row -State (& $state)
            Assert-Udp ($row.Message.Text -eq 'Installing Mozilla Firefox' -and $row.Message.Foreground.Color -eq (& $color 'MutedBrush')) 'It says in grey what the step is doing'
            (& $state).Since = (Get-Date).AddSeconds(-125)
            Update-UdpStepRow -Row $row -State (& $state)
            Assert-Udp ($row.Message.Text -match '^Installing Mozilla Firefox \(2:0[5-9]\)$') 'When it takes longer, a clock shows that it goes on'
            Set-UdpStepText 'Waiting for you: Make Firefox your default browser' -Waiting
            (& $state).Since = (Get-Date).AddSeconds(-125)
            Update-UdpStepRow -Row $row -State (& $state)
            Assert-Udp ($row.Message.Text -eq 'Waiting for you: Make Firefox your default browser' -and $row.Message.Foreground.Color -eq (& $color 'AccentBrush')) 'When it is your turn, it is blue'
            Set-UdpStepState -Context $context -Id 'browser' -Status 'Success' -Message 'Mozilla Firefox installed.'
            (& $state).Since = (Get-Date).AddSeconds(-125)
            Update-UdpStepRow -Row $row -State (& $state)
            Assert-Udp ($row.Message.Text -eq 'Mozilla Firefox installed.' -and $row.Message.Foreground.Color -eq (& $color 'MutedBrush')) 'At the end it says how the step went'
        }

        Test-UdpGroup 'Window' 'The first page, ShutUp10++''s page and "Restore this PC"' {
            $press = { param($Button) $Button.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
            $seen = @{ Opened = @(); Jobs = @(); Consent = $false; Asked = 0 }
            function Start-Process { param($FilePath, $ArgumentList) $seen.Opened += "$FilePath $ArgumentList" }
            function Start-UdpBackground { param($Context, $Function, $Parameters) $seen.Jobs += "$Function $($Parameters.Point.Number)".Trim(); return @{ Shared = @{ Done = $false; Result = $null; Error = $null }; Handle = @{ IsCompleted = $true }; Shell = (New-Object System.IO.MemoryStream); Runspace = (New-Object System.IO.MemoryStream) } }
            function Request-UdpRestoreConsent { param($Point) $seen.Asked++; return $seen.Consent }
            $context = New-UdpTestContext
            [System.IO.File]::WriteAllText($context.LogFile, 'log')
            [void](Initialize-UdpWizard -Context $context)
            $w = $script:Wizard

            & $press (Get-UdpPageControl 'welcome' 'OpenLogsButton')
            & $press $w.Window.FindName('LogsButton')
            Assert-Udp ($seen.Opened.Count -eq 2 -and $seen.Opened[0] -eq "explorer.exe /select,`"$($context.LogFile)`"") 'The logs folder opens from the first page and from the side bar'
            Assert-Udp ((Get-UdpPageControl 'welcome' 'StartCommandText').Text -eq 'irm https://hamiddidnoteat.github.io/udp | iex') 'The first page shows the command to come back with'

            $text = Get-UdpPageControl 'welcome' 'RestoreText'
            $new = [pscustomobject]@{ Number = 9; Name = 'UDP (Ultimate Debloat Pack) 2026-12-27 15:30'; Date = [datetime]'2026-12-27T15:30:31'; Own = $true }
            $old = [pscustomobject]@{ Number = 4; Name = 'UDP (Ultimate Debloat Pack) 2026-12-20 10:00'; Date = [datetime]'2026-12-20T10:00:00'; Own = $true }
            $windows = [pscustomobject]@{ Number = 12; Name = 'Windows Update'; Date = [datetime]'2026-12-28T09:00:00'; Own = $false }
            $context.Sync.RestorePoints = @($windows, $new, $old)
            Update-UdpRestoreCard
            $there = $text.Text
            # No run yet: not the one an earlier test has saved either.
            Clear-UdpTestState
            $context.Sync.RestorePoints = @()
            Update-UdpRestoreCard
            $noRun = $text.Visibility
            $run = { param($Status) Save-UdpState -State @{ BrowserPolicies = @(); SystemPolicies = @(); LastRun = @{ date = '2026-12-27T15:30:00'; finished = $true; results = @(@{ id = 'restorepoint'; name = 'Restore point'; status = $Status }) } } }
            & $run 'Failed'
            Update-UdpRestoreCard
            $neverMade = $text.Visibility
            & $run 'Success'
            Update-UdpRestoreCard
            Assert-Udp ($there -like '*27 December 2026, 15:30.' -and $noRun -eq 'Collapsed' -and $neverMade -eq 'Collapsed' -and $text.Text -like 'Windows has deleted UDP''s restore point meanwhile*') 'It says whether UDP''s restore point still exists'
            $context.Sync.RestoreOutcome = [pscustomobject]@{ Worked = $true; Date = $new.Date }
            Update-UdpRestoreCard
            Assert-Udp ($text.Text -like 'This PC was put back to how it was on 27 December 2026, 15:30.*') 'and after a restore, that it worked'

            $context.Sync.WindowsUpdate = 'waiting'
            Update-UdpWelcomeStatus
            $warned = (Get-UdpPageControl 'welcome' 'PreflightWarningsText').Text
            $context.Sync.WindowsUpdate = ''
            Update-UdpWelcomeStatus
            Assert-Udp ($warned -like '*"Update and restart"*' -and (Get-UdpPageControl 'welcome' 'PreflightWarningsText').Text -notlike '*Update and restart*') 'It asks to let Windows finish its updates first'

            $look = { param($Points) $script:UdpRestore.Job.Shared.Result = $Points; $script:UdpRestore.Job.Shared.Done = $true; Update-UdpRestoreWindow }
            $window = New-UdpRestoreWindow -Context $context
            $r = $script:UdpRestore
            $c = $r.Controls
            $early = $c.RestoreButton.IsEnabled
            & $look @($windows, $new, $old)
            Assert-Udp (-not $early -and $c.RestoreButton.IsEnabled -and ((@($c.PointList.Children | ForEach-Object { $_.Tag.Number }) -join ',') -eq '9,4,12') -and (Get-UdpRestoreChoice).Number -eq 9) 'UDP''s own restore points come first, and the newest one is chosen'
            Assert-Udp ($c.PointList.Children[2].Content.Text -like '*Windows Update (made after UDP''s changes*' -and $c.PointList.Children[0].Content.Text -notlike '*made after*' -and $c.RecoveryCard.Visibility -eq 'Collapsed') 'One that Windows made after the run is marked: it would undo nothing'
            $c.PointList.Children[1].IsChecked = $true
            & $press $c.RestoreButton
            $refused = $seen.Asked -eq 1 -and $seen.Jobs.Count -eq 1
            $seen.Consent = $true
            & $press $c.RestoreButton
            & $press $c.RestoreButton
            Assert-Udp ($refused -and $seen.Jobs.Count -eq 2 -and $seen.Jobs[1] -eq 'Invoke-UdpSystemRestore 4' -and $r.Mode -eq 'restore') 'Nothing starts without a yes, and then only once'
            $window.Close()
            $r.Job.Shared.Result = New-UdpStepResult -Status Failed -Message 'Windows did not start the restore (code 0x80070422).'
            $r.Job.Shared.Done = $true
            Update-UdpRestoreWindow
            Assert-Udp ($c.WarningText.Text -like '*0x80070422*Nothing was changed.*' -and $c.WindowsButton.Visibility -eq 'Visible' -and $c.RestoreButton.IsEnabled) 'If it fails, UDP says so and offers Windows'' own System Restore'
            & $press $c.WindowsButton
            Assert-Udp ($seen.Opened[-1] -like '*\rstrui.exe *') 'which its button opens'

            # An update begins between the look and the click.
            $jobs = $seen.Jobs.Count
            & $press $c.RestoreButton
            & $look (New-UdpStepResult -Status Skipped -Message 'Windows has just begun to install an update. Nothing was restored yet.')
            Assert-Udp ($r.Mode -eq 'look' -and $seen.Jobs.Count -eq $jobs + 2 -and $seen.Jobs[-1] -eq 'Get-UdpRestorePoints' -and -not $c.RestoreButton.IsEnabled) 'When a Windows update has begun meanwhile, UDP looks again'
            $changed = [pscustomobject]@{ Number = 9; Name = $new.Name; Date = $new.Date; Own = $true; Updated = $true }
            & $look @($windows, $changed)
            Assert-Udp ($c.RecoveryCard.Visibility -eq 'Visible' -and $c.RecoveryPointText.Text -like "*`"$($new.Name)`"*" -and $c.RestoreButton.Content -like 'Restart into the recovery menu*' -and $c.StatusText.Text -like 'Windows has just begun*') 'and shows the way through the recovery menu'
            $c.PointList.Children[1].IsChecked = $true
            $simple = $c.RecoveryCard.Visibility
            $c.PointList.Children[0].IsChecked = $true
            & $press $c.RestoreButton
            Assert-Udp ($simple -eq 'Collapsed' -and $seen.Jobs[-1] -eq 'Restart-UdpToRecovery 9') 'only for the restore points that need it'
            & $look (New-UdpStepResult -Status Failed -Message 'Windows cannot open its recovery menu on this PC (code 2). Nothing was changed.')
            Assert-Udp ($c.WarningText.Text -eq 'Windows cannot open its recovery menu on this PC (code 2). Nothing was changed.' -and $c.WindowsButton.Visibility -eq 'Collapsed') 'If that fails, UDP does not offer the way that can end in a blue screen'
            $window.Close()

            $window = New-UdpRestoreWindow -Context $context
            & $look @($windows)
            $c = $script:UdpRestore.Controls
            $none = -not (Get-UdpRestoreChoice) -and -not $c.RestoreButton.IsEnabled
            $c.PointList.Children[0].IsChecked = $true
            Assert-Udp ($none -and $c.RestoreButton.IsEnabled -and $c.WarningText.Text -like 'UDP''s own restore point is gone*') 'When only later ones are left, UDP says that they do not help and chooses none'
            $window.Close()
            $window = New-UdpRestoreWindow -Context $context
            $script:UdpRestore.Job.Shared.Done = $true
            Update-UdpRestoreWindow
            Assert-Udp ($script:UdpRestore.Controls.WarningText.Text -like 'Windows has no restore point on this PC*' -and -not $script:UdpRestore.Controls.RestoreButton.IsEnabled) 'Without any restore point it says why, and there is nothing to click'
            $window.Close()

            # ShutUp10++'s page.
            $fileBox = Get-UdpPageControl 'shutup10' 'FileBox'
            $hidden = $fileBox.Visibility
            (Get-UdpPageControl 'shutup10' 'ModeSilent').IsChecked = $true
            Assert-Udp ($hidden -eq 'Collapsed' -and $fileBox.Visibility -eq 'Visible' -and (Get-UdpPageControl 'shutup10' 'FileText').Text -like 'No file chosen yet.*') 'Choosing "my exported settings" shows where to choose the file'
            $file = Join-Path $context.WorkDir 'mine.cfg'
            [System.IO.File]::WriteAllText($file, "P001`t+`r`nP002`t-`r`n")
            Set-UdpShutUp10File -Path $file
            Assert-Udp ((Get-UdpPageControl 'shutup10' 'FileText').Text -like 'Your settings file is ready: 2 settings, 1 of them switched on.*' -and (Test-UdpPageCanLeave -Page (Get-UdpPage -Id 'shutup10')) -and (Get-UdpWizardSelection).shutup10.Mode -eq 'Silent') 'The page says what is in it, and the run uses it'
            & $press (Get-UdpPageControl 'shutup10' 'ForgetFileButton')
            Assert-Udp ((Get-UdpPageControl 'shutup10' 'FileText').Text -like 'No file chosen yet.*' -and (Get-UdpPageControl 'shutup10' 'ForgetFileButton').Visibility -eq 'Collapsed') 'and it can be removed again'

            # The report after the restart is the first window you see then.
            $window = New-UdpReportWindow -Context $context -LastRun ((Get-UdpState).LastRun)
            $script:UdpReport.Sampler = @{ Shared = @{ Count = 0; OwnPoints = -1 }; Job = $null }
            Update-UdpReportWait
            $unknown = $script:UdpReport.Controls.RestoreBox.Visibility
            $script:UdpReport.Sampler.Shared.OwnPoints = 0
            Update-UdpReportWait
            Assert-Udp ($unknown -eq 'Collapsed' -and $script:UdpReport.Controls.RestoreBox.Visibility -eq 'Visible') 'The report after the restart warns when the restore point is gone, but not when Windows does not say'
            $script:UdpReport.Sampler = $null
            $window.Close()

            $context.Sync.Results = @([pscustomobject]@{ Id = 'bcu'; Name = 'BCU'; Status = 'Success'; Message = 'done' })
            # Win11Debloat said 5: one app, the widgets in three parts, and an empty leftover.
            $context.Sync.Uninstalled = 4
            $context.Sync.UninstalledNames = @('Widgets', 'Sticky Notes', 'Widgets', 'Widgets')
            $context.Sync.EmptyApps = @('Dev Home')
            Show-UdpFinishPage
            Assert-Udp ((Get-UdpPageControl 'finish' 'UninstalledText').Text -like '2 apps were uninstalled.*: Sticky Notes, Widgets (3 parts). Also removed: Dev Home, *nothing to put back.') 'The last page adds up with what Win11Debloat said'
            $null = & {
                function Get-UdpInstalledStoreApps { [pscustomobject]@{ package = 'Microsoft.Windows.DevHome'; name = 'Power Automate'; version = '0.0.0.0' }; [pscustomobject]@{ package = 'A.B'; name = 'B'; version = '1.0' } }
                Assert-Udp ((@(Get-UdpEmptyApps) -join ',') -eq 'Dev Home') 'An empty leftover is called by its real name'
            }
            $context.Sync.RestoreLost = $true
            Show-UdpFinishPage
            Assert-Udp ((Get-UdpPageControl 'finish' 'FinishWarningBox').Visibility -eq 'Visible' -and (Get-UdpPageControl 'finish' 'FinishWarningText').Text -like 'Windows has already deleted the restore point*') 'The last page warns when Windows has deleted the restore point already'
            Clear-UdpTestState
        }

        Test-UdpGroup 'Window' 'The window "Put apps back"' {
            $seen = @{ Started = $null; Items = @(); Pages = @() }
            function Get-UdpPutBackItems { param($Context) if ($seen.Items -is [string]) { throw $seen.Items } return $seen.Items }
            function Start-UdpBackground { param($Context, $Function, $Parameters) $seen.Started = $Parameters.Items; $seen.Worker = $Context; return @{ Shared = @{ Done = $false; Result = $null; Error = $null }; Handle = @{ IsCompleted = $true }; Shell = (New-Object System.IO.MemoryStream); Runspace = (New-Object System.IO.MemoryStream) } }
            function Open-UdpPage { param($Address) $seen.Pages += $Address }
            $press = { param($Button) $Button.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
            $item = { param($Name, $Method, $Known, $Page = '') [pscustomobject]@{ Key = $Name; Ids = @(); Name = $Name; Label = $Name; Text = "About $Name"; After = ''; Way = @{ Method = $Method; Id = 'X'; Page = $Page; PageLabel = 'Open its website' }; Known = $Known } }
            $seen.Items = @((& $item 'OneNote' 'store' $false), (& $item 'Player' 'winget' $false 'https://example.com/player'), (& $item 'Old tool' 'page' $false 'https://example.com/old'), (& $item 'Calculator' 'store' $true))

            $context = New-UdpTestContext
            [void](Initialize-UdpWizard -Context $context)
            Update-UdpPutBackCard -Items $seen.Items
            Assert-Udp ((Get-UdpPageControl 'welcome' 'PutBackText').Text -like 'UDP noted 3 uninstalled apps.*') 'The first page says how many apps can be put back'

            $context.Sync.LookingAtApps = $true
            $window = New-UdpPutBackWindow -Context $context
            $p = $script:UdpPutBack
            $c = $p.Controls
            Update-UdpPutBackWindow
            $waited = $p.Mode -eq 'wait'
            $context.Sync.LookingAtApps = $false
            Update-UdpPutBackWindow
            Assert-Udp ($waited -and $p.Mode -eq 'list' -and $c.RemovedList.Children.Count -eq 3 -and $c.KnownList.Children.Count -eq 1) 'The list waits until UDP has looked at the PC'
            Assert-Udp (-not $c.PutBackButton.IsEnabled -and @($p.Rows | Where-Object { $_.Check }).Count -eq 3) 'An app UDP cannot install has no tick box, and nothing is ticked at first'
            foreach ($row in $p.Rows) { if ($row.Check -and $row.Item.Name -ne 'Calculator') { $row.Check.IsChecked = $true } }
            $c.FindBox.Text = 'calc'
            Assert-Udp ($c.PutBackButton.IsEnabled -and $c.PutBackButton.Content -eq 'Put back 2 apps' -and $c.RemovedCard.Visibility -eq 'Collapsed' -and $c.KnownCard.Visibility -eq 'Visible') 'Searching hides the other apps but keeps their ticks'

            # Less common apps appear on demand.
            $rare = & $item 'Rare app' 'store' $true
            $rare | Add-Member -NotePropertyName More -NotePropertyValue $true
            $rareRow = New-UdpPutBackRow -Item $rare
            $p.Rows += $rareRow
            [void]$c.KnownList.Children.Add($rareRow.Root)
            $c.FindBox.Text = ''
            Update-UdpPutBackFind
            $hidden = "$($rareRow.Root.Visibility) $($c.MoreButton.Visibility) $($c.MoreButton.Content)"
            $c.FindBox.Text = 'rare'
            $searched = [string]$rareRow.Root.Visibility
            $c.FindBox.Text = ''
            & $press $c.MoreButton
            Assert-Udp ($hidden -eq 'Collapsed Visible Show all apps (1 more)' -and $searched -eq 'Visible' -and $rareRow.Root.Visibility -eq 'Visible' -and $c.MoreButton.Visibility -eq 'Collapsed') 'Less common apps appear in a search or after "Show all apps"'

            $context.System.Internet = $false
            Update-UdpPutBackButton
            $off = -not $c.PutBackButton.IsEnabled -and $c.WarningText.Text -like 'This PC is not online*'
            & $press $c.PutBackButton
            $context.System.Internet = $true
            Update-UdpPutBackWindow
            Assert-Udp ($off -and $c.PutBackButton.IsEnabled -and $c.WarningBox.Visibility -eq 'Collapsed') 'Without internet the button is off, and it comes back by itself'

            $seen.Started = $null
            & $press $c.PutBackButton
            & $press $c.PutBackButton
            Assert-Udp ((($seen.Started | ForEach-Object { $_.Name }) -join ',') -eq 'OneNote,Player' -and $p.Mode -eq 'run' -and $c.RunList.Children.Count -eq 2) 'The ticked apps are handed over once, also after a double-click'
            Assert-Udp (-not [object]::ReferenceEquals($seen.Worker.Sync, $context.Sync) -and [object]::ReferenceEquals($seen.Worker.Sync.LogQueue, $context.Sync.LogQueue)) 'The installing has a "stop" of its own and writes to the same log'

            $p.Sync.CurrentStep = 'OneNote (1 of 2)'
            $p.Sync.Activity = [pscustomobject]@{ Id = 'a1'; Text = 'Installing OneNote'; Percent = -1; Button = 'Stop winget' }
            Update-UdpPutBackWindow
            & $press $c.ActivityButton
            Assert-Udp ($c.ActivityBox.Visibility -eq 'Visible' -and $c.StatusText.Text -eq 'Now: OneNote (1 of 2)' -and $p.Sync.ActivityClicked -eq 'a1') 'It shows what is going on, and its button reaches the installing'

            $p.Job.Shared.Result = @([pscustomobject]@{ Key = 'OneNote'; Name = 'OneNote'; Status = 'Success'; Message = 'It is back.'; Way = $seen.Started[0].Way }, [pscustomobject]@{ Key = 'Player'; Name = 'Player'; Status = 'Failed'; Message = 'No.'; Way = $seen.Started[1].Way })
            $p.Job.Shared.Done = $true
            Update-UdpPutBackWindow
            $button = @($c.RunList.Children | Where-Object { $_ -is [System.Windows.Controls.Button] })
            if ($button.Count -eq 1) { & $press $button[0] }
            Assert-Udp ($p.Mode -eq 'done' -and $c.Subtitle.Text -eq '1 of 2 apps are back.' -and ($seen.Pages -join ',') -eq 'https://example.com/player' -and (Test-UdpPutBackCanClose)) 'At the end it says what worked, and offers the website of what did not'

            $seen.Items = 'no access'
            & $press $c.ListButton
            Assert-Udp ($p.Mode -eq 'list' -and $c.WarningText.Text -like '*could not read its list of apps: no access*') 'A list that cannot be read is said, not shown as an empty one'
            $window.Close()
        }
    }
}
finally { $code = Complete-UdpTest }
exit $code
