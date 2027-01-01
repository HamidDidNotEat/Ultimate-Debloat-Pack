# Getting a verified copy of a portable tool (ShutUp10++, Autoruns).
# Sources are tried in the order set by "preferredSource" in config/tools.json. When one fails, the
# next one is tried. A file that does not pass its signature check is deleted, never run; if no
# source gives a file that passes, the step fails with the reason.

function Get-UdpPortableTool {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$ToolId,
        [Parameter(Mandatory)][string]$ExeName
    )

    # Prepared in the background while an earlier step ran (and checked again just now)?
    $prepared = Get-UdpPreparedTool -Context $Context -Id $ToolId
    if ($prepared) { return $prepared }

    $tool = Get-UdpToolConfig -Context $Context -Id $ToolId
    $order = @('direct', 'winget')
    if ($tool.preferredSource -eq 'winget') { $order = @('winget', 'direct') }

    $unsafe = ''
    foreach ($source in $order) {
        try {
            if ($source -eq 'direct' -and $tool.direct) {
                return Get-UdpPortableFromDirect -Context $Context -ToolId $ToolId -Tool $tool -ExeName $ExeName
            }
            if ($source -eq 'winget' -and $tool.winget) {
                if (-not (Get-UdpWingetPath)) {
                    Write-UdpLog "winget is not available, cannot use it for $($tool.name)." -Level Warning
                    continue
                }
                return Get-UdpPortableFromWinget -Context $Context -Tool $tool -ExeName $ExeName
            }
        }
        catch [System.OperationCanceledException] {
            throw
        }
        catch {
            if ($_.Exception -is [System.Security.SecurityException]) { $unsafe = $_.Exception.Message }
            Write-UdpLog "Getting $($tool.name) via $source failed: $($_.Exception.Message)" -Level Warning
        }
    }
    if ($unsafe) { throw (New-Object System.Security.SecurityException($unsafe)) }
    throw "Could not get a verified copy of $($tool.name) from any source."
}

function Assert-UdpSignature {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Tool
    )
    $check = Test-UdpSignature -Path $Path -ExpectedSigner $Tool.integrity.expectedSigner
    if (-not $check.Valid) {
        throw (New-Object System.Security.SecurityException("$($Tool.name) failed its safety check ($($check.Reason)), so it was not used."))
    }
}

# Unpacks a whole archive that was checked before.
function Expand-UdpZip {
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Destination)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    Invoke-UdpFileRetry { if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Recurse -Force -ErrorAction Stop } }
    Invoke-UdpFileRetry { [System.IO.Compression.ZipFile]::ExtractToDirectory($Zip, $Destination) }
}

# Takes one file out of a ZIP archive. Only the program itself is checked, so nothing else of the archive
# may lie next to it: a program can load what it finds in its own folder.
function Expand-UdpZipEntry {
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Destination)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = Invoke-UdpFileRetry { [System.IO.Compression.ZipFile]::OpenRead($Zip) }
    try {
        $entries = @($archive.Entries | Where-Object { $_.Name -eq $Name })
        if ($entries.Count -ne 1) { throw "$(Split-Path -Leaf $Zip) has $($entries.Count) files with the name $Name instead of one." }
        [void][System.IO.Directory]::CreateDirectory($Destination)
        $file = Join-Path $Destination $Name
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0], $file, $true)
        return $file
    }
    finally { $archive.Dispose() }
}

# The vendor's own download. What is checked is the program itself, so an archive is unpacked first.
# As in Get-UdpCheckedFile, a copy that fails is downloaded once more before it is given up.
function Get-UdpPortableFromDirect {
    param([hashtable]$Context, [string]$ToolId, $Tool, [string]$ExeName)

    foreach ($attempt in 1, 2) {
        $folder = New-UdpWorkFolder -Context $Context -Name $ToolId
        $file = Join-Path $folder $Tool.direct.fileName
        Invoke-UdpDownload -Uri $Tool.direct.url -OutFile $file -Label $Tool.name | Out-Null
        try {
            $exe = $file
            if ($Tool.direct.archive -eq 'zip') {
                Set-UdpStepText "Unpacking $($Tool.name)"
                $exe = Expand-UdpZipEntry -Zip $file -Name $ExeName -Destination (Join-Path $folder 'program')
            }
            Assert-UdpSignature -Path $exe -Tool $Tool
            return $exe
        }
        catch {
            if ($attempt -eq 2) { throw }
            Write-UdpLog "$($Tool.name) may have been damaged on the way ($($_.Exception.Message)); downloading it once more." -Level Warning
        }
    }
}

function Get-UdpPortableFromWinget {
    param([hashtable]$Context, $Tool, [string]$ExeName)

    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would install $($Tool.winget) with winget and use it once" -Level DryRun
        # Not a path: nothing is there. The dry run of a step only shows this name.
        return $ExeName
    }

    # Is it one of your programs already? winget may not know; its folder on this PC tells it too.
    $there = Get-UdpWingetPackageState -Id $Tool.winget
    if ($there -eq 'Unknown' -and @(Find-UdpWingetPortableFile -Id $Tool.winget -Filter '*.exe').Count -eq 0) { $there = 'Missing' }
    $install = Install-UdpWingetPackage -Context $Context -Id $Tool.winget -Label $Tool.name
    if (-not $install.Success) { throw "winget could not install it. $(Get-UdpWingetProblem -Code $install.ExitCode)" }
    if ($there -eq 'Missing') { Register-UdpCleanup -Context $Context -Id $Tool.winget -Name $Tool.name -Entry "*\$($Tool.winget)_*" }

    $candidates = @(Find-UdpWingetPortableFile -Id $Tool.winget -Filter $ExeName)
    if ($candidates.Count -eq 0) {
        # winget may have given it another name. Taken only when there is just one program.
        $candidates = @(Find-UdpWingetPortableFile -Id $Tool.winget -Filter '*.exe')
        if ($candidates.Count -ne 1) { throw "winget installed $($Tool.winget) but $ExeName was not found." }
    }

    # winget keeps such programs in a folder that others can write to, so UDP uses a copy of its own.
    $exe = Join-Path (New-UdpWorkFolder -Context $Context -Name 'winget-program') $candidates[0].Name
    Copy-Item -LiteralPath $candidates[0].FullName -Destination $exe -ErrorAction Stop
    Assert-UdpSignature -Path $exe -Tool $Tool
    return $exe
}
