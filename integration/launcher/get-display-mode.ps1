<#
.SYNOPSIS
    Prints the Windows PRIMARY display's real current mode as "WxH@Hz".

.DESCRIPTION
    Part of the wsl-desktop launcher (integration/launcher/hyprland, step 5).
    Invoked as:
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File get-display-mode.ps1
    NEVER via -Command (quoting breaks Add-Type silently with a false pass).

    Deliberately does NOT use WMI (Win32_VideoController /
    Win32_DesktopMonitor): WMI lies about both resolution and refresh rate,
    especially under RDP/RAIL sessions like the one WSLg's Weston runs
    through. Instead this calls the real Win32 display APIs directly via
    P/Invoke:
      - EnumDisplayDevices to find the device flagged PRIMARY_DEVICE
        (multi-monitor setups don't reliably put the primary first, and
        passing a null device name to EnumDisplaySettings is not the same
        guarantee).
      - EnumDisplaySettings(deviceName, ENUM_CURRENT_SETTINGS, ...) against
        that device to read the DEVMODE actually in effect right now.

    On success, writes exactly one line to stdout: "<width>x<height>@<hz>",
    e.g. "2560x1440@144". On failure, writes an error to stderr and exits
    with a nonzero code — the launcher treats that as fatal unless the user
    has set WSLDESK_MODE to skip this query entirely.

.NOTES
    Syntax-only verified in this repo (no Windows box available in this
    dev environment): `pwsh -NoProfile -Command` with a
    System.Management.Automation.Language.Parser::ParseFile check. The
    Add-Type/P-Invoke bodies cannot be exercised there (no user32.dll on
    Linux) — that is expected. Behavioral verification is a
    manual pass on a real Windows PC; docs/verification.md §6 lists it
    with everything else that needs one.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type @"
using System;
using System.Runtime.InteropServices;

public class WslDesktopDisplay
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAY_DEVICE
    {
        [MarshalAs(UnmanagedType.U4)]
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceString;
        [MarshalAs(UnmanagedType.U4)]
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DEVMODE
    {
        private const int CCHDEVICENAME = 32;
        private const int CCHFORMNAME = 32;

        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCHDEVICENAME)]
        public string dmDeviceName;
        public short dmSpecVersion;
        public short dmDriverVersion;
        public short dmSize;
        public short dmDriverExtra;
        public int dmFields;

        public int dmPositionX;
        public int dmPositionY;
        public int dmDisplayOrientation;
        public int dmDisplayFixedOutput;

        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCHFORMNAME)]
        public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel;
        public int dmPelsWidth;
        public int dmPelsHeight;
        public int dmDisplayFlags;
        public int dmDisplayFrequency;
        public int dmICMMethod;
        public int dmICMIntent;
        public int dmMediaType;
        public int dmDitherType;
        public int dmReserved1;
        public int dmReserved2;
        public int dmPanningWidth;
        public int dmPanningHeight;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool EnumDisplayDevices(string lpDevice, uint iDevNum, ref DISPLAY_DEVICE lpDisplayDevice, uint dwFlags);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool EnumDisplaySettings(string lpszDeviceName, int iModeNum, ref DEVMODE lpDevMode);
}
"@

# Bit 0x4 of DISPLAY_DEVICE.StateFlags == DISPLAY_DEVICE_PRIMARY_DEVICE.
function Get-PrimaryDisplayDeviceName {
    $device = New-Object WslDesktopDisplay+DISPLAY_DEVICE
    $device.cb = [System.Runtime.InteropServices.Marshal]::SizeOf($device)
    $index = 0
    while ([WslDesktopDisplay]::EnumDisplayDevices($null, $index, [ref]$device, 0)) {
        if (($device.StateFlags -band 0x4) -ne 0) {
            return $device.DeviceName
        }
        $index++
        $device.cb = [System.Runtime.InteropServices.Marshal]::SizeOf($device)
    }
    return $null
}

$deviceName = Get-PrimaryDisplayDeviceName
if (-not $deviceName) {
    Write-Error "get-display-mode.ps1: could not find a display device flagged as PRIMARY_DEVICE."
    exit 1
}

$mode = New-Object WslDesktopDisplay+DEVMODE
$mode.dmSize = [System.Runtime.InteropServices.Marshal]::SizeOf($mode)

# ENUM_CURRENT_SETTINGS: the mode actually in effect right now, not one of
# the driver's other supported modes.
$ENUM_CURRENT_SETTINGS = -1

if (-not [WslDesktopDisplay]::EnumDisplaySettings($deviceName, $ENUM_CURRENT_SETTINGS, [ref]$mode)) {
    Write-Error "get-display-mode.ps1: EnumDisplaySettings failed for device '$deviceName'."
    exit 1
}

if ($mode.dmPelsWidth -le 0 -or $mode.dmPelsHeight -le 0 -or $mode.dmDisplayFrequency -le 0) {
    Write-Error "get-display-mode.ps1: implausible mode from EnumDisplaySettings: $($mode.dmPelsWidth)x$($mode.dmPelsHeight)@$($mode.dmDisplayFrequency)"
    exit 1
}

Write-Output "$($mode.dmPelsWidth)x$($mode.dmPelsHeight)@$($mode.dmDisplayFrequency)"
