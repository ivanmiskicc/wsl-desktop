# wsl-desktop

Real Wayland compositors inside WSL2 — no VM, no nested window. Four families: Hyprland with tiling, blur and animations, sway (the wlroots family) running stock and unpatched, a whole X11 world in a rootful Xwayland nested inside the Hyprland session, and stock KWin running standalone — three of the four shipping no compositor patches at all, all of them fullscreen over the taskbar, sharing one clipboard, one filesystem, one keyboard with Windows.

## The four families

| Family | What it ships | Rendering | Compositor patches | Rig result | Next |
|---|---|---|---|---|---|
| **aquamarine / Hyprland** — v0.1 | patched aquamarine + Hyprland built from source, launcher, config snippet, Windows companion — [`docs/install-wsl.md`](docs/install-wsl.md) | GPU (`d3d12` on a vgem node), `llvmpipe` floor | 21 (17 aquamarine + 4 Hyprland) | 15 PASS + 1 XFAIL, `docs/verification.md` §1 | the golden-device pass on real Windows |
| **wlroots / sway** — v1 | *unpatched* upstream sway + wlroots — your distro's package or the pinned pair from source — launcher, config snippet, same Windows companion — [`docs/install-wsl-sway.md`](docs/install-wsl-sway.md) | CPU (`pixman`); no DRM node, no vgem, no `video` group | **0** | 16 PASS + 1 XFAIL, `docs/verification.md` §9 | GPU + Xwayland `-shm` (a ~3–5 commit wlroots series) = v2 |
| **x11shim / rootful Xwayland** — v1 | a whole X11 world *inside* the Hyprland session: your distro's stock Xwayland, a session launcher, a config snippet — no compositor, nothing compiled, **a layer on top of the first family rather than an alternative to it** — [`docs/install-wsl-x11.md`](docs/install-wsl-x11.md) | CPU for the X server's own presentation (`-shm`); apps inside inherit the session's GPU | **0** compositor patches **and 0 Xwayland patches** | 22 PASS + 1 XFAIL, `docs/verification.md` §11 | glamor / GPU for the X server itself = v2 |
| **KWin** — v1 | *unpatched* stock `kwin_wayland` from your distro's `kwin` package, standalone (a window manager plus the session command you name — **not** the Plasma desktop, which is deferred), a launcher, a cascaded KConfig directory, an XKB layout + rules pair — nothing compiled — [`docs/install-wsl-kwin.md`](docs/install-wsl-kwin.md) | CPU (KWin's own QPainter path over `wl_shm`); no DRM node, no vgem, no `video` group | **0** compositor patches **and 0 Xwayland patches** | 28 PASS + 0 XFAIL, `docs/verification.md` §13 | GPU (a ~3-commit KWin series) + Xwayland `-shm` (1 commit) = v2; full Plasma = its own plan |

All four rows say **rig result**, and that is the whole claim: a headless
Weston rig reproducing WSLg's protocol surface (no dmabuf, `wl_shm`-only
presentation), not a real Windows host. No family has had its
golden-device pass yet. The sway family in particular is verified against
the pinned sway 1.12 / wlroots 0.20.2 pair built from source; the stock
distro-package path is checked only as far as configuration validating
cleanly (`docs/install-wsl-sway.md` step 1a). The x11shim and KWin families
carry one extra structural limit worth naming here: the rig advertises no
`wl_seat` at all, and the nested host the KWin family needs advertises one with
`capabilities(0)`, so **no keystroke in either family has ever been exercised**
— what is proven for KWin is the keymap it serves its clients, not the
keypress. See `docs/verification.md` §12 and §14.

## The five keys

Once a session is up, these are what you actually press. The first three drive
the **Windows** window your whole Linux desktop lives in; the last two are
routed through into it. They are the same five on all four families.

| Key | What it does |
|---|---|
| **Super+F9** | minimize the WSLg window back to Windows |
| **Super+F11** | borderless fullscreen over the taskbar |
| **Super+Shift+F11** | back to a normal window — **the only way out of fullscreen from the Linux side**, since fullscreen removes the title bar |
| **Alt+Tab** | routed in as `Alt+F13` (Hyprland `cyclenext` / sway `focus next`); inside an x11shim or KWin session, whatever you bind that chord to |
| **Alt+F4** | routed in as `Alt+F14` (Hyprland `killactive` / sway `kill`); inside an x11shim or KWin session, whatever you bind that chord to |

**Who binds them differs by family, and the two families that ship no config of
their own bind nothing.** The Hyprland and sway snippets carry all five binds.
The x11shim family binds none inside the X screen — that is your window
manager's job (`docs/install-wsl-x11.md` step 4) — and the KWin family binds
none at all: the keys arrive correctly, pointing KWin's own *Walk Through
Windows* and *Window Close* at the two chords is two lines you add, and the
first three are `winmode` commands you run
([`docs/install-wsl-kwin.md`](docs/install-wsl-kwin.md) §11).

Super works at all only because `super-router.ps1` turns the physical key into
F24 on the Windows side and something on this side turns F24 back into
`Super_L` — `wsl-keymap.xkb` on the first three families, an XKB layout
component on the KWin family, which has no "load this keymap file" setting at
all. If every one of these is dead, the Windows companion is the first thing to
check.

## Status

v0.1 is feature-complete and rig-verified, pending one thing: a
manual pass on a real Windows PC. It was re-derived clean-room from a
proven implementation — public upstream sources plus this project's own
spec text, no code carried over from the original private build — and
everything that CAN be exercised without real WSLg (a headless Weston rig
reproducing WSLg's exact protocol constraints: no dmabuf, wl_shm-only
presentation) has been: 21 compositor patches across aquamarine and
Hyprland, a 16-check end-to-end battery, the launcher, and the Windows
companion scripts (syntax- and compile-verified, since this dev
environment has no Windows box). `docs/verification.md` is the full
accounting — measured numbers, the unpatched-vs-patched baseline this all
sits on, and §6's explicit list of what genuinely needs real hardware
(RAIL window behavior, vgem's specific quirks, real refresh-rate timing,
and a few others) and can't be claimed done until that pass happens.

The clipboard bridge and screenshot tooling (`hyprshot`) are **not** part
of v0.1 — deferred pending the open question in
[Design stance](#design-stance), see `docs/roadmap.md`.

The wlroots/sway adapter (v1) is the second family, and it is a different
kind of thing: pure integration, zero compositor patches. wlroots' nested
Wayland backend already presents through `wl_shm` with the pixman CPU
renderer against a dmabuf-less host, which the rig confirmed empirically
with a stock, unpatched build — so what this project adds there is a
launcher, a config snippet and rig coverage, and a distro's own `sway`
package is a supported way to get the compositor. It is CPU-rendered and
ships with XWayland disabled; both are v2 work, not oversights
(`adapters/wlroots/README.md` sizes the patch series). Same caveat as
above applies twice over: rig-verified, not yet WSLg-verified.

The x11shim adapter (v1) is the third, and it goes one step further again:
it is the first family that **compiles nothing at all**. No patch series, no
pinned sources, no build script — it runs your distro's stock Xwayland as one
more Wayland client inside the *already-patched* Hyprland session, forced onto
Xwayland's own upstream `-shm` path, and hands the resulting X screen to a
session command you name. Zero patches on both sides: the sealed Hyprland count
stays at 21 and no Xwayland patch exists. It ships no window manager, no
desktop environment and no X11 rice — that is yours to bring
(`adapters/x11shim/README.md`).

The KWin adapter (v1) is the fourth, and it is the second family to ship a
stock, unpatched compositor straight from a distro package. KWin's nested
Wayland backend offers OpenGL only when the host advertises dmabuf and
otherwise falls through to its own QPainter/`wl_shm` path — the same property
family 2 relies on in wlroots, reached independently — so unlike sway there is
nothing even to select: the launcher exports no compositor environment variable
at all. What ships is a launcher, a cascaded KConfig directory, an XKB layout
component and rig coverage. It is **standalone `kwin_wayland`** — a window
manager plus the session command you name, the KWin equivalent of bare sway —
and **not** the Plasma desktop: `plasmashell` today comes up through a systemd
*user* unit graph, which inside WSL means changing PID 1 for the whole distro,
so full Plasma is deferred with the one experiment that would settle it written
down (`adapters/kwin/README.md`). Xwayland is off in v1, for family 2's reason.

```
Windows / DWM
  └─ WSLg's Weston (RAIL, RDP transport)   ← ships with WSL, unmodified
      ├─ Hyprland                          ← presents via wl_shm, NO nested compositor
      │   ├─ apps (Wayland native + rootless XWayland)
      │   └─ rootful Xwayland (-shm)       ← x11shim: one window, a whole X screen inside
      │       └─ your window manager + its X11 apps
      └─ kwin_wayland (QPainter/wl_shm)    ← KWin: stock, unpatched, standalone
          └─ the session command you name
```

## How it works

Four families, one insight, three of them needing no patch to use it. The
short version: **a compositor that can present through `wl_shm` when the host
offers no dmabuf already runs on WSLg**, and the only question per family is
whether it can do that unmodified. aquamarine could not (21 patches), wlroots
could with one env var, Xwayland could with one upstream flag, and KWin does it
by itself with no flag at all.

Three key insights make the **Hyprland/aquamarine** family possible:

1. WSLg advertises wl_compositor/wl_shm/wl_seat/xdg_wm_base but NO zwp_linux_dmabuf_v1; upstream aquamarine's Wayland backend hard-requires dmabuf; the fix is teaching aquamarine to present through wl_shm, not a middleman compositor.
2. WSL's kernel ships CONFIG_DRM_VGEM=m; `modprobe vgem` gives /dev/dri/card0, the DRM node aquamarine's allocator needs; dumb buffers work only on the primary node.
3. /dev/dxg is not DRM and never will be the allocator, but Mesa's d3d12 gallium driver can be the renderer — allocator + renderer must be the same driver or buffer import fails; vgem stays the device, d3d12 becomes the driver on it.

All three are aquamarine-specific, and so is the performance figure below. The **wlroots/sway** family gets there by a different route and needs none of them: wlroots' nested Wayland backend already presents through wl_shm when the host offers no dmabuf, and its pixman renderer draws on the CPU, so it needs no DRM node, no vgem, and **no patches at all** — the adapter is a launcher, a config snippet and rig coverage. What it does not have yet is GPU rendering or Xwayland; both are v2, and `adapters/wlroots/README.md` sizes the patch series for each.

The **KWin** family needs none of the three either, and needs one thing less
than sway does. KWin's `supportedCompositors()` offers `OpenGLCompositing` only
when the host advertises `zwp_linux_dmabuf_v1` and otherwise falls back to
`QPainterCompositing`, a complete software path that allocates through
`ShmGraphicsBufferAllocator` and presents via `wl_shm` — so the selection sway
makes with `WLR_RENDERER=pixman` happens on its own, and the launcher exports
no compositor variable of any kind. What that family adds instead is the
plumbing KWin's own shape demands: it has no `source`/`include` directive, so
the config is a **cascaded KConfig directory** the launcher prepends to
`XDG_CONFIG_DIRS` (your own `kwinrc` overrides it, and is never read or
written); it has no "load a keymap file" setting, so the Super key arrives as
an XKB layout component in your own include path and the two routed chords as
an XKB *option* the launcher requests through the environment, because KWin
ignores keyboard options set in its config file; and its binary carries
`cap_sys_nice`, which makes `/proc/<pid>/exe` unreadable and would have made
the other three families' identity check report a live compositor as dead
(`docs/traps.md` #27).

The **x11shim** family reuses insight 1 one layer down. Xwayland's glamor backend negotiates a render device over `wl_drm` or `zwp_linux_dmabuf_v1` and has no fallback when neither yields one, so against WSLg's vgem main device it initializes and then dies on the first `wl_surface.attach` — the same wall the Hyprland patch series hit, with the same escape available: Xwayland's own upstream `-shm` flag, which is why this family needs no patch of its own. Two further things fall out of running *nested* rather than beside WSLg, and both are why the adapter is so small. There is still exactly one WSLg host window, so the Super-key router, `winmode`, host display-mode probing, vgem setup and the `/tmp/.X11-unix` converger are all inherited from family 1 instead of re-solved. And the X server is a client, so it can be shaped by an ordinary window rule rather than by owning the display: it starts with `-geometry` and the X screen inside it resizes for real on every configure, at 1:1, which the shipped one-line snippet turns into "exactly your monitor". The launcher deliberately does **not** take the display number the session already uses — it scans for a free one, because the obvious implementation silently steals the session's own X server (`docs/traps.md` #18).

Hyprland discussion #4333 considered a real, non-nested compositor on WSLg impossible; this stack runs one on the parity rig. An earlier private build reached 119 Hz and a 2.05x GPU speedup in es2gears (57.9 vs 28.4 FPS, effects on, Hyprland path); those numbers have not been re-measured for this repository yet. The GNOME-nested gist and the tdcosta100 XWayland-as-Xorg gist take a different approach: nesting, or Xwayland as the X server. jordankoehn/sway-wsl2 is the exception worth naming properly: it is real, still-maintained, zero-patch prior art in the family this project's second adapter now also ships, and it ships a clipboard sync this project has deferred. It runs Sway nested in a window and remaps Super through PowerToys, where this adapter drives the WSLg host window into borderless fullscreen and captures Super at the Windows message loop — `adapters/wlroots/README.md` credits and differentiates it in full.

## Quickstart

Full walkthrough, including every `dnf` package, the vgem/video-group
dance, and a troubleshooting section: **[`docs/install-wsl.md`](docs/install-wsl.md)**.
The short version, once the prerequisites in that doc are met:

```sh
git clone <this-repo-url> && cd wsl-desktop
source adapters/hyprland/scripts/env.sh
adapters/hyprland/scripts/fetch-sources.sh
adapters/hyprland/scripts/bootstrap-deps.sh
adapters/hyprland/scripts/build-stack.sh
# ...then install-wsl.md's remaining steps (launcher, Windows companion, config) — it's not skippable.
```

For sway, the short version is genuinely short — nothing to patch, so the
compositor can come from your distro:

```sh
sudo dnf install sway
# ...then docs/install-wsl-sway.md's steps 3-5 (launcher, Windows companion, config).
```

For the X11 world, there is nothing to build either — but it layers on top of a
working Hyprland install rather than replacing it, so do that one first:

```sh
sudo dnf install xorg-x11-server-Xwayland xorg-x11-xauth i3   # or your own WM
# ...then docs/install-wsl-x11.md's steps 2-4 (launcher, config snippet, WM binds).
```

For KWin, nothing to build either, and it stands on its own rather than
layering — one package, and note the name is `kwin`, not `kwin-wayland`:

```sh
sudo dnf install kwin konsole   # or your own terminal; we ship no session command
# ...then docs/install-wsl-kwin.md's steps 2-5 (launcher, Windows companion,
#    the cascaded config directory, the two keymap files).
```

## Repository layout

| Path | Purpose |
| --- | --- |
| `docs/` | Architecture, traps, roadmap, upstream version pins, install walkthrough, verification results |
| `docs/discussions/` | Open design questions not yet settled (see [Design stance](#design-stance)) |
| `integration/launcher/` | The launcher that brings up the compositor inside WSL |
| `integration/bridge/` | Clipboard bridge — **not yet implemented**, deferred (see [Design stance](#design-stance)) |
| `integration/windows/` | The Windows companion: `super-router.ps1` (keyboard routing), `winmode.ps1` + the `winmode` bash wrapper (fullscreen/windowed/minimize), autostart |
| `integration/keymap/` | The shared xkb keymap the first three families load from a path (`wsl-keymap.xkb`), plus the XKB layout component and rules mapping the KWin family needs instead (`wsl-symbols`, `wsl-rules`) |
| `integration/config/` | Shipped config, one per family: snippets you include (`source =` from your own `hyprland.conf`, `include` from your own sway `config`) for the first three, and a whole cascaded KConfig directory (`kwin/`) for the fourth |
| `adapters/hyprland/patches/aquamarine/` | Committed patch files against pinned aquamarine |
| `adapters/hyprland/patches/hyprland/` | Committed patch files against pinned Hyprland |
| `adapters/hyprland/scripts/` | Build scripts for the aquamarine/Hyprland adapter |
| `adapters/wlroots/` | The sway/wlroots adapter: family overview, pinned `sources.lock`, fetch/build scripts — no `patches/` directory, v1 has none |
| `adapters/x11shim/` | The rootful-Xwayland adapter: family overview only — no `patches/`, no `sources.lock`, no build scripts, because this one compiles nothing |
| `adapters/kwin/` | The KWin adapter: family overview only — same shape as `x11shim/`, and for the same reason: stock distro package, zero patches, nothing compiled |
| `tools/parity-rig/` | Headless Weston rig that reproduces WSLg's no-dmabuf constraint for dev-machine testing, plus one end-to-end battery per family |
| `recipes/` | Small standalone fixes (xdg-open, fontconfig) plus, eventually, distribution recipes (COPR/AUR/winget) |

## Design stance

The project's pitch is convenience (one command, everything works), but
its audience — tiling-WM Linux users — tends to want the opposite:
control, transparency, minimal resident machinery. What ships *enabled by
default* once this reaches packaging (COPR/AUR/winget/a turnkey rootfs) is
an open question, tracked for community input in
[`docs/discussions/convenience-vs-freedom.md`](docs/discussions/convenience-vs-freedom.md)
— nothing there is decided yet.

Until that's settled, v0.1's actual engineering behavior (not a promise
about future packaging, just what's true today) is: every component is
independently installable and removable — skipping one degrades nothing
else; nothing installs itself resident or autostarting without an
explicit action you take yourself (one `HKCU` registry key, total, across
the whole project, and only if you add it); and every component's own doc
carries a "what this touches" table and uninstall steps —
`docs/install-wsl.md` included, for the install as a whole.

## Roadmap

wlroots was next, and sway is now in as v1 — the prediction that it would
need only the integration layer held: zero compositor patches. The x11shim
family followed it in as v1 and went further, shipping zero patches on *both*
sides, and KWin is now in on the same terms: a stock distro package, zero
patches either side, nothing compiled. What is left is the wlroots v2 series
(GPU rendering plus the Xwayland `-shm` one-liner), x11shim v2 (glamor, which
means patching Xwayland the way Hyprland was patched), KWin v2 (the same two
things, as a ~3-commit KWin series and a 1-commit one) and the full Plasma
shell as its own plan, and the rest of the wlroots family — river, Wayfire,
labwc — which are the same launcher with a different config pack and are
community-contributable now that sway has landed. Full adapter and
distribution roadmap: [`docs/roadmap.md`](docs/roadmap.md).

License: MIT
