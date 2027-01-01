# Loads config/tools.json, which lists every external source UDP uses for its steps, and
# config/apps.json, which lists where uninstalled apps come from (PutBack.ps1).

function Import-UdpConfig {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Configuration file not found: $Path"
    }

    $json = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    try {
        $config = $json | ConvertFrom-Json
    }
    catch {
        throw "config/tools.json is not valid JSON: $($_.Exception.Message)"
    }

    if ($config.schemaVersion -ne 1) {
        throw "config/tools.json has schemaVersion '$($config.schemaVersion)', this version of UDP expects 1."
    }

    foreach ($id in 'win11debloat', 'shutup10', 'bcu', 'browser', 'edgeRemoval', 'nvcleanstall', 'autoruns') {
        if (-not $config.tools.$id) {
            throw "config/tools.json is missing the '$id' tool entry."
        }
    }

    try { $apps = [System.IO.File]::ReadAllText((Join-Path (Split-Path -Parent $Path) 'apps.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json }
    catch { throw "config/apps.json cannot be read: $($_.Exception.Message)" }
    if ($apps.schemaVersion -ne 1) { throw "config/apps.json has schemaVersion '$($apps.schemaVersion)', this version of UDP expects 1." }
    $config | Add-Member -NotePropertyName apps -NotePropertyValue $apps

    return $config
}

function Get-UdpToolConfig {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$Id
    )
    $tool = $Context.Config.tools.$Id
    if (-not $tool) { throw "Unknown tool id '$Id' in config/tools.json." }
    return $tool
}

# Expands %ProgramFiles%-style variables used in config paths.
function Expand-UdpPath {
    param([Parameter(Mandatory)][string]$Path)
    return [Environment]::ExpandEnvironmentVariables($Path)
}

# Runs a file operation that another program can block for a moment (an antivirus reads every new
# file as soon as it is closed) and tries again for a few seconds before giving up. Everything else that
# goes wrong, such as a file that is not there, is not tried again: waiting does not change it.
function Invoke-UdpFileRetry {
    param([Parameter(Mandatory)][scriptblock]$Action, [double]$Seconds = 8)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return (& $Action) }
        catch {
            $reason = $_.Exception.GetBaseException()
            $blocked = $reason -is [System.UnauthorizedAccessException] -or ($reason -is [System.IO.IOException] -and
                $reason -isnot [System.IO.FileNotFoundException] -and $reason -isnot [System.IO.DirectoryNotFoundException] -and $reason -isnot [System.IO.PathTooLongException])
            if (-not $blocked -or $watch.Elapsed.TotalSeconds -ge $Seconds) { throw }
            Start-Sleep -Milliseconds 200
        }
    }
}

# Saves a text file. It is written next to the old one, down to the disk, and then swapped, so neither a
# restart nor a power failure leaves half a file. The file before it stays as <name>.bak (Read-UdpJsonFile).
function Write-UdpFileSafely {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $folder = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $new = "$Path.$([guid]::NewGuid().ToString('N').Substring(0, 8)).new"
    try {
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Text)
        $stream = [System.IO.File]::Create($new)
        try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        Invoke-UdpFileRetry {
            if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($new, $Path, "$Path.bak") }
            else { [System.IO.File]::Move($new, $Path) }
        }
    }
    finally { if (Test-Path -LiteralPath $new) { Remove-Item -LiteralPath $new -Force -ErrorAction SilentlyContinue } }
}

# Reads a file that Write-UdpFileSafely has saved. When it is damaged, a copy of it is kept and the version
# before it is used. $Valid says whether what is in it is complete. Returns nothing when there is no file.
function Read-UdpJsonFile {
    param([Parameter(Mandatory)][string]$Path, [scriptblock]$Valid = { $true })
    # Cut off in the middle of saving, only the version before may be left.
    foreach ($file in $Path, "$Path.bak") {
        if (-not (Test-Path -LiteralPath $file)) { continue }
        # Outside the "try" below on purpose: a file that is only locked must never be taken for a damaged
        # one, because saving would then wipe what is in it.
        $text = Invoke-UdpFileRetry { [System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8) }
        try {
            $content = $text | ConvertFrom-Json
            if (-not $content -or -not (& $Valid $content)) { throw 'it is not complete' }
            if ($file -ne $Path) { Write-UdpLog "$(Split-Path -Leaf $Path) is missing or damaged. UDP uses the version before it." -Level Warning }
            return $content
        }
        catch {
            $copy = "$Path.damaged-$(Format-UdpTime 'yyyyMMdd_HHmmss')"
            if ($file -eq $Path) { Copy-Item -LiteralPath $file -Destination $copy -Force -ErrorAction SilentlyContinue }
            Write-UdpLog "$(Split-Path -Leaf $file) is damaged (a copy is kept in $copy): $($_.Exception.Message)" -Level Warning
        }
    }
    return $null
}

# Creates an empty folder for one step in UDP's work folder. If an earlier one cannot be deleted
# (a program in it is still running), the new one gets another name: never a mix of old and new.
function New-UdpWorkFolder {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [Parameter(Mandatory)][string]$Name
    )
    $path = Join-Path $Context.WorkDir $Name
    for ($number = 2; Test-Path -LiteralPath $path; $number++) {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $path) { $path = Join-Path $Context.WorkDir "$Name-$number" }
    }
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}
