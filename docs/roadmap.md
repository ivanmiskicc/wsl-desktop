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
2. **wlroots** (Sway, river, Wayfire, labwc) — first after Hyprland; wlroots already has a nested backend built in, so this needs only the integration layer, not compositor patches.
3. **Mutter/GNOME** — nested.
4. **KWin/Plasma** — nested.
5. **Smithay** (niri, COSMIC) — winit backend.
6. **XWayland-as-Xorg shim.**

## Distribution

GitHub → COPR + AUR prebuilt patched builds → winget manifest for the Windows companion → endgame: a prebuilt WSL distro rootfs installable via `wsl --install --from-file`.
