# The steps UDP can run, in execution order. Each step file provides three functions:
#   Available: Test-...    -> @{ Available = $true/$false; Reason = '...' }
#   Plan:      Get-...Plan -> lines describing what will happen (summary page and dry run)
#   Invoke:    Invoke-...  -> a UDP.StepResult: Success, Partial (something in it did not work), Skipped
#              (you wanted that, or there was nothing to do) or Failed. An exception counts as Failed, also
#              the one for a file that did not pass its safety check.
# Uninstalls: programs or apps can go in this step. They are noted for "Put apps back" (Apps.ps1).

function Get-UdpStepCatalog {
    return @(
        [pscustomobject]@{ Id = 'win11debloat'; Order = 10; Name = 'Win11Debloat'; Uninstalls = $true
            Available = 'Test-UdpWin11DebloatAvailable'; Plan = 'Get-UdpWin11DebloatPlan'; Invoke = 'Invoke-UdpWin11Debloat' }
        [pscustomobject]@{ Id = 'shutup10'; Order = 20; Name = 'O&O ShutUp10++'; Uninstalls = $false
            Available = 'Test-UdpShutUp10Available'; Plan = 'Get-UdpShutUp10Plan'; Invoke = 'Invoke-UdpShutUp10' }
        [pscustomobject]@{ Id = 'bcu'; Order = 30; Name = 'Bulk Crap Uninstaller'; Uninstalls = $true
            Available = 'Test-UdpBcuAvailable'; Plan = 'Get-UdpBcuPlan'; Invoke = 'Invoke-UdpBcu' }
        [pscustomobject]@{ Id = 'browser'; Order = 40; Name = 'Alternative browser'; Uninstalls = $false
            Available = 'Test-UdpBrowserAvailable'; Plan = 'Get-UdpBrowserPlan'; Invoke = 'Invoke-UdpBrowser' }
        [pscustomobject]@{ Id = 'edge'; Order = 50; Name = 'Edge removal'; Uninstalls = $true
            Available = 'Test-UdpEdgeRemovalAvailable'; Plan = 'Get-UdpEdgeRemovalPlan'; Invoke = 'Invoke-UdpEdgeRemoval' }
        [pscustomobject]@{ Id = 'nvcleanstall'; Order = 60; Name = 'NVCleanstall'; Uninstalls = $true
            Available = 'Test-UdpNVCleanstallAvailable'; Plan = 'Get-UdpNVCleanstallPlan'; Invoke = 'Invoke-UdpNVCleanstall' }
        [pscustomobject]@{ Id = 'autoruns'; Order = 70; Name = 'Autoruns'; Uninstalls = $false
            Available = 'Test-UdpAutorunsAvailable'; Plan = 'Get-UdpAutorunsPlan'; Invoke = 'Invoke-UdpAutoruns' }
    )
}

function New-UdpAvailability {
    param([bool]$Available, [string]$Reason = '')
    return @{ Available = $Available; Reason = $Reason }
}
