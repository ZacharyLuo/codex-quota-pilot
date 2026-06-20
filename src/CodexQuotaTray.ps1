param(
    [string] $CodexCommand = "codex",
    [int] $PollSeconds = 60,
    [int] $TimeoutSeconds = 20
)

$ErrorActionPreference = "Stop"
$modulePath = Join-Path $PSScriptRoot "CodexQuotaCore.psm1"
Import-Module $modulePath -Force

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class CodexFloatingWindowNative {
    [DllImport("user32.dll")]
    public static extern bool ReleaseCapture();

    [DllImport("user32.dll")]
    public static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int x, int y, int cx, int cy, uint uFlags);

    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
"@

function Limit-Text {
    param(
        [string] $Text,
        [int] $MaxLength = 63
    )

    if ([string]::IsNullOrWhiteSpace($Text)) { return "Codex 额度" }
    if ($Text.Length -le $MaxLength) { return $Text }
    return $Text.Substring(0, [math]::Max(0, $MaxLength - 3)) + "..."
}

function New-TrayErrorQuota {
    param([string] $Message)

    return [pscustomobject] [ordered] @{
        ok = $false
        checkedAt = Get-Date
        summary = $Message
        account = $null
        rateLimits = $null
        parsed = $null
        commandLine = $null
        raw = @()
        diagnostics = @()
        error = $Message
    }
}

[System.Windows.Forms.Application]::EnableVisualStyles()

function New-RoundedRectanglePath {
    param(
        [System.Drawing.Rectangle] $Rectangle,
        [int] $Radius
    )

    $diameter = [math]::Max(1, $Radius * 2)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $path.AddArc($Rectangle.X, $Rectangle.Y, $diameter, $diameter, 180, 90)
    $path.AddArc($Rectangle.Right - $diameter, $Rectangle.Y, $diameter, $diameter, 270, 90)
    $path.AddArc($Rectangle.Right - $diameter, $Rectangle.Bottom - $diameter, $diameter, $diameter, 0, 90)
    $path.AddArc($Rectangle.X, $Rectangle.Bottom - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    return $path
}

function Format-FloatingResetText {
    param([string] $Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return "--" }

    try {
        $parsed = [datetime]::ParseExact($Text, "MM-dd HH:mm", $null)
        $delta = $parsed - (Get-Date)
        if ($delta.TotalMinutes -gt 0 -and $delta.TotalHours -lt 24) {
            if ($delta.TotalMinutes -lt 60) {
                return ("{0}分钟后" -f [math]::Max(1, [math]::Round($delta.TotalMinutes)))
            }
            return ("{0}小时后" -f [math]::Max(1, [math]::Round($delta.TotalHours)))
        }
        if ($parsed.Date -eq (Get-Date).Date) {
            return $parsed.ToString("HH:mm")
        }
        if ($delta.TotalDays -gt 0 -and $delta.TotalDays -lt 7) {
            return ("{0}天后" -f [math]::Max(1, [math]::Round($delta.TotalDays)))
        }
    } catch {}

    return $Text
}

function Find-FloatingWindowByName {
    param(
        [object] $Bucket,
        [string[]] $Names
    )

    if ($null -eq $Bucket) { return $null }
    foreach ($name in $Names) {
        foreach ($window in @($Bucket.windows)) {
            if ($null -ne $window -and $window.name -eq $name) {
                return $window
            }
        }
    }
    return $null
}

function Get-CodexQuotaSettingsPath {
    $root = Join-Path $env:APPDATA "CodexQuota"
    return (Join-Path $root "settings.json")
}

function New-DefaultCodexQuotaSettings {
    return [pscustomobject] [ordered] @{
        floatingHidden = $false
        displayMode = "Full"
        opacity = "High"
        pollSeconds = $script:pollSeconds
        location = $null
    }
}

function Read-CodexQuotaSettings {
    $settings = New-DefaultCodexQuotaSettings
    $path = Get-CodexQuotaSettingsPath
    if (-not (Test-Path -LiteralPath $path)) { return $settings }

    try {
        $loaded = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        foreach ($name in @("floatingHidden", "displayMode", "opacity", "pollSeconds", "location")) {
            if ($null -ne $loaded.PSObject.Properties[$name]) {
                $settings.$name = $loaded.$name
            }
        }
    } catch {
        return $settings
    }

    if ($settings.displayMode -notin @("Compact", "Full")) { $settings.displayMode = "Full" }
    if ($settings.opacity -notin @("High", "Medium", "Low")) { $settings.opacity = "High" }
    try {
        $settings.pollSeconds = [math]::Max(15, [int] $settings.pollSeconds)
    } catch {
        $settings.pollSeconds = $script:pollSeconds
    }
    return $settings
}

function Save-CodexQuotaSettings {
    try {
        $path = Get-CodexQuotaSettingsPath
        $root = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $root)) {
            [void] (New-Item -ItemType Directory -Path $root -Force)
        }
        $script:settings | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding UTF8
    } catch {}
}

function Test-FloatingLocationVisible {
    param([System.Drawing.Point] $Point)

    foreach ($screenItem in [System.Windows.Forms.Screen]::AllScreens) {
        $area = $screenItem.WorkingArea
        $probe = [System.Drawing.Rectangle]::new($Point.X, $Point.Y, 80, 40)
        if ($area.IntersectsWith($probe)) { return $true }
    }
    return $false
}

function Get-DefaultFloatingLocation {
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    return [System.Drawing.Point]::new(
        ($screen.Right - $floatingForm.Width - 24),
        ($screen.Top + 24)
    )
}

function ConvertTo-FloatingOpacity {
    param([string] $Level)

    switch ($Level) {
        "Low" { return 0.68 }
        "Medium" { return 0.82 }
        default { return 0.96 }
    }
}

function Ensure-FloatingWindowTopMost {
    if ($null -eq $floatingForm -or $floatingForm.IsDisposed -or -not $floatingForm.IsHandleCreated) {
        return
    }

    $floatingForm.TopMost = $true
    try { [void] $floatingForm.BringToFront() } catch {}

    $hwndTopMost = [IntPtr]::new(-1)
    $swpNoSize = 0x0001
    $swpNoMove = 0x0002
    $swpNoActivate = 0x0010
    $swpShowWindow = 0x0040
    $flags = [uint32] ($swpNoSize -bor $swpNoMove -bor $swpNoActivate -bor $swpShowWindow)

    [void] [CodexFloatingWindowNative]::SetWindowPos(
        $floatingForm.Handle,
        $hwndTopMost,
        0,
        0,
        0,
        0,
        $flags
    )
}

$script:lastQuota = $null
$script:lastText = "Codex 额度：启动中"
$script:lastUpdatedAt = $null
$script:pollSeconds = [math]::Max(15, $PollSeconds)
$script:settings = Read-CodexQuotaSettings
$script:pollSeconds = [math]::Max(15, [int] $script:settings.pollSeconds)
$script:floatingWindowHiddenByUser = [bool] $script:settings.floatingHidden
$script:floatingHovering = $false
$script:pauseUntil = $null
$script:lowQuotaAlertLevel = "none"
$script:lastFloatingMetrics = $null
$script:workerPowerShell = $null
$script:workerRunspace = $null
$script:workerHandle = $null
$script:sharedState = [hashtable]::Synchronized(@{
    StopRequested = $false
    RefreshRequested = $true
    IsRefreshing = $false
    PauseUntil = $null
    LastQuota = $null
    LastText = "Codex 额度：启动中"
    LastOneLine = "Codex 额度：启动中"
    UpdatedAt = $null
    CurrentProcessId = $null
})

$notify = [System.Windows.Forms.NotifyIcon]::new()
$notify.Icon = [System.Drawing.SystemIcons]::Information
$notify.Text = Limit-Text $script:lastText
$notify.Visible = $true

$menu = [System.Windows.Forms.ContextMenuStrip]::new()
$statusItem = [System.Windows.Forms.ToolStripMenuItem]::new("启动中...")
$statusItem.Enabled = $false
$refreshItem = [System.Windows.Forms.ToolStripMenuItem]::new("立即刷新")
$showItem = [System.Windows.Forms.ToolStripMenuItem]::new("查看详情")
$toggleFloatingItem = [System.Windows.Forms.ToolStripMenuItem]::new("隐藏悬浮窗")
$displayModeItem = [System.Windows.Forms.ToolStripMenuItem]::new("显示模式")
$compactModeItem = [System.Windows.Forms.ToolStripMenuItem]::new("紧凑")
$fullModeItem = [System.Windows.Forms.ToolStripMenuItem]::new("完整")
$opacityItem = [System.Windows.Forms.ToolStripMenuItem]::new("透明度")
$opacityHighItem = [System.Windows.Forms.ToolStripMenuItem]::new("高")
$opacityMediumItem = [System.Windows.Forms.ToolStripMenuItem]::new("中")
$opacityLowItem = [System.Windows.Forms.ToolStripMenuItem]::new("低")
$resetPositionItem = [System.Windows.Forms.ToolStripMenuItem]::new("重置位置")
$pauseRefreshItem = [System.Windows.Forms.ToolStripMenuItem]::new("暂停刷新 30 分钟")
$clickThroughItem = [System.Windows.Forms.ToolStripMenuItem]::new("点击穿透（暂未启用）")
$clickThroughItem.Enabled = $false
$copyItem = [System.Windows.Forms.ToolStripMenuItem]::new("复制状态")
$openUsageItem = [System.Windows.Forms.ToolStripMenuItem]::new("打开官方用量页")
$quitItem = [System.Windows.Forms.ToolStripMenuItem]::new("退出")

[void] $displayModeItem.DropDownItems.Add($compactModeItem)
[void] $displayModeItem.DropDownItems.Add($fullModeItem)
[void] $opacityItem.DropDownItems.Add($opacityHighItem)
[void] $opacityItem.DropDownItems.Add($opacityMediumItem)
[void] $opacityItem.DropDownItems.Add($opacityLowItem)

[void] $menu.Items.Add($statusItem)
[void] $menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())
[void] $menu.Items.Add($refreshItem)
[void] $menu.Items.Add($showItem)
[void] $menu.Items.Add($toggleFloatingItem)
[void] $menu.Items.Add($displayModeItem)
[void] $menu.Items.Add($opacityItem)
[void] $menu.Items.Add($resetPositionItem)
[void] $menu.Items.Add($pauseRefreshItem)
[void] $menu.Items.Add($clickThroughItem)
[void] $menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())
[void] $menu.Items.Add($copyItem)
[void] $menu.Items.Add($openUsageItem)
[void] $menu.Items.Add([System.Windows.Forms.ToolStripSeparator]::new())
[void] $menu.Items.Add($quitItem)
$notify.ContextMenuStrip = $menu

$tooltip = [System.Windows.Forms.ToolTip]::new()
$tooltip.AutoPopDelay = 30000
$tooltip.InitialDelay = 300
$tooltip.ReshowDelay = 100
$tooltip.ShowAlways = $true

$floatingForm = [System.Windows.Forms.Form]::new()
$floatingForm.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$floatingForm.ShowInTaskbar = $false
$floatingForm.TopMost = $true
$floatingForm.Size = [System.Drawing.Size]::new(232, 78)
$floatingForm.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$floatingForm.BackColor = [System.Drawing.Color]::FromArgb(19, 21, 25)
$floatingForm.Opacity = ConvertTo-FloatingOpacity -Level $script:settings.opacity
$floatingForm.ContextMenuStrip = $menu

$savedLocation = $null
try {
    if ($null -ne $script:settings.location) {
        $savedLocation = [System.Drawing.Point]::new([int] $script:settings.location.x, [int] $script:settings.location.y)
    }
} catch {}
if ($null -ne $savedLocation -and (Test-FloatingLocationVisible -Point $savedLocation)) {
    $floatingForm.Location = $savedLocation
} else {
    $floatingForm.Location = Get-DefaultFloatingLocation
}
$floatingRegionPath = New-RoundedRectanglePath -Rectangle ([System.Drawing.Rectangle]::new(0, 0, $floatingForm.Width, $floatingForm.Height)) -Radius 20
$floatingForm.Region = [System.Drawing.Region]::new($floatingRegionPath)
$floatingRegionPath.Dispose()

$floatingPanel = [System.Windows.Forms.Panel]::new()
$floatingPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$floatingPanel.BackColor = [System.Drawing.Color]::Transparent
$floatingPanel.ContextMenuStrip = $menu

$script:floatingAccentColor = [System.Drawing.Color]::FromArgb(72, 199, 116)
$script:floatingBorderColor = [System.Drawing.Color]::FromArgb(70, 92, 112)
$script:floatingFillColor = [System.Drawing.Color]::FromArgb(232, 23, 26, 32)
$script:floatingSoftTextColor = [System.Drawing.Color]::FromArgb(178, 190, 204)
$script:floatingMutedTextColor = [System.Drawing.Color]::FromArgb(132, 145, 160)

$floatingPanel.Add_Paint({
    param($sender, $eventArgs)

    $graphics = $eventArgs.Graphics
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $bounds = [System.Drawing.Rectangle]::new(1, 1, $sender.Width - 3, $sender.Height - 3)
    $innerBounds = [System.Drawing.Rectangle]::new(8, 10, 4, $sender.Height - 20)

    $backgroundPath = New-RoundedRectanglePath -Rectangle $bounds -Radius 20
    $accentPath = New-RoundedRectanglePath -Rectangle $innerBounds -Radius 4

    $backgroundBrush = [System.Drawing.SolidBrush]::new($script:floatingFillColor)
    $accentBrush = [System.Drawing.SolidBrush]::new($script:floatingAccentColor)
    $borderPen = [System.Drawing.Pen]::new($script:floatingBorderColor, 1)

    try {
        $graphics.FillPath($backgroundBrush, $backgroundPath)
        $graphics.FillPath($accentBrush, $accentPath)
        $graphics.DrawPath($borderPen, $backgroundPath)

        if ($null -ne $script:lastFloatingMetrics -and $script:lastFloatingMetrics.severity -ne "error") {
            $trackBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(56, 255, 255, 255))
            $barBrush = [System.Drawing.SolidBrush]::new($script:floatingAccentColor)
            try {
                if ($script:settings.displayMode -eq "Compact" -and -not $script:floatingHovering) {
                    $track = [System.Drawing.Rectangle]::new(20, 32, $sender.Width - 40, 3)
                    $sessionPercent = if ($null -ne $script:lastFloatingMetrics.session.percentValue) { [double] $script:lastFloatingMetrics.session.percentValue } else { 0 }
                    $weeklyPercent = if ($null -ne $script:lastFloatingMetrics.weekly.percentValue) { [double] $script:lastFloatingMetrics.weekly.percentValue } else { 0 }
                    $fillPercent = [math]::Max(0, [math]::Min(100, [math]::Min($sessionPercent, $weeklyPercent)))
                    $fill = [System.Drawing.Rectangle]::new($track.X, $track.Y, [int]($track.Width * $fillPercent / 100), $track.Height)
                    $graphics.FillRectangle($trackBrush, $track)
                    $graphics.FillRectangle($barBrush, $fill)
                } else {
                    $sessionTrack = [System.Drawing.Rectangle]::new(20, 49, $sender.Width - 40, 3)
                    $weeklyTrack = [System.Drawing.Rectangle]::new(20, 70, $sender.Width - 40, 3)
                    foreach ($pair in @(
                        @{ track = $sessionTrack; metric = $script:lastFloatingMetrics.session },
                        @{ track = $weeklyTrack; metric = $script:lastFloatingMetrics.weekly }
                    )) {
                        $percent = if ($null -ne $pair.metric.percentValue) { [double] $pair.metric.percentValue } else { 0 }
                        $percent = [math]::Max(0, [math]::Min(100, $percent))
                        $fill = [System.Drawing.Rectangle]::new($pair.track.X, $pair.track.Y, [int]($pair.track.Width * $percent / 100), $pair.track.Height)
                        $graphics.FillRectangle($trackBrush, $pair.track)
                        $graphics.FillRectangle($barBrush, $fill)
                    }
                }
            } finally {
                $trackBrush.Dispose()
                $barBrush.Dispose()
            }
        }
    } finally {
        $backgroundBrush.Dispose()
        $accentBrush.Dispose()
        $borderPen.Dispose()
        $backgroundPath.Dispose()
        $accentPath.Dispose()
    }
})

$statusDot = [System.Windows.Forms.Label]::new()
$statusDot.AutoSize = $false
$statusDot.Size = [System.Drawing.Size]::new(8, 8)
$statusDot.Location = [System.Drawing.Point]::new(178, 12)
$statusDot.BackColor = [System.Drawing.Color]::FromArgb(72, 199, 116)
$statusDot.ContextMenuStrip = $menu
$statusDotPath = [System.Drawing.Drawing2D.GraphicsPath]::new()
$statusDotPath.AddEllipse(0, 0, $statusDot.Width, $statusDot.Height)
$statusDot.Region = [System.Drawing.Region]::new($statusDotPath)
$statusDotPath.Dispose()

$titleLabel = [System.Windows.Forms.Label]::new()
$titleLabel.AutoSize = $false
$titleLabel.Location = [System.Drawing.Point]::new(20, 8)
$titleLabel.Size = [System.Drawing.Size]::new(154, 18)
$titleLabel.Text = "Codex"
$titleLabel.ForeColor = [System.Drawing.Color]::White
$titleLabel.BackColor = [System.Drawing.Color]::Transparent
$titleLabel.Font = [System.Drawing.Font]::new("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
$titleLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$titleLabel.ContextMenuStrip = $menu

$stateLabel = [System.Windows.Forms.Label]::new()
$stateLabel.AutoSize = $false
$stateLabel.Location = [System.Drawing.Point]::new(190, 8)
$stateLabel.Size = [System.Drawing.Size]::new(34, 18)
$stateLabel.Text = "启动"
$stateLabel.ForeColor = $script:floatingMutedTextColor
$stateLabel.BackColor = [System.Drawing.Color]::Transparent
$stateLabel.Font = [System.Drawing.Font]::new("Microsoft YaHei UI", 8, [System.Drawing.FontStyle]::Regular)
$stateLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
$stateLabel.ContextMenuStrip = $menu

$sessionLabel = [System.Windows.Forms.Label]::new()
$sessionLabel.AutoSize = $false
$sessionLabel.Location = [System.Drawing.Point]::new(20, 31)
$sessionLabel.Size = [System.Drawing.Size]::new(88, 18)
$sessionLabel.Text = "5小时 --%"
$sessionLabel.ForeColor = [System.Drawing.Color]::White
$sessionLabel.BackColor = [System.Drawing.Color]::Transparent
$sessionLabel.Font = [System.Drawing.Font]::new("Microsoft YaHei UI", 9, [System.Drawing.FontStyle]::Bold)
$sessionLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$sessionLabel.ContextMenuStrip = $menu

$sessionResetLabel = [System.Windows.Forms.Label]::new()
$sessionResetLabel.AutoSize = $false
$sessionResetLabel.Location = [System.Drawing.Point]::new(112, 31)
$sessionResetLabel.Size = [System.Drawing.Size]::new(112, 18)
$sessionResetLabel.Text = "重置 --"
$sessionResetLabel.ForeColor = $script:floatingSoftTextColor
$sessionResetLabel.BackColor = [System.Drawing.Color]::Transparent
$sessionResetLabel.Font = [System.Drawing.Font]::new("Microsoft YaHei UI", 8, [System.Drawing.FontStyle]::Regular)
$sessionResetLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
$sessionResetLabel.ContextMenuStrip = $menu

$weeklyLabel = [System.Windows.Forms.Label]::new()
$weeklyLabel.AutoSize = $false
$weeklyLabel.Location = [System.Drawing.Point]::new(20, 52)
$weeklyLabel.Size = [System.Drawing.Size]::new(88, 18)
$weeklyLabel.Text = "一周 --%"
$weeklyLabel.ForeColor = [System.Drawing.Color]::White
$weeklyLabel.BackColor = [System.Drawing.Color]::Transparent
$weeklyLabel.Font = [System.Drawing.Font]::new("Microsoft YaHei UI", 9, [System.Drawing.FontStyle]::Bold)
$weeklyLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$weeklyLabel.ContextMenuStrip = $menu

$weeklyResetLabel = [System.Windows.Forms.Label]::new()
$weeklyResetLabel.AutoSize = $false
$weeklyResetLabel.Location = [System.Drawing.Point]::new(112, 52)
$weeklyResetLabel.Size = [System.Drawing.Size]::new(112, 18)
$weeklyResetLabel.Text = "重置 --"
$weeklyResetLabel.ForeColor = $script:floatingSoftTextColor
$weeklyResetLabel.BackColor = [System.Drawing.Color]::Transparent
$weeklyResetLabel.Font = [System.Drawing.Font]::new("Microsoft YaHei UI", 8, [System.Drawing.FontStyle]::Regular)
$weeklyResetLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
$weeklyResetLabel.ContextMenuStrip = $menu

[void] $floatingPanel.Controls.Add($statusDot)
[void] $floatingPanel.Controls.Add($titleLabel)
[void] $floatingPanel.Controls.Add($stateLabel)
[void] $floatingPanel.Controls.Add($sessionLabel)
[void] $floatingPanel.Controls.Add($sessionResetLabel)
[void] $floatingPanel.Controls.Add($weeklyLabel)
[void] $floatingPanel.Controls.Add($weeklyResetLabel)
[void] $floatingForm.Controls.Add($floatingPanel)

function Update-TrayMenuState {
    $toggleFloatingItem.Text = if ($script:floatingWindowHiddenByUser) { "显示悬浮窗" } else { "隐藏悬浮窗" }
    $compactModeItem.Checked = ($script:settings.displayMode -eq "Compact")
    $fullModeItem.Checked = ($script:settings.displayMode -eq "Full")
    $opacityHighItem.Checked = ($script:settings.opacity -eq "High")
    $opacityMediumItem.Checked = ($script:settings.opacity -eq "Medium")
    $opacityLowItem.Checked = ($script:settings.opacity -eq "Low")
    $pauseRefreshItem.Text = if ($null -ne $script:pauseUntil -and (Get-Date) -lt $script:pauseUntil) { "恢复刷新" } else { "暂停刷新 30 分钟" }
}

function Save-FloatingWindowLocation {
    if ($null -eq $floatingForm -or $floatingForm.IsDisposed) { return }
    $script:settings.location = [pscustomobject] [ordered] @{
        x = $floatingForm.Location.X
        y = $floatingForm.Location.Y
    }
    Save-CodexQuotaSettings
}

function Apply-FloatingDisplayMode {
    $compact = ($script:settings.displayMode -eq "Compact" -and -not $script:floatingHovering)
    $oldLocation = $floatingForm.Location

    if ($compact) {
        $floatingForm.Size = [System.Drawing.Size]::new(184, 40)
        $titleLabel.Location = [System.Drawing.Point]::new(20, 10)
        $titleLabel.Size = [System.Drawing.Size]::new(136, 20)
        $titleLabel.Font = [System.Drawing.Font]::new("Microsoft YaHei UI", 9, [System.Drawing.FontStyle]::Bold)
        $statusDot.Location = [System.Drawing.Point]::new(162, 16)
        $stateLabel.Visible = $false
        $sessionLabel.Visible = $false
        $sessionResetLabel.Visible = $false
        $weeklyLabel.Visible = $false
        $weeklyResetLabel.Visible = $false
    } else {
        $floatingForm.Size = [System.Drawing.Size]::new(232, 78)
        $titleLabel.Location = [System.Drawing.Point]::new(20, 8)
        $titleLabel.Size = [System.Drawing.Size]::new(154, 18)
        $titleLabel.Font = [System.Drawing.Font]::new("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
        $statusDot.Location = [System.Drawing.Point]::new(178, 12)
        $stateLabel.Visible = $true
        $sessionLabel.Visible = $true
        $sessionResetLabel.Visible = $true
        $weeklyLabel.Visible = $true
        $weeklyResetLabel.Visible = $true
    }

    $floatingForm.Location = $oldLocation
    $floatingRegionPath = New-RoundedRectanglePath -Rectangle ([System.Drawing.Rectangle]::new(0, 0, $floatingForm.Width, $floatingForm.Height)) -Radius 20
    $oldRegion = $floatingForm.Region
    try {
        $floatingForm.Region = [System.Drawing.Region]::new($floatingRegionPath)
        if ($null -ne $oldRegion) { $oldRegion.Dispose() }
    } finally {
        $floatingRegionPath.Dispose()
    }

    if ($null -ne $script:lastFloatingMetrics) {
        Set-FloatingLabelsFromMetrics -Metrics $script:lastFloatingMetrics
    }
    $floatingPanel.Invalidate()
    if (-not $script:floatingWindowHiddenByUser) { Ensure-FloatingWindowTopMost }
}

function Set-FloatingWindowVisibility {
    param([bool] $Visible)

    $script:floatingWindowHiddenByUser = -not $Visible
    $script:settings.floatingHidden = $script:floatingWindowHiddenByUser
    Save-CodexQuotaSettings
    Update-TrayMenuState

    if ($Visible) {
        Apply-FloatingDisplayMode
        $floatingForm.Show()
        Ensure-FloatingWindowTopMost
    } else {
        $floatingForm.Hide()
    }
}

function Reset-FloatingWindowPosition {
    $floatingForm.Location = Get-DefaultFloatingLocation
    Save-FloatingWindowLocation
    if (-not $script:floatingWindowHiddenByUser) {
        $floatingForm.Show()
        Ensure-FloatingWindowTopMost
    }
}

function Set-FloatingOpacityPreference {
    param([string] $Level)

    $script:settings.opacity = $Level
    $floatingForm.Opacity = ConvertTo-FloatingOpacity -Level $Level
    Save-CodexQuotaSettings
    Update-TrayMenuState
}

function Set-FloatingDisplayPreference {
    param([string] $Mode)

    $script:settings.displayMode = $Mode
    Save-CodexQuotaSettings
    Update-TrayMenuState
    Apply-FloatingDisplayMode
}

$dragHandler = [System.Windows.Forms.MouseEventHandler] {
    param($sender, $eventArgs)
    if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        [void] [CodexFloatingWindowNative]::ReleaseCapture()
        [void] [CodexFloatingWindowNative]::SendMessage($floatingForm.Handle, 0xA1, 0x2, 0)
        Ensure-FloatingWindowTopMost
        Save-FloatingWindowLocation
    }
}

$floatingForm.Add_MouseDown($dragHandler)
$floatingPanel.Add_MouseDown($dragHandler)
$statusDot.Add_MouseDown($dragHandler)
$titleLabel.Add_MouseDown($dragHandler)
$stateLabel.Add_MouseDown($dragHandler)
$sessionLabel.Add_MouseDown($dragHandler)
$sessionResetLabel.Add_MouseDown($dragHandler)
$weeklyLabel.Add_MouseDown($dragHandler)
$weeklyResetLabel.Add_MouseDown($dragHandler)
$floatingForm.Add_DoubleClick({ Show-CodexQuotaDetails })
$floatingPanel.Add_DoubleClick({ Show-CodexQuotaDetails })
$statusDot.Add_DoubleClick({ Show-CodexQuotaDetails })
$titleLabel.Add_DoubleClick({ Show-CodexQuotaDetails })
$stateLabel.Add_DoubleClick({ Show-CodexQuotaDetails })
$sessionLabel.Add_DoubleClick({ Show-CodexQuotaDetails })
$sessionResetLabel.Add_DoubleClick({ Show-CodexQuotaDetails })
$weeklyLabel.Add_DoubleClick({ Show-CodexQuotaDetails })
$weeklyResetLabel.Add_DoubleClick({ Show-CodexQuotaDetails })
$floatingForm.Add_Shown({ Ensure-FloatingWindowTopMost })
$floatingForm.Add_Activated({ Ensure-FloatingWindowTopMost })
$floatingForm.Add_VisibleChanged({
    if ($floatingForm.Visible) {
        Ensure-FloatingWindowTopMost
    }
})
$hoverEnterHandler = [System.EventHandler] {
    $script:floatingHovering = $true
    Apply-FloatingDisplayMode
}
$hoverLeaveHandler = [System.EventHandler] {
    $point = $floatingForm.PointToClient([System.Windows.Forms.Cursor]::Position)
    if ($floatingForm.ClientRectangle.Contains($point)) { return }
    $script:floatingHovering = $false
    Apply-FloatingDisplayMode
}
$floatingForm.Add_MouseEnter($hoverEnterHandler)
$floatingPanel.Add_MouseEnter($hoverEnterHandler)
$statusDot.Add_MouseEnter($hoverEnterHandler)
$titleLabel.Add_MouseEnter($hoverEnterHandler)
$stateLabel.Add_MouseEnter($hoverEnterHandler)
$sessionLabel.Add_MouseEnter($hoverEnterHandler)
$sessionResetLabel.Add_MouseEnter($hoverEnterHandler)
$weeklyLabel.Add_MouseEnter($hoverEnterHandler)
$weeklyResetLabel.Add_MouseEnter($hoverEnterHandler)
$floatingForm.Add_MouseLeave($hoverLeaveHandler)
$floatingPanel.Add_MouseLeave($hoverLeaveHandler)
$statusDot.Add_MouseLeave($hoverLeaveHandler)
$titleLabel.Add_MouseLeave($hoverLeaveHandler)
$stateLabel.Add_MouseLeave($hoverLeaveHandler)
$sessionLabel.Add_MouseLeave($hoverLeaveHandler)
$sessionResetLabel.Add_MouseLeave($hoverLeaveHandler)
$weeklyLabel.Add_MouseLeave($hoverLeaveHandler)
$weeklyResetLabel.Add_MouseLeave($hoverLeaveHandler)
$tooltip.SetToolTip($floatingForm, $script:lastText)
$tooltip.SetToolTip($floatingPanel, $script:lastText)
$tooltip.SetToolTip($statusDot, $script:lastText)
$tooltip.SetToolTip($titleLabel, $script:lastText)
$tooltip.SetToolTip($stateLabel, $script:lastText)
$tooltip.SetToolTip($sessionLabel, $script:lastText)
$tooltip.SetToolTip($sessionResetLabel, $script:lastText)
$tooltip.SetToolTip($weeklyLabel, $script:lastText)
$tooltip.SetToolTip($weeklyResetLabel, $script:lastText)

function Get-PrimaryFloatingBucket {
    param([object] $Quota)

    if ($null -eq $Quota -or -not $Quota.ok -or $null -eq $Quota.parsed) {
        return $null
    }

    $selectedBucket = $null
    foreach ($bucket in @($Quota.parsed.buckets)) {
        if ($bucket.limitId -eq "codex" -or $bucket.name -eq "Codex") {
            $selectedBucket = $bucket
            break
        }
    }
    if ($null -eq $selectedBucket) {
        $selectedBucket = @($Quota.parsed.buckets | Select-Object -First 1)
    }
    return $selectedBucket
}

function New-FloatingWindowMetric {
    param(
        [object] $Window,
        [string] $FallbackLabel
    )

    $percentText = "--%"
    $percentValue = $null
    if ($null -ne $Window) {
        if ($null -ne $Window.remainingPercent) {
            $percentValue = [double] $Window.remainingPercent
            $percentText = "$($Window.remainingPercent)%"
        } elseif ($null -ne $Window.usedPercent) {
            $percentValue = [math]::Round(100 - ([double] $Window.usedPercent), 1)
            $percentText = "$percentValue%"
        }
    }

    $resetText = "--"
    if ($null -ne $Window -and $Window.resetsAt) {
        $resetText = Format-FloatingResetText -Text ([string] $Window.resetsAt)
    }

    return [pscustomobject] [ordered] @{
        label = $FallbackLabel
        percentText = $percentText
        percentValue = $percentValue
        resetText = $resetText
    }
}

function Get-FloatingQuotaMetrics {
    param(
        [object] $Quota,
        [switch] $Refreshing
    )

    if ($Refreshing) {
        return [pscustomobject] [ordered] @{
            title = "Codex"
            state = "刷新中"
            severity = "refreshing"
            session = (New-FloatingWindowMetric -Window $null -FallbackLabel "5小时")
            weekly = (New-FloatingWindowMetric -Window $null -FallbackLabel "一周")
        }
    }

    if ($null -eq $Quota) {
        return [pscustomobject] [ordered] @{
            title = "Codex"
            state = "启动"
            severity = "unknown"
            session = (New-FloatingWindowMetric -Window $null -FallbackLabel "5小时")
            weekly = (New-FloatingWindowMetric -Window $null -FallbackLabel "一周")
        }
    }

    if (-not $Quota.ok) {
        return [pscustomobject] [ordered] @{
            title = "Codex"
            state = "错误"
            severity = "error"
            session = (New-FloatingWindowMetric -Window $null -FallbackLabel "5小时")
            weekly = (New-FloatingWindowMetric -Window $null -FallbackLabel "一周")
        }
    }

    $bucket = Get-PrimaryFloatingBucket -Quota $Quota
    $sessionWindow = Find-FloatingWindowByName -Bucket $bucket -Names @("Session", "Primary", "5h", "5小时")
    $weeklyWindow = Find-FloatingWindowByName -Bucket $bucket -Names @("Weekly", "Secondary", "Week", "一周")
    $sessionMetric = New-FloatingWindowMetric -Window $sessionWindow -FallbackLabel "5小时"
    $weeklyMetric = New-FloatingWindowMetric -Window $weeklyWindow -FallbackLabel "一周"

    $severity = "ok"
    foreach ($metric in @($sessionMetric, $weeklyMetric)) {
        if ($null -ne $metric.percentValue) {
            if ($metric.percentValue -lt 5) {
                $severity = "critical"
                break
            } elseif ($metric.percentValue -lt 15) {
                $severity = "low"
            }
        }
    }

    return [pscustomobject] [ordered] @{
        title = "Codex"
        state = "正常"
        severity = $severity
        session = $sessionMetric
        weekly = $weeklyMetric
    }
}

function Format-FloatingQuotaText {
    param([object] $Quota)

    if ($null -eq $Quota) { return "启动中" }
    if (-not $Quota.ok) { return "错误" }

    $metrics = Get-FloatingQuotaMetrics -Quota $Quota
    return "5小时 $($metrics.session.percentText) 重置 $($metrics.session.resetText)；一周 $($metrics.weekly.percentText) 重置 $($metrics.weekly.resetText)"
}

function Set-FloatingLabelsFromMetrics {
    param([Parameter(Mandatory = $true)] [object] $Metrics)

    $compact = ($script:settings.displayMode -eq "Compact" -and -not $script:floatingHovering)
    if ($compact) {
        $titleLabel.Text = "5h $($Metrics.session.percentText) / 周 $($Metrics.weekly.percentText)"
    } else {
        $titleLabel.Text = $Metrics.title
    }

    $stateLabel.Text = $Metrics.state
    $stateLabel.ForeColor = if ($Metrics.severity -in @("error", "critical")) { $script:floatingAccentColor } else { $script:floatingMutedTextColor }
    $sessionLabel.Text = "5小时 $($Metrics.session.percentText)"
    $sessionResetLabel.Text = "重置 $($Metrics.session.resetText)"
    $weeklyLabel.Text = "一周 $($Metrics.weekly.percentText)"
    $weeklyResetLabel.Text = "重置 $($Metrics.weekly.resetText)"
}

function Set-FloatingQuotaStatus {
    param(
        [object] $Quota,
        [switch] $Refreshing
    )

    $metrics = Get-FloatingQuotaMetrics -Quota $Quota -Refreshing:$Refreshing

    switch ($metrics.severity) {
        "refreshing" {
            $script:floatingAccentColor = [System.Drawing.Color]::FromArgb(82, 152, 255)
            $script:floatingBorderColor = [System.Drawing.Color]::FromArgb(72, 110, 170)
        }
        "error" {
            $script:floatingAccentColor = [System.Drawing.Color]::FromArgb(235, 92, 92)
            $script:floatingBorderColor = [System.Drawing.Color]::FromArgb(150, 82, 88)
        }
        "critical" {
            $script:floatingAccentColor = [System.Drawing.Color]::FromArgb(235, 92, 92)
            $script:floatingBorderColor = [System.Drawing.Color]::FromArgb(150, 82, 88)
        }
        "low" {
            $script:floatingAccentColor = [System.Drawing.Color]::FromArgb(242, 190, 72)
            $script:floatingBorderColor = [System.Drawing.Color]::FromArgb(166, 132, 70)
        }
        "unknown" {
            $script:floatingAccentColor = [System.Drawing.Color]::FromArgb(124, 137, 153)
            $script:floatingBorderColor = [System.Drawing.Color]::FromArgb(70, 78, 92)
        }
        default {
            $script:floatingAccentColor = [System.Drawing.Color]::FromArgb(72, 199, 116)
            $script:floatingBorderColor = [System.Drawing.Color]::FromArgb(70, 112, 94)
        }
    }

    $script:lastFloatingMetrics = $metrics
    $statusDot.BackColor = $script:floatingAccentColor
    Set-FloatingLabelsFromMetrics -Metrics $metrics
    if ($null -ne $Quota -and -not $Quota.ok) {
        if ($script:settings.displayMode -eq "Compact" -and -not $script:floatingHovering) {
            $titleLabel.Text = "错误：" + (Limit-Text $Quota.summary 14)
        } else {
            $sessionLabel.Text = Limit-Text $Quota.summary 18
            $sessionResetLabel.Text = "查看详情"
            $weeklyLabel.Text = ""
            $weeklyResetLabel.Text = ""
        }
    }
    $floatingPanel.Invalidate()
}

function Update-LowQuotaAlert {
    param([object] $Metrics)

    if ($null -eq $Metrics -or $Metrics.severity -notin @("low", "critical")) {
        $script:lowQuotaAlertLevel = "none"
        return
    }

    if ($script:lowQuotaAlertLevel -eq $Metrics.severity) { return }

    $script:lowQuotaAlertLevel = $Metrics.severity
    $title = if ($Metrics.severity -eq "critical") { "Codex 额度很低" } else { "Codex 额度偏低" }
    $body = "5小时 $($Metrics.session.percentText)，一周 $($Metrics.weekly.percentText)"
    try {
        $notify.BalloonTipTitle = $title
        $notify.BalloonTipText = $body
        $notify.BalloonTipIcon = if ($Metrics.severity -eq "critical") { [System.Windows.Forms.ToolTipIcon]::Error } else { [System.Windows.Forms.ToolTipIcon]::Warning }
        $notify.ShowBalloonTip(5000)
    } catch {}
}

function Set-TrayStatus {
    param([object] $Quota)

    $script:lastQuota = $Quota
    $script:lastText = Format-CodexQuotaText -Quota $Quota
    $oneLine = Format-CodexQuotaOneLine -Quota $Quota

    $statusItem.Text = Limit-Text $oneLine 120
    $notify.Text = Limit-Text $oneLine 63
    $tooltipText = $script:lastText
    $tooltip.SetToolTip($floatingForm, $tooltipText)
    $tooltip.SetToolTip($floatingPanel, $tooltipText)
    $tooltip.SetToolTip($statusDot, $tooltipText)
    $tooltip.SetToolTip($titleLabel, $tooltipText)
    $tooltip.SetToolTip($stateLabel, $tooltipText)
    $tooltip.SetToolTip($sessionLabel, $tooltipText)
    $tooltip.SetToolTip($sessionResetLabel, $tooltipText)
    $tooltip.SetToolTip($weeklyLabel, $tooltipText)
    $tooltip.SetToolTip($weeklyResetLabel, $tooltipText)
    Set-FloatingQuotaStatus -Quota $Quota
    Update-LowQuotaAlert -Metrics $script:lastFloatingMetrics

    if (-not $Quota.ok) {
        $notify.Icon = [System.Drawing.SystemIcons]::Error
        return
    }

    $low = $false
    foreach ($bucket in @($Quota.parsed.buckets)) {
        foreach ($window in @($bucket.windows)) {
            if ($null -ne $window.remainingPercent -and $window.remainingPercent -lt 15) {
                $low = $true
            }
        }
    }

    if ($low) {
        $notify.Icon = [System.Drawing.SystemIcons]::Warning
    } else {
        $notify.Icon = [System.Drawing.SystemIcons]::Information
    }
}

function Start-CodexQuotaWorker {
    $workerScript = {
        param($ModulePath, $Command, $PollSeconds, $TimeoutSeconds, $State)

        Import-Module $ModulePath -Force
        $session = $null
        $nextRefreshAt = Get-Date

        function Set-WorkerQuota {
            param($Quota)
            $State.LastQuota = $Quota
            $State.LastText = Format-CodexQuotaText -Quota $Quota
            $State.LastOneLine = Format-CodexQuotaOneLine -Quota $Quota
            $State.UpdatedAt = Get-Date
        }

        function New-WorkerErrorQuota {
            param([string] $Message)
            return [pscustomobject] [ordered] @{
                ok = $false
                checkedAt = Get-Date
                summary = $Message
                account = $null
                rateLimits = $null
                parsed = $null
                commandLine = $null
                raw = @()
                diagnostics = @()
                error = $Message
            }
        }

        while (-not $State.StopRequested) {
            $pauseUntil = $State.PauseUntil
            if ($null -ne $pauseUntil -and (Get-Date) -lt $pauseUntil -and -not $State.RefreshRequested) {
                Start-Sleep -Milliseconds 250
                continue
            }

            $shouldRefresh = $State.RefreshRequested -or (Get-Date) -ge $nextRefreshAt
            if (-not $shouldRefresh) {
                Start-Sleep -Milliseconds 250
                continue
            }

            $State.RefreshRequested = $false
            $State.IsRefreshing = $true

            try {
                if ($null -eq $session) {
                    $session = Start-CodexRpcSession -CodexCommand $Command -TimeoutSeconds $TimeoutSeconds
                    $State.CurrentProcessId = $session.process.Id
                }

                $quota = Get-CodexQuotaFromSession -Session $session -TimeoutSeconds $TimeoutSeconds
                Set-WorkerQuota -Quota $quota

                if (-not $quota.ok -and $quota.summary -match "No response|timeout|closed|broken|pipe|protocol") {
                    Stop-CodexRpcSession -Session $session
                    $session = $null
                    $State.CurrentProcessId = $null
                }
            } catch {
                if ($null -ne $session) {
                    Stop-CodexRpcSession -Session $session
                    $session = $null
                    $State.CurrentProcessId = $null
                }
                Set-WorkerQuota -Quota (New-WorkerErrorQuota $_.Exception.Message)
            } finally {
                $State.IsRefreshing = $false
                $nextRefreshAt = (Get-Date).AddSeconds($PollSeconds)
            }
        }

        if ($null -ne $session) {
            Stop-CodexRpcSession -Session $session
            $State.CurrentProcessId = $null
        }
    }

    $script:workerRunspace = [runspacefactory]::CreateRunspace()
    $script:workerRunspace.Open()
    $script:workerPowerShell = [powershell]::Create()
    $script:workerPowerShell.Runspace = $script:workerRunspace
    [void] $script:workerPowerShell.AddScript($workerScript.ToString()).
        AddArgument($modulePath).
        AddArgument($CodexCommand).
        AddArgument($script:pollSeconds).
        AddArgument($TimeoutSeconds).
        AddArgument($script:sharedState)
    $script:workerHandle = $script:workerPowerShell.BeginInvoke()
}

function Stop-CodexQuotaWorker {
    $script:sharedState.StopRequested = $true

    try {
        if ($null -ne $script:workerHandle) {
            [void] $script:workerHandle.AsyncWaitHandle.WaitOne(3000)
            if ($script:workerHandle.IsCompleted -and $null -ne $script:workerPowerShell) {
                $script:workerPowerShell.EndInvoke($script:workerHandle)
            } else {
                $pidToKill = $script:sharedState.CurrentProcessId
                if ($pidToKill) {
                    taskkill.exe /PID $pidToKill /T /F | Out-Null
                }
                if ($null -ne $script:workerPowerShell) {
                    $script:workerPowerShell.Stop()
                }
            }
        }
    } catch {}

    try {
        if ($null -ne $script:workerPowerShell) { $script:workerPowerShell.Dispose() }
    } catch {}

    try {
        if ($null -ne $script:workerRunspace) {
            $script:workerRunspace.Close()
            $script:workerRunspace.Dispose()
        }
    } catch {}
}

function Request-CodexQuotaRefresh {
    $script:sharedState.RefreshRequested = $true
    $script:sharedState.IsRefreshing = $true
    $statusItem.Text = "正在刷新..."
    $notify.Text = Limit-Text "Codex 额度：正在刷新"
    Set-FloatingQuotaStatus -Quota $script:lastQuota -Refreshing
}

function Toggle-CodexQuotaPause {
    if ($null -ne $script:pauseUntil -and (Get-Date) -lt $script:pauseUntil) {
        $script:pauseUntil = $null
        $script:sharedState.PauseUntil = $null
        $statusItem.Text = "已恢复刷新"
        Request-CodexQuotaRefresh
    } else {
        $script:pauseUntil = (Get-Date).AddMinutes(30)
        $script:sharedState.PauseUntil = $script:pauseUntil
        $script:sharedState.IsRefreshing = $false
        $statusItem.Text = "已暂停刷新，直到 $($script:pauseUntil.ToString("HH:mm"))"
        if ($null -ne $script:lastFloatingMetrics) {
            $script:lastFloatingMetrics.state = "已暂停"
            Set-FloatingLabelsFromMetrics -Metrics $script:lastFloatingMetrics
        }
    }
    Update-TrayMenuState
}

function Sync-TrayFromWorker {
    if (-not $script:floatingWindowHiddenByUser -and $floatingForm.Visible) {
        Ensure-FloatingWindowTopMost
    }

    $updatedAt = $script:sharedState.UpdatedAt
    if ($null -ne $updatedAt -and $updatedAt -ne $script:lastUpdatedAt) {
        $script:lastUpdatedAt = $updatedAt
        Set-TrayStatus -Quota $script:sharedState.LastQuota
    } elseif ($script:sharedState.IsRefreshing) {
        $statusItem.Text = "正在刷新..."
        Set-FloatingQuotaStatus -Quota $script:lastQuota -Refreshing
    } elseif ($null -eq $script:lastQuota) {
        $statusItem.Text = "等待首次刷新..."
        Set-FloatingQuotaStatus -Quota $null
    }

    if ($null -ne $script:pauseUntil -and (Get-Date) -lt $script:pauseUntil) {
        $statusItem.Text = "已暂停刷新，直到 $($script:pauseUntil.ToString("HH:mm"))"
        if ($null -ne $script:lastFloatingMetrics) {
            $script:lastFloatingMetrics.state = "已暂停"
            Set-FloatingLabelsFromMetrics -Metrics $script:lastFloatingMetrics
        }
    } elseif ($null -ne $script:pauseUntil) {
        $script:pauseUntil = $null
        $script:sharedState.PauseUntil = $null
        Update-TrayMenuState
        Request-CodexQuotaRefresh
    }
}

function Show-CodexQuotaDetails {
    if ($null -eq $script:lastQuota) {
        Request-CodexQuotaRefresh
        $script:lastText = "Codex 额度：正在刷新"
    }

    [void] [System.Windows.Forms.MessageBox]::Show(
        $script:lastText,
        "Codex 额度",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information
    )
}

$refreshItem.Add_Click({ Request-CodexQuotaRefresh })
$showItem.Add_Click({ Show-CodexQuotaDetails })
$toggleFloatingItem.Add_Click({ Set-FloatingWindowVisibility -Visible:$script:floatingWindowHiddenByUser })
$compactModeItem.Add_Click({ Set-FloatingDisplayPreference -Mode "Compact" })
$fullModeItem.Add_Click({ Set-FloatingDisplayPreference -Mode "Full" })
$opacityHighItem.Add_Click({ Set-FloatingOpacityPreference -Level "High" })
$opacityMediumItem.Add_Click({ Set-FloatingOpacityPreference -Level "Medium" })
$opacityLowItem.Add_Click({ Set-FloatingOpacityPreference -Level "Low" })
$resetPositionItem.Add_Click({ Reset-FloatingWindowPosition })
$pauseRefreshItem.Add_Click({ Toggle-CodexQuotaPause })
$copyItem.Add_Click({
    if ($null -eq $script:lastQuota) {
        Request-CodexQuotaRefresh
        $script:lastText = "Codex 额度：正在刷新"
    }
    [System.Windows.Forms.Clipboard]::SetText($script:lastText)
})
$openUsageItem.Add_Click({
    Start-Process "https://chatgpt.com/codex/settings/usage"
})
$quitItem.Add_Click({
    Stop-CodexQuotaWorker
    $floatingForm.Hide()
    $floatingForm.Dispose()
    $tooltip.Dispose()
    $notify.Visible = $false
    $notify.Dispose()
    [System.Windows.Forms.Application]::Exit()
})
$notify.Add_DoubleClick({ Show-CodexQuotaDetails })

$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = 1000
$timer.Add_Tick({ Sync-TrayFromWorker })
$timer.Start()

Start-CodexQuotaWorker
Update-TrayMenuState
Apply-FloatingDisplayMode
if (-not $script:floatingWindowHiddenByUser) {
    $floatingForm.Show()
    Ensure-FloatingWindowTopMost
}
[System.Windows.Forms.Application]::Run()
