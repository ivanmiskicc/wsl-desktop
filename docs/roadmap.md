# Roadmap

## Adapters

1. **aquamarine/Hyprland** — this plan (v0.1).
2. **wlroots** (Sway, river, Wayfire, labwc) — first after Hyprland; wlroots already has a nested backend built in, so this needs only the integration layer, not compositor patches.
3. **Mutter/GNOME** — nested.
4. **KWin/Plasma** — nested.
5. **Smithay** (niri, COSMIC) — winit backend.
6. **XWayland-as-Xorg shim.**

## Distribution

GitHub → COPR + AUR prebuilt patched builds → winget manifest for the Windows companion → endgame: a prebuilt WSL distro rootfs installable via `wsl --install --from-file`.
