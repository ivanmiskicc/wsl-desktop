# Upstream versions

All Hyprland-ecosystem projects are cloned from `https://github.com/hyprwm/<name>` at the pinned tags below.

| Project | Version | Notes |
| --- | --- | --- |
| hyprwayland-scanner | v0.4.6 | |
| hyprutils | v0.14.0 | |
| hyprlang | v0.6.8 | |
| hyprgraphics | v0.5.1 | |
| hyprcursor | v0.1.13 | |
| hyprwire | v0.3.1 | |
| hyprland-protocols | v0.7.0 | meson-only at this tag |
| aquamarine | v0.14.0 | commit hash must start `a79fb21` |
| Hyprland | v0.56.2 | commit hash must start `efb5099` |
| Lua | >=5.5 <5.6 | built from lua.org; no upstream `.pc`, we write one |

## Fedora runtime packages

Installed by the user (not by any script — no sudo, ever, in scripts) to support the running desktop:

- `waybar`
- `wofi`
- `kitty`
- `grim`
- `slurp`
- `wl-clipboard`
- `xclip`
- `xorg-x11-server-Xwayland`
