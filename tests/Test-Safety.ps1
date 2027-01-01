<#
.SYNOPSIS
    Checks the parts of UDP that could do harm: how it starts as administrator, who may change its folders,
    signatures, ending programs, the policies it sets and takes back, creating restore points, removing Edge,
    and what it tells you at the end.

.DESCRIPTION
    Runs UDP's real functions with stand-ins for everything that would change the PC. Files go to a folder of
    its own in %TEMP%, policies to a key of its own in HKCU\Software; both are deleted at the end. It needs
    neither internet nor administrator rights, and nothing of UDP itself is started.

    Run with Windows PowerShell 5.1:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File tests\Test-Safety.ps1
    -Part runs one group only; the groups do not depend on each other and can run side by side. Start also
    runs in PowerShell 7, because people type the start command there too.
    -Culture runs them as on a Windows in another language, for example tr-TR or th-TH.
#>
param([ValidateSet('All', 'Start', 'Files', 'Programs', 'Policies', 'Steps', 'Runs', 'Window')][string]$Part = 'All', [string]$Culture)

. (Join-Path $PSScriptRoot 'Common.ps1')
Set-UdpTestCulture -Name $Culture

Write-Host "UDP safety tests ($($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion), $([System.Globalization.CultureInfo]::CurrentCulture.Name))" -ForegroundColor Cyan
$testKey = "HKCU:\Software\UDP-test-$([guid]::NewGuid().ToString('N').Substring(0, 12))"
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
try {
    Initialize-UdpTestFolders
    foreach ($folder in 'src\Core', 'src\Steps', 'src\UI') {
        foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $root $folder) -Filter '*.ps1' | Sort-Object Name)) { . $file.FullName }
    }
    $config = Import-UdpConfig -Path (Join-Path $root 'config\tools.json')
    # Messages and questions of UDP's windows never open a real window here. A test that expects one answers it.
    $said = New-Object System.Collections.ArrayList
    $answers = New-Object System.Collections.Queue
    function Show-UdpMessage { param($Text, $Icon) [void]$said.Add($Text) }
    function Request-UdpYesNo { param($Text, $Icon, $Default, $Owner) [void]$said.Add($Text); if ($answers.Count -eq 0) { throw "Nobody answers: $Text" } return $answers.Dequeue() }
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value

    # ------------------------------------------------------------------ start
    Test-UdpGroup 'Start' 'Starting as administrator' {
        # A temporary folder of its own, so nothing else that runs on this PC counts.
        $temp = @{ TEMP = $env:TEMP; TMP = $env:TMP }
        $env:TEMP = $env:TMP = Join-Path $workDir "Te'mp"
        New-Item -ItemType Directory -Path $env:TEMP -Force | Out-Null
        $loaderFile = Join-Path $root 'src\Start\Loader.ps1'
        $lines = @([System.IO.File]::ReadAllLines($loaderFile) | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') })
        $bad = @($lines | Where-Object { $_ -match '"' -or $_ -match '\s#\s' -or $_ -notmatch '[;{}]$' })
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseInput(($lines -join ' '), [ref]$null, [ref]$errors)
        Assert-Udp ($bad.Count -eq 0 -and $errors.Count -eq 0) "The loader fits on one line of a command ($($bad -join ' / ')$(@($errors | ForEach-Object { $_.Message }) -join '; '))"

        $functionText = {
            param($File, $Name)
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root $File), [ref]$null, [ref]$null)
            $found = @($ast.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $Name }, $true))
            return (($found[0].Extent.Text -split '\r?\n' | ForEach-Object { $_.Trim() }) -join "`n")
        }
        $one = & $functionText 'Get.ps1' 'Start-UdpElevated'
        Assert-Udp ($one.Length -gt 2000 -and $one -ceq (& $functionText 'src\Core\Start.ps1' 'Start-UdpElevated')) 'Get.ps1 and UDP.ps1 start UDP in exactly the same way'

        # The real thing, with three stand-ins: no administrator prompt, this user instead of the administrators,
        # and a folder of this test instead of %ProgramData%. Names with the signs that end a text in PowerShell.
        $data = Join-Path $workDir "Pro'gram Data $([char]0x2019)"
        New-Item -ItemType Directory -Path $data -Force | Out-Null
        $quoted = $data -replace '([\u0027\u2019])', '$1$1'
        $message = Join-Path $workDir 'loader-message.txt'
        $loader = [System.IO.File]::ReadAllText($loaderFile).Replace('O:BAD:P', "D:P(A;OICI;FA;;;$me)").Replace("[Environment]::GetFolderPath('CommonApplicationData')", "'$quoted'").Replace(
            "[void][System.Windows.MessageBox]::Show(`$text, 'UDP', 'OK', 'Error');", "[System.IO.File]::WriteAllText('$message', `$text);")
        $fake = Join-Path $workDir 'fake-udp'
        foreach ($folder in 'src\Start', 'ui', 'config') { New-Item -ItemType Directory -Path (Join-Path $fake $folder) -Force | Out-Null }
        $ran = Join-Path $workDir 'ran.txt'
        [System.IO.File]::WriteAllText((Join-Path $fake 'UDP.ps1'), @'
param([switch]$DryRun, [switch]$RevertBrowserPolicies, [switch]$AfterRestart, [string]$StartedBy, [string]$Signal)
# Stopped while it was still loading.
if ($RevertBrowserPolicies) { exit 9 }
$event = [System.Threading.EventWaitHandle]::OpenExisting($Signal)
[void]$event.Set()
# A thread that Windows never lets go, as with a question that it does not answer.
$space = [runspacefactory]::CreateRunspace()
$space.Open()
$shell = [powershell]::Create()
$shell.Runspace = $space
[void]$shell.AddScript('[System.Threading.Thread]::Sleep(60000)').BeginInvoke()
[System.IO.File]::WriteAllText('OUTPUT', "$PSScriptRoot|$DryRun|$RevertBrowserPolicies|$AfterRestart|$StartedBy|$([System.Threading.Thread]::CurrentThread.ApartmentState)|$PID")
exit 5
'@.Replace('OUTPUT', $ran))
        $pack = { param($Loader) $file = Join-Path $fake 'src\Start\Loader.ps1'; if ($Loader) { [System.IO.File]::WriteAllText($file, $Loader, [System.Text.Encoding]::Unicode) } elseif (Test-Path $file) { Remove-Item $file }; return , (Get-UdpOwnZip -Root $fake) }
        . ([scriptblock]::Create((& $functionText 'src\Core\Start.ps1' 'Start-UdpElevated').Replace("`$start.Verb = 'runas'", "`$start.Verb = ''")))
        $wait = { param($File) for ($i = 0; $i -lt 100 -and -not (Test-Path -LiteralPath $File); $i++) { Start-Sleep -Milliseconds 100 } Start-Sleep -Milliseconds 400 }
        $left = { @(Get-ChildItem -LiteralPath $data).Count + @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter 'UDP-start-*').Count }

        $problem = Start-UdpElevated -Zip (& $pack $loader) -Switches 'DryRun', 'AfterRestart'
        & $wait $ran
        $parts = @([System.IO.File]::ReadAllText($ran) -split '\|')
        # Only the end of the path: %TEMP% can have a short name (RUNNER~1), which PowerShell writes out.
        $end = [System.Management.Automation.WildcardPattern]::Escape("$(Split-Path -Leaf $workDir)\$(Split-Path -Leaf $data)")
        Assert-Udp (-not $problem -and $parts[0] -like "*\$end\UDP-run-*\files" -and ($parts[1..5] -join ',') -eq "True,False,True,$me,STA") 'UDP runs from a new folder and gets its switches'
        Assert-Udp ((& $left) -eq 0) 'Afterwards nothing of it is left behind'
        for ($i = 0; $i -lt 100 -and (Get-Process -Id $parts[6] -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 100 }
        Assert-Udp ($i -lt 100) 'and its PowerShell ends, even when one of its threads is stuck'

        # Another program changes the file after it was checked.
        Remove-Item -LiteralPath $ran
        $problem = Start-UdpElevated -Zip (& $pack $loader.Replace('[System.IO.File]::Copy($p.Zip, $zip);', "[System.IO.File]::WriteAllText(`$zip, 'changed');"))
        & $wait $message
        Assert-Udp ($problem -eq 'The window that has just closed said why.' -and [System.IO.File]::ReadAllText($message) -like '*changed after they had been checked*' -and -not (Test-Path -LiteralPath $ran) -and (& $left) -eq 0) 'Files that were changed after the check are never run'
        $problem = Start-UdpElevated -Zip (& $pack 'exit 9;')
        $later = Start-UdpElevated -Zip (& $pack $loader) -Switches 'RevertBrowserPolicies'
        Assert-Udp ($problem -like '*(code 9)*antivirus*' -and $later -eq $problem) "When something stops UDP at the start, before there is anything to see, that is said ($problem)"
        Assert-Udp ((Start-UdpElevated -Zip (& $pack '')) -like '*does not fit this start command yet*') 'A release from before this way of starting is not run'

        # Get.ps1 as people start it, with a web server of this test instead of GitHub.
        $zip = & $pack $loader
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        $hash = { param($Bytes) [System.BitConverter]::ToString($sha256.ComputeHash([byte[]]$Bytes)).Replace('-', '').ToLowerInvariant() }
        $run = {
            param($Sums, $Answers = @('full'))
            $server = Start-UdpTestServer -Answers $Answers -Content $zip -Files @{ 'UDP.zip' = $zip; 'SHA256SUMS' = [System.Text.Encoding]::ASCII.GetBytes($Sums) }
            $text = [System.IO.File]::ReadAllText((Join-Path $root 'Get.ps1')).Replace('https://github.com/$repository/releases/latest/download', $server.Base).Replace("`$start.Verb = 'runas'", "`$start.Verb = ''").Replace('Start-Sleep -Seconds (3 * $attempt)', '')
            if (Test-Path -LiteralPath $ran) { Remove-Item -LiteralPath $ran }
            return ((& ([scriptblock]::Create($text)) *>&1 | Out-String) + "[$($server.Requests.Count) requests]")
        }
        $output = & $run "$(& $hash $zip)  UDP.zip`n"
        & $wait $ran
        Assert-Udp ((Test-Path -LiteralPath $ran) -and $output -like '*Downloaded and checked*You can close this one.*' -and $output -like '*`[2 requests`]') 'The one-line start downloads, checks and starts UDP'
        $output = & $run "$(& $hash ([byte[]](1, 2, 3)))  UDP.zip`n"
        Assert-Udp ($output -like '*UDP could not start: UDP.zip does not match its published SHA256*' -and -not (Test-Path -LiteralPath $ran)) 'It never starts a file that does not match its checksum'
        $output = & $run "$(& $hash $zip)  Other.zip`n"
        Assert-Udp ($output -like '*SHA256SUMS does not list UDP.zip*' -and -not (Test-Path -LiteralPath $ran)) 'nor one without a checksum'
        $output = & $run "$(& $hash $zip)  UDP.zip`n" @('full', 'cut', 'full')
        & $wait $ran
        # Windows PowerShell and PowerShell 7 have different words for the reason.
        Assert-Udp ($output -match '(broke off|ended prematurely).*; trying again' -and (Test-Path -LiteralPath $ran)) 'A download that breaks off is tried again'
        foreach ($name in $temp.Keys) { [Environment]::SetEnvironmentVariable($name, $temp[$name]) }
    }

    Test-UdpGroup 'Files' 'Folders that only administrators can change' {
        $system = [Environment]::GetFolderPath('System')
        Assert-Udp ((Test-UdpProtectedFolder -Path $system) -and -not (Test-UdpProtectedFolder -Path $workDir) -and -not (Test-UdpProtectedFolder -Path ([Environment]::GetFolderPath('CommonApplicationData')))) 'Windows'' own folder is safe; the temporary folder and %ProgramData% are not'
        Assert-Udp (-not (Test-UdpProtectedFolder -Path (Join-Path $workDir 'missing'))) 'A folder that cannot be looked at does not count as safe'
        # What counts as open, for the folder itself (everything that changes it) and for one above it.
        $write = 0x2 -bor 0x4 -bor 0x10000 -bor 0x40000
        $open = { param($Sddl, $Forbidden = $write, [switch]$New) $rights = New-Object System.Security.AccessControl.DirectorySecurity; $rights.SetSecurityDescriptorSddlForm($Sddl); Test-UdpOpenRights -Rights $rights -Forbidden $Forbidden -New:$New }
        $safe = 'D:(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;OW)(A;OICI;0x1200a9;;;BU)'
        Assert-Udp (-not (& $open "O:BA$safe" -New) -and -not (& $open "O:SY$safe(A;OICIIO;GA;;;CO)(D;OICI;FA;;;BU)" -New)) 'Rights to read, and rules for what an administrator makes, open nothing'
        $cases = @("O:$me$safe", "O:BA$safe(A;;0x2;;;BU)", "O:BA$safe(A;;WD;;;AU)", "O:BA$safe(A;OICIIO;0x2;;;BU)", "O:BA$safe(A;;FA;;;$me)")
        Assert-Udp (@($cases | Where-Object { -not (& $open $_ -New) }).Count -eq 0 -and -not (& $open "O:BA$safe(A;OICIIO;0x2;;;BU)") -and -not (& $open "O:BA$safe(A;;0x4;;;AU)" 0x10000)) 'The owner, and everybody who may write, could change it'
        $sddl = (New-UdpFolderRights).GetSecurityDescriptorSddlForm('Owner, Access')
        $entries = { param($Text) (@([regex]::Matches($Text, '\([^)]+\)') | ForEach-Object { $_.Value } | Sort-Object) -join '') }
        $loaders = [regex]::Match([System.IO.File]::ReadAllText((Join-Path $root 'src\Start\Loader.ps1')), "'(O:BAD:P[^']+)'").Groups[1].Value
        Assert-Udp ($sddl -match '^O:BAD:P(AI)?\(' -and (& $entries $sddl) -eq '(A;OICI;0x1200a9;;;BU)(A;OICI;0x1200a9;;;OW)(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)' -and (& $entries $loaders) -eq (& $entries $sddl)) "UDP's folders: administrators and Windows may change them, others only read, also the owner of a file ($sddl)"

        # On this PC everything else runs with the same account, so that one proves nothing.
        $mine = Join-Path $workDir 'mine.txt'
        [System.IO.File]::WriteAllText($mine, 'x')
        $open = [System.IO.File]::GetAccessControl($mine)
        # What an administrator makes can belong to the administrators from the start, as on GitHub's PCs.
        $open.SetOwner((New-Object System.Security.Principal.SecurityIdentifier($me)))
        $open.SetAccessRuleProtection($true, $true)
        $open.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule((New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')), 'FullControl', 'Allow')))
        [System.IO.File]::SetAccessControl($mine, $open)
        Reset-UdpItemRights -Path $mine
        $after = [System.IO.File]::GetAccessControl($mine)
        Assert-Udp (-not (Test-UdpTrustedOwner -Path $mine) -and (Test-UdpTrustedOwner -Path $mine -AlsoTrust $me) -and (Test-UdpTrustedOwner -Path $system)) 'What the person''s own account has made does not count as made by an administrator'
        Assert-Udp (-not $after.AreAccessRulesProtected -and $after.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier]).Count -eq 0) 'Rights that a file has by itself are taken away'

        # The tests have no administrator rights, so this user takes the place of the administrators.
        $rights = New-Object System.Security.AccessControl.DirectorySecurity
        $rights.SetSecurityDescriptorSddlForm("D:P(A;OICI;FA;;;$me)(A;OICI;0x1200a9;;;BU)", 'Access')
        # A name in this list stands for something that somebody else has made; the empty folder that UDP makes in its place is UDP's.
        $strangers = @{}
        function Test-UdpTrustedOwner { param($Path, $AlsoTrust) return -not ($strangers[(Split-Path -Leaf $Path)] -and ((Test-Path -LiteralPath $Path -PathType Leaf) -or @(Get-ChildItem -LiteralPath $Path).Count -gt 0)) }
        $make = { param($Name) $path = Join-Path $workDir $Name; New-Item -ItemType Directory -Path (Join-Path $path 'apps') -Force | Out-Null; foreach ($file in 'state.json', 'apps\a.json') { [System.IO.File]::WriteAllText((Join-Path $path $file), 'x') }; $path }

        $new = Join-Path $workDir 'data-new'
        $notes = @(Initialize-UdpDataFolder -Path $new -Rights $rights)
        $entries = @([System.IO.Directory]::GetAccessControl($new).GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
        Assert-Udp ($notes.Count -eq 0 -and $entries.Count -eq 2 -and @($entries | Where-Object { $_.IsInherited }).Count -eq 0) 'The data folder is made with its rights'
        $own = & $make 'data-own'
        $notes = @(Initialize-UdpDataFolder -Path $own -Rights $rights)
        Assert-Udp ($notes.Count -eq 0 -and @(Get-ChildItem -LiteralPath $own -Recurse -File).Count -eq 2 -and [System.IO.Directory]::GetAccessControl($own).AreAccessRulesProtected) 'One from an earlier version of UDP keeps its files and is protected from now on'

        $strangers['data-theirs'] = $true
        $theirs = & $make 'data-theirs'
        $notes = @(Initialize-UdpDataFolder -Path $theirs -Rights $rights)
        Assert-Udp ($notes.Count -eq 1 -and @(Get-ChildItem -LiteralPath $theirs).Count -eq 0 -and @(Get-ChildItem -LiteralPath $workDir -Filter 'data-theirs.not-trusted-*').Count -eq 1) 'A folder that somebody else has made is moved aside, not used'
        $strangers.Clear()

        $target = & $make 'data-target'
        $link = Join-Path $workDir 'data-link'
        New-Item -ItemType Junction -Path $link -Value $target | Out-Null
        [void](Initialize-UdpDataFolder -Path $link -Rights $rights)
        Assert-Udp (-not (Test-UdpLink -Path $link) -and @(Get-ChildItem -LiteralPath $link).Count -eq 0 -and @(Get-ChildItem -LiteralPath $target -Recurse -File).Count -eq 2) 'So is a link, and what it leads to stays as it is'

        $mixed = & $make 'data-mixed'
        New-Item -ItemType Junction -Path (Join-Path $mixed 'logs') -Value $target | Out-Null
        $strangers['state.json'] = $true
        $notes = @(Initialize-UdpDataFolder -Path $mixed -Rights $rights)
        $again = @(Initialize-UdpDataFolder -Path $mixed -Rights $rights)
        Assert-Udp ($notes.Count -eq 2 -and $again.Count -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $mixed 'state.json')) -and -not (Test-Path -LiteralPath (Join-Path $mixed 'logs')) -and (Test-Path -LiteralPath (Join-Path $mixed 'apps\a.json'))) 'A file or a link that somebody else has put into it is not used either'
        $strangers.Clear()

        $busy = & $make 'data-busy'
        $strangers['data-busy'] = $true
        $lock = [System.IO.File]::Open((Join-Path $busy 'state.json'), 'Open', 'ReadWrite', 'None')
        $result = Get-UdpTestError { Initialize-UdpDataFolder -Path $busy -Rights $rights }
        $lock.Dispose()
        Assert-Udp ($result.Message -like '*was not made by UDP and cannot be moved*start UDP again*') 'If that is not possible, UDP does not start'

        # A user can set variables with the names of Windows' own, and a program that runs as administrator gets them.
        $keep = @{}
        foreach ($name in 'SystemRoot', 'windir', 'ProgramData', 'ProgramFiles', 'ProgramFiles(x86)', 'ComSpec', 'SystemDrive', 'ALLUSERSPROFILE', 'Path', 'PSModulePath') { $keep[$name] = [Environment]::GetEnvironmentVariable($name); [Environment]::SetEnvironmentVariable($name, 'X:\evil') }
        Reset-UdpEnvironment
        $values = @($keep.Keys | ForEach-Object { [Environment]::GetEnvironmentVariable($_) })
        $right = $env:SystemRoot -eq [Environment]::GetFolderPath('Windows') -and $env:ProgramData -eq [Environment]::GetFolderPath('CommonApplicationData') -and $env:Path -like '*\System32*' -and $env:PSModulePath -notlike "*$([Environment]::GetFolderPath('UserProfile'))*" -and @($env:PSModulePath -split ';').Count -eq 2
        foreach ($name in $keep.Keys) { [Environment]::SetEnvironmentVariable($name, $keep[$name]) }
        Assert-Udp (@($values -like 'X:*').Count -eq 0 -and $right) 'Variables that point somewhere else are put right'

        # The folder for temporary files of everything that UDP starts.
        $temp = @{ TEMP = $env:TEMP; TMP = $env:TMP }
        function New-UdpFolderRights { return $rights }
        function Test-UdpOpenRights { param($Rights, $Forbidden, [switch]$New) return $false }
        Set-UdpTempFolder
        $now = $env:TEMP
        $exe = Join-Path $now 'setup.exe'
        Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\PING.EXE') -Destination $exe
        $running = Start-Process -FilePath $exe -ArgumentList '-n 60 127.0.0.1' -WindowStyle Hidden -PassThru
        Remove-UdpTempFolder
        $kept = Test-Path -LiteralPath $exe
        $running.Kill()
        [void]$running.WaitForExit(5000)
        Remove-UdpTempFolder
        $gone = -not (Test-Path -LiteralPath $now)
        foreach ($name in $temp.Keys) { [Environment]::SetEnvironmentVariable($name, $temp[$name]) }
        Assert-Udp ($now -eq (Join-Path (Get-UdpDataFolder) 'temp') -and $kept -and $gone) 'Setups unpack into a folder of UDP, which stays as long as one still runs from it'
        Remove-Item -Path function:Test-UdpOpenRights
        Assert-Udp ((Get-UdpTestError { New-UdpSafeFolder -Path (Join-Path $workDir 'unsafe') }).Message -like 'Other programs can change the folder*') 'A work folder that others can change is not used'

        # A standard account, and the password of an administrator at the prompt.
        $signedIn = @{ Sid = $me }
        function Get-CimInstance { param($ClassName, $Filter, $OperationTimeoutSec, $ErrorAction) if ($signedIn.Sid) { return [pscustomobject]@{ ProcessId = 1 } } }
        function Invoke-CimMethod { param($InputObject, $MethodName, $OperationTimeoutSec, $ErrorAction) return [pscustomobject]@{ Sid = $signedIn.Sid } }
        $same = Get-UdpOtherAccount -StartedBy $me
        $other = Get-UdpOtherAccount -StartedBy 'S-1-5-18'
        $signedIn.Sid = 'S-1-5-18'
        $terminal = Get-UdpOtherAccount -StartedBy $me
        $signedIn.Sid = ''
        Assert-Udp ($null -eq $same -and $other.Own -eq $env:USERNAME -and $other.Desktop -and $terminal.Desktop -eq $other.Desktop -and $null -eq (Get-UdpOtherAccount)) 'UDP notices that it runs with the account of somebody else'
    }

    Test-UdpGroup 'Files' 'Signatures' {
        $context = New-UdpTestContext
        $signed = Join-Path $context.WorkDir 'signed.exe'
        Copy-Item -LiteralPath $powershell -Destination $signed
        $check = { param($Path, $Signer = 'Microsoft Corporation') Test-UdpSignature -Path $Path -ExpectedSigner $Signer }
        $good = & $check $signed
        Assert-Udp ($good.Valid -and (& $check $signed $good.Signer).Valid) "A program of Microsoft passes as one of Microsoft ($($good.Signer)$($good.Reason))"
        $wrong = & $check $signed 'O&O Software GmbH'
        Assert-Udp (-not $wrong.Valid -and $wrong.Reason -like "signed by '*', expected 'O&O Software GmbH'") 'but not as one of somebody else'
        # A file with its signature inside, as the tools have it. Most programs of Windows have theirs in a list.
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $env:SystemRoot 'System32\hal.dll'))
        $bytes[5000] = $bytes[5000] -bxor 255
        $changed = Join-Path $context.WorkDir 'changed.exe'
        [System.IO.File]::WriteAllBytes($changed, $bytes)
        $plain = Join-Path $context.WorkDir 'plain.exe'
        [System.IO.File]::WriteAllText($plain, 'MZ')
        $result = & $check $changed
        Assert-Udp (-not $result.Valid -and -not (& $check $plain).Valid) "A program that was changed, or has no signature, does not pass ($($result.Reason))"
        Assert-Udp ((& $check (Join-Path $context.WorkDir 'gone.exe')).Reason -like '*antivirus*') 'If the file is gone, UDP says what may have taken it'
        $tool = [pscustomobject]@{ name = 'Test tool'; integrity = [pscustomobject]@{ expectedSigner = 'Microsoft Corporation' } }
        Assert-UdpSignature -Path $signed -Tool $tool
        Assert-Udp ((Get-UdpTestError { Assert-UdpSignature -Path $changed -Tool $tool }).Type -eq 'SecurityException') 'and such a file stops the step'

        # Of an archive, only the program itself is checked, so only that is unpacked.
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $pack = {
            param([string[]]$Names)
            $zip = Join-Path $context.WorkDir "$([guid]::NewGuid().ToString('N')).zip"
            $archive = [System.IO.Compression.ZipFile]::Open($zip, 'Create')
            foreach ($name in $Names) { $stream = $archive.CreateEntry($name).Open(); $stream.Write([byte[]](1, 2, 3), 0, 3); $stream.Dispose() }
            $archive.Dispose()
            return $zip
        }
        $out = Join-Path $context.WorkDir 'program'
        $exe = Expand-UdpZipEntry -Zip (& $pack 'Tool.exe', 'version.dll', 'help.chm') -Name 'Tool.exe' -Destination $out
        $twice = Get-UdpTestError { Expand-UdpZipEntry -Zip (& $pack 'Tool.exe', 'other/Tool.exe') -Name 'Tool.exe' -Destination $out }
        Assert-Udp ((@(Get-ChildItem -LiteralPath $out | ForEach-Object { $_.Name }) -join ',') -eq 'Tool.exe' -and $exe -like '*\Tool.exe' -and $twice.Message -like '*2 files with the name Tool.exe*') 'Nothing that was not checked lies next to a program'
    }

    # ------------------------------------------------------------------ programs
    Test-UdpGroup 'Programs' 'Ending a program, and everything it has started' {
        $context = New-UdpTestContext
        $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
        # A number that only these have on their command line.
        $number = Get-Random -Minimum 10000 -Maximum 99999
        $ping = '/c', "ping -n 60 -w $number 127.0.0.1 >nul"
        # Its children, by their name; another test may have some of its own.
        $children = { param($Process) Get-UdpProcessTree -ProcessId $Process.Id -Since $Process.StartTime.AddSeconds(-1) | Where-Object { $_.Name -eq 'PING.EXE' } }
        $process = Start-Process -FilePath $cmd -ArgumentList "/c ""ping -n 60 -w $number 127.0.0.1 >nul""" -WindowStyle Hidden -PassThru
        for ($i = 0; $i -lt 50 -and @(& $children $process).Count -eq 0; $i++) { Start-Sleep -Milliseconds 100 }
        $child = @(& $children $process)
        $ended = Stop-UdpProcessTree -Process $process
        Assert-Udp ($child.Count -eq 1 -and $ended -and -not (Get-Process -Id $child[0].ProcessId -ErrorAction SilentlyContinue)) 'The program that it has started ends too'

        Start-UdpTestClick -Context $context
        $code = Invoke-UdpProcess -FilePath $cmd -ArgumentList $ping -Label 'winget install Test' -Name 'The installation of Test' -StopText 'Stop the installation' -QuietSeconds 1
        $orphans = @(Get-CimInstance Win32_Process -Filter "Name = 'PING.EXE'" | Where-Object { $_.CommandLine -like "*-w $number *" })
        Assert-Udp ($code -eq $script:UdpStoppedCode -and $orphans.Count -eq 0) '"Stop" leaves nothing of it running, and the step knows that it was you'
        Assert-Udp ((Get-UdpTestLog -Context $context) -like '*The installation of Test was stopped by you.*') 'and it is in the log under a name that people understand'

        $context.Sync.ActivityClicked = $null
        [void](Start-UdpTestThread -Arguments $context.Sync -Script { param($Sync) Start-Sleep -Milliseconds 1200; $Sync.Aborted = $true; $Sync.StopNow = $true })
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Get-UdpTestError { Invoke-UdpProcess -FilePath $cmd -ArgumentList $ping -Label 'Test' }
        $orphans = @(Get-CimInstance Win32_Process -Filter "Name = 'PING.EXE'" | Where-Object { $_.CommandLine -like "*-w $number *" })
        Assert-Udp ($result.Type -eq 'OperationCanceledException' -and $watch.Elapsed.TotalSeconds -lt 20 -and $orphans.Count -eq 0) 'Closing UDP "right now" ends a hidden program'
        Assert-Udp (@(Get-ChildItem -LiteralPath $context.WorkDir -Filter 'process_*').Count -eq 0) 'The files for its output are gone each time'
    }

    Test-UdpGroup 'Programs' 'What a program prints' {
        $context = New-UdpTestContext
        $file = Join-Path $context.WorkDir 'output.txt'
        $word = "caf$([char]0xE9) $([char]0x20AC)5"
        $utf8 = [System.Text.Encoding]::UTF8.GetBytes("$word`r`nsecond")
        # In the middle of a letter, in the middle of an end of line, and a last line without one.
        $reader = @{ Path = $file; Position = 0; Pending = '' }
        $lines = New-Object System.Collections.ArrayList
        foreach ($end in 4, 8, ($utf8.Length - 7), $utf8.Length) { [System.IO.File]::WriteAllBytes($file, [byte[]]$utf8[0..($end - 1)]); Read-UdpProcessOutput -Reader $reader -Lines $lines }
        $before = $lines.Count
        Read-UdpProcessOutput -Reader $reader -Final -Lines $lines
        Assert-Udp ($before -eq 1 -and ($lines -join '|') -ceq "$word|second") 'A letter that arrives in two halves is still one letter'
        $console = [Console]::OutputEncoding
        $lines.Clear()
        $old = "na$([char]0xE9)f"
        if ($console.IsSingleByte -and $console.GetString($console.GetBytes($old)) -eq $old) {
            [System.IO.File]::WriteAllBytes($file, [byte[]]($console.GetBytes("$old`r`n") + [System.Text.Encoding]::UTF8.GetBytes("$word`r`n")))
            Read-UdpProcessOutput -Reader @{ Path = $file; Position = 0; Pending = '' } -Lines $lines
            Assert-Udp (($lines -join '|') -ceq "$old|$word") 'Each line is read in the alphabet it was written in'
        }
        $big = Join-Path $context.WorkDir 'big.txt'
        [System.IO.File]::WriteAllText($big, ("x" * 300000) + "`nend`n")
        $lines.Clear()
        Read-UdpProcessOutput -Reader @{ Path = $big; Position = 0; Pending = '' } -Lines $lines
        Assert-Udp ($lines.Count -eq 2 -and $lines[0].Length -eq 300000 -and $lines[1] -eq 'end') 'A lot of it is read in pieces and arrives complete'

        # What a program is given arrives as it was meant.
        $echo = Join-Path $context.WorkDir 'echo.ps1'
        [System.IO.File]::WriteAllText($echo, '$args | ForEach-Object { "<$_>" }')
        $odd = 'plain', 'two words', 'a "quoted" word', 'C:\folder with space\', 'tail\\"x'
        $lines.Clear()
        [void](Invoke-UdpProcess -FilePath $powershell -ArgumentList (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $echo) + $odd) -Label 'Echo' -Lines $lines)
        Assert-Udp (($lines -join '|') -ceq (($odd | ForEach-Object { "<$_>" }) -join '|')) "Spaces, quotes and backslashes survive ($($lines -join '|'))"
    }

    Test-UdpGroup 'Programs' 'Tools you work with' {
        $context = New-UdpTestContext
        $wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
        $stay = Join-Path $context.WorkDir 'stay.vbs'
        [System.IO.File]::WriteAllText($stay, 'WScript.Sleep 60000')
        $quit = Join-Path $context.WorkDir 'quit.vbs'
        [System.IO.File]::WriteAllText($quit, 'WScript.Sleep 300')
        # Only the ones of this test count, whatever else is running on this PC.
        $mine = @{ Ids = @() }
        $yours = Start-Process -FilePath $wscript -ArgumentList '//B', "`"$stay`"" -PassThru
        $mine.Ids += $yours.Id
        function Get-Process { param($Name, $Id, $ErrorAction) $all = @(Microsoft.PowerShell.Management\Get-Process @PSBoundParameters); if ($Name -eq 'wscript') { return @($all | Where-Object { $mine.Ids -contains $_.Id }) } return $all }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $run = Invoke-UdpInteractiveProcess -FilePath $wscript -ArgumentList '//B', $quit -Label 'Test tool' -WaitForProcessName 'wscript'
        Assert-Udp ($watch.Elapsed.TotalSeconds -lt 15 -and -not $yours.HasExited -and $run.ExitCode -eq 0) 'A copy of the tool that you had open before is neither waited for nor closed'
        $yours.Kill()

        $results = foreach ($case in @(@($false, 3), @($false, 40), @($true, 40))) { (New-UdpToolResult -Run ([pscustomobject]@{ Shown = $case[0]; Seconds = $case[1]; ExitCode = 0 }) -Name 'Tool').Status }
        Assert-Udp (($results -join ',') -eq 'Failed,Partial,Success') 'A tool whose window was never seen does not count as used'

        # NVIDIA's setup goes on after NVCleanstall is closed.
        $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $tool = Start-Process -FilePath $cmd -ArgumentList '/c "ping -n 4 127.0.0.1 >nul"' -WindowStyle Hidden -PassThru
        Start-Sleep -Milliseconds 700
        $watch.Restart()
        Wait-UdpChildProcess -ProcessId $tool.Id -Since $tool.StartTime.AddSeconds(-1) -Name 'PING' -Label 'Test tool'
        $waited = $watch.Elapsed.TotalSeconds
        $tool = Start-Process -FilePath $cmd -ArgumentList '/c "ping -n 60 127.0.0.1 >nul"' -WindowStyle Hidden -PassThru
        Start-Sleep -Milliseconds 700
        Start-UdpTestClick -Context $context
        $watch.Restart()
        Wait-UdpChildProcess -ProcessId $tool.Id -Since $tool.StartTime.AddSeconds(-1) -Name 'PING' -Label 'Test tool'
        $clicked = $watch.Elapsed.TotalSeconds
        [void](Stop-UdpProcessTree -Process $tool)
        Assert-Udp ($waited -ge 1.5 -and $waited -lt 15 -and $clicked -lt 15 -and $null -eq $context.Sync.Activity) 'UDP waits for a setup that a tool has started, or until you want to go on'
    }

    Test-UdpGroup 'Programs' 'Threads and the log' {
        $context = New-UdpTestContext
        # A small UDP of its own: the log, and functions that go wrong in different ways.
        $small = Join-Path $workDir 'small-udp'
        foreach ($folder in 'src\Core', 'src\Steps') { New-Item -ItemType Directory -Path (Join-Path $small $folder) -Force | Out-Null }
        foreach ($name in 'Logging.ps1', 'Start.ps1') { Copy-Item -LiteralPath (Join-Path $root "src\Core\$name") -Destination (Join-Path $small 'src\Core') }
        [System.IO.File]::WriteAllText((Join-Path $small 'src\Steps\Work.ps1'), @'
function Invoke-TestQuiet { param($Context, $Number) Write-Error 'the key cannot be opened'; Write-UdpLog 'still here'; return $Number * 2 }
function Invoke-TestThrow { param($Context) throw 'no way' }
function Invoke-TestLong { param($Context) Start-Sleep -Seconds 60 }
function Invoke-TestPolite { param($Context) while (-not $Context.Sync.StopNow) { Start-Sleep -Milliseconds 50 }; $Context.Sync.Ended = $true }
'@)
        $context.Root = $small
        $finish = { param($Job) for ($i = 0; $i -lt 200 -and -not $Job.Handle.IsCompleted; $i++) { Start-Sleep -Milliseconds 50 } }
        $job = Start-UdpBackground -Context $context -Function 'Invoke-TestQuiet' -Parameters @{ Number = 21 }
        & $finish $job
        $ended = Stop-UdpBackground -Job $job
        $log = Get-UdpTestLog -Context $context
        Assert-Udp ($ended -and $job.Shared.Result -eq 42 -and $log -like '*still here*' -and $log -like '*Went on after an error: the key cannot be opened*Work.ps1, line 1*') 'An error that does not stop a thread is in the log, with its place'
        $job = Start-UdpBackground -Context $context -Function 'Invoke-TestThrow'
        & $finish $job
        [void](Stop-UdpBackground -Job $job)
        Assert-Udp ($job.Shared.Done -and $job.Shared.Error -eq 'no way') 'One that stops it is handed on'
        [System.IO.File]::WriteAllText((Join-Path $small 'src\Steps\Broken.ps1'), 'function {')
        $job = Start-UdpBackground -Context $context -Function 'Invoke-TestQuiet' -Parameters @{ Number = 1 }
        & $finish $job
        [void](Stop-UdpBackground -Job $job)
        Assert-Udp ($job.Shared.Done -and $job.Shared.Error) 'Nobody waits forever for a thread that cannot even load UDP'
        Remove-Item -LiteralPath (Join-Path $small 'src\Steps\Broken.ps1')
        $job = Start-UdpBackground -Context $context -Function 'Invoke-TestLong'
        Start-Sleep -Milliseconds 300
        $atOnce = Stop-UdpBackground -Job $job
        & $finish $job
        [void](Stop-UdpBackground)
        Assert-Udp (-not $atOnce -and $job.Handle.IsCompleted -and $script:UdpEndingJobs.Count -eq 0) 'A thread that is stopped is cleaned up once it has ended'
        $job = Start-UdpBackground -Context $context -Function 'Invoke-TestPolite'
        $context.Sync.StopNow = $true
        $ended = Close-UdpBackground -Job $job
        Assert-Udp ($ended -and $context.Sync.Ended) 'One that is ending its program gets the time for that'
        # Nobody is left to answer: the window is gone.
        $context.Sync.StopNow = $false
        [void](Start-UdpTestThread -Arguments $context.Sync -Script { param($Sync) while (-not $Sync.Request) { Start-Sleep -Milliseconds 50 }; $Sync.StopNow = $true })
        $answer = Request-UdpDecision -Context $context -Kind 'Confirm' -Title 'Test' -Body 'Test' -Buttons @((New-UdpButton 'go' 'Go' -Primary))
        $context.Sync.StopNow = $false
        Assert-Udp ($answer -eq 'abort' -and $null -eq $context.Sync.Request) 'A question that nobody can answer any more does not wait'

        # Another program holds the log for itself.
        $log = New-UdpLogWriter -Path (Join-Path $context.LogDir 'locked.log')
        $lock = [System.IO.File]::Open($log.Path, 'Create', 'ReadWrite', 'None')
        Add-UdpLogText -Log $log -Text "one`r`n"
        Add-UdpLogText -Log $log -Text "two`r`n"
        $lock.Dispose()
        Add-UdpLogText -Log $log -Text "three`r`n"
        $log.Stream.Dispose()
        Assert-Udp ((@([System.IO.File]::ReadAllLines($log.Path)) -join ',') -eq 'one,two,three') 'No line of the log is lost when another program locks it'
        $log = New-UdpLogWriter -Path (Join-Path $context.LogDir 'full.log')
        $lock = [System.IO.File]::Open($log.Path, 'Create', 'ReadWrite', 'None')
        foreach ($i in 1..3) { Add-UdpLogText -Log $log -Text "$('x' * 3MB)`r`n" }
        $lock.Dispose()
        Add-UdpLogText -Log $log -Text "last`r`n"
        $log.Stream.Dispose()
        $text = [System.IO.File]::ReadAllText($log.Path)
        Assert-Udp ($text.StartsWith('(Lines are missing here') -and $text.EndsWith("last`r`n") -and $text.Length -lt 6MB) 'If that takes very long, the log says that lines are missing'

        $calendars = foreach ($name in 'th-TH', 'ar-SA', 'fi-FI', 'en-US') {
            $thread = [System.Threading.Thread]::CurrentThread
            $now = $thread.CurrentCulture
            $thread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo($name)
            try { Format-UdpTime -Format 'yyyy-MM-dd HH:mm' -Time ([datetime]'2026-12-31T18:05:00') } finally { $thread.CurrentCulture = $now }
        }
        Assert-Udp ((@($calendars | Select-Object -Unique) -join ',') -eq '2026-12-31 18:05') 'Dates are the same in every Windows language, also where the year has another number'

        # Old files.
        $logs = Join-Path (Get-UdpDataFolder) 'logs'
        New-Item -ItemType Directory -Path $logs -Force | Out-Null
        foreach ($i in 1..40) { $path = Join-Path $logs "UDP_2026$i.log"; [System.IO.File]::WriteAllText($path, 'x'); [System.IO.File]::SetLastWriteTime($path, (Get-Date).AddDays(-100 - $i)) }
        [System.IO.File]::WriteAllText((Join-Path $logs 'mine.txt'), 'x')
        Remove-UdpOldFiles
        $left = @(Get-ChildItem -LiteralPath $logs -File)
        Assert-Udp ($left.Count -eq 31 -and (Test-Path -LiteralPath (Join-Path $logs 'UDP_20261.log')) -and -not (Test-Path -LiteralPath (Join-Path $logs 'UDP_202640.log'))) 'Old logs go, the newest ones always stay'
        Remove-Item -LiteralPath $logs -Recurse -Force

        # Saving a file again and again leaves one version behind, and no half-written one.
        $path = Join-Path $context.WorkDir 'data.json'
        foreach ($i in 1..3) { Write-UdpFileSafely -Path $path -Text "{ ""version"": $i }" }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $missing = Get-UdpTestError { Invoke-UdpFileRetry { [System.IO.File]::ReadAllText("$path.none") } }
        Assert-Udp ([System.IO.File]::ReadAllText("$path.bak") -like '*2*' -and @(Get-ChildItem -LiteralPath $context.WorkDir -Filter 'data.json*').Count -eq 2 -and $missing.Type -eq 'FileNotFoundException' -and $watch.Elapsed.TotalSeconds -lt 2) 'The version before is kept, and a file that is not there is not waited for'
    }

    # ------------------------------------------------------------------ policies
    Test-UdpGroup 'Policies' 'Policies of UDP, and taking them back' {
        $context = New-UdpTestContext
        # The real functions and the real registry, but every policy has its place below a key of this test.
        $context.Config = ConvertFrom-Json (ConvertTo-Json -InputObject $config -Depth 12)
        $tool = $context.Config.tools.browser
        $tool.taskbarLayout.policyKey = "$testKey\Policies\Explorer"
        $tool.retiredPolicies.DefaultAssociations.policyKey = "$testKey\Policies\System"
        foreach ($id in 'firefox', 'chrome', 'brave') {
            $tool.browsers.$id.policy.key = "$testKey\Policies\$id"
            if ($tool.browsers.$id.languagePolicy) { $tool.browsers.$id.languagePolicy.key = "$testKey\Policies\$id\Recommended" }
        }
        $value = { param($Key, $Name) Get-UdpRegistryValue -Key "$testKey\Policies\$Key" -Name $Name }
        $extensions = { param($Id) @($tool.browsers.$Id.extensions) }
        $shortcut = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Chrome.lnk'
        function Get-UdpBrowserShortcut { param($Browser) return $shortcut }
        $set = {
            foreach ($id in 'firefox', 'chrome') {
                $browser = Get-UdpBrowserConfig -Context $context -BrowserId $id
                Set-UdpBrowserExtensionPolicy -Context $context -BrowserId $id -Browser $browser -Extensions (& $extensions $id)
                [void](Set-UdpBrowserLanguagePolicy -Context $context -BrowserId $id -Browser $browser)
            }
            Set-UdpTaskbarLayout -Context $context -BrowserId 'chrome' -Browser (Get-UdpBrowserConfig -Context $context -BrowserId 'chrome')
        }

        $results = @(& $set)
        $chrome = (& $value 'chrome' 'ExtensionSettings') | ConvertFrom-Json
        Assert-Udp ($results.Count -eq 3 -and ($results[1].Added -join ',') -eq 'uBlock Origin Lite,Privacy Badger' -and $chrome.ddkjiahejlhfcafbddmgiahcphecmpfh.installation_mode -eq 'normal_installed' -and [string](Get-Item -LiteralPath "$testKey\Policies\firefox").GetValueKind('ExtensionSettings') -eq 'MultiString') 'Extensions: each browser gets its policy in its own form'
        $file = Join-Path (Get-UdpDataFolder) 'TaskbarLayout.xml'
        Assert-Udp ($results[2].Ok -and (& $value 'Explorer' 'StartLayoutFile') -eq $file -and (& $value 'Explorer' 'LockedStartLayout') -eq 1 -and [System.IO.File]::ReadAllText($file) -like '*DesktopApplicationLinkPath="%ALLUSERSPROFILE%\Microsoft\Windows\Start Menu\Programs\Chrome.lnk"*' -and (& $value 'chrome\Recommended' 'ApplicationLocaleValue') -eq 'en-US') 'Taskbar and language too, with paths as Windows documents them'

        $context.DryRun = $true
        $before = [System.IO.File]::ReadAllText((Get-UdpStatePath))
        $result = Remove-UdpBrowserPolicies -Context $context
        $context.DryRun = $false
        Assert-Udp ($result.Removed -eq 7 -and (& $value 'chrome' 'ExtensionSettings') -and (Test-Path -LiteralPath $file) -and [System.IO.File]::ReadAllText((Get-UdpStatePath)) -eq $before) "A dry run only says what it would remove ($($result.Removed))"

        $result = Remove-UdpBrowserPolicies -Context $context
        $state = Get-UdpState
        Assert-Udp ($result.Removed -eq 7 -and $result.Kept.Count -eq 0 -and -not (Test-Path -LiteralPath "$testKey\Policies") -and -not (Test-Path -LiteralPath $file) -and $state.BrowserPolicies.Count -eq 0 -and $state.SystemPolicies.Count -eq 0) 'Afterwards the registry is as it was before, without empty keys'
        Assert-Udp ((Remove-UdpBrowserPolicies -Context $context).Removed -eq 0) 'and there is nothing left to remove'
        foreach ($name in 'aaaa', 'bbbb') { New-Item -Path "$testKey\$name" -Force | Out-Null }
        Remove-UdpEmptyKeys -Keys "$testKey\aaaa", "$testKey\bbbb" -PolicyKeys "$testKey\aaaa", "$testKey\bbbb"
        Assert-Udp (@(Get-ChildItem -LiteralPath $testKey).Count -eq 0) 'Empty keys go, also when their names are equally long'

        # Policies of somebody else: an administrator of a company, for example.
        New-Item -Path "$testKey\Policies\chrome\Recommended" -Force | Out-Null
        New-ItemProperty -Path "$testKey\Policies\chrome" -Name 'ExtensionSettings' -PropertyType String -Value '{"ddkjiahejlhfcafbddmgiahcphecmpfh":{"installation_mode":"blocked"}}' | Out-Null
        New-ItemProperty -Path "$testKey\Policies\chrome\Recommended" -Name 'ApplicationLocaleValue' -PropertyType String -Value 'de' | Out-Null
        New-Item -Path "$testKey\Policies\Explorer" -Force | Out-Null
        New-ItemProperty -Path "$testKey\Policies\Explorer" -Name 'StartLayoutFile' -PropertyType String -Value 'C:\Company\layout.xml' | Out-Null
        $results = @(& $set)
        Assert-Udp (($results[1].Added -join ',') -eq 'Privacy Badger' -and ($results[1].Theirs -join ',') -eq 'uBlock Origin Lite' -and -not $results[2].Ok -and (& $value 'Explorer' 'StartLayoutFile') -eq 'C:\Company\layout.xml' -and $null -eq (& $value 'Explorer' 'LockedStartLayout') -and (& $value 'chrome\Recommended' 'ApplicationLocaleValue') -eq 'de') 'What somebody else has set stays, and UDP does not claim to have added it'
        $result = Remove-UdpBrowserPolicies -Context $context
        $chrome = (& $value 'chrome' 'ExtensionSettings') | ConvertFrom-Json
        Assert-Udp ($chrome.ddkjiahejlhfcafbddmgiahcphecmpfh.installation_mode -eq 'blocked' -and -not $chrome.PSObject.Properties['pkehgijcmpdhfbdbbnkijodmdjhbjlgp'] -and (& $value 'chrome\Recommended' 'ApplicationLocaleValue') -eq 'de') 'also when UDP''s own are taken back'
        Remove-Item -LiteralPath $testKey -Recurse -Force

        # Changed after UDP had set it.
        [void](& $set)
        $chrome = (& $value 'chrome' 'ExtensionSettings') | ConvertFrom-Json
        $chrome.pkehgijcmpdhfbdbbnkijodmdjhbjlgp.installation_mode = 'force_installed'
        New-ItemProperty -Path "$testKey\Policies\chrome" -Name 'ExtensionSettings' -PropertyType String -Value (ConvertTo-Json $chrome -Compress) -Force | Out-Null
        New-ItemProperty -Path "$testKey\Policies\Explorer" -Name 'StartLayoutFile' -PropertyType String -Value 'C:\Company\layout.xml' -Force | Out-Null
        $result = Remove-UdpBrowserPolicies -Context $context
        $chrome = (& $value 'chrome' 'ExtensionSettings') | ConvertFrom-Json
        Assert-Udp ($result.Kept.Count -eq 2 -and "$($result.Kept)" -like '*Privacy Badger in Google Chrome*' -and $chrome.pkehgijcmpdhfbdbbnkijodmdjhbjlgp -and -not $chrome.PSObject.Properties['ddkjiahejlhfcafbddmgiahcphecmpfh'] -and (& $value 'Explorer' 'LockedStartLayout') -eq 1) 'What somebody has changed since is left alone and named'
        Remove-Item -LiteralPath $testKey -Recurse -Force
        Clear-UdpTestState

        # Windows refuses.
        [void](& $set)
        $result = & {
            function Remove-ItemProperty { param($LiteralPath, $Name, [switch]$Force, $ErrorAction) if ("$ErrorAction" -eq 'Stop') { throw 'access denied' } }
            function New-ItemProperty { param($Path, $Name, $Value, $PropertyType, [switch]$Force, $ErrorAction) throw 'access denied' }
            Remove-UdpBrowserPolicies -Context $context
        }
        $state = Get-UdpState
        Assert-Udp ($result.Removed -eq 0 -and $result.Kept.Count -eq 4 -and $state.BrowserPolicies.Count -eq 2 -and $state.SystemPolicies.Count -eq 2) 'What Windows does not let go is not counted as removed, and can be tried again'
        $result = Remove-UdpBrowserPolicies -Context $context
        Assert-Udp ($result.Removed -eq 7 -and -not (Test-Path -LiteralPath "$testKey\Policies")) 'and then it goes'

        & {
            function New-ItemProperty { param($Path, $Name, $Value, $PropertyType, [switch]$Force, $ErrorAction) if ($Name -eq 'LockedStartLayout') { throw 'access denied' }; Microsoft.PowerShell.Management\New-ItemProperty @PSBoundParameters }
            $layout = Set-UdpTaskbarLayout -Context $context -BrowserId 'chrome' -Browser (Get-UdpBrowserConfig -Context $context -BrowserId 'chrome')
            Assert-Udp (-not $layout.Ok -and $layout.Note -like 'The taskbar was not changed*' -and $null -eq (& $value 'Explorer' 'StartLayoutFile')) 'Half of a taskbar layout is not left behind'
        }
        [void](Remove-UdpBrowserPolicies -Context $context)

        # A state.json that somebody else has written: it must not lead UDP anywhere else.
        $victim = Join-Path $workDir 'important.txt'
        [System.IO.File]::WriteAllText($victim, 'mine')
        New-Item -Path "$testKey\Other" -Force | Out-Null
        New-ItemProperty -Path "$testKey\Other" -Name 'Important' -Value 1 | Out-Null
        Save-UdpState -State @{ LastRun = $null
            SystemPolicies = @(@{ Name = 'TaskbarLayout'; Key = "$testKey\Other"; Values = @('Important'); CreatedKeys = @("$testKey\Other"); File = $victim }, @{ Name = 'Something'; Key = "$testKey\Other"; Values = @('Important'); File = $victim })
            BrowserPolicies = @(@{ Browser = 'chrome'; Key = "$testKey\Other"; ValueName = 'Important'; ValueType = 'String'; ExtensionIds = @('x'); CreatedValue = $true; CreatedKey = $true })
        }
        $result = Remove-UdpBrowserPolicies -Context $context
        Assert-Udp ((Test-Path -LiteralPath $victim) -and (Get-UdpRegistryValue -Key "$testKey\Other" -Name 'Important') -eq 1 -and $result.Removed -eq 0 -and $result.Kept.Count -eq 3) 'A state.json with other files and keys in it deletes nothing'

        # The policy for the default apps that UDP 0.1.7 to 0.1.20 could set.
        $old = Join-Path (Get-UdpDataFolder) 'DefaultAssociations.xml'
        [System.IO.File]::WriteAllText($old, '<x/>')
        New-Item -Path "$testKey\Policies\System" -Force | Out-Null
        New-ItemProperty -Path "$testKey\Policies\System" -Name 'DefaultAssociationsConfiguration' -PropertyType String -Value $old | Out-Null
        Save-UdpState -State @{ BrowserPolicies = @(); LastRun = $null; SystemPolicies = @(@{ Name = 'DefaultAssociations'; Key = "$testKey\Policies\System"; Values = @('DefaultAssociationsConfiguration'); File = $old; Version = 2 }) }
        $result = Remove-UdpBrowserPolicies -Context $context
        Assert-Udp ($result.Removed -eq 1 -and -not (Test-Path -LiteralPath $old) -and $null -eq (& $value 'System' 'DefaultAssociationsConfiguration')) 'A policy that only earlier versions set is still taken back'
        Clear-UdpTestState
    }

    # ------------------------------------------------------------------ steps
    Test-UdpGroup 'Steps' 'Removing Edge' {
        $context = New-UdpTestContext
        $pc = @{ Edge = $true; WebView = $true; Browsers = @('Firefox'); Code = 0; Asked = 0; Answer = 'skip'; Runs = 0; Shortcuts = @() }
        function Test-UdpEdgeInstalled { return $pc.Edge }
        function Test-UdpWebView2Installed { return $pc.WebView }
        function Get-UdpInstalledBrowsers { return $pc.Browsers }
        function Test-UdpEdgeRedirectLeftover { return $false }
        function Get-UdpEdgeInstallerLog { param($Since) }
        function Get-UdpEdgeLeftoverText { return 'its entry is still there' }
        function Get-UdpEdgeShortcuts { return $pc.Shortcuts }
        function Get-UdpCheckedFile { param($Uri, $OutFile, $Label, $Sha256, $Signer) if ($pc.Damaged) { throw (New-Object System.Security.SecurityException('UninstallEdge.ps1 failed its safety check twice')) }; $pc.Sha = $Sha256; [System.IO.File]::WriteAllText($OutFile, 'script') }
        function Invoke-UdpProcess { param($FilePath, $Label, $Name, $StopText, $ArgumentList) $pc.Runs++; if ($pc.Do) { & $pc.Do }; return $pc.Code }
        function Request-UdpDecision { param($Context, $Kind, $Title, $Body, $Buttons) $pc.Asked++; return $pc.Answer }
        $run = { param($Options = @{ Enabled = $true }) Invoke-UdpEdgeRemoval -Context $context -Options $Options }

        $shortcut = Join-Path $context.WorkDir 'Microsoft Edge.lnk'
        [System.IO.File]::WriteAllText($shortcut, 'x')
        $pc.Shortcuts = @($shortcut, (Join-Path $context.WorkDir 'missing\Microsoft Edge.lnk'))
        $pc.Do = { $pc.Edge = $false }
        $result = & $run
        Assert-Udp ($result.Status -eq 'Success' -and $result.Message -like '*Edge is removed, WebView2 is still there. 1 leftover*1 leftover Edge shortcut(s) could not be removed*' -and $pc.Sha -eq $config.tools.edgeRemoval.sha256) "Edge goes, WebView2 stays, and both are checked ($($result.Message))"
        $pc.Shortcuts = @()

        $pc.Edge = $true
        $pc.Do = { $pc.Edge = $false; $pc.WebView = $false }
        $first = & $run
        $second = & $run
        Assert-Udp ($first.Status -eq 'Partial' -and $second.Status -eq 'Partial' -and $second.Message -like '*"Microsoft Edge WebView2 Runtime"*') 'If WebView2 went with it, UDP says so, also when the step is tried again'

        $pc.Edge = $true
        $pc.WebView = $true
        $pc.Do = $null
        $pc.Browsers = @()
        $pc.Runs = 0
        $kept = & $run
        $pc.Code = 1
        Start-UdpTestClick -Context $context
        $pc.Answer = 'remove'
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $asked = $pc.Asked
        $result = & $run @{ Enabled = $true; ConfirmedNoBrowser = $true }
        Assert-Udp ($kept.Status -eq 'Skipped' -and $asked -eq 1 -and $pc.Asked -eq 1 -and $pc.Runs -eq 1) 'Without another browser UDP asks, but not twice'
        Assert-Udp ($result.Status -eq 'Failed' -and $result.Message -like '*stopped with exit code 1*' -and $watch.Elapsed.TotalSeconds -lt 12) 'The wait for its uninstaller can be ended with a click'
        $context.Sync.ActivityClicked = $null

        $pc.Browsers = @('Firefox')
        $script = Join-Path $context.WorkDir 'dllhost.exe'
        function Get-UdpEdgeScriptFiles { return @($script, (Join-Path $env:SystemRoot 'explorer.exe')) }
        $pc.Code = $script:UdpStoppedCode
        $pc.Do = { [System.IO.File]::WriteAllText($script, 'cmd') }
        Start-UdpTestClick -Context $context
        $result = & $run
        Assert-Udp ($result.Status -eq 'Failed' -and $result.Message -like 'You stopped the removal*' -and -not (Test-Path -LiteralPath $script) -and (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'explorer.exe'))) 'When you stop the script, UDP deletes what it would have deleted itself, and nothing that was there before'
        $context.Sync.ActivityClicked = $null
        $pc.Do = $null
        $pc.Damaged = $true
        $pc.Runs = 0
        $result = Get-UdpTestError { & $run }
        Assert-Udp ($result.Type -eq 'SecurityException' -and $pc.Runs -eq 0) 'A script that is not the one UDP knows is not run'
        $pc.Damaged = $false
        $context.DryRun = $true
        $result = & $run
        Assert-Udp ($result.Message -like 'Dry run:*' -and $pc.Runs -eq 0) 'A dry run removes nothing'
    }

    Test-UdpGroup 'Steps' 'Which apps are gone' {
        $context = New-UdpTestContext
        $catalog = @([pscustomobject]@{ Ids = @('Test.App'); Name = 'Test App'; Recommended = $true; Winget = $false; Description = '' })
        function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) }
        function Get-AppxPackage { param([switch]$AllUsers, $ErrorAction) if ($AllUsers) { throw 'access denied' } }
        $found = @(Get-UdpStoreAppNames)
        $result = Get-UdpTestError { Get-UdpWin11DebloatOutcome -Context $context -Catalog $catalog -Lines @() -AppIds @('Test.App') }
        Assert-Udp ($found.Count -eq 0 -and $result.Message -like '*did not list the apps of all users (access denied)*') 'The list of one account never proves that an app is gone for everybody'
        function Get-AppxPackage { param([switch]$AllUsers, $ErrorAction) return [pscustomobject]@{ Name = 'Test.App'; PackageUserInformation = $null } }
        $there = Get-UdpWin11DebloatOutcome -Context $context -Catalog $catalog -Lines @() -AppIds @('Test.App')
        function Get-AppxPackage { param([switch]$AllUsers, $ErrorAction) }
        $gone = Get-UdpWin11DebloatOutcome -Context $context -Catalog $catalog -Lines @() -AppIds @('Test.App')
        Assert-Udp (($there.Left -join ',') -eq 'Test App' -and $gone.Left.Count -eq 0) 'The list of everybody does'
        function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) throw 'Windows is busy' }
        $result = Get-UdpTestError { Get-UdpWin11DebloatOutcome -Context $context -Catalog $catalog -Lines @() -AppIds @('Test.App') }
        Assert-Udp ($result.Message -like '*for new users (Windows is busy)*') 'but not while nobody knows what new users get'
    }

    Test-UdpGroup 'Steps' 'Installing a browser' {
        $context = New-UdpTestContext
        $firefox = Get-UdpBrowserConfig -Context $context -BrowserId 'firefox'
        $pc = @{ There = $false; Winget = 'winget.exe'; Code = 0; Setup = 0; Runs = @() }
        function Test-UdpBrowserInstalled { param($Browser) return $pc.There }
        function Get-UdpWingetPath { return $pc.Winget }
        function Install-UdpWingetPackage { param($Context, $Id, $Label, $Source) $pc.Runs += 'winget'; if ($pc.WingetWorks) { $pc.There = $true }; return [pscustomobject]@{ Success = ($pc.Code -eq 0); ExitCode = $pc.Code; AlreadyInstalled = $false; RebootRequired = $false } }
        function Get-UdpCheckedFile { param($Uri, $OutFile, $Label, $Sha256, $Signer) $pc.Signer = $Signer }
        function Invoke-UdpProcess { param($FilePath, $ArgumentList, $Label, $Name, $StopText, $Activity) $pc.Runs += 'setup'; if ($pc.Setup -eq 0) { $pc.There = $true }; return $pc.Setup }
        $options = @{ Browser = 'firefox'; Extensions = $false }
        $run = { param($Changes) foreach ($key in $Changes.Keys) { $pc[$key] = $Changes[$key] }; $pc.There = $false; $pc.Runs = @(); Invoke-UdpBrowser -Context $context -Options $options }

        $result = & $run @{ WingetWorks = $true }
        Assert-Udp ($result.Status -eq 'Success' -and ($pc.Runs -join ',') -eq 'winget') 'With winget, if that works'
        $result = & $run @{ WingetWorks = $false; Code = -1978334971 }
        Assert-Udp ($result.Status -eq 'Success' -and ($pc.Runs -join ',') -eq 'winget,setup' -and $pc.Signer -eq 'Mozilla Corporation') 'otherwise with its own setup, which has to be signed by its maker'
        $result = & $run @{ Setup = 1603 }
        Assert-Udp ($result.Status -eq 'Failed' -and $result.Message -like '*not enough free space*Its official setup ended with code 1603.') "If nothing works, both reasons are said ($($result.Message))"
        $result = & $run @{ Code = 0 }
        Assert-Udp ($result.Message -like '*winget says that it is installed, but it is not on this PC*') 'winget''s word alone is not enough'
        $result = & $run @{ Code = $script:UdpStoppedCode; Setup = 0 }
        Assert-Udp ($result.Status -eq 'Failed' -and $result.Message -like '*You stopped the installation.' -and ($pc.Runs -join ',') -eq 'winget') 'An installation that you stop is not started again in another way'
        $context.System.Architecture = 'x86'
        $result = & $run @{ Winget = $null; Setup = 0 }
        Assert-Udp ($result.Status -eq 'Failed' -and $pc.Runs.Count -eq 0) 'The 64-bit setup is not run on a 32-bit Windows'
        Remove-Item -Path function:Test-UdpBrowserInstalled

        # For one user only, or in a folder of its own.
        $exe = Join-Path $workDir 'My Programs\firefox.exe'
        New-Item -ItemType Directory -Path (Split-Path -Parent $exe) -Force | Out-Null
        [System.IO.File]::WriteAllText($exe, 'x')
        $seen = @{ Browsers = @() }
        function Get-UdpRegisteredBrowsers { return $seen.Browsers }
        $none = [pscustomobject]@{ startMenuInternet = 'Firefox*'; exePaths = @('%ProgramFiles%\UDP-test-none\firefox.exe') }
        $states = foreach ($list in @(@(), @([pscustomobject]@{ Key = 'Firefox Nightly-6F19'; Name = 'Firefox Nightly'; Path = $exe }), @([pscustomobject]@{ Key = 'Firefox-308046B0'; Name = 'Mozilla Firefox'; Path = $exe }))) { $seen.Browsers = $list; Test-UdpBrowserInstalled -Browser $none }
        Assert-Udp (($states -join ',') -eq 'False,False,True') 'A browser in another folder is found, a test version is not taken for it'
        Remove-Item -Path function:Get-UdpRegisteredBrowsers
        Assert-Udp ((Get-UdpCommandPath '"C:\A B\x.exe" -first') -eq 'C:\A B\x.exe' -and (Get-UdpCommandPath 'C:\A B\x.exe --flag') -eq 'C:\A B\x.exe' -and (Get-UdpCommandPath '') -eq '') 'The program is found in a command line'
        Assert-Udp (@(Get-UdpRegisteredBrowsers | Where-Object { -not (Test-Path -LiteralPath $_.Path) }).Count -eq 0) 'A browser whose program is gone does not count'
    }

    Test-UdpGroup 'Steps' 'Tools with a setup of their own' {
        $context = New-UdpTestContext
        $context.System.NvidiaGpu = $true
        $pc = @{ Exe = $null; Runs = @(); Pages = @(); Answers = @(); File = ''; Code = 0 }
        function Find-UdpInstalledExe { param($DisplayNamePattern, $Folder, $ExeName) return $pc.Exe }
        function Install-UdpWingetPackage { param($Context, $Id, $Label) return [pscustomobject]@{ Success = $false; ExitCode = -1978334957; AlreadyInstalled = $false; RebootRequired = $false } }
        function Open-UdpPage { param($Address) $pc.Pages += $Address }
        function Assert-UdpSignature { param($Path, $Tool) $pc.Checked = $Path; if ($pc.Unsigned) { throw (New-Object System.Security.SecurityException('not signed')) } }
        function Request-UdpDecision { param($Context, $Kind, $Title, $Body, $Buttons, [switch]$Beside, $FileFilter) if ($Kind -eq 'PickFile') { return $pc.File }; $answer, $pc.Answers = $pc.Answers; return $answer }
        function Invoke-UdpInteractiveProcess { param($FilePath, $ArgumentList, $Label, $WorkingDirectory, $WaitForProcessName, $WaitForChildName) $pc.Runs += $FilePath; $pc.Child = $WaitForChildName; if ($Label -like '*installer') { $pc.Exe = 'C:\NVCleanstall.exe' }; return [pscustomobject]@{ ExitCode = $pc.Code; Shown = $true; Seconds = 60 } }
        $pc.File = Join-Path $workDir 'NVCleanstall_2.exe'
        [System.IO.File]::WriteAllText($pc.File, 'setup')
        $pc.Answers = @('open', 'choose', 'launch')
        $result = Invoke-UdpNVCleanstall -Context $context -Options @{ Enabled = $true }
        Assert-Udp ($result.Status -eq 'Success' -and ($pc.Pages -join ',') -eq $config.tools.nvcleanstall.downloadPage -and $pc.Runs[0].StartsWith($context.WorkDir) -and $pc.Runs[0] -eq $pc.Checked -and $pc.Child -eq 'setup') 'A setup that you downloaded yourself is copied, checked and then run, and its page opens without administrator rights'
        $pc.Exe = $null
        $pc.Runs = @()
        $pc.Unsigned = $true
        $pc.Answers = @('open', 'choose')
        $result = Get-UdpTestError { Invoke-UdpNVCleanstall -Context $context -Options @{ Enabled = $true } }
        Assert-Udp ($result.Type -eq 'SecurityException' -and $pc.Runs.Count -eq 0) 'One that is not signed by TechPowerUp is not run'
        $pc.Answers = @('skip')
        $result = Invoke-UdpNVCleanstall -Context $context -Options @{ Enabled = $true }
        Assert-Udp ($result.Status -eq 'Skipped' -and $result.Message -like '*does not work on this version of Windows*you did not want to download it yourself*') 'If you do not want to, the result says why it is missing'

        # Any program can make an uninstall entry that leads to a file of its own.
        Remove-Item -Path function:Find-UdpInstalledExe
        $planted = Join-Path $workDir 'planted'
        New-Item -ItemType Directory -Path $planted -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $planted 'NVCleanstall.exe'), 'evil')
        function Get-UdpInstallLocation { param($DisplayNamePattern) return $planted }
        $find = { Find-UdpInstalledExe -DisplayNamePattern 'x' -Folder 'UDP-test-none' -ExeName 'NVCleanstall.exe' }
        $unsafe = & $find
        function Test-UdpProtectedFolder { param($Path) return $true }
        Assert-Udp ($null -eq $unsafe -and (& $find) -eq (Join-Path $planted 'NVCleanstall.exe')) 'An installed program is only started from a folder that others cannot change'
        function Find-UdpInstalledExe { param($DisplayNamePattern, $Folder, $ExeName) return $pc.Exe }

        # BCU.
        Assert-Udp (-not (Test-UdpBcuAvailable -Context @{ System = @{ Architecture = 'x86'; Internet = $true } }).Available) 'BCU is not offered on a 32-bit Windows'
        $settings = Join-Path $workDir 'BCUninstaller.settings'
        [System.IO.File]::WriteAllText($settings, '<Settings><MiscVersion>6</MiscVersion><Language>fr-FR</Language></Settings>')
        function Get-UdpBcuInstalled { param($Context, $Tool, [switch]$RemoveAtEnd) return (Join-Path $workDir 'BCUninstaller.exe') }
        function Invoke-UdpInteractiveProcess { param($FilePath, $ArgumentList, $Label, $WorkingDirectory, $WaitForProcessName) $pc.Language = ([xml][System.IO.File]::ReadAllText($settings)).Settings.Language; return [pscustomobject]@{ ExitCode = 0; Shown = $true; Seconds = 60 } }
        $pc.Answers = @('launch')
        $result = Invoke-UdpBcu -Context $context -Options @{ Mode = 'Install' }
        Assert-Udp ($result.Status -eq 'Success' -and $pc.Language -eq 'en-US' -and ([xml][System.IO.File]::ReadAllText($settings)).Settings.Language -eq 'fr-FR') 'A BCU of your own is English like the guide, and then has its language back'
        $context.System.TarSupports7z = $false
        function Get-UdpWingetPath { return $null }
        Assert-Udp ((Invoke-UdpBcu -Context $context -Options @{ Mode = 'RunOnce' }).Status -eq 'Failed') 'When there is no way to get BCU, that is not called skipped'
    }

    # ------------------------------------------------------------------ runs
    Test-UdpGroup 'Runs' 'Creating the restore point' {
        $context = New-UdpTestContext
        $pc = @{ Value = 1440; Values = @(); Points = @(); Error = ''; Silent = $false; Enable = '' }
        function Enable-ComputerRestore { param($Drive, $ErrorAction) if ($pc.Enable) { throw $pc.Enable } $pc.Drive = $Drive }
        function Checkpoint-Computer { param($Description, $RestorePointType, $ErrorAction) if ($pc.Error) { throw $pc.Error } if (-not $pc.Silent) { $pc.Points += [pscustomobject]@{ Description = $Description; SequenceNumber = 5; CreationTime = '20261231180000.000000-000' }; $pc.Points += [pscustomobject]@{ Description = 'Windows Update'; SequenceNumber = 6; CreationTime = '20261231180001.000000-000' } } }
        function Get-ComputerRestorePoint { param($ErrorAction) return $pc.Points }
        function Get-ItemProperty { param($Path, $Name, $ErrorAction) if ($null -ne $pc.Value) { return [pscustomobject]@{ SystemRestorePointCreationFrequency = $pc.Value } } }
        function Set-ItemProperty { param($Path, $Name, $Value, $Type, $ErrorAction) $pc.Values += $Value; $pc.Value = $Value }
        function Remove-ItemProperty { param($Path, $Name, $ErrorAction) $pc.Values += 'removed'; $pc.Value = $null }
        Invoke-UdpRestorePointCreation -Context $context -Description 'UDP test'
        Assert-Udp ($pc.Drive -eq "$env:SystemDrive\" -and ($pc.Values -join ',') -eq '0,1440') 'Windows'' limit of one a day is lifted only for this moment'
        # An earlier try that hangs still has it lifted.
        $pc.Value = 0
        $pc.Values = @()
        $context.RestoreLimit = @{ Value = 1440 }
        Invoke-UdpRestorePointCreation -Context $context -Description 'UDP test'
        Assert-Udp (($pc.Values -join ',') -eq '0,1440') 'and always put back to what it was before the first try'
        $context.Remove('RestoreLimit')
        $pc.Value = $null
        $pc.Values = @()
        $pc.Error = 'the service is stopped'
        $result = Get-UdpTestError { Invoke-UdpRestorePointCreation -Context $context -Description 'UDP test 2' }
        Assert-Udp ($result.Message -eq 'the service is stopped' -and ($pc.Values -join ',') -eq '0,removed') 'also when it goes wrong'
        $pc.Error = ''
        $pc.Silent = $true
        $silent = Get-UdpTestError { Invoke-UdpRestorePointCreation -Context $context -Description 'UDP test 3' }
        $pc.Enable = 'blocked'
        $blocked = Get-UdpTestError { Invoke-UdpRestorePointCreation -Context $context -Description 'UDP test 4' }
        Assert-Udp ($silent.Message -eq 'Windows did not report the new restore point.' -and $blocked.Message -like '*blocked. It may be disabled by a group policy.') 'When Windows makes none and says nothing, UDP notices'

        # As the run does it: on a thread, with a way out.
        $job = @{ Done = $true; Error = $null }
        function Start-UdpBackground { param($Context, $Function, $Parameters) $pc.Asked = $Parameters.Description; return @{ Shell = $null; Handle = @{ IsCompleted = $true }; Shared = @{ Done = $job.Done; Result = $null; Error = $job.Error }; ErrorsSeen = 0 } }
        function Get-UdpRestoreSpace { return @{ Limit = 4GB; Used = 1GB; Size = 200GB; Free = 100GB } }
        function Invoke-UdpProcess { param($FilePath, $ArgumentList, $Label) return 0 }
        function Test-Path { param($Path, $LiteralPath) return $false }
        $good = New-UdpRestorePoint -Context $context
        Assert-Udp ($good.Status -eq 'Success' -and $good.Message -like "Restore point created: 'UDP (Ultimate Debloat Pack) *up to 20 GB*(before: 4 GB)*" -and $context.RestorePoint -eq $pc.Asked) "The result says what stays changed ($($good.Message))"
        $late = New-UdpRestorePoint -Context $context -Continued
        $job.Error = 'the service is stopped'
        $failed = New-UdpRestorePoint -Context $context
        $job.Error = $null
        $job.Done = $false
        Start-UdpTestClick -Context $context
        $stopped = New-UdpRestorePoint -Context $context -OfferSeconds 1
        Assert-Udp ($late.Message -like '*(continued)*' -and $failed.Status -eq 'Failed' -and $failed.Message -like '*the service is stopped' -and $stopped.Status -eq 'Failed' -and $stopped.Message -like 'You stopped waiting*') 'If it fails, or takes too long for you, the run asks how to go on'
        Remove-Item -Path function:Test-Path
    }

    Test-UdpGroup 'Runs' 'A run from beginning to end' {
        $seen = @{ Points = @(); Made = @(); Scans = 0; Task = @(); Calls = @(); Do = @{}; Answers = @(); Asked = @(); Kept = 'Installed'; Uninstalls = @() }
        function New-UdpRestorePoint { param($Context, [switch]$Continued) $name = "UDP point $($seen.Made.Count + 1)"; if ($Continued) { $name += ' late' }; $seen.Made += $name; $seen.Points = @([pscustomobject]@{ Name = $name; Own = $true }) + $seen.Points; $Context.RestorePoint = $name; $seen.Order += 'point '; return New-UdpStepResult -Status Success -Message 'created' }
        function Get-UdpRestorePoints { param($Context) $seen.Points }
        function Get-UdpSnapshot { param($RamGB, $RamSamples) return [ordered]@{ Processes = 100 } }
        function Update-UdpAppList { param($Context, $By) $seen.Scans++ }
        function Get-UdpEmptyApps { }
        function Start-UdpPreparation { param($Context, $Selection, $Plan) }
        function Register-UdpRestartTask { param($Context) if ($seen.NoTask) { throw 'not allowed' } $seen.Order += 'task '; $seen.Task += 'on' }
        function Unregister-UdpRestartTask { param($Context) $seen.Task += 'off' }
        function Uninstall-UdpWingetPackage { param($Context, $Id) $seen.Uninstalls += $Id; return $seen.Kept -eq 'gone' }
        function Get-UdpWingetPackageState { param($Id) return 'Installed' }
        function Get-UdpStepCatalog { foreach ($n in 1, 2, 3) { [pscustomobject]@{ Id = "step$n"; Order = $n; Name = "Step $n"; Uninstalls = $true; Available = 'Test-UdpFakeStep'; Plan = ''; Invoke = 'Invoke-UdpFakeStep' } } }
        function Test-UdpFakeStep { param($Context) return New-UdpAvailability $true }
        function Invoke-UdpFakeStep { param($Context, $Options) $seen.Calls += $Context.CurrentStepId; if ($seen.Do[$Context.CurrentStepId]) { return (& $seen.Do[$Context.CurrentStepId]) }; return New-UdpStepResult -Status Success -Message 'done' }
        function Request-UdpDecision { param($Context, $Kind, $Title, $Body, $Buttons, $Choices, $FileFilter) $seen.Asked += $Title; $answer, $seen.Answers = $seen.Answers; return $answer }
        $selection = { param($Steps = @(1, 2, 3)) $all = @{ Report = $true }; foreach ($n in $Steps) { $all["step$n"] = @{ Enabled = $true } }; $all }
        $start = { param($Selection) $seen.Calls = @(); $seen.Asked = @(); $seen.Scans = 0; $seen.Order = ''; $context = New-UdpTestContext; Invoke-UdpRun -Context $context -Selection $Selection; return $context }
        $statuses = { param($Context) (@($Context.Sync.Results) | ForEach-Object { $_.Status }) -join ',' }

        # A file that did not pass its safety check.
        $seen.Do.step1 = { throw (New-Object System.Security.SecurityException('Test tool failed its safety check, so it was not used.')) }
        $seen.Answers = @('retry', 'continue')
        $context = & $start (& $selection)
        Assert-Udp ((& $statuses $context) -eq 'Success,Failed,Success,Success' -and ($seen.Calls -join ',') -eq 'step1,step1,step2,step3' -and $seen.Asked[0] -eq 'Step 1 failed') 'A failed safety check is a failed step, with "Try again"'
        Assert-Udp ($seen.Order -eq 'point task ') 'UDP''s task for after a restart comes after the restore point, or a restore would bring it back'
        $seen.Do = @{}

        # "Stop here": nothing is left to look for.
        $seen.Do.step1 = { New-UdpStepResult -Status Failed -Message 'broken' }
        $seen.Answers = @('abort')
        $context = & $start (& $selection)
        Assert-Udp ((& $statuses $context) -eq 'Success,Failed,Skipped,Skipped' -and $seen.Scans -eq 3) "After ""Stop here"" the PC is not searched again for every step ($($seen.Scans))"
        $seen.Do = @{}

        # Cut off after the first step, and continued.
        $context = New-UdpTestContext
        $seen.Made = @('UDP point 1')
        $seen.Points = @([pscustomobject]@{ Name = 'UDP point 1'; Own = $true })
        $cut = {
            Start-UdpRunRecord -Context $context -Selection (& $selection) -Plan @(Get-UdpStepCatalog) -Before @{ Processes = 77 }
            $context.RunRecord.restorePoint = 'UDP point 1'
            foreach ($pair in @(@('restorepoint', 'Success'), @('step1', 'Success'), @('step2', 'Opened'))) { Set-UdpRunRecordStep -Context $context -Id $pair[0] -Status $pair[1] }
            $last = (Get-UdpState).LastRun
            $next = & $selection @(3)
            $next.Continues = $last
            return $next
        }
        $next = & $cut
        Assert-Udp (((Get-UdpOpenedSteps -LastRun $next.Continues) | ForEach-Object { $_.name }) -join ',' -eq 'Step 2') 'UDP knows which tool was open when the run was cut off'
        $context = & $start $next
        Assert-Udp ($seen.Made.Count -eq 1 -and $context.RestorePoint -eq 'UDP point 1' -and $context.Sync.Results[0].Message -like '*is kept*' -and (Get-UdpState).LastRun.restorePoint -eq 'UDP point 1') 'A continued run keeps its first restore point instead of making one in the middle'
        $next = & $cut
        $seen.Points = @()
        $context = & $start $next
        $last = (Get-UdpState).LastRun
        Assert-Udp ($seen.Made[-1] -like '*late' -and $last.restorePoint -eq 'UDP point 1' -and $context.Sync.RestoreLate -and [datetime]$last.started -le [datetime]$last.date) 'If that one is gone, the new one says that it is late'
        [void](& $cut)
        $before = Test-UdpRunCutOff -LastRun (Get-UdpState).LastRun
        Set-UdpRunDeclined
        Assert-Udp ($before -and -not (Test-UdpRunCutOff -LastRun (Get-UdpState).LastRun)) 'A run that you do not want to continue is not offered again'
        Assert-Udp (Test-UdpReportPending -LastRun (Get-UdpState).LastRun) 'but there is still a report about what it has changed'

        # A tool that UDP installed only for the run.
        $context = New-UdpTestContext
        $id = $config.tools.bcu.winget
        Register-UdpCleanup -Context $context -Id $id -Name 'Tool' -Entry 'Tool*'
        Register-UdpCleanup -Context $context -Id $id -Name 'Tool' -Entry 'Tool*'
        $known = @((Get-UdpState).Cleanup).Count
        $context = & $start (& $selection @(1))
        $left = "$($context.Sync.LeftTools) $((Get-UdpState).Cleanup.Count)"
        $seen.Kept = 'gone'
        $context = & $start (& $selection @(1))
        Assert-Udp ($known -eq 1 -and $left -eq 'Tool 1' -and $seen.Uninstalls.Count -eq 2 -and (Get-UdpState).Cleanup.Count -eq 0 -and $context.OwnTools -contains 'Tool*') 'A tool for one run only is removed by a later run if it did not work at once'
        Register-UdpCleanup -Context $context -Id 'Mozilla.Firefox' -Name 'Firefox' -Entry 'x'
        Register-UdpCleanup -Context $context -Id $id -Name 'Tool' -Entry 'Tool*'
        Unregister-UdpCleanup -Id $id
        $seen.Uninstalls = @()
        $context = & $start (& $selection @(1))
        Assert-Udp ($seen.Uninstalls.Count -eq 0 -and (Get-UdpState).Cleanup.Count -eq 0) 'Nothing else is uninstalled, whatever state.json says, nor a tool that you want to keep now'

        # No task for after the restart.
        $seen.NoTask = $true
        $context = & $start (& $selection @(1))
        $seen.NoTask = $false
        Assert-Udp (-not $context.Sync.RestartReady -and $context.Sync.ReportScheduled -and (Get-UdpState).LastRun.reportPending) 'Without UDP''s task the report is not lost, only opened by hand'

        # Closed at once, in the middle of a step.
        $seen.Do.step2 = { $context = $script:UdpLogContext; $context.Sync.Aborted = $true; $context.Sync.StopNow = $true; throw (New-Object System.OperationCanceledException('Not finished: UDP was being closed.')) }
        $seen.Scans = 0
        $context = & $start (& $selection)
        $last = (Get-UdpState).LastRun
        Assert-Udp ((Test-UdpRunCutOff -LastRun $last) -and ((Get-UdpRemainingSteps -LastRun $last | ForEach-Object { $_.id }) -join ',') -eq 'step2,step3') 'A run that you close at once can be continued later'
        $seen.Do = @{}

        # An error that nobody expected: the steps before it are still shown.
        $seen.Do.step2 = { function Set-UdpRunRecordStep { throw 'out of memory' }; return New-UdpStepResult -Status Success -Message 'done' }
        $context = New-UdpTestContext
        & {
            function Invoke-UdpCleanup { param($Context) throw 'out of memory' }
            Invoke-UdpRunThread -Context $context -Selection (& $selection @(1, 2))
        }
        Assert-Udp ($context.Sync.Finished -and $context.Sync.FatalError -eq 'out of memory' -and @($context.Sync.Results).Count -eq 3) 'After an unexpected error, what was done before it is not lost'
        $seen.Do = @{}
        $context.Sync.Results = @(1)
        $context.Sync.RestorePoints = @('kept')
        $context.Sync.LastBoot = [datetime]'2026-12-31T08:00:00'
        Reset-UdpSync -Sync $context.Sync
        Assert-Udp ($null -eq $context.Sync.Results -and -not $context.Sync.Finished -and -not $context.Sync.FatalError -and $context.Sync.RestorePoints[0] -eq 'kept' -and $context.Sync.LastBoot) 'A second run in the same window starts from the beginning'
        Clear-UdpTestState
    }

    Test-UdpGroup 'Runs' 'Measuring and comparing' {
        $context = New-UdpTestContext
        $before = @{ Taken = '2026-12-31T10:00:00'; UptimeMinutes = 540; Processes = 200; RamUsedGB = 8.0; ServicesRunning = 120; StartupEntries = 9; DesktopPrograms = 50; StoreApps = 60; FreeDiskGB = 100; RestorePointsGB = 1 }
        $after = @{ Taken = '2026-12-31T11:00:00'; UptimeMinutes = 6; Processes = 150; RamUsedGB = 4.0; ServicesRunning = 100; StartupEntries = 5; DesktopPrograms = 45; StoreApps = 40; FreeDiskGB = 101; RestorePointsGB = 2 }
        $better = { param($Rows) (@($Rows | Where-Object { $_.Better -eq $true } | ForEach-Object { ($_.Label -split ' ')[0..1] -join ' ' })) -join ',' }
        $long = & $better @(Get-UdpReportRows -Before $before -After $after)
        $notes = Get-UdpReportNotes -Before $before -After $after
        $before.UptimeMinutes = 5
        $fresh = & $better @(Get-UdpReportRows -Before $before -After $after)
        Assert-Udp ($long -eq 'Desktop programs,Store apps,Startup entries,Free space' -and $notes -like '*9 hours*A restart alone already ends*') 'What a restart alone changes is not called an improvement'
        Assert-Udp ($fresh -like '*Running processes,Running services,RAM in*' -and (Get-UdpReportNotes -Before $before -After $after) -like '*can be compared*') 'but it is when the PC was freshly started before the run'
        $after.UptimeMinutes = 300
        $after.Taken = '2026-12-31T16:30:00'
        $late = "$(& $better @(Get-UdpReportRows -Before $before -After $after)) $(Get-UdpReportNotes -Before $before -After $after)"
        $after.UptimeMinutes = 20
        $after.Taken = '2026-12-31T10:10:00'
        $same = "$(& $better @(Get-UdpReportRows -Before $before -After $after)) $(Get-UdpReportNotes -Before $before -After $after)"
        $after.UptimeMinutes = 6
        $after.Taken = '2026-12-31T11:00:00'
        Assert-Udp ($late -notlike '*Running*can be compared*' -and $late -like 'Desktop programs,Store apps,Startup entries,Free space*before the second measurement*' -and $same -like 'Desktop programs,Store apps,Startup entries,Free space*has not been restarted since the run*') 'nor is a measurement hours later, or without any restart'
        & {
            function Get-CimInstance { param($ClassName, $Filter, $ErrorAction) throw 'WMI is broken' }
            function Get-UdpInstalledStoreApps { throw 'the service is stopped' }
            $empty = Get-UdpSnapshot
            Assert-Udp ($null -eq $empty.RamUsedGB -and $null -eq $empty.StoreApps -and $null -eq $empty.UptimeMinutes -and $empty.Processes -gt 0 -and @(Get-UdpReportRows -Before $empty -After $after | Where-Object { $_.Label -like 'RAM*' -or $_.Label -like 'Store*' }).Count -eq 0) 'What Windows does not say is left out, never shown as zero'
            $readings = [hashtable]::Synchronized(@{ Count = 0; Cpu = $null; Ram = $null; UptimeMinutes = 0; Stop = $false; Error = $null; OwnPoints = -1 })
            [void](Start-UdpTestThread -Arguments $readings -Script { param($Readings) Start-Sleep -Milliseconds 700; $Readings.Stop = $true })
            function Get-UdpRestorePoints { throw 'no' }
            Invoke-UdpReportSampler -Context $context -Readings $readings
            Assert-Udp ($readings.Count -eq 0 -and $readings.Error -eq 'WMI is broken') 'The window learns that Windows does not say how busy it is'
        }

        # The questions about the PC before the window opens.
        & {
            function Get-CimInstance { param($ClassName, $OperationTimeoutSec, $ErrorAction) throw 'WMI is broken' }
            function Test-UdpInternet { return $true }
            function Get-UdpWingetPath { return $null }
            function Get-UdpOtherAccount { param($StartedBy) return $null }
            $system = New-UdpSystem
            Update-UdpSystem -Context $context -System $system -StartedBy $me
            $order = New-Object System.Collections.ArrayList
            & {
                function Get-UdpOtherAccount { param($StartedBy) [void]$order.Add('account') }
                function Get-UdpWindowsInfo { [void]$order.Add('Windows'); throw 'x' }
                function Get-UdpWingetPath { [void]$order.Add('winget') }
                Update-UdpSystem -Context $context -System (New-UdpSystem) -StartedBy $me
            }
            Assert-Udp ($order[0] -eq 'account' -and $order -contains 'winget') 'Whose account it is comes first, before questions that can take long'
            Assert-Udp ($system.Build -ge 10240 -and $system.Internet -and $system.Open.Count -eq 0 -and -not $system.NvidiaGpu -and (Get-UdpTestLog -Context $context) -like '*did not say anything about the graphics card: WMI is broken*') 'One question without an answer does not stop the others'
            function Start-UdpBackground { param($Context, $Function, $Parameters) $Parameters.System.Open = @('winget', 'the internet'); return @{ Shell = $null; Handle = @{ IsCompleted = $true }; Shared = @{ Done = $false; Result = $null; Error = $null }; ErrorsSeen = 0 } }
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $system = Get-UdpCheckedSystem -Context $context -Seconds 1
            Assert-Udp ($watch.Elapsed.TotalSeconds -lt 5 -and $system.IsSupportedOS -and -not $system.Internet -and (Get-UdpTestLog -Context $context) -like '*still open after 1 seconds*winget, the internet*') 'UDP opens in any case, also when Windows does not answer'
        }
        $info = Get-UdpWindowsInfo
        Assert-Udp ($info.Build -eq [Environment]::OSVersion.Version.Build -or [Environment]::OSVersion.Version.Build -eq 9200) "The version of Windows comes from the registry ($($info.OSCaption), $($info.Build).$($info.UBR))"
        $entries = @(Get-UdpUninstallEntries)
        Assert-Udp ($entries.Count -gt 0 -and @($entries | Where-Object { -not $_.Name -or -not $_.Id }).Count -eq 0) "Windows' list of programs is read in one place ($($entries.Count))"
        if ($env:CI -eq 'true') {
            # A damaged entry, which ends PowerShell's own way of reading the list. Only on a PC that is thrown away.
            $key = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\UDP-test'
            $reg = Join-Path $workDir 'damaged.reg'
            [System.IO.File]::WriteAllText($reg, "Windows Registry Editor Version 5.00`r`n`r`n[HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Uninstall\UDP-test]`r`n""DisplayName""=""UDP test""`r`n""NoModify""=hex(4):01,00`r`n", [System.Text.Encoding]::Unicode)
            # reg.exe says on the error stream that it worked, and 'Stop' would end the check there.
            & { $ErrorActionPreference = 'Continue'; & "$env:SystemRoot\System32\reg.exe" import $reg 2>$null }
            $there = @(Get-UdpInstalledPrograms | Where-Object { $_.name -eq 'UDP test' }).Count
            & { $ErrorActionPreference = 'Continue'; & "$env:SystemRoot\System32\reg.exe" delete $key /f 2>$null | Out-Null }
            Assert-Udp ($there -eq 1) 'A damaged entry in it does not stop UDP'
        }
    }

    # ------------------------------------------------------------------ window
    if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        if ($Part -in 'All', 'Window') { Write-Host '  skip  the window checks need Windows PowerShell started with -STA' -ForegroundColor Yellow }
    }
    else {
        Test-UdpGroup 'Window' 'When something in a window goes wrong' {
            $context = New-UdpTestContext
            Initialize-UdpApplication -Root $root
            $said.Clear()
            $script:UdpErrors = @{}
            $seen = @{ Ticks = 0; After = $false }
            $frame = New-Object System.Windows.Threading.DispatcherFrame
            $timer = New-UdpTimer -Milliseconds 20 -Action { $seen.Ticks++; if ($seen.Ticks -ge 15) { $frame.Continue = $false; return }; if ($seen.Ticks -eq 3) { [System.IO.File]::ReadAllText('Z:\none\x.txt') } else { throw 'the same again' } }
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $end = New-UdpTimer -Milliseconds 500 -Action { if ($watch.Elapsed.TotalSeconds -ge 10) { $frame.Continue = $false } }
            $timer.Start()
            $end.Start()
            # A click, or anything else that WPF calls.
            $button = New-Object System.Windows.Controls.Button
            $button.Add_Click({ throw 'broken button' })
            $dispatcher = [System.Windows.Threading.Dispatcher]::CurrentDispatcher
            [void]$dispatcher.BeginInvoke([action] { $button.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) })
            [void]$dispatcher.BeginInvoke([action] { $seen.After = $true })
            [System.Windows.Threading.Dispatcher]::PushFrame($frame)
            $timer.Stop()
            $end.Stop()
            $log = Get-UdpTestLog -Context $context
            Assert-Udp ($seen.After -and $said.Count -eq 3 -and @($said -like '*broken button*').Count -eq 1) "An error in a click does not end the window ($($said.Count) messages)"
            Assert-Udp ($seen.Ticks -ge 15 -and @($said -like '*the same again*').Count -eq 1) "A timer goes on after an error, which is said only once ($($seen.Ticks) ticks)"
            Assert-Udp ($log -like '*Unexpected error in a window (1 times): the same again*' -and $log -like '*(10 times)*' -and $log -like '*Test-Safety.ps1*') 'The log has it with its place'
            $said.Clear()
            Invoke-UdpClick -Problem 'The page could not be opened.' -Action { throw 'no browser' }
            Assert-Udp ($said.Count -eq 1 -and $said[0] -like 'The page could not be opened.*no browser') 'What a button cannot do is said in plain words'
        }

        Test-UdpGroup 'Window' 'The first page' {
            $seen = @{ Jobs = @(); Opened = @() }
            function Start-UdpBackground { param($Context, $Function, $Parameters) $seen.Jobs += $Function; return @{ Shell = $null; Runspace = $null; Handle = @{ IsCompleted = $true }; Shared = @{ Done = $false; Result = $null; Error = $null }; ErrorsSeen = 0 } }
            function Show-UdpReportWindow { param($Context, $LastRun, [switch]$Measure, $Owner) $seen.Opened += "report $Measure" }
            function Unregister-UdpRestartTask { param($Context) $seen.Opened += 'task off' }
            $press = { param($Button) $script:Wizard.PageWatch = $null; $Button.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
            $context = New-UdpTestContext
            [void](Initialize-UdpWizard -Context $context)
            $w = $script:Wizard
            $page = { (Get-UdpVisiblePages)[$w.Index].Id }
            $hint = Get-UdpPageControl 'welcome' 'AgreeHint'

            & $press $w.Controls.NextButton
            $stays = (& $page) -eq 'welcome' -and $hint.Visibility -eq 'Visible'
            (Get-UdpPageControl 'welcome' 'AgreeCheck').IsChecked = $true
            $gone = $hint.Visibility
            & $press $w.Controls.NextButton
            Assert-Udp ($stays -and $gone -eq 'Collapsed' -and (& $page) -eq 'win11debloat') 'Next says what is missing instead of being grey, and then goes on'
            $w.Context.System.IsSupportedOS = $false
            Update-UdpWelcomeStatus
            Show-UdpPage -Index 0
            Assert-Udp (-not $w.Controls.NextButton.IsEnabled -and (Get-UdpPageControl 'welcome' 'PreflightWarningsText').Text -like 'UDP cannot run on this version of Windows*') 'On a Windows that UDP does not support, it goes no further and says why'
            $w.Context.System.IsSupportedOS = $true

            # The browser page remembers the ticks of each browser.
            $boxes = { @((Get-UdpPageControl 'browser' 'ExtensionsPanel').Children | ForEach-Object { [bool]$_.IsChecked }) -join ',' }
            (Get-UdpPageControl 'browser' 'ExtensionsPanel').Children[0].IsChecked = $false
            (Get-UdpPageControl 'browser' 'ChromeRadio').IsChecked = $true
            $chrome = & $boxes
            (Get-UdpPageControl 'browser' 'FirefoxRadio').IsChecked = $true
            Assert-Udp ($chrome -eq 'True,True' -and (& $boxes) -eq 'False,True') 'Looking at another browser does not lose your ticks'

            # A report that is still to come.
            $run = { param($Changes) $last = [ordered]@{ date = '2026-12-31T10:00:00'; version = '0.1.21'; finished = $true; selection = @{ Report = $true }; results = @(@{ id = 'restorepoint'; name = 'x'; status = 'Success' }); before = @{ Processes = 1 }; after = $null; reportPending = $true; reportFile = $null }; foreach ($key in $Changes.Keys) { $last[$key] = $Changes[$key] }; Save-UdpState -State @{ BrowserPolicies = @(); SystemPolicies = @(); LastRun = $last } }
            $button = Get-UdpPageControl 'welcome' 'OpenReportButton'
            & $run @{}
            $context.Sync.LastBoot = [datetime]'2026-12-31T08:00:00'
            Update-UdpReportCard
            $early = "$($button.Visibility) $((Get-UdpPageControl 'welcome' 'LastRunText').Text)"
            $context.Sync.LastBoot = [datetime]'2026-12-31T12:00:00'
            Update-UdpReportCard
            & $press $button
            Assert-Udp ($early -like 'Collapsed*comes after the next restart.' -and $button.Visibility -eq 'Visible' -and $seen.Opened[0] -eq 'report True') 'A report that was not shown yet can be opened here after the restart'

            # A run that was cut off.
            $answers.Clear()
            $said.Clear()
            & $run @{ finished = $false; reportPending = $false; results = @(@{ id = 'restorepoint'; name = 'x'; status = 'Success' }, @{ id = 'shutup10'; name = 'O&O ShutUp10++'; status = 'Opened' }, @{ id = 'bcu'; name = 'Bulk Crap Uninstaller'; status = 'NotRun' }); selection = @{ Report = $true; bcu = @{ Enabled = $true; Mode = 'RunOnce' }; shutup10 = @{ Mode = 'Gui' }; win11debloat = @{ Mode = 'Defaults' }; browser = @{ Browser = 'firefox' }; edge = @{}; nvcleanstall = @{}; autoruns = @{} } }
            $answers.Enqueue($true)
            Request-UdpContinue
            $summary = (& $page) -eq 'summary' -and $w.Selection.bcu.Enabled -and -not $w.Selection.shutup10.Enabled
            Assert-Udp ($summary -and $said[0] -like '*Still to do:*- Bulk Crap Uninstaller*Already open when it stopped*O&O ShutUp10++*') 'Continuing names the tool that was open, because only you know whether you were done'
            $w.Continues = $null
            $state = Get-UdpState
            $state.Cleanup = @(@{ Id = 'Test.Tool'; Name = 'Tool'; Entry = 'Tool*' })
            Save-UdpState -State $state
            $answers.Enqueue($false)
            Request-UdpContinue
            Request-UdpContinue
            Assert-Udp ($said.Count -eq 2 -and $seen.Jobs -contains 'Remove-UdpRunTools') 'After a "No" it is not asked again, and tools that UDP had installed for it go'

            # The revert button.
            $said.Clear()
            $done = @{ Result = @{ Removed = 2; Kept = @('Privacy Badger in Google Chrome: somebody has changed its policy since') }; Dry = $null }
            function Remove-UdpBrowserPolicies { param($Context) $done.Dry = $Context.DryRun; return $done.Result }
            (Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked = $true
            $answers.Enqueue($true)
            Invoke-UdpRevertClick
            $dry = $done.Dry
            (Get-UdpPageControl 'welcome' 'DryRunCheck').IsChecked = $false
            $answers.Enqueue($true)
            Invoke-UdpRevertClick
            Assert-Udp ($dry -and $said[1] -like 'Dry run: nothing was removed.*' -and -not $done.Dry -and $said[3] -like '2 removed.*Left as it is:*Privacy Badger*') 'The revert keeps to the dry run, and names what is left'

            # Somebody else's account.
            $said.Clear()
            $quiet = Confirm-UdpAccount -Context $context
            $context.System.OtherAccount = @{ Desktop = 'Anna'; Own = 'Boss' }
            $answers.Enqueue($false)
            $no = Confirm-UdpAccount -Context $context
            Assert-Udp ($quiet -and -not $no -and $said.Count -eq 1 -and $said[0] -like 'You are signed in as Anna, but Windows started UDP with the account Boss.*make Anna an administrator*') 'With the password of somebody else, UDP says whose account it would clean up'
            $context.System.OtherAccount = $null
            Clear-UdpTestState
        }

        Test-UdpGroup 'Window' 'The last page, and closing' {
            $seen = @{ Jobs = @() }
            function Start-UdpBackground { param($Context, $Function, $Parameters) $seen.Jobs += $Function; return @{ Shell = $null; Runspace = $null; Handle = @{ IsCompleted = $true }; Shared = @{ Done = $false; Result = $null; Error = $null }; ErrorsSeen = 0 } }
            $step = { param($Status, $Id = 'bcu') [pscustomobject]@{ Id = $Id; Name = $Id; Status = $Status; Message = 'why' } }
            $good = & $step 'Success' 'restorepoint'
            $bad = & $step 'Failed' 'restorepoint'
            $sync = { param($Changes = @{}) $new = New-UdpSync; foreach ($key in $Changes.Keys) { $new[$key] = $Changes[$key] }; $new }
            $text = { param($Results, $Changes = @{}, $DryRun = $false) (Get-UdpFinishText -Results $Results -Sync (& $sync $Changes) -DryRun $DryRun) -join '|' }
            Assert-Udp ((& $text @($good, (& $step 'Success'))) -eq 'All done|Every selected step has finished.') '"All done" is only said when it is true'
            Assert-Udp ((& $text @($bad, (& $step 'Failed'))) -like 'Finished with problems|1 step(s) failed*There is no restore point for this run*' -and (& $text @($good, (& $step 'Failed'))) -like '*With the restore point, Windows can put*' -and (& $text @($good, (& $step 'Failed')) @{ RestoreLost = $true }) -like '*There is no restore point*') 'A restore point is only promised when there is one'
            Assert-Udp ((& $text @($good, (& $step 'Failed')) @{ RestoreLate = $true }) -like '*from the middle of this run*one by one*') 'and one from the middle of a run promises no more than it can do'
            Assert-Udp ((& $text @($good, (& $step 'Skipped'), (& $step 'Success'))) -like 'Finished|1 step(s) were skipped*' -and (& $text @($good, (& $step 'Skipped'))) -like 'Nothing was done|*' -and (& $text @($good, (& $step 'Partial'))) -like '*something to check|*' -and (& $text @($good) @{ FatalError = 'x' }) -like 'The run stopped|*') 'Skipped steps, half-done steps and a broken run are called what they are'

            Assert-Udp ((& $text @($good, (& $step 'Success')) @{} $true) -like 'Dry run finished|Nothing was changed.*every action*' -and (& $text @($good, (& $step 'Failed')) @{} $true) -like '*1 step(s) would have failed*' -and (& $text @($good) @{ FatalError = 'x' } $true) -like 'The dry run stopped|Nothing was changed.*') 'A dry run says what would have failed'

            $context = New-UdpTestContext
            [void](Initialize-UdpWizard -Context $context)
            $w = $script:Wizard
            $visible = { param($Name) [string](Get-UdpPageControl 'finish' $Name).Visibility }
            $context.Sync.FatalError = 'out of memory'
            Show-UdpFinishPage
            Assert-Udp ((Get-UdpPageControl 'finish' 'ResultsPanel').Children.Count -eq 1 -and (& $visible 'RebootPanel') -eq 'Collapsed') 'After a crash there is no empty line, and no restart without a reason'
            $context.Sync.FatalError = $null
            $context.Sync.Results = @($good, (& $step 'Success'))
            $context.Sync.LeftTools = @('Bulk Crap Uninstaller')
            $context.Sync.ReportScheduled = $true
            $context.Sync.RestartReady = $false
            Show-UdpFinishPage
            Assert-Udp ((& $visible 'RebootPanel') -eq 'Visible' -and (Get-UdpPageControl 'finish' 'FinishWarningText').Text -like 'Bulk Crap Uninstaller: UDP had installed this for the run only*' -and (Get-UdpPageControl 'finish' 'ReportNote').Text -like '*start UDP again then and click "Show what changed"*') 'The last page names a tool that stayed, and how to get the report without UDP''s task'

            # From a dry run to the real one.
            $context.DryRun = $true
            $context.Sync.Finished = $true
            Show-UdpFinishPage
            $offered = & $visible 'RealRunPanel'
            Start-UdpRealRun
            Assert-Udp ($offered -eq 'Visible' -and -not $context.DryRun -and (Get-UdpVisiblePages)[$w.Index].Id -eq 'summary' -and $w.Controls.NextButton.Content -eq 'Start' -and $w.Controls.NextButton.Visibility -eq 'Visible' -and -not $context.Sync.Finished) 'After a dry run the same can be done for real'
            (Get-UdpPageControl 'summary' 'ReportCheck').IsChecked = $false
            Start-UdpWizardRun
            $w.Runner.Shared.Done = $true
            $w.Runner.Shared.Error = 'UDP could not be loaded'
            Update-UdpFromSync
            Assert-Udp (-not $w.Running -and (Get-UdpPageControl 'finish' 'FinishTitle').Text -eq 'The run stopped' -and $seen.Jobs[-1] -eq 'Invoke-UdpRunThread') 'A run whose thread dies does not leave you waiting'

            # Closing during a run: the real window, which is never shown.
            $w.Running = $true
            $w.CloseWhenDone = $false
            $said.Clear()
            $close = { $arguments = [System.ComponentModel.CancelEventArgs]::new(); $method = [System.Windows.Window].GetMethod('OnClosing', [System.Reflection.BindingFlags]'Instance, NonPublic'); [void]$method.Invoke($w.Window, [object[]](, $arguments)); $arguments.Cancel }
            $answers.Clear()
            foreach ($answer in $false, $true, $false, $true) { $answers.Enqueue($answer) }
            $first = & $close
            $asked = "$first $($context.Sync.Aborted)"
            $second = & $close
            $asked += ", $second $($context.Sync.Aborted) $($w.CloseWhenDone)"
            $third = & $close
            $asked += ", $third $($context.Sync.StopNow)"
            $fourth = & $close
            $asked += ", $fourth $($context.Sync.StopNow)"
            $script:Wizard.AskingToClose = $false
            function Request-UdpYesNo { param($Text, $Icon, $Default, $Owner) $w.Runner.Shared.Done = $true; $w.Runner.Shared.Error = ''; $context.Sync.Finished = $true; Update-UdpFromSync; return $false }
            $script:UdpErrors = @{}
            $said.Clear()
            $context.Sync.StopNow = $false
            $last = & $close
            Assert-Udp (-not $last -and -not $w.Running -and $said.Count -eq 0) 'A run that ends while UDP asks about closing closes it, without an error'
            Assert-Udp ($asked -eq 'True False, True True True, True False, False True') "Closing first lets the step finish; only a second yes ends it at once ($asked)"
            $w.Running = $false
        }

        Test-UdpGroup 'Window' 'Which restore point undoes what' {
            function Start-UdpBackground { param($Context, $Function, $Parameters) return @{ Shell = $null; Runspace = $null; Handle = @{ IsCompleted = $true }; Shared = @{ Done = $false; Result = $null; Error = $null }; ErrorsSeen = 0 } }
            $context = New-UdpTestContext
            Initialize-UdpApplication -Root $root
            Save-UdpState -State @{ BrowserPolicies = @(); SystemPolicies = @(); LastRun = @{ date = '2026-12-31T18:00:00'; finished = $true; results = @() } }
            $point = { param($Number, $Date, $Own = $true, $Late = $false, $Name = 'UDP (Ultimate Debloat Pack)') [pscustomobject]@{ Number = $Number; Name = $Name; Date = [datetime]$Date; Own = $Own; Late = $Late; Updated = $false } }
            $show = {
                param([object[]]$Points)
                $window = New-UdpRestoreWindow -Context $context
                Show-UdpRestoreList -Points $Points
                $list = @($script:UdpRestore.Controls.PointList.Children | ForEach-Object { "$(if ($_.IsChecked) { '*' })$($_.Tag.Number) $($_.Content.Text -replace '^[^:]+:\d\d: ')" })
                $window.Close()
                return ($list -join ' | ')
            }
            $one = & $show @((& $point 1 '2026-12-31T18:00:00'))
            Assert-Udp ($one -eq '*1 before UDP changed this PC') 'One run: before UDP changed this PC'
            $two = & $show @((& $point 5 '2026-12-31T18:00:00'), (& $point 1 '2026-12-20T10:00:00'))
            Assert-Udp ($two -like '`*5 before the last run of UDP (keeps what earlier runs had changed) | 1 before an earlier run of UDP (undoes all runs since then)') "Two runs are not both called that ($two)"
            Save-UdpState -State @{ BrowserPolicies = @(); SystemPolicies = @(); LastRun = @{ date = '2026-12-31T18:00:00'; started = '2026-12-31T12:00:00'; restorePoint = 'UDP (Ultimate Debloat Pack) 3'; finished = $true; results = @() } }
            $none = & $show @((& $point 8 '2026-12-31T15:00:00' $false $false 'Windows Update'), (& $point 2 '2026-12-28T10:00:00'))
            Assert-Udp ($none -like '`*2 before an earlier run of UDP (undoes all runs since then) | 8 Windows Update (made after*') "A last run without its own restore point is not taken for an earlier one, nor the middle of a run for its beginning ($none)"
            Save-UdpState -State @{ BrowserPolicies = @(); SystemPolicies = @(); LastRun = @{ date = '2026-12-31T18:00:00'; finished = $true; results = @() } }
            $cut = & $show @((& $point 6 '2026-12-31T19:00:00' $true $true), (& $point 5 '2026-12-31T18:00:00'), (& $point 7 '2026-12-31T20:00:00' $false $false 'Windows Update'))
            Assert-Udp ($cut -like '6 in the middle of a run*| `*5 before*| 7 Windows Update (made after*') "One from the middle of a run is never chosen by itself ($cut)"
            Clear-UdpTestState
        }

        Test-UdpGroup 'Window' 'The report window' {
            $seen = @{ Jobs = @(); Last = $null }
            function Start-UdpBackground { param($Context, $Function, $Parameters) $seen.Jobs += $Function; $seen.Parameters = $Parameters; $seen.Last = @{ Shell = $null; Runspace = $null; Handle = @{ IsCompleted = $true }; Shared = @{ Done = $false; Result = $null; Error = $null }; ErrorsSeen = 0 }; return $seen.Last }
            $context = New-UdpTestContext
            Initialize-UdpApplication -Root $root
            $before = @{ UptimeMinutes = 600; Processes = 200; RamUsedGB = 8; DesktopPrograms = 50 }
            $last = [pscustomobject]@{ date = '2026-12-31T10:00:00'; version = $config.project.version; before = [pscustomobject]$before; results = @(); reportPending = $true }
            Save-UdpState -State @{ BrowserPolicies = @(); SystemPolicies = @(); LastRun = $last }
            $window = New-UdpReportWindow -Context $context -LastRun $last
            $r = $script:UdpReport
            Start-UdpReportSampler
            $shared = $r.Sampler.Shared
            foreach ($i in 1..7) { $shared.Count = $i; $shared.Ram = 4 + $i / 100; $shared.Cpu = 5; $shared.UptimeMinutes = 6; Update-UdpReportWait }
            Assert-Udp ($r.Mode -eq 'measure' -and ($seen.Jobs -join ',') -eq 'Invoke-UdpReportSampler,Invoke-UdpReportMeasure' -and $seen.Parameters.RamGB -gt 4 -and $shared.Stop) 'Once Windows is quiet, the measurement starts, on a thread of its own'
            Update-UdpReportWait
            $waiting = $r.Mode
            $seen.Last.Shared.Error = 'the disk is full'
            $seen.Last.Shared.Done = $true
            Update-UdpReportWait
            Assert-Udp ($waiting -eq 'measure' -and $r.Controls.WaitText.Text -like 'The measurement failed: the disk is full*' -and $r.Controls.MeasureAgainButton.IsEnabled -and (Test-UdpReportPending -LastRun (Get-UdpState).LastRun)) 'If it fails, it can be tried again, and the report is not lost'
            Start-UdpReportMeasureAgain
            $r.Sampler.Shared.Error = 'WMI is broken'
            Update-UdpReportWait
            $seen.Last.Shared.Result = [ordered]@{ UptimeMinutes = 8; Processes = 150; RamUsedGB = $null; DesktopPrograms = 45 }
            $seen.Last.Shared.Done = $true
            Update-UdpReportWait
            Assert-Udp ($r.Mode -eq 'done' -and $seen.Parameters.RamGB -eq -1 -and $r.Controls.TableCard.Visibility -eq 'Visible' -and $r.Controls.Notes.Text -like '*10 hours*A restart alone*') 'Without an answer about RAM the rest is still compared'
            $r.Timer.Stop()
            $window.Close()
            Clear-UdpTestState
        }
    }
}
finally {
    if (Test-Path -LiteralPath $testKey) { Remove-Item -LiteralPath $testKey -Recurse -Force -ErrorAction SilentlyContinue }
    $code = Complete-UdpTest
}
exit $code
