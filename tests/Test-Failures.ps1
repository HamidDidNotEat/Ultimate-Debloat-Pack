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
#>
param([ValidateSet('All', 'Downloads', 'Runs', 'Apps', 'Tools', 'Window')][string]$Part = 'All')

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.ArrayList
$servers = New-Object System.Collections.ArrayList

function Assert-Udp {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { Write-Host "  ok    $Message" -ForegroundColor Green }
    else { Write-Host "  FAIL  $Message" -ForegroundColor Red; [void]$failures.Add($Message) }
}

# One group of checks. It runs in a scope of its own, so a function defined in it stands in for UDP's
# function of the same name only there.
function Test-UdpGroup {
    param([string]$InPart, [string]$Title, [scriptblock]$Checks)
    if ($Part -ne 'All' -and $Part -ne $InPart) { return }
    Write-Host $Title
    try { & $Checks }
    catch { Assert-Udp $false "$Title stopped at line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)" }
}

function New-UdpTestContext {
    $folder = Join-Path $workDir ([guid]::NewGuid().ToString('N').Substring(0, 8))
    foreach ($name in 'work', 'logs') { New-Item -ItemType Directory -Path (Join-Path $folder $name) -Force | Out-Null }
    $context = @{
        Root = $root; DryRun = $false; WorkDir = (Join-Path $folder 'work'); LogDir = (Join-Path $folder 'logs'); LogFile = (Join-Path $folder 'logs\test.log')
        Sync = (New-UdpSync); Config = $config; Win11DebloatRelease = $null; Splash = $null; RunRecord = $null
        AppLock = (New-Object object); OwnTools = (New-Object System.Collections.ArrayList)
        System = @{
            OSCaption = 'Test'; Build = 26200; UBR = 1; EditionID = 'Professional'; IsWindows11 = $true; IsSupportedOS = $true; Architecture = 'x64'
            PSVersion = '5.1'; PSEdition = 'Desktop'; IsAdmin = $true; DomainJoined = $false; Internet = $true; Winget = $true; WingetVersion = 'v1'
            GpuNames = @('Test'); NvidiaGpu = $false; InstalledBrowsers = @('Mozilla Firefox'); EdgeInstalled = $true; WebView2Installed = $true; TarSupports7z = $true
        }
    }
    Set-UdpLogContext -Context $context
    return $context
}

# A web server on this PC. $Answers says what it does with the first, second, ... request; the last one
# is repeated:
#   full     sends the file                       cut     sends half of it and hangs up
#   stall    sends half of it, then nothing more  silent  accepts the connection and never answers
#   damaged  sends it with one wrong byte         new     has another version of the file from now on
#   404      has no such file                     416     has nothing left to continue with
# Like the real servers it has ETags and continues a download (Range). Requests: what it was asked.
function Start-UdpTestServer {
    param([string[]]$Answers, [byte[]]$Content, [byte[]]$NewContent)
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $requests = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
    $shell = [System.Management.Automation.PowerShell]::Create()
    [void]$shell.AddScript({
            param($Listener, $Answers, $Content, $NewContent, $Requests)
            $open = @()
            while ($true) {
                $client = $Listener.AcceptTcpClient()
                try {
                    $stream = $client.GetStream()
                    $buffer = New-Object byte[] 8192
                    $request = [System.Text.Encoding]::ASCII.GetString($buffer, 0, $stream.Read($buffer, 0, $buffer.Length))
                    $answer = $Answers[[math]::Min($Requests.Count, $Answers.Count - 1)]
                    [void]$Requests.Add($request)
                    if ($answer -eq 'silent') { $open += $client; continue }

                    $body = $Content
                    $status = '200 OK'
                    $headers = "ETag: `"one`"`r`n"
                    $from = 0
                    if ($answer -eq 'new') { $body = $NewContent; $headers = "ETag: `"two`"`r`n" }
                    if ($answer -eq 'damaged') { $body = [byte[]]$body.Clone(); $body[10] = $body[10] -bxor 255 }
                    if ($answer -eq '404') { $body = New-Object byte[] 0; $status = '404 Not Found' }
                    elseif ($answer -eq '416') { $body = New-Object byte[] 0; $status = '416 Range Not Satisfiable' }
                    elseif ($request -match 'Range: bytes=(\d+)-') {
                        $from = [int]$Matches[1]
                        $status = '206 Partial Content'
                        $headers += "Content-Range: bytes $from-$($body.Length - 1)/$($body.Length)`r`n"
                    }
                    $length = $body.Length - $from
                    $head = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Length: $length`r`n${headers}Connection: close`r`n`r`n")
                    $stream.Write($head, 0, $head.Length)
                    if ($answer -in 'cut', 'stall') { $length = [int]($length / 2) }
                    $stream.Write($body, $from, $length)
                    $stream.Flush()
                    if ($answer -eq 'stall') { $open += $client; continue }
                    $client.Close()
                }
                catch { $client.Close() }
            }
        }).AddArgument($listener).AddArgument($Answers).AddArgument($Content).AddArgument($NewContent).AddArgument($requests)
    [void]$shell.BeginInvoke()
    [void]$servers.Add(@{ Listener = $listener; Shell = $shell })
    return @{ Url = "http://127.0.0.1:$($listener.LocalEndpoint.Port)/file.bin"; Requests = $requests }
}

# Clicks the button on the Run page as soon as there is one, as a user would.
function Start-UdpTestClick {
    param([hashtable]$Context)
    $shell = [System.Management.Automation.PowerShell]::Create()
    [void]$shell.AddScript({
            param($Sync)
            for ($i = 0; $i -lt 400; $i++) {
                $activity = $Sync.Activity
                if ($activity -and $activity.Button) { $Sync.ActivityClicked = $activity.Id; return }
                Start-Sleep -Milliseconds 50
            }
        }).AddArgument($Context.Sync)
    [void]$shell.BeginInvoke()
}

# The message of the error a script block ends with, '' if it works, and the type of that error.
function Get-UdpTestError {
    param([scriptblock]$Action)
    try { & $Action | Out-Null; return @{ Message = ''; Type = '' } }
    catch { return @{ Message = $_.Exception.Message; Type = $_.Exception.GetBaseException().GetType().Name } }
}

Write-Host "UDP failure tests ($($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion))" -ForegroundColor Cyan
$savedModulePath = $env:PSModulePath
$savedProgramData = $env:ProgramData
$workDir = Join-Path $env:TEMP "UDP-test-failures-$PID"
try {
    # As UDP.ps1 does: PowerShell 7's modules, inherited when it started this, do not work here.
    $env:PSModulePath = (@($env:PSModulePath -split ';' | Where-Object { $_ -like '*WindowsPowerShell*' }) + (Join-Path $PSHOME 'Modules') | Select-Object -Unique) -join ';'
    New-Item -ItemType Directory -Path (Join-Path $workDir 'ProgramData') -Force | Out-Null
    foreach ($folder in 'src\Core', 'src\Steps', 'src\UI') {
        foreach ($file in (Get-ChildItem -Path (Join-Path $root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
    }
    $config = Import-UdpConfig -Path (Join-Path $root 'config\tools.json')
    $env:ProgramData = Join-Path $workDir 'ProgramData'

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

        $bcu = $config.tools.bcu
        function Get-UdpGitHubLatestTag { param($Repo) throw 'no answer' }
        Assert-Udp ((Get-UdpBcuRelease -Tool $bcu).Sha256 -eq $bcu.githubRelease.knownGood.sha256) 'BCU: the known good version is used when GitHub does not answer'
        function Get-UdpGitHubLatestTag { param($Repo) return 'v99.0' }
        function Get-UdpGitHubLatestRelease { param($Repo) return [pscustomobject]@{ tag_name = 'v99.0'; assets = @([pscustomobject]@{ name = 'BCUninstaller_99.0_portable.7z'; digest = $digest }) } }
        $digest = 'sha256:' + ('a' * 64)
        Assert-Udp ((Get-UdpBcuRelease -Tool $bcu).Tag -eq 'v99.0') 'BCU: a newer version with a published SHA256 is used'
        $digest = $null
        Assert-Udp ((Get-UdpBcuRelease -Tool $bcu).Tag -eq $bcu.githubRelease.knownGood.tag) 'BCU: a newer version that cannot be checked is not used'
    }

    # ------------------------------------------------------------------ runs
    Test-UdpGroup 'Runs' "Win11Debloat's recommended apps" {
        $context = New-UdpTestContext
        $release = Join-Path $context.WorkDir 'w11d'
        New-Item -ItemType Directory -Path (Join-Path $release 'Config\Languages\en-US') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $release 'Win11Debloat.ps1'), 'param([switch]$Silent, [switch]$RunDefaults, [switch]$RunDefaultsLite, [switch]$RemoveApps, [string]$Apps, [string]$Language, [string]$LogPath)')
        [System.IO.File]::WriteAllText((Join-Path $release 'Config\Apps.json'), (@{ Apps = @(
                        @{ AppId = 'Test.Clock'; SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = @('Test.Manager', 'Test.OldManager'); SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = 'Test.Notes'; SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = 'Test.NotHere'; SelectedByDefault = $true; RemovalMethod = 'Appx' },
                        @{ AppId = 'Test.Store'; SelectedByDefault = $false; RemovalMethod = 'Appx' },
                        @{ AppId = 'XPTEST'; SelectedByDefault = $true; RemovalMethod = 'WinGet' }) } | ConvertTo-Json -Depth 5))
        [System.IO.File]::WriteAllText((Join-Path $release 'Config\Languages\en-US\Apps.json'), '{ "Test.Clock": { "FriendlyName": "Clock", "Description": "Alarms" }, "Test.Notes": { "FriendlyName": "Notes" }, "XPTEST": { "FriendlyName": "Copilot" } }')
        $context.Win11DebloatRelease = [pscustomobject]@{ Tag = 'test'; Root = $release; Script = (Join-Path $release 'Win11Debloat.ps1') }

        $seen = @{ Installed = @('Test.Clock', 'Vendor.Test.OldManager', 'Test.Notes', 'Test.Store'); After = @(); Arguments = @(); Output = @(); Choices = @(); Answer = 'remove'; Untick = ''; Winget = $true; Copilot = $false }
        function Get-UdpStoreAppNames { return $seen.Installed }
        function Get-UdpWingetPath { if ($seen.Winget) { return 'winget.exe' } }
        function Test-UdpWingetPackageInstalled { param($Id) return $seen.Copilot }
        function Invoke-UdpProcess {
            param($FilePath, $Label, $Lines, $WorkingDirectory, $ArgumentList)
            $seen.Arguments = $ArgumentList
            foreach ($line in $seen.Output) { [void]$Lines.Add($line) }
            $seen.Installed = $seen.After
            return 0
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
        $seen.Output = @('Removing Test.Clock', 'Removing Test.Notes', 'Removing XPTEST', 'WARNING: 3 app removal(s) failed. See output above for details.', 'WARNING: 2 feature change(s) failed. See output above for details.')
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
        $seen.Copilot = $false
        $seen.Output = @('Removing Test.Clock', 'Removing XPTEST', 'WARNING: 1 app removal(s) failed. See output above for details.')
        $seen.Installed = @('Test.Clock')
        $seen.Winget = $false
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp ($result.Status -eq 'Success' -and $result.Message -like '*could not check whether Copilot is gone*') 'Without winget, UDP says what it could not check'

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

        [System.IO.File]::WriteAllText((Join-Path $release 'Config\Apps.json'), '{ "Other": 1 }')
        $seen.Choices = @()
        $result = Invoke-UdpWin11Debloat -Context $context -Options @{ Mode = 'Defaults' }
        Assert-Udp (($seen.Arguments -contains '-RunDefaults') -and $seen.Choices.Count -eq 0) 'If its app list ever changes its format, Win11Debloat makes the choice itself, as before'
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
        Remove-Item -LiteralPath (Get-UdpStatePath)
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

        [System.IO.File]::WriteAllText($path, '{ "version": 1, "browserPol')
        Assert-Udp (@((Get-UdpState).SystemPolicies).Count -eq 0 -and (Test-Path -LiteralPath "$path.damaged")) 'A damaged state.json is kept as a copy'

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
        function Get-UdpInstalledStoreApps { if ($pc.Store) { $pc.Store } elseif (-not $pc.Silent) { throw 'the service is stopped' } }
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
        $failed = @(Update-UdpAppList -Context $context).Count
        $pc.Silent = $true
        Assert-Udp ($failed -eq 0 -and @(Update-UdpAppList -Context $context).Count -eq 0 -and (& $noted) -eq $before -and @((Read-UdpAppList).Installed | Where-Object { Test-UdpStoreApp $_ }).Count -eq 1) 'When Windows cannot list the Store apps, they do not count as uninstalled'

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
        [System.IO.File]::WriteAllText($path, '{ "version": 1, "updated": "2026-12-25T10:00:00", "remov')
        Assert-Udp (@(Update-UdpAppList -Context $context).Count -eq 0 -and (Test-Path -LiteralPath "$path.damaged") -and (Read-UdpAppList).Installed.Count -eq 4) 'A damaged list is kept as a copy and starts again'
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
            (& $app 'HKLM64\Steam App 244210' 'Some game' @{ site = 'http://help.example.com' }), (& $app 'HKLM32\Twice' 'player')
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
        Assert-Udp ((& $item 'With a website').Way.Page -eq 'https://example.com/app' -and (& $item 'With a website').Way.Method -eq 'page' -and (& $item 'With a bad address').Way.Page -eq '' -and (& $item 'Some game').Way.Page -eq 'steam://install/244210') 'For the others UDP only opens a website or Steam, never a file'
        $shown = @($items | Where-Object { $_.Known } | ForEach-Object { $_.Name })
        Assert-Udp ($shown -contains 'Calculator' -and $shown -contains 'Microsoft Edge WebView2 Runtime' -and $shown -notcontains 'Microsoft 365' -and $shown -notcontains 'OneNote' -and $shown -notcontains 'Microsoft Edge' -and $shown -notcontains 'Microsoft Store' -and $shown -notcontains 'Windows App') 'Common apps are offered too, but not the ones that are installed or on the list already'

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
        $seen = @{ Runs = @(); Codes = @{}; Programs = @(); Do = $null; Catalog = @{ 'Vendor.App_abc123' = '9VENDORAPP12' }; Text = $null }
        function Get-UdpWingetPath { return 'winget.exe' }
        function Invoke-UdpProcess {
            param($FilePath, $ArgumentList, $WorkingDirectory, $Label, $Activity, $Lines, $QuietSeconds)
            $seen.Runs += "$(Split-Path -Leaf $FilePath) $($ArgumentList -join ' ')"
            if ($seen.Do) { & $seen.Do }
            $id = [string]$ArgumentList[2]
            if ($seen.Codes.ContainsKey($id)) { return $seen.Codes[$id] }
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
        function Get-UdpInstalledStoreApps { [pscustomobject]@{ id = 'Store\Microsoft.WindowsStore_8wekyb3d8bbwe'; name = 'Store'; version = '1'; publisher = ''; package = 'Microsoft.WindowsStore' } }
        $item = {
            param($Name, $Method, $Id = '', $Extra = @{})
            $way = @{ Method = $Method; Id = $Id; Languages = @(); Family = ''; Publisher = ''; Page = ''; PageLabel = '' }
            foreach ($key in $Extra.Keys) { $way[$key] = $Extra[$key] }
            [pscustomobject]@{ Key = "Key $Name"; Ids = @("HKLM64\$Name"); Name = $Name; Label = $Name; Text = ''; After = ''; Way = $way; Known = $false }
        }
        $list = { param([string[]]$Names) Save-UdpAppList -List @{ Installed = @(); Removed = @($Names | ForEach-Object { [pscustomobject]@{ id = "HKLM64\$_"; name = $_; removed = '2026-12-21T20:15:00'; by = ''; winget = '' } }) } }
        $left = { (@((Read-UdpAppList).Removed) | ForEach-Object { $_.name }) -join ',' }

        & $list 'One', 'Two', 'Three'
        $seen.Codes['Test.Two'] = -1978334974
        $results = @(Invoke-UdpPutBack -Context $context -Items @((& $item 'One' 'winget' 'Test.One'), (& $item 'Two' 'winget' 'Test.Two'), (& $item 'Three' 'store' '' @{ Family = 'Vendor.App_abc123' })))
        Assert-Udp ((($results | ForEach-Object { $_.Status }) -join ',') -eq 'Success,Failed,Success' -and (& $left) -eq 'Two') 'One app that fails does not stop the others, and only that one stays on the list'
        Assert-Udp ($results[1].Message -eq 'Windows is installing something else. Try again in a few minutes.' -and $context.Sync.StepStates['Key Two'].Status -eq 'Failed') "The reason is said in plain words ($($results[1].Message))"
        Assert-Udp (@($seen.Runs | Where-Object { $_ -like 'winget.exe install --id 9VENDORAPP12 --exact --source msstore *' }).Count -eq 1 -and @($seen.Runs | Where-Object { $_ -like 'winget.exe install --id Test.One --exact --source winget *' }).Count -eq 1) 'Store apps come from the Store, under the ID its catalogue gives for them'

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
        $seen.Do = { $seen.Programs = @([pscustomobject]@{ id = 'HKLM64\O365HomePremRetail - en-us'; name = 'Microsoft 365 - en-us'; version = '16'; publisher = 'Microsoft Corporation'; site = $null; winget = $null }) }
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
        $result = Get-UdpTestError { Invoke-UdpInteractiveProcess -FilePath (Join-Path $context.WorkDir 'missing.exe') -Label 'Test tool' }
        Assert-Udp ($result.Message -ne '') 'A tool whose file is gone fails with a message'
    }

    # ------------------------------------------------------------------ window
    if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        if ($Part -in 'All', 'Window') { Write-Host '  skip  the window checks need Windows PowerShell started with -STA' -ForegroundColor Yellow }
    }
    else {
        Test-UdpGroup 'Window' 'The window' {
            $seen = @{ Started = 0; Online = $false; Messages = 0 }
            function Start-UdpRunner { param($Context, $Selection) $seen.Started++ }
            function Start-UdpInternetWatch { $script:Wizard.InternetWatch = @{ Shared = $shared; Shell = [System.Management.Automation.PowerShell]::Create(); Handle = @{ IsCompleted = $true } } }
            $shared = @{ Online = $false; Stop = $false }
            $press = { param($Button) $Button.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }

            # UDP starts without internet.
            $context = New-UdpTestContext
            $context.System.Internet = $false
            [void](Initialize-UdpWizard -Context $context)
            $check = Get-UdpPageControl 'bcu' 'EnableCheck'
            $edgeCheck = Get-UdpPageControl 'edge' 'EnableCheck'
            $wasOff = -not $check.IsEnabled -and -not $check.IsChecked -and -not $edgeCheck.IsEnabled -and (Get-UdpPageControl 'welcome' 'PreflightWarnings').Visibility -eq 'Visible'
            Start-UdpInternetWatch
            Update-UdpFromSync
            Assert-Udp ($wasOff -and -not $check.IsEnabled) 'Without internet the steps are switched off'
            $shared.Online = $true
            Update-UdpFromSync
            Assert-Udp ($check.IsEnabled -and $check.IsChecked -and (Get-UdpPageControl 'bcu' 'UnavailableNote').Visibility -eq 'Collapsed' -and $context.System.Internet -and $null -eq $script:Wizard.InternetWatch) 'They come back by themselves, ticked as before, once the PC is online'

            # A run that was cut off, continued while Wi-Fi is still connecting.
            $context = New-UdpTestContext
            $context.System.Internet = $false
            $shared.Online = $false
            [void](Initialize-UdpWizard -Context $context)
            Start-UdpInternetWatch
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
            $shared.Online = $true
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
            Assert-Udp ($seen.Started -eq 0 -and (Get-UdpVisiblePages)[$script:Wizard.Index].Id -eq 'summary') 'A double-click on Next does not start the run'
            $script:Wizard.PageWatch = $null
            & $press $script:Wizard.Controls.NextButton
            Assert-Udp ($seen.Started -eq 1) 'A click on Start does'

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
finally {
    $env:ProgramData = $savedProgramData
    $env:PSModulePath = $savedModulePath
    foreach ($server in $servers) {
        $server.Listener.Stop()
        try { [void]$server.Shell.BeginStop($null, $null) } catch { }
    }
    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($failures.Count -gt 0) {
    Write-Host "$($failures.Count) check(s) failed." -ForegroundColor Red
    exit 1
}
Write-Host 'All checks passed.' -ForegroundColor Green
exit 0
