# The window with the instructions. While you work in a tool, that tool covers UDP's own window, so the
# instructions stay in a window of their own at the right edge of the screen, in front of the others.
# It must not be overlooked: a blue frame, at eye level, that blinks when it appears. It closes by
# itself together with the tool. What it shows comes from the run (Runner.ps1): the guide of the tool
# that is open (Sync.Guide), or a question about something you do outside UDP (Beside).

$script:UdpGuide = $null

# The part of the screen with UDP's window that the taskbar leaves free, in WPF's units.
function Get-UdpScreenArea {
    param([Parameter(Mandatory)]$Window)
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $handle = (New-Object System.Windows.Interop.WindowInteropHelper($Window)).Handle
        $source = [System.Windows.PresentationSource]::FromVisual($Window)
        if ($source -and $handle -ne [IntPtr]::Zero) {
            $area = [System.Windows.Forms.Screen]::FromHandle($handle).WorkingArea
            $units = $source.CompositionTarget.TransformFromDevice
            $corner = $units.Transform((New-Object System.Windows.Point($area.Left, $area.Top)))
            $opposite = $units.Transform((New-Object System.Windows.Point($area.Right, $area.Bottom)))
            return (New-Object System.Windows.Rect($corner, $opposite))
        }
    }
    catch { Write-UdpLog "Could not tell which screen UDP is on: $($_.Exception.Message)" -Level Detail }
    return [System.Windows.SystemParameters]::WorkArea
}

# About a quarter of the screen, but never too narrow to read or too wide for the tool next to it, and never
# wider than the screen.
function Get-UdpGuideWidth {
    param([double]$ScreenWidth)
    return [math]::Min($ScreenWidth, [math]::Max(340, [math]::Min(480, [math]::Round($ScreenWidth * 0.27))))
}

# In the middle of the screen's height. The corner at the bottom is where Windows shows its own small
# messages, which nobody reads.
function Get-UdpGuideTop {
    param($Area, [double]$Height)
    return $Area.Top + [math]::Max(0, ($Area.Height - $Height) / 2)
}

# Draws your eye to the window: its frame changes to orange and back a few times, slowly. Not when
# Windows' animations are switched off.
function Start-UdpGuideBlink {
    $g = $script:UdpGuide
    if (-not $g -or -not [System.Windows.SystemParameters]::ClientAreaAnimation) { return }
    $app = [System.Windows.Application]::Current
    $brush = New-Object System.Windows.Media.SolidColorBrush($app.FindResource('AccentBrush').Color)
    $time = New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds(450))
    $blink = New-Object System.Windows.Media.Animation.ColorAnimation($app.FindResource('WarningBorderBrush').Color, $time)
    $blink.AutoReverse = $true
    $blink.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior([double]4)
    $g.Controls.Frame.BorderBrush = $brush
    $g.Controls.Band.Background = $brush
    $brush.BeginAnimation([System.Windows.Media.SolidColorBrush]::ColorProperty, $blink)
}

# What the window should show right now, or nothing.
function Get-UdpCurrentGuide {
    $sync = $script:Wizard.Context.Sync
    $guide = $sync.Guide
    if ($guide) { return $guide }
    $request = $sync.Request
    if ($request -and $request.Beside) { return $request }
    return $null
}

# Builds the window without showing it.
function New-UdpGuideWindow {
    param([Parameter(Mandatory)]$Guide)

    Close-UdpGuideWindow
    $main = $script:Wizard.Window
    $window = Import-UdpXaml -Path (Join-Path $script:Wizard.Context.Root 'ui\Guide.xaml')
    $controls = @{}
    foreach ($name in 'Frame', 'Band', 'TitleText', 'BodyPanel', 'ButtonPanel', 'FrontCheck', 'Scroll') { $controls[$name] = $window.FindName($name) }
    $window.Icon = $main.Icon
    $window.Title = "UDP instructions: $($Guide.Title)"
    $controls.TitleText.Text = $Guide.Title
    Add-UdpFormattedText -Panel $controls.BodyPanel -Text $Guide.Body
    if ($Guide.Buttons) { Add-UdpRequestButtons -Panel $controls.ButtonPanel -Buttons $Guide.Buttons }

    # As high as its text. The place follows as soon as that is known.
    $area = Get-UdpScreenArea -Window $main
    $window.Width = Get-UdpGuideWidth -ScreenWidth $area.Width
    $window.MaxHeight = $area.Height
    $window.Left = $area.Right - $window.Width
    $window.Top = $area.Top

    $script:UdpGuide = @{ Guide = $Guide; Window = $window; Controls = $controls; Area = $area; Closing = $false }
    $controls.FrontCheck.Add_Checked({ $script:UdpGuide.Window.Topmost = $true })
    $controls.FrontCheck.Add_Unchecked({ $script:UdpGuide.Window.Topmost = $false })
    $window.Add_Loaded({ if ($script:UdpGuide) { $script:UdpGuide.Window.Top = Get-UdpGuideTop -Area $script:UdpGuide.Area -Height $script:UdpGuide.Window.ActualHeight } })
    $window.Add_ContentRendered({
            Update-UdpGuideArea
            Start-UdpGuideBlink
        })
    foreach ($event in 'LocationChanged', 'StateChanged') { $window."Add_$event"({ Update-UdpGuideArea }) }
    $window.Add_SizeChanged({ Update-UdpGuideArea })
    $window.Add_Closed({ Complete-UdpGuideWindow })
    return $window
}

function Show-UdpGuideWindow {
    param([Parameter(Mandatory)]$Guide)
    (New-UdpGuideWindow -Guide $Guide).Show()
}

# Tells the run which part of the screen the window takes, in pixels (Move-UdpWindowBeside).
function Update-UdpGuideArea {
    $g = $script:UdpGuide
    if (-not $g) { return }
    $sync = $script:Wizard.Context.Sync
    try {
        if ($g.Window.WindowState -ne 'Normal' -or -not $g.Window.IsVisible) { $sync.GuideArea = $null; return }
        $pixels = [System.Windows.PresentationSource]::FromVisual($g.Window).CompositionTarget.TransformToDevice
        $sync.GuideScale = $pixels.M11
        $corner = $pixels.Transform((New-Object System.Windows.Point($g.Window.Left, $g.Window.Top)))
        $opposite = $pixels.Transform((New-Object System.Windows.Point(($g.Window.Left + $g.Window.ActualWidth), ($g.Window.Top + $g.Window.ActualHeight))))
        $sync.GuideArea = New-Object System.Windows.Rect($corner, $opposite)
    }
    catch { $sync.GuideArea = $null }
}

# Closed by UDP, because the tool is closed or the question is answered.
function Close-UdpGuideWindow {
    if (-not $script:UdpGuide) { return }
    $script:UdpGuide.Closing = $true
    $script:UdpGuide.Window.Close()
}

# After the window is gone. When you closed it yourself, a question that still needs an answer goes on
# in UDP's own window; the guide of a tool can be opened again there, on the Run page.
function Complete-UdpGuideWindow {
    $g = $script:UdpGuide
    $script:UdpGuide = $null
    $w = $script:Wizard
    $w.Context.Sync.GuideArea = $null
    if (-not $g -or $g.Closing) { return }
    $request = $w.Context.Sync.Request
    if ($request -and $request.Id -eq $g.Guide.Id) { Show-UdpOverlay -Request $request }
}

# The button "Show the instructions" on the Run page.
function Show-UdpGuideAgain {
    if ($script:UdpGuide) {
        Show-UdpWindowInFront -Window $script:UdpGuide.Window -Stay:([bool]$script:UdpGuide.Controls.FrontCheck.IsChecked)
        Start-UdpGuideBlink
        return
    }
    $guide = Get-UdpCurrentGuide
    if ($guide) { Show-UdpGuideWindow -Guide $guide }
}

# Called several times a second during a run: the window comes and goes with what the run is doing.
function Update-UdpGuide {
    $w = $script:Wizard
    $guide = Get-UdpCurrentGuide
    $box = Get-UdpPageControl 'run' 'GuideBox'
    if (-not $guide) {
        if (-not $w.GuideId) { return }
        $w.GuideId = $null
        $box.Visibility = 'Collapsed'
        Close-UdpGuideWindow
        return
    }
    if ($w.GuideId -eq $guide.Id) { return }
    $w.GuideId = $guide.Id
    $text = 'Your turn: follow the instructions in the blue window on the right side of the screen.'
    if (-not $guide.Beside) { $text = "$($guide.Title) has a window of its own, and its instructions stay on screen in the blue window on the right. When you close $($guide.Title), UDP goes on by itself." }
    (Get-UdpPageControl 'run' 'GuideBoxText').Text = $text
    $box.Visibility = 'Visible'
    Show-UdpGuideWindow -Guide $guide
}
