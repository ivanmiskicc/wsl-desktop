# Fontconfig: ClearType-equivalent subpixel rendering

Fixes `docs/traps.md` #10. With fontconfig's `rgba` property left unset,
you get greyscale antialiasing instead of subpixel rendering — every font
in the WSL session looks visibly softer/blurrier than the exact same font
rendered on the Windows side, even though nothing about the actual glyphs
differs. `99-wsl-cleartype.conf` sets `rgba=rgb`, `lcdfilter=lcddefault`,
and `hintstyle=hintslight`: the fontconfig-side equivalent of a typical
ClearType tuning.

This is a plain config file, not a resident process — nothing here runs in
the background or watches anything.

## The XML double-hyphen trap

Fontconfig rejects an entire config file, with only a stderr line most
people never see, the moment an XML comment anywhere in that file contains
two adjacent hyphen characters — plain XML: the spec forbids `--` inside a
comment body (the comment's own opening `<!--` and closing `-->` markers
are fine; it's a `--` appearing *between* them that breaks it). Verified
directly against this project's actual fontconfig (2.16.0) while writing
this file: a deliberately broken copy with `--` inside its comment produced
`Fontconfig error: ...: Double hyphen within comment` from `fc-conflist`
and `fc-match`, and the file was dropped from `fc-conflist`'s "config files
in effect" listing entirely — not one visible error at your desktop, just
a config that quietly never applied. `99-wsl-cleartype.conf`'s own comments
were written specifically to avoid that sequence; if you ever edit that
file, re-check it (`grep -- '--' 99-wsl-cleartype.conf` should only ever
match the `<!--`/`-->` delimiter lines themselves, nothing inside them)
before saving.

## Install

Fontconfig's own shipped `50-user.conf` (present by default on Fedora and
most modern distros — not a WSL- or project-specific thing) already
includes `$XDG_CONFIG_HOME/fontconfig/conf.d` automatically, so dropping
the file in place is enough — no separate registration step:

```sh
mkdir -p ~/.config/fontconfig/conf.d
cp recipes/fontconfig/99-wsl-cleartype.conf ~/.config/fontconfig/conf.d/
fc-cache -f
```

## What this touches

| What | Where | Created by |
|---|---|---|
| `99-wsl-cleartype.conf` | `~/.config/fontconfig/conf.d/99-wsl-cleartype.conf` | manual copy, above |
| Fontconfig's cache | `~/.cache/fontconfig/` (or wherever your fontconfig's `<cachedir>` points) | rebuilt by `fc-cache -f`, above — pre-existing cache infrastructure, not something this file creates on its own |

## Verify it's actually in effect

```sh
fc-conflist | grep wsl-cleartype
# should show a `+` (enabled) line for
# .../fontconfig/conf.d/99-wsl-cleartype.conf — a `-` prefix, or no line
# at all, means it isn't being picked up (check the install step above).

fc-match -v sans | grep -E 'rgba|lcdfilter|hintstyle'
# should print all three properties (fontconfig shows them as their
# internal enum values, e.g. `rgba: 1(i)(w)`, not the symbolic names) —
# what matters is that all three LINES are present at all. If a property
# is missing from the output entirely, this file isn't being picked up
# (check the install step above and fc-conflist, below).
```

## Uninstall

```sh
rm ~/.config/fontconfig/conf.d/99-wsl-cleartype.conf
fc-cache -f
```

After this, font rendering in the session reverts to whatever your
distro's stock fontconfig defaults are (typically greyscale antialiasing,
no explicit `rgba`).
