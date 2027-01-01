# Starting UDP so that no other program or user on this PC can slip anything in. UDP runs as administrator,
# so everything it loads, runs or trusts has to come from a folder that only administrators can change:
#   %ProgramData%\UDP-run-<random>  UDP itself; made by src\Start\Loader.ps1, deleted when UDP closes
#   %ProgramData%\UDP               its data (state.json, logs, reports), the tools while a run needs them
#                                   (work), temporary files of everything it starts (temp) and the copy that
#                                   opens after a restart (app)
# UDP.ps1 loads this file before all others, so it uses nothing from them.

# ---------------------------------------------------------------- folders only administrators can change

# Windows itself, the administrators, and Windows' own installer. Written as SIDs: names are translated.
$script:UdpTrustedOwners = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')

# What nobody else may do to a folder with something of UDP in it: write (data, attributes, new files and
# folders), delete it or what is in it, change its rights, take it over, or "everything".
$script:UdpChangeRights = 0x500D0156

# UDP's data folder.
function Get-UdpDataFolder {
    return (Join-Path $env:ProgramData 'UDP')
}

# The rights of such a folder: administrators and Windows may change it, everybody may read it. By default
# any program can add files to a folder in %ProgramData%. S-1-3-4 is whoever owns what is made in there. On some
# PCs that is the account UDP runs with, and its other programs must not get more rights from that.
function New-UdpFolderRights {
    $rights = New-Object System.Security.AccessControl.DirectorySecurity
    $rights.SetAccessRuleProtection($true, $false)
    $rights.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')))
    foreach ($rule in @(@('S-1-5-18', 'FullControl'), @('S-1-5-32-544', 'FullControl'), @('S-1-3-4', 'ReadAndExecute'), @('S-1-5-32-545', 'ReadAndExecute'))) {
        $who = New-Object System.Security.Principal.SecurityIdentifier($rule[0])
        $rights.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($who, $rule[1], 'ContainerInherit, ObjectInherit', 'None', 'Allow')))
    }
    return $rights
}

function Test-UdpLink {
    param([Parameter(Mandatory)][string]$Path)
    return [bool]([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint)
}

# Was it made by an administrator? Not by the person's own account: all of their programs run with that one,
# without administrator rights. $AlsoTrust: an account that counts too.
function Test-UdpTrustedOwner {
    param([Parameter(Mandatory)][string]$Path, [string[]]$AlsoTrust)
    if ([System.IO.Directory]::Exists($Path)) { $rights = [System.IO.Directory]::GetAccessControl($Path, 'Owner') }
    else { $rights = [System.IO.File]::GetAccessControl($Path, 'Owner') }
    $owner = $rights.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
    return ($script:UdpTrustedOwners -contains $owner -or $AlsoTrust -contains $owner)
}

# Takes away what a file or folder allows by itself, so only the rights of the folder it is in count.
function Reset-UdpItemRights {
    param([Parameter(Mandatory)][string]$Path)
    $sids = [System.Security.Principal.SecurityIdentifier]
    $isFolder = [System.IO.Directory]::Exists($Path)
    if ($isFolder) { $rights = [System.IO.Directory]::GetAccessControl($Path, 'Access') } else { $rights = [System.IO.File]::GetAccessControl($Path, 'Access') }
    if (-not $rights.AreAccessRulesProtected -and $rights.GetAccessRules($true, $false, $sids).Count -eq 0) { return }
    $rights.SetAccessRuleProtection($false, $false)
    foreach ($rule in @($rights.GetAccessRules($true, $false, $sids))) { [void]$rights.RemoveAccessRuleSpecific($rule) }
    if ($isFolder) { [System.IO.Directory]::SetAccessControl($Path, $rights) } else { [System.IO.File]::SetAccessControl($Path, $rights) }
}

# Whether somebody who is no administrator could do one of the things in $Forbidden to a folder with these
# rights, as its owner for example. $New: or to what is made in there later.
function Test-UdpOpenRights {
    param([Parameter(Mandatory)][System.Security.AccessControl.DirectorySecurity]$Rights, [Parameter(Mandatory)][int]$Forbidden, [switch]$New)
    if ($script:UdpTrustedOwners -notcontains $Rights.GetOwner([System.Security.Principal.SecurityIdentifier]).Value) { return $true }
    # S-1-3-4: its owner, who is trusted.
    $trusted = $script:UdpTrustedOwners + 'S-1-3-4'
    foreach ($rule in $Rights.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -ne 'Allow' -or $trusted -contains $rule.IdentityReference.Value) { continue }
        # Rights that only count for what is made in there: "creator owner" is whoever made it.
        $inherited = [bool]($rule.PropagationFlags -band [System.Security.AccessControl.PropagationFlags]::InheritOnly)
        if ($inherited -and (-not $New -or $rule.IdentityReference.Value -eq 'S-1-3-0')) { continue }
        if ([int]$rule.FileSystemRights -band $Forbidden) { return $true }
    }
    return $false
}

# True when only administrators can change what is in this folder. Also looks at the folders above it: who
# may rename one of those could put another folder in its place.
function Test-UdpProtectedFolder {
    param([Parameter(Mandatory)][string]$Path)
    # Delete what is in it, change its rights, take it over; and everything (0x10000000).
    $empty = 0x40 -bor 0x40000 -bor 0x80000 -bor 0x10000000
    # The same, and delete or rename the folder itself, which nobody can do with a whole drive.
    $replace = $empty -bor 0x10000
    try {
        $folder = [System.IO.DirectoryInfo][System.IO.Path]::GetFullPath($Path)
        $forbidden = $script:UdpChangeRights
        while ($folder) {
            if (Test-UdpLink -Path $folder.FullName) { return $false }
            $rights = [System.IO.Directory]::GetAccessControl($folder.FullName, 'Owner, Access')
            if (Test-UdpOpenRights -Rights $rights -Forbidden $forbidden -New:($forbidden -eq $script:UdpChangeRights)) { return $false }
            $folder = $folder.Parent
            $forbidden = $replace
            if ($folder -and -not $folder.Parent) { $forbidden = $empty }
        }
        return $true
    }
    catch { return $false }
}

# Makes %ProgramData%\UDP ready and returns what was found on the way, for the log. Everybody can make a
# folder of that name before UDP runs for the first time, also a harmful program of the same person. So a link,
# or a folder that no administrator made, is moved aside, and the same goes for what is in it. Throws when that
# does not work: UDP must not run then, because it would trust what is in there.
function Initialize-UdpDataFolder {
    param([Parameter(Mandatory)][string]$Path, $Rights = (New-UdpFolderRights))
    $notes = @()
    $aside = '.not-trusted'
    $own = @()
    $keep = Test-Path -LiteralPath $Path
    if ($keep) {
        if ((Test-UdpLink -Path $Path) -or -not [System.IO.Directory]::Exists($Path) -or -not (Test-UdpTrustedOwner -Path $Path)) {
            $new = "$Path$aside-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            try { [System.IO.Directory]::Move($Path, $new) }
            catch { throw "The folder $Path was not made by UDP and cannot be moved out of the way ($($_.Exception.GetBaseException().Message)). Rename it, then start UDP again." }
            $notes += "The folder $Path was not made by an administrator of this PC. UDP does not use it: it is $new now."
            $keep = $false
        }
    }
    if ($keep) {
        # On PCs where the account owns what its administrator programs write, that is UDP's own, as long as
        # nobody else could write into this folder.
        $account = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $now = [System.IO.Directory]::GetAccessControl($Path, 'Owner, Access')
        if ($account.Owner -eq $account.User -and -not (Test-UdpOpenRights -Rights $now -Forbidden $script:UdpChangeRights -New)) { $own = @($account.User.Value) }
        [System.IO.Directory]::SetAccessControl($Path, $Rights)
    }
    else {
        # With its rights from the first moment on. Whoever was faster has made a folder of their own.
        if (-not (Test-Path -LiteralPath $Path)) { [void][System.IO.Directory]::CreateDirectory($Path, $Rights) }
        if ((Test-UdpLink -Path $Path) -or -not (Test-UdpTrustedOwner -Path $Path)) { throw "Another program is changing $Path right now. Start UDP again." }
    }

    # What was in there before the folder was protected.
    $folders = New-Object System.Collections.Queue
    $folders.Enqueue($Path)
    while ($folders.Count -gt 0) {
        foreach ($item in [System.IO.Directory]::GetFileSystemEntries($folders.Dequeue())) {
            if ($item -like "*$aside") { continue }
            $link = Test-UdpLink -Path $item
            if (-not $link -and (Test-UdpTrustedOwner -Path $item -AlsoTrust $own)) {
                Reset-UdpItemRights -Path $item
                if ([System.IO.Directory]::Exists($item)) { $folders.Enqueue($item) }
                continue
            }
            $new = "$item-$([guid]::NewGuid().ToString('N').Substring(0, 8))$aside"
            try {
                if ([System.IO.Directory]::Exists($item)) { [System.IO.Directory]::Move($item, $new) } else { [System.IO.File]::Move($item, $new) }
            }
            catch { throw "$item was not made by UDP and cannot be moved out of the way ($($_.Exception.GetBaseException().Message)). Delete it, then start UDP again." }
            $notes += "$item was not made by an administrator of this PC. UDP does not use it: it is $new now."
        }
    }
    return $notes
}

# An empty folder in there for the tools or for temporary files. What an earlier UDP has left in it goes first.
# Only the folder itself is judged: on a PC where everybody may change C:\ProgramData, UDP still has to start.
function New-UdpSafeFolder {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue }
    [void][System.IO.Directory]::CreateDirectory($Path, (New-UdpFolderRights))
    $now = [System.IO.Directory]::GetAccessControl($Path, 'Owner, Access')
    if ((Test-UdpLink -Path $Path) -or (Test-UdpOpenRights -Rights $now -Forbidden $script:UdpChangeRights -New)) { throw "Other programs can change the folder $Path, so UDP does not use it. Delete it, then start UDP again." }
}

# Setups unpack programs into the folder for temporary files and run them as administrator. Every program can
# write into the one of this account, so what UDP starts gets another one.
function Set-UdpTempFolder {
    $path = Join-Path (Get-UdpDataFolder) 'temp'
    Remove-UdpTempFolder
    if (-not (Test-Path -LiteralPath $path)) { New-UdpSafeFolder -Path $path }
    $env:TEMP = $path
    $env:TMP = $path
}

# Not while a program still runs from it: the setup of a driver, for example, which may go on after UDP.
function Remove-UdpTempFolder {
    $path = Join-Path (Get-UdpDataFolder) 'temp'
    if (-not (Test-Path -LiteralPath $path)) { return }
    foreach ($process in [System.Diagnostics.Process]::GetProcesses()) {
        $program = ''
        try { $program = [string]$process.MainModule.FileName } catch { }
        if ($program.StartsWith("$path\", [StringComparison]::OrdinalIgnoreCase)) { return }
    }
    Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
}

# Folders of UDPs that were cut off, by a power failure for example. Only UDP's own, and none that could
# belong to one that is starting right now.
function Remove-UdpOldRunFolders {
    param([Parameter(Mandatory)][string]$Own)
    foreach ($folder in [System.IO.Directory]::GetDirectories($env:ProgramData, 'UDP-run-*')) {
        try {
            if ($Own.StartsWith("$folder\", [StringComparison]::OrdinalIgnoreCase) -or [System.IO.Directory]::GetCreationTimeUtc($folder) -gt [DateTime]::UtcNow.AddHours(-1)) { continue }
            if (Test-UdpProtectedFolder -Path $folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction Stop }
        }
        catch { }
    }
}

# ---------------------------------------------------------------- environment

# Every user can set environment variables, also ones with the names of Windows' own, and a program that is
# started as administrator gets them. UDP finds Windows' programs and its own data through some of them, so
# those get the values that Windows itself knows.
function Reset-UdpEnvironment {
    $windows = [Environment]::GetFolderPath('Windows')
    $env:SystemRoot = $windows
    $env:windir = $windows
    $env:SystemDrive = [System.IO.Path]::GetPathRoot($windows).TrimEnd('\')
    $env:ComSpec = Join-Path $windows 'System32\cmd.exe'
    $env:ProgramData = [Environment]::GetFolderPath('CommonApplicationData')
    $env:ALLUSERSPROFILE = $env:ProgramData
    $env:ProgramFiles = [Environment]::GetFolderPath('ProgramFiles')
    if ([Environment]::Is64BitOperatingSystem) { ${env:ProgramFiles(x86)} = [Environment]::GetFolderPath('ProgramFilesX86') }
    # Programs and modules that somebody calls by their name only: the ones of the whole PC, never one that lies in
    # a folder of this account. Without the modules of PowerShell 7 too, which do not work in Windows PowerShell.
    $path = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($path) { $env:Path = $path }
    $env:PSModulePath = "$env:ProgramFiles\WindowsPowerShell\Modules;$(Join-Path $windows 'System32\WindowsPowerShell\v1.0\Modules')"
}

# Tells the one who started UDP that there is something to see now (Start-UdpElevated waits for it).
function Send-UdpStartSignal {
    param([string]$Name)
    if (-not $Name) { return }
    try {
        $signal = [System.Threading.EventWaitHandle]::OpenExisting($Name)
        [void]$signal.Set()
        $signal.Dispose()
    }
    # Closed already: nobody waits any more.
    catch { }
}

# ---------------------------------------------------------------- starting as administrator

# UDP's own files as the bytes of a ZIP archive, for Start-UdpElevated.
function Get-UdpOwnZip {
    param([Parameter(Mandatory)][string]$Root)
    Add-Type -AssemblyName System.IO.Compression
    $base = [System.IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
    $memory = New-Object System.IO.MemoryStream
    $archive = New-Object System.IO.Compression.ZipArchive($memory, [System.IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        foreach ($item in 'UDP.ps1', 'src', 'ui', 'config') {
            $files = @("$base$item")
            if ([System.IO.Directory]::Exists("$base$item")) { $files = [System.IO.Directory]::GetFiles("$base$item", '*', 'AllDirectories') }
            foreach ($file in $files) {
                $bytes = [System.IO.File]::ReadAllBytes($file)
                $stream = $archive.CreateEntry($file.Substring($base.Length).Replace('\', '/')).Open()
                try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
            }
        }
    }
    finally { $archive.Dispose() }
    return , $memory.ToArray()
}

# Starts UDP as administrator from the bytes of its ZIP archive. The new PowerShell gets the loader (out of
# the same bytes) and their SHA256 on its command line, where no other program can change them any more.
# Returns nothing once UDP is starting, otherwise what went wrong, in plain words.
# Get.ps1 has exactly the same function, because it has to work without any other file. A test compares them.
function Start-UdpElevated {
    param([Parameter(Mandatory)][byte[]]$Zip, [string[]]$Switches, [switch]$ShowConsole)

    Add-Type -AssemblyName System.IO.Compression
    $loader = $null
    $archive = New-Object System.IO.Compression.ZipArchive((New-Object System.IO.MemoryStream(, $Zip)))
    try {
        $entry = $archive.GetEntry('src/Start/Loader.ps1')
        if ($entry) {
            $reader = New-Object System.IO.StreamReader($entry.Open())
            try { $loader = $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
    }
    finally { $archive.Dispose() }
    if (-not $loader) { return 'The latest release does not fit this start command yet. Try again in a few minutes.' }
    # One line, without its comments.
    $loader = @($loader -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }) -join ' '

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    $hash = [System.BitConverter]::ToString($sha256.ComputeHash($Zip)).Replace('-', '')
    $sha256.Dispose()

    # UDP sets this event as soon as there is something of it to see. An administrator with another account may
    # do that too.
    $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $name = "UDP-start-$([guid]::NewGuid().ToString('N'))"
    $security = New-Object System.Security.AccessControl.EventWaitHandleSecurity
    foreach ($id in $user, 'S-1-5-32-544') {
        $who = New-Object System.Security.Principal.SecurityIdentifier($id)
        $security.AddAccessRule((New-Object System.Security.AccessControl.EventWaitHandleAccessRule($who, 'FullControl', 'Allow')))
    }
    $created = $false
    $manual = [System.Threading.EventResetMode]::ManualReset
    if ($PSVersionTable.PSEdition -eq 'Core') { $signal = [System.Threading.EventWaitHandleAcl]::Create($false, $manual, $name, [ref]$created, $security) }
    else { $signal = New-Object System.Threading.EventWaitHandle($false, $manual, $name, [ref]$created, $security) }

    $folder = Join-Path ([System.IO.Path]::GetTempPath()) $name
    try {
        [void][System.IO.Directory]::CreateDirectory($folder)
        $file = Join-Path $folder 'UDP.zip'
        [System.IO.File]::WriteAllBytes($file, $Zip)
        # PowerShell ends a quoted text at curly quotes too, and a user name can have them.
        $quoted = $file -replace '([\u0027\u2018-\u201B])', '$1$1'
        $chosen = @($Switches | Where-Object { $_ } | ForEach-Object { "$_ = `$true;" }) -join ' '

        $start = New-Object System.Diagnostics.ProcessStartInfo
        $start.FileName = Join-Path ([Environment]::GetFolderPath('Windows')) 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $style = '-WindowStyle Hidden '
        if ($ShowConsole) { $style = '' }
        $start.Arguments = "-NoProfile -ExecutionPolicy Bypass -STA $style-Command `$p = @{ Zip = '$quoted'; Sha256 = '$hash'; Signal = '$name'; User = '$user'; Switches = @{ $chosen } }; $loader"
        $start.UseShellExecute = $true
        $start.Verb = 'runas'
        if (-not $ShowConsole) { $start.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden }
        try { $process = [System.Diagnostics.Process]::Start($start) }
        catch {
            $reason = $_.Exception.GetBaseException()
            # 1223: "No" at the administrator prompt, or nobody answered it.
            if ($reason -is [System.ComponentModel.Win32Exception] -and $reason.NativeErrorCode -eq 1223) { return 'UDP needs administrator rights, and the question of Windows about them was not answered with Yes.' }
            return "Windows did not start it: $($reason.Message)"
        }
        while (-not $signal.WaitOne(250)) {
            $ended = $false
            try { $ended = $process.HasExited } catch { }
            if (-not $ended -or $signal.WaitOne(0)) { continue }
            $code = ''
            try { $code = " (code $($process.ExitCode))" } catch { }
            # The loader has shown its own message.
            if ($code -eq ' (code 77)') { return 'The window that has just closed said why.' }
            if ($code -eq ' (code 0)') { return }
            return "Windows PowerShell ended$code before UDP could open. Often an antivirus or a rule of a company or school stops it. Look at the messages of your antivirus, then try again."
        }
        return
    }
    finally {
        $signal.Dispose()
        if ([System.IO.Directory]::Exists($folder)) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------- another account

# On a standard account, Windows asks for the name and password of an administrator, and UDP then runs with
# that person's account: their apps, their settings, their default browser. Returns both names, or nothing
# when it is one and the same account. $StartedBy: the SID of the one who started UDP, if that is known.
function Get-UdpOtherAccount {
    param([string]$StartedBy)
    $own = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $desktop = $StartedBy
    if (-not $desktop -or $desktop -eq $own) {
        # A terminal can have been opened with the other account already. The desktop belongs to the person.
        $session = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
        $explorer = @(Get-CimInstance -ClassName Win32_Process -Filter "Name = 'explorer.exe' AND SessionId = $session" -OperationTimeoutSec 10 -ErrorAction Stop)[0]
        if (-not $explorer) { return $null }
        $desktop = [string](Invoke-CimMethod -InputObject $explorer -MethodName GetOwnerSid -OperationTimeoutSec 10 -ErrorAction Stop).Sid
    }
    if (-not $desktop -or $desktop -eq $own) { return $null }
    $names = foreach ($sid in $desktop, $own) {
        try { ((New-Object System.Security.Principal.SecurityIdentifier($sid)).Translate([System.Security.Principal.NTAccount]).Value -split '\\')[-1] } catch { $sid }
    }
    return @{ Desktop = $names[0]; Own = $names[1] }
}
