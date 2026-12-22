
# Instant Replay Game Watcher
# Runs hidden in the background. When a game launches, shows a Windows notification saying
# whether NVIDIA Instant Replay is ON or OFF. Read-only toward NVIDIA: never changes any NVIDIA setting.
param(
    [switch]$TestNotify,          # send one notification for the game NVIDIA currently sees (or a sample) and exit
    [switch]$DetectOnly,          # print what is detected as running games, no notifications, no loop
        [string]$SimulateGamePath,    # treat a process whose exe path equals this as a game (for testing)
    [switch]$NotifyExisting,      # also notify for games that are already running when the watcher starts (testing)
    [int]$PollSeconds = 3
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
$CheckerPs1 = Join-Path $AppDir 'InstantReplayChecker.ps1'
$LogFile    = Join-Path $AppDir 'watcher.log'
$NvOverlayLog = Join-Path $env:LOCALAPPDATA 'NVIDIA Corporation\NVIDIA Overlay\CxNative_NVIDIA Overlay.log'
$Aumid = 'PellucidOutpost.InstantReplayChecker'

function Write-Log([string]$msg) {
    try {
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 1MB) { Move-Item $LogFile "$LogFile.old" -Force }
        Add-Content -Path $LogFile -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg)
    } catch {}
}

function Read-SharedText([string]$path) {
    $fs = [System.IO.File]::Open($path, 'Open', 'Read', 'ReadWrite,Delete')
    try { $sr = New-Object System.IO.StreamReader($fs); return $sr.ReadToEnd() } finally { $fs.Close() }
}

# ---------- Instant Replay status (reuses the checker's own logic) ----------
function Get-IRState {
    try {
        # Same rule as the checker window: Instant Replay flag, plus the overlay/capture master switch.
        $k = Get-ItemProperty -Path 'HKCU:\Software\NVIDIA Corporation\Global\ShadowPlay\NVSPCAPS' -ErrorAction Stop
        $flag = $k.'{1B1D3DAA-601D-49E5-8508-81736CA28C6D}'
        if ($null -eq $flag) { return 'UNKNOWN' }
        $on = $false
        if ($flag -is [byte[]]) { foreach ($b in $flag) { if ($b -ne 0) { $on = $true } } } else { $on = ([int64]$flag -ne 0) }
        $master = $k.IsShadowPlayEnabled
        if ($master -is [byte[]]) { $mOn = $false; foreach ($b in $master) { if ($b -ne 0) { $mOn = $true } }; if (-not $mOn) { $on = $false } }
        if ($on) { return 'ON' } else { return 'OFF' }
    } catch {}
    return 'UNKNOWN'
}

# ---------- Toast notification ----------
function Register-ToastIdentity {
    try {
        $lnkPath = Join-Path ([Environment]::GetFolderPath('Programs')) 'Instant Replay Checker.lnk'
        if (-not ('IRShortcut.AppId' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace IRShortcut {
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore {
    int GetCount(out uint cProps);
    int GetAt(uint iProp, out PROPERTYKEY pkey);
    int GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
    int SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
    int Commit();
  }
  [StructLayout(LayoutKind.Sequential)] public struct PROPERTYKEY { public Guid fmtid; public int pid; }
  [StructLayout(LayoutKind.Explicit)] public struct PROPVARIANT {
    [FieldOffset(0)] public ushort vt;
    [FieldOffset(8)] public IntPtr p;
    [FieldOffset(16)] public IntPtr p2;
  }
  [ComImport, Guid("00021401-0000-0000-C000-000000000046")] class CShellLink {}
  [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IShellLinkW {
    int GetPath(IntPtr pszFile, int cch, IntPtr pfd, uint fFlags);
    int GetIDList(out IntPtr ppidl); int SetIDList(IntPtr pidl);
    int GetDescription(IntPtr pszName, int cch); int SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
    int GetWorkingDirectory(IntPtr pszDir, int cch); int SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
    int GetArguments(IntPtr pszArgs, int cch); int SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
    int GetHotkey(out short pwHotkey); int SetHotkey(short wHotkey);
    int GetShowCmd(out int piShowCmd); int SetShowCmd(int iShowCmd);
    int GetIconLocation(IntPtr pszIconPath, int cch, out int piIcon);
    int SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
    int SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, uint dwReserved);
    int Resolve(IntPtr hwnd, uint fFlags);
    int SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
  }
  [ComImport, Guid("0000010b-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPersistFile {
    int GetClassID(out Guid pClassID);
    int IsDirty();
    int Load([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, uint dwMode);
    int Save([MarshalAs(UnmanagedType.LPWStr)] string pszFileName, [MarshalAs(UnmanagedType.Bool)] bool fRemember);
    int SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string pszFileName);
    int GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string ppszFileName);
  }
  public static class AppId {
    public static void Create(string lnkPath, string target, string args, string appId) {
      var link = (IShellLinkW)new CShellLink();
      link.SetPath(target);
      link.SetArguments(args);
      link.SetDescription("Instant Replay Checker");
      var store = (IPropertyStore)link;
      var key = new PROPERTYKEY { fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), pid = 5 };
      var pv = new PROPVARIANT { vt = 31, p = Marshal.StringToCoTaskMemUni(appId) };
      store.SetValue(ref key, ref pv);
      store.Commit();
      ((IPersistFile)link).Save(lnkPath, true);
    }
  }
}
'@
        }
        $exePath = Join-Path $AppDir 'InstantReplayChecker.exe'
        $psExe = if (Test-Path $exePath) { $exePath } else { Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe' }
        $checkerArgs = if (Test-Path $exePath) { '' } else { '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $CheckerPs1 + '"' }
        [IRShortcut.AppId]::Create($lnkPath, $psExe, $checkerArgs, $Aumid)
        if (-not (Test-Path "HKCU:\Software\Classes\AppUserModelId\$Aumid")) {
            New-Item -Path "HKCU:\Software\Classes\AppUserModelId\$Aumid" -Force | Out-Null
        }
        Set-ItemProperty -Path "HKCU:\Software\Classes\AppUserModelId\$Aumid" -Name DisplayName -Value 'Instant Replay Checker'
        $ico = Get-ChildItem 'C:\Program Files\NVIDIA Corporation' -Filter 'NVIDIA Overlay.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($ico) { Set-ItemProperty -Path "HKCU:\Software\Classes\AppUserModelId\$Aumid" -Name IconUri -Value $ico.FullName }
    } catch {
        Write-Log ("Toast identity setup failed: " + $_.Exception.Message)
    }
}

function Show-Toast([string]$title, [string]$body) {
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $esc = { param($s) [System.Security.SecurityElement]::Escape($s) }
        $xml = "<toast><visual><binding template='ToastGeneric'><text>" + (& $esc $title) + "</text><text>" + (& $esc $body) + "</text></binding></visual></toast>"
        $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
        $doc.LoadXml($xml)
        $toast = New-Object Windows.UI.Notifications.ToastNotification $doc
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($Aumid).Show($toast)
        Write-Log "Toast shown: $title | $body"
        return $true
    } catch {
        Write-Log ("Toast failed: " + $_.Exception.Message)
        try {
            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            $ni = New-Object System.Windows.Forms.NotifyIcon
            $ni.Icon = [System.Drawing.SystemIcons]::Information
            $ni.Visible = $true
            $ni.ShowBalloonTip(8000, $title, $body, [System.Windows.Forms.ToolTipIcon]::Info)
            Start-Sleep -Seconds 9
            $ni.Dispose()
            Write-Log "Balloon fallback shown"
            return $true
        } catch { Write-Log ("Balloon fallback failed: " + $_.Exception.Message) }
        return $false
    }
}

# ---------- Auto-enable Instant Replay when it is OFF while a game is running ----------
# Sends NVIDIA's Instant Replay toggle hotkey (read from the registry; default Alt+Shift+F10).
# Only sends when the state is confidently OFF, because the hotkey toggles.
if (-not ('IRKeys.Sender' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace IRKeys {
  public static class Sender {
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Explicit)] struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public InputUnion U; }
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint uCode, uint uMapType);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);

    static INPUT Key(ushort vk, bool up) {
      INPUT i = new INPUT();
      i.type = 1; // INPUT_KEYBOARD
      i.U.ki.wVk = vk;
      i.U.ki.wScan = (ushort)MapVirtualKey(vk, 0);
      uint f = up ? 2u : 0u; // KEYEVENTF_KEYUP
      if (vk == 0xA3 || vk == 0xA5 || vk == 0x5B || vk == 0x5C) f |= 1u; // extended keys
      i.U.ki.dwFlags = f;
      return i;
    }
    public static uint SendCombo(ushort[] keys) {
      INPUT[] inputs = new INPUT[keys.Length * 2];
      for (int i = 0; i < keys.Length; i++) inputs[i] = Key(keys[i], false);
      for (int i = 0; i < keys.Length; i++) inputs[keys.Length + i] = Key(keys[keys.Length - 1 - i], true);
      return SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT)));
    }
  }
}
'@
}

function Get-IRToggleHotkey {
    $default = @(0x12, 0x10, 0x79)   # Alt, Shift, F10
    try {
        $k = Get-ItemProperty -Path 'HKCU:\Software\NVIDIA Corporation\Global\ShadowPlay\NVSPCAPS' -ErrorAction Stop
        $cntRaw = $k.IRToggleHKeyCount
        if ($null -eq $cntRaw) { return @{ Keys = $default; Source = 'default (no IRToggleHKeyCount)' } }
        $cnt = if ($cntRaw -is [byte[]]) { [BitConverter]::ToUInt32($cntRaw, 0) } else { [int]$cntRaw }
        if ($cnt -lt 1 -or $cnt -gt 6) { return @{ Keys = $default; Source = "default (bad count $cnt)" } }
        $keys = @()
        for ($i = 0; $i -lt $cnt; $i++) {
            $v = $k."IRToggleHKey$i"
            if ($null -eq $v) { return @{ Keys = $default; Source = 'default (missing key entry)' } }
            $keys += [int]($(if ($v -is [byte[]]) { [BitConverter]::ToUInt32($v, 0) } else { $v }))
        }
        return @{ Keys = $keys; Source = 'registry' }
    } catch {
        return @{ Keys = $default; Source = 'default (registry read failed)' }
    }
}

function Format-Hotkey([int[]]$keys) {
    ($keys | ForEach-Object {
        switch ($_) {
            0x10 { 'Shift' } 0x11 { 'Ctrl' } 0x12 { 'Alt' }
            0xA0 { 'LShift' } 0xA1 { 'RShift' } 0xA2 { 'LCtrl' } 0xA3 { 'RCtrl' } 0xA4 { 'LAlt' } 0xA5 { 'RAlt' }
            default { if ($_ -ge 0x70 -and $_ -le 0x87) { 'F' + ($_ - 0x6F) } else { [string][char]$_ } }
        }
    }) -join '+'
}

# Returns hashtable: State (resulting), Note (overlay line), Attempted (bool)
function Enable-InstantReplayIfOff([string]$context) {
    $state = Get-IRState
    if (Test-ProgramOff) {
        Write-Log "Auto-enable skipped ($context): the program is turned OFF."
        return @{ State = $state; Note = ''; Attempted = $false }
    }
    if ($state -ne 'OFF') { return @{ State = $state; Note = ''; Attempted = $false } }
    if ($script:LastAutoEnable -and ((Get-Date) - $script:LastAutoEnable).TotalSeconds -lt 60) {
        Write-Log "Auto-enable skipped ($context): last attempt was less than 60 s ago (cooldown)."
        return @{ State = 'OFF'; Note = 'Instant Replay is OFF (auto-enable cooling down)'; Attempted = $false }
    }
    $script:LastAutoEnable = Get-Date
    $hk = Get-IRToggleHotkey
    $hkText = Format-Hotkey $hk.Keys
    $maxAttempts = 3   # one send + up to two retries
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        $pre = Get-IRState
        if ($pre -ne 'OFF') {
            Write-Log "Auto-enable ($context): state is now $pre before attempt $attempt; not sending the hotkey."
            return @{ State = $pre; Note = $(if ($pre -eq 'ON') { 'Instant Replay was OFF, now ON' } else { '' }); Attempted = $true }
        }
        # Don't send while the user is physically holding modifier keys that would alter the combo.
        $held = @()
        foreach ($m in @(@(0x11, 'Ctrl'), @(0x5B, 'Win'), @(0x5C, 'Win'))) { if ([IRKeys.Sender]::GetAsyncKeyState($m[0]) -band 0x8000) { $held += $m[1] } }
        if ($held.Count) { Start-Sleep -Seconds 2 }
        $sent = [IRKeys.Sender]::SendCombo([uint16[]]$hk.Keys)
        Write-Log ("Auto-enable ($context): Instant Replay OFF -> sent hotkey $hkText ($($hk.Source)), attempt $attempt/$maxAttempts, SendInput=$sent. Focus not changed.")
        Start-Sleep -Seconds 4
        $post = Get-IRState
        Write-Log "Auto-enable ($context): state after attempt $attempt = $post"
        if ($post -eq 'ON') {
            return @{ State = 'ON'; Note = 'Instant Replay was OFF - turned it ON automatically'; Attempted = $true }
        }
    }
    $final = Get-IRState
    Write-Log "Auto-enable ($context): gave up after $maxAttempts attempts; state = $final"
    return @{ State = $final; Note = "Instant Replay is OFF - couldn't turn it on automatically (tried $hkText)"; Attempted = $true }
}

# ---------- Program on/off switch ----------
# The program is OFF while the file program.off exists in the app folder (set from the checker window). No file = ON.
$ProgramOffFile = Join-Path $AppDir 'program.off'
function Test-ProgramOff { Test-Path -LiteralPath $ProgramOffFile }
$script:ProgramIsOff = $false

function Close-Overlays {
    try {
        Get-CimInstance Win32_Process -Filter "Name = 'InstantReplayChecker.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match '(^|\s)(--|[-/])notify(\s|$)' } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Write-Log "Closed overlay (PID $($_.ProcessId)) because the program was turned off" }
    } catch {}
}

function Show-Popup([string]$state, [string]$gameName, [string]$reason, [string]$note = '') {
    if (Test-ProgramOff) { Write-Log "Popup skipped (program is OFF): $state | $gameName | $reason"; return $false }
    # Custom popup on the second monitor (Windows toasts can only appear on the primary display).
    try {
        $exe = Join-Path $AppDir 'InstantReplayChecker.exe'
        $g = '"' + ($gameName -replace '"', '') + '"'
        if (Test-Path $exe) {
            Start-Process -FilePath $exe -ArgumentList (@('--notify', '-State', $state, '-Game', $g, '-Reason', $reason) + $(if ($note) { @('-Note', ('"' + ($note -replace '"', '') + '"')) } else { @() })) | Out-Null
        } else {
            Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', ('"' + (Join-Path $AppDir 'InstantReplayNotify.ps1') + '"'), '-State', $state, '-Game', $g, '-Reason', $reason) | Out-Null
        }
        Write-Log ("Popup requested: $state | $gameName | $reason")
        return $true
    } catch {
        Write-Log ("Popup launch failed: " + $_.Exception.Message)
        return (Show-Toast "NVIDIA Instant Replay is $state" $gameName)
    }
}

function Notify-Game([string]$gameName, [string]$reason = 'started') {
    $state = Get-IRState
    switch ($state) {
        'ON'  { $title = 'NVIDIA Instant Replay is ON' ;  $body = $(if ($reason -eq 'running') { "$gameName is running" } else { "$gameName started" }) + ". Your recent gameplay is being recorded." }
        'OFF' { $title = 'NVIDIA Instant Replay is OFF';  $body = "$gameName started. Turn Instant Replay on (Alt+Shift+F10) if you want clips." }
        default { $title = 'NVIDIA Instant Replay: status unknown'; $body = "$gameName started. Open Instant Replay Checker to see details." }
    }
    $note = ''
    if ($state -eq 'OFF') {
        $res = Enable-InstantReplayIfOff "$reason game: $gameName"
        $state = $res.State
        $note = $res.Note
    }
    [void](Show-Popup $state $gameName $reason $note)
    return $state
}

# ---------- Game detection ----------
$ExcludedExe = '^(steam|steamwebhelper|steamservice|gameoverlayui|gameoverlayui64|EpicGamesLauncher|EpicWebHelper|UnrealCEFSubProcess|UbisoftGameLauncher|upc|UplayWebCore|GalaxyClient|GalaxyCommunication|Battle\.net|Agent|EADesktop|EALauncher|Origin|RockstarService|Launcher|MinecraftLauncher|XboxPcApp|GameBar|GameBarFTServer|Overwolf|OverwolfBrowser|explorer|nvcontainer|NVIDIA Overlay|nvsphelper64|NVDisplay\.Container|crashpad_handler|UnityCrashHandler64|UnityCrashHandler32|CrashReportClient|EasyAntiCheat|EasyAntiCheat_EOS|BEService|BEService_x64|BattlEye|vgc|vgtray|powershell|pwsh|wscript|cscript|conhost|InstantReplayChecker|InstantReplayWatcher)$'

function Get-GameRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    $vdf = 'C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf'
    try {
        if (Test-Path $vdf) {
            foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) {
                $roots.Add((Join-Path ($m.Groups[1].Value -replace '\\\\', '\') 'steamapps\common'))
            }
        }
    } catch {}
    foreach ($r in @('C:\XboxGames', 'D:\XboxGames', 'D:\games', 'C:\Program Files\Epic Games', 'C:\Program Files (x86)\Epic Games',
                     'C:\Program Files (x86)\Ubisoft\Ubisoft Game Launcher\games', 'C:\Program Files (x86)\GOG Galaxy\Games',
                     'C:\Program Files\EA Games', 'C:\Program Files (x86)\Origin Games', 'C:\Riot Games', 'C:\Battlestate Games',
                     'C:\Program Files (x86)\Steam\steamapps\common')) {
        if (Test-Path $r) { $roots.Add($r) }
    }
    return ($roots | Where-Object { $_ -notmatch '(?i)\\Epic Games$' -or (Test-Path $_) } | Select-Object -Unique)
}

function Get-GameNameFromPath([string]$path, [string[]]$roots) {
    foreach ($root in $roots) {
        $prefix = $root.TrimEnd('\') + '\'
        if ($path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            $rest = $path.Substring($prefix.Length)
            $first = ($rest -split '\\')[0]
            if ($first -match '^(Epic Games Launcher|DirectXRedist|Launcher|Engine)$') { return $null }
            return $first
        }
    }
    if ($path -match '(?i)\\steamapps\\common\\([^\\]+)\\') { return $Matches[1] }
    return $null
}

# NVIDIA's overlay log records the PID of the game it detects (SetProcessId processId N), and 0 when the game exits.
function Get-NvidiaGamePid {
    try {
        if (-not (Test-Path $NvOverlayLog)) { return 0 }
        $lines = (Read-SharedText $NvOverlayLog) -split "\r?\n"
        for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            if ($lines[$i] -match 'SetProcessId processId (\d+)') { return [int]$Matches[1] }
        }
    } catch {}
    return 0
}

function Get-RunningGames([string[]]$roots) {
    $games = @{}   # key -> name
    $paths = @{}
    try { foreach ($w in Get-CimInstance Win32_Process -Property ProcessId, ExecutablePath -ErrorAction Stop) { if ($w.ExecutablePath) { $paths[[int]$w.ProcessId] = [string]$w.ExecutablePath } } } catch {}
    $procs = Get-Process -ErrorAction SilentlyContinue
    $byId = @{}
    foreach ($p in $procs) { $byId[$p.Id] = $p }

    # 1) NVIDIA's own game detection
    $nvPid = Get-NvidiaGamePid
    if ($nvPid -gt 0 -and $byId.ContainsKey($nvPid)) {
        $p = $byId[$nvPid]
        if ($p.ProcessName -notmatch $ExcludedExe) {
            $name = $null
            $pp = $null
            try { $pp = $p.Path } catch {}
            if (-not $pp -and $paths.ContainsKey($nvPid)) { $pp = $paths[$nvPid] }
            if ($pp) { $name = Get-GameNameFromPath $pp $roots }
            if (-not $name) {
                try { $name = $p.MainModule.FileVersionInfo.ProductName } catch {}
            }
            if (-not $name) { try { if ($p.MainWindowTitle) { $name = $p.MainWindowTitle } } catch {} }
            if (-not $name) { $name = $p.ProcessName }
            $games["nv:$nvPid"] = $name
            $games["pid:$nvPid"] = $name
        }
    }

    # 2) Processes running from game library folders
    foreach ($p in $procs) {
        $path = $null
        try { $path = $p.Path } catch {}
        if (-not $path -and $paths.ContainsKey($p.Id)) { $path = $paths[$p.Id] }
        if (-not $path) { continue }
        if ($SimulateGamePath -and $path -ieq $SimulateGamePath) {
            $games["sim:$($p.Id)"] = 'Simulated Game'
            continue
        }
        if ("$($p.ProcessName).exe" -match $ExcludedExe -or $p.ProcessName -match $ExcludedExe) { continue }
        if ($p.ProcessName -match '(?i)(_BE|BEService|EasyAntiCheat|CrashHandler|CrashReport|launcher|setup|unins|redist|helper)') { continue }
        $g = Get-GameNameFromPath $path $roots
        if ($g) {
            if ($games.ContainsKey("pid:$($p.Id)")) { continue }
            $games["lib:$($p.Id)"] = $g
        }
    }
    return $games
}

# ---------- Voice-triggered replay save ("clip") ----------
# Listens offline (Windows System.Speech) to the microphone and to system/output audio (WASAPI loopback).
# When "clip" is recognized, saves an NVIDIA Instant Replay with the configured save hotkey (DVRHKey*, default Alt+F10).
# To turn voice saving off, create the file voice-clips.off in this folder (checked every few seconds). Delete it to turn it back on.
if (-not ('IRVoice.Listener' -as [type])) {
Add-Type -ReferencedAssemblies System.Speech -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Speech.Recognition;
using System.Threading;

namespace IRVoice {
  [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorCo {}
  [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDeviceEnumerator {
    [PreserveSig] int EnumAudioEndpoints(int dataFlow, int mask, out IMMDeviceCollection devices);
    [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
    [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
  }
  [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDeviceCollection { [PreserveSig] int GetCount(out uint n); [PreserveSig] int Item(uint i, out IMMDevice d); }
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPropertyStore { int GetCount(out int c); int GetAt(int i, out PROPERTYKEY k); [PreserveSig] int GetValue(ref PROPERTYKEY k, out PROPVARIANT v); }
  [StructLayout(LayoutKind.Sequential)] struct PROPERTYKEY { public Guid fmtid; public int pid; }
  [StructLayout(LayoutKind.Explicit)] struct PROPVARIANT { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; [FieldOffset(16)] public IntPtr p2; }
  [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IMMDevice {
    [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
    [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
    [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
  }
  [ComImport, Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAudioClient {
    [PreserveSig] int Initialize(int shareMode, int streamFlags, long bufferDuration, long periodicity, IntPtr format, ref Guid session);
    [PreserveSig] int GetBufferSize(out uint frames);
    int GetStreamLatency(out long latency);
    int GetCurrentPadding(out uint padding);
    int IsFormatSupported(int shareMode, IntPtr format, out IntPtr closest);
    [PreserveSig] int GetMixFormat(out IntPtr format);
    int GetDevicePeriod(out long def, out long min);
    [PreserveSig] int Start();
    [PreserveSig] int Stop();
    int Reset();
    int SetEventHandle(IntPtr h);
    [PreserveSig] int GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
  }
  [ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IAudioCaptureClient {
    [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, out long devPos, out long qpcPos);
    [PreserveSig] int ReleaseBuffer(uint frames);
    [PreserveSig] int GetNextPacketSize(out uint frames);
  }

  // Blocking stream fed by the capture thread; System.Speech reads 16 kHz 16-bit mono PCM from it.
  public class FeedStream : Stream {
    readonly Queue<byte[]> q = new Queue<byte[]>();
    byte[] cur; int curPos; bool closed; long queued;
    private float peakLevel; public float PeakLevel { get { return peakLevel; } set { peakLevel = value; } }
    public void WriteChunk(byte[] b) {
      lock (q) {
        if (closed) return;
        q.Enqueue(b); queued += b.Length;
        // drop old audio if the recognizer falls behind (> 10 s)
        while (queued > 32000 * 10 && q.Count > 1) { queued -= q.Dequeue().Length; }
        Monitor.PulseAll(q);
      }
    }
    public void CloseFeed() { lock (q) { closed = true; Monitor.PulseAll(q); } }
    public long Reads; public long BytesRead;
    public string ReadLog = "";
    public override int Read(byte[] buffer, int offset, int count) { Reads++; ReadLog += "req" + count + ";"; int rr = ReadInner(buffer, offset, count); ReadLog += "got" + rr + ";"; return rr; }
    int ReadInner(byte[] buffer, int offset, int count) {
      // Fill the whole request: SAPI treats a short read as end of stream.
      int total = 0;
      lock (q) {
        while (total < count) {
          if (cur != null && curPos < cur.Length) {
            int n = Math.Min(count - total, cur.Length - curPos); pos += n;
            Array.Copy(cur, curPos, buffer, offset + total, n); curPos += n; queued -= n; BytesRead += n; total += n;
            continue;
          }
          if (q.Count > 0) { cur = q.Dequeue(); curPos = 0; continue; }
          if (closed) break;
          Monitor.Wait(q, 500);
        }
      }
      return total;
    }
    public override bool CanRead { get { return true; } }
    public override bool CanSeek { get { return true; } }
    public override bool CanWrite { get { return false; } }
    public override long Length { get { return long.MaxValue / 4; } }
    long pos; public override long Position { get { return pos; } set { pos = value; } }
    public override void Flush() {}
    public long Seeks; public override long Seek(long o, SeekOrigin s) { Seeks++; return pos; }
    public override void SetLength(long v) { throw new NotSupportedException(); }
    public override void Write(byte[] b, int o, int c) { throw new NotSupportedException(); }
  }

  public class Source {
    public string Name;           // mic | system
    public int Flow;              // 1 = capture (mic), 0 = render (loopback)
    public FeedStream Feed = new FeedStream();
    public SpeechRecognitionEngine Engine;
    public Thread CaptureThread;
    public volatile string DeviceId = "";
    public volatile string LastError = "";
    public volatile bool Stop;
    public readonly Queue<string> Events = new Queue<string>();
    public long Restarts;
    public string DeviceSpec = "";   // optional device name substring from config (mic)
    public volatile string DeviceName = "";
    public float[] ChanPeak = new float[0];
    public int Channels;
  }

  public static class Listener {
    static List<Source> sources = new List<Source>();
    static readonly Queue<string> log = new Queue<string>();
    public static double MinConfidence = 0.80;
    public static bool DebugRejects = true;

    static void Log(string s) { lock (log) { log.Enqueue(s); } }
    public static string[] DrainLog() { lock (log) { var a = log.ToArray(); log.Clear(); return a; } }

    public static string Start() {
      string res = "";
      foreach (var cfg in new[] { new { Name = "mic", Flow = 1 }, new { Name = "system", Flow = 0 } }) {
        var s = new Source { Name = cfg.Name, Flow = cfg.Flow };
        try {
          s.Engine = new SpeechRecognitionEngine(new CultureInfo("en-US"));
          var choices = new Choices("clip", "clips", "clipped", "click", "clicks", "eclipse", "flip", "slip", "lip", "club", "cliff", "blip", "equip", "skip", "trip", "grip", "tip", "chip", "klip", "clipp", "a clip", "clip it", "clip that");
          var gb = new GrammarBuilder(choices); gb.Culture = new CultureInfo("en-US");
          s.Engine.LoadGrammar(new Grammar(gb));
          var src = s;
          s.Engine.SpeechRecognized += (o, e) => {
            string txt = e.Result == null ? "" : e.Result.Text;
            float c = e.Result == null ? 0 : e.Result.Confidence;
            string tl = txt.Trim().ToLowerInvariant();
            bool isClip = tl == "clip" || tl == "a clip" || tl == "clip it" || tl == "clip that" || tl == "klip" || tl == "clipp";
            if (!isClip) { if (DebugRejects) Log("Voice (" + src.Name + "): heard [" + txt + "] (not the word clip); ignored"); }
            else if (c >= MinConfidence) { lock (src.Events) { src.Events.Enqueue(c.ToString("0.00", CultureInfo.InvariantCulture)); } }
            else if (DebugRejects) Log("Voice (" + src.Name + "): heard '" + txt + "' but confidence " + c.ToString("0.00", CultureInfo.InvariantCulture) + " is below " + MinConfidence.ToString("0.00", CultureInfo.InvariantCulture) + "; ignored");
          };
          s.Engine.SpeechRecognitionRejected += (o, e) => {
            if (!DebugRejects || e.Result == null) return;
            string alt = "";
            foreach (var a in e.Result.Alternates) { alt += a.Text + "/" + a.Confidence.ToString("0.00", CultureInfo.InvariantCulture) + " "; }
            if (alt.Trim().Length > 0) Log("Voice (" + src.Name + "): rejected speech, alternates: " + alt.Trim());
          };
          var fmt = new System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, System.Speech.AudioFormat.AudioBitsPerSample.Sixteen, System.Speech.AudioFormat.AudioChannel.Mono);
          s.Engine.SetInputToAudioStream(s.Feed, fmt);
          s.Engine.RecognizeAsync(RecognizeMode.Multiple);
          s.CaptureThread = new Thread(() => CaptureLoop(src)) { IsBackground = true, Name = "IRVoice-" + s.Name };
          s.CaptureThread.Start();
          sources.Add(s);
          res += s.Name + " started; ";
        } catch (Exception ex) { res += s.Name + " failed: " + ex.ToString() + "; "; }
      }
      return res;
    }

    // Returns "source|confidence" for each recognized "clip" since the last poll.
    public static string[] Poll() {
      var list = new List<string>();
      foreach (var s in sources) lock (s.Events) { while (s.Events.Count > 0) list.Add(s.Name + "|" + s.Events.Dequeue()); }
      return list.ToArray();
    }

    public static string Status() {
      string r = "";
      foreach (var s in sources) r += s.Name + ": peak=" + s.Feed.PeakLevel.ToString("0.000", CultureInfo.InvariantCulture) + " restarts=" + s.Restarts + (s.LastError.Length > 0 ? " err=" + s.LastError : "") + "; ";
      return r;
    }

    public static void StopAll() {
      foreach (var s in sources) { s.Stop = true; s.Feed.CloseFeed(); try { s.Engine.RecognizeAsyncCancel(); } catch {} }
    }

    static string DevName(IMMDevice d) {
      try { IPropertyStore st; if (d.OpenPropertyStore(0, out st) != 0 || st == null) return "";
        var k = new PROPERTYKEY { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 14 };
        PROPVARIANT v; if (st.GetValue(ref k, out v) != 0) return "";
        return Marshal.PtrToStringUni(v.p) ?? ""; } catch { return ""; }
    }

    // Picks the capture device: a configured name substring if it matches an active capture device, otherwise the default mic.
    static IMMDevice PickDevice(IMMDeviceEnumerator en, Source s) {
      if (s.Flow == 1 && !string.IsNullOrEmpty(s.DeviceSpec)) {
        try {
          IMMDeviceCollection c;
          if (en.EnumAudioEndpoints(1, 1, out c) == 0 && c != null) {
            uint n; c.GetCount(out n);
            for (uint i = 0; i < n; i++) { IMMDevice d; c.Item(i, out d); if (DevName(d).IndexOf(s.DeviceSpec, StringComparison.OrdinalIgnoreCase) >= 0) return d; }
          }
        } catch {}
      }
      IMMDevice dd; Marshal.ThrowExceptionForHR(en.GetDefaultAudioEndpoint(s.Flow, 0, out dd)); return dd;
    }

    static string CurrentId(IMMDeviceEnumerator en, Source s) {
      try { IMMDevice d = PickDevice(en, s); string id; d.GetId(out id); return id; } catch { return ""; }
    }

    public static void SetMicDevice(string spec) {
      foreach (var s in sources) if (s.Flow == 1) s.DeviceSpec = spec ?? "";
    }

    static string Db(float x) { return x > 0 ? (20 * Math.Log10(x)).ToString("0.0", CultureInfo.InvariantCulture) : "-inf"; }

    // Per-source levels since the last call (peaks are reset). One line per source.
    public static string[] LevelReport() {
      var r = new List<string>();
      foreach (var s in sources) {
        string chs = "";
        var cp = s.ChanPeak;
        for (int c = 0; c < cp.Length; c++) { chs += (c > 0 ? ", " : "") + "ch" + (c + 1) + " " + Db(cp[c]) + " dBFS"; cp[c] = 0; }
        float pk = s.Feed.PeakLevel; s.Feed.PeakLevel = 0;
        r.Add("Voice (" + s.Name + ") level: " + (s.DeviceName.Length > 0 ? s.DeviceName : "?") + " | " + (chs.Length > 0 ? chs : "no audio yet") + " | to recognizer " + Db(pk) + " dBFS" + (s.LastError.Length > 0 ? " | error: " + s.LastError : ""));
      }
      return r.ToArray();
    }

    static string DefaultId(int flow) {
      var en = (IMMDeviceEnumerator)(new MMDeviceEnumeratorCo());
      IMMDevice d; int hr = en.GetDefaultAudioEndpoint(flow, 0, out d);
      if (hr != 0 || d == null) return "";
      string id; d.GetId(out id); return id;
    }

    static void CaptureLoop(Source s) {
      while (!s.Stop) {
        try { CaptureOnce(s); }
        catch (Exception ex) { string m = ex.Message; if (m != s.LastError) { s.LastError = m; Log("Voice (" + s.Name + "): capture error: " + m); } }
        s.Restarts++;
        if (!s.Stop) Thread.Sleep(3000);
      }
    }

    static void CaptureOnce(Source s) {
      var en = (IMMDeviceEnumerator)(new MMDeviceEnumeratorCo());
      IMMDevice dev = PickDevice(en, s);
      string id; dev.GetId(out id);
      s.DeviceName = DevName(dev);
      Guid iid = typeof(IAudioClient).GUID;
      object o; Marshal.ThrowExceptionForHR(dev.Activate(ref iid, 23, IntPtr.Zero, out o));
      var ac = (IAudioClient)o;
      IntPtr pf; Marshal.ThrowExceptionForHR(ac.GetMixFormat(out pf));
      int tag = (ushort)Marshal.ReadInt16(pf, 0);
      int ch = (ushort)Marshal.ReadInt16(pf, 2);
      int rate = Marshal.ReadInt32(pf, 4);
      int bits = (ushort)Marshal.ReadInt16(pf, 14);
      int cb = (ushort)Marshal.ReadInt16(pf, 16);
      bool isFloat = tag == 3;
      if (tag == 0xFFFE && cb >= 22) { int sub = Marshal.ReadInt32(pf, 24); isFloat = sub == 3; }
      int blockAlign = (ushort)Marshal.ReadInt16(pf, 12);
      int flags = s.Flow == 0 ? 0x00020000 : 0; // LOOPBACK for render devices
      Guid session = Guid.Empty;
      Marshal.ThrowExceptionForHR(ac.Initialize(0, flags, 2000000L, 0, pf, ref session));
      Guid capId = typeof(IAudioCaptureClient).GUID;
      object co; Marshal.ThrowExceptionForHR(ac.GetService(ref capId, out co));
      var cap = (IAudioCaptureClient)co;
      Marshal.ThrowExceptionForHR(ac.Start());
      s.DeviceId = id; s.LastError = "";
      s.Channels = ch; s.ChanPeak = new float[ch];
      Log("Voice (" + s.Name + "): capturing " + (s.Flow == 0 ? "system audio (loopback)" : "microphone") + " from " + s.DeviceName + " at " + rate + " Hz, " + ch + " ch, " + bits + "-bit " + (isFloat ? "float" : "PCM") + (s.Flow == 1 ? "; channels combined by loudest sample" : ""));

      double ratio = rate / 16000.0;
      double pos = 0; float prev = 0; bool havePrev = false;
      var outBuf = new List<byte>(4096);
      var check = DateTime.UtcNow;
      var bytes = new byte[0];
      try {
        while (!s.Stop) {
          Thread.Sleep(40);
          uint packet; Marshal.ThrowExceptionForHR(cap.GetNextPacketSize(out packet));
          float peak = 0;
          while (packet > 0) {
            IntPtr data; uint frames, bflags; long dp, qp;
            Marshal.ThrowExceptionForHR(cap.GetBuffer(out data, out frames, out bflags, out dp, out qp));
            int nbytes = (int)frames * blockAlign;
            if (bytes.Length < nbytes) bytes = new byte[nbytes];
            bool silent = (bflags & 2) != 0;
            if (!silent && data != IntPtr.Zero) Marshal.Copy(data, bytes, 0, nbytes);
            cap.ReleaseBuffer(frames);
            for (int f = 0; f < frames; f++) {
              float v = 0;
              if (!silent) {
                for (int c = 0; c < ch; c++) {
                  int off = f * blockAlign + c * (bits / 8);
                  float x;
                  if (isFloat && bits == 32) x = BitConverter.ToSingle(bytes, off);
                  else if (bits == 16) x = BitConverter.ToInt16(bytes, off) / 32768f;
                  else if (bits == 32) x = BitConverter.ToInt32(bytes, off) / 2147483648f;
                  else if (bits == 24) { int t = (bytes[off] << 8) | (bytes[off + 1] << 16) | (bytes[off + 2] << 24); x = t / 2147483648f; }
                  else x = 0;
                  var cp = s.ChanPeak;
                  if (c < cp.Length && Math.Abs(x) > cp[c]) cp[c] = Math.Abs(x);
                  if (s.Flow == 1) { if (Math.Abs(x) > Math.Abs(v)) v = x; } // mic: keep the loudest channel so a mic on only one input is not halved or cancelled
                  else v += x;
                }
                if (s.Flow != 1) v /= ch;
              }
              if (Math.Abs(v) > peak) peak = Math.Abs(v);
              // resample to 16 kHz by linear interpolation
              if (!havePrev) { prev = v; havePrev = true; pos = 0; continue; }
              while (pos <= 1.0) {
                float y = prev + (float)pos * (v - prev);
                int iv = (int)Math.Max(-32768, Math.Min(32767, y * 32767));
                outBuf.Add((byte)(iv & 0xFF)); outBuf.Add((byte)((iv >> 8) & 0xFF));
                pos += ratio;
              }
              pos -= 1.0;
              prev = v;
            }
            Marshal.ThrowExceptionForHR(cap.GetNextPacketSize(out packet));
          }
          if (peak > s.Feed.PeakLevel) s.Feed.PeakLevel = peak;
          if (outBuf.Count > 0) { s.Feed.WriteChunk(outBuf.ToArray()); outBuf.Clear(); }
          if ((DateTime.UtcNow - check).TotalSeconds > 3) {
            check = DateTime.UtcNow;
            string nowId = CurrentId(en, s);
            if (nowId.Length > 0 && nowId != id) { Log("Voice (" + s.Name + "): audio device changed; switching"); break; }
          }
        }
      } finally {
        try { ac.Stop(); } catch {}
        Marshal.ReleaseComObject(cap); Marshal.ReleaseComObject(ac); Marshal.ReleaseComObject(dev);
        Marshal.FreeCoTaskMem(pf);
      }
    }
  }
}

'@
}

$VoiceOffFile = Join-Path $AppDir 'voice-clips.off'
$script:VoiceRunning = $false
$script:VoiceCooldownUntil = [datetime]::MinValue
$VoiceCooldownSeconds = 10
$script:PendingSaveCheck = $null

function Get-IRSaveHotkey {
    $default = @(0x12, 0x79)   # Alt+F10 (NVIDIA default for Save Instant Replay)
    try {
        $k = Get-ItemProperty -Path 'HKCU:\Software\NVIDIA Corporation\Global\ShadowPlay\NVSPCAPS' -ErrorAction Stop
        $cntRaw = $k.DVRHKeyCount
        if ($null -eq $cntRaw) { return @{ Keys = $default; Source = 'default (no DVRHKeyCount)' } }
        $cnt = if ($cntRaw -is [byte[]]) { [BitConverter]::ToUInt32($cntRaw, 0) } else { [int]$cntRaw }
        if ($cnt -lt 1 -or $cnt -gt 6) { return @{ Keys = $default; Source = "default (bad count $cnt)" } }
        $keys = @()
        for ($i = 0; $i -lt $cnt; $i++) {
            $v = $k."DVRHKey$i"
            if ($null -eq $v) { return @{ Keys = $default; Source = 'default (missing key entry)' } }
            $keys += [int]($(if ($v -is [byte[]]) { [BitConverter]::ToUInt32($v, 0) } else { $v }))
        }
        return @{ Keys = $keys; Source = 'registry (DVRHKey)' }
    } catch { return @{ Keys = $default; Source = 'default (registry read failed)' } }
}

function Get-VoiceMicDeviceSetting {
    try {
        if (Test-Path $VoiceConfigFile) {
            foreach ($line in Get-Content $VoiceConfigFile) { if ($line -match '^\s*MicDevice\s*=\s*(.*?)\s*$') { return $Matches[1] } }
        }
    } catch {}
    return ''
}

function Start-VoiceListener {
    if ($script:VoiceRunning) { return }
    try {
        [void](Get-VoiceConfig)   # creates the config file with defaults if missing
        $r = [IRVoice.Listener]::Start()
        $script:MicDeviceSetting = Get-VoiceMicDeviceSetting
        if ($script:MicDeviceSetting) { [IRVoice.Listener]::SetMicDevice($script:MicDeviceSetting) }
        $script:VoiceRunning = $true
        $hk = Get-IRSaveHotkey
        Write-Log ("Voice listener: $r Save hotkey: " + (Format-Hotkey $hk.Keys) + " ($($hk.Source))")
    } catch { Write-Log ("Voice listener failed to start: " + $_.Exception.Message) }
}

function Stop-VoiceListener {
    if (-not $script:VoiceRunning) { return }
    try { [IRVoice.Listener]::StopAll() } catch {}
    $script:VoiceRunning = $false
    Write-Log "Voice listener stopped ($script:VoiceStopReason)."
}

function Get-NewReplayFiles([datetime]$since) {
    $dirs = @([Environment]::GetFolderPath('MyVideos'), (Join-Path $env:USERPROFILE 'Videos'), 'D:\Videos') | Select-Object -Unique
    $found = @()
    foreach ($d in $dirs) {
        if ($d -and (Test-Path $d)) {
            $found += @(Get-ChildItem -Path $d -Recurse -File -Filter '*.mp4' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $since })
        }
    }
    return $found
}

# Limits live in voice-clips.config next to the exe (created with defaults on first start). Read on every detection, so edits apply without a restart.
$VoiceConfigFile = Join-Path $AppDir 'voice-clips.config'
function Get-VoiceConfig {
    $cfg = @{ MinGapSeconds = 10; MaxSaves = 3; WindowMinutes = 5; LogLevels = 1 }
    try {
        if (-not (Test-Path $VoiceConfigFile)) {
            @(
                '# Voice "clip" limits for Instant Replay Checker.',
                '# MinGapSeconds: minimum seconds between two voice-saved clips (mic and system audio together).',
                '# MaxSaves: how many clips voice can save within WindowMinutes (rolling window, mic and system audio together).',
                '# WindowMinutes: length of that rolling window.',
                '# To turn voice saving off completely, create an empty file named voice-clips.off in this folder; delete it to turn it back on.',
                'MinGapSeconds=10',
                'MaxSaves=3',
                'WindowMinutes=5',
                '# MicDevice: leave empty to use the Windows default microphone, or give part of a recording device name (e.g. Focusrite).',
                '# LogLevels: 1 = write microphone/system input levels to watcher.log about once a minute and whenever sound is detected; 0 = off.',
                'MicDevice=',
                'LogLevels=1'
            ) | Set-Content -Path $VoiceConfigFile -Encoding ASCII
        }
        foreach ($line in Get-Content $VoiceConfigFile -ErrorAction Stop) {
            if ($line -match '^\s*(\w+)\s*=\s*([0-9.]+)\s*$') {
                $name = $Matches[1]; $val = [double]$Matches[2]
                foreach ($k in @($cfg.Keys)) { if ($k -ieq $name -and $val -ge 0) { $cfg[$k] = $val } }
            }
        }
    } catch {}
    return $cfg
}
$script:VoiceSaveTimes = New-Object System.Collections.Generic.List[datetime]
$script:VoicePauseNotified = $false

function Invoke-VoiceClip([string]$source, [string]$confidence) {
    if (Test-ProgramOff) { Write-Log "Voice: heard 'clip' but the program is turned OFF; ignored"; return }
    $srcName = if ($source -eq 'mic') { 'microphone' } else { 'system audio' }
    Write-Log "Voice (${srcName}): heard 'clip' (confidence $confidence)"
    $now = Get-Date
    if ($now -lt $script:VoiceCooldownUntil) {
        Write-Log "Voice (${srcName}): within the $VoiceCooldownSeconds s cooldown after the last 'clip'; ignored"
        return
    }
    $script:VoiceCooldownUntil = $now.AddSeconds($VoiceCooldownSeconds)
    $cfg = Get-VoiceConfig
    # Drop saves older than the rolling window.
    for ($i = $script:VoiceSaveTimes.Count - 1; $i -ge 0; $i--) {
        if (($now - $script:VoiceSaveTimes[$i]).TotalMinutes -ge $cfg.WindowMinutes) { $script:VoiceSaveTimes.RemoveAt($i) }
    }
    if ($script:VoiceSaveTimes.Count -gt 0) {
        $sinceLast = ($now - $script:VoiceSaveTimes[$script:VoiceSaveTimes.Count - 1]).TotalSeconds
        if ($sinceLast -lt $cfg.MinGapSeconds) {
            Write-Log ("Voice (${srcName}): only {0:N1} s since the last voice clip (minimum gap {1} s); ignored" -f $sinceLast, $cfg.MinGapSeconds)
            return
        }
    }
    if ($script:VoiceSaveTimes.Count -ge $cfg.MaxSaves) {
        $oldest = ($script:VoiceSaveTimes | Sort-Object | Select-Object -First 1)
        $wait = [Math]::Ceiling($cfg.WindowMinutes - ($now - $oldest).TotalMinutes)
        Write-Log "Voice (${srcName}): limit reached ($($script:VoiceSaveTimes.Count) voice clips in the last $($cfg.WindowMinutes) min, max $($cfg.MaxSaves)); ignored, voice clips paused for about $wait more min"
        if (-not $script:VoicePauseNotified) {
            $script:VoicePauseNotified = $true
            [void](Show-Popup 'ON' '' 'clip' "Voice clips paused for about $wait min (limit $($cfg.MaxSaves) per $($cfg.WindowMinutes) min)")
        }
        return
    }
    $script:VoicePauseNotified = $false
    $state = Get-IRState
    if ($state -ne 'ON') {
        Write-Log "Voice (${srcName}): Instant Replay is $state, so no replay was saved"
        [void](Show-Popup $(if ($state -eq 'OFF') { 'OFF' } else { 'UNKNOWN' }) '' 'clip' '')
        return
    }
    $hk = Get-IRSaveHotkey
    $hkText = Format-Hotkey $hk.Keys
    # Never send the Instant Replay toggle hotkey as a save key.
    $toggle = (Get-IRToggleHotkey).Keys
    if ((($hk.Keys | ForEach-Object { "$_" }) -join ',') -eq (($toggle | ForEach-Object { "$_" }) -join ',')) {
        Write-Log "Voice (${srcName}): configured save hotkey $hkText equals the Instant Replay toggle; not sending it"
        return
    }
    $before = @(Get-NewReplayFiles $now.AddSeconds(-5) | ForEach-Object { $_.FullName })
    $sentAt = Get-Date
    $sent = [IRKeys.Sender]::SendCombo([uint16[]]$hk.Keys)
    $script:VoiceSaveTimes.Add($sentAt)
    Write-Log "Voice (${srcName}): Instant Replay ON -> sent save hotkey $hkText ($($hk.Source)), SendInput=$sent. Voice clips in window: $($script:VoiceSaveTimes.Count)/$($cfg.MaxSaves)"
    [void](Show-Popup 'ON' '' 'clip' 'Clip saved')
    $script:PendingSaveCheck = @{ Since = $sentAt.AddSeconds(-2); Deadline = $sentAt.AddSeconds(25); Known = $before; Source = $srcName }
}

# Logs input levels so a mic test shows up in watcher.log: about once a minute, plus whenever the mic gets loud (speech).
$script:NextLevelLog = (Get-Date).AddSeconds(20)
$script:LastLoudLog = [datetime]::MinValue
$script:LevelAcc = @{}
$script:MicLoudPending = $false
function Get-DbValue([string]$txt) { if ($txt -eq '-inf') { return -999.0 } return [double]$txt }
function Format-Db([double]$v) { if ($v -le -998) { return '-inf' } return ('{0:0.0}' -f $v) }
function Update-VoiceLevels {
    if (-not $script:VoiceRunning) { return }
    try {
        # LevelReport returns peaks since the previous call (every 0.5 s); keep the max per channel until the next log line.
        foreach ($l in [IRVoice.Listener]::LevelReport()) {
            if ($l -match '^Voice \((\w+)\) level: (.*?) \| (.*) \| to recognizer (-?[0-9.inf-]+) dBFS(.*)$') {
                $src = $Matches[1]; $dev = $Matches[2]; $chs = $Matches[3]; $rec = Get-DbValue $Matches[4]; $err = $Matches[5]
                if (-not $script:LevelAcc.ContainsKey($src)) { $script:LevelAcc[$src] = @{ Dev = $dev; Ch = @{}; Rec = -999.0; Err = '' } }
                $a = $script:LevelAcc[$src]; $a.Dev = $dev; $a.Err = $err
                if ($rec -gt $a.Rec) { $a.Rec = $rec }
                foreach ($mm in [regex]::Matches($chs, 'ch(\d+) (-?[0-9.inf-]+) dBFS')) {
                    $k = 'ch' + $mm.Groups[1].Value; $v = Get-DbValue $mm.Groups[2].Value
                    if (-not $a.Ch.ContainsKey($k) -or $v -gt $a.Ch[$k]) { $a.Ch[$k] = $v }
                }
                if ($src -eq 'mic' -and $rec -gt -35 -and ((Get-Date) - $script:LastLoudLog).TotalSeconds -ge 10) {
                    $script:MicLoudPending = $true
                }
            }
        }
        $cfg = Get-VoiceConfig
        $want = ((Get-Date) -ge $script:NextLevelLog)
        if ($cfg.LogLevels -ne 0 -and ($want -or $script:MicLoudPending)) {
            $tag = if ($script:MicLoudPending) { '  (sound detected on mic)' } else { '' }
            foreach ($src in @('mic', 'system')) {
                if (-not $script:LevelAcc.ContainsKey($src)) { continue }
                $a = $script:LevelAcc[$src]
                $chs = (@($a.Ch.Keys | Sort-Object) | ForEach-Object { "$_ $(Format-Db $a.Ch[$_]) dBFS" }) -join ', '
                Write-Log ("Voice ($src) level over the last interval: $($a.Dev) | " + $(if ($chs) { $chs } else { 'no audio' }) + " | to recognizer $(Format-Db $a.Rec) dBFS$($a.Err)" + $(if ($src -eq 'mic') { $tag } else { '' }))
            }
            if ($script:MicLoudPending) { $script:LastLoudLog = Get-Date; $script:MicLoudPending = $false }
            if ($want) { $script:NextLevelLog = (Get-Date).AddSeconds(60) }
            $script:LevelAcc = @{}
        } elseif ($want) {
            $script:NextLevelLog = (Get-Date).AddSeconds(60); $script:LevelAcc = @{}
        }
        if ($want) {
            $spec = Get-VoiceMicDeviceSetting
            if ($spec -ne $script:MicDeviceSetting) { $script:MicDeviceSetting = $spec; [IRVoice.Listener]::SetMicDevice($spec); Write-Log "Voice (mic): MicDevice setting changed to '$spec'" }
        }
    } catch { }
}

function Update-Voice {
    if ($script:VoiceRunning) {
        foreach ($m in [IRVoice.Listener]::DrainLog()) {
            if ($m -notmatch 'rejected speech|not the word clip') { Write-Log $m } elseif ($env:IR_VOICE_DEBUG) { Write-Log $m }
        }
        foreach ($e in [IRVoice.Listener]::Poll()) {
            $parts = $e.Split('|')
            try { Invoke-VoiceClip $parts[0] $parts[1] } catch { Write-Log ("Voice clip handling error: " + $_.Exception.Message) }
        }
    }
    if ($script:PendingSaveCheck) {
        $new = @(Get-NewReplayFiles $script:PendingSaveCheck.Since | Where-Object { $script:PendingSaveCheck.Known -notcontains $_.FullName })
        if ($new.Count -gt 0) {
            Write-Log ("Voice ($($script:PendingSaveCheck.Source)): replay file written: " + (($new | ForEach-Object { $_.FullName }) -join '; '))
            $script:PendingSaveCheck = $null
        } elseif ((Get-Date) -gt $script:PendingSaveCheck.Deadline) {
            Write-Log "Voice ($($script:PendingSaveCheck.Source)): no new replay file found in Videos within 25 s (Instant Replay may not have been buffering, e.g. no capturable game)"
            $script:PendingSaveCheck = $null
        }
    }
}

# ---------- Modes ----------

$roots = @(Get-GameRoots)

if ($DetectOnly) {
    "NVIDIA game PID: " + (Get-NvidiaGamePid)
    "Game roots:"; $roots | ForEach-Object { "  $_" }
    "Detected games:"
    $g = Get-RunningGames $roots
    foreach ($k in $g.Keys) { "  $k = $($g[$k])" }
    "Instant Replay state: " + (Get-IRState)
    return
}

if ($TestNotify) {
    Register-ToastIdentity
    $g = Get-RunningGames $roots
    $name = if ($g.Count -gt 0) { @($g.Values)[0] } else { 'Test game' }
    $st = Notify-Game $name
    "Test notification sent for '$name', Instant Replay state: $st"
    return
}

# Single instance
$mutex = New-Object System.Threading.Mutex($false, 'Local\InstantReplayGameWatcher')
if (-not $mutex.WaitOne(0)) { exit }

Register-ToastIdentity
Write-Log "Watcher started (PID $PID). Game roots: $($roots -join '; ')"

# Games already running when the watcher starts count as current sessions (no notification for them).
$active = @{}     # session key (game name, lowercase) -> last seen time
$initial = Get-RunningGames $roots
# Games already running when the watcher starts are notified too (handled on the first loop pass).
$startupPending = @{}
foreach ($k in $initial.Keys) { $startupPending[$initial[$k].ToLower()] = $true }
if ($initial.Count) { Write-Log ("Already running at start (will notify): " + ((@($initial.Values) | Select-Object -Unique) -join ', ')) }
$lastIRState = $null

$script:ProgramIsOff = [bool](Test-ProgramOff)
if ($script:ProgramIsOff) {
    Write-Log 'Program is OFF (program.off present): overlays, auto-enable and voice listening stay paused until it is turned ON.'
} elseif (Test-Path $VoiceOffFile) { Write-Log 'Voice saving is off (voice-clips.off present).' } else { Start-VoiceListener }
$nextGamePoll = Get-Date

$missingSince = @{}
$rootsRefreshed = Get-Date

while ($true) {
    # Wake twice a second so voice detections are handled promptly; game detection still runs every $PollSeconds s.
    Start-Sleep -Milliseconds 500
    try {
        $programOff = [bool](Test-ProgramOff)
        if ($programOff -ne $script:ProgramIsOff) {
            $script:ProgramIsOff = $programOff
            if ($programOff) {
                Write-Log 'Program turned OFF: overlays, auto-enable of Instant Replay, and voice listening are paused.'
                Close-Overlays
            } else {
                Write-Log 'Program turned ON: overlays, auto-enable of Instant Replay, and voice listening resume.'
            }
        }
        $voiceOff = (Test-Path $VoiceOffFile) -or $programOff
        if ($voiceOff -and $script:VoiceRunning) {
            $script:VoiceStopReason = if ($programOff) { 'program is OFF' } else { 'voice-clips.off present' }
            Stop-VoiceListener
        }
        elseif (-not $voiceOff -and -not $script:VoiceRunning) { Start-VoiceListener }
        Update-Voice
        Update-VoiceLevels
        if ((Get-Date) -lt $nextGamePoll) { continue }
        if ($programOff) { continue }   # program OFF: no game-launch overlays, no change announcements, no auto-enable
        $nextGamePoll = (Get-Date).AddSeconds($PollSeconds)
        if (((Get-Date) - $rootsRefreshed).TotalMinutes -gt 30) { $roots = @(Get-GameRoots); $rootsRefreshed = Get-Date }
        $now = Get-Date
        $games = Get-RunningGames $roots
        $seen = @{}
        foreach ($k in $games.Keys) { $seen[$games[$k].ToLower()] = $games[$k] }

        foreach ($key in @($seen.Keys)) {
            if (-not $active.ContainsKey($key)) {
                # New game session: confirm it is still there on the next poll to skip brief launcher flashes
                if ($missingSince.ContainsKey("pending:$key")) {
                    $why = if ($startupPending.ContainsKey($key)) { 'running' } else { 'started' }
                    $startupPending.Remove($key)
                    $st = Notify-Game $seen[$key] $why
                    $lastIRState = $st
                    Write-Log "Game launched: $($seen[$key]) -> Instant Replay $st"
                    $active[$key] = $now
                    $missingSince.Remove("pending:$key")
                } else {
                    $missingSince["pending:$key"] = $now
                }
            } else {
                $active[$key] = $now
            }
        }
        foreach ($pk in @($missingSince.Keys)) {
            if ($pk -like 'pending:*') {
                $key = $pk.Substring(8)
                if (-not $seen.ContainsKey($key)) { $missingSince.Remove($pk) }
            }
        }
        # A session ends when its game hasn't been seen for 20 seconds (allows brief restarts)
        foreach ($key in @($active.Keys)) {
            if (-not $seen.ContainsKey($key) -and (($now - $active[$key]).TotalSeconds -gt 20)) {
                $active.Remove($key)
                Write-Log "Game session ended: $key"
            }
        }
            # While a game is running, watch Instant Replay and announce changes (especially ON -> OFF).
        if ($active.Count -gt 0) {
            $cur = Get-IRState
            if ($null -eq $lastIRState) { $lastIRState = $cur }
            elseif ($cur -ne $lastIRState -and $cur -ne 'UNKNOWN') {
                $gameLabel = (@($active.Keys)) -join ', '
                $names = @($games.Values) | Select-Object -Unique
                if ($names) { $gameLabel = $names -join ', ' }
                Write-Log "Instant Replay changed $lastIRState -> $cur while playing: $gameLabel"
                $note = ''
                if ($cur -eq 'OFF') {
                    $res = Enable-InstantReplayIfOff "turned off during play: $gameLabel"
                    $cur = $res.State
                    $note = $res.Note
                }
                [void](Show-Popup $cur $gameLabel 'changed' $note)
                $lastIRState = $cur
            }
        } else {
            $lastIRState = $null
        }
} catch {
        Write-Log ("Loop error: " + $_.Exception.Message)
    }
}
