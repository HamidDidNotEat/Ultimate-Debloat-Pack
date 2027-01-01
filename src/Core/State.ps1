# %ProgramData%\UDP\state.json remembers what UDP has to do or undo later:
# - browserPolicies, systemPolicies: the policies UDP has set. Only what is listed here is ever removed by
#   a revert, and only in the places UDP itself uses (Remove-UdpBrowserPolicies);
# - cleanup: tools that UDP installed for one run only and has not removed yet;
# - lastRun: the last run and how far it got (RunRecord.ps1).

function Get-UdpStatePath {
    return (Join-Path (Get-UdpDataFolder) 'state.json')
}

function Get-UdpState {
    $state = Read-UdpJsonFile -Path (Get-UdpStatePath) -Valid { param($Content) [bool]$Content.version }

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
                CreatedKeys  = @($entry.createdKeys | Where-Object { $_ } | ForEach-Object { [string]$_ })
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
    $cleanup = @()
    if ($state -and $state.cleanup) {
        foreach ($entry in @($state.cleanup)) { $cleanup += @{ Id = [string]$entry.id; Name = [string]$entry.name; Entry = [string]$entry.entry } }
    }
    $lastRun = $null
    if ($state -and $state.lastRun) { $lastRun = $state.lastRun }
    return @{ BrowserPolicies = $policies; SystemPolicies = $system; Cleanup = $cleanup; LastRun = $lastRun }
}

function Save-UdpState {
    param([Parameter(Mandatory)][hashtable]$State)

    $policies = @()
    foreach ($entry in @($State.BrowserPolicies | Where-Object { $_ })) {
        $policies += [ordered]@{
            browser      = $entry.Browser
            key          = $entry.Key
            valueName    = $entry.ValueName
            valueType    = $entry.ValueType
            extensionIds = @($entry.ExtensionIds)
            createdValue = $entry.CreatedValue
            createdKey   = $entry.CreatedKey
            createdKeys  = @($entry.CreatedKeys | Where-Object { $_ })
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
    $cleanup = @()
    foreach ($entry in @($State.Cleanup | Where-Object { $_ })) { $cleanup += [ordered]@{ id = $entry.Id; name = $entry.Name; entry = $entry.Entry } }
    $document = [ordered]@{
        version         = 1
        updated         = (Get-Date).ToString('s')
        browserPolicies = @($policies)
        systemPolicies  = @($system)
        cleanup         = @($cleanup)
        lastRun         = $State.LastRun
    }
    Write-UdpFileSafely -Path (Get-UdpStatePath) -Text (ConvertTo-Json -InputObject $document -Depth 8)
}
