# WSL DRI device group ownership

Fixes the Ubuntu half of `docs/research/competitor-audit-techneut92.md`
item #7: the kernel's default GIDs for `/dev/dri/card*`/`renderD*` (39,
108) map to the canonical `video`/`render` group names on Fedora-like
distros, but to unrelated groups (e.g. `irc`, `netdev`) on Ubuntu — WSL's
default distro. On Ubuntu, `sudo usermod -aG video "$(id -un)"` (the fix
`docs/install-wsl.md` step 4 and the launcher's own step 2 recommend) can
join you to a group the device node doesn't actually belong to, and the
device stays unreadable with no further error.

This is a plain udev rule file, not a resident process — nothing here
runs in the background or watches anything. It only takes effect on
device (re)enumeration.

## What it does

`99-wsl-dri.rules` pins group ownership for `/dev/dri/card*`,
`/dev/dri/renderD*`, and the legacy `/dev/dri/controlD*` nodes to `video`
and `render` explicitly, instead of leaving it to whatever GID the kernel
defaulted to. Three lines, one per node type.

## When you need this

The launcher (`integration/launcher/hyprland`) detects this for you: if
`/dev/dri/card0` exists but isn't readable, it now reports the node's
**actual** owning group. If that group is neither `video` nor `render`,
it's this issue, and the launcher points you here.

You can also check by hand:

```sh
stat -c '%G' /dev/dri/card0
# 'video' or 'render' -> you just need `usermod -aG`, this rule isn't needed.
# anything else (e.g. 'irc', 'netdev') -> this is the Ubuntu GID mismatch.
```

## Install

```sh
sudo cp recipes/wsl-dri-udev/99-wsl-dri.rules /etc/udev/rules.d/99-wsl-dri.rules
sudo udevadm control --reload
```

Then, **from Windows PowerShell — not inside WSL**:

```powershell
wsl --shutdown
```

...and start the distro again. `udevadm trigger` does not reliably
re-chown WSL2's already-created, dxg-backed device nodes (credit:
techneut92's own comment on this, same audit item) — a full VM restart is
the reliable way to get udev to re-apply the rule to a fresh device node.

If you haven't already joined the (now-correct) group:

```sh
sudo usermod -aG video "$(id -un)"
```

...and repeat the `wsl --shutdown` step above (group membership needs the
same fresh boot).

## What this touches

| What | Where | Created by |
|---|---|---|
| `99-wsl-dri.rules` | `/etc/udev/rules.d/99-wsl-dri.rules` | manual copy, above (`sudo`-owned) |

Nothing else — no config files outside that one rule, no registry, no
autostart, no daemon.

## Uninstall

```sh
sudo rm -f /etc/udev/rules.d/99-wsl-dri.rules
sudo udevadm control --reload
```

Then, from Windows PowerShell: `wsl --shutdown` — and start the distro
again, for the same reason the install needs it: device nodes are
re-enumerated at VM boot, not live-reloadable from inside the distro.

Confirm it's gone: `stat -c '%G' /dev/dri/card0` should go back to
whatever GID the kernel defaults to on your distro (the original,
possibly-mismatched, group).

## Test by hand

```sh
stat -c '%G:%a' /dev/dri/card0 /dev/dri/renderD128
# both should print 'video:0660' / 'render:0660' after install + restart.

# as the user who joined the group:
[ -r /dev/dri/card0 ] && echo "readable" || echo "still not readable"
```
