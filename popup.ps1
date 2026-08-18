<#
.SYNOPSIS
DSH approval popup (WPF notification-style dialog). Slides in from the right
edge of the screen (bottom-right corner), dark background with amber border,
rounded corners, Approve / Reject buttons, stacking for concurrent requests,
and a 3-second border pulse to draw attention — WITHOUT stealing keyboard
focus from whatever the user is doing.

.DESCRIPTION
Spawned by the dsh-host-approval-popup plugin (hidden console).
This file MUST stay UTF-8 with BOM so Windows PowerShell 5.1 decodes the
Chinese strings correctly.

.PARAMETER PayloadBase64
Base64 (UTF-8) JSON: { sessionId, approvalId, rpcId, title, toolName, reason, endpoint }
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$PayloadBase64
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($PayloadBase64)) {
    exit 2
}
try {
    $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($PayloadBase64))
    $p = $json | ConvertFrom-Json
} catch {
    exit 2
}

# --- options (from plugin config via payload.options; validated with fallback)
$script:Opt = @{}
$optDefaults = @{
    width = 380; height = 230; edge = 16; gap = 12; maxSlots = 8
    enterMs = 500; exitMs = 350; pulseMs = 400; pulseDurationMs = 3200; pollMs = 1000
    accent = '#F5C518'; background = '#141619'; rejectBackground = '#262A33'
    reasonBackground = '#1D2027'; reasonBorder = '#2C3039'
}
foreach ($key in $optDefaults.Keys) {
    $val = $null
    if ($null -ne $p.options) { $val = $p.options.$key }
    if ($null -eq $val) { $val = $optDefaults[$key] }
    $script:Opt[$key] = $val
}
foreach ($key in @('width', 'height', 'edge', 'gap', 'maxSlots', 'enterMs', 'exitMs', 'pulseMs', 'pulseDurationMs', 'pollMs')) {
    $ok = $false
    try {
        $n = [double]$script:Opt[$key]
        if ($n -gt 0 -and $n -le 100000) { $ok = $true }
    } catch {
        $ok = $false
    }
    if (-not $ok) { $script:Opt[$key] = $optDefaults[$key] }
}
foreach ($key in @('accent', 'background', 'rejectBackground', 'reasonBackground', 'reasonBorder')) {
    if ($script:Opt[$key] -notmatch '^#[0-9a-fA-F]{6}$') { $script:Opt[$key] = $optDefaults[$key] }
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# --- layout constants ------------------------------------------------------
$script:WinWidth = [int]$script:Opt['width']
$script:WinHeight = [int]$script:Opt['height']
$Edge = [int]$script:Opt['edge']
$Gap = [int]$script:Opt['gap']
$SlotMax = [int]$script:Opt['maxSlots']
$SlotFile = Join-Path $env:TEMP 'dsh-approval-popup-slots.json'

# --- cross-process slot allocation (bottom-right stack) --------------------
function Read-Slots {
    param([System.IO.FileStream]$Fs)
    $sr = New-Object System.IO.StreamReader($Fs, [System.Text.Encoding]::UTF8, $true, 1024, $true)
    $content = $sr.ReadToEnd()
    $sr.Close()
    $slots = @()
    if (-not [string]::IsNullOrWhiteSpace($content)) {
        try {
            $table = $content | ConvertFrom-Json
            $slots = @($table.slots)
        } catch {
            $slots = @()
        }
    }
    return , $slots
}

function Write-Slots {
    param([System.IO.FileStream]$Fs, [object[]]$Slots)
    $newJson = @{ slots = $Slots } | ConvertTo-Json -Compress
    $Fs.Position = 0
    $Fs.SetLength(0)
    $sw = New-Object System.IO.StreamWriter($Fs, (New-Object System.Text.UTF8Encoding($false)), 1024, $true)
    $sw.Write($newJson)
    $sw.Flush()
    $sw.Close()
}

function Test-PidAlive {
    param([int]$TargetPid)
    try {
        $null = [System.Diagnostics.Process]::GetProcessById($TargetPid)
        return $true
    } catch {
        return $false
    }
}

function Get-Slot {
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $fs = [System.IO.File]::Open($SlotFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        } catch {
            Start-Sleep -Milliseconds 80
            continue
        }
        try {
            $slots = Read-Slots -Fs $fs
            $alive = @()
            foreach ($s in $slots) {
                if (Test-PidAlive -TargetPid ([int]$s.pid)) { $alive += $s }
            }
            $used = @{}
            foreach ($s in $alive) { $used[[int]$s.slot] = $true }
            $slot = 0
            for ($i = 0; $i -lt $SlotMax; $i++) {
                if (-not $used.ContainsKey($i)) { $slot = $i; break }
            }
            $alive += @{ pid = $PID; slot = $slot; at = (Get-Date).ToString('o') }
            Write-Slots -Fs $fs -Slots $alive
            return $slot
        } finally {
            $fs.Close()
        }
    }
    return 0
}

function Release-Slot {
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        try {
            $fs = [System.IO.File]::Open($SlotFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        } catch {
            Start-Sleep -Milliseconds 80
            continue
        }
        try {
            $slots = Read-Slots -Fs $fs
            $remaining = @()
            foreach ($s in $slots) {
                if ([int]$s.pid -ne $PID) { $remaining += $s }
            }
            Write-Slots -Fs $fs -Slots $remaining
            return
        } finally {
            $fs.Close()
        }
    }
}

$script:Slot = Get-Slot

# --- window ----------------------------------------------------------------
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowActivated="False" ShowInTaskbar="False"
        Width="380" Height="230" ResizeMode="NoResize"
        FontFamily="Microsoft YaHei UI">
  <Window.Resources>
    <Style x:Key="RoundBtn" TargetType="Button">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" CornerRadius="8"
                    Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.85"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Opacity" Value="0.7"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="RoundTextBox" TargetType="TextBox">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="Bd" CornerRadius="10"
                    Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}">
              <ScrollViewer x:Name="PART_ContentHost" Margin="10,8"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid>
    <Border x:Name="Root" CornerRadius="14" Background="#141619"
            BorderBrush="#F5C518" BorderThickness="2">
      <Border.Effect>
        <DropShadowEffect x:Name="CardShadow" BlurRadius="22" ShadowDepth="3" Opacity="0.6" Color="#000000"/>
      </Border.Effect>
      <Grid>
        <Border x:Name="PulseMask" CornerRadius="14" Background="#66F5C518"
                Opacity="0" IsHitTestVisible="False"/>
        <Grid Margin="18,14,18,14">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid Grid.Row="0">
        <TextBlock x:Name="TitleText" Margin="0,0,30,0" FontSize="15" FontWeight="Bold"
                   Foreground="#FFFFFF" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
        <Button x:Name="CloseBtn" Width="26" Height="26" HorizontalAlignment="Right" VerticalAlignment="Top"
                Background="Transparent" BorderThickness="0" Foreground="#8A8F98" FontSize="15"
                Content="✕" Cursor="Hand" Style="{StaticResource RoundBtn}"/>
      </Grid>
      <TextBlock x:Name="ToolText" Grid.Row="1" Margin="0,7,0,0" FontSize="11.5" FontWeight="SemiBold"
                 Foreground="#F5C518" TextTrimming="CharacterEllipsis"/>
      <TextBox x:Name="ReasonText" Grid.Row="2" Margin="0,10,0,0" Style="{StaticResource RoundTextBox}"
               Background="#1D2027" Foreground="#D6D9DF" BorderBrush="#2C3039" BorderThickness="1"
               FontSize="12" TextWrapping="Wrap" IsReadOnly="True"
               VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"/>
      <Grid Grid.Row="3" Margin="0,12,0,0">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="10"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <Button x:Name="RejectBtn" Grid.Column="1" Style="{StaticResource RoundBtn}" Content="拒绝"
                Width="92" Height="34" Background="#262A33" BorderBrush="#F5C518" BorderThickness="1.5"
                Foreground="#FFFFFF" FontSize="13"/>
        <Button x:Name="ApproveBtn" Grid.Column="3" Style="{StaticResource RoundBtn}" Content="授权"
                Width="92" Height="34" Background="#F5C518" BorderBrush="#F5C518" BorderThickness="0"
                Foreground="#141619" FontSize="13" FontWeight="Bold"/>
      </Grid>
      </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

# --- color substitution (configured colors replace the template literals) ---
# Literal .Replace is safe: values are validated #RRGGBB hex, no regex chars.
# '#66F5C518' is the accent at 40% alpha (pulse mask) — rebuild it from accent.
$xaml = $xaml.Replace('#141619', $script:Opt['background'])
$xaml = $xaml.Replace('#66F5C518', '#' + '66' + $script:Opt['accent'].TrimStart('#'))
$xaml = $xaml.Replace('#F5C518', $script:Opt['accent'])
$xaml = $xaml.Replace('#262A33', $script:Opt['rejectBackground'])
$xaml = $xaml.Replace('#1D2027', $script:Opt['reasonBackground'])
$xaml = $xaml.Replace('#2C3039', $script:Opt['reasonBorder'])

$script:Win = [System.Windows.Markup.XamlReader]::Parse($xaml)
$script:Win.Width = $script:WinWidth
$script:Win.Height = $script:WinHeight
$script:TitleText = $script:Win.FindName('TitleText')
$script:ToolText = $script:Win.FindName('ToolText')
$script:ReasonText = $script:Win.FindName('ReasonText')
$script:ApproveBtn = $script:Win.FindName('ApproveBtn')
$script:RejectBtn = $script:Win.FindName('RejectBtn')
$script:CloseBtn = $script:Win.FindName('CloseBtn')
$script:RootBorder = $script:Win.FindName('Root')
$script:PulseMask = $script:Win.FindName('PulseMask')
$script:CardShadow = $script:Win.FindName('CardShadow')

# Border.CornerRadius only clips the border's own background, never its
# children — clip the whole card so the pulse mask layer cannot overflow the
# rounded corners.
$clipRect = New-Object System.Windows.Rect(0, 0, $script:WinWidth, $script:WinHeight)
$script:RootBorder.Clip = New-Object System.Windows.Media.RectangleGeometry($clipRect, 14, 14)

$script:TitleText.Text = $p.title
$script:TitleText.ToolTip = $p.title
$script:ToolText.Text = "工具：$($p.toolName)"
$script:ReasonText.Text = $p.reason

# --- geometry --------------------------------------------------------------
$work = [System.Windows.SystemParameters]::WorkArea
$script:ScreenRight = $work.Right
$script:ScreenBottom = $work.Bottom
$targetX = $work.Right - $script:WinWidth - $Edge
$targetY = $work.Bottom - $Edge - ($script:Slot + 1) * ($script:WinHeight + $Gap)

# --- animations ------------------------------------------------------------
$script:Submitted = $false

function Start-EnterAnimation {
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.To = $targetX
    $anim.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds([int]$script:Opt['enterMs']))
    $ease = New-Object System.Windows.Media.Animation.QuadraticEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $anim.EasingFunction = $ease
    $script:Win.BeginAnimation([System.Windows.Window]::LeftProperty, $anim)
}

function Start-ExitAnimation {
    if ($script:Exiting) { return }
    $script:Exiting = $true
    if ($null -ne $script:PollTimer) { $script:PollTimer.Stop() }
    $anim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $anim.From = $script:Win.Left
    $anim.To = $script:ScreenRight
    $anim.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds([int]$script:Opt['exitMs']))
    $ease = New-Object System.Windows.Media.Animation.QuadraticEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn
    $anim.EasingFunction = $ease
    $anim.add_Completed({
        $script:Win.Close()
    })
    $script:Win.BeginAnimation([System.Windows.Window]::LeftProperty, $anim)
}

function Start-AttentionPulse {
    # Border brush must be created in code (a XAML-static brush is frozen and
    # cannot be animated). Pulse, in parallel, WITHOUT any rectangular layer:
    #  - the border color (thin, inside the card)
    #  - the drop-shadow color/opacity (outer glow — the shadow follows the
    #    card's rounded shape by construction, so it can never show corners)
    #  - the full-card mask (clipped to the rounded card via Root.Clip)
    $borderBrush = [System.Windows.Media.SolidColorBrush]::new([System.Windows.Media.Color]::FromRgb(0xF5, 0xC5, 0x18))
    $script:RootBorder.BorderBrush = $borderBrush
    $colorAnim = New-Object System.Windows.Media.Animation.ColorAnimation
    $colorAnim.From = [System.Windows.Media.Color]::FromRgb(0xF5, 0xC5, 0x18)
    $colorAnim.To = [System.Windows.Media.Color]::FromRgb(0xFF, 0xE8, 0x7A)
    $colorAnim.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseMs']))
    $colorAnim.AutoReverse = $true
    $colorAnim.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseDurationMs']))
    $borderBrush.BeginAnimation([System.Windows.Media.SolidColorBrush]::ColorProperty, $colorAnim)

    $shadowColor = New-Object System.Windows.Media.Animation.ColorAnimation
    $shadowColor.From = [System.Windows.Media.Color]::FromRgb(0x00, 0x00, 0x00)
    $shadowColor.To = [System.Windows.Media.Color]::FromRgb(0xF5, 0xC5, 0x18)
    $shadowColor.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseMs']))
    $shadowColor.AutoReverse = $true
    $shadowColor.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseDurationMs']))
    $script:CardShadow.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::ColorProperty, $shadowColor)

    $shadowOp = New-Object System.Windows.Media.Animation.DoubleAnimation
    $shadowOp.From = 0.6
    $shadowOp.To = 1.0
    $shadowOp.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseMs']))
    $shadowOp.AutoReverse = $true
    $shadowOp.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseDurationMs']))
    $script:CardShadow.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, $shadowOp)

    $maskAnim = New-Object System.Windows.Media.Animation.DoubleAnimation
    $maskAnim.From = 0.0
    $maskAnim.To = 0.3
    $maskAnim.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseMs']))
    $maskAnim.AutoReverse = $true
    $maskAnim.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior([TimeSpan]::FromMilliseconds([int]$script:Opt['pulseDurationMs']))
    $script:PulseMask.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $maskAnim)
}

# --- pending-status polling ------------------------------------------------
# The request may be settled from the Web UI (or another channel) while this
# popup is still open. Poll the plugin's status endpoint once a second and
# dismiss ourselves (with the exit animation) when it is no longer pending.
$script:StatusUrl = ($p.endpoint -replace '/respond$', '/status?approvalId=') + [uri]::EscapeDataString($p.approvalId)
$script:PollTimer = $null

function Test-Pending {
    try {
        $resp = Invoke-RestMethod -Uri $script:StatusUrl -Method Get -TimeoutSec 2
        return [bool]$resp.pending
    } catch {
        # Status probe failed (server restarting etc.) — assume still pending.
        return $true
    }
}

function Check-StatusTick {
    if ($script:Submitted -or $script:Exiting) { return }
    if (-not (Test-Pending)) {
        Start-ExitAnimation
    }
}

# --- decision submit -------------------------------------------------------
function Submit-Decision {
    param([string]$Outcome)

    if ($script:Submitted -or $script:Exiting) { return }
    $script:Submitted = $true
    $script:ApproveBtn.IsEnabled = $false
    $script:RejectBtn.IsEnabled = $false
    $script:ApproveBtn.Content = '处理中…'
    $script:RejectBtn.Content = '处理中…'

    $body = @{
        rpcId      = $p.rpcId
        sessionId  = $p.sessionId
        approvalId = $p.approvalId
        outcome    = $Outcome
    } | ConvertTo-Json -Compress

    try {
        $resp = Invoke-RestMethod -Uri $p.endpoint -Method Post -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 15
        if ([bool]$resp.accepted) {
            Start-ExitAnimation
            return
        }
        # Rejected envelope (e.g. not-pending): the request was already settled
        # elsewhere — dismiss silently.
        Start-ExitAnimation
        return
    } catch {
        # HTTP error — distinguish "already settled elsewhere" (silent dismiss)
        # from a real connectivity failure (keep the popup, show a hint).
        $settledElsewhere = $false
        try {
            $probe = Invoke-RestMethod -Uri $script:StatusUrl -Method Get -TimeoutSec 2
            $settledElsewhere = -not [bool]$probe.pending
        } catch {
            $settledElsewhere = $false
        }
        if ($settledElsewhere) {
            Start-ExitAnimation
            return
        }
        [System.Windows.MessageBox]::Show(
            "无法连接 DSH 服务：$($_.Exception.Message)",
            'DSH 授权请求',
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Warning) | Out-Null
        $script:Submitted = $false
        $script:ApproveBtn.IsEnabled = $true
        $script:RejectBtn.IsEnabled = $true
        $script:ApproveBtn.Content = '授权'
        $script:RejectBtn.Content = '拒绝'
        return
    }
}

# --- events ----------------------------------------------------------------
$script:ApproveBtn.add_Click({
    Submit-Decision -Outcome 'allowed-once'
})
$script:RejectBtn.add_Click({
    Submit-Decision -Outcome 'rejected'
})
$script:CloseBtn.add_Click({
    $script:Win.Close()
})
$script:Win.Add_Closed({
    Release-Slot
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvokeShutdown([System.Windows.Threading.DispatcherPriority]::Normal)
})

# --- show & animate --------------------------------------------------------
$script:Exiting = $false
$script:Win.Left = $work.Right + 8
$script:Win.Top = $targetY
$script:Win.Show()
Start-EnterAnimation
Start-AttentionPulse

$script:PollTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:PollTimer.Interval = [TimeSpan]::FromMilliseconds([int]$script:Opt['pollMs'])
$script:PollTimer.Add_Tick({ Check-StatusTick })
$script:PollTimer.Start()

[System.Windows.Threading.Dispatcher]::Run()
exit 0
