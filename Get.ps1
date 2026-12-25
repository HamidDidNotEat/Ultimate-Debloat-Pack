# Ultimate Debloat Pack (UDP) bootstrap for the one-line start:
#
#   irm https://hamiddidnoteat.github.io/udp | iex
#
# (the short address on the website loads this file), or directly:
#
#   irm https://raw.githubusercontent.com/HamidDidNotEat/Ultimate-Debloat-Pack/main/Get.ps1 | iex
#
# It downloads the latest UDP release (UDP.zip), checks it against the SHA256SUMS file published
# with the release, extracts it to a new folder in %TEMP%\UDP and starts UDP.ps1 as administrator.
# That folder is deleted when UDP closes. Nothing else is downloaded by this script, and a file that
# does not match its published checksum is never used.

& {
    $repository = 'HamidDidNotEat/Ultimate-Debloat-Pack'   # keep in sync with "project.repository" in config/tools.json

    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # Always leads to the latest release. GitHub's API would name it too, but it only answers 60
    # requests an hour per internet address, and then UDP could not start.
    $release = "https://github.com/$repository/releases/latest/download"

    # A new folder for every start, so a second start never touches the files of an open UDP.
    $tempRoot = Join-Path $env:TEMP 'UDP'
    $folder = Join-Path $tempRoot "app-$([guid]::NewGuid().ToString('N').Substring(0, 8))"

    # Saves one file of the release and returns its path, or fails when not all of it arrived.
    # Invoke-WebRequest is not used: in Windows PowerShell it takes a download that broke off for a
    # complete one, and waits for minutes when the server has gone silent.
    $download = {
        param([string]$Name)
        $path = Join-Path $folder $Name
        $request = [System.Net.WebRequest]::Create("$release/$Name")
        $request.UserAgent = 'UDP'
        $request.Timeout = 20000
        $request.ReadWriteTimeout = 20000
        $response = $request.GetResponse()
        $file = [System.IO.File]::Create($path)
        try {
            $response.GetResponseStream().CopyTo($file)
            if ($response.ContentLength -ge 0 -and $file.Length -ne $response.ContentLength) { throw "the download of $Name broke off" }
        }
        finally { $file.Dispose(); $response.Dispose() }
        return $path
    }

    Write-Host 'Ultimate Debloat Pack (UDP)' -ForegroundColor Cyan
    try {
        # Folders left behind by a start that was cut off.
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        Get-ChildItem -LiteralPath $tempRoot -Directory |
            Where-Object { $_.Name -match '^app(-|$)' -and $_.LastWriteTime -lt (Get-Date).AddDays(-2) } |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

        foreach ($attempt in 1, 2, 3) {
            try {
                Write-Host '> Downloading the latest UDP release...'
                $expected = $null
                foreach ($line in [System.IO.File]::ReadAllLines((& $download 'SHA256SUMS'))) {
                    if ($line -match '^([0-9a-fA-F]{64})\s+\*?UDP\.zip\s*$') { $expected = $Matches[1].ToLowerInvariant() }
                }
                if (-not $expected) { throw 'SHA256SUMS does not list UDP.zip' }

                $archive = & $download 'UDP.zip'
                # SHA256 with .NET: Get-FileHash is missing when PowerShell 7 started this PowerShell.
                $sha256 = [System.Security.Cryptography.SHA256]::Create()
                $stream = [System.IO.File]::OpenRead($archive)
                try { $actual = ([System.BitConverter]::ToString($sha256.ComputeHash($stream)) -replace '-', '').ToLowerInvariant() }
                finally { $stream.Dispose(); $sha256.Dispose() }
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
        Write-Host '> SHA256 verified.'

        # .NET again: Expand-Archive is missing in the same case as Get-FileHash.
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $files = Join-Path $folder 'files'
        [System.IO.Compression.ZipFile]::ExtractToDirectory($archive, $files)
        $script = Join-Path $files 'UDP.ps1'
        if (-not (Test-Path -LiteralPath $script)) { throw 'UDP.ps1 was not found in the downloaded archive.' }

        Write-Host '> Starting UDP (accept the administrator prompt)...'
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$script`""
        Start-Process -FilePath $powershell -ArgumentList $arguments -Verb RunAs -Wait
    }
    catch {
        Write-Host "UDP could not start: $($_.Exception.Message)" -ForegroundColor Red
    }
    finally {
        if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
