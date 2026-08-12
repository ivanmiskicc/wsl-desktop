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
6. **XWayland-as-Xorg shim.**

## Distribution

GitHub → COPR + AUR prebuilt patched builds → winget manifest for the Windows companion → endgame: a prebuilt WSL distro rootfs installable via `wsl --install --from-file`.
