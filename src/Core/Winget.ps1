# winget wrappers. winget verifies the installer hash from its manifest before installing.
# Return codes from https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md

$script:WingetCodes = @{
    # Several programs used winget at the same moment. It passes by itself: asking again is enough.
    InternalError           = -1978335231  # 0x8A150001
    NoPackagesFound         = -1978335212  # 0x8A150014
    UpdateNotApplicable     = -1978335189  # 0x8A15002B
    PackageAlreadyInstalled = -1978335135  # 0x8A150061
    RebootRequiredToFinish  = -1978334967  # 0x8A150109
    InstallAlreadyInstalled = -1978334963  # 0x8A15010D
}

# Failures that a second try cannot change.
$script:WingetFinalCodes = @(
    -1978335216  # 0x8A150010 no version for this PC
    -1978335205  # 0x8A15001B the Microsoft Store is blocked by policy
    -1978335204  # 0x8A15001C this Store app is blocked by policy
    -1978335146  # 0x8A150056 its setup does not work with administrator rights
    -1978335174  # 0x8A15003A blocked by Group Policy
    -1978334971  # 0x8A150105 disk full
    -1978334966  # 0x8A15010A needs a restart first
    -1978334964  # 0x8A15010C cancelled
    -1978334961  # 0x8A15010F blocked by the organization's policies
    -1978334957  # 0x8A150113 not supported on this system
)

function Get-UdpWingetPath {
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($winget) { return $winget.Source }
    return $null
}

# Runs winget, again when it has an internal error. Returns its exit code.
function Invoke-UdpWinget {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList, [string]$Label, [int]$QuietSeconds = 420)
    foreach ($attempt in 1..3) {
        $code = Invoke-UdpProcess -FilePath $FilePath -ArgumentList $ArgumentList -Label $Label -QuietSeconds $QuietSeconds
        if ($code -ne $script:WingetCodes.InternalError -or $attempt -eq 3) { return $code }
        # Not Wait-UdpSeconds: the cleanup needs this too, also after you stopped the run.
        Start-Sleep -Milliseconds 700
    }
}

# Is it on this PC? Installed, Missing, or Unknown when winget gives no clear answer.
function Get-UdpWingetPackageState {
    param([Parameter(Mandatory)][string]$Id)

    $winget = Get-UdpWingetPath
    if (-not $winget) { return 'Unknown' }
    $arguments = @('list', '--id', $Id, '--exact', '--accept-source-agreements', '--disable-interactivity')
    $code = Invoke-UdpWinget -FilePath $winget -ArgumentList $arguments -Label 'winget list' -QuietSeconds 90
    if ($code -eq 0) { return 'Installed' }
    if ($code -eq $script:WingetCodes.NoPackagesFound) { return 'Missing' }
    return 'Unknown'
}

# Installs a package. Returns an object with Success, AlreadyInstalled, RebootRequired and ExitCode.
# winget fails now and then for reasons that pass by themselves: a server that does not answer, a
# package list that is out of date, another installation in progress. So a failure is tried once
# more, after refreshing winget's package list.
function Install-UdpWingetPackage {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$Id,
        # Name shown in the window.
        [string]$Label = $Id,
        # msstore: the Microsoft Store.
        [ValidateSet('winget', 'msstore')][string]$Source = 'winget'
    )

    $winget = Get-UdpWingetPath
    if (-not $winget) {
        Write-UdpLog 'winget is not available.' -Level Warning
        return [pscustomobject]@{ Success = $false; AlreadyInstalled = $false; RebootRequired = $false; ExitCode = $null }
    }

    $arguments = @('install', '--id', $Id, '--exact', '--source', $Source, '--silent',
        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')

    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would run: winget $($arguments -join ' ')" -Level DryRun
        return [pscustomobject]@{ Success = $true; AlreadyInstalled = $false; RebootRequired = $false; ExitCode = 0 }
    }

    $result = $null
    Set-UdpStepText "Installing $Label"
    foreach ($attempt in 1, 2) {
        $code = Invoke-UdpProcess -FilePath $winget -ArgumentList $arguments -Label "winget install $Id" -Activity "Installing $Label with winget. winget downloads it first, which can take a few minutes."
        $already = ($code -eq $script:WingetCodes.PackageAlreadyInstalled -or
            $code -eq $script:WingetCodes.UpdateNotApplicable -or
            $code -eq $script:WingetCodes.InstallAlreadyInstalled)
        $reboot = ($code -eq $script:WingetCodes.RebootRequiredToFinish)
        $result = [pscustomobject]@{
            Success          = ($code -eq 0 -or $already -or $reboot)
            AlreadyInstalled = $already
            RebootRequired   = $reboot
            ExitCode         = $code
        }
        if ($result.Success -or $attempt -eq 2 -or $script:WingetFinalCodes -contains $code -or $Context.Sync.Aborted) { break }

        Write-UdpLog ("winget could not install $Label (code {0}, 0x{0:X8}). This often passes by itself: refreshing winget's package list and trying once more." -f $code) -Level Warning
        [void](Invoke-UdpProcess -FilePath $winget -ArgumentList @('source', 'update', '--name', $Source, '--disable-interactivity') -Label 'winget source update')
        Wait-UdpSeconds 3
    }
    return $result
}

function Uninstall-UdpWingetPackage {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$Id
    )

    $winget = Get-UdpWingetPath
    if (-not $winget) { return $false }

    $arguments = @('uninstall', '--id', $Id, '--exact', '--silent', '--accept-source-agreements', '--disable-interactivity')
    if ($Context.DryRun) {
        Write-UdpLog "[dry run] would run: winget $($arguments -join ' ')" -Level DryRun
        return $true
    }
    $code = Invoke-UdpWinget -FilePath $winget -ArgumentList $arguments -Label "winget uninstall $Id"
    return ($code -eq 0)
}

# Folder where winget unpacks portable packages (machine or user scope).
function Find-UdpWingetPortableFile {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Filter
    )
    $roots = @(
        (Join-Path $env:ProgramFiles 'WinGet\Packages'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages')
    )
    foreach ($root in $roots) {
        foreach ($folder in (Get-ChildItem -Path $root -Directory -Filter "$Id*" -ErrorAction SilentlyContinue)) {
            $files = @(Get-ChildItem -Path $folder.FullName -Recurse -File -Filter $Filter -ErrorAction SilentlyContinue)
            if ($files.Count -gt 0) { return $files }
        }
    }
    return @()
}

# Install folder of a classic program, read from its uninstall entry.
function Get-UdpInstallLocation {
    param([Parameter(Mandatory)][string]$DisplayNamePattern)
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($key in $keys) {
        $entry = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like $DisplayNamePattern -and $_.InstallLocation } |
            Select-Object -First 1
        if ($entry) { return $entry.InstallLocation.Trim('"') }
    }
    return $null
}
