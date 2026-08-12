# Roadmap

## Deferred out of v0.1

The **clipboard bridge** (`integration/bridge/`, plus its Windows-side
`clipboard-watch.ps1`) and the **`hyprshot` screenshot tooling** that
depends on it are designed but not implemented. Both are resident
components — a bridge that isn't running does nothing, so shipping one
means shipping something that starts itself — and that runs straight into
the open question in `docs/discussions/convenience-vs-freedom.md`. The
design laws for both survive in `docs/architecture.md`, marked as
deferred; they are the first thing to build once that question is settled
with the community, not something dropped.

## Adapters

1. **aquamarine/Hyprland** — this plan (v0.1).
2. **wlroots** (Sway, river, Wayfire, labwc) — first after Hyprland; **v1 shipped** for Sway (`adapters/wlroots/`, `docs/install-wsl-sway.md`): CPU/pixman, zero compositor patches, rig-verified (`docs/verification.md` §9), not yet WSLg-verified. The prediction held — wlroots' built-in nested backend meant v1 needed only the integration layer. v2 (GPU series + Xwayland `-shm`) is scoped, not started; river/Wayfire/labwc are config packs on the same launcher and are unclaimed. See `adapters/wlroots/README.md` and `docs/research/research-wlroots-adapter.md`.
3. **Mutter/GNOME** — not nested: Mutter has never had a wlroots-style Wayland-client nested backend, and the X11-nested mode it once had is being removed upstream. The real path is a headless native backend plus `gnome-remote-desktop`, reached directly over RDP from the Windows client — bypassing WSLg's Weston pipeline entirely rather than nesting inside it. See `docs/research/research-mutter-adapter.md`.
4. **KWin/Plasma** — nested.
5. **Smithay** (niri, COSMIC) — winit backend.
6. **XWayland-as-Xorg shim** — **v1 shipped** (`adapters/x11shim/`, `docs/install-wsl-x11.md`): a rootful Xwayland forced onto its own upstream `-shm` path, running as one more Wayland client *inside* the already-shipped Hyprland session — not directly on WSLg's Weston, and not glamor-accelerated. The first adapter in the roadmap with **zero patches on both sides**: this family adds no compositor patch (the sealed count stays 21) and no Xwayland patch, and it compiles nothing at all — no patches directory, no `sources.lock`, no build script, just the distro's stock package (tested here: `xorg-x11-server-Xwayland` 24.1.9-1.fc42). Rig-verified at 22 PASS + 1 XFAIL (`docs/verification.md` §11), not yet WSLg-verified, and with an unusually long golden-device list because the rig has no `wl_seat` and this family is a keyboard-driven X11 world (§12). It is a *layer on top of* a working Hyprland-adapter install rather than an alternative to one, which is what lets the Super-key router, `winmode`, host-mode probing, vgem setup and the single WSLg host window be inherited instead of reimplemented. Ships no window manager, no DE and no X11 rice — the user names the session command. What v1 consists of: `integration/launcher/xwayland-wsl`, `integration/config/x11shim-wsl.conf`, `tools/parity-rig/run-xwayland.sh`, `tools/parity-rig/e2e-x11shim.sh`, `tests/launcher-x11shim-dryrun.sh` and the install walkthrough. GPU-for-X11 (glamor) is v2, and patching Xwayland the way Hyprland was patched is what it would cost. See `adapters/x11shim/README.md`, `docs/research/research-x11shim-adapter.md` and `docs/superpowers/plans/2026-08-12-x11shim-adapter-v1.md`.

## Distribution

GitHub → COPR + AUR prebuilt patched builds → winget manifest for the Windows companion → endgame: a prebuilt WSL distro rootfs installable via `wsl --install --from-file`.
