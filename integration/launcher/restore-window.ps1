<#
.SYNOPSIS
    Finds the WSLg host window and un-minimizes, positions, and
    foregrounds it. Exits 0 if found and restored, 1 if no matching window
    exists yet (not an error — the launcher's bash retry loop treats this
    as "try again shortly").

.DESCRIPTION
    Part of the wsl-desktop launcher (integration/launcher/hyprland,
    step 8). Invoked as:
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File restore-window.ps1
    NEVER via -Command.

    WSLg maps its host window MINIMIZED. This script finds the window
    titled like "aquamarine - WAYLAND*" (aquamarine's Wayland backend
    names its own toplevel after the socket it connected to) and:
      1. ShowWindowAsync(..., SW_RESTORE) — restore from minimized.
      2. SetWindowPos(..., SWP_NOSIZE) — move it to (0,0), size untouched.
      3. SetForegroundWindow(...) — bring it to the front.

    SW_RESTORE, NEVER SW_MAXIMIZE: once the compositor patches (Task
    9/A6) start enforcing a maximized/fullscreen xdg_toplevel's mandatory
    size, a window Windows maximizes on its own imposes a size aquamarine
    did not negotiate — a mismatched buffer submission is a fatal
    protocol error 4, instant death of the Wayland connection.
    xdg_toplevel.set_fullscreen is also erratic over RAIL. Actual
    fullscreen is winmode.ps1's job (Task 14) — it resizes/reparents the
    window explicitly rather than asking Windows to maximize it, and the
    launcher only calls it after THIS script has succeeded once.

    Does not resize the window: leaving cx/cy alone (SWP_NOSIZE) keeps
    whatever size WSLg's own toplevel negotiation already gave it, for
    the same mandatory-size reason above — this script's job is only to
    get it un-minimized, positioned, and focused.

.NOTES
    Syntax-only verified in this repo (no Windows box available in this
    dev environment) — see get-display-mode.ps1's .NOTES for how, and
    docs/verification.md §6 for what that leaves for the golden device.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public class WslDesktopWindow
{
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll")]
    public static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
}
"@

$SW_RESTORE = 9
$SWP_NOSIZE = 0x0001
$SWP_NOZORDER = 0x0004
$HWND_TOP = [IntPtr]::Zero

$titlePattern = 'aquamarine - WAYLAND*'
$script:foundWindow = [IntPtr]::Zero

$enumCallback = {
    param([IntPtr]$hWnd, [IntPtr]$lParam)

    if (-not [WslDesktopWindow]::IsWindowVisible($hWnd)) {
        return $true
    }

    $length = [WslDesktopWindow]::GetWindowTextLength($hWnd)
    if ($length -eq 0) {
        return $true
    }

    $builder = New-Object System.Text.StringBuilder ($length + 1)
    [WslDesktopWindow]::GetWindowText($hWnd, $builder, $builder.Capacity) | Out-Null

    if ($builder.ToString() -like $titlePattern) {
        $script:foundWindow = $hWnd
        return $false
    }

    return $true
}

# Cast the scriptblock to the delegate type explicitly and keep it in a
# named variable for the duration of the call: PowerShell can pass a bare
# scriptblock where a delegate is expected, but nothing then roots it, and
# EnumWindows holding an unrooted delegate across its callback loop risks
# the GC collecting it mid-enumeration.
$enumDelegate = [WslDesktopWindow+EnumWindowsProc]$enumCallback
[WslDesktopWindow]::EnumWindows($enumDelegate, [IntPtr]::Zero) | Out-Null

if ($script:foundWindow -eq [IntPtr]::Zero) {
    # Not an error: the launcher retries this script until the window
    # exists (WSLg maps it some time after the compositor connects).
    exit 1
}

[WslDesktopWindow]::ShowWindowAsync($script:foundWindow, $SW_RESTORE) | Out-Null
[WslDesktopWindow]::SetWindowPos($script:foundWindow, $HWND_TOP, 0, 0, 0, 0, ($SWP_NOSIZE -bor $SWP_NOZORDER)) | Out-Null
[WslDesktopWindow]::SetForegroundWindow($script:foundWindow) | Out-Null

exit 0
