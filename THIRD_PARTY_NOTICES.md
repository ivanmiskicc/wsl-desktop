# Third-party notices

The patches in `adapters/hyprland/patches/` modify code from these projects and contain lines of their code. That code stays under its original license; the MIT license in `LICENSE` covers only this project's own files.

| Project | Version patched | License | Copyright |
|---|---|---|---|
| [aquamarine](https://github.com/hyprwm/aquamarine) | v0.14.0 | BSD-3-Clause | Copyright (c) 2024, Hypr Development |
| [Hyprland](https://github.com/hyprwm/Hyprland) | v0.56.2 | BSD-3-Clause | Copyright (c) 2022-2026, vaxerski |

Full license texts: <https://github.com/hyprwm/aquamarine/blob/main/LICENSE> and <https://github.com/hyprwm/Hyprland/blob/main/LICENSE>.

Other upstream projects (sway, wlroots, KWin, Mesa, Xwayland and others) are downloaded at build time into the git-ignored `build/` directory and are not redistributed here.
