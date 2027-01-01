# The first thing that runs with administrator rights. It is never started as a file: Start-UdpElevated
# (Get.ps1 and src\Core\Start.ps1) puts this text on the command line of the new PowerShell, because any
# program of the signed-in user can change a file between its check and the administrator prompt.
# It copies UDP.zip into a new folder that only administrators can write to, compares the copy with the
# SHA256 from the same command line, unpacks it there and runs UDP.ps1. When UDP closes, the folder goes.
#
# $p: Zip, Sha256, Signal (an event that says "I have what I need"), User (who started UDP), Switches.
# Rules for this text, because it becomes one line: comments have a line of their own, every statement ends
# with a semicolon, and there are no double quotes. tests\Test-Safety.ps1 checks that.

$ErrorActionPreference = 'Stop';
$folder = $null;
$code = 1;
try {
    $folder = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) ('UDP-run-' + [guid]::NewGuid().ToString('N'));
    # Owner: the administrators. They and Windows itself may change it, everybody else may only read it, also
    # whoever owns a file in it (OW).
    $rights = New-Object System.Security.AccessControl.DirectorySecurity;
    $rights.SetSecurityDescriptorSddlForm('O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;OW)(A;OICI;0x1200a9;;;BU)');
    [void][System.IO.Directory]::CreateDirectory($folder, $rights);

    $zip = Join-Path $folder 'UDP.zip';
    [System.IO.File]::Copy($p.Zip, $zip);
    $sha256 = [System.Security.Cryptography.SHA256]::Create();
    $actual = [System.BitConverter]::ToString($sha256.ComputeHash([System.IO.File]::ReadAllBytes($zip))).Replace('-', '');
    if ($actual -ne $p.Sha256) { throw 'its files were changed after they had been checked. Please start it again.'; };

    Add-Type -AssemblyName System.IO.Compression.FileSystem;
    $files = Join-Path $folder 'files';
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $files);
    [System.IO.File]::Delete($zip);

    $switches = $p.Switches;
    & (Join-Path $files 'UDP.ps1') @switches -StartedBy $p.User -Signal $p.Signal;
    $code = $LASTEXITCODE;
}
catch {
    $text = 'UDP could not start: ' + $_.Exception.Message;
    try { Add-Type -AssemblyName PresentationFramework; [void][System.Windows.MessageBox]::Show($text, 'UDP', 'OK', 'Error'); } catch { Write-Host $text; };
    # For Start-UdpElevated: the person has been told already.
    $code = 77;
}
finally {
    if ($folder -and [System.IO.Directory]::Exists($folder)) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue; };
};
# Not "exit": that waits for every thread, also for one whose question Windows never answers.
[Environment]::Exit($code);
