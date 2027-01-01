# What the test files share: checks and their summary, a context with stand-ins for what UDP finds out about
# a PC, a web server that misbehaves on purpose, and a user who clicks. The test files load it first.
# Nothing in here or in the tests changes the PC: UDP's data goes to a folder of its own in %TEMP%.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
$failures = New-Object System.Collections.ArrayList
$passed = @{ Count = 0 }
$servers = New-Object System.Collections.ArrayList
$shells = New-Object System.Collections.ArrayList
$saved = @{ ModulePath = $env:PSModulePath; ProgramData = $env:ProgramData }
$workDir = Join-Path $env:TEMP "UDP-test-$([guid]::NewGuid().ToString('N').Substring(0, 12))"
# As UDP.ps1 does: PowerShell 7's modules, inherited when it started this, do not work here.
$env:PSModulePath = (@($env:PSModulePath -split ';' | Where-Object { $_ -like '*WindowsPowerShell*' }) + (Join-Path $PSHOME 'Modules') | Select-Object -Unique) -join ';'

function Assert-Udp {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { Write-Host "  ok    $Message" -ForegroundColor Green; $passed.Count++ }
    else { Write-Host "  FAIL  $Message" -ForegroundColor Red; [void]$failures.Add($Message) }
}

# One group of checks. It runs in a scope of its own, so a function defined in it stands in for UDP's
# function of the same name only there. An error that no check expects ends this group, not the others.
function Test-UdpGroup {
    param([string]$InPart, [string]$Title, [scriptblock]$Checks)
    if ($Part -ne 'All' -and $Part -ne $InPart) { return }
    Write-Host $Title
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    try { & $Checks }
    catch { Assert-Udp $false "$Title stopped at line $($_.InvocationInfo.ScriptLineNumber) of $(Split-Path -Leaf ([string]$_.InvocationInfo.ScriptName)), the checks after it did not run: $($_.Exception.Message)" }
    if ($watch.Elapsed.TotalSeconds -ge 10) { Write-Host "        ($([int]$watch.Elapsed.TotalSeconds) s)" -ForegroundColor DarkGray }
}

# The Windows language of the test: dates, numbers and capital letters work differently in some of them.
# Also for threads that UDP starts.
function Set-UdpTestCulture {
    param([string]$Name)
    if (-not $Name) { return }
    $culture = [System.Globalization.CultureInfo]::GetCultureInfo($Name)
    [System.Globalization.CultureInfo]::DefaultThreadCurrentCulture = $culture
    [System.Globalization.CultureInfo]::DefaultThreadCurrentUICulture = $culture
    [System.Threading.Thread]::CurrentThread.CurrentCulture = $culture
    [System.Threading.Thread]::CurrentThread.CurrentUICulture = $culture
}

function New-UdpTestContext {
    $folder = Join-Path $workDir ([guid]::NewGuid().ToString('N').Substring(0, 8))
    foreach ($name in 'work', 'logs') { New-Item -ItemType Directory -Path (Join-Path $folder $name) -Force | Out-Null }
    $context = @{
        Root = $root; DryRun = $false; WorkDir = (Join-Path $folder 'work'); LogDir = (Join-Path $folder 'logs'); LogFile = (Join-Path $folder 'logs\test.log')
        Sync = (New-UdpSync); Config = $config; Win11DebloatRelease = $null; Splash = $null; RunRecord = $null; RestorePoint = $null
        AppLock = (New-Object object); OwnTools = (New-Object System.Collections.ArrayList); System = (New-UdpSystem)
    }
    $context.Log = New-UdpLogWriter -Path $context.LogFile
    $known = @{
        OSCaption = 'Test'; Build = 26200; UBR = 1; EditionID = 'Professional'; IsWindows11 = $true; IsSupportedOS = $true; Architecture = 'x64'
        Internet = $true; Winget = $true; WingetVersion = 'v1.30.320'; GpuNames = @('Test'); NvidiaGpu = $false
        InstalledBrowsers = @('Mozilla Firefox'); EdgeInstalled = $true; WebView2Installed = $true; TarSupports7z = $true
    }
    foreach ($key in $known.Keys) { $context.System[$key] = $known[$key] }
    Set-UdpLogContext -Context $context
    return $context
}

function Get-UdpTestLog {
    param([Parameter(Mandatory)][hashtable]$Context)
    if (-not (Test-Path -LiteralPath $Context.LogFile)) { return '' }
    $stream = [System.IO.File]::Open($Context.LogFile, 'Open', 'Read', 'ReadWrite, Delete')
    try { return (New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)).ReadToEnd() } finally { $stream.Dispose() }
}

# UDP remembers nothing any more: no last run, no policies, no tools to remove.
function Clear-UdpTestState {
    Remove-Item -LiteralPath (Get-UdpStatePath), "$(Get-UdpStatePath).bak" -Force -ErrorAction SilentlyContinue
}

# The message of the error a script block ends with, '' if it works, and the type of that error.
function Get-UdpTestError {
    param([scriptblock]$Action)
    try { & $Action | Out-Null; return @{ Message = ''; Type = '' } }
    catch { return @{ Message = $_.Exception.Message; Type = $_.Exception.GetBaseException().GetType().Name } }
}

# A thread that plays a part in a test (a server, a user who clicks). Cleaned up at the end.
function Start-UdpTestThread {
    param([scriptblock]$Script, [object[]]$Arguments)
    $shell = [System.Management.Automation.PowerShell]::Create()
    [void]$shell.AddScript($Script.ToString())
    foreach ($argument in $Arguments) { [void]$shell.AddArgument($argument) }
    [void]$shells.Add(@{ Shell = $shell; Handle = $shell.BeginInvoke() })
    return $shell
}

# Clicks the button on the Run page as soon as there is one, as a user would.
function Start-UdpTestClick {
    param([hashtable]$Context)
    [void](Start-UdpTestThread -Arguments $Context.Sync -Script {
            param($Sync)
            for ($i = 0; $i -lt 400; $i++) {
                $activity = $Sync.Activity
                if ($activity -and $activity.Button) { $Sync.ActivityClicked = $activity.Id; return }
                Start-Sleep -Milliseconds 50
            }
        })
}

# A web server on this PC. $Answers says what it does with the first, second, ... request; the last one
# is repeated:
#   full     sends the file                       cut     sends half of it and hangs up
#   stall    sends half of it, then nothing more  silent  accepts the connection and never answers
#   damaged  sends it with one wrong byte         new     has another version of the file from now on
#   404      has no such file                     416     has nothing left to continue with
# Like the real servers it has ETags and continues a download (Range). $Files: other files, by the last part
# of their address, for a test that needs more than one. Requests: what it was asked.
function Start-UdpTestServer {
    param([string[]]$Answers, [byte[]]$Content, [byte[]]$NewContent, [hashtable]$Files = @{})
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $requests = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
    [void](Start-UdpTestThread -Arguments $listener, $Answers, $Content, $NewContent, $requests, $Files -Script {
            param($Listener, $Answers, $Content, $NewContent, $Requests, $Files)
            $open = @()
            try {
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
                        if ($request -match '^\w+ \S*/([^/ ?]+)' -and $Files[$Matches[1]]) { $body = $Files[$Matches[1]] }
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
            }
            # The listener was stopped: the test is over.
            finally { foreach ($client in $open) { $client.Close() } }
        })
    [void]$servers.Add($listener)
    return @{ Url = "http://127.0.0.1:$($listener.LocalEndpoint.Port)/file.bin"; Base = "http://127.0.0.1:$($listener.LocalEndpoint.Port)"; Requests = $requests }
}

# Before the checks: a work folder of its own, and %ProgramData% in it.
function Initialize-UdpTestFolders {
    New-Item -ItemType Directory -Path (Join-Path $workDir 'ProgramData\UDP') -Force | Out-Null
    $env:ProgramData = Join-Path $workDir 'ProgramData'
}

# After the checks, whatever happened: stops what is still running, puts everything back and says how it went.
# Returns the exit code.
function Complete-UdpTest {
    foreach ($listener in $servers) { try { $listener.Stop() } catch { } }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    foreach ($thread in $shells) {
        try {
            if (-not $thread.Handle.IsCompleted) { [void]$thread.Shell.BeginStop($null, $null) }
            while (-not $thread.Handle.IsCompleted -and $watch.Elapsed.TotalSeconds -lt 5) { Start-Sleep -Milliseconds 20 }
            if ($thread.Handle.IsCompleted) { $thread.Shell.Dispose() }
        }
        catch { }
    }
    $env:ProgramData = $saved.ProgramData
    $env:PSModulePath = $saved.ModulePath
    if (Test-Path -LiteralPath $workDir) { Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue }
    Write-Host ''
    if ($failures.Count -gt 0) {
        Write-Host "$($failures.Count) of $($failures.Count + $passed.Count) checks failed:" -ForegroundColor Red
        foreach ($message in $failures) { Write-Host "  $message" -ForegroundColor Red }
        return 1
    }
    if ($passed.Count -eq 0) { Write-Host 'No check has run.' -ForegroundColor Red; return 1 }
    Write-Host "All $($passed.Count) checks passed." -ForegroundColor Green
    return 0
}
