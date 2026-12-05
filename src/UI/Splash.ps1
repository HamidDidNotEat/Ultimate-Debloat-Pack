# A small "UDP is starting" window, shown right after the administrator prompt. Loading UDP and
# checking the PC take a few seconds (longer on a new or busy PC) and UDP's console is hidden, so
# without it nothing would be on screen until the wizard appears. It closes as soon as the wizard
# or the report window is first drawn. UDP.ps1 loads this file before the others, so it keeps no
# state of its own: the window is kept in the context (Splash).

function Show-UdpSplash {
    param([Parameter(Mandatory)][string]$Root, [string]$Text = 'Starting...')

    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    $brush = { param([string]$Color) New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($Color)) }

    $window = New-Object System.Windows.Window
    $window.Title = 'UDP'
    $window.WindowStyle = 'None'
    $window.ResizeMode = 'NoResize'
    $window.SizeToContent = 'WidthAndHeight'
    $window.WindowStartupLocation = 'CenterScreen'
    $window.Background = & $brush '#1F2937'
    $window.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')

    $row = New-Object System.Windows.Controls.StackPanel
    $row.Orientation = 'Horizontal'
    $row.Margin = New-Object System.Windows.Thickness(24, 20, 32, 20)

    $logoPath = Join-Path $Root 'ui\logo.png'
    if (Test-Path -LiteralPath $logoPath) {
        $bitmap = New-Object System.Windows.Media.Imaging.BitmapImage
        $bitmap.BeginInit()
        $bitmap.UriSource = New-Object System.Uri($logoPath)
        $bitmap.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bitmap.EndInit()
        $image = New-Object System.Windows.Controls.Image
        $image.Source = $bitmap
        $image.Width = 48
        $image.Height = 48
        $image.Margin = New-Object System.Windows.Thickness(0, 0, 16, 0)
        $image.VerticalAlignment = 'Center'
        [void]$row.Children.Add($image)
        $window.Icon = $bitmap
    }

    $texts = New-Object System.Windows.Controls.StackPanel
    $texts.VerticalAlignment = 'Center'
    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = 'Ultimate Debloat Pack'
    $title.FontSize = 18
    $title.FontWeight = 'SemiBold'
    $title.Foreground = & $brush '#FFFFFF'
    $status = New-Object System.Windows.Controls.TextBlock
    $status.Text = $Text
    $status.FontSize = 13
    $status.Margin = New-Object System.Windows.Thickness(0, 4, 0, 0)
    $status.Foreground = & $brush '#9CA3AF'
    [void]$texts.Children.Add($title)
    [void]$texts.Children.Add($status)
    [void]$row.Children.Add($texts)

    $window.Content = $row
    $window.Tag = $status
    $window.Show()
    # Draw it now: UDP keeps this thread busy until its own window is ready.
    $window.Dispatcher.Invoke([action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
    return $window
}

function Set-UdpSplashText {
    param($Splash, [string]$Text)
    if (-not $Splash) { return }
    try {
        $Splash.Tag.Text = $Text
        $Splash.Dispatcher.Invoke([action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
    }
    catch { }
}

function Close-UdpSplash {
    param([hashtable]$Context)
    if (-not $Context -or -not $Context.Splash) { return }
    try { $Context.Splash.Close() } catch { }
    $Context.Splash = $null
}
