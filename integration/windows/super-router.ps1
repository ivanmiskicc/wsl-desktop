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
      - swallows Tab and sends F13 instead, while Alt is held (Alt itself
        is never touched, so what actually reaches the session is the
        chord Alt+F13) — keeps Windows' own task switcher from popping up
        over the RDP session, while still delivering a bindable combo
        inward;
      - swallows F4 and sends F14 instead, while Alt is held (delivers
        Alt+F14) — prevents Alt+F4 from closing the WSLg host window
        itself;
      - swallows Esc outright while Ctrl is held (no replacement key) —
        keeps the Start Menu from popping up over the session.

    PINNED CONTRACT: this router delivers the chords Alt+F13 and Alt+F14
    into the session (Alt stays physically down throughout — only Tab/F4
    is ever swallowed). Task 16's Hyprland config binds against exactly
    this: `ALT,F13 -> cyclenext`, `ALT,F14 -> killactive`. Changing what
    this script sends for Tab/F4 without updating those binds (or vice
    versa) silently breaks the feature.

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
    HARD RULES from Task 14 of
    docs/superpowers/plans/2026-08-10-hyprland-wslg-v0.1.md (each one was
    a real failure in an earlier build) and where each is implemented:

      - hook callback does near-zero work            -> HookCallback()
      - cache msrdc PIDs on a timer, compare integers -> RefreshMsrdcPids() / s_msrdcPids / ForegroundIsMsrdc()
      - always finish a translation on key-up         -> HandleSuperKey()'s isUp branch (Super);
        even if focus moved (stuck-Super bug)            HandleTranslatable()/HandleSwallowOnly()'s
                                                          `if (!translating)`/`if (!swallowing)` gate
                                                          (Tab/F4/Esc — same fix, generalized: fix
                                                          round 1 found the ORIGINAL Tab/F4/Esc shape
                                                          gated on ForegroundIsMsrdc() BEFORE the flag
                                                          check, so this fix was unreachable for them;
                                                          now dispatched exactly like Super)
      - swallow Alt+Tab -> Alt+F13                    -> HandleTranslatable() call site for VK_TAB
      - swallow Alt+F4 -> Alt+F14                     -> HandleTranslatable() call site for VK_F4
      - swallow Ctrl+Esc                              -> HandleSwallowOnly() call site for VK_ESCAPE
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
                                                          never the PID enumeration); failure is
                                                          reported, not silent -- see Run()/
                                                          PeriodicReinstall()
      - Ctrl+Alt+Del is OS-reserved, leave it          -> not handled anywhere (see above)

    Validation performed in this repo (no Windows box in this dev
    environment): `pwsh -NoProfile -Command
    ...Parser::ParseFile('super-router.ps1', ...)...` for PowerShell
    syntax, PLUS the embedded C# actually compiled with Roslyn (via
    `Add-Type -TypeDefinition`, against a minimal local stub of the
    `System.Windows.Forms` types it references, since that assembly does
    not exist on Linux .NET).
    The Add-Type/P-Invoke bodies target user32.dll and cannot EXECUTE on
    Linux; behavioral verification is a manual test pass on
    a real Windows PC (README.md's checklist).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms

# SINGLE-quoted here-string (@'...'@), not @"..."@ (docs/traps.md #14): a
# double-quoted one is live, so PowerShell itself would interpret any `$` or
# backtick in the C# below before Add-Type ever saw it — and ParseFile cannot
# see inside a here-string body to catch what that mangles. Nothing here needs
# interpolation, so the whole bug class is closed by construction.
$source = @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Forms;
// Deliberately no 'using System.Threading;' here -- s_pidCacheTimer is
// always fully qualified as System.Threading.Timer at both its
// declaration and construction below. Bringing that namespace's plain
// 'Timer' into unqualified scope alongside 'using System.Windows.Forms;'
// own plain 'Timer' makes every bare 'Timer' reference (s_reinstallTimer's
// declaration and its 'new Timer()') ambiguous -- CS0104, a compile
// failure. Add-Type throws under the caller's ErrorActionPreference of
// Stop, so this router would never reach Run() at all, and under the
// .vbs autostart wrapper (windowstyle 0) that failure is completely
// invisible -- fix round 1 finding, confirmed by compiling the extracted
// C# body both with and without this line.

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

    [DllImport("user32.dll")]
    private static extern uint MapVirtualKey(uint uCode, uint uMapType);

    private const uint MAPVK_VK_TO_VSC = 0;

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    // Resolved once at startup with GetModuleHandle(null) (the calling
    // process's own module) -- deliberately NOT re-derived via
    // Process.GetCurrentProcess().MainModule on every reinstall, to keep
    // even the 30s reinstall tick free of any Process allocation.
    private static readonly IntPtr s_hModule = GetModuleHandle(null);

    // Real hardware scan codes for the three synthetic keys this router
    // ever sends, resolved once at type-init via MapVirtualKey rather than
    // sent as 0. keybd_event's own hook-callback cost is unchanged --
    // these are plain static readonly reads at the actual send sites, the
    // MapVirtualKey call itself only ever runs once. Cheap and strictly
    // safer than 0: msrdc.exe may forward scan codes rather than (or
    // alongside) virtual-key codes, and injected events carrying scan
    // code 0 risk being dropped or misinterpreted downstream.
    private static readonly byte s_scanF13 = (byte)MapVirtualKey((uint)VK_F13, MAPVK_VK_TO_VSC);
    private static readonly byte s_scanF14 = (byte)MapVirtualKey((uint)VK_F14, MAPVK_VK_TO_VSC);
    private static readonly byte s_scanF24 = (byte)MapVirtualKey((uint)VK_F24, MAPVK_VK_TO_VSC);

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
    // place, and 'volatile' guarantees the hook thread never sees a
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

    // Consecutive failed reinstall attempts (30s timer only -- the initial
    // install in Run() is checked and reported separately, immediately).
    // Used only to decide when a *persistent* problem is worth a stderr
    // line; a single transient failure stays silent.
    private static int s_consecutiveReinstallFailures = 0;
    private const int REINSTALL_FAILURE_LOG_THRESHOLD = 3; // ~90s of being unhooked

    public static void Run()
    {
        if (!InstallHook())
        {
            // Not silent: if the very first SetWindowsHookEx fails, this
            // process is permanently useless (no key data ever reaches
            // it) and would otherwise sit resident forever doing nothing,
            // invisibly under the .vbs autostart wrapper's windowstyle 0.
            Console.Error.WriteLine(
                "super-router: SetWindowsHookEx failed on initial install (Win32 error " +
                Marshal.GetLastWin32Error() + ") -- no key events will be seen. Exiting.");
            return;
        }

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
        s_reinstallTimer.Tick += delegate { PeriodicReinstall(); };
        s_reinstallTimer.Start();

        Application.Run();
    }

    // Self-heal: unconditionally reinstall on every tick, whether or not
    // Windows silently dropped the previous hook (a hook whose callback
    // ever exceeds LowLevelHooksTimeout is unhooked with no notification
    // -- process stays alive, keys just stop being seen). Kept quiet on a
    // single failed attempt (routine and expected to self-correct next
    // tick); only logs if failures persist across
    // REINSTALL_FAILURE_LOG_THRESHOLD consecutive ticks, so a real,
    // ongoing problem still surfaces without every transient blip being
    // noisy.
    private static void PeriodicReinstall()
    {
        if (InstallHook())
        {
            s_consecutiveReinstallFailures = 0;
            return;
        }

        s_consecutiveReinstallFailures++;
        if (s_consecutiveReinstallFailures >= REINSTALL_FAILURE_LOG_THRESHOLD)
        {
            Console.Error.WriteLine(
                "super-router: hook reinstall has failed " + s_consecutiveReinstallFailures +
                " times in a row (Win32 error " + Marshal.GetLastWin32Error() + ") -- router may be inactive.");
        }
    }

    // Returns true iff s_hookHandle is a live, non-null hook handle
    // afterward.
    private static bool InstallHook()
    {
        // Unhook the previous handle first so a still-alive hook does not
        // leak an extra chain entry.
        if (s_hookHandle != IntPtr.Zero)
        {
            UnhookWindowsHookEx(s_hookHandle);
            s_hookHandle = IntPtr.Zero;
        }
        s_hookHandle = SetWindowsHookEx(WH_KEYBOARD_LL, s_hookProc, s_hModule, 0);
        return s_hookHandle != IntPtr.Zero;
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

        // Tab/F4/Esc dispatch to the SAME pattern HandleSuperKey already
        // uses: each handler checks its own mid-translation flag FIRST,
        // before any foreground/modifier gate, and that gate only ever
        // governs the START of a new translation. Fix-round-1 finding
        // (Critical): the previous shape gated ALL THREE behind one
        // 'if (!ForegroundIsMsrdc()) return ...' that ran BEFORE the
        // per-key flag checks. That meant a key-up arriving after focus
        // had already moved away from msrdc.exe returned at that gate
        // and never reached the code that clears the flag -- the exact
        // stuck-modifier bug the Super path was built to avoid, but for
        // Tab/F4/Esc instead: a translation started under msrdc.exe whose
        // up-edge arrived after focus moved away left s_tabTranslating /
        // s_f4Translating / s_escSwallowing stuck true. A stuck true then
        // made the NEXT bare Tab/F4/Esc press anywhere (no modifier held)
        // get swallowed and replayed as F13/F14 -- for F4 specifically,
        // once Task 16 binds ALT,F14 -> killactive, a stuck flag turns an
        // innocuous bare F4 press inside the session into an unexpected
        // window close.
        if (vkCode == VK_TAB)
        {
            return HandleTranslatable(ref s_tabTranslating, isUp, AltIsDown(), VK_F13, s_scanF13, nCode, wParam, lParam);
        }

        if (vkCode == VK_F4)
        {
            return HandleTranslatable(ref s_f4Translating, isUp, AltIsDown(), VK_F14, s_scanF14, nCode, wParam, lParam);
        }

        if (vkCode == VK_ESCAPE)
        {
            return HandleSwallowOnly(ref s_escSwallowing, isUp, CtrlIsDown(), nCode, wParam, lParam);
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
            keybd_event((byte)VK_F24, s_scanF24, 0, IntPtr.Zero);
            return (IntPtr)1;
        }

        bool wasTranslating = isLeft ? s_lwinTranslating : s_rwinTranslating;
        if (wasTranslating)
        {
            if (isLeft) { s_lwinTranslating = false; } else { s_rwinTranslating = false; }
            keybd_event((byte)VK_F24, s_scanF24, KEYEVENTF_KEYUP, IntPtr.Zero);
            return (IntPtr)1;
        }

        // This Super side was never swallowed on the way down (foreground
        // was not msrdc.exe at the time) -- let its own up event through
        // untouched too, symmetrically.
        return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
    }

    // Shared by Tab->F13 and F4->F14: Alt stays physically held throughout
    // (only Tab/F4 itself is ever swallowed), so what's actually delivered
    // downstream is the chord Alt+F13 / Alt+F14, not a bare F13/F14. That
    // is the pinned contract Task 16's Hyprland config binds against
    // (ALT,F13 -> cyclenext; ALT,F14 -> killactive) -- see this script's
    // .DESCRIPTION and README.md.
    private static IntPtr HandleTranslatable(ref bool translating, bool isUp, bool modifierDown, int replacementVk, byte replacementScan, int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (!translating)
        {
            // Same gate as HandleSuperKey: only ever START a translation
            // while the modifier is actually down AND msrdc.exe owns the
            // foreground. Checked here, at the top, before the flag is
            // ever set -- key-up completion below never re-checks either
            // condition.
            if (isUp || !modifierDown || !ForegroundIsMsrdc())
            {
                return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
            }
            translating = true;
            keybd_event((byte)replacementVk, replacementScan, 0, IntPtr.Zero);
            return (IntPtr)1;
        }

        if (isUp)
        {
            translating = false;
            keybd_event((byte)replacementVk, replacementScan, KEYEVENTF_KEYUP, IntPtr.Zero);
            return (IntPtr)1;
        }

        // Auto-repeat while already mid-translation: keep swallowing the
        // original, no need to re-inject another down for it.
        return (IntPtr)1;
    }

    // Ctrl+Esc: swallow only, no replacement key is ever sent. Same
    // flag-before-gate shape as HandleTranslatable, minus the injection.
    private static IntPtr HandleSwallowOnly(ref bool swallowing, bool isUp, bool modifierDown, int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (!swallowing)
        {
            if (isUp || !modifierDown || !ForegroundIsMsrdc())
            {
                return CallNextHookEx(s_hookHandle, nCode, wParam, lParam);
            }
            swallowing = true;
            return (IntPtr)1;
        }

        if (isUp)
        {
            swallowing = false;
        }
        return (IntPtr)1;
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
'@

Add-Type -TypeDefinition $source -ReferencedAssemblies 'System.Windows.Forms' -Language CSharp

[WslDesktopRouter]::Run()
