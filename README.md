# NVIDIA Instant Replay Checker

A Windows watchdog for NVIDIA Instant Replay. It shows whether Instant Replay is on, starts with Windows, and keeps replay available while you play.

The checker window reports the current Instant Replay state. A background watcher starts at login, shows a transparent overlay on the monitor where a game is running, turns Instant Replay back on if it is off during a game, and saves a replay when it hears the word **clip**.

## Features

- **Checker window.** `InstantReplayChecker.exe` opens a small window that shows Instant Replay as ON, OFF, or UNKNOWN. The window refreshes every 2 seconds and has a Refresh button.
- **Startup launch.** The watcher is meant to run in the background after you sign in, so game detection and voice saving stay active without opening the window.
- **Game-launch overlay.** When a game starts, a click-through overlay appears on the monitor that holds the game window. It shows whether Instant Replay is on. If the game window cannot be found, the overlay uses the foreground window's monitor, then the primary monitor.
- **Auto-enable Instant Replay.** If Instant Replay is off when a game starts, or if it turns off while a game is running, the watcher sends NVIDIA's Instant Replay toggle hotkey (from the NVIDIA settings, default Alt+Shift+F10). It only sends that hotkey when the state is confidently OFF, because the hotkey toggles. It retries a couple of times and waits 60 seconds between attempts.
- **Voice clip saving.** The watcher listens offline to the microphone and to system/output audio. Saying **clip** sends NVIDIA's save-replay hotkey (default Alt+F10). Mic and system audio share the same limits.
- **Voice limit: 1 replay per 5 minutes.** The included `voice-clips.config` sets `MaxSaves=1` and `WindowMinutes=5`. After one voice-saved clip, further **clip** commands are ignored until that 5-minute window rolls forward. A short overlay says voice clips are paused.
- **Program on/off switch.** The checker window has a switch for this program. OFF pauses overlays, auto-enable, and voice saving. The setting is stored as `program.off` in the app folder and survives restarts. Instant Replay itself is left as it is.

The checker window only reads NVIDIA's registry settings and capture log. The watcher changes Instant Replay only by sending NVIDIA's own hotkeys.

## Requirements

- Windows with .NET Framework 4.x and Windows PowerShell 5.1
- An NVIDIA GPU with the NVIDIA app / GeForce overlay, and Instant Replay available
- A microphone, if you want voice clips from the mic. System-audio listening uses the default playback device.

## Install and run

1. Copy this folder to a permanent location, for example `Documents\NVIDIA-Instant-Replay-Checker`. Keep `InstantReplayChecker.exe` and `voice-clips.config` together.
2. Double-click `InstantReplayChecker.exe` to open the checker window. `InstantReplayChecker.cmd` does the same thing.
3. Start the background watcher:

   ```bat
   InstantReplayChecker.exe --watch
   ```

4. To start the watcher every time you sign in, put a shortcut to that command in the Startup folder:
   - Press Win+R, type `shell:startup`, and press Enter.
   - Create a shortcut whose target is the full path to `InstantReplayChecker.exe` and whose arguments are `--watch`.
   - Set **Start in** to the app folder.

Only one watcher runs at a time. Starting it again exits immediately.

`StartWatcher.vbs` is an older helper. It launches `InstantReplayWatcher.ps1` with `powershell.exe` from the same folder as the `.vbs` file. This repository keeps the scripts in `source/`, and the current app embeds those scripts in the exe, so use `InstantReplayChecker.exe --watch` instead of the `.vbs` file.

### Other exe commands

| Command | What it does |
| --- | --- |
| `InstantReplayChecker.exe` | Opens the checker window |
| `InstantReplayChecker.exe --watch` | Runs the background watcher |
| `InstantReplayChecker.exe --status` | Prints Instant Replay status in the console that launched it |
| `InstantReplayChecker.exe --watch -DetectOnly` | Prints detected games and Instant Replay state, then exits |
| `InstantReplayChecker.exe --watch -TestNotify` | Shows one game overlay for the current game, or a sample game |
| `InstantReplayChecker.exe --notify -State ON -Game "Game Name"` | Shows the overlay directly |

## Program switch

In the checker window:

- **Turn program OFF** creates `program.off` in the app folder. Overlays, auto-enable, and voice listening pause within about half a second.
- **Turn program ON** deletes `program.off` and those features resume.

The watcher keeps running while the program is OFF so it can notice when you turn it back ON.

## Voice clip config

Edit `voice-clips.config` in the app folder. The watcher re-reads it when it hears **clip**, so you do not need to restart.

| Setting | Included value | Meaning |
| --- | --- | --- |
| `MinGapSeconds` | `10` | Minimum seconds between two voice-saved clips. Mic and system audio share this gap. |
| `MaxSaves` | `1` | How many clips voice can save inside `WindowMinutes`. |
| `WindowMinutes` | `5` | Length of that rolling window. |
| `MicDevice` | empty / omitted | Empty uses the Windows default microphone. Set part of a recording-device name to pick another mic. |
| `LogLevels` | `1` if omitted | `1` writes mic and system input levels to `watcher.log`. `0` turns that logging off. |

The included file is set to **1 replay per 5 minutes**. If `voice-clips.config` is missing, the watcher creates one with `MaxSaves=3`.

To turn voice saving off and leave the rest of the program running, create an empty file named `voice-clips.off` in the app folder. Delete that file to turn voice saving back on.

## Build

On Windows, from the repository root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\build.ps1
```

`build.ps1` finds the .NET Framework `csc.exe` and `System.Management.Automation.dll`, then rebuilds `InstantReplayChecker.exe` as a WinExe. It embeds:

- `source\InstantReplayChecker.ps1`
- `source\InstantReplayWatcher.ps1`
- `source\InstantReplayNotify.ps1`

and applies `nvidia.ico`. The host loads those embedded scripts first. If an embedded script is missing, it falls back to a copy of the same file name next to the exe.

Equivalent manual compile:

```bat
%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:winexe /platform:anycpu /optimize- /out:InstantReplayChecker.exe /win32icon:nvidia.ico /reference:"C:\Program Files (x86)\Reference Assemblies\Microsoft\WindowsPowerShell\3.0\System.Management.Automation.dll" /resource:source\InstantReplayChecker.ps1,InstantReplayChecker.ps1 /resource:source\InstantReplayWatcher.ps1,InstantReplayWatcher.ps1 /resource:source\InstantReplayNotify.ps1,InstantReplayNotify.ps1 source\InstantReplayChecker.cs
```

If that reference-assembly path is missing, use the GAC copy:

`C:\Windows\Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation\v4.0_3.0.0.0__31bf3856ad364e35\System.Management.Automation.dll`

## Logs

Logs are written in the same folder as `InstantReplayChecker.exe`:

| File | Contents |
| --- | --- |
| `watcher.log` | Watcher start/stop, game detection, overlays, auto-enable attempts, voice detections, and optional input levels. Rotates to `watcher.log.old` after 1 MB. |
| `exe-errors.log` | Errors from the exe host, such as a missing script or a PowerShell failure. |

NVIDIA's own capture log is read from `%ProgramData%\NVIDIA Corporation\ShadowPlay\CaptureCore.log`. The watcher also reads `%LOCALAPPDATA%\NVIDIA Corporation\NVIDIA Overlay\CxNative_NVIDIA Overlay.log` to see which game NVIDIA currently detects.

## Layout

```
InstantReplayChecker.exe      Built single-file app
InstantReplayChecker.cmd      Starts the checker window
StartWatcher.vbs              Older watcher launcher; prefer the exe --watch command
nvidia.ico                    App icon
voice-clips.config            Voice clip limits
build.ps1                     Rebuilds the exe on Windows
source\InstantReplayChecker.cs
source\InstantReplayChecker.ps1
source\InstantReplayWatcher.ps1
source\InstantReplayNotify.ps1
```
