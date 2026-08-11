# Windows companion

The Windows-side half of wsl-desktop: a keyboard router that gets Super
(and a couple of other reserved shortcuts) working through WSLg's RDP
session, and a window-mode helper that drives the WSLg host window into
fullscreen/windowed/minimized.

This document covers mechanics only — where files go, what gets touched,
how to remove it, and how to test it by hand. Whether any of this should
ship *enabled by default* in a future package/installer is a separate,
still-open question tracked in
`docs/discussions/convenience-vs-freedom.md`. As shipped here, **nothing
in this directory is resident or autostarted by anything you have not
explicitly told it to be.**

## What's here, and which side of WSL it runs on

| File | Runs on | Why |
|---|---|---|
| `super-router.ps1` | Windows, native filesystem | Needs a `WH_KEYBOARD_LL` hook + a Windows message loop — one long-lived, resident `powershell.exe` process. Autostarting it reliably at login can't depend on the WSL VM/9p mount already being up, which a `\\wsl$\...` path would. |
| `autostart-super-router.vbs` | Windows, native filesystem, same folder as `super-router.ps1` | Opt-in launcher wrapper for the above — see [Autostart](#autostart-opt-in) below. |
| `winmode.ps1` | **Linux side**, under `WSLDESK_HOME` (default `~/.local/share/wsl-desktop`) | Invoked *from* the Linux launcher (`integration/launcher/hyprland`, step 8) and, from Task 16 onward, from Hyprland keybinds — both convert the WSL path to a Windows UNC path (`wslpath -w`) and call `powershell.exe -File` on it, the same way Task 13's `get-display-mode.ps1` and `restore-window.ps1` already do. It is a launcher-invoked script, not a resident one, so it belongs next to those two, not in the native-Windows folder. |
| `wsl-keymap.xkb` | Linux side, consumed by Hyprland's `input:kb_file` | Maps the FK24 keycode `super-router.ps1` sends back to a working `Super_L`/Mod4. Wiring this into an actual `hyprland.conf` is Task 16's job (config pack); it just needs to exist in this repo for that task to consume. |

`get-display-mode.ps1` and `restore-window.ps1` are **not** in this
directory — they shipped with Task 13 in `integration/launcher/` and
already live at `WSLDESK_HOME` by that task's own install step.

## Delivered key combos (pinned contract)

`super-router.ps1` never delivers a bare F13/F14 into the session — Alt
stays physically held throughout the whole translation (only Tab/F4
itself is ever swallowed), so what a bind inside the session actually
sees is the chord **Alt+F13** (from Alt+Tab) and **Alt+F14** (from
Alt+F4). Task 16's Hyprland config binds against exactly this:
`ALT,F13 -> cyclenext`, `ALT,F14 -> killactive`. If either side of that
contract ever changes — what this script sends, or what Task 16 binds —
the other side needs to change with it, or the feature silently breaks.

## Install

1. **`winmode.ps1`** (Linux side): copy it into the same directory as
   Task 13's other two `.ps1` files:
   ```sh
   mkdir -p ~/.local/share/wsl-desktop
   cp integration/windows/winmode.ps1 ~/.local/share/wsl-desktop/
   ```
   (If you set `WSLDESK_HOME` to something other than the default when
   running the launcher, copy it there instead — same directory as
   `get-display-mode.ps1`/`restore-window.ps1`.) Nothing else is needed
   for this file: the launcher and, later, Hyprland's own keybinds find
   it automatically once it's in place — `integration/launcher/hyprland`
   already gates its step-8 fullscreen call on `[[ -f "$WINMODE_PS1" ]]`,
   so this one `cp` is what turns that gate on.

2. **`super-router.ps1`** (Windows side): from a Windows terminal (or
   File Explorer), copy `super-router.ps1` and
   `autostart-super-router.vbs` together into a folder on the native
   Windows filesystem — anywhere you like; this doc uses
   `%LOCALAPPDATA%\wsl-desktop` as the example:
   ```powershell
   mkdir $env:LOCALAPPDATA\wsl-desktop
   copy \\wsl$\<your-distro>\path\to\wsl-desktop\integration\windows\super-router.ps1 $env:LOCALAPPDATA\wsl-desktop\
   copy \\wsl$\<your-distro>\path\to\wsl-desktop\integration\windows\autostart-super-router.vbs $env:LOCALAPPDATA\wsl-desktop\
   ```
   Run it manually to try it, from an ordinary PowerShell window:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File $env:LOCALAPPDATA\wsl-desktop\super-router.ps1
   ```
   This blocks the terminal it's run from (it's pumping a message loop
   for as long as it's active) — Ctrl+C or close the window to stop it.

3. **`wsl-keymap.xkb`**: nothing to do yet in this task — Task 16's
   config pack wires it into a shipped `hyprland.conf` via `input:kb_file`
   and documents where it lives on disk at that point.

## Autostart (opt-in)

Autostart is a separate, manual step from installing the files — copying
`autostart-super-router.vbs` into place does **not** register it
anywhere. To make `super-router.ps1` start automatically at login, add
**one** registry value under your own user hive (HKCU, never
machine-wide):

```powershell
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v WslDesktopSuperRouter /t REG_SZ /d "wscript.exe \"$env:LOCALAPPDATA\wsl-desktop\autostart-super-router.vbs\"" /f
```

(`wscript.exe`, not `cscript.exe` — that's what runs a `.vbs` with no
console window by default. The `.vbs` itself also passes `windowstyle 0`
to `WScript.Shell.Run` for the `powershell.exe` process it starts, so
nothing visible appears either way.)

## powercfg sleep fix

Independent of anything above, but relevant to using WSLg as a daily
desktop: `docs/traps.md` #2 — host sleep was observed killing the WSL VM
37 of 40 times within ~21s of wake. Fix once, from a Windows terminal:

```powershell
powercfg /change standby-timeout-ac 0
```

An ordinary (non-elevated) terminal is usually enough for the AC-only
`standby-timeout-ac` setting, but that is not guaranteed — whether it is
depends on the machine's power policy and whether the active scheme is
managed by group policy. If it errors, re-run it from an elevated
terminal.

This disables the AC-power sleep timer entirely (the machine will not go
to sleep on its own while plugged in). It's a machine-wide Windows power
setting, not a file this project owns, but it's listed in the inventory
below because it's still something this project's install steps change on
your system, and it needs its own undo step.

## What this touches (complete inventory)

Every location any of the steps above can create or change:

| What | Where | Created by |
|---|---|---|
| `super-router.ps1` | `%LOCALAPPDATA%\wsl-desktop\super-router.ps1` (or wherever you chose) | manual copy, step 2 above |
| `autostart-super-router.vbs` | `%LOCALAPPDATA%\wsl-desktop\autostart-super-router.vbs` (same folder) | manual copy, step 2 above |
| `winmode.ps1` | `~/.local/share/wsl-desktop/winmode.ps1` (WSL side, `$WSLDESK_HOME`) | manual copy, step 1 above |
| One registry value | `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\WslDesktopSuperRouter` | manual `reg add`, [Autostart](#autostart-opt-in) — the **only** registry key this project ever writes |
| AC sleep timeout | Windows power scheme, `standby-timeout-ac` setting | manual `powercfg`, above |

While running, `super-router.ps1` is one resident `powershell.exe`
process holding a global low-level keyboard hook — it reads keyboard
events system-wide (as any `WH_KEYBOARD_LL` hook must, to see Super/Alt-
Tab/Ctrl+Esc at all) but only acts on them while the foreground window
belongs to `msrdc.exe`; see the script's own header comment for exactly
what it does and does not do with that access. It makes no network
connections, and writes nothing to disk itself — with one indirect
exception worth naming: `Add-Type` compiles the script's embedded C# at
every startup, and the .NET/Roslyn machinery behind it writes the
resulting assembly to a transient file under `%TEMP%`. That is the
runtime's doing, not this script's, and nothing of ours persists there,
but "writes nothing to disk" would be too strong a claim to make without
it.

## Uninstall

Reverses each row above, in the same order:

```powershell
# Stop it if it's running -- match by command line, not just process
# name: every windowless powershell.exe would also catch anything else
# you happen to have running that way, not just this router.
Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
    Where-Object { $_.CommandLine -like '*super-router.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
# (Simpler and more certain if you know the PID: just close/Ctrl+C the
# terminal you started it from, or Task Manager -> End Task on it.)
#
# CommandLine LIKE-matching can find the QUERYING process itself if the
# search pattern also happens to appear in ITS OWN command line
# (docs/traps.md #5). Run interactively, as above, that's not a risk --
# neither an interactive shell's command line nor `reg add`'s contains
# the string "super-router.ps1" -- but if you ever wrap this snippet in
# its own saved .ps1 file, exclude $PID explicitly, same fix traps.md #5
# describes.

# Remove the autostart registry value (only relevant if you added it):
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v WslDesktopSuperRouter /f

# Delete the Windows-side files:
Remove-Item -Recurse -Force $env:LOCALAPPDATA\wsl-desktop
```

```sh
# Delete the Linux-side file (leave get-display-mode.ps1/restore-window.ps1
# in place — those belong to Task 13's launcher, not this task):
rm ~/.local/share/wsl-desktop/winmode.ps1
```

```powershell
# Optional: restore a sleep timeout (pick whatever value you had before;
# Windows' own default is commonly 30 minutes on AC power):
powercfg /change standby-timeout-ac 30
```

After this, nothing from this task remains anywhere on the system.

## Manual test checklist (real Windows PC — golden-device pass)

Nothing below can be exercised in the Linux dev sandbox this was built in
(no `user32.dll`, no `System.Windows.Forms` on Linux .NET — the scripts
are parse-checked and their embedded C# is Roslyn-compiled against stub
types there, which is as far as Linux goes; `docs/verification.md` §6 is
the full list of what that leaves open). This is the actual acceptance
test.

**super-router.ps1:**

- [ ] Start it (`powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File super-router.ps1`); confirm it stays running (message loop, no immediate exit/error).
- [ ] Focus the WSLg host window (`msrdc.exe`), press Super: Hyprland receives it (e.g. a `$mainMod`-bound action fires, or `hyprctl` shows Mod4 registering) instead of Windows' own Start Menu appearing.
- [ ] Focus a normal Windows app (Notepad, Explorer, anything that is not `msrdc.exe`), press Super: normal Windows behavior happens (Start Menu, or whatever you have Super bound to) — proves the router is inert outside the WSLg session, not a global remap.
- [ ] Inside the WSLg session, Alt+Tab: Windows' own task-switcher UI does **not** appear. Outside the session, Alt+Tab: Windows' own task-switcher works exactly as normal.
- [ ] **Alt+F4, inside the session**: the WSLg host window does **not** close (the destructive gate-failure case — this is the one that must never regress) and, once Task 16's `ALT,F14 -> killactive` bind is in place, the active window *inside* the session closes instead.
- [ ] **Alt+F4, outside the session** (e.g. focus Notepad): Notepad closes normally, exactly as unmodified Windows behavior.
- [ ] Inside the session, Ctrl+Esc: the Windows Start Menu does **not** pop up over it. Outside the session: Ctrl+Esc opens the Start Menu normally.
- [ ] Stuck-modifier check (Super): inside the session, press and hold Super, switch focus away from `msrdc.exe` (e.g. Alt-Tab or click another window) *while still holding Super down*, then release Super. Afterwards, press Super again (anywhere) and confirm it behaves normally — no phantom held-Super state.
- [ ] Stuck-modifier check (Tab and F4 — fix round 1, Critical 2): inside the session, hold Alt and press Tab (or F4), then, *before releasing Tab/F4*, switch focus away from `msrdc.exe` (Alt-Tab to another window, or click one — whichever doesn't require releasing the key you're holding), then release Tab/F4 and Alt. Afterwards, press a **bare** Tab (or F4, no Alt held) somewhere inside the session and confirm it behaves as an ordinary Tab/F4 press — not swallowed, not replayed as F13/F14. (Before the fix-round-1 patch, this exact sequence left the router's internal flag stuck true, so the next bare Tab/F4 press got silently swallowed and replayed as F13/F14 — for F4 specifically, that means an unexpected window close once Task 16's kill-active bind is live.)
- [ ] Leave the router running and keep using the WSLg session normally (typing, window switching) for at least a few minutes; re-run the Super/Alt+Tab/Alt+F4/Ctrl+Esc checks above afterward. This is the `LowLevelHooksTimeout`-survival check — the 30s self-heal reinstall should mean it never silently goes dead even if Windows drops it once.
- [ ] Ctrl+Alt+Del still brings up the normal Windows security screen, both inside and outside the session (this key is intentionally untouched).

**winmode.ps1:**

- [ ] `winmode.ps1 fullscreen`: WSLg window covers the entire screen, including over the taskbar; no title bar/border visible.
- [ ] `winmode.ps1 windowed`: title bar/border return, window sizes to the monitor's working area (does not cover the taskbar), and it is no longer pinned above other windows (click another window — it should go behind, not stay on top).
- [ ] `winmode.ps1 minimize`: window minimizes to the taskbar.
- [ ] With Task 16's config in place: while fullscreen (no title bar to click), the bound escape/toggle key gets you back out to windowed/interactive control. Do not skip this one — fullscreen removes every other way out.
- [ ] Call `winmode.ps1 fullscreen` immediately after starting the launcher, before the WSLg window would normally have appeared — confirm it waits/retries rather than failing immediately.
