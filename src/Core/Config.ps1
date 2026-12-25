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
# file as soon as it is closed) and tries again for a few seconds before giving up.
function Invoke-UdpFileRetry {
    param([Parameter(Mandatory)][scriptblock]$Action, [double]$Seconds = 8)
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return (& $Action) }
        catch {
            if ($watch.Elapsed.TotalSeconds -ge $Seconds) { throw }
            Start-Sleep -Milliseconds 200
        }
    }
}

# Saves a text file. It is written next to the old one and then swapped, so a restart at the wrong
# moment never leaves half a file.
function Write-UdpFileSafely {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text)
    $folder = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $new = "$Path.new"
    [System.IO.File]::WriteAllText($new, $Text, (New-Object System.Text.UTF8Encoding($false)))
    Invoke-UdpFileRetry {
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($new, $Path, [NullString]::Value) }
        else { [System.IO.File]::Move($new, $Path) }
    }
}

# Creates an empty folder for one step under %TEMP%\UDP\work. If an earlier one cannot be deleted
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
