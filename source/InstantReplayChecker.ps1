
# NVIDIA Instant Replay Checker
# Read-only: reads NVIDIA's registry settings and capture log. Never changes any NVIDIA setting.
param([switch]$StatusOnly, [string]$ScreenshotPath)

$ErrorActionPreference = 'Stop'
$KeyPath  = 'HKCU:\Software\NVIDIA Corporation\Global\ShadowPlay\NVSPCAPS'
$IrValue  = '{1B1D3DAA-601D-49E5-8508-81736CA28C6D}'   # Instant Replay on/off flag used by NVIDIA
$LogPath  = Join-Path $env:ProgramData 'NVIDIA Corporation\ShadowPlay\CaptureCore.log'

function Read-DwordBytes($v) {
    if ($null -eq $v) { return $null }
        if ($v -is [byte[]]) {
        if ($v.Length -ge 4) { return [BitConverter]::ToUInt32($v, 0) }
        $n = 0; for ($i = 0; $i -lt $v.Length; $i++) { $n += [uint32]$v[$i] * [uint32][math]::Pow(256, $i) }; return $n
    }
    try { return [int]$v } catch { return $null }
}

function Read-SharedText($path) {
    $fs = [System.IO.File]::Open($path, 'Open', 'Read', 'ReadWrite,Delete')
    try { $sr = New-Object System.IO.StreamReader($fs); return $sr.ReadToEnd() } finally { $fs.Close() }
}

function Get-InstantReplayStatus {
    $notes = New-Object System.Collections.Generic.List[string]
    $state = 'UNKNOWN'
    $headline = 'Could not tell'

    # 1) Overlay / ShadowPlay master switch
    $spEnabled = $null
    try {
        $p = Get-ItemProperty -Path $KeyPath -ErrorAction Stop
        $spEnabled = Read-DwordBytes $p.IsShadowPlayEnabled
        $ir = Read-DwordBytes $p.$IrValue
        $buf = Read-DwordBytes $p.DVRBufferLen
    } catch {
        $ir = $null; $buf = $null
        $notes.Add("NVIDIA ShadowPlay settings key not found ($KeyPath). Is the NVIDIA app / overlay installed?")
    }

    if ($null -ne $ir) {
        if ($ir -ne 0) { $state = 'ON' } else { $state = 'OFF' }
        $notes.Add(("Registry: Instant Replay flag {0} = {1}  ->  {2}" -f $IrValue, $ir, $state))
    }
    if ($null -ne $spEnabled) {
        $notes.Add(("Registry: NVIDIA overlay/capture master switch (IsShadowPlayEnabled) = {0}" -f $spEnabled))
        if ($spEnabled -eq 0 -and $state -eq 'ON') {
            $state = 'OFF'
            $notes.Add("Master switch is off, so Instant Replay cannot be recording.")
        }
    }
    if ($buf) { $notes.Add(("Registry: replay length setting = {0} seconds" -f $buf)) }

    # 2) Live evidence from NVIDIA's capture log
    $overlayRunning = [bool](Get-Process -Name 'NVIDIA Overlay' -ErrorAction SilentlyContinue)
    $notes.Add(("NVIDIA Overlay process running: {0}" -f $(if ($overlayRunning) { 'yes' } else { 'no' })))
    if (-not $overlayRunning -and $state -eq 'ON') {
        $notes.Add("Note: the overlay isn't running, so the buffer may not be recording even though the setting is ON.")
    }

    try {
        if (Test-Path $LogPath) {
            $lines = (Read-SharedText $LogPath) -split "\r?\n"
            $lastEvt = $null; $lastEvtKind = $null; $lastIR = $null
            $lastBuf = $null
            foreach ($l in $lines) {
                if ($l -match 'StartDVRCapture: IN') { $lastEvt = $l; $lastEvtKind = 'start' }
                elseif ($l -match 'StopDVRCapture') { $lastEvt = $l; $lastEvtKind = 'stop' }
                if ($l -match 'EvaluateAutoDVRStart:.*IR\((\d)\)') { $lastIR = $Matches[1] }
                if ($l -match '^\[(\d\d):(\d\d):(\d\d):(\d\d):(\d+)\]' -and $l -match 'CircularSampleBuffer') { $lastBuf = $l }
            }
            function Stamp($l) {
                if ($l -match '^\[(\d\d):(\d\d):(\d\d):(\d\d):') {
                    $d=[int]$Matches[1]; $h=[int]$Matches[2]; $m=[int]$Matches[3]; $s=[int]$Matches[4]
                    $now = Get-Date
                    $t = Get-Date -Year $now.Year -Month $now.Month -Day $d -Hour $h -Minute $m -Second $s
                    if ($t -gt $now.AddDays(1)) { $t = $t.AddMonths(-1) }
                    return $t
                }
                return $null
            }
            if ($lastEvt) {
                $t = Stamp $lastEvt
                $when = if ($t) { $t.ToString('MMM d, h:mm:ss tt') } else { 'unknown time' }
                if ($lastEvtKind -eq 'start') {
                    $extra = if ($lastIR) { " (log shows IR($lastIR))" } else { '' }
                    $notes.Add("Capture log: Instant Replay buffer last STARTED at $when$extra, and no stop after it.")
                } else {
                    $notes.Add("Capture log: Instant Replay buffer last STOPPED at $when.")
                }
            }
            if ($lastBuf) {
                $t = Stamp $lastBuf
                $age = if ($t) { [int]((Get-Date) - $t).TotalSeconds } else { $null }
                $lw = (Get-Item $LogPath).LastWriteTime
                $notes.Add(("Capture log: rolling replay buffer last written at {0} (log file updated {1})." -f $(if ($t) { $t.ToString('h:mm:ss tt') } else { '?' }), $lw.ToString('h:mm:ss tt')))
                if ($null -ne $age -and $age -le 120 -and $lastEvtKind -eq 'start') {
                    $notes.Add("=> The replay buffer is actively recording right now.")
                    $script:BufferActive = $true
                } else { $script:BufferActive = $false }
                if ($lastEvtKind -eq 'start' -and $state -eq 'OFF') { $notes.Add("Warning: log suggests the buffer is running but the registry says OFF.") }
                if ($lastEvtKind -eq 'stop' -and $state -eq 'ON') { $notes.Add("Note: setting is ON, but the buffer last stopped (can happen with no capturable app/game, protected content, etc.).") }
            }
        } else {
            $notes.Add("Capture log not found: $LogPath")
        }
    } catch {
        $notes.Add("Could not read capture log: " + $_.Exception.Message)
    }

    switch ($state) {
        'ON'  { $headline = 'Instant Replay is ON' }
        'OFF' { $headline = 'Instant Replay is OFF' }
        default { $headline = 'Could not tell' }
    }
    [pscustomobject]@{ State = $state; Headline = $headline; Notes = $notes; Checked = Get-Date }
}

if ($StatusOnly) {
    $r = Get-InstantReplayStatus
    "STATE: " + $r.State
    "HEADLINE: " + $r.Headline
    $r.Notes | ForEach-Object { "  " + $_ }
    "CHECKED: " + $r.Checked
    return
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = 'NVIDIA Instant Replay Checker'
$form.ClientSize = New-Object System.Drawing.Size(520, 372)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(24, 24, 24)

$title = New-Object System.Windows.Forms.Label
$title.Text = 'NVIDIA Instant Replay'
$title.ForeColor = [System.Drawing.Color]::Gainsboro
$title.Font = New-Object System.Drawing.Font('Segoe UI', 14)
$title.SetBounds(20, 15, 480, 30)
$form.Controls.Add($title)

$status = New-Object System.Windows.Forms.Label
$status.Font = New-Object System.Drawing.Font('Segoe UI', 40, [System.Drawing.FontStyle]::Bold)
$status.TextAlign = 'MiddleCenter'
$status.SetBounds(20, 50, 480, 100)
$form.Controls.Add($status)

$checked = New-Object System.Windows.Forms.Label
$checked.ForeColor = [System.Drawing.Color]::Silver
$checked.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$checked.TextAlign = 'MiddleCenter'
$checked.SetBounds(20, 152, 480, 22)
$form.Controls.Add($checked)

$refresh = New-Object System.Windows.Forms.Button
$refresh.Text = 'Refresh'
$refresh.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$refresh.SetBounds(200, 192, 120, 38)
$refresh.BackColor = [System.Drawing.Color]::FromArgb(118, 185, 0)
$refresh.ForeColor = [System.Drawing.Color]::Black
$refresh.FlatStyle = 'Flat'
$form.Controls.Add($refresh)

$update = {
    try {
        $r = Get-InstantReplayStatus
        switch ($r.State) {
            'ON'  { $status.Text = 'ON';  $status.ForeColor = [System.Drawing.Color]::FromArgb(118, 220, 0) }
            'OFF' { $status.Text = 'OFF'; $status.ForeColor = [System.Drawing.Color]::FromArgb(235, 70, 70) }
            default { $status.Text = 'UNKNOWN'; $status.ForeColor = [System.Drawing.Color]::Gold }
        }
        $checked.Text = $r.Headline + '   -   checked ' + $r.Checked.ToString('MMM d, yyyy h:mm:ss tt')
    } catch {
        $status.Text = 'ERROR'; $status.ForeColor = [System.Drawing.Color]::Gold
        $checked.Text = 'Error checking status: ' + $_.Exception.Message
    }
}
$refresh.Add_Click($update)

# ---------- Program on/off switch ----------
# The program is OFF while the file program.off exists in the app folder. No file = ON (default).
# The file stays on disk, so the setting survives restarts and logins. The background watcher reads it every 0.5 s.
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
$ProgramOffFile = Join-Path $AppDir 'program.off'
$WatcherLog = Join-Path $AppDir 'watcher.log'
function Write-SwitchLog([string]$msg) {
    try { Add-Content -Path $WatcherLog -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) } catch {}
}
function Test-ProgramOff { Test-Path -LiteralPath $ProgramOffFile }

$sep = New-Object System.Windows.Forms.Label
$sep.SetBounds(20, 238, 480, 1)
$sep.BorderStyle = 'Fixed3D'
$form.Controls.Add($sep)

$progLabel = New-Object System.Windows.Forms.Label
$progLabel.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
$progLabel.TextAlign = 'MiddleCenter'
$progLabel.SetBounds(20, 248, 480, 30)
$form.Controls.Add($progLabel)

$progNote = New-Object System.Windows.Forms.Label
$progNote.ForeColor = [System.Drawing.Color]::Silver
$progNote.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$progNote.TextAlign = 'MiddleCenter'
$progNote.SetBounds(20, 280, 480, 34)
$form.Controls.Add($progNote)

$switchBtn = New-Object System.Windows.Forms.Button
$switchBtn.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$switchBtn.SetBounds(140, 320, 240, 40)
$switchBtn.FlatStyle = 'Flat'
$form.Controls.Add($switchBtn)

$updateSwitch = {
    if (Test-ProgramOff) {
        $progLabel.Text = 'This program: OFF'
        $progLabel.ForeColor = [System.Drawing.Color]::FromArgb(235, 70, 70)
        $progNote.Text = 'Overlays, auto-turning on Instant Replay, and voice "clip" saves are paused.'
        $switchBtn.Text = 'Turn program ON'
        $switchBtn.BackColor = [System.Drawing.Color]::FromArgb(118, 185, 0)
        $switchBtn.ForeColor = [System.Drawing.Color]::Black
    } else {
        $progLabel.Text = 'This program: ON'
        $progLabel.ForeColor = [System.Drawing.Color]::FromArgb(118, 220, 0)
        $progNote.Text = 'Overlays, auto-turning on Instant Replay, and voice "clip" saves are active.'
        $switchBtn.Text = 'Turn program OFF'
        $switchBtn.BackColor = [System.Drawing.Color]::FromArgb(90, 90, 90)
        $switchBtn.ForeColor = [System.Drawing.Color]::White
    }
}
$switchBtn.Add_Click({
    try {
        if (Test-ProgramOff) {
            Remove-Item -LiteralPath $ProgramOffFile -Force
            Write-SwitchLog 'Program switch: turned ON from the checker window.'
        } else {
            Set-Content -LiteralPath $ProgramOffFile -Value ("Program turned OFF " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding ASCII
            Write-SwitchLog 'Program switch: turned OFF from the checker window.'
        }
    } catch { $progNote.Text = 'Could not change the switch: ' + $_.Exception.Message }
    & $updateSwitch
})

# Auto-refresh every 2 seconds so the window never keeps showing an old ON/OFF state.
$autoTimer = New-Object System.Windows.Forms.Timer
$autoTimer.Interval = 2000
$autoTimer.Add_Tick({ & $update; & $updateSwitch })
$form.Add_FormClosed({ $autoTimer.Stop() })
$form.Add_Shown({ & $update; & $updateSwitch; $form.Activate(); $autoTimer.Start() })

if ($ScreenshotPath) {
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 2500
    $timer.Add_Tick({
        $timer.Stop()
        $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $bmp.Save($ScreenshotPath, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        $form.Close()
    })
    $timer.Start()
}

[void]$form.ShowDialog()
