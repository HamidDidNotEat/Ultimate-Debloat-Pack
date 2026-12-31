# Getting a verified copy of a portable tool (ShutUp10++, Autoruns).
# Sources are tried in the order set by "preferredSource" in config/tools.json. When one fails, the
# next one is tried. A file that does not pass its signature check is deleted, never run; if no
# source gives a file that passes, the step is skipped and the reason is logged.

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
    if ($unsafe) { throw (New-Object System.Security.SecurityException("$unsafe The step is skipped for safety.")) }
    throw "Could not get a verified copy of $($tool.name) from any source."
}

function Assert-UdpSignature {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Tool
    )
    $check = Test-UdpSignature -Path $Path -ExpectedSigner $Tool.integrity.expectedSigner
    if (-not $check.Valid) {
        throw (New-Object System.Security.SecurityException("$($Tool.name) failed the signature check ($($check.Reason))."))
    }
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
                $extracted = Join-Path $folder 'extracted'
                Set-UdpStepText "Unpacking $($Tool.name)"
                Expand-Archive -LiteralPath $file -DestinationPath $extracted -Force -ErrorAction Stop
                $exe = Get-ChildItem -LiteralPath $extracted -Recurse -File -Filter $ExeName | Select-Object -First 1 -ExpandProperty FullName
                if (-not $exe) { throw "$ExeName was not found in $($Tool.direct.fileName)." }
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

    $before = Get-UdpWingetPackageState -Id $Tool.winget
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would install $($Tool.winget) with winget and use it once" -Level DryRun
        return $null
    }

    $install = Install-UdpWingetPackage -Context $Context -Id $Tool.winget -Label $Tool.name
    if (-not $install.Success) { throw "winget install failed (exit code $($install.ExitCode))." }
    if ($before -eq 'Missing') {
        # Surely not one of your programs: it comes and goes with this run.
        if ($null -ne $Context.OwnTools) { [void]$Context.OwnTools.Add("*\$($Tool.winget)_*") }
        Register-UdpCleanup -Description "Uninstall $($Tool.name) (installed by winget for this run only)" -Data @{ Id = $Tool.winget } -Action {
            param($Context, $Data)
            Uninstall-UdpWingetPackage -Context $Context -Id $Data.Id | Out-Null
        }
    }

    $candidates = @(Find-UdpWingetPortableFile -Id $Tool.winget -Filter $ExeName)
    if ($candidates.Count -eq 0) { $candidates = @(Find-UdpWingetPortableFile -Id $Tool.winget -Filter '*.exe') }
    if ($candidates.Count -eq 0) { throw "winget installed $($Tool.winget) but the program file was not found." }

    $exe = $candidates[0].FullName
    Assert-UdpSignature -Path $exe -Tool $Tool

    return $exe
}
