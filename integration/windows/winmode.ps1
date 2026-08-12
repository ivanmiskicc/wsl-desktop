<#
.SYNOPSIS
    Sets the WSLg host window to fullscreen, windowed, or minimized.

.DESCRIPTION
    Part of the wsl-desktop launchers (integration/launcher/hyprland and
    integration/launcher/sway) and bound directly to compositor keybinds
    for interactive fullscreen/windowed/minimize toggling. Invoked as:
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File winmode.ps1 <mode> [-TitlePattern <pattern>]
    where <mode> is one of: fullscreen, windowed, minimize. NEVER via
    -Command (quoting breaks Add-Type silently with a false pass).

    Finds the window whose title matches -TitlePattern (default
    "aquamarine - WAYLAND*", the Hyprland adapter's window -- see
    integration/launcher/restore-window.ps1's .PARAMETER TitlePattern for
    where both compositors' names come from) and:

      fullscreen: strips WS_CAPTION|WS_THICKFRAME from the window style,
                  resizes/repositions it to cover the FULL bounds of the
                  monitor it's on (Screen.Bounds, not WorkingArea -- this
                  is what puts it over the taskbar), and marks it
                  HWND_TOPMOST.

      windowed:   restores WS_CAPTION|WS_THICKFRAME, resizes/repositions
                  it to the monitor's WorkingArea (excludes the taskbar),
                  and explicitly drops back to HWND_NOTOPMOST -- topmost
                  is sticky; leaving it out here would leave a "windowed"
                  window permanently pinned above everything else from a
                  previous fullscreen.

      minimize:   ShowWindowAsync(..., SW_MINIMIZE). No restore-first,
                  no style/position change -- minimizing doesn't need
                  either, and restoring first here would just be a
                  pointless visible flicker.

    fullscreen/windowed both SW_RESTORE first: Windows will not reliably
    resize, reposition, or re-style a minimized (iconic) window, so both
    paths unminimize it before touching styles or geometry. minimize does
    not need this -- it never resizes anything, and the window may
    already be minimized (a harmless no-op either way).

    Every SetWindowPos call below that follows a GWL_STYLE change passes
    SWP_FRAMECHANGED (required for Windows to actually recalculate the
    non-client frame after a style change -- otherwise the old frame just
    lingers) and NEVER pairs a real z-order change with SWP_NOZORDER,
    which would silently discard it -- exactly the inert HWND_TOP +
    SWP_NOZORDER contradiction flagged in Task 13's review of
    restore-window.ps1. fullscreen/windowed both genuinely need to move
    and resize the window, so SWP_NOSIZE/SWP_NOMOVE are never set either.

    Because fullscreen strips WS_CAPTION -- there is no title bar, no
    close button, nothing to click to get back out -- whatever binds this
    script to a key (Task 16's Hyprland config) MUST always keep a
    reachable escape/toggle bind. This script has no way to enforce that
    itself; it is a hard requirement on the caller.

    Waits for the window to exist rather than assuming a caller has
    already guaranteed it (the launcher only calls this after
    restore-window.ps1 has already found the window once, but Task 16's
    keybinds can invoke this script at any time, including immediately
    after Hyprland starts and before WSLg has mapped its host window).

.NOTES
    Syntax-only verified in this repo (no Windows box available in this
    dev environment) -- see integration/launcher/get-display-mode.ps1's
    .NOTES for how, and integration/windows/README.md's manual test
    checklist for what that leaves for a real Windows PC.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('fullscreen', 'windowed', 'minimize')]
    [string]$Mode,

    # Named-only (no Position), so every existing positional caller --
    # the `winmode` wrapper, the Hyprland binds it backs -- keeps binding
    # $Mode exactly as before and gets the default pattern.
    [string]$TitlePattern = 'aquamarine - WAYLAND*'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$FIND_MAX_ATTEMPTS = 30
$FIND_RETRY_INTERVAL_SECONDS = 1

Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public class WslDesktopWinMode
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

    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int nIndex, IntPtr dwNewLong);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
}
"@

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

$SW_RESTORE  = 9
$SW_MINIMIZE = 6

$GWL_STYLE     = -16
$WS_CAPTION    = 0x00C00000
$WS_THICKFRAME = 0x00040000

$SWP_FRAMECHANGED = 0x0020

$HWND_TOPMOST   = [IntPtr]::new(-1)
$HWND_NOTOPMOST = [IntPtr]::new(-2)

# ---------------------------------------------------------------------------
# Find the WSLg host window, retrying until it exists.
# ---------------------------------------------------------------------------

function Find-WslgHostWindow {
    $script:foundWindow = [IntPtr]::Zero

    $enumCallback = {
        param([IntPtr]$hWnd, [IntPtr]$lParam)

        if (-not [WslDesktopWinMode]::IsWindowVisible($hWnd)) {
            return $true
        }

        $length = [WslDesktopWinMode]::GetWindowTextLength($hWnd)
        if ($length -eq 0) {
            return $true
        }

        $builder = New-Object System.Text.StringBuilder ($length + 1)
        [WslDesktopWinMode]::GetWindowText($hWnd, $builder, $builder.Capacity) | Out-Null

        if ($builder.ToString() -like $TitlePattern) {
            $script:foundWindow = $hWnd
            return $false
        }

        return $true
    }

    # Cast to the delegate type explicitly and keep it in a named variable
    # for the duration of the call: EnumWindows holding an unrooted
    # scriptblock-as-delegate across its native callback loop risks the GC
    # collecting it mid-enumeration (same gotcha
    # restore-window.ps1 documents and guards against).
    $enumDelegate = [WslDesktopWinMode+EnumWindowsProc]$enumCallback
    [WslDesktopWinMode]::EnumWindows($enumDelegate, [IntPtr]::Zero) | Out-Null

    return $script:foundWindow
}

$hwnd = [IntPtr]::Zero
for ($attempt = 0; $attempt -lt $FIND_MAX_ATTEMPTS; $attempt++) {
    $hwnd = Find-WslgHostWindow
    if ($hwnd -ne [IntPtr]::Zero) {
        break
    }
    Start-Sleep -Seconds $FIND_RETRY_INTERVAL_SECONDS
}

if ($hwnd -eq [IntPtr]::Zero) {
    Write-Error "winmode.ps1: no window matching '$TitlePattern' found after $FIND_MAX_ATTEMPTS attempts."
    exit 1
}

# ---------------------------------------------------------------------------
# Apply the requested mode.
# ---------------------------------------------------------------------------

switch ($Mode) {
    'minimize' {
        [WslDesktopWinMode]::ShowWindowAsync($hwnd, $SW_MINIMIZE) | Out-Null
    }

    'fullscreen' {
        # Can't reliably resize/re-style a minimized window -- restore first.
        [WslDesktopWinMode]::ShowWindowAsync($hwnd, $SW_RESTORE) | Out-Null

        $style = [WslDesktopWinMode]::GetWindowLongPtr($hwnd, $GWL_STYLE).ToInt64()
        $style = $style -band (-bnot ($WS_CAPTION -bor $WS_THICKFRAME))
        [WslDesktopWinMode]::SetWindowLongPtr($hwnd, $GWL_STYLE, [IntPtr]::new($style)) | Out-Null

        $bounds = [System.Windows.Forms.Screen]::FromHandle($hwnd).Bounds
        [WslDesktopWinMode]::SetWindowPos(
            $hwnd, $HWND_TOPMOST,
            $bounds.X, $bounds.Y, $bounds.Width, $bounds.Height,
            $SWP_FRAMECHANGED
        ) | Out-Null
    }

    'windowed' {
        [WslDesktopWinMode]::ShowWindowAsync($hwnd, $SW_RESTORE) | Out-Null

        $style = [WslDesktopWinMode]::GetWindowLongPtr($hwnd, $GWL_STYLE).ToInt64()
        $style = $style -bor ($WS_CAPTION -bor $WS_THICKFRAME)
        [WslDesktopWinMode]::SetWindowLongPtr($hwnd, $GWL_STYLE, [IntPtr]::new($style)) | Out-Null

        $workingArea = [System.Windows.Forms.Screen]::FromHandle($hwnd).WorkingArea
        [WslDesktopWinMode]::SetWindowPos(
            $hwnd, $HWND_NOTOPMOST,
            $workingArea.X, $workingArea.Y, $workingArea.Width, $workingArea.Height,
            $SWP_FRAMECHANGED
        ) | Out-Null
    }
}

exit 0
