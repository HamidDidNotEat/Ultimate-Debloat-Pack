# What UDP has to know about this PC before the wizard opens: Windows version, internet, winget, graphics
# card, installed browsers, the account it runs with. Nothing here changes the system. It is asked on a
# background thread, every question has a time limit, and what does not answer in time is left open.

# ---------------------------------------------------------------- internet

# Is this PC connected to any network? Answers at once.
function Test-UdpNetwork {
    try { return [System.Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable() } catch { return $true }
}

# Asks two large sites at the same time; the first answer counts, also "you may not ask like this". The login
# page of a hotel's Wi-Fi does not: it cannot prove to be one of these sites.
# Not api.github.com: every question to it counts against GitHub's hourly limit.
function Test-UdpInternet {
    param([int]$Seconds = 10)
    if (-not (Test-UdpNetwork)) { return $false }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $questions = @()
    try {
        foreach ($address in 'https://github.com', 'https://www.microsoft.com') {
            $request = [System.Net.WebRequest]::Create($address)
            $request.Method = 'HEAD'
            $request.UserAgent = 'UDP'
            $request.Timeout = $Seconds * 1000
            $ask = [Delegate]::CreateDelegate([Func[System.Net.WebResponse]], $request, 'GetResponse')
            $questions += @{ Request = $request; Answer = [System.Threading.Tasks.Task[System.Net.WebResponse]]::Factory.StartNew($ask) }
        }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        while ($watch.Elapsed.TotalSeconds -lt $Seconds + 2) {
            $open = 0
            foreach ($question in $questions) {
                if (-not $question.Answer.IsCompleted) { $open++; continue }
                if (-not $question.Answer.IsFaulted) { return $true }
                $reason = $question.Answer.Exception.GetBaseException()
                if ($reason -is [System.Net.WebException] -and $reason.Response) { return $true }
            }
            if ($open -eq 0) { return $false }
            Start-Sleep -Milliseconds 50
        }
        return $false
    }
    catch { return $false }
    finally {
        foreach ($question in $questions) {
            try { if ($question.Answer.IsCompleted -and -not $question.Answer.IsFaulted) { $question.Answer.Result.Dispose() } else { $question.Request.Abort() } } catch { }
        }
    }
}

# ---------------------------------------------------------------- browsers

# Browsers register themselves under StartMenuInternet. Only one whose program is still there counts: an
# uninstaller can leave its entry behind. Each has Key (its name there), Name and Path.
function Get-UdpRegisteredBrowsers {
    $roots = @(
        'HKLM:\SOFTWARE\Clients\StartMenuInternet',
        'HKLM:\SOFTWARE\WOW6432Node\Clients\StartMenuInternet',
        'HKCU:\SOFTWARE\Clients\StartMenuInternet'
    )
    $seen = @{}
    foreach ($root in $roots) {
        foreach ($key in (Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
            $path = ''
            $command = Get-Item -LiteralPath (Join-Path $key.PSPath 'shell\open\command') -ErrorAction SilentlyContinue
            if ($command) { $path = Get-UdpCommandPath -Command ([string]$command.GetValue('')) }
            if (-not $path -or $seen[$path] -or -not (Test-Path -LiteralPath $path)) { continue }
            $seen[$path] = $true
            $display = [string]$key.GetValue('')
            if (-not $display) { $display = $key.PSChildName }
            [pscustomobject]@{ Key = $key.PSChildName; Name = $display; Path = $path }
        }
    }
}

# The program in a command line: "C:\Program Files\X\x.exe" --flag
function Get-UdpCommandPath {
    param([string]$Command)
    $text = [Environment]::ExpandEnvironmentVariables($Command).Trim()
    if ($text -match '^"([^"]+)"') { return $Matches[1] }
    if ($text -match '^(.+?\.exe)(\s|$)') { return $Matches[1] }
    return $text
}

# The names of the browsers on this PC. Edge and Internet Explorer are not counted: this answers "is there
# another one?".
function Get-UdpInstalledBrowsers {
    $names = @(Get-UdpRegisteredBrowsers | Where-Object { $_.Key -notmatch '^(Microsoft Edge|IEXPLORE\.EXE)' -and $_.Path -notmatch '\\(msedge|iexplore)\.exe$' } | ForEach-Object { $_.Name })
    # Callers wrap the result in @() so that zero or one browser still gives an array.
    return @($names | Select-Object -Unique)
}

# Paths of msedge.exe that still exist.
function Get-UdpEdgeExePaths {
    $paths = @()
    foreach ($base in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
        if (-not $base) { continue }
        $path = Join-Path $base 'Microsoft\Edge\Application\msedge.exe'
        if ((Test-Path -LiteralPath $path) -and $paths -notcontains $path) { $paths += $path }
    }
    return $paths
}

# Edge's own entry in Settings > Apps (not "Microsoft Edge WebView2 Runtime" or "Microsoft Edge Update").
function Test-UdpEdgeUninstallEntry {
    return (@(Get-UdpUninstallEntries | Where-Object { $_.Name -eq 'Microsoft Edge' }).Count -gt 0)
}

# Edge counts as installed while its uninstall entry or msedge.exe is still there.
function Test-UdpEdgeInstalled {
    return (@(Get-UdpEdgeExePaths).Count -gt 0 -or (Test-UdpEdgeUninstallEntry))
}

function Test-UdpWebView2Installed {
    foreach ($base in @(${env:ProgramFiles(x86)}, $env:ProgramFiles)) {
        if ($base -and (Test-Path -LiteralPath (Join-Path $base 'Microsoft\EdgeWebView\Application'))) {
            return $true
        }
    }
    return $false
}

# ---------------------------------------------------------------- Windows

# Windows 11 ships a tar.exe built with liblzma, which can extract .7z archives.
# The older tar.exe in Windows 10 may not, so BCU's "Run once" mode falls back to winget there.
function Test-UdpTarSupports7z {
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    if (-not (Test-Path -LiteralPath $tar)) { return $false }
    return ([string](Get-UdpProcessText -FilePath $tar -ArgumentList '--version' -TimeoutSeconds 10) -match 'liblzma')
}

# The system's own PROCESSOR_ARCHITECTURE (AMD64, ARM64 or x86), read from the registry: asking
# WMI (Win32_Processor) takes a second or more, and the process's own environment can say AMD64
# for a program emulated on an ARM PC.
function Get-UdpArchitecture {
    $environment = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name PROCESSOR_ARCHITECTURE -ErrorAction SilentlyContinue
    if ($environment -and $environment.PROCESSOR_ARCHITECTURE -eq 'ARM64') { return 'arm64' }
    if ([Environment]::Is64BitOperatingSystem) { return 'x64' }
    return 'x86'
}

# Everything about Windows itself comes from the registry: WMI is slow, and broken on some PCs.
# Supported: Windows 11, and Windows 10 from version 1809 on, which the tools and winget need too.
function Get-UdpWindowsInfo {
    $windows = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    $build = [int]$windows.CurrentBuildNumber
    # Windows 11 still calls itself Windows 10 there.
    $name = [string]$windows.ProductName
    if ($build -ge 22000) { $name = $name -replace '^Windows 10', 'Windows 11' }
    return @{
        OSCaption      = $name
        Build          = $build
        UBR            = $windows.UBR
        DisplayVersion = $windows.DisplayVersion
        EditionID      = [string]$windows.EditionID
        IsWindows11    = ($build -ge 22000)
        IsSupportedOS  = ($build -ge 17763 -and [string]$windows.InstallationType -notlike 'Server*')
    }
}

# ---------------------------------------------------------------- all of it

# What UDP assumes about something that did not answer: nothing is offered that may not work, and nobody is
# kept out.
function New-UdpSystem {
    return [hashtable]::Synchronized(@{
            OSCaption = 'Windows'; Build = [Environment]::OSVersion.Version.Build; UBR = 0; DisplayVersion = ''; EditionID = ''; IsWindows11 = $false; IsSupportedOS = $true
            Architecture = 'x64'; PSVersion = $PSVersionTable.PSVersion.ToString(); PSEdition = [string]$PSVersionTable.PSEdition
            Internet = $false; Winget = $false; WingetVersion = $null; WingetTooOld = $false; GpuNames = @(); NvidiaGpu = $false
            InstalledBrowsers = @(); EdgeInstalled = $false; WebView2Installed = $false; TarSupports7z = $false
            # Set when UDP runs with another account than the one of the person at the screen (Start.ps1).
            OtherAccount = $null
            # The questions that are still open.
            Open = @()
        })
}

# Fills $System, one question after another. One that fails is logged and does not stop the others.
function Update-UdpSystem {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$System, [string]$StartedBy)
    # The account first: without an answer, UDP would not ask whether it is the right one.
    $questions = [ordered]@{
        'the account'               = { $System.OtherAccount = Get-UdpOtherAccount -StartedBy $StartedBy }
        'the version of Windows'    = { foreach ($entry in (Get-UdpWindowsInfo).GetEnumerator()) { $System[$entry.Key] = $entry.Value }; $System.Architecture = Get-UdpArchitecture }
        'the installed browsers'    = {
            $System.InstalledBrowsers = @(Get-UdpInstalledBrowsers)
            $System.EdgeInstalled = Test-UdpEdgeInstalled
            $System.WebView2Installed = Test-UdpWebView2Installed
        }
        'the unpacking of archives' = { $System.TarSupports7z = Test-UdpTarSupports7z }
        'winget'                    = { Update-UdpSystemWinget -System $System }
        'the graphics card'         = {
            $cards = @(Get-CimInstance -ClassName Win32_VideoController -OperationTimeoutSec 10 -ErrorAction Stop)
            $System.GpuNames = @($cards | ForEach-Object { [string]$_.Name })
            $System.NvidiaGpu = @($cards | Where-Object { $_.Name -match 'NVIDIA' -or $_.AdapterCompatibility -match 'NVIDIA' }).Count -gt 0
        }
        'the internet'              = { $System.Internet = Test-UdpInternet }
    }
    $System.Open = @($questions.Keys)
    foreach ($question in @($questions.Keys)) {
        try { & $questions[$question] }
        catch { Write-UdpLog "This PC did not say anything about $($question): $($_.Exception.Message)" -Level Warning }
        $System.Open = @($System.Open | Where-Object { $_ -ne $question })
    }
}

# Also asked again later, while winget is missing (Invoke-UdpPcWatch).
function Update-UdpSystemWinget {
    param([Parameter(Mandatory)][hashtable]$System)
    $System.WingetTooOld = $false
    $version = Get-UdpWingetVersion
    $System.WingetVersion = $version
    $System.WingetTooOld = [bool]($version -and -not (Test-UdpWingetVersion -Version $version))
    $System.Winget = [bool]($version -and -not $System.WingetTooOld)
}

# Asks all of it on a background thread, while the "UDP is starting" window stays alive. After $Seconds UDP
# opens with what it knows.
function Get-UdpCheckedSystem {
    param([Parameter(Mandatory)][hashtable]$Context, [string]$StartedBy, [int]$Seconds = 40)
    $system = New-UdpSystem
    $copy = $Context.Clone()
    $copy.System = $system
    $job = Start-UdpBackground -Context $copy -Function 'Update-UdpSystem' -Parameters @{ System = $system; StartedBy = $StartedBy }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $text = ''
    while (-not $job.Shared.Done -and $watch.Elapsed.TotalSeconds -lt $Seconds) {
        $now = 'Checking this PC...'
        if ($watch.Elapsed.TotalSeconds -ge 3 -and @($system.Open).Count -gt 0) { $now = "Checking this PC: $(@($system.Open)[0])..." }
        if ($now -ne $text) { $text = $now; Set-UdpSplashText -Splash $Context.Splash -Text $text } else { Update-UdpSplash -Splash $Context.Splash }
        Start-Sleep -Milliseconds 40
    }
    if (-not $job.Shared.Done) { Write-UdpLog "These questions about this PC are still open after $Seconds seconds, so UDP goes on without the answers: $(@($system.Open) -join ', ')" -Level Warning }
    [void](Stop-UdpBackground -Job $job)
    return $system
}

# While the window is open and something is missing: Wi-Fi can need a moment after a restart, and winget can
# be installed meanwhile. $Shared.Stop ends it.
function Invoke-UdpPcWatch {
    param([Parameter(Mandatory)][hashtable]$Context, [Parameter(Mandatory)][hashtable]$Watch)
    $system = $Context.System
    while (-not $Watch.Stop -and -not ($system.Internet -and $system.Winget)) {
        if (-not $system.Internet -and (Test-UdpInternet)) { $system.Internet = $true; $Watch.News = $true }
        if (-not $system.Winget) {
            Update-UdpSystemWinget -System $system
            if ($system.Winget) { $Watch.News = $true }
        }
        $pause = 3
        # Asking for winget starts a program, and nobody installs it within seconds.
        if ($system.Internet) { $pause = 10 }
        for ($i = 0; $i -lt $pause * 5 -and -not $Watch.Stop; $i++) { Start-Sleep -Milliseconds 200 }
    }
}

# Short, readable summary for the welcome page and the log.
function Format-UdpSystemInfo {
    param([Parameter(Mandatory)][hashtable]$System)

    $windows = '{0} (build {1}.{2})' -f $System.OSCaption, $System.Build, $System.UBR
    if ($System.DisplayVersion) { $windows = '{0}, version {1}' -f $windows, $System.DisplayVersion }

    $browsers = 'none found'
    if ($System.InstalledBrowsers.Count -gt 0) { $browsers = $System.InstalledBrowsers -join ', ' }

    $winget = 'not found (UDP uses direct downloads where it can)'
    if ($System.WingetTooOld) { $winget = "$($System.WingetVersion), too old (UDP uses direct downloads where it can)" }
    elseif ($System.Winget) { $winget = $System.WingetVersion }

    $gpu = 'none detected'
    if ($System.GpuNames.Count -gt 0) { $gpu = $System.GpuNames -join ', ' }

    $lines = @(
        "Windows:            $windows",
        "Architecture:       $($System.Architecture)",
        "PowerShell:         $($System.PSVersion) ($($System.PSEdition))",
        "Internet:           $(if ($System.Internet) { 'connected' } else { 'NOT CONNECTED' })",
        "winget:             $winget",
        "Graphics:           $gpu",
        "Other browsers:     $browsers",
        "Microsoft Edge:     $(if ($System.EdgeInstalled) { 'installed' } else { 'not installed' })",
        "WebView2 Runtime:   $(if ($System.WebView2Installed) { 'installed' } else { 'not found' })"
    )
    if ($System.OtherAccount) { $lines += "Account:            $($System.OtherAccount.Own) (signed in: $($System.OtherAccount.Desktop))" }
    return ($lines -join "`r`n")
}
