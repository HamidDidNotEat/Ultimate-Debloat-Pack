# Integrity checks for everything UDP downloads: SHA256 hashes and Authenticode signatures.

# SHA256 of a file as lowercase hex, computed with .NET directly. Get-FileHash is not used on
# purpose: in Windows PowerShell 5.1 it is a script function of a module, and it is missing when
# that PowerShell was started from PowerShell 7 and inherited its module folders.
function Get-UdpFileSha256 {
    param([Parameter(Mandatory)][string]$Path)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    $stream = Invoke-UdpFileRetry { [System.IO.File]::OpenRead($Path) }
    try {
        return ([System.BitConverter]::ToString($sha256.ComputeHash($stream)) -replace '-', '').ToLowerInvariant()
    }
    finally {
        $stream.Dispose()
        $sha256.Dispose()
    }
}

# SHA256 of every file in a folder and its subfolders, keyed by relative path. Taken when a tool is
# prepared ahead of time (see Prepare.ps1) and compared again right before it runs.
function Get-UdpFolderManifest {
    param([Parameter(Mandatory)][string]$Folder)
    $base = [System.IO.Path]::GetFullPath($Folder).TrimEnd('\') + '\'
    $manifest = @{}
    foreach ($file in (Get-ChildItem -LiteralPath $Folder -Recurse -File -Force)) {
        $manifest[$file.FullName.Substring($base.Length)] = Get-UdpFileSha256 -Path $file.FullName
    }
    return $manifest
}

# True when the folder holds exactly the files of the manifest, unchanged: none modified, removed
# or added (an added DLL next to a program could be loaded by it).
function Test-UdpFolderManifest {
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][hashtable]$Manifest)
    if (-not (Test-Path -LiteralPath $Folder)) { return $false }
    $current = Get-UdpFolderManifest -Folder $Folder
    if ($current.Count -ne $Manifest.Count) { return $false }
    foreach ($key in $Manifest.Keys) {
        if ($current[$key] -ne $Manifest[$key]) { return $false }
    }
    return $true
}

function Test-UdpFileHash {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$ExpectedSha256
    )
    $actual = Get-UdpFileSha256 -Path $Path
    $ok = ($actual -eq $ExpectedSha256.ToLowerInvariant())
    if ($ok) {
        Write-UdpLog "SHA256 OK for $(Split-Path -Leaf $Path) ($actual)" -Level Detail
    }
    else {
        Write-UdpLog "SHA256 MISMATCH for $(Split-Path -Leaf $Path): expected $ExpectedSha256, got $actual" -Level Error
    }
    return $ok
}

# Returns the organisation (O=) part of a certificate subject, handling quoted values
# such as O="Brave Software, Inc.".
function Get-UdpSubjectOrganization {
    param([string]$Subject)
    if ($Subject -match '(?:^|,\s*)O=(?:"([^"]*)"|([^,]*))') {
        if ($Matches[1]) { return $Matches[1].Trim() }
        return $Matches[2].Trim()
    }
    return $null
}

# Checks that a file has a valid Authenticode signature from the expected publisher.
# Returns an object with Valid, Signer and Reason so the caller can log why a file was rejected.
function Test-UdpSignature {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$ExpectedSigner
    )

    $name = Split-Path -Leaf $Path
    if (-not (Test-Path -LiteralPath $Path)) {
        $reason = 'the file is gone; an antivirus may have taken it away'
        Write-UdpLog "Signature check FAILED for ${name}: $reason" -Level Error
        return [pscustomobject]@{ Valid = $false; Signer = $null; Reason = $reason }
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop

    if ($signature.Status -ne 'Valid') {
        $reason = "signature status is '$($signature.Status)'"
        if ($signature.StatusMessage) { $reason = "$reason ($($signature.StatusMessage))" }
        Write-UdpLog "Signature check FAILED for ${name}: $reason" -Level Error
        return [pscustomobject]@{ Valid = $false; Signer = $null; Reason = $reason }
    }

    $certificate = $signature.SignerCertificate
    $commonName = $certificate.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false)
    $organization = Get-UdpSubjectOrganization -Subject $certificate.Subject

    if ($commonName -eq $ExpectedSigner -or $organization -eq $ExpectedSigner) {
        Write-UdpLog "Signature OK for ${name}: signed by '$commonName'" -Level Detail
        return [pscustomobject]@{ Valid = $true; Signer = $commonName; Reason = $null }
    }

    $reason = "signed by '$commonName', expected '$ExpectedSigner'"
    Write-UdpLog "Signature check FAILED for ${name}: $reason" -Level Error
    return [pscustomobject]@{ Valid = $false; Signer = $commonName; Reason = $reason }
}

# Downloads a file and checks it, by its SHA256 or by the signature of its publisher. A file that
# fails is deleted and downloaded once more from the start, because it may only have been damaged on
# the way. After a second failure a SecurityException is thrown and the file is never used.
function Get-UdpCheckedFile {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$OutFile,
        [Parameter(Mandatory)][string]$Label,
        [string]$Sha256,
        [string]$Signer
    )
    if (-not $Sha256 -and -not $Signer) { throw "There is nothing to check $Label against." }

    $reason = ''
    foreach ($attempt in 1, 2) {
        $file = Invoke-UdpDownload -Uri $Uri -OutFile $OutFile -Label $Label
        if ($Sha256) {
            $valid = Test-UdpFileHash -Path $OutFile -ExpectedSha256 $Sha256
            $reason = 'it does not match the expected SHA256'
        }
        else {
            $check = Test-UdpSignature -Path $OutFile -ExpectedSigner $Signer
            $valid = $check.Valid
            $reason = $check.Reason
        }
        if ($valid) { return $file }

        Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue
        if ($attempt -eq 1) { Write-UdpLog "$Label may have been damaged on the way; downloading it once more." -Level Warning }
    }
    throw (New-Object System.Security.SecurityException("$Label failed its safety check twice ($reason), so it was not used."))
}
