# What all of UDP's windows share: loading XAML, small building blocks, the rows of a list of steps, and what
# happens when something in a window goes wrong.

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# ---------------------------------------------------------------- building blocks

function Import-UdpXaml {
    param([Parameter(Mandatory)][string]$Path)
    $xml = New-Object System.Xml.XmlDocument
    $xml.Load($Path)
    $reader = New-Object System.Xml.XmlNodeReader($xml)
    return [System.Windows.Markup.XamlReader]::Load($reader)
}

# Styles are added to the application resources so every page can use them while it is loaded. Called before
# the first window of UDP is built, so the guard below is in place for all of them.
function Initialize-UdpApplication {
    param([Parameter(Mandatory)][string]$Root)
    Start-UdpErrorGuard
    $app = [System.Windows.Application]::Current
    if (-not $app) {
        $app = New-Object System.Windows.Application
        $app.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown
    }
    $app.Resources.MergedDictionaries.Add((Import-UdpXaml -Path (Join-Path $Root 'ui\Styles.xaml')))
}

function New-UdpBrush {
    param([string]$Color)
    return (New-Object System.Windows.Media.BrushConverter).ConvertFromString($Color)
}

function New-UdpTextBlock {
    param([string]$Text, [string]$Style = 'Body', [System.Windows.Thickness]$Margin)
    $block = New-Object System.Windows.Controls.TextBlock
    $block.Text = $Text
    $block.Style = [System.Windows.Application]::Current.FindResource($Style)
    if ($Margin) { $block.Margin = $Margin }
    return $block
}

# A tick box with a bold name and a short description.
function New-UdpChoiceBox {
    param([string]$Name, [string]$Description, [bool]$Checked)
    $label = New-Object System.Windows.Controls.TextBlock
    $label.TextWrapping = 'Wrap'
    $nameRun = New-Object System.Windows.Documents.Run($Name)
    $nameRun.FontWeight = 'SemiBold'
    [void]$label.Inlines.Add($nameRun)
    if ($Description) {
        $descriptionRun = New-Object System.Windows.Documents.Run(": $Description")
        $descriptionRun.Foreground = New-UdpBrush '#4B5563'
        [void]$label.Inlines.Add($descriptionRun)
    }
    $check = New-Object System.Windows.Controls.CheckBox
    $check.Content = $label
    $check.IsChecked = $Checked
    return $check
}

# One line of a list: a marker column (bullet or step number) and wrapped text with a hanging indent.
function New-UdpListItem {
    param([string]$Marker, [string]$Text)
    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness(4, 0, 0, 4)
    $markerColumn = New-Object System.Windows.Controls.ColumnDefinition
    $markerColumn.Width = New-Object System.Windows.GridLength(22)
    [void]$grid.ColumnDefinitions.Add($markerColumn)
    [void]$grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))
    $markerBlock = New-UdpTextBlock -Text $Marker -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
    $markerBlock.Foreground = New-UdpBrush '#2563EB'
    $markerBlock.FontWeight = 'SemiBold'
    $textBlock = New-UdpTextBlock -Text $Text -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
    [System.Windows.Controls.Grid]::SetColumn($textBlock, 1)
    [void]$grid.Children.Add($markerBlock)
    [void]$grid.Children.Add($textBlock)
    return $grid
}

# Shows the guides written in the step files. They use a few simple markers:
#   "## Title" heading, "- item" bullet, "1. step" numbered step, "> text" highlighted note.
# Any other line is a paragraph; text without markers (questions, errors) shows as plain paragraphs.
function Add-UdpFormattedText {
    param($Panel, [string]$Text)
    $Panel.Children.Clear()
    foreach ($line in ($Text -split "`r?`n")) {
        $trimmed = $line.Trim()
        if ($trimmed -eq '') { continue }
        if ($trimmed.StartsWith('## ')) {
            $top = 10
            if ($Panel.Children.Count -eq 0) { $top = 0 }
            [void]$Panel.Children.Add((New-UdpTextBlock -Text $trimmed.Substring(3) -Style 'SectionTitle' -Margin (New-Object System.Windows.Thickness(0, $top, 0, 4))))
        }
        elseif ($trimmed.StartsWith('- ')) {
            [void]$Panel.Children.Add((New-UdpListItem -Marker ([string][char]0x2022) -Text $trimmed.Substring(2)))
        }
        elseif ($trimmed -match '^(\d+)\.\s+(.+)$') {
            [void]$Panel.Children.Add((New-UdpListItem -Marker "$($Matches[1])." -Text $Matches[2]))
        }
        elseif ($trimmed.StartsWith('> ')) {
            $box = New-Object System.Windows.Controls.Border
            $box.Style = [System.Windows.Application]::Current.FindResource('InfoBox')
            $box.Margin = New-Object System.Windows.Thickness(0, 10, 0, 2)
            $box.Child = New-UdpTextBlock -Text $trimmed.Substring(2) -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
            [void]$Panel.Children.Add($box)
        }
        else {
            [void]$Panel.Children.Add((New-UdpTextBlock -Text $trimmed -Style 'Body'))
        }
    }
}

# Shrinks a window that is larger than the screen's usable area, so its title bar and its buttons
# stay in reach: a 1080p laptop at 150% scaling is only 672 units high.
function Set-UdpWindowFit {
    param([Parameter(Mandatory)]$Window, $Area = [System.Windows.SystemParameters]::WorkArea)
    foreach ($side in 'Width', 'Height') {
        if ($Window."Min$side" -gt $Area.$side) { $Window."Min$side" = $Area.$side }
        if ($Window.$side -gt $Area.$side) { $Window.$side = $Area.$side }
    }
}

# UDP's logo in the title bar and on the window itself.
function Set-UdpWindowLogo {
    param([Parameter(Mandatory)]$Window, [Parameter(Mandatory)]$Image, [Parameter(Mandatory)][string]$Root)
    $logo = Get-UdpLogo -Root $Root
    if (-not $logo) { return }
    $Window.Icon = $logo
    $Image.Source = $logo
}

# Brings UDP's window in front when you need to see it (a guide, a question, a tool just closed):
# restores it if it was minimized and puts it above other windows. Activate() alone is often
# ignored by Windows while another program has the focus, and never restores a minimized window.
# $Stay: it stays above the others.
function Show-UdpWindowInFront {
    param($Window, [switch]$Stay)
    if (-not $Window) { return }
    if ($Window.WindowState -eq 'Minimized') { $Window.WindowState = 'Normal' }
    $Window.Topmost = $false
    $Window.Topmost = $true
    $Window.Topmost = [bool]$Stay
    [void]$Window.Activate()
}

# Brings the window to the front when UDP is started a second time (src\Core\Instance.ps1).
$script:UdpShowListener = $null
function Start-UdpShowListener {
    param($Window, [hashtable]$Context)
    if (-not $Context.Instance -or -not $Context.Instance.Show) { return }
    $timer = New-UdpTimer -Milliseconds 500 -Action { if ($script:UdpShowListener.Event.WaitOne(0)) { Show-UdpWindowInFront -Window $script:UdpShowListener.Window } }
    $script:UdpShowListener = @{ Window = $Window; Event = $Context.Instance.Show; Timer = $timer }
    $timer.Start()
}

# ---------------------------------------------------------------- rows of a list of steps

$script:StatusGlyphs = @{
    Pending = @{ Glyph = [string][char]0xEA3A; Color = '#9CA3AF' }
    Running = @{ Glyph = [string][char]0xE768; Color = '#2563EB' }
    Success = @{ Glyph = [string][char]0xE73E; Color = '#16A34A' }
    Partial = @{ Glyph = [string][char]0xE7BA; Color = '#D97706' }
    Skipped = @{ Glyph = [string][char]0xE738; Color = '#D97706' }
    Failed  = @{ Glyph = [string][char]0xE711; Color = '#DC2626' }
}

function New-UdpStepRow {
    param([string]$Id, [string]$Name)
    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = New-Object System.Windows.Thickness(0, 4, 0, 4)
    $col1 = New-Object System.Windows.Controls.ColumnDefinition
    $col1.Width = New-Object System.Windows.GridLength(28)
    $col2 = New-Object System.Windows.Controls.ColumnDefinition
    [void]$grid.ColumnDefinitions.Add($col1)
    [void]$grid.ColumnDefinitions.Add($col2)

    $glyph = New-Object System.Windows.Controls.TextBlock
    $glyph.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe MDL2 Assets')
    $glyph.FontSize = 14
    $glyph.VerticalAlignment = 'Center'
    $glyph.Text = $script:StatusGlyphs.Pending.Glyph
    $glyph.Foreground = New-UdpBrush $script:StatusGlyphs.Pending.Color

    $stack = New-Object System.Windows.Controls.StackPanel
    $label = New-UdpTextBlock -Text $Name -Style 'Body' -Margin (New-Object System.Windows.Thickness(0))
    $label.FontWeight = 'SemiBold'
    $message = New-UdpTextBlock -Text '' -Style 'Muted' -Margin (New-Object System.Windows.Thickness(0))
    [void]$stack.Children.Add($label)
    [void]$stack.Children.Add($message)

    [System.Windows.Controls.Grid]::SetColumn($stack, 1)
    [void]$grid.Children.Add($glyph)
    [void]$grid.Children.Add($stack)
    return [pscustomobject]@{ Id = $Id; Root = $grid; Glyph = $glyph; Message = $message; Shown = '' }
}

# $Waiting: it is your turn, so the line under the name is blue instead of grey. Called several times a second
# during a run, so a row that shows all of it already is left alone.
function Set-UdpStepRowState {
    param($Row, [string]$Status, [string]$Message, [switch]$Waiting)
    $shown = "$Status|$([bool]$Waiting)|$Message"
    if ($Row.Shown -eq $shown) { return }
    $Row.Shown = $shown
    $style = $script:StatusGlyphs[$Status]
    if (-not $style) { $style = $script:StatusGlyphs.Pending }
    $Row.Glyph.Text = $style.Glyph
    $Row.Glyph.Foreground = New-UdpBrush $style.Color
    # For a screen reader, and when the mouse points at it: the sign alone says nothing in words.
    $Row.Glyph.ToolTip = $Status
    [System.Windows.Automation.AutomationProperties]::SetName($Row.Glyph, $Status)
    $Row.Message.Text = $Message
    $color = 'MutedBrush'
    if ($Waiting) { $color = 'AccentBrush' }
    $Row.Message.Foreground = [System.Windows.Application]::Current.FindResource($color)
}

# Shows what the run says about a step (Set-UdpStepState). While UDP works on something for longer, the
# line also has a clock, so you see that it is not stuck.
function Update-UdpStepRow {
    param($Row, $State)
    if (-not $State) { return }
    $text = [string]$State.Message
    if ($State.Status -eq 'Running' -and $text -and -not $State.Waiting) {
        $time = (Get-Date) - $State.Since
        if ($time.TotalSeconds -ge 10) { $text += ' ({0}:{1:00})' -f [math]::Floor($time.TotalMinutes), $time.Seconds }
    }
    Set-UdpStepRowState -Row $Row -Status $State.Status -Message $text -Waiting:([bool]$State.Waiting)
}

# ---------------------------------------------------------------- when something goes wrong

# An error in a click would close the window, and UDP with it, in the middle of a run too. So it is written to
# the log, said once, and the window stays open.
$script:UdpErrors = @{}
$script:UdpErrorGuard = $false
function Start-UdpErrorGuard {
    if ($script:UdpErrorGuard) { return }
    $script:UdpErrorGuard = $true
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.add_UnhandledException({
            param($source, $eventArgs)
            $eventArgs.Handled = $true
            Show-UdpUnexpectedError -Exception $eventArgs.Exception
        })
}

# A timer of a window; every timer of UDP is made here. WPF never calls a timer again after an error in it,
# and the window would look frozen, so the error has to be caught before WPF sees it.
function New-UdpTimer {
    param([Parameter(Mandatory)][int]$Milliseconds, [Parameter(Mandatory)][scriptblock]$Action)
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds($Milliseconds)
    $timer.Tag = $Action
    $timer.Add_Tick({ try { & $this.Tag } catch { Show-UdpUnexpectedError -Exception $_.Exception } })
    return $timer
}

# A timer can have the same error several times a second. It is said only once, and logged now and then.
function Show-UdpUnexpectedError {
    param([Parameter(Mandatory)]$Exception)
    $reason = $Exception.GetBaseException().Message
    $script:UdpErrors[$reason] = [int]$script:UdpErrors[$reason] + 1
    $count = $script:UdpErrors[$reason]
    if ($count -in 1, 10, 100, 1000) {
        $place = ''
        if ($Exception.ErrorRecord) { $place = "`r`n$($Exception.ErrorRecord.ScriptStackTrace)" }
        Write-UdpLog "Unexpected error in a window ($count times): $reason$place" -Level Error
    }
    if ($count -eq 1) { Show-UdpMessage -Text "Something in UDP's window did not work:`r`n`r`n$reason`r`n`r`nUDP stays open, and a run goes on. If something looks wrong, close UDP and start it again. The log has the details." -Icon 'Warning' }
}

# A short message with one button, and a question with Yes and No ($Default: the button that has the
# keyboard). Every message of UDP's windows goes through here.
function Show-UdpMessage {
    param([Parameter(Mandatory)][string]$Text, [string]$Icon = 'Information')
    [void][System.Windows.MessageBox]::Show($Text, 'UDP', 'OK', $Icon)
}

function Request-UdpYesNo {
    param([Parameter(Mandatory)][string]$Text, [string]$Icon = 'Question', [ValidateSet('Yes', 'No')][string]$Default = 'Yes', $Owner)
    if ($Owner) { return ([System.Windows.MessageBox]::Show($Owner, $Text, 'UDP', 'YesNo', $Icon, $Default) -eq 'Yes') }
    return ([System.Windows.MessageBox]::Show($Text, 'UDP', 'YesNo', $Icon, $Default) -eq 'Yes')
}

# Runs something a button does that can fail because of Windows, and says so in plain words.
function Invoke-UdpClick {
    param([Parameter(Mandatory)][scriptblock]$Action, [Parameter(Mandatory)][string]$Problem)
    try { & $Action }
    catch {
        Write-UdpLog "$Problem $($_.Exception.Message)" -Level Warning
        Show-UdpMessage -Text "$Problem`r`n`r`n$($_.Exception.Message)" -Icon 'Warning'
    }
}

# UDP runs with the account of an administrator who is not the one at the screen (Get-UdpOtherAccount). Most
# people do not know that UDP would then clean up the wrong account. Returns whether to go on.
function Confirm-UdpAccount {
    param([Parameter(Mandatory)][hashtable]$Context)
    $other = $Context.System.OtherAccount
    if (-not $other) { return $true }
    Write-UdpLog "UDP runs with the account '$($other.Own)', but '$($other.Desktop)' is signed in." -Level Warning
    Close-UdpSplash -Context $Context
    $text = "You are signed in as $($other.Desktop), but Windows started UDP with the account $($other.Own).`r`n`r`n" +
    "UDP would work on the apps, settings and default browser of $($other.Own). Those of $($other.Desktop) would stay as they are; only what counts for the whole PC would change for both.`r`n`r`n" +
    "To clean up $($other.Desktop): sign in as $($other.Own), open Settings > Accounts > Other users, and make $($other.Desktop) an administrator. Then sign in as $($other.Desktop) and start UDP again. Afterwards you can change it back.`r`n`r`n" +
    "Go on with the account $($other.Own) anyway?"
    $goOn = Request-UdpYesNo -Text $text -Icon 'Warning' -Default 'No'
    Write-UdpLog "Go on with that account: $goOn" -Level Info
    return $goOn
}
