# %ProgramData%\UDP\state.json remembers what UDP changed that it can undo later: browser extension
# policies and the Windows policies UDP sets (taskbar layout, default apps). Only entries listed
# here are ever removed by a revert.

function Get-UdpStatePath {
    return (Join-Path $env:ProgramData 'UDP\state.json')
}

function Get-UdpState {
    $path = Get-UdpStatePath
    $state = $null
    if (Test-Path -LiteralPath $path) {
        # Outside the "try" below on purpose: a file that is only locked must never be taken for an
        # empty one, because saving would then wipe what UDP needs to undo its policies.
        $text = Invoke-UdpFileRetry { [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) }
        try { $state = $text | ConvertFrom-Json }
        catch {
            Copy-Item -LiteralPath $path -Destination "$path.damaged" -Force -ErrorAction SilentlyContinue
            Write-UdpLog "state.json is damaged and will be recreated (a copy is kept as state.json.damaged): $($_.Exception.Message)" -Level Warning
        }
    }

    $policies = @()
    if ($state -and $state.browserPolicies) {
        foreach ($entry in @($state.browserPolicies)) {
            $policies += @{
                Browser      = [string]$entry.browser
                Key          = [string]$entry.key
                ValueName    = [string]$entry.valueName
                ValueType    = [string]$entry.valueType
                ExtensionIds = @($entry.extensionIds | ForEach-Object { [string]$_ })
                CreatedValue = [bool]$entry.createdValue
                CreatedKey   = [bool]$entry.createdKey
            }
        }
    }
    $system = @()
    if ($state -and $state.systemPolicies) {
        foreach ($entry in @($state.systemPolicies)) {
            $system += @{
                Name        = [string]$entry.name
                Key         = [string]$entry.key
                Values      = @($entry.values | ForEach-Object { [string]$_ })
                CreatedKeys = @($entry.createdKeys | Where-Object { $_ } | ForEach-Object { [string]$_ })
                File        = [string]$entry.file
                Version     = [int]$entry.version
                Browser     = [string]$entry.browser
            }
        }
    }
    $lastRun = $null
    if ($state -and $state.lastRun) { $lastRun = $state.lastRun }
    return @{ BrowserPolicies = $policies; SystemPolicies = $system; LastRun = $lastRun }
}

function Save-UdpState {
    param([Parameter(Mandatory)][hashtable]$State)

    $policies = @()
    foreach ($entry in $State.BrowserPolicies) {
        $policies += [ordered]@{
            browser      = $entry.Browser
            key          = $entry.Key
            valueName    = $entry.ValueName
            valueType    = $entry.ValueType
            extensionIds = @($entry.ExtensionIds)
            createdValue = $entry.CreatedValue
            createdKey   = $entry.CreatedKey
        }
    }
    $system = @()
    foreach ($entry in @($State.SystemPolicies | Where-Object { $_ })) {
        $system += [ordered]@{
            name        = $entry.Name
            key         = $entry.Key
            values      = @($entry.Values)
            createdKeys = @($entry.CreatedKeys | Where-Object { $_ })
            file        = $entry.File
            version     = $entry.Version
            browser     = $entry.Browser
        }
    }
    $document = [ordered]@{
        version         = 1
        updated         = (Get-Date).ToString('s')
        browserPolicies = @($policies)
        systemPolicies  = @($system)
        lastRun         = $State.LastRun
    }
    Write-UdpFileSafely -Path (Get-UdpStatePath) -Text (ConvertTo-Json -InputObject $document -Depth 8)
}
