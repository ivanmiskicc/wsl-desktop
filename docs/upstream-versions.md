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

### Runtime versions actually tested

Nothing in this section is pinned or built — an adapter uses whatever the
distro ships. This table records the version a family was actually *tested*
against, so that a later "works for me" can be compared against a number
instead of a memory.

| Package | Tested version | Family | How it was read |
| --- | --- | --- | --- |
| `xorg-x11-server-Xwayland` | 24.1.9-1.fc42 | 6 — x11shim (`adapters/x11shim/README.md`) | `rpm -q xorg-x11-server-Xwayland` on Fedora 42, 2026-08-12 |
| `kwin` | 6.6.4-2.fc42 | 4 — kwin (`adapters/kwin/README.md`), v1 shipped | `rpm -q kwin` on Fedora 42, 2026-08-13, after the family's one `sudo dnf install kwin`. The installed `/usr/bin/kwin_wayland` is byte-identical (sha256) to the binary read out of the package before installing, so the pre-install CLI read and the running binary are the same file |

The `kwin` row was written before the package was installed and said so; it now
means what the heading says. The whole family's e2e battery ran against that
build (`docs/verification.md` §13). Two packaging facts worth keeping with the
version: install `kwin`, **never** `kwin-wayland` (the separate subpackage
survives only at the stale `6.3.4` in the base `fedora` repo, and only
resolves correctly today because `kwin` 6.6.4 carries
`Obsoletes: kwin-wayland < 6.3.90`), and the transaction is 24 packages —
**14 MiB to download, 47 MiB on disk once installed** — that does not include
`plasma-workspace`.

Unlike the x11shim row, this one has a behaviour worth pinning a version to
rather than only a build to name. Every *flag* the KWin launcher passes is in
6.6.4's own `--help`, but one thing the family depends on is a measurement of
this build and not a documented upstream contract: KWin 6.6.4 **ignores**
keyboard options set in `kxkbrc` (proven with a stock option needing no file of
ours, under both spellings) while honouring `XKB_DEFAULT_OPTIONS` from the
environment, which is why the launcher exports it. If a future KWin starts
honouring the config file, nothing breaks — the environment route is still
applied — but the reason the code is shaped this way stops being visible from
the outside.

The x11shim adapter needs no version floor to state: every flag it uses
(`-displayfd`, `-shm`, `-noreset`, `-geometry`, `-auth`) is
present in this build's own `-help` output and has been upstream far longer
than any Xwayland a supported distro ships. `docs/research/research-x11shim-adapter.md`
§7 reports 24.1.11 for Fedora 42; the development machine has 24.1.9-1.fc42,
and the figure above is the measured one, not the predicted one.
