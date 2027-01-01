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
    $script:UdpStoppedCode  # you stopped it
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

# Where Windows' own shortcut for a Store program leads ("app execution alias"), or nothing when the file is
# not such a shortcut. Windows only shows it as numbers: a version, then texts with two bytes per letter.
function Get-UdpAliasTarget {
    param([Parameter(Mandatory)][string]$Path)
    if (-not [System.IO.File]::Exists($Path)) { return $null }
    $lines = @(& (Join-Path $env:SystemRoot 'System32\fsutil.exe') reparsepoint query $Path 2>$null)
    if ($LASTEXITCODE -ne 0 -or @($lines -match '0x8000001b').Count -eq 0) { return $null }
    $bytes = New-Object System.Collections.Generic.List[byte]
    foreach ($line in $lines) {
        if ($line -notmatch '^[0-9a-fA-F]{4,8}:\s+((?:[0-9a-fA-F]{2}\s{1,2}){1,16})') { continue }
        foreach ($number in ($Matches[1].Trim() -split '\s+')) { $bytes.Add([Convert]::ToByte($number, 16)) }
    }
    if ($bytes.Count -lt 6) { return $null }
    return @([System.Text.Encoding]::Unicode.GetString($bytes.ToArray(), 4, $bytes.Count - 4) -split "`0" | Where-Object { $_ -like '*:\*.exe' })[0]
}

# Where winget is: the program itself, in the folder that only Windows can change. Never "the first winget.exe of
# the search path", nor the shortcut in the folder of this account: any program can put something else there,
# and UDP would run it as administrator.
$script:UdpWingetPath = $null
function Get-UdpWingetPath {
    # Older than 1.4: it does not know the options that UDP needs.
    $system = $null
    if ($script:UdpLogContext) { $system = $script:UdpLogContext.System }
    if ($system -and $system.WingetTooOld) { return $null }
    if ($script:UdpWingetPath -and [System.IO.File]::Exists($script:UdpWingetPath)) { return $script:UdpWingetPath }
    $script:UdpWingetPath = $null

    $own = "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_"
    $alias = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Microsoft\WindowsApps\winget.exe'
    try {
        # Its target says which version of App Installer this account has.
        $target = [string](Get-UdpAliasTarget -Path $alias)
        if ($target -like "$own*\winget.exe" -and [System.IO.File]::Exists($target)) { $script:UdpWingetPath = $target }
    }
    catch { Write-UdpLog "winget's shortcut could not be read: $($_.Exception.Message)" -Level Detail }
    if (-not $script:UdpWingetPath) {
        # The shortcut can be switched off in Settings.
        foreach ($package in @(Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction SilentlyContinue)) {
            $exe = Join-Path ([string]$package.InstallLocation) 'winget.exe'
            if ($exe -like "$own*" -and [System.IO.File]::Exists($exe)) { $script:UdpWingetPath = $exe }
        }
    }
    # Win11Debloat and BCU call it by its name only.
    if ($script:UdpWingetPath) {
        $folder = Split-Path -Parent $script:UdpWingetPath
        if (($env:Path -split ';') -notcontains $folder) { $env:Path = "$($env:Path.TrimEnd(';'));$folder" }
    }
    return $script:UdpWingetPath
}

# "v1.30.320", or nothing when winget is missing or does not answer. winget does not answer now and then
# while another program uses it too, so one failed question must not mean "no winget".
function Get-UdpWingetVersion {
    $winget = Get-UdpWingetPath
    if (-not $winget) { return $null }
    foreach ($attempt in 1..3) {
        $text = Get-UdpProcessText -FilePath $winget -ArgumentList '--version' -TimeoutSeconds 15
        if ($text) { return ([string]$text).Trim().Split("`n")[0].Trim() }
        if ($attempt -lt 3) { Start-Sleep -Milliseconds 300 }
    }
    return $null
}

# Since 1.4 winget can be told never to ask anything (--disable-interactivity). A version UDP cannot read
# counts as new enough.
function Test-UdpWingetVersion {
    param([string]$Version)
    if ($Version -notmatch '^v?(\d+)\.(\d+)') { return $true }
    return ([int]$Matches[1] -gt 1 -or ([int]$Matches[1] -eq 1 -and [int]$Matches[2] -ge 4))
}

# Runs winget, again when it has an internal error. Returns its exit code.
function Invoke-UdpWinget {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList, [string]$Label, [int]$QuietSeconds = 420)
    foreach ($attempt in 1..3) {
        $code = Invoke-UdpProcess -FilePath $FilePath -ArgumentList $ArgumentList -Label $Label -Name 'winget' -QuietSeconds $QuietSeconds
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
        $code = Invoke-UdpProcess -FilePath $winget -ArgumentList $arguments -Label "winget install $Id" -Name "The installation of $Label" -StopText 'Stop the installation' -Activity "Installing $Label with winget. winget downloads it first, which can take a few minutes, and does not say how far it is."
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
        [void](Invoke-UdpProcess -FilePath $winget -ArgumentList @('source', 'update', '--name', $Source, '--disable-interactivity') -Label 'winget source update' -Name 'winget' -QuietSeconds 120)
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
        foreach ($folder in (Get-ChildItem -LiteralPath $root -Directory -Filter "${Id}_*" -ErrorAction SilentlyContinue)) {
            $files = @(Get-ChildItem -LiteralPath $folder.FullName -Recurse -File -Filter $Filter -ErrorAction SilentlyContinue)
            if ($files.Count -gt 0) { return $files }
        }
    }
    return @()
}

# Install folder of a classic program, read from its uninstall entry.
function Get-UdpInstallLocation {
    param([Parameter(Mandatory)][string]$DisplayNamePattern)
    foreach ($entry in @(Get-UdpUninstallEntries)) {
        if ($entry.Name -like $DisplayNamePattern -and $entry.Location) { return $entry.Location.Trim('"') }
    }
    return $null
}

# A program in one of these places below the folders for programs, or below the one of its uninstall entry. Only
# where nobody else can change it, because UDP starts it as administrator: any program can make an uninstall
# entry for this account that leads to a file of its own.
function Find-UdpInstalledExe {
    param([Parameter(Mandatory)][string]$DisplayNamePattern, [Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$ExeName)
    $places = @((Get-UdpInstallLocation -DisplayNamePattern $DisplayNamePattern))
    foreach ($base in $env:ProgramFiles, ${env:ProgramFiles(x86)}) { if ($base) { $places += Join-Path $base $Folder } }
    foreach ($place in $places) {
        if (-not $place -or -not (Test-Path -LiteralPath (Join-Path $place $ExeName))) { continue }
        if (Test-UdpProtectedFolder -Path $place) { return (Join-Path $place $ExeName) }
        Write-UdpLog "UDP does not start $(Join-Path $place $ExeName) as administrator, because other programs can change that folder." -Level Warning
    }
    return $null
}
