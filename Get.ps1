# Ultimate Debloat Pack (UDP) bootstrap for the one-line start:
#
#   irm https://hamiddidnoteat.github.io/udp | iex
#
# (the short address on the website loads this file), or directly:
#
#   irm https://raw.githubusercontent.com/HamidDidNotEat/Ultimate-Debloat-Pack/main/Get.ps1 | iex
#
# It downloads the latest UDP release (UDP.zip), checks it against the SHA256SUMS file published with the
# release and starts it as administrator. UDP then runs from a folder that only administrators can change,
# which is deleted when UDP closes (src\Start\Loader.ps1 in the release).
# The checksum finds a damaged or incomplete download. It comes from the same place as the file, so what it
# cannot find is a release that somebody else has published in the name of this project.

& {
    $repository = 'HamidDidNotEat/Ultimate-Debloat-Pack'   # keep in sync with "project.repository" in config/tools.json

    # Smart App Control, or a rule of a company or school. Before everything else: most commands fail then.
    if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
        Write-Host 'UDP cannot run on this PC: Windows only lets PowerShell work in a restricted mode here (Smart App Control, or a rule of a company or school).' -ForegroundColor Red
        return
    }
    if ([Environment]::OSVersion.Platform -ne 'Win32NT') { Write-Host 'UDP is made for Windows 10 and 11.' -ForegroundColor Red; return }

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # Always leads to the latest release. GitHub's API would name it too, but it only answers 60
    # requests an hour per internet address, and then UDP could not start.
    $release = "https://github.com/$repository/releases/latest/download"

    # Returns one file of the release as bytes, or fails when not all of it arrived.
    # Invoke-WebRequest is not used: in Windows PowerShell it takes a download that broke off for a
    # complete one, and waits for minutes when the server has gone silent.
    function Get-UdpReleaseFile {
        param([string]$Name)
        $request = [System.Net.WebRequest]::Create("$release/$Name")
        $request.UserAgent = 'UDP'
        $request.Timeout = 20000
        $request.ReadWriteTimeout = 20000
        $response = $request.GetResponse()
        $memory = New-Object System.IO.MemoryStream
        try {
            $stream = $response.GetResponseStream()
            $buffer = New-Object byte[] 65536
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $memory.Write($buffer, 0, $read)
                if ($watch.Elapsed.TotalMinutes -ge 5) { throw "the download of $Name is too slow" }
            }
            if ($response.ContentLength -ge 0 -and $memory.Length -ne $response.ContentLength) { throw "the download of $Name broke off" }
            return , $memory.ToArray()
        }
        finally { $memory.Dispose(); $response.Dispose() }
    }

    # Starts UDP as administrator from the bytes of its ZIP archive. The new PowerShell gets the loader (out of
    # the same bytes) and their SHA256 on its command line, where no other program can change them any more.
    # Returns nothing once UDP is starting, otherwise what went wrong, in plain words.
    # src/Core/Start.ps1 has exactly the same function, for UDP.ps1. A test compares them.
    function Start-UdpElevated {
        param([Parameter(Mandatory)][byte[]]$Zip, [string[]]$Switches, [switch]$ShowConsole)

        Add-Type -AssemblyName System.IO.Compression
        $loader = $null
        $archive = New-Object System.IO.Compression.ZipArchive((New-Object System.IO.MemoryStream(, $Zip)))
        try {
            $entry = $archive.GetEntry('src/Start/Loader.ps1')
            if ($entry) {
                $reader = New-Object System.IO.StreamReader($entry.Open())
                try { $loader = $reader.ReadToEnd() } finally { $reader.Dispose() }
            }
        }
        finally { $archive.Dispose() }
        if (-not $loader) { return 'The latest release does not fit this start command yet. Try again in a few minutes.' }
        # One line, without its comments.
        $loader = @($loader -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }) -join ' '

        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        $hash = [System.BitConverter]::ToString($sha256.ComputeHash($Zip)).Replace('-', '')
        $sha256.Dispose()

        # UDP sets this event as soon as there is something of it to see. An administrator with another account may
        # do that too.
        $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $name = "UDP-start-$([guid]::NewGuid().ToString('N'))"
        $security = New-Object System.Security.AccessControl.EventWaitHandleSecurity
        foreach ($id in $user, 'S-1-5-32-544') {
            $who = New-Object System.Security.Principal.SecurityIdentifier($id)
            $security.AddAccessRule((New-Object System.Security.AccessControl.EventWaitHandleAccessRule($who, 'FullControl', 'Allow')))
        }
        $created = $false
        $manual = [System.Threading.EventResetMode]::ManualReset
        if ($PSVersionTable.PSEdition -eq 'Core') { $signal = [System.Threading.EventWaitHandleAcl]::Create($false, $manual, $name, [ref]$created, $security) }
        else { $signal = New-Object System.Threading.EventWaitHandle($false, $manual, $name, [ref]$created, $security) }

        $folder = Join-Path ([System.IO.Path]::GetTempPath()) $name
        try {
            [void][System.IO.Directory]::CreateDirectory($folder)
            $file = Join-Path $folder 'UDP.zip'
            [System.IO.File]::WriteAllBytes($file, $Zip)
            # PowerShell ends a quoted text at curly quotes too, and a user name can have them.
            $quoted = $file -replace '([\u0027\u2018-\u201B])', '$1$1'
            $chosen = @($Switches | Where-Object { $_ } | ForEach-Object { "$_ = `$true;" }) -join ' '

            $start = New-Object System.Diagnostics.ProcessStartInfo
            $start.FileName = Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $style = '-WindowStyle Hidden '
            if ($ShowConsole) { $style = '' }
            $start.Arguments = "-NoProfile -ExecutionPolicy Bypass -STA $style-Command `$p = @{ Zip = '$quoted'; Sha256 = '$hash'; Signal = '$name'; User = '$user'; Switches = @{ $chosen } }; $loader"
            $start.UseShellExecute = $true
            $start.Verb = 'runas'
            if (-not $ShowConsole) { $start.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden }
            try { $process = [System.Diagnostics.Process]::Start($start) }
            catch {
                $reason = $_.Exception.GetBaseException()
                # 1223: "No" at the administrator prompt, or nobody answered it.
                if ($reason -is [System.ComponentModel.Win32Exception] -and $reason.NativeErrorCode -eq 1223) { return 'UDP needs administrator rights, and the question of Windows about them was not answered with Yes.' }
                return "Windows did not start it: $($reason.Message)"
            }
            while (-not $signal.WaitOne(250)) {
                $ended = $false
                try { $ended = $process.HasExited } catch { }
                if (-not $ended -or $signal.WaitOne(0)) { continue }
                $code = ''
                try { $code = " (code $($process.ExitCode))" } catch { }
                # The loader has shown its own message.
                if ($code -eq ' (code 77)') { return 'The window that has just closed said why.' }
                if ($code -eq ' (code 0)') { return }
                return "Windows PowerShell ended$code before UDP could open. Often an antivirus or a rule of a company or school stops it. Look at the messages of your antivirus, then try again."
            }
            return
        }
        finally {
            $signal.Dispose()
            if ([System.IO.Directory]::Exists($folder)) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    Write-Host 'Ultimate Debloat Pack (UDP)' -ForegroundColor Cyan
    try {
        foreach ($attempt in 1, 2, 3) {
            try {
                Write-Host '> Downloading the latest UDP release...'
                $expected = $null
                foreach ($line in ([System.Text.Encoding]::UTF8.GetString((Get-UdpReleaseFile 'SHA256SUMS')) -split '\r?\n')) {
                    if ($line -match '^([0-9a-fA-F]{64})\s+\*?UDP\.zip\s*$') { $expected = $Matches[1] }
                }
                if (-not $expected) { throw 'SHA256SUMS does not list UDP.zip' }

                $zip = Get-UdpReleaseFile 'UDP.zip'
                # SHA256 with .NET: Get-FileHash is missing when PowerShell 7 started this PowerShell.
                $sha256 = [System.Security.Cryptography.SHA256]::Create()
                $actual = [System.BitConverter]::ToString($sha256.ComputeHash($zip)).Replace('-', '')
                $sha256.Dispose()
                if ($actual -ne $expected) { throw "UDP.zip does not match its published SHA256 (expected $expected, got $actual)" }
                break
            }
            catch {
                $reason = $_.Exception.GetBaseException().Message.TrimEnd('.')
                if ($attempt -eq 3) { throw "$reason. Check your internet connection and try again in a few minutes." }
                Write-Host "  $reason; trying again" -ForegroundColor Yellow
                Start-Sleep -Seconds (3 * $attempt)
            }
        }
        Write-Host ('> Downloaded and checked ({0:N1} MB).' -f ($zip.Length / 1MB))

        Write-Host '> Starting UDP: please answer the question of Windows with Yes...'
        $problem = Start-UdpElevated -Zip $zip
        if ($problem) { throw $problem }
        Write-Host '> UDP opens in a window of its own. You can close this one.' -ForegroundColor Green
    }
    catch {
        Write-Host "UDP could not start: $($_.Exception.Message)" -ForegroundColor Red
    }
}
