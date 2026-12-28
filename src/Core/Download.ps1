# Downloads from official sources over TLS 1.2, plus helpers for GitHub releases.
# Invoke-WebRequest is not used for files: in Windows PowerShell 5.1 it takes a download that broke
# off in the middle for a complete one, and waits forever for a server that has gone silent. Here a
# file is complete only when every byte the server announced has arrived, a silent or broken
# connection is picked up where it stopped, and the window shows how far the download is.

function Initialize-UdpNetwork {
    # Windows PowerShell 5.1 may default to older protocols; make sure TLS 1.2 is enabled.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    # .NET allows two connections per server by default. A step and the background preparation can
    # both download from the same one, and must not wait for each other.
    if ([Net.ServicePointManager]::DefaultConnectionLimit -lt 10) { [Net.ServicePointManager]::DefaultConnectionLimit = 10 }
}

# The HTTP status code behind an error, or 0 when the server did not answer at all.
function Get-UdpHttpStatus {
    param($Exception)
    while ($Exception) {
        if ($Exception -is [System.Net.WebException] -and $Exception.Response) { return [int]$Exception.Response.StatusCode }
        $Exception = $Exception.InnerException
    }
    return 0
}

# "43 of 100 MB (2.1 MB/s)", the same in every Windows language.
function Format-UdpDownloadProgress {
    param([long]$Received, [long]$Total, [double]$BytesPerSecond, [bool]$Silent)
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $format = '{0:0}'
    if ([math]::Max($Received, $Total) -lt 10MB) { $format = '{0:0.0}' }
    $text = [string]::Format($invariant, $format, $Received / 1MB)
    if ($Total -gt 0) { $text += ' of ' + [string]::Format($invariant, $format, $Total / 1MB) }
    $text += ' MB'
    if ($Silent) { return "$text (waiting for the server)" }
    if ($BytesPerSecond -gt 0) { $text += [string]::Format($invariant, ' ({0:0.0} MB/s)', $BytesPerSecond / 1MB) }
    return $text
}

# One try. Continues after the bytes already in $Path if the server still has the same file (its
# ETag and size, kept in $State). Returns when the file is complete, throws the reason otherwise.
function Receive-UdpFile {
    param([string]$Uri, [string]$Path, [hashtable]$State, [string]$Label, [int]$SilenceSeconds)

    $have = [long]0
    if ($State.Tag) { $have = Get-UdpFileLength -Path $Path }

    $request = [System.Net.WebRequest]::Create($Uri)
    $request.UserAgent = 'UDP'
    $request.ReadWriteTimeout = $SilenceSeconds * 1000
    if ($have -gt 0) { $request.AddRange($have) }

    $response = $null
    $file = $null
    $copy = $null
    $complete = $false
    try {
        # Asked on another thread, because the wait must notice a skip, a stop or a silent server. Not
        # GetResponseAsync: it still looks up the address and connects on this thread.
        $ask = [Delegate]::CreateDelegate([Func[System.Net.WebResponse]], $request, 'GetResponse')
        $answer = [System.Threading.Tasks.Task[System.Net.WebResponse]]::Factory.StartNew($ask)
        $silent = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not $answer.IsCompleted) {
            Assert-UdpNotStopped
            if ($silent.Elapsed.TotalSeconds -ge $SilenceSeconds) { throw "the server did not answer for $SilenceSeconds seconds" }
            if ($silent.Elapsed.TotalSeconds -ge 1) { Set-UdpActivity -Text "Downloading ${Label}: waiting for the server" -Button "Skip $Label" }
            Start-Sleep -Milliseconds 50
        }
        if ($answer.IsFaulted) { throw $answer.Exception.GetBaseException() }
        $response = $answer.Result
        if ($Uri -like 'https:*' -and $response.ResponseUri.Scheme -ne 'https') { throw 'the server led to an unencrypted address' }

        $resumed = $false
        if ([int]$response.StatusCode -eq 206) {
            $sameFile = [string]$response.Headers['Content-Range'] -match '^bytes (\d+)-\d+/(\d+)$' -and
                [long]$Matches[1] -eq $have -and [long]$Matches[2] -eq $State.Total -and $response.Headers['ETag'] -eq $State.Tag
            if (-not $sameFile) {
                $State.Tag = $null
                throw 'the file on the server has changed; starting over'
            }
            $resumed = $true
        }
        else {
            $have = [long]0
            $State.Total = [long]$response.ContentLength
            $State.Tag = $response.Headers['ETag']
        }

        $mode = [System.IO.FileMode]::Create
        if ($resumed) { $mode = [System.IO.FileMode]::Append }
        $file = New-Object System.IO.FileStream($Path, $mode, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        $copy = $response.GetResponseStream().CopyToAsync($file, 131072)

        # .NET copies on its own; this loop only watches how far it is.
        $seen = $have
        $silent.Restart()
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $mark = @{ Time = 0.0; Bytes = $have; Speed = 0.0 }
        while (-not $copy.IsCompleted) {
            Assert-UdpNotStopped
            $now = [long]$file.Position
            if ($now -ne $seen) { $seen = $now; $silent.Restart() }
            elseif ($silent.Elapsed.TotalSeconds -ge $SilenceSeconds) { throw "the server stopped sending for $SilenceSeconds seconds" }

            $time = $watch.Elapsed.TotalSeconds
            if ($time - $mark.Time -ge 2) {
                $mark.Speed = ($now - $mark.Bytes) / ($time - $mark.Time)
                $mark.Time = $time
                $mark.Bytes = $now
            }
            # Short downloads finish before there is anything to show.
            if ($time -ge 1 -or $resumed) {
                $percent = -1
                if ($State.Total -gt 0) { $percent = [int][math]::Floor(100 * $now / $State.Total) }
                $progress = Format-UdpDownloadProgress -Received $now -Total $State.Total -BytesPerSecond $mark.Speed -Silent ($silent.Elapsed.TotalSeconds -ge 5)
                Set-UdpActivity -Text "Downloading ${Label}: $progress" -Percent $percent -Button "Skip $Label"
            }
            Start-Sleep -Milliseconds 100
        }
        if ($copy.IsFaulted) { throw $copy.Exception.GetBaseException() }

        $file.Flush()
        $received = [long]$file.Length
        if ($State.Total -gt 0 -and $received -ne $State.Total) {
            throw "the connection closed after $(Format-UdpDownloadProgress -Received $received -Total $State.Total)"
        }
        $complete = $true
    }
    finally {
        # A connection that is given up is cut, so it does not count against .NET's limit per server.
        if (-not $complete) { $request.Abort() }
        if ($copy -and -not $copy.IsCompleted) { [void][System.Threading.Tasks.Task]::WaitAny([System.Threading.Tasks.Task[]]@($copy), 3000) }
        if ($file) { $file.Dispose() }
        if ($response) { $response.Dispose() }
    }
}

# Downloads a file completely, or throws. $Retries counts tries in a row that got nowhere: a slow or
# shaky connection that keeps making progress is not given up.
function Invoke-UdpDownload {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$OutFile,
        [int]$Retries = 4,
        # Name shown in the window; the file name if not given.
        [string]$Label,
        # How long the server may stay silent before the next try.
        [int]$SilenceSeconds = 30
    )

    Initialize-UdpNetwork
    if (-not $Label) { $Label = Split-Path -Leaf $OutFile }
    Write-UdpLog "Downloading $Uri" -Level Detail

    # Kept under another name until it is complete, so a part is never taken for the whole file.
    $part = "$OutFile.part"
    foreach ($old in $part, $OutFile) { if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force } }
    $state = @{ Total = [long]-1; Tag = $null }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $complete = $false
    $failures = 0
    $tries = 0
    Start-UdpActivity
    Set-UdpStepText "Downloading $Label"
    try {
        while (-not $complete) {
            $tries++
            $before = Get-UdpFileLength -Path $part
            try {
                Receive-UdpFile -Uri $Uri -Path $part -State $state -Label $Label -SilenceSeconds $SilenceSeconds
                $complete = $true
            }
            catch [System.OperationCanceledException] {
                throw
            }
            catch {
                $reason = $_.Exception.Message
                $after = Get-UdpFileLength -Path $part
                $failures++
                if ($state.Tag -and $after - $before -ge 1MB) { $failures = 1 }
                # The server answered that it will not give this file: one more try is enough.
                if ((Get-UdpHttpStatus $_.Exception) -in 401, 403, 404, 410) { $failures = $Retries - [int]($tries -eq 1) }
                if ($failures -ge $Retries -or $tries -ge 25) { throw "Download failed: $Uri ($reason)" }
                # Nothing to continue: the server has a smaller file now. The next try starts over.
                if ((Get-UdpHttpStatus $_.Exception) -eq 416) { $state.Tag = $null }

                $next = 'trying again'
                if ($state.Tag -and $after -gt 0) { $next = "continuing from $(Format-UdpDownloadProgress -Received $after -Total $state.Total)" }
                Write-UdpLog "Download of $Label stopped: $reason; $next" -Level Warning
                Wait-UdpSeconds (2 * $failures)
            }
        }
        Invoke-UdpFileRetry { [System.IO.File]::Move($part, $OutFile) }
    }
    finally {
        Stop-UdpActivity
        if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
    }
    $file = Get-Item -LiteralPath $OutFile
    $size = ($file.Length / 1MB).ToString('N1', [System.Globalization.CultureInfo]::InvariantCulture)
    Write-UdpLog "Downloaded $($file.Name) ($size MB in $(Format-UdpDuration $watch.Elapsed))" -Level Detail
    return $file
}

function Get-UdpFileLength {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return [long]0 }
    return [long](Get-Item -LiteralPath $Path).Length
}

# The tag of a repository's latest release, read from where github.com/<repo>/releases/latest leads.
# GitHub's API would tell it too, but it only answers 60 requests an hour per internet address,
# which everyone behind the same router, VPN or provider shares.
function Get-UdpGitHubLatestTag {
    param([Parameter(Mandatory)][string]$Repo)

    Initialize-UdpNetwork
    Write-UdpLog "Looking up the latest release of $Repo" -Level Detail
    $lastError = ''
    foreach ($wait in 0, 3, 8) {
        Wait-UdpSeconds $wait
        $response = $null
        try {
            $request = [System.Net.WebRequest]::Create("https://github.com/$Repo/releases/latest")
            $request.Method = 'HEAD'
            $request.UserAgent = 'UDP'
            $request.AllowAutoRedirect = $false
            $request.Timeout = 20000
            $response = $request.GetResponse()
            if ([string]$response.Headers['Location'] -match '/releases/tag/([^/?#]+)$') { return [Uri]::UnescapeDataString($Matches[1]) }
            $lastError = 'GitHub did not say which release is the latest'
        }
        catch { $lastError = $_.Exception.Message }
        finally { if ($response) { $response.Dispose() } }
        Write-UdpLog "Looking up the latest release of $Repo did not work: $lastError" -Level Warning
    }
    throw "Could not find the latest release of $Repo on GitHub ($lastError)."
}

# The address of one file of a release.
function Get-UdpGitHubFileUrl {
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$Name)
    return "https://github.com/$Repo/releases/download/$([Uri]::EscapeDataString($Tag))/$([Uri]::EscapeDataString($Name))"
}

# The latest release as GitHub's API describes it, with the SHA256 digest of every file. Only asked
# when nothing else gives that digest (see Get-UdpGitHubLatestTag for the API's limit).
function Get-UdpGitHubLatestRelease {
    param([Parameter(Mandatory)][string]$Repo)

    Initialize-UdpNetwork
    $uri = "https://api.github.com/repos/$Repo/releases/latest"
    Write-UdpLog "Asking GitHub's API about the latest release of $Repo" -Level Detail
    $headers = @{ 'User-Agent' = 'UDP'; 'Accept' = 'application/vnd.github+json' }
    $lastError = ''
    foreach ($wait in 0, 3, 8) {
        Wait-UdpSeconds $wait
        try { return Invoke-RestMethod -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop }
        catch {
            $lastError = $_.Exception.Message
            # Over the hourly limit: asking again now cannot help.
            if ((Get-UdpHttpStatus $_.Exception) -in 403, 429) { break }
        }
    }
    throw "GitHub's API did not describe the latest release of $Repo ($lastError)."
}

# Finds one asset of a release, by exact name or by wildcard pattern.
function Get-UdpGitHubAsset {
    param(
        [Parameter(Mandatory)]$Release,
        [string]$Name,
        [string]$Pattern
    )
    $assets = @($Release.assets)
    if ($Name) { $match = @($assets | Where-Object { $_.name -ceq $Name }) }
    else { $match = @($assets | Where-Object { $_.name -like $Pattern }) }

    if ($match.Count -eq 0) {
        throw "Release $($Release.tag_name) has no asset matching '$Name$Pattern'."
    }
    return $match[0]
}

# GitHub publishes a SHA256 digest for every release asset ("sha256:<hex>").
function Get-UdpGitHubAssetSha256 {
    param([Parameter(Mandatory)]$Asset)
    if ($Asset.digest -and $Asset.digest -match '^sha256:([0-9a-fA-F]{64})$') {
        return $Matches[1].ToLowerInvariant()
    }
    return $null
}

# Reads the expected hash of one file from a SHA256SUMS text ("<64 hex>  <file name>" per line).
function Get-UdpHashFromSums {
    param(
        [Parameter(Mandatory)][string]$SumsText,
        [Parameter(Mandatory)][string]$FileName
    )
    foreach ($line in ($SumsText -split "`r?`n")) {
        if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$' -and $Matches[2] -ceq $FileName) {
            return $Matches[1].ToLowerInvariant()
        }
    }
    return $null
}
