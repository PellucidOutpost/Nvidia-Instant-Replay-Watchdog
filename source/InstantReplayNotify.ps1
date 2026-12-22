
# Instant Replay notification popup.
# HUD-style overlay (transparent background, click-through) shown on the monitor where the game window is (fallback: foreground window's monitor, then primary).
# Does not activate / steal focus. Auto-dismisses. Read-only toward NVIDIA.
param(
    [string]$State = 'UNKNOWN',
    [string]$Game = '',
    [string]$Reason = 'started',     # started | running | changed
    [int]$Seconds = 10,
    [string]$ScreenshotPath,
    [string]$InfoPath,
    [int]$GamePid = 0,
    [string]$Note = ''              # optional extra line, e.g. auto-toggle result
)

$ErrorActionPreference = 'Continue'
$AppDir = $env:IR_APPDIR
if (-not $AppDir) { $AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $AppDir -and $PSScriptRoot) { $AppDir = $PSScriptRoot }
if (-not $AppDir) {
    try {
        $hostPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($hostPath) { $AppDir = Split-Path -Parent $hostPath }
    } catch {}
}
if (-not $AppDir) { $AppDir = (Get-Location).Path }
$LogFile = Join-Path $AppDir 'watcher.log'
# Program switch: while program.off exists, no overlay is shown (unless this is a manual screenshot test).
if ((Test-Path -LiteralPath (Join-Path $AppDir 'program.off')) -and -not $ScreenshotPath) { exit }
function Write-Log([string]$msg) {
    try { Add-Content -Path $LogFile -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) } catch {}
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ('IRNotify.Native' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace IRNotify {
  public static class Native {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint flags);
  }
}
'@
}

# Use physical pixels so window and monitor positions line up on scaled displays.
try { Add-Type -Namespace IRNotify -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -ErrorAction SilentlyContinue; [void][IRNotify.Dpi]::SetProcessDPIAware() } catch {}

if (-not ('IRNotify.Win' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace IRNotify {
  public static class Win {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hWnd, uint cmd);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    public static List<IntPtr> TopLevelWindowsForProcess(uint pid) {
      var list = new List<IntPtr>();
      EnumWindows(delegate(IntPtr h, IntPtr l) {
        uint p; GetWindowThreadProcessId(h, out p);
        if (p == pid && IsWindowVisible(h) && GetWindow(h, 4) == IntPtr.Zero) {
          RECT r; GetWindowRect(h, out r);
          if ((r.Right - r.Left) > 200 && (r.Bottom - r.Top) > 150) list.Add(h);
        }
        return true;
      }, IntPtr.Zero);
      return list;
    }
  }
}
'@
}

function Read-SharedText([string]$path) {
    $fs = [System.IO.File]::Open($path, 'Open', 'Read', 'ReadWrite,Delete')
    try { $sr = New-Object System.IO.StreamReader($fs); return $sr.ReadToEnd() } finally { $fs.Close() }
}

# PID of the game NVIDIA currently detects (NVIDIA Overlay log: "SetProcessId processId N"; 0 = no game).
function Get-NvidiaGamePid {
    try {
        $log = Join-Path $env:LOCALAPPDATA 'NVIDIA Corporation\NVIDIA Overlay\CxNative_NVIDIA Overlay.log'
        if (-not (Test-Path $log)) { return 0 }
        $lines = (Read-SharedText $log) -split "\r?\n"
        for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            if ($lines[$i] -match 'SetProcessId processId (\d+)') { return [int]$Matches[1] }
        }
    } catch {}
    return 0
}

function Get-GameWindowHandle([int]$gamePid) {
    if ($gamePid -le 0) { return [IntPtr]::Zero }
    $p = Get-Process -Id $gamePid -ErrorAction SilentlyContinue
    if (-not $p) { return [IntPtr]::Zero }
    if ($p.MainWindowHandle -ne [IntPtr]::Zero) { return $p.MainWindowHandle }
    $wins = [IRNotify.Win]::TopLevelWindowsForProcess([uint32]$gamePid)
    if ($wins.Count -gt 0) { return $wins[0] }
    return [IntPtr]::Zero
}

$screens = [System.Windows.Forms.Screen]::AllScreens
$primary = [System.Windows.Forms.Screen]::PrimaryScreen
$target = $null
$which = ''
$gameHwnd = [IntPtr]::Zero
$usedPid = 0

# 1) The game's own window: explicit PID, else the game NVIDIA detects, else a process whose window title matches the game name.
$candidates = New-Object System.Collections.Generic.List[int]
if ($GamePid -gt 0) { $candidates.Add($GamePid) }
$nvPid = Get-NvidiaGamePid
if ($nvPid -gt 0 -and -not $candidates.Contains($nvPid)) { $candidates.Add($nvPid) }
if ($Game) {
    foreach ($p in Get-Process -ErrorAction SilentlyContinue) {
        try {
            if ($p.MainWindowHandle -ne [IntPtr]::Zero -and $p.MainWindowTitle -and
                ($p.MainWindowTitle -like "*$Game*" -or $Game -like "*$($p.MainWindowTitle)*") -and -not $candidates.Contains($p.Id)) {
                $candidates.Add($p.Id)
            }
        } catch {}
    }
}
foreach ($cpid in $candidates) {
    $h = Get-GameWindowHandle $cpid
    if ($h -ne [IntPtr]::Zero) { $gameHwnd = $h; $usedPid = $cpid; break }
}
if ($gameHwnd -ne [IntPtr]::Zero) {
    $target = [System.Windows.Forms.Screen]::FromHandle($gameHwnd)
    $which = "monitor of the game window (game PID $usedPid)"
}

# 2) Fallback: the foreground window's monitor.
if (-not $target) {
    $fg = [IRNotify.Native]::GetForegroundWindow()
    if ($fg -ne [IntPtr]::Zero) {
        $fgPid = [uint32]0
        [void][IRNotify.Win]::GetWindowThreadProcessId($fg, [ref]$fgPid)
        $target = [System.Windows.Forms.Screen]::FromHandle($fg)
        $which = "monitor of the foreground window (game window not found)"
    }
}

# 3) Last resort: the primary monitor.
if (-not $target) { $target = $primary; $which = 'primary monitor (no game or foreground window found)' }

$State = $State.ToUpper()
switch ($State) {
    'ON'  { $big = 'ON';  $color = [System.Drawing.Color]::FromArgb(118, 220, 0); $headline = 'NVIDIA Instant Replay is ON' }
    'OFF' { $big = 'OFF'; $color = [System.Drawing.Color]::FromArgb(235, 70, 70); $headline = 'NVIDIA Instant Replay is OFF' }
    default { $big = '?'; $color = [System.Drawing.Color]::Gold; $headline = 'NVIDIA Instant Replay status unknown' }
}
switch ($Reason) {
    'running' { $sub = if ($Game) { "$Game is running" } else { 'A game is running' } }
    'changed' { $sub = if ($Game) { "Instant Replay changed while $Game is running" } else { 'Instant Replay changed while a game is running' } }
    default   { $sub = if ($Game) { "$Game started" } else { 'A game started' } }
}
if ($State -eq 'OFF' -and -not $Note) { $sub += '  -  Instant Replay is off' }
elseif ($State -eq 'ON') { $sub += '  -  recent gameplay is being recorded' }


if ($Note) { $sub = $Note }

if ($Reason -eq 'clip') {
    # Voice-triggered replay save
    $line2Override = 'Voice command: "clip"'
    if ($Note -like 'Voice clips paused*') { $big = 'PAUSED'; $color = [System.Drawing.Color]::Gold }
    elseif ($State -eq 'ON') { $big = 'CLIP'; $color = [System.Drawing.Color]::FromArgb(118, 220, 0); if (-not $Note) { $sub = 'Clip saved' } }
    elseif (-not $Note) { $sub = 'Heard "clip", but Instant Replay is OFF - no clip saved' }
}

# ---------- HUD overlay: per-pixel alpha layered window, click-through, never activates ----------
if (-not ('IROverlay.Layered' -as [type])) {
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace IROverlay {
  public class OverlayForm : Form {
    public OverlayForm() {
      FormBorderStyle = FormBorderStyle.None;
      ShowInTaskbar = false;
      StartPosition = FormStartPosition.Manual;
      TopMost = true;
    }
    protected override bool ShowWithoutActivation { get { return true; } }
    protected override CreateParams CreateParams {
      get {
        CreateParams cp = base.CreateParams;
        cp.ExStyle |= 0x00080000; // WS_EX_LAYERED
        cp.ExStyle |= 0x00000020; // WS_EX_TRANSPARENT (click-through)
        cp.ExStyle |= 0x08000000; // WS_EX_NOACTIVATE
        cp.ExStyle |= 0x00000080; // WS_EX_TOOLWINDOW (no taskbar / Alt+Tab)
        cp.ExStyle |= 0x00000008; // WS_EX_TOPMOST
        return cp;
      }
    }
  }

  public static class Layered {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x; public int y; public POINT(int a, int b) { x = a; y = b; } }
    [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int cx; public int cy; public SIZE(int a, int b) { cx = a; cy = b; } }
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    struct BLENDFUNCTION { public byte BlendOp; public byte BlendFlags; public byte SourceConstantAlpha; public byte AlphaFormat; }

    [DllImport("user32.dll", ExactSpelling = true, SetLastError = true)]
    static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr hdcDst, ref POINT pptDst, ref SIZE psize, IntPtr hdcSrc, ref POINT pptSrc, int crKey, ref BLENDFUNCTION pblend, int dwFlags);
    [DllImport("user32.dll", ExactSpelling = true)] static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll", ExactSpelling = true)] static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll", ExactSpelling = true)] static extern IntPtr CreateCompatibleDC(IntPtr hDC);
    [DllImport("gdi32.dll", ExactSpelling = true)] static extern bool DeleteDC(IntPtr hdc);
    [DllImport("gdi32.dll", ExactSpelling = true)] static extern IntPtr SelectObject(IntPtr hDC, IntPtr hObject);
    [DllImport("gdi32.dll", ExactSpelling = true)] static extern bool DeleteObject(IntPtr hObject);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int X, int Y, int cx, int cy, uint flags);

    public static void SetBitmap(Form form, Bitmap bmp, byte alpha) {
      IntPtr screenDc = GetDC(IntPtr.Zero);
      IntPtr memDc = CreateCompatibleDC(screenDc);
      IntPtr hBitmap = IntPtr.Zero;
      IntPtr oldBitmap = IntPtr.Zero;
      try {
        hBitmap = bmp.GetHbitmap(Color.FromArgb(0));
        oldBitmap = SelectObject(memDc, hBitmap);
        SIZE size = new SIZE(bmp.Width, bmp.Height);
        POINT src = new POINT(0, 0);
        POINT dst = new POINT(form.Left, form.Top);
        BLENDFUNCTION blend = new BLENDFUNCTION();
        blend.BlendOp = 0; blend.BlendFlags = 0; blend.SourceConstantAlpha = alpha; blend.AlphaFormat = 1; // AC_SRC_ALPHA
        UpdateLayeredWindow(form.Handle, screenDc, ref dst, ref size, memDc, ref src, 0, ref blend, 2); // ULW_ALPHA
      } finally {
        ReleaseDC(IntPtr.Zero, screenDc);
        if (hBitmap != IntPtr.Zero) { SelectObject(memDc, oldBitmap); DeleteObject(hBitmap); }
        DeleteDC(memDc);
      }
    }
  }
}
'@
}

# Draw the HUD text onto a transparent bitmap: right-aligned lines with a soft dark shadow/glow for readability.
function New-HudBitmap([string]$label, [string]$big, [System.Drawing.Color]$bigColor, [string]$line2, [string]$line3) {
    $W = 760; $H = 300
    $bmp = New-Object System.Drawing.Bitmap($W, $H, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.Clear([System.Drawing.Color]::FromArgb(0, 0, 0, 0))

    $items = @(
        @{ Text = $label; Font = New-Object System.Drawing.Font('Segoe UI Semibold', 30, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel); Color = [System.Drawing.Color]::White; Y = 8 },
        @{ Text = $big;   Font = New-Object System.Drawing.Font('Segoe UI', 100, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel); Color = $bigColor; Y = 46 },
        @{ Text = $line2; Font = New-Object System.Drawing.Font('Segoe UI', 23, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel); Color = [System.Drawing.Color]::White; Y = 196 },
        @{ Text = $line3; Font = New-Object System.Drawing.Font('Segoe UI', 21, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel); Color = [System.Drawing.Color]::FromArgb(235, 235, 235); Y = 232 }
    )
    $fmt = New-Object System.Drawing.StringFormat
    $fmt.Alignment = 'Far'
    foreach ($it in $items) {
        if (-not $it.Text) { continue }
        $rect = New-Object System.Drawing.RectangleF(0, $it.Y, ($W - 6), 120)
        # shadow / glow: several offset dark draws
        $shadow = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(70, 0, 0, 0))
        foreach ($d in @(@(-2,0), @(2,0), @(0,-2), @(0,2), @(-2,-2), @(2,2), @(-2,2), @(2,-2), @(3,3), @(0,4))) {
            $r2 = New-Object System.Drawing.RectangleF(($rect.X + $d[0]), ($rect.Y + $d[1]), $rect.Width, $rect.Height)
            $g.DrawString($it.Text, $it.Font, $shadow, $r2, $fmt)
        }
        $shadow.Dispose()
        $brush = New-Object System.Drawing.SolidBrush($it.Color)
        $g.DrawString($it.Text, $it.Font, $brush, $rect, $fmt)
        $brush.Dispose()
    }
    $g.Dispose()
    return $bmp
}

$line2 = if ($Game) { $Game } else { '' }
$form = New-Object IROverlay.OverlayForm
$W = 760; $H = 300
$wa = $target.WorkingArea
$form.Bounds = New-Object System.Drawing.Rectangle(($wa.Right - $W - 30), ($wa.Bottom - $H - 30), $W, $H)
if ($Reason -eq 'clip') { $line2 = '' }
$hud = New-HudBitmap 'NVIDIA Instant Replay' $big $color $line2 $sub

$before = [IROverlay.Layered]::GetForegroundWindow()
$form.Show()
[IROverlay.Layered]::SetBitmap($form, $hud, 255)
# topmost without activating
[void][IROverlay.Layered]::SetWindowPos($form.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x0001 -bor 0x0002 -bor 0x0010)
$after = [IROverlay.Layered]::GetForegroundWindow()

$ex = [IROverlay.Layered]::GetWindowLong($form.Handle, -20)
$flags = @()
if ($ex -band 0x00080000) { $flags += 'layered' }
if ($ex -band 0x00000020) { $flags += 'click-through' }
if ($ex -band 0x08000000) { $flags += 'no-activate' }
if ($ex -band 0x00000080) { $flags += 'toolwindow' }
if ($ex -band 0x00000008) { $flags += 'topmost' }
$b = $form.Bounds
$msg = ("Overlay shown: {0} | {1} | {2} | placed on {3} ({4}) at {5},{6} | styles: {7} | foreground before={8} after={9}" -f $State, $Game, $Reason, $target.DeviceName, $which, $b.X, $b.Y, ($flags -join ','), $before, $after)
Write-Log $msg
if ($InfoPath) {
    @(
        "state=$State", "game=$Game", "reason=$Reason", "note=$Note",
        "monitors=" + (($screens | ForEach-Object { $_.DeviceName + ' primary=' + $_.Primary + ' ' + $_.Bounds }) -join '; '),
        "target=" + $target.DeviceName + " (" + $which + ")",
        "game_hwnd=" + $gameHwnd,
        "window_bounds=" + $b,
        "inside_target=" + $target.Bounds.Contains($b.Location),
        "styles=" + ($flags -join ','),
        "foreground_before=" + $before, "foreground_after=" + $after
    ) | Set-Content -Path $InfoPath
}

# Hold, then fade out over ~1.5 s
$hold = [Math]::Max(2, $Seconds - 2)
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt $hold) {
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 50
}
if ($ScreenshotPath) {
    try {
        # Capture the screen area under the overlay (the overlay is transparent, so this shows it as drawn over the game).
        Start-Sleep -Milliseconds 100
        $shot = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        $sg = [System.Drawing.Graphics]::FromImage($shot)
        $sg.CopyFromScreen($form.Left, $form.Top, 0, 0, $shot.Size)
        $sg.Dispose()
        $shot.Save($ScreenshotPath, [System.Drawing.Imaging.ImageFormat]::Png)
        $shot.Dispose()
    } catch { Write-Log ("Overlay screenshot failed: " + $_.Exception.Message) }
}
$fade = [Diagnostics.Stopwatch]::StartNew()
while ($fade.Elapsed.TotalMilliseconds -lt 1500) {
    $a = [byte][Math]::Max(0, 255 - [int](255 * $fade.Elapsed.TotalMilliseconds / 1500))
    [IROverlay.Layered]::SetBitmap($form, $hud, $a)
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 40
}
$form.Close()
$hud.Dispose()
