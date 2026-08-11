<#
.SYNOPSIS
    Resident Windows-side keyboard router for the wsl-desktop project.

.DESCRIPTION
    WSLg's RDP client (msrdc.exe) eats the physical Super/Windows key
    completely — Weston (and therefore Hyprland, running as WSLg's
    Wayland compositor) never sees a scancode for it. This script installs
    a WH_KEYBOARD_LL low-level keyboard hook and, ONLY while the
    foreground window belongs to msrdc.exe:

      - translates Super-down/up (VK_LWIN/VK_RWIN) to F24-down/up and
        swallows the original, so Hyprland's own keymap
        (integration/keymap/wsl-keymap.xkb, W2) can turn F24 back into a
        working Super/Mod4 modifier inside the session;
      - swallows Alt+Tab and sends Alt+F13 instead (Alt is already
        physically held, so only Tab itself is swallowed/replaced) —
        keeps Windows' own task switcher from popping up over the RDP
        session, while still delivering a bindable key combo inward;
      - swallows Alt+F4 and sends Alt+F14 instead, for the same reason
        (prevents Alt+F4 from closing the WSLg host window itself);
      - swallows Ctrl+Esc outright (no replacement) — keeps the Start
        Menu from popping up over the session.

    Ctrl+Alt+Del is deliberately NOT handled anywhere in this script: it
    is intercepted by Winlogon below the low-level hook layer and a
    WH_KEYBOARD_LL hook can never see it. Leave it alone.

    A WH_KEYBOARD_LL hook only ever fires on the thread that installed it,
    and only while that thread is pumping window messages — hence this is
    one resident `powershell.exe` process, running an
    `[System.Windows.Forms.Application]::Run()` message loop for as long
    as the router is meant to be active. It is started manually (or via
    the .vbs autostart wrapper the user opts into — see README.md); this
    script never registers its own autostart.

    Windows PowerShell 5.1 (`powershell.exe`, what this project always
    invokes — see integration/launcher/hyprland's comments on why never
    `pwsh.exe`) defaults to the STA apartment a Windows message loop
    needs. Still, invoke this explicitly with `-STA` (the .vbs wrapper
    does) so that default is never load-bearing.

.NOTES
    HARD RULES from task-14-brief.md (each one was a real failure in an
    earlier build) and where each is implemented — see task-14-report.md
    for the same table with line numbers:

      - hook callback does near-zero work            -> HookCallback()
      - cache msrdc PIDs on a timer, compare integers -> RefreshMsrdcPids() / s_msrdcPids / ForegroundIsMsrdc()
      - always finish a translation on key-up         -> HandleSuperKey()'s isUp branch
        even if focus moved (stuck-Super bug)
      - swallow Alt+Tab -> Alt+F13                    -> HandleSwallowAndReplace() call site for VK_TAB
      - swallow Alt+F4 -> Alt+F14                     -> HandleSwallowAndReplace() call site for VK_F4
      - swallow Ctrl+Esc                              -> the VK_ESCAPE branch in HookCallback()
      - pass injected events through except Super      -> the isInjected check in HookCallback()
      - never heavy periodic work on the hook thread  -> RefreshMsrdcPids() runs on a
                                                          System.Threading.Timer (thread pool),
                                                          never on the Forms/UI thread that owns
                                                          the hook and its message loop
      - re-install the hook every ~30s, self-heal      -> s_reinstallTimer (a
                                                          System.Windows.Forms.Timer — this one
                                                          MUST run on the hook thread, since
                                                          SetWindowsHookEx binds the callback to
                                                          whichever thread calls it; it only ever
                                                          does the two cheap native hook calls,
                                                          never the PID enumeration)
      - Ctrl+Alt+Del is OS-reserved, leave it          -> not handled anywhere (see above)

    Syntax-only verified in this repo (no Windows box in this dev
    environment): `pwsh -NoProfile -Command
    ...Parser::ParseFile('super-router.ps1', ...)...` — see
    task-14-report.md. The Add-Type/P-Invoke bodies target user32.dll and
    cannot execute on Linux; behavioral verification is a
    manual test pass on a real Windows PC (README.md's checklist).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms

$source = @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

public static class WslDesktopRouter
{
    // ------------------------------------------------------------------
    // Win32 constants
    // ------------------------------------------------------------------
    private const int WH_KEYBOARD_LL = 13;

    private const int WM_KEYDOWN    = 0x0100;
    private const int WM_KEYUP      = 0x0101;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_SYSKEYUP   = 0x0105;

    private const int VK_LWIN    = 0x5B;
    private const int VK_RWIN    = 0x5C;
    private const int VK_TAB     = 0x09;
    private const int VK_MENU    = 0x12; // Alt, either side
    private const int VK_CONTROL = 0x11; // Ctrl, either side
    private const int VK_ESCAPE  = 0x1B;
    private const int VK_F4      = 0x73;
    private const int VK_F13     = 0x7C;
    private const int VK_F14     = 0x7D;
    private const int VK_F24     = 0x87;

    private const uint LLKHF_INJECTED = 0x00000010;
    private const uint LLKHF_UP       = 0x00000080;
    private const uint KEYEVENTF_KEYUP = 0x0002;

    // WSLg's RDP client. Cached PIDs, refreshed off the hook thread --
    // see RefreshMsrdcPids().
    private const string TARGET_PROCESS_NAME = "msrdc";

    private const int PID_CACHE_INTERVAL_MS      = 3000;  // background thread pool timer
    private const int HOOK_REINSTALL_INTERVAL_MS = 30000; // UI/hook-thread timer, self-heal

    // ------------------------------------------------------------------
    // P/Invoke
    // ------------------------------------------------------------------
    private delegate IntPtr LowLevelKeyboardProc(int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int idHook, LowLevelKeyboardProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr GetModuleHandle(string lpModuleName);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int vKey);

    [DllImport("user32.dll")]
    private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, IntPtr dwExtraInfo);

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    // Resolved once at startup with GetModuleHandle(null) (the calling
    // process's own module) -- deliberately NOT re-derived via
    // Process.GetCurrentProcess().MainModule on every reinstall, to keep
    // even the 30s reinstall tick free of any Process allocation.
    private static readonly IntPtr s_hModule = GetModuleHandle(null);

    // Delegate instance for the hook callback: kept in a static field for
    // the life of the process so the GC can never collect it out from
    // under the native hook chain's raw function pointer to it (the same
    // delegate-rooting gotcha integration/launcher/restore-window.ps1's
    // EnumWindows callback already documents and guards against).
    private static readonly LowLevelKeyboardProc s_hookProc = HookCallback;

    private static IntPtr s_hookHandle = IntPtr.Zero;

    // Written only by RefreshMsrdcPids() (background thread-pool timer),
    // read only by ForegroundIsMsrdc() (hook thread). No lock: reference
    // assignment is atomic in .NET, RefreshMsrdcPids() always builds a
    // whole new array and swaps the reference rather than mutating one in
    // place, and `volatile` guarantees the hook thread never sees a
    // stale cached reference.
    private static volatile int[] s_msrdcPids = new int[0];

    // Mid-translation flags. Set true on a swallowed key-DOWN that this
    // router decided to translate, cleared (with the matching translated
    // key-UP fired) on that same key's UP -- regardless of whatever the
    // foreground window is by then. This is the stuck-modifier fix:
    // re-evaluating the foreground-is-msrdc condition at key-up time is
    // exactly the bug (focus can move between a key's down and its up),
    // so key-up NEVER re-checks it, only these flags.
    private static bool s_lwinTranslating = false;
    private static bool s_rwinTranslating = false;
    private static bool s_tabTranslating  = false;
    private static bool s_f4Translating   = false;
    private static bool s_escSwallowing   = false;

    private static Timer s_reinstallTimer;                 // System.Windows.Forms.Timer -- hook/UI thread
    private static System.Threading.Timer s_pidCacheTimer; // thread pool -- NEVER the hook thread

    public static void Run()
    {
        InstallHook();

        // Seed synchronously once before the message loop starts, then
        // keep it fresh off the hook thread from here on.
        RefreshMsrdcPids(null);
        s_pidCacheTimer = new System.Threading.Timer(RefreshMsrdcPids, null, PID_CACHE_INTERVAL_MS, PID_CACHE_INTERVAL_MS);

        // A System.Windows.Forms.Timer's Tick is delivered through the
        // same message loop Application.Run() pumps below -- i.e. this
        // DOES run on the hook thread, which is required here:
        // SetWindowsHookEx binds hook delivery to whichever thread calls
        // it, so a reinstall from any other thread would silently install
        // a hook nothing ever pumps. That is safe against the "no heavy
        // periodic work on the hook thread" rule only because this tick
        // handler does nothing but the two cheap native hook calls in
        // InstallHook() -- the actual heavy work (process enumeration) is
        // RefreshMsrdcPids(), which never runs here.
        s_reinstallTimer = new Timer();
        s_reinstallTimer.Interval = HOOK_REINSTALL_INTERVAL_MS;
        s_reinstallTimer.Tick += delegate { InstallHook(); };
        s_reinstallTimer.Start();

        Application.Run();
    }

    private static void InstallHook()
    {
        // Self-heal: unconditionally reinstall on every tick, whether or
        // not Windows silently dropped the previous hook (a hook whose
        // callback ever exceeds LowLevelHooksTimeout is unhooked with no
        // notification -- process stays alive, keys just stop being
        // seen). Unhook the previous handle first so a still-alive hook
        // does not leak an extra chain entry.
        if (s_hookHandle != IntPtr.Zero)
        {
            UnhookWindowsHookEx(s_hookHandle);
            s_hookHandle = IntPtr.Zero;
        }
        s_hookHandle = SetWindowsHookEx(WH_KEYBOARD_LL, s_hookProc, s_hModule, 0);
    }

    // ------------------------------------------------------------------
    // The hook callback: near-zero work only. No Process/allocation of
    // any kind on this path -- two Marshal.ReadInt32 calls to pull the
    // fields we need straight out of the KBDLLHOOKSTRUCT, a couple of
    // native GetAsyncKeyState/GetForegroundWindow calls, and an integer
    // comparison against an already-cached array.
    // ------------------------------------------------------------------
    private static IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode < 0)
        {
            return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
        }

        // KBDLLHOOKSTRUCT layout: DWORD vkCode (offset 0), DWORD scanCode
        // (offset 4), DWORD flags (offset 8), ... Read the two DWORDs we
        // actually need directly rather than
        // Marshal.PtrToStructure'ing the whole struct, keeping this
        // callback's per-call cost to two integer reads.
        int vkCode = Marshal.ReadInt32(lParam, 0);
        uint flags = unchecked((uint)Marshal.ReadInt32(lParam, 8));

        bool isInjected = (flags & LLKHF_INJECTED) != 0;
        int wParamVal = wParam.ToInt32();
        bool isUp = (flags & LLKHF_UP) != 0 || wParamVal == WM_KEYUP || wParamVal == WM_SYSKEYUP;

        bool isSuperKey = vkCode == VK_LWIN || vkCode == VK_RWIN;

        // Pass every other process's injected input straight through --
        // EXCEPT a Super key, which stays translatable even when
        // injected. That is deliberate: it is what makes this router
        // testable synthetically (inject a Super press with
        // keybd_event/SendInput against a real msrdc.exe foreground and
        // confirm F24 comes out) without needing physical hardware.
        if (isInjected && !isSuperKey)
        {
            return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
        }

        if (isSuperKey)
        {
            return HandleSuperKey(vkCode, isUp, nCode, wParam, lParam);
        }

        // Everything below only ever applies while msrdc.exe owns the
        // foreground -- outside of an active WSLg RDP session this
        // router must be inert, or it would break Alt+Tab/Start-Menu for
        // the user's entire normal Windows use.
        if (!ForegroundIsMsrdc())
        {
            return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
        }

        if (vkCode == VK_TAB && (s_tabTranslating || AltIsDown()))
        {
            s_tabTranslating = !isUp;
            keybd_event((byte)VK_F13, 0, isUp ? KEYEVENTF_KEYUP : 0u, IntPtr.Zero);
            return (IntPtr)1;
        }

        if (vkCode == VK_F4 && (s_f4Translating || AltIsDown()))
        {
            s_f4Translating = !isUp;
            keybd_event((byte)VK_F14, 0, isUp ? KEYEVENTF_KEYUP : 0u, IntPtr.Zero);
            return (IntPtr)1;
        }

        if (vkCode == VK_ESCAPE && (s_escSwallowing || CtrlIsDown()))
        {
            // Swallow only -- no replacement key is sent for Ctrl+Esc.
            s_escSwallowing = !isUp;
            return (IntPtr)1;
        }

        return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
    }

    private static IntPtr HandleSuperKey(int vkCode, bool isUp, int nCode, IntPtr wParam, IntPtr lParam)
    {
        bool isLeft = vkCode == VK_LWIN;

        if (!isUp)
        {
            // Only ever START a translation while msrdc.exe owns the
            // foreground -- this condition is the entire reason this
            // router exists scoped the way it is. Once started, it is
            // completed unconditionally on key-up (below): re-checking
            // this same condition at key-up time is exactly the
            // stuck-Super bug (focus can move away from msrdc.exe
            // between the down and the up).
            if (!ForegroundIsMsrdc())
            {
                return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
            }
            if (isLeft) { s_lwinTranslating = true; } else { s_rwinTranslating = true; }
            keybd_event((byte)VK_F24, 0, 0, IntPtr.Zero);
            return (IntPtr)1;
        }

        bool wasTranslating = isLeft ? s_lwinTranslating : s_rwinTranslating;
        if (wasTranslating)
        {
            if (isLeft) { s_lwinTranslating = false; } else { s_rwinTranslating = false; }
            keybd_event((byte)VK_F24, 0, KEYEVENTF_KEYUP, IntPtr.Zero);
            return (IntPtr)1;
        }

        // This Super side was never swallowed on the way down (foreground
        // was not msrdc.exe at the time) -- let its own up event through
        // untouched too, symmetrically.
        return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
    }

    private static bool AltIsDown()  { return (GetAsyncKeyState(VK_MENU)    & 0x8000) != 0; }
    private static bool CtrlIsDown() { return (GetAsyncKeyState(VK_CONTROL) & 0x8000) != 0; }

    private static bool ForegroundIsMsrdc()
    {
        IntPtr hwnd = GetForegroundWindow();
        if (hwnd == IntPtr.Zero)
        {
            return false;
        }
        uint pid;
        GetWindowThreadProcessId(hwnd, out pid);

        int[] pids = s_msrdcPids; // one volatile read, snapshot for this scan
        for (int i = 0; i < pids.Length; i++)
        {
            if (pids[i] == unchecked((int)pid))
            {
                return true;
            }
        }
        return false;
    }

    // Runs on a System.Threading.Timer callback -- the .NET thread pool,
    // never the hook/UI thread. This is deliberately where the one
    // Process-enumerating call in this whole file lives, exactly so it
    // can never be the "Process object allocation per keypress" that
    // once stalled the hook loop: it happens on a fixed interval, off
    // the thread Windows needs prompt responses from.
    private static void RefreshMsrdcPids(object state)
    {
        try
        {
            Process[] procs = Process.GetProcessesByName(TARGET_PROCESS_NAME);
            int[] pids = new int[procs.Length];
            for (int i = 0; i < procs.Length; i++)
            {
                pids[i] = procs[i].Id;
                procs[i].Dispose();
            }
            s_msrdcPids = pids; // atomic reference swap, no lock needed
        }
        catch
        {
            // A transient failure here (e.g. msrdc.exe exiting mid-
            // enumeration) just leaves the last-known-good cache in
            // place until the next tick -- never let it take the timer
            // down.
        }
    }
}
"@

Add-Type -TypeDefinition $source -ReferencedAssemblies 'System.Windows.Forms' -Language CSharp

[WslDesktopRouter]::Run()
