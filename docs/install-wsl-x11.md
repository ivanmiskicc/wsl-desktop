# Installing the X11 world (the x11shim family) on real WSL2

**This one is a layer on top, not an alternative.** Everything below assumes
you have already finished [`docs/install-wsl.md`](install-wsl.md) and have a
working Hyprland session on WSLg: this family ships no compositor at all. What
it adds is a **rootful Xwayland** — one more Wayland client inside the session
you already have, holding a whole X screen inside a single window — plus a
launcher that starts it and hands it to a session command you name. If
Hyprland is not installed and running, there is nothing here to layer onto.

The third compositor family's walkthrough, for the same machine class as the
other two: real Windows 11 (or Windows 10 21H2+ with WSLg installed by hand),
WSL2, Fedora. Read `docs/install-wsl.md` §0 for the host prerequisites — they
are identical and not repeated here.

This is the only family in the project that **compiles nothing**. There is no
patch series, no `sources.lock`, no build script and no source tree: it runs
your distro's stock Xwayland binary inside the compositor family 1 already
builds. Zero patches on both sides — the sealed Hyprland stack stays at 21
patches and no Xwayland patch exists anywhere in the repo
(`adapters/x11shim/README.md`).

**Status, stated plainly.** Everything below is verified on this project's
parity rig (a headless Weston reproducing WSLg's no-dmabuf, `wl_shm`-only
protocol surface) and cross-checked against the shipped files. **None of it
has been run on a real Windows host with a real WSLg session yet** — the
golden-device pass has not happened. `docs/verification.md` §11 has
the x11shim results in full and §12 the itemized list of what real WSLg still
has to confirm. Two whole categories on this page are unmeasurable here rather
than merely untested: **anything Windows-side**, and **anything involving a
keystroke** — the rig is headless and advertises no `wl_seat` at all, so not a
single key on this page has ever been pressed against this stack.

**Use the Hyprland walkthrough alone if** you only need the odd X11 app. The
Hyprland adapter already ships a working *rootless* Xwayland (patch 0003), and
rootless X11 apps get their own native Hyprland windows, which is the nicer
result for one or two programs. Install this family when you want a whole X11
*world* — an X window manager, its own root window, its own workspaces — inside
one window of your Wayland session.

Everything each step creates — every file, every path, on both sides of the WSL
boundary, including the two the launcher creates and removes at runtime — is
inventoried in [Uninstall](#uninstall-everything-from-this-doc) at the end, with
the rows shared with the other two adapters marked as such. Nothing here starts
anything automatically at login.

## 1. Get Xwayland and the X11 command-line tools

```sh
sudo dnf install xorg-x11-server-Xwayland xorg-x11-xauth xkbcomp xrandr xprop
```

That is the whole step; there is nothing to build. Only the first two are
required — `xorg-x11-server-Xwayland` is the server itself, and `xauth` is what
the launcher uses to write the per-run MIT-MAGIC-COOKIE-1 cookie that keeps the
server access-controlled (this project never passes `-ac`). The other three are
advisory:

- `xkbcomp` — the launcher probes the running server for the Super key's
  mapping with it, and loads `wsl-keymap.xkb` if the compositor did not supply
  one. Without it, that whole step is skipped with a message and Super may not
  work inside the X session.
- `xrandr`, `xprop` — not used by the launcher or the snippet at all; they are
  what the troubleshooting section below asks you to run (the project's own rig
  suite uses them too, but nothing in an install does).

If you followed `docs/install-wsl.md` step 1 you already have Xwayland: it is
in that document's `dnf` list as `xorg-x11-server-Xwayland-devel`'s runtime
sibling, and its "runtime apps you'll also want" paragraph names the runtime
package too.

Version note, measured rather than assumed: this project developed and tested
against **`xorg-x11-server-Xwayland` 24.1.9-1.fc42** (`rpm -q`, Fedora 42).
Every flag the launcher passes is upstream and long-standing, so there is no
pin to match — but 24.1.9 is the only version any of this has run on. On
Debian/Ubuntu the package is `xwayland`; the launcher's own missing-binary
message names both.

## 2. Install the launcher

```sh
mkdir -p ~/.local/bin

cp integration/launcher/xwayland-wsl   ~/.local/bin/xwayland-wsl
cp integration/launcher/wsl-common.sh  ~/.local/bin/wsl-common.sh
chmod +x ~/.local/bin/xwayland-wsl
```

**Install it as `xwayland-wsl`, never as `Xwayland` or `xwayland`.** This is
the third family's version of `docs/traps.md` #1 and #17. The launcher runs
`/usr/bin/Xwayland` by absolute path, so a misnamed copy cannot recurse through
*that* — but it also runs a **session command you name**, from `PATH`, and if
you name it after itself the launcher starts itself over and over instead of
ever reaching a window manager, which looks like a hang rather than a misnamed
install. `refuse_self_exec` in `wsl-common.sh` catches both shapes and exits
with a message; the name is still the first line of defence. Any name that
isn't the X server's works — `xwayland-wsl` is what the rest of these docs
assume.

`wsl-common.sh` is the plumbing all three launchers share. It is *sourced*, so
it needs no `chmod +x`, and it must sit in the same directory as the launcher,
which resolves it relative to its own path and refuses to start with a clear
message if it is missing. This family uses only four things from it — the WSLg
guard, the self-exec guard, the diagnostics and the dry-run contract. It calls
none of the Windows-interop half (no display-mode query, no window-restore
loop), which is why this step has no `.ps1` files in it and no
`~/.local/share/wsl-desktop` directory of its own.

> **These two files are one version-locked set — and copying one of them
> upgrades the *other two* launchers underneath you.** `xwayland-wsl` calls
> `refuse_self_exec`, which was added to `wsl-common.sh` in this release. A new
> `xwayland-wsl` beside an older `wsl-common.sh` fails loudly and immediately
> (`refuse_self_exec: command not found`, exit 127) — that half is not the
> danger. The danger runs the other way: `~/.local/bin/wsl-common.sh` is **one
> file serving all three launchers**, so copying the new one in for this family
> also changes what `~/.local/bin/hyprland` and `~/.local/bin/sway-wsl` source.
> The current `wsl-common.sh` calls `restore-window.ps1` and `winmode.ps1` with
> `-TitlePattern`, a parameter added in this release, and the restore loop runs
> backgrounded with its output discarded — so against a v0.1-era
> `~/.local/share/wsl-desktop/` you get **no error at all**: the compositor
> starts and the WSLg window silently stays minimized (on sway, the `winmode`
> keybinds die too). **If you have either other adapter installed, re-run its
> `.ps1` copy step in the same pass:** `docs/install-wsl.md` steps 5 and 6, or
> `docs/install-wsl-sway.md` step 3 — they copy from the same source files, so
> one pass covers everything. The full set is `~/.local/bin/xwayland-wsl`,
> `~/.local/bin/wsl-common.sh`, `~/.local/bin/hyprland` and/or
> `~/.local/bin/sway-wsl`, and all four files in
> `~/.local/share/wsl-desktop/` (`restore-window.ps1`, `winmode.ps1`,
> `winmode`, `get-display-mode.ps1`).
>
> There is a second locked pair inside this family alone: the window rule in
> `integration/config/x11shim-wsl.conf` (step 3) and the `WINDOW_RULE` constant
> in `xwayland-wsl` are the same string in two files, and the project's own
> tests assert they are byte-identical. Upgrade the launcher and the snippet
> together, and if you edit one by hand, edit both.

## 3. Install the Hyprland config snippet

```sh
cp integration/config/x11shim-wsl.conf ~/.config/hypr/x11shim-wsl.conf
```

Then add one line to your own `~/.config/hypr/hyprland.conf` — the same file
`docs/install-wsl.md` step 8 already had you add a `source =` line to:

```
source = ~/.config/hypr/x11shim-wsl.conf
```

A **second, separate** snippet, included on purpose, and deliberately not
folded into `hyprland-wsl.conf`. Folding it in would hand every Hyprland-adapter
user machinery for an X server they never asked for. Order does not matter
here: unlike the sway path, this snippet sets one window rule and no `monitor`
or `output` directive, so there is nothing in it for a later line to override.

What the file contains is **one active line** — 270 lines of file, one line of
configuration:

```
windowrule = match:class ^(org\.freedesktop\.Xwayland)$, fullscreen 1
```

That rule fullscreens the rootful server's single toplevel, which matters more
than it sounds. The launcher starts the server with `-geometry WxH` rather than
`-fullscreen`, so the X screen inside resizes *for real* on every
`xdg_toplevel.configure` — whatever size Hyprland gives the window is the size
your X11 apps see, at 1:1, with nothing scaled in between. Fullscreening the
toplevel therefore makes the X screen exactly your monitor's logical size.
Measured on the rig, same session, with and without the file included: 598x318
at 21,21 with no rule, 640x360 at 0,0 with it — 640x360 being exactly that
rig's logical output (1280x720 at scale 2). The no-rule case works perfectly
well; it is just a strange shape to run a whole X11 desktop in.

Everything else in the file is comments and two **commented-out** blocks, both
of which are decisions rather than defaults, and both explained at length in
the file itself:

- an `exec-once` line, for starting the X session with the compositor. It ships
  commented because nothing this project ships starts itself.
- an `xwayland { enabled = false }` block, which turns Hyprland's *own* rootless
  Xwayland off and gives you a single X11 world instead of two. Worth reading
  before uncommenting: it takes effect at the next Hyprland start, not on
  reload, and it is a preference rather than a requirement — nothing in this
  family needs it. Keep it multi-line if you do uncomment it (`docs/traps.md`
  #3: hyprlang silently ignores a one-line `block { key = val }`).

The snippet sets no colors, fonts, gaps, borders, bars, wallpaper, animations
or layout, and replaces nothing you had —
`docs/discussions/convenience-vs-freedom.md`, decided position #4, the same rule
both other config packs follow.

## 4. Choose and install a window manager — we ship none

This project ships **no window manager, no desktop environment and no X11
rice**, permanently (position #4 again). An X server with no window manager
running in it is a real, working X server, but nothing will have a title bar,
nothing can be moved or resized, and new windows will stack at the top left. So
pick one and install it yourself:

```sh
sudo dnf install i3        # or: openbox, icewm, fluxbox, xfce4-session, ...
```

Then either pass it as the launcher's argument (`xwayland-wsl i3`) or set
`WSLDESK_X11_SESSION=i3` in the environment you launch from. With neither, the
server comes up bare and the launcher prints the exact `DISPLAY=` /
`XAUTHORITY=` line to run things against it by hand.

### The three routed keys, and why binding them is your job

`integration/windows/super-router.ps1` (installed on the Windows side by
`docs/install-wsl.md` step 7, and shared verbatim by all three families)
translates keys that WSLg's RDP client would otherwise eat, and delivers them
into **whatever has focus**. When the focused window is the rootful X server,
they go straight through to the X world:

| What you press | What actually arrives | Handled by |
|---|---|---|
| Super | keycode `FK24`, mapped to `Super_L`/Mod4 by `wsl-keymap.xkb` | your WM's `Mod4` binds |
| Alt+Tab | `Alt`+`F13` (the chord, never a bare `F13`) | your WM |
| Alt+F4 | `Alt`+`F14` (the chord, never a bare `F14`) | your WM |

Your **Hyprland** binds are matched by Hyprland before the key is forwarded to
any client, so the window-mode binds below keep working while the X window is
focused. Your **X** binds are the WM's, and this project binds nothing on that
side. Ready-to-paste examples for two common ones:

**i3** (`~/.config/i3/config`):

```
set $mod Mod4

# The routed Alt+Tab / Alt+F4 chords. Alt is Mod1.
bindsym Mod1+F13 focus right
bindsym Mod1+F14 kill
```

**openbox** (`~/.config/openbox/rc.xml`, inside `<keyboard>`):

```xml
<keybind key="A-F13">
  <action name="NextWindow"/>
</keybind>
<keybind key="A-F14">
  <action name="Close"/>
</keybind>
```

Two honest notes on those six lines. First, **they have never been run.** No
window manager exists on the machine this project was developed on — no i3, no
openbox, no `xterm`, and no way to install one — so these are written from each
project's own documentation and from the keysyms this repo's keymap
demonstrably produces, not from a session anyone drove. Check them against your
WM's own docs before assuming a typo here is a bug in the router. Second,
`focus right` is deliberately conservative: current i3 does document a
`focus next|prev [sibling]` (and it is what this project's own sway snippet
binds on that family), but the release it arrived in is not something these
docs have pinned, whereas `focus right` works on every version. Either way a
true most-recently-used Alt+Tab stack is not something either WM does natively.

Whatever you pick, the keys reach it only if the Windows companion is running.
Without `super-router.ps1`, Super is dead in the X session for exactly the same
reason it is dead in the Wayland one: msrdc.exe swallows the physical key
before anything Linux-side sees a scancode.

## 5. First run

Do a dry run first. `WSLDESK_DRY_RUN=1` makes the launcher print every variable
it would export and every side effect it would perform, then exit 0 having done
none of them. The *decisions* are still made for real — the free-display scan
reads `/proc/net/unix` and lists `/tmp/.X11-unix`, because a dry run that
guessed a display number would be announcing an argv the real run would not use:

```
$ WSLDESK_DRY_RUN=1 xwayland-wsl i3
[xwayland-wsl] display scan: :0 taken (abstract-socket), :1 free — taking :1 (probed abstract sockets in /proc/net/unix, socket files in /tmp/.X11-unix, and lock files in /tmp)
[xwayland-wsl] your session's own X11 is untouched: DISPLAY=:0 still points where it did, and its server keeps serving the X11 apps already using it. Only the session command started here sees DISPLAY=:1.
ACTION write a 0600 MIT-MAGIC-COOKIE-1 cookie for :1 to /run/user/1000/wsl-desktop-x11shim-754067.auth (xauth), and remove it on exit
ACTION hyprctl -i <your instance signature> keyword windowrule match:class ^(org\.freedesktop\.Xwayland)$, fullscreen 1
ACTION spawn /usr/bin/Xwayland :1 -displayfd 1 -shm -noreset -geometry 1280x720 -auth /run/user/1000/wsl-desktop-x11shim-754067.auth
ACTION wait up to 10s for it to report :1 back on -displayfd, then assert /tmp/.X11-unix/X1 is held by our own pid
EXPORT DISPLAY=:1
EXPORT XAUTHORITY=/run/user/1000/wsl-desktop-x11shim-754067.auth
[xwayland-wsl] note: GTK/Qt apps in this session may still prefer Wayland over the X server on :1. Per app, GDK_BACKEND=x11 / QT_QPA_PLATFORM=xcb keeps them inside it.
ACTION probe :1 for <FK24> -> Super_L (xkbcomp -xkb), and load /home/you/.config/hypr/wsl-keymap.xkb into it with xkbcomp only if that mapping is missing
ACTION run the session command as a supervised child: i3
ACTION when it exits: TERM the identity-checked X server (exe realpath + our own -auth /run/user/1000/wsl-desktop-x11shim-754067.auth + no -rootless), remove /run/user/1000/wsl-desktop-x11shim-754067.auth
```

Three lines there are worth reading twice.

**The scan, and what it refuses to do.** The obvious implementation — hand
Xwayland `-displayfd` and let it choose — silently *steals* the display number
your session's existing X server is on. That is measured, not theorised: a
rootful Xwayland writes no `/tmp/.X<N>-lock` and consults nobody else's, and
Xtrans unlinks an existing pathname socket before binding its own, so the
previous server keeps listening on a socket no client can reach by name any
more (`docs/traps.md` #18). So the launcher scans for a genuinely free number,
passes it explicitly, and asserts after startup that the socket really is ours.
Your session's own X11 keeps working, which is the whole point.

**`-shm`, and no `-rootful`.** `-shm` is upstream Xwayland's software-buffer
path, and it is here for the same reason patch 0003 puts it on Hyprland's own
rootless Xwayland: on WSLg the main device is vgem, and glamor dies on the
first `wl_surface.attach` against it. There is no `-rootful` flag to go with it
— rootful is simply the *absence* of `-rootless`, and `Xwayland -rootful` exits
1 with `Unrecognized option` (`docs/traps.md` #23).

**The cookie.** One 0600 file per run under `$XDG_RUNTIME_DIR`, one entry for
the display, removed when the launcher exits. It is one of exactly two files
the launcher creates; the other is a scratch `wsl-desktop-x11shim-<pid>.displayfd`
beside it, which is where the server writes the display number back on
`-displayfd`. Both are removed on the same exit path, and both are in the
uninstall inventory.

Then, for real, from a WSL shell inside your running Hyprland session:

```sh
xwayland-wsl i3
```

A new window should appear inside your Hyprland session, go fullscreen (that is
step 3's rule, applied when the window is mapped), and contain your window
manager's root. `DISPLAY` and `XAUTHORITY` are exported to that session command
and to everything it starts — and to nothing else. Your Wayland apps, and any
X11 apps already running on Hyprland's rootless Xwayland, are untouched.

When the session command exits, the launcher stops the X server it started —
identity-checked first, so it never signals a process it cannot prove is its
own — and removes the cookie. Nothing it made outlives it.

## 6. GPU for the X11 apps inside

Read `docs/hardware-support.md` first if you have not; all three of its
guarantees apply here unchanged.

The X server's **own** presentation is CPU-side by construction, because of the
`-shm` above. That is a per-frame copy of one window and it is *not* what
decides whether your X11 apps are accelerated. Your **apps** inherit whatever
the Hyprland launcher exported into the session: on a box where GPU
auto-detection succeeded, that is `GALLIUM_DRIVER=d3d12`, so GL apps inside the
nested screen take the d3d12 path — the "helps, but causes instability" path,
and on Intel Arc / Xe a known-broken one that renders black at a full frame
rate.

The escape is Mesa's own, and it is **not** the one-variable form you would
expect:

```sh
env -u GALLIUM_DRIVER -u MESA_LOADER_DRIVER_OVERRIDE LIBGL_ALWAYS_SOFTWARE=1 <your app>
```

Adding `LIBGL_ALWAYS_SOFTWARE=1` to a session that pins a driver does not
compose — `docs/traps.md` #21 has the mechanism and the measurements. Strip the
pins as well as setting the escape.

**What to expect on a real WSL box**, stated as an expectation rather than
something measured here: over there `/dev/dxg` exists, so the inherited
`GALLIUM_DRIVER=d3d12` *loads*. You will most likely see no error at all — you
will get an accelerated context, which on Intel Arc/Xe is exactly the one that
renders black at a healthy frame rate. Do not go looking for a failure message;
assume the pin won, and strip it.

And the good news, rig-scoped and hedged as it has to be: **the nested X11 world
can be GPU-accelerated.** `-shm` constrains how the *server's own window*
reaches the compositor, not what apps inside it render with. On this project's
rig, `GALLIUM_DRIVER=zink` inside the `-shm` rootful server produced a real
hardware context (`zink Vulkan 1.4`, AMD Radeon 780M via RADV). That is one
box, one driver stack, and emphatically not WSLg — but it settles the
architectural question, which is that the software presentation path is not a
ceiling on your applications.

The launcher forces nothing either way: no vendor detection, no override in our
code (guarantee 2). If you want the whole nested session on the software floor,
set it once in the environment you start the launcher from, or in your window
manager's own startup, and everything inside inherits it.

## 7. Troubleshooting

**The launcher refuses to start: "no free X display number in :0-:32".** Every
number in the scan range has a socket or a lock. Almost always leftovers rather
than 33 live servers — `ls -l /tmp/.X11-unix/` and `ls -l /tmp/.X*-lock`, and
check which of those actually have a live process behind them
(`grep X11-unix /proc/net/unix`). The launcher refuses rather than guessing, on
purpose: taking a number another server is still serving is this family's
silent-wrong-answer failure mode.

**"...is not readable, so the abstract-socket probe cannot run."** The launcher
could not read `/proc/net/unix`, which is the only reliable way to distinguish
a live X server from a leftover socket file, so it refused. That file is
world-readable on every normal system; if it is not on yours, something in the
distro image restricted it.

**The X screen is a strange size, or does not fill the window.** The window rule
from step 3 is not being applied. `hyprctl clients` and look for the toplevel
with class `org.freedesktop.Xwayland`: if it is not `fullscreen: 2`, check the
`source =` line is actually in your `hyprland.conf` and that
`hyprctl configerrors` is empty.

**`hyprctl configerrors` is how you check a Hyprland config, not the log.**
`docs/traps.md` #20 — Hyprland does not log config errors at all, so grepping
its log for them is vacuously green forever. And `hyprctl keyword` answers a
*rejected* keyword at **exit 0**, so a script checking `$?` sees success for a
rule the compositor threw away. Read the answer text.

**Super does nothing inside the X session, but works in Hyprland.** The keymap
did not reach the X server and the launcher could not load it either. It prints
which of the two happened. The file it looks for is
`~/.config/hypr/wsl-keymap.xkb`, installed by `docs/install-wsl.md` step 8 —
this family deliberately does not ship a second copy. Confirm what the server
actually has:

```sh
# from inside the session the launcher started, where $DISPLAY is its server
xkbcomp -xkb "$DISPLAY" - | grep -cE 'key[[:space:]]+<FK24>.*Super_L'
```

Run it in the session the launcher started, not in the shell you started the
launcher *from*: `$DISPLAY` there is still your Wayland session's own rootless
Xwayland, which is a different server with a different keymap. The number is
whatever the launcher took — it is printed on the `EXPORT DISPLAY=` line and it
is rarely `:1` if something else already holds that number.

That is the launcher's own probe, and the pattern matters: a bare `grep FK24`
answers 2 on a server that has no such mapping at all, because `<FK24> = 202;`
and its `<I202>` alias are in every stock keycode table. What you want is the
`key <FK24> { [ Super_L ] };` line, and only the keymap this project ships puts
one there. 1 means the mapping is in; 0 means Super will do nothing.

**Nothing at all is bound inside the X session**, including keys the router is
not involved in. You have no window manager running — see step 4. A bare X
server binds nothing by design.

**An X11 app opens as a native Hyprland window instead of appearing inside the
X screen.** It found Hyprland's own *rootless* Xwayland rather than ours. Both
exist by default, and that is deliberate. Ours is only ever on the `DISPLAY`
the launcher exported to its session command; anything started from a different
shell will use the session's original `DISPLAY`. Start it from inside the
nested session, or point it explicitly at the display the launcher named.

**GTK/Qt apps started inside the X session still come up as Wayland windows.**
Toolkits prefer Wayland when `WAYLAND_DISPLAY` is set, which it still is inside
the nested session. Per app: `GDK_BACKEND=x11`, `QT_QPA_PLATFORM=xcb`. The
launcher prints this note on every run rather than unsetting `WAYLAND_DISPLAY`
for you, which would break Wayland-native apps you deliberately started in
there.

**`xlsclients` prints nothing though apps are clearly connected.** Not a
connectivity problem — `xlsclients` only lists windows carrying `WM_STATE`,
which a *window manager* sets. With no WM running it answers empty while
clients are perfectly happy (`docs/traps.md` #19). Use `xprop -root` or
`xprop -name <title>` instead.

**Everything not specific to this family** — WSL's DNS proxy dying,
`find -newermt` through `/mnt/c`, `pgrep -f` matching itself, links opening in
the Windows browser, greyscale font rendering — is in `docs/install-wsl.md` §10
and `docs/traps.md`, and applies here unchanged.

## 8. Daily driving: the five keys

The keys that matter once it is all running. The first three drive the
**Windows** window that your whole Linux session lives in; the last two are
routed through into whatever has focus.

| Key | What it does | Where it is bound |
|---|---|---|
| **Super+F9** | minimize the WSLg window back to Windows | `hyprland-wsl.conf` → `winmode minimize` |
| **Super+F11** | borderless fullscreen over the taskbar | `hyprland-wsl.conf` → `winmode fullscreen` |
| **Super+Shift+F11** | back to a normal window | `hyprland-wsl.conf` → `winmode windowed` |
| **Alt+Tab** | arrives as `Alt+F13` — cycles windows | Hyprland: `cyclenext`. Inside the X screen: your WM (step 4) |
| **Alt+F4** | arrives as `Alt+F14` — closes the window | Hyprland: `killactive`. Inside the X screen: your WM (step 4) |

**Super+Shift+F11 is the one to remember**, and the reason is structural:
borderless fullscreen removes the title bar, so from the Linux side that bind is
your only way back out of it.

All five are Hyprland-family binds you already have from
`docs/install-wsl.md` — this family adds none of its own and rebinds nothing.
Super itself only exists because `super-router.ps1` turns the physical key into
F24 and `wsl-keymap.xkb` turns F24 back into `Super_L`; if all five are dead,
the Windows companion is what to check first.

## What is shared with the other two installs

| Component | Shared? |
|---|---|
| The whole Hyprland adapter | **Prerequisite** — this family is a layer on top of it, not a peer |
| Windows companion (`super-router.ps1`, autostart, `powercfg`) | Shared, identical — `integration/windows/README.md` |
| `wsl-keymap.xkb` | Shared file; this family reads the Hyprland adapter's copy at `~/.config/hypr/wsl-keymap.xkb` and installs none of its own |
| `wsl-common.sh` | Shared file, one copy per launcher directory — see step 2's blockquote |
| `WSLDESK_HOME` (`.ps1` helpers + `winmode` wrapper) | Shared directory, and **not used by this launcher at all** — it is here only because `wsl-common.sh` is |
| Launcher | Separate: `~/.local/bin/xwayland-wsl` |
| Config snippet | Separate: `~/.config/hypr/x11shim-wsl.conf`, a second `source =` line beside the Hyprland adapter's |
| `vgem`, `video` group, `/tmp/.X11-unix` convergence | Inherited from the Hyprland adapter — its launcher has already run by the time this one starts, and this one converges nothing: it *reads* `/tmp/.X11-unix` to find a free display number, its X server binds one socket there, and on exit it unlinks that one socket if the server left it behind (never anybody else's — see the Uninstall table) |
| Windows window restore / `winmode` / display-mode query | Inherited: there is still exactly one WSLg host window, because our X server is a Hyprland client and not a second WSLg-presented window |

## Uninstall (everything from this doc)

Reverses each step above, in the same order. Skip rows for steps you didn't do.
Three of the rows are runtime paths rather than installed files — the two the
launcher creates and removes on its own exit path, and the X socket the server
creates. They are listed so the inventory is complete, not because you normally
have to do anything about them.

| What | Where exactly | From step |
|---|---|---|
| `xorg-x11-server-Xwayland`, `xorg-x11-xauth`, `xkbcomp`, `xrandr`, `xprop` | system packages — `sudo dnf remove ...`; **`xorg-x11-server-Xwayland` is shared**: the Hyprland adapter's own rootless Xwayland needs it, so keep it if that adapter stays | 1 |
| `~/.local/bin/xwayland-wsl` | your `PATH` dir (x11shim-specific, safe to remove) | 2 |
| `~/.local/bin/wsl-common.sh` | your `PATH` dir — **shared with both other launchers**: keep it if either is still installed | 2 |
| `~/.config/hypr/x11shim-wsl.conf` | your Hyprland config dir (x11shim-specific, safe to remove) | 3 |
| The `source = ~/.config/hypr/x11shim-wsl.conf` line | inside `~/.config/hypr/hyprland.conf` (your own file, your own edit) | 3 |
| Your window manager (`i3`, `openbox`, ...) | system packages — yours, not ours; we never installed it for you | 4 |
| Your WM's own config (`~/.config/i3/config`, `~/.config/openbox/rc.xml`, ...) | your own files, your own edits — including the two routed binds from step 4 | 4 |
| `WSLDESK_X11_SESSION` / `WSLDESK_X11_GEOMETRY` exports, if you added any | your shell rc (your own edit) | 4, 5 |
| The per-run auth cookie: `$XDG_RUNTIME_DIR/wsl-desktop-x11shim-<pid>.auth` | e.g. `/run/user/1000/` — **removed by the launcher on exit**; a stray one means a launcher was killed hard | 5 |
| The per-run displayfd scratch file: `$XDG_RUNTIME_DIR/wsl-desktop-x11shim-<pid>.displayfd` | same directory, same exit path — it holds the display number the server reported back, and is the only other file the launcher creates | 5 |
| The X socket: `/tmp/.X11-unix/X<N>` (and its abstract twin `@/tmp/.X11-unix/X<N>`) | **removed by the X server on exit**; the abstract one is kernel-side and disappears with the process. The launcher's own exit path is the backstop for the pathname one, and only removes it if nothing is bound to it *and* we own it. A socket left behind by a hard-killed launcher is not swept by a later run — it simply makes that display number look taken to the next scan, which is why the numbers walk upward until you remove it | 5 |
| The Hyprland adapter itself | not this document's — `docs/install-wsl.md`'s own uninstall table | — |
| Windows companion (`super-router.ps1`, autostart entry) | Windows side, **shared with both other families** — `integration/windows/README.md` has its own uninstall | — |

```sh
# 2 (drop wsl-common.sh if you keep either other launcher)
rm -f ~/.local/bin/xwayland-wsl ~/.local/bin/wsl-common.sh

# 3
rm -f ~/.config/hypr/x11shim-wsl.conf
# ...and remove the `source = ...x11shim-wsl.conf` line from your own
#    hyprland.conf by hand.

# 5: only if a launcher was killed hard and left something behind
ls -l "${XDG_RUNTIME_DIR}"/wsl-desktop-x11shim-*   # .auth + .displayfd; rm the stale ones
ls -l /tmp/.X11-unix/                              # a stray X<N> of ours blocks that number
```

Nothing in this document installs a systemd unit, a service, an autostart entry
or anything else resident, on either side of the WSL boundary. There is no
Windows-side row of its own: the only Windows component involved is the
companion the Hyprland adapter already installed, shared verbatim.
